import AppKit
import Combine
import CoreGraphics
import LyrimuseCore
import OSLog
import UserNotifications

/// 有下好待装的更新时盯着现状:能不能自己装好重启(判决在 Core `UpdateAutoInstall`),提醒圆点和通知到没到时候。
/// 锁屏、屏保开始、唤醒、开播停播这几件事一来当场判一次,另外每分钟判一次:停播满时长、闲置满时长没有事件。
/// 只在有待装的更新时跑(`SparkleUpdaterManager` 开、关)。见 15 章决策 137。
@MainActor
final class UpdateAutoInstallMonitor {
    /// 判到该装时调。
    var onInstall: ((UpdateAutoInstall.Trigger) -> Void)?
    /// 每判一次都调,提醒按时刻重算。
    var onTick: (() -> Void)?
    var autoInstallEnabled: () -> Bool = { false }
    /// 手里有「现在就装」的把手、上一次自己装没失败。为假时照样判(给 `debug/state` 看),只是不去装。
    var canInstall: () -> Bool = { false }
    /// `debug/update-autoinstall?simulate=`:只在这个进程里有效。
    var simulation: UpdateAutoInstall.Simulation? {
        didSet { evaluate(reason: "simulate") }
    }
    private(set) var lastVerdict: UpdateAutoInstall.Verdict?
    private(set) var isRunning = false

    private var timer: Timer?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var playback: AnyCancellable?
    private var notPlayingSince: Date?
    private var screenSaverRunning = false
    private var lastWake: Date?
    private static let tickInterval: TimeInterval = 60
    private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "updates")

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let coordinator = PlaybackCoordinator.shared
        // 开始盯之前的播放史不知道:没在放就从现在算,宁可多等一轮。
        notPlayingSince = coordinator.isPlayingNow || coordinator.isWaitingToPlay ? nil : Date()
        // @Published 在 willSet 时发布,用参数值,别回头读属性。
        playback = coordinator.$isPlayingNow.combineLatest(coordinator.$isWaitingToPlay)
            .map { $0 || $1 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] playing in self?.playbackChanged(playing: playing) }
        // 锁屏和屏保的通知在 DistributedNotificationCenter,挂到 NSWorkspace 那个上永远收不到。
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, "com.apple.screenIsLocked") { $0.evaluate(reason: "locked") }
        observe(distributed, "com.apple.screensaver.didstart") {
            $0.screenSaverRunning = true
            $0.evaluate(reason: "screensaver")
        }
        observe(distributed, "com.apple.screensaver.didstop") { $0.screenSaverRunning = false }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification.rawValue) {
            $0.lastWake = Date()
            $0.evaluate(reason: "wake")
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate(reason: "tick") }
        }
        evaluate(reason: "start")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        playback = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        lastVerdict = nil
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ handle: @escaping (UpdateAutoInstallMonitor) -> Void) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self)
            }
        }
        observers.append((center, token))
    }

    private func playbackChanged(playing: Bool) {
        if playing {
            notPlayingSince = nil
        } else if notPlayingSince == nil {
            notPlayingSince = Date()
        }
        evaluate(reason: "playback")
    }

    func evaluate(reason: String) {
        guard isRunning else { return }
        let now = Date()
        let conditions = currentConditions(now: now).simulating(simulation, now: now)
        let verdict = UpdateAutoInstall.verdict(conditions, now: now)
        if verdict != lastVerdict {
            logger.notice("auto-install verdict=\(Self.describe(verdict), privacy: .public) reason=\(reason, privacy: .public) simulate=\(self.simulation?.rawValue ?? "-", privacy: .public)")
        }
        lastVerdict = verdict
        onTick?()
        guard case let .install(trigger) = verdict, canInstall() else { return }
        onInstall?(trigger)
    }

    func currentConditions(now: Date) -> UpdateAutoInstall.Conditions {
        let coordinator = PlaybackCoordinator.shared
        let identifiers = NSApp.windows.filter(\.isVisible).compactMap { $0.identifier?.rawValue }
        // 所有输入设备里最近一次事件距今的秒数(kCGAnyInputEventType)。
        let idle = CGEventType(rawValue: ~0).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        } ?? 0
        return UpdateAutoInstall.Conditions(
            autoInstallEnabled: autoInstallEnabled(),
            // 订阅在 willSet 时就判,那一刻属性还是旧值:另认订阅记下的 notPlayingSince,两边有一边说在放就算在放。
            isPlaying: coordinator.isPlayingNow || coordinator.isWaitingToPlay || notPlayingSince == nil,
            notPlayingSince: notPlayingSince,
            screenLocked: ScreenLockState.shared.isLocked,
            screenSaverRunning: screenSaverRunning,
            lastWake: lastWake,
            userIdleSeconds: idle,
            blockingWindowOpen: UpdateAutoInstall.blocksRestart(windowIdentifiers: identifiers,
                                                                panelOpen: MenuBarStatusItem.shared.isPanelOpen,
                                                                modalOpen: NSApp.modalWindow != nil),
            unsavedEdits: ConfigStore.shared.isDirty || FeatureSettingsStore.shared.isDirty
                || LyricsExternalEditor.shared.isEditing)
    }

    var debugState: [String: Any] {
        let now = Date()
        var out: [String: Any] = ["running": isRunning, "simulate": simulation?.rawValue ?? NSNull(),
                                  "verdict": lastVerdict.map(Self.describe) ?? NSNull()]
        if isRunning {
            let c = currentConditions(now: now)
            out["conditions"] = ["autoInstallEnabled": c.autoInstallEnabled, "isPlaying": c.isPlaying,
                                 "notPlayingSeconds": c.notPlayingSince.map { now.timeIntervalSince($0) } ?? NSNull(),
                                 "screenLocked": c.screenLocked, "screenSaverRunning": c.screenSaverRunning,
                                 "sinceWakeSeconds": c.lastWake.map { now.timeIntervalSince($0) } ?? NSNull(),
                                 "userIdleSeconds": c.userIdleSeconds, "blockingWindowOpen": c.blockingWindowOpen,
                                 "unsavedEdits": c.unsavedEdits] as [String: Any]
        }
        return out
    }

    static func describe(_ verdict: UpdateAutoInstall.Verdict) -> String {
        switch verdict {
        case let .install(trigger): return "install:\(trigger.rawValue)"
        case let .wait(hold): return "wait:\(hold.rawValue)"
        }
    }
}

