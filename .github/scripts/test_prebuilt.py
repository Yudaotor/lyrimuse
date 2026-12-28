#!/usr/bin/env python3
"""prebuilt.py 的自测,和 release.yml 里「预编一次、标签运行直接公开」这条路的约定。不连网,不到一秒。

标签运行用了预编那次的包就不再跑检查、不再编、不再在 Intel 机器上启动,所以两件事必须守死:哪一次预编能用(下面 Find),
每种运行里哪些作业跑、哪些跳过、publish 什么时候许跑(Jobs:把 release.yml 里各作业的 if 原文拿来算)。
"""
import contextlib
import io
import json
import os
import re
import shutil
import sys
import tempfile
import unittest
import zipfile
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import prebuilt as p  # noqa: E402

REPO, SHA, VERSION, BUILD_VERSION = "o/r", "a" * 40, "1.17.0", "1.17.0.1000"


def read(*path):
    with open(os.path.join(ROOT, *path), encoding="utf-8") as f:
        return f.read()


RELEASE = read(".github", "workflows", "release.yml")
CI = read(".github", "workflows", "ci.yml")


def job_blocks(workflow):
    """作业键 → 从它的键到下一个同级键的文本。"""
    body = workflow[workflow.index("\njobs:\n") + 7:]
    return {m.group(1): m.group(0) for m in re.finditer(r"(?ms)^  ([\w-]+):\n.*?(?=^  \S|\Z)", body)}


def step(block, name):
    start = block.index(f"      - name: {name}\n")
    end = block.find("\n\n", start)
    return block[start:end if end > 0 else len(block)] + "\n"


class FakeGitHub:
    """一个仓库的 Actions:runs 是查询返回的运行,jobs / artifacts / blobs 按 id 取。"""

    def __init__(self, runs=()):
        self.runs, self.jobs, self.artifacts, self.blobs, self.downloads = [], {}, {}, {}, 0
        for run in runs:
            self.add(run)

    def add(self, run):
        self.runs.append(run["run"])
        self.jobs[run["run"]["id"]] = run["jobs"]
        self.artifacts[run["run"]["id"]] = run["artifacts"]
        self.blobs.update(run["blobs"])

    def get(self, path):
        if path.startswith("workflows/"):
            assert path == f"workflows/release.yml/runs?event=workflow_dispatch&head_sha={SHA}&per_page=100", path
            return {"workflow_runs": self.runs}
        run = int(path.split("/")[1])
        if "/jobs?" in path:
            assert "filter=latest" in path, path
            return {"jobs": self.jobs[run]}
        return {"artifacts": self.artifacts[run]}

    def save(self, path, target):
        self.downloads += 1
        with open(target, "wb") as f:
            f.write(self.blobs[int(path.split("/")[1])])


