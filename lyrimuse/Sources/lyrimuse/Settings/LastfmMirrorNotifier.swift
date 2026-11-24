import AppKit
import Combine
import LyrimuseCore
import OSLog
import UserNotifications

/// Last.fm 授权失效或 key 被拒(引擎熔断、停止打卡)时的系统通知。
///
/// 红标只在菜单栏面板和设置里,不打开就不知道从哪天起没在打卡了。引擎没有通知权限,它只写状态文件
/// (`LastfmMirrorStatus`);这里从 App 启动起盯着 `LastfmMirrorStatusWatcher`,看到一次新的熔断就投递。
/// 同一次熔断(按状态文件里的 `at`)只弹一次,重启也不重弹;恢复后撤掉通知中心里那条。
@MainActor
final class LastfmMirrorNotifier {
    static let shared = LastfmMirrorNotifier()

    /// 通知的 category / 线程 / identifier。点通知时 `UnknownPlayerNotifier` 的 delegate 按它分流到 Last.fm 设置页。
    static let categoryID = "lastfm-mirror"
    /// 已经弹过的那一次熔断的 `at`。
    private static let notifiedAtKey = "np:lastfmMirrorNotifiedAt"

    private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "notify")
    private var cancellable: AnyCancellable?

    func start() {
        guard cancellable == nil else { return }
        // 第一次后台读落下之前的 nil 不算「恢复了」,不撤通知中心里那条。只看状态文件本身,`debug/lastfm-status` 的覆盖不弹通知。
        let watcher = LastfmMirrorStatusWatcher.shared
        cancellable = watcher.$fileInfo.combineLatest(watcher.$loaded)
            .filter { $0.1 }
            .map { $0.0 }
            .removeDuplicates()
            .sink { [weak self] info in
                Task { @MainActor in self?.handle(info) }
            }
    }

    private func handle(_ info: LastfmMirrorStatus.Info?) {
        guard let info else {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.categoryID])
            return
        }
        let defaults = UserDefaults.standard
        guard (defaults.object(forKey: Self.notifiedAtKey) as? NSNumber)?.int64Value != info.at else { return }
        defaults.set(NSNumber(value: info.at), forKey: Self.notifiedAtKey)
        let kind: Kind = info.ownKeyNeedsRelogin ? .relogin : info.builtinKeyRejected ? .builtinKeyRejected
            : info.keyRejected ? .keyRejected : .authRevoked
        Task { await deliver(kind) }
    }

    private enum Kind { case authRevoked, keyRejected, relogin, builtinKeyRejected }

    /// key 被拒时出路是订阅 Pro 或改用 ListenBrainz,不写「重新连接」:重连用的还是同一把 key。自己的 key 被拒而内置 key 能用的,
    /// 重新登录就行;被拒的是内置 key 的,开通后自动恢复。
    private func deliver(_ kind: Kind) async {
        guard await UnknownPlayerNotifier.shared.ensureAuthorized() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Last.fm"
        switch kind {
        case .relogin:
            content.body = L10n.t("Last.fm 已拒绝你的 API Key") + "\n" + L10n.t("重新登录 Last.fm 以继续 Scrobble")
        case .builtinKeyRejected:
            content.body = L10n.t("内置 API Key 未开通 Pro") + "\n" + L10n.t("Scrobble 已暂停，内置 API Key 开通 Pro 后自动恢复")
        case .keyRejected:
            content.body = L10n.t("Last.fm 拒绝了 API Key") + "\n" + L10n.t("Last.fm 现在要求 API Key 的持有人订阅 Last.fm Pro，订阅后自动恢复，也可改用 ListenBrainz")
        case .authRevoked:
            content.body = L10n.t("授权已失效，Scrobble 已暂停") + "\n" + L10n.t("点按此处前往设置重新连接")
        }
        content.categoryIdentifier = Self.categoryID
        content.threadIdentifier = Self.categoryID
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.categoryID, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            log.notice("announced lastfm mirror disabled")
        } catch {
            log.error("lastfm mirror announce failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
