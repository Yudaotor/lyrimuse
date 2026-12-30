import Foundation
@testable import LyrimuseCore

private typealias C = CoverStartAnchor
private typealias A = YtmRsSessionAnchor
private typealias MC = MediaControlClient

/// 媒体事件流漏了换歌那几行时的开播锚点(02 章决策 465)。
@MainActor
func runStartGapTests() {
    checkCoverStart()
    checkCoverStartReplay()
    checkCoverStartStream()
    checkPlexampSkipStart()
    checkStartGapWiring()
    checkYtmRsMissedFrame()
    checkRadioEstimate()
    checkPearStall()
}

private let foobar = PlaybackPlayer.foobar2000.bundleIdentifier, mygo = PlaybackPlayer.mygoMusic.bundleIdentifier
private func near(_ a: Double?, _ b: Double, _ tol: Double = 0.02) -> Bool { a.map { abs($0 - b) <= tol } ?? false }
private func text(_ v: [Double?]) -> String { v.map { $0.map { String(format: "%+.3f", $0) } ?? "nil" }.joined(separator: " ") }

private func checkCoverStart() {
    func state(_ lines: [(String, Bool, Double?, Double?)]) -> C.State {
        lines.reduce(C.State()) { C.next($0, identity: $1.0, moving: $1.1, elapsed: $1.2, at: $1.3) }
    }
    let old = ("旧", true, Optional(0.0), Optional(100.0))
    func covered(_ s: C.State, _ cover: Bool? = true) -> C.State { var s = s; s.cover = cover; return s }
    let one = state([old, ("新", true, 0, 200.5)])
    expectEqual([one.startAt, C.movedStart(covered(one), at: 200.5)], [200.5, 200.5 - 0.54], "开播封面锚点: 只见过一份又带真封面,往前挪 0.54")
    expectEqual([C.movedStart(covered(one, false), at: 200.5), C.movedStart(covered(one, nil), at: 200.5), C.movedStart(covered(one), at: 230)],
                [nil, nil, nil], "开播封面锚点: 没有真封面、没问到、不是那一份,都不挪")
    let two = state([old, ("新", true, 0, 200), ("新", true, 0, 200.54)])
    expectEqual([two.followed, C.movedStart(covered(two), at: 200) == nil, C.movedStart(covered(two), at: 200.54) == nil], [true, true, true],
                "开播封面锚点: 两份都见到,不挪")
    expectEqual(state([old, ("新", true, 0, 200), ("新", true, 0, 200.000001)]).followed, false, "开播封面锚点: 同一份重读不算后一份")
    expectEqual(state([old, ("新", true, 0, 200), ("新", false, 5, 205)]).followed, true, "开播封面锚点: 停过就不再算")
    expectEqual(C.movedStart(covered(state([("新", true, 0, 200)])), at: 200), nil, "开播封面锚点: 头一次见到的曲目(刚启动)不挪")
    expectEqual([state([old, ("新", true, 0.3, 200)]).startAt != nil, state([old, ("新", true, 0.31, 200)]).startAt == nil,
                 state([old, ("新", false, 0, 200)]).startAt == nil, state([old, ("新", true, nil, 200)]).startAt == nil],
                [true, true, true, true], "开播封面锚点: 只认在放、位置 0.3 秒以内的")
    expectEqual([C.needsCover(one, at: 200.5, now: 201.19), C.needsCover(one, at: 200.5, now: 201.21), C.needsCover(two, at: 200.54, now: 230),
                 C.needsCover(covered(one, false), at: 200.5, now: 230), C.needsCover(one, at: 210, now: 230)],
                [false, true, false, false, false], "开播封面锚点: 打下 0.7 秒之后还只有这一份才问,问到了不再问")
    var asked = one
    asked.asks = 3
    expectEqual(C.needsCover(asked, at: 200.5, now: 230), false, "开播封面锚点: 最多问三次")

    func payload(_ bundle: String, _ art: String?) -> Data {
        var p: [String: Any] = ["bundleIdentifier": bundle, "timestampEpochMicros": 200_500_000]
        p["artworkData"] = art
        return try! JSONSerialization.data(withJSONObject: p)
    }
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    expectEqual([MC.sessionHasRealCover(payload: payload(foobar, png), bundleID: foobar, anchorAt: 200.5),
                 MC.sessionHasRealCover(payload: payload(foobar, nil), bundleID: foobar, anchorAt: 200.5),
                 MC.sessionHasRealCover(payload: payload(mygo, png), bundleID: foobar, anchorAt: 200.5),
                 MC.sessionHasRealCover(payload: payload(foobar, png), bundleID: foobar, anchorAt: 200.6)],
                [true, false, nil, nil], "开播封面锚点: 有图、没图、别家的、别的时刻的")
}

