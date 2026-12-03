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
            var rng = SystemRandomNumberGenerator()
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

    // 接线:两个面板整张列表一次算分隔行、content 只取一次 items;合并明细按月分组用游标。
    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    let panels = (try? String(contentsOf: ui.appendingPathComponent("UI/RecentListensPanel.swift"), encoding: .utf8)) ?? ""
    let popover = (try? String(contentsOf: ui.appendingPathComponent("PlayCountBreakdownPopover.swift"), encoding: .utf8)) ?? ""
    let parts = panels.components(separatedBy: "struct PendingListensPanel: View {")
    expectEqual(parts.count, 2, "播放记录面板:文件里认得出 PendingListensPanel")
    for (name, part) in zip(["RecentListensPanel", "PendingListensPanel"], parts) {
        let items = sourceBody("private var items: [Item] {", in: part)
        let content = sourceBody("@ViewBuilder private var content: some View {", in: part)
        expectEqual(sourceHas(items, "RelativeDayFormat.dayLabels(rows.map") && !sourceHas(items, "dayLabel("), true,
                    "\(name).items:整张列表一次算分隔行,不逐行调 dayLabel")
        expectEqual(sourceCount(content, "items"), 1, "\(name).content:一次 body 只取一次 items")
    }
    expectEqual(appCodeOccurrences(of: "RelativeDayFormat.dayLabel("), ["lyrimuse/PlayCountBreakdownPopover.swift"],
                "逐条 dayLabel 只剩合并明细弹框按可见行调的那一处")
    let monthsBody = sourceBody("private static func months(", in: popover)
    expectEqual(sourceHas(monthsBody, "CalendarSpanCursor(calendar: cal, component: .month)")
                && sourceHas(monthsBody, "if span == nil || span != keyedSpan {"), true,
                "合并明细按月分组:同一个月连着的行不再查日历")
}
