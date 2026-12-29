import AppKit

/// 开窗时激活不激活 App。各开窗入口(设置、歌词管理、歌词窗口、搜索歌词小窗、引导)一律走 `activateApp()`,
/// 不直接调 `NSApp.activate`。
///
/// 深链带 `background=1` 时(本机验证用,见 14 章决策 98):接下来一小段时间里不激活 App,
/// 窗口建好后 `orderFrontRegardless()` 摆到最前、不当 key —— 用户正在别的 App 里打字,键盘焦点不被抢走。做法同启动时
/// 重开歌词窗口(07 章决策 123):accessory 策略下 `openWindow` 不激活也会把窗口建出来,只是不会自己到前台。
///
/// 深链带 `invisible=1` 时在后台开窗之外,把这次开出来的窗口压到墙纸后面(`invisibleLevel`):用户屏幕上看不见,
/// `screencapture -l <窗口号>` 照样截得到;窗口里弹出的气泡(NSPopover)是它的子窗口,AppKit 自动跟着同一层级。
/// 压下去的窗口关掉、或之后被正常打开时还回原层级。见 14 章决策 218。
@MainActor
enum WindowActivation {
    private static var backgroundUntil: Date?
    private static var invisibleUntil: Date?
    /// 这次隐身开窗要开的场景(`DeepLinkRouter.sceneIDs`,「歌词窗口 › 搜索」连带歌词窗口);期间新冒出来的窗口记在它认的那个场景名下,
    /// 迷你歌词面板认作歌词窗口。
    private static var invisibleScenes: Set<String> = []
    /// 隐身开窗开始前就在屏上的窗口:不压,用户正看着的不能被收走。
    private static var visibleBeforeInvisible: Set<ObjectIdentifier> = []
    private static var hidden: [ObjectIdentifier: HiddenWindow] = [:]
    /// App 正被切到前台(`willBecomeActive` 起,到 `didBecomeActive` 的下一拍止)。AppKit 在这一段里把 App 记着的 key 窗口重新当 key:
    /// 隐身开窗时 App 不在前台,开窗入口对那扇 `makeKeyAndOrderFront` 只被记下,之后不管因为什么切到前台(点 Dock、⌘Tab、
    /// 点灵动岛封面这类自己激活的按钮)都会轮到它。这一下不是用户打开它,压着的窗口不还原。见 14 章决策 313。
    private static var isActivating = false
    private static var activationObservers: [NSObjectProtocol] = []
    private static var menuActionObserver: NSObjectProtocol?
    /// 自己管开收、收起只 orderOut、下次现建的隐身窗口(菜单栏面板和编辑时旁边的「可添加」):上屏前压下,收起时 `releaseOwned`。
    /// 不进 `hidden`:那一套靠 willClose 和正常打开同一场景还原层级,这两扇收起就丢,不用还原。
    private static var ownedHidden: Set<ObjectIdentifier> = []

    private struct HiddenWindow {
        weak var window: NSWindow?
        /// 压下去之前、或压着期间别处想设的层级,还回去时用。
        var level: NSWindow.Level
        let scene: String
        var observers: [NSObjectProtocol]
    }

    /// 歌词窗口进 / 出迷你时由切换那一头管层级的窗口(变形动画压在墙纸后面的目标窗口、交接里要关掉的源面板),值里是这期间
    /// 别处想设的层级。`setLevel` 和隐身窗口的还原碰到它们只记下、不当场改:切换没走完就回到原层级,会在用户屏幕上露一下。
    /// 见 07 章决策 215。
    private static var transitionHolds: [ObjectIdentifier: TransitionHold] = [:]

    private struct TransitionHold {
        var wanted: NSWindow.Level?
    }

