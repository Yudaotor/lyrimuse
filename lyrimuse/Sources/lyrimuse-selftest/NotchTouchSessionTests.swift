import CoreGraphics
import Foundation
import LyrimuseCore

private typealias Touch = NotchTouchSession

/// 岛屏上手指点开的卡片什么时候收(`NotchTouchSession`),由 `runNotchIslandTests` 末尾接着跑。见 05 章决策 219。
func notchTouchSessionChecks() {
    let away = CGPoint(x: 300, y: 300), spot = CGPoint(x: 700, y: 960)
    /// 点一下:按下、抬手。`carried` = 系统把指针带到手指那里。
    func tap(_ touch: inout Touch, at time: TimeInterval, point: CGPoint = spot, pointer: CGPoint, hovered: Bool) -> Bool {
        let finger = touch.pressed(at: point, pointer: pointer, hovered: hovered, direct: false, time: time)
        touch.released(pointer: pointer, time: time + 0.08)
        return finger
    }
    func step(_ touch: Touch, tapExpanded: Bool = true, panelOpen: Bool = false, held: Bool = false, now: TimeInterval = 5.1) -> Touch.CloseStep {
        touch.closeStep(tapExpanded: tapExpanded, panelOpen: panelOpen, held: held, now: now)
    }

    // 指针没跟过来。
    var still = Touch()
    expectEqual(tap(&still, at: 0, pointer: away, hovered: false), true, "触屏收起: 指针不在卡片上时按下的是手指")
    expectEqual([step(still), step(still, tapExpanded: false)], [.close, .ignore], "触屏收起: 到点收,卡片不是点开的不管")
    expectEqual([step(still, panelOpen: true), step(still, held: true), step(still, panelOpen: true, held: true)], [.hold, .retry, .hold],
                "触屏收起: 编辑、面板开着不收也不空转,按着、拖着再等一轮")

    // 指针被手指带过来:一步跳到位,马上按下。
    var carried = Touch()
    expectEqual(carried.pointerMoved(to: spot, at: 0), false, "触屏收起: 指针跳到卡片上还不算鼠标")
    expectEqual(tap(&carried, at: 0.02, pointer: spot, hovered: true), true, "触屏收起: 指针刚跳过来就按下,是手指带来的")
    expectEqual(carried.pointerMoved(to: spot, at: 1), false, "触屏收起: 停在原处的指针不算动过")
    expectEqual([carried.isActive ? 1 : 0, step(carried) == .close ? 1 : 0], [1, 1], "触屏收起: 指针被带进来、之后没动,照样到点收")
    carried.pointerLeft()
    expectEqual(step(carried), .close, "触屏收起: 抬手后系统把指针挪走,不当成鼠标离开")
    expectEqual(carried.pointerMoved(to: CGPoint(x: 640, y: 950), at: 2), false, "触屏收起: 换个地方再点,指针又跳一步还不算鼠标")
    expectEqual(tap(&carried, at: 2.02, point: CGPoint(x: 640, y: 950), pointer: CGPoint(x: 640, y: 950), hovered: true), true,
                "触屏收起: 接着点还是手指")

    // 鼠标真的动过。
    var mouse = carried
    let walk = (1...3).map { mouse.pointerMoved(to: CGPoint(x: 640 + 4 * CGFloat($0), y: 950), at: 3 + Double($0) * 0.02) }
    expectEqual(walk, [false, false, true], "触屏收起: 指针接连走几步就交回悬停,只报一次")
    expectEqual([mouse.isActive ? 1 : 0, step(mouse) == .ignore ? 1 : 0], [0, 1], "触屏收起: 交回悬停之后定时不再收")
    expectEqual(tap(&mouse, at: 3.2, point: CGPoint(x: 652, y: 950), pointer: CGPoint(x: 652, y: 950), hovered: true), false,
                "触屏收起: 走进来的指针按下是鼠标点击,悬停照旧")
    expectEqual(tap(&mouse, at: 3.4, point: CGPoint(x: 500, y: 950), pointer: CGPoint(x: 652, y: 950), hovered: true), true,
                "触屏收起: 鼠标停在卡片上,手指点在别处,认得出是手指")
    var resting = Touch()
    _ = resting.pointerMoved(to: spot, at: 0)
    expectEqual(tap(&resting, at: 30, pointer: spot, hovered: true), false, "触屏收起: 指针早就停在卡片上,按下是鼠标点击")
    var direct = resting
    expectEqual(direct.pressed(at: spot, pointer: spot, hovered: true, direct: true, time: 31), true, "触屏收起: 系统明说是手指就是手指")

    // 按住没抬手、抬手丢了、窗口收走。
    var held = Touch()
    _ = held.pressed(at: spot, pointer: away, hovered: false, direct: false, time: 0)
    expectEqual([step(held, now: 5), step(held, now: 11)], [.retry, .close], "触屏收起: 手指按着不收,抬手丢了也不会一直开着")
    held.surfaceHidden()
    expectEqual([step(held, now: 5) == .close, held.isActive], [true, true], "触屏收起: 窗口收走后按着的状态清掉,停着的指针仍不算悬停")

    // 抬手丢了,鼠标接着用:等过 `lostFingerDelay` 就认,之前不认。
    var lost = Touch()
    _ = lost.pressed(at: spot, pointer: spot, hovered: true, direct: true, time: 0)
    let early = (1...4).map { lost.pointerMoved(to: CGPoint(x: spot.x + 4 * CGFloat($0), y: spot.y), at: 5 + Double($0) * 0.02) }
    let late = (5...8).map { lost.pointerMoved(to: CGPoint(x: spot.x + 4 * CGFloat($0), y: spot.y), at: 10 + Double($0) * 0.02) }
    expectEqual([early, late], [[false, false, false, false], [false, false, true, false]],
                "触屏收起: 按着时不认鼠标;抬手丢了,10 秒后鼠标走几步照样交回悬停")
    expectEqual(lost.isActive, false, "触屏收起: 抬手丢了之后悬停不会一直失灵")

    // 换屏:离开岛屏时手指这一段作废、点开的卡片收;别的换法不动。
    let hole = NotchIslandPlacement.resolve(cutoutWidth: 59, cutoutHeight: 40, menuBarHeight: 45, floats: true)
    let smaller = NotchIslandPlacement.resolve(cutoutWidth: 44, cutoutHeight: 30, menuBarHeight: 34, floats: true)
    func swap(_ from: NotchIslandPlacement, _ to: NotchIslandPlacement, tapExpanded: Bool) -> [Bool] {
        var touch = Touch()
        _ = tap(&touch, at: 0, pointer: away, hovered: false)
        let stays = touch.moved(from: from, to: to, tapExpanded: tapExpanded)
        return [stays, touch.isActive]
    }
    expectEqual([swap(hole, .none, tapExpanded: true), swap(hole, .none, tapExpanded: false), swap(hole, smaller, tapExpanded: true),
                 swap(.none, hole, tapExpanded: true), swap(.none, .none, tapExpanded: true)],
                [[false, false], [false, false], [true, true], [true, true], [true, true]],
                "触屏收起: 从岛屏换到别的屏,手指点开的卡片收起;还在岛屏上、本来就不在岛屏上的不动")

    // 刚展开的第二下。
    expectEqual([NotchIsland.tapExpansion(current: true, hovered: false, sinceExpanded: 0.3),
                 NotchIsland.tapExpansion(current: true, hovered: false, sinceExpanded: 0.6),
                 NotchIsland.tapExpansion(current: false, hovered: false, sinceExpanded: 0.3)], [true, false, true],
                "触屏收起: 展开不到 0.6 秒的第二下不收起,过了照收")
    expectEqual([Touch.closeDelay, Touch.reopenGuard], [5, 0.6], "触屏收起: 最后一次触碰后 5 秒")
}

