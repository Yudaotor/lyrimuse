import Foundation
import LyrimuseCore

private typealias P = TelemetryPerformance
private typealias F = TelemetryFirstDay

private final class FirstDayClock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_796_457_600) }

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
                    TelemetryPerformanceDay(appMemory: "200-400", appCPU: "120-240", engineMemory: "<100", engineCPU: "<30"),
                    "记账: 当天活动带四项分档,写盘后新实例读得回")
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
                                                      permissions: ["automation": "denied", "full-disk": "granted", "accessibility": "skipped"]),
                    "首日: 走到最远的一步(退回去不算);去开过没给记拒了,给了记给了,没去开记跳过")
        expectEqual(F.summary(of: { var s = F.State(day: day); s.permissionsSeen = ["automation": .denied]; return s }(),
                              installID: "i", appVersion: "1", trigger: F.later).permissions,
                    ["automation": "denied"], "首日: 系统框点了不允许(没在引导里点)也记拒了")
        let json = summary.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(["\"install_id\"", "\"onboarding_step\"", "\"player_detected\"", "\"lyrics_shown\"", "\"lyrics_window\"",
                     "\"onboarding_completed\"", "\"permissions\""].filter { !json.contains($0) }, [], "负载: 键名跟 Worker 一致")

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
        expectEqual([jsList("PERF_MEMORY", P.memoryBuckets), jsList("PERF_CPU", P.cpuBuckets),
                     jsList("FIRST_DAY_STEPS", F.stepNames.map(\.name)), jsList("FIRST_DAY_TRIGGERS", F.triggers),
                     jsList("FIRST_DAY_PERMISSION_STATES", F.permissionStates),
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
