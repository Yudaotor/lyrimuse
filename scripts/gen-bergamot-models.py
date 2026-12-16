#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 Firefox Remote Settings 的翻译模型清单生成 App 内置的下载清单。

  python3 scripts/gen-bergamot-models.py            重新拉清单,改写生成物
  python3 scripts/gen-bergamot-models.py --check    只比对:清单变了就退出码 1(要联网,发版前跑,不进 CI)
  python3 scripts/gen-bergamot-models.py --input <records.json>   用存好的那份,不联网

生成 lyrimuse/Sources/LyrimuseCore/Lyrics/BergamotModelCatalog+Generated.swift。App 只认这份清单里的地址和两个 sha256
(压缩包、解压后),不在运行时读 Remote Settings。只收桌面正式版 Firefox 用的那些,同一方向取版本最高的。
"""
import json
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "lyrimuse/Sources/LyrimuseCore/Lyrics/BergamotModelCatalog+Generated.swift"
RECORDS = "https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models-v2/records"
# 桌面正式版会用到的过滤条件;其余(Android、nightly 频道)不要,没见过的新条件直接报错、由人看。
DESKTOP = {"", "env.appinfo.OS != 'Android'"}
SKIPPED = {"env.appinfo.OS == 'Android'", "env.channel == 'default' || env.channel == 'nightly'"}
# 清单里的文件类型 → 模型目录里的文件名(helper 认的那四个)。源和目标共用一份词表的,两个名字都落这一份。
NAMES = {"model": ["model.bin"], "lex": ["lex.bin"], "vocab": ["srcvocab.spm", "trgvocab.spm"],
         "srcvocab": ["srcvocab.spm"], "trgvocab": ["trgvocab.spm"]}
COMPLETE = {"model.bin", "lex.bin", "srcvocab.spm", "trgvocab.spm"}
HEX = re.compile(r"^[0-9a-f]{64}$")
LOCATION = re.compile(r"^main-workspace/translations-models-v2/[A-Za-z0-9._-]+\.zst$")
LANG = re.compile(r"^[a-z]{2,3}(-[A-Z][a-z]{3})?$")


def fail(msg):
    sys.exit("gen-bergamot-models: " + msg)


def load(argv):
    if "--input" in argv:
        raw = Path(argv[argv.index("--input") + 1]).read_bytes()
    else:
        with urllib.request.urlopen(RECORDS, timeout=30) as r:
            raw = r.read()
    return json.loads(raw)["data"]


def version_key(v):
    if not re.fullmatch(r"\d+(\.\d+)*", v):
        fail("认不出的版本号 %r" % v)
    return tuple(int(p) for p in v.split("."))


def collect(records):
    packs = {}
    for r in records:
        rule = r.get("filter_expression", "")
        if rule in SKIPPED:
            continue
        if rule not in DESKTOP:
            fail("没见过的过滤条件 %r" % rule)
        a = r["attachment"]
        pair = (r["sourceLanguage"], r["targetLanguage"])
        ok = (all(LANG.match(c) for c in pair) and r["fileType"] in NAMES and LOCATION.match(a["location"])
              and HEX.match(a["hash"]) and HEX.match(r["decompressedHash"]) and a["size"] > 0 and r["decompressedSize"] > 0)
        if not ok:
            fail("记录格式不对: %s" % json.dumps(r, ensure_ascii=False)[:300])
        packs.setdefault(pair, {}).setdefault(r["version"], []).append(r)
    out = {}
    for pair, versions in sorted(packs.items()):
        version = max(versions, key=version_key)
        files = versions[version]
        names = [n for f in files for n in NAMES[f["fileType"]]]
        if sorted(names) != sorted(COMPLETE):
            fail("%s-%s %s 的文件不齐或重复: %s" % (*pair, version, names))
        out[pair] = (version, sorted(files, key=lambda f: f["fileType"]))
    return out


def render(packs):
    lines = [
        "// 由 scripts/gen-bergamot-models.py 从 Firefox Remote Settings 的 translations-models-v2 生成,请勿手改。\n",
        "// 每个方向一行「源 目标 版本」,下面缩进的是它的文件:",
        "落盘文件名(逗号分隔) 地址末段 压缩后字节数 压缩包sha256 解压后字节数 解压后sha256。\n",
        "\nextension BergamotModelCatalog {\n",
        '    static let generatedTable = """\n',
    ]
    for (src, dst), (version, files) in packs.items():
        lines.append("        %s %s %s\n" % (src, dst, version))
        for f in files:
            a = f["attachment"]
            lines.append("          %s %s %d %s %d %s\n" % (
                ",".join(NAMES[f["fileType"]]), a["location"].rsplit("/", 1)[1], a["size"], a["hash"],
                f["decompressedSize"], f["decompressedHash"]))
    lines.append('        """\n}\n')
    return "".join(lines)


def main():
    packs = collect(load(sys.argv[1:]))
    if any("en" not in pair for pair in packs):
        fail("出现了不经英语的方向,两跳的规划要跟着改: %s" % [p for p in packs if "en" not in p])
    text = render(packs)
    current = OUT.read_text(encoding="utf-8") if OUT.exists() else None
    if current == text:
        print("✓ %d 个方向,跟线上清单一致" % len(packs))
        return 0
    if "--check" in sys.argv[1:]:
        print("✗ 线上清单变了,跑 `python3 scripts/gen-bergamot-models.py` 重新生成")
        return 1
    OUT.write_text(text, encoding="utf-8")
    print("→ %s:%d 个方向" % (OUT.relative_to(ROOT), len(packs)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
