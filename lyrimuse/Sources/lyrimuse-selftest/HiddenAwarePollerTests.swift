import Combine
import Foundation
import LyrimuseCore

@MainActor
private final class FakeScreen {
    var hidden = false
    let changes = PassthroughSubject<Void, Never>()

    func set(_ value: Bool) {
        hidden = value
        changes.send()
    }

    func poller(_ name: String, whileHidden: HiddenAwarePoller.WhileHidden, catchUpDelay: TimeInterval, interval: TimeInterval = 5,
                action: @escaping @MainActor () -> Void = {}) -> HiddenAwarePoller {
        HiddenAwarePoller(name: name, interval: interval, tolerance: 0, whileHidden: whileHidden, catchUpDelay: catchUpDelay,
                          isHidden: { self.hidden }, changes: changes.eraseToAnyPublisher(), action: action)
    }
}

/// 常驻轮询跟着屏幕停表 / 放慢(`HiddenAwarePoller`),以及 App 里各处的接线。
func runHiddenAwarePollerTests() {
    MainActor.assumeIsolated {
        runPollerBehaviour()
        runIdlePollerBehaviour()
        runPollerWiring()
        runSurfaceWiring()
    }
}

/// 仓库里 `lyrimuse/Sources/` 下的源码(相对那一层的路径);读不到为空串,断言随之失败。
private func sourceText(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
}

@MainActor
private func spin(until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(2)
    while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
}

@MainActor
private func runPollerBehaviour() {
    let screen = FakeScreen()
    let paused = screen.poller("selftest-paused", whileHidden: .paused, catchUpDelay: 0)
    let slow = screen.poller("selftest-slow", whileHidden: .every(60), catchUpDelay: 30)
    expectEqual([paused.currentInterval, slow.currentInterval], [nil, nil], "看不见时停表: 没 start 不走")
    paused.start()
    slow.start()
    paused.start()
    expectEqual([paused.currentInterval, slow.currentInterval], [5, 5], "看不见时停表: 看得见时按原间隔走")
    screen.set(true)
    expectEqual([paused.currentInterval, slow.currentInterval], [nil, 60], "看不见时停表: 只给界面看的停掉,会弹通知的放慢")
    expectEqual([paused.isBehind, slow.isBehind], [true, false], "看不见时停表: 停着的那份算落后")
    screen.set(false)
    expectEqual([paused.currentInterval, slow.currentInterval, TimeInterval(paused.fired)], [5, 5, 0],
                "看不见时停表: 重新看得见当场恢复原间隔,补的那一拍不在通知回调里做")
    expectEqual(paused.isBehind, true, "看不见时停表: 补那一拍之前还算落后")
    spin { paused.fired == 1 }
    expectEqual([paused.fired, paused.caughtUp, slow.fired], [1, 1, 0], "看不见时停表: 按各自的错开时间补一拍")
    expectEqual(paused.isBehind, false, "看不见时停表: 补完不算落后")
    screen.changes.send()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    expectEqual(paused.fired, 1, "看不见时停表: 状态没变的通知不补")

    let flicker = screen.poller("selftest-flicker", whileHidden: .paused, catchUpDelay: 0.02)
    let witness = screen.poller("selftest-witness", whileHidden: .paused, catchUpDelay: 0.04)
    flicker.start()
    screen.set(true)
    witness.start()
    expectEqual(witness.currentInterval, nil, "看不见时停表: 看不见的时候 start,不开表")
    screen.set(false)
    screen.set(true)
    flicker.stop()
    screen.set(false)
    spin { witness.fired == 1 }
    expectEqual([flicker.fired, witness.fired], [0, 1], "看不见时停表: 补拍之前又看不见 / 停掉了就不补;来回切几次只补一拍")

    var beats = 0
    let fast = screen.poller("selftest-fast", whileHidden: .paused, catchUpDelay: 0, interval: 0.01) { beats += 1 }
    fast.start()
    spin { beats >= 2 }
    expectEqual(beats >= 2 && fast.fired == beats, true, "看不见时停表: 看得见时每个间隔做一次")
    let state = HiddenAwarePoller.debugState
    expectEqual((state["selftest-fast"] as? [String: Any])?["fired"] as? Int, beats, "看不见时停表: debug/state 读得到拍数")
    for poller in [paused, slow, witness, fast] { poller.stop() }
    screen.set(true)
    screen.set(false)
    expectEqual([paused.currentInterval, slow.currentInterval], [nil, nil], "看不见时停表: stop 之后不再跟着屏幕走")
}

