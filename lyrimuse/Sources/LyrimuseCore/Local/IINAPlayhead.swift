import ApplicationServices
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// IINA 的位置。它报给系统的锚点取的是界面定时器缓存的位置,不是当场读 mpv 的:
///
/// - 暂停、恢复、跳转那几份准(差 0.02 秒以内),原样用;
/// - 开播(点播、自然连播、上一首 / 下一首、重开文件接着上次的位置)那份比出声晚 0.13~0.5 秒,每次不同;
/// - 之后常把同一个(已经旧了的)位置配上新的时刻再报一次(都在开播后 0.6~0.7 秒):一段开头 `staleWindowSecs` 以内、
///   报的位置比这块表推的小、差在 `staleSlackSecs` 以内,按旧值不采信,表照走;过了开头往回差的照跳转算;
///   冷启动开第一个文件时开播那份见到时已旧 1~2 秒,重报跟着晚:窗口从见到开播那份的那一刻算,容差加上它晚到的那截(`arrivedAt`);
///   两份挤在同一拍到、轮询只读到重报那份时,按事件流见过的开播那份起表(`earlierStart`);
/// - 改速那一份的位置也是旧的,差到约 0.3 秒:接着这块表推到那一刻的位置,速率换成它报的;
/// - 换文件时新文件的第一份锚点可能还带着上一个文件的位置(约 0.55 秒后才来新文件自己的那份):不是开头、跟上一个文件这块表推的
///   差在 `carriedSlackSecs` 以内的按住(`Kind.carried`,`holdsCarriedPosition` 为真时调用方按在加载留住上一首),等新的一份,
///   最多按住 `carriedHoldSecs`。见 02 章决策 334。
///
/// 所以开播、改速之后在后台读它窗口里的进度滑块(值是百分比,音乐模式下界面定时器每 0.1 秒刷一次):每 20 毫秒读一次,读到值往前跳了一格,
/// 那一刻(前后两次读的中点)的位置 = 值 × 时长 / 100 + `sliderLagSecs`。滑块只会比出声晚、不会早(它显示的是定时器读到的 mpv 位置,
/// 刚换文件时主线程忙,界面晚零点几秒才刷新),所以同一段里校准过之后只往前纠,每段开头隔 `followUpSecs` 连读 `quickCalibrations` 次,
/// 之后每过 `recheckSecs` 再读一次(没有界面在用位置时不读,`PlayheadSliderAudience`)。滑块读不到(没授辅助功能、
/// `SourceKnockout` 关了 `iina-slider`、不在音乐模式时界面定时器停着、滑块不动)时,开播锚点补 `startLagSecs`,别的照锚点走。
/// 见 02 章决策 315。
public enum IINAPlayhead {
    public static let bundleID = PlaybackPlayer.iina.bundleIdentifier

    /// 系统那份的一个原始锚点。
    public struct Anchor: Equatable, Sendable {
        public var track: String
        public var elapsed: Double
        public var at: Date
        public var playing: Bool
        /// 它报的速率(暂停报 0)。
        public var rate: Double

        public init(track: String, elapsed: Double, at: Date, playing: Bool, rate: Double) {
            self.track = track
            self.elapsed = elapsed
            self.at = at
            self.playing = playing
            self.rate = rate
        }
    }

    /// 这一段是怎么来的。`observed`:第一次见到时锚点已经旧了(不是刚开播),照原样用。`carried`:新文件的锚点带着上一个文件的位置,
    /// 按住不用;`base` / `baseAt` / `rate` 接着上一个文件那块表,好认它接着来的重报。
    public enum Kind: String, Sendable {
        case start, resume, seek, rate, paused, observed, carried
    }

    /// 事件流见过的一份锚点:锚点时刻和最早见到的那一刻。
    public struct Sighting: Equatable, Sendable {
        public var at: Date
        public var seenAt: Date

        public init(at: Date, seenAt: Date) {
            self.at = at
            self.seenAt = seenAt
        }
    }

    /// 滑块跳格:跳到的位置(秒)和那一刻。
    public struct Tick: Equatable, Sendable {
        public var value: Double
        public var at: Date

        public init(value: Double, at: Date) {
            self.value = value
            self.at = at
        }
    }

