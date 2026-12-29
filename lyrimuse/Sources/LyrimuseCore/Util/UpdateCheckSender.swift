import Foundation

/// 在 Sparkle 回调之外发的检查(页面检查、换源重查、补查、换档、开测试版)怎么发:要读 GitHub 上的测试版地址就先刷一遍,
/// 再等 Sparkle 的会话清掉才发(刷新那一下回来时正好撞上它为下一次周期检查占着会话,直接发会被丢掉)。
/// 同一时刻只留一份待发的检查:新来的顶替排着的,只有还在等的页面检查不被后台检查顶掉;等会话只开一条轮询,
/// 到点发的是那一刻排着的那一份。App 侧 `SparkleUpdaterManager` 持有一份,对 Sparkle 的调用经 `Hooks` 注入。见 15 章决策 175。
public final class UpdateCheckSender {
    public enum Request: Equatable, Sendable {
        case background
        /// 页面发起的检查。generation = 发起时页面的代次(「取消」递增)。
        case page(generation: Int)

        public var isPage: Bool {
            if case .page = self { return true }
            return false
        }
    }

    /// 页面此刻的代次、是不是还停在「正在检查」。
    public struct PageState: Equatable, Sendable {
        public var generation: Int
        public var checking: Bool

        public init(generation: Int, checking: Bool) {
            self.generation = generation
            self.checking = checking
        }
    }

    /// 到点时怎么发。
    public enum Dispatch: Equatable, Sendable {
        /// `checkForUpdatesInBackground`
        case background
        /// `checkForUpdates`
        case page
        /// 页面这期间点了「取消」、已不在「正在检查」:不发,源回到首选(到点时没有会话在跑,也没有别的检查排着)。
        case abandon
    }

    public struct Hooks {
        /// Sparkle 这一刻接不了这份检查(`UpdateCheckSender.busy`)。
        public var busy: (Request) -> Bool
        public var after: (TimeInterval, @escaping () -> Void) -> Void
        /// 发之前要不要先刷 GitHub 上的测试版地址(`UpdateCheckSender.readsGitHubBeta`)。
        public var readsGitHubBeta: (Request) -> Bool
        /// 刷一遍测试版地址,刷完(含失败)调回来。
        public var refreshBeta: (@escaping () -> Void) -> Void
        public var page: () -> PageState
        public var fire: (Dispatch) -> Void
        /// 等满还没清掉,这份不发了。pageLive = 它是页面检查、页面还在等它;failure = 换源重查带来的上一个源的失败。
        public var drop: (_ request: Request, _ pageLive: Bool, _ failure: SoftwareUpdateFailure?) -> Void

        public init(busy: @escaping (Request) -> Bool, after: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                    readsGitHubBeta: @escaping (Request) -> Bool, refreshBeta: @escaping (@escaping () -> Void) -> Void,
                    page: @escaping () -> PageState, fire: @escaping (Dispatch) -> Void,
                    drop: @escaping (_ request: Request, _ pageLive: Bool, _ failure: SoftwareUpdateFailure?) -> Void) {
            self.busy = busy
            self.after = after
            self.readsGitHubBeta = readsGitHubBeta
            self.refreshBeta = refreshBeta
            self.page = page
            self.fire = fire
            self.drop = drop
        }
    }

    private let hooks: Hooks
    /// 排着、还没发的那一份。
    public private(set) var pending: Request?
    private var pendingFailure: SoftwareUpdateFailure?
    /// 正在等会话清掉(轮询开着)。
    public private(set) var waiting = false

    public init(hooks: Hooks) {
        self.hooks = hooks
    }

    /// `refreshBeta: false` = 调用方已经刷过测试版地址。
    public func send(_ request: Request, failure: SoftwareUpdateFailure? = nil, refreshBeta: Bool = true) {
        guard refreshBeta, hooks.readsGitHubBeta(request) else {
            enqueue(request, failure: failure)
            return
        }
        hooks.refreshBeta { [self] in enqueue(request, failure: failure) }
    }

    private func enqueue(_ request: Request, failure: SoftwareUpdateFailure?) {
        if !Self.keepsPending(pending, over: request, page: hooks.page()) {
            pending = request
            pendingFailure = failure
        }
        guard !waiting else { return }
        waiting = true
        UpdateSource.whenSessionEnds(busy: { [self] in pending.map(hooks.busy) ?? false },
                                     after: hooks.after,
                                     body: { [self] in finish(drop: false) },
                                     giveUp: { [self] in finish(drop: true) })
    }

    private func finish(drop: Bool) {
        waiting = false
        guard let request = pending else { return }
        let failure = pendingFailure
        pending = nil
        pendingFailure = nil
        let page = hooks.page()
        if drop {
            hooks.drop(request, Self.isLive(request, page: page), failure)
        } else {
            hooks.fire(Self.dispatch(request, page: page))
        }
    }

    // MARK: - 判据

    /// 页面检查还作数:发起它的那一代没被「取消」、页面还停在「正在检查」。后台检查恒为 false。
    public static func isLive(_ request: Request, page: PageState) -> Bool {
        guard case let .page(generation) = request else { return false }
        return generation == page.generation && page.checking
    }

    /// 到点时排着的这一份怎么发。
    public static func dispatch(_ request: Request, page: PageState) -> Dispatch {
        guard request.isPage else { return .background }
        return isLive(request, page: page) ? .page : .abandon
    }

    /// 新来一份时排着的那份留不留:只有还作数的页面检查不被后台检查顶掉(找到时要按页面的意图答);别的一律换成新的。
    public static func keepsPending(_ pending: Request?, over incoming: Request, page: PageState) -> Bool {
        guard let pending, !incoming.isPage else { return false }
        return isLive(pending, page: page)
    }

