import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

/// 设置里按播放器 bundle id 存的几样(信任名单、三份排除名单、「按播放器」的歌词偏移),把别名(`PlayerBundleAliases`)换成
/// 本体的。系统报上来的别名一进来就换成本体,设置里还留着别名的那几条就再也对不上:信任名单里的它不再被认、排除不再生效、
/// 单独的偏移不再套用。`playerVariantsOff` 存的本来就是别名(版本浮层),不换。见 02 章决策 432。
///
/// 每次启动、每次读 features.json 都过一遍,换过之后再跑结果不变。写回之前先把原样存进数据目录 `backups/<时刻>-player-alias/`,
/// 存不下就这次不换,下次再来。
public enum PlayerAliasMigration {
    /// 迁移前那份快照的目录名后缀;前面是 `yyyyMMdd-HHmmss`。跟搬迁的快照一起按期清掉(`StorageMigration.pruneRewriteBackups`)。
    public static let backupSuffix = StorageMigration.aliasBackupSuffix
    public static let offsetsKey = "np:lyricsOffsetsByPlayerJSON"
    public static let discordExcludedKey = "np:discordExcludedBundles"

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "alias-migration")

    // MARK: 纯函数

    /// 这批 id 里有没有别名。
    public static func containsAlias(_ ids: some Sequence<String>) -> Bool {
        ids.contains { PlayerBundleAliases.aliases[$0.trimmingCharacters(in: .whitespaces)] != nil }
    }

    /// 排除名单:别名换成本体、去空白、去重。排除了其中一个版本就是排除整款:各版本在系统会话里已经分不开,少记能补、多记撤不回。
    public static func exclusions(_ ids: some Sequence<String>) -> Set<String> {
        Set(ids.map { PlayerBundleAliases.canonical($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty })
    }

    /// 信任名单:别名先换成本体,再按内置播放器挪进播放器选择(`TrustedPlayers.promotingBuiltins`)。
    public static func trusted(_ trusted: [String: String], players: Set<PlaybackPlayer>)
        -> (trusted: [String: String], players: Set<PlaybackPlayer>) {
        let renamed = Dictionary(trusted.map {
            (PlayerBundleAliases.canonical($0.key.trimmingCharacters(in: .whitespaces)), $0.value)
        }, uniquingKeysWith: { first, _ in first })
        return TrustedPlayers.promotingBuiltins(trusted: renamed, players: players)
    }

    /// 按播放器的偏移:本体自己配过的以本体为准(配成 0 也算配过);几个别名都配过、本体没有时取 bundle id 排在前面的那个。
    public static func offsets(_ offsets: [String: Int]) -> [String: Int] {
        var out = offsets.filter { PlayerBundleAliases.aliases[$0.key] == nil }
        for (id, value) in offsets.sorted(by: { $0.key < $1.key }) where PlayerBundleAliases.aliases[id] != nil {
            let main = PlayerBundleAliases.canonical(id)
            if out[main] == nil { out[main] = value }
        }
        return out
    }

    // MARK: 落盘

    /// UserDefaults 里的两样:按播放器的偏移、Discord 排除名单。要排在读它们的 `AppSettings`、`LyricsOffsetStore` 之前。
    /// 换过返回 true。
    @discardableResult
    public static func migrateDefaults(_ defaults: UserDefaults, dataDir: URL, now: Date = Date()) -> Bool {
        let offsetsJSON = defaults.string(forKey: offsetsKey)
        let oldOffsets = LyricsOffsetStore.decodedPlayerOffsets(offsetsJSON)
        let oldExcluded = defaults.array(forKey: discordExcludedKey) as? [String] ?? []
        let hasOffsets = containsAlias(oldOffsets.keys), hasExcluded = containsAlias(oldExcluded)
        guard hasOffsets || hasExcluded else { return false }

        var original: [String: Any] = [:]
        if hasOffsets { original[offsetsKey] = offsetsJSON }
        if hasExcluded { original[discordExcludedKey] = oldExcluded }
        guard let data = SafeSerialization.jsonData(original, options: [.prettyPrinted, .sortedKeys]),
              backUp("defaults.json", in: dataDir, now: now, write: { url in
                  FileIO.attempt("write", url) { try data.write(to: url, options: .withoutOverwriting) }
              }) else { return false }

        if hasOffsets, let data = try? JSONEncoder().encode(offsets(oldOffsets)), let json = String(data: data, encoding: .utf8) {
            defaults.set(json, forKey: offsetsKey)
        }
        if hasExcluded { defaults.set(exclusions(oldExcluded).sorted(), forKey: discordExcludedKey) }
        logger.notice("migrated player aliases in defaults: offsets=\(hasOffsets, privacy: .public) discord=\(hasExcluded, privacy: .public)")
        return true
    }

    /// features.json 写回之前把原件存一份(克隆,权限照旧)。
    public static func backUpFeatures(_ url: URL, dataDir: URL, now: Date = Date()) -> Bool {
        backUp(url.lastPathComponent, in: dataDir, now: now) { target in
            FileIO.attempt("copy", url) { try FileManager.default.copyItem(at: url, to: target) }
        }
    }

    private static func backUp(_ name: String, in dataDir: URL, now: Date, write: (URL) -> Bool) -> Bool {
        let dir = dataDir.appendingPathComponent("backups/\(StorageMigration.stamp(now))\(backupSuffix)")
        let target = dir.appendingPathComponent(name)
        // 同一秒里已经存过原件的留着那份。
        if StorageLayout.exists(target) { return true }
        guard FileIO.createDirectory(dir), write(target) else {
            logger.error("player alias migration deferred: cannot back up \(name, privacy: .public)")
            return false
        }
        return true
    }
}
