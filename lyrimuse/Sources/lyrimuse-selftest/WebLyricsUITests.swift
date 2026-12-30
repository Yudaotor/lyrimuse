import Foundation
import JavaScriptCore
import LyrimuseCore

/// 网页歌词的界面规则:副屏停播底色、断线提示什么时候出来、OBS 竖版画布的比例、设置里端口填错和二维码单独一组。
@MainActor
func runWebLyricsUITests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? "" }
    let page = read("WebLyrics/WebLyricsPages.swift")
    func slice(_ from: String, _ to: String) -> String {
        guard let a = page.range(of: from), let b = page.range(of: to, range: a.upperBound..<page.endIndex) else { return "" }
        return String(page[a.lowerBound..<b.lowerBound]).replacingOccurrences(of: "\\\\", with: "\\")
    }

    // ---- 副屏的底 ----
    do {
        expectEqual([WebLyricsBackdropFill.resolve(followsArtwork: true, isIdle: true, hasLayers: false), .resolve(followsArtwork: true, isIdle: true, hasLayers: true)],
                    [.idleDark, .idleDark], "副屏底色: 停播固定深色,留着上一首的封面背景也一样")
        expectEqual([WebLyricsBackdropFill.resolve(followsArtwork: true, isIdle: false, hasLayers: false), .resolve(followsArtwork: true, isIdle: false, hasLayers: true)],
                    [.windowBackground, .artwork], "副屏底色: 在放歌还没有封面时照旧画窗口底色,有了画封面背景")
        expectEqual([WebLyricsBackdropFill.resolve(followsArtwork: false, isIdle: true, hasLayers: false), .resolve(followsArtwork: false, isIdle: false, hasLayers: true)],
                    [.custom, .custom], "副屏底色: 自己选的纯色 / 渐变放不放歌都照用")
        expectEqual(WebLyricsBackdropFill.idleGray < 0.2, true, "副屏底色: 停播那一档是深色")
        let screen = strippingCommentLines(read("WebLyrics/WebLyricsScreen.swift"))
        expectEqual(sourceHas(sourceBody("private var hasArtworkBackground: Bool {", in: screen), "if backdropFill == .idleDark { return true }"), true,
                    "副屏底色(契约): 停播时字按深底取浅色")
        let apply = sourceBody("private func applyBackground(", in: screen)
        expectEqual(sourceHas(apply, "if fill == .artwork, let layers = playback.windowBackgroundLayers {")
                    && sourceHas(apply, "let c = fill == .idleDark ? NSColor(srgbRed: WebLyricsBackdropFill.idleGray,")
                    && sourceHas(apply, ": resolved(Color(nsColor: .windowBackgroundColor)).cgColor"), true,
                    "副屏底色(契约): 停播画固定的深色,别的时候画窗口底色")
    }

    // ---- 断线提示:把那一段切出来在 JavaScriptCore 里跑,时钟和定时器用桩 ----
    do {
        let source = slice("          const NOTICE_DELAY", "          // ---- 断线提示到此")
        // `outage`:App 断开多少毫秒后又能连上(连上那一刻出新画面);nil = 一直连不上。返回提示出现、收起的时刻和重连的时刻。
        func run(outage: Double?, until: Double, staleFrameAt: Double? = nil) -> (shown: [Int], hidden: [Int], connects: [Int]) {
            let ctx = JSContext()
            ctx?.evaluateScript("""
            var clock = 0, timers = [], nextID = 1, log = [], connects = [];
            function setTimeout(f, ms) { timers.push({ id: nextID, at: clock + ms, f: f }); return nextID++; }
            function clearTimeout(id) { timers = timers.filter((t) => t.id !== id); }
            var node = { textContent: '', on: false, classList: {
              add() { if (!node.on) { node.on = true; log.push(['on', clock]); } },
              remove() { if (node.on) { node.on = false; log.push(['off', clock]); } },
              contains() { return node.on; } } };
            var document = { getElementById() { return node; } };
            var T = { reconnecting: 're', connecting: 'co' }, ws = { readyState: 1 }, outage = \(outage.map { String($0) } ?? "Infinity");
            function connect() {
              connects.push(clock);
              if (clock >= outage) { ws = { readyState: 1 }; frameShown(); } else { ws = { readyState: 3 }; linkLost(); }
            }
            function advance(to) {
              for (;;) {
                const due = timers.filter((t) => t.at <= to).sort((a, b) => a.at - b.at)[0];
                if (!due) break;
                timers = timers.filter((t) => t.id !== due.id);
                clock = due.at;
                due.f();
              }
              clock = to;
            }
            """)
            ctx?.evaluateScript(source)
            ctx?.evaluateScript("ws = { readyState: 3 }; linkLost();")
            if let staleFrameAt { ctx?.evaluateScript("advance(\(staleFrameAt)); frameShown();") }
            ctx?.evaluateScript("advance(\(until));")
            guard ctx?.exception == nil, let log = ctx?.evaluateScript("log")?.toArray() as? [[Any]] else { return ([-1], [-1], []) }
            func times(_ kind: String) -> [Int] { log.filter { $0.first as? String == kind }.compactMap { ($0.last as? NSNumber)?.intValue } }
            return (times("on"), times("off"), (ctx?.evaluateScript("connects")?.toArray() as? [NSNumber] ?? []).map(\.intValue))
        }
        for outage in [100.0, 400, 700, 950] {
            let r = run(outage: outage, until: 20_000)
            expectEqual([r.shown, r.hidden], [[], []], "断线提示: 断开 \(Int(outage)) 毫秒就连回来的不闪")
        }
        let real = run(outage: 5_000, until: 20_000)
        expectEqual(real.shown, [1_500], "断线提示: 断开满 1.5 秒出来一次,重连期间不反复闪")
        expectEqual(real.hidden.count == 1 && real.hidden[0] >= 5_000 && real.hidden[0] <= 9_000, true, "断线提示: 连回来、新画面到了就收")
        expectEqual(run(outage: nil, until: 3_000, staleFrameAt: 200).shown, [1_500], "断线提示: 断开后接着放完的旧帧不算连回来")
        let dead = run(outage: nil, until: 120_000).connects
        expectEqual(zip(dead.dropFirst(), dead).map { $0 - $1 }.suffix(3).map { $0 }, [10_000, 10_000, 10_000], "断线提示: 一直连不上时隔 10 秒试一次")
        expectEqual(dead.filter { $0 <= 1_000 }.count, 3, "断线提示: 头一秒里试三次")
        expectEqual(sourceHas(page, "if (ws === socket) linkLost();") && sourceCount(page, "frameShown();") == 2
                    && sourceHas(page, "function connect() { clearTimeout(retryTimer);"), true,
                    "断线提示(契约): 断开走 linkLost,两条放帧的路都报 frameShown,重连前撤掉排着的那次")
        expectEqual(sourceHas(page, "#notice.on { opacity: 1; visibility: visible; }") && sourceHas(page, "background: rgba(0,0,0,.5); opacity: 0; pointer-events: none;")
                    && sourceHas(page, "background: rgba(20,20,22,.9);"), true, "断线提示(契约): 整幅压暗、提示在深色胶囊里")
    }

    // ---- OBS 竖版画布 ----
    do {
        func unit(_ width: Int, _ height: Int) -> Double {
            let ctx = JSContext()
            ctx?.evaluateScript("var innerWidth = \(width), innerHeight = \(height);")
            ctx?.evaluateScript(slice("          const PORTRAIT_SCALE", "          function erfc("))
            return ctx?.evaluateScript("unit()")?.toDouble() ?? -1
        }
        expectEqual([unit(1920, 1080), unit(1280, 720), unit(1080, 1080)], [1.6, 1280.0 / 1200, 0.9], "OBS 竖版: 横版和方形照旧按宽度换算")
        expectEqual(abs(unit(1080, 1920) - 1.44) < 0.001 && abs(unit(720, 1280) - 0.96) < 0.001, true, "OBS 竖版: 高大于宽时放大到 1.6 倍")
        expectEqual(sourceHas(page, "#card { position: relative; box-sizing: border-box; max-width: 96vw;"), true, "OBS 竖版(契约): 卡片不超过画布宽")
    }

    // ---- 设置:端口填错、二维码单独一组 ----
    do {
        func check(_ text: String) -> String {
            switch WebLyricsPort.check(text, otherPort: 3940) {
            case .success(let port): return String(port)
            case .failure(let problem): return "\(problem)"
            }
        }
        expectEqual(["80", "70000", "", "39a9", "3940", "3939", " 4941 "].map(check),
                    ["invalid", "invalid", "invalid", "invalid", "duplicate", "3939", "4941"], "网页歌词端口: 填错分两种,对的原样收下")
        let card = strippingCommentLines(read("Settings/WebLyricsSettingsCard.swift"))
        let row = sourceBody("private struct WebLyricsPortRow: View {", in: card)
        expectEqual(sourceHas(row, "subtitle: problem.map(message) ?? note, subtitleTint: problem == nil ? nil : .red)")
                    && sourceHas(row, "invalid: problem != nil)") && sourceHas(row, ".onChange(of: text) { _, _ in problem = nil }")
                    && sourceHas(row, "case .success(let port): problem = nil"), true,
                    "网页歌词端口(契约): 填错时红字加红边,一改字、填对就恢复")
        let field = sourceBody("private struct SettingsGlassTextField: ViewModifier {", in: read("Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(field, "shape.strokeBorder(invalid ? Color.red.opacity(0.85)") && sourceHas(field, "lineWidth: invalid || isFocused ? 1.5 : 0.5)"), true,
                    "玻璃输入框(契约): 填错时描边是红的,焦点在里面也一样")

        let on = WebLyricsSettingsRows(enabled: true, failed: false, allowsLAN: true)
        let noLAN = WebLyricsSettingsRows(enabled: true, failed: false, allowsLAN: false)
        expectEqual([on.separatesQRCode(inPopover: true, hasLink: true), on.separatesQRCode(inPopover: false, hasLink: true),
                     on.separatesQRCode(inPopover: true, hasLink: false), noLAN.separatesQRCode(inPopover: true, hasLink: true)],
                    [true, false, false, false], "网页歌词二维码: 只在浮层里、局域网开着且有链接时单独一组,没开时照旧")
        let body = sourceBody("struct LyricsWindowWebSettingsRows: View {", in: card)
        let order = ["title: L10n.t(\"局域网\")", "if qrGroup {", "title: L10n.t(\"高级\")"].map { body.range(of: $0)?.lowerBound }
        expectEqual(order.allSatisfy { $0 != nil } && order[0]! < order[1]! && order[1]! < order[2]!, true, "网页歌词二维码(契约): 排在局域网后面、端口前面")
        expectEqual(sourceHas(body, "showsQRCode: !qrGroup)") && sourceHas(sourceBody("struct OverlayObsSettingsRows: View {", in: card), "showsQRCode: false)"), true,
                    "网页歌词二维码(契约): 单独成组时链接那几行里不再放一份;OBS 不放")
        // 四组的高是真机量的;二维码落在最后一列最上面,端口跟在它下面。
        for heights: [CGFloat] in [[105, 272, 137, 71], [105, 330, 137, 71], [160, 290, 137, 86]] {
            expectEqual(PopoverColumnPlan.make(heights: heights, spacing: 10, maxHeight: 148, maxColumns: 3).columns, [0..<1, 1..<2, 2..<4],
                        "网页歌词二维码: 浮层分三列时二维码在第三列最上面 \(heights.map(Int.init))")
        }
    }
}
