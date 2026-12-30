import AppKit
import CoreServices
import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "automation-permission")

// 查/请求"自动化"权限(允许这个 App 用 Apple Event 控制 Music.app)——只覆盖
// Lyrimuse 自己这一份身份,给 AppleMusicPositionClient 读精确播放进度用。
// 引擎采集器是完全独立的系统进程/独立签名身份,自己也会发同类 Apple Event
// (专辑预取、它自己的精确进度),但那是 TCC 数据库里单独一条记录——这里没有任何
// API 能查到或触发它,设置页面对引擎那份只给一句说明文字+跳系统设置的按钮。
//
// 用到的 AEDeterminePermissionToAutomateTarget/AECreateDesc 是老的 Apple Event
// Manager API:noErr(0)=已授权、errAEEventNotPermitted(-1743)=已拒绝、
// errAEEventWouldRequireUserConsent(-1744)=还没问过(askIfNeeded=false 时不会弹窗,
// 只读现状)、procNotFound(-600)=目标应用标识符查不到(极端情况,当"还没问过"处理)。
// event class/id 用 typeWildCard 是 Apple 文档里"查这个 App 整体自动化权限"的标准
// 写法,不是针对某个具体事件。
enum MusicAutomationPermissionStatus: Sendable {
    case authorized
    case denied
    case notDetermined

    var isAuthorized: Bool { self == .authorized }

    var grant: AutomationAlert.Grant {
        switch self {
        case .authorized: return .authorized
        case .denied: return .denied
        case .notDetermined: return .undetermined
        }
    }
}

enum MusicAutomationPermission {
    private static let musicBundleID = "com.apple.Music"

    private struct CheckKey: Hashable, Sendable {
        let bundleID: String
        let askIfNeeded: Bool
    }

    /// `AEDeterminePermissionToAutomateTarget` 可能无限期阻塞(见 02 章决策 8)。
    /// 一律经这道闸调 `check(bundleID:askIfNeeded:)`,别在主线程或 `Task.detached` 里直接调。
    private static let gate = BlockingCallGate<CheckKey, MusicAutomationPermissionStatus>(
        label: "me.yudaotor.lyrimuse.automation-permission")

    /// 只读查询的等待上限。正常一次 3–48ms,超过这个数就当"这次查不到"。
    static let readTimeout: Double = 2

    /// `check(bundleID:askIfNeeded:)` 的异步版:在专用线程上查,超时返回 nil(= 这次没拿到结果,
    /// 不是"已拒绝")。同一目标、同一 `askIfNeeded` 的并发请求合并成一次系统调用。
    static func status(bundleID: String, askIfNeeded: Bool,
                       timeout: Double = readTimeout) async -> MusicAutomationPermissionStatus? {
        await withCheckedContinuation { continuation in
            gate.run(key: CheckKey(bundleID: bundleID, askIfNeeded: askIfNeeded), timeout: timeout,
                     work: { check(bundleID: bundleID, askIfNeeded: askIfNeeded) },
                     completion: { continuation.resume(returning: $0) })
        }
    }

    /// 请求等超时之后,接着等那次还没返回的系统调用:用户迟些才点对话框时靠它拿到结论。不发起新的请求,已经返回了就是 nil。
    static func lateAnswer(bundleID: String) async -> MusicAutomationPermissionStatus? {
        await withCheckedContinuation { continuation in
            let joined = gate.join(key: CheckKey(bundleID: bundleID, askIfNeeded: true)) { continuation.resume(returning: $0) }
            if !joined { continuation.resume(returning: nil) }
        }
    }

    // askIfNeeded=true 且当前还没问过时,这一步会真的弹出系统的自动化授权对话框——
    // 跟第一次真的发送 Apple Event 弹出的是同一个系统机制,不是自己画的假弹窗。
    // 已经问过(不管授权还是拒绝)时,系统不会重复弹窗,直接照原样返回结果。
    @discardableResult
    static func check(askIfNeeded: Bool) -> MusicAutomationPermissionStatus {
        check(bundleID: musicBundleID, askIfNeeded: askIfNeeded)
    }

