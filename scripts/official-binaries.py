#!/usr/bin/env python3
"""官方发版包里主程序和引擎的 Mach-O UUID 清单:拿遥测崩溃上报的 binary_uuid 比它,分出官方构建和同 bundle id 的
自编 / 分叉构建(14 章决策 250)。测试版(vX.Y.Z-beta.N 等预发布)也是官方包,一并收(14 章决策 352)。

清单从 GitHub Release 资产现算,不在发版时手记:每个已发布的 Release(含预发布)下两个 tar.xz(arm64 与 Intel 包),解出
Contents/MacOS/lyrimuse 和 Contents/Resources/lyrimuse-engine,`dwarfdump --uuid` 读每个架构的 UUID。tar.xz、zip、dmg、
Sparkle 更新包是同一次构建打出来的,UUID 相同。

    python3 scripts/official-binaries.py sync [--since 1.12.0]   # 补上清单里还没有的已发布版本
    python3 scripts/official-binaries.py check <UUID> [<UUID> …]    # 逐个说是哪一版的官方包,或不是
    python3 scripts/official-binaries.py check --binary <路径> …    # 先读本机二进制的 UUID 再比

清单默认在 ~/.config/lyrimuse-telemetry/official-binaries.json(`--manifest` 可换),格式
{"versions": {"1.14.0" 或 "1.16.0-beta.1": [{"uuid", "process": "app" | "engine", "arch", "asset"}]}};遥测核对脚本和面板稳定性页读它。
check 的退出码:全是官方 0,有不是的 1,用法或清单出错 2。不是官方的,再到本机 build.sh 的 dSYM 留存目录
(lyrimuse/scripts/dsym-archive.sh,默认 ~/Library/Caches/lyrimuse-dsym,`--dsym-archive` 可换)里找,找到就列出那份 dSYM,
本机开发构建的偏移拿它 atos 还原(15 章决策 133)。
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

DEFAULT_MANIFEST = os.path.expanduser("~/.config/lyrimuse-telemetry/official-binaries.json")
# R2 镜像的 v<版本>/ 下有同一份 tar.xz(docs/releasing.md「R2 镜像」),只留最近几版
MIRROR = "https://dl.yudaotor.me/lyrimuse"
DEFAULT_DSYM_ARCHIVE = os.environ.get("LYRIMUSE_DSYM_ARCHIVE") or os.path.expanduser("~/Library/Caches/lyrimuse-dsym")
DSYM_ENTRY = re.compile(r"^\d{8}-\d{6}-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$")
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BINARIES = {"Contents/MacOS/lyrimuse": "app", "Contents/Resources/lyrimuse-engine": "engine"}
UUID_LINE = re.compile(r"^UUID: ([0-9A-F-]{36}) \(([^)]+)\) ")
# 形态同 lyrimuse/scripts/build-version.sh
TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.([1-9]\d{0,2}))?$")
STAGES = {"alpha": 0, "beta": 1, "rc": 2, None: 3}


def version_key(text):
    """排序键:1.15.1 < 1.16.0-alpha.1 < 1.16.0-beta.1 < 1.16.0-rc.1 < 1.16.0;别的形态为 None。"""
    m = TAG.match("v" + text.lstrip("v"))
    return (*(int(x) for x in m.group(1, 2, 3)), STAGES[m.group(4)], int(m.group(5) or 0)) if m else None


def read_uuids(path):
    out = subprocess.run(["dwarfdump", "--uuid", path], capture_output=True, text=True, check=True).stdout
    return [(m.group(1), m.group(2)) for m in map(UUID_LINE.match, out.splitlines()) if m]


def load(manifest):
    if not os.path.exists(manifest):
        return {"versions": {}}
    with open(manifest, encoding="utf-8") as f:
        return json.load(f)


def save(manifest, data):
    os.makedirs(os.path.dirname(manifest), exist_ok=True)
    tmp = manifest + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, manifest)


def published_tags():
    out = subprocess.run(["gh", "release", "list", "--limit", "100", "--json", "tagName,isDraft"],
                         capture_output=True, text=True, check=True, cwd=REPO).stdout
    return [r["tagName"] for r in json.loads(out) if not r["isDraft"] and TAG.match(r["tagName"])]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def download(tag, asset, digest, dl):
    """先从 R2 镜像取(GitHub 直连慢的时候两个包要下十几分钟),sha256 跟 GitHub 上登记的一致才用;取不到或对不上再从 GitHub 取。"""
    path = os.path.join(dl, asset)
    if (digest or "").startswith("sha256:"):
        r = subprocess.run(["curl", "-fsSL", "--max-time", "300", "-o", path, f"{MIRROR}/{tag}/{asset}"], capture_output=True)
        if r.returncode == 0 and sha256(path) == digest[len("sha256:"):]:
            return path
        if os.path.exists(path):
            os.remove(path)
    subprocess.run(["gh", "release", "download", tag, "-p", asset, "-D", dl], check=True, cwd=REPO, capture_output=True)
    return path


def entries_for(tag):
    """下载这一版的两个 tar.xz,只解出主程序和引擎,读 UUID。下载放在各自新建的空目录里,只读不执行。"""
    listed = json.loads(subprocess.run(["gh", "release", "view", tag, "--json", "assets"], capture_output=True, text=True,
                                       check=True, cwd=REPO).stdout)["assets"]
    assets = {a["name"]: a.get("digest") for a in listed if a["name"].endswith(".tar.xz")}
    if not assets:
        raise RuntimeError(f"{tag}: Release 里没有 tar.xz")
    entries = []
    for asset, digest in sorted(assets.items()):
        with tempfile.TemporaryDirectory(prefix="lyrimuse-official-") as work:
            dl = os.path.join(work, "dl")
            x = os.path.join(work, "x")
            os.mkdir(dl)
            os.mkdir(x)
            tar = download(tag, asset, digest, dl)
            members = subprocess.run(["tar", "-tJf", tar], capture_output=True, text=True, check=True).stdout.splitlines()
            wanted = [m for m in members if any(m.endswith(".app/" + suffix) for suffix in BINARIES)]
            if len(wanted) != len(BINARIES):
                raise RuntimeError(f"{asset}: 找到 {wanted},应各有一个主程序和引擎")
            subprocess.run(["tar", "-xJf", tar, "-C", x, *wanted], check=True)
            for member in wanted:
                process = next(p for suffix, p in BINARIES.items() if member.endswith(".app/" + suffix))
                for uuid, arch in read_uuids(os.path.join(x, member)):
                    entries.append({"uuid": uuid, "process": process, "arch": arch, "asset": asset})
    return entries


def cmd_sync(args):
    data = load(args.manifest)
    floor = version_key(args.since)
    added = []
    for tag in published_tags():
        version = tag[1:]
        if version in data["versions"] or (floor and version_key(version) < floor):
            continue
        data["versions"][version] = entries_for(tag)
        save(args.manifest, data)
        added.append(version)
    for version in added:
        for e in data["versions"][version]:
            print(f"{version}  {e['process']:<6}  {e['arch']:<6}  {e['uuid']}  ({e['asset']})")
    print(f"新增 {len(added)} 版,清单共 {len(data['versions'])} 版: {args.manifest}")
    return 0


def index(data):
    return {e["uuid"]: (version, e) for version, entries in data["versions"].items() for e in entries}


def archived_dsyms(root):
    """dsym-archive.sh 留存目录里每份 dSYM 的 UUID → [(架构, dSYM 路径)];只读认得出名字的子目录的 uuids.txt。"""
    found = {}
    try:
        names = sorted(n for n in os.listdir(root) if DSYM_ENTRY.match(n))
    except OSError:
        return found
    for name in names:
        try:
            with open(os.path.join(root, name, "uuids.txt"), encoding="utf-8") as f:
                lines = f.read().splitlines()
        except OSError:
            continue
        for line in lines:
            m = UUID_LINE.match(line)
            if m:
                rel = line[m.end():].split(".dSYM/", 1)[0] + ".dSYM"
                found.setdefault(m.group(1), []).append((m.group(2), os.path.join(root, name, rel)))
    return found


def cmd_check(args):
    data = load(args.manifest)
    if not data["versions"]:
        print(f"清单是空的,先跑 sync: {args.manifest}", file=sys.stderr)
        return 2
    known = index(data)
    targets = []
    for item in args.items:
        if args.binary:
            targets += [(uuid, f"{item} ({arch})") for uuid, arch in read_uuids(item)]
        else:
            targets.append((item.upper(), item))
    unofficial = 0
    local = archived_dsyms(args.dsym_archive)
    for uuid, label in targets:
        hit = known.get(uuid)
        if hit:
            version, e = hit
            print(f"官方    {uuid}  {version} {e['process']} {e['arch']}  ← {label}")
        else:
            unofficial += 1
            print(f"非官方  {uuid}  不在 {len(data['versions'])} 个已发版本的清单里  ← {label}")
            for arch, path in local.get(uuid, []):
                print(f"        本机装机留存的 dSYM({arch}): {path}")
    return 1 if unofficial else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--manifest", default=DEFAULT_MANIFEST)
    sub = parser.add_subparsers(dest="cmd", required=True)
    sync = sub.add_parser("sync")
    sync.add_argument("--since", default="1.12.0", help="只补这一版及之后的(遥测从 1.12 起),含测试版")
    check = sub.add_parser("check")
    check.add_argument("--binary", action="store_true", help="参数是二进制路径,先读 UUID")
    check.add_argument("--dsym-archive", default=DEFAULT_DSYM_ARCHIVE, help="build.sh 的 dSYM 留存目录")
    check.add_argument("items", nargs="+")
    args = parser.parse_args()
    return cmd_sync(args) if args.cmd == "sync" else cmd_check(args)


if __name__ == "__main__":
    sys.exit(main())
