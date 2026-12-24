import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 波点音乐的位置。它往系统会话报的 `elapsedTime` 是下取整的整秒,放着时每 0.49~0.60 秒整份重报一次,每份都是报的那一刻的整秒
/// 读数。位置换成这块表:
///
/// - 一份在放、速率不为 0 的读数(时刻 `at`、整秒 `el`)说明这一段的起点落在 (`at` − `el` − 1, `at` − `el`] 里。同一段里接得上的读数逐份取
///   交集,接不上(跳转、换歌、循环回到开头)就开新的一段。起点取区间中点;有推算的起点(`prior`)时用它,夹进区间。
/// - 机器忙的时候它偶尔报一份过时的整秒,只会报慢、只有一份,下一份就回到原来那段。慢在 `staleReadSecs` 以内的先存疑、表不动,
///   下一份仍接不上才开新的一段。
/// - 恢复:它先把暂停前那份原样报成在放(时刻还是旧的),随后才发带新时刻的一份。前者按「还没走起来」停在原处,后者来了起表,起点从停住的
///   位置倒推。出声按前者到达的时刻算:它跟暂停信号一样比声音早约 0.012 秒,两头抵消;后者的时刻比出声晚 0~0.11 秒,机器越忙越晚,
///   只在前者没见到、或者早出 `resumeStampSecs` 以上时用。停住的位置只到整秒(暂停着跳转过、第一次见到就停着)时不倒推,按区间收窄。
/// - 暂停:停住的位置按暂停信号到达的时刻从这段的表推,夹进暂停帧的那一秒。没有信号、靠轮询才读到停了的(焦点被占着):它停之前至少
///   每 0.6 秒报一次,停只能在最后一份读数之后那一小截里,取中点(停下之后补报的那份速率是 0,
///   按它的时刻);随后补来信号的按信号重算。
/// - 换歌:整帧先到、速率 0,`elapsedTime` 可能还是上一首的,不采信,从 0 秒等着;出声之前还可能再报一份上一首的秒数、时刻却是新的,
///   照样不采信(`isLeftover`)。随后常有一份速率 0、0 秒的读数,出声比它晚
///   `startLagSecs`,从它起表。没有这一份时按区间收窄,起点不早于整帧那一刻。
/// - 换歌后要现加载的:出声比那份 0 秒读数晚,`loadGapSecs` 还没等到在走的读数,或者又来一份速率 0 的 0 秒读数,就回到 0 秒等着。它上报至少隔 0.5 秒,隔了 `loadGapSecs` 以上才来的第一份速率不为 0 的读数是出声那一刻
///   补报的,起点就是它(早 `onsetReportLagSecs`)。隔得没这么久、后面的读数却说起点更晚的,推算作废,按区间收窄。
///
/// 实测与取值见 02 章决策 387。
public enum BodianPlayhead {
    public static let bundleID = PlaybackPlayer.bodian.bundleIdentifier

    /// 两份读数的区间差这么多以内也算接得上(时间戳的抖动)。
    public static let joinSlackSecs: Double = 0.05
    /// 接不上的读数比这一段慢这么多以内,先当成过时的,等下一份。
    public static let staleReadSecs: Double = 1.5
    /// 区间窄到这么宽以内,读数标成准的(`MediaControlSnapshot.positionIsPrecise`)。
    public static let preciseWidthSecs: Double = 0.6
    /// 开播那份速率 0 的 0 秒读数到出声隔这么久。
    public static let startLagSecs: Double = 0.04
    /// 开播第一份速率不为 0 的读数离上一份这么久以上,就是出声时补报的(接连上报的间隔实测最长 0.60 秒)。现加载的偶尔也有 0.64 秒的,
    /// 那种由后面的读数作废推算。
    public static let loadGapSecs: Double = 0.65
    /// 出声时补报的那一份比出声晚这么多。
    public static let onsetReportLagSecs: Double = 0.012
    /// 后面的读数说起点比推算的晚这么多以上,推算作废。
    public static let priorSlackSecs: Double = 0.05
    /// 没有暂停信号时,当成最后一份读数之后这么久停的(接连上报的间隔的一半)。
    public static let unseenPauseLagSecs: Double = 0.28
    /// 停住的位置跟暂停帧的整秒差这么多以内,夹到那一秒的边上;差得更多当成暂停着跳转过。
    public static let pausedSlackSecs: Double = 0.4
    /// 恢复时带新时刻的那份比「报在放」那一行晚这么多以内,按那一行到达的时刻起表。
    public static let resumeStampSecs: Double = 0.3
    /// 换歌后还没出声时报的秒数跟上一首最后那份差这么多以内,当成上一首的。
    public static let leftoverSlackSecs: Double = 1
    /// 还没走起来时隔这么久再读一次。
    public static let waitingRecheckSecs: TimeInterval = 0.4

