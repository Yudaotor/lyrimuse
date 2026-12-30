import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 内置播放器里能按 bundle id 分开的几个版本(设置「音乐 App」格子右上角的版本角标、点开的版本浮层),以及用户关掉的那几个。
///
/// 存法是一张排除表:features.json 的 `player_variants_off`(bundle id 数组),缺失 / 空 = 全部版本都认,`players` 不动。
/// 关掉的版本两种模式(自动识别、手动勾选)下都不认:它报的会话按没人在报处理(`MediaControlClient` 取原始快照那一处),
/// 单问会话、封面时跳过它(`PlayerBundleAliases.inProbeOrder`),拉起播放器时不开它;不进系统会话、直接问脚本的 Audirvana 挑版本时跳过它
/// (`AudirvanaPlayerInfo.runningBundleID`)。引擎不做这道门控。见 02 章决策 362。
///
/// 目录里每款播放器的 bundle id 必须跟 `PlayerBundleAliases.aliases` 加本体逐个对上(selftest player-variants 组守着):
/// 新接一个别的版本时两处一起加。按 bundle id 分不开的(Serato DJ Lite / Pro、汽水 iPhone / Mac)不进目录。
public struct PlayerVariant: Equatable, Identifiable {
    /// 界面上怎么叫它:`mac` / `ipad` / `concept` 由 App 按界面语言给名字,`named` 用 `name` 原样。
    public enum Kind: String, Sendable { case mac, ipad, concept, named }

    public let bundleID: String
    public let player: PlaybackPlayer
    public let kind: Kind
    public let name: String
    /// 喜欢、播放模式、音量都做不了(另一个程序的版本,见 `PlayerBundleAliases.otherClients`)。
    public let limited: Bool

    public var id: String { bundleID }

    init(_ bundleID: String, _ player: PlaybackPlayer, _ kind: Kind, name: String = "", limited: Bool = false) {
        self.bundleID = bundleID
        self.player = player
        self.kind = kind
        self.name = name
        self.limited = limited
    }
}

public enum PlayerVariants {
    /// 有两个以上可分开的版本的播放器,本体在前,其余按界面上的次序。
    public static let catalog: [PlaybackPlayer: [PlayerVariant]] = [
        .qqMusic: [
            PlayerVariant(PlaybackPlayer.qqMusic.bundleIdentifier, .qqMusic, .mac),
            PlayerVariant(QQIPadNowPlaying.bundleID, .qqMusic, .ipad, limited: true),
        ],
        .netease: [
            PlayerVariant(PlaybackPlayer.netease.bundleIdentifier, .netease, .mac),
            PlayerVariant(NetEaseIPadNowPlaying.bundleID, .netease, .ipad, limited: true),
        ],
        .kugou: [
            PlayerVariant(PlaybackPlayer.kugou.bundleIdentifier, .kugou, .mac),
            PlayerVariant(KugouIPadNowPlaying.bundleID, .kugou, .ipad, limited: true),
            PlayerVariant(KugouLiteNowPlaying.bundleID, .kugou, .concept, limited: true),
        ],
        .pinePlayer: [
            PlayerVariant(PlaybackPlayer.pinePlayer.bundleIdentifier, .pinePlayer, .named, name: "Pine Player"),
            PlayerVariant("com.digipine.pineplayer.pro", .pinePlayer, .named, name: "Pro"),
            PlayerVariant("com.digipine.pineplayer.origin", .pinePlayer, .named, name: "Origin"),
        ],
        .foobar2000: [
            PlayerVariant(PlaybackPlayer.foobar2000.bundleIdentifier, .foobar2000, .mac),
            PlayerVariant(FoobarMobileNowPlaying.bundleID, .foobar2000, .ipad, limited: true),
        ],
        .audirvana: [
            PlayerVariant(PlaybackPlayer.audirvana.bundleIdentifier, .audirvana, .named, name: "Studio"),
            PlayerVariant("com.audirvana.Audirvana-Origin", .audirvana, .named, name: "Origin"),
            PlayerVariant("com.audirvana.Audirvana", .audirvana, .named, name: "3.5"),
        ],
        .spotube: [
            PlayerVariant(PlaybackPlayer.spotube.bundleIdentifier, .spotube, .named, name: "6.x"),
            PlayerVariant(SpotubePlayerInfo.legacyBundleID, .spotube, .named, name: "5.x"),
            PlayerVariant(SpotubePlayerInfo.nightlyBundleID, .spotube, .named, name: "Nightly"),
        ],
    ]

