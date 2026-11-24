import Foundation
import LyrimuseCore
import SQLite3

/// Serato DJ:历史库的读法(按真机 `master.sqlite` 的表结构建的测试库)、开播判定、文件路径、上台时刻、挑哪一台、
/// 合成快照、控制一律不发、接线契约。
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
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 7),
                    at.addingTimeInterval(7.5), "Serato 上台: 看到翻转、曲目改写时刻落在两次读之间,用它(取那一秒的中间)")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 1),
                    at.addingTimeInterval(1.5), "Serato 上台: 改写时刻早于前一次读不到 1 秒也认(整秒取整)")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 - 5),
                    at.addingTimeInterval(6), "Serato 上台: 改写时刻落在两次读之前,取中点")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 30),
                    at.addingTimeInterval(6), "Serato 上台: 改写时刻落在两次读之后,取中点")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 10),
                    at.addingTimeInterval(10), "Serato 上台: 改写时刻那一秒的中间晚于读到的那一刻,夹到读到的那一刻")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: nil, firstSeenPlayed: at.addingTimeInterval(60), assetModified: t0 + 9),
                    at.addingTimeInterval(9.5), "Serato 上台: 没看到翻转,用曲目改写时刻")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: nil, firstSeenPlayed: nil, assetModified: t0 - 40), at,
                    "Serato 上台: 曲目改写时刻早于加载,退回 start_time")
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
        let sample = "Users/me/Music/_Serato_/Imported/ScratchBankSamples/SeratoScratchSampleOww.mp3"
        expectEqual(S.pick([(a, at), (entry(2, deck: "2", artist: "Serato", portable: sample), at.addingTimeInterval(10))], now: now)?.entry.id, 1,
                    "Serato 挑台: 后上台的是自带搓碟素材时仍认放歌那台")
        expectEqual(S.pick([(entry(1, portable: sample), at)], now: now)?.entry.id, nil, "Serato 挑台: 只有自带素材在台上时没有在放的歌")
        expectEqual(["Users/me/Music/_Serato_/Imported/Samples/Airhorn.mp3",
                     "Users/me/Music/_Serato_/Imported/Scratch Beats/ScratchBeat1.mp3",
                     sample,
                     "Users/me/Music/_Serato_/Imported/Serato Demo Tracks/01 - House Track Serato House Starter Pack.mp3",
                     "Users/me/Music/Samples/Airhorn.mp3",
                     "Users/me/Music/_Serato_/Imported/Samples",
                     "Music/DJ/_Serato_/Imported/Samples/x.wav"].map(S.isBundledSample(portableID:)),
                    [true, true, true, false, false, false, true],
                    "Serato 自带素材: 认 _Serato_/Imported 下的三个采样目录,示范曲、自己目录里同名的、目录本身不算")
        func counted(_ id: Int64, played: Bool = true, load: Int64?, asset: Int64?) -> S.DeckEntry {
            S.DeckEntry(id: id, deck: "1", title: "歌", artist: "歌手", album: "", length: 240, startTime: t0, endTime: nil,
                        played: played, portableID: "", loadPlayCount: load, assetPlayCount: asset)
        }
        expectEqual([counted(1, load: 0, asset: 0).started, counted(1, load: 0, asset: 1).started, counted(1, load: 3, asset: 3).started,
                     counted(1, load: 3, asset: 4).started, counted(1, load: nil, asset: 1).started, counted(1, load: nil, asset: 0).started,
                     counted(1, load: 2, asset: nil).started, counted(1, played: false, load: 0, asset: 1).started],
                    [false, true, false, true, true, false, true, false],
                    "Serato 开播: 曲目计数比加载时大才算按过播放;加载时计数为空当 0;查不到曲目只看 played;played 没置不算")
        expectEqual(S.pick([(counted(1, load: 0, asset: 1), at), (counted(2, load: 0, asset: 0), at.addingTimeInterval(10))],
                           now: now)?.entry.id, 1, "Serato 挑台: 加载了还没按播放的那台不算")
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
        expectEqual([S.displayTitle(name: "", portableID: "Users/me/Music/Band - Tune.wav"),
                     S.displayTitle(name: " ", portableID: "m/x.flac"), S.displayTitle(name: "Song", portableID: "m/x.flac"),
                     S.displayTitle(name: "", portableID: "")],
                    ["Band - Tune", "x", "Song", ""], "Serato 歌名: 空歌名换成去掉扩展名的文件名")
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
        // 没接硬件的 DJ Lite:加载即 played = 1、start_time 是加载时刻;按播放只改曲目的计数和改写时刻。
        func liteEntry(_ id: Int, deck: String, name: String, artist: String = "Lyrimuse测试 Serato", start: Int64, count: Int,
                       asset: Int, portable: String = "Users/me/Music/a.mp3") -> String {
            "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, "
                + "location_id, portable_id, dj_play_count, asset_id) VALUES (\(id), 1, '\(deck)', '\(name)', '\(artist)', '', 240000, "
                + "\(start), -1, 1, 2, '\(portable)', \(count), \(asset))"
        }
        let click = "Users/me/Music/Lyrimuse测试 Serato - Serato Click.wav"
        let path = makeDatabase("lite.sqlite", ddl: seratoFixtureDDL + seratoAssetDDL, rows: [
            "INSERT INTO location (id, path) VALUES (2, NULL)",
            "INSERT INTO history_session (id, start_time, end_time) VALUES (1, \(t0 - 600), -1)",
            "INSERT INTO asset (id, external_id, location_id, dj_play_count, time_modified) VALUES (20, 0, 2, 0, \(t0 - 96)), "
                + "(22, 0, 2, 0, \(t0 - 90))",
            liteEntry(101, deck: "1", name: "A", start: t0 - 100, count: 0, asset: 20),
        ])
        func exec(_ sql: String) {
            var handle: OpaquePointer?
            if sqlite3_open(path, &handle) == SQLITE_OK {
                if sqlite3_exec(handle, sql, nil, nil, nil) != SQLITE_OK {
                    expectEqual(String(cString: sqlite3_errmsg(handle)), "", "Serato 测试库: 改库语句出错")
                }
                sqlite3_close(handle)
            }
        }
        expectEqual(S.readDecks(databasePath: path)?.first?.started, false, "Serato Lite: 加载了还没按播放不算开播")
        expectEqual(S.read(now: at, databasePath: path) == nil, true, "Serato Lite: 只加载没按播放不出快照")
        exec("UPDATE asset SET dj_play_count = 1, time_modified = \(t0 + 3) WHERE id = 20")
        let a = S.read(now: at.addingTimeInterval(5), databasePath: path)
        expectEqual(a?.title, "A", "Serato Lite: 按了播放(曲目计数加 1)出快照")
        expectEqual(a?.elapsedTime, 1.5, "Serato Lite: 从曲目改写的那一秒算起,不从加载时刻")
        exec("UPDATE asset SET time_modified = \(t0 + 9) WHERE id = 20")
        expectEqual(S.read(now: at.addingTimeInterval(20), databasePath: path)?.elapsedTime, 16.5,
                    "Serato Lite: 开播之后曲目又被改写,上台时刻不跟着挪")
        exec(liteEntry(102, deck: "2", name: "", artist: "", start: t0 + 30, count: 0, asset: 22, portable: click))
        expectEqual(S.read(now: at.addingTimeInterval(31), databasePath: path)?.title, "A",
                    "Serato Lite: 另一台加载下一首、还没按播放,不抢过去")
        exec("UPDATE asset SET dj_play_count = 1, time_modified = \(t0 + 40) WHERE id = 22")
        let c = S.read(now: at.addingTimeInterval(42), databasePath: path)
        expectEqual([c?.title, c?.artist], ["Serato Click", "Lyrimuse测试 Serato"], "Serato Lite: 没写标签的文件按文件名拆出歌名歌手")
        expectEqual(c?.elapsedTime, 1.5, "Serato Lite: 下一首按了播放接过去,从它开播那一秒算")
        exec("UPDATE history_entry SET end_time = \(t0 + 50) WHERE id = 101")
        exec(liteEntry(103, deck: "1", name: "A", start: t0 + 50, count: 1, asset: 20))
        expectEqual(S.readDecks(databasePath: path)?.first { $0.deck == "1" }.map { [$0.id, $0.started ? 1 : 0] }, [103, 0],
                    "Serato Lite: 同一首重新加载是新的一条,计数从加载时的值比")
        expectEqual(S.read(now: at.addingTimeInterval(51), databasePath: path)?.title, "Serato Click",
                    "Serato Lite: 重新加载还没按播放,不抢过去")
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

