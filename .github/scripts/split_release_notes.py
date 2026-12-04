#!/usr/bin/env python3
"""把双语（英中对照）发布日志拆成单语言的、真正排版过的 HTML，喂给 Sparkle
（appcast 的 <description xml:lang> 内嵌，或 <sparkle:releaseNotesLink> 资产）。

输入格式就是本仓 CHANGELOG.md 各节 / tag 注释的既有约定：
  - 开头若干个空行分隔的段落：英文段和中文段各自成段；
  - 小节标题形如 "New / 新功能"（英文 / 中文，按**最后一个** " / " 切开——
    "Last.fm & scrobbling / Last.fm 与打卡" 这种左半边自带斜杠的也能对付）；
  - 每个 bullet 以 "- " 开头，先若干行英文、后若干行中文（中文行以两空格缩进续行）；
  - 下载表格 / 链接行本身就是双语混排或纯链接，两个语言版本都原样保留。

行归属靠 CJK 字符占比判断（>0.25 算中文行）。英文行里夹着的少量中文词
（"The One演唱会"、演唱会/现场/音乐会 这类例子）占比远低于阈值，不会误判——
这是对本仓行文习惯的经验阈值，不是通用断言；改了行文风格要回来核这个阈值。
bullet 里只判到第一行中文为止，从那行起余下的续行都归中文：中文折行后的末行可能只剩
英文专名加几个字，单看占比到不了阈值。所以同一条里中文行之后不能再写英文行（见 15 章决策 18）。

渲染：Sparkle 的说明 WebView 渲染 HTML 但**不渲染 markdown**，而 notes 源文件是 76 列硬换行的
markdown——直接塞 <pre> 会得到"句子中间断行 + 裸 **粗体** [链接]()"的观感。
所以这里把 markdown 转成真 HTML：标题/列表/加粗/链接/表格，段与 li 内的硬换行
按 CJK 规则合并（两侧任一是 CJK 就直接拼接，否则补空格——中文句子拼接时不能
凭空多出空格）。

用法：split_release_notes.py NOTES.md OUT_DIR
产出：OUT_DIR/notes.{en,zh-Hans}.html（自包含页面：内嵌 CDATA 或挂资产均可用）。
出错宁可整体失败也不出半截文件。.github/scripts/check_release_tag.sh 在 CI 构建前先跑
一遍本脚本，非零退出＝拒发这个 tag；appcast 那步的单份 description 兜底只剩安全阀。
"""
import html
import pathlib
import re
import sys


def cjk_ratio(line: str) -> float:
    chars = [c for c in line if not c.isspace()]
    if not chars:
        return 0.0
    cjk = sum(1 for c in chars if "\u4e00" <= c <= "\u9fff" or "\u3000" <= c <= "\u303f" or "\uff00" <= c <= "\uffef")
    return cjk / len(chars)


def is_zh(line: str) -> bool:
    return cjk_ratio(line) > 0.25


def one_sided_bullets(src: str) -> list:
    """交错式里判不出英文行或中文行的条目（只看 "- " 开头、两空格缩进续行的那一段）。

    中文行里拉丁专名多了（"新增内置播放器 Pear Desktop、Swinsian、…"）占比到不了阈值，
    整条会被当成英文、中文版里丢一条；这类条目一律拒收，改写中文行让汉字超过四分之一。见 15 章决策 107。
    """
    bad, cur = [], None

    def check(item):
        if is_zh(item[0]) or not any(is_zh(l) for l in item[1:]):
            bad.append(" ".join(l.strip() for l in item))

    for line in src.splitlines():
        if line.startswith("- "):
            if cur:
                check(cur)
            cur = [line]
        elif cur is not None and line.startswith("  ") and line.strip():
            cur.append(line)
        else:
            if cur:
                check(cur)
            cur = None
    if cur:
        check(cur)
    return bad


HEADER_RE = re.compile(r"^(#*\s*)?\S.* / .+$")


