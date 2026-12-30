import Foundation
import LyrimuseCore

/// 悬浮歌词在任意壁纸上都要看得见的几样(间奏三点的描边圈、调宽和拖动的框线、左右把手),和两处菜单里「歌词偏移」没有对象时变灰。
/// 见 04 章决策 146。
func runOverlayGuideTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent("lyrimuse/" + rel), encoding: .utf8)) ?? "" }
    let view = app("UI/LyricsOverlayView.swift"), dots = app("UI/LyricsGapDots.swift"), menu = app("UI/OverlayQuickSettingsMenu.swift")

    // ---- 三点的圈 ----
    expectEqual(sourceHas(view, "outline: playback.textStrokeEnabled\n? .init(color: NSColor(playback.textStrokeColor), width: playback.textStrokeWidth.inset) : nil"), true,
                "三点描边: 颜色、粗细跟字的描边同一份设置,关了描边就不画圈")
    let layout = sourceBody("private func layoutDots() {", in: dots)
    expectEqual(sourceHas(layout, "dot.backgroundColor = (c.outline?.color ?? c.color).cgColor")
                    && sourceHas(layout, "core.backgroundColor = c.color.cgColor") && dots.contains("dot.addSublayer(core)")
                    && !dots.contains("core.opacity") && !dots.contains("core.add("), true,
                "三点描边: 圈和芯是同一组,明暗、呼吸只挂在整组上,没亮的点圈也是淡的")
    let mainLine = sourceBody("private var mainLine: some View {", in: view)
    let gap = mainLine.range(of: "LyricsGapDotsView(").map { String(mainLine[$0.lowerBound...].prefix(900)) } ?? ""
    expectEqual(gap.isEmpty || gap.contains(".lyricsTextStroke("), false, "三点描边: 不套按透明度阈值抠剪影的那种描边")

    // ---- 框线与把手 ----
    let card = sourceBody("private var lyricsCard: some View {", in: view)
    expectEqual(sourceHas(card, "OverlayGuideFrame(cornerRadius: overlayBackgroundCornerRadius, dashed: false)\n.opacity(overlayController.isDragArmed ? 1 : 0)")
                    && sourceHas(card, "if overlayController.isAdjustingWidth {\nif !playback.backgroundIsVisible {\nOverlayGuideFrame(cornerRadius: overlayBackgroundCornerRadius, dashed: true)\n}\nOverlayWidthHandles()"), true,
                "框线: 拖动画实线、调宽画虚线(背景看得见时不画),把手调宽时总在")
    let frame = sourceBody("private struct OverlayGuideFrame: View {", in: view)
    expectEqual(frame.contains("Color.white") && frame.contains("Color.black") && !frame.contains("displayForegroundColor"), true,
                "框线: 一深一浅两条叠着,不跟歌词颜色走(黑字配深色壁纸时看不见)")
    // 把手整个落在能拖的那条带子里。
    let handle = sourceBody("private struct OverlayWidthHandles: View {", in: view)
    expectEqual(handle.contains(".frame(width: 4, height: 30)") && OverlayWidthDrag.edgeBand >= 6, true, "把手: 宽 4 加两侧暗边共 6,不出可拖的 10pt")
    expectEqual([OverlayWidthDrag.edge(at: CGPoint(x: 3, y: 60), windowSize: CGSize(width: 488, height: 120)),
                 OverlayWidthDrag.edge(at: CGPoint(x: 485, y: 60), windowSize: CGSize(width: 488, height: 120))], [.leading, .trailing],
                "把手: 按在把手正中拖的是它那一侧")
    expectEqual(handle.contains(".allowsHitTesting(false)") && frame.contains(".allowsHitTesting(false)"), true, "框线与把手: 只是记号,不接事件")

    // ---- 菜单里的偏移 ----
    let row = sourceBody("static func lyricsOffset(titleInset: CGFloat = 22, icon: String? = nil) -> MenuStepperRowView {", in: menu)
    expectEqual(row.contains(".combineLatest(PlaybackCoordinator.shared.offersLyricsTimeline)")
                    && sourceHas(row, "canReset: usable && ms != 0,\ncanDecrease: usable, canIncrease: usable)"), true,
                "偏移菜单: 没有歌词可调时 −、＋、归零都不可用,规则跟面板和灵动岛同一份,菜单开着时也跟着变")
    let apply = sourceBody("private func apply(_ state: State) {", in: menu)
    expectEqual(sourceHas(apply, "minusButton.isEnabled = state.canDecrease") && sourceHas(apply, "plusButton.isEnabled = state.canIncrease")
                    && apply.contains("titleLabel.textColor = usable ? .labelColor : .disabledControlTextColor"), true, "偏移菜单: 整行一起变灰")
}