/// 真机 `master.sqlite` 的曲目表(去掉了注释和触发器)。
private let seratoAssetDDL = """
        CREATE TABLE asset
        (
        id INTEGER PRIMARY KEY AUTOINCREMENT, external_id INTEGER NOT NULL, location_id INTEGER NOT NULL,
        portable_id TEXT NOT NULL DEFAULT '', file_name TEXT DEFAULT NULL, file_size INTEGER, file_bit_rate REAL,
        file_sample_rate REAL, type TEXT NOT NULL DEFAULT '', format TEXT NOT NULL DEFAULT '',
        artist TEXT NOT NULL DEFAULT '', color INTEGER, comments TEXT NOT NULL DEFAULT '',
        comment_language TEXT NOT NULL DEFAULT '', comment_descriptor TEXT NOT NULL DEFAULT '',
        grouping TEXT NOT NULL DEFAULT '', remixer TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '',
        album TEXT NOT NULL DEFAULT '', composer TEXT NOT NULL DEFAULT '', year TEXT NOT NULL DEFAULT '',
        genre TEXT NOT NULL DEFAULT '', key TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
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
        type_specific_data TEXT, import_id BLOB, explicit INTEGER NOT NULL DEFAULT 0, pending_tempo_map_analysis INTEGER,
        file_name_norm TEXT, name_norm TEXT, artist_norm TEXT, album_norm TEXT, genre_norm TEXT, comments_norm TEXT,
        label_norm TEXT, remixer_norm TEXT, grouping_norm TEXT, composer_norm TEXT, year_norm TEXT, key_norm TEXT,
        key_value INTEGER NOT NULL DEFAULT -1,
        FOREIGN KEY(location_id) REFERENCES location(id) ON DELETE CASCADE
        );
    """
