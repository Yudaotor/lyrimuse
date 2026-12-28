import Foundation

/// 对着一首歌听一轮:每窗识别完交一次票,两窗算出的差值一致才下结论;之后每放过 30 秒没核过的地方再听一窗,差值变了就从那里起
/// 换一个值,一直核到最后一句。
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
        /// 复核听不出来,保持原样,以后不再听。
        case finished
    }

    public enum Phase: Equatable, Sendable {
        case searching
        /// 有了结论或刚核过,`after`(秒)是最后听的那一窗;放到离听过的各处(`checked`)都有 30 秒的地方再听。
        case resting(after: Double)
        case checking
        case done
    }

    /// 两窗的差值相差不超过这么多秒才算一致。
    public static let agreement = 0.35
    /// 找结论、复核各最多听多少窗(12 秒一窗、每 10 秒一窗,约 90 秒和 60 秒)。
    static let searchWindows = 8
    static let checkWindows = 5
    /// 一窗多长(秒)。
    public static let windowSecs = 12.0
    /// 两窗的开头至少隔开一窗的这么多倍才算各自独立的证据。连着听的两窗隔 0.83 倍;反复拖回同一处听到的是同一段声音。
    static let independence = 0.75
    /// 接着听的下一窗,开头比这一窗晚一窗的这么多倍。
    static let stride = 10.0 / 12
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
    /// 核过的各窗开头的播放位置。离它们 30 秒以内的不用再听:拖回来、单曲循环再放一遍都一样。
    public private(set) var checked: [Double] = []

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

    /// 给一个播放位置,从它往后最早从哪开始听一窗字才够(`SongSpeechMatch.Index.nextSung`):现在就够返回原数,后面都不够是 nil。
    public typealias NextSung = (Double) -> Double?

    /// 又听完一窗。`from` 是这一窗开头的播放位置,`span` 是它在歌里占多少秒(倍速下不等于 `windowSecs`);`shown` 是这一窗放的
    /// 时候屏上按多少差值显示(秒,口径同 `diff`)。复核时碰上间奏不算「听不出来」:字不够的窗不占名额,下一窗字不够就先歇着。
    public mutating func note(_ vote: SongSpeechMatch.Vote?, from: Double, span: Double = windowSecs, shown: Double,
                              nextSung: NextSung = { $0 }) -> Step {
        guard isListening else { return .more }
        if phase == .searching || nextSung(from) == from { windows += 1 }
        let diff = vote.flatMap { SongSpeechMatch.offset(of: $0, wordTimed: wordTimed) }
        if phase == .checking, let settled, let diff {
            // 比的是屏上这一段现在用的数。认定的数跟它差得不多(不够门槛、没挪的那种)时也算数;拖到了另一段就不算。
            let near = [shown] + (abs(settled - shown) <= Self.driftSecs ? [settled] : [])
            if near.contains(where: { abs(diff - $0) <= Self.driftSecs }) {
                rest(after: [from])
                return .more
            }
        }
        if let diff {
            let agreeing = seen.filter { abs($0.diff - diff) <= Self.agreement && abs($0.from - from) >= Self.independence * span }
            let reading = Reading(diff: diff, from: from,
                                  lineDiff: vote.flatMap { $0.lines >= SongSpeechMatch.minimumLines ? $0.lineOffset : nil })
            seen.append(reading)
            if let earlier = agreeing.last {
                let middle = (earlier.diff + diff) / 2
                switch lineVerdict(middle, readings: agreeing + [reading], shown: shown) {
                case .supports: return conclude(middle, windows: [earlier.from, from], shown: shown)
                case .denies: return conclude(shown, windows: [earlier.from, from], shown: shown)
                case .unknown: break
                }
            }
        }
        guard windows >= (phase == .searching ? searchBudget : Self.checkWindows) else {
            let next = from + Self.stride * span
            if phase == .checking, nextSung(next) != next { pauseCheck() }
            return .more
        }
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

    /// `heard` 是得出结论的那两窗的开头,先听的在前。
    private mutating func conclude(_ diff: Double, windows heard: [Double], shown: Double) -> Step {
        let first = settled == nil
        settled = diff
        rest(after: heard)
        guard abs(diff - shown) >= (first ? threshold : Self.driftSecs) else { return .fine }
        moves += 1
        if moves >= Self.maximumMoves { phase = .done }
        return .move(diff: diff, from: first ? 0 : heard.min() ?? 0)
    }

    private mutating func rest(after heard: [Double]) {
        seen = []
        windows = 0
        checked += heard
        phase = .resting(after: heard.last ?? 0)
    }

    /// 已经下过结论。下一个结论只管从它那里起的一段,头一个管整首。
    public var hasConclusion: Bool { settled != nil }

    /// 从 `position` 往后还要放多少秒才到没核过、字又够的地方,0 = 现在就该听,nil = 后面没有了。
    public static func rest(at position: Double, checked: [Double], nextSung: NextSung = { $0 }) -> Double? {
        let checked = checked.sorted()
        var next = position
        while true {
            for at in checked where abs(next - at) < restSecs { next = at + restSecs }
            guard let sung = nextSung(next) else { return nil }
            if sung <= next { return next - position }
            next = sung
        }
    }

    /// 放到这里了,该不该接着听。
    public mutating func resume(at position: Double, nextSung: NextSung = { $0 }) {
        if case .resting = phase, Self.rest(at: position, checked: checked, nextSung: nextSung) == 0 { phase = .checking }
    }

    /// 位置跳了(拖动、单曲循环回到开头):复核中的先歇下,由 `resume` 按新位置重新判。
    public mutating func jumped() { if phase == .checking { pauseCheck() } }

    /// 复核到一半先歇下。投过的票、听过几窗照样算数。
    private mutating func pauseCheck() { phase = .resting(after: checked.last ?? 0) }

    /// 用户停掉、换歌:不再听。
    public mutating func stop() { phase = .done }

    public var isListening: Bool { phase == .searching || phase == .checking }
}

