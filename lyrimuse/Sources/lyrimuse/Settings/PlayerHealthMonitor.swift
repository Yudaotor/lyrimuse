import AppKit
import Combine
import LyrimuseCore

/// 给设置侧栏「播放器」项供警告徽标用的轻量监视器。
///
/// 播放器页(`PlayerSettingsTab`)自己维护着四个异常态,但都是页面私有 @State、只在那一页可见
/// 时刷新——用户停在「歌词」页时对"引擎挂了"毫无感知。这里把其中两条**硬故障**提出来,
/// 外加权限卡里那几项(自动化没开、完全磁盘访问被拒、缺辅助功能),状态源跟权限卡同一份(`FullDiskAccessPermission` /
/// `AccessibilityPermission`,读的是引擎发布的文件与一次系统调用,主线程直接读),
/// 设置窗口开着的整个期间都盯着(`SettingsView` 的 onAppear/onDisappear 启停),判定规则在
/// Core 的 `PlayerHealth`(纯函数,selftest 钉住),这里只负责读值。
///
/// 成本:两项都**不能在主线程同步做**,一律下到后台线程,同一时刻最多一次在飞。
/// - 自动化权限查询是一次 `AEDeterminePermissionToAutomateTarget`(不弹窗)。 它不是微秒级:
///    真机 `sample` 抓栈,主线程在它底下的 `semaphore_wait_trap` 上等(跨进程问 tccd),
///    独立脚本量 10 次:min 3.25ms / 中位 4.2ms / 首次 47.5ms。每 2s 一次、任何分页都在跑,
///    正好撞上用户点击那一下就会掉一帧。
///  - 引擎状态的权威来源是 `launchctl print`,要起一个子进程。每拍先用 `EngineDaemonProbe` 看一眼
///    常驻进程(不起子进程):还是上次那个 pid、或者照旧没有进程,就沿用上次 launchd 的结论,最多沿用
///    `launchdRecheckSeconds`;进程变了(启停服务、崩溃重启)才再问。页面直接用这里发布的 `engineState`。
///
/// 只在设置窗口**看得见**时跑:`SettingsView` 按窗口可见性启停(被挡住 / 最小化时 stop,重新看得见时
/// start,start 会先补查一次)。计时器带误差,让系统合并唤醒。
/// 刻意不进监视器的两项:引擎版本比对(要起引擎子进程)、通知权限(不是播放器健康)。
@MainActor
final class PlayerHealthMonitor: ObservableObject {
    @Published private(set) var warnings: [PlayerHealth.Warning] = []
    /// 自动化权限没开的那几家,徽标说明里点名用。
    @Published private(set) var automationMissingPlayers: [PlaybackPlayer] = []
    /// 完全磁盘访问被拒 / 缺辅助功能的那几家,同上。
    @Published private(set) var fullDiskAccessDeniedPlayers: [PlaybackPlayer] = []
    @Published private(set) var accessibilityMissingPlayers: [PlaybackPlayer] = []
    /// 最近一次读到的引擎服务状态;nil = 还没读过。播放器页那张卡片直接用它。
    @Published private(set) var engineState: LaunchdJobState?
    /// 最近一次读到的「没在跑」是 App 自己重启引擎造成的,不算要处理。跟 `engineState` 同一次读数,先于它更新。
    private(set) var engineExcused = false
    /// 权限卡此刻把引擎那一行放在「需要处理」里没有(页面没开过为 nil)。只给 `debug/state` 看。
    var engineShownAsProblem: Bool?
    /// 正在显示的设置窗口那一个。只给 `debug/state` 看。
    private(set) static weak var visible: PlayerHealthMonitor?

    var debugState: [String: Any] {
        ["engineState": engineState.map { String(describing: $0) as Any } ?? NSNull(), "engineExcused": engineExcused,
         "engineShownAsProblem": engineShownAsProblem.map { $0 as Any } ?? NSNull(), "warnings": warnings.map { String(describing: $0) }]
    }

    /// 徽标的悬停说明;没有警告时为 nil(侧栏据此决定画不画徽标)。
    var warningText: String? {
        guard !warnings.isEmpty else { return nil }
        // 分隔符跟着界面语言走(英文是「; 」),别写死全角分号。
        return warnings.map(description).joined(separator: L10n.t("；"))
    }

