#!/usr/bin/env python3
"""校验 release.yml 生成的 appcast.xml 形状对不对。

用法:  python3 .github/scripts/check_appcast.py appcast.xml [--tag vX.Y.Z[-beta.N]] [--display-version X.Y.Z[-beta.N]] [--build-version X.Y.Z.B] [--prerelease true|false] [--deltas deltas.txt] [--source github|mirror]

# 为什么需要这道闸

appcast 只在**真打 tag** 时才生成得出来,而它错了的表现全是**静默**的:

  - 少一个 item          → 那个架构的用户再也收不到更新,只看到"已是最新"
  - 两个 item 顺序反了   → Apple 芯片用户被换成只含 x86_64 的 Intel 包:经 Rosetta 跑,macOS 27 弹「需要更新
                            App」,没装 Rosetta 的直接打不开
  - 指到 -universal 包   → 那是只给手动下载的 dmg,没有更新包,Sparkle 下不到
  - hardwareRequirements 写成 <enclosure> 的属性而不是 <item> 的子元素
                          → 解析通过、匹配不到任何东西,于是把 arm64 包递给每个 Intel
                            客户端 —— 一个在他们机器上根本起不来的包
  - edSignature 或 length 为空 → Sparkle 拒收,用户端仍然只显示"已是最新"
  - enclosure 指回 zip     → 照样能更新,只是每个用户白下三成多的体积(更新包是 tar.xz,
                            见 docs/features 15 章决策 34;zip 只给 Homebrew cask 和手动下载)

没有哪一条会让发布流程报错,全靠用户来报"更新没了"。所以在 CI 里当场断言。

# 为什么是独立文件而不是内嵌 heredoc

放独立文件而不是内嵌进 release.yml:`run: |` 块里每一行的缩进都不能浅于块本身,而 heredoc 的体又
必须顶格(否则 python 收到的每行都带前导空白、直接 IndentationError),两条互相冲突。独立文件还能本地直接跑:

    python3 .github/scripts/check_appcast.py 某份appcast.xml

# 判据来自哪里

两个 item 的分流机制见 Sparkle 的 SUAppcastDriver.filterSupportedAppcast:(先按
arm64HardwareRequirementIsOK 剔,再 bestItemFromAppcastItems: 挑)与它自己的单测
Tests/SUAppcastTest.swift testARM64Requirement。"版本相同取先出现的那个"来自
bestItemFromAppcastItems: 的注释 "if two items are equal, we must select the first
matching one" —— 这就是顺序必须 arm64 在前的原因。

# 可选参数(release.yml 全部传;本地只传文件名也能跑基础形状检查)

  --tag             enclosure 必须落在 releases/download/<tag>/ 目录下(--source mirror 时是 R2 的 <tag>/),**不许**再指
                    releases/latest/:预发布不是 latest,latest 链接在它的 appcast 里会解析到最新正式版的目录、404。
  --display-version sparkle:shortVersionString 与更新包文件名里的版本(Lyrimuse-v<版本>-macos-apple-silicon|-intel.tar.xz)。
  --build-version   sparkle:version(元素与 enclosure 属性)必须等于它,且是四段纯数字 —— Sparkle 的比较器
                    实测把 "-" 之后全忽略,展示版本不能直接当比较用的版本(见 lyrimuse/scripts/build-version.sh)。
  --prerelease      true 时每个 item 必须带 <sparkle:channel>beta</sparkle:channel>,false 时一个都不许带:
                    这是「预发布不推给没打开测试版开关的用户」的第二道保险(第一道是 GitHub 的 latest 不含 prerelease)。
  --deltas          make_deltas.py 写的 deltas.txt:appcast 里的增量包必须正好是这些文件,一个不多一个不少。
  --source          github(默认,GitHub Release 上那份)或 mirror(mirror_to_r2.py 写到 R2 的那份):整包 enclosure 该在哪个源。

# 增量包(<sparkle:deltas>,见 15 章决策 169)

每个 item 可以带一段 <sparkle:deltas>,里面每个 enclosure 是「从某个旧版升到这一版」的增量包。增量包只放 R2,
两份 appcast 都一样(15 章决策 170)。不管带不带 --deltas 都查:url 是 R2 上跟整包同名的 tag 目录
(MIRROR_BASE/<tag>/)、以 .delta 结尾、架构跟所在 item 一致(arm64 item 不许挂 -intel 的增量,
反过来也不行:Sparkle 应用增量时按旧包的文件逐个打补丁,架构不对就应用失败、退回整包,白下一份)、
sparkle:version 跟 item 一致、sparkle:deltaFrom 是比这一版小的四段构建号且同一 item 里不重复、edSignature 和
length 不空。增量坏了 Sparkle 会退回整包,所以这些错不会让用户装不上,只会让每个用户多下一份。
"""
from __future__ import annotations  # 本机 python 3.9 也要能跑:注解里的 `str | None` 靠它延迟求值

