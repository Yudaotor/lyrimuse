import Foundation
@testable import LyrimuseCore

// 听声音对齐歌词:一轮的记账(SongAlignRound),以及它跟播放侧(LocalPlaybackSource)接起来放一遍——歌词、位置走线上那条 apply,
// 用户归零、点歌词、按句跳走线上那几个入口,只有「这一窗听出差几秒」由场景给。
// 播放侧要读歌词缓存、写偏移和钉住名单,所以每个场景各起一个子进程,数据目录指到临时目录。

let songAlignScenarioKey = "LYRIMUSE_SELFTEST_SONG_ALIGN"

private typealias Round = SongAlignRound

private func vote(_ diff: Double) -> SongSpeechMatch.Vote {
    .init(heard: 20, hits: 15, runnerUp: 2, offset: diff, lineOffset: diff, lines: 3)
}

// MARK: - 一轮的记账

func checkSongAlignRound() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func began(_ button: Bool) -> Round {
        var r = Round()
        if button { r.request(at: now) }
        r.begin(wordTimed: true, introSecs: 0, declines: 3)
        return r
    }
    // 按钮给了结果就不再算「在等结果」,之后读不到声音、听不出来都不说;复核照做。
    var pressed = began(true)
    let steps = [pressed.note(vote(5), from: 40, span: 12, shown: 0), pressed.note(vote(5), from: 50, span: 12, shown: 0)]
    expectEqual([steps[0].firstConclusion, steps[1].firstConclusion, steps[1].step == .move(diff: 5, from: 0)], [false, true, true], "一轮: 头一个结论管整首")
    expectEqual([pressed.requestedAt != nil, pressed.followsRequest], [true, true], "一轮: 结果还没说之前算在等")
    pressed.endRequest()
    expectEqual([pressed.requestedAt == nil, pressed.followsRequest, pressed.session?.isListening == false], [true, true, true], "一轮: 说完结果不算在等,复核还是替按钮做的")
    pressed.resume(at: 85)
    let later = [pressed.note(vote(9), from: 85, span: 12, shown: 5), pressed.note(vote(9), from: 95, span: 12, shown: 5)]
    expectEqual([later[1].step == .move(diff: 9, from: 85), later[1].firstConclusion], [true, false], "一轮: 后来的结论只管从那里起的一段")
    var cancelled = began(true)
    cancelled.endRequest()
    expectEqual(cancelled.followsRequest, false, "一轮: 还没结论就不等了,不再听")
    // 用户归零、接着调:两种触发都停,之后再按照听。
    for button in [true, false] {
        var r = began(button)
        _ = r.note(vote(5), from: 40, span: 12, shown: 0)
        _ = r.note(vote(5), from: 50, span: 12, shown: 0)
        expectEqual([r.stopIfDeclined(3), r.stopIfDeclined(4), r.stopIfDeclined(4)], [false, true, false], "一轮(\(button ? "按钮" : "自动")): 用户调掉就停,只说一次")
        expectEqual([r.requestedAt == nil, r.followsRequest, r.session?.phase == .done], [true, false, true], "一轮(\(button ? "按钮" : "自动")): 停了以后不再听")
    }
    // 识别连着失败三次收手,中间成功一次重新数。
    var broken = began(false)
    let first = [broken.recognitionFailed(), broken.recognitionFailed()]
    _ = broken.note(nil, from: 60, span: 12, shown: 0)
    expectEqual(first + [broken.recognitionFailed(), broken.recognitionFailed(), broken.recognitionFailed()], [false, false, false, false, true], "一轮: 识别连着失败三次才收手")
    expectEqual(broken.session?.phase, .done, "一轮: 收手之后这首不再听")
    var stuck = began(true)
    var gaveUp: [Bool] = []
    for i in 0..<3 {
        gaveUp.append(stuck.recognitionFailed())
        _ = stuck.note(nil, from: Double(i) * 10, span: 12, shown: 0, recognized: false)
    }
    expectEqual(gaveUp, [false, false, true], "一轮: 按钮那条识别失败也算一窗,不把失败次数清掉")
}

