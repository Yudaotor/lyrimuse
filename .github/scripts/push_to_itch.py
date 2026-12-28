#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把一个已公开的正式版的两个 zip 用 butler 推到 itch.io 页面 https://yudaotor.itch.io/lyrimuse 。

    BUTLER_API_KEY=… python3 .github/scripts/push_to_itch.py --tag v1.2.3

release.yml 的「Push to itch.io」和失败后的手工补推用同一条命令(docs/releasing.md「itch.io」)。

- 推的是 GitHub Release 上公开的附件:现下载,跟同名 .zip.sha256 对上才推,不用构建目录里的文件。
- 没有 BUTLER_API_KEY、预发布版、比当前 latest 旧的版本:打一行说明,什么都不推,退出 0。
- 草稿、下载或校验不对、推送重试用尽:退出 1,由调用方决定算不算失败。一个频道没成,另一个照推。
- 重跑无害:--if-changed 让内容没变的频道不产生新构建。
- butler 按 BUTLER_SHA256 核过才执行。密钥只进 butler 那个子进程的环境,gh 和 curl 拿不到。
- 整个脚本在 BUDGET 秒内结束,要小于 release.yml 那一步的 timeout-minutes,否则失败说明来不及打。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
import zipfile

REPO = "Yudaotor/lyrimuse"
TARGET = "yudaotor/lyrimuse"
# 频道名是 itch.io 页面上已有的两个,改名会在页面上多出一个下载项,旧的停在旧版。
# 后面是 zip 文件名的结尾,取 Release 上有的第一个:1.16.0 及更早的 Apple 芯片 zip 只到 -macos,补推旧版要认。
CHANNELS = (("mac-apple-silicon", ("macos-apple-silicon", "macos")), ("mac-intel", ("macos-intel",)))

# 升级时版本和校验值一起换:下载 BUTLER_URL,shasum -a 256。
BUTLER_VERSION = "15.32.0"
BUTLER_SHA256 = "f1c460f08c02686b49f8da74344e5578ece9ea1a8bae1779445b5d98e0a794b3"
BUTLER_URL = f"https://broth.itch.zone/butler/darwin-arm64/{BUTLER_VERSION}/archive/default"

WAITS = (15, 60)  # 两次重试之前各等几秒,一共试 len(WAITS) + 1 次
PUSH_TIMEOUT = 300
BUDGET = 20 * 60


class Failure(Exception):
    pass


class Clock:
    def __init__(self):
        self.end = time.monotonic() + BUDGET

    def limit(self, seconds: float) -> float:
        left = self.end - time.monotonic()
        if left <= 0:
            raise Failure(f"out of time ({BUDGET} s for the whole step)")
        return min(seconds, left)


def run(cmd: list[str], timeout: float, key: str | None = None, capture: bool = False) -> str:
    env = {k: v for k, v in os.environ.items() if k != "BUTLER_API_KEY"}
    if key is not None:
        env.pop("GH_TOKEN", None)
        env["BUTLER_API_KEY"] = key
    else:
        env.setdefault("GH_REPO", REPO)
    name = os.path.basename(cmd[0])
    try:
        done = subprocess.run(cmd, env=env, timeout=timeout, stdin=subprocess.DEVNULL, text=True,
                              stdout=subprocess.PIPE if capture else None)
    except subprocess.TimeoutExpired:
        raise Failure(f"{name} {cmd[1]} did not finish in {timeout:.0f} s") from None
    except OSError as e:
        raise Failure(f"cannot run {name}: {e}") from None
    if done.returncode != 0:
        raise Failure(f"{name} {cmd[1]} exited with {done.returncode}")
    return done.stdout or ""


def retry(what: str, clock: Clock, action):
    for wait in (*WAITS, None):
        try:
            return action()
        except Failure as e:
            if wait is None:
                raise Failure(f"{what}: {e}") from None
            wait = clock.limit(wait)
            print(f"{what}: {e}; retrying in {wait:.0f} s", flush=True)
            time.sleep(wait)


