import Foundation

/// 已下好的更新什么时候自己装好重启、什么时候提醒;周期检查查到还没下的新版本怎么提醒。App 侧(`SparkleUpdaterManager` /
/// `UpdateAutoInstallMonitor`)只收集现状、照这里的判决办。阈值与出处见 15 章决策 137,没下的那种见 15 章决策 139。
///
/// 自己装的条件:「自动下载并安装」开着;没在放歌、而且停了满 `quietAfterPlayback`;没有挡着重启的窗口、没有没存的修改;
/// 再加锁屏、屏保、刚唤醒(`wakeWindow` 以内)、闲置满 `userIdleThreshold` 四种时机之一。
public enum UpdateAutoInstall {
    /// 装的原因。原始值写进日志和 `settings:updateLastInstallTrigger`,遥测读这个。
    public enum Trigger: String, Sendable, CaseIterable {
        case screenLocked = "screen_locked"
        case screenSaver = "screensaver"
        case wake
        case idle
        /// 「软件更新」页的「立即更新 / 立即重启」。
        case manual
    }

    /// 先不装的原因。
    public enum Hold: String, Sendable, CaseIterable {
        /// 「自动下载并安装」关着:只提醒,等用户自己点或退出时装。
        case disabled
        case playing
        /// 停了还没满 `quietAfterPlayback`。
        case recentlyPlayed
        case unsavedEdits
        /// 设置、歌词管理这类重启后回不来的窗口开着,或者菜单栏面板、模态框开着。
        case blockingWindow
        /// 四种时机都没碰上:用户正在用电脑。
        case userActive
    }

    public enum Verdict: Equatable, Sendable {
        case install(Trigger)
        case wait(Hold)
    }

    /// `debug/update-autoinstall?simulate=` 当作碰上了哪一种时机。只改那一项输入,别的照真值判。
    public enum Simulation: String, Sendable, CaseIterable {
        case locked, screensaver, wake, idle
    }

    public struct Conditions: Equatable, Sendable {
        public var autoInstallEnabled: Bool
        public var isPlaying: Bool
        /// 从什么时候起没在放;正在放时为 nil。
        public var notPlayingSince: Date?
        public var screenLocked: Bool
        public var screenSaverRunning: Bool
        /// 最近一次系统从睡眠唤醒的时刻。
        public var lastWake: Date?
        /// 距上一次键盘 / 鼠标输入的秒数。
        public var userIdleSeconds: TimeInterval
        public var blockingWindowOpen: Bool
        public var unsavedEdits: Bool

        public init(autoInstallEnabled: Bool, isPlaying: Bool, notPlayingSince: Date?, screenLocked: Bool,
                    screenSaverRunning: Bool, lastWake: Date?, userIdleSeconds: TimeInterval,
                    blockingWindowOpen: Bool, unsavedEdits: Bool) {
            self.autoInstallEnabled = autoInstallEnabled
            self.isPlaying = isPlaying
            self.notPlayingSince = notPlayingSince
            self.screenLocked = screenLocked
            self.screenSaverRunning = screenSaverRunning
            self.lastWake = lastWake
            self.userIdleSeconds = userIdleSeconds
            self.blockingWindowOpen = blockingWindowOpen
            self.unsavedEdits = unsavedEdits
        }

        public func simulating(_ simulation: Simulation?, now: Date) -> Conditions {
            guard let simulation else { return self }
            var copy = self
            switch simulation {
            case .locked: copy.screenLocked = true
            case .screensaver: copy.screenSaverRunning = true
            case .wake: copy.lastWake = now
            case .idle: copy.userIdleSeconds = max(copy.userIdleSeconds, UpdateAutoInstall.userIdleThreshold)
            }
            return copy
        }
    }

    /// 停播多久才算没在放。
    public static let quietAfterPlayback: TimeInterval = 10 * 60
    /// 没有键盘鼠标输入多久算闲置。
    public static let userIdleThreshold: TimeInterval = 10 * 60
    /// 唤醒之后多久以内算「刚唤醒」。
    public static let wakeWindow: TimeInterval = 2 * 60
    /// 下好之后放多久还没装,菜单栏图标加圆点、发一条通知。
    public static let reminderDelay: TimeInterval = 24 * 60 * 60

