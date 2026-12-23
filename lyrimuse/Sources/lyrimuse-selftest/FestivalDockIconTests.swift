import Foundation
import ImageIO
import LyrimuseCore

// 节日里的程序坞图标:什么时候读图、设、还原(Core `FestivalDockIcon`),按日期走一遍跨天,八张图在仓库里、会被拷进包、
// 解得开,以及 App 一侧的接线契约。见 14 章决策 361、363。
private typealias Icon = FestivalDockIcon
private typealias Festival = SeasonalEasterEgg.Festival

func runFestivalDockIconTests() {
    do {
        print("\n== 节日程序坞图标:什么时候设、什么时候还原 ==")
        var idle = Icon()
        expectEqual([idle.update(to: nil), idle.update(to: nil), idle.dockTileAppeared()], [.none, .none, .none],
                    "节日程序坞图标: 没换过就什么都不碰(启动、反复重算、程序坞显示重新打开,都不还原)")
        expectEqual([idle.shown == nil, idle.loading == nil, idle.unavailable.isEmpty], [true, true, true], "节日程序坞图标: 不在节日里反复重算不留状态")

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
                     sourceHas(start, "SeasonalEasterEggState.shared.$override.sink { [weak self] forced in\nMainActor.assumeIsolated { _ = self?.refresh(override: forced) }")],
                    [true, true, true], "节日程序坞图标: 跨天、改时区、改系统时间、唤醒、调试深链都重算一次")
        expectEqual(sourceHas(sourceBody("private func refresh(override forced:", in: controller),
                              "let step = state.update(to: SeasonalEasterEgg.activeFestival(override: forced, date: Date()))\nperform(step)\nsyncInAppIcon(artwork: nil)"), true,
                    "节日程序坞图标: 哪天是哪个节日跟设置窗口的彩蛋同一个判据")
        expectEqual(sourceHas(sourceBody("private func perform(_ step: FestivalDockIcon.Step)", in: controller),
                              "Self.loadQueue.async {\nlet artwork = Self.loadArtwork(for: festival)")
                        && sourceHas(sourceBody("private func perform(_ step: FestivalDockIcon.Step)", in: controller),
                                     "DispatchQueue.main.async {\nMainActor.assumeIsolated { self.finishLoading(festival, artwork) }"), true,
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

    do {
        print("\n== 节日里 App 内的图标:此刻画哪张 ==")
        var icon = Icon()
        expectEqual(icon.inAppIcon, .original, "节日 App 内图标: 还没算过画原图标")
        _ = icon.update(to: .christmas)
        expectEqual(icon.inAppIcon, .pending, "节日 App 内图标: 启动时节日图没读好先空着,不先闪原图标")
        _ = icon.update(to: .christmas)
        expectEqual(icon.inAppIcon, .pending, "节日 App 内图标: 读的期间重复算一次照旧空着")
        _ = icon.loaded(.christmas, ok: true)
        expectEqual(icon.inAppIcon, .festival(.christmas), "节日 App 内图标: 读好就画节日图")
        _ = icon.update(to: .newYear)
        expectEqual(icon.inAppIcon, .festival(.christmas), "节日 App 内图标: 换节日时新图没读好,照旧画旧的那张")
        _ = icon.loaded(.newYear, ok: true)
        expectEqual(icon.inAppIcon, .festival(.newYear), "节日 App 内图标: 新图读好换上")
        _ = icon.update(to: nil)
        expectEqual(icon.inAppIcon, .original, "节日 App 内图标: 节日过了换回原图标")
        _ = icon.update(to: .valentine)
        expectEqual(icon.inAppIcon, .original, "节日 App 内图标: 开着 App 跨进节日,图没读好前照旧画原图标,不空一格")

        var plain = Icon()
        _ = plain.update(to: nil)
        _ = plain.update(to: .christmas)
        expectEqual(plain.inAppIcon, .original, "节日 App 内图标: 不在节日里启动、之后跨进节日,也不空一格")

        var missing = Icon()
        _ = missing.update(to: .halloween)
        _ = missing.loaded(.halloween, ok: false)
        expectEqual(missing.inAppIcon, .original, "节日 App 内图标: 启动时缺图,回退原图标")
        _ = missing.update(to: .christmas)
        expectEqual(missing.inAppIcon, .original, "节日 App 内图标: 缺过图之后再换节日,读的期间画原图标")

        var left = Icon()
        _ = left.update(to: .christmas)
        _ = left.update(to: nil)
        expectEqual(left.inAppIcon, .original, "节日 App 内图标: 第一张没读好节日就过了,画原图标")
        _ = left.loaded(.christmas, ok: true)
        expectEqual(left.inAppIcon, .original, "节日 App 内图标: 过时的读取结果不采用")
    }

    do {
        print("\n== 节日里 App 内的图标:大小对齐 ==")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let resources = sources.appendingPathComponent("lyrimuse/Resources")
        // 圆角方块左、右、下三条边(顶边可能被配件盖住),占画布的比例。
        let bodies = Festival.allCases.compactMap { festival -> ClosedRange<Double>? in
            let url = resources.appendingPathComponent(Icon.resourceName(for: festival) + ".png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return festivalIconBody(image, row: 0.65)
        }
        expectEqual(bodies.count, 8, "节日 App 内图标: 八张图都量得到圆角方块")
        let festivalSide = Icon.festivalBodySide / 1024
        expectEqual(bodies.filter { abs($0.upperBound - $0.lowerBound - festivalSide) > 0.005 || abs($0.lowerBound + $0.upperBound - 1) > 0.005 }.isEmpty, true,
                    "节日 App 内图标: 节日图的圆角方块宽 festivalBodySide、左右居中(\(bodies))")
        let icns = sources.deletingLastPathComponent().appendingPathComponent("AppIcon.icns")
        let original: ClosedRange<Double>? = CGImageSourceCreateWithURL(icns as CFURL, nil).flatMap { source in
            (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
                .max { $0.width < $1.width }.flatMap { festivalIconBody($0, row: 0.65) }
        }
        expectEqual(original.map { abs($0.upperBound - $0.lowerBound - Icon.originalBodySide / 1024) < 0.005 && abs($0.lowerBound + $0.upperBound - 1) < 0.005 }, true,
                    "节日 App 内图标: AppIcon.icns 的圆角方块宽 originalBodySide、左右居中")
        // 按 inAppCanvasSide 画出来,圆角方块的左右边跟原图标差多少(以一格的边长为 1)。
        let scale = Icon.inAppCanvasSide(forIconSide: 1)
        let offsets = bodies.map { body in
            max(abs((body.lowerBound - 0.5) * scale + 0.5 - (original?.lowerBound ?? 9)), abs((body.upperBound - 0.5) * scale + 0.5 - (original?.upperBound ?? 9)))
        }
        expectEqual(offsets.filter { $0 * 96 * 2 > 1 }, [], "节日 App 内图标: 关于页 96pt、2x 屏上圆角方块的边跟原图标差不到 1 像素")
        for side in [18, 20, 26, 31, 32, 52, 62, 64, 78, 96] {
            let layout = Icon.rasterLayout(pixelSide: side, festival: .christmas)
            let drawn = Icon.inAppCanvasSide(forIconSide: Double(side))
            expectEqual((layout.canvas - side) % 2 == 0 && layout.canvas >= side && layout.origin >= 0 && layout.origin < 1
                            && abs(layout.side - drawn) < 1e-9 && abs(layout.origin * 2 + layout.side - Double(layout.canvas)) < 1e-9, true,
                        "灵动岛节日图标: \(side) 像素的一格,位图四边各多整数个像素、装得下整张、居中")
        }
        // 灵动岛顶行里那一格的边长照 `NotchMetrics.earAppIconSide`:配件最高的一点离灵动岛上沿至少半个点(顶行高过 40pt 时四分之一点),不碰边。
        let chrome = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/NotchChromeSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(chrome, "NotchEarMetrics.appIconSide(contentTopInset: contentTopInset)"), true,
                    "灵动岛节日图标: 下面按的是真的那套边长算法")
        var tight: [String] = []
        for festival in Festival.allCases {
            let url = resources.appendingPathComponent(Icon.resourceName(for: festival) + ".png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let top = festivalIconTop(image) else {
                tight.append("\(festival) 量不到")
                continue
            }
            for inset in stride(from: 24.0, through: 44, by: 1) {
                for scale in [1.0, 2.0] {
                    let side = Double(NotchEarMetrics.appIconSide(contentTopInset: CGFloat(inset)))
                    let layout = Icon.rasterLayout(pixelSide: Int((side * scale).rounded()), festival: festival)
                    let gap = inset / 2 - (Double(layout.canvas) / 2 - layout.origin - Double(layout.drop) - top * layout.side) / scale
                    // 高过 40pt 的大刘海上图标更大,留白按 2x 屏半个像素要求。
                    if gap < (inset > 40 ? 0.25 : 0.5) { tight.append("\(festival) \(inset)pt \(scale)x 只剩 \(gap)pt") }
                }
            }
        }
        expectEqual(tight, [], "灵动岛节日图标: 顶行 24～44pt 高、1x 和 2x,帽子都不碰上沿")
    }

    do {
        print("\n== 节日里 App 内的图标:换哪几处、不换哪几处 ==")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent("lyrimuse/\(rel)"), encoding: .utf8)) ?? "")
        }
        // 加一处就在这里登记:先定它节日里换不换。
        expectEqual(appCodeOccurrences(of: "LyrimuseFestivalAppIcon(").sorted(),
                    ["lyrimuse/Settings/SoftwareUpdatePage.swift", "lyrimuse/SettingsView.swift", "lyrimuse/UI/WhatsNewWindow.swift"],
                    "节日 App 内图标: 只有软件更新页、关于页、更新内容窗口跟着换")
        expectEqual(appCodeOccurrences(of: "LyrimuseAppIconImage()").sorted(),
                    ["lyrimuse/OnboardingView.swift", "lyrimuse/OnboardingView.swift",
                     "lyrimuse/Settings/DiscordPresencePreview.swift", "lyrimuse/Settings/FestivalDockIconController.swift",
                     "lyrimuse/Settings/NotificationPreviewCard.swift", "lyrimuse/UI/LyricShareWindow.swift",
                     "lyrimuse/UI/OnboardingIntroView.swift", "lyrimuse/UI/OnboardingIntroView.swift", "lyrimuse/UI/OnboardingIntroView.swift"],
                    "节日 App 内图标: 引导、分享图、Discord 预览、通知预览画的是不跟着换的那个")
        expectEqual(sourceBody("struct LyrimuseAppIconImage: View {", in: code("Settings/AppIconResolver.swift")).contains("estival"), false,
                    "节日 App 内图标: 默认的 LyrimuseAppIconImage 不认节日")
        expectEqual(Set(appCodeOccurrences(of: "inAppIcon")),
                    ["LyrimuseCore/Util/FestivalDockIcon.swift", "lyrimuse/MenuBar/MenuBarAppIcon.swift",
                     "lyrimuse/Settings/FestivalDockIconController.swift",
                     "lyrimuse/Settings/FestivalEasterEgg.swift", "lyrimuse/UI/NotchIdleAppIcon.swift"],
                    "节日 App 内图标: 读它的只有共用视图、灵动岛空闲图标、菜单栏的「App 图标」和 debug/state")
        let controller = code("Settings/FestivalDockIconController.swift")
        let view = sourceBody("struct LyrimuseFestivalAppIcon: View {", in: controller)
        expectEqual([sourceHas(view, "case .original:\nLyrimuseAppIconImage()\n.frame(width: side, height: side)\n.shadow(color: .black.opacity(originalShadow ? 0.14 : 0), radius: 12, y: 6)"),
                     sourceCount(view, ".shadow(") == 1,
                     sourceHas(view, "Image(nsImage: artwork.image)\n.resizable()\n.frame(width: canvas, height: canvas)\n}\n}\n.frame(width: side, height: side)\n.contentShape(Rectangle())"),
                     view.contains("clip")],
                    [true, true, true, false], "节日 App 内图标: 节日图不再叠阴影,探出去的部分不占布局、不裁,点按区域还是那一格")
        let sync = sourceBody("private func syncInAppIcon(artwork: FestivalArtwork?)", in: controller)
        expectEqual([sourceHas(sync, "case (.original, .original), (.pending, .pending): break"),
                     sourceHas(sync, "if let artwork, artwork.festival == festival { inAppIcon = .festival(artwork) }")],
                    [true, true], "节日 App 内图标: 没变不发布,平时观察它的界面不重画")
        expectEqual(sourceHas(sourceBody("private func refresh()", in: controller),
                              "if refresh(override: SeasonalEasterEggState.shared.override) { SeasonalEasterEggState.shared.objectWillChange.send() }"), true,
                    "节日 App 内图标: 跨天时设置窗口也重读节日,关于页的祝福跟图标一起换")
        let notch = code("UI/NotchIdleAppIcon.swift")
        expectEqual([sourceHas(notch, "struct Key: Hashable {\nlet festival: SeasonalEasterEgg.Festival?\nlet pixelSide: Int\n}"),
                     sourceHas(notch, "@Published private(set) var bitmaps: [Key: CGImage] = [:]"),
                     sourceHas(notch, "@ObservedObject private var festival = FestivalDockIconController.shared"),
                     sourceHas(notch, "return bitmaps.first { $0.key.pixelSide == pixelSide }?.value"),
                     sourceHas(notch, "guard wanted[key.pixelSide] == key else {\nreads[key] = nil\nreturn\n}")],
                    [true, true, true, true, true],
                    "灵动岛节日图标: 按节日加像素边长缓存,跟程序坞同一份状态;新的没画好先用旧的,过时的不收")
        let state = sourceBody("var debugState: [String: Any]", in: code("Settings/FestivalEasterEgg.swift"))
        expectEqual([sourceHas(state, "\"inAppIcon\": FestivalDockIconController.shared.debugInAppIcon"),
                     sourceHas(state, "\"notchIdleIcon\": NotchOwnAppIcon.shared.debugFestival")],
                    [true, true], "节日 App 内图标: debug/state 的 seasonal 报这几处用的是哪张")
    }
}

