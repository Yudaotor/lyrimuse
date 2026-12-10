import Foundation
import LyrimuseCore

private typealias B = BorderlessFullScreen
private typealias V = OverlayVisibility

/// 悬浮歌词「全屏时隐藏」(见 04 章决策 65):显示判定、全屏判据、接线。
func checkOverlayFullScreenHide() {
    print("\n== 悬浮歌词全屏时隐藏 ==")
    func show(visible: Bool = true, noLyrics: Bool = false, covered: Bool = false,
              pausedOn: Bool = false, playing: Bool = true, ad: Bool = false) -> Bool {
        V.shouldShow(isVisible: visible, hiddenForNoLyrics: noLyrics, coveredByFullScreen: covered,
                     hideWhenNotPlaying: pausedOn, isPlaying: playing, hiddenForAd: ad)
    }
    expectEqual(show(), true, "悬浮歌词显示: 开着、在播、没被任何规则藏 → 显示")
    expectEqual(show(visible: false), false, "悬浮歌词显示: 用户关掉了 → 不显示")
    expectEqual(show(noLyrics: true), false, "悬浮歌词显示: 无歌词时隐藏生效 → 不显示")
    expectEqual(show(covered: true), false, "悬浮歌词显示: 全屏时隐藏生效 → 不显示")
    expectEqual(show(pausedOn: true, playing: false), false, "悬浮歌词显示: 开着暂停时隐藏、没在播 → 不显示")
    expectEqual(show(pausedOn: false, playing: false), true, "悬浮歌词显示: 没开暂停时隐藏、没在播 → 照常显示")
    expectEqual(show(covered: true, pausedOn: true, playing: true), false, "悬浮歌词显示: 在播但全屏,照样藏")
    expectEqual(show(ad: true), false, "悬浮歌词显示: 广告时隐藏生效 → 不显示")
    expectEqual(show(visible: false, ad: false), false, "悬浮歌词显示: 广告时隐藏没生效、用户关掉了 → 照样不显示")

    expectEqual(V.fullScreenHides(enabled: false, coveredByFullScreenApp: true), false, "悬浮歌词全屏时隐藏: 开关关着,全屏也不藏")
    expectEqual(V.fullScreenHides(enabled: true, coveredByFullScreenApp: true), true, "悬浮歌词全屏时隐藏: 开着、所在屏全屏就藏")
    expectEqual(V.fullScreenHides(enabled: true, coveredByFullScreenApp: false), false, "悬浮歌词全屏时隐藏: 开着、所在屏不是全屏不藏")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let controller = source("lyrimuse/UI/LyricsOverlayWindowController.swift")
    let notchController = source("lyrimuse/UI/NotchLyricsWindowController.swift")
    let monitorSource = source("lyrimuse/UI/FullScreenSpaceMonitor.swift")
    let follower = source("lyrimuse/UI/ActiveScreenFollower.swift")
    let rows = source("lyrimuse/UI/OverlayBehaviorSettingsRows.swift")
    let stage = source("lyrimuse/UI/OverlayEditorStage.swift")
    let appSettings = source("lyrimuse/Settings/AppSettings.swift")

    expectEqual(sourceHas(controller, "AppSettings.shared.$overlayHideInFullScreen\n            .combineLatest(FullScreenSpaceMonitor.shared.$fullScreenDisplays, FullScreenSpaceMonitor.shared.$borderlessLayers)\n            .sink { [weak self] enabled, displays, layers in"),
                true, "悬浮歌词全屏时隐藏: 控制器订阅开关 + 全屏表 + 无边框全屏层级,三路都从 sink 参数拿")
    expectEqual(sourceBytes(controller, contain: "forName: NSWindow.didChangeScreenNotification, object: window, queue: .main"),
                true, "悬浮歌词全屏时隐藏: 窗口换屏时重算")
    expectEqual(sourceHas(controller, "let shouldShow = OverlayVisibility.shouldShow(isVisible: isVisible, hiddenForNoLyrics: hiddenForNoLyrics,\n                                                      coveredByFullScreen: coveredByFullScreen,"),
                true, "悬浮歌词全屏时隐藏: 显示判定走 Core,带上全屏那一项")
    expectEqual(sourceHas(controller, "adObserver = AppSettings.shared.$hideDuringAds\n            .combineLatest(PlaybackCoordinator.shared.$isCurrentTrackAdBreak)")
                && controller.components(separatedBy: "hiddenForAd: hiddenForAd)").count - 1 == 2, true,
                "悬浮歌词广告时隐藏: 订阅开关和广告状态(值从 sink 参数拿),两处显示判定都带上")
    expectEqual(sourceBytes(controller, contain: "let wanted = followsActiveScreen && shownApartFromFullScreen"), true,
                "悬浮歌词跟随当前窗口: 窗口藏着(全屏隐藏除外)时不每秒列窗口")
    expectEqual(sourceBytes(follower, contain: "let wantsPoll = wanted && NSScreen.screens.count > 1")
                && sourceBytes(controller, contain: "activeScreen.update(wanted: wanted)")
                && sourceBytes(controller, contain: "self?.reconcilePlacementWithScreens()\n                self?.syncActiveScreenTracking()"),
                true, "悬浮歌词跟随当前窗口: 单屏时不开每秒一次的兜底,插拔屏幕时重判")
    expectEqual(sourceHas(controller, "        recomputeControlsBelowCard()\n        // 藏着(orderOut)的窗口换了屏不一定收到 didChangeScreen"),
                true, "悬浮歌词跟随当前窗口: 搬到别的屏后当场重判全屏隐藏")
    expectEqual(sourceHas(controller, "window?.orderOut(nil)\n surfaceFeed.set(false)\n }\n syncActiveScreenTracking()"),
                true, "悬浮歌词跟随当前窗口: 显示状态一变就同步要不要盯焦点屏")
    expectEqual(sourceBytes(appSettings, contain: "overlayHideInFullScreen = (defaults.object(forKey: Keys.overlayHideInFullScreen) as? Bool) ?? false"),
                true, "悬浮歌词全屏时隐藏: 默认关")
    expectEqual(sourceBytes(rows, contain: "ForEach(OverlayBehaviorItem.allCases.filter(\\.isAutoHide))"),
                true, "悬浮歌词全屏时隐藏: 开关画在「自动隐藏」那一格")
    expectEqual(sourceBytes(stage, contain: "+ OverlayBehaviorItem.allCases.filter(\\.isAutoHide).map"),
                true, "悬浮歌词全屏时隐藏: 编辑台「行为」摘要把它算进去")
    expectEqual(SettingsSearchCatalog.entries.contains { $0.sectionValue == "overlay" && $0.titleKey == "全屏时隐藏" },
                true, "悬浮歌词全屏时隐藏: 设置搜索能搜到")
    expectEqual(sourceHas(monitorSource, "func setInterested(_ consumer: AnyObject, _ interested: Bool)")
                && sourceHas(monitorSource, "let wanted = interest.wantsPolling(watching: watching, loudInjection: loudInjection)")
                && sourceHas(sourceBody("private func syncBorderlessPolling(watching: Bool)", in: monitorSource),
                             "guard wanted != (borderlessTimer != nil) else { return }"), true,
                "无边框全屏: 2s 补查只跑给还在看结果的消费者(大声注入的调试假窗口除外),没人看就停表")
    expectEqual(sourceHas(sourceBody("func whenBorderlessFresh(", in: monitorSource), "if !askingWindows { refreshBorderless() }")
                && sourceHas(sourceBody("private func applyBorderless(", in: monitorSource), "for waiter in interest.fresh() { waiter() }"), true,
                "无边框全屏: 停表后要结果的先排队,正在问的那趟没发才补问一趟,问回来逐个回调")
    expectEqual(sourceHas(controller, "FullScreenSpaceMonitor.shared.setInterested(self, isVisible && (shouldShow || coveredByFullScreen))")
                && sourceHas(notchController, "FullScreenSpaceMonitor.shared.setInterested(\n self, !presentsOnLockScreen && isVisible && hideInFullScreenEnabled && (shouldShow || coveredByFullScreen))"), true,
                "全屏消费者: 摆着的窗口和只因全屏藏着的窗口都登记 —— 后者靠这条轮询在全屏退出时被放回来;灵动岛只在「全屏时隐藏」开着时登记")
    expectEqual(sourceHas(notchController, "if orderFront, !presentsOnLockScreen, hideInFullScreenEnabled {\n FullScreenSpaceMonitor.shared.setInterested(self, true)\n if !FullScreenSpaceMonitor.shared.whenBorderlessFresh(")
                && sourceHas(sourceBody("private func applyFullScreenCover(", in: notchController), "hideInFullScreenEnabled = enabled")
                && sourceHas(sourceBody("private func applyFullScreenCover(", in: notchController), "syncFullScreenInterest(shouldShow: lastAppliedShouldShow == true)"), true,
                "全屏消费者: 灵动岛从藏着到上屏先等一次新的无边框结果;开关从订阅参数拿,翻了当场改登记")
    checkBorderlessPollInterest()
    checkBorderlessFullScreen(root: root)
}

