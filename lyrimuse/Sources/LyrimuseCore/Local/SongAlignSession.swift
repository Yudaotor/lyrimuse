import Foundation

/// 对着一首歌听一轮:每窗识别完交一次票,两窗算出的差值一致才下结论;下了结论过一阵再核一次,后半段差值变了就从那里起换一个值。
/// 差值都是「播放位置 − 歌词时间」(秒),跟从哪放、拖没拖动无关,所以拖动以后前面几窗的票照样算数。
/// 纯值类型,不碰时钟和声音,selftest 覆盖。见 02 章决策 455。
public struct SongAlignSession: Equatable, Sendable {
    public enum Trigger: String, Equatable, Sendable {
        /// 用户点了「听声音对齐」。
        case button
        /// 可疑时自动听。
        case auto
    }

    public enum Step: Equatable, Sendable {
        /// 还要接着听。
        case more
        /// 该挪:从播放位置 `from`(秒)起差 `diff` 秒。头一次下结论时 `from` 是 0,整首都按它。
        case move(diff: Double, from: Double)
        /// 屏上的歌词已经对得上,不用挪。
        case fine
        /// 听够了还是看不出。
        case unclear
        /// 复核完了,以后不用再听。
        case finished
    }

    public enum Phase: Equatable, Sendable {
        case searching
        /// 有了结论,放到离 `after`(秒)30 秒以外再听。
        case resting(after: Double)
        case checking
        case done
    }

    /// 两窗的差值相差不超过这么多秒才算一致。
    public static let agreement = 0.35
    /// 找结论、复核各最多听多少窗(12 秒一窗、每 10 秒一窗,约 90 秒和 60 秒)。
    static let searchWindows = 8
    static let checkWindows = 5
    public static let restSecs = 30.0
    /// 差得不到这么多秒算小挪动,另要行首的差值作证:歌手拖长的字、词内估出来的时间会让整窗偏一点,行首的时间不受这个影响。
    static let smallMove = 1.0
    /// 行首的差值要朝同一边、至少有门槛的这么多倍。
    static let lineShare = 0.75
    /// 复核时差出这么多秒才算换了一段。
    static let driftSecs = 0.6
    /// 一首歌里最多换这么多次。
    static let maximumMoves = 4

    public let trigger: Trigger
    public let wordTimed: Bool
    public private(set) var phase = Phase.searching
    private let searchBudget: Int
    private var windows = 0
    private var moves = 0
    private var seen: [Reading] = []
    /// 现在认定的差值。
    private var settled: Double?

    private struct Reading: Equatable, Sendable {
        let diff: Double
        let from: Double
        /// 这一窗行首的差值;行首不够两行就没有。
        let lineDiff: Double?
    }

    /// `introSecs`:此刻离第一句歌词还有多少秒,前奏长的多听一会儿。
    public init(trigger: Trigger, wordTimed: Bool, introSecs: Double = 0) {
        self.trigger = trigger
        self.wordTimed = wordTimed
        searchBudget = max(Self.searchWindows, Int(((introSecs + 60 - 12) / 10).rounded(.up)) + 1)
    }

    /// 屏上差到多少秒才值得挪。逐行歌词行首的时间本来就松一些,自动那条没人盯着,都宽一档。
    public var threshold: Double { trigger == .button && wordTimed ? 0.4 : 0.6 }

    /// 又听完一窗。`from` 是这一窗开头的播放位置;`shown` 是这一窗放的时候屏上按多少差值显示(秒,口径同 `diff`)。
    public mutating func note(_ vote: SongSpeechMatch.Vote?, from: Double, shown: Double) -> Step {
        guard phase == .searching || phase == .checking else { return .more }
        windows += 1
        let diff = vote.flatMap { SongSpeechMatch.offset(of: $0, wordTimed: wordTimed) }
        if phase == .checking, let settled, let diff, abs(diff - settled) <= Self.driftSecs {
            phase = .done
            return .finished
        }
        if let diff {
            let agreeing = seen.filter { abs($0.diff - diff) <= Self.agreement }
            let reading = Reading(diff: diff, from: from,
                                  lineDiff: vote.flatMap { $0.lines >= SongSpeechMatch.minimumLines ? $0.lineOffset : nil })
            seen.append(reading)
            if let earlier = agreeing.last {
                let middle = (earlier.diff + diff) / 2
                switch lineVerdict(middle, readings: agreeing + [reading], shown: shown) {
                case .supports: return conclude(middle, from: min(earlier.from, from), end: from, shown: shown)
                case .denies: return conclude(shown, from: min(earlier.from, from), end: from, shown: shown)
                case .unknown: break
                }
            }
        }
        guard windows >= (phase == .searching ? searchBudget : Self.checkWindows) else { return .more }
        let found = phase == .checking
        phase = .done
        return found ? .finished : .unclear
    }

    private enum LineVerdict { case supports, denies, unknown }