/// 从系统会话 JSON 走到屏上位置。真起点在 0 秒,晚的那份锚点打在 0.54。
@MainActor
private func checkCoverStartReplay() {
    let probe = C.coverProbe
    defer { C.coverProbe = probe; C.resetForTesting() }
    func run(_ bundle: String, cover: Bool?, first: Bool = false, start: Double = 0.54, line: Bool = false, early: Bool = false) -> [Double?] {
        C.resetForTesting()
        // 锚点打下不到 0.7 秒时系统还没挂上封面,问不出来。
        var clock = 0.0
        C.coverProbe = { _, at in clock - at < 0.7 ? nil : cover }
        let rig = ReplayRig("start-gap-\(bundle)-\(cover.map(String.init) ?? "nil")-\(first)-\(start)-\(line)")
        // 带小数:整秒的时刻会被当成截断过的,加半秒。放在过去:问封面按真实此刻算锚点打下多久了。
        let zero = 1_798_500_000.273
        func tick(_ title: String, _ el: Double, _ ts: Double, _ t: Double) {
            let payload: [String: Any] = ["bundleIdentifier": bundle, "title": title, "artist": "Lyrimuse测试", "album": "补漏", "playing": true,
                                          "playbackRate": 1, "durationMicros": 180_000_000, "timestampEpochMicros": Int64((zero + ts) * 1_000_000),
                                          "elapsedTimeMicros": Int64(el * 1_000_000), "elapsedTimeNowMicros": Int64((el + t - ts) * 1_000_000)]
            clock = zero + t
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let snapshot = MC.rawSnapshot(fromPayload: data, now: Date(timeIntervalSince1970: zero + t))?.0 else { return }
            rig.tick(snapshot, at: Date(timeIntervalSince1970: zero + t))
        }
        func off(_ t: Double) -> Double? { rig.shown(at: Date(timeIntervalSince1970: zero + t)).map { $0 - t } }
        if !first { for t in [-6.0, -4, -2] { tick("上一首", 0, -50, t) } }
        if line { tick("这一首", 0, 0, 0.05) }
        if early { tick("这一首", 0, start, 0.7) }
        var mid: Double?
        for t in [1.8, 3.8, 5.8, 7.8] { tick("这一首", 0, start, t); if t == 1.8 { mid = off(1.9) } }
        return early ? [mid, off(4), off(8)] : [off(4), off(8)]
    }
    // MyGo 的开播锚点另有按混音缓冲的后挪(决策 452),两家都拿没有封面、第一份就准的那次当基准。
    for bundle in [foobar, mygo] {
        let bare = run(bundle, cover: false, start: 0)
        guard let base = bare[0] else { expectEqual(true, false, "回放·开播封面锚点: 基准没有位置(\(bundle))"); continue }
        expectEqual([abs(base) < 0.4, near(bare[1], base)], [true, true], "回放·开播封面锚点: 没有封面的那份不动(\(bundle) \(text(bare)))")
        let missed = run(bundle, cover: true)
        expectEqual(missed.allSatisfy { near($0, base) }, true, "回放·开播封面锚点: 只见到晚的那份,挪回真起点(\(bundle) \(text(missed)))")
        let early = run(bundle, cover: true, early: true)
        expectEqual(early.allSatisfy { near($0, base) }, true, "回放·开播封面锚点: 先按晚的时刻读到过,认出来那一拍就对齐(\(bundle) \(text(early)))")
        let unknown = run(bundle, cover: nil)
        expectEqual(unknown.allSatisfy { near($0, base - 0.54) }, true, "回放·开播封面锚点: 问不到封面就照原样(\(bundle) \(text(unknown)))")
        let launch = run(bundle, cover: true, first: true)
        expectEqual(launch.allSatisfy { near($0, base - 0.54) }, true, "回放·开播封面锚点: 启动时已经在放的不挪(\(bundle) \(text(launch)))")
    }
    let both = run(foobar, cover: true, line: true)
    expectEqual(both.allSatisfy { near($0, 0) }, true, "回放·开播封面锚点: 两份都见到,照旧用第一份(\(text(both)))")
    let other = run(PlaybackPlayer.vox.bundleIdentifier, cover: true)
    expectEqual(other.allSatisfy { near($0, -0.54) }, true, "回放·开播封面锚点: 别家不动(\(text(other)))")
}

