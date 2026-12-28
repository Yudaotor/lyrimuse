#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""push_to_itch.py 和 release.yml「Push to itch.io」那一步的自测:gh、butler 都是假的,不连网。

    python3 -B .github/scripts/test_push_to_itch.py     # 全过打 OK,否则非零退出

钉住:只推正式版;没有密钥就跳过;推不上去时那一步仍是绿的,只打 warning;密钥只给 butler;
推之前核对 sha256。跑的是从 release.yml 里取出来的那段脚本,不是抄一份。见 docs/features 15 章决策 211。
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import push_to_itch as p  # noqa: E402

KEY = "test-key-not-real"
STEP = "Push to itch.io"

FAKE_GH = r'''#!/bin/bash
echo "gh key=${BUTLER_API_KEY:-none} $*" >> "$FAKE/calls"
case "$1 $2" in
  "release view")
    if [ "$3" = "--json" ]; then echo "{\"tagName\":\"$FAKE_LATEST\"}"; else cat "$FAKE/release.json"; fi ;;
  "release download")
    while [ $# -gt 0 ]; do case "$1" in --dir) dir="$2" ;; --pattern) cp "$FAKE/assets/$2" "$dir/" ;; esac; shift; done ;;
esac
'''
FAKE_BUTLER = r'''#!/bin/bash
echo "butler key=${BUTLER_API_KEY:-none} gh=${GH_TOKEN:-none} $*" >> "$FAKE/calls"
case "$*" in *"$FAKE_BUTLER_FAILS"*) echo "butler: upload refused" >&2; exit 1 ;; esac
'''
# release.yml 里的 python3 换成这个:同一个脚本,只把重试间隔调成 0、butler 换成假的。
FAKE_PYTHON = '''#!/bin/bash
exec "{python}" -B -c '
import sys
sys.path.insert(0, "{here}")
import push_to_itch as p
p.WAITS = (0, 0)
p.fetch_butler = lambda work, clock: "{butler}"
assert sys.argv[1] == ".github/scripts/push_to_itch.py", sys.argv
sys.exit(p.main(sys.argv[2:]))
' "$@"
'''


def workflow() -> str:
    with open(os.path.join(ROOT, ".github/workflows/release.yml"), encoding="utf-8") as f:
        return f.read()


def step_text(yml: str, name: str) -> str:
    """一个步骤从 `- name:` 到下一个步骤(或文件末尾)的原文。"""
    m = re.search(rf"^      - name: {re.escape(name)}\n(?:(?!      - name: |  \S).*\n?)*", yml, re.M)
    assert m, f"release.yml has no step named {name}"
    return m.group(0)


def run_block(step: str) -> str:
    body = step.split("        run: |\n", 1)[1]
    return "".join(line[10:] if line.strip() else "\n" for line in body.splitlines(True))


