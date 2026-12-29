import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 实时活动胶囊里的字、点开后卡片上的字怎么分行,长句怎么拆段。
///
/// 胶囊不能滚动,所以这个面固定拆长句,不跟「长句拆开」开关走:一段就是胶囊里放得下的那几行。
public enum LiveActivityText {
    /// 出厂宽度的胶囊一行多宽(pt)。下面带 `rowWidth` 的函数收的是此刻设的宽,画的那边取同一个数(`LiveActivityState.pillTextWidth`)。
    public static let rowWidth = CGFloat(LiveActivityPillMetrics.defaultTextWidth)
    /// 拆出来的一段至少显示这么久。
    public static let minSegmentMs = 1_200
    /// 「歌词和副行」一段只有一行、拆得最碎,每段停久一点,少发几次更新。
    public static let singleRowMinSegmentMs = 1_400
    /// 胶囊调窄以后一句拆得更碎,时间不够每段都停满就整句不拆、被截断,所以越窄每段停得越短,最窄时短这么多。
    static let narrowestSegmentCutMs = 300

    public static func segmentMs(_ base: Int, pill: LiveActivityPillStyle, rowWidth: CGFloat) -> Int {
        let narrowest = CGFloat(LiveActivityPillMetrics.minTextWidth(pill))
        let share = min(max((Self.rowWidth - rowWidth) / (Self.rowWidth - narrowest), 0), 1)
        return base - Int((share * CGFloat(narrowestSegmentCutMs)).rounded())
    }

    /// 间奏、前奏里显示的静止占位。
    public static let interludeText = "•••"

    /// 按「两行都放得下」断句的预算。`measure` 量一行字多宽,试断点时同一截字会问很多遍,由它自己存
    /// (App 侧是有上限的 `OverlayNaturalWidth`)。这里别再存一份:预算开着开关就一直在,只增不减。
    public static func budget(key: AnyHashable, rowWidth: CGFloat = rowWidth, measure: @escaping (String) -> CGFloat) -> LineLayoutBudget {
        LineLayoutBudget(key: key, main: .init(maxWidth: pairRowWidth(rowWidth) * 2) { layoutWidth($0, rowWidth: rowWidth, measure: measure) },
                         minSegmentMs: segmentMs(minSegmentMs, pill: .coverAndLyrics, rowWidth: rowWidth))
    }

    /// 按胶囊样式断句的预算:「歌词和副行」一段一行(第二行是副行),「加宽」一段四行(左右各两行)。
    /// `secondaryMeasure` 量副行的字:译文一行放不下时跟着歌词的段一起拆。
    public static func budget(key: AnyHashable, pill: LiveActivityPillStyle, rowWidth: CGFloat = rowWidth,
                              secondaryMeasure: @escaping (String) -> CGFloat, measure: @escaping (String) -> CGFloat) -> LineLayoutBudget {
        switch pill {
        case .coverAndLyrics:
            return budget(key: key, rowWidth: rowWidth, measure: measure)
        case .lyricsAndSecondary:
            return LineLayoutBudget(key: key, main: .init(maxWidth: singleRowWidth(rowWidth), measure: measure),
                                    translation: .init(maxWidth: rowWidth - 2, measure: secondaryMeasure),
                                    minSegmentMs: segmentMs(singleRowMinSegmentMs, pill: pill, rowWidth: rowWidth))
        case .wide:
            let small = wideRowWidth(rowWidth), limit = small * CGFloat(wideRows)
            return LineLayoutBudget(key: key, main: .init(maxWidth: limit) { text in
                let whole = measure(text)
                guard whole > rowWidth else { return whole }
                return fitRanges(text, width: small, maxRows: wideRows, measure: measure) != nil ? min(whole, limit) : max(whole, limit + 1)
            }, minSegmentMs: segmentMs(minSegmentMs, pill: pill, rowWidth: rowWidth))
        }
    }

    /// 「歌词和副行」的主行放不下时换小一号的字,那种字一行放得下多宽,折算成量宽那个字号(12)下的数。小字号的字距稍松,
    /// 比按比例折算的宽最多出 2.5%。扩展里小字号写死成 `singleRowSmallSize`,两处一起改。
    public static func singleRowWidth(_ rowWidth: CGFloat) -> CGFloat { rowWidth * 12 / CGFloat(singleRowSmallSize) * 0.97 }
    public static let singleRowSmallSize = 10.2

    /// 分成两行时每行装多宽。两行画的是小一号的字(也是 10.2),调窄以后按小字折算多装一点;封顶在出厂宽度,出厂那档的断法不变。
    static func pairRowWidth(_ width: CGFloat) -> CGFloat { min(singleRowWidth(width), max(width, rowWidth)) }

