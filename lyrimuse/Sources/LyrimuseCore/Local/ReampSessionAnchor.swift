import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "reamp-anchor")

/// Reamp 开播、换歌、从头重放、恢复播放之后约 0.5~0.6 秒给系统会话补一份锚点,这份的位置有时没跟上:停在出声起点后不到 0.1 秒,
/// 时刻却是补报那一刻的,之后整首不再更正,屏上一直慢 0.4~0.54 秒。补报之前它先翻一次「在放」(那一行还带着旧锚点),那一刻就是出声起点:
/// 新锚点比它晚 `lateGapRange`、位置又没走够这一截的,时刻往前挪到「起点 + 这一截」对得上。从头放的起点是 0;暂停着换歌时 1.x
/// 从上一首停下的位置接着放新歌,起点是暂停期间报的那个位置。放着歌按下一首时 1.x 有时连「在放」都不翻,换歌那份位置落在
/// `unsignalledElapsedRange` 里的按固定的 `unsignalledStartSecs` 算。拖动的那份也可能报零点零几秒,它前面没有翻「在放」、歌名也没变,不动。
/// 见 02 章决策 441。
public enum ReampSessionAnchor {
    /// 流里的一份锚点:位置和时刻(1970 年起的秒数)。
    public struct Anchor: Equatable, Sendable {
        public var elapsed: Double
        public var at: Double
        public init(elapsed: Double, at: Double) {
            self.elapsed = elapsed
            self.at = at
        }

        func same(_ other: Anchor) -> Bool {
            MediaControlMicros.sameSeconds(at, other.at) && MediaControlMicros.sameSeconds(elapsed, other.elapsed)
        }
    }

    /// 流里的一行:`playing` 是这一行之后在不在放,`started` 是这一行从停着变成在放。
    public struct Line: Equatable, Sendable {
        public var title: String
        public var anchor: Anchor?
        public var playing: Bool
        public var started: Bool
        public var arrivedAt: Double
        public init(title: String, anchor: Anchor?, playing: Bool, started: Bool, arrivedAt: Double) {
            self.title = title
            self.anchor = anchor
            self.playing = playing
            self.started = started
            self.arrivedAt = arrivedAt
        }
    }

    public struct State: Equatable, Sendable {
        /// 上一份锚点和它那一行的歌名。
        public var last: Anchor?
        public var title: String?
        /// 暂停期间报的停住位置。
        public var parked: Double?
        /// 最近一次翻「在放」的到达时刻,和那时停着的位置。
        public var startedAt: Double?
        public var base: Double?
        /// 认出没跟上的那一份,和它的时刻要往前挪多少。
        public var late: Anchor?
        public var lead: Double = 0
        public init() {}
    }

    /// 补报的锚点比翻「在放」晚到这个区间(实测 0.49~0.61 秒)。更早的跟着那一刻一起到、本来就准;更晚的是之后的定期补报。
    public static let lateGapRange: ClosedRange<Double> = 0.35...0.9
    /// 位置比应有的少这么多以上才算没跟上;跟上的差不到 0.03 秒。
    public static let lateMinSecs: Double = 0.15
    /// 位置比起点少这么多以内也算从起点报的。
    public static let baseToleranceSecs: Double = 0.02
    /// 没翻「在放」就换歌的那份:位置在这里面算没跟上(实测 0.092、0.113),这一刻真实已经放了 `unsignalledStartSecs`(实测 0.515、0.519)。
    public static let unsignalledElapsedRange: ClosedRange<Double> = 0.03...0.2
    public static let unsignalledStartSecs: Double = 0.515

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    /// 放着时新到的一份锚点(`line.anchor`)少报了多少,没少报为 0。纯函数,selftest 覆盖。
    public static func shortfall(_ line: Line, state: State) -> Double {
        guard let anchor = line.anchor else { return 0 }
        if let startedAt = state.startedAt, anchor.at - startedAt <= lateGapRange.upperBound {
            let gap = anchor.at - startedAt
            guard lateGapRange.contains(gap) else { return 0 }
            for base in [0, state.base].compactMap({ $0 }) where anchor.elapsed >= base - baseToleranceSecs {
                let missing = base + gap - anchor.elapsed
                if missing >= lateMinSecs { return missing }
            }
            return 0
        }
        guard let title = state.title, state.last != nil, title != line.title, !line.started,
              unsignalledElapsedRange.contains(anchor.elapsed) else { return 0 }
        return unsignalledStartSecs - anchor.elapsed
    }

