import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ytm-rs 报给系统会话的锚点按它界面的帧发:换歌、单曲循环回到开头时,先在一帧里整份换掉会话(新歌名、在放、
/// 没有位置),下一两帧才补位置 0 的锚点,播放中帧间隔约 0.25 秒,所以这份锚点比真起点晚约半秒,之后只在偏差过
/// 1 秒时才重发,不改的话整首晚这么多。那一帧换会话的时刻是准的,这份锚点的起点挪回那一刻;无缝接上下一首、单曲循环
/// 回到开头常常没有那一帧(新歌名和 0 秒锚点同一帧到),上一份锚点推到此刻已经到了曲尾附近的,起点往前挪 `wrapLeadSecs`。
/// 它还会把上一份锚点按系统外推出的位置,原样当成新歌名的第一份锚点发出来(MV 换成歌曲版、加载完才开播时),
/// 这份不是位置,去掉,当还在加载。开播之后约半秒原样重发的位置 0 锚点沿用挪过的那份。取流慢时没出声就先报一份在放、位置 0,
/// 真开播再报:中间又整份换过会话的,起点挪回后一次换会话那一刻;没换过、隔了 `republishWindowSecs` 以上的,用后一份。
/// 见 02 章决策 353、421。
public enum YtmRsSessionAnchor {
    public struct Anchor: Equatable, Sendable {
        public var identity: String
        public var elapsed: Double
        /// media-control 报的时刻(1970 年起的秒数);同一份锚点重复解码时按它认。
        public var rawAt: Double
        /// 挪过之后的时刻。
        public var at: Double
        /// 这份锚点那一帧报的时长(秒),没报为 nil。
        public var duration: Double?
        public init(identity: String, elapsed: Double, rawAt: Double, at: Double, duration: Double? = nil) {
            self.identity = identity
            self.elapsed = elapsed
            self.rawAt = rawAt
            self.at = at
            self.duration = duration
        }
    }

    /// 跨帧要记住的:最近一帧「在放、没有位置」的时刻,和最近一份在走的锚点。
    public struct State: Equatable, Sendable {
        public var resetAt: Double?
        public var anchor: Anchor?
        public init(resetAt: Double? = nil, anchor: Anchor? = nil) {
            self.resetAt = resetAt
            self.anchor = anchor
        }
    }

    /// 补位置的那份锚点比换会话那一帧晚到这个区间里,才当成同一次开播。实测 0.48~0.53 秒。
    public static let lateStartGapRange: ClosedRange<Double> = 0.15...1.2
    /// 开播锚点的位置不超过这么多(帧间隔里它的播放钟可能已经走了一点)。
    public static let startMaxElapsedSecs: Double = 0.3
    /// 原样重发的位置 0 锚点离上一份的原始时刻这么久之内算它(实测 0.53~0.97 秒);更久还报 0 秒的是还没出声,实测最短 1.23 秒。
    public static let republishWindowSecs: Double = 1.1
    /// 带过来的旧钟:新歌名的锚点跟上一份锚点外推到此刻的位置差不到这么多,而且位置超过 `carriedMinElapsedSecs`。
    public static let carriedToleranceSecs: Double = 0.3
    public static let carriedMinElapsedSecs: Double = 1
    /// 没有换会话那一帧时,无缝接上下一首、循环回到开头的 0 秒锚点比真起点晚多少(实测 0.49~0.55 秒)。
    public static let wrapLeadSecs: Double = 0.5
    /// 上一份锚点推到此刻离它的时长不到这么多,才算放到了曲尾。
    public static let wrapNearEndSecs: Double = 1.5

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    /// 这一帧交出去的位置、时刻(秒),和要记下的状态。`moving` 是这一帧在走(在放,速率不是 0)。纯函数,selftest 覆盖。
    public static func fill(identity: String, moving: Bool, elapsed: Double?, at: Double?, duration: Double? = nil,
                            state: State) -> (elapsed: Double?, at: Double?, state: State) {
        guard moving, let at else { return (elapsed, at, State()) }
        guard let elapsed else {
            // 换会话那一帧:重复解码同一帧时留着最早见到的那一刻。
            var next = state
            if next.resetAt == nil || (next.anchor.map { $0.rawAt >= next.resetAt! } ?? false) { next.resetAt = at }
            return (nil, at, next)
        }
        if let last = state.anchor {
            if MediaControlMicros.sameSeconds(last.rawAt, at), MediaControlMicros.sameSeconds(last.elapsed, elapsed) {
                return (last.elapsed, last.at, state)
            }
            let resetSince = state.resetAt.map { $0 > last.rawAt } ?? false
            if last.identity == identity, !resetSince, elapsed <= startMaxElapsedSecs, last.elapsed <= startMaxElapsedSecs,
               at > last.rawAt, at - last.rawAt <= republishWindowSecs {
                return (last.elapsed, last.at, state)
            }
            if last.identity != identity, elapsed > carriedMinElapsedSecs,
               abs(elapsed - (last.elapsed + (at - last.rawAt))) <= carriedToleranceSecs {
                return (nil, at, State(resetAt: state.resetAt, anchor: last))
            }
        }
        var shifted = at
        if elapsed <= startMaxElapsedSecs {
            if let reset = state.resetAt, lateStartGapRange.contains(at - reset) {
                shifted = reset
            } else if let last = state.anchor, let length = last.duration, length > 0, at > last.rawAt,
                      last.elapsed + (at - last.rawAt) >= length - wrapNearEndSecs {
                shifted = at - wrapLeadSecs
            }
        }
        return (elapsed, shifted, State(anchor: Anchor(identity: identity, elapsed: elapsed, rawAt: at, at: shifted, duration: duration)))
    }

    /// 这一首(`identity`)最近一份在走的锚点:位置和挪过之后的时刻(1970 年起的秒数);不是这一首、没在走为 nil。
    /// `YtmRsRemote` 按它倒推系统那份的开播时刻、认锚点是什么时候发的(倍速时的防超前护栏只认量速度期间发的,02 章决策 355)。
    public static func latestAnchor(identity: String) -> (elapsed: Double, at: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard let anchor = state.anchor, anchor.identity == identity else { return nil }
        return (anchor.elapsed, anchor.at)
    }

    /// 焦点被别的 App 占着时按 bundle id 单问到的那份:锚点(1970 年起的秒数)过主路同一套挪法,返回推到 `now` 的位置;
    /// 没在走、缺锚点为 nil(照单问那份原样用)。
    static func probedPosition(identity: String, playing: Bool?, elapsed: Double?, anchorAt: Double?, rate: Double?,
                               duration: Double?, now: Date) -> Double? {
        let raw = anchorAt.flatMap { MediaControlMicros.timestampString($0 * 1_000_000) }
        let out = filled(bundleID: PlaybackPlayer.ytmRs.bundleIdentifier, identity: identity, playing: playing,
                         elapsed: elapsed, timestamp: raw, rate: rate, duration: duration)
        guard let position = MyGoSessionAnchor.position(elapsed: out.elapsed, timestamp: out.timestamp, rate: rate,
                                                        playing: playing, now: now) else { return nil }
        guard let duration, duration > 0 else { return position }
        return min(position, duration)
    }

    /// 解码系统会话时调:不是 ytm-rs 的原样交回。
    public static func filled(bundleID: String?, identity: String, playing: Bool?, elapsed: Double?, timestamp: String?,
                              rate: Double?, duration: Double? = nil)
        -> (elapsed: Double?, timestamp: String?) {
        guard bundleID == PlaybackPlayer.ytmRs.bundleIdentifier else { return (elapsed, timestamp) }
        let moving = (rate ?? (playing == true ? 1 : 0)) > 0 && playing != false
        lock.lock()
        defer { lock.unlock() }
        let out = fill(identity: identity, moving: moving, elapsed: elapsed, at: timestamp.flatMap(MyGoSessionAnchor.seconds),
                       duration: duration, state: state)
        state = out.state
        guard out.at != timestamp.flatMap(MyGoSessionAnchor.seconds) else { return (out.elapsed, timestamp) }
        return (out.elapsed, out.at.flatMap { MediaControlMicros.timestampString($0 * 1_000_000) } ?? timestamp)
    }
}
