import CoreGraphics
import Foundation
import LyrimuseCore

// 菜单栏面板的格子比屏幕还高时在里面滚:页面坐标和网格坐标的换算、停在边上自动滚、滚动归网格还是「声音」格(Core
// `PanelGridViewport` / `PanelScrollOwner`),和面板那边的接线。见 06 章决策 144。

private typealias L = MenuBarPanelLayout
private typealias V = PanelGridViewport

func checkMenuBarPanelScroll() {
    let grid = PanelGridGeometry.menuBarPanel
    // 卡片两排,下面八排中号,一共 10 排;露出来 600 高。
    let tiles: [L.Tile] = [.overlay, .notch, .menuBar, .lyricsWindow, .lyricsManager, .translation, .romanization, .lockPosition]
    let tall = L(placements: [L.Placement(tile: .nowPlaying, size: .wide, column: 0, row: 0)]
        + tiles.enumerated().map { L.Placement(tile: $1, size: .medium, column: 0, row: $0 + 2) })
    let content = grid.height(rows: tall.rowCount() + 1)
    let fits = V(contentHeight: content, height: content, offset: 0)
    func scrolled(_ offset: CGFloat) -> V { V(contentHeight: content, height: 600, offset: offset) }

    // ---- 1. 露没露全 ----
    expectEqual([fits.overflows, V().overflows, V(contentHeight: 600.4, height: 600).overflows, scrolled(0).overflows],
                [false, false, false, true], "面板滚动区: 露全了、还没量到、差不到半点都不算放不下")
    expectEqual([fits.maxOffset, scrolled(0).maxOffset], [0, content - 600], "面板滚动区: 最多滚到最后一排露出来")

    // ---- 2. 拖动对准的坑位 ----
    let grab = CGSize(width: 20, height: 20)
    func cell(_ page: CGPoint, _ viewport: V, size: L.Size = .medium) -> [Int]? {
        grid.dragCell(base: tall, size: size, page: page, grab: grab, viewport: viewport).map { [$0.column, $0.row] }
    }
    let page = CGPoint(x: 30, y: grid.rowStride * 3 + 25)
    expectEqual([cell(page, fits), cell(page, scrolled(0)), cell(page, scrolled(grid.rowStride * 2))], [[0, 3], [0, 3], [0, 5]],
                "面板滚动区: 滚过两排之后,同一个指针位置对准的坑位往下两排")
    expectEqual(cell(page, scrolled(grid.rowStride * 2 + 10)), [0, 5], "面板滚动区: 没滚到整排时按格子左上角最近的那一排")
    // 底栏压着看不见的格子:拖到那上面是拖出网格,不是对准它们。露得全时照旧按网格下沿认。
    let onFooter = CGPoint(x: 30, y: 600 + V.bleed + 1)
    expectEqual([cell(onFooter, scrolled(0)) == nil, cell(CGPoint(x: 30, y: 600), scrolled(0)) != nil, cell(onFooter, fits) != nil],
                [true, true, true], "面板滚动区: 滚得动时拖到底栏上算拖出网格,放得下时不受影响")
    // 随便滚到哪,拖起来不动就松手都落回原来那一格。
    var astray = 0
    for p in tall.placements {
        for offset in stride(from: CGFloat(0), through: content - 600, by: 7) {
            let frame = grid.frame(p)
            let at = CGPoint(x: frame.minX + grab.width, y: frame.minY + grab.height - offset)
            guard at.y >= 0, at.y <= 600 else { continue }
            if cell(at, scrolled(offset), size: p.size) != [p.column, p.row] { astray += 1 }
        }
    }
    expectEqual(astray, 0, "面板滚动区: 滚到哪儿,按住一格不挪都对准它自己那一格")
    // 拉手:页面坐标换成网格坐标再认。
    let last = tall.placements.last!, lastFrame = grid.frame(last)
    let handle = CGPoint(x: lastFrame.maxX - 5, y: lastFrame.maxY - 5 - 300)
    expectEqual(grid.resizeHandleTile(at: scrolled(300).gridPoint(handle), in: tall, side: 34), last.tile,
                "面板滚动区: 滚过去之后右下角拉手认的还是那一格")

    // ---- 3. 停在边上自动滚 ----
    func step(_ y: CGFloat, _ offset: CGFloat, x: CGFloat = 100) -> CGFloat {
        scrolled(offset).autoscrollStep(pointer: CGPoint(x: x, y: y), width: grid.width)
    }
    expectEqual([step(300, 100), step(V.edgeZone, 100), step(600 - V.edgeZone, 100)], [0, 0, 0], "面板自动滚: 不在边上不滚")
    expectEqual(step(590, 100) > 0 && step(599, 100) > step(570, 100) && step(10, 100) < 0 && step(700, 100) == V.maxStep, true,
                "面板自动滚: 靠下往下、靠上往上,越靠边越快,最快有上限")
    expectEqual([step(599, content - 600), step(1, 0), step(599, 100, x: -5), step(599, 100, x: grid.width + 5)], [0, 0, 0, 0],
                "面板自动滚: 滚到头就停,指针在网格左右外面不滚")
    expectEqual([step(599, content - 602), step(1, 3)], [2, -3], "面板自动滚: 最后一步不冲过头")
    expectEqual(fits.autoscrollStep(pointer: CGPoint(x: 100, y: content - 1), width: grid.width), 0, "面板自动滚: 放得下时不滚")

    // 拖到最下面那排时预览会多出一排:只滚到开始拖那一刻的网格底,停在边上的格子落在最后那排空位,不会滚过头变成拖出网格。
    var hold = V(contentHeight: content, height: 600, offset: 0)
    let edge = CGPoint(x: 30, y: 595)
    for _ in 0..<600 {
        let landed = grid.dragCell(base: tall, size: .medium, page: edge, grab: CGSize(width: 20, height: 36), viewport: hold)
        let preview = tall.dragPreview(of: .overlay, size: .medium, at: landed, swap: true)
        hold.contentHeight = grid.height(rows: L.editingRows(shown: preview ?? tall, base: tall))
        hold.offset += hold.autoscrollStep(pointer: edge, width: grid.width, limit: content)
    }
    expectEqual([hold.offset, CGFloat(grid.dragCell(base: tall, size: .medium, page: edge, grab: CGSize(width: 20, height: 36), viewport: hold)?.row ?? -1)],
                [content - 600, CGFloat(tall.rowCount())], "面板自动滚: 一直停在下边,滚到底就停,格子落在最后那排空位")
    expectEqual(sourceHas((try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse/MenuBar/MenuBarPanel.swift"), encoding: .utf8)) ?? "", "editScroll.follow(pointer: page, limit: limit)"), true,
                "面板自动滚: 面板把开始拖那一刻的网格高传进去")

    // ---- 4. 刚加的格子滚到看得见 ----
    expectEqual([scrolled(0).offset(revealing: lastFrame), scrolled(300).offset(revealing: grid.frame(tall.placements[0])),
                 scrolled(0).offset(revealing: grid.frame(tall.placements[1])), fits.offset(revealing: lastFrame)],
                [lastFrame.maxY - 600, 0, nil, nil], "面板滚动区: 新格子在下面、上面时滚过去,露着的、放得下时不动")

    // ---- 5. 一次滚动归网格还是「声音」格 ----
    let a = CGPoint(x: 100, y: 100), b = CGPoint(x: 140, y: 100)
    var owner = PanelScrollOwner()
    expectEqual([owner.gridTakes(overVolume: false, phase: .began, pointer: a), owner.gridTakes(overVolume: true, phase: .changed, pointer: a),
                 owner.gridTakes(overVolume: true, phase: .momentum, pointer: a), owner.gridTakes(overVolume: true, phase: .began, pointer: a),
                 owner.gridTakes(overVolume: true, phase: .none, pointer: a)],
                [true, true, true, true, true], "面板滚动归属: 滚着网格、「声音」格到了不动的指针下面,这一次和下一次都还是滚网格")
    expectEqual([owner.gridTakes(overVolume: true, phase: .changed, pointer: b), owner.gridTakes(overVolume: true, phase: .began, pointer: b)],
                [true, false], "面板滚动归属: 一次滑动中途不换,指针挪到「声音」格上再滑才调音量")
    expectEqual([owner.gridTakes(overVolume: true, phase: .changed, pointer: b), owner.gridTakes(overVolume: false, phase: .none, pointer: a)],
                [false, true], "面板滚动归属: 在「声音」格上滑到底都是调音量,挪开再滚回到网格")
    var fresh = PanelScrollOwner()
    expectEqual(fresh.gridTakes(overVolume: true, phase: .none, pointer: a), false, "面板滚动归属: 一上来就停在「声音」格上滚是调音量")

    // ---- 6. 接线(App target 只能扫源码) ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let panel = source("lyrimuse/MenuBar/MenuBarPanel.swift")
    let area = source("lyrimuse/MenuBar/MenuBarPanelScroll.swift")
    let volume = source("lyrimuse/MenuBar/MenuBarPanelVolume.swift")
    let rootBody = sourceBody("private struct MenuBarPanelRoot<Content: View>: View {", in: panel)
    expectEqual(sourceHas(rootBody, "PanelHeightFit { content }\n.fixedSize(horizontal: true, vertical: false)")
                    && sourceHas(area, "guard let offered = proposal.height, offered > 0, offered < ideal.height else { return ideal }")
                    && sourceHas(area, "height: bounds.height + Self.slack"), true,
                "面板滚动区接线: 窗口比内容矮时内容照窗口的高度排,报出去的还是理想高度")
    let main = sourceBody("private var mainBody: some View {", in: panel)
    expectEqual(sourceHas(main, "if hasVisibleTiles { scrollingKnobGrid }\nfooter")
                    && sourceHas(sourceBody("private var scrollingKnobGrid: some View {", in: panel),
                                 "ViewThatFits(in: .vertical) {\nknobGrid\nPanelGridScrollArea("), true,
                "面板滚动区接线: 平时那一页放得下原样摆、放不下才滚,底栏在滚动区外面")
    let editing = sourceBody("private var editingSection: some View {", in: panel)
    let editArea = sourceBody("PanelGridScrollArea(contentHeight: Self.grid.height(rows: rows), scroll: editScroll) {", in: editing)
    expectEqual([editArea.contains("editableTile(p)"), editArea.contains("gridResizeGesture"), editArea.contains("footerEditor"),
                 sourceHas(editing, "footerEditor\n}")], [true, true, false, true],
                "面板滚动区接线: 编辑页的格子和拉手在滚动区里,底栏和「完成」在外面")
    expectEqual(sourceHas(panel, "let start = editScroll.viewport.gridPoint(value.startLocation)")
                    && sourceHas(panel, "resizeHandleTile(at: editScroll.viewport.gridPoint(value.startLocation))")
                    && sourceHas(panel, "pointer: editScroll.viewport.gridPoint(value.location),"), true,
                "面板滚动区接线: 拖动起点、拉手按下和拖动都换成网格坐标")
    expectEqual(sourceHas(panel, "if event.type == .leftMouseDown, canBecomeKey, !isKeyWindow { makeKey() }\nsuper.sendEvent(event)"), true,
                "面板滚动区接线: 不是 key 时先当回 key 再分发,第一下就按得到、拖得动")
    expectEqual(sourceHas(area, "now.offset = clip.bounds.minY - document.frame.minY"), true,
                "面板滚动区接线: 滚到哪儿直接问滚动区,SwiftUI 量的会晚一拍")
    expectEqual(sourceHas(sourceBody("private func endDrag() {", in: panel), "editScroll.stop()")
                    && sourceHas(sourceBody("private func setEditing(_ on: Bool) {", in: panel), "editScroll.stop()"), true,
                "面板滚动区接线: 松手、出编辑时停下自动滚")
    expectEqual(sourceHas(area, ".scrollClipDisabled(!overflows)") && sourceHas(area, ".scrollIndicators(.never)")
                    && sourceHas(area, "Divider().padding(.horizontal, Self.side).allowsHitTesting(false)"), true,
                "面板滚动区接线: 放得下时不裁投影,不留滚动条的位置,底边那道细线不接点击")
    expectEqual(sourceHas(sourceBody("static func route(_ event: NSEvent, in window: NSWindow) -> Bool {", in: volume),
                          "if owner.gridTakes(overVolume: overVolume, phase: phase, pointer: screenPoint) { return false }\n}\nreturn anchors.contains { $0.handle(event, at: screenPoint) }"),
                true, "面板滚动区接线: 网格能滚时先定归属,再交给「声音」格")
    expectEqual(volume.contains("bounds.intersection(visibleRect).contains("), true,
                "面板滚动区接线: 认「声音」格按它自己露出来的那块,visibleRect 单独用会比格子大")

    // ---- 7. 快捷设置、简介页(06 章决策 145) ----
    let quick = source("lyrimuse/MenuBar/MenuBarPanelQuickSettings.swift")
    let manager = source("lyrimuse/MenuBar/MenuBarPanelLyricsManagerQuick.swift")
    let editorial = source("lyrimuse/MenuBar/MenuBarPanelEditorial.swift")
    let notes = source("lyrimuse/UI/EditorialNotes.swift")
    let pageScroll = sourceBody("struct PanelPageScroll<Fitted: View, Scrolled: View>: View {", in: area)
    expectEqual(sourceHas(pageScroll, "ViewThatFits(in: .vertical) {\nfitted()\nScrollView(.vertical) { scrolled() }\n.scrollIndicators(.never)")
                    && sourceHas(pageScroll, "Divider().padding(.horizontal, 10).allowsHitTesting(false)"), true,
                "面板子页滚动: 放得下原样摆、放不下才滚,不留滚动条的位置,底边那道细线不接点击")
    expectEqual(sourceHas(sourceBody("struct PanelQuickSettings: View {", in: quick),
                          "header\nPanelPageScroll { content }\n.padding(.bottom, 9)\nif target.hasSettingsPage { footer }"), true,
                "面板子页滚动: 快捷设置只有中间几行滚,标题行和「全部设置…」固定,底部留白在滚动区外面(「声音」那页没有按钮,写在里面会画出圆角)")
    let editorialBody = sourceBody("struct PanelEditorialPage: View {", in: editorial)
    let editorialScroll = editorialBody.range(of: "PanelPageScroll {")?.lowerBound
    let backButton = editorialBody.range(of: "Button(action: back)")?.lowerBound
    expectEqual(backButton != nil && editorialScroll != nil && backButton! < editorialScroll!
                    && sourceHas(editorialBody, "PanelPageScroll {\nnotes(maxTextHeight: 260)\n} scrolled: {\nnotes(maxTextHeight: nil)\n}\n.id(card.kind)\n.padding(.bottom, 12)"), true,
                "面板子页滚动: 简介页返回键固定;整页滚时正文整段铺开、不套第二层滚动;换一类简介从头看起")
    expectEqual(sourceHas(notes, "if let maxTextHeight, card.text.count > Self.scrollThreshold {"), true,
                "面板子页滚动: 简介正文不给高度时整段铺开")
    // 滚不滚是两份视图,各有各的 @State:点「重新自动匹配」多出确认那一行、正好放不下时,确认不能跟着没了。
    expectEqual([manager.contains("@State private var"), manager.contains("@Binding var pending: Pending"),
                 quick.contains("@State private var lyricsManagerPending = PanelLyricsManagerRows.Pending()")], [false, true, true],
                "面板子页滚动: 歌词管理那几行点到一半的状态存在滚动区外面")
}
