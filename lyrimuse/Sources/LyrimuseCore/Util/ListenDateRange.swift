import Foundation

/// 一批收听最早、最晚各是哪天。头尾同一天时 `to` 是 nil,界面只写一个日期(12 章决策 225)。
public struct ListenDateRange: Equatable, Sendable {
    public let from: String
    public let to: String?

    public init(oldest: Int64, newest: Int64, locale: Locale, timeZone: TimeZone = .current) {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = timeZone
        let first = Date(timeIntervalSince1970: TimeInterval(oldest)).formatted(style)
        let last = Date(timeIntervalSince1970: TimeInterval(newest)).formatted(style)
        from = first
        to = last == first ? nil : last
    }
}