def split_header(line: str):
    """"New / 新功能" -> ("New", "新功能")；按最后一个 " / " 切。"""
    left, right = line.rsplit(" / ", 1)
    if not is_zh(right) or is_zh(left):
        return None
    left_txt = re.sub(r"^#+\s*", "", left)
    return left_txt, right


EN_MARKER = "<!-- lang:en -->"
ZH_MARKER = "<!-- lang:zh-Hans -->"

# 哨兵阈值（拆出来的纯文本字符数）。分语言：v1.1.0–v1.5.0 五份正文拆出来中英字数比稳定在 0.38，
# 中文侧也卡 200 等于要求英文 ≥520，一份四条 bullet 的标记式日志（英 416 / 中 175）会被误拒。
# 一两行的 hotfix 日志（v1.0.0 那种 39 字节）仍过不了，这是有意的——发版日志本来就要求手写双语改动清单。
MIN_EN_CHARS = 200
MIN_ZH_CHARS = 80


def is_shared_line(stripped: str) -> bool:
    """两种语言都原样带上的行:下载表、Full Changelog、裸链接。"""
    return stripped.startswith("|") or stripped.startswith("**Full Changelog**") or stripped.startswith("http")


def own_text(lines: list[str]) -> str:
    """一边自己的正文(去掉 is_shared_line 那几类)。哨兵按它量:下载表一节就有几百字,算进去的话只写了一种语言的日志也够长。"""
    return "\n".join(line for line in lines if line.strip() and not is_shared_line(line.strip()))


def split_notes_by_marker(text: str):
    """AGENTS.md「发布」一节约定的显式标记格式：标题行 + <!-- lang:en --> 英文整块 +
    <!-- lang:zh-Hans --> 中文整块。有标记时优先走这里——作者拆的永远比启发式准。
    返回 (en_lines, zh_lines)，没有标记返回 None。"""
    if EN_MARKER not in text or ZH_MARKER not in text:
        return None
    header, rest = text.split(EN_MARKER, 1)
    en_body, zh_body = rest.split(ZH_MARKER, 1)
    header_lines = [ln.rstrip() for ln in header.splitlines() if ln.strip()]
    en = header_lines + [""] + en_body.strip("\n").splitlines()
    zh = header_lines + [""] + zh_body.strip("\n").splitlines()
    return en, zh


def split_notes(text: str):
    """拆成两份"行列表"。小节标题带上 "### " 前缀作标记，供渲染层识别。"""
    en_lines: list[str] = []
    zh_lines: list[str] = []
    bullet_zh_pending: list[str] = []

    def flush_bullet_zh():
        nonlocal bullet_zh_pending
        for i, ln in enumerate(bullet_zh_pending):
            zh_lines.append(("- " if i == 0 else "  ") + ln.strip())
        bullet_zh_pending = []

    in_bullet = False
    for raw in text.splitlines():
        line = raw.rstrip("\n")
        stripped = line.strip()

        if not stripped:
            flush_bullet_zh()
            in_bullet = False
            en_lines.append("")
            zh_lines.append("")
            continue

        if is_shared_line(stripped):
            flush_bullet_zh()
            in_bullet = False
            en_lines.append(line)
            zh_lines.append(line)
            continue

        if not line.startswith(" ") and not line.startswith("- ") and " / " in line and HEADER_RE.match(line):
            parts = split_header(line)
            if parts:
                flush_bullet_zh()
                in_bullet = False
                en_lines.append("### " + parts[0])
                zh_lines.append("### " + parts[1])
                continue

        if line.startswith("- "):
            flush_bullet_zh()
            in_bullet = True
            if is_zh(line):
                bullet_zh_pending.append(line[2:])
            else:
                en_lines.append(line)
            continue

        if in_bullet:
            # 这一条已经出现过中文行，余下的续行不再按占比判（见文件头）。
            if bullet_zh_pending or is_zh(line):
                bullet_zh_pending.append(line)
            else:
                en_lines.append(line)
            continue

        if is_zh(line):
            zh_lines.append(line)
        elif re.match(r"^v\d+\.\d+\.\d+$", stripped):
            en_lines.append(line)
            zh_lines.append(line)
        else:
            en_lines.append(line)

    flush_bullet_zh()
    return en_lines, zh_lines