    /// 同上,但目标可以是任意 App(加:浏览器歌词同步也要问同一份权限 ——
    /// `BrowserPositionProbe` 靠 Apple Event 让浏览器执行 JS,跟读 Music.app 播放头是
    /// **同一个** TCC 类别,只是目标换成了 Chrome/Edge/Arc/Safari)。
    ///
    /// **目标 App 没在运行时问不出来** —— 见 `requestWithTimeout` 上那段的
    /// 实测记录:那时 `AECreateDesc` 按 bundle id 解析不到进程,落进下面的 `procNotFound`
    /// 分支被当成"还没问过"静默返回,**系统弹窗压根不出现**。所以 `.notDetermined` 有两种
    /// 完全不同的含义(真没问过 / 目标没跑),调用方要自己用 `isRunning` 区分,别把后者
    /// 显示成"未授权"——那是假阴性。
    ///
    /// 本进程查到「拒绝」时,交给新起的一个本程序进程再查一次,以它的结论为准:App 长时间运行后,
    /// 系统可能丢掉本进程的发送方身份,声明了脚本权限分组的目标(音乐、Safari、Spotify)就一律回拒绝,
    /// 授权其实还在(02 章决策 377)。
    @discardableResult
    static func check(bundleID: String, askIfNeeded: Bool) -> MusicAutomationPermissionStatus {
        let status = query(bundleID: bundleID, askIfNeeded: askIfNeeded)
        guard status == .denied, let fresh = freshProcessStatus(bundleID: bundleID) else { return status }
        if fresh != .denied {
            logger.notice("automation status for \(bundleID, privacy: .public): denied in-process, \(word(fresh), privacy: .public) in a fresh process")
        }
        return fresh
    }

    /// 新进程查询用的启动参数:`<本程序> --automation-status <bundle id>`,只查不弹窗,标准输出一个词就退出。
    static let freshProcessFlag = "--automation-status"
    static let freshProcessTimeout: TimeInterval = 1.5

    /// 刚复查过的结论留这么久:设置页开着时每 2 秒查一次,真被拒绝的那几家别每次都起一个进程。
    private static let freshProcessReuse: TimeInterval = 10
    private static let freshProcessCache = OSAllocatedUnfairLock<[String: (at: Date, status: MusicAutomationPermissionStatus)]>(initialState: [:])

    private static func freshProcessStatus(bundleID: String) -> MusicAutomationPermissionStatus? {
        if let hit = freshProcessCache.withLock({ $0[bundleID] }), abs(hit.at.timeIntervalSinceNow) < freshProcessReuse {
            return hit.status
        }
        guard let status = queryInFreshProcess(bundleID: bundleID) else { return nil }
        freshProcessCache.withLock { $0[bundleID] = (Date(), status) }
        return status
    }

    private static func queryInFreshProcess(bundleID: String) -> MusicAutomationPermissionStatus? {
        guard let executable = Bundle.main.executablePath,
              let result = ProcessRunner.run(executable, [freshProcessFlag, bundleID], timeout: freshProcessTimeout),
              !result.timedOut, result.status == 0 else { return nil }
        return status(fromWord: String(decoding: result.stdout, as: UTF8.self))
    }

