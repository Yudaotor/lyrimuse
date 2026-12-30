import AppKit
import LyrimuseCore
import SwiftUI

/// 广告期间的展开卡:「广告中」、第几条、「跳过广告」写在头部左边,歌词那一格不留,卡片矮一行;关着快捷操作时没有头部,照旧用歌词那一格。
/// 见 05 章决策 231。没展开的窄卡放不下时怎么收见 05 章决策 233。
@MainActor
func runNotchAdHeaderTests() {
    func layout(ad: Bool, expanded: Bool, actions: Bool = true, list: CGFloat = 0, rows: Int = 1, rowHeight: CGFloat = 39,
                nextLine: Bool = false, controls: Bool = true) -> NotchCardLayout {
        NotchCardLayout(
            metrics: .init(cardPadding: 10, contentInset: 16, collapsedEarWidth: 34, milestonePanelHeight: 76, trackDropHeight: 26, progressLineStrip: 4),
            isCollapsed: false, isExpanded: expanded, notchWidth: 179, contentTopInset: 32, steadyCardWidth: 252, expandedCardWidth: 482,
            lyricRowHeight: rowHeight, expandedLyricListHeight: list, hasTrack: true, isAdBreak: ad, hasMilestone: false, hasTrackDrop: false,
            transientBannerActive: false, showsProgressLine: false, progressLineStyle: .bottom, showsLyrics: true, trackHasLyricPreview: !ad,
            trackHasScrubber: true, expandedShowsNextLine: nextLine, expandedShowsControls: controls, trackInfoShowsArtwork: false,
            trackInfoShowsTitle: true, trackInfoShowsArtist: true, trackInfoShowsAlbum: true, expandedShowsQuickActions: actions,
            expandedQuickActionRows: rows)
    }
    // 顶行 32 + 头部(22 + 上 12 + 下 14)+ 进度条 24 + 控制键 35。
    expectEqual(layout(ad: true, expanded: true).cardHeight, 139, "广告卡: 头部下面直接是进度条,没有单独那一行")
    expectEqual(layout(ad: true, expanded: true, list: 115).cardHeight, 139, "广告卡: 开着多行歌词也一样")
    expectEqual(layout(ad: true, expanded: true, actions: false).cardHeight, 32 + 39 + 59, "广告卡: 关着快捷操作时没有头部,状态文字留在歌词那一格")
    expectEqual([layout(ad: true, expanded: true).adStatusInHeader, layout(ad: true, expanded: true, actions: false).adStatusInHeader,
                 layout(ad: false, expanded: true).adStatusInHeader], [true, false, false], "广告卡: 什么时候写进头部")
    expectEqual(layout(ad: true, expanded: false).cardHeight, 71, "广告卡: 没展开时照旧是顶行加歌词那一行")
    expectEqual([layout(ad: false, expanded: true).expandedLyricCellHeight, layout(ad: false, expanded: true, list: 115).expandedLyricCellHeight,
                 layout(ad: true, expanded: true).expandedLyricCellHeight], [39, 115, 0], "广告卡: 歌词那一格多高,放歌时不变")
    // 窗口按最大形态开,每一种排法都放得进。
    var overflow: [String] = []
    for rows in [1, 2] { for list in [CGFloat(0), 69, 115] { for next in [true, false] { for controls in [true, false] { for actions in [true, false] {
        let l = layout(ad: true, expanded: true, actions: actions, list: list, rows: rows, rowHeight: 26, nextLine: next, controls: controls)
        if l.cardHeight > l.contentTopInset + max(l.lyricRowHeight, l.expandedLyricListHeight) + l.expandedExtraHeightMax {
            overflow.append("\(rows)/\(list)/\(next)/\(controls)/\(actions)")
        }
    } } } } }
    expectEqual(overflow, [], "广告卡: 每种排法都不超出窗口给展开卡留的高度")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func ui(_ n: String) -> String { (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/" + n), encoding: .utf8)) ?? "" }
    let card = notchCardSource(ui)
    let header = sourceBody("var trackInfoHeader: some View {", in: card)
    expectEqual(sourceHas(header, "if controller.adStatusInHeader {\nadHeaderStatus\n} else {\ntrackInfoArtwork\ntrackInfoTextStack\n}\ntrackInfoQuickActions"), true,
                "广告卡: 头部左边换成广告状态,右边那排键照旧")
    let status = sourceBody("var adHeaderStatus: some View {", in: card)
    expectEqual(sourceHas(status, "NotchTransientHost(tint: accentOrWhite, inset: 0, compact: true)"), true,
                "广告卡: 歌词那一格不在时横幅盖在头部左边(跳过的结果要有地方说),不挡右边的键")
    expectEqual(sourceCount(status, "adHeaderRow("), 3, "广告卡: 放不下时先去掉第几条,再把跳过键收成图标")
    expectEqual(sourceHas(sourceBody("private var scrubberShowsAdRemaining: Bool {", in: card), "controller.expandedShowsScrubber && playback.adCountdown == .track"), true,
                "广告卡: 进度条上就是这条广告的剩余时间时才省掉文字那份;跟下一首歌共用身份的广告照写")

    // MARK: 没展开的窄卡(05 章决策 233)
    // 按真实译文量宽排一遍,每一档的宽就是那几段文字的宽。间距照 `adStatusText`(6)、胶囊照 `NotchPillButton`(图标 13、间距 4、两边各 9)。
    func width(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width)
    }
    func row(_ language: ReviewLanguage, clock: String?, canSkip: Bool, room: CGFloat) -> (shown: String?, frames: [String: CGRect]) {
        let pill = width(language.text("跳过广告"), 11, .semibold) + 13 + 4 + 18
        let frames = slabFrames(CGSize(width: room, height: 39), NotchAdStatusRow(hasRemaining: clock != nil, canSkip: canSkip) { density in
            let title = density.showsTitle(hasRemaining: clock != nil)
            let remaining = clock.map { (title ? "· " : "") + (density.showsRemainingWord ? String(format: language.text("还剩 %@"), $0) : $0) }
            let parts = [title ? width(language.text("广告中"), 13, .semibold) : nil, density.showsSlot ? width("· 1/2", 13, .medium) : nil,
                         remaining.map { width($0, 13, .medium) }].compactMap { $0 }
            Slab("slab-\(density)", parts.reduce(0, +) + 6 * CGFloat(parts.count - 1), 16)
        } skip: { density in
            Slab(density.skipIsIcon ? "slab-icon" : "slab-pill", density.skipIsIcon ? 22 : pill, 22)
        })
        return (NotchAdStatusDensity.allCases.map { "\($0)" }.first { frames[$0] != nil }, frames)
    }
    let languages = reviewLanguages(root)
    let room: CGFloat = 252 - 20   // 默认卡片宽去掉两边内边距
    var cut: [String] = []
    for language in languages { for clock in ["0:21", "12:21", "125:30"] { for canSkip in [true, false] {
        let f = row(language, clock: clock, canSkip: canSkip, room: room)
        let inside = f.frames.values.allSatisfy { $0.minX >= -0.5 && $0.maxX <= room + 0.5 }
        if f.shown == nil || !inside || (f.frames["pill"] != nil) != canSkip || f.frames["icon"] != nil {
            cut.append("\(language.name) \(clock) \(canSkip)")
        }
    } } }
    expectEqual(cut, [], "广告窄卡: 默认宽度下每种语言的剩余时间(1 小时以上也算)和「跳过广告」都写全")
    func shown(_ name: String, _ clock: String?, _ canSkip: Bool = true, room: CGFloat = room) -> String? {
        languages.first { $0.name == name }.flatMap { row($0, clock: clock, canSkip: canSkip, room: room).shown }
    }
    expectEqual([shown("zh-hans", "0:21"), shown("zh-hans", "125:30"), shown("ru", "0:21"), shown("zh-hans", "0:21", false), shown("ru", "125:30", false)],
                ["withoutSlot", "withoutSlot", "clockOnly", "full", "full"], "广告窄卡: 先不写第几条,再不写「广告中」,再只留时间;不能跳过的写全")
    expectEqual([shown("de", "0:21", room: 190), shown("de", nil), shown("de", nil, room: 190)], ["skipIcon", "withoutSlot", "skipIcon"],
                "广告窄卡: 开着封面只剩 190 时才收成图标;拿不到剩余时间时一直写「广告中」")
    expectEqual(NotchAdStatusDensity.allCases.filter { !$0.showsTitle(hasRemaining: false) }.count, 0, "广告窄卡: 拿不到剩余时间时「广告中」不收")

    let column = sourceBody("private func adStatusColumn(showsRemaining: Bool) -> some View", in: card)
    expectEqual(sourceHas(column, "NotchAdStatusRow(hasRemaining: hasRemaining, canSkip: playback.canSkipAd)")
                && sourceHas(column, "showsTitle: density.showsTitle(hasRemaining: hasRemaining), showsSlot: density.showsSlot, showsRemaining: hasRemaining, showsRemainingWord: density.showsRemainingWord")
                && sourceHas(column, "if density.skipIsIcon { adSkipIconButton } else { adSkipButton }"), true, "广告窄卡(契约): 按那几档画")
    expectEqual(sourceHas(sourceBody("private func adStatusText(", in: card), ".font(playback.mainDetailFont) .monospacedDigit()"), true,
                "广告窄卡(契约): 倒计时数字等宽,不在两档之间来回跳")
}
