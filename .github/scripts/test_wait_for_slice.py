#!/usr/bin/env python3
"""wait_for_slice.py、wait_for_live_activity.py、wait_for_machines.py 的自测,和 release.yml / bergamot-cache.yml 里几处两头必须写得一样的约定。不连网,不到一秒。

约定错了多半不会报错:作业名、产物名对不上时每次发版都悄悄在一台机器上编两半,缓存的路径或键对不上时每次都从头编 Bergamot。
"""
import contextlib
import io
import os
import re
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import wait_for_live_activity as la  # noqa: E402
import wait_for_machines as m  # noqa: E402
import wait_for_slice as w  # noqa: E402

JOB = "Compile the x86_64 slice"
PREFIX = "slice-x86_64-attempt"
BUILD = "Build, sign, package"
TESTS = "CI checks / 测试"
COMPONENT = "Build Live Activity components"
COMPONENT_PREFIX = "live-activity-attempt"


def read(*path):
    with open(os.path.join(ROOT, *path), encoding="utf-8") as f:
        return f.read()


class FakeRun:
    """每问一次作业状态走一步;停在最后一步。步骤是 (status, conclusion)、None(没有这个作业)或一个异常。"""

    def __init__(self, steps, artifacts=()):
        self.steps, self.artifacts, self.now, self.asked = list(steps), list(artifacts), 0.0, 0

    def api(self, path):
        if "/artifacts" in path:
            return {"artifacts": self.artifacts}
        self.asked += 1
        step = self.steps.pop(0) if len(self.steps) > 1 else self.steps[0]
        if isinstance(step, Exception):
            raise step
        jobs = [{"name": "Build, sign, package", "status": "in_progress", "conclusion": None}]
        if step:
            jobs.append({"name": JOB, "status": step[0], "conclusion": step[1]})
        return {"jobs": jobs}

    def sleep(self, seconds):
        self.now += seconds

    def wait(self, max_wait=600):
        return w.wait("repos/o/r/actions/runs/1", JOB, PREFIX, max_wait, 15, api=self.api, sleep=self.sleep, clock=lambda: self.now)[0]


def artifact(ident, name, expired=False):
    return {"id": ident, "name": name, "expired": expired}


ONE = [artifact(1, "live-activity-attempt1"), artifact(2, PREFIX + "1")]


class Wait(unittest.TestCase):
    def test_ready(self):
        run = FakeRun([("completed", "success")], ONE)
        self.assertEqual(run.wait(), PREFIX + "1")
        self.assertEqual(run.now, 0)

    def test_running_is_waited_for(self):
        run = FakeRun([("in_progress", None)] * 4 + [("completed", "success")], ONE)
        self.assertEqual(run.wait(), PREFIX + "1")
        self.assertEqual(run.now, 60)

    def test_lost_failed_queued_or_absent_is_not_waited_for(self):
        for step in [("completed", "failure"), ("completed", "cancelled"), ("completed", "skipped"), ("queued", None), None]:
            run = FakeRun([step], ONE)
            self.assertEqual((run.wait(), run.now), ("", 0), step)

    def test_fails_while_waiting(self):
        self.assertEqual(FakeRun([("in_progress", None), ("completed", "failure")], ONE).wait(), "")

    def test_gives_up_after_max_wait(self):
        run = FakeRun([("in_progress", None)], ONE)
        self.assertEqual(run.wait(max_wait=600), "")
        self.assertLessEqual(run.now, 615)

    def test_api_hiccup_is_retried(self):
        self.assertEqual(FakeRun([OSError("502"), ValueError("not json"), ("completed", "success")], ONE).wait(), PREFIX + "1")

    def test_api_down_gives_up(self):
        run = FakeRun([OSError("502")], ONE)
        self.assertEqual(run.wait(), "")
        self.assertEqual(run.asked, 5)

    def test_artifact_newest_not_expired_not_foreign(self):
        self.assertEqual(w.newest_artifact(ONE + [artifact(9, PREFIX + "3"), artifact(4, PREFIX + "2")], PREFIX), PREFIX + "3")
        self.assertEqual(w.newest_artifact([artifact(9, PREFIX + "3", True), artifact(4, PREFIX + "2")], PREFIX), PREFIX + "2")
        self.assertEqual(FakeRun([("completed", "success")], ONE[:1]).wait(), "")


QUEUED, RUNNING, LOST, FAILED, SKIPPED, DONE = (
    ("queued", None), ("in_progress", None), ("completed", "cancelled"), ("completed", "failure"), ("completed", "skipped"),
    ("completed", "success"))