    /// 翻「在放」之后来的这份锚点是准时的:它之后不会再有补报(98 段录制里 18 份,后面都没有第二份),再来的是跳转,起播记录用不着了。
    /// 跟着停住位置走,或者从 0 起跟着翻「在放」那一刻走(暂停着换歌,2.1.0),都算准时。1.7.0 暂停着换歌时先报的那份「从 0 起」位置
    /// 正好是 0,后面还有一份,不算。纯函数,selftest 覆盖。
    static func settlesStart(_ anchor: Anchor, state: State) -> Bool {
        guard let startedAt = state.startedAt, anchor.at >= startedAt else { return false }
        if anchor.elapsed >= (state.base ?? 0) - baseToleranceSecs { return true }
        return anchor.elapsed > 0 && abs(anchor.at - startedAt - anchor.elapsed) < lateMinSecs
    }

    /// Lyrimuse 自己发了跳转:清掉起播记录,之后那份位置不再当没跟上的补报。
    static func noteOwnSeek() {
        lock.lock()
        defer { lock.unlock() }
        state.startedAt = nil
        state.base = nil
    }

    /// 会话换成别家(`emptiedAt` 为 nil)或空了之后的状态:认出的那份留着(焦点还回来、单问那份还会读到它),别的重来;空了的,
    /// 之后来的第一份按那一刻起算(自己刚接手)。纯函数,selftest 覆盖。
    public static func left(_ state: State, emptiedAt: Double?) -> State {
        var out = State()
        out.late = state.late
        out.lead = state.lead
        out.startedAt = emptiedAt
        return out
    }

    /// 流里来 Reamp 的一行之后的状态。纯函数,selftest 覆盖。
    public static func next(_ state: State, line: Line) -> State {
        var out = state
        let fresh = line.anchor.map { anchor in !(state.last?.same(anchor) ?? false) } ?? false
        if !line.playing {
            out.startedAt = nil
            out.base = nil
            // 停下那一行带的还是在放时那份锚点,之后换过的才是停住位置。
            if fresh, state.title == line.title { out.parked = line.anchor?.elapsed }
        } else if fresh {
            let missing = shortfall(line, state: state)
            if let anchor = line.anchor, missing > 0 {
                out.late = anchor
                out.lead = missing
            } else if let anchor = line.anchor, settlesStart(anchor, state: state) {
                out.startedAt = nil
                out.base = nil
            }
            out.parked = nil
        }
        if line.started {
            out.startedAt = line.arrivedAt
            out.base = state.parked
        }
        if let anchor = line.anchor { out.last = anchor }
        out.title = line.title
        return out
    }

    /// stream watcher 每行调一次(`merged` 是合并之后的状态)。
    static func noteStreamLine(merged: [String: Any], wasPlaying: Bool?, playing: Bool?, arrivedAt: Date) {
        let owner = merged["bundleIdentifier"] as? String
        let arrived = arrivedAt.timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        guard owner == PlaybackPlayer.reamp.bundleIdentifier else {
            state = left(state, emptiedAt: owner == nil ? arrived : nil)
            return
        }
        let at = (merged["timestamp"] as? String).flatMap(MyGoSessionAnchor.seconds)
        let elapsed = (merged["elapsedTime"] as? NSNumber)?.doubleValue
        var anchor: Anchor?
        if let at, let elapsed { anchor = Anchor(elapsed: elapsed, at: at) }
        let line = Line(title: merged["title"] as? String ?? "", anchor: anchor, playing: playing == true,
                        started: playing == true && wasPlaying == false, arrivedAt: arrived)
        adopt(next(state, line: line))
    }

