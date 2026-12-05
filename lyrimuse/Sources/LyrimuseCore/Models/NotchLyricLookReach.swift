import Foundation
import LyrimuseCoreBase

/// 灵动岛歌词那几项设置此刻在哪一态画得出来。预设判等(`NotchStylePreset.VisibleSignature`)比不比某一项,设置页「歌词行」组、
/// 工具栏「歌词行」摘要、面板快捷设置露不露那一行,都按这一份判:控件出现的条件就是判等比这一项的条件。
///
/// 展开时歌词那一格总在画:开着多行歌词是列表,关着是展开那份歌词行(不看「歌词放在」,选「不显示」也照画)。
/// 所以卡拉OK、对齐方式在每一档都看得见;副行、歌词颜色每一档都至少分得出几档,分得出多少看下面。见 05 章决策 184。
public struct NotchLyricLookReach: Equatable, Sendable {
    public let location: NotchLyricsLocation
    /// 有耳朵放着歌词类模块(「歌词」「当前句」「下一句」),只放「下一句」的那只也算。
    public let hasEarLyrics: Bool
    public let expandedLyricList: Bool

    public init(location: NotchLyricsLocation, hasEarLyrics: Bool, expandedLyricList: Bool) {
        self.location = location
        self.hasEarLyrics = hasEarLyrics
        self.expandedLyricList = expandedLyricList
    }

    /// 稳态下方那一行:悬停时淡化、高度只管它。
    public var steadyRow: Bool { location == .lyricRow }

    /// 展开那份歌词行:多行歌词关着时展开就画它。
    public var expandedRow: Bool { !expandedLyricList }

    /// 画着某一份歌词行(稳态下方或展开那份):副行四档、无译文时、歌词行封面都画在它上面。
    public var anyLyricRow: Bool { steadyRow || expandedRow }

    /// 「耳朵里对齐」:有耳朵在画歌词。
    public var earAlignment: Bool { hasEarLyrics }

    /// 歌词颜色三档都分得出来:平时画着歌词(下方 / 中间 / 耳朵)或展开那份歌词行。只剩多行列表时彩虹跟强调色一样
    /// (`NotchLyricsColor.tintsExpandedLyricList`)。
    public var allLyricsColors: Bool { location != .hidden || hasEarLyrics || expandedRow }

    /// 歌词颜色此刻分得出来的那一档。
    public func visibleLyricsColor(_ color: NotchLyricsColor) -> NotchLyricsColor {
        allLyricsColors || color.tintsExpandedLyricList ? color : .accent
    }

    /// 副行此刻分得出来的那一档:画着歌词行时四档都分得出;只剩多行列表时只分得出译文 / 读音 / 没有
    /// (「下一句」在列表里本来就看得到,跟关着一样,`LyricSecondaryLine.showsLyricListSecondary`)。
    public func visibleSecondaryLine(_ secondary: LyricSecondaryLine) -> LyricSecondaryLine {
        anyLyricRow || secondary.showsLyricListSecondary ? secondary : .off
    }

    /// 无译文时 / 无读音时:画着某一份歌词行、且副行是译文 / 读音。多行列表里这句没有译文就空着,不看它。
    public func showsSecondaryFallback(_ secondary: LyricSecondaryLine) -> Bool {
        anyLyricRow && secondary.isPerLineText
    }
}