private typealias YtmFrame = (id: String, el: Double?, at: Double, dur: Double?)

private func checkYtmRsMissedFrame() {
    func run(_ frames: [YtmFrame]) -> Double? {
        var state = A.State(), last: Double?
        for f in frames {
            let r = A.fill(identity: f.id, moving: true, elapsed: f.el, at: f.at, duration: f.dur, state: state)
            state = r.state; last = r.at
        }
        return last
    }
    let old: [YtmFrame] = [("旧", nil, 100, 180), ("旧", 0, 100.53, 180)]
    expectEqual(near(run(old + [("新", 0, 130.53, 176)]), 130.03, 0.001), true, "Aeri 漏事件: 没见过换会话那一帧,往前挪 0.5")
    expectEqual(near(run(old + [("新", nil, 130, 176), ("新", 0, 130.53, 176)]), 130, 0.001), true, "Aeri 漏事件: 见过那一帧的照旧挪到那一刻")
    expectEqual(near(run([("新", 0, 130.53, 176)]), 130.53, 0.001), true, "Aeri 漏事件: 刚启动,没有上一份的不挪")
    expectEqual(A.missedSessionFrame(identity: "新", at: 100, state: { var s = A.State(); _ = s; s = A.fill(identity: "旧", moving: true, elapsed: 0, at: 100.53, duration: 180, state: s).state; return s }()),
                false, "Aeri 漏事件: 比上一份还早的不算")
    expectEqual(near(run(old + [("新", 12, 130.53, 176)]), 130.53, 0.001), true, "Aeri 漏事件: 不在开头的不挪")
    expectEqual(near(run(old + [("旧", 0, 130.53, 180)]), 130.53, 0.001), true, "Aeri 漏事件: 同一首跳回开头不挪")
    expectEqual(near(run([("旧", nil, 100, 32), ("旧", 0, 100.53, 32), ("新", 0, 131.9, 176)]), 131.4, 0.001), true, "Aeri 漏事件: 自然连播只挪一次")
}

private func checkRadioEstimate() {
    let now = Date(timeIntervalSince1970: 1_798_570_000)
    func at(_ ago: Double, playing: Bool = true, key: String = "旧", observed: Double? = nil) -> Double? {
        let previous = RadioTrackClock.State(trackKey: key, position: 30, tickedAt: now.addingTimeInterval(-ago), playing: playing)
        return RadioTrackClock.startedAt(observed: observed.map { now.addingTimeInterval(-$0) }, previous: previous, trackKey: "新", now: now)
            .map { now.timeIntervalSince($0) }
    }
    expectEqual([near(at(2), 1), near(at(6), 3), near(at(2, observed: 0.3), 0.3)], [true, true, true],
                "电台漏事件: 取两拍中点,事件流报过的照用报的")
    expectEqual([at(6.1), at(0), at(2, playing: false), at(2, key: "新")], [nil, nil, nil, nil],
                "电台漏事件: 隔太久、同一刻、上一拍停着、没换歌的不估")
    expectEqual(RadioTrackClock.startedAt(observed: nil, previous: nil, trackKey: "新", now: now), nil, "电台漏事件: 头一次见到的不估")
}

