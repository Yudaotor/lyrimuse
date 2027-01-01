import Foundation
import LyrimuseCore

// 灵动岛卡片跟着状态走的几处:没有歌词可调时收起时间行中间那组、只有状态文字时居中、那组三处的悬停说明、没自己排过按钮时补格、
// 多行歌词边上露不全的那一行整行淡掉,还有快捷键调偏移的提示写法。见 05 章决策 230。

private typealias Fade = NotchExpandedMetrics.LyricListFade
private typealias TextLine = NotchExpandedMetrics.LyricListTextLine
private typealias M = NotchExpandedMetrics

func runNotchCardStateTests() {
    checkTimelineControlsRule()
    checkQuickActionGaps()
    checkLyricListEdges()
    checkLyricListBanner()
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
        expectEqual(row(slots, noAccount), [.toggleLyrics, .divider, .settings, .close], "补格: \(tag)、没连统计账号时中间不留空")
        expectEqual(row(slots, all), [.favorite, .toggleLyrics, .divider, .lastfm, .settings, .close], "补格: \(tag)、连上账号后照旧在原位")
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
                "补格: 「拷贝当前歌词」在前奏里没有字,画不出时仍占一格,旁边的键不来回挪")
    // 空格不算「那一头没有键」:从左往右 设置 · 喜欢 · 空 │ 关闭,喜欢用不了时分隔线左边还有「设置」。
    expectEqual(row(NotchQuickSlots.fromStored([["close", "divider", "", "favorite", "settings"]], legacy: nil), noAccount), [.settings, nil, .divider, .close],
                "补格: 隔着空格左边还有键,分隔线留着")
    expectEqual(row(NotchQuickSlots.fromStored([["close", "divider", "", "favorite", "divider", "settings"]], legacy: nil), noAccount),
                [.settings, .divider, nil, .close], "补格: 两条分隔线之间只剩空格,收掉一条")
    expectEqual(row(NotchQuickSlots.fromStored([["favorite", "", "divider", "settings"]], legacy: nil), noAccount), [.settings, nil],
                "补格: 右端只剩空格,落单的分隔线也收掉")
    // 第一句出来前后(「拷贝当前歌词」没字、有字),别的键和分隔线都在原来的格子里。
    for stored in [["close", "divider", "favorite", "copy-line", "settings"], ["close", "divider", "favorite", "copy-line", "divider", "settings"],
                   ["close", "divider", "copy-line", "favorite", "divider", "settings"], ["favorite", "copy-line", "divider", "settings"]] {
        let slots = NotchQuickSlots.fromStored([stored], legacy: nil)
        func cells(_ gap: Bool) -> [Int: NotchQuickAction] {
            var out: [Int: NotchQuickAction] = [:]
            let drawn = slots.visibleCells(0, visibleSlots: 16) { noAccount($0) && !(gap && $0 == .copyLine) }
            for (i, cell) in drawn.reversed().enumerated() { if let action = cell.action, action != .copyLine { out[i] = action } }
            return out
        }
        expectEqual(cells(true), cells(false), "补格: 第一句出来前后别的键不挪(\(stored.joined(separator: " ")))")
    }
}

