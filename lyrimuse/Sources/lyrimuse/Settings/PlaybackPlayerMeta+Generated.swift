// 由 scripts/gen-players.py 从 shared/players.json 生成,请勿手改。
// 接一个新播放器:改那份 JSON → 跑 `python3 scripts/gen-players.py` → 补一张品牌图标。
// CI 跑 `--check` 对账,手改这里会红。
//
// 展示层的每播放器一行数据。类型本身在 LyrimuseCore(见 PlaybackPlayer+Generated.swift)
// —— MediaControlClient / LocalPlaybackSource 也要认它,而它们在被依赖的下层。

import SwiftUI

import LyrimuseCore

extension PlaybackPlayer {
    public var displayName: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .qqMusic: return L10n.t("QQ 音乐")
        case .netease: return L10n.t("网易云音乐")
        case .kugou: return L10n.t("酷狗音乐")
        case .kuwo: return L10n.t("酷我音乐")
        case .bodian: return L10n.t("波点音乐")
        case .soda: return L10n.t("汽水音乐")
        case .kkbox: return "KKBOX"
        case .streetVoiceCN: return L10n.t("街声")
        case .spotify: return "Spotify"
        case .amazonMusic: return "Amazon Music"
        case .kaset: return "Kaset"
        case .pearDesktop: return "Pear Desktop"
        case .reamp: return "Reamp"
        case .lxMusic: return L10n.t("洛雪音乐")
        case .vox: return "VOX"
        case .pinePlayer: return "Pine Player"
        case .foobar2000: return "foobar2000"
        case .swinsian: return "Swinsian"
        case .plexamp: return "Plexamp"
        case .mygoMusic: return "MyGo Music"
        case .audirvana: return "Audirvana"
        case .cog: return "Cog"
        case .weread: return L10n.t("微信读书")
        case .seratoDJ: return "Serato DJ"
        case .iina: return "IINA"
        case .anyListen: return "Any Listen"
        case .vlc: return "VLC"
        case .applePodcasts: return L10n.t("Apple 播客")
        case .ytmRs: return YtmRsEdition.displayName
        case .spotube: return "Spotube"
        case .auto: return L10n.t("自动识别")
        }
    }

    /// 没装这个 App 时的占位色。品牌色跟「歌词来源」复用同一份(`sourceColor`)——
    /// 国内三家本来就是同一批 App,没理由维护第二份配色映射。
    public var tintColor: Color {
        switch self {
        case .appleMusic: return Color(red: 0.98, green: 0.2, blue: 0.35)
        case .qqMusic: return sourceColor("qq")
        case .netease: return sourceColor("netease")
        case .kugou: return sourceColor("kugou")
        case .kuwo: return sourceColor("kuwo")
        case .bodian: return Color(red: 0.02, green: 0.76, blue: 0.6)
        case .soda: return Color(red: 0.3, green: 0.85, blue: 0.35)
        case .kkbox: return Color(red: 0.0, green: 0.85, blue: 0.97)
        case .streetVoiceCN: return Color(red: 0.98, green: 0.35, blue: 0.37)
        case .spotify: return Color(red: 0.11, green: 0.73, blue: 0.33)
        case .amazonMusic: return Color(red: 0.12, green: 0.85, blue: 0.88)
        case .kaset: return Color(red: 0.94, green: 0.12, blue: 0.36)
        case .pearDesktop: return Color(red: 0.94, green: 0.27, blue: 0.4)
        case .reamp: return Color(red: 1.0, green: 0.58, blue: 0.0)
        case .lxMusic: return Color(red: 0.37, green: 0.84, blue: 0.6)
        case .vox: return Color(red: 0.96, green: 0.62, blue: 0.07)
        case .pinePlayer: return Color(red: 0.36, green: 0.66, blue: 0.24)
        case .foobar2000: return Color(red: 0.6, green: 0.6, blue: 0.62)
        case .swinsian: return Color(red: 0.95, green: 0.67, blue: 0.13)
        case .plexamp: return Color(red: 0.9, green: 0.63, blue: 0.05)
        case .mygoMusic: return Color(red: 0.95, green: 0.27, blue: 0.27)
        case .audirvana: return Color(red: 0.47, green: 0.44, blue: 0.9)
        case .cog: return Color(red: 0.96, green: 0.55, blue: 0.12)
        case .weread: return Color(red: 0.16, green: 0.6, blue: 0.98)
        case .seratoDJ: return Color(red: 0.05, green: 0.56, blue: 0.33)
        case .iina: return Color(red: 0.16, green: 0.6, blue: 0.96)
        case .anyListen: return Color(red: 0.31, green: 0.38, blue: 0.82)
        case .vlc: return Color(red: 0.96, green: 0.52, blue: 0.07)
        case .applePodcasts: return Color(red: 0.6, green: 0.29, blue: 0.89)
        case .ytmRs: return Color(red: 0.95, green: 0.1, blue: 0.1)
        case .spotube: return Color(red: 0.2, green: 0.42, blue: 1.0)
        case .auto: return .secondary
        }
    }

    public var fallbackSymbolName: String {
        switch self {
        case .appleMusic: return "music.note"
        case .qqMusic: return "music.note"
        case .netease: return "music.note"
        case .kugou: return "music.note"
        case .kuwo: return "music.note"
        case .bodian: return "music.note"
        case .soda: return "music.note"
        case .kkbox: return "music.note"
        case .streetVoiceCN: return "music.note"
        case .spotify: return "music.note"
        case .amazonMusic: return "music.note"
        case .kaset: return "music.note"
        case .pearDesktop: return "music.note"
        case .reamp: return "music.note"
        case .lxMusic: return "music.note"
        case .vox: return "hifispeaker"
        case .pinePlayer: return "music.note"
        case .foobar2000: return "music.note"
        case .swinsian: return "waveform"
        case .plexamp: return "music.note.house"
        case .mygoMusic: return "music.note"
        case .audirvana: return "waveform"
        case .cog: return "waveform"
        case .weread: return "book"
        case .seratoDJ: return "dial.medium"
        case .iina: return "play.rectangle"
        case .anyListen: return "music.note"
        case .vlc: return "play.rectangle"
        case .applePodcasts: return "mic"
        case .ytmRs: return "music.note"
        case .spotube: return "music.note"
        case .auto: return "wand.and.stars"
        }
    }

    /// 这台机器没装对应 App 时,`AppIconResolver.icon(bundledResourceName:)` 去找哪张
    /// 随包打包的品牌图。nil = 没有这一层,直接落到 tintColor + fallbackSymbolName。
    public var bundledIconResourceName: String? {
        switch self {
        case .appleMusic: return nil
        case .qqMusic: return "QQMusicIcon"
        case .netease: return "NeteaseIcon"
        case .kugou: return "KugouIcon"
        case .kuwo: return "KuwoIcon"
        case .bodian: return "BodianIcon"
        case .soda: return "SodaMusicIcon"
        case .kkbox: return "KKBOXIcon"
        case .streetVoiceCN: return "StreetVoiceCNIcon"
        case .spotify: return "SpotifyIcon"
        case .amazonMusic: return "AmazonMusicIcon"
        case .kaset: return "KasetIcon"
        case .pearDesktop: return "PearDesktopIcon"
        case .reamp: return "ReampIcon"
        case .lxMusic: return "LXMusicIcon"
        case .vox: return "VoxIcon"
        case .pinePlayer: return "PinePlayerIcon"
        case .foobar2000: return "Foobar2000Icon"
        case .swinsian: return "SwinsianIcon"
        case .plexamp: return "PlexampIcon"
        case .mygoMusic: return "MyGoMusicIcon"
        case .audirvana: return "AudirvanaIcon"
        case .cog: return "CogIcon"
        case .weread: return "WeReadIcon"
        case .seratoDJ: return "SeratoDJIcon"
        case .iina: return "IINAIcon"
        case .anyListen: return "AnyListenIcon"
        case .vlc: return "VLCIcon"
        case .applePodcasts: return nil
        case .ytmRs: return "YtmRsIcon"
        case .spotube: return "SpotubeIcon"
        case .auto: return nil
        }
    }

    public static let displayOrderForSimplifiedChinese: [PlaybackPlayer] = [.appleMusic, .qqMusic, .netease, .kugou, .kuwo, .bodian, .soda, .lxMusic, .kkbox, .streetVoiceCN, .spotify, .amazonMusic, .kaset, .pearDesktop, .ytmRs, .spotube, .reamp, .vox, .pinePlayer, .foobar2000, .swinsian, .plexamp, .mygoMusic, .audirvana, .cog, .weread, .applePodcasts, .seratoDJ, .iina, .anyListen, .vlc, .auto]

    public static let displayOrderDefault: [PlaybackPlayer] = [.appleMusic, .spotify, .amazonMusic, .kaset, .pearDesktop, .ytmRs, .spotube, .kkbox, .streetVoiceCN, .qqMusic, .netease, .kugou, .kuwo, .bodian, .soda, .lxMusic, .reamp, .vox, .pinePlayer, .foobar2000, .swinsian, .plexamp, .mygoMusic, .audirvana, .cog, .weread, .applePodcasts, .seratoDJ, .iina, .anyListen, .vlc, .auto]
}
