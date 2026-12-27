import Foundation
import LyrimuseCore

private typealias M = FoobarMobileNowPlaying
private typealias L = LocalPlaybackSource
private typealias O = PlayerOpenFile

/// iPad 版 foobar2000:按 Mac 版认、冷恢复不等设备、不带 Mac 版的变速、没标签按文件名拆且不碰它容器里的文件、占位图。
@MainActor
func runFoobarMobileTests() {
    let mac = PlaybackPlayer.foobar2000.bundleIdentifier
    defer { MediaControlClient.noteReportingClient(mac, forBundleID: mac) }
    func reporting(_ id: String) { MediaControlClient.noteReportingClient(id, forBundleID: mac) }

    // ---- 按 Mac 版认,找进程、授权行不算它 ----
    do {
        expectEqual(MediaControlClient.reportingPlayerBundleID(M.bundleID, owner: nil), mac, "iPad foobar: 系统报上来的一进来就当 Mac 版")
        expectEqual(PlayerBundleAliases.all(for: mac), [mac, M.bundleID], "iPad foobar: 判装没装、在不在跑把它算上")
        expectEqual(PlayerBundleAliases.all(for: mac, includingOtherClients: false), [mac], "iPad foobar: 按本体的菜单、界面、数据做事的地方不算它")
        expectEqual(PlayerBundleAliases.containerReadClients.contains(M.bundleID), false, "iPad foobar: 不读它的容器,不要完全磁盘访问")
        expectEqual(PlayerVariants.variants(of: .foobar2000).map(\.kind), [.mac, .ipad], "iPad foobar: 版本浮层里排在 Mac 版后面")
        reporting(M.bundleID)
        expectEqual([M.isReporting(mac), M.isReporting(PlaybackPlayer.qqMusic.bundleIdentifier), M.isReporting(nil)], [true, false, false],
                    "iPad foobar: 只在 foobar2000 的会话由它报时算")
        expectEqual(PlayerProcess.pid(bundleID: mac), nil, "iPad foobar 进程: 会话是它报的,不去找 Mac 版的进程(不按它的菜单、滑块)")
        expectEqual(FoobarPlaylist.queueReply() == nil, true, "iPad foobar 队列: 不拿 Mac 版的播放列表当它的")
        reporting(mac)
        expectEqual(M.isReporting(mac), false, "iPad foobar: Mac 版报的不算")
        let qq = PlaybackPlayer.qqMusic.bundleIdentifier
        defer { MediaControlClient.noteReportingClient(qq, forBundleID: qq) }
        MediaControlClient.noteReportingClient("com.tencent.QQMusic", forBundleID: qq)
        expectEqual([PlayerProcess.sessionIsOtherClient(bundleID: qq), M.isReporting(qq)], [true, false], "iPad foobar: 别家由它的 iPad 版报时不算")
    }

    // ---- 位置 ----
    do {
        func sourceText(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        expectEqual(L.positionSourceTier(forBundleID: MediaControlClient.reportingPlayerBundleID(M.bundleID, owner: nil)), .precise,
                    "iPad foobar 位置: 锚点准,归 precise")
        expectEqual([L.waitsForOutputDeviceOnColdStart(bundleID: mac, client: M.bundleID), L.waitsForOutputDeviceOnColdStart(bundleID: mac, client: mac),
                     L.waitsForOutputDeviceOnColdStart(bundleID: mac),
                     L.waitsForOutputDeviceOnColdStart(bundleID: PlaybackPlayer.lxMusic.bundleIdentifier, client: PlaybackPlayer.lxMusic.bundleIdentifier)],
                    [false, true, true, true], "iPad foobar 冷恢复: 不等输出设备转起来;Mac 版、洛雪照旧等")
        expectEqual(sourceHas(sourceBody("private func coldStartWaitsForOutputDevice(", in: sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift")),
                              "client: MediaControlClient.reportingClient(forBundleID: bundleID))"), true,
                    "iPad foobar 冷恢复(契约): 按报会话的是哪个版本判")

        // Mac 版量出过变速,再换成 iPad 版在放:不带过去。
        let t0 = Date(timeIntervalSince1970: 1_798_300_000)
        let rates: () -> [Double] = { [FoobarStretch.rememberedRate, FoobarStretch.rate(anchorKey: "k", playing: false, duration: 12, now: t0)] }
        let before = FoobarStretch.rememberedRate
        defer { FoobarStretch.remember(rate: before) }
        FoobarStretch.remember(rate: 1.32)
        expectEqual(FoobarStretch.rememberedRate, 1.32, "iPad foobar 变速: 前提:Mac 版记着 1.32 倍")
        reporting(M.bundleID)
        expectEqual(rates(), [1, 1], "iPad foobar 变速: 会话由它报时固定 1 倍")
        reporting(mac)
        expectEqual(FoobarStretch.rememberedRate, 1.32, "iPad foobar 变速: 换回 Mac 版照旧按记着的")
    }

    // ---- 没写标签的文件:按文件名拆,不读文件、不交路径 ----
    do {
        let split = { (artist: String?, title: String, names: [String]) in
            M.identity(artist: artist, title: title, openFileNames: names).map { [$0.artist, $0.title] }
        }
        expectEqual(split(nil, "某歌手 - 某首歌", ["别的.mp3", "某歌手 - 某首歌.flac"]), ["某歌手", "某首歌"], "iPad foobar 没标签: 按开着的文件名拆")
        expectEqual(split(" ", "03 - 某首歌", ["03 - 某首歌.flac"]), ["", "某首歌"], "iPad foobar 没标签: 音轨号去掉")
        expectEqual(split("某歌手", "某专辑 - 某首歌", ["某专辑 - 某首歌.flac"]), nil, "iPad foobar 没标签: 报了歌手的不拆")
        expectEqual(split(nil, "某首歌 - Live", ["track.flac"]), nil, "iPad foobar 没标签: 歌名不是文件名的不拆")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("foobar-mobile-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let title = "某歌手 - 某首歌 \(UUID().uuidString)"
        let song = String(title.dropFirst("某歌手 - ".count))
        let file = folder.appendingPathComponent(title + ".flac")
        try? Data("not audio".utf8).write(to: file)
        let handle = try? FileHandle(forReadingFrom: file)
        func names(playing: Bool) -> [String?]? {
            var s = MediaControlSnapshot.forReplay(title: title, artist: "", album: "", duration: 12, elapsedTime: 1, playing: playing,
                                                   playbackRate: 1, bundleIdentifier: mac, anchorElapsedTime: 0)
            s.processIdentifier = Int(getpid())
            return O.applied(to: s).map { [$0.artist, $0.title] }
        }
        reporting(M.bundleID)
        expectEqual(names(playing: false), ["", title], "iPad foobar 没标签: 暂停着、没认出过的不问进程")
        expectEqual(names(playing: true), ["某歌手", song], "iPad foobar 没标签: 在放时按进程开着的文件名换到快照上")
        expectEqual(O.identity(bundleID: mac, rawArtist: "", rawTitle: title)?.title, song, "iPad foobar 没标签: 封面载荷按同一份身份算曲目")
        expectEqual([O.currentFilePath(bundleID: mac, artist: "某歌手", title: song), O.currentFilePath(bundleID: mac, rawArtist: "", rawTitle: title),
                     O.playingFilePath(bundleID: mac, rawArtist: "", rawTitle: title)], [nil, nil, nil],
                    "iPad foobar 没标签: 它容器里的路径不交出去、不拿来读封面")
        try? handle?.close()
        expectEqual(names(playing: false), ["某歌手", song], "iPad foobar 没标签: 暂停后文件关了,歌手歌名不变回去")

        // 同一首 Mac 版记过文件,再由 iPad 版报:那份路径也不交。
        let again = try? FileHandle(forReadingFrom: file)
        reporting(mac)
        expectEqual(names(playing: true), ["某歌手", song], "iPad foobar 没标签: Mac 版照旧按开着的文件认")
        let macPaths = { [O.currentFilePath(bundleID: mac, artist: "某歌手", title: song), O.currentFilePath(bundleID: mac, rawArtist: "", rawTitle: title),
                          O.playingFilePath(bundleID: mac, rawArtist: "", rawTitle: title)].map { $0 != nil } }
        expectEqual(macPaths(), [true, true, true], "iPad foobar 没标签: Mac 版照旧交路径")
        reporting(M.bundleID)
        expectEqual(macPaths(), [false, false, false], "iPad foobar 没标签: 换成 iPad 版报,Mac 版记下的路径不交")
        try? again?.close()
    }

    // ---- 恢复播放的锚点 ----
    // 真机录到的数:暂停在 7.143699 秒,2.2 秒后恢复,先报在放、锚点还是暂停那份,94 毫秒后换上新时刻。中间读到一次就会把暂停那份记成在放的锚点。
    do {
        let clientSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
        func micros(_ seconds: Double) -> String { MediaControlMicros.timestampPrefix + String(Int64((seconds * 1_000_000).rounded())) }
        let paused = 1_798_357_012.840831, resumed = 1_798_357_015.079805
        func stale(_ client: String, elapsed: Double, at ts: Double, lastElapsed: Double, lastAt: Double) -> Bool {
            reporting(client)
            let last = MediaControlClient.PlayingAnchor(track: "Lyrimuse测试 两版本|Variant Click B", elapsed: lastElapsed, timestamp: micros(lastAt),
                                                        instant: Date(timeIntervalSince1970: lastAt))
            return MediaControlClient.isStaleAnchorRepublish(last: last, track: last.track, elapsed: elapsed, timestamp: micros(ts), duration: 60,
                                                             bundleID: M.anchorPlayer(client), now: Date(timeIntervalSince1970: ts + 0.28))
        }
        expectEqual(stale(M.bundleID, elapsed: 7.143699, at: resumed, lastElapsed: 7.143699, lastAt: paused), false,
                    "iPad foobar 恢复: 补来的锚点跟暂停那份同值,照收,暂停的 2.2 秒不算进位置(真机样本)")
        expectEqual(stale(mac, elapsed: 7.143699, at: resumed, lastElapsed: 7.143699, lastAt: paused), true,
                    "iPad foobar 恢复: Mac 版的判法不变")
        expectEqual(stale(M.bundleID, elapsed: 0, at: paused + 0.5, lastElapsed: 0, lastAt: paused), true,
                    "iPad foobar 恢复: 开播后随封面重报的 0 秒锚点照旧不收")
        expectEqual(stale(M.bundleID, elapsed: 0.05, at: paused + 0.55, lastElapsed: 0, lastAt: paused), true,
                    "iPad foobar 恢复: 随封面重报、位置零点几秒的那种照旧不收")
        expectEqual([M.anchorPlayer(M.bundleID), M.anchorPlayer(mac), M.anchorPlayer(NetEaseIPadNowPlaying.bundleID), M.anchorPlayer(nil)],
                    [mac, mac, NetEaseIPadNowPlaying.bundleID, nil], "iPad foobar 恢复: 只把 iPad 版 foobar2000 换成 Mac 版,别家原样")
        expectEqual(sourceHas(clientSource, "bundleID: FoobarMobileNowPlaying.anchorPlayer(raw.bundleIdentifier), now: sampledAt)"), true,
                    "iPad foobar 恢复: 判重发那一处传的是换过的 bundle id")
        reporting(mac)
    }

    // ---- 占位图 ----
    do {
        expectEqual(KnownPlaceholderArtwork.entries.filter { $0.player == M.bundleID }.map { [String($0.byteCount), $0.sha256Hex] },
                    [["29202", "bc20d1372fd5c0898dbe45acf106d8e92b81397e51d4b39b1bcf42a0f0051221"]], "iPad foobar 封面: 音符占位图登记了一张")
    }
}