    private var timer: AnyCancellable?
    private var activationObserver: AnyCancellable?
    private var refreshInFlight = false
    /// 上一次真的问 launchd 的时刻(`systemUptime`);nil = 还没问过。
    private var lastLaunchdQueryAt: TimeInterval?
    /// 常驻进程看着没变时,launchd 的结论最多沿用这么久。
    static let launchdRecheckSeconds: TimeInterval = 60

    func start() {
        Self.visible = self
        guard timer == nil else { return }
        refresh()
        timer = Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
        // 用户切去系统设置改权限再切回来,不等下一拍。
        activationObserver = NotificationCenter.default
            .publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refresh() }
    }

    func stop() {
        timer = nil
        activationObserver = nil
    }

    /// 这几家里自动化权限缺着的(查询不弹窗,超时当没被拒)。不在主线程上跑:挑查哪个版本、判在不在跑都可能要问
    /// launchservicesd,`refresh` 每 2 秒一拍。见 02 章决策 262。只有问不出结论的那几家才判在不在跑,整轮最多翻一遍进程表(02 章决策 382)。
    nonisolated static func automationMissing(_ targets: [PlaybackPlayer]) async -> Set<PlaybackPlayer> {
        var missing: Set<PlaybackPlayer> = []
        let table = PlayerProcess.ProcessTable()
        for player in targets {
            let bundleID = PlayerBundleAliases.automationBundleID(for: player)
            let status = await MusicAutomationPermission.status(bundleID: bundleID, askIfNeeded: false)
            let grant: AutomationAlert.Grant? = switch status {
            case .authorized: .authorized
            case .denied: .denied
            case .notDetermined: .undetermined
            case nil: nil
            }
            if PlayerHealth.automationIsMissing(
                grant, isRunning: MusicAutomationPermission.isRunning(bundleID: bundleID, table: table)) {
                missing.insert(player)
            }
        }
        return missing
    }

    /// 遥测用的一次性查询:勾选的、本机装了的播放器里缺的三种权限(`Telemetry.permissionTag` 写法),跟设置页权限卡同一套判据。
    static func telemetryPermissionGaps() async -> [String] {
        let selection = FeatureSettingsStore.shared.players
        let permissions = PlayerAutomationPermissions.shared
        let targets = PlayerHealth.automationMissingPlayers(
            selection: selection, isInstalled: permissions.isInstalled, isMissing: { _ in true })
        let fullDisk = FullDiskAccessPermission.shared
        await fullDisk.reload()
        let fullDiskVisible = fullDisk.visiblePlayers(for: selection)
        let fullDiskDenied = PlayerHealth.fullDiskAccessDeniedPlayers(visible: fullDiskVisible, grant: fullDisk.grant(fullDiskVisible))
        let accessibility = AccessibilityPermission.shared
        accessibility.refresh()
        let accessibilityMissing = PlayerHealth.accessibilityMissingPlayers(
            visible: accessibility.visiblePlayers(for: selection), allows: { accessibility.missing([$0]).isEmpty })
        let automation = await automationMissing(targets)
        return targets.filter { automation.contains($0) }.map { Telemetry.permissionTag(.automation, $0) }
            + fullDiskDenied.map { Telemetry.permissionTag(.fullDisk, $0) }
            + accessibilityMissing.map { Telemetry.permissionTag(.accessibility, $0) }
    }

    /// 立刻查一次(页面刚出现时调)。在飞时不重复起。引擎状态照样按 `EngineDaemonProbe` 的规则决定沿用还是再问 launchd;
    /// 要权威结论的(启停服务的按钮)自己等 `EngineServiceManager.waitForPendingOperations()`。
    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        // 主线程能直接读的先读好:要查权限的那几家 = 当前选择需要自动化权限的 ∩ 本机装了
        // (同设置页权限卡那份列表,见 `PlayerHealth.automationMissingPlayers`)。
        let selection = FeatureSettingsStore.shared.players
        let permissions = PlayerAutomationPermissions.shared
        let targets = PlayerHealth.automationMissingPlayers(
            selection: selection, isInstalled: permissions.isInstalled, isMissing: { _ in true })
        let engineEnabled = AppSettings.shared.engineServiceEnabled
        let fullDisk = FullDiskAccessPermission.shared
        let accessibility = AccessibilityPermission.shared
        accessibility.refresh()
        let accessibilityMissing = PlayerHealth.accessibilityMissingPlayers(
            visible: accessibility.visiblePlayers(for: selection), allows: { accessibility.missing([$0]).isEmpty })
        // 跨进程的查询和读文件都下到后台:launchctl 在 Task.detached 里,AE 权限走
        // `MusicAutomationPermission.status`(专用线程 + 超时,超时当"没被拒"),完全磁盘访问的状态文件走
        // `FullDiskAccessPermission.reload`;结果回到主 actor 再碰 self。askIfNeeded 必须是 false——这里绝不能弹系统授权框。
        // Task { } 继承本类的 @MainActor 隔离,weak self 在这里解包不算"并发代码里引用捕获变量"
        // (原来整段包在 Task.detached 里、在 MainActor.run 闭包内解包,编译器会告警,Swift 6 是 error)。
        let lastState = engineState
        let lastQueryAt = lastLaunchdQueryAt
        let maxAge = Self.launchdRecheckSeconds
        let askedAt = ProcessInfo.processInfo.systemUptime
        Task { [weak self] in
            let (engine, queriedAt) = await Task.detached(priority: .utility) { () -> (LaunchdJobState, TimeInterval?) in
                let now = ProcessInfo.processInfo.systemUptime
                if let lastState, !EngineDaemonProbe.needsLaunchdQuery(
                    last: lastState, secondsSinceQuery: lastQueryAt.map { now - $0 },
                    daemonPID: EngineDaemonProbe.daemonPID(), maxAge: maxAge) {
                    return (lastState, nil)
                }
                return (EngineServiceManager.state, now)
            }.value
            let missing = await Self.automationMissing(targets)
            await fullDisk.reload()
            let fullDiskVisible = fullDisk.visiblePlayers(for: selection)
            let fullDiskDenied = PlayerHealth.fullDiskAccessDeniedPlayers(visible: fullDiskVisible, grant: fullDisk.grant(fullDiskVisible))
            guard let self else { return }
            self.refreshInFlight = false
            if let queriedAt { self.lastLaunchdQueryAt = queriedAt }
            self.engineExcused = EngineRestartCoordinator.shared.excusesDowntime(running: engine.isRunning, askedAt: askedAt)
            if engine != self.engineState { self.engineState = engine }
            let missingPlayers = targets.filter { missing.contains($0) }
            if missingPlayers != self.automationMissingPlayers { self.automationMissingPlayers = missingPlayers }
            if fullDiskDenied != self.fullDiskAccessDeniedPlayers { self.fullDiskAccessDeniedPlayers = fullDiskDenied }
            if accessibilityMissing != self.accessibilityMissingPlayers { self.accessibilityMissingPlayers = accessibilityMissing }
            let latest = PlayerHealth.warnings(.init(
                automationMissingPlayers: missingPlayers,
                engineServiceEnabled: engineEnabled, engineRunning: engine.isRunning || self.engineExcused,
                fullDiskAccessDeniedPlayers: fullDiskDenied, accessibilityMissingPlayers: accessibilityMissing))
            if latest != self.warnings { self.warnings = latest }
        }
    }

    func description(_ warning: PlayerHealth.Warning) -> String {
        switch warning {
        case .automationMissing:
            return String(format: L10n.t("%@ 的自动化权限未开启，播放状态可能不准确"), Self.names(automationMissingPlayers))
        case .engineNotRunning: return L10n.t("歌词引擎未运行，歌词不会更新")
        case .fullDiskAccessDenied: return Self.fullDiskAccessText(fullDiskAccessDeniedPlayers)
        case .accessibilityMissing: return Self.accessibilityText(accessibilityMissingPlayers)
        }
    }

    /// 少了完全磁盘访问权限,这几家分别读不到什么。侧栏徽标和「需要处理」卡共用。
    static func fullDiskAccessText(_ players: [PlaybackPlayer]) -> String {
        fullDiskAccessReasons(players).joined(separator: L10n.t("；"))
    }

    /// `fullDiskAccessText` 拆开的每一段,用途相同的几家并成一段。
    static func fullDiskAccessReasons(_ players: [PlaybackPlayer]) -> [String] {
        // 按用途分开说(`fullDiskAccessUse`):读歌词缓存的那几家读不到本机歌词,只读队列的那几家读不到播放队列。
        var parts: [String] = []
        let lyrics = players.filter { $0.fullDiskAccessUse == .readsLyricsAndQueue }
        if !lyrics.isEmpty {
            parts.append(String(format: L10n.t("未获得完全磁盘访问权限，无法读取 %@ 的本机歌词"), names(lyrics)))
        }
        let library = players.filter { $0.fullDiskAccessUse == .readsLyricsQueueFavoritesAndCovers }
        if !library.isEmpty {
            parts.append(String(format: L10n.t("未获得完全磁盘访问权限，无法读取 %@ 的本机歌词、封面和喜欢列表"), names(library)))
        }
        let queue = players.filter { $0.fullDiskAccessUse == .readsQueue }
        if !queue.isEmpty {
            parts.append(String(format: L10n.t("未获得完全磁盘访问权限，无法读取 %@ 的播放队列"), names(queue)))
        }
        let transcripts = players.filter { $0.fullDiskAccessUse == .readsTranscripts }
        if !transcripts.isEmpty {
            parts.append(String(format: L10n.t("未获得完全磁盘访问权限，无法读取 %@ 的单集文字稿"), names(transcripts)))
        }
        let songCache = players.filter { $0.fullDiskAccessUse == .readsSongCache }
        if !songCache.isEmpty {
            parts.append(String(format: L10n.t("未获得完全磁盘访问权限，无法读取 %@ 的歌曲时长、歌词和歌曲页"), names(songCache)))
        }
        return parts
    }

    /// 少了辅助功能权限,这几家分别用不了什么。同上。
    static func accessibilityText(_ players: [PlaybackPlayer]) -> String {
        accessibilityReasons(players).joined(separator: L10n.t("；"))
    }

    /// `accessibilityText` 拆开的每一段,用途相同的几家并成一段。
    static func accessibilityReasons(_ players: [PlaybackPlayer]) -> [String] {
        // 按用途分开说(`accessibilityUse`):读进度的那几家校准不了,按菜单项的那几家不显示随机、循环、喜欢键,只按喜欢的那几家没有喜欢键,Reamp 没有随机、循环键、失焦时也控制不了。
        var parts: [String] = []
        let progress = players.filter { $0.accessibilityUse == .calibratesProgress }
        if !progress.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，无法校准 %@ 的播放进度"), names(progress)))
        }
        let playMode = players.filter { $0.accessibilityUse == .switchesPlayMode }
        if !playMode.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 不显示随机、循环与喜欢按钮，失去焦点时也无法控制播放"), names(playMode)))
        }
        let playback = players.filter { $0.accessibilityUse == .controlsPlayback }
        if !playback.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 不显示喜欢按钮，失去系统媒体焦点时也无法控制暂停、恢复和切换上一首或下一首"), names(playback)))
        }
        let transport = players.filter { $0.accessibilityUse == .controlsTransport }
        if !transport.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 失去系统媒体焦点时无法控制暂停、恢复和切换上一首或下一首"), names(transport)))
        }
        let modeOnly = players.filter { $0.accessibilityUse == .pressesPlayMode }
        if !modeOnly.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 不显示随机、循环按钮和音量调节，失去系统媒体焦点时也无法控制暂停、恢复和切换上一首或下一首"), names(modeOnly)))
        }
        let refines = players.filter { $0.accessibilityUse == .refinesProgress }
        if !refines.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 拖动进度后歌词可能差半秒左右，不显示循环按钮和音量调节，失去焦点时也无法控制播放"), names(refines)))
        }
        let calibrated = players.filter { $0.accessibilityUse == .calibratesAndPressesPlayMode }
        if !calibrated.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 开播后歌词可能差零点几秒，不显示随机、循环按钮和音量调节，失去系统媒体焦点时也无法控制暂停、恢复和切换上一首或下一首"), names(calibrated)))
        }
        let startOnly = players.filter { $0.accessibilityUse == .calibratesAndPressesRepeat }
        if !startOnly.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，无法校准 %@ 的播放进度，不显示循环按钮，失去系统媒体焦点时也无法控制播放"), names(startOnly)))
        }
        let windowControls = players.filter { $0.accessibilityUse == .adjustsModeAndVolume }
        if !windowControls.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 不显示随机、循环按钮和音量调节"), names(windowControls)))
        }
        let modeKey = players.filter { [.switchesModeAndTransport, .pressesPlayBar].contains($0.accessibilityUse) }
        if !modeKey.isEmpty {
            parts.append(String(format: L10n.t("未获得辅助功能权限，%@ 不显示随机、循环与喜欢按钮，失去系统媒体焦点时也无法控制暂停、恢复和切换上一首或下一首"), names(modeKey)))
        }
        return parts
    }

    private static func names(_ players: [PlaybackPlayer]) -> String {
        L10n.list(players.map(\.displayName))
    }
}