// MARK: - 接起播放侧

func runSongAlignScenarios() {
    for scenario in ["segments", "seek", "declined", "jitter", "rebuild"] {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-song-align-\(getpid())-\(UUID().uuidString)")
        let data = StorageLayout.roots(home: home).data
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        if scenario == "rebuild" { writeBorrowedOffsetCache(to: data) }
        var env = ProcessInfo.processInfo.environment
        env["CFFIXED_USER_HOME"] = home.path
        env[songAlignScenarioKey] = scenario
        let result = ProcessRunner.run(Bundle.main.executablePath ?? CommandLine.arguments[0], [childFlag, "song-align"],
                                       timeout: 60, environment: env, captureStderr: true)
        let output = result.map { String(decoding: $0.stdout, as: UTF8.self) } ?? ""
        let failed = output.split(separator: "\n", omittingEmptySubsequences: false).drop { !$0.hasPrefix("FAIL") }
        expectEqual([result?.succeeded == true, output.contains("场景 \(scenario) 跑完")], [true, true],
                    "接起播放侧: 场景 \(scenario)\(failed.isEmpty ? "" : "\n" + failed.joined(separator: "\n"))")
    }
}

/// 六十句,第一句在第 10 秒,每 4 秒一句。
private let sungText = (0..<60).map { line in
    let at = 10 + line * 4
    return String(format: "[%02d:%02d.00]", at / 60, at % 60) + (0..<6).map { "w\(line * 6 + $0)" }.joined(separator: " ")
}.joined(separator: "\n")

/// 一首正在放的歌和对着它听的那一轮。`truth` 是声音在各处比歌词晚几秒。
@MainActor
private final class Rig {
    let source: LocalPlaybackSource
    var round = SongAlignRound()
    var truth: (Double) -> Double
    let title: String

    init(_ title: String, duration: Double = 260, lyrics: String? = sungText, truth: @escaping (Double) -> Double) {
        self.title = title
        self.truth = truth
        let defaults = InMemoryUserDefaults.make()!
        source = .makeForPositionReplay(environment: PlaybackPositionEnvironment(
            defaults: defaults, readPositionBias: { nil }, writePositionBias: { _ in }, outputRoute: { nil },
            browserProbeTrackChanged: { _, _ in }, browserProbeKick: { _, _, _ in }, browserProbeConsume: { _, _, _ in nil },
            browserProbeReopenAfterResume: { _ in }, spotifyProbeTrackChanged: { _, _ in }, spotifyProbeConsume: { _, _, _ in nil },
            spotifyProbeRequestConfirmation: { _ in }, latestAnchorPublishedWhilePaused: { false }))
        play(duration: duration, at: 0, lyrics: lyrics)
    }

    func play(duration: Double, at position: Double, lyrics: String? = sungText) {
        PlaybackSimulation.begin(.init(title: title, artist: "Lyrimuse测试", album: "对齐", duration: duration, position: position, playing: true,
                                       artwork: Data([0]), lyrics: lyrics))
        tick()
    }

    /// 播放器又报了一拍。
    func tick() {
        if let snapshot = PlaybackSimulation.current?.snapshot(at: Date()) { source.replayApply(snapshot) }
        source.catchUpLines()
    }

    /// 拖到这里(秒)。
    func drag(to position: Double) {
        PlaybackSimulation.seek(toSeconds: position)
        tick()
        round.jumped()
    }

    func begin(button: Bool) {
        round.reset()
        if button { round.request(at: Date()) }
        round.begin(wordTimed: false, introSecs: 0, declines: source.heardAlignmentDeclines)
    }