/// 看得见、但没在放歌时放慢(14 章决策 389)。
@MainActor
private func runIdlePollerBehaviour() {
    let screen = FakeScreen()
    let playing = PassthroughSubject<Void, Never>()
    var idle = true, beats = 0
    func poller(interval: TimeInterval, idleInterval: TimeInterval, action: @escaping @MainActor () -> Void = {}) -> HiddenAwarePoller {
        HiddenAwarePoller(name: "selftest-idle-\(interval)", interval: interval, tolerance: 0, whileHidden: .every(60), catchUpDelay: 30,
                          idle: .init(interval: idleInterval, isIdle: { idle }, changes: playing.eraseToAnyPublisher()),
                          isHidden: { screen.hidden }, changes: screen.changes.eraseToAnyPublisher(), action: action)
    }
    let p = poller(interval: 5, idleInterval: 10)
    p.start()
    let atStart = p.currentInterval
    idle = false
    playing.send()
    let whilePlaying = p.currentInterval
    idle = true
    playing.send()
    expectEqual([atStart, whilePlaying, p.currentInterval], [10, 5, 10], "没在放歌时放慢: 开表时没在放就按慢档,开始放歌恢复,停了再放慢")
    screen.set(true)
    idle = false
    playing.send()
    let hidden = p.currentInterval
    screen.set(false)
    expectEqual([hidden, p.currentInterval], [60, 5], "没在放歌时放慢: 屏幕看不见时照旧 60 秒一拍,重新看得见按此刻在不在放定")
    p.stop()
    playing.send()
    expectEqual(p.currentInterval, nil, "没在放歌时放慢: stop 之后不再跟着换档")

    // 走完一拍自己看一眼:这一拍里看到了要盯的东西,下一拍就按快档来,不用等外面发通知。
    let own = poller(interval: 0.02, idleInterval: 0.05) {
        beats += 1
        idle = beats % 2 == 0
    }
    idle = true
    own.start()
    spin { beats == 1 }
    let afterOdd = own.currentInterval
    spin { beats == 2 }
    expectEqual([afterOdd, own.currentInterval], [0.02, 0.05], "没在放歌时放慢: 每走完一拍重看一眼该几秒")
    own.stop()

    // 来回换档不把下一拍一直往后推。
    beats = 0
    let restless = poller(interval: 0.06, idleInterval: 0.12) { beats += 1 }
    idle = true
    restless.start()
    let deadline = Date().addingTimeInterval(2)
    while beats == 0, Date() < deadline {
        idle.toggle()
        playing.send()
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    expectEqual(beats > 0, true, "没在放歌时放慢: 播放暂停来回切,那一拍照样走到")
    restless.stop()
}

@MainActor
private func runPollerWiring() {
    let polling = sourceText("lyrimuse/Settings/HiddenAwarePolling.swift")
    expectEqual(sourceHas(polling, "case .unknownPlayer, .lastfmMirror, .listenBrainzSubmit, .lyricsSweep, .browserExtension: .every(60)\ncase .lastfmFeed, .statsCache, .automationAlert: .paused"),
                true, "常驻轮询: 会弹系统通知的五处看不见时 60 秒一拍,只给界面看的三处停表")
    let idleBody = sourceBody("var idleInterval: TimeInterval? {", in: polling)
    expectEqual(sourceHas(idleBody, "case .unknownPlayer, .browserExtension: 10\ncase .lastfmMirror, .listenBrainzSubmit, .lastfmFeed, .statsCache, .lyricsSweep, .automationAlert: nil")
                    && sourceHas(polling, "Idle(interval: interval, isIdle: { !LocalPlaybackSource.shared.isPlayingNow && !busy() },")
                    && sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"), "static let idle: TimeInterval = 10"),
                true, "常驻轮询: 只读主轮询那份观察的两处,没在放歌时跟主轮询空闲档一样 10 秒一拍")
    // 名单外的播放器在放时 App 自己算没在放歌:手上有一个在攒稳定次数的,那几拍照快档走,提示最多晚一拍的差(5 秒)。
    let unknown = sourceText("lyrimuse/Settings/UnknownPlayerNotifier.swift")
    let extensionHint = sourceText("lyrimuse/Settings/BrowserExtensionNotifier.swift")
    expectEqual([sourceHas(unknown, "HiddenAwarePoller(.unknownPlayer, tolerance: 1, busy: { [weak self] in self?.settling == true })"),
                 sourceHas(unknown, "settling = !UnknownPlayerAlert.isStable(stableFor: stableFor, stableHits: pendingHits)"),
                 sourceHas(sourceBody("private func resetPending()", in: unknown), "settling = false"),
                 sourceHas(extensionHint, "HiddenAwarePoller(.browserExtension, busy: { [weak self] in self?.pendingBundleID != nil })")],
                [true, true, true, true], "常驻轮询: 未知播放器、没装扩展的浏览器在放时那几拍不放慢")
    expectEqual([UnknownPlayerAlert.isStable(stableFor: 10, stableHits: 3), UnknownPlayerAlert.isStable(stableFor: 10, stableHits: 2),
                 UnknownPlayerAlert.isStable(stableFor: 5, stableHits: 9)], [true, false, false], "未知播放器: 时长和次数都够才算稳定")
    let delays = sourceBody("var catchUpDelay: TimeInterval", in: polling).split(separator: "\n")
        .compactMap { line in line.contains("case .") ? line.split(separator: ":").last.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } : nil }
    expectEqual([Double(delays.count), Double(Set(delays).count), delays.min() ?? -1, delays.max() ?? -1], [8, 8, 0, 3],
                "常驻轮询: 八处补拍的错开时间各不相同,都在 0~3 秒")
    let sites: [(file: String, site: String, start: String)] = [
        ("UnknownPlayerNotifier", "unknownPlayer", "poller"), ("LastfmMirrorStatus", "lastfmMirror", "poller"),
        ("ListenBrainzSubmitStatusWatcher", "listenBrainzSubmit", "poller"), ("LyricsSweepNotifier", "lyricsSweep", "poller"),
        ("LastfmStatsService", "lastfmFeed", "feedPoller"), ("ListeningStatsHub", "statsCache", "cachePoller"),
        ("BrowserExtensionNotifier", "browserExtension", "poller"), ("AutomationAlertMonitor", "automationAlert", "poller"),
    ]
    let unwired = sites.filter { item in
        let source = sourceText("lyrimuse/Settings/\(item.file).swift")
        return !source.contains("HiddenAwarePoller(.\(item.site)") || !source.contains("\(item.start).start()")
    }.map(\.file)
    expectEqual(unwired, [], "常驻轮询: 八处都走 HiddenAwarePoller 并且开了表")
    expectEqual(sourceHas(polling, "var statsOnly: Bool { self == .lastfmFeed || self == .statsCache }")
                    && sourceHas(polling, "let statsOnly = site.statsOnly"), true, "常驻轮询: 只有收听统计两处另看锁屏灵动岛和副屏")
    expectEqual(sourceHas(sourceBody("static var isAway: Bool", in: polling),
                          "ScreenVisibility.shared.isHidden && !ScreenVisibility.shared.lockScreenShowsNotch && !WebLyricsServer.screen.screens.hasVisibleViewer"),
                true, "常驻轮询: 锁屏上摆着灵动岛、有看得见的网页副屏时收听统计照走")
    // Cog、IINA 的滑块复查(02 章决策 416)。
    expectEqual(sourceHas(polling, "static var isAway: Bool { StatsAudience.isAway && WebLyricsServer.obs.viewerCount == 0 }")
                    && sourceHas(sourceBody("private static func update()", in: polling),
                                 "PlayheadSliderAudience.setAway(away)\nif !away { LocalPlaybackSource.shared.recheckSliderPosition() }")
                    && sourceHas(sourceText("lyrimuse/AppDelegate.swift"), "startObservingScreenLock()\nPositionAudience.start()"), true,
                "滑块复查: 锁屏灵动岛、网页副屏、OBS 都没在用位置才停,又有人用当场补一次")
    expectEqual(["Cog", "IINA"].filter {
        !sourceHas(sourceText("LyrimuseCore/Local/\($0)Playhead.swift"), "if wantsSlider(clock, now: now, away: PlayheadSliderAudience.isAway) {")
    }, [], "滑块复查: 两家读滑块之前都看有没有人用")
    expectEqual(PlayheadSliderAudience.bundleIDs, [CogPlayhead.bundleID, IINAPlayhead.bundleID, SwinsianPlayerInfo.bundleID,
                                                  PlaybackPlayer.foobar2000.bundleIdentifier], "滑块复查: 又有人用时当场补的就是会停的那四家")
    expectEqual(sourceHas(sourceBody("public func recheckSliderPosition()", in: sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift")),
                          "guard isPlayingNow, let bundleID = lastSnapshot?.bundleIdentifier,\nPlayheadSliderAudience.bundleIDs.contains(bundleID) else { return }\npoll()"),
                true, "滑块复查: 补的那一次当场轮询,只对在放的那四家")
    expectEqual(sourceHas(sourceText("lyrimuse/Settings/LastfmStatsService.swift"), "feedPoller.isBehind || (lastFeed?.isFresh() ?? false)"), true,
                "常驻轮询: feed 停着表时,旧的那份不当成引擎停写、不因此多发请求")

    let delegate = sourceText("lyrimuse/AppDelegate.swift")
    expectEqual(sourceHas(delegate, "let hidden = screenIsLocked || screensAreAsleep || systemIsAsleep || sessionIsInactive")
                    && sourceHas(delegate, "(NSWorkspace.willSleepNotification, { $0.systemIsAsleep = true }),")
                    && sourceHas(delegate, "(NSWorkspace.didWakeNotification, { $0.systemIsAsleep = false; $0.rereadDisplayAfterWake() }),")
                    && sourceHas(delegate, "ScreenVisibility.shared.setHidden(hidden, lockScreenShowsNotch: lockScreenShowsLyrics)"), true,
                "屏幕看不看得见: 系统睡眠跟熄屏分开记、合起来判,醒来重读一次屏幕")
    let reread = sourceBody("private func rereadDisplayAfterWake()", in: delegate)
    expectEqual(sourceHas(reread, "Task.detached(priority: .utility) { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }.value")
                    && sourceHas(reread, "guard let self, !asleep, events == self.displayEvents, self.screensAreAsleep else { return }")
                    && !reread.contains("screensAreAsleep = true"), true,
                "屏幕看不看得见: 重读在后台,期间来过通知就作废,只往亮着纠正")
    // 锁着屏、熄着屏时启动。
    let console = "kCGSSessionOnConsoleKey", locked = "CGSSessionScreenIsLocked"
    expectEqual([ScreenSnapshot(session: [console: true], displayAsleep: false),
                 ScreenSnapshot(session: [console: true, locked: true], displayAsleep: false),
                 ScreenSnapshot(session: [console: true, locked: false], displayAsleep: false),
                 ScreenSnapshot(session: [console: false], displayAsleep: false),
                 ScreenSnapshot(session: [console: true], displayAsleep: true),
                 ScreenSnapshot(session: [console: false, locked: true], displayAsleep: true),
                 ScreenSnapshot(session: [:], displayAsleep: false), ScreenSnapshot(session: nil, displayAsleep: false)],
                [.init(), .init(locked: true), .init(), .init(sessionInactive: true), .init(displayAsleep: true),
                 .init(locked: true, displayAsleep: true, sessionInactive: true), .init(), .init()],
                "启动时的屏幕状态: 没锁时没有锁屏那一项,台前那一项明确为假才记不在台前,读不到按看得见算")
    expectEqual([ScreenSnapshot(), .init(locked: true), .init(displayAsleep: true), .init(sessionInactive: true)].map(\.isHidden),
                [false, true, true, false], "启动时的屏幕状态: 锁着、熄着算看不见;不在台前可能是屏幕共享的会话,不算")
    expectEqual(ScreenSnapshot(session: [console: false, locked: true], displayAsleep: false).isHidden, true,
                "启动时的屏幕状态: 不在台前、又锁着的照样算看不见")
    expectEqual([ScreenSnapshot(debug: "locked,asleep"), ScreenSnapshot(debug: "inactive"), ScreenSnapshot(debug: "none"), ScreenSnapshot(debug: "lock")],
                [.init(locked: true, displayAsleep: true), .init(sessionInactive: true), .init(), nil], "启动时的屏幕状态: 启动参数的写法")
    let observing = sourceBody("private func startObservingScreenLock()", in: delegate)
    let adopting = sourceBody("private func adoptScreenAtLaunch()", in: delegate)
    expectEqual(observing.components(separatedBy: "addObserver(").count == 3
                    && observing.components(separatedBy: "addObserver(").last?.contains("adoptScreenAtLaunch()") == true
                    && sourceHas(adopting, "DebugLaunchScreen.requested() ?? ScreenSnapshot.read()")
                    && sourceHas(adopting, "guard screen.isHidden else { return }\nscreenIsLocked = screen.locked\nscreensAreAsleep = screen.displayAsleep\napplyScreenHidden()"), true,
                "启动时的屏幕状态: 登记完通知再问,跟通知走同一处落地")
    expectEqual(sourceHas(observing, "if !locked { self?.rereadDisplayAfterWake() }")
                    && sourceHas(observing, "{ $0.sessionIsInactive = false; $0.rereadDisplayAfterWake() }"), true,
                "启动时的屏幕状态: 熄着屏启动后没收到亮屏通知,解锁、切回这个用户时重读一次")
    let visibility = sourceText("lyrimuse/UI/ScreenVisibility.swift")
    expectEqual(sourceHas(sourceBody("private func apply()", in: visibility), "debugOverride?.hidden ?? real.hidden")
                    && sourceHas(sourceBody("func setHidden(", in: visibility), "real = (hidden, lockScreenShowsNotch)"), true,
                "屏幕看不看得见: 调试的「当作看不见 / 看得见」盖在真实状态上,真实状态照记")
    let debugHidden = sourceBody("func setDebugHidden(", in: visibility)
    expectEqual(sourceHas(debugHidden, "Timer(timeInterval: TimeInterval(seconds), repeats: false)")
                    && sourceHas(debugHidden, "if wasVisible { LocalPlaybackSource.shared.setScreenLocked(real.hidden && !real.lockScreenShowsNotch) }")
                    && sourceHas(sourceBody("private func apply()", in: visibility), "if debugOverride?.hidden == false { LocalPlaybackSource.shared.setScreenLocked(false) }"), true,
                "屏幕看不看得见: 「当作看得见」连歌词那一拍一起走,到点按真实状态交还")
}

@MainActor
private func runSurfaceWiring() {
    let ticker = sourceText("lyrimuse/UI/WindowBoundTicker.swift")
    let poll = sourceBody("struct WindowPoll: View", in: ticker)
    expectEqual(sourceHas(ticker, "pausesWhenCovered ? !WindowSurfaceState.occlusionVisible($0) : WindowSurfaceState.screenHidden($0)")
                    && poll.contains("pausesWhenCovered: true") && poll.contains(".onReceive(ticker.ticks) { _ in action() }")
                    && poll.contains(".onDisappear { ticker.detach() }"), true,
                "停播页的拍子: 被挡住、锁屏都停,视图撤掉时摘干净")
    let idle = sourceText("lyrimuse/UI/IdleStandbyView.swift"), window = sourceText("lyrimuse/UI/LyricsWindowView.swift")
    let recent = sourceText("lyrimuse/UI/RecentListensPanel.swift")
    expectEqual([idle.contains("WindowPoll(\"idle-standby\", every: 180) { refreshStats() }"),
                 window.contains("WindowPoll(\"welcome-stats\", every: 180) { refreshStats() }"),
                 window.contains(".onChange(of: hub.currentService) { refreshStats() }"),
                 recent.contains("WindowPoll(\"recent-local\", every: 5)"), recent.contains("WindowPoll(\"pending-listens\", every: 5)"),
                 recent.contains("WindowPoll(\"recent-wall\", every: Self.wallRetryInterval)")],
                [true, true, true, true, true, true], "停播页、欢迎态、最近收听、待补记录、唱片墙补取的轮询都跟着窗口走")
    expectEqual([idle, recent].map { $0.contains("Task.sleep(nanoseconds: 180_000_000_000)") || $0.contains("while !Task.isCancelled") }
                    + [window.contains("180_000_000_000")], [false, false, false], "停播页一带没有看不见也照走的循环")
    let idleRefresh = sourceBody("private func refreshStats()", in: idle)
    expectEqual(sourceHas(idleRefresh, "dailyCountsAt.map({ now.timeIntervalSince($0) >= Self.dailyCountsInterval }) ?? true")
                    && idleRefresh.contains("stats.refreshDailyCounts()") && idle.contains("dailyCountsInterval: TimeInterval = 3600"), true,
                "停播页: 每天首数按离上次满一小时算,不数轮数")
    let follower = sourceText("lyrimuse/UI/ActiveScreenFollower.swift")
    let changed = sourceBody("private func screenVisibilityChanged()", in: follower)
    expectEqual(sourceHas(sourceBody("private func startPolling()", in: follower), "guard wantsPoll, timer == nil, !ScreenVisibility.shared.isHidden else { return }")
                    && sourceHas(changed, "if ScreenVisibility.shared.isHidden {\ntimer?.invalidate()\ntimer = nil")
                    && sourceHas(changed, "startPolling()\ncheck()"), true,
                "跟随当前窗口: 屏幕看不见时停每秒一拍,重新看得见当场问一次")
    let loop = sourceText("lyrimuse/UI/LayerLoop.swift")
    expectEqual(!loop.contains("occlusionState.contains") && loop.contains("WindowSurfaceState.occlusionVisible(win)")
                    && loop.contains("screenObserver = WindowSurfaceState.screenChanges.sink"), true,
                "循环动画: 窗口看不看得见走 WindowSurfaceState,锁屏 / 解锁另听一路")
}
