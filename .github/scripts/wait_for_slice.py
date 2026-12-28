#!/usr/bin/env python3
"""Wait for the x86_64 slice that another job of the same release run compiles, and print its artifact's name.

The build job calls this after it has compiled its own half. The answer goes to GITHUB_OUTPUT as `artifact=<name>`;
empty means "compile that half here". Every outcome exits 0: the other job only saves time, it must never be able to
fail a release. Reads the run through `gh api` (GH_TOKEN with actions: read, GH_REPO, GITHUB_RUN_ID).

Waiting is worth it only while the other job is really running: it started compiling the same amount of code earlier
than we would now. A job still queued, lost (no machine within 15 minutes: `cancelled`) or failed is not waited for.
"""
import argparse
import json
import os
import subprocess
import sys
import time


def verdict(job):
    """take | wait | compile, for the job object the API returned (None = no such job)."""
    if job is None:
        return "compile"
    if job.get("status") == "completed":
        return "take" if job.get("conclusion") == "success" else "compile"
    return "wait" if job.get("status") == "in_progress" else "compile"


def newest_artifact(artifacts, prefix):
    """The run may hold one artifact per attempt; all were built from the same commit, the newest is taken."""
    found = [a for a in artifacts if a["name"].startswith(prefix) and not a.get("expired")]
    return max(found, key=lambda a: a["id"])["name"] if found else ""


def gh_api(path):
    done = subprocess.run(["gh", "api", path], capture_output=True, text=True, timeout=60)
    if done.returncode != 0:
        raise OSError(done.stderr.strip()[:300])
    return json.loads(done.stdout)


def job_named(jobs, name):
    return next((j for j in jobs if j["name"] == name), None)


def poll_until(ask, max_wait, poll, max_errors, sleep=time.sleep, clock=time.monotonic):
    """(the first answer of ask() that is not None, ""), or (None, why it gave up). Also used by wait_for_machines.py."""
    began, errors = clock(), 0
    while True:
        try:
            answer = ask()
            if answer is not None:
                return answer, ""
            errors = 0
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as e:
            errors += 1
            print(f"asking GitHub failed ({errors}/{max_errors}): {e}", file=sys.stderr)
            if errors >= max_errors:
                return None, "GitHub did not answer"
        if clock() - began >= max_wait:
            return None, f"still not done after {max_wait} s"
        sleep(poll)


def wait(run_path, job_name, prefix, max_wait, poll, api=gh_api, sleep=time.sleep, clock=time.monotonic, max_errors=5):
    """(artifact name or "", why)."""
    def ask():
        job = job_named(api(f"{run_path}/jobs?filter=latest&per_page=100")["jobs"], job_name)
        answer = verdict(job)
        if answer == "take":
            name = newest_artifact(api(f"{run_path}/artifacts?per_page=100")["artifacts"], prefix)
            return name, "it is ready" if name else "the job succeeded but its artifact is gone"
        if answer == "compile":
            state = "not in this run" if job is None else f"{job.get('status')} / {job.get('conclusion')}"
            return "", f"the other job is {state}"
        return None

    answer, gave_up = poll_until(ask, max_wait, poll, max_errors, sleep, clock)
    return answer or ("", gave_up)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--job", required=True, help="the other job's `name:`")
    ap.add_argument("--artifact-prefix", required=True)
    ap.add_argument("--max-wait", type=float, default=1800)
    ap.add_argument("--poll", type=float, default=15)
    a = ap.parse_args()
    run_path = f"repos/{os.environ['GH_REPO']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    began = time.monotonic()
    name, why = wait(run_path, a.job, a.artifact_prefix, a.max_wait, a.poll)
    waited = round(time.monotonic() - began)
    if name:
        print(f"using {name} after waiting {waited} s: {why}")
    else:
        print(f"::warning::compiling the x86_64 half on this machine, about 20 minutes longer ({why}; waited {waited} s)")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"artifact={name}\n")


if __name__ == "__main__":
    main()
