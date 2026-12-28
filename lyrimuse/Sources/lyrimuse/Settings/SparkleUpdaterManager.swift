import AppKit
import LyrimuseCore
import OSLog
import Sparkle

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "updates")

// 检查更新——用 Sparkle(macOS 生态里事实标准的自动更新框架),不是自己手写"查 GitHub
// API+弹 Alert+跳转浏览器"那套(见本文件替换掉的旧 UpdateChecker.swift)。跟这个项目里
// ConfigStore.shared/AppSettings.shared 同样的单例访问风格——AppDelegate 启动时和
// "关于"页手动点的"检查更新"按钮都从这一个实例访问,不需要额外的桥接层。
//
// updater 由这里直接建(`SPUUpdater(hostBundle:applicationBundle:userDriver:delegate)`),
// 用户界面走自己的 `SoftwareUpdateDriver`:发现 / 下载 / 待装 / 安装中 / 失败全部画在设置窗口的
// 「软件更新」页(Settings/SoftwareUpdatePage.swift),一个 Sparkle 弹窗都不弹 —— 照系统设置那页做,
// 见 14 章决策 #25。改版前是 `SPUStandardUpdaterController` + 标准模态窗(当时决定不接管界面,
// 理由是"接管之后若自家提示没亮用户就收不到提醒";现在的兜底是:周期检查发现更新会亮侧栏「有软件更新可用」
// 与菜单栏面板底栏两处,Sparkle 自己的周期检查节拍一点没动)。Info.plist 里 SUEnableAutomaticChecks /
// SUFeedURL 仍决定要不要做周期性后台检查、读哪份 appcast。
//
// 页面那半边的状态机(`flow` / `pendingItem` / 攥着的 reply 闭包)见下面「软件更新页」一节;要点是**谁在等**:
//   - 周期检查(没人在页面上等)发现还没下的更新 → 记下来给侧栏 / 页面显示,立刻 dismiss 让 Sparkle 收工;「自动下载并安装」
//     关着时另在菜单栏图标加圆点、每一版发一条通知(见 15 章决策 139);
//     发现已经下好的 → 不 dismiss,答复攥着当「现在就装」的把手(见下面「自己挑时机装」);
//   - 页面上点「检查更新」→ 找到后攥着 reply,「立即更新」才答 install,窗口关掉答 dismiss;
//   - 页面上点「立即更新 / 立即重启」而手里没有 reply(周期检查早就 dismiss 过)→ 再发一次检查,找到时自动答 install。
//
// 自己挑时机装:Sparkle 后台下好之后问 `willInstallUpdateOnQuit`,我们接管(答 true)并攥着它给的
// immediateInstallationBlock;周期检查交来已下好的更新时攥着答复。两种都存成 `installHandle`,没在放歌、碰上锁屏 /
// 屏保 / 刚唤醒 / 闲置时用它装好重启(判决在 Core `UpdateAutoInstall`,盯现状的是 `UpdateAutoInstallMonitor`);
// 「立即更新 / 立即重启」也直接用它。下好放满一天还没装:菜单栏图标加圆点、每一版发一条通知。见 15 章决策 137。
//
// updaterDelegate 自接一个只**记状态**的桥(UpdaterDelegateBridge):Sparkle
// 发现/下载完/用户跳过/开始安装时把结论写进 `availableUpdate`,给菜单栏面板底栏那一格
// 显示「有新版本 vX.Y.Z」并一键拉起标准更新窗口用。它不改变 Sparkle 任何弹窗行为。
//
// 这个桥多接两个**会改 Sparkle 决策**的委托,只为「接收测试版更新」这一个开关
// (AppSettings.receiveBetaUpdates):
//   - feedURLString(for:):开关开着 → 返回版本最高的那个 Release(含预发布)自己 tag 目录下的
//     appcast;关着 → nil,Sparkle 退回 Info.plist 的 `releases/latest/download/appcast.xml`
//     (GitHub 的 latest 不含 prerelease,所以正式用户永远看不到测试版)。
//   - allowedChannels(for:):开关开着 → {"beta"};关着 → 空集。预发布 appcast 的 item 都带
//     <sparkle:channel>beta</sparkle:channel>,这是第二道保险。
// 为什么必须自己挑 appcast、以及 Sparkle 版本比较器对 "-beta.N" 的实测行为,见 Core
// `UpdateChannel` / `ReleaseVersion` 头注与 15 章决策 11。
//
// 「更新源」(AppSettings.updateSource)也走 feedURLString:这一次检查读的源记在 `sourceState.active`,镜像 → 镜像上
// `latest/` 或 `beta/` 那份 appcast(跟着测试版开关),GitHub → 上面那套。一轮检查结束时回到首选的源;自动档取 appcast
// 失败(Core `UpdateSource.isAppcastFetchFailure`)就换另一个源立刻再查一次,每次检查最多换一次。用户点的检查
// 出错时驱动先报 `.failed`、我们答完它这一轮才结束,所以在 `.failed` 里就把「要换源重查」接住,页面停在「正在检查」。
// 测试版开着、读 GitHub 时,Release 列表不是最近查成的也算取 appcast 失败:自动档在一轮开始时就换到镜像(`beginCheckCycle`)。
// 见 15 章决策 167、15 章决策 185。
//
// 更新包也分源下:`willDownloadUpdate` 里按 Core `UpdateSource.downloadSource` 改写这次下载请求的地址 —— 自动档上一次
// 在这个源上没下下来(`failedToDownloadUpdate` 记下)就换另一个源的同名文件。自动档这一轮下载失败、这次检查还没换过下载源,
// 一轮结束就立刻再查一次(appcast 仍读这次的源,包换源下);手动两档不换。一轮检查以网络失败收场(Core
// `UpdateSource.shouldScheduleRetry`)且「自动检查更新」开着,30～60 分钟后在后台补查一次,24 小时最多 4 次,不等
// Sparkle 一天一次的周期。见 15 章决策 168。
/// 「软件更新」页要显示的一次更新:从 Sparkle 的 `SUAppcastItem` 抄下页面要用的几项。
struct SoftwareUpdateItem: Equatable {
    let version: String
    /// enclosure 的字节数;0 = appcast 没写。
    let contentLength: UInt64
    let date: Date?
    /// 发版日志:appcast `<description>` 的 HTML(Sparkle 已按系统语言从两份 xml:lang 里挑好),或
    /// releaseNotesLink 下载回来的正文。
    var notesHTML: String?
    /// 说明是纯文本(appcast 标了 plain-text,或外挂说明是 text/plain),不走 HTML 解析。
    var notesArePlainText: Bool
    /// ⓘ 打开的页面:appcast 的 fullReleaseNotesLink / link,都没有就按 tag 拼 GitHub Release 页。
    let releaseURL: URL
    /// Sparkle 已把包下完解好(自动下载开着时的周期检查,或用户点过「退出时安装」),下一步就是重启安装。
    var downloaded: Bool

    init(appcastItem item: SUAppcastItem, downloaded: Bool) {
        version = item.displayVersionString
        contentLength = item.contentLength
        date = item.date
        notesHTML = item.itemDescription
        notesArePlainText = item.itemDescriptionFormat == "plain-text"
        releaseURL = item.fullReleaseNotesURL ?? item.infoURL
            ?? UpdateChannel.releasePageURL(displayVersion: item.displayVersionString)
        self.downloaded = downloaded
    }

    init(version: String, contentLength: UInt64, date: Date?, notesHTML: String?, notesArePlainText: Bool,
         releaseURL: URL, downloaded: Bool) {
        self.version = version
        self.contentLength = contentLength
        self.date = date
        self.notesHTML = notesHTML
        self.notesArePlainText = notesArePlainText
        self.releaseURL = releaseURL
        self.downloaded = downloaded
    }

    /// 预览钩子用的假条目(见 SparkleUpdaterManager.previewUpdateVersionKey):说明正文明说是预览。
    static func preview(version: String) -> SoftwareUpdateItem {
        SoftwareUpdateItem(version: version, contentLength: 12_800_000, date: Date(),
                           notesHTML: "<p>" + L10n.t("预览：有新版本时将在此显示更新日志") + "</p>",
                           notesArePlainText: false,
                           releaseURL: UpdateChannel.releasePageURL(displayVersion: version), downloaded: false)
    }
}

@MainActor
final class SparkleUpdaterManager: ObservableObject {
    static let shared = SparkleUpdaterManager()

    /// 已经查到、用户还没装上的那个新版本;nil = 没查到或已是最新。
    struct AvailableUpdate: Equatable {
        let version: String
        /// Sparkle 已把包下完(自动下载开着时),点开就是"重启安装"而不是"下载"。
        var downloaded: Bool
    }
    @Published private(set) var availableUpdate: AvailableUpdate?

    // MARK: - 软件更新页

    /// 页面上正在发生的事。`.idle` 时看 `pendingItem`:有 = 查到了新版本等用户动手,没有 = 已是最新 / 还没查过。
    @Published private(set) var flow: SoftwareUpdateFlow = .idle
    /// Sparkle 最近一次查到、还没装上的那个版本(给「软件更新」页显示标题 / 大小 / 日期 / 发版日志)。
    /// 「已是最新」「跳过」「装好重启」都清掉。跟上面 `availableUpdate` 是同一件事的两个视角:那个给菜单栏
    /// 面板底栏(只要版本号),这个给页面(要全部细节)。
    @Published private(set) var pendingItem: SoftwareUpdateItem? {
        didSet { refreshBadge() }
    }
    /// 用户在「下完待装」那一步选了「退出时安装」,或周期检查已经把包下好(自动下载开着)—— Sparkle 会在
    /// App 退出时装,页面据此说明,并把按钮换成「立即重启」。
    @Published private(set) var installOnQuit = false
    /// 重启后 Sparkle 报「刚才那一版装好了」时记下当前版本,页面说一句「已更新到 X」;只在这一次进程内有效。
    @Published private(set) var updatedToVersion: String?

    // MARK: - 自己挑时机装、提醒

    /// 「现在就装」的把手。`immediate` 是 willInstallUpdateOnQuit 给的 block(装不成时可以再调);`reply` 是周期检查交来
    /// 已下好的更新时攥着的答复(只能答一次)。
    private struct InstallHandle {
        enum Kind { case immediate, reply }
        let version: String
        let kind: Kind
        let run: () -> Void
    }
    private var installHandle: InstallHandle?
    private let autoInstall = UpdateAutoInstallMonitor()
    /// 用过一次把手、App 没退:这一版不再自己装(免得每分钟重试),只留按钮和提醒。
    private var autoInstallFailed = false
    /// 第几次用把手装。两分钟后的兜底按它认是不是同一次:`.reply` 把手一用就清掉,不能拿把手认。
    private var installAttempt = 0
    /// 已经答了 install、Sparkle 还要下载或解包:到「下完待装」那一步按这个原因直接装,不再停下等第二次点。
    private var installTriggerWhenReady: UpdateAutoInstall.Trigger?
    /// 下好放满一天还没装:菜单栏图标的圆点(经 `SoftwareUpdateBadge`)。
    @Published private(set) var reminderDue = false
    /// 通知中心里还留着的那条提醒(`debug/state` 回读用)。
    private var deliveredReminders: [String] = []
    /// 周期检查查到、「自动下载并安装」关着、还没下的那一版:菜单栏圆点跟着它。
    private var availableNoticeVersion: String?
    /// 菜单栏圆点因为「有新版本、没开自动下载」亮着:`pendingItem` 换了版本、下好或清掉就不算。
    var availableNoticeDue: Bool {
        guard let item = pendingItem, !item.downloaded else { return false }
        return item.version == availableNoticeVersion
    }

