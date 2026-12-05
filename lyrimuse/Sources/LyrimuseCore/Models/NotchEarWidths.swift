import CoreGraphics
import LyrimuseCoreBase

/// 灵动岛卡片左右两侧各伸出刘海多少:外露宽 = 刘海边沿到卡片外沿,含卡片内边距和朝刘海那侧的内缩
/// (歌词槽 = 外露宽 − 内边距 − 内缩)。没有刘海的屏把中线当成宽 0 的刘海,从中线往两侧量。
///
/// App 里两只耳朵恒等宽、卡片以刘海为中心(05 章决策 171);`offset` 不为 0 的几何只在 Core 的卡片布局里留着。
public struct NotchEarSpan: Equatable, Sendable {
    public var left: CGFloat
    public var right: CGFloat

    public init(left: CGFloat, right: CGFloat) {
        self.left = left
        self.right = right
    }

    /// 以刘海为中心、宽 `cardWidth` 的卡片两侧各伸出多少。
    public static func symmetric(cardWidth: CGFloat, notchWidth: CGFloat) -> NotchEarSpan {
        let side = (cardWidth - notchWidth) / 2
        return NotchEarSpan(left: side, right: side)
    }

    /// 宽 `cardWidth`、中心比刘海中心往右偏 `offset` 的卡片两侧各伸出多少。
    public static func of(cardWidth: CGFloat, offset: CGFloat, notchWidth: CGFloat) -> NotchEarSpan {
        let half = (cardWidth - notchWidth) / 2
        return NotchEarSpan(left: half - offset, right: half + offset)
    }

    /// 卡片宽:刘海加两侧外露宽。
    public func cardWidth(notchWidth: CGFloat) -> CGFloat {
        notchWidth + left + right
    }

    /// 卡片中心比刘海中心往右偏多少(右侧宽时为正)。
    public var offset: CGFloat {
        (right - left) / 2
    }
}

/// 收起态两侧各伸出多少。
public enum NotchEarWidths {
    /// 收起态两侧:每侧 `min(稳态外露宽, 收起那一段)`。有刘海时收起那一段 = 收起耳宽 + 内边距;没有刘海的屏中间按
    /// `NotchCardLayout.collapsedGapWithoutNotch` 留空(05 章决策 128),从中线量起先加一半空当。两侧相等时等于两耳等宽的收起宽。
    public static func collapsed(_ steady: NotchEarSpan, notchWidth: CGFloat, collapsedEarWidth: CGFloat,
                                 cardPadding: CGFloat) -> NotchEarSpan {
        let gapHalf = notchWidth > 0 ? 0 : NotchCardLayout.collapsedGapWithoutNotch / 2
        let limit = gapHalf + collapsedEarWidth + cardPadding
        return NotchEarSpan(left: min(steady.left, limit), right: min(steady.right, limit))
    }
}
