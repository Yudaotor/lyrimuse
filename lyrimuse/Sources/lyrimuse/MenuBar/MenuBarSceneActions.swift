import AppKit
import LyrimuseCore
import SwiftUI

// `openSettings()` / `openWindow(id:)` 这两个"打开某扇 SwiftUI 窗口"的能力,只能从一个
// **挂载着的 SwiftUI 视图**里拿到(它们是 @Environment action)。
//
// 之前这个挂载点是 MenuBarExtra 的 label(MenuBarLabel.onAppear)——它是整个
// App 生命周期里唯一确定"只挂载一次且一直在"的视图。换成自建 NSStatusItem 之后 label
// 没了,而设置/歌词管理/歌词窗口/引导这四扇窗仍然是 SwiftUI 的 Settings/Window(id:) 场景
// (**故意不改**:Settings 场景顺带给了"Lyrimuse ▸ 设置… ⌘,"那个主菜单项,自己用
// NSWindow 重搭会把它弄丢,而且 Window(id:) 的位置/尺寸存档也是白拿的)。
//
// 所以需要一个新的挂载点。这里的做法:建一扇**永远不显示**的 1×1 窗口,里面挂一个空的
// SwiftUI 视图,专门用来把这几个环境 action 捕获进 AppActions。
//
// "场景树之外的 NSHostingView 里,openWindow 还灵不灵" 这件事是**实测**过的,不是
// 想当然(探针):窗口从头到尾没有 orderFront、isVisible 一直是 false,
// 视图的 onAppear 照常触发,openWindow(id:) 也确实把目标窗口开了出来。
//
// 窗口不显示这一点很要紧:它一旦算"可见",AppDelegate.applicationShouldHandleReopen 收到的
// hasVisibleWindows 就会恒为 true,点 Dock 图标再也打不开设置窗口。
@MainActor
enum MenuBarSceneActions {
    private static var anchorWindow: NSWindow?

    /// 主菜单「Lyrimuse ▸ 设置…」那一条(SwiftUI 见到 Settings 场景自动装上去的)。
    ///
    /// 为什么打开设置窗口非得绕这一圈,不能跟另外三扇窗一样直接用环境 action:
    /// 实测坐实,`openWindow(id)` 从场景树外的锚点视图里调**有效**,而
    /// `openSettings()` 在同样的位置是个**静默空操作** —— 而且它的失败方式很有欺骗性:
    /// 设置窗口**已经开着**时它能把窗口带到前台(看起来一切正常),只有窗口被关掉之后
    /// 才暴露"再也开不回来"。当时差点因此误判成"没问题"。
    /// `NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)` 那个
    /// 老写法同样不行:它返回 true(确实有响应者接下了),但窗口照样没出来。
    /// 唯一实测有效的是**直接触发主菜单里 SwiftUI 自己那一条** —— 它的 target 才是真正
    /// 会创建窗口的那个对象。
    ///
    /// 按 ⌘, 认这一项,不按标题(会随语言变)、也不按 selector 名(showSettingsWindow: 是
    /// 私有的,而且 macOS 13 上还叫 showPreferencesWindow:)。
    ///
    /// 主菜单在 .accessory 策略(没有 Dock 图标、菜单栏上看不到它)下**依然存在**,这一条
    /// 也照样找得到 —— 探针在两种策略下各验过一遍。
    private static func mainMenuSettingsItem() -> NSMenuItem? {
        guard let mainMenu = NSApp.mainMenu else { return nil }
        for top in mainMenu.items {
            guard let submenu = top.submenu else { continue }
            if let hit = submenu.items.first(where: isSettingsItem) {
                return hit
            }
        }
        return nil
    }

    /// 主菜单「设置…」那一项:认 ⌘,(见 mainMenuSettingsItem)。`WindowActivation` 按它认用户从主菜单打开设置。
    static func isSettingsItem(_ item: NSMenuItem) -> Bool {
        item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command
    }

