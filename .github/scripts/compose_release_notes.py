#!/usr/bin/env python3
"""把 tag 正文补成显示用的发布说明:补丁版 vX.Y.Z 在下载表前面接上同一个主.次版本里更早各版
(vX.Y.Z-1 … vX.Y.0)的正文,新的在前;下载表及之后(「不确定该下哪个」、贡献者、提交数)只留这一版自己的。
vX.Y.0 和预发布版原样输出。

跟 App「本次更新」卡片(Core `ReleaseNotes.versionedSections`)同一条取节规则。Sparkle 说明(appcast 的
<description>)和 GitHub Release 正文用它的输出;tag 正文本身(要跟 CHANGELOG 那一节逐字相同)和 Discord 公告
只有这一版。见 15 章决策 146。

更早各版取 CHANGELOG.md 里那一节的表格之前的部分(节边界跟 changelog_section.sh 一样:`## vX.Y.Z` 到下一个
`## v<数字>`),每节以裸版本号一行开头;split_release_notes.py 把正文里第二个起的裸版本号行画成版本小标题。

用法: compose_release_notes.py <tag> <tag 正文文件> [CHANGELOG 路径]   结果打到 stdout
      compose_release_notes.py --self-test
"""
import pathlib
import re
import sys
import tempfile

RELEASE_TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")


def changelog_sections(changelog: str) -> dict:
    """CHANGELOG 里每一节:版本号("v1.15.0")→ 行列表,首行是裸版本号,尾部空行去掉。"""
    out: dict = {}
    cur = None
    for line in changelog.splitlines():
        if re.match(r"^## v[0-9]", line):
            cur = line[3:].strip()
            out[cur] = [cur]
            continue
        if cur is not None:
            out[cur].append(line)
    return {k: strip_trailing_blank(v) for k, v in out.items()}


def strip_trailing_blank(lines: list) -> list:
    lines = list(lines)
    while lines and not lines[-1].strip():
        lines.pop()
    return lines


def table_start(lines: list) -> int:
    return next((i for i, line in enumerate(lines) if line.strip().startswith("|")), len(lines))


def compose(tag: str, body: str, changelog: str) -> str:
    m = RELEASE_TAG_RE.match(tag)
    if not m or int(m.group(3)) == 0:
        return body
    sections = changelog_sections(changelog)
    earlier = []
    for patch in range(int(m.group(3)) - 1, -1, -1):
        lines = sections.get(f"v{m.group(1)}.{m.group(2)}.{patch}")
        if lines:
            earlier.append(strip_trailing_blank(lines[:table_start(lines)]))
    if not earlier:
        return body
    lines = body.splitlines()
    cut = table_start(lines)
    out = strip_trailing_blank(lines[:cut])
    for section in earlier:
        out += [""] + section
    if cut < len(lines):
        out += [""] + lines[cut:]
    return "\n".join(out)