/// 岛屏上平时、展开的宽度下限,由 `runNotchIslandTests` 末尾接着跑。见 05 章决策 222。
func notchIslandSteadyWidthChecks() {
    let padding: CGFloat = 10
    /// 用户设的平时宽、展开宽 → 平时 / 展开 / 收起三种形态实际画多宽,走真窗口同一串算式。
    func widths(_ width: CGFloat, _ height: CGFloat, steady: CGFloat, expanded: CGFloat) -> [CGFloat] {
        let placement = NotchIslandPlacement.resolve(cutoutWidth: width, cutoutHeight: height, menuBarHeight: height * 45 / 40, floats: true)
        let shown = placement.displayWidth(steady, contentTopInset: height, cardPadding: padding)
        let wide = NotchWidthBounds.expandedWidth(steady: shown, expandedSetting: expanded)
        return [(false, false), (true, false), (false, true)].map { isExpanded, isCollapsed in
            NotchCardLayout(
                metrics: .init(cardPadding: padding, contentInset: 16, collapsedEarWidth: NotchEarMetrics.collapsedEarWidth(contentTopInset: height),
                               milestonePanelHeight: 76, trackDropHeight: 26, progressLineStrip: 4),
                isCollapsed: isCollapsed, isExpanded: isExpanded, notchWidth: width, contentTopInset: height, steadyCardWidth: shown,
                expandedCardWidth: wide, lyricRowHeight: 38, expandedLyricListHeight: 0, hasTrack: true, isAdBreak: false,
                hasMilestone: false, hasTrackDrop: false, transientBannerActive: false, showsProgressLine: false, progressLineStyle: .bottom,
                showsLyrics: true, trackHasLyricPreview: true, trackHasScrubber: true, expandedShowsNextLine: true, expandedShowsControls: true,
                trackInfoShowsArtwork: true, trackInfoShowsTitle: true, trackInfoShowsArtist: true, trackInfoShowsAlbum: false,
                expandedShowsQuickActions: true, collapsedGap: placement.collapsedGap).cardWidth
        }
    }
    expectEqual(widths(59, 40, steady: 200, expanded: 482), [232, 482, 232], "平时让位: 设 200 时画 232,暂停收起还是 232")
    expectEqual(widths(59, 40, steady: 200, expanded: 200), [232, 232, 232], "平时让位: 展开宽也设 200 时跟着到 232")
    expectEqual(widths(59, 40, steady: 252, expanded: 482), [252, 482, 232], "平时让位: 设 252 已经够宽,照设的画")
    // 孔的宽、高各 ±25% 九种,设 200 / 252:平时不比收起窄、不比设的窄,两端内容之间让得开放歌时最宽 148 的系统灵动岛。
    let expected: [CGFloat: [CGFloat: [CGFloat]]] = [
        0.75: [0.75: [200, 252], 1: [200, 252], 1.25: [217, 252]],
        1: [0.75: [228, 252], 1: [232, 252], 1.25: [252, 252]],
        1.25: [0.75: [263, 263], 1: [267, 267], 1.25: [287, 287]]]
    for (s, byHeight) in expected.sorted(by: { $0.key < $1.key }) {
        for (h, want) in byHeight.sorted(by: { $0.key < $1.key }) {
            let got = [200, 252].map { widths(59 * s, 40 * h, steady: $0, expanded: 482) }
            expectEqual(got.map { $0[0] }, want, "平时让位: 孔宽 \(s) 倍、高 \(h) 倍,设 200 / 252 时画多宽")
            let content = padding + NotchEarMetrics.artworkSide(contentTopInset: 40 * h)
            expectEqual(got.allSatisfy { $0[0] >= $0[2] && $0[1] >= $0[0] && $0[0] - 2 * content >= 148 * s }, true,
                        "平时让位: 孔宽 \(s) 倍、高 \(h) 倍,收起不比平时宽、展开不比平时窄,封面不被盖住")
        }
    }
    let screens: [(CGFloat, CGFloat)] = [(165, 29), (179, 32), (185, 32), (185, 33), (185, 34), (208, 38), (220, 38), (252, 44), (0, 24)]
    expectEqual(screens.flatMap { size in
        [200, 252, 480].map { steady in
            let placement = NotchIslandPlacement.resolve(cutoutWidth: size.0, cutoutHeight: size.1, menuBarHeight: size.1 + 1, floats: true)
            return placement.displayWidth(steady, contentTopInset: size.1, cardPadding: padding)
        }
    }, screens.flatMap { _ in [200, 252, 480] as [CGFloat] }, "平时让位: 刘海屏和无刘海屏的宽度原样")
}

