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
    let place = { (w: CGFloat, h: CGFloat, bar: CGFloat, floats: Bool) in
        NotchIslandPlacement.resolve(cutoutWidth: w, cutoutHeight: h, menuBarHeight: bar, floats: floats)
    }
    let island = place(59, 40, 45, true)
    expectEqual([island.isIsland, island.floats], [true, true], "岛屏摆法: 孔屏悬空")
    expectEqual([place(59, 40, 45, false).isIsland, place(59, 40, 45, false).floats, place(59, 40, 45, false).topMargin == 0],
                [true, false, true], "岛屏摆法: 不画悬空圆角岛时算岛屏、贴着顶边")
    expectEqual(notches.map { place($0.0, $0.1, $0.1 + 1, true) } + [place(0, 24, 24, true)],
                Array(repeating: .none, count: notches.count + 1), "岛屏摆法: 刘海屏和无刘海屏不受悬空圆角岛影响")

    // 正式版、测试版都悬空。收回给测试版时改 floatsInStableReleases,这一条跟着改。
    expectEqual(["1.17.0-beta.1", "1.17.0-rc.1", "1.17.0", "1.16.0", "0"].map { NotchIsland.floatsCard(version: $0) },
                [true, true, true, true, true], "悬空圆角岛门槛: 正式版、测试版都画")

    // 顶边距。
    expectEqual(NotchIsland.topMargin(menuBarHeight: 45, cutoutHeight: 40), 2.5, "悬空圆角岛顶边距: 45 高菜单栏、40 高的孔")
    expectEqual([40, 24, 0, 90].map { NotchIsland.topMargin(menuBarHeight: $0, cutoutHeight: 40) }, [2.5, 2.5, 2.5, 2.5],
                "悬空圆角岛顶边距: 菜单栏高量不到或离谱时按孔高的 1/16")
    expectEqual([NotchIsland.topMargin(menuBarHeight: 35, cutoutHeight: 30), NotchIsland.topMargin(menuBarHeight: 56.3, cutoutHeight: 50)],
                [2.5, 3], "悬空圆角岛顶边距: 取到半点")

    // 圆角:收起是整颗胶囊,往下长时不回缩、不小于孔高的一半。
    expectEqual([(40, 40), (79, 40), (279, 40), (30, 30), (50, 50), (89, 50)].map { (NotchIsland.cornerRadius(height: $0.0, cutoutHeight: $0.1) * 100).rounded() / 100 },
                [20, 20, 27.9, 15, 25, 25] as [CGFloat], "悬空圆角岛圆角: 收起 / 平时 / 展开")
    for cutout in [30, 40, 50] as [CGFloat] {
        let radii = stride(from: cutout, through: 320, by: 0.5).map { NotchIsland.cornerRadius(height: $0, cutoutHeight: cutout) }
        expectEqual(zip(radii, radii.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 <= 0.25 }, true,
                    "悬空圆角岛圆角: 孔高 \(cutout),从收起长到展开半径只增不减、没有跳变")
    }
    let profile = NotchOutline.cornerProfile(collapsedSetting: NotchOutline.notchRadiusSetting, expandedSetting: 6, collapsedHeight: 79,
                                             expandedHeight: 279, notchHeight: 40, isExpanded: false, floating: true)
    expectEqual([profile?.radius(height: 40), profile?.radius(height: 279)], [20, 6], "悬空圆角岛圆角: 跟随刘海是孔高的一半,固定值照用")
    expectEqual(NotchOutline.customRadiusRange(cardHeight: 40, notchHeight: 40, floating: true), 0...20,
                "悬空圆角岛圆角: 滑杆到卡片高的一半为止")

    // 卡片到屏幕顶边那条缝算卡片。
    expectEqual([CGPoint(x: 5, y: -2.5), CGPoint(x: 5, y: -3), CGPoint(x: 5, y: 9)].map(island.cardPoint),
                [CGPoint(x: 5, y: 0), CGPoint(x: 5, y: -3), CGPoint(x: 5, y: 9)], "悬空圆角岛命中: 上面那条缝算在卡片上")
    expectEqual(NotchIslandPlacement.none.cardPoint(CGPoint(x: 5, y: -1)), CGPoint(x: 5, y: -1), "岛屏命中: 不悬空时坐标不动")

    // 耳朵进度线:从顶边正对孔的地方绕一圈回到底边正中,不出卡片。
    let ring = NotchEarProgressPath(width: 252, height: 79, notchWidth: 59, notchHeight: 40, shoulder: 0, cardCornerRadius: 20, inset: 1,
                                    floating: true)
    expectEqual([ring.startX, ring.endX, ring.topY, ring.bottomY, ring.x, ring.cornerRadius], [126, 126, 1, 78, 1, 19],
                "悬空圆角岛进度线: 起点和终点都对着孔")
    let ringLength: CGFloat = 2 * (126 - 1 - 19) + (77 - 38) + .pi * 19
    expectEqual(abs(ring.length - ringLength) < 0.001, true, "悬空圆角岛进度线: 长度是半圈的周长")
    let capsule = NotchEarProgressPath(width: 151, height: 40, notchWidth: 59, notchHeight: 40, shoulder: 0, cardCornerRadius: 20, inset: 1,
                                       floating: true)
    expectEqual([capsule.cornerRadius, capsule.bottomY - capsule.topY], [19, 38], "悬空圆角岛进度线: 收起时沿着整颗胶囊")

    // 接线:外形、描边投影、位置、命中都从 island 取。
    let shape = app("UI/NotchCardModifiers.swift")
    let reveal = app("UI/NotchRevealShape.swift")
    let stage = app("UI/NotchEditorStage.swift")
    expectEqual(sourceHas(app("UI/NotchChromeSource.swift"), "cornerOverride: cornerOverride, floating: island.floats)")
                && sourceHas(app("UI/NotchCornerLive.swift"), ".card(notchHeight: notchHeight, corner: corner(live), floating: floating)")
                && sourceHas(sourceBody("func path(in rect: CGRect) -> Path", in: shape), "if floating {")
                && sourceHas(reveal, "floating: outline.floating)")
                && reveal.components(separatedBy: "floating: shape.floating)").count == 4, true,
                "悬空圆角岛接线: 卡片、出场裁剪、描边和投影同一个外形")
    expectEqual(sourceHas(controller, "y: window.frame.maxY - island.topMargin - cardHeight,")
                && sourceHas(controller, "+ margin + geo.island.topMargin)")
                && sourceHas(controller, "let local = island.cardPoint(CGPoint(x: screenPoint.x - frame.minX, y: frame.maxY - screenPoint.y))")
                && sourceHas(root, ".padding(.top, controller.island.topMargin)\n.contentShape(Rectangle())\n.onContinuousHover")
                && sourceHas(root, "point.y - controller.island.topMargin"), true,
                "悬空圆角岛接线: 窗口高、卡片位置和指针坐标都算上顶边距")
    expectEqual(sourceHas(stage, "+ chrome.expandedExtraHeightMax + chrome.island.topMargin")
                && sourceHas(stage, "(local.minY + chrome.island.topMargin) * scale")
                && sourceHas(stage, "windowEdgeOutline.padding(.top, chrome.island.topMargin)")
                && sourceHas(stage, "chrome.contentTopInset + 2 * chrome.island.topMargin")
                && sourceHas(stage, "let hole = NotchIsland.hole(cutoutHeight: chrome.contentTopInset)"), true,
                "悬空圆角岛接线: 编辑台预览跟真窗口摆在同一处")

    // 往下挪只有调试参数能给:没带时假装的那块屏和真屏幕的窗口顶边都贴着屏幕顶边。
    let plain = NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45)
    expectEqual([plain.drop == 0, plain == NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45, drop: 0),
                 plain == NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45, drop: 39)], [true, true, false],
                "岛屏往下挪: 不带就是 0")
    expectEqual([controller.components(separatedBy: "geo.drop").count - 1, controller.components(separatedBy: "drop: simulated.drop)").count - 1,
                 controller.components(separatedBy: "var drop: CGFloat = 0\n").count - 1], [1, 1, 1],
                "岛屏往下挪接线: 默认 0,只有假装岛屏那一支给值,只有窗口原点用它")

    // 判据只写一处:宽高比不在别的源码里另写一份。
    let geometry = sourceBody("static func geometry(for screen: NSScreen)", in: controller)
    expectEqual(sourceHas(geometry, "island: .resolve(cutoutWidth: notchWidth, cutoutHeight: notchHeight,\nmenuBarHeight: menuBarHeight(of: screen), floats: floatsIslandCard)")
                && sourceHas(controller, "NotchIsland.floatsCard(\nversion: Bundle.main")
                && sourceHas(geometry, "notchWidth: 0, island: .none)")
                && sourceHas(controller, "island = geo.island\nlet staysExpanded = touch.moved(from: previous, to: island, tapExpanded: tapExpanded)\n"
                             + "if tapExpanded != staysExpanded {\ntapExpanded = staysExpanded\nrefreshExpanded()\n}")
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
                && sourceHas(tap, "hovered: (cardHovered || editorialHovered) && !touch.isActive,")
                && sourceHas(tap, "sinceExpanded: touch.isActive ? now - expandedAt : nil)"), true,
                "灵动岛点按接线: 卡片空白处的点按进这里,就地编辑和声音面板开着时让开")
    expectEqual(sourceHas(intent, "if expanded, tapExpanded {\ntapExpanded = false\nhoverExpanded = true\n}")
                && sourceHas(reset, "guard expandedByUser else { return }\nhoverExpanded = false\ntapExpanded = false"), true,
                "灵动岛点按接线: 指针上来换成悬停撑着、离开照常收;窗口收走时清掉")

    // 手指这一段:只在岛屏上记,停着的指针不算悬停;编辑、面板关掉时重新计时。
    let noteTouch = sourceBody("private func noteTouch(", in: controller)
    let schedule = sourceBody("private func scheduleTouchClose()", in: controller)
    let window = sourceBody("override func sendEvent(_ event: NSEvent)", in: app("UI/NotchLyricsWindow.swift"))
    expectEqual(sourceHas(noteTouch, "guard island.isIsland,")
                && sourceHas(controller, "guard island.isIsland, touch.pointerMoved(")
                && sourceHas(intent, "|| editorialHovered) && !touch.isActive")
                && sourceHas(root, "if region == .card { controller.pointerMovedOnCard() } else { controller.pointerLeftCard() }")
                && controller.components(separatedBy: ".onTouchCandidate = { [weak self] event in self?.noteTouch(event) }").count == 3
                && sourceHas(window, ".directTouch, .gesture:\nonTouchCandidate?(event)")
                && sourceHas(noteTouch, "guard event.type == .directTouch || event.type == .gesture else { return }\nfor finger in event.touches("), true,
                "触屏收起接线: 刘海屏和无刘海屏不记手指;两处建窗都接上;停着的指针不算悬停;只对不抛异常的事件类型取触点")
    expectEqual(["func exitQuickEdit(", "private func soundPanelClosed(", "private func setMenuBarPanelHold("].map {
        sourceHas(sourceBody($0, in: controller), "scheduleTouchClose()")
    }, [true, true, true], "触屏收起接线: 就地编辑、声音面板、菜单栏面板关掉时重新计时")
    expectEqual(sourceHas(schedule, "guard touch.isActive, tapExpanded else { return }")
                && sourceHas(schedule, "asyncAfter(deadline: .now() + NotchTouchSession.closeDelay") && !schedule.contains("Timer"), true,
                "触屏收起接线: 一次性定时,不轮询")
    expectEqual(sourceHas(app("UI/NotchChromeSource.swift"), "islandEarGap: island.earGap)")
                && sourceHas(app("UI/NotchLyricsView+TopRow.swift"), "!controller.placesLyricsInTopRow && !yieldsToIsland)"), true,
                "收起让位接线: 卡片宽从岛屏几何取,收起时音浪贴外缘")
    notchTouchSessionChecks()
    notchIslandYieldChecks()
    notchIslandSteadyWidthChecks()
    notchIslandEarChecks()
    notchIslandLineChecks()
    menuBarYieldChecks()

    // 平时的宽度下限:真窗口、编辑台预览按它画,滑杆区间和读数不算它,设置不写。
    let chrome = app("UI/NotchPreviewChrome.swift")
    let recompute = sourceBody("private func recomputeGeometry(animate: Bool)", in: controller)
    expectEqual([sourceHas(recompute, "var steadyWidth = geo.island.displayWidth(\nnewSteady,\nminEarWidth: Self.islandMinEarWidth("),
                 sourceHas(recompute, "steady: steadyWidth,\nexpandedSetting: baseExpandedContentWidth)"),
                 sourceHas(chrome, "if yieldsToIsland {\nwidth = island.displayWidth(width, minEarWidth: NotchLyricsWindowController.islandMinEarWidth("),
                 sourceHas(sourceBody("private var widthValueText: String", in: stage), "chrome.steadyWidth(base: CGFloat(drawnBaseWidth), yieldsToIsland: false)")],
                [true, true, true, true], "平时让位接线: 真窗口和预览按下限画,编辑台读数报用户调的宽")
    expectEqual(["static func contentWidth(baseWidth: CGFloat, notchWidth: CGFloat,\n                             leftEar", "static func usableWidthRange("].map {
        sourceBody($0, in: controller).contains("island")
    } + ["static func effectiveWidth(", "static func commitWidths("].map { sourceBody($0, in: stage).contains("island") },
                [false, false, false, false], "平时让位接线: 滑杆区间、别处的读数和落盘都不看岛屏")
    // 「悬停时淡化」穿透过之后:岛屏换一扇没设过的新窗口,刘海屏照旧按指针位置管。
    let pass = app("UI/NotchLyricRowPassThrough.swift")
    let renew = sourceBody("private func renewWindowForTouch()", in: controller)
    let hole = place(59, 40, 45, true), flat = place(59, 40, 45, false), notch = place(179, 32, 33, true)
    expectEqual([hole, flat, notch, .none].map { p in
        [p.renewsWindow(pointer: .outside, touching: false), p.renewsWindow(pointer: .card, touching: true),
         p.renewsWindow(pointer: .card, touching: false)]
    }, [[true, true, false], [true, true, false], [false, false, false], [false, false, false]],
                "淡化后点按: 只有岛屏换窗口;鼠标还停在卡片上时不换,正用手指时指针停在哪都换")
    expectEqual([sourceHas(sourceBody("private func syncHitTesting()", in: pass), "scheduleRenewal(region: hit.region)"),
                 sourceHas(sourceBody("func begin()", in: pass), "cancelRenewal()"),
                 sourceHas(sourceBody("func replaceWindow(_ window: NSWindow, freshHitTesting: Bool)", in: pass),
                           "guard freshHitTesting else { return }\nmanagesHitTesting = false\ncancelRenewal()\nremoveMonitors()"),
                 sourceHas(controller, "return self.island.renewsWindow(pointer: region, touching: self.touch.isActive)"),
                 sourceHas(renew, "guard !isExpanded, !quickEditing, !soundPanelOpen, NSEvent.pressedMouseButtons == 0,"),
                 sourceHas(renew, "replacePanel(from: panel, freshHitTesting: true)")],
                Array(repeating: true, count: 6), "淡化后点按接线: 穿透结束后排一次换窗口,换完不再按指针位置管、监听卸掉;展开着、按着时不换")
    expectEqual(sourceHas(sourceBody("private func touchPresenceChanged()", in: controller), "refreshLyricPassThrough()")
                && sourceHas(sourceBody("func pointerMovedOnCard()", in: controller),
                             "if passThroughHit(at: hoverPointer)?.region == .passThrough {\ncardHovered = false\npassThrough?.begin()\n}"), true,
                "淡化后点按接线: 手指按下时退出穿透,鼠标真的动了再回到淡化")
}

