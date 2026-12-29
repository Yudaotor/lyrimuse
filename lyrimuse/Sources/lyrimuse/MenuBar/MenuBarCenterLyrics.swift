import AppKit
import ApplicationServices
import Combine
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "menubar-center")

/// 菜单栏上两侧已经被占掉的地方:前台 App 的菜单(左边)、各家的状态栏图标(右边)。「菜单栏正中」那一档
/// 据此让开(`MenuBarCenterLayout`);图标旁那一格被系统藏掉、收窄或只留图标时,也按它数左边还有哪几家(`MenuBarStatusItemFit.neighbors`)。
///
/// 两样都只能经辅助功能读:状态栏项从 macOS 27 起由系统 MenuBarAgent 托管,窗口列表里已经没有它们的窗口。
/// 读状态栏项要挨个问每个 App 要 `AXExtrasMenuBar`,全量问一遍约 3 秒(一部分进程到超时才回),所以放在后台队列,
/// 全量只在开始读时和隔几分钟做一次,平时只复查已知有图标的那几家和新开的 App。
/// 什么时候读由 `MenuBarOccupancyReads` 定:使用方用 `setNeed(_:client:)` 报此刻要读什么,一方都不要时监听和计时都停。
/// App 打开 / 退出、切换前台、屏幕或自己那一格变了时读一轮;只有「菜单栏正中」放歌时另外每 `pollSeconds` 秒复查。
/// 没授权时什么都不读、读数清空,两侧按屏幕边缘算。停下时读数留着,再开时先按它摆,同时后台补读一轮。
@MainActor
final class MenuBarOccupancy {
    static let shared = MenuBarOccupancy()

    /// 有状态栏图标的那几家:pid → 各图标的框(辅助功能坐标,左上角为原点、y 向下)。
    private(set) var statusItemFrames: [pid_t: [CGRect]] = [:]
    /// 其中是实时活动胶囊的(都挂在 MenuBarAgent 名下,`statusItemFrames` 里照样有),随那一轮一起读。
    private(set) var liveActivityFrames: [CGRect] = []
    /// 前台 App 菜单栏各项的框(同上)。
    private(set) var frontMenuFrames: [CGRect] = []
    /// `frontMenuFrames` 是哪一家的、最近一次读自己的菜单在主线程上用了几毫秒(`debug/state`)。
    private var frontMenusPID: pid_t?
    private var ownMenusReadMs: Double?
    /// 前台菜单读到没排版的结果后的重读。
    private var menuRetries = MenuBarOccupancyReads.MenuRetries()
    private var pendingMenuRetry: DispatchWorkItem?
    /// `debug/menubar-occupancy?on=1&front=self`:当作前台就是自己,不用真的把 App 激活到前台。
    private var debugFrontIsSelf = false
    /// 读数变了(值真的变了才调;开始读、多了一方要读之后读完头一轮时没变也调一次)。
    var onChange: (() -> Void)?
    /// 读得到所有 App 的菜单和状态栏项。只放行了部分 App 时当没授权:漏读的那些不知道在哪,按读到的让位会盖住它们。
    private static var mayReadEveryApp: Bool { AccessibilityAccess.scope() == .full }
    /// 打开后第一轮全量扫完了(或没授权、不扫)。没扫完之前右侧按屏幕边缘算,刘海屏上会先落到刘海右边、扫完再跳到左边,
    /// 所以正中那几扇等它为真再出来。
    var isReady: Bool { firstScanDone || !Self.mayReadEveryApp }
    private var firstScanDone = false
    /// 读数落定过几轮(全量、复查都算,值没变也算)。用的一方记下这个数,等它变大就知道手上的读数是那之后读的。
    private(set) var completedScans = 0
    /// 有一轮全量扫描在后台跑着(`scanIfNotReady` 不重复发)。
    private var fullScanInFlight = false
    /// 最近一轮全量扫描问了哪几家(`debug/state`)。
    private var lastFullScanPIDs: [pid_t] = []
    private var lastFullScanAt: Date?
    /// 下一轮读完时值没变也调 `onChange`:等着这一轮的一方靠它接着往下判。
    private var announcesNextRound = false
    private var schedule = MenuBarOccupancyReads.Schedule()
    private var pendingRounds: [MenuBarOccupancyReads.Stage: DispatchWorkItem] = [:]

    /// 此刻要读数的使用方各要什么,和合起来要什么(nil = 停着)。
    private var clients: [ObjectIdentifier: MenuBarOccupancyReads.Need] = [:]
    private var need: MenuBarOccupancyReads.Need?
    private var active: Bool { need != nil }
    /// 每次打开 / 关掉加一。后台那一轮回来时代数对不上就丢掉:关了又开时,上一轮的结果不能算成这一轮的首轮扫描。
    private var generation = 0
    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    /// 有过状态栏图标的那几家各挂一个退出监视:只有菜单栏图标的 App 退出时系统不发 `NSWorkspace` 通知。
    /// 停下时也留着:不轮询,退出时才来一次,被系统收起、这一轮读不到图标的那几家也不漏。见 06 章决策 140。
    private var exitSources: [pid_t: DispatchSourceProcess] = [:]
    private var pollCount = 0
    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.menubar-occupancy", qos: .utility)

    private static let pollSeconds: TimeInterval = 20
    private static let fullScanEvery = 15
    /// 问一个 App 最多等多久。不回的多半是没有界面的后台进程。
    nonisolated private static let messagingTimeout: Float = 0.1

