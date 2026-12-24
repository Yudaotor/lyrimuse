import Foundation
import LyrimuseCore

private typealias H = BodianPlayhead
private typealias I = BodianPlayerInfo
private typealias MC = MediaControlClient
private typealias C = BodianControls
private typealias F = BodianFavorite
/// 一段真声:从 `from` 到 `to`,真起点 `origin`。
private typealias Truth = (name: String, from: Double, to: Double, origin: Double)

/// 波点音乐:整秒读数的起点区间与位置那块表(开播、恢复、暂停、跳转、换歌带旧进度、单曲循环)、歌手里的零宽空格、
/// 事件流回放对真声、伺服回放、登记与接线契约。数照真机录到的读数与只录它声音的互相关真值(16 章波点音乐一节)。
@MainActor
func runBodianTests() {
    let t0 = Date(timeIntervalSince1970: 1_797_900_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    func a(_ el: Double, _ t: Double, _ track: String = "甲", playing: Bool = true, rate: Double = 1) -> H.Anchor {
        H.Anchor(track: track, elapsed: el, at: at(t), playing: playing, rate: rate)
    }

    // ---- 一份读数框出的区间、起点、准不准 ----
    do {
        let span = H.interval(a(5, 10))
        expectEqual([near(span.lo.timeIntervalSince(t0), 4), near(span.hi.timeIntervalSince(t0), 5)], [true, true],
                    "波点 表: 整秒 5 在 10 秒报的,起点在 (4, 5]")
        var c = H.advance(nil, anchor: a(5, 10), now: at(10))
        expectEqual([c.kind.rawValue, c.phase.rawValue], ["joined", "running"], "波点 表: 放到一半才见到,按区间收窄")
        expectEqual([near(H.position(c, now: at(10)), 5.5), H.isPrecise(c)], [true, false], "波点 表: 只有一份读数时取中点、不算准")
        c = H.advance(c, anchor: a(5, 10.55), now: at(10.55))
        expectEqual([near(c.lo.timeIntervalSince(t0), 4.55), near(c.hi.timeIntervalSince(t0), 5), H.isPrecise(c)], [true, true, true],
                    "波点 表: 第二份读数把区间收到 0.45 秒,算准")
        let same = H.advance(c, anchor: a(5, 10.55), now: at(11.4))
        expectEqual(same, c, "波点 表: 轮询读回同一份读数,表不动")
        expectEqual(H.advance(c, anchor: a(4, 9.4), now: at(11)), c, "波点 表: 比手里那份还旧的读数不收")
        let wide = H.advance(H.advance(nil, anchor: a(5, 10), now: at(10)), anchor: a(5, 10.1), now: at(10.1))
        expectEqual([wide.anchors, H.isPrecise(wide) ? 1 : 0], [2, 0], "波点 表: 两份读数区间还有 0.9 秒宽,不算准")
        var late = H.advance(H.advance(nil, anchor: a(0, 20), now: at(20)), anchor: a(0, 20.5), now: at(20.5))
        late.prior = at(19)
        expectEqual(near(H.start(late).timeIntervalSince(t0), 19.5), true, "波点 表: 推算的起点跑出区间时夹到边上")
        late.prior = at(21)
        expectEqual(near(H.start(late).timeIntervalSince(t0), 20), true, "波点 表: 推算的起点比区间晚时同样夹到边上")
        let touching = H.advance(c, anchor: a(5, 11.03), now: at(11.03))
        expectEqual([touching.kind.rawValue, String(touching.anchors)], ["joined", "3"], "波点 表: 差不到 0.05 秒的抖动算接得上")
        expectEqual(near(H.start(touching).timeIntervalSince(t0), 5.015), true, "波点 表: 抖动那截两边各让一半")
        let jumped = H.advance(c, anchor: a(60, 11.1), now: at(11.1))
        expectEqual([jumped.kind.rawValue, String(jumped.anchors), String(H.isPrecise(jumped))], ["seek", "1", "false"],
                    "波点 表: 接不上就是跳转,重新收")
        expectEqual(near(H.position(jumped, now: at(11.1)), 60.5), true, "波点 表: 跳转后第一份取那一秒的中点")
        // 这一段的起点在 (4.55, 5];11.1 秒报的 5 说起点晚于 5.1,是一份过时的读数。
        let stale = H.advance(c, anchor: a(5, 11.1), now: at(11.1))
        expectEqual([stale.kind.rawValue, String(stale.doubted), String(stale.anchors), String(H.start(stale) == H.start(c))],
                    ["joined", "true", "2", "true"], "波点 表: 慢了一点的单份读数先存疑,表不动")
        expectEqual(H.advance(stale, anchor: a(5, 11.1), now: at(11.5)), stale, "波点 表: 存疑的那份被轮询再读一遍,不算第二份")
        let back = H.advance(stale, anchor: a(6, 11.6), now: at(11.6))
        expectEqual([back.kind.rawValue, String(back.doubted), String(back.anchors)], ["joined", "false", "3"], "波点 表: 下一份接得回,原来那段照走")
        let moved = H.advance(stale, anchor: a(5, 11.65), now: at(11.65))
        expectEqual([moved.kind.rawValue, String(moved.doubted), String(moved.anchors)], ["seek", "false", "1"], "波点 表: 连着两份接不上就是真退了,开新段")
        expectEqual([H.advance(c, anchor: a(3, 11.1), now: at(11.1)).kind, H.advance(c, anchor: a(8, 11.1), now: at(11.1)).kind], [.seek, .seek],
                    "波点 表: 退得多、往前跳的当场开新段")
        let looped = H.advance(c, anchor: a(0, 11.1), now: at(11.1))
        expectEqual([looped.kind.rawValue, near(looped.lo.timeIntervalSince(t0), 10.55).description], ["start", "true"],
                    "波点 表: 同一首回到开头,起点不早于上一份读数")
    }

    // ---- 停住的位置 ----
    do {
        func p(_ e: Double?, _ r: Double, _ spill: Double = 0) -> String {
            let v = H.pausedPosition(estimated: e, reported: r, spillSecs: spill)
            return "\(fmt(v.position)) \(v.exact)"
        }
        expectEqual([p(6.4, 6), p(5.8, 6), p(7.2, 6), p(5.5, 6), p(7.5, 6), p(nil, 6), p(nil, 0), p(7.3, 6, 0.5)],
                    ["6.400 true", "6.000 true", "6.990 true", "6.500 false", "6.500 false", "6.500 false", "0.000 false", "7.300 true"],
                    "波点 停住: 推算的落在那一秒里原样用,差一点夹到边上,差多了、没得推算取中点")
        expectEqual(H.isPrecise(H.advance(H.advance(nil, anchor: a(5, 10), now: at(10)), anchor: a(5, 11, playing: false), now: at(11))), false,
                    "波点 停住: 停着的不标准")
    }

    // ---- 恢复、开播、速率 0 ----
    do {
        var c = H.advance(nil, anchor: a(5, 10), now: at(10))
        for (el, t) in [(5.0, 10.55), (6.0, 11.1)] { c = H.advance(c, anchor: a(el, t), now: at(t)) }
        let shown = H.position(c, now: at(11.4))
        c = H.advance(c, anchor: a(6, 11.1, playing: false), pauseAt: at(11.4), now: at(11.6))
        expectEqual([near(c.held, shown), c.heldIsExact], [true, true], "波点 暂停: 按暂停信号到达那一刻停住")
        // 没有信号:轮询晚 1.5 秒才读到停了,最后一份读数在 13.3。
        var run = H.advance(nil, anchor: a(5, 10), now: at(10))
        for (el, t) in [(5.0, 10.55), (6.0, 11.1)] { run = H.advance(run, anchor: a(el, t), now: at(t)) }
        let zero = H.position(run, now: at(13.3)) - 13.3
        let unseen = H.advance(run, anchor: a(8, 13.3, playing: false), now: at(14.8))
        let quick = H.advance(run, anchor: a(8, 13.3, playing: false), now: at(13.4))
        let after = H.advance(run, anchor: a(8, 13.3, playing: false, rate: 0), now: at(14.8))
        let told = H.advance(unseen, anchor: a(8, 13.3, playing: false), pauseAt: at(13.45), now: at(15))
        let stranger = H.advance(unseen, anchor: a(8, 13.3, playing: false), pauseAt: at(14.9), now: at(15))
        let again2 = H.advance(told, anchor: a(8, 13.3, playing: false), pauseAt: at(13.7), now: at(15.2))
        expectEqual([unseen, quick, after, told, stranger, again2].map { fmt($0.held - zero) + " " + $0.phase.rawValue },
                    ["13.580", "13.400", "13.300", "13.450", "13.580", "13.450"].map { $0 + " paused" },
                    "波点 暂停: 没有信号的按最后一份读数之后那一小截估,补来的信号按信号,隔得远的信号不是它的")
        c = H.advance(c, anchor: a(6, 11.1), now: at(20))
        expectEqual([c.phase.rawValue, fmt(H.position(c, now: at(20.5)))], ["waiting", fmt(shown)],
                    "波点 恢复: 先到的那份时刻还是旧的,停在原处等")
        let resumed = H.advance(c, anchor: a(6, 20.6), now: at(20.61))
        expectEqual([resumed.kind.rawValue, String(H.isPrecise(resumed)), String(near(H.position(resumed, now: at(21.6)), shown + 1))],
                    ["resume", "true", "true"], "波点 恢复: 没有更近的信号时按带新时刻那一份起表,从停住的位置接着走")
        func resumedAt(_ clock: H.Clock, stamp: Double) -> Double {
            H.position(H.advance(clock, anchor: a(6, stamp), now: at(stamp)), now: at(20.4)) - shown
        }
        let again = H.advance(H.advance(c, anchor: a(6, 11.1, playing: false), now: at(20.05)), anchor: a(6, 20.1), now: at(20.1))
        expectEqual([near(resumedAt(c, stamp: 20.1), 0.4), near(resumedAt(c, stamp: 20.29), 0.4), near(resumedAt(c, stamp: 20.35), 0.05),
                     near(H.position(again, now: at(20.4)) - shown, 0.3)], [true, true, true, true],
                    "波点 恢复: 从「报在放」那一行到达起表,隔 0.3 秒以上才来的新时刻按它自己,又停过的重新算")
        let moved = H.advance(c, anchor: a(40, 20.6), now: at(20.61))
        expectEqual([moved.kind.rawValue, String(moved.prior == nil), String(H.isPrecise(moved))], ["resume", "true", "false"],
                    "波点 恢复: 暂停着跳转过,停住的位置对不上就不倒推")
        let parked = H.advance(c, anchor: a(40, 19, playing: false), now: at(19))
        expectEqual([fmt(parked.held), String(parked.heldIsExact)], ["40.500", "false"], "波点 暂停中跳转: 换到新位置那一秒的中点")
        // 停着时 Lyrimuse 自己发跳转:停在目标上,不退成那一秒的中点。
        let paused = H.advance(c, anchor: a(6, 11.1, playing: false), now: at(20.1))
        let own = H.sought(paused, to: 72.63)
        let landed = H.advance(own, anchor: a(72, 21, playing: false, rate: 0), now: at(21))
        let sameRow = H.advance(own, anchor: a(6, 11.1, playing: false), pauseAt: at(11.4), now: at(22))
        expectEqual([own, landed, sameRow].map { fmt($0.held) + " " + String($0.heldIsExact) }, Array(repeating: "72.630 true", count: 3),
                    "波点 暂停中自己跳转: 发出去、读回那一秒、还没读回来都停在目标上")
        let twice = H.advance(H.sought(own, to: 65.21), anchor: a(72, 21, playing: false, rate: 0), now: at(21))
        expectEqual(fmt(H.advance(twice, anchor: a(65, 21.3, playing: false, rate: 0), now: at(21.3)).held), "65.210",
                    "波点 暂停中自己跳转: 连着跳,前一次的读数晚到不影响后一次停在目标上")
        expectEqual(fmt(H.advance(landed, anchor: a(30, 23, playing: false, rate: 0), now: at(23)).held), "30.500",
                    "波点 暂停中自己跳转: 之后在波点里拖到别处,照旧取那一秒的中点")
        let goOn = H.advance(landed, anchor: a(72, 30), now: at(30))
        expectEqual([goOn.kind.rawValue, String(near(H.position(goOn, now: at(31)), 73.63)), String(goOn.soughtPosition == nil)],
                    ["resume", "true", "true"], "波点 暂停中自己跳转: 恢复从目标接着走,目标作废")
        expectEqual(H.sought(resumed, to: 20), resumed, "波点 自己跳转: 在放时不动表,照读数开新段")
        let stalled = H.advance(resumed, anchor: a(7, 21.2, rate: 0), now: at(21.2))
        expectEqual([stalled.phase.rawValue, String(near(stalled.held, shown + 0.6))], ["waiting", "true"],
                    "波点 缓冲: 报在放、速率 0,停在走到的地方")
    }
    do {
        var c = H.advance(H.advance(nil, anchor: a(69, 80), now: at(80)), anchor: a(15, 81, "乙", playing: false, rate: 0), now: at(81))
        expectEqual([c.kind.rawValue, c.phase.rawValue, fmt(H.position(c, now: at(81.5)))], ["start", "paused", "0.000"],
                    "波点 换歌: 整帧带着上一首的进度也从 0 等着")
        c = H.advance(c, anchor: a(15, 81, "乙", rate: 0), now: at(81.02))
        expectEqual([c.phase.rawValue, fmt(H.position(c, now: at(81.5)))], ["waiting", "0.000"], "波点 换歌: 报在放、还没出声,停在 0")
        c = H.advance(c, anchor: a(0, 81.76, "乙", rate: 0), now: at(81.77))
        expectEqual([fmt(H.position(c, now: at(82.3))), fmt(H.position(c, now: at(82.42))), String(H.isLoading(c, now: at(82.42)))],
                    ["0.500", "0.000", "true"], "波点 开播: 0 秒那份读数之后 0.04 秒起走,0.65 秒没等到在走的读数就回 0 等着")
        c = H.advance(c, anchor: a(0, 82.29, "乙"), now: at(82.3))
        expectEqual([near(H.position(c, now: at(90)), 8.2), H.isPrecise(c)], [true, true], "波点 开播: 等到在走的读数接着走")
        let late = H.advance(H.advance(nil, anchor: a(69, 80), now: at(80)), anchor: a(0, 81, "乙", playing: false, rate: 0), now: at(81))
        let first = H.advance(late, anchor: a(0, 81.56, "乙"), now: at(81.57))
        expectEqual([near(first.lo.timeIntervalSince(t0), 81), near(first.hi.timeIntervalSince(t0), 81.56)], [true, true],
                    "波点 开播: 没有速率 0 那份读数时,起点不早于换歌那一帧")
    }

    // ---- 换歌后现加载:出声比 0 秒读数晚(真机录到的两首,时刻减去真起点) ----
    do {
        func play(_ frames: [(el: Double, t: Double, rate: Double)]) -> [H.Clock] {
            var c: H.Clock? = H.advance(nil, anchor: a(69, 90), now: at(90))
            return frames.map { f in
                c = H.advance(c, anchor: a(f.el, 100 + f.t, "丙", rate: f.rate), now: at(100 + f.t + 0.01))
                return c!
            }
        }
        // 《小半》:整帧 −2.54、0 秒读数 −1.50,出声时补报的一份 +0.010。
        let slow = play([(9, -2.539, 0), (0, -1.504, 0), (0, 0.010, 1), (0, 0.567, 1), (1, 1.077, 1), (1, 1.618, 1)])
        expectEqual([near(H.position(slow[2], now: at(100.5)), 0.502), H.isPrecise(slow[2]), near(H.position(slow[5], now: at(102)), 2.002)],
                    [true, true, true], "波点 现加载: 隔了很久才来的在走读数就是出声那一刻")
        // 《侧脸》:0 秒读数 −0.418、下一份 +0.157,间隔跟平常一样,靠后面的读数推翻。
        let near2 = play([(0, -1.311, 0), (0, -0.418, 0), (0, 0.157, 1), (0, 0.666, 1), (1, 1.201, 1), (1, 1.769, 1)])
        expectEqual([near2[4].prior == nil, near2[5].prior == nil, abs(H.position(near2[5], now: at(102)) - 2) < 0.1], [false, true, true],
                    "波点 现加载: 后面的读数说起点更晚,推算作废、取区间中点")
        // 《山海的浩瀚》:平常开播,推算一直留着。
        let usual = play([(0, -0.801, 0), (0, -0.085, 0), (0, 0.445, 1), (0, 0.953, 1), (1, 1.515, 1), (2, 2.067, 1), (2, 2.613, 1)])
        expectEqual([usual[6].prior != nil, abs(H.position(usual[6], now: at(103)) - 3) < 0.05], [true, true], "波点 开播: 平常的开播推算留着")
    }

    // ---- 歌手里的零宽空格 ----
    do {
        let raw = "终\u{200B}究\u{200B}会\u{200B}黯\u{200B}然\u{200B}"
        expectEqual([I.cleaned(raw), I.cleaned(raw, bundleID: I.bundleID), I.cleaned("A B"), I.cleaned(nil)],
                    ["终究会黯然", "终究会黯然", "A B", nil], "波点 歌手: 去掉零宽空格,别的不动")
        expectEqual(I.cleaned(raw, bundleID: PlaybackPlayer.kuwo.bundleIdentifier), raw, "波点 歌手: 别的播放器原样交回")
        expectEqual([I.normalizedFields(["bundleIdentifier": I.bundleID, "artist": raw])["artist"] as? String,
                     I.normalizedFields(["bundleIdentifier": "com.apple.Music", "artist": raw])["artist"] as? String],
                    ["终究会黯然", raw], "波点 歌手: 事件流合并状态同样只清波点的")
        let probed = MediaControlSnapshot.forReplay(title: "红色高跟鞋", artist: raw, album: nil, duration: 152, elapsedTime: 2,
                                                    playing: true, playbackRate: 1, bundleIdentifier: I.bundleID, anchorElapsedTime: 2)
        expectEqual([I.cleaned(probed).artist, fmt(I.cleaned(probed).anchorElapsedTime)], ["终究会黯然", "2.000"],
                    "波点 歌手: 单问那份清过文字、别的字段不丢")
    }

    do {
        let line = #"{"type":"data","diff":true,"payload":{"playbackRate":0,"playing":true}}"#
        func merged(_ bundle: String) -> [String: Any] {
            MediaControlStreamWatcher.digest(line: Data(line.utf8), merged: ["bundleIdentifier": bundle, "playbackRate": 1], arrivedAt: at(0)).merged
        }
        expectEqual((merged(I.bundleID)["playbackRate"] as? NSNumber)?.doubleValue, 0, "波点 事件流: 合并状态跟着速率走")
    }

    bodianReading()
    bodianLeftover()
    replayBodianStream()
    bodianContracts()
    bodianControlRules()
    bodianFavoriteRules()
    bodianTrackChangeRules()
}

/// 事件流一行:`at` 是读数的时刻(nil = 这一行没带新时刻),`arrives` 是到达时刻(nil = 读数时刻之后 0.01 秒)。
private struct Line {
    var at: Double?
    var el: Double?
    var rate: Double?
    var playing: Bool?
    var title: String?
    var arrives: Double?
}

private func p(_ at: Double, _ el: Double? = nil, rate: Double? = nil) -> Line { Line(at: at, el: el, rate: rate) }
private func flip(_ playing: Bool, _ arrives: Double) -> Line { Line(playing: playing, arrives: arrives) }

/// 真机录到的事件流整段喂 `MediaControlStreamWatcher.digest` → `BodianPlayhead.observe`,每 0.1 秒按轮询那一路读一次,跟只录波点声音
/// 互相关出的真起点比;同一批读数再过一遍 `LocalPlaybackSource`,比屏上显示的位置。
@MainActor
private func replayBodianStream() {
    let base = 1_797_960_000.0
    func at(_ s: Double) -> Date { Date(timeIntervalSince1970: base + s) }
    let artist = "终\u{200B}究\u{200B}"

    func run(_ name: String, _ lines: [Line], truth: [Truth], still: [(from: Double, to: Double, at: Double)],
             tolerance: Double, settled: Double, poll: Double = 0.1) {
        H.reset()
        defer { H.reset() }
        let rig = BodianRig()
        var merged: [String: Any] = [:]
        var worst: [String: Double] = [:], worstShown: [String: Double] = [:], stillWorst = 0.0, zero = true
        var now = 0.0, index = 0
        let schedule = lines.map { $0.arrives ?? ($0.at! + 0.01) }
        now = schedule[0]
        let end = max(truth.map(\.to).max() ?? 0, still.map(\.to).max() ?? 0)
        var due: Double?
        var lastPoll = -1.0
        while now < end {
            var arrived = false
            while index < lines.count, schedule[index] <= now + 1e-9 {
                let l = lines[index]
                var fields: [String] = []
                if let title = l.title {
                    fields += ["\"title\":\"\(title)\"", "\"artist\":\"\(artist)\"", "\"durationMicros\":152000000",
                               "\"bundleIdentifier\":\"\(H.bundleID)\"", "\"processIdentifier\":67234"]
                }
                if let t = l.at { fields.append("\"timestampEpochMicros\":\(Int(((base + t) * 1_000_000).rounded()))") }
                if let el = l.el { fields.append("\"elapsedTimeMicros\":\(Int(el * 1_000_000))") }
                if let rate = l.rate { fields.append("\"playbackRate\":\(Int(rate))") }
                if let playing = l.playing { fields.append("\"playing\":\(playing)") }
                let json = "{\"type\":\"data\",\"diff\":\(l.title == nil),\"payload\":{\(fields.joined(separator: ","))}}"
                let d = MediaControlStreamWatcher.digest(line: Data(json.utf8), merged: merged, arrivedAt: at(schedule[index]))
                merged = d.merged
                H.observe(merged: merged, arrivedAt: at(schedule[index]), pausedAtArrival: d.pausedAtArrival)
                index += 1
                arrived = true
            }
            func read() -> H.Reading? {
                H.reading(track: MediaControlSnapshot.trackKey(artist: I.cleaned(merged["artist"] as? String), title: merged["title"] as? String),
                          playing: merged["playing"] as? Bool ?? false, rate: (merged["playbackRate"] as? NSNumber)?.doubleValue,
                          anchorElapsed: (merged["elapsedTime"] as? NSNumber)?.doubleValue,
                          anchorAt: MediaControlClient.parseTimestamp(merged["timestamp"] as? String), pauseAt: nil, now: at(now))
            }
            if let reading = read() {
                // App 侧的节奏:事件流每一行、约好的补查、2 秒一次的轮询各读一次。
                if arrived || (due.map { now >= $0 } ?? false) || now - lastPoll >= 2 {
                    rig.tick(title: merged["title"] as? String ?? "", reading: reading, playing: merged["playing"] as? Bool ?? false, now: at(now))
                    lastPoll = now
                    due = reading.dueBy.map { $0.timeIntervalSince1970 - base }
                }
                for t in truth where now >= t.from && now <= t.to {
                    let off = reading.position - (now - t.origin)
                    if abs(off) > abs(worst[t.name] ?? 0) { worst[t.name] = off }
                    if now >= t.from + settled, let shown = rig.shown(at: at(now)) {
                        let off = shown - (now - t.origin)
                        if abs(off) > abs(worstShown[t.name] ?? 0) { worstShown[t.name] = off }
                    }
                }
                for s in still where now >= s.from && now <= s.to {
                    stillWorst = max(stillWorst, abs(reading.position - s.at))
                    if s.at == 0, reading.position > 0.001 { zero = false }
                }
            }
            now += poll
        }
        let off = truth.map { "\($0.name) 表\(String(format: "%+.3f", worst[$0.name] ?? 9)) 屏\(String(format: "%+.3f", worstShown[$0.name] ?? 9))" }
        expectEqual(truth.allSatisfy { abs(worst[$0.name] ?? 9) <= tolerance }, true, "波点 回放·\(name): 每一段的表对真声差不到 \(tolerance) 秒(\(off))")
        expectEqual(truth.allSatisfy { abs(worstShown[$0.name] ?? 9) <= tolerance }, true, "波点 回放·\(name): 屏上位置同样(\(off))")
        if !still.isEmpty {
            expectEqual([stillWorst <= 0.1, zero], [true, true], "波点 回放·\(name): 停着、还没出声的那几段停在原处(\(stillWorst))")
        }
    }

    // r5:放到一半接上 → 停 6 / 12 / 18 秒各恢复一次。第二段真起点按停住处连续推出(950.807)。
    var r5: [Line] = [Line(at: 947.34, el: 2, rate: 1, playing: true, title: "红色高跟鞋")]
    r5 += [p(947.837), p(948.406, 3), p(948.951, 4), p(949.508), p(950.077, 5), p(950.588), p(951.122, 6), flip(false, 951.295), p(951.722, rate: 0),
           flip(true, 957.228), p(957.232, rate: 1), p(957.772), p(958.287, 7), p(958.832, 8), p(959.388), p(959.934, 9), p(960.487), p(961.025, 10),
           flip(false, 961.185), p(961.625, rate: 0), flip(true, 973.168), p(973.174, rate: 1), p(973.704), p(974.238, 11), p(974.748), p(975.26, 12),
           p(975.828, 13), p(976.375), p(976.895, 14), flip(false, 977.29), p(977.477), flip(true, 995.268), p(995.286), p(995.844, 15), p(996.362),
           p(996.889, 16), p(997.434), p(997.969, 17), p(998.491), p(998.995, 18), p(999.501), p(1000.035, 19), flip(false, 1000.425), p(1000.617)]
    run("停 6、12、18 秒恢复", r5,
        truth: [("停 6 秒", 957.25, 961.1, 950.807), ("停 12 秒", 973.2, 977.2, 962.796), ("停 18 秒", 995.3, 1000.4, 980.781)],
        still: [(961.3, 973.1, 10.378), (977.4, 995.2, 14.494)], tolerance: 0.15, settled: 0)

    // v1:机器忙,恢复时带新时刻的那份比出声晚 0.07、0.12、0.10 秒,「报在放」那一行照旧准。真起点按录到的声音。
    var busy: [Line] = [Line(at: 812.756, el: 136, rate: 0, playing: false, title: "九万字"), flip(true, 812.76), p(813.478, 0), p(815.793, rate: 1)]
    busy += [p(817.322, 1), p(817.886, 2), p(818.915, 3), p(820.019, 4), flip(false, 820.373), p(820.54, rate: 0), flip(true, 824.472),
             p(824.577, rate: 1), p(825.083, 5), p(826.153, 6), p(827.26, 7), p(828.369, 8), p(829.458, 9), p(829.991, 10), p(831.033, 11),
             p(832.125, 12), p(833.233, 13), flip(false, 833.351), p(833.814, rate: 0), flip(true, 844.641), p(844.785, rate: 1), p(845.313, 14),
             p(846.415, 15), p(847.483, 16), p(848.569, 17), p(849.659, 18), p(850.711, 19), p(851.258, 20), p(852.347, 21), p(853.463, 22),
             p(854.524, 23), p(855.605, 24), p(856.657, 25), flip(false, 856.685), p(857.238, rate: 0), flip(true, 872.569), p(872.688, rate: 1),
             p(873.223, 26), p(874.328, 27), p(875.389, 28)]
    run("机器忙时停了再放三次", busy,
        truth: [("第一次", 824.65, 833.3, 819.876), ("第二次", 844.85, 856.6, 831.172), ("第三次", 872.75, 875.4, 847.068)],
        still: [(820.4, 824.4, 4.592), (833.4, 844.6, 13.475)], tolerance: 0.05, settled: 0)

    // r4:跳到 60 秒,放到曲尾自然连播。真起点在换歌那一帧之后约 0.8 秒。
    var r4: [Line] = [Line(at: 834.91, el: 21, rate: 1, playing: true, title: "如今一个人听歌")]
    r4 += [p(835.438, 22), p(835.987, 23), p(836.524), p(837.05, 60), p(837.566), p(838.133, 61), p(838.683), p(839.224, 62), p(839.748), p(840.269, 63),
           p(840.815), p(841.361, 64), p(841.895), p(842.424, 65), p(842.929), p(843.444, 66), p(843.996, 67), p(844.53), p(845.043, 68), p(845.577),
           p(846.086, 69), p(846.643), flip(false, 846.9), Line(at: 847.231, el: 0, rate: 0, playing: false, title: "眼泪是回到过去的时光机"),
           flip(true, 847.26), flip(false, 847.28), flip(true, 847.3), p(847.973), p(848.489, rate: 1), p(849.053, 1), p(849.6), p(850.15, 2), p(850.7),
           p(851.25, 3), p(851.8), p(852.35, 4)]
    run("跳转后自然连播", r4, truth: [("自然连播", 848.05, 852.3, 848.016)], still: [(847.35, 847.9, 0)], tolerance: 0.12, settled: 0)

    // r4:按「下一首」,换歌整帧还带着上一首的 15 秒。真起点 864.771。
    var next: [Line] = [Line(at: 862.9, el: 14, rate: 1, playing: true, title: "眼泪是回到过去的时光机"), p(863.44, 15)]
    next += [Line(at: 863.972, el: 15, rate: 0, playing: false, title: "半生雪"), flip(true, 864), flip(false, 864.02), flip(true, 864.05), p(864.726, 0),
             p(865.253, rate: 1), p(865.805, 1), p(866.316), p(866.826, 2), p(867.348), p(867.893, 3), p(868.44), p(868.95, 4), p(869.503),
             p(870.018, 5), p(870.57), p(871.115, 6), p(871.672)]
    run("按下一首", next, truth: [("下一首", 864.8, 871.7, 864.771)], still: [(864.1, 864.7, 0)], tolerance: 0.1, settled: 0)

    // r4:换歌后没有速率 0 的 0 秒读数那一种。真起点 872.562。
    let bare: [Line] = [Line(at: 871.672, el: 6, rate: 1, playing: true, title: "半生雪"),
                        Line(at: 872.266, el: 0, rate: 0, playing: false, title: "丙"), flip(true, 872.3), p(872.83, rate: 1), p(873.36), p(873.9, 1),
                        p(874.45), p(874.98, 2), p(875.52), p(876.05, 3), p(876.59, 4), p(877.1)]
    run("换歌少一份读数", bare, truth: [("少一份", 872.9, 877.5, 872.562)], still: [(872.4, 872.7, 0)], tolerance: 0.3, settled: 0)

    // r15:要现加载的,速率 0 的 0 秒读数连着来两份才出声(《Enough》那种隔 4.6 秒的同样)。真起点 816.440。
    var load: [Line] = [Line(at: 812.3, el: 8, rate: 1, playing: true, title: "成全"),
                        Line(at: 812.829, el: 9, rate: 0, playing: false, title: "发如雪"), flip(true, 812.84), p(814.435, 0), flip(false, 814.46), flip(true, 814.47),
                        p(814.966), p(816.398, rate: 1), p(816.912), p(817.423), p(817.98, 1), p(818.503, 2), p(819.049), p(819.618, 3), p(820.158),
                        p(820.697, 4), p(821.22), p(821.746, 5), p(822.288)]
    run("现加载、0 秒读数来两份", load, truth: [("现加载", 816.5, 822.5, 816.440)], still: [(815.0, 816.38, 0)], tolerance: 0.12, settled: 0)
    // 同上只来一份的(《小孩》那种,隔 0.94 秒出声)。
    load = [Line(at: 100, el: 9, rate: 0, playing: false, title: "小孩"), flip(true, 100.02), p(101, 0), p(101.94, rate: 1), p(102.47), p(103.0, 1), p(103.55)]
    run("现加载、0 秒读数来一份", load, truth: [("现加载", 102, 103.6, 101.93)], still: [(101.7, 101.92, 0)], tolerance: 0.12, settled: 0)
    // 机器忙:41.294 那份报的还是 40(该是 41),下一份就对了。真起点按录到的声音是 0。
    let stale: [Line] = [Line(at: 36.386, el: 36, rate: 1, playing: true, title: "Again")]
        + [(36.897, 36), (37.454, 37), (38.011, 37), (38.561, 38), (39.068, 39), (39.614, 39), (40.159, 40), (40.705, 40), (41.294, 40), (41.794, 41),
           (42.304, 42), (42.860, 42), (43.415, 43), (43.949, 43), (44.462, 44), (44.971, 44), (45.482, 45), (46.028, 45), (46.539, 46), (47.074, 47),
           (47.641, 47), (48.197, 48), (48.714, 48), (49.264, 49)].map { p($0.0, $0.1) }
    run("夹一份过时的读数", stale, truth: [("过时一份", 39.2, 49.5, 0)], still: [], tolerance: 0.06, settled: 0)

    // r4-final:换过来 0.6 秒后又报一份上一首的秒数、时刻是新的。一首是「停着、6 秒」,随后才来 0 秒读数;一首停着时切走,直接来在走的读数。
    let lateOne: [Line] = [Line(at: 98.6, el: 4, rate: 1, playing: true, title: "旧歌"), p(99.14, 5), p(99.7), p(100.2, 6),
                           Line(at: 100.698, el: 0, rate: 0, playing: false, title: "我要"), Line(at: 101.342, el: 6, rate: 0, playing: false, arrives: 101.382),
                           flip(true, 101.4), p(101.884, 0, rate: 0), p(102.528, rate: 1), p(103.093), p(103.647, 1), p(104.148)]
    run("换歌后迟到一份上一首的秒数", lateOne, truth: [("我要", 102.6, 104.3, 102.37)], still: [(100.75, 101.88, 0)], tolerance: 0.5, settled: 0)
    let lateTwo: [Line] = [Line(at: 97.5, el: 1, rate: 1, playing: true, title: "旧歌"), p(98.05, 2), p(98.6), p(99.15, 3), flip(false, 99.21), p(99.4, rate: 0),
                           Line(at: 100, el: 0, rate: 0, playing: false, title: "新歌"), p(100.68, 3, rate: 0), flip(true, 101.29), p(101.31, 0, rate: 1),
                           p(101.85), p(102.36, 1), p(102.9), p(103.45, 2)]
    run("停着切歌后迟到一份上一首的秒数", lateTwo, truth: [("新歌", 101.4, 103.6, 101.2)], still: [(100.05, 101.28, 0)], tolerance: 0.35, settled: 0)
    H.reset()
}

/// 屏上那一层:表的读数按快照喂 `LocalPlaybackSource`,取当时显示的位置。
@MainActor
private final class BodianRig {
    let defaults: UserDefaults
    let source: LocalPlaybackSource

    init() {
        defaults = InMemoryUserDefaults.make()!
        source = LocalPlaybackSource.makeForPositionReplay(environment: PlaybackPositionEnvironment(
            defaults: defaults, readPositionBias: { nil }, writePositionBias: { _ in }, outputRoute: { nil },
            browserProbeTrackChanged: { _, _ in }, browserProbeKick: { _, _, _ in }, browserProbeConsume: { _, _, _ in nil },
            browserProbeReopenAfterResume: { _ in }, spotifyProbeTrackChanged: { _, _ in }, spotifyProbeConsume: { _, _, _ in nil },
            spotifyProbeRequestConfirmation: { _ in }, latestAnchorPublishedWhilePaused: { false }))
    }

    func tick(title: String, reading: H.Reading, playing: Bool, now: Date) {
        var s = MediaControlSnapshot.forReplay(title: title, artist: "终究", album: nil, duration: 152, elapsedTime: reading.position,
                                               playing: playing, playbackRate: playing && !reading.waiting ? 1 : 0,
                                               bundleIdentifier: H.bundleID, anchorElapsedTime: nil, capturedAt: now)
        if reading.waiting {
            s = s.withLXMusicClock(position: reading.position, playing: true, rate: 1, waiting: true)
        }
        s.positionIsPrecise = reading.precise
        source.replayPosition(s, now: now)
    }

    func shown(at now: Date) -> Double? { source.replayPositionMs(at: now).map { Double($0) / 1000 } }
}

/// 进表的入口:旧歌晚到的读数不进表、没收够读数时约补读。
private func bodianReading() {
    let base = Date(timeIntervalSince1970: 1_797_910_000)
    func at(_ s: Double) -> Date { base.addingTimeInterval(s) }
    func read(_ track: String, _ el: Double, _ anchorAt: Double, now: Double) -> H.Reading? {
        H.reading(track: track, playing: true, rate: 1, anchorElapsed: el, anchorAt: at(anchorAt), pauseAt: nil, now: at(now))
    }
    H.reset()
    let first = read("乙", 0, 10, now: 10)
    expectEqual(first?.dueBy, at(10 + H.waitingRecheckSecs), "波点 补读: 刚开的一段隔 0.4 秒再读")
    _ = read("乙", 0, 10.5, now: 10.5)
    let before = read("乙", 1, 11.05, now: 11.05)
    _ = read("甲", 200, 9.8, now: 11.1)
    let after = read("乙", 1, 11.05, now: 11.05)
    expectEqual(after, before, "波点 表: 换歌之前读的上一首晚到,不冲掉新歌的表")
    var last = after
    for (el, t) in [(1.0, 11.6), (2, 12.1), (2, 12.65), (3, 13.2)] { last = read("乙", el, t, now: t) }
    expectEqual([last?.dueBy == nil, last?.precise == true], [true, true], "波点 补读: 收够 6 份就不再约")
    let doubted = read("乙", 3, 14.5, now: 14.5)
    expectEqual(doubted?.dueBy, at(14.5 + H.waitingRecheckSecs), "波点 补读: 收够了又来一份存疑的,照样约下一次")
    expectEqual(H.reading(track: "乙", playing: true, rate: 1, anchorElapsed: nil, anchorAt: at(14), pauseAt: nil, now: at(14)), nil,
                "波点 表: 没带进度的那一份不算")
    func opening(_ el: Double, _ anchorAt: Double, now: Double) -> H.Reading? {
        H.reading(track: "丙", playing: true, rate: 0, anchorElapsed: el, anchorAt: at(anchorAt), pauseAt: nil, now: at(now))
    }
    _ = opening(15, 20, now: 20.02)
    let going = opening(0, 20.76, now: 20.96), loading = opening(0, 20.76, now: 21.5)
    expectEqual([going?.waiting, going?.precise, loading?.waiting, loading?.precise], [false, true, true, false],
                "波点 开播: 0 秒读数推的起点算准的,判成还在加载就不算")
    H.reset()
}

/// 换歌后迟到的上一首秒数:认得出才不采信,这一首里真停下、跳转、冷启动接着放的都照常。
private func bodianLeftover() {
    let base = Date(timeIntervalSince1970: 1_797_910_000)
    func anchor(_ track: String, _ el: Double, _ at: Double, playing: Bool = false, rate: Double = 0) -> H.Anchor {
        H.Anchor(track: track, elapsed: el, at: base.addingTimeInterval(at), playing: playing, rate: rate)
    }
    /// 一串读数走完之后停在哪。
    func held(_ anchors: [H.Anchor]) -> Double? {
        var clock: H.Clock?
        for a in anchors { clock = H.advance(clock, anchor: a, now: a.at) }
        return clock.map { H.position($0, now: anchors.last!.at.addingTimeInterval(0.1)) }
    }
    let old = anchor("甲", 40, 10, playing: true, rate: 1), change = anchor("乙", 0, 10.5)
    expectEqual([39.0, 40, 41].map { held([old, change, anchor("乙", $0, 11)]) }, [0, 0, 0], "波点 迟到秒数: 跟上一首差 1 秒以内都不采信")
    expectEqual([held([old, change, anchor("乙", 38, 11)]), held([old, change, anchor("乙", 42, 11)]), held([old, change, anchor("乙", 90, 11)])],
                [38.5, 42.5, 90.5], "波点 迟到秒数: 差得更多是加载途中跳转过,照采信")
    expectEqual(held([old, change, anchor("乙", 0, 10.8, playing: true), anchor("乙", 40, 11)]), 0, "波点 迟到秒数: 夹在 0 秒读数之后也不采信")
    expectEqual(held([old, change, anchor("丙", 0, 10.7), anchor("丙", 40, 11)]), 0, "波点 迟到秒数: 连着切两首,迟到的是最早那首的")
    expectEqual(held([old, change, anchor("乙", 0, 11, playing: true, rate: 1), anchor("乙", 40, 60)]), 40.5,
                "波点 迟到秒数: 出过声之后停在同一秒是真停")
    let sounded = [old, change, anchor("乙", 0, 10.8, playing: true), anchor("乙", 0, 11.3, playing: true, rate: 1)]
    expectEqual((held(sounded + [anchor("乙", 39, 50.3, playing: true, rate: 1), anchor("乙", 40, 51)]) ?? 0) >= 40, true,
                "波点 迟到秒数: 预加载好的开播接着走、停在同一秒也是真停")
    let short = anchor("甲", 0, 10, playing: true, rate: 1)
    expectEqual((held([short, change, anchor("乙", 0, 10.8, playing: true), anchor("乙", 0, 11.3)]) ?? 0) > 0.3, true,
                "波点 迟到秒数: 上一首刚起头就切走,新歌刚出声就暂停照样停在走到的地方")
    expectEqual([held([anchor("乙", 40, 10)]), held([anchor("乙", 40, 10), anchor("乙", 41, 11)]), held([anchor("乙", 0, 10), anchor("乙", 1, 11)])],
                [40.5, 41.5, 1.5], "波点 迟到秒数: 冷启动停在中间、停着跳转不受影响")
    expectEqual([H.isLeftover(anchor("乙", 40, 11, playing: true, rate: 1), H.advance(H.advance(nil, anchor: old, now: old.at), anchor: change, now: change.at)),
                 H.isLeftover(anchor("乙", 40, 11), H.advance(H.advance(nil, anchor: old, now: old.at), anchor: change, now: change.at))],
                [false, true], "波点 迟到秒数: 速率不为 0 的是真从中间放起")
}

/// 登记与接线契约。
@MainActor
private func bodianContracts() {
    let bodian = PlaybackPlayer.bodian
    expectEqual([bodian.bundleIdentifier, H.bundleID, I.bundleID], Array(repeating: "cn.wenyu.bodian.bodianPc", count: 3), "波点 登记: bundle id")
    let last = MC.PlayingAnchor(track: "a|b", elapsed: 5, timestamp: "T1", instant: Date())
    expectEqual([bodian, .netease].map { MC.isStaleAnchorRepublish(last: last, track: "a|b", elapsed: 5, timestamp: "T2", duration: 200,
                                                                   bundleID: $0.bundleIdentifier, now: Date()) },
                [false, true], "波点 读数: 同一秒报两份都收,别的播放器同样的序列照旧当重发丢掉")
    expectEqual([LocalPlaybackSource.snapsToReportedPosition(bundleID: H.bundleID),
                 LocalPlaybackSource.resumeReadingNeverLeads(bundleID: H.bundleID),
                 LocalPlaybackSource.learnsAnchorLag(bundleID: H.bundleID)],
                [true, true, false], "波点 位置: 表的位置原样采信,不再学锚点滞后")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func sourceText(_ path: String) -> String {
        (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    }
    let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
    let vlcTarget = MediaControlClient.FocusFallbackTarget(bundleID: PlaybackPlayer.vlc.bundleIdentifier, player: .vlc)
    expectEqual([MediaControlClient.asksBodianWithoutFocus(fallbackTarget: nil, players: [.auto]),
                 MediaControlClient.asksBodianWithoutFocus(fallbackTarget: nil, players: [.vlc, .bodian]),
                 MediaControlClient.asksBodianWithoutFocus(fallbackTarget: nil, players: [.vlc]),
                 MediaControlClient.asksBodianWithoutFocus(fallbackTarget: vlcTarget, players: [.auto])],
                [true, true, false, false], "波点 焦点为空: 认它、又没有别家可问时才单问")
    expectEqual([sourceHas(client, "fallback() ?? bodianWithoutFocus(players: players) ?? snapshotWhileChannelBroken(players: players)"),
                 sourceHas(client, "snapshotAfterFocusLost() ?? bodianWithoutFocus(players: [.auto]) ?? snapshotWhileChannelBroken(players: [.auto])"),
                 sourceHas(client, "NowPlayingClientsProbe.snapshotWithAnchor(forBundleID: BodianPlayhead.bundleID)?.snapshot.playing == true"),
                 sourceHas(client, "lastAcceptedDirectQueryTarget = FocusFallbackTarget(bundleID: BodianPlayhead.bundleID, player: .bodian)")],
                [true, true, true, true], "波点 焦点为空: 自动识别和多选都接上,在放才顶上来")
    let watcher = sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift")
    expectEqual([sourceHas(client, "raw.artist = BodianPlayerInfo.cleaned(raw.artist, bundleID: bundleID)"),
                 sourceHas(client, "let bodian = bundleID == BodianPlayhead.bundleID && !isRadio"),
                 sourceHas(client, "vlc?.position, bodian?.position"),
                 sourceHas(client, "|| bodian?.waiting == true"),
                 sourceHas(client, "if bodian?.precise == true { snapshot.positionIsPrecise = true }"),
                 sourceHas(client, "?? bodian?.dueBy"),
                 sourceHas(client, "if vlc != nil || bodian != nil, playing != true { raw.playbackRate = 0 }")],
                Array(repeating: true, count: 7), "波点 接线: 清歌手、位置换成那块表、等出声按没在放、收窄后标准、约补查")
    expectEqual([sourceHas(client, "keyArtist = BodianPlayerInfo.cleaned(keyArtist, bundleID: raw.bundleIdentifier)"),
                 sourceHas(sourceText("LyrimuseCore/Local/NowPlayingClientsProbe.swift"),
                           "artist = BodianPlayerInfo.cleaned(artist, bundleID: foundID)")],
                [true, true], "波点 接线: 封面的曲目标识同样先清歌手")
    expectEqual(["if target.bundleID == BodianPlayhead.bundleID {",
                 "snapshot = bodianProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)"]
                    .map { client.components(separatedBy: $0).count - 1 }, [2, 2],
                "波点 接线: 焦点被占时两处单问都过同一块表")
    expectEqual([sourceHas(watcher, "BodianPlayhead.observe(merged: digest.merged, arrivedAt: arrivedAt, pausedAtArrival: digest.pausedAtArrival)"),
                 sourceHas(watcher, "let identity = BodianPlayerInfo.normalizedFields("),
                 sourceHas(watcher, "let before = BodianPlayerInfo.normalizedFields(")],
                [true, true, true], "波点 接线: 事件流每一份读数都收进表里,换歌按清过的歌手判")
    let menu = sourceText("LyrimuseCore/Local/PlaybackMenuControl.swift")
    let controller = sourceText("LyrimuseCore/Local/MusicPlaybackController.swift")
    expectEqual([sourceHas(menu, "if player == .bodian { return BodianControls.press(command) }"),
                 sourceHas(controller, "case .bodian:\nreturn BodianControls.setMode(mode)"),
                 controller.components(separatedBy: "BodianControls.readMode().map { PlaybackModeState(mode: $0, options: BodianControls.options) }").count - 1 == 2],
                [true, true, true], "波点 接线: 失焦按播放条上的键,模式读偏好、写按模式键")
    // 交回「到没到要的那一档」:要列表、落在列表循环时交 false,上层才会回读成真正的档。
    let controls = sourceText("LyrimuseCore/Local/BodianControls.swift")
    expectEqual([sourceHas(client, "BodianFavorite.notePlaying(snapshot)\nsnapshot = BodianTrackChange.applied(to: snapshot, now: sampledAt)\nreturn (snapshot, bundleID)"),
                 sourceHas(client, "BodianFavorite.notePlaying(snapshot)\nreturn BodianTrackChange.applied(to: snapshot, now: now)")],
                [true, true], "波点 接线: 换歌判定和眼下是哪首,焦点在它身上和被占着两条路都接上")
    expectEqual([sourceHas(controls, "favoriteLock.lock()\ndefer { favoriteLock.unlock() }\n"
                           + "guard BodianFavorite.isStillPlaying(shown), let id = BodianFavorite.currentTrackID() else { return false }"),
                 sourceHas(controls, "press: {\nlock.lock()\ndefer { lock.unlock() }\nreturn withBar { bar in")],
                [true, true], "波点 喜欢: 排到了再核点的是不是在放的这首;等库写好时不占着播放控制那把锁")
    expectEqual(sourceHas(controls, "guard let bar, BodianFavorite.currentTrackID() == id, paints(BodianFavorite.playingTitle, texts: bar.texts) else { return false }"),
                true, "波点 喜欢: 按之前核播放条上写的歌名")
    expectEqual(controls.components(separatedBy: "return target == requested").count - 1, 2, "波点 模式: 写完按要的那一档交回")
    expectEqual([controls.contains("\"AXEnhancedUserInterface\" as CFString, kCFBooleanTrue"), controls.contains("kCFBooleanFalse")],
                [true, false], "波点 界面树: 只开不关,关掉时它可能断言退出")
    expectEqual([MusicPlaybackController.menuTargetMissing(directQueryTarget: .bodian, iinaMusicWindowOpen: nil, bodianWindowOpen: false),
                 MusicPlaybackController.menuTargetMissing(directQueryTarget: .bodian, iinaMusicWindowOpen: nil, bodianWindowOpen: true),
                 MusicPlaybackController.menuTargetMissing(directQueryTarget: .bodian, iinaMusicWindowOpen: false, bodianWindowOpen: nil),
                 MusicPlaybackController.menuTargetMissing(directQueryTarget: .kuwo, iinaMusicWindowOpen: nil, bodianWindowOpen: false)],
                [true, false, false, false], "波点 失焦: 窗口关掉了就画灰,没看过当开着,别家不受影响")
    let looked = Date(timeIntervalSince1970: 1_797_990_000)
    expectEqual([BodianControls.shouldRecheckWindow(lastCheckedAt: nil, now: looked),
                 BodianControls.shouldRecheckWindow(lastCheckedAt: looked, now: looked.addingTimeInterval(0.5)),
                 BodianControls.shouldRecheckWindow(lastCheckedAt: looked, now: looked.addingTimeInterval(1)),
                 BodianControls.shouldRecheckWindow(lastCheckedAt: looked, now: looked.addingTimeInterval(-1))],
                [true, false, true, true], "波点 失焦: 窗口一秒看一次,时钟往回拨了也重看")
    expectEqual([sourceHas(sourceText("LyrimuseCore/Local/MediaControlClient.swift"), "BodianControls.refreshWindow(now: now)\nlet clean = BodianPlayerInfo.cleaned(probed)"),
                 sourceHas(controller, "bodianWindowOpen: BodianControls.windowOpen()")],
                [true, true], "波点 失焦: 单问它那份时看窗口,判通路时读那份记录")
    expectEqual([sourceHas(controller, "case .bodian: return BodianFavorite.readFavorited()"),
                 sourceHas(controller, "case .bodian:\nreturn FavoriteWriteResult(landed: BodianControls.setFavorited(value, shown: shown))"),
                 sourceHas(controller, "ExtendedControlsState(favorited: includeFavorited ? BodianFavorite.readFavorited() : nil,"),
                 sourceHas(sourceText("LyrimuseCore/Local/BodianFavorite.swift"),
                           "guard AccessibilityAccess.allows(bundleID), signedIn(), let id = currentTrackID() else { return nil }")],
                [true, true, true, true], "波点 喜欢 接线: 状态读库(没授权、没登录当读不到),写按播放条上那颗心")
    expectEqual([sourceHas(controls, "guard AXIsProcessTrusted(), BodianFavorite.signedIn() else { return false }"),
                 sourceHas(controls, "guard let bar, BodianFavorite.currentTrackID() == id,"),
                 sourceHas(controls, "bar.keys[Key.like.rawValue], kAXPressAction as CFString) == .success")],
                [true, true, true], "波点 喜欢 接线: 没登录不按,等播放条时换了歌不按")
    expectEqual([controls.components(separatedBy: "openTree(ax)\n").count - 1, controls.components(separatedBy: "kAXSizeAttribute").count - 1], [2, 0],
                "波点 界面树: 读模式时就先打开,按键时再保底;不改窗口大小催它画")
    let idle = sourceText("lyrimuse/UI/IdlePlaybackActions.swift")
    expectEqual([sourceHas(idle, "case .anyListen, .vlc, .bodian: PlayerProcess.pid(bundleID: player.bundleIdentifier) != nil"),
                 sourceHas(idle, "case .bodian:\nok = BodianControls.press(.playPause) == .pressed")],
                [true, true], "波点 继续播放: 开着时按播放条的播放键,没开着只给打开")
    let source = sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift")
    expectEqual(sourceHas(source, "if snapshot.isChangingTrack == true { input.rate = 0 }\nNowPlayingLocalFileModel.shared.update("),
                true, "波点 换歌: 途中写给引擎的速率是 0,收听时长不往前推")
    expectEqual([sourceHas(source, "guard let verdict = EnrichCacheReader.bodianSpokenVerdict(artist: artist, title: title, album: album) else { return }\n"
                                   + "applySpokenAudio(verdict, mid: \"bodian\")\nif verdict { publishPlaybackState() }"),
                 sourceHas(sourceText("LyrimuseCore/Local/EnrichCacheReader.swift"),
                           "playerSongID: entry.playerSongIDs?[PlaybackPlayer.bodian.bundleIdentifier])")],
                [true, true], "波点 有声: 读引擎的 player_spoken 和波点那一项曲目 id,结论写回播放状态")
    let notes = sourceText("lyrimuse/UI/EditorialNotes.swift")
    expectEqual([sourceHas(notes, "let album = LocalPlaybackSource.albumOrListed(\nalbum: track.album,\nyoutubeMusicAlbum: "
                                  + "EnrichCacheReader.youtubeMusicAlbum(artist: track.artist, title: track.title, album: track.album) ?? \"\")"),
                 sourceHas(notes, "kind == .artist || !album.isEmpty else { return then(nil) }"),
                 sourceHas(notes, "EditorialCard(kind: .album, title: album, subtitle: track.artist, facts: [], text: text, source: .kuwo)")],
                [true, true, true], "波点 专辑简介: 播放器没报专辑时用登记的那张")
}

/// 喜欢:当前这首在历史库里认成哪个曲目 id、读哪个账号的「我喜欢」,再拿照真机结构造的库整条读一遍。
@MainActor
private func bodianFavoriteRules() {
    let entry = { (id: Int64, title: String, artist: String, duration: Double?) in
        F.HistoryEntry(id: id, title: title, artist: artist, duration: duration)
    }
    let song = { (title: String, artist: String, duration: Double?) in F.Playing(title: title, artist: artist, duration: duration) }
    let history = [entry(5, "晴天", "周杰伦", 269), entry(4, "Tek It", "Cafuné", nil), entry(3, "晴天", "刘瑞琦", 200), entry(2, "晴天", "周杰伦", 301),
                   entry(1, "", "周杰伦", 100)]
    expectEqual([F.trackID(song("晴天", "周杰伦", nil), history: history), F.trackID(song("晴天", "刘瑞琦", 200), history: history),
                 F.trackID(song("晴天", "别人", 269), history: history), F.trackID(song("", "周杰伦", 100), history: history),
                 F.trackID(song("tek it", "C\u{200B}afuné", 190), history: history)],
                [5, 3, nil, nil, 4], "波点 喜欢 认歌: 歌名歌手都对上、取最近那条;翻唱不混,大小写和零宽空格不影响")
    expectEqual([269.0, 271, 301, 298.9, 285].map { F.trackID(song("晴天", "周杰伦", $0), history: history) }, [5, 5, 2, nil, nil],
                "波点 喜欢 认歌: 同名同歌手的另一个版本按时长分,差 2 秒以上不认")
    let tags = { (title: String, artist: String) in PlaybackStateFile.Tags(title: title, artist: artist, album: "") }
    expectEqual([F.matches(shown: tags("晴天", "周杰伦"), playing: song("晴天", "周杰伦", 269)), F.matches(shown: tags("晴天", "周杰伦"), playing: song("七里香", "周杰伦", 299)),
                 F.matches(shown: tags("晴天", "周杰伦"), playing: song("晴天", "刘瑞琦", 200)), F.matches(shown: tags("晴天", "周杰伦"), playing: nil),
                 F.matches(shown: nil, playing: song("晴天", "周杰伦", 269)), F.matches(shown: tags("Tek It", "Cafuné"), playing: song("tek it", "C\u{200B}afuné", nil))],
                [true, false, false, false, true, true], "波点 喜欢: 点的那首已经换走就作废,没给点的是哪首不核")
    var historyReads = 0
    let current = { (playing: F.Playing?, logged: (id: Int64, title: String)?) in
        F.currentTrackID(playing: playing, logged: logged, history: { historyReads += 1; return history })
    }
    expectEqual([current(song("新歌", "某人", 180), (9, "新歌")), current(song("晴天", "周杰伦", 269), (9, "新歌")),
                 current(song("新歌", "某人", 180), (5, "晴天")), current(nil, (9, "新歌")), current(song("", "", nil), (9, ""))],
                [9, nil, nil, nil, nil], "波点 喜欢 认歌: 历史库还没写进新歌,日志里最后换到的就是它;跟屏上那首对不上当读不到")
    expectEqual(historyReads, 0, "波点 喜欢 认歌: 日志读得到就不查历史库")
    expectEqual([current(song("晴天", "刘瑞琦", 200), nil), current(song("新歌", "某人", 180), nil)], [3, nil],
                "波点 喜欢 认歌: 日志读不到按历史库认,库还没写进这一首时不拿上一首顶")
    let t = Date(timeIntervalSince1970: 1_797_990_000)
    expectEqual([F.currentList([("1_self_collect_songlist.db", t), ("2_self_collect_songlist.db", t.addingTimeInterval(9)),
                                ("songDB.db", t.addingTimeInterval(99))]), F.currentList([("songDB.db", t)])],
                ["2_self_collect_songlist.db", nil], "波点 喜欢 选库: 几个账号取最近改过的,别的库不算")

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bodian-favorite-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    expectEqual([F.history(in: dir).count, F.isFavorited(id: 7, in: dir) == nil ? 1 : 0], [0, 1], "波点 喜欢 读库: 库不在当读不到")
    let columns = "(ord INTEGER PRIMARY KEY AUTOINCREMENT, id INTEGER, path TEXT, json TEXT, time DATETIME)"
    let made = [(F.historyDatabase, "CREATE TABLE hist_song \(columns); INSERT INTO hist_song(id, json) VALUES "
                 + "(6, '{\"name\":\"旧\",\"artist\":\"甲\",\"duration\":180}'), (8, '坏的'), (7, '{\"name\":\"新\",\"artist\":\"甲&乙\"}');"),
                ("9" + F.listSuffix, "CREATE TABLE songs_data \(columns); INSERT INTO songs_data(id) VALUES (7);")]
        .map { ProcessRunner.run("/usr/bin/sqlite3", [dir.appendingPathComponent($0.0).path, $0.1], timeout: 5)?.status }
    expectEqual(made, [0, 0], "波点 喜欢 读库: 造好两份库")
    expectEqual(F.history(in: dir), [entry(7, "新", "甲&乙", nil), entry(6, "旧", "甲", 180)], "波点 喜欢 读库: 历史最近的在前,坏的那条跳过")
    expectEqual([F.isFavorited(id: 7, in: dir), F.isFavorited(id: 6, in: dir)], [true, false], "波点 喜欢 读库: 在「我喜欢」里才算")
}

/// 播放条里的一块:文字、套着别的块的一组、图片键。
private indirect enum BodianBarNode { case text(String), group([BodianBarNode]), image }

/// 播放条上的键怎么认、偏好里的值是哪一档。
private func bodianControlRules() {
    // 播放条那一组真机上的样子:封面、歌名、进度滑块、时间,然后八颗键。
    let roles = ["AXImage", "AXStaticText", "AXSlider", "AXStaticText"] + Array(repeating: "AXImage", count: 8)
    let pressable = [false, false, true, false] + Array(repeating: true, count: 8)
    expectEqual(C.keyIndexes(roles: roles, pressable: pressable), Array(4..<12), "波点 播放条: 滑块旁边能按的八颗图片键,从左到右")
    expectEqual(C.keyIndexes(roles: roles.dropLast(), pressable: pressable.dropLast()), nil, "波点 播放条: 少一颗就不认,不猜哪颗是哪颗")
    expectEqual(C.keyIndexes(roles: roles + ["AXImage"], pressable: pressable + [true]), nil, "波点 播放条: 多一颗也不认")
    expectEqual(C.keyIndexes(roles: roles.map { $0 == "AXSlider" ? "AXGroup" : $0 }, pressable: pressable), nil,
                "波点 播放条: 没有进度滑块的那一组不是(推荐页的卡片)")
    expectEqual(C.keyIndexes(roles: roles, pressable: []), nil, "波点 播放条: 两份对不上长度不认")
    func texts(_ nodes: [BodianBarNode]) -> [String] {
        C.texts(nodes, role: { if case .text = $0 { "AXStaticText" } else if case .group = $0 { "AXGroup" } else { "AXImage" } },
                children: { if case .group(let inner) = $0 { inner } else { [] } }, text: { if case .text(let s) = $0 { s } else { nil } })
    }
    expectEqual([texts([.text("甲"), .image, .group([.text("乙")])]), texts([.group([.group([.group([.text("长名"), .text("长名")])])]), .image]),
                 texts([.group([.group([.group([.group([.group([.text("太深")])])])])])])], [["甲", "乙"], ["长名", "长名"], []],
                "波点 播放条: 滚动显示的长歌名在里层,也认得到")
    // 窗口被整扇盖住时它停画:换到 Say Goodbye 之后播放条还写着 Creepin up on You,按心改的是后者。
    expectEqual([C.paints("Creepin up on You", texts: ["Creepin up on You"]),
                 C.paints("Say Goodbye", texts: ["Creepin up on You"]),
                 C.paints("Say Goodbye", texts: []),
                 C.paints(nil, texts: ["Creepin up on You"]),
                 C.paints("", texts: [""])],
                [true, false, false, false, false], "波点 播放条: 写的是眼下这首才按喜欢")
    expectEqual(C.Key.allCases, [.like, .previous, .playPause, .next, .mode, .volume, .lyrics, .queue], "波点 播放条: 八颗键的顺序")
    expectEqual([PlaybackMenuControl.Command.previousTrack, .playPause, .nextTrack].map(C.key(for:)), [.previous, .playPause, .next],
                "波点 播放条: 三项播放控制各按哪颗")
    expectEqual((-1...3).map(C.mode(raw:)), [nil, .repeatAll, .repeatOne, .shuffle, nil], "波点 模式: 偏好里的值")
    expectEqual(C.Mode.allCases.map(C.reachable), [.repeatAll, .shuffle, .repeatOne, .repeatAll], "波点 模式: 没有顺序播放,要列表时到列表循环")
}

/// 换歌空档:它先报没在放、再换上新歌,日志里换歌和真暂停写的行不一样。
@MainActor
private func bodianTrackChangeRules() {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let base = Date(timeIntervalSince1970: 1_797_990_000)
    let play = { (id: Int, name: String) in "play: name: 推荐, index: 1, total: 18, name: \(name), id: \(id), fsig: abc" }
    let (on, off) = ("mpv playing event=true", "mpv playing event=false")
    let failed = { (id: Int) in "_playSongInPlayer failed return!!! index: 1, id:\(id) name:某歌" }
    func log(_ lines: [(Double, String)]) -> Data {
        Data(lines.map { "\(formatter.string(from: base.addingTimeInterval($0.0))) [I] \($0.1)\n" }.joined().utf8)
    }
    func changing(_ lines: [(Double, String)], at now: Double) -> Bool { BodianTrackChange.isChanging(log: log(lines), now: base.addingTimeInterval(now)) }

    let pressed: [(Double, String)] = [(0, on), (60, play(2, "乙")), (60.001, off)]
    expectEqual([changing(pressed, at: 60.1), changing(pressed, at: 69.9), changing(pressed, at: 70.1), changing(pressed, at: 58)],
                [true, true, false, false], "波点 换歌: 在放时按下一首算在换歌,过了 10 秒不算")
    let ended: [(Double, String)] = [(0, on), (60, off), (60.055, play(2, "乙"))]
    expectEqual([changing(Array(ended.prefix(2)), at: 60.02), changing(ended, at: 60.3)], [false, true], "波点 换歌: 自然放完先停、紧跟着换歌")
    let completed = "mpv completed event=true 【甲】"
    let over: [(Double, String)] = [(0, on), (60, off), (60.001, completed)]
    expectEqual([changing(over, at: 60.03), changing(over, at: 60.45), changing(over, at: 60.6)], [true, true, false],
                "波点 换歌: 自然放完、还没写换歌行也算,半秒内没有下一首就是放完停住")
    expectEqual([changing([(0, play(1, "甲"))] + over, at: 60.6), changing(over + [(60.055, play(2, "乙")), (60.3, failed(2))], at: 60.4),
                 changing(over + [(60.2, on), (60.3, off)], at: 60.4), changing(over + [(60.1, "isPlaying===true=")], at: 60.2),
                 changing(over + [(60.1, "initLogger init finish")], at: 60.2), changing([(60, completed)], at: 60.1)],
                [false, false, false, false, false, false], "波点 换歌: 放完之后又停、放不出来、重新启动、原先没在放都不算")
    expectEqual([changing([(0, play(1, "甲")), (0.2, on), (3, off)] , at: 60), changing([(0, on), (3, "mpv completed event=false 【甲】"), (3.001, off)], at: 3.1)], [false, false],
                "波点 换歌: 没放完的那一行不算")
    expectEqual([changing(over + [(61, "mpv completed event=false 【甲】")], at: 61.2),
                 changing(over + [(60.2, on), (60.21, "mpv completed event=false 【甲】")], at: 60.4), changing([(0, on), (50, play(2, "乙")), (60, completed)], at: 60.2)],
                [false, false, false], "波点 换歌: 早就放完了又写没放完、换过去没出声的旧换歌行,都不算")
    expectEqual([changing([(0, on), (30, off), (60, play(2, "乙"))], at: 60.3), changing([(60, play(2, "乙"))], at: 60.3)], [false, false],
                "波点 换歌: 停着时点别的歌、看不出原先在不在放,都不算")
    expectEqual([changing(pressed + [(60.2, on), (60.21, off), (60.4, on)], at: 60.5), changing(pressed + [(60.2, on), (60.21, off)], at: 60.5)],
                [true, true], "波点 换歌: 出声前放停放地跳一下还在换歌")
    expectEqual(changing(pressed + [(60.5, play(3, "丙")), (61, play(4, "丁"))], at: 62), true, "波点 换歌: 连着按下一首")
    expectEqual(["togglePlay current playing=true", "isPlaying===true="].map { line in changing(pressed + [(60.4, on), (62, line), (62.01, off)], at: 62.2) },
                [false, false], "波点 换歌: 刚换完就按暂停是真暂停")
    expectEqual(changing(pressed + [(60.2, "togglePlay current playing=false")], at: 60.4), true, "波点 换歌: 加载途中按的暂停它不理会")
    expectEqual([changing(pressed + [(60.3, failed(2))], at: 60.5), changing(pressed + [(60.3, failed(1))], at: 60.5)], [false, true],
                "波点 换歌: 这一首放不出来就落回没在放,别的歌放不出来不管")
    expectEqual(changing([(0, on), (60, "initLogger init finish"), (62, play(2, "乙")), (62.001, off)], at: 62.2), false,
                "波点 换歌: 冷启动写的换歌行不出声,不算")
    expectEqual([BodianTrackChange.isChanging(log: Data(), now: base), BodianTrackChange.isChanging(log: Data("乱七八糟\n] play: name: \n".utf8), now: base)], [false, false],
                "波点 换歌: 空的、认不出的日志不算")

    let played = BodianTrackChange.lastPlayed(log: log([(0, play(1, "甲")), (1, play(22, "a, id: 7, name: b")), (2, on)]))
    expectEqual(["\(played?.id ?? 0)", played?.title ?? ""], ["22", "a, id: 7, name: b"], "波点 日志: 最后换到的那首,歌名里带分隔符也认得全")
    expectEqual([BodianTrackChange.lastPlayed(log: log([(0, on)]))?.id, BodianTrackChange.lastPlayed(log: log([(0, "play: name: 推荐, 别的样子")]))?.id], [nil, nil],
                "波点 日志: 没有换歌行、行的样子变了都当读不到")

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bodian-log-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    expectEqual([BodianTrackChange.lastPlayed(directory: dir)?.id, BodianTrackChange.isChanging(now: base, directory: dir) ? 1 : nil], [nil, nil], "波点 日志: 没有日志")
    for (name, id, age) in [("log_1.log", 1, 99.0), ("log_0.log", 2, 1)] {
        let url = dir.appendingPathComponent(name)
        try? log([(0, on), (60, play(id, "歌")), (60.001, off)]).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(61 - age)], ofItemAtPath: url.path)
    }
    expectEqual(BodianTrackChange.lastPlayed(directory: dir)?.id, 2, "波点 日志: 取最近写过的那份")
    expectEqual([BodianTrackChange.isChanging(now: base.addingTimeInterval(60.5), directory: dir), BodianTrackChange.isChanging(now: base.addingTimeInterval(71), directory: dir)],
                [true, false], "波点 日志: 读盘判换歌,过了时限不算")
    let current = dir.appendingPathComponent("log_0.log")
    func touch(_ at: Double) { try? FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(at)], ofItemAtPath: current.path) }
    try? FileManager.default.removeItem(at: dir.appendingPathComponent("log_1.log"))
    touch(50)
    expectEqual(BodianTrackChange.isChanging(now: base.addingTimeInterval(60.5), directory: dir), false, "波点 日志: 几秒没写过就不读")
    touch(60)
    func write(_ name: String, _ data: Data, _ at: Double) {
        let url = dir.appendingPathComponent(name)
        try? data.write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(at)], ofItemAtPath: url.path)
    }
    // 换了一份新日志:开播在上一份里、换歌行在新的这份里。
    let rotated = { BodianTrackChange.isChanging(now: base.addingTimeInterval(60.5), directory: dir) }
    write("log_1.log", log([(60, play(3, "丙")), (60.001, off)]), 60)
    write("log_0.log", log([(0, play(2, "乙")), (1, on)]), 59)
    expectEqual(rotated(), true, "波点 日志: 刚换一份新的,原先在不在放看上一份")
    write("log_0.log", log([(0, play(2, "乙")), (1, on), (2, off)]), 59)
    expectEqual(rotated(), false, "波点 日志: 上一份里停着的不算换歌")
    write("log_1.log", log([(60, "stat")]), 60)
    write("log_2.log", log([(0, play(9, "更早"))]), 30)
    expectEqual(BodianTrackChange.lastPlayed(directory: dir)?.id, 2, "波点 日志: 新的这份还没换过歌就看上一份")
    for name in ["log_1.log", "log_2.log"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
    write("log_0.log", log([(0, on), (60, play(2, "乙")), (60.001, off)]), 60)

    let stopped = MediaControlSnapshot.forReplay(title: "乙", artist: "丙", album: nil, duration: 200, elapsedTime: 0, playing: false, playbackRate: 0,
                                                 bundleIdentifier: BodianPlayhead.bundleID, anchorElapsedTime: nil, capturedAt: base)
    let held = stopped.changingTrack()
    expectEqual([held.playing == true, held.playbackRate == 0, held.isChangingTrack == true, held.isWaitingToPlay == nil, held.elapsedTime == 0],
                Array(repeating: true, count: 5), "波点 换歌: 换成还在放、位置停住的那一份")
    let other = MediaControlSnapshot.forReplay(title: "乙", artist: "丙", album: nil, duration: 200, elapsedTime: 0, playing: false, playbackRate: 0,
                                               bundleIdentifier: PlaybackPlayer.kuwo.bundleIdentifier, anchorElapsedTime: nil, capturedAt: base)
    expectEqual([stopped, other].map { BodianTrackChange.applied(to: $0, now: base.addingTimeInterval(60.5), directory: dir).isChangingTrack }, [true, nil],
                "波点 换歌: 只换波点那一份,别家不看它的日志")

    // 屏上:旧歌走到 60 秒 → 换歌途中停在新歌 0 秒、不往前走 → 出声后从头走。
    let rig = BodianRig()
    let at = { (s: Double) in base.addingTimeInterval(s) }
    func walking(_ title: String, _ position: Double, _ now: Date) -> MediaControlSnapshot {
        var s = MediaControlSnapshot.forReplay(title: title, artist: "丙", album: nil, duration: 200, elapsedTime: position, playing: true,
                                               playbackRate: 1, bundleIdentifier: BodianPlayhead.bundleID, anchorElapsedTime: nil, capturedAt: now)
        s.positionIsPrecise = true
        return s
    }
    for s in stride(from: 58.0, through: 60, by: 1) {
        rig.source.replayPosition(walking("甲", s, at(s)), now: at(s))
    }
    rig.source.replayPosition(held, now: at(60.1))
    let during = [60.1, 60.6, 61.1].map { rig.shown(at: at($0)) }
    rig.source.replayPosition(held, now: at(61.1))
    let still = rig.shown(at: at(61.4))
    rig.source.replayPosition(walking("乙", 0.1, at(61.5)), now: at(61.5))
    expectEqual(during + [still], [0, 0, 0, 0], "波点 换歌 屏上: 换歌途中停在新歌开头")
    expectEqual(rig.shown(at: at(63.5)).map { abs($0 - 2.1) < 0.05 }, true, "波点 换歌 屏上: 出声后从头走")

    /// 换歌途中的一份:这一首停在 `position` 秒。
    func paused(_ title: String, _ position: Double, _ now: Date) -> MediaControlSnapshot {
        MediaControlSnapshot.forReplay(title: title, artist: "丙", album: nil, duration: 200, elapsedTime: position, playing: false, playbackRate: 0,
                                       bundleIdentifier: BodianPlayhead.bundleID, anchorElapsedTime: nil, capturedAt: now).changingTrack()
    }
    // 自然放完那一下:停住的位置跟屏上差零点几秒的不动,差过 1 秒的才换过去。
    func ending(_ position: Double) -> Double? {
        rig.source.replayPosition(walking("丁", 80, at(80)), now: at(80))
        rig.source.replayPosition(walking("丁", 82, at(82)), now: at(82))
        rig.source.replayPosition(paused("丁", position, at(82)), now: at(82))
        return rig.shown(at: at(82.3))
    }
    expectEqual([ending(82.6), ending(81.2), ending(84)].map { $0.map { ($0 * 10).rounded() / 10 } }, [82, 82, 84],
                "波点 换歌 屏上: 停住的位置差零点几秒不抖,差得多才换过去")
    // 加载慢:凭 0 秒读数先走了零点几秒,认出还没出声就回到 0。
    rig.source.replayPosition(walking("戊", 0, at(90)), now: at(90))
    let crept = rig.shown(at: at(90.6))
    rig.source.replayPosition(paused("戊", 0, at(90.6)), now: at(90.6))
    expectEqual([crept.map { $0 > 0.5 }, rig.shown(at: at(91)).map { $0 == 0 }], [true, true], "波点 换歌 屏上: 加载慢的回到 0 秒等着,不停在走过的零点几秒")
}
