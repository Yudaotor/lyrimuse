#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""安装包的文件名:package.sh 打出来的、release.yml 要传的、prebuilt.py 认的是同一批,读旧版本的地方认得出旧名。不连网。

    python3 -B .github/scripts/test_asset_names.py     # 全过打 OK,否则非零退出

Apple 芯片的四个文件从 1.16.0 的下一版起叫 -macos-apple-silicon.*,1.16.0 及更早叫 -macos.*,已发的不改名。
跑的是各脚本和 release.yml 里的原文,gh、BinaryDelta、sign_update、codesign 是假的。见 docs/features 15 章决策 217。
"""
from __future__ import annotations

import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import make_deltas  # noqa: E402
import prebuilt  # noqa: E402

VERSION = "1.17.0"
ARM = f"Lyrimuse-v{VERSION}-macos-apple-silicon"

# 跟真的一样:给几个 --pattern 时下对得上的,一个都对不上才失败。
FAKE_GH = r'''#!/bin/bash
case "$1 $2" in
  "release list") cat "$FAKE/releases.json" ;;
  "release view") echo "$FAKE_LATEST" ;;
  "release download")
    tag="$3"; names=(); while [ $# -gt 0 ]; do case "$1" in -p|--pattern) names+=("$2"); shift ;; -D|--dir) dir="$2"; shift ;; esac; shift; done
    hit=""; mkdir -p "$dir"
    for n in "${names[@]}"; do if [ -f "$FAKE/release/$tag/$n" ]; then cp "$FAKE/release/$tag/$n" "$dir/"; hit=1; fi; done
    if [ -z "$hit" ]; then echo "no assets match the file pattern" >&2; exit 1; fi ;;
esac
'''
# create 把新包整个打进增量,apply 解出来:只看走没走到、结果对不对,不看大小。
FAKE_BINARY_DELTA = r'''#!/bin/bash
if [ "$1" = create ]; then /usr/bin/tar -cf "$6" -C "$5" . && exit; fi
mkdir "$3" && /usr/bin/tar -xpf "$4" -C "$3"
'''


def read(*path: str) -> str:
    with open(os.path.join(ROOT, *path), encoding="utf-8") as f:
        return f.read()


def step_script(name: str) -> str:
    """release.yml 里一个步骤的 run 原文。"""
    body = read(".github/workflows/release.yml").split(f"      - name: {name}\n", 1)[1].split("\n      - name: ", 1)[0]
    lines = []
    for line in body.split("        run: |\n", 1)[1].splitlines():
        if line.strip() and not line.startswith(" " * 10):
            break
        lines.append(line[10:])
    return "\n".join(lines)


class Packaging(unittest.TestCase):
    def packaged(self) -> list[str]:
        """拿 package.sh 的 VARIANTS 和拼名字那几行原文算出一次发版的文件,不编译。"""
        sh = read("lyrimuse/package.sh")
        variants = re.search(r"(?ms)^VARIANTS=\(\n.*?^\)$", sh).group(0)
        base = re.search(r'(?m)^  base="Lyrimuse-.*"$', sh).group(0)
        symbols = re.search(r'(?m)^  if \[ "\$arch" = arm64 \]; then name=.*; fi$', sh).group(0)
        script = f'''{variants}
for v in "${{VARIANTS[@]}}"; do
  IFS='|' read -r suffix want formats volname <<< "$v"
{base}
  for f in $formats; do echo "$base.$f"; if [ "$f" = zip ]; then echo "$base.zip.sha256"; fi; done
done
for arch in arm64 x86_64; do
{symbols}
  echo "$name"
done'''
        out = subprocess.run(["bash", "-eu", "-c", script], env={"VERSION": VERSION, "PATH": "/usr/bin:/bin"},
                             capture_output=True, text=True, check=True).stdout.split()
        for kind in ("zip", "zip.sha256", "tar.xz", "dmg"):
            self.assertIn(f'show_size "$base.{kind}"', sh)
        return out

    def test_package_sh_makes_what_the_release_expects(self):
        names = self.packaged()
        self.assertEqual(len(names), len(set(names)))
        self.assertEqual(set(names), prebuilt.asset_names(VERSION))

    def test_github_lists_apple_silicon_then_intel_then_universal(self):
        """GitHub 的附件列表按文件名字母序、不分大小写排,显示名不影响顺序。"""
        listed = sorted([n for n in self.packaged() if n.startswith("Lyrimuse-")] + ["appcast.xml"], key=str.lower)
        chips = [re.search(r"-macos(.*?)\.(?:dmg|zip|tar)", n) for n in listed]
        self.assertEqual([m.group(1) if m else "" for m in chips], ["", *["-apple-silicon"] * 4, *["-intel"] * 4, "-universal"])

    def test_release_yml_never_uses_the_old_name(self):
        yml = read(".github/workflows/release.yml")
        self.assertEqual(re.findall(r"(?:asset_base \}\}|\$\{?BASE\}?)\.(?:dmg|zip|tar)[\w.]*", yml), [])
        for kind, times in (("tar.xz", 5), ("zip", 3), ("zip.sha256", 2), ("dmg", 3)):
            self.assertEqual(len(re.findall(rf"(?:asset_base \}}\}}|\$BASE)-apple-silicon\.{re.escape(kind)}(?![\w.])", yml)), times, kind)


class PreviousRelease(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name
        for name, text in (("gh", FAKE_GH), ("BinaryDelta", FAKE_BINARY_DELTA), ("sign_update", "#!/bin/sh\necho c2ln\n"),
                           ("codesign", "#!/bin/sh\nexit 0\n")):
            path = self.path("bin", name)
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            os.chmod(path, 0o755)
        self.env = {**os.environ, "PATH": f"{self.dir}/bin:{os.path.dirname(sys.executable)}:/usr/bin:/bin", "FAKE": self.dir,
                    "SPARKLE_PRIVATE_KEY": "k", "GITHUB_ACTIONS": "", "HOME": self.dir, "RUNNER_TEMP": self.path("runner", ""),
                    "GITHUB_OUTPUT": self.path("runner", "output")}

    def path(self, *parts: str) -> str:
        path = os.path.join(self.dir, *parts)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        return path

    def archive(self, path: str, build: str, note: str):
        """一个只有 make_deltas 会看的那几样东西的更新包。"""
        with tempfile.TemporaryDirectory() as tmp:
            versions = os.path.join(tmp, "Lyrimuse.app/Contents/Frameworks/Sparkle.framework/Versions/B")
            os.makedirs(os.path.join(versions, "Resources/en.lproj"))
            os.symlink("Versions/B/Sparkle", os.path.join(tmp, "Lyrimuse.app/Contents/Frameworks/Sparkle.framework/Sparkle"))
            for name, value in (("Sparkle", None), ("Resources/Info.plist", {"CFBundleShortVersionString": "2.10.1"})):
                with open(os.path.join(versions, name), "wb") as f:
                    f.write(plistlib.dumps(value) if value else b"sparkle")
            with open(os.path.join(tmp, "Lyrimuse.app/Contents/Info.plist"), "wb") as f:
                plistlib.dump({"CFBundleVersion": build}, f)
            with open(os.path.join(tmp, "Lyrimuse.app/Contents/note"), "w", encoding="utf-8") as f:
                f.write(note)
            subprocess.run(["/usr/bin/tar", "-cJf", path, "-C", tmp, "Lyrimuse.app"], check=True)

    def releases(self, **names: str):
        """已公开的版本:名字(下划线当点)→ 它的 Apple 芯片整包后缀。"""
        tags = {"v" + key.replace("_", "."): suffix for key, suffix in names.items()}
        with open(self.path("releases.json"), "w", encoding="utf-8") as f:
            f.write("[" + ",".join(f'{{"tagName":"{t}","isPrerelease":false}}' for t in tags) + "]")
        for tag, suffix in tags.items():
            self.archive(self.path("release", tag, f"Lyrimuse-{tag}-macos{suffix}.tar.xz"), tag[1:] + ".1000", f"arm {tag}")
            self.archive(self.path("release", tag, f"Lyrimuse-{tag}-macos-intel.tar.xz"), tag[1:] + ".1000", f"intel {tag}")

    def deltas(self, *extra: str) -> tuple[list[str], str]:
        """两种架构按 release.yml 的参数各做增量,返回 (deltas.txt, 输出)。大小上限放开:假的增量就是整个新包。"""
        self.archive(self.path("dist", f"{ARM}.tar.xz"), f"{VERSION}.1000", "arm new")
        self.archive(self.path("dist", f"Lyrimuse-v{VERSION}-macos-intel.tar.xz"), f"{VERSION}.1000", "intel new")
        code = f"import sys; sys.path.insert(0, {HERE!r}); import make_deltas as d; d.MAX_SHARE = 1e9; sys.exit(d.main())"
        done = subprocess.run([sys.executable, "-B", "-c", code, "--tag", f"v{VERSION}", "--dist", self.path("dist", ""),
                               "--out", self.path("out", ""), "--binary-delta", self.path("bin", "BinaryDelta"),
                               "--sign-update", self.path("bin", "sign_update"), *extra], env=self.env, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        with open(self.path("out", "deltas.txt"), encoding="utf-8") as f:
            return sorted(f.read().split()), done.stdout

    WANT = sorted(f"Lyrimuse-v{VERSION}-macos{chip}-from-v{old}.delta" for chip in ("", "-intel") for old in ("1.16.0", "1.16.1"))

    def test_deltas_from_an_old_name_and_a_new_one(self):
        self.releases(**{"1_16_0": "", "1_16_1": "-apple-silicon"})
        made, out = self.deltas()
        self.assertEqual(made, self.WANT, out)
        self.assertNotIn("warning", out)
        with open(self.path("out", "deltas-arm64.xml"), encoding="utf-8") as f:
            text = f.read()
        self.assertEqual(re.findall(r'sparkle:deltaFrom="([\d.]+)"', text), ["1.16.1.1000", "1.16.0.1000"])
        self.assertNotIn("intel", text)

    def test_deltas_from_a_local_folder(self):
        self.releases(**{"1_16_0": "", "1_16_1": "-apple-silicon"})
        for tag in ("v1.16.0", "v1.16.1"):
            shutil.copytree(self.path("release", tag), self.path("old"), dirs_exist_ok=True)
        made, out = self.deltas("--previous", "v1.16.0,v1.16.1", "--old-archives", self.path("old"))
        self.assertEqual(made, self.WANT, out)

    def test_a_release_without_the_archive_is_skipped_with_a_warning(self):
        self.releases(**{"1_16_0": ""})
        os.remove(self.path("release", "v1.16.0", "Lyrimuse-v1.16.0-macos.tar.xz"))
        made, out = self.deltas()
        self.assertEqual(made, [f"Lyrimuse-v{VERSION}-macos-intel-from-v1.16.0.delta"])
        self.assertIn("v1.16.0 没有 Lyrimuse-v1.16.0-macos-apple-silicon.tar.xz / Lyrimuse-v1.16.0-macos.tar.xz", out)

    def fetch_previous(self) -> str:
        """release.yml 取前一个 Release 的整包那一步(签名公钥跟它带的比),返回它交给下一步的路径。"""
        script = step_script("Fetch the previous release's update archive").replace("${{ needs.tag.outputs.version }}", f"v{VERSION}")
        self.assertNotIn("${{", script)
        open(self.env["GITHUB_OUTPUT"], "w").close()
        shutil.rmtree(self.path("runner", "previous"), ignore_errors=True)
        done = subprocess.run(["bash", "-e", "-c", "sleep() { :; }\n" + script], cwd=ROOT, env=self.env, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        with open(self.env["GITHUB_OUTPUT"], encoding="utf-8") as f:
            return f.read().strip()

    def test_signing_key_is_compared_with_either_name(self):
        for suffix in ("", "-apple-silicon"):
            shutil.rmtree(self.path("release", ""), ignore_errors=True)
            self.releases(**{"1_16_0": suffix})
            want = os.path.join(self.env["RUNNER_TEMP"], "previous", f"Lyrimuse-v1.16.0-macos{suffix}.tar.xz")
            self.assertEqual(os.path.normpath(self.fetch_previous().split("=", 1)[1]), os.path.normpath(want))
            self.assertTrue(os.path.isfile(want))

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("vtool"), "要 vtool")
    def test_ci_sdk_version_reads_either_name(self):
        for tag, suffix in (("v1.16.0", ""), ("v1.17.0", "-apple-silicon")):
            app = self.path("zip", tag, "Lyrimuse.app/Contents/MacOS/lyrimuse")
            shutil.copy("/usr/bin/true", app)
            subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", self.path("zip", tag, "Lyrimuse.app"),
                            self.path("release", tag, f"Lyrimuse-{tag}-macos{suffix}.zip")], check=True)
            done = subprocess.run(["bash", os.path.join(ROOT, "lyrimuse/scripts/ci-sdk-version.sh")], capture_output=True, text=True,
                                  env={**self.env, "FAKE_LATEST": tag, "PATH": self.env["PATH"] + ":" + os.path.dirname(shutil.which("vtool"))})
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertRegex(done.stdout, rf"^[\d.]+ release:{re.escape(tag)}$")


if __name__ == "__main__":
    unittest.main()
