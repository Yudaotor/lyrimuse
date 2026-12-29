import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// iPad 版酷狗(iOS 应用跑在 Apple 芯片 Mac 上,bundle id `com.kugou.kugou1002`)报给系统的 Now Playing,在按酷狗 Mac 版认
/// (`PlayerBundleAliases`)之前补上它漏报、晚报的恢复播放。
///
/// 系统的「播放」指令(`play`,不是 `toggle-play-pause`)恢复时,它先只换一次时间戳(速率、进度都不变),声音随即接着放:
/// - 暂停不久(实测 6 秒以内)就到此为止,速率一直报 0,系统当它还暂停着;
/// - 暂停久了(实测 8 秒以上)约 0.55 秒后再补一份速率 1、进度只比暂停处多 0.02 秒的锚点,按它推出的起点比真实晚约 0.49 秒;
///   暂停中跳转过再按「播放」的那一份不带进度,晚约 0.47 秒。
///
/// 所以:暂停帧(或跳转那一帧)之后过了 `resumeGapSecs` 以上、同一首同一进度只换了时间戳的,当作从那个时刻起在放;紧跟着补来的
/// 那份速率 1 的锚点,时刻往前挪 `lateResumeFrameSecs`。暂停中跳转后约 0.57 秒它也会只换一次时间戳(没开播),比
/// `resumeGapSecs` 短,不算。`toggle-play-pause`、它自己界面上的播放键恢复时当场报速率 1,不经这里。挪过的这一份跟恢复那一帧
/// 进度一样、时间戳不同,形状同陈旧重发,记下来(`isLateResumeFrame`)让 `MediaControlClient.isStaleAnchorRepublish` 别丢掉它。
///
/// 换到听过一半的听书单集时,它先报一帧进度 0 的开播整帧,约 0.57 秒后才跳到上次听到的位置,按跳过去那一帧推出的起点晚约
/// 0.455 秒(真实从开播整帧之后约 0.12 秒起放):开播整帧之后 `resumeJumpWindowSecs` 之内同一首跳到 1 秒以后的那一帧,时刻往前挪
/// `lateResumeJumpSecs`(`resumedJump`)。
///
/// 换歌后的开播锚点有三种报法,后两种比真起点晚约 `lateStartSecs`:只报一份,多半是准的;先在旧歌名下报一份,约 0.6 秒后换成新歌名,
/// 平时由 `LocalPlaybackSource.lateStartAnchorLead` 按在放信号补,事件流漏了这几行就由轮询补记(`notePolledStart`);先报一帧新歌名、
/// 停着、进度 0,约 0.6 秒后才报在放,在放信号跟锚点同时到、那边补不了,在这里挪(`startsLate`):只挪新歌名那一帧已带时长、或报在放时
/// 进度已经大于 0 的,两样都不沾的可能在缓冲,有准有晚、分不出,不挪。漏了事件流时分不出是哪一种报法,一律挪。
/// Mac 版漏了事件流时多半是准的,不挪。见 02 章决策 464。
///
/// 放着歌跳转时,跳转那一帧比真实从那个位置放起早:系统跳转指令(Lyrimuse 发的 `seek`)那一帧早 0.12~0.17 秒,在它界面上点进度条
/// 那一帧早 0.04~0.06 秒。进度跟上一帧对不上的那一帧(不是开播、换歌、续播那几种)当跳转,对得上 Lyrimuse 刚发出的跳转指令
/// (`noteCommandSent`)的时刻往后挪 `seekFrameLeadSecs`,别的挪 `tappedSeekFrameLeadSecs`(`seekedWhilePlaying`)。
///
/// 单曲循环回到开头时报的那一帧(进度 0,歌名、时长不变)比真实从头放起早约 0.115 秒,iPad 版和 Mac 版一样:同一首、在放、
/// 进度报的正好是 0(带着一点进度的那种回绕帧本来就只早约 0.03 秒,不挪),上一帧也在放、按它推到这一刻离它的时长不超过 `loopRestartWindowSecs`,两帧时长都有且相差不超过
/// `MediaControlClient.resetAnchorDurationToleranceSecs` 的,时刻往后挪 `loopRestartLeadSecs`。两步式换歌那份旧歌名下的锚点带的是
/// 下一首的时长,按时长排除(它本来准)。Mac 版(`PlaybackPlayer.kugou`)只走这一步,在放按速率判(它循环后一直报 `playing:false`)。
///
/// 轮询、媒体事件流、单问会话三条路都过这里,记住的那份共用;同一帧再过一次结果不变,先后到也一样(同一个进度只记最早的时刻)。
/// 单问那份是原始浮点、另两条按整微秒解码,暂停帧、跳转帧、回绕帧、挪过的晚锚点都按 `MediaControlMicros.sameInstant` /
/// `sameSeconds` 认同一份,别写 `==`。
/// 见 02 章决策 292、294。
public enum KugouIPadNowPlaying {
    public static let bundleID = "com.kugou.kugou1002"
    /// 单曲循环回到开头那一帧也要挪的 Mac 版。
    static let macBundleID = PlaybackPlayer.kugou.bundleIdentifier

