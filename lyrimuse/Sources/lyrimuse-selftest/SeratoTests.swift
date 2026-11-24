import Foundation
import LyrimuseCore
import SQLite3

/// Serato DJ:历史库的读法(按真机 `master.sqlite` 的表结构建的测试库)、文件路径、上台时刻、挑哪一台、合成快照、
/// 控制一律不发、接线契约。
@MainActor
func runSeratoTests() {
    typealias S = SeratoPlayerInfo
    let t0: Int64 = 1_795_000_000
    let at = Date(timeIntervalSince1970: TimeInterval(t0))
    func entry(_ id: Int64, deck: String = "1", title: String = "歌", artist: String = "歌手", length: Double? = 240,
               start: Int64 = 1_795_000_000, end: Int64? = nil, played: Bool = true, portable: String = "") -> S.DeckEntry {
        S.DeckEntry(id: id, deck: deck, title: title, artist: artist, album: "", length: length, startTime: start, endTime: end,
                    played: played, portableID: portable)
    }

    // ---- 文件路径 ----
    do {
        expectEqual(S.filePath(portableID: "Users/me/Music/a b.mp3",
                               libraryDatabase: "/Users/me/Library/Application Support/Serato/Library/root.sqlite"),
                    "/Users/me/Music/a b.mp3", "Serato 路径: 本机曲库是去掉开头斜杠的绝对路径")
        expectEqual(S.filePath(portableID: "Music/x.flac", libraryDatabase: "/Volumes/DJ/_Serato_/root.sqlite"),
                    "/Volumes/DJ/Music/x.flac", "Serato 路径: 外接盘接在 _Serato_ 的上一级后面")
        expectEqual(S.filePath(portableID: "/Users/me/a.mp3", libraryDatabase: nil), "/Users/me/a.mp3",
                    "Serato 路径: 带开头斜杠的也认")
        expectEqual(S.filePath(portableID: "Users/me/a.mp3", libraryDatabase: nil), "/Users/me/a.mp3",
                    "Serato 路径: 查不到曲库位置按绝对路径")
        expectEqual([S.filePath(portableID: "", libraryDatabase: nil), S.filePath(portableID: "/", libraryDatabase: nil)],
                    [nil, nil], "Serato 路径: 空的不算文件")
    }

    // ---- 上台时刻 ----
    do {
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: nil, firstSeenPlayed: nil), at,
                    "Serato 上台: 没看到翻转按库里的 start_time")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(1), firstSeenPlayed: at.addingTimeInterval(2)),
                    at.addingTimeInterval(1.5), "Serato 上台: 看到翻转取两次读的中点")
        expectEqual(S.onAirSince(startTime: t0 + 3, lastSeenUnplayed: at.addingTimeInterval(1), firstSeenPlayed: at.addingTimeInterval(4)),
                    at.addingTimeInterval(3), "Serato 上台: 中点早于 start_time 时不早于它")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at, firstSeenPlayed: at.addingTimeInterval(S.flipObservationWindow + 1)),
                    at, "Serato 上台: 两次读隔太久退回 start_time")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(3), firstSeenPlayed: at.addingTimeInterval(1)),
                    at, "Serato 上台: 顺序反了不认")
        expectEqual([S.onAirLimit(length: 200), S.onAirLimit(length: nil), S.onAirLimit(length: 0)], [200 * 1.1, 1200, 1200],
                    "Serato 放完: 时长的 1.1 倍,没有时长 20 分钟")
    }

    // ---- 挑哪一台 ----
    do {
        let a = entry(1, deck: "1"), b = entry(2, deck: "2")
        let now = at.addingTimeInterval(30)
        expectEqual(S.pick([(a, at), (b, at.addingTimeInterval(10))], now: now)?.entry.id, 2, "Serato 挑台: 两台都在台上认最后上台的")
        expectEqual(S.pick([(b, at), (a, at)], now: now)?.entry.id, 2, "Serato 挑台: 同一刻上台按 id")
        expectEqual(S.pick([(a, at), (entry(2, deck: "2", played: false), at.addingTimeInterval(10))], now: now)?.entry.id, 1,
                    "Serato 挑台: 推子没推上去的那台不算")
        expectEqual(S.pick([(a, at), (entry(2, deck: "2", end: t0 + 20), at.addingTimeInterval(10))], now: now)?.entry.id, 1,
                    "Serato 挑台: 写了结束时刻的不算")
        expectEqual(S.pick([(entry(1, title: "  "), at)], now: now)?.entry.id, nil, "Serato 挑台: 没歌名的不算")
        expectEqual(S.pick([(entry(1, length: 100), at)], now: at.addingTimeInterval(111))?.entry.id, nil,
                    "Serato 挑台: 上台超过时长 1.1 倍当放完了")
        expectEqual(S.pick([(entry(1, length: 100), at)], now: at.addingTimeInterval(109))?.entry.id, 1,
                    "Serato 挑台: 还在 1.1 倍以内照认(留给降速)")
        expectEqual(S.pick([], now: now)?.entry.id, nil, "Serato 挑台: 没有记录")
    }

    // ---- 快照 ----
    do {
        let e = entry(7, title: "Song", artist: "Artist", length: 200, portable: "m/x.mp3")
        let snap = S.snapshot(for: e, since: at, now: at.addingTimeInterval(12.5), fileDuration: { _ in 200.4 })
        expectEqual(snap?.title, "Song", "Serato 快照: 歌名")
        expectEqual(snap?.artist, "Artist", "Serato 快照: 歌手")
        expectEqual(snap?.album, nil, "Serato 快照: 空专辑报 nil")
        expectEqual(snap?.elapsedTime, 12.5, "Serato 快照: 位置是上台至今")
        expectEqual(snap?.duration, 200.4, "Serato 快照: 文件的精确时长换掉库里的")
        expectEqual([snap?.playing, snap?.positionIsPrecise, snap?.isMusicApp], [true, true, true],
                    "Serato 快照: 在放、精确读数")
        expectEqual(snap?.playbackRate, 1, "Serato 快照: 1 倍速")
        expectEqual(snap?.bundleIdentifier, "com.serato.seratodj", "Serato 快照: bundle id")
        expectEqual(snap?.capturedAt, at.addingTimeInterval(12.5), "Serato 快照: 读数时刻")
        expectEqual(S.snapshot(for: e, since: at, now: at.addingTimeInterval(500), fileDuration: { _ in nil })?.elapsedTime, 200,
                    "Serato 快照: 位置夹在时长以内")
        expectEqual(S.snapshot(for: e, since: at, now: at.addingTimeInterval(-3), fileDuration: { _ in nil })?.elapsedTime, 0,
                    "Serato 快照: 时钟往回跳不报负数")
        expectEqual(S.snapshot(for: e, since: at, now: at, fileDuration: { _ in 230 })?.duration, 200,
                    "Serato 快照: 文件时长对不上照用库里的")
        let untagged = S.snapshot(for: entry(8, title: "Band - Tune", artist: "", portable: "m/Band - Tune.mp3"), since: at, now: at,
                                  fileDuration: { _ in nil })
        expectEqual([untagged?.title, untagged?.artist], ["Tune", "Band"], "Serato 快照: 没写标签的文件按「 - 」拆")
        expectEqual(S.snapshot(for: entry(9, title: ""), since: at, now: at, fileDuration: { _ in nil }) == nil, true,
                    "Serato 快照: 没歌名不出快照")
    }

    // ---- 读真表结构的库 ----
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("serato-selftest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func makeDatabase(_ name: String, ddl: String, rows: [String]) -> String {
        let path = dir.appendingPathComponent(name).path
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { return path }
        defer { sqlite3_close(db) }
        for sql in [ddl] + rows where sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            expectEqual(String(cString: sqlite3_errmsg(db)), "", "Serato 测试库: 建库语句出错")
        }
        return path
    }
    func historyRow(session: Int, deck: String, name: String, start: Int64, played: Int, end: Int64 = -1,
                    location: Int = 2, portable: String = "Users/me/Music/a.mp3", lengthMs: String = "240000") -> String {
        "INSERT INTO history_entry (session_id, deck, name, artist, album, length_sec, length_ms, start_time, end_time, played, "
            + "location_id, portable_id) VALUES (\(session), '\(deck)', '\(name)', 'Lyrimuse测试 Serato', 'Probe', 240, \(lengthMs), "
            + "\(start), \(end), \(played), \(location), '\(portable)')"
    }
    let sessionRows = [
        "INSERT INTO location (id, path) VALUES (1, NULL), (2, NULL), (3, NULL)",
        "INSERT INTO connection (location_id, database_uri) VALUES (1, '/Users/me/Library/Application Support/Serato/Library/remote_libraries.sqlite'), "
            + "(2, '/Users/me/Library/Application Support/Serato/Library/root.sqlite'), (3, '/Volumes/DJ/_Serato_/root.sqlite')",
        "INSERT INTO history_session (id, start_time, end_time, name) VALUES (1, \(t0 - 7200), \(t0 - 3600), 'old'), (2, \(t0 - 600), -1, 'now')",
        historyRow(session: 1, deck: "1", name: "上一场", start: t0 - 5000, played: 1),
        historyRow(session: 2, deck: "1", name: "A 旧", start: t0 - 500, played: 1, end: t0 - 300),
        historyRow(session: 2, deck: "1", name: "A", start: t0 - 100, played: 1),
        historyRow(session: 2, deck: "2", name: "B", start: t0 - 50, played: 0, location: 3, portable: "Music/b.mp3", lengthMs: "NULL"),
    ]
    do {
        let path = makeDatabase("master.sqlite", ddl: seratoFixtureDDL, rows: sessionRows)
        let decks = S.readDecks(databasePath: path)?.sorted { $0.deck < $1.deck }
        expectEqual(decks?.map(\.title), ["A", "B"], "Serato 读库: 当前场次里每台最新的一条")
        expectEqual(decks?.map(\.played), [true, false], "Serato 读库: played")
        expectEqual(decks?.map(\.endTime), [nil, nil], "Serato 读库: end_time -1 当没写")
        expectEqual(decks?.map(\.length), [240, 240], "Serato 读库: 时长先用毫秒,没有用秒")
        expectEqual(decks?.map(\.filePath), ["/Users/me/Music/a.mp3", "/Volumes/DJ/Music/b.mp3"],
                    "Serato 读库: 按曲库位置拼出文件路径")
        expectEqual(decks?.first?.startTime, t0 - 100, "Serato 读库: start_time")

        let read = S.read(now: at, databasePath: path)
        expectEqual(read?.title, "A", "Serato 读一次: 认在台上的那台")
        expectEqual(read?.elapsedTime, 100, "Serato 读一次: 没看到翻转从 start_time 算起")
        expectEqual(S.currentFilePath(artist: "Lyrimuse测试 Serato", title: "A"), "/Users/me/Music/a.mp3",
                    "Serato 读一次: 记下当前文件")
        expectEqual(S.currentFilePath(artist: "Lyrimuse测试 Serato", title: "B"), nil, "Serato 读一次: 别的歌不给文件")

        // 第二台推上去:下一拍读到它翻成 played,上台时刻取两次读的中点,换成它。
        var db: OpaquePointer?
        if sqlite3_open(path, &db) == SQLITE_OK {
            sqlite3_exec(db, "UPDATE history_entry SET played = 1, start_time = \(t0) WHERE name = 'B'", nil, nil, nil)
            sqlite3_close(db)
        }
        let flipped = S.read(now: at.addingTimeInterval(2), databasePath: path)
        expectEqual(flipped?.title, "B", "Serato 读一次: 后上台的那台接过去")
        expectEqual(flipped?.elapsedTime, 1, "Serato 读一次: 上台时刻取没推上去、推上去两次读的中点")
        expectEqual(flipped?.duration, 240, "Serato 读一次: 没有毫秒时长用秒")
        expectEqual(S.read(now: at.addingTimeInterval(4), databasePath: path)?.elapsedTime, 3,
                    "Serato 读一次: 一直推着的那台,上台时刻停在第一次看到推上去那一拍")

        func setPlayedB(_ played: Int) {
            var handle: OpaquePointer?
            if sqlite3_open(path, &handle) == SQLITE_OK {
                sqlite3_exec(handle, "UPDATE history_entry SET played = \(played) WHERE name = 'B'", nil, nil, nil)
                sqlite3_close(handle)
            }
        }
        setPlayedB(0)
        expectEqual(S.read(now: at.addingTimeInterval(6), databasePath: path)?.title, "A", "Serato 读一次: 拉下来的那台让回去")
        setPlayedB(1)
        let again = S.read(now: at.addingTimeInterval(8), databasePath: path)
        expectEqual(again?.title, "B", "Serato 读一次: 再推上去又接过去")
        expectEqual(again?.elapsedTime, 1, "Serato 读一次: 再推上去时上台时刻取新的那次翻转的中点")
    }
    do {
        let noView = seratoFixtureDDL.components(separatedBy: "CREATE VIEW").first ?? ""
        let path = makeDatabase("no-view.sqlite", ddl: noView, rows: Array(sessionRows.dropFirst(2)))
        expectEqual(S.readDecks(databasePath: path)?.map(\.filePath).sorted { ($0 ?? "") < ($1 ?? "") },
                    ["/Music/b.mp3", "/Users/me/Music/a.mp3"], "Serato 读库: 没有曲库位置视图时不带位置再查一次")
        let empty = makeDatabase("empty.sqlite", ddl: seratoFixtureDDL,
                                 rows: ["INSERT INTO history_session (id, start_time, end_time) VALUES (1, \(t0), -1)"])
        expectEqual(S.readDecks(databasePath: empty)?.count, 0, "Serato 读库: 这一场还没有记录是空数组")
        expectEqual(S.read(now: at, databasePath: empty) == nil, true, "Serato 读一次: 没有在台上的为 nil")
        expectEqual(S.currentFilePath(artist: "Lyrimuse测试 Serato", title: "B"), nil, "Serato 读一次: 没有在台上的清掉当前文件")
        let ended = makeDatabase("ended.sqlite", ddl: seratoFixtureDDL,
                                 rows: ["INSERT INTO history_session (id, start_time, end_time) VALUES (1, \(t0), \(t0 + 10))",
                                        historyRow(session: 1, deck: "1", name: "A", start: t0, played: 1)])
        expectEqual(S.readDecks(databasePath: ended)?.count, 0, "Serato 读库: 场次结束了不算当前场次")
        expectEqual(S.readDecks(databasePath: dir.appendingPathComponent("missing.sqlite").path) == nil, true,
                    "Serato 读库: 库不在为 nil(只读打开不建库)")
        expectEqual(FileManager.default.fileExists(atPath: dir.appendingPathComponent("missing.sqlite").path), false,
                    "Serato 读库: 库不在时不留下空文件")
    }

    // ---- 播放控制 ----
    do {
        typealias C = MusicPlaybackController
        for command in ["toggle-play-pause", "next-track", "previous-track", "seek", "set-shuffle"] {
            expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: .seratoDJ, mediaControlCommand: command),
                        .withheld, "Serato 控制: \(command) 不发(它不收,发给系统会落到别家)")
        }
        func target(lx: Bool = false, serato: Bool = false, audirvana: Bool = false, kaset: Bool = false, holding: Bool = false)
            -> PlaybackPlayer? {
            MediaControlClient.controlScriptTarget(kasetPreferred: kaset, lxMusicPreferred: lx, audirvanaPreferred: audirvana,
                                                   seratoPreferred: serato, holdingAcrossGap: holding, scriptTarget: .spotify)
        }
        expectEqual([target(serato: true), target(serato: true, audirvana: true, kaset: true), target(lx: true, serato: true),
                     target(serato: true, holding: true)],
                    [.seratoDJ, .seratoDJ, .lxMusic, .spotify],
                    "Serato 控制: 顶替时交给它(读数叠在 Audirvana 之后、洛雪之前);切歌间隙保持着别家照回退目标")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = code("LyrimuseCore/Local/MediaControlClient.swift")
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(source, "static let idle: TimeInterval = 10") && S.flipObservationWindow >= 10 * 1.1, true,
                    "Serato 上台: 翻转观察窗口盖住空闲档轮询(10 秒加余量),空闲时第一首也取得到中点")
        let body = sourceBody("private static func preferringSerato(", in: client)
        expectEqual(sourceHas(body, "if !asked, SeratoPlayerInfo.isRunning(), let reading = SeratoPlayerInfo.read(),")
                        && sourceHas(body, "if wanted, found?.playing != true, found?.bundleIdentifier != SeratoPlayerInfo.bundleID {"),
                    true, "Serato 契约: 系统那边没人在放、它开着时才读库")
        expectEqual(sourceHas(client, "preferringLXMusicOpenAPI(preferringSerato(\npreferringAudirvana(preferringPlayingKaset(withPlaying), wanted: true), wanted: true), wanted: true)")
                        && sourceHas(client, "let withSerato = preferringSerato(withAudirvana, wanted: seratoWanted)")
                        && sourceHas(client, "if !seratoWanted { forgetSeratoPreference() }"),
                    true, "Serato 契约: 自动识别、多选两条路都在 Audirvana 之后、洛雪之前叠上(跟 controlScriptTarget 的次序对上)")
        expectEqual(sourceHas(sourceBody("public static func fetchSnapshotWithProvenance(", in: client), "seratoAskedThisRound = false"),
                    true, "Serato 契约: 每拍入口清零「读过了」")
        let info = code("LyrimuseCore/Local/SeratoPlayerInfo.swift")
        expectEqual(sourceHas(info, "sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READONLY")
                        && sourceHas(info, "guard !SourceKnockout.isOut(.seratoHistory)"),
                    true, "Serato 契约: 只读打开它的库;拔腿开关关得掉")
        expectEqual(sourceHas(source, "SeratoPlayerInfo.currentFilePath(artist: snapshot.artist ?? \"\", title: snapshot.title ?? \"\")")
                        && sourceHas(source, "MediaControlClient.seratoArtwork(forTrackKey: expectedKey)"),
                    true, "Serato 契约: 当前文件交引擎读本地歌词,封面取文件自带的")
        expectEqual(LocalPlaybackSource.learnsAnchorLag(bundleID: S.bundleID), false, "Serato 契约: 不学锚点晚到(没有锚点)")
        expectEqual(LocalPlaybackSource.resumeReadingNeverLeads(bundleID: S.bundleID), true, "Serato 契约: 位置原样采信")
        expectEqual(TornTrackHold.arrivesWhole(bundle: S.bundleID), true, "Serato 契约: 一行读齐,不按撕裂按住")
        expectEqual(CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: S.bundleID), true,
                    "Serato 契约: 文件没封面用匹配到的")
        expectEqual(sourceHas(code("lyrimuse/PlaybackCoordinator.swift"),
                              "if player == .seratoDJ { return String(format: L10n.t(\"「%@」不接受外部的播放控制\"), player.displayName) }"),
                    true, "Serato 契约: 控制画灰时说它不收控制,不说焦点被占")
    }
}

