#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_appcast.py 的自测:拿跟 release.yml 同形状的 appcast,逐个改坏一处,看它报不报。不连网。

    python3 -B .github/scripts/test_check_appcast.py     # 全过打 OK,否则非零退出

appcast 错了用户那边只显示「已是最新」,发出去之前只有 check_appcast.py 拦得住,所以它认不认得出错要自己守着。
重点是三个安装包怎么分:Apple 芯片那条在前、带 hardwareRequirements,Intel 那条在后、不带,兼容包(-universal)一处都不许出现。
"""
from __future__ import annotations

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_appcast as c  # noqa: E402

TAG, DISPLAY, BUILD = "v1.17.0", "1.17.0", "1.17.0.1000"
GH = f"https://github.com/Yudaotor/lyrimuse/releases/download/{TAG}"
HW = "      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n"


def delta(suffix: str, old: str = "1.16.0") -> str:
    """增量包只在 R2,Apple 芯片那份的文件名不带后缀。"""
    return (f'        <enclosure url="{c.MIRROR_BASE}/{TAG}/Lyrimuse-{TAG}-macos{suffix}-from-v{old}.delta" '
            f'sparkle:version="{BUILD}" sparkle:shortVersionString="{DISPLAY}" sparkle:deltaFrom="{old}.1000" '
            'sparkle:deltaFromSparkleExecutableSize="123" sparkle:deltaFromSparkleLocales="en" '
            'sparkle:edSignature="ZGVsdGFzaWc=" length="10" type="application/octet-stream" />\n')


def item(suffix: str, hw: str, deltas: str = "", ext: str = ".tar.xz") -> str:
    block = f"      <sparkle:deltas>\n{deltas}      </sparkle:deltas>\n" if deltas else ""
    return ("    <item>\n"
            f"      <title>{TAG}</title>\n"
            f"      <sparkle:version>{BUILD}</sparkle:version>\n"
            f"      <sparkle:shortVersionString>{DISPLAY}</sparkle:shortVersionString>\n{hw}"
            f'      <enclosure url="{GH}/Lyrimuse-{TAG}-macos{suffix}{ext}" sparkle:version="{BUILD}" '
            'sparkle:edSignature="c2ln" length="20" type="application/octet-stream" />\n'
            f"{block}    </item>\n")


APPLE = "-apple-silicon"
ARM, INTEL = item(APPLE, HW, delta("")), item("-intel", "", delta("-intel"))


class AppcastTests(unittest.TestCase):
    def check(self, *items: str, bare: bool = False) -> str:
        """bare = 只传文件名,不带 tag / 版本那几个参数。"""
        text = ('<?xml version="1.0" encoding="utf-8"?>\n'
                f'<rss version="2.0" xmlns:sparkle="{c.SPARKLE_NS}">\n  <channel>\n' + "".join(items) + "  </channel>\n</rss>\n")
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "appcast.xml")
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            extra = {} if bare else dict(tag=TAG, display_version=DISPLAY, build_version=BUILD, prerelease=False)
            return "\n".join(c.check(path, **extra))

    def test_the_shape_release_yml_writes_passes(self):
        self.assertEqual(self.check(ARM, INTEL), "")
        self.assertEqual(self.check(ARM, INTEL, bare=True), "")

    def test_the_apple_silicon_archive_carries_its_chip_in_the_name(self):
        """不带后缀的是 1.16.0 及更早的名字,Release 上没有这个文件,Apple 芯片用户会更新不了。"""
        self.assertIn(f"更新包文件名应为 Lyrimuse-{TAG}-macos-apple-silicon.tar.xz", self.check(item("", HW), INTEL))

    def test_swapped_items_are_refused(self):
        self.assertIn("两个 item 顺序反了", self.check(INTEL, ARM))

    def test_a_missing_or_extra_item_is_refused(self):
        self.assertIn("item 数应为 2", self.check(ARM))
        self.assertIn("item 数应为 2", self.check(ARM, INTEL, item("-universal", "")))

    def test_the_universal_package_never_enters_the_feed(self):
        for bare in (False, True):
            self.assertIn("只给手动下载", self.check(ARM, item("-universal", ""), bare=bare), "顶替 Intel 那条")
            self.assertIn("只给手动下载", self.check(item("-universal", HW), INTEL, bare=bare), "顶替 Apple 芯片那条")
        self.assertIn("兼容包不进 appcast", self.check(item(APPLE, HW, delta("-universal")), INTEL))

    def test_the_intel_item_must_not_require_arm64(self):
        self.assertIn("不该带 hardwareRequirements", self.check(ARM, item("-intel", HW)))

    def test_the_arm64_item_must_require_arm64_as_a_child_element(self):
        self.assertIn("必须且只能带一个 hardwareRequirements=arm64", self.check(item(APPLE, ""), INTEL))
        as_attribute = item(APPLE, "").replace("<enclosure ", '<enclosure sparkle:hardwareRequirements="arm64" ')
        self.assertIn("写成了 <enclosure> 的属性", self.check(as_attribute, INTEL))

    def test_deltas_of_the_other_architecture_are_refused(self):
        self.assertIn("架构跟所在 item 不一致", self.check(item(APPLE, HW, delta("-intel")), INTEL))
        self.assertIn("架构跟所在 item 不一致", self.check(ARM, item("-intel", "", delta(""))))

    def test_a_dmg_or_zip_enclosure_is_refused(self):
        for ext in (".dmg", ".zip"):
            self.assertIn("enclosure url 不是 .tar.xz", self.check(ARM, item("-intel", "", ext=ext)))


if __name__ == "__main__":
    unittest.main()
