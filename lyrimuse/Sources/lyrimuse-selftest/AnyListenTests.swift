import Foundation
import LyrimuseCore

/// any-listen:config.json 的播放顺序、音量、速度 / 队列里认出当前这首(队列行没解析、列表行解析过)/ 本机文件 / 「我喜欢」/
/// 网页播放条上认键的判据 / 能力与失焦控制通路 / 接线契约。
@MainActor
func runAnyListenTests() {
    typealias P = AnyListenPlayerInfo
    typealias K = AnyListenControls
    typealias C = MusicPlaybackController
    typealias Route = MusicPlaybackController.ControlRoute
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
        typealias R = P.QueueRow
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
        typealias W = K.ScreenWindow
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
        expectEqual(sourceHas(client, "AnyListenPlayerInfo.note(fixed)\n        let snapshot = AnyListenPlayerInfo.withFileArtist(fixed)"), true,
                    "any-listen 接线: 每拍的快照经过它认队列,报空歌手的换上文件标签里的(下游缓存键、界面、引擎都用这一份)")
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
        let hint = sourceBody("private func applyVolumeHint(", in: coordinator)
        expectEqual(sourceHas(hint, "if player == .anyListen, volume == nil {")
                    && sourceHas(hint, "AnyListenPlayerInfo.currentSettings()?.effectiveVolume"), true,
                    "any-listen 接线: 音量只读,灰着的胶囊显示它配置里的音量")
        let info = src("LyrimuseCore/Local/AnyListenPlayerInfo.swift")
        expectEqual(sourceHas(sourceBody("public static func note(", in: info), "if preparesTree { AnyListenControls.prepareTree() }"), true,
                    "any-listen 接线: 看到它在报就先把网页树设上(窗口被挡住之后才设建不出来)")
        let menu = src("LyrimuseCore/Local/PlaybackMenuControl.swift")
        expectEqual(sourceHas(menu, "if player == .anyListen { return AnyListenControls.press(command) }"), true,
                    "any-listen 接线: 失焦控制转给网页播放条")
    }
}