/// 岛屏收起时给系统灵动岛让位,由 `runNotchIslandTests` 末尾接着跑。见 05 章决策 220。
func notchIslandYieldChecks() {
    /// 收起态卡片宽、两端内容之间空出多宽。
    func collapsed(width: CGFloat, height: CGFloat, steady: CGFloat = 252, expanded: CGFloat = 482) -> (card: CGFloat, clear: CGFloat, offset: CGFloat) {
        let placement = NotchIslandPlacement.resolve(cutoutWidth: width, cutoutHeight: height, menuBarHeight: height * 45 / 40, floats: true)
        let layout = NotchCardLayout(
            metrics: .init(cardPadding: 10, contentInset: 16, collapsedEarWidth: NotchEarMetrics.collapsedEarWidth(contentTopInset: height),
                           milestonePanelHeight: 76, trackDropHeight: 26, progressLineStrip: 4),
            isCollapsed: true, isExpanded: false, notchWidth: width, contentTopInset: height, steadyCardWidth: steady,
            expandedCardWidth: expanded, lyricRowHeight: 38, expandedLyricListHeight: 0, hasTrack: true, isAdBreak: false,
            hasMilestone: false, hasTrackDrop: false, transientBannerActive: false, showsProgressLine: false, progressLineStyle: .bottom,
            showsLyrics: true, trackHasLyricPreview: true, trackHasScrubber: true, expandedShowsNextLine: true, expandedShowsControls: true,
            trackInfoShowsArtwork: true, trackInfoShowsTitle: true, trackInfoShowsArtist: true, trackInfoShowsAlbum: false,
            expandedShowsQuickActions: true, collapsedGap: placement.collapsedGap)
        let content = 10 + NotchEarMetrics.artworkSide(contentTopInset: height)
        return (layout.cardWidth, layout.cardWidth - 2 * content, layout.cardOffset)
    }
    let base = collapsed(width: 59, height: 40)
    expectEqual([base.card, base.clear, base.offset], [232, 152, 0], "收起让位: 59×40 的孔收起 232 宽,两端内容之间空 152")
    let scaled = [collapsed(width: 44.25, height: 30), collapsed(width: 73.75, height: 50)]
    expectEqual(scaled.map(\.card), [193, 287], "收起让位: 显示缩放 ±25% 时跟着孔宽变,可以比平时的卡片宽")
    for s in [0.75, 1, 1.25] as [CGFloat] {
        for h in [0.75, 1, 1.25] as [CGFloat] {
            expectEqual(collapsed(width: 59 * s, height: 40 * h).clear >= 148 * s, true,
                        "收起让位: 宽 \(s) 倍、高 \(h) 倍时让得开放歌时最宽 148 的系统灵动岛")
        }
    }
    expectEqual(collapsed(width: 59, height: 40, steady: 200, expanded: 200).card, 200, "收起让位: 不超过展开宽,窗口装得下")
    let notches: [(CGFloat, CGFloat)] = [(165, 29), (179, 32), (185, 32), (185, 33), (185, 34), (208, 38), (220, 38), (252, 44)]
    expectEqual(notches.map { collapsed(width: $0.0, height: $0.1, steady: 400).card },
                notches.map { $0.0 + 2 * NotchEarMetrics.collapsedEarWidth(contentTopInset: $0.1) + 20 }, "收起让位: 现有刘海尺寸收起宽度不变")
    expectEqual(collapsed(width: 0, height: 24, steady: 400).card, 268, "收起让位: 没有刘海的屏收起宽度不变")
    for (width, height) in [(44.25, 30), (59, 40), (73.75, 50)] as [(CGFloat, CGFloat)] {
        let size = NotchEarMetrics.collapsedIslandSide(NotchEarMetrics.adIconSize(contentTopInset: height), widthPerSide: 2.66,
                                                       contentTopInset: height)
        expectEqual(collapsed(width: width, height: height).card / 2 - 10 - size * 2.66 >= 74 * width / 59, true,
                    "收起让位: 孔宽 \(width) 时,带「可跳过」的广告标志也不伸进系统灵动岛")
    }
    let hole = NotchIsland.hole(cutoutHeight: 40)
    expectEqual([hole.top, hole.height], [8, 32], "摄像头孔: 40 高的空当里,孔 32 高、上沿离顶边 8")
}