    /// 这一份会话是不是要经这里整理:iPad 版全套,Mac 版只认单曲循环回到开头,概念版交给 `KugouLiteNowPlaying`。
    public static func normalizes(bundleID: String?) -> Bool {
        bundleID == Self.bundleID || bundleID == macBundleID || bundleID == KugouLiteNowPlaying.bundleID
    }

    /// 只换时间戳的那一帧离这个进度第一次出现隔了多久以上才算恢复。暂停中跳转后的那一次实测 0.57 秒,恢复最快见过 0.93 秒。
    public static let resumeGapSecs: TimeInterval = 0.8
    /// 恢复后补来的那份速率 1 的锚点晚多少:带进度的 0.489~0.506 秒(7 次),不带进度的 0.467~0.468 秒(3 次)。
    public static let lateResumeFrameSecs: TimeInterval = 0.49
    /// 补来的那份最晚在恢复帧之后多久到(实测 0.55~0.62 秒)。
    public static let lateResumeFrameWindowSecs: TimeInterval = 1.2
    /// 补来的那份进度最多比暂停处多多少(实测 0~0.02 秒)。
    static let lateResumeElapsedSlackSecs: Double = 0.1
    /// 换到听过一半的单集时跳到上次位置的那一帧晚多少:0.448~0.463 秒(4 次)。
    public static let lateResumeJumpSecs: TimeInterval = 0.455
    /// 跳过去那一帧在开播整帧之后多久之内到(实测 0.57 秒)。
    static let resumeJumpWindowSecs: TimeInterval = 1.0
    /// 放着歌按系统跳转指令跳转时那一帧早多少:0.123~0.167 秒(5 次,中位 0.143)。
    public static let seekFrameLeadSecs: TimeInterval = 0.14
    /// 放着歌在它界面上点进度条跳转时那一帧早多少:按暂停帧推出的真起点早 0.041~0.063 秒(3 次,中位 0.053)。
    public static let tappedSeekFrameLeadSecs: TimeInterval = 0.05
    /// 跳转帧算 Lyrimuse 发出的那条指令跳的:进度离指令目标不超过这么多。
    static let commandSeekTargetSlackSecs: Double = 0.5
    /// 跳转帧算 Lyrimuse 发出的那条指令跳的:时刻在指令发出之后这么久以内(早于发出不超过 `commandSeekEarlySecs`)。
    static let commandSeekWindowSecs: TimeInterval = 2
    static let commandSeekEarlySecs: TimeInterval = 0.1
    /// 进度跟按上一帧推出来的差多少以上才算跳转。
    static let seekJumpSecs: Double = 1.0
    /// 换歌后晚到的开播锚点晚多少:0.386~0.527 秒(8 次,中位 0.476)。
    public static let lateStartSecs: TimeInterval = 0.45
    /// 晚到的那份进度最多是多少(实测最大 0.246)。
    static let lateStartMaxElapsed: Double = 0.3
    /// 停着的新歌名那一帧之后多久才报在放算晚到的那种(18 次实测 0.553~0.957 秒)。单看隔多久分不开:因为缓冲才晚报的是准的,
    /// 隔 0.523~4.7 秒不定。
    static let lateStartGapSecs: ClosedRange<TimeInterval> = 0.5...1.0
    /// 轮询读到的锚点至少打下这么久,事件流还没报过才算漏了。
    static let polledStartMinAge: TimeInterval = 0.3
    /// 单曲循环回到开头那一帧早多少:iPad 版 0.107~0.120 秒(7 次,中位 0.115),Mac 版 0.10~0.14 秒(6 次)。
    public static let loopRestartLeadSecs: TimeInterval = 0.115
    /// 上一帧按它的速率推到这一刻,离时长多远以内才算放到了结尾。
    static let loopRestartWindowSecs: Double = 1.5