def packed(files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
    return out.getvalue()


def sha256(data):
    return p.hashlib.sha256(data).hexdigest()


def prebuild(ident=100, version=VERSION, build_version=BUILD_VERSION, live="require", attempt=1, tweak=None, dry_run=False):
    """一次什么都对的预编;tweak(files, manifest) 在打包之前改内容。"""
    files = {name: f"{name} of {ident}".encode() for name in p.asset_names(version)}
    print_of = lambda data: {"size": len(data), "sha256": sha256(data)}  # noqa: E731
    tools = b"tools of %d" % ident
    manifest = {"version": version, "build_version": build_version, "commit": SHA, "run_id": ident, "run_attempt": attempt,
                "live_activity": live, "stable_signature": True, "files": {n: print_of(d) for n, d in files.items()},
                "tools": print_of(tools)}
    if tweak:
        tweak(files, manifest)
    base = p.asset_base(version)
    contents = {f"{base}-attempt{attempt}": packed(files), f"{base}-sparkle-tools-attempt{attempt}": packed({p.TOOLS: tools}),
                f"{base}-prebuilt-attempt{attempt}": packed({p.MANIFEST: json.dumps(manifest)})}
    if dry_run:
        contents = {f"{p.asset_base('1.0.0')}-attempt1": packed({"x": b"x"})}
    blobs = {ident * 10 + i: data for i, data in enumerate(contents.values())}
    artifacts = [{"id": i, "name": n, "expired": False, "digest": "sha256:" + sha256(blobs[i])} for i, n in zip(blobs, contents)]
    names = [*p.REQUIRED, "Validate release tag", "Publish"]
    if live != "off":
        names += [p.LIVE_ACTIVITY, p.CHECKS_LIVE_ACTIVITY]
    # 重跑过别的作业之后,接口里每个作业的 run_attempt 都是最新那次的号,跟产物名里的对不上。
    jobs = [{"name": n, "status": "completed", "conclusion": "success", "run_attempt": 7} for n in names]
    jobs[names.index("Publish")]["conclusion"] = "skipped"
    if live == "off":
        jobs += [{"name": n, "status": "completed", "conclusion": "skipped"} for n in (p.LIVE_ACTIVITY, p.CHECKS_LIVE_ACTIVITY)]
    run = {"id": ident, "event": "workflow_dispatch", "path": p.WORKFLOW, "head_sha": SHA, "status": "completed",
           "conclusion": "success", "repository": {"full_name": REPO}, "head_repository": {"full_name": REPO}}
    return {"run": run, "jobs": jobs, "artifacts": artifacts, "blobs": blobs}


class Find(unittest.TestCase):
    def setUp(self):
        self.out = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.out)

    def find(self, *runs, live="require", version=VERSION, build_version=BUILD_VERSION):
        self.github = FakeGitHub(runs)
        return p.find(self.github, REPO, version, build_version, SHA, live, self.out)

    def refused(self, run, why, **kwargs):
        found, reasons = self.find(run, **kwargs)
        self.assertIsNone(found, why)
        self.assertEqual(len(reasons), 1)
        self.assertIn(why, reasons[0])

    def test_usable(self):
        self.assertEqual(self.find(prebuild(attempt=3)), (100, []))
        dist = os.path.join(self.out, "100", "dist")
        self.assertEqual(set(os.listdir(dist)), p.asset_names(VERSION))
        self.assertEqual(os.listdir(os.path.join(self.out, "100", "tools")), [p.TOOLS])
        name = f"{p.asset_base(VERSION)}-apple-silicon.dmg"
        with open(os.path.join(dist, name), "rb") as f:
            self.assertEqual(f.read(), f"{name} of 100".encode())

    def test_nothing_prebuilt(self):
        self.assertEqual(self.find(), (None, [f"nobody prebuilt commit {SHA[:9]}"]))

    def test_dry_run_is_not_a_prebuild(self):
        self.refused(prebuild(dry_run=True), "a dry run without a version")
        self.assertEqual(self.github.downloads, 0)

    def test_foreign_runs(self):
        """查询本来就按这些条件查;返回里混进来的也不能用。"""
        for key, value, why in (("event", "pull_request", "event"), ("event", "push", "event"),
                                ("path", ".github/workflows/ci.yml", "workflow"), ("head_sha", "b" * 40, "commit"),
                                ("repository", {"full_name": "x/r"}, "repository"),
                                ("head_repository", {"full_name": "x/r"}, "source repository"), ("head_repository", None, "source repository")):
            run = prebuild()
            run["run"][key] = value
            self.refused(run, f"its {why} is")
            self.assertEqual(self.github.downloads, 0)

    def test_any_gate_not_passed(self):
        """每个闸作业分别换成没过、被取消、跳过、还在跑、不在列表里。"""
        gates = [*p.REQUIRED, p.LIVE_ACTIVITY, p.CHECKS_LIVE_ACTIVITY]
        self.assertEqual(len(gates), 6)
        for gate in gates:
            for status, conclusion in (("completed", "failure"), ("completed", "cancelled"), ("completed", "skipped"),
                                       ("completed", "timed_out"), ("in_progress", None), ("queued", None)):
                run = prebuild()
                job = next(j for j in run["jobs"] if j["name"] == gate)
                job.update(status=status, conclusion=conclusion)
                self.refused(run, f'its job "{gate}" is {conclusion or status}')
            run = prebuild()
            run["jobs"] = [j for j in run["jobs"] if j["name"] != gate]
            self.refused(run, f'it has no job "{gate}"')

    def test_a_new_check_or_machine_counts_too(self):
        for name in ("CI checks / 以后新加的检查", "Launch on Intel (macos-27-intel)"):
            run = prebuild()
            run["jobs"].append({"name": name, "status": "completed", "conclusion": "failure"})
            self.refused(run, f'its job "{name}" is failure')

    def test_other_jobs_do_not_count(self):
        run = prebuild()
        run["jobs"] += [{"name": "Compile the x86_64 slice", "status": "queued", "conclusion": None},
                        {"name": "Wait until the required jobs have machines", "status": "completed", "conclusion": "failure"}]
        run["run"].update(status="in_progress", conclusion=None)
        self.assertEqual(self.find(run)[0], 100)

    def test_live_activity_setting(self):
        self.assertEqual(self.find(prebuild(live="off"), live="off")[0], 100)
        self.refused(prebuild(), "live_activity = require, this release needs off", live="off")
        self.refused(prebuild(live="off"), 'is skipped')
        self.refused(prebuild(tweak=lambda files, m: m.update(live_activity="off")), "live_activity = off, this release needs require")

    def test_other_version(self):
        self.refused(prebuild(version="1.17.0-beta.1", build_version="1.17.0.101"), "another version (Lyrimuse-v1.17.0-beta.1-macos-prebuilt-attempt1)")
        self.refused(prebuild(), "another version", version="1.17.0-beta.1", build_version="1.17.0.101")

    def test_description_must_fit(self):
        for key, value in (("version", "1.17.1"), ("build_version", "1.17.0.999"), ("commit", "b" * 40), ("run_id", 99),
                           ("stable_signature", False), ("stable_signature", None)):
            self.refused(prebuild(tweak=lambda files, m, k=key, v=value: m.update({k: v})), f"built with {key} = {value}")
        self.refused(prebuild(tweak=lambda files, m: m.pop("stable_signature")), "stable_signature = None")
        self.refused(prebuild(tweak=lambda files, m: m.pop("tools")), "KeyError")

    def test_missing_or_different_files(self):
        dmg = f"{p.asset_base(VERSION)}-apple-silicon.dmg"
        self.refused(prebuild(tweak=lambda files, m: files.pop(dmg)), "holds")
        self.refused(prebuild(tweak=lambda files, m: files.update({"extra": b""})), "holds")
        self.refused(prebuild(tweak=lambda files, m: (files.pop(dmg), m["files"].pop(dmg))), "its file list")
        self.refused(prebuild(tweak=lambda files, m: files.update({dmg: b"x" * len(files[dmg])})), f"{dmg} is not the file")
        self.refused(prebuild(tweak=lambda files, m: m["tools"].update(sha256="0" * 64)), f"{p.TOOLS} is not the file")

    def test_the_old_apple_silicon_name_is_not_a_release_package(self):
        """package.sh 还在用 1.16.0 的名字时,这次预编不能公开:publish 找不到它要传的文件。"""
        new, old = f"{p.asset_base(VERSION)}-apple-silicon.dmg", f"{p.asset_base(VERSION)}.dmg"

        def rename(files, manifest):
            files[old], manifest["files"][old] = files.pop(new), manifest["files"].pop(new)

        self.refused(prebuild(tweak=rename), "its file list")

    def test_artifacts_missing_expired_or_damaged(self):
        for i, part in enumerate(("attempt1", "sparkle-tools-attempt1", "prebuilt-attempt1")):
            name = f"{p.asset_base(VERSION)}-{part}"
            run = prebuild()
            run["artifacts"][i]["expired"] = True
            self.refused(run, f"{name} has expired")
            run = prebuild()
            run["blobs"][1000 + i] += b"\0"
            self.refused(run, f"the download of {name}")
            run = prebuild()
            del run["artifacts"][i]
            self.refused(run, "it was a dry run" if part.startswith("prebuilt") else f"no artifact {name}")
            run = prebuild()
            run["blobs"][1000 + i] = b"not a zip"
            run["artifacts"][i]["digest"] = "sha256:" + sha256(b"not a zip")
            self.refused(run, "BadZipFile")

    def test_newest_usable_wins(self):
        self.assertEqual(self.find(prebuild(100), prebuild(300), prebuild(200)), (300, []))
        broken = prebuild(300)
        broken["jobs"][2]["conclusion"] = "failure"
        found, reasons = self.find(prebuild(100), broken, prebuild(200))
        self.assertEqual(found, 200)
        self.assertEqual(len(reasons), 1)
        self.assertIn("run 300", reasons[0])

    def test_rebuilt_attempt(self):
        """整次重跑过:两次的产物都在,用后编的那份,不看接口里作业的 run_attempt。"""
        first, second = prebuild(attempt=1), prebuild(attempt=2, tweak=lambda files, m: None)
        for a in second["artifacts"]:
            second["blobs"][a["id"] + 5] = second["blobs"].pop(a["id"])
            a["id"] += 5
        first["artifacts"] += second["artifacts"]
        first["blobs"].update(second["blobs"])
        with mock.patch.object(p, "fetch", side_effect=p.fetch) as fetch:
            self.assertEqual(self.find(first)[0], 100)
        self.assertEqual({c.args[2][-1] for c in fetch.call_args_list}, {"2"})


