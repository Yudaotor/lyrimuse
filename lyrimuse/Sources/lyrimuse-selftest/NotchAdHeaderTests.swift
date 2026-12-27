import Foundation
import LyrimuseCore

/// 广告期间的展开卡:「广告中」、第几条、「跳过广告」写在头部左边,歌词那一格不留,卡片矮一行;关着快捷操作时没有头部,照旧用歌词那一格。
/// 见 05 章决策 231。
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
}
