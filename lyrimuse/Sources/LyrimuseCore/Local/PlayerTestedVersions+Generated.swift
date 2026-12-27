// 由 scripts/gen-player-versions.py 从 shared/player-versions.json 生成,请勿手改。
// 登记新实测版本:改那份 JSON(或跑监控任务的 watch.py tested)→ 跑 `python3 scripts/gen-player-versions.py`。
// CI 跑 `--check` 对账,手改这里或忘了重新生成都会红。

import Foundation

/// 一个播放器(按 bundle id 各记各的)实测过的最高版本。
public struct PlayerTestedVersion: Sendable, Equatable {
    public let bundleID: String
    /// 这一行属于哪家播放器(`PlaybackPlayer` 的 rawValue)。多版本播放器每个 bundle id 一行,player 相同。
    public let player: String
    /// 浮层里显示的名字(reAMP、foobar2000 iPad 版 …)。
    public let name: String
    /// 实测过的最高版本号;空表示没有可比对的实测版本。
    public let testedHighest: String
    /// 比主版本号时取版本号的前几段数字。
    public let majorParts: Int
    /// 这一行参不参与「装的大版本超过实测」判断。scheme 非 semver、compareWith 非 shortVersion、
    /// 或没有实测版本的,一律 false。
    public let promptable: Bool
}

