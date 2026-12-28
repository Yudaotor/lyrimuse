#!/usr/bin/env python3
"""wait_for_slice.py 的自测,和 release.yml / bergamot-cache.yml 里几处两头必须写得一样的约定。不连网,不到一秒。

约定错了都不会报错:作业名、产物名对不上时每次发版都悄悄在一台机器上编两半,缓存的路径或键对不上时每次都从头编 Bergamot。
"""
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import wait_for_slice as w  # noqa: E402

JOB = "Compile the x86_64 slice"
PREFIX = "slice-x86_64-attempt"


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
        for needs in re.findall(r"(?m)^    needs: (.+)$", self.release):
            self.assertNotIn("slice", needs)
        build = job_block(self.release, "build")
        for step in ("Wait for the x86_64 slice", "Download the x86_64 slice", "Unpack the x86_64 slice"):
            block = build[build.index(f"- name: {step}\n"):].split("\n\n")[0]
            self.assertIn("continue-on-error: true\n", block + "\n", step)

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