    /// 打开设置窗口。见 mainMenuSettingsItem 上那段说明。
    static func presentSettings(fallback: () -> Void) {
        LaunchPhase.settingsRequested = true
        ClosedWindowContent.finishPendingReshows()
        // 后台开窗时设置窗口已经开着就只摆到最前:菜单项那条路对它 makeKeyAndOrderFront,会把 App 切到前台。
        WindowActivation.prepareOpen("settings")
        if WindowActivation.surfaceIfOnScreen("settings") { return }
        WindowActivation.activateApp()
        OpenWindowsObserver.expect("settings")
        if let item = mainMenuSettingsItem(), let action = item.action,
           NSApp.sendAction(action, to: item.target, from: item) {
            WindowActivation.hideNewWindows()
            return
        }
        // 找不到那一项(SwiftUI 换了主菜单的搭法?)就退回环境 action —— 它至少能把已经
        // 开着的设置窗口带到前台,聊胜于无。
        fallback()
    }

    /// AppDelegate 启动时调一次。
    static func install() {
        guard anchorWindow == nil else { return }
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1, height: 1),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SceneActionRegistrar())
        // 不让 SwiftUI 按内容改这扇 1×1 的锚点窗口。
        host.sizingOptions = []
        window.contentView = host
        // 下面几行都是"让它彻底消失在系统的各种窗口清单里":不进 Cmd-Tab/调度中心的
        // 循环、不进「窗口」菜单、不吃鼠标事件、关掉也不释放(这扇窗要活到进程结束)。
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.ignoresCycle, .stationary]
        window.isReleasedWhenClosed = false
        // 刻意**不调** orderFront/setIsVisible(true)。
        anchorWindow = window
    }
}

