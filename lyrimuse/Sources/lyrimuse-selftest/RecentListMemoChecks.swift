import LyrimuseCore
import Foundation

// 最近记录「第几次听」和连播分组记住结果(RecentListMemo)、歌手折叠的记忆表(PlayCountFold.artistFold / artistKey)。
// 由 runLastfmTests 调用。

/// 改动之前 `RecentPlayOrdinal.ordinals` 的原样逐行算法,拿来跟记住的那份逐条比。
private func referenceOrdinals(rows: [(artist: String, title: String)], totals: [String: Int],
                               playCountKey: (String, String) -> String,
                               preceding: [(artist: String, title: String)]?) -> [Int?] {
    guard let preceding else { return rows.map { _ in nil } }
    var newerSame: [String: Int] = [:]
    for row in preceding {
        newerSame[PlayCountFold.familyKey(artist: row.artist, title: row.title), default: 0] += 1
    }
    return rows.map { row in
        let familyKey = PlayCountFold.familyKey(artist: row.artist, title: row.title)
        let newer = newerSame[familyKey, default: 0]
        newerSame[familyKey] = newer + 1
        guard let total = totals[playCountKey(row.artist, row.title)] else { return nil }
        let n = total - newer
        return n > 0 ? n : nil
    }
}

private struct Track {
    let id: String
    let artist: String
    let title: String
}

private struct Entry: Equatable {
    let id: String
    let count: Int?
}

private func playCountKey(_ artist: String, _ title: String) -> String {
    artist.trimmingCharacters(in: .whitespaces).lowercased() + "|" + title.trimmingCharacters(in: .whitespaces).lowercased()
}

/// 改动之前 LastfmStatsSection 的 `recentRows` + `recentRuns` 原样:算次数、剔掉被实时行吸收的那一行、按连续同一首分组。
private func referenceRuns(_ history: [Track], totals: [String: Int], preceding: [Track]?, absorbed: String?) -> [[Entry]] {
    let counts = referenceOrdinals(rows: history.map { (artist: $0.artist, title: $0.title) }, totals: totals,
                                   playCountKey: playCountKey, preceding: preceding?.map { (artist: $0.artist, title: $0.title) })
    let rows = zip(history, counts).map { (track: $0, count: $1) }
    let shown = rows.filter { $0.track.id != absorbed }
    return RecentRepeatRuns.runs(rows: shown.map { (artist: $0.track.artist, title: $0.track.title) })
        .map { shown[$0].map { Entry(id: $0.track.id, count: $0.count) } }
}

/// 现在 LastfmStatsSection 的 `recentRuns` 的做法:交给 `RecentListMemo`。
private func memoRuns(_ memo: RecentListMemo, _ history: [Track], totals: [String: Int], preceding: [Track]?,
                      absorbed: String?) -> [[Entry]] {
    let result = memo.result(rows: history.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
                             rowTotals: history.map { totals[playCountKey($0.artist, $0.title)] },
                             preceding: preceding?.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
                             hidden: history.map { $0.id == absorbed })
    return result.runs.map { run in result.shown[run].map { Entry(id: history[$0].id, count: result.counts[$0]) } }
}