    static func word(_ status: MusicAutomationPermissionStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .notDetermined: return "notDetermined"
        }
    }

    static func status(fromWord text: String) -> MusicAutomationPermissionStatus? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "authorized": return .authorized
        case "denied": return .denied
        case "notDetermined": return .notDetermined
        default: return nil
        }
    }

    /// `AppEntry.main` 最先调:带 `freshProcessFlag` 启动时查一次、写出结论就退出,不起 App。
    /// 查询放在别的线程上,主线程等满 `freshProcessTimeout` 还没结果就以非零码退出。
    static func runFreshProcessQueryIfRequested(arguments: [String] = CommandLine.arguments) {
        guard let i = arguments.firstIndex(of: freshProcessFlag), i + 1 < arguments.count else { return }
        let bundleID = arguments[i + 1]
        Thread.detachNewThread {
            let status = query(bundleID: bundleID, askIfNeeded: false)
            FileHandle.standardOutput.write(Data((word(status) + "\n").utf8))
            exit(0)
        }
        Thread.sleep(forTimeInterval: freshProcessTimeout)
        exit(1)
    }

    private static func query(bundleID: String, askIfNeeded: Bool) -> MusicAutomationPermissionStatus {
        var target = AEAddressDesc()
        let bundleIDBytes = Array(bundleID.utf8)
        guard AECreateDesc(
            DescType(typeApplicationBundleID),
            bundleIDBytes,
            bundleIDBytes.count,
            &target
        ) == noErr else {
            return .notDetermined
        }
        defer { AEDisposeDesc(&target) }

        let status = AEDeterminePermissionToAutomateTarget(
            &target,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            askIfNeeded
        )
        switch status {
        case noErr:
            return .authorized
        case OSStatus(errAEEventNotPermitted):
            return .denied
        default:
            // errAEEventWouldRequireUserConsent(-1744)/procNotFound(-600)/其它任何
            // 没见过的返回值,都当"还没有确定结果"处理——宁可多问一次,也不要把
            // 一个模糊状态误判成"已拒绝"从而永远不再给用户开口的机会。
            return .notDetermined
        }
    }

    // 系统设置里"隐私与安全性 → 自动化"面板——被拒绝后官方没有 API 能再触发一次
    // 系统弹窗,只能引导用户自己去这里手动打开;跟引擎那份权限共用同一个
    // 面板,一个跳转按钮足够覆盖两边的"去看看"需求。
    static var systemSettingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    }

    // LyricsOverlayView/GlobalHotkeys 两处"播放控制按钮/快捷键点了才校验权限"逻辑
    // 共用这一个入口——只有选了 Apple Music 才需要真的查这个权限(MusicPlaybackController
    // 也只在这个分支发 AppleScript);QQ 音乐/网易云音乐走 media-control(系统级
    // MediaRemote),完全不需要"自动化"权限。之前这两处都直接调
    // check(askIfNeeded:),QQ 音乐/网易云音乐用户从没被问过、也永远不会被问这个权限
    // (他们的播放器压根不需要),check() 对他们只会返回 .notDetermined/.denied——
    // 导致播放控制按钮/快捷键在选了这两个播放器时永远进不了下面这一步,是接入这两个
    // 播放器时遗留下来一直没修的坑,这次一起补上。
    static func checkForCurrentPlayer(askIfNeeded: Bool) -> Bool {
        guard PlaybackPlayerPreference.isExclusivelyAppleMusic else { return true }
        return check(askIfNeeded: askIfNeeded).isAuthorized
    }

    // GlobalHotkeys(播放/暂停/上一首/下一首)+ LyricsOverlayView/NotchLyricsView 的
    // 播放控制按钮,一共 5 个调用点专用的安全版本。这几处别直接同步调上面的
    // checkForCurrentPlayer(askIfNeeded: true):它在还没问过、真的需要询问系统时会触达
    // AEDeterminePermissionToAutomateTarget,正是 requestWithTimeout() 那段注释里点名"在主线程调用
    // 可能永久挂起"的风险点,足以把整个 App UI 冻住。已经确定过的状态
    // (authorized/denied)不碰这条风险路径,直接同步返回;只有真的还没问过、且调用方
    // 明确要求"可以顺便问一下"时,才走 requestWithTimeout() 同一套"真正检查 vs 超时"
    // 赛跑机制——传 launchMusicAppIfNeeded: false,不像"设置/引导页显式点请求权限
    // 按钮"那样为了拿到弹窗去后台拉起 Music.app:播放控制快捷键是被动触发的日常操作,
    // 不该有"按一下播放/暂停,Music.app 却在后台悄悄启动"这种意料之外的副作用。
    static func checkForCurrentPlayerSafely(askIfNeeded: Bool) async -> Bool {
        guard PlaybackPlayerPreference.isExclusivelyAppleMusic else { return true }
        return await checkAppleMusicSafely(askIfNeeded: askIfNeeded)
    }

    /// 跟上面同一套"安全检查",但**不看设置里选的是哪个播放器**——给"这一刻实际在播的就是
    /// Apple Music"这种场景用。
    ///
    /// 为什么需要它:上面那个函数在设置值不是 .appleMusic 时直接返回 true(前提是"别的播放器
    /// 不需要这个权限")。但设置成"自动识别"时,实际在播的完全可能就是 Apple Music —— 这时
    /// 那个前提不成立,直接返回 true 等于跳过了真正需要的权限检查,后面的 AppleScript 会静默
    /// 失败。悬浮窗那颗"喜欢"就是这种情况(见 PlaybackCoordinator.toggleFavorited)。
    /// 读现状超时(返回 nil)时直接当没权限,不再去请求:那一刻系统查询已经卡住,再请求只会一起卡。
    static func checkAppleMusicSafely(askIfNeeded: Bool) async -> Bool {
        guard let current = await status(bundleID: musicBundleID, askIfNeeded: false) else { return false }
        if current != .notDetermined { return current.isAuthorized }
        guard askIfNeeded else { return false }
        let result = await requestWithTimeout(launchMusicAppIfNeeded: false)
        return result?.isAuthorized ?? false
    }

    // 实测坐实:全新安装(TCC 对这个 App 完全没有历史记录)的机器上,
    // OnboardingView/SettingsView 直接在按钮点击回调里同步调 check(askIfNeeded: true)
    // 会把整个 App UI 冻结、表现成"点了没反应"——这不是这个 App 自己写错了什么,是
    // AEDeterminePermissionToAutomateTarget 本身有据可查的系统级已知问题:在主线程
    // 调用时有时会直接永久挂起(SpamSieve 也踩过同一个坑,见开发时调研到的
    // Michael Tsai 博客记录),官方建议是挪到后台线程调,并且要接受"结果可能压根
    // 不会来"这个现实,不能让 UI 死等。
    //
    // 检查经 `status(...)` 走专用线程,超时返回 nil(代表"还不确定",不是"已拒绝")。
    // 超时不取消那次系统调用,它可能一直在后台挂着;调用方应该在后续别的时机
    // (.onAppear、App 重新变为前台)用 askIfNeeded:false 再读一次最新状态,
    // 覆盖"用户后来自己去系统设置手动开了、但这次请求已经放弃等待"这种情况。
    // 别换回 withTaskGroup 做超时赛跑:任务组退出前要等所有子任务结束,卡住的检查不返回,
    // 超时分支赢了也出不来。
    // launchMusicAppIfNeeded 默认 true(SettingsView/OnboardingView 这两个"用户显式点
    // 请求权限按钮"的场景需要——不然 Music.app 没在运行时权限弹窗根本不出现,见下面
    // ensureAppRunning 调用点的注释);checkForCurrentPlayerSafely(播放控制快捷键/
    // 按钮专用)传 false,理由见那边的注释。
    static func requestWithTimeout(seconds: Double = 8, launchMusicAppIfNeeded: Bool = true) async -> MusicAutomationPermissionStatus? {
        await requestWithTimeout(bundleID: musicBundleID, seconds: seconds,
                                 launchIfNeeded: launchMusicAppIfNeeded)
    }

    /// 同上,目标任意。浏览器那条路(设置页「网页播放器」卡)走这个。
    static func requestWithTimeout(bundleID: String, seconds: Double = 8,
                                   launchIfNeeded: Bool = true) async -> MusicAutomationPermissionStatus? {
        // 实测坐实:Music.app 没在运行时点"请求权限",
        // 系统授权对话框根本不弹——不是超时/挂起,是压根没问。AECreateDesc 按
        // bundle ID 解析目标时,如果找不到对应的运行中进程,大概率直接落到下面
        // procNotFound(-600)分支,被当成"还没问过"静默返回,从来没有真正触发过
        // TCC 的系统弹窗。AEDeterminePermissionToAutomateTarget 的文档说它不需要
        // 目标在运行,但这台机器上的实际行为对不上文档——所以在真正发起检查之前,
        // 先确保目标 App 处于运行状态,让 bundle ID 一定能解析到一个真实进程。
        // 用 activates=false 后台启动,不抢用户当前焦点,跟 AppDelegate.swift 里
        // 「打开 Lyrimuse 时启动播放器」那半用的是同一个"后台起、别抢前台"的做法。
        if launchIfNeeded {
            await ensureAppRunning(bundleID: bundleID, guardsFocus: true)
        }
        return await status(bundleID: bundleID, askIfNeeded: true, timeout: seconds)
    }

    /// 不再是 private:「前往专辑/艺人」「你的常听」那两条 music:// 深链
    /// 跳转也需要同一件事——Music.app 没在跑时直接 `NSWorkspace.shared.open(music://…)`
    /// 会被吞:LaunchServices 把"启动 App"和"打开这个 URL"两件事一起扔过去,冷启动流程
    /// 走到能接 Apple Event 那一步之前 URL 就丢了,用户看到的是"App 打开了,但停在上次
    /// 退出时的页面"而不是跳到链接指的那一页(现象是)。跟这里已经解决
    /// 过的"TCC 查权限前必须先让 Music.app 存在"是同一个根因,直接复用。
    /// 调用方拉起之后紧接着 `open(music://…)` 把 Music 带到前台,这一步不挂还前台的守卫。
    static func ensureMusicAppRunning() async {
        await ensureAppRunning(bundleID: musicBundleID, guardsFocus: false)
    }

    /// 这个 bundle id 在跑没跑。`.notDetermined` 的两种含义要靠它区分(见 `check(bundleID:)`)。一轮里判好几个时传同一份 `table`。
    static func isRunning(bundleID: String, table: PlayerProcess.ProcessTable? = nil) -> Bool {
        PlayerProcess.isRunning(bundleID: bundleID, includingAliases: false, table: table)
    }

    /// 同 `ensureMusicAppRunning`,目标任意。
    ///
    /// 这一步会**后台启动别人的 App**(`activates = false`,不抢焦点)。只在用户**显式点了
    /// "请求授权"**时才调 —— 别把它挂在"配对成功"这种顺带的路径上:用户点的是"把这个浏览器
    /// 加进列表",不是"现在把我的浏览器打开"。
    ///
    /// `guardsFocus`:拉起后它自己跳到前台就还回去(`PlayerLaunchFocusGuard`)。拉起之后本来就要把它带到前台的调用方传 false,
    /// 不然那次带到前台会被当成冷启动抢前台压回去。见 02 章决策 279。
    static func ensureAppRunning(bundleID: String, guardsFocus: Bool) async {
        guard !isRunning(bundleID: bundleID) else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            logger.error("cannot resolve app URL by bundle id, skip pre-launch")
            return
        }
        logger.notice("target app not running, launching in background before requesting automation permission")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        if guardsFocus {
            await PlayerLaunchFocusGuard.begin(launching: [PlayerBundleAliases.all(for: bundleID)], keepSelf: true)
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } catch {
            logger.error("failed to launch app before permission request: \(error.localizedDescription, privacy: .public)")
        }
    }
}