/// 菜单栏图标「App 图标」那一款(06 章决策 131):三档占位、位图摆在哪、节日图的帽子放不放得下,旧设置值照读,换图时跟着换。
func runMenuBarAppIconTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ rel: String) -> String {
        strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent("lyrimuse/\(rel)"), encoding: .utf8)) ?? "")
    }
    let settings = code("Settings/AppSettings.swift")
    do {
        print("\n== 菜单栏「App 图标」:三档占位 ==")
        expectEqual([sourceHas(settings, "case .small: return 0.85"), sourceHas(settings, "case .standard: return 1\ncase .large: return 1.2")],
                    [true, true], "菜单栏 App 图标: 下面按的是「图标大小」真的那三档倍数")
        let scales = [0.85, 1, 1.2]
        let layouts = scales.map { MenuBarAppIconLayout(scale: $0) }
        expectEqual(layouts.map { [$0.side, $0.width, $0.height] }, [[14, 14, 17], [16, 16, 19], [19, 19, 22]],
                    "菜单栏 App 图标: 小 / 标准 / 大的方块边长和占位,都是整点、不超过菜单栏的 22pt")
        for layout in layouts {
            for backing in [1, 2] {
                let body = layout.pixelSide(backing: backing), canvas = layout.canvas(backing: backing)
                let plain = layout.bitmapOrigin(bitmapSide: body, backing: backing)
                expectEqual(plain.x == 0 && plain.y >= 1 && canvas.width == body && canvas.height - plain.y - body >= plain.y
                                && canvas.height - plain.y - body - plain.y <= 1, true,
                            "菜单栏 App 图标: \(layout.side)pt \(backing)x 原图标铺满宽、上下居中(差不过 1 像素)")
                for festival in Festival.allCases {
                    let raster = Icon.rasterLayout(pixelSide: body, festival: festival)
                    let origin = layout.bitmapOrigin(bitmapSide: raster.canvas, backing: backing)
                    // 两者同心:节日图的方块落在原图标那一格。
                    let bodyX = Double(origin.x) + raster.origin + (raster.side - Double(body)) / 2
                    let bodyY = Double(origin.y) + raster.origin + (raster.side - Double(body)) / 2
                    expectEqual(abs(bodyX - Double(plain.x)) < 1e-9 && abs(bodyY - Double(plain.y)) < 1e-9, true,
                                "菜单栏 App 图标: \(layout.side)pt \(backing)x \(festival) 的方块跟原图标同一位置")
                    let url = sources.appendingPathComponent("lyrimuse/Resources/\(Icon.resourceName(for: festival)).png")
                    let top = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.flatMap(festivalIconTop)
                    // 配件最高的一点离画布上沿还有多少像素。
                    let room = top.map { Double(canvas.height) - (Double(origin.y) + raster.origin - Double(raster.drop) + raster.side * (1 - $0)) }
                    expectEqual((room ?? -9) > -0.05, true,
                                "菜单栏 App 图标: \(layout.side)pt \(backing)x \(festival) 的配件不被上沿裁掉(余 \(room ?? -9) 像素)")
                }
            }
        }
    }

    do {
        print("\n== 菜单栏「App 图标」:设置值 ==")
        let style = code("MenuBar/MenuBarIconStyle.swift")
        let cases = sourceBody("enum MenuBarIconStyle: String", in: style).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.prefix { !$0.hasPrefix("static let glyphs") }
            .filter { $0.hasPrefix("case ") }.map { String($0.dropFirst(5)) }
        expectEqual(cases, ["classic", "note", "noteList", "quarternotes", "waveform", "equalizer", "mic", "metronome", "pianokeys",
                            "tuningfork", "disc", "vinyl", "appIcon"], "菜单栏 App 图标: 旧款式的取值一个不改,新款排在最后")
        expectEqual([sourceHas(settings, "didSet { defaults.set(menuBarIconStyle.rawValue, forKey: Keys.menuBarIconStyle) }"),
                     sourceHas(settings, "menuBarIconStyle = defaults.string(forKey: Keys.menuBarIconStyle)\n.flatMap(MenuBarIconStyle.init(rawValue:)) ?? .default"),
                     sourceHas(style, "static let `default`: MenuBarIconStyle = .classic")],
                    [true, true, true], "菜单栏 App 图标: 存的、读的都是款式名,没选过或认不出仍是经典")
        expectEqual([sourceHas(style, "static let glyphs = allCases.filter { $0 != .appIcon }"),
                     sourceHas(style, "var isTemplate: Bool { self != .appIcon }"),
                     sourceHas(style, "var hasAnimation: Bool { self != .appIcon }")],
                    [true, true, true], "菜单栏 App 图标: 只有它不进单色网格、不按菜单栏明暗上色、没有动画")
    }

    do {
        print("\n== 菜单栏「App 图标」:换图时跟着换 ==")
        let icon = code("MenuBar/MenuBarAppIcon.swift")
        let status = code("MenuBar/MenuBarStatusItem.swift")
        let label = code("MenuBar/MenuBarScrollingLabel.swift")
        let progress = code("MenuBar/MenuBarProgressIcon.swift")
        expectEqual([sourceHas(icon, "FestivalDockIconController.shared.$inAppIcon.dropFirst().map { _ in () }\n.merge(with: bitmaps.$bitmaps.dropFirst().map { _ in () })\n.receive(on: DispatchQueue.main)"),
                     sourceHas(icon, "let icon = FestivalDockIconController.shared.inAppIcon"),
                     sourceHas(icon, "bitmaps.bitmap(for: icon, pixelSide: layout.pixelSide(backing: $0))"),
                     sourceHas(icon, "guard parts.count == Self.backings.count else { return made[size]?.image ?? blank(size, layout) }")],
                    [true, true, true, true], "菜单栏 App 图标: 跟程序坞同一份状态,后台画;没画好先用旧的或同样大小的空图")
        expectEqual(sourceHas(status, "MenuBarAppIcon.shared.changes.filter { AppSettings.shared.menuBarIconStyle == .appIcon }\n.receive(on: DispatchQueue.main)\n.sink { [weak self] _ in self?.scheduleRefresh() }"), true,
                    "菜单栏 App 图标: 图读好、进出节日时菜单栏重画")
        expectEqual(sourceHas(code("TouchBar/TouchBarLyricsController.swift"), "MenuBarAppIcon.shared.changes.filter { AppSettings.shared.menuBarIconStyle == .appIcon }"), true,
                    "菜单栏 App 图标: 功能栏那颗也跟着换")
        expectEqual([sourceHas(sourceBody("private func showIcon(", in: status), "settings.menuBarIconAnimates, style.hasAnimation, PlaybackCoordinator.shared.isPlayingNow"),
                     sourceHas(label, "a.animates == b.animates && a.appIcon === b.appIcon"),
                     sourceHas(label, "played: highlighted && icon.appIcon != nil"),
                     sourceHas(progress, "progressInset: MenuBarAppIconLayout.overhang)")],
                    [true, true, true, true], "菜单栏 App 图标: 静止;歌词旁那枚换图要重画、菜单开着时不压淡、进度只在方块里涨")
        expectEqual(appCodeOccurrences(of: "MenuBarIconStyleImage(").filter { $0 != "lyrimuse/MenuBar/MenuBarIconStyle.swift" }.sorted(),
                    ["lyrimuse/OnboardingView.swift", "lyrimuse/UI/MenuBarIconPicker.swift", "lyrimuse/UI/MenuBarIconPicker.swift",
                     "lyrimuse/UI/MenuBarIconPicker.swift", "lyrimuse/UI/SectionPreviewBars.swift"],
                    "菜单栏 App 图标: 设置、引导、预览都用会跟着换图、不硬按模板图画的那个视图")
        expectEqual(sourceHas(code("SettingsView.swift"), "subtitle: settings.menuBarIconStyle.hasAnimation\n? L10n.t(\"播放时显示动画，暂停时静止\") : L10n.t(\"App 图标不显示动画\")"), true,
                    "菜单栏 App 图标: 选中它时「图标动画」的说明照实写")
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

/// 圆角方块在 `row`(从上往下的比例)那一行的左右边,占画布宽的比例。只认几乎不透明的像素,投影不算。
private func festivalIconBody(_ image: CGImage, row: Double) -> ClosedRange<Double>? {
    let n = image.width
    guard image.height == n, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let y = Int(Double(n) * row)
    let opaque = (0..<n).filter { pixels[(y * n + $0) * 4 + 3] > 127 }
    guard let first = opaque.first, let last = opaque.last else { return nil }
    return Double(first) / Double(n)...Double(last + 1) / Double(n)
}

/// 最高的一个看得见的像素(配件的尖,投影不算)离画布上沿多远,占画布高的比例。
private func festivalIconTop(_ image: CGImage) -> Double? {
    let n = image.width
    guard image.height == n, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    return (0..<n).first { y in (0..<n).contains { pixels[(y * n + $0) * 4 + 3] > 25 } }.map { Double($0) / Double(n) }
}
