import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "ytm-rs-anchor")

/// ytm-rs 报给系统会话的锚点按它界面的帧发:换歌、单曲循环回到开头时,先在一帧里整份换掉会话(新歌名、在放、
/// 没有位置),下一两帧才补位置 0 的锚点,播放中帧间隔约 0.25 秒,所以这份锚点比真起点晚约半秒,之后只在偏差过
/// 1 秒时才重发,不改的话整首晚这么多。那一帧换会话的时刻是准的,这份锚点的起点挪回那一刻;无缝接上下一首、单曲循环
/// 回到开头常常没有那一帧(新歌名和 0 秒锚点同一帧到),上一份锚点推到此刻已经到了曲尾附近的,起点往前挪 `wrapLeadSecs`。
/// 它还会把上一份锚点按系统外推出的位置,原样当成新歌名的第一份锚点发出来(MV 换成歌曲版、加载完才开播时),
/// 这份不是位置,去掉,当还在加载。取流慢时没出声就先报一份在放、位置 0,真开播再报:中间又整份换过会话的,起点挪回后一次
/// 换会话那一刻。没带时长的歌出声时补上时长,也是整份换过会话,中间那一帧常常看不到,按时长从没有变成有认(`isRelisted`),起点往前
/// 挪 `wrapLeadSecs`。封面异步载入完,它把当时那份信息原样再提交一遍,系统盖上新时刻,位置还是旧的;这份重发沿用挪过的那份,
/// 认法见 `isArtworkRepublish`。暂停再继续时它分两次提交,系统先盖一次恢复那一刻,约 0.55 秒后又给同一个位置盖一次新时刻;后一份换回前一份,
/// 认法见 `isResumeEcho`。见 02 章决策 353、421。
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
        /// 这一份带没带封面;没问到为 nil。
        public var artwork: Bool?
        /// 同一首之后又整份换过会话(或者补上了时长)才来的开播锚点:已经出声(单曲循环、重放同样),之后没再换会话的位置 0 是重发。
        public var settled: Bool
        /// 最近认下的那份重发报的时刻;每一拍都会再读到它。
        public var repeatedAt: Double?
        public init(identity: String, elapsed: Double, rawAt: Double, at: Double, duration: Double? = nil,
                    artwork: Bool? = nil, settled: Bool = false, repeatedAt: Double? = nil) {
            self.identity = identity
            self.elapsed = elapsed
            self.rawAt = rawAt
            self.at = at
            self.duration = duration
            self.artwork = artwork
            self.settled = settled
            self.repeatedAt = repeatedAt
        }

        /// 时刻是这一份的,或者是认下的那份重发的。
        func covers(_ at: Double) -> Bool {
            MediaControlMicros.sameSeconds(rawAt, at) || repeatedAt.map { MediaControlMicros.sameSeconds($0, at) } == true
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

    /// 刚从暂停恢复:停在哪(`elapsed`)、什么时候恢复的(`at`),和那一行锚点上写的时刻(`stamped`)。
    public struct Resume: Equatable, Sendable {
        public var identity: String
        public var elapsed: Double
        public var at: Double
        public var stamped: Double
        public init(identity: String, elapsed: Double, at: Double, stamped: Double? = nil) {
            self.identity = identity
            self.elapsed = elapsed
            self.at = at
            self.stamped = stamped ?? at
        }
    }

    /// 恢复那一行到达时它的锚点新到这个地步,时刻才算恢复那一刻盖的(实测 0.018~0.079 秒);更旧的是暂停时盖的,恢复时刻取这一行的到达时刻。
    public static let freshResumeAgeRange: ClosedRange<Double> = -0.05...0.15
    /// 旧位置的重报离恢复那一刻这么久(实测 0.22~0.67 秒,停得越短来得越早)。紧跟着恢复来的那份时刻是准的,不在里面。
    /// 上限不能到 1 秒:播放头真停住时它最早 1 秒后才报,那份也是准的。
    public static let resumeEchoGapRange: ClosedRange<Double> = 0.1...0.8
    /// 旧位置的重报比恢复那一行多出这么多以内(实测 0~0.29 秒:停得短时,停下那份位置还没补齐)。
    public static let resumeEchoDriftRange: ClosedRange<Double> = -0.001...0.3
    /// 多出这么多以内的还用恢复那一行的位置,免得同一个时刻的位置变几毫秒。
    public static let resumeSamePositionSecs: Double = 0.03

    /// 补位置的那份锚点比换会话那一帧晚到这个区间里,才当成同一次开播。实测 0.48~0.53 秒。
    public static let lateStartGapRange: ClosedRange<Double> = 0.15...1.2
    /// 开播锚点的位置不超过这么多(帧间隔里它的播放钟可能已经走了一点)。
    public static let startMaxElapsedSecs: Double = 0.3
    /// 不知道带没带封面时,离上一份的原始时刻这么久之内的位置 0 锚点算重发:它自己只在偏差过 1 秒时才重报。
    public static let republishWindowSecs: Double = 1.1
    /// 已经出声、或者位置带着值的,原样重发最晚离上一份的原始时刻这么久;再晚的位置 0 是听的人从头重放。
    public static let artworkWindowSecs: Double = 30
    /// 还没认出声、这份才带上封面的(`isUnclear`),离上一份的起点(挪过之后的时刻)这么久之内算重发。
    public static let unclearWindowSecs: Double = 5
    /// 带过来的旧钟:新歌名的锚点跟上一份锚点外推到此刻的位置差不到这么多,而且位置超过 `carriedMinElapsedSecs`。
    public static let carriedToleranceSecs: Double = 0.3
    public static let carriedMinElapsedSecs: Double = 1
    /// 没有换会话那一帧时,无缝接上下一首、循环回到开头、出声时补上时长的 0 秒锚点比真起点晚多少(实测 0.49~0.55 秒)。
    public static let wrapLeadSecs: Double = 0.5
    /// 漏了换会话那一帧时,后面那份 0 秒锚点比真起点晚多少(比出声实测晚 0.41~0.46 秒,换会话那一帧早 0.08~0.12 秒)。
    public static let missedFrameLeadSecs: Double = 0.5
    /// 上一份锚点推到此刻离它的时长不到这么多,才算放到了曲尾。
    public static let wrapNearEndSecs: Double = 1.5

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    nonisolated(unsafe) private static var resume: Resume?

    /// 同一首、中间没换过会话的又一份开播锚点,是不是封面载入完的原样重发(`last` 是上一份)。重发只会把信息原样抄一遍再添上封面:
    /// 位置变了的不是。已经出声的不看封面(同一首换会话时系统会留着上一份的封面),一份锚点只认一次;没出声的,没带封面、上一份已经
    /// 带着封面的都不是,这份才带上的看 `unclearWindowSecs`,有一边没问到时按间隔。纯函数,selftest 覆盖。
    public static func isArtworkRepublish(last: Anchor, elapsed: Double, at: Double, artwork: Bool?) -> Bool {
        guard at > last.rawAt, at - last.rawAt <= artworkWindowSecs,
              MediaControlMicros.sameSeconds(last.elapsed, elapsed) else { return false }
        if elapsed > 0 { return true }
        if last.settled { return last.repeatedAt == nil }
        if artwork == false || last.artwork == true { return false }
        if isUnclear(last: last, artwork: artwork) { return at - last.at <= unclearWindowSecs }
        return at - last.rawAt <= republishWindowSecs
    }

    /// 还没认出声、这份才带上封面:分不出它盖没盖着一次真开播。真开播报的跟上一份一模一样时系统不收,之后只见得到封面载入完的这份
    /// (见 02 章决策 421)。纯函数,selftest 覆盖。
    public static func isUnclear(last: Anchor, artwork: Bool?) -> Bool {
        !last.settled && last.artwork == false && artwork == true
    }

    /// 这份是不是恢复之后又给旧位置盖了新时刻。纯函数,selftest 覆盖。
    public static func isResumeEcho(_ resume: Resume, identity: String, elapsed: Double, at: Double) -> Bool {
        resume.identity == identity && resumeEchoGapRange.contains(at - resume.at)
            && resumeEchoDriftRange.contains(elapsed - resume.elapsed)
    }

    /// 解码到的这份位置、时刻:是旧位置的重报就把时刻换回恢复那一刻,别的原样。纯函数,selftest 覆盖。
    public static func withoutResumeEcho(_ resume: Resume?, identity: String, moving: Bool, elapsed: Double?, at: Double?)
        -> (elapsed: Double?, at: Double?) {
        guard moving, let resume, let position = elapsed, let stamped = at,
              isResumeEcho(resume, identity: identity, elapsed: position, at: stamped) else { return (elapsed, at) }
        return (position - resume.elapsed <= resumeSamePositionSecs ? resume.elapsed : position, resume.at)
    }

    /// 流里来一行之后要记着的恢复锚点。`started` 是这一行从暂停变成在放;没有位置、停了、换歌、跳到别处的都不再记。
    /// 纯函数,selftest 覆盖。
    public static func nextResume(_ current: Resume?, identity: String, playing: Bool, started: Bool, elapsed: Double?, at: Double?,
                                  arrivedAt: Double) -> Resume? {
        guard playing, let elapsed, let at else { return nil }
        // 先认记着的那份:别家抢走焦点又停下、退出时,还回来的那一行也像是刚从暂停变成在放,时刻却是之前重报的。自己真停过的已经不再记。
        if let current, current.identity == identity,
           MediaControlMicros.sameSeconds(current.stamped, at) && MediaControlMicros.sameSeconds(current.elapsed, elapsed)
            || isResumeEcho(current, identity: identity, elapsed: elapsed, at: at) { return current }
        if started {
            guard elapsed > startMaxElapsedSecs, arrivedAt - at >= freshResumeAgeRange.lowerBound else { return nil }
            return Resume(identity: identity, elapsed: elapsed, at: freshResumeAgeRange.contains(arrivedAt - at) ? at : arrivedAt, stamped: at)
        }
        guard let current, current.identity == identity else { return nil }
        // 恢复那一刻的那份比「在放」那一行晚到一点:它的时刻准,之后还可能再重报一次,从它算起。
        guard at > current.stamped, freshResumeAgeRange.contains(current.at - at),
              resumeEchoDriftRange.contains(elapsed - current.elapsed) else { return nil }
        return Resume(identity: identity, elapsed: elapsed, at: at)
    }

    /// stream watcher 每行调一次(`merged` 是合并之后的状态)。认恢复要靠到达时刻:暂停很短时,两种恢复的锚点数值一样。
    static func noteStreamLine(merged: [String: Any], wasPlaying: Bool?, playing: Bool?, arrivedAt: Date) {
        let ours = merged["bundleIdentifier"] as? String == PlaybackPlayer.ytmRs.bundleIdentifier
        // 别家的行不清:刚恢复就被别家抢走焦点时,它的重报还会按单问到的那份读进来。
        guard ours else { return }
        lock.lock()
        defer { lock.unlock() }
        let identity = ["title", "artist", "album"].map { merged[$0] as? String ?? "" }.joined(separator: "|")
        let elapsed = (merged["elapsedTime"] as? NSNumber)?.doubleValue
        let at = (merged["timestamp"] as? String).flatMap(MyGoSessionAnchor.seconds)
        resume = nextResume(resume, identity: identity, playing: playing == true, started: wasPlaying == false,
                            elapsed: elapsed, at: at, arrivedAt: arrivedAt.timeIntervalSince1970)
        if let resume, let at, at > resume.at {
            logger.notice("ytm-rs anchor: old position reported again after resume, gap=\(at - resume.at, format: .fixed(precision: 2)), kept the first")
        }
    }

    /// Lyrimuse 自己发了跳转:之后那份位置可能正好是目标,不再当旧位置。
    static func noteOwnSeek() {
        lock.lock()
        defer { lock.unlock() }
        resume = nil
    }

    /// 上一份没带时长、这份带上了:出声时整份换过会话补的,封面载入完的重发不改时长。纯函数,selftest 覆盖。
    static func isRelisted(last: Anchor, duration: Double?) -> Bool {
        (last.duration ?? 0) <= 0 && (duration ?? 0) > 0
    }

    /// 换到别的歌,之后却没见过换会话那一帧:媒体事件流漏了那一行、轮询也没赶上,只见到后面晚的那份锚点。点播、切歌都会先发那一帧,
    /// 所以没见过就是漏了。没有上一份锚点的(刚启动、刚停过)分不出来,不算。纯函数,selftest 覆盖。见 02 章决策 465。
    public static func missedSessionFrame(identity: String, at: Double, state: State) -> Bool {
        guard let last = state.anchor, last.identity != identity, at > last.rawAt else { return false }
        return !(state.resetAt.map { $0 > last.rawAt } ?? false)
    }

    /// 这一帧要不要先问带没带封面:在走、位置 0、跟上一份同一首、上一份还没出声、中间没换过会话也没补上时长、时刻不同。纯函数,selftest 覆盖。
    public static func needsArtwork(identity: String, moving: Bool, elapsed: Double?, at: Double?, duration: Double? = nil,
                                    state: State) -> Bool {
        guard moving, let elapsed, let at, elapsed <= 0, let last = state.anchor, last.identity == identity, last.elapsed <= 0,
              !last.settled, at > last.rawAt, !last.covers(at), !isRelisted(last: last, duration: duration) else { return false }
        return !(state.resetAt.map { $0 > last.rawAt } ?? false)
    }

    /// 这一帧交出去的位置、时刻(秒),和要记下的状态。`moving` 是这一帧在走(在放,速率不是 0)。纯函数,selftest 覆盖。
    /// `artwork` 是这一份带没带封面,没问为 nil。
    public static func fill(identity: String, moving: Bool, elapsed: Double?, at: Double?, duration: Double? = nil,
                            artwork: Bool? = nil, state: State) -> (elapsed: Double?, at: Double?, state: State) {
        guard moving, let at else { return (elapsed, at, State()) }
        guard let elapsed else {
            // 换会话那一帧:重复解码同一帧时留着最早见到的那一刻。
            var next = state
            if next.resetAt == nil || (next.anchor.map { $0.rawAt >= next.resetAt! } ?? false) { next.resetAt = at }
            return (nil, at, next)
        }
        var settled = false, relisted = false
        if let last = state.anchor {
            if last.covers(at), MediaControlMicros.sameSeconds(last.elapsed, elapsed) {
                return (last.elapsed, last.at, state)
            }
            let resetSince = state.resetAt.map { $0 > last.rawAt } ?? false
            if last.identity == identity, elapsed <= startMaxElapsedSecs {
                relisted = last.elapsed <= startMaxElapsedSecs && isRelisted(last: last, duration: duration)
                if !resetSince, !relisted, isArtworkRepublish(last: last, elapsed: elapsed, at: at, artwork: artwork) {
                    var next = state
                    next.anchor?.artwork = artwork ?? last.artwork
                    next.anchor?.repeatedAt = at
                    return (last.elapsed, last.at, next)
                }
                settled = resetSince || relisted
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
            } else if relisted {
                shifted = at - wrapLeadSecs
            } else if let last = state.anchor, let length = last.duration, length > 0, at > last.rawAt,
                      last.elapsed + (at - last.rawAt) >= length - wrapNearEndSecs {
                shifted = at - wrapLeadSecs
            } else if missedSessionFrame(identity: identity, at: at, state: state) {
                shifted = at - missedFrameLeadSecs
            }
        }
        return (elapsed, shifted, State(anchor: Anchor(identity: identity, elapsed: elapsed, rawAt: at, at: shifted, duration: duration,
                                                     artwork: artwork, settled: settled)))
    }

    /// 这一首(`identity`)最近一份在走的锚点:位置和挪过之后的时刻(1970 年起的秒数);不是这一首、没在走为 nil。
    /// `YtmRsRemote` 按它倒推系统那份的开播时刻、认锚点是什么时候发的(倍速时的防超前护栏只认量速度期间发的,02 章决策 355)。
    public static func latestAnchor(identity: String) -> (elapsed: Double, at: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard let anchor = state.anchor, anchor.identity == identity else { return nil }
        return (anchor.elapsed, anchor.at)
    }

    /// 开播锚点刚到时在后台问一次它带没带封面,下一份同样是位置 0 的靠它认重发;不拖住这一拍。
    private static func askArtwork(anchorAt: Double) {
        DispatchQueue.global(qos: .utility).async {
            guard let artwork = MediaControlClient.ytmRsSessionHasArtwork(anchorAt: anchorAt) else { return }
            lock.lock()
            defer { lock.unlock() }
            guard let last = state.anchor, MediaControlMicros.sameSeconds(last.rawAt, anchorAt), last.artwork == nil else { return }
            state.anchor?.artwork = artwork
        }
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
        let reported = timestamp.flatMap(MyGoSessionAnchor.seconds)
        lock.lock()
        let (elapsed, at) = withoutResumeEcho(resume, identity: identity, moving: moving, elapsed: elapsed, at: reported)
        let asks = needsArtwork(identity: identity, moving: moving, elapsed: elapsed, at: at, duration: duration, state: state)
        lock.unlock()
        // 问封面不占着锁。
        let artwork = asks ? at.flatMap { MediaControlClient.ytmRsSessionHasArtwork(anchorAt: $0) } : nil
        lock.lock()
        defer { lock.unlock() }
        let before = state.anchor
        let out = fill(identity: identity, moving: moving, elapsed: elapsed, at: at, duration: duration, artwork: artwork, state: state)
        state = out.state
        if asks, let before, let at, isUnclear(last: before, artwork: artwork) {
            let kept = out.at.map { MediaControlMicros.sameSeconds($0, before.at) } ?? false
            logger.notice("ytm-rs anchor: artwork arrived late, gap=\(at - before.rawAt, format: .fixed(precision: 2)) sinceStart=\(at - before.at, format: .fixed(precision: 2)) taken as \(kept ? "republish" : "start", privacy: .public)")
        }
        if let anchor = state.anchor, anchor != before, anchor.elapsed <= 0, !anchor.settled, anchor.artwork == nil { askArtwork(anchorAt: anchor.rawAt) }
        guard out.at != reported else { return (out.elapsed, timestamp) }
        return (out.elapsed, out.at.flatMap { MediaControlMicros.timestampString($0 * 1_000_000) } ?? timestamp)
    }
}