class LiveActivity(unittest.TestCase):
    """必需的组件:还在排队也等,除了编成一律不往下走。每一步是那个作业的状态、None 或一个异常;停在最后一步。"""

    def ask(self, *steps, artifacts=ONE, max_wait=1500):
        steps, self.now, self.asked = list(steps), 0.0, 0

        def api(path):
            if path == "repos/o/r/actions/runs/1/artifacts?per_page=100":
                return {"artifacts": artifacts}
            self.assertEqual(path, "repos/o/r/actions/runs/1/attempts/2/jobs?per_page=100")
            self.asked += 1
            step = steps.pop(0) if len(steps) > 1 else steps[0]
            if isinstance(step, Exception):
                raise step
            return {"jobs": [{"name": BUILD, "status": "in_progress", "conclusion": None}]
                    + ([{"name": COMPONENT, "status": step[0], "conclusion": step[1]}] if step else [])}

        def sleep(seconds):
            self.now += seconds

        with contextlib.redirect_stderr(io.StringIO()):
            return la.wait("repos/o/r/actions/runs/1", "2", COMPONENT, COMPONENT_PREFIX, max_wait, 15, api=api, sleep=sleep,
                           clock=lambda: self.now)[0]

    def test_ready(self):
        self.assertEqual((self.ask(DONE), self.now), (COMPONENT_PREFIX + "1", 0))

    def test_queued_is_waited_for(self):
        for state in (QUEUED, RUNNING, None, ("waiting", None), ("pending", None), ("requested", None)):
            self.assertEqual((self.ask(state, state, DONE), self.now), (COMPONENT_PREFIX + "1", 30), state)

    def test_anything_but_success_stops_the_build(self):
        for end in (LOST, FAILED, SKIPPED, ("completed", "timed_out")):
            self.assertEqual((self.ask(QUEUED, end), self.now), ("", 15), end)

    def test_newest_artifact_that_is_still_there(self):
        two = ONE + [artifact(7, COMPONENT_PREFIX + "2")]
        self.assertEqual(self.ask(DONE, artifacts=two), COMPONENT_PREFIX + "2")
        for gone in ([], [artifact(1, COMPONENT_PREFIX + "1", True)], [artifact(2, PREFIX + "1")]):
            self.assertEqual((self.ask(DONE, artifacts=gone), self.now), ("", 0))

    def test_limits(self):
        self.assertEqual(self.ask(QUEUED, max_wait=1500), "")
        self.assertLessEqual(self.now, 1515)
        self.assertEqual(self.ask(*[OSError("502")] * 19, DONE), COMPONENT_PREFIX + "1")
        self.assertEqual((self.ask(OSError("502")), self.asked), ("", 20))

    def test_exit_code_and_output(self):
        env = {"GH_REPO": "o/r", "GITHUB_RUN_ID": "1", "GITHUB_RUN_ATTEMPT": "2"}
        for name, code, written in ((COMPONENT_PREFIX + "1", 0, f"artifact={COMPONENT_PREFIX}1\n"), ("", 1, "")):
            with tempfile.NamedTemporaryFile("r", encoding="utf-8") as out, \
                    mock.patch.dict(os.environ, {**env, "GITHUB_OUTPUT": out.name}), \
                    mock.patch.object(sys, "argv", ["wait_for_live_activity.py", "--job", COMPONENT, "--artifact-prefix", COMPONENT_PREFIX]), \
                    mock.patch.object(la, "wait", return_value=(name, "why")) as asked, \
                    contextlib.redirect_stdout(io.StringIO()) as log:
                self.assertEqual((la.main(), out.read()), (code, written))
                self.assertEqual("::error" in log.getvalue(), code == 1)
                self.assertEqual(asked.call_args.args[:4], ("repos/o/r/actions/runs/1", "2", COMPONENT, COMPONENT_PREFIX))


