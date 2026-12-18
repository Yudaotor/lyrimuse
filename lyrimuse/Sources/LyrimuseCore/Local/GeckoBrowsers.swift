import AppKit
import Darwin
import Foundation
import LyrimuseCoreBase

/// 本机装着的 Firefox 系浏览器(Firefox、Zen、LibreWolf、Floorp、Waterfox、开发者版、Nightly……),不写死名单:
/// Gecko 内核的 App 包里都有 `Contents/Resources/application.ini`,`[App]` 段的 `ID` 是 Firefox 那个应用 ID 的才算
/// (扩展商店的扩展按它判兼容,改名分支都保留;Thunderbird 之类的 ID 不同,不算)。
///
/// 扩展连上来是哪个浏览器,先按发起这条连接的进程认(`bundleID(owningLocalPort:)`:连接对方的端口是哪个进程开着的,
/// 那个进程的可执行文件在哪个 App 包里);认不出才按 `hello` 自报的名字、版本对 `application.ini`(`resolve`)。
/// 自报的名字不可靠:LibreWolf 防指纹把名字报成 Firefox。见 02 章决策 373。
public enum GeckoBrowsers {
    public static let firefoxAppID = "{ec8030f7-c20a-464f-9b0e-13a3a9e97384}"
    public static let firefoxBundleID = "org.mozilla.firefox"
    public static let zenBundleID = "app.zen-browser.zen"

    public struct Browser: Equatable, Sendable {
        public let bundleID: String
        /// `application.ini` 的 `Name`(Firefox、开发者版、Nightly 都是 Firefox;Zen 是 Zen)。
        public let name: String
        /// `application.ini` 的 `Version`(Floorp 写成 `12.21.5@162.0`,`@` 后面是内核版本)。
        public let version: String
        /// App 包的路径(`/Applications/LibreWolf.app`)。
        public let appPath: String

        public init(bundleID: String, name: String, version: String, appPath: String = "") {
            self.bundleID = bundleID
            self.name = name
            self.version = version
            self.appPath = appPath
        }

        /// `hello` 报的版本跟这个浏览器的对不对得上:相等,或者是 `@` 后面那段(Floorp)。
        public func matches(version reported: String) -> Bool {
            guard !reported.isEmpty else { return false }
            return version == reported || version.hasSuffix("@" + reported)
        }
    }

