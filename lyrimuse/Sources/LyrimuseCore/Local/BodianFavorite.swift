import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 波点音乐的「喜欢」= 当前这首在不在登录账号的「我喜欢」。键上读不出状态,读它的本机库(不带沙盒,不要额外授权):
/// - 当前这首的曲目 id 在放歌历史库(`songDB.db` 的 `hist_song`,装上一首就写一条、最新的就是眼下那首)里认:系统此刻报的是波点就按
///   歌名、歌手对,焦点在别的 App 手上时取最新一条;
/// - 「我喜欢」是 `<账号 id>_self_collect_songlist.db` 的 `songs_data`,登录过的账号各一份,它按完 0.3~0.4 秒写好。
/// 没登录、没授权辅助功能(写不了)都当读不到,不显示心。写在 `BodianControls.setFavorited`。见 02 章决策 391。
public enum BodianFavorite {
    static let bundleID = PlaybackPlayer.bodian.bundleIdentifier
    static let signedInKey = "flutter.isLogin"
    public static let historyDatabase = "songDB.db"
    public static let listSuffix = "_self_collect_songlist.db"
    /// 历史库里往回看这么多首。
    static let historyLimit = 50

    static var databaseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(bundleID)/database", isDirectory: true)
    }

    /// 历史库里的一首。
    public struct HistoryEntry: Equatable, Sendable {
        public let id: Int64
        public let title: String
        public let artist: String

        public init(id: Int64, title: String, artist: String) {
            self.id = id
            self.title = title
            self.artist = artist
        }
    }

    /// 历史(最近放的在前)里歌名、歌手都对得上的第一首;没有为 nil。纯函数,selftest 覆盖。
    public static func trackID(title: String, artist: String, history: [HistoryEntry]) -> Int64? {
        let key = { (text: String) in EnrichCacheKeys.looseKey(BodianPlayerInfo.cleaned(text) ?? text) }
        let (wantedTitle, wantedArtist) = (key(title), key(artist))
        guard !wantedTitle.isEmpty else { return nil }
        return history.first { key($0.title) == wantedTitle && key($0.artist) == wantedArtist }?.id
    }

    /// 眼下这首的曲目 id:`focused` 是系统此刻报的波点那首,焦点在别的 App 手上为 nil。纯函数,selftest 覆盖。
    public static func currentTrackID(focused: (title: String, artist: String)?, history: [HistoryEntry]) -> Int64? {
        guard let focused else { return history.first?.id }
        return trackID(title: focused.title, artist: focused.artist, history: history)
    }

    /// 几个账号的「我喜欢」库里最近改过的那份:换账号登录时它会重写那个账号的。纯函数,selftest 覆盖。
    public static func currentList(_ files: [(name: String, modified: Date)]) -> String? {
        files.filter { $0.name.hasSuffix(listSuffix) }.max { $0.modified < $1.modified }?.name
    }

    /// 登录着没有。
    static func signedIn() -> Bool {
        CFPreferencesAppSynchronize(bundleID as CFString)
        return (CFPreferencesCopyAppValue(signedInKey as CFString, bundleID as CFString) as? NSNumber)?.boolValue == true
    }

    /// 当前这首喜欢了没有;读不到为 nil。会起子进程读库,别在主线程调。
    public static func readFavorited() -> Bool? {
        guard AccessibilityAccess.allows(bundleID), signedIn(), let id = currentTrackID() else { return nil }
        return isFavorited(id: id, in: databaseDirectory)
    }

    static func currentTrackID() -> Int64? {
        let now = MediaControlClient.currentNowPlayingIdentifiers().flatMap { $0.bundleID == bundleID ? $0 : nil }
        return currentTrackID(focused: now.map { ($0.title, $0.artist) }, history: history(in: databaseDirectory))
    }

    /// 放歌历史,最近的在前;读不到为空。
    public static func history(in directory: URL) -> [HistoryEntry] {
        let sql = """
            SELECT id, json_extract(json, '$.name') AS title, json_extract(json, '$.artist') AS artist \
            FROM hist_song WHERE id IS NOT NULL AND json_valid(json) ORDER BY ord DESC LIMIT \(historyLimit)
            """
        let rows = AnyListenPlayerInfo.query(sql, databasePath: directory.appendingPathComponent(historyDatabase).path) ?? []
        return rows.compactMap { row in
            guard let id = (row["id"] as? NSNumber)?.int64Value, let title = row["title"] as? String else { return nil }
            return HistoryEntry(id: id, title: title, artist: row["artist"] as? String ?? "")
        }
    }

    public static func isFavorited(id: Int64, in directory: URL) -> Bool? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let files = names.filter { $0.hasSuffix(listSuffix) }.compactMap { name in
            FileIO.modificationDate(directory.appendingPathComponent(name)).map { (name: name, modified: $0) }
        }
        guard let list = currentList(files),
              let row = AnyListenPlayerInfo.query("SELECT count(*) AS n FROM songs_data WHERE id = \(id)",
                                                  databasePath: directory.appendingPathComponent(list).path)?.first,
              let n = (row["n"] as? NSNumber)?.intValue else { return nil }
        return n > 0
    }
}
