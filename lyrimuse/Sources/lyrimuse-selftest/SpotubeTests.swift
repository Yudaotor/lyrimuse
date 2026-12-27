import Foundation
import LyrimuseCore

private typealias A = SpotubeSessionAnchor
private typealias P = SpotubePlayerInfo

private struct Frame {
    var identity: String
    var playing: Bool
    var elapsed: Double?
    var at: Double?
    var rate: Double?
    var now: Double
    /// 最近一次「没在放」通知到达的时刻。
    var paused: Double?
    var duration: Double? = nil
}

/// Spotube:三种锚点怎么换算、「- Topic」后缀、本机文件自然连播时按开着的文件认;登记与接线契约。
/// 帧序列照真机录到的(16 章 Spotube 一节)。
@MainActor
func runSpotubeTests() {
    func replay(_ frames: [Frame], engine: P.AudioEngine = .vlc) -> [String] {
        var state = A.State()
        return frames.map { f in
            let r = A.fill(identity: f.identity, playing: f.playing, elapsed: f.elapsed, at: f.at, rate: f.rate, duration: f.duration, engine: engine, now: f.now, pausedAt: f.paused, state: state)
            state = r.state
            return [r.elapsed, r.at].map { $0.map { String(format: "%.3f", $0) } ?? "nil" }.joined(separator: "@")
        }
    }

    // ---- 换歌:新歌名带着上一首推到此刻的进度,约半秒后才换成自己的 ----
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0.25, at: 100, rate: 1, now: 100.02),
                        Frame(identity: "乙", playing: false, elapsed: 3.866, at: 103.6, rate: nil, now: 103.62),
                        Frame(identity: "乙", playing: true, elapsed: 3.866, at: 103.6, rate: nil, now: 103.7),
                        Frame(identity: "乙", playing: true, elapsed: 0.25, at: 104.1, rate: 1, now: 104.12)]),
                ["0.250@99.890", "nil@103.600", "nil@103.600", "0.250@103.990"],
                "Spotube 换歌: 新歌名带着上一首的进度时不交位置,等到自己的锚点再走")
    expectEqual(replay([Frame(identity: "甲", playing: false, elapsed: 42, at: 100, rate: nil, now: 100),
                        Frame(identity: "乙", playing: false, elapsed: 42.1, at: 160, rate: nil, now: 160),
                        Frame(identity: "乙", playing: true, elapsed: 90, at: 161, rate: 1, now: 161)]),
                ["42.000@100.000", "nil@160.000", "90.000@160.890"],
                "Spotube 换歌: 停着时换歌,带过来的是停住的位置,同样不当位置;对不上旧进度的照用")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0.5, at: 100, rate: 1, now: 100),
                        Frame(identity: "乙", playing: true, elapsed: 0.51, at: 100.4, rate: 1, now: 100.4)]),
                ["0.500@99.890", "0.510@100.290"], "Spotube 换歌: 一秒以内的是新歌自己的锚点,跟上一首的碰巧接近也照用")

    // ---- 加载完、恢复播放:先报在放、锚点还是旧的(没报速率),从头一次见到在放起算 ----
    expectEqual(replay([Frame(identity: "甲", playing: false, elapsed: 0, at: 7.91, rate: nil, now: 7.93),
                        Frame(identity: "甲", playing: true, elapsed: 0, at: 7.91, rate: nil, now: 11.29),
                        Frame(identity: "甲", playing: true, elapsed: 0, at: 7.91, rate: nil, now: 11.6),
                        Frame(identity: "甲", playing: true, elapsed: 0, at: 11.22, rate: 1, now: 11.32)]),
                ["0.000@7.910", "0.000@11.290", "0.000@11.290", "0.000@11.220"],
                "Spotube 加载: 加载用掉的几秒不算已播;0 秒那份在走的锚点不往前挪")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 30, at: 50, rate: 0, now: 80),
                        Frame(identity: "甲", playing: false, elapsed: 30, at: 50, rate: nil, now: 81),
                        Frame(identity: "甲", playing: true, elapsed: 32, at: 90, rate: nil, now: 95),
                        Frame(identity: "甲", playing: true, elapsed: 32, at: 90, rate: nil, now: 95.4),
                        Frame(identity: "甲", playing: true, elapsed: 32.1, at: 95.5, rate: 1, now: 95.5)]),
                ["30.000@80.000", "30.000@50.000", "32.000@95.000", "32.000@95.000", "32.100@95.390"],
                "Spotube 恢复: 停了多久都从停住的位置接着走,换一份旧锚点重新记开始在放的时刻")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: nil, at: nil, rate: 1, now: 5),
                        Frame(identity: "甲", playing: true, elapsed: 12, at: nil, rate: 1, now: 5)]),
                ["nil@nil", "12.000@nil"], "Spotube 锚点: 缺位置或时刻原样交回")

    // ---- 暂停:停住的位置跟「没在放」同一刻到的可能是旧读数 ----
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 22.759, at: 101.16, rate: 1, now: 101.17),
                        Frame(identity: "甲", playing: false, elapsed: 22.759, at: 101.16, rate: nil, now: 104.4, paused: 104.15),
                        Frame(identity: "甲", playing: false, elapsed: 25.26, at: 104.13, rate: nil, now: 104.5, paused: 104.15),
                        Frame(identity: "甲", playing: false, elapsed: 25.26, at: 104.13, rate: nil, now: 120, paused: 104.15),
                        Frame(identity: "甲", playing: true, elapsed: 25.26, at: 104.13, rate: nil, now: 150.27),
                        Frame(identity: "甲", playing: true, elapsed: 25.26, at: 150.25, rate: 1, now: 150.27),
                        Frame(identity: "甲", playing: true, elapsed: 25.26, at: 150.25, rate: 1, now: 151)]),
                ["22.759@101.050", "22.759@101.160", "25.759@104.130", "25.759@104.130", "25.759@150.270", "25.759@150.250", "25.759@150.250"],
                "Spotube 暂停: 同一刻到的停住位置少了半秒时用推的,恢复从那里接着走、时刻不挪")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 6.759, at: 118.18, rate: 1, now: 118.19),
                        Frame(identity: "甲", playing: false, elapsed: 6.759, at: 118.18, rate: nil, now: 123.14),
                        Frame(identity: "甲", playing: false, elapsed: 11.3, at: 123.66, rate: nil, now: 123.67, paused: 123.14),
                        Frame(identity: "甲", playing: true, elapsed: 11.3, at: 148.14, rate: 1, now: 148.15),
                        Frame(identity: "甲", playing: false, elapsed: 14.1, at: 151.2, rate: nil, now: 151.2, paused: 151.2),
                        Frame(identity: "甲", playing: false, elapsed: 2, at: 160, rate: nil, now: 160, paused: 160),
                        Frame(identity: "甲", playing: true, elapsed: 2, at: 165, rate: 1, now: 165),
                        Frame(identity: "甲", playing: false, elapsed: 1.5, at: 170, rate: nil, now: 170, paused: 170),
                        Frame(identity: "甲", playing: true, elapsed: 1.8, at: 170.5, rate: 1, now: 170.5)]),
                ["6.759@118.070", "6.759@118.180", "11.300@123.660", "11.300@148.140", "14.100@151.200", "2.000@160.000", "2.000@165.000",
                 "1.500@170.000", "1.800@170.390"],
                "Spotube 暂停: 晚到的、只差一点的、差得太多(跳转)的停住位置都照用;跳转之后在走的锚点照旧挪")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 20, at: 100, rate: 1, now: 100),
                        Frame(identity: "乙", playing: false, elapsed: 0.6, at: 100.9, rate: nil, now: 100.9, paused: 100.9)]),
                ["20.000@99.890", "0.600@100.900"], "Spotube 暂停: 上一首在走的锚点不拿来推新一首停住的位置")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0.25, at: 100, rate: 1, now: 100),
                        Frame(identity: "乙", playing: false, elapsed: 0.6, at: 100.9, rate: nil, now: 100.9, paused: 100.9)]),
                ["0.250@99.890", "0.600@100.900"], "Spotube 暂停: 刚开头就停在新一首上,推出来只差几分之一秒也不拿上一首的推")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 10, at: 100, rate: 1, now: 100),
                        Frame(identity: "甲", playing: false, elapsed: 15, at: 105, rate: nil, now: 105, paused: 105),
                        Frame(identity: "甲", playing: true, elapsed: 15, at: 110, rate: 1, now: 110),
                        Frame(identity: "甲", playing: false, elapsed: 19.4, at: 115, rate: nil, now: 115, paused: 115)]),
                ["10.000@99.890", "15.000@105.000", "15.000@110.000", "19.900@115.000"],
                "Spotube 暂停: 停第二次按第二次停下的时刻推")
    // 40.277@20.65 在走,30.64 停下、30.93 报准的位置;读到这一帧已经是 30.93。
    for (paused, label) in [(30.64, "读到得晚、按通知到达的时刻算是晚到的"), (nil, "没有通知到达的时刻"), (Double?(20), "通知是上一次暂停的")] {
        expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 40.277, at: 20.65, rate: 1, now: 20.7),
                            Frame(identity: "甲", playing: false, elapsed: 40.277, at: 20.65, rate: nil, now: 30.9, paused: paused),
                            Frame(identity: "甲", playing: false, elapsed: 50.029, at: 30.93, rate: nil, now: 30.95, paused: paused),
                            Frame(identity: "甲", playing: true, elapsed: 50.029, at: 37.51, rate: 1, now: 37.7, paused: paused)]),
                    ["40.277@20.540", "40.277@20.650", "50.029@30.930", "50.029@37.510"], "Spotube 暂停: \(label),用会话报的停住位置")
    }

    // ---- 自带放音内核(6.3 起):进度不为 0 的不挪,为 0 的按是不是自己接下去的挪 ----
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0.499, at: 101.96, rate: 1, now: 101.99, duration: 25),
                        Frame(identity: "甲", playing: true, elapsed: 0.499, at: 101.96, rate: 1, now: 110, duration: 25),
                        Frame(identity: "乙", playing: true, elapsed: 0, at: 126.66, rate: 1, now: 126.7, duration: 27),
                        Frame(identity: "乙", playing: true, elapsed: 0, at: 126.66, rate: 1, now: 130, duration: 27),
                        Frame(identity: "丙", playing: true, elapsed: 0.4, at: 153.86, rate: 1, now: 153.9, duration: 29)], engine: .builtIn),
                ["0.499@101.960", "0.499@101.960", "0.000@126.460", "0.000@126.460", "0.400@153.860"],
                "Spotube 自带内核: 自己接下去、报 0 秒的往前挪 0.2 秒,反复读到同一份也一样;进度不为 0 的不挪")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 199, at: 107.24, rate: 1, now: 107.26, duration: 208),
                        Frame(identity: "甲", playing: false, elapsed: 199, at: 107.24, rate: 1, now: 116.24, paused: 116.24, duration: 208),
                        Frame(identity: "甲", playing: true, elapsed: 199, at: 107.24, rate: 1, now: 116.5, duration: 208),
                        Frame(identity: "乙", playing: true, elapsed: 0, at: 116.49, rate: 1, now: 116.51, duration: 209)], engine: .builtIn),
                ["199.000@107.240", "199.000@107.240", "199.000@107.240", "0.000@116.290"],
                "Spotube 自带内核: 跳到曲尾再接下一首,中间闪一下没在放,照算自己接下去的")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 23.31, at: 121.41, rate: 1, now: 121.43, duration: 29.023),
                        Frame(identity: "甲", playing: false, elapsed: 23.31, at: 121.41, rate: 1, now: 127.28, paused: 127.28, duration: 29.023),
                        Frame(identity: "甲", playing: true, elapsed: 23.31, at: 121.41, rate: 1, now: 127.55, duration: 29.023),
                        Frame(identity: "甲", playing: true, elapsed: 0, at: 127.49, rate: 1, now: 127.56, duration: 29.023)], engine: .builtIn),
                ["23.310@121.410", "23.310@121.410", "23.310@121.410", "0.000@127.290"],
                "Spotube 自带内核: 单曲循环绕回开头跟接下一首一样挪 0.2 秒")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0, at: 100, rate: 1, now: 100, duration: 25),
                        Frame(identity: "乙", playing: true, elapsed: 0, at: 104, rate: 1, now: 104, duration: 27),
                        Frame(identity: "乙", playing: true, elapsed: 0, at: 114, rate: 1, now: 114, duration: 27),
                        Frame(identity: "丙", playing: true, elapsed: 0, at: 200, rate: 1, now: 200, duration: nil),
                        Frame(identity: "丁", playing: true, elapsed: 0, at: 230, rate: 1, now: 230, duration: 29)], engine: .builtIn),
                ["0.000@99.930", "0.000@103.930", "0.000@113.930", "0.000@199.930", "0.000@229.930"],
                "Spotube 自带内核: 手动切歌、从头再放、上一首没有时长、上一首早就该放完了,报 0 秒的只挪 0.07 秒")
    expectEqual(replay([Frame(identity: "甲", playing: true, elapsed: 0.51, at: 101.74, rate: 1, now: 101.77),
                        Frame(identity: "甲", playing: false, elapsed: 3.913, at: 105.6, rate: nil, now: 105.61, paused: 105.15),
                        Frame(identity: "甲", playing: true, elapsed: 3.913, at: 105.6, rate: 1, now: 107.61),
                        Frame(identity: "甲", playing: true, elapsed: 3.913, at: 107.6, rate: 1, now: 107.62),
                        Frame(identity: "甲", playing: true, elapsed: 60, at: 120.67, rate: nil, now: 123.71),
                        Frame(identity: "甲", playing: true, elapsed: 60, at: 123.7, rate: 1, now: 123.72)], engine: .builtIn),
                ["0.510@101.740", "3.913@105.600", "3.913@105.600", "3.913@107.600", "60.000@123.710", "60.000@123.700"],
                "Spotube 自带内核: 恢复、跳转都不挪,加载用掉的不算已播")
    do {
        let app = "/Applications/Spotube.app/Contents/MacOS/Spotube"
        func engine(_ path: String?, _ files: Set<String>) -> P.AudioEngine { P.audioEngine(executablePath: path, fileExists: files.contains) }
        expectEqual([engine(app, ["/Applications/Spotube.app/Contents/MacOS/lib/libvlc.dylib"]), engine(app, []), engine(nil, []),
                     engine(app, ["/Applications/Spotube.app/Contents/MacOS/libvlc.dylib"])],
                    [.vlc, .builtIn, .builtIn, .builtIn], "Spotube 自带内核: 按包里带没带 libvlc 认,不看版本号")
    }

    // ---- 5.x 与每夜构建 ----
    do {
        let main = P.bundleID, old = P.legacyBundleID, nightly = P.nightlyBundleID
        expectEqual([PlayerBundleAliases.canonical(old), PlayerBundleAliases.canonical(nightly)], [main, main], "Spotube 版本: 5.x、每夜构建都认作 Spotube")
        expectEqual([P.needsCorrection(bundleID: main, client: nil), P.needsCorrection(bundleID: main, client: main),
                     P.needsCorrection(bundleID: main, client: nightly), P.needsCorrection(bundleID: nightly, client: nightly),
                     P.needsCorrection(bundleID: main, client: old), P.needsCorrection(bundleID: old, client: old),
                     P.needsCorrection(bundleID: "com.apple.Music", client: main)],
                    [true, true, true, true, false, false, false], "Spotube 版本: 纠正只给 6.x(含每夜构建),5.x 的会话原样用")
        expectEqual([P.keepsPositionWithoutDuration(bundleID: main, client: old, duration: nil), P.keepsPositionWithoutDuration(bundleID: main, client: old, duration: 200),
                     P.keepsPositionWithoutDuration(bundleID: main, client: main, duration: nil), P.keepsPositionWithoutDuration(bundleID: main, client: nil, duration: nil),
                     P.keepsPositionWithoutDuration(bundleID: "com.apple.Music", client: old, duration: nil)],
                    [true, false, false, false, false], "Spotube 版本: 没有时长也走位置只给 5.x")
        let at = "2026-12-25T04:00:00Z", now = Date(timeIntervalSince1970: 1_798_000_000)
        func shifted(_ id: String) -> Bool {
            A.filled(bundleID: id, identity: "版本 \(id)", playing: true, elapsed: 0.5, timestamp: at, rate: 1, duration: 200, engine: .vlc, now: now).timestamp != at
        }
        expectEqual([shifted(main), shifted(nightly), shifted(old)], [true, true, false], "Spotube 版本: 5.x 的锚点不挪")
        expectEqual(PlayerOpenFile.isPlayerCache("/Users/u/Library/Caches/oss.krtirtho.spotube/Cached Tracks/A - B.m4a"), true,
                    "Spotube 版本: 5.x 的在线缓存不算本机文件")
    }

    // ---- 加载中按暂停、过一会儿再继续,锚点原样没变 ----
    do {
        var s = A.State()
        func beat(_ playing: Bool, _ now: Double) -> Double {
            let out = A.fill(identity: "甲", playing: playing, elapsed: 1, at: 100, rate: nil, duration: 200, engine: .builtIn, now: now, pausedAt: nil, state: s)
            s = out.state
            return (out.elapsed ?? 0) + (playing ? now - (out.at ?? 0) : 0)
        }
        expectEqual([beat(true, 100), beat(true, 100.5), beat(false, 101), beat(false, 130), beat(true, 131), beat(true, 132)], [1, 1.5, 1, 1, 1, 2],
                    "Spotube 锚点: 加载中停过,继续后从那一刻起算,停的时间不算已播")
    }

    // ---- 单问那条路跟主路同一套 ----
    do {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        func probed(_ identity: String, _ playing: Bool, _ elapsed: Double?, ago: Double?, rate: Double?, duration: Double? = 200) -> String {
            A.probedPosition(identity: identity, playing: playing, elapsed: elapsed, anchorAt: ago.map { now.timeIntervalSince1970 - $0 },
                             rate: rate, duration: duration, engine: .vlc, now: now).map { String(format: "%.2f", $0) } ?? "nil"
        }
        expectEqual([probed("单问甲", true, 10, ago: 5, rate: 1), probed("单问乙", true, 15, ago: 0, rate: nil), probed("单问乙", true, 0, ago: 2, rate: 1),
                     probed("单问乙", true, 199, ago: 9, rate: 1), probed("单问乙", false, 20, ago: 3, rate: nil), probed("单问乙", true, 20, ago: nil, rate: 1)],
                    ["15.11", "0.00", "2.00", "200.00", "nil", "nil"],
                    "Spotube 单问: 在走的补上晚的那截,换歌带过来的旧进度交 0,不超过时长;没在放、缺时刻的原样用单问那份")
        let other = A.filled(bundleID: "com.apple.Music", identity: "甲", playing: true, elapsed: 3, timestamp: "2026-12-25T04:00:00Z", rate: 1, duration: 200,
                             engine: .vlc, now: now)
        expectEqual([other.elapsed.map { String($0) } ?? "nil", other.timestamp ?? "nil"], ["3.0", "2026-12-25T04:00:00Z"], "Spotube 锚点: 别的播放器原样")
    }

    // ---- 「- Topic」 ----
    let b = PlaybackPlayer.spotube.bundleIdentifier
    expectEqual([P.artistWithoutTopic(bundleID: b, artist: "Coldplay - Topic"), P.artistWithoutTopic(bundleID: b, artist: "A - Topic, B"),
                 P.artistWithoutTopic(bundleID: b, artist: "Coldplay"), P.artistWithoutTopic(bundleID: b, artist: "Hot Topic"),
                 P.artistWithoutTopic(bundleID: b, artist: " - Topic"), P.artistWithoutTopic(bundleID: "com.apple.Music", artist: "Coldplay - Topic"),
                 P.artistWithoutTopic(bundleID: b, artist: nil)],
                ["Coldplay", "A, B", nil, nil, nil, nil, nil], "Spotube 歌手: 去掉自动生成频道的「- Topic」,别的播放器不动")
    let parts = PlayerTitleSplit.identityParts(bundleID: b, title: "Yellow", artist: "Coldplay - Topic")
    expectEqual([parts?.artist, parts?.title], ["Coldplay", "Yellow"], "Spotube 歌手: 封面载荷按同一个身份")

    // ---- 本机文件自然连播:会话停在点播的那一首 ----
    do {
        let t0 = Date(timeIntervalSince1970: 1_798_000_000)
        func walk(_ beats: [(key: String, own: Bool, open: [String], elapsed: Double, t: Double)],
                  engine: P.AudioEngine = .vlc) -> [String] {
            var s: P.FollowState?
            return beats.map { x in
                s = P.follow(key: x.key, reportedOpen: x.own, open: x.open, elapsed: x.elapsed, now: t0.addingTimeInterval(x.t), engine: engine, state: s)
                return s?.following ?? "-"
            }
        }
        expectEqual(walk([("一", true, ["/1"], 3, 0), ("一", false, [], 24.9, 22), ("一", false, ["/2"], 25, 22.1), ("一", false, ["/2"], 0.25, 22.3),
                          ("一", false, [], 26, 48), ("一", false, ["/3"], 0.3, 48.3), ("一", true, ["/1"], 0.2, 80)]),
                    ["-", "-", "-", "/2", "/2", "/3", "-"],
                    "Spotube 自然连播: 文件换了、进度也从头报了就按开着的文件认,空一下照旧,转回点播那首按会话")
        expectEqual(walk([("一", true, ["/1"], 3, 0), ("一", false, ["/2"], 25, 22), ("一", false, ["/2"], 25, 24.1)]), ["-", "-", "/2"],
                    "Spotube 自然连播: 进度一直没从头报,最多等 2 秒")
        expectEqual(walk([("一", true, ["/1"], 3, 0), ("二", false, ["/1"], 0, 5), ("二", false, ["/1"], 0, 5.3), ("二", true, ["/2"], 0.2, 5.4)]),
                    ["-", "-", "-", "-"], "Spotube 手动切歌: 会话先换、文件后换,那一小会儿不按旧文件认")
        expectEqual(walk([("一", false, ["/3"], 9, 0), ("一", false, ["/3"], 11, 2), ("一", false, ["/3"], 11.3, 2.3), ("二", false, [], 0, 3)]),
                    ["-", "-", "/3", "-"], "Spotube 半路启动: 开着的一直不是会话报的那首,过 2.2 秒按开着的认;会话换了歌就作废")
        expectEqual(walk([("一", true, ["/1"], 3, 0), ("一", false, ["/1", "/2"], 0.2, 9)]), ["-", "-"], "Spotube 自然连播: 同时开着两个认不准")
        // 在线的歌自己没有开着的本机文件;「智能过渡」提前打开下一首解一遍,关了就撤回。
        let ahead: [(key: String, own: Bool, open: [String], elapsed: Double, t: Double)] =
            [("在线", false, [], 60, 0), ("在线", false, ["/next"], 62, 2), ("在线", false, ["/next"], 66, 6), ("在线", false, [], 68, 8),
             ("在线", false, [], 70, 10), ("在线", false, [], 72, 12)]
        expectEqual(walk(ahead), ["-", "-", "/next", "/next", "/next", "-"], "Spotube 提前解析下一首: VLC 那几版认错了,文件关掉两秒多就撤回会话报的")
        expectEqual(walk(ahead, engine: .builtIn), ["-", "-", "-", "-", "-", "-"], "Spotube 提前解析下一首: 自带内核的一直按会话报的")
        var settled: P.FollowState?
        for (own, open) in [(true, ["/1"]), (false, ["/2"]), (false, ["/2"])] {
            settled = P.follow(key: "一", reportedOpen: own, open: open, elapsed: 0.2, now: t0, engine: .builtIn, state: settled)
        }
        expectEqual([settled?.settled ?? false, settled?.following == nil], [true, true], "Spotube 自带内核: 照记这一首的文件开着过,不换身份")
        let index: (String) -> Bool = { $0 == "/Volumes/D/SpotubeCache/cache_index.json" }
        // 从「本地」里点开缓存文件夹放的(队列里标着本机文件):缓存目录里的也按开着的认;流媒体、混在队列里的不认。
        let cached = { (type: String, index: Int) in
            Data([0x0a, 0xf4, 0x09]) + Data(#"audio_player_queue_state{"entries":[{"type":"\#(type)","name":"一","url":"/C/一.m4a"},{"type":"streaming","track":{"title":"二"}}],"currentIndex":\#(index),"collectionHistory":[]}"#.utf8)
        }
        expectEqual([P.queuedLocalPath(cached("local", 0)), P.queuedLocalPath(cached("streaming", 0)), P.queuedLocalPath(cached("local", 1)),
                     P.queuedLocalPath(cached("local", 7)), P.queuedLocalPath(Data("坏了".utf8))], ["/C/一.m4a", nil, nil, nil, nil],
                    "Spotube 缓存文件夹: 队列里当前这首是本机文件才给路径")
        let inCache = { (path: String) in path.hasPrefix("/C/") }
        expectEqual([P.localOpen(["/C/二.m4a", "/M/a.mp3"], queued: nil, isCache: inCache), P.localOpen(["/C/二.m4a"], queued: "/M/a.mp3", isCache: inCache),
                     P.localOpen(["/C/二.m4a"], queued: "/C/一.m4a", isCache: inCache)], [["/M/a.mp3"], [], ["/C/二.m4a"]],
                    "Spotube 缓存文件夹: 正在放缓存文件夹时里面的才算本机文件")
        expectEqual([PlayerOpenFile.isPlayerCache("/Volumes/D/SpotubeCache/NCS - Heroes Tonight _ NCS.m4a", fileExists: index),
                     PlayerOpenFile.isPlayerCache("/Volumes/D/Music/a.m4a", fileExists: index),
                     PlayerOpenFile.isPlayerCache("/private/var/folders/x/T/spotube_downloads/9f_staged.m4a", fileExists: index)],
                    [true, false, true], "Spotube 缓存: 换过的缓存目录按里面的索引认,正在下载的暂存文件也不算本机文件")
        // 决策 433:每个目录看一次。有的记住不再查盘,没有的只短时间记、过后再查一次。
        do {
            let t0 = Date(timeIntervalSince1970: 1000)
            var memo: [String: (exists: Bool, checkedAt: Date)] = [:]
            var probes = 0
            func has(_ dir: String, _ at: Double, _ exists: Bool) -> Bool {
                PlayerOpenFile.cachedDirHasIndex(dir: dir, memo: &memo, now: t0.addingTimeInterval(at), negativeTTL: 60) {
                    _ in probes += 1; return exists
                }
            }
            let hit = [has("/cache", 0, true), has("/cache", 5, true), has("/cache", 999, true)]
            let hitProbes = probes
            probes = 0
            let miss = [has("/music", 0, false), has("/music", 30, false), has("/music", 61, false)]
            expectEqual(hit, [true, true, true], "Spotube 缓存: 有索引的目录三次都报有")
            expectEqual(miss, [false, false, false], "Spotube 缓存: 没索引的目录三次都报没有")
            expectEqual([hitProbes, probes], [1, 2], "Spotube 缓存: 有索引的目录只查一次盘,没有的 60 秒后才再查")
            expectEqual([PlayerOpenFile.cacheIndexNeedsProbe(cached: nil, now: t0),
                         PlayerOpenFile.cacheIndexNeedsProbe(cached: (true, t0), now: t0.addingTimeInterval(999)),
                         PlayerOpenFile.cacheIndexNeedsProbe(cached: (false, t0), now: t0.addingTimeInterval(30), negativeTTL: 60),
                         PlayerOpenFile.cacheIndexNeedsProbe(cached: (false, t0), now: t0.addingTimeInterval(60), negativeTTL: 60)],
                        [true, false, false, true], "Spotube 缓存: 查盘判据")
        }
        let tags = P.identity(path: "/m/b.flac", tags: LocalAudioFileTags(title: "Two", artist: "A; B", album: "LP", duration: 27))
        let bare = P.identity(path: "/m/02 Song.flac", tags: nil)
        expectEqual([tags.artist, tags.title, tags.album, bare.artist, bare.title], ["A, B", "Two", "LP", "", "02 Song"],
                    "Spotube 自然连播: 歌手按它的写法连,没写标签的用文件名、不留上一首的歌手")
    }

    // ---- 登记与接线 ----
    expectEqual([PlayerOpenFile.isPlayerCache("/Users/u/Library/Caches/Spotube/music_cache/A - B.m4a"), PlayerOpenFile.bundleIDs.contains(b),
                 PlayerOpenFile.joinedArtistsBundleIDs.contains(b), TornTrackHold.arrivesWhole(bundle: b),
                 CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: b), CoverArtReplacementGate.systemNeverHasArtwork(bundleID: b),
                 LocalPlaybackSource.learnsAnchorLag(bundleID: b), RepeatedTagValues.bundleIDs.contains(b),
                 LocalPlaybackSource.resumeReadingNeverLeads(bundleID: b), LocalPlaybackSource.snapsToReportedPosition(bundleID: b)],
                [true, true, true, true, true, false, false, false, true, true],
                "Spotube 登记: 在线缓存不算本机文件、按开着的文件认、整帧换歌、本机歌没封面用匹配到的、不学锚点滞后、在线歌名不收拢、恢复原样采信、晚到的真锚点直接对齐")
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        let openFile = sourceText("LyrimuseCore/Local/PlayerOpenFile.swift")
        expectEqual(sourceHas(openFile, "let open = SpotubePlayerInfo.localOpen(audio, queued: queued, isCache: { isPlayerCache($0) })"), true,
                    "Spotube 缓存文件夹: 认开着的文件时经过这一步")
        expectEqual([sourceHas(client, "playing: playing, elapsed: ytmRs.elapsed.map { $0 - reampStream.offset }, timestamp: reampTimestamp, rate: plexamp.rate, duration: names.duration, engine: SpotubePlayerInfo.audioEngine(pid: processIdentifier, bundleID: bundleIdentifier), pausedAt: MediaControlClient.lastPauseObservedAt())"),
                     sourceHas(client, "&& spotube.timestamp == mygo.timestamp && spotube.elapsed == mygo.elapsed"),
                     sourceHas(client, "if bundleID == SpotubePlayerInfo.bundleID { return false }"),
                     sourceHas(sourceBody("private static func followedFile(key: String", in: openFile), "if playing != true, let known { return known.state.following == nil ? nil : known.identity }"),
                     sourceHas(sourceBody("public static func currentFilePath(bundleID: String?, artist: String, title: String)", in: openFile), "guard now.state.settled else { return nil }"),
                     sourceHas(openFile, "let engine = SpotubePlayerInfo.audioEngine(pid: pid, bundleID: SpotubePlayerInfo.bundleID)") && sourceHas(openFile, "now: now, engine: engine, state: previous?.state)")],
                    [true, true, true, true, true, true],
                    "Spotube 接线: 主路换算锚点、换算过的不用现成位置、重发判据不套它、停着不反复查打开的文件、在线放同名歌时不交本机文件")
        expectEqual(client.components(separatedBy: "snapshot = spotubeProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1, 2,
                    "Spotube 接线: 单问两处都换算")
        expectEqual(sourceHas(sourceBody("private static func spotubeProbedSnapshot(", in: client),
                              "engine: SpotubePlayerInfo.audioEngine(pid: pid, bundleID: probed.bundleIdentifier), now: now)"), true,
                    "Spotube 接线: 单问那条路也按在跑的那一份认放音内核")
    }
}