    /// Sparkle 这一刻接不了:后台检查有会话在跑就接不了(`checkForUpdatesInBackground` 只打一行日志就返回);
    /// 页面检查只在会话在跑、`canCheckForUpdates` 为假时接不了——会话正给用户看着更新(含攥着已下好的更新)时它为真,
    /// `checkForUpdates` 回 `showUpdateInFocus`,页面据此退回(14 章决策 233),不用干等。
    public static func busy(_ request: Request, sessionInProgress: Bool, canCheck: Bool) -> Bool {
        guard sessionInProgress else { return false }
        return request.isPage ? !canCheck : true
    }

    /// 发之前要不要先刷 GitHub 上的测试版地址:后台检查从首选源开始,只设了镜像的不读 GitHub;
    /// 页面检查(含换源重查)看这一刻读的源。
    public static func readsGitHubBeta(_ request: Request, receiveBeta: Bool, preference: UpdateSource.Preference,
                                       active: UpdateSource.Kind) -> Bool {
        guard receiveBeta else { return false }
        return request.isPage ? active == .github : preference != .mirror
    }
}

/// 网络失败后的补查:排着的那一次(计时只在内存里)和 `UpdateSource.retryWindow` 内补查发出的时刻(落盘,重启后照样算进
/// 「24 小时最多 `retryLimitPerDay` 次」)。App 侧 `SparkleUpdaterManager` 持有一份,计时、发检查、存取经 `Hooks` 注入。
/// 见 15 章决策 168、173、175。
public final class UpdateRetryPlan {
    public struct Hooks {
        public var autoCheck: () -> Bool
        public var now: () -> Date
        /// 这次排多久(App 传随机的 `UpdateSource.retryDelay`,调试开关可换)。
        public var delay: () -> TimeInterval
        /// 排一次计时,到点调 fire;返回取消它的闭包。
        public var schedule: (_ delay: TimeInterval, _ fire: @escaping () -> Void) -> () -> Void
        /// 发一次后台检查。
        public var check: () -> Void
        public var loadDates: () -> [Date]
        public var saveDates: ([Date]) -> Void
        public var log: (String) -> Void

        public init(autoCheck: @escaping () -> Bool, now: @escaping () -> Date, delay: @escaping () -> TimeInterval,
                    schedule: @escaping (_ delay: TimeInterval, _ fire: @escaping () -> Void) -> () -> Void,
                    check: @escaping () -> Void, loadDates: @escaping () -> [Date], saveDates: @escaping ([Date]) -> Void,
                    log: @escaping (String) -> Void) {
            self.autoCheck = autoCheck
            self.now = now
            self.delay = delay
            self.schedule = schedule
            self.check = check
            self.loadDates = loadDates
            self.saveDates = saveDates
            self.log = log
        }
    }

    private let hooks: Hooks
    private var cancelTimer: (() -> Void)?
    /// 排着的补查的时刻;没排为 nil。
    public private(set) var scheduledAt: Date?

    public init(hooks: Hooks) {
        self.hooks = hooks
    }

    /// 窗口内已经补查过几次。顺手把窗口外的时刻清出存储。
    public func recentCount() -> Int {
        let all = hooks.loadDates()
        let recent = UpdateSource.recentRetries(all, now: hooks.now())
        if recent.count != all.count { hooks.saveDates(recent) }
        return recent.count
    }

    /// 启动时:上次记下的结果是网络失败、自动检查开着、窗口内次数没用完就排一次(Sparkle 失败那一轮照样写
    /// `SULastCheckTime`,不补的话要等满一个周期才再查)。
    public func afterLaunch(lastResult: String?) {
        let recent = recentCount()
        guard UpdateSource.retriesAtLaunch(lastResult: lastResult, autoCheck: hooks.autoCheck(), recentRetries: recent) else { return }
        arm(why: "last update check ended with \(lastResult ?? "-") before launch", recent: recent)
    }

    /// 一轮检查结束时按结果处理(`UpdateSource.retryAction`):网络失败排一次,查成了收掉,用户取消和别的错误不动。
    public func afterCycle(result: String?) {
        let recent = recentCount()
        switch UpdateSource.retryAction(result: result, autoCheck: hooks.autoCheck(), recentRetries: recent) {
        case .keep:
            return
        case .cancel:
            if let result, UpdateSource.retryableResults.contains(result), hooks.autoCheck() {
                hooks.log("update check ended with \(result), \(recent) rechecks in 24h already, waiting for the next scheduled check")
            }
            cancel()
        case .schedule:
            arm(why: "update check ended with \(result ?? "-")", recent: recent)
        }
    }

    public func cancel() {
        cancelTimer?()
        cancelTimer = nil
        scheduledAt = nil
    }

    /// 收掉排着的,清空记下的补查时刻(调试用)。
    public func reset() {
        cancel()
        hooks.saveDates([])
    }

    private func arm(why: String, recent: Int) {
        let delay = hooks.delay()
        cancelTimer?()
        scheduledAt = hooks.now().addingTimeInterval(delay)
        hooks.log("\(why), checking again in \(Int(delay))s (\(recent + 1)/\(UpdateSource.retryLimitPerDay) in 24h)")
        cancelTimer = hooks.schedule(delay) { [weak self] in self?.run() }
    }

    /// 到点:「自动检查更新」这期间关了就不查;发出去的这一次记进窗口(落盘)。
    private func run() {
        cancelTimer = nil
        scheduledAt = nil
        guard hooks.autoCheck() else {
            hooks.log("update recheck skipped: automatic checks are off")
            return
        }
        let now = hooks.now()
        hooks.saveDates(UpdateSource.recentRetries(hooks.loadDates(), now: now) + [now])
        hooks.log("rechecking for updates after a network failure")
        hooks.check()
    }
}