    /// 换上新状态,新认出一份没跟上的就记一行。拿着 `lock` 时调。
    private static func adopt(_ new: State) {
        let before = state.late
        state = new
        if let late = new.late, late != before {
            logger.notice("reamp anchor: position \(late.elapsed, format: .fixed(precision: 3)) lagging, moved \(new.lead, format: .fixed(precision: 3))s earlier")
        }
    }

    /// 轮询或单问读到一份事件流没报过的锚点(流偶尔漏一行)之后的状态:翻过「在放」的按同一套算法判,认出来就记下;
    /// 读到的那份没带歌名,没翻「在放」就换歌的认不出。纯函数,selftest 覆盖。
    public static func polled(_ state: State, elapsed: Double?, at: Double) -> State {
        guard let elapsed else { return state }
        let anchor = Anchor(elapsed: elapsed, at: at)
        let line = Line(title: state.title ?? "", anchor: anchor, playing: true, started: false, arrivedAt: at)
        let missing = shortfall(line, state: state)
        guard missing > 0 else { return state }
        var out = state
        out.late = anchor
        out.lead = missing
        return out
    }

    /// 读到的这份锚点该用的时刻(见 `polled`、`moved`)。
    private static func settled(elapsed: Double?, at: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        adopt(polled(state, elapsed: elapsed, at: at))
        return moved(elapsed: elapsed, at: at, state: state)
    }

    /// 解码到的这份锚点该用的时刻:认出没跟上的那一份往前挪,别的原样。纯函数,selftest 覆盖。
    public static func moved(elapsed: Double?, at: Double, state: State) -> Double {
        guard let elapsed, let late = state.late, late.same(Anchor(elapsed: elapsed, at: at)) else { return at }
        return at - state.lead
    }

    /// 同一个位置、时刻从 `from` 变成更早的 `to`:是同一份锚点挪过之后的样子。
    public static func isMoved(bundleID: String?, from: String, to: String) -> Bool {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier, let from = MyGoSessionAnchor.seconds(from),
              let to = MyGoSessionAnchor.seconds(to) else { return false }
        return to < from
    }

    /// 解码系统会话时调:不是 Reamp 的原样交回。
    public static func shifted(bundleID: String?, elapsed: Double?, timestamp: String?) -> String? {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier, let at = timestamp.flatMap(MyGoSessionAnchor.seconds) else { return timestamp }
        let out = settled(elapsed: elapsed, at: at)
        return out == at ? timestamp : MediaControlMicros.timestampString((out * 1_000_000).rounded()) ?? timestamp
    }

    /// 焦点被别的 App 占着时按 bundle id 单问到的那份(helper 的 JSON):同一套挪法,推到此刻的位置一起补上。不是 Reamp、不用挪的原样交回。
    public static func shiftedPayload(_ data: Data) -> Data {
        guard data.range(of: Data(PlaybackPlayer.reamp.bundleIdentifier.utf8)) != nil,
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["bundleIdentifier"] as? String == PlaybackPlayer.reamp.bundleIdentifier,
              let at = (object["timestamp"] as? NSNumber)?.doubleValue else { return data }
        let out = settled(elapsed: (object["anchorElapsedTime"] as? NSNumber)?.doubleValue, at: at)
        guard out != at else { return data }
        object["timestamp"] = out
        if object["playing"] as? Bool == true, let now = (object["elapsedTime"] as? NSNumber)?.doubleValue {
            object["elapsedTime"] = now + at - out
        }
        return SafeSerialization.jsonData(object) ?? data
    }
}
