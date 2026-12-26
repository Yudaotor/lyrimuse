import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Spotube 报给系统会话的锚点分三种,按这一帧自己的样子分:
/// - 没在走的时候发的(在放、没报速率):加载完、恢复播放时它先只报「在放」,位置和时刻还是加载 / 暂停那一刻的,几十毫秒到
///   半秒后才补真锚点。照旧时刻外推会把等的那一段算成已播,所以从头一次见到它在放那一刻起算。
/// - 换歌时新歌名带着上一首的进度:上一份锚点推到此刻的位置原样挂在新歌名上,约半秒后才换成新歌的。这份不是位置,去掉,当还在加载。
/// - 在走的:进度取自它每 0.25 秒问一次播放内核的读数,比出声晚多少看内核(`lag`);恢复播放那份(进度就是停住的位置)跟出声对得上,不挪。
/// 暂停时停住的位置多半在停下零点几秒后才报,是准的;跟「没在放」同一刻到的那种可能是上一次问到的旧读数,少到半秒,恢复后整首跟着慢。
/// 比按在走的锚点推到停下那一刻少出 `stalePauseSecs` 以上时用推的(`State.held`)。停下的时刻只认系统会话通知到达的那一刻
/// (`pausedAt`),别拿读到这一帧的时刻顶替:那要晚零点几秒,晚到的准位置会被当成同一刻到的。
/// 见 02 章决策 418。
public enum SpotubeSessionAnchor {
    public struct Anchor: Equatable, Sendable {
        public var identity: String
        public var elapsed: Double
        /// 1970 年起的秒数。
        public var at: Double
        public init(identity: String, elapsed: Double, at: Double) {
            self.identity = identity
            self.elapsed = elapsed
            self.at = at
        }
    }

    /// 跨帧要记住的:最近一份锚点(不算换歌带过来的那种);没报速率的那份锚点,和头一次见到它在放的时刻(1970 年起的秒数)。
    public struct State: Equatable, Sendable {
        public var anchor: Anchor?
        public var waiting: Anchor?
        public var playingSince: Double = 0
        /// 最近一份在走的锚点(挪过之后的),和那一首的时长(秒)。
        public var running: Anchor?
        public var runningDuration: Double?
        /// 停住的位置:它报的(`elapsed`)和该用的(`position`)。
        public var held: Held?
        public init(anchor: Anchor? = nil) { self.anchor = anchor }
    }

    public struct Held: Equatable, Sendable {
        public var identity: String
        public var elapsed: Double
        public var position: Double
    }

    /// 停住位置的时刻减「没在放」到达的时刻落在这个范围里,算同一刻到的(实测早 0~0.08 秒;晚到的那种至少晚 0.04 秒)。
    public static let sameMomentSecs: ClosedRange<Double> = -0.1...0.01
    /// 同一刻到的停住位置比推的少出这么多(秒)才算旧读数;超过上限的是跳转。
    public static let stalePauseSecs: ClosedRange<Double> = 0.2...0.8
    /// 推到停下那一刻的位置比停声处多的那一截(从收到「没在放」算起)。
    public static let stopOvershootSecs: Double = 0.1

    /// VLC 内核:在走的锚点比出声晚多少秒;进度为 0 的那份是开播那一刻发的,不晚。
    public static let lagSecs: Double = 0.11
    /// 自带内核:进度不为 0 的读数是准的;为 0 的那份是开播之后下一次问到之前发的,上一首放完自己接下去、单曲循环绕回开头时晚得多些。
    public static let zeroLagSecs: Double = 0.07
    public static let chainedZeroLagSecs: Double = 0.2
    /// 这一份锚点的时刻减上一首(单曲循环是上一遍)该放完的时刻落在这个范围里,算自己接下去的。
    public static let chainedSecs: ClosedRange<Double> = -0.5...1
    /// 带过来的旧进度:跟上一份锚点的进度、或它推到此刻的位置差不到这么多,而且超过 `carriedMinElapsedSecs`
    /// (新歌自己的第一份锚点实测都在 0.6 秒以内)。
    public static let carriedToleranceSecs: Double = 0.3
    public static let carriedMinElapsedSecs: Double = 1

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    /// 这一帧交出去的位置、时刻(秒),和要记下的状态。`pausedAt`:最近一次「没在放」通知到达的时刻,没有就不推停住的位置。
    /// 纯函数,selftest 覆盖。
    public static func fill(identity: String, playing: Bool?, elapsed: Double?, at: Double?, rate: Double?, duration: Double?,
                            engine: SpotubePlayerInfo.AudioEngine, now: Double,
                            pausedAt: Double?, state: State) -> (elapsed: Double?, at: Double?, state: State) {
        guard let elapsed, let at else { return (elapsed, at, state) }
        if let last = state.anchor, last.identity != identity, elapsed > carriedMinElapsedSecs,
           abs(elapsed - last.elapsed) <= carriedToleranceSecs
            || abs(elapsed - (last.elapsed + (at - last.at))) <= carriedToleranceSecs {
            return (nil, at, state)
        }
        var next = state
        next.anchor = Anchor(identity: identity, elapsed: elapsed, at: at)
        if let held = state.held, held.identity != identity || held.elapsed != elapsed { next.held = nil }
        if playing != true {
            // 停着时锚点没变、再放起来还是同一份的,重新从那一刻起算,不把停的时间算成已播。
            next.waiting = nil
            // 这一份还是在走时的那份,停住的位置没到。
            guard state.anchor != next.anchor || state.running == nil, next.held == nil else {
                return (next.held?.position ?? elapsed, at, next)
            }
            next.held = Held(identity: identity, elapsed: elapsed, position: heldPosition(identity: identity, elapsed: elapsed, at: at,
                                                                                             pausedAt: pausedAt, running: next.running))
            return (next.held?.position ?? elapsed, at, next)
        }
        guard let rate, rate > 0 else {
            if state.waiting != next.anchor {
                next.waiting = next.anchor
                next.playingSince = max(at, now)
            }
            return (next.held?.position ?? elapsed, next.playingSince, next)
        }
        let position = next.held?.position ?? elapsed
        // 同一份锚点反复读到时按头一次算的交,上一首的那份这时已经换掉了。
        if state.anchor == next.anchor, let running = state.running, running.identity == identity, running.elapsed == position {
            return (position, running.at, next)
        }
        let start = next.held == nil ? at - lag(identity: identity, elapsed: elapsed, at: at, engine: engine, state: state) : at
        next.running = Anchor(identity: identity, elapsed: position, at: start)
        next.runningDuration = duration
        return (position, start, next)
    }