    public struct Frame: Equatable, Sendable {
        public var title: String?
        public var elapsed: Double?
        public var timestamp: Date?
        public var rate: Double?
        public var playing: Bool?
        public var duration: Double?

        public init(title: String?, elapsed: Double?, timestamp: Date?, rate: Double?, playing: Bool?, duration: Double? = nil) {
            self.title = title
            self.elapsed = elapsed
            self.timestamp = timestamp
            self.rate = rate
            self.playing = playing
            self.duration = duration
        }
    }

    /// 记住的那份:停在哪一首的哪个进度、这个进度最早出现在什么时刻,以及认出的那次恢复。
    public struct Memory: Equatable, Sendable {
        var title: String
        var elapsed: Double
        var since: Date
        var resumedAt: Date?

        public init(title: String, elapsed: Double, since: Date, resumedAt: Date? = nil) {
            self.title = title
            self.elapsed = elapsed
            self.since = since
            self.resumedAt = resumedAt
        }
    }

    /// 最近一次开播整帧(进度 0)是哪一首、什么时刻。
    public struct Start: Equatable, Sendable {
        var title: String
        var at: Date

        public init(title: String, at: Date) {
            self.title = title
            self.at = at
        }
    }

    /// 新歌名第一次出现的那一帧:哪一首、什么时刻、是不是停在进度 0、带没带时长(歌已经加载好)。
    public struct Switch: Equatable, Sendable {
        var title: String
        var at: Date
        var stopped: Bool
        var loaded: Bool
    }

    /// Lyrimuse 发出的一条跳转指令:目标进度、发出时刻。
    public struct CommandSeek: Equatable, Sendable {
        var target: Double
        var at: Date

        public init(target: Double, at: Date) {
            self.target = target
            self.at = at
        }
    }

    /// 认成跳转的一帧:时刻、往后挪了多少。
    public struct SeekFrame: Equatable, Sendable {
        var at: Date
        var lead: TimeInterval
    }

    /// 见到的最新一帧(原样报的):哪一首、进度、时刻、速率、时长,以及最近几份认成跳转、认成单曲循环回到开头的帧的时刻
    /// (轮询晚一步再读到它、事件流紧跟着来的那行 `{playing:false}` 照样挪)。
    public struct Last: Equatable, Sendable {
        var title: String
        var elapsed: Double
        var at: Date
        var rate: Double
        var duration: Double?
        var seeks: [SeekFrame]
        var loops: [Date]

        public init(title: String, elapsed: Double, at: Date, rate: Double, duration: Double? = nil,
                    seeks: [SeekFrame] = [], loops: [Date] = []) {
            self.title = title
            self.elapsed = elapsed
            self.at = at
            self.rate = rate
            self.duration = duration
            self.seeks = seeks
            self.loops = loops
        }
    }

