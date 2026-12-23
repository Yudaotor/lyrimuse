import Foundation

/// Last.fm 上没有日期的老收听(当年按播放次数补进去的):接口把它们的时刻报成 1970 年前后。只算次数,不当某一天的收听。
/// 见 12 章决策 214。
public enum LastfmUndatedListens {
    /// UTC 2002 年 10 月 1 日零点,早于它的都算没有日期。同引擎 `lbMinListenedAt`(ListenBrainz 收的下限)。
    public static let earliest: TimeInterval = 1_033_430_400

    /// 没有日期的交回 nil。
    public static func dated(_ date: Date?) -> Date? {
        date.flatMap { $0.timeIntervalSince1970 < earliest ? nil : $0 }
    }

    /// 按天("yyyy-MM-dd")存的数据去掉没有日期的那几天。
    public static func droppingUndated<T>(_ days: [String: T]) -> [String: T] {
        days.filter { $0.key >= "2002-" }
    }
}
