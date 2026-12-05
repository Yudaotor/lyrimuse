import AppKit
import Foundation
import SQLite3
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Serato DJ 的历史库读数。它不往系统 Now Playing 报,没有脚本字典,界面是 Qt 自绘、辅助功能树里没有控件,
/// 唯一能读的是它自己写的历史库 `master.sqlite`(WAL 模式,只读打开)。系统那边没人在放时
/// `MediaControlClient.preferringSerato` 读一次,合成一份快照。
///
/// 历史库的写法:
/// - 当前场次是 `history_session` 里 `end_time = -1` 的那条(取 `start_time` 最新的)。
/// - 每把歌加载到一台(`history_entry.deck`)写一条,`start_time` 是加载时刻;这台再加载别的歌时给它写 `end_time`(默认 -1)。
///   没接硬件的 DJ Lite 加载即置 `played = 1`,接了调音台的按推子置。
/// - 按播放不写这一条,写的是它的曲目(`asset_id` → `asset`):每次加载后第一次按播放 `dj_play_count` 加 1、
///   `time_modified` 记到那一秒,放着时每约 5 秒再改写一次;这一条的 `dj_play_count` 是加载时抄下的计数。暂停、再播放都不写库。
/// - 没写标签的文件 `name`、`artist` 是空串,Serato 界面上显示文件名。
/// - `portable_id` 是去掉开头斜杠的文件路径;外接盘上的曲库按 `location_connections` 里那个库的位置拼(`_Serato_` 的上一级)。
///
/// 取舍:
/// - 每台只看最新一条(`latestPerDeckQuery`);按过播放(`started`)、`end_time` 没写的算在台上,几台都在台上时认最后上台的那台。
///   Serato 自带的采样、搓碟素材(`isBundledSample`)不算。
/// - 库里没有位置、没有暂停,位置 = 起播点(载上台时播放头停的节拍网格起点,读文件标签)+ 开播至今按 1 倍速计的时长
///   (`onAirSince`,有运行日志里按播放那一行就用它的时刻,见 `SeratoTrackStart`),所以按精确读数交出去、不再过锚点类修正;
///   跟真实位置的差(暂停过、载入后挪过播放头、变速)只能靠这一首的歌词偏移纠。上台超过时长的 1.1 倍(留给降速)就当放完了。
///
/// 遥控协议连着时不读库,台面、暂停和位置都用它推来的(`SeratoRemote`,02 章决策 302),历史库是它的退路。
///
/// 见 02 章决策 298、301。
public enum SeratoPlayerInfo {
    public static var bundleID: String { PlaybackPlayer.seratoDJ.bundleIdentifier }