private func checkLyricListEdges() {
    let p = NotchExpandedMetrics.lyricListPlacement(height: 115, secondaryRow: false)
    let base = Fade(topClear: p.topClear, topOpaque: p.topOpaque, bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear)
    func fade(_ lines: [(CGFloat, CGFloat, Bool)]) -> Fade {
        NotchExpandedMetrics.lyricListFade(base, height: 115, lines: lines.map { TextLine(top: $0.0, bottom: $0.1, isCurrent: $0.2) })
    }
    func clear(_ f: Fade) -> [CGFloat] { [f.topClear, f.topOpaque, f.bottomOpaque, f.bottomClear].map { ($0 * 115 * 10).rounded() / 10 } }
    // 115pt 放下七行（含一行大字），余下 1pt 上下平分。
    let whole = (-1...7).map { (i: Int) -> (CGFloat, CGFloat, Bool) in
        let top = 0.5 + CGFloat(i) * 16 + (i > 3 ? 2 : 0)
        return (top, top + (i == 3 ? 15 : 13), i == 3)
    }
    expectEqual(fade(whole), base, "列表边缘: 每句一行时跟原来的渐隐逐值相同")
    // 有句子折行:顶上那一行只露下半截,底下那一行只露上半截。
    let wrapped: [(CGFloat, CGFloat, Bool)] = [(-10, 6, false), (8, 24, false), (31, 47, true), (49, 65, true), (72, 88, false), (105, 121, false)]
    expectEqual(clear(fade(wrapped)), [6, 7.5, 103.5, 105], "列表边缘: 露不全的那两行整行淡掉,挨着的整行不动")
    expectEqual(clear(fade([(-1, 15, false), (22, 38, true), (45, 61, false), (100, 116.5, false)])), clear(base),
                "列表边缘: 行框只差一两点(字形没被切)不算露不全")
    // 上下两行紧挨着时,渐隐压到一点宽,不吃进看得全的那行。
    expectEqual(clear(fade([(20, 36, true), (90, 106, false), (106, 122, false)])), [0.5, 2, 105, 106], "列表边缘: 紧挨着的两行之间只留一点过渡")
    // 当前句再长也不藏;整格只剩露不全的行时不动。
    expectEqual(clear(fade([(-20, -4, true), (-4, 12, true), (12, 28, true), (108, 124, true)])), clear(base), "列表边缘: 当前句露不全也不藏")
    expectEqual(clear(fade([(-10, 60, false), (62, 130, false)])), clear(base), "列表边缘: 一整行都放不下时照旧,不整格变空")
    expectEqual(NotchExpandedMetrics.lyricListFade(base, height: 0, lines: []), base, "列表边缘: 还没量到高度时不算")
}