    /// 「加宽」最多几行。两行以内用跟别的样式一样的字号,左右各一行;再多就换小一号的字,先排满左边两行再排右边。
    public static let wideRows = 4
    /// 小一号的字一行放得下多宽,折算成量宽那个字号(12)下的数。扩展里小字号写死成 `wideSmallSize`,两处一起改。
    static func wideRowWidth(_ rowWidth: CGFloat) -> CGFloat { rowWidth * 12 / CGFloat(wideSmallSize) * 0.98 }
    public static let wideSmallSize = 10.8

    /// 「加宽」怎么分行:一行、左右各一行、三四行小字,哪种放得下用哪种。都放不下的(断不开的长词)按四行装,由扩展截断。
    static func wideRanges(_ text: String, rowWidth: CGFloat = rowWidth, measure: (String) -> CGFloat) -> [Range<Int>] {
        fitRanges(text, width: rowWidth, maxRows: 2, measure: measure)
            ?? fitRanges(text, width: wideRowWidth(rowWidth), maxRows: wideRows, measure: measure)
            ?? rowRanges(text, rowWidth: rowWidth, measure: measure)
    }

    /// 行数少、本来画大字的,有一行放不下就整枚换小一号的字。两行的「封面和歌词」、三四行的「加宽」本来就是小字。
    /// 后两种只在调窄以后换,出厂宽度的画法不变。
    public static func needsSmallFont(_ rows: [String], pill: LiveActivityPillStyle, rowWidth: CGFloat, measure: (String) -> CGFloat) -> Bool {
        let mostLargeRows = pill == .wide ? 2 : 1
        guard pill == .lyricsAndSecondary || rowWidth < Self.rowWidth, rows.count <= mostLargeRows else { return false }
        return rows.contains { measure($0) > rowWidth }
    }

    /// 没经过引擎拆段的一句,胶囊先显示的是哪一段。`row` 取断句预算里对应的那一行。
    public static func firstSegment(_ text: String, row: LineLayoutBudget.Row) -> String {
        guard row.measure(text) > row.maxWidth else { return text }
        let breaks = LyricsSegmenter.WordBreaks(text: text, script: Romanizer.script(ofLine: text, song: .other))
        for parts in 2...8 {
            if let first = LyricsSegmenter.splitText(text, parts: parts, row: row, maxWidth: row.maxWidth, wordBreaks: breaks)?.first { return first }
        }
        return text
    }

    /// 胶囊里的字怎么分行。
    public static func pillRanges(_ text: String, pill: LiveActivityPillStyle, rowWidth: CGFloat = rowWidth,
                                  measure: (String) -> CGFloat) -> [Range<Int>] {
        switch pill {
        case .coverAndLyrics: return rowRanges(text, rowWidth: rowWidth, measure: measure)
        case .lyricsAndSecondary:
            let characters = Array(text)
            let all = trimmedRange(characters, 0..<characters.count)
            return all.isEmpty ? [] : [all]
        case .wide: return wideRanges(text, rowWidth: rowWidth, measure: measure)
        }
    }

    /// 卡片一行放得下多宽。量出来的宽跟系统排出来的差一点点就会冒出省略号,留几个点。
    public static let cardWidth = CGFloat(LiveActivityCardMetrics.contentWidth) - 6

    /// 卡片上的副行:一行放得下用大字,放不下换小字折两行(换行符隔开),再长的第二行由扩展截断。
    public static func secondaryRows(_ text: String, style: LiveActivityCardStyle, measure: (String, LiveActivityCardFont) -> CGFloat) -> String {
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let sizes = LiveActivityCardMetrics.secondarySizes(style)
        if measure(text, .init(size: sizes.single, isBold: false)) <= cardWidth { return text }
        let small = LiveActivityCardFont(size: sizes.wrapped, isBold: false)
        let rows = fitRows(text, width: cardWidth, maxRows: 2) { measure($0, small) }
            ?? overflowRows(text, width: cardWidth) { measure($0, small) }
        return rows.joined(separator: "\n")
    }

    /// 两行也放不下:第一行尽量装满,剩下的全在第二行。
    private static func overflowRows(_ text: String, width: CGFloat, measure: (String) -> CGFloat) -> [String] {
        let tokens = LyricsSegmenter.textTokens(text)
        var head = ""
        for (k, token) in tokens.enumerated() {
            guard measure(head + token) <= width else {
                return k == 0 ? [text] : [head.trimmingCharacters(in: .whitespaces), tokens[k...].joined()]
            }
            head += token
        }
        return [text]
    }

