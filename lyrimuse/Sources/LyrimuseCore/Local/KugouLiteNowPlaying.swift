import CoreAudio
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "kugou-lite")

/// 酷狗概念版(iOS 应用跑在 Apple 芯片 Mac 上,bundle id `com.kugou.kgyouth`)报给系统的 Now Playing,在按酷狗 Mac 版认
/// (`PlayerBundleAliases`)之前整理:
///
/// - 歌名报成「歌手 - 歌名」,歌手、专辑都不报:歌手为空时按第一个 ` - ` 拆(`split`)。
/// - 换歌(点歌、下一首、上一首、自然连播)先来新歌名那一帧(不带进度),约 0.5~0.9 秒后才来速率 1、进度近 0 的锚点,按它推出的起点晚
///   0.55~0.57 秒:新歌名第一次出现之后 `lateStartWindowSecs` 之内、同一首在放、进度不到 `lateStartElapsedSecs` 的那一帧,时刻往前挪
///   `lateStartSecs`,不早于新歌名那一帧;新歌名那一帧本身就是在放、进度 0 的(点歌时有),起点就是它(`lateStart`)。
///   开头来的那份进度在 `lateStartElapsedSecs` 和 `partialStartMaxElapsed` 之间的,打下时多半已经放了 `missedStartPlayedSecs`,跟它报的进度
///   无关,按放了这么久算(`First.partialAt`,02 章决策 467)。
///   没见过新歌名那一帧、第一次见到的就是这样一份,而且读到时离它的时刻已经超过 `lateStartWindowSecs`(Lyrimuse 在歌放到
///   一半时启动,读到的是换歌最后那份),同样往前挪 `lateStartSecs`。第一次见到的就是开播锚点、打下已经超过
///   `missedStartMinAge`、事件流一直没报过的,是漏了换歌那几行:它打下时多半已经放了 `missedStartPlayedSecs`,进度却报 0~0.31,
///   时刻挪到按进度推出的起点就是真起点(`isMissedStart`,02 章决策 464)。
///   第一份锚点(`First.anchor`)之后 `lateFollowWindowSecs` 之内又来一份的,看两份推出的起点差多少:晚 `lateFollowGapSecs` 那么多的,
///   第一份就是起点、晚的是第二份,两份都按第一份起算;差在 `sameStartGapSecs` 之内的,两份都晚,起点都按第一份挪过的算。
/// - 放着歌跳转的那一帧比真实从那个位置放起早 0.09~0.12 秒,时刻往后挪 `seekFrameLeadSecs`(`seeked`)。
/// - 恢复播放多半一帧不报(它自己的播放键、系统的播放 / 切换指令都见过),系统那份一直停在暂停帧。同一首的暂停帧之后它的音频输出
///   关过再开(暂停约 7.5 秒后才关),或 Lyrimuse 给它发了播放 / 切换指令,就当作从那一刻起在放:那一份暂停帧换成在放、时刻换成
///   恢复那一刻(`resumed`)。输出暂停期间轮询(`pollOutput`,这个属性挂监听不回调)。暂停不到 7 秒就用它自己的键或媒体键恢复的,
///   输出一直开着,认不出。MV、视频广告的声音出自同一个进程、系统那份不变,靠它放视频时持有的阻止屏幕休眠断言分开(`gateOutput`)。
///   按输出认出恢复之后 `falseResumeWindowSecs` 之内输出又连着关满 `falseResumeOffSecs`、系统那份一直没来新帧的,那一段输出
///   不是歌在放(MV 续放随即暂停、刚暂停就换输出设备都会这样),撤回恢复、仍停在那份暂停帧(`noteOutput`)。
///   按指令认出的恢复同样接着读输出:`falseResumeWindowSecs` 之内见到视频断言(MV 页里发播放,放起来的是 MV)当场撤回
///   (`noteVideo`);指令发出 `commandSettleSecs` 之后输出还连着关满 `falseResumeOffSecs` 的也撤回。
/// - 同一份暂停帧、跳转帧,单问会话报的进度是完整的双精度、时刻带亚微秒,轮询和事件流按微秒取整:按 2 微秒以内认同一份。
///
/// 轮询、媒体事件流、单问会话三条路都过这里(经 `KugouIPadNowPlaying.normalized`),记住的那份共用;同一帧再过一次结果不变,
/// 比已见过的更早的帧不改记住的那份。见 02 章决策 361。
public enum KugouLiteNowPlaying {
    public static let bundleID = "com.kugou.kgyouth"

