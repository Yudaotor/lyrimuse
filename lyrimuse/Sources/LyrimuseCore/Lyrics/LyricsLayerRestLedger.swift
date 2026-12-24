import Foundation

/// 图层版歌词列表里一行「不是当前行」时定格成的样子:整行全填色,唱过的行字停在上浮的高度(07 章决策 83)。
/// 定格只看这两样,别的(颜色、字形、位置)跟着建表走,表一换各行都是新建的。
public struct LyricsLayerRestPose: Equatable, Sendable {
    public let raised: Bool
    /// 唱过的字抬多高(点)。没唱过的行不浮,记成 0:字号变了、没唱过的行样子不变。
    public let lift: Double

    public init(raised: Bool, lift: Double) {
        self.raised = raised
        self.lift = raised ? lift : 0
    }
}

/// 各行上一次定格成了什么样(下标同列表的行)。要落的跟上一次一样就不重套,只重套样子真变了的那几行;
/// 新建的表、刚按时间轴走过的行(当前行)记成没画过,下一次必套。强制重排(拖完窗口、尺寸变了)也走这一套,
/// 不整张重套(07 章决策 231)。
public struct LyricsLayerRestLedger: Sendable {
    private var shown: [LyricsLayerRestPose?] = []

    public init() {}

    /// 这一拍要重套定格的行和要套成的样子,按行号升序。行数跟上一次不同(换了一张表)时全部算没画过;
    /// `active` 里的行此刻按时间轴走,不定格,记成没画过。
    /// `built` 是此刻建着图层的行(`LyricsLayerRowWindow`),nil = 全部;没建的行不看。
    public mutating func repaints(rows: Int, built: [Int]? = nil, active: Set<Int>,
                                  pose: (Int) -> LyricsLayerRestPose) -> [(row: Int, pose: LyricsLayerRestPose)] {
        if shown.count != rows { shown = Array(repeating: nil, count: rows) }
        var out: [(row: Int, pose: LyricsLayerRestPose)] = []
        for i in built ?? Array(0..<rows) where !active.contains(i) && shown.indices.contains(i) {
            let p = pose(i)
            guard shown[i] != p else { continue }
            shown[i] = p
            out.append((i, p))
        }
        for i in active where shown.indices.contains(i) { shown[i] = nil }
        return out
    }

    /// 这一行的图层拆掉了:记成没画过,再建出来时必套。
    public mutating func forget(_ row: Int) {
        if shown.indices.contains(row) { shown[row] = nil }
    }
}