    /// 机器状态,`settings:` 前缀不随配置导出。遥测读 `telemetryStatus`。
    enum UpdateKeys {
        static let pendingVersion = "settings:updatePendingVersion"
        static let pendingSince = "settings:updatePendingSince"
        static let reminderNotifiedVersion = "settings:updateReminderNotifiedVersion"
        static let lastInstallVersion = "settings:updateLastInstallVersion"
        static let lastInstallTrigger = "settings:updateLastInstallTrigger"
        static let lastInstallAt = "settings:updateLastInstallAt"
        /// 装好重启后马上在后台再查一次:待装的那版不一定是最新的(Sparkle 接着装的是早先准备好的那一版)。
        static let recheckOnLaunch = "settings:updateRecheckOnLaunch"
        /// 从设置页点的「立即更新」:重启后把设置窗口翻回「软件更新」页。值 front / invisible。
        static let reopenSettings = "settings:updateReopenSettings"
        /// 上次检查的结果(`TelemetryUpdateStatus.lastCheckResults` 之一),给遥测。
        static let lastCheckResult = "settings:updateLastCheckResult"
        /// 结果是 `available` 时查到的那版;装上之后、再查之前,遥测据此不再报「有新版」。
        static let lastCheckAvailableVersion = "settings:updateLastCheckAvailableVersion"
        /// 「自动下载并安装」关着时已经告诉过用户的新版本(发过通知,或在「软件更新」页上自己查到过)。
        static let availableNotifiedVersion = "settings:updateAvailableNotifiedVersion"
        /// 上次检查读的源(`TelemetryUpdateStatus.sources` 之一),给遥测。
        static let lastCheckSource = "settings:updateLastCheckSource"
        /// 上次下载更新包用的源(`TelemetryUpdateStatus.sources` 之一,换过源的带 `_fallback`),给遥测。
        static let lastDownloadSource = "settings:updateLastDownloadSource"
        /// `UpdateSource.retryWindow` 内补查发出的时刻(`[Date]`),跨重启算「24 小时最多几次」(Core `UpdateRetryPlan`)。
        static let retryDates = "settings:updateRetryDates"
    }

    /// 已下好、还没装的那一版从什么时候起待装;没有待装的为 nil。
    var pendingSince: Date? {
        guard pendingItem?.downloaded == true else { return nil }
        return UserDefaults.standard.object(forKey: UpdateKeys.pendingSince) as? Date
    }
    /// 「软件更新」页空闲、没有待装项时第二行写什么(Core `SoftwareUpdateIdleLine`)。
    var idleLine: SoftwareUpdateIdleLine {
        SoftwareUpdateIdleLine.resolve(updatedTo: updatedToVersion, availableVersion: availableUpdate?.version,
                                       availableDownloaded: availableUpdate?.downloaded ?? false,
                                       lastResult: UserDefaults.standard.string(forKey: UpdateKeys.lastCheckResult),
                                       lastCheck: lastUpdateCheckDate)
    }

    /// 已经发过提醒通知的那一版。
    var reminderNotifiedVersion: String? { UserDefaults.standard.string(forKey: UpdateKeys.reminderNotifiedVersion) }
    /// 没开自动下载时已经告诉过用户的那一版新版本。
    var availableNotifiedVersion: String? { UserDefaults.standard.string(forKey: UpdateKeys.availableNotifiedVersion) }
    /// 最近一次用把手装的版本、原因(`UpdateAutoInstall.Trigger` 的原始值)、时刻;重启后照样读得到。
    var lastInstall: (version: String, trigger: String, at: Date)? {
        let d = UserDefaults.standard
        guard let version = d.string(forKey: UpdateKeys.lastInstallVersion),
              let trigger = d.string(forKey: UpdateKeys.lastInstallTrigger),
              let at = d.object(forKey: UpdateKeys.lastInstallAt) as? Date else { return nil }
        return (version, trigger, at)
    }
    /// 心跳里的软件更新现状。待装时长读存下的待装起始时刻(重启后 Sparkle 还没再交来那一版时也算),不看内存里的 `pendingItem`。
    func telemetryStatus(now: Date = Date()) -> TelemetryUpdateStatus {
        let defaults = UserDefaults.standard
        let started = StorageMigrationRunner.processStartTime(getpid()).map { Date(timeIntervalSince1970: $0) }
        return TelemetryUpdateStatus(
            autoCheck: automaticallyChecksForUpdates,
            autoDownload: automaticallyDownloadsUpdates,
            pending: TelemetryUpdateStatus.pendingBucket(pendingVersion: defaults.string(forKey: UpdateKeys.pendingVersion),
                                                         currentVersion: Self.appVersionString,
                                                         pendingSince: defaults.object(forKey: UpdateKeys.pendingSince) as? Date, now: now),
            lastCheck: TelemetryUpdateStatus.lastCheck(recorded: defaults.string(forKey: UpdateKeys.lastCheckResult),
                                                       everChecked: lastUpdateCheckDate != nil,
                                                       availableVersion: defaults.string(forKey: UpdateKeys.lastCheckAvailableVersion),
                                                       currentVersion: Self.appVersionString),
            location: TelemetryUpdateStatus.location(bundlePath: Bundle.main.bundlePath, homeDirectory: NSHomeDirectory()),
            uptime: TelemetryUpdateStatus.uptimeBucket(seconds: started.map { now.timeIntervalSince($0) } ?? 0),
            source: defaults.string(forKey: UpdateKeys.lastCheckSource) ?? TelemetryUpdateStatus.noSource,
            sourceSetting: AppSettings.shared.updateSource.rawValue,
            downloadSource: defaults.string(forKey: UpdateKeys.lastDownloadSource) ?? TelemetryUpdateStatus.noSource)
    }

    /// 记下这一轮检查的结果(`TelemetryUpdateStatus.checkResult`)和读的源;用户取消的不记。`available` 带上查到的版本
    /// (一轮结束时不带,沿用这一轮 found 记下的),别的结果清掉记下的版本。
    private func recordCheckResult(_ result: String?, version: String? = nil) {
        guard let result else { return }
        let defaults = UserDefaults.standard
        defaults.set(result, forKey: UpdateKeys.lastCheckResult)
        if UpdateSource.recordsCheckSource(result: result, appcastLoaded: sourceState.appcastLoaded) {
            defaults.set(UpdateSource.telemetryValue(kind: sourceState.active, fellBack: sourceState.fellBack), forKey: UpdateKeys.lastCheckSource)
        }
        if result != TelemetryUpdateStatus.available {
            defaults.removeObject(forKey: UpdateKeys.lastCheckAvailableVersion)
        } else if let version {
            defaults.set(version, forKey: UpdateKeys.lastCheckAvailableVersion)
        }
    }

    /// 手里有把手、「自动下载并安装」开着:页面说「将在不放歌时自动安装」。
    var autoInstallArmed: Bool { installHandle != nil && !autoInstallFailed && automaticallyDownloadsUpdates }

    /// Sparkle 现在接不接受一次新检查(有会话在跑就不接受)。还没 start 时算接受:发检查前就地 start(`sendCheck`)。
    var canCheckForUpdates: Bool { updaterStartedAt == nil || updater.canCheckForUpdates }

    /// 启动后多久才 start updater(App 自己的启动阶段过去之后)。start 之后 Sparkle 在主队列上查安装位置、探残留的安装、
    /// 到期就解析 appcast,启动那一阵磁盘和 dyld 加载锁正忙,慢机器上主线程跟着等好几秒;发检查的入口(`sendCheck`)
    /// 不等这一段、就地 start。见 15 章决策 180。
    static let deferredStartDelay: TimeInterval = 60
    /// updater 什么时候、因为什么 start 的(`debug/state` 读);nil = 还没 start。
    private(set) var updaterStartedAt: Date?
    private var updaterStartReason: String?
    /// 装好重启的这一次要在 start 之后补查一次(`afterLaunch` 记下,延后 start 那一刻发)。
    private var recheckAfterStart = false

    /// 预览钩子(用户要「模拟一下看看效果」):这台机器上
    /// `defaults write me.yudaotor.lyrimuse settings:previewUpdateVersion 1.7.0` 之后,设置窗口
    /// (侧栏「有软件更新可用」那行、「软件更新」页、「关于」页的副标题)就当真查到了 1.7.0 一样显示;
    /// `defaults delete … settings:previewUpdateVersion` 即恢复,重开设置窗口生效。只读 UserDefaults、
    /// 不碰 Sparkle,页面上的「立即更新」仍是真检查(会如实显示「已是最新版本」)。菜单栏面板底栏不吃
    /// 这个钩子,只认真值。用 `settings:` 前缀:机器状态,配置导出天然不带走(同 SettingsTab.lastTabStorageKey)。
    // previewUpdateVersionKey 的定义搬到文件末尾两分支共用的 extension 里(它跟 Sparkle 无关)。

    private var previewItem: SoftwareUpdateItem? {
        guard let version = UserDefaults.standard.string(forKey: Self.previewUpdateVersionKey),
              !version.isEmpty else { return nil }
        return SoftwareUpdateItem.preview(version: version)
    }

    /// 设置窗口该显示的「有新版本」:预览钩子优先,否则是 Sparkle 的真值。
    var shownItem: SoftwareUpdateItem? { previewItem ?? pendingItem }

    /// 把「有没有要显示的新版本」同步给 `SoftwareUpdateBadge`,只在真的变了时写。
    private func refreshBadge() {
        let visible = shownItem != nil
        if SoftwareUpdateBadge.shared.isVisible != visible { SoftwareUpdateBadge.shared.isVisible = visible }
        refreshDot()
    }

    /// 菜单栏图标的圆点:下好放满一天还没装,或者周期检查查到了新版本、「自动下载并安装」关着。
    private func refreshDot() {
        let dot = reminderDue || availableNoticeDue
        if SoftwareUpdateBadge.shared.reminderDue != dot { SoftwareUpdateBadge.shared.reminderDue = dot }
    }

    /// 周期检查查到还没下的新版本:判决在 Core `UpdateAutoInstall.availableNotice`,通知跟「下好放满一天」那条共用一个标识。
    private func noticeAvailable(version: String) {
        let notice = UpdateAutoInstall.availableNotice(version: version, downloaded: false,
                                                       autoDownload: automaticallyDownloadsUpdates,
                                                       notifiedVersion: availableNotifiedVersion)
        guard notice != .none else { return }
        availableNoticeVersion = version
        refreshDot()
        guard notice == .dotAndNotify else { return }
        logger.notice("update \(version, privacy: .public) available, auto download off: notifying")
        UserDefaults.standard.set(version, forKey: UpdateKeys.availableNotifiedVersion)
        Task {
            await SoftwareUpdateReminder.deliver(version: version, kind: .available)
            deliveredReminders = await SoftwareUpdateReminder.deliveredTitles()
        }
    }

    /// 用户自己在「软件更新」页上查到的版本算告诉过了:之后周期检查再查到同一版只加圆点、不发通知。
    private func markAvailableSeen(_ version: String) {
        UserDefaults.standard.set(version, forKey: UpdateKeys.availableNotifiedVersion)
    }

