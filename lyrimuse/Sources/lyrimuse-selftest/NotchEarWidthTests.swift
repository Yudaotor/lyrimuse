import AppKit
import CoreGraphics
import Foundation
import LyrimuseCore

/// 灵动岛左右耳宽度:两只耳朵恒等宽(05 章决策 171,取代决策 160 的「两耳等宽」开关)。偏移 0 时的卡片几何跟原公式逐数值
/// 一致的守卫;Core 里仍留着的偏心几何(卡片布局、命中、进度线、出场)各自算得对;开关、左右耳各自的宽度和它们的入口都已删掉。
func runNotchEarWidthTests() {
    checkNotchSizes()
    let metrics = NotchCardLayout.Metrics(cardPadding: 10, contentInset: 16, collapsedEarWidth: 34, milestonePanelHeight: 76,
                                          trackDropHeight: 26, progressLineStrip: 4)
    func layout(notch: CGFloat = 179, steady: CGFloat, expanded: CGFloat, offset: CGFloat = 0,
                collapsed: Bool = false, isExpanded: Bool = false, topRowLyrics: CGFloat = 0) -> NotchCardLayout {
        NotchCardLayout(
            metrics: metrics, isCollapsed: collapsed, isExpanded: isExpanded, notchWidth: notch, contentTopInset: 32,
            steadyCardWidth: steady, expandedCardWidth: expanded, lyricRowHeight: 44, expandedLyricListHeight: 0,
            hasTrack: true, isAdBreak: false, hasMilestone: false, hasTrackDrop: false, transientBannerActive: false,
            showsProgressLine: false, progressLineStyle: .bottom, showsLyrics: false, trackHasLyricPreview: true,
            trackHasScrubber: true, expandedShowsNextLine: true, expandedShowsControls: true, trackInfoShowsArtwork: false,
            trackInfoShowsTitle: false, trackInfoShowsArtist: false, trackInfoShowsAlbum: false, expandedShowsQuickActions: false,
            topRowLyricsWidth: topRowLyrics, steadyOffset: offset)
    }

    // MARK: 两耳等宽:跟原公式逐数值一致

    // 原公式照抄一份当参照:收起宽 min(稳态, 空当 + 2 × 收起耳宽 + 2 × 内边距),耳宽 (卡宽 − 空当 − 2 × 内边距) / 2,
    // 刘海在卡片正中,横扫判据按同一个中心,出场裁剪以卡片中心为锚。
    var linkedMismatches: [String] = []
    for notch in [0, 179, 179.25, 186.5] as [CGFloat] {
        for steady in stride(from: 200 as CGFloat, through: 800, by: 7.25) {
            for expanded in [steady, steady + 106.5, 800] {
                let gap = notch > 0 ? notch : NotchCardLayout.collapsedGapWithoutNotch
                let oldCollapsed = min(steady, gap + 2 * 34 + 2 * 10)
                for (collapsed, isExpanded) in [(false, false), (true, false), (false, true)] {
                    let l = layout(notch: notch, steady: steady, expanded: expanded, collapsed: collapsed, isExpanded: isExpanded)
                    let oldWidth = collapsed ? oldCollapsed : (isExpanded ? expanded : steady)
                    if l.cardWidth != oldWidth || l.cardOffset != 0 { linkedMismatches.append("width \(notch)/\(steady)") }
                    let ears = l.earWidths(cardWidth: l.cardWidth, offset: l.cardOffset)
                    let oldEar = max(0, (l.cardWidth - notch - l.topRowPadding * 2) / 2)
                    if ears.left != oldEar || ears.right != oldEar { linkedMismatches.append("ears \(notch)/\(steady)") }
                }
                let hit = NotchHoverHit.Notch(width: notch, bottom: 32)
                let oldLeft = (steady - notch) / 2
                if hit.span(cardWidth: steady) != oldLeft...(oldLeft + notch) { linkedMismatches.append("span \(steady)") }
                for x in [-20, 0, steady / 2, steady + 9] as [CGFloat] {
                    for rightward in [true, false] {
                        let old = rightward ? x > expanded / 2 + steady / 2 + 8 : x < expanded / 2 - steady / 2 - 8
                        if NotchHoverHit.sweptPastSteadyCard(rightward: rightward, x: x, cardWidth: expanded, steadyWidth: steady)
                            != old { linkedMismatches.append("sweep \(steady)/\(x)") }
                    }
                }
                for fraction in [0.12, 0.4, 1] as [CGFloat] {
                    let span = NotchReveal.visibleSpan(cardWidth: steady, widthFraction: fraction,
                                                       startFraction: notch / steady, notchOffset: 0)
                    if span.minX != steady / 2 - steady * fraction / 2 { linkedMismatches.append("reveal \(steady)") }
                }
                let path = NotchEarProgressPath(width: steady, height: 32, notchWidth: notch, notchHeight: 32, shoulder: 4,
                                                cardCornerRadius: 8, inset: 1.25)
                let centered = NotchEarProgressPath(width: steady, height: 32, notchWidth: notch, notchHeight: 32, shoulder: 4,
                                                    cardCornerRadius: 8, inset: 1.25, notchCenterX: steady / 2)
                if path != centered { linkedMismatches.append("progress \(steady)") }
            }
        }
    }
    expectEqual(linkedMismatches, [],
                "两耳等宽(守卫): 偏移 0 时卡片宽、收起宽、耳宽、展开宽、刘海位置、横扫判据、出场裁剪、进度线跟原公式逐数值一致")

    // MARK: Core 仍留着的偏心几何(App 恒传偏移 0,刘海 179)

    let steadySpan = NotchEarSpan(left: 200, right: 41.5)
    let cardWidth = steadySpan.cardWidth(notchWidth: 179)
    expectEqual([cardWidth, steadySpan.offset], [420.5, -79.25], "偏心几何: 卡片 = 刘海 + 两侧,中心往左偏 79.25")
    let expanded: CGFloat = 579
    let steadyLayout = layout(steady: cardWidth, expanded: expanded, offset: steadySpan.offset)
    let collapsedLayout = layout(steady: cardWidth, expanded: expanded, offset: steadySpan.offset, collapsed: true)
    let expandedLayout = layout(steady: cardWidth, expanded: expanded, offset: steadySpan.offset, isExpanded: true)
    expectEqual([steadyLayout.cardWidth, steadyLayout.cardOffset], [420.5, -79.25], "偏心几何: 稳态偏心")
    expectEqual([collapsedLayout.cardWidth, collapsedLayout.cardOffset], [264.5, -1.25],
                "偏心几何: 收起每侧 min(稳态外露宽, 44):左 44、右 41.5")
    expectEqual([expandedLayout.cardWidth, expandedLayout.cardOffset], [579, 0], "偏心几何: 展开以刘海为中心")
    let ears = steadyLayout.earWidths(cardWidth: 420.5, offset: -79.25)
    expectEqual([ears.left, ears.right], [190, 31.5], "偏心几何: 左耳 = 外露宽 200 − 内边距、右耳 41.5 − 内边距")
    expectEqual(steadySpan, NotchEarSpan.of(cardWidth: 420.5, offset: -79.25, notchWidth: 179), "偏心几何: 宽和偏移换回两侧")
    expectEqual(NotchEarWidths.collapsed(NotchEarSpan(left: 30, right: 200), notchWidth: 0, collapsedEarWidth: 34, cardPadding: 10),
                NotchEarSpan(left: 30, right: 134), "偏心几何(无刘海屏): 收起仍按 180 空当,每侧从中线量最多 90 + 44")

    // MARK: 命中、横扫、进度线、出场跟着偏移

    let hit = NotchHoverHit.Notch(width: 179, bottom: 32, offset: -79.25)
    expectEqual(hit.span(cardWidth: 420.5), 200...379, "偏心几何: 刘海在卡片里从左外露宽 200 处开始")
    expectEqual([NotchHoverHit.region(point: CGPoint(x: 210, y: 34), cardWidth: 420.5, cardHeight: 32, passThroughBelow: nil,
                                      notch: hit),
                 NotchHoverHit.region(point: CGPoint(x: 190, y: 34), cardWidth: 420.5, cardHeight: 32, passThroughBelow: nil,
                                      notch: hit)],
                [.card, .outside], "偏心几何: 刘海正下方那一条跟着刘海走,卡片正中下方(刘海外)不算")
    expectEqual([NotchHoverHit.crossesNotch(from: CGPoint(x: 195, y: 10), to: CGPoint(x: 385, y: 10), cardWidth: 420.5, notch: hit),
                 NotchHoverHit.crossesNotch(from: CGPoint(x: 160, y: 10), to: CGPoint(x: 260, y: 10), cardWidth: 420.5, notch: hit)],
                [true, false], "偏心几何: 过刘海判据按偏心后的刘海位置")
    // 展开卡 579 以刘海为中心,稳态卡片 420.5 往左偏 79.25:在展开卡里稳态卡片占 [0, 420.5]。
    expectEqual([NotchHoverHit.sweptPastSteadyCard(rightward: true, x: 430, cardWidth: 579, steadyWidth: 420.5, offset: 0,
                                                  steadyOffset: -79.25),
                 NotchHoverHit.sweptPastSteadyCard(rightward: true, x: 425, cardWidth: 579, steadyWidth: 420.5, offset: 0,
                                                  steadyOffset: -79.25),
                 NotchHoverHit.sweptPastSteadyCard(rightward: false, x: -9, cardWidth: 579, steadyWidth: 420.5, offset: 0,
                                                  steadyOffset: -79.25),
                 NotchHoverHit.sweptPastSteadyCard(rightward: false, x: 1, cardWidth: 579, steadyWidth: 420.5, offset: 0,
                                                  steadyOffset: -79.25)],
                [true, false, true, false], "偏心几何: 横扫判据按稳态卡片偏心后的两条外沿")
    let leftHalf = NotchEarProgressPath(width: 420.5, height: 32, notchWidth: 179, notchHeight: 32, shoulder: 4,
                                        cardCornerRadius: 8, inset: 1.25, notchCenterX: 420.5 / 2 + 79.25)
    let rightHalf = NotchEarProgressPath(width: 420.5, height: 32, notchWidth: 179, notchHeight: 32, shoulder: 4,
                                         cardCornerRadius: 8, inset: 1.25, notchCenterX: 420.5 / 2 - 79.25)
    expectEqual([leftHalf.endX, rightHalf.endX], [200, 41.5], "偏心几何: 进度线两半各自停在刘海左右沿(右半在镜像坐标里)")
    let revealed = NotchEarProgressPath(width: 420.5, height: 76, notchWidth: 179, notchHeight: 32, shoulder: 4,
                                        cardCornerRadius: 8, inset: 1.25, notchCenterX: 289.5)
    expectEqual(revealed.endX, 289.5, "偏心几何: 底边露出刘海时两半在刘海中心下面接上")
    let startFraction = NotchReveal.startWidthFraction(notchWidth: 179, cardWidth: 420.5)
    let revealStart = NotchReveal.visibleSpan(cardWidth: 420.5, widthFraction: startFraction, startFraction: startFraction,
                                              notchOffset: -79.25)
    let revealMid = NotchReveal.visibleSpan(cardWidth: 420.5, widthFraction: (1 + startFraction) / 2,
                                            startFraction: startFraction, notchOffset: -79.25)
    let revealEnd = NotchReveal.visibleSpan(cardWidth: 420.5, widthFraction: 1, startFraction: startFraction, notchOffset: -79.25)
    func rounded(_ values: [CGFloat]) -> [CGFloat] { values.map { ($0 * 1000).rounded() / 1000 } }
    expectEqual(rounded([revealStart.minX, revealStart.width, revealMid.minX, revealMid.minX + revealMid.width,
                         revealEnd.minX, revealEnd.width]),
                [200, 179, 100, 399.75, 0, 420.5],
                "偏心几何: 出场从刘海那一段撑开,两条外沿按同一进度各自走到卡片两侧")

    // MARK: 无刘海屏的顶行歌词

    let topRowLayout = layout(notch: 0, steady: 330, expanded: 482, offset: -110, topRowLyrics: 254)
    let topRowEars = topRowLayout.earWidths(cardWidth: 330, offset: -110)
    expectEqual([topRowEars.left, topRowEars.right], [28, 28], "偏心几何(无刘海屏): 画顶行歌词时两只耳朵等宽,歌词在卡片正中")

    // MARK: 深链:开关和两侧宽度的参数不再认

    func link(_ string: String) -> LyrimuseDeepLink? {
        URL(string: string).flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") }
    }
    expectEqual([link("lyrimuse://debug/notch-behavior?ear-widths=split"), link("lyrimuse://debug/notch-behavior?left-width=200"),
                 link("lyrimuse://debug/notch-behavior?right-width=120")],
                [nil, nil, nil], "恒等宽(深链): ear-widths / left-width / right-width 不再是参数,只带它们的链接不认")

    // MARK: App 接线(契约)

    func app(_ path: String) -> String {
        (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
    }
    let controller = app("UI/NotchLyricsWindowController.swift"), root = app("UI/NotchWindowRoot.swift")
    let view = app("UI/NotchLyricsView.swift"), topRowView = app("UI/NotchLyricsView+TopRow.swift")
    let chrome = app("UI/NotchChromeSource.swift"), stage = app("UI/NotchEditorStage.swift")
    let settings = app("Settings/AppSettings.swift"), rows = app("UI/NotchSettingsRows.swift")
    let progress = app("UI/NotchProgressLine.swift"), reveal = app("UI/NotchRevealShape.swift")
    let drawer = app("SettingsView.swift"), panel = app("MenuBar/MenuBarPanelQuickSettings.swift")
    let deepLinks = app("Settings/DebugDeepLinks.swift"), search = app("Settings/SettingsSearch.swift")
    let telemetry = app("Settings/AppSettings+Telemetry.swift"), preview = app("UI/NotchPreviewChrome.swift")
    let recompute = sourceBody("private func recomputeGeometry(animate: Bool)", in: controller)
    func code(_ text: String) -> String {
        strippingCommentLines(text)
    }
    let removed = ["notchEarWidthsLinked", "earWidthsLinked", "notchLeftEarWidth", "notchRightEarWidth", "setEarWidthsLinked", "commitEarWidths",
                   "splitSteady", "earWidthsReadout", "earUsableRange", "NotchEarWidthsLinkedRow", "NotchEarWidthRow",
                   "includesWidthRows", "steadyCardOffset", "splitTopRowLyricsWidth", "earDragStart"]
    let settingsCode = code(settings)
    let leftovers = removed.flatMap { name in
        [("AppSettings", settingsCode), ("控制器", controller), ("编辑台", stage), ("浮层行", rows), ("抽屉", drawer),
         ("快捷面板", panel), ("深链", deepLinks), ("搜索门", search), ("遥测", telemetry), ("替身 chrome", preview),
         ("chrome 协议", chrome)]
            .filter { sourceBytes($0.1, contain: name) }.map { "\($0.0):\(name)" }
    }
    expectEqual(leftovers, [], "恒等宽(契约): 开关、左右耳各自的宽度、拖柄、分开时的读数和它们的入口都不在了")
    expectEqual(sourceHas(recompute, "let placement = lyricsPlacement.presentation(currentLineInEar: currentLineInEar)")
                && sourceHas(recompute, "height: placement == .topRow ? requestedTopRowHeight : requestedHeight,")
                && sourceHas(recompute, "if placement == .topRow {\nlet fit = NotchTopRowLyrics.fit(\nsteadyWidth: steadyWidth,")
                && sourceHas(recompute, "let newExpanded = NotchWidthBounds.expandedWidth("),
                true, "恒等宽(契约): 真窗口只走等宽那一条路,展开宽按「展开 ≥ 稳态」")
    expectEqual(sourceHas(chrome, "topRowLyricsWidth: topRowLyricsWidth, centeredControls: centeredControls, quickEditHintHeight: quickEditHintHeight, islandEarGap: island.earGap)")
                && !chrome.contains("steadyOffset:")
                && sourceHas(chrome, "func isEarAtMinimumWidth(_ side: NotchEqualizerEar) -> Bool { isCardAtMinimumWidth }"),
                true, "恒等宽(契约): 卡片布局不再传稳态偏移(恒 0),音浪居中判据两只耳朵一起判")
    expectEqual(sourceHas(sourceBody("private struct NotchAllSettingsDrawer: View", in: drawer),
                          "SettingsRowGroup {\nVStack(spacing: 0) {\nwidthRow\nCardDivider()\nexpandedWidthRow\n}"),
                true, "恒等宽(契约): 抽屉「宽度」组只剩宽度、展开宽度两根滑杆")
    expectEqual(sourceHas(settings, "np:notchRightEarWidth 不读也不删"), true,
                "恒等宽(契约): 旧版存下的开关和两侧宽度不读、不改写用户数据")
    _ = (root, view, topRowView, progress, reveal)

    // MARK: 浮层里「标签 + 玻璃下拉」一行放得下(各界面语言)

    // 浮层宽 W 时,一行里 13pt 行名 + 12pt 下拉字能用的宽 = W − 154:卡片两侧各让 10、行内边距 2 × 14、图标列 20、
    // HStack 三处间距 3 × 12、Spacer 至少 12、下拉胶囊自身 38(内边距 2 × 12 + 间距 4 + 箭头 10)。
    // 超过就折行(W = 320 时界线 166,见 05 章决策 159)。
    let catalogData = (try? Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Localization/Localizable.xcstrings"))) ?? Data()
    let catalog = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
    func localized(_ key: String, _ pack: String) -> String {
        if pack == "zh-hans" { return key }
        let units = (catalog[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
        let unit = units.first { $0.key.lowercased() == pack }?.value as? [String: Any]
        return (unit?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
    }
    func textWidth(_ text: String, _ size: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width.rounded(.up)
    }
    func popoverWidth(_ signature: String) -> CGFloat {
        let body = sourceBody(signature, in: rows)
        guard let r = body.range(of: #"width: (\d+)"#, options: .regularExpression) else { return 0 }
        return CGFloat(Double(body[r].dropFirst("width: ".count)) ?? 0)
    }
    let earBudget = popoverWidth("struct NotchEarPopover: View") - 154
    let display = app("UI/NotchModuleDisplay.swift")
    let moduleNames = sourceBody("var displayName: String", in: sourceBody("extension NotchEarModule", in: display))
        .components(separatedBy: "L10n.t(\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
    let moduleCases = sourceBody("enum NotchEarModule: String, Codable, Hashable, CaseIterable", in: settings)
        .components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("case ") }.count
    expectEqual(earBudget == 166 && moduleNames.count == moduleCases && moduleNames.contains("歌词") && moduleNames.contains("当前句") && moduleNames.contains("下一句"), true,
                "左右耳浮层: 读到浮层宽 320、每个模块的名字(\(moduleNames.count) / \(moduleCases))")
    let earOverflow = UILanguage.packs.compactMap { pack -> String? in
        let need = textWidth(localized("显示内容", pack), 13) + moduleNames.map { textWidth(localized($0, pack), 12) }.max()!
        return need > earBudget ? "\(pack) \(Int(need))" : nil
    }
    expectEqual(earOverflow, [], "左右耳浮层: 「显示内容」选最长的模块时各语言都排一行(行名 + 下拉字 ≤ \(Int(earBudget)))")
    // 「显示在」是「行为」浮层三列网格的第一格(05 章决策 178):一格宽 =(浮层宽 − 两侧 10 − 两道 6 间距)/ 3,格内左右各 10。
    // 名字跟下拉排一行放不下时下拉换到名字下面(`SettingsControlCell`),所以只要名字 + ⓘ 排得下一行、下拉自己留得下 40pt 字。
    let behaviorPopover = sourceBody("struct NotchBehaviorPopover: View", in: drawer)
    let behaviorWidth = behaviorPopover.range(of: #"width: (\d+)"#, options: .regularExpression)
        .flatMap { Double(behaviorPopover[$0].dropFirst("width: ".count)) }.map { CGFloat($0) } ?? 0
    let screenBudget = (behaviorWidth - 20 - 12) / 3 - 20
    let screenFixed = ["自动", "跟随当前窗口", "全部屏幕", "已断开的屏幕"].map { textWidth(localized($0, "en"), 12) }.max()!
    expectEqual(screenFixed + 40 <= screenBudget, true, "屏幕那一格: 英文最长的固定选项在一格里不截断")
    let screenTight = UILanguage.packs.filter { 16 + 6 + textWidth(localized("显示在", $0), 12.5) + 20 > screenBudget }
    expectEqual(screenTight, [], "屏幕那一格: 各语言「显示在」+ ⓘ 排得下一行")
    expectEqual(sourceHas(drawer, "NotchScreenSettingsRows(onScreenChange: onScreenChange, asTile: true)"), true,
                "屏幕那一格: 浮层里排在网格里,不另占一行")
    let screenRow = sourceBody("struct NotchScreenSettingsRows: View", in: rows)
    let design = app("Settings/SettingsDesignSystem.swift")
    expectEqual(sourceHas(screenRow, "titleKeepsLine: true") && sourceHas(screenRow, "truncatesTitle: true")
                && sourceHas(design, ".layoutPriority(titleKeepsLine ? 2 : 0)") && sourceHas(design, ".layoutPriority(titleKeepsLine ? 1 : 0)")
                && sourceHas(design, ".fixedSize(horizontal: !truncatesTitle, vertical: true)")
                && sourceHas(design, "height: compact ? 28 : 32,\ntruncatesTitle: truncatesTitle"),
                true, "屏幕浮层(契约): 「显示在」标题先排满一行,屏幕名放不下时下拉里截断")
}

/// 各种刘海尺寸(遥测里出现过的,含 220×38、252×44 两种大刘海)上顶行放得下、不伸出卡片、不压进刘海。见 05 章决策 213。
private func checkNotchSizes() {
    print("\n== 灵动岛:各种刘海尺寸的顶行布局 ==")
    let sizes: [(w: CGFloat, h: CGFloat)] = [(179, 32), (185, 32), (208, 38), (220, 38), (252, 44)]
    let padding: CGFloat = 10, wave: CGFloat = 16 + 5
    func layout(_ size: (w: CGFloat, h: CGFloat), steady: CGFloat, expanded: CGFloat = 482, collapsed: Bool = false,
                isExpanded: Bool = false, topRowLyrics: CGFloat = 0) -> NotchCardLayout {
        NotchCardLayout(
            metrics: .init(cardPadding: padding, contentInset: 16, collapsedEarWidth: NotchEarMetrics.collapsedEarWidth(contentTopInset: size.h),
                           milestonePanelHeight: 76, trackDropHeight: 26, progressLineStrip: 4),
            isCollapsed: collapsed, isExpanded: isExpanded, notchWidth: size.w, contentTopInset: size.h,
            steadyCardWidth: steady, expandedCardWidth: max(steady, expanded), lyricRowHeight: 39, expandedLyricListHeight: 0,
            hasTrack: true, isAdBreak: false, hasMilestone: false, hasTrackDrop: false, transientBannerActive: false,
            showsProgressLine: true, progressLineStyle: .ears, showsLyrics: topRowLyrics == 0, trackHasLyricPreview: true,
            trackHasScrubber: true, expandedShowsNextLine: true, expandedShowsControls: true, trackInfoShowsArtwork: false,
            trackInfoShowsTitle: false, trackInfoShowsArtist: false, trackInfoShowsAlbum: false, expandedShowsQuickActions: false,
            topRowLyricsWidth: topRowLyrics)
    }
    /// 左耳里宽 `content` 的内容画到哪(卡片左沿为 0,刘海左沿为 `padding + ear`):比耳朵宽时往两边各溢出一半,同 SwiftUI 定宽框。
    func span(_ content: CGFloat, ear: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let left = padding - max(0, content + NotchEarMetrics.innerInset - ear) / 2
        return (left, left + content)
    }
    func fits(_ content: CGFloat, ear: CGFloat, h: CGFloat) -> Bool {
        let s = span(content, ear: ear)
        return s.left >= NotchOutline.shoulderRadius(notchHeight: h) && s.right <= padding + ear
    }
    func name(_ size: (w: CGFloat, h: CGFloat)) -> String { "\(Int(size.w))×\(Int(size.h))" }

    // 常见尺寸的取值不许变;44 高的收起耳朵跟着 34pt 的封面加宽。
    expectEqual(sizes.map { NotchEarMetrics.collapsedEarWidth(contentTopInset: $0.h) }, [34, 34, 34, 34, 40], "刘海尺寸: 收起耳宽,38 高及以下 34,44 高 40")
    expectEqual(stride(from: CGFloat(22), through: 38, by: 0.5).allSatisfy { NotchEarMetrics.collapsedEarWidth(contentTopInset: $0) == 34 }, true,
                "刘海尺寸: 顶行 38pt 及以下收起耳宽一律 34")
    expectEqual(sizes.map { NotchEarMetrics.artworkSide(contentTopInset: $0.h) }, [22, 22, 28, 28, 34], "刘海尺寸: 封面边长")
    expectEqual(sizes.map { NotchEarMetrics.appIconSide(contentTopInset: $0.h) }, [26, 26, 32, 32, 38], "刘海尺寸: App 图标边长")

    // 稳态宽 = 刘海 + 两只耳朵 + 内边距(默认:左封面、右音浪),收起宽不超过它,收起的封面整张在耳朵里、留够内边距。
    let defaults = sizes.map { size -> (steady: CGFloat, collapsed: NotchCardLayout) in
        let ear = max(NotchEarMetrics.artworkSide(contentTopInset: size.h), wave) + NotchEarMetrics.innerInset
        let steady = max(252, size.w + 2 * ear + 2 * padding)
        return (steady, layout(size, steady: steady, collapsed: true))
    }
    expectEqual(defaults.map(\.steady), [255, 261, 296, 308, 352], "刘海尺寸: 默认配置的稳态宽")
    expectEqual(defaults.map(\.collapsed.cardWidth), [255, 261, 296, 308, 352], "刘海尺寸: 默认配置的收起宽")
    expectEqual(sizes.map { layout($0, steady: 480, collapsed: true).cardWidth }, [267, 273, 296, 308, 352],
                "刘海尺寸: 稳态调宽时的收起宽 = 刘海 + 两只收起耳朵 + 内边距")
    expectEqual(sizes.filter { size in
        let l = layout(size, steady: 480, collapsed: true)
        return span(NotchEarMetrics.artworkSide(contentTopInset: size.h), ear: l.earWidth(cardWidth: l.cardWidth)).left < padding
    }.map(name), [], "刘海尺寸: 收起的封面装得进耳朵,左边留够内边距")

    // 宽度下限只按音浪留(文字 / 不显示)时耳朵 27pt:收起的封面、没有曲目时的 App 图标、广告喇叭都不许伸出卡片或压进刘海。
    let narrow: CGFloat = wave + NotchEarMetrics.innerInset
    func fitted(_ side: CGFloat, _ perSide: CGFloat = 1, ear: CGFloat, h: CGFloat) -> CGFloat {
        NotchEarMetrics.fittedSide(side, widthPerSide: perSide, earWidth: ear, cardPadding: padding, contentTopInset: h)
    }
    expectEqual(sizes.map { fitted(NotchEarMetrics.appIconSide(contentTopInset: $0.h), ear: narrow, h: $0.h) }, [26, 26, 31.5, 31.5, 30],
                "刘海尺寸: 耳朵 27pt 时 App 图标,32 高放得下不收,38 高收到 31.5,44 高收到 30")
    expectEqual(sizes.map { fitted(NotchEarMetrics.artworkSide(contentTopInset: $0.h), ear: narrow, h: $0.h) }, [22, 22, 28, 28, 30],
                "刘海尺寸: 耳朵 27pt 时收起的封面,44 高收到 30")
    expectEqual(sizes.map { fitted(NotchEarMetrics.appIconSide(contentTopInset: $0.h), ear: 40, h: $0.h) }, [26, 26, 32, 32, 38],
                "刘海尺寸: 耳朵放得下时 App 图标不收")
    // 两耳都不显示又关了音浪:默认稳态宽 252 时耳朵只剩这么宽,图标缩小但完整。
    let bare = sizes.map { size -> CGFloat in
        let steady = max(252, size.w + 2 * NotchEarMetrics.innerInset + 2 * padding)
        return layout(size, steady: steady).earWidth(cardWidth: steady)
    }
    expectEqual(bare, [26.5, 23.5, 12, 6, 6], "刘海尺寸: 两耳不显示又关音浪,默认宽度时一只耳朵的宽")
    expectEqual(zip(sizes, bare).map { fitted(NotchEarMetrics.artworkSide(contentTopInset: $0.h), ear: $1, h: $0.h) }, [22, 22, 16.5, 10.5, 9],
                "刘海尺寸: 两耳不显示又关音浪,收起的封面缩到放得下")
    expectEqual(zip(sizes, bare).map { fitted(NotchEarMetrics.appIconSide(contentTopInset: $0.h), ear: $1, h: $0.h) }, [26, 26, 16.5, 10.5, 9],
                "刘海尺寸: 两耳不显示又关音浪,空闲图标缩到放得下")
    var clipped: [String] = []
    for h in stride(from: CGFloat(24), through: 48, by: 0.5) {
        for ear in stride(from: NotchEarMetrics.innerInset, through: 80, by: 0.5) {
            for (what, side, perSide) in [("封面", NotchEarMetrics.artworkSide(contentTopInset: h), 1), ("图标", NotchEarMetrics.appIconSide(contentTopInset: h), 1),
                                          ("喇叭", NotchEarMetrics.adIconSize(contentTopInset: h), 1.5), ("喇叭加提示", NotchEarMetrics.adIconSize(contentTopInset: h), 2.66)]
                as [(String, CGFloat, CGFloat)] where !fits(fitted(side, perSide, ear: ear, h: h) * perSide, ear: ear, h: h) {
                clipped.append("\(what) 高 \(h) 耳宽 \(ear)")
            }
        }
    }
    expectEqual(clipped.prefix(3).map { $0 }, [], "刘海尺寸: 24～48pt 高、6～80pt 宽的耳朵,图标类内容都不伸出卡片、不压进刘海")

    // 各模块顶在宽度下限时放得下;卡片总宽固定时刘海越宽耳朵越窄;展开默认宽 482 时最宽的「播放控制」照样放得下。
    for size in sizes {
        let modules: [CGFloat] = [48, 39, 39 + wave, NotchEarMetrics.artworkSide(contentTopInset: size.h) + wave, NotchEarMetrics.appIconSide(contentTopInset: size.h) + wave, 36]
        let tight = modules.filter { content in
            let steady = size.w + 2 * (content + NotchEarMetrics.innerInset) + 2 * padding
            return layout(size, steady: steady).earWidth(cardWidth: steady) - NotchEarMetrics.innerInset < content
                || NotchWidthBounds.usableRange(earFloor: Double(steady)).upperBound != 800
        }
        expectEqual(tight, [], "刘海尺寸 \(name(size)): 各模块顶在宽度下限时放得下")
    }
    expectEqual(sizes.map { layout($0, steady: 480).earWidth(cardWidth: 480) }, [140.5, 137.5, 126, 120, 104],
                "刘海尺寸: 稳态宽 480 时一只耳朵的宽(刘海越宽越窄)")
    expectEqual(sizes.map { size in
        let l = layout(size, steady: 255, isExpanded: true)
        return l.earWidth(cardWidth: l.cardWidth)
    }, [135.5, 132.5, 121, 115, 99], "刘海尺寸: 展开 482 时一只耳朵的宽,都放得下播放控制 48 + 6")

    // 「中间」:最窄也给歌词 60pt,左右各 30;两耳、刘海、歌词加起来正好铺满。
    for size in sizes {
        let ear = NotchTopRowLyrics.earWidth(leftContent: NotchEarMetrics.artworkSide(contentTopInset: size.h), rightContent: 16)
        let fit = NotchTopRowLyrics.fit(steadyWidth: 252, earWidth: ear, cardPadding: padding, notchWidth: size.w)
        let l = layout(size, steady: fit.cardWidth, topRowLyrics: fit.lyricWidth)
        expectEqual([fit.lyricWidth, l.earWidth(cardWidth: fit.cardWidth), l.cardHeight], [60, ear, size.h],
                    "刘海尺寸 \(name(size)): 歌词在中间,最窄时左右各 30pt、耳朵放得下封面、卡片不加高")
    }

    // 耳朵进度线:关着歌词行停在刘海左沿,底角不压进刘海。
    for size in sizes {
        let width = layout(size, steady: size.w + 2 * narrow + 2 * padding).cardWidth
        let path = NotchEarProgressPath(width: width, height: size.h, notchWidth: size.w, notchHeight: size.h,
                                        shoulder: NotchOutline.shoulderRadius(notchHeight: size.h),
                                        cardCornerRadius: NotchOutline.proportionalRadius(height: size.h), inset: 1)
        expectEqual([path.endX, path.x + path.cornerRadius < path.endX ? 1 : 0], [narrow + padding, 1],
                    "刘海尺寸 \(name(size)): 耳朵进度线停在刘海左沿")
    }

    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse/UI")
    let chrome = (try? String(contentsOf: ui.appendingPathComponent("NotchChromeSource.swift"), encoding: .utf8)) ?? ""
    let topRow = (try? String(contentsOf: ui.appendingPathComponent("NotchLyricsView+TopRow.swift"), encoding: .utf8)) ?? ""
    let expandedView = (try? String(contentsOf: ui.appendingPathComponent("NotchLyricsView+Expanded.swift"), encoding: .utf8)) ?? ""
    expectEqual([sourceHas(chrome, "collapsedEarWidth: collapsedEarWidth(contentTopInset: contentTopInset)"),
                 sourceHas(chrome, "metrics: NotchMetrics.cardLayout(contentTopInset: contentTopInset)"),
                 sourceHas(chrome, "NotchEarMetrics.fittedSide(side, earWidth: cardLayout.steadySpan.left - padding, cardPadding: padding,"),
                 sourceHas(topRow, "let side = controller.earArtworkSide"), sourceHas(topRow, "let side = controller.idleEarIconSide"),
                 sourceHas(expandedView, "side: controller.idleEarIconSide,"),
                 sourceHas(topRow, "static let widthPerSide: CGFloat = 1.5") && sourceHas(topRow, "static let hintWidthPerSide: CGFloat = 2.66")],
                Array(repeating: true, count: 7), "刘海尺寸(契约): 收起耳宽随顶行高度走,封面、空闲图标、喇叭按耳朵收过再画")
}
