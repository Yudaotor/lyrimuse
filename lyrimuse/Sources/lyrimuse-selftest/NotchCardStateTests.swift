import Foundation
import LyrimuseCore

// 灵动岛卡片跟着状态走的几处:没有歌词可调时收起时间行中间那组、只有状态文字时居中、那组三处的悬停说明、没自己排过按钮时补格、
// 多行歌词边上露不全的那一行整行淡掉,还有快捷键调偏移的提示写法。见 05 章决策 230。

private typealias Fade = NotchExpandedMetrics.LyricListFade
private typealias TextLine = NotchExpandedMetrics.LyricListTextLine

func runNotchCardStateTests() {
    checkTimelineControlsRule()
    checkQuickActionGaps()
    checkLyricListEdges()
    checkNotchCardStateWiring()
}

private func checkTimelineControlsRule() {
    // 四项算出来的跟整条判定链一致(没有句子的每一种状态)。
    var differs: [String] = []
    for bits in 0..<(1 << 7) {
        func on(_ i: Int) -> Bool { bits & (1 << i) != 0 }
        let full = LyricsLineDisplay.resolve(hasWordTiming: false, hasCurrentLine: false, isAdBreak: on(0), isRadioTalk: on(1),
                                             isInstrumental: on(2), hasNoLyrics: on(3), engineNotRunning: on(4), networkDown: on(5),
                                             hasLyricsContent: false, isPlaying: on(6)).offersTimelineControls
        let short = LyricsLineDisplay.offersTimelineControls(isAdBreak: on(0), isRadioTalk: on(1), isInstrumental: on(2), hasNoLyrics: on(3))
        if full != short { differs.append(String(bits, radix: 2)) }
    }
    expectEqual(differs, [], "时间轴微调: 只拿四项算的跟菜单栏面板那条整链每一种状态都一致")
    expectEqual([(true, false, false, false), (false, true, false, false), (false, false, true, false), (false, false, false, true),
                 (false, false, false, false)].map {
        LyricsLineDisplay.offersTimelineControls(isAdBreak: $0.0, isRadioTalk: $0.1, isInstrumental: $0.2, hasNoLyrics: $0.3)
    }, [false, false, false, false, true], "时间轴微调: 广告、口白、纯音乐、暂无歌词没有,别的(搜索中、断网、有歌词)都有")
}

private func checkQuickActionGaps() {
    let all: (NotchQuickAction) -> Bool = { _ in true }
    let noAccount: (NotchQuickAction) -> Bool = { $0 != .lastfm && $0 != .favorite }
    func row(_ slots: NotchQuickSlots, _ available: (NotchQuickAction) -> Bool) -> [NotchQuickAction?] {
        slots.visibleRow(0, visibleSlots: 16, available: available)
    }
    // 从没改过、点过「恢复默认」(存了一份跟默认一样的)、自己排过(中间留了一格空)。
    let restored = NotchQuickSlots.fromStored(NotchQuickSlots.default.stored, legacy: nil)
    for (tag, slots) in [("从没改过", NotchQuickSlots.fromStored(nil, legacy: nil)), ("点过恢复默认", restored)] {
        expectEqual(row(slots, noAccount), [.searchLyrics, .toggleLyrics, .divider, .settings, .close], "补格: \(tag)、没连统计账号时中间不留空")
        expectEqual(row(slots, all), [.favorite, .searchLyrics, .toggleLyrics, .divider, .lastfm, .settings, .close], "补格: \(tag)、连上账号后照旧在原位")
    }
    let own = NotchQuickSlots.fromStored([["close", "", "lastfm", "settings", "favorite", "play-pause"]], legacy: nil)
    expectEqual(row(own, noAccount), [.playPause, .settings, nil, .close], "补格: 自己排过的,用户留的空格照样占一格,用不了的键不占")
    expectEqual(row(own, all), [.playPause, .favorite, .settings, .lastfm, nil, .close], "补格: 自己排过的,键能用了还在原来那一格")
    expectEqual(own.visibleCells(0, visibleSlots: 16, available: noAccount).map(\.slot), [5, 3, 1, 0],
                "补格: 每格仍带原来的格号,悬停状态不落到别的键上")
    let lines = NotchQuickSlots.fromStored([["close", "divider", "lastfm", "divider", "settings", "divider", "favorite"]], legacy: nil)
    expectEqual(row(lines, noAccount), [.settings, .divider, .close], "补格: 少了键之后落单的分隔线一起收掉")
    expectEqual(row(NotchQuickSlots.fromStored([["lastfm", "divider", "settings"]], legacy: nil), noAccount), [.settings], "补格: 右端落单的分隔线也收掉")
    expectEqual(row(NotchQuickSlots.fromStored([["close", "divider", "divider", "settings"]], legacy: nil), noAccount), [.settings, .divider, .divider, .close],
                "补格: 没少键时用户摆的分隔线原样画")
    expectEqual(row(NotchQuickSlots.fromStored([["close", "copy-line", "settings"]], legacy: nil), { $0 != .copyLine }), [.settings, nil, .close],
                "补格: 「拷贝当前歌词」逐句有无,画不出时仍占一格,旁边的键不来回挪")
}