    /// 一段收够这么多份读数之前隔 `waitingRecheckSecs` 就再读一次,收窄的那一截才当场到屏上。
    public static let settledAnchors = 6

    /// 系统那份的一份读数。
    public struct Anchor: Equatable, Sendable {
        public var track: String
        public var elapsed: Double
        public var at: Date
        public var playing: Bool
        public var rate: Double

        public init(track: String, elapsed: Double, at: Date, playing: Bool, rate: Double) {
            self.track = track
            self.elapsed = elapsed
            self.at = at
            self.playing = playing
            self.rate = rate
        }
    }

    /// 这一段是怎么来的。
    public enum Kind: String, Sendable {
        case start, resume, seek, joined
    }

    public enum Phase: String, Sendable {
        /// 在走。
        case running
        /// 报在放,声音还没走起来(恢复、换歌、缓冲)。
        case waiting
        case paused
    }

    /// 这块表此刻的状态。`running` 时位置 = 现在 − 起点,起点在 (`lo`, `hi`] 里;另两种停在 `held`。
    public struct Clock: Equatable, Sendable {
        public var anchor: Anchor
        public var kind: Kind
        public var phase: Phase
        public var lo: Date
        public var hi: Date
        /// 推算的起点。
        public var prior: Date?
        /// 从 0 秒开始的那一段,起点不早于它(换歌那一帧、报在放、0 秒读数的时刻)。
        public var floor: Date?
        /// 这一段收了几份速率不为 0 的读数。
        public var anchors: Int
        public var held: Double
        /// `held` 是从在走的表推出来的,不是只到整秒的读数。
        public var heldIsExact: Bool
        /// 手里这份读数接不上、先存疑的。
        public var doubted = false
        /// 停住的时刻是估的,没有暂停信号。
        public var unseenPause = false
        /// 停着之后「报在放」那一行到达的时刻。
        public var wokeAt: Date?
        /// 换到这一首时上一首最后报的整秒。只在出声之前用。
        public var leftover: Double?
        /// 停着时 Lyrimuse 自己跳到的目标(秒),见 `sought`。恢复播放、换歌时作废。
        public var soughtPosition: Double?

        public init(anchor: Anchor, kind: Kind, phase: Phase, lo: Date, hi: Date, prior: Date? = nil, floor: Date? = nil,
                    anchors: Int = 0, held: Double = 0, heldIsExact: Bool = false) {
            self.anchor = anchor
            self.kind = kind
            self.phase = phase
            self.lo = lo
            self.hi = hi
            self.prior = prior
            self.floor = floor
            self.anchors = anchors
            self.held = held
            self.heldIsExact = heldIsExact
        }
    }

    /// 一份读数框出来的起点区间。纯函数,selftest 覆盖。
    public static func interval(_ anchor: Anchor) -> (lo: Date, hi: Date) {
        (anchor.at.addingTimeInterval(-(anchor.elapsed + 1)), anchor.at.addingTimeInterval(-anchor.elapsed))
    }