    /// 胶囊调窄以后卡片放整句里的哪一截(字符范围):整句排得下就是整句;排不下时从头起把胶囊的几段 `parts` 尽量多地接成一截,
    /// 取此刻那一段(`index`)所在的。只在胶囊换段时才换,卡片不会让更新变多。
    public static func cardPart(of whole: String, parts: [String], index: Int, style: LiveActivityCardStyle,
                                measure: (String, LiveActivityCardFont) -> CGFloat) -> Range<Int> {
        let characters = Array(whole), all = trimmedRange(characters, 0..<characters.count)
        func fits(_ range: Range<Int>) -> Bool {
            cardRanges(whole: String(characters[range]), segment: "", style: style, measure: measure) != nil
        }
        guard parts.count > 1, parts.indices.contains(index), !fits(all) else { return all }
        var lower = 0, end = 0, out = all
        for (k, part) in parts.enumerated() {
            let last = end
            while end < characters.count, characters[end].isWhitespace { end += 1 }
            end = min(end + part.trimmingCharacters(in: .whitespacesAndNewlines).count, characters.count)
            let joined = trimmedRange(characters, lower..<end)
            if last > lower, !fits(joined) {
                if k > index { break }
                lower = last
                out = trimmedRange(characters, lower..<end)
            } else {
                out = joined
            }
        }
        return out
    }

    /// 当前这一句按多大的字分几行:整句放得下就用整句,放不下用胶囊里的那一段。都放不下时 nil。
    public static func cardRanges(whole: String, segment: String, style: LiveActivityCardStyle,
                           measure: (String, LiveActivityCardFont) -> CGFloat) -> (isWhole: Bool, size: Int, ranges: [Range<Int>])? {
        let options: [(size: Int, rows: Int)]
        switch style {
        case .classic: options = [(LiveActivityCardMetrics.classicLyricSize, 2)]
        case .list: options = [(LiveActivityCardMetrics.listLyricSize, 3)]
        case .focus: options = [(25, 2), (17, 3)]
        }
        for (isWhole, text) in [(true, whole), (false, segment)] {
            for option in options {
                let font = LiveActivityCardFont(size: option.size, isBold: true)
                if let ranges = fitRanges(text, width: cardWidth, maxRows: option.rows, measure: { measure($0, font) }), !ranges.isEmpty {
                    return (isWhole, option.size, ranges)
                }
            }
        }
        return nil
    }

    /// 用最少的行数把一段字排进 `width`,各行尽量匀称,一个词比整行还宽时按字切开;`maxRows` 行还放不下时 nil。
    static func fitRanges(_ text: String, width: CGFloat, maxRows: Int, measure: (String) -> CGFloat) -> [Range<Int>]? {
        guard let pieces = fitRows(text, width: width, maxRows: maxRows, measure: measure) else { return nil }
        let characters = Array(text)
        var offset = 0
        return pieces.map { piece in
            while offset < characters.count, characters[offset].isWhitespace { offset += 1 }
            defer { offset += piece.count }
            return offset..<min(offset + piece.count, characters.count)
        }
    }

