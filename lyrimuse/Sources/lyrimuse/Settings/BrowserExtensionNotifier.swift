import AppKit
import LyrimuseCore
import OSLog
import UserNotifications

/// Firefox 系浏览器在报正在播放、这台 Mac 上却没见过它的 Lyrimuse 扩展时,弹一次系统通知提示去装,每个浏览器只提一次
/// (判据 `BrowserExtensionBridge.shouldHintInstall`,提醒过的记在 `installHintedDefaultsKey`)。按钮和正文都走
/// `getExtension`:把这个浏览器配给扩展读得了的网站、打开扩展商店,装好就能用,不用再去设置里配对。见 02 章决策 374。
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
    private var timer: Timer?
    private var pendingBundleID: String?
    private var pendingSince: Date?

    /// 5 秒一拍,只读主轮询记下的那份观察(`MediaControlClient.lastUngatedNowPlaying`),不起子进程。
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in BrowserExtensionNotifier.shared.tick() }
        }
    }

    private func tick() {
        guard let seen = MediaControlClient.lastUngatedNowPlaying else { return resetPending() }
        let defaults = UserDefaults.standard
        let hinted = Set(defaults.stringArray(forKey: BrowserExtensionBridge.installHintedDefaultsKey) ?? [])
        guard BrowserExtensionBridge.shouldHintInstall(
            isExtensionBrowser: BrowserExtensionBridge.isExtensionBrowser(seen.bundleID), artist: seen.artist,
            observedAt: seen.at, now: Date(), status: BrowserExtensionServer.shared.status(for: seen.bundleID),
            alreadyHinted: hinted.contains(seen.bundleID))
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

    /// 通知上的按钮、点正文:还没配的网站配上这个浏览器,打开扩展商店。
    static func getExtension(for bundleID: String) {
        for platformID in BrowserExtensionBridge.supportedPlatformIDs
        where !BrowserPairing.isPaired(bundleID, platformID: platformID) {
            BrowserPairing.trustAndPair(bundleID, platformID: platformID)
        }
        ExternalOpener.open(BrowserExtensionBridge.addonPageURL)
    }
}