    /// 这一段采用的起点。纯函数,selftest 覆盖。
    public static func start(_ clock: Clock) -> Date {
        if let prior = clock.prior { return min(max(prior, clock.lo), clock.hi) }
        return clock.lo.addingTimeInterval(clock.hi.timeIntervalSince(clock.lo) / 2)
    }

    /// 此刻的位置。纯函数,selftest 覆盖。
    public static func position(_ clock: Clock, now: Date) -> Double {
        guard clock.phase == .running, !isLoading(clock, now: now) else { return clock.held }
        return max(0, now.timeIntervalSince(start(clock)))
    }

    /// 只凭开播那份 0 秒读数在走,隔了 `loadGapSecs` 还没等到在走的读数:声音还在加载。纯函数,selftest 覆盖。
    public static func isLoading(_ clock: Clock, now: Date) -> Bool {
        clock.phase == .running && clock.anchors == 0 && now.timeIntervalSince(clock.anchor.at) > loadGapSecs
    }

    /// 可以当准的读数:起点是推算的,或者区间够窄。纯函数,selftest 覆盖。
    public static func isPrecise(_ clock: Clock) -> Bool {
        guard clock.phase == .running else { return false }
        return clock.prior != nil || (clock.anchors >= 2 && clock.hi.timeIntervalSince(clock.lo) <= preciseWidthSecs)
    }

    /// 停住的位置:推算的落在暂停帧那一秒里(或只差一点)就用推算的、夹进那一秒,否则取那一秒的中点。纯函数,selftest 覆盖。
    /// - spillSecs: 暂停帧的读数是在停住之前多久报的,停住的位置可以比那一秒再往后这么多。
    public static func pausedPosition(estimated: Double?, reported: Double, spillSecs: Double = 0) -> (position: Double, exact: Bool) {
        let end = reported + 0.99 + max(0, spillSecs)
        if let estimated, estimated >= reported - pausedSlackSecs, estimated <= end + pausedSlackSecs {
            return (min(max(estimated, reported), end), true)
        }
        return (reported < 1 ? reported : reported + 0.5, false)
    }

