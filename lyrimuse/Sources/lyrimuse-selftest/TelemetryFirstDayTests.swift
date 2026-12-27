import Foundation
import LyrimuseCore

private typealias P = TelemetryPerformance
private typealias F = TelemetryFirstDay
private typealias W = TelemetryWindowTime

private final class FirstDayClock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_796_457_600) }

/// 歌词窗口、设置窗口当天可见多久。见 14 章决策 356。
private func windowTimeChecks() {
    print("\n== 遥测:窗口可见时长 ==")
    expectEqual([0, 0.5, 599, 600, 3_599, 3_600, 10_799, 10_800, 21_599, 21_600, 86_400].map(W.bucket(seconds:)),
                ["none", "<10m", "<10m", "10m-1h", "10m-1h", "1-3h", "1-3h", "3-6h", "3-6h", "6h+", "6h+"], "窗口时长分档: 没开过单列一档,上沿归上一档")
    expectEqual(W.edges.count + 2, W.buckets.count, "窗口时长分档: 名单和边界条数对得上")

    let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_796_457_600))
    let base = P.ticks(seconds: 100_000)
    /// 零点之后 `seconds` 秒那一刻(负数是前一天),刻度和日期一起走。
    func at(_ seconds: Double) -> (ticks: UInt64, date: Date) {
        (seconds < 0 ? base - P.ticks(seconds: -seconds) : base + P.ticks(seconds: seconds), midnight.addingTimeInterval(seconds))
    }
    let today = Telemetry.day(midnight), yesterday = Telemetry.day(midnight.addingTimeInterval(-1))
    func rounded(_ drained: [String: [W.Kind: Double]]) -> [String: [String: Int]] {
        drained.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, Int($0.value.rounded())) }) }
    }
    func set(_ clock: inout W.Clock, _ kind: W.Kind, _ visible: Bool, _ seconds: Double) {
        clock.set(kind, visible: visible, ticks: at(seconds).ticks, date: at(seconds).date)
    }
    func drain(_ clock: inout W.Clock, _ seconds: Double) -> [String: [String: Int]] {
        rounded(clock.drain(ticks: at(seconds).ticks, date: at(seconds).date))
    }
    var clock = W.Clock()
    set(&clock, .lyrics, true, 1_000)
    set(&clock, .lyrics, true, 1_100)
    set(&clock, .settings, true, 1_200)
    set(&clock, .lyrics, false, 1_300)
    set(&clock, .lyrics, false, 1_350)
    expectEqual(drain(&clock, 1_400), [today: ["lyrics": 300, "settings": 200]], "计时: 被盖住 / 收起就停,重复报同一状态不重计,还开着的结算到此刻")
    set(&clock, .lyrics, true, 1_500)
    expectEqual(drain(&clock, 1_600), [today: ["lyrics": 100, "settings": 200]], "计时: 交出去的不重算,重新露出来接着计")
    set(&clock, .lyrics, false, 1_600)
    set(&clock, .settings, false, 1_600)
    expectEqual(drain(&clock, 9_000), [:], "计时: 都看不见时不走")
    var night = W.Clock()
    set(&night, .lyrics, true, -300)
    expectEqual(drain(&night, 200), [yesterday: ["lyrics": 300], today: ["lyrics": 200]], "计时: 跨过零点按零点切开")
    night.restart(ticks: at(500).ticks)
    expectEqual(drain(&night, 560), [today: ["lyrics": 60]], "计时: 重新计时丢掉之前没交出去的")

    // 记账:折进当天性能累计,跨天、重启、旧版留下的累计、遥测关着。
    let key = "selftest.telemetryWindowTime.\(getpid())"
    defer { for k in [key, key + ".performance"] { UserDefaults.standard.removeObject(forKey: k) } }
    let now = FirstDayClock()
    func open(_ seconds: Double) -> TelemetryActivity {
        now.now = at(seconds).date
        return TelemetryActivity(defaults: .standard, key: key, recording: .on, clock: { now.now })
    }
    func sample(_ activity: TelemetryActivity, _ seconds: Double) {
        now.now = at(seconds).date
        activity.notePerformance(app: P.Reading(pid: 10, startTicks: base - P.ticks(seconds: 50_000), nowTicks: at(seconds).ticks, cpuTicks: 0,
                                                footprint: 1, lifetimeMaxFootprint: 1), engine: nil, now: now.now)
    }
    func show(_ activity: TelemetryActivity, _ kind: W.Kind, _ visible: Bool, _ seconds: Double) {
        activity.noteWindow(kind, visible: visible, ticks: at(seconds).ticks, now: at(seconds).date)
    }
    func buckets(_ activity: TelemetryActivity) -> [String] {
        activity.completedDays(before: "9999-12-31").map { "\($0.day) \($0.performance?.lyricsWindowTime ?? "-") \($0.performance?.settingsWindowTime ?? "-")" }
    }
    let first = open(-7_200)
    sample(first, -7_200)
    expectEqual(buckets(first), ["\(yesterday) none none"], "窗口记账: 没开过也报,是 none")
    show(first, .lyrics, true, -3_700)
    sample(first, -100)
    expectEqual(buckets(first), ["\(yesterday) 1-3h none"], "窗口记账: 还开着的窗口,读数时结算到此刻")
    sample(first, 500)
    expectEqual(first.performanceTallies.map { ($0.windowSeconds?["lyrics"] ?? -1).rounded() }, [3_700, 500], "窗口记账: 跨零点那段前一天、当天各算各的")
    show(first, .lyrics, false, 700)
    show(first, .settings, true, 700)
    sample(first, 1_000)
    first.waitForPendingWrites()
    let second = open(5_000)
    sample(second, 5_000)
    show(second, .settings, true, 5_100)
    sample(second, 5_500)
    expectEqual(second.performanceTallies.last?.windowSeconds?.mapValues { $0.rounded() }, ["lyrics": 700, "settings": 700],
                "窗口记账: App 重启后接着当天的加,重启之间不算开着")
    expectEqual(buckets(second), ["\(yesterday) 1-3h none", "\(today) 10m-1h 10m-1h"], "窗口记账: 活动里是两天各自的分档")
    second.isRecording = false
    second.clear()
    show(second, .lyrics, true, 6_000)
    sample(second, 7_000)
    expectEqual([buckets(second).count, second.performanceTallies.count], [0, 0], "窗口记账: 遥测关着不记")
    second.waitForPendingWrites()
    let oldTally = #"[{"day":"\#(today)","app":{"peak":1,"cpu":2,"run":3},"engine":{"peak":0,"cpu":0,"run":0}}]"#
    UserDefaults.standard.set(Data(oldTally.utf8), forKey: key + ".performance")
    let upgraded = open(8_000)
    show(upgraded, .lyrics, true, 8_000)
    sample(upgraded, 9_000)
    expectEqual(buckets(upgraded), ["\(today) - -"], "窗口记账: 当天早些时候是不记这一项的旧版,这一天不报,不冒充没开过")
    let json = (try? JSONEncoder().encode(TelemetryPerformanceDay(appCPU: "<30", lyricsWindowTime: "none", settingsWindowTime: "1-3h")))
        .map { String(decoding: $0, as: UTF8.self) } ?? ""
    expectEqual([json.contains(#""lyrics_window_time":"none""#), json.contains(#""settings_window_time":"1-3h""#)], [true, true], "负载: 窗口时长的键名")
}

/// 首日小结的首数:跟当天活动 `lyrics` 的计数同一口径,存在首日记账里,第二天活动随心跳删掉之后才冻结也照样有。
private func songCountChecks(key: String) {
    let clock = FirstDayClock()
    let day = Telemetry.day(clock.now)
    let activityKey = key + ".songs.activity", stateKey = key + ".songs"
    let activity = TelemetryActivity(defaults: .standard, key: activityKey, recording: .on, clock: { clock.now })
    let tracker = F(defaults: .standard, key: stateKey, clock: { clock.now })
    defer {
        activity.waitForPendingWrites()
        tracker.waitForPendingWrites()
        for k in [activityKey, stateKey, stateKey + ".quit"] { UserDefaults.standard.removeObject(forKey: k) }
    }
    func note(_ track: String, _ result: TelemetryLyricsResult, _ into: F) {
        guard let counts = activity.noteLyricsResult(track: track, result: result, source: "qq", miss: .notFound, language: nil, now: clock.now) else { return }
        into.noteSongs(day: Telemetry.day(clock.now), lyrics: counts)
    }
    func songs(_ t: F) -> [String?] {
        let s = t.state.map { F.summary(of: $0, installID: "i", appVersion: "1", trigger: F.later) }
        return [s?.songsPlayed, s?.songsNotFound]
    }
    tracker.begin(day: day)
    note("a", .word, tracker)
    note("b", .none, tracker)
    note("c", .none, tracker)
    note("b", .none, tracker)
    note("d", .instrumental, tracker)
    note("e", .plain, tracker)
    expectEqual([tracker.state?.songsPlayed, tracker.state?.songsNotFound], [5, 2], "首数: 同一首只算一次,纯音乐算放过、不算没找到")
    expectEqual(songs(tracker), ["5-9", "2-4"], "首数: 小结里只有分档")
    note("b", .line, tracker)
    expectEqual([tracker.state?.songsPlayed, tracker.state?.songsNotFound], [5, 1], "首数: 后来补到歌词的从没找到里挪出去,总数不变")
    let today = activity.completedDays(before: "9999-12-31").first { $0.day == day }?.lyrics ?? [:]
    expectEqual([TelemetryLyricsResult.songCount(today), today["none"] ?? 0], [tracker.state?.songsPlayed ?? -1, tracker.state?.songsNotFound ?? -1],
                "首数: 跟当天活动 lyrics 各档之和、none 那一档相等")

    // 没满就退出:按退出那一刻冻结,没发出去的第二天发的还是那份。
    let quit = F(defaults: .standard, key: stateKey + ".quit", clock: { clock.now })
    quit.begin(day: day)
    note("f", .none, quit)
    _ = quit.freeze(installID: "i", appVersion: "1", trigger: F.atQuit)
    note("g", .none, quit)
    quit.waitForPendingWrites()
    tracker.waitForPendingWrites()

    // 第二天:活动先随心跳发出、删掉,小结后冻结;第二天放的歌不算进去。
    clock.now = clock.now.addingTimeInterval(86_400)
    activity.remove(days: [day])
    note("h", .none, tracker)
    let reopened = F(defaults: .standard, key: stateKey, clock: { clock.now })
    let late = reopened.freeze(installID: "i", appVersion: "1", trigger: reopened.dueTrigger(now: clock.now) ?? "?")
    expectEqual([late?.trigger, late?.songsPlayed, late?.songsNotFound], ["later", "5-9", "1"],
                "首数: 第二天才冻结的,活动删掉、重启之后照样是装机那天的数")
    let resent = F(defaults: .standard, key: stateKey + ".quit", clock: { clock.now }).sendable(today: Telemetry.day(clock.now))
    expectEqual([resent?.trigger, resent?.songsPlayed, resent?.songsNotFound], ["quit", "5-9", "2-4"], "首数: 退出时冻结、第二天补发的是退出那一刻的数")

    // 旧版存下的记账没有首数:读得出,不冒充 0;同一天升级上来后记到的是活动里那一整天的数。
    var old = F.State(day: day)
    old.songsPlayed = nil
    old.songsNotFound = nil
    let data = (try? JSONEncoder().encode(old)) ?? Data()
    let decoded = try? JSONDecoder().decode(F.State.self, from: data)
    let oldSummary = decoded.map { F.summary(of: $0, installID: "i", appVersion: "1", trigger: F.later) }
    let oldJSON = oldSummary.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "songs"
    expectEqual([String(decoding: data, as: UTF8.self).contains("songs"), decoded == old, oldJSON.contains("songs")], [false, true, false],
                "兼容: 没有首数的旧记账读得出,小结不带这两个键")
}

/// 性能分档(内存峰值、每小时 CPU 秒数)与装机当天小结,由 `runTelemetryTests` 末尾接着跑。见 14 章决策 310。
func telemetryFirstDayChecks() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func sourceText(_ path: String) -> String {
        (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    }
    do {
        print("\n== 遥测:性能分档 ==")
        let mb: UInt64 = 1_048_576
        expectEqual([P.memoryBucket(bytes: 0), P.memoryBucket(bytes: 100 * mb - 1), P.memoryBucket(bytes: 100 * mb),
                     P.memoryBucket(bytes: 200 * mb - 1), P.memoryBucket(bytes: 200 * mb), P.memoryBucket(bytes: 400 * mb),
                     P.memoryBucket(bytes: 799 * mb), P.memoryBucket(bytes: 800 * mb), P.memoryBucket(bytes: 64_000 * mb)],
                    ["<100", "<100", "100-200", "100-200", "200-400", "400-800", "400-800", "800+", "800+"],
                    "内存分档: 上沿归上一档(100 MB 整是 100-200),MB 按 1 048 576 字节")
        let hour = 3600.0
        expectEqual([P.cpuBucket(cpuSeconds: 0, runSeconds: hour), P.cpuBucket(cpuSeconds: 29.9, runSeconds: hour),
                     P.cpuBucket(cpuSeconds: 30, runSeconds: hour), P.cpuBucket(cpuSeconds: 120, runSeconds: 2 * hour),
                     P.cpuBucket(cpuSeconds: 119.9, runSeconds: hour), P.cpuBucket(cpuSeconds: 300, runSeconds: hour),
                     P.cpuBucket(cpuSeconds: 959, runSeconds: hour), P.cpuBucket(cpuSeconds: 960, runSeconds: hour),
                     P.cpuBucket(cpuSeconds: 7200, runSeconds: hour)],
                    ["<30", "<30", "30-60", "60-120", "60-120", "240-480", "480-960", "960+", "960+"],
                    "CPU 分档: 按每醒着一小时的秒数,上沿归上一档")
        expectEqual([P.cpuBucket(cpuSeconds: 10, runSeconds: P.minimumRunSeconds - 1), P.cpuBucket(cpuSeconds: 10, runSeconds: P.minimumRunSeconds)],
                    [nil, "60-120"], "CPU 分档: 当天醒着不到 10 分钟不报")
        expectEqual([P.memoryBuckets.count, P.cpuBuckets.count, P.memoryEdgesMB.count + 1, P.cpuEdges.count + 1], [5, 7, 5, 7],
                    "分档: 名单和边界条数对得上")
        let tick = P.ticks(seconds: 1)
        expectEqual(abs(P.seconds(ticks: P.ticks(seconds: 3600)) - 3600) < 0.01, true, "时钟: mach 刻度和秒互换不丢")

        // 读数折成当天累计:App 第一次读到从启动算起;同一进程之后按两次读数的差;峰值出在两次之间(启动以来的峰值涨了)才取它。
        func reading(pid: Int32 = 10, start: UInt64 = 1_000 * tick, now: UInt64, cpu: UInt64, foot: UInt64, max lifetime: UInt64)
            -> P.Reading {
            P.Reading(pid: pid, startTicks: start, nowTicks: now, cpuTicks: cpu, footprint: foot, lifetimeMaxFootprint: lifetime)
        }
        var sampler = TelemetryPerformanceSampler()
        var tally = TelemetryPerformanceTally(day: "2026-12-05")
        sampler.fold(app: reading(now: 1_600 * tick, cpu: 30 * tick, foot: 150 * mb, max: 300 * mb), engine: nil, into: &tally)
        expectEqual([Int(tally.app.runSeconds.rounded()), Int(tally.app.cpuSeconds.rounded()), Int(tally.app.peakBytes / mb)], [600, 30, 300],
                    "折算: App 第一次读到,时长、CPU 从它启动算,峰值取启动以来的")
        sampler.fold(app: reading(now: 2_200 * tick, cpu: 36 * tick, foot: 120 * mb, max: 300 * mb), engine: nil, into: &tally)
        expectEqual([Int(tally.app.runSeconds.rounded()), Int(tally.app.cpuSeconds.rounded()), Int(tally.app.peakBytes / mb)], [1200, 36, 300],
                    "折算: 同一进程按两次读数的差加")
        var nextDay = TelemetryPerformanceTally(day: "2026-12-06")
        sampler.fold(app: reading(now: 2_800 * tick, cpu: 40 * tick, foot: 110 * mb, max: 300 * mb), engine: nil, into: &nextDay)
        expectEqual([Int(nextDay.app.runSeconds.rounded()), Int(nextDay.app.cpuSeconds.rounded()), Int(nextDay.app.peakBytes / mb)],
                    [600, 4, 110], "折算: 跨天后启动以来的峰值没涨,不把前一天的峰值算进今天")
        sampler.fold(app: reading(now: 3_400 * tick, cpu: 41 * tick, foot: 110 * mb, max: 500 * mb), engine: nil, into: &nextDay)
        expectEqual(nextDay.app.peakBytes / mb, 500, "折算: 两次读数之间启动以来的峰值涨了,峰值出在这段里,取它")
        sampler.fold(app: reading(pid: 11, start: 3_500 * tick, now: 3_600 * tick, cpu: 2 * tick, foot: 90 * mb, max: 95 * mb), engine: nil,
                     into: &nextDay)
        expectEqual([Int(nextDay.app.runSeconds.rounded()), Int(nextDay.app.cpuSeconds.rounded())], [1300, 7],
                    "折算: pid 换了算新进程,从它启动算起")
        // 引擎:比 App 早起很久的只从第一次读数算 CPU 和时长,内存只记那一刻的;开机时一起起的(差几分钟内)从它启动算。
        var engineSampler = TelemetryPerformanceSampler()
        var engineTally = TelemetryPerformanceTally(day: "2026-12-05")
        let app = reading(start: 10_000 * tick, now: 10_600 * tick, cpu: 5 * tick, foot: 100 * mb, max: 100 * mb)
        engineSampler.fold(app: app, engine: reading(pid: 20, start: 100 * tick, now: 10_600 * tick, cpu: 900 * tick, foot: 40 * mb,
                                                     max: 700 * mb), into: &engineTally)
        expectEqual([Int(engineTally.engine.runSeconds), Int(engineTally.engine.cpuSeconds), Int(engineTally.engine.peakBytes / mb)], [0, 0, 40],
                    "折算: 引擎比 App 早起很久,第一次只记此刻的内存")
        engineSampler.fold(app: nil, engine: reading(pid: 20, start: 100 * tick, now: 11_200 * tick, cpu: 912 * tick, foot: 45 * mb,
                                                     max: 700 * mb), into: &engineTally)
        expectEqual([Int(engineTally.engine.runSeconds.rounded()), Int(engineTally.engine.cpuSeconds.rounded()), Int(engineTally.engine.peakBytes / mb)],
                    [600, 12, 45], "折算: 引擎之后按差加")
        var bootSampler = TelemetryPerformanceSampler()
        var bootTally = TelemetryPerformanceTally(day: "2026-12-05")
        bootSampler.fold(app: app, engine: reading(pid: 21, start: 9_800 * tick, now: 10_600 * tick, cpu: 8 * tick, foot: 40 * mb, max: 60 * mb),
                         into: &bootTally)
        expectEqual([Int(bootTally.engine.runSeconds.rounded()), Int(bootTally.engine.cpuSeconds.rounded()), Int(bootTally.engine.peakBytes / mb)],
                    [800, 8, 60], "折算: 引擎跟 App 前后脚起(差 \(Int(P.engineLaunchGrace)) 秒以内)从它启动算")
        expectEqual(tally.report, TelemetryPerformanceDay(appMemory: "200-400", appCPU: "60-120"), "分档: 引擎没读到时只报 App 的")
        expectEqual(TelemetryPerformanceTally(day: "x").report, nil, "分档: 一次都没读到不带 performance")

        // 平时常驻:定时读数那一刻占用的中位数,进程起来 2 分钟内的(启动尖峰)不算,不到 3 次不报。
        expectEqual([P.residentBucket(samplesMB: []), P.residentBucket(samplesMB: [250, 250]), P.residentBucket(samplesMB: [90, 250, 700]),
                     P.residentBucket(samplesMB: [700, 90, 250, 260]), P.residentBucket(samplesMB: [150, 150, 250, 250]),
                     P.residentBucket(samplesMB: [199, 199, 201, 201])],
                    [nil, nil, "200-400", "200-400", "200-400", "200-400"],
                    "常驻分档: 取中位数(偶数次取中间两次的平均),不到 3 次不报")
        var residentSampler = TelemetryPerformanceSampler()
        var residentTally = TelemetryPerformanceTally(day: "2026-12-05")
        let launch: UInt64 = 5_000 * tick
        for (at, foot) in [(30, 310), (P.residentWarmup - 1, 300), (P.residentWarmup, 230), (630, 220), (1_230, 480), (1_830, 225)] {
            residentSampler.fold(app: reading(start: launch, now: launch + P.ticks(seconds: Double(at)), cpu: tick, foot: UInt64(foot) * mb,
                                              max: 312 * mb), engine: nil, into: &residentTally)
        }
        expectEqual(residentTally.app.residentMB, [230, 220, 480, 225], "常驻: 进程起来不到 \(Int(P.residentWarmup)) 秒的读数不记")
        expectEqual([residentTally.report?.appMemory, residentTally.report?.appMemoryMedian], ["400-800", "200-400"],
                    "常驻: 峰值报当天最高那一档,常驻报中位数那一档(偶尔冲高一次不带偏)")
        var capped = TelemetryProcessTally(residentMB: Array(repeating: 100, count: P.maximumResidentSamples))
        var capSampler = TelemetryPerformanceSampler()
        var capDay = TelemetryPerformanceTally(day: "2026-12-05", app: capped)
        capSampler.fold(app: reading(start: launch, now: launch + P.ticks(seconds: 600), cpu: tick, foot: 300 * mb, max: 300 * mb),
                        engine: nil, into: &capDay)
        capped = capDay.app
        expectEqual(capped.residentMB.count, P.maximumResidentSamples, "常驻: 一天最多留 \(P.maximumResidentSamples) 次")
        let oldTally = #"[{"day":"2026-12-05","app":{"peak":1,"cpu":2,"run":3},"engine":{"peak":0,"cpu":0,"run":0}}]"#
        expectEqual((try? JSONDecoder().decode([TelemetryPerformanceTally].self, from: Data(oldTally.utf8)))?.first?.app,
                    TelemetryProcessTally(peakBytes: 1, cpuSeconds: 2, runSeconds: 3),
                    "兼容: 旧版本存下的累计没有常驻读数照样读得出")
        let medianJSON = (try? JSONEncoder().encode(TelemetryPerformanceDay(appMemory: "200-400", appMemoryMedian: "100-200",
                                                                             engineMemoryMedian: "<100")))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual([medianJSON.contains(#""app_memory_median":"100-200""#), medianJSON.contains(#""engine_memory_median":"<100""#)],
                    [true, true], "负载: 常驻分档的键名")

        windowTimeChecks()

        // 记账:原始读数只存在另一个键,活动(随心跳发出)里只有分档;关着不记;清空连累计一起清。
        let key = "selftest.telemetryPerformance.\(getpid())"
        let clock = FirstDayClock()
        let activity = TelemetryActivity(defaults: .standard, key: key, recording: .off, clock: { clock.now })
        activity.notePerformance(app: reading(now: 1_600 * tick, cpu: 30 * tick, foot: 150 * mb, max: 300 * mb), engine: nil, now: clock.now)
        expectEqual([activity.performanceTallies.count, activity.completedDays(before: "9999-12-31").count], [0, 0], "记账: 遥测关着不记")
        activity.isRecording = true
        activity.notePerformance(app: reading(now: 1_600 * tick, cpu: 30 * tick, foot: 150 * mb, max: 300 * mb),
                                 engine: reading(pid: 30, start: 1_000 * tick, now: 1_600 * tick, cpu: 3 * tick, foot: 40 * mb, max: 50 * mb),
                                 now: clock.now)
        activity.waitForPendingWrites()
        let stored = TelemetryActivity(defaults: .standard, key: key).completedDays(before: "9999-12-31")
        expectEqual(stored.first?.performance,
                    TelemetryPerformanceDay(appMemory: "200-400", appCPU: "120-240", engineMemory: "<100", engineCPU: "<30",
                                            lyricsWindowTime: "none", settingsWindowTime: "none"),
                    "记账: 当天活动带各项分档,写盘后新实例读得回")
        let sentJSON = (try? JSONEncoder().encode(stored)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual([sentJSON.contains(#""performance":{"#), sentJSON.contains(#""app_memory":"200-400""#), sentJSON.contains("peak"),
                     sentJSON.contains("\"cpu\""), sentJSON.contains("\"run\"")], [true, true, false, false, false],
                    "隐私: 随心跳发出的活动只有分档,没有原始的字节数、CPU 秒数、时长")
        expectEqual(UserDefaults.standard.data(forKey: key + ".performance") != nil, true, "记账: 原始累计存在单独的键里(只在本机)")
        expectEqual((activity.performanceTallies.first?.app.peakBytes).map { $0 / mb }, 300, "记账: 累计里是原始读数")
        activity.clear()
        activity.waitForPendingWrites()
        expectEqual([activity.performanceTallies.count, UserDefaults.standard.data(forKey: key + ".performance") == nil ? 0 : 1], [0, 0],
                    "记账: 关遥测清空时原始累计一起删")
        let oldDay = #"[{"day":"2026-12-01","hangs":1}]"#
        expectEqual((try? JSONDecoder().decode([TelemetryActivityDay].self, from: Data(oldDay.utf8)))?.first?.performance, nil,
                    "兼容: 旧版本存下的活动没有 performance 照样读得出")
        let noPerf = (try? JSONEncoder().encode(TelemetryActivityDay(day: "2026-12-01"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(noPerf.contains("performance"), false, "负载: 没读到时不带 performance 键")
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: key + ".performance")
        let hang = TelemetryHang(sinceLaunch: "<1m", sinceWake: nil, windows: [], thermal: "nominal", appMemory: "400-800")
        let hangJSON = (try? JSONEncoder().encode(hang)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(hangJSON.contains(#""app_memory":"400-800""#), true, "卡顿概况: 带报卡顿那一刻 App 的内存分档")
        expectEqual(P.currentFootprint().map { $0 > 0 }, true, "读数: 读得到本进程的内存占用")
        expectEqual(P.read(pid: getpid()).map { $0.nowTicks >= $0.startTicks && $0.lifetimeMaxFootprint >= $0.footprint }, true,
                    "读数: 本进程的启动时刻、峰值读得出、讲得通")
    }

    do {
        print("\n== 遥测:装机当天小结 ==")
        let key = "selftest.telemetryFirstDay.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let clock = FirstDayClock()
        let day = Telemetry.day(clock.now)
        let tracker = F(defaults: .standard, key: key, clock: { clock.now })
        tracker.notePlayed()
        expectEqual(tracker.state, nil, "首日: 没开始记(不是新装的机器)什么都不记")
        tracker.begin(day: day)
        tracker.noteStep(.playerChoice)
        tracker.noteStep(.background)
        tracker.noteStep(.welcome)
        tracker.notePlayerDetected()
        tracker.notePlayed()
        tracker.notePermissionAsked(.automation)
        tracker.notePermissionAsked(.fullDisk)
        tracker.notePermissions([.automation: .missing, .fullDisk: .granted, .accessibility: .missing])
        tracker.begin(day: "2099-01-01")
        expectEqual(tracker.state?.day, day, "首日: 只开一次,已有的不被盖掉")
        let summary = tracker.state.map { F.summary(of: $0, installID: "i", appVersion: "1.16.0", trigger: F.atQuit) }
        expectEqual(summary, TelemetryFirstDaySummary(installID: "i", day: day, appVersion: "1.16.0", trigger: "quit",
                                                      onboardingStep: "background", onboardingCompleted: false, playerDetected: true,
                                                      played: true, lyricsShown: false, lyricsWindow: false,
                                                      permissions: ["automation": "asked", "full-disk": "granted", "accessibility": "skipped"],
                                                      songsPlayed: "0", songsNotFound: "0"),
                    "首日: 走到最远的一步(退回去不算);去开过没结论记问过,给了记给了,没去开记跳过;一首没放记 0")
        expectEqual(F.summary(of: { var s = F.State(day: day); s.permissionsSeen = ["automation": .denied]; return s }(),
                              installID: "i", appVersion: "1", trigger: F.later).permissions,
                    ["automation": "denied"], "首日: 系统框点了不允许(没在引导里点)也记拒了")
        expectEqual(F.summary(of: {
            var s = F.State(day: day)
            s.permissionsAsked = ["automation", "full-disk", "accessibility"]
            s.permissionsSeen = ["automation": .denied, "accessibility": .missing]
            return s
        }(), installID: "i", appVersion: "1", trigger: F.later).permissions,
                    ["automation": "denied", "full-disk": "asked", "accessibility": "asked"],
                    "首日: 问过之后明确拒绝的才记拒了,还没结论、没再看到结果的记问过")
        expectEqual([0, 1, 2, 4, 5, 9, 10, 29, 30, 500].map(F.songBucket), ["0", "1", "2-4", "2-4", "5-9", "5-9", "10-29", "10-29", "30+", "30+"],
                    "首日: 首数分档的边界")
        songCountChecks(key: key)
        let json = summary.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(["\"install_id\"", "\"onboarding_step\"", "\"player_detected\"", "\"lyrics_shown\"", "\"lyrics_window\"",
                     "\"onboarding_completed\"", "\"permissions\"", "\"songs_played\"", "\"songs_not_found\""].filter { !json.contains($0) }, [], "负载: 键名跟 Worker 一致")

        expectEqual(tracker.dueTrigger(now: clock.now), nil, "时机: 引导还没结束、还在装机那天不发")
        tracker.noteOnboardingEnded(completed: true)
        tracker.noteOnboardingEnded(completed: false)
        expectEqual([tracker.state?.onboardingCompleted, tracker.scheduledAt == clock.now.addingTimeInterval(F.delayAfterOnboarding)],
                    [true, true], "时机: 引导走完记下完成,30 分钟从第一次结束算(关窗那次不改)")
        expectEqual(tracker.dueTrigger(now: clock.now.addingTimeInterval(F.delayAfterOnboarding - 1)), nil, "时机: 不到 30 分钟不发")
        expectEqual(tracker.dueTrigger(now: clock.now.addingTimeInterval(F.delayAfterOnboarding)), F.afterOnboarding, "时机: 满 30 分钟发")

        let frozen = tracker.freeze(installID: "i", appVersion: "1.16.0", trigger: F.atQuit)
        tracker.noteLyricsWindow()
        expectEqual([frozen?.trigger, tracker.freeze(installID: "j", appVersion: "9", trigger: F.later)?.trigger], ["quit", "quit"],
                    "冻结: 先到的为准,之后再冻结拿回同一份")
        expectEqual([tracker.state?.lyricsWindow, tracker.dueTrigger(now: clock.now.addingTimeInterval(86_400 * 2)) == nil], [false, true],
                    "冻结: 冻结后的事不改小结,也不再到点")
        expectEqual(tracker.sendable(today: day)?.installID, "i", "发送: 冻结的那份可以发")
        tracker.record(F.outcome(status: 503))
        expectEqual(tracker.sendable(today: day) != nil, true, "发送: 5xx / 连不上留着下次再发")
        tracker.record(F.outcome(status: 200))
        expectEqual([tracker.sendable(today: day) == nil, tracker.state?.done == true,
                     tracker.freeze(installID: "i", appVersion: "1", trigger: F.later) == nil], [true, true, true],
                    "只发一次: 收下之后不再冻结、不再发")
        tracker.begin(day: day)
        expectEqual(tracker.state?.done, true, "只发一次: 发过之后再开始记也不重来")
        expectEqual([F.outcome(status: 200), F.outcome(status: 204), F.outcome(status: 400), F.outcome(status: 413),
                     F.outcome(status: 429), F.outcome(status: 500), F.outcome(status: nil)],
                    [.finished, .finished, .finished, .finished, .retry, .retry, .retry], "发送: 只有 429、5xx、连不上重发")

        // 关遥测:不记、不冻结,作废后重新打开也不补发。
        UserDefaults.standard.removeObject(forKey: key)
        let off = F(defaults: .standard, key: key + ".off", clock: { clock.now })
        defer { UserDefaults.standard.removeObject(forKey: key + ".off") }
        off.begin(day: day)
        off.enabled = false
        off.notePlayed()
        expectEqual([off.state?.played, off.freeze(installID: "i", appVersion: "1", trigger: F.atQuit) == nil], [false, true],
                    "关遥测: 关着不记、不冻结")
        off.discard()
        off.enabled = true
        expectEqual([off.state?.done == true, off.freeze(installID: "i", appVersion: "1", trigger: F.atQuit) == nil, off.sendable(today: day) == nil],
                    [true, true, true], "关遥测: 作废后重新打开也不发")

        // 只记装机那一天;装机那天过完了下一次检查按 later 发。
        let late = F(defaults: .standard, key: key + ".late", clock: { clock.now })
        defer { UserDefaults.standard.removeObject(forKey: key + ".late") }
        late.begin(day: day)
        clock.now = clock.now.addingTimeInterval(86_400)
        late.notePlayed()
        expectEqual([late.state?.played == true, late.dueTrigger(now: clock.now) == F.later], [false, true],
                    "时机: 第二天的事不记,第一次检查按 later 发")
        _ = late.freeze(installID: "i", appVersion: "1", trigger: F.later)
        expectEqual(late.sendable(today: Telemetry.day(clock.now.addingTimeInterval(86_400 * Double(F.pendingMaxDays)))) == nil, true,
                    "发送: 发不出去超过 \(F.pendingMaxDays) 天的作废")

        // 演练份(调试深链):照样记、照样冻结,从不交给发送;真的那份在时不开演练份。
        let rehearsal = F(defaults: .standard, key: key + ".rehearsal", clock: { clock.now })
        defer { UserDefaults.standard.removeObject(forKey: key + ".rehearsal") }
        rehearsal.begin(day: Telemetry.day(clock.now), rehearsal: true)
        rehearsal.noteLyricsShown()
        expectEqual([rehearsal.freeze(installID: "i", appVersion: "1", trigger: F.atQuit)?.lyricsShown == true,
                     rehearsal.sendable(today: Telemetry.day(clock.now)) == nil], [true, true], "演练: 照样记和冻结,但不交给发送")
        rehearsal.removeRehearsal()
        expectEqual(rehearsal.state == nil, true, "演练: off 去掉演练份")
        rehearsal.begin(day: Telemetry.day(clock.now))
        rehearsal.begin(day: Telemetry.day(clock.now), rehearsal: true)
        rehearsal.removeRehearsal()
        expectEqual(rehearsal.state?.rehearsal, false, "演练: 真的那份在时不开演练份、off 也不动它")
        rehearsal.waitForPendingWrites()
        expectEqual(F(defaults: .standard, key: key + ".rehearsal").state?.rehearsal, false, "记账: 写盘后新实例读得回")
        // 清除所有设置:偏好键删掉之后,内存里那份不再写回去。
        UserDefaults.standard.removeObject(forKey: key + ".rehearsal")
        rehearsal.forget()
        rehearsal.noteLyricsShown()
        rehearsal.discard()
        rehearsal.waitForPendingWrites()
        expectEqual([rehearsal.state == nil, UserDefaults.standard.data(forKey: key + ".rehearsal") == nil], [true, true],
                    "清除所有设置: forget 之后不记、不写回删掉的键")
        for t in [tracker, off, late, rehearsal] { t.waitForPendingWrites() }

        // 名单跟 Worker 逐字一致;接线。
        let worker = sourceText("../../telemetry-worker/src/index.js")
        func jsList(_ name: String, _ values: [String]) -> String {
            "const \(name) = [" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "];"
        }
        expectEqual([jsList("PERF_MEMORY", P.memoryBuckets), jsList("PERF_CPU", P.cpuBuckets), jsList("PERF_WINDOW", TelemetryWindowTime.buckets),
                     jsList("FIRST_DAY_STEPS", F.stepNames.map(\.name)), jsList("FIRST_DAY_TRIGGERS", F.triggers),
                     jsList("FIRST_DAY_PERMISSION_STATES", F.permissionStates), jsList("FIRST_DAY_SONGS", F.songBuckets),
                     jsList("FIRST_DAY_PERMISSIONS", TelemetryPermissionKind.allCases.map(\.rawValue))].filter { !worker.contains($0) }, [],
                    "Worker: 性能分档、首日小结的名单跟 Core 逐字一致(含顺序)")
        expectEqual(F.stepNames.map(\.name), F.stepNames.map { s in LyrimuseDeepLink.onboardingStepNames.first { $0.value == s.step }?.key ?? "?" },
                    "首日: 步骤名跟 debug/onboarding-step 同一套")
        let service = sourceText("lyrimuse/Settings/TelemetryService.swift")
        let delegate = sourceText("lyrimuse/AppDelegate.swift")
        let portability = sourceText("lyrimuse/Settings/ConfigPortability.swift")
        let clearAll = sourceBody("static func clearAllConfig() async -> Bool", in: portability)
        let stopAt = clearAll.range(of: "TelemetryFirstDay.shared.enabled = false")?.lowerBound
        let loopAt = clearAll.range(of: "for key in UserDefaults.standard.dictionaryRepresentation().keys {")?.lowerBound
        let forgetAt = clearAll.range(of: "TelemetryFirstDay.shared.forget()")?.lowerBound
        expectEqual(sourceHas(portability, "TelemetryActivity.performanceKey, TelemetryFirstDay.storageKey,")
                        && stopAt != nil && loopAt != nil && forgetAt != nil && stopAt! < loopAt! && loopAt! < forgetAt!, true,
                    "接线: 性能累计和首日记账是机器专属的、不随配置搬家;清除所有设置先停记、删完键再丢内存那份")
        let performanceKeys = ((try? JSONEncoder().encode(TelemetryPerformanceDay(
            appMemory: "", appCPU: "", engineMemory: "", engineCPU: "", appMemoryMedian: "", engineMemoryMedian: "",
            lyricsWindowTime: "", settingsWindowTime: ""))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]).keys.sorted()
        let workerFields = worker.range(of: "const PERF_FIELDS = {").map { String(worker[$0.upperBound...].prefix { $0 != "}" }) } ?? ""
        expectEqual([performanceKeys.count, performanceKeys.filter { workerFields.contains("\($0): PERF_") }.count], [8, 8],
                    "Worker: 性能分档的每个键都在 PERF_FIELDS 里收")
        let observer = sourceText("lyrimuse/Settings/WindowTimeObserver.swift")
        let lyricsWindow = sourceText("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual([sourceHas(sourceBody("private func refreshSurfaceVisible()", in: lyricsWindow),
                               "WindowTimeObserver.report(.lyrics, visible: visible, window: window, from: self)"),
                     sourceHas(lyricsWindow, "WindowTimeObserver.report(.lyrics, visible: false, window: nil, from: self)"),
                     sourceHas(sourceText("lyrimuse/UI/PreviewHostVisibility.swift"),
                               "if let timeKind { WindowTimeObserver.report(timeKind, visible: visible, window: window, from: self) }"),
                     sourceHas(sourceText("lyrimuse/SettingsView.swift"), "SettingsWindowSurface(timeKind: .settings)"),
                     sourceHas(observer, "guard let window = entry.window, window.isVisible else { return false }\nreturn countsHidden || !WindowActivation.isHidden(window)"),
                     sourceHas(observer, "static var countsHidden = false"), !observer.contains("Timer")],
                    Array(repeating: true, count: 7),
                    "接线: 两扇窗用自己停不停画的那个可见性报时长,没上屏的、隐身开的验证窗口不算,不另起定时器")
        expectEqual([sourceBody("private func startPerformanceSampling()", in: service), sourceBody("func samplePerformanceAtQuit()", in: service)].map {
                        sourceHas($0, "WindowTimeObserver.reconcile()") }, [true, true], "接线: 每次性能读数前重核一遍窗口还看不看得见")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                              "if let counts { TelemetryFirstDay.shared.noteSongs(day: Telemetry.day(now), lyrics: counts) }"),
                    true, "接线: 歌词落定记完活动,把当天各档首数交给首日小结")
        let onboarding = sourceText("lyrimuse/OnboardingView.swift")
        expectEqual(sourceHas(sourceBody("func start()", in: service),
                              "if decideInstallOrigin() == .new { TelemetryFirstDay.shared.begin(day: Telemetry.day(Date())) }")
                        && sourceHas(sourceBody("private func apply(enabled: Bool)", in: service), "TelemetryFirstDay.shared.discard()")
                        && sourceHas(sourceBody("private func apply(enabled: Bool)", in: service), "TelemetryFirstDay.shared.enabled = enabled"),
                    true, "接线: 只给这次刚判成新装的机器开;关遥测当场作废")
        expectEqual(sourceHas(sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: delegate),
                              "let sendingFirstDay = TelemetryService.shared.sendFirstDayAtQuit { firstDay.finish() }")
                        && sourceHas(sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: delegate),
                                     "if sendingFirstDay { await firstDay.wait() }")
                        && sourceHas(sourceBody("private func sendFirstDayIfDue() async", in: service), "guard started, AppSettings.shared.telemetryEnabled")
                        && sourceHas(sourceBody("func checkNow() async", in: service), "await sendFirstDayIfDue()"),
                    true, "接线: 退出时发一次并等它;每次检查补发到点的和没发出去的;关着遥测不发")
        expectEqual(sourceHas(sourceBody("private func finish()", in: onboarding), "TelemetryService.shared.onboardingEnded(completed: OnboardingFlow.marksCompleted(engineRunning: engineRunning))")
                        && sourceHas(onboarding, "TelemetryFirstDay.shared.noteStep(new)")
                        && sourceHas(onboarding, "TelemetryFirstDay.shared.notePermissionAsked(.automation)")
                        && sourceHas(onboarding, "TelemetryFirstDay.shared.notePermissionAsked(.fullDisk)")
                        && sourceHas(onboarding, "TelemetryFirstDay.shared.notePermissionAsked(.accessibility)"),
                    true, "接线: 引导记步骤、去开过的权限、走完的时刻")
        expectEqual(sourceHas(sourceBody("private static func samplePerformanceNow()", in: service),
                              "let engine = EngineDaemonProbe.daemonPID().flatMap(TelemetryPerformance.read(pid:))")
                        && sourceHas(sourceBody("private func startPerformanceSampling()", in: service), "Self.samplePerformanceNow()")
                        && sourceHas(sourceText("LyrimuseCore/Diagnostics/MainThreadWatchdog.swift"),
                                     "appMemory: TelemetryPerformance.currentFootprint().map(TelemetryPerformance.memoryBucket(bytes:)),"),
                    true, "接线: 定时读 App 和引擎;卡顿概况带那一刻的内存分档")
        expectEqual(sourceHas(sourceBody("func samplePerformanceAtQuit()", in: service), "Self.samplePerformanceNow()")
                        && sourceHas(sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: delegate),
                                     "TelemetryService.shared.samplePerformanceAtQuit()"),
                    true, "接线: 退出时补一次性能读数(在判断有没有没落盘的记账之前,写盘由退出流程等)")
        let quitBody = sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: delegate)
        expectEqual((quitBody.range(of: "samplePerformanceAtQuit()")?.lowerBound ?? quitBody.endIndex)
                        < (quitBody.range(of: "hasPendingWrites")?.lowerBound ?? quitBody.startIndex),
                    true, "接线: 退出时的性能读数排在 hasPendingWrites 判断之前")
    }
}
