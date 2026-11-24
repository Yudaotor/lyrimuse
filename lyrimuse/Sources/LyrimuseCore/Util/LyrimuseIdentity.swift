import Foundation

/// 这个 App 的一整套名字:显示名、bundle id(= App 自己那个 LaunchAgent 的 label)、配置目录名、引擎的 launchd
/// label 与可执行文件名、两份日志文件名、默认安装位置、URL scheme。所有随之变化的路径都从这里派生,别处不许再写字面量(selftest
/// contracts 组「身份与路径收口」守着;Go 侧的对应口径是 paths.go,经环境变量拿到同一套值)。
///
/// 只有这一套固定名字,不做并排安装的 Dev 变体(见 15 章决策 12);`Resolved` 保留是为了让 selftest 能整体断言、别处按字段取。
public enum LyrimuseIdentity {
    public struct Resolved: Equatable {
        /// 给人看的名字,也是 .app 的文件名主体。
        public let displayName: String
        /// CFBundleIdentifier,同时是 App 自己那个 LaunchAgent 的 label(TCC 自动化权限、UserDefaults 域都按它认)。
        public let bundleIdentifier: String
        /// 旧数据目录 `~/.config/<这个>` 的名字(新位置按 bundle id 命名,见 `StorageLayout`)。
        public let configDirName: String
        public let engineLaunchdLabel: String
        /// 歌词引擎(引擎)在包里的可执行文件名,也就是活动监视器 / `ps` 里看到的进程名。内核记的进程名(p_comm)
        /// 最多 16 字节,超了 `pgrep -x` 就对不上。
        public let engineExecutableName: String
        /// `~/Library/Logs/<displayName>/<这个>`:引擎常驻进程的日志。
        public let logFileName: String
        /// `~/Library/Logs/<displayName>/<这个>`:App 进程的 stdout / stderr。
        public let appLogFileName: String
        /// `~/Library/Logs/<displayName>/<这个>`:App 主线程卡住时采的调用栈(MainThreadWatchdog,覆盖写)。
        public let mainThreadStallFileName: String
        /// build.sh 默认装到哪(LoginItemManager 在拿不到运行中 bundle 路径时的兜底)。
        public let defaultAppBundlePath: String
        /// CFBundleURLSchemes 里那一个(Last.fm 授权回调 `<scheme>://lastfm-auth-callback` 用)。
        public let urlScheme: String

        public var appLaunchdLabel: String { bundleIdentifier }
    }

    /// 唯一的一套名字。
    public static let current = Resolved(
        displayName: "Lyrimuse",
        bundleIdentifier: "me.yudaotor.lyrimuse",
        configDirName: "lyrimuse",
        engineLaunchdLabel: "com.lyrimuse.collector",
        engineExecutableName: "lyrimuse-engine",
        logFileName: "lyrimuse.log",
        appLogFileName: "lyrimuse-app.log",
        mainThreadStallFileName: "lyrimuse-main-thread-stall.txt",
        defaultAppBundlePath: "/Applications/Lyrimuse.app",
        urlScheme: "lyrimuse"
    )

    public static var displayName: String { current.displayName }
    public static var bundleIdentifier: String { current.bundleIdentifier }
    public static var configDirName: String { current.configDirName }
    public static var engineLaunchdLabel: String { current.engineLaunchdLabel }
    public static var engineExecutableName: String { current.engineExecutableName }
    /// 认引擎进程的名字:现在的可执行文件名,加上旧名 `collector`。磁盘上的崩溃报告、换包时还没退出的旧进程都可能
    /// 带着旧名,按进程名认引擎的地方两个都要认。
    public static var engineProcessNames: [String] { [current.engineExecutableName, "collector"] }
    public static var appLaunchdLabel: String { current.appLaunchdLabel }
    public static var urlScheme: String { current.urlScheme }

    /// LyrimuseCore 里 os.Logger 的 subsystem。App 进程里就是 bundle id(诊断导出、排查都按它查);selftest 和拿 Core 编的
    /// 命令行工具没有这个 bundle id,落到 `<bundle id>.tools`,不混进 App 那份。App 自己的 Logger 只在 App 进程里跑,照写
    /// bundle id 字面量。见 15 章决策 19。
    public static let logSubsystem = resolvedLogSubsystem(mainBundleIdentifier: Bundle.main.bundleIdentifier)

    /// logSubsystem 的判法。纯函数,selftest 覆盖。
    public static func resolvedLogSubsystem(mainBundleIdentifier: String?) -> String {
        mainBundleIdentifier == bundleIdentifier ? bundleIdentifier : bundleIdentifier + ".tools"
    }
}

