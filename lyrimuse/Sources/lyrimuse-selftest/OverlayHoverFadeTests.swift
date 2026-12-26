import CoreGraphics
import Foundation
import LyrimuseCore

private typealias HF = OverlayHoverFade

/// 悬浮歌词「悬停时淡化」:触发范围、「悬停时不透明度」的取值、接线(04 章决策 140)。在 `overlay` 组里跑。
func checkOverlayHoverFade() {
    // 488×150 的窗口:卡片撑满整宽,上面一格是控制排,字只占正中一小块(「纯音乐」)。窗口本地坐标,左下原点。
    let card = CGRect(x: 0, y: 0, width: 488, height: 120)
    let text = CGRect(x: 200, y: 40, width: 88, height: 40)
    let onText = CGPoint(x: 244, y: 60)
    let blanks = [CGPoint(x: 40, y: 60), CGPoint(x: 450, y: 60), CGPoint(x: 244, y: 100), CGPoint(x: 244, y: 10)]
    let onPill = CGPoint(x: 244, y: 135)
    func hovers(_ point: CGPoint, inside: Bool = true, background: Bool, card: CGRect? = card, text: CGRect? = text,
                onControls: Bool = false) -> Bool {
        HF.isHovering(at: point, insideWindow: inside, backgroundVisible: background, card: card, text: text, onControls: onControls)
    }
    expectEqual(blanks.map { hovers($0, background: true) } + [hovers(onText, background: true)],
                [true, true, true, true, true], "悬停淡化: 有背景时整张卡片都算,文字左右上下的留白也算")
    expectEqual(blanks.map { hovers($0, background: false) } + [hovers(onText, background: false)],
                [false, false, false, false, true], "悬停淡化: 背景透明时只认歌词文字")
    expectEqual([hovers(onPill, background: true, onControls: true), hovers(onPill, background: false, onControls: true),
                 hovers(onPill, background: true)],
                [false, false, false], "悬停淡化: 控制排不算,卡片外面那一格空白也不算")
    expectEqual(hovers(CGPoint(x: 244, y: 100), background: true, onControls: true), false,
                "悬停淡化: 控制排压在卡片上时,停在按钮上仍不淡")
    expectEqual([hovers(onText, inside: false, background: true), hovers(onText, inside: false, background: false),
                 hovers(onText, inside: false, background: true, card: nil, text: nil)],
                [false, false, false], "悬停淡化: 指针不在窗口里一律不淡")
    expectEqual([hovers(blanks[0], background: true, card: nil), hovers(onText, background: true, card: nil),
                 hovers(blanks[0], background: true, card: .zero)],
                [false, true, false], "悬停淡化: 卡片还没上报时先按文字判,空矩形当没上报")
    expectEqual([hovers(blanks[0], background: false, text: nil), hovers(blanks[0], background: true, card: nil, text: nil),
                 hovers(blanks[0], background: true, text: nil)],
                [true, true, true], "悬停淡化: 文字也没上报时退回整窗;有卡片就按卡片")
    // 换行变高、背景开关:同一个点,结果跟着矩形和背景变。
    let grownOnly = CGPoint(x: 40, y: 140)
    expectEqual([hovers(grownOnly, background: true), hovers(grownOnly, background: true, card: CGRect(x: 0, y: 0, width: 488, height: 160)),
                 hovers(blanks[0], background: true), hovers(blanks[0], background: false)],
                [false, true, true, false], "悬停淡化: 卡片变高、背景从有变无时同一个点的结果跟着变")

    func opacity(on: Bool = true, hovering: Bool = true, adjusting: Bool = false, dragging: Bool = false, to dimmed: Double) -> Double {
        HF.opacity(enabled: on, hovering: hovering, adjustingWidth: adjusting, dragging: dragging, dimmed: dimmed)
    }
    expectEqual([opacity(to: 0.15), opacity(to: 0), opacity(to: 0.7), opacity(on: false, to: 0), opacity(hovering: false, to: 0),
                 opacity(adjusting: true, to: 0)],
                [0.15, 0, 0.7, 1, 1, 1], "悬停淡化: 淡到设定的值,0 就是全透明;开关关着、没悬停、调整宽度时不淡")
    expectEqual([opacity(dragging: true, to: 0), opacity(dragging: true, to: 0.15), opacity(dragging: true, to: 0.4)],
                [0.15, 0.15, 0.4], "悬停淡化: 拖动中至少看得见 15%,默认值拖动时不变")

    expectEqual([HF.clamped(nil), HF.clamped(.nan), HF.clamped(.infinity), HF.clamped(0), HF.clamped(-1), HF.clamped(1), HF.clamped(0.4)],
                [0.15, 0.15, 0.15, 0, 0, HF.range.upperBound, 0.4], "悬停时不透明度: 没存过是 15%,存着 0 就是 0,越界夹回范围")
    expectEqual([HF.range.lowerBound == 0, HF.range.upperBound <= 0.7, HF.range.contains(HF.defaultValue)], [true, true, true],
                "悬停时不透明度: 能到 0;最高一档仍看得出淡了")
    let defaults = InMemoryUserDefaults.make()!
    let unset = HF.clamped(defaults.object(forKey: "v") as? Double)
    defaults.set(0.0, forKey: "v")
    expectEqual([unset, HF.clamped(defaults.object(forKey: "v") as? Double)], [0.15, 0], "悬停时不透明度: 0 存得进、读得回")

    // 窗口自己挪了、指针没动:哪些挪动要重判。1270 宽、顶部居中(控制排在卡片下方)的窗口。
    func placed(_ frame: CGRect, below: Bool = true, bottom: Bool = false) -> OverlayFadePlacement {
        OverlayFadePlacement(windowFrame: frame, controlsBelow: below, anchorsBottom: bottom)
    }
    let home = CGRect(x: 100, y: 803, width: 1270, height: 120)
    let slot = OverlayPlacement.controlsSlotHeight
    expectEqual([placed(CGRect(x: 92, y: 2276, width: 1270, height: 120)).moved(from: placed(home)),
                 placed(home.offsetBy(dx: 0, dy: -40)).moved(from: placed(home)),
                 placed(CGRect(x: 35, y: 803, width: 1400, height: 120)).moved(from: placed(home)), placed(home).moved(from: nil)],
                [true, true, true, true], "悬停淡化: 窗口换屏、上下挪、变宽都重判,没判过的也判")
    expectEqual([placed(CGRect(x: 100, y: 773, width: 1270, height: 150)).moved(from: placed(home)),
                 placed(CGRect(x: 100, y: 803, width: 1270, height: 150), bottom: true).moved(from: placed(home, bottom: true)),
                 placed(home.offsetBy(dx: 0.3, dy: 0.3)).moved(from: placed(home))],
                [false, false, false], "悬停淡化: 只是换句变高(贴顶往下长、贴底往上长)不重判,背景透明时才不会跟着换句忽明忽暗")
    expectEqual([placed(home.offsetBy(dx: 0, dy: slot), below: false).moved(from: placed(home)),
                 placed(home, below: false).moved(from: placed(home))],
                [false, true], "悬停淡化: 控制排换边、窗口反向挪一格时卡片没动,不算挪;窗口没跟着挪的才算")

    // 新建的托管视图初始大小是 0,SwiftUI 会按 0 宽问一遍尺寸:那次折出来的是每词一行的假矩形,不能记。
    expectEqual([WrapLayoutMath.usableWidth(0), WrapLayoutMath.usableWidth(-1), WrapLayoutMath.usableWidth(.infinity),
                 WrapLayoutMath.usableWidth(.nan), WrapLayoutMath.usableWidth(nil), WrapLayoutMath.usableWidth(1230)],
                [nil, nil, nil, nil, nil, 1230], "悬停淡化: 只有大于 0 的有限宽度才拿来记文字矩形和折行宽度")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ path: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
    }
    let controller = app("UI/LyricsOverlayWindowController.swift")
    let refresh = sourceBody("private func refreshFadeHover() {", in: controller)
    let moved = sourceBody("private func handleMouseEvent(", in: controller)
    expectEqual([sourceHas(moved, "let insideLyrics = insideWindow && (lyricsHotZoneLocal.map { $0.contains(localPoint) } ?? true) refreshFadeHover()"),
                 sourceBytes(moved, contain: "cardZoneLocal"), sourceBytes(moved, contain: "isHoveringFadeZone = insideLyrics")],
                [true, false, false], "悬停淡化接线: 接管点击照旧只认歌词文字,卡片范围不进鼠标处理那一段")
    // 声明、调试取点、debug/state、换算(没窗口时清、算)、淡化判定;多出来一处就是有别的判定用上了卡片范围。
    expectEqual(sourceCount(controller, "cardZoneLocal"), 8, "悬停淡化接线: 卡片范围只给淡化用,不喂给接管点击、调字号、控制排")
    expectEqual(["setLyricsCapture", "setControlCapture", "ignoresMouseEvents"].filter { sourceBytes(refresh, contain: $0) }, [],
                "悬停淡化接线: 判淡化时不碰点击穿透")
    expectEqual([sourceHas(sourceBody("private func recomputeHitRegions() {", in: controller), "if backgroundVisible { refreshFadeHover() }"),
                 sourceHas(controller, "if changed { refreshFadeHover() }")],
                [true, true], "悬停淡化接线: 有背景时卡片大小变了重判,背景有无变了重判")
    expectEqual(sourceHas(sourceBody("private func removeMouseMonitors() {", in: controller), "if isHoveringFadeZone { isHoveringFadeZone = false }"), true,
                "悬停淡化接线: 窗口藏起来时清零,再摆出来不会淡着")
    expectEqual([sourceHas(sourceBody("private func refreshShadow(", in: controller), "let wanted = backgroundVisible && fadeOpacity >= 1"),
                 sourceHas(sourceBody("private func refreshSurfaceVisible() {", in: controller), "&& fadeOpacity > 0")],
                [true, true], "悬停淡化接线: 淡着时没有窗口阴影,淡到 0 时停表")
    let view = app("UI/LyricsOverlayView.swift")
    // 卡片范围从视图量出来到控制器判定,这条链断在哪一环,淡化都会悄悄退回「只认歌词文字」。
    expectEqual([sourceHas(view, "Color.clear.preference(key: OverlayCardRectPreferenceKey.self, value: proxy.frame(in: .named(overlayCoordSpaceName)))"),
                 sourceHas(view, ".onPreferenceChange(OverlayCardRectPreferenceKey.self) { onCardRectChange($0) }"),
                 sourceHas(controller, "onCardRectChange: { [weak self] rect in self?.updateCardZone(rect) }"),
                 sourceHas(sourceBody("private func updateCardZone(_ rect: CGRect) {", in: controller),
                           "cardZoneRaw = rect.isEmpty ? nil : rect recomputeHitRegions()"),
                 sourceHas(sourceBody("private func recomputeHitRegions() {", in: controller), "cardZoneLocal = cardZoneRaw.map {"),
                 sourceHas(sourceBody("private func pointerInFadeZone(", in: controller), "card: cardZoneLocal, text: lyricsHotZoneLocal")],
                [true, true, true, true, true, true], "悬停淡化接线: 视图量到的卡片范围一路送到控制器的判定")
    expectEqual(sourceHas(sourceBody("private func installMouseMonitors() {", in: controller), "if backgroundVisible { refreshFadeHover() }"), true,
                "悬停淡化接线: 摆出来时指针已经在卡片上,当场判一次")
    let rejudge = sourceBody("private func rejudgeHover() {", in: controller)
    expectEqual([sourceHas(controller, "self?.refreshSurfaceVisible()\nself?.rejudgeHover()"),
                 sourceHas(rejudge, "handleMouseEvent(type: .mouseMoved)\n} else if backgroundVisible {\nrefreshFadeHover()")],
                [true, true], "悬停淡化接线: 解锁后按指针此刻的位置重判,锁屏前停在歌词上、解锁时已经挪开的不会一直淡着")
    let awaiting = sourceBody("private func awaitFlippedLayout() {", in: controller)
    expectEqual([sourceHas(controller, "didSet { if controlsBelowCard != oldValue { awaitFlippedLayout() } }"),
                 sourceHas(awaiting, "guard let self, awaitingFlippedLayout else { return }"),
                 sourceHas(awaiting, "DispatchQueue.main.asyncAfter(deadline: .now() + Self.flippedLayoutWait, execute: work)"),
                 sourceCount(controller, "awaitingFlippedLayout = true") == 1],
                [true, true, true, true], "悬停淡化接线: 控制排换边后视图一直没报新矩形,到点照手上的判,不会从此不重判")
    let afterMove = sourceBody("private func refreshFadeAfterMove() {", in: controller)
    expectEqual([sourceHas(afterMove, "!isDragArmed, widthDrag == nil, animatingTargetFrame == nil, !awaitingFlippedLayout,"),
                 sourceHas(afterMove, "fadePlacement(of: window).moved(from: fadeJudgedPlacement) else { return } refreshFadeHover()")],
                [true, true], "悬停淡化接线: 窗口挪了重判,拖动、动画途中和换边后还没重新上报时不判")
    expectEqual([sourceHas(controller, "guard !self.isDragArmed, self.animatingTargetFrame == nil else { return } self.refreshFadeAfterMove()"),
                 sourceHas(sourceBody("private func setFrameAnimated(", in: controller), "self.refreshFadeAfterMove()"),
                 sourceHas(sourceBody("private func finishArmedDrag() {", in: controller), "updateHeight(lastContentHeight) refreshFadeAfterMove()"),
                 sourceHas(sourceBody("private func layoutReported() {", in: controller), "self?.refreshFadeAfterMove()"),
                 sourceCount(controller, "recomputeHitRegions() layoutReported()") == 2],
                [true, true, true, true, true], "悬停淡化接线: 窗口挪动、动画落定、松手、换边后重新上报,四处都接上重判")
    let visibility = sourceBody("private func updateActualVisibility(isPlayingNow: Bool) {", in: controller)
    expectEqual(sourceHas(visibility, "if shouldShow { holdUntilFaded() } else { endFadeHold() }")
                && visibility.range(of: "holdUntilFaded()")!.lowerBound < visibility.range(of: "window?.orderFront(nil)")!.lowerBound,
                true, "悬停淡化接线: 摆出来时该淡着的,上屏之前先藏住,不会先露一下")
    let wrapped = app("UI/WrappedKaraokeRows.swift"), scrolling = app("UI/OverlayScrollingLyricRow.swift")
    expectEqual([sourceHas(sourceBody("func sizeThatFits(", in: wrapped),
                           "if let width = WrapLayoutMath.usableWidth(proposal.width) { nsView.sizedWidth = width"),
                 sourceCount(wrapped, "report(geo)") == 2,
                 sourceHas(sourceBody("private func layoutRows(nowMs: Int) {", in: wrapped), "guard let spec, bounds.width > 0 else { return }"),
                 sourceHas(sourceBody("func sizeThatFits(", in: scrolling),
                           "if let sink = contentRectSink, let width = WrapLayoutMath.usableWidth(proposal.width) {")],
                [true, true, true, true], "悬停淡化接线: 换行、滚动两种主行都不按 0 宽记文字矩形")
    expectEqual(sourceHas(sourceBody("private var hoverFadeOpacity: Double {", in: view), "OverlayHoverFade.opacity("), true,
                "悬停淡化接线: 视图和控制器按同一个函数算淡到多少")
    let settings = app("Settings/AppSettings.swift")
    expectEqual(sourceHas(settings, "overlayHoverOpacity = OverlayHoverFade.clamped(defaults.object(forKey: Keys.overlayHoverOpacity) as? Double)"), true,
                "悬停时不透明度: 启动时按「有没有存过」读,不把 0 当没存过")
    expectEqual([sourceHas(app("UI/OverlayStyleSettingsRows.swift"), "settings.overlayHoverOpacity = OverlayHoverFade.defaultValue"),
                 sourceBytes(app("Settings/ColorTheme.swift"), contain: "overlayHoverOpacity")],
                [true, false], "悬停时不透明度: 恢复默认带上它,配色主题不带")
    expectEqual(sourceHas(app("UI/OverlayBehaviorSettingsRows.swift"), "if item == .fadeOnHover, fades { OverlayHoverOpacityCell() }"), true,
                "悬停时不透明度: 只在「悬停时淡化」开着时出现,紧跟在它后面")
}
