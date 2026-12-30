#!/usr/bin/env python3
"""Wait for the Live Activity components another job of the same release run compiles, and print their artifact's name.

The build job calls this after compiling arm64, before anything that takes long: the packages must carry the components,
so there is nothing to go on with when that job is lost. The opposite of wait_for_slice.py: a job still queued is waited
for (it gets a machine or is cancelled within 15 minutes), and every other outcome than its success exits 1. "Re-run failed
jobs" then runs that job and the build again. Writes `artifact=<name>` to GITHUB_OUTPUT.
Reads the run through `gh api` (GH_TOKEN with actions: read, GH_REPO, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT).
See docs/features chapter 15, decision 214.
"""
import argparse
import os
import sys
import time

from wait_for_slice import gh_api, job_named, newest_artifact, poll_until


def wait(run_path, attempt, job_name, prefix, max_wait, poll, api=gh_api, sleep=time.sleep, clock=time.monotonic, max_errors=20):
    """(artifact name or "", why)."""
    def ask():
        # This attempt's list also holds the jobs a rerun left alone, with the result they had.
        job = job_named(api(f"{run_path}/attempts/{attempt}/jobs?per_page=100")["jobs"], job_name)
        if job is None or job["status"] != "completed":
            return None
        if job["conclusion"] != "success":
            return "", f"the job \"{job_name}\" is {job['conclusion']}"
        # All of a run's attempts build the same commit; the job may have succeeded in an earlier one.
        name = newest_artifact(api(f"{run_path}/artifacts?per_page=100")["artifacts"], prefix)
        return name, "it is ready" if name else f"the job \"{job_name}\" succeeded but its artifact is gone"

    answer, gave_up = poll_until(ask, max_wait, poll, max_errors, sleep, clock)
    return answer or ("", gave_up)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--job", required=True, help="the other job's `name:`")
    ap.add_argument("--artifact-prefix", required=True)
    ap.add_argument("--max-wait", type=float, default=1500)
    ap.add_argument("--poll", type=float, default=15)
    a = ap.parse_args()
    began = time.monotonic()
    name, why = wait(f"repos/{os.environ['GH_REPO']}/actions/runs/{os.environ['GITHUB_RUN_ID']}", os.environ["GITHUB_RUN_ATTEMPT"],
                     a.job, a.artifact_prefix, a.max_wait, a.poll)
    waited = round(time.monotonic() - began)
    if not name:
        print(f"::error title=No Live Activity components::{why} (waited {waited} s). The packages must carry them, so this build stops "
              "here. If that job got no machine, \"Re-run failed jobs\" runs both again")
        return 1
    print(f"using {name} after waiting {waited} s: {why}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"artifact={name}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