    /// 记住的跳转帧、回绕帧各最多几份。
    static let rememberedSeeks = 8

    private static let lock = NSLock()
    nonisolated(unsafe) private static var memory: Memory?
    nonisolated(unsafe) private static var start: Start?
    nonisolated(unsafe) private static var last: Last?
    nonisolated(unsafe) private static var switched: Switch?
    /// 最近几份认成晚到的开播锚点,原样报的时刻。
    nonisolated(unsafe) private static var lateStarts: [Date] = []
    /// 媒体事件流最近一行合并之后的时刻。
    nonisolated(unsafe) private static var reportedAt: Date?
    nonisolated(unsafe) private static var macLast: Last?
    /// 最近几份挪过时刻的恢复晚锚点:挪过之后的时刻和它的进度。
    nonisolated(unsafe) private static var lateResumes: [(at: Date, elapsed: Double)] = []
    /// 最近几条 Lyrimuse 发出的跳转指令。
    nonisolated(unsafe) private static var commandSeeks: [CommandSeek] = []
    /// 最近几份认成跳转的帧:挪过之后的时刻和它的进度。
    nonisolated(unsafe) private static var seekAnchors: [(at: Date, elapsed: Double)] = []
    /// 挪过的晚锚点在它的时刻之后多久之内还交给位置那一侧去对齐(读到它要等事件流去抖再轮询一次)。
    public static let lateResumeAdoptWindowSecs: TimeInterval = 3

    /// 是 iPad 版报上来的就整理,Mac 版只挪单曲循环回到开头那一帧,概念版按 `KugouLiteNowPlaying`,别的原样交回。
    public static func normalized(_ frame: Frame, bundleID: String?) -> Frame {
        guard normalizes(bundleID: bundleID) else { return frame }
        if bundleID == KugouLiteNowPlaying.bundleID { return KugouLiteNowPlaying.normalized(frame) }
        lock.lock()
        defer { lock.unlock() }
        if bundleID == macBundleID { return restartedLoop(frame, last: &macLast) }
        let late = normalized(frame, memory: &memory)
        if let at = late.timestamp, at != frame.timestamp, let elapsed = frame.elapsed, !lateResumes.contains(where: { MediaControlMicros.sameInstant($0.at, at) }) {
            lateResumes = Array((lateResumes + [(at, elapsed)]).suffix(rememberedSeeks))
        }
        noteSwitch(frame, last: last, switched: &switched)
        if let at = frame.timestamp, startsLate(frame, switched: switched) { noteLateStart(at) }
        var resumed = resumedJump(late, start: &start)
        if let at = frame.timestamp, resumed.timestamp == at, isLateStart(at) {
            resumed = shifted(resumed, to: at.addingTimeInterval(-lateStartSecs))
        }
        let out = seekedWhilePlaying(frame, normalized: resumed, last: &last, commandSeeks: commandSeeks)
        if let raw = frame.timestamp, let at = out.timestamp, let elapsed = frame.elapsed,
           last?.seeks.contains(where: { MediaControlMicros.sameInstant($0.at, raw) }) == true,
           !seekAnchors.contains(where: { MediaControlMicros.sameInstant($0.at, at) }) {
            seekAnchors = Array((seekAnchors + [(at, elapsed)]).suffix(rememberedSeeks))
        }
        return out
    }

    /// 记下媒体事件流这一行的时刻(见 `notePolledStart`)。
    public static func noteReported(timestamp: Date?) {
        lock.lock()
        reportedAt = timestamp
        lock.unlock()
    }

    /// 轮询读到换歌后一份在放、进度近 0 的锚点,事件流没报到它:记成晚到的那种。要在这一份 `normalized` 之前调。
    public static func notePolledStart(_ frame: Frame, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        noteSwitch(frame, last: last, switched: &switched)
        guard let at = frame.timestamp, isMissedStart(frame, switched: switched, reported: reportedAt, now: now) else { return }
        noteLateStart(at)
    }

