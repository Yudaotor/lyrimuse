import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listen-sync")

/// 本机假 Last.fm 服务器(`debug/lastfm-server?root=…&user=…`):收听同步的子命令改发那里,写只在它上面验。只在内存里。
struct LastfmDebugServer: Equatable, Sendable {
    let root: String
    let user: String
}

/// 两页「规则」段「从 Last.fm 同步」「从 ListenBrainz 同步」那一行的状态机,驱动引擎的 `sync-listens` 子命令(listensync.go):
/// 空跑数「N 次收听只在对面」(要联网读两边,打开「规则」段时超过 10 分钟没数过、或上次没数出来才数),点「同步」才真交;往 Last.fm 写之前确认。
/// Last.fm 读不了时 ListenBrainz → Last.fm 按来源分组,勾选记在 `np:listenSyncLastfmSources`,默认一组都不勾。
/// `debug/listenbrainz-server` 和 `debug/lastfm-server` 换上了本机假服务器时子命令也发往那里;只换了一个时不真跑。见 12 章决策 160。
///
/// 下面的「自动同步」(每个方向一个开关,默认关,打开的那一刻记在 features.json):App 启动后每隔几分钟读一次台账
/// (`lyrimuse-listen-sync.json` 的 `auto` / `runs`),距上一轮满一小时就起一轮 `sync-listens -auto -since <打开的那一刻>`,引擎拿着运行锁
/// 再判一次节流。结果只在那一行和侧栏写,不弹通知。往 Last.fm 打开时先确认。见 12 章决策 161。
@MainActor
final class ListenSyncService: ObservableObject {
    static let lastfmToListenBrainz = ListenSyncService(direction: .lastfmToListenBrainz)
    static let listenBrainzToLastfm = ListenSyncService(direction: .listenBrainzToLastfm)

    static func shared(_ direction: ListenSyncDirection) -> ListenSyncService {
        direction == .lastfmToListenBrainz ? lastfmToListenBrainz : listenBrainzToLastfm
    }

    /// 子命令的一行结果,字段跟引擎 `listenSyncOutcome` 的 JSON 一致(listensync_test.go 对着这几行核)。
    struct Outcome: Decodable, Equatable {
        /// 只在对面的一条(`-dry-run -list` 才有,引擎 `syncListen`)。
        struct Item: Decodable, Equatable {
            var uts: Int64
            var artist: String
            var title: String
            var album: String?
            var source: String?

            private enum CodingKeys: String, CodingKey {
                case uts
                case artist = "ar"
                case title = "ti"
                case album = "al"
                case source = "src"
            }
        }

        /// 按来源分组时的一组(引擎 `listenSyncSource`)。
        struct Source: Decodable, Equatable {
            var key: String
            var name: String
            var count: Int
            var selected: Bool

            private enum CodingKeys: String, CodingKey {
                case key
                case name
                case count
                case selected
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
                name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
                count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
                selected = try c.decodeIfPresent(Bool.self, forKey: .selected) ?? false
            }

            init(key: String, name: String, count: Int) {
                self.key = key
                self.name = name
                self.count = count
                self.selected = false
            }
        }

        /// 从文件导入时文件里有什么(引擎 `listenImportFileStats`)。
        struct FileStats: Decodable, Equatable {
            var format = ""
            var rows = 0
            var listens = 0
            var nowPlaying = 0
            var invalid = 0
            var duplicates = 0
            /// `invalid` 里没有日期(或日期太早)、不导入的次数。
            var undated = 0

            private enum CodingKeys: String, CodingKey {
                case format
                case rows
                case listens
                case nowPlaying
                case invalid
                case duplicates
                case undated
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                format = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
                rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 0
                listens = try c.decodeIfPresent(Int.self, forKey: .listens) ?? 0
                nowPlaying = try c.decodeIfPresent(Int.self, forKey: .nowPlaying) ?? 0
                invalid = try c.decodeIfPresent(Int.self, forKey: .invalid) ?? 0
                duplicates = try c.decodeIfPresent(Int.self, forKey: .duplicates) ?? 0
                undated = try c.decodeIfPresent(Int.self, forKey: .undated) ?? 0
            }
        }