    /// 放到 `position`:到了该听的时候就听完一窗。做法跟 `SongLyricsAligner.note` 一样。返回听没听。
    @discardableResult
    func hear(at position: Double) -> Bool {
        PlaybackSimulation.seek(toSeconds: position)
        tick()
        _ = round.stopIfDeclined(source.heardAlignmentDeclines)
        round.resume(at: position)
        guard round.session?.isListening == true, let key = source.alignableSong?.key else { return false }
        let shown = source.shownLyricsDelaySecs(atRawMs: Int(position * 1000))
        let (step, first) = round.note(vote(truth(position)), from: position, span: 12, shown: shown)
        switch step {
        case .move(let diff, let from): source.adoptHeardAlignment(forKey: key, diff: diff, fromSecs: from, atSecs: position, isFirst: first)
        case .fine: source.noteHeardAlignmentFine(forKey: key, atSecs: position)
        default: break
        }
        if step != .more { round.endRequest() }
        return true
    }

    /// 一路放过去,每 10 秒看一眼。
    func playThrough(_ range: ClosedRange<Double>) { for at in stride(from: range.lowerBound, through: range.upperBound, by: 10) { hear(at: at) } }

    /// 各处屏上按差多少秒显示。
    func shown(_ positions: [Double]) -> [Double] { positions.map { source.shownLyricsDelaySecs(atRawMs: Int($0 * 1000)) } }

    /// 引擎此刻真正在用的偏移(毫秒)。
    func engineOffset(at position: Double) -> Int {
        PlaybackSimulation.seek(toSeconds: position)
        tick()
        return source.currentLyricsOffsetMs
    }

    var layer: LyricsAutoAlignment? { source.alignableSong.flatMap { LyricsAutoAlignStore.shared.alignment(forKey: $0.key) } }
}

@MainActor
func runSongAlignScenario(_ scenario: String) {
    guard LyrimusePaths.home.path.contains("lyrimuse-song-align-") else {
        expectEqual(LyrimusePaths.home.path, "临时目录", "数据目录没指到临时目录,不碰真实数据")
        return
    }
    // 标准域不跟数据目录走,换到内存里。
    let defaults = InMemoryUserDefaults.make()!
    LyricsOffsetStore.redirectForTesting(to: defaults)
    LyricsAutoAlignStore.redirectForTesting(to: defaults)
    switch scenario {
    case "segments": segmentsScenario()
    case "seek": seekScenario()
    case "declined": declinedScenario()
    case "jitter": jitterScenario()
    case "rebuild": rebuildScenario()
    default: break
    }
    print("场景 \(scenario) 跑完")
}

/// 前后段差得不一样,从中间听起再拖回去:证实过的段留着。
@MainActor
private func segmentsScenario() {
    let twoParts: (Double) -> Double = { $0 < 90 ? 5 : 9 }
    do {
        let rig = Rig("拖回去", truth: twoParts)
        rig.begin(button: true)
        rig.playThrough(100...110)
        expectEqual(rig.shown([5, 50, 120]), [9, 9, 9], "分段: 头一个结论管整首")
        rig.drag(to: 20)
        rig.playThrough(20...30)
        expectEqual(rig.shown([5, 50, 109, 110, 200]), [5, 5, 5, 9, 9], "分段: 拖回前面听出来的只改到证实过的那段之前,歌头归最早那段")
        expectEqual([rig.engineOffset(at: 60), rig.engineOffset(at: 150)], [-5000, -9000], "分段: 引擎按放到哪用哪一段")
        rig.playThrough(40...250)
        expectEqual(rig.shown([5, 50, 109, 110, 240]), [5, 5, 5, 9, 9], "分段: 接着放到底,两段都不再动")
    }
    do {
        let rig = Rig("一路放", truth: twoParts)
        rig.begin(button: false)
        rig.playThrough(20...250)
        expectEqual(rig.shown([5, 80, 120, 240]), [5, 5, 9, 9], "分段: 从头放到底,后半段变了跟着换")
    }
    do {
        let rig = Rig("后面本来就对", truth: { $0 < 90 ? 6 : 0 })
        rig.begin(button: true)
        rig.playThrough(100...110)
        expectEqual([rig.layer?.state == .fine, rig.shown([50, 150]) == [0, 0]], [true, true], "分段: 听的那一处本来就对得上")
        rig.drag(to: 20)
        rig.playThrough(20...30)
        expectEqual(rig.shown([5, 50, 150]), [6, 6, 0], "分段: 拖回前面听出差 6 秒,听过对得上的那一段照旧不动")
        rig.source.undoHeardAlignment()
        expectEqual([rig.shown([5, 150]) == [0, 0], rig.layer?.state == .declined], [true, true], "分段: 撤回以后都回到原样")
    }
    // 三段:中间那段从两头都证实过的段里插进去。
    let around = LyricsAutoAlignment.inserting(.init(fromMs: 60000, atMs: 70000, neededMs: -7000), into: [
        .init(fromMs: 0, atMs: 20000, neededMs: -5000), .init(fromMs: 95000, atMs: 105000, neededMs: -9000)])
    expectEqual(around.map { [$0.fromMs, $0.neededMs] }, [[0, -5000], [60000, -7000], [95000, -9000]], "分段: 夹在中间的一段,前后都不动")
    let again = LyricsAutoAlignment.inserting(.init(fromMs: 0, atMs: 30000, neededMs: -4000), into: [.init(fromMs: 0, atMs: 20000, neededMs: -5000)])
    expectEqual(again.map { [$0.fromMs, $0.atMs, $0.neededMs] }, [[0, 30000, -4000]], "分段: 同一处换了数就是换掉")
}