class Machines(unittest.TestCase):
    """必需的作业都拿到机器才放行。每一步是 (build 的状态, 测试的状态[, 实时活动作业的状态,不写 = 已编成]),None = 还没出现,或一个
    异常;停在最后一步。"""

    def ask(self, *steps, max_wait=600):
        steps, self.now, self.asked = list(steps), 0.0, 0

        def api(path):
            self.assertEqual(path, "repos/o/r/actions/runs/1/attempts/2/jobs?per_page=100")
            self.asked += 1
            step = steps.pop(0) if len(steps) > 1 else steps[0]
            if isinstance(step, Exception):
                raise step
            step = (*step, DONE)[:3]
            return {"jobs": [{"name": n, "status": s[0], "conclusion": s[1]} for n, s in zip((BUILD, TESTS, COMPONENT), step) if s]}

        def sleep(seconds):
            self.now += seconds

        with contextlib.redirect_stderr(io.StringIO()):
            return m.wait("repos/o/r/actions/runs/1/attempts/2", BUILD, COMPONENT, [TESTS], max_wait, 15, api=api, sleep=sleep,
                          clock=lambda: self.now)[0]

    def test_starts_only_when_both_have_machines(self):
        self.assertEqual(self.ask((RUNNING, RUNNING)), "start")
        self.assertEqual(self.now, 0)
        self.assertEqual(self.ask((QUEUED, QUEUED), (QUEUED, RUNNING), (RUNNING, RUNNING)), "start")
        self.assertEqual(self.now, 30)
        self.assertEqual(self.ask((QUEUED, QUEUED), (RUNNING, QUEUED), (RUNNING, DONE)), "start")
        self.assertEqual(self.now, 30)

    def test_not_listed_yet_is_not_a_machine(self):
        self.assertEqual(self.ask((None, None), (None, RUNNING), (None, DONE), (QUEUED, DONE), (RUNNING, DONE)), "start")
        self.assertEqual(self.now, 60)
        self.assertEqual(self.ask((RUNNING, None), (RUNNING, QUEUED), (RUNNING, RUNNING)), "start")
        self.assertEqual(self.now, 30)

    def test_other_waiting_states_are_not_a_machine(self):
        for state in ("waiting", "pending", "requested"):
            self.assertEqual(self.ask((RUNNING, (state, None))), "", state)
            self.assertEqual(self.ask(((state, None), RUNNING)), "", state)

    def test_tests_lost_while_the_build_runs(self):
        for tests in (LOST, FAILED):
            self.assertEqual(self.ask((RUNNING, QUEUED), (RUNNING, tests)), "start")

    def test_build_lost_starts_nothing(self):
        for build in (LOST, FAILED, SKIPPED):
            for tests in (QUEUED, RUNNING, LOST, None):
                self.assertEqual((self.ask((build, tests)), self.now), ("lost", 0))

    def test_components_need_a_machine_first(self):
        self.assertEqual(self.ask((RUNNING, RUNNING, None), (RUNNING, RUNNING, QUEUED), (RUNNING, RUNNING, RUNNING)), "start")
        self.assertEqual(self.now, 30)
        self.assertEqual((self.ask((RUNNING, RUNNING, SKIPPED)), self.now), ("start", 0))

    def test_components_lost_starts_nothing(self):
        """build 还在编,但等不到组件一定会停:这时放切片去编,只会拖住重跑。"""
        for end in (LOST, FAILED):
            for build in (RUNNING, QUEUED, None):
                self.assertEqual((self.ask((build, RUNNING, end)), self.now), ("lost", 0))
            self.assertEqual(self.ask((DONE, RUNNING, end)), "skip")

    def test_build_already_done_needs_no_slice(self):
        self.assertEqual((self.ask((DONE, QUEUED)), self.now), ("skip", 0))

    def test_timeout(self):
        self.assertEqual(self.ask((QUEUED, QUEUED), max_wait=600), "")
        self.assertLessEqual(self.now, 615)

    def test_api_errors(self):
        self.assertEqual(self.ask(*[OSError("502")] * 19, (RUNNING, RUNNING)), "start")
        self.assertEqual(self.ask(OSError("502"), max_wait=3600), "")
        self.assertEqual(self.asked, 20)

    def test_exit_code_and_output(self):
        """只有 build 没了才退出 1,只有放行才写输出。"""
        env = {"GH_REPO": "o/r", "GITHUB_RUN_ID": "1", "GITHUB_RUN_ATTEMPT": "2"}
        for answer, code, written in (("start", 0, "attempt=2\n"), ("skip", 0, ""), ("lost", 1, ""), ("", 0, "")):
            with tempfile.NamedTemporaryFile("r", encoding="utf-8") as out, \
                    mock.patch.dict(os.environ, {**env, "GITHUB_OUTPUT": out.name}), \
                    mock.patch.object(sys, "argv", ["wait_for_machines.py", "--build", BUILD, "--component", COMPONENT, "--also", TESTS]), \
                    mock.patch.object(m, "wait", return_value=(answer, "why")) as asked, \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual((m.main(), out.read()), (code, written), answer)
                self.assertEqual(asked.call_args.args[:4], ("repos/o/r/actions/runs/1/attempts/2", BUILD, COMPONENT, [TESTS]))