    /// 这块表此刻的状态。在走时位置 = `base` + (现在 − `baseAt`) × `rate`;暂停着报锚点的位置。
    public struct Clock: Equatable, Sendable {
        public var anchor: Anchor
        public var kind: Kind
        public var base: Double
        public var baseAt: Date
        public var rate: Double
        /// `base` 是滑块校准过的。
        public var precise: Bool
        /// 到这一刻该读滑块;nil = 这一段不读(暂停着)。
        public var sampleAt: Date?
        /// 这一段读到过几次跳格。
        public var calibrations: Int
        /// 这一段从哪份锚点起的(它的时刻)。重报换掉 `anchor` 不换段,读滑块的结果按段认,不按锚点认。
        public var segmentAt: Date
        /// 开播那一段第一份锚点是哪一刻见到的(别的段跟 `segmentAt` 相同)。判旧位置重报的窗口从这一刻算,容差加上比 `segmentAt`
        /// 晚的那截。见 02 章决策 335。
        public var arrivedAt: Date

        public init(anchor: Anchor, kind: Kind, base: Double, baseAt: Date, rate: Double = 1, precise: Bool = false,
                    sampleAt: Date? = nil, calibrations: Int = 0, segmentAt: Date? = nil, arrivedAt: Date? = nil) {
            self.segmentAt = segmentAt ?? anchor.at
            self.arrivedAt = arrivedAt ?? segmentAt ?? anchor.at
            self.anchor = anchor
            self.kind = kind
            self.base = base
            self.baseAt = baseAt
            self.rate = rate
            self.precise = precise
            self.sampleAt = sampleAt
            self.calibrations = calibrations
        }
    }

    /// 滑块读不到时开播锚点补的量:开播那份比出声晚 −0.1~0.8 秒、随它主线程忙不忙变,取中位(02 章决策 315)。
    public static let startLagSecs: Double = 0.45
    /// 滑块跳格那一刻比出声落后的量。
    public static let sliderLagSecs: Double = 0.04
    /// 在放时隔多久再读一次滑块。
    public static let recheckSecs: TimeInterval = 5
    /// 每段开头连读几次、隔多久:刚换文件那一两下滑块常晚零点几秒。
    public static let quickCalibrations = 3
    public static let followUpSecs: TimeInterval = 0.5
    /// 开播、改速之后还没校准上(滑块没跳)时隔多久再试;过了 `retryWindowSecs` 按 `recheckSecs` 慢下来。
    public static let retrySecs: TimeInterval = 0.5
    static let retryWindowSecs: TimeInterval = 3
    /// 校准出的位置离按这块表推的差出这么多就不采信(读到的不是这一段的滑块,比如另一扇也在放的播放器窗口)。真校准的差
    /// 不到 0.6 秒(开播晚 0.13~0.8 秒、补了 `startLagSecs`;跳转、循环回到开头晚 0.35 秒以内),别放宽到会吃进别的窗口的读数。
    /// 见 02 章决策 317。
    static let calibrationSlackSecs: Double = 1
    /// 同一份锚点:时刻差在这以内(按 bundle id 单问到的那份跟主路径读到的差几毫秒)。
    static let anchorJitterSecs: TimeInterval = 0.05
    /// 同一首在放时来的新锚点离这块表推的位置差在这以内,是重报(曲目信息、封面变了它也发),不是跳转。
    static let republishSlackSecs: Double = 0.3
    /// 一段开头这么久以内来的新锚点比这块表推的小、差在 `staleSlackSecs` 以内,是把旧位置配上新时刻的重报,不采信。开播那一段的开头从
    /// 见到第一份锚点那一刻算,容差再加上它晚到的那截(`Clock.arrivedAt`)。
    static let staleSlackSecs: Double = 1.5
    static let staleWindowSecs: TimeInterval = 2
    /// 锚点第一次见到时已经旧过这么久,就不是刚开播的那份,不补开播的量。
    static let freshSecs: TimeInterval = 3
    /// 开播那份见到时旧过这么久算晚到(冷启动交给它一串文件时旧 0.7~1.7 秒,热启动 0.1~0.15 秒)。
    static let lateArrivalSecs: TimeInterval = 0.5
    /// 重新载入同一个文件(列表循环回到开头、单曲循环)那份锚点:位置在这以内才按开播算。
    static let reloadStartSecs: Double = 1
    /// 过渡帧比重新载入后那份锚点早到 0.53~0.65 秒,往前看这么久。
    static let reloadLookbackSecs: TimeInterval = 2
    /// 新文件的锚点离上一个文件这块表推的位置差在这以内,是带过来的旧位置。
    public static let carriedSlackSecs: Double = 1.5
    /// 带着旧位置的锚点最多按住这么久(从第一份算),之后照原样用。新文件自己那份在它之后 0.6 秒左右到。
    public static let carriedHoldSecs: TimeInterval = 2

