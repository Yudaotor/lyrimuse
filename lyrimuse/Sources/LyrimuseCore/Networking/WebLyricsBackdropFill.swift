import Foundation

/// 网页歌词(副屏)这一刻的底画什么。
public enum WebLyricsBackdropFill: Equatable, Sendable {
    /// 歌词窗口那套封面背景。
    case artwork
    /// 用户选的纯色 / 渐变。
    case custom
    /// 在放歌、跟随封面,却还没有封面:画窗口底色,跟 Mac 的外观走,字走系统前景色。别填黑:浅色外观下前景色是黑的。
    case windowBackground
    /// 停播:固定深色底、浅色字,不跟 Mac 的外观走。副屏常摆在桌边或晚上开着,整屏变白刺眼。见 19 章决策 53。
    case idleDark

    /// 停播那一档的底色,sRGB 灰度(同深色外观的窗口底色)。
    public static let idleGray = 30.0 / 255

    public static func resolve(followsArtwork: Bool, isIdle: Bool, hasLayers: Bool) -> WebLyricsBackdropFill {
        guard followsArtwork else { return .custom }
        if isIdle { return .idleDark }
        return hasLayers ? .artwork : .windowBackground
    }
}
