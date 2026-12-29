import AppKit
import LyrimuseCore

/// 网页播放器平台(YouTube Music / Spotify 网页版)的图标。
///
/// 设置页和引导页「选择播放器」读这同一份实现,别各抄一张查表。
@MainActor
enum WebPlatformIcon {
    /// 平台图标。PNG 由 build.sh 拷进 Contents/Resources/,用 Bundle.main(不是 Bundle.module)加载,理由见 L10n.swift 顶部注释。
    /// 以后新增别的网页平台,再加一份资源 + 一个 case。
    /// 这里的 key 必须跟 `BrowserPositionProbe.supportedPlatforms` 里的 `id` 一字不差 ——
    /// 对不上不会编译报错,只表现成"那张平台卡的图标位空着"。
    static func image(_ platformID: String) -> NSImage? {
        switch platformID {
        case "youtubeMusic": return youtubeMusicIcon
        case "spotifyWeb": return spotifyIcon
        default: return nil
        }
    }

    /// 图片取自本机 `/Applications/Spotify.app` 的 `AppIcon.icns`。
    private static let spotifyIcon = bundled("SpotifyIcon")

    /// YouTube Music 是个网站,没有 `.app` 可取:图片是它网页应用清单里的官方图标(`music_icon_512x512.png`,红 #FF0033)。
    /// 中间的白环和三角必须是不透明的白,换图时别用镂空的单色素材:镂空处透出卡片底色,深色外观下会变深。
    private static let youtubeMusicIcon = bundled("YouTubeMusicIcon")

    /// 预先画成一组位图(`AppIconResolver.prerendered`),整张直接缩到几十像素满是锯齿。没走 build.sh 打包时(直接 swift build 跑)
    /// 找不到资源,退回 SF Symbol,别让图标位空着。
    private static func bundled(_ name: String) -> NSImage {
        guard let path = Bundle.main.path(forResource: name, ofType: "png"), let image = NSImage(contentsOfFile: path) else {
            return NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil) ?? NSImage()
        }
        return AppIconResolver.prerendered(image)
    }
}