    /// 页面上最近一次动作的意图,决定 Sparkle 回「找到了」时怎么答(见文件头注)。
    private enum PageIntent { case none, check, install }
    private var pageIntent: PageIntent = .none
    /// 攥着的 Sparkle 闭包。每个最多攥一份,答过 / 取消过就置 nil。
    private var foundReply: ((SPUUserUpdateChoice) -> Void)?
    /// 攥着的 foundReply 答 install 时 Sparkle 当场装(已解包好,stage == .installing);否则还要下载或解包。
    private var foundInstallsNow = false
    private var readyReply: ((SPUUserUpdateChoice) -> Void)?
    private var cancelCheck: (() -> Void)?
    private var cancelDownload: (() -> Void)?
    private var retryTerminating: (() -> Void)?
    /// 「取消」递增。`sendCheck` 可能要先等 refreshBetaFeed(最长 10 秒)、再等 Sparkle 的会话清掉才真的调 Sparkle,
    /// 这段时间 cancelCheck 还是 nil、取消只能重置界面;不核对的话之后照样发起检查,
    /// 页面跳回「正在检查」,找到的结果又因为 pageIntent 已清空被当成周期检查直接 dismiss 掉。
    private var checkGeneration = 0
    /// 页面发起、Sparkle 还没回 showUserInitiatedUpdateCheck 的那次检查之前的进行态;Sparkle 回的是
    /// showUpdateInFocus(会话还在给用户看、没开新检查)时据此退回去(Core `SoftwareUpdateCheckRules`)。
    private var flowBeforeCheck: SoftwareUpdateFlow?
    /// 手里攥着 Sparkle 在等答复的闭包 = 这一轮会话正给用户看着。
    private var holdingReply: Bool { foundReply != nil || readyReply != nil }

    /// 页面发起一次检查:先进「正在检查」,记下之前的进行态,再交给 Sparkle(`sendCheck`)。开着「接收测试版」、这次读 GitHub 时
    /// 先按 TTL 把 Release 列表刷一遍:地址是它开始检查那一刻同步来问的。刷新最多等 10 秒(URLRequest 超时),失败时换不换源见 `beginCheckCycle`。
    private func beginPageCheck(_ intent: PageIntent) {
        flowBeforeCheck = flow
        pageIntent = intent
        flow = .checking
        sendCheck(intent)
    }

    /// 「立即更新」/「立即重启」。手里有 Sparkle 在等的 reply 就直接答 install;没有(周期检查早就 dismiss 过了)
    /// 就再发一次检查,found 里按 `.install` 意图自动答 —— 已经下好的包 Sparkle 会直接进安装。
    func installPendingUpdate() {
        if installHandle != nil {
            install(trigger: .manual)
            return
        }
        if let reply = foundReply {
            foundReply = nil
            flow = pendingItem?.downloaded == true ? .readyToInstall : .downloading(received: 0, expected: nil)
            installFromPage(reply, installsNow: foundInstallsNow)
            return
        }
        if let reply = readyReply {
            readyReply = nil
            if let version = pendingItem?.version { recordInstall(version: version, trigger: .manual) }
            reply(.install)
            return
        }
        guard SoftwareUpdateCheckRules.startsCheck(flow: flow, holdingReply: holdingReply, canCheck: canCheckForUpdates)
        else { return }
        beginPageCheck(.install)
    }

    /// 页面上的「立即更新」答 install:已解包好的当场装,先记下这次安装;还要下载或解包的,到「下完待装」时直接装、那时再记。
    private func installFromPage(_ reply: (SPUUserUpdateChoice) -> Void, installsNow: Bool) {
        if installsNow {
            if let version = pendingItem?.version { recordInstall(version: version, trigger: .manual) }
        } else {
            installTriggerWhenReady = .manual
        }
        reply(.install)
    }

    /// 装之前把版本、原因、时刻、要不要重启后再查一次、要不要翻回设置页记下来(进程马上就没了),重启后 `afterLaunch` 按它收尾。
    /// Sparkle 真去装的每一处 install 答复之前都要调:漏了重启后不补查、设置页翻不回来、`lastInstall` 是空的。
    private func recordInstall(version: String, trigger: UpdateAutoInstall.Trigger) {
        logger.notice("installing \(version, privacy: .public) trigger=\(trigger.rawValue, privacy: .public)")
        let defaults = UserDefaults.standard
        defaults.set(version, forKey: UpdateKeys.lastInstallVersion)
        defaults.set(trigger.rawValue, forKey: UpdateKeys.lastInstallTrigger)
        defaults.set(Date(), forKey: UpdateKeys.lastInstallAt)
        if automaticallyChecksForUpdates { defaults.set(true, forKey: UpdateKeys.recheckOnLaunch) }
        if trigger == .manual, let mode = Self.settingsReopenMode() {
            defaults.set(mode, forKey: UpdateKeys.reopenSettings)
        } else {
            defaults.removeObject(forKey: UpdateKeys.reopenSettings)
        }
    }