def job_block(workflow, job):
    """一个作业从它的键到下一个同级键(或文件末尾)的文本。"""
    m = re.search(rf"(?ms)^  {re.escape(job)}:\n.*?(?=^  \S|\Z)", workflow)
    assert m, f"no job {job}"
    return m.group(0)


def cache_pairs(text):
    """每个缓存步骤的 (path, key),矩阵的架构展开成具体的两种。"""
    out = set()
    for path, key in re.findall(r"uses: actions/cache[^\n]*\n\s+with:\n\s+path: ([^\n]+)\n\s+key: ([^\n]+)", text):
        for arch in ("arm64", "x86_64"):
            out.add(tuple(v.replace("${{ matrix.arch }}", arch) for v in (path, key)))
    return out


class Workflows(unittest.TestCase):
    release = read(".github", "workflows", "release.yml")
    cache = read(".github", "workflows", "bergamot-cache.yml")
    ci = read(".github", "workflows", "ci.yml")

    def test_slice_job_and_waiter_agree(self):
        slice_job, build = job_block(self.release, "slice-x86_64"), job_block(self.release, "build")
        self.assertIn(f"    name: {JOB}\n", slice_job)
        self.assertIn(f"name: {PREFIX}${{{{ github.run_attempt }}}}\n", slice_job)
        self.assertIn(f'wait_for_slice.py --job "{JOB}" --artifact-prefix {PREFIX}\n', build)
        self.assertIn('--slices x86_64 "$RUNNER_TEMP/slices/x86_64"', slice_job)
        self.assertIn('tar -cf "$RUNNER_TEMP/slice-x86_64.tar" -C "$RUNNER_TEMP/slices" x86_64', slice_job)
        self.assertIn('--slices arm64 "$RUNNER_TEMP/slices/arm64"', build)
        self.assertIn('tar -xf "$RUNNER_TEMP/slice-x86_64/slice-x86_64.tar" -C "$RUNNER_TEMP/slices"', build)
        self.assertIn("LYRIMUSE_SLICES_DIR: ${{ runner.temp }}/slices\n", build)

    def test_both_halves_get_the_same_version_and_image(self):
        slice_job, build = job_block(self.release, "slice-x86_64"), job_block(self.release, "build")
        line = "LYRIMUSE_VERSION: ${{ needs.tag.outputs.bundle_version }}\n"
        self.assertIn(line, slice_job)
        self.assertIn(line, build)
        self.assertIn('LYRIMUSE_VERSION="${{ needs.tag.outputs.bundle_version }}" ./lyrimuse/package.sh', build)
        images = [re.search(r"(?m)^    runs-on: (\S+)$", b).group(1) for b in (slice_job, build, job_block(self.cache, "compile"))]
        self.assertEqual(len(set(images)), 1, images)

    def test_slice_job_can_never_block_a_release_and_holds_no_secrets(self):
        slice_job = job_block(self.release, "slice-x86_64")
        self.assertIn("    continue-on-error: true\n", slice_job)
        self.assertNotIn("secrets.", slice_job)
        for job, needs in self.needs().items():
            self.assertNotIn("slice-x86_64", needs, job)
        build = job_block(self.release, "build")
        for step in ("Wait for the x86_64 slice", "Download the x86_64 slice", "Unpack the x86_64 slice"):
            block = build[build.index(f"- name: {step}\n"):].split("\n\n")[0]
            self.assertIn("continue-on-error: true\n", block + "\n", step)

    def test_build_compiles_meanwhile_and_stops_without_the_components(self):
        job, build = job_block(self.release, "live-activity"), job_block(self.release, "build")
        self.assertIn(f"    name: {COMPONENT}\n", job)
        self.assertIn(f"name: {COMPONENT_PREFIX}${{{{ github.run_attempt }}}}\n", job)
        self.assertEqual(self.needs()["build"], ["tag"])
        steps = [build[build.index(f"- name: {name}\n"):].split("\n\n")[0] + "\n" for name in (
            "Compile the arm64 slice", "Wait for the Live Activity components", "Fetch the Live Activity components",
            "Wait for the x86_64 slice", "Build + package release assets")]
        self.assertEqual([build.index(s) for s in steps], sorted(build.index(s) for s in steps))
        for step in steps[1:3]:
            self.assertIn("        if: env.LYRIMUSE_LIVE_ACTIVITY != 'off'\n", step)
        for step in (*steps[:3], steps[4]):
            self.assertNotIn("continue-on-error", step)
        self.assertIn("        id: live-activity\n", steps[1])
        self.assertIn(f'wait_for_live_activity.py --job "{COMPONENT}" --artifact-prefix {COMPONENT_PREFIX}\n', steps[1])
        self.assertIn("          name: ${{ steps.live-activity.outputs.artifact }}\n          path: ${{ runner.temp }}/live-activity\n", steps[2])
        self.assertIn("LYRIMUSE_LIVE_ACTIVITY_DIR: ${{ runner.temp }}/live-activity\n", steps[4])

    def needs(self):
        """每个作业 needs 里写的名字。"""
        out = {}
        for job in re.findall(r"(?m)^  ([\w-]+):$", self.release[self.release.index("\njobs:\n"):]):
            found = re.search(r"(?m)^    needs: (.+)$", job_block(self.release, job))
            out[job] = re.findall(r"[\w-]+", found.group(1)) if found else []
        return out

    def test_slice_job_queues_after_every_required_job_on_the_same_machines(self):
        needs, gate, slice_job = self.needs(), job_block(self.release, "machines"), job_block(self.release, "slice-x86_64")
        self.assertEqual([job for job, names in needs.items() if "machines" in names], ["slice-x86_64"])
        self.assertIn("    if: needs.machines.outputs.attempt == github.run_attempt\n", slice_job)
        self.assertIn("      attempt: ${{ steps.wait.outputs.attempt }}\n", gate)
        self.assertIn("        id: wait\n", gate)
        self.assertIn("    runs-on: ubuntu-latest\n", gate)
        self.assertIn("      actions: read\n", gate)
        self.assertNotRegex(gate, r"(?m)^ +continue-on-error:")
        self.assertIn(f'wait_for_machines.py --build "{BUILD}" --component "{COMPONENT}" --also "{TESTS}"\n', gate)

        # 接口里的名字:本文件的作业就是它的 name,被调用的工作流里的是「调用方 name / 它的 name」。
        image = re.search(r"(?m)^    runs-on: (\S+)$", slice_job).group(1)
        name = lambda block: re.search(r"(?m)^    name: (.+)$", block).group(1)  # noqa: E731
        same = []
        for job in needs:
            block = job_block(self.release, job)
            if "    uses: ./.github/workflows/ci.yml\n" in block:
                for inner in re.findall(r"(?m)^  ([\w-]+):$", self.ci[self.ci.index("\njobs:\n"):]):
                    if f"    runs-on: {image}\n" in job_block(self.ci, inner):
                        same.append(f"{name(block)} / {name(job_block(self.ci, inner))}")
            elif f"    runs-on: {image}\n" in block and job not in ("slice-x86_64", "publish"):
                same.append(name(block))
        self.assertEqual(sorted(same), sorted([BUILD, TESTS]))
        self.assertIn("build", needs["publish"])

    def test_build_script_makes_and_takes_the_same_programs(self):
        build, slices = read("lyrimuse", "build.sh"), read("lyrimuse", "scripts", "slices.sh")
        names = [re.search(rf'(?m)^{v}="([^"]+)"$', build).group(1) for v in ("ENGINE_NAME", "PLUGIN_HOST_NAME")]
        self.assertIn(f"SLICE_GO_PROGRAMS=({' '.join(names)})\n", slices)
        self.assertIn("SLICE_SWIFT_PROGRAMS=(lyrimuse lyrics-translate lyrics-romanize)\n", slices)
        self.assertLess(build.index('slice_seal "$SLICES_OUT"'), build.index('echo "==> assembling .app bundle"'))

    def test_release_reads_exactly_the_caches_main_writes(self):
        written = cache_pairs(job_block(self.cache, "compile"))
        self.assertEqual(len(written), 2)
        self.assertEqual(cache_pairs(job_block(self.cache, "refresh")), written)
        self.assertEqual(cache_pairs(job_block(self.release, "build")), written)
        self.assertLess(cache_pairs(job_block(self.release, "slice-x86_64")), written)
        helper = read("lyrimuse", "native", "bergamot", "build-helper.sh")
        self.assertIn('PREBUILT="$CACHE/$(cache_key)-$ARCH/$PRODUCT"', helper)
        self.assertIn("$HOME/Library/Caches/lyrimuse-bergamot}", helper)

    def test_only_main_writes_the_caches(self):
        self.assertNotRegex(self.release, r"uses: actions/cache(/save)?@")
        self.assertIn("    branches: [main]\n", self.cache)
        for job in ("refresh", "compile"):
            self.assertRegex(job_block(self.cache, job), r"(?m)^    if: github\.ref == 'refs/heads/main'")
        self.assertNotIn("pull_request", self.cache)


if __name__ == "__main__":
    unittest.main()
