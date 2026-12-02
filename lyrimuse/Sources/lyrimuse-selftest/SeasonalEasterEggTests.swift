import Foundation
import LyrimuseCore

// 设置窗口圣诞彩蛋:季节的日期边界(含跨时区、非公历日历)、调试覆盖、飘雪与连点反馈在「减弱动态效果」下的分支、连点计数,
// 以及界面那一层的接线契约(动效走粒子发射器、不吃点击、雪铺在页面底色里)。见 14 章决策 291。
func runSeasonalEasterEggTests() {
    func calendar(_ zone: String, _ id: Calendar.Identifier = .gregorian) -> Calendar {
        var c = Calendar(identifier: id)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0, in zone: String) -> Date {
        calendar(zone).date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    // ---- 季节边界:12-20 00:00 起、12-26 23:59:59 止 ----
    do {
        let sh = calendar("Asia/Shanghai")
        let cases: [(Date, Bool)] = [
            (date(2026, 12, 19, 23, 59, 59, in: "Asia/Shanghai"), false),
            (date(2026, 12, 20, 0, 0, in: "Asia/Shanghai"), true),
            (date(2026, 12, 25, 12, 0, in: "Asia/Shanghai"), true),
            (date(2026, 12, 26, 23, 59, 59, in: "Asia/Shanghai"), true),
            (date(2026, 12, 27, 0, 0, in: "Asia/Shanghai"), false),
            (date(2026, 11, 22, 12, 0, in: "Asia/Shanghai"), false),
            (date(2027, 1, 22, 12, 0, in: "Asia/Shanghai"), false),
        ]
        expectEqual(cases.map { SeasonalEasterEgg.isChristmasSeason(date: $0.0, calendar: sh) }, cases.map(\.1),
                    "圣诞彩蛋: 12-19 23:59:59 不算、12-20 00:00 起算、12-26 23:59:59 仍算、12-27 00:00 结束,别的月份的 20～26 日不算")
    }

    // ---- 跨时区:同一个瞬间按本机时区算 ----
    do {
        let instant = date(2026, 12, 20, 0, 30, in: "Asia/Shanghai")
        expectEqual([SeasonalEasterEgg.isChristmasSeason(date: instant, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isChristmasSeason(date: instant, calendar: calendar("UTC")),
                     SeasonalEasterEgg.isChristmasSeason(date: instant, calendar: calendar("America/Los_Angeles"))],
                    [true, false, false], "圣诞彩蛋: 上海 12-20 00:30 那一刻,UTC 与洛杉矶还是 12-19")
        let end = date(2026, 12, 26, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isChristmasSeason(date: end, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isChristmasSeason(date: end, calendar: calendar("Asia/Shanghai"))],
                    [true, false], "圣诞彩蛋: 洛杉矶 12-26 23:30 还在季节里,同一刻上海已是 12-27")
    }

    // ---- 系统日历不是公历时仍按公历日子算,时区取系统日历的 ----
    do {
        let christmas = date(2026, 12, 25, 12, 0, in: "Asia/Bangkok")
        let notYet = date(2026, 12, 19, 23, 0, in: "Asia/Bangkok")
        let ids: [Calendar.Identifier] = [.buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese]
        expectEqual(ids.map { SeasonalEasterEgg.isChristmasSeason(date: christmas, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in true }, "圣诞彩蛋: 佛历 / 伊斯兰历 / 农历 / 希伯来历 / 和历下公历 12-25 照样算")
        expectEqual(ids.map { SeasonalEasterEgg.isChristmasSeason(date: notYet, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in false }, "圣诞彩蛋: 非公历日历下公历 12-19 照样不算")
    }

    // ---- 调试覆盖 ----
    do {
        let sh = calendar("Asia/Shanghai")
        let inSeason = date(2026, 12, 24, 20, 0, in: "Asia/Shanghai")
        let outSeason = date(2026, 12, 1, 20, 0, in: "Asia/Shanghai")
        expectEqual([SeasonalEasterEgg.christmasActive(override: nil, date: inSeason, calendar: sh),
                     SeasonalEasterEgg.christmasActive(override: nil, date: outSeason, calendar: sh),
                     SeasonalEasterEgg.christmasActive(override: true, date: outSeason, calendar: sh),
                     SeasonalEasterEgg.christmasActive(override: false, date: inSeason, calendar: sh)],
                    [true, false, true, false], "圣诞彩蛋: 没有覆盖跟日期走,强制开 / 关压过日期")
    }

    // ---- 减弱动态效果与窗口可见性 ----
    do {
        let combos: [(Bool, Bool, Bool)] = [(true, false, true), (true, true, true), (true, false, false), (false, false, true)]
        expectEqual(combos.map { SeasonalEasterEgg.snowfallAnimating(active: $0.0, reduceMotion: $0.1, windowVisible: $0.2) },
                    [true, false, false, false], "圣诞彩蛋: 只有季节里、没开减弱动态效果、窗口看得见时才飘雪")
        expectEqual([SeasonalEasterEgg.burstStyle(reduceMotion: false), SeasonalEasterEgg.burstStyle(reduceMotion: true)],
                    [.particles, .greetingOnly], "圣诞彩蛋: 减弱动态效果时连点只出祝福、不掉雪和彩带")
    }

    // ---- 连点计数:2 秒内 5 下 ----
    do {
        var quick = SeasonalEasterEgg.TapStreak()
        expectEqual([0, 0.4, 0.8, 1.2, 1.6].map { quick.register(at: $0) }, [false, false, false, false, true],
                    "圣诞彩蛋: 2 秒内第 5 下凑够")
        expectEqual([1.7, 1.8, 1.9, 2.0].map { quick.register(at: $0) }, [false, false, false, false],
                    "圣诞彩蛋: 凑够之后从头数,紧接着的 4 下不算")
        var slow = SeasonalEasterEgg.TapStreak()
        expectEqual([0, 0.6, 1.2, 1.8, 2.4].map { slow.register(at: $0) }, [false, false, false, false, false],
                    "圣诞彩蛋: 5 下拖过 2 秒不算")
        expectEqual(slow.register(at: 2.5), true, "圣诞彩蛋: 最近 2 秒里凑满 5 下就算,早的那下滑出窗口")
        var edge = SeasonalEasterEgg.TapStreak()
        expectEqual([10, 10.5, 11, 11.5, 12].map { edge.register(at: $0) }.last, true, "圣诞彩蛋: 首尾正好 2 秒也算")
    }

    // ---- 接线契约 ----
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String {
            let raw = (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
            return raw.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }
        let egg = code("Settings/ChristmasEasterEgg.swift")
        expectEqual(egg.isEmpty, false, "圣诞彩蛋: 读得到 ChristmasEasterEgg.swift")
        expectEqual(egg.contains("TimelineView("), false, "圣诞彩蛋: 不许用 TimelineView 逐帧驱动雪花")
        expectEqual(sourceCount(egg, "CAEmitterLayer()"), 2, "圣诞彩蛋: 飘雪和那一阵都交给粒子发射器")
        expectEqual(sourceHas(sourceBody("struct SettingsPageBackdrop", in: egg),
                              "SeasonalEasterEgg.snowfallAnimating(active: christmas, reduceMotion: reduceMotion, windowVisible: windowVisible)"),
                    true, "圣诞彩蛋: 飘雪看季节、减弱动态效果和窗口可见性")
        expectEqual(sourceHas(sourceBody("struct ChristmasBurstOverlay", in: egg),
                              "if SeasonalEasterEgg.burstStyle(reduceMotion: reduceMotion) == .particles"), true,
                    "圣诞彩蛋: 连点那一阵看减弱动态效果")
        expectEqual(sourceCount(egg, "cell.emissionLongitude = 0"), 2,
                    "圣诞彩蛋: 线形发射器经度 0 才是往下落(写成 -π/2 雪会横着飘)")
        expectEqual(sourceCount(egg, "override func hitTest(_ point: NSPoint) -> NSView? { nil }"), 2,
                    "圣诞彩蛋: 两层粒子视图都不吃点击")
        let design = code("Settings/SettingsDesignSystem.swift")
        expectEqual(sourceCount(design, ".background(SettingsPageBackdrop())"), 2,
                    "圣诞彩蛋: 两种页面容器的底色都走 SettingsPageBackdrop,雪在卡片下面")
        let settings = code("SettingsView.swift")
        expectEqual(sourceHas(settings, ".environment(\\.settingsChristmasSeason, seasonal.christmasActive)"), true,
                    "圣诞彩蛋: 只由设置窗口根视图打开季节")
        expectEqual(sourceHas(settings, "guard christmas, iconTaps.register(at: ProcessInfo.processInfo.systemUptime) else { return }"),
                    true, "圣诞彩蛋: 关于页连点图标走 TapStreak,季节外不算")
        expectEqual(sourceHas(settings, "if christmas { ChristmasHatOnIcon() }"), true,
                    "圣诞彩蛋: 关于页图标的帽子按图标边长取比例戴在音符顶上")
        expectEqual(sourceHas(sourceBody("struct ChristmasHatOnIcon", in: egg), ".allowsHitTesting(false)"), true,
                    "圣诞彩蛋: 盖在图标上的帽子层不吃点击,连点图标才点得到")
    }
}