    /// 用把手装好重启。
    private func install(trigger: UpdateAutoInstall.Trigger) {
        guard let handle = installHandle else { return }
        recordInstall(version: handle.version, trigger: trigger)
        isInstallingUpdate = true
        autoInstall.stop()
        switch handle.kind {
        case .reply:
            installHandle = nil
            installTriggerWhenReady = trigger
            flow = .readyToInstall
        case .immediate:
            flow = .installing(applicationTerminated: false)
        }
        installAttempt += 1
        let attempt = installAttempt
        handle.run()
        // 正常情况下 Sparkle 这就让 App 退出、装好再开;两分钟后还活着说明没装成。
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.isInstallingUpdate, self.installAttempt == attempt else { return }
            logger.error("install of \(handle.version, privacy: .public) did not relaunch the app")
            self.installDidNotHappen()
        }
    }

    /// 用把手装了没装成(两分钟没重启,或 Sparkle 报了失败):收回「正在安装」,这一版不再自己装。
    private func installDidNotHappen() {
        isInstallingUpdate = false
        autoInstallFailed = true
        installTriggerWhenReady = nil
        flow = SoftwareUpdateCheckRules.flowAfterFailedInstall(current: flow, holdingReply: holdingReply)
        autoInstall.start()
    }

    /// 设置窗口开着时重启后怎么翻回来:隐身压着的(`invisible=1` 开的)照样隐身。没开着为 nil。
    private static func settingsReopenMode() -> String? {
        guard let window = NSApp.windows.first(where: {
            $0.isVisible && $0.identifier?.rawValue.hasPrefix("com_apple_SwiftUI_Settings_window") == true
        }) else { return nil }
        return WindowActivation.isHidden(window) ? "invisible" : "front"
    }

    /// 接住一个「现在就装」的把手:记待装起始时刻、开始盯时机。
    private func hold(_ handle: InstallHandle) {
        installHandle = handle
        autoInstallFailed = false
        installOnQuit = true
        availableUpdate = AvailableUpdate(version: handle.version, downloaded: true)
        recordPending(version: handle.version)
        logger.notice("holding install of \(handle.version, privacy: .public) kind=\(String(describing: handle.kind), privacy: .public)")
        autoInstall.start()
    }

    private func recordPending(version: String) {
        let defaults = UserDefaults.standard
        let since = UpdateAutoInstall.pendingSince(version: version,
                                                   storedVersion: defaults.string(forKey: UpdateKeys.pendingVersion),
                                                   storedSince: defaults.object(forKey: UpdateKeys.pendingSince) as? Date,
                                                   now: Date())
        defaults.set(version, forKey: UpdateKeys.pendingVersion)
        defaults.set(since, forKey: UpdateKeys.pendingSince)
        if !autoInstall.isRunning { autoInstall.start() }
        refreshReminder()
    }

    /// 没有待装的了(装好、已是最新、会话没了):收掉把手、待装时刻、提醒。
    private func clearPending() {
        installHandle = nil
        autoInstall.stop()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: UpdateKeys.pendingVersion)
        defaults.removeObject(forKey: UpdateKeys.pendingSince)
        refreshReminder()
        SoftwareUpdateReminder.withdraw()
    }

    /// 圆点按时刻重算;到了时候、这一版还没发过通知就发一条。
    private func refreshReminder() {
        let now = Date()
        let since = pendingSince
        let due = UpdateAutoInstall.reminderDue(pendingSince: since, now: now)
        if reminderDue != due { reminderDue = due }
        refreshDot()
        guard let version = pendingItem?.version,
              UpdateAutoInstall.shouldNotify(version: version, pendingSince: since,
                                             notifiedVersion: reminderNotifiedVersion, now: now) else { return }
        UserDefaults.standard.set(version, forKey: UpdateKeys.reminderNotifiedVersion)
        Task {
            await SoftwareUpdateReminder.deliver(version: version, kind: .ready)
            deliveredReminders = await SoftwareUpdateReminder.deliveredTitles()
        }
    }

    /// 「退出时安装」:包已经下好,Sparkle 在 App 退出时装(dismiss 在这一步的语义,见 SPUUserDriver.h)。
    func installOnQuitInstead() {
        guard let reply = readyReply else { return }
        readyReply = nil
        installOnQuit = true
        flow = .idle
        reply(.dismiss)
    }

    /// 「取消」:检查中 / 下载中可取消;其余阶段没有这颗按钮。
    func cancel() {
        switch flow {
        case .checking:
            checkGeneration += 1
            cancelCheck?()
            cancelCheck = nil
            flowBeforeCheck = nil
            pageIntent = .none
            flow = .idle
        case .downloading:
            cancelDownload?()
            cancelDownload = nil
            // Sparkle 随后回 dismissed,那边再收尾;这里先把进度条撤掉。
            flow = .idle
        default:
            break
        }
    }

    /// 安装时 App 没能退出(被什么拦住了),再试一次。
    func retryTerminatingForInstall() {
        retryTerminating?()
    }

    /// 设置窗口关掉了:攥着的「找到了」不能一直不答(Sparkle 的会话会一直挂着,周期检查也进不来)——答 dismiss,
    /// 版本信息留着,下次打开页面照样显示;「下完待装」同理答 dismiss = 退出时安装。检查中的就取消。
    func settingsWindowClosed() {
        if let reply = foundReply {
            foundReply = nil
            reply(.dismiss)
        }
        if let reply = readyReply {
            readyReply = nil
            installOnQuit = true
            reply(.dismiss)
        }
        if case .checking = flow {
            cancelCheck?()
            cancelCheck = nil
            flowBeforeCheck = nil
            pageIntent = .none
        }
        if flow != .idle, !flow.isBusyInBackground { flow = .idle }
    }

    /// `debug/state` 的 softwareUpdate 一节:页面进行态、显示的版本、手里有没有攥着 Sparkle 的答复。
    var debugState: [String: Any] {
        let last = lastInstall
        return ["flow": String(describing: flow),
                "pendingVersion": pendingItem?.version as Any? ?? NSNull(),
                "holdingReply": holdingReply,
                "installOnQuit": installOnQuit,
                "canCheck": canCheckForUpdates,
                "updaterStartedAt": updaterStartedAt.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull(),
                "updaterStartReason": updaterStartReason as Any? ?? NSNull(),
                "appVersion": Self.appVersionString,
                "installHandle": installHandle.map { "\($0.version):\(String(describing: $0.kind))" } ?? NSNull(),
                "autoInstallArmed": autoInstallArmed,
                "autoInstallFailed": autoInstallFailed,
                "pendingSince": pendingSince.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                "reminderDue": reminderDue,
                "reminderNotifiedVersion": reminderNotifiedVersion ?? NSNull(),
                "availableNoticeDue": availableNoticeDue,
                "availableNotifiedVersion": availableNotifiedVersion ?? NSNull(),
                "deliveredReminders": deliveredReminders,
                "lastInstall": last.map { ["version": $0.version, "trigger": $0.trigger,
                                           "at": ISO8601DateFormatter().string(from: $0.at)] } ?? NSNull(),
                "lastCheckResult": UserDefaults.standard.string(forKey: UpdateKeys.lastCheckResult) ?? NSNull(),
                "lastCheckAvailableVersion": UserDefaults.standard.string(forKey: UpdateKeys.lastCheckAvailableVersion) ?? NSNull(),
                "availableUpdate": availableUpdate.map { "\($0.version):\($0.downloaded ? "downloaded" : "found")" } ?? NSNull(),
                "telemetryLastCheck": telemetryStatus().lastCheck,
                "isInstallingUpdate": isInstallingUpdate,
                "installAttempt": installAttempt,
                "fakeInstall": debugFakeInstallSaved != nil,
                "autoInstall": autoInstall.debugState,
                "updateSource": updateSourceDebugState]
    }

    /// `debug/state` 的 softwareUpdate.updateSource:设的哪一档、地区、首选的源、这一次检查读的源和地址、换没换过、调试覆盖。
    private var updateSourceDebugState: [String: Any] {
        let preference = AppSettings.shared.updateSource
        return ["preference": preference.rawValue,
                "region": regionCode ?? NSNull(),
                "primary": UpdateSource.primary(preference, regionCode: regionCode).rawValue,
                "active": sourceState.active.rawValue,
                "fellBack": sourceState.fellBack,
                "appcastLoaded": sourceState.appcastLoaded,
                "found": sourceState.found,
                "sessionInProgress": updater.sessionInProgress,
                "retryPending": fallbackRetry != nil,
                "retryReason": fallbackRetry == nil ? NSNull() : String(describing: fallbackRetryReason) as Any,
                "feedURL": currentFeedURLString() ?? NSNull(),
                "betaList": ["current": betaListCurrent,
                             "unconfirmed": sourceState.betaListUnconfirmed,
                             "fetchedAt": betaFeedFetchedAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                             "retryNotBefore": betaRetryNotBefore.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                             "lastCycleFeed": lastCycleFeed ?? NSNull(),
                             "debugFail": debugFailingBetaList] as [String: Any],
                "lastCheckSource": UserDefaults.standard.string(forKey: UpdateKeys.lastCheckSource) ?? NSNull(),
                "download": ["active": downloadSourceThisCycle?.rawValue ?? NSNull(),
                             "failedThisCycle": sourceState.downloadFailed,
                             "fellBack": sourceState.downloadFellBack,
                             "lastFailed": lastFailedDownloadSource?.rawValue ?? NSNull(),
                             "lastSource": UserDefaults.standard.string(forKey: UpdateKeys.lastDownloadSource) ?? NSNull(),
                             "debugFail": debugFailingDownloads.map(\.rawValue).sorted()] as [String: Any],
                "recheck": ["at": retryPlan.scheduledAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                            "inSeconds": retryPlan.scheduledAt.map { Int($0.timeIntervalSinceNow.rounded()) } ?? NSNull(),
                            "last24h": retryPlan.recentCount(),
                            "limit": UpdateSource.retryLimitPerDay,
                            "debugDelay": debugRetryAfter ?? NSNull()] as [String: Any],
                "pendingCheck": checkSender.pending.map { "\($0)" } ?? NSNull(),
                "waitingForSession": checkSender.waiting,
                "debugFail": debugFailingSources.map(\.rawValue).sorted(),
                "debugStall": debugStallingSources.map(\.rawValue).sorted(),
                "debugRegion": debugRegion ?? NSNull(),
                "pretendOlder": debugPretendOlder,
                "pretendBackground": debugPretendBackground,
                "declineTakeover": debugDeclineTakeover]
    }

    /// `debug/update-source`:改更新源那一档(写真偏好)、让某个源的 appcast 或更新包取不到、当作在某个地区、补查间隔、
    /// 把已装版本当成旧版。除了那一档都只在内存里,`debug/restore` 收掉。
    func debugUpdateSource(_ action: LyrimuseDeepLink.UpdateSourceDebug) {
        logger.notice("debug update source: \(String(describing: action), privacy: .public)")
        switch action {
        case let .set(preference):
            AppSettings.shared.updateSource = preference
        case let .fail(kinds):
            debugFailingSources = kinds
        case let .failDownload(kinds):
            // 收掉某个源的调试失败时,它造成的「上次没下下来」一起清掉,别让下一次真下载白换一次源。
            if let failed = lastFailedDownloadSource, debugFailingDownloads.contains(failed), !kinds.contains(failed) {
                lastFailedDownloadSource = nil
            }
            debugFailingDownloads = kinds
        case let .region(code):
            debugRegion = code
            if UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: updater.sessionInProgress, retryPending: fallbackRetry != nil) {
                resetSourceForNextCheck()
            }
        case let .retryAfter(seconds):
            // 收掉时连同调试期间排下的补查和计数一起清掉,不留给真实的失败。
            if seconds == nil, debugRetryAfter != nil {
                retryPlan.reset()
            }
            debugRetryAfter = seconds
        case let .pretendOlder(on):
            debugPretendOlder = on
            guard !on else { return }
            debugPretendBackground = false
            // 当成旧版时查到的「新版」就是已装的这一版:收掉,侧栏和底栏不再喊有新版本,接管的把手和待装记录一起收。
            if installHandle?.version == Self.appVersionString { installHandle = nil }
            if UserDefaults.standard.string(forKey: UpdateKeys.pendingVersion) == Self.appVersionString { clearPending() }
            if pendingItem?.version == Self.appVersionString, !holdingReply { pendingItem = nil }
            if availableUpdate?.version == Self.appVersionString { availableUpdate = nil }
        case let .pretendBackground(on):
            debugPretendBackground = on
        case let .beta(on):
            AppSettings.shared.receiveBetaUpdates = on
        case let .stall(kinds):
            debugStallingSources = kinds
        case let .failList(on):
            // 开、收都让下一次真去查一遍,不等 TTL 和退避。
            guard on != debugFailingBetaList else { return }
            debugFailingBetaList = on
            betaFeedFetchedAt = nil
            betaRetryNotBefore = nil
        case let .declineTakeover(on):
            debugDeclineTakeover = on
        }
    }

    /// `debug/update-autoinstall`:模拟时机、把待装时刻往前拨、后台检查一次、按「立即更新」。
    func debugAutoInstall(_ action: LyrimuseDeepLink.UpdateAutoInstallDebug) {
        logger.notice("debug auto-install: \(String(describing: action), privacy: .public)")
        switch action {
        case let .simulate(simulation):
            autoInstall.simulation = simulation
        case let .pendingHours(hours):
            guard pendingItem?.downloaded == true else { return }
            UserDefaults.standard.set(Date().addingTimeInterval(-hours * 3600), forKey: UpdateKeys.pendingSince)
            refreshReminder()
        case .check:
            sendCheck(.none)
        case .install:
            installPendingUpdate()
        case .cancel:
            cancel()
        case let .fakeInstall(fake):
            debugFakeInstall(fake)
        case let .notifyAvailable(version):
            UserDefaults.standard.set(version, forKey: UpdateKeys.availableNotifiedVersion)
            Task {
                await SoftwareUpdateReminder.deliver(version: version, kind: .available)
                deliveredReminders = await SoftwareUpdateReminder.deliveredTitles()
            }
        }
        Task {
            deliveredReminders = await SoftwareUpdateReminder.deliveredTitles()
        }
    }

    /// `debug/update-autoinstall?fake-install=` 攥假把手之前的样子:装的时候会写的几项偏好、自动安装监视器开没开着。
    private struct DebugFakeInstallSaved {
        var defaults: [String: Any]
        var monitorRunning: Bool
    }
    private var debugFakeInstallSaved: DebugFakeInstallSaved?
    private static let debugFakeInstallVersion = "0.0.0-debug"
    private static let debugFakeInstallKeys = [UpdateKeys.lastInstallVersion, UpdateKeys.lastInstallTrigger, UpdateKeys.lastInstallAt,
                                               UpdateKeys.recheckOnLaunch, UpdateKeys.reopenSettings]

    /// 假把手走一遍用把手装(`install(trigger:)`):把手不重启 App,`fail` 时装到一半交一次 Sparkle 失败。手里有真的把手、
    /// 正在装、有一轮 Sparkle 会话时不动。`off` 收掉假把手,交还装之前的偏好和监视器;兜底那次按代次认,收掉后不再触发。
    private func debugFakeInstall(_ fake: LyrimuseDeepLink.FakeInstall) {
        let defaults = UserDefaults.standard
        guard fake != .off else {
            guard let saved = debugFakeInstallSaved else { return }
            debugFakeInstallSaved = nil
            if installHandle?.version == Self.debugFakeInstallVersion { installHandle = nil }
            installAttempt += 1
            isInstallingUpdate = false
            autoInstallFailed = false
            installTriggerWhenReady = nil
            switch flow {
            case .installing, .readyToInstall, .failed: flow = .idle
            default: break
            }
            for key in Self.debugFakeInstallKeys {
                if let value = saved.defaults[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            if saved.monitorRunning { autoInstall.start() } else { autoInstall.stop() }
            return
        }
        guard debugFakeInstallSaved == nil, installHandle == nil, !isInstallingUpdate, flow == .idle, pendingItem == nil else {
            logger.notice("debug fake install refused: an update session or handle is live")
            return
        }
        debugFakeInstallSaved = DebugFakeInstallSaved(
            defaults: Dictionary(uniqueKeysWithValues: Self.debugFakeInstallKeys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }),
            monitorRunning: autoInstall.isRunning)
        let run: () -> Void = fake == .fail ? { [weak self] in
            DispatchQueue.main.async {
                let error = NSError(domain: "SUSparkleErrorDomain", code: 4005,
                                    userInfo: [NSLocalizedDescriptionKey: "debug fake install failure"])
                self?.handleDriver(.failed(error, acknowledge: {}))
            }
        } : {}
        installHandle = InstallHandle(version: Self.debugFakeInstallVersion, kind: fake == .reply ? .reply : .immediate, run: run)
        install(trigger: .manual)
    }

    /// 把设置窗口翻到「软件更新」页并叫出来(信箱 + subject 两条路,见 AppActions.requestSettings)。
    func showUpdatePage() {
        AppActions.shared.requestSettings(.softwareUpdate)
        AppActions.shared.openSettings?()
    }

    private func clearSessionClosures() {
        foundReply = nil
        readyReply = nil
        cancelCheck = nil
        cancelDownload = nil
        retryTerminating = nil
    }

    private func handleDriver(_ event: SoftwareUpdateDriver.Event) {
        switch event {
        case .permissionRequest, .releaseNotes, .releaseNotesFailed, .focusRequested: break
        default: flowBeforeCheck = nil
        }
        switch event {
        case .permissionRequest(let reply):
            // 首次运行「要不要自动检查」的问询:不弹窗,按设置页那个开关的当前值答;不发系统档案。
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: automaticallyChecksForUpdates, sendSystemProfile: false))
        case .userInitiatedCheck(let cancel):
            cancelCheck = cancel
            flow = .checking
        case .found(let item, let state, let reply):
            cancelCheck = nil
            let downloaded = state.stage != .notDownloaded
            var next = SoftwareUpdateItem(appcastItem: item, downloaded: downloaded)
            // 同一版再次被找到时,上一次 releaseNotesLink 下回来的正文别丢。
            if next.notesHTML == nil, let kept = pendingItem, kept.version == next.version {
                next.notesHTML = kept.notesHTML
                next.notesArePlainText = kept.notesArePlainText
            }
            pendingItem = next
            updatedToVersion = nil
            switch pageIntent {
            case .install:
                pageIntent = .none
                markAvailableSeen(next.version)
                flow = downloaded ? .readyToInstall : .downloading(received: 0, expected: nil)
                installFromPage(reply, installsNow: state.stage == .installing)
            case .check:
                pageIntent = .none
                markAvailableSeen(next.version)
                flow = .idle
                // 攥着不答:页面上「立即更新」才答 install,窗口关掉答 dismiss。
                foundReply = reply
                foundInstallsNow = state.stage == .installing
            case .none:
                // 周期检查,没人在页面上等:记下来给侧栏 / 页面显示。已经下好的不 dismiss,答复攥着当「现在就装」的
                // 把手,时机到了或点「立即重启」时答 install(见 15 章决策 137);还没下的提醒一下(没开自动下载时),
                // 再立刻 dismiss 让 Sparkle 结束这一轮。
                flow = .idle
                if downloaded {
                    let run: () -> Void = debugPretendOlder ? { logger.notice("pretend-older: not installing the resumed update") } : { reply(.install) }
                    hold(InstallHandle(version: next.version, kind: .reply, run: run))
                } else {
                    noticeAvailable(version: next.version)
                    reply(.dismiss)
                }
            }
        case .releaseNotes(let download):
            guard var item = pendingItem else { return }
            let encoding = Self.encoding(ianaName: download.textEncodingName)
            item.notesHTML = String(data: download.data, encoding: encoding) ?? String(decoding: download.data, as: UTF8.self)
            item.notesArePlainText = (download.mimeType ?? "").hasPrefix("text/plain")
            pendingItem = item
        case .releaseNotesFailed(let error):
            logger.notice("release notes download failed: \(error.localizedDescription, privacy: .public)")
        case .notFound(_, let acknowledge):
            cancelCheck = nil
            foundReply = nil
            pageIntent = .none
            pendingItem = nil
            installOnQuit = false
            flow = .idle
            clearPending()
            acknowledge()
        case .failed(let error, let acknowledge):
            if fallbackRetry == nil, let reason = sourceRetry(for: error as NSError) {
                // 换源重查:页面停在「正在检查」,一轮结束(`.cycleFinished`)时再发;页面没在等的照旧是后台检查。
                // 「立即更新」下到一半失败的回到「正在检查」,重查找到时照样装。
                fallbackRetryReason = reason
                switch flow {
                case .checking:
                    fallbackRetry = pageIntent == .none ? .check : pageIntent
                case .downloading, .extracting:
                    fallbackRetry = .install
                    flow = .checking
                default:
                    fallbackRetry = PageIntent.none
                }
                clearSessionClosures()
                acknowledge()
                return
            }
            clearSessionClosures()
            installTriggerWhenReady = nil
            pageIntent = .none
            if isInstallingUpdate { installDidNotHappen() }
            flow = .failed(failure(for: error as NSError))
            acknowledge()
        case .downloadStarted(let cancel):
            cancelDownload = cancel
            flow = .downloading(received: 0, expected: nil)
        case .downloadExpectedLength(let expected):
            if case .downloading(let received, _) = flow {
                flow = .downloading(received: received, expected: expected)
            } else {
                flow = .downloading(received: 0, expected: expected)
            }
        case .downloadReceived(let length):
            if case .downloading(let received, let expected) = flow {
                flow = .downloading(received: received + length, expected: expected)
            }
        case .extractionStarted:
            cancelDownload = nil
            flow = .extracting(progress: 0)
        case .extractionProgress(let progress):
            flow = .extracting(progress: progress)
        case .readyToInstall(let reply):
            if debugPretendOlder {
                // 当成旧版时下好的就是已装的这一版:一律不装。skip 让 Sparkle 收掉安装器,不记「跳过此版本」。
                logger.notice("pretend-older: \(self.pendingItem?.version ?? "-", privacy: .public) is ready to install, skipping")
                installTriggerWhenReady = nil
                flow = .idle
                reply(.skip)
                return
            }
            pendingItem?.downloaded = true
            installOnQuit = false
            if let version = pendingItem?.version { recordPending(version: version) }
            if let trigger = installTriggerWhenReady {
                // 已经答过 install(页面上的「立即更新」、自己装的时机到了):下完 / 解包完直接装,不停在「下完待装」。
                // 用把手装的在 install(trigger:) 里已经记过。
                installTriggerWhenReady = nil
                flow = .readyToInstall
                if !isInstallingUpdate, let version = pendingItem?.version { recordInstall(version: version, trigger: trigger) }
                reply(.install)
                return
            }
            readyReply = reply
            flow = .readyToInstall
        case .installing(let applicationTerminated, let retry):
            retryTerminating = retry
            isInstallingUpdate = true
            flow = .installing(applicationTerminated: applicationTerminated)
        case .installedAndRelaunched(_, let acknowledge):
            // 重启后的第一个回调:刚才那一版装好了。页面说一句「已更新到 X」;此时手里不该还有任何待装的版本。
            updatedToVersion = Self.appVersionString
            pendingItem = nil
            installOnQuit = false
            flow = .idle
            clearPending()
            acknowledge()
        case .dismissed:
            clearSessionClosures()
            installTriggerWhenReady = nil
            // 攥着的答复随这一轮会话作废;willInstallUpdateOnQuit 给的 block 不走这里,留着。
            if installHandle?.kind == .reply { installHandle = nil }
            if case .installing = flow { return }
            if fallbackRetry != nil { return }
            // 出错时 Sparkle 在我们 acknowledge 之后会异步再调一次 dismissUpdateInstallation
            // (SPUUIBasedUpdateDriver._abortUpdateWithError):不拦的话「更新失败」和「重试」刚显示就被
            // 改回 idle,页面反而说「已是最新版本」。失败态由「重试」、离开这一页(见上面那个函数)或之后哪一轮查成了
            // (`.notFound` / `.cycleFinished` 里的 `flowAfterCheckResult`)收回。
            if case .failed = flow { return }
            flow = .idle
        case .focusRequested:
            let restored = SoftwareUpdateCheckRules.flowAfterFocusRequest(current: flow, flowBeforeCheck: flowBeforeCheck)
            if restored != flow {
                pageIntent = .none
                flow = restored
            }
            flowBeforeCheck = nil
            showUpdatePage()
        }
    }

    private static func encoding(ianaName: String?) -> String.Encoding {
        guard let name = ianaName else { return .utf8 }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
    /// Sparkle 已经开始安装更新(willInstallUpdate 回调过)—— 接下来那次进程终止是它发起的重启。
    /// 给 AppExit 在 applicationShouldTerminate 里把原因记成 sparkle_install 用。
    private(set) var isInstallingUpdate = false

    /// 「接收测试版更新」开着时 Sparkle 该读的 appcast(见文件头注);nil = 还没查成过 / 开关关着,
    /// 退回 Info.plist 默认地址。落一份在 UserDefaults:启动后 Sparkle 的首次周期检查可能先于
    /// Release 列表查回来,用上一次的结果总比退回正式版强。
    @Published private(set) var betaFeedURL: URL?
    private var betaFeedFetchedAt: Date?
    /// 失败 / 限流后的最早重试时刻,查成才清掉。只在内存里:重启本来就该再试一次。
    private var betaRetryNotBefore: Date?
    /// Release 列表是最近查成的;为假时缓存的测试版地址可能已经不是最新那一版。
    private var betaListCurrent: Bool {
        UpdateChannel.listIsCurrent(now: Date(), fetchedAt: betaFeedFetchedAt, retryNotBefore: betaRetryNotBefore)
    }
    private var betaInflight: Task<Void, Never>?
    private static let betaFeedURLKey = "betaFeedURL"
    private var betaPrefetch: Task<Void, Never>?

    /// 这一次检查读的源、换没换过、这一轮读没读到 appcast / 找没找到新版 / 下载失败没有(Core `UpdateSource.CheckState`)。
    /// 一轮检查结束(没有要换源重查时)回到首选的源。
    private var sourceState = UpdateSource.CheckState(preference: .auto, regionCode: nil)
    /// 要换源重查:页面发起的记下意图(`.none` = 周期检查),一轮结束时据此再发一次。
    private var fallbackRetry: PageIntent?
    private var fallbackRetryReason: UpdateSource.Retry = .appcast
    /// 这一轮下载更新包用的源(`willDownloadUpdate` 时定);地址认不出为 nil。
    private var downloadSourceThisCycle: UpdateSource.Kind?
    /// 上一次没下下来的源,下好一次就清掉。只在内存里。
    private var lastFailedDownloadSource: UpdateSource.Kind?
    /// 网络失败后的补查(Core `UpdateRetryPlan`):排着的那次计时只在内存里,补查发出的时刻落盘在 `UpdateKeys.retryDates`。
    private lazy var retryPlan = UpdateRetryPlan(hooks: .init(
        autoCheck: { [weak self] in self?.automaticallyChecksForUpdates ?? false },
        now: { Date() },
        delay: { [weak self] in self?.debugRetryAfter ?? UpdateSource.retryDelay(unit: Double.random(in: 0...1)) },
        schedule: { delay, fire in
            let task = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                fire()
            }
            return { task.cancel() }
        },
        check: { [weak self] in self?.sendCheck(.none) },
        loadDates: { UserDefaults.standard.array(forKey: UpdateKeys.retryDates) as? [Date] ?? [] },
        saveDates: { dates in
            if dates.isEmpty {
                UserDefaults.standard.removeObject(forKey: UpdateKeys.retryDates)
            } else {
                UserDefaults.standard.set(dates, forKey: UpdateKeys.retryDates)
            }
        },
        log: { message in logger.notice("\(message, privacy: .public)") }))
    /// 回调之外发的检查(Core `UpdateCheckSender`):先刷测试版地址、等 Sparkle 的会话清掉,同一时刻只留一份待发的。
    private lazy var checkSender = UpdateCheckSender(hooks: .init(
        busy: { [weak self] request in
            guard let self else { return false }
            return UpdateCheckSender.busy(request, sessionInProgress: updater.sessionInProgress, canCheck: updater.canCheckForUpdates)
        },
        after: { delay, next in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { next() } },
        readsGitHubBeta: { [weak self] request in
            guard let self else { return false }
            return UpdateCheckSender.readsGitHubBeta(request, receiveBeta: AppSettings.shared.receiveBetaUpdates,
                                                     preference: AppSettings.shared.updateSource, active: sourceState.active)
        },
        refreshBeta: { [weak self] done in
            Task {
                await self?.refreshBetaFeed(force: false)
                done()
            }
        },
        page: { [weak self] in
            guard let self else { return UpdateCheckSender.PageState(generation: 0, checking: false) }
            return UpdateCheckSender.PageState(generation: checkGeneration, checking: flow == .checking)
        },
        fire: { [weak self] dispatch in self?.fireCheck(dispatch) },
        drop: { [weak self] request, pageLive, failure in self?.dropCheck(request, pageLive: pageLive, failure: failure) }))
    /// 排着的页面检查的意图,到点发时交给 `pageIntent`(换源重查之前 Sparkle 的失败回调可能已经把它清掉)。
    private var pendingPageIntent: PageIntent = .none
    /// `debug/update-source?fail=`:这些源的 appcast 换成取不到的地址。
    private var debugFailingSources: Set<UpdateSource.Kind> = []
    /// `debug/update-source?fail-download=`:从这些源下更新包时换成取不到的地址。
    private var debugFailingDownloads: Set<UpdateSource.Kind> = []
    /// `debug/update-source?retry-after=`:补查间隔换成这么多秒。
    private var debugRetryAfter: TimeInterval?
    /// `debug/update-source?pretend-older=1`:把已装版本当成比 appcast 里同号的旧(见 `UpdaterDelegateBridge` 头注),
    /// 用来真机验证下载;下好一律不装,后台检查一律拦下。
    private var debugPretendOlder = false
    /// `debug/update-source?pretend-background=1`:`pretend-older` 开着时后台检查也放行;接管安装的把手不装。
    private var debugPretendBackground = false
    /// `debug/update-source?decline-takeover=1`:`willInstallUpdateOnQuit` 答 false,不接管。
    private var debugDeclineTakeover = false
    /// `debug/update-source?stall=`:这些源的 appcast 换成连不上、也不回错的地址。
    private var debugStallingSources: Set<UpdateSource.Kind> = []
    /// `debug/update-source?fail-list=1`:查 Release 列表换成连不上的地址。
    private var debugFailingBetaList = false
    /// 最近一轮检查开始时定下的 appcast 地址(`debug/state` 读)。
    private var lastCycleFeed: String?
    /// `debug/update-source?region=`:当作在这个地区(两位地区码)。
    private var debugRegion: String?
    /// 取不到的 appcast / 更新包地址:本机回环上没人听的端口,连接当场被拒。
    private static let debugUnreachableFeed = "https://127.0.0.1:9/lyrimuse-debug/appcast.xml"
    private static let debugUnreachableReleases = URL(string: "https://127.0.0.1:9/lyrimuse-debug/releases")
    private static let debugUnreachableDownload = "https://127.0.0.1:9/lyrimuse-debug/update.tar.xz"
    /// 一直连不上的 appcast 地址:保留的内网段里没人应答的地址,连接挂到超时、不当场报错。
    private static let debugStallingFeed = "https://10.255.255.1/lyrimuse-debug/appcast.xml"

    private var regionCode: String? { debugRegion ?? Locale.current.region?.identifier }

    /// 一次新检查从首选的源开始。Sparkle 有会话在跑时别调(见 `UpdateSource.CheckState` 头注)。
    private func resetSourceForNextCheck() {
        sourceState.reset(preference: AppSettings.shared.updateSource, regionCode: regionCode)
    }

    /// Sparkle 这一刻该读的 appcast;nil = Info.plist 的默认地址(GitHub 上最新正式版)。
    private func currentFeedURLString() -> String? {
        if debugFailingSources.contains(sourceState.active) { return Self.debugUnreachableFeed }
        if debugStallingSources.contains(sourceState.active) { return Self.debugStallingFeed }
        return UpdateSource.feedURLString(for: sourceState.active, receiveBeta: AppSettings.shared.receiveBetaUpdates,
                                          cachedBetaFeed: UserDefaults.standard.string(forKey: Self.betaFeedURLKey))
    }

    /// Sparkle 要开始一轮检查(周期检查和这里发的都经过),还没来问 appcast 地址:Release 列表不是最近查成的就换源或记下
    /// (Core `UpdateSource.CheckState.beginCycle`)。
    private func beginCheckCycle() {
        if sourceState.beginCycle(preference: AppSettings.shared.updateSource, receiveBeta: AppSettings.shared.receiveBetaUpdates,
                                  betaListCurrent: betaListCurrent) {
            logger.notice("release list unavailable or stale, checking the mirror beta feed instead")
        } else if sourceState.betaListUnconfirmed {
            logger.notice("release list unavailable or stale, checking the cached feed; an up-to-date result will not count")
        }
        lastCycleFeed = currentFeedURLString()
        logger.notice("update check starts, feed: \(self.lastCycleFeed ?? "default", privacy: .public)")
    }

    /// 测试版开着、而且这次检查可能读 GitHub:要先查 Release 列表挑 appcast。只设了镜像时不查。
    private var needsGitHubBetaFeed: Bool {
        AppSettings.shared.receiveBetaUpdates && AppSettings.shared.updateSource != .mirror
    }

    /// 这一轮要换源重查的话换什么;nil = 不换。
    private func sourceRetry(for error: NSError?) -> UpdateSource.Retry? {
        sourceState.retry(after: error, sparkleDomain: SUSparkleErrorDomain, preference: AppSettings.shared.updateSource,
                          lastFailedDownload: lastFailedDownloadSource)
    }

    /// 换到另一个源,在一轮结束之后再查一次。页面发起的照旧走页面那条路(找到时按原来的意图答),这期间点了「取消」就不再查。
    private func retryWithOtherSource(error: NSError?) {
        let intent = fallbackRetry ?? .none
        let reason = fallbackRetryReason
        fallbackRetry = nil
        fallbackRetryReason = .appcast
        let failed = sourceState.active
        sourceState.prepare(reason)
        switch reason {
        case .appcast:
            logger.notice("appcast from \(failed.rawValue, privacy: .public) failed (\(error?.code ?? 0, privacy: .public)), checking \(self.sourceState.active.rawValue, privacy: .public) instead")
        case .download:
            let failed = lastFailedDownloadSource?.rawValue ?? "-"
            logger.notice("update download from \(failed, privacy: .public) failed, checking again to download from the other source")
        }
        sendCheck(intent, failure: error)
    }

    /// 发一次检查:`intent` 为 `.none` 是后台检查,否则是页面发起的(找到时按它答)。在 Sparkle 回调之外发的检查都走这里
    /// (Core `UpdateCheckSender`:要读 GitHub 上的测试版地址就先刷一遍,再等 Sparkle 的会话清掉才发,同一时刻只留一份)。
    /// `refreshBeta: false` = 调用方已经刷过。页面发起的,等的这段时间点了「取消」就不发,源回到首选;等满还没清掉,
    /// 页面退出「正在检查」(换源重查的带上一个源的错误报「更新失败」),源留给正在跑的那一轮结束时 reset。
    private func sendCheck(_ intent: PageIntent, failure: NSError? = nil, refreshBeta: Bool = true) {
        startUpdaterIfNeeded(reason: "check")
        guard intent != .none else {
            checkSender.send(.background, failure: failure, refreshBeta: refreshBeta)
            return
        }
        pendingPageIntent = intent
        checkSender.send(.page(generation: checkGeneration), failure: failure, refreshBeta: refreshBeta)
    }

    /// 到点发(`UpdateCheckSender.dispatch`)。除了启动后装好重启的那一次,只有这里直接调 Sparkle 的检查。
    private func fireCheck(_ dispatch: UpdateCheckSender.Dispatch) {
        startUpdaterIfNeeded(reason: "check")
        logger.notice("sending the \(String(describing: dispatch), privacy: .public) check (\(self.sourceState.active.rawValue, privacy: .public))")
        switch dispatch {
        case .background:
            updater.checkForUpdatesInBackground()
        case .page:
            pageIntent = pendingPageIntent
            updater.checkForUpdates()
        case .abandon:
            resetSourceForNextCheck()
        }
    }

    private func dropCheck(_ request: UpdateCheckSender.Request, pageLive: Bool, failure: NSError?) {
        logger.error("update session still in progress, dropping the \(self.sourceState.active.rawValue, privacy: .public) check")
        guard pageLive else { return }
        pageIntent = .none
        flowBeforeCheck = nil
        flow = failure.map { .failed(self.failure(for: $0)) } ?? .idle
    }

    private func failure(for error: NSError) -> SoftwareUpdateFailure {
        SoftwareUpdateFailure.classify(error, sparkleDomain: SUSparkleErrorDomain, appcastLoaded: sourceState.appcastLoaded)
    }

    /// Sparkle 开始下载更新包时问一次(`willDownloadUpdate`):这次从哪个源下(Core `UpdateSource.downloadSource`),记给遥测。
    /// 返回改写后的地址,nil = 照 appcast 写的下。
    private func downloadURL(for original: URL) -> URL? {
        guard let enclosure = UpdateSource.downloadKind(of: original) else {
            downloadSourceThisCycle = nil
            logger.notice("downloading update from \(original.host ?? "-", privacy: .public), not a known source")
            return nil
        }
        let kind = UpdateSource.downloadSource(enclosure: enclosure, preference: AppSettings.shared.updateSource,
                                               lastFailed: lastFailedDownloadSource)
        let switched = kind != enclosure
        downloadSourceThisCycle = kind
        UserDefaults.standard.set(UpdateSource.telemetryValue(kind: kind, fellBack: switched), forKey: UpdateKeys.lastDownloadSource)
        var target = switched ? UpdateSource.downloadURL(original, on: kind) ?? original : original
        if debugFailingDownloads.contains(kind), let unreachable = URL(string: Self.debugUnreachableDownload) { target = unreachable }
        let from = switched ? " instead of \(enclosure.rawValue)" : ""
        logger.notice("downloading update from \(kind.rawValue, privacy: .public)\(from, privacy: .public): \(target.absoluteString, privacy: .public)")
        return target == original ? nil : target
    }

    /// AppSettings.updateSource 的 didSet 调进来:没有会话在跑就从新的首选源开始,在后台查一次;有会话在跑的(含正给用户看着
    /// 「有新版本」、下载中,这时 `canCheckForUpdates` 也是真)不动,这一轮结束时自己回到新的首选源。
    func updateSourcePreferenceChanged() {
        guard UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: updater.sessionInProgress, retryPending: fallbackRetry != nil)
        else {
            logger.notice("update source changed during an update session, the next check uses it")
            return
        }
        resetSourceForNextCheck()
        guard automaticallyChecksForUpdates else {
            logger.notice("update source changed with automatic checks off, not checking in background")
            return
        }
        sendCheck(.none)
    }

    // appVersionString 的定义同样搬到文件末尾的共用 extension。

    /// private:Sparkle 的类型不漏出这个类,调用方读下面那两个转发属性。
    private let updater: SPUUpdater
    private let driver: SoftwareUpdateDriver
    private let bridge: UpdaterDelegateBridge

    private init() {
        let bridge = UpdaterDelegateBridge()
        self.bridge = bridge
        if let stored = UserDefaults.standard.string(forKey: Self.betaFeedURLKey), let url = URL(string: stored) {
            betaFeedURL = url
        }
        // channel 的 provider 在建 updater 之前接好、不捕获 self(此时还没初始化完,Swift 不许闭包碰 self);地址的 provider
        // 要读这一次检查的源,在 updater 建好、start 之前接上,Sparkle 无论在哪一刻来问都答得上。测试版地址读 UserDefaults
        // 里那份缓存 —— fetchReleases 每次写它,关开关时删它,跟 `betaFeedURL` 这个给 UI 看的属性始终同步。
        bridge.allowedChannelsProvider = {
            AppSettings.shared.receiveBetaUpdates ? [UpdateChannel.betaChannelName] : []
        }
        let driver = SoftwareUpdateDriver()
        self.driver = driver
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: bridge)
        self.updater = updater
        // updater 推迟到启动阶段之后才 start(`scheduleDeferredStart`),在那之前 Sparkle 不会回调,先建再接线安全。
        resetSourceForNextCheck()
        bridge.onCheckStart = { [weak self] in self?.beginCheckCycle() }
        bridge.feedURLProvider = { [weak self] in self?.currentFeedURLString() }
        bridge.downloadURLProvider = { [weak self] url in self?.downloadURL(for: url) }
        bridge.pretendOlderProvider = { [weak self] in self?.debugPretendOlder ?? false }
        bridge.pretendBackgroundProvider = { [weak self] in self?.debugPretendBackground ?? false }
        bridge.onEvent = { [weak self] event in self?.handle(event) }
        driver.onEvent = { [weak self] event in self?.handleDriver(event) }
        scheduleDeferredStart()
        if needsGitHubBetaFeed {
            Task { await refreshBetaFeed(force: false) }
        }
        refreshBadge() // 预览钩子在这一刻就生效(见 previewItem)
        bridge.installOnQuitHandler = { [weak self] item, install in
            guard let self else { return false }
            return self.takeOverInstall(item: item, install: install)
        }
        autoInstall.autoInstallEnabled = { [weak self] in self?.automaticallyDownloadsUpdates ?? false }
        autoInstall.canInstall = { [weak self] in
            guard let self else { return false }
            return self.installHandle != nil && !self.autoInstallFailed && !self.isInstallingUpdate && !self.debugPretendOlder
        }
        autoInstall.onInstall = { [weak self] trigger in self?.install(trigger: trigger) }
        autoInstall.onTick = { [weak self] in self?.refreshReminder() }
        afterLaunch()
    }

    /// Sparkle 后台下好、问要不要接管安装:接管,攥着它给的 block(见文件头注「自己挑时机装」)。
    private func takeOverInstall(item: SUAppcastItem, install: @escaping () -> Void) -> Bool {
        if debugDeclineTakeover {
            logger.notice("decline-takeover: leaving \(item.displayVersionString, privacy: .public) to Sparkle's installer")
            return false
        }
        var next = SoftwareUpdateItem(appcastItem: item, downloaded: true)
        if next.notesHTML == nil, let kept = pendingItem, kept.version == next.version {
            next.notesHTML = kept.notesHTML
            next.notesArePlainText = kept.notesArePlainText
        }
        pendingItem = next
        updatedToVersion = nil
        // 当成旧版时接管的就是已装的这一版:把手不装(Sparkle 的安装器还在等退出,验完要自己结束它)。
        let run: () -> Void = debugPretendOlder ? { logger.notice("pretend-older: not installing the taken-over update") } : install
        hold(InstallHandle(version: next.version, kind: .immediate, run: run))
        return true
    }

    /// 启动阶段过去、再等 `deferredStartDelay` 才 start;到点还在启动阶段就再等一轮。
    private func scheduleDeferredStart() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deferredStartDelay) { [weak self] in
            guard let self, updaterStartedAt == nil else { return }
            guard !LaunchPhase.isLaunching else {
                scheduleDeferredStart()
                return
            }
            startUpdaterIfNeeded(reason: "deferred")
        }
    }

    /// start updater,只做一次。`reason`:`deferred` = 启动后到点,`check` = 有检查要发、就地 start。
    private func startUpdaterIfNeeded(reason: String) {
        guard updaterStartedAt == nil else { return }
        updaterStartedAt = Date()
        updaterStartReason = reason
        logger.notice("starting Sparkle updater (\(reason, privacy: .public))")
        do {
            try updater.start()
        } catch {
            logger.error("updater failed to start: \(error.localizedDescription, privacy: .public)")
        }
        guard recheckAfterStart else { return }
        recheckAfterStart = false
        // 就地 start 的那次检查已经顶了这次补查。
        guard reason == "deferred", automaticallyChecksForUpdates else { return }
        logger.notice("relaunched into \(Self.appVersionString, privacy: .public) after install, checking again in background")
        updater.checkForUpdatesInBackground()
    }

    /// 启动时:上次装的那版已经是现在这版 → 收掉待装记录和提醒;装好重启的这一次在后台再查一次(Sparkle 头文件说
    /// 只该在 start 之后马上调,记下来由 `startUpdaterIfNeeded` 发);从设置页点「立即更新」装的,把设置窗口翻回「软件更新」页。
    private func afterLaunch() {
        let defaults = UserDefaults.standard
        let current = Self.appVersionString
        if let pending = defaults.string(forKey: UpdateKeys.pendingVersion), pending == current {
            clearPending()
        }
        // 在 App 外(DMG、Homebrew)装上了通知里那一版:Sparkle 不经手,上面那条认不出,「有新版本 X」会一直挂在通知中心。
        if UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: availableNotifiedVersion,
                                                            pendingVersion: defaults.string(forKey: UpdateKeys.pendingVersion),
                                                            currentVersion: current) {
            logger.notice("notified version \(self.availableNotifiedVersion ?? "-", privacy: .public) is not newer than \(current, privacy: .public): withdrawing the notice")
            SoftwareUpdateReminder.withdraw()
        }
        retryPlan.afterLaunch(lastResult: defaults.string(forKey: UpdateKeys.lastCheckResult))
        let installedNow = defaults.string(forKey: UpdateKeys.lastInstallVersion) == current
        if defaults.bool(forKey: UpdateKeys.recheckOnLaunch) {
            defaults.removeObject(forKey: UpdateKeys.recheckOnLaunch)
            if installedNow, automaticallyChecksForUpdates {
                recheckAfterStart = true
            }
        }
        if let mode = defaults.string(forKey: UpdateKeys.reopenSettings) {
            defaults.removeObject(forKey: UpdateKeys.reopenSettings)
            guard installedNow else { return }
            updatedToVersion = current
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.reopenSettings(mode: mode, attempt: 0)
            }
        }
    }

    /// 重启后头几秒开设置窗口会落空:开窗动作还没接上;启动时 SwiftUI 按默认开出一扇设置窗口、透明着当场关掉
    /// (14 章决策 62),这时看到的「开着」不算。启动阶段过去再试,每秒一次,看到不透明的设置窗口就停,最多试 20 次。
    private func reopenSettings(mode: String, attempt: Int) {
        let shown = NSApp.windows.contains {
            $0.isVisible && $0.alphaValue > 0 && $0.identifier?.rawValue.hasPrefix("com_apple_SwiftUI_Settings_window") == true
        }
        if shown, !LaunchPhase.isLaunching { return }
        guard attempt < 20 else {
            logger.notice("settings reopen after install gave up")
            return
        }
        if AppActions.shared.openSettings != nil, !LaunchPhase.isLaunching {
            if mode == "invisible", let url = URL(string: LyrimuseIdentity.urlScheme + "://settings/software-update?invisible=1") {
                DeepLinkRouter.handle(url)
            } else {
                showUpdatePage()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.reopenSettings(mode: mode, attempt: attempt + 1)
        }
    }

    private func handle(_ event: UpdaterDelegateBridge.Event) {
        switch event {
        case .found(let version):
            // 已下好的那版被攥着时这一轮不结束(等答复),在这里先记「有新版」、收掉排着的补查,页面上一次的「更新失败」也在这里收回:
            // 「自动下载并安装」开着时后台那一轮下好后被接管、一直不结束,也不经界面驱动。这一轮之后下载失败的,结束时照样再排。
            sourceState.found = true
            recordCheckResult(TelemetryUpdateStatus.available, version: version)
            retryPlan.cancel()
            flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: TelemetryUpdateStatus.available)
            if availableUpdate?.version != version {
                availableUpdate = AvailableUpdate(version: version, downloaded: false)
            }
        case .downloaded(let version):
            lastFailedDownloadSource = nil
            availableUpdate = AvailableUpdate(version: version, downloaded: true)
        case .downloadFailed(let error):
            sourceState.downloadFailed = true
            lastFailedDownloadSource = downloadSourceThisCycle
            logger.notice("update download from \(self.downloadSourceThisCycle?.rawValue ?? "-", privacy: .public) failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
        case .willInstall:
            isInstallingUpdate = true
            if availableUpdate != nil { availableUpdate = nil }
        case .notFound, .skipped:
            // 已是最新 / 用户点了「跳过此版本」(Sparkle 之后也不会再提它)/ 已开始安装
            // (马上重启,上面那个分支)——三种情况底栏都不该再喊「有新版本」。
            if availableUpdate != nil { availableUpdate = nil }
            // 页面停在上一次的「更新失败」时,这一轮没查到新版就先回空闲:下面撤待装项、通知那一步要看到空闲才做。
            if case .notFound = event {
                flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: TelemetryUpdateStatus.upToDate)
            }
            // 后台检查没查到时 Sparkle 不经界面驱动报「已是最新」:先前查到、还没下的那版作废,侧栏、圆点、通知一起收(15 章决策 139)。
            // 重启后内存里没有待装项(查到时发的通知还挂着),也照样撤。
            if case .notFound = event, !holdingReply, flow == .idle {
                if pendingItem?.downloaded == false { pendingItem = nil }
                if UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: pendingItem?.downloaded,
                                                             pendingVersion: UserDefaults.standard.string(forKey: UpdateKeys.pendingVersion),
                                                             currentVersion: Self.appVersionString) {
                    SoftwareUpdateReminder.withdraw()
                }
            }
        case .cycleFinished(let error):
            if fallbackRetry == nil, let reason = sourceRetry(for: error) {
                fallbackRetry = PageIntent.none
                fallbackRetryReason = reason
            }
            if fallbackRetry != nil {
                retryWithOtherSource(error: error)
                return
            }
            let result = sourceState.checkResult(error: error, sparkleDomain: SUSparkleErrorDomain, noUpdateReasonKey: SPUNoUpdateFoundReasonKey)
            recordCheckResult(result)
            retryPlan.afterCycle(result: result)
            // 后台检查、补查查成了:页面上那次检查留下的「更新失败」换成新结果,进行中的状态不动(Core `SoftwareUpdateCheckRules`)。
            flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: result)
            resetSourceForNextCheck()
            // 「软件更新」页的「上次检查」读的是 Sparkle 那份(lastUpdateCheckDate),不会自己发变化:一轮跑完让页面重读。
            objectWillChange.send()
            if needsGitHubBetaFeed {
                Task { await refreshBetaFeed(force: false) }
            }
        case .appcastLoaded:
            sourceState.appcastLoaded = true
        case .scheduled(let delay):
            // 周期检查一天一次,地址只在一轮跑完后刷新的话,测试版发布后第一次周期检查拿的还是上一份 appcast,要晚一轮
            // 才看得到。在 Sparkle 排定的那一刻之前先按 TTL 刷一遍,它来问 feedURLString 时拿到的是新的。
            betaPrefetch?.cancel()
            guard needsGitHubBetaFeed else { return }
            logger.notice("next update check in \(Int(delay), privacy: .public)s, beta feed refresh scheduled before it")
            betaPrefetch = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, delay - UpdateChannel.prefetchLead)))
                guard !Task.isCancelled, self?.needsGitHubBetaFeed == true else { return }
                await self?.refreshBetaFeed(force: false)
            }
        }
    }

    // 这两个开关**不**在 AppSettings 里另存一份。Sparkle 自己就把它们持久化在
    // UserDefaults(SUEnableAutomaticChecks / SUAutomaticallyUpdate),而它内部做周期
    // 检查时读的是它自己那份 —— 我们再存一份就有了两个真相,UI 显示的和实际生效的迟早
    // 对不上(比如 Sparkle 首次运行时弹的"要不要自动检查更新"对话框会直接改它那份,
    // 而我们这份完全不知情)。所以这里只做转发,objectWillChange 手动发一下让 UI 刷新。
    //
    // build.sh 写进 Info.plist 的 SUEnableAutomaticChecks 是**默认值**,用户改过之后
    // 以 UserDefaults 为准,两者不冲突。
    var automaticallyChecksForUpdates: Bool {
        get { updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            updater.automaticallyChecksForUpdates = newValue
        }
    }

    /// 只在 automaticallyChecksForUpdates 为 true 时才有意义(Sparkle 的语义:
    /// 先有周期检查,才谈得上自动下载),UI 上因此把它做成从属行并跟着置灰。
    var automaticallyDownloadsUpdates: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set {
            objectWillChange.send()
            updater.automaticallyDownloadsUpdates = newValue
        }
    }

    /// Sparkle 上次真正跑过一次检查(手动或周期)的时间;从没查过为 nil。给「关于」页「检查更新」
    /// 那一行的副标题用 —— 「自动检查」开着的人从这里能确认它真的在跑,而不是一个不知道生效没生效
    /// 的开关。Sparkle 自己把它存在 UserDefaults(SULastCheckTime),这里只是转发。
    var lastUpdateCheckDate: Date? { updater.lastUpdateCheckDate }

    /// 用户发起的「检查更新」(「软件更新」页的按钮、菜单栏右键菜单、面板底栏)。先把设置窗口翻到
    /// 「软件更新」页再查 —— 检查中 / 已是最新 / 发现新版本都显示在那一页上,跟系统设置从菜单点「检查更新」
    /// 会落到软件更新面板一个意思;不再有 Sparkle 自己的弹窗。Sparkle 已有会话在跑(比如后台正在下载)时
    /// 它不接受新检查,这一轮正给用户看着(已查到、下载中、下完待装)时它只把那一轮拉到前面,这两种都不发、不进
    /// 「正在检查」,页面照旧显示原来的状态(`SoftwareUpdateCheckRules`)。
    func checkForUpdates() {
        showUpdatePage()
        guard SoftwareUpdateCheckRules.startsCheck(flow: flow, holdingReply: holdingReply, canCheck: canCheckForUpdates)
        else { return }
        beginPageCheck(.check)
    }

    /// AppSettings.receiveBetaUpdates 的 didSet 调进来:开 → 立刻查一遍 Release 列表并在后台跑一次检查
    /// (checkForUpdatesInBackground 只在真有更新时才弹窗),让开关有即时反馈;关 → 清掉地址缓存,
    /// 下一次检查回到默认的 latest。关掉不会把已装的测试版退回正式版 —— Sparkle 只往高版本走,
    /// 要等下一个版本号更高的正式版。
    func betaChannelPreferenceChanged(enabled: Bool) {
        if enabled {
            Task {
                await refreshBetaFeed(force: true)
                guard automaticallyChecksForUpdates else {
                    logger.notice("beta channel on with automatic checks off, not checking in background")
                    return
                }
                sendCheck(.none, refreshBeta: false)
            }
        } else {
            betaFeedURL = nil
            betaFeedFetchedAt = nil
            UserDefaults.standard.removeObject(forKey: Self.betaFeedURLKey)
            logger.notice("beta channel off, feed back to default")
        }
    }

    /// 查一次 Release 列表、更新 `betaFeedURL`。判据(要不要发、怎么解析、挑哪一份)全在 Core `UpdateChannel`,
    /// 这里只剩 URLSession、审计日志、缓存。请求形状与限流退避照 GitHubStarsService 那套。
    private func refreshBetaFeed(force: Bool) async {
        if !force, !UpdateChannel.shouldRefresh(now: Date(), fetchedAt: betaFeedFetchedAt, retryNotBefore: betaRetryNotBefore) {
            return
        }
        if let betaInflight {
            await betaInflight.value
            return
        }
        let task = Task { await self.fetchReleases() }
        betaInflight = task
        await task.value
        betaInflight = nil
    }

    private func fetchReleases() async {
        let url = (debugFailingBetaList ? Self.debugUnreachableReleases : nil) ?? UpdateChannel.releasesAPIURL
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Lyrimuse/\(Self.appVersionString)", forHTTPHeaderField: "User-Agent")
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode
            NetworkAuditLog.record(service: "github", operation: "releases", host: url.host ?? "api.github.com",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            if status == 403 || status == 429 {
                betaRetryNotBefore = GitHubStars.retryDate(now: Date(), rateLimitReset: http?.value(forHTTPHeaderField: "X-RateLimit-Reset"))
                logger.notice("releases: http \(status ?? -1, privacy: .public), backing off")
                return
            }
            guard status == 200, let releases = UpdateChannel.parseReleases(data) else {
                betaRetryNotBefore = Date().addingTimeInterval(UpdateChannel.failureBackoff)
                logger.notice("releases: http \(status ?? -1, privacy: .public) or parse failed, keeping cached feed")
                return
            }
            betaFeedFetchedAt = Date()
            betaRetryNotBefore = nil
            let chosen = UpdateChannel.betaFeedURL(releases: releases)
            if chosen != betaFeedURL {
                betaFeedURL = chosen
                if let chosen {
                    UserDefaults.standard.set(chosen.absoluteString, forKey: Self.betaFeedURLKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: Self.betaFeedURLKey)
                }
            }
            logger.notice("releases: newest=\(UpdateChannel.newestRelease(releases)?.tag ?? "-", privacy: .public) feed=\(chosen?.lastPathComponent ?? "default", privacy: .public)")
        } catch {
            NetworkAuditLog.record(service: "github", operation: "releases", host: url.host ?? "api.github.com",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            betaRetryNotBefore = Date().addingTimeInterval(UpdateChannel.failureBackoff)
            let failure = error as NSError
            logger.notice("releases: request failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)), keeping cached feed")
        }
    }
}