    // MARK: 纯函数

    /// 两份锚点是不是同一份。纯函数,selftest 覆盖。
    public static func sameAnchor(_ a: Anchor, _ b: Anchor) -> Bool {
        a.track == b.track && MediaControlMicros.sameSeconds(a.elapsed, b.elapsed) && a.playing == b.playing && a.rate == b.rate
            && abs(a.at.timeIntervalSince(b.at)) <= anchorJitterSecs
    }

    /// 来了一份锚点之后的表。同一份锚点原样交回。`afterReload`:这份锚点之前刚见过换文件的过渡帧(`IINAPlayerInfo.sawVideoFrame`),
    /// 同一首从开头起的那份是重新载入(列表循环回到开头),跟开播一样晚,按开播补量、读滑块,别当跳转原样用。`startAt`:开播时按
    /// 这一刻起表(`earlierStart` 找到的开播那份),记着的锚点仍是这一份。纯函数,selftest 覆盖。
    public static func advance(_ clock: Clock?, anchor: Anchor, now: Date, afterReload: Bool = false, startAt: Date? = nil) -> Clock {
        if let clock, sameAnchor(clock.anchor, anchor) || carriesPreviousPosition(clock, anchor: anchor) {
            if clock.kind == .carried, now.timeIntervalSince(clock.segmentAt) >= carriedHoldSecs {
                return carriedExpired(anchor: anchor, now: now)
            }
            if sameAnchor(clock.anchor, anchor) { return clock }
            return Clock(anchor: anchor, kind: .carried, base: continued(clock, at: anchor.at), baseAt: anchor.at,
                         rate: clock.kind == .carried || clock.anchor.playing ? clock.rate : 0,
                         segmentAt: clock.kind == .carried ? clock.segmentAt : anchor.at)
        }
        let same = clock?.anchor.track == anchor.track && clock?.kind != .carried ? clock : nil
        guard anchor.playing else {
            return Clock(anchor: anchor, kind: .paused, base: anchor.elapsed, baseAt: anchor.at, rate: same?.rate ?? 1)
        }
        let rate = anchor.rate > 0 ? anchor.rate : 1
        if let same, same.anchor.playing {
            let predicted = position(same, now: anchor.at)
            let delta = anchor.elapsed - predicted
            let late = max(0, same.arrivedAt.timeIntervalSince(same.segmentAt))
            let stale = delta < 0 && -delta <= staleSlackSecs + late && anchor.at.timeIntervalSince(same.arrivedAt) < staleWindowSecs
            let rateChange = rate != same.rate && abs(delta) <= staleSlackSecs
            if abs(delta) <= republishSlackSecs || stale || rateChange {
                var out = same
                out.anchor = anchor
                if rate != same.rate {
                    out.kind = .rate
                    out.base = predicted
                    out.baseAt = anchor.at
                    out.rate = rate
                    out.precise = false
                    out.sampleAt = now
                    out.calibrations = 0
                    out.segmentAt = anchor.at
                    out.arrivedAt = anchor.at
                }
                return out
            }
            if afterReload, anchor.elapsed < reloadStartSecs {
                return Clock(anchor: anchor, kind: .start, base: anchor.elapsed + startLagSecs * rate, baseAt: anchor.at, rate: rate,
                             sampleAt: now, arrivedAt: now)
            }
            return Clock(anchor: anchor, kind: .seek, base: anchor.elapsed, baseAt: anchor.at, rate: rate, sampleAt: now)
        }
        if let same, !same.anchor.playing {
            return Clock(anchor: anchor, kind: .resume, base: anchor.elapsed, baseAt: anchor.at, rate: rate, sampleAt: now)
        }
        guard now.timeIntervalSince(anchor.at) < freshSecs else {
            return Clock(anchor: anchor, kind: .observed, base: anchor.elapsed, baseAt: anchor.at, rate: rate, sampleAt: now)
        }
        let from = startAt.map { min($0, anchor.at) } ?? anchor.at
        return Clock(anchor: anchor, kind: .start, base: anchor.elapsed + startLagSecs * rate, baseAt: from, rate: rate,
                     sampleAt: now, segmentAt: from, arrivedAt: now)
    }