/// 真机 Serato DJ Lite 5.1 的 `master.sqlite` 里这几张表的建表语句(去掉了触发器:它们调 Serato 自己注册的函数)。
private let seratoFixtureDDL = """
        CREATE TABLE location
        (
        id INTEGER PRIMARY KEY, path TEXT, uuid BLOB, revision INT NOT NULL DEFAULT 0,
        show_when_disconnected INT NOT NULL DEFAULT 0, last_sync_time INTEGER NOT NULL DEFAULT 0,
        last_sync_secret INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE history_session
        (
        id INTEGER PRIMARY KEY AUTOINCREMENT, start_time INTEGER NOT NULL DEFAULT (strftime('%s', 'now') ),
        end_time INTEGER, notes TEXT, composer TEXT, label TEXT, comment TEXT, grouping TEXT, key TEXT,
        year TEXT, name TEXT
        );
        CREATE TABLE history_entry
        (
        id INTEGER PRIMARY KEY AUTOINCREMENT, location_id INTEGER, portable_id TEXT NOT NULL DEFAULT '',
        file_name TEXT DEFAULT NULL, file_size INTEGER, file_bit_rate REAL, file_sample_rate REAL,
        type TEXT NOT NULL DEFAULT '', format TEXT NOT NULL DEFAULT '', artist TEXT NOT NULL DEFAULT '',
        color INTEGER, comments TEXT NOT NULL DEFAULT '', comment_language TEXT NOT NULL DEFAULT '',
        comment_descriptor TEXT NOT NULL DEFAULT '', grouping TEXT NOT NULL DEFAULT '',
        remixer TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', album TEXT NOT NULL DEFAULT '',
        composer TEXT NOT NULL DEFAULT '', year TEXT NOT NULL DEFAULT '', genre TEXT NOT NULL DEFAULT '',
        key TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
        rating REAL CHECK (rating IS NULL OR (rating BETWEEN 0 AND 1)), emoji TEXT NOT NULL DEFAULT '',
        bpm REAL, length_sec INTEGER, length_ms INTEGER,
        time_added INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
        time_modified INTEGER NOT NULL DEFAULT (strftime('%s', 'now')), part_of_set TEXT NOT NULL DEFAULT '',
        track_number TEXT NOT NULL DEFAULT '', video_portable_id TEXT, is_corrupt INTEGER NOT NULL DEFAULT 0,
        corrupt_description TEXT, is_missing INTEGER NOT NULL DEFAULT 0, is_readonly INTEGER NOT NULL DEFAULT 0,
        is_beatgrid_locked INTEGER NOT NULL DEFAULT 0,
        third_party_type INTEGER CHECK( third_party_type IS NOT NULL AND third_party_type >= 0 ) DEFAULT 0,
        is_stale INTEGER NOT NULL DEFAULT 0, is_whitelabel INTEGER NOT NULL DEFAULT 0,
        is_karaoke INTEGER NOT NULL DEFAULT 0, dj_play_count INTEGER,
        dj_recently_played INTEGER NOT NULL DEFAULT 0, analysis_flags INTEGER NOT NULL DEFAULT 0,
        architectures INTEGER NOT NULL DEFAULT 0, stems_analyze_state INTEGER NOT NULL DEFAULT 0,
        type_specific_data TEXT, explicit INTEGER NOT NULL DEFAULT 0, file_name_norm TEXT, name_norm TEXT,
        artist_norm TEXT, album_norm TEXT, genre_norm TEXT, comments_norm TEXT, label_norm TEXT,
        remixer_norm TEXT, grouping_norm TEXT, composer_norm TEXT, year_norm TEXT, key_norm TEXT,
        key_value INTEGER NOT NULL DEFAULT -1, session_id INTEGER NOT NULL DEFAULT -1,
        asset_id INTEGER DEFAULT -1, start_time INTEGER NOT NULL DEFAULT (strftime('%s', 'now') ),
        end_time INTEGER DEFAULT -1, played INTEGER NOT NULL DEFAULT 0, deck TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '', device TEXT NOT NULL DEFAULT '', app_name TEXT NOT NULL DEFAULT '',
        app_version TEXT NOT NULL DEFAULT '', needs_processing INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY(session_id) REFERENCES history_session(id) ON DELETE CASCADE,
        FOREIGN KEY(location_id) REFERENCES location(id) ON DELETE SET NULL,
        FOREIGN KEY(asset_id) REFERENCES asset(id) ON DELETE SET NULL
        );
        CREATE TABLE connection
        (
        location_id INTEGER PRIMARY KEY NOT NULL, database_uri TEXT NOT NULL
        );
        CREATE VIEW location_connections(location_id, uuid, database_uri, show_when_disconnected) AS
        SELECT id, uuid, database_uri, show_when_disconnected
        FROM main.location LEFT OUTER JOIN connection ON main.location.id=connection.location_id;
    """