private func checkLyricListEdges() {
    let p = NotchExpandedMetrics.lyricListPlacement(height: 115, secondaryRow: false)
    let base = Fade(topClear: p.topClear, topOpaque: p.topOpaque, bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear)
    func fade(_ lines: [(CGFloat, CGFloat, Bool)]) -> Fade {
        NotchExpandedMetrics.lyricListFade(base, height: 115, lines: lines.map { TextLine(top: $0.0, bottom: $0.1, isCurrent: $0.2) })
    }
    func clear(_ f: Fade) -> [CGFloat] { [f.topClear, f.topOpaque, f.bottomOpaque, f.bottomClear].map { ($0 * 115 * 10).rounded() / 10 } }
    // 每句一行、5 句整:一行都没被切,照旧。
    let whole = (0..<7).map { (i: Int) -> (CGFloat, CGFloat, Bool) in
        let top = CGFloat(i - 1) * 23
        return (top, top + 16, i == 3)
    }
    expectEqual(fade(whole), base, "列表边缘: 每句一行时跟原来的渐隐逐值相同")
    // 有句子折行:顶上那一行只露下半截,底下那一行只露上半截。
    let wrapped: [(CGFloat, CGFloat, Bool)] = [(-10, 6, false), (8, 24, false), (31, 47, true), (49, 65, true), (72, 88, false), (105, 121, false)]
    expectEqual(clear(fade(wrapped)), [6, 8, 101.5, 105], "列表边缘: 露不全的那两行整行淡掉,挨着的整行不动")
    expectEqual(clear(fade([(-1, 15, false), (22, 38, true), (45, 61, false), (100, 116.5, false)])), clear(base),
                "列表边缘: 行框只差一两点(字形没被切)不算露不全")
    // 上下两行紧挨着时,渐隐压到一点宽,不吃进看得全的那行。
    expectEqual(clear(fade([(20, 36, true), (90, 106, false), (106, 122, false)])), [0, 3.5, 105, 106], "列表边缘: 紧挨着的两行之间只留一点过渡")
    // 当前句再长也不藏;整格只剩露不全的行时不动。
    expectEqual(clear(fade([(-20, -4, true), (-4, 12, true), (12, 28, true), (108, 124, true)])), clear(base), "列表边缘: 当前句露不全也不藏")
    expectEqual(clear(fade([(-10, 60, false), (62, 130, false)])), clear(base), "列表边缘: 一整行都放不下时照旧,不整格变空")
    expectEqual(NotchExpandedMetrics.lyricListFade(base, height: 0, lines: []), base, "列表边缘: 还没量到高度时不算")
}