    /// 同上,直接给每一行的字。
    static func fitRows(_ text: String, width: CGFloat, maxRows: Int, measure: (String) -> CGFloat) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let whole = measure(trimmed)
        if whole <= width { return [trimmed] }
        // 连匀着摊都超宽的行数不用试。
        guard maxRows > 1, whole <= width * CGFloat(maxRows) * 1.02 else { return nil }
        let breaks = LyricsSegmenter.WordBreaks(text: trimmed, script: Romanizer.script(ofLine: trimmed, song: .other))
        return withoutActuallyEscaping(measure) { measure in
            let row = LineLayoutBudget.Row(maxWidth: width, measure: measure)
            for parts in max(2, Int((whole / width).rounded(.down)))...maxRows {
                if let rows = LyricsSegmenter.splitText(trimmed, parts: parts, row: row, maxWidth: width, wordBreaks: breaks) { return rows }
            }
            return nil
        }
    }

    /// 给断句用的宽:放得下两行,当且仅当它不超过 `pairRowWidth` 的两倍。
    /// 一个断不开的词按它自己的宽算(逐词相加时才等于整句的宽),超过一行时按两倍算,那样一定判成放不下。
    static func layoutWidth(_ text: String, rowWidth: CGFloat = rowWidth, measure: (String) -> CGFloat) -> CGFloat {
        let whole = measure(text)
        guard whole > rowWidth else { return whole }
        let narrowest = cuts(text, rowWidth: rowWidth, measure: measure).map { max($0.head, $0.tail) }.min() ?? whole
        return max(whole, narrowest * 2)
    }

    /// 一段字分成一行或两行,每行是它在原文里的字符范围(首尾空白不算)。
    /// 两行都放得下时取最匀称的断法;怎么断都放不下时第一行装满,第二行由扩展截断加省略号。
    public static func rowRanges(_ text: String, rowWidth: CGFloat = rowWidth, measure: (String) -> CGFloat) -> [Range<Int>] {
        let all = trimmedRange(Array(text), 0..<text.count)
        guard !all.isEmpty else { return [] }
        guard measure(text) > rowWidth else { return [all] }
        let candidates = cuts(text, rowWidth: rowWidth, measure: measure), limit = pairRowWidth(rowWidth)
        let cut = candidates.filter { $0.head <= limit && $0.tail <= limit }
            .min { $0.cost < $1.cost }
            ?? candidates.last { $0.head <= limit }
            ?? candidates.min { max($0.head, $0.tail) < max($1.head, $1.tail) }
        guard let cut else { return [all] }
        let characters = Array(text)
        return [trimmedRange(characters, 0..<cut.offset), trimmedRange(characters, cut.offset..<characters.count)]
            .filter { !$0.isEmpty }
    }

    public static func rows(_ text: String, rowWidth: CGFloat = rowWidth, measure: (String) -> CGFloat) -> [String] {
        let characters = Array(text)
        return rowRanges(text, rowWidth: rowWidth, measure: measure).map { String(characters[$0]) }
    }

    private struct Cut {
        /// 第二行从第几个字符开始。
        let offset: Int
        let head: CGFloat
        let tail: CGFloat
        let cost: CGFloat
    }

    private static func cuts(_ text: String, rowWidth: CGFloat, measure: (String) -> CGFloat) -> [Cut] {
        let tokens = LyricsSegmenter.textTokens(text)
        guard tokens.count > 1 else { return [] }
        let breaks = LyricsSegmenter.WordBreaks(text: text, script: Romanizer.script(ofLine: text, song: .other))
        let penalties = LyricsSegmenter.cutPenalties(tokens, wordBreaks: breaks)
        var out: [Cut] = []
        var offset = 0
        for k in 1..<tokens.count {
            offset += tokens[k - 1].count
            guard let penalty = penalties[k] else { continue }
            let head = measure(tokens[..<k].joined().trimmingCharacters(in: .whitespaces))
            let tail = measure(tokens[k...].joined().trimmingCharacters(in: .whitespaces))
            out.append(Cut(offset: offset, head: head, tail: tail, cost: max(head, tail) + penalty * rowWidth))
        }
        return out
    }

    private static func trimmedRange(_ characters: [Character], _ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, characters[lower].isWhitespace { lower += 1 }
        while upper > lower, characters[upper - 1].isWhitespace { upper -= 1 }
        return lower..<upper
    }

    /// 逐字句里第 `range` 这几个字从哪一毫秒唱到哪一毫秒;行首、行尾落在一个词中间时按字数在词里折算。
    public static func sungSpan(_ range: Range<Int>, words: [SyncedLyricWord]) -> (startMs: Int, endMs: Int)? {
        guard !range.isEmpty else { return nil }
        var start: Int?, end: Int?
        var offset = 0
        for word in words {
            let count = word.text.count
            defer { offset += count }
            guard count > 0 else { continue }
            func time(_ index: Int) -> Int { word.startMs + word.durationMs * (index - offset) / count }
            if start == nil, range.lowerBound < offset + count { start = time(max(offset, range.lowerBound)) }
            if range.upperBound <= offset + count {
                end = time(max(offset, range.upperBound))
                break
            }
        }
        guard let start, let end, end > start else { return nil }
        return (start, end)
    }

    /// 一句拆成的几段按 `minMs` 排开:太短的往旁边挪起点,整句的时间不够每段都显示满就不拆。
    /// `endMs` 是这一句唱完(不知道时是下一句开始)的时刻。
    static func paced(_ segments: [LyricsSegmenter.Segment], endMs: Int?, minMs: Int = minSegmentMs) -> [LyricsSegmenter.Segment] {
        var starts = segments.compactMap(\.part?.startMs)
        guard segments.count > 1, starts.count == segments.count, let first = segments.first else { return segments }
        if let endMs, endMs - starts[0] < segments.count * minMs {
            return [LyricsSegmenter.Segment(firstLine: first.firstLine, lastLine: first.lastLine)]
        }
        for k in 1..<starts.count { starts[k] = max(starts[k], starts[k - 1] + minMs) }
        var limit = endMs
        for k in stride(from: starts.count - 1, through: 1, by: -1) {
            if let limit { starts[k] = min(starts[k], limit - minMs) }
            limit = starts[k]
        }
        return segments.indices.map { k in
            guard let part = segments[k].part, part.startMs != starts[k] else { return segments[k] }
            return LyricsSegmenter.Segment(firstLine: segments[k].firstLine, lastLine: segments[k].lastLine,
                                           part: part.starting(at: starts[k]))
        }
    }
}

/// 量卡片上的字用哪种字体:粗体是歌词,另一种(中等粗细)是副行。
public struct LiveActivityCardFont: Hashable, Sendable {
    public let size: Int
    public let isBold: Bool

    public init(size: Int, isBold: Bool) {
        self.size = size
        self.isBold = isBold
    }
}