    private init() {}

    /// 登记(或撤掉,nil)一方此刻要读什么。哪一方什么时候要读由 `MenuBarOccupancyReads` 定。
    func setNeed(_ next: MenuBarOccupancyReads.Need?, client: ObjectIdentifier) {
        let before = clients[client]
        guard next != before else { return }
        clients[client] = next
        let old = need
        need = MenuBarOccupancyReads.combined(clients.values)
        guard need != old || before == nil else { return }
        logger.notice("""
            menu bar reads: on=\(self.need != nil, privacy: .public) polls=\(self.need?.polls ?? false, privacy: .public) \
            frontMenus=\(self.need?.frontMenus ?? false, privacy: .public)
            """)
        guard let need else {
            generation += 1
            stop()
            return
        }
        guard let old else {
            generation += 1
            start()
            return
        }
        updateTimer()
        if MenuBarOccupancyReads.needsCatchUp(clientJoined: before == nil, from: old, to: need) {
            announcesNextRound = true
            rescanSoon()
        }
    }

    private func notifyChange() {
        onChange?()
    }

    private func start() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.note(.activated) }
            },
            // 进程号从通知自带的字段读(`WorkspaceAppNote`),不读 `NSRunningApplication` 的属性。
            nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let pid = WorkspaceAppNote.pid(note) else { return }
                MainActor.assumeIsolated { self?.note(.launched(pid)) }
            },
            nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let pid = WorkspaceAppNote.pid(note) else { return }
                MainActor.assumeIsolated { self?.appQuit(pid) }
            },
        ]
        // 只有菜单栏图标的 App 打开时没有通知,只在 App 表里露面。激活策略在后台队列上读,同 `scanAll`;
        // 普通 App 由上面那条通知管,没有界面的后台进程不会有图标。
        let queue = queue
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            guard change.kind == .insertion, let apps = change.newValue, !apps.isEmpty else { return }
            queue.async {
                let pids = apps.filter { $0.activationPolicy == .accessory }.map(\.processIdentifier).filter { $0 > 0 }
                guard !pids.isEmpty else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { pids.forEach { self?.note(.launched($0)) } }
                }
            }
        }
        updateTimer()
        announcesNextRound = true
        if dropReadingsIfUntrusted() { return }
        readFrontMenus()
        // 停着的时候开了、退了哪些 App 不知道,重新开始时全量读一轮。
        scanAll()
    }

    /// 只停计时和监听,读数和 `firstScanDone` 留着:暂停、焦点在两块屏之间来回、锁屏时会频繁关了又开,
    /// 清掉的话每次再开都要先空等一轮全量扫描(约 3 秒)。
    private func stop() {
        updateTimer()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
        runningAppsObservation = nil
        pendingRounds.values.forEach { $0.cancel() }
        pendingRounds = [:]
        schedule.clear()
        cancelMenuRetry()
        fullScanInFlight = false
    }

    /// 一家退出了:去掉它的旧读数,过一会儿补读一轮(它让出地方后别家跟着挪)。停着时只去掉读数。
    private func appQuit(_ pid: pid_t) {
        let held = statusItemFrames.removeValue(forKey: pid) != nil
        guard active else { return }
        if held { notifyChange() }
        note(.quit)
    }

    /// 给还没盯着的 `pids` 挂退出监视。自己不盯。
    private func watchExits(of pids: some Sequence<pid_t>) {
        for pid in pids where pid > 0 && pid != getpid() && exitSources[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let source = self.exitSources.removeValue(forKey: pid) else { return }
                    source.cancel()
                    self.appQuit(pid)
                }
            }
            exitSources[pid] = source
            source.activate()
        }
    }

    /// 定时复查只在有一方要时才有计时器。
    private func updateTimer() {
        guard need?.polls == true else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.pollSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 有变化:按 `MenuBarOccupancyReads.Schedule` 排(或并进已经排着的)几轮。
    private func note(_ event: MenuBarOccupancyReads.Event) {
        guard let need else { return }
        if event == .activated { cancelMenuRetry() }
        let now = ProcessInfo.processInfo.systemUptime
        let plan = schedule.note(event, need: need, now: now)
        if plan.menusNow { readFrontMenus() }
        for (stage, due) in plan.due {
            pendingRounds[stage]?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.runRound(stage) }
            pendingRounds[stage] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - now), execute: work)
        }
    }

    private func runRound(_ stage: MenuBarOccupancyReads.Stage) {
        pendingRounds[stage] = nil
        guard active, let round = schedule.take(stage) else { return }
        if dropReadingsIfUntrusted() { return }
        if round.statusItems {
            if MenuBarOccupancyReads.fullRoundDue(firstDone: firstScanDone, inFlight: fullScanInFlight,
                                                  sinceLastFull: lastFullScanAt.map { Date().timeIntervalSince($0) } ?? .infinity) {
                scanAll()
            } else {
                scan(pids: Array(Set(statusItemFrames.keys).union(round.pids).union([getpid()])), full: false)
            }
        }
        if round.frontMenus { readFrontMenus() }
    }

    /// 首轮还没读完时当场补一轮全量(刚授权的那一刻 `isReady` 变假,别等下一次轮询)。已经有一轮在跑就不重复发。
    func scanIfNotReady() {
        guard active, !firstScanDone, !fullScanInFlight, Self.mayReadEveryApp else { return }
        readFrontMenus()
        scanAll()
    }

    /// 第 `mark` 轮之后又读完过一轮、首轮全量也扫过了。没授权时什么都读不到,不用等,也算。
    func hasReadings(since mark: Int) -> Bool {
        !Self.mayReadEveryApp || (firstScanDone && completedScans > mark)
    }

    /// `debug/menubar-occupancy?on=1|0[&front=self]`:当作有一方要读数,不动设置、不出正中那几扇;`frontIsSelf` 再当作前台是自己。
    /// 只给验证用。
    func setDebugActive(_ on: Bool, frontIsSelf: Bool) {
        let frontChanged = debugFrontIsSelf != frontIsSelf
        debugFrontIsSelf = frontIsSelf
        setNeed(on ? MenuBarOccupancyReads.Need(frontMenus: true, polls: true) : nil, client: ObjectIdentifier(DebugClient.self))
        if frontChanged { readFrontMenus() }
    }

    private enum DebugClient {}

    /// `debug/state` 的 `menuBarOccupancy`:开没开、在不在定时复查、读不读前台菜单、首轮扫完没有、落定过几轮、最近一轮全量问了哪几家、哪几家有图标(各几个)、前台菜单几项、
    /// 是哪一家的、右缘在哪、读自己的菜单用了几毫秒、没排版重读了几次、还排没排着。
    var debugState: [String: Any] {
        [
            "active": active,
            "polls": need?.polls ?? false,
            "readsFrontMenus": need?.frontMenus ?? false,
            "ready": isReady,
            "accessibility": AccessibilityAccess.scope().rawValue,
            "frontMenusPID": frontMenusPID.map { Int($0) } ?? NSNull(),
            "frontMenusMaxX": frontMenuFrames.map(\.maxX).max() ?? NSNull(),
            "ownMenusReadMs": ownMenusReadMs ?? NSNull(),
            "menuRetries": menuRetries.used,
            "menuRetryPending": pendingMenuRetry != nil,
            "completedScans": completedScans,
            "lastFullScanPIDs": lastFullScanPIDs,
            "liveActivities": liveActivityFrames.map { [$0.minX, $0.maxX] },
            "statusItems": Dictionary(uniqueKeysWithValues: statusItemFrames.map { (String($0.key), $0.value.count) }),
            "frontMenus": frontMenuFrames.count,
            "exitWatches": exitSources.count,
        ]
    }

    /// 屏幕排列变了、自己那一格重建了:过一会儿补读已知那几家(含自己)和前台菜单。系统摆好新位置要一会儿。
    func rescanSoon() { note(.barChanged) }

    /// 授权被撤销:旧读数作废(不清的话一直按撤销那一刻的位置让),两侧回到按屏幕边缘算。
    private func dropReadingsIfUntrusted() -> Bool {
        guard !Self.mayReadEveryApp else { return false }
        if !statusItemFrames.isEmpty || !frontMenuFrames.isEmpty || firstScanDone {
            statusItemFrames = [:]
            liveActivityFrames = []
            frontMenuFrames = []
            firstScanDone = false
            notifyChange()
        }
        return true
    }

    private func poll() {
        if dropReadingsIfUntrusted() { return }
        pollCount += 1
        // 首轮还没扫成(打开时没授权、后来才给)就按全量补:平时那一轮只复查已知有图标的几家,这时一家都不知道。
        if pollCount % Self.fullScanEvery == 0 || !firstScanDone {
            scanAll()
        } else {
            scan(pids: Array(statusItemFrames.keys), full: false)
        }
        readFrontMenus()
    }

    /// 主线程只取 App 列表,激活策略、进程号在后台队列上读:读它们要同步等系统服务(06 章决策 128)。取列表别挪进后台:
    /// 上面观察着这张表,别的线程同时读会崩(02 章决策 463);后台线程上查 App 表还偶尔返回空,一次全量少了 App 会清掉它的图标位置(02 章决策 262)。
    private func scanAll() {
        let apps = NSWorkspace.shared.runningApplications
        scan(full: true) { apps.filter { $0.activationPolicy != .prohibited }.map(\.processIdentifier) }
    }

    private func scan(pids: [pid_t], full: Bool) {
        guard !pids.isEmpty else { return }
        scan(full: full) { pids }
    }

    /// `full`:这一批是全部有界面的 App,没出现在结果里的旧记录一并清掉。问哪几家由 `resolvePIDs` 在后台队列上给,空表什么都不动。
    private func scan(full: Bool, resolvePIDs: @escaping @Sendable () -> [pid_t]) {
        guard active, Self.mayReadEveryApp else { return }
        let started = Date()
        let generation = generation
        let own = getpid()
        if full { fullScanInFlight = true }
        queue.async { [weak self] in
            let pids = resolvePIDs()
            var found: [pid_t: [CGRect]] = [:]
            var liveActivities: [CGRect]?
            // 读失败(超时、卡住)的那家沿用上一次的读数:当成没有图标的话歌词会铺过去、盖住它的图标还吞掉点击。
            var failed: [pid_t] = []
            for pid in pids where pid != own {
                // 认进程看可执行文件名:后台线程上查 App 表不可靠。
                let isMenuBarAgent = ControlStripProcess.executablePath(of: pid)?.hasSuffix("/MenuBarAgent") == true
                guard let items = Self.extras(pid: pid, marksLiveActivities: isMenuBarAgent) else {
                    failed.append(pid)
                    continue
                }
                if isMenuBarAgent { liveActivities = items.filter(\.isLiveActivity).map(\.frame) }
                let frames = items.map(\.frame)
                if !frames.isEmpty { found[pid] = frames }
            }
            let elapsed = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.active, self.generation == generation else { return }
                    if full { self.fullScanInFlight = false }
                    guard !pids.isEmpty else { return }
                    if full {
                        self.lastFullScanPIDs = pids.sorted()
                        self.lastFullScanAt = Date()
                    }
                    var found = found, failed = failed
                    if pids.contains(own) {
                        if let items = Self.extras(pid: own, marksLiveActivities: false) {
                            if !items.isEmpty { found[own] = items.map(\.frame) }
                        } else {
                            failed.append(own)
                        }
                    }
                    self.completedScans += 1
                    var next = self.statusItemFrames
                    if full {
                        next = found
                    } else {
                        for pid in pids { next[pid] = found[pid] }
                    }
                    for pid in failed { next[pid] = self.statusItemFrames[pid] }
                    self.watchExits(of: next.keys)
                    if full {
                        logger.debug("""
                            status items scanned: apps=\(pids.count, privacy: .public) \
                            holders=\(next.count, privacy: .public) secs=\(elapsed, privacy: .public)
                            """)
                    }
                    if full { self.firstScanDone = true }
                    let announces = self.announcesNextRound && self.firstScanDone
                    if announces { self.announcesNextRound = false }
                    let pills = liveActivities ?? self.liveActivityFrames
                    guard next != self.statusItemFrames || pills != self.liveActivityFrames || announces else { return }
                    self.statusItemFrames = next
                    self.liveActivityFrames = pills
                    self.notifyChange()
                }
            }
        }
    }

    /// `retryOf`:这一次是那一家没排版的重读,前台换了就不读。
    private func readFrontMenus(retryOf: pid_t? = nil) {
        guard need?.frontMenus == true, Self.mayReadEveryApp,
              let app = debugFrontIsSelf ? NSRunningApplication.current : NSWorkspace.shared.frontmostApplication else { return }
        let generation = generation
        queue.async { [weak self] in
            // 进程号也在后台读:读它要同步等系统服务(04 章决策 130)。
            let pid = app.processIdentifier
            guard retryOf == nil || retryOf == pid else { return }
            if pid == getpid() {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.readOwnMenus(generation: generation) } }
                return
            }
            // 锁屏时前台是 loginwindow:它没有菜单栏,解锁后菜单栏上还是上一个 App 的,读数照旧。
            guard ControlStripProcess.executablePath(of: pid)?.hasSuffix("/loginwindow") != true else { return }
            // 读失败沿用上一次的读数,同上。
            guard let frames = Self.menuBarFrames(pid: pid) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.setFrontMenus(frames, of: pid, generation: generation) }
            }
        }
    }

    /// 前台是自己时的菜单。不在 Dock 里显示时菜单栏上没有自己的菜单,留着的是上一个 App 的,读数照旧。
    private func readOwnMenus(generation: Int) {
        guard active, self.generation == generation, NSApp.activationPolicy() == .regular else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let frames = Self.menuBarFrames(pid: getpid())
        ownMenusReadMs = (ProcessInfo.processInfo.systemUptime - started) * 1000
        guard let frames else { return }
        setFrontMenus(frames, of: getpid(), generation: generation)
    }

    private func setFrontMenus(_ frames: [CGRect], of pid: pid_t, generation: Int) {
        guard active, self.generation == generation else { return }
        switch menuRetries.note(frames, of: pid, screensHidden: ScreenVisibility.shared.isHidden) {
        case .keep(let delay):
            if let delay { scheduleMenuRetry(of: pid, after: delay) }
            return
        case .adopt:
            cancelMenuRetry()
        }
        frontMenusPID = pid
        guard frames != frontMenuFrames else { return }
        frontMenuFrames = frames
        notifyChange()
    }

    private func scheduleMenuRetry(of pid: pid_t, after delay: TimeInterval) {
        logger.notice("front menus not laid out: pid=\(pid, privacy: .public) retry=\(self.menuRetries.used, privacy: .public) in=\(delay, privacy: .public)")
        pendingMenuRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingMenuRetry = nil
            guard self.menuRetries.due(for: pid, screensHidden: ScreenVisibility.shared.isHidden) else { return }
            self.readFrontMenus(retryOf: pid)
        }
        pendingMenuRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelMenuRetry() {
        pendingMenuRetry?.cancel()
        pendingMenuRetry = nil
        menuRetries.clear()
    }

    /// `marksLiveActivities`:多读一次子角色,认出哪几项是实时活动胶囊。只有 MenuBarAgent 有,别家不读。
    nonisolated private static func extras(pid: pid_t, marksLiveActivities: Bool) -> [(frame: CGRect, isLiveActivity: Bool)]? {
        children(pid: pid, attribute: kAXExtrasMenuBarAttribute, marksLiveActivities: marksLiveActivities)
    }

    nonisolated private static func menuBarFrames(pid: pid_t) -> [CGRect]? {
        children(pid: pid, attribute: kAXMenuBarAttribute, marksLiveActivities: false)?.map(\.frame)
    }

    /// 读别家放后台队列;读自己(`getpid()`)只能在主线程:系统不走进程间通信,直接在调用的那条线程上执行 AppKit,
    /// 放后台会抛异常、读不出来(06 章决策 141)。
    nonisolated private static func children(pid: pid_t, attribute: String,
                                             marksLiveActivities: Bool) -> [(frame: CGRect, isLiveActivity: Bool)]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var bar: CFTypeRef?
        // 没有这一栏(多数 App 没有状态栏图标)是空,不是读失败;只有读失败(超时、出错)返回 nil。
        let error = AXUIElementCopyAttributeValue(app, attribute as CFString, &bar)
        if error == .attributeUnsupported || error == .noValue { return [] }
        guard error == .success, let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        // 超时只管设过的那一个元素,往下取到的菜单栏、各项都要各设一次,不然卡住的 App 每一步按系统默认等 6 秒。
        let barElement = bar as! AXUIElement
        AXUIElementSetMessagingTimeout(barElement, messagingTimeout)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }
        return items.compactMap { item in
            AXUIElementSetMessagingTimeout(item, messagingTimeout)
            var position: CFTypeRef?
            var size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size,
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            var extent = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
            var subrole: CFTypeRef?
            let isLiveActivity = marksLiveActivities
                && AXUIElementCopyAttributeValue(item, kAXSubroleAttribute as CFString, &subrole) == .success
                && subrole as? String == "AXLiveActivity"
            return (CGRect(origin: point, size: extent), isLiveActivity)
        }
    }
}