class Api(unittest.TestCase):
    def github(self, *answers):
        self.slept = []
        answers = [a if isinstance(a, Exception) else mock.Mock(returncode=a[0], stdout=a[1], stderr=a[2]) for a in answers]
        patch = mock.patch.object(p.subprocess, "run", side_effect=answers)
        self.addCleanup(patch.stop)
        self.run = patch.start()
        return p.GitHub(REPO, sleep=self.slept.append)

    def test_hiccups_are_retried(self):
        with contextlib.redirect_stderr(io.StringIO()):
            github = self.github((1, "", "502"), p.subprocess.TimeoutExpired("gh", 60), (0, "not json", ""), (0, '{"a": 1}', ""))
            self.assertEqual(github.get("x"), {"a": 1})
        self.assertEqual(self.slept, [5, 15, 30])
        self.assertEqual(self.run.call_args.args[0], ["gh", "api", "repos/o/r/actions/x"])

    def test_down_means_building_from_scratch(self):
        with tempfile.NamedTemporaryFile("r") as out, tempfile.TemporaryDirectory() as d, contextlib.redirect_stderr(io.StringIO()), \
                contextlib.redirect_stdout(io.StringIO()) as log, mock.patch.object(p.time, "sleep"), \
                mock.patch.object(p.subprocess, "run", side_effect=OSError("no route")) as run, \
                mock.patch.dict(os.environ, {"GH_REPO": REPO, "GITHUB_OUTPUT": out.name, "LYRIMUSE_LIVE_ACTIVITY": "require"}), \
                mock.patch.object(sys, "argv", ["prebuilt.py", "find", "--version", VERSION, "--build-version", BUILD_VERSION,
                                                "--commit", SHA, "--out", d]):
            self.assertEqual((p.main(), out.read()), (0, ""))
            self.assertEqual(run.call_count, 4)
        self.assertIn("::warning title=Building from scratch::", log.getvalue())
        self.assertIn("no route", log.getvalue())

    def test_answer(self):
        for found, written in ((None, ""), (7, "run=7\ndirectory=D/7\n")):
            with tempfile.NamedTemporaryFile("r") as out, contextlib.redirect_stdout(io.StringIO()) as log, \
                    mock.patch.object(p, "find", return_value=(found, ["why not"])) as find, \
                    mock.patch.dict(os.environ, {"GH_REPO": REPO, "GITHUB_OUTPUT": out.name, "LYRIMUSE_LIVE_ACTIVITY": "off"}), \
                    mock.patch.object(sys, "argv", ["prebuilt.py", "find", "--version", VERSION, "--build-version", BUILD_VERSION,
                                                    "--commit", SHA, "--out", "D"]):
                self.assertEqual((p.main(), out.read()), (0, written))
            self.assertIn("why not", log.getvalue())
            self.assertEqual(find.call_args.args[1:], (REPO, VERSION, BUILD_VERSION, SHA, "off", "D"))