    public static func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// 在跑的几个 Serato 的 pid(Lite、Pro 是同一个 bundle id,能同时开)。
    public static func runningPIDs() -> [Int32] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
    }

    /// 本机哪个 Serato 进程开着以 `port` 为本端端口的 TCP 连接:交回它的可执行文件名。对不上为 nil。
    /// 遥控协议是 Serato 连过来,Lyrimuse 这边看到的对端端口就是它那边的本端端口。会查进程的文件描述符,别在主线程调。
    public static func executable(owningTCPPort port: UInt16) -> String? {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        where localTCPPorts(pid: app.processIdentifier).contains(port) {
            return app.executableURL?.lastPathComponent
        }
        return nil
    }

    /// 某个进程开着的 TCP 连接的本端端口。查不到为空。
    static func localTCPPorts(pid: pid_t) -> Set<UInt16> {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, size) }
        guard got > 0 else { return [] }
        var ports: Set<UInt16> = []
        for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            ports.insert(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)))
        }
        return ports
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
        /// 加载时抄下的播放计数(`history_entry.dj_play_count`);空为 nil。
        public var loadPlayCount: Int64?
        /// 曲目此刻的播放计数(`asset.dj_play_count`);查不到这首的曲目为 nil。
        public var assetPlayCount: Int64?
        /// 曲目最近一次改写的 Unix 秒(`asset.time_modified`);查不到为 nil。
        public var assetModified: Int64?

        public init(id: Int64, deck: String, title: String, artist: String, album: String, length: Double?, startTime: Int64,
                    endTime: Int64?, played: Bool, portableID: String, libraryDatabase: String? = nil,
                    loadPlayCount: Int64? = nil, assetPlayCount: Int64? = nil, assetModified: Int64? = nil) {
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
            self.loadPlayCount = loadPlayCount
            self.assetPlayCount = assetPlayCount
            self.assetModified = assetModified
        }

        /// 加载之后按过播放:`played` 置了,且曲目的播放计数比加载时抄下的大。查不到曲目时只看 `played`。
        public var started: Bool {
            guard played else { return false }
            guard let assetPlayCount else { return true }
            return assetPlayCount > (loadPlayCount ?? 0)
        }

        /// 在台上:按过播放、还没写结束时刻、有歌名、不是 Serato 自带的采样素材(`isBundledSample`)。
        public var onAir: Bool {
            started && endTime == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !SeratoPlayerInfo.isBundledSample(portableID: portableID)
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
                   h.portable_id, h.location_id, %PLAYCOUNT%,
                   ROW_NUMBER() OVER (PARTITION BY h.deck ORDER BY h.start_time DESC, h.id DESC) AS rn
            FROM history_entry h
            WHERE h.session_id = (SELECT id FROM current_session)
        )
        SELECT r.id, r.deck, r.name, r.artist, r.album, r.length_sec, r.length_ms, r.start_time, r.end_time, r.played,
               r.portable_id, %LOCATION%, r.load_count, %ASSET%
        FROM ranked r %JOIN%
        WHERE r.rn = 1
        """

    private static func query(joiningLocations: Bool, joiningAssets: Bool) -> String {
        var joins: [String] = []
        if joiningLocations { joins.append("LEFT JOIN location_connections lc ON lc.location_id = r.location_id") }
        if joiningAssets { joins.append("LEFT JOIN asset a ON a.id = r.asset_ref") }
        return latestPerDeckQuery
            .replacingOccurrences(of: "%PLAYCOUNT%", with: joiningAssets
                ? "h.dj_play_count AS load_count, h.asset_id AS asset_ref" : "NULL AS load_count, NULL AS asset_ref")
            .replacingOccurrences(of: "%LOCATION%", with: joiningLocations ? "lc.database_uri" : "NULL")
            .replacingOccurrences(of: "%ASSET%", with: joiningAssets ? "a.dj_play_count, a.time_modified" : "NULL, NULL")
            .replacingOccurrences(of: "%JOIN%", with: joins.joined(separator: " "))
    }

    /// 只读打开历史库,读出每台最新的一条。库不在、打不开、查询出错为 nil;这一场还没有记录为空数组。
    /// 曲库位置的视图、曲目表查不了时(表结构不同)依次去掉再查。会读盘,不要在主线程调用。
    public static func readDecks(databasePath: String) -> [DeckEntry]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        for (assets, locations) in [(true, true), (true, false), (false, true), (false, false)] {
            if let decks = readDecks(db, sql: query(joiningLocations: locations, joiningAssets: assets)) { return decks }
        }
        return nil
    }

    /// 没写标签的文件 `name` 是空串:换成去掉扩展名的文件名(Serato 界面上显示的也是它),`identity` 再按「 - 」拆出歌手。
    public static func displayTitle(name: String, portableID: String) -> String {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !SeratoStreaming.isStreaming(portableID) else { return name }
        return PlayerTitleSplit.strippingAudioExtension((portableID as NSString).lastPathComponent)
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
            let portable = text(10)
            entries.append(DeckEntry(
                id: sqlite3_column_int64(stmt, 0), deck: text(1), title: displayTitle(name: text(2), portableID: portable),
                artist: text(3), album: text(4),
                length: lengthMs ?? lengthSec, startTime: integer(7) ?? 0, endTime: end, played: (integer(9) ?? 0) != 0,
                portableID: portable, libraryDatabase: library.isEmpty ? nil : library,
                loadPlayCount: integer(12), assetPlayCount: integer(13), assetModified: integer(14)))
        }
        return entries
    }

    /// Serato 装机时放进 `_Serato_/Imported/` 的采样、搓碟素材和搓碟伴奏(`bundledSampleFolders`):加载到台上照样写历史、
    /// 按播放照样记,但不是歌。同一处的 `Serato Demo Tracks` 是完整的示范曲,不在此列。纯函数,selftest 覆盖。见 02 章决策 298。
    public static func isBundledSample(portableID: String) -> Bool {
        let parts = portableID.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 4 else { return false }
        for index in 0..<(parts.count - 3) where parts[index] == "_Serato_" && parts[index + 1] == "Imported" {
            if bundledSampleFolders.contains(String(parts[index + 2])) { return true }
        }
        return false
    }

    /// `_Serato_/Imported/` 下放采样素材的目录名。
    public static let bundledSampleFolders: Set<String> = ["Samples", "ScratchBankSamples", "Scratch Beats"]

    /// `portable_id` → 文件路径:本机曲库是去掉开头斜杠的绝对路径;外接盘的曲库库文件在 `<盘>/_Serato_/…` 下,路径接在
    /// `_Serato_` 的上一级后面。空串、流媒体曲目(`SeratoStreaming.isStreaming`)为 nil。纯函数,selftest 覆盖。
    public static func filePath(portableID: String, libraryDatabase: String?) -> String? {
        guard !SeratoStreaming.isStreaming(portableID) else { return nil }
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

    /// 看到一条从「没开播」变成「开播了」的间隔在这之内才算看到了翻转;隔得更久(这期间没在读它)按没看到算。
    /// 要盖住空闲档的轮询间隔(10 秒加 10% 余量),否则系统那边没人在放时第一首永远看不到翻转。
    public static let flipObservationWindow: TimeInterval = 12

    /// 放着时 Serato 改写曲目 `time_modified` 的间隔。
    public static let assetRewriteInterval: TimeInterval = 5

    /// 这一条从哪一刻起在台上,不早于加载时刻 `start_time`。曲目的 `time_modified` 是按播放那一秒(只到整秒,取这一秒的中间),
    /// 放着时每 `assetRewriteInterval` 秒又被改写:
    /// - 看到了翻转、它落在两次读之间(前一次读往前留 1 秒给取整),而且往前一个改写间隔已落在前一次读之前,用它;往前一个间隔
    ///   也还在两次读之间时分不出它是按播放那一次还是周期改写,取前一次读到它之间的中点;落在外面取两次读的中点。
    /// - 没看到翻转(开着 Lyrimuse 之前就在放),用它;它早于 `start_time`(查不到曲目、计数没动过)退回 `start_time`。
    /// 纯函数,selftest 覆盖。见 02 章决策 301。
    public static func onAirSince(startTime: Int64, lastSeenUnplayed: Date?, firstSeenPlayed: Date?,
                                  assetModified: Int64? = nil) -> Date {
        let start = Date(timeIntervalSince1970: TimeInterval(startTime))
        let modified = assetModified.map { Date(timeIntervalSince1970: TimeInterval($0) + 0.5) }
        guard let unplayed = lastSeenUnplayed, let played = firstSeenPlayed, played >= unplayed,
              played.timeIntervalSince(unplayed) <= flipObservationWindow else {
            guard let modified, let assetModified, assetModified >= startTime else { return start }
            return modified
        }
        let lower = unplayed.addingTimeInterval(-1)
        if let modified, modified >= lower, modified <= played.addingTimeInterval(0.5) {
            let upper = min(modified, played)
            guard modified.addingTimeInterval(-assetRewriteInterval) >= lower else { return max(start, upper) }
            return max(start, unplayed.addingTimeInterval(upper.timeIntervalSince(unplayed) / 2))
        }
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

    /// 在放的那一条 → 快照:位置是起播点 `loadPoint` 加上台至今、夹在时长以内,在放、1 倍速,按精确读数交出去。`fileDuration` 给出
    /// 文件的精确时长时换掉库里的(库里只到整秒或毫秒取整)。纯函数(除了 `fileDuration`),selftest 覆盖。
    public static func snapshot(for entry: DeckEntry, since: Date, now: Date, loadPoint: Double = 0,
                                fileDuration: (String) -> Double? = VoxPlayerInfo.cachedFileDuration) -> MediaControlSnapshot? {
        let path = entry.filePath
        let id = AudirvanaPlayerInfo.identity(title: entry.title, artist: entry.artist, album: entry.album, filePath: path)
        guard !id.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let duration = VoxPlayerInfo.preciseDuration(reported: entry.length, file: path.flatMap(fileDuration)) ?? entry.length
        var elapsed = max(0, loadPoint + now.timeIntervalSince(since))
        if let duration, duration > 0 { elapsed = min(elapsed, duration) }
        var snapshot = MediaControlSnapshot(
            title: id.title, artist: id.artist.isEmpty ? nil : id.artist, album: id.album.isEmpty ? nil : id.album,
            duration: duration, elapsedTime: elapsed, playing: true, playbackRate: 1, isMusicApp: true,
            bundleIdentifier: bundleID, anchorElapsedTime: nil, isRadio: nil, capturedAt: now)
        snapshot.positionIsPrecise = true
        return snapshot
    }

    // MARK: 读一次

    private struct Sighting {
        var unplayed: Date?
        var played: Date?
        /// 第一次读到开播时曲目的改写时刻。
        var modified: Int64?
        var since: Date?
        /// 定下的起播点(秒,没有网格为 0)。
        var loadPoint: Double?
    }

    private struct Sightings {
        var entries: [Int64: Sighting] = [:]
        /// 每个库上一次读成功的时刻。
        var lastRead: [String: Date] = [:]
    }

    /// 每条记录最近一次读到它没开播、第一次读到它开播了的时刻,和定下的上台时刻、起播点(按 `id`)。只留最近几十条。
    /// 上台时刻定下就不再按库重算(曲目的 `time_modified` 开播之后还会被改写),只在 `SeratoTrackStart.pressLogWindow` 以内
    /// 换成日志里按播放那一行的时刻减去 `SeratoTrackStart.pressLogLag`(流媒体曲目按 `streamPressTime`、减 `streamPressLogLag`)。
    private static let sightings = OSAllocatedUnfairLock<Sightings>(initialState: Sightings())

    /// 记下这一次读到的每台状态,交回各台的上台时刻。`writes` 是运行日志里写元数据的行(`SeratoTrackStart.metadataWrites`)。
    /// 第一次见到的一条,把这个库上一次读的时刻当成最近一次读到它没开播:每台只取最新的一条,上一次读时它要是已经载入,
    /// 那次就会读到它,所以它是在两次读之间载入、按播放的。
    static func noteSightings(_ decks: [DeckEntry], now: Date, writes: [(path: String, at: Date)] = [],
                              database: String = "") -> [(entry: DeckEntry, since: Date)] {
        sightings.withLock { state in
            let previousRead = state.lastRead[database].flatMap { $0 <= now ? $0 : nil }
            state.lastRead[database] = now
            if state.entries.count > 64 {
                let keep = Set(decks.map(\.id))
                state.entries = state.entries.filter { keep.contains($0.key) }
            }
            return decks.map { entry in
                var mark = state.entries[entry.id] ?? Sighting(unplayed: previousRead)
                if entry.started {
                    if mark.played == nil {
                        mark.played = now
                        mark.modified = entry.assetModified
                    }
                } else {
                    mark = Sighting(unplayed: now)
                }
                var since = mark.since ?? onAirSince(startTime: entry.startTime, lastSeenUnplayed: mark.unplayed,
                                                     firstSeenPlayed: mark.played, assetModified: entry.assetModified)
                if entry.started, let played = mark.played, now.timeIntervalSince(played) <= SeratoTrackStart.pressLogWindow {
                    let loaded = Date(timeIntervalSince1970: TimeInterval(entry.startTime))
                    let unplayed = mark.unplayed.flatMap { played.timeIntervalSince($0) <= flipObservationWindow ? $0 : nil }
                    if let path = entry.filePath {
                        if let logged = SeratoTrackStart.pressTime(writes: writes, path: path, loadTime: entry.startTime,
                                                                   lastSeenUnplayed: unplayed, firstSeenPlayed: played,
                                                                   modifiedAtPlay: mark.modified) {
                            since = max(loaded, logged.addingTimeInterval(-SeratoTrackStart.pressLogLag))
                        }
                    } else if SeratoStreaming.isStreaming(entry.portableID),
                              let logged = SeratoTrackStart.streamPressTime(writes: writes, stream: entry.portableID,
                                                                            loadTime: entry.startTime, lastSeenUnplayed: unplayed,
                                                                            firstSeenPlayed: played, modifiedAtPlay: mark.modified) {
                        since = max(loaded, logged.addingTimeInterval(-SeratoTrackStart.streamPressLogLag))
                    }
                }
                if entry.started { mark.since = since }
                state.entries[entry.id] = mark
                return (entry, since)
            }
        }
    }

    /// 这一条的起播点:第一次算出来(读文件时文件没在被改写)就记下,之后不再读文件。本地文件读文件标签里的网格,
    /// Apple Music 流媒体曲目读 `metadataDirectory` 下它的分析结果(`SeratoTrackStart.streamGridStart`)。偏好不是载到网格起点、
    /// 没有网格、网格起点用不了(`usableLoadPoint`)为 0。会读盘,别在主线程调。
    static func loadPoint(for entry: DeckEntry, duration: Double?,
                          metadataDirectory: String = SeratoTrackStart.appleMusicMetadataDirectory) -> Double {
        if let known = sightings.withLock({ $0.entries[entry.id]?.loadPoint }) { return known }
        let grid: (start: Double?, stable: Bool)
        if let path = entry.filePath {
            guard SeratoTrackStart.loadsToGridStartNow() else { return 0 }
            grid = SeratoTrackStart.gridStart(path: path)
        } else if let id = SeratoStreaming.appleMusicCatalogID(entry.portableID), SeratoTrackStart.loadsToGridStartNow() {
            grid = SeratoTrackStart.streamGridStart(appleMusicID: id, directory: metadataDirectory)
        } else {
            return 0
        }
        let value = SeratoTrackStart.usableLoadPoint(grid.start, duration: duration) ?? 0
        if grid.stable { sightings.withLock { $0.entries[entry.id]?.loadPoint = value } }
        return value
    }

    /// 合成此刻在放那首的快照:遥控协议连着(`SeratoRemote`)就用它推来的台面,否则读一次历史库。没在跑、两条腿都关了、
    /// 库打不开、没有在台上的为 nil。退路这一拍报在放的那首交给 `noteFallback`(遥控连回来时替它作保),别的情况交 nil。
    /// 会读盘,不要在主线程调用。
    /// `now` 在查完库之后才求值:取早了,按播放落在取时刻与查询之间时,第一次读到开播的时刻早于日志里按播放那一行,
    /// 那一行就被 `SeratoTrackStart.pressTime` 排除。见 02 章决策 301。
    public static func read(now: @autoclosure () -> Date = Date(), databasePath: String = SeratoPlayerInfo.databasePath,
                            logPaths: () -> [String] = { SeratoTrackStart.liveLogPaths(pids: SeratoPlayerInfo.runningPIDs()) },
                            metadataDirectory: String = SeratoTrackStart.appleMusicMetadataDirectory,
                            remote: () -> SeratoRemote.Reading = { SeratoRemote.shared.reading() },
                            noteFallback: (SeratoRemote.Fallback?) -> Void = { SeratoRemote.shared.noteFallback($0) })
        -> MediaControlSnapshot? {
        var fallback: SeratoRemote.Fallback?
        var emptyOnRemote = false
        defer {
            noteFallback(fallback)
            remoteEmpty.withLock { $0 = emptyOnRemote }
        }
        if case .live(let snapshot, let path, let stream) = remote() {
            emptyOnRemote = snapshot == nil
            pressAwaitedAt.withLock { $0 = nil }
            current.withLock { $0 = snapshot.map { ($0.title ?? "", $0.artist ?? "", path, stream) } }
            remoteAnchors.withLock { noteRemoteAnchor(snapshot, track: stream ?? path, into: &$0) }
            return snapshot
        }
        guard !SourceKnockout.isOut(.seratoHistory), let decks = readDecks(databasePath: databasePath) else {
            pressAwaitedAt.withLock { $0 = nil }
            return nil
        }
        let readAt = now()
        pressAwaitedAt.withLock { $0 = awaitingPress(decks, now: readAt) ? readAt : nil }
        let writes = decks.contains(where: \.started) ? SeratoTrackStart.metadataWrites(logPaths: logPaths()) : []
        let anchors = remoteAnchors.withLock { $0 }
        // 选哪一台按库里记的开播时刻比,遥控锚点只换选中那首的起点:锚点是更早的位置 0,拿去比会把正在放的那台让给另一台。见 02 章决策 322。
        let seen = noteSightings(decks, now: readAt, writes: writes, database: databasePath)
        guard let picked = pick(seen, now: readAt) else {
            current.withLock { $0 = nil }
            return nil
        }
        let anchored = remoteAnchor(for: picked.entry, in: anchors)
        let duration = VoxPlayerInfo.preciseDuration(reported: picked.entry.length,
                                                     file: picked.entry.filePath.flatMap(VoxPlayerInfo.cachedFileDuration))
            ?? picked.entry.length
        let loadPoint = anchored != nil ? 0
            : loadPoint(for: picked.entry, duration: duration, metadataDirectory: metadataDirectory)
        guard let snapshot = snapshot(for: picked.entry, since: anchored ?? picked.since, now: readAt, loadPoint: loadPoint) else {
            current.withLock { $0 = nil }
            return nil
        }
        let stream = SeratoStreaming.isStreaming(picked.entry.portableID) ? picked.entry.portableID : nil
        current.withLock { $0 = (snapshot.title ?? "", snapshot.artist ?? "", picked.entry.filePath, stream) }
        if snapshot.playing == true {
            fallback = SeratoRemote.Fallback(paths: Set([picked.entry.filePath, picked.entry.portableID].compactMap { $0 }),
                                             seenAt: readAt)
        }
        return snapshot
    }

    // MARK: 遥控留下的开播锚点

    /// 遥控连着、台上那首按 1 倍速放着时,按推来的位置倒推出的位置 0 那一刻(`zero`,起播点已含在推来的位置里)
    /// 和最后一次读到它的时刻(`seenAt`)。
    public struct RemoteAnchor: Equatable, Sendable {
        public var zero: Date
        public var seenAt: Date

        public init(zero: Date, seenAt: Date) {
            self.zero = zero
            self.seenAt = seenAt
        }
    }

    /// 倍率离 1 超过这么多不记锚点:退路按 1 倍速外推,变着速的锚点外推出去照样不准。
    public static let remoteAnchorRateTolerance = 0.001

    /// 锚点表最多留这么多首。
    public static let remoteAnchorLimit = 8

    /// 遥控那份读数记进锚点表,`track` 是流媒体地址或本地文件的绝对路径(`remoteAnchorKey` 跟它对得上):在放、
    /// 倍率离 1 不超过 `remoteAnchorRateTolerance` 时记下(同一首覆盖);停着、变速、放到曲尾时去掉这首的。没有台在屏上
    /// 不动表。超过 `remoteAnchorLimit` 首去掉最早读到的。纯函数,selftest 覆盖。见 02 章决策 311、314。
    public static func noteRemoteAnchor(_ snapshot: MediaControlSnapshot?, track: String?,
                                        into anchors: inout [String: RemoteAnchor]) {
        guard let snapshot, let track else { return }
        guard snapshot.playing == true, let rate = snapshot.playbackRate, abs(rate - 1) <= remoteAnchorRateTolerance,
              let elapsed = snapshot.elapsedTime, elapsed.isFinite, let at = snapshot.capturedAt else {
            anchors[track] = nil
            return
        }
        anchors[track] = RemoteAnchor(zero: at.addingTimeInterval(-elapsed), seenAt: at)
        while anchors.count > remoteAnchorLimit, let oldest = anchors.min(by: { $0.value.seenAt < $1.value.seenAt })?.key {
            anchors[oldest] = nil
        }
    }

    /// 退路读到的这一条该不该沿用遥控留下的锚点:开播了、表里有这首(按 `remoteAnchorKey`),且载入时刻不晚于遥控最后
    /// 读到它(晚于就是遥控断开后又载入了一次,锚点是上一次的)。交回位置 0 那一刻,不沿用为 nil。纯函数,selftest 覆盖。
    /// 见 02 章决策 311、314。
    public static func remoteAnchor(for entry: DeckEntry, in anchors: [String: RemoteAnchor]) -> Date? {
        guard entry.started, let key = remoteAnchorKey(entry), let anchor = anchors[key],
              TimeInterval(entry.startTime) <= anchor.seenAt.timeIntervalSince1970 else { return nil }
        return anchor.zero
    }

    /// 库里这一条在锚点表里的键:流媒体曲目是 `portable_id`,本地文件是它的绝对路径(`filePath`,遥控推来的就是这个)。
    /// 两边路径的组合形式不同也查得到:Swift 字符串按规范等价比较和求哈希。
    static func remoteAnchorKey(_ entry: DeckEntry) -> String? {
        SeratoStreaming.isStreaming(entry.portableID) ? entry.portableID : entry.filePath
    }

    private static let remoteAnchors = OSAllocatedUnfairLock<[String: RemoteAnchor]>(initialState: [:])

    // MARK: 等按播放

    /// 载入后多久以内还在等按播放:这段时间里 Lyrimuse 按播放档轮询。
    public static let pressWatchWindow: TimeInterval = 600

    /// 有一台载入了、还没按播放(没开播、没写结束时刻、不是自带采样),载入不到 `pressWatchWindow`。纯函数,selftest 覆盖。
    public static func awaitingPress(_ decks: [DeckEntry], now: Date) -> Bool {
        decks.contains { entry in
            let loadedFor = now.timeIntervalSince1970 - TimeInterval(entry.startTime)
            return !entry.started && entry.endTime == nil && !isBundledSample(portableID: entry.portableID)
                && loadedFor >= -1 && loadedFor <= pressWatchWindow
        }
    }

    private static let pressAwaitedAt = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// 最近 `flipObservationWindow` 秒内读库时有一台在等按播放(`awaitingPress`)。`LocalPlaybackSource` 这时按播放档轮询:
    /// 两次读隔得短,第一次读到开播时曲目的 `time_modified` 还没被周期改写,前一次读也能当日志那一行的下限。
    /// 不再读库(Serato 退出、别家在放)后过了这个窗口自然失效。见 02 章决策 301。
    public static func watchingForPress(now: Date = Date()) -> Bool {
        pressAwaitedAt.withLock { at in
            guard let at else { return false }
            let age = now.timeIntervalSince(at)
            return age >= 0 && age <= flipObservationWindow
        }
    }

    // MARK: 最近一次读数

    /// `stream` 是流媒体曲目的 `portable_id`(`streaming://…`),本地文件为 nil。
    private static let current = OSAllocatedUnfairLock<(title: String, artist: String, path: String?, stream: String?)?>(initialState: nil)

    /// 最近一次读到的那首(歌手、歌名)对上时,它的文件(不读盘)。
    public static func currentFilePath(artist: String, title: String) -> String? {
        current.withLock { entry in
            guard let entry, entry.title == title, entry.artist == artist else { return nil }
            return entry.path
        }
    }

    /// 最近一次读到的那首(歌手、歌名)对上、是 Apple Music 流媒体曲目时,它的 Apple 目录曲目 id。
    public static func currentAppleMusicCatalogID(artist: String, title: String) -> Int64? {
        current.withLock { entry in
            guard let entry, entry.title == title, entry.artist == artist, let stream = entry.stream else { return nil }
            return SeratoStreaming.appleMusicCatalogID(stream)
        }
    }

    /// 最近一次读到的那首。
    static func currentEntry() -> (title: String, artist: String, path: String?, stream: String?)? { current.withLock { $0 } }

    private static let remoteEmpty = OSAllocatedUnfairLock(initialState: false)

    /// 最近一次 `read` 是遥控连着、报屏上没有台(卸了歌、换上了还没放过的歌)。读历史库、遥控交出了台面时为假。
    public static func remoteReportedEmpty() -> Bool { remoteEmpty.withLock { $0 } }
}