    /// 换歌后速率 1 的那份锚点晚多少:多在 0.46~0.565 秒,中位 0.54(57 次;其中 8 次本来就准或只晚 0.2 秒以内,事先分不出)。
    public static let lateStartSecs: TimeInterval = 0.56
    /// 那份锚点最晚在新歌名那一帧之后多久到(实测 0.51~1.18 秒)。
    static let lateStartWindowSecs: TimeInterval = 1.5
    /// 事件流没报过的开播锚点,打下这么久才算漏了。别改小:先来的新歌名那一帧进度也是 0,晚的那份最迟 0.91 秒后才换上来。
    static let missedStartMinAge: TimeInterval = 0.95
    /// 漏了的那份开播锚点打下时已经放了多久(22 次里 15 次 0.45~0.55 秒,其余 0.27~0.43)。
    public static let missedStartPlayedSecs: TimeInterval = 0.5
    /// 漏了的那份进度最多是多少(实测最大 0.311)。
    static let missedStartMaxElapsed: Double = 0.35
    /// 那份锚点的进度最多是多少。别放宽:超过它的不是晚一个固定的数,按打下时放了多久算(见 `partialStartMaxElapsed`)。
    static let lateStartElapsedSecs: Double = 0.1
    /// 开头那份锚点进度超过 `lateStartElapsedSecs`、到这里为止的,按打下时已经放了 `missedStartPlayedSecs` 算
    /// (19 次里 16 次是 0.42~0.62 秒,其余 3 次 0.26、0.31、0.33,会挪过头,跟前面那些分不开)。见 02 章决策 467。
    static let partialStartMaxElapsed: Double = 0.4
    /// 上面那种锚点,离新歌名那一帧不到这么久的不挪:打下时只放了 0.20~0.28 秒(4 次,离歌名 0.506~0.527;要挪的最近 0.535)。
    static let partialStartMinAfterTitleSecs: TimeInterval = 0.53
    /// 第一份锚点之后,第二份最晚多久跟来(实测 0.54~0.82 秒)。
    static let lateFollowWindowSecs: TimeInterval = 1.0
    /// 第二份推出的起点比第一份晚这么多,第一份才是起点(实测 0.55~0.65 秒,5 次)。
    static let lateFollowGapSecs: ClosedRange<TimeInterval> = 0.4...0.8
    /// 第二份推出的起点比第一份晚这么多以内的,两份都是晚到的,起点按第一份挪过的算(实测 0.013~0.19 秒,8 次);
    /// 第二份自己报的进度会少 0.55~0.73 秒,别按它的进度挪。见 02 章决策 467。
    static let sameStartGapSecs: ClosedRange<TimeInterval> = -0.1...0.3
    /// 放着歌跳转那一帧早多少:0.087~0.116 秒(2 次)。
    public static let seekFrameLeadSecs: TimeInterval = 0.10
    /// 进度跟按上一帧推出来的差多少以上才算跳转。
    static let seekJumpSecs: Double = 1.0
    /// 输出打开到真出声:0.016~0.06 秒。
    public static let outputLeadSecs: TimeInterval = 0.03
    /// 暂停着、还没认出恢复时多久读一次它的输出:暂停后 `outputPollFastForSecs` 之内按快的,之后按慢的。
    static let outputPollFastSecs: TimeInterval = 0.1
    static let outputPollSlowSecs: TimeInterval = 0.25
    static let outputPollFastForSecs: TimeInterval = 600
    /// 轮询时多久重新找一次它的进程对象。
    static let outputObjectRefreshSecs: TimeInterval = 30
    /// 输出打开后连着多久没见到放视频的断言才算歌在放:续放 MV 时输出比断言早开 0.17~0.26 秒(3 次)。
    public static let videoSettleSecs: TimeInterval = 1.0
    /// 按输出认出恢复之后多久之内输出又关掉就撤回(假恢复之后 2.3 / 7.2 秒关,2 次;真恢复之后要等它的暂停帧,暂停帧先到)。
    static let falseResumeWindowSecs: TimeInterval = 12
    /// 撤回要输出连着关多久,短暂一关(换输出设备)不算。
    static let falseResumeOffSecs: TimeInterval = 1.0
    /// Lyrimuse 发出播放 / 切换指令到真出声:0.18~0.20 秒(按发深链时刻量,比真发指令晚,2 次)。
    public static let commandLeadSecs: TimeInterval = 0.13
    /// 按指令认出恢复之后,这么久之内读到输出关着不算「又关掉」(输出还没来得及开)。
    static let commandSettleSecs: TimeInterval = 2
    /// 认出恢复之后按 Lyrimuse 跳转,跳转帧比真实从那个位置放起早多少(跳 30 秒那次 0.075 秒;跳 60 秒那次早 0.44~0.47 秒,不按它)。
    public static let commandSeekLeadSecs: TimeInterval = 0.08
    /// Lyrimuse 发出的跳转多久之内到的跳转帧算它的。
    static let commandSeekWindowSecs: TimeInterval = 2