        var dir = ""
        var blocked: String?
        var lastfmReadable = false
        var servicesUnknown = false
        var from: Int64 = 0
        var to: Int64 = 0
        var eligible = 0
        var oldest: Int64 = 0
        var newest: Int64 = 0
        var selected = 0
        var matched = 0
        var excluded = 0
        var inFlight = 0
        var tooOld = 0
        var sourceGrouped = false
        var sources: [Source] = []
        var accepted = 0
        var rejected = 0
        var unknown = 0
        var remaining = 0
        var abortedReason: String?
        var items: [Item]?
        /// 自动同步还没到下一轮,子命令什么都没做。
        var skipped = false
        var file: FileStats?
        /// 从文件导入时读不成文件的原因(Core `ListenImportFileError`)。
        var fileError: String?

        init() {}

        private enum CodingKeys: String, CodingKey {
            case dir
            case blocked
            case lastfmReadable
            case servicesUnknown
            case from
            case to
            case eligible
            case oldest
            case newest
            case selected
            case matched
            case excluded
            case inFlight
            case tooOld
            case sourceGrouped
            case sources
            case accepted
            case rejected
            case unknown
            case remaining
            case abortedReason
            case items
            case skipped
            case file
            case fileError
        }

        // Go 那边带 omitempty 的字段缺 key 时不能 throw,一律 decodeIfPresent(同 ListenBrainzBackfillService.Outcome)。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            dir = try c.decodeIfPresent(String.self, forKey: .dir) ?? ""
            blocked = try c.decodeIfPresent(String.self, forKey: .blocked)
            lastfmReadable = try c.decodeIfPresent(Bool.self, forKey: .lastfmReadable) ?? false
            servicesUnknown = try c.decodeIfPresent(Bool.self, forKey: .servicesUnknown) ?? false
            from = try c.decodeIfPresent(Int64.self, forKey: .from) ?? 0
            to = try c.decodeIfPresent(Int64.self, forKey: .to) ?? 0
            eligible = try c.decodeIfPresent(Int.self, forKey: .eligible) ?? 0
            oldest = try c.decodeIfPresent(Int64.self, forKey: .oldest) ?? 0
            newest = try c.decodeIfPresent(Int64.self, forKey: .newest) ?? 0
            selected = try c.decodeIfPresent(Int.self, forKey: .selected) ?? 0
            matched = try c.decodeIfPresent(Int.self, forKey: .matched) ?? 0
            excluded = try c.decodeIfPresent(Int.self, forKey: .excluded) ?? 0
            inFlight = try c.decodeIfPresent(Int.self, forKey: .inFlight) ?? 0
            tooOld = try c.decodeIfPresent(Int.self, forKey: .tooOld) ?? 0
            sourceGrouped = try c.decodeIfPresent(Bool.self, forKey: .sourceGrouped) ?? false
            sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
            accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
            rejected = try c.decodeIfPresent(Int.self, forKey: .rejected) ?? 0
            unknown = try c.decodeIfPresent(Int.self, forKey: .unknown) ?? 0
            remaining = try c.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
            abortedReason = try c.decodeIfPresent(String.self, forKey: .abortedReason)
            items = try c.decodeIfPresent([Item].self, forKey: .items)
            skipped = try c.decodeIfPresent(Bool.self, forKey: .skipped) ?? false
            file = try c.decodeIfPresent(FileStats.self, forKey: .file)
            fileError = try c.decodeIfPresent(String.self, forKey: .fileError)
        }