    /// 冷启动时开播那份 0 秒锚点和它的重报常挤在同一拍到,轮询只读到后一份,按它起表整段落后 1~2 秒。这一份是在放的 0 秒锚点时,
    /// 找事件流见过的同一首更早的 0 秒锚点:比这一份早、离现在不过 `freshSecs`,见到时已旧 `lateArrivalSecs` 以上(冷启动那种晚到),
    /// 取最早的一份。纯函数,selftest 覆盖。见 02 章决策 335。
    public static func earlierStart(_ sightings: [Sighting], anchor: Anchor, now: Date) -> Date? {
        guard anchor.playing, anchor.elapsed == 0 else { return nil }
        return sightings.filter { s in
            s.at < anchor.at.addingTimeInterval(-anchorJitterSecs) && now.timeIntervalSince(s.at) < freshSecs
                && s.seenAt.timeIntervalSince(s.at) >= lateArrivalSecs
        }.map(\.at).min()
    }

    /// 这份锚点是不是新文件带着上一个文件的位置:上一块表是别的文件的(或已经按住着这个文件),报的不在开头,跟那块表接着推到
    /// 这一刻的位置差在 `carriedSlackSecs` 以内。纯函数,selftest 覆盖。
    public static func carriesPreviousPosition(_ clock: Clock, anchor: Anchor) -> Bool {
        let fromPrevious = clock.kind == .carried ? clock.anchor.track == anchor.track : clock.anchor.track != anchor.track
        guard fromPrevious, anchor.elapsed >= reloadStartSecs else { return false }
        return abs(anchor.elapsed - continued(clock, at: anchor.at)) <= carriedSlackSecs
    }

    /// 上一个文件那块表接着推到 `at` 的位置(暂停着停在它报的位置)。
    static func continued(_ clock: Clock, at: Date) -> Double {
        clock.kind == .carried || clock.anchor.playing ? clock.base + at.timeIntervalSince(clock.baseAt) * clock.rate : clock.anchor.elapsed
    }

    /// 按满 `carriedHoldSecs` 还没等来新的一份:照原样用这份锚点。
    static func carriedExpired(anchor: Anchor, now: Date) -> Clock {
        guard anchor.playing else { return Clock(anchor: anchor, kind: .paused, base: anchor.elapsed, baseAt: anchor.at) }
        return Clock(anchor: anchor, kind: .observed, base: anchor.elapsed, baseAt: anchor.at, rate: anchor.rate > 0 ? anchor.rate : 1,
                     sampleAt: now)
    }

    /// 此刻的位置。纯函数,selftest 覆盖。
    public static func position(_ clock: Clock, now: Date) -> Double {
        guard clock.anchor.playing else { return clock.anchor.elapsed }
        return max(0, clock.base + now.timeIntervalSince(clock.baseAt) * clock.rate)
    }

    /// 这一拍该不该去读滑块。`away`:没有界面在用位置,只做一段开头那 `quickCalibrations` 次校准、不复查;排着的时刻留着,
    /// 一有人用就读。纯函数,selftest 覆盖。
    public static func wantsSlider(_ clock: Clock, now: Date, away: Bool = false) -> Bool {
        guard clock.anchor.playing, let at = clock.sampleAt, now >= at else { return false }
        return !away || !(clock.calibrations >= quickCalibrations || now.timeIntervalSince(clock.arrivedAt) >= PlayheadSliderAudience.settleSecs)
    }

    /// 滑块在 `tick.at` 跳到 `tick.value` 之后的表。离这块表推的位置太远的不采信,只排下一次读;这一段已经校准过的只往前纠
    /// (滑块只会晚)。纯函数,selftest 覆盖。
    public static func calibrated(_ clock: Clock, tick: Tick) -> Clock {
        var out = clock
        guard clock.anchor.playing else { return out }
        let predicted = position(clock, now: tick.at)
        let measured = tick.value + sliderLagSecs * clock.rate
        guard abs(measured - predicted) <= calibrationSlackSecs else {
            out.sampleAt = tick.at.addingTimeInterval(recheckSecs)
            return out
        }
        out.calibrations = clock.calibrations + 1
        out.sampleAt = tick.at.addingTimeInterval(out.calibrations < quickCalibrations ? followUpSecs : recheckSecs)
        out.base = clock.precise ? max(predicted, measured) : measured
        out.baseAt = tick.at
        out.precise = true
        return out
    }

