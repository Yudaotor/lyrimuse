#!/usr/bin/env python3
"""把 tag 正文补成显示用的发布说明:每版一段,段末是那一版的贡献者;补丁版 vX.Y.Z 在这一版那段后面接上同一个
主.次版本里更早各版(vX.Y.Z-1 … vX.Y.0)的段,新的在前;最后是这一版自己的下载表、「不确定该下哪个」和提交数。
预发布版原样输出。

跟 App「本次更新」卡片(Core `ReleaseNotes.versionedSections` / `notes`)同一条取节规则、同一种分段。Sparkle 说明
(appcast 的 <description>)、GitHub Release 正文和 Discord 公告(每段一条)用它的输出;tag 正文本身要跟 CHANGELOG
那一节逐字相同,不经这里。见 15 章决策 146。

一段 = CHANGELOG.md 里那一节表格之前的部分,加上表格之后的「Contributors / 贡献者」一节(标题行到下一个空行;节边界
跟 changelog_section.sh 一样:`## vX.Y.Z` 到下一个 `## v<数字>`),以裸版本号一行开头。贡献者挪到表格前面,
split_release_notes.py 拆出的应用内说明里才有;第二个起的裸版本号行它画成版本小标题。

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


CONTRIBUTORS_HEADER = "Contributors / 贡献者"


def contributors_span(lines: list):
    """贡献者一节在 lines 里的 [起, 止):标题行到下一个空行;没有为 None。"""
    start = next((i for i, line in enumerate(lines) if line.strip() == CONTRIBUTORS_HEADER), None)
    if start is None:
        return None
    end = start + 1
    while end < len(lines) and lines[end].strip():
        end += 1
    return start, end


def segment(lines: list) -> list:
    """一版的段:表格之前的部分,接上表格之后的贡献者一节。"""
    cut = table_start(lines)
    out = strip_trailing_blank(lines[:cut])
    span = contributors_span(lines[cut:])
    if span:
        out += [""] + lines[cut + span[0]:cut + span[1]]
    return out


def compose(tag: str, body: str, changelog: str) -> str:
    m = RELEASE_TAG_RE.match(tag)
    if not m:
        return body
    lines = body.splitlines()
    out = segment(lines)
    sections = changelog_sections(changelog)
    for patch in range(int(m.group(3)) - 1, -1, -1):
        earlier = sections.get(f"v{m.group(1)}.{m.group(2)}.{patch}")
        if earlier:
            out += [""] + segment(earlier)
    footer = lines[table_start(lines):]
    span = contributors_span(footer)
    if span:
        end = span[1]
        while end < len(footer) and not footer[end].strip():
            end += 1
        footer = strip_trailing_blank(footer[:span[0]] + footer[end:])
    if footer:
        out += [""] + footer
    return "\n".join(out)


def self_test() -> int:
    import importlib.util

    changelog = "\n".join([
        "# Changelog", "",
        "## v2.1.2", "", "Fixed / 修复", "- Fixed C", "  修复 C", "",
        "| Chip / 芯片 | dmg |", "|---|---|", "", "Contributors / 贡献者", "- Thanks to @c", "  感谢 @c", "",
        "3 commits since v2.1.1.", "",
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
    check(got.index("- Thanks to @c") < got.index("v2.1.1") < got.index("- Thanks to @b") < got.index("v2.1.0")
          and got.count(CONTRIBUTORS_HEADER) == 2, "贡献者: 每版的贡献者挪到那一版那段的末尾,更早各版的也列上")
    check(got.index("- Thanks to @b") < first_table and got[-1] == "3 commits since v2.1.1."
          and sum("commits since" in line for line in got) == 1,
          "下载表之后只留这一版的「不确定」与提交数,贡献者不再重复")
    check(compose("v2.1.0", "\n".join(sections["v2.1.0"]), changelog) == "\n".join(sections["v2.1.0"]),
          "x.y.0 没有贡献者: 原样输出")
    minor = "\n".join(["v2.2.0", "", "New / 新功能", "- Added D", "  新增 D", "", "| Chip / 芯片 | dmg |", "|---|---|", "",
                       CONTRIBUTORS_HEADER, "- Thanks to @d", "  感谢 @d", "", "5 commits since v2.1.2."])
    check(compose("v2.2.0", minor, changelog) == "\n".join(
        ["v2.2.0", "", "New / 新功能", "- Added D", "  新增 D", "", CONTRIBUTORS_HEADER, "- Thanks to @d", "  感谢 @d", "",
         "| Chip / 芯片 | dmg |", "|---|---|", "", "5 commits since v2.1.2."]),
          "x.y.0 有贡献者: 贡献者挪到下载表前面,其余原样")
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
    check(en_html.index("Fixed C") < en_html.index("Thanks to @c") < en_html.index("<h2>v2.1.1</h2>")
          < en_html.index("Fixed B") < en_html.index("Thanks to @b") < en_html.index("Added A")
          and "感谢 @b" in zh_html and "commits since" not in en_html,
          "拆分渲染: 各版新的在前、每版的贡献者在那一版末尾,表格之后的不进应用内说明")

    discord_path = pathlib.Path(__file__).with_name("discord_release_post.py")
    spec = importlib.util.spec_from_file_location("discord_release_post", discord_path)
    discord = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(discord)
    posts = discord.build_payloads("\n".join(got), "v2.1.2", "https://example.com/releases/tag/v2.1.2")
    embeds = [p["embeds"][0] for p in posts]
    check([e["title"] for e in embeds] == ["Lyrimuse v2.1.2", "Lyrimuse v2.1.1", "Lyrimuse v2.1.0"]
          and [e["url"] for e in embeds] == [f"https://example.com/releases/tag/v2.1.{z}" for z in (2, 1, 0)],
          "Discord: 每版一条、新的在前,链接各指那一版的 Release 页")
    check("Fixed C" in embeds[0]["description"] and "@c" in embeds[0]["description"] and "Fixed B" not in embeds[0]["description"]
          and "@b" in embeds[1]["description"] and "Added A" in embeds[2]["description"]
          and not any("Chip" in e["description"] or "修复" in e["description"] for e in embeds),
          "Discord: 每条只有那一版的英文正文和贡献者,不带下载表和中文")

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
            same_minor = [v for v in real if RELEASE_TAG_RE.match(v) and v.startswith(base[:-1])
                          and int(RELEASE_TAG_RE.match(v).group(3)) <= int(m.group(3))]
            posts = discord.build_payloads(composed, version, f"https://example.com/releases/tag/{version}")
            check(len(posts) == len(same_minor)
                  and all(len(p["embeds"][0]["description"]) <= discord.DESCRIPTION_LIMIT for p in posts),
                  f"仓库 CHANGELOG: {version} 的 Discord 公告每版一条、每条不超过 {discord.DESCRIPTION_LIMIT} 字")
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