    public typealias Frame = KugouIPadNowPlaying.Frame

    /// 每首歌第一次出现的那一帧:哪一首、时刻、那一帧本身是不是在放、进度 0;这一首第一份在放、进度 0 附近的帧(原样报的),
    /// 后面跟来过晚的那份没有。
    public struct First: Equatable, Sendable {
        var title: String
        var at: Date
        var playingStart: Bool
        var anchor: Anchor?
        var followed = false
        /// 那一帧原样报的时刻;认成漏了事件流的开播锚点(`missed`)之后是那份锚点原样报的,`at` 是挪过的。
        var seenAt: Date
        var missed = false
        /// 这一首第一份在放、带进度的帧原样报的时刻。
        var playedAt: Date?
        /// 开头那份进度在 `lateStartElapsedSecs` 和 `partialStartMaxElapsed` 之间的锚点原样报的时刻。
        var partialAt: Date?

        public struct Anchor: Equatable, Sendable {
            var at: Date
            var elapsed: Double
        }

        public init(title: String, at: Date, playingStart: Bool) {
            self.title = title
            self.at = at
            self.seenAt = at
            self.playingStart = playingStart
        }
    }

    /// 最近一份在放的帧(原样报的)和认成跳转的那几帧的时刻。
    public struct Last: Equatable, Sendable {
        var title: String
        var elapsed: Double
        var at: Date
        var rate: Double
        var seeks: [Date]

        public init(title: String, elapsed: Double, at: Date, rate: Double, seeks: [Date] = []) {
            self.title = title
            self.elapsed = elapsed
            self.at = at
            self.rate = rate
            self.seeks = seeks
        }
    }

    /// 停在的那一份暂停帧,它之后输出关过没有,认出的恢复时刻,恢复是按输出还是按 Lyrimuse 发的指令认的,认出之后输出从什么时候关着。
    public struct Paused: Equatable, Sendable {
        var title: String
        var elapsed: Double
        var at: Date
        var outputClosed: Bool
        var resumedAt: Date?
        var byOutput: Bool
        var byCommand = false
        var offSince: Date?
        /// 撤回认出的恢复那一刻;撤回之后交回的暂停帧时刻换成它。
        var withdrawnAt: Date?

        public init(title: String, elapsed: Double, at: Date, outputClosed: Bool = false, resumedAt: Date? = nil,
                    byOutput: Bool = false, withdrawnAt: Date? = nil) {
            self.title = title
            self.elapsed = elapsed
            self.at = at
            self.outputClosed = outputClosed
            self.resumedAt = resumedAt
            self.byOutput = byOutput
            self.withdrawnAt = withdrawnAt
        }

        func matches(title: String, elapsed: Double, at: Date) -> Bool {
            self.title == title && abs(self.elapsed - elapsed) < KugouLiteNowPlaying.sameFrameSecs
                && abs(self.at.timeIntervalSince(at)) < KugouLiteNowPlaying.sameFrameSecs
        }
    }

    /// 记住的全部状态。纯函数那几步都只改这一份,selftest 自己造一份。
    public struct State: Equatable, Sendable {
        var latest: Date?
        var first: First?
        var last: Last?
        var paused: Paused?
        /// Lyrimuse 发出的跳转:目标进度、发出时刻。
        var commandSeek: (target: Double, at: Date)?
        /// 媒体事件流最近一行合并之后的时刻。
        public var reported: Date?

        public init() {}

        public static func == (a: State, b: State) -> Bool {
            a.latest == b.latest && a.first == b.first && a.last == b.last && a.paused == b.paused
                && a.commandSeek?.target == b.commandSeek?.target && a.commandSeek?.at == b.commandSeek?.at
                && a.reported == b.reported
        }
    }

