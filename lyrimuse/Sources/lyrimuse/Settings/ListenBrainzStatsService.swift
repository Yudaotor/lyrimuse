import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-stats")

/// ListenBrainz 请求发往哪里、以谁的身份:配置里的 `api_root`、已保存的用户名和令牌;`debug/listenbrainz-server` 可以换成本机假服务器
/// (`isDebugServer`,这时不落盘、写请求照发)。
struct ListenBrainzEndpoint: Equatable, Sendable {
    let root: String
    let user: String
    let token: String
    let isDebugServer: Bool
}

/// ListenBrainz 的收听统计(只读):统计卡三个数(今天、近 7 天、累计)、最近收听(翻页、封面、正在播放)。连着 ListenBrainz 时
/// 设置 ListenBrainz 页的「统计」段读它,「统计来源」落到 ListenBrainz 时共用展示面也读它(`ListeningStatsHub`)。
///
/// - 请求:`listen-count` 给累计;`listens?min_ts=<6 天前零点>` 数今天和近 7 天(一次 1000 条,不够就往后翻,最多 5 页,
///   再多写成「N+」);`listens?count=20[&max_ts=]` 是最近收听的一页;`playing-now`。都不带令牌,走配置里的 `api_root`。
/// - 节流:同一账号 60 秒内不重拉(`force` 除外);所有请求经 `ListenBrainzRateLimiter`,停着超过 20 秒的这一轮就不等了,报限速。
/// - 缓存:第一页和三个数落盘(SWR:启动先画旧的,刷新到了再换),换账号整份丢掉。
/// - 封面:Cover Art Archive(`mbid_mapping.caa_release_mbid`),没映射上的查本机缓存。
/// - 删除一条收听(最近记录右键):带令牌 `POST /1/delete-listen`,成功后本机汇总减掉、列表去掉这一行。
/// 见 12 章决策 126、135。
@MainActor
final class ListenBrainzStatsService: ObservableObject {
    static let shared = ListenBrainzStatsService()

    nonisolated static let recentPageSize = 20
    /// 同一账号两次基线刷新的最短间隔。
    static let baselineTTL: TimeInterval = 60
    /// 限速时一个请求最多等这么久,再久这一轮就报限速。
    nonisolated static let maxRateWait: TimeInterval = 20

    @Published private(set) var overview: ListeningOverview?
    @Published private(set) var weekIsLowerBound = false
    @Published private(set) var recent: [ListeningRecentTrack] = [] {
        didSet { refreshAppLinks() }
    }
    /// `playing-now` 报的正在播放那一首(可能是别的设备在放);没有时 nil。
    @Published private(set) var nowPlaying: ListeningRecentTrack? {
        didSet { refreshAppLinks() }
    }
    /// 第一页最新那条收听就是本机这一次(长歌放到一半已经交了)时它的 id:列表不另显示这一行,由「正在播放」那一行代表
    /// (`RecentLivePlay.absorbs`)。「正在播放」那一行自己算好写回来,同 Last.fm 的 `liveAbsorbedRecentID`。
    @Published var liveAbsorbedRecentID: String?
    /// 榜单每一行、最近记录每一行、「正在播放」那一行能直接进 App 打开的目标(右键菜单),键见 `ChartAppLinksResolver.key`。
    @Published private(set) var appLinks: [String: ChartAppLinks] = [:]
    private var appLinksInputs: ChartAppLinksResolver.Inputs?
    /// 「统计」「榜单」段此刻在不在屏上(挂着、且设置窗口看得见)。不在时不算:建链接索引要几百毫秒主线程。
    private var appLinksOnScreen = false
    /// 正挂在看得见的窗口里、要右键链接的地方;一处都没有时 `appLinksOnScreen` 为 false。
    private var appLinksSurfaces: Set<AppLinksSurface> = []

    /// 要右键链接的地方:「统计」段的最近记录、「榜单」段的榜单卡。各自登记,切段时谁先出现、谁先消失都不影响。
    enum AppLinksSurface { case recent, chart }
    /// 等着确认删除的那一行(确认框跟着它弹)。
    @Published var pendingDelete: ListeningRecentTrack?
    /// 上一次删除没成,弹提示。
    @Published var deleteFailed = false
    /// 删除请求在路上。
    @Published private(set) var deleting = false
    /// 最近一次删除的结果(`debug/state` 用)。
    private var lastDelete: [String: Any]?
    @Published private(set) var recentPage = 1
    @Published private(set) var recentTotalPages = 1
    @Published private(set) var recentPaging = false
    /// 最近一次刷新成功的时刻。启动时从快照恢复(老快照按落盘时刻)。
    @Published private(set) var recentUpdatedAt: Date?
    /// 上一轮刷新有请求没成(连不上、出错、限速)。手上的数据照留。
    @Published private(set) var baselineFailed = false
    /// 被限速停着时到什么时候;没停着 nil。
    @Published private(set) var rateLimitedUntil: Date?
    /// 有一轮刷新在跑。
    @Published private(set) var refreshing = false
    /// `debug/listenbrainz-stats` 盖着的状态;nil = 照真的。
    @Published private(set) var debugPreview: ListenBrainzStatsPreview?

    let limiter = ListenBrainzRateLimiter()
    /// 收听历史汇总(「第 N 次听」、热力图、走势图)。
    private(set) lazy var history = ListenBrainzHistorySync(owner: self)
    /// 榜单、歌手地区、那年今日、热力图点开那一天。
    private(set) lazy var chartsModel = ListenBrainzChartsModel(owner: self)
    /// 「第 N 次听」:正在放的这一首在 ListenBrainz 上第几次(汇总还没建成时 nil)。
    @Published private(set) var nowPlayingCount: Int?
    /// 正在放的这一首最早 / 最近一次收听(歌词窗口「显示简介」的收听档案)。
    @Published private(set) var nowPlayingSpan: (first: Date?, last: Date?)?
    /// `debug/listenbrainz-server` 换上的本机假服务器;nil = 照配置。
    @Published private(set) var debugServer: ListenBrainzEndpoint?
    private var nowPlayingKey: (artist: String, title: String)?
    /// 这一轮会话里取到过的最近记录各页:翻回去直接显示、过期背后重取;「第 N 次」在第 2 页起要减掉前几页里更新的同曲收听。
    private var pages = ListenBrainzReadAPI.RecentPages()
    private var pageRows: [Int: [ListeningRecentTrack]] { pages.rows }
    /// 每次落页加一:晚到的翻页、重取回包只进缓存,不盖掉用户已经翻到的那一页。
    private var pageGeneration = 0
    /// 正在后台预读、重取的页码,防同一页连发。
    private var pageRefreshing: Set<Int> = []
    /// 挂着的「最近收听」面板(歌词窗口、菜单栏等共用展示面)。
    private var recentPanels: Set<UUID> = []
    /// 最近一次共用展示面露出(`surfaceAppeared`);菜单栏格子、歌词窗口欢迎态只在露出时报一次,按租期算还在看。
    private var lastSurfaceAppearedAt: Date?
    private var lastListenSubmittedAt: Int64?
    private var submitNudgeTask: Task<Void, Never>?
    private var watcherSub: AnyCancellable?
    private var historySub: AnyCancellable?
    private var chartsSub: AnyCancellable?
    private var aliasSub: AnyCancellable?
    private var cursor = ListenBrainzReadAPI.RecentCursor(pageSize: ListenBrainzStatsService.recentPageSize)
    private var lastTotal: Int?
    private var lastBaselineAt: Date?
    private var baselineTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    /// 这份数据属于哪个账号;换账号时加一,晚到的结果按它丢掉。
    private(set) var accountEpoch = 0
    private var loadedUser: String?
    private var configSub: AnyCancellable?
    private var snapshotSaveTask: Task<Void, Never>?

    private static let snapshotURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-stats-cache.json")