        var runResult: ListenSyncRunResult {
            ListenSyncRunResult(accepted: accepted, rejected: rejected, unknown: unknown, remaining: remaining, aborted: abortedReason)
        }
    }

    /// 进度文件里的一份(引擎 `listenSyncProgress`)。`phase` 为 "read" 时是从文件导入还在读 ListenBrainz,`done` 是读到的条数;
    /// 为 "lookup" 时往 ListenBrainz 交之前在查匹配条目,这一批要查 `lookupTotal` 首、查完 `lookupDone` 首。
    struct Progress: Decodable, Equatable {
        var dir: String
        var total: Int
        var done: Int
        var phase: String?
        var lookupDone: Int?
        var lookupTotal: Int?

        private enum CodingKeys: String, CodingKey {
            case dir
            case total
            case done
            case phase
            case lookupDone
            case lookupTotal
        }

        /// 在查匹配条目那一步的查完几首 / 要查几首;别的阶段 nil。
        var lookup: (done: Int, total: Int)? {
            guard phase == ListenBrainzBackfillRunning.lookupPhase else { return nil }
            return (lookupDone ?? 0, lookupTotal ?? 0)
        }
    }

    let direction: ListenSyncDirection
    /// 空跑得到的(nil = 还没数过或正在数)。
    @Published private(set) var pending: Outcome?
    @Published private(set) var countFailed = false
    @Published private(set) var lastRun: Outcome?
    @Published private(set) var runFailed = false
    @Published private(set) var busy = false
    @Published private(set) var running = false
    @Published private(set) var progress: Progress?
    /// 「查看…」浮层的清单(从新到旧);nil = 正在读或没读过。
    @Published private(set) var listedItems: [Outcome.Item]?
    @Published private(set) var listFailed = false
    @Published var listPresented = false {
        didSet { if listPresented, !oldValue { loadList() } }
    }
    /// 往 Last.fm 写之前的确认框开着没有。
    @Published var confirmPresented = false
    /// 按来源分组时勾选了的组键(只 ListenBrainz → Last.fm 用)。
    @Published private(set) var selectedSources: Set<String>

    /// 打开自动同步(往 Last.fm 那个方向)的确认框开着没有。
    @Published var autoConfirmPresented = false
    /// 台账里这个方向最近一轮自动同步;nil = 没跑过。
    @Published private(set) var autoRun: ListenSyncAutoRun?
    @Published private(set) var autoRunning = false

    private var countedAt: Date?
    private var refreshQueued = false

    /// 本机假 Last.fm(`debug/lastfm-server`);nil = 照真的。两个方向共用。
    private(set) static var debugLastfm: LastfmDebugServer?
    static let sourcesKey = "np:listenSyncLastfmSources"
    private static let subcommand = "sync-listens"

    private init(direction: ListenSyncDirection) {
        self.direction = direction
        selectedSources = direction == .listenBrainzToLastfm
            ? Set(UserDefaults.standard.stringArray(forKey: Self.sourcesKey) ?? []) : []
    }

    static func ledgerURL(debug: Bool) -> URL {
        LyrimusePaths.configFile(debug ? ListenSyncLedgerSummary.debugFileName : ListenSyncLedgerSummary.fileName)
    }

    static func progressURL(debug: Bool) -> URL {
        LyrimusePaths.configFile(debug ? "lyrimuse-listen-sync-progress-debug.json" : "lyrimuse-listen-sync-progress.json")
    }

    /// 那一行此刻的样子(Core `ListenSyncRules.rowState`)。换上假 Last.fm 时不看 App 记的只读结论(那是真 key 的),只看子命令报的。
    func rowState(websiteImportsLastfm: Bool, lastfmReadsBlocked: Bool) -> ListenSyncRowState {
        ListenSyncRules.rowState(direction: direction, websiteImportsLastfm: websiteImportsLastfm,
                                 lastfmReadsBlocked: lastfmReadsBlocked && Self.debugLastfm == nil,
                                 counts: counts, countFailed: countFailed, running: running,
                                 progress: progress.map { (done: $0.done, total: $0.total) }, lookup: progress?.lookup,
                                 lastRun: lastRun?.runResult, runFailed: runFailed)
    }

    /// 空跑结果,勾选按此刻的(勾选改了不重新空跑)。
    var counts: ListenSyncCounts? {
        guard let p = pending else { return nil }
        let selected = p.sourceGrouped
            ? ListenSyncRules.selectedCount(sources: p.sources.map { (key: $0.key, count: $0.count) }, selected: selectedSources)
            : p.eligible
        return ListenSyncCounts(blocked: p.blocked, eligible: p.eligible, selected: selected, tooOld: p.tooOld, oldest: p.oldest,
                                newest: p.newest, sourceGrouped: p.sourceGrouped, servicesUnknown: p.servicesUnknown)
    }

    /// 打开「规则」段时:超过 10 分钟没数过、或上一次没数出来才数。
    func refreshIfStale() {
        guard ListenSyncRules.recountDue(lastCounted: countedAt, now: Date()) else { return }
        refreshPending()
    }

    /// 重新空跑数一次(上一次真跑的结果不再显示)。正忙时记下、忙完再数。
    func refreshPending() {
        guard !busy else {
            refreshQueued = true
            return
        }
        lastRun = nil
        runFailed = false
        busy = true
        countedAt = Date()
        Task { @MainActor in
            let out = await run(dryRun: true, list: false)
            applyCount(out)
            finishBusy()
        }
    }

    /// 没数出来的不占 10 分钟的间隔:下次打开「规则」段、点「重试」都重新数;自己不接着重试。
    private func applyCount(_ out: Outcome?) {
        pending = out
        countFailed = (out == nil)
        if out == nil { countedAt = nil }
    }

    /// 清单那一趟的代数:又点了一次「查看…」时,还没回来的上一趟作废,晚到的旧清单不盖新的。
    private var listGeneration = 0
    /// 清单那一趟的子命令(每趟一个),换一趟时停掉旧的。
    private var listChild: ChildPID?

    func loadList() {
        listGeneration += 1
        // 上一趟还没回来就停掉它(同 `ListenImportService.loadList`):连开几次浮层不叠几个进程一起读两边。
        listChild?.terminate()
        let lc = ChildPID()
        listChild = lc
        let gen = listGeneration
        listedItems = nil
        listFailed = false
        Task { @MainActor in
            let out = await run(dryRun: true, list: true, listChild: lc)
            guard gen == listGeneration else { return }
            listedItems = out.map { ($0.items ?? []).reversed() }
            listFailed = (out == nil)
        }
    }

    func setSource(_ key: String, on: Bool) {
        guard direction == .listenBrainzToLastfm else { return }
        if on { selectedSources.insert(key) } else { selectedSources.remove(key) }
        UserDefaults.standard.set(selectedSources.sorted(), forKey: Self.sourcesKey)
    }

    /// 点「同步」:往 Last.fm 先弹确认框,往 ListenBrainz 直接跑。
    func requestSync() {
        guard !busy, ListenSyncRules.canSync(rowState(websiteImportsLastfm: false, lastfmReadsBlocked: false), counts: counts) else { return }
        if ListenSyncRules.needsConfirmation(direction) {
            confirmPresented = true
        } else {
            startSync()
        }
    }

    /// 真同步。只换了一个假服务器时不跑:另一边会写到真账号上。
    func startSync() {
        confirmPresented = false
        guard !busy else { return }
        guard Self.debugServersConsistent else {
            logger.notice("listen sync refused: only one of the debug servers is set dir=\(self.direction.rawValue, privacy: .public)")
            return
        }
        busy = true
        running = true
        lastRun = nil
        runFailed = false
        let debug = Self.usingDebugServers
        let progressURL = Self.progressURL(debug: debug)
        _ = FileIO.remove(progressURL)
        // 两个方向、手动和自动共用一份进度文件:只认这个方向的,另一个方向那一轮(或排在运行锁后面时跑着的自动同步)的不显示在这一行。
        let dir = direction.rawValue
        let poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let p = await Task.detached(priority: .utility) { FileIO.decodeJSON(Progress.self, from: progressURL) }.value
                if let p, p.dir == dir, p.total > 0, !Task.isCancelled { self?.progress = p }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        Task { @MainActor in
            let out = await run(dryRun: false, list: false)
            poll.cancel()
            progress = nil
            running = false
            lastRun = out
            runFailed = (out == nil)
            refreshQueued = false
            countedAt = Date()
            let recount = await run(dryRun: true, list: false)
            applyCount(recount)
            finishBusy()
            logger.notice("""
                listen sync finished dir=\(self.direction.rawValue, privacy: .public) accepted=\(out?.accepted ?? -1, privacy: .public) \
                rejected=\(out?.rejected ?? -1, privacy: .public) unknown=\(out?.unknown ?? -1, privacy: .public) \
                remaining=\(out?.remaining ?? -1, privacy: .public) aborted=\(out?.abortedReason ?? "-", privacy: .public)
                """)
            if let out, out.accepted > 0, direction == .lastfmToListenBrainz {
                ListenBrainzStatsService.shared.refreshBaseline(force: true)
                ListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)
            }
        }
    }

    // MARK: 自动同步

    /// 「自动同步」那一行此刻的样子(Core `ListenSyncRules.autoState`)。换上假 Last.fm 时不看 App 记的只读结论。
    func autoState(lastfmReadsBlocked: Bool) -> ListenSyncAutoState {
        ListenSyncRules.autoState(direction: direction, enabledSince: FeatureSettingsStore.shared.listenSyncAutoSince(direction),
                                  run: autoRun, lastfmReadsBlocked: lastfmReadsBlocked && Self.debugLastfm == nil)
    }

    var autoEnabled: Bool { FeatureSettingsStore.shared.listenSyncAutoSince(direction) > 0 }

    /// App 记的只读结论:能用的 Last.fm key 读接口都被拒(要 Pro)。同那一行(`ListenSyncRow`)的判法。
    static var lastfmReadsBlocked: Bool {
        let config = ConfigStore.shared
        let own = config.lastfmScrobbleAPIKey.isEmpty ? config.lastfmAPIKey : config.lastfmScrobbleAPIKey
        return LastfmMirrorStatusWatcher.shared.readBlock(ownKey: own).blocked
    }

    /// Last.fm → ListenBrainz 自动同步此刻停下来的原因,侧栏「关联平台」ListenBrainz 那一格用。
    static var lastfmToListenBrainzAutoProblem: ListenSyncAutoProblem? {
        lastfmToListenBrainz.autoState(lastfmReadsBlocked: lastfmReadsBlocked).problem
    }

    /// 拨「自动同步」开关:往 Last.fm 打开先弹确认框,别的直接改。
    func requestAuto(_ on: Bool) {
        if ListenSyncRules.autoNeedsConfirmation(direction, turningOn: on && !autoEnabled) {
            autoConfirmPresented = true
        } else {
            applyAuto(on)
        }
    }

    /// 真改开关(确认框里点了「开启」,或不用确认的)。打开后马上看一次到没到点。
    func applyAuto(_ on: Bool) {
        autoConfirmPresented = false
        Task { @MainActor in
            guard await FeatureSettingsStore.shared.setListenSyncAuto(direction, on: on) else { return }
            logger.notice("listen sync auto dir=\(self.direction.rawValue, privacy: .public) on=\(on, privacy: .public)")
            if on { Self.checkAuto() }
        }
    }

    /// `debug/listen-sync?action=auto-interval` 调的间隔(秒),nil = 一小时。两个方向共用,只在内存里。
    private(set) static var debugAutoInterval: TimeInterval?
    private static var autoTimer: Timer?
    /// 平时多久看一次到没到点。
    static let autoCheckEvery: TimeInterval = 300

    static var autoInterval: TimeInterval { debugAutoInterval ?? ListenSyncRules.autoInterval }

    /// App 启动时调一次:之后每隔 `autoCheckEvery`(间隔调短时更勤)看一次两个方向。
    static func startAutoScheduler() {
        guard autoTimer == nil else { return }
        scheduleAutoTimer()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            checkAuto()
        }
    }

    private static func scheduleAutoTimer() {
        autoTimer?.invalidate()
        let every = min(autoCheckEvery, max(autoInterval / 2, 15))
        let timer = Timer(timeInterval: every, repeats: true) { _ in
            Task { @MainActor in ListenSyncService.checkAuto() }
        }
        timer.tolerance = every / 5
        RunLoop.main.add(timer, forMode: .common)
        autoTimer = timer
    }

    /// 读一次台账,更新两个方向的 `autoRun`;开着、到点、没在跑的起一轮。只换了一个假服务器时不跑(另一边会写到真账号上)。
    static func checkAuto() {
        let debug = usingDebugServers
        let url = ledgerURL(debug: debug)
        Task { @MainActor in
            let summary = await Task.detached(priority: .utility) { ListenSyncLedgerSummary.decode(FileIO.read(url)) }.value
            for service in [lastfmToListenBrainz, listenBrainzToLastfm] {
                service.applyLedger(summary, now: Date())
            }
        }
    }

    private func applyLedger(_ summary: ListenSyncLedgerSummary, now: Date) {
        let run = summary.auto[direction.rawValue]
        if run != autoRun { autoRun = run }
        let since = FeatureSettingsStore.shared.listenSyncAutoSince(direction)
        guard since > 0, !running, !autoRunning, Self.debugServersConsistent,
              ListenSyncRules.autoDue(enabledSince: since, lastAttempt: summary.lastAttempt(direction), now: now,
                                      interval: Self.autoInterval) else { return }
        runAuto(since: since)
    }

    private func runAuto(since: Int64) {
        autoRunning = true
        let debug = Self.usingDebugServers
        Task { @MainActor in
            let out = await run(dryRun: false, list: false, autoSince: since)
            autoRunning = false
            let url = Self.ledgerURL(debug: debug)
            let summary = await Task.detached(priority: .utility) { ListenSyncLedgerSummary.decode(FileIO.read(url)) }.value
            autoRun = summary.auto[direction.rawValue]
            logger.notice("""
                listen sync auto finished dir=\(self.direction.rawValue, privacy: .public) skipped=\(out?.skipped ?? false, privacy: .public) \
                blocked=\(out?.blocked ?? "-", privacy: .public) accepted=\(out?.accepted ?? -1, privacy: .public) \
                aborted=\(out?.abortedReason ?? "-", privacy: .public)
                """)
            guard let out, !out.skipped else { return }
            countedAt = nil
            if ListenSyncRules.recountAfterAuto(rowCounted: pending != nil, rowBlocked: pending?.blocked,
                                                autoAccepted: out.accepted, autoBlocked: out.blocked) {
                refreshPending()
            }
            if out.accepted > 0, direction == .lastfmToListenBrainz {
                ListenBrainzStatsService.shared.refreshBaseline(force: true)
                ListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)
            }
        }
    }

    func dismissLastRun() {
        lastRun = nil
        runFailed = false
    }

    /// `debug/listen-sync`:真同步只在两个假服务器都换上时认。
    func debug(_ action: ListenSyncDebugAction) {
        switch action {
        case .count: refreshPending()
        case let .list(on): listPresented = on
        case let .select(source, on): setSource(source, on: on)
        case .sync, .confirm(true):
            guard Self.usingDebugServers else {
                logger.notice("debug listen sync refused: no debug servers dir=\(self.direction.rawValue, privacy: .public)")
                return
            }
            if action == .sync { requestSync() } else { startSync() }
        case .confirm(false): confirmPresented = false
        case let .auto(on):
            guard !on || Self.usingDebugServers else {
                logger.notice("debug listen sync auto refused: no debug servers dir=\(self.direction.rawValue, privacy: .public)")
                return
            }
            requestAuto(on)
        case let .confirmAuto(on):
            guard on else {
                autoConfirmPresented = false
                return
            }
            guard Self.usingDebugServers else {
                logger.notice("debug listen sync auto refused: no debug servers dir=\(self.direction.rawValue, privacy: .public)")
                return
            }
            applyAuto(true)
        case let .autoInterval(secs):
            Self.debugAutoInterval = secs.map(TimeInterval.init)
            if Self.autoTimer != nil { Self.scheduleAutoTimer() }
        case .autoCheck: Self.checkAuto()
        }
    }

    /// `debug/lastfm-server?root=…&user=…` / `off=1`。换了就让两个方向下次打开时重数。
    static func setDebugLastfm(_ server: LastfmDebugServer?) {
        debugLastfm = server
        for service in [lastfmToListenBrainz, listenBrainzToLastfm] {
            service.countedAt = nil
            service.pending = nil
            service.lastRun = nil
            service.runFailed = false
        }
    }

    /// 两个假服务器都换上了。
    static var usingDebugServers: Bool {
        debugLastfm != nil && ListenBrainzStatsService.shared.debugServer != nil
    }

    /// 要么都换了、要么都没换。
    static var debugServersConsistent: Bool {
        (debugLastfm != nil) == (ListenBrainzStatsService.shared.debugServer != nil)
    }

    private func finishBusy() {
        busy = false
        if refreshQueued {
            refreshQueued = false
            refreshPending()
        }
    }

    private func run(dryRun: Bool, list: Bool, autoSince: Int64? = nil, listChild: ChildPID? = nil) async -> Outcome? {
        let path = LyrimusePaths.bundledEnginePath
        var args = [Self.subcommand, "-dir", direction.rawValue]
        if dryRun { args.append("-dry-run") }
        if dryRun, list { args.append("-list") }
        if let autoSince {
            args += ["-auto", "-since", String(autoSince)]
            if let interval = Self.debugAutoInterval { args += ["-interval", String(Int(interval))] }
        }
        if direction == .listenBrainzToLastfm, !selectedSources.isEmpty {
            args += ["-sources", selectedSources.sorted().joined(separator: ",")]
        }
        var env = LyrimusePaths.engineProcessEnvironment()
        if let lb = ListenBrainzStatsService.shared.debugServer {
            args += ["-api-root", lb.root, "-user", lb.user]
            env["LISTENBRAINZ_TOKEN"] = lb.token
        }
        if let lfm = Self.debugLastfm {
            args += ["-lastfm-root", lfm.root, "-lastfm-user", lfm.user]
        }
        let dir = direction.rawValue
        return await Task.detached(priority: .userInitiated) { () -> Outcome? in
            // 空跑要读两边(ListenBrainz 一页 1000、Last.fm 一页 200);真跑往 Last.fm 每批 50 条、隔 2 秒,几百条也要几分钟。
            let timeout: TimeInterval = dryRun ? 120 : 20 * 60
            let result = ProcessRunner.run(path, args, timeout: timeout, environment: env, captureStderr: true,
                                           onLaunch: { listChild?.set($0) })
            listChild?.set(nil)
            guard let result else {
                logger.error("listen sync spawn failed: \(path, privacy: .public)")
                return nil
            }
            guard result.succeeded else {
                logger.error("listen sync exited \(result.status, privacy: .public) timedOut=\(result.timedOut, privacy: .public) dir=\(dir, privacy: .public): \(result.stderrText, privacy: .public)")
                return nil
            }
            do {
                return try JSONDecoder().decode(Outcome.self, from: result.stdout)
            } catch {
                logger.error("listen sync decode failed dir=\(dir, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }.value
    }
}
