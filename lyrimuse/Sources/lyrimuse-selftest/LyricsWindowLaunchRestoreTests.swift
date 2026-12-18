import Foundation
import LyrimuseCore

private typealias P = LaunchWindowPlan

/// 启动时开哪些窗口(14 章决策 62):静默启动一扇都不开,没走完的引导照弹。
private func checkLaunchWindowPlan() {
    for launching in [false, true] {
        for requested in [false, true] {
            expectEqual(P.dropsSettingsWindow(launching: launching, requested: requested), launching && !requested,
                        "启动时开窗: 设置窗口在启动流程里、没人要过时关掉,跟静默启动无关(启动中 \(launching) 要过 \(requested))")
        }
    }
    let reopen = P(silentLaunch: false, hasCompletedOnboarding: true, lyricsWindowWasOpen: true)
    expectEqual([reopen.showsOnboarding, reopen.reopensLyricsWindow, reopen.forgetsOpenLyricsWindow], [false, true, false],
                "启动时开窗: 没开静默启动、上次开着,照原样重开歌词窗口")
    let silent = P(silentLaunch: true, hasCompletedOnboarding: true, lyricsWindowWasOpen: true)
    expectEqual([silent.showsOnboarding, silent.reopensLyricsWindow, silent.forgetsOpenLyricsWindow], [false, false, true],
                "启动时开窗: 静默启动不重开,把「开着」记成没开")
    let silentClosed = P(silentLaunch: true, hasCompletedOnboarding: true, lyricsWindowWasOpen: false)
    expectEqual([silentClosed.showsOnboarding, silentClosed.reopensLyricsWindow, silentClosed.forgetsOpenLyricsWindow],
                [false, false, false], "启动时开窗: 静默启动、上次没开,什么都不做")
    let closed = P(silentLaunch: false, hasCompletedOnboarding: true, lyricsWindowWasOpen: false)
    expectEqual([closed.showsOnboarding, closed.reopensLyricsWindow, closed.forgetsOpenLyricsWindow], [false, false, false],
                "启动时开窗: 上次没开就不开")
    for silentLaunch in [false, true] {
        let setup = P(silentLaunch: silentLaunch, hasCompletedOnboarding: false, lyricsWindowWasOpen: true)
        expectEqual([setup.showsOnboarding, setup.reopensLyricsWindow, setup.forgetsOpenLyricsWindow], [true, false, false],
                    "启动时开窗: 引导没走完照弹引导、不开歌词窗口(静默启动 \(silentLaunch))")
    }
}

