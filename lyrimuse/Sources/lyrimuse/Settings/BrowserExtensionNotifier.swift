import AppKit
import LyrimuseCore
import OSLog
import UserNotifications

/// Firefox 系浏览器在报正在播放、这台 Mac 上却没见过它的 Lyrimuse 扩展时,弹一次系统通知提示去装,每个浏览器只提一次
/// (判据 `BrowserExtensionBridge.shouldHintInstall`,提醒过的记在 `installHintedDefaultsKey`;开着自动识别、扩展通道在监听才提)。
/// 按钮和正文都在那个浏览器里打开扩展商店;装好后扩展第一次连上时 `BrowserExtensionServer` 自动配对。见 02 章决策 374、375。
@MainActor
final class BrowserExtensionNotifier {
    static let shared = BrowserExtensionNotifier()

    /// 通知的 category / 线程。点通知时 `UnknownPlayerNotifier` 的 delegate 按它分流。
    static let categoryID = "browser-extension"
    static let getActionID = "browser-extension.get"
    /// 通知 userInfo 里浏览器的 bundle id。
    static let bundleIDKey = "bundleID"

    /// 一个按钮,直接显示在通知上。由 `UnknownPlayerNotifier.registerCategory` 放进同一张类别表(那张表是整表替换)。
    static var category: UNNotificationCategory {
        let get = UNNotificationAction(identifier: getActionID, title: L10n.t("获取扩展…"), options: [])
        return UNNotificationCategory(identifier: categoryID, actions: [get], intentIdentifiers: [], options: [])
    }

    private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "notify")
    private var pendingBundleID: String?
    private var pendingSince: Date?

    /// 5 秒一拍,没在放歌、屏幕看不见时放慢;看到一个够格的、还没稳够 `installHintStableSeconds` 时不放慢。只读主轮询记下的
    /// 那份观察(`MediaControlClient.lastUngatedNowPlaying`),不起子进程。
    private lazy var poller = HiddenAwarePoller(.browserExtension, busy: { [weak self] in self?.pendingBundleID != nil }) { [weak self] in
        self?.tick()
    }

    func start() { poller.start() }

    private func tick() {
        guard let seen = MediaControlClient.lastUngatedNowPlaying,
              FeatureSettingsStore.shared.players.contains(.auto),
              BrowserExtensionServer.shared.state == .running
        else { return resetPending() }
        let defaults = UserDefaults.standard
        let hinted = Set(defaults.stringArray(forKey: BrowserExtensionBridge.installHintedDefaultsKey) ?? [])
        // 便宜的几样先判:已提醒过、扩展见过的不用再问这个 bundle id 是不是 Firefox 系(那一步可能读磁盘)。
        let status = BrowserExtensionServer.shared.status(for: seen.bundleID)
        guard !hinted.contains(seen.bundleID), status == .missing,
              BrowserExtensionBridge.shouldHintInstall(
                isExtensionBrowser: BrowserExtensionBridge.isExtensionBrowser(seen.bundleID), artist: seen.artist,
                observedAt: seen.at, now: Date(), status: status, alreadyHinted: false)
        else { return resetPending() }
        guard pendingBundleID == seen.bundleID, let since = pendingSince else {
            pendingBundleID = seen.bundleID
            pendingSince = Date()
            return
        }
        guard Date().timeIntervalSince(since) >= BrowserExtensionBridge.installHintStableSeconds else { return }
        resetPending()
        // 先记下再投递:通知没授权时也只试这一次,不每拍重试。
        defaults.set(hinted.union([seen.bundleID]).sorted(), forKey: BrowserExtensionBridge.installHintedDefaultsKey)
        Task { await deliver(bundleID: seen.bundleID) }
    }

    private func resetPending() {
        pendingBundleID = nil
        pendingSince = nil
    }

    private func deliver(bundleID: String) async {
        guard await UnknownPlayerNotifier.shared.ensureAuthorized() else { return }
        let name = FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID
        let content = UNMutableNotificationContent()
        content.title = String(format: L10n.t("在 %@ 里听 YouTube Music 或 Spotify？"), name)
        content.body = L10n.t("安装 Lyrimuse 扩展后就能显示歌词")
        content.categoryIdentifier = Self.categoryID
        content.threadIdentifier = Self.categoryID
        content.userInfo = [Self.bundleIDKey: bundleID]
        content.sound = .default
        let request = UNNotificationRequest(identifier: "\(Self.categoryID).\(bundleID)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            log.notice("announced browser extension hint for \(bundleID, privacy: .public)")
        } catch {
            log.error("browser extension hint failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 通知上的按钮、点正文:在这个浏览器里打开扩展商店。不在这里配对、信任:用户没装的话,浏览器会白白留在信任名单里。
    static func getExtension(for bundleID: String) {
        BrowserExtensionServer.openAddonPage(in: bundleID)
    }
}