class Describe(unittest.TestCase):
    ENV = {"GITHUB_SHA": SHA, "GITHUB_RUN_ID": "100", "GITHUB_RUN_ATTEMPT": "2", "LYRIMUSE_LIVE_ACTIVITY": "require",
           "LYRIMUSE_REQUIRE_STABLE_SIGNATURE": "1"}

    def setUp(self):
        self.dist = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dist)
        for name in p.asset_names(VERSION):
            with open(os.path.join(self.dist, name), "w", encoding="utf-8") as f:
                f.write(name)

    def describe(self, **env):
        return p.describe(VERSION, BUILD_VERSION, self.dist, __file__, {**self.ENV, **env})

    def test_find_accepts_what_describe_writes(self):
        manifest = self.describe()
        p.check_manifest(manifest, {"id": 100}, VERSION, BUILD_VERSION, SHA, "require")
        p.compare(self.dist, manifest["files"])
        self.assertEqual((manifest["run_attempt"], manifest["tools"]), (2, p.fingerprint(__file__)))
        self.assertEqual(json.loads(json.dumps(manifest)), manifest)

    def test_only_a_complete_signed_build(self):
        for value in ("", "0"):
            with self.assertRaisesRegex(p.Unusable, "certificate"):
                self.describe(LYRIMUSE_REQUIRE_STABLE_SIGNATURE=value)
        extra = os.path.join(self.dist, "extra")
        open(extra, "w").close()
        self.assertRaises(p.Unusable, self.describe)
        os.remove(extra)
        os.remove(os.path.join(self.dist, f"{p.asset_base(VERSION)}-intel.zip"))
        self.assertRaises(p.Unusable, self.describe)


# ---- release.yml 里各作业的 if,照 GitHub 的规则算 ----