    /// 来了一份读数之后的表。`pauseAt` 是最近一次暂停信号到达的时刻。纯函数,selftest 覆盖。
    public static func advance(_ previous: Clock?, anchor: Anchor, pauseAt: Date? = nil, now: Date) -> Clock {
        guard var clock = previous, clock.anchor.track == anchor.track else {
            var next = fresh(anchor, changedTrack: previous != nil)
            // 上一首自己还没出声就被切走的,迟到的仍可能是更早那一首的。
            next.leftover = previous.map { isSilentStart($0) ? $0.leftover ?? $0.anchor.elapsed : $0.anchor.elapsed }
            return next
        }
        let sameInstant = MediaControlMicros.sameInstant(anchor.at, clock.anchor.at)
        if !sameInstant, anchor.at < clock.anchor.at { return clock }
        guard anchor.playing else {
            if !sameInstant, isLeftover(anchor, clock) {
                clock.phase = .paused
                clock.prior = nil
                (clock.held, clock.heldIsExact) = (0, false)
                clock.wokeAt = nil
                clock.floor = anchor.at
                clock.anchor = anchor
                return clock
            }
            let signal = pauseAt.flatMap { $0 >= clock.anchor.at && $0 <= now ? $0 : nil }
            let late = clock.phase == .paused && clock.unseenPause && sameInstant
                && signal.map { $0.timeIntervalSince(anchor.at) <= loadGapSecs } == true
            if clock.phase == .running || late {
                clock.phase = .running
                let stoppedAt = signal ?? min(now, anchor.at.addingTimeInterval(anchor.rate > 0 ? unseenPauseLagSecs : 0))
                clock.unseenPause = signal == nil
                (clock.held, clock.heldIsExact) = pausedPosition(
                    estimated: position(clock, now: stoppedAt), reported: anchor.elapsed,
                    spillSecs: stoppedAt.timeIntervalSince(anchor.at))
            } else if !sameInstant {
                (clock.held, clock.heldIsExact) = pausedPosition(
                    estimated: clock.soughtPosition ?? (clock.heldIsExact ? clock.held : nil), reported: anchor.elapsed)
            }
            clock.phase = .paused
            clock.wokeAt = nil
            clock.anchor = anchor
            return clock
        }
        if sameInstant {
            // 恢复、换歌时先到的那份:报在放,读数还是停着时的。
            if clock.phase == .paused {
                clock.phase = .waiting
                clock.floor = now
                clock.wokeAt = now
            }
            clock.anchor = anchor
            return clock
        }
        guard anchor.rate > 0 else {
            // 开播又报一份 0 秒:还在加载。
            if anchor.elapsed < 1, clock.kind == .start, clock.anchors == 0, clock.prior != nil {
                clock.phase = .waiting
                clock.floor = anchor.at
                clock.anchor = anchor
                return clock
            }
            if anchor.elapsed < 1, clock.phase != .running || clock.anchors == 0 || position(clock, now: anchor.at) > 2 {
                var next = started(anchor)
                if isSilentStart(clock) { next.leftover = clock.leftover }
                return next
            }
            // 速率 0 又报在放:声音没在走。
            if clock.phase == .running, clock.anchors > 0 {
                (clock.held, clock.heldIsExact) = pausedPosition(
                    estimated: position(clock, now: anchor.at), reported: anchor.elapsed)
                clock.phase = .waiting
            }
            clock.anchor = anchor
            return clock
        }
        let span = interval(anchor)
        if clock.kind == .start, clock.anchors == 0, anchor.elapsed < 1,
           anchor.at.timeIntervalSince(clock.anchor.at) > loadGapSecs {
            return Clock(anchor: anchor, kind: .start, phase: .running, lo: raised(span, floor: clock.anchor.at), hi: span.hi,
                         prior: anchor.at.addingTimeInterval(-onsetReportLagSecs), floor: clock.anchor.at, anchors: 1)
        }
        if clock.phase == .running {
            let lo = max(clock.lo, span.lo), hi = min(clock.hi, span.hi)
            if lo.timeIntervalSince(hi) < joinSlackSecs {
                let mid = hi.addingTimeInterval(lo.timeIntervalSince(hi) / 2)
                clock.lo = lo > hi ? mid : lo
                clock.hi = lo > hi ? mid : hi
                if clock.kind == .start, let prior = clock.prior, clock.lo.timeIntervalSince(prior) > priorSlackSecs { clock.prior = nil }
                clock.anchors += 1
                clock.anchor = anchor
                clock.doubted = false
                return clock
            }
            if !clock.doubted, clock.anchors > 0, span.lo > clock.hi, span.lo.timeIntervalSince(clock.hi) <= staleReadSecs {
                clock.doubted = true
                clock.anchor = anchor
                return clock
            }
        } else if clock.heldIsExact, clock.held >= anchor.elapsed - joinSlackSecs, clock.held < anchor.elapsed + 1 + joinSlackSecs {
            return Clock(anchor: anchor, kind: .resume, phase: .running, lo: span.lo, hi: span.hi,
                         prior: soundedAt(clock, stamp: anchor.at).addingTimeInterval(-clock.held), anchors: 1)
        } else if clock.kind == .start, clock.anchors == 0 {
            return Clock(anchor: anchor, kind: .start, phase: .running, lo: raised(span, floor: clock.floor), hi: span.hi,
                         floor: clock.floor, anchors: 1)
        } else {
            return Clock(anchor: anchor, kind: .resume, phase: .running, lo: span.lo, hi: span.hi, anchors: 1)
        }
        // 接不上:跳转,或者同一首回到开头。0 秒的那一段起点不早于上一份读数。
        let restarted = anchor.elapsed < 1
        let floor = restarted ? clock.anchor.at : nil
        return Clock(anchor: anchor, kind: restarted ? .start : .seek, phase: .running, lo: raised(span, floor: floor), hi: span.hi,
                     floor: floor, anchors: 1)
    }