/// Sparkle 的 updater 委托是 ObjC 协议、回调不带 actor 隔离标注,单独一个 NSObject 来接,
/// 再把事件交回 @MainActor 的管理器。Sparkle 2 的 SPUUpdaterDelegate 回调都在主线程上,
/// assumeIsolated 成立。
///
/// 实现的回调分三类:「记状态」五个(found / notFound / downloaded / willInstall / skipped)加「一轮跑完」
/// (didFinishUpdateCycle)和「排下一轮」(willScheduleUpdateCheckAfterDelay)两个,后两个用来按 TTL 刷新
/// Release 列表,「一轮跑完」另把这一轮的结果记给遥测;「改决策」两个(feedURLString / allowedChannels),只为「接收测试版更新」那个开关,具体语义见文件头注;
/// 「一轮要开始」(mayPerform)从不拦下检查,只借它在 Sparkle 来问地址之前定这一轮读哪个源;
/// 「接管安装」一个(willInstallUpdateOnQuit,答 true 并交出 block,见文件头注「自己挑时机装」);
/// 「下载」两个:willDownloadUpdate 只改这次请求的地址(换源),failedToDownloadUpdate 只记状态。
/// 选版(bestValidUpdateInAppcast)、版本比较器和会拦截流程的 shouldProceedWithUpdate 只在 `debug/update-source?pretend-older=1`
/// 开着时起作用:比较器把同号当成已装的更旧,选版挑本机架构那一份包,后台检查一律拦下;关着时都交给 Sparkle 自己。
private final class UpdaterDelegateBridge: NSObject, SPUUpdaterDelegate {
    enum Event {
        case found(version: String)
        case downloaded(version: String)
        case notFound
        case skipped
        case willInstall
        case cycleFinished(error: NSError?)
        case scheduled(delay: TimeInterval)
        case appcastLoaded
        case downloadFailed(error: NSError)
    }