    /// 滑块这一下变化算不算定时器往前走的一格:往前、一格不到 `maxTickSecs`(换文件那一下从上一首的值跳回 0 附近,不算)。
    /// 纯函数,selftest 覆盖。
    public static func isForwardTick(before: Double, after: Double, duration: Double) -> Bool {
        let step = seconds(percent: after - before, duration: duration)
        return step > 0 && step <= maxTickSecs
    }

    /// 一格最多走多少秒(界面定时器 0.1 秒一格,倍速 4 倍以内)。
    static let maxTickSecs: Double = 1

    /// 读了一轮没见到跳格:还没校准上的开播、改速那一段在 `retryWindowSecs` 以内隔 `retrySecs` 再试,别的隔 `recheckSecs`。
    /// 纯函数,selftest 覆盖。
    public static func missed(_ clock: Clock, found: Bool, now: Date) -> Clock {
        var out = clock
        guard clock.anchor.playing else { return out }
        let early = found && !clock.precise && now.timeIntervalSince(clock.baseAt) < retryWindowSecs
        out.sampleAt = now.addingTimeInterval(early ? retrySecs : recheckSecs)
        return out
    }

    /// 排着的补查到点之后:滑块还在读就隔 `followUp` 再查,读完了就不排。纯函数,selftest 覆盖。
    public static func pendingCheck(_ due: Date?, sampling: Bool, now: Date) -> Date? {
        guard let due, due <= now else { return due }
        return sampling ? now.addingTimeInterval(PositionSlider.followUp) : nil
    }

    /// 每段开头那几次快速复查排在哪一刻:要轮询按时来一拍,不然要等常规轮询(放着时 1~2 秒一拍)才读下一次。之后的慢复查不催。
    /// 纯函数,selftest 覆盖。
    public static func quickRecheckDue(_ clock: Clock, now: Date) -> Date? {
        guard clock.anchor.playing, clock.calibrations > 0, clock.calibrations < quickCalibrations,
              let at = clock.sampleAt, at > now else { return nil }
        return at
    }

    /// 开读滑块时排的第一次补查。
    public static func firstCheck(now: Date) -> Date { now.addingTimeInterval(PositionSlider.firstCheck) }

    /// 认进度滑块的值域(`PositionSlider` 那份),给 selftest 用。
    public static func isPercentSlider(min: Double?, max: Double?) -> Bool {
        PositionSlider.isPercentSlider(min: min, max: max)
    }

    /// 滑块的值(百分比)换成秒。纯函数,selftest 覆盖。
    public static func seconds(percent: Double, duration: Double) -> Double { percent * duration / 100 }

    // MARK: 轮询线程上用的

    /// 这一拍交给快照的位置和速率;`precise` 时位置是滑块量准的,`dueBy` 是滑块读完该补查一次的时刻。
    public struct Reading: Equatable, Sendable {
        public var position: Double
        public var rate: Double
        public var precise: Bool
        public var dueBy: Date?
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "iina")
    private static let state = OSAllocatedUnfairLock<Clock?>(initialState: nil)
    private static let sampling = OSAllocatedUnfairLock<Bool>(initialState: false)
    private static let calibrationDue = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private static let queue = DispatchQueue(label: "lyrimuse.iina.position-slider", qos: .userInitiated)

    /// 这块表此刻按住着 `track` 这份带着上一个文件位置的锚点(`Kind.carried`):调用方按在加载留住上一首。
    public static func holdsCarriedPosition(bundleID: String?, track: String) -> Bool {
        guard bundleID == Self.bundleID else { return false }
        return state.withLock { $0?.kind == .carried && $0?.anchor.track == track }
    }