/// 分了段之后点歌词、按句跳:按目标那一段换算。
@MainActor
private func seekScenario() {
    func rig(_ title: String) -> Rig {
        let rig = Rig(title, truth: { $0 < 90 ? 5 : 9 })
        rig.begin(button: true)
        rig.playThrough(100...110)
        rig.drag(to: 20)
        rig.playThrough(20...30)
        return rig
    }
    /// 放到 `now` 时点歌词第 `line` 秒那一句,播放器被带到哪(秒)。
    func tap(_ line: Double, now: Double, total: Int? = nil) -> Double {
        let r = rig("点歌词 \(line) \(now)")
        _ = r.engineOffset(at: now)
        r.source.seek(toLyricsMs: Int(line * 1000), totalOffsetMs: total)
        return ((PlaybackSimulation.current?.position ?? -1) * 10).rounded() / 10
    }
    expectEqual([tap(30, now: 150), tap(150, now: 20), tap(150, now: 150), tap(30, now: 20)], [35, 159, 159, 35], "跳转: 点另一段的歌词按那一段换算")
    expectEqual([tap(102, now: 20), tap(102, now: 150)], [107, 111], "跳转: 换段处两段都有的那句,取此刻所在的那一段")
    expectEqual(tap(150, now: 20, total: 0), 150, "跳转: 搜索候选的歌词不带这一层")
    func step(_ command: LyricLineSeek.Command, now: Double) -> Double {
        let r = rig("按句 \(command) \(now)")
        _ = r.engineOffset(at: now)
        _ = r.source.seekLyricLine(command, surface: nil, revealsNextEarly: false)
        return ((PlaybackSimulation.current?.position ?? -1) * 10).rounded() / 10
    }
    // 第 110 秒换段:111 秒唱的是第 102 秒那句,上一句第 98 秒在前一段,从第 103 秒放起。
    expectEqual([step(.previous, now: 111.5), step(.replay, now: 111.5)], [103, 111], "跳转: 上一句落在前一段就按前一段换算")
    // 第 108.5 秒唱的是第 102 秒那句,下一句第 106 秒在后一段,从第 115 秒放起。
    expectEqual([step(.next, now: 108.5), step(.next, now: 96)], [115, 99], "跳转: 下一句落在后一段就按后一段换算")
}