    var onEvent: (@MainActor (Event) -> Void)?
    var onCheckStart: (@MainActor () -> Void)?
    /// 返回 nil = 让 Sparkle 用 Info.plist / defaults 里的默认地址。
    var feedURLProvider: (@MainActor () -> String?)?
    var allowedChannelsProvider: (@MainActor () -> Set<String>)?
    /// 答 true = 接管安装,Sparkle 这一轮停住、不再排周期检查,退出时照样会装。
    var installOnQuitHandler: (@MainActor (SUAppcastItem, @escaping () -> Void) -> Bool)?
    /// 这次下载更新包改用的地址;nil = 照 appcast 写的下。
    var downloadURLProvider: (@MainActor (URL) -> URL?)?
    /// `pretend-older` 开着(见类型头注)。
    var pretendOlderProvider: (@MainActor () -> Bool)?
    /// `pretend-background` 开着:当成旧版时后台检查也放行。
    var pretendBackgroundProvider: (@MainActor () -> Bool)?

    private var pretendsOlder: Bool { MainActor.assumeIsolated { pretendOlderProvider?() ?? false } }

    private func emit(_ event: Event) {
        MainActor.assumeIsolated { onEvent?(event) }
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        MainActor.assumeIsolated { onCheckStart?() }
    }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        emit(.appcastLoaded)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        emit(.found(version: item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        emit(.notFound)
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        emit(.downloaded(version: item.displayVersionString))
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        emit(.willInstall)
    }

    func updater(_ updater: SPUUpdater, userDidSkipThisVersion item: SUAppcastItem) {
        emit(.skipped)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        emit(.cycleFinished(error: error.map { $0 as NSError }))
    }

    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        emit(.scheduled(delay: delay))
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated { installOnQuitHandler?(item, immediateInstallHandler) ?? false }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        MainActor.assumeIsolated { feedURLProvider?() ?? nil }
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        MainActor.assumeIsolated { allowedChannelsProvider?() ?? [] }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard let url = request.url else { return }
        MainActor.assumeIsolated {
            if let replaced = downloadURLProvider?(url) { request.url = replaced }
        }
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        emit(.downloadFailed(error: error as NSError))
    }

