import AppKit
import LyrimuseCore
import SwiftUI

/// 版本落后标记和浮层共用的判断与动作。浮层按钮和 `debug/player-version-popover` 走同一份。见 14 章决策 386、387。
@MainActor
enum PlayerVersionPrompt {
    /// 此刻该提示的版本,按播放器(`PlaybackPlayer` 的 rawValue)分组:只算在识别的播放器和没关掉的版本。
    static func staleByPlayer(features: FeatureSettingsStore) -> [String: [StalePlayerVariant]] {
        PlayerVersionStatus.staleByPlayer(
            installedVersions: PlayerInstalledVersions.shared.effective, ignoredMajors: PlayerVersionIgnoreStore.shared.ignored,
            players: features.players, variantsOff: features.effectivePlayerVariantsOff)
    }

    /// 跟界面语言走的名字:本体用播放器名,别的版本后面接版本浮层里那个名字(「foobar2000 iPad 版」)。
    static func displayName(_ variant: StalePlayerVariant) -> String {
        guard let player = PlaybackPlayer(rawValue: variant.player) else { return variant.name }
        guard variant.bundleID != player.bundleIdentifier,
              let entry = PlayerVariants.variant(bundleID: variant.bundleID) else { return player.displayName }
        return "\(player.displayName) \(PlayerVariantsPopover.name(entry))"
    }

    static func ignore(_ variant: StalePlayerVariant) {
        PlayerVersionIgnoreStore.shared.ignore(bundleID: variant.bundleID, major: variant.majorLabel)
    }

    /// 发邮件、去 GitHub 都算看过了,同「忽略」。
    static func sendEmail(_ variant: StalePlayerVariant) {
        FeedbackReporter.openPlayerVersionEmail(name: displayName(variant), installed: variant.installed, testedTo: variant.testedTo)
        ignore(variant)
    }

    static func openIssue(_ variant: StalePlayerVariant) {
        FeedbackReporter.openPlayerVersionIssue(name: displayName(variant), installed: variant.installed, testedTo: variant.testedTo)
        ignore(variant)
    }
}

/// 读「播放器」页要用的安装版本:对每个 promptable 登记行的 bundle id,读它那份 App 包的 `CFBundleShortVersionString`。
/// 只在页面打开、App 回到前台、页面开着时装卸了 App(`watchInstalls`)时读一次(不轮询);读盘放后台。
/// `debug/player-version` 塞的假版本优先。
@MainActor
final class PlayerInstalledVersions: ObservableObject {
    static let shared = PlayerInstalledVersions()

    /// bundleID → 真读到的版本号。读不到或认不出的不进来。
    @Published private(set) var versions: [String: String] = [:]
    /// 每个版本号是从哪份 App 包读的、最近一次什么时候读完。只给 `debug/state` 核对用。
    private(set) var paths: [String: String] = [:]
    private(set) var readAt: Date?
    /// 调试覆盖(`debug/player-version`):假装某个 bundle id 装了某版本。真读到的被它盖掉。
    @Published private(set) var overrides: [String: String] = [:]

