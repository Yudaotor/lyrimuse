import CoreGraphics
import Foundation
import LyrimuseCore

/// 中间一颗摄像头孔的岛屏(05 章决策 218)。
func runNotchIslandTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let app = { (path: String) in
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
    }
    let controller = app("UI/NotchLyricsWindowController.swift")
    let root = app("UI/NotchWindowRoot.swift")

    // 判据:现有各机型、各缩放档的刘海都不是,摄像头孔是,孔的宽高各差 25% 也还是。
    let notches: [(CGFloat, CGFloat)] = [(165, 29), (179, 32), (185, 32), (185, 33), (185, 34), (208, 38), (220, 38), (252, 44)]
    expectEqual(notches.map { NotchIsland.isIsland(width: $0.0, height: $0.1) }, notches.map { _ in false },
                "岛屏判据: 现有刘海尺寸都不算")
    let scales: [CGFloat] = [0.75, 1, 1.25]
    let holes = scales.flatMap { w in scales.map { h in (59 * w, 40 * h) } }
    expectEqual(holes.map { NotchIsland.isIsland(width: $0.0, height: $0.1) }, holes.map { _ in true },
                "岛屏判据: 59×40 和宽高各浮动 25% 的九种都算")
    expectEqual([NotchIsland.isIsland(width: 0, height: 24), NotchIsland.isIsland(width: 59, height: 0)], [false, false],
                "岛屏判据: 没有空当的屏幕不算")
    expectEqual([NotchIslandPlacement.resolve(cutoutWidth: 59, cutoutHeight: 40).isIsland,
                 NotchIslandPlacement.resolve(cutoutWidth: 185, cutoutHeight: 32).isIsland, NotchIslandPlacement.none.isIsland],
                [true, false, false], "岛屏判据: 摆法按同一条判据")

    // 判据只写一处:宽高比不在别的源码里另写一份。
    let geometry = sourceBody("static func geometry(for screen: NSScreen)", in: controller)
    expectEqual(sourceHas(geometry, "island: .resolve(cutoutWidth: notchWidth, cutoutHeight: notchHeight")
                && sourceHas(geometry, "notchWidth: 0, island: .none)")
                && sourceHas(controller, "if island != geo.island { island = geo.island }")
                && sourceHas(app("UI/NotchPreviewChrome.swift"), "island = geo.island"), true,
                "岛屏接线: 真窗口和预览都从几何那一处取")

    // 藏在刘海后面的牌子、接收条 / 过刘海 / 横扫:岛屏都不用。
    expectEqual(sourceHas(sourceBody("var notchSeam: some View", in: app("UI/NotchLyricsView+TopRow.swift")),
                          "if controller.notchWidth > 0, !controller.island.isIsland, controller.hasTrack {"), true,
                "岛屏接线: 岛屏不画藏在刘海后面的牌子")
    expectEqual(sourceHas(sourceBody("var hoverNotch: NotchHoverHit.Notch?", in: controller),
                          "notchWidth > 0 && !island.isIsland ? NotchHoverHit.Notch("), true,
                "岛屏接线: 岛屏没有接收条、不判过刘海和横扫")

    // 点按:没有指针停着时在展开和收起之间切;有指针时不改。
    expectEqual([NotchIsland.tapExpansion(current: false, hovered: false), NotchIsland.tapExpansion(current: true, hovered: false),
                 NotchIsland.tapExpansion(current: false, hovered: true), NotchIsland.tapExpansion(current: true, hovered: true)],
                [true, false, false, true], "灵动岛点按: 没有悬停时点一下展开、再点收起,有悬停时不改")
    let tap = sourceBody("func handleBlankTap()", in: controller)
    let intent = sourceBody("private func applyHoverIntent(", in: controller)
    let reset = sourceBody("private func resetHoverAfterHide()", in: controller)
    expectEqual(sourceHas(root, ".onTapGesture { controller.handleBlankTap() }")
                && sourceHas(tap, "guard !quickEditing, !soundPanelOpen else { return }")
                && sourceHas(tap, "hovered: cardHovered || editorialHovered)"), true,
                "灵动岛点按接线: 卡片空白处的点按进这里,就地编辑和声音面板开着时让开")
    expectEqual(sourceHas(intent, "if expanded, tapExpanded {\ntapExpanded = false\nhoverExpanded = true\n}")
                && sourceHas(reset, "guard expandedByUser else { return }\nhoverExpanded = false\ntapExpanded = false"), true,
                "灵动岛点按接线: 指针上来换成悬停撑着、离开照常收;窗口收走时清掉")
}