/// 空视图,只干两件事:把环境 action 存进 AppActions;首次启动时把引导向导拉起来。
private struct SceneActionRegistrar: View {
    // 不整对象订阅 AppSettings:这里只在 onAppear 读一次 hasCompletedOnboarding,订了的话任何一次设置写入
    // (拖滑杆时每个鼠标事件一次)都让这块隐形视图的 body 白算一遍。
    private var settings: AppSettings { AppSettings.shared }
    @Environment(\.openSettings) private var openSettingsAction
    @Environment(\.openWindow) private var openWindowAction

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear {
                // accessory 策略(没有 Dock 图标)下,不先手动激活 App,openSettings()/
                // openWindow(id:) 都会静默没反应 —— 所以激活这一步包进闭包里,让所有
                // 调用方(菜单、全局快捷键、AppDelegate 的 Dock 点击回调)都免费拿到。
                // 启动时重开歌词窗口是例外:不走这些闭包、不激活 App,窗口由 attach 摆到最前(07 章决策 123)。
                AppActions.shared.openSettings = {
                    MenuBarSceneActions.presentSettings { openSettingsAction() }
                }
                // 开场景窗一律走 WindowActivation.openScene:深链带 background=1 时不激活 App,窗口已开着就不再 openWindow,
                // 窗口建好后摆到最前不当 key。
                AppActions.shared.openLyricsManager = {
                    WindowActivation.openScene("lyrics-manager") { openWindowAction(id: "lyrics-manager") }
                }
                // 迷你是面板、完整是场景,按要的形态开(07 章决策 133);面板不激活 App。
                AppActions.shared.openLyricsWindow = {
                    LyricsWindowSession.open {
                        WindowActivation.openScene("lyrics-window") { openWindowAction(id: "lyrics-window") }
                    }
                }
                AppActions.shared.openLyricsWindowScene = {
                    WindowActivation.openScene("lyrics-window") { openWindowAction(id: "lyrics-window") }
                }
                AppActions.shared.presentLyricsSearchWindow = {
                    WindowActivation.openScene("lyrics-quick-search") { openWindowAction(id: "lyrics-quick-search") }
                    // 窗口已经开着(没被真关掉)时,上面这行只是把它带到前台,不会让
                    // LyricsQuickSearchWindow 的 .task 重跑——靠这一下 send 补上"点一次
                    // 就该看到当前这首歌"这个诉求,见 AppActions.quickSearchRefreshRequests
                    // 的注释。
                    AppActions.shared.quickSearchRefreshRequests.send()
                }
                AppActions.shared.presentLyricShareWindow = {
                    WindowActivation.openScene("lyrics-share") { openWindowAction(id: "lyrics-share") }
                    AppActions.shared.lyricShareRefreshRequests.send()
                }
                AppActions.shared.openWhatsNew = {
                    if let page = WhatsNew.releasePage(version: SparkleUpdaterManager.appVersionString) {
                        ExternalOpener.open(page)
                        return
                    }
                    WindowActivation.openScene(WhatsNewWindow.sceneID) { openWindowAction(id: WhatsNewWindow.sceneID) }
                }
                AppActions.shared.openOnboarding = {
                    WindowActivation.openScene("onboarding") { openWindowAction(id: "onboarding") }
                }
                // 首次启动的完整引导向导——放在这里而不是 AppDelegate.
                // applicationDidFinishLaunching 里直接调用,是因为 openWindow(id:) 这个
                // SwiftUI 环境 action 只有在某个 View 的挂载点才能拿到;AppDelegate 那个
                // 时机早于这扇锚点窗口真正挂载,这时候调用会静默没反应。
                //
                // 坑:直接在这个 onAppear 里同步调 NSApp.activate + openWindow 完全不生效——
                // 这一刻是启动过程里最早的时间点之一,系统还没走完 accessory 策略 App
                // 真正"启动完成"的流程,两个调用本身不报错,但窗口要么没建出来、要么建出来
                // 立刻被吞掉,肉眼看不到。"设置…"/"歌词管理…"这两个菜单项没踩到这个坑,
                // 是因为它们永远是用户手动点出来的、那时候 App 早已完全启动稳定。加一个
                // 不长的延迟,让启动流程先跑完再发起,就能稳定弹出来。
                // 启动时开哪些窗口照 LaunchWindowPlan 办:引导没走完弹引导;上次退出时歌词窗口开着、没开静默启动,
                // 就照原样再开出来(迷你与否由窗口自己接着,见 LyricsWindowSession);静默启动时一扇都不开(14 章决策 62)。
                // 歌词窗口:同一个启动时序坑,首开同样等 0.5 秒;开了核对窗口上没上屏,没上屏再开(07 章决策 124)。
                // 不走 openLyricsWindow:那条先激活 App,装机 / 重启时会把键盘焦点从用户正在用的 App 抢过来。
                // 窗口由 attach 取走标记后 orderFrontRegardless 摆出来(07 章决策 123)。
                let plan = LaunchWindowPlan(silentLaunch: settings.silentLaunch,
                                            hasCompletedOnboarding: settings.hasCompletedOnboarding,
                                            lyricsWindowWasOpen: LyricsWindowSession.shouldReopenAtLaunch)
                if plan.reopensLyricsWindow {
                    // 上次是迷你就直接开面板(不开场景,07 章决策 133)。
                    LyricsWindowLaunchRestorer.start {
                        if UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) {
                            LyricsMiniPanelHost.show(atLaunch: true)
                        } else {
                            LyricsWindowSession.markRestoringAtLaunch()
                            openWindowAction(id: "lyrics-window")
                        }
                    }
                } else {
                    if plan.forgetsOpenLyricsWindow { LyricsWindowSession.forgetOpen() }
                    LyricsWindowLaunchRestorer.skip()
                }
                if plan.showsOnboarding {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        // 换电脑这条路先走一步:iCloud 里已经有配置就先问要不要导入,导入了
                        // 就重启(引导在重启之后照样走,理由见 ICloudConfigImportPrompt);
                        // 没有/跳过/还没下载好就原样走引导。
                        ICloudConfigImportPrompt.offerIfNeeded {
                            AppActions.shared.openOnboarding?()
                        }
                    }
                }
            }
    }
}
