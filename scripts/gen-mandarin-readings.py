#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 Unihan 生成普通话读音表:多音字的规范读音,加上普通话全部音节。

    python3 scripts/gen-mandarin-readings.py                       # 重新生成(联网下载 Unihan)
    python3 scripts/gen-mandarin-readings.py --unihan-dir <目录>    # 用本地已解压的 Unihan 数据
    python3 scripts/gen-mandarin-readings.py --check                # 只校验产物是不是最新,不写文件

产物(跟本脚本一起提交):lyrimuse/Sources/LyrimuseCore/Lyrics/MandarinReadingsTable.swift

数据:Unihan_Readings.txt 的 kTGHZ2013 字段,即《通用规范汉字字典》(2013)收的 8105 字的读音。
  - polyphones:读音不止一个的字和它的全部读音。单音字不收,`MandarinReading` 拿系统逐字转写的读音当它的规范读音。
  - syllables:8105 字全部读音去掉声调后的音节,切分词器连写的读音(「yīnyuè」)用。

读音表只从上游数据来,读错了找通用做法,不往产物里手工加字(10 章决策 44)。
产物里不写生成时间,只写 Unicode 版本:带时间戳的话 --check 每次都会判不一致。
"""
import argparse
import io
import os
import re
import sys
import unicodedata
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "lyrimuse", "Sources", "LyrimuseCore", "Lyrics", "MandarinReadingsTable.swift")
UNIHAN_URL = "https://www.unicode.org/Public/UCD/latest/ucd/Unihan.zip"
READINGS = "Unihan_Readings.txt"
TONES = {"\u0304", "\u0301", "\u030c", "\u0300"}
PER_LINE = 60


def load_readings(unihan_dir):
    if unihan_dir:
        with open(os.path.join(unihan_dir, READINGS), encoding="utf-8") as f:
            text = f.read()
    else:
        print("下载 %s …" % UNIHAN_URL, file=sys.stderr)
        with urllib.request.urlopen(UNIHAN_URL, timeout=120) as resp:
            with zipfile.ZipFile(io.BytesIO(resp.read())) as z:
                text = z.read(READINGS).decode("utf-8")
    m = re.search(r"^#\s*Unicode Version:?\s+(\S+)", text, re.M)
    table = {}
    for line in text.splitlines():
        parts = line.split("\t")
        if len(parts) != 3 or parts[1] != "kTGHZ2013":
            continue
        # 值形如 "482.140:zhòng 042.080:chóng":页码.序号:读音。
        found = [unicodedata.normalize("NFC", v.split(":", 1)[1]) for v in parts[2].split()]
        table[chr(int(parts[0][2:], 16))] = list(dict.fromkeys(found))
    return table, (m.group(1) if m else "unknown")


def toneless(syllable):
    return unicodedata.normalize("NFC", "".join(c for c in unicodedata.normalize("NFD", syllable) if c not in TONES))


def wrapped(items):
    lines = [" ".join(items[i:i + PER_LINE]) for i in range(0, len(items), PER_LINE)]
    return "\n".join("        " + line for line in lines)


def render(table, version):
    polyphones = [c + ",".join(r) for c, r in sorted(table.items()) if len(r) > 1]
    syllables = sorted({toneless(s) for r in table.values() for s in r})
    return '''// 由 scripts/gen-mandarin-readings.py 生成 —— **不要手改这个文件**。
//
// 数据来源:Unicode Unihan {version} 的 kTGHZ2013 字段(《通用规范汉字字典》,2013),按 Unicode License v3 使用,
// 许可全文见 THIRD_PARTY_LICENSES。用法见 MandarinReading.swift。
package enum MandarinReadingsTable {{
    /// 收了 {total} 字里读音不止一个的 {count} 字:字后面紧跟它的全部读音,逗号分开。
    package static let polyphones = """
{polyphones}
        """

    /// 普通话的全部音节,不带声调。
    package static let syllables = """
{syllables}
        """
}}
'''.format(version=version, total=len(table), count=len(polyphones),
           polyphones=wrapped(polyphones), syllables=wrapped(syllables))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--unihan-dir", help="已解压的 Unihan 数据目录(缺省时联网下载)")
    p.add_argument("--check", action="store_true", help="只校验产物是否最新,不写文件")
    args = p.parse_args()
    table, version = load_readings(args.unihan_dir)
    if len(table) < 8000:
        sys.exit("kTGHZ2013 只读到 %d 字,上游格式可能变了" % len(table))
    want = render(table, version)
    if args.check:
        got = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
        if got != want:
            sys.exit("过期: %s(重新跑一次 scripts/gen-mandarin-readings.py)" % OUT)
        print("产物是最新的(Unihan %s)" % version)
        return
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(want)
    print("Unihan %s:%d 字,写出 %s(%d 字节)" % (version, len(table), OUT, len(want.encode("utf-8"))))


if __name__ == "__main__":
    main()
