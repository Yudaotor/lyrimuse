import AppKit
import Foundation
import SQLite3
import os

/// Serato DJ 的历史库读数。它不往系统 Now Playing 报,没有脚本字典,界面是 Qt 自绘、辅助功能树里没有控件,
/// 唯一能读的是它自己写的历史库 `master.sqlite`(WAL 模式,只读打开)。系统那边没人在放时
/// `MediaControlClient.preferringSerato` 读一次,合成一份快照。
///
/// 历史库的写法:
/// - 当前场次是 `history_session` 里 `end_time = -1` 的那条(取 `start_time` 最新的)。
/// - 每把歌加载到一台(`history_entry.deck`)写一条;`played` 在那台的推子推上去之后才置 1,`end_time` 默认 -1。
/// - `portable_id` 是去掉开头斜杠的文件路径;外接盘上的曲库按 `location_connections` 里那个库的位置拼(`_Serato_` 的上一级)。
///
/// 取舍:
/// - 每台只看最新一条(`latestPerDeckQuery`);`played = 1`、`end_time` 没写的算在台上,几台都在台上时认最后上台的那台。
/// - 库里没有位置、没有暂停,位置从上台那一刻按 1 倍速自己计时(`onAirSince`),所以按精确读数交出去、不再过锚点类修正;
///   跟真实位置的差(从 cue 点起播、变速)只能靠这一首的歌词偏移纠。上台超过时长的 1.1 倍(留给降速)就当放完了。
///
/// 见 02 章决策 298。
public enum SeratoPlayerInfo {
    public static var bundleID: String { PlaybackPlayer.seratoDJ.bundleIdentifier }