    private init() {
        historySub = history.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        chartsSub = chartsModel.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        syncAccount()
        configSub = ConfigStore.shared.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncAccount() }
        watcherSub = ListenBrainzSubmitStatusWatcher.shared.$receipts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] receipts in self?.receiptsChanged(receipts) }
        aliasSub = LastfmStatsService.shared.$localAliasRevision
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.history.aliasTablesChanged()
                self?.chartsModel.aliasTablesChanged()
            }
    }

    /// 请求发往哪里:本机假服务器,或配置里的 `api_root` + 已保存的用户名和令牌(两样都在才算连着,同听歌报告、
    /// `ConfigStore.isListenBrainzReadable`)。
    var endpoint: ListenBrainzEndpoint? {
        if let debugServer { return debugServer }
        let config = ConfigStore.shared
        guard config.isListenBrainzReadable else { return nil }
        let name = config.savedListenBrainzUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return ListenBrainzEndpoint(root: ListenBrainzReadAPI.root(config.listenBrainzAPIRoot), user: name,
                                    token: config.savedListenBrainzToken, isDebugServer: false)
    }

    /// 读统计用的账号。
    var user: String? { endpoint?.user }

    var isConnected: Bool { endpoint != nil }

    /// 缓存、汇总、断点落不落盘:连着本机假服务器时不落(别盖掉真账号那份)。
    var persists: Bool { debugServer == nil }

    private var root: String { endpoint?.root ?? ListenBrainzReadAPI.defaultRoot }

    /// 本机验证时挡住对真账号的写(建导出、写喜欢、App 自己发的 playing_now):`debug:deepLinks` 开着、且
    /// `debug:listenBrainzWriteHold` 为真时不发;本机假服务器照发。
    static let writeHoldKey = "debug:listenBrainzWriteHold"

    func allowsWrites(to ep: ListenBrainzEndpoint) -> Bool {
        if ep.isDebugServer { return true }
        let d = UserDefaults.standard
        return !(d.bool(forKey: DebugDeepLinks.enabledKey) && d.bool(forKey: Self.writeHoldKey))
    }

    /// 账号变了(连上、断开、换人、换上假服务器):清空、换上新账号的快照。
    private func syncAccount() {
        let next = endpoint.map { ($0.isDebugServer ? ListenBrainzHistory.debugAccountPrefix : "") + $0.user.lowercased() }
        guard next != loadedUser else { return }
        loadedUser = next
        accountEpoch += 1
        baselineTask?.cancel()
        baselineTask = nil
        pageTask?.cancel()
        pageTask = nil
        overview = nil
        weekIsLowerBound = false
        recent = []
        nowPlaying = nil
        recentPage = 1
        recentTotalPages = 1
        recentPaging = false
        recentUpdatedAt = nil
        baselineFailed = false
        rateLimitedUntil = nil
        refreshing = false
        cursor.reset()
        wallChain = nil
        wallTask?.cancel()
        wallTask = nil
        wallLoading = false
        lastTotal = nil
        lastBaselineAt = nil
        pages.reset()
        pageGeneration += 1
        pageRefreshing = []
        nowPlayingCount = nil
        nowPlayingSpan = nil
        history.accountChanged(user: next)
        chartsModel.accountChanged(user: next)
        guard let next, persists else { return }
        let epoch = accountEpoch
        let url = Self.snapshotURL
        Task.detached(priority: .utility) { [weak self] in
            let snap = FileIO.read(url).flatMap { FileIO.decodeJSON(Snapshot.self, from: $0, source: url) }
            await self?.applySnapshot(snap, user: next, epoch: epoch)
        }
    }

    // MARK: - 快照

    private struct Snapshot: Codable {
        let user: String
        let overview: ListeningOverview?
        let weekIsLowerBound: Bool?
        let recent: [ListeningRecentTrack]
        let total: Int?
        let savedAt: Date
        /// 这份数据最近一次刷新成功的时刻。老缓存没有,按 `savedAt` 算(那时每次刷新完两秒内落盘)。
        var updatedAt: Date?
    }

    private func applySnapshot(_ snap: Snapshot?, user: String, epoch: Int) {
        guard epoch == accountEpoch, let snap, snap.user == user else { return }
        // 刷新已经先到:快照只是首屏的底,不拿更旧的去盖。
        guard overview == nil, recent.isEmpty, recentUpdatedAt == nil, debugPreview == nil else { return }
        overview = snap.overview
        weekIsLowerBound = snap.weekIsLowerBound ?? false
        recent = snap.recent
        lastTotal = snap.total
        cursor.record(page: 1, listens: snap.recent.map {
            ListenBrainzReadAPI.Listen(listenedAt: $0.date.map { Int64($0.timeIntervalSince1970) }, title: $0.title, artist: $0.artist)
        })
        recentTotalPages = cursor.totalPages(total: snap.total)
        // 卡头直接是「N 分钟前更新」;基线照 TTL 从这一刻算(见 12 章决策 185)。
        let updated = snap.updatedAt ?? snap.savedAt
        recentUpdatedAt = updated
        lastBaselineAt = updated
        ImageMemoryCache.shared.prewarm(snap.recent.compactMap(\.imageURL))
    }

    private func scheduleSnapshotSave() {
        guard persists, let user = loadedUser, recentPage == 1, debugPreview == nil else { return }
        let snap = Snapshot(user: user, overview: overview, weekIsLowerBound: weekIsLowerBound, recent: recent,
                            total: lastTotal, savedAt: Date(), updatedAt: recentUpdatedAt)
        snapshotSaveTask?.cancel()
        let url = Self.snapshotURL
        snapshotSaveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let data = try? JSONEncoder().encode(snap) else { return }
            _ = FileIO.write(data, to: url)
        }
    }

    // MARK: - 刷新

    func refreshBaseline(force: Bool = false) {
        guard debugPreview == nil, let user, baselineTask == nil else { return }
        if !force, let last = lastBaselineAt, Date().timeIntervalSince(last) < Self.baselineTTL { return }
        lastBaselineAt = Date()
        let epoch = accountEpoch
        let page = recentPage
        let generation = pageGeneration
        refreshing = true
        baselineTask = Task { [weak self] in
            await self?.runBaseline(user: user, page: page, epoch: epoch, generation: generation)
        }
    }

    func refreshBaselineAndWait(force: Bool = true) async {
        refreshBaseline(force: force)
        await baselineTask?.value
    }

    enum FetchError: Error {
        case rateLimited
        case http(Int)
        case transport
        case unreadable
    }

    /// 发一个请求(经限速闸,记请求审计),交回状态码和回包;429 算限速。所有到 ListenBrainz 的请求(读统计、收听历史、喜欢、
    /// 校验令牌)都走这里。
    nonisolated static func send(_ request: URLRequest?, operation: String, limiter: ListenBrainzRateLimiter,
                                 priority: ListenBrainzRateLimiter.Priority = .foreground) async -> Result<(status: Int, data: Data), FetchError> {
        guard let request, let url = request.url else { return .failure(.unreadable) }
        guard await limiter.acquire(maxWait: maxRateWait, priority: priority) else { return .failure(await limiter.isUnreachable() ? .transport : .rateLimited) }
        let host = url.host ?? "api.listenbrainz.org"
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode
            NetworkAuditLog.record(service: "listenbrainz", operation: operation, host: host, statusCode: status,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            await limiter.note(status: status, headers: ListenBrainzReadAPI.RateHeaders.parse(http?.allHeaderFields ?? [:]))
            if status == 429 { return .failure(.rateLimited) }
            guard let status else { return .failure(.transport) }
            return .success((status, data))
        } catch {
            NetworkAuditLog.record(service: "listenbrainz", operation: operation, host: host, statusCode: nil,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            await noteTransportFailure(error, limiter: limiter)
            return .failure(.transport)
        }
    }

    /// 连不上时记进限速闸;连续几次后整条队列开始退避,记一行日志。
    private nonisolated static func noteTransportFailure(_ error: Error, limiter: ListenBrainzRateLimiter) async {
        guard let seconds = await limiter.noteFailure(error) else { return }
        logger.notice("listenbrainz unreachable (repeated \(error.localizedDescription, privacy: .public)), pausing requests for \(Int(seconds), privacy: .public)s")
    }

    /// 发一个不带令牌的 GET,2xx 才在后台解析。
    nonisolated static func fetch<T: Sendable>(_ url: URL?, operation: String, limiter: ListenBrainzRateLimiter,
                                               priority: ListenBrainzRateLimiter.Priority = .foreground,
                                               parse: @escaping @Sendable (Data) -> T?) async -> Result<T, FetchError> {
        guard let url else { return .failure(.unreadable) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        switch await send(request, operation: operation, limiter: limiter, priority: priority) {
        case .failure(let e): return .failure(e)
        case .success(let r):
            guard (200..<300).contains(r.status) else { return .failure(.http(r.status)) }
            guard let value = parse(r.data) else { return .failure(.unreadable) }
            return .success(value)
        }
    }

    /// 下载到临时文件(导出包),2xx 才交回文件。调用方用完删掉。
    nonisolated static func download(_ request: URLRequest?, operation: String, limiter: ListenBrainzRateLimiter,
                                     priority: ListenBrainzRateLimiter.Priority = .foreground) async -> Result<URL, FetchError> {
        guard var request, let url = request.url else { return .failure(.unreadable) }
        guard await limiter.acquire(maxWait: maxRateWait, priority: priority) else { return .failure(await limiter.isUnreachable() ? .transport : .rateLimited) }
        request.timeoutInterval = 120
        let host = url.host ?? "api.listenbrainz.org"
        let start = Date()
        do {
            let (file, response) = try await URLSession.shared.download(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode
            NetworkAuditLog.record(service: "listenbrainz", operation: operation, host: host, statusCode: status,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            await limiter.note(status: status, headers: ListenBrainzReadAPI.RateHeaders.parse(http?.allHeaderFields ?? [:]))
            guard let status, (200..<300).contains(status) else {
                FileIO.remove(file)
                return .failure(status == 429 ? .rateLimited : .http(status ?? -1))
            }
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-lb-export-\(UUID().uuidString).zip")
            guard FileIO.move(file, to: kept) else { return .failure(.unreadable) }
            return .success(kept)
        } catch {
            NetworkAuditLog.record(service: "listenbrainz", operation: operation, host: host, statusCode: nil,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            await noteTransportFailure(error, limiter: limiter)
            return .failure(.transport)
        }
    }

    private struct BaselineResult {
        var total: Int?
        var window: ListenBrainzReadAPI.WindowCount?
        var page: [ListenBrainzReadAPI.Listen]?
        var playing: ListenBrainzReadAPI.Listen??
        /// 「今天」「近 7 天」取本机日桶(三请求基线)。
        var fromHistory = false
        var failed = false
        var rateLimited = false

        mutating func note<T>(_ r: Result<T, FetchError>) -> T? {
            switch r {
            case .success(let v): return v
            case .failure(let e):
                failed = true
                if case .rateLimited = e { rateLimited = true }
                return nil
            }
        }
    }

    private func runBaseline(user: String, page: Int, epoch: Int, generation: Int) async {
        let root = self.root
        let limiter = self.limiter
        let tailSince = Int64(Date().timeIntervalSince1970 - ListenBrainzHistorySync.baselineTailReuse)
        var r = BaselineResult()
        r.total = r.note(await Self.fetch(ListenBrainzReadAPI.listenCountURL(root: root, user: user), operation: "listen-count",
                                          limiter: limiter, parse: { ListenBrainzReadAPI.parseListenCount($0) }))
        let query = cursor.query(for: page)
        // 收听历史建好时:今天、近 7 天取本机日桶,第 1 页取尾段最新一页,一轮只剩 listen-count、尾段、playing-now。见 12 章决策 185。
        if ListenBrainzReadAPI.leanBaseline(historyReady: history.ready, fullSyncing: history.fullSyncing, rebuilding: history.rebuilding),
           let tail = await history.tailForBaseline(since: tailSince) {
            r.fromHistory = true
            if query == .newest {
                r.page = ListenBrainzReadAPI.firstPage(fromTail: tail, historyCount: history.listenCount, pageSize: Self.recentPageSize)
            }
        } else {
            let starts = ListenBrainzReadAPI.windowStarts(now: Date(), calendar: .current)
            var tally = ListenBrainzReadAPI.WindowTally(todayStart: starts.today, weekStart: starts.week)
            tally.skip = history.deletedIDs
            var minTs: Int64? = tally.firstMinTs
            var windowOK = true
            while let m = minTs, !Task.isCancelled {
                let url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: ListenBrainzReadAPI.maxCount, minTs: m)
                guard let listens = r.note(await Self.fetch(url, operation: "listens-window", limiter: limiter,
                                                            parse: { ListenBrainzReadAPI.parseListens($0) })) else {
                    windowOK = false
                    break
                }
                minTs = tally.add(listens.listens, requested: ListenBrainzReadAPI.maxCount)
            }
            if windowOK { r.window = tally.result }
        }
        let pageURL: URL?
        switch query {
        case .newest, .unknown:
            pageURL = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize)
        case .before(let ts):
            pageURL = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize, maxTs: ts)
        }
        let fetchedPage = query == .unknown ? 1 : page
        if r.page == nil {
            r.page = r.note(await Self.fetch(pageURL, operation: "listens", limiter: limiter,
                                             parse: { ListenBrainzReadAPI.parseListens($0) }))?.listens
        }
        r.playing = r.note(await Self.fetch(ListenBrainzReadAPI.playingNowURL(root: root, user: user), operation: "playing-now",
                                            limiter: limiter, parse: { ListenBrainzReadAPI.parsePlayingNow($0) }))
        let cooldown = await limiter.cooldownUntil()
        baselineTask = nil
        guard epoch == accountEpoch, !Task.isCancelled, debugPreview == nil else {
            refreshing = false
            return
        }
        apply(r, page: fetchedPage, cooldown: cooldown, current: generation == pageGeneration)
    }

    /// `current`:这一轮开跑后用户没翻过页;翻过时取回的那页只进游标和缓存,不把列表和页码拉回去。
    private func apply(_ r: BaselineResult, page: Int, cooldown: Date?, current: Bool = true) {
        refreshing = false
        // 服务端整点才真删:`listen-count` 里还算着本机刚删的那几条,累计先扣掉,不然刚减下去的数下一轮又跳回来。
        let serverTotal = r.total.map { max(0, $0 - history.heldDeleteCount) }
        if let total = serverTotal { lastTotal = total }
        if let w = r.window {
            let total = serverTotal ?? overview?.total ?? lastTotal ?? w.week
            overview = ListeningOverview(total: total, today: w.today, week: w.week)
            weekIsLowerBound = w.atLeast
        } else if r.fromHistory {
            let c = historyWindowCounts()
            overview = ListeningOverview(total: serverTotal ?? overview?.total ?? lastTotal ?? c.week, today: c.today, week: c.week)
            weekIsLowerBound = false
        } else if let total = serverTotal, let o = overview {
            overview = ListeningOverview(total: total, today: o.today, week: o.week)
        }
        if let listens = r.page {
            cursor.record(page: page, listens: listens)
            let rows = visibleRows(listens)
            pages.store(page: page, rows: rows, at: Date())
            if current {
                recent = rows
                recentPage = page
            } else if page == recentPage, pageTask == nil {
                // 取的时候翻走又翻回了这一页(代次变了),回来的就是眼前这一页,照样换上,不然一直显示缓存里的旧行。
                recent = rows
            }
        }
        recentTotalPages = cursor.totalPages(total: lastTotal)
        if let playing = r.playing { nowPlaying = playing.map { ListenBrainzReadAPI.track($0, dup: 0) } }
        baselineFailed = r.failed
        rateLimitedUntil = r.rateLimited ? (cooldown ?? Date().addingTimeInterval(Self.maxRateWait)) : nil
        if !r.failed { recentUpdatedAt = Date() }
        if r.failed {
            logger.notice("listenbrainz: stats refresh incomplete rateLimited=\(r.rateLimited, privacy: .public)")
        }
        reconcileTotal()
        scheduleSnapshotSave()
        recomputeNowPlaying()
        // 连着就要有收听历史:没建过的从这里起首次全量,建过的跟着重数尾段;服务端原始 listen-count 拿去看要不要后台重建。
        if let total = r.total { history.observeServerCount(total) }
        if history.ready { history.refreshTail(force: false) } else { history.ensureSynced(force: false) }
    }

    /// 本机日桶里的今天、近 7 天(自然日对齐,跟 `lastSevenDaysCount` 同源)。
    private func historyWindowCounts(now: Date = Date()) -> (today: Int, week: Int) {
        let counts = history.dailyCounts
        let week = IdleListeningStats.lastSevenDays(dailyCounts: counts, today: now, dayKey: { LastfmStatsService.dayKey($0) })
        return (counts[LastfmStatsService.dayKey(now)] ?? 0, week)
    }

    /// 汇总换版后,三请求基线口径下的今天、近 7 天跟着本机日桶走(没人看时只刷尾段,数也是新的)。
    private func applyHistoryCounts() {
        guard let o = overview, debugPreview == nil,
              ListenBrainzReadAPI.leanBaseline(historyReady: history.ready, fullSyncing: history.fullSyncing, rebuilding: history.rebuilding)
        else { return }
        let c = historyWindowCounts()
        guard c.today != o.today || c.week != o.week || weekIsLowerBound else { return }
        overview = ListeningOverview(total: o.total, today: c.today, week: c.week)
        weekIsLowerBound = false
        scheduleSnapshotSave()
    }

    /// 一页收听里去掉本机已删、服务端还没删的。
    private func visibleRows(_ listens: [ListenBrainzReadAPI.Listen]) -> [ListeningRecentTrack] {
        ListenBrainzReadAPI.recentTracks(listens).filter { !history.isDeleted(id: Self.deleteIdentity($0)) }
    }

    static func deleteIdentity(_ row: ListeningRecentTrack) -> String {
        ListenBrainzHistory.identity(ts: Int64(row.date?.timeIntervalSince1970 ?? 0), msid: row.recordingMSID,
                                     artist: row.artist, title: row.title)
    }

    /// `listen-count` 不是实时的(实测比 `listens` 能翻到的少两百多条):收听历史汇总建成后,累计取两者大的那个。
    private func reconcileTotal() {
        guard history.ready, let o = overview else { return }
        let total = ListenBrainzHistory.reconciledTotal(listenCount: o.total, historyCount: history.listenCount)
        guard total != o.total else { return }
        overview = ListeningOverview(total: total, today: o.today, week: o.week)
        lastTotal = total
        recentTotalPages = cursor.totalPages(total: total)
    }

    // MARK: - 唱片墙

    /// 唱片墙接在第 1 页后面取的收听,什么时候接得上见 `ListeningWallChain`。
    private var wallChain: ListeningWallChain?
    private var wallTask: Task<Void, Never>?
    @Published private(set) var wallLoading = false

    /// 第 1 页(带时刻的)和它最旧那条的时刻。
    private var wallHead: (rows: [ListeningRecentTrack], oldest: Int64?) {
        let head = (pages.rows[1] ?? (recentPage == 1 ? recent : [])).filter { $0.date != nil }
        return (head, head.last?.date.map { Int64($0.timeIntervalSince1970) })
    }

    /// 唱片墙手上的收听:第 1 页 + 接得上的那串(去掉本机删过的)。盖着调试状态时只有眼前这页。见 07 章决策 234。
    var wallRows: ListeningWallRows {
        guard debugPreview == nil else { return ListeningWallRows(rows: recent.filter { $0.date != nil }, exhausted: true) }
        let head = wallHead
        guard let oldest = head.oldest else { return ListeningWallRows(rows: [], exhausted: wallChain?.exhausted ?? false) }
        guard let chain = wallChain, chain.continues(headOldest: oldest) else { return ListeningWallRows(rows: head.rows, exhausted: false) }
        let tail = chain.tail(below: oldest).filter { !history.isDeleted(id: Self.deleteIdentity($0)) }
        return ListeningWallRows(rows: head.rows + tail, exhausted: chain.exhausted)
    }

    /// 唱片墙一次至少补这么多条:一个请求取 20 条和取 100 条一样贵,按估算的差额取会一趟趟来回。
    static let wallBatchMin = 100

    /// 唱片墙要到 `count` 条:从手上最旧那条往前取一批(`listens?count=&max_ts=`,一次 100~1000 条,一个请求)。
    func extendWallRows(to count: Int) {
        guard debugPreview == nil, wallTask == nil, let user else { return }
        let head = wallHead
        guard let oldest = head.oldest else { return }
        let have = wallRows
        guard !have.exhausted, have.rows.count < count else { return }
        if wallChain?.continues(headOldest: oldest) != true { wallChain = ListeningWallChain(head: head.rows) }
        guard let start = wallChain, let maxTs = start.oldest else { return }
        let want = min(ListenBrainzReadAPI.maxCount, max(Self.wallBatchMin, count - have.rows.count))
        let url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: want, maxTs: maxTs)
        let epoch = accountEpoch
        wallLoading = true
        wallTask = Task { [weak self] in
            guard let self else { return }
            let result = await Self.fetch(url, operation: "listens-wall", limiter: self.limiter, priority: .foreground,
                                          parse: { ListenBrainzReadAPI.parseListens($0) })
            defer {
                self.wallTask = nil
                self.wallLoading = false
            }
            guard epoch == self.accountEpoch, self.debugPreview == nil, case .success(let p) = result,
                  var chain = self.wallChain, chain.newest == start.newest, chain.oldest == maxTs else { return }
            chain.append(self.visibleRows(p.listens), exhausted: p.listens.count < want)
            self.wallChain = chain
        }
    }

    /// 翻到第 `page` 页。这一轮取到过的页直接显示,过了 `RecentPages.ttl` 背后重取;落页后预读下一页。
    /// 前一页没取过(输页码跳页)时按本机收听历史估这一页的 `max_ts`,历史没齐就翻到能直接翻到的最远一页。见 12 章决策 137、185。
    func goToPage(_ page: Int) {
        guard debugPreview == nil, let user, page >= 1, page != recentPage, page <= max(recentTotalPages, 1) else { return }
        if let cached = pages.rows[page] {
            pageTask?.cancel()
            pageTask = nil
            recentPaging = false
            pageGeneration += 1
            recent = cached
            recentPage = page
            recentTotalPages = cursor.totalPages(total: lastTotal)
            if !pages.isFresh(page: page, now: Date()) { refreshCachedPage(page, user: user, prefetch: false) }
            prefetchPage(after: page, user: user)
            return
        }
        guard pageTask == nil else { return }
        let (query, assumedTs) = resolvedQuery(for: page)
        guard query != .unknown else {
            let reachable = (1..<page).last { cursor.query(for: $0) != .unknown } ?? 1
            if reachable != recentPage { goToPage(reachable) }
            return
        }
        let epoch = accountEpoch
        pageGeneration += 1
        let generation = pageGeneration
        recentPaging = true
        pageTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.fetchPage(query: query, user: user, priority: .foreground)
            let cooldown = await self.limiter.cooldownUntil()
            self.finishPage(result, page: page, epoch: epoch, generation: generation, cooldown: cooldown, assumed: assumedTs,
                            cancelled: Task.isCancelled)
        }
    }

    /// 第 `page` 页要带的 `max_ts`;前一页没取过时按本机收听时刻估(估出来的随结果交回,取成功再记进游标)。
    private func resolvedQuery(for page: Int) -> (ListenBrainzReadAPI.RecentCursor.Query, Int64?) {
        let direct = cursor.query(for: page)
        guard direct == .unknown, let times = history.listenTimesNewestFirst() else { return (direct, nil) }
        let estimated = cursor.estimatedQuery(for: page, timesNewestFirst: times)
        if case .before(let ts) = estimated { return (estimated, ts) }
        return (estimated, nil)
    }

    private func fetchPage(query: ListenBrainzReadAPI.RecentCursor.Query, user: String,
                           priority: ListenBrainzRateLimiter.Priority) async -> Result<ListenBrainzReadAPI.ListensPage, FetchError> {
        let url: URL?
        switch query {
        case .before(let ts): url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize, maxTs: ts)
        default: url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize)
        }
        return await Self.fetch(url, operation: "listens", limiter: limiter, priority: priority,
                                parse: { ListenBrainzReadAPI.parseListens($0) })
    }

    /// 缓存里的那一页过期了:背后重取,不转圈;回来时用户还停在这一页才换上。
    private func refreshCachedPage(_ page: Int, user: String, prefetch: Bool) {
        guard !pageRefreshing.contains(page) else { return }
        let (query, assumedTs) = prefetch ? (cursor.query(for: page), nil) : resolvedQuery(for: page)
        guard query != .unknown else { return }
        pageRefreshing.insert(page)
        let epoch = accountEpoch
        Task { [weak self] in
            guard let self else { return }
            let result = await self.fetchPage(query: query, user: user, priority: prefetch ? .background : .foreground)
            self.pageRefreshing.remove(page)
            guard epoch == self.accountEpoch, self.debugPreview == nil, case .success(let p) = result else { return }
            self.storePage(p.listens, page: page, assumed: assumedTs)
            // 用户眼下停在这一页、没有别的翻页在取就换上:取的时候翻走又翻回来(代次变了)、预读的那页已经翻到了都算。
            if self.recentPage == page, self.pageTask == nil {
                self.recent = self.pageRows[page] ?? []
            }
        }
    }

    /// 落页后预读下一页(只进缓存,`.background` 排在前台请求后面);下一页的 `max_ts` 不知道、或缓存还新鲜时不发。
    private func prefetchPage(after page: Int, user: String) {
        let next = page + 1
        guard next <= recentTotalPages, !pages.isFresh(page: next, now: Date()), case .before = cursor.query(for: next) else { return }
        refreshCachedPage(next, user: user, prefetch: true)
    }

    /// 取回的一页记进游标和缓存。第 1 页换了内容时更深的页标成过期(翻回去先照旧显示、背后重取)。
    private func storePage(_ listens: [ListenBrainzReadAPI.Listen], page: Int, assumed: Int64?) {
        if let assumed { cursor.assume(page: page, maxTs: assumed) }
        cursor.record(page: page, listens: listens)
        pages.store(page: page, rows: visibleRows(listens), at: Date())
        recentTotalPages = cursor.totalPages(total: lastTotal)
        if page == 1 { scheduleSnapshotSave() }
    }

    private func finishPage(_ result: Result<ListenBrainzReadAPI.ListensPage, FetchError>, page: Int, epoch: Int, generation: Int,
                            cooldown: Date?, assumed: Int64? = nil, cancelled: Bool = false) {
        if generation == pageGeneration {
            pageTask = nil
            recentPaging = false
        }
        guard epoch == accountEpoch, debugPreview == nil else { return }
        switch result {
        case .success(let p):
            rateLimitedUntil = nil
            storePage(p.listens, page: page, assumed: assumed)
            guard generation == pageGeneration else { return }
            recent = pageRows[page] ?? []
            recentPage = page
            if let user { prefetchPage(after: page, user: user) }
        case .failure(let e):
            // 翻到缓存页时取消了还在限速闸里排队的这一个,闸交回的「没排上」不是真被限速,不挂限速提示。
            guard !cancelled else { return }
            if case .rateLimited = e { rateLimitedUntil = cooldown ?? Date().addingTimeInterval(Self.maxRateWait) }
            logger.notice("listenbrainz: page fetch failed page=\(page, privacy: .public)")
        }
    }

    private let coverGate = CoverLookupGate()

    /// Cover Art Archive 那张;没映射上的查本机缓存(这台 Mac 放过的歌引擎存过封面;上送写法查不到时按改写成它的本机写法再查,
    /// ScrobbleRewriteDisplay),都没有时 nil、画占位。
    func coverURL(for track: ListeningRecentTrack) -> URL? {
        if let known = track.imageURL { return known }
        if coverGate.defers({ [weak self] in self?.objectWillChange.send() }) { return nil }
        return ScrobbleRewriteDisplay.coverSpellings(artist: track.artist, title: track.title).lazy.compactMap {
            EnrichCacheReader.coverURL(artist: $0.artist, title: $0.title, album: track.album ?? "")
        }.first
    }

    // MARK: - 收听历史与「第 N 次」

    /// 汇总的写法族索引换了一版(建成、尾段刷新、别名表换代):「第 N 次」重算。
    func historyIndexChanged() {
        applyHistoryCounts()
        reconcileTotal()
        recomputeNowPlaying()
        chartsModel.historyChanged()
        objectWillChange.send()
    }

    /// 引擎交上一条收听(回执文件的 `last_listen` 变了):约 10 秒后提前刷新,有展示面在看刷整轮统计(含尾段),
    /// 没人看时只刷尾段(`submitNudge`)。第一次读到回执只记下,不拉。
    private func receiptsChanged(_ receipts: ListenBrainzReceipts.File?) {
        guard let at = receipts?.lastListen?.submittedAt else { return }
        defer { lastListenSubmittedAt = at }
        guard let previous = lastListenSubmittedAt, at > previous, isConnected, debugServer == nil else { return }
        submitNudgeTask?.cancel()
        submitNudgeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.submitNudgeDelay))
            guard let self, !Task.isCancelled else { return }
            let nudge = ListenBrainzReadAPI.submitNudge(surfaceOnScreen: self.anySurfaceOnScreen, historyReady: self.history.ready)
            if nudge.baseline { self.refreshBaseline(force: true) }
            if nudge.tail { self.history.refreshTail(force: true) }
        }
    }

    /// 交上一条收听后隔多久提前拉一次。
    static let submitNudgeDelay: TimeInterval = 10

    /// 一首歌已经落进 LB 的次数(汇总 + 第 1 页里比汇总更新的同族行),和这一族最近一次收听的时刻。汇总的族索引还没建好时 nil。
    private func known(artist: String, title: String) -> (count: Int, newest: Int64?, first: Int64?)? {
        guard history.indexReady else { return nil }
        let family = PlayCountFold.familyKey(artist: artist, title: title)
        let stat = history.families[family]
        let covered = history.coveredThrough
        let newer = (pageRows[1] ?? []).compactMap { row -> Int64? in
            guard let d = row.date, PlayCountFold.familyKey(artist: row.artist, title: row.title) == family else { return nil }
            let ts = Int64(d.timeIntervalSince1970)
            return covered.map { ts > $0 } ?? false ? ts : nil
        }
        let count = ListenBrainzHistory.knownCount(familyStat: stat, newerRowTimes: newer, coveredThrough: covered)
        let newest = ([stat?.last].compactMap { $0 } + newer).max()
        return (count, newest, stat?.first)
    }

    func refreshNowPlayingCount(title: String, artist: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            nowPlayingKey = nil
            nowPlayingCount = nil
            nowPlayingSpan = nil
            return
        }
        if nowPlayingKey?.artist != artist || nowPlayingKey?.title != title { nowPlayingKey = (artist, title) }
        if !history.ready { history.ensureSynced(force: false) }
        recomputeNowPlaying()
    }

    private func recomputeNowPlaying() {
        guard let key = nowPlayingKey, let k = known(artist: key.artist, title: key.title) else {
            if nowPlayingCount != nil { nowPlayingCount = nil }
            if nowPlayingSpan != nil { nowPlayingSpan = nil }
            return
        }
        let pc = PlaybackCoordinator.shared
        var playStart: Date?
        if PlayCountFold.familyKey(artist: pc.artist, title: pc.title) == PlayCountFold.familyKey(artist: key.artist, title: key.title),
           let anchor = pc.anchor {
            playStart = anchor.fetchedAt.addingTimeInterval(-Double(anchor.progressMs) / 1000)
        }
        let next = ListenBrainzHistory.nowPlayingOrdinal(ready: true, known: k.count, newestListenAt: k.newest, playStart: playStart)
        if next != nowPlayingCount { nowPlayingCount = next }
        let span: (first: Date?, last: Date?)? = k.count > 0
            ? (k.first.map { Date(timeIntervalSince1970: TimeInterval($0)) }, k.newest.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            : nil
        if span?.first != nowPlayingSpan?.first || span?.last != nowPlayingSpan?.last { nowPlayingSpan = span }
    }

    /// 合并明细最多等收听历史带上逐条(旧格式重建)这么久。
    static let breakdownWait: TimeInterval = 60

    /// 合并明细(`PlayCountBreakdownLoader`)用:这一族的各种写法和各自的逐次收听(新的在前),口径同 `known`:汇总 + 第 1 页里
    /// 比汇总新的同族行。点的那一种写法排第一,历史里还没有它时次数为 0。汇总还没带逐条时最多等 `breakdownWait`,等不到交 nil。
    func breakdownFamily(artist: String, title: String) async -> [(artist: String, title: String, plays: [(t: Int64, album: String?)])]? {
        if !history.detailReady { history.ensureSynced(force: false) }
        let deadline = Date().addingTimeInterval(Self.breakdownWait)
        while !(history.detailReady && history.indexReady) {
            guard Date() < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let family = PlayCountFold.familyKey(artist: artist, title: title)
        guard var groups = history.familyPlays(familyKey: family) else { return nil }
        if let covered = history.coveredThrough {
            for row in pageRows[1] ?? [] {
                guard let d = row.date, PlayCountFold.familyKey(artist: row.artist, title: row.title) == family else { continue }
                let ts = Int64(d.timeIntervalSince1970)
                guard ts > covered else { continue }
                let a = row.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                let t = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if let i = groups.firstIndex(where: { $0.artist == a && $0.title == t }) {
                    groups[i].plays.insert((ts, row.album), at: 0)
                    groups[i].plays.sort { $0.t > $1.t }
                } else {
                    groups.append((a, t, [(ts, row.album)]))
                }
            }
        }
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = groups.firstIndex(where: { $0.artist == a && $0.title == t }) {
            groups.insert(groups.remove(at: i), at: 0)
        } else {
            groups.insert((a, t, []), at: 0)
        }
        return groups
    }

    /// 最近记录那一行的「第 N 次」用的总数(汇总 + 第 1 页里更新的);汇总没建成时 nil,不显示。
    func ordinalTotal(artist: String, title: String) -> Int? {
        known(artist: artist, title: title)?.count
    }

    /// 别的设备在放的那一首是第几次(还没落进 ListenBrainz 的这一次算上);汇总没建成时 nil。不动 `nowPlayingCount`:
    /// 那一格是本机这一首的,歌词窗口、灵动岛也读它。
    func remotePlayingOrdinal(artist: String, title: String) -> Int? {
        guard let k = known(artist: artist, title: title) else { return nil }
        return ListenBrainzHistory.nowPlayingOrdinal(ready: true, known: k.count, newestListenAt: k.newest, playStart: nil)
    }

    // MARK: - 右键菜单的链接

    func setAppLinksOnScreen(_ onScreen: Bool, surface: AppLinksSurface) {
        if onScreen { appLinksSurfaces.insert(surface) } else { appLinksSurfaces.remove(surface) }
        let next = !appLinksSurfaces.isEmpty
        guard next != appLinksOnScreen else { return }
        appLinksOnScreen = next
        if next {
            refreshAppLinks()
        } else {
            // 算好的 appLinks 留着:行和缓存版本都没变时直接用,变了本来就要按新版本重建。
            EnrichCacheReader.releaseChartLinkIndex()
        }
    }

    func trackAppLinks(artist: String, title: String) -> ChartAppLinks? {
        appLinks[ChartAppLinksResolver.key(kind: .tracks, artist: artist, name: title)]
    }

    /// 给全部榜单行、当前这页最近记录和「正在播放」那一行算一遍(查法同 Last.fm 那份,`ChartAppLinksResolver`),顺带补榜单的本机封面。
    /// 不在屏上不算;行、本机缓存、平台主页缓存、别名表都没变就不重算;本机缓存还没解过时交给后台解,解好再来。
    func refreshAppLinks() {
        guard appLinksOnScreen else { return }
        chartsModel.refreshLocalCovers()
        var rows: [String: ChartAppLinksResolver.Row] = [:]
        if !chartsModel.debugComputing {
            for (chartKey, entries) in chartsModel.charts {
                guard let kind = ListeningChartKind(rawValue: String(chartKey.prefix { $0 != "|" })) else { continue }
                for e in entries {
                    rows[ChartAppLinksResolver.key(kind: kind, artist: e.detail, name: e.name)] =
                        .init(kind: kind, artist: e.detail, name: e.name, variants: e.variants ?? [], mbid: e.mbid)
                }
            }
        }
        for t in [nowPlaying].compactMap({ $0 }) + recent {
            let key = ChartAppLinksResolver.key(kind: .tracks, artist: t.artist, name: t.title)
            if rows[key] == nil { rows[key] = .init(kind: .tracks, artist: t.artist, name: t.title) }
        }
        let inputs = ChartAppLinksResolver.Inputs(rows: rows, aliasRevision: LastfmStatsService.shared.localAliasRevision)
        guard inputs != appLinksInputs else { return }
        if !EnrichCacheReader.hasDecodedEntries,
           EnrichCacheReader.prepareCoverLookupsInBackground({ [weak self] in self?.refreshAppLinks() }) { return }
        appLinksInputs = inputs
        let out = ChartAppLinksResolver.resolve(rows)
        if out != appLinks { appLinks = out }
    }

    /// 第 2 页起,前几页的行(这一轮会话里取到过的);缺一页就 nil,那一页不显示「第 N 次」。
    func precedingRows() -> [ListeningRecentTrack]? {
        guard recentPage >= 2 else { return [] }
        var out: [ListeningRecentTrack] = []
        for p in 1..<recentPage {
            guard let rows = pageRows[p] else { return nil }
            out += rows
        }
        return out
    }

    // MARK: - 删除一条收听

    /// 这一行能不能删:连着、有令牌,行上有时刻和 msid(删除接口只认 msid)。
    func canDelete(_ row: ListeningRecentTrack) -> Bool {
        guard debugPreview == nil, let ep = endpoint, !ep.token.isEmpty else { return false }
        return row.date != nil && !(row.recordingMSID ?? "").isEmpty
    }

    /// 右键「删除这条收听…」:先挂起等确认。
    func requestDelete(_ row: ListeningRecentTrack) {
        guard canDelete(row) else { return }
        pendingDelete = row
    }

    /// 确认后发删除。成功:本机汇总减掉这一条,当前页和缓存的各页去掉这一行;失败:弹提示,什么都不动。
    func confirmDelete(_ row: ListeningRecentTrack) {
        pendingDelete = nil
        guard canDelete(row), !deleting, let ep = endpoint, let d = row.date, let msid = row.recordingMSID else { return }
        let ts = Int64(d.timeIntervalSince1970)
        guard allowsWrites(to: ep),
              let req = ListenBrainzHistory.deleteListenRequest(root: ep.root, token: ep.token, listenedAt: ts, msid: msid) else {
            finishDelete(row, ok: false, status: nil)
            return
        }
        let limiter = self.limiter
        let epoch = accountEpoch
        deleting = true
        Task { [weak self] in
            let result = await Self.send(req, operation: "delete-listen", limiter: limiter)
            guard let self else { return }
            self.deleting = false
            guard epoch == self.accountEpoch else { return }
            switch result {
            case .success(let r): self.finishDelete(row, ok: (200..<300).contains(r.status), status: r.status)
            case .failure: self.finishDelete(row, ok: false, status: nil)
            }
        }
    }

    private func finishDelete(_ row: ListeningRecentTrack, ok: Bool, status: Int?) {
        lastDelete = ["row": "\(row.artist) - \(row.title)", "ok": ok, "status": (status as Any?) ?? NSNull()]
        guard ok, let d = row.date else {
            logger.notice("listenbrainz: delete-listen failed http \(status ?? -1, privacy: .public)")
            deleteFailed = true
            return
        }
        let ts = Int64(d.timeIntervalSince1970)
        history.removeListen(ts: ts, artist: row.artist, title: row.title, msid: row.recordingMSID)
        chartsModel.listenDeleted(at: d)
        recent.removeAll { $0.id == row.id }
        pages.remove(id: row.id)
        if let o = overview {
            let w = ListenBrainzReadAPI.windowCountsAfterRemoving(ts: ts, today: o.today, week: o.week, now: Date(), calendar: .current)
            overview = ListeningOverview(total: max(0, o.total - 1), today: w.today, week: w.week)
            lastTotal = overview?.total
        }
        scheduleSnapshotSave()
        recomputeNowPlaying()
        objectWillChange.send()
    }

    /// `debug/listenbrainz-delete?index=<行>[&confirm=1]`:当前这页第几行(0 起)走右键那条路,`confirm` 时直接当作点了「删除」。
    /// `confirm` 直接发删除请求,只在换上本机假服务器时认;不带时只弹确认框。
    func debugDelete(index: Int, confirm: Bool) {
        guard recent.indices.contains(index) else { return }
        let row = recent[index]
        if confirm {
            guard debugServer != nil else { return }
            confirmDelete(row)
        } else {
            requestDelete(row)
        }
    }

    // MARK: - 调试

    /// `debug/listenbrainz-server?root=…&user=…&token=…`:请求改发本机假服务器(喜欢、导出这类写只在它上面验);nil 交还配置。
    /// 只改内存,不落盘。
    func setDebugServer(_ server: ListenBrainzEndpoint?) {
        debugServer = server
        syncAccount()
        refreshBaseline(force: true)
    }

    /// `debug/listenbrainz-stats?state=…`:当作这种状态来画,只改内存、不发请求;nil(`auto`)交还并强刷一次。
    func setDebugPreview(_ preview: ListenBrainzStatsPreview?) {
        debugPreview = preview
        baselineTask?.cancel()
        baselineTask = nil
        pageTask?.cancel()
        pageTask = nil
        refreshing = false
        recentPaging = false
        chartsModel.setDebugComputing(preview == .computing)
        switch preview {
        case .computing:
            break
        case nil:
            rateLimitedUntil = nil
            baselineFailed = false
            refreshBaseline(force: true)
        case .empty:
            overview = ListeningOverview(total: 0, today: 0, week: 0)
            weekIsLowerBound = false
            recent = []
            nowPlaying = nil
            recentPage = 1
            recentTotalPages = 1
            recentUpdatedAt = Date()
            baselineFailed = false
            rateLimitedUntil = nil
        case .stale:
            recentUpdatedAt = Date().addingTimeInterval(-3 * 3600)
            baselineFailed = true
            rateLimitedUntil = nil
        case .failed:
            overview = nil
            recent = []
            nowPlaying = nil
            recentPage = 1
            recentTotalPages = 1
            recentUpdatedAt = nil
            baselineFailed = true
            rateLimitedUntil = nil
        case .rateLimited:
            baselineFailed = true
            rateLimitedUntil = Date().addingTimeInterval(60)
        }
    }

    /// `debug/state` 的 `listeningStats.listenBrainz` 多报的几项。
    var debugExtras: [String: Any] {
        var out: [String: Any] = [
            "user": (user as Any?) ?? NSNull(),
            "weekIsLowerBound": weekIsLowerBound,
            "refreshing": refreshing,
            "nowPlaying": nowPlaying.map { "\($0.artist) - \($0.title)" as Any } ?? NSNull(),
            "preview": debugPreview.map { $0.rawValue as Any } ?? NSNull(),
            "firstRows": recent.prefix(3).map { "\($0.artist) - \($0.title)" },
            "rowLinks": recent.prefix(20).map { t -> [String: Any] in
                ["row": "\(t.artist) - \(t.title)", "url": (trackPageURL(t)?.absoluteString as Any?) ?? NSNull()]
            },
            "playingRow": playingRowDebug,
            "absorbedRecentID": (liveAbsorbedRecentID as Any?) ?? NSNull(),
            "appLinks": appLinks.keys.sorted().prefix(5).map { key in
                [key: Self.linkFields(appLinks[key])] as [String: Any]
            },
            "appLinksRows": appLinks.count,
            "charts": chartsModel.debugState,
            "pendingDelete": pendingDelete.map { "\($0.artist) - \($0.title)" as Any } ?? NSNull(),
            "deleteFailed": deleteFailed,
            "lastDelete": (lastDelete as Any?) ?? NSNull(),
            "recentCount": recent.count,
            "pageCache": pages.rows.keys.sorted().map { p -> [String: Any] in
                ["page": p, "rows": pages.rows[p]?.count ?? 0, "fresh": pages.isFresh(page: p, now: Date())]
            },
            "surfaceOnScreen": anySurfaceOnScreen,
        ]
        if let until = rateLimitedUntil { out["rateLimitedUntil"] = ISO8601DateFormatter().string(from: until) }
        return out
    }

    /// 「正在播放」那一行此刻算成哪种(本机在放 / 别的设备 / 本机停着不显示)、显示第几次;没有这一行时 NSNull。
    private var playingRowDebug: Any {
        guard let playing = nowPlaying else { return NSNull() }
        let pc = PlaybackCoordinator.shared
        let kind = RecentLivePlay.kind(rowTitle: playing.title, localTitle: pc.title,
                                       localPlaying: pc.isPlayingNow && !pc.isCurrentTrackAdBreak
                                           && !ListeningStatsHub.shared.nowPlayingIsSpoken)
        let ordinal: Int? = kind == .local ? nowPlayingCount
            : kind == .remote ? remotePlayingOrdinal(artist: playing.artist, title: playing.title) : nil
        return ["kind": kind.rawValue, "ordinal": (ordinal as Any?) ?? NSNull(), "row": "\(playing.artist) - \(playing.title)"]
    }

    private static func linkFields(_ links: ChartAppLinks?) -> [String] {
        guard let l = links else { return [] }
        return [("appleMusic", l.appleMusic != nil), ("spotify", l.spotify != nil), ("kkbox", l.kkbox != nil),
                ("kaset", l.kaset != nil), ("qq", l.qqSongMID != nil)].filter(\.1).map(\.0)
    }
}

extension ListenBrainzStatsService: ListeningStatsSource {
    var service: ListeningService { .listenBrainz }
    var readsAvailable: Bool { true }
    var showsLocalFallback: Bool { false }
    /// 收听历史汇总建成后跟 Last.fm 一样按天桶算(自然日对齐,跟「较上周」同源,基线刷新失败也还在);建成之前用基线翻页数的 `overview.week`。
    var lastSevenDaysCount: Int? {
        guard sevenDaysFromHistory else { return overview?.week }
        return IdleListeningStats.lastSevenDays(dailyCounts: dailyCounts, today: Date(), todayCount: overview?.today,
                                                dayKey: { LastfmStatsService.dayKey($0) })
    }
    var lastSevenDaysIsLowerBound: Bool { sevenDaysFromHistory ? false : weekIsLowerBound }
    private var sevenDaysFromHistory: Bool { history.ready && !history.fullSyncing }
    func setLocalCoversConsumer(_ id: UUID, onScreen: Bool) {
        if onScreen { recentPanels.insert(id) } else { recentPanels.remove(id) }
    }
    func surfaceAppeared() {
        lastSurfaceAppearedAt = Date()
        refreshBaseline(force: false)
    }
    /// 共用展示面露出后按这么久算还在看(歌词窗口欢迎态每 3 分钟报一次)。
    static let surfaceLease: TimeInterval = 210
    /// 有 ListenBrainz 的展示面在屏上:设置 ListenBrainz 页、挂着的最近收听面板,或租期内报过露出的共用展示面。
    var anySurfaceOnScreen: Bool {
        !appLinksSurfaces.isEmpty || !recentPanels.isEmpty
            || lastSurfaceAppearedAt.map { Date().timeIntervalSince($0) < Self.surfaceLease } == true
    }
    /// `debug/listenbrainz-stats?state=empty` 当作没有收听来画,按天的桶跟着空。
    var dailyCounts: [String: Int] { debugPreview == .empty ? [:] : history.dailyCounts }
    var hasDailyCounts: Bool { history.ready }
    var dailyFullSyncing: Bool { history.fullSyncing }
    var dailySyncProgress: String? {
        guard history.fullSyncing else { return nil }
        if let p = history.pagingProgress { return String(format: L10n.t("正在同步历史（%1$@/%2$@ 页）"), "\(p.page)", "\(p.total)") }
        return L10n.t("正在同步历史")
    }
    var historyBootstrapPages: (page: Int, total: Int)? { history.pagingProgress }
    func refreshDailyCounts() { history.ensureSynced(force: false) }
    func ordinalPlayCountTotal(artist: String, title: String) -> Int? { ordinalTotal(artist: artist, title: title) }
    func precedingRecentRows() -> [ListeningRecentTrack]? { precedingRows() }
    var nowPlayingSpanDates: (first: Date?, last: Date?)? { nowPlayingSpan }
    func refreshNowPlayingSpan(title: String, artist: String) { refreshNowPlayingCount(title: title, artist: artist) }
    var accountDestination: AccountDestination { .listenBrainz }

    func chart(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> [ListeningChartEntry]? {
        chartsModel.debugComputing ? nil : chartsModel.charts[ListenBrainzChartsModel.key(kind, period)]
    }
    func chartWindow(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> ListeningChartWindow? {
        chartsModel.windows[ListenBrainzChartsModel.key(kind, period)]
    }
    // 本机算榜时(`chartsModel.localMode`)服务端那份只补 MBID、封面:它在取、没取到、还在算都不算这张榜的状态,也没有「统计更新于」。
    func chartLoading(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool {
        let key = ListenBrainzChartsModel.key(kind, period)
        return chartsModel.localMode ? chartsModel.localComputing.contains(key) : chartsModel.loading.contains(key)
    }
    func chartFailed(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool {
        !chartsModel.localMode && chartsModel.failed.contains(ListenBrainzChartsModel.key(kind, period))
    }
    func chartComputing(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool {
        chartsModel.debugComputing
            || (!chartsModel.localMode && chartsModel.computing.contains(ListenBrainzChartsModel.key(kind, period)))
    }
    func chartUpdatedAt(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Date? {
        chartsModel.debugComputing || chartsModel.localMode ? nil : chartsModel.meta[ListenBrainzChartsModel.key(kind, period)]?.lastUpdated
    }
    func refreshChart(kind: ListeningChartKind, period: ListeningChartPeriod) { chartsModel.refreshChart(kind: kind, period: period) }
    func chartPeriodName(_ period: ListeningChartPeriod) -> String { chartsModel.localMode ? period.displayName : period.naturalName }
    func listens(_ period: ListeningChartPeriod) -> Int? { chartsModel.debugComputing ? nil : chartsModel.listens(period) }
    func appLinks(kind: ListeningChartKind, entry e: ListeningChartEntry) -> ChartAppLinks? {
        appLinks[ChartAppLinksResolver.key(kind: kind, artist: e.detail, name: e.name)]
    }
    func chartCover(kind: ListeningChartKind, entry: ListeningChartEntry) -> URL? { chartsModel.localCover(kind: kind, entry: entry) }
    func artistAvatar(_ entry: ListeningChartEntry) -> URL? { chartsModel.avatar(for: entry) }
    func ensureChartImages(kind: ListeningChartKind, period: ListeningChartPeriod, from: Int, rows: Int) {
        chartsModel.ensureChartImages(kind: kind, period: period, from: from, rows: rows)
    }
    func artistTracksBatch(_ period: ListeningChartPeriod) -> ArtistTracksBatch? { chartsModel.artistTracks[period.rawValue] }
    func artistTracksPending(_ period: ListeningChartPeriod) -> Bool { chartsModel.artistTracksLoading.contains(period.rawValue) }
    func artistTracksDidFail(_ period: ListeningChartPeriod) -> Bool { chartsModel.artistTracksFailed.contains(period.rawValue) }
    func loadArtistTracks(period: ListeningChartPeriod, full: Bool, force: Bool) {
        chartsModel.loadArtistTracks(period: period, full: full, force: force)
    }
    func artistTrackURL(period: ListeningChartPeriod, track: ArtistTopTracks.Track) -> URL? {
        chartsModel.artistTrackURL(period: period, track: track)
    }
    func chartEntryURL(kind: ListeningChartKind, entry: ListeningChartEntry) -> URL? {
        guard let entity = ListenBrainzStats.Entity(chartKind: kind.rawValue) else { return nil }
        return ListenBrainzStats.pageOrSearchURL(entity: entity, mbid: entry.mbid, name: entry.name, artist: entry.detail)
    }
    var hourlyCounts: [String: [Int]] { history.hourlyCounts }
    var footprintNaturalSpans: Bool { !chartsModel.localMode }
    var artistRegions: [String: ArtistRegions.Period] { chartsModel.debugComputing ? [:] : chartsModel.shownRegions }
    func refreshArtistRegionsIfChanged() { chartsModel.refreshRegions() }
    func regionsComputing(_ span: ListeningHours.Span) -> Bool {
        chartsModel.debugComputing
            || (!chartsModel.regionsLocal && chartsModel.regionsComputing.contains(ArtistRegions.period(for: span)))
    }
    func regionsFailed(_ span: ListeningHours.Span) -> Bool {
        !chartsModel.regionsLocal && chartsModel.regionsFailed.contains(ArtistRegions.period(for: span))
    }
    func regionsUpdatedAt(_ span: ListeningHours.Span) -> Date? {
        chartsModel.regionsLocal ? nil : chartsModel.regionsMeta[ArtistRegions.period(for: span)]?.lastUpdated
    }
    var onThisDay: ListeningOnThisDay? { chartsModel.onThisDay }
    var onThisDayOutcome: ListeningOnThisDayOutcome { chartsModel.onThisDayOutcome }
    var onThisDayUpdatedAt: Date? { chartsModel.onThisDayUpdatedAt }
    func refreshOnThisDay(force: Bool) { chartsModel.refreshOnThisDay(force: force) }
    var dayListens: [String: ListeningDayListens] { chartsModel.dayListens }
    func loadDayListens(_ dayKey: String, force: Bool) { chartsModel.loadDayListens(dayKey, force: force) }
    var dailySyncing: Bool {
        switch history.phase {
        case .exporting, .downloading, .paging: return true
        default: return false
        }
    }
    var dailySyncFailed: Bool { history.phase == .failed }
    func trackPageURL(_ track: ListeningRecentTrack) -> URL? {
        let isrc = track.isrc ?? (track.recordingMBID == nil && track.submittedRecordingMBID == nil
            ? EnrichCacheReader.confidentISRC(artist: track.artist, title: track.title, album: track.album ?? "") : nil)
        return ListenBrainzStats.recordingPageURL(mappedMBID: track.recordingMBID, submittedMBID: track.submittedRecordingMBID,
                                                  isrc: isrc, title: track.title, artist: track.artist,
                                                  isrcRecording: { MusicBrainzISRCRecordings.recording(forISRC: $0) })
    }
}
