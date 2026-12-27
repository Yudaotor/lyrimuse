import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 要交给系统的一帧:内容、过期时刻,和当时的歌词偏移(只用来判断要不要重发)。
public struct LiveActivityFrame: Equatable, Sendable {
    public var state: LiveActivityState
    public var staleAt: Date
    public var offsetMs: Int

    public init(state: LiveActivityState, staleAt: Date, offsetMs: Int = 0) {
        self.state = state
        self.staleAt = staleAt
        self.offsetMs = offsetMs
    }

    /// 内容过了自己的时刻再加这么久算过期,过期后扩展只画封面和歌名。
    public static let staleGrace: TimeInterval = 30
    /// 不知道什么时候会变的内容(没歌词、曲长也不知道)这么久后过期。
    public static let openEndedStale: TimeInterval = 30 * 60
    /// 两帧的时刻差在这以内算没变:锚点每次对时都有一点出入,不值得为它重发。
    public static let timeTolerance: TimeInterval = 0.3

    public struct Source {
        public var title = ""
        public var artist = ""
        public var content = TouchBarLyricsContent.idle
        /// 广告期间胶囊和卡片上写什么。
        public var adText = ""
        /// 歌词时钟在不在走。
        public var isRunning = false
        /// 歌词时间轴上的此刻(毫秒,含偏移)。
        public var lyricsMs = 0
        public var positionMs = 0
        public var durationMs = 0
        public var rate = 1.0
        public var offsetMs = 0
        /// 内容下一次会变在多久之后(歌曲时间,毫秒);不会再变是 nil。
        public var nextChangeInMs: Int?
        public var art: String?

        public init() {}
    }

    /// 没有曲目时返回 nil。
    public static func make(_ source: Source, now: Date, measure: (String) -> CGFloat) -> LiveActivityFrame? {
        let rate = source.rate > 0 ? source.rate : 1
        var state = LiveActivityState(title: source.title, artist: source.artist, art: source.art)
        switch source.content {
        case .idle:
            return nil
        case .adBreak:
            state = LiveActivityState(title: source.adText, rows: [.init(text: source.adText)])
        case .track(let text):
            let rows = [source.title, source.artist].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            state.rows = (rows.isEmpty ? [text] : rows).map { .init(text: $0) }
        case .interlude:
            state.line = LiveActivityText.interludeText
            state.rows = [.init(text: LiveActivityText.interludeText)]
        case .lyric(let line):
            let text = line.words.map { $0.map(\.text).joined() } ?? line.plainText ?? ""
            state.line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let characters = Array(text)
            // 方向按整句判,拆成的两行一致。
            let rightToLeft = LyricTextDirection.isRightToLeft(text)
            state.rows = LiveActivityText.rowRanges(text, measure: measure).map { range in
                let piece = String(characters[range])
                var row = LiveActivityState.Row(text: piece, rtl: rightToLeft ? true : LyricTextDirection.startsRightToLeft(piece) ? false : nil)
                guard let span = line.words.flatMap({ LiveActivityText.sungSpan(range, words: $0) }) else { return row }
                if source.isRunning {
                    row.start = now.addingTimeInterval(Double(span.startMs - source.lyricsMs) / 1000 / rate)
                    row.end = now.addingTimeInterval(Double(span.endMs - source.lyricsMs) / 1000 / rate)
                } else {
                    row.progress = fraction(source.lyricsMs, from: span.startMs, to: span.endMs)
                }
                return row
            }
        }
        var staleAt = now.addingTimeInterval(openEndedStale)
        if source.content != .adBreak, source.durationMs > 0 {
            state.duration = Double(source.durationMs) / 1000
            state.position = Double(min(max(source.positionMs, 0), source.durationMs)) / 1000
            if source.isRunning {
                state.songStart = now.addingTimeInterval(-Double(source.positionMs) / 1000 / rate)
                if abs(rate - 1) >= 0.01 { state.rate = rate }
            }
            staleAt = now.addingTimeInterval((state.duration - state.position) / rate + staleGrace)
        }
        if let next = source.nextChangeInMs {
            staleAt = min(staleAt, now.addingTimeInterval(Double(next) / 1000 / rate + staleGrace))
        }
        state.title = clipped(state.title)
        state.artist = clipped(state.artist)
        state.line = clipped(state.line)
        for k in state.rows.indices { state.rows[k].text = clipped(state.rows[k].text) }
        return LiveActivityFrame(state: state, staleAt: staleAt, offsetMs: source.offsetMs)
    }

    /// 编码后超过 4 KB 系统会丢掉整次更新,而画面上放得下的远没有这么长。
    private static func clipped(_ text: String) -> String {
        text.count > 160 ? String(text.prefix(160)) : text
    }

    private static func fraction(_ value: Int, from start: Int, to end: Int) -> Double {
        end > start ? min(max(Double(value - start) / Double(end - start), 0), 1) : 1
    }

    /// 停在 `now` 那一刻的样子:正在走的变色和进度条换成固定比例。
    public func frozen(at now: Date) -> LiveActivityFrame {
        var out = self
        out.state.rows = state.rows.map { row in
            guard let start = row.start, let end = row.end, end > start else { return row }
            let done = now.timeIntervalSince(start) / end.timeIntervalSince(start)
            return .init(text: row.text, progress: min(max(done, 0), 1), rtl: row.rtl)
        }
        if let songStart = state.songStart {
            out.state.position = min(max(now.timeIntervalSince(songStart) * (state.rate ?? 1), 0), state.duration)
            out.state.songStart = nil
            out.state.rate = nil
        }
        return out
    }

    /// 换成 `other` 时画面上变的头一项;看不出差别、不用重发时 nil。
    public func change(to other: LiveActivityFrame) -> String? {
        let a = state, b = other.state
        if offsetMs != other.offsetMs { return "offset" }
        if a.title != b.title || a.artist != b.artist { return "track" }
        if a.line != b.line || a.rows.map(\.text) != b.rows.map(\.text) { return "line" }
        if a.art != b.art { return "artwork" }
        if abs(a.duration - b.duration) >= 1 { return "duration" }
        if abs((a.rate ?? 1) - (b.rate ?? 1)) >= 0.01 { return "rate" }
        if !Self.near(a.songStart, b.songStart, within: 1) { return "songStart" }
        if a.songStart == nil, abs(a.position - b.position) >= 1 { return "position" }
        for (x, y) in zip(a.rows, b.rows) {
            if !Self.near(x.start, y.start, within: Self.timeTolerance) || !Self.near(x.end, y.end, within: Self.timeTolerance)
                || (x.progress == nil) != (y.progress == nil) { return "timing" }
            if abs((x.progress ?? 0) - (y.progress ?? 0)) >= 0.02 { return "progress" }
        }
        return nil
    }

    private static func near(_ a: Date?, _ b: Date?, within tolerance: TimeInterval) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.timeIntervalSince(b)) < tolerance
    }
}

/// 更新发出去到画面开始变要一会儿,换句提前这么久发。接着外接屏时系统慢得多;没有逐字时间的歌词再多提前一点,
/// 让人赶得上开口。
public enum LiveActivityLead {
    public static func leadMs(hasExternalDisplay: Bool, hasWordTiming: Bool) -> Int {
        (hasExternalDisplay ? 900 : 300) + (hasWordTiming ? 0 : 300)
    }
}