public enum PlayerTestedVersions {
    public static let all: [PlayerTestedVersion] = [
        .init(bundleID: "cn.toside.anylisten.desktop", player: "any_listen", name: "Any Listen", testedHighest: "0.10.1", majorParts: 1, promptable: true),
        .init(bundleID: "cn.toside.music.desktop", player: "lx_music", name: "洛雪音乐", testedHighest: "2.12.6", majorParts: 1, promptable: true),
        .init(bundleID: "cn.wenyu.bodian.bodianPc", player: "bodian_music", name: "波点音乐", testedHighest: "1.1.7", majorParts: 1, promptable: true),
        .init(bundleID: "com.amazon.music", player: "amazon_music", name: "Amazon Music", testedHighest: "9.5.2", majorParts: 1, promptable: true),
        .init(bundleID: "com.apple.Music", player: "apple_music", name: "Apple Music", testedHighest: "27.3.1", majorParts: 1, promptable: false),
        .init(bundleID: "com.apple.podcasts", player: "apple_podcasts", name: "Apple Podcasts", testedHighest: "27.3.1", majorParts: 1, promptable: false),
        .init(bundleID: "com.audirvana.Audirvana", player: "audirvana", name: "Audirvana 3.5", testedHighest: "3.5.50", majorParts: 1, promptable: true),
        .init(bundleID: "com.audirvana.Audirvana-Origin", player: "audirvana", name: "Audirvana Origin", testedHighest: "3.1.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.audirvana.Audirvana-Studio", player: "audirvana", name: "Audirvana Studio", testedHighest: "3.4.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.colliderli.iina", player: "iina", name: "IINA", testedHighest: "1.5.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.coppertino.Vox", player: "vox", name: "VOX", testedHighest: "3.8.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.digipine.pineplayer", player: "pine_player", name: "Pine Player", testedHighest: "7.0.4", majorParts: 1, promptable: true),
        .init(bundleID: "com.digipine.pineplayer.origin", player: "pine_player", name: "Pine Player Pro the Origin", testedHighest: "", majorParts: 1, promptable: false),
        .init(bundleID: "com.digipine.pineplayer.pro", player: "pine_player", name: "Pine Player Pro", testedHighest: "", majorParts: 1, promptable: false),
        .init(bundleID: "com.foobar2000.mac", player: "foobar2000", name: "foobar2000", testedHighest: "2.26", majorParts: 1, promptable: true),
        .init(bundleID: "com.foobar2000.mobile", player: "foobar2000", name: "foobar2000 iPad 版", testedHighest: "2.26.5", majorParts: 1, promptable: true),
        .init(bundleID: "com.github.th-ch.youtube-music", player: "pear_desktop", name: "Pear Desktop", testedHighest: "3.12.0", majorParts: 1, promptable: true),
        .init(bundleID: "com.kkbox.electron-app", player: "kkbox", name: "KKBOX", testedHighest: "26.10.4", majorParts: 1, promptable: false),
        .init(bundleID: "com.kugou.kgyouth", player: "kugou_music", name: "酷狗概念版", testedHighest: "5.3.4", majorParts: 1, promptable: true),
        .init(bundleID: "com.kugou.kugou1002", player: "kugou_music", name: "酷狗音乐 iPad 版", testedHighest: "20.9.4", majorParts: 1, promptable: true),
        .init(bundleID: "com.kugou.mac.Music", player: "kugou_music", name: "酷狗音乐", testedHighest: "20.3.8", majorParts: 1, promptable: true),
        .init(bundleID: "com.netease.163music", player: "netease_music", name: "网易云音乐", testedHighest: "3.1.15", majorParts: 1, promptable: true),
        .init(bundleID: "com.netease.cloudmusic", player: "netease_music", name: "网易云音乐 iPad 版", testedHighest: "9.6.43", majorParts: 1, promptable: true),
        .init(bundleID: "com.serato.seratodj", player: "serato_dj", name: "Serato DJ", testedHighest: "5.1.0", majorParts: 1, promptable: true),
        .init(bundleID: "com.sertacozercan.Kaset", player: "kaset", name: "Kaset", testedHighest: "0.14.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.soda.music", player: "soda_music", name: "汽水音乐", testedHighest: "3.9.0", majorParts: 1, promptable: true),
        .init(bundleID: "com.spotify.client", player: "spotify", name: "Spotify", testedHighest: "1.3.14.3042", majorParts: 2, promptable: true),
        .init(bundleID: "com.swinsian.Swinsian", player: "swinsian", name: "Swinsian", testedHighest: "3.0.8", majorParts: 1, promptable: true),
        .init(bundleID: "com.tencent.QQMusic", player: "qq_music", name: "QQ 音乐 iPad 版", testedHighest: "21.0.5", majorParts: 1, promptable: true),
        .init(bundleID: "com.tencent.QQMusicMac", player: "qq_music", name: "QQ 音乐", testedHighest: "11.12.0", majorParts: 1, promptable: true),
        .init(bundleID: "com.tencent.weread", player: "weread", name: "微信读书", testedHighest: "10.3.1", majorParts: 1, promptable: true),
        .init(bundleID: "com.wenyu.kwplayermac", player: "kuwo_music", name: "酷我音乐", testedHighest: "1.8.0", majorParts: 1, promptable: true),
        .init(bundleID: "dev.egoist.music", player: "mygo_music", name: "MyGo Music", testedHighest: "0.1.22", majorParts: 1, promptable: true),
        .init(bundleID: "io.github.grapedjuice.ytm-rs", player: "ytm_rs", name: "Aeri", testedHighest: "0.5.0", majorParts: 1, promptable: true),
        .init(bundleID: "org.cogx.cog", player: "cog", name: "Cog", testedHighest: "3890", majorParts: 1, promptable: false),
        .init(bundleID: "org.spotube.spotube", player: "spotube", name: "Spotube", testedHighest: "6.3.0", majorParts: 1, promptable: true),
        .init(bundleID: "org.spotube.spotube.nightly", player: "spotube", name: "Spotube Nightly", testedHighest: "2026-12-23-574", majorParts: 1, promptable: false),
        .init(bundleID: "org.videolan.vlc", player: "vlc", name: "VLC", testedHighest: "3.0.24", majorParts: 1, promptable: true),
        .init(bundleID: "oss.krtirtho.spotube", player: "spotube", name: "Spotube 5.x", testedHighest: "5.1.2", majorParts: 1, promptable: true),
        .init(bundleID: "ru.alexfreud.ReAmp", player: "reamp", name: "reAMP", testedHighest: "2.1.0", majorParts: 1, promptable: true),
        .init(bundleID: "streetvoice.streetvoice.streetvoicecn", player: "streetvoice_cn", name: "街声", testedHighest: "5.14.1", majorParts: 1, promptable: true),
        .init(bundleID: "tv.plex.plexamp", player: "plexamp", name: "Plexamp", testedHighest: "4.50.20", majorParts: 1, promptable: true),
    ]

    public static let byBundleID: [String: PlayerTestedVersion] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.bundleID, $0) })
}