private func checkPearStall() {
    let pear = PlaybackPlayer.pearDesktop.bundleIdentifier
    func hold(_ bundle: String?, _ playing: Bool?, _ rate: Double?, _ el: Double?) -> Double? {
        MC.pearStallPosition(bundleID: bundle, playing: playing, playbackRate: rate, elapsedTime: el)
    }
    expectEqual([hold(pear, true, 0, 89), hold(pear, true, 0, 0.2)], [89, 0.2], "Pear 跳到没缓冲的位置: 在放、速率 0,停在新位置")
    expectEqual([hold(pear, true, 0, 0), hold(pear, true, 1, 89), hold(pear, true, nil, 89), hold(pear, false, 0, 89), hold(pear, nil, 0, 89),
                 hold(pear, true, 0, nil), hold(PlaybackPlayer.anyListen.bundleIdentifier, true, 0, 89), hold(nil, true, 0, 89)],
                [nil, nil, nil, nil, nil, nil, nil, nil], "Pear 跳到没缓冲的位置: 开播那份、在走的、停着的、别家的不算")
}

/// 真机录到的整份行的样子;测试一律从原始行经 `digest` 走,合并状态里留哪些键由它定。
private func rawStreamLine(_ bundle: String, _ title: String, micros: Int64, rate: Int) -> String {
    "{\"type\":\"data\",\"diff\":false,\"payload\":{\"playbackRate\":\(rate),\"timestampEpochMicros\":\(micros),\"album\":\"补漏\",\"elapsedTimeMicros\":0,"
        + "\"playing\":true,\"bundleIdentifier\":\"\(bundle)\",\"title\":\"\(title)\",\"artist\":\"测\",\"durationMicros\":180000000}}"
}

private func digested(_ raw: String, _ merged: [String: Any]) -> [String: Any] {
    MediaControlStreamWatcher.digest(line: Data(raw.utf8), merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_798_576_251)).merged
}

/// 事件流那一行跟轮询记同一份状态;挪过的时刻只放行更早的。
private func checkCoverStartStream() {
    defer { C.resetForTesting() }
    let zero = 1_798_500_000.273
    func stamp(_ t: Double) -> String { MediaControlMicros.timestampPrefix + String(Int64(((zero + t) * 1_000_000).rounded())) }
    var merged: [String: Any] = [:]
    func feed(_ raw: String) {
        merged = digested(raw, merged)
        C.noteStreamLine(merged: merged)
    }
    func line(_ title: String, _ t: Double, rate: Int = 1) {
        feed(rawStreamLine(foobar, title, micros: Int64(((zero + t) * 1_000_000).rounded()), rate: rate))
    }
    /// 封面挂上时那一行只带时刻。
    func again(_ t: Double) {
        feed("{\"type\":\"data\",\"diff\":true,\"payload\":{\"timestampEpochMicros\":\(Int64(((zero + t) * 1_000_000).rounded()))}}")
    }
    func poll(_ t: Double) -> String? {
        C.shifted(bundleID: foobar, title: "新", artist: "测", album: "补漏", playing: true, elapsed: 0, timestamp: stamp(t), rate: 1,
                  now: Date(timeIntervalSince1970: zero + t + 5), hasCover: { _, _ in true })
    }
    func run(_ body: () -> Void, then t: Double) -> Bool {
        C.resetForTesting()
        merged = [:]
        line("旧", -60)
        body()
        return poll(t) != stamp(t)
    }
    expectEqual([run({}, then: 0.54), run({ line("新", 0) }, then: 0.54), run({ line("新", 0); again(0.54) }, then: 0.54),
                 run({ line("新", 0.54) }, then: 0.54), run({ line("新", 0.54, rate: 0) }, then: 0.54)],
                [true, false, false, true, false], "开播封面锚点: 事件流见过前一份、见到时没在走的都不挪,只见过后一份的照挪")

    let last = MC.PlayingAnchor(track: "新|测", elapsed: 0, timestamp: stamp(0.54), instant: Date(timeIntervalSince1970: zero + 0.54))
    func stale(_ t: Double, moved: Bool) -> Bool {
        MC.isStaleAnchorRepublish(last: last, track: "新|测", elapsed: 0, timestamp: stamp(t), duration: 180, bundleID: foobar,
                                  now: Date(timeIntervalSince1970: zero + 2), coverStartMoved: moved)
    }
    expectEqual([stale(0, moved: true), stale(1.08, moved: true), stale(1.08, moved: false)], [false, true, true],
                "开播封面锚点: 挪早的采信,更晚的重报照旧不信")
}