    /// 记住的跳转帧最多几份。
    static let rememberedSeeks = 8
    /// 进度、时刻差在这以内算同一帧(三条路的取整不同)。
    static let sameFrameSecs = MediaControlMicros.sameFrameSecs

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    /// 系统此刻当选的会话是不是它报的(轮询每拍记一笔)。
    nonisolated(unsafe) private static var current = false
    /// 输出轮询在不在跑。
    nonisolated(unsafe) private static var polling = false
    nonisolated(unsafe) private static var resumeSink: (@Sendable (_ resumed: Bool) -> Void)?

    // MARK: - 歌名

    /// 拆出来的歌手和歌名;不是它报的、已经有歌手、拆不开时为 nil。纯函数,selftest 覆盖。
    public static func split(title: String?, artist: String?, bundleID: String?) -> (artist: String, title: String)? {
        guard bundleID == Self.bundleID, (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              let title, let dash = title.range(of: " - ") else { return nil }
        let left = title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    /// 只有歌名、歌手的那几份(封面载荷)拆开,拆不开原样交回;曲目标识要跟快照那份拆过的一致。
    public static func names(title: String?, artist: String?, bundleID: String?) -> (title: String?, artist: String?) {
        guard let parts = split(title: title, artist: artist, bundleID: bundleID) else { return (title, artist) }
        return (parts.title, parts.artist)
    }

    // MARK: - 锚点

    /// 整理一帧,记住的那份共用。
    public static func normalized(_ frame: Frame) -> Frame {
        lock.lock()
        let out = normalized(frame, state: &state, now: Date())
        let arm = state.paused.map { $0.resumedAt == nil } ?? false
        lock.unlock()
        if arm { pollOutput() }
        return out
    }

    /// 记下媒体事件流这一行的时刻(见 `isMissedStart`)。
    public static func noteReported(timestamp: Date?) {
        lock.lock()
        state.reported = timestamp
        lock.unlock()
    }

    /// 这一首第一份在放、进度不到 `missedStartMaxElapsed` 的锚点(第一次见到的就是它;先见到新歌名那一帧的,只管 `lateStart` 不挪的:
    /// `lateStartWindowSecs` 之后才来,或进度超过 `lateStartElapsedSecs`),
    /// 而且事件流报到的还是更早的一行。事件流一行都没来过的不算。
    private static func isMissedStart(_ frame: Frame, at: Date, first: First, reported: Date?, now: Date?) -> Bool {
        guard !first.missed, let playedAt = first.playedAt, MediaControlMicros.sameInstant(playedAt, at),
              (frame.rate ?? 0) > 0, let elapsed = frame.elapsed, elapsed <= missedStartMaxElapsed,
              MediaControlMicros.sameInstant(first.seenAt, at) || elapsed > lateStartElapsedSecs
                  || at.timeIntervalSince(first.seenAt) > lateStartWindowSecs, let reported, let now,
              reported < at, !MediaControlMicros.sameInstant(reported, at) else { return false }
        return now.timeIntervalSince(at) >= missedStartMinAge
    }

    /// 这个时刻是不是漏了事件流、挪过的那份开播锚点。
    public static func isMissedStartFrame(_ timestamp: Date?) -> Bool {
        guard let timestamp else { return false }
        lock.lock()
        defer { lock.unlock() }
        return state.first.map { $0.missed && MediaControlMicros.sameInstant($0.at, timestamp) } ?? false
    }

    /// 纯函数(状态由调用方给),selftest 覆盖。`now` 是读到这一帧的时刻,nil 时不按读到时已经过了多久判。
    public static func normalized(_ frame: Frame, state: inout State, now: Date? = nil) -> Frame {
        guard let title = frame.title, !title.isEmpty, let at = frame.timestamp else { return frame }
        let fresh = state.latest.map { at.timeIntervalSince($0) > -sameFrameSecs } ?? true
        if fresh { state.latest = at }
        let rate = frame.rate ?? 0
        if fresh, state.first.map({ $0.title != title }) ?? true {
            let startsHere = rate > 0 && (frame.elapsed ?? 1) <= lateStartElapsedSecs
            // 第一次见到就是在放、进度 0 的一帧,读到时晚锚点该到的时间已经过了:它是换歌最后那份,新歌名那一帧按它往前记。
            let settled = startsHere && (now.map { $0.timeIntervalSince(at) > lateStartWindowSecs } ?? false)
            state.first = First(title: title, at: settled ? at.addingTimeInterval(-lateStartSecs) : at,
                                playingStart: startsHere && !settled)
            state.first?.seenAt = at
        }
        if rate > 0, frame.elapsed != nil, state.first?.title == title, state.first?.playedAt == nil { state.first?.playedAt = at }
        if let first = state.first, first.title == title,
           isMissedStart(frame, at: at, first: first, reported: state.reported, now: now) {
            state.first?.at = at.addingTimeInterval((frame.elapsed ?? 0) - missedStartPlayedSecs)
            state.first?.playingStart = false
            state.first?.seenAt = at
            state.first?.missed = true
        }
        guard let elapsed = frame.elapsed else { return frame }
        if fresh, rate > 0, var first = state.first, first.title == title {
            if let anchor = first.anchor {
                if follows(at: at, elapsed: elapsed, anchor: anchor) { first.followed = true }
            } else if elapsed <= lateStartElapsedSecs {
                first.anchor = .init(at: at, elapsed: elapsed)
            } else if first.partialAt == nil, elapsed <= partialStartMaxElapsed,
                      (partialStartMinAfterTitleSecs...lateStartWindowSecs).contains(at.timeIntervalSince(first.seenAt)) {
                first.partialAt = at
            }
            state.first = first
        }
        if rate == 0, frame.playing != true {
            return resumed(frame, title: title, elapsed: elapsed, at: at, fresh: fresh, state: &state)
        }
        if fresh { state.paused = nil }
        return seeked(frame, normalized: lateStart(frame, first: state.first), state: &state, fresh: fresh)
    }

    /// 换歌后晚到的那份锚点往前挪。纯函数,selftest 覆盖。
    public static func lateStart(_ frame: Frame, first: First?) -> Frame {
        guard let title = frame.title, let elapsed = frame.elapsed, let at = frame.timestamp, (frame.rate ?? 0) > 0,
              let first, first.title == title else { return frame }
        if first.missed, !first.followed, MediaControlMicros.sameInstant(at, first.seenAt) { return shifted(frame, to: first.at) }
        if let anchor = first.anchor {
            if first.followed {
                if MediaControlMicros.sameInstant(at, anchor.at) { return frame }
                if follows(at: at, elapsed: elapsed, anchor: anchor) {
                    return shifted(frame, to: anchor.at.addingTimeInterval(elapsed - anchor.elapsed))
                }
            } else if let gap = startGap(at: at, elapsed: elapsed, anchor: anchor), sameStartGapSecs.contains(gap) {
                let start = movedStart(anchor.at, elapsed: anchor.elapsed, first: first)
                return shifted(frame, to: start.addingTimeInterval(elapsed - anchor.elapsed))
            }
        }
        if let partialAt = first.partialAt, MediaControlMicros.sameInstant(at, partialAt) {
            return shifted(frame, to: at.addingTimeInterval(elapsed - missedStartPlayedSecs))
        }
        guard elapsed <= lateStartElapsedSecs else { return frame }
        return shifted(frame, to: movedStart(at, elapsed: elapsed, first: first))
    }

    /// 换歌后进度近 0 的一份锚点,时刻该挪到哪里;不在窗口里的原样。
    private static func movedStart(_ at: Date, elapsed: Double, first: First) -> Date {
        guard at > first.at, at.timeIntervalSince(first.at) <= lateStartWindowSecs else { return at }
        return first.playingStart ? first.at.addingTimeInterval(elapsed) : max(first.at, at.addingTimeInterval(-lateStartSecs))
    }

    /// 第一份锚点之后 `lateFollowWindowSecs` 之内跟来的一份,推出的起点比第一份晚多少;不是这时候来的为 nil。
    private static func startGap(at: Date, elapsed: Double, anchor: First.Anchor) -> TimeInterval? {
        let since = at.timeIntervalSince(anchor.at)
        return since > sameFrameSecs && since <= lateFollowWindowSecs ? since - (elapsed - anchor.elapsed) : nil
    }

    /// 这一帧是不是起点那份之后跟来的晚的那份。
    private static func follows(at: Date, elapsed: Double, anchor: First.Anchor) -> Bool {
        startGap(at: at, elapsed: elapsed, anchor: anchor).map(lateFollowGapSecs.contains) ?? false
    }

    /// 放着歌跳转的那一帧往后挪。`frame` 是原样报的(记住的那份按它算),`normalized` 是前一步整理过的,挪过的不再挪。
    static func seeked(_ frame: Frame, normalized: Frame, state: inout State, fresh: Bool) -> Frame {
        guard let title = frame.title, let elapsed = frame.elapsed, let at = frame.timestamp else { return normalized }
        let rate = frame.rate ?? 0
        if let known = state.last, known.seeks.contains(where: { abs($0.timeIntervalSince(at)) < sameFrameSecs }) {
            return shifted(normalized, to: at.addingTimeInterval(seekFrameLeadSecs))
        }
        guard fresh else { return normalized }
        var seek = false
        if let known = state.last, known.title == title, known.rate > 0, rate > 0, elapsed >= 1,
           normalized.timestamp == frame.timestamp, at > known.at {
            let predicted = known.elapsed + at.timeIntervalSince(known.at) * known.rate
            seek = abs(elapsed - predicted) > seekJumpSecs
        }
        var seeks = state.last?.seeks ?? []
        if seek { seeks = Array((seeks + [at]).suffix(rememberedSeeks)) }
        state.last = Last(title: title, elapsed: elapsed, at: at, rate: rate, seeks: seeks)
        return seek ? shifted(normalized, to: at.addingTimeInterval(seekFrameLeadSecs)) : normalized
    }

    /// 暂停帧:记下来,认出过恢复的换成在放。
    private static func resumed(_ frame: Frame, title: String, elapsed: Double, at: Date, fresh: Bool,
                                state: inout State) -> Frame {
        if fresh, !(state.paused?.matches(title: title, elapsed: elapsed, at: at) ?? false) {
            // 认出恢复之后、Lyrimuse 发出的跳转带来的那一帧(进度换了、速率还是 0):还在放,从跳转帧起算。
            if let paused = state.paused, paused.resumedAt != nil, paused.title == title, let seek = state.commandSeek,
               abs(seek.target - elapsed) < 0.5, at.timeIntervalSince(seek.at) >= 0,
               at.timeIntervalSince(seek.at) <= commandSeekWindowSecs {
                state.paused = Paused(title: title, elapsed: elapsed, at: at, outputClosed: true,
                                      resumedAt: at.addingTimeInterval(commandSeekLeadSecs))
            } else {
                state.paused = Paused(title: title, elapsed: elapsed, at: at)
            }
            state.commandSeek = nil
            state.last = nil
        }
        guard let paused = state.paused, paused.matches(title: title, elapsed: elapsed, at: at) else { return frame }
        guard let resumedAt = paused.resumedAt else {
            // 撤回过的:进度照旧,时刻换成撤回那一刻。原样交回的话,暂停帧比撤回时记下的暂停信号早得多,App 会改用撤回前
            // 那段外推出来的位置(pausedPositionSeconds),见 02 章决策 361。
            return paused.withdrawnAt.map { shifted(frame, to: $0) } ?? frame
        }
        var out = frame
        out.rate = 1
        out.playing = true
        out.timestamp = resumedAt
        return out
    }

    private static func shifted(_ frame: Frame, to timestamp: Date) -> Frame {
        var out = frame
        out.timestamp = timestamp
        return out
    }

    // MARK: - 恢复

    /// 读到一次输出之后记住的那份变了没有。
    public enum OutputVerdict: Equatable, Sendable {
        case unchanged
        /// 认出恢复。
        case resumed
        /// 按输出认出的恢复撤回,仍停在那份暂停帧。
        case withdrawn
    }

    /// 输出关了 / 开了。开了、之前关过、还没认出恢复的,从 `at` 加 `outputLeadSecs` 起算在放;按输出或指令认出的恢复之后
    /// `falseResumeWindowSecs` 之内输出又连着关满 `falseResumeOffSecs` 的撤回(按指令认的,指令之后 `commandSettleSecs` 之内的关着不算),
    /// 撤回之后输出再开照样认。纯函数,selftest 覆盖。
    @discardableResult
    public static func noteOutput(running: Bool, at: Date, state: inout State) -> OutputVerdict {
        guard var paused = state.paused, at > paused.at else { return .unchanged }
        if let resumedAt = paused.resumedAt {
            guard paused.byOutput || paused.byCommand else { return .unchanged }
            if running {
                paused.offSince = nil
                state.paused = paused
                return .unchanged
            }
            if paused.byCommand, at.timeIntervalSince(resumedAt) < commandSettleSecs { return .unchanged }
            let since = paused.offSince ?? at
            guard since.timeIntervalSince(resumedAt) <= falseResumeWindowSecs else { return .unchanged }
            guard at.timeIntervalSince(since) >= falseResumeOffSecs else {
                paused.offSince = since
                state.paused = paused
                return .unchanged
            }
            state.paused = Paused(title: paused.title, elapsed: paused.elapsed, at: paused.at, outputClosed: true,
                                  withdrawnAt: at)
            return .withdrawn
        }
        if !running {
            paused.outputClosed = true
            state.paused = paused
            return .unchanged
        }
        guard paused.outputClosed else { return .unchanged }
        paused.resumedAt = at.addingTimeInterval(outputLeadSecs)
        paused.byOutput = true
        state.paused = paused
        return .resumed
    }

    /// 读输出时见到它持有放视频的断言。按指令认出的恢复 `falseResumeWindowSecs` 之内见到的,放起来的是视频,撤回;
    /// 按输出认的交给 `gateOutput` 报关着。纯函数,selftest 覆盖。
    @discardableResult
    public static func noteVideo(at: Date, state: inout State) -> OutputVerdict {
        guard let paused = state.paused, paused.byCommand, let resumedAt = paused.resumedAt, at > paused.at,
              at.timeIntervalSince(resumedAt) <= falseResumeWindowSecs else { return .unchanged }
        state.paused = Paused(title: paused.title, elapsed: paused.elapsed, at: paused.at, outputClosed: true, withdrawnAt: at)
        return .withdrawn
    }

    /// 这时还要不要轮询输出:暂停着还没认出恢复,或按输出、指令认出的恢复还没过撤回的期限。要的话交回暂停帧的时刻。纯函数,selftest 覆盖。
    public static func outputWatchFrom(_ state: State, now: Date) -> Date? {
        guard let paused = state.paused else { return nil }
        guard let resumedAt = paused.resumedAt else { return paused.at }
        let limit = falseResumeWindowSecs + falseResumeOffSecs + outputPollSlowSecs
        return (paused.byOutput || paused.byCommand) && now.timeIntervalSince(resumedAt) <= limit ? paused.at : nil
    }

    /// Lyrimuse 往系统当前会话发了一条指令。暂停着收到播放 / 切换的,从发出时刻加 `commandLeadSecs` 起算在放;认出恢复之后的跳转
    /// 记下来,等它的跳转帧(`resumed`)。认出恢复时为 true。纯函数,selftest 覆盖。
    @discardableResult
    public static func noteCommand(_ command: String, arguments: [String], at: Date, current: Bool,
                                   state: inout State) -> Bool {
        guard current, var paused = state.paused else { return false }
        switch command {
        case "play", "toggle-play-pause":
            guard paused.resumedAt == nil else { return false }
            paused.resumedAt = at.addingTimeInterval(commandLeadSecs)
            paused.byCommand = true
            paused.offSince = nil
            state.paused = paused
            return true
        case "seek":
            guard paused.resumedAt != nil, let target = arguments.first.flatMap(Double.init) else { return false }
            state.commandSeek = (target, at)
            return false
        default:
            return false
        }
    }

    /// 轮询每拍记一笔:系统此刻当选的会话是谁报的(原样的 bundle id,没人报为 nil)。
    public static func noteNowPlayingClient(_ reportedBundleID: String?) {
        lock.lock()
        current = reportedBundleID == bundleID
        lock.unlock()
    }

    /// Lyrimuse 发出一条 media-control 指令之前调。
    public static func noteCommandSent(_ command: String, arguments: [String], at: Date = Date()) {
        lock.lock()
        let resumed = noteCommand(command, arguments: arguments, at: at, current: current, state: &state)
        let paused = state.paused
        let sink = resumeSink
        lock.unlock()
        guard resumed else { return }
        if let paused { logger.notice("resume by command \(command, privacy: .public): \(describe(paused, at: at), privacy: .public)") }
        sink?(true)
        pollOutput()
    }

    /// 认出恢复(true)、撤回恢复(false)时通知谁(补一拍轮询)。在任意线程上调。
    public static func setResumeSink(_ sink: @escaping @Sendable (_ resumed: Bool) -> Void) {
        lock.lock()
        resumeSink = sink
        lock.unlock()
    }

    /// 暂停了 `pausedFor` 秒时多久读一次输出。纯函数,selftest 覆盖。
    public static func outputPollInterval(pausedFor: TimeInterval) -> TimeInterval {
        pausedFor < outputPollFastForSecs ? outputPollFastSecs : outputPollSlowSecs
    }

    /// 轮询读输出时记着的:这一段输出从什么时候开着、开着期间见没见过放视频的断言。
    public struct OutputGate: Equatable, Sendable {
        var onSince: Date?
        var video = false
        public init() {}
    }

    /// 轮询读到一次输出(`video`:它此刻持有放视频的断言),该往 `noteOutput` 报什么;nil 是这次先不报。
    /// 关着的照报。开着的这一段里见过视频断言(放 MV、视频广告,暂停后断言先撤、输出还开一阵)就一直报关着,直到输出关掉;
    /// 没见过的要连着开满 `videoSettleSecs` 才报开着,时刻按这一段第一次读到开着的。纯函数,selftest 覆盖。
    public static func gateOutput(running: Bool, video: Bool, at: Date, gate: inout OutputGate) -> (running: Bool, at: Date)? {
        guard running else {
            gate = OutputGate()
            return (false, at)
        }
        if video || gate.video {
            gate.video = true
            gate.onSince = nil
            return (false, at)
        }
        let since = gate.onSince ?? at
        gate.onSince = since
        return at.timeIntervalSince(since) >= videoSettleSecs ? (true, since) : nil
    }

    /// 暂停着、还没认出恢复时轮询它进程的输出,已经在轮询的不再起;按输出、指令认出恢复之后接着读到撤回的期限(`outputWatchFrom`)。
    /// 不用再读、暂停作废、找不到它的进程对象就停。
    private static func pollOutput() {
        lock.lock()
        let start = !polling
        polling = true
        lock.unlock()
        guard start else { return }
        Task.detached(priority: .userInitiated) {
            var objects: [AudioObjectID] = []
            var foundAt = Date.distantPast
            var gate = OutputGate()
            while true {
                let now = Date()
                if objects.isEmpty || now.timeIntervalSince(foundAt) >= outputObjectRefreshSecs {
                    objects = ProcessAudioOutput.processObjects(bundleID: bundleID)
                    foundAt = now
                }
                lock.lock()
                let pausedAt = outputWatchFrom(state, now: now)
                if pausedAt == nil || objects.isEmpty { polling = false }
                lock.unlock()
                guard let pausedAt, !objects.isEmpty else { return }
                let interval = outputPollInterval(pausedFor: now.timeIntervalSince(pausedAt))
                let outputting = objects.filter { ProcessAudioOutput.isRunningOutput(object: $0) }
                let video = outputting.contains { ProcessAudioOutput.holdsDisplaySleepAssertion(object: $0) }
                // 开着的这一次读到之前,上一次读还是关着:按两次读的中点算打开的时刻。
                let at = outputting.isEmpty ? now : now.addingTimeInterval(-interval / 2)
                if video, !gate.video {
                    logger.notice("output held off as video: paused \(now.timeIntervalSince(pausedAt), format: .fixed(precision: 2))s, output on \(gate.onSince.map { now.timeIntervalSince($0) } ?? 0, format: .fixed(precision: 2))s before the display assertion")
                }
                if video { videoSeen(at: now) }
                if let report = gateOutput(running: !outputting.isEmpty, video: video, at: at, gate: &gate) {
                    outputChanged(running: report.running, at: report.at)
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private static func outputChanged(running: Bool, at: Date) {
        lock.lock()
        let before = state.paused
        let verdict = noteOutput(running: running, at: at, state: &state)
        let after = state.paused
        let sink = resumeSink
        lock.unlock()
        switch verdict {
        case .unchanged: return
        case .resumed:
            if let after { logger.notice("resume by output: \(describe(after, at: at), privacy: .public)") }
        case .withdrawn:
            if let before { logger.notice("resume withdrawn, output off again: \(describe(before, at: at), privacy: .public)") }
        }
        sink?(verdict == .resumed)
    }

    private static func videoSeen(at: Date) {
        lock.lock()
        let before = state.paused
        let verdict = noteVideo(at: at, state: &state)
        let sink = resumeSink
        lock.unlock()
        guard verdict == .withdrawn else { return }
        if let before { logger.notice("resume withdrawn, video playing: \(describe(before, at: at), privacy: .public)") }
        sink?(false)
    }

    /// 日志用:停在哪个进度、暂停到 `at` 多久,认出恢复的另带 `at` 离它多久。
    private static func describe(_ paused: Paused, at: Date) -> String {
        var parts = [String(format: "elapsed %.3f", paused.elapsed), String(format: "paused %.2fs", at.timeIntervalSince(paused.at))]
        if let resumedAt = paused.resumedAt { parts.append(String(format: "resumed %+.2fs", at.timeIntervalSince(resumedAt))) }
        if paused.byCommand { parts.append("by command") }
        return parts.joined(separator: ", ")
    }

    /// 测试用:清掉共用状态。
    public static func resetForTesting() {
        lock.lock()
        state = State()
        current = false
        lock.unlock()
    }
}
