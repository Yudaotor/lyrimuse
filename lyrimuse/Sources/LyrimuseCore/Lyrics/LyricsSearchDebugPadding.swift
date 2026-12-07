import Foundation

/// `debug/lyrics-search-pad?count=<n>`:「搜索歌词…」收到的候选不到 n 条时,拿已有的几条做变体补满。一个源只回一条,
/// 真搜索凑不到二三十条,量候选多时行上对照的耗时靠它。见 11 章决策 193。
public enum LyricsSearchDebugPadding {
    public static let maxCount = 60

    /// 一条候选第 `round` 个变体(从 1 数)的正文,只由原文和 `round` 定。双数在开头加一行 `[offset:]`:字一样、整体错开,
    /// 对齐最便宜;单数把带时间戳的各句的字倒过来排、时间戳不动(大部分对不上,对齐最贵),开头加一行 `[re:]` 让各轮不重样。
    public static func variant(_ lyrics: String, round: Int) -> String {
        if round % 2 == 0 { return "[offset:\(300 + round * 50)]\n" + lyrics }
        var lines = lyrics.components(separatedBy: "\n")
        var timed: [(line: Int, tags: Substring, text: Substring)] = []
        for (i, line) in lines.enumerated() {
            let tagsEnd = timeTagsEnd(line)
            if tagsEnd > line.startIndex { timed.append((i, line[..<tagsEnd], line[tagsEnd...])) }
        }
        let texts = timed.map(\.text).reversed()
        for (slot, text) in zip(timed, texts) { lines[slot.line] = String(slot.tags) + text }
        return "[re:lyrimuse-pad-\(round)]\n" + lines.joined(separator: "\n")
    }

    /// 行首连着的 `[mm:ss.xx]` 时间戳到哪儿为止;不是时间戳开头的行返回 `startIndex`(`[ti:]` 这类标签不算)。
    private static func timeTagsEnd(_ line: String) -> String.Index {
        var end = line.startIndex
        while line[end...].hasPrefix("["), let close = line[end...].firstIndex(of: "]") {
            let body = line[line.index(after: end)..<close]
            guard let first = body.first, first.isNumber, body.contains(":") else { break }
            end = line.index(after: close)
        }
        return end
    }
}
