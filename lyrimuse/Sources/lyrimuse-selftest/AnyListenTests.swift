import Foundation
import LyrimuseCore

private typealias C = MusicPlaybackController
private typealias K = AnyListenControls
private typealias LPS = LocalPlaybackSource
private typealias P = AnyListenPlayerInfo
private typealias R = AnyListenPlayerInfo.QueueRow
private typealias Route = MusicPlaybackController.ControlRoute
private typealias W = AnyListenControls.ScreenWindow

private typealias AnyListenLookupCase = (same: Bool, dur: Bool, found: Bool, stamp: Bool, since: Double, want: Bool, name: String)

/// any-listen:config.json 的播放顺序、音量、速度 / 队列里认出当前这首(队列行没解析、列表行解析过)/ 本机文件 / 「我喜欢」/
/// 网页播放条上认键的判据 / 能力与失焦控制通路 / 接线契约。
@MainActor
func runAnyListenTests() {
    let al = PlaybackPlayer.anyListen.bundleIdentifier

    // ---- config.json ----
    do {
        func config(_ setting: String) -> Data { Data("{\"version\":\"1\",\"setting\":{\(setting)}}".utf8) }
        let full = P.settings(in: config("\"player.togglePlayMethod\":\"singleLoop\",\"player.volume\":0.22,"
                                         + "\"player.isMute\":false,\"player.playbackRate\":1.5"))
        expectEqual(full, P.Settings(mode: .repeatOne, volume: 22, muted: false, rate: 1.5), "any-listen 设置: 单曲循环、音量 22、1.5 倍")
        for (raw, mode) in [("listLoop", C.MusicPlaybackMode.repeatAll), ("random", .shuffle), ("list", .list), ("singleLoop", .repeatOne)] {
            expectEqual(P.mode(playMethod: raw), mode, "any-listen 播放顺序: \(raw)")
            expectEqual(P.playMethod(for: mode), raw, "any-listen 播放顺序: 写回 \(raw)")
        }
        expectEqual(P.mode(playMethod: "none"), .list, "any-listen 播放顺序: 禁用歌曲切换按列表算(不随机、不循环)")
        expectEqual(P.mode(playMethod: "shuffle"), nil, "any-listen 播放顺序: 认不出的值不猜")
        let muted = P.settings(in: config("\"player.volume\":1,\"player.isMute\":true"))
        expectEqual([muted?.volume, muted?.effectiveVolume], [100, 0], "any-listen 音量: 静音时显示 0、原值留着")
        expectEqual(P.settings(in: config("\"player.volume\":1.7,\"player.playbackRate\":0"))
                        .map { [$0.volume ?? -1, $0.rate == nil ? 1 : 0] }, [100, 1], "any-listen 设置: 音量夹到 100、速度 0 不算")
        expectEqual(P.settings(in: config(""))?.mode, nil, "any-listen 设置: 没有这几项为 nil")
        expectEqual(P.settings(in: Data("not json".utf8)), nil, "any-listen 设置: 不是 JSON 为 nil")
        expectEqual(P.modeOptions, .all, "any-listen 播放顺序: 随机、列表循环、单曲循环都能切")
    }

    // ---- 队列里认出当前这首 ----
    do {
        let rows = [
            R(itemID: "a", name: "AL Click A", singer: "Lyrimuse测试 any-listen"),
            R(itemID: "b", name: "01 歌名文件", singer: "", listName: "真歌名", listSinger: "甲、乙"),
            R(itemID: "c", name: "AL Click A", singer: "别人"),
            R(itemID: "d", name: "合唱", singer: "甲/丙"),
            R(itemID: "e", name: "合唱", singer: "甲/乙"),
        ]
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "AL Click A", artist: "Lyrimuse测试 any-listen"), 0,
                    "any-listen 认当前: 歌名歌手整串对上")
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "真歌名", artist: "甲、乙"), 1,
                    "any-listen 认当前: 队列行还是文件名、歌手空时按它所在列表那一行(解析过的)认")
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "01 歌名文件", artist: ""), 1,
                    "any-listen 认当前: 没解析的报文件名、歌手空,按队列行认")
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "合唱", artist: "甲/乙"), 4, "any-listen 认当前: 整串对上的优先于只对上一位")
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "合唱", artist: "乙"), 4, "any-listen 认当前: 只报一位歌手,对上一位就算")
        expectEqual(P.currentIndex(rows: rows, hint: 3, title: "合唱", artist: "甲"), 3, "any-listen 认当前: 同一档里 play_info 那一条优先")
        expectEqual(P.currentIndex(rows: rows, hint: 2, title: "AL Click A", artist: "Lyrimuse测试 any-listen"), 0,
                    "any-listen 认当前: play_info 指的那条歌手对不上,不认它")
        expectEqual(P.currentIndex(rows: rows, hint: 99, title: "合唱", artist: "丙"), 3, "any-listen 认当前: play_info 越界当没有")
        expectEqual(P.currentIndex(rows: rows, hint: nil, title: "合唱", artist: "丁"), nil, "any-listen 认当前: 歌名对上、歌手一位都不对不算")
        expectEqual(P.currentIndex(rows: rows, hint: 0, title: "", artist: "Lyrimuse测试 any-listen"), nil, "any-listen 认当前: 没有歌名不认")
        let twins = [R(itemID: "p", name: "上一首", singer: "丙"), R(itemID: "x", name: "Intro", singer: "甲"),
                     R(itemID: "y", name: "Intro", singer: "乙"), R(itemID: "z", name: "Outro", singer: "甲")]
        expectEqual([P.currentIndex(rows: twins, hint: 0, title: "Intro", artist: ""), P.currentIndex(rows: twins, hint: 2, title: "Intro", artist: ""),
                     P.currentIndex(rows: twins, hint: 0, title: "Outro", artist: ""), P.currentIndex(rows: twins, hint: 0, title: "Intro", artist: "乙")],
                    [nil, 2, 3, 2],
                    "any-listen 认当前: 报空歌手只比歌名时,同名两条、提示指着上一首认不出;提示指着其中一条、同名只有一条才认(同引擎)")
    }

    // ---- 本机文件、库、「我喜欢」(临时库,路径带空格和 #) ----
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse selftest #anylisten-\(UUID().uuidString)")
    _ = FileIO.createDirectory(dir)
    defer { _ = FileIO.remove(dir) }
    do {
        let file = dir.appendingPathComponent("AL Click B.flac")
        let strm = dir.appendingPathComponent("电台.strm")
        _ = FileIO.write("x", to: file)
        _ = FileIO.write("http://example.com/a.mp3", to: strm)
        func meta(_ path: String) -> String { "{\"filePath\":\"\(path)\",\"albumName\":\"\"}" }
        expectEqual(P.localFilePath(isLocal: true, meta: meta(file.path)), file.path, "any-listen 本机文件: 绝对路径、文件在")
        expectEqual(P.localFilePath(isLocal: false, meta: meta(file.path)), nil, "any-listen 本机文件: 在线歌曲不算")
        expectEqual(P.localFilePath(isLocal: true, meta: meta(strm.path)), nil, "any-listen 本机文件: .strm 里写的是网络地址,不算")
        expectEqual(P.localFilePath(isLocal: true, meta: meta("AL Click B.flac")), nil, "any-listen 本机文件: 相对路径不算")
        expectEqual(P.localFilePath(isLocal: true, meta: meta(dir.appendingPathComponent("没有.flac").path)), nil,
                    "any-listen 本机文件: 这台机器上没有的不算")
        expectEqual(P.localFilePath(isLocal: true, meta: meta(dir.path)), nil, "any-listen 本机文件: 目录不算")

        let db = dir.appendingPathComponent("anylisten.data.db").path
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let sql = """
            CREATE TABLE my_list_music_info (id TEXT NOT NULL, list_id TEXT NOT NULL, name TEXT NOT NULL, singer TEXT NOT NULL,
              interval TEXT, is_local INTEGER NOT NULL, meta TEXT NOT NULL, UNIQUE(id, list_id) ON CONFLICT REPLACE);
            CREATE TABLE play_list_music_info (item_id string NOT NULL, position INTEGER NOT NULL, played INTEGER NOT NULL,
              play_later INTEGER NOT NULL, source INTEGER NOT NULL, id TEXT NOT NULL, list_id TEXT NOT NULL, name TEXT NOT NULL,
              singer TEXT NOT NULL, interval TEXT, is_local INTEGER NOT NULL, meta TEXT NOT NULL, UNIQUE(item_id));
            CREATE TABLE metadata (field_name TEXT NOT NULL, field_value TEXT, UNIQUE(field_name) ON CONFLICT REPLACE);
            INSERT INTO play_list_music_info VALUES ('i1', 0, 0, 0, 0, 'online-1', 'default', 'Song', 'Artist', '03:00', 0, '{}');
            INSERT INTO play_list_music_info VALUES ('i2', 1, 0, 0, 0, \(q(file.path)), 'default', 'AL Click B', '', '00:40', 1, \(q(meta(file.path))));
            INSERT INTO my_list_music_info VALUES (\(q(file.path)), 'default', '真歌名', 'Lyrimuse测试', '00:40', 1, \(q(meta(file.path))));
            INSERT INTO my_list_music_info VALUES ('online-1', 'love', 'Song', 'Artist', '03:00', 0, '{}');
            INSERT INTO metadata VALUES ('play_info', '{"index":1,"time":0}');
            """
        let made = ProcessRunner.run("/usr/bin/sqlite3", ["-init", "/dev/null", "-batch", db, sql], timeout: 5)?.succeeded == true
        expectEqual(made, true, "any-listen 库: 造临时库")
        let local = P.lookup(title: "真歌名", artist: "Lyrimuse测试", databasePath: db)
        expectEqual(local, P.Entry(id: file.path, path: file.path, loved: false),
                    "any-listen 库: 解析过的歌名认出队列里那一条,带本机文件、不在我喜欢")
        expectEqual(P.lookup(title: "Song", artist: "Artist", databasePath: db), P.Entry(id: "online-1", path: nil, loved: true),
                    "any-listen 库: 在线歌曲没有文件、在我喜欢")
        expectEqual(P.lookup(title: "不在队列", artist: "", databasePath: db), nil, "any-listen 库: 队列里没有为 nil")
        expectEqual(P.lookup(title: "Song", artist: "Artist", databasePath: db + "-none"), nil, "any-listen 库: 库不在为 nil")
        expectEqual(P.isLoved(id: "online-1", databasePath: db), true, "any-listen 我喜欢: 在")
        expectEqual(P.isLoved(id: file.path, databasePath: db), false, "any-listen 我喜欢: 不在")

        // 每拍记下这一首:换了一首查一次,写播放状态按换过之后的歌名歌手取文件。
        let snap = MediaControlSnapshot.forReplay(title: "真歌名", artist: "Lyrimuse测试", duration: 40, elapsedTime: 1, playing: true,
                                                  bundleIdentifier: al, anchorElapsedTime: 1)
        P.note(snap, databasePath: db, preparesTree: false)
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试", title: "真歌名"), file.path, "any-listen 当前文件: 记下认出的本机文件")
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试", title: "别的歌"), nil, "any-listen 当前文件: 不是这一首不给")
        expectEqual(P.readFavorited(databasePath: db), false, "any-listen 我喜欢: 按记下的那首查")
        let other = MediaControlSnapshot.forReplay(title: "Song", artist: "Artist", duration: 180, elapsedTime: 1, playing: true,
                                                   bundleIdentifier: PlaybackPlayer.kugou.bundleIdentifier, anchorElapsedTime: 1)
        P.note(other, databasePath: db, preparesTree: false)
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试", title: "真歌名"), file.path, "any-listen 当前文件: 别的播放器的快照不动它")
        P.note(MediaControlSnapshot.forReplay(title: "Song", artist: "Artist", duration: 180, elapsedTime: 1, playing: true,
                                              bundleIdentifier: al, anchorElapsedTime: 1), databasePath: db, preparesTree: false)
        expectEqual([P.currentFilePath(artist: "Artist", title: "Song") == nil, P.readFavorited(databasePath: db) == true], [true, true],
                    "any-listen 当前文件: 换成在线歌曲没有文件、我喜欢按新那首")

        // 本机文件报空歌手(0.10.1 只认多值歌手栏):换上文件标签里的歌手(02 章决策 328)。
        let tagged = LocalAudioFileTags(title: "AL Click B", artist: "Lyrimuse测试 甲", album: "", duration: 40)
        expectEqual(P.fileArtist(reportedArtist: "", path: file.path, readTags: { _ in tagged }), "Lyrimuse测试 甲",
                    "any-listen 补歌手: 报空、放本机文件,用标签里的")
        expectEqual(P.fileArtist(reportedArtist: "它报的", path: file.path, readTags: { _ in tagged }), nil,
                    "any-listen 补歌手: 它报了歌手不动")
        expectEqual(P.fileArtist(reportedArtist: "", path: nil, readTags: { _ in tagged }), nil, "any-listen 补歌手: 不是本机文件不补")
        expectEqual(P.fileArtist(reportedArtist: "", path: file.path,
                                 readTags: { _ in LocalAudioFileTags(title: "AL Click B", artist: " ", album: "", duration: 40) }), nil,
                    "any-listen 补歌手: 标签里也没写不补")
        expectEqual(P.fileArtist(reportedArtist: "", path: file.path,
                                 readTags: { _ in LocalAudioFileTags(title: "", artist: "只有歌手", album: "", duration: 40) }), "只有歌手",
                    "any-listen 补歌手: 标签没写歌名时直接取歌手那一栏")
        let blank = MediaControlSnapshot.forReplay(title: "AL Click B", artist: "", duration: 40, elapsedTime: 1, playing: true,
                                                   bundleIdentifier: al, anchorElapsedTime: 1)
        P.note(blank, databasePath: db, preparesTree: false, readTags: { _ in tagged })
        expectEqual(P.withFileArtist(blank)?.artist, "Lyrimuse测试 甲", "any-listen 补歌手: 这一份换上标签里的歌手")
        expectEqual(P.withFileArtist(blank)?.anchorElapsedTime, 1, "any-listen 补歌手: 别的字段原样")
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试 甲", title: "AL Click B"), file.path,
                    "any-listen 补歌手: 按补上的歌手也认得出当前文件(写播放状态 local_file)")
        expectEqual(P.currentFilePath(artist: "", title: "AL Click B"), file.path, "any-listen 补歌手: 按它报的空歌手照样认得出")
        let longer = MediaControlSnapshot.forReplay(title: "AL Click B", artist: "", duration: 90, elapsedTime: 1, playing: true,
                                                    bundleIdentifier: al, anchorElapsedTime: 1)
        expectEqual(P.withFileArtist(longer)?.artist, "", "any-listen 补歌手: 时长不同不是记下的那首,不补")
        let reported = MediaControlSnapshot.forReplay(title: "AL Click B", artist: "它报的", duration: 40, elapsedTime: 1, playing: true,
                                                      bundleIdentifier: al, anchorElapsedTime: 1)
        expectEqual(P.withFileArtist(reported)?.artist, "它报的", "any-listen 补歌手: 报了歌手的不动")

        // 速度:同洛雪那一套,存盘晚 0.5 秒。
        let config = dir.appendingPathComponent("config.json")
        let t0 = Date(timeIntervalSince1970: 1_796_200_000)
        _ = FileIO.write("{\"setting\":{\"player.playbackRate\":1.5,\"player.togglePlayMethod\":\"random\"}}", to: config)
        try? FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: config.path)
        let rate = LXMusicPlaybackRate(configURL: config, saveDelay: LXMusicPlaybackRate.anyListenSaveDelaySecs)
        expectEqual(rate.current(), LXMusicPlaybackRate.Setting(rate: 1.5, changedAt: t0.addingTimeInterval(-0.5)),
                    "any-listen 速度: 1.5 倍,改的时刻是文件修改时间往前 0.5 秒")
        expectEqual(P.currentSettings(configURL: config)?.mode, .shuffle, "any-listen 设置: 按文件读")
    }

    // ---- 网页播放条上认键 ----
    do {
        let bar = ["", "上一曲", "暂停", "下一曲", "00:09 / 01:00"]
        expectEqual(K.transportStart(labels: bar, inList: bar.map { _ in false }), 1, "any-listen 播放条: 上一曲、暂停、下一曲挨着")
        expectEqual(K.transportStart(labels: ["Previous song", "Play", "Next song"], inList: [false, false, false]), 0,
                    "any-listen 播放条: 英文界面")
        let hotkeys = ["播放", "暂停", "播放切换", "下一曲", "上一曲", "收藏该歌曲"]
        expectEqual(K.transportStart(labels: hotkeys, inList: hotkeys.map { _ in true }), nil,
                    "any-listen 播放条: 设置页快捷键列表(排法不同、列表项)不认")
        expectEqual(K.transportStart(labels: ["上一曲", "暂停", "下一曲"], inList: [true, true, true]), nil,
                    "any-listen 播放条: 列表项排成这样也不认")
        expectEqual(K.transportStart(labels: ["上一曲", "下一曲"], inList: [false, false]), nil, "any-listen 播放条: 不够三颗")
        expectEqual(K.transportStart(labels: ["上一曲", "暂停", "列表循环"], inList: [false, false, false]), nil,
                    "any-listen 播放条: 第三颗不是下一曲不认")
        for (command, offset) in [(PlaybackMenuControl.Command.previousTrack, 0), (.playPause, 1), (.nextTrack, 2)] {
            expectEqual(K.offset(of: command), offset, "any-listen 播放条: \(command.rawValue) 按第 \(offset) 颗")
        }
        for (label, value) in [("收藏歌曲", false), ("取消收藏", true), ("加入最愛", false), ("從最愛移出", true),
                               ("Favorite songs", false), ("Cancel favorites", true)] {
            expectEqual(K.favorited(heartLabel: label), value, "any-listen 收藏键: \(label)")
        }
        expectEqual(K.favorited(heartLabel: "收藏该歌曲"), nil, "any-listen 收藏键: 快捷键列表里那一项不认")
        for (label, method) in [("列表循环", "listLoop"), ("清單隨機", "random"), ("Play sequentially", "list"), ("單曲循環", "singleLoop"),
                                ("禁用歌曲切换", "none")] {
            expectEqual(K.playMethod(label: label), method, "any-listen 播放顺序键: \(label)")
        }
        expectEqual(K.playMethod(label: "当前音量：20%"), nil, "any-listen 播放顺序键: 别的键不认")
        let mine = W(pid: 7, bounds: CGRect(x: 178, y: 114, width: 1114, height: 728))
        let full = W(pid: 3, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956))
        let half = W(pid: 3, bounds: CGRect(x: 0, y: 0, width: 700, height: 956))
        let menuStrip = W(pid: 7, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33))
        expectEqual(K.mainWindowCovered(pid: 7, windows: [full, menuStrip, mine]), true, "any-listen 窗口: 前面一扇别家窗口整个盖住")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [half, mine]), false, "any-listen 窗口: 只盖住一半不算")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [mine, full]), false, "any-listen 窗口: 盖住它的那扇在它后面不算")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [full, menuStrip]), true, "any-listen 窗口: 找不到它的主窗口按盖住算")
    }

    // ---- 能力与失焦控制通路 ----
    do {
        expectEqual([C.supportsExtendedControls(.anyListen), C.supportsRepeatOne(.anyListen), C.supportsFavorite(.anyListen),
                     C.favoriteSettlesAfterTrackChange(.anyListen)], [true, true, true, true],
                    "any-listen 能力: 播放顺序、单曲循环、喜欢;收藏按的是播放条上此刻那首,换歌后推迟读写")
        expectEqual(PlaybackMenuControl.players.contains(.anyListen), true, "any-listen 失焦: 按网页播放条上的键")
        for command in [PlaybackMenuControl.Command.playPause, .nextTrack, .previousTrack] {
            expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                       directQueryFallback: .anyListen, mediaControlCommand: command.rawValue),
                        Route.menuAccessibility(.anyListen, command), "any-listen 失焦: \(command.rawValue) 按播放条上的键")
            expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, directQueryFallback: .anyListen,
                                       mediaControlCommand: command.rawValue),
                        Route.mediaControl, "any-listen 焦点正常: 照旧走系统那一路")
        }
        expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                   directQueryFallback: .anyListen, mediaControlCommand: "seek"),
                    Route.withheld, "any-listen 失焦: 跳转没有通路")
        expectEqual(PlaybackMenuControl.command(forMenuTitle: "播放", player: .anyListen), nil, "any-listen 失焦: 不翻菜单栏")
        expectEqual(NotchSoundQuality.localFilePlayers.contains(al), true, "any-listen 灵动岛: 放本机文件显示文件格式")
    }

    // ---- 接线契约 ----
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ path: String) -> String {
            (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let client = src("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(client, "AnyListenPlayerInfo.note(fixed)\n        LXMusicPlaybackRate.refresh(forBundleID: fixed?.bundleIdentifier)\n"
                              + "        if AnyListenPlayerInfo.awaitingFileArtist(fixed) {\n            setSnapshotFailure(.targetLoading)")
                    && sourceHas(client, "return (nil, nil)\n        }\n        let snapshot = AnyListenPlayerInfo.withFileArtist(fixed)"), true,
                    "any-listen 接线: 每拍的快照经过它认队列,开播后还没认出的那几拍按在加载不交,报空歌手的换上文件标签里的")
        let environment = src("LyrimuseCore/Local/PlaybackPositionEnvironment.swift")
        let live = sourceBody("public static var live: PlaybackPositionEnvironment {", in: environment)
        expectEqual(!live.isEmpty && !sourceHas(live, "currentSettings(") && !sourceHas(live, "PlaybackRate.shared.current()")
                    && !sourceHas(live, "PlaybackRate.anyListen.current()")
                    && sourceHas(live, "anyListenPlayMode: { AnyListenPlayerInfo.cachedSettings()?.mode }")
                    && sourceHas(live, "anyListenPlaybackRate: { LXMusicPlaybackRate.anyListen.cached() }"), true,
                    "主线程不读盘: 位置状态机的倍速、播放顺序只取读快照的后台线程记下的")
        expectEqual(sourceHas(sourceBody("private static func localFilePath(bundleID:", in: client),
                              "AnyListenPlayerInfo.currentFilePath(artist: rawArtist ?? \"\", title: rawTitle)"), true,
                    "any-listen 接线: 系统没给封面时按认出的文件取")
        let fetch = sourceBody("public static func fetchArtworkExplained(", in: client)
        let fileFirst = fetch.range(of: "if bundleID == AnyListenPlayerInfo.bundleID, let path = filePath() {")
        let systemImage = fetch.range(of: "let imageData = artworkImageData(base64: raw.artworkData)")
        expectEqual(fileFirst != nil && systemImage != nil && fileFirst!.lowerBound < systemImage!.lowerBound, true,
                    "any-listen 接线: 放本机文件时只认文件自己的封面,排在系统那份之前(系统那份可能是上一首的图)")
        expectEqual(sourceHas(sourceBody("private static func focusTargetArtwork(", in: client),
                              "if target.bundleID == AnyListenPlayerInfo.bundleID, let title = report?.rawTitle,"), true,
                    "any-listen 接线: 焦点被占时单问那份同样先认文件的封面")
        let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(sourceBody("private func publishPlaybackState(", in: source),
                              "AnyListenPlayerInfo.currentFilePath(artist: snapshot.artist ?? \"\", title: snapshot.title ?? \"\")"), true,
                    "any-listen 接线: 播放状态写上认出的本机文件(local_file)")
        expectEqual(sourceHas(source, "isAnyListen ? env.anyListenPlaybackRate() : nil"), true, "any-listen 接线: 中途改速度按它的配置修正")
        let coordinator = src("lyrimuse/PlaybackCoordinator.swift")
        let reading = sourceBody("nonisolated static func volumeHintReading(", in: coordinator)
        expectEqual(sourceHas(reading, "case .anyListen:")
                    && sourceHas(reading, "AnyListenPlayerInfo.currentSettings()?.effectiveVolume"), true,
                    "any-listen 接线: 音量只读,灰着的胶囊显示它配置里的音量")
        let apply = sourceBody("private func applyVolumeHint(", in: coordinator)
        expectEqual(apply.isEmpty || sourceHas(apply, "currentSettings") || sourceHas(apply, "currentConfig"), false,
                    "any-listen 接线: 主线程上换音量提示不读配置文件(读盘在后台任务里的 volumeHintReading)")
        expectEqual([sourceHas(sourceBody("func refreshExtendedControls(", in: coordinator),
                               "let hint = Self.volumeHintReading(player: player, volume: state.volume)\n            await MainActor.run"),
                     sourceHas(sourceBody("func refreshVolume(", in: coordinator),
                               "let hint = Self.volumeHintReading(player: player, volume: value)\n            await MainActor.run")], [true, true],
                    "any-listen 接线: 音量提示在后台任务里读好再回主线程")
        let info = src("LyrimuseCore/Local/AnyListenPlayerInfo.swift")
        expectEqual(sourceHas(sourceBody("public static func note(", in: info), "if preparesTree {\n            AnyListenControls.prepareTree()"), true,
                    "any-listen 接线: 看到它在报就先把网页树设上(窗口被挡住之后才设建不出来)")
        let menu = src("LyrimuseCore/Local/PlaybackMenuControl.swift")
        expectEqual(sourceHas(menu, "if player == .anyListen { return AnyListenControls.press(command) }"), true,
                    "any-listen 接线: 失焦控制转给网页播放条")
        let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
        expectEqual([sourceHas(controller, "case .anyListen: return AnyListenControls.canWrite ? AnyListenPlayerInfo.readFavorited() : nil"),
                     sourceHas(controller, "guard AnyListenControls.canWrite else { return .empty }"),
                     sourceHas(controller, "guard AnyListenControls.canWrite else { return nil }")], [true, true, true],
                    "any-listen 接线: 没有辅助功能权限时不显示收藏、播放顺序键(写入要按它网页上的键)")
        expectEqual(sourceHas(sourceBody("public static func note(", in: info), "AnyListenControls.refreshTreeState(now: now)"), true,
                    "any-listen 接线: 每拍记下网页树够不够得着(失焦控制画不画灰)")
        expectEqual(sourceHas(sourceBody("private static func currentBaseRoute(", in: controller),
                              "anyListenTreeUnreachable: AnyListenControls.treeUnreachableNow()"), true,
                    "any-listen 接线: 失焦控制画不画灰按记下的结论,主线程不读界面")
        let controls = src("LyrimuseCore/Local/AnyListenControls.swift")
        let press = sourceBody("public static func press(", in: controls)
        let early = press.range(of: "if unreachableNow() { return .menuUnavailable }"), build = press.range(of: "tree(ready:")
        expectEqual(early != nil && build != nil && early!.lowerBound < build!.lowerBound, true,
                    "any-listen 失焦按键: 树够不着先回,不设 AXManualAccessibility、不在命令队列上空等 3.5 秒")
        expectEqual(sourceHas(sourceBody("public static func setFavorited(", in: controls), "guard !unreachableNow(), let ax = tree("), true,
                    "any-listen 收藏: 树够不着同样先回")
        let tree = sourceBody("private static func tree(", in: controls)
        let present = tree.range(of: "if ready(ax) || playBar(ax) != nil {"), reset = tree.range(of: "AXUIElementSetAttributeValue(ax,")
        expectEqual(present != nil && reset != nil && present!.lowerBound < reset!.lowerBound, true,
                    "any-listen 网页树: 播放条在就不再设 AXManualAccessibility(再设会把树拆了重建)")
        let setMode = sourceBody("public static func setMode(", in: controls)
        let covered = setMode.range(of: "mainWindowCovered(pid: pid)"), firstPress = setMode.range(of: "kAXPressAction")
        expectEqual(covered != nil && firstPress != nil && covered!.lowerBound < firstPress!.lowerBound, true,
                    "any-listen 播放顺序: 先判窗口盖没盖住,盖住了一下都不按")
        expectEqual(sourceHas(setMode, "lock.unlock()\n        guard let ax = opened else { return false }\n        let deadline"), true,
                    "any-listen 播放顺序: 等弹层之前放开 lock,不挡播放控制和收藏")
        expectEqual(sourceHas(setMode, "lock.lock()\n            let pressed = popupOption(ax, playMethod: target)")
                    && sourceHas(setMode, "?? false\n            lock.unlock()\n            if pressed {"), true,
                    "any-listen 播放顺序: 等弹层时只在按那一下时持 lock")
        expectEqual(sourceHas(setMode, "if presses == 0 {") && sourceHas(setMode, "playBar(ax)?.mode.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success }"),
                    true, "any-listen 播放顺序: 弹层一直没出来就再按一次播放顺序键,撤掉挂着的那次")
        expectEqual(sourceHas(sourceBody("public static func prepareTree(", in: controls),
                              "guard preparedPID.withLock({ firstSighting(of: pid, previous: &$0) }) else { return }"), true,
                    "any-listen 网页树: 同一个进程只设一次 AXManualAccessibility")
        expectEqual([sourceHas(sourceBody("private static func unreachable(pid:", in: controls),
                               "guard built != pid, mainWindowCovered(pid: pid) else { return false }"),
                     sourceHas(sourceBody("public static func refreshTreeState(", in: controls), "unreachable(pid: pid, now: now, backoff: true)"),
                     sourceHas(sourceBody("private static func axMainWindowFrame(", in: controls),
                               "MenuBarAX.timed(AXUIElementCreateApplication(pid))")], [true, true, true],
                    "any-listen 网页树: 窗口没被盖住不找播放条、后台找按退避来、读主窗口位置设跨进程超时")
        expectEqual(sourceHas(source, "Self.loopRestartMatchesPlayMode(bundleID: lastSnapshot?.bundleIdentifier, mode: env.anyListenPlayMode())"),
                    true, "any-listen 接线: 回到开头补滞后先核它的播放顺序是单曲循环")
    }

    // ---- 补歌手跟引擎对拍(同一份样例 lyrimuse-engine/testdata/anylisten/file-artist.json,标签按 AudioToolbox 读) ----
    do {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/testdata/anylisten/file-artist.json")
        let doc = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let cases = doc?["cases"] as? [[String: Any]] ?? []
        expectEqual(cases.isEmpty, false, "any-listen 补歌手对拍: 读得到 lyrimuse-engine/testdata/anylisten/file-artist.json")
        func be(_ n: Int) -> [UInt8] { [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
        func syncsafe(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
        func frame(_ id: String, _ body: [UInt8]) -> [UInt8] { Array(id.utf8) + be(body.count) + [0, 0] + body }
        var mpeg: [UInt8] = []
        for _ in 0..<20 { mpeg += [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 413) }
        for (i, c) in cases.enumerated() {
            let hex = c["artistHex"] as? String ?? ""
            let bytes = stride(from: 0, to: hex.count, by: 2).compactMap { k -> UInt8? in
                let start = hex.index(hex.startIndex, offsetBy: k)
                return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)
            }
            let title = (c["noTitle"] as? Bool) == true ? [] : frame("TIT2", [0] + Array("Song".utf8))
            let body = title + frame("TPE1", [UInt8((c["encoding"] as? Int) ?? 0)] + bytes)
            let file = dir.appendingPathComponent("artist-fixture-\(i).mp3")
            _ = FileIO.write(Data(Array("ID3".utf8) + [3, 0, 0] + syncsafe(body.count) + body + mpeg), to: file)
            expectEqual(P.fileArtist(reportedArtist: "", path: file.path, readTags: LocalAudioFileTags.read(path:)), c["want"] as? String,
                        "any-listen 补歌手对拍: \(c["name"] as? String ?? "?")(引擎那边是同一个)")
        }
    }

    // ---- 本机文件只认普通文件、同标签的两份文件、开播后补歌手、标题栏歌词不每句查库 ----
    do {
        let fifo = dir.appendingPathComponent("pipe.mp3")
        expectEqual(mkfifo(fifo.path, 0o644), 0, "any-listen 本机文件: 造一个 FIFO")
        expectEqual(P.localFilePath(isLocal: true, meta: "{\"filePath\":\"\(fifo.path)\"}"), nil,
                    "any-listen 本机文件: FIFO 不算(读标签、读封面会一直阻塞)")

        let flac = dir.appendingPathComponent("Same.flac"), mp3 = dir.appendingPathComponent("Same.mp3")
        let late = dir.appendingPathComponent("01 late.mp3"), quick = dir.appendingPathComponent("02 quick.mp3")
        for f in [flac, mp3, late, quick] { _ = FileIO.write("x", to: f) }
        func meta(_ path: String) -> String { "{\"filePath\":\"\(path)\",\"albumName\":\"\"}" }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let db = dir.appendingPathComponent("same.data.db").path
        func run(_ sql: String) -> Bool {
            ProcessRunner.run("/usr/bin/sqlite3", ["-init", "/dev/null", "-batch", db, sql], timeout: 5)?.succeeded == true
        }
        let made = run("""
            CREATE TABLE my_list_music_info (id TEXT NOT NULL, list_id TEXT NOT NULL, name TEXT NOT NULL, singer TEXT NOT NULL,
              interval TEXT, is_local INTEGER NOT NULL, meta TEXT NOT NULL, UNIQUE(id, list_id) ON CONFLICT REPLACE);
            CREATE TABLE play_list_music_info (item_id string NOT NULL, position INTEGER NOT NULL, played INTEGER NOT NULL,
              play_later INTEGER NOT NULL, source INTEGER NOT NULL, id TEXT NOT NULL, list_id TEXT NOT NULL, name TEXT NOT NULL,
              singer TEXT NOT NULL, interval TEXT, is_local INTEGER NOT NULL, meta TEXT NOT NULL, UNIQUE(item_id));
            CREATE TABLE metadata (field_name TEXT NOT NULL, field_value TEXT, UNIQUE(field_name) ON CONFLICT REPLACE);
            INSERT INTO play_list_music_info VALUES ('s1', 0, 0, 0, 0, \(q(flac.path)), 'default', 'Same', 'Lyrimuse测试', '00:40', 1, \(q(meta(flac.path))));
            INSERT INTO play_list_music_info VALUES ('s2', 1, 0, 0, 0, \(q(mp3.path)), 'default', 'Same', 'Lyrimuse测试', '00:40', 1, \(q(meta(mp3.path))));
            INSERT INTO play_list_music_info VALUES ('l1', 2, 0, 0, 0, \(q(late.path)), 'default', '01 late', '', '00:50', 1, \(q(meta(late.path))));
            INSERT INTO play_list_music_info VALUES ('l2', 3, 0, 0, 0, \(q(quick.path)), 'default', '02 quick', '', '00:55', 1, \(q(meta(quick.path))));
            INSERT INTO metadata VALUES ('play_info', '{"index":0,"time":0}');
            """)
        expectEqual(made, true, "any-listen 库: 造同标签两份文件的临时库")
        let t0 = Date(timeIntervalSince1970: 1_796_300_000)
        func snap(_ title: String, _ artist: String, _ duration: Double) -> MediaControlSnapshot {
            .forReplay(title: title, artist: artist, duration: duration, elapsedTime: 1, playing: true, bundleIdentifier: al, anchorElapsedTime: 1)
        }
        let same = snap("Same", "Lyrimuse测试", 40)
        P.note(same, now: t0, databasePath: db, preparesTree: false)
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试", title: "Same"), flac.path, "any-listen 同标签两份: 先放 FLAC 那份")
        expectEqual(run("UPDATE metadata SET field_value = '{\"index\":1,\"time\":0}' WHERE field_name = 'play_info';"), true,
                    "any-listen 同标签两份: 换歌后 play_info 写盘")
        P.note(same, now: t0.addingTimeInterval(1), databasePath: db, preparesTree: false)
        expectEqual(P.currentFilePath(artist: "Lyrimuse测试", title: "Same"), mp3.path,
                    "any-listen 同标签两份: 库改写过就重认,接着放的 MP3 不沿用 FLAC 那份")

        // 开播第一拍认不出(它还没把解析后的歌名写回列表),之后认出:开播 2 秒内认出的换上标签里的歌手,更晚认出的这一首不再改。
        let tags = { (_: String) in LocalAudioFileTags(title: "x", artist: "Lyrimuse测试 标签", album: "", duration: 50) }
        let t1 = t0.addingTimeInterval(10)
        P.note(snap("真 quick", "", 55), now: t1, databasePath: db, preparesTree: false, readTags: tags)
        expectEqual(P.awaitingFileArtist(snap("真 quick", "", 55), now: t1), true,
                    "any-listen 补歌手: 第一拍认不出,先不交(空歌手那一份不露出来,补上歌手时就不算换了一首)")
        _ = run("INSERT INTO my_list_music_info VALUES (\(q(quick.path)), 'default', '真 quick', '', '00:55', 1, \(q(meta(quick.path))));")
        P.note(snap("真 quick", "", 55), now: t1.addingTimeInterval(0.5), databasePath: db, preparesTree: false, readTags: tags)
        expectEqual([P.awaitingFileArtist(snap("真 quick", "", 55), now: t1.addingTimeInterval(0.5)) ? "等" : "交",
                     P.withFileArtist(snap("真 quick", "", 55))?.artist ?? "nil"], ["交", "Lyrimuse测试 标签"],
                    "any-listen 补歌手: 开播 0.5 秒认出,一次交齐、换上标签里的")
        let t2 = t1.addingTimeInterval(60)
        P.note(snap("真 late", "", 50), now: t2, databasePath: db, preparesTree: false, readTags: tags)
        expectEqual([P.awaitingFileArtist(snap("真 late", "", 50), now: t2.addingTimeInterval(1.9)),
                     P.awaitingFileArtist(snap("真 late", "", 50), now: t2.addingTimeInterval(2.1))], [true, false],
                    "any-listen 补歌手: 一直认不出,等到开播 2 秒为止,之后照报空歌手交出去")
        _ = run("INSERT INTO my_list_music_info VALUES (\(q(late.path)), 'default', '真 late', '', '00:50', 1, \(q(meta(late.path))));")
        P.note(snap("真 late", "", 50), now: t2.addingTimeInterval(2.5), databasePath: db, preparesTree: false, readTags: tags)
        expectEqual(P.withFileArtist(snap("真 late", "", 50))?.artist, "",
                    "any-listen 补歌手: 开播 2.5 秒才认出,这一首不再改歌手(改了等于换了一首)")
        expectEqual(P.awaitingFileArtist(snap("有歌手", "某人", 50), now: t2), false, "any-listen 补歌手: 报了歌手的不等")
        expectEqual(P.currentFilePath(artist: "", title: "真 late"), late.path, "any-listen 补歌手: 没换歌手照样认得出当前文件")

        expectEqual([P.retryInterval(reportedArtist: "", sinceFirstSeen: 1), P.retryInterval(reportedArtist: "", sinceFirstSeen: 3.5),
                     P.retryInterval(reportedArtist: "有", sinceFirstSeen: 1)], [0.5, 3, 3],
                    "any-listen 认当前: 报空歌手的开播 3 秒内每 0.5 秒查一次,别的 3 秒")
        let lookups: [AnyListenLookupCase] = [
            (true, true, true, false, 99, false, "同一首认出过、库没改写不查"),
            (true, true, true, true, 0, true, "同一首认出过、库改写过再查(同标签的另一份接着放)"),
            (true, true, false, false, 1, false, "同一首没认出,没到重查间隔不查"),
            (true, true, false, false, 3, true, "同一首没认出,到了重查间隔再查"),
            (false, true, false, false, 1, false, "换了歌名、上一首没认出、库没改写、时长没变(标题栏歌词每句换歌名)不每句查"),
            (false, true, true, false, 0, true, "换了歌名、上一首认出过,照查"),
            (false, false, false, false, 0, true, "换了歌名、时长也变了,照查"),
        ]
        for c in lookups {
            expectEqual(P.needsLookup(sameTrack: c.same, sameDuration: c.dur, previouslyFound: c.found, stampChanged: c.stamp,
                                      sinceChecked: c.since, retry: 3), c.want, "any-listen 查库时机: \(c.name)")
        }
    }

    // ---- 网页树够不够得着、窗口盖没盖住、继续播放、暂停帧 ----
    do {
        expectEqual([K.treeUnreachable(builtPID: nil, pid: 7, covered: true), K.treeUnreachable(builtPID: 7, pid: 7, covered: true),
                     K.treeUnreachable(builtPID: 6, pid: 7, covered: true), K.treeUnreachable(builtPID: nil, pid: 7, covered: false)],
                    [true, false, true, false], "any-listen 网页树: 这个进程从没建好过、窗口又被盖住才够不着")
        expectEqual([C.menuTargetMissing(directQueryTarget: .anyListen, iinaMusicWindowOpen: nil, anyListenTreeUnreachable: true),
                     C.menuTargetMissing(directQueryTarget: .anyListen, iinaMusicWindowOpen: false, anyListenTreeUnreachable: false),
                     C.menuTargetMissing(directQueryTarget: .qqMusic, iinaMusicWindowOpen: nil, anyListenTreeUnreachable: true)],
                    [true, false, false], "any-listen 失焦: 网页树够不着时画灰,别家不受影响")
        expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true, directQueryFallback: .anyListen,
                                   mediaControlCommand: "toggle-play-pause", menuTargetMissing: true), Route.withheld,
                    "any-listen 失焦: 网页树够不着时不发、画灰")
        var seen: pid_t?
        expectEqual([K.firstSighting(of: 7, previous: &seen), K.firstSighting(of: 7, previous: &seen), K.firstSighting(of: 8, previous: &seen)],
                    [true, false, true], "any-listen 网页树: 同一个进程只设一次,换了进程再设")

        let mine = W(pid: 7, bounds: CGRect(x: 178, y: 114, width: 1114, height: 728))
        let left = W(pid: 3, bounds: CGRect(x: 0, y: 0, width: 800, height: 956))
        let right = W(pid: 4, bounds: CGRect(x: 780, y: 0, width: 700, height: 956))
        expectEqual(K.mainWindowCovered(pid: 7, windows: [left, right, mine]), true, "any-listen 窗口: 两扇别家窗口拼起来盖满也算盖住")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [left, mine, right]), false, "any-listen 窗口: 盖右半边的那扇在它后面,还露着")
        let lyric = W(pid: 7, bounds: CGRect(x: 500, y: 600, width: 450, height: 300))
        let lyricCover = W(pid: 3, bounds: CGRect(x: 480, y: 580, width: 500, height: 340))
        expectEqual(K.mainWindowCovered(pid: 7, windows: [lyricCover, lyric, left, right, mine], mainBounds: mine.bounds), true,
                    "any-listen 窗口: 它的桌面歌词窗口排在主窗口前面时按网页树里的主窗口认,主窗口盖满就算盖住")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [left, lyric, mine], mainBounds: mine.bounds), false,
                    "any-listen 窗口: 按网页树认出的主窗口还露着一半")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [lyricCover, lyric, mine]), true,
                    "any-listen 窗口: 读不到网页树里的主窗口时退回第一扇高过 100 点的(这里是桌面歌词窗口)")
        expectEqual(K.mainWindowCovered(pid: 7, windows: [lyric, left], mainBounds: mine.bounds), true,
                    "any-listen 窗口: 网页树里的主窗口不在屏上(最小化、在别的桌面空间)按盖住算,不退回认成露着的桌面歌词窗口")
        expectEqual((0..<12).map { K.playBarSearchBackoff(misses: $0) }, [1, 1, 1, 5, 5, 5, 5, 5, 5, 5, 30, 30],
                    "any-listen 网页树: 认不出播放条时后台找的间隔 1 → 5 → 30 秒")
        expectEqual(K.uncoveredArea(of: CGRect(x: 0, y: 0, width: 10, height: 10),
                                    minus: [CGRect(x: 0, y: 0, width: 10, height: 4), CGRect(x: 0, y: 4, width: 7, height: 6)]), 18,
                    "any-listen 窗口: 减掉两块还剩右下角 3×6")

        func focus(_ bundle: String, playing: Bool) -> Data {
            Data("{\"bundleIdentifier\":\"\(bundle)\",\"playing\":\(playing)}".utf8)
        }
        var reads: [Data?] = [focus(PlaybackPlayer.qqMusic.bundleIdentifier, playing: false)], played = 0
        expectEqual(C.resumeAnyListen(get: { reads.removeFirst() }, play: { played += 1; return true }, settle: {}), false,
                    "any-listen 继续播放: 系统焦点不是它就不发 play(会把别家暂停着的放起来)")
        expectEqual(played, 0, "any-listen 继续播放: 焦点不是它时一下都没发")
        reads = [focus(al, playing: false), focus(al, playing: true)]
        expectEqual(C.resumeAnyListen(get: { reads.removeFirst() }, play: { played += 1; return true }, settle: {}), true,
                    "any-listen 继续播放: 焦点是它,发了 play、读回在放")
        reads = [focus(al, playing: false), focus(PlaybackPlayer.qqMusic.bundleIdentifier, playing: true)]
        expectEqual(C.resumeAnyListen(get: { reads.removeFirst() }, play: { true }, settle: {}), false,
                    "any-listen 继续播放: 读回在放的是别家不算")

        let at = Date(timeIntervalSince1970: 1_796_400_000)
        let frame = (bundleID: al, elapsed: 14.45, at: at)
        expectEqual([MediaControlClient.pausedFrameInstant(frame, bundleID: al, elapsed: 14.45),
                     MediaControlClient.pausedFrameInstant(frame, bundleID: PlaybackPlayer.qqMusic.bundleIdentifier, elapsed: 14.45),
                     MediaControlClient.pausedFrameInstant(frame, bundleID: al, elapsed: 14.46),
                     MediaControlClient.pausedFrameInstant(nil, bundleID: al, elapsed: 14.45)], [at, nil, nil, nil],
                    "暂停帧时间戳: 同一个播放器、停在同一处才用它的时间戳;别家的、位置差 0.01 的不用")
        expectEqual([LPS.loopRestartMatchesPlayMode(bundleID: al, mode: .repeatOne), LPS.loopRestartMatchesPlayMode(bundleID: al, mode: .repeatAll),
                     LPS.loopRestartMatchesPlayMode(bundleID: al, mode: nil),
                     LPS.loopRestartMatchesPlayMode(bundleID: PlaybackPlayer.qqMusic.bundleIdentifier, mode: .repeatAll)],
                    [true, false, true, true], "any-listen 回到开头: 只在单曲循环(读不到时照旧)算回绕,别家不看")
    }
}
