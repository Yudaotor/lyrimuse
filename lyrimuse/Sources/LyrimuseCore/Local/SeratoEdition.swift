import AppKit
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Serato DJ 的 Lite、Pro 两版:同一个 bundle id(`com.serato.seratodj`)、图标不同,只能按可执行文件名(也是进程名)分。
/// 按 bundle id 问 LaunchServices 只给其中一个,两版都装时给哪个不定。界面上的图标一律用 Pro 的,名字一律是「Serato DJ」,
/// 不分在放的是哪一版。见 02 章决策 308。
public enum SeratoEdition: String, CaseIterable, Sendable {
    case pro = "Serato DJ Pro"
    case lite = "Serato DJ Lite"

    /// 按可执行文件名认版本;别的名字、nil 都给 nil。
    public init?(executable: String?) {
        guard let executable, let edition = Self(rawValue: executable) else { return nil }
        self = edition
    }

    static var bundleID: String { PlaybackPlayer.seratoDJ.bundleIdentifier }

    /// 这个图标缓存键是不是 Serato 的:是的话按 `iconApplicationURL` 取,不按 bundle id 问 LaunchServices。
    public static func handles(iconKey key: String) -> Bool {
        key == bundleID
    }

    /// 取 Serato 图标用哪一个 .app:只认 Pro;没装 Pro(只装 Lite、都没装)为 nil,调用方用随包的 Pro 图,
    /// 别拿 Lite 的 .app 顶。纯函数,selftest 覆盖。
    public static func iconApplicationURL(installed: [SeratoEdition: URL]) -> URL? {
        installed[.pro]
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
