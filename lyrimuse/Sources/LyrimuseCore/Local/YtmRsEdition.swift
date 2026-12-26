import Foundation
import LyrimuseCoreBase

/// Aeri(旧名 ytm-rs)在界面上写哪个名字:跟这台 Mac 上装着的那份走,新名字的版本写 Aeri,旧名字的写 ytm-rs,没装写 Aeri。
/// 只认 Info.plist 的 `CFBundleName`:旧版那里写的是「YT Music」,新版的 `CFBundleDisplayName` 和 .app 文件名仍是 ytm-rs,
/// 都不能原样拿来显示。标识、存储值、ListenBrainz 的播放器标签不跟着变。见 02 章决策 420。
public enum YtmRsEdition {
    public static let currentName = "Aeri"
    public static let formerName = "ytm-rs"

    /// 纯函数,selftest 覆盖。装了却读不出 `CFBundleName` 时按旧名字算。
    public static func displayName(installed: Bool, bundleName: String?) -> String {
        guard installed else { return currentName }
        return bundleName == currentName ? currentName : formerName
    }

    /// 重看之后名字变了时发,在调 `refresh` 的那个线程上。
    public static let didChange = Notification.Name("me.yudaotor.lyrimuse.ytmRsEditionDidChange")

    /// 界面上写的名字。第一次 `refresh()` 之前是 Aeri。
    public static var displayName: String { state.name }

    /// 设置里「接口」那一行现在的标题键;两种写法都登记在设置搜索目录里。
    public static var interfaceTitleKey: String { interfaceTitleKey(name: displayName) }
    public static func interfaceTitleKey(name: String) -> String {
        name == formerName ? "ytm-rs 接口" : "Aeri 接口"
    }

    /// 重看一遍装着的是哪一版,回名字变了没有。在跑的那份优先,其次问 LaunchServices(跟图标取的是同一份)。
    /// 问 LaunchServices、读盘,只在后台线程上调。
    @discardableResult
    public static func refresh() -> Bool {
        refresh(app: PlayerBundleAliases.applicationURL(forBundleID: PlaybackPlayer.ytmRs.bundleIdentifier))
    }

    /// `app` 是装着的那份,没装为 nil。
    @discardableResult
    public static func refresh(app: URL?) -> Bool {
        guard state.update(displayName(installed: app != nil, bundleName: app.flatMap(bundleName(ofApp:)))) else { return false }
        NotificationCenter.default.post(name: didChange, object: nil)
        return true
    }

    /// 直接读 Info.plist 文件。别用 `Bundle(url:)`:它按路径在进程里缓存,原地升级之后读到的还是旧值。
    public static func bundleName(ofApp app: URL) -> String? {
        guard let data = FileIO.read(app.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["CFBundleName"] as? String
    }

    private static let state = State()

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var value = YtmRsEdition.currentName

        var name: String { lock.withLock { value } }

        func update(_ new: String) -> Bool {
            lock.withLock {
                guard value != new else { return false }
                value = new
                return true
            }
        }
    }
}