    public static func verdict(_ c: Conditions, now: Date) -> Verdict {
        guard c.autoInstallEnabled else { return .wait(.disabled) }
        if c.isPlaying { return .wait(.playing) }
        guard let since = c.notPlayingSince, now.timeIntervalSince(since) >= quietAfterPlayback else {
            return .wait(.recentlyPlayed)
        }
        if c.unsavedEdits { return .wait(.unsavedEdits) }
        if c.blockingWindowOpen { return .wait(.blockingWindow) }
        if c.screenLocked { return .install(.screenLocked) }
        if c.screenSaverRunning { return .install(.screenSaver) }
        if let wake = c.lastWake {
            let elapsed = now.timeIntervalSince(wake)
            if elapsed >= 0, elapsed <= wakeWindow { return .install(.wake) }
        }
        if c.userIdleSeconds >= userIdleThreshold { return .install(.idle) }
        return .wait(.userActive)
    }

    /// 重启后回不来的窗口的场景 id 前缀:设置、歌词管理、搜索歌词、分享歌词、欢迎引导。歌词窗口不在里面,
    /// 重启后按上次开着的样子恢复;「本次更新」卡片退出再开同样不留。
    public static let blockingWindowPrefixes = [
        "com_apple_SwiftUI_Settings_window", "lyrics-manager", "lyrics-quick-search", "lyrics-share", "onboarding",
    ]

    /// 开着的窗口(`NSWindow.identifier`)、菜单栏面板、模态框里有没有挡着重启的。
    public static func blocksRestart(windowIdentifiers: [String], panelOpen: Bool, modalOpen: Bool) -> Bool {
        if panelOpen || modalOpen { return true }
        return windowIdentifiers.contains { id in blockingWindowPrefixes.contains { id.hasPrefix($0) } }
    }

    /// 同一版再次待装(重启后 Sparkle 又交来一次)沿用最早那次的时刻;换了版本从现在算。
    public static func pendingSince(version: String, storedVersion: String?, storedSince: Date?, now: Date) -> Date {
        if storedVersion == version, let storedSince, storedSince <= now { return storedSince }
        return now
    }

    /// 菜单栏图标该不该带圆点。
    public static func reminderDue(pendingSince: Date?, now: Date) -> Bool {
        guard let pendingSince else { return false }
        return now.timeIntervalSince(pendingSince) >= reminderDelay
    }

    /// 该不该发那条通知:到了提醒的时候,而且这一版还没发过。
    public static func shouldNotify(version: String, pendingSince: Date?, notifiedVersion: String?, now: Date) -> Bool {
        reminderDue(pendingSince: pendingSince, now: now) && notifiedVersion != version
    }

    /// 周期检查查到一版新版本时怎么提醒。
    public enum AvailableNotice: String, Sendable, CaseIterable {
        /// 不提醒:已经下好的走上面那套;「自动下载并安装」开着的由 Sparkle 自己下,下好后同样走上面那套。
        case none
        /// 菜单栏图标加圆点;这一版告诉过用户了,不再发通知。
        case dot
        /// 圆点加一条通知。
        case dotAndNotify
    }

    /// 启动时撤不撤「有新版本 X」那条通知:告诉过用户的那版(`notifiedVersion`)已经不比现在跑的这版新(在 App 外装上了),
    /// 而且没有比现在新、已下好待装的版本(`pendingVersion`:「已下载好」那条跟它共用一个标识,不能连带撤掉)。见 15 章决策 140。
    public static func launchWithdrawsAvailableNotice(notifiedVersion: String?, pendingVersion: String?, currentVersion: String) -> Bool {
        guard let notifiedVersion, TelemetryUpdateStatus.availableIsStale(notifiedVersion, current: currentVersion) else { return false }
        guard let pendingVersion else { return true }
        return TelemetryUpdateStatus.availableIsStale(pendingVersion, current: currentVersion)
    }

    /// 后台检查报「已是最新」时撤不撤通知:手里没有已下好、等着装的那一版就撤。内存里的待装项(`pendingDownloaded`)重启后
    /// 是 nil,这时看记下的待装版本(`pendingVersion`)是不是已经不比现在新。
    public static func notFoundWithdrawsNotice(pendingDownloaded: Bool?, pendingVersion: String?, currentVersion: String) -> Bool {
        if pendingDownloaded == true { return false }
        guard let pendingVersion else { return true }
        return TelemetryUpdateStatus.availableIsStale(pendingVersion, current: currentVersion)
    }

    /// 周期检查(没人在「软件更新」页上等)查到的一版:「自动下载并安装」关着、还没下好时提醒,同一版只发一条通知。
    /// `notifiedVersion` 是已经告诉过用户的那版:发过通知,或者用户自己在「软件更新」页上查到过。
    public static func availableNotice(version: String, downloaded: Bool, autoDownload: Bool,
                                       notifiedVersion: String?) -> AvailableNotice {
        guard !downloaded, !autoDownload else { return .none }
        return notifiedVersion == version ? .dot : .dotAndNotify
    }
}
