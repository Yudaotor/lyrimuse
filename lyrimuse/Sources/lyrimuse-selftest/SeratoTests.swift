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
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(4), firstSeenPlayed: at.addingTimeInterval(8),
                                 assetModified: t0 + 7),
                    at.addingTimeInterval(7.5), "Serato 上台: 看到翻转、曲目改写时刻落在两次读之间,用它(取那一秒的中间)")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 7),
                    at.addingTimeInterval(4.75),
                    "Serato 上台: 往前一个改写间隔也在两次读之间,分不出是按播放还是周期改写,取前一次读到它的中点")
        expectEqual([S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(3.6), firstSeenPlayed: at.addingTimeInterval(10),
                                  assetModified: t0 + 7),
                     S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(3.5), firstSeenPlayed: at.addingTimeInterval(10),
                                  assetModified: t0 + 7)],
                    [at.addingTimeInterval(7.5), at.addingTimeInterval(5.5)],
                    "Serato 上台: 往前一个改写间隔早于前一次读 1 秒以上才认它是按播放那次,正好 1 秒算分不出")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 1),
                    at.addingTimeInterval(1.5), "Serato 上台: 改写时刻早于前一次读不到 1 秒也认(整秒取整)")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 - 5),
                    at.addingTimeInterval(6), "Serato 上台: 改写时刻落在两次读之前,取中点")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(2), firstSeenPlayed: at.addingTimeInterval(10),
                                 assetModified: t0 + 30),
                    at.addingTimeInterval(6), "Serato 上台: 改写时刻落在两次读之后,取中点")
        expectEqual(S.onAirSince(startTime: t0, lastSeenUnplayed: at.addingTimeInterval(7), firstSeenPlayed: at.addingTimeInterval(10),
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

        var ended = counted(3, load: 0, asset: 0)
        ended.endTime = t0 + 5
        var bundled = counted(4, load: 0, asset: 0)
        bundled.portableID = "Users/me/Music/_Serato_/Imported/Samples/Airhorn.wav"
        expectEqual([S.awaitingPress([counted(1, load: 0, asset: 0)], now: at.addingTimeInterval(30)),
                     S.awaitingPress([counted(1, load: 0, asset: 1)], now: at.addingTimeInterval(30)),
                     S.awaitingPress([ended], now: at.addingTimeInterval(30)),
                     S.awaitingPress([bundled], now: at.addingTimeInterval(30)),
                     S.awaitingPress([counted(1, load: 0, asset: 0)], now: at.addingTimeInterval(S.pressWatchWindow + 1)),
                     S.awaitingPress([counted(1, load: 0, asset: 1), counted(2, load: 0, asset: 0)], now: at.addingTimeInterval(30)),
                     S.awaitingPress([], now: at)],
                    [true, false, false, false, false, true, false],
                    "Serato 等按播放: 载入了、没开播、没结束、不是采样、载入不到 10 分钟的一台才算")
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
        expectEqual(S.watchingForPress(now: at.addingTimeInterval(31 + S.flipObservationWindow)), true,
                    "Serato 等按播放: 读到一台载入了没开播,窗口内按播放档轮询")
        expectEqual(S.watchingForPress(now: at.addingTimeInterval(31 + S.flipObservationWindow + 1)), false,
                    "Serato 等按播放: 之后没再读库,过了窗口失效")
        _ = S.read(now: at.addingTimeInterval(38), databasePath: path)
        exec("UPDATE asset SET dj_play_count = 1, time_modified = \(t0 + 40) WHERE id = 22")
        let c = S.read(now: at.addingTimeInterval(42), databasePath: path)
        expectEqual([c?.title, c?.artist], ["Serato Click", "Lyrimuse测试 Serato"], "Serato Lite: 没写标签的文件按文件名拆出歌名歌手")
        expectEqual(c?.elapsedTime, 1.5, "Serato Lite: 下一首按了播放接过去,从它开播那一秒算")
        expectEqual(S.watchingForPress(now: at.addingTimeInterval(43)), false, "Serato 等按播放: 两台都开播了就不再等")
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
    do {
        // 两台先后开播:库里记的开播时刻 1 号台 t0-20、2 号台 t0-10;遥控断开前读到 2 号台在放、位置 21 秒,倒推的位置 0 是 t0-22,
        // 比 1 号台在库里的开播时刻还早。退路仍认 2 号台,起点用锚点。见 02 章决策 322。
        let path = makeDatabase("anchor-pick.sqlite", ddl: seratoFixtureDDL, rows: Array(sessionRows.prefix(3)) + [
            historyRow(session: 2, deck: "1", name: "A2", start: t0 - 20, played: 1, portable: "Users/me/Music/a2.mp3"),
            historyRow(session: 2, deck: "2", name: "B2", start: t0 - 10, played: 1, portable: "Users/me/Music/b2.mp3"),
        ])
        let live = MediaControlSnapshot.forReplay(title: "B2", artist: "Lyrimuse测试 Serato", duration: 240, elapsedTime: 21, playing: true,
                                                  bundleIdentifier: "com.serato.seratodj", anchorElapsedTime: nil,
                                                  capturedAt: at.addingTimeInterval(-1))
        let noMetadata = dir.appendingPathComponent("no-metadata").path
        _ = S.read(now: at.addingTimeInterval(-1), databasePath: path, logPaths: { [] }, metadataDirectory: noMetadata,
                   remote: { .live(live, filePath: "/Users/me/Music/b2.mp3") }, noteFallback: { _ in })
        let fallback = S.read(now: at, databasePath: path, logPaths: { [] }, metadataDirectory: noMetadata,
                              remote: { .unavailable }, noteFallback: { _ in })
        expectEqual([fallback?.title, fallback?.elapsedTime.map { String($0) }], ["B2", "22.0"],
                    "Serato 退路选台: 按库里的开播时刻认后开播的那台,锚点只换它的起点(锚点比另一台的开播时刻早也不让台)")
    }

    // ---- 起播点(节拍网格起点)与按播放的时刻(运行日志) ----
    do {
        typealias T = SeratoTrackStart
        func bigEndian64(_ value: Double) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value.bitPattern >> (56 - 8 * $0)) } }
        func tempoMap(_ start: Double) -> [UInt8] { [2, 0, 0, 1] + bigEndian64(start) + [UInt8](repeating: 0, count: 37) }
        let clickTempoMap: [UInt8] = [0x02, 0x00, 0x00, 0x01, 0x40, 0x10, 0x06, 0x3b, 0x9f, 0x61, 0x24, 0x32, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
                                      0x40, 0x3e, 0x00, 0xf2, 0xcc, 0x20, 0xf5, 0x6c, 0x3f, 0xd0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
        let demoBeatGrid: [UInt8] = [0x01, 0x00, 0x00, 0x00, 0x00, 0x01, 0x3c, 0x88, 0xe7, 0xa4, 0x42, 0xf8, 0x00, 0x00, 0x00]
        expectEqual(T.tempoMapStart(clickTempoMap), 4.006086817077675, "Serato 起播点: 真机咔哒文件的 Tempo Map 第一个标记 4.006 秒")
        expectEqual(T.beatGridStart(demoBeatGrid).map { ($0 * 1000).rounded() }, 17, "Serato 起播点: 示范曲的旧版 BeatGrid 第一个标记")
        expectEqual([T.tempoMapStart([2, 0, 0, 0] + bigEndian64(4)), T.tempoMapStart([1, 0, 0, 1] + bigEndian64(4)), T.tempoMapStart([2, 0, 0, 1]),
                     T.beatGridStart([1, 0, 0, 0, 0, 0, 0x40, 0x80, 0, 0])],
                    [nil, nil, nil, nil], "Serato 起播点: 没有标记、版本不对、截断的不认")

        func syncsafe(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
        func frame(_ id: String, _ body: [UInt8], v4: Bool) -> [UInt8] {
            let n = body.count
            return Array(id.utf8) + (v4 ? syncsafe(n) : [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)])
                + [0, 0] + body
        }
        func geob(_ description: String, _ data: [UInt8], v4: Bool = true) -> [UInt8] {
            frame("GEOB", [0] + Array("application/octet-stream".utf8) + [0, 0] + Array(description.utf8) + [0] + data, v4: v4)
        }
        func tag(_ frames: [[UInt8]], version: UInt8 = 4) -> [UInt8] {
            let body = frames.flatMap { $0 } + [UInt8](repeating: 0, count: 16)
            return Array("ID3".utf8) + [version, 0, 0] + syncsafe(body.count) + body
        }
        let title = frame("TIT2", [3] + Array("歌".utf8), v4: true)
        expectEqual(T.gridStart(id3Tag: tag([title, geob("Serato Autotags", [1, 1]), geob("Serato Tempo Map", clickTempoMap)])),
                    4.006086817077675, "Serato 起播点: v2.4 标签里找到 Tempo Map")
        expectEqual(T.gridStart(id3Tag: tag([geob("Serato BeatGrid", demoBeatGrid, v4: false), geob("Serato Tempo Map", tempoMap(2.5), v4: false)],
                                            version: 3)),
                    2.5, "Serato 起播点: v2.3 标签,两种网格都有时认新版 Tempo Map")
        expectEqual(T.gridStart(id3Tag: tag([geob("Serato BeatGrid", demoBeatGrid)])).map { ($0 * 1000).rounded() }, 17,
                    "Serato 起播点: 只有旧版 BeatGrid 用它")
        expectEqual([T.gridStart(id3Tag: tag([title])), T.gridStart(id3Tag: tag([geob("Serato Markers2", tempoMap(3))])),
                     T.gridStart(id3Tag: Array(tag([geob("Serato Tempo Map", tempoMap(3))]).prefix(30)))],
                    [nil, nil, nil], "Serato 起播点: 没有网格、别的 GEOB、截断的标签为 nil")
        expectEqual([T.usableLoadPoint(nil, duration: 60), T.usableLoadPoint(-0.5, duration: 60), T.usableLoadPoint(0, duration: 60),
                     T.usableLoadPoint(4.05, duration: 60), T.usableLoadPoint(4.05, duration: nil), T.usableLoadPoint(31, duration: 300),
                     T.usableLoadPoint(4, duration: 6), T.usableLoadPoint(.nan, duration: 60)],
                    [nil, nil, nil, 4.05, 4.05, nil, nil, nil], "Serato 起播点: 只用 0 到 30 秒、不过时长一半的")
        expectEqual([T.loadsToGridStart(playFromFirstCue: nil, playFromStart: nil), T.loadsToGridStart(playFromFirstCue: false, playFromStart: true),
                     T.loadsToGridStart(playFromFirstCue: true, playFromStart: nil), T.loadsToGridStart(playFromFirstCue: nil, playFromStart: false)],
                    [true, true, false, false], "Serato 起播点: 偏好开了从第一个 cue 点放、关了从头放时不按网格起点")

        // 文件:MP3 开头的标签、WAV / AIFF 里的 ID3 块。
        func write(_ name: String, _ bytes: [UInt8]) -> String {
            let path = dir.appendingPathComponent(name).path
            FileManager.default.createFile(atPath: path, contents: Data(bytes))
            return path
        }
        func le32(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        func be32(_ n: Int) -> [UInt8] { le32(n).reversed() }
        let id3 = tag([title, geob("Serato Tempo Map", tempoMap(4.05))], version: 3)
        let pcm = [UInt8](repeating: 0, count: 4001)
        let riffBody = Array("WAVE".utf8) + Array("fmt ".utf8) + le32(16) + [UInt8](repeating: 1, count: 16) + Array("data".utf8) + le32(pcm.count)
            + pcm + [0] + Array("id3 ".utf8) + le32(id3.count) + id3
        let aiffBody = Array("AIFF".utf8) + Array("SSND".utf8) + be32(pcm.count) + pcm + [0] + Array("ID3 ".utf8) + be32(id3.count) + id3
        let mp3 = write("grid.mp3", id3 + [0xFF, 0xFB, 0x90, 0x00] + pcm)
        let wav = write("grid.wav", Array("RIFF".utf8) + le32(riffBody.count) + riffBody)
        let aiff = write("grid.aiff", Array("FORM".utf8) + be32(aiffBody.count) + aiffBody)
        let plain = write("plain.mp3", [0xFF, 0xFB, 0x90, 0x00] + pcm)
        expectEqual([mp3, wav, aiff, plain, dir.appendingPathComponent("none.mp3").path].map { T.gridStart(path: $0).start },
                    [4.05, 4.05, 4.05, nil, nil], "Serato 起播点: MP3 开头的标签、WAV / AIFF 里的 ID3 块都读得到;没标签、文件不在为 nil")

        // 日志行
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let pressLine = "I20261124 15:02:27.662436 4004836672 :0] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for "
            + "file:///Users/me/Music/Lyrimuse测试/Serato/serato-probe-cover.mp3"
        let parsed = T.metadataWrite(line: pressLine[...], timeZone: shanghai)
        expectEqual(parsed?.path, "/Users/me/Music/Lyrimuse测试/Serato/serato-probe-cover.mp3", "Serato 日志: 写元数据那一行的文件")
        expectEqual(parsed.map { ($0.at.timeIntervalSince1970 * 1000).rounded() }, 1_795_503_747_662,
                    "Serato 日志: 行首的本地时间到微秒")
        expectEqual([
            "I20261124 15:01:52.830973 4004836672 :0] [Library] CDeckManager::SetSongAsRecentlyPlayed(), Writing metadata for file:///a.mp3",
            "I20261124 15:02:32.828468 2005282816 :0] [Application] [FrameRenderSummary] : 1761 17.0398",
            "W20261124 15:02:27.662436 4004836672 :0] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for file:///a.mp3",
            "I2026112 15:02:27.662436 4004836672 :0] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for file:///a.mp3",
        ].map { T.metadataWrite(line: $0[...], timeZone: shanghai) == nil }, [true, true, true, true],
                    "Serato 日志: 载入时的写元数据、别的行、不是 I 级、时刻不全的不认")

        // Lite、Pro 同时开时各写各的日志,DJ.INFO 只指向后启动的那个。
        let logNames = ["20261124-150702.78576.log", "20261126-215251.96564.log", "20261127-100756.92861.log",
                        "20260101-000000.92861.log", "DJ.INFO"]
        expectEqual([T.liveLogNames(logNames, pids: [92861, 96564]), T.liveLogNames(logNames, pids: [92861]),
                     T.liveLogNames(logNames, pids: [123]), T.liveLogNames(logNames, pids: [])],
                    [["20261126-215251.96564.log", "20261127-100756.92861.log"], ["20261127-100756.92861.log"], ["DJ.INFO"], ["DJ.INFO"]],
                    "Serato 日志: 每个在跑的 Serato 取它 pid 最新的那份;都对不上用 DJ.INFO")
        do {
            let logDir = FileManager.default.temporaryDirectory.appendingPathComponent("serato-logs-\(getpid())-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: logDir) }
            let marker = "] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for file://"
            let liteLog = logDir.appendingPathComponent("20261126-215251.96564.log").path
            let proLog = logDir.appendingPathComponent("20261127-100756.92861.log").path
            try? "I20261127 10:20:05.000000 1 :0\(marker)/m/lite.mp3\n".write(toFile: liteLog, atomically: true, encoding: .utf8)
            try? "I20261127 10:20:01.000000 1 :0\(marker)/m/pro.mp3\n".write(toFile: proLog, atomically: true, encoding: .utf8)
            let paths = T.liveLogPaths(pids: [92861, 96564], directory: logDir.path)
            expectEqual(T.metadataWrites(logPaths: paths).map(\.path), ["/m/pro.mp3", "/m/lite.mp3"],
                        "Serato 日志: 两个 Serato 的日志都读,按时刻排")
        }

        // 按播放的时刻:第三轮真机,载入 712、分析完写一次 712.9、按播放 747.662(库里先写 747、下一秒又写 748)。
        let cover = "/m/cover.mp3"
        let r3: Int64 = 1_795_503_700
        func when(_ offset: Double) -> Date { Date(timeIntervalSince1970: TimeInterval(r3) + offset) }
        let writes: [(path: String, at: Date)] = [(cover, when(12.9)), ("/m/other.mp3", when(47.7)), (cover, when(47.662))]
        let seenUnplayed = when(47.3), seenPlayed = when(48.2)
        func press(_ lines: [(path: String, at: Date)], path: String, unplayed: Date?, played: Date, modified: Int64?) -> Date? {
            T.pressTime(writes: lines, path: path, loadTime: r3 + 12, lastSeenUnplayed: unplayed, firstSeenPlayed: played,
                        modifiedAtPlay: modified)
        }
        expectEqual(press(writes, path: cover, unplayed: seenUnplayed, played: seenPlayed, modified: r3 + 48), when(47.662),
                    "Serato 按播放: 第二次写库那一秒(748)也对得上日志里 747.662 那一行")
        expectEqual(press(writes, path: cover, unplayed: seenUnplayed, played: seenPlayed, modified: r3 + 47), when(47.662),
                    "Serato 按播放: 第一次写库那一秒对得上")
        expectEqual([press(Array(writes.prefix(2)), path: cover, unplayed: seenUnplayed, played: seenPlayed, modified: r3 + 48),
                     press(writes, path: "/m/x.mp3", unplayed: seenUnplayed, played: seenPlayed, modified: r3 + 48),
                     press(writes, path: cover, unplayed: seenUnplayed, played: when(47.5), modified: r3 + 48),
                     press(writes, path: cover, unplayed: nil, played: seenPlayed, modified: r3 + 50),
                     press(writes, path: cover, unplayed: seenUnplayed, played: seenPlayed, modified: r3 + 46),
                     press(writes, path: cover, unplayed: seenUnplayed, played: seenPlayed, modified: nil),
                     press(writes, path: cover, unplayed: when(49), played: when(49.5), modified: r3 + 48)],
                    [nil, nil, nil, nil, nil, nil, nil],
                    "Serato 按播放: 日志还没落盘、别的文件、晚于读到开播、没看到翻转时跟库里那一秒对不上、晚于库里那一秒、查不到曲目、"
                        + "早于前一次读都不认")
        // 第四轮真机第一次:载入 731、前一次读 791.369 没开播、日志 791.807554 按播放、读到开播 797.099 时曲目已被周期改写成 796。
        let r4: Int64 = 1_795_508_700
        func r4At(_ offset: Double) -> Date { Date(timeIntervalSince1970: TimeInterval(r4) + offset) }
        expectEqual(T.pressTime(writes: [(cover, r4At(35.2)), (cover, r4At(91.807554))], path: cover, loadTime: r4 + 31,
                                lastSeenUnplayed: r4At(91.369), firstSeenPlayed: r4At(97.099), modifiedAtPlay: r4 + 96),
                    r4At(91.807554), "Serato 按播放: 看到翻转时只按前一次读定下限,库里读到的是周期改写那一秒也认得出按播放那一行")
        expectEqual(T.pressTime(writes: [(cover, r4At(91.807554))], path: cover, loadTime: r4 + 31, lastSeenUnplayed: nil,
                                firstSeenPlayed: r4At(97.099), modifiedAtPlay: r4 + 96), nil,
                    "Serato 按播放: 没看到翻转时仍要跟库里那一秒对上(没有下限会认成分析完那一行)")
        expectEqual(press([(cover, when(46.2))] + writes, path: cover, unplayed: nil, played: seenPlayed, modified: r3 + 47), when(47.662),
                    "Serato 按播放: 几行都对得上取最晚的")
        expectEqual(T.pressTime(writes: [(cover, when(12.9))], path: cover, loadTime: r3 + 14, lastSeenUnplayed: nil,
                                firstSeenPlayed: when(14.5), modifiedAtPlay: r3 + 13), nil,
                    "Serato 按播放: 早于载入时刻的不认")
    }
    do {
        // 读一次:起播点 + 日志里按播放的时刻;日志晚到时在窗口内换上,过了窗口不再换;起播点定下后文件再改不跟着变。
        let track = dir.appendingPathComponent("Lyrimuse测试 Serato - Grid.mp3").path
        func gridFile(_ start: Double) {
            let start64 = (0..<8).map { UInt8(truncatingIfNeeded: start.bitPattern >> (56 - 8 * $0)) }
            let data = [UInt8(0)] + Array("application/octet-stream".utf8) + [0, 0] + Array("Serato Tempo Map".utf8) + [0]
                + [2, 0, 0, 1] + start64 + [UInt8](repeating: 0, count: 37)
            let size = [UInt8(data.count >> 21 & 0x7F), UInt8(data.count >> 14 & 0x7F), UInt8(data.count >> 7 & 0x7F), UInt8(data.count & 0x7F)]
            let body = Array("GEOB".utf8) + size + [0, 0] + data
            let tagSize = [UInt8(body.count >> 21 & 0x7F), UInt8(body.count >> 14 & 0x7F), UInt8(body.count >> 7 & 0x7F), UInt8(body.count & 0x7F)]
            let bytes = Array("ID3".utf8) + [4, 0, 0] + tagSize + body + [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 2000)
            FileManager.default.createFile(atPath: track, contents: Data(bytes))
        }
        gridFile(4.0)
        let log = dir.appendingPathComponent("DJ.INFO").path
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = .current
        stamp.dateFormat = "yyyyMMdd HH:mm:ss"
        func logLine(_ date: Date, _ path: String) -> String {
            let micros = Int((date.timeIntervalSince1970 - date.timeIntervalSince1970.rounded(.down)) * 1_000_000 + 0.5)
            return "I" + stamp.string(from: date) + "." + String(format: "%06ld", micros)
                + " 4004836672 :0] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for file://" + path + "\n"
        }
        func appendLog(_ text: String) {
            if let handle = FileHandle(forWritingAtPath: log) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                FileManager.default.createFile(atPath: log, contents: Data(text.utf8))
            }
        }
        appendLog("I20261124 15:01:52.725673 4004836672 :0] [Library] Starting Metadata read for URI: file://" + track + "\n")
        let portable = String(track.dropFirst())
        let path = makeDatabase("grid.sqlite", ddl: seratoFixtureDDL + seratoAssetDDL, rows: [
            "INSERT INTO location (id, path) VALUES (2, NULL)",
            "INSERT INTO history_session (id, start_time, end_time) VALUES (1, \(t0 - 600), -1)",
            "INSERT INTO asset (id, external_id, location_id, dj_play_count, time_modified) VALUES (30, 0, 2, 0, \(t0 - 96)), "
                + "(31, 0, 2, 0, \(t0 - 96))",
            "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, location_id, "
                + "portable_id, dj_play_count, asset_id) VALUES (301, 1, '1', 'Grid', 'Lyrimuse测试 Serato', '', 60000, \(t0 - 100), -1, 1, 2, "
                + "'\(portable)', 0, 30)",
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
        expectEqual(S.read(now: at, databasePath: path, logPaths: { [log] }) == nil, true, "Serato 起播: 只载入不出快照")
        exec("UPDATE asset SET dj_play_count = 1, time_modified = \(t0 + 3) WHERE id = 30")
        appendLog(logLine(at.addingTimeInterval(2.7), track))
        let first = S.read(now: at.addingTimeInterval(5), databasePath: path, logPaths: { [log] })
        expectEqual(first.map { ($0.elapsedTime! * 1000).rounded() }, 6400,
                    "Serato 起播: 位置 = 网格起点 4 秒 + 日志里按播放(2.7)往前挪固定滞后 0.1 秒至今")
        gridFile(9.0)
        expectEqual(S.read(now: at.addingTimeInterval(6), databasePath: path, logPaths: { [log] }).map { ($0.elapsedTime! * 1000).rounded() }, 7400,
                    "Serato 起播: 起播点定下后文件标签再改不跟着变")

        // 第二首:日志还没落盘先按库里那一秒,窗口内落盘了换上;过了窗口才落盘的不换。
        exec("INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, location_id, "
             + "portable_id, dj_play_count, asset_id) VALUES (302, 1, '2', 'Late', 'Lyrimuse测试 Serato', '', 240000, \(t0 + 20), -1, 1, 2, "
             + "'Users/me/late.mp3', 0, 31)")
        expectEqual(S.read(now: at.addingTimeInterval(21), databasePath: path, logPaths: { [log] })?.title, "Grid", "Serato 起播: 另一台只载入不抢")
        _ = S.read(now: at.addingTimeInterval(29), databasePath: path, logPaths: { [log] })
        exec("UPDATE asset SET dj_play_count = 1, time_modified = \(t0 + 31) WHERE id = 31")
        let unlogged = S.read(now: at.addingTimeInterval(32), databasePath: path, logPaths: { [log] })
        expectEqual([unlogged?.title, unlogged.map { String(format: "%.1f", $0.elapsedTime!) }], ["Late", "0.5"],
                    "Serato 起播: 日志里还没有那一行,按库里改写的那一秒")
        appendLog(logLine(at.addingTimeInterval(30.4), "/Users/me/late.mp3"))
        expectEqual(S.read(now: at.addingTimeInterval(40), databasePath: path, logPaths: { [log] }).map { String(format: "%.1f", $0.elapsedTime!) }, "9.7",
                    "Serato 起播: 窗口内日志落盘了,换成按播放那一行的时刻减固定滞后")
        exec("UPDATE history_entry SET end_time = \(t0 + 50) WHERE id = 302")
        exec("INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, location_id, "
             + "portable_id, dj_play_count, asset_id) VALUES (303, 1, '2', 'Late', 'Lyrimuse测试 Serato', '', 240000, \(t0 + 50), -1, 1, 2, "
             + "'Users/me/late.mp3', 1, 31)")
        _ = S.read(now: at.addingTimeInterval(51), databasePath: path, logPaths: { [log] })
        _ = S.read(now: at.addingTimeInterval(59), databasePath: path, logPaths: { [log] })
        exec("UPDATE asset SET dj_play_count = 2, time_modified = \(t0 + 61) WHERE id = 31")
        _ = S.read(now: at.addingTimeInterval(62), databasePath: path, logPaths: { [log] })
        appendLog(logLine(at.addingTimeInterval(60.4), "/Users/me/late.mp3"))
        let window = SeratoTrackStart.pressLogWindow
        expectEqual(S.read(now: at.addingTimeInterval(62 + window + 1), databasePath: path, logPaths: { [log] })
                        .map { String(format: "%.1f", $0.elapsedTime!) }, String(format: "%.1f", window + 1.5),
                    "Serato 起播: 过了窗口才落盘的那一行不再换")
    }

    // ---- 第四轮真机回放:封面曲在 1 号台放两次,读库时刻取自 Lyrimuse 自己的 sqlite 日志(系统那边报 Apple Music 暂停着,6 秒一拍) ----
    do {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = .current
        stamp.dateFormat = "yyyyMMdd HH:mm:ss"
        struct Replay {
            var database: String
            var log: String
            var file: String
            var asset: Int
        }
        func replay(_ name: String, entry: Int?, asset: Int, load: Int64) -> Replay {
            let folder = dir.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("serato-probe-cover.mp3").path
            var rows = [
                "INSERT INTO location (id, path) VALUES (2, NULL)",
                "INSERT INTO history_session (id, start_time, end_time) VALUES (1, \(load - 60), -1)",
                "INSERT INTO asset (id, external_id, location_id, dj_play_count, time_modified) VALUES (\(asset), 0, 2, 0, \(load + 4))",
            ]
            if let entry { rows.append(replayEntry(entry, asset: asset, load: load, file: file)) }
            let database = makeDatabase(name + ".sqlite", ddl: seratoFixtureDDL + seratoAssetDDL, rows: rows)
            let log = folder.appendingPathComponent("DJ.INFO").path
            FileManager.default.createFile(atPath: log, contents: Data(
                ("I20261124 16:24:15.000000 4004836672 :0] [Application] [FrameRenderSummary] : 1761 17.0398\n").utf8))
            return Replay(database: database, log: log, file: file, asset: asset)
        }
        func replayEntry(_ entry: Int, asset: Int, load: Int64, file: String) -> String {
            "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, location_id, "
                + "portable_id, dj_play_count, asset_id) VALUES (\(entry), 1, '1', 'Serato Cover Click', 'Lyrimuse测试 Serato', '', 60055, "
                + "\(load), -1, 1, 2, '\(file.dropFirst())', 0, \(asset))"
        }
        func exec(_ r: Replay, _ sql: String) {
            var handle: OpaquePointer?
            if sqlite3_open(r.database, &handle) == SQLITE_OK {
                if sqlite3_exec(handle, sql, nil, nil, nil) != SQLITE_OK {
                    expectEqual(String(cString: sqlite3_errmsg(handle)), "", "Serato 回放: 改库语句出错")
                }
                sqlite3_close(handle)
            }
        }
        func press(_ r: Replay, modified: Int64) {
            exec(r, "UPDATE asset SET dj_play_count = 1, time_modified = \(modified) WHERE id = \(r.asset)")
        }
        func logPress(_ r: Replay, at epoch: Double) {
            let date = Date(timeIntervalSince1970: epoch)
            let micros = Int((epoch - epoch.rounded(.down)) * 1_000_000 + 0.5)
            let line = "I" + stamp.string(from: date) + "." + String(format: "%06ld", micros)
                + " 4004836672 :0] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for file://" + r.file + "\n"
            if let handle = FileHandle(forWritingAtPath: r.log) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            }
        }
        /// 读一次,交回推出的开播时刻(读数时刻减位置;文件不在,起播点是 0)。
        func since(_ r: Replay, at epoch: Double) -> Double? {
            S.read(now: Date(timeIntervalSince1970: epoch), databasePath: r.database, logPaths: { [r.log] })
                .map { epoch - ($0.elapsedTime ?? 0) }
        }
        func offset(_ value: Double?, from truth: Double) -> String {
            guard let value else { return "nil" }
            let rounded = ((value - truth) * 100).rounded() / 100
            return String(format: "%+.2f", rounded == 0 ? 0 : rounded)
        }

        // 第一次:载入 731,6 秒一拍读到 791.369 还没开播;按播放日志 16:26:31.807554(Serato 离开 cue 点 791.488),
        // 库里先写 791、5 秒后周期改写成 796;797.099 第一次读到开播。
        let leftCue1 = 1_795_508_791.488
        let run1 = replay("r4-run1", entry: 4001, asset: 4101, load: 1_795_508_731)
        expectEqual(since(run1, at: 1_795_508_791.369) == nil, true, "Serato 回放第一次: 按播放之前那一拍没开播")
        press(run1, modified: 1_795_508_791)
        logPress(run1, at: 1_795_508_791.807554)
        press(run1, modified: 1_795_508_796)
        expectEqual(offset(since(run1, at: 1_795_508_797.099), from: leftCue1), "+0.22",
                    "Serato 回放第一次: 读到开播时已是周期改写,仍认出日志里按播放那一行(那一行晚离开 cue 点 0.32 秒,减固定滞后 0.1 秒)")

        let run1Database = replay("r4-run1-db", entry: 4002, asset: 4102, load: 1_795_508_731)
        _ = since(run1Database, at: 1_795_508_791.369)
        press(run1Database, modified: 1_795_508_796)
        expectEqual(offset(since(run1Database, at: 1_795_508_797.099), from: leftCue1), "+2.45",
                    "Serato 回放第一次: 日志没落盘、6 秒一拍时分不出周期改写,取前一次读到它的中点")

        let run1Fast = replay("r4-run1-fast", entry: 4003, asset: 4103, load: 1_795_508_731)
        _ = since(run1Fast, at: 1_795_508_789.369)
        _ = since(run1Fast, at: 1_795_508_791.369)
        press(run1Fast, modified: 1_795_508_791)
        expectEqual(offset(since(run1Fast, at: 1_795_508_793.369), from: leftCue1), "+0.01",
                    "Serato 回放第一次: 等按播放时 2 秒一拍,日志没落盘也按库里按播放那一秒落在 ±0.5 秒内")

        // 第二次:载入 253,286.052 那一拍没开播;按播放日志 16:51:30.903254,库里写 290;292.212 读到开播。
        let pressed2 = 1_795_510_290.903254
        let run2 = replay("r4-run2", entry: 4004, asset: 4104, load: 1_795_510_253)
        _ = since(run2, at: 1_795_510_286.052)
        press(run2, modified: 1_795_510_290)
        logPress(run2, at: pressed2)
        expectEqual(offset(since(run2, at: 1_795_510_292.212), from: pressed2), "-0.10",
                    "Serato 回放第二次: 1 秒内读到开播,用日志那一行减固定滞后")

        // 两次读之间载入又按播放:第一次见到的这一条,把上一次读当成前一次读到它没开播。
        let between = replay("r4-between", entry: nil, asset: 4105, load: 1_795_510_501)
        expectEqual(since(between, at: 1_795_510_500) == nil, true, "Serato 回放: 台上还没有歌")
        exec(between, replayEntry(4005, asset: 4105, load: 1_795_510_501, file: between.file))
        press(between, modified: 1_795_510_508)
        logPress(between, at: 1_795_510_503.4)
        expectEqual(offset(since(between, at: 1_795_510_509), from: 1_795_510_503.4), "-0.10",
                    "Serato 回放: 两次读之间载入、按播放,读到时已是周期改写,仍认出日志那一行")

        // 第五轮真机第一次:载入 978,2 秒一拍;那一拍在 1021.5 取时刻、1022.001 才查库,按播放日志 18:43:41.742863 落在两者之间,
        // 库里写 1021;日志在下一拍 1031.310 之前落盘。Serato 离开 cue 点 1021.186(截图 OCR 拟合)。
        func pressedWhileReading(_ r: Replay, modified: Int64, at epoch: Double) -> Date {
            press(r, modified: modified)
            return Date(timeIntervalSince1970: epoch)
        }
        let pressed5 = 1_795_517_021.742863
        let run5 = replay("r5-run1", entry: 4006, asset: 4106, load: 1_795_516_978)
        _ = since(run5, at: 1_795_517_019.578)
        expectEqual(S.read(now: pressedWhileReading(run5, modified: 1_795_517_021, at: 1_795_517_021.5),
                           databasePath: run5.database, logPaths: { [run5.log] }) == nil, true,
                    "Serato 回放第五轮第一次: 时刻在查完库之后才取,查库时还没开播")
        _ = since(run5, at: 1_795_517_022.001)
        logPress(run5, at: pressed5)
        expectEqual(offset(since(run5, at: 1_795_517_031.310), from: pressed5), "-0.10",
                    "Serato 回放第五轮第一次: 按播放落在一拍取时刻与查库之间,日志落盘后仍认出那一行")
        expectEqual(offset(since(run5, at: 1_795_517_033.310), from: 1_795_517_021.186), "+0.46",
                    "Serato 回放第五轮第一次: 对离开 cue 点仍慢 0.46 秒(那一行晚 0.56 秒,减固定滞后 0.1 秒)")

        // 第五轮真机第三次:载入 492,按播放日志 18:51:35.196313,库里写 1495;1495.403 读到开播时日志还没落盘,下一拍 1501.664 用上它。
        // Serato 离开 cue 点 1494.796(截图 OCR 拟合)。
        let pressed7 = 1_795_517_495.196313
        let run7 = replay("r5-run3", entry: 4007, asset: 4107, load: 1_795_517_492)
        _ = since(run7, at: 1_795_517_493.051)
        press(run7, modified: 1_795_517_495)
        expectEqual(offset(since(run7, at: 1_795_517_495.403), from: pressed7), "+0.21",
                    "Serato 回放第五轮第三次: 日志没落盘,取前一次读到它与库里那一秒之间")
        logPress(run7, at: pressed7)
        expectEqual(offset(since(run7, at: 1_795_517_501.664), from: pressed7), "-0.10",
                    "Serato 回放第五轮第三次: 下一拍日志落盘,改用日志那一行减固定滞后")
        expectEqual(offset(since(run7, at: 1_795_517_503.664), from: 1_795_517_494.796), "+0.30",
                    "Serato 回放第五轮第三次: 对离开 cue 点仍慢 0.30 秒(那一行晚 0.40 秒,减固定滞后 0.1 秒)")

        // 固定滞后只取各次实测都够减的那一截:日志那一行晚离开 cue 点最少的一次是 0.177 秒(第三轮),再留 OCR 拟合的余量。
        expectEqual(SeratoTrackStart.pressLogLag > 0 && SeratoTrackStart.pressLogLag <= 0.177 - 0.05, true,
                    "Serato 按播放: 日志那一行的固定滞后不超过实测最小的那次减余量,多减了歌词早于出声(02 章决策 301)")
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

    // ---- Lite / Pro 两版:图标一律 Pro,名字一律「Serato DJ」 ----
    do {
        typealias E = SeratoEdition
        expectEqual([E(executable: "Serato DJ Pro"), E(executable: "Serato DJ Lite"), E(executable: "crashpad_handler"),
                     E(executable: "Serato DJ"), E(executable: nil)], [.pro, .lite, nil, nil, nil],
                    "Serato 两版: 按可执行文件名认,别的进程名、空的认不出")
        let lite = URL(fileURLWithPath: "/Applications/Serato DJ Lite.app")
        let pro = URL(fileURLWithPath: "/Applications/Serato DJ Pro.app")
        let proCopy = URL(fileURLWithPath: "/Volumes/X/Serato DJ Pro.app")
        let other = URL(fileURLWithPath: "/Applications/Other.app")
        let executables = [lite: "Serato DJ Lite", pro: "Serato DJ Pro", proCopy: "Serato DJ Pro", other: "Other"]
        let found = E.editions(of: [lite, pro, proCopy, other]) { executables[$0] }
        expectEqual(found, [.lite: lite, .pro: pro], "Serato 两版: 按可执行文件名分,同一版几份取先出现的,认不出的跳过")
        expectEqual([E.iconApplicationURL(installed: [.lite: lite, .pro: pro]), E.iconApplicationURL(installed: [.pro: pro]),
                     E.iconApplicationURL(installed: [.lite: lite]), E.iconApplicationURL(installed: [:])], [pro, pro, nil, nil],
                    "Serato 两版: 图标只取 Pro 的 .app;只装 Lite、都没装为 nil(用随包的 Pro 图,不拿 Lite 顶)")
        let bundle = PlaybackPlayer.seratoDJ.bundleIdentifier
        expectEqual([E.handles(iconKey: bundle), E.handles(iconKey: bundle + "#Serato DJ Lite"), E.handles(iconKey: "com.apple.Music"),
                     E.handles(iconKey: bundle + "x")], [true, false, false, false], "Serato 两版: 只管 Serato 本体的图标键,不再分版本")
    }

    // ---- 流媒体曲目:真机 Serato DJ Pro 5.1 放 Apple Music 时 asset / history_entry 的原样 ----
    do {
        typealias M = SeratoStreaming
        let stream = "streaming://apple_music/1178538974"
        let cover = "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/d9/25/1b/d9251b28-53dd-9518-79e4-98b941e51cf0/4712862000017.jpg/600x600bb.jpg"
        let specific = "{\"cover_id\":\"\(cover)\",\"is_video\":false,\"status\":0,\"is_available\":true}"
        expectEqual([M.isStreaming(stream), M.isStreaming("streaming://tidal/1"), M.isStreaming("Users/me/a://b.mp3"),
                     M.isStreaming("Users/me/a.mp3"), M.isStreaming("://x")], [true, true, false, false, false],
                    "Serato 流媒体: 带 scheme 的 portable_id 才算,路径中间的 :// 不算")
        expectEqual(M.track(stream), M.Track(service: "apple_music", id: "1178538974"), "Serato 流媒体: 拆出服务和曲目 id")
        expectEqual([M.appleMusicCatalogID(stream), M.appleMusicCatalogID("streaming://tidal/1178538974"),
                     M.appleMusicCatalogID("streaming://apple_music/abc"), M.appleMusicCatalogID("streaming://apple_music/-5"),
                     M.appleMusicCatalogID("streaming://apple_music/1/2")], [1_178_538_974, nil, nil, nil, nil],
                    "Serato 流媒体: 只有 Apple Music 的正整数 id 算目录曲目 id")
        expectEqual(M.coverURL(typeSpecificData: specific, portableID: stream)?.absoluteString, cover,
                    "Serato 流媒体: type_specific_data 里的 mzstatic 封面地址")
        expectEqual([M.coverURL(typeSpecificData: specific, portableID: "streaming://tidal/1"),
                     M.coverURL(typeSpecificData: "{\"cover_id\":\"\"}", portableID: stream),
                     M.coverURL(typeSpecificData: "{\"cover_id\":\"http://is1-ssl.mzstatic.com/a.jpg\"}", portableID: stream),
                     M.coverURL(typeSpecificData: "{\"cover_id\":\"https://mzstatic.com.example.net/a.jpg\"}", portableID: stream),
                     M.coverURL(typeSpecificData: "not json", portableID: stream)].map { $0 == nil },
                    [true, true, true, true, true], "Serato 流媒体: 别家、空串、非 https、不是 mzstatic 的主机、解不开的都不当封面")
        expectEqual(S.filePath(portableID: stream,
                               libraryDatabase: "/Users/me/Library/Application Support/Serato/Library/apple_music.sqlite"), nil,
                    "Serato 流媒体: 不拼成 /streaming://… 这种假文件路径")
        expectEqual(S.displayTitle(name: "", portableID: stream), "", "Serato 流媒体: 没歌名时不拿曲目 id 当歌名")

        let path = makeDatabase("stream.sqlite", ddl: seratoFixtureDDL + seratoAssetDDL, rows: [
            "INSERT INTO location (id, path) VALUES (4, NULL)",
            "INSERT INTO connection (location_id, database_uri) VALUES (4, '/Users/me/Library/Application Support/Serato/Library/apple_music.sqlite')",
            "INSERT INTO history_session (id, start_time, end_time) VALUES (8, \(t0 - 600), -1)",
            "INSERT INTO asset (id, external_id, location_id, portable_id, file_name, type, format, name, artist, album, length_ms, "
                + "third_party_type, dj_play_count, time_modified, type_specific_data) VALUES (12716, 0, 4, '\(stream)', '\(stream)', "
                + "'audio', 'streaming', '遇见', '蛋堡', '收敛水', 233000, 6, 0, \(t0 - 9000), '\(specific)')",
            "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, "
                + "location_id, portable_id, dj_play_count, asset_id) VALUES (25, 8, '1', '遇见', '蛋堡', '收敛水', 233000, "
                + "\(t0 - 100), -1, 1, 4, '\(stream)', 0, 12716)",
        ])
        expectEqual(M.readAsset(portableID: stream, databasePath: path),
                    M.Asset(title: "遇见", artist: "蛋堡", album: "收敛水", length: 233, coverURL: URL(string: cover)),
                    "Serato 流媒体: 按 portable_id 读出库里那一条(歌名、歌手、专辑、时长、封面地址)")
        expectEqual(M.readAsset(portableID: "streaming://apple_music/1", databasePath: path) == nil, true,
                    "Serato 流媒体: 库里没有这首为 nil")
        var handle: OpaquePointer?
        if sqlite3_open(path, &handle) == SQLITE_OK {
            sqlite3_exec(handle, "UPDATE asset SET dj_play_count = 1, format = '', time_modified = \(t0 - 87) WHERE id = 12716",
                         nil, nil, nil)
            sqlite3_close(handle)
        }
        let read = S.read(now: at, databasePath: path, logPaths: { [] }, metadataDirectory: dir.path, remote: { .unavailable })
        expectEqual([read?.title, read?.artist, read?.album], ["遇见", "蛋堡", "收敛水"], "Serato 流媒体: 历史库那份认得出这首")
        expectEqual(read?.duration, 233, "Serato 流媒体: 时长用库里的 length_ms")
        expectEqual(S.currentFilePath(artist: "蛋堡", title: "遇见"), nil, "Serato 流媒体: 历史库那份不交文件路径")
        expectEqual(S.currentAppleMusicCatalogID(artist: "蛋堡", title: "遇见"), 1_178_538_974,
                    "Serato 流媒体: 历史库那份记下 Apple 目录曲目 id")
        expectEqual(S.currentAppleMusicCatalogID(artist: "蛋堡", title: "别的歌"), nil, "Serato 流媒体: 别的歌不给目录 id")
    }

    // ---- 流媒体曲目按播放的时刻:真机 11-29 四首 Apple Music 流媒体的运行日志(北京时间)与库里的改写时刻 ----
    do {
        typealias T = SeratoTrackStart
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let stream = "streaming://apple_music/1178538974"
        let marker = "] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for "
        let parsed = T.metadataWrite(line: ("I20261129 13:48:37.073728 90731840 :0" + marker + stream)[...], timeZone: shanghai)
        expectEqual([parsed?.path, parsed.map { String(format: "%.6f", $0.at.timeIntervalSince1970) }],
                    [stream, "1795931317.073728"], "Serato 日志: 流媒体曲目写元数据那一行原样交 streaming:// 地址")
        expectEqual([
            "I20261129 13:48:26.041610 90731840 :0] [Library] CDeckManager::SetSongAsRecentlyPlayed(), Writing metadata for " + stream,
            "I20261129 13:48:37.073728 90731840 :0" + marker + "https://example.com/a.mp3",
            "I20261129 13:48:37.073728 90731840 :0" + marker + "streaming://apple_music",
            "I20261129 13:48:37.073728 90731840 :0" + marker + "file://",
        ].map { T.metadataWrite(line: $0[...], timeZone: shanghai) == nil }, [true, true, true, true],
                    "Serato 日志: 载入时的那种、别的 scheme、拆不出服务和 id、file:// 后面是空的都不认")

        // 四首:载入(start_time)、音频下完连写两行、分析完一行、按播放一行(《遇见》遥控推来的起播 13:48:37.045 前后、
        // 《We Are Never Ever…》15:26:13.166,按播放那一行都只晚约 30 毫秒)。前三首按播放之后才分析完(隔 2.0 / 0.95 / 6.0 秒),
        // 第四首载入 5 秒后就分析完、11 秒后才按播放;曲目 time_modified 记的是后写的那一行那一秒或晚一秒。
        func at(_ epoch: Double) -> Date { Date(timeIntervalSince1970: epoch) }
        struct Play { var stream: String; var load: Int64; var lines: [Double]; var press: Double; var analysed: Double; var modified: Int64 }
        let plays = [
            Play(stream: stream, load: 1_795_931_306, lines: [1_795_931_311.207500, 1_795_931_311.207631, 1_795_931_317.073728,
                                                             1_795_931_319.107654],
                 press: 1_795_931_317.073728, analysed: 1_795_931_319.107654, modified: 1_795_931_319),
            Play(stream: "streaming://apple_music/677031526", load: 1_795_932_645,
                 lines: [1_795_932_647.911415, 1_795_932_647.911578, 1_795_932_656.061067, 1_795_932_657.011432],
                 press: 1_795_932_656.061067, analysed: 1_795_932_657.011432, modified: 1_795_932_657),
            Play(stream: "streaming://apple_music/1448339516", load: 1_795_932_806,
                 lines: [1_795_932_811.424363, 1_795_932_811.424549, 1_795_932_816.991217, 1_795_932_823.007513],
                 press: 1_795_932_816.991217, analysed: 1_795_932_823.007513, modified: 1_795_932_824),
            Play(stream: "streaming://apple_music/1440935564", load: 1_795_937_154,
                 lines: [1_795_937_156.945392, 1_795_937_156.945521, 1_795_937_162.044900, 1_795_937_173.195370],
                 press: 1_795_937_173.195370, analysed: 1_795_937_162.044900, modified: 1_795_937_173),
        ]
        let allWrites = plays.flatMap { play in play.lines.map { (path: play.stream, at: at($0)) } }
        func pick(_ play: Play, unplayed: Date?) -> Date? {
            T.streamPressTime(writes: allWrites, stream: play.stream, loadTime: play.load, lastSeenUnplayed: unplayed,
                              firstSeenPlayed: at(max(play.press, play.analysed) + 0.5), modifiedAtPlay: play.modified)
        }
        expectEqual(plays.map { pick($0, unplayed: at($0.press - 1)) }, plays.map { at($0.press) },
                    "Serato 流媒体按播放: 看到翻转时四首都挑中按播放那一行(去掉下完那一对,先分析完的那行早于前一次读,取最早的)")
        expectEqual(plays.map { pick($0, unplayed: nil) }, plays.map { at(max($0.press, $0.analysed)) },
                    "Serato 流媒体按播放: 没看到翻转时取最晚的:先分析完的挑中按播放那一行,按播放后才分析完的晚到分析那一刻、不会早")
        let first = plays[0]
        expectEqual(T.pressTime(writes: allWrites, path: first.stream, loadTime: first.load, lastSeenUnplayed: at(first.press - 1),
                                firstSeenPlayed: at(1_795_931_322), modifiedAtPlay: first.modified), at(first.analysed),
                    "Serato 流媒体按播放: 本地文件那套取法看到翻转也挑成分析那行(晚 2 秒),所以流媒体另取")
        func press(_ lines: [Double], stream other: String? = nil, load: Int64? = nil, unplayed: Double? = 1_795_931_316.5,
                   played: Double = 1_795_931_322, modified: Int64?? = .none) -> Date? {
            T.streamPressTime(writes: lines.map { (path: first.stream, at: at($0)) }, stream: other ?? first.stream,
                              loadTime: load ?? first.load, lastSeenUnplayed: unplayed.map(at), firstSeenPlayed: at(played),
                              modifiedAtPlay: modified ?? first.modified)
        }
        expectEqual(press(Array(first.lines.prefix(3))), at(first.press), "Serato 流媒体按播放: 分析那行还没落盘也认得出")
        expectEqual(press(first.lines, unplayed: 1_795_931_311), at(first.press),
                    "Serato 流媒体按播放: 前一次读在音频下完之前,下完那一对不当按播放")
        expectEqual([press(Array(first.lines.prefix(2))), press(first.lines, stream: "streaming://apple_music/1"),
                     press(first.lines, modified: .some(nil)), press(first.lines, load: 1_795_931_318),
                     press(first.lines, played: 1_795_931_317), press(first.lines, modified: 1_795_931_340),
                     press(first.lines, modified: 1_795_931_316), press(first.lines, unplayed: 1_795_931_318.5)]
                        .map { $0.map { String(format: "%.3f", $0.timeIntervalSince1970) } },
                    [nil, nil, nil, "1795931319.108", nil, nil, nil, "1795931319.108"],
                    "Serato 流媒体按播放: 只有下完那一对、别的曲目、查不到曲目、早于载入、晚于读到开播、早于改写时刻 15 秒以上、"
                        + "晚于改写那一秒的都不认;载入或前一次读晚于按播放时只剩分析那行")
        expectEqual(T.streamPressLogLag >= 0 && T.streamPressLogLag <= 0.03, true,
                    "Serato 流媒体按播放: 那一行只比起播晚约 30 毫秒,往前挪不超过它,多挪了歌词早于出声(02 章决策 310)")

        // 读一次,两种退路:日志按真机写进 stream-DJ.INFO,库按每一拍的状态改。
        let log = dir.appendingPathComponent("stream-DJ.INFO").path
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = .current
        stamp.dateFormat = "yyyyMMdd HH:mm:ss"
        func logLines(_ play: Play, _ epochs: [Double]) -> String {
            epochs.map { epoch in
                let micros = Int((epoch - epoch.rounded(.down)) * 1_000_000 + 0.5)
                return "I" + stamp.string(from: at(epoch)) + "." + String(format: "%06ld", micros) + " 90731840 :0" + marker + play.stream + "\n"
            }.joined()
        }
        func database(_ name: String, _ play: Play, entry: Int, asset: Int, count: Int, modified: Int64) -> String {
            makeDatabase(name, ddl: seratoFixtureDDL + seratoAssetDDL, rows: [
                "INSERT INTO location (id, path) VALUES (4, NULL)",
                "INSERT INTO connection (location_id, database_uri) VALUES (4, '/Users/me/Library/Application Support/Serato/Library/apple_music.sqlite')",
                "INSERT INTO history_session (id, start_time, end_time) VALUES (8, \(play.load - 600), -1)",
                "INSERT INTO asset (id, external_id, location_id, portable_id, file_name, type, format, name, artist, album, length_ms, "
                    + "third_party_type, dj_play_count, time_modified) VALUES (\(asset), 0, 4, '\(play.stream)', '\(play.stream)', "
                    + "'audio', '', '曲', 'Lyrimuse测试 Serato', '专辑', 233000, 6, \(count), \(modified))",
                "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, "
                    + "location_id, portable_id, dj_play_count, asset_id) VALUES (\(entry), 8, '1', '曲', 'Lyrimuse测试 Serato', '专辑', "
                    + "233000, \(play.load), -1, 1, 4, '\(play.stream)', 0, \(asset))",
            ])
        }
        // 拔掉遥控后退回历史库(没看到翻转):《We Are Never Ever…》已放了 62 秒,日志里四行都在。
        let fourth = plays[3]
        FileManager.default.createFile(atPath: log, contents: Data(logLines(fourth, fourth.lines).utf8))
        let knocked = database("stream-knockout.sqlite", fourth, entry: 9028, asset: 26954, count: 1, modified: fourth.modified)
        let knockAt = 1_795_937_235.302
        var noted: [SeratoRemote.Fallback?] = []
        expectEqual(S.read(now: at(knockAt), databasePath: knocked, logPaths: { [log] }, metadataDirectory: dir.path,
                           remote: { .unavailable }, noteFallback: { noted.append($0) })
                        .map { String(format: "%+.2f", knockAt - ($0.elapsedTime ?? 0) - 1_795_937_173.166) }, "+0.03",
                    "Serato 流媒体退路(拔遥控): 开播时刻取按播放那一行,对遥控推来的起播晚约 30 毫秒(先分析完那行早 11 秒,不能取)")
        expectEqual(noted, [SeratoRemote.Fallback(paths: [fourth.stream], seenAt: at(knockAt))],
                    "Serato 流媒体退路(拔遥控): 报在放的那首记给遥控,连回来时作保")
        noted = []
        _ = S.read(now: at(knockAt), databasePath: "/nonexistent/master.sqlite", logPaths: { [] }, metadataDirectory: dir.path,
                   remote: { .unavailable }, noteFallback: { noted.append($0) })
        expectEqual(noted, [nil], "Serato 退路: 库读不到时清掉退路记录")
        var onDeck = SeratoRemote.Deck()
        (onDeck.title, onDeck.artist, onDeck.path, onDeck.valid) = ("曲", "Lyrimuse测试 Serato", "/m/曲.mp3", true)
        (onDeck.position, onDeck.rate, onDeck.positionAt, onDeck.playedSinceLoad) = (10, 1, at(knockAt), true)
        var pushedState = SeratoRemote.State()
        (pushedState.decks, pushedState.picked) = ([0: onDeck], 0)
        let pushed = SeratoRemote.snapshot(pushedState, now: at(knockAt), fileDuration: { _ in 200 }, fileAlbum: { _ in nil })?.snapshot
        var emptied: [Bool] = []
        for reading in [SeratoRemote.Reading.live(pushed, filePath: "/m/曲.mp3"), .unavailable, .live(nil, filePath: nil)] {
            _ = S.read(now: at(knockAt), databasePath: "/nonexistent/master.sqlite", logPaths: { [] }, metadataDirectory: dir.path,
                       remote: { reading }, noteFallback: { _ in })
            emptied.append(S.remoteReportedEmpty())
        }
        expectEqual(pushed != nil, true, "Serato 遥控卸歌: 造出遥控交出的台面")
        expectEqual(emptied, [false, false, true], "Serato 遥控卸歌: 遥控连着、报屏上没有台才记「遥控报没台」,交出台面、读退路时不记")
        // 一直读历史库(看到翻转):《踩.脚.踏.车》按播放档 2 秒一拍,按播放之前读到没开播;读到开播时分析那行也已落盘、
        // 曲目改写成分析那一秒。
        let second = plays[1]
        let flipLog = dir.appendingPathComponent("stream-flip-DJ.INFO").path
        FileManager.default.createFile(atPath: flipLog, contents: Data(logLines(second, Array(second.lines.prefix(2))).utf8))
        let flipped = database("stream-flip.sqlite", second, entry: 9026, asset: 22717, count: 0, modified: second.load)
        _ = S.read(now: at(1_795_932_655.5), databasePath: flipped, logPaths: { [flipLog] }, metadataDirectory: dir.path,
                   remote: { .unavailable })
        var handle: OpaquePointer?
        if sqlite3_open(flipped, &handle) == SQLITE_OK {
            sqlite3_exec(handle, "UPDATE asset SET dj_play_count = 1, time_modified = \(second.modified) WHERE id = 22717", nil, nil, nil)
            sqlite3_close(handle)
        }
        if let h = FileHandle(forWritingAtPath: flipLog) {
            h.seekToEndOfFile()
            h.write(Data(logLines(second, Array(second.lines.suffix(2))).utf8))
            try? h.close()
        }
        let flipAt = 1_795_932_658.0
        expectEqual(S.read(now: at(flipAt), databasePath: flipped, logPaths: { [flipLog] }, metadataDirectory: dir.path,
                           remote: { .unavailable })
                        .map { String(format: "%+.2f", flipAt - ($0.elapsedTime ?? 0) - second.press) }, "+0.00",
                    "Serato 流媒体退路(一直读库): 看到翻转,开播时刻取按播放那一行,不是之后分析完那行(晚 0.95 秒)")

        // 流媒体曲目的网格:`_Serato_/Metadata/AppleMusic/<目录 id>.xml` 的 <TempoMap>,真机 11-29《落幕》换下台时写的那份原文。
        let third = plays[2]
        let fallXML = """
            <SSLMetadata>
                <AnalysisFlags>AAAAAAAAAKE=
            </AnalysisFlags>
                <AutoGain>4.321273</AutoGain>
                <AutoGainAdj>0.000000</AutoGainAdj>
                <TempoMap>AgAAAUAoyqzUTA53AAAAAQAAAAAAAAAAQF9+vezdedA/0AAAAAAAAAEAAAAAAAAAAA==
            </TempoMap>
                <BPM>125.980000</BPM>
                <Key>Bm</Key>
                <PlayCount>1</PlayCount>
                <RecentlyPlayed>1</RecentlyPlayed>
                <BitRate>256000</BitRate>
                <SampleRate>44100.000000</SampleRate>
                <GaindB>0.000000</GaindB>
                <AlbumArt>
                    <Art filename="1448339516.jpg"/>
                </AlbumArt>
            </SSLMetadata>
            """
        expectEqual([T.tempoMapStart(metadataXML: fallXML),
                     T.tempoMapStart(metadataXML: "<SSLMetadata><BPM>98.000000</BPM></SSLMetadata>"),
                     T.tempoMapStart(metadataXML: "<TempoMap>@@@</TempoMap>"),
                     T.tempoMapStart(metadataXML: "<TempoMap>AQAAAAE=</TempoMap>")].map { $0.map { String(format: "%.3f", $0) } },
                    ["12.396", nil, nil, nil],
                    "Serato 流媒体网格: 分析结果里 TempoMap 解出第一拍 12.396 秒;没有这一项、解不开、格式不对为 nil")
        let metadata = dir.appendingPathComponent("stream-metadata")
        try? FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: metadata.appendingPathComponent("1448339516.xml").path, contents: Data(fallXML.utf8))
        expectEqual([T.streamGridStart(appleMusicID: 1_448_339_516, directory: metadata.path).start.map { String(format: "%.3f", $0) },
                     T.streamGridStart(appleMusicID: 1_440_935_564, directory: metadata.path).start.map { String(format: "%.3f", $0) }],
                    ["12.396", nil], "Serato 流媒体网格: 按目录 id 读那份 xml;还没换下台过(没有 xml)为 nil")
        expectEqual(T.streamGridStart(appleMusicID: 1_440_935_564, directory: metadata.path).stable, true,
                    "Serato 流媒体网格: 没有 xml 算读稳了(起播点按 0 记下)")
        // 分析过、换下台过的《落幕》再载入:播放头停在第一拍,退路位置从 12.396 秒起算(修前从 0 起,整段慢这么多)。
        let reloadLog = dir.appendingPathComponent("stream-reload-DJ.INFO").path
        FileManager.default.createFile(atPath: reloadLog, contents: Data(logLines(third, [third.press]).utf8))
        let reloaded = database("stream-reload.sqlite", third, entry: 9031, asset: 22718, count: 1, modified: 1_795_932_817)
        let reloadAt = 1_795_932_850.0
        expectEqual(S.read(now: at(reloadAt), databasePath: reloaded, logPaths: { [reloadLog] }, metadataDirectory: metadata.path,
                           remote: { .unavailable })
                        .map { String(format: "%.3f", ($0.elapsedTime ?? 0) - (reloadAt - third.press)) }, "12.396",
                    "Serato 流媒体退路: 起播点取分析结果里的第一拍(02 章决策 311)")
        func tempoMapXML(_ seconds: Double) -> String {
            let bytes: [UInt8] = [2, 0, 0, 1] + withUnsafeBytes(of: seconds.bitPattern.bigEndian, Array.init) + [UInt8](repeating: 0, count: 37)
            return "<SSLMetadata>\n    <TempoMap>" + Data(bytes).base64EncodedString() + "\n</TempoMap>\n</SSLMetadata>\n"
        }
        FileManager.default.createFile(atPath: metadata.appendingPathComponent("1178538974.xml").path, contents: Data(tempoMapXML(40).utf8))
        let longLog = dir.appendingPathComponent("stream-long-DJ.INFO").path
        FileManager.default.createFile(atPath: longLog, contents: Data(logLines(first, [first.press]).utf8))
        let longDB = database("stream-long.sqlite", first, entry: 9034, asset: 12717, count: 1, modified: 1_795_931_317)
        let longAt = 1_795_931_350.0
        expectEqual(S.read(now: at(longAt), databasePath: longDB, logPaths: { [longLog] }, metadataDirectory: metadata.path,
                           remote: { .unavailable })
                        .map { String(format: "%.3f", ($0.elapsedTime ?? 0) - (longAt - first.press)) }, "0.000",
                    "Serato 流媒体退路: 第一拍超过 30 秒(usableLoadPoint)不当起播点")

        // 遥控留下的开播锚点(02 章决策 311)。
        func remoteSnapshot(_ elapsed: Double, at epoch: Double, playing: Bool = true, rate: Double = 1) -> MediaControlSnapshot {
            MediaControlSnapshot.forReplay(title: "曲", artist: "Lyrimuse测试 Serato", album: "专辑", duration: 233,
                                           elapsedTime: elapsed, playing: playing, playbackRate: playing ? rate : 0,
                                           bundleIdentifier: S.bundleID, anchorElapsedTime: nil, capturedAt: at(epoch))
        }
        var anchors: [String: S.RemoteAnchor] = [:]
        S.noteRemoteAnchor(remoteSnapshot(10, at: 1_000), track: "streaming://apple_music/1", into: &anchors)
        expectEqual(anchors["streaming://apple_music/1"], S.RemoteAnchor(zero: at(990), seenAt: at(1_000)),
                    "Serato 遥控锚点: 1 倍速放着时按推来的位置倒推出位置 0 那一刻")
        S.noteRemoteAnchor(remoteSnapshot(10, at: 1_000), track: nil, into: &anchors)
        S.noteRemoteAnchor(nil, track: "streaming://apple_music/1", into: &anchors)
        expectEqual(anchors.count, 1, "Serato 遥控锚点: 没有台在屏上不动表")
        var local: [String: S.RemoteAnchor] = [:]
        S.noteRemoteAnchor(remoteSnapshot(10, at: 1_000), track: "/Users/me/Music/a.mp3", into: &local)
        expectEqual(local, ["/Users/me/Music/a.mp3": S.RemoteAnchor(zero: at(990), seenAt: at(1_000))],
                    "Serato 遥控锚点: 本地文件按推来的绝对路径记(02 章决策 314)")
        for (made, name) in [(remoteSnapshot(12, at: 1_002, playing: false), "停着"), (remoteSnapshot(12, at: 1_002, rate: 1.08), "变速")] {
            var table = anchors
            S.noteRemoteAnchor(made, track: "streaming://apple_music/1", into: &table)
            expectEqual(table.isEmpty, true, "Serato 遥控锚点: \(name)时去掉这首的(退路按 1 倍速外推,旧锚点也不再对)")
        }
        for n in 2...(S.remoteAnchorLimit + 1) {
            S.noteRemoteAnchor(remoteSnapshot(1, at: 1_000 + Double(n)), track: "streaming://apple_music/\(n)", into: &anchors)
        }
        expectEqual([anchors.count == S.remoteAnchorLimit, anchors["streaming://apple_music/1"] == nil], [true, true],
                    "Serato 遥控锚点: 表满了去掉最早读到的")
        func deck(_ stream: String, load: Int64, started: Bool = true) -> S.DeckEntry {
            S.DeckEntry(id: 1, deck: "1", title: "曲", artist: "A", album: "", length: 233, startTime: load, endTime: nil, played: true,
                        portableID: stream, loadPlayCount: 0, assetPlayCount: started ? 1 : 0)
        }
        let table = ["streaming://apple_music/7": S.RemoteAnchor(zero: at(990), seenAt: at(1_000))]
        expectEqual([S.remoteAnchor(for: deck("streaming://apple_music/7", load: 980), in: table),
                     S.remoteAnchor(for: deck("streaming://apple_music/7", load: 1_000), in: table),
                     S.remoteAnchor(for: deck("streaming://apple_music/7", load: 1_001), in: table),
                     S.remoteAnchor(for: deck("streaming://apple_music/7", load: 980, started: false), in: table),
                     S.remoteAnchor(for: deck("streaming://apple_music/8", load: 980), in: table)],
                    [at(990), at(990), nil, nil, nil],
                    "Serato 遥控锚点: 同一首、载入不晚于遥控最后读到它时沿用;遥控断开后又载入的、没开播的、别的曲目不沿用")
        let localTable = ["/Users/me/Music/Café.mp3": S.RemoteAnchor(zero: at(990), seenAt: at(1_000))]
        expectEqual([S.remoteAnchor(for: deck("Users/me/Music/Café.mp3", load: 980), in: localTable),
                     S.remoteAnchor(for: deck("Users/me/Music/Cafe\u{301}.mp3", load: 980), in: localTable),
                     S.remoteAnchor(for: deck("Users/me/Music/Café.mp3", load: 1_001), in: localTable),
                     S.remoteAnchor(for: deck("Users/me/Music/b.mp3", load: 980), in: localTable)],
                    [at(990), at(990), nil, nil],
                    "Serato 遥控锚点: 本地文件按库里那条的绝对路径查(组合形式不同也认);断开后又载入的、别的文件不沿用(02 章决策 314)")

        // 回放:《落幕》第一次载入(没分析过)、遥控连着按播放,6 秒后才分析完;放到 33 秒拔遥控。Lyrimuse 没读到过它没开播,
        // 日志只能取最晚那行 = 分析那行(晚 6.05 秒);沿用遥控的锚点后对得上。
        let fallLog = dir.appendingPathComponent("stream-anchor-DJ.INFO").path
        FileManager.default.createFile(atPath: fallLog, contents: Data(logLines(third, third.lines).utf8))
        let fallDB = database("stream-anchor.sqlite", third, entry: 9032, asset: 22719, count: 1, modified: third.modified)
        let remoteStart = third.press - 0.03
        for epoch in [remoteStart + 10, remoteStart + 20] {
            _ = S.read(now: at(epoch), databasePath: fallDB, logPaths: { [fallLog] }, metadataDirectory: dir.path,
                       remote: { .live(remoteSnapshot(epoch - remoteStart, at: epoch), filePath: nil, stream: third.stream) })
        }
        let anchorKnockAt = remoteStart + 33
        expectEqual(S.read(now: at(anchorKnockAt), databasePath: fallDB, logPaths: { [fallLog] }, metadataDirectory: dir.path,
                           remote: { .unavailable })
                        .map { String(format: "%+.2f", anchorKnockAt - ($0.elapsedTime ?? 0) - remoteStart) }, "+0.00",
                    "Serato 流媒体退路(拔遥控): 按播放后才分析完的那首沿用遥控的开播锚点,不取分析那行(晚 6.05 秒)")
        // 回放(11-30 真机,本地文件探针 A):载入 10:51:10,遥控连着按播放(日志那行 25.627),放到 14 秒拔遥控,
        // 39.999 退回历史库时曲目 time_modified 已被周期改写成 39。没看到翻转,日志那行跟库里那一秒对不上不认,
        // 修前按 39 + 0.5 起算、慢 13.8 秒;沿用遥控的锚点后对得上。
        let probe = "Users/me/Music/Lyrimuse测试/Serato/serato-probe-A.mp3"
        let probeLoad: Int64 = 1_796_007_070, probePress = 1_796_007_085.627480, probeStart = 1_796_007_085.68
        let probeLog = dir.appendingPathComponent("local-anchor-DJ.INFO").path
        FileManager.default.createFile(atPath: probeLog, contents: Data(logLines(Play(stream: "file:///" + probe, load: probeLoad,
            lines: [probePress], press: probePress, analysed: probePress, modified: 1_796_007_085), [probePress]).utf8))
        let probeDB = makeDatabase("local-anchor.sqlite", ddl: seratoFixtureDDL + seratoAssetDDL, rows: [
            "INSERT INTO location (id, path) VALUES (2, NULL)",
            "INSERT INTO history_session (id, start_time, end_time) VALUES (8, \(probeLoad - 600), -1)",
            "INSERT INTO asset (id, external_id, location_id, dj_play_count, time_modified) VALUES (9041, 0, 2, 3, 1796007099)",
            "INSERT INTO history_entry (id, session_id, deck, name, artist, album, length_ms, start_time, end_time, played, location_id, "
                + "portable_id, dj_play_count, asset_id) VALUES (9040, 8, '1', 'Serato探针 A', 'Lyrimuse测试 Serato', '', 240039, "
                + "\(probeLoad), -1, 1, 2, '\(probe)', 2, 9041)",
        ])
        for epoch in [probeStart + 5, probeStart + 14] {
            _ = S.read(now: at(epoch), databasePath: probeDB, logPaths: { [probeLog] }, metadataDirectory: dir.path,
                       remote: { .live(remoteSnapshot(epoch - probeStart, at: epoch), filePath: "/" + probe, stream: nil) })
        }
        let probeKnockAt = 1_796_007_099.999
        expectEqual(S.read(now: at(probeKnockAt), databasePath: probeDB, logPaths: { [probeLog] }, metadataDirectory: dir.path,
                           remote: { .unavailable })
                        .map { String(format: "%+.2f", probeKnockAt - ($0.elapsedTime ?? 0) - probeStart) }, "+0.00",
                    "Serato 本地文件退路(拔遥控): 库里那一秒已被周期改写时沿用遥控的开播锚点,不按改写那一秒起算(修前慢 13.8 秒,02 章决策 314)")
        // 《We Are Never Ever…》分析过再载入:播放头停在第一拍 5.83 秒,遥控推来的位置含它;拔遥控后整段对得上(修前慢 5.86 秒)。
        let cueDB = database("stream-anchor-cue.sqlite", fourth, entry: 9033, asset: 26955, count: 1, modified: fourth.modified)
        let cueStart = 1_795_937_173.166, cue = 5.83
        FileManager.default.createFile(atPath: metadata.appendingPathComponent("1440935564.xml").path, contents: Data(tempoMapXML(cue).utf8))
        _ = S.read(now: at(cueStart + 20), databasePath: cueDB, logPaths: { [log] }, metadataDirectory: metadata.path,
                   remote: { .live(remoteSnapshot(cue + 20, at: cueStart + 20), filePath: nil, stream: fourth.stream) })
        let cueKnockAt = cueStart + 62
        expectEqual(S.read(now: at(cueKnockAt), databasePath: cueDB, logPaths: { [log] }, metadataDirectory: metadata.path,
                           remote: { .unavailable }).map { String(format: "%.2f", $0.elapsedTime ?? 0) }, String(format: "%.2f", cue + 62),
                    "Serato 流媒体退路(拔遥控): 沿用遥控锚点时位置含载入时的第一拍(不再另加起播点)")
        // 遥控最后读到它停着:锚点去掉,退回日志那一行。
        _ = S.read(now: at(cueStart + 63), databasePath: cueDB, logPaths: { [log] }, metadataDirectory: metadata.path,
                   remote: { .live(remoteSnapshot(cue + 63, at: cueStart + 63, playing: false), filePath: nil, stream: fourth.stream) })
        expectEqual(S.read(now: at(cueStart + 70), databasePath: cueDB, logPaths: { [log] }, metadataDirectory: metadata.path,
                           remote: { .unavailable })
                        .map { String(format: "%+.2f", cueStart + 70 - (($0.elapsedTime ?? 0) - cue) - cueStart) },
                    "+0.03", "Serato 流媒体退路: 遥控最后读到停着时不沿用锚点,按日志那一行加 xml 里的第一拍")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = code("LyrimuseCore/Local/MediaControlClient.swift")
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
        let seratoCode = code("LyrimuseCore/Local/SeratoPlayerInfo.swift")
        let readBody = seratoCode.range(of: "public static func read(")
            .map { sourceBody("-> MediaControlSnapshot? {", in: seratoCode[$0.lowerBound...]) } ?? ""
        expectEqual(sourceHas(readBody, "let seen = noteSightings(decks, now: readAt, writes: writes, database: databasePath)")
                        && sourceHas(readBody, "guard let picked = pick(seen, now: readAt)")
                        && sourceHas(readBody, "since: anchored ?? picked.since")
                        && !sourceHas(readBody, "remoteAnchor(for: seen.entry"),
                    true, "Serato 契约: 按库里的开播时刻选台,遥控锚点只换选中那首的起点,不拿去比哪台在放")
        expectEqual(sourceHas(source, "static let idle: TimeInterval = 10") && S.flipObservationWindow >= 10 * 1.1, true,
                    "Serato 上台: 翻转观察窗口盖住空闲档轮询(10 秒加余量),空闲时第一首也取得到中点")
        let cadence = sourceBody("private var desiredPollInterval: TimeInterval {", in: source)
        expectEqual(sourceHas(cadence, "if SeratoPlayerInfo.watchingForPress() { return PollInterval.playing }")
                        && sourceHas(source, "static let playing: TimeInterval = 2")
                        && 2 * 1.1 + 1 < S.assetRewriteInterval,
                    true, "Serato 契约: 有一台在等按播放时按播放档轮询,两次读(加 10% 余量和取整的 1 秒)夹不进一个周期改写")
        let body = sourceBody("private static func preferringSerato(", in: client)
        expectEqual(sourceHas(body, "if !asked, SeratoPlayerInfo.isRunning() {\nlet reading = SeratoPlayerInfo.read()")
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
        let coordinator = code("lyrimuse/PlaybackCoordinator.swift")
        expectEqual(sourceHas(sourceBody("var resolvedPlayerIcon: NSImage? {", in: coordinator),
                              "AppIconResolver.icon(forBundleID: BrowserPositionProbe.probeTargetBundleID(forReported: id) ?? id)")
                        && !sourceHas(sourceBody("var resolvedPlayerDisplayName: String? {", in: coordinator), "seratoDJ")
                        && !sourceHas(code("LyrimuseCore/Local/SeratoRemote.swift"), "SeratoEdition("),
                    true, "Serato 两版契约: 在放时的图标、名字不按在放的版本分")
        expectEqual(sourceHas(code("lyrimuse/UI/NotchEarExtras.swift"),
                              "return LocalPlaybackSource.shared.lastResolvedBundleID\n}"),
                    true, "Serato 两版契约: 灵动岛左耳的位图缓存按 bundle id,不分版本")
        expectEqual(sourceHas(sourceBody("nonisolated static func loadInstalledIcon(bundleID: String) -> NSImage? {",
                                         in: code("lyrimuse/Settings/AppIconResolver.swift")),
                              "if SeratoEdition.handles(iconKey: bundleID) {\nguard let pro = SeratoEdition.iconApplicationURL(installed: SeratoEdition.installedApplications()) else {\nreturn PlaybackPlayer.seratoDJ.bundledIconResourceName.flatMap(loadBundledIcon(named:))"),
                    true, "Serato 两版契约: 取图标只认 Pro 的 .app,没装 Pro 用随包的 Pro 图")
        let meta = code("lyrimuse/Settings/PlaybackPlayerMeta+Generated.swift")
        expectEqual(sourceHas(meta, "case .seratoDJ: return \"Serato DJ\"\n") && sourceHas(meta, "case .seratoDJ: return \"SeratoDJIcon\""), true,
                    "Serato 两版契约: 显示名是不带 Pro / Lite 的「Serato DJ」,随包图是 SeratoDJIcon")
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