/// 靠真机才走得到的几处接线。
private func checkPlexampSkipStart() {
    let id = PlaybackPlayer.plexamp.bundleIdentifier
    defer { PlexampSkipStart.resetForTesting() }
    var merged: [String: Any] = [:]
    func feed(_ raw: String) {
        merged = digested(raw, merged)
        PlexampSkipStart.noteStreamLine(merged: merged)
    }
    func line(_ title: String, bundle: String = id) { feed(rawStreamLine(bundle, title, micros: 1_798_576_250_724_521, rate: 1)) }
    let empty = "{\"type\":\"data\",\"diff\":false,\"payload\":{}}", pause = "{\"type\":\"data\",\"diff\":true,\"payload\":{\"playing\":false}}"
    func direct(_ body: () -> Void) -> Bool {
        PlexampSkipStart.resetForTesting()
        merged = [:]
        body()
        return PlexampSkipStart.isDirect(title: "新", artist: "测", album: "补漏")
    }
    expectEqual([direct { line("旧"); line("新") }, direct { line("旧"); line("新"); line("新") },
                 direct { line("旧"); feed(empty); line("新") }, direct { line("旧"); feed(pause); line("新") },
                 direct { line("新") }, direct { line("旧", bundle: PlaybackPlayer.foobar2000.bundleIdentifier); line("新") },
                 direct { line("旧") }, direct { line("旧"); line("新"); line("旧") }],
                [true, true, false, false, false, false, false, false],
                "Plexamp 下一首: 只有在放着、会话没撤空就换名的才算,撤空过的、停着换的、头一首、别家换过来的不算")
}

private func checkStartGapWiring() {
    let core = "Sources/LyrimuseCore/Local/"
    guard let watcher = try? String(contentsOfFile: core + "MediaControlStreamWatcher.swift", encoding: .utf8),
          let source = try? String(contentsOfFile: core + "LocalPlaybackSource.swift", encoding: .utf8),
          let client = try? String(contentsOfFile: core + "MediaControlClient.swift", encoding: .utf8) else { return }
    expectEqual(sourceHas(watcher, "CoverStartAnchor.noteStreamLine(merged: digest.merged)"), true, "补漏接线: 事件流每行都记开播锚点")
    expectEqual([sourceHas(watcher, "PlexampSkipStart.noteStreamLine(merged: digest.merged)"),
                 sourceHas(source, "direct: PlexampSkipStart.isDirect(title: lastSnapshot?.title, artist: lastSnapshot?.artist, album: lastSnapshot?.album))")],
                [true, true], "补漏接线: Plexamp 下一首按事件流分")
    expectEqual(sourceHas(sourceBody("public static func sessionHasRealCover(payload", in: client),
                          "return !KnownPlaceholderArtwork.isPlaceholder(image)"), true, "补漏接线: 光盘占位图不算真封面")
    expectEqual(sourceHas(client, "startedAt: RadioTrackClock.startedAt( observed: startedAt, previous: radioClockState, trackKey: trackKey, now: now)"),
                true, "补漏接线: 电台漏了换歌时刻时估一个")
    expectEqual(sourceHas(client, "?? Self.pearStallPosition(bundleID: raw.bundleIdentifier, playing: playing, playbackRate: raw.playbackRate, elapsedTime: raw.elapsedTime)"),
                true, "补漏接线: Pear 缓冲时停住")
}