/// 「菜单栏正中」的歌词让开系统灵动岛放歌时盖住的那一段,由 `runNotchIslandTests` 接着跑。
private func menuBarYieldChecks() {
    // 系统灵动岛放歌时最宽 148(05 章决策 220),离中线 74。
    let systemHalf: CGFloat = 74, lyric: CGFloat = 220
    for screen in [1512, 1736] as [CGFloat] {
        let mid = screen / 2, cutout = mid - 29.5...mid + 29.5
        let notch = NotchIsland.menuBarYield(cutout: cutout, cutoutHeight: 40)
        expectEqual(notch, mid - 70...mid + 70, "正中让位: 屏宽 \(screen),59×40 的孔让开以孔居中的 140")
        for (menus, items, name) in [(300, screen - 200, "右段宽"), (200, screen - 400, "左段宽")] as [(CGFloat, CGFloat, String)] {
            let span = MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: screen, menusMaxX: menus, statusItemsMinX: items, notch: notch)
            let x = span.map { MenuBarCenterLayout.originX(width: lyric, screenMidX: mid, span: $0) } ?? mid
            let gap = x > mid ? x - mid : mid - (x + lyric)
            expectEqual([gap >= systemHalf, gap <= systemHalf + 13], [true, true], "正中让位: 屏宽 \(screen)、\(name),歌词离中线 \(gap),盖不到也不离太远")
        }
    }
    let offset = NotchIsland.menuBarYield(cutout: 2000...2059, cutoutHeight: 40)
    expectEqual(offset, 1959.5...2099.5, "正中让位: 按孔的中心居中,不看屏幕中线")
    expectEqual([0.75, 1.25].map { (s: CGFloat) -> CGFloat in
        let yield = NotchIsland.menuBarYield(cutout: 0...59 * s, cutoutHeight: 40 * s)
        return (yield.upperBound - yield.lowerBound) / s
    }.allSatisfy { abs($0 - 140) < 1 }, true, "正中让位: 换显示缩放时跟着孔宽变")

    // 刘海屏:原样返回,歌词能放的那一段逐数不变。
    for (width, height) in [(165, 29), (179, 32), (185, 32), (185, 33), (185, 34), (208, 38), (220, 38), (252, 44)] as [(CGFloat, CGFloat)] {
        let notch = 756 - width / 2...756 + width / 2
        expectEqual(NotchIsland.menuBarYield(cutout: notch, cutoutHeight: height), notch, "正中让位: \(width)×\(height) 的刘海原样")
    }
    expectEqual([179, 185, 220].map { (width: CGFloat) in
        MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1512, menusMaxX: 300, statusItemsMinX: 1300,
                                       notch: NotchIsland.menuBarYield(cutout: 756 - width / 2...756 + width / 2, cutoutHeight: 32))
    }, [861.5...1284, 864.5...1284, 882...1284], "正中让位: 179 / 185 / 220 宽的刘海,歌词仍离刘海 16")

    let simulated = NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45)
    expectEqual(simulated.cutout(in: CGRect(x: 1512, y: 0, width: 1736, height: 1000)), 2350.5...2409.5, "正中让位: 假装的孔在屏幕正中")

    // 接线:只有正中歌词的摆位用让位的那一段,判断状态栏项位置和诊断照旧读真孔。
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let app = { (path: String) in
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
    }
    let center = app("MenuBar/MenuBarCenterLyrics.swift")
    let trueCutout = sourceBody("static func notchRange(of screen: NSScreen)", in: center)
    expectEqual([sourceHas(sourceBody("static func yieldRange(of screen: NSScreen)", in: center),
                           "return notchRange(of: screen).map { NotchIsland.menuBarYield(cutout: $0, cutoutHeight: screen.safeAreaInsets.top) }"),
                 !trueCutout.isEmpty && !trueCutout.contains("menuBarYield") && !trueCutout.contains("simulatedIsland"),
                 app("MenuBar/MenuBarStatusItem.swift").contains("notch: MenuBarCenterLyrics.notchRange(of: $0)"),
                 app("Settings/ScreenGeometryDiagnostics.swift").contains("notchRange: MenuBarCenterLyrics.notchRange(of: screen)")],
                [true, true, true, true], "正中让位接线: 正中歌词读 yieldRange,真孔那份不变")
    expectEqual(sourceCount(app("Settings/DebugDeepLinks.swift"), "MenuBarCenterLyrics.simulatedIsland = "), 2,
                "正中让位接线: debug/notch-island 和收尾都管到正中歌词")
}