    /// 桌面层往下两层,压在墙纸窗口(桌面层下一层)后面:坐标在屏幕内、照常画,被不透明的墙纸整片盖住。别写成桌面层减一:
    /// 那是墙纸自己的层级,同层里后摆上来的窗口排在墙纸前面,桌面露出来的地方用户看得见。挪到屏幕外截图会报 `could not create image`。
    /// 歌词窗口变形动画藏真窗口也用这一层(`LyricsWindowFormMorph.hiddenLevel`);别处要把窗口藏到用户看不见的地方同样引用它,不另写桌面层的算式。
    static let invisibleLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)

    /// 「后台开窗」那一小段:开窗入口里的激活被跳过。足够覆盖开窗入口里的异步一拍,又不至于让之后用户自己点的开窗也不激活。
    private static let backgroundWindow: TimeInterval = 2

    static var isBackground: Bool {
        guard let until = backgroundUntil else { return false }
        return Date() < until
    }

    static var isInvisible: Bool {
        guard let until = invisibleUntil else { return false }
        return Date() < until
    }

    /// 隐身开窗那一小段里、而且这次要开 `scene`。
    static func isInvisible(scene: String) -> Bool {
        isInvisible && invisibleScenes.contains(scene)
    }

    static func beginBackground() {
        backgroundUntil = Date().addingTimeInterval(backgroundWindow)
    }

    /// 隐身开窗(隐含后台开窗)。`scenes` 是这次要开的场景 id,不开窗的链接传空集。
    static func beginInvisible(scenes: Set<String>) {
        beginBackground()
        invisibleUntil = backgroundUntil
        invisibleScenes = scenes
        visibleBeforeInvisible = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
    }

    /// 这次隐身开窗不再管 `scene`:同步开完、自己压下的面板,深链处理完就调,之后两秒内不带 invisible 的请求照常开收。
    /// 见 14 章决策 262。
    static func endInvisible(scene: String) {
        invisibleScenes.remove(scene)
    }

    static func activateApp() {
        guard !isBackground else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 开一扇 SwiftUI 场景窗(歌词管理、歌词窗口、搜索歌词小窗、分享、本次更新、引导;设置走 `presentSettings`)。
    /// 后台开窗时那扇窗已经在屏上就只摆到最前、不调 `open`:`openWindow` 对开着的窗口 `makeKeyAndOrderFront`,
    /// 处理深链的那一拍里这一下会让窗口服务器把 App 切到前台,不经过 `NSApp.activate`(见 14 章决策 197)。
    static func openScene(_ identifier: String, open: () -> Void) {
        ClosedWindowContent.finishPendingReshows()
        // 迷你展开成完整尺寸的变形动画一上屏就截这扇窗,那时得是真内容(07 章决策 269)。
        if identifier == "lyrics-window" { LyricsWindowSession.sceneContent?.restoreBeforeOpening() }
        OpenWindowsObserver.expect(identifier)
        prepareOpen(identifier)
        if surfaceIfOnScreen(identifier) { return }
        activateApp()
        open()
        hideNewWindows()
    }

    /// 开窗入口在真正开窗之前调。隐身开窗:SwiftUI 留着的那扇(关掉后没销毁)先压下去再上屏,不在原层级闪一下。
    /// 正常开窗:这扇之前被隐身压下去的话还回原层级,用户自己打开的窗口得看得见。
    static func prepareOpen(_ identifier: String) {
        if isInvisible {
            if let reused = window(matching: identifier, visibleOnly: false), !reused.isVisible { hide(reused, scene: identifier) }
        } else {
            reveal(scene: identifier)
        }
    }

    /// 后台开窗、且 `identifier` 那扇窗已经在屏上:`orderFrontRegardless()` 摆到最前(不当 key),返回 true。
    /// 隐身开窗时那扇窗本来就在用户屏幕上(不是隐身压下去的)就原样不动,也返回 true:不把用户正看着的窗口收走。
    /// 别的情况什么都不做、返回 false,由调用方照常开窗。
    static func surfaceIfOnScreen(_ identifier: String) -> Bool {
        guard isBackground, let window = window(matching: identifier, visibleOnly: true) else { return false }
        if isInvisible, !isHidden(window) { return true }
        window.orderFrontRegardless()
        return true
    }

    /// `identifier` 那扇窗在用户屏幕上:可见、不是隐身压下去的。
    static func isShownToUser(_ identifier: String) -> Bool {
        guard let window = window(matching: identifier, visibleOnly: true) else { return false }
        return !isHidden(window)
    }

    /// `identifier` 认 SwiftUI `Window(id:)` 的场景 id(窗口标识里含它)和设置窗口。
    private static func window(matching identifier: String, visibleOnly: Bool) -> NSWindow? {
        NSApp.windows.first {
            $0.identifier?.rawValue.localizedCaseInsensitiveContains(identifier) == true && (!visibleOnly || $0.isVisible)
        }
    }

    /// 后台开窗之后把那扇窗摆到最前(不当 key)。窗口是 SwiftUI 场景现建的,要等一拍,隔 0.25 秒找一次、最多两秒。
    /// 头一次找到的还没上屏就先不摆,等开窗入口自己摆上来:出迷你的变形动画要先把复用的完整那扇压到墙纸后面再上屏,
    /// 抢在它前面 `orderFrontRegardless` 会在原层级露一下(07 章决策 215)。隔一拍还没上屏才自己摆,隐身开窗时先压下去再摆。
    static func surface(identifier: String, attempt: Int = 0) {
        hideNewWindows()
        if let match = window(matching: identifier, visibleOnly: false), match.isVisible || attempt > 0 {
            if !match.isVisible { hideBeforeShowing(match, scene: identifier) }
            if !(isInvisible && match.isVisible && !isHidden(match)) { match.orderFrontRegardless() }
            if match.isVisible { return }
        }
        guard attempt < 8 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { surface(identifier: identifier, attempt: attempt + 1) }
    }

    // MARK: - 隐身压下去的窗口

    static func isHidden(_ window: NSWindow) -> Bool {
        hidden[ObjectIdentifier(window)] != nil || ownedHidden.contains(ObjectIdentifier(window))
    }

    /// 自己管开收的面板上屏前调:压到 `invisibleLevel`,`debug/state` 报 `invisible`。收起时必须 `releaseOwned`。
    static func hideOwned(_ window: NSWindow) {
        ownedHidden.insert(ObjectIdentifier(window))
        window.level = invisibleLevel
    }

    static func releaseOwned(_ window: NSWindow) {
        ownedHidden.remove(ObjectIdentifier(window))
    }

    /// 隐身开窗期间新上屏的、这次要开的场景窗压下去(开始前就在屏上的不动;歌词窗口连迷你面板)。开窗入口开完当场扫一次,
    /// 之后每 1/120 秒再扫,直到这一小段结束:SwiftUI 头一次建场景窗可能晚一拍才上屏。深链处理完不管开没开窗都扫一次
    /// (`DeepLinkRouter`):切迷你这类当场建面板的入口不经过开窗入口。
    /// 只认场景窗:提示浮条这类反复复用、只 orderOut 不 close 的窗口压下去就还不回来了。
    static func hideNewWindows() {
        guard isInvisible, !invisibleScenes.isEmpty else { return }
        for window in NSApp.windows where window.isVisible && !visibleBeforeInvisible.contains(ObjectIdentifier(window)) {
            if let scene = invisibleScene(of: window) { hide(window, scene: scene) }
        }
        guard sweepTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard isInvisible else {
                    sweepTimer?.invalidate()
                    sweepTimer = nil
                    return
                }
                hideNewWindows()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sweepTimer = timer
    }

    private static var sweepTimer: Timer?

    /// 隐身开窗期间新建、还没上屏的面板(迷你歌词面板)上屏前先压下去,不在原层级闪一下。这次没开 `scene` 时什么都不做。
    static func hideBeforeShowing(_ window: NSWindow, scene: String) {
        guard isInvisible, invisibleScenes.contains(scene) else { return }
        hide(window, scene: scene)
    }

    /// `window` 是这次隐身开窗要开的哪个场景;都不是时 nil。
    private static func invisibleScene(of window: NSWindow) -> String? {
        if window is LyricsMiniPanel { return invisibleScenes.contains("lyrics-window") ? "lyrics-window" : nil }
        let identifier = window.identifier?.rawValue ?? ""
        return invisibleScenes.first { identifier.localizedCaseInsensitiveContains($0) }
    }

    private static func hide(_ window: NSWindow, scene: String) {
        let key = ObjectIdentifier(window)
        guard hidden[key] == nil else { return }
        let original = window.level == invisibleLevel ? .normal : window.level
        let center = NotificationCenter.default
        // 压着期间别处改层级(歌词窗口「置顶」、变形动画收尾)当作想要的层级记下,窗口仍留在桌面以下。
        let pin = center.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard window.level != invisibleLevel else { return }
                hidden[key]?.level = window.level
                window.level = invisibleLevel
            }
        }
        let close = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { closeHidden(window, key: key) }
        }
        // 不经 `prepareOpen` 的开窗入口(设置里的「打开歌词管理」、引导里的「打开设置」、主菜单 ⌘,)把压着的窗口当 key 摆出来时
        // 还回原层级:不然用户打开的窗口看不见,键盘输入却落在墙纸后面那扇里。隐身开窗那一小段里、App 切到前台那一下成为 key 的不算。
        // 已经是 key 的窗口再摆出来不发这个通知,主菜单那几条另由 `watchMenuActions` 还原。
        let becameKey = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard !isInvisible, !isActivating else { return }
                restore(key)
            }
        }
        hidden[key] = HiddenWindow(window: window, level: original, scene: scene, observers: [pin, close, becameKey])
        window.level = invisibleLevel
        watchActivation()
        watchMenuActions()
    }

    /// 盯 App 切到前台(`isActivating`)。第一次压窗口时装上,之后一直留着。
    private static func watchActivation() {
        guard activationObservers.isEmpty else { return }
        let center = NotificationCenter.default
        activationObservers = [
            center.addObserver(forName: NSApplication.willBecomeActiveNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { isActivating = true }
            },
            // 下一拍才放:同一拍里晚到的 didBecomeKey 仍算切前台那一下。
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        isActivating = false
                        handKeyAwayFromHidden()
                    }
                }
            },
        ]
    }

    /// 主菜单发出 action 之前还原它要摆出来的压着的窗口:「设置…」(⌘, 或点菜单)还原设置窗口,「窗口」菜单点到的那扇还原它自己。
    /// 不能只靠成为 key 的观察者:切到前台时没有看得见的窗口接走 key,压着的那扇就一直是 key,再对它 `makeKeyAndOrderFront`
    /// 不发 didBecomeKey,窗口留在墙纸后面。开窗入口自己发「设置…」的 action(`presentSettings`)不经 NSMenu,不触发这个通知。
    /// 见 14 章决策 314。第一次压窗口时装上,之后一直留着。
    private static func watchMenuActions() {
        guard menuActionObserver == nil else { return }
        menuActionObserver = NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard !isInvisible, let item = note.userInfo?["MenuItem"] as? NSMenuItem else { return }
                if MenuBarSceneActions.isSettingsItem(item) { reveal(scene: "settings") }
                if let window = item.target as? NSWindow { restore(ObjectIdentifier(window)) }
            }
        }
    }

    /// 切到前台后 key 落在压着的窗口上:交给最前面一扇用户看得见的普通窗口,键盘输入别落进墙纸后面那扇。一扇都没有就不动。
    private static func handKeyAwayFromHidden() {
        guard let keyWindow = NSApp.keyWindow, isHidden(keyWindow) else { return }
        NSApp.orderedWindows.first { $0.isVisible && !isHidden($0) && $0.canBecomeMain }?.makeKey()
    }

    /// 压着的窗口要关了(willClose,窗口还在屏上):这一次关窗不放动画,收下去之后的下一拍才还回原层级。别在 willClose 里当场还层级:
    /// 关窗动画会在原层级放完,用户屏幕上闪一下;锁屏时动画停住,窗口卡在原层级「在屏」。见 14 章决策 227。
    private static func closeHidden(_ window: NSWindow, key: ObjectIdentifier) {
        let behavior = window.animationBehavior
        window.animationBehavior = .none
        DispatchQueue.main.async {
            window.animationBehavior = behavior
            restore(key)
        }
    }

    /// 正常开 `scene` 那扇窗时调:之前隐身压下去、记在它名下的窗口全部还回原层级。
    static func reveal(scene: String) {
        for (key, entry) in hidden where entry.scene == scene || entry.window?.identifier?.rawValue
            .localizedCaseInsensitiveContains(scene) == true {
            restore(key)
        }
    }

    /// 压着期间别处要设层级(歌词窗口「置顶」):压着的窗口只记下、不当场改,免得抬到桌面以上闪一下。形态切换管着的窗口同样只记下。
    static func setLevel(_ level: NSWindow.Level, of window: NSWindow) {
        let key = ObjectIdentifier(window)
        if hidden[key] != nil {
            hidden[key]?.level = level
        } else if transitionHolds[key] != nil {
            transitionHolds[key]?.wanted = level
        } else {
            window.level = level
        }
    }

    /// 隐身压着的窗口压下去之前(或压着期间别处想设)的层级;没压着是 nil。
    static func levelBeforeHiding(_ window: NSWindow) -> NSWindow.Level? {
        hidden[ObjectIdentifier(window)]?.level
    }

    /// 形态切换开始管 `window` 的层级(见 `transitionHolds`)。已经在管就不动。
    static func beginTransitionHold(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        if transitionHolds[key] == nil { transitionHolds[key] = TransitionHold() }
    }

    /// 形态切换不再管 `window`:交回这期间别处想设的层级(没人设过是 nil),窗口层级不动。
    static func endTransitionHold(_ window: NSWindow) -> NSWindow.Level? {
        transitionHolds.removeValue(forKey: ObjectIdentifier(window))?.wanted
    }

    private static func restore(_ key: ObjectIdentifier) {
        guard let entry = hidden.removeValue(forKey: key) else { return }
        entry.observers.forEach(NotificationCenter.default.removeObserver)
        guard let window = entry.window, window.level == invisibleLevel else { return }
        if transitionHolds[key] != nil {
            transitionHolds[key]?.wanted = entry.level
        } else {
            window.level = entry.level
        }
    }
}