def self_test() -> int:
    import importlib.util

    changelog = "\n".join([
        "# Changelog", "",
        "## v2.1.2", "", "Fixed / 修复", "- Fixed C", "  修复 C", "",
        "| Chip / 芯片 | dmg |", "|---|---|", "", "Contributors / 贡献者", "- Thanks to @c", "  感谢 @c", "",
        "## v2.1.1", "", "Fixed / 修复", "- Fixed B", "  修复 B", "",
        "| Chip / 芯片 | dmg |", "|---|---|", "", "Contributors / 贡献者", "- Thanks to @b", "  感谢 @b", "",
        "## v2.1.0", "", "New / 新功能", "- Added A", "  新增 A", "",
        "| Chip / 芯片 | dmg |", "|---|---|", "", "1 commits since v2.0.0.", "",
        "## v2.0.1", "", "Fixed / 修复", "- Fixed Z", "  修复 Z", "",
        "| Chip / 芯片 | dmg |", "",
    ])
    sections = changelog_sections(changelog)
    body = "\n".join(sections["v2.1.2"])
    failures = []

    def check(cond, msg):
        print(("ok - " if cond else "FAIL - ") + msg)
        if not cond:
            failures.append(msg)

    got = compose("v2.1.2", body, changelog).splitlines()
    check(got[:5] == ["v2.1.2", "", "Fixed / 修复", "- Fixed C", "  修复 C"], "补丁版: 这一版自己的正文在最前")
    check([line for line in got if re.fullmatch(r"v\d+\.\d+\.\d+", line)] == ["v2.1.2", "v2.1.1", "v2.1.0"],
          "补丁版: 接上同一个主.次版本更早的各版,新的在前,不带别的主.次版本")
    first_table = table_start(got)
    check(got.index("v2.1.0") < first_table and got.count("| Chip / 芯片 | dmg |") == 1,
          "更早各版只取表格之前,下载表只留这一版的一张")
    check("- Thanks to @c" in got and "- Thanks to @b" not in got, "贡献者只留这一版的,更早各版的不再点名")
    check(compose("v2.1.0", "\n".join(sections["v2.1.0"]), changelog) == "\n".join(sections["v2.1.0"]),
          "x.y.0: 原样输出")
    check(compose("v2.1.1-beta.1", body, changelog) == body, "预发布版: 原样输出")
    check(compose("v3.0.1", "v3.0.1\n\nFixed / 修复", changelog) == "v3.0.1\n\nFixed / 修复",
          "CHANGELOG 里没有同一大版本更早的节: 原样输出")
    no_table = compose("v2.1.1", "v2.1.1\n\nFixed / 修复\n- Fixed B\n  修复 B\n", changelog).splitlines()
    check(no_table[-1] == "  新增 A" and "v2.1.0" in no_table, "正文没有下载表: 更早各版接在最后")

    split_path = pathlib.Path(__file__).with_name("split_release_notes.py")
    spec = importlib.util.spec_from_file_location("split_release_notes", split_path)
    split = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(split)
    en, zh = split.split_notes("\n".join(got))
    en_html, zh_html = split.render_html(en, "en"), split.render_html(zh, "zh-Hans")
    check("<h2>v2.1.1</h2>" in en_html and "<h2>v2.1.0</h2>" in zh_html and "v2.1.2" not in en_html,
          "拆分渲染: 第一个版本号不画,之后的画成版本小标题")
    check(en_html.index("Fixed C") < en_html.index("Fixed B") < en_html.index("Added A") and "Thanks" not in en_html,
          "拆分渲染: 各版新的在前,表格之后的不进应用内说明")

    repo_changelog = pathlib.Path(__file__).resolve().parents[2] / "CHANGELOG.md"
    text = repo_changelog.read_text(encoding="utf-8")
    real = changelog_sections(text)
    patches = [v for v in real if RELEASE_TAG_RE.match(v) and not v.endswith(".0")]
    with tempfile.TemporaryDirectory() as tmp:
        for version in patches:
            composed = compose(version, "\n".join(real[version]), text)
            notes = pathlib.Path(tmp, f"{version}.md")
            notes.write_text(composed + "\n", encoding="utf-8")
            m = RELEASE_TAG_RE.match(version)
            base = f"v{m.group(1)}.{m.group(2)}.0"
            ok = base not in real or base in composed.splitlines()
            argv = sys.argv
            try:
                sys.argv = ["split_release_notes.py", str(notes), str(pathlib.Path(tmp, version))]
                ok = ok and split.main() == 0
            finally:
                sys.argv = argv
            check(ok, f"仓库 CHANGELOG: {version} 补成的说明带上 {base}、拆得成中英两份")
    if failures:
        print(f"{len(failures)} FAIL", file=sys.stderr)
        return 1
    return 0


def main() -> int:
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    if len(sys.argv) not in (3, 4):
        print(__doc__, file=sys.stderr)
        return 2
    tag, body_path = sys.argv[1], pathlib.Path(sys.argv[2])
    changelog_path = pathlib.Path(sys.argv[3]) if len(sys.argv) == 4 else \
        pathlib.Path(__file__).resolve().parents[2] / "CHANGELOG.md"
    body = body_path.read_text(encoding="utf-8").rstrip("\n")
    changelog = changelog_path.read_text(encoding="utf-8") if changelog_path.is_file() else ""
    print(compose(tag, body, changelog))
    return 0


if __name__ == "__main__":
    sys.exit(main())
