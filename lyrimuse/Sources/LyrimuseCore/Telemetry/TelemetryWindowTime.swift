import Foundation

/// 歌词窗口、设置窗口当天对用户可见多久,随性能分档一起报(`performance` 的 `lyrics_window_time` / `settings_window_time`),
/// 看高 CPU 是不是跟这两扇窗开得久有关。只发分档,原始秒数只在本机(`TelemetryPerformanceTally.windowSeconds`)。
///
/// 「可见」跟两扇窗自己停不停画用同一个信号:最小化、几乎整扇被别的窗口盖住、在别的桌面、锁屏、熄屏时都不算。时长用
/// `mach_absolute_time`,睡眠时不走,跟 CPU 分档的分母(醒着的时长)同一个钟。见 14 章决策 356。
public enum TelemetryWindowTime {
    public enum Kind: String, CaseIterable, Sendable {
        /// 歌词窗口,完整尺寸和迷你都算。
        case lyrics
        case settings
    }

    /// 当天时长的分档。Worker(telemetry-worker/src/index.js 的 PERF_WINDOW)认同一份,两处一起改;边界只加不改。
    public static let buckets = ["none", "<10m", "10m-1h", "1-3h", "3-6h", "6h+"]
    /// `none` 之后各档的上沿(秒)。
    public static let edges: [Double] = [600, 3_600, 10_800, 21_600]

    public static func bucket(seconds: Double) -> String {
        guard seconds > 0 else { return buckets[0] }
        return buckets[1 + (edges.firstIndex { seconds < $0 } ?? edges.count)]
    }

    /// 计时:窗口露出来、看不见两个边沿各记一次,中间不用定时器。`drain` 把到此刻为止的时长按天交出去,还开着的接着计。
    /// 只在内存里;App 重启后窗口再露出来从头计。
    public struct Clock: Sendable {
        /// 正看得见的窗口从哪个刻度起还没结算。
        private var since: [Kind: UInt64] = [:]
        private var pending: [String: [Kind: Double]] = [:]

        public init() {}

        public mutating func set(_ kind: Kind, visible: Bool, ticks: UInt64, date: Date) {
            guard visible != (since[kind] != nil) else { return }
            if visible {
                since[kind] = ticks
            } else {
                settle(kind, ticks: ticks, date: date)
                since[kind] = nil
            }
        }

        /// 结算到此刻:日期 → 各窗口的秒数,交出去的不再留。
        public mutating func drain(ticks: UInt64, date: Date) -> [String: [Kind: Double]] {
            for kind in since.keys { settle(kind, ticks: ticks, date: date) }
            defer { pending = [:] }
            return pending
        }

        /// 丢掉还没交出去的,看得见的窗口从此刻起重新计(遥测关掉、刚打开时)。
        public mutating func restart(ticks: UInt64) {
            pending = [:]
            since = since.mapValues { _ in ticks }
        }

        /// 这一段跨过零点时按零点切开:零点前的算前一天。
        private mutating func settle(_ kind: Kind, ticks: UInt64, date: Date) {
            guard let start = since[kind], ticks > start else { return }
            since[kind] = ticks
            let elapsed = TelemetryPerformance.seconds(ticks: ticks - start)
            let midnight = Calendar.current.startOfDay(for: date)
            let today = min(elapsed, max(date.timeIntervalSince(midnight), 0))
            add(today, kind, day: Telemetry.day(date))
            add(elapsed - today, kind, day: Telemetry.day(midnight.addingTimeInterval(-1)))
        }

        private mutating func add(_ seconds: Double, _ kind: Kind, day: String) {
            guard seconds > 0 else { return }
            pending[day, default: [:]][kind, default: 0] += seconds
        }
    }
}