TOKENS = re.compile(r"\s*(?:('(?:[^']|'')*')|(&&|\|\||==|!=|!|\(|\)|,)|([A-Za-z_][\w.-]*))")


class Expression:
    """GitHub 表达式的一个子集:&& || ! == != 括号、字符串、上下文、startsWith 和四个状态函数。"""

    def __init__(self, text, lookup, functions):
        self.tokens, at, self.lookup, self.functions = [], 0, lookup, functions
        text = text.strip()
        while at < len(text):
            m = TOKENS.match(text, at)
            assert m, f"cannot read: {text[at:]}"
            self.tokens.append(m.groups())
            at = m.end()

    def take(self, op):
        if self.tokens and self.tokens[0][1] == op:
            self.tokens.pop(0)
            return True
        return False

    def value(self):
        out = self.either()
        assert not self.tokens, self.tokens
        return out

    def either(self):
        left = self.both()
        while self.take("||"):
            right = self.both()
            left = left or right
        return left

    def both(self):
        left = self.equal()
        while self.take("&&"):
            right = self.equal()
            left = left and right
        return left

    def equal(self):
        left = self.one()
        while self.tokens and self.tokens[0][1] in ("==", "!="):
            op, right = self.tokens.pop(0)[1], self.one()
            left = (left == right) == (op == "==")
        return left

    def one(self):
        if self.take("!"):
            return not self.one()
        if self.take("("):
            out = self.either()
            assert self.take(")")
            return out
        string, _, name = self.tokens.pop(0)
        if string is not None:
            return string[1:-1].replace("''", "'")
        if not self.take("("):
            return self.lookup(name)
        args = []
        while not self.take(")"):
            args.append(self.either())
            self.take(",")
        return self.functions[name](*args)


def job_table(workflow):
    out = {}
    for job, block in job_blocks(workflow).items():
        needs = re.search(r"(?m)^    needs: (.+)$", block)
        condition = re.search(r"(?m)^    if: (?:>-\n((?:      .+\n)+)|(.+)$)", block)
        text = (condition.group(1) or condition.group(2)) if condition else ""
        out[job] = (re.findall(r"[\w-]+", needs.group(1)) if needs else [], " ".join(text.replace("${{", "").replace("}}", "").split()))
    return out


class Run:
    """一次运行:照 needs 的次序算每个作业跑不跑。ends 是跑起来的作业怎么收场(没写的都成功)。"""

    def __init__(self, ref, prebuilt="", live="require", ends=None, table=None):
        self.table, self.ref, self.attempt, self.results, self.outputs = table or job_table(RELEASE), ref, 1, {}, {}
        self.tag_outputs = {"prebuilt": prebuilt, "live_activity": live}
        self.go(self.table, ends or {})

    def above(self, job):
        out = set()
        for up in self.table[job][0]:
            out |= {up} | self.above(up)
        return out

    def go(self, jobs, ends):
        self.ran = []
        for job in self.table:
            if job not in jobs:
                continue
            needs, condition = self.table[job]
            assert all(n in self.results for n in needs), f"{job} stands before a job it needs"
            ups = [self.results[n] for n in self.above(job)]
            state = {"cancelled": lambda: False, "always": lambda: True, "success": lambda ups=ups: all(r == "success" for r in ups),
                     "failure": lambda ups=ups: "failure" in ups}
            if not re.search(r"\b(cancelled|always|success|failure)\(", condition):
                condition = f"success() && ({condition})" if condition else "success()"
            functions = {**state, "startsWith": lambda text, head: text.startswith(head)}
            if Expression(condition, self.look, functions).value():
                self.ran.append(job)
                self.results[job] = ends.get(job, "success")
                if self.results[job] == "success":
                    self.outputs[job] = self.tag_outputs if job == "tag" else {"attempt": str(self.attempt)} if job == "machines" else {}
            else:
                self.results[job] = "skipped"

    def look(self, name):
        if name == "github.ref":
            return self.ref
        if name == "github.run_attempt":
            return str(self.attempt)
        m = re.fullmatch(r"needs\.([\w-]+)\.(result|outputs\.(\w+))", name)
        assert m, name
        return self.results[m.group(1)] if m.group(2) == "result" else self.outputs.get(m.group(1), {}).get(m.group(3), "")

    def rerun_failed(self, ends=None):
        """「Re-run failed jobs」:没成的作业和它们下游的全部重算,别的保留上一次的结果和输出。"""
        lost = {j for j, r in self.results.items() if r in ("failure", "cancelled")}
        self.attempt += 1
        self.go([j for j in self.table if j in lost or self.above(j) & lost], ends or {})
        return self