    /// 系统那份这一拍的原始锚点 → 这块表给的位置。主路径与焦点回退都走这里。没有锚点为 nil(调用方照用系统那份)。
    public static func reading(track: String, playing: Bool, rate: Double?, anchorElapsed: Double?, anchorAt: Date?,
                               duration: Double?, pid: Int?, now: Date = Date()) -> Reading? {
        guard let anchorElapsed, let anchorAt else { return nil }
        let anchor = Anchor(track: track, elapsed: anchorElapsed, at: anchorAt, playing: playing, rate: rate ?? (playing ? 1 : 0))
        let reload = IINAPlayerInfo.sawVideoFrame(since: anchorAt.addingTimeInterval(-reloadLookbackSecs), now: now)
        let newTrack = state.withLock { $0?.anchor.track != track }
        let startAt = newTrack ? earlierStart(MediaControlClient.zeroAnchorSightings(trackKey: track), anchor: anchor, now: now) : nil
        let (clock, changed) = state.withLock { s -> (Clock, Bool) in
            let next = advance(s, anchor: anchor, now: now, afterReload: reload, startAt: startAt)
            defer { s = next }
            return (next, next.kind != s?.kind || next.base != s?.base || next.baseAt != s?.baseAt
                        || next.anchor.playing != s?.anchor.playing || next.rate != s?.rate)
        }
        if changed, let startAt, clock.kind == .start, clock.segmentAt == startAt {
            logger.notice("iina clock: start from the earlier 0 s anchor seen \(anchorAt.timeIntervalSince(startAt), format: .fixed(precision: 3)) s before this one")
        }
        if changed {
            logger.notice("iina clock: \(clock.kind.rawValue, privacy: .public) anchor \(anchorElapsed, format: .fixed(precision: 3)) → \(position(clock, now: now), format: .fixed(precision: 3)), rate \(clock.rate, format: .fixed(precision: 2)), precise \(clock.precise, privacy: .public)")
        }
        if wantsSlider(clock, now: now, away: PlayheadSliderAudience.isAway) {
            if let pid, let duration, duration > 0, duration < MediaControlSnapshot.endlessDurationSecs,
               startSampling(track: clock.anchor.track, segmentAt: clock.segmentAt, pid: pid_t(pid), duration: duration) {
                calibrationDue.withLock { due in
                    if due.map({ $0 <= now }) ?? true { due = firstCheck(now: now) }
                }
            } else {
                state.withLock { s in if let c = s, c.segmentAt == clock.segmentAt { s?.sampleAt = nil } }
            }
        }
        let busy = sampling.withLock { $0 }
        let pending = calibrationDue.withLock { due -> Date? in
            due = pendingCheck(due, sampling: busy, now: now)
            return due
        }
        let latest = state.withLock { $0 } ?? clock
        let dueBy = [pending, quickRecheckDue(latest, now: now)].compactMap { $0 }.min()
        return Reading(position: position(clock, now: now), rate: clock.anchor.playing ? clock.rate : 0,
                       precise: clock.precise && clock.anchor.playing, dueBy: dueBy)
    }

    /// 在后台读一轮滑块,读到跳格就校准同一段的表。读不了(没权限、关掉了这条)返回 false;已经在读返回 true。
    private static func startSampling(track: String, segmentAt: Date, pid: pid_t, duration: Double) -> Bool {
        guard !SourceKnockout.isOut(.iinaSlider), AXIsProcessTrusted() else { return false }
        guard sampling.withLock({ busy -> Bool in
            if busy { return false }
            busy = true
            return true
        }) else { return true }
        queue.async {
            PlayheadSliderAudience.noteRead("iina")
            let read = PositionSlider.nextTick(pid: pid, duration: duration)
            defer { sampling.withLock { $0 = false } }
            let result = state.withLock { s -> (before: Clock, after: Clock)? in
                guard let current = s, current.anchor.track == track, current.segmentAt == segmentAt else { return nil }
                let next = read.tick.map { calibrated(current, tick: $0) } ?? missed(current, found: read.found, now: Date())
                s = next
                return (current, next)
            }
            guard let result else {
                logger.notice("iina slider: the segment changed while reading, result dropped")
                return
            }
            if let tick = read.tick {
                let predicted = position(result.before, now: tick.at)
                if !result.before.precise || abs(tick.value + sliderLagSecs * result.before.rate - predicted) > 0.05 {
                    logger.notice("iina slider: \(result.before.kind.rawValue, privacy: .public) #\(result.after.calibrations, privacy: .public) ticked to \(tick.value, format: .fixed(precision: 3)), predicted \(predicted, format: .fixed(precision: 3)) → \(position(result.after, now: tick.at), format: .fixed(precision: 3)), adopted \(result.after.precise && result.after.baseAt == tick.at, privacy: .public)")
                }
            } else if !result.before.precise {
                logger.notice("iina slider: no tick for the \(result.before.kind.rawValue, privacy: .public) anchor, slider found \(read.found, privacy: .public)")
            }
        }
        return true
    }