    public static func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// 它的历史库。
    public static var databasePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Serato/Library/master.sqlite").path
    }

    /// 一台此刻的那一条(这一场里这台最新加载的那首)。
    public struct DeckEntry: Equatable, Sendable {
        public var id: Int64
        public var deck: String
        public var title: String
        public var artist: String
        public var album: String
        /// 秒;库里没写为 nil。
        public var length: Double?
        /// Unix 秒。
        public var startTime: Int64
        /// Unix 秒;没写(-1 或空)为 nil。
        public var endTime: Int64?
        public var played: Bool
        public var portableID: String
        /// 这首所在曲库的库文件(`location_connections.database_uri`);查不到为 nil。
        public var libraryDatabase: String?

        public init(id: Int64, deck: String, title: String, artist: String, album: String, length: Double?, startTime: Int64,
                    endTime: Int64?, played: Bool, portableID: String, libraryDatabase: String? = nil) {
            self.id = id
            self.deck = deck
            self.title = title
            self.artist = artist
            self.album = album
            self.length = length
            self.startTime = startTime
            self.endTime = endTime
            self.played = played
            self.portableID = portableID
            self.libraryDatabase = libraryDatabase
        }

        /// 在台上:推子推上去过、还没写结束时刻、有歌名。
        public var onAir: Bool {
            played && endTime == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// 这首的文件(不读盘)。
        public var filePath: String? { SeratoPlayerInfo.filePath(portableID: portableID, libraryDatabase: libraryDatabase) }
    }

    /// 当前场次里每台最新的一条。`ROW_NUMBER` 按台分组,`start_time` 相同按 `id` 排。
    public static let latestPerDeckQuery = """
        WITH current_session AS (
            SELECT id FROM history_session WHERE end_time = -1 ORDER BY start_time DESC, id DESC LIMIT 1
        ), ranked AS (
            SELECT h.id, h.deck, h.name, h.artist, h.album, h.length_sec, h.length_ms, h.start_time, h.end_time, h.played,
                   h.portable_id, h.location_id,
                   ROW_NUMBER() OVER (PARTITION BY h.deck ORDER BY h.start_time DESC, h.id DESC) AS rn
            FROM history_entry h
            WHERE h.session_id = (SELECT id FROM current_session)
        )
        SELECT r.id, r.deck, r.name, r.artist, r.album, r.length_sec, r.length_ms, r.start_time, r.end_time, r.played,
               r.portable_id, %LOCATION%
        FROM ranked r %JOIN%
        WHERE r.rn = 1
        """

    private static func query(joiningLocations: Bool) -> String {
        latestPerDeckQuery
            .replacingOccurrences(of: "%LOCATION%", with: joiningLocations ? "lc.database_uri" : "NULL")
            .replacingOccurrences(of: "%JOIN%", with: joiningLocations
                ? "LEFT JOIN location_connections lc ON lc.location_id = r.location_id" : "")
    }

    /// 只读打开历史库,读出每台最新的一条。库不在、打不开、查询出错为 nil;这一场还没有记录为空数组。
    /// 曲库位置的视图查不了时(表结构不同)不带位置再查一次。会读盘,不要在主线程调用。
    public static func readDecks(databasePath: String) -> [DeckEntry]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        return readDecks(db, sql: query(joiningLocations: true)) ?? readDecks(db, sql: query(joiningLocations: false))
    }

    private static func readDecks(_ db: OpaquePointer, sql: String) -> [DeckEntry]? {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let stmt = handle else {
            sqlite3_finalize(handle)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        func text(_ column: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, column) else { return "" }
            return String(cString: c)
        }
        func integer(_ column: Int32) -> Int64? {
            sqlite3_column_type(stmt, column) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, column)
        }
        var entries: [DeckEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return nil }
            let lengthMs = integer(6).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
            let lengthSec = integer(5).flatMap { $0 > 0 ? Double($0) : nil }
            let end = integer(8).flatMap { $0 > 0 ? $0 : nil }
            let library = text(11)
            entries.append(DeckEntry(
                id: sqlite3_column_int64(stmt, 0), deck: text(1), title: text(2), artist: text(3), album: text(4),
                length: lengthMs ?? lengthSec, startTime: integer(7) ?? 0, endTime: end, played: (integer(9) ?? 0) != 0,
                portableID: text(10), libraryDatabase: library.isEmpty ? nil : library))
        }
        return entries
    }

    /// `portable_id` → 文件路径:本机曲库是去掉开头斜杠的绝对路径;外接盘的曲库库文件在 `<盘>/_Serato_/…` 下,路径接在
    /// `_Serato_` 的上一级后面。空串为 nil。纯函数,selftest 覆盖。
    public static func filePath(portableID: String, libraryDatabase: String?) -> String? {
        let relative = portableID.hasPrefix("/") ? String(portableID.dropFirst()) : portableID
        guard !relative.isEmpty else { return nil }
        if let libraryDatabase {
            let parts = URL(fileURLWithPath: libraryDatabase).pathComponents
            if let index = parts.firstIndex(of: "_Serato_"), index > 0 {
                let base = NSString.path(withComponents: Array(parts[..<index]))
                return (base as NSString).appendingPathComponent(relative)
            }
        }
        return "/" + relative
    }

    // MARK: 上台时刻

    /// 看到一条从「没推上去」变成「推上去」的间隔在这之内,上台时刻取两次读之间的中点;隔得更久(这期间没在读它)就退回
    /// 库里的 `start_time`。要盖住空闲档的轮询间隔(10 秒加 10% 余量),否则系统那边没人在放时第一首永远落到 `start_time`。
    public static let flipObservationWindow: TimeInterval = 12

    /// 这一条从哪一刻起在台上。库里的 `start_time` 只到整秒;读到过它没推上去、紧接着又读到推上去了,就按两次读的中点算,
    /// 不早于 `start_time`。纯函数,selftest 覆盖。
    public static func onAirSince(startTime: Int64, lastSeenUnplayed: Date?, firstSeenPlayed: Date?) -> Date {
        let start = Date(timeIntervalSince1970: TimeInterval(startTime))
        guard let unplayed = lastSeenUnplayed, let played = firstSeenPlayed, played >= unplayed,
              played.timeIntervalSince(unplayed) <= flipObservationWindow else { return start }
        return max(start, unplayed.addingTimeInterval(played.timeIntervalSince(unplayed) / 2))
    }

    /// 上台超过多久算放完了:时长的 1.1 倍(留给降速);没有时长按 20 分钟。
    public static func onAirLimit(length: Double?) -> TimeInterval {
        guard let length, length > 0, length.isFinite else { return 20 * 60 }
        return length * 1.1
    }

    /// 几台里此刻在放的那一条:在台上、没超过 `onAirLimit`,上台最晚的那台(同一刻按 `id`)。纯函数,selftest 覆盖。
    public static func pick(_ decks: [(entry: DeckEntry, since: Date)], now: Date) -> (entry: DeckEntry, since: Date)? {
        decks.filter { $0.entry.onAir && now.timeIntervalSince($0.since) <= onAirLimit(length: $0.entry.length) }
            .max { ($0.since, $0.entry.id) < ($1.since, $1.entry.id) }
    }

    /// 在放的那一条 → 快照:位置是上台至今、夹在时长以内,在放、1 倍速,按精确读数交出去。`fileDuration` 给出文件的精确时长时
    /// 换掉库里的(库里只到整秒或毫秒取整)。纯函数(除了 `fileDuration`),selftest 覆盖。
    public static func snapshot(for entry: DeckEntry, since: Date, now: Date,
                                fileDuration: (String) -> Double? = VoxPlayerInfo.cachedFileDuration) -> MediaControlSnapshot? {
        let path = entry.filePath
        let id = AudirvanaPlayerInfo.identity(title: entry.title, artist: entry.artist, album: entry.album, filePath: path)
        guard !id.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let duration = VoxPlayerInfo.preciseDuration(reported: entry.length, file: path.flatMap(fileDuration)) ?? entry.length
        var elapsed = max(0, now.timeIntervalSince(since))
        if let duration, duration > 0 { elapsed = min(elapsed, duration) }
        var snapshot = MediaControlSnapshot(
            title: id.title, artist: id.artist.isEmpty ? nil : id.artist, album: id.album.isEmpty ? nil : id.album,
            duration: duration, elapsedTime: elapsed, playing: true, playbackRate: 1, isMusicApp: true,
            bundleIdentifier: bundleID, anchorElapsedTime: nil, isRadio: nil, capturedAt: now)
        snapshot.positionIsPrecise = true
        return snapshot
    }

    // MARK: 读一次

    /// 每条记录最近一次读到它没推上去、第一次读到它推上去的时刻(按 `id`)。只留最近几十条。
    private static let sightings = OSAllocatedUnfairLock<[Int64: (unplayed: Date?, played: Date?)]>(initialState: [:])

    /// 记下这一次读到的每台状态,交回各台的上台时刻。
    static func noteSightings(_ decks: [DeckEntry], now: Date) -> [(entry: DeckEntry, since: Date)] {
        sightings.withLock { seen in
            if seen.count > 64 {
                let keep = Set(decks.map(\.id))
                seen = seen.filter { keep.contains($0.key) }
            }
            return decks.map { entry in
                var mark = seen[entry.id] ?? (nil, nil)
                if entry.played {
                    if mark.played == nil { mark.played = now }
                } else {
                    mark.unplayed = now
                    mark.played = nil
                }
                seen[entry.id] = mark
                return (entry, onAirSince(startTime: entry.startTime, lastSeenUnplayed: mark.unplayed, firstSeenPlayed: mark.played))
            }
        }
    }

    /// 读一次它的历史库,合成此刻在放那首的快照。没在跑、关掉了这条腿、库打不开、没有在台上的为 nil。会读盘,不要在主线程调用。
    public static func read(now: Date = Date(), databasePath: String = SeratoPlayerInfo.databasePath) -> MediaControlSnapshot? {
        guard !SourceKnockout.isOut(.seratoHistory), let decks = readDecks(databasePath: databasePath) else { return nil }
        guard let picked = pick(noteSightings(decks, now: now), now: now),
              let snapshot = snapshot(for: picked.entry, since: picked.since, now: now) else {
            current.withLock { $0 = nil }
            return nil
        }
        current.withLock { $0 = (snapshot.title ?? "", snapshot.artist ?? "", picked.entry.filePath) }
        return snapshot
    }

    // MARK: 最近一次读数

    private static let current = OSAllocatedUnfairLock<(title: String, artist: String, path: String?)?>(initialState: nil)

    /// 最近一次读到的那首(歌手、歌名)对上时,它的文件(不读盘)。
    public static func currentFilePath(artist: String, title: String) -> String? {
        current.withLock { entry in
            guard let entry, entry.title == title, entry.artist == artist else { return nil }
            return entry.path
        }
    }

    /// 最近一次读到的那首。
    static func currentEntry() -> (title: String, artist: String, path: String?)? { current.withLock { $0 } }
}