    /// 一致的那几窗里,行首的时间支不支持这么挪。
    private func lineVerdict(_ diff: Double, readings: [Reading], shown: Double) -> LineVerdict {
        let move = diff - shown, least = settled == nil ? threshold : Self.driftSecs
        guard wordTimed, abs(move) >= least, abs(move) < Self.smallMove else { return .supports }
        guard let line = SongSpeechMatch.median(readings.compactMap(\.lineDiff)) else { return .unknown }
        let lineMove = line - shown
        return lineMove * move > 0 && abs(lineMove) >= Self.lineShare * least ? .supports : .denies
    }

    private mutating func conclude(_ diff: Double, from: Double, end: Double, shown: Double) -> Step {
        let first = settled == nil
        settled = diff
        seen = []
        windows = 0
        phase = .resting(after: end)
        guard abs(diff - shown) >= (first ? threshold : Self.driftSecs) else { return .fine }
        moves += 1
        if moves >= Self.maximumMoves { phase = .done }
        return .move(diff: diff, from: first ? 0 : from)
    }

    /// 放到这里了,该不该接着听。
    public mutating func resume(at position: Double) {
        if case .resting(let after) = phase, abs(position - after) >= Self.restSecs { phase = .checking }
    }

    /// 用户停掉、换歌:不再听。
    public mutating func stop() { phase = .done }

    public var isListening: Bool { phase == .searching || phase == .checking }
}

/// 什么时候该听。纯函数,selftest 覆盖。见 02 章决策 455。
public enum SongAlignPolicy {
    /// 歌词可疑在哪。
    public enum Suspicion: String, Equatable, Sendable {
        case duration, musicVideo, radio
    }

    /// 歌词那一版的时长跟正在放的差这么多秒以上才算可疑。
    public static let durationGapSecs = 3.0

    public static func suspicion(isRadio: Bool, isMusicVideo: Bool, lyricsSecs: Double?, playingSecs: Double?) -> Suspicion? {
        if isRadio { return .radio }
        if isMusicVideo { return .musicVideo }
        guard let lyricsSecs, let playingSecs, lyricsSecs > 0, playingSecs > 0,
              abs(lyricsSecs - playingSecs) >= durationGapSecs else { return nil }
        return .duration
    }

    public struct Situation: Equatable, Sendable {
        /// 用户点了按钮,这一轮还没结束。
        public var requested = false
        public var autoEnabled = false
        /// 系统有本机识别,这种语言能对、语言包也装好了。
        public var recognizerReady = false
        public var isPlaying = false
        /// 正在放的是歌,有带时间的歌词(播客、有声书、广告、口播、纯音乐都不是)。
        public var hasTimedSong = false
        public var suspicion: Suspicion?
        /// 这首歌用户自己调过(含同一首歌别的写法、电台那一档)。
        public var handTuned = false
        /// 已经得出过结论,或者用户撤回过、几次都没听出来。
        public var settled = false
        /// 有界面、网页或 OBS 页在用歌词,而且没锁屏。
        public var hasAudience = false
        /// 读得到播放器的声音(`TranscriptHearing`)。
        public var canHear = true
        /// 播放位置和歌词头尾(秒)。
        public var position = 0.0
        public var firstLine = 0.0
        public var lastLine = 0.0
        public init() {}
    }

    public enum Mode: Equatable, Sendable {
        /// 不取声、不识别,也不用定时看。
        case off
        /// 现在不用听,这么多秒以后再看一眼。
        case waiting(secs: Double)
        case listening
        /// 该听却读不到声音。
        case deaf
    }

    /// 自动听提前这么多秒开始等第一句;放过最后一句这么多秒就不听了。
    static let leadSecs = 15.0
    static let tailSecs = 10.0

    /// 该不该给这首歌听一轮。`requested` 压过「手调过」「不可疑」「听过了」,压不过放没放、有没有歌词。
    public static func wants(_ s: Situation) -> Bool {
        guard s.recognizerReady, s.isPlaying, s.hasTimedSong else { return false }
        if s.requested { return true }
        return s.autoEnabled && s.suspicion != nil && !s.handTuned && !s.settled && s.hasAudience
    }

    /// 此刻该干什么。`phase` 是这一轮走到哪。
    public static func mode(_ s: Situation, phase: SongAlignSession.Phase) -> Mode {
        guard phase != .done, wants(s) else { return .off }
        // 按钮那一轮下了结论之后,复核只给还在看歌词的人做。
        if phase != .searching, !s.hasAudience { return .off }
        if case .resting(let after) = phase {
            let left = SongAlignSession.restSecs - abs(s.position - after)
            if left > 0 { return .waiting(secs: left) }
        }
        if !s.requested || phase != .searching {
            if s.position > s.lastLine + tailSecs { return .off }
            if s.position < s.firstLine - leadSecs { return .waiting(secs: s.firstLine - leadSecs - s.position) }
        }
        return s.canHear ? .listening : .deaf
    }
}
