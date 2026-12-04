#!/usr/bin/env python3
"""拦 Swift 里类型检查会爆的两种长链。

1. 用 + 连起来的可选数组:`(a.map { [...] } ?? []) + (b.map { [...] } ?? []) + ...` 三段及以上。本机 swift build
   编得过,CI 的 macOS runner 上会报「the compiler is unable to type-check this expression in reasonable time」,
   本地的提交校验拦不住。逐项 append 写(`if let x { items.append(...) }`)。
2. 同一层括号里 NIL_LIMIT 个及以上 `??` 连成一条(跨行续写的也算,参数、下标里嵌套的那几个各算各的层)。
   操作数混着 `T?` 和 `T` 时类型检查按段数指数涨,9 段那条要两秒多。改成 `[T?]` 数组取第一个有值的
   (`[a, b, c].lazy.compactMap { $0 }.first`),或拆成几个标了类型的中间量。见 15 章决策 149。

用法:python3 scripts/check-swift-plus-chains.py [文件…](不带参数扫 lyrimuse/Sources 下全部 .swift)。
有命中打印 文件:行号 并以 1 退出。
"""
import glob
import re
import sys

LIMIT = 3
NIL_LIMIT = 6
STRING = re.compile(r'"(?:[^"\\\n]|\\.)*"')
CONT = re.compile(r"\s*\+\s*\(")
JOIN = re.compile(r"\?\? \[\]\)\s*\+\s*\(")


def segments(line):
    """这一行里用 + 连着的可选数组段数:行内每个 `?? []) + (` 接上一段,再加上行里最后那一段。注释行、没有 `?? [])` 的行算 0。"""
    if line.lstrip().startswith("//") or "?? [])" not in line:
        return 0
    return len(JOIN.findall(line)) + 1


def scan(path):
    lines = open(path, encoding="utf-8").read().split("\n")
    hits, i = [], 0
    while i < len(lines):
        n = segments(lines[i])
        if not n:
            i += 1
            continue
        j = i + 1
        while j < len(lines) and CONT.match(lines[j]) and segments(lines[j]):
            n += segments(lines[j])
            j += 1
        if n >= LIMIT:
            hits.append((i + 1, n))
        i = j
    return hits


def code_part(line):
    """去掉字符串字面量和行尾注释,只留代码。"""
    line = STRING.sub('""', line)
    cut = line.find("//")
    return line if cut < 0 else line[:cut]


def nil_chains(path):
    """[(行号, 同一层里 ?? 的个数)]:一条语句按「下一行以 ?? 开头、或这一行以 ?? 结尾」接上续行。"""
    lines = [code_part(l) for l in open(path, encoding="utf-8").read().split("\n")]
    hits, i = [], 0
    while i < len(lines):
        j = i + 1
        while j < len(lines) and (lines[j].lstrip().startswith("??") or lines[j - 1].rstrip().endswith("??")):
            j += 1
        text = " ".join(lines[i:j])
        if "??" in text:
            counts, worst, k = [0], 0, 0
            while k < len(text):
                c = text[k]
                if c in "([{":
                    counts.append(0)
                elif c in ")]}":
                    worst = max(worst, counts.pop() if len(counts) > 1 else 0)
                elif text.startswith("??", k):
                    counts[-1] += 1
                    k += 1
                k += 1
            worst = max([worst] + counts)
            if worst >= NIL_LIMIT:
                hits.append((i + 1, worst))
        i = j
    return hits


def main(argv):
    files = argv or sorted(glob.glob("lyrimuse/Sources/**/*.swift", recursive=True))
    bad = 0
    for f in files:
        if not f.endswith(".swift"):
            continue
        for line, n in scan(f):
            print(f"{f}:{line}: {n} 段可选数组用 + 连在一起,CI 上会类型检查超时;改成逐项 append")
            bad += 1
        for line, n in nil_chains(f):
            print(f"{f}:{line}: 同一层里 {n} 个 ?? 连成一条(上限 {NIL_LIMIT - 1}),类型检查会很慢、CI 上可能超时;"
                  "改成 [T?] 数组取第一个有值的,或拆成几个标了类型的中间量(见 15 章决策 149)")
            bad += 1
    if bad:
        return 1
    print("Swift 可选数组 + 链、?? 长链检查:通过")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
