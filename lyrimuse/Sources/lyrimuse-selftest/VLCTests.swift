import Foundation
import LyrimuseCore

private typealias C = MusicPlaybackController
private typealias H = VLCPlayhead
private typealias I = VLCPlayerInfo
private typealias M = VLCMenuControl
private typealias P = VLCPlaylist

/// VLC:整秒锚点的起点区间与位置那块表(开播沿用文件名那一帧、0 秒读数只当下界、暂停按信号推、恢复那一拍原样重报不开段、
/// 改速接上前一段、循环回到开头)、视频与文件名那一帧的判定、脚本控制与音量换算、菜单里的随机 / 循环、播放列表待播、
/// 登记与接线契约。数照真机录到的锚点时序(16 章 VLC 一节)。
@MainActor
func runVLCTests() {
    let t0 = Date(timeIntervalSinceReferenceDate: 2000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }
    let lead = H.leadSecs

    // ---- 一份读数框出的区间 ----
    do {
        let a = H.Anchor(track: "t", elapsed: 5, at: at(10), playing: true, rate: 1)
        let span = H.interval(a)
        expectEqual([near(span.lo.timeIntervalSince(t0), 4), near(span.hi.timeIntervalSince(t0), 5)], [true, true],
                    "VLC 表: 整秒 5 在 10 秒报的,起点在 (4, 5]")
        let fast = H.interval(H.Anchor(track: "t", elapsed: 6, at: at(10), playing: true, rate: 1.5))
        expectEqual([near(fast.lo.timeIntervalSince(t0), 10 - 7 / 1.5), near(fast.hi.timeIntervalSince(t0), 6)], [true, true],
                    "VLC 表: 倍速时整秒按速率折回墙钟")
        let zero = H.interval(H.Anchor(track: "t", elapsed: 0, at: at(10), playing: true, rate: 1))
        expectEqual([near(zero.lo.timeIntervalSince(t0), 9), near(zero.hi.timeIntervalSince(t0), 10 + H.zeroAnchorSlackSecs)],
                    [true, true], "VLC 表: 0 秒读数可能在钟走起来之前就发了,上界放宽")
    }

    // ---- 开播:沿用文件名那一帧、逐份收窄(p04 开播那一段,真值 1.225) ----
    do {
        func a(_ el: Double, _ t: Double, _ track: String = "Lyrimuse测试 VLC|VLC咔哒对时") -> H.Anchor {
            H.Anchor(track: track, elapsed: el, at: at(t), playing: true, rate: 1)
        }
        var c = H.advance(nil, anchor: a(0, 1.100, "|VLCClick.flac"), fileNameTitle: true, now: at(1.13))
        expectEqual([c.kind == .start, c.fileNameTitle], [true, true], "VLC 表: 文件名那一帧也是开播")
        c = H.advance(c, anchor: a(0, 1.631), now: at(1.64))
        expectEqual([c.kind == .start, c.startAt == at(1.100), c.anchors == 2, c.fileNameTitle], [true, true, true, false],
                    "VLC 表: 标签那份接着来算同一次开播,开播时刻沿用文件名那一帧")
        let late = H.advance(H.advance(nil, anchor: a(0, 1.100, "|VLCClick.flac"), fileNameTitle: true, now: at(1.1)),
                             anchor: a(0, 3.0), now: at(3.0))
        expectEqual(late.startAt, at(3.0), "VLC 表: 隔了 1.5 秒以上才来的标签那份另起开播")
        for (el, t) in [(1.0, 3.356), (3, 5.026), (5, 6.699), (6, 8.373), (8, 10.045), (10, 11.716)] {
            c = H.advance(c, anchor: a(el, t), now: at(t + 0.01))
        }
        let truth = 12.0 - 1.225
        let err = H.position(c, now: at(12)) - truth
        expectEqual(abs(err) < 0.2, true, "VLC 表: 开播那一段收敛后对真值差不到 0.2 秒(\(err))")
        expectEqual([c.kind == .start, c.anchors == 8, H.isPrecise(c)], [true, true, true], "VLC 表: 一段里接得上的都并进来,收窄后标准")
        let width = c.hi.timeIntervalSince(c.lo)
        expectEqual(width < 0.35, true, "VLC 表: 1.67 秒一报的文件区间收到约三分之一秒(\(width))")
    }

    // ---- 暂停:按暂停信号推;恢复那一拍原样重报的那份不开段 ----
    do {
        let track = "a|b"
        func a(_ el: Double, _ t: Double, playing: Bool = true) -> H.Anchor {
            H.Anchor(track: track, elapsed: el, at: at(t), playing: playing, rate: 1)
        }
        var c = H.advance(nil, anchor: a(61, 24.0), now: at(24))
        for (el, t) in [(62.0, 25.6), (64, 27.3), (66, 28.9), (67, 30.6), (69, 32.3)] {
            c = H.advance(c, anchor: a(el, t), now: at(t))
        }
        let before = H.position(c, now: at(34.1))
        c = H.advance(c, anchor: a(69, 32.3, playing: false), pauseAt: at(34.1), now: at(34.2))
        expectEqual([c.playing, near(c.pausedPosition ?? 0, before)], [false, true],
                    "VLC 表: 暂停时最后一份读数已过去 1.8 秒,停住的位置照表推到暂停信号那一刻(不退成那一秒的中点)")
        expectEqual(near(H.position(c, now: at(40)), before), true, "VLC 表: 暂停着位置不走")
        var rawResume = a(69, 32.3)
        rawResume.at = at(32.3).addingTimeInterval(0.000001)
        let mixedResume = H.advance(c, anchor: rawResume, now: at(37.08))
        expectEqual([mixedResume.kind == .resume, mixedResume.anchors == 0, near(H.position(mixedResume, now: at(37.08)), before)],
                    [true, true, true], "VLC 表: 单问那份原样重报(时刻是原始浮点、差 1 微秒)照样从停住处接着走、不开段")
        var farReading = rawResume
        farReading.at = at(32.3).addingTimeInterval(0.00001)
        expectEqual([H.sameReading(a(69, 32.3), rawResume), H.sameReading(a(69, 32.3), farReading)], [true, false],
                    "VLC 表: 时刻差不到 2 微秒是同一份读数,差 10 微秒不是")
        // 恢复:先原样重报暂停前那份(在放翻成真、时刻还是旧的)
        c = H.advance(c, anchor: a(69, 32.3), now: at(37.08))
        expectEqual([c.playing, c.kind == .resume, c.anchors == 0], [true, true, true], "VLC 表: 原样重报那份从停住处接着走、不开段")
        expectEqual(near(H.position(c, now: at(37.08)), before, 1e-6), true, "VLC 表: 恢复那一刻接上停住的位置")
        // 0.005 秒后带新时刻的那份到
        c = H.advance(c, anchor: a(71, 37.085), now: at(37.09))
        expectEqual([c.kind == .resume, c.anchors == 1, near(c.hi.timeIntervalSince(c.lo), 1, 1e-9)], [true, true, true],
                    "VLC 表: 带新时刻的那份开恢复那一段(区间按这一份重开,不跟接着走的那一点并)")
        let paused = H.pausedPosition(estimated: 75.2, reported: 69, sinceReading: 1.8)
        let seekedWhilePaused = H.pausedPosition(estimated: 75.2, reported: 50, sinceReading: 1.8)
        expectEqual([near(paused, 75.2) == false, near(seekedWhilePaused, 50.5)], [true, true],
                    "VLC 表: 推出来的超出那份读数之后可能走到的范围(暂停着跳转)取那一秒的中点")
        expectEqual(near(H.pausedPosition(estimated: 70.5, reported: 69, sinceReading: 1.8), 70.5), true,
                    "VLC 表: 落在范围里就用推的")
    }

    // ---- 停着时 Lyrimuse 自己发跳转:停在目标上,不退成那一秒的中点(真机:目标 72.6 读回 72,屏上 72.5 亮的是上一句)----
    do {
        func a(_ el: Double, _ t: Double, playing: Bool = false) -> H.Anchor {
            H.Anchor(track: "a|b", elapsed: el, at: at(t), playing: playing, rate: 1)
        }
        let running = H.advance(H.advance(nil, anchor: a(77, 0, playing: true), now: at(0)), anchor: a(78, 0.9, playing: true), now: at(0.9))
        let stopped = H.advance(running, anchor: a(78, 0.9), pauseAt: at(1.4), now: at(1.5))
        func position(_ c: H.Clock) -> Double { H.position(c, now: at(60)) }
        let sameSecond = H.sought(stopped, to: 78.44)
        expectEqual([near(position(sameSecond), 78.44), near(position(H.advance(sameSecond, anchor: a(78, 0.9), now: at(2))), 78.44),
                     near(position(H.advance(sameSecond, anchor: a(78, 2.1), now: at(2.2))), 78.44)], [true, true, true],
                    "VLC 暂停中自己跳转: 目标跟原来同一秒,读数不变也停在目标上")
        let back = H.advance(H.sought(stopped, to: 72.63), anchor: a(72, 2.1), now: at(2.2))
        expectEqual([near(position(back), 72.63), near(position(H.advance(back, anchor: a(72, 2.1), now: at(9))), 72.63)], [true, true],
                    "VLC 暂停中自己跳转: 读回目标那一秒就停在目标上")
        let late = H.advance(H.sought(H.sought(stopped, to: 72.63), to: 65.21), anchor: a(72, 2.1), now: at(2.2))
        expectEqual(near(position(H.advance(late, anchor: a(65, 2.4), now: at(2.5))), 65.21), true,
                    "VLC 暂停中自己跳转: 连着跳,前一次的读数晚到不影响后一次停在目标上")
        expectEqual(near(position(H.advance(back, anchor: a(30, 3), now: at(3.1))), 30.5), true,
                    "VLC 暂停中自己跳转: 之后在 VLC 里拖到别处,照旧取那一秒的中点")
        let resumed = H.advance(back, anchor: a(72, 2.1, playing: true), now: at(20))
        expectEqual([resumed.kind == .resume, near(H.position(resumed, now: at(20)), 72.63), resumed.soughtPosition == nil], [true, true, true],
                    "VLC 暂停中自己跳转: 恢复从目标接着走,目标作废")
        expectEqual(H.sought(running, to: 20), running, "VLC 自己跳转: 在放时不动表,照读数开新段")
        let source = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private func applySentSeek(seconds: Double, clampedMs: Int, now: Date) {", in: source),
                              "if lastSnapshot?.bundleIdentifier == VLCPlayhead.bundleID { VLCPlayhead.noteOwnSeek(to: seconds) }"), true,
                    "VLC 自己跳转接线: 发出去就告诉位置表")
        for owner in ["BodianPlayhead", "CogPlayhead"] {
            expectEqual(sourceHas(sourceBody("private func applySentSeek(seconds: Double, clampedMs: Int, now: Date) {", in: source),
                                  "if lastSnapshot?.bundleIdentifier == \(owner).bundleID { \(owner).noteOwnSeek(to: seconds) }"), true,
                        "自己跳转接线: 发出去就告诉位置表(\(owner))")
        }
        expectEqual(sourceHas(sourceBody("private func applySentSeek(seconds: Double, clampedMs: Int, now: Date) {", in: source),
                              "if lastSnapshot?.bundleIdentifier == PlaybackPlayer.pinePlayer.bundleIdentifier { PinePlayhead.noteOwnSeek(to: seconds, at: now) }"), true,
                    "自己跳转接线: 发出去就告诉位置表(PinePlayhead)")
    }

    // ---- 跳转、改速、循环回到开头 ----
    do {
        let track = "a|b"
        func a(_ el: Double, _ t: Double, rate: Double = 1) -> H.Anchor {
            H.Anchor(track: track, elapsed: el, at: at(t), playing: true, rate: rate)
        }
        var c = H.advance(nil, anchor: a(10, 0), now: at(0))
        c = H.advance(c, anchor: a(11, 1.6), now: at(1.6))
        c = H.advance(c, anchor: a(40, 2.2), now: at(2.2))
        expectEqual([c.kind == .seek, c.anchors == 1], [true, true], "VLC 表: 接不上的整秒(跳转)开新段")
        let mid = c.lo.addingTimeInterval(c.hi.timeIntervalSince(c.lo) / 2)
        expectEqual(H.start(c), mid, "VLC 表: 跳转那一段起点取区间中点")
        // 改速:接上改速前那段推到这一刻的位置
        let before = H.position(c, now: at(4.0))
        c = H.advance(c, anchor: a(41, 4.0, rate: 1.5), now: at(4.0))
        expectEqual([c.kind == .rate, c.prior != nil], [true, true], "VLC 表: 速率变了开改速那一段")
        expectEqual(abs(H.position(c, now: at(4.0)) - before) < 0.6, true, "VLC 表: 改速那一拍位置接得上(夹进新区间)")
        expectEqual(near(H.position(c, now: at(5.0)) - H.position(c, now: at(4.0)), 1.5), true, "VLC 表: 改速后按新速率走")
        // 循环回到开头:同一首、整秒回到 0、之前已经放了 2 秒以上
        var loop = H.advance(nil, anchor: a(18, 0), now: at(0))
        loop = H.advance(loop, anchor: a(19, 1), now: at(1))
        loop = H.advance(loop, anchor: a(0, 2.5), now: at(2.5))
        expectEqual([loop.kind == .start, loop.startAt == at(2.5)], [true, true], "VLC 表: 同一首回到 0 秒算重新开播")
        // 同一份读数(轮询和事件流各送一次)不重复算
        let same = H.advance(loop, anchor: a(0, 2.5), now: at(2.6))
        expectEqual(same, loop, "VLC 表: 同一份读数只算一次")
        // 换歌
        let other = H.advance(loop, anchor: H.Anchor(track: "c|d", elapsed: 0, at: at(9), playing: true, rate: 1), now: at(9))
        expectEqual([other.kind == .start, other.anchors == 1, other.startAt == at(9)], [true, true, true], "VLC 表: 换了一首重新开播")
        // 第一次见到时它在暂停着
        let joinedPaused = H.advance(nil, anchor: H.Anchor(track: "e|f", elapsed: 42, at: at(0), playing: false, rate: 1), now: at(1))
        expectEqual([joinedPaused.playing, near(H.position(joinedPaused, now: at(5)), 42.5)], [false, true],
                    "VLC 表: 中途看到的暂停取那一秒的中点")
    }
    expectEqual(near(H.position(H.Clock(anchor: H.Anchor(track: "t", elapsed: 3, at: at(5), playing: true, rate: 1), kind: .seek,
                                        rate: 1, lo: at(1.5), hi: at(2.5), playing: true), now: at(6)), 4.05), true,
                "VLC 表: 位置 = 现在 − 区间中点,再整体提前 0.05 秒")
    expectEqual(lead, 0.05, "VLC 表: 整体提前 0.05 秒(七轮录音回放下来中位最接近 0)")
    // 开播那一段:起点取第一份读数的时刻跟中点的平均,再夹进区间
    let startClock = H.Clock(anchor: H.Anchor(track: "t", elapsed: 0, at: at(1), playing: true, rate: 1), kind: .start, rate: 1,
                             lo: at(0.5), hi: at(1.3), startAt: at(1), playing: true)
    expectEqual(near(H.start(startClock).timeIntervalSince(t0), 0.95), true, "VLC 表: 开播段起点 = (第一份读数时刻 + 区间中点) / 2")
    var clamped = startClock
    clamped.startAt = at(3)
    expectEqual(near(H.start(clamped).timeIntervalSince(t0), 1.3), true, "VLC 表: 开播段起点夹进区间")

    // ---- 文件名那一帧与视频 ----
    do {
        expectEqual([I.mediaExtension(of: "VLCClick.flac"), I.mediaExtension(of: "Lyrimuse测试 VLC - VLC无标签.mp3"),
                     I.mediaExtension(of: "VLC测试视频.mp4"), I.mediaExtension(of: "a.MKV"), I.mediaExtension(of: "Mr. Brightside"),
                     I.mediaExtension(of: "歌名")],
                    ["flac", "mp3", "mp4", "mkv", nil, nil], "VLC 文件名: 只认媒体扩展名(歌名里的句点不算)")
        expectEqual([H.isFileNameTitle(title: "VLCClick.flac", artist: ""), H.isFileNameTitle(title: "VLCClick.flac", artist: "X"),
                     H.isFileNameTitle(title: "VLC咔哒对时", artist: nil)], [true, false, false],
                    "VLC 文件名: 带扩展名、没有歌手的才算没读标签那一帧")
        let first = I.verdict(title: "VLCClick.flac", artist: "", video: false, previous: nil, now: at(0))
        let still = I.verdict(title: "VLCClick.flac", artist: "", video: false, previous: first.sighting, now: at(0.9))
        let settled = I.verdict(title: "VLCClick.flac", artist: "", video: false, previous: still.sighting, now: at(1.0))
        expectEqual([first.verdict, still.verdict, settled.verdict], [.loading, .loading, .song],
                    "VLC 文件名: 文件名那一帧头 1 秒按在加载,一直这样报就是没写标签的文件")
        let tagged = I.verdict(title: "VLC咔哒对时", artist: "Lyrimuse测试 VLC", video: false, previous: first.sighting, now: at(0.5))
        expectEqual([tagged.verdict == .song, tagged.sighting == nil], [true, true], "VLC 文件名: 标签那份来了照常、记录清掉")
        let mv = I.verdict(title: "VLC测试MV", artist: "Lyrimuse测试 VLC", video: true, previous: nil, now: at(0))
        let bareVideo = I.verdict(title: "VLC测试视频.mp4", artist: "", video: true, previous: nil, now: at(0))
        let bareVideoLater = I.verdict(title: "VLC测试视频.mp4", artist: "", video: true, previous: bareVideo.sighting, now: at(1.2))
        expectEqual([mv.verdict, bareVideo.verdict, bareVideoLater.verdict], [.video, .loading, .video],
                    "VLC 视频: 写了标签的 MV 照样不当歌;没写标签的视频过了按住那 1 秒才判")
        expectEqual(I.verdict(title: "电台", artist: "", video: nil, previous: nil, now: at(0)).verdict, .song,
                    "VLC 视频: 没有开着的媒体文件(网络流)不按这条判")
        expectEqual([I.isRadio(title: "Lyrimuse Test Radio", artist: "", duration: nil),
                     I.isRadio(title: "Lyrimuse Test Radio", artist: "", duration: 0),
                     I.isRadio(title: "VLCClick-mp3.mp3", artist: "", duration: nil),
                     I.isRadio(title: "VLC咔哒mp3", artist: "Lyrimuse测试 VLC", duration: nil),
                     I.isRadio(title: "Lyrimuse测试 VLC - VLC无标签.mp3", artist: "", duration: 20)],
                    [true, true, false, false, false],
                    "VLC 电台: 没有时长又没有歌手的是只报台名的电台;没读标签那一帧、有歌手的网络流、有时长的不算")
        var probed: [String] = []
        let video = { (p: String) -> Bool in probed.append(p); return p.hasSuffix("MV.mp4") }
        expectEqual([I.isVideoFile(path: "/x/a.mkv", hasVideoTrack: video), I.isVideoFile(path: "/x/VLC测试MV.mp4", hasVideoTrack: video),
                     I.isVideoFile(path: "/x/song.m4a", hasVideoTrack: video), I.isVideoFile(path: "/x/song.mp4", hasVideoTrack: video),
                     I.isVideoFile(path: "/x/song.flac", hasVideoTrack: video)],
                    [true, true, false, false, false], "VLC 视频: 只用于视频的扩展名直接算,MP4 家族看画面轨")
        expectEqual(probed, ["/x/VLC测试MV.mp4", "/x/song.mp4"], "VLC 视频: 只有 MP4 家族才读盘看画面轨")
        expectEqual(I.playingMediaPath(["/usr/lib/a.dylib", "/x/Music/VLCClick.flac", "/x/prefs.plist"]), "/x/Music/VLCClick.flac",
                    "VLC 视频: 开着的文件里挑媒体文件")
        expectEqual(I.playingMediaPath(["/usr/lib/a.dylib"]), nil, "VLC 视频: 没有开着的媒体文件为 nil")
        // MKA 是音频、MKV 是视频(02 章决策 342)。
        expectEqual([I.mediaExtension(of: "VLC格式 MKA.mka"), I.mediaExtension(of: "a.MKA")], ["mka", "mka"],
                    "VLC MKA: 认作媒体扩展名")
        expectEqual([I.isVideoFile(path: "/x/VLC格式 MKA.mka", hasVideoTrack: { _ in true }),
                     I.isVideoFile(path: "/x/a.mkv", hasVideoTrack: { _ in false })], [false, true],
                    "VLC MKA: mka 按音频、不读盘看画面轨;mkv 仍按视频")
        expectEqual([I.titleIsVideo(title: "VLC格式 MKA.mka", artist: ""), H.isFileNameTitle(title: "VLC格式 MKA.mka", artist: "")],
                    [false, true], "VLC MKA: 文件名那一帧按在加载、不算视频")
        expectEqual(I.playingMediaPath(["/usr/lib/a.dylib", "/m/VLC格式 MKA.mka", "/x/prefs.plist"]), "/m/VLC格式 MKA.mka",
                    "VLC MKA: 开着的 mka 算正在放的媒体文件")
        expectEqual(PlayerOpenFile.matchingOpenFile(paths: ["/m/VLC格式 MKA.mka"], artist: "", title: "VLC格式 MKA", duration: 20,
                                                    foobar: false, baseName: false, skipsWhenCacheMatches: false, tags: { _ in nil }),
                    .file(identity: nil, path: "/m/VLC格式 MKA.mka"),
                    "VLC MKA: 读不出标签时按去掉扩展名的文件名认开着的 mka")
        expectEqual(PlayerOpenFile.matchingOpenFile(paths: ["/m/VLC格式 MKV.mkv"], artist: "", title: "VLC格式 MKV", duration: 20,
                                                    foobar: false, baseName: false, skipsWhenCacheMatches: false, tags: { _ in nil }),
                    .none, "VLC MKA: mkv 的扩展名不当音频扩展名去掉")
        expectEqual(PlayerOpenFile.fileNameIdentity(reportedArtist: "", reportedTitle: "Lyrimuse测试 VLC - 无标签.mka",
                                                    fileName: "Lyrimuse测试 VLC - 无标签.mka", duration: nil).map { [$0.artist, $0.title] },
                    ["Lyrimuse测试 VLC", "无标签"],
                    "VLC MKA: 没写标签的 mka 报成文件名时照样拆出歌手歌名")
        // 视频放完时 VLC 已经关掉它、开着下一首,报的还是视频那一帧(02 章决策 339)。
        let tags: [String: (title: String, duration: Double?)] = [
            "/m/VLCClick-m4a.m4a": ("VLC咔哒m4a", 60), "/m/VLC测试MV.mp4": ("VLC测试MV", 30.02), "/m/无标签.m4a": ("", 60),
            "/m/同名音频.flac": ("VLC测试MV", 241), "/m/没时长.ogg": ("别的歌", nil),
        ]
        let read = { (p: String) -> (title: String, duration: Double?)? in tags[p] }
        expectEqual([I.fileIsThisTrack(path: "/m/VLCClick-m4a.m4a", title: "VLC测试视频.mp4", artist: "", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/VLC测试视频.mp4", title: "VLC测试视频.mp4", artist: "", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/vlc测试视频.MP4", title: "VLC测试视频.mp4", artist: nil, duration: nil, tags: read)],
                    [false, true, true], "VLC 视频: 文件名那一帧按文件名认开着的文件是不是这一首(不分大小写)")
        expectEqual([I.fileIsThisTrack(path: "/m/VLCClick-m4a.m4a", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/无标签.m4a", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/VLC测试MV.mp4", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/同名音频.flac", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/别的.mp4", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/没时长.ogg", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 30, tags: read),
                     I.fileIsThisTrack(path: "/m/VLCClick-m4a.m4a", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: nil, tags: read),
                     I.fileIsThisTrack(path: "/m/VLCClick-m4a.m4a", title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: 59, tags: read)],
                    [false, false, true, true, true, true, true, true],
                    "VLC 视频: 写了标签的,歌名对不上且时长差 1.5 秒以上才不是这一首;读不出文件、没有时长当是")
        expectEqual([I.titleIsVideo(title: "VLC测试视频.mkv", artist: ""), I.titleIsVideo(title: "VLC测试视频.mp4", artist: ""),
                     I.titleIsVideo(title: "VLC测试视频.mkv", artist: "某人"), I.titleIsVideo(title: "VLCClick.flac", artist: nil)],
                    [true, false, false, false], "VLC 视频: 文件名那一帧只用于视频的扩展名不看文件就算")
        expectEqual([I.videoInput(titleIsVideo: true, file: false, remembered: false),
                     I.videoInput(titleIsVideo: false, file: false, remembered: true),
                     I.videoInput(titleIsVideo: false, file: true, remembered: false),
                     I.videoInput(titleIsVideo: false, file: nil, remembered: true),
                     I.videoInput(titleIsVideo: false, file: nil, remembered: false)],
                    [true, false, true, true, nil],
                    "VLC 视频: 开着的文件是这一首就看它(同名同歌手的音频照当歌);不是这一首或没开着,认出过的照算视频")
        let ended = I.verdict(title: "VLC测试视频.mp4", artist: "", video: I.videoInput(titleIsVideo: false, file: nil, remembered: true),
                              previous: bareVideoLater.sighting, now: at(31))
        expectEqual(ended.verdict, .video, "VLC 视频: 放完那一帧开着的是下一首,照算视频、不当歌报给引擎")
        let classifier = sourceBody("public static func classify(_ snapshot: MediaControlSnapshot, now: Date = Date()) -> Verdict {",
                                    in: (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                                        .appendingPathComponent("LyrimuseCore/Local/VLCPlayerInfo.swift"), encoding: .utf8)) ?? "")
        expectEqual([sourceHas(classifier, "fileIsThisTrack(path: open.path, title: snapshot.title, artist: snapshot.artist, duration: snapshot.duration,\ntags: cachedTags(path:)) ? open : nil"),
                     sourceHas(classifier, "let video = videoInput(titleIsVideo: titleIsVideo(title: snapshot.title, artist: snapshot.artist), file: file?.video,\nremembered: videoTracks.withLock { $0.contains(key) })"),
                     sourceHas(classifier, "if result == .video, file != nil {\nvideoTracks.withLock")],
                    [true, true, true], "VLC 视频: 只拿是这一首的那个文件判、只按它记下认出过的视频")
        expectEqual([VLCPlaylist.track(VLCPlaylist.Row(title: "VLC测试MV", artist: "Lyrimuse测试 VLC", duration: "00:30"),
                             rememberedVideo: ["Lyrimuse测试 VLC|VLC测试MV"]).artist,
                     VLCPlaylist.track(VLCPlaylist.Row(title: "VLC咔哒短", artist: "Lyrimuse测试 VLC", duration: "00:20"),
                             rememberedVideo: ["Lyrimuse测试 VLC|VLC测试MV"]).artist],
                    ["", "Lyrimuse测试 VLC"], "VLC 待播: 这次运行里认出过是视频的那一首(写了标签的 MV)歌手留空、不预取")
    }

    // ---- 播客单集:主窗口列的是播客单集、选中的那一行就是这一首(02 章决策 345) ----
    do {
        expectEqual([P.showsPodcasts(siblingImageDescriptions: ["topbar background"]),
                     P.showsPodcasts(siblingImageDescriptions: ["topbar background", "topbar background"]),
                     P.showsPodcasts(siblingImageDescriptions: [])],
                    [false, true, false], "VLC 播客: 顶栏底图只有一张是播放列表,订阅条那张也在才是播客单集(真机 3.0.24 两种视图的树)")
        expectEqual([P.showsPlaylist(firstPlaylistRow: 1, selected: 1), P.showsPlaylist(firstPlaylistRow: 1, selected: 2),
                     P.showsPlaylist(firstPlaylistRow: 1, selected: 9), P.showsPlaylist(firstPlaylistRow: 1, selected: nil),
                     P.showsPlaylist(firstPlaylistRow: nil, selected: 2)],
                    [true, false, false, true, true],
                    "VLC 待播: 侧栏选中第一行带播放列表图标的才是播放列表;媒体库(同图标第二行)、Podcast 等不读;没选中 / 没那张图标照旧读(02 章决策 347)")
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let menuSource = (try? String(contentsOfFile: sourceRoot.appendingPathComponent("LyrimuseCore/Local/VLCMenuControl.swift").path, encoding: .utf8)) ?? ""
        expectEqual([sourceHas(menuSource, "public static let playlistSidebarImage = \"mv sidebar playlist\""),
                     sourceHas(sourceBody("public static func queueReply()", in: menuSource),
                               "guard !table.podcastView, table.playlistView else { return QueueReply(tracks: [], repeating: nil, current: nil) }"),
                     sourceHas(sourceBody("static func readRows()", in: menuSource),
                               "guard !table.podcastView, table.playlistView else { return ([], nil, table.podcastView, table.playlistView) }")],
                    [true, true, true], "VLC 待播 接线: 不是播放列表那一页时一行都不读、不交")
        let episode = P.Row(title: "VLC播客第1集", artist: "Lyrimuse测试 VLC播客", duration: "00:30")
        expectEqual([I.isPodcastEpisode(podcastView: true, selected: episode, title: "VLC播客第1集", duration: 30),
                     I.isPodcastEpisode(podcastView: true, selected: episode, title: " vlc播客第1集 ", duration: 31.5),
                     I.isPodcastEpisode(podcastView: true, selected: P.Row(title: "VLC播客第2集（无标签）", artist: "", duration: "00:00"),
                                        title: "VLC播客第2集（无标签）", duration: 30),
                     I.isPodcastEpisode(podcastView: true, selected: episode, title: "VLC播客第1集", duration: nil)],
                    [true, true, true, true], "VLC 播客: 选中那一行歌名对上、时长差 2 秒内或有一边没有时长,就是这一集")
        expectEqual([I.isPodcastEpisode(podcastView: false, selected: episode, title: "VLC播客第1集", duration: 30),
                     I.isPodcastEpisode(podcastView: true, selected: episode, title: "VLC咔哒mp3", duration: 60),
                     I.isPodcastEpisode(podcastView: true, selected: episode, title: "VLC播客第1集", duration: 36),
                     I.isPodcastEpisode(podcastView: true, selected: nil, title: "VLC播客第1集", duration: 30),
                     I.isPodcastEpisode(podcastView: true, selected: episode, title: nil, duration: 30),
                     I.isPodcastEpisode(podcastView: true, selected: P.Row(title: "", artist: "", duration: ""), title: "", duration: 30)],
                    [false, false, false, false, false, false],
                    "VLC 播客: 列的不是播客、播客页开着放播放列表里的歌(选中还停在之前那一集,真机)、时长对不上、没有选中行都不算")
        I.reset()
        func snap(_ title: String, _ artist: String, duration: Double = 30) -> MediaControlSnapshot {
            MediaControlSnapshot.forReplay(title: title, artist: artist, duration: duration, elapsedTime: 1, playing: true,
                                           bundleIdentifier: I.bundleID, anchorElapsedTime: 1)
        }
        func view(_ shown: Bool, _ row: P.Row?) -> (podcastView: Bool, selected: P.Row?)? { (shown, row) }
        var reads = 0
        let podcastView = { () -> (podcastView: Bool, selected: P.Row?)? in reads += 1; return view(true, episode) }
        let playlistView = { () -> (podcastView: Bool, selected: P.Row?)? in reads += 1; return view(false, nil) }
        let tagged = snap("VLC播客第1集", "Lyrimuse测试 VLC播客")
        expectEqual([I.podcastEpisode(tagged, now: at(0), read: podcastView), I.podcastEpisode(tagged, now: at(5), read: playlistView)],
                    [true, true], "VLC 播客: 认出过的那一首照算(用户切回播放列表页之后)")
        expectEqual(reads, 1, "VLC 播客: 认出过的不再读界面")
        let song = snap("VLC咔哒mp3", "Lyrimuse测试 VLC", duration: 60)
        reads = 0
        expectEqual([I.podcastEpisode(song, now: at(10), read: playlistView), I.podcastEpisode(song, now: at(11), read: playlistView),
                     I.podcastEpisode(song, now: at(12.5), read: playlistView)],
                    [false, false, false], "VLC 播客: 普通网络流照歌")
        expectEqual(reads, 2, "VLC 播客: 认不出的同一首 \(I.podcastRecheckSecs) 秒内不再读界面")
        let late = snap("VLC播客第3集", "")
        let lateRow = P.Row(title: "VLC播客第3集", artist: "", duration: "00:30")
        expectEqual([I.podcastEpisode(late, now: at(20), read: { view(true, P.Row(title: "VLC播客第2集", artist: "", duration: "00:30")) }),
                     I.podcastEpisode(late, now: at(21), read: { view(true, lateRow) }),
                     I.podcastEpisode(late, now: at(22.1), read: { view(true, lateRow) })],
                    [false, false, true], "VLC 播客: 选中那一行晚到时隔一会儿再看一次")
        I.reset()
        let local = { (path: String) in
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let classifier = sourceBody("public static func classify(_ snapshot: MediaControlSnapshot, now: Date = Date()) -> Verdict {",
                                    in: local("LyrimuseCore/Local/VLCPlayerInfo.swift"))
        expectEqual(sourceHas(classifier, "let key = snapshot.trackKey\nif !VLCPlayhead.isFileNameTitle(title: snapshot.title, artist: snapshot.artist),\nfile == nil || podcastTracks.withLock({ $0.contains(key) }), podcastEpisode(snapshot, now: now) {\nreturn .podcast"),
                    true, "VLC 播客: 开着的本机文件是这一首时不读界面;换到本机文件那一拍开着的是下一个文件、还在报这一集,照读(真机 19:17:20 漏过一帧)")
        expectEqual(sourceHas(local("LyrimuseCore/Local/VLCMenuControl.swift"), "guard !table.podcastView, table.playlistView else { return QueueReply(tracks: [], repeating: nil, current: nil) }"),
                    true, "VLC 播客: 表里是播客单集时待播一行都不交")
    }

    // ---- 脚本控制与音量 ----
    do {
        expectEqual([C.vlcControlScript(.playPause), C.vlcControlScript(.nextTrack), C.vlcControlScript(.previousTrack)],
                    ["tell application id \"org.videolan.vlc\" to play", "tell application id \"org.videolan.vlc\" to next",
                     "tell application id \"org.videolan.vlc\" to previous"],
                    "VLC 控制: 失焦时播放 / 暂停(它的 play 是切换)、上下首发它自己的脚本")
        expectEqual([C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                    directQueryFallback: .vlc, mediaControlCommand: "toggle-play-pause"),
                     C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                    directQueryFallback: .vlc, mediaControlCommand: "seek"),
                     C.controlRoute(exclusivelyAppleMusic: false, focusFallback: .vlc, focusHeldElsewhere: false,
                                    mediaControlCommand: "toggle-play-pause")],
                    [.vlcScript(.playPause), .withheld, .mediaControl],
                    "VLC 控制: 焦点被占时三个动作走脚本、跳转不发;焦点在它身上走 media-control")
        expectEqual(sourceHas(C.vlcResumeScript, "if not playing then play"), true, "VLC 继续播放: 没在放才按 play(它是切换)")
        let guarded = C.vlcGuardedScript("tell application id \"org.videolan.vlc\" to play")
        expectEqual([guarded.hasPrefix("if application id \"org.videolan.vlc\" is not running then\n    return \"\"\nend if\n"),
                     guarded.hasSuffix("return run script \"tell application id \\\"org.videolan.vlc\\\" to play\""),
                     C.vlcGuardedScript("a\\b").hasSuffix("return run script \"a\\\\b\"")],
                    [true, true, true], "VLC 脚本: 先判没在跑就返回,正文交给 run script 才编译(引号、反斜杠转义)")
        let controllerText = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift").path, encoding: .utf8)) ?? ""
        expectEqual([controllerText.components(separatedBy: "vlcRunningGuard + ").count - 1,
                     controllerText.components(separatedBy: "vlcGuardedScript(").count - 1],
                    [1, 6], "VLC 脚本: 读写音量、继续播放两条、失焦控制五处都经 vlcGuardedScript(连定义 6 处),不直接拼守卫(编译期会把没在跑的 VLC 拉起来)")
        expectEqual([C.vlcVolumePercent(scriptValue: 256), C.vlcVolumePercent(scriptValue: 128), C.vlcVolumePercent(scriptValue: 0),
                     C.vlcVolumePercent(scriptValue: 512)], [100, 50, 0, 100], "VLC 音量: 脚本的 256 是 100%,放大的报 100")
        expectEqual([C.vlcScriptVolume(percent: 100), C.vlcScriptVolume(percent: 50), C.vlcScriptVolume(percent: 0),
                     C.vlcScriptVolume(percent: 120)], [256, 128, 0, 256], "VLC 音量: 写入换回脚本的刻度、夹在 0~100")
        expectEqual([C.supportsExtendedControls(.vlc), C.supportsRepeatOne(.vlc), C.supportsFavorite(.vlc)], [true, true, false],
                    "VLC 控制: 音量、随机和两种循环,没有喜欢")
    }

    // ---- 随机 / 循环:菜单「播放」里三项按快捷键认、看勾读状态 ----
    do {
        let shift = M.shiftModifier
        // 3.0.24 简体界面「播放」菜单的快捷键(真机 menudump):播放 ⌘P、停止 ⌘.、录制、…、随机 ⌘Z、单曲循环、全部循环 ⌘L、A→B ⇧⌘L
        var play: [(char: String?, modifiers: Int?)] = [("P", 0), (".", 0), ("R", 2), (nil, nil), (nil, nil), (nil, nil), (nil, nil),
                                                        ("J", 0), (nil, nil), (nil, nil), (nil, nil), ("Z", 0), (nil, nil), ("L", 0),
                                                        ("L", shift), (nil, nil), (nil, nil)]
        expectEqual(M.shuffleIndex(keys: play), 11, "VLC 模式: ⌘L 往前隔一项是随机")
        play[11] = (nil, nil)
        expectEqual(M.shuffleIndex(keys: play), 11, "VLC 模式: 随机的快捷键被用户改掉也认得出")
        expectEqual([M.shuffleIndex(keys: [(nil, nil), (nil, nil), ("L", 0), ("L", 0)]),
                     M.shuffleIndex(keys: [(nil, nil), (nil, nil), ("L", 0)]),
                     M.shuffleIndex(keys: [(nil, nil), (nil, nil), ("L", 0), ("L", shift), (nil, nil), (nil, nil), ("L", 0), ("L", shift)])],
                    [nil, nil, nil], "VLC 模式: 后面不是 ⇧⌘L、到了末尾、不止一处都认不出")
        expectEqual([M.state(marks: ["✓", nil, nil]), M.state(marks: [nil, "✓", ""]), M.state(marks: ["✓", nil, "✓"]),
                     M.state(marks: [nil, nil, nil])],
                    [M.State(shuffle: true, repeating: .off), M.State(shuffle: false, repeating: .one),
                     M.State(shuffle: true, repeating: .all), M.State(shuffle: false, repeating: .off)],
                    "VLC 模式: 三项的勾读成随机开关和循环档")
        expectEqual([M.state(marks: [nil, "✓", "✓"]), M.state(marks: ["✓", nil])], [nil, nil],
                    "VLC 模式: 两种循环同时打勾、不是三项读不出")
        let states = [false, true].flatMap { s in [M.Repeat.off, .one, .all].map { M.State(shuffle: s, repeating: $0) } }
        expectEqual(states.map(M.mode), [.list, .repeatOne, .repeatAll, .shuffle, .repeatOne, .shuffle],
                    "VLC 模式: 单曲循环压过随机,其次随机、全部循环")
        expectEqual(states.map(M.queueRepeating), ["off", "one", "all", "shuffle", "one", "shuffle"],
                    "VLC 待播: 交给引擎的档跟显示的档同一个优先级")
        // 照它的菜单动作推:随机翻转;单曲循环打勾时关掉、没勾时切过去(清掉全部循环);全部循环同理。
        func pressing(_ s: M.State, _ items: [M.Item]) -> M.State {
            items.reduce(s) { s, item in
                var n = s
                switch item {
                case .shuffle: n.shuffle.toggle()
                case .repeatOne: n.repeating = s.repeating == .one ? .off : .one
                case .repeatAll: n.repeating = s.repeating == .all ? .off : .all
                }
                return n
            }
        }
        let targets = MusicPlaybackController.MusicPlaybackMode.allCases
        expectEqual(states.flatMap { s in targets.filter { M.mode(pressing(s, M.presses(for: $0, from: s))) != $0 } }, [],
                    "VLC 模式: 从哪一种状态切到哪一档,按完都是那一档")
        expectEqual(states.filter { !M.presses(for: M.mode($0), from: $0).isEmpty }, [M.State(shuffle: true, repeating: .one)],
                    "VLC 模式: 已经是这一档不按(只有随机加单曲循环那种会顺手关掉随机)")
        expectEqual([M.presses(for: .shuffle, from: M.State(shuffle: false, repeating: .one)),
                     M.presses(for: .shuffle, from: M.State(shuffle: false, repeating: .all)),
                     M.presses(for: .list, from: M.State(shuffle: true, repeating: .all))],
                    [[.shuffle, .repeatOne], [.shuffle], [.shuffle, .repeatAll]],
                    "VLC 模式: 开随机关掉单曲循环、全部循环留着;关成列表三项都关")
        expectEqual(M.options, [.shuffle, .repeatAll, .repeatOne], "VLC 模式: 随机和两种循环都能切")
    }

    // ---- 待播:主窗口播放列表的行换成曲目 ----
    do {
        expectEqual(P.track(P.Row(title: "VLC咔哒短", artist: "Lyrimuse测试 VLC", album: "VLC对时", duration: "00:20")),
                    PinePlaylist.Track(title: "VLC咔哒短", artist: "Lyrimuse测试 VLC", album: "VLC对时", duration: 20, file: ""),
                    "VLC 待播: 有标签的行照原样,时长换成秒")
        expectEqual(P.track(P.Row(title: "Lyrimuse测试 VLC - VLC无标签.mp3", artist: "", duration: "00:20")),
                    PinePlaylist.Track(title: "VLC无标签", artist: "Lyrimuse测试 VLC", album: "", duration: 20, file: ""),
                    "VLC 待播: 没写标签的那一行按文件名拆歌手歌名(跟真放到时一样)")
        expectEqual([P.track(P.Row(title: "VLC测试视频.mkv", artist: "某人", duration: "00:30")).artist,
                     P.track(P.Row(title: "VLC测试视频.mp4", artist: "", duration: "00:30")).artist],
                    ["", ""], "VLC 待播: 视频那一行、拆不出歌手的文件名歌手留空(引擎跳过)")
        expectEqual(P.track(P.Row(title: "长曲", artist: "某人", duration: "1:02:03")).duration, 3723, "VLC 待播: 时:分:秒")
        let gbk = P.track(P.Row(title: "±àÂë²âÊÔ¼òÌå", artist: "Lyrimuse²âÊÔ", duration: "00:25"))
        expectEqual([gbk.title, gbk.artist], ["编码测试简体", "Lyrimuse测试"],
                    "VLC 待播: GBK 标签报成的乱码照真放到时那样还原(真机列表里 VLCGBK.mp3 那一行原文)")
        let reply = P.QueueReply(tracks: [PinePlaylist.Track(title: "A", artist: "B", album: "", duration: 20, file: "")],
                                 repeating: "all", current: 0)
        expectEqual(PlayerQueryServer.encodedReply(reply),
                    #"{"current":0,"repeating":"all","tracks":[{"album":"","artist":"B","duration":20,"file":"","title":"A"}]}"#,
                    "VLC 待播: 交给引擎的键名(vlcqueue.go 的 vlcQueueReply)")
        expectEqual(PlayerQueryServer.encodedReply(P.QueueReply(tracks: [], repeating: nil, current: nil)), #"{"tracks":[]}"#,
                    "VLC 待播: 没有选中的行、读不出档时不写这两个键")
    }

    // ---- 没有辅助功能权限:不显示、不弹框 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let menuSource = sourceText("LyrimuseCore/Local/VLCMenuControl.swift")
        expectEqual([sourceHas(menuSource, "guard !SourceKnockout.isOut(.vlcMenu), let bar = MenuBarAX.menuBar(bundleID: bundleID) else { return nil }"),
                     sourceHas(menuSource, "guard !SourceKnockout.isOut(.vlcMenu), let app = MenuBarAX.application(bundleID: VLCMenuControl.bundleID) else { return nil }"),
                     sourceHas(sourceText("LyrimuseCore/Local/MenuTitleFavorite.swift"),
                               "guard AXIsProcessTrusted(), let pid = PlayerProcess.pid(bundleID: bundleID) else { return nil }"),
                     menuSource.contains("AXIsProcessTrustedWithOptions"), menuSource.contains("kAXTrustedCheckOptionPrompt")],
                    [true, true, true, false, false],
                    "VLC 模式: 菜单和列表都经 MenuBarAX 读(先判 AXIsProcessTrusted,不弹框),拔腿开关当没授权")
        expectEqual([PlaybackPlayer.vlc.needsAccessibilityPermission, PlaybackPlayer.vlc.accessibilityUse == nil,
                     Set<PlaybackPlayer>([.vlc]).playersNeedingAccessibility.isEmpty],
                    [false, true, true], "VLC 模式: 不进需要辅助功能的名单(设置页、引导页、体检都不提它)")
        SourceKnockout.set(.vlcMenu, out: true)
        expectEqual([VLCMenuControl.readState() == nil, VLCMenuControl.setMode(.shuffle), VLCPlaylist.queueReply() == nil,
                     MusicPlaybackController.playbackMode(for: .vlc) == nil],
                    [true, false, true, true], "VLC 模式: 当没授权时读不出、不按、待播读不出,播放模式为 nil(两颗键不显示)")
        SourceKnockout.set(.vlcMenu, out: false)
        expectEqual(SourceKnockout.Leg(rawValue: "vlc-menu"), .vlcMenu, "VLC 模式: 拔腿深链里的名字")
        let coordinator = sourceText("lyrimuse/PlaybackCoordinator.swift")
        expectEqual([sourceHas(coordinator, "nonisolated static let modeReadsWithoutScript: Set<PlaybackPlayer> = [.vlc]"),
                     sourceHas(coordinator, "let value = await Self.modeRefreshAllowed(for: player)\n? MusicPlaybackController.playbackMode(for: player) : nil"),
                     sourceHas(coordinator, "let mode = Self.modeReadsWithoutScript.contains(player) ? MusicPlaybackController.playbackMode(for: player) : nil"),
                     sourceHas(coordinator, "self.clearExtendedControls(mode: mode, keepsMode: self.playbackModeActionSeq != modeSeq)"),
                     sourceHas(sourceBody("private func clearExtendedControls(", in: coordinator), "if !keepsMode { applyPlaybackMode(mode) }")],
                    [true, true, true, true, true], "VLC 模式: 读菜单不等「自动化」授权(没授权时音量不读、模式照读);读的期间点过随机 / 循环就不写回读到的档(02 章决策 347)")
        let controller = sourceText("LyrimuseCore/Local/MusicPlaybackController.swift")
        expectEqual([sourceHas(controller, "case .vlc:\nreturn VLCMenuControl.readMode().map { PlaybackModeState(mode: $0, options: VLCMenuControl.options) }"),
                     sourceHas(controller, "case .vlc:\nreturn VLCMenuControl.setMode(mode)"),
                     sourceHas(controller, "case .vlc:\nreturn ExtendedControlsState(favorited: nil,\nmode: VLCMenuControl.readMode().map { PlaybackModeState(mode: $0, options: VLCMenuControl.options) },\nvolume: vlcVolume())")],
                    [true, true, true], "VLC 模式: 单读、写入、换歌合并回读三处都接上菜单")
    }

    // ---- 记下的文件没在放时不交 local_file(02 章决策 344):本进程当播放器,开着 / 关掉一个没写标签的 WAV ----
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-vlc-closed-\(getpid())-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let wav = dir.appendingPathComponent("Lyrimuse测试 VLC - VLC流同名.wav")
        var header = Data("RIFF".utf8)
        let samples = Data(count: 16000)
        for part in [le32(36 + UInt32(samples.count)), Data("WAVEfmt ".utf8), le32(16), le16(1), le16(1), le32(8000), le32(16000),
                     le16(2), le16(16), Data("data".utf8), le32(UInt32(samples.count))] { header.append(part) }
        try? (header + samples).write(to: wav)
        func resolved(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
        let want = resolved(wav.path)
        func tick(_ bundle: String, duration: Double) -> String? {
            var snap = MediaControlSnapshot.forReplay(title: "VLC流同名", artist: "Lyrimuse测试 VLC", duration: duration,
                                                      elapsedTime: 0, playing: true, bundleIdentifier: bundle, anchorElapsedTime: 0)
            snap.processIdentifier = Int(getpid())
            _ = PlayerOpenFile.applied(to: snap)
            return resolved(PlayerOpenFile.currentFilePath(bundleID: bundle, artist: "Lyrimuse测试 VLC", title: "VLC流同名"))
        }
        for bundle in [PlaybackPlayer.vlc.bundleIdentifier, PlaybackPlayer.iina.bundleIdentifier] {
            var handle = try? FileHandle(forReadingFrom: wav)
            let opened = tick(bundle, duration: 1)
            try? handle?.close()
            let closed = tick(bundle, duration: 1)
            handle = try? FileHandle(forReadingFrom: wav)
            let reopened = tick(bundle, duration: 1)
            let streamed = tick(bundle, duration: 0)
            let back = tick(bundle, duration: 1)
            try? handle?.close()
            let isVLC = bundle == PlaybackPlayer.vlc.bundleIdentifier
            expectEqual([opened == want, closed == nil, reopened == want, streamed == (isVLC ? nil : want), back == want],
                        [true, true, true, true, true],
                        "\(bundle) 记下的文件没在放: 开着交路径、一个音频文件都没开着不交、再开着恢复、放流(VLC)不交、回到文件恢复")
        }
        // 不核开着的文件的播放器:放流时不交,回到文件(不再放流)照旧交。
        let foobar = PlaybackPlayer.foobar2000.bundleIdentifier
        let handle = try? FileHandle(forReadingFrom: wav)
        let foobarFile = tick(foobar, duration: 1)
        let foobarStream = tick(foobar, duration: 0)
        try? handle?.close()
        let foobarBack = tick(foobar, duration: 1)
        expectEqual([foobarFile == want, foobarStream == nil, foobarBack == want], [true, true, true],
                    "foobar2000 记下的文件: 放流不交,不放流就照旧交(不核开着没有)")
    }

    // ---- 登记与接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let vlc = PlaybackPlayer.vlc
        expectEqual([vlc.bundleIdentifier == "org.videolan.vlc", vlc.positionTierID == "precise", vlc.republishesZeroAnchor,
                     !vlc.needsAccessibilityPermission, vlc.needsAutomationPermission, !vlc.needsFullDiskAccess,
                     vlc.nativeLyricSource == "localfile"],
                    [true, true, true, true, true, true, true], "VLC 登记: precise 档、0 秒会重报、只要自动化(失焦控制、音量、继续播放)、本地歌词")
        let b = vlc.bundleIdentifier
        expectEqual([LocalPlaybackSource.resumeReadingNeverLeads(bundleID: b), LocalPlaybackSource.learnsAnchorLag(bundleID: b),
                     LocalPlaybackSource.snapsToReportedPosition(bundleID: b), TornTrackHold.arrivesWhole(bundle: b),
                     PlayerOpenFile.bundleIDs.contains(b), RepeatedTagValues.bundleIDs.contains(b),
                     CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: b),
                     CoverArtReplacementGate.systemNeverHasArtwork(bundleID: b),
                     PlayerOpenFile.playsNetworkStream(bundleID: b, duration: 0), PlayerOpenFile.playsNetworkStream(bundleID: b, duration: 20)],
                    [true, false, true, true, true, true, true, false, true, false],
                    "VLC 登记: 恢复不封顶、不学锚点滞后、收窄直接对齐、整帧不按撕裂、按开着的文件认、多值收拢、没封面用匹配到的、放流不套本机文件")
        expectEqual(PlayerOpenFile.checksPlayingFileBundleIDs, [b, PlaybackPlayer.iina.bundleIdentifier],
                    "同一首多个文件: 只有 VLC、IINA 命中记下的文件时再核它还开着")
        let openFile = sourceText("LyrimuseCore/Local/PlayerOpenFile.swift")
        let identityBody = sourceBody("static func fileIdentity(artist: String?", in: openFile)
        let appliedBody = sourceBody("public static func applied(to snapshot: MediaControlSnapshot?", in: openFile)
        expectEqual([sourceHas(identityBody, "let (state, open) = checksPlayingFile ? playingFile(hit, pid: pid()) : (.open, [])"),
                     sourceHas(identityBody, "guard state == .replaced else {\nnoteFileClosed(key: key, state == .closed)\nreturn hit.identity"),
                     sourceHas(identityBody, "if let replacedHit, found == nil {\ncache.withLock { $0[key]?.unmatchedOpen = replacedOpen }\nreturn replacedHit.identity"),
                     sourceHas(appliedBody, "checksPlayingFile: checksPlayingFileBundleIDs.contains(bundleID)"),
                     sourceHas(appliedBody, "guard !playsNetworkStream(bundleID: bundleID, duration: snapshot.duration) else {\nnoteFileClosed(key: cacheKey(artist: snapshot.artist, title: title), true)"),
                     sourceHas(sourceBody("private static func playingFile(_ hit: CacheEntry", in: openFile),
                               "let open = PlayerTitleSplit.openAudioPaths(pid: owner)\nreturn (playingFileState(cachedPath: path, openAudioPaths: open), open)"),
                     sourceHas(sourceBody("public static func currentFilePath(bundleID: String?, artist: String, title: String)", in: openFile),
                               "guard entry.path != nil, !entry.closed else { return false }")],
                    [true, true, true, true, true, true, true],
                    "VLC 同一首多个文件 接线: 记下的文件换成了别的就重找,重找不到(放完那一拍开着下一首)留着记下的;一个都没开着、放流时不交 local_file")
        expectEqual([sourceHas(identityBody, "if hit.unmatchedOpen == open { return hit.identity }\nreplacedHit = hit\nreplacedOpen = open"),
                     sourceHas(appliedBody, "lastAppliedKey.withLock { $0 = cacheKey(artist: snapshot.artist, title: title) }\nguard let file = fileIdentity("),
                     sourceHas(sourceBody("public static func currentFilePath(bundleID: String?, artist: String, title: String)", in: openFile),
                               "if let preferred, let entry = entries[preferred], isThisTrack(preferred, entry) { return entry.path }\nreturn entries.first(where: isThisTrack)?.value.path")],
                    [true, true, true],
                    "VLC 同一首多个文件: 开着的还是上次对不上的那一组就不再每拍重找;local_file 先认最近一次上报的那一首记下的文件(02 章决策 347)")
        expectEqual([PlayerOpenFile.playingFileState(cachedPath: "/m/a.mp3", openAudioPaths: ["/m/a.mp3"]),
                     PlayerOpenFile.playingFileState(cachedPath: "/m/a.mp3", openAudioPaths: ["/m/b.mp3", "/m/a.mp3"]),
                     PlayerOpenFile.playingFileState(cachedPath: "/m/a.mp3", openAudioPaths: []),
                     PlayerOpenFile.playingFileState(cachedPath: "/m/a.mp3", openAudioPaths: ["/m/b.mp3"])],
                    [.open, .open, .closed, .replaced], "记下的文件在不在放: 开着 / 一个都没开着 / 开着别的")
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual([sourceHas(client, "let vlc = bundleID == VLCPlayhead.bundleID && !isRadio"),
                     sourceHas(client, "iina?.position, vlc?.position"),
                     sourceHas(client, "if vlc?.precise == true { snapshot.positionIsPrecise = true }"),
                     sourceHas(client, "|| swinsian != nil || iina != nil || vlc != nil || bodian != nil"),
                     sourceHas(client, "if vlc != nil || bodian != nil, playing != true { raw.playbackRate = 0 }"),
                     sourceHas(client, "|| VLCPlayerInfo.classify(snapshot) == .loading\n|| IINAPlayerInfo.classify(snapshot) == .loading")],
                    [true, true, true, true, true, true],
                    "VLC 接线: 解码换成 VLCPlayhead 的位置、收窄后标准、暂停报速率 0、文件名那一帧按在加载")
        expectEqual(client.components(separatedBy: "snapshot = vlcProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1, 2,
                    "VLC 接线: 焦点被占时两处单问都过同一块表")
        let watcher = sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift")
        expectEqual([sourceHas(watcher, "VLCPlayhead.observe(merged: digest.merged, arrivedAt: arrivedAt, pausedAtArrival: digest.pausedAtArrival)"),
                     sourceHas(watcher, "if keepsPlayingState.contains(next[\"bundleIdentifier\"] as? String ?? \"\") {\nfor key in [\"playbackRate\", \"playing\"] where payload.keys.contains(key) {"),
                     sourceHas(watcher, "union([\nVLCPlayhead.bundleID, BodianPlayhead.bundleID, PlaybackPlayer.soda.bundleIdentifier, PlaybackPlayer.plexamp.bundleIdentifier,\nNetEaseIPadNowPlaying.bundleID,\n])")],
                    [true, true, true], "VLC 接线: 事件流每一份读数都收进表里,合并状态给 VLC 存速率和在放")
        let coordinator = sourceText("lyrimuse/PlaybackCoordinator.swift")
        expectEqual([sourceHas(client, "|| [.video, .radio, .podcast].contains(VLCPlayerInfo.classify(snapshot))"),
                     sourceHas(sourceText("LyrimuseCore/Local/VLCPlayerInfo.swift"),
                               "if let file { return file }\nreturn remembered ? true : nil")],
                    [true, true], "VLC 视频: 电台、视频、播客单集都不当歌;认出过的视频停下、文件关了照算视频")
        expectEqual(sourceHas(coordinator, "if player == .vlc {\nreturn await MusicAutomationPermission.status(bundleID: player.bundleIdentifier, askIfNeeded: false) == .authorized"),
                    true, "VLC 音量: 后台读音量只在已授权时发脚本,不替用户弹授权框")
        let idle = sourceText("lyrimuse/UI/IdlePlaybackActions.swift")
        expectEqual([sourceHas(idle, "case .anyListen, .vlc, .bodian: PlayerProcess.pid(bundleID: player.bundleIdentifier) != nil"),
                     sourceHas(idle, "ok = MusicPlaybackController.resumeVLCPlayback()")],
                    [true, true], "VLC 继续播放: 开着才给,发它的脚本")
    }

    // ---- 事件流回放:合并状态里的在放、速率送进表 ----
    do {
        VLCPlayhead.reset()
        let ts = { (s: Double) -> String in MediaControlMicros.timestampString(t0.addingTimeInterval(s).timeIntervalSince1970 * 1_000_000) ?? "" }
        func merged(_ el: Double, _ t: Double, playing: Bool, rate: Double = 1) -> [String: Any] {
            ["bundleIdentifier": "org.videolan.vlc", "title": "VLC咔哒短", "artist": "Lyrimuse测试 VLC", "elapsedTime": el,
             "timestamp": ts(t), "playing": playing, "playbackRate": rate]
        }
        let parsed = MediaControlClient.parseTimestamp(ts(1))
        expectEqual(parsed.map { abs($0.timeIntervalSince(at(1))) < 0.001 } ?? false, true, "VLC 回放: 时间戳写法能被解析(回放前提)")
        // p03 开播那一段(咔哒短,0.56 秒一报;出声真值 1.208)
        for (el, t) in [(0.0, 1.167), (0, 1.695), (1, 2.250), (1, 2.807), (2, 3.367)] {
            VLCPlayhead.observe(merged: merged(el, t, playing: true), arrivedAt: at(t + 0.01), pausedAtArrival: false)
        }
        let reading = VLCPlayhead.reading(track: MediaControlSnapshot.trackKey(artist: "Lyrimuse测试 VLC", title: "VLC咔哒短"),
                                          title: "VLC咔哒短", artist: "Lyrimuse测试 VLC", playing: true, rate: 1,
                                          anchorElapsed: 2, anchorAt: at(3.924), pauseAt: nil, now: at(4))
        let truth = 4 - 1.208
        expectEqual(reading.map { abs($0.position - truth) < 0.3 } ?? false, true,
                    "VLC 回放: 事件流送进的三份读数和轮询那份并成一段,位置对真值差不到 0.3 秒(\(reading?.position ?? -1))")
        VLCPlayhead.observe(merged: merged(2, 3.924, playing: false), arrivedAt: at(4.5), pausedAtArrival: true)
        let paused = VLCPlayhead.reading(track: MediaControlSnapshot.trackKey(artist: "Lyrimuse测试 VLC", title: "VLC咔哒短"),
                                         title: "VLC咔哒短", artist: "Lyrimuse测试 VLC", playing: false, rate: 1,
                                         anchorElapsed: 2, anchorAt: at(3.924), pauseAt: nil, now: at(6))
        expectEqual(paused.map { abs($0.position - (4.5 - 1.208)) < 0.3 } ?? false, true,
                    "VLC 回放: 事件流的暂停那一行按到达时刻定停住的位置(\(paused?.position ?? -1))")
        VLCPlayhead.reset()
    }
}
