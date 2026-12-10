import Foundation
import LyrimuseCore

private typealias R = YtmRsRemote

/// ytm-rs 遥控接口:帧解析、封面地址里的 videoId、按整秒帧夹开播时刻(加载中等着出声、系统那份晚了 / 早了改用它的表、
/// 暂停停在哪、另起一段与拖进度)、模式换算与命令、名单与接线契约。帧时刻照真机录到的(取 1796886000 以后的秒)。
@MainActor
func checkYtmRsRemote() {
    func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }
    func position(_ reading: R.Reading) -> Double? {
        switch reading {
        case .system: return nil
        case .waiting(let p), .clock(let p): return p
        }
    }
    let take = R.Frame(title: "Take on Me", artist: "a-ha", playing: false, position: 0)
    let dream = R.Frame(title: "I Can Dream About You", artist: "Dan Hartman", playing: false, position: 0)
    func at(_ base: R.Frame, _ position: Double, playing: Bool = true) -> R.Frame {
        var f = base
        f.position = position
        f.playing = playing
        return f
    }

    // ---- 帧解析 ----
    do {
        let text = #"{"title":"Take on Me","artist":"a-ha","album":"Hunting High and Low","cover_url":"https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg","playing":true,"liked":true,"repeat":"one","shuffle":true,"volume":0.8,"position":23,"duration":225}"#
        expectEqual(R.frame(from: text),
                    R.Frame(title: "Take on Me", artist: "a-ha", coverURL: "https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg", playing: true,
                            liked: true, repeatMode: "one", shuffle: true, volume: 0.8, position: 23, duration: 225),
                    "ytm-rs 遥控: 一帧快照各项")
        expectEqual(R.frame(from: #"{"title":"x","playing":false,"position":0}"#),
                    R.Frame(title: "x", artist: "", playing: false, position: 0), "ytm-rs 遥控: 没给的项用默认值")
        expectEqual([R.frame(from: "pong"), R.frame(from: #"{"playing":true,"position":1}"#),
                     R.frame(from: #"{"title":"x","position":1}"#), R.frame(from: #"{"title":"x","playing":true}"#)],
                    [nil, nil, nil, nil], "ytm-rs 遥控: 不是 JSON、缺歌名 / 在不在放 / 位置的不认")
        expectEqual(R.Frame.song(title: " Take on Me ", artist: "a-ha\n") == at(take, 5).song
                        && R.Frame.song(title: "Take on Me", artist: "A1") != take.song, true,
                    "ytm-rs 遥控: 同一首按歌名歌手去首尾空白认")
    }

    // ---- 封面地址里的 videoId ----
    do {
        expectEqual([R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg?sqp=-oaymwEXCNUGEOADIAQqCwjVARCqCBh4INgESFo"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi_webp/zMUzcRsNxHY/sddefault.webp"),
                     R.videoID(fromCoverURL: "https://i9.ytimg.com/vi/a-_bCdEfGh1/mq1.jpg")],
                    ["djV11Xbc914", "zMUzcRsNxHY", "a-_bCdEfGh1"], "ytm-rs 遥控: 视频缩略图地址带 videoId")
        expectEqual([R.videoID(fromCoverURL: "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"),
                     R.videoID(fromCoverURL: "http://i.ytimg.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://example.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://ytimg.com.example.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/an/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc91/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc91!/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc914"),
                     R.videoID(fromCoverURL: nil)],
                    [nil, nil, nil, nil, nil, nil, nil, nil, nil],
                    "ytm-rs 遥控: 歌曲版封面、不是 https、别的主机、别的路径、不是 11 位、带别的字符的都不认")
    }

    // ---- 加载中等着出声;加载完用它的开播时刻(真机:第二首取流 32 秒) ----
    do {
        var c = R.Clock()
        expectEqual(c.handle(take, at: 861.342), nil, "ytm-rs 遥控: 连上后的第一帧不发事件")
        expectEqual(c.reading(song: take.song, systemPlaying: true, systemStart: 861.0, now: 870), .waiting(position: 0),
                    "ytm-rs 遥控: 它说没在放、系统那份报在放 = 加载中,停在它的位置等着出声")
        expectEqual(c.reading(song: take.song, systemPlaying: false, systemStart: nil, now: 870), .system,
                    "ytm-rs 遥控: 系统那份也没在放,原样用")
        expectEqual(c.handle(at(take, 0), at: 895.253), .playState(playing: true), "ytm-rs 遥控: 加载完翻成在放")
        expectEqual(c.settled, true, "ytm-rs 遥控: 从 0 秒翻成在放的那一帧算夹准了")
        for (t, p) in [(896.290, 1.0), (897.327, 2.0), (898.343, 3.0), (899.276, 4.0)] {
            expectEqual(c.handle(at(take, p), at: t), nil, "ytm-rs 遥控: 整秒帧不发事件")
        }
        expectEqual(c.startBound.map { near($0, 895.253) }, true, "ytm-rs 遥控: 开播时刻取各帧「到达时刻 − 位置」里最小的")
        expectEqual(c.handle(dream, at: 899.545), .trackChanged, "ytm-rs 遥控: 换歌")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 920), .waiting(position: 0),
                    "ytm-rs 遥控: 换到的这首取流慢,系统那份早早报在放,停在 0 秒")
        expectEqual(c.reading(song: take.song, systemPlaying: true, systemStart: 895.2, now: 900), .system,
                    "ytm-rs 遥控: 系统那份还是上一首时不插手")
        expectEqual(c.handle(at(dream, 0), at: 931.878), .playState(playing: true), "ytm-rs 遥控: 第二首加载完")
        for (t, p) in [(932.893, 1.0), (933.960, 2.0), (935.049, 3.0), (936.010, 4.0)] {
            expectEqual(c.handle(at(dream, p), at: t), nil, "ytm-rs 遥控: 第二首整秒帧")
        }
        let late = c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 936.5)
        expectEqual(position(late).map { near($0, 936.5 - 931.878) }, true,
                    "ytm-rs 遥控: 系统那份的开播时刻早了 32 秒(加载前那份锚点),位置按它的开播时刻算")
        expectEqual(late == .clock(position: position(late) ?? -1), true, "ytm-rs 遥控: 这种读数是 clock")
        expectEqual([c.reading(song: dream.song, systemPlaying: true, systemStart: 931.90, now: 936.5),
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 + R.Clock.lateSlack - 0.01, now: 936.5),
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 - R.Clock.settledEarlySlack + 0.01, now: 936.5)],
                    [.system, .system, .system], "ytm-rs 遥控: 系统那份落在界内就用它(比整秒帧细)")
        expectEqual([c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 + R.Clock.lateSlack + 0.01, now: 936.5) == .system,
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 - R.Clock.settledEarlySlack - 0.01, now: 936.5) == .system,
                     c.reading(song: dream.song, systemPlaying: true, systemStart: nil, now: 936.5) == .system],
                    [false, false, false], "ytm-rs 遥控: 晚过上界、早出夹准的余量、没有位置的都改用它的表")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 936.010 + R.Clock.staleSecs + 0.1), .system,
                    "ytm-rs 遥控: 在放时几秒没有新帧,这块表不用")
        // 暂停帧只有整秒,停的位置按开播时刻算、夹在这一秒里(真机 955.375 位置 23)。
        for p in stride(from: 5.0, through: 23.0, by: 1.0) { _ = c.handle(at(dream, p), at: 931.95 + p) }
        expectEqual(c.handle(at(dream, 23, playing: false), at: 955.375), .playState(playing: false), "ytm-rs 遥控: 暂停")
        let held = c.reading(song: dream.song, systemPlaying: true, systemStart: 931.9, now: 956)
        expectEqual(position(held).map { near($0, 955.375 - 931.878) }, true, "ytm-rs 遥控: 暂停帧先到时停在按开播时刻算的位置")
        expectEqual(held == .waiting(position: position(held) ?? -1), true, "ytm-rs 遥控: 这种读数是 waiting")
        expectEqual(c.handle(at(dream, 23, playing: false), at: 957), nil, "ytm-rs 遥控: 暂停着、位置没动不发事件")
        expectEqual(c.handle(at(dream, 60, playing: false), at: 958), .seeked, "ytm-rs 遥控: 暂停着拖进度")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 0, now: 959), .waiting(position: 60),
                    "ytm-rs 遥控: 暂停着拖到哪停在哪")
    }

    // ---- 0 秒处暂停再恢复:落在第一秒里的哪儿不知道,不算夹准 ----
    do {
        var c = R.Clock()
        _ = c.handle(take, at: 861.342)
        _ = c.handle(at(take, 0), at: 895.253)
        expectEqual(c.handle(at(take, 0, playing: false), at: 895.853), .playState(playing: false), "ytm-rs 遥控: 第一秒里暂停")
        expectEqual(c.handle(at(take, 0), at: 900.0), .playState(playing: true), "ytm-rs 遥控: 第一秒里恢复")
        expectEqual(c.settled, false, "ytm-rs 遥控: 放起来过的这一首再从 0 秒翻成在放不算夹准")
        var fresh = R.Clock()
        _ = fresh.handle(dream, at: 840)
        _ = fresh.handle(at(dream, 0), at: 850)
        expectEqual(fresh.handle(take, at: 861.342), .trackChanged, "ytm-rs 遥控: 换到加载中的下一首")
        _ = fresh.handle(at(take, 0), at: 895.253)
        expectEqual(fresh.settled, true, "ytm-rs 遥控: 上一首放起来过,换歌后头一回从 0 秒翻成在放照样夹准")
        var gapless = R.Clock()
        _ = gapless.handle(at(dream, 5), at: 850)
        expectEqual(gapless.handle(at(take, 0), at: 861.342), .trackChanged, "ytm-rs 遥控: 换歌时已经在放")
        _ = gapless.handle(at(take, 0, playing: false), at: 861.942)
        _ = gapless.handle(at(take, 0), at: 870.0)
        expectEqual(gapless.settled, false, "ytm-rs 遥控: 换歌时就在放的这一首,第一秒里暂停再恢复不算夹准")
    }

    // ---- 恢复、跳转后的第一帧落在一秒里的哪儿不知道:先放宽,下一个整秒帧夹准 ----
    do {
        var c = R.Clock()
        _ = c.handle(at(take, 23, playing: false), at: 950)
        expectEqual(c.handle(at(take, 23), at: 960.0), .playState(playing: true), "ytm-rs 遥控: 恢复")
        expectEqual(c.settled, false, "ytm-rs 遥控: 曲中翻成在放不算夹准")
        expectEqual([c.reading(song: take.song, systemPlaying: true, systemStart: 936.2, now: 960.3) == .system,
                     c.reading(song: take.song, systemPlaying: true, systemStart: 937.0 - R.Clock.looseEarlySlack - 0.01, now: 960.3) == .system],
                    [true, false], "ytm-rs 遥控: 没夹准时系统那份早出一秒以内照用,再早不用")
        expectEqual(c.handle(at(take, 24), at: 960.6), nil, "ytm-rs 遥控: 上界往早挪不发事件")
        expectEqual([c.startBound.map { near($0, 936.6) }, c.settled], [true, false],
                    "ytm-rs 遥控: 第一帧后不到一秒来的整秒帧把上界挪早,还不算夹准")
        expectEqual(c.handle(at(take, 25), at: 961.6), nil, "ytm-rs 遥控: 隔一秒的整秒帧")
        expectEqual(c.settled, true, "ytm-rs 遥控: 紧跟上一帧走了一秒就夹准")
        expectEqual([c.reading(song: take.song, systemPlaying: true, systemStart: 936.2, now: 962) == .system,
                     c.reading(song: take.song, systemPlaying: true, systemStart: 936.1, now: 962) == .system],
                    [true, false], "ytm-rs 遥控: 夹准后早出的余量收紧")
        expectEqual(c.handle(at(take, 100), at: 962.0), .seeked, "ytm-rs 遥控: 往后拖")
        expectEqual([c.startBound.map { near($0, 862.0) }, c.settled], [true, false], "ytm-rs 遥控: 拖完另起一段")
        expectEqual(c.handle(at(take, 10), at: 963.0), .seeked, "ytm-rs 遥控: 往回拖")
        expectEqual(c.handle(at(take, 11), at: 966.5), nil, "ytm-rs 遥控: 卡了两秒半另起一段,不当拖进度")
        expectEqual(c.startBound.map { near($0, 955.5) }, true, "ytm-rs 遥控: 卡过之后按新的一段算")
        expectEqual(c.handle(at(take, 12), at: 967.5), nil, "ytm-rs 遥控: 之后的整秒帧")
        expectEqual(c.handle(at(take, 13), at: 968.0), nil, "ytm-rs 遥控: 夹准后早半秒多的帧(小步往后跳)另起一段、不发事件")
        expectEqual([c.startBound.map { near($0, 955.0) }, c.settled], [true, false], "ytm-rs 遥控: 小步往后跳后重新夹")
        expectEqual(c.handle(at(take, 20), at: 969.0), .seeked, "ytm-rs 遥控: 没夹准时跳过两秒半照样发拖进度")
    }

    // ---- 模式换算与命令 ----
    do {
        func frame(_ repeatMode: String, _ shuffle: Bool) -> R.Frame {
            R.Frame(title: "x", artist: "y", playing: true, repeatMode: repeatMode, shuffle: shuffle, position: 0)
        }
        expectEqual([R.playbackMode(of: frame("off", false)), R.playbackMode(of: frame("off", true)), R.playbackMode(of: frame("all", false)),
                     R.playbackMode(of: frame("all", true)), R.playbackMode(of: frame("one", true))],
                    [.list, .shuffle, .repeatAll, .shuffle, .repeatOne], "ytm-rs 遥控: 循环档 + 随机换算成播放模式(同 Kaset)")
        func plan(_ repeatMode: String, _ shuffle: Bool, _ target: MusicPlaybackController.MusicPlaybackMode) -> String {
            let p = R.modeCommands(from: frame(repeatMode, shuffle), to: target)
            return p.commands.joined(separator: " ") + " => \(p.shuffle) \(p.repeatMode)"
        }
        expectEqual([plan("one", false, .list), plan("all", true, .list), plan("off", false, .shuffle), plan("one", true, .shuffle),
                     plan("off", true, .repeatOne), plan("all", false, .repeatAll), plan("off", true, .repeatAll)],
                    [#"{"cmd":"repeat","value":"off"} => false off"#, #"{"cmd":"shuffle"} => false all"#, #"{"cmd":"shuffle"} => true off"#,
                     #"{"cmd":"repeat","value":"off"} => true off"#, #"{"cmd":"repeat","value":"one"} {"cmd":"shuffle"} => false one"#,
                     " => false all", #"{"cmd":"repeat","value":"all"} {"cmd":"shuffle"} => false all"#],
                    "ytm-rs 遥控: 换模式只发差的那几条(随机只有切换命令),列表 / 随机只关单曲循环")
    }

    // ---- 名单与接线 ----
    do {
        expectEqual([MusicPlaybackController.supportsExtendedControls(.ytmRs), MusicPlaybackController.supportsRepeatOne(.ytmRs),
                     MusicPlaybackController.supportsFavorite(.ytmRs), MusicPlaybackController.hidesFavoriteWhenWriteIgnored(.ytmRs),
                     MusicPlaybackController.shortcutAwaitsFavoriteWrite(.ytmRs),
                     MusicPlaybackController.favoriteSettlesAfterTrackChange(.ytmRs)],
                    [true, true, true, true, true, false],
                    "ytm-rs 遥控: 有模式、单曲循环、音量、喜欢;没登录时喜欢不理就藏心;写入一来一回,快捷键等结果")
        expectEqual(SourceKnockout.Leg.ytmRsRemote.rawValue, "ytm-rs-remote", "ytm-rs 遥控: 拔腿名")
        // 没连上(selftest 里不连它)时各项都给不出,写入不成。
        let idle = YtmRsRemote()
        expectEqual([idle.frame() == nil, idle.liked() == nil, idle.playbackMode() == nil, idle.volume() == nil,
                     idle.setLiked(true), idle.setPlaybackMode(.shuffle), idle.setVolume(50),
                     idle.videoID(forTrackKey: "a|b") == nil, idle.withholds(title: "a", artist: "b")],
                    [true, true, true, true, false, false, false, true, false], "ytm-rs 遥控: 没连上时读不到、写不成、不拦这一首")
        expectEqual(idle.reading(trackKey: "a|b", title: "a", artist: "b", playing: true, elapsed: 3, capturedAt: nil), .system,
                    "ytm-rs 遥控: 没连上时系统那份原样用")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let client = src("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(sourceBody("private static func rawSnapshot(", in: client),
                              "YtmRsRemote.shared.keepAlive(wanted: (players.contains(.auto) || players.contains(.ytmRs))\n"
                                  + "&& !NSRunningApplication.runningApplications(withBundleIdentifier: PlaybackPlayer.ytmRs.bundleIdentifier).isEmpty)"),
                    true, "ytm-rs 接线: 每拍维持连接,没选它、它没开时断开")
        expectEqual(sourceHas(sourceBody("private static func adaptedSnapshot(", in: client),
                              "if bundleID == PlaybackPlayer.ytmRs.bundleIdentifier { return ytmRsRemoteReading(mediaControl) }"), true,
                    "ytm-rs 接线: 主路按遥控接口补")
        let probed = sourceBody("private static func ytmRsProbedSnapshot(", in: client)
        expectEqual(sourceHas(probed, "else { return ytmRsRemoteReading(probed, now: now) }")
                        && sourceHas(probed, "return ytmRsRemoteReading(snapshot, now: now)"), true, "ytm-rs 接线: 焦点被占时单问那份同样补")
        let reading = sourceBody("private static func ytmRsRemoteReading(", in: client)
        expectEqual(sourceHas(reading, "out = snapshot.withLXMusicClock(position: position, playing: true, rate: 1, waiting: true)")
                        && sourceHas(reading, "out = snapshot.withPlayerClock(position, capturedAt: now)")
                        && sourceHas(reading, "elapsed: snapshot.elapsedTime, capturedAt: snapshot.capturedAt, now: now)"), true,
                    "ytm-rs 接线: 加载中标成等着出声,开播时刻对不上换成它的表;系统那份的开播时刻按读到的时刻倒推")
        expectEqual(sourceHas(sourceBody("private static func playerContentNotMusic(", in: client),
                              "|| (bundleID == PlaybackPlayer.ytmRs.bundleIdentifier\n&& YtmRsRemote.shared.withholds(title: snapshot.title, artist: snapshot.artist))"),
                    true, "ytm-rs 接线: 播客单集过「不是音乐」那道公共闸(主路和两条回退都过)")
        let remote = src("LyrimuseCore/Local/YtmRsRemote.swift")
        expectEqual(sourceHas(sourceBody("public func keepAlive(", in: remote), "SourceKnockout.isOut(.ytmRsRemote)"), true,
                    "ytm-rs 接线: 拔腿开关断开连接")
        expectEqual(sourceHas(sourceBody("public func setPlaybackMode(", in: remote), "modeGate.lock()\n        defer { modeGate.unlock() }\n        guard let frame = frame()"), true,
                    "ytm-rs 接线: 换模式排队,读帧在排到之后")
        expectEqual(sourceHas(sourceBody("public func withholds(", in: remote), "return verdict != .notPodcast"), true,
                    "ytm-rs 接线: 播客单集和还没问出结论的都不报")
        let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(source, "case PlaybackPlayer.ytmRs.bundleIdentifier: return YtmRsRemote.shared.videoID(forTrackKey: trackKey)"), true,
                    "ytm-rs 接线: videoId 写进播放状态带给引擎")
        expectEqual(sourceHas(source, "YtmRsRemote.shared.setEventHandler { [weak self] event in"), true, "ytm-rs 接线: 帧里的变化叫播放源补查")
        let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
        for call in ["case .ytmRs: return YtmRsRemote.shared.liked()", "return YtmRsRemote.shared.setLiked(value)",
                     "return YtmRsRemote.shared.playbackMode()", "return YtmRsRemote.shared.setPlaybackMode(mode)",
                     "return YtmRsRemote.shared.volume()", "return YtmRsRemote.shared.setVolume(v)",
                     "mode: YtmRsRemote.shared.playbackMode(), volume: YtmRsRemote.shared.volume())"] {
            expectEqual(sourceHas(controller, call), true, "ytm-rs 接线: 播放控制分派 \(call)")
        }
        expectEqual(sourceHas(src("lyrimuse/Settings/DebugDeepLinks.swift"), #""ytmRsRemote": YtmRsRemote.shared.debugState,"#), true,
                    "ytm-rs 接线: debug/state 带遥控接口的状态")
        let settings = src("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(sourceBody("private func refreshYtmRsRemote()", in: settings), "let link = YtmRsRemote.shared.link()"), true, "ytm-rs 接线: 设置页那一行读连接状态")
    }

    // 设置页分「没开」和「开了连不上」只看 ytm-rs 配置里的那一位,值是带引号的字符串。
    expectEqual([YtmRsRemote.enabled(inSettings: #"{"remote_enabled": "1", "discord_enabled": "0"}"#),
                 YtmRsRemote.enabled(inSettings: #"{"remote_enabled": "0", "discord_enabled": "1"}"#),
                 YtmRsRemote.enabled(inSettings: #"{"discord_enabled": "1"}"#),
                 YtmRsRemote.enabled(inSettings: nil)],
                [true, false, false, false], "ytm-rs 遥控: 配置里 remote_enabled 为 1 才算开了")
}
