import CoreGraphics
import LyrimuseCoreBase

/// 逐词读音(一组字一列、读音标在这组字旁边的那种:假名、拼音、逐音节罗马字)标在字的上方还是下方。
/// 只管按组排成列的读音;没有逐词分组、整行显示的读音照旧是正文下面单独一行。列高不随它变,只换列里字和读音的上下顺序。
/// 见 10 章决策 78。
public enum PerWordReadingPosition: String, Sendable, CaseIterable {
    case above
    case below

    /// 没设过、存的值认不出时用的那一档。
    public static let standard: PerWordReadingPosition = .below

    /// 设置里存的原始值(`np:perWordReadingPosition`)读成哪一档。
    public static func stored(_ raw: String?) -> PerWordReadingPosition {
        raw.flatMap(PerWordReadingPosition.init(rawValue:)) ?? standard
    }

    /// 一列里字和读音各自的顶边离列顶多远(y 向下)。
    /// - `mainHeight`:字那一格的高。
    /// - `readingHeight`:这一列读音的高。
    /// - `gap`:读音跟字之间多出来的距离,可以是负的。
    /// - `readingBand`:同一折行里各列读音最高的那个;不传 = 这一列自己的。上方时读音贴着这条带的底边,
    ///   各列读音高矮不一也贴着字排成一条线。
    /// 两档整列一样高(字格 + 间距 + 读音带),换档不改行高。
    public func offsets(mainHeight: CGFloat, readingHeight: CGFloat, gap: CGFloat,
                        readingBand: CGFloat? = nil) -> (main: CGFloat, reading: CGFloat) {
        let band = max(readingBand ?? readingHeight, readingHeight)
        switch self {
        case .below:
            return (0, mainHeight + gap)
        case .above:
            let main = max(0, band + gap)
            return (main, max(0, main - gap - readingHeight))
        }
    }
}