/// 正中那一扇的内容视图,收这一扇上的点击:歌词标签和悬停三键那一层都 `hitTest -> nil`,点击全落到这里。
@MainActor
final class MenuBarCenterContentView: NSView {
    var onMouseDown: ((MenuBarCenterContentView, NSEvent) -> Void)?
    /// 读屏软件按下这一扇:当左键点在三个键之外,弹面板。
    var onAccessibilityPress: ((MenuBarCenterContentView) -> Void)?
    /// 装提示那一刻的尺寸。
    private var toolTipSize: CGSize?

    /// 这一扇此刻的整段文字:悬停提示,也是读屏软件念的名字(图层上的字它读不到);nil = 收起了。
    /// `NSView.toolTip` 按设置那一刻的尺寸圈触发范围,格宽逐句变,所以尺寸变了也要先清掉再设一遍。
    func setSpokenText(_ text: String?) {
        guard toolTip != text || toolTipSize != bounds.size else { return }
        toolTip = nil
        toolTip = text
        toolTipSize = bounds.size
        setAccessibilityElement(text != nil)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onAccessibilityPress else { return false }
        onAccessibilityPress(self)
        return true
    }

    // 不激活的面板当不了 key,第一下点击就要算数。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onMouseDown?(self, event) }
    override func rightMouseDown(with event: NSEvent) { onMouseDown?(self, event) }
}