/// 隐身开窗(`invisible=1`)开的歌词窗口重启不重开;用户原本开着的照常重开(14 章决策 234)。
private func checkLyricsWindowOpenRecord() {
    func fresh(open: Bool, mini: Bool) -> UserDefaults {
        let defaults = InMemoryUserDefaults.make()!
        defaults.set(open, forKey: LyricsWindowOpenRecord.openKey)
        defaults.set(mini, forKey: LyricsWindowOpenRecord.miniModeKey)
        return defaults
    }
    /// 深链隐身开窗走的那一串:开窗入口先记形态、再改写「是不是迷你」,窗口 attach 时记开着。
    func openInvisibly(_ defaults: UserDefaults, mini: Bool) {
        LyricsWindowOpenRecord.noteInvisibleOpen(defaults)
        defaults.set(mini, forKey: LyricsWindowOpenRecord.miniModeKey)
        LyricsWindowOpenRecord.markOpen(defaults, invisibly: true)
    }

    let closed = fresh(open: false, mini: false)
    openInvisibly(closed, mini: true)
    expectEqual([LyricsWindowOpenRecord.isOpen(closed), LyricsWindowOpenRecord.isInvisibleOpen(closed)], [true, true], "隐身开窗: 开着期间照实记开着,另记隐身标记")
    LyricsWindowOpenRecord.settleAtLaunch(closed)
    expectEqual([LyricsWindowOpenRecord.isOpen(closed), LyricsWindowOpenRecord.isInvisibleOpen(closed), closed.bool(forKey: LyricsWindowOpenRecord.miniModeKey)], [false, false, false],
                "隐身开窗: 原本没开、隐身开着时重启,启动时记成没开(不重开),形态还回隐身开之前")

    let userOpen = fresh(open: true, mini: false)
    openInvisibly(userOpen, mini: false)
    LyricsWindowOpenRecord.markOpen(userOpen, invisibly: true)
    LyricsWindowOpenRecord.settleAtLaunch(userOpen)
    expectEqual([LyricsWindowOpenRecord.isOpen(userOpen), LyricsWindowOpenRecord.isInvisibleOpen(userOpen)], [true, false],
                "隐身开窗: 用户原本开着、验证再隐身操作,重启照原样重开")

    let attachOnly = fresh(open: false, mini: true)
    expectEqual(LyricsWindowOpenRecord.markOpen(attachOnly, invisibly: true), true, "隐身开窗: 从没开变成开着仍算一次打开")
    LyricsWindowOpenRecord.settleAtLaunch(attachOnly)
    expectEqual([LyricsWindowOpenRecord.isOpen(attachOnly), attachOnly.bool(forKey: LyricsWindowOpenRecord.miniModeKey)], [false, true],
                "隐身开窗: 不经开窗入口、窗口 attach 时才认出隐身的,重启同样不重开")

    let claimed = fresh(open: false, mini: false)
    openInvisibly(claimed, mini: true)
    LyricsWindowOpenRecord.claim(claimed)
    LyricsWindowOpenRecord.settleAtLaunch(claimed)
    expectEqual([LyricsWindowOpenRecord.isOpen(claimed), claimed.bool(forKey: LyricsWindowOpenRecord.miniModeKey)], [true, true],
                "隐身开窗: 之后用户正常打开了这扇,算用户的,重启照常重开")

    let closedAfter = fresh(open: false, mini: false)
    openInvisibly(closedAfter, mini: true)
    LyricsWindowOpenRecord.forget(closedAfter)
    expectEqual([LyricsWindowOpenRecord.isOpen(closedAfter), LyricsWindowOpenRecord.isInvisibleOpen(closedAfter), closedAfter.bool(forKey: LyricsWindowOpenRecord.miniModeKey)], [false, false, false],
                "隐身开窗: 隐身开的那扇关掉,记成没开、形态还回去")

    let normal = fresh(open: false, mini: true)
    expectEqual(LyricsWindowOpenRecord.markOpen(normal, invisibly: false), true, "正常打开: 从没开变成开着")
    expectEqual(LyricsWindowOpenRecord.markOpen(normal, invisibly: false), false, "正常打开: 已经开着不再算一次")
    LyricsWindowOpenRecord.settleAtLaunch(normal)
    expectEqual([LyricsWindowOpenRecord.isOpen(normal), LyricsWindowOpenRecord.isInvisibleOpen(normal)], [true, false], "正常打开: 重启照常重开")
    LyricsWindowOpenRecord.forget(normal)
    expectEqual([LyricsWindowOpenRecord.isOpen(normal), normal.bool(forKey: LyricsWindowOpenRecord.miniModeKey)], [false, true], "正常打开: 关窗只记没开,形态不动")
}

/// 启动阶段的 reopen(07 章决策 227):要重开时交给启动重开,计划没定先压着,定了不重开、压满时限才照常处理。
private func checkLaunchReopenGate() {
    var restoring = LaunchReopenGate()
    expectEqual(restoring.reopen(), .hold, "启动 reopen: 启动计划没定先压着")
    expectEqual(restoring.planned(restoring: true), false, "启动 reopen: 定了要重开,压着的丢掉、由启动重开开窗")
    expectEqual(restoring.reopen(), .leaveToRestore, "启动 reopen: 重开还没核对到上屏时来的交给它")
    restoring.restoreFinished()
    expectEqual([restoring.reopen(), restoring.reopen()], [.handle, .handle], "启动 reopen: 重开结束后照常处理")
    expectEqual(restoring.planned(restoring: false), false, "启动 reopen: 结束后再报计划不改状态")

    var notRestoring = LaunchReopenGate()
    expectEqual(notRestoring.reopen(), .hold, "启动 reopen: 不重开时同样先压着")
    expectEqual(notRestoring.planned(restoring: false), true, "启动 reopen: 定了不重开,压着的那次现在处理")
    expectEqual(notRestoring.reopen(), .handle, "启动 reopen: 不重开之后照常处理")
    expectEqual(notRestoring.holdExpired(), false, "启动 reopen: 计划定了之后压满时限不再放行")

    var nothingHeld = LaunchReopenGate()
    expectEqual(nothingHeld.planned(restoring: false), false, "启动 reopen: 没压着就没有要补处理的")

    var expired = LaunchReopenGate()
    _ = expired.reopen()
    expectEqual(expired.holdExpired(), true, "启动 reopen: 计划一直没定,压满时限按不重开放行")
    expectEqual(expired.holdExpired(), false, "启动 reopen: 放行只一次")
    expectEqual(expired.planned(restoring: true), false, "启动 reopen: 放行之后计划才到不再改状态")
    expectEqual(expired.phase, .settled, "启动 reopen: 放行之后算启动阶段过了")
    expectEqual(LaunchReopenGate.holdLimit, 5, "启动 reopen: 压着最多 5 秒")
}