def _is_ideograph(c: str) -> bool:
    return "\u4e00" <= c <= "\u9fff"


def _is_cjk(c: str) -> bool:
    return _is_ideograph(c) or "\u3000" <= c <= "\u303f" or "\uff00" <= c <= "\uffef"


def _is_ascii_alnum(c: str) -> bool:
    return c.isascii() and c.isalnum()


def _needs_space(a: str, b: str) -> bool:
    """接缝两侧的字符之间要不要补空格。跟 App 里 ReleaseNotes.join(Swift)同一条规则。"""
    if _is_cjk(a) and _is_cjk(b):
        return False
    if not _is_cjk(a) and not _is_cjk(b):
        return True
    return (_is_ideograph(a) and _is_ascii_alnum(b)) or (_is_ascii_alnum(a) and _is_ideograph(b))


def join_wrapped(parts: list[str]) -> str:
    """合并硬换行：两侧都不是 CJK 补空格；都是 CJK 直接拼；一侧是 CJK 时，汉字挨着英文字母或数字补空格
    （「下发」+「DNS」→「下发 DNS」），挨着标点直接拼。"""
    out = ""
    for p in parts:
        p = p.strip()
        if not p:
            continue
        if not out:
            out = p
            continue
        if _needs_space(out[-1], p[0]):
            out += " " + p
        else:
            out += p
    return out


def inline_md(text: str) -> str:
    """转义后处理行内 markdown：**粗体**、[文字](链接)。"""
    s = html.escape(text, quote=False)
    s = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", s)
    s = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r'<a href="\2">\1</a>', s)
    return s


