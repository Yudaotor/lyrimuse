import CoreGraphics

/// 网页副屏「你的常听」那两排分段的尺寸。面板按两排里宽的那一排加宽(照歌词窗口,面板跟着内容变宽),画面放不下时
/// 分段收进面板里:先收每格左右的空,再缩字。见 19 章决策 54。
public enum WebLyricsSegments {
    /// 每格里字至少占这么宽(短标签各格一样宽)。
    public static let minText: CGFloat = 52
    /// 每格左右的空加起来。
    public static let padding: CGFloat = 12
    public static let tightestPadding: CGFloat = 4
    /// 格与格之间、外圈每边。
    public static let gap: CGFloat = 2
    /// 字最多缩到几成,再放不下由画字的那边截成「…」。
    public static let smallestTextScale: CGFloat = 0.75

    public struct Row: Equatable, Sendable {
        public var cells: [CGFloat]
        public var textScale: CGFloat
        /// 每格里留给字的宽。
        public var textWidths: [CGFloat]

        public init(cells: [CGFloat], textScale: CGFloat, textWidths: [CGFloat]) {
            self.cells = cells
            self.textScale = textScale
            self.textWidths = textWidths
        }
    }

    /// 不管面板多宽时这一排要占的宽。
    public static func naturalWidth(_ texts: [CGFloat]) -> CGFloat {
        texts.map { max(minText, $0) + padding }.reduce(0, +) + chrome(texts.count)
    }

    /// 这一排放进 `available` 里各格多宽。`texts` 是各格字的宽,按选中(半粗)和没选中里宽的那个给,换档时各格不挪位置。
    public static func row(_ texts: [CGFloat], available: CGFloat) -> Row {
        guard !texts.isEmpty else { return Row(cells: [], textScale: 1, textWidths: []) }
        if naturalWidth(texts) <= available {
            return Row(cells: texts.map { max(minText, $0) + padding }, textScale: 1, textWidths: texts)
        }
        let room = max(0, available - chrome(texts.count))
        let n = CGFloat(texts.count), sum = texts.reduce(0, +)
        let pad = min(padding, (room - sum) / n)
        if pad >= tightestPadding {
            return Row(cells: texts.map { $0 + pad }, textScale: 1, textWidths: texts)
        }
        let textRoom = max(0, room - n * tightestPadding)
        let fit = sum > 0 ? textRoom / sum : 1
        let widths = texts.map { $0 * fit }
        return Row(cells: widths.map { $0 + tightestPadding }, textScale: min(1, max(smallestTextScale, fit)), textWidths: widths)
    }

    private static func chrome(_ count: Int) -> CGFloat { gap * CGFloat(max(0, count - 1)) + 2 * gap }
}