/// 启动重开歌词窗口(07 章决策 124):开了核对、没上屏再开的状态机,以及 App 侧接线。
func checkLyricsWindowLaunchRestore() {
    print("\n== 歌词窗口启动重开 ==")
    checkLaunchWindowPlan()
    checkLyricsWindowOpenRecord()
    checkLaunchReopenGate()
    let hidden = LyricsWindowLaunchRestore.Probe(onScreen: false, stillWanted: true)
    let shown = LyricsWindowLaunchRestore.Probe(onScreen: true, stillWanted: true)
    let closed = LyricsWindowLaunchRestore.Probe(onScreen: false, stillWanted: false)
    /// 按给定的核对结果一步步问,走到结局为止。
    func walk(_ probes: [LyricsWindowLaunchRestore.Probe]) -> [LyricsWindowLaunchRestore.Step] {
        var restore = LyricsWindowLaunchRestore()
        var steps: [LyricsWindowLaunchRestore.Step] = []
        for probe in probes {
            let step = restore.next(probe)
            steps.append(step)
            if case .finish = step { break }
        }
        return steps
    }
    expectEqual(walk([hidden, shown]), [.open(checkAfter: 1.5), .finish(.restored(attempts: 1))],
                "启动重开: 第一次就上屏,开一次就停")
    expectEqual(walk([hidden, hidden, hidden, shown]),
                [.open(checkAfter: 1.5), .open(checkAfter: 3), .open(checkAfter: 5), .finish(.restored(attempts: 3))],
                "启动重开: 第三次才上屏")
    expectEqual(walk(Array(repeating: hidden, count: 6)),
                [.open(checkAfter: 1.5), .open(checkAfter: 3), .open(checkAfter: 5), .open(checkAfter: 2),
                 .finish(.gaveUp(attempts: 4))],
                "启动重开: 一直不上屏,开 4 次后放弃")
    expectEqual(walk([hidden, closed]), [.open(checkAfter: 1.5), .finish(.stopped(attempts: 1))],
                "启动重开: 开过一次后用户关了窗(或 App 在退出)就不再开")
    expectEqual(walk([shown]), [.finish(.restored(attempts: 0))], "启动重开: 开之前窗口已经在屏上,一次都不开")
    expectEqual(walk([closed]), [.finish(.stopped(attempts: 0))], "启动重开: 开之前就不该开了,一次都不开")
    expectEqual(walk([hidden, LyricsWindowLaunchRestore.Probe(onScreen: true, stillWanted: false)]),
                [.open(checkAfter: 1.5), .finish(.restored(attempts: 1))], "启动重开: 上屏优先于还该不该开")
    let total = LyricsWindowLaunchRestore.firstDelay + LyricsWindowLaunchRestore.checkDelays.reduce(0, +)
    expectEqual(total <= 15, true, "启动重开: 前后不超过 15 秒(实际 \(total))")
    expectEqual(LyricsWindowLaunchRestore.firstDelay, 0.5, "启动重开: 首开等 0.5 秒,同引导")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let actions = source("lyrimuse/MenuBar/MenuBarSceneActions.swift")
    let restorer = source("lyrimuse/UI/LyricsWindowLaunchRestorer.swift")
    let window = source("lyrimuse/UI/LyricsWindowView.swift")
    expectEqual(sourceHas(actions, "let plan = LaunchWindowPlan(silentLaunch: settings.silentLaunch,\n"
                            + "                                            hasCompletedOnboarding: settings.hasCompletedOnboarding,\n"
                            + "                                            lyricsWindowWasOpen: LyricsWindowSession.shouldReopenAtLaunch)\n"
                            + "                if plan.reopensLyricsWindow {\n"
                            + "                    // 上次是迷你就直接开面板(不开场景,07 章决策 133)。\n"
                            + "                    LyricsWindowLaunchRestorer.start {\n"
                            + "                        if UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) {\n"
                            + "                            LyricsMiniPanelHost.show(atLaunch: true)\n"
                            + "                        } else {\n"
                            + "                            LyricsWindowSession.markRestoringAtLaunch()\n"
                            + "                            openWindowAction(id: \"lyrics-window\")\n"
                            + "                        }\n"
                            + "                    }\n"
                            + "                } else {\n"
                            + "                    if plan.forgetsOpenLyricsWindow { LyricsWindowSession.forgetOpen() }\n"
                            + "                    LyricsWindowLaunchRestorer.skip()\n"
                            + "                }\n"
                            + "                if plan.showsOnboarding {"),
                true, "启动重开: 照 LaunchWindowPlan 办(引导走完、上次开着、没开静默启动才重开;静默启动时把「开着」记成没开),开窗走不激活 App 的那条(决策 123)")
    expectEqual(sourceBytes(actions, contain: "if !settings.hasCompletedOnboarding {"), false,
                "启动时开窗: 引导也照 LaunchWindowPlan 判,不另写一份条件")
    expectEqual(sourceBytes(window, contain: "static func forgetOpen() { LyricsWindowOpenRecord.forget(.standard) }"), true,
                "静默启动: 没重开时把「开着」记成没开")
    let delegate = source("lyrimuse/AppDelegate.swift")
    expectEqual(sourceHas(sourceBody("func applicationWillFinishLaunching(", in: delegate),
                          "terminateOlderInstances()\n        // 上次开着的歌词窗口是隐身开的就记成没开,要赶在启动重开、深链读「开着」之前。\n        LyricsWindowSession.settleAtLaunch()"),
                true, "隐身开窗: 启动时最早一拍就把隐身开的那扇记成没开(早于启动重开和深链)")
    expectEqual(sourceHas(sourceBody("@MainActor static func open(scene openScene: () -> Void)", in: window),
                          "if WindowActivation.isInvisible(scene: \"lyrics-window\") {\n            LyricsWindowOpenRecord.noteInvisibleOpen(.standard)\n        } else {\n            LyricsWindowOpenRecord.claim(.standard)\n        }"),
                true, "隐身开窗: 开窗入口隐身时先记原本的形态,正常打开时把隐身开的那扇认作用户的")
    expectEqual(sourceHas(window, "WindowActivation.isInvisible(scene: \"lyrics-window\") || window.map(WindowActivation.isHidden) == true"),
                true, "隐身开窗: 记开着时,隐身那一小段要开歌词窗口、或那扇正被压着,都算隐身开的")
    let settingsView = source("lyrimuse/SettingsView.swift")
    expectEqual(sourceHas(delegate, "_ = SparkleUpdaterManager.shared\n"
                            + "        // 放到下一拍:启动流程里排在这之后的窗口(SwiftUI 默认开的设置窗口)也还算启动阶段。\n"
                            + "        DispatchQueue.main.async { LaunchPhase.finish() }\n    }"),
                true, "静默启动: applicationDidFinishLaunching 末尾的下一拍才算启动流程走完")
    expectEqual(sourceHas(actions, "static func presentSettings(fallback: () -> Void) {\n        LaunchPhase.settingsRequested = true\n"),
                true, "静默启动: 菜单、快捷键、深链要设置窗口时记一笔,那扇不关")
    let sceneRoot = source("lyrimuse/Settings/SettingsSceneRoot.swift")
    expectEqual(sourceHas(sceneRoot, "private let styleKeeper = WindowStyleMaskKeeper(required: [.resizable, .miniaturizable])")
                && sourceHas(sceneRoot, "guard let window else { return }\n"
                             + "styleKeeper.attach(to: window)\n"
                             + "guard LaunchWindowPlan.dropsSettingsWindow("),
                true, "启动时开窗: 空壳一挂进窗口就补上可调大小,SwiftUI 随后按存档摆窗口时连尺寸一起还原;"
                    + "不补的话只还原位置、尺寸按空壳的理想尺寸来,挂上真内容再关窗就把用户的设置窗口尺寸写成它(14 章决策 345)")
    expectEqual(sourceHas(sceneRoot, "guard LaunchWindowPlan.dropsSettingsWindow(launching: LaunchPhase.isLaunching,\n"
                            + "requested: LaunchPhase.settingsRequested) else { return }\n"
                            + "// 先透明、下一拍再关,不闪一下;关完把透明度还原,Settings 场景下次开设置还用这扇窗(14 章决策 62)。\n"
                            + "// 关窗期间不许有窗口动画:开 / 关动画结束时会把透明度还原成动画开始时的 0,盖掉这里设回的 1,\n"
                            + "// 之后再开设置复用的就是一扇看不见的窗(14 章决策 141)。\n"
                            + "let animation = window.animationBehavior\n"
                            + "window.animationBehavior = .none\n"
                            + "window.alphaValue = 0\n"
                            + "DispatchQueue.main.async {\n"
                            + "window.close()\n"
                            + "window.alphaValue = 1\n"
                            + "window.animationBehavior = animation\n"),
                true, "启动时开窗: SwiftUI 默认开的设置窗口先透明、下一拍关掉,关完还原透明度;期间关掉窗口动画,"
                    + "不然动画结束时透明度被还原成 0,再开设置是一扇看不见的窗(14 章决策 141)")
    expectEqual(sourceBytes(settingsView, contain: "LaunchWindowPlan.dropsSettingsWindow"), false,
                "启动时开窗: 关窗只在空壳上做,真内容挂上时已经不在「启动中、没人要过」")
    expectEqual(sourceHas(source("lyrimuse/App.swift"), "Settings {\n            SettingsSceneRoot()\n        }"), true,
                "启动时开窗: Settings 场景的根是 SettingsSceneRoot,启动时那扇只挂空壳(14 章决策 345)")
    expectEqual(sourceHas(sceneRoot, "if gate.isMounted {\n            SettingsView()\n        } else {\n            SettingsLaunchShell()\n        }"),
                true, "启动时开窗: 没挂真内容时是空壳,挂上之后才是 SettingsView")
    expectEqual(sourceHas(actions, "LaunchPhase.settingsRequested = true\n        SettingsContentGate.shared.mount()\n"
                            + "        ClosedWindowContent.finishPendingReshows()"),
                true, "启动时开窗: 菜单、快捷键、深链开设置之前先挂真内容,开窗第一帧就是它")
    expectEqual(sourceHas(sceneRoot, "// 不经 presentSettings 的入口(引导里的 openSettings、用户直接按主菜单「设置…」)开出这扇窗时当场换成真内容。\n"
                            + "if !LaunchWindowPlan.dropsSettingsWindow(launching: LaunchPhase.isLaunching,\n"
                            + "requested: LaunchPhase.settingsRequested) {\n"
                            + "SettingsContentGate.shared.mount()"),
                true, "启动时开窗: 不经 presentSettings 开出来的设置窗口,空壳一露面就换成真内容")
    expectEqual(sourceHas(sceneRoot, "Color.clear\n"
                            + ".settingsWindowFrame(sidebarWidth: SettingsView.fittedSidebarWidth())\n"
                            + ".navigationTitle(L10n.t(\"设置\"))")
                && sourceHas(settingsView, ".settingsWindowFrame(sidebarWidth: sidebarWidth)")
                && sourceHas(settingsView, "private var sidebarWidth: CGFloat { Self.fittedSidebarWidth() }"),
                true, "启动时开窗: 空壳跟真内容用同一处尺寸上下限、同样的侧栏宽度和标题,窗口尺寸存档不被空壳改掉")
    let settings = source("lyrimuse/Settings/AppSettings.swift")
    expectEqual(sourceHas(settings, "defaults.set(silentLaunch, forKey: Keys.silentLaunch)\n"
                            + "            // 打开时顺带关掉「在 Dock 中显示」,只留菜单栏图标;之后用户再把 Dock 打开不拦(14 章决策 62)。\n"
                            + "            if silentLaunch, !oldValue { showInDock = false }"),
                true, "静默启动: 打开时顺带关掉「在 Dock 中显示」")
    expectEqual(sourceBytes(delegate, contain: "applicationShouldOpenUntitledFile"), false,
                "静默启动: 不靠 applicationShouldOpenUntitledFile(SwiftUI 不经过 App 委托问它)")
    expectEqual(sourceBytes(restorer, contain: "openLyricsWindow"), false, "启动重开: 重试也不走先激活 App 的 openLyricsWindow")
    expectEqual(sourceHas(restorer, "if let window = LyricsWindowSession.window {\n            window.orderFrontRegardless()\n        } else {\n            openWindow()\n        }"),
                true, "启动重开: 窗口建出来了只是没上屏就直接摆到最前,没建出来才再开")
    expectEqual(sourceBytes(restorer, contain: "|| (LyricsWindowSession.window.map { $0.isVisible || $0.isMiniaturized } ?? false),")
                && sourceBytes(restorer, contain: "stillWanted: LyricsWindowSession.shouldReopenAtLaunch && !AppExit.isTerminating)"),
                true, "启动重开: 核对用登记的窗口(最小化也算),还该不该开读「开着」那个键和退出标记")
    expectEqual(sourceHas(window, "        self.window = window\n        LyricsWindowSession.window = window\n"), true,
                "启动重开: 控制器 attach 新窗口时登记")
    for line in ["launch restore: lyrics window on screen attempts=", "launch restore: lyrics window not on screen, retrying attempt=",
                 "launch restore: lyrics window still not on screen, giving up attempts=", "launch restore: stopped, window closed"] {
        expectEqual(sourceBytes(restorer, contain: line), true, "启动重开: 日志里有「\(line)」")
    }
    // reopen 日志记发送方:读 keySenderPIDAttr 再查进程路径;keyAddressAttr 是目标地址,取不出发送方(07 章决策 157)。
    expectEqual(sourceBytes(delegate, contain: "event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value")
                    && sourceBytes(delegate, contain: "proc_pidpath(pid, &buffer, UInt32(buffer.count))")
                    && sourceBytes(delegate, contain: "from=\\(Self.reopenSender(), privacy: .public)"), true,
                "reopen 日志: 发送方按 pid 读、再查进程路径")
    expectEqual(sourceBytes(delegate, contain: "AEKeyword(keyAddressAttr)"), false, "reopen 日志: 不拿目标地址当发送方")
    expectEqual(sourceHas(sourceBody("func applicationShouldHandleReopen(", in: delegate),
                          "if LyricsWindowLaunchRestorer.takeReopen({ [weak self] in self?.handleReopen() }) { return false }\n        handleReopen()\n        return false"),
                true, "启动 reopen: 过了通知抑制先问启动重开,接走了就不走激活 App 的开窗路(07 章决策 227)")
    expectEqual(sourceHas(restorer, "_ = reopenGate.planned(restoring: true)\n        heldReopen = nil")
                    && sourceHas(restorer, "case .finish(let outcome):\n            reopenGate.restoreFinished()"), true,
                "启动 reopen: 开始重开时登记计划,重开结束时放开")
    // 有窗口开着时点 Dock 只带回来:只有计数器说开着、却一扇都没找到时才退回开歌词窗口(07 章决策 240)。
    let handleReopen = sourceBody("private func handleReopen()", in: delegate)
    expectEqual(sourceHas(handleReopen, "let r = AuxiliaryWindowActivation.bringOpenWindowsForward()\n"
                            + "            reopenLogger.notice(")
                    && sourceHas(handleReopen, "guard r.foundNone else { return }"), true,
                "Dock reopen: 有窗口开着时带回来就返回,只有一扇都没找到才往下开歌词窗口")
    expectEqual(sourceBytes(handleReopen, contain: "alreadyFront &&")
                    || sourceBytes(handleReopen, contain: "nothing to bring forward")
                    || sourceBytes(delegate, contain: "wasAlreadyActiveBeforeReopen"), false,
                "Dock reopen: 窗口本来就在最前面(这一下什么都没变)也不落回开歌词窗口")
}
