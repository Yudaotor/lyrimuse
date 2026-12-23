import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

/// 波点音乐的「喜欢」= 当前这首在不在登录账号的「我喜欢」。键上读不出状态,读它的本机库(不带沙盒,不要额外授权):
/// - 当前这首的曲目 id 取它日志里最后换到的那首(`BodianTrackChange.lastPlayed`,换歌当刻就写),歌名要跟 Lyrimuse 眼下显示的那首对上,
///   对不上(两边有一边还没换过来)当读不到;日志读不到时在放歌历史库(`songDB.db` 的 `hist_song`)里按歌名、歌手、时长认,
///   历史库在换歌后零点几秒到几秒才写;
/// - 「我喜欢」是 `<账号 id>_self_collect_songlist.db` 的 `songs_data`,它按完 0.3~0.4 秒写好。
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
        /// 秒;它没写为 nil。
        public let duration: Double?

        public init(id: Int64, title: String, artist: String, duration: Double? = nil) {
            self.id = id
            self.title = title
            self.artist = artist
            self.duration = duration
        }
    }

    /// Lyrimuse 眼下显示的波点那首。
    public struct Playing: Equatable, Sendable {
        public let title: String
        public let artist: String
        public let duration: Double?

        public init(title: String, artist: String, duration: Double?) {
            self.title = title
            self.artist = artist
            self.duration = duration
        }
    }

    private static let playing = OSAllocatedUnfairLock<Playing?>(initialState: nil)

    /// Lyrimuse 眼下显示的波点那首的歌名。
    static var playingTitle: String? { playing.withLock { $0?.title } }

    /// 每取到一份波点的快照就记下是哪首:焦点在它身上和被别的 App 占着两条路都记。
    static func notePlaying(_ snapshot: MediaControlSnapshot) {
        guard snapshot.bundleIdentifier == bundleID, let title = snapshot.title else { return }
        let value = Playing(title: title, artist: snapshot.artist ?? "", duration: snapshot.duration)
        playing.withLock { $0 = value }
    }

    static func key(_ text: String) -> String { EnrichCacheKeys.looseKey(BodianPlayerInfo.cleaned(text) ?? text) }

    /// 时长差到这么多秒就是同名的另一个版本(同引擎 `bodianPlayingSong`)。
    static let durationSlack: Double = 2

    /// 历史(最近放的在前)里歌名、歌手、时长都对得上的第一首;没有为 nil。两边有一边没有时长就不比时长。纯函数,selftest 覆盖。
    public static func trackID(_ playing: Playing, history: [HistoryEntry]) -> Int64? {
        let (title, artist) = (key(playing.title), key(playing.artist))
        guard !title.isEmpty else { return nil }
        return history.first { entry in
            guard key(entry.title) == title, key(entry.artist) == artist else { return false }
            guard let wanted = playing.duration, let has = entry.duration, wanted > 0, has > 0 else { return true }
            return abs(wanted - has) <= durationSlack
        }?.id
    }

    /// 眼下这首的曲目 id。`logged` 是日志里最后换到的那首,读不到日志为 nil。纯函数,selftest 覆盖。
    public static func currentTrackID(playing: Playing?, logged: (id: Int64, title: String)?, history: () -> [HistoryEntry]) -> Int64? {
        guard let playing, !key(playing.title).isEmpty else { return nil }
        if let logged { return key(logged.title) == key(playing.title) ? logged.id : nil }
        return trackID(playing, history: history())
    }

    /// 有好几份「我喜欢」库时取最近改过的那份。纯函数,selftest 覆盖。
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

    /// 在放的还是不是点心时屏上那一首(`shown` 是那一首播放器原样报的标签)。没给就不核。纯函数,selftest 覆盖。
    public static func matches(shown: PlaybackStateFile.Tags?, playing: Playing?) -> Bool {
        guard let shown else { return true }
        guard let playing else { return false }
        return key(shown.title) == key(playing.title) && key(shown.artist) == key(playing.artist)
    }

    static func isStillPlaying(_ shown: PlaybackStateFile.Tags?) -> Bool { matches(shown: shown, playing: playing.withLock { $0 }) }

    static func currentTrackID() -> Int64? {
        currentTrackID(playing: playing.withLock { $0 }, logged: BodianTrackChange.lastPlayed(), history: { history(in: databaseDirectory) })
    }

    /// 放歌历史,最近的在前;读不到为空。
    public static func history(in directory: URL) -> [HistoryEntry] {
        let sql = """
            SELECT id, json_extract(json, '$.name') AS title, json_extract(json, '$.artist') AS artist, \
            json_extract(json, '$.duration') AS duration \
            FROM hist_song WHERE id IS NOT NULL AND json_valid(json) ORDER BY ord DESC LIMIT \(historyLimit)
            """
        let rows = AnyListenPlayerInfo.query(sql, databasePath: directory.appendingPathComponent(historyDatabase).path, label: "bodian") ?? []
        return rows.compactMap { row in
            guard let id = (row["id"] as? NSNumber)?.int64Value, let title = row["title"] as? String else { return nil }
            return HistoryEntry(id: id, title: title, artist: row["artist"] as? String ?? "",
                                duration: (row["duration"] as? NSNumber)?.doubleValue)
        }
    }

    public static func isFavorited(id: Int64, in directory: URL) -> Bool? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let files = names.filter { $0.hasSuffix(listSuffix) }.compactMap { name in
            FileIO.modificationDate(directory.appendingPathComponent(name)).map { (name: name, modified: $0) }
        }
        guard let list = currentList(files),
              let row = AnyListenPlayerInfo.query("SELECT count(*) AS n FROM songs_data WHERE id = \(id)",
                                                  databasePath: directory.appendingPathComponent(list).path, label: "bodian")?.first,
              let n = (row["n"] as? NSNumber)?.intValue else { return nil }
        return n > 0
    }
}