    private var refreshTask: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            forName: DebugDeepLinks.playerVersionOverrideNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.applyOverride(id: note.object as? String, version: note.userInfo?["version"] as? String)
            }
        }
    }

    /// 真读到的加上调试覆盖,覆盖优先。`PlayerVersionStatus` 用这一份。
    var effective: [String: String] {
        versions.merging(overrides) { _, override in override }
    }

    private var installWatchers: [DirectoryChangeWatcher] = []
    private var installSettle: Task<Void, Never>?

    /// 页面开着时盯两个「应用程序」文件夹,里面增删、替换了 App 就在安静 2 秒后调一次 `onChange`(拷贝和更新会连着变好几下)。
    /// 靠内核通知,没变化时不耗电;页面关掉要调 `stopWatchingInstalls`。
    func watchInstalls(onChange: @escaping @MainActor () -> Void) {
        stopWatchingInstalls()
        let folders = [URL(fileURLWithPath: "/Applications"),
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        installWatchers = folders.compactMap { folder in
            DirectoryChangeWatcher(directory: folder, queue: .main, onChange: { [weak self] in
                MainActor.assumeIsolated {
                    self?.installSettle?.cancel()
                    self?.installSettle = Task {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        onChange()
                    }
                }
            }, onGone: {})
        }
    }

    func stopWatchingInstalls() {
        installWatchers.forEach { $0.cancel() }
        installWatchers = []
        installSettle?.cancel()
        installSettle = nil
    }

    /// 只读 promptable 行的 bundle id。页面打开、回前台、装卸了 App 时调。
    func refresh() {
        let ids = PlayerTestedVersions.all.filter(\.promptable).map(\.bundleID)
        refreshTask?.cancel()
        refreshTask = Task.detached(priority: .utility) {
            var found: [String: String] = [:]
            var from: [String: String] = [:]
            for id in ids {
                guard !Task.isCancelled else { return }
                if let url = Self.exactAppURL(forBundleID: id),
                   let version = Self.shortVersion(ofAppAt: url) {
                    found[id] = version
                    from[id] = url.path
                }
            }
            let (read, paths) = (found, from)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                if self.versions != read { self.versions = read }
                self.paths = paths
                self.readAt = Date()
            }
        }
    }

    private func applyOverride(id: String?, version: String?) {
        guard let id else { overrides = [:]; return }
        if let version, !version.isEmpty {
            overrides[id] = version
        } else {
            overrides[id] = nil
        }
    }

    /// 这个 bundle id 自己那份 App 包的位置,在跑的那份优先,其次 LaunchServices 登记的。
    /// 不走 `PlayerBundleAliases` 的别名解析:那个把同一款播放器的别的版本(iPad 版、概念版、Spotube 5.x)
    /// 都 `canonical` 折叠成本体,会把本体的版本号记到别名行上,跟别名行自己的 `testedHighest` 比就恒判过时。
    /// 每个登记行要跟它自己那个 bundle id 的实际版本比,所以只认这一个 id。
    nonisolated static func exactAppURL(forBundleID id: String) -> URL? {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    /// 读 App 包的短版本号。App Store 装的 iPad 版(iOS App)真正的包在 `Wrapper/<里层>.app` 里,外层没有 Info.plist。
    nonisolated static func shortVersion(ofAppAt url: URL) -> String? {
        let fm = FileManager.default
        var plistURL = url.appendingPathComponent("Contents/Info.plist")
        if !fm.fileExists(atPath: plistURL.path) {
            let wrapper = url.appendingPathComponent("Wrapper")
            if let inner = (try? fm.contentsOfDirectory(at: wrapper, includingPropertiesForKeys: nil))?
                .first(where: { $0.pathExtension == "app" }) {
                plistURL = inner.appendingPathComponent("Info.plist")
            }
        }
        guard let data = FileIO.read(plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String, !version.isEmpty else { return nil }
        return version
    }
}

/// 用户忽略到哪个大版本(按 bundle id)。忽略 2.x 后,只有装到比它更大的大版本才再提示。
/// 机器本地状态(`ConfigPortability.machineLocalDefaultsKeys`):装没装、忽略了什么都是这台机器的事。
@MainActor
final class PlayerVersionIgnoreStore: ObservableObject {
    static let shared = PlayerVersionIgnoreStore()

    static let defaultsKey = "np:playerUpdateIgnoredMajors"

    @Published private(set) var ignored: [String: String]

    private init() {
        ignored = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    /// 把一个 bundle id 忽略到某个大版本。点「忽略 2.x」、点「发送邮件」或「前往 GitHub」都调它。
    func ignore(bundleID: String, major: String) {
        guard !major.isEmpty, ignored[bundleID] != major else { return }
        ignored[bundleID] = major
        UserDefaults.standard.set(ignored, forKey: Self.defaultsKey)
    }

    /// 撤掉一个 bundle id 的忽略(`debug/player-version-popover?do=unignore`,验证收尾用)。
    func clear(bundleID: String) {
        guard ignored[bundleID] != nil else { return }
        ignored[bundleID] = nil
        UserDefaults.standard.set(ignored, forKey: Self.defaultsKey)
    }
}
