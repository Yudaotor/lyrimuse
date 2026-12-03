import Foundation

/// 一串时刻按日历单位(天、月)归组:记住上一个时刻落在的那一段,连续落在同一段里的不再查日历,日历只按出现的段数查。
/// 段左闭右开,同 `Calendar.isDate(_:equalTo:toGranularity:)`。按时间排好的列表每段只查一次;乱序也对,只是查得多。
/// SwiftUI body / getter 里给整张列表逐行分组时用它,别逐行调 `isDateInToday` / `dateComponents`(见 07 章决策 225)。
public struct CalendarSpanCursor {
    public let calendar: Calendar
    public let component: Calendar.Component
    private var current: DateInterval?
    /// 真查过几次日历(单测读)。
    public private(set) var lookups = 0

    public init(calendar: Calendar = .current, component: Calendar.Component) {
        self.calendar = calendar
        self.component = component
    }

    /// `date` 所在那一段;日历给不出时为 nil。
    public mutating func span(containing date: Date) -> DateInterval? {
        if let current, current.start <= date, date < current.end { return current }
        lookups += 1
        current = calendar.dateInterval(of: component, for: date)
        return current
    }
}

/// 列表日期分隔行的「今天 / 昨天 / 别的某天」。判法同逐条 `isDateInToday` / `isDateInYesterday`。
public enum RelativeDay: Hashable, Sendable {
    case today
    case yesterday
    /// 那一天零点。
    case day(Date)

    public static func classify(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> [RelativeDay] {
        var cursor = CalendarSpanCursor(calendar: calendar, component: .day)
        return classify(dates, now: now, cursor: &cursor)
    }

    /// 同上,用调用方给的游标(单测读 `lookups`)。今天、昨天各查一次,其余按出现的天数查。
    public static func classify(_ dates: [Date], now: Date, cursor: inout CalendarSpanCursor) -> [RelativeDay] {
        guard !dates.isEmpty else { return [] }
        let calendar = cursor.calendar
        let today = cursor.span(containing: now)
        let yesterday = today.flatMap { cursor.span(containing: $0.start.addingTimeInterval(-1)) }
        return dates.map { date in
            guard let today, let yesterday, let span = cursor.span(containing: date) else {
                if calendar.isDate(date, inSameDayAs: now) { return .today }
                if let before = calendar.date(byAdding: .day, value: -1, to: now),
                   calendar.isDate(date, inSameDayAs: before) { return .yesterday }
                return .day(calendar.startOfDay(for: date))
            }
            if span == today { return .today }
            if span == yesterday { return .yesterday }
            return .day(span.start)
        }
    }
}

/// 列表里同一天连着的一段:组头的身份、那一天、这段在列表里的下标、组头文案带不带年。
public struct RelativeDayGroup: Equatable, Sendable {
    /// 组头的身份(SwiftUI `ForEach` 的 id):按那一天算,不按文案(不带年的「12/3」每年都有一天);同一天在列表里断成几段时
    /// 第二段起带序号,id 不重复。
    public let id: String
    public let day: RelativeDay
    public let range: Range<Int>
    /// 那一天不在今年:组头文案带上年份。
    public let showsYear: Bool

    public init(id: String, day: RelativeDay, range: Range<Int>, showsYear: Bool) {
        self.id = id
        self.day = day
        self.range = range
        self.showsYear = showsYear
    }
}

extension RelativeDay {
    /// 一串时刻按天分组:相邻、落在同一天的并成一组,按那一天比,不按组头文案比。见 07 章决策 226。
    public static func groups(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> [RelativeDayGroup] {
        let days = classify(dates, now: now, calendar: calendar)
        let thisYear = calendar.component(.year, from: now)
        var out: [RelativeDayGroup] = []
        var runs: [RelativeDay: Int] = [:]
        var start = 0
        for i in days.indices where i + 1 == days.count || days[i + 1] != days[i] {
            let day = days[i]
            let key: String
            var showsYear = false
            switch day {
            case .today: key = "today"
            case .yesterday: key = "yesterday"
            case .day(let midnight):
                key = "day:\(Int64(midnight.timeIntervalSince1970.rounded(.down)))"
                showsYear = calendar.component(.year, from: midnight) != thisYear
            }
            let run = runs[day, default: 0]
            runs[day] = run + 1
            out.append(RelativeDayGroup(id: run == 0 ? key : "\(key)#\(run)", day: day, range: start..<(i + 1),
                                        showsYear: showsYear))
            start = i + 1
        }
        return out
    }
}