class StepRun(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name
        os.makedirs(f"{self.dir}/bin")
        os.makedirs(f"{self.dir}/assets")
        butler = f"{self.dir}/butler"
        self.write(butler, FAKE_BUTLER, 0o755)
        self.write(f"{self.dir}/bin/gh", FAKE_GH, 0o755)
        self.write(f"{self.dir}/bin/python3", FAKE_PYTHON.format(python=sys.executable, here=HERE, butler=butler), 0o755)

    def write(self, path: str, text: str, mode: int = 0o644):
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(path, mode)

    def go(self, tag="v1.17.0", key=KEY, latest=None, draft=False, prerelease=False, butler_fails="<never>", corrupt="",
           arm="macos-apple-silicon"):
        assets = []
        for suffix in (arm, "macos-intel"):
            name = f"Lyrimuse-{tag}-{suffix}.zip"
            assets.append({"name": name})
            body = f"zip {suffix}"
            digest = hashlib.sha256(body.encode()).hexdigest()
            self.write(f"{self.dir}/assets/{name}", "damaged" if suffix == corrupt else body)
            self.write(f"{self.dir}/assets/{name}.sha256", f"{digest}  {name}\n")
        self.write(f"{self.dir}/release.json", json.dumps({"isDraft": draft, "isPrerelease": prerelease, "assets": assets}))
        script = run_block(step_text(workflow(), STEP)).replace("${{ needs.tag.outputs.version }}", tag)
        self.assertNotIn("${{", script)
        self.write(f"{self.dir}/step.sh", script)
        env = {"PATH": f"{self.dir}/bin:/usr/bin:/bin", "HOME": self.dir, "FAKE": self.dir, "GH_TOKEN": "gh-token",
               "FAKE_LATEST": latest or tag, "FAKE_BUTLER_FAILS": butler_fails, "BUTLER_API_KEY": key,
               "GITHUB_STEP_SUMMARY": f"{self.dir}/summary"}
        done = subprocess.run(["bash", "-e", f"{self.dir}/step.sh"], cwd=ROOT, env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertNotIn(KEY, done.stdout)
        self.calls = self.read("calls").splitlines()
        self.pushes = [c for c in self.calls if c.startswith("butler ")]
        return done

    def read(self, name: str) -> str:
        try:
            with open(f"{self.dir}/{name}", encoding="utf-8") as f:
                return f.read()
        except FileNotFoundError:
            return ""

    def test_success(self):
        done = self.go()
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertNotIn("::warning", done.stdout)
        self.assertEqual(len(self.pushes), 2, self.pushes)
        for call, (name, channel) in zip(self.pushes, (("Lyrimuse-v1.17.0-macos-apple-silicon.zip", "mac-apple-silicon"),
                                                       ("Lyrimuse-v1.17.0-macos-intel.zip", "mac-intel"))):
            self.assertRegex(call, rf"--userversion 1\.17\.0 \S+/{re.escape(name)} yudaotor/lyrimuse:{channel}$")
            self.assertIn(f"key={KEY} gh=none ", call)
        for call in self.calls:
            if call.startswith("gh "):
                self.assertIn("key=none", call)

    def test_a_release_with_the_old_name_can_still_be_pushed(self):
        """1.16.0 及更早的 Apple 芯片 zip 只到 -macos,手工补推旧版走同一条命令,频道不变。"""
        done = self.go(tag="v1.16.0", arm="macos")
        self.assertNotIn("::warning", done.stdout)
        self.assertRegex(self.pushes[0], r"/Lyrimuse-v1\.16\.0-macos\.zip yudaotor/lyrimuse:mac-apple-silicon$")
        self.assertEqual(len(self.pushes), 2, self.pushes)

    def test_push_failure_is_only_a_warning(self):
        done = self.go(butler_fails="mac-")
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertEqual(len(self.pushes), 6, "每个频道试三次")
        self.assertIn("::warning title=itch.io not updated::", done.stdout)
        self.assertNotIn("::error", done.stdout)
        self.assertIn("v1.17.0", self.read("summary"))

    def test_one_channel_failing_does_not_stop_the_other(self):
        done = self.go(butler_fails="mac-apple-silicon")
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertIn("::warning", done.stdout)
        self.assertIn("ok  yudaotor/lyrimuse:mac-intel", done.stdout)

    def test_missing_key_skips(self):
        done = self.go(key="")
        self.assertEqual((done.returncode, self.calls), (0, []), done.stdout)
        self.assertEqual(done.stdout.strip(), "BUTLER_API_KEY is not set; skipping itch.io")

    def test_prerelease_skips(self):
        done = self.go(tag="v1.17.0-beta.1")
        self.assertEqual((done.returncode, self.calls), (0, []), done.stdout)
        self.assertNotIn("::warning", done.stdout)
        done = self.go(prerelease=True)
        self.assertEqual((done.returncode, self.pushes), (0, []), done.stdout)
        self.assertNotIn("::warning", done.stdout)

    def test_draft_is_refused(self):
        done = self.go(draft=True)
        self.assertEqual((done.returncode, self.pushes), (0, []), done.stdout)
        self.assertIn("::warning", done.stdout)

    def test_older_than_latest_skips(self):
        done = self.go(tag="v1.9.2", latest="v1.10.0")
        self.assertEqual((done.returncode, self.pushes), (0, []), done.stdout)
        self.assertNotIn("::warning", done.stdout)

    def test_checksum_mismatch_is_not_pushed(self):
        done = self.go(corrupt="macos-apple-silicon")
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertEqual([c.rsplit(":", 1)[1] for c in self.pushes], ["mac-intel"])
        self.assertIn("::warning", done.stdout)


class WorkflowShape(unittest.TestCase):
    def setUp(self):
        self.yml = workflow()
        self.step = step_text(self.yml, STEP)

    def test_runs_last_and_only_after_a_public_stable_release(self):
        names = re.findall(r"^      - name: (.+)$", self.yml[self.yml.index("\n  publish:\n"):], re.M)
        self.assertEqual(names[-1], STEP, "排在 R2 镜像和 Discord 之后,它再慢也不耽误那两步")
        cond = re.search(r"^        if: (.+)$", self.step, re.M).group(1)
        for part in ("!cancelled()", "startsWith(github.ref, 'refs/tags/')", "steps.publish.outcome == 'success'",
                     "needs.tag.outputs.is_prerelease != 'true'"):
            self.assertIn(part, cond)
        self.assertNotIn("||", cond)

    def test_cannot_fail_the_job(self):
        self.assertIn("\n        continue-on-error: true\n", self.step)
        minutes = int(re.search(r"^        timeout-minutes: (\d+)$", self.step, re.M).group(1))
        self.assertGreater(minutes * 60, p.BUDGET)

    def test_key_is_only_given_to_this_step(self):
        self.assertEqual(self.yml.count("secrets.BUTLER_API_KEY"), 1)
        self.assertIn("BUTLER_API_KEY: ${{ secrets.BUTLER_API_KEY }}", self.step)


class PinnedButler(unittest.TestCase):
    def test_wrong_checksum_is_not_unpacked(self):
        with tempfile.TemporaryDirectory() as src, tempfile.TemporaryDirectory() as work:
            fake = os.path.join(src, "butler.zip")
            with zipfile.ZipFile(fake, "w") as z:
                z.writestr("butler", "#!/bin/sh\n")
            url, digest = p.BUTLER_URL, p.BUTLER_SHA256
            self.addCleanup(lambda: (setattr(p, "BUTLER_URL", url), setattr(p, "BUTLER_SHA256", digest)))
            p.BUTLER_URL = "file://" + fake
            with self.assertRaises(p.Failure):
                p.fetch_butler(work, p.Clock())
            self.assertFalse(os.path.exists(os.path.join(work, "butler")))
            p.BUTLER_SHA256 = p.sha256(fake)
            self.assertTrue(os.access(p.fetch_butler(work, p.Clock()), os.X_OK))


if __name__ == "__main__":
    unittest.main()