    /// 停着时 Lyrimuse 自己发了跳转:停住的位置当场换成目标,之后读到的整秒对得上就不换。只报整秒,不记目标就只能取那一秒的中点。
    /// 没停着的表不动。纯函数,selftest 覆盖。
    public static func sought(_ clock: Clock, to seconds: Double) -> Clock {
        guard clock.phase == .paused else { return clock }
        var clock = clock
        (clock.held, clock.heldIsExact) = (seconds, true)
        clock.soughtPosition = seconds
        clock.unseenPause = false
        return clock
    }

    /// 换过来(或从头开始)之后一份在走的读数都还没有。
    static func isSilentStart(_ clock: Clock) -> Bool { clock.kind == .start && clock.anchors == 0 }

    /// 换歌后、出声前报的一份速率 0 的读数,其实是上一首的秒数。真在这一首里停下、跳转的之前都有过在走的读数;第一次见到就停着的没有上一首。
    /// 纯函数,selftest 覆盖。
    public static func isLeftover(_ anchor: Anchor, _ clock: Clock) -> Bool {
        guard anchor.rate == 0, anchor.elapsed >= 1, isSilentStart(clock), let leftover = clock.leftover else { return false }
        return abs(anchor.elapsed - leftover) <= leftoverSlackSecs
    }

    /// 恢复后出声的时刻。`stamp` 是带新时刻那一份的时刻。
    static func soundedAt(_ clock: Clock, stamp: Date) -> Date {
        guard let woke = clock.wokeAt, woke < stamp, stamp.timeIntervalSince(woke) <= resumeStampSecs else { return stamp }
        return woke
    }

    /// 起点不早于 `floor` 时区间的下界。`floor` 比整个区间都晚的(开播就不在 0 秒)不算数。
    static func raised(_ span: (lo: Date, hi: Date), floor: Date?) -> Date {
        guard let floor, floor < span.hi else { return span.lo }
        return max(span.lo, floor)
    }

    /// 开播那份速率 0 的 0 秒读数:从它往后 `startLagSecs` 起表。
    static func started(_ anchor: Anchor) -> Clock {
        let start = anchor.at.addingTimeInterval(startLagSecs)
        return Clock(anchor: anchor, kind: .start, phase: .running, lo: anchor.at, hi: anchor.at.addingTimeInterval(loadGapSecs),
                     prior: start, floor: anchor.at)
    }

    /// 换了一首(`changedTrack`)或第一次见到时的表。
    static func fresh(_ anchor: Anchor, changedTrack: Bool) -> Clock {
        let span = interval(anchor)
        if anchor.playing, anchor.rate > 0 {
            return Clock(anchor: anchor, kind: anchor.elapsed < 1 ? .start : .joined, phase: .running, lo: span.lo, hi: span.hi, anchors: 1)
        }
        if changedTrack {
            return Clock(anchor: anchor, kind: .start, phase: anchor.playing ? .waiting : .paused, lo: span.lo, hi: span.hi,
                         floor: anchor.at)
        }
        let held = pausedPosition(estimated: nil, reported: anchor.elapsed)
        return Clock(anchor: anchor, kind: anchor.elapsed < 1 ? .start : .joined, phase: anchor.playing ? .waiting : .paused,
                     lo: span.lo, hi: span.hi, floor: anchor.elapsed < 1 ? anchor.at : nil, held: held.position)
    }

    /// 读数。
    public struct Reading: Equatable, Sendable {
        public var position: Double
        public var precise: Bool
        /// 报在放,声音还没走起来。
        public var waiting: Bool
        /// 到这时该再读一次。
        public var dueBy: Date?
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "bodian")
    private static let state = OSAllocatedUnfairLock<Clock?>(initialState: nil)