def render_html(lines: list[str], lang: str) -> str:
    body: list[str] = []
    para: list[str] = []
    li: list[str] = []
    in_list = False
    table: list[str] = []

    def flush_para():
        nonlocal para
        if para:
            body.append("<p>" + inline_md(join_wrapped(para)) + "</p>")
            para = []

    def flush_li():
        nonlocal li
        if li:
            # 条目是 <p class="item">,**不是 <li>**。「软件更新」页不走 WebView,它用
            # NSAttributedString(html:) 解析(SoftwareUpdatePage.render),那个解析器把 <ul><li>
            # 转成 NSTextList —— 自带 • 标记和一大段固定缩进,而且不认 list-style 之类的 CSS,
            # 改样式表是拦不住它的。换成段落,标记和缩进就从根上不存在。
            # 段落开头带一个「• 」字符:「软件更新」页最后交给 SwiftUI Text 显示,段落样式(缩进、段距)
            # 全被丢掉,一条换行后的续行跟下一条一样顶在左边;续行开头没有圆点,才分得出哪里是新的一条。
            body.append('<p class="item">• ' + inline_md(join_wrapped(li)) + "</p>")
            li = []

    def close_list():
        nonlocal in_list
        flush_li()
        if in_list:
            in_list = False

    def flush_table():
        nonlocal table
        if not table:
            return
        rows = []
        for r in table:
            cells = [c.strip() for c in r.strip().strip("|").split("|")]
            if all(re.fullmatch(r":?-{3,}:?", c) for c in cells):
                continue  # |---|---| 分隔行
            rows.append("<tr>" + "".join("<td>" + inline_md(c) + "</td>" for c in cells) + "</tr>")
        body.append("<table>" + "".join(rows) + "</table>")
        table = []

    first = True
    for line in lines:
        stripped = line.strip()
        if not stripped:
            flush_para()
            close_list()
            flush_table()
            continue
        if stripped.startswith("|"):
            # 表格是「正文」与「网页页脚」的分界,到这里就收尾,后面的整段都不渲染。
            # 每节末尾那张按芯片分的下载表、「不确定该下哪个」、提交数、Full Changelog
            # 链接都是给 GitHub Release 页看的:应用内的更新说明里点一下就装了,不需要
            # 自己挑包下载。而且 NSAttributedString 不渲染 HTML 表格,它会把表格摊成
            # 「Chip / 芯片」「dmg」「zip」这样一行一格的散行,比没有还糟。
            # CHANGELOG 和 tag 正文里外部贡献者致谢那一节(「Contributors / 贡献者」)写在下载表之后;
            # 显示用的说明由 compose_release_notes.py 把它挪到那一版那段的末尾,所以应用内说明里有。
            flush_para()
            close_list()
            break
        flush_table()
        if re.fullmatch(r"v\d+\.\d+\.\d+", stripped):
            # 正文首行的版本号不输出:「软件更新」页卡片标题已经写着「Lyrimuse X.Y.Z」。之后的版本号行是
            # compose_release_notes.py 接上的同一大版本更早各版,画成版本小标题。
            if not first:
                flush_para()
                close_list()
                body.append("<h2>" + html.escape(stripped) + "</h2>")
            first = False
            continue
        first = False
        if stripped.startswith("### "):
            flush_para()
            close_list()
            body.append("<h3>" + inline_md(stripped[4:]) + "</h3>")
            continue
        if line.startswith("- "):
            flush_para()
            flush_li()
            if not in_list:
                in_list = True
            li.append(line[2:])
            continue
        if in_list and line.startswith("  "):
            li.append(line)
            continue
        close_list()
        para.append(line)
    flush_para()
    close_list()
    flush_table()

    return (
        f'<!DOCTYPE html>\n<html lang="{lang}"><head><meta charset="utf-8"><style>\n'
        "body{font:13px -apple-system,'PingFang SC',sans-serif;line-height:1.55;margin:14px;color:#333}\n"
        "@media(prefers-color-scheme:dark){body{color:#ddd;background:#1e1e1e}a{color:#6cf}}\n"
        "h2{font-size:15px;margin:24px 0 2px}\n"
        "h3{font-size:14px;margin:16px 0 6px}\n"
        # 不要列表自带的项目符号和缩进(条目前的「• 」是正文里的字符):条目跟它上面的小节标题左边缘对齐。带 disc 的默认样式
        # 在 Sparkle 那扇窄弹窗里会把每条推进去一截,点和文字之间还空着一大段,而换行后的续行
        # 又顶回左边,一条条读起来是散的。
        "p.item{margin:3px 0}\n"
        "table{border-collapse:collapse;margin:8px 0}td{border:1px solid #8884;padding:4px 8px}\n"
        "</style></head><body>\n" + "\n".join(body) + "\n</body></html>\n"
    )


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    src = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
    out_dir = pathlib.Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    by_marker = split_notes_by_marker(src)
    if not by_marker:
        one_sided = one_sided_bullets(src)
        if one_sided:
            for item in one_sided:
                print(f"!! 这一条拆不出英文行 + 中文行（中文行的汉字要超过四分之一）：{item[:160]}", file=sys.stderr)
            return 1
    en_lines, zh_lines = by_marker if by_marker else split_notes(src)
    en_plain = own_text(en_lines)
    zh_plain = own_text(zh_lines)
    # 哨兵：两边都必须有实质内容——一边太短就说明输入不是双语对照格式（或者拆分
    # 逻辑坏了），此时拒绝输出。构建前的 check_release_tag.sh 据此拒发；appcast 那步据此退回单份。
    if len(en_plain) < MIN_EN_CHARS or len(zh_plain) < MIN_ZH_CHARS:
        print(f"!! 拆分结果太短 en={len(en_plain)} zh={len(zh_plain)}（要求 en≥{MIN_EN_CHARS}、zh≥{MIN_ZH_CHARS}），拒绝输出",
              file=sys.stderr)
        return 1
    (out_dir / "notes.en.html").write_text(render_html(en_lines, "en"), encoding="utf-8")
    (out_dir / "notes.zh-Hans.html").write_text(render_html(zh_lines, "zh-Hans"), encoding="utf-8")
    print(f"en {len(en_plain)} chars, zh {len(zh_plain)} chars -> {out_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