TAG, BRANCH = "refs/tags/v1.17.0", "refs/heads/main"
BUILDING = ["tag", "checks", "live-activity", "machines", "slice-x86_64", "build", "intel-launch"]


class Jobs(unittest.TestCase):
    def test_every_job_is_known(self):
        self.assertEqual(set(job_table(RELEASE)), {*BUILDING, "publish"})

    def test_tag_with_a_prebuild(self):
        run = Run(TAG, prebuilt="100")
        self.assertEqual(run.ran, ["tag", "publish"])
        self.assertEqual(set(run.results.values()), {"success", "skipped"})

    def test_tag_without_a_prebuild(self):
        self.assertEqual(Run(TAG).ran, [*BUILDING, "publish"])

    def test_prebuild_and_dry_run(self):
        """两种手动运行跑的作业一样,都不公开。"""
        self.assertEqual(Run(BRANCH).ran, BUILDING)
        self.assertEqual(Run(BRANCH, prebuilt="100").ran, ["tag"])

    def test_publish_rerun_after_no_machine(self):
        run = Run(TAG, prebuilt="100", ends={"publish": "cancelled"})
        self.assertEqual(run.rerun_failed({"publish": "cancelled"}).ran, ["publish"])
        self.assertEqual(run.rerun_failed().ran, ["publish"])
        self.assertEqual(Run(TAG, ends={"publish": "cancelled"}).rerun_failed().ran, ["publish"])

    def test_from_scratch_every_gate_holds(self):
        """没有预编时,任何一道闸没过、被取消都不公开;补跑成功了才公开。"""
        for gate in ("tag", "checks", "live-activity", "build", "intel-launch"):
            for end in ("failure", "cancelled"):
                # 组件没编成时 build 自己停下(wait_for_live_activity.py)。
                ends = {gate: end, **({"build": "failure"} if gate == "live-activity" else {})}
                run = Run(TAG, ends=ends)
                self.assertNotIn("publish", run.ran, (gate, end))
                self.assertNotIn("publish", run.rerun_failed(ends).ran, (gate, end))
                self.assertIn("publish", run.rerun_failed().ran, (gate, end))

    def test_live_activity_lost_is_made_up_by_one_rerun(self):
        run = Run(TAG, ends={"live-activity": "cancelled", "build": "failure", "machines": "failure"})
        self.assertEqual(run.ran, ["tag", "checks", "live-activity", "machines", "build"])
        self.assertEqual(run.rerun_failed().ran, ["live-activity", "machines", "slice-x86_64", "build", "intel-launch", "publish"])

    def test_build_lost_keeps_the_components(self):
        run = Run(TAG, ends={"build": "cancelled", "machines": "failure"})
        self.assertEqual(run.rerun_failed().ran, ["machines", "slice-x86_64", "build", "intel-launch", "publish"])

    def test_publish_asks_for_each_gate_by_itself(self):
        """不靠「上游没过,下游自然跳过」:单独把一个结果换掉,publish 自己的条件就得不成立。"""
        run = Run(TAG)
        ask = lambda: Expression(run.table["publish"][1], run.look, {"cancelled": lambda: False, "startsWith": str.startswith}).value()  # noqa: E731
        self.assertTrue(ask())
        for gate in ("tag", "checks", "live-activity", "build", "intel-launch"):
            for result in ("failure", "cancelled", "skipped"):
                with mock.patch.dict(run.results, {gate: result}):
                    self.assertFalse(ask(), (gate, result))

    def test_optional_jobs_never_hold_a_release(self):
        for job in ("machines", "slice-x86_64"):
            for end in ("failure", "cancelled"):
                self.assertIn("publish", Run(TAG, ends={job: end}).ran, (job, end))

    def test_without_live_activity(self):
        self.assertEqual(Run(TAG, live="off").ran, [j for j in [*BUILDING, "publish"] if j != "live-activity"])
        self.assertEqual(Run(TAG, live="off", prebuilt="100").ran, ["tag", "publish"])

    def test_lost_tag_job_stops_everything(self):
        for end in ("failure", "cancelled"):
            self.assertEqual(Run(TAG, prebuilt="100", ends={"tag": end}).ran, ["tag"])


