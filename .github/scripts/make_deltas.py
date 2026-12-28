#!/usr/bin/env python3
"""给这一版生成 Sparkle 增量更新包(binary delta),签名,写出 appcast 两个 item 各自的 <sparkle:deltas> 片段。

用法(release.yml 的 Generate delta updates 那一步;本机按同样参数跑,旧包从 --old-archives 目录取、不连 GitHub):
  SPARKLE_PRIVATE_KEY=… make_deltas.py --tag v1.16.0 --dist lyrimuse/dist --out <目录> \
      --binary-delta <BinaryDelta> --sign-update <sign_update> [--count 3] [--previous v1.15.1,v1.15.0] [--old-archives <目录>]

产物(都在 --out 下):
  Lyrimuse-v<新>-macos-from-v<旧>.delta、Lyrimuse-v<新>-macos-intel-from-v<旧>.delta
  deltas-arm64.xml / deltas-intel.xml   插进对应 item 的 <sparkle:deltas> 片段;一个增量都没有时是空文件
  deltas.txt                            生成了哪些 .delta(一行一个文件名),release.yml 传 R2、写 appcast、镜像都按它

增量包只放 R2(dl.yudaotor.me),不进 GitHub Release:两份 appcast 里的增量地址都是 MIRROR_BASE/<tag>/<文件名>,
release.yml 在 appcast 公开之前把它们传上去,传不上就这一版不带增量。见 docs/features 15 章决策 170。

旧版本:默认取 GitHub 上已发布、版本号比这一版低的最近 --count 个 Release;这一版是正式版时只取正式版。
每个旧版本两种架构各做一份,旧包从 Release 下载 tar.xz(跟用户装上的是同一份字节)。
每份增量做完立刻在旧包的副本上 BinaryDelta apply 一遍,跟新包逐个条目比对类型、权限位、内容、链接目标,
再 codesign --verify --deep --strict;对不上的那份丢掉、打 warning,不进 appcast。下载不到旧包同样跳过。
两种架构各一条线并行,每条线从最近的旧版往前做:增量不小于整包的 MAX_SHARE 就丢掉(省得少、还要多下一次才退回),
这条线上更旧的版本改动只会更多,不再做;过了 BUDGET_SECONDS 不再开新的一份,一份最多跑 JOB_TIMEOUT_SECONDS。
签名或别的意外直接失败:私钥配不上整包的签名同样会坏,不能悄悄发一个没有增量的版本。

<sparkle:deltas> 里每个 enclosure 带 sparkle:deltaFrom(旧版的 CFBundleVersion)、旧包里 Sparkle 可执行文件的大小
(sparkle:deltaFromSparkleExecutableSize)和它带的 .lproj 列表(sparkle:deltaFromSparkleLocales):Sparkle 发现本机
Sparkle.framework 跟这两样对不上(装的是两种架构都有的兼容包,或者 -intel 包跑在 Rosetta 上、读的是 arm64 那个 item)
就不下增量、直接下整包。增量下坏了、应用失败,Sparkle 也自己退回整包。见 docs/features 15 章决策 169。
1.15.1 / 1.16.0-beta.1 及更早的 -intel 包两种架构都有,从它们升上来的增量照做(新包每个 Mach-O 只剩 x86_64 那一半)。
-universal 那个 dmg 只给手动下载,不做增量。见 docs/features 15 章决策 190。
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

REPO = "Yudaotor/lyrimuse"
# 增量包的根,跟 App 的 UpdateSource.mirrorBase、mirror_to_r2.py 的 PUBLIC_BASE 是同一个地址。
MIRROR_BASE = "https://dl.yudaotor.me/lyrimuse"
TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?$")
# 每种架构和增量包文件名里的后缀;整包的文件名见 archive_names。
ARCHES = (("arm64", ""), ("intel", "-intel"))
# BinaryDelta create 一份 universal 包峰值约 1.7 GB 内存;CI 的 macOS 机器 7 GB,两种架构各一条线,同时最多两份。
# 增量不小于整包的这个比例就不发。
MAX_SHARE = 0.8
# 整步从开始算过了这么久不再开新的一份;一份(create + apply + 核对)超过这么久算失败。两者相加是这一步的上限,
# 别让发版多等 20 分钟以上。
BUDGET_SECONDS = 8 * 60
JOB_TIMEOUT_SECONDS = 8 * 60
# 增量格式版本显式传给 BinaryDelta create(不跟着 BinaryDelta 的默认值走);第 4 版要旧版 App 里的 Sparkle 2.7.0 起
# 才应用得了。两个常量一起改:格式升到新版时,MIN_CLIENT_SPARKLE 改成能应用它的最低 Sparkle 版本。
DELTA_FORMAT = 4
MIN_CLIENT_SPARKLE = (2, 7, 0)


def tag_version(tag: str) -> tuple[int, ...]:
    m = TAG_RE.match(tag)
    if not m:
        return (-1,)
    rank = {"alpha": 0, "beta": 1, "rc": 2, None: 3}[m.group(4)]
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), rank, int(m.group(5) or 0))


def archive_names(tag: str, suffix: str) -> list[str]:
    """一个版本一种架构的整包可能叫什么,现在的写法在前。1.16.0 及更早的 Apple 芯片整包不带 -apple-silicon。"""
    suffixes = [suffix] if suffix else ["-apple-silicon", ""]
    return [f"Lyrimuse-{tag}-macos{s}.tar.xz" for s in suffixes]


def warn(message: str) -> None:
    prefix = "::warning::" if os.environ.get("GITHUB_ACTIONS") else "warning: "
    print(prefix + message, flush=True)


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, **kw)


class TooBig(Exception):
    pass


def previous_tags(tag: str, count: int) -> list[str]:
    out = run(["gh", "release", "list", "--repo", REPO, "--exclude-drafts", "--limit", "50",
               "--json", "tagName,isPrerelease"], capture_output=True, text=True).stdout
    stable_only = "-" not in tag
    tags = [r["tagName"] for r in json.loads(out)
            if r["tagName"] != tag and tag_version(r["tagName"]) < tag_version(tag) and TAG_RE.match(r["tagName"])
            and not (stable_only and r["isPrerelease"])]
    return sorted(tags, key=tag_version, reverse=True)[:count]


def extract(archive: str, dest: str) -> str:
    """跟 Sparkle 一样把数据从标准输入灌进 /usr/bin/tar -zxC。"""
    os.makedirs(dest)
    with open(archive, "rb") as f:
        run(["/usr/bin/tar", "-zxC", dest], stdin=f)
    app = os.path.join(dest, "Lyrimuse.app")
    if not os.path.isdir(app):
        raise RuntimeError(f"{archive} 解开后没有 Lyrimuse.app")
    return app


def tree(app: str) -> dict[str, tuple]:
    """每个条目:类型、权限位、内容 sha256 或链接目标。不跟随符号链接。"""
    entries: dict[str, tuple] = {}
    for root, dirs, files in os.walk(app):
        for name in dirs + files:
            path = os.path.join(root, name)
            rel = os.path.relpath(path, app)
            st = os.lstat(path)
            mode = stat.S_IMODE(st.st_mode)
            if stat.S_ISLNK(st.st_mode):
                entries[rel] = ("link", mode, os.readlink(path))
            elif stat.S_ISDIR(st.st_mode):
                entries[rel] = ("dir", mode)
            else:
                with open(path, "rb") as f:
                    entries[rel] = ("file", mode, hashlib.sha256(f.read()).hexdigest())
    return entries


def sparkle_facts(app: str) -> tuple[int, list[str], tuple[int, ...]]:
    """旧包里 Sparkle 可执行文件的大小、带的 .lproj、Sparkle 版本。"""
    framework = os.path.join(app, "Contents/Frameworks/Sparkle.framework")
    executable = os.path.realpath(os.path.join(framework, "Sparkle"))
    resources = os.path.join(os.path.dirname(executable), "Resources")
    locales = sorted(n[:-len(".lproj")] for n in os.listdir(resources) if n.endswith(".lproj"))
    with open(os.path.join(resources, "Info.plist"), "rb") as f:
        short = plistlib.load(f).get("CFBundleShortVersionString", "0")
    version = tuple(int(x) for x in re.findall(r"\d+", short)[:3])
    return os.path.getsize(executable), locales, version


def bundle_version(app: str) -> str:
    with open(os.path.join(app, "Contents/Info.plist"), "rb") as f:
        return plistlib.load(f)["CFBundleVersion"]


def make_one(job: dict, binary_delta: str, work: str) -> dict:
    """生成一份增量并在旧包副本上应用核对;返回 job 加上结果,出错时带 error,太大时带 too_big。"""
    start = time.time()
    try:
        run([binary_delta, "create", "--version", str(DELTA_FORMAT), job["old_app"], job["new_app"], job["delta"]],
            capture_output=True, text=True, timeout=JOB_TIMEOUT_SECONDS)
        share = os.path.getsize(job["delta"]) / job["archive_size"]
        if share >= MAX_SHARE:
            raise TooBig(f"{100 * share:.1f}%")
        left = max(1, JOB_TIMEOUT_SECONDS - (time.time() - start))
        applied = os.path.join(work, "applied-" + os.path.basename(job["delta"]) + ".app")
        run([binary_delta, "apply", job["old_app"], applied, job["delta"]], capture_output=True, text=True, timeout=left)
        want, got = tree(job["new_app"]), tree(applied)
        if want != got:
            diff = sorted(set(want.items()) ^ set(got.items()))[:5]
            raise RuntimeError(f"应用后跟新包不一致,前几处: {diff}")
        run(["codesign", "--verify", "--deep", "--strict", applied], capture_output=True, text=True)
        shutil.rmtree(applied)
    except subprocess.CalledProcessError as e:
        return {**job, "error": f"{' '.join(e.cmd[:2])} 退出码 {e.returncode}: {(e.stderr or '').strip()[-400:]}"}
    except subprocess.TimeoutExpired as e:
        return {**job, "error": f"{' '.join(e.cmd[:2])} 超过 {JOB_TIMEOUT_SECONDS} 秒"}
    except TooBig as e:
        return {**job, "too_big": str(e), "seconds": round(time.time() - start, 1)}
    except RuntimeError as e:
        return {**job, "error": str(e)}
    return {**job, "seconds": round(time.time() - start, 1)}


def run_lane(jobs: list[dict], binary_delta: str, work: str, deadline: float) -> list[dict]:
    """一种架构的增量,从最近的旧版往前一份接一份做。"""
    results = []
    for i, job in enumerate(jobs):
        if time.time() > deadline:
            results += [{**j, "skipped": "超过整步时间预算"} for j in jobs[i:]]
            break
        r = make_one(job, binary_delta, work)
        results.append(r)
        if "too_big" in r:
            results += [{**j, "skipped": f"更近的 {job['old']} 已经是整包的 {r['too_big']}"} for j in jobs[i + 1:]]
            break
    return results


def sign(sign_update: str, path: str, key: str) -> str:
    sig = run([sign_update, "--ed-key-file", "-", "-p", path], input=key, capture_output=True, text=True).stdout.strip()
    if not sig:
        raise RuntimeError(f"sign_update 没给出 {path} 的签名")
    return sig


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--tag", required=True)
    ap.add_argument("--dist", required=True, help="package.sh 的输出目录,取这一版的两个 tar.xz")
    ap.add_argument("--out", required=True)
    ap.add_argument("--binary-delta", required=True)
    ap.add_argument("--sign-update", required=True)
    ap.add_argument("--count", type=int, default=3)
    ap.add_argument("--previous", help="逗号分隔的旧 tag,不查 GitHub(本机演练用)")
    ap.add_argument("--old-archives", help="旧版 tar.xz 所在目录,不从 GitHub 下载(本机演练用)")
    ap.add_argument("--download-base", default=MIRROR_BASE, help="appcast 里增量包地址的根,后面接 /<tag>/<文件名>")
    args = ap.parse_args()

    if not TAG_RE.match(args.tag):
        sys.exit(f"tag 形状不对: {args.tag!r}")
    key = os.environ.get("SPARKLE_PRIVATE_KEY", "")
    if not key.strip():
        sys.exit("缺环境变量 SPARKLE_PRIVATE_KEY")
    version = args.tag[1:]
    started = time.time()
    os.makedirs(args.out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="deltas-")
    try:
        olds = [t for t in args.previous.split(",") if t] if args.previous else previous_tags(args.tag, args.count)
        olds.sort(key=tag_version, reverse=True)
        print(f"新版 {args.tag},从这些旧版做增量: {', '.join(olds) or '(无)'}", flush=True)
        jobs = []
        for arch, suffix in ARCHES:
            new_archive = os.path.join(args.dist, archive_names(args.tag, suffix)[0])
            new_app = extract(new_archive, os.path.join(work, f"new-{arch}"))
            for old in olds:
                names = archive_names(old, suffix)
                old_dir = args.old_archives or os.path.join(work, f"dl-{old}")
                if not args.old_archives:
                    os.makedirs(old_dir, exist_ok=True)
                    # 给几个 --pattern 时,gh 下对得上的那个;一个都对不上才失败。
                    patterns = [a for name in names for a in ("--pattern", name)]
                    got = subprocess.run(["gh", "release", "download", old, "--repo", REPO, *patterns, "--dir", old_dir],
                                         capture_output=True, text=True)
                    if got.returncode != 0:
                        warn(f"{old} 没有 {' / '.join(names)},跳过这一份增量: {got.stderr.strip()[-200:]}")
                        continue
                old_archive = next((p for p in (os.path.join(old_dir, n) for n in names) if os.path.isfile(p)), None)
                if old_archive is None:
                    warn(f"{old_dir} 里找不到 {' / '.join(names)},跳过这一份增量")
                    continue
                old_app = extract(old_archive, os.path.join(work, f"old-{old}-{arch}"))
                exe_size, locales, sparkle_version = sparkle_facts(old_app)
                if sparkle_version < MIN_CLIENT_SPARKLE:
                    warn(f"{old} 带的 Sparkle {'.'.join(map(str, sparkle_version))} 应用不了第 {DELTA_FORMAT} 版增量,跳过")
                    continue
                jobs.append({"arch": arch, "old": old, "old_app": old_app, "new_app": new_app,
                             "from_version": bundle_version(old_app), "exe_size": exe_size, "locales": locales,
                             "delta": os.path.join(args.out, f"Lyrimuse-v{version}-macos{suffix}-from-{old}.delta"),
                             "archive_size": os.path.getsize(new_archive)})
        new_version = {arch: bundle_version(os.path.join(work, f"new-{arch}", "Lyrimuse.app")) for arch, _ in ARCHES}

        deadline = started + BUDGET_SECONDS
        lanes = [[j for j in jobs if j["arch"] == arch] for arch, _ in ARCHES]
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(lanes)) as pool:
            results = [r for lane in pool.map(lambda l: run_lane(l, args.binary_delta, work, deadline), lanes) for r in lane]

        made = []
        failed = 0
        fragments = {arch: [] for arch, _ in ARCHES}
        for r in sorted(results, key=lambda r: (r["arch"], tag_version(r["old"])), reverse=True):
            if "error" in r or "too_big" in r or "skipped" in r:
                if "error" in r:
                    failed += 1
                    warn(f"{r['arch']} {r['old']} → {args.tag} 的增量没做成,不进 appcast: {r['error']}")
                elif "too_big" in r:
                    print(f"不发  {os.path.basename(r['delta'])}  是整包的 {r['too_big']}(上限 {MAX_SHARE:.0%},"
                          f"{r['seconds']} 秒)", flush=True)
                else:
                    print(f"不做  {os.path.basename(r['delta'])}  {r['skipped']}", flush=True)
                if os.path.exists(r["delta"]):
                    os.remove(r["delta"])
                continue
            name = os.path.basename(r["delta"])
            length = os.path.getsize(r["delta"])
            sig = sign(args.sign_update, r["delta"], key)
            url = f"{args.download_base}/{args.tag}/{name}"
            fragments[r["arch"]].append(
                f'        <enclosure url="{url}" sparkle:version="{new_version[r["arch"]]}" '
                f'sparkle:shortVersionString="{version}" sparkle:deltaFrom="{r["from_version"]}" '
                f'sparkle:deltaFromSparkleExecutableSize="{r["exe_size"]}" '
                f'sparkle:deltaFromSparkleLocales="{",".join(r["locales"])}" '
                f'sparkle:edSignature="{sig}" length="{length}" type="application/octet-stream" />')
            made.append(name)
            print(f"ok  {name}  {length:,} 字节 = 整包的 {100 * length / r['archive_size']:.1f}%  "
                  f"(从 {r['from_version']},{r['seconds']} 秒)", flush=True)
        for arch, _ in ARCHES:
            with open(os.path.join(args.out, f"deltas-{arch}.xml"), "w", encoding="utf-8") as f:
                if fragments[arch]:
                    f.write("      <sparkle:deltas>\n" + "\n".join(fragments[arch]) + "\n      </sparkle:deltas>\n")
        with open(os.path.join(args.out, "deltas.txt"), "w", encoding="utf-8") as f:
            f.write("".join(n + "\n" for n in made))
        print(f"共 {len(made)} 份增量(计划 {len(jobs)} 份),用时 {time.time() - started:.0f} 秒", flush=True)
        if failed:
            warn(f"{failed} 份增量没做成,那些旧版的用户这次下整包")
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
