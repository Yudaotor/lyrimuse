import Foundation
import LyrimuseCore

// 设置窗口节日彩蛋:圣诞 / 元旦 / 春节 / 情人节 / 万圣节 / 愚人节 / 中秋 / 世界音乐日的日期边界(含跨时区、非公历日历、
// 腊月二十九的除夕、闰八月)、八段不重叠、调试覆盖、背景飘落与连点反馈在「减弱动态效果」下的分支、连点计数、金色版的两个分支,
// 灵动岛彩蛋碎屑的限流,以及界面那一层的接线契约(动效走粒子发射器、不吃点击、粒子铺在页面底色里)。
// 见 14 章决策 291、294、295、302、346。
private typealias E = SeasonalEasterEgg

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

    // ---- 元旦:12-31 00:00 起、01-01 23:59:59 止,12-31 是迎新年那一天 ----
    do {
        let sh = calendar("Asia/Shanghai")
        let cases: [(Date, Bool)] = [
            (date(2026, 12, 30, 23, 59, 59, in: "Asia/Shanghai"), false),
            (date(2026, 12, 31, 0, 0, in: "Asia/Shanghai"), true),
            (date(2027, 1, 1, 23, 59, 59, in: "Asia/Shanghai"), true),
            (date(2027, 1, 2, 0, 0, in: "Asia/Shanghai"), false),
            (date(2027, 5, 31, 12, 0, in: "Asia/Shanghai"), false),
            (date(2027, 2, 1, 12, 0, in: "Asia/Shanghai"), false),
        ]
        expectEqual(cases.map { SeasonalEasterEgg.isNewYearSeason(date: $0.0, calendar: sh) }, cases.map(\.1),
                    "元旦彩蛋: 12-30 23:59:59 不算、12-31 00:00 起算、01-01 23:59:59 仍算、01-02 00:00 结束,别的月的 31 日 / 1 日不算")
        expectEqual([SeasonalEasterEgg.isNewYearsEve(date: date(2026, 12, 31, 23, 0, in: "Asia/Shanghai"), calendar: sh),
                     SeasonalEasterEgg.isNewYearsEve(date: date(2027, 1, 1, 0, 0, in: "Asia/Shanghai"), calendar: sh),
                     SeasonalEasterEgg.isNewYearsEve(date: date(2026, 12, 2, 12, 0, in: "Asia/Shanghai"), calendar: sh)],
                    [true, false, false], "元旦彩蛋: 12-31 是迎新年那一天,01-01 和别的日子都按新年当天")
        let instant = date(2027, 1, 1, 0, 30, in: "Asia/Shanghai")
        expectEqual([SeasonalEasterEgg.isNewYearsEve(date: instant, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isNewYearsEve(date: instant, calendar: calendar("America/Los_Angeles"))],
                    [false, true], "元旦彩蛋: 上海已到 01-01 的那一刻,洛杉矶还是 12-31")
        let late = date(2027, 1, 1, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isNewYearSeason(date: late, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isNewYearSeason(date: late, calendar: calendar("Asia/Shanghai"))],
                    [true, false], "元旦彩蛋: 洛杉矶 01-01 23:30 还在元旦,同一刻上海已是 01-02")
        let ids: [Calendar.Identifier] = [.buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese]
        let newYearDay = date(2027, 1, 1, 12, 0, in: "Asia/Bangkok")
        let after = date(2027, 1, 2, 12, 0, in: "Asia/Bangkok")
        expectEqual(ids.map { SeasonalEasterEgg.isNewYearSeason(date: newYearDay, calendar: calendar("Asia/Bangkok", $0)) }
                        + ids.map { SeasonalEasterEgg.isNewYearSeason(date: after, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in true } + ids.map { _ in false }, "元旦彩蛋: 非公历日历下照公历 01-01 算、01-02 不算")
    }

    // ---- 春节:除夕 00:00 起、正月初七 23:59:59 止;除夕按「次日是正月初一」推,腊月二十九、三十都对 ----
    do {
        let sh = calendar("Asia/Shanghai")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
            date(y, mo, d, h, mi, s, in: "Asia/Shanghai")
        }
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = sh.timeZone
        expectEqual([at(2027, 2, 5, 12, 0), at(2028, 1, 25, 12, 0), at(2030, 2, 2, 12, 0)].map {
            let parts = lunar.dateComponents([.month, .day], from: $0)
            return [parts.month ?? 0, parts.day ?? 0]
        }, [[12, 29], [12, 29], [12, 30]], "春节彩蛋: 2027、2028 的除夕是腊月二十九,2030 是腊月三十(测试前提)")
        let cases: [(Date, Bool)] = [
            (at(2027, 2, 4, 23, 59, 59), false),
            (at(2027, 2, 5, 0, 0), true),
            (at(2027, 2, 12, 23, 59, 59), true),
            (at(2027, 2, 13, 0, 0), false),
            (at(2028, 1, 24, 23, 59, 59), false),
            (at(2028, 1, 25, 0, 0), true),
            (at(2028, 2, 1, 23, 59, 59), true),
            (at(2028, 2, 2, 0, 0), false),
            (at(2030, 2, 1, 23, 59, 59), false),
            (at(2030, 2, 2, 0, 0), true),
            (at(2030, 2, 10, 0, 0), false),
        ]
        expectEqual(cases.map { SeasonalEasterEgg.isSpringFestivalSeason(date: $0.0, calendar: sh) }, cases.map(\.1),
                    "春节彩蛋: 2027 / 2028(除夕腊月二十九)与 2030(腊月三十)的除夕前一刻不算、除夕 0 点起、初七最后一刻仍算、初八 0 点结束")
        let instant = at(2027, 2, 5, 0, 30)
        expectEqual([SeasonalEasterEgg.isSpringFestivalSeason(date: instant, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isSpringFestivalSeason(date: instant, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isSpringFestivalSeason(date: date(2027, 2, 5, 0, 0, in: "America/Los_Angeles"),
                                                              calendar: calendar("America/Los_Angeles"))],
                    [true, false, true], "春节彩蛋: 上海除夕 00:30 那一刻洛杉矶还是 02-04;洛杉矶本地 02-05 0 点起算")
        let end = date(2027, 2, 12, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isSpringFestivalSeason(date: end, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isSpringFestivalSeason(date: end, calendar: calendar("Asia/Shanghai"))],
                    [true, false], "春节彩蛋: 洛杉矶初七 23:30 还在,同一刻上海已是初八")
        let ids: [Calendar.Identifier] = [.gregorian, .buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese]
        let newYear = date(2027, 2, 6, 12, 0, in: "Asia/Bangkok")
        let before = date(2027, 2, 4, 12, 0, in: "Asia/Bangkok")
        expectEqual(ids.map { SeasonalEasterEgg.isSpringFestivalSeason(date: newYear, calendar: calendar("Asia/Bangkok", $0)) }
                        + ids.map { SeasonalEasterEgg.isSpringFestivalSeason(date: before, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in true } + ids.map { _ in false }, "春节彩蛋: 系统日历是什么都按农历换算,正月初一算、除夕前一天不算")
    }

    // ---- 情人节 02-14、万圣节 10-31:各只这一天,前一天 23:59 / 当天 0 点 / 当天 23:59 / 次日 0 点 ----
    do {
        let sh = calendar("Asia/Shanghai")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
            date(y, mo, d, h, mi, s, in: "Asia/Shanghai")
        }
        let valentine: [(Date, Bool)] = [
            (at(2027, 2, 13, 23, 59, 59), false),
            (at(2027, 2, 14, 0, 0), true),
            (at(2027, 2, 14, 23, 59, 59), true),
            (at(2027, 2, 15, 0, 0), false),
            (at(2027, 3, 14, 12, 0), false),
            (at(2027, 1, 14, 12, 0), false),
        ]
        expectEqual(valentine.map { SeasonalEasterEgg.isValentinesDay(date: $0.0, calendar: sh) }, valentine.map(\.1),
                    "情人节彩蛋: 02-13 23:59:59 不算、02-14 00:00 起算、02-14 23:59:59 仍算、02-15 00:00 结束,别的月的 14 日不算")
        let halloween: [(Date, Bool)] = [
            (at(2027, 10, 30, 23, 59, 59), false),
            (at(2027, 10, 31, 0, 0), true),
            (at(2027, 10, 31, 23, 59, 59), true),
            (at(2027, 11, 1, 0, 0), false),
            (at(2027, 12, 31, 12, 0), false),
            (at(2027, 8, 31, 12, 0), false),
        ]
        let around: [Date] = [2029, 2037, 2048].flatMap { y in [13, 14, 15].map { at(y, 2, $0, 12, 0) } }
        expectEqual(around.map { SeasonalEasterEgg.festival(on: $0, calendar: sh) },
                    [.springFestival, .valentine, .springFestival,
                     nil, .valentine, .springFestival,
                     .springFestival, .valentine, .springFestival],
                    "情人节彩蛋: 02-14 落在春节里(2029 初二、2037 除夕、2048 初一)那天判情人节,前后照旧春节(2037 的 02-13 是腊月廿九,本来就不在春节里)")
        expectEqual(around.map { SeasonalEasterEgg.isSpringFestivalSeason(date: $0, calendar: sh) },
                    [true, false, true, false, false, true, true, false, true],
                    "春节彩蛋: 02-14 那天春节判据自己让出来,不靠 festival(on:) 的判断顺序")
        expectEqual(halloween.map { SeasonalEasterEgg.isHalloween(date: $0.0, calendar: sh) }, halloween.map(\.1),
                    "万圣节彩蛋: 10-30 23:59:59 不算、10-31 00:00 起算、10-31 23:59:59 仍算、11-01 00:00 结束,别的月的 31 日不算")
        expectEqual([valentine, halloween].flatMap { $0 }.map { SeasonalEasterEgg.festival(on: $0.0, calendar: sh) },
                    [nil, .valentine, .valentine, nil, nil, nil, nil, .halloween, .halloween, nil, .newYear, nil],
                    "情人节 / 万圣节彩蛋: festival(on:) 当天给出这个节日,前后一天都不是")
        let start = at(2027, 2, 14, 0, 30)
        expectEqual([SeasonalEasterEgg.isValentinesDay(date: start, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isValentinesDay(date: start, calendar: calendar("UTC")),
                     SeasonalEasterEgg.isValentinesDay(date: start, calendar: calendar("America/Los_Angeles"))],
                    [true, false, false], "情人节彩蛋: 上海 02-14 00:30 那一刻,UTC 与洛杉矶还是 02-13")
        let late = date(2027, 10, 31, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isHalloween(date: late, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isHalloween(date: late, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isValentinesDay(date: date(2027, 2, 14, 23, 30, in: "America/Los_Angeles"),
                                                       calendar: calendar("Asia/Shanghai"))],
                    [true, false, false], "万圣节 / 情人节彩蛋: 洛杉矶当天 23:30 还在,同一刻上海已是次日")
        let ids: [Calendar.Identifier] = [.buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese, .persian]
        let onDays = [date(2027, 2, 14, 12, 0, in: "Asia/Bangkok"), date(2027, 10, 31, 12, 0, in: "Asia/Bangkok")]
        let offDays = [date(2027, 2, 15, 12, 0, in: "Asia/Bangkok"), date(2027, 10, 30, 12, 0, in: "Asia/Bangkok")]
        func both(_ days: [Date], _ id: Calendar.Identifier) -> [Bool] {
            [SeasonalEasterEgg.isValentinesDay(date: days[0], calendar: calendar("Asia/Bangkok", id)),
             SeasonalEasterEgg.isHalloween(date: days[1], calendar: calendar("Asia/Bangkok", id))]
        }
        expectEqual(ids.flatMap { both(onDays, $0) } + ids.flatMap { both(offDays, $0) },
                    ids.flatMap { _ in [true, true] } + ids.flatMap { _ in [false, false] },
                    "情人节 / 万圣节彩蛋: 佛历 / 伊斯兰历 / 农历 / 希伯来历 / 和历 / 波斯历下照公历 02-14、10-31 算,前后一天不算")
    }

    // ---- 愚人节 04-01:只这一天,前一天 23:59:59 / 当天 0 点 / 当天 23:59:59 / 次日 0 点,跨时区,非公历日历 ----
    do {
        let sh = calendar("Asia/Shanghai")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
            date(y, mo, d, h, mi, s, in: "Asia/Shanghai")
        }
        let cases: [(Date, Bool)] = [
            (at(2027, 3, 31, 23, 59, 59), false),
            (at(2027, 4, 1, 0, 0), true),
            (at(2027, 4, 1, 23, 59, 59), true),
            (at(2027, 4, 2, 0, 0), false),
            (at(2027, 5, 1, 12, 0), false),
            (at(2027, 1, 4, 12, 0), false),
        ]
        expectEqual(cases.map { SeasonalEasterEgg.isAprilFools(date: $0.0, calendar: sh) }, cases.map(\.1),
                    "愚人节彩蛋: 03-31 23:59:59 不算、04-01 00:00 起算、04-01 23:59:59 仍算、04-02 00:00 结束,别的月的 1 日 / 01-04 不算")
        expectEqual(cases.map { SeasonalEasterEgg.festival(on: $0.0, calendar: sh) },
                    [nil, .aprilFools, .aprilFools, nil, nil, nil], "愚人节彩蛋: festival(on:) 当天给出愚人节,前后一天都不是")
        let start = at(2027, 4, 1, 0, 30)
        expectEqual([SeasonalEasterEgg.isAprilFools(date: start, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isAprilFools(date: start, calendar: calendar("UTC")),
                     SeasonalEasterEgg.isAprilFools(date: start, calendar: calendar("America/Los_Angeles"))],
                    [true, false, false], "愚人节彩蛋: 上海 04-01 00:30 那一刻,UTC 与洛杉矶还是 03-31")
        let late = date(2027, 4, 1, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isAprilFools(date: late, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isAprilFools(date: late, calendar: calendar("Asia/Shanghai"))],
                    [true, false], "愚人节彩蛋: 洛杉矶 04-01 23:30 还在,同一刻上海已是 04-02")
        let ids: [Calendar.Identifier] = [.buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese, .persian]
        let on = date(2027, 4, 1, 12, 0, in: "Asia/Bangkok")
        let off = date(2027, 4, 2, 12, 0, in: "Asia/Bangkok")
        expectEqual(ids.map { SeasonalEasterEgg.isAprilFools(date: on, calendar: calendar("Asia/Bangkok", $0)) }
                        + ids.map { SeasonalEasterEgg.isAprilFools(date: off, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in true } + ids.map { _ in false },
                    "愚人节彩蛋: 佛历 / 伊斯兰历 / 农历 / 希伯来历 / 和历 / 波斯历下照公历 04-01 算、04-02 不算")
    }

    // ---- 中秋:农历八月十五当天,前后一天不算,闰八月十五不算,按传入日历的时区换算 ----
    do {
        let sh = calendar("Asia/Shanghai")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
            date(y, mo, d, h, mi, s, in: "Asia/Shanghai")
        }
        let days: [(Int, Int, Int)] = [(2027, 9, 15), (2028, 10, 3), (2029, 9, 22), (2030, 9, 12), (2031, 10, 1), (2032, 9, 19)]
        expectEqual(days.map { SeasonalEasterEgg.isMidAutumn(date: at($0.0, $0.1, $0.2, 0, 0), calendar: sh) }
                        + days.map { SeasonalEasterEgg.isMidAutumn(date: at($0.0, $0.1, $0.2, 23, 59, 59), calendar: sh) },
                    days.map { _ in true } + days.map { _ in true },
                    "中秋彩蛋: 2027-09-15、2028-10-03、2029-09-22、2030-09-12、2031-10-01、2032-09-19 当天 0 点到 23:59:59 都算")
        let neighbours = days.flatMap { day -> [Date] in
            let noon = at(day.0, day.1, day.2, 12, 0)
            return [sh.date(byAdding: .day, value: -1, to: noon)!, sh.date(byAdding: .day, value: 1, to: noon)!]
        }
        expectEqual(neighbours.filter { SeasonalEasterEgg.isMidAutumn(date: $0, calendar: sh) }, [],
                    "中秋彩蛋: 八月十四、十六不算,只十五这一天")
        expectEqual(days.map { SeasonalEasterEgg.festival(on: at($0.0, $0.1, $0.2, 20, 0), calendar: sh) },
                    days.map { _ in .midAutumn }, "中秋彩蛋: festival(on:) 当天给出中秋")
        expectEqual(SeasonalEasterEgg.isMidAutumn(date: at(2052, 10, 7, 20, 0), calendar: sh), false,
                    "中秋彩蛋: 2052-10-07 是闰八月十五,不算")
        var day = at(2052, 1, 1, 12, 0)
        var hits2052: [Date] = []
        while day < at(2053, 1, 1, 12, 0) {
            if SeasonalEasterEgg.isMidAutumn(date: day, calendar: sh) { hits2052.append(day) }
            day = sh.date(byAdding: .day, value: 1, to: day)!
        }
        expectEqual(hits2052.count, 1, "中秋彩蛋: 有闰八月的 2052 年也只有正八月十五那一天")
        let edge = at(2027, 9, 15, 0, 30)
        expectEqual([SeasonalEasterEgg.isMidAutumn(date: edge, calendar: calendar("Asia/Shanghai")),
                     SeasonalEasterEgg.isMidAutumn(date: edge, calendar: calendar("UTC")),
                     SeasonalEasterEgg.isMidAutumn(date: edge, calendar: calendar("America/Los_Angeles"))],
                    [true, false, false], "中秋彩蛋: 上海 09-15 00:30 那一刻,UTC 与洛杉矶还是八月十四")
        let ids: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .persian]
        expectEqual(ids.map { SeasonalEasterEgg.isMidAutumn(date: at(2027, 9, 15, 12, 0), calendar: calendar("Asia/Shanghai", $0)) },
                    ids.map { _ in true }, "中秋彩蛋: 系统日历不管是哪种,都按农历换算")
    }

    // ---- 世界音乐日 06-21:只这一天,跨时区,非公历日历 ----
    do {
        let sh = calendar("Asia/Shanghai")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
            date(y, mo, d, h, mi, s, in: "Asia/Shanghai")
        }
        let cases: [(Date, Bool)] = [
            (at(2027, 6, 20, 23, 59, 59), false),
            (at(2027, 6, 21, 0, 0), true),
            (at(2027, 6, 21, 23, 59, 59), true),
            (at(2027, 6, 22, 0, 0), false),
            (at(2027, 7, 21, 12, 0), false),
            (at(2027, 6, 1, 12, 0), false),
        ]
        expectEqual(cases.map { SeasonalEasterEgg.isWorldMusicDay(date: $0.0, calendar: sh) }, cases.map(\.1),
                    "世界音乐日彩蛋: 06-20 23:59:59 不算、06-21 00:00 起算、23:59:59 仍算、06-22 00:00 结束,别的月的 21 日、6 月别的日子不算")
        expectEqual(cases.map { SeasonalEasterEgg.festival(on: $0.0, calendar: sh) },
                    [nil, .worldMusicDay, .worldMusicDay, nil, nil, nil], "世界音乐日彩蛋: festival(on:) 当天给出世界音乐日")
        let late = date(2027, 6, 21, 23, 30, in: "America/Los_Angeles")
        expectEqual([SeasonalEasterEgg.isWorldMusicDay(date: late, calendar: calendar("America/Los_Angeles")),
                     SeasonalEasterEgg.isWorldMusicDay(date: late, calendar: calendar("Asia/Shanghai"))],
                    [true, false], "世界音乐日彩蛋: 洛杉矶 06-21 23:30 还在,同一刻上海已是 06-22")
        let ids: [Calendar.Identifier] = [.buddhist, .islamicUmmAlQura, .chinese, .hebrew, .japanese, .persian]
        let on = date(2027, 6, 21, 12, 0, in: "Asia/Bangkok")
        let off = date(2027, 6, 22, 12, 0, in: "Asia/Bangkok")
        expectEqual(ids.map { SeasonalEasterEgg.isWorldMusicDay(date: on, calendar: calendar("Asia/Bangkok", $0)) }
                        + ids.map { SeasonalEasterEgg.isWorldMusicDay(date: off, calendar: calendar("Asia/Bangkok", $0)) },
                    ids.map { _ in true } + ids.map { _ in false },
                    "世界音乐日彩蛋: 佛历 / 伊斯兰历 / 农历 / 希伯来历 / 和历 / 波斯历下照公历 06-21 算、06-22 不算")
    }

    // ---- 八段不重叠:逐日看,同一天最多一个节日,每年圣诞 7 天、元旦 2 天、春节 8 天、情人节 / 万圣节 / 愚人节 / 中秋 / 世界音乐日各 1 天 ----
    do {
        let sh = calendar("Asia/Shanghai")
        var day = date(2026, 1, 1, 12, 0, in: "Asia/Shanghai")
        let end = date(2051, 1, 1, 12, 0, in: "Asia/Shanghai")
        var overlaps: [Date] = []
        var counts: [SeasonalEasterEgg.Festival: Int] = [:]
        var mismatched = 0
        while day < end {
            let hits = [SeasonalEasterEgg.Festival.christmas: SeasonalEasterEgg.isChristmasSeason(date: day, calendar: sh),
                        .newYear: SeasonalEasterEgg.isNewYearSeason(date: day, calendar: sh),
                        .springFestival: SeasonalEasterEgg.isSpringFestivalSeason(date: day, calendar: sh),
                        .valentine: SeasonalEasterEgg.isValentinesDay(date: day, calendar: sh),
                        .halloween: SeasonalEasterEgg.isHalloween(date: day, calendar: sh),
                        .aprilFools: SeasonalEasterEgg.isAprilFools(date: day, calendar: sh),
                        .midAutumn: SeasonalEasterEgg.isMidAutumn(date: day, calendar: sh),
                        .worldMusicDay: SeasonalEasterEgg.isWorldMusicDay(date: day, calendar: sh)]
                .filter(\.value).map(\.key)
            if hits.count > 1 { overlaps.append(day) }
            if SeasonalEasterEgg.festival(on: day, calendar: sh) != hits.first { mismatched += 1 }
            for hit in hits { counts[hit, default: 0] += 1 }
            day = sh.date(byAdding: .day, value: 1, to: day)!
        }
        expectEqual(overlaps, [], "节日彩蛋: 2026～2050 每一天最多落在一个节日里")
        expectEqual(mismatched, 0, "节日彩蛋: festival(on:) 跟八个判据一致")
        expectEqual(SeasonalEasterEgg.Festival.allCases.map { counts[$0] },
                    [25 * 7, 25 * 2, 25 * 8 - 7, 25, 25, 25, 25, 25],
                    "节日彩蛋: 25 年里圣诞每年 7 天、元旦每年 2 天、情人节 / 万圣节 / 愚人节 / 中秋 / 世界音乐日每年 1 天,春节每年 8 天、02-14 落在里面的 7 年让出那一天")
    }

    // ---- 调试覆盖 ----
    do {
        let sh = calendar("Asia/Shanghai")
        let christmasEve = date(2026, 12, 24, 20, 0, in: "Asia/Shanghai")
        let plainDay = date(2026, 12, 1, 20, 0, in: "Asia/Shanghai")
        let springDay = date(2027, 2, 7, 20, 0, in: "Asia/Shanghai")
        let valentineDay = date(2027, 2, 14, 20, 0, in: "Asia/Shanghai")
        let halloweenDay = date(2027, 10, 31, 20, 0, in: "Asia/Shanghai")
        let aprilFoolsDay = date(2027, 4, 1, 20, 0, in: "Asia/Shanghai")
        let midAutumnDay = date(2027, 9, 15, 20, 0, in: "Asia/Shanghai")
        let musicDay = date(2027, 6, 21, 20, 0, in: "Asia/Shanghai")
        let forced: [(SeasonalEasterEgg.Forced?, Date)] = [
            (nil, christmasEve), (nil, plainDay), (nil, springDay), (nil, valentineDay), (nil, halloweenDay), (nil, aprilFoolsDay),
            (nil, midAutumnDay), (nil, musicDay),
            (.festival(.christmas), plainDay), (.festival(.newYear), christmasEve), (.festival(.springFestival), plainDay),
            (.festival(.valentine), halloweenDay), (.festival(.halloween), plainDay), (.festival(.aprilFools), christmasEve),
            (.festival(.midAutumn), plainDay), (.festival(.worldMusicDay), midAutumnDay),
            (.off, christmasEve), (.off, springDay), (.off, valentineDay), (.off, halloweenDay), (.off, aprilFoolsDay),
            (.off, midAutumnDay), (.off, musicDay),
        ]
        expectEqual(forced.map { SeasonalEasterEgg.activeFestival(override: $0.0, date: $0.1, calendar: sh) },
                    [.christmas, nil, .springFestival, .valentine, .halloween, .aprilFools, .midAutumn, .worldMusicDay,
                     .christmas, .newYear, .springFestival, .valentine, .halloween, .aprilFools, .midAutumn, .worldMusicDay,
                     nil, nil, nil, nil, nil, nil, nil],
                    "节日彩蛋: 没有覆盖跟日期走,强制某个节日 / 哪个都不是压过日期")
    }

    // ---- 减弱动态效果与窗口可见性 ----
    do {
        let combos: [(Bool, Bool, Bool)] = [(true, false, true), (true, true, true), (true, false, false), (false, false, true)]
        expectEqual(combos.map { SeasonalEasterEgg.backdropAnimating(active: $0.0, reduceMotion: $0.1, windowVisible: $0.2) },
                    [true, false, false, false], "节日彩蛋: 只有节日里、没开减弱动态效果、窗口看得见时背景才飘")
        expectEqual([SeasonalEasterEgg.burstStyle(reduceMotion: false), SeasonalEasterEgg.burstStyle(reduceMotion: true)],
                    [.particles, .greetingOnly], "节日彩蛋: 减弱动态效果时连点只出祝福、不带粒子")
        let spins: [SeasonalEasterEgg.Festival?] = SeasonalEasterEgg.Festival.allCases + [nil]
        expectEqual(spins.map { SeasonalEasterEgg.burstSpinsIcon(festival: $0, reduceMotion: false) },
                    [false, false, false, false, false, true, false, false, false],
                    "愚人节彩蛋: 连点那一阵只有愚人节让图标转一圈,别的节日和不在节日里不转")
        expectEqual(SeasonalEasterEgg.burstSpinsIcon(festival: .aprilFools, reduceMotion: true), false,
                    "愚人节彩蛋: 减弱动态效果时图标不转")
    }

    // ---- 侧栏:「关于」的节日图标、底部装饰放不放得下 ----
    do {
        let festivals: [SeasonalEasterEgg.Festival?] = [.christmas, .newYear, .springFestival, .valentine, .halloween, .aprilFools,
                                                        .midAutumn, .worldMusicDay, nil]
        expectEqual(festivals.map { SeasonalEasterEgg.sidebarAboutGlyph(for: $0) },
                    [.symbol("snowflake"), .symbol("sparkles"), .lantern, .symbol("heart.fill"), .bat, .symbol("theatermasks.fill"),
                     .symbol("moon.stars.fill"), .symbol("music.mic"), nil],
                    "节日彩蛋: 侧栏「关于」圣诞雪花、元旦星星、春节灯笼、情人节爱心、万圣节蝙蝠、愚人节面具、中秋月亮星星、世界音乐日话筒,不在节日里回到原图标")
        let sh = calendar("Asia/Shanghai")
        let byOverride: [SeasonalEasterEgg.Forced?] = [.festival(.springFestival), .off, nil]
        expectEqual(byOverride.map {
            SeasonalEasterEgg.sidebarAboutGlyph(for: SeasonalEasterEgg.activeFestival(
                override: $0, date: date(2026, 12, 24, 20, 0, in: "Asia/Shanghai"), calendar: sh))
        }, [.lantern, nil, .symbol("snowflake")], "节日彩蛋: 侧栏图标跟着调试覆盖走,强制 none 回到原图标")
        let cases: [(Double, Double)] = [(300, 500), (300, 312), (300, 311.9), (480, 450), (.infinity, 500)]
        expectEqual(cases.map { SeasonalEasterEgg.sidebarDecorationFits(lastRowBottom: $0.0, decorationTop: $0.1, gap: 12) },
                    [true, true, false, false, false],
                    "节日彩蛋: 侧栏底部装饰只在最后一行下面留得出间距时画,侧栏太矮、还没量到时不画")
    }

    // ---- 背景层重建、连点那一阵的爱心 ----
    do {
        expectEqual([E.backdropNeedsRebuild(builtHeight: 600, height: 600), E.backdropNeedsRebuild(builtHeight: 600, height: 601),
                     E.backdropNeedsRebuild(builtHeight: 600, height: 601.5), E.backdropNeedsRebuild(builtHeight: 600, height: 400)],
                    [false, false, true, false], "节日彩蛋: 背景层只在页面比建的时候高出 1 点以上时重建,变矮不重建")
        expectEqual(E.backdropSettleSeconds > 0 && E.backdropSettleSeconds <= 0.5, true,
                    "节日彩蛋: 重建等高度停下来再做,不超过半秒")
        // 最慢的心:速度 80、往上加速度 20,飞过 600 点高的页面约 5 秒(rain 里的参数),最多偏转不到 45 度。
        let slowest = (-80.0 + (80.0 * 80.0 + 2 * 20.0 * 612).squareRoot()) / 20
        expectEqual(E.burstHeartSpinRange * slowest < .pi / 4, true, "节日彩蛋: 情人节那一阵的爱心飞完一程最多偏转不到 45 度,不会侧躺、倒过来")
        // 愚人节背景的问号(速度 20、上下浮 6):寿命按页面高算,设置窗口只有高度下限、能拉到整块高屏,页面 300～3000 点高都扫一遍,
        // 一程最多偏转不到 45 度;730 点高(设置窗口默认)时跟每秒 0.012 一样(见 14 章决策 303)。
        let tilts = stride(from: 300.0, through: 3000, by: 10).map { height -> Double in
            let lifetime = E.driftLifetime(pageHeight: height, velocity: 20, velocityRange: 6)
            return E.driftQuestionSpinRange(lifetime: lifetime) * lifetime
        }
        expectEqual(tilts.allSatisfy { $0 <= E.driftQuestionMaxTilt + 1e-9 } && E.driftQuestionMaxTilt < .pi / 4, true,
                    "愚人节彩蛋: 背景的问号飘完一程最多偏转不到 45 度,窗口再高也不会转成倒立")
        expectEqual([E.driftLifetime(pageHeight: 730, velocity: 20, velocityRange: 6),
                     E.driftLifetime(pageHeight: 1440, velocity: 20, velocityRange: 6),
                     E.driftLifetime(pageHeight: 100, velocity: 4, velocityRange: 6)].map { ($0 * 1e6).rounded() / 1e6 },
                    [56.285714, 107, 132], "节日彩蛋: 背景粒子活到按最慢速度飘出对面那条边再多 2 秒")
        expectEqual([E.driftQuestionSpinRange(lifetime: E.driftLifetime(pageHeight: 730, velocity: 20, velocityRange: 6)),
                     E.driftQuestionSpinRange(lifetime: 107) * 107].map { ($0 * 1e9).rounded() / 1e9 },
                    [0.012, 0.7], "愚人节彩蛋: 默认高度每秒 0.012;1440 点高一程偏 0.7 弧度(四十度上下)")
        let festivalSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/FestivalEasterEgg.swift"), encoding: .utf8)) ?? ""
        let rebuild = sourceBody("private func rebuild(in host: CALayer) {", in: festivalSource)
        expectEqual([sourceHas(rebuild, "SeasonalEasterEgg.driftLifetime(pageHeight: Double(bounds.height)"),
                     sourceHas(rebuild, "cell.spinRange = kind.spinRangeForLifetime.map { CGFloat($0(lifetime)) } ?? kind.spinRange")],
                    [true, true], "愚人节彩蛋: 背景问号的转速按这一次重建时的寿命(页面高)算")
        expectEqual([E.Forced.queryValue(.festival(.valentine)), E.Forced.queryValue(.festival(.aprilFools)),
                     E.Forced.queryValue(.festival(.midAutumn)), E.Forced.queryValue(.festival(.worldMusicDay)),
                     E.Forced.queryValue(.off), E.Forced.queryValue(nil)],
                    ["valentine", "aprilfools", "midautumn", "worldmusicday", "none", "auto"], "节日彩蛋: 调试覆盖的写法(深链往返和日志共用)")
    }

    // ---- 连点计数:2 秒内 5 下 ----
    do {
        var quick = SeasonalEasterEgg.TapStreak()
        expectEqual([0, 0.4, 0.8, 1.2, 1.6].map { quick.register(at: $0) }, [false, false, false, false, true],
                    "节日彩蛋: 2 秒内第 5 下凑够")
        expectEqual([1.7, 1.8, 1.9, 2.0].map { quick.register(at: $0) }, [false, false, false, false],
                    "节日彩蛋: 凑够之后从头数,紧接着的 4 下不算")
        var slow = SeasonalEasterEgg.TapStreak()
        expectEqual([0, 0.6, 1.2, 1.8, 2.4].map { slow.register(at: $0) }, [false, false, false, false, false],
                    "节日彩蛋: 5 下拖过 2 秒不算")
        expectEqual(slow.register(at: 2.5), true, "节日彩蛋: 最近 2 秒里凑满 5 下就算,早的那下滑出窗口")
        var edge = SeasonalEasterEgg.TapStreak()
        expectEqual([10, 10.5, 11, 11.5, 12].map { edge.register(at: $0) }.last, true, "节日彩蛋: 首尾正好 2 秒也算")
    }

    // ---- 金色版:约 1/50,随机源可注入 ----
    do {
        var low = GoldenBurstConstantRNG(value: 0)
        var high = GoldenBurstConstantRNG(value: .max)
        expectEqual([E.isGoldenBurst(using: &low), E.isGoldenBurst(using: &high)], [true, false],
                    "金色版彩蛋: 骰子落在 0 是金色版,落在别处照常")
        var seeded = GoldenBurstSplitMix64(state: 20261218)
        let golden = (0..<5000).filter { _ in E.isGoldenBurst(using: &seeded) }.count
        expectEqual(E.goldenBurstOdds, 50, "金色版彩蛋: 五十分之一")
        expectEqual((60...140).contains(golden), true, "金色版彩蛋: 固定种子掷 5000 次,金色版约 100 次(实得 \(golden))")
    }

    // ---- 灵动岛彩蛋碎屑:灵动岛看不见时不算,3 秒内只认一次 ----
    do {
        var gate = NotchConfettiGate()
        expectEqual([gate.accept(at: 10, surfaceVisible: true), gate.accept(at: 12.9, surfaceVisible: true),
                     gate.accept(at: 13, surfaceVisible: true)],
                    [true, false, true], "灵动岛彩蛋: 第一次就撒,2.9 秒后那次不认,满 3 秒再认")
        var hidden = NotchConfettiGate()
        expectEqual([hidden.accept(at: 0, surfaceVisible: false), hidden.accept(at: 1, surfaceVisible: true),
                     hidden.accept(at: 2, surfaceVisible: true)],
                    [false, true, false], "灵动岛彩蛋: 灵动岛看不见时什么都不做,也不占 3 秒的额度")
        expectEqual(NotchConfettiGate.minInterval, 3, "灵动岛彩蛋: 限流 3 秒")
    }

    // ---- 接线契约 ----
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String {
            let raw = (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
            return strippingCommentLines(raw)
        }
        let egg = code("Settings/FestivalEasterEgg.swift")
        let sidebarDecor = code("Settings/FestivalSidebarDecor.swift")
        expectEqual(sidebarDecor.isEmpty, false, "节日彩蛋: 读得到 FestivalSidebarDecor.swift")
        let accessories = code("Settings/FestivalIconAccessories.swift")
        expectEqual([egg.isEmpty, accessories.isEmpty], [false, false], "节日彩蛋: 读得到 FestivalEasterEgg.swift 与 FestivalIconAccessories.swift")
        expectEqual((egg + accessories + sidebarDecor).contains("TimelineView("), false, "节日彩蛋: 不许用 TimelineView 逐帧驱动粒子")
        expectEqual(sourceCount(egg, "CAEmitterLayer()"), 6,
                    "节日彩蛋: 背景飘落、撒下来 / 飘上去的那一阵、烟花、蝙蝠群、满月散开、四角音符都交给粒子发射器")
        expectEqual(sourceHas(sourceBody("struct SettingsPageBackdrop", in: egg),
                              "SeasonalEasterEgg.backdropAnimating(active: festival != nil, reduceMotion: reduceMotion,\n windowVisible: windowVisible), let festival"),
                    true, "节日彩蛋: 背景飘落看节日、减弱动态效果和窗口可见性")
        expectEqual(sourceHas(sourceBody("struct FestivalBurstOverlay", in: egg),
                              "if SeasonalEasterEgg.burstStyle(reduceMotion: reduceMotion) == .particles"), true,
                    "节日彩蛋: 连点那一阵看减弱动态效果")
        expectEqual([sourceHas(egg, "cell.emissionLongitude = style.rises ? .pi : 0"), sourceHas(egg, "cell.emissionLongitude = rises ? .pi : 0")],
                    [true, true], "节日彩蛋: 线形发射器经度 0 往下落、π 往上飘(写成 ±π/2 会横着飘)")
        expectEqual(sourceHas(egg, "emitter.emitterPosition = CGPoint(x: bounds.midX, y: rises ? -12 : bounds.height + 12)"), true,
                    "节日彩蛋: 往上飘的那一阵(情人节)从下沿之外生出,往下撒的从上沿之外")
        let flock = sourceBody("private func batFlock", in: egg)
        expectEqual([sourceHas(flock, "emitter.emitterShape = .rectangle"), sourceHas(flock, "bat.emissionLongitude = 0"),
                     sourceHas(flock, "emitter.emitterPosition = CGPoint(x: -24,")],
                    [true, true, true], "节日彩蛋: 蝙蝠群从左沿之外的竖条里生出、经度 0 朝右横穿页面")
        expectEqual(sourceHas(sourceBody("func fireIfNeeded", in: egg),
                              "case .christmas, .springFestival, .aprilFools: rain(in: layer, rises: false)\ncase .valentine: rain(in: layer, rises: true)\ncase .newYear: fireworks(in: layer)\ncase .halloween: batFlock(in: layer)\ncase .midAutumn: moonRise(in: layer)\ncase .worldMusicDay: cornerJam(in: layer)"),
                    true, "节日彩蛋: 圣诞、春节、愚人节往下撒,情人节往上飘、元旦放烟花、万圣节一群蝙蝠、中秋升月、世界音乐日四角合奏")
        expectEqual(sourceHas(sourceBody("func fireIfNeeded", in: egg),
                              "if golden {\nrain(in: layer, rises: false, golden: true)\ndropRecord(in: layer)\nreturn\n}\nswitch festival {"),
                    true, "金色版彩蛋: 金色版不分节日,全金碎屑加金唱片,压过这个节日原来那一阵")
        expectEqual(sourceHas(egg, "static let notes: [CGImage?] = [\"♪\", \"♫\", \"♬\"]"), true,
                    "世界音乐日彩蛋: 正立的 ♪ ♫ ♬,跟愚人节的倒立音符拉开")
        let jam = sourceBody("private func cornerJam", in: egg)
        expectEqual([sourceHas(jam, "emitter.emitterShape = .point"), sourceHas(jam, "(CGPoint(x: 0, y: 0), .pi / 4),"),
                     sourceHas(jam, "(CGPoint(x: w, y: h), -.pi * 3 / 4),")],
                    [true, true, true], "世界音乐日彩蛋: 四个角的点发射器,经度按 xy 平面朝页面中间")
        let driftStyles = sourceBody("static func of(_ festival: SeasonalEasterEgg.Festival) -> DriftStyle", in: egg)
        expectEqual([sourceHas(driftStyles, "DriftKind(art: ParticleArt.upsideDownNote,"),
                     sourceHas(driftStyles, "DriftKind(art: ParticleArt.questionMark,"),
                     sourceHas(driftStyles, "spinRangeForLifetime: SeasonalEasterEgg.driftQuestionSpinRange(lifetime:)),\n], rises: true)")],
                    [true, true, true], "愚人节彩蛋: 背景是倒立音符和问号往上飘,问号只按 driftQuestionSpinRange 微微歪")
        expectEqual(sourceHas(egg, "static let upsideDownNote: CGImage? = symbol(\"music.note\", weight: .semibold, upsideDown: true)"), true,
                    "愚人节彩蛋: 发射单元没有初始角度,倒立音符画进贴图里")
        expectEqual(sourceHas(egg, "emitter.emitterPosition = CGPoint(x: bounds.midX, y: style.rises ? -10 : bounds.height + 10)"), true,
                    "节日彩蛋: 往上飘的从下沿之外生出,往下落的从上沿之外")
        expectEqual(sourceCount(egg, "override func hitTest(_ point: NSPoint) -> NSView? { nil }"), 2,
                    "节日彩蛋: 两层粒子视图都不吃点击")
        expectEqual(sourceHas(sourceBody("private func rainCells(", in: egg),
                              "pieces(Self.valentineHearts, birthRate: 8, scale: 0.8, art: ParticleArt.heart, spin: 0,\nspinRange: CGFloat(SeasonalEasterEgg.burstHeartSpinRange))"),
                    true, "节日彩蛋: 情人节那一阵的爱心不带匀速转动,只按 burstHeartSpinRange 微微歪")
        expectEqual(sourceHas(sourceBody("struct FestivalGreeting: View", in: egg), "mark\n.accessibilityHidden(true)"), true,
                    "节日彩蛋: 祝福前的小图标对旁白隐藏,五个节日一致")
        let driftLayout = sourceBody("override func layout()", in: sourceBody("private final class FestivalDriftNSView", in: egg))
        expectEqual([sourceHas(driftLayout, "guard let emitter else {\nrebuild(in: host)\nreturn\n}"),
                     sourceHas(driftLayout, "if SeasonalEasterEgg.backdropNeedsRebuild(builtHeight: Double(builtHeight), height: Double(bounds.height)) {\nscheduleRebuild()"),
                     driftLayout.contains("abs(bounds.height - builtHeight)")],
                    [true, true, false], "节日彩蛋: 背景层只在页面变高时重建,而且等高度停下来再建(拖着改大小时不每帧重建)")
        expectEqual(sourceHas(sourceBody("private func scheduleRebuild()", in: egg),
                              "DispatchQueue.main.asyncAfter(deadline: .now() + SeasonalEasterEgg.backdropSettleSeconds, execute: work)"),
                    true, "节日彩蛋: 重建推迟 backdropSettleSeconds,期间再变就往后推")
        let design = code("Settings/SettingsDesignSystem.swift")
        expectEqual(sourceCount(design, ".background(SettingsPageBackdrop())"), 2,
                    "节日彩蛋: 两种页面容器的底色都走 SettingsPageBackdrop,粒子在卡片下面")
        let settings = code("SettingsView.swift")
        expectEqual(sourceHas(settings, ".environment(\\.settingsFestival, seasonal.festival)"), true,
                    "节日彩蛋: 只由设置窗口根视图写入节日")
        expectEqual(sourceHas(settings, "guard festival != nil, iconTaps.register(at: ProcessInfo.processInfo.systemUptime) else { return }\nfireFestivalBurst()"),
                    true, "节日彩蛋: 关于页连点图标走 TapStreak,不在节日里不算")
        let fire = sourceBody("private func fireFestivalBurst(", in: settings)
        expectEqual([sourceHas(fire, "festivalBursts &+= 1"),
                     sourceHas(fire, "guard SeasonalEasterEgg.burstSpinsIcon(festival: festival, reduceMotion: reduceMotion) else { return }"),
                     sourceHas(settings, "if let festival { FestivalIconAccessory(festival: festival) }\n}\n.rotationEffect(.degrees(Double(iconTurns) * 360))"),
                     sourceHas(settings, "if festival != nil { fireFestivalBurst(forceGolden: forceGolden) }")],
                    [true, true, true, true], "愚人节彩蛋: 连点和调试深链走同一个入口,图标连同配件转一圈只看 burstSpinsIcon")
        expectEqual([sourceHas(fire, "let golden = forceGolden || SeasonalEasterEgg.isGoldenBurst()\nfestivalGolden = golden\nfestivalBursts &+= 1"),
                     sourceHas(settings, "FestivalBurstOverlay(festival: festival, trigger: festivalBursts, golden: festivalGolden).id(festival)")],
                    [true, true], "金色版彩蛋: 只在关于页那一阵里掷骰,骰子先定再加一阵(两个一起交给 FestivalBurstOverlay)")
        let confettiCenter = code("UI/NotchConfettiCenter.swift")
        expectEqual([confettiCenter.isEmpty, confettiCenter.contains("NotchLyricsWindowController"),
                     sourceHas(confettiCenter, "let visible = AppSettings.shared.notchOverlayEnabled && surfaces.values.contains { $0() }")],
                    [false, false, true], "灵动岛彩蛋: 只看已登记的灵动岛实例,不碰 NotchLyricsWindowController.shared(一碰就建窗口)")
        expectEqual(sourceHas(code("Settings/DeepLinkRouter.swift"), "case .confetti:\nNotchConfettiCenter.shared.request()"), true,
                    "灵动岛彩蛋: lyrimuse://confetti 只交给 NotchConfettiCenter,不开窗、不激活 App")
        expectEqual(sourceHas(code("UI/NotchLyricsWindowController.swift"),
                              "guard let self, self.canShowMilestone else { return }\nself.confettiBursts &+= 1"), true,
                    "灵动岛彩蛋: 碎屑只撒在此刻看得见的灵动岛上,跟收听里程碑同一个可见判据")
        expectEqual(sourceHas(sourceBody("private func sidebarLabel", in: settings),
                              "if tab == .about, let festival = seasonal.festival { FestivalAboutBadge(festival: festival) } else { iconBadge(tab.icon, tint: tab.tint, top: tab.tintTop) }"),
                    true, "节日彩蛋: 只在侧栏渲染处给「关于」换节日图标,不在节日里用原图标")
        expectEqual(sourceHas(settings, "case .about: return \"info\""), true,
                    "节日彩蛋: SettingsTab.about 的图标不动,设置搜索和功能清单里的「关于」不受节日影响")
        expectEqual(sourceHas(settings, ".overlay(alignment: .bottom) { if !isSearchingSettings, let festival = seasonal.festival { FestivalSidebarFooter(festival: festival, layout: seasonal.sidebarLayout) } }"),
                    true, "节日彩蛋: 侧栏底部装饰盖在列表外层、贴底,搜索时不画")
        expectEqual(sourceHas(settings, ".onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { seasonal.sidebarLayout.update(lastRowBottom: $0) } .tag(SettingsSidebarItem.labs)"),
                    true, "节日彩蛋: 量的是侧栏最后一行(实验室)的下沿")
        let footer = sourceBody("struct FestivalSidebarFooter", in: sidebarDecor)
        expectEqual([sourceHas(footer, ".allowsHitTesting(false)"), sourceHas(footer, ".accessibilityHidden(true)"),
                     sourceHas(footer, "if layout.fits {"),
                     sourceHas(footer, ".onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { layout.update(footerTop: $0) }")],
                    [true, true, true, true], "节日彩蛋: 侧栏底部装饰不吃点击、读屏跳过,放不下时不画,一直量自己的上沿")
        expectEqual(sourceHas(sourceBody("var fits: Bool", in: sidebarDecor),
                              "SeasonalEasterEgg.sidebarDecorationFits(lastRowBottom: Double(lastRowBottom), decorationTop: Double(footerTop),"),
                    true, "节日彩蛋: 放不放得下走 Core 判据")
        expectEqual(sourceHas(settings, "if let festival { FestivalIconAccessory(festival: festival) }"), true,
                    "节日彩蛋: 关于页图标按节日戴 / 挂配件")
        expectEqual(sourceHas(sourceBody("struct FestivalIconAccessory", in: accessories),
                              "case .christmas: ChristmasHatOnIcon()\ncase .springFestival: LanternOnIcon()\ncase .newYear: PartyHatOnIcon()\ncase .valentine: HeartOnIcon()\ncase .halloween: WitchHatOnIcon()\ncase .aprilFools: JesterHatOnIcon()\ncase .midAutumn: RabbitEarsOnIcon()\ncase .worldMusicDay: HeadphonesOnIcon()"),
                    true, "节日彩蛋: 圣诞戴帽、春节挂灯笼、元旦戴派对帽、情人节贴一颗心、万圣节戴巫师帽、愚人节戴小丑帽、中秋长兔耳、世界音乐日戴耳机")
        expectEqual(["struct FestivalIconAccessory", "struct ChristmasHatOnIcon", "struct LanternOnIcon", "struct PartyHatOnIcon",
                     "struct HeartOnIcon", "struct WitchHatOnIcon", "struct JesterHatOnIcon", "struct RabbitEarsOnIcon",
                     "struct HeadphonesOnIcon"]
                        .filter { !sourceHas(sourceBody($0, in: accessories), ".allowsHitTesting(false)") }, [],
                    "节日彩蛋: 盖在图标上的配件层都不吃点击,连点图标才点得到")
    }
}

/// 金色版单测用:每次都吐同一个数。
private struct GoldenBurstConstantRNG: RandomNumberGenerator {
    let value: UInt64
    mutating func next() -> UInt64 { value }
}

/// 金色版单测用:固定种子的 SplitMix64。
private struct GoldenBurstSplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
