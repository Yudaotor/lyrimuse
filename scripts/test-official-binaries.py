#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""scripts/official-binaries.py 的自测:版本排序、哪些 Release 进清单、已收的不重下、镜像取包的核对与退路。

    python3 scripts/test-official-binaries.py     # 全过打 all ok,否则非零退出

gh 和下载都用假的,只用临时目录,不连网。
"""
import argparse
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("official_binaries", os.path.join(HERE, "official-binaries.py"))
ob = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ob)

RELEASES = [
    {"tagName": "v1.17.0", "isDraft": True, "isPrerelease": False},
    {"tagName": "v1.16.0-beta.1", "isDraft": False, "isPrerelease": True},
    {"tagName": "v1.15.1", "isDraft": False, "isPrerelease": False},
    {"tagName": "v1.11.0", "isDraft": False, "isPrerelease": False},
    {"tagName": "v1.12.0-island.1", "isDraft": False, "isPrerelease": True},
]


class OfficialBinariesTests(unittest.TestCase):
    def test_version_order(self):
        order = ["1.15.1", "1.16.0-alpha.2", "1.16.0-beta.1", "1.16.0-beta.10", "1.16.0-rc.1", "1.16.0", "1.16.1-beta.1"]
        self.assertEqual(sorted(reversed(order), key=ob.version_key), order)
        for bad in ("1.12.0-island.1", "1.16.0-beta", "1.16.0-beta.0", "1.16"):
            self.assertIsNone(ob.version_key(bad), bad)

    def test_published_tags_include_prereleases_but_not_drafts(self):
        done = subprocess.CompletedProcess([], 0, stdout=json.dumps(RELEASES))
        with mock.patch.object(ob.subprocess, "run", return_value=done):
            self.assertEqual(ob.published_tags(), ["v1.16.0-beta.1", "v1.15.1", "v1.11.0"])

    def test_sync_adds_prerelease_once_and_keeps_floor(self):
        entry = [{"uuid": "U", "process": "app", "arch": "arm64", "asset": "a"}]
        with tempfile.TemporaryDirectory() as d:
            args = argparse.Namespace(manifest=os.path.join(d, "m.json"), since="1.12.0")
            with mock.patch.object(ob, "published_tags", return_value=["v1.16.0-beta.1", "v1.15.1", "v1.11.0"]), \
                    mock.patch.object(ob, "entries_for", return_value=entry) as fetch, contextlib.redirect_stdout(io.StringIO()):
                ob.cmd_sync(args)
                ob.cmd_sync(args)
            self.assertEqual([c.args[0] for c in fetch.call_args_list], ["v1.16.0-beta.1", "v1.15.1"])
            self.assertEqual(sorted(ob.load(args.manifest)["versions"]), ["1.15.1", "1.16.0-beta.1"])

    def test_download_prefers_mirror_only_when_digest_matches(self):
        def fake(mirror):
            def run(cmd, **_):
                calls.append(cmd[0])
                body = mirror if cmd[0] == "curl" else b"github"
                if body is None:
                    return subprocess.CompletedProcess(cmd, 22)
                target = cmd[cmd.index("-o") + 1] if cmd[0] == "curl" else os.path.join(cmd[cmd.index("-D") + 1], "a.tar.xz")
                with open(target, "wb") as f:
                    f.write(body)
                return subprocess.CompletedProcess(cmd, 0)
            return run

        digest = "sha256:" + hashlib.sha256(b"good").hexdigest()
        for mirror, dig, want, tools in ((b"good", digest, b"good", ["curl"]), (b"bad", digest, b"github", ["curl", "gh"]),
                                         (None, digest, b"github", ["curl", "gh"]), (b"good", None, b"github", ["gh"])):
            calls = []
            with tempfile.TemporaryDirectory() as d, mock.patch.object(ob.subprocess, "run", side_effect=fake(mirror)):
                with open(ob.download("v1.16.0-beta.1", "a.tar.xz", dig, d), "rb") as f:
                    self.assertEqual((f.read(), calls), (want, tools))


if __name__ == "__main__":
    result = unittest.TextTestRunner(verbosity=1).run(unittest.defaultTestLoader.loadTestsFromTestCase(OfficialBinariesTests))
    if result.wasSuccessful():
        print("all ok")
    raise SystemExit(not result.wasSuccessful())