/// 「菜单栏正中」那一档的窗口:每块要放的屏一扇,透明、钉在那块屏的菜单栏上,里面各是一份跟状态栏项同款的
/// `MenuBarScrollingLabel`。画什么由 `MenuBarStatusItem.refresh()` 决定(同一套断句、配速、染色、副行),
/// 这里只管放哪几块屏、每扇多宽、摆在哪、显隐,以及这一扇上的点击与悬停(怎么响应由 `MenuBarStatusItem` 定)。
/// 窗口只盖住两侧之间那段空着的菜单栏,收点击不挡别家的菜单和图标。
///
/// 全屏 Space 里菜单栏收起,这扇窗也不跟进去:collectionBehavior 不带全屏辅助那一项。
@MainActor
final class MenuBarCenterLyrics {
    /// 一块屏上的那一扇。按屏幕 ID(`ScreenIdentity`)记,插拔、重排屏幕都不会认错。
    @MainActor
    final class Slot {
        let label = MenuBarScrollingLabel()
        let content = MenuBarCenterContentView()
        let hoverControls = MenuBarHoverControlsView(reportsAppearance: false)
        let panel: NSPanel
        var animationsPaused = false

        init(panel: NSPanel) { self.panel = panel }
    }

    enum Click {
        /// 左键:弹面板,悬停三键接管着时点在键上就是播放控制。
        case primary
        /// 右键 / ⌃左键:弹完整菜单。
        case menu
    }