private func checkNotchCardStateWiring() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent("lyrimuse/" + rel), encoding: .utf8)) ?? "" }
    let card = notchCardSource { app("UI/" + $0) }
    let scrubber = app("UI/NotchScrubber.swift"), settings = app("Settings/AppSettings.swift")
    // ---- 时间轴微调 ----
    expectEqual(sourceHas(app("PlaybackCoordinator.swift"), "Publishers.CombineLatest4($isCurrentTrackAdBreak, $isRadioTalkBreak, $isCurrentTrackInstrumental, $currentTrackHasNoLyrics)\n.map { LyricsLineDisplay.offersTimelineControls(")
                    && sourceHas(app("UI/NotchPlayback.swift"), "p.offersLyricsTimeline.sink { [weak self] in self?.offersLyricsTimeline = $0 }"), true,
                "时间轴微调: 灵动岛经协调器那一份规则取,不自己另判")
    // ---- 状态文字居中 ----
    let column = sourceBody("private var lyricTextColumn: some View {", in: card)
    expectEqual(sourceHas(column, "if playback.shownSecondaryLine.showsSecondaryRow, !showsStatusTextOnly {")
                    && sourceHas(sourceBody("private var showsStatusTextOnly: Bool {", in: card), "playback.displayLine == nil && topRowStatusText != nil")
                    && !sourceBody("private var showsStatusTextOnly: Bool {", in: card).contains("secondaryText"), true,
                "状态文字居中: 只看此刻画的是不是状态文字,不看副行空不空(最后一句不跟着居中)")
    // ---- 悬停说明 ----
    let parts = sourceCount(scrubber, ".modifier(NotchControlHint(key:")
    expectEqual([parts, sourceCount(scrubber, "OptionalHelp("), sourceCount(scrubber, ".help(")], [2, 0, 0],
                "微调说明: −/＋ 共用的那颗键和读数都走自绘气泡,不用弹不出来的系统提示")
    let expanded = sourceBody("var expandedContent: some View {", in: card)
    expectEqual(sourceHas(expanded, "hoveredHint: $hoveredQuickAction)")
                    && sourceHas(expanded, "tint: accentOrWhite, edge: .top,\ncoversLyrics: true))"), true,
                "微调说明: 气泡往上弹、压在歌词上用实一档的底,跟关没关播放控制无关")
    expectEqual(sourceCount(scrubber, "QuickActionHint.transportKeyPrefix + \"lyrics"), 3, "微调说明: 三处的名字带展开区那个开头,不把头部抬到歌词上面")
    // ---- 补格 ----
    let editGrid = app("UI/NotchQuickEdit.swift")
    expectEqual(sourceHas(card, "ForEach(slots.visibleCells(row, visibleSlots: visibleSlots, available: available), id: \\.slot) { visible in")
                    && sourceHas(editGrid, ".foregroundStyle(tint.opacity(available(action) ? 0.9 : 0.35))"), true,
                "补格: 平时按能不能用收,就地编辑里照画、调淡")
    // ---- 多行歌词边缘 ----
    let list = app("UI/LyricsLayerList.swift")
    expectEqual(sourceHas(list, "if let target { scrollTo(target) }\nCATransaction.commit()\nfitFadeToLines(s, viewport: viewport, animated: transition != .none)")
                    && sourceHas(list, "guard placement.hidesCutLines, viewport > 0")
                    && list.contains("var hidesCutLines = false") && !list.contains("hidesCutLines: true"), true,
                "列表边缘: 滚到位之后按各行字的位置定渐隐,只有灵动岛这样摆,歌词窗口不变")
    // ---- 偏移提示 ----
    let banner = sourceBody("private static func showOffsetBanner(", in: app("Settings/LyrimuseActionRunner.swift"))
    expectEqual(banner.contains("AppSettings.signedSeconds(ms: offsetMs)") && !banner.contains("String(format:"), true,
                "偏移提示: 跟读数同一份写法")
    expectEqual(sourceHas(sourceBody("static func formattedSeconds(ms: Int) -> String {", in: settings), "String(format: \"%.2f\", Double(ms) / 1000)"), true,
                "偏移提示: 那份写法留到百分之一秒,步长 0.05 秒不丢")
}
