import CoreGraphics
import LyrimuseCoreBase

/// 相对卡片原有边距的额外内移量。两项随模块走，交换左右耳时不用重新调。
public struct NotchEarInsets: Equatable, Sendable {
    public static let range = 0.0...32.0
    public static let initial = 8.0
    public let artwork: CGFloat
    public let equalizer: CGFloat

    public static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value.rounded())) : initial
    }

    public init(artwork: Double = initial, equalizer: Double = initial) {
        self.artwork = CGFloat(Self.clamped(artwork))
        self.equalizer = CGFloat(Self.clamped(equalizer))
    }

    /// 两个图标同侧时音浪在外，封面只额外挪两者的差值，避免两个偏移相加。
    public func placement(hasArtwork: Bool, hasEqualizer: Bool, room: CGFloat) -> (outer: CGFloat, gap: CGFloat) {
        let available = max(0, room.rounded(.down))
        let cover = hasArtwork ? min(available, artwork) : 0
        guard hasEqualizer else { return (cover, 0) }
        let wave = min(available, equalizer)
        return (wave, max(0, cover - wave))
    }
}

/// 灵动岛顶行两只耳朵里图标类内容的尺寸:封面、App 图标、广告喇叭按顶行高度(刘海高)定边长,收起态耳宽跟着封面走。
/// App 侧 `NotchMetrics` 转发到这里,只有一份实现。见 05 章决策 213。
public enum NotchEarMetrics {
    /// 耳朵朝刘海那一侧的内缩。
    public static let innerInset: CGFloat = 6

    /// 封面边长。
    public static func artworkSide(contentTopInset: CGFloat) -> CGFloat { max(16, contentTopInset - 10) }

    /// App 图标、播放器图标的边长:比封面大 4pt,不超过顶行高减 4。
    public static func appIconSide(contentTopInset: CGFloat) -> CGFloat {
        min(contentTopInset - 4, artworkSide(contentTopInset: contentTopInset) + 4)
    }

    /// 广告喇叭的字号。
    public static func adIconSize(contentTopInset: CGFloat) -> CGFloat {
        max(11, artworkSide(contentTopInset: contentTopInset) * 0.56)
    }

    /// 收起态一只耳朵的宽度:34pt,封面更大(顶行高过 38pt)时跟着加宽到放得下封面和朝里的内缩。
    public static func collapsedEarWidth(contentTopInset: CGFloat) -> CGFloat {
        max(34, artworkSide(contentTopInset: contentTopInset) + innerInset)
    }

    /// 岛屏上不参与宽度下限的图标画多大:只画在让给系统灵动岛那段(`earGap`)以外,不像 `fittedSide` 那样往里溢出。
    /// `cardWidth` 是此刻这一态的卡片宽,顶行画着歌词时同样按它算。`widthPerSide` 同 `fittedSide`。
    public static func islandSide(_ side: CGFloat, widthPerSide: CGFloat = 1, cardWidth: CGFloat, earGap: CGFloat,
                                  cardPadding: CGFloat) -> CGFloat {
        guard widthPerSide > 0 else { return side }
        let limit = max(0, (cardWidth - earGap) / 2 - cardPadding - innerInset) / widthPerSide
        return limit >= side ? side : (limit * 2).rounded(.down) / 2
    }

    /// 一只耳朵里的内容最宽到多少还不碰卡片外沿(肩膀以内)和刘海。内容比耳朵宽时往两边各溢出一半,外侧能借的是
    /// 卡片内边距减肩膀那一截。
    public static func room(earWidth: CGFloat, cardPadding: CGFloat, contentTopInset: CGFloat) -> CGFloat {
        let outer = max(0, cardPadding - NotchOutline.shoulderRadius(notchHeight: contentTopInset))
        return max(0, earWidth - innerInset + 2 * min(outer, innerInset))
    }

    /// 不参与宽度下限的图标(没有曲目时的 App 图标、收起态的封面、广告喇叭)在宽 `earWidth` 的耳朵里画多大。
    /// `widthPerSide` 是内容宽跟边长(字号)的比。结果向下取到半个点。
    public static func fittedSide(_ side: CGFloat, widthPerSide: CGFloat = 1, earWidth: CGFloat, cardPadding: CGFloat,
                                  contentTopInset: CGFloat) -> CGFloat {
        guard widthPerSide > 0 else { return side }
        let limit = room(earWidth: earWidth, cardPadding: cardPadding, contentTopInset: contentTopInset) / widthPerSide
        return limit >= side ? side : (limit * 2).rounded(.down) / 2
    }
}
