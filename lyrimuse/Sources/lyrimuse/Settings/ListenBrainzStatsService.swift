import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-stats")

/// 所有 ListenBrainz 只读请求排同一个队(`ListenBrainzReadAPI.RateGate`):两次之间至少 1 秒,读限速头,429 和用完一窗时停到解禁。
actor ListenBrainzRateLimiter {
    private var gate = ListenBrainzReadAPI.RateGate()

    /// 拿发请求的许可。要等的时间超过 `maxWait` 就不发,返回 false。
    func acquire(maxWait: TimeInterval) async -> Bool {
        while true {
            let wait = gate.delay(now: Date())
            if wait <= 0 {
                gate.noteSent(now: Date())
                return true
            }
            guard wait <= maxWait else { return false }
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return false }
        }
    }

    func note(status: Int?, headers: ListenBrainzReadAPI.RateHeaders) {
        gate.noteResponse(status: status, headers: headers, now: Date())
    }

    /// 被 429 或用完一窗停着时到什么时候,没停着 nil。
    func cooldownUntil() -> Date? {
        gate.isCoolingDown(now: Date()) ? gate.cooldownUntil : nil
    }
}

/// ListenBrainz 的收听统计(只读):统计卡三个数(今天、近 7 天、累计)、最近收听(翻页、封面、正在播放)。连着 ListenBrainz 时
/// 设置 ListenBrainz 页的「统计」段读它,「统计来源」落到 ListenBrainz 时共用展示面也读它(`ListeningStatsHub`)。
///
/// - 请求:`listen-count` 给累计;`listens?min_ts=<6 天前零点>` 数今天和近 7 天(一次 1000 条,不够就往后翻,最多 5 页,
///   再多写成「N+」);`listens?count=20[&max_ts=]` 是最近收听的一页;`playing-now`。都不带令牌,走配置里的 `api_root`。
/// - 节流:同一账号 60 秒内不重拉(`force` 除外);所有请求经 `ListenBrainzRateLimiter`,停着超过 20 秒的这一轮就不等了,报限速。
/// - 缓存:第一页和三个数落盘(SWR:启动先画旧的,刷新到了再换),换账号整份丢掉。
/// - 封面:Cover Art Archive(`mbid_mapping.caa_release_mbid`),没映射上的查本机缓存。
/// 见 12 章决策 126。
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
    @Published private(set) var recent: [ListeningRecentTrack] = []
    /// `playing-now` 报的正在播放那一首(可能是别的设备在放);没有时 nil。
    @Published private(set) var nowPlaying: ListeningRecentTrack?
    @Published private(set) var recentPage = 1
    @Published private(set) var recentTotalPages = 1
    @Published private(set) var recentPaging = false
    /// 最近一次刷新成功的时刻。不从快照恢复(那是上次会话的数据)。
    @Published private(set) var recentUpdatedAt: Date?
    /// 上一轮刷新有请求没成(连不上、出错、限速)。手上的数据照留。
    @Published private(set) var baselineFailed = false
    /// 被限速停着时到什么时候;没停着 nil。
    @Published private(set) var rateLimitedUntil: Date?
    /// 有一轮刷新在跑。
    @Published private(set) var refreshing = false
    /// `debug/listenbrainz-stats` 盖着的状态;nil = 照真的。
    @Published private(set) var debugPreview: ListenBrainzStatsPreview?

    private let limiter = ListenBrainzRateLimiter()
    private var cursor = ListenBrainzReadAPI.RecentCursor(pageSize: ListenBrainzStatsService.recentPageSize)
    private var lastTotal: Int?
    private var lastBaselineAt: Date?
    private var baselineTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    /// 这份数据属于哪个账号;换账号时加一,晚到的结果按它丢掉。
    private var accountEpoch = 0
    private var loadedUser: String?
    private var configSub: AnyCancellable?
    private var snapshotSaveTask: Task<Void, Never>?

    private static let snapshotURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-stats-cache.json")

    private init() {
        syncAccount()
        configSub = ConfigStore.shared.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncAccount() }
    }

    /// 读统计用的账号:已保存的 Token 和用户名都在才算连着(同听歌报告、`ConfigStore.isListenBrainzReadable`)。
    var user: String? {
        let config = ConfigStore.shared
        guard config.isListenBrainzReadable else { return nil }
        let name = config.savedListenBrainzUser.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    var isConnected: Bool { user != nil }

    private var root: String { ListenBrainzReadAPI.root(ConfigStore.shared.listenBrainzAPIRoot) }

    /// 账号变了(连上、断开、换人):清空、换上新账号的快照。
    private func syncAccount() {
        let next = user?.lowercased()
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
        lastTotal = nil
        lastBaselineAt = nil
        guard let next else { return }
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
    }

    private func scheduleSnapshotSave() {
        guard let user = loadedUser, recentPage == 1, debugPreview == nil else { return }
        let snap = Snapshot(user: user, overview: overview, weekIsLowerBound: weekIsLowerBound, recent: recent,
                            total: lastTotal, savedAt: Date())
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
        refreshing = true
        baselineTask = Task { [weak self] in
            await self?.runBaseline(user: user, page: page, epoch: epoch)
        }
    }

    func refreshBaselineAndWait(force: Bool = true) async {
        refreshBaseline(force: force)
        await baselineTask?.value
    }

    private enum FetchError: Error {
        case rateLimited
        case http(Int)
        case transport
        case unreadable
    }

    /// 发一个 GET(经限速闸,记请求审计),在后台解析。
    private nonisolated static func fetch<T: Sendable>(_ url: URL?, operation: String, limiter: ListenBrainzRateLimiter,
                                                       parse: @escaping @Sendable (Data) -> T?) async -> Result<T, FetchError> {
        guard let url else { return .failure(.unreadable) }
        guard await limiter.acquire(maxWait: maxRateWait) else { return .failure(.rateLimited) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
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
            guard let status, (200..<300).contains(status) else { return .failure(.http(status ?? -1)) }
            guard let value = parse(data) else { return .failure(.unreadable) }
            return .success(value)
        } catch {
            NetworkAuditLog.record(service: "listenbrainz", operation: operation, host: host, statusCode: nil,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return .failure(.transport)
        }
    }

    private struct BaselineResult {
        var total: Int?
        var window: ListenBrainzReadAPI.WindowCount?
        var page: [ListenBrainzReadAPI.Listen]?
        var playing: ListenBrainzReadAPI.Listen??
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

    private func runBaseline(user: String, page: Int, epoch: Int) async {
        let root = self.root
        let limiter = self.limiter
        var r = BaselineResult()
        r.total = r.note(await Self.fetch(ListenBrainzReadAPI.listenCountURL(root: root, user: user), operation: "listen-count",
                                          limiter: limiter, parse: { ListenBrainzReadAPI.parseListenCount($0) }))
        let starts = ListenBrainzReadAPI.windowStarts(now: Date(), calendar: .current)
        var tally = ListenBrainzReadAPI.WindowTally(todayStart: starts.today, weekStart: starts.week)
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
        let query = cursor.query(for: page)
        let pageURL: URL?
        switch query {
        case .newest, .unknown:
            pageURL = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize)
        case .before(let ts):
            pageURL = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize, maxTs: ts)
        }
        let fetchedPage = query == .unknown ? 1 : page
        r.page = r.note(await Self.fetch(pageURL, operation: "listens", limiter: limiter,
                                         parse: { ListenBrainzReadAPI.parseListens($0) }))?.listens
        r.playing = r.note(await Self.fetch(ListenBrainzReadAPI.playingNowURL(root: root, user: user), operation: "playing-now",
                                            limiter: limiter, parse: { ListenBrainzReadAPI.parsePlayingNow($0) }))
        let cooldown = await limiter.cooldownUntil()
        baselineTask = nil
        guard epoch == accountEpoch, !Task.isCancelled, debugPreview == nil else {
            refreshing = false
            return
        }
        apply(r, page: fetchedPage, cooldown: cooldown)
    }

    private func apply(_ r: BaselineResult, page: Int, cooldown: Date?) {
        refreshing = false
        if let total = r.total { lastTotal = total }
        if let w = r.window {
            let total = r.total ?? overview?.total ?? lastTotal ?? w.week
            overview = ListeningOverview(total: total, today: w.today, week: w.week)
            weekIsLowerBound = w.atLeast
        } else if let total = r.total, let o = overview {
            overview = ListeningOverview(total: total, today: o.today, week: o.week)
        }
        if let listens = r.page {
            cursor.record(page: page, listens: listens)
            recent = ListenBrainzReadAPI.recentTracks(listens)
            recentPage = page
        }
        recentTotalPages = cursor.totalPages(total: lastTotal)
        if let playing = r.playing { nowPlaying = playing.map { ListenBrainzReadAPI.track($0, dup: 0) } }
        baselineFailed = r.failed
        rateLimitedUntil = r.rateLimited ? (cooldown ?? Date().addingTimeInterval(Self.maxRateWait)) : nil
        if !r.failed { recentUpdatedAt = Date() }
        if r.failed {
            logger.notice("listenbrainz: stats refresh incomplete rateLimited=\(r.rateLimited, privacy: .public)")
        }
        scheduleSnapshotSave()
    }

    func goToPage(_ page: Int) {
        guard debugPreview == nil, let user, page >= 1, page != recentPage, page <= max(recentTotalPages, 1), pageTask == nil else { return }
        let query = cursor.query(for: page)
        guard query != .unknown else {
            if page != 1 { goToPage(1) }
            return
        }
        let root = self.root
        let limiter = self.limiter
        let epoch = accountEpoch
        recentPaging = true
        pageTask = Task { [weak self] in
            let url: URL?
            switch query {
            case .before(let ts): url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize, maxTs: ts)
            default: url = ListenBrainzReadAPI.listensURL(root: root, user: user, count: Self.recentPageSize)
            }
            let result = await Self.fetch(url, operation: "listens", limiter: limiter, parse: { ListenBrainzReadAPI.parseListens($0) })
            let cooldown = await limiter.cooldownUntil()
            await self?.finishPage(result, page: page, epoch: epoch, cooldown: cooldown)
        }
    }

    private func finishPage(_ result: Result<ListenBrainzReadAPI.ListensPage, FetchError>, page: Int, epoch: Int, cooldown: Date?) {
        pageTask = nil
        recentPaging = false
        guard epoch == accountEpoch, debugPreview == nil else { return }
        switch result {
        case .success(let p):
            cursor.record(page: page, listens: p.listens)
            recent = ListenBrainzReadAPI.recentTracks(p.listens)
            recentPage = page
            recentTotalPages = cursor.totalPages(total: lastTotal)
            rateLimitedUntil = nil
            if page == 1 { scheduleSnapshotSave() }
        case .failure(let e):
            if case .rateLimited = e { rateLimitedUntil = cooldown ?? Date().addingTimeInterval(Self.maxRateWait) }
            logger.notice("listenbrainz: page fetch failed page=\(page, privacy: .public)")
        }
    }

    /// Cover Art Archive 那张;没映射上的查本机缓存(这台 Mac 放过的歌引擎存过封面),都没有时 nil、画占位。
    func coverURL(for track: ListeningRecentTrack) -> URL? {
        track.imageURL ?? EnrichCacheReader.coverURL(artist: track.artist, title: track.title, album: track.album ?? "")
    }

    // MARK: - 调试

    /// `debug/listenbrainz-stats?state=…`:当作这种状态来画,只改内存、不发请求;nil(`auto`)交还并强刷一次。
    func setDebugPreview(_ preview: ListenBrainzStatsPreview?) {
        debugPreview = preview
        baselineTask?.cancel()
        baselineTask = nil
        pageTask?.cancel()
        pageTask = nil
        refreshing = false
        recentPaging = false
        switch preview {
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
        ]
        if let until = rateLimitedUntil { out["rateLimitedUntil"] = ISO8601DateFormatter().string(from: until) }
        return out
    }
}

extension ListenBrainzStatsService: ListeningStatsSource {
    var service: ListeningService { .listenBrainz }
    var readsAvailable: Bool { true }
    var showsLocalFallback: Bool { false }
    var lastSevenDaysCount: Int? { overview?.week }
    var lastSevenDaysIsLowerBound: Bool { weekIsLowerBound }
    func setLocalCoversConsumer(_ id: UUID, onScreen: Bool) {}
    func surfaceAppeared() { refreshBaseline(force: false) }
    var dailyCounts: [String: Int] { [:] }
    var hasDailyCounts: Bool { false }
    var dailyFullSyncing: Bool { false }
    var dailySyncProgress: String? { nil }
    var historyBootstrapPages: (page: Int, total: Int)? { nil }
    func refreshDailyCounts() {}
    func ordinalPlayCountTotal(artist: String, title: String) -> Int? { nil }
    func precedingRecentRows() -> [ListeningRecentTrack]? { nil }
}
