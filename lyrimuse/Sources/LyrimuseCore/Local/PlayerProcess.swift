import AppKit
import Darwin
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 按 bundle id 找 App 的进程号、判它在不在跑。`NSRunningApplication` 两头都不可靠:后台线程上偶尔返回空(16 章「通用
/// 教训」第 8 条),刚退出的那一份又可能还留在表里(02 章决策 194)。所以它给出的进程号先滤掉已结束的、再问内核还在不在;
/// 一个都没有时按内核进程表再找一遍:LaunchServices 给出这个 bundle id 的 App 在哪,可执行文件就是它主程序的进程就是它
/// (`appPIDs`)。
///
/// 找到过的进程号连同它的可执行文件路径按 bundle id 记下,下次先用内核核它(还活着、路径没变)就直接交回,不再问
/// LaunchServices:`runningApplications(withBundleIdentifier:)` 对在跑的 App 每调一次、新对象第一次读进程号,各同步等
/// launchservicesd 一次,主线程上每拍都问会在 App 起停、它最忙时卡住。没在跑的 App 那一问不出进程。见 02 章决策 262。
public enum PlayerProcess {
    /// 同一个播放器的别的版本(`PlayerBundleAliases`)也算,本体优先;另一个程序的那几个(`otherClients`)不算:要进程号的都是按本体的
    /// 菜单、界面或开着的文件做事。这个播放器眼下的会话是另一个程序报的(两个版本都开着、在放的是 iPad 版)时也为 nil,不然会去读写
    /// 本体菜单里的喜欢、播放模式,控制也按到本体上。没在跑为 nil。`excludingPID`:刚报退出的那个进程,退出通知到的那一刻它可能
    /// 还没被回收。见 02 章决策 204。
    public static func pid(bundleID: String, excludingPID gone: pid_t? = nil) -> pid_t? {
        guard !sessionIsOtherClient(bundleID: bundleID) else { return nil }
        let ids = PlayerBundleAliases.all(for: bundleID, includingOtherClients: false)
        return firstPID(ids: ids, excludingPID: gone)
    }

    /// 这个播放器最近那份会话是另一个程序(`PlayerBundleAliases.otherClients`)报的。
    public static func sessionIsOtherClient(bundleID: String) -> Bool {
        otherClient(reporting: MediaControlClient.reportingClient(forBundleID: PlayerBundleAliases.canonical(bundleID))) != nil
    }

    /// `client` 是另一个程序的那几个之一时原样交回,否则 nil。纯函数,selftest 覆盖。
    public static func otherClient(reporting client: String?) -> String? {
        client.flatMap { PlayerBundleAliases.otherClients.contains($0) ? $0 : nil }
    }

    /// 这个 bundle id 有没有活着的进程。`includingAliases` 为 false 时只认这一个 bundle id(查自动化权限这类按 bundle id
    /// 记账的场合)。一次要判好几个 App 时传同一份 `table`:要翻进程表的那几个共用一遍扫描。
    public static func isRunning(bundleID: String, includingAliases: Bool = true, excludingPID gone: pid_t? = nil,
                                 table: ProcessTable? = nil) -> Bool {
        firstPID(ids: includingAliases ? PlayerBundleAliases.all(for: bundleID) : [bundleID], excludingPID: gone, table: table) != nil
    }

    /// 只认这一个 bundle id(不展开别的版本、不看会话是谁报的)的进程号,没在跑为 nil。诊断包列各版本各自在不在跑用。
    public static func pid(exactBundleID bundleID: String) -> pid_t? {
        bundleID.isEmpty ? nil : firstPID(ids: [bundleID], excludingPID: nil)
    }

    /// 这一个 bundle id 此刻的全部进程,次序不固定。同一个 App 能开着好几份(带独立 `--user-data-dir` 的 Chrome 和平时用的那份),
    /// 只取一个会问错。`NSRunningApplication` 一个都没报时按内核进程表找;它漏报了记下过的那个就补上。每次都要问 LaunchServices,
    /// 只在后台线程上用。见 02 章决策 429。
    public static func pids(exactBundleID bundleID: String) -> [pid_t] {
        guard !bundleID.isEmpty else { return [] }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        return allUsable(apps.map { ($0.processIdentifier, $0.isTerminated) }, known: knownPID(bundleID: bundleID, excludingPID: nil),
                         isAlive: isAlive) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { appPIDs(bundleURL: $0) } ?? []
        }
    }

    /// `candidates` 里能用的全部、加上漏报的 `known`;`candidates` 一个能用的都没有时再加上 `scan` 找到的。纯函数,selftest 覆盖。
    static func allUsable(_ candidates: [(pid: pid_t, isTerminated: Bool)], known: pid_t?, isAlive: (pid_t) -> Bool,
                          scan: () -> [pid_t]) -> [pid_t] {
        var out = candidates.filter { !$0.isTerminated && $0.pid > 0 && isAlive($0.pid) }.map(\.pid)
        let missed = [known].compactMap { $0 } + (out.isEmpty ? scan() : [])
        for pid in missed where !out.contains(pid) { out.append(pid) }
        return out
    }

    /// 内核看这个进程还在(没权限发信号也算在)。小于等于 0 的不是进程号:`kill` 会发给一整组进程、照样返回成功。
    public static func isAlive(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// `NSRunningApplication` 报上来的候选里第一个能用的:没结束、不是刚退出的那个、内核里还在。纯函数(存活判断由调用方给),
    /// selftest 覆盖。
    public static func firstUsable(_ candidates: [(pid: pid_t, isTerminated: Bool)], excludingPID gone: pid_t?,
                                   isAlive: (pid_t) -> Bool) -> pid_t? {
        candidates.first { !$0.isTerminated && $0.pid != gone && isAlive($0.pid) }?.pid
    }

    private static func firstPID(ids: [String], excludingPID gone: pid_t?, table: ProcessTable? = nil) -> pid_t? {
        for id in ids {
            if let pid = knownPID(bundleID: id, excludingPID: gone) { return pid }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            if let pid = firstUsable(apps.map { ($0.processIdentifier, $0.isTerminated) }, excludingPID: gone, isAlive: isAlive) {
                remember(pid, bundleID: id)
                return pid
            }
        }
        for id in ids {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            if let pid = appPIDs(bundleURL: url, in: table).first(where: { $0 != gone }) {
                remember(pid, bundleID: id)
                return pid
            }
        }
        return nil
    }

    private static let knownLock = NSLock()
    private static var known: [String: (pid: pid_t, path: String)] = [:]

    /// 上次为这个 bundle id 找到的进程:不是要剔掉的那个、内核里它的可执行文件还是记下的那个才算;对不上就忘掉。
    private static func knownPID(bundleID: String, excludingPID gone: pid_t?) -> pid_t? {
        knownLock.lock()
        let entry = known[bundleID]
        knownLock.unlock()
        guard let entry else { return nil }
        if let pid = verifiedPID(entry, excludingPID: gone, executablePath: ControlStripProcess.executablePath(of:)) { return pid }
        knownLock.lock()
        if known[bundleID]?.pid == entry.pid { known[bundleID] = nil }
        knownLock.unlock()
        return nil
    }

    /// 记下的进程还能不能用:不是 `gone`、可执行文件路径跟记下时一样(进程不在了读不出路径,进程号被别的程序重用时路径不同)。
    /// 纯函数(读路径由调用方给),selftest 覆盖。
    public static func verifiedPID(_ entry: (pid: pid_t, path: String), excludingPID gone: pid_t?,
                                   executablePath: (pid_t) -> String?) -> pid_t? {
        entry.pid != gone && executablePath(entry.pid) == entry.path ? entry.pid : nil
    }

    /// 记下这个 bundle id 的进程号和它此刻的可执行文件路径;读不出路径就不记。selftest 也用它造一条记录。
    public static func remember(_ pid: pid_t, bundleID: String) {
        guard let path = ControlStripProcess.executablePath(of: pid) else { return }
        knownLock.lock()
        known[bundleID] = (pid, path)
        knownLock.unlock()
    }

    private typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t
    /// 系统把子进程算到哪个 App 头上用的函数(活动监视器把 WebKit 的媒体进程算到宿主头上用的也是它)。私有符号,按名字取
    /// (`bitPattern: -2` 即 `RTLD_DEFAULT`);取不到为 nil。
    private static let responsiblePIDFunction: ResponsiblePIDFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
    }()

    /// 系统里取得到查负责进程的那个函数。
    public static var canResolveResponsiblePID: Bool { responsiblePIDFunction != nil }

    /// 系统把这个进程算在哪个进程头上(负责进程,没有宿主的就是它自己);查不到为 nil。一次系统调用,不问 LaunchServices。
    public static func responsiblePID(of pid: pid_t) -> pid_t? {
        guard pid > 0, let responsible = responsiblePIDFunction else { return nil }
        let owner = responsible(pid)
        return owner > 0 ? owner : nil
    }

    /// 这个 App 的进程:可执行文件是它的主程序(`Info.plist` 的 `CFBundleExecutable`);读不出主程序时退回 `Contents/MacOS/`
    /// 底下的任何一个。同目录里的别的程序不算:Serato DJ 带着 `crashpad_handler`,主程序退出后它还活着,算进来就一直当播放器没退。
    /// 见 02 章决策 299。`table`:在这份进程表里找,nil 为当场翻一遍。
    public static func appPIDs(bundleURL: URL, in table: ProcessTable? = nil) -> [pid_t] {
        let root = bundleURL.resolvingSymlinksInPath()
        let main = Bundle(url: root)?.executableURL?.resolvingSymlinksInPath().path
        let prefix = root.path + "/Contents/MacOS/"
        let matches = { (path: String) in isAppExecutable(installedPath(path), mainExecutable: main, macOSDirectory: prefix) }
        return table?.pids(where: matches) ?? pids(where: matches)
    }

    /// 进程的可执行文件路径换成装着的那份 App 里的路径。iPad 版(iOS App 跑在 Apple 芯片 Mac 上)跑起来时,系统把
    /// `<App>.app/Wrapper` 只读挂到 `/private/var/folders/…/X/<UUID>`,进程报的是挂载点下的 `d/Wrapper/<里层>.app/…`;
    /// 从下载目录直接打开、被隔离的 Mac App 挂法相同。不是这种路径的原样返回。`mount`:这个路径所在文件系统的来源和挂载点,
    /// 默认问内核。selftest 覆盖。见 02 章决策 450。
    public static func installedPath(_ path: String, mount: ((String) -> (source: String, point: String)?)? = nil) -> String {
        guard path.hasPrefix("/private/var/folders/"), let (source, point) = (mount ?? nullMount(of:))(path), path.hasPrefix(point + "/d/") else { return path }
        let inside = path.dropFirst(point.count + "/d/".count)
        let name = (source as NSString).lastPathComponent
        guard inside == name || inside.hasPrefix(name + "/") else { return path }
        return source + inside.dropFirst(name.count)
    }

    private static func nullMount(of path: String) -> (source: String, point: String)? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        guard text(info.f_fstypename) == "nullfs" else { return nil }
        return (text(info.f_mntfromname), text(info.f_mntonname))
    }

    /// App 包的 Info.plist:Mac App 在 `Contents/` 里;App Store 装的 iPad 版外层没有,在 `Wrapper/<里层>.app` 里;iPad 版在跑时
    /// `NSRunningApplication.bundleURL` 直接给里层那个包,就在包的最外层。selftest 覆盖。
    public static func infoPlistURL(ofAppAt url: URL) -> URL? {
        let fm = FileManager.default
        let inner = (try? fm.contentsOfDirectory(at: url.appendingPathComponent("Wrapper"), includingPropertiesForKeys: nil))?
            .first { $0.pathExtension == "app" }
        return [url.appendingPathComponent("Contents"), url, inner].compactMap { $0?.appendingPathComponent("Info.plist") }
            .first { fm.fileExists(atPath: $0.path) }
    }

    /// 一轮查询共用的进程表:第一次用到时翻一遍(每个进程读一次可执行文件路径),之后都查这一份;没用到就不翻。
    /// 只在一轮里用、用完就丢,别存起来跨轮用:之后才启动的 App 不在里面。见 02 章决策 382。
    public final class ProcessTable: @unchecked Sendable {
        private let lock = NSLock()
        private let scan: () -> [(pid: pid_t, path: String)]
        private var entries: [(pid: pid_t, path: String)]?

        /// `scan` 只给 selftest 换掉。
        public init(scan: @escaping () -> [(pid: pid_t, path: String)] = PlayerProcess.allProcesses) {
            self.scan = scan
        }

        func pids(where matches: (String) -> Bool) -> [pid_t] {
            let all = lock.withLock { () -> [(pid: pid_t, path: String)] in
                if let entries { return entries }
                let fresh = scan()
                entries = fresh
                return fresh
            }
            return all.filter { matches($0.path) }.map(\.pid)
        }
    }

    /// 进程的可执行文件 `path` 算不算这个 App 本身:知道主程序时只认它,不知道时 `macOSDirectory` 底下的都算。大小写不同也算同一个:
    /// LaunchServices 记着的文件名和磁盘上的可能只差大小写(Reamp 1.x 装出来是 reAMP.app,2.x 是 Reamp.app)。纯函数,selftest 覆盖。
    public static func isAppExecutable(_ path: String, mainExecutable: String?, macOSDirectory: String) -> Bool {
        if let mainExecutable {
            return path == mainExecutable
                || (path.utf8.count == mainExecutable.utf8.count && path.caseInsensitiveCompare(mainExecutable) == .orderedSame)
        }
        return path.hasPrefix(macOSDirectory) || path.range(of: macOSDirectory, options: [.anchored, .caseInsensitive]) != nil
    }

    /// 可执行文件路径以 `prefix` 开头的进程。
    public static func pids(executableUnder prefix: String) -> [pid_t] {
        pids { $0.hasPrefix(prefix) }
    }

    /// 可执行文件路径满足 `matches` 的进程,按内核进程表的顺序。
    private static func pids(where matches: (String) -> Bool) -> [pid_t] {
        allProcesses().filter { matches($0.path) }.map(\.pid)
    }

    /// 此刻读得出可执行文件路径的全部进程,按内核进程表的顺序。约一千个进程时几毫秒。
    public static func allProcesses() -> [(pid: pid_t, path: String)] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var all = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.stride))
        guard n > 0 else { return [] }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return all.prefix(Int(n)).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            return (pid, String(cString: path))
        }
    }
}

/// 工作区起停通知(`didLaunchApplicationNotification` / `didTerminateApplicationNotification`)说的是哪个 App:先读通知自带的
/// `NSApplicationBundleIdentifier` / `NSApplicationProcessIdentifier`(普通值),没有才读 `NSRunningApplication` 的属性。那个对象
/// 的属性第一次读要同步问 launchservicesd,起停通知又正赶上它最忙的时候。见 02 章决策 262。
public enum WorkspaceAppNote {
    public static func bundleID(_ note: Notification) -> String? {
        if let id = note.userInfo?["NSApplicationBundleIdentifier"] as? String { return id }
        return (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
    }

    public static func pid(_ note: Notification) -> pid_t? {
        if let pid = (note.userInfo?["NSApplicationProcessIdentifier"] as? NSNumber)?.int32Value { return pid }
        return (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
    }
}
