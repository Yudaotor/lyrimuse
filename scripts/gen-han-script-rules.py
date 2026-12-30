#!/usr/bin/env python3
"""从系统 ICU 导出简繁转换规则,生成 lyrimuse/Sources/LyrimuseCore/Util/HanScriptRules.swift。

规则就是 `Hans-Hant` / `Hant-Hans` 两个转换器自己打印出来的那份(`utrans_toRules`)。App 不直接用 ICU:转换器一旦建过,
两张表在进程里一直占着约 4 MB;这里排成定长记录放进程序的只读段,查的时候直接二分(见 15 章决策 225)。

用法:python3 scripts/gen-han-script-rules.py [--check]
  --check 只比对现有文件跟本机系统的规则是否一致(系统版本不同时可能不一致,不代表文件有错)
"""
import ctypes
import re
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "lyrimuse/Sources/LyrimuseCore/Util/HanScriptRules.swift"


def rules(identifier):
    icu = ctypes.CDLL("/usr/lib/libicucore.dylib")
    icu.utrans_openU.restype = ctypes.c_void_p
    icu.utrans_openU.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_void_p, ctypes.c_int,
                                 ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
    icu.utrans_toRules.argtypes = [ctypes.c_void_p, ctypes.c_byte, ctypes.c_void_p, ctypes.c_int,
                                   ctypes.POINTER(ctypes.c_int)]
    error = ctypes.c_int(0)
    name = identifier.encode("utf-16-le")
    handle = icu.utrans_openU(name, len(name) // 2, 0, None, 0, None, ctypes.byref(error))
    if error.value > 0:
        sys.exit(f"打不开 {identifier}:{error.value}")
    buffer = ctypes.create_string_buffer(1 << 20)
    count = icu.utrans_toRules(handle, 0, buffer, 1 << 19, ctypes.byref(error))
    if error.value > 0:
        sys.exit(f"导不出 {identifier}:{error.value}")
    text = buffer.raw[: count * 2].decode("utf-16-le")
    return [r.strip() for r in text.split(";") if r.strip()]


def table(identifier):
    """定长记录:键、值都是三个字节一个字的归进「几个字」那组,含四字节字的单列。带前后文的另列。"""
    groups, wide, contexts = {}, [], []
    plain = re.compile(r"([^\s{}\[\]:'\\$|]+) > ([^\s{}\[\]:'\\$|]+)")
    context = re.compile(r"(?:\[([^\]]+)\])?\{([^\[\]{}]+)\}(?:\[([^\]]+)\]|(.))? > (.+)")
    for rule in rules(identifier):
        if m := plain.fullmatch(rule):
            key, value = m.groups()
            if len(key) != len(value):
                sys.exit(f"{identifier}:长短不一的规则 {rule}")
            if any(len(c.encode()) != 3 for c in key + value):
                if len(key) != 1:
                    sys.exit(f"{identifier}:四字节字出现在词里 {rule}")
                wide.append((key, value))
            else:
                groups.setdefault(len(key), []).append((key, value))
        elif m := context.fullmatch(rule):
            before, key, after, single, value = m.groups()
            contexts.append((key, before or "", after or single or "", value))
        else:
            sys.exit(f"{identifier}:不认识的规则 {rule}")
    lengths = sorted(groups)
    if lengths != list(range(1, lengths[-1] + 1)):
        sys.exit(f"{identifier}:词长不连续 {lengths}")
    joined = ["".join(k + v for k, v in sorted(groups[n], key=lambda kv: kv[0].encode())) for n in lengths]
    return joined, sorted(wide, key=lambda kv: kv[0].encode()), contexts


def swift(name, identifier):
    groups, wide, contexts = table(identifier)
    out = [f"    /// ICU `{identifier}`。", f"    static let {name} = HanScriptRuleSet("]
    out.append("        groups: [")
    out += [f'            "{g}",' for g in groups]
    out.append("        ],")
    out.append("        wide: [" + ", ".join(f'("{k}", "{v}")' for k, v in wide) + "],")
    if contexts:
        out.append("        contexts: [")
        out += [f'            .init(key: "{k}", before: "{b}", after: "{a}", value: "{v}"),' for k, b, a, v in contexts]
        out.append("        ])")
    else:
        out.append("        contexts: [])")
    return "\n".join(out)


def main():
    text = "\n".join([
        "// 由 scripts/gen-han-script-rules.py 从系统 ICU 的转换规则生成,别手改。",
        "",
        "/// `groups[n]` 是 n+1 个字的词:键、值挨着放,每个字三个字节,按键的字节序排好。",
        "enum HanScriptRules {",
        swift("simplifiedToTraditional", "Hans-Hant"),
        "",
        swift("traditionalToSimplified", "Hant-Hans"),
        "}",
        "",
    ])
    if "--check" in sys.argv:
        same = OUT.exists() and OUT.read_text(encoding="utf-8") == text
        print("一致" if same else "跟本机系统的规则不一致")
        sys.exit(0 if same else 1)
    OUT.write_text(text, encoding="utf-8")
    print(f"写好 {OUT}({len(text.encode())} 字节)")


main()
