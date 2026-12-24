import Foundation
import LyrimuseCore

/// 歌词的署名(LyricsCredit):地址只认核过的、收尾那一行什么时候显示、缓存里读得出来、各显示处都接上。
@MainActor
func runLyricsCreditTests() {
    let page = "https://unison.betterlyrics.org/song/abcDEF_12-3"
    let full = LyricsCredit(by: "unison", page: page, submitter: "测试提交者", submitterID: "key_01-A")

    // ---- 地址与文字 ----
    expectEqual(full.songURL?.absoluteString, page, "署名: 歌词页地址")
    expectEqual(full.submitterURL?.absoluteString, "https://unison.betterlyrics.org/curator/key_01-A", "署名: 提交者主页地址")
    expectEqual(full.line, "Lyrics from Unison · 测试提交者", "署名: 单行那句带提交者")
    expectEqual(full.parts.map(\.text).joined(), "Lyrics from Unison · submitted by 测试提交者", "署名: 按段拼起来的一句")
    expectEqual(full.parts.compactMap(\.url), [full.songURL, full.submitterURL].compactMap { $0 }, "署名: 一句里两个链接")
    expectEqual(full.rows.map(\.url), [full.songURL, full.submitterURL], "署名: 两行各是一个链接")
    expectEqual(full.exportLines, ["Lyrics from Unison: \(page)",
                                   "Submitted by 测试提交者: https://unison.betterlyrics.org/curator/key_01-A"],
                "署名: 复制、导出时两个地址写成明文")

    let anonymous = LyricsCredit(by: "unison", page: page)
    expectEqual([anonymous.line, anonymous.parts.map(\.text).joined()], ["Lyrics from Unison", "Lyrics from Unison"], "署名: 没有提交者只写前半")
    expectEqual([anonymous.rows.count, anonymous.exportLines.count], [1, 1], "署名: 没有提交者只有一行")
    let badID = LyricsCredit(by: "unison", page: page, submitter: "甲", submitterID: "../evil")
    expectEqual(badID.submitterURL == nil && badID.rows.count == 2, true, "署名: 编号不像编号时名字照写、不做成链接")

    for raw in ["http://unison.betterlyrics.org/song/abc", "https://evil.example/song/abc", "https://unison.betterlyrics.org/curator/abc",
                "https://unison.betterlyrics.org/song/", "https://unison.betterlyrics.org/song/a/b", "https://unison.betterlyrics.org/song/a%2Fb",
                "https://unison.betterlyrics.org/song/abc?x=1", "https://unison.betterlyrics.org/song/abc#x",
                "https://user@unison.betterlyrics.org/song/abc", "https://unison.betterlyrics.org:8443/song/abc",
                "https://unison.betterlyrics.org/song/" + String(repeating: "a", count: 33), ""] {
        let credit = LyricsCredit(by: "unison", page: raw, submitter: "甲", submitterID: "k")
        expectEqual(credit.isShown || !credit.parts.isEmpty || !credit.rows.isEmpty || !credit.exportLines.isEmpty || credit.submitterURL != nil,
                    false, "署名: 不认的歌词页地址不显示(\(raw.prefix(60)))")
    }
    expectEqual(LyricsCredit(by: "other", page: page).isShown, false, "署名: 不认得的库不显示")

    // ---- 存取 ----
    let creditJSON = """
    {"by":"unison","page":"\(page)","submitter":"测试提交者","submitter_id":"key_01-A","id":42,"query":"q","etag":"W/\\"e1\\"","checked_at":1700000000}
    """
    let decoded = try? JSONDecoder().decode(LyricsCredit.self, from: Data(creditJSON.utf8))
    expectEqual([decoded?.etag, decoded?.query], ["W/\"e1\"", "q"], "署名: 复查要用的字段读得出来")
    let roundTrip = LyricsCredit(json: decoded?.jsonObject)
    expectEqual(roundTrip != nil && roundTrip == decoded, true, "署名: 交回引擎的那份一字段不少")
    expectEqual(Set((decoded?.jsonObject ?? [:]).keys), ["by", "page", "submitter", "submitter_id", "id", "query", "etag", "checked_at"],
                "署名: 交回引擎用的键名")
    expectEqual(LyricsCredit(json: nil) == nil && LyricsCredit(json: "x") == nil && LyricsCredit(json: ["by": "unison"]) == nil, true,
                "署名: 条目里没有、认不出时当没有")

    let version = try? JSONDecoder().decode(PlayerLyricsVersion.self, from: Data("""
    {"main_fp":"f","source":"unison","lyrics":"[00:01.00]甲","credit":\(creditJSON)}
    """.utf8))
    expectEqual(version?.credit, decoded, "署名: 按播放器的那份带着自己的")

    // ---- 收尾那一行什么时候显示 ----
    let surfaces: [LineBreakSurface] = LineBreakSurface.allCases
    let line = full.line
    func engine(lrc: String = "", yrc: String = "", credit: String, offset: Int = 0, breaks: LineBreakOptions = .off) -> LyricsSyncEngine {
        let e = LyricsSyncEngine()
        e.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: breaks, creditLine: credit)
        e.offsetMs = offset
        return e
    }
    func shown(_ e: LyricsSyncEngine, _ t: Int, _ end: Int?) -> [String?] {
        surfaces.map { let r = e.surfaceTick($0, atMs: t, trackEndMs: end); return r.isCredit ? r.line?.plainText : nil }
    }
    let all = surfaces.map { _ in Optional(line) }, none = surfaces.map { _ in String?.none }

    // 逐字:最后一句 9000 起、唱到 11000。
    let yrc = "[1000,2000](1000,1000,0)one (2000,1000,0)two\n[9000,2000](9000,1000,0)three (10000,1000,0)four\n"
    let words = engine(yrc: yrc, credit: line)
    expectEqual(shown(words, 11_499, 60_000), none, "收尾署名: 最后一句刚唱完还是那一句")
    expectEqual(shown(words, 11_500, 60_000), all, "收尾署名: 唱完半秒后换上,四个单行面都有")
    expectEqual(shown(words, 59_900, 60_000), all, "收尾署名: 一直显示到曲终")
    expectEqual(shown(words, 11_500, nil), all, "收尾署名: 不知道曲长也照样换上")
    expectEqual(shown(words, 5_000, 60_000), none, "收尾署名: 中间的间奏不显示")
    let tick = words.surfaceTick(.menuBar, atMs: 12_000, trackEndMs: 60_000)
    expectEqual(tick.compactLine?.plainText == line && tick.nextText == nil && tick.line?.words == nil, true, "收尾署名: 单行样式也是这一句,没有下一句、不逐字")
    expectEqual(words.allLines(idPrefix: "k").contains { $0.line.plainText == line }, false, "收尾署名: 不混进整首歌词的行")
    expectEqual(words.surfaceWindowLines(.overlay, idPrefix: "k", trackEndMs: 60_000).last.map { [$0.line.plainText, "\($0.timeMs)"] },
                [line, "11500"], "收尾署名: 整首断好的行末尾多这一行")

    let late = engine(yrc: yrc, credit: line, offset: 700)
    expectEqual([shown(late, 10_799, 60_000), shown(late, 10_800, 60_000)], [none, all], "收尾署名: 跟着时间轴偏移走")
    expectEqual([shown(late, 9_799, 12_300), shown(late, 9_800, 12_300)], [none, all], "收尾署名: 有时间轴偏移时离曲终多久按播放位置算")

    // 曲子在最后一句唱完之前就到头:保证曲终前显示得到,最后那句也至少留一秒。
    expectEqual([shown(words, 9_999, 11_200), shown(words, 10_000, 11_200)], [none, all], "收尾署名: 曲终太近时提前,最后一句至少一秒")
    // 试听片段放不到最后一句:在曲终前显示一段。
    let long = engine(lrc: "[00:01.00]a\n[00:05.00]b\n[00:40.00]c\n[00:50.00]d\n", credit: line)
    expectEqual([shown(long, 27_499, 30_000), shown(long, 27_500, 30_000), shown(long, 29_999, 30_000)], [none, all, all],
                "收尾署名: 歌词比曲子长时在曲终前显示")

    // 整行歌词不知道唱到哪一刻,按字数估,至少三秒。
    let plain = engine(lrc: "[00:01.00]a\n[00:05.00]b\n", credit: line)
    expectEqual([shown(plain, 8_499, 60_000), shown(plain, 8_500, 60_000)], [none, all], "收尾署名: 没有逐字的最后一句按字数估")

    let without = engine(yrc: yrc, credit: "")
    expectEqual(stride(from: 0, through: 60_000, by: 500).allSatisfy { shown(without, $0, 60_000) == none }, true, "收尾署名: 不用署名的歌词从头到尾没有")
    expectEqual(without.surfaceWindowLines(.overlay, idPrefix: "k", trackEndMs: 60_000).contains { $0.line.plainText == line }, false,
                "收尾署名: 不用署名的歌词没有补的那一行")
    expectEqual(engine(credit: line).addingCreditLines([], idPrefix: "k", trackEndMs: 60_000).isEmpty, true, "收尾署名: 没有歌词就没有署名行")

    // 整首的行(网页歌词 OBS 自己按时刻取当前行)跟单行面逐刻对得上:哪一刻该是署名、哪一刻该让回原句。
    func listed(_ lines: [LyricsWindowLine], _ t: Int) -> Bool { lines.last { $0.timeMs <= t }?.line.plainText == line }
    let straddling = engine(lrc: "[00:01.00]a\n[00:28.50]b\n[00:29.50]c\n[00:50.00]d\n", credit: line)
    // 最后一句断成几段、后几段落在署名那一段里。
    let split = engine(yrc: "[1000,2000](1000,2000,0)start\n[9000,12000](9000,2000,0)one (11000,2000,0)two (13000,2000,0)three (15000,2000,0)four (17000,2000,0)five (19000,2000,0)six\n",
                       credit: line, breaks: .all)
    split.setLayoutBudget(LineLayoutBudget(key: "credit", main: .init(maxWidth: 100, measure: { CGFloat($0.count) * 10 })), for: .overlay)
    expectEqual(split.surfaceWindowLines(.overlay, idPrefix: "k").filter { $0.timeMs > 11_500 && $0.line.plainText != line }.isEmpty, false,
                "收尾署名: 最后一句确实断成了几段")
    for (name, e, end) in [("试听片段", long, 30_000), ("曲终前还有一句", straddling, 30_000), ("放得完", words, 60_000), ("最后一句断成几段", split, 14_000)] {
        for (kind, lines) in [("断好的行", e.surfaceWindowLines(.overlay, idPrefix: "k", trackEndMs: end)),
                              ("没断句的行", e.addingCreditLines(e.allLines(idPrefix: "k"), idPrefix: "k", trackEndMs: end))] {
            expectEqual(stride(from: 0, through: 70_000, by: 100).filter { listed(lines, $0) != e.surfaceTick(.overlay, atMs: $0, trackEndMs: end).isCredit }, [],
                        "收尾署名(\(name)、\(kind)): 每一刻是不是署名跟单行面一致")
            expectEqual(lines.map(\.timeMs) == lines.map(\.timeMs).sorted() && Set(lines.map(\.id)).count == lines.count, true,
                        "收尾署名(\(name)、\(kind)): 行按时刻升序、id 不重复")
        }
    }
    // 一行跨过署名那一段(合并断句会出现)时,署名过后要回到这一行。
    let spanning = long.allLines(idPrefix: "k").filter { $0.timeMs != 40_000 }
    expectEqual(long.addingCreditLines(spanning, idPrefix: "k", trackEndMs: 30_000).map { "\($0.timeMs) \($0.line.plainText ?? "")" },
                ["1000 a", "5000 b", "27500 \(line)", "40000 b", "50000 d", "53500 \(line)"], "收尾署名: 跨过署名那一段的行,署名过后接着显示")
    expectEqual([without.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, creditLine: line),
                 without.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, creditLine: line)], [true, false],
                "收尾署名: 正文没变、署名变了要重新装")

    for (name, e, end) in [("逐字", words, 60_000), ("逐字带偏移", late, 60_000), ("曲终很近", words, 11_200), ("试听片段", long, 30_000), ("整行", plain, 20_000)] {
        expectEqual(nextChangeViolations(e, from: -1000, through: end, step: 20, snapStep: 100, trackEndMs: end), [],
                    "收尾署名(\(name)): 换上、让回的时刻都报给歌词那一拍")
    }

    // ---- 各显示处的接线 ----
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ rel: String) -> String { (try? String(contentsOf: src.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let local = read("LyrimuseCore/Local/LocalPlaybackSource.swift")
    let reload = sourceBody("private func reloadCurrentLyrics()", in: local)
    expectEqual(sourceHas(reload, "credit: (playerVersion == nil ? found?.lyricsCredit : playerVersion?.credit).flatMap { $0.isShown ? $0 : nil }")
                && sourceHas(reload, "creditLine: reloadSnapshot.credit?.line ?? \"\"")
                && sourceHas(reload, "let newCredit = newHasContent ? reloadSnapshot.credit : newPlainLyrics.isEmpty ? nil : reloadSnapshot.plainCredit"),
                true, "署名接线: 取实际显示的那份歌词的出处")

    let wiring: [(String, String, String)] = [
        ("lyrimuse/UI/LyricsWindowView.swift", "credit: playback.lyricsCredit,", "歌词窗口列表末尾"),
        ("lyrimuse/UI/LyricsWindowView.swift", "LyricsCreditView(credit: credit, alignment: side.textAlignment)", "歌词窗口纯文本末尾"),
        ("lyrimuse/UI/LyricsLayerList.swift", "footers += key.credit.map {", "列表末尾两行"),
        ("lyrimuse/UI/NotchExpandedLyricList.swift", "credit: feed.credit,", "灵动岛展开列表末尾"),
        ("lyrimuse/UI/NotchExpandedLyricList.swift", "listHandle.view?.creditLink(at: value.location)", "灵动岛展开列表里能点"),
        ("lyrimuse/UI/OverlayQuickSettingsMenu.swift", "if let credit = PlaybackCoordinator.shared.currentLyricsCredit {", "悬浮歌词快捷设置菜单"),
        ("lyrimuse/MenuBar/MenuBarPanel.swift", "Publishers.CombineLatest(p.$menuBarLyrics.map(\\.isCredit), p.$currentLyricsCredit)", "菜单栏面板歌词那一行"),
        ("lyrimuse/UI/LyricShareWindow.swift", "credit: playback.currentLyricsCredit)", "分享图"),
        ("lyrimuse/WebLyrics/WebLyricsScreen.swift", "credit: playback.lyricsCredit,", "网页歌词列表末尾"),
        ("lyrimuse/WebLyrics/WebLyricsScreen.swift", "let credits = list.visibleCreditLinks()", "网页歌词的署名由在看的那台设备开"),
        ("lyrimuse/WebLyrics/WebLyricsScreen.swift", "playback.lyricsCredit != nil || sentCreditLinks { sendLinks() }", "网页歌词换到不用署名的歌时撤掉上一首的链接"),
        ("lyrimuse/WebLyrics/WebLyricsPages.swift", "if (downLink && Math.hypot(e.clientX - downX, e.clientY - downY) > 8) downLink = null;", "网页歌词拖动后抬手不算点署名"),
        ("lyrimuse/WebLyrics/WebLyricsObsFeed.swift", "LocalPlaybackSource.shared.addingCreditLines(p.allLines)", "网页歌词 OBS 末尾"),
        ("lyrimuse/LyricsManager/LyricsManagerView.swift", "if let credit = summary.lyricsCredit {", "歌词管理详情"),
        ("lyrimuse/LyricsManager/LyricsManagerView.swift", "credit?.appended(to: text.wrappedValue) ?? text.wrappedValue", "歌词管理的拷贝"),
        ("lyrimuse/LyricsManager/LyricsSearchSheet.swift", "if let credit = c.credit {", "搜索候选预览"),
        ("lyrimuse/LyricsManager/LyricsSearchSheet.swift", "stored.credit = plainOnly ? entry.plainLyricsCredit : entry.lyricsCredit", "搜索候选「当前使用」"),
        ("lyrimuse/LyricsManager/SongVersionsSheet.swift", "currentLink: c.credit?.submitterURL, otherLink: v.credit?.submitterURL", "同曲写法对比"),
        ("lyrimuse/Settings/LyrimuseActionRunner.swift", "PlaybackCoordinator.shared.currentLyricsCredit?.appended(to: copied) ?? copied", "拷贝当前歌词(快捷键、深链、灵动岛)"),
        ("lyrimuse/Settings/DiscordPresenceController.swift", "guard playback.currentLyricsCredit?.isShown != true else { return [] }", "Discord 不送要署名的歌词"),
    ]
    for (file, snippet, name) in wiring { expectEqual(sourceHas(read(file), snippet), true, "署名接线: \(name)") }

    let store = read("lyrimuse/LyricsManager/EnrichCacheStore.swift")
    expectEqual(sourceCount(store, "if let credit { fields[\"credit\"] = credit.jsonObject }"), 2, "署名接线: 采纳逐行和纯文本候选都把出处交回引擎")
}