private final class PollConsumer {}
private typealias Interest = B.PollInterest<Int>

/// 无边框全屏补查的消费者登记:谁在看才补查、最后一个走后结果算旧、等新结果的排队。
private func checkBorderlessPollInterest() {
    var interest = Interest()
    let a = PollConsumer(), b = PollConsumer()
    expectEqual([interest.wantsPolling(watching: true, loudInjection: false), interest.wantsPolling(watching: true, loudInjection: true),
                 interest.wantsPolling(watching: false, loudInjection: true)], [false, true, false],
                "补查消费者: 没人看不补查;大声注入自己维持补查;前台不是普通 App 时都不补查")
    expectEqual([interest.set(a, interested: true, exempt: false), interest.set(a, interested: true, exempt: false),
                 interest.set(b, interested: true, exempt: false)], [.first, Interest.Change.none, .none],
                "补查消费者: 第一个来时报 first,重复登记和第二个都不报")
    expectEqual(interest.count(), 2, "补查消费者: 两个都算人头")
    expectEqual(interest.wantsPolling(watching: true, loudInjection: false), true, "补查消费者: 有人看就补查")
    expectEqual([interest.set(a, interested: false, exempt: false), interest.set(b, interested: false, exempt: false)],
                [Interest.Change.none, .last], "补查消费者: 最后一个走时报 last")
    expectEqual(interest.stale, true, "补查消费者: 停表后结果算旧")
    expectEqual([interest.whenFresh(1), interest.whenFresh(2)], [false, false], "补查消费者: 结果旧了要等,回调排队")
    expectEqual([interest.fresh(), interest.fresh()], [[1, 2], []], "补查消费者: 问回来按先后交出回调,交一次就清空")
    expectEqual([interest.stale, interest.whenFresh(3)], [false, true], "补查消费者: 新结果到了不用等")
    _ = interest.set(a, interested: true, exempt: false)
    expectEqual(interest.set(a, interested: false, exempt: true), .last, "补查消费者: 注入期间最后一个走同样报 last")
    expectEqual(interest.stale, false, "补查消费者: 大声注入期间停表不算旧(注入自己维持补查)")
    var weakInterest = Interest()
    do {
        let gone = PollConsumer()
        _ = weakInterest.set(gone, interested: true, exempt: false)
    }
    expectEqual(weakInterest.count(), 0, "补查消费者: 消费者释放了没注销也不再算人头")
    expectEqual(weakInterest.wantsPolling(watching: true, loudInjection: false), false, "补查消费者: 释放后没人看就不补查")
    expectEqual(weakInterest.stale, false, "补查消费者: 只被释放、没注销的最后一个不算走,不记旧(所以消费者释放前必须注销)")
    var closedInterest = Interest()
    do {
        let panel = PollConsumer()
        _ = closedInterest.set(panel, interested: true, exempt: false)
        expectEqual(closedInterest.set(panel, interested: false, exempt: false), .last, "补查消费者: 释放前注销的最后一个报 last")
    }
    expectEqual(closedInterest.stale, true, "补查消费者: 释放前注销了,停表后记旧")
}

