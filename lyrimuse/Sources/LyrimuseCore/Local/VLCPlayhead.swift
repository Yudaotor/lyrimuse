import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// VLC 的位置。它往系统会话报的 `elapsedTime` 是下取整的整秒,放着时每 0.56~1.7 秒整份重报一次(间隔随文件格式不同),
/// 每份都是报的那一刻的整秒读数。位置换成这块表:
///
/// - 一份读数(时刻 `at`、整秒 `el`、速率 `r`)说明这一段的起点落在 (`at` − (`el` + 1) / `r`, `at` − `el` / `r`] 里。同一段里接得上的
///   读数逐份取交集,区间越收越窄;接不上(跳转、恢复、改速、换歌、循环回到开头)就开新的一段。
/// - 起点取区间中点。开播那一段(新的一首、读数不到 1 秒)取第一份读数的时刻跟中点的平均再夹进区间:VLC 开播当场就报 0 秒,
///   但这一份常在它的钟真走起来之前就发了(早 0.1 秒上下),所以 0 秒读数只当下界用,上界放宽 `zeroAnchorSlackSecs`。
/// - 改速那一拍开的新段先接上改速前那段算出的位置(`prior`),夹进新段的区间:改速前那段已经收窄过,比中点准。
/// - 位置整体提前 `leadSecs`。
/// - 第一次放某个文件时它先报一帧歌名是文件名(带扩展名、没有歌手)的,约半秒后才换成标签那份:标签那份在 `carriedStartSecs` 内
///   接着来时算同一次开播,沿用前一份的开播时刻和区间。
/// - 暂停不发新读数(暂停那一帧还是最后一份播放中的读数):停住的位置按暂停信号到达的时刻从这段的表推,落不进那份读数之后
///   可能走到的范围(暂停着跳转)时取那一秒的中点;跳转是 Lyrimuse 自己发的就停在目标上(`noteOwnSeek`)。恢复那一拍它先把暂停前那份原样再报一次(在放翻成真、时刻还是旧的):这一份不开新段,从停住的位置
///   接着走,等带新时刻的那份到了再开段。
///
/// 误差上限约 ±0.35 秒:VLC 自己的 `time` 只在输入线程醒来时更新,读数跟出声的关系每段不同,界面、脚本、网页接口用的也都是它,
/// 没有更准的来源。实测与取值见 02 章决策 336。
public enum VLCPlayhead {
    public static let bundleID = PlaybackPlayer.vlc.bundleIdentifier