class Workflow(unittest.TestCase):
    blocks = job_blocks(RELEASE)

    def test_names_as_the_api_shows_them(self):
        name = lambda block: re.search(r"(?m)^    name: (.+)$", block).group(1)  # noqa: E731
        checks = [f"{name(self.blocks['checks'])} / {name(b)}" for b in job_blocks(CI).values()]
        launch, systems = name(self.blocks["intel-launch"]), re.search(r"(?m)^        os: \[(.+)\]$", self.blocks["intel-launch"]).group(1)
        launches = [launch.replace("${{ matrix.os }}", s) for s in systems.split(", ")]
        self.assertEqual(sorted([*checks, *launches, name(self.blocks["build"]), name(self.blocks["live-activity"])]),
                         sorted([*p.REQUIRED, p.LIVE_ACTIVITY, p.CHECKS_LIVE_ACTIVITY]))

    def test_same_files_as_the_release(self):
        publish = self.blocks["publish"]
        attached = re.findall(r"(?m)^            lyrimuse/dist/(.+)$", step(publish, "Create GitHub Release (draft)"))
        symbols = re.findall(r'--symbols "lyrimuse/dist/(.+?)"', step(publish, "Upload crash-report symbols to R2"))
        base = "${{ needs.tag.outputs.%s }}"
        named = {n.replace(base % "asset_base", p.asset_base(VERSION)).replace(base % "symbols_base", f"symbols-for-crash-reports-v{VERSION}")
                 for n in attached + symbols}
        self.assertEqual((len(attached), len(symbols), named), (9, 2, p.asset_names(VERSION)))
        self.assertIn('echo "asset_base=Lyrimuse-v${BUNDLE_VERSION}-macos"\n', self.blocks["tag"])
        self.assertIn('echo "symbols_base=symbols-for-crash-reports-v${BUNDLE_VERSION}"\n', self.blocks["tag"])

    def test_artifact_names(self):
        build = self.blocks["build"]
        for name, part in (("Upload workflow artifact", ""), ("Hand Sparkle's signing tools to the publish job", "-sparkle-tools"),
                           ("Upload the description", "-prebuilt")):
            self.assertIn("          name: ${{ needs.tag.outputs.asset_base }}%s-attempt${{ github.run_attempt }}\n" % part, step(build, name))
        self.assertIn(f'"$RUNNER_TEMP/{p.TOOLS}"', step(build, "Pack Sparkle's signing tools"))
        self.assertIn(f"/{p.MANIFEST}\n", step(build, "Upload the description"))
        self.assertGreater(build.index("- name: Describe the prebuild"), build.index("- name: Hand Sparkle's signing tools"))

    def test_kept_copies_are_what_publish_downloads(self):
        tag, publish = self.blocks["tag"], self.blocks["publish"]
        decide = step(tag, "Decide whether to publish the prebuilt packages")
        self.assertIn("NAME: ${{ steps.version.outputs.asset_base }}-reused\n", decide)
        self.assertIn("KEPT: ${{ steps.keep-dist.outcome == 'success' && steps.keep-tools.outcome == 'success' }}\n", decide)
        self.assertIn('if [ -n "$RUN" ] && [ "$KEPT" = true ]; then\n', decide)
        for name, ident, output, part, path in (
                ("Keep the prebuilt packages", "keep-dist", "dist_artifact", "", "/dist/*"),
                ("Keep the prebuild's Sparkle tools", "keep-tools", "sparkle_artifact", "-sparkle-tools", f"/tools/{p.TOOLS}")):
            keep = step(tag, name)
            self.assertIn(f"        id: {ident}\n        continue-on-error: true\n", keep)
            self.assertIn("asset_base }}-reused%s-attempt${{ github.run_attempt }}\n" % part, keep)
            self.assertIn("          path: ${{ steps.prebuilt.outputs.directory }}%s\n" % path, keep)
            self.assertIn('echo "%s=${NAME}%s-attempt${GITHUB_RUN_ATTEMPT}"\n' % (output, part), decide)
            self.assertIn("      %s: ${{ steps.reuse.outputs.%s }}\n" % (output, output), tag)
            self.assertIn("name: ${{ needs.tag.outputs.%s || needs.build.outputs.%s }}\n" % (output, output), publish)
        self.assertIn("      prebuilt: ${{ steps.reuse.outputs.run }}\n", tag)
        self.assertEqual(tag.count('echo "run='), 1)

    def test_lookup_only_on_tags_and_never_fatal(self):
        look = step(self.blocks["tag"], "Look for a prebuild of this commit")
        self.assertIn("        if: startsWith(github.ref, 'refs/tags/')\n", look)
        self.assertIn("        continue-on-error: true\n", look)
        self.assertIn('--commit "$(git rev-parse HEAD)"', look)
        self.assertIn("      actions: read\n", self.blocks["tag"])

    def test_everything_but_a_dry_run_is_signed_with_the_certificate(self):
        build = self.blocks["build"]
        self.assertIn("      LYRIMUSE_REQUIRE_STABLE_SIGNATURE: ${{ needs.tag.outputs.kind != 'dry-run' && '1' || '' }}\n", build)
        self.assertEqual(RELEASE.count("LYRIMUSE_REQUIRE_STABLE_SIGNATURE:"), 1)
        self.assertIn('if [ "$LYRIMUSE_REQUIRE_STABLE_SIGNATURE" = 1 ]; then\n', step(build, "Import release signing certificate"))
        for name in ("Refuse to rebuild a published release", "Pack Sparkle's signing tools", "Hand Sparkle's signing tools to the publish job"):
            self.assertIn("        if: needs.tag.outputs.kind != 'dry-run'\n", step(build, name))
        for name in ("Describe the prebuild", "Upload the description"):
            self.assertIn("        if: needs.tag.outputs.kind == 'prebuild'\n", step(build, name))
        self.assertIn("        if: steps.version.outputs.kind != 'dry-run'\n", step(self.blocks["tag"], "Refuse a version that is already published"))

    def test_typed_version_never_reaches_a_script_text(self):
        uses = [line.strip() for line in RELEASE.splitlines() if re.search(r"\binputs\b(?!:)", line.split("#")[0])]
        self.assertEqual(uses, ["run-name: ${{ inputs.version && format('Prebuild {0}', inputs.version) || '' }}",
                                "PREBUILD_VERSION: ${{ inputs.version }}"])

    def test_publishing_only_in_the_publish_job(self):
        """手动运行到不了 publish;别的作业里没有往外发东西的步骤和密钥。"""
        for job, block in self.blocks.items():
            if job != "publish":
                for word in ("mirror_to_r2", "action-gh-release", "gh release", "R2_SECRET", "SPARKLE_PRIVATE_KEY", "BUTLER", "DISCORD"):
                    self.assertNotIn(word, "\n".join(line for line in block.splitlines() if not line.strip().startswith("#")), (job, word))

    def test_checks_of_a_prebuild_are_not_cancelled_by_the_push_before_it(self):
        self.assertIn("  group: ci-${{ github.workflow }}-${{ github.ref }}\n", CI)