    /// `application.ini` 的 `[App]` 段:`ID` 是 Firefox 的才返回 `(Name, Version)`。纯函数。
    public static func parseApplicationINI(_ text: String) -> (name: String, version: String)? {
        var inApp = false
        var fields: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inApp = line == "[App]"
                continue
            }
            guard inApp, let eq = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        guard fields["ID"] == firefoxAppID, let name = fields["Name"], !name.isEmpty else { return nil }
        return (name, fields["Version"] ?? "")
    }

    /// 按发起连接的进程认不出时的后备:扩展 `hello` 里的浏览器认成哪一个。Zen 的 `runtime.getBrowserInfo()` 名字报 Firefox、
    /// 多一个 `zen` 字段,只在 Zen 里找。其余先看版本:版本对得上的只有一个就是它(LibreWolf 把名字报成 Firefox,版本是它自己的);
    /// 对得上的不止一个时取名字也对得上的、再取在跑的;版本都对不上时按名字(不分大小写)找,同名的取在跑的、再取 Firefox 本体,
    /// 最后取第一个。纯函数。
    public static func resolve(helloName: String, zen: Bool, version: String,
                               among browsers: [Browser], running: Set<String>) -> String? {
        let pool0 = zen
            ? browsers.filter { $0.bundleID == zenBundleID || $0.name.caseInsensitiveCompare("Zen") == .orderedSame }
            : browsers
        let byVersion = pool0.filter { $0.matches(version: version) }
        let named = pool0.filter { zen || $0.name.caseInsensitiveCompare(helloName) == .orderedSame }
        func pick(_ pool: [Browser]) -> String? {
            guard !pool.isEmpty else { return nil }
            if pool.count == 1 { return pool[0].bundleID }
            let live = pool.filter { running.contains($0.bundleID) }
            if live.count == 1 { return live[0].bundleID }
            let ordered = live.isEmpty ? pool : live
            return ordered.first(where: { $0.bundleID == firefoxBundleID })?.bundleID ?? ordered[0].bundleID
        }
        if byVersion.count == 1 { return byVersion[0].bundleID }
        if byVersion.count > 1 {
            let both = byVersion.filter { named.contains($0) }
            if both.count == 1 { return both[0].bundleID }
            return pick(byVersion)
        }
        return pick(named)
    }

    /// 进程的可执行文件路径落在哪个浏览器的 App 包里。纯函数。
    public static func browser(forProcessPath path: String, among browsers: [Browser]) -> Browser? {
        browsers.first { !$0.appPath.isEmpty && path.hasPrefix($0.appPath.hasSuffix("/") ? $0.appPath : $0.appPath + "/") }
    }

    /// 按设置页展示的顺序排:Firefox、Zen 在前,其余按名字。纯函数。
    public static func ordered(_ browsers: [Browser]) -> [Browser] {
        func rank(_ b: Browser) -> Int { b.bundleID == firefoxBundleID ? 0 : (b.bundleID == zenBundleID ? 1 : 2) }
        return browsers.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
        }
    }

    // MARK: - 本机查询(带缓存;线程安全)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var byBundleID: [String: (browser: Browser?, at: Date)] = [:]
    nonisolated(unsafe) private static var installedCache: (list: [Browser], at: Date)?
    /// 判过不是的、装着的列表,隔多久重查(期间装上的新浏览器要等这么久才认)。
    static let recheckInterval: TimeInterval = 60

    /// 这个 bundle id 是不是装着的 Firefox 系浏览器。探针每拍都问,结果缓存;判过是的一直认,判过不是的隔 `recheckInterval` 重查。
    public static func isFirefoxCompatible(_ bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return browser(bundleID: bundleID) != nil
    }

    public static func browser(bundleID: String) -> Browser? {
        let now = Date()
        lock.lock()
        if let hit = byBundleID[bundleID], hit.browser != nil || now.timeIntervalSince(hit.at) < recheckInterval {
            lock.unlock()
            return hit.browser
        }
        lock.unlock()
        let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap { read(appURL: $0, bundleID: bundleID) }
        lock.lock()
        byBundleID[bundleID] = (found, now)
        lock.unlock()
        return found
    }

    /// 装着的全部 Firefox 系浏览器:扫 /Applications、~/Applications 第一层,加上按 bundle id 找得到的 Firefox、Zen。
    public static func installed() -> [Browser] {
        let now = Date()
        lock.lock()
        if let cache = installedCache, now.timeIntervalSince(cache.at) < recheckInterval {
            lock.unlock()
            return cache.list
        }
        lock.unlock()
        var found: [String: Browser] = [:]
        let fm = FileManager.default
        let dirs = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for dir in dirs {
            let apps = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for app in apps where app.pathExtension == "app" {
                guard let id = Bundle(url: app)?.bundleIdentifier, found[id] == nil,
                      let browser = read(appURL: app, bundleID: id) else { continue }
                found[id] = browser
            }
        }
        for id in [firefoxBundleID, zenBundleID] where found[id] == nil {
            if let browser = browser(bundleID: id) { found[id] = browser }
        }
        let list = ordered(Array(found.values))
        lock.lock()
        installedCache = (list, now)
        for browser in list { byBundleID[browser.bundleID] = (browser, now) }
        lock.unlock()
        return list
    }

    /// 本机这条 TCP 连接(本地端口是 `port`)是哪个装着的 Firefox 系浏览器的进程开的。只看可执行文件在这些浏览器 App 包里的进程。
    public static func bundleID(owningLocalPort port: UInt16) -> String? {
        let browsers = installed()
        guard !browsers.isEmpty else { return nil }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(max(0, Int(listed))) where pid > 0 {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
                  let browser = browser(forProcessPath: String(cString: path), among: browsers),
                  processOwnsTCPPort(pid, port) else { continue }
            return browser.bundleID
        }
        return nil
    }

    private static func processOwnsTCPPort(_ pid: pid_t, _ port: UInt16) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.size)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
        guard used > 0 else { return false }
        for fd in fds.prefix(Int(used) / MemoryLayout<proc_fdinfo>.size) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let got = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard got == Int32(MemoryLayout<socket_fdinfo>.size), info.psi.soi_kind == SOCKINFO_TCP else { continue }
            if UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)) == port { return true }
        }
        return false
    }

    /// 扩展连上来自报的浏览器认成哪个装着的 bundle id(`resolve`,按进程认不出时用)。
    public static func bundleID(helloName: String, zen: Bool, version: String) -> String? {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return resolve(helloName: helloName, zen: zen, version: version, among: installed(), running: running)
    }

    private static func read(appURL: URL, bundleID: String) -> Browser? {
        let ini = appURL.appendingPathComponent("Contents/Resources/application.ini")
        guard let text = FileIO.readString(ini),
              let parsed = parseApplicationINI(text) else { return nil }
        return Browser(bundleID: bundleID, name: parsed.name, version: parsed.version, appPath: appURL.path)
    }
}