    /// 在走的这份锚点比出声晚多少秒。`state` 是换成这一份之前的。
    private static func lag(identity: String, elapsed: Double, at: Double, engine: SpotubePlayerInfo.AudioEngine, state: State) -> Double {
        switch engine {
        case .vlc: return elapsed > 0 ? lagSecs : 0
        case .builtIn:
            guard elapsed == 0 else { return 0 }
            guard let last = state.running, let duration = state.runningDuration, duration > 0,
                  chainedSecs.contains(at - (last.at + duration - last.elapsed)) else { return zeroLagSecs }
            return chainedZeroLagSecs
        }
    }

    /// 停住的位置该用多少:见类型说明里暂停那一段。
    private static func heldPosition(identity: String, elapsed: Double, at: Double, pausedAt: Double?, running: Anchor?) -> Double {
        guard let running, running.identity == identity, let pausedAt,
              sameMomentSecs.contains(at - pausedAt) else { return elapsed }
        let expected = running.elapsed + (pausedAt - running.at) - stopOvershootSecs
        return stalePauseSecs.contains(expected - elapsed) ? expected : elapsed
    }

    /// 解码系统会话时调(`bundleID` 是换成本体之前的):不是 Spotube 6 的原样交回,5.x 的锚点本来就准。
    public static func filled(bundleID: String?, identity: String, playing: Bool?, elapsed: Double?, timestamp: String?,
                              rate: Double?, duration: Double?, engine: @autoclosure () -> SpotubePlayerInfo.AudioEngine, now: Date = Date(),
                              pausedAt: Date? = nil) -> (elapsed: Double?, timestamp: String?) {
        guard SpotubePlayerInfo.needsCorrection(bundleID: bundleID, client: bundleID) else { return (elapsed, timestamp) }
        let at = timestamp.flatMap(MyGoSessionAnchor.seconds)
        lock.lock()
        defer { lock.unlock() }
        let out = fill(identity: identity, playing: playing, elapsed: elapsed, at: at, rate: rate, duration: duration, engine: engine(),
                       now: now.timeIntervalSince1970, pausedAt: pausedAt?.timeIntervalSince1970, state: state)
        state = out.state
        guard out.at != at else { return (out.elapsed, timestamp) }
        return (out.elapsed, out.at.flatMap { MediaControlMicros.timestampString($0 * 1_000_000) } ?? timestamp)
    }

    /// 焦点被别的 App 占着时按 bundle id 单问到的那份:锚点(1970 年起的秒数)过主路同一套,返回推到 `now` 的位置。
    /// 换歌带过来的旧进度交 0;没在放、缺锚点为 nil(照单问那份原样用)。
    public static func probedPosition(identity: String, playing: Bool?, elapsed: Double?, anchorAt: Double?, rate: Double?,
                               duration: Double?, engine: @autoclosure () -> SpotubePlayerInfo.AudioEngine, now: Date) -> Double? {
        guard playing == true, elapsed != nil, let anchorAt else { return nil }
        let out = filled(bundleID: PlaybackPlayer.spotube.bundleIdentifier, identity: identity, playing: playing,
                         elapsed: elapsed, timestamp: MediaControlMicros.timestampString(anchorAt * 1_000_000), rate: rate, duration: duration,
                         engine: engine(), now: now)
        guard out.elapsed != nil else { return 0 }
        guard let position = MyGoSessionAnchor.position(elapsed: out.elapsed, timestamp: out.timestamp,
                                                        rate: (rate ?? 0) > 0 ? rate : 1, playing: true, now: now) else { return nil }
        guard let duration, duration > 0 else { return position }
        return min(position, duration)
    }
}