    /// 这款播放器的版本;只有一个版本(或分不开)的为空。
    public static func variants(of player: PlaybackPlayer) -> [PlayerVariant] { catalog[player] ?? [] }

    /// 这个 bundle id 是目录里哪一个版本;不在目录里为 nil。
    public static func variant(bundleID: String) -> PlayerVariant? {
        catalog.values.lazy.flatMap { $0 }.first { $0.bundleID == bundleID }
    }

    /// 读盘得到的排除表收成生效的那份:只认目录里的 bundle id;一款播放器的版本全在表里时整款不算(那是手改出来的
    /// 矛盾状态,界面不会写出来:关掉最后一个版本 = 取消勾选整款)。纯函数,selftest 覆盖。
    public static func sanitized(_ raw: some Sequence<String>) -> Set<String> {
        let listed = Set(raw.map { $0.trimmingCharacters(in: .whitespaces) })
        var out = Set<String>()
        for variants in catalog.values {
            let ids = Set(variants.map(\.bundleID))
            let off = ids.intersection(listed)
            if off.count < ids.count { out.formUnion(off) }
        }
        return out
    }

    private static let state = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// 此刻生效的排除表。`PlaybackPlayerPreference.selected` 每次读 features.json 时一起更新(轮询每拍都读),App 侧改了设置
    /// 也当场写一次(`note`),不用等下一拍。
    public static var excluded: Set<String> { state.withLock { $0 } }

    public static func note(_ raw: some Sequence<String>) {
        let value = sanitized(raw)
        state.withLock { $0 = value }
    }

    public static func isExcluded(_ bundleID: String) -> Bool { state.withLock { $0.contains(bundleID) } }

    private static let droppedState = OSAllocatedUnfairLock<(bundleID: String, at: Date, count: Int)?>(initialState: nil)

    /// 关掉的版本报的会话被挡下一次。只为 `debug/state` 的读数,不改变行为。
    public static func noteDropped(_ bundleID: String, at: Date = Date()) {
        droppedState.withLock { $0 = (bundleID, at, ($0?.count ?? 0) + 1) }
    }

    /// 最近一次被挡下的是哪个版本、什么时候、本进程累计几次;一次都没有为 nil。
    public static var lastDropped: (bundleID: String, at: Date, count: Int)? { droppedState.withLock { $0 } }

    /// 版本浮层里拨一个版本的开关之后的勾选集合与排除表;拨不了为 nil(界面上那颗开关画灰)。
    ///
    /// 打开:从排除表里拿掉。关掉:还有别的版本开着就记进排除表;它是最后一个开着的版本时,手动模式下勾着这款播放器就等于取消
    /// 勾选整款(这款的排除表清空,下次勾上是全部版本),开着自动识别、这款没勾、或它是唯一勾着的播放器(勾选集合不能空)时拨不了。
    /// 纯函数,selftest 覆盖。
    public static func toggling(_ bundleID: String, on: Bool, players: Set<PlaybackPlayer>,
                                off: Set<String>) -> (players: Set<PlaybackPlayer>, off: Set<String>)? {
        guard let variant = variant(bundleID: bundleID) else { return nil }
        var nextOff = off
        if on {
            guard nextOff.remove(bundleID) != nil else { return nil }
            return (players, nextOff)
        }
        guard !off.contains(bundleID) else { return nil }
        let ids = variants(of: variant.player).map(\.bundleID)
        if ids.contains(where: { $0 != bundleID && !off.contains($0) }) {
            nextOff.insert(bundleID)
            return (players, nextOff)
        }
        guard !players.contains(.auto), players.contains(variant.player) else { return nil }
        let nextPlayers = players.toggling(variant.player)
        guard nextPlayers != players else { return nil }
        nextOff.subtract(ids)
        return (nextPlayers, nextOff)
    }

    /// 这款播放器开着几个版本(版本角标上的数字)。
    public static func enabledCount(of player: PlaybackPlayer, off: Set<String>) -> Int {
        variants(of: player).filter { !off.contains($0.bundleID) }.count
    }
}
