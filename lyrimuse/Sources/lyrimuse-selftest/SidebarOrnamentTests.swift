import AppKit
import LyrimuseCore
import LyrimuseOrnament
import QuartzCore

// 设置侧栏底部的节日摆件:让位三档的边界、八张表都读得懂、静止没有动画、点击与连点上限、减弱动态效果只动明暗、
// 播完和半路收干净、只有摆件本身接点击、换节日换档换可见性、不在节日里不搭图层。见 14 章第 12 节。
private typealias Fit = SeasonalEasterEgg.SidebarOrnamentFit

/// 后台画好、挂上来为止,最多等 3 秒。
private func waitForOrnament(_ view: FestivalOrnamentView, until ready: (FestivalOrnament?) -> Bool = { $0 != nil }) {
    let deadline = Date(timeIntervalSinceNow: 3)
    while !ready(view.ornament), Date() < deadline { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
}

private func mouseDown() -> NSEvent {
    NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}

func runSidebarOrnamentTests() {
    let festivals = SeasonalEasterEgg.Festival.allCases

    // ---- 让位:原尺寸 136、缩小版 0.7 倍,最后一行下面都至少留 12 ----
    do {
        expectEqual([400, 148, 147.9, 107.2, 107.1, 0, -.infinity].map { Fit.pick(space: $0) },
                    [.full, .full, .compact, .compact, .hidden, .hidden, .hidden],
                    "侧栏摆件: 余高 148 起原尺寸,107.2 起缩小版,再矮和还没量到都不画")
        expectEqual([Fit.full.height, Fit.compact.height, Fit.hidden.height].map { ($0 * 10).rounded() / 10 }, [136, 95.2, 0],
                    "侧栏摆件: 三档各占多高")
        expectEqual(SeasonalEasterEgg.OrnamentAct.allCases.map { "\($0.rawValue) \($0.fit.changes) \($0.fit.forced?.rawValue ?? "-")" },
                    ["click false -", "reduced false -", "hover false -", "leave false -", "compact true compact", "hidden true hidden", "auto true -"],
                    "侧栏摆件: 调试深链里只有 compact、hidden、auto 动档位")
    }

    // ---- 八件:表读得懂、位图不大、点击动起来又收干净 ----
    for festival in festivals {
        let name = "侧栏摆件(\(festival.rawValue))"
        for dark in [false, true] {
            let art = FestivalOrnament.paint(festival, dark: dark)
            expectEqual(art.faults, 0, "\(name): 表里没有读不懂的地方(深色 \(dark))")
            expectEqual((500_000...2_000_000).contains(art.bytes), true, "\(name): 位图在 2 MB 以内(\(art.bytes))")
        }
        let piece = FestivalOrnament(FestivalOrnament.paint(festival, dark: false))
        let rest = piece.census
        expectEqual([rest.animations, piece.playing ? 1 : 0], [0, 0], "\(name): 静止时没有任何动画")

        piece.pointer(inside: true, reduced: false)
        expectEqual(piece.animatedKeyPaths.contains("transform.translation.y"), true, "\(name): 悬停浮起来")
        let now = CACurrentMediaTime()
        expectEqual(piece.click(at: now, reduced: false), .played, "\(name): 点一下开播")
        expectEqual((3.79...4.41).contains(piece.endsAt - now), true, "\(name): 播 3.8～4.4 秒")
        let first = piece.census
        expectEqual(first.layers > rest.layers && first.animations > 20, true, "\(name): 播起来有粒子有动作(\(first))")
        expectEqual((0..<6).map { _ in piece.click(at: now + 1, reduced: false) },
                    [.encored, .encored, .encored, .ignored, .ignored, .ignored], "\(name): 正在播时再点只加粒子,最多 3 次")
        expectEqual(piece.census.layers > first.layers, true, "\(name): 加的是粒子")
        expectEqual((4.19...4.41).contains(piece.endsAt - now), true, "\(name): 不重头播,最多延到加的粒子落完")
        piece.finish(reduced: false)
        expectEqual([piece.census.layers, piece.census.animations, piece.encores], [rest.layers, 0, 0], "\(name): 播完不留粒子和动画")

        piece.reset()
        _ = piece.click(reduced: false)
        piece.pointer(inside: true, reduced: false)
        piece.reset()
        expectEqual([piece.census.layers, piece.census.animations, piece.playing ? 1 : 0], [rest.layers, 0, 0], "\(name): 播到一半收也收得干净")

        // 减弱动态效果:悬停和点击都只许动不透明度,再点不加粒子。
        piece.pointer(inside: true, reduced: true)
        expectEqual(Set(piece.animatedKeyPaths), ["opacity"], "\(name): 减弱动态效果时悬停只透光,不位移")
        piece.reset()
        expectEqual([piece.click(reduced: true), piece.click(reduced: true)], [.played, .ignored], "\(name): 减弱动态效果时点得动,再点不加")
        expectEqual(Set(piece.animatedKeyPaths), ["opacity"], "\(name): 减弱动态效果时点击只变明暗")
        expectEqual(piece.census.layers, rest.layers, "\(name): 减弱动态效果时没有粒子")
    }

    // ---- 宿主视图:只有摆件接点击,换来换去都收干净 ----
    do {
        // y 朝上的 205×742 侧栏,摆件贴底。
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 205, height: 742))
        let view = FestivalOrnamentView(frame: NSRect(x: 0, y: 0, width: 205, height: 136))
        sidebar.addSubview(view)
        expectEqual([view.ornament == nil, view.layer?.sublayers?.isEmpty ?? true], [true, true], "侧栏摆件: 没说是哪个节日就不搭图层")
        var clicks: [FestivalOrnament.Click] = []
        view.onClick = { clicks.append($0) }
        func update(_ festival: SeasonalEasterEgg.Festival = .christmas, _ fit: Fit = .full, visible: Bool = true) {
            view.update(festival: festival, fit: fit, windowVisible: visible, reduceMotion: false)
        }
        update()
        expectEqual(view.ornament == nil, true, "侧栏摆件: 位图放后台画,主线程当场不等")
        waitForOrnament(view)
        let restLayers = view.ornament?.census.layers
        func hits(_ x: CGFloat, _ y: CGFloat) -> Bool { view.hitTest(NSPoint(x: x, y: y)) === view }
        expectEqual([hits(102, 60), hits(102, 120), hits(20, 60), hits(190, 60), hits(102, 133), hits(102, 300)],
                    [true, true, false, false, false, false], "侧栏摆件: 摆件本身接点击,两边、上面的空白和菜单行都不接")
        expectEqual([view.acceptsFirstResponder, view.acceptsFirstMouse(for: nil), view.isAccessibilityElement(), view.mouseDownCanMoveWindow],
                    [false, false, false, false], "侧栏摆件: 不拿键盘焦点,后台窗口的第一下只激活窗口,读屏跳过")

        view.mouseDown(with: mouseDown())
        expectEqual([clicks == [.played], view.ornament?.playing == true], [true, true], "侧栏摆件: 点击开播")
        update(visible: false)
        expectEqual([view.ornament?.playing == false, view.ornament?.census.animations == 0, view.ornament?.census.layers == restLayers],
                    [true, true, true], "侧栏摆件: 窗口看不见时停播、收干净")
        view.mouseDown(with: mouseDown())
        expectEqual(clicks.count, 1, "侧栏摆件: 窗口看不见时不开播")

        update()
        view.mouseDown(with: mouseDown())
        update(.christmas, .compact)
        view.frame.size.height = Fit.compact.height
        view.layoutSubtreeIfNeeded()
        expectEqual([view.ornament?.playing == false, view.ornament?.census.animations == 0], [true, true], "侧栏摆件: 改窗口高度跨档时停播、收干净")
        expectEqual([hits(102, 60), hits(102, 92), hits(60, 60), hits(150, 60)], [true, false, false, false], "侧栏摆件: 缩小版接点击的范围跟着缩小")

        update()
        view.frame.size.height = Fit.full.height
        view.mouseDown(with: mouseDown())
        let old = view.ornament
        update(.halloween)
        expectEqual([view.ornament == nil, old?.playing == false, old?.census.animations == 0, old?.root.superlayer == nil],
                    [true, true, true, true], "侧栏摆件: 换节日时旧的当场摘掉、收干净")
        waitForOrnament(view)
        expectEqual(view.ornament?.art.festival, .halloween, "侧栏摆件: 换上新节日那件")

        view.appearance = NSAppearance(named: .darkAqua)
        waitForOrnament(view) { $0?.art.dark == true }
        expectEqual(view.ornament?.art.dark, true, "侧栏摆件: 换深色外观重画")

        view.mouseDown(with: mouseDown())
        let last = view.ornament
        view.clear()
        expectEqual([view.ornament == nil, last?.census.animations == 0, view.layer?.sublayers?.isEmpty ?? true], [true, true, true],
                    "侧栏摆件: 摘下来时图层和位图都放掉")
    }

    // ---- 接线 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOfFile: sources.appendingPathComponent(rel).path, encoding: .utf8)) ?? "")
        }
        let module = ["FestivalOrnament", "FestivalOrnamentView", "OrnamentBook", "OrnamentPen", "OrnamentTables"].map { code("LyrimuseOrnament/\($0).swift") }
        expectEqual(module.contains(""), false, "侧栏摆件: 读得到模块源码")
        expectEqual(module.contains { $0.contains("TimelineView") || $0.contains("CADisplayLink") || $0.contains("import SwiftUI") || $0.contains("NSImage") },
                    false, "侧栏摆件: 动画交给 Core Animation,不逐帧算;不带图片")
        let settings = code("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(settings, ".overlay(alignment: .bottom) { if !isSearchingSettings, !closedContent.released, let festival = seasonal.festival { FestivalSidebarFooter(festival: festival, layout: seasonal.sidebarLayout) } }"),
                    true, "侧栏摆件: 盖在列表外层、贴底,不在节日、搜索时、窗口关着时整块没有")
        expectEqual(sourceHas(settings, ".onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { seasonal.sidebarLayout.update(lastRowBottom: $0) } .tag(SettingsSidebarItem.labs)"),
                    true, "侧栏摆件: 量的是侧栏最后一行(实验室)的下沿")
        let footer = sourceBody("struct FestivalSidebarFooter", in: code("lyrimuse/Settings/FestivalSidebarDecor.swift"))
        expectEqual([sourceHas(footer, ".allowsHitTesting(false) .overlay { if layout.fit != .hidden { FestivalOrnamentHost("),
                     sourceHas(footer, ".accessibilityHidden(true)"),
                     sourceHas(footer, "@Environment(\\.previewHostVisible) private var windowVisible"),
                     sourceHas(footer, "@Environment(\\.accessibilityReduceMotion) private var reduceMotion")],
                    [true, true, true, true], "侧栏摆件: 空框不吃点击,放不下时不搭,读屏跳过,看窗口可见性和减弱动态效果")
    }
}