/// 游戏的无边框全屏:判据(铺满、前台、层级区间)、抬层、全屏时隐藏认它、接线。见 04 章决策 118。
private func checkBorderlessFullScreen(root: URL) {
    let builtIn = B.Display(id: "built-in", bounds: CGRect(x: 0, y: 0, width: 1470, height: 956), topInset: 32)
    let external = B.Display(id: "External", bounds: CGRect(x: 1470, y: -200, width: 2560, height: 1440))
    let game: Int32 = 501
    let front = B.Frontmost(pid: game, isRegularApp: true)
    func layers(_ windows: [B.Window], front: B.Frontmost? = front, displays: [B.Display] = [builtIn, external]) -> [String: Int] {
        B.coveringLayers(windows: windows, frontmost: front, displays: displays)
    }
    func full(_ layer: Int, _ display: B.Display = builtIn, pid: Int32 = game, alpha: Double = 1) -> B.Window {
        B.Window(pid: pid, layer: layer, bounds: display.bounds, alpha: alpha)
    }

    for layer in [25, 26, 27] {
        expectEqual(layers([full(layer)]), ["BUILT-IN": layer], "无边框全屏: 层级 \(layer) 的窗口铺满内置屏 → 记下这块屏和层级")
        expectEqual(B.raisedLevel(base: 3, coveringLayer: layer, hideInFullScreen: false), layer + 1,
                    "无边框全屏: 盖着的是 \(layer) → 悬浮歌词抬到 \(layer + 1)")
    }
    expectEqual(B.raisedLevel(base: 3, coveringLayer: nil, hideInFullScreen: false), 3,
                "无边框全屏: 游戏切走 / 退出全屏(这块屏没人盖着)→ 回到 .floating")
    expectEqual(B.raisedLevel(base: 3, coveringLayer: 26, hideInFullScreen: true), 3,
                "无边框全屏: 开着全屏时隐藏 → 窗口藏起来,不抬")
    expectEqual(B.raisedLevel(base: 0, coveringLayer: 26, hideInFullScreen: false), 0,
                "无边框全屏: 不置顶的迷你窗(层级 0)不抬")
    expectEqual(B.raisedLevel(base: 3, coveringLayer: 998, hideInFullScreen: false), 999, "无边框全屏: 998 → 抬到上限 999")
    expectEqual(B.raisedLevel(base: 3, coveringLayer: 999, hideInFullScreen: false), 3,
                "无边框全屏: 999 及以上抬了也压不过,不动")
    let shielding = 2147483628
    expectEqual(layers([full(shielding)]), [:], "无边框全屏: 独占显示器的 shielding 窗口不当全屏")
    expectEqual(B.raisedLevel(base: 3, coveringLayer: shielding, hideInFullScreen: false), 3,
                "无边框全屏: shielding 层级不抬、不超过 999")
    expectEqual(layers([full(1000)]), [:], "无边框全屏: 屏幕保护那一层(1000)不当全屏")
    expectEqual(layers([full(998)]), ["BUILT-IN": 998], "无边框全屏: 998 还在区间里")
    expectEqual(layers([full(3)]), [:], "无边框全屏: 跟悬浮歌词同层(3)的不算")
    expectEqual(layers([full(0)]), [:], "无边框全屏: 普通层级铺满(最大化、原生全屏的窗口)不算")
    expectEqual(layers([full(26, alpha: 0)]), [:], "无边框全屏: 全透明的窗口不算")
    expectEqual(layers([full(26, pid: 777)]), [:], "无边框全屏: 铺满的窗口不是前台 App 的 → 不算")
    expectEqual(layers([full(26)], front: nil), [:], "无边框全屏: 前台是 Lyrimuse 自己(传 nil)→ 不算")
    expectEqual(layers([full(26)], front: B.Frontmost(pid: game, isRegularApp: false)), [:],
                "无边框全屏: 前台是 accessory App(截图工具选区那种满屏窗口)→ 不算")
    expectEqual(layers([full(26, external)]), ["EXTERNAL": 26], "无边框全屏: 只铺满外接屏 → 只记外接屏,内置屏上的不抬")
    expectEqual(layers([full(25), full(27)]), ["BUILT-IN": 27], "无边框全屏: 同一块屏上几扇都铺满 → 取最高的层级")
    let spanning = B.Window(pid: game, layer: 26, bounds: builtIn.bounds.union(external.bounds))
    expectEqual(layers([spanning]), ["BUILT-IN": 26, "EXTERNAL": 26], "无边框全屏: 一扇横跨两块屏都铺满 → 两块都记")

    func covers(_ rect: CGRect, _ display: B.Display = builtIn) -> Bool { B.covers(rect, display: display) }
    expectEqual(covers(CGRect(x: 0, y: 0, width: 1468, height: 956)), false, "无边框全屏铺满: 右边差 2pt → 不算")
    expectEqual(covers(CGRect(x: 0, y: 0, width: 1470, height: 954)), false, "无边框全屏铺满: 底边差 2pt → 不算")
    expectEqual(covers(CGRect(x: 2, y: 0, width: 1468, height: 956)), false, "无边框全屏铺满: 左边差 2pt → 不算")
    expectEqual(covers(CGRect(x: 0, y: 32, width: 1470, height: 924)), true, "无边框全屏铺满: 刘海屏上从刘海下沿开始也算")
    expectEqual(covers(CGRect(x: 0, y: 33, width: 1470, height: 923)), false,
                "无边框全屏铺满: 从菜单栏下沿(33)开始不算,跟刘海下沿(32)差 1pt 也分得开")
    expectEqual(covers(CGRect(x: 1470, y: -199, width: 2560, height: 1439), external), false,
                "无边框全屏铺满: 无刘海外接屏顶边差 1pt → 不算")
    expectEqual(covers(CGRect(x: 1470, y: -200, width: 2560, height: 1440), external), true,
                "无边框全屏铺满: 外接屏按 CGDisplayBounds 的坐标(原点在主屏左上角、y 往下)对齐就算")

    let parsed = B.windows(fromWindowList: [
        ["kCGWindowOwnerPID": 501, "kCGWindowLayer": 26, "kCGWindowAlpha": 1.0,
         "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 1470, "Height": 956]],
        ["kCGWindowOwnerPID": 502, "kCGWindowBounds": ["X": 10.5, "Y": 20, "Width": 30, "Height": 40]],
        ["kCGWindowLayer": 26, "kCGWindowBounds": ["X": 0, "Y": 0, "Width": 1, "Height": 1]],
        ["kCGWindowOwnerPID": 503, "kCGWindowLayer": 26],
    ])
    expectEqual(parsed, [B.Window(pid: 501, layer: 26, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956), alpha: 1),
                         B.Window(pid: 502, layer: 0, bounds: CGRect(x: 10.5, y: 20, width: 30, height: 40), alpha: 1)],
                "无边框全屏: 窗口清单解析,缺层级 / 透明度按 0 / 不透明,缺主人或边框的跳过")

    func source(_ path: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let monitor = source("lyrimuse/UI/FullScreenSpaceMonitor.swift")
    let overlay = source("lyrimuse/UI/LyricsOverlayWindowController.swift")
    let window = source("lyrimuse/UI/LyricsWindowView.swift")
    let refresh = sourceBody("private func refreshBorderless()", in: monitor)
    expectEqual(sourceHas(monitor, "let next = spaceDisplays.union(borderlessLayers.keys)"), true,
                "无边框全屏接线: 全屏表 = 原生全屏 ∪ 无边框全屏,灵动岛、悬浮歌词、迷你窗的「全屏时隐藏」都认")
    expectEqual(sourceHas(refresh, "Self.windowServerQueue.async") && !refresh.contains("CGWindowListCopyWindowInfo"), true,
                "无边框全屏接线: 窗口清单在后台队列上问,主线程不同步等 WindowServer")
    let refreshQueued = sourceBody("Self.windowServerQueue.async", in: refresh)
    expectEqual(sourceHas(refreshQueued, "let layers = injected == nil && front?.isRegularApp != true\n? [:] : Self.coveringLayers("), true,
                "无边框全屏接线: 前台是自己或不是普通 App 时不问窗口清单")
    expectEqual(sourceHas(refreshQueued, "let front = Self.frontmost(app)")
                && !sourceHas(refresh, ".processIdentifier") && !sourceHas(refresh, ".activationPolicy")
                && sourceHas(sourceBody("private nonisolated static func frontmost(", in: monitor),
                             "let pid = app.processIdentifier"), true,
                "无边框全屏接线: 前台 App 的进程号和激活策略在后台队列上读,主线程只拿对象")
    expectEqual(sourceHas(monitor, "forName: NSWorkspace.didActivateApplicationNotification")
                && sourceHas(sourceBody("private func finishAsking(", in: monitor),
                             "syncBorderlessPolling(watching: injected != nil || front?.isRegularApp == true)"), true,
                "无边框全屏接线: 前台 App 换了当场查,前台是别的普通 App 时才补查")
    expectEqual(sourceHas(overlay, "let level = BorderlessFullScreen.raisedLevel(base: NSWindow.Level.floating.rawValue, coveringLayer: layer,\n hideInFullScreen: fullScreenHideEnabled)")
                && sourceHas(sourceBody("private func refreshFullScreenCover()", in: overlay),
                             "FullScreenSpaceMonitor.borderlessLayer(for: window.frame, in: borderlessLayers)"), true,
                "无边框全屏接线: 悬浮歌词按所在屏抬层,开着全屏时隐藏时不抬")
    expectEqual(sourceHas(window, "let level: NSWindow.Level = on ? pinnedLevel(of: window) : .normal")
                && sourceHas(window, "isMini = true\n observeGameLevel(window)\n setAlwaysOnTop(true)")
                && sourceHas(sourceBody("private func pinnedLevel(of window: NSWindow)", in: window),
                             "guard window is LyricsMiniPanel else { return .floating }")
                && sourceHas(window, ".combineLatest(AppSettings.shared.$lyricsWindowMiniHideInFullScreen)\n .sink { [weak self] layers, hide in"),
                true, "无边框全屏接线: 迷你面板置顶时抬层(完整尺寸不抬),迷你「全屏时隐藏」开着时不抬")
    expectEqual(sourceHas(window, "if let self, note.object is LyricsMiniPanel { FullScreenSpaceMonitor.shared.setInterested(self, false) }"),
                true, "无边框全屏接线: 迷你面板关窗时注销补查消费者(释放前不注销就不记旧)")
    expectEqual(sourceHas(sourceBody("private func refreshPinnedLevel()", in: window), "WindowActivation.setLevel(level, of: window)"),
                true, "无边框全屏接线: 迷你面板重摆层级走 WindowActivation(隐身压着时只记下)")
}
