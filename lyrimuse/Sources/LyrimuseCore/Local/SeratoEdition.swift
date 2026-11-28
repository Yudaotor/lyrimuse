import AppKit

/// Serato DJ 的 Lite、Pro 两版:同一个 bundle id(`com.serato.seratodj`)、图标不同,只能按可执行文件名(也是进程名)分。
/// 按 bundle id 问 LaunchServices 只给其中一个,两版都装时给哪个不定,图标、名字都按这里挑。见 02 章决策 307。
public enum SeratoEdition: String, CaseIterable, Sendable {
    case pro = "Serato DJ Pro"
    case lite = "Serato DJ Lite"

    /// 按可执行文件名认版本;别的名字、nil 都给 nil。
    public init?(executable: String?) {
        guard let executable, let edition = Self(rawValue: executable) else { return nil }
        self = edition
    }

    /// 在放时界面上、Discord「正在听」后面写的名字。品牌名,不翻译。
    public var displayName: String { rawValue }

    /// 图标缓存里这一版的键:bundle id 后面接 `#` 和可执行文件名。只给 `AppIconCache` 当键用,不是真的 bundle id。
    public var iconKey: String { Self.bundleID + "#" + rawValue }

    static var bundleID: String { PlaybackPlayer.seratoDJ.bundleIdentifier }

    /// 挑哪一版。在放的那一版(遥控协议配对时按连接认出的)优先;不在放、认不出在放哪一版时,两版都装了用 Pro,
    /// 只装一版用那一版;都没装为 nil,调用方用随包图。纯函数,selftest 覆盖。
    public static func pick(playing: SeratoEdition?, installed: Set<SeratoEdition>) -> SeratoEdition? {
        if let playing { return playing }
        if installed.contains(.pro) { return .pro }
        if installed.contains(.lite) { return .lite }
        return nil
    }

    /// 这个图标缓存键归不归这里管:Serato 的 bundle id 本身,和 `iconKey` 那种带版本的。
    public static func handles(iconKey key: String) -> Bool {
        key == bundleID || key.hasPrefix(bundleID + "#")
    }

    /// 图标缓存键对应的 .app:带版本的取那一版,没装为 nil;不带版本的按 `pick` 不在放时的规则。纯函数,selftest 覆盖。
    public static func applicationURL(iconKey key: String, installed: [SeratoEdition: URL]) -> URL? {
        if key == bundleID {
            return pick(playing: nil, installed: Set(installed.keys)).flatMap { installed[$0] }
        }
        guard key.hasPrefix(bundleID + "#"), let edition = Self(rawValue: String(key.dropFirst(bundleID.count + 1))) else {
            return nil
        }
        return installed[edition]
    }

    /// 把一批 .app 按可执行文件名分成两版;认不出的跳过,同一版有几份取先出现的那份。纯函数,selftest 覆盖。
    public static func editions(of urls: [URL], executable: (URL) -> String?) -> [SeratoEdition: URL] {
        var found: [SeratoEdition: URL] = [:]
        for url in urls {
            guard let edition = Self(executable: executable(url)), found[edition] == nil else { continue }
            found[edition] = url
        }
        return found
    }

    /// 两版各自的默认安装位置,LaunchServices 没登记时也找得到。
    public static let defaultLocations = SeratoEdition.allCases.map { URL(fileURLWithPath: "/Applications/\($0.rawValue).app") }

    /// 这台 Mac 上装着的各版:LaunchServices 按 bundle id 列出的所有副本加默认安装位置,按 Info.plist 的可执行文件名分。
    /// 同步问 LaunchServices、读盘,只在后台线程上调。
    public static func installedApplications() -> [SeratoEdition: URL] {
        let listed = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        let fallback = defaultLocations.filter { FileManager.default.fileExists(atPath: $0.path) }
        return editions(of: listed + fallback) { url in
            Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        }
    }
}
