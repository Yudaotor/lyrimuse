import Foundation
import ImageIO
import LyrimuseCore

// 节日里的程序坞图标:什么时候读图、设、还原(Core `FestivalDockIcon`),按日期走一遍跨天,八张图在仓库里、会被拷进包、
// 解得开,以及 App 一侧的接线契约。见 14 章决策 361。
private typealias Icon = FestivalDockIcon
private typealias Festival = SeasonalEasterEgg.Festival

func runFestivalDockIconTests() {
    do {
        print("\n== 节日程序坞图标:什么时候设、什么时候还原 ==")
        var idle = Icon()
        expectEqual([idle.update(to: nil), idle.update(to: nil), idle.dockTileAppeared()], [.none, .none, .none],
                    "节日程序坞图标: 没换过就什么都不碰(启动、反复重算、程序坞显示重新打开,都不还原)")
        expectEqual(idle, Icon(), "节日程序坞图标: 不在节日里反复重算不留状态")

        var icon = Icon()
        expectEqual(icon.update(to: .christmas), .load(.christmas), "节日程序坞图标: 进节日先在后台读图")
        expectEqual(icon.shown, nil, "节日程序坞图标: 图没读好之前还是原图标")
        expectEqual(icon.update(to: .christmas), .none, "节日程序坞图标: 正在读同一张,不再派一次")
        expectEqual(icon.loaded(.christmas, ok: true), .show(.christmas), "节日程序坞图标: 读好了才设")
        expectEqual(icon.shown, .christmas, "节日程序坞图标: 设过之后记着是哪个节日")
        expectEqual([icon.update(to: .christmas), icon.update(to: .christmas)], [.none, .none],
                    "节日程序坞图标: 同一个节日里重算不重复设")
        expectEqual(icon.dockTileAppeared(), .show(.christmas), "节日程序坞图标: 程序坞显示从关变开要再设一次")
        expectEqual(icon.shown, .christmas, "节日程序坞图标: 再设一次不改状态")
        expectEqual([icon.update(to: nil), icon.update(to: nil)], [.restore, .none], "节日程序坞图标: 出节日只还原一次")
        expectEqual(icon.dockTileAppeared(), .none, "节日程序坞图标: 还原之后程序坞显示重新打开,不再碰它")
    }

    do {
        print("\n== 节日程序坞图标:换节日、读图期间又变了、图缺了 ==")
        var icon = Icon()
        _ = icon.update(to: .springFestival)
        _ = icon.loaded(.springFestival, ok: true)
        expectEqual(icon.update(to: .valentine), .load(.valentine), "节日程序坞图标: 春节里到了情人节,直接读情人节那张")
        expectEqual(icon.shown, .springFestival, "节日程序坞图标: 新图读好之前留着上一个节日的,不闪原图标")
        expectEqual(icon.loaded(.valentine, ok: true), .show(.valentine), "节日程序坞图标: 直接换成情人节")
        expectEqual([icon.update(to: .springFestival), icon.loaded(.springFestival, ok: true)],
                    [.load(.springFestival), .show(.springFestival)], "节日程序坞图标: 第二天换回春节")

        var late = Icon()
        _ = late.update(to: .christmas)
        expectEqual(late.update(to: nil), .none, "节日程序坞图标: 读图期间节日过了,没设过就不还原")
        expectEqual(late.loaded(.christmas, ok: true), .none, "节日程序坞图标: 过时的读取结果不设")
        expectEqual(late.shown, nil, "节日程序坞图标: 过时的读取结果不算设过")
        _ = late.update(to: .halloween)
        _ = late.update(to: .aprilFools)
        expectEqual([late.loaded(.halloween, ok: true), late.loaded(.aprilFools, ok: true)], [.none, .show(.aprilFools)],
                    "节日程序坞图标: 连着切两次,只有最后那个节日的图设上去")
        _ = late.update(to: .midAutumn)
        expectEqual(late.update(to: .aprilFools), .none, "节日程序坞图标: 切走又切回来,正显示的那张不用重设")
        expectEqual(late.loaded(.midAutumn, ok: true), .none, "节日程序坞图标: 切回来之后,中途那张读好了也不设")

        var missing = Icon()
        _ = missing.update(to: .newYear)
        expectEqual(missing.loaded(.newYear, ok: false), .none, "节日程序坞图标: 图缺了就保持原图标,没设过也不还原")
        expectEqual([missing.update(to: .newYear), missing.dockTileAppeared()], [.none, .none],
                    "节日程序坞图标: 缺的那张不反复读")
        expectEqual(missing.unavailable, [.newYear], "节日程序坞图标: 记下哪张缺了")
        expectEqual(missing.update(to: .worldMusicDay), .load(.worldMusicDay), "节日程序坞图标: 缺一张不影响别的节日")
        _ = missing.loaded(.worldMusicDay, ok: true)
        expectEqual([missing.update(to: .newYear), missing.update(to: .newYear)], [.restore, .none],
                    "节日程序坞图标: 从别的节日换到缺图的节日,换回原图标,不留上一个节日的")
        var broken = Icon()
        _ = broken.update(to: .christmas)
        _ = broken.loaded(.christmas, ok: true)
        _ = broken.update(to: .halloween)
        expectEqual([broken.loaded(.halloween, ok: false), broken.update(to: .halloween)], [.restore, .none],
                    "节日程序坞图标: 换节日时新图读坏了,同样换回原图标")
    }

    do {
        print("\n== 节日程序坞图标:按日期逐天走 ==")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 每小时算一次(唤醒、改时间会让它在一天里重算好几次),读图当场读好。
        func walk(from start: (Int, Int, Int), days: Int) -> [String] {
            var icon = Icon()
            var log: [String] = []
            let first = calendar.date(from: DateComponents(year: start.0, month: start.1, day: start.2))!
            for hour in 0..<(days * 24) {
                let now = first.addingTimeInterval(Double(hour) * 3600)
                var step = icon.update(to: SeasonalEasterEgg.activeFestival(override: nil, date: now, calendar: calendar))
                if case let .load(festival) = step { step = icon.loaded(festival, ok: true) }
                let day = calendar.dateComponents([.month, .day, .hour], from: now)
                switch step {
                case .none: continue
                case let .show(festival): log.append("\(day.month!)-\(day.day!) \(day.hour!) \(festival.rawValue)")
                case .restore: log.append("\(day.month!)-\(day.day!) \(day.hour!) restore")
                case .load: log.append("unexpected load")
                }
            }
            return log
        }
        expectEqual(walk(from: (2026, 12, 18), days: 20),
                    ["12-20 0 christmas", "12-27 0 restore", "12-31 0 newyear", "1-2 0 restore"],
                    "节日程序坞图标: 圣诞过完先还原,隔四天再换元旦,元旦跨年不重设")
        expectEqual(walk(from: (2029, 2, 10), days: 14),
                    ["2-12 0 springfestival", "2-14 0 valentine", "2-15 0 springfestival", "2-20 0 restore"],
                    "节日程序坞图标: 春节里夹着情人节那一天,直接换过去再换回来,中间不还原")
        expectEqual(walk(from: (2027, 7, 1), days: 60), [], "节日程序坞图标: 没有节日的两个月里一次都不碰")
    }

    do {
        print("\n== 节日程序坞图标:八张图随包 ==")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let root = sources.deletingLastPathComponent()
        let resources = sources.appendingPathComponent("lyrimuse/Resources")
        let expected = Festival.allCases.map { Icon.resourceName(for: $0) + ".png" }.sorted()
        let present = ((try? FileManager.default.contentsOfDirectory(atPath: resources.path)) ?? [])
            .filter { $0.hasPrefix("FestivalDockIcon-") }.sorted()
        expectEqual(expected.count, 8, "节日程序坞图标: 八个节日各一张")
        expectEqual(present, expected, "节日程序坞图标: Resources 里正好是这八张,名字对得上")
        expectEqual(expected.filter { !isFestivalDockIconUsable(resources.appendingPathComponent($0)) }, [],
                    "节日程序坞图标: 都解得开、512 见方、四个角全透明(投影和配件没贴到画布边)")
        let sizes = expected.map { ((try? FileManager.default.attributesOfItem(atPath: resources.appendingPathComponent($0).path))?[.size] as? Int) ?? 0 }
        expectEqual(sizes.reduce(0, +) < 500_000, true, "节日程序坞图标: 八张合计不到 500 KB(压缩见 scripts/festival-dock-icons/render.sh)")
        let build = (try? String(contentsOf: root.appendingPathComponent("build.sh"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(build, "for png in Sources/lyrimuse/Resources/*.png; do\ncp \"$png\" \"$APP_DIR/Contents/Resources/$(basename \"$png\")\""), true,
                    "节日程序坞图标: build.sh 把 Resources 下的 PNG 全部拷进包")
        let package = (try? String(contentsOf: root.appendingPathComponent("package.sh"), encoding: .utf8)) ?? ""
        expectEqual(expected.filter { !sourceBytes(package, contain: "\"Resources/\($0)\"") }, [],
                    "节日程序坞图标: 八张都在 package.sh 的必备清单里,漏一张不出包")
    }

    do {
        print("\n== 节日程序坞图标:接线 ==")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent("lyrimuse/\(rel)"), encoding: .utf8)) ?? "")
        }
        let controller = code("Settings/FestivalDockIconController.swift")
        let start = sourceBody("func start()", in: controller)
        expectEqual([sourceHas(start, "[.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]"),
                     sourceHas(start, "NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification"),
                     sourceHas(start, "SeasonalEasterEggState.shared.$override.sink { [weak self] forced in\nMainActor.assumeIsolated { self?.refresh(override: forced) }")],
                    [true, true, true], "节日程序坞图标: 跨天、改时区、改系统时间、唤醒、调试深链都重算一次")
        expectEqual(sourceHas(sourceBody("private func refresh(override forced:", in: controller),
                              "perform(state.update(to: SeasonalEasterEgg.activeFestival(override: forced, date: Date())))"), true,
                    "节日程序坞图标: 哪天是哪个节日跟设置窗口的彩蛋同一个判据")
        expectEqual(sourceHas(sourceBody("private func perform(_ step: FestivalDockIcon.Step)", in: controller),
                              "Self.loadQueue.async {\nlet bitmap = Self.decodedBitmap(for: festival)\nDispatchQueue.main.async {"), true,
                    "节日程序坞图标: 读图和解码在后台,回主线程才设")
        expectEqual(sourceHas(code("AppDelegate.swift"),
                              "NSApp.setActivationPolicy(settings.showInDock ? .regular : .accessory)\nFestivalDockIconController.shared.start()"), true,
                    "节日程序坞图标: 启动时在定好占不占程序坞之后开始")
        expectEqual(sourceHas(code("Settings/AppSettings.swift"),
                              "NSApp.setActivationPolicy(showInDock ? .regular : .accessory)\nif showInDock { FestivalDockIconController.shared.dockTileAppeared() }"), true,
                    "节日程序坞图标: 「在程序坞显示」打开后再设一次")
        expectEqual(sourceHas(sourceBody("var debugState: [String: Any]", in: code("Settings/FestivalEasterEgg.swift")),
                              "\"dockIcon\": FestivalDockIconController.shared.debugFestival"), true,
                    "节日程序坞图标: debug/state 的 seasonal 报此刻用的是哪个节日")
    }
}

/// 随包那张图解得开、512 见方、四个角全透明。
private func isFestivalDockIconUsable(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == 512, image.height == 512,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 512 * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
    let alpha = { (x: Int, y: Int) in pixels[(y * 512 + x) * 4 + 3] }
    return [(0, 0), (511, 0), (0, 511), (511, 511)].allSatisfy { alpha($0.0, $0.1) == 0 } && alpha(256, 256) == 255
}
