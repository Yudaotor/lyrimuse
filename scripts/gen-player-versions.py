#!/usr/bin/env python3
"""从 shared/player-versions.json 生成 LyrimuseCore 侧的「实测过哪个版本」表。

设置「播放器」页用它判断某个播放器装的大版本有没有超过我们实测过的最高大版本。
单一事实源是那份 JSON(播放器新版本监控任务也读它);这里把每行压成 App 要用的几个字段,
CI 跑 `--check` 对账,手改生成物或改了 JSON 没重新生成都会红。

验证(生成前跑,不过就退 1):
  - 每个 shared/players.json 的 bundleID 和 aliasBundleIDs 都要有一行(可为空,但要写 untestedReason)。
  - 每行的 player 必须是 players.json 里的某个 id。
  - 整份 JSON 里不许出现本机路径(/Users/、~/.config)或用户名,这是公开仓库。
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPEC = ROOT / "shared" / "player-versions.json"
PLAYERS = ROOT / "shared" / "players.json"
OUT = "lyrimuse/Sources/LyrimuseCore/Local/PlayerTestedVersions+Generated.swift"

BANNER = (
    "// 由 scripts/gen-player-versions.py 从 shared/player-versions.json 生成,请勿手改。\n"
    "// 登记新实测版本:改那份 JSON(或跑监控任务的 watch.py tested)→ 跑 `python3 scripts/gen-player-versions.py`。\n"
    "// CI 跑 `--check` 对账,手改这里或忘了重新生成都会红。\n"
)

PRIVATE_PATH = re.compile(r"/Users/|~/\.config|chenyuhao")


def version_key(v):
    return tuple(int(n) for n in re.findall(r"\d+", v))


def tested_highest(row):
    best = ""
    best_key = ()
    for t in row.get("tested", []) or []:
        if t.get("how") != "played":
            continue
        v = t.get("version", "")
        if not v:
            continue
        k = version_key(v)
        if not best or k > best_key:
            best, best_key = v, k
    return best


def load():
    spec = json.loads(SPEC.read_text(encoding="utf-8"))
    players = json.loads(PLAYERS.read_text(encoding="utf-8"))["players"]
    return spec, players


def validate(spec, players):
    errs = []
    blob = SPEC.read_text(encoding="utf-8")
    for m in PRIVATE_PATH.findall(blob):
        errs.append("shared/player-versions.json 里出现本机路径/用户名 %r,公开仓库不许" % m)
    player_ids = {p["id"] for p in players}
    want = set()
    for p in players:
        if p.get("bundleID"):
            want.add(p["bundleID"])
        for a in p.get("aliasBundleIDs", []) or []:
            want.add(a)
    have = {r["bundleID"] for r in spec["versions"]}
    for bid in sorted(want - have):
        errs.append("players.json 的 bundleID %r 在登记表里没有对应行" % bid)
    for bid in sorted(have - want):
        errs.append("登记表里的 bundleID %r 在 players.json 里不存在" % bid)
    for r in spec["versions"]:
        if r.get("player") not in player_ids:
            errs.append("登记行 %r 的 player %r 不是 players.json 里的 id" % (r["bundleID"], r.get("player")))
        if not tested_highest(r) and not r.get("untestedReason"):
            errs.append("登记行 %r 没有实测版本又没写 untestedReason" % r["bundleID"])
    return errs


def render(spec):
    rows = []
    for r in sorted(spec["versions"], key=lambda r: r["bundleID"]):
        highest = tested_highest(r)
        promptable = (
            r.get("scheme") == "semver"
            and r.get("compareWith") == "shortVersion"
            and bool(highest)
        )
        rows.append(
            "        .init(bundleID: %s, player: %s, name: %s, testedHighest: %s, majorParts: %d, promptable: %s),"
            % (
                json.dumps(r["bundleID"], ensure_ascii=False),
                json.dumps(r["player"], ensure_ascii=False),
                json.dumps(r.get("name", r["player"]), ensure_ascii=False),
                json.dumps(highest, ensure_ascii=False),
                int(r.get("majorParts", 1)),
                "true" if promptable else "false",
            )
        )
    body = "\n".join(rows)
    return (
        BANNER
        + "\nimport Foundation\n\n"
        + "/// 一个播放器(按 bundle id 各记各的)实测过的最高版本。\n"
        + "public struct PlayerTestedVersion: Sendable, Equatable {\n"
        + "    public let bundleID: String\n"
        + "    /// 这一行属于哪家播放器(`PlaybackPlayer` 的 rawValue)。多版本播放器每个 bundle id 一行,player 相同。\n"
        + "    public let player: String\n"
        + "    /// 浮层里显示的名字(reAMP、foobar2000 iPad 版 …)。\n"
        + "    public let name: String\n"
        + "    /// 实测过的最高版本号;空表示没有可比对的实测版本。\n"
        + "    public let testedHighest: String\n"
        + "    /// 比主版本号时取版本号的前几段数字。\n"
        + "    public let majorParts: Int\n"
        + "    /// 这一行参不参与「装的大版本超过实测」判断。scheme 非 semver、compareWith 非 shortVersion、\n"
        + "    /// 或没有实测版本的,一律 false。\n"
        + "    public let promptable: Bool\n"
        + "}\n\n"
        + "public enum PlayerTestedVersions {\n"
        + "    public static let all: [PlayerTestedVersion] = [\n"
        + body
        + "\n    ]\n\n"
        + "    public static let byBundleID: [String: PlayerTestedVersion] =\n"
        + "        Dictionary(uniqueKeysWithValues: all.map { ($0.bundleID, $0) })\n"
        + "}\n"
    )


def main():
    check = "--check" in sys.argv[1:]
    spec, players = load()
    errs = validate(spec, players)
    if errs:
        for e in errs:
            print("  ✗ %s" % e)
        return 1
    text = render(spec)
    path = ROOT / OUT
    current = path.read_text(encoding="utf-8") if path.exists() else None
    if current == text:
        print("  = %s" % OUT)
    elif check:
        print("  ✗ %s 与 shared/player-versions.json 对不上" % OUT)
        print("\n✗ 生成物过期或被手改。跑 `python3 scripts/gen-player-versions.py` 重新生成后再提交。")
        return 1
    else:
        path.write_text(text, encoding="utf-8")
        print("  → %s %s" % (OUT, "(新建)" if current is None else "(更新)"))
    print("\n✓ %d 行登记,生成物与 shared/player-versions.json 一致" % len(spec["versions"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
