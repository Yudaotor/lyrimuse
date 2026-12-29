import Foundation
@testable import LyrimuseCore

private typealias A = YtmRsSessionAnchor
private typealias E = YtmRsEdition

private struct Frame {
    var identity: String
    var moving: Bool
    var elapsed: Double?
    var at: Double
    var duration: Double? = nil
    var artwork: Bool? = nil
}

private struct Line {
    var identity: String?
    var playing: Bool
    var elapsed: Double?
    var at: Double
    var arrivedAt: Double
}

/// ytm-rs:换歌、循环回到开头时晚半秒的开播锚点挪回换会话那一帧、原样重发的 0 秒锚点沿用、MV 换歌曲版时带过来的旧钟
/// 不当位置、暂停清状态;登记与接线契约。帧序列照真机录到的(16 章 ytm-rs 一节,时刻取 1796874000 以后的秒)。
@MainActor
func runYtmRsTests() {
    func replay(_ frames: [Frame]) -> [(elapsed: Double?, at: Double?)] {
        var state = A.State()
        var out: [(elapsed: Double?, at: Double?)] = []
        for f in frames {
            let r = A.fill(identity: f.identity, moving: f.moving, elapsed: f.elapsed, at: f.at, duration: f.duration,
                           artwork: f.artwork, state: state)
            state = r.state
            out.append((r.elapsed, r.at))
        }
        return out
    }
    func near(_ a: Double?, _ b: Double, _ tol: Double = 1e-6) -> Bool { a.map { abs($0 - b) < tol } ?? false }
    let crush = "Crush On You|The Jets|", crushMV = "Crush On You (Official Music Video)|The Jets|"
    let doobie = "What a Fool Believes|The Doobie Brothers|Minute by Minute"
    let doobieAudio = "The Doobie Brothers - What a Fool Believes (Official Audio)|The Doobie Brothers|"

    // ---- 单问那份进度、时刻是原始浮点,跟整微秒的同一帧差在 2 微秒以内:挪过的开播锚点照样沿用 ----
    do {
        let out = replay([Frame(identity: crushMV, moving: true, elapsed: nil, at: 334.762),
                          Frame(identity: crush, moving: true, elapsed: 0, at: 335.296),
                          Frame(identity: crush, moving: true, elapsed: 0.0000004, at: 335.296),
                          Frame(identity: crush, moving: true, elapsed: 0, at: 335.295999),
                          Frame(identity: crush, moving: true, elapsed: 0.00002, at: 335.296)])
        expectEqual([near(out[1].at, 334.762), near(out[2].at, 334.762), near(out[3].at, 334.762)], [true, true, true],
                    "ytm-rs: 同一份开播锚点进度、时刻差不到 2 微秒仍沿用挪过的时刻")
        expectEqual(near(out[4].at, 335.296), true, "ytm-rs: 进度差 20 微秒是另一份锚点")
    }

    // ---- 按下一首:MV 名那一帧在放、没有位置(334.762,真值 334.785),0.53 秒后歌曲版名带 0 秒锚点、再 1 秒原样重发 ----
    do {
        let out = replay([Frame(identity: crushMV, moving: true, elapsed: nil, at: 334.762),
                          Frame(identity: crushMV, moving: true, elapsed: nil, at: 334.762),
                          Frame(identity: crush, moving: true, elapsed: 0, at: 335.296),
                          Frame(identity: crush, moving: true, elapsed: 0, at: 335.296),
                          Frame(identity: crush, moving: true, elapsed: 0, at: 336.263)])
        expectEqual(out[0].elapsed == nil && near(out[0].at, 334.762), true, "ytm-rs: 换会话那一帧原样交出")
        expectEqual([near(out[2].at, 334.762), near(out[3].at, 334.762), near(out[4].at, 334.762)], [true, true, true],
                    "ytm-rs: 晚到的 0 秒锚点挪回换会话那一刻(歌名从 MV 换成歌曲版也算),重复解码、原样重发都沿用")
    }

    // ---- 单曲循环回到开头:同一首、位置清空那一帧(538.240,真值 538.251)之后 0.535 秒补 0 秒锚点 ----
    do {
        let song = "Earth Wind & Fire - September | Cover by RoneyBoys|RoneyBoys|"
        let out = replay([Frame(identity: song, moving: true, elapsed: 120, at: 510),
                          Frame(identity: song, moving: true, elapsed: nil, at: 538.240),
                          Frame(identity: song, moving: true, elapsed: 0, at: 538.775)])
        expectEqual([near(out[0].at, 510), near(out[2].at, 538.240)], [true, true],
                    "ytm-rs: 播放中的锚点不挪;循环回到开头的 0 秒锚点挪回位置清空那一刻")
    }

    // ---- 加载完才开播:新歌名先报、0.5 秒后来一份假的 0 秒锚点,31 秒后换成歌曲版名、带着按那份外推出的 31.1 秒 ----
    do {
        let out = replay([Frame(identity: doobieAudio, moving: true, elapsed: nil, at: 610.525),
                          Frame(identity: doobieAudio, moving: true, elapsed: 0, at: 611.058),
                          Frame(identity: doobie, moving: true, elapsed: nil, at: 641.634),
                          Frame(identity: doobie, moving: true, elapsed: 31.106608, at: 642.162),
                          Frame(identity: doobie, moving: true, elapsed: 31.106608, at: 642.162),
                          Frame(identity: doobie, moving: true, elapsed: 0.134, at: 643.161)])
        expectEqual([out[3].elapsed == nil, out[4].elapsed == nil], [true, true],
                    "ytm-rs: 歌名换了、位置正好是上一份锚点外推到此刻的,是带过来的旧钟,不当位置")
        expectEqual([near(out[5].elapsed, 0.134), near(out[5].at, 643.161)], [true, true],
                    "ytm-rs: 之后真开播那份锚点(离换会话那帧 1.5 秒,超出晚到区间)原样用")
    }

    // ---- 不挪的情况:暂停帧、恢复、播放中跳转、隔太久才到的 0 秒锚点 ----
    do {
        let song = "Footloose (From \"Footloose\" Soundtrack)|Kenny Loggins|Footloose (Original Motion Picture Soundtrack)"
        let out = replay([Frame(identity: song, moving: true, elapsed: 0, at: 36.542),
                          Frame(identity: song, moving: false, elapsed: 114.428, at: 267.653),
                          Frame(identity: song, moving: true, elapsed: 114.707, at: 274.249),
                          Frame(identity: song, moving: true, elapsed: 150, at: 307.431),
                          Frame(identity: song, moving: true, elapsed: nil, at: 310),
                          Frame(identity: song, moving: true, elapsed: 0, at: 311.5)])
        expectEqual([near(out[1].at, 267.653), near(out[2].at, 274.249), near(out[3].at, 307.431), near(out[5].at, 311.5)],
                    [true, true, true, true], "ytm-rs: 暂停帧、恢复、跳转原样;位置清空 1.5 秒后才到的 0 秒锚点不挪")
        let other = replay([Frame(identity: song, moving: true, elapsed: 60, at: 100),
                            Frame(identity: crush, moving: true, elapsed: 75, at: 120)])
        expectEqual(near(other[1].elapsed, 75), true, "ytm-rs: 换歌后的锚点跟上一份外推值对不上(差 5 秒)照常当位置")
        let paused = replay([Frame(identity: crushMV, moving: true, elapsed: nil, at: 10),
                             Frame(identity: crushMV, moving: false, elapsed: 0, at: 10.2),
                             Frame(identity: crush, moving: true, elapsed: 0, at: 10.5)])
        expectEqual(near(paused[2].at, 10.5), true, "ytm-rs: 中间夹了暂停帧,不拿暂停前那一帧当起点")
    }

    // ---- 无缝接上下一首、循环回到开头没有换会话那一帧:上一份锚点推到此刻到了曲尾,往前挪 0.5 秒 ----
    // 跳到曲尾 225 秒(610.115)后,新歌名和 0 秒锚点同一帧到(610.950,真值 610.421);循环那次 596.663 → 597.490(真值 596.941)。
    do {
        let take = "Take on Me|a-ha|", ymca = "Village People - Y.M.C.A.|Village People|"
        let natural = replay([Frame(identity: take, moving: true, elapsed: 225, at: 610.115, duration: 225),
                              Frame(identity: ymca, moving: true, elapsed: 0, at: 610.950, duration: 300),
                              Frame(identity: ymca, moving: true, elapsed: 0, at: 611.710, duration: 300)])
        expectEqual([near(natural[1].at, 610.450), near(natural[2].at, 610.450)], [true, true],
                    "ytm-rs: 自然连播没有换会话那一帧,0 秒锚点往前挪 0.5 秒,原样重发的沿用")
        let loop = replay([Frame(identity: take, moving: true, elapsed: 225, at: 596.663, duration: 225),
                           Frame(identity: take, moving: true, elapsed: 0, at: 597.490, duration: 225)])
        expectEqual(near(loop[1].at, 596.990), true, "ytm-rs: 单曲循环回到开头同样往前挪")
        // 曲中按「上一首」从头放:锚点当场发、本来就准(真机 598.880,真值 598.881),不挪。
        let restart = replay([Frame(identity: take, moving: true, elapsed: 14.7, at: 590, duration: 225),
                              Frame(identity: take, moving: true, elapsed: 0, at: 598.880, duration: 225)])
        expectEqual(near(restart[1].at, 598.880), true, "ytm-rs: 曲中从头放不挪")
        let noLength = replay([Frame(identity: take, moving: true, elapsed: 225, at: 610.115),
                               Frame(identity: take, moving: true, elapsed: 0, at: 610.950)])
        expectEqual(near(noLength[1].at, 610.950), true, "ytm-rs: 上一份没报时长时不按曲尾挪")
    }

    // ---- 取流慢:没出声就先报在放、0 秒,真开播再报一次(时刻取 1798209200 以后的秒) ----
    do {
        let girls = "West End Girls|Pet Shop Boys|Please", take = "Take On Me|a-ha|Hunting High and Low"
        // 真起点 27.476:24.952 换会话、25.485 报 0 秒、26.293 重发、27.456 又换会话、27.989 报 0 秒。
        let twice = replay([Frame(identity: girls, moving: true, elapsed: nil, at: 24.952),
                            Frame(identity: girls, moving: true, elapsed: 0, at: 25.485),
                            Frame(identity: girls, moving: true, elapsed: 0, at: 26.293),
                            Frame(identity: girls, moving: true, elapsed: nil, at: 27.456),
                            Frame(identity: girls, moving: true, elapsed: 0, at: 27.989),
                            Frame(identity: girls, moving: true, elapsed: 0, at: 28.700)])
        expectEqual([near(twice[2].at, 24.952), twice[3].elapsed == nil, near(twice[4].at, 27.456), near(twice[5].at, 27.456)],
                    [true, true, true, true], "ytm-rs: 0 秒锚点之后又整份换过会话的,起点挪回后一次换会话那一刻,再重发的沿用它")
        // 离上一份 0 秒锚点 1.7 秒、中间换过会话。
        let close = replay([Frame(identity: girls, moving: true, elapsed: nil, at: 10), Frame(identity: girls, moving: true, elapsed: 0, at: 10.53),
                            Frame(identity: girls, moving: true, elapsed: nil, at: 10.9), Frame(identity: girls, moving: true, elapsed: 0, at: 11.43)])
        expectEqual(near(close[3].at, 10.9), true, "ytm-rs: 换过会话的不看离上一份 0 秒锚点多近")
        // 没换过会话的又一份 0 秒锚点:先一份带不带封面 first,这一份 then,隔 gap 秒;交回的是不是沿用前一份的起点(换会话那一刻 50)。
        func repeats(_ first: Bool?, _ then: Bool?, _ gap: Double, _ elapsed: Double = 0) -> Bool {
            let out = replay([Frame(identity: take, moving: true, elapsed: nil, at: 50),
                              Frame(identity: take, moving: true, elapsed: 0, at: 50.53, artwork: first),
                              Frame(identity: take, moving: true, elapsed: elapsed, at: 50.53 + gap, artwork: then),
                              Frame(identity: take, moving: true, elapsed: elapsed, at: 50.53 + gap, artwork: then)])
            expectEqual(out[2].at == out[3].at, true, "ytm-rs: 同一份读第二遍判法不变")
            return near(out[3].at, 50)
        }
        expectEqual([repeats(false, true, 0.6), repeats(false, true, 1.36), repeats(false, true, 2.76), repeats(false, true, 4.2)],
                    [true, true, true, true], "ytm-rs: 上一份没封面、这份带上了是封面载入完的重发,沿用上一份")
        expectEqual([repeats(false, true, 4.46), repeats(false, true, 4.49), repeats(false, true, 8)], [true, false, false],
                    "ytm-rs: 这份才带上封面的,离挪过之后的起点 5 秒以内算重发,过了算真开播")
        expectEqual([A.isUnclear(last: .init(identity: take, elapsed: 0, rawAt: 1, at: 1, artwork: false), artwork: true),
                     A.isUnclear(last: .init(identity: take, elapsed: 0, rawAt: 1, at: 1, artwork: false, settled: true), artwork: true),
                     A.isUnclear(last: .init(identity: take, elapsed: 0, rawAt: 1, at: 1, artwork: true), artwork: true),
                     A.isUnclear(last: .init(identity: take, elapsed: 0, rawAt: 1, at: 1), artwork: true),
                     A.isUnclear(last: .init(identity: take, elapsed: 0, rawAt: 1, at: 1, artwork: false), artwork: nil)],
                    [true, false, false, false, false], "ytm-rs: 没出声、封面从没有变成有才是分不清的")
        expectEqual([repeats(false, false, 0.6), repeats(false, false, 1.67), repeats(nil, false, 1.05), repeats(true, true, 1.22),
                     repeats(true, true, 0.9)], [false, false, false, false, false], "ytm-rs: 这份没封面、或者上一份已经带着的,是真开播,用后一份(整首没封面、封面来自缓存)")
        expectEqual([repeats(nil, nil, 0.97), repeats(nil, true, 0.97), repeats(nil, nil, 1.23), repeats(false, nil, 1.23)],
                    [true, true, false, false], "ytm-rs: 没问到封面的按间隔,1.1 秒以内算重发")
        expectEqual(repeats(false, true, 60), false, "ytm-rs: 隔了 30 秒以上的是从头重放,封面这时才见到也不算重发")
        expectEqual([repeats(false, true, 3.9, 0.216), repeats(nil, nil, 0.8, 0.216)], [false, false],
                    "ytm-rs: 重发原样抄位置,位置变了的是真开播")
        // 没带时长的歌出声时补上时长,中间换会话那一帧没露出来:真出声在 0.66 秒,起点往前挪半秒;之后带上封面的是重发。
        let west = "West End Girls|Pet Shop Boys|"
        let relisted = replay([Frame(identity: west, moving: true, elapsed: nil, at: 14.34), Frame(identity: west, moving: true, elapsed: 0, at: 14.87, artwork: false),
                               Frame(identity: west, moving: true, elapsed: 0, at: 15.49, duration: 90), Frame(identity: west, moving: true, elapsed: 0, at: 16.98, duration: 90, artwork: nil)])
        expectEqual([near(relisted[1].at, 14.34), near(relisted[2].at, 14.99), near(relisted[3].at, 14.99)], [true, true, true],
                    "ytm-rs: 出声时才补上时长的算真开播,起点往前挪半秒,之后的重发沿用")
        let relistedSeen = replay([Frame(identity: west, moving: true, elapsed: nil, at: 14.34), Frame(identity: west, moving: true, elapsed: 0, at: 14.87),
                                   Frame(identity: west, moving: true, elapsed: nil, at: 15.5, duration: 90), Frame(identity: west, moving: true, elapsed: 0, at: 16.01, duration: 90)])
        expectEqual(near(relistedSeen[3].at, 15.5), true, "ytm-rs: 补时长那一帧看得到的,起点挪回那一帧")
        let midway = replay([Frame(identity: west, moving: true, elapsed: 40, at: 14), Frame(identity: west, moving: true, elapsed: 0, at: 20, duration: 90)])
        expectEqual(near(midway[1].at, 20), true, "ytm-rs: 放到一半才补上时长、又从头来的,不往前挪")
        let listed = A.State(anchor: A.Anchor(identity: west, elapsed: 0, rawAt: 14.87, at: 14.34))
        expectEqual([A.needsArtwork(identity: west, moving: true, elapsed: 0, at: 15.49, duration: 90, state: listed),
                     A.needsArtwork(identity: west, moving: true, elapsed: 0, at: 15.49, duration: 0, state: listed)], [false, true],
                    "ytm-rs: 刚补上时长的不用问封面")
        // 出声之后才补位置的(进度 0.216),封面载入完原样再提交一遍;真又开播的位置不会一字不差。
        let sounding = replay([Frame(identity: take, moving: true, elapsed: nil, at: 717.07), Frame(identity: take, moving: true, elapsed: 0.216, at: 717.6),
                               Frame(identity: take, moving: true, elapsed: 0.216, at: 719.42)])
        expectEqual(near(sounding[2].elapsed, 0.216) && sounding[1].at != nil && sounding[2].at == sounding[1].at, true, "ytm-rs: 带着位置的原样重发不看封面,沿用上一份")
        // 换过会话才来的那份已经出声,之后没换会话的又一份 0 秒:真开播 52.500,2.76 秒后重发。
        func afterReset(_ first: Bool?, _ then: Bool?, _ at: Double = 55.79) -> Double? {
            replay([Frame(identity: take, moving: true, elapsed: nil, at: 50), Frame(identity: take, moving: true, elapsed: 0, at: 50.53, artwork: false),
                    Frame(identity: take, moving: true, elapsed: nil, at: 52.5), Frame(identity: take, moving: true, elapsed: 0, at: 53.03, artwork: first),
                    Frame(identity: take, moving: true, elapsed: 0, at: at, artwork: then)])[4].at
        }
        expectEqual([near(afterReset(false, true), 52.5), near(afterReset(nil, nil), 52.5), near(afterReset(false, false), 52.5),
                     near(afterReset(true, true), 52.5), near(afterReset(false, true, 62), 52.5), near(afterReset(nil, nil, 120), 120)],
                    [true, true, true, true, true, true], "ytm-rs: 出声之后没换过会话的不看封面,不受 5 秒窗口管,算重发;隔了 30 秒以上的不算")
        // 单曲循环回到开头:上一份停在 84 秒,换会话后真起点 80.000;封面 2.3 秒后重发,只认一次。
        let looped = replay([Frame(identity: take, moving: true, elapsed: 84, at: 74), Frame(identity: take, moving: true, elapsed: nil, at: 80),
                             Frame(identity: take, moving: true, elapsed: 0, at: 80.53, artwork: true), Frame(identity: take, moving: true, elapsed: 0, at: 82.83, artwork: true),
                             Frame(identity: take, moving: true, elapsed: 0, at: 82.83), Frame(identity: take, moving: true, elapsed: 0, at: 86)])
        expectEqual([near(looped[2].at, 80), near(looped[3].at, 80), near(looped[4].at, 80), near(looped[5].at, 86)], [true, true, true, true],
                    "ytm-rs: 循环、重放同一首的已经出声,封面重发沿用起点,再来一份是真开播")
        // 换了歌的第一份不算出声,封面来自缓存、之后才出声的用后一份。
        let changed = replay([Frame(identity: girls, moving: true, elapsed: 84, at: 74), Frame(identity: take, moving: true, elapsed: nil, at: 80),
                              Frame(identity: take, moving: true, elapsed: 0, at: 80.54, artwork: true), Frame(identity: take, moving: true, elapsed: 0, at: 83.52, artwork: true)])
        expectEqual(near(changed[3].at, 83.52), true, "ytm-rs: 换歌后封面已经在、又来一份的是真开播")
        // 重发之后又真开播:封面已经在了。
        let late = replay([Frame(identity: take, moving: true, elapsed: nil, at: 50), Frame(identity: take, moving: true, elapsed: 0, at: 50.53, artwork: false),
                           Frame(identity: take, moving: true, elapsed: 0, at: 51.2, artwork: true), Frame(identity: take, moving: true, elapsed: 0, at: 51.2),
                           Frame(identity: take, moving: true, elapsed: 0, at: 53.1, artwork: true)])
        expectEqual([near(late[2].at, 50), near(late[3].at, 50), near(late[4].at, 53.1)], [true, true, true],
                    "ytm-rs: 封面先到、之后才出声的,认下重发、再用真开播那份")
        let state = A.State(resetAt: 50, anchor: .init(identity: take, elapsed: 0, rawAt: 50.53, at: 50))
        func asks(_ identity: String, _ elapsed: Double?, _ at: Double, _ state: A.State) -> Bool {
            A.needsArtwork(identity: identity, moving: true, elapsed: elapsed, at: at, state: state)
        }
        var again = state, resetAgain = state, sounded = state
        sounded.anchor?.settled = true
        again.anchor?.repeatedAt = 51.2
        resetAgain.resetAt = 51
        expectEqual([asks(take, 0, 51.2, state), asks(take, 0, 50.53, state), asks(take, 0, 51.2, again), asks(take, 0, 51.5, resetAgain),
                     asks(girls, 0, 51.2, state), asks(take, 2.6, 51.2, state), asks(take, nil, 51.2, state), asks(take, 0, 50.53, A.State()),
                     asks(take, 0, 51.2, sounded)],
                    [true, false, false, false, false, false, false, false, false],
                    "ytm-rs: 只在同一首、还没出声、没换过会话、又来一份时刻不同的 0 秒锚点时才问封面")
        func payload(_ bundle: String, _ art: String) -> Data {
            Data(#"{"bundleIdentifier":"\#(bundle)","timestampEpochMicros":1798209251200000,"elapsedTimeMicros":0\#(art)}"#.utf8)
        }
        let ytmID = PlaybackPlayer.ytmRs.bundleIdentifier
        func art(_ data: Data, _ at: Double = 1_798_209_251.2) -> String {
            MediaControlClient.ytmRsSessionHasArtwork(payload: data, anchorAt: at).map { $0 ? "有" : "没有" } ?? "没问到"
        }
        expectEqual([art(payload(ytmID, #","artworkData":"iVBO""#)), art(payload(ytmID, "")), art(payload(ytmID, #","artworkData":"""#)),
                     art(payload(ytmID, #","artworkData":"iVBO""#), 1_798_209_250), art(payload("com.apple.Safari", "")), art(Data("null".utf8))],
                    ["有", "没有", "没有", "没问到", "没问到", "没问到"], "ytm-rs: 封面只认时刻对得上的那一份会话")
        let ytm = PlaybackPlayer.ytmRs.bundleIdentifier, now = Date(timeIntervalSince1970: 1_798_209_228)
        func stamp(_ at: Double) -> String { MediaControlMicros.timestampString((1_798_209_200 + at) * 1_000_000) ?? "" }
        func stale(_ elapsed: Double, bundleID: String) -> Bool {
            MediaControlClient.isStaleAnchorRepublish(
                last: .init(track: girls, elapsed: elapsed, timestamp: stamp(24.952), instant: Date(timeIntervalSince1970: 1_798_209_224.952)),
                track: girls, elapsed: elapsed, timestamp: stamp(27.456), duration: 235, bundleID: bundleID, now: now)
        }
        expectEqual([stale(0, bundleID: ytm), stale(0.3, bundleID: ytm), stale(0.31, bundleID: ytm),
                     stale(0, bundleID: PlaybackPlayer.spotify.bundleIdentifier)], [false, false, true, true],
                    "ytm-rs: 挪过之后时刻不同的开播锚点不当陈旧重发;播放中的、别家的照旧判")
    }

    // ---- 恢复锚点原样采信、自然切歌估计关掉 ----
    do {
        let ytm = PlaybackPlayer.ytmRs.bundleIdentifier
        expectEqual([LocalPlaybackSource.resumeReadingNeverLeads(bundleID: ytm),
                     LocalPlaybackSource.carriesGaplessLead(tier: .cleanExtrapolated, bundleID: ytm),
                     LocalPlaybackSource.snapsToReportedPosition(bundleID: ytm)], [true, false, true],
                    "ytm-rs: 开着暂停淡出,恢复锚点比暂停帧多出淡出那一截且是准的,不封顶;换歌锚点晚半秒,按连续性估出负数,不估自然切歌(晚的那截交开播锚点那道);"
                        + "挪过的开播锚点跟换会话那一拍起的表差在伺服门槛以下,偏差过线直接对齐")
    }

    // ---- 暂停再继续后又给旧位置盖了新时刻 ----
    do {
        let song = "Every Breath You Take|The Police|Synchronicity (Remastered 2003)"
        /// 一行流先交给 `nextResume`,再按解码那样过一遍,交回每一行解出来的位置和时刻。
        func run(_ lines: [Line], ownSeekBefore: Int? = nil) -> [(elapsed: Double?, at: Double?)] {
            var resume: A.Resume?, state = A.State(), was: Bool?
            return lines.enumerated().map { index, line in
                let identity = line.identity ?? song
                if ownSeekBefore == index { resume = nil }
                resume = A.nextResume(resume, identity: identity, playing: line.playing, started: was == false && line.playing,
                                      elapsed: line.elapsed, at: line.at, arrivedAt: line.arrivedAt)
                was = line.playing
                let read = A.withoutResumeEcho(resume, identity: identity, moving: line.playing, elapsed: line.elapsed, at: line.at)
                let out = A.fill(identity: identity, moving: line.playing, elapsed: read.elapsed, at: read.at, state: state)
                state = out.state
                return (out.elapsed, out.at)
            }
        }
        func line(_ playing: Bool, _ elapsed: Double?, _ at: Double, late: Double = 0.004, identity: String? = nil) -> Line {
            Line(identity: identity, playing: playing, elapsed: elapsed, at: at, arrivedAt: at + late)
        }
        /// 恢复于 `resumed`,之后来的 `after`:最后一行解出来的时刻是不是还是恢复那一刻。
        func kept(_ after: Line..., pausedAt: Double = 100, late: Double = 0.02, ownSeekBefore: Int? = nil) -> Bool {
            let out = run([line(false, 40.567, pausedAt), line(true, 40.567, pausedAt, late: late)] + after, ownSeekBefore: ownSeekBefore)
            return near(out.last?.at ?? nil, pausedAt) && near(out.last?.elapsed ?? nil, 40.567)
        }
        expectEqual([kept(line(true, 40.569, 100.549)), kept(line(true, 40.583, 100.55)), kept(line(true, 40.567, 100.674)),
                     kept(line(true, 40.569, 100.549), late: 0.079), kept(line(true, 40.569, 100.549), line(true, 40.569, 100.549)),
                     kept(line(true, 40.567, 100, late: 0.3), line(true, 40.569, 100.549))],
                    [true, true, true, true, true, true],
                    "ytm-rs 恢复: 恢复那一刻盖过时刻的,约 0.55 秒后同一个位置又盖一次,用前一份;重复解码、差十几毫秒、中间又来一行同一份的也认")
        /// 停下那份盖在 100、恢复那一行晚 `late` 才到,之后来 `after`:最后一行解出来的位置和时刻。
        func short(_ paused: Double, late: Double, _ after: Line...) -> [Double?] {
            let out = run([line(false, paused, 100), line(true, paused, 100, late: late)] + after)
            return [out.last?.elapsed ?? nil, out.last?.at ?? nil].map { $0.map { ($0 * 1000).rounded() / 1000 } }
        }
        expectEqual([short(40.567, late: 2.5, line(true, 40.709, 102.498)), short(40.567, late: 0.55, line(true, 40.569, 100.549)),
                     short(40.567, late: 0.51, line(true, 40.707, 100.56))],
                    [[40.709, 102.498], [40.569, 100.549], [40.707, 100.56]],
                    "ytm-rs 恢复: 在放那一行带着暂停时盖的旧时刻、新的一份紧跟着来,照收")
        // 停不到 1 秒:恢复那一刻没盖时刻,过一会儿来的那份位置是恢复点、时刻已经晚了。
        expectEqual([short(16.284, late: 0.45, line(true, 16.424, 101.021)), short(23.062, late: 0.37, line(true, 23.344, 100.637)),
                     short(37.037, late: 0.28, line(true, 37.224, 100.833), line(true, 37.224, 100.833)),
                     short(40.567, late: 0.18, line(true, 40.567, 100, late: 0.4), line(true, 40.569, 100.73)),
                     short(29.93, late: 0.08, line(true, 30.12, 100.545))],
                    [[16.424, 100.45], [23.344, 100.37], [37.224, 100.28], [40.567, 100.18], [30.12, 100]],
                    "ytm-rs 恢复: 停得短、恢复那一刻没盖时刻的,时刻换成恢复那一行到达的时候,位置照那份")
        expectEqual([short(51.766, late: 0.62, line(true, 51.859, 100.635), line(true, 51.999, 101.169)),
                     short(51.766, late: 0.62, line(true, 51.859, 100.48), line(true, 51.999, 100.98)),
                     short(51.766, late: 0.62, line(true, 51.859, 100.42), line(true, 51.999, 100.98)),
                     short(51.766, late: 0.62, line(true, 51.859, 100.69), line(true, 51.999, 101.2)),
                     short(51.766, late: 0.62, line(true, 45, 100.635), line(true, 45.001, 101.169)),
                     short(51.766, late: 0.62, line(true, 51.859, 100.635), line(true, 53, 101.8)),
                     short(51.766, late: 0.08, line(true, 51.859, 99.99), line(true, 51.859, 100.52))],
                    [[51.999, 100.635], [51.999, 100.48], [51.999, 100.98], [51.999, 101.2], [45.001, 101.169], [53, 101.8], [51.859, 100.52]],
                    "ytm-rs 恢复: 恢复那一刻的那份晚一点到、之后又重报的,从那份算起;离恢复太远、跳到别处、比写着的还旧的不接")
        expectEqual([short(40.567, late: 0.3, line(true, 40.567, 101.31)), short(40.567, late: 0.3, line(true, 40.89, 100.85)),
                     short(40.567, late: 0.3, line(true, 35.2, 100.85)), short(40.567, late: 0.3, line(true, 60, 100.5), line(true, 40.7, 100.9)),
                     short(40.567, late: -0.06, line(true, 40.569, 100.5))],
                    [[40.567, 101.31], [40.89, 100.85], [35.2, 100.85], [40.7, 100.9], [40.569, 100.5]],
                    "ytm-rs 恢复: 停得短的也一样,真停住、真往前走、跳走过、到得比盖的时刻还早的照收")
        expectEqual([kept(line(true, 40.567, 101.0)), kept(line(true, 40.62, 101.01)), kept(line(true, 40.567, 100.85))],
                    [false, false, false], "ytm-rs 恢复: 播放头真停住最早 1 秒后才报,那份照收")
        expectEqual([kept(line(true, 40.567, 100.09)), kept(line(true, 40.98, 100.55)), kept(line(true, 40.88, 100.55)),
                     kept(line(true, 40.55, 100.55)), kept(line(true, 35.567, 100.55)), kept(line(true, 41.117, 100.55))],
                    [false, false, false, false, false, false], "ytm-rs 恢复: 间隔、位置对不上的(慢速真往前走、往回跳、正常往前)照收")
        expectEqual([kept(line(true, 60, 100.2), line(true, 40.569, 100.6)), kept(line(true, 40.567, 100.55), ownSeekBefore: 2),
                     kept(line(true, nil, 100.3), line(true, 40.569, 100.6)),
                     kept(line(true, 40.569, 100.55, identity: "Roxanne|The Police|"))],
                    [false, false, false, false], "ytm-rs 恢复: 中间跳走过、Lyrimuse 发过跳转、换过会话、换了歌的照收")
        // 恢复后 0.5 秒又暂停再继续:停在差不多的位置,第二次恢复从自己那一刻算。
        let again = run([line(false, 40.567, 100), line(true, 40.567, 100, late: 0.02), line(false, 40.58, 100.5),
                         line(true, 40.58, 100.5, late: 0.3), line(true, 40.581, 100.8)])
        let twice = run([line(false, 40.567, 100), line(true, 40.567, 100, late: 0.02), line(false, 40.58, 100.5),
                         line(true, 40.58, 100.5, late: 0.02), line(true, 40.581, 101.05)])
        expectEqual([near(again.last?.at ?? nil, 100.8), near(twice.last?.at ?? nil, 100.5)], [true, true],
                    "ytm-rs 恢复: 紧接着再暂停再继续,前一次恢复不作数,按后一次自己的时刻")
        // 停着时那份不当在放的换;开头那一段归开播那几道;启动时整份吐出来的不是恢复。
        let paused = A.withoutResumeEcho(.init(identity: song, elapsed: 40.567, at: 100), identity: song, moving: false, elapsed: 40.569, at: 100.55)
        let opening = A.nextResume(nil, identity: song, playing: true, started: true, elapsed: 0.3, at: 100, arrivedAt: 100.02)
        let dump = A.nextResume(nil, identity: song, playing: true, started: false, elapsed: 40.567, at: 100, arrivedAt: 100.02)
        // 解码比流监听先看到换歌、先看到停下时也不能换错。
        let first = A.Resume(identity: song, elapsed: 40.567, at: 100)
        let foreign = A.withoutResumeEcho(first, identity: "Roxanne|The Police|", moving: true, elapsed: 40.569, at: 100.55)
        let stopped = A.nextResume(first, identity: song, playing: false, started: false, elapsed: 40.58, at: 100.5, arrivedAt: 100.504)
        expectEqual([near(paused.at, 100.55), opening == nil, dump == nil, near(foreign.at, 100.55), stopped == nil], [true, true, true, true, true],
                    "ytm-rs 恢复: 停着的、开头 0.3 秒内的、没看见从暂停变成在放的、别的歌不管,停了不再记")

        // 接上流监听和解码的整条路:同一份锚点原样交回,自己发过跳转就照收,中间插进别家的行照样认。
        let ytm = PlaybackPlayer.ytmRs.bundleIdentifier
        func stamp(_ at: Double) -> String { MediaControlMicros.timestampString((1_798_209_200 + at) * 1_000_000) ?? "" }
        func note(_ playing: Bool, _ elapsed: Double, _ at: Double, was: Bool?, bundleID: String = PlaybackPlayer.ytmRs.bundleIdentifier,
                  late: Double = 0.02) {
            A.noteStreamLine(merged: ["bundleIdentifier": bundleID, "title": "Resume", "artist": "selftest", "elapsedTime": NSNumber(value: elapsed),
                                      "timestamp": stamp(at)], wasPlaying: was, playing: playing,
                             arrivedAt: Date(timeIntervalSince1970: 1_798_209_200 + at + late))
        }
        func decode(_ elapsed: Double, _ at: Double) -> String? {
            A.filled(bundleID: ytm, identity: "Resume|selftest|", playing: true, elapsed: elapsed, timestamp: stamp(at), rate: 1).timestamp
        }
        func resumed() { note(false, 40.567, 10, was: true); note(true, 40.567, 10, was: false) }
        resumed(); note(true, 40.569, 10.549, was: true)
        let whole = decode(40.569, 10.549)
        resumed(); MediaControlClient.noteOwnSeek(to: 40.569, at: Date(timeIntervalSince1970: 1_798_209_210.3)); note(true, 40.569, 10.549, was: true)
        let sought = decode(40.569, 10.549)
        resumed(); note(true, 40.567, 10, was: true, bundleID: PlaybackPlayer.spotify.bundleIdentifier)
        let other = decode(40.569, 10.549)
        // 别家停下、退出,焦点还回来:整份重发的是那份重报。
        resumed(); note(true, 40.569, 10.549, was: true)
        note(true, 0, 11.7, was: true, bundleID: PlaybackPlayer.spotify.bundleIdentifier)
        note(false, 0, 11.7, was: true, bundleID: PlaybackPlayer.spotify.bundleIdentifier, late: 2.8)
        note(true, 40.569, 10.549, was: false, late: 4)
        let returned = decode(40.569, 10.549)
        // 别家占着时自己停过又继续:位置、时刻都换了,从这一次算。
        resumed(); note(true, 0, 11.7, was: true, bundleID: PlaybackPlayer.spotify.bundleIdentifier)
        note(true, 45.1, 16, was: false, late: 0.02)
        let restarted = decode(45.102, 16.55)
        note(false, 40.569, 10.549, was: true)
        expectEqual([whole, sought, other, returned, restarted], [stamp(10), stamp(10.549), stamp(10), stamp(10), stamp(16)],
                    "ytm-rs 恢复: 流监听记下、解码换回;Lyrimuse 自己跳过的照收,刚恢复就被别家抢走焦点、焦点又还回来的照样换回,别家占着时又恢复过的按后一次")
        let watcher = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MediaControlStreamWatcher.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(watcher, "let wasPlaying = lastPlaying\nif digest.pausedAtArrival { lastPlaying = false }\nif digest.resumedAtArrival { lastPlaying = true }\nYtmRsSessionAnchor.noteStreamLine(merged: digest.merged, wasPlaying: wasPlaying, playing: lastPlaying, arrivedAt: arrivedAt)"),
                    true, "ytm-rs 恢复接线: 流监听每行交一次,带上这一行之前在不在放")
    }

    // ---- 只认 ytm-rs、单问那份同一套 ----
    do {
        let raw = MediaControlMicros.timestampString(1000 * 1_000_000)
        let untouched = A.filled(bundleID: PlaybackPlayer.mygoMusic.bundleIdentifier, identity: "x", playing: true, elapsed: 0,
                                 timestamp: raw, rate: 1)
        expectEqual(untouched.timestamp == raw && untouched.elapsed == 0, true, "ytm-rs: 别家的锚点原样交回")
        // 记下的最近一份锚点交给遥控接口那层当系统锚点(位置、时刻);换了一首、停了不交。
        let ytm = PlaybackPlayer.ytmRs.bundleIdentifier
        _ = A.filled(bundleID: ytm, identity: "selftest|anchor|", playing: true, elapsed: 42, timestamp: raw, rate: 1)
        let kept = A.latestAnchor(identity: "selftest|anchor|")
        let other = A.latestAnchor(identity: "selftest|other|")
        _ = A.filled(bundleID: ytm, identity: "selftest|anchor|", playing: false, elapsed: 42, timestamp: raw, rate: 0)
        expectEqual([kept?.elapsed == 42 && kept?.at == 1000, other == nil, A.latestAnchor(identity: "selftest|anchor|") == nil],
                    [true, true, true], "ytm-rs: 这一首最近一份在走的锚点交出去,别的歌、停了之后不交")
        let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(src, "let ytmRs = YtmRsSessionAnchor.filled("), true, "ytm-rs 接线: 主路解码过这道")
        expectEqual(sourceHas(src, "timestamp = KuwoSessionAnchor.shifted(spotube.timestamp, by: kuwoLead)"), true,
                    "ytm-rs 接线: 挪过的时刻往下传")
        expectEqual(src.components(separatedBy: "snapshot = ytmRsProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1,
                    2, "ytm-rs 接线: 焦点被占时单问的两条路(暂停焦点顶替、焦点回退第二级)都接")
        expectEqual(PlaybackPlayer.ytmRs.needsAutomationPermission || PlaybackPlayer.ytmRs.needsFullDiskAccess
                        || PlaybackPlayer.ytmRs.needsAccessibilityPermission, false, "ytm-rs: 不要任何权限(只读系统会话)")
    }
    checkYtmRsRemote()
}

/// 数 `YtmRsEdition.didChange` 发了几次。通知在调 `refresh` 的线程上同步发,测试里没有并发。
private final class EditionChangeCount: @unchecked Sendable { var count = 0 }

/// Aeri(旧名 ytm-rs)界面上写哪个名字:按装着的那份的 `CFBundleName`,没装写 Aeri;原地升级后重看一遍就变;接线契约。
@MainActor
func runYtmRsEditionTests() {
    expectEqual([E.displayName(installed: false, bundleName: nil), E.displayName(installed: true, bundleName: "Aeri"),
                 E.displayName(installed: true, bundleName: "YT Music"), E.displayName(installed: true, bundleName: nil)],
                ["Aeri", "Aeri", "ytm-rs", "ytm-rs"], "Aeri 名字: 没装和新版写 Aeri,旧版(CFBundleName 是 YT Music)和读不出的写 ytm-rs")

    // 照两个版本真实的 Info.plist 写:0.5.0 的 CFBundleDisplayName 仍是 ytm-rs,0.4.1 两个字段都是 YT Music。
    let fm = FileManager.default
    let app = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-aeri-\(ProcessInfo.processInfo.processIdentifier)/ytm-rs.app")
    let plist = app.appendingPathComponent("Contents/Info.plist")
    defer { try? fm.removeItem(at: app.deletingLastPathComponent()) }
    func install(name: String, displayName: String) {
        let fields = ["CFBundleIdentifier": "io.github.grapedjuice.ytm-rs", "CFBundleName": name, "CFBundleDisplayName": displayName]
        try? fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0).write(to: plist, options: .atomic)
    }
    defer { _ = E.refresh(app: nil) }
    expectEqual(E.displayName, "Aeri", "Aeri 名字: 还没看过装的是哪一版时写 Aeri")
    install(name: "YT Music", displayName: "YT Music")
    expectEqual([E.refresh(app: app), E.refresh(app: app)], [true, false], "Aeri 名字: 名字变了才说变了")
    expectEqual([E.displayName, E.interfaceTitleKey], ["ytm-rs", "ytm-rs 接口"], "Aeri 名字: 装着旧版")
    install(name: "Aeri", displayName: "ytm-rs")
    expectEqual(E.refresh(app: app), true, "Aeri 名字: 同一个路径原地升级后重看,名字跟着变")
    expectEqual([E.displayName, E.interfaceTitleKey], ["Aeri", "Aeri 接口"], "Aeri 名字: 装着新版")
    install(name: "YT Music", displayName: "YT Music")
    _ = E.refresh(app: app)
    expectEqual([E.refresh(app: nil) ? "变了" : "没变", E.displayName], ["变了", "Aeri"], "Aeri 名字: 删掉旧版后回到 Aeri")

    // Discord 应用跟着同一个名字走:新版、没装用 Aeri 那个,旧版用 ytm-rs 那个;原地升级后跟着换,并发一次通知让状态重发。
    func discord() -> [String] {
        let id = DiscordPresence.applicationID(forBundleID: "io.github.grapedjuice.ytm-rs", webPlatformID: nil)
        let application = DiscordPresence.application(forApplicationID: id)
        return [id, application.registeredName, DiscordPresence.iconURL(of: application) ?? "",
                DiscordPresence.activity(DiscordPresence.Track(title: "歌", artist: "人", album: "", applicationID: id),
                                         statusLine: .title, now: Date()).applicationID]
    }
    func expected(_ id: String, _ name: String, _ hash: String) -> [String] {
        [id, name, "https://cdn.discordapp.com/app-icons/\(id)/\(hash).png?size=256", id]
    }
    let aeri = expected("1586242646102245528", "Aeri", "dc7b8057ac80a5eaab5780d0ec6db773")
    let former = expected("1580803972791533640", "ytm-rs", "107180005c55ed16fbeaa11c6ab6fe88")
    let notified = EditionChangeCount()
    let observer = NotificationCenter.default.addObserver(forName: E.didChange, object: nil, queue: nil) { _ in notified.count += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    _ = E.refresh(app: nil)
    expectEqual(discord(), aeri, "Aeri 的 Discord 应用: 没装用 Aeri 那个")
    install(name: "YT Music", displayName: "YT Music")
    _ = E.refresh(app: app)
    expectEqual(discord(), former, "Aeri 的 Discord 应用: 装着旧版用 ytm-rs 那个")
    expectEqual(notified.count, 1, "Aeri 的 Discord 应用: 版本变了发一次通知")
    _ = E.refresh(app: app)
    expectEqual(notified.count, 1, "Aeri 的 Discord 应用: 没变不发")
    install(name: "Aeri", displayName: "ytm-rs")
    expectEqual(discord(), former, "Aeri 的 Discord 应用: 还没重看之前不变")
    _ = E.refresh(app: app)
    expectEqual(discord(), aeri, "Aeri 的 Discord 应用: 运行中升级到新版后换成 Aeri 那个")
    expectEqual(notified.count, 2, "Aeri 的 Discord 应用: 升级也发一次通知")
    _ = E.refresh(app: nil)
    _ = E.refresh(app: app)
    expectEqual(discord(), aeri, "Aeri 的 Discord 应用: 装着新版用 Aeri 那个")

    let entry = SettingsSearchCatalog.entries.filter { $0.titleKey == "Aeri 接口" }
    expectEqual(entry.count == 1 && entry[0].alternateTitleKeys == ["ytm-rs 接口"]
                    && ["Aeri", "ytm-rs"].allSatisfy(entry[0].keywords.contains), true,
                "Aeri 名字: 设置搜索两个名字都登记着,打哪个都搜得到")
    expectEqual(PlaybackPlayer.ytmRs.rawValue == "ytm_rs" && PlaybackPlayer.ytmRs.bundleIdentifier == "io.github.grapedjuice.ytm-rs", true,
                "Aeri 名字: 标识、存储值不跟着改")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
    func source(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let revalidate = sourceBody("func revalidateSources() {", in: source("Settings/AppIconResolver.swift"))
    expectEqual(sourceHas(revalidate, "let operation = BlockOperation {\nlet changed = AppIconSourceStamp.changed(recorded)\nlet renamed = YtmRsEdition.refresh()")
                    && sourceHas(revalidate, "if renamed { AppIconCache.shared.objectWillChange.send() }")
                    && !sourceHas(revalidate, "sources.isEmpty"), true,
                "Aeri 名字(契约): 有 App 切到前台时在后台重看,变了让界面重画;一个图标都没读过也照看")
    expectEqual(sourceHas(source("AppDelegate.swift"), "Task.detached(priority: .utility) {\nYtmRsEdition.refresh()\nlet bundleIDs = AppIconCache.prefetchBundleIDs()"), true,
                "Aeri 名字(契约): 启动时在后台先看一遍")
    expectEqual(sourceHas(source("Settings/PlaybackPlayerMeta+Generated.swift"), "case .ytmRs: return YtmRsEdition.displayName")
                    && sourceHas(source("LyricsManager/LyricsManagerView.swift"), "case \"ytmrs\": return YtmRsEdition.displayName"), true,
                "Aeri 名字(契约): 播放器名、歌词来源名都跟着装着的版本走")
    expectEqual(sourceHas(source("Settings/DiscordPresencePreview.swift"), "case .ytmRs, .aeri: player = .ytmRs"), true,
                "Aeri 的 Discord 应用(契约): 设置页预览里两个应用都画本机装着的那个图标")
    let search = source("Settings/SettingsSearch.swift")
    expectEqual(sourceHas(search, "cached.language == language, cached.playerName == playerName")
                    && sourceHas(search, "let shown = entry.alternateTitleKeys.first { $0 == YtmRsEdition.interfaceTitleKey } ?? entry.titleKey"), true,
                "Aeri 名字(契约): 搜索结果列现在写着的那个标题,名字变了不用旧的那份缓存")
    let rows = source("SettingsView.swift")
    expectEqual(rows.contains("title: YtmRsEdition.displayName == YtmRsEdition.formerName ? L10n.t(\"ytm-rs 接口\") : L10n.t(\"Aeri 接口\")"), true,
                "Aeri 名字(契约): 设置里那一行的标题按装着的版本二选一")
}
