import Foundation

/// 实时活动点开后的卡片有哪几套样式、每套能开关哪些内容、版式里会影响排几行的几个尺寸。
///
/// 跟 `LiveActivityState.swift` 一样由主程序、扩展和桥各编一遍,只能依赖 Foundation。
/// rawValue 写进 UserDefaults 和交给扩展的内容,不改名。
public enum LiveActivityCardStyle: String, CaseIterable, Codable, Hashable, Sendable {
    /// 封面和歌名在上,一句歌词,进度条。
    case classic
    /// 前后几句一起显示。
    case list
    /// 只突出当前这一句。
    case focus
}

public enum LiveActivityPillStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case coverAndLyrics
    /// 第二行换成译文或下一句。
    case lyricsAndSecondary
    /// 不放封面,左右两侧都是字。
    case wide
}

/// 菜单栏胶囊一侧的字排多宽(扩展里排版用的 pt)。断句(`LiveActivityText`)和画(`LiveActivityPillViews.swift`)都从这里取。
public enum LiveActivityPillMetrics {
    /// 出厂的宽,也是最宽:系统给一侧的上限就是这么多,再宽会被裁。
    public static let defaultTextWidth = 118

    /// 最窄:12 号字一行还放得下五个汉字。「歌词和副行」一段只有一行,再窄就有太多句子来不及拆、被截断。
    public static func minTextWidth(_ style: LiveActivityPillStyle) -> Int { style == .lyricsAndSecondary ? 80 : 66 }

    public static func clamped(_ width: Int, style: LiveActivityPillStyle) -> Int {
        min(max(width, minTextWidth(style)), defaultTextWidth)
    }

    /// 系统把整枚胶囊画在菜单栏上时占多宽(pt,跟真胶囊差不到 1)。系统按 0.8 倍画,两头各留一截;加宽那种两侧都是字。
    public static func barWidth(_ textWidth: Int, style: LiveActivityPillStyle) -> Int {
        Int((style == .wide ? Double(textWidth) * 1.6 + 36.2 : Double(textWidth) * 0.8 + 47.6).rounded())
    }
}

/// 卡片上能逐项开关的内容。位的含义写进交给扩展的内容,只加不改。
public struct LiveActivityCardItems: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let cover = LiveActivityCardItems(rawValue: 1)
    /// 歌名和歌手。
    public static let title = LiveActivityCardItems(rawValue: 2)
    public static let lyric = LiveActivityCardItems(rawValue: 4)
    public static let secondary = LiveActivityCardItems(rawValue: 8)
    public static let progress = LiveActivityCardItems(rawValue: 16)
    public static let times = LiveActivityCardItems(rawValue: 32)
    /// 背景用封面的颜色。
    public static let tint = LiveActivityCardItems(rawValue: 64)

    /// 这一套出厂时画哪些。
    public static func factory(_ style: LiveActivityCardStyle) -> LiveActivityCardItems {
        switch style {
        case .classic: return [.cover, .title, .lyric, .progress, .times]
        case .list: return [.cover, .title, .lyric, .secondary, .progress]
        case .focus: return [.cover, .title, .lyric, .secondary, .progress, .tint]
        }
    }

    /// 自己就能撑起一张卡片的几项。
    public static let content: LiveActivityCardItems = [.cover, .title, .lyric, .progress]

    /// 内容全关时留着歌词,卡片不会是空的。
    public var nonEmpty: LiveActivityCardItems { isDisjoint(with: Self.content) ? union(.lyric) : self }

    /// 是不是只剩这一项内容,再关卡片就空了。
    public func isLastContent(_ item: LiveActivityCardItems) -> Bool { intersection(Self.content) == item }

    /// 真正画出来的几项:没有内容可画的去掉,剩下的都没内容时留一项,卡片不会是空的。
    public func drawn(hasLyric: Bool, hasDuration: Bool, isStale: Bool) -> LiveActivityCardItems {
        let wanted = nonEmpty
        var out = wanted
        if isStale { out.subtract([.lyric, .secondary, .progress, .times]) }
        if !hasLyric { out.subtract([.lyric, .secondary]) }
        if !out.contains(.lyric) { out.remove(.secondary) }
        if !hasDuration { out.remove(.progress) }
        if !out.contains(.progress) { out.remove(.times) }
        if out.isDisjoint(with: [.title, .lyric, .progress]), !wanted.isDisjoint(with: [.title, .lyric, .progress]) {
            out.insert(.title)
        }
        return out
    }
}

/// 卡片的尺寸,单位是扩展代码里的点;系统在菜单栏上按 0.8 倍画。
public enum LiveActivityCardMetrics {
    /// 内容区宽。
    public static let contentWidth: Double = 376
    public static let padding: Double = 16
    public static let listLineChoices = [3, 5, 7]
    public static let defaultListLines = 5
    /// 歌词列表里前后几句每句占的高。
    public static let listRowHeight: Double = 24
    public static let listLyricSize = 19
    /// 默认那套的当前句是 `.title3`,在 macOS 上是这么大。
    public static let classicLyricSize = 15
    public static let listLyricRowHeight: Double = 23
    /// 当前这句上下各留这么多。
    public static let listCurrentPadding: Double = 4
    public static let listSecondarySpacing: Double = 3

    /// 副行的字号:一行放得下用大的,放不下折成几行时用小的。
    public static func secondarySizes(_ style: LiveActivityCardStyle) -> (single: Int, wrapped: Int) {
        style == .focus ? (15, 13) : (13, 12)
    }

    public static func secondaryRowHeight(_ size: Int) -> Double { Double(size) + 3 }

    /// 歌词列表里排哪几句。
    public struct ListLayout: Equatable, Sendable {
        public var before: Int
        public var after: Int
        /// 整块的高。选定行数后不随内容变,换句时卡片不会一高一矮;当前这句实在太长时才撑高。
        public var height: Double
    }

    /// `lyricRows`、`secondaryRows`:当前这句的歌词、副行各折成几行;`showsSecondary` 是这首歌有没有副行,
    /// 有的话这一句没有也照样留一行高。
    public static func listLayout(lines: Int, lyricRows: Int, secondaryRows: Int, showsSecondary: Bool,
                                  before: Int, after: Int) -> ListLayout {
        let sizes = secondarySizes(.list)
        let single = showsSecondary ? listSecondarySpacing + secondaryRowHeight(sizes.single) : 0
        let wrapped = listSecondarySpacing + Double(secondaryRows) * secondaryRowHeight(sizes.wrapped)
        let current = Double(max(lyricRows, 1)) * (listLyricRowHeight + 1) - 1 + listCurrentPadding * 2
            + (showsSecondary && secondaryRows > 1 ? wrapped : single)
        let height = max(Double(max(lines, 1) - 1) * listRowHeight + listLyricRowHeight + listCurrentPadding * 2 + 1 + single, current)
        let room = Int((height - current + 0.5) / listRowHeight)
        // 上面的位置有得让时先给下一句:人往前读。
        let wanted = min(before, lines >= 7 ? 2 : 1)
        let shownBefore = after > 0 ? min(wanted, max(room - 1, 0)) : min(wanted, room)
        return ListLayout(before: shownBefore, after: min(after, room - shownBefore), height: height)
    }
}