def sha256(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def version_key(tag: str) -> tuple[int, ...]:
    m = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag)
    if not m:
        raise Failure(f"{tag} is not a stable version tag")
    return tuple(int(x) for x in m.groups())


def gh_json(clock: Clock, *args: str) -> dict:
    return json.loads(run(["gh", "release", "view", *args], clock.limit(60), capture=True))


def fetch_butler(work: str, clock: Clock) -> str:
    archive = os.path.join(work, "butler.zip")
    run(["curl", "-sSfL", "--max-time", "120", "-o", archive, BUTLER_URL], clock.limit(130))
    got = sha256(archive)
    if got != BUTLER_SHA256:
        raise Failure(f"butler {BUTLER_VERSION} has sha256 {got}, expected {BUTLER_SHA256}")
    home = os.path.join(work, "butler")
    with zipfile.ZipFile(archive) as z:
        z.extractall(home)
    exe = os.path.join(home, "butler")
    os.chmod(exe, os.stat(exe).st_mode | stat.S_IXUSR)
    return exe


def fetch_asset(tag: str, name: str, work: str, clock: Clock) -> str:
    run(["gh", "release", "download", tag, "--clobber", "--dir", work,
         "--pattern", name, "--pattern", f"{name}.sha256"], clock.limit(300))
    path = os.path.join(work, name)
    try:
        with open(f"{path}.sha256", encoding="utf-8") as f:
            want = (f.read().split() or [""])[0]
        got = sha256(path)
    except OSError as e:
        raise Failure(f"{name} was not downloaded: {e}") from None
    if got != want:
        raise Failure(f"{name} has sha256 {got}, the release says {want}")
    print(f"ok  {name} sha256 {got}", flush=True)
    return path


def push(tag: str, key: str) -> int:
    clock = Clock()
    release = retry(f"reading release {tag}", clock, lambda: gh_json(clock, tag, "--json", "isDraft,isPrerelease,assets"))
    if release["isDraft"]:
        raise Failure(f"{tag} is still a draft; only a public release is pushed")
    if release["isPrerelease"]:
        print(f"{tag} is a pre-release; itch.io only gets stable versions")
        return 0
    latest = retry("reading the latest release", clock, lambda: gh_json(clock, "--json", "tagName"))["tagName"]
    if version_key(latest) > version_key(tag):
        print(f"{tag} is older than the latest release {latest}; leaving itch.io as it is")
        return 0

    failed = []
    with tempfile.TemporaryDirectory(prefix="push-to-itch-") as work:
        butler = retry("downloading butler", clock, lambda: fetch_butler(work, clock))
        attached = {a["name"] for a in release["assets"]}
        for channel, endings in CHANNELS:
            names = [f"Lyrimuse-{tag}-{ending}.zip" for ending in endings]
            name = next((n for n in names if n in attached), names[0])
            target = f"{TARGET}:{channel}"
            try:
                path = retry(f"downloading {name}", clock, lambda: fetch_asset(tag, name, work, clock))
                retry(f"pushing {target}", clock, lambda: run(
                    [butler, "push", "--if-changed", "--userversion", tag[1:], path, target],
                    clock.limit(PUSH_TIMEOUT), key=key))
                print(f"ok  {target} <- {name}", flush=True)
            except Failure as e:
                print(f"FAILED  {e}", file=sys.stderr, flush=True)
                failed.append(channel)
    if failed:
        raise Failure(f"not updated: {', '.join(failed)}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Push a published stable release to itch.io with butler.")
    parser.add_argument("--tag", required=True)
    tag = parser.parse_args(argv).tag
    key = os.environ.get("BUTLER_API_KEY", "").strip()
    if "-" in tag:
        print(f"{tag} is a pre-release; itch.io only gets stable versions")
        return 0
    if not key:
        print("BUTLER_API_KEY is not set; skipping itch.io")
        return 0
    try:
        version_key(tag)
        return push(tag, key)
    except Failure as e:
        print(f"itch.io: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