/// 听到一半用户归零、接着调:以用户的为准;之后再按按钮照听。
@MainActor
private func declinedScenario() {
    for button in [true, false] {
        let name = button ? "按钮" : "自动"
        let rig = Rig("归零 \(name)", truth: { $0 < 90 ? 5 : 9 })
        rig.begin(button: button)
        rig.playThrough(20...30)
        expectEqual(rig.shown([25]), [5], "归零(\(name)): 先挪好")
        rig.source.resetLyricsOffset()
        rig.playThrough(40...250)
        expectEqual([rig.shown([25, 240]) == [0, 0], rig.layer?.state == .declined, rig.round.session?.phase == .done], [true, true, true],
                    "归零(\(name)): 后面差得不一样也不再挪(屏上 \(rig.shown([25, 240])))")
        rig.drag(to: 100)
        rig.begin(button: true)
        rig.playThrough(100...110)
        expectEqual([rig.layer?.state == .aligned, rig.shown([105]) == [9]], [true, true], "归零(\(name)): 之后再按一次照听")

        let nudged = Rig("接着调 \(name)", truth: { $0 < 90 ? 5 : 9 })
        nudged.begin(button: button)
        nudged.playThrough(20...30)
        nudged.source.nudgeLyricsOffset(by: 500)
        nudged.playThrough(40...250)
        expectEqual(nudged.shown([25, 240]), [4.5, 4.5], "接着调(\(name)): 停在用户调好的地方")
    }
    // 结论晚到一步(识别的那会儿用户刚归零):播放侧自己也挡住。
    let late = Rig("晚到", truth: { _ in 5 })
    late.begin(button: true)
    late.playThrough(20...30)
    late.source.resetLyricsOffset()
    late.source.adoptHeardAlignment(forKey: late.source.alignableSong?.key ?? "", diff: 9, fromSecs: 60, atSecs: 70, isFirst: false)
    expectEqual([late.shown([80]) == [0], late.layer?.state == .declined], [true, true], "归零: 晚到的后一段不盖用户的")
    // 撤回过的歌再按按钮,前半首对得上、后半首变了:还跟得上。
    let again = Rig("撤回过", truth: { $0 < 90 ? 5 : 11 })
    again.begin(button: true)
    again.playThrough(20...30)
    again.source.undoHeardAlignment()
    expectEqual(again.layer?.state, .declined, "撤回: 记着别再自动听")
    again.truth = { $0 < 90 ? 0 : 6 }
    again.drag(to: 40)
    again.begin(button: true)
    again.playThrough(40...250)
    expectEqual(again.shown([45, 120, 240]), [0, 6, 6], "撤回过再按: 前半首本来就对,后半首照样换")
}

/// 播放器报的时长在半秒附近抖:还是同一首,听到一半的接着听。
@MainActor
private func jitterScenario() {
    let rig = Rig("抖动", duration: 215.49, truth: { _ in 5 })
    guard let before = rig.source.alignableSong else { return expectEqual(true, false, "抖动: 认得出在放的歌") }
    rig.play(duration: 215.51, at: 20)
    guard let after = rig.source.alignableSong else { return expectEqual(true, false, "抖动: 认得出在放的歌") }
    expectEqual([before.key == after.key, after.continues(before), before.continues(after)], [false, true, true], "抖动: 键按整秒取会变,仍算同一首")
    rig.begin(button: true)
    rig.playThrough(20...30)
    rig.play(duration: 215.49, at: 40)
    rig.source.adoptHeardAlignment(forKey: after.key, diff: 6, fromSecs: 0, atSecs: 40, isFirst: true)
    expectEqual(rig.shown([50]), [6], "抖动: 拿抖动前的键交结论照样收")
    rig.play(duration: 215.49, at: 45)
    rig.source.undoHeardAlignment()
    expectEqual(rig.shown([50]), [5], "抖动: 撤回也认得出听之前的那份")
    LyricsAutoAlignStore.shared.removeAll()
    LyricsAutoAlignStore.shared.noteMiss(forKey: before.key)
    LyricsAutoAlignStore.shared.noteMiss(forKey: after.key)
    expectEqual([before.key, after.key].map(LyricsAutoAlignStore.shared.isSettled(forKey:)), [true, true], "抖动: 没听出来的次数合着算")
    rig.play(duration: 218.6, at: 45)
    let other = rig.source.alignableSong
    let rewritten = Rig("抖动", duration: 215.49, lyrics: sungText + "\n[04:20.00]extra", truth: { _ in 5 })
    expectEqual([other?.continues(before), rewritten.source.alignableSong?.continues(before)], [false, false], "抖动: 差出两秒、换了歌词就不是同一份")
}

