import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Plexamp 4.50 起(Tauri)新起一首时,系统会话那份开播锚点带的是上一次刷新的旧进度(或者直接报 0),整首慢 0.07~0.43 秒,
/// 每次都不一样,补固定值修不了。它本机接口的时间线每刷新一次,那一瞬的进度都比出声早 `refreshLeadSecs`:换歌后快速读
/// 一小段,按刷新的那一刻反推这首第 0 秒是哪一刻,交给 `PlexampSessionAnchor` 改那份锚点的进度。见 02 章决策 458。
/// 没有地方在看歌词时只记下这一首,有人看了、它还在放再量。见 02 章决策 460。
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

    /// 读一段时间线。`read` 读一笔,`isCurrent` 为假(又换了一首、没人看了)就停;暂停了、推不出为 nil。`late` = 不是刚起的这一首,
    /// 早就在放了:头一笔就不在放是停着,不等缓冲。推的是现在这一段的第 0 秒,从哪里开始读都一样。selftest 注入。
    public static func measure(late: Bool = false, read: () -> PlexampPlayerAPI.Timeline?, now: () -> Double, sleep: (Double) -> Void,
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
            } else if late || !samples.isEmpty {
                return nil
            }
            sleep(sampleIntervalSecs)
        }
        return nil
    }

    private struct State {
        /// 有没有地方在看歌词。
        var watched = false
        /// 还没量完的这一首:量到了交给它。
        var pending: (@Sendable (Double) -> Bool)?
        /// 不是换歌那一刻接着量的。
        var late = false
        /// 正在量的是第几次,没在量为 nil。
        var running: Int?
        var runs = 0
    }

    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.plexamp-start", qos: .userInitiated)
    private static let state = OSAllocatedUnfairLock<State>(uncheckedState: State())
    /// 校准好一首之后叫一声,位置那一侧马上补查一次(播放中它不再发锚点,等轮询要晚一两秒)。
    nonisolated(unsafe) public static var onCalibrated: (@Sendable () -> Void)?

    /// 真去问 Plexamp 的那一段;selftest 换成录到的结果。
    nonisolated(unsafe) public static var measurement: (_ late: Bool, _ isCurrent: () -> Bool) -> Double? = { late, isCurrent in
        measure(late: late, read: { PlexampPlayerAPI.shared.timeline() }, now: { Date().timeIntervalSince1970 },
                sleep: { Thread.sleep(forTimeInterval: $0) }, isCurrent: isCurrent)
    }

    /// 有没有地方在看歌词;由 App 侧的 `LyricsAudience` 告知。没人看了正在量的停下、留着这一首;有人看了接着量。
    public static func setWatched(_ watched: Bool) {
        let turnedOn = state.withLockUnchecked { s in
            let turnedOn = watched && !s.watched
            s.watched = watched
            if !watched {
                s.running = nil
                s.late = true
            }
            return turnedOn
        }
        if turnedOn { run() }
    }

    /// 新起了一首:有人看就后台量一次,量到了交给 `apply`;没人看先记下。上一首还没量完的作废。
    static func begin(apply: @escaping @Sendable (Double) -> Bool) {
        state.withLockUnchecked { s in
            s.pending = apply
            s.late = !s.watched
            s.running = nil
        }
        run()
    }

    /// 记下还没量的那一首中间暂停、跳转过:之后的锚点本来就准,不用再量。正在量的不管,它自己认得出来。
    static func dropDeferred() {
        state.withLockUnchecked { s in
            if s.running == nil { s.pending = nil }
        }
    }

    private static func run() {
        let job = state.withLockUnchecked { s -> (id: Int, late: Bool, apply: @Sendable (Double) -> Bool)? in
            guard s.watched, s.running == nil, let apply = s.pending else { return nil }
            s.runs += 1
            s.running = s.runs
            return (s.runs, s.late, apply)
        }
        guard let job else { return }
        queue.async {
            let zero = measurement(job.late) { state.withLockUnchecked { $0.running == job.id } }
            let finished = state.withLockUnchecked { s -> Bool in
                guard s.running == job.id else { return false }
                s.running = nil
                s.pending = nil
                return true
            }
            guard finished, let zero, job.apply(zero) else { return }
            onCalibrated?()
        }
    }
}