class Version(unittest.TestCase):
    """「Determine version string」那步的脚本原文真跑一遍。git 换成桩:提交校验在没有 .git 的目录里跑。"""

    def run_step(self, ref, typed):
        script = step(job_blocks(RELEASE)["tag"], "Determine version string").split("        run: |\n")[1]
        with tempfile.NamedTemporaryFile("r") as out:
            text = "git() { echo abc1234; }\n" + "\n".join(line[10:] for line in script.splitlines())
            done = p.subprocess.run(["bash", "-e", "-c", text], cwd=ROOT, capture_output=True, text=True,
                                    env={**os.environ, "GITHUB_REF": ref, "PREBUILD_VERSION": typed, "GITHUB_OUTPUT": out.name})
            return done.returncode, dict(line.split("=", 1) for line in out.read().splitlines())

    def test_kinds(self):
        tag, by_hand = self.run_step(TAG, ""), self.run_step(BRANCH, "1.17.0")
        self.assertEqual((tag[0], tag[1]["kind"], by_hand[0], by_hand[1]["kind"]), (0, "release", 0, "prebuild"))
        self.assertEqual({k: v for k, v in tag[1].items() if k != "kind"}, {k: v for k, v in by_hand[1].items() if k != "kind"})
        self.assertEqual(by_hand[1]["asset_base"], p.asset_base(VERSION))
        self.assertEqual(self.run_step(BRANCH, "v1.17.0"), by_hand)
        beta = self.run_step(BRANCH, "1.17.0-beta.2")[1]
        self.assertEqual((beta["version"], beta["build_version"], beta["is_prerelease"]), ("v1.17.0-beta.2", "1.17.0.102", "true"))

    def test_dry_run_is_unchanged(self):
        code, out = self.run_step(BRANCH, "")
        self.assertEqual((code, out["kind"], out["bundle_version"], out["build_version"]), (0, "dry-run", "1.0.0", "1.0.0.1000"))
        self.assertEqual(out["version"], "dev-abc1234")

    def test_refused(self):
        for typed in ("1.17", "1.17.0-dev", " ", "1.17.0 ", "vv1.17.0", '1.17.0"; echo x', "$(echo 1.17.0)", "1.17.0\nx=y"):
            self.assertEqual(self.run_step(BRANCH, typed), (1, {}), typed)
        self.assertEqual(self.run_step(TAG, "1.17.0"), (1, {}))


if __name__ == "__main__":
    unittest.main()