/// 给一首歌听的那一轮:谁要听的、听到哪、什么时候该停。`SongLyricsAligner` 只管取声、识别和定时。
/// 纯值类型,selftest 覆盖。见 02 章决策 455。
public struct SongAlignRound: Equatable, Sendable {
    /// 用户按了按钮、还在等结果。给了结果就清掉:之后的复核不打扰人,读不到声音、听不出来都不说。
    public private(set) var requestedAt: Date?
    public private(set) var session: SongAlignSession?
    /// 按下按钮、自动开始听的那一刻,用户调过几次这首的偏移(`LocalPlaybackSource.heardAlignmentDeclines`)。
    private var declines = 0
    private var failures = 0
    /// 识别连着失败这么多次就不再听这首:多半是系统的识别出了问题,再试只是白耗电。
    static let maximumFailures = 3

    public init() {}

    public mutating func request(at now: Date, declines: Int) {
        requestedAt = now
        self.declines = declines
    }

    /// 按钮那一轮说完了结果,或者不用再等。
    public mutating func endRequest() { requestedAt = nil }

    /// 换了歌、换了歌词:听到一半的不要了,还没给结果的按钮接着算。
    public mutating func reset() {
        session = nil
        failures = 0
    }

    public mutating func begin(wordTimed: Bool, introSecs: Double, declines: Int) {
        session = SongAlignSession(trigger: requestedAt != nil ? .button : .auto, wordTimed: wordTimed, introSecs: introSecs)
        // 按钮那一轮从按下去算起:备歌的这会儿用户可能已经调过了。
        if requestedAt == nil { self.declines = declines }
        failures = 0
    }

    /// 这一轮是按钮要的,含给了结果之后的复核。
    public var followsRequest: Bool { requestedAt != nil || session.map { $0.trigger == .button && $0.hasConclusion && $0.phase != .done } ?? false }

    /// 用户在这一轮里自己动了这首的偏移(归零、提前延后、另敲了值),不管有没有结论:以用户的为准,不再听。返回停没停。
    public mutating func stopIfDeclined(_ now: Int) -> Bool {
        guard now != declines, requestedAt != nil || session.map({ $0.phase != .done }) ?? false else { return false }
        // 还没备好就停掉的也留一轮「停了的」,不然自动那条会当成没听过、接着从头听。
        if session == nil { session = SongAlignSession(trigger: .button, wordTimed: false) }
        stop()
        requestedAt = nil
        return true
    }

    /// 又听完一窗;`recognized` 为假是识别失败、没有票。`firstConclusion` 是这一轮头一个结论,整首都按它。
    public mutating func note(_ vote: SongSpeechMatch.Vote?, from: Double, span: Double, shown: Double, recognized: Bool = true,
                              nextSung: SongAlignSession.NextSung = { $0 }) -> (step: SongAlignSession.Step, firstConclusion: Bool) {
        if recognized { failures = 0 }
        guard var session else { return (.more, false) }
        let had = session.hasConclusion
        let step = session.note(vote, from: from, span: span, shown: shown, nextSung: nextSung)
        self.session = session
        return (step, !had && session.hasConclusion)
    }

    /// 识别失败了一次。返回这首是不是不再听了。
    public mutating func recognitionFailed() -> Bool {
        failures += 1
        guard failures >= Self.maximumFailures else { return false }
        stop()
        return true
    }

    public mutating func stop() { session?.stop() }
    public mutating func resume(at position: Double, nextSung: SongAlignSession.NextSung = { $0 }) {
        session?.resume(at: position, nextSung: nextSung)
    }
    public mutating func jumped() { session?.jumped() }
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
        /// 这一轮是用户点按钮要的,含给了结果之后的复核(`SongAlignRound.followsRequest`)。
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
        /// 播放位置(秒)。
        public var position = 0.0
        /// 头一句、最后一句的歌词时间(秒),和屏上此刻按晚多少秒显示:两样加起来才是唱到它们的播放位置。
        public var firstLine = 0.0
        public var lastLine = 0.0
        public var delay = 0.0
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

    /// 该不该给这首歌听一轮。`requested` 压过「手调过」「不可疑」「听过了」,压不过放没放、有没有歌词、有没有人在看。
    public static func wants(_ s: Situation) -> Bool {
        guard s.recognizerReady, s.isPlaying, s.hasTimedSong, s.hasAudience else { return false }
        if s.requested { return true }
        return s.autoEnabled && s.suspicion != nil && !s.handTuned && !s.settled
    }

    /// 此刻该干什么。`phase` 是这一轮走到哪,`checked` 是它核过的各处(`SongAlignSession.checked`)。
    public static func mode(_ s: Situation, phase: SongAlignSession.Phase, checked: [Double] = [],
                            nextSung: SongAlignSession.NextSung = { $0 }) -> Mode {
        guard phase != .done, wants(s) else { return .off }
        let firstLine = s.firstLine + s.delay, lastLine = s.lastLine + s.delay
        if case .resting(let after) = phase {
            // 后面没有要听的,或者已经过了最后一句:不留定时器。
            guard let left = SongAlignSession.rest(at: s.position, checked: checked + [after], nextSung: nextSung),
                  s.position + left <= lastLine else { return .off }
            if left > 0 { return .waiting(secs: left) }
        }
        if !s.requested || phase != .searching {
            if s.position > lastLine + tailSecs { return .off }
            if s.position < firstLine - leadSecs { return .waiting(secs: firstLine - leadSecs - s.position) }
        }
        return s.canHear ? .listening : .deaf
    }
}