/// 更新提醒的系统通知,两种共用一个标识(后一条顶掉前一条,装好、已是最新时一起撤):下好放了
/// `UpdateAutoInstall.reminderDelay` 还没装;没开自动下载时周期检查查到了新版本。每一版每种最多一条。点正文打开「软件更新」页
/// (`UnknownPlayerNotifier` 的 delegate 按 categoryID 分流)。
@MainActor
enum SoftwareUpdateReminder {
    static let categoryID = "software-update-ready"
    private static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "notify")

    enum Kind: String {
        case ready, available
    }

    static func deliver(version: String, kind: Kind) async {
        guard await UnknownPlayerNotifier.shared.ensureAuthorized() else { return }
        let content = UNMutableNotificationContent()
        content.title = String(format: kind == .ready ? L10n.t("新版本 %@ 已下载好") : L10n.t("有新版本 %@"), version)
        content.body = L10n.t("点按此处更新")
        content.categoryIdentifier = categoryID
        content.threadIdentifier = categoryID
        let request = UNNotificationRequest(identifier: categoryID, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            logger.notice("announced update \(kind.rawValue, privacy: .public) version=\(version, privacy: .public)")
        } catch {
            logger.error("update \(kind.rawValue, privacy: .public) announce failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func withdraw() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [categoryID])
    }

    /// 通知中心里还留着的这条通知的标题(`debug/state` 回读用)。
    static func deliveredTitles() async -> [String] {
        await UNUserNotificationCenter.current().deliveredNotifications()
            .filter { $0.request.content.categoryIdentifier == categoryID }
            .map { $0.request.content.title + " / " + $0.request.content.body }
    }
}