    /// 见 `notePolledStart`。没见过上一首(刚启动)、事件流一行都没来过的不算。纯函数,selftest 覆盖。
    public static func isMissedStart(_ frame: Frame, switched: Switch?, reported: Date?, now: Date) -> Bool {
        guard let switched, switched.title == frame.title, !switched.stopped, let at = frame.timestamp,
              MediaControlMicros.sameInstant(switched.at, at), isStartAnchor(frame), let reported,
              reported < at, !MediaControlMicros.sameInstant(reported, at) else { return false }
        return now.timeIntervalSince(at) >= polledStartMinAge
    }

    /// 停着的开播帧之后约 0.6 秒才报在放的那一份。纯函数,selftest 覆盖。
    public static func startsLate(_ frame: Frame, switched: Switch?) -> Bool {
        guard let switched, switched.title == frame.title, switched.stopped, let at = frame.timestamp, isStartAnchor(frame),
              switched.loaded || (frame.elapsed ?? 0) > 0 else { return false }
        return lateStartGapSecs.contains(at.timeIntervalSince(switched.at))
    }

    /// 换了歌名就记下这一帧;比上一帧早的、没见过上一首的不记。纯函数(状态由调用方给)。
    static func noteSwitch(_ frame: Frame, last: Last?, switched: inout Switch?) {
        guard let title = frame.title, !title.isEmpty, let elapsed = frame.elapsed, let at = frame.timestamp,
              let last, last.title != title, at > last.at else { return }
        switched = Switch(title: title, at: at, stopped: (frame.rate ?? 0) == 0 && frame.playing != true && elapsed == 0,
                          loaded: (frame.duration ?? 0) > 0)
    }

    private static func isStartAnchor(_ frame: Frame) -> Bool {
        guard let elapsed = frame.elapsed, let rate = frame.rate else { return false }
        return rate > 0 && frame.playing == true && elapsed >= 0 && elapsed <= lateStartMaxElapsed
    }

    private static func isLateStart(_ at: Date) -> Bool {
        lateStarts.contains { MediaControlMicros.sameInstant($0, at) }
    }

    /// 这个时刻是不是认成晚到、挪过的那份开播锚点。
    public static func isLateStartFrame(_ timestamp: Date?) -> Bool {
        guard let timestamp else { return false }
        lock.lock()
        defer { lock.unlock() }
        return isLateStart(timestamp.addingTimeInterval(lateStartSecs))
    }

    private static func noteLateStart(_ at: Date) {
        if !isLateStart(at) { lateStarts = Array((lateStarts + [at]).suffix(rememberedSeeks)) }
    }

    /// Lyrimuse 往系统当前会话发了一条 media-control 指令:跳转的记下目标和时刻,认跳转帧是谁跳的(`seekedWhilePlaying`)。
    public static func noteCommandSent(_ command: String, arguments: [String], at: Date = Date()) {
        guard command == "seek", let target = arguments.first.flatMap(Double.init) else { return }
        lock.lock()
        commandSeeks = Array((commandSeeks + [CommandSeek(target: target, at: at)]).suffix(rememberedSeeks))
        lock.unlock()
    }

    /// 这个锚点时刻是不是挪过的恢复晚锚点。时间戳经微秒字符串转过一道,按 2 微秒以内算同一个。
    public static func isLateResumeFrame(_ timestamp: Date?) -> Bool {
        guard let timestamp else { return false }
        lock.lock()
        defer { lock.unlock() }
        return lateResumes.contains { MediaControlMicros.sameInstant($0.at, timestamp) }
    }