/// 展开着多行歌词时,瞬态横幅只占最下面一行。
private func checkLyricListBanner() {
    let tolerance: CGFloat = 2
    var wrong: [String] = []
    // 行数 × 格子按不按带小字留高 × 这首歌有没有小字(格子没留而歌里有的组合不存在)。
    for count in M.lyricListLineCounts {
        for (cell, song) in [(false, false), (true, true), (true, false)] {
            let height = M.lyricListHeight(lineCount: count, secondaryRow: cell)
            let pitch = M.lyricListPitch(secondaryRow: song), rowHeight = pitch - M.lyricListLineSpacing
            let place = M.lyricListPlacement(height: height, secondaryRow: song)
            let base = Fade(topClear: place.topClear, topOpaque: place.topOpaque, bottomOpaque: place.bottomOpaque, bottomClear: place.bottomClear)
            let banner = M.lyricListBannerRow(height: height, secondaryRow: song)
            let preview = M.lyricListPitch(secondaryRow: song, preview: true)
            let rows = 1 + Int((height - pitch) / preview + 1e-6)
            let margin = (height - pitch - CGFloat(rows - 1) * preview) / 2
            let middle = (rows - 1) / 2
            // 每句的正文、小字各算一行字，只有中间一行是大字。
            func lines(_ i: Int) -> [TextLine] {
                let top = margin + CGFloat(i) * preview + (i > middle ? pitch - preview : 0)
                let main = TextLine(top: top, bottom: top + (i == middle ? 15 : 13), isCurrent: i == middle)
                return song ? [main, TextLine(top: main.bottom + 3, bottom: main.bottom + 16, isCurrent: i == middle)] : [main]
            }
            let fade = M.lyricListFade(base, height: height, lines: (-1...rows).flatMap(lines), cover: banner.cover)
            let clear = fade.bottomClear * height, opaque = fade.bottomOpaque * height
            let lastTop = lines(rows - 1)[0].top
            let tag = "\(count) 行 小字 \(cell)/\(song)"
            if lines(rows - 1).contains(where: { $0.top < clear - 0.01 }) { wrong.append(tag + ": 最下面那句没让干净") }
            if (0..<(rows - 1)).flatMap(lines).contains(where: { $0.bottom > opaque + 0.01 }) { wrong.append(tag + ": 上面的行被淡到") }
            if height - banner.cover < lastTop - 0.01 || banner.bottomInset < margin - 0.01 || banner.rowHeight < 16 || banner.cover > margin + preview + 0.01 { wrong.append(tag + ": 横幅没落在最下面那一行") }
            if fade.topClear != base.topClear || fade.topOpaque != base.topOpaque { wrong.append(tag + ": 上边跟着动了") }
            if banner.cover > height - (margin + CGFloat(middle) * preview + rowHeight) + tolerance { wrong.append(tag + ": 盖到当前句") }
        }
    }
    expectEqual(wrong, [], "多行歌词横幅: 3 / 5 / 7 行、有没有小字都只让出最下面一句,别的行和上边一点不动")

    let p = M.lyricListPlacement(height: 115, secondaryRow: false)
    let base = Fade(topClear: p.topClear, topOpaque: p.topOpaque, bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear)
    func covered(_ lines: [(CGFloat, CGFloat, Bool)], _ cover: CGFloat) -> [CGFloat] {
        let f = M.lyricListFade(base, height: 115, lines: lines.map { TextLine(top: $0.0, bottom: $0.1, isCurrent: $0.2) }, cover: cover)
        return [f.bottomOpaque, f.bottomClear].map { ($0 * 115 * 10).rounded() / 10 }
    }
    // 折行的句子对不齐:跨在边上的那一行字整行藏,不露半截;当前句折下来的也一样。
    // 读音逐字标在字下面，间距紧凑时只藏最下面一句。
    let tall = M.lyricListHeight(lineCount: 7, secondaryRow: true), ruby = M.lyricListBannerRow(height: tall, secondaryRow: true)
    let rubyLines = (0..<8).flatMap { (i: Int) -> [TextLine] in
        let top = tall - 3 - 29 - CGFloat(7 - i) * 32
        return [TextLine(top: top, bottom: top + 16, isCurrent: i == 3), TextLine(top: top + 16, bottom: top + 29, isCurrent: i == 3)]
    }
    let rubyFade = M.lyricListFade(Fade(topClear: 0, topOpaque: 0.01, bottomOpaque: 0.99, bottomClear: 1), height: tall, lines: rubyLines, cover: ruby.cover)
    expectEqual(rubyLines.filter { $0.bottom > rubyFade.bottomOpaque * tall + 0.01 }.count, 2, "多行歌词横幅: 读音贴着字排、行矮时也只藏一句")
    expectEqual(covered([(46, 62, true), (69, 85, false), (87, 103, false)], 23), [85.5, 87], "多行歌词横幅: 跨在边上的那行字整行藏")
    expectEqual(covered([(46, 62, true), (64, 80, true), (82, 98, true)], 23), [80.5, 82], "多行歌词横幅: 当前句折下来压到横幅的那一行也藏")
    expectEqual(M.lyricListFade(base, height: 115, lines: [], cover: 0), base, "多行歌词横幅: 没有横幅时逐值不变")
    expectEqual(M.lyricListBannerRow(height: 0, secondaryRow: true).cover, 0, "多行歌词横幅: 还没量到高度时不让")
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
    // ---- 多行歌词的横幅 ----
    let expandedList = app("UI/NotchExpandedLyricList.swift")
    let coverHook = sourceBody("var bottomCover: CGFloat = 0 {", in: list)
    expectEqual([sourceHas(expandedList, "bottomCover: feed.bannerShowing ? bannerRow(height: proxy.size.height).cover : 0,"),
                 sourceHas(expandedList, "NotchTransientCenter.shared.$banner.map { $0 != nil }.removeDuplicates()"),
                 sourceHas(expandedList, "NotchTransientBannerLayer(tint: bannerTint,") && sourceHas(expandedList, ".allowsHitTesting(false)"),
                 sourceHas(coverHook, "fitFadeToLines(rowSpec,") && !coverHook.contains("relayout("),
                 sourceCount(list, "bounds.contains(point), !isCovered(point)") == 2],
                [true, true, true, true, true],
                "多行歌词横幅: 列表照画、只重定渐隐不重排,横幅画在最下面一行、不吃点击,盖住的那一行点不到")
    // ---- 偏移提示 ----
    let banner = sourceBody("private static func showOffsetBanner(", in: app("Settings/LyrimuseActionRunner.swift"))
    expectEqual(banner.contains("AppSettings.signedSeconds(ms: offsetMs)") && !banner.contains("String(format:"), true,
                "偏移提示: 跟读数同一份写法")
    expectEqual(sourceHas(sourceBody("static func formattedSeconds(ms: Int) -> String {", in: settings), "String(format: \"%.2f\", Double(ms) / 1000)"), true,
                "偏移提示: 那份写法留到百分之一秒,步长 0.05 秒不丢")
}