/// 所有落盘位置的唯一口径。App 与 Core 里任何要碰数据目录 / `~/Library/Caches` / `~/Library/Logs` / `~/Library/LaunchAgents`
/// 的地方都从这里取,不许自己拼 `homeDirectoryForCurrentUser.appendingPathComponent(…)`。
public enum LyrimusePaths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// 数据目录的新旧位置与缓存目录(见 `StorageLayout`)。
    public static var storageRoots: StorageLayout.Roots { StorageLayout.roots(home: home) }

    /// 数据目录,通常是 `~/Library/Application Support/<bundle id>`。config.json、features、enrich 缓存、歌词、设备封面、
    /// 收听日志、状态文件、单实例锁都在它下面;引擎侧用同一个目录(见 `engineEnvironment`)。进程里第一次用到时定下来、之后不变:
    /// App 的入口(`AppEntry`)先跑完搬迁再碰任何别的代码,所以 App 里拿到的一定是搬完之后的位置。
    public static var configDir: URL { resolvedConfigDir }
    private static let resolvedConfigDir = StorageLayout.activeDataDir(storageRoots)

    /// 数据目录下的一个文件或子目录。
    public static func configFile(_ name: String) -> URL { configDir.appendingPathComponent(name) }

    /// `~/Library/Caches/<bundle id>`:删了只会重新下载或重算的东西 —— 动态封面、Sparkle 的下载缓存(各用自己的子目录),
    /// 以及引擎和 App 共用的查询缓存(`StorageLayout.cacheFileNames`)。名字带 cache、实际是权威数据的(enrich 缓存、
    /// 设备封面 `artwork/`)留在数据目录。见 03 章决策 65、14 章决策 136。
    public static var cachesDir: URL { storageRoots.caches }

    /// 缓存目录下的一个文件或子目录。
    public static func cacheFile(_ name: String) -> URL { cachesDir.appendingPathComponent(name) }

    public static var launchAgentsDir: URL { home.appendingPathComponent("Library/LaunchAgents") }
    public static func launchAgentPlist(label: String) -> URL { launchAgentsDir.appendingPathComponent("\(label).plist") }

    /// build.sh 默认安装位置的 .app。
    public static var defaultAppBundleURL: URL { URL(fileURLWithPath: LyrimuseIdentity.current.defaultAppBundlePath) }

    /// 包里那份歌词引擎(引擎)二进制。App 装常驻 job、spawn 每一个一次性子命令都从这里取。
    public static var bundledEnginePath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(LyrimuseIdentity.engineExecutableName)").path
    }

    /// 传给引擎的环境变量 —— 常驻 job 的 plist(`EnvironmentVariables`)和 App spawn 的每一个一次性子命令
    /// (search-lyrics / healthcheck / backfill…)都要带上:路径以这里为准,引擎自己的默认值只是兜底。
    /// 传的值等于引擎的默认值,照样要传 —— 只留一条代码路径,两侧默认值哪天对不上也不会读到两份数据。
    /// Go 侧的读取方是 `paths.go` 的 `configDir()` / `cacheDir()` / `logFilePath()` / `appBundleID()`。
    public static var engineEnvironment: [String: String] {
        [
            "LYRIMUSE_CONFIG_DIR": configDir.path,
            "LYRIMUSE_CACHE_DIR": cachesDir.path,
            "LYRIMUSE_LOG_FILE": LogFiles.engine.path,
            // companion launch(播放器起来了顺手拉起 App)要 `open -b` 的 bundle id 也从这里下发,Go 侧不写死。
            "LYRIMUSE_APP_BUNDLE_ID": LyrimuseIdentity.bundleIdentifier,
        ]
    }

    /// 给 `Process.environment` 用:在继承的环境上叠加上面两项(子进程默认继承父进程环境,一旦显式设了
    /// environment 就只有你给的那些,所以必须先拿父进程的再叠)。
    public static func engineProcessEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        for (key, value) in engineEnvironment { env[key] = value }
        return env
    }
}

/// 两侧日志文件的落点:`~/Library/Logs/Lyrimuse/`(`StorageLayout.Roots.logs`)。唯一口径:EngineServiceManager 写 plist、
/// DiagnosticsExporter 读文件、引擎侧经环境变量 LYRIMUSE_LOG_FILE 拿到的都是这一份;引擎不带环境变量时的默认值在
/// `lyrimuse-engine/paths.go` 的 `logFilePath()`,uninstall.sh 的清理列表(那边是 shell)手工同步。旧版本直接放在
/// `~/Library/Logs/` 下,`StorageMigration` 启动时挪进来。
public enum LogFiles {
    public static var directory: URL { LyrimusePaths.storageRoots.logs }
    private static var logsDir: URL { directory }

    /// 搬家时要挪的文件:引擎日志和它的三份轮转归档(名字同 `lyrimuse-engine/logrotate.go`)、App 的 stderr 和归档、主线程卡顿采样。
    public static var fileNames: [String] {
        let engine = LyrimuseIdentity.current.logFileName
        let app = LyrimuseIdentity.current.appLogFileName
        return [engine, engine + ".old", engine + ".old.1", engine + ".old.2", app, app + ".old",
                LyrimuseIdentity.current.mainThreadStallFileName]
    }

    /// 引擎常驻进程的日志(launchd 的 StandardErrorPath,也是引擎自己打开并按大小轮转的那份)。
    public static var engine: URL { logsDir.appendingPathComponent(LyrimuseIdentity.current.logFileName) }

    /// App 进程由 launchd 拉起时的 stdout / stderr(单独一份;此前跟引擎共用
    /// `lyrimuse.log`,两个进程两种格式两种时区混在一个文件里,launchctl 子进程漏出来的报错也
    /// 分不清是谁的)。正常情况下几乎是空的 —— App 的日志走 os.Logger;能落进来的只有 Swift
    /// 运行时的 fatal 信息、被子进程漏出的 stderr 这类"本不该有"的东西,正因为如此它排查崩溃时最有用。
    public static var appStderr: URL { logsDir.appendingPathComponent(LyrimuseIdentity.current.appLogFileName) }

    /// App 在崩溃前自己留的说明(`WindowFrameLimit`),一个进程号一份,扫崩溃报告时补进对应那份。
    public static var crashNotes: URL { logsDir.appendingPathComponent("crash-notes") }

    /// App 主线程卡住时 MainThreadWatchdog 用 `/usr/bin/sample` 采的调用栈,最近一次。之前的几份改名留在同目录
    /// (`MainThreadStallArchive`)。诊断导出带上 7 天内的最近一次。
    public static var mainThreadStall: URL {
        logsDir.appendingPathComponent(LyrimuseIdentity.current.mainThreadStallFileName)
    }
}
