import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 实时活动胶囊右侧那块字怎么分行、长句怎么拆段。
///
/// 胶囊右侧最多两行、不能滚动,所以这个面固定拆长句,不跟「长句拆开」开关走:一段就是胶囊里的两行。
public enum LiveActivityText {
    /// 一行的宽(pt)。扩展里 `CompactText` 的宽写死成同一个数,两处一起改。
    public static let rowWidth: CGFloat = 118
    /// 拆出来的一段至少显示这么久。
    public static let minSegmentMs = 1_200
    /// 间奏、前奏里显示的静止占位。
    public static let interludeText = "•••"

    /// 按「两行都放得下」断句的预算。`measure` 量一行字多宽。
    public static func budget(key: AnyHashable, measure: @escaping (String) -> CGFloat) -> LineLayoutBudget {
        // 试断点时同一截字要量很多遍。
        let cache = WidthCache()
        let cached: (String) -> CGFloat = { text in
            if let width = cache.widths[text] { return width }
            let width = measure(text)
            cache.widths[text] = width
            return width
        }
        return LineLayoutBudget(key: key, maxWidth: rowWidth * 2) { layoutWidth($0, measure: cached) }
    }

    private final class WidthCache { var widths: [String: CGFloat] = [:] }

    /// 给断句用的宽:放得下两行,当且仅当它不超过 `rowWidth` 的两倍。
    /// 一个断不开的词按它自己的宽算(逐词相加时才等于整句的宽),超过一行时按两倍算,那样一定判成放不下。
    static func layoutWidth(_ text: String, measure: (String) -> CGFloat) -> CGFloat {
        let whole = measure(text)
        guard whole > rowWidth else { return whole }
        let narrowest = cuts(text, measure: measure).map { max($0.head, $0.tail) }.min() ?? whole
        return max(whole, narrowest * 2)
    }

    /// 一段字分成一行或两行,每行是它在原文里的字符范围(首尾空白不算)。
    /// 两行都放得下时取最匀称的断法;怎么断都放不下时第一行装满,第二行由扩展截断加省略号。
    public static func rowRanges(_ text: String, measure: (String) -> CGFloat) -> [Range<Int>] {
        let all = trimmedRange(Array(text), 0..<text.count)
        guard !all.isEmpty else { return [] }
        guard measure(text) > rowWidth else { return [all] }
        let candidates = cuts(text, measure: measure)
        let cut = candidates.filter { $0.head <= rowWidth && $0.tail <= rowWidth }
            .min { $0.cost < $1.cost }
            ?? candidates.last { $0.head <= rowWidth }
            ?? candidates.min { max($0.head, $0.tail) < max($1.head, $1.tail) }
        guard let cut else { return [all] }
        let characters = Array(text)
        return [trimmedRange(characters, 0..<cut.offset), trimmedRange(characters, cut.offset..<characters.count)]
            .filter { !$0.isEmpty }
    }

    public static func rows(_ text: String, measure: (String) -> CGFloat) -> [String] {
        let characters = Array(text)
        return rowRanges(text, measure: measure).map { String(characters[$0]) }
    }

    private struct Cut {
        /// 第二行从第几个字符开始。
        let offset: Int
        let head: CGFloat
        let tail: CGFloat
        let cost: CGFloat
    }

    private static func cuts(_ text: String, measure: (String) -> CGFloat) -> [Cut] {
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

    /// 一句拆成的几段按 `minSegmentMs` 排开:太短的往旁边挪起点,整句的时间不够每段都显示满就不拆。
    /// `endMs` 是这一句唱完(不知道时是下一句开始)的时刻。
    static func paced(_ segments: [LyricsSegmenter.Segment], endMs: Int?) -> [LyricsSegmenter.Segment] {
        var starts = segments.compactMap(\.part?.startMs)
        guard segments.count > 1, starts.count == segments.count, let first = segments.first else { return segments }
        if let endMs, endMs - starts[0] < segments.count * minSegmentMs {
            return [LyricsSegmenter.Segment(firstLine: first.firstLine, lastLine: first.lastLine)]
        }
        for k in 1..<starts.count { starts[k] = max(starts[k], starts[k - 1] + minSegmentMs) }
        var limit = endMs
        for k in stride(from: starts.count - 1, through: 1, by: -1) {
            if let limit { starts[k] = min(starts[k], limit - minSegmentMs) }
            limit = starts[k]
        }
        return segments.indices.map { k in
            guard let part = segments[k].part, part.startMs != starts[k] else { return segments[k] }
            return LyricsSegmenter.Segment(firstLine: segments[k].firstLine, lastLine: segments[k].lastLine,
                                           part: part.starting(at: starts[k]))
        }
    }
}
