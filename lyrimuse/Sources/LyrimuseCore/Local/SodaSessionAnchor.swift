import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "soda-anchor")

/// 汽水音乐报给系统会话的开播锚点(位置 0)比真起点晚 `startLagSecs`,播放中不再重报,不改的话整首晚这么多。换歌时它分几份报:
/// 先只换歌名和时刻,歌手、专辑、时长、位置都还是上一首的(`isTorn`),这份只说明换了歌;约 0.53 秒后歌手、时长换成新歌的,位置归 0,
/// 这份是开播锚点,时刻往前挪 `startLagSecs`;之后 `republishWindowSecs` 之内可能把同一份再盖一次时刻,沿用挪好的那份。
/// 有时没有第一份,开播锚点照样晚。汽水两份之间至少隔 0.5 秒:刚报过一份(跳转、曲尾 2.25 秒处的重报)就按下一首,第一份会压到隔满才发
/// (`isHeldBack`),这时连歌手也换了的,第二份晚 `lateStartLagSecs`;位置已经归 0 的,第一份只晚 `heldBackLagSecs`,
/// 后面还有第二份的,第一份晚 `heldBackPairLagSecs`。单曲循环绕回开头同开播;放到半路跳回 0 秒那份时刻是准的,不挪。
/// Lyrimuse 重启后只读得到最后一份,分不出它是不是重报的、是不是跳回去的:挪的量跟开播不同的记进 `AnchorStartCorrectionFile`。
/// 状态由事件流逐帧喂(`noteStreamLine`),轮询读到时只查;流没开时轮询自己喂。轮询会漏掉只活零点几秒的那份,把后面重报的当成开播。
/// 见 02 章决策 454。
public enum SodaSessionAnchor {
    /// 开播锚点比真起点晚多少秒。
    public static let startLagSecs: Double = 0.53
    /// 压后才发、已经带着新歌手的第一份之后,第二份比真起点晚多少秒;同一首第二份连时长也换了的一样(实测 0.58~0.69)。
    public static let lateStartLagSecs: Double = 0.66
    /// 新歌的第一份离上一份不到这么多秒就是压后才发的(实测压后的隔 0.50~0.69 秒,平常的 0.71 秒以上)。
    public static let heldBackMaxGapSecs: Double = 0.70
    /// 压后才发、位置已经归 0 的那份比真起点晚多少秒:没有第二份的(实测 0.21~0.37),和有第二份的(实测 0.13~0.21)。
    public static let heldBackLagSecs: Double = 0.31
    public static let heldBackPairLagSecs: Double = 0.14
    /// 连按两次下一首、中间那首只来得及报歌名时,压后的那份晚多少秒(实测 0.23~0.29,第二份换了时长的除外)。
    public static let heldBackAfterTornLagSecs: Double = 0.26
    /// 连按两次下一首、中间那首已经报了开播锚点时晚多少秒(实测多数 0.43~0.56,少数 0.16~0.21,
    /// 帧里分不出,来不来第二份也说明不了是哪种,按多数取、不改挪)。
    public static let heldBackAfterStartLagSecs: Double = 0.47
    /// 压后的第一份之后这么久之内再来一份算第二份(实测隔 0.53~1.45 秒)。
    public static let heldBackPairMaxGapSecs: Double = 1.6
    /// 开播锚点的位置不超过这么多(多数是 0,实测最大 0.054)。
    public static let startMaxElapsedSecs: Double = 0.2
    /// 同一首的位置 0 锚点离上一份这么久之内算重报、不当跳回开头(实测多数 0.54~4.3 秒,最久 7.8 秒)。
    public static let republishWindowSecs: Double = 10
    /// 同一首又来一份只换了歌名的,晚这么多才算下一份(非会员试听段时长都一样,同歌手同专辑时开播锚点也长这样)。
    public static let tornNextMinSecs: Double = 0.3
    /// 只换了歌名的那份之后这么久还没来下一份,就当它自己是开播锚点。
    public static let tornMaxAgeSecs: Double = 1.2
    /// 上一份锚点推到此刻离曲尾不到这么多算在曲尾:同一首位置 0 的那份算单曲循环绕回。
    public static let nearEndSecs: Double = 2

    /// 系统会话的一帧;`at` 是 1970 年起的秒数。
    public struct Frame: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var duration: Double?
        public var elapsed: Double
        public var at: Double
        public init(title: String, artist: String, album: String, duration: Double?, elapsed: Double, at: Double) {
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.elapsed = elapsed
            self.at = at
        }