    /// 收一份读数,交回此刻的位置。主路径的轮询、事件流每一行、焦点被占时的单问都走这里(同一份读数只算一次)。
    /// 比表里那份还旧的别的歌(轮询读在换歌之前、到在换歌之后)单独算,不进表。
    @discardableResult
    public static func reading(track: String, playing: Bool, rate: Double?, anchorElapsed: Double?, anchorAt: Date?,
                               pauseAt: Date?, now: Date = Date()) -> Reading? {
        guard let anchorElapsed, let anchorAt else { return nil }
        let anchor = Anchor(track: track, elapsed: anchorElapsed, at: anchorAt, playing: playing, rate: rate ?? 1)
        let (clock, previous) = state.withLock { s -> (Clock, Clock?) in
            let before = s
            if let before, before.anchor.track != track, anchorAt < before.anchor.at {
                return (fresh(anchor, changedTrack: false), s)
            }
            let next = advance(s, anchor: anchor, pauseAt: pauseAt, now: now)
            s = next
            return (next, before)
        }
        if clock.phase != previous?.phase || clock.kind != previous?.kind || clock.anchor.track != previous?.anchor.track
            || (clock.anchors == 1 && previous?.anchors != 1) || (clock.doubted && previous?.doubted != true) {
            logger.notice("bodian clock: \(clock.kind.rawValue, privacy: .public) \(clock.phase.rawValue, privacy: .public) anchor \(anchorElapsed, format: .fixed(precision: 0)) rate \(anchor.rate, format: .fixed(precision: 0)) age \(now.timeIntervalSince(anchorAt), format: .fixed(precision: 3)) → \(position(clock, now: now), format: .fixed(precision: 3)), width \(clock.hi.timeIntervalSince(clock.lo), format: .fixed(precision: 3)), prior \(clock.prior != nil, privacy: .public), doubted \(clock.doubted, privacy: .public)")
        }
        let waiting = clock.phase == .waiting || isLoading(clock, now: now)
        let unsettled = waiting || (clock.phase == .running && (clock.anchors < settledAnchors || clock.doubted))
        // 只凭 0 秒读数在走时,判成加载的那一刻要再读一次。
        let recheck = !waiting && clock.anchors == 0
            ? min(waitingRecheckSecs, max(0.02, clock.anchor.at.addingTimeInterval(loadGapSecs + 0.02).timeIntervalSince(now)))
            : waitingRecheckSecs
        return Reading(position: position(clock, now: now), precise: isPrecise(clock) && !waiting, waiting: waiting,
                       dueBy: unsettled ? now.addingTimeInterval(recheck) : nil)
    }

    /// 事件流的一行(合并后的状态,歌手已清过 `BodianPlayerInfo.cleaned`):是波点的、带位置的就收进表里。
    public static func observe(merged: [String: Any], arrivedAt: Date, pausedAtArrival: Bool) {
        guard merged["bundleIdentifier"] as? String == bundleID,
              let elapsed = (merged["elapsedTime"] as? NSNumber)?.doubleValue,
              let at = MediaControlClient.parseTimestamp(merged["timestamp"] as? String) else { return }
        reading(track: MediaControlSnapshot.trackKey(artist: BodianPlayerInfo.cleaned(merged["artist"] as? String),
                                                     title: merged["title"] as? String),
                playing: (merged["playing"] as? NSNumber)?.boolValue ?? false,
                rate: (merged["playbackRate"] as? NSNumber)?.doubleValue, anchorElapsed: elapsed, anchorAt: at,
                pauseAt: pausedAtArrival ? arrivedAt : nil, now: arrivedAt)
    }

    /// Lyrimuse 自己发了跳转,见 `sought`。
    public static func noteOwnSeek(to seconds: Double) {
        state.withLock { $0 = $0.map { sought($0, to: seconds) } }
    }

    /// 回放测试用:清空。
    public static func reset() {
        state.withLock { $0 = nil }
    }
}
