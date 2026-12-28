#!/usr/bin/env python3
"""Hand the packages of a prebuild (release.yml run by hand with a version) to the tag run of the same commit.

    prebuilt.py describe --version 1.17.0 --build-version 1.17.0.1000 --dist lyrimuse/dist --tools sparkle-tools.tar --out prebuilt.json
    prebuilt.py find     --version 1.17.0 --build-version 1.17.0.1000 --commit <sha> --out <empty directory>

`describe` runs in the build job of a prebuild and writes down what was built and the sha256 of every file. `find` runs in the
tag job of a release: it looks for a prebuild of exactly this commit and version whose checks, build and Intel launches all
passed, downloads its files, compares them with that description, and only then prints `run=<id>` to GITHUB_OUTPUT. The
release then compiles and checks nothing again, so everything a release is gated on has to be true of the run found here.

`find` never fails: whatever is missing, different or unreachable means "build from scratch", with the reason in the log.
Needs GH_TOKEN (actions: read), GH_REPO and LYRIMUSE_LIVE_ACTIVITY. See docs/features chapter 15, decision 213.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import time
import zipfile

WORKFLOW = ".github/workflows/release.yml"
# Names as the API shows them; a job of a called workflow is "<caller's name> / <its name>". test_prebuilt.py compares
# them with both workflows.
BUILD = "Build, sign, package"
LIVE_ACTIVITY = "Build Live Activity components"
CHECKS_PREFIX = "CI checks / "
CHECKS_LIVE_ACTIVITY = CHECKS_PREFIX + "编译实时活动附加件"
LAUNCH_PREFIX = "Launch on Intel ("
REQUIRED = (BUILD, CHECKS_PREFIX + "测试", LAUNCH_PREFIX + "macos-15-intel)", LAUNCH_PREFIX + "macos-26-intel)")
TOOLS = "sparkle-tools.tar"
MANIFEST = "prebuilt.json"


class Unusable(Exception):
    """This prebuild cannot be published; the text says why."""


def asset_base(version):
    """How the packages and the workflow artifacts of a version begin; the packages add -apple-silicon, -intel or -universal."""
    return f"Lyrimuse-v{version}-macos"


def asset_names(version):
    """Everything package.sh leaves in dist/ for a release."""
    base, symbols = asset_base(version), f"symbols-for-crash-reports-v{version}"
    kinds = ("tar.xz", "zip", "zip.sha256", "dmg")
    return {*(f"{base}-{chip}.{k}" for chip in ("apple-silicon", "intel") for k in kinds), f"{base}-universal.dmg",
            f"{symbols}-arm64.zip", f"{symbols}-intel.zip"}


def fingerprint(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return {"size": os.path.getsize(path), "sha256": digest.hexdigest()}


def describe(version, build_version, dist, tools, env):
    found, wanted = set(os.listdir(dist)), asset_names(version)
    if found != wanted:
        raise Unusable(f"{dist} holds {sorted(found ^ wanted)} too many or too few")
    if env.get("LYRIMUSE_REQUIRE_STABLE_SIGNATURE") != "1":
        raise Unusable("package.sh was not told to insist on the release certificate")
    return {"version": version, "build_version": build_version, "commit": env["GITHUB_SHA"], "run_id": int(env["GITHUB_RUN_ID"]),
            "run_attempt": int(env["GITHUB_RUN_ATTEMPT"]), "live_activity": env["LYRIMUSE_LIVE_ACTIVITY"], "stable_signature": True,
            "files": {name: fingerprint(os.path.join(dist, name)) for name in sorted(wanted)}, "tools": fingerprint(tools)}


def check_run(run, repo, commit):
    """The query already asks for these; a run of a fork, of another workflow or of a pull request must never pass."""
    for what, got, want in (("event", run["event"], "workflow_dispatch"), ("workflow", run["path"].split("@")[0], WORKFLOW),
                            ("repository", run["repository"]["full_name"], repo),
                            ("source repository", (run["head_repository"] or {}).get("full_name"), repo),
                            ("commit", run["head_sha"], commit)):
        if got != want:
            raise Unusable(f"its {what} is {got}, not {want}")


def check_jobs(jobs, live_activity):
    """Every job a release is gated on has succeeded, in the latest attempt of each."""
    required = [*REQUIRED, *([] if live_activity == "off" else [LIVE_ACTIVITY, CHECKS_LIVE_ACTIVITY])]
    names = {j["name"] for j in jobs}
    for name in required:
        if name not in names:
            raise Unusable(f"it has no job \"{name}\"")
    for j in jobs:
        gate = j["name"] in required or j["name"].startswith((CHECKS_PREFIX, LAUNCH_PREFIX))
        off = live_activity == "off" and j["name"] == CHECKS_LIVE_ACTIVITY and j["conclusion"] == "skipped"
        if gate and not off and (j["status"], j["conclusion"]) != ("completed", "success"):
            raise Unusable(f"its job \"{j['name']}\" is {j['conclusion'] or j['status']}")


def newest(artifacts, prefix):
    return max((a for a in artifacts if a["name"].startswith(prefix)), key=lambda a: a["id"], default=None)


def check_manifest(manifest, run, version, build_version, commit, live_activity):
    for key, want in (("version", version), ("build_version", build_version), ("commit", commit), ("run_id", run["id"]),
                      ("live_activity", live_activity), ("stable_signature", True)):
        if manifest.get(key) != want:
            raise Unusable(f"it was built with {key} = {manifest.get(key)}, this release needs {want}")
    if set(manifest["files"]) != asset_names(version):
        raise Unusable("its file list is not the one of a release")


class GitHub:
    """`gh api`, every request tried again after a pause: an answer that comes late is cheaper than building again."""

    def __init__(self, repo, delays=(5, 15, 30), sleep=None):
        self.base, self.delays, self.sleep = f"repos/{repo}/actions", delays, sleep or time.sleep

    def _retry(self, ask):
        for delay in (*self.delays, None):
            try:
                return ask()
            except (OSError, ValueError, subprocess.SubprocessError) as e:
                if delay is None:
                    raise
                print(f"asking GitHub failed, again in {delay} s: {e}", file=sys.stderr)
                self.sleep(delay)

    def get(self, path):
        def ask():
            done = subprocess.run(["gh", "api", f"{self.base}/{path}"], capture_output=True, text=True, timeout=60)
            if done.returncode != 0:
                raise OSError(done.stderr.strip()[:300])
            return json.loads(done.stdout)
        return self._retry(ask)

    def save(self, path, target):
        def ask():
            with open(target, "wb") as f:
                done = subprocess.run(["gh", "api", f"{self.base}/{path}"], stdout=f, stderr=subprocess.PIPE, timeout=300)
            if done.returncode != 0:
                raise OSError(done.stderr.decode(errors="replace").strip()[:300])
        return self._retry(ask)


def fetch(github, artifacts, name, wanted, target):
    """Unpack the artifact called `name` into `target`; it must hold exactly the files in `wanted`."""
    artifact = newest([a for a in artifacts if a["name"] == name], name)
    if artifact is None:
        raise Unusable(f"it has no artifact {name}")
    if artifact["expired"]:
        raise Unusable(f"its artifact {name} has expired")
    packed = os.path.join(target, "artifact.zip")
    os.makedirs(target, exist_ok=True)
    github.save(f"artifacts/{artifact['id']}/zip", packed)
    if "sha256:" + fingerprint(packed)["sha256"] != artifact["digest"]:
        raise Unusable(f"the download of {name} does not have the digest GitHub lists")
    with zipfile.ZipFile(packed) as z:
        if sorted(z.namelist()) != sorted(wanted):
            raise Unusable(f"{name} holds {sorted(z.namelist())}, expected {sorted(wanted)}")
        z.extractall(target)
    os.remove(packed)


def compare(directory, files):
    for name, want in files.items():
        if fingerprint(os.path.join(directory, name)) != want:
            raise Unusable(f"{name} is not the file the prebuild described")


def take(github, run, repo, version, build_version, commit, live_activity, out):
    """Download the prebuild `run` into `out`, or raise Unusable."""
    check_run(run, repo, commit)
    check_jobs(github.get(f"runs/{run['id']}/jobs?filter=latest&per_page=100")["jobs"], live_activity)
    artifacts = github.get(f"runs/{run['id']}/artifacts?per_page=100")["artifacts"]
    prefix = f"{asset_base(version)}-prebuilt-attempt"
    described = newest(artifacts, prefix)
    if described is None:
        others = sorted(a["name"] for a in artifacts if "-prebuilt-attempt" in a["name"])
        raise Unusable(f"it was built for another version ({', '.join(others)})" if others else "it was a dry run without a version")
    fetch(github, artifacts, described["name"], [MANIFEST], os.path.join(out, "manifest"))
    with open(os.path.join(out, "manifest", MANIFEST), encoding="utf-8") as f:
        manifest = json.load(f)
    check_manifest(manifest, run, version, build_version, commit, live_activity)
    # Not the attempt the API lists for the build job: a rerun of other jobs raises that number for every job.
    attempt = manifest["run_attempt"]
    dist, tools = os.path.join(out, "dist"), os.path.join(out, "tools")
    fetch(github, artifacts, f"{asset_base(version)}-attempt{attempt}", asset_names(version), dist)
    fetch(github, artifacts, f"{asset_base(version)}-sparkle-tools-attempt{attempt}", [TOOLS], tools)
    compare(dist, manifest["files"])
    compare(tools, {TOOLS: manifest["tools"]})


def find(github, repo, version, build_version, commit, live_activity, out):
    """(run id of the newest usable prebuild or None, one line per prebuild that was not)."""
    query = f"workflows/{os.path.basename(WORKFLOW)}/runs?event=workflow_dispatch&head_sha={commit}&per_page=100"
    runs = sorted(github.get(query)["workflow_runs"], key=lambda r: r["id"], reverse=True)
    reasons = [] if runs else [f"nobody prebuilt commit {commit[:9]}"]
    for run in runs:
        try:
            take(github, run, repo, version, build_version, commit, live_activity, os.path.join(out, str(run["id"])))
            return run["id"], reasons
        except (Unusable, KeyError, TypeError, zipfile.BadZipFile) as e:
            reasons.append(f"run {run['id']}: {e if isinstance(e, Unusable) else repr(e)}")
    return None, reasons


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="command", required=True)
    for command in ("describe", "find"):
        p = sub.add_parser(command)
        p.add_argument("--version", required=True)
        p.add_argument("--build-version", required=True)
        p.add_argument("--out", required=True)
        if command == "describe":
            p.add_argument("--dist", required=True)
            p.add_argument("--tools", required=True)
        else:
            p.add_argument("--commit", required=True)
    a = ap.parse_args()
    if a.command == "describe":
        try:
            manifest = describe(a.version, a.build_version, a.dist, a.tools, os.environ)
        except Unusable as e:
            print(f"::error::this build cannot serve as a prebuild: {e}")
            return 1
        with open(a.out, "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=1)
        print(json.dumps(manifest, indent=1))
        return 0
    repo = os.environ["GH_REPO"]
    try:
        run, reasons = find(GitHub(repo), repo, a.version, a.build_version, a.commit, os.environ["LYRIMUSE_LIVE_ACTIVITY"], a.out)
    except Exception as e:  # noqa: BLE001 -- a release must not depend on this lookup
        run, reasons = None, [f"the lookup failed: {e!r}"]
    for reason in reasons:
        print(f"not used -- {reason}")
    if run is None:
        print(f"::warning title=Building from scratch::no usable prebuild of v{a.version}: {'; '.join(reasons)}")
        return 0
    print(f"run {run} built v{a.version} from {a.commit} and passed every check; its files match their description")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"run={run}\ndirectory={os.path.join(a.out, str(run))}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