    /// 进度是这个值、挪过时刻还不到 `lateResumeAdoptWindowSecs` 的那份恢复晚锚点的时刻;没有为 nil。
    public static func lateResumeAnchor(elapsed: Double?, now: Date) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return recentAnchor(in: lateResumes, elapsed: elapsed, now: now)
    }

    /// 进度是这个值、挪过时刻还不到 `lateResumeAdoptWindowSecs` 的那份跳转帧的时刻;没有为 nil。Lyrimuse 自己发的跳转在发出那一刻
    /// 就按目标重锚了(`LocalPlaybackSource.seek(toMs:)`),真起点在这一帧挪过之后,两者差在伺服门槛以下,位置那一侧读到它要对齐一次。
    public static func seekAnchor(elapsed: Double?, now: Date) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return recentAnchor(in: seekAnchors, elapsed: elapsed, now: now)
    }

    private static func recentAnchor(in anchors: [(at: Date, elapsed: Double)], elapsed: Double?, now: Date) -> Date? {
        guard let elapsed else { return nil }
        return anchors.last {
            abs($0.elapsed - elapsed) < 0.0005 && now.timeIntervalSince($0.at) >= 0 && now.timeIntervalSince($0.at) <= lateResumeAdoptWindowSecs
        }?.at
    }

    /// 放着歌跳转的那一帧、单曲循环回到开头那一帧时刻往后挪。`frame` 是原样报的(记住的那份按它算),`normalized` 是前面几步
    /// 整理过的:前面已经挪过时刻的(续播跳转、恢复晚锚点)不再挪。`commandSeeks` 是 Lyrimuse 最近发出的跳转指令,对得上的按指令挪。
    /// 纯函数(状态由调用方给),selftest 覆盖。
    public static func seekedWhilePlaying(_ frame: Frame, normalized: Frame, last: inout Last?,
                                          commandSeeks: [CommandSeek] = []) -> Frame {
        shiftedAnchor(frame, normalized: normalized, last: &last, detectsSeeks: true, commandSeeks: commandSeeks)
    }

    /// 这一份跳转帧往后挪多少:对得上 Lyrimuse 发出的跳转指令(进度离目标、时刻离发出都够近)按指令的挪,对不上的按界面上点的挪。
    public static func seekLead(elapsed: Double, at: Date, commandSeeks: [CommandSeek]) -> TimeInterval {
        let byCommand = commandSeeks.contains {
            let sinceSent = at.timeIntervalSince($0.at)
            return abs($0.target - elapsed) <= commandSeekTargetSlackSecs
                && sinceSent >= -commandSeekEarlySecs && sinceSent <= commandSeekWindowSecs
        }
        return byCommand ? seekFrameLeadSecs : tappedSeekFrameLeadSecs
    }

    /// Mac 版:只认单曲循环回到开头那一帧。纯函数(状态由调用方给),selftest 覆盖。
    public static func restartedLoop(_ frame: Frame, last: inout Last?) -> Frame {
        shiftedAnchor(frame, normalized: frame, last: &last, detectsSeeks: false)
    }

    private static func shiftedAnchor(_ frame: Frame, normalized: Frame, last: inout Last?, detectsSeeks: Bool,
                                      commandSeeks: [CommandSeek] = []) -> Frame {
        guard let title = frame.title, !title.isEmpty, let elapsed = frame.elapsed, let at = frame.timestamp else { return normalized }
        let rate = normalized.rate ?? 0
        if let known = last {
            if let seen = known.seeks.first(where: { MediaControlMicros.sameInstant($0.at, at) }) {
                return shifted(normalized, to: at.addingTimeInterval(seen.lead))
            }
            if known.loops.contains(where: { MediaControlMicros.sameInstant($0, at) }) { return shifted(normalized, to: at.addingTimeInterval(loopRestartLeadSecs)) }
            if at <= known.at { return normalized }
        }
        var seek = false
        var loop = false
        if let known = last, known.title == title, rate > 0, normalized.timestamp == frame.timestamp {
            let predicted = known.elapsed + at.timeIntervalSince(known.at) * known.rate
            if detectsSeeks, elapsed >= 1 { seek = abs(elapsed - predicted) > seekJumpSecs }
            loop = restartsLoop(elapsed: elapsed, duration: frame.duration, known: known, predicted: predicted)
        }
        var seeks = last?.seeks ?? []
        var loops = last?.loops ?? []
        let lead = seek ? seekLead(elapsed: elapsed, at: at, commandSeeks: commandSeeks) : 0
        if seek { seeks = Array((seeks + [SeekFrame(at: at, lead: lead)]).suffix(rememberedSeeks)) }
        if loop { loops = Array((loops + [at]).suffix(rememberedSeeks)) }
        last = Last(title: title, elapsed: elapsed, at: at, rate: rate, duration: frame.duration, seeks: seeks, loops: loops)
        if seek { return shifted(normalized, to: at.addingTimeInterval(lead)) }
        if loop { return shifted(normalized, to: at.addingTimeInterval(loopRestartLeadSecs)) }
        return normalized
    }

    /// 同一首在放的这一帧是不是单曲循环回到了开头:进度报 0,上一帧在放、推到这一刻正好放到它的结尾,两帧时长一样
    /// (两步式换歌那份带的是下一首的时长)。没有时长的一律不算。
    private static func restartsLoop(elapsed: Double, duration: Double?, known: Last, predicted: Double) -> Bool {
        guard elapsed == 0, known.rate > 0, let duration, let previous = known.duration,
              abs(predicted - previous) <= loopRestartWindowSecs else { return false }
        return abs(duration - previous) <= MediaControlClient.resetAnchorDurationToleranceSecs
    }

    private static func shifted(_ frame: Frame, to timestamp: Date) -> Frame {
        var out = frame
        out.timestamp = timestamp
        return out
    }

    /// 换到听过一半的单集:开播整帧之后不久同一首跳到上次位置的那一帧,时刻往前挪。纯函数(状态由调用方给),selftest 覆盖。
    public static func resumedJump(_ frame: Frame, start: inout Start?) -> Frame {
        guard let title = frame.title, !title.isEmpty, let elapsed = frame.elapsed, let at = frame.timestamp,
              (frame.rate ?? 0) > 0 else { return frame }
        if elapsed <= 0.1 {
            if start.map({ $0.title != title || at < $0.at || at.timeIntervalSince($0.at) > resumeJumpWindowSecs }) ?? true {
                start = Start(title: title, at: at)
            }
            return frame
        }
        guard elapsed >= 1, let known = start, known.title == title, at > known.at,
              at.timeIntervalSince(known.at) <= resumeJumpWindowSecs else { return frame }
        var out = frame
        out.timestamp = max(known.at, at.addingTimeInterval(-lateResumeJumpSecs))
        return out
    }

    /// 纯函数(状态由调用方给),selftest 覆盖。
    public static func normalized(_ frame: Frame, memory: inout Memory?) -> Frame {
        guard let title = frame.title, !title.isEmpty, let elapsed = frame.elapsed, let at = frame.timestamp else { return frame }
        let stopped = (frame.rate ?? 0) == 0 && frame.playing != true
        if stopped {
            if var known = memory, known.title == title, MediaControlMicros.sameSeconds(known.elapsed, elapsed) {
                if at < known.since { known.since = at }
                if at.timeIntervalSince(known.since) >= resumeGapSecs {
                    if known.resumedAt.map({ at < $0 }) ?? true { known.resumedAt = at }
                    memory = known
                    var out = frame
                    out.rate = 1
                    out.playing = true
                    return out
                }
                memory = known
            } else {
                memory = Memory(title: title, elapsed: elapsed, since: at)
            }
            return frame
        }
        guard let known = memory, known.title == title, let resumedAt = known.resumedAt,
              elapsed >= known.elapsed, elapsed - known.elapsed <= lateResumeElapsedSlackSecs,
              at > resumedAt, at.timeIntervalSince(resumedAt) <= lateResumeFrameWindowSecs else { return frame }
        var out = frame
        out.timestamp = max(resumedAt, at.addingTimeInterval(-lateResumeFrameSecs))
        return out
    }

    /// 事件流合并状态里的速率、在放、时刻换成整理过的,概念版拼在一起的歌名拆开,别的键原样留着。
    public static func normalizedFields(_ fields: [String: Any]) -> [String: Any] {
        let bundleID = fields["bundleIdentifier"] as? String
        guard normalizes(bundleID: bundleID) else { return fields }
        var fields = fields
        if let names = KugouLiteNowPlaying.split(title: fields["title"] as? String, artist: fields["artist"] as? String,
                                                 bundleID: bundleID) {
            fields["title"] = names.title
            fields["artist"] = names.artist
        }
        let raw = Frame(title: fields["title"] as? String, elapsed: (fields["elapsedTime"] as? NSNumber)?.doubleValue,
                        timestamp: MediaControlClient.parseTimestamp(fields["timestamp"] as? String),
                        rate: (fields["playbackRate"] as? NSNumber)?.doubleValue, playing: fields["playing"] as? Bool,
                        duration: (fields["duration"] as? NSNumber)?.doubleValue)
        let frame = normalized(raw, bundleID: bundleID)
        guard frame != raw else { return fields }
        var out = fields
        out["playbackRate"] = frame.rate
        out["playing"] = frame.playing
        if frame.timestamp != raw.timestamp, let at = frame.timestamp {
            out["timestamp"] = MediaControlMicros.timestampString(at.timeIntervalSince1970 * 1_000_000)
        }
        return out
    }

    /// 单问会话那一份(整份 JSON 载荷,解出来的快照字段不能改)换成整理过的:速率、在放、锚点时刻,以及按它们重算的此刻进度
    /// (`elapsedTime`,helper 按报上来的速率外推过),概念版拼在一起的歌名拆开。不是酷狗(`normalizes`)报的、解不开的原样交回。
    public static func normalizedPayload(_ data: Data, now: Date = Date()) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let bundleID = object["bundleIdentifier"] as? String, normalizes(bundleID: bundleID) else { return data }
        var renamed = false
        if let names = KugouLiteNowPlaying.split(title: object["title"] as? String, artist: object["artist"] as? String,
                                                 bundleID: bundleID) {
            object["title"] = names.title
            object["artist"] = names.artist
            renamed = true
        }
        guard let anchor = (object["anchorElapsedTime"] as? NSNumber)?.doubleValue,
              let seconds = (object["timestamp"] as? NSNumber)?.doubleValue else {
            return renamed ? SafeSerialization.jsonData(object) ?? data : data
        }
        let raw = Frame(title: object["title"] as? String, elapsed: anchor, timestamp: Date(timeIntervalSince1970: seconds),
                        rate: (object["playbackRate"] as? NSNumber)?.doubleValue, playing: object["playing"] as? Bool,
                        duration: (object["duration"] as? NSNumber)?.doubleValue)
        let frame = normalized(raw, bundleID: bundleID)
        guard frame != raw, let at = frame.timestamp else { return renamed ? SafeSerialization.jsonData(object) ?? data : data }
        object["playbackRate"] = frame.rate
        object["playing"] = frame.playing
        object["timestamp"] = at.timeIntervalSince1970
        if (frame.rate ?? 0) > 0 { object["elapsedTime"] = anchor + max(0, now.timeIntervalSince(at)) }
        return SafeSerialization.jsonData(object) ?? data
    }

    /// 测试用:清掉共用状态。
    public static func resetForTesting() {
        lock.lock()
        memory = nil
        start = nil
        last = nil
        macLast = nil
        switched = nil
        lateStarts = []
        reportedAt = nil
        lateResumes = []
        commandSeeks = []
        seekAnchors = []
        lock.unlock()
    }
}