    /// 点了某一扇。`view` 是那一扇的内容视图(面板、菜单挂在它下面),`point` 在它的坐标里。
    var onClick: ((Click, NSView, NSPoint) -> Void)?
    /// 摆着的几扇收掉了。
    var onHidden: (() -> Void)?
    /// 指针进 / 出正中那几扇(参数是此刻在不在任何一扇上)。
    var onHoverChange: ((Bool) -> Void)?
    /// 这一扇的内容视图上此刻锚着左键面板。锚着的那一扇 `keep(only:)` / `hide` 都不收,面板收起后的那次重算再落地。
    var isAnchoringPanel: ((NSView) -> Bool)?

    private var slots: [String: Slot] = [:]
    /// 指针停在哪一扇上。
    private var hoveredKey: String?
    /// 哪一扇正换成悬停三键。
    private var engagedKey: String?
    /// 每块屏最近一次算出的那一段与两侧读数,给 `debug/state` 看。
    private var readings: [String: (span: ClosedRange<CGFloat>, menusMaxX: CGFloat?, statusItemsMinX: CGFloat?)] = [:]
    private var pendingHide: DispatchWorkItem?
    private var appearanceSink: AnyCancellable?

    /// 本机验证用(`debug/menubar-center?ignore-notch=1`):当作没有刘海、直接压在正中,刘海屏的开发机才验得到无刘海屏的摆法。
    static var ignoresNotchForDebug = false
    /// 本机验证用(`debug/notch-island`):正中歌词按这颗假装的摄像头孔让位,跟灵动岛那份同时设。只管让位,`notchRange` 仍是真的。
    static var simulatedIsland: NotchIslandSimulation?