    /// 两份读数的区间差这么多以内也算接得上(时间戳的抖动)。
    public static let joinSlackSecs: Double = 0.05
    /// 文件名那一帧之后,标签那份在这么久以内来算同一次开播。
    public static let carriedStartSecs: TimeInterval = 1.5
    /// 区间窄到这么宽以内,读数标成准的(`MediaControlSnapshot.positionIsPrecise`)。
    public static let preciseWidthSecs: Double = 0.6
    /// 0 秒读数框出的上界往后放宽这么多(它可能在钟走起来之前就发了)。
    public static let zeroAnchorSlackSecs: Double = 0.3
    /// 位置整体提前这么多秒。
    public static let leadSecs: Double = 0.05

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
        case start, resume, seek, rate, joined
    }

    /// 这块表此刻的状态。在走时位置 = (现在 − 起点) × `rate`,起点在 (`lo`, `hi`] 里;停着时是 `pausedPosition`。
    public struct Clock: Equatable, Sendable {
        public var anchor: Anchor
        public var kind: Kind
        public var rate: Double
        public var lo: Date
        public var hi: Date
        /// 开播那一段第一份读数的时刻。
        public var startAt: Date?
        /// 改速那一段接上的起点(改速前那段推到这一刻的位置换算来的)。
        public var prior: Date?
        /// 这一段收了几份读数;0 = 恢复那一拍从停住的位置接着走的那一段,还没收到带新时刻的读数。
        public var anchors: Int
        public var playing: Bool
        public var pausedPosition: Double?
        /// 停着时 Lyrimuse 自己发的跳转的目标,恢复播放就作废。
        public var soughtPosition: Double?
        /// 这一首的歌名是带扩展名的文件名、没有歌手(VLC 还没读标签,或者文件没写标签)。
        public var fileNameTitle: Bool

        public init(anchor: Anchor, kind: Kind, rate: Double, lo: Date, hi: Date, startAt: Date? = nil, prior: Date? = nil,
                    anchors: Int = 1, playing: Bool, pausedPosition: Double? = nil, fileNameTitle: Bool = false) {
            self.anchor = anchor
            self.kind = kind
            self.rate = rate
            self.lo = lo
            self.hi = hi
            self.startAt = startAt
            self.prior = prior
            self.anchors = anchors
            self.playing = playing
            self.pausedPosition = pausedPosition
            self.fileNameTitle = fileNameTitle
        }
    }

    /// 一份读数框出来的起点区间。0 秒读数的上界放宽 `zeroAnchorSlackSecs`。纯函数,selftest 覆盖。
    public static func interval(_ anchor: Anchor) -> (lo: Date, hi: Date) {
        let rate = anchor.rate > 0 ? anchor.rate : 1
        let hi = anchor.elapsed < 1 ? anchor.at.addingTimeInterval(zeroAnchorSlackSecs) : anchor.at.addingTimeInterval(-anchor.elapsed / rate)
        return (anchor.at.addingTimeInterval(-(anchor.elapsed + 1) / rate), hi)
    }

    /// 这一段采用的起点。纯函数,selftest 覆盖。
    public static func start(_ clock: Clock) -> Date {
        let mid = clock.lo.addingTimeInterval(clock.hi.timeIntervalSince(clock.lo) / 2)
        if let prior = clock.prior { return min(max(prior, clock.lo), clock.hi) }
        guard clock.kind == .start, let startAt = clock.startAt else { return mid }
        let guess = startAt.addingTimeInterval(mid.timeIntervalSince(startAt) / 2)
        return min(max(guess, clock.lo), clock.hi)
    }

    /// 此刻的位置(含 `leadSecs`)。纯函数,selftest 覆盖。
    public static func position(_ clock: Clock, now: Date) -> Double {
        guard clock.playing else { return clock.pausedPosition ?? clock.anchor.elapsed }
        return max(0, now.timeIntervalSince(start(clock)) * clock.rate + leadSecs)
    }

    /// 区间够窄、可以当准的读数。纯函数,selftest 覆盖。
    public static func isPrecise(_ clock: Clock) -> Bool {
        clock.playing && clock.anchors >= 2 && clock.hi.timeIntervalSince(clock.lo) <= preciseWidthSecs
    }

    /// 歌名是不是 VLC 没读标签时报的那种:带媒体扩展名的文件名、没有歌手。纯函数,selftest 覆盖。
    public static func isFileNameTitle(title: String?, artist: String?) -> Bool {
        guard let title, (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return VLCPlayerInfo.mediaExtension(of: title) != nil
    }

    /// 两份读数是不是同一份:时刻按 `MediaControlMicros.sameInstant` 比(单问那份是原始浮点),别的逐项相等。纯函数,selftest 覆盖。
    public static func sameReading(_ a: Anchor, _ b: Anchor) -> Bool {
        a.track == b.track && a.elapsed == b.elapsed && a.playing == b.playing && a.rate == b.rate
            && MediaControlMicros.sameInstant(a.at, b.at)
    }

    /// 来了一份读数之后的表。`pauseAt` 是最近一次暂停信号到达的时刻。纯函数,selftest 覆盖。
    public static func advance(_ previous: Clock?, anchor: Anchor, fileNameTitle: Bool = false, pauseAt: Date? = nil,
                               now: Date) -> Clock {
        guard var clock = previous, clock.anchor.track == anchor.track else {
            return fresh(anchor, fileNameTitle: fileNameTitle, previous: previous)
        }
        if sameReading(anchor, clock.anchor) { return clock }
        if anchor.playing, !clock.playing, anchor.elapsed == clock.anchor.elapsed,
           MediaControlMicros.sameInstant(anchor.at, clock.anchor.at) {
            // 恢复那一拍原样重报的暂停前那份:从停住的位置接着走。
            let paused = clock.pausedPosition ?? clock.anchor.elapsed
            let rate = anchor.rate
            let start = now.addingTimeInterval(-(paused - leadSecs) / rate)
            return Clock(anchor: anchor, kind: .resume, rate: rate, lo: start, hi: start, anchors: 0, playing: true,
                         fileNameTitle: clock.fileNameTitle)
        }
        guard anchor.playing else {
            if clock.playing {
                let stoppedAt = pauseAt.flatMap { $0 >= clock.anchor.at && $0 <= now ? $0 : nil } ?? now
                clock.pausedPosition = pausedPosition(
                    estimated: position(clock, now: stoppedAt), reported: anchor.elapsed,
                    sinceReading: max(0, stoppedAt.timeIntervalSince(anchor.at)) * clock.rate)
                clock.playing = false
            } else if anchor.elapsed != clock.anchor.elapsed {
                // 暂停着跳转:新的整秒,不知道小数。落在自己发的目标那一秒里就是目标,否则取中点。
                clock.pausedPosition = pausedPosition(estimated: clock.soughtPosition, reported: anchor.elapsed)
            }
            clock.anchor = anchor
            return clock
        }
        let span = interval(anchor)
        if clock.playing, clock.anchors > 0, abs(clock.rate - anchor.rate) < 0.001,
           span.lo.timeIntervalSince(clock.hi) < joinSlackSecs, clock.lo.timeIntervalSince(span.hi) < joinSlackSecs {
            var lo = max(clock.lo, span.lo), hi = min(clock.hi, span.hi)
            if lo > hi {
                let mid = hi.addingTimeInterval(lo.timeIntervalSince(hi) / 2)
                lo = mid
                hi = mid
            }
            clock.lo = lo
            clock.hi = hi
            clock.anchors += 1
            clock.anchor = anchor
            return clock
        }
        let kind: Kind
        if !clock.playing || clock.anchors == 0 {
            kind = .resume
        } else if abs(clock.rate - anchor.rate) >= 0.001 {
            kind = .rate
        } else if anchor.elapsed < 1, position(clock, now: anchor.at) > 2 {
            kind = .start
        } else {
            kind = .seek
        }
        let prior = kind == .rate
            ? anchor.at.addingTimeInterval(-(position(clock, now: anchor.at) - leadSecs) / anchor.rate) : nil
        return Clock(anchor: anchor, kind: kind, rate: anchor.rate, lo: span.lo, hi: span.hi,
                     startAt: kind == .start ? anchor.at : nil, prior: prior, playing: true, fileNameTitle: clock.fileNameTitle)
    }

    /// 停着时 Lyrimuse 自己发了跳转:停住的位置当场换成目标。目标落在原来那一秒里时它报的整秒不变,等读数等不到。在走的表不动。
    /// 纯函数,selftest 覆盖。
    public static func sought(_ clock: Clock, to seconds: Double) -> Clock {
        guard !clock.playing else { return clock }
        var clock = clock
        clock.pausedPosition = seconds
        clock.soughtPosition = seconds
        return clock
    }

    /// 停住的位置:暂停帧的整秒是最后一份播放中的读数,推出来的落在它之后可能走到的范围里(那一秒加上读数之后又走的 `sinceReading`)
    /// 就用推的,否则取那一秒的中点。纯函数,selftest 覆盖。
    public static func pausedPosition(estimated: Double?, reported: Double, sinceReading: Double = 0) -> Double {
        if let estimated, estimated >= reported - joinSlackSecs, estimated < reported + 1 + sinceReading + joinSlackSecs {
            return estimated
        }
        return reported < 1 ? reported : reported + 0.5
    }

    /// 换了一首(或第一次见到)时的表。前一首是 VLC 还没读标签的那一帧、刚开播不久的,算同一次开播。
    static func fresh(_ anchor: Anchor, fileNameTitle: Bool, previous: Clock?) -> Clock {
        let span = interval(anchor)
        guard anchor.playing else {
            return Clock(anchor: anchor, kind: .joined, rate: anchor.rate, lo: span.lo, hi: span.hi, playing: false,
                         pausedPosition: pausedPosition(estimated: nil, reported: anchor.elapsed), fileNameTitle: fileNameTitle)
        }
        guard anchor.elapsed < 1 else {
            return Clock(anchor: anchor, kind: .joined, rate: anchor.rate, lo: span.lo, hi: span.hi, playing: true,
                         fileNameTitle: fileNameTitle)
        }
        if let previous, previous.fileNameTitle, !fileNameTitle, previous.playing, previous.kind == .start,
           let startAt = previous.startAt, anchor.at.timeIntervalSince(startAt) < carriedStartSecs,
           abs(previous.rate - anchor.rate) < 0.001,
           span.lo.timeIntervalSince(previous.hi) < joinSlackSecs, previous.lo.timeIntervalSince(span.hi) < joinSlackSecs {
            return Clock(anchor: anchor, kind: .start, rate: anchor.rate, lo: max(previous.lo, span.lo),
                         hi: min(previous.hi, span.hi), startAt: startAt, anchors: previous.anchors + 1, playing: true)
        }
        return Clock(anchor: anchor, kind: .start, rate: anchor.rate, lo: span.lo, hi: span.hi, startAt: anchor.at,
                     playing: true, fileNameTitle: fileNameTitle)
    }

    /// 读数。
    public struct Reading: Equatable, Sendable {
        public var position: Double
        public var precise: Bool
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "vlc")
    private static let state = OSAllocatedUnfairLock<Clock?>(initialState: nil)

    /// 收一份读数,交回此刻的位置。主路径的轮询、事件流每一行、焦点被占时的单问都走这里(同一份读数只算一次)。
    @discardableResult
    public static func reading(track: String, title: String?, artist: String?, playing: Bool, rate: Double?,
                               anchorElapsed: Double?, anchorAt: Date?, pauseAt: Date?, now: Date = Date()) -> Reading? {
        guard let anchorElapsed, let anchorAt else { return nil }
        let rate = rate.map { $0 > 0 ? $0 : 1 } ?? 1
        let anchor = Anchor(track: track, elapsed: anchorElapsed, at: anchorAt, playing: playing, rate: rate)
        let fileName = isFileNameTitle(title: title, artist: artist)
        let (clock, previous) = state.withLock { s -> (Clock, Clock?) in
            let before = s
            s = advance(s, anchor: anchor, fileNameTitle: fileName, pauseAt: pauseAt, now: now)
            return (s!, before)
        }
        if clock.kind != previous?.kind || clock.anchor.track != previous?.anchor.track || clock.playing != previous?.playing
            || (clock.anchors == 1 && previous?.anchors != 1) {
            logger.notice("vlc clock: \(clock.kind.rawValue, privacy: .public) anchor \(anchorElapsed, format: .fixed(precision: 0)) playing \(clock.playing, privacy: .public) → \(position(clock, now: now), format: .fixed(precision: 3)), width \(clock.hi.timeIntervalSince(clock.lo), format: .fixed(precision: 3)), anchors \(clock.anchors)")
        }
        return Reading(position: position(clock, now: now), precise: isPrecise(clock))
    }

    /// 事件流的一行(合并后的状态):是 VLC 的、带位置的就收进表里。播放中的读数每 0.56~1.7 秒一份,轮询不一定每份都读到。
    public static func observe(merged: [String: Any], arrivedAt: Date, pausedAtArrival: Bool) {
        guard merged["bundleIdentifier"] as? String == bundleID,
              let elapsed = (merged["elapsedTime"] as? NSNumber)?.doubleValue,
              let at = MediaControlClient.parseTimestamp(merged["timestamp"] as? String) else { return }
        let title = merged["title"] as? String, artist = merged["artist"] as? String
        reading(track: MediaControlSnapshot.trackKey(artist: artist, title: title), title: title, artist: artist,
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