        var identity: String { "\(title)|\(artist)|\(album)" }

        func sameAnchor(_ other: Frame) -> Bool {
            identity == other.identity && MediaControlMicros.sameSeconds(elapsed, other.elapsed) && MediaControlMicros.sameSeconds(at, other.at)
        }
    }

    /// 一份开播锚点:读到的那帧,和挪过之后的时刻。
    public struct Start: Equatable, Sendable {
        public var frame: Frame
        public var at: Double
        /// 压后才发的第一份(`isHeldBack`)紧跟着再来一份时改挪这么多;不用改的为 nil。
        public var pairLag: Double?
        public init(frame: Frame, at: Double, pairLag: Double? = nil) {
            self.frame = frame
            self.at = at
            self.pairLag = pairLag
        }
        /// 挪了多少秒。
        public var shift: Double { frame.at - at }
    }

    /// 跨帧要记住的:最近读到的一帧(在走、停着都算),和这一首的开播锚点。
    public struct State: Equatable, Sendable {
        public var last: Frame?
        /// `last` 那一帧在不在走。
        public var lastMoving: Bool
        public var start: Start?
        /// 等着下一份的那份「只换了歌名」。
        public var torn: Frame?
        /// `start` 之前那份开播锚点:事件流已经走到下一帧、轮询手里还是上一份时照它挪。
        public var prior: Start?
        public init(last: Frame? = nil, lastMoving: Bool = false, start: Start? = nil, torn: Frame? = nil, prior: Start? = nil) {
            self.last = last
            self.lastMoving = lastMoving
            self.start = start
            self.torn = torn
            self.prior = prior
        }

        /// 见过的最新一份锚点的时刻。
        var newestAt: Double? { [last?.at, torn?.at].compactMap { $0 }.max() }

        /// 最近一帧的锚点推到 `at` 时离曲尾还有多少秒;停着的不往前推,不知道时长为 nil。
        func remaining(at: Double) -> Double? {
            guard let last, let length = last.duration, length > 0 else { return nil }
            return length - last.elapsed - (lastMoving ? at - last.at : 0)
        }

        func nearEnd(at: Double) -> Bool { remaining(at: at).map { $0 <= nearEndSecs } ?? false }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    /// 换歌的第一份:时长、位置还是上一帧的,歌手和专辑也没换;位置不是 0 的,歌手换没换都算。纯函数,selftest 覆盖。
    public static func isTorn(_ frame: Frame, after last: Frame?) -> Bool {
        guard let last, frame.at > last.at, frame.title != last.title else { return false }
        return MediaControlMicros.sameSeconds(frame.duration, last.duration) && MediaControlMicros.sameSeconds(frame.elapsed, last.elapsed)
            && (sameCredits(frame, last) || frame.elapsed > startMaxElapsedSecs)
    }

    /// 新歌的第一份是不是压后才发的:上一份在走、离它太近。纯函数,selftest 覆盖。
    static func isHeldBack(_ at: Double, after previous: Double?, moving: Bool) -> Bool {
        guard moving, let previous else { return false }
        return (0..<heldBackMaxGapSecs).contains(at - previous)
    }

    private static func sameCredits(_ a: Frame, _ b: Frame) -> Bool { a.artist == b.artist && a.album == b.album }

    /// 这一帧交出去的位置、时刻(秒),和要记下的状态。`moving` 是这一帧在走;`recorded` 是上一个进程给这份锚点挪的量,没有为 nil。
    /// 纯函数,selftest 覆盖。
    public static func fill(_ frame: Frame, moving: Bool, now: Double, recorded: Double? = nil, state: State)
        -> (elapsed: Double, at: Double, state: State) {
        var next = state
        if let newest = state.newestAt, frame.at < newest, newest <= now + 1 {
            // 流和轮询各读各的,晚到的旧帧不改状态;见过的时刻比现在还晚是系统时钟往回调过,重新开始认。
            let known = [state.start, state.prior].compactMap { $0 }.first { $0.frame.sameAnchor(frame) }
            return (frame.elapsed, known?.at ?? frame.at, state)
        }
        let torn = isTorn(frame, after: state.last)
        // 只换了歌名的那份不记成最近一帧,下一次读到它还认得出来;同一首再来的一份就是开播锚点,不等。
        let second = state.torn.map { $0.identity == frame.identity && frame.at - $0.at >= tornNextMinSecs } ?? false
        if torn, !second, now - frame.at < tornMaxAgeSecs {
            next.torn = frame
            return (0, frame.at, next)
        }
        next.torn = nil
        next.last = frame
        next.lastMoving = moving
        guard moving, torn || frame.elapsed <= startMaxElapsedSecs else {
            // 暂停先报一行停了、锚点还是开播那份的,留着。
            if !(state.start?.frame.sameAnchor(frame) ?? false) {
                next.start = nil
                next.prior = state.start ?? state.prior
            }
            return (frame.elapsed, frame.at, next)
        }
        if let start = state.start, start.frame.sameAnchor(frame) { return (torn ? 0 : frame.elapsed, start.at, next) }
        var at = frame.at - startLagSecs
        var pairLag: Double?
        if let last = state.last, last.identity == frame.identity {
            if state.start == nil || state.start?.pairLag != nil, let old = last.duration, let new = frame.duration,
               !MediaControlMicros.sameSeconds(old, new), frame.at - last.at <= republishWindowSecs {
                // 第一份还带着上一首的时长,时刻信不过;换了时长的这份才定得下起点。
                at = frame.at - lateStartLagSecs
            } else if let start = state.start, start.frame.identity == frame.identity,
               frame.at - start.frame.at <= republishWindowSecs {
                at = start.at
                if let lag = start.pairLag, frame.at - start.frame.at <= heldBackPairMaxGapSecs { at = start.frame.at - lag }
            } else if !state.nearEnd(at: frame.at) {
                at = frame.at
            }
        } else if state.last == nil, let recorded {
            at = frame.at - recorded
        } else if let last = state.last {
            // 上一份同名、歌手不同的,是连按两次时带着中间那首歌手的「只换了歌名」,这份照开播挪。
            if let first = state.torn, first.title == frame.title {
                if first.identity == frame.identity, !sameCredits(first, last), isHeldBack(first.at, after: last.at, moving: state.lastMoving) { at = frame.at - lateStartLagSecs }
            } else if last.title != frame.title, isHeldBack(frame.at, after: state.newestAt, moving: state.lastMoving) {
                if state.torn != nil {
                    at = frame.at - heldBackAfterTornLagSecs
                    pairLag = heldBackAfterTornLagSecs
                } else {
                    at = frame.at - (state.start == nil ? heldBackLagSecs : heldBackAfterStartLagSecs)
                    pairLag = state.start == nil ? heldBackPairLagSecs : heldBackAfterStartLagSecs
                }
            }
        }
        next.start = Start(frame: frame, at: at, pairLag: pairLag)
        next.prior = state.start ?? state.prior
        return (torn ? 0 : frame.elapsed, at, next)
    }

    /// Lyrimuse 自己发了跳转:之后位置 0 的那份是跳过去的,不再当开播锚点的重报。
    public static func noteOwnSeek() {
        lock.lock()
        defer { lock.unlock() }
        state.start = nil
    }

    // MARK: - 重启后接着挪

    /// 记录从哪读、写到哪;自测换成内存里的一份,别写进真实数据目录。
    public struct RecordStore {
        var read: () -> AnchorStartCorrectionRecord?
        var write: (AnchorStartCorrectionRecord) -> Void
        public init(read: @escaping () -> AnchorStartCorrectionRecord?, write: @escaping (AnchorStartCorrectionRecord) -> Void) {
            self.read = read
            self.write = write
        }
        public static let file = RecordStore(read: { AnchorStartCorrectionFile.read() }, write: { AnchorStartCorrectionFile.write($0) })
    }
    nonisolated(unsafe) private static var store = RecordStore.file
    nonisolated(unsafe) private static var record: AnchorStartCorrectionRecord?
    nonisolated(unsafe) private static var recordLoaded = false

    /// 回到刚启动的样子,记录改从 `store` 读写。只给自测用。
    public static func restart(store: RecordStore) {
        lock.lock()
        defer { lock.unlock() }
        self.store = store
        state = State()
        record = nil
        recordLoaded = false
    }

    /// 记下的那份按这把键比对;时刻是播放器报的原样。
    public static func recordKey(_ frame: Frame) -> String {
        "soda-start|\(frame.identity)|\(String(format: "%.3f|%.3f", frame.elapsed, frame.at))"
    }

    /// 要不要记:挪的量跟开播那份不一样的才记,一样的重启后照规则就挪得对。纯函数,selftest 覆盖。
    public static func needsRecord(_ start: Start) -> Bool { abs(start.shift - startLagSecs) > 0.001 }

    /// 上一个进程给这份锚点挪的量;不是同一份为 nil。纯函数,selftest 覆盖。
    public static func recordedShift(_ record: AnchorStartCorrectionRecord?, frame: Frame) -> Double? {
        guard let record, record.bundleID == PlaybackPlayer.soda.bundleIdentifier, record.anchorKey == recordKey(frame),
              (0...(startLagSecs + republishWindowSecs)).contains(record.correctionSecs) else { return nil }
        return record.correctionSecs
    }

    // MARK: - 接线

    /// 事件流每行调一次(`merged` 是合并之后的状态),让状态机逐帧走。
    static func noteStreamLine(merged: [String: Any], arrivedAt: Date) {
        guard let bundleID = merged["bundleIdentifier"] as? String, bundleID == PlaybackPlayer.soda.bundleIdentifier else { return }
        func number(_ key: String) -> Double? { (merged[key] as? NSNumber)?.doubleValue }
        _ = filled(bundleID: bundleID, title: merged["title"] as? String, artist: merged["artist"] as? String, album: merged["album"] as? String,
                   playing: merged["playing"] as? Bool, elapsed: number("elapsedTime"), timestamp: merged["timestamp"] as? String,
                   rate: number("playbackRate"), duration: number("duration"), now: arrivedAt)
    }

    /// 解码系统会话时调:不是汽水的原样交回,停着的不挪。
    public static func filled(bundleID: String?, title: String?, artist: String?, album: String?, playing: Bool?,
                              elapsed: Double?, timestamp: String?, rate: Double?, duration: Double?, now: Date = Date())
        -> (elapsed: Double?, timestamp: String?) {
        guard bundleID == PlaybackPlayer.soda.bundleIdentifier, let elapsed,
              let at = timestamp.flatMap(MyGoSessionAnchor.seconds) else { return (elapsed, timestamp) }
        let frame = Frame(title: title ?? "", artist: artist ?? "", album: album ?? "", duration: duration, elapsed: elapsed, at: at)
        let moving = (rate ?? (playing == true ? 1 : 0)) > 0 && playing != false
        lock.lock()
        if !recordLoaded {
            recordLoaded = true
            record = store.read()
        }
        let before = state.start
        let out = fill(frame, moving: moving, now: now.timeIntervalSince1970, recorded: recordedShift(record, frame: frame), state: state)
        state = out.state
        var writing: AnchorStartCorrectionRecord?
        if let start = state.start, start != before {
            logger.notice("start anchor: \(frame.title, privacy: .public) moved back \(start.shift, format: .fixed(precision: 3))s")
            if needsRecord(start), recordedShift(record, frame: frame) == nil {
                writing = AnchorStartCorrectionRecord(bundleID: PlaybackPlayer.soda.bundleIdentifier, anchorKey: recordKey(frame),
                                                      correctionSecs: start.shift, writtenAtMs: Int64(now.timeIntervalSince1970 * 1000))
                record = writing
            }
        }
        let write = store.write
        lock.unlock()
        if let writing { write(writing) }
        guard out.at != at else { return (out.elapsed, timestamp) }
        return (out.elapsed, MediaControlMicros.timestampString(out.at * 1_000_000) ?? timestamp)
    }

    /// 焦点被别的 App 占着时按 bundle id 单问到的那份:锚点(1970 年起的秒数)过主路同一套挪法,返回推到 `now` 的位置;
    /// 没在走、缺锚点为 nil(照单问那份原样用)。
    public static func probedPosition(title: String?, artist: String?, album: String?, playing: Bool?, elapsed: Double?, anchorAt: Double?,
                               rate: Double?, duration: Double?, now: Date) -> Double? {
        let raw = anchorAt.flatMap { MediaControlMicros.timestampString($0 * 1_000_000) }
        let out = filled(bundleID: PlaybackPlayer.soda.bundleIdentifier, title: title, artist: artist, album: album, playing: playing,
                         elapsed: elapsed, timestamp: raw, rate: rate, duration: duration, now: now)
        guard let position = MyGoSessionAnchor.position(elapsed: out.elapsed, timestamp: out.timestamp, rate: rate,
                                                        playing: playing, now: now) else { return nil }
        guard let duration, duration > 0 else { return position }
        return min(position, duration)
    }
}