private let borrowKeys = (own: EnrichCacheKeys.normalizedKey(artist: "Lyrimuse测试", title: "借来的", album: "对齐"),
                                other: EnrichCacheKeys.normalizedKey(artist: "Lyrimuse测试", title: "Jie Lai De", album: "对齐"))

/// 同一首歌的两种写法,歌词一样;正在放的这一条另有单条快照(引擎刚写的)。
private func writeBorrowedOffsetCache(to data: URL) {
    let entry: [String: Any] = ["lyrics": sungText, "song": "e1", "ts": 1]
    var all: [String: Any] = [borrowKeys.own: entry, borrowKeys.other: entry]
    for i in 0..<50 { all["歌手\(i)|第\(i)首|专辑"] = ["lyrics": "[00:01.00]\(i)"] }
    let playing: [String: Any] = ["key": borrowKeys.own, "entry": entry]
    try? JSONSerialization.data(withJSONObject: all).write(to: data.appendingPathComponent("lyrimuse-enrich-cache.json"))
    try? JSONSerialization.data(withJSONObject: playing).write(to: data.appendingPathComponent("lyrimuse-playing-entry.json"))
}

/// 单曲校正值是从同曲别的写法借来的,歌词缓存还没解完时借不到:听出来的那一层只是先不用,解完照旧。
@MainActor
private func rebuildScenario() {
    func offsetKey(_ writing: String) -> String {
        let parts = writing.split(separator: "|").map(String.init)
        return LyricsOffsetStore.trackKey(artist: parts[0], title: parts[1], lyrics: sungText, lyricsYRC: "")
    }
    let own = offsetKey(borrowKeys.own), other = offsetKey(borrowKeys.other)
    expectEqual(own == other, false, "缓存重建: 两种写法各有各的键")
    LyricsOffsetStore.shared.setOffset(700, forKey: other, pinKey: "", siblings: .none)
    let layerKey = LyricsAutoAlignStore.key(trackKey: own, stationHash: nil, durationSecs: 260)
    LyricsAutoAlignStore.shared.set(LyricsAutoAlignment(state: .aligned, segments: [.init(fromMs: 0, atMs: 50000, neededMs: -2000)], manualMs: 700), forKey: layerKey)
    var adopted = 0
    EnrichCacheReader.onContentAdopted = { adopted += 1 }
    EnrichCacheReader.reloadSoon()
    let rig = Rig("借来的", lyrics: nil, truth: { _ in 2 })
    expectEqual([rig.source.alignableSong?.key == layerKey, rig.source.alignableSong?.handTuned, adopted == 0], [true, false, true],
                "缓存重建: 歌词先到、借来的校正值还读不到")
    expectEqual([LyricsAutoAlignStore.shared.alignment(forKey: layerKey)?.state == .aligned, rig.shown([50]) == [0]], [true, true],
                "缓存重建: 听出来的那一层不作废,先不叠(\(rig.shown([50])))")
    let deadline = Date().addingTimeInterval(20)
    while adopted == 0, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
    rig.tick()
    expectEqual([rig.source.alignableSong?.handTuned, rig.shown([50]) == [2]], [true, true], "缓存重建: 解完以后借得到,两份加起来正好是听出来的数(\(rig.shown([50])))")
    // 用户真的在歌词管理里另敲了一个值:照旧作废。
    LyricsOffsetStore.shared.setOffset(300, forKey: own, pinKey: "", siblings: .none)
    rig.source.refreshOffsetFromStore()
    expectEqual([LyricsAutoAlignStore.shared.alignment(forKey: layerKey)?.state == .declined, rig.source.heardAlignmentDeclines == 1], [true, true], "缓存重建: 用户另敲的值照旧作废那一层")
}
