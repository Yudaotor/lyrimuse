#!/usr/bin/env python3
"""Hold back the optional x86_64 slice job until the required macos-26 jobs of the same release run have machines.

macos-26 machines are handed out one by one and a job that gets none within 15 minutes is cancelled, so the slice job
must not stand in that queue next to a job the release needs. It starts only if this prints `attempt=<n>` to
GITHUB_OUTPUT, and it is worth starting only while the build job, the one that uses the slice, is running:

  start   the build job is running and no other required job is still queued
  wait    a required job is queued, or not listed yet
  skip    the build job has already succeeded (a rerun of other jobs)
  lost    the build job is over without success, or the Live Activity job is and the build job will stop for want of its
          components. The run has to be rerun, which GitHub allows only once every job is over, so nothing long may
          start now. Exits 1: "Re-run failed jobs" then runs this job and the slice again.

Giving up (timeout, GitHub does not answer) exits 0 without output: no slice, the build job compiles that half itself.
Reads the run through `gh api` (GH_TOKEN with actions: read, GH_REPO, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT).
"""
import argparse
import os
import sys
import time

from wait_for_slice import gh_api, job_named, poll_until


def decide(build, component, others):
    """start | wait | skip | lost, for the job objects the API returned (None = not listed)."""
    if build is not None and build.get("status") == "completed":
        return "skip" if build.get("conclusion") == "success" else "lost"
    # Skipped = this release goes without the component.
    if component is not None and component.get("status") == "completed" and component.get("conclusion") not in ("success", "skipped"):
        return "lost"
    has_machine = all(j is not None and j.get("status") in ("in_progress", "completed") for j in [build, component, *others])
    return "start" if has_machine else "wait"


def wait(attempt_path, build_name, component_name, other_names, max_wait, poll, api=gh_api, sleep=time.sleep, clock=time.monotonic, max_errors=20):
    """(start | skip | lost | "", why it gave up)."""
    def ask():
        jobs = api(f"{attempt_path}/jobs?per_page=100")["jobs"]
        answer = decide(job_named(jobs, build_name), job_named(jobs, component_name), [job_named(jobs, n) for n in other_names])
        return None if answer == "wait" else answer

    answer, gave_up = poll_until(ask, max_wait, poll, max_errors, sleep, clock)
    return answer or "", gave_up


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True, help="`name:` of the job that uses the slice")
    ap.add_argument("--component", required=True, help="`name:` of the job whose artifact the build job cannot do without")
    ap.add_argument("--also", action="append", default=[], help="name of another required job on the same kind of machine")
    ap.add_argument("--max-wait", type=float, default=3600)
    ap.add_argument("--poll", type=float, default=15)
    a = ap.parse_args()
    attempt = os.environ["GITHUB_RUN_ATTEMPT"]
    # This attempt only: right after a rerun starts, the jobs of the attempt before it must not be read as its own.
    path = f"repos/{os.environ['GH_REPO']}/actions/runs/{os.environ['GITHUB_RUN_ID']}/attempts/{attempt}"
    began = time.monotonic()
    answer, gave_up = wait(path, a.build, a.component, a.also, a.max_wait, a.poll)
    waited = round(time.monotonic() - began)
    if answer == "start":
        print(f"every required job has its machine after {waited} s, the x86_64 slice may queue now")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"attempt={attempt}\n")
    elif answer == "skip":
        print("the build job has already succeeded, no x86_64 slice needed")
    elif answer == "lost":
        print("::warning::the build job or the Live Activity job got no machine or failed; no x86_64 slice in this attempt. "
              "This job fails on purpose, so that re-running the failed jobs includes the slice")
        return 1
    else:
        print(f"::warning::no x86_64 slice, the build job compiles that half itself ({gave_up}; waited {waited} s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
