import Foundation

/// 设置窗口节日彩蛋的判据:什么时候算圣诞季、飘雪什么时候播、连点 App 图标怎么算(14 章决策 291)。
///
/// 界面在 App 一侧(`Settings/ChristmasEasterEgg.swift`),这里只放能单测的纯判断。
public enum SeasonalEasterEgg {
    /// 圣诞季的第一天和最后一天(12 月里的日,含两端)。
    public static let christmasDays: ClosedRange<Int> = 20...26

    /// 圣诞季:本机时区下 12 月 20 日 0 点起、到 12 月 26 日 23:59:59 止。
    ///
    /// 日期按公历算、时区取 `calendar` 的:圣诞是公历日子,用户把系统日历换成佛历、伊斯兰历、农历时,直接拿那套日历的
    /// 「12 月」会落到别的日子上。
    public static func isChristmasSeason(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.month, .day], from: date)
        guard parts.month == 12, let day = parts.day else { return false }
        return christmasDays.contains(day)
    }

    /// 彩蛋此刻开不开:调试深链强制的开 / 关优先,nil 跟日期走。
    public static func christmasActive(override: Bool?, date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        override ?? isChristmasSeason(date: date, calendar: calendar)
    }

    /// 设置窗口的飘雪播不播:季节里、系统没开「减弱动态效果」、窗口看得见。减弱动态效果时整层不画,不留静止的雪点。
    public static func snowfallAnimating(active: Bool, reduceMotion: Bool, windowVisible: Bool) -> Bool {
        active && !reduceMotion && windowVisible
    }

    /// 连点图标凑够之后给什么反馈。
    public enum BurstStyle: Equatable, Sendable {
        /// 掉一阵雪花和彩带,同时飘一句祝福。
        case particles
        /// 只出祝福,不带动画。
        case greetingOnly
    }

    public static func burstStyle(reduceMotion: Bool) -> BurstStyle {
        reduceMotion ? .greetingOnly : .particles
    }

    /// 关于页连点 App 图标的计数:`window` 秒内点满 `requiredTaps` 下算一次,算完清零重新数。
    public struct TapStreak: Equatable, Sendable {
        public static let requiredTaps = 5
        public static let window: TimeInterval = 2

        private var taps: [TimeInterval] = []

        public init() {}

        /// 记一次点按(`time` 是单调时钟的秒数)。这一下凑够了返回 true。
        public mutating func register(at time: TimeInterval) -> Bool {
            taps.append(time)
            taps.removeAll { time - $0 > Self.window }
            guard taps.count >= Self.requiredTaps else { return false }
            taps.removeAll()
            return true
        }
    }
}
