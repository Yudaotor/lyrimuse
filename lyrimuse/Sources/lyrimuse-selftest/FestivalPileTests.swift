import AppKit
import LyrimuseCore
import LyrimuseOrnament
import QuartzCore

// 设置卡片边上的节日堆积:八张表都读得懂、画出来不超过卡片间距也不压到卡片里的字、成堆而不是等距一排、越堆越多且先来的不挪位;
// 慢钟长满自停,减弱动态效果只剩静止一层,窗口看不见时停,不吃点击,别的窗口里不堆,离得远的不画;接线。见 14 章第 12 节。

/// 等到 `done`,最多 10 秒。
@MainActor private func wait(_ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 10)
    while !done(), Date() < deadline { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005)) }
}

/// 一张带子的不透明度,第 0 行在最上面。
private struct Ink {
    let width: Int, height: Int
    var alpha: [UInt8]
    /// 每一列有几行画着东西。
    private(set) var columns: [Int] = []

    init(_ image: CGImage?) {
        guard let image else { (width, height, alpha) = (0, 0, []); return }
        (width, height) = (image.width, image.height)
        alpha = [UInt8](repeating: 0, count: width * height)
        CGContext(data: &alpha, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        columns = [Int](repeating: 0, count: width)
        alpha.withUnsafeBufferPointer { a in
            columns.withUnsafeMutableBufferPointer { c in for i in a.indices where a[i] > 128 { c[i % width] += 1 } }
        }
    }

    func peak(row: Int) -> UInt8 { alpha.isEmpty ? 255 : alpha[(row * width)..<((row + 1) * width)].max() ?? 0 }
    var solid: Int { columns.reduce(0, +) }
}

func runFestivalPileTests() {
    let festivals = SeasonalEasterEgg.Festival.allCases

    // ---- 画出来的样子 ----
    for festival in festivals {
        let name = "卡片堆积(\(festival.rawValue))"
        for dark in [false, true] {
            expectEqual(PileStyle(festival, dark: dark).faults, 0, "\(name): 表里没有读不懂的地方(深色 \(dark))")
        }
        let style = PileStyle(festival, dark: false)
        func ink(_ seed: UInt64, _ amount: CGFloat, width: CGFloat = 600, keep: [CGFloat]? = nil) -> Ink {
            Ink(PileDrawing(style: style, radius: 18, width: width, seed: seed, amount: amount, keep: keep).image())
        }
        var outer: UInt8 = 0, inner: UInt8 = 0, gaps: [Int] = [], uneven = 0.0
        for seed in UInt64(0)..<4 {
            let full = ink(seed, 1), rows = [0, full.height - 1]
            outer = max(outer, full.peak(row: style.hangs ? rows[1] : rows[0]))
            inner = max(inner, full.peak(row: style.hangs ? rows[0] : rows[1]))
            // 每段空白多宽(2 倍像素)。
            let runs = full.columns.map { $0 == 0 }.split(separator: false).map(\.count).dropFirst().dropLast().filter { $0 >= 12 }
            gaps.append(runs.count)
            let mean = Double(runs.reduce(0, +)) / Double(max(runs.count, 1))
            let spread = (runs.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(max(runs.count, 1))).squareRoot() / max(mean, 1)
            uneven += spread / 4
        }
        // 带子只有卡片间距那么高,画到最外一行就是被切掉了;最里一行空着,字从再往里 4pt 才开始。
        expectEqual([outer < 90, inner < 90], [true, true], "\(name): 不超过卡片间距,也不往卡片里伸(最外 \(outer),最里 \(inner))")
        if festival == .christmas {
            expectEqual(gaps.allSatisfy { $0 == 0 }, true, "\(name): 雪连成一片")
        } else {
            expectEqual([gaps.min()! >= 3, uneven > 0.3], [true, true], "\(name): 成堆、中间空着,空多宽不一样(空 \(gaps) 段,参差 \(uneven))")
        }
        let grown = [0, 0.3, 0.6, 1].map { ink(3, $0).solid }
        expectEqual([grown[0] == 0, grown[1] > 0, grown[1] < grown[2], grown[2] < grown[3]], [true, true, true, true], "\(name): 越堆越多(\(grown))")
        let few = ink(3, 0.6), many = ink(3, 1)
        let moved = zip(few.alpha, many.alpha).reduce(0) { $0 + ($1.0 > 200 && $1.1 < 100 ? 1 : 0) }
        expectEqual(moved, 0, "\(name): 先来的不挪位")
        // 扫掉左边一半,右边一个像素都不少。
        let keep = (0..<302).map { CGFloat($0 < 150 ? 0 : 1) }, swept = ink(3, 1, keep: keep)
        let left = swept.columns[..<560].reduce(0, +), right = zip(swept.columns[660...], many.columns[660...]).allSatisfy { $0 == $1 }
        expectEqual([left, right ? 1 : 0], [0, 1], "\(name): 扫过的地方掉光,别处不动")
        expectEqual(ink(5, 1, width: 30).solid, 0, "\(name): 窄得放不下就不画")
    }

    MainActor.assumeIsolated { checkPileViews() }

    // ---- 接线 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOfFile: sources.appendingPathComponent(rel).path, encoding: .utf8)) ?? "")
        }
        let module = ["PileTables", "PileDrawing", "FestivalPileView"].map { code("LyrimuseOrnament/\($0).swift") }
        expectEqual(module.contains("") || module.contains { $0.contains("TimelineView") || $0.contains("CADisplayLink") || $0.contains("import SwiftUI") || $0.contains("NSImage") },
                    false, "卡片堆积: 不逐帧画、不带图片")
        let card = sourceBody("struct SettingsCard<Content: View>", in: code("lyrimuse/Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(card, ".festivalPile(cornerRadius: cornerRadius, inSheet: inSheet) .settingsCardBackground("), true, "卡片堆积: 垫在卡片内容后面、玻璃之前")
        let glue = code("lyrimuse/Settings/FestivalPile.swift")
        expectEqual([sourceHas(glue, "content.background(alignment: hangs ? .bottom : .top) { if let festival, !inSheet { FestivalPileHost("),
                     sourceHas(glue, ".id(festival)"), sourceHas(glue, ".allowsHitTesting(false)"), sourceHas(glue, ".accessibilityHidden(true)"),
                     sourceHas(glue, "@Environment(\\.settingsFestival) private var festival"),
                     sourceHas(glue, "view.update(reduceMotion: reduceMotion, windowVisible: windowVisible)"),
                     sourceHas(glue, "@Environment(\\.previewHostVisible) private var windowVisible"),
                     sourceHas(glue, "@Environment(\\.accessibilityReduceMotion) private var reduceMotion")],
                    [true, true, true, true, true, true, true, true], "卡片堆积: 不在节日、在 sheet 里就不建,换节日换一层,看窗口可见性和减弱动态效果")
        expectEqual(sourceHas(code("lyrimuse/SettingsView.swift"), "surface.attach(window) FestivalPileKeeper.shared.host = window"), true, "卡片堆积: 只登记设置窗口")
    }
}

/// 慢钟和视图:真的 `FestivalPileView`、真的滚动区,窗口不显示出来。
@MainActor private func checkPileViews() {
    // 40 张卡的长页,窗口高 600、不显示出来。
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600)), page = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 4000))
    scroll.documentView = page
    window.contentView = scroll
    let keeper = FestivalPileKeeper(interval: 0.05, restartAfter: 0.2)
    func add(_ count: Int, _ festival: SeasonalEasterEgg.Festival = .christmas) -> [FestivalPileView] {
        (0..<count).map { i in
            let view = FestivalPileView(festival: festival, radius: 18, keeper: keeper, seed: UInt64(i))
            view.frame = NSRect(x: 20, y: CGFloat(i) * 100, width: 600, height: PileDrawing.reach + PileDrawing.lip)
            page.addSubview(view)
            view.layoutSubtreeIfNeeded()
            return view
        }
    }
    func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12)) }
    func number(_ key: String) -> Int { keeper.debugState[key] as? Int ?? -1 }
    var views: [FestivalPileView] = []
    /// 等停了表、后台排着的也都画完。
    func rest() { wait { !keeper.growing && !views.contains(where: \.baking) } }

    expectEqual([keeper.growing, number("piles") == 0, number("bitmapKB") == 0], [false, true, true], "卡片堆积: 没有卡来登记就没有计时器、没有位图")
    views = add(3)
    settle()
    expectEqual([number("piles"), number("drawn"), keeper.growing ? 1 : 0], [3, 0, 0], "卡片堆积: 不在设置窗口里(浮层、sheet)就不画、不走表")
    views.forEach { $0.removeFromSuperview() }

    keeper.host = window
    views = add(40)
    wait { views[0].falling }
    expectEqual([keeper.growing, views[0].falling, views[0].moving], [true, true, true], "卡片堆积: 开窗后在长、边上在落")
    wait { number("drawn") >= 6 }
    expectEqual([views[0].hitTest(NSPoint(x: 100, y: 5)) == nil, page.hitTest(NSPoint(x: 100, y: 5)) === page], [true, true], "卡片堆积: 不吃点击,点到的是下面的东西")
    let drawn = number("drawn")
    expectEqual([drawn >= 6, drawn <= 12, views[39].picture == nil, views[39].trackingAreas.isEmpty], [true, true, true, true], "卡片堆积: 只画看得见的和附近的(\(drawn) 张)")

    rest()
    let ticks = keeper.ticks, bakes = number("bakes")
    expectEqual([keeper.amount == 1, keeper.growing, views[0].falling], [true, false, false], "卡片堆积: 长满自己停表,边上也不再落")
    settle()
    expectEqual([keeper.ticks, number("bakes")], [ticks, bakes], "卡片堆积: 停了之后不再走、不再画")

    scroll.contentView.scroll(to: NSPoint(x: 0, y: 3400))
    wait { views[39].picture != nil }
    expectEqual([views[39].picture != nil, views[0].picture == nil, views[39].amount == 1], [true, true, true], "卡片堆积: 滚过去的画上、一画就是满的,滚远的放掉")
    scroll.contentView.scroll(to: .zero)
    wait { views[0].picture != nil }

    rest()
    let before = views[0].picture
    views[0].updateTrackingAreas()
    expectEqual([views[0].trackingAreas.count, views[0].trackingAreas.first?.options.contains([.mouseMoved, .activeInKeyWindow, .inVisibleRect]) == true ? 1 : 0], [1, 1],
                "卡片堆积: 跟踪区只装一块,只在窗口是当前窗口时认")
    views[0].shake(at: 300)
    expectEqual([keeper.growing, views[1].amount == 1], [true, true], "卡片堆积: 扫过之后重新走表补上")
    wait { views[0].picture !== before }
    let was = Ink(before).columns, now = Ink(views[0].picture).columns
    expectEqual([was[600] - now[600] > 4, zip(was[720...], now[720...]).allSatisfy { $0 == $1 }], [true, true], "卡片堆积: 扫过那一段当场掉下来,别处不动")
    rest()
    expectEqual([keeper.growing, keeper.ticks > ticks], [false, true], "卡片堆积: 补齐了又停")

    // 减弱动态效果:静止一层,不长、不落、不抖。
    views.forEach { $0.update(reduceMotion: true, windowVisible: true) }
    settle()
    rest()
    let still = views[0].picture, stillTicks = keeper.ticks
    views[0].shake(at: 300)
    keeper.perform(.auto)
    settle()
    expectEqual([still != nil, views[0].picture === still, views[0].amount < 1, views[0].moving, views[0].falling, keeper.growing, keeper.ticks == stillTicks,
                 views[0].trackingAreas.isEmpty],
                [true, true, true, false, false, false, true, true], "卡片堆积: 减弱动态效果时只留静止的一层")
    views.forEach { $0.update(reduceMotion: false, windowVisible: true) }
    expectEqual([keeper.growing, views[0].moving], [true, true], "卡片堆积: 关掉减弱动态效果接着长")

    // 窗口看不见:停表、不落,画好的留着。
    wait { views[0].picture !== still }
    views.forEach { $0.update(reduceMotion: false, windowVisible: false) }
    settle()
    rest()
    let hiddenTicks = keeper.ticks, hiddenAmount = keeper.amount, hidden = views[0].picture
    settle()
    expectEqual([keeper.growing, views[0].falling, keeper.ticks == hiddenTicks, hidden != nil && views[0].picture === hidden], [false, false, true, true],
                "卡片堆积: 窗口看不见时停表、不落、不画")
    views.forEach { $0.update(reduceMotion: false, windowVisible: true) }
    expectEqual([keeper.growing, keeper.amount >= hiddenAmount], [true, true], "卡片堆积: 重新看得见接着长,不从头来")

    // 调试深链。
    keeper.perform(.thickness(60))
    settle()
    rest()
    expectEqual([keeper.amount == 0.6, keeper.growing, views[0].amount == 0.6, views[0].falling], [true, false, true, false], "卡片堆积: 定死厚度就不再长")
    keeper.perform(.thickness(100))

    // 切页:旧的走新的来,厚度接着;关窗久了从头来。
    views.forEach { $0.removeFromSuperview() }
    expectEqual([number("piles"), views[0].picture == nil ? 1 : 0, keeper.growing ? 1 : 0], [0, 1, 0], "卡片堆积: 摘下来时位图放掉、表停了")
    keeper.perform(.auto)
    views = add(3, .halloween)
    wait { keeper.amount > 0.6 }
    views.forEach { $0.removeFromSuperview() }
    let left = keeper.amount
    views = add(3, .halloween)
    expectEqual(keeper.amount == left, true, "卡片堆积: 切页接着长")
    views.forEach { $0.removeFromSuperview() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    views = add(3, .halloween)
    expectEqual(keeper.amount < 0.4, true, "卡片堆积: 关窗再开从薄薄一层重新长")
    wait { views[0].picture != nil }
    // 改宽度:停下来按新宽度重画一次。
    let old = views[0].picture
    views[0].frame.size.width = 480
    views[0].layoutSubtreeIfNeeded()
    views[0].frame.size.width = 500
    views[0].layoutSubtreeIfNeeded()
    wait { views[0].picture?.width == 1000 }
    expectEqual([old?.width, views[0].picture?.width], [1200, 1000], "卡片堆积: 改宽度后按停下来的宽度重画")
    views.forEach { $0.removeFromSuperview() }
}
