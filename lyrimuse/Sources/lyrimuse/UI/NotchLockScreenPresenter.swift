import AppKit
import Combine
import LyrimuseCore
import os

/// 「锁屏时显示」(`AppSettings.notchShowOnLockScreen`):锁屏期间在灵动岛那块屏上另摆一份灵动岛,窗口在锁屏之上的
/// Space 里(`LockScreenSpace`)。平时那份照旧在锁屏底下,看不见、按 occlusion 停表。
///
/// 锁屏那份按屏幕存、建了就不销毁(挪进那个 Space 的窗口被释放会让 SkyLight 崩),解锁、关掉开关时只藏起来。
/// 不碰 `.shared`(见 `NotchLyricsWindowController` 文件头那条不变量):目标屏用静态的 `targetScreen()` 算。
/// 解锁通知有时比真正解锁晚好几秒,锁屏那份露着时每 0.5 秒查一次会话的锁屏状态,先一步藏起来。见 05 章决策 122。
/// 那次查询是发给 WindowServer 的同步消息,在后台问、回主线程用,上一次没回来不再派(05 章决策 207)。
@MainActor
enum NotchLockScreenPresenter {
    private static var instances: [String: NotchLyricsWindowController] = [:]
    private static var cancellables = Set<AnyCancellable>()
    private static var locked = false
    private static var shownScreenID: String?
    private static var unlockPoll: Timer?
    private static var unlockWatch = LockScreenUnlockWatch()
    private static let sessionReads = SingleFlightBackgroundRead<Bool>()
    /// 挪不进锁屏那层(私有函数没了):这次运行不再试。
    private static var spaceUnavailable = false
    /// `debug/notch-lock-screen`:当作锁着 / 没锁(nil = 跟系统通知)。模拟着的时候露的是 `debugInstance`,不看两个开关。
    private static var debugLocked: Bool?
    /// `debug/notch-lock-screen?session=`:后台照常真问一次会话,交给 `unlockWatch` 的换成这个值(nil = 用读到的)。
    private static var debugSession: Bool?
    /// 模拟锁屏时露的那份。不挪进锁屏那层:那层在没锁的桌面上同样盖在最上面;压在墙纸后面,用户看不见,不挪进去所以拆掉安全。
    private static var debugInstance: (screenID: String, controller: NotchLyricsWindowController)?
    private static let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "notch-lock-screen")

    /// 锁屏那份此刻露着。锁屏时歌词那一拍要不要接着走看它(`AppDelegate.applyScreenHidden`)。
    static var isPresenting: Bool { shownScreenID != nil }

    /// App 启动时调一次。
    static func start() {
        guard cancellables.isEmpty else { return }
        let settings = AppSettings.shared
        // 两个值从参数拿:@Published 在 willSet 时机发布,回读拿到的是旧值。
        settings.$notchShowOnLockScreen
            .combineLatest(settings.$notchOverlayEnabled)
            .dropFirst()
            .sink { enabled, notchEnabled in apply(enabled: enabled && notchEnabled) }
            .store(in: &cancellables)
    }

    /// 锁屏 / 解锁(`AppDelegate` 按系统通知调)。
    static func setLocked(_ isLocked: Bool) {
        guard locked != isLocked else { return }
        locked = isLocked
        reapply()
    }

    static var hasDebugOverride: Bool { debugLocked != nil || debugSession != nil }

    /// `debug/notch-lock-screen`:nil 的那项不动,`.system` 交还给系统。交还锁屏状态时拆掉模拟用的那份。
    static func setDebug(state: LyrimuseDeepLink.LockOverride?, session: LyrimuseDeepLink.LockOverride?) {
        if let session { debugSession = session.locked }
        if let state {
            // 模拟和真实之间切换时露的不是同一份实例:先收起正露着的那份。
            if (state.locked != nil) != (debugLocked != nil) { hideShown() }
            debugLocked = state.locked
            reapply()
            if debugLocked == nil { dropDebugInstance() }
        }
        log.notice("debug notch-lock-screen locked=\(debugLocked.map(String.init) ?? "auto", privacy: .public) session=\(debugSession.map(String.init) ?? "real", privacy: .public)")
    }

    /// `debug/state` 的 `notchLockScreen` 节。
    static var debugState: [String: Any] {
        ["presenting": isPresenting, "shownScreenID": shownScreenID ?? NSNull(), "unlockPolling": unlockPoll != nil,
         "readInFlight": sessionReads.isInFlight, "locked": locked,
         "debugLocked": debugLocked.map { $0 as Any } ?? NSNull(), "debugSession": debugSession.map { $0 as Any } ?? NSNull(),
         "debugWindowNumber": debugInstance?.controller.window?.windowNumber ?? 0,
         "debugWindowHidden": debugInstance?.controller.window.map(WindowActivation.isHidden) ?? false]
    }

    private static func reapply() {
        let settings = AppSettings.shared
        apply(enabled: settings.notchShowOnLockScreen && settings.notchOverlayEnabled)
    }

    private static func apply(enabled: Bool) {
        let wanted = (debugLocked ?? locked) && (enabled || debugLocked != nil) ? targetScreenID() : nil
        guard wanted != shownScreenID else { return }
        if let shownScreenID { shownInstance(shownScreenID)?.syncStateFromSettings(notchEnabled: false) }
        shownScreenID = nil
        if let wanted, let instance = debugLocked != nil ? debugInstance(for: wanted) : instance(for: wanted) {
            instance.syncStateFromSettings(notchEnabled: true)
            shownScreenID = wanted
            log.notice("shown on lock screen")
        } else if wanted == nil {
            log.notice("hidden from lock screen")
        }
        syncUnlockPoll()
    }

    /// 正露着的那份:模拟锁屏时是 `debugInstance`。
    private static func shownInstance(_ screenID: String) -> NotchLyricsWindowController? {
        debugLocked != nil ? debugInstance?.controller : instances[screenID]
    }

    private static func hideShown() {
        if let shownScreenID { shownInstance(shownScreenID)?.syncStateFromSettings(notchEnabled: false) }
        shownScreenID = nil
        syncUnlockPoll()
    }

    /// 模拟锁屏用的那份:上屏前压到墙纸后面,不挪进锁屏那层。
    private static func debugInstance(for screenID: String) -> NotchLyricsWindowController? {
        if let debugInstance, debugInstance.screenID == screenID { return debugInstance.controller }
        dropDebugInstance()
        let instance = NotchLyricsWindowController(pinnedScreenID: screenID, presentsOnLockScreen: true)
        guard let window = instance.window else {
            instance.teardown()
            return nil
        }
        WindowActivation.hideOwned(window)
        debugInstance = (screenID, instance)
        return instance
    }

    private static func dropDebugInstance() {
        guard let debugInstance else { return }
        self.debugInstance = nil
        debugInstance.controller.teardown()
        if let window = debugInstance.controller.window { WindowActivation.releaseOwned(window) }
    }

    private static func targetScreenID() -> String? {
        NotchLyricsWindowController.targetScreen().flatMap(ScreenIdentity.id(of:))
    }

    /// 这块屏的锁屏那份:没有就建一个、挪进锁屏那层;挪不进去(私有函数没了)就拆掉、不显示。
    private static func instance(for screenID: String) -> NotchLyricsWindowController? {
        if let existing = instances[screenID] { return existing }
        guard !spaceUnavailable else { return nil }
        let instance = NotchLyricsWindowController(pinnedScreenID: screenID, presentsOnLockScreen: true)
        guard let window = instance.window, LockScreenSpace.adopt(window) else {
            // 没挪进去的窗口还是普通窗口,拆掉安全。
            instance.teardown()
            spaceUnavailable = true
            log.error("lock screen space unavailable; notch stays hidden while locked")
            return nil
        }
        instances[screenID] = instance
        return instance
    }

    private static func syncUnlockPoll() {
        guard isPresenting else {
            unlockPoll?.invalidate()
            unlockPoll = nil
            sessionReads.invalidate()
            return
        }
        guard unlockPoll == nil else { return }
        unlockWatch = LockScreenUnlockWatch()
        unlockPoll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { pollSession() }
        }
    }

    /// 在后台问一次会话锁没锁,回主线程交给 `unlockWatch`。上一次还没回来就跳过这一拍;轮询停了之后回来的那次作废。
    private static func pollSession() {
        sessionReads.start(priority: .userInitiated, read: { MainThreadThrottle.screenIsLocked() }) { sessionLocked in
            guard unlockPoll != nil, unlockWatch.observe(sessionLocked: debugSession ?? sessionLocked) else { return }
            log.notice("session unlocked before the unlock notification")
            if debugLocked != nil { setDebug(state: .unlocked, session: nil) } else { setLocked(false) }
        }
    }
}