@MainActor
func recentListMemoChecks() {
    print("\n== 最近记录记住结果 ==")
    typealias F = PlayCountFold
    F.setLocalTitleAliases([:])
    F.setEntityFamilyAliases([:])
    F.setAliasWithdrawals([:])
    F.setScrobbleRewriteAliases([:])
    let artists = ["jaychou": "周杰伦", "davidtao": "陶喆"]
    F.setLocalArtistAliases(artists)

    // 一页里有大小写、繁简、合作歌手、罗马字艺名(别名表)、连着重复、被实时行吸收的那一行、查不到总数的一行。
    let raw: [(String, String)] = [
        ("周杰伦", "晴天"), ("周杰倫", "晴天"), ("JAY CHOU", "晴天"), ("Jay Chou ", "晴天"),
        ("陶喆 feat. 蔡依林", "今天你要嫁给我"), ("陶喆", "今天你要嫁給我"), ("David Tao", "今天你要嫁给我"),
        ("Taylor Swift", "Love Story"), ("taylor swift", "love story"), ("TAYLOR SWIFT", "Love Story (Taylor's Version)"),
        ("陶喆", "爱很简单"), ("陶喆", "愛很簡單"), ("陶喆", "爱很简单"), ("无名", "无此曲"),
        ("周杰伦", "七里香"), ("周杰伦 & 费玉清", "千里之外"), ("周杰倫", "七里香"),
    ]
    let history = raw.enumerated().map { Track(id: "\(1_000_000 - $0.offset)|\($0.element.0)|\($0.element.1)|0",
                                               artist: $0.element.0, title: $0.element.1) }
    var totals: [String: Int] = [:]
    for t in history where t.title != "无此曲" { totals[playCountKey(t.artist, t.title)] = 40 + t.title.count }
    let previous = [("周杰伦", "晴天"), ("陶喆", "爱很简单"), ("Taylor Swift", "love story"), ("JAY CHOU", "七里香")]
        .enumerated().map { Track(id: "p\($0.offset)", artist: $0.element.0, title: $0.element.1) }

    let memo = RecentListMemo()
    let cases: [(String, [Track]?, String?)] = [
        ("第 1 页", [], nil), ("第 1 页、吸收第一行", [], history[0].id), ("第 1 页、吸收中间一行", [], history[5].id),
        ("第 2 页", previous, nil), ("第 2 页拼不齐", nil, nil),
    ]
    for (name, preceding, absorbed) in cases {
        let expected = referenceRuns(history, totals: totals, preceding: preceding, absorbed: absorbed)
        expectEqual(memoRuns(memo, history, totals: totals, preceding: preceding, absorbed: absorbed), expected,
                    "最近记录记住结果: \(name) 跟原来的算法逐条一致")
    }
    let page1 = referenceRuns(history, totals: totals, preceding: [], absorbed: nil)
    expectEqual(page1.map(\.count).filter { $0 > 1 }.isEmpty, false, "最近记录记住结果(用例): 有折成一组的连播")
    expectEqual(page1.flatMap { $0 }.contains { $0.count == nil }, true, "最近记录记住结果(用例): 有不显示次数的行")

    let before = memo.computeCount
    _ = memoRuns(memo, history, totals: totals, preceding: nil, absorbed: nil)
    _ = memoRuns(memo, history, totals: totals, preceding: nil, absorbed: nil)
    expectEqual(memo.computeCount, before, "最近记录记住结果: 输入没变不重算")
    var bumped = totals
    bumped[playCountKey("陶喆", "爱很简单")] = 99
    expectEqual(memoRuns(memo, history, totals: bumped, preceding: [], absorbed: nil),
                referenceRuns(history, totals: bumped, preceding: [], absorbed: nil), "最近记录记住结果: 总数变了跟着变")
    expectEqual(memo.computeCount, before + 1, "最近记录记住结果: 总数变了重算一次")

    // 别名表换了:记住的那份要作废,结果跟新表下的原算法一致。
    let withAliases = memoRuns(memo, history, totals: totals, preceding: [], absorbed: nil)
    let revision = F.aliasRevision
    F.setLocalArtistAliases([:])
    expectEqual(F.aliasRevision > revision, true, "最近记录记住结果: 换别名表版本号加一")
    let withoutAliases = memoRuns(memo, history, totals: totals, preceding: [], absorbed: nil)
    expectEqual(withoutAliases, referenceRuns(history, totals: totals, preceding: [], absorbed: nil),
                "最近记录记住结果: 换了别名表之后跟新表下的原算法一致")
    expectNotEqual(withoutAliases, withAliases, "最近记录记住结果(用例): 别名表确实改变了分组或次数")
    for set in [{ F.setLocalTitleAliases([:]) }, { F.setEntityFamilyAliases([:]) }, { F.setAliasWithdrawals([:]) },
                { F.setScrobbleRewriteAliases([:]) }] {
        let r = F.aliasRevision
        set()
        expectEqual(F.aliasRevision, r + 1, "最近记录记住结果: 五张别名表哪张换了版本号都加一")
    }

    print("\n== 歌手折叠记忆表 ==")
    let spellings = ["周杰伦", "周杰倫", "JAY CHOU", " Jay  Chou ", "周杰伦 & 费玉清", "周杰倫 feat. 五月天", "陶喆和蔡依林",
                     "David Tao", "ＤＡＶＩＤ\u{3000}ＴＡＯ", "Taylor Swift", "taylor swift (feat. Ed Sheeran)", "",
                     "Beyonce\u{200B}", "五月天 x 陈绮贞"]
    for table in [artists, [:], ["taylorswift": "泰勒斯威夫特", "周杰伦": "Jay Chou"]] {
        F.setLocalArtistAliases(table)
        let cached = spellings.flatMap { a in [F.baseFamilyKey(artist: a, title: "晴天"), F.canonicalArtist(a), F.canonicalArtistKey(a)] }
        let again = spellings.flatMap { a in [F.baseFamilyKey(artist: a, title: "晴天"), F.canonicalArtist(a), F.canonicalArtistKey(a)] }
        let direct = spellings.map { F.baseFamilyKey(artist: $0, title: "晴天", artists: table, titles: [:]) }
        expectEqual(stride(from: 0, to: cached.count, by: 3).map { cached[$0] }, direct,
                    "歌手折叠记忆表: 族键跟显式传表的那条路逐条一致(表 \(table.count) 条)")
        expectEqual(again, cached, "歌手折叠记忆表: 记住之后再取结果不变(表 \(table.count) 条)")
        // 不经记忆表的写法:合唱归首位、归一后查表;歌手键 = key() 的歌手那一半。
        let canon = spellings.map { table[LocalArtistAliases.artistKey($0)] ?? ArtistCredit.mergeArtist($0) }
        expectEqual(spellings.map { F.canonicalArtist($0) }, canon, "歌手折叠记忆表: 代表写法跟不经记忆表的算法一致(表 \(table.count) 条)")
        expectEqual(spellings.map { F.canonicalArtistKey($0) }, canon.map { String(F.key(artist: $0, title: "").dropLast()) },
                    "歌手折叠记忆表: 歌手键跟不经记忆表的算法一致(表 \(table.count) 条)")
    }
    F.setLocalArtistAliases(["jaychou": "周杰伦"])
    expectEqual(F.canonicalArtist("JAY CHOU"), "周杰伦", "歌手折叠记忆表: 换表当场生效(查到)")
    F.setLocalArtistAliases([:])
    expectEqual(F.canonicalArtist("JAY CHOU"), "JAY CHOU", "歌手折叠记忆表: 换表当场生效(查不到原样)")
    expectEqual(F.canonicalArtistKey("JAY CHOU"), "jaychou", "歌手折叠记忆表: 歌手键")
    expectEqual(F.artistFoldMemo.count > 0 && F.artistKeyMemo.count > 0, true, "歌手折叠记忆表: 记下来了")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let section = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/LastfmStatsSection.swift"), encoding: .utf8)) ?? ""
    let runs = sourceBody("private var recentRuns: [RecentRun]", in: section)
    expectEqual(sourceHas(runs, "recentMemo.result(") && !sourceHas(section, "RecentPlayOrdinal.ordinals(")
                && !sourceHas(section, "RecentRepeatRuns.runs(") && sourceHas(section, "@State private var recentMemo = RecentListMemo()"),
                true, "最近记录记住结果(契约): 统计区只经 RecentListMemo 算次数和分组")
}
