import CoreGraphics

/// 常态总高度 = 顶行 + 下方歌词或进度条。展开、暂停和换歌都沿用同一条顶行，按钮不会跳动。
public struct NotchIslandSizing: Equatable, Sendable {
    public static let buttonSide: CGFloat = 28
    public static let buttonSpacing: CGFloat = 8
    public static let controlsWidth = 4 * buttonSide + 3 * buttonSpacing

    /// 左右各占除中间按钮外的一半。放不下时保留完整的第二行，不把按钮挤到歌名或音浪上。
    public static func fitsInlineHeader(width: CGFloat, height: CGFloat, centered: Bool, padding: CGFloat,
                                        artworkInset: CGFloat, waveWidth: CGFloat, actionsWidth: CGFloat) -> Bool {
        guard height >= 32 else { return false }
        let side = (width - (centered ? controlsWidth : 0)) / 2 - padding - NotchEarMetrics.innerInset
        let left = artworkInset + NotchEarMetrics.artworkSide(contentTopInset: height) + 8 + 68
        let right = waveWidth + actionsWidth
        return side >= max(left, right)
    }

    public let centeredControls: Bool
    public let heightRange: ClosedRange<Double>
    public let topRowHeight: CGFloat
    public let height: Double

    public init(screenTop: CGFloat, notchWidth: CGFloat, wantsControls: Bool, topRowLyrics: Bool,
                earLyrics: Bool, fontSize: CGFloat, belowHeight: CGFloat, requestedHeight: Double) {
        centeredControls = wantsControls && notchWidth == 0 && !topRowLyrics
        var minimum = screenTop
        if centeredControls { minimum = max(minimum, Self.buttonSide + 8) }
        if topRowLyrics || earLyrics {
            minimum = max(minimum, NotchLyricRowMetrics.mainLineHeight(fontSize: fontSize) + 6)
        }
        let lower = ceil(minimum + belowHeight)
        let upper = max(lower + 1, 72 + belowHeight)
        heightRange = Double(lower)...Double(upper)
        height = min(max(requestedHeight.isFinite ? requestedHeight.rounded() : 0, lower), upper)
        topRowHeight = CGFloat(height) - belowHeight
    }
}