import argparse
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
BUILD_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+\.\d+$")
# appcast 的 enclosure 指向的更新包格式,跟 lyrimuse/package.sh 产出的那份一致。
UPDATE_SUFFIX = ".tar.xz"
DELTA_SUFFIX = ".delta"
# R2 镜像的根(App 的 UpdateSource.mirrorBase):增量包只在这里,镜像 appcast 的整包也在这里。
MIRROR_BASE = "https://dl.yudaotor.me/lyrimuse"


# 只给手动下载的兼容包(package.sh 只给它出 dmg):任何 enclosure 都不许指它。
MANUAL_ONLY = "-universal"


def build_tuple(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def check_deltas(item: ET.Element, where: str, item_version: str, tag_dir: str, intel: bool) -> tuple[list[str], list[str]]:
    """查一个 item 里 <sparkle:deltas> 的每个 enclosure;返回 (问题, 增量文件名)。"""
    problems: list[str] = []
    names: list[str] = []
    blocks = item.findall(f"{{{SPARKLE_NS}}}deltas")
    if len(blocks) > 1:
        problems.append(f"{where} 有 {len(blocks)} 段 <sparkle:deltas>,只能有一段")
    seen_from: set[str] = set()
    for block in blocks:
        encs = block.findall("enclosure")
        if not encs:
            problems.append(f"{where} 的 <sparkle:deltas> 是空的:没有增量就别写这一段")
        for enc in encs:
            url = enc.get("url") or ""
            name = url.rsplit("/", 1)[-1]
            names.append(name)
            here = f"{where} 增量 {name!r}"
            if not url.endswith(DELTA_SUFFIX):
                problems.append(f"{here} url 不是 {DELTA_SUFFIX}: {url!r}")
            if tag_dir and url.rsplit("/", 1)[0] != f"{MIRROR_BASE}/{tag_dir}":
                problems.append(f"{here} 不在 R2 的 {MIRROR_BASE}/{tag_dir}/ 下(增量包只放 R2,GitHub Release 上没有): {url!r}")
            if MANUAL_ONLY in name:
                problems.append(f"{here} 是兼容包的增量:兼容包不进 appcast")
            if intel != ("-intel-" in name):
                problems.append(f"{here} 架构跟所在 item 不一致:{'intel' if intel else 'arm64'} item 挂了"
                                f"{'' if intel else ' -intel'} 的增量,应用时会失败、退回整包,白下一份")
            if not (enc.get(f"{{{SPARKLE_NS}}}edSignature") or ""):
                problems.append(f"{here} 没有 sparkle:edSignature")
            length = enc.get("length") or ""
            if not length.isdigit() or int(length) <= 0:
                problems.append(f"{here} length 非法: {length!r}")
            version = (enc.get(f"{{{SPARKLE_NS}}}version") or "").strip()
            if version != item_version:
                problems.append(f"{here} sparkle:version({version!r})跟 item 的({item_version!r})不一致")
            delta_from = (enc.get(f"{{{SPARKLE_NS}}}deltaFrom") or "").strip()
            if not BUILD_VERSION_RE.match(delta_from):
                problems.append(f"{here} sparkle:deltaFrom 不是四段纯数字构建号: {delta_from!r}")
            elif BUILD_VERSION_RE.match(item_version) and build_tuple(delta_from) >= build_tuple(item_version):
                problems.append(f"{here} sparkle:deltaFrom {delta_from} 不比这一版 {item_version} 旧")
            if delta_from in seen_from:
                problems.append(f"{here} sparkle:deltaFrom {delta_from} 重复")
            seen_from.add(delta_from)
            size = enc.get(f"{{{SPARKLE_NS}}}deltaFromSparkleExecutableSize") or ""
            if not size.isdigit() or int(size) <= 0:
                problems.append(f"{here} sparkle:deltaFromSparkleExecutableSize 非法: {size!r}")
            if not (enc.get(f"{{{SPARKLE_NS}}}deltaFromSparkleLocales") or "").strip():
                problems.append(f"{here} 没有 sparkle:deltaFromSparkleLocales")
    return problems, names


def check(path: str, tag: str | None = None, display_version: str | None = None,
          build_version: str | None = None, prerelease: bool | None = None,
          expected_deltas: list[str] | None = None, source: str = "github") -> list[str]:
    problems: list[str] = []
    try:
        root = ET.parse(path).getroot()
    except (ET.ParseError, OSError) as e:
        return [f"读不了/解析不动 {path}: {e}"]

    items = root.findall("./channel/item")
    delta_names: list[str] = []
    if len(items) != 2:
        problems.append(f"item 数应为 2(arm64 + intel),实际 {len(items)}")

    for i, item in enumerate(items):
        where = f"item[{i}]"
        hw = [e.text for e in item.findall(f"{{{SPARKLE_NS}}}hardwareRequirements")]
        enc = item.find("enclosure")
        if enc is None:
            problems.append(f"{where} 没有 <enclosure>")
            continue
        url = enc.get("url") or ""
        sig = enc.get(f"{{{SPARKLE_NS}}}edSignature") or ""
        length = enc.get("length") or ""

        # 顺手兜住"写成属性"那个坑:属性形态解析得过,但 Sparkle 读的是子元素。
        if enc.get(f"{{{SPARKLE_NS}}}hardwareRequirements") or enc.get("sparkle:hardwareRequirements"):
            problems.append(
                f"{where} 把 hardwareRequirements 写成了 <enclosure> 的属性 —— "
                "Sparkle 只认 <item> 的子元素,属性形态会静默匹配不到任何东西")
        if not sig:
            problems.append(f"{where} 没有 sparkle:edSignature")
        if not length.isdigit() or int(length) <= 0:
            problems.append(f"{where} length 非法: {length!r}")
        if MANUAL_ONLY in url.rsplit("/", 1)[-1]:
            problems.append(f"{where} 指向了 {MANUAL_ONLY} 包:它只给手动下载,不进 appcast(装了它的人按芯片换成主包或 -intel 包): {url!r}")
        if not url.endswith(UPDATE_SUFFIX):
            problems.append(f"{where} enclosure url 不是 {UPDATE_SUFFIX}: {url!r}")
        if "/releases/latest/" in url:
            problems.append(
                f"{where} enclosure url 指向 releases/latest/ —— 预发布不是 latest,这个链接在它的 appcast 里"
                f"会落到最新正式版的目录、404;必须是 releases/download/<tag>/: {url!r}")
        if source == "mirror":
            want_dir = f"{MIRROR_BASE}/{tag}/" if tag else f"{MIRROR_BASE}/v"
            if not url.startswith(want_dir):
                problems.append(f"{where} 镜像 appcast 的 enclosure url 不在 {want_dir} 下: {url!r}")
        elif tag and f"/releases/download/{tag}/" not in url:
            problems.append(f"{where} enclosure url 不在 releases/download/{tag}/ 目录下: {url!r}")
        if display_version:
            expected_name = f"Lyrimuse-v{display_version}-macos{'-intel' if i == 1 else '-apple-silicon'}{UPDATE_SUFFIX}"
            if not url.endswith("/" + expected_name):
                problems.append(f"{where} 更新包文件名应为 {expected_name},实际 {url.rsplit('/', 1)[-1]!r}")
            short = (item.findtext(f"{{{SPARKLE_NS}}}shortVersionString") or "").strip()
            if short != display_version:
                problems.append(f"{where} sparkle:shortVersionString 应为 {display_version!r},实际 {short!r}")
        item_version = (item.findtext(f"{{{SPARKLE_NS}}}version") or "").strip()
        enclosure_version = (enc.get(f"{{{SPARKLE_NS}}}version") or "").strip()
        if item_version and not BUILD_VERSION_RE.match(item_version):
            problems.append(
                f"{where} sparkle:version 不是四段纯数字: {item_version!r} —— Sparkle 的比较器忽略 '-' 之后的内容,"
                "展示版本不能直接当比较用的构建号(见 lyrimuse/scripts/build-version.sh)")
        if enclosure_version != item_version:
            problems.append(f"{where} enclosure 的 sparkle:version 属性({enclosure_version!r})与元素({item_version!r})不一致")
        if build_version and item_version != build_version:
            problems.append(f"{where} sparkle:version 应为 {build_version!r},实际 {item_version!r}")
        channels = [(e.text or "").strip() for e in item.findall(f"{{{SPARKLE_NS}}}channel")]
        if prerelease is True and channels != ["beta"]:
            problems.append(f"{where} 预发布 item 必须且只能带一个 <sparkle:channel>beta</sparkle:channel>,实际 {channels!r}")
        if prerelease is False and channels:
            problems.append(f"{where} 正式版 item 不该带 sparkle:channel,实际 {channels!r} —— 带了正式用户就收不到这一版")
        tag_dir = url.rsplit("/", 2)[-2] if url.count("/") >= 2 else ""
        delta_problems, names = check_deltas(item, where, item_version, tag or tag_dir, i == 1)
        problems += delta_problems
        delta_names += names

        if i == 0:
            if hw != ["arm64"]:
                problems.append(
                    f"{where} 必须且只能带一个 hardwareRequirements=arm64,实际 {hw!r}")
            if "-intel." in url:
                problems.append(
                    f"{where} 指向了 -intel 包 —— 两个 item 顺序反了。版本号相同时 Sparkle "
                    "取先出现的那个,Apple 芯片用户会被换成只含 x86_64 的包(经 Rosetta 跑,没装 Rosetta 的打不开)")
        else:
            if hw:
                problems.append(
                    f"{where}(intel)不该带 hardwareRequirements,实际 {hw!r} —— "
                    "带了就等于 Intel 客户端把它也剔掉,两个架构都收不到更新")
            if "-intel." not in url:
                problems.append(f"{where} 应指向 -intel 包,实际 {url!r}")

    # 两个 item 必须是同一个版本(它们是同一次发布的两种架构,不是两次发布)。
    versions = {
        (item.findtext(f"{{{SPARKLE_NS}}}version") or "").strip()
        for item in items
    }
    if len(versions) > 1:
        problems.append(f"两个 item 的 sparkle:version 不一致: {sorted(versions)!r}")
    if "" in versions:
        problems.append("有 item 缺 sparkle:version")
    if len(delta_names) != len(set(delta_names)):
        problems.append(f"增量包文件名有重复: {sorted(delta_names)!r}")
    if expected_deltas is not None and sorted(delta_names) != sorted(expected_deltas):
        problems.append(f"appcast 里的增量包跟生成的对不上:appcast {sorted(delta_names)!r},生成的 {sorted(expected_deltas)!r}")

    return problems


def parse_bool(value: str) -> bool:
    lowered = value.strip().lower()
    if lowered in ("true", "yes", "1"):
        return True
    if lowered in ("false", "no", "0"):
        return False
    raise argparse.ArgumentTypeError(f"--prerelease 要 true/false,收到 {value!r}")


def main() -> int:
    parser = argparse.ArgumentParser(description="校验 release.yml 生成的 appcast.xml 形状", add_help=True)
    parser.add_argument("path")
    parser.add_argument("--tag", help="Release 的 tag(vX.Y.Z 或 vX.Y.Z-beta.N),enclosure 必须在它的目录下")
    parser.add_argument("--display-version", help="展示版本 = tag 去 v,对 shortVersionString 与更新包文件名")
    parser.add_argument("--build-version", help="四段纯数字构建号,对 sparkle:version")
    parser.add_argument("--prerelease", type=parse_bool, default=None, help="true/false:预发布 item 必须带 beta channel,正式版不许带")
    parser.add_argument("--deltas", help="make_deltas.py 写的 deltas.txt,appcast 里的增量包必须正好是这些")
    parser.add_argument("--source", choices=("github", "mirror"), default="github", help="这份 appcast 是哪个源的:整包 enclosure 该在哪")
    args = parser.parse_args()
    expected = None
    if args.deltas:
        with open(args.deltas, encoding="utf-8") as f:
            expected = [line.strip() for line in f if line.strip()]
    problems = check(args.path, tag=args.tag, display_version=args.display_version,
                     build_version=args.build_version, prerelease=args.prerelease, expected_deltas=expected, source=args.source)
    if problems:
        print("appcast 自检失败:", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1
    print(f"appcast 自检通过({args.source}):2 个 item,arm64 在前带 hardwareRequirements,intel 在后不带;"
          f"增量包 {len(expected) if expected is not None else '(未核对清单)'} 份,都在 {MIRROR_BASE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
