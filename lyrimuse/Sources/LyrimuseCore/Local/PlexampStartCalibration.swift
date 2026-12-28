import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Plexamp 4.50 起(Tauri)新起一首时,系统会话那份开播锚点带的是上一次刷新的旧进度(或者直接报 0),整首慢 0.07~0.43 秒,
/// 每次都不一样,补固定值修不了。它本机接口的时间线每刷新一次,那一瞬的进度都比出声早 `refreshLeadSecs`:换歌后快速读
/// 一小段,按刷新的那一刻反推这首第 0 秒是哪一刻,交给 `PlexampSessionAnchor` 改那份锚点的进度。见 02 章决策 458。
public enum PlexampStartCalibration {
    /// 时间线刷新那一瞬的进度比出声早这么多(它的播放缓冲;5.0.2、4.13.2 咔哒文件对出声,上限都在 0.50~0.55)。
    public static let refreshLeadSecs: Double = 0.52
    /// 进度小于这个的刷新不用:刚开播时报的 0、0.02 还没领先出声那么多。
    public static let minRefreshPositionSecs: Double = 0.3
    /// 前后两次读数隔得比这久,认不准刷新在哪一刻。
    public static let maxSampleGapSecs: Double = 0.15
    /// 几次刷新推出的第 0 秒差得比这多,中间拖动过,作废。界面线程忙时刷新会晚到 0.25 秒以内。
    public static let maxSpreadSecs: Double = 0.6
    /// 至少要这么多次刷新。
    public static let minRefreshes = 2
    /// 在放之后至少读这么久,推得出就停;推不出(手动下一首之后它每秒才刷新一次)接着读到 `maxSampleSecs`。还没在放时最多等
    /// `maxWaitSecs`(在缓冲)。
    public static let sampleSecs: Double = 1.8
    public static let maxSampleSecs: Double = 3.2
    public static let maxWaitSecs: Double = 8
    static let sampleIntervalSecs: Double = 0.03

    /// 时间线读到的一笔。
    public struct Sample: Equatable, Sendable {
        /// 读到的时刻(Unix 秒)。
        public var at: Double
        public var position: Double

        public init(at: Double, position: Double) {
            self.at = at
            self.position = position
        }
    }

    /// 这首第 0 秒出声是哪一刻(Unix 秒)。刷新只会晚到、不会早到,取推出来最早的那个。刷新不够、中间拖动过为 nil。
    /// 纯函数,selftest 覆盖。
    public static func trackZero(_ samples: [Sample]) -> Double? {
        var zeros: [Double] = []
        for (previous, sample) in zip(samples, samples.dropFirst()) {
            guard sample.position != previous.position, sample.position >= minRefreshPositionSecs,
                  sample.at - previous.at <= maxSampleGapSecs else { continue }
            zeros.append((previous.at + sample.at) / 2 - sample.position + refreshLeadSecs)
        }
        guard zeros.count >= minRefreshes, let first = zeros.min(), let last = zeros.max(), last - first <= maxSpreadSecs else { return nil }
        return first
    }

    /// 从换歌那一刻起读一段时间线。`read` 读一笔,`isCurrent` 为假(又换了一首)就停;暂停了、推不出为 nil。selftest 注入。
    public static func measure(read: () -> PlexampPlayerAPI.Timeline?, now: () -> Double, sleep: (Double) -> Void,
                        isCurrent: () -> Bool) -> Double? {
        let started = now()
        var samples: [Sample] = []
        var ratingKey: String?
        var playingSince: Double?
        while isCurrent(), now() - started < maxWaitSecs {
            let before = now()
            guard let timeline = read() else { return nil }
            let at = (before + now()) / 2
            if timeline.state == "playing", let position = timeline.position {
                if timeline.ratingKey != ratingKey {
                    // 时间线可能还停在上一首,换过来之后重新攒。
                    ratingKey = timeline.ratingKey
                    samples = []
                    playingSince = at
                }
                samples.append(.init(at: at, position: position))
                let sampled = at - (playingSince ?? at)
                if sampled >= sampleSecs, let zero = trackZero(samples) { return zero }
                if sampled >= maxSampleSecs { return nil }
            } else if !samples.isEmpty {
                return nil
            }
            sleep(sampleIntervalSecs)
        }
        return nil
    }

    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.plexamp-start", qos: .userInitiated)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var generation = 0
    /// 校准好一首之后叫一声,位置那一侧马上补查一次(播放中它不再发锚点,等轮询要晚一两秒)。
    nonisolated(unsafe) public static var onCalibrated: (@Sendable () -> Void)?

    /// 真去问 Plexamp 的那一段;selftest 换成录到的结果。
    nonisolated(unsafe) public static var measurement: (_ isCurrent: () -> Bool) -> Double? = { isCurrent in
        measure(read: { PlexampPlayerAPI.shared.timeline() }, now: { Date().timeIntervalSince1970 },
                sleep: { Thread.sleep(forTimeInterval: $0) }, isCurrent: isCurrent)
    }

    /// 新起了一首:后台量一次,量到了交给 `apply`。上一首还没量完的作废。
    static func begin(apply: @escaping @Sendable (Double) -> Bool) {
        lock.lock()
        generation += 1
        let mine = generation
        lock.unlock()
        queue.async {
            let zero = measurement {
                lock.lock()
                defer { lock.unlock() }
                return generation == mine
            }
            guard let zero, apply(zero) else { return }
            onCalibrated?()
        }
    }
}
