import Foundation
import LyrimuseCore

/// 列表日期分组按段查日历(`CalendarSpanCursor` / `RelativeDay`,07 章决策 225):跟逐条判今天 / 昨天 / 哪一天结果一样,
/// 日历只按出现的段数查;两个播放记录面板和合并明细弹框的分组都走它。
func calendarSpanChecks() {
    print("\n== 列表日期分组按段查日历 ==")

    // 逐条判的参照:同 isDateInToday / isDateInYesterday / startOfDay,只是「现在」由参数给。
    func reference(_ date: Date, now: Date, _ cal: Calendar) -> RelativeDay {
        if cal.isDate(date, inSameDayAs: now) { return .today }
        if let before = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: before) { return .yesterday }
        return .day(cal.startOfDay(for: date))
    }

    // 夏令时在零点切换的时区(圣地亚哥那天从 01:00 开始)、纽约、上海;「现在」落在切换日前后,时刻含恰好零点的。
    let zones = ["America/Santiago", "America/New_York", "Asia/Shanghai"]
    let nows: [(Int, Int, Int, Int)] = [(2026, 9, 7, 10), (2026, 9, 6, 0), (2026, 11, 2, 23), (2026, 3, 9, 1), (2027, 1, 1, 0)]
    var mismatches = 0, cases = 0
    for zone in zones {
        guard let tz = TimeZone(identifier: zone) else { continue }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        for (y, m, d, h) in nows {
            guard let now = cal.date(from: DateComponents(year: y, month: m, day: d, hour: h)) else { continue }
            let midnights = (-15...1).compactMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now)) }
            var dates = (0..<(16 * 24 * 60 / 37)).map { now.addingTimeInterval(-Double($0) * 37 * 60) }
            dates += midnights + midnights.map { $0.addingTimeInterval(-0.001) }
            dates.sort(by: >)
            var shuffled = dates
            var rng = SeededGenerator(seed: 0x1203)
            shuffled.shuffle(using: &rng)
            for input in [dates, shuffled] {
                let got = RelativeDay.classify(input, now: now, calendar: cal)
                let want = input.map { reference($0, now: now, cal) }
                cases += input.count
                mismatches += zip(got, want).filter { $0 != $1 }.count
                if got.count != want.count { mismatches += 1 }
            }
        }
    }
    expectEqual(mismatches, 0, "今天 / 昨天 / 哪一天:按段判跟逐条判一样(\(cases) 条,含夏令时零点切换、恰好零点、乱序)")

    // 13 天 2000 条倒序:日历只按天数查(今天、昨天各一次,其余每天一次),不随条数涨。
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 2, minute: 51))!
        let dates = (0..<2000).map { now.addingTimeInterval(-Double($0) * 13 * 86_400 / 2000) }
        var cursor = CalendarSpanCursor(calendar: cal, component: .day)
        _ = RelativeDay.classify(dates, now: now, cursor: &cursor)
        let days = Set(dates.map { cal.startOfDay(for: $0) }).count
        expectEqual(cursor.lookups <= days + 2, true, "2000 条跨 \(days) 天只查 \(cursor.lookups) 次日历(上限天数 + 2)")

        var months = CalendarSpanCursor(calendar: cal, component: .month)
        let plays = (0..<600).map { now.addingTimeInterval(-Double($0) * 80 * 86_400 / 600) }
        let keys = plays.map { months.span(containing: $0)?.start }
        let monthCount = Set(plays.map { cal.dateComponents([.year, .month], from: $0) }).count
        expectEqual(months.lookups, monthCount, "按月分组:600 条跨 \(monthCount) 个月只查 \(monthCount) 次")
        expectEqual(keys.map { $0.map { cal.dateComponents([.year, .month], from: $0) } },
                    plays.map { cal.dateComponents([.year, .month], from: $0) }, "按月分组:每条落在自己那个月")
    }

    // 按天分组(07 章决策 226):同月同日、不同年的两天分两组,组头 id 按那一天、不重复;不在今年的带年。
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
        let now = at(2026, 12, 3, 9)
        // 中间整年没听:今年 12 月 1 日之后紧接着去年 12 月 1 日。
        let adjacent = [at(2026, 12, 3, 8), at(2026, 12, 1, 22), at(2026, 12, 1, 9), at(2025, 12, 1, 23), at(2025, 12, 1, 7),
                        at(2024, 12, 1, 12)]
        let g = RelativeDay.groups(adjacent, now: now, calendar: cal)
        expectEqual(g.map(\.range), [0..<1, 1..<3, 3..<5, 5..<6], "按天分组: 同月同日、不同年的两天紧挨着也分两组")
        expectEqual(g.map(\.showsYear), [false, false, true, true], "按天分组: 不在今年的日子组头带年")
        expectEqual(Set(g.map(\.id)).count, g.count, "按天分组: 组头 id 不重复")
        expectEqual(g.first?.day, .today, "按天分组: 今天那组")
        // 同一天断成两段(输入没排好):两段各一组,id 仍不重复。
        let broken = RelativeDay.groups([at(2026, 11, 30, 9), at(2025, 11, 30, 9), at(2026, 11, 30, 8)], now: now, calendar: cal)
        expectEqual([broken.count, Set(broken.map(\.id)).count], [3, 3], "按天分组: 同一天断成两段时各一组、id 不重复")
        // 跟逐条判的参照对拍:组是参照里连着同一天的段。
        let dense = (0..<900).map { now.addingTimeInterval(-Double($0) * 41 * 3600 / 3) }
        let want = dense.map { reference($0, now: now, cal) }
        var runs: [Range<Int>] = []
        for i in want.indices where i == 0 || want[i] != want[i - 1] { runs.append(i..<i) }
        for i in runs.indices { runs[i] = runs[i].lowerBound..<(i + 1 < runs.count ? runs[i + 1].lowerBound : want.count) }
        let got = RelativeDay.groups(dense, now: now, calendar: cal)
        expectEqual(got.map(\.range), runs, "按天分组: 跟逐条判的参照分出一样的段(900 条跨 \(runs.count) 天、跨年)")
        expectEqual(got.map(\.day), runs.map { want[$0.lowerBound] }, "按天分组: 每组那一天跟参照一样")
        expectEqual(RelativeDay.groups([], now: now, calendar: cal), [], "按天分组: 空列表没有组")
    }

    // 按键记住(待补交收听面板的排序分组用它):键没变不重算。
    do {
        let memo = KeyedMemo<Int, [Int]>()
        let first = memo.value(for: 1) { [3, 1, 2].sorted() }
        let again = memo.value(for: 1) { [] }
        let next = memo.value(for: 2) { [9] }
        expectEqual([first, again, next, memo.value(for: 2) { [] }], [[1, 2, 3], [1, 2, 3], [9], [9]], "按键记住: 键没变给上一次的结果")
        expectEqual(memo.computes, 2, "按键记住: 两个键只算两次")
    }

    // 随机输入用带种子的生成器,红了能复现。
    let selftestDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let systemRandom = "SystemRandom" + "NumberGenerator()"
    let unseeded = ((try? FileManager.default.contentsOfDirectory(atPath: selftestDir.path)) ?? []).filter { name in
        name.hasSuffix(".swift") && sourceBytes((try? String(contentsOf: selftestDir.appendingPathComponent(name),
                                                                encoding: .utf8)) ?? "", contain: systemRandom)
    }.sorted()
    expectEqual(unseeded, [], "selftest 的随机输入用 SeededGenerator,不用每次不一样的系统随机数")

    // 接线:两个面板整张列表一次算分隔行、content 只取一次 items;合并明细按月分组用游标。
    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    let panels = (try? String(contentsOf: ui.appendingPathComponent("UI/RecentListensPanel.swift"), encoding: .utf8)) ?? ""
    let popover = (try? String(contentsOf: ui.appendingPathComponent("PlayCountBreakdownPopover.swift"), encoding: .utf8)) ?? ""
    let parts = panels.components(separatedBy: "struct PendingListensPanel: View {")
    expectEqual(parts.count, 2, "播放记录面板:文件里认得出 PendingListensPanel")
    for (name, part) in zip(["RecentListensPanel", "PendingListensPanel"], parts) {
        let grouping = sourceBody(name == "RecentListensPanel" ? "private var items: [Item] {"
                                  : "private static func grouped(", in: part)
        let content = sourceBody("@ViewBuilder private var content: some View {", in: part)
        expectEqual(sourceHas(grouping, "RelativeDayFormat.dayGroups(rows.map") && !sourceHas(grouping, "dayLabel"), true,
                    "\(name).items:整张列表一次算分隔行,不逐行调 dayLabel")
        // 分组和组头的 id 按那一天,不按文案(07 章决策 226)。
        expectEqual([sourceHas(grouping, "out.append(.header(id: day.group.id, label: day.label))"),
                     sourceHas(grouping, "lastLabel"), sourceHas(part, "case .header(let s): return \"h:\" + s")],
                    [true, false, false], "\(name).items:按天分组、组头 id 用那一天,不拿文案判换组、当 id")
        expectEqual(sourceCount(content, "items"), 1, "\(name).content:一次 body 只取一次 items")
    }
    // 待补交收听面板:排序和分组按清单换过几次记住,body 里只读缓存(悬停、轮询空跑不重排,07 章决策 226)。
    let pendingItems = sourceBody("private var items: [Item] {", in: parts.last ?? "")
    let backfill = (try? String(contentsOf: ui.appendingPathComponent("Settings/ScrobbleBackfillService.swift"),
                                encoding: .utf8)) ?? ""
    expectEqual([sourceHas(pendingItems, "itemsMemo.value(for: key) { Self.grouped(backfill.pending?.items ?? []) }"),
                 sourceHas(pendingItems, "generation: backfill.pendingGeneration"),
                 sourceHas(pendingItems, "sorted"),
                 sourceHas(sourceBody("@Published private(set) var pending: Outcome? {", in: backfill),
                           "didSet { pendingGeneration &+= 1 }")],
                [true, true, false, true], "PendingListensPanel.items:不在 body 路径上排序,按待补清单换过几次记住结果")
    let dayFormat = sourceBody("enum RelativeDayFormat {", in: parts.first ?? "")
    expectEqual(sourceHas(dayFormat, "make(\"yMd\")") && sourceHas(dayFormat, "dayFormatter(showsYear: group.showsYear)"), true,
                "日期分隔行:不在今年的日子带年")
    expectEqual(appCodeOccurrences(of: "RelativeDayFormat.dayLabel("), ["lyrimuse/PlayCountBreakdownPopover.swift"],
                "逐条 dayLabel 只剩合并明细弹框按可见行调的那一处")
    let monthsBody = sourceBody("private static func months(", in: popover)
    expectEqual(sourceHas(monthsBody, "CalendarSpanCursor(calendar: cal, component: .month)")
                && sourceHas(monthsBody, "if span == nil || span != keyedSpan {"), true,
                "合并明细按月分组:同一个月连着的行不再查日历")
}
