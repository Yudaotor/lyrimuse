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

        public var card = LiveActivityCardStyle.classic
        public var cardOptions = LiveActivityCardOptions.factory(.classic)
        public var cardLines = LiveActivityCardMetrics.defaultListLines
        public var pill = LiveActivityPillStyle.coverAndLyrics
        /// 自选的组合。有值时 `pill` 是它的 `textStyle`,只管歌词怎么分行。
        public var pillSides: LiveActivityPillSides?
        /// 胶囊一侧的字排多宽。
        public var pillWidth = LiveActivityPillMetrics.defaultTextWidth
        /// 音浪叠几层,见 `LiveActivityState.Wave.layers`。
        public var waveLayers = LiveActivityState.Wave.fullLayers
        /// 音浪的颜色。
        public var waveTint: Int?
        /// 胶囊第二行放什么:这首歌有译文就是译文,没有就是下一句。
        public var pillSecondary = LyricSecondaryLine.nextLine
        /// 胶囊里接下来那一段的字。
        public var nextText: String?
        /// 卡片要的整句和前后几句。
        public var cardText: LyricsSyncEngine.LiveActivityCardLines?
        /// 封面配色的两个底色。
        public var tint: [Int]?

        public init() {}

        /// 歌词按多宽分行,断句的预算要按同一个数给。胶囊里没有歌词时按出厂的宽。
        public var rowWidth: Int {
            pillSides.map(\.hasLyrics) == false ? LiveActivityPillMetrics.defaultTextWidth : LiveActivityPillMetrics.clamped(pillWidth, style: pill)
        }

        /// 胶囊比出厂宽度窄,拆出来的段更短。卡片不跟着变短:当前句、副行都改按整句给。
        var isPillNarrowed: Bool { rowWidth < LiveActivityPillMetrics.defaultTextWidth }

        /// 卡片要引擎给整句前后各几句。默认那套在胶囊是出厂宽度时不用:画的是胶囊那一段,副行的下一句也由它的下一段给。
        public var neededCardLines: (before: Int, after: Int)? {
            switch card {
            case .classic: return isPillNarrowed ? (0, 1) : nil
            case .list: return (cardLines >= 7 ? 2 : 1, max(cardLines - 1, 1))
            case .focus: return (0, 1)
            }
        }
    }

    /// 没有曲目时返回 nil。`measure` 量胶囊里的字,`cardMeasure` 量卡片上的字。
    public static func make(_ source: Source, now: Date, measure: (String) -> CGFloat,
                            cardMeasure: (String, LiveActivityCardFont) -> CGFloat = { _, _ in 0 }) -> LiveActivityFrame? {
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
            let text = Self.text(line), rowWidth = CGFloat(source.rowWidth)
            state.rows = rows(line, text: text, ranges: LiveActivityText.pillRanges(text, pill: source.pill, rowWidth: rowWidth, measure: measure),
                              source: source, now: now, rate: rate)
            if LiveActivityText.needsSmallFont(state.rows.map(\.text), pill: source.pill, rowWidth: rowWidth, measure: measure) {
                for k in state.rows.indices { state.rows[k].small = true }
            }
            if source.isPillNarrowed, let whole = source.cardText?.line {
                let full = Self.text(whole), piece = String(Array(full)[cardPart(full, source: source, cardMeasure: cardMeasure)])
                state.line = piece
                // 方向按整句判,胶囊那一段判出来的可能不一样。
                let pillRtl = state.rows.first?.rtl
                let rtl = LyricTextDirection.isRightToLeft(full) ? true
                    : pillRtl != nil || LyricTextDirection.startsRightToLeft(piece) ? false : nil
                state.lineRtl = rtl == pillRtl ? nil : rtl
            } else {
                state.line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        addStyle(&state, source: source, now: now, rate: rate, cardMeasure: cardMeasure)
        var staleAt = now.addingTimeInterval(openEndedStale)
        if source.content != .adBreak, source.durationMs > 0 {
            state.duration = Double(source.durationMs) / 1000
            state.position = Double(min(max(source.positionMs, 0), source.durationMs)) / 1000
            if source.isRunning {
                state.songStart = now.addingTimeInterval(-Double(source.positionMs) / 1000 / rate)
                if abs(rate - 1) >= 0.01 { state.rate = rate }
            }
            staleAt = now.addingTimeInterval((state.duration - state.position) / rate + staleGrace)
        } else if source.content != .adBreak, source.pillSides?.contains(.elapsed) == true {
            // 不知道曲长也数得出放了多久。卡片没有曲长不画进度,用不到这几项。
            state.position = Double(max(source.positionMs, 0)) / 1000
            if source.isRunning {
                state.songStart = now.addingTimeInterval(-state.position / rate)
                if abs(rate - 1) >= 0.01 { state.rate = rate }
            }
        }
        if let next = source.nextChangeInMs {
            staleAt = min(staleAt, now.addingTimeInterval(Double(next) / 1000 / rate + staleGrace))
        }
        state.title = clipped(state.title)
        state.artist = clipped(state.artist)
        state.line = clipped(state.line)
        for k in state.rows.indices { state.rows[k].text = clipped(state.rows[k].text) }
        return LiveActivityFrame(state: LiveActivityPayload.fitted(state), staleAt: staleAt, offsetMs: source.offsetMs)
    }

    private static func text(_ line: SyncedLyricLine) -> String {
        line.words.map { $0.map(\.text).joined() } ?? line.plainText ?? ""
    }

    private static func cardPart(_ whole: String, source: Source, cardMeasure: (String, LiveActivityCardFont) -> CGFloat) -> Range<Int> {
        LiveActivityText.cardPart(of: whole, parts: source.cardText?.parts ?? [], index: source.cardText?.partIndex ?? 0,
                                  style: source.card, measure: cardMeasure)
    }

    private static func rows(_ line: SyncedLyricLine, text: String, ranges: [Range<Int>],
                             source: Source, now: Date, rate: Double) -> [LiveActivityState.Row] {
        let characters = Array(text)
        // 方向按整句判,拆成的几行一致。
        let rightToLeft = LyricTextDirection.isRightToLeft(text)
        return ranges.map { range in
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

    /// 样式和它要的内容。全照出厂设置时什么都不加,交出去的内容跟没有样式时一样。
    private static func addStyle(_ state: inout LiveActivityState, source: Source, now: Date, rate: Double,
                                 cardMeasure: (String, LiveActivityCardFont) -> CGFloat) {
        // 关掉的内容不带,不为看不见的东西占地方、重发。
        var items = source.cardOptions.items.nonEmpty
        let line: SyncedLyricLine?
        switch source.content {
        case .lyric(let current): line = current
        case .interlude: line = nil
        case .idle, .adBreak, .track:
            if source.cardOptions.secondary != .off { items.insert(.secondary) }
            finishLook(&state, source: source, items: items)
            return
        }
        let whole = source.cardText?.line ?? line
        if items.contains(.lyric) {
            if source.card != .classic, let line, let whole {
                // 整句放不下时画哪一截:出厂宽度是胶囊那一段,调窄以后自己取。
                let full = text(whole), part = source.isPillNarrowed ? cardPart(full, source: source, cardMeasure: cardMeasure) : nil
                let segment = part.map { String(Array(full)[$0]) } ?? text(line)
                if let fit = LiveActivityText.cardRanges(whole: full, segment: segment, style: source.card, measure: cardMeasure) {
                    let shift = fit.isWhole ? 0 : part?.lowerBound ?? 0, inWhole = fit.isWhole || part != nil
                    state.full = rows(inWhole ? whole : line, text: inWhole ? full : segment,
                                      ranges: fit.ranges.map { $0.lowerBound + shift..<$0.upperBound + shift }, source: source, now: now, rate: rate)
                    state.fullSize = fit.size
                }
            }
            if source.cardOptions.secondary != .off {
                items.insert(.secondary)
                let next = source.card == .classic && !source.isPillNarrowed ? source.nextText : source.cardText?.after.first
                let sub = source.cardOptions.secondary.secondaryText(currentLine: whole, nextLineText: next) ?? ""
                state.sub = sub.isEmpty ? "" : LyricTextDirection.directed(
                    LiveActivityText.secondaryRows(clipped(sub), style: source.card, measure: cardMeasure), of: sub)
            }
            if source.card == .list, let near = source.cardText {
                state.before = near.before.isEmpty ? nil : near.before.map { LyricTextDirection.directed(clipped($0, to: 80), of: $0) }
                state.after = near.after.isEmpty ? nil : near.after.map { LyricTextDirection.directed(clipped($0, to: 80), of: $0) }
            }
        } else if source.cardOptions.secondary != .off {
            items.insert(.secondary)
        }
        if source.pill == .lyricsAndSecondary {
            let sub = source.pillSecondary.secondaryText(currentLine: line, nextLineText: source.nextText) ?? ""
            state.pillSub = LyricTextDirection.directed(clipped(sub, to: 60), of: sub)
        }
        finishLook(&state, source: source, items: items)
    }

    private static func finishLook(_ state: inout LiveActivityState, source: Source, items: LiveActivityCardItems) {
        let look = LiveActivityState.Look(card: source.card, items: items, lines: source.cardLines, pill: source.pill,
                                          pillWidth: source.pillWidth, sides: source.pillSides)
        state.look = look.isDefault ? nil : look
        if items.contains(.tint), source.content != .adBreak { state.tint = source.tint }
        if source.pillSides?.contains(.wave) == true {
            state.wave = .init(tint: source.content == .adBreak ? nil : source.waveTint, soft: source.content == .interlude,
                               layers: source.waveLayers, paused: !source.isRunning)
        }
    }

    /// 画面上放得下的远没有这么长;编码后的总大小另由 `LiveActivityPayload` 管。
    private static func clipped(_ text: String, to count: Int = 160) -> String {
        text.count > count ? String(text.prefix(count)) : text
    }

    private static func fraction(_ value: Int, from start: Int, to end: Int) -> Double {
        end > start ? min(max(Double(value - start) / Double(end - start), 0), 1) : 1
    }

    /// 停在 `now` 那一刻的样子:正在走的变色和进度条换成固定比例。
    public func frozen(at now: Date) -> LiveActivityFrame {
        var out = self
        func stopped(_ row: LiveActivityState.Row) -> LiveActivityState.Row {
            guard let start = row.start, let end = row.end, end > start else { return row }
            let done = now.timeIntervalSince(start) / end.timeIntervalSince(start)
            var out = LiveActivityState.Row(text: row.text, progress: min(max(done, 0), 1), rtl: row.rtl)
            out.small = row.small
            return out
        }
        out.state.rows = state.rows.map(stopped)
        out.state.full = state.full?.map(stopped)
        if let songStart = state.songStart {
            out.state.position = min(max(now.timeIntervalSince(songStart) * (state.rate ?? 1), 0), state.duration > 0 ? state.duration : .infinity)
            out.state.songStart = nil
            out.state.rate = nil
        }
        out.state.wave?.paused = true
        return out
    }

    /// 放着就一直会自己重画的东西:音浪、走着的时间。歌词变亮到这一句唱完就停,不算。
    public var keepsMoving: Bool {
        (state.wave?.movingLayers ?? 0) > 0 || (state.pillSides?.hasTime == true && state.songStart != nil && state.rate == nil)
    }

    /// 没人看得见时换上的样子:什么都不走,音浪停在放着的样子。
    public func resting(at now: Date) -> LiveActivityFrame {
        var out = frozen(at: now)
        if var wave = state.wave {
            wave.layers = 0
            out.state.wave = wave
        }
        return out
    }

    /// 换成 `other` 时画面上变的头一项;看不出差别、不用重发时 nil。
    public func change(to other: LiveActivityFrame) -> String? {
        let a = state, b = other.state
        if offsetMs != other.offsetMs { return "offset" }
        if a.title != b.title || a.artist != b.artist { return "track" }
        if a.line != b.line || a.rows.map(\.text) != b.rows.map(\.text) { return "line" }
        if a.look != b.look || a.fullSize != b.fullSize { return "style" }
        if a.full?.map(\.text) != b.full?.map(\.text) || a.before != b.before || a.after != b.after { return "cardLine" }
        if a.sub != b.sub || a.pillSub != b.pillSub { return "secondary" }
        if a.art != b.art { return "artwork" }
        if a.tint != b.tint { return "tint" }
        // 只有强弱不同不重发,随下一次更新带过去。
        if a.wave?.tint != b.wave?.tint || a.wave?.movingLayers != b.wave?.movingLayers || a.wave?.paused != b.wave?.paused { return "wave" }
        if abs(a.duration - b.duration) >= 1 { return "duration" }
        if abs((a.rate ?? 1) - (b.rate ?? 1)) >= 0.01 { return "rate" }
        if !Self.near(a.songStart, b.songStart, within: 1) { return "songStart" }
        if a.songStart == nil, abs(a.position - b.position) >= 1 { return "position" }
        for (x, y) in zip(a.rows + (a.full ?? []), b.rows + (b.full ?? [])) {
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