    /// 每一扇里的标签(对表、换色、冻住动画都要挨个喂)。
    var labels: [MenuBarScrollingLabel] { slots.values.map(\.label) }
    var windows: [NSWindow] { slots.values.map(\.panel) }
    /// 至少一扇摆在屏上、没在收的路上。
    var isShowing: Bool { pendingHide == nil && slots.values.contains { $0.panel.isVisible } }
    /// 给 `debug/state` 看:每一扇的屏幕、窗口与两侧读数。
    var debugSlots: [[String: Any]] {
        slots.map { id, slot in
            var out: [String: Any] = ["screenID": id, "visible": slot.panel.isVisible,
                                      "spoken": slot.content.toolTip.map { $0 as Any } ?? NSNull(),
                                      "frame": [slot.panel.frame.minX, slot.panel.frame.minY,
                                                slot.panel.frame.width, slot.panel.frame.height]]
            if let reading = readings[id] {
                out["span"] = [reading.span.lowerBound, reading.span.upperBound]
                out["menusMaxX"] = reading.menusMaxX.map { $0 as Any } ?? NSNull()
                out["statusItemsMinX"] = reading.statusItemsMinX.map { $0 as Any } ?? NSNull()
            }
            return out
        }
    }

    init() {
        appearanceSink = MenuBarAppearanceStore.shared.$isDark.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let appearance = MenuBarAppearanceStore.shared.appearance
                for slot in self.slots.values {
                    slot.label.appearance = appearance
                    slot.hoverControls.appearance = appearance
                }
            }
    }

    /// 刘海横跨的那一段(全局横坐标,跟灵动岛量刘海同一套 API);没有刘海、或调试开关打开时 nil。
    static func notchRange(of screen: NSScreen) -> ClosedRange<CGFloat>? {
        guard !ignoresNotchForDebug, screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX else { return nil }
        return left.maxX...right.minX
    }

    /// 正中歌词给刘海让开的那一段:刘海屏就是 `notchRange`,岛屏上放宽到系统灵动岛放歌时盖不到的地方。
    static func yieldRange(of screen: NSScreen) -> ClosedRange<CGFloat>? {
        if let island = simulatedIsland, island.screenID == nil || island.screenID == ScreenIdentity.id(of: screen) {
            return NotchIsland.menuBarYield(cutout: island.cutout(in: screen.frame), cutoutHeight: island.height)
        }
        return notchRange(of: screen).map { NotchIsland.menuBarYield(cutout: $0, cutoutHeight: screen.safeAreaInsets.top) }
    }

    /// 菜单栏歌词归不归居中的窗口画(选了「菜单栏正中」且有能用的屏,不管菜单栏歌词开没开),由菜单栏那一项每次刷新时报。
    static let inUse = CurrentValueSubject<Bool, Never>(false)

    /// 居中歌词这一刻放哪几块屏(按「显示在」那一项)。空 = 一块都不放,歌词照旧在图标旁。
    static func targetScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        let settings = AppSettings.shared
        let separateSpaces = NSScreen.screensHaveSeparateSpaces
        let candidates = screens.enumerated().map { index, screen in
            MenuBarCenterLayout.ScreenCandidate(
                hasMenuBar: MenuBarCenterLayout.showsMenuBar(
                    separateSpaces: separateSpaces, isPrimary: index == 0,
                    frameMaxY: screen.frame.maxY, visibleFrameMaxY: screen.visibleFrame.maxY))
        }
        let choice: MenuBarCenterLayout.ScreenChoice
        switch settings.menuBarCenterScreen {
        case AppSettings.menuBarCenterAllScreens: choice = .all
        case AppSettings.menuBarCenterAutoScreen: choice = .auto
        case let id: choice = .specific(screens.firstIndex { ScreenIdentity.id(of: $0) == id })
        }
        return MenuBarCenterLayout.pickScreens(candidates, choice: choice).map { screens[$0] }
    }

    static func menuBarHeight(of screen: NSScreen) -> CGFloat {
        let height = screen.frame.maxY - screen.visibleFrame.maxY
        return height > 0 ? height : MenuBarCenterLayout.fallbackMenuBarHeight
    }

    private static func key(of screen: NSScreen) -> String {
        ScreenIdentity.id(of: screen) ?? "\(screen.frame.minX),\(screen.frame.minY)"
    }

    /// 这块屏的菜单栏里能放歌词的那一段。nil = 两侧挤得放不下。
    func span(on screen: NSScreen) -> ClosedRange<CGFloat>? {
        let occupied = Self.occupiedSpan(on: screen, notch: Self.yieldRange(of: screen))
        readings[Self.key(of: screen)] = occupied.span.map { ($0, occupied.menusMaxX, occupied.statusItemsMinX) }
        return occupied.span
    }

    /// 按 `MenuBarOccupancy` 此刻的读数,这块屏菜单栏两侧之间空着的那一段(`MenuBarCenterLayout.usableSpan`),连同两侧的读数。
    static func occupiedSpan(on screen: NSScreen, notch: ClosedRange<CGFloat>?)
        -> (span: ClosedRange<CGFloat>?, menusMaxX: CGFloat?, statusItemsMinX: CGFloat?) {
        let occupancy = MenuBarOccupancy.shared
        let screenFrames = NSScreen.screens.map(\.frame)
        let menuFrames = occupancy.frontMenuFrames
        let itemFrames = occupancy.statusItemFrames.values.flatMap { $0 }
        let menusMaxX = MenuBarCenterLayout.menusMaxX(
            menuFrames: menuFrames, screenFrames: screenFrames, target: screen.frame)
        let statusItemsMinX = MenuBarCenterLayout.statusItemsMinX(
            itemFrames: itemFrames, screenFrames: screenFrames,
            target: screen.frame, primaryMaxY: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY,
            menuBarHeight: menuBarHeight(of: screen))
        let span = MenuBarCenterLayout.usableSpan(
            screenMinX: screen.frame.minX, screenMaxX: screen.frame.maxX,
            menusMaxX: menusMaxX, statusItemsMinX: statusItemsMinX, notch: notch)
        return (span, menusMaxX, statusItemsMinX)
    }

    /// 只留这几块屏上的那一扇,别的立刻收掉、拆掉(换了「显示在」、拔了显示器、某块屏两侧挤得放不下);锚着面板的那一扇除外。
    func keep(only screens: [NSScreen]) {
        let wanted = Set(screens.map(Self.key(of:)))
        for (id, slot) in slots where !wanted.contains(id) && isAnchoringPanel?(slot.content) != true {
            slot.panel.orderOut(nil)
            slot.label.clear()
            forgetPointer(on: id)
            slots[id] = nil
            logger.notice("center lyrics dropped screen \(id, privacy: .public)")
        }
    }

    /// 把 `screen` 上那一扇摆到菜单栏的 `span` 里、宽 `contentWidth`(以屏幕中线居中)并显示,返回它的标签。
    /// 标签的高按状态栏按钮算、在菜单栏里竖直居中 —— 跟状态栏那一格同一套行高与双排落位。
    /// `spoken`:悬停提示和读屏念的整段文字。
    func show(on screen: NSScreen, span: ClosedRange<CGFloat>, contentWidth: CGFloat, spoken: String) -> MenuBarScrollingLabel {
        pendingHide?.cancel()
        pendingHide = nil
        let key = Self.key(of: screen)
        let slot = slots[key] ?? makeSlot(key: key)
        let barHeight = Self.menuBarHeight(of: screen)
        let width = min(contentWidth.rounded(.up), span.upperBound - span.lowerBound)
        let x = MenuBarCenterLayout.originX(width: width, screenMidX: screen.frame.midX, span: span)
        let frame = NSRect(x: x, y: screen.frame.maxY - barHeight, width: width, height: barHeight)
        if slot.panel.frame != frame { slot.panel.setFrame(frame, display: false) }
        let labelHeight = min(NSStatusBar.system.thickness, barHeight)
        let labelFrame = NSRect(x: 0, y: ((barHeight - labelHeight) / 2).rounded(), width: width, height: labelHeight)
        if slot.label.frame != labelFrame { slot.label.frame = labelFrame }
        let controlsFrame = NSRect(x: 0, y: 0, width: width, height: barHeight)
        if slot.hoverControls.frame != controlsFrame { slot.hoverControls.frame = controlsFrame }
        slot.content.setSpokenText(spoken)
        if !slot.panel.isVisible {
            slot.panel.orderFrontRegardless()
            logger.notice("center lyrics shown screen=\(key, privacy: .public) x=\(frame.minX, privacy: .public) w=\(frame.width, privacy: .public)")
        }
        return slot.label
    }

    /// `delay` 秒后全部收起(期间又 `show` 就作罢;锚着面板的那一扇留着)。歌词消失常是一两秒的间隙或假暂停,跟状态栏那一格同样先留一会儿。
    func hide(after delay: TimeInterval = 0) {
        guard slots.values.contains(where: { $0.panel.isVisible }) else { return }
        if delay > 0 {
            guard pendingHide == nil else { return }
            let work = DispatchWorkItem { [weak self] in self?.hideNow() }
            pendingHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            hideNow()
        }
    }

    /// 按每一扇此刻看不看得见冻住 / 恢复它的动画。返回 true = 有一扇刚恢复,调用方该强制对一次表。
    func applyAnimationPause(screensHidden: Bool, reduceMotion: Bool) -> Bool {
        var resumed = false
        for slot in slots.values {
            let paused = screensHidden || !slot.panel.occlusionState.contains(.visible)
            slot.label.setIconAnimationsPaused(paused || reduceMotion)
            guard paused != slot.animationsPaused else { continue }
            slot.animationsPaused = paused
            slot.label.setAnimationsPaused(paused)
            if !paused { resumed = true }
        }
        return resumed
    }

    private func hideNow() {
        pendingHide?.cancel()
        pendingHide = nil
        var hidden = false
        for (id, slot) in slots where slot.panel.isVisible && isAnchoringPanel?(slot.content) != true {
            slot.panel.orderOut(nil)
            slot.label.clear()
            slot.content.setSpokenText(nil)
            forgetPointer(on: id)
            hidden = true
        }
        guard hidden else { return }
        logger.notice("center lyrics hidden")
        onHidden?()
    }

    private func makeSlot(key: String) -> Slot {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.identifier = NSUserInterfaceItemIdentifier("menubar-center-lyrics")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 明说 false:不设时全透明的像素照样把点击漏给底下,字缝里点不中。
        panel.ignoresMouseEvents = false
        // App 不在前台时窗口默认不弹提示,而菜单栏上的字恰恰总是在别的 App 里看。
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let slot = Slot(panel: panel)
        let content = slot.content
        content.wantsLayer = true
        panel.contentView = content
        slot.label.alignmentOverride = .center
        slot.label.appearance = MenuBarAppearanceStore.shared.appearance
        content.addSubview(slot.label)
        slot.hoverControls.appearance = MenuBarAppearanceStore.shared.appearance
        content.addSubview(slot.hoverControls)
        slot.hoverControls.installTracking(on: content)
        slot.hoverControls.onHoverChange = { [weak self] inside in self?.pointerMoved(on: key, inside: inside) }
        content.onMouseDown = { [weak self] view, event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let menu = event.type == .rightMouseDown || flags.contains(.control)
            self?.onClick?(menu ? .menu : .primary, view, view.convert(event.locationInWindow, from: nil))
        }
        content.onAccessibilityPress = { [weak self] view in
            self?.onClick?(.primary, view, NSPoint(x: -1, y: -1))
        }
        slots[key] = slot
        return slot
    }

    // MARK: - 悬停三键

    /// 指针停在某一扇上。
    var isHovered: Bool { hoveredKey != nil }
    /// 有一扇正换成悬停三键。
    var hoverEngaged: Bool { engagedKey != nil }

    private func pointerMoved(on key: String, inside: Bool) {
        if inside {
            hoveredKey = key
        } else if hoveredKey == key {
            hoveredKey = nil
        }
        onHoverChange?(isHovered)
    }

    /// 那一扇收起、拆掉时:指针和三键的记录一起作废(不回调,下一次 `refresh()` 照常画)。
    private func forgetPointer(on key: String) {
        if hoveredKey == key { hoveredKey = nil }
        guard engagedKey == key, let slot = slots[key] else { return }
        engagedKey = nil
        slot.hoverControls.setEngaged(false)
        slot.hoverControls.setSlot(nil)
    }

    /// 指针停着的那一扇换成三个键:歌词收掉(歌词旁的图标留着),三个键排在歌词那一格,纵向给满。
    /// 那一格装不下三个键就不换、返回 false。窗口一点不动;收起的倒计时作废,退出时调用方补一次重算再定收不收。
    /// 歌词格的算式跟状态栏那一格同一份(`MenuBarHoverControls.lyricsSlot`),内容宽按窗口宽减 `slotPadding` 反推。
    func engageHoverControls(icon: MenuBarScrollingLabel.IconBadge?, slotPadding: CGFloat,
                             playing: Bool, withheld: Bool, blocked: Set<PlayerCommand>) -> Bool {
        guard engagedKey == nil, let key = hoveredKey, let slot = slots[key], slot.panel.isVisible else { return false }
        let bounds = slot.content.bounds
        guard let lyrics = MenuBarHoverControls.lyricsSlot(
            buttonWidth: bounds.width, contentWidth: bounds.width - slotPadding,
            reservedIconWidth: MenuBarProgressIcon.reservedWidth(for: icon), iconLeading: icon?.position == .leading)
        else { return false }
        slot.hoverControls.setSlot(CGRect(x: lyrics.x, y: bounds.minY, width: lyrics.width, height: bounds.height))
        guard slot.hoverControls.fitsControls else {
            slot.hoverControls.setSlot(nil)
            return false
        }
        pendingHide?.cancel()
        pendingHide = nil
        if slot.label.showsIconBadge {
            slot.label.clearLyricsKeepingIcon()
        } else {
            slot.label.clear()
        }
        slot.hoverControls.setPlaying(playing)
        slot.hoverControls.setWithheld(withheld)
        slot.hoverControls.setBlocked(blocked)
        slot.hoverControls.setEngaged(true)
        engagedKey = key
        return true
    }

    func releaseHoverControls() {
        guard let key = engagedKey else { return }
        engagedKey = nil
        slots[key]?.hoverControls.setEngaged(false)
        slots[key]?.hoverControls.setSlot(nil)
    }

    /// 这一下点在三个键里的哪一个。没接管、或点的不是接管着的那一扇时 nil。三键那一层铺满内容视图,坐标通用。
    func hoverControl(in view: NSView, at point: NSPoint) -> MenuBarTransportControl? {
        guard let key = engagedKey, let slot = slots[key], slot.content === view else { return nil }
        return slot.hoverControls.control(at: point)
    }

    func setHoverPlaying(_ on: Bool) { slots.values.forEach { $0.hoverControls.setPlaying(on) } }
    func setHoverWithheld(_ on: Bool) { slots.values.forEach { $0.hoverControls.setWithheld(on) } }
    func setHoverBlocked(_ commands: Set<PlayerCommand>) { slots.values.forEach { $0.hoverControls.setBlocked(commands) } }

    // MARK: - 调试(`debug/menubar-center?hover=…&click=…`)

    /// 当作指针进 / 出第一扇摆着的窗口。
    func debugHover(_ inside: Bool) {
        guard let key = slots.first(where: { $0.value.panel.isVisible })?.key else { return }
        pointerMoved(on: key, inside: inside)
    }

    /// 当作在第一扇摆着的窗口正中点了一下。悬停三键接管着时正中是播放 / 暂停。
    func debugClick(_ click: Click) {
        guard let slot = slots.values.first(where: { $0.panel.isVisible }) else { return }
        let bounds = slot.content.bounds
        onClick?(click, slot.content, NSPoint(x: bounds.midX, y: bounds.midY))
    }
}
