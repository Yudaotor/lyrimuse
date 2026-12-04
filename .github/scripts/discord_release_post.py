#!/usr/bin/env python3
"""把一次发版的英文说明贴到 Discord 服务器的 #announcements（频道 Webhook）。

用法:  discord_release_post.py NOTES.md TAG RELEASE_URL [--dry-run]

Webhook 地址从环境变量 DISCORD_RELEASE_WEBHOOK 读；没设就只打印一行说明、退出 0。
--dry-run 只把要发的 JSON（每条消息一个，按发送次序排成数组）打到标准输出，不联网，本地核对排版用。

NOTES.md 是 compose_release_notes.py 补成的显示用说明：补丁版接上了同一个主.次版本更早各版，每版一段、以裸版本号
一行开头。按版本号行切开，每版发一条消息、新的在前依次发，embed 标题是那一版、链接指那一版的 Release 页。
说明正文沿用 split_release_notes.py 的拆法取英文那份，转成 Discord 的 markdown：
小节标题加粗，bullet 的硬换行按同样规则合并，遇到下载表格就停（表格之后是给 Release 页看的）。
每条 embed 的 description 上限 4096 字符，超了按整条截断，末尾补一行指向那一版的 Release 页。见 15 章决策 146。

Release 是 release.yml 用 GITHUB_TOKEN 发布的，这种发布不会触发别的工作流的 release 事件，
所以这一步只能写在 release.yml 里发布之后，不能拆成单独的 on: release 工作流。
"""
import json
import os
import pathlib
import re
import sys
import time
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from split_release_notes import join_wrapped, split_notes, split_notes_by_marker  # noqa: E402

DESCRIPTION_LIMIT = 4096
EMBED_COLOR = 0xFF2D55
VERSION_LINE_RE = re.compile(r"v\d+\.\d+\.\d+(-\S+)?")


def english_markdown(lines: list[str]) -> list[str]:
    """英文行列表 -> Discord markdown 的块列表（每块是一个标题或一条 bullet）。"""
    blocks: list[str] = []
    item: list[str] = []

    def flush_item():
        nonlocal item
        if item:
            blocks.append("- " + join_wrapped(item))
            item = []

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("|"):
            break
        if not stripped:
            flush_item()
            continue
        if stripped.startswith("### "):
            flush_item()
            blocks.append("**" + stripped[4:] + "**")
            continue
        if line.startswith("- "):
            flush_item()
            item.append(line[2:])
            continue
        if item and line.startswith("  "):
            item.append(line)
            continue
        flush_item()
        # 正文首行的版本号不输出：embed 标题已经写着。
        if blocks or not re.fullmatch(r"v\d+\.\d+\.\d+(-\S+)?", stripped):
            blocks.append(join_wrapped([line]))
    flush_item()
    return blocks


def join_blocks(blocks: list[str]) -> str:
    out = ""
    for b in blocks:
        sep = "\n\n" if b.startswith("**") else "\n"
        out = (out + sep + b) if out else b
    return out


def build_description(blocks: list[str], release_url: str) -> str:
    more = f"\n\n[Full release notes and downloads]({release_url})"
    kept: list[str] = []
    for b in blocks:
        if len(join_blocks(kept + [b])) + len("\n…") + len(more) > DESCRIPTION_LIMIT:
            # 截断处不留底下一条都没有的小节标题。
            while kept and kept[-1].startswith("**"):
                kept.pop()
            return join_blocks(kept) + "\n…" + more
        kept.append(b)
    return join_blocks(kept) + more


def version_segments(lines: list[str], tag: str) -> list[tuple[str, list[str]]]:
    """英文行按裸版本号行切成 [(版本号, 那一版的行)]，次序照原文；第一个版本号行之前的正文算 tag 的。遇到下载表停。"""
    segments: list[tuple[str, list[str]]] = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("|"):
            break
        if VERSION_LINE_RE.fullmatch(stripped):
            segments.append((stripped, []))
            continue
        if not segments:
            if not stripped:
                continue
            segments.append((tag, []))
        segments[-1][1].append(line)
    return [(version, body) for version, body in segments if any(line.strip() for line in body)]


def build_payloads(src: str, tag: str, release_url: str) -> list[dict]:
    """每版一条消息的 payload，新的在前。release_url 以 tag 结尾时，更早各版的链接把它换成那一版。"""
    by_marker = split_notes_by_marker(src)
    en_lines, _ = by_marker if by_marker else split_notes(src)
    payloads = []
    for version, lines in version_segments(en_lines, tag):
        url = release_url[:-len(tag)] + version if release_url.endswith(tag) else release_url
        payloads.append({
            "username": "Lyrimuse",
            "embeds": [{
                "title": f"Lyrimuse {version}",
                "url": url,
                "description": build_description(english_markdown(lines), url),
                "color": EMBED_COLOR,
            }],
            "allowed_mentions": {"parse": []},
        })
    return payloads


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--dry-run"]
    dry_run = "--dry-run" in sys.argv[1:]
    if len(args) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    notes_path, tag, release_url = args
    src = pathlib.Path(notes_path).read_text(encoding="utf-8")
    payloads = build_payloads(src, tag, release_url)
    if dry_run:
        print(json.dumps(payloads, ensure_ascii=False, indent=2))
        return 0
    webhook = os.environ.get("DISCORD_RELEASE_WEBHOOK", "").strip()
    if not webhook:
        print("DISCORD_RELEASE_WEBHOOK is not set, skipping the Discord announcement")
        return 0
    for i, payload in enumerate(payloads):
        if i:
            # 同一个 Webhook 连发有速率限制；隔一秒，前一条落地了再发下一条，频道里的次序跟数组一致。
            time.sleep(1)
        req = urllib.request.Request(
            webhook,
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json", "User-Agent": "lyrimuse-release (github actions)"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=30) as resp:
            print(f"Discord announcement {payload['embeds'][0]['title']} posted: HTTP {resp.status}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