    func versionComparator(for updater: SPUUpdater) -> (any SUVersionComparison)? {
        pretendsOlder ? PretendOlderComparator() : nil
    }

    func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? {
        guard pretendsOlder else { return nil }
        #if arch(arm64)
        let wantsIntel = false
        #else
        let wantsIntel = true
        #endif
        return appcast.items.first { ($0.fileURL?.lastPathComponent.contains("-intel") ?? false) == wantsIntel } ?? SUAppcastItem.empty()
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updatesInBackground, pretendsOlder,
              !MainActor.assumeIsolated({ pretendBackgroundProvider?() ?? false }) else { return }
        throw NSError(domain: "me.yudaotor.lyrimuse.update-debug", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "pretend-older: background update checks stop here"])
    }
}

/// `pretend-older` 用的比较器:两边版本号相同时当作前者更旧(已装的跟 appcast 里同号也算有新版),别的照 Sparkle 的标准比较器。
private final class PretendOlderComparator: NSObject, SUVersionComparison {
    private let standard = SUStandardVersionComparator()

    func compareVersion(_ versionA: String, toVersion versionB: String) -> ComparisonResult {
        versionA == versionB ? .orderedAscending : standard.compareVersion(versionA, toVersion: versionB)
    }
}

extension SparkleUpdaterManager {
    /// 当前 App 版本(Info.plist CFBundleShortVersionString,由 build.sh 写入)。
    static var appVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    /// 预览钩子(用户要「模拟一下看看效果」):这台机器上
    /// `defaults write me.yudaotor.lyrimuse settings:previewUpdateVersion 1.7.0` 之后,设置窗口
    /// (侧栏「有软件更新可用」那行、「软件更新」页、「关于」页的副标题)就当真查到了 1.7.0 一样显示;
    /// `defaults delete … settings:previewUpdateVersion` 即恢复,重开设置窗口生效。只读 UserDefaults、
    /// 不碰 Sparkle,页面上的「立即更新」仍是真检查(会如实显示「已是最新版本」)。菜单栏面板底栏不吃
    /// 这个钩子,只认真值。用 `settings:` 前缀:机器状态,配置导出天然不带走(同 SettingsTab.lastTabStorageKey)。
    static var previewUpdateVersionKey: String { "settings:previewUpdateVersion" }
}

/// 设置窗口侧栏只关心一位:有没有要显示的新版本(「有软件更新可用」那一行出不出现)。单独成一个对象:
/// `SparkleUpdaterManager` 在下载时每收到一块数据、解包时每一格进度都会写一次 `flow`,顶层设置窗口要是订阅
/// 它,整扇窗口(连同侧栏)就跟着逐块重算。这一位只在 `pendingItem` 变化时由它同步过来,值不变就不写。
@MainActor
final class SoftwareUpdateBadge: ObservableObject {
    static let shared = SoftwareUpdateBadge()
    @Published fileprivate(set) var isVisible = false
    /// 菜单栏图标带圆点:下好放满一天还没装,或者没开自动下载时周期检查查到了新版本。同样只在变了时由管理器写。
    @Published fileprivate(set) var reminderDue = false
}
