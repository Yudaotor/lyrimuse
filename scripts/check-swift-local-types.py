#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""拦函数体里声明的局部类型:函数、初始化器、访问器、闭包的函数体里出现 struct / class / enum / protocol / actor /
typealias 声明。

增量构建里每个模块的 emit-module 任务带 -experimental-skip-non-inlinable-function-bodies-without-types:函数体能跳过,
但函数体里(连同里面的闭包、嵌套函数)只要出现这几个声明关键字就不跳、要整个类型检查一遍,模块里任何一个文件重编
都要等它。局部类型挪到函数外(文件作用域,或方法所在的类型里,都加 `private`;重名的换个名字),局部 typealias
改成直接写类型名,或挪到函数外。
见 15 章决策 149。

用法:
  python3 scripts/check-swift-local-types.py [文件或目录…]   # 不带参数扫 selftest 和 LyrimuseCore
  python3 scripts/check-swift-local-types.py --list [文件或目录…]   # 列出全部命中(含所在函数),不判成败
有命中打印 文件:行号 并以 1 退出。确实挪不出去的(引用了外层函数的泛型参数、局部变量)在下面 ALLOW 里登记
「文件相对路径:函数名:声明名」,并写明原因。
"""
import os
import re
import sys

DEFAULT_ROOTS = ["lyrimuse/Sources/lyrimuse-selftest", "lyrimuse/Sources/LyrimuseCore"]

# 「文件相对路径:外层函数:声明名」→ 挪不出去的原因。
ALLOW = {}

TYPE_KEYWORDS = {"struct", "class", "enum", "protocol", "extension", "actor"}
DECL_KEYWORDS = TYPE_KEYWORDS | {"func", "init", "deinit", "subscript", "var", "let", "typealias", "case",
                                 "import", "operator", "precedencegroup", "associatedtype", "macro"}
LOCAL_DECL = {"struct", "class", "enum", "protocol", "typealias"}
MODIFIERS = {"private", "fileprivate", "internal", "public", "package", "final", "static", "nonisolated",
             "indirect", "open"}
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


class LexError(Exception):
    pass


def tokens(src):
    """(种类, 文本, 行号)。种类:id、punct、nl、str。注释丢掉;字符串、正则字面量(含插值)整段算一个 str。"""
    i, n, line = 0, len(src), 1
    out = []

    def skip_string(i, line):
        """i 指向字符串开头(可能带 #)。返回字符串结束后的位置和行号。"""
        j = i
        while j < n and src[j] == "#":
            j += 1
        hashes = j - i
        if src.startswith('"""', j):
            close, j, multi = '"""' + "#" * hashes, j + 3, True
        else:
            close, j, multi = '"' + "#" * hashes, j + 1, False
        esc = "\\" + "#" * hashes
        while j < n:
            if src.startswith(esc, j):
                k = j + len(esc)
                if k < n and src[k] == "(":
                    j, line = skip_interp(k + 1, line)
                    continue
                if k < n and src[k] == "\n":
                    line += 1
                j = k + 1
                continue
            if src.startswith(close, j):
                return j + len(close), line
            if src[j] == "\n":
                if not multi:
                    raise LexError(f"第 {line} 行字符串没闭合")
                line += 1
            j += 1
        raise LexError("字符串没闭合")

    def skip_interp(j, line):
        depth = 1
        while j < n:
            c = src[j]
            if c == '"' or (c == "#" and _string_start(src, j)):
                j, line = skip_string(j, line)
                continue
            if c == "\n":
                line += 1
            elif c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return j + 1, line
            j += 1
        raise LexError("字符串插值没闭合")

    while i < n:
        c = src[i]
        if c == "\n":
            out.append(("nl", "\n", line))
            line += 1
            i += 1
        elif c in " \t\r":
            i += 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if src.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif src.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    if src[i] == "\n":
                        line += 1
                    i += 1
        elif c == '"' or (c == "#" and _string_start(src, i)):
            start = line
            i, line = skip_string(i, line)
            out.append(("str", "", start))
        elif c == "#" and _regex_start(src, i):
            j = i
            while src[j] == "#":
                j += 1
            close = "/" + "#" * (j - i)
            k = src.find(close, j + 1)
            if k < 0:
                raise LexError(f"第 {line} 行正则字面量没闭合")
            line += src.count("\n", i, k)
            out.append(("str", "", line))
            i = k + len(close)
        elif c == "`":
            j = src.find("`", i + 1)
            out.append(("id", "`" + src[i + 1:j] + "`", line))
            i = j + 1
        else:
            m = IDENT.match(src, i)
            if m:
                out.append(("id", m.group(0), line))
                i = m.end()
            else:
                out.append(("punct", c, line))
                i += 1
    return out


def _string_start(src, i):
    j = i
    while j < len(src) and src[j] == "#":
        j += 1
    return j > i and j < len(src) and src[j] == '"'


def _regex_start(src, i):
    j = i
    while j < len(src) and src[j] == "#":
        j += 1
    return j > i and j < len(src) and src[j] == "/"


def scan(path):
    """[(行号, 关键字, 声明名, 外层函数, 外层函数行号)]。"""
    src = open(path, encoding="utf-8").read()
    toks = tokens(src)
    # 每层花括号:("type" | "body", 外层函数名, 行号, 关上时清不清这一层的声明)。decl_kind[层] = 这一层当前声明的
    # 关键字;paren[层] = 声明层的圆括号深度,括号里的花括号是默认参数之类的闭包,关上时声明还没完。
    stack = []
    decl_kind = [None]
    decl_name = [None]
    paren = [0]
    hits = []
    sig = toks
    for idx, (kind, text, line) in enumerate(sig):
        in_body = any(s[0] == "body" for s in stack)
        prev = _prev_sig(sig, idx)
        if kind == "punct" and text == "{":
            if in_body:
                outer = next(s for s in stack if s[0] == "body")
                stack.append(("body", outer[1], outer[2], True))
            elif decl_kind[-1] in TYPE_KEYWORDS and not paren[-1]:
                stack.append(("type", None, line, True))
            else:
                label = decl_name[-1] or "(顶层语句)"
                stack.append(("body", label, line, not paren[-1]))
            decl_kind.append(None)
            decl_name.append(None)
            paren.append(0)
            continue
        if kind == "punct" and text == "}":
            if not stack:
                raise LexError(f"第 {line} 行多出一个 }}")
            closed = stack.pop()
            decl_kind.pop()
            decl_name.pop()
            paren.pop()
            if closed[3]:
                decl_kind[-1] = None
                decl_name[-1] = None
            continue
        if kind == "punct" and text in "()" and not in_body:
            paren[-1] += 1 if text == "(" else -1
            continue
        if kind == "punct" and text == ";" and not in_body:
            decl_kind[-1] = None
            decl_name[-1] = None
            continue
        if kind != "id" or (prev and prev[1] == "."):
            continue
        if not in_body:
            if text in DECL_KEYWORDS:
                decl_kind[-1] = text
                nxt = _next_sig(sig, idx)
                if text in ("init", "deinit", "subscript"):
                    decl_name[-1] = text
                elif nxt and nxt[0] == "id":
                    decl_name[-1] = nxt[1]
            continue
        if text in LOCAL_DECL or (text == "actor" and _looks_like_decl(sig, idx)):
            nxt = _next_sig(sig, idx)
            name = nxt[1] if nxt and nxt[0] == "id" else "?"
            outer = next(s for s in stack if s[0] == "body")
            hits.append((line, text, name, outer[1], outer[2]))
    if stack:
        raise LexError(f"花括号没配平(还剩 {len(stack)} 层)")
    return hits


def _prev_sig(sig, idx):
    j = idx - 1
    while j >= 0 and sig[j][0] == "nl":
        j -= 1
    return sig[j] if j >= 0 else None


def _next_sig(sig, idx):
    j = idx + 1
    while j < len(sig) and sig[j][0] == "nl":
        j += 1
    return sig[j] if j < len(sig) else None


def _looks_like_decl(sig, idx):
    """`actor` 是上下文关键字:前面是行首 / 修饰符、后面紧跟一个名字时才算声明。"""
    nxt = _next_sig(sig, idx)
    if not nxt or nxt[0] != "id":
        return False
    p = sig[idx - 1] if idx else None
    return p is None or p[0] == "nl" or p[1] in ("{", ";", "}") or p[1] in MODIFIERS


def swift_files(args):
    for a in args:
        if os.path.isdir(a):
            for root, _, files in os.walk(a):
                for f in sorted(files):
                    if f.endswith(".swift"):
                        yield os.path.join(root, f)
        elif a.endswith(".swift"):
            yield a


def main(argv):
    listing = "--list" in argv
    args = [a for a in argv if a != "--list"] or DEFAULT_ROOTS
    bad = 0
    for f in sorted(set(swift_files(args))):
        try:
            hits = scan(f)
        except LexError as e:
            print(f"{f}: 读不懂这个文件({e}),守卫没法判;修好扫描器再提交")
            bad += 1
            continue
        rel = os.path.relpath(f)
        for line, kw, name, outer, outer_line in hits:
            if listing:
                print(f"{rel}:{line}\t{kw}\t{name}\t{outer}:{outer_line}")
                continue
            if f"{rel}:{outer}:{name}" in ALLOW:
                continue
            print(f"{rel}:{line}: 函数 {outer} 的函数体里声明了 {kw} {name},emit-module 会因此整段类型检查这个函数;"
                  f"挪到函数外(文件作用域或所在类型里,private),typealias 也可以直接写类型名(见 15 章决策 149)")
            bad += 1
    if listing:
        return 0
    if bad:
        return 1
    print("函数体里的局部类型检查:通过")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
