import Foundation

/// 收听热力图(GitHub 贡献图那种:列 = 周、行 = 周一到周日、色深 = 当天次数)的排格子和色阶,纯值。ListenBrainz 页的热力图用;
/// 跟 Last.fm 那张(`LastfmHeatmapView`)同一套排法和取色规则。见 12 章决策 127。
public enum ListeningHeatmap {
    public struct Day: Equatable, Sendable {
        /// "yyyy-MM-dd",对 `dailyCounts` 的键。
        public let key: String
        public let month: Int
        public let day: Int
        /// 今天之后的天(不读次数,画得更淡)。
        public let isFuture: Bool
    }

    public struct Week: Equatable, Sendable {
        /// 7 格,周一 = 0;不属于这一年的格子是 nil。
        public let days: [Day?]
        /// 这一列里有某月 1～7 号、且上一列没标过这个月时是那个月份。
        public let monthLabel: Int?
    }

    /// 一年切成周列(周一起始),1 月 1 日所在周的周一起、到 12 月 31 日。
    public static func weeks(year: Int, today: Date, calendar base: Calendar) -> [Week] {
        var cal = base
        cal.firstWeekday = 2
        guard let jan1 = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
              let dec31 = cal.date(from: DateComponents(year: year, month: 12, day: 31)) else { return [] }
        let todayStart = cal.startOfDay(for: today)
        let end = cal.startOfDay(for: dec31)
        func row(_ d: Date) -> Int { (cal.component(.weekday, from: d) + 5) % 7 }
        var cursor = cal.startOfDay(for: jan1)
        cursor = cal.date(byAdding: .day, value: -row(cursor), to: cursor) ?? cursor
        var out: [Week] = []
        var lastLabeled = 0
        while cursor <= end {
            var days: [Day?] = Array(repeating: nil, count: 7)
            var label: Int?
            for r in 0..<7 {
                guard let d = cal.date(byAdding: .day, value: r, to: cursor) else { continue }
                let c = cal.dateComponents([.year, .month, .day], from: d)
                guard c.year == year, d <= end, let m = c.month, let dd = c.day else { continue }
                days[r] = Day(key: ListenBrainzHistory.dayKey(year: year, month: m, day: dd), month: m, day: dd, isFuture: d > todayStart)
                if dd <= 7, m != lastLabeled {
                    label = m
                    lastLabeled = m
                }
            }
            out.append(Week(days: days, monthLabel: label))
            guard let next = cal.date(byAdding: .day, value: 7, to: cursor) else { break }
            cursor = next
        }
        return out
    }

    /// 色阶门槛:这一年非零值的四分位数;值少、挤在一起时去重往上推一档。没有数据时 [1, 2, 3]。
    public static func thresholds(year: Int, dailyCounts: [String: Int]) -> [Int] {
        let prefix = "\(year)-"
        let values = dailyCounts.filter { $0.key.hasPrefix(prefix) && $0.value > 0 }.map(\.value).sorted()
        guard !values.isEmpty else { return [1, 2, 3] }
        func q(_ p: Double) -> Int { values[min(values.count - 1, Int(Double(values.count) * p))] }
        var t = [q(0.25), q(0.5), q(0.75)]
        for i in 1..<3 where t[i] <= t[i - 1] { t[i] = t[i - 1] + 1 }
        return t
    }

    /// 0 = 没听,1…4 = 四档颜色。
    public static func level(_ count: Int, thresholds t: [Int]) -> Int {
        guard count > 0, t.count == 3 else { return 0 }
        if count <= t[0] { return 1 }
        if count <= t[1] { return 2 }
        if count <= t[2] { return 3 }
        return 4
    }

    public static func yearTotal(_ year: Int, dailyCounts: [String: Int]) -> Int {
        let prefix = "\(year)-"
        return dailyCounts.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +)
    }

    /// 有记录的年份加今年,倒序。
    public static func years(dailyCounts: [String: Int], today: Date, calendar: Calendar) -> [Int] {
        let ys = Set(dailyCounts.compactMap { $0.value > 0 ? Int($0.key.prefix(4)) : nil })
        return ys.union([calendar.component(.year, from: today)]).sorted(by: >)
    }
}
