import AppKit
import LyrimuseCore
import os

/// 打开歌词来源处的链接(`LyricsSourceLink`):歌词窗口简介的「来源」行、歌词管理详情的来源胶囊、搜索候选歌词面板的来源标、
/// 歌词版本对照表的「歌词来源」格共用。用默认浏览器打开(`ExternalOpener`,`debug/hold-opens` 开着时只记下地址)。
@MainActor
enum LyricsSourceLinkOpener {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "lyrics-source-link")

    static func open(_ url: URL) {
        logger.notice("lyrics source link open \(url.absoluteString, privacy: .public)")
        ExternalOpener.open(url)
    }

    /// 悬停提示:「在 Megalobiz 上查看这首歌的歌词」。ytm-rs 那份只有出自 Unison 时才有链接,链过去的是 Unison。
    static func help(source: String) -> String {
        String(format: L10n.t("在 %@ 上查看这首歌的歌词"), source == "ytmrs" ? LyricsCredit.siteName : sourceDisplayName(source))
    }
}
