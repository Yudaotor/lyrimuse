import Foundation

/// 没放歌时「歌词窗口」预览里那首示例歌的行和时间:停在当前句唱到一半的地方,一帧静止画面,不走时钟。
/// 文字由调用方按界面语言给。只给预览用,不进播放状态、歌词缓存和打卡(见 07 章决策 250)。
public enum SampleTrack {
    public static let durationMs = 218_000
    /// 当前句的起止;`positionMs` 正好在中间,逐字填色停在一半。
    static let currentStartMs = 80_000, currentDurationMs = 6_000
    public static let positionMs = currentStartMs + currentDurationMs / 2
    /// 当前句是第几行(0 起)。
    public static let currentIndex = 1
    private static let lineIntervalMs = 7_000

    /// `texts` 依次是上一句、当前句、后面几句;读音和译文只挂在当前句下面。
    public static func lines(texts: [String], romanization: String?, translation: String?) -> [LyricsWindowLine] {
        texts.enumerated().map { index, text in
            let current = index == currentIndex
            let start = currentStartMs + (index - currentIndex) * lineIntervalMs
            return LyricsWindowLine(
                id: "sample-\(index)", timeMs: start,
                line: SyncedLyricLine(romanization: current ? romanization : nil, translation: current ? translation : nil,
                                      mainText: nil, words: words(text, startMs: start, durationMs: currentDurationMs),
                                      wordGroups: nil, side: nil, plainText: text))
        }
    }

    /// 有空格的按词切(空格留在词尾),没有空格的汉字、假名逐字切,别的文字整句一个词。时间按字数摊。
    static func words(_ text: String, startMs: Int, durationMs: Int) -> [SyncedLyricWord] {
        var pieces: [String] = []
        if text.contains(" ") {
            for piece in text.split(separator: " ", omittingEmptySubsequences: true) { pieces.append(piece + " ") }
            if let last = pieces.popLast() { pieces.append(String(last.dropLast())) }
        } else if text.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }) {
            pieces = text.map(String.init)
        } else if !text.isEmpty {
            pieces = [text]
        }
        let total = max(1, pieces.reduce(0) { $0 + $1.count })
        var done = 0
        return pieces.map { piece in
            let from = durationMs * done / total
            done += piece.count
            return SyncedLyricWord(text: piece, startMs: startMs + from, durationMs: durationMs * done / total - from)
        }
    }
}
