#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mirror_to_r2.py 的自测:桶换成内存里的假 S3,不连网。

    python3 -B .github/scripts/test_mirror_to_r2.py     # 全过打 OK,否则非零退出

钉住几条发版安全约束:<tag>/ 和 symbols/ 下已有、内容不同的文件不改写(草稿阶段 --unpublished 例外,
但 <tag>/ 下已有 PUBLISHED 标记或整包时照样拒绝),拒绝时整批一个都不传;公开之后的两条路先写 PUBLISHED 标记;
latest / beta 不被更旧的版本盖掉,--rollback 才退回;预发布不写 latest;backfill 的自检可以放过缺文件的增量包;
dmg 跟整包同一批传到 <tag>/、同样不改写,只收这一版的三个文件名。
见 docs/features 15 章决策 172、174、176。
"""
from __future__ import annotations

import contextlib
import hashlib
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mirror_to_r2 as m  # noqa: E402

GH = m.GITHUB_DOWNLOAD
R2 = m.PUBLIC_BASE


class FakeS3:
    """只实现 mirror_to_r2 用到的五个方法;meta=False 模拟 wrangler 传的、没有 sha256 元数据的对象。"""

    def __init__(self):
        self.objects: dict[str, tuple[bytes, dict[str, str]]] = {}
        self.puts: list[str] = []
        self.types: dict[str, str] = {}
        self.deletes: list[str] = []

    def seed(self, key: str, body: bytes, meta: bool = True) -> None:
        extra = {"x-amz-meta-sha256": hashlib.sha256(body).hexdigest()} if meta else {}
        self.objects[key] = (body, extra)

    def put(self, key, body, content_type, cache, extra=None):
        self.puts.append(key)
        self.types[key] = content_type
        self.objects[key] = (body, dict(extra or {}))

    def head(self, key):
        if key not in self.objects:
            return None
        body, extra = self.objects[key]
        return {"content-length": str(len(body)), **extra}

    def get(self, key):
        return self.objects[key][0] if key in self.objects else None

    def delete(self, key):
        self.deletes.append(key)
        del self.objects[key]

    def list_keys(self, prefix):
        return sorted(k for k in self.objects if k.startswith(prefix))


def appcast(tag: str, deltas: dict[str, str] | None = None) -> str:
    """跟 release.yml 写的形状一样的 GitHub appcast;deltas = {架构: 增量文件名}。"""
    deltas = deltas or {}
    display = tag[1:]
    major, minor, patch = display.split("-")[0].split(".")
    build = f"{major}.{minor}.{patch}.{1000 if '-' not in tag else 1}"
    channel = "      <sparkle:channel>beta</sparkle:channel>\n" if "-" in tag else ""

    def item(arch: str) -> str:
        suffix = "-intel" if arch == "intel" else ""
        hw = "      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n" if arch == "arm64" else ""
        delta = ""
        if arch in deltas:
            delta = ("      <sparkle:deltas>\n"
                     f'        <enclosure url="{R2}/{tag}/{deltas[arch]}" sparkle:version="{build}" '
                     f'sparkle:shortVersionString="{display}" sparkle:deltaFrom="1.0.0.1000" '
                     'sparkle:deltaFromSparkleExecutableSize="123" sparkle:deltaFromSparkleLocales="en" '
                     'sparkle:edSignature="ZGVsdGFzaWc=" length="10" type="application/octet-stream" />\n'
                     "      </sparkle:deltas>\n")
        return ("    <item>\n"
                f"      <title>{tag}</title>\n"
                f"      <sparkle:version>{build}</sparkle:version>\n"
                f"      <sparkle:shortVersionString>{display}</sparkle:shortVersionString>\n"
                + channel + hw +
                f'      <enclosure url="{GH}/{tag}/Lyrimuse-{tag}-macos{suffix}.tar.xz" sparkle:version="{build}" '
                f'sparkle:edSignature="c2lnbmF0dXJl" length="20" type="application/octet-stream" />\n'
                + delta + "    </item>\n")

    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n'
            "  <channel>\n" + item("arm64") + item("intel") + "  </channel>\n</rss>\n")


class MirrorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.s3 = FakeS3()

    def file(self, name: str, body: bytes) -> str:
        path = os.path.join(self.tmp.name, name)
        with open(path, "wb") as f:
            f.write(body)
        return path

    def run_mirror(self, *argv: str) -> str:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            m.run(m.parse_args(list(argv)), self.s3)
        return out.getvalue()

    def refused(self, *argv: str) -> str:
        with self.assertRaises(SystemExit) as cm, contextlib.redirect_stdout(io.StringIO()):
            m.run(m.parse_args(list(argv)), self.s3)
        return str(cm.exception.code)

    def publish(self, tag: str, deltas: dict[str, str] | None = None, *extra: str, body: bytes = b"full") -> str:
        """公开之后那次 Mirror to R2:两个整包加 appcast 列的增量。"""
        args = ["--tag", tag, "--appcast", self.file(f"appcast-{tag}.xml", appcast(tag, deltas).encode())]
        for name in [f"Lyrimuse-{tag}-macos.tar.xz", f"Lyrimuse-{tag}-macos-intel.tar.xz", *(deltas or {}).values()]:
            args += ["--archive", self.file(name, body + name.encode())]
        return self.run_mirror(*args, *extra)

    # ---- <tag>/ 和 symbols/ 下的文件不改写 ----

    def test_published_refuses_different_bytes_and_uploads_nothing(self):
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"first build")
        delta = self.file("Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"rebuilt, other bytes")
        fresh = self.file("Lyrimuse-v1.16.0-macos-intel-from-v1.15.1.delta", b"new one")
        msg = self.refused("--tag", "v1.16.0", "--archive", fresh, "--archive", delta)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", msg)
        self.assertIn("没带 --unpublished", msg)
        self.assertEqual(self.s3.puts, [], "拒绝时同一批里新的文件也不传")
        self.assertEqual(self.s3.get("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta"), b"first build")

    def test_published_refuses_rewriting_symbols(self):
        self.s3.seed("lyrimuse/symbols/symbols-for-crash-reports-v1.16.0-arm64.zip", b"old symbols")
        sym = self.file("symbols-for-crash-reports-v1.16.0-arm64.zip", b"new symbols")
        self.refused("--tag", "v1.16.0", "--symbols", sym)
        self.assertEqual(self.s3.puts, [])

    def test_same_bytes_is_skipped(self):
        self.s3.seed("lyrimuse/v1.16.0/x-from-v1.15.1.delta", b"same")
        out = self.run_mirror("--tag", "v1.16.0", "--archive", self.file("x-from-v1.15.1.delta", b"same"))
        self.assertIn("已在", out)
        self.assertEqual(self.s3.puts, [])

    def test_object_without_sha_metadata_is_compared_by_content(self):
        self.s3.seed("lyrimuse/v1.16.0/x-from-v1.15.1.delta", b"same", meta=False)
        out = self.run_mirror("--tag", "v1.16.0", "--archive", self.file("x-from-v1.15.1.delta", b"same"))
        self.assertIn("已在", out)
        self.assertEqual(self.s3.puts, [])
        self.s3.seed("lyrimuse/v1.16.0/y-from-v1.15.1.delta", b"abcd", meta=False)
        self.refused("--tag", "v1.16.0", "--archive", self.file("y-from-v1.15.1.delta", b"wxyz"))

    def test_draft_rerun_replaces_earlier_attempt(self):
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"first attempt")
        self.s3.seed("lyrimuse/symbols/symbols-for-crash-reports-v1.16.0-arm64.zip", b"first attempt symbols")
        delta = self.file("Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"second attempt")
        sym = self.file("symbols-for-crash-reports-v1.16.0-arm64.zip", b"second attempt symbols")
        out = self.run_mirror("--tag", "v1.16.0", "--unpublished", "--archive", delta, "--symbols", sym)
        self.assertIn("替换", out)
        self.assertEqual(self.s3.get("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta"), b"second attempt")
        self.assertEqual(self.s3.get("lyrimuse/symbols/symbols-for-crash-reports-v1.16.0-arm64.zip"), b"second attempt symbols")
        head = self.s3.head("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta")
        self.assertEqual(head["x-amz-meta-sha256"], hashlib.sha256(b"second attempt").hexdigest())

    def test_draft_rerun_then_publish_reuses_the_rerun_deltas(self):
        name = "Lyrimuse-v1.16.0-macos-from-v1.15.1.delta"
        self.s3.seed(f"lyrimuse/v1.16.0/{name}", b"first attempt")
        self.run_mirror("--tag", "v1.16.0", "--unpublished", "--archive", self.file(name, b"fullLyrimuse-v1.16.0-macos-from-v1.15.1.delta"))
        self.s3.puts.clear()
        out = self.publish("v1.16.0", {"arm64": name})
        self.assertIn(f"已在  lyrimuse/v1.16.0/{name}", out)
        self.assertNotIn(f"lyrimuse/v1.16.0/{name}", self.s3.puts)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.tar.xz", self.s3.puts)

    def test_unpublished_refused_once_full_archives_are_on_r2(self):
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.tar.xz", b"public archive")
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"public delta")
        delta = self.file("Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"rebuilt")
        msg = self.refused("--tag", "v1.16.0", "--unpublished", "--archive", delta)
        self.assertIn("公开过", msg)
        self.assertEqual(self.s3.puts, [])

    # ---- PUBLISHED 标记:公开过的版本,退回草稿重跑也不许改写 ----

    def test_mark_published_writes_only_the_marker(self):
        out = self.run_mirror("--tag", "v1.16.0", "--mark-published")
        self.assertEqual(self.s3.puts, ["lyrimuse/v1.16.0/PUBLISHED"])
        self.assertIn("写入  lyrimuse/v1.16.0/PUBLISHED", out)
        self.s3.puts.clear()
        self.assertIn("已在  lyrimuse/v1.16.0/PUBLISHED", self.run_mirror("--tag", "v1.16.0", "--mark-published"))
        self.assertEqual(self.s3.puts, [], "标记已在就不重写")

    def test_unpublished_refused_once_marker_is_on_r2(self):
        # 公开过、镜像失败(<tag>/ 下没有整包),之后退回草稿重跑:公开的 appcast 引用过的增量和符号包不改写。
        self.run_mirror("--tag", "v1.16.0", "--mark-published")
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"public delta")
        self.s3.seed("lyrimuse/symbols/symbols-for-crash-reports-v1.16.0-arm64.zip", b"public symbols")
        self.s3.puts.clear()
        delta = self.file("Lyrimuse-v1.16.0-macos-from-v1.15.1.delta", b"rebuilt")
        sym = self.file("symbols-for-crash-reports-v1.16.0-arm64.zip", b"rebuilt symbols")
        msg = self.refused("--tag", "v1.16.0", "--unpublished", "--archive", delta, "--symbols", sym)
        self.assertIn("lyrimuse/v1.16.0/PUBLISHED", msg)
        self.assertIn("公开过", msg)
        self.assertEqual(self.s3.puts, [])
        self.assertEqual(self.s3.get("lyrimuse/symbols/symbols-for-crash-reports-v1.16.0-arm64.zip"), b"public symbols")

    def test_unpublished_marker_alone_does_not_block_new_files(self):
        self.run_mirror("--tag", "v1.16.0", "--mark-published")
        name = "Lyrimuse-v1.16.0-macos-intel-from-v1.15.1.delta"
        self.run_mirror("--tag", "v1.16.0", "--unpublished", "--archive", self.file(name, b"new"))
        self.assertEqual(self.s3.get(f"lyrimuse/v1.16.0/{name}"), b"new", "没有要改写的,新文件照传")

    def test_mirror_writes_marker_even_when_it_refuses(self):
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.tar.xz", b"other bytes")
        args = ["--tag", "v1.16.0", "--appcast", self.file("appcast.xml", appcast("v1.16.0").encode()),
                "--archive", self.file("Lyrimuse-v1.16.0-macos.tar.xz", b"a"),
                "--archive", self.file("Lyrimuse-v1.16.0-macos-intel.tar.xz", b"b")]
        self.refused(*args)
        self.assertEqual(self.s3.puts, ["lyrimuse/v1.16.0/PUBLISHED"], "公开之后先写标记,整包被拒也留着")

    def test_mark_published_with_unpublished_is_rejected(self):
        self.assertIn("--unpublished", self.refused("--tag", "v1.16.0", "--unpublished", "--mark-published"))
        self.assertEqual(self.s3.puts, [])

    def test_keep_prunes_the_marker_with_its_directory(self):
        self.s3.seed("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.tar.xz", b"x")
        self.s3.seed("lyrimuse/v1.14.0/PUBLISHED", b"v1.14.0 published\n")
        self.publish("v1.16.0", None, "--keep", "1")
        self.assertIn("lyrimuse/v1.14.0/PUBLISHED", self.s3.deletes)
        self.assertIn("lyrimuse/v1.16.0/PUBLISHED", self.s3.objects)

    # ---- backfill 的自检:缺文件的增量包只打警告 ----

    def test_allow_missing_delta_only_in_dry_run_and_only_for_deltas(self):
        name = "Lyrimuse-v1.16.0-macos-from-v1.15.1.delta"
        cast = self.file("appcast.xml", appcast("v1.16.0", {"arm64": name}).encode())
        full = ["--archive", self.file("Lyrimuse-v1.16.0-macos.tar.xz", b"a"),
                "--archive", self.file("Lyrimuse-v1.16.0-macos-intel.tar.xz", b"b")]
        self.assertIn("对不上", self.refused("--tag", "v1.16.0", "--appcast", cast, *full, "--dry-run"))
        out = self.run_mirror("--tag", "v1.16.0", "--appcast", cast, *full, "--dry-run", "--allow-missing-delta")
        self.assertIn(name, out)
        self.assertIn("没有文件", out)
        self.assertIn("只配", self.refused("--tag", "v1.16.0", "--appcast", cast, *full, "--allow-missing-delta"))
        self.assertIn("对不上", self.refused("--tag", "v1.16.0", "--appcast", cast, *full[:2], "--dry-run",
                                            "--allow-missing-delta"), "缺整包照样拒")
        self.assertEqual(self.s3.puts, [])

    def test_unpublished_with_appcast_is_rejected(self):
        self.assertIn("--unpublished", self.refused("--tag", "v1.16.0", "--unpublished", "--appcast", "x.xml",
                                                    "--archive", self.file("a.tar.xz", b"a")))

    def test_symbols_of_another_version_are_rejected(self):
        sym = self.file("symbols-for-crash-reports-v1.15.1-arm64.zip", b"s")
        self.assertIn("这一版", self.refused("--tag", "v1.16.0", "--unpublished", "--symbols", sym))

    # ---- dmg:跟整包同一批传到 <tag>/,不在 appcast 里 ----

    def dmgs(self, tag: str, body: bytes = b"dmg") -> list[str]:
        out = []
        for name in (f"Lyrimuse-{tag}-macos.dmg", f"Lyrimuse-{tag}-macos-intel.dmg", f"Lyrimuse-{tag}-macos-universal.dmg"):
            out += ["--dmg", self.file(name, body + name.encode())]
        return out

    def test_publish_uploads_all_dmgs_before_the_appcast(self):
        out = self.publish("v1.16.0", None, *self.dmgs("v1.16.0"))
        arm, intel = "lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", "lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-intel.dmg"
        self.assertIn(arm, self.s3.puts)
        self.assertIn(intel, self.s3.puts)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-universal.dmg", self.s3.puts)
        self.assertEqual(self.s3.types[arm], "application/x-apple-diskimage")
        self.assertLess(self.s3.puts.index(intel), self.s3.puts.index("lyrimuse/latest/appcast.xml"))
        self.assertEqual(self.s3.objects[arm][1]["x-amz-meta-sha256"], hashlib.sha256(b"dmgLyrimuse-v1.16.0-macos.dmg").hexdigest())
        self.assertIn(f"要传  {R2.rsplit('/', 1)[0]}/{arm}", out)
        self.assertNotIn(".dmg", self.s3.get("lyrimuse/latest/appcast.xml").decode(), "dmg 不进镜像 appcast")

    def test_dry_run_lists_the_dmgs(self):
        cast = self.file("appcast.xml", appcast("v1.16.0").encode())
        out = self.run_mirror("--tag", "v1.16.0", "--appcast", cast,
                              "--archive", self.file("Lyrimuse-v1.16.0-macos.tar.xz", b"a"),
                              "--archive", self.file("Lyrimuse-v1.16.0-macos-intel.tar.xz", b"b"),
                              *self.dmgs("v1.16.0"), "--dry-run")
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", out)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-intel.dmg", out)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-universal.dmg", out)
        self.assertEqual(self.s3.puts, [])

    def test_published_dmg_with_other_bytes_is_not_rewritten(self):
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", b"first build dmg")
        cast = self.file("appcast.xml", appcast("v1.16.0").encode())
        msg = self.refused("--tag", "v1.16.0", "--appcast", cast,
                           "--archive", self.file("Lyrimuse-v1.16.0-macos.tar.xz", b"a"),
                           "--archive", self.file("Lyrimuse-v1.16.0-macos-intel.tar.xz", b"b"),
                           *self.dmgs("v1.16.0"))
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", msg)
        self.assertEqual(self.s3.puts, ["lyrimuse/v1.16.0/PUBLISHED"], "拒绝时整包、另一个 dmg、appcast 都不传")
        self.assertEqual(self.s3.get("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg"), b"first build dmg")

    def test_same_dmg_is_skipped(self):
        self.publish("v1.16.0", None, *self.dmgs("v1.16.0"))
        self.s3.puts.clear()
        out = self.publish("v1.16.0", None, *self.dmgs("v1.16.0"))
        self.assertIn("已在  lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", out)
        self.assertNotIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", self.s3.puts)

    def test_dmg_of_another_version_or_name_is_rejected(self):
        for name in ("Lyrimuse-v1.15.1-macos.dmg", "Lyrimuse-v1.16.0-macos.zip", "Lyrimuse-v1.16.0.dmg",
                     "Lyrimuse-v1.16.0-macos-arm64.dmg", "Lyrimuse-v1.16.0-macos-universal.zip"):
            self.assertIn("--dmg", self.refused("--tag", "v1.16.0", "--unpublished", "--dmg", self.file(name, b"x")))
        self.assertEqual(self.s3.puts, [])

    def test_apple_silicon_names_after_old_ones(self):
        """1.16.0 是旧名,下一版是新名:传上去的是新名,旧版本的目录照旧清理,latest 指着的那版不动。"""
        self.publish("v1.16.0", None, *self.dmgs("v1.16.0"))
        self.s3.seed("lyrimuse/v1.15.1/Lyrimuse-v1.15.1-macos.dmg", b"x")
        new = "Lyrimuse-v1.17.0-macos-apple-silicon"
        cast = appcast("v1.17.0").replace("-v1.17.0-macos.tar.xz", "-v1.17.0-macos-apple-silicon.tar.xz")
        self.assertIn(f"/{new}.tar.xz", cast)
        self.run_mirror("--tag", "v1.17.0", "--appcast", self.file("appcast-new.xml", cast.encode()),
                        "--archive", self.file(f"{new}.tar.xz", b"full"),
                        "--archive", self.file("Lyrimuse-v1.17.0-macos-intel.tar.xz", b"full intel"),
                        "--dmg", self.file(f"{new}.dmg", b"dmg"), "--keep", "2")
        for name in (f"{new}.tar.xz", f"{new}.dmg"):
            self.assertIn(f"lyrimuse/v1.17.0/{name}", self.s3.puts)
        self.assertIn(f"https://dl.yudaotor.me/lyrimuse/v1.17.0/{new}.tar.xz", self.s3.get("lyrimuse/latest/appcast.xml").decode())
        self.assertIn("lyrimuse/v1.15.1/Lyrimuse-v1.15.1-macos.dmg", self.s3.deletes)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", self.s3.objects)

    def test_keep_prunes_dmgs_with_their_directory(self):
        self.s3.seed("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.tar.xz", b"x")
        self.s3.seed("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.dmg", b"x")
        self.publish("v1.16.0", None, *self.dmgs("v1.16.0"), "--keep", "1")
        self.assertIn("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.dmg", self.s3.deletes)
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.dmg", self.s3.objects)

    # ---- latest / beta 不被更旧的版本盖掉 ----

    def test_older_stable_does_not_overwrite_newer_latest(self):
        self.s3.seed("lyrimuse/latest/appcast.xml", appcast("v1.16.0").encode())
        self.s3.seed("lyrimuse/beta/appcast.xml", appcast("v1.16.0").encode())
        out = self.publish("v1.15.2")
        self.assertIn("latest/appcast.xml 留着", out)
        self.assertIn("beta/appcast.xml 留着", out)
        self.assertNotIn("lyrimuse/latest/appcast.xml", self.s3.puts)
        self.assertNotIn("lyrimuse/beta/appcast.xml", self.s3.puts)
        self.assertIn("lyrimuse/v1.15.2/Lyrimuse-v1.15.2-macos.tar.xz", self.s3.puts, "整包照样传,只是 appcast 不退")
        self.assertEqual(m.feed_version(self.s3.get("lyrimuse/latest/appcast.xml")), (1, 16, 0, 1000))

    def test_newer_or_same_stable_overwrites_latest(self):
        self.s3.seed("lyrimuse/latest/appcast.xml", appcast("v1.15.1").encode())
        self.publish("v1.16.0")
        self.assertEqual(m.feed_version(self.s3.get("lyrimuse/latest/appcast.xml")), (1, 16, 0, 1000))
        self.assertEqual(m.feed_version(self.s3.get("lyrimuse/beta/appcast.xml")), (1, 16, 0, 1000))
        self.s3.puts.clear()
        self.publish("v1.16.0")
        self.assertIn("lyrimuse/latest/appcast.xml", self.s3.puts, "同一版重写照常")

    def test_rollback_flag_overwrites_with_older(self):
        self.s3.seed("lyrimuse/latest/appcast.xml", appcast("v1.16.0").encode())
        self.s3.seed("lyrimuse/beta/appcast.xml", appcast("v1.16.0").encode())
        out = self.publish("v1.15.1", None, "--rollback")
        self.assertIn("退回", out)
        self.assertEqual(m.feed_version(self.s3.get("lyrimuse/latest/appcast.xml")), (1, 15, 1, 1000))
        self.assertEqual(m.feed_version(self.s3.get("lyrimuse/beta/appcast.xml")), (1, 15, 1, 1000))

    def test_prerelease_never_writes_latest(self):
        self.s3.seed("lyrimuse/latest/appcast.xml", appcast("v1.15.1").encode())
        self.publish("v1.16.0-beta.1")
        self.assertNotIn("lyrimuse/latest/appcast.xml", self.s3.puts)
        self.assertIn("lyrimuse/beta/appcast.xml", self.s3.puts)

    def test_keep_never_prunes_what_latest_points_at(self):
        self.s3.seed("lyrimuse/latest/appcast.xml", appcast("v1.16.0").encode())
        self.s3.seed("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.tar.xz", b"x")
        self.s3.seed("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.tar.xz", b"x")
        self.publish("v1.15.2", None, "--keep", "1")
        self.assertIn("lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos.tar.xz", self.s3.objects)
        self.assertIn("lyrimuse/v1.14.0/Lyrimuse-v1.14.0-macos.tar.xz", self.s3.deletes)


if __name__ == "__main__":
    unittest.main(verbosity=2)
