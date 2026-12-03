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
