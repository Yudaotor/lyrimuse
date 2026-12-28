import Foundation

/// 什么时候该听。纯函数,selftest 覆盖。见 02 章决策 423。
public enum TranscriptListeningPolicy {
    public struct Situation: Equatable, Sendable {
        public var enabled = false
        /// 系统有本机识别,而且这一集的语言包已经装好。
        public var recognizerReady = false
        public var isPlaying = false
        public var hasTranscript = false
        /// 会话比原长多出多少秒;还不知道时为 nil。
        public var insertedSecs: Double?
        /// 有界面、网页或 OBS 页正在用播放位置,而且没锁屏。
        public var hasAudience = false
        /// 读得到播放器的声音(`TranscriptHearing`)。
        public var canHear = true
        /// 识别连着失败、这一集不再听了(`TranscriptRecognitionFailures`)。
        public var recognitionGaveUp = false
        public init() {}
    }

    public enum Mode: Equatable, Sendable {
        /// 不取声、不识别,也不用定时看。
        case off
        /// 这一截听过了,或者不再听了但文字稿还显示着:不取声,过一会儿再看走到哪。
        case resting
        /// 知道偏移,但后面还可能有插播:平时只比响静,隔一阵或者不像了才识别。
        case watching
        /// 不知道偏移:隔几秒识别一次。
        case searching
        /// 该听却一直读不到声音:不取声,隔一阵看一次播放器有没有在本机出声。
        case deaf
    }

    /// 前面还有这么多秒听过的就先歇着。
    static let restSecs = 20.0

    /// 任何一条不满足就停。`offset` 是此刻知道的偏移。
    public static func mode(_ s: Situation, offset: Double?, heardAhead: Double) -> Mode {
        guard s.enabled, s.recognizerReady, s.isPlaying, s.hasTranscript, s.hasAudience,
              let inserted = s.insertedSecs, inserted > SpotifyEpisodes.insertedAudioSlackSecs else { return .off }
        if let offset, offset >= inserted - TranscriptOffsetMap.edgeSlack { return .off }
        if offset != nil, heardAhead > restSecs { return .resting }
        // 还显示着就得有定时器看着,过了确认过的那一截好收起。
        if s.recognitionGaveUp { return offset == nil ? .off : .resting }
        guard s.canHear else { return .deaf }
        return offset == nil ? .searching : .watching
    }
}

/// 一集从头听到尾攒下来的判断:此刻文字稿该按哪个偏移显示,该不该收起。时间都是播放位置(秒)。纯值类型,selftest 覆盖。
public struct TranscriptFollower: Equatable, Sendable {
    public private(set) var map: TranscriptOffsetMap
    /// 最近一次确认还在节目里的偏移和位置。
    private var confirmed: (offset: Double, position: Double)?
    private var adsInARow = 0
    /// 最近一次比响静不像文字稿。
    public private(set) var rhythmSuspicious = false

    /// 从最近一次确认往后这么远以内(接着放、往后跳一小段)先沿用那个偏移。往前不沿用:中间可能隔着一段插播。
    static let carrySecs = 45.0

    public init(inserted: Double) { map = TranscriptOffsetMap(inserted: inserted) }

    public static func == (a: Self, b: Self) -> Bool {
        a.map == b.map && a.adsInARow == b.adsInARow && a.rhythmSuspicious == b.rhythmSuspicious
            && a.confirmed?.offset == b.confirmed?.offset && a.confirmed?.position == b.confirmed?.position
    }

    /// 此刻该按哪个偏移显示;nil = 收起。
    public func offset(at position: Double) -> Double? {
        if case .program(let offset) = map.reading(at: position) { return offset }
        guard let confirmed, position >= confirmed.position, position - confirmed.position <= Self.carrySecs else { return nil }
        return confirmed.offset
    }

    /// 比了一次响静。`score` 为 nil 是比不了,不动。
    public mutating func noteRhythm(_ score: Double?, at position: Double) {
        guard let score, let offset = offset(at: position) else { return }
        rhythmSuspicious = score < TranscriptRhythm.suspicious
        guard !rhythmSuspicious, adsInARow == 0 else { return }
        confirmed = (offset, position)
        map.extend(offset: offset, to: position)
    }

    /// 识别了一次。`from` 是这段声音开头的位置。单独一次像广告、响静又还像的不收:节目里偶尔也有一窗对不上。
    public mutating func noteSpeech(_ verdict: TranscriptSpeechMatch.Verdict, from: Double) {
        switch verdict {
        case .program(let offset, let first, let last):
            adsInARow = 0
            rhythmSuspicious = false
            map.note(offset: offset, from: first, to: last)
            confirmed = (offset, last)
        case .ad:
            adsInARow += 1
            guard rhythmSuspicious || adsInARow >= 2 || confirmed == nil else { return }
            confirmed = nil
            map.endSegment(at: from)
        case .unclear:
            break
        }
    }
}

/// 某一刻放到哪、放多快。录下的声音按「此刻的位置往回推」标位置,前提是这段时间一直按同一个速度接着放。
public struct TranscriptPlaybackMoment: Equatable, Sendable {
    public var at: Date
    public var seconds: Double
    public var rate: Double

    public init(at: Date, seconds: Double, rate: Double) {
        self.at = at
        self.seconds = seconds
        self.rate = rate
    }

    /// 跟上一刻是不是接着放的:没拖动、没换倍速。
    public func continues(_ last: Self, playing: Bool) -> Bool {
        guard abs(rate - last.rate) < 0.05 else { return false }
        let expected = last.seconds + (playing ? at.timeIntervalSince(last.at) * rate : 0)
        return abs(seconds - expected) <= 1
    }
}