    /// 回放测试用:清空这块表。
    public static func reset() {
        state.withLock { $0 = nil }
        calibrationDue.withLock { $0 = nil }
    }

    // MARK: 界面滑块

    /// IINA 窗口里的进度滑块(`AXSlider`,最小 0、最大 100,值是带小数的百分比,没有描述)。音乐模式的小窗和视频窗口各有一根,
    /// 只有界面定时器在走的那扇会动(音乐模式一直走;视频窗口只在控制条露出来时走),所以几根一起读、哪根先跳认哪根。
    /// 正常窗口的控制条里还有音量滑块(也是 0~100),读数不动、不会先跳;跳到的位置离这块表推的太远也不认(`calibrated`)。
    /// 只读属性,不做任何动作。
    enum PositionSlider {
        /// 读多久等它跳一格(界面定时器每 0.1 秒刷一次)。
        static let window: TimeInterval = 0.35
        /// 开读后隔多久补查一次快照,到点还在读就隔 `followUp` 再查。
        static let firstCheck: TimeInterval = 0.15
        static let followUp: TimeInterval = 0.1
        /// 隔多久读一次。
        static let interval: TimeInterval = 0.02
        /// 往下找几层子元素(音乐模式的小窗里滑块是窗口的直接子元素,视频窗口的在控制条里)。
        static let maxDepth = 5
        /// 跨进程查询超时,App 元素和往下取到的每个元素都设。
        static let axTimeout: Float = 0.25

        /// 等滑块跳一格:跳到的位置(秒)和那一刻(前后两次读的中点)。`found` = 找到了滑块。阻塞最多 `window`。
        static func nextTick(pid: pid_t, duration: Double) -> (tick: Tick?, found: Bool) {
            let app = MenuBarAX.timed(AXUIElementCreateApplication(pid), timeout: axTimeout)
            let sliders = find(in: app)
            guard !sliders.isEmpty else { return (nil, false) }
            var last = sliders.map(value)
            var lastAt = Date()
            let end = lastAt.addingTimeInterval(window)
            while Date() < end {
                Thread.sleep(forTimeInterval: interval)
                let now = Date()
                for (i, slider) in sliders.enumerated() {
                    guard let v = value(slider) else { continue }
                    if let before = last[i], isForwardTick(before: before, after: v, duration: duration) {
                        let at = lastAt.addingTimeInterval(now.timeIntervalSince(lastAt) / 2)
                        return (Tick(value: seconds(percent: v, duration: duration), at: at), true)
                    }
                    last[i] = v
                }
                lastAt = now
            }
            return (nil, true)
        }

        /// 各窗口里最小 0、最大 100 的滑块(菜单栏不进)。
        static func find(in app: AXUIElement) -> [AXUIElement] {
            var out: [AXUIElement] = []
            for window in MenuBarAX.children(app, attribute: kAXWindowsAttribute, timeout: axTimeout) {
                search(window, depth: 0, into: &out)
            }
            return out
        }

        private static func search(_ element: AXUIElement, depth: Int, into out: inout [AXUIElement]) {
            for child in MenuBarAX.children(element, timeout: axTimeout) {
                let role = attribute(child, kAXRoleAttribute) as? String
                if role == kAXSliderRole {
                    if isPercentSlider(min: (attribute(child, kAXMinValueAttribute) as? NSNumber)?.doubleValue,
                                       max: (attribute(child, kAXMaxValueAttribute) as? NSNumber)?.doubleValue) {
                        out.append(child)
                    }
                } else if depth + 1 < maxDepth, role != kAXMenuBarRole {
                    search(child, depth: depth + 1, into: &out)
                }
            }
        }

        /// 进度滑块的值域。纯函数,selftest 覆盖。
        static func isPercentSlider(min: Double?, max: Double?) -> Bool {
            min == 0 && max == 100
        }

        static func value(_ element: AXUIElement) -> Double? {
            guard let v = (attribute(element, kAXValueAttribute) as? NSNumber)?.doubleValue, v.isFinite else { return nil }
            return v
        }

        private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
            var value: AnyObject?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
    }
}
