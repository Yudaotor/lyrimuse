#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""拦 selftest 里拿实际耗时做上限的断言:「从某一刻到现在过了多久」被比成小于(或不大于)一个数。

机器忙时这类断言会误红,改成拿结果判、等信号或计数,或让被测代码露出状态(15 章决策 152)。

认作「实际耗时」的写法(只看源码,字符串字面量和 // 注释先去掉):
  - `Date().timeIntervalSince(…)`、`Date.now.timeIntervalSince(…)`、任何 `….timeIntervalSinceNow`;
  - 从时钟取值的变量(`let t0 = Date()` / `CFAbsoluteTimeGetCurrent()` / `ProcessInfo.processInfo.systemUptime` /
    `DispatchTime.now()` / `ContinuousClock.now` / `mach_absolute_time()` / `CACurrentMediaTime()` / 单调时钟的
    `clock_gettime_nsec_np`)之间、或时钟读数减去它们的差,`a.timeIntervalSince(b)`、`a.duration(to: b)` 两头都是这种变量;
  - 赋值成上面任一种的变量(`let took = Date().timeIntervalSince(start)`),可以连着传几层。
命中:同一条语句里这类值出现在 `<` / `<=` 左边,或 `>` / `>=` 右边。`while` / `repeat` 开头的语句(轮询到截止)不算;
下限(`停够时长才返回` 那种 `>=`)不算。

漏网:先把比较结果存进变量再断言(`let fast = took < 2` 后面 `expectEqual(fast, true)` 同样算,因为整条赋值也查);
经函数参数传进别的函数里再比的查不到。

用法:
  python3 scripts/check-selftest-wallclock.py [文件或目录…]   # 不带参数扫 lyrimuse/Sources/lyrimuse-selftest,先跑自检
  python3 scripts/check-selftest-wallclock.py --selftest      # 只跑自检
有命中打印 文件:行号 和那条语句,以 1 退出。
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_ROOTS = ["lyrimuse/Sources/lyrimuse-selftest"]

CLOCK_READ = (r"(?:Date\(\)|Date\.now|CFAbsoluteTimeGetCurrent\(\)|ProcessInfo\.processInfo\.systemUptime|"
              r"DispatchTime\.now\(\)(?:\.uptimeNanoseconds)?|(?:Continuous|Suspending)Clock(?:\(\))?\.now|"
              r"mach_absolute_time\(\)|CACurrentMediaTime\(\)|"
              r"clock_gettime_nsec_np\(CLOCK_(?:UPTIME_RAW|MONOTONIC|MONOTONIC_RAW)(?:_APPROX)?\))")
ASSIGN = re.compile(r"(?:\blet|\bvar|,)\s*(\w+)\s*(?::\s*[\w.<>?]+\s*)?=\s*(?!=)")
COMPARE = re.compile(r"(?<=\s)(<=|>=|<|>)(?=\s)")


LEXEME = re.compile(r'//|/\*|(#*)("""|")')
STRING_STOP = {'"': re.compile(r'[\\"\n]'), '"""': re.compile(r'\\|"""')}


def strip_code(text):
    """去掉字符串字面量(含多行、原始字符串)和注释,保留换行,让行号不变。"""
    out, i, n = [], 0, len(text)
    while i < n:
        m = LEXEME.search(text, i)
        if not m:
            out.append(text[i:])
            break
        out.append(text[i:m.start()])
        if m.group(0) == "//":
            j = text.find("\n", m.start())
            i = n if j < 0 else j
            continue
        if m.group(0) == "/*":
            j = text.find("*/", m.end())
            j = n if j < 0 else j + 2
            out.append("\n" * text.count("\n", m.start(), j))
            i = j
            continue
        hashes, quote = m.group(1), m.group(2)
        close = quote + hashes
        j = m.end()
        if hashes:
            k = text.find(close, j)
            if quote == '"':
                nl = text.find("\n", j)
                if nl >= 0 and (k < 0 or nl < k):
                    k = nl - len(close)
            j = n if k < 0 else k + len(close)
        else:
            stop = STRING_STOP[quote]
            while True:
                s2 = stop.search(text, j)
                if not s2:
                    j = n
                    break
                if s2.group(0) == "\\":
                    j = s2.start() + 2
                    continue
                j = s2.end() if s2.group(0) != "\n" else s2.start()
                break
        out.append('""' + "\n" * text.count("\n", m.start(), j))
        i = j
    return "".join(out)


def statements(code):
    """按括号深度把源码切成语句,返回 (起始行号, 文本)。"""
    result, buf, depth, start, line = [], [], 0, 1, 1
    for ch in code:
        if not buf and ch.isspace():
            if ch == "\n":
                line += 1
            continue
        if not buf:
            start = line
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth = max(0, depth - 1)
        if ch == "\n":
            line += 1
            if depth == 0:
                result.append((start, " ".join("".join(buf).split())))
                buf = []
                continue
        if ch in ";{}" and depth == 0:
            buf.append(ch)
            result.append((start, " ".join("".join(buf).split())))
            buf = []
            continue
        buf.append(ch)
    if buf:
        result.append((start, " ".join("".join(buf).split())))
    return result


def elapsed_pattern(clock_vars, elapsed_vars):
    alts = [r"Date(?:\(\)|\.now)\.timeIntervalSince\(", r"\.timeIntervalSinceNow\b", CLOCK_READ + r"\s*-\s*\w"]
    if clock_vars:
        cv = "(?:" + "|".join(sorted(map(re.escape, clock_vars))) + ")"
        alts += [r"\b" + cv + r"\s*-\s*" + cv + r"\b", r"\b" + cv + r"\.(?:timeIntervalSince|duration)\((?:to:\s*)?" + cv + r"\b"]
    if elapsed_vars:
        alts.append(r"\b(?:" + "|".join(sorted(map(re.escape, elapsed_vars))) + r")\b")
    return re.compile("|".join(alts))


def operand_spans(stmt, pos, op):
    """比较符两边各一段:往左到同层的 `(` `,` `&&` `||` `=` `return` 为止,往右同理。"""
    def scan(i, step):
        depth = 0
        while 0 <= i < len(stmt):
            c = stmt[i]
            if c in ")]" if step < 0 else c in "([":
                depth += 1
            elif c in "([" if step < 0 else c in ")]":
                if depth == 0:
                    return i
                depth -= 1
            elif depth == 0:
                if c in ",{}" or (c in "?:" and stmt[i - 1:i] == " " and stmt[i + 1:i + 2] == " "):
                    return i
                two = stmt[i - 1:i + 1] if step < 0 else stmt[i:i + 2]
                if two in ("&&", "||"):
                    return i
                if c == "=" and stmt[i - 1:i] not in "<>=!" and stmt[i + 1:i + 2] != "=":
                    return i
            i += step
        return i
    left = stmt[scan(pos - 1, -1) + 1:pos]
    right = stmt[pos + len(op):scan(pos + len(op), 1)]
    return left, right


def check_text(text):
    code = strip_code(text)
    stmts = statements(code)
    clock_vars, elapsed_vars = set(), set()
    clock_assign = re.compile(r"^\s*" + CLOCK_READ + r"\s*(?:[,;)}]|$)")
    for _, stmt in stmts:
        for m in ASSIGN.finditer(stmt):
            if clock_assign.match(stmt[m.end():]):
                clock_vars.add(m.group(1))
    while True:
        pat = elapsed_pattern(clock_vars, elapsed_vars)
        grown = False
        for _, stmt in stmts:
            for m in ASSIGN.finditer(stmt):
                rhs = stmt[m.end():]
                end = re.search(r",\s*\w+\s*(?::[^=]+)?=(?!=)", rhs)
                rhs = rhs[:end.start()] if end else rhs
                if m.group(1) not in elapsed_vars and m.group(1) not in clock_vars and pat.search(rhs) \
                        and not COMPARE.search(rhs):
                    elapsed_vars.add(m.group(1))
                    grown = True
        if not grown:
            break
    pat = elapsed_pattern(clock_vars, elapsed_vars)
    hits = []
    for line, stmt in stmts:
        if re.match(r"(?:\}\s*)?(?:while|repeat)\b", stmt):
            continue
        for m in COMPARE.finditer(stmt):
            op = m.group(1)
            left, right = operand_spans(stmt, m.start(), op)
            upper_side = left if op.startswith("<") else right
            if pat.search(upper_side):
                hits.append((line, stmt))
                break
    return hits


SELFTEST_RED = [
    'let started = Date()\nexpectEqual(fetch(x), nil, "a")\nexpectEqual(Date().timeIntervalSince(started) < 2, true, "b")\n',
    'let t0 = Date()\nlet took = Date().timeIntervalSince(t0)\nexpectEqual(took < 1 && other, true,\n    "c \\(took)")\n',
    'expectEqual(x.map { abs($0.readAt.timeIntervalSinceNow) < 5 }, true, "d")\n',
    'let a = CFAbsoluteTimeGetCurrent()\nlet dt = CFAbsoluteTimeGetCurrent() - a\nlet secs = dt * 1000\nexpectEqual(secs <= 30, true, "e")\n',
    'let from = ProcessInfo.processInfo.systemUptime\nrun()\nlet until = ProcessInfo.processInfo.systemUptime\nexpectEqual(5 > until - from, true, "f")\n',
    'let s = Date()\nlet fast = Date().timeIntervalSince(s) < 2\nexpectEqual(fast, true, "g")\n',
]
SELFTEST_GREEN = [
    'let from = ProcessInfo.processInfo.systemUptime\nrun()\nlet until = ProcessInfo.processInfo.systemUptime\nexpectEqual([until - from >= 0.03, true], [true, true], "lower")\n',
    'expectEqual(src.contains("Date().timeIntervalSince(lastDrag) > 1.5 && x < 2"), true, "string")\n',
    'let start = Date()\nwhile Date().timeIntervalSince(start) < 5, !done { usleep(1000) }\n',
    'let t0 = Date(timeIntervalSince1970: 0)\nexpectEqual(abs(e.timeIntervalSince(t0)) < 0.001, true, "fixed")\n',
    'let deadline = Date().addingTimeInterval(3)\nwhile Date() < deadline { poll() }\nexpectEqual(Date() < deadline, true, "deadline")\n',
    'let t0 = CFAbsoluteTimeGetCurrent()\nlet dt = CFAbsoluteTimeGetCurrent() - t0\nif dt > slowest.0 { slowest = (dt, "x") }\nprint(dt)\n',
    '// expectEqual(Date().timeIntervalSince(started) < 2, true, "comment")\nlet x: Array<Int> = []\n',
    'let s = Date()\nlet r = """\nDate().timeIntervalSince(s) < 2\n"""\n',
]


def selftest():
    bad = []
    for i, src in enumerate(SELFTEST_RED):
        if not check_text(src):
            bad.append("应命中的第 %d 例没命中" % (i + 1))
    for i, src in enumerate(SELFTEST_GREEN):
        hits = check_text(src)
        if hits:
            bad.append("不该命中的第 %d 例命中了: %s" % (i + 1, hits))
    for b in bad:
        print("check-selftest-wallclock 自检: " + b, file=sys.stderr)
    return not bad


def files(args):
    roots = args or [os.path.join(ROOT, r) for r in DEFAULT_ROOTS]
    for r in roots:
        if os.path.isfile(r):
            yield r
            continue
        for d, _, names in os.walk(r):
            for name in sorted(names):
                if name.endswith(".swift"):
                    yield os.path.join(d, name)


def main(argv):
    if argv == ["--selftest"]:
        return 0 if selftest() else 1
    if not argv and not selftest():
        return 1
    found = 0
    for path in files(argv):
        with open(path, encoding="utf-8") as f:
            text = f.read()
        for line, stmt in check_text(text):
            found += 1
            print("%s:%d: %s" % (os.path.relpath(path, ROOT), line, stmt[:200]))
    if found:
        print("!! selftest 里有 %d 处拿实际耗时做上限的断言,机器忙时会误红;改成拿结果判、等信号或计数(15 章决策 152)" % found,
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
