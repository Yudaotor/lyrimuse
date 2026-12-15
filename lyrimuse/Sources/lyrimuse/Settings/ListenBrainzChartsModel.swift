import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-charts")

/// ListenBrainz 的榜单、歌手地区、那年今日、热力图点开那一天(只读)。`ListenBrainzStatsService` 持有一份、转发它的变化,
/// 协议 `ListeningStatsSource` 的这几组成员都落到这里。
///
/// - 榜单:收听历史汇总建成后(`localMode`)按本机逐次收听算(`ListenBrainzLocalCharts`,口径同 Last.fm:滚动的近 7 / 30 / 365 天、
///   全部,上一期是紧挨着之前同样长的窗口),服务端统计只取当期、按名字补 MBID 和封面;建成之前用
///   `stats/user/<名字>/artists|release-groups|recordings?range=this_week|this_month|this_year|all_time`(离线统计),
///   当期档另取上一期(`week` / `month` / `year`)排名次升降;204 = 还在算。
/// - 歌手地区:`stats/user/<名字>/artist-map?range=this_month|this_year|all_time`。
/// - 那年今日、点开那一天:`listens?max_ts=<那天结束>` 往回取到那天开始(实时),当天按同一首数次数(同 Last.fm 那份的排法)。
/// - 重取:同一档 15 分钟内不重取,手上那份算出来不到 6 小时也不重取(`ListenBrainzStats.needsRefetch`);那年今日按天判。
/// - 缓存:榜单、地区、那年今日落盘(`lyrimuse-listenbrainz-charts-cache.json`),启动先画旧的;换账号整份丢,本机假服务器不落盘。
/// - 跟 Last.fm 那张卡对齐的几样:专辑 / 歌曲榜取前 500 条按同一首歌、同一张专辑合并(`ListenBrainzStats.mergedChart`);
///   卡底合计本机算榜时是窗口里的收听数,之前读 `listening-activity`;歌手榜展开行从同一档的歌曲行里归
///   (`ListenBrainzStats.artistTracks`);歌手头像走引擎 `artist-avatars`,专辑 / 歌曲没有 Cover Art Archive 封面时退到本机缓存。
/// 见 12 章决策 128、132、139。
@MainActor
final class ListenBrainzChartsModel: ObservableObject {
    @Published private(set) var charts: [String: [ListeningChartEntry]] = [:]
    @Published private(set) var windows: [String: ListeningChartWindow] = [:]
    @Published private(set) var meta: [String: ListenBrainzStats.Meta] = [:]
    @Published private(set) var computing: Set<String> = []
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var failed: Set<String> = []
    @Published private(set) var regions: [String: ArtistRegions.Period] = [:]
    @Published private(set) var regionsMeta: [String: ListenBrainzStats.Meta] = [:]
    @Published private(set) var regionsComputing: Set<String> = []
    @Published private(set) var regionsFailed: Set<String> = []
    /// 本机算榜时的歌手地区(键同 `regions`):本机歌手榜交给引擎汇总的那份(`ArtistRegions.listenBrainzFileName`),有了就替下服务端
    /// 按自然月、年的 `regions`。见 12 章决策 145。
    @Published private(set) var localRegions: [String: ArtistRegions.Period] = [:]
    @Published private(set) var onThisDay: ListeningOnThisDay?
    @Published private(set) var onThisDayOutcome: ListeningOnThisDayOutcome = .pending
    @Published private(set) var onThisDayUpdatedAt: Date?
    @Published private(set) var dayListens: [String: ListeningDayListens] = [:]
    /// `debug/listenbrainz-stats?state=computing`:榜单、地区一律当作还在算。
    @Published private(set) var debugComputing = false
    /// 各档(时段键)的收听合计统计,卡底「共 N 次」用。
    @Published private(set) var activity: [String: ListenBrainzStats.Activity] = [:]
    /// 歌手榜展开行:各档「歌手 → 听得最多的歌」,在取的档、上次没取到的档。
    @Published private(set) var artistTracks: [String: ArtistTracksBatch] = [:]
    @Published private(set) var artistTracksLoading: Set<String> = []
    @Published private(set) var artistTracksFailed: Set<String> = []
    /// 歌手头像(按名字,跟账号无关,换账号不清)。
    @Published private(set) var artistAvatars: [String: URL] = [:]
    /// 专辑 / 歌曲行在本机缓存里的封面(没有 Cover Art Archive 封面时的兜底),键同右键链接(`ChartAppLinksResolver.key`)。
    @Published private(set) var localCovers: [String: URL] = [:]
    /// 本机正在算的榜(键同 `charts`),本机算榜时「在取」看它。
    @Published private(set) var localComputing: Set<String> = []
    /// 本机算榜时各档(时段键)窗口里的收听数,卡底「共 N 次」用。
    @Published private(set) var localListens: [String: Int] = [:]

    private unowned let owner: ListenBrainzStatsService
    private var fetchedAt: [String: Date] = [:]
    private var regionsFetchedAt: [String: Date] = [:]
    private var regionsLoading: Set<String> = []
    /// 上次写歌手地区输入用的汇总版本和时刻(这次运行里要过地区才有),判据同 `localStamps`。
    private var localRegionsStamp: (revision: Int, at: Date)?
    private var localRegionsVersion: Date?
    private var localRegionsToken: UUID?
    /// 写歌手地区输入串成一条:后一次等前一次写完、而且只有最新那一次真写(并发写时旧内容可能晚落盘盖掉新的)。
    private var localRegionsWrite: Task<Bool, Never>?
    private var onThisDayFetchedAt: Date?
    private var onThisDayDay: Date?
    private var onThisDayGeneration = 0
    private var epoch = 0
    private var user: String?
    private var saveTask: Task<Void, Never>?
    /// 专辑 / 歌曲榜合并前的原始行(本期、上一期),别名表变了按它重新合并。歌手榜交给引擎合并,不在这里。
    private var pools: [String: Pool] = [:]
    private var mergeTokens: [String: UUID] = [:]
    /// 各档歌曲统计的原始行(歌曲榜那 500 条,点开歌手时再往后取到 `artistTracksPool` 条),歌手展开行从这里归。
    private var recordings: [String: Recordings] = [:]
    private var artistTracksTokens: [String: UUID] = [:]
    /// 各档、各歌曲的录音 MBID(键 `歌手\u{1F}歌名`),展开行里的歌点开去 MusicBrainz 录音页。
    private var recordingMBIDs: [String: [String: String]] = [:]
    private var activityFetchedAt: [String: Date] = [:]
    private var activityLoading: Set<String> = []
    private var avatarRequested: Set<String> = []
    private var localCoversInputs: (keys: [String], cacheVersion: EnrichCacheReader.ContentVersion)?
    /// 本机算过的榜(键同 `charts`):算时的汇总版本和时刻。汇总换了版、超过 `localTTL`、服务端补来新行、别名表换代时重算。
    private var localStamps: [String: (revision: Int, at: Date)] = [:]
    private var localTokens: [String: UUID] = [:]
    /// 服务端统计的原始行(键同 `charts`),本机算榜时只拿来补 MBID、封面。
    private var serverRows: [String: [ListenBrainzStats.Row]] = [:]
    /// 补号表落盘的那份(键是统计种类):手上各档的原始行接上回落盘的,重启后先用它补,服务端那份回来再换。见 12 章决策 142。
    private var storedServerRows: [String: [ListenBrainzLocalCharts.StoredRow]] = [:]
    /// 服务端口径歌手榜合并前的原始行(本期、上一期):「全部」档晚到时按它重并、换上同一个显示名。
    private var artistPools: [String: Pool] = [:]
    /// 手上的榜是本机算的(汇总没了要退回服务端统计时清掉它们)。
    private var showingLocal = false

    struct Pool: Sendable {
        let kind: ListeningChartKind
        let current: [ListenBrainzStats.Row]
        let previous: [ListenBrainzStats.Row]?
        /// 定显示名用的「全部」档原始行(本机算榜的非全部档才有,见 `ChartMerge.chart` 的 `names`)。
        var names: [ListenBrainzStats.Row]? = nil
    }

    private struct Recordings {
        let rows: [ListenBrainzStats.Row]
        let complete: Bool
        let fetchedAt: Date
        let lastUpdated: Date?
    }

    /// 歌手展开行最多从前多少首歌里归(`recordings` 的 `all_time` 只有前 1000 首)。
    static let artistTracksPool = 1000
    /// 合并口径的版本:缓存里的榜单不是这一版合并出来的就不用(打开时照常重取)。
    static let chartsVersion = 5
    /// 本机算的滚动窗口跟着时间走:同一版汇总算过超过这么久,再打开时重算。
    static let localTTL: TimeInterval = 10 * 60

    private static let cacheURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-charts-cache.json")
    /// 那年今日、点开那一天往回最多翻几页(每页 1000 条)。
    private static let dayMaxPages = 5

    init(owner: ListenBrainzStatsService) {
        self.owner = owner
    }

    static func key(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> String { "\(kind.rawValue)|\(period.rawValue)" }

    static func parse(_ key: String) -> (kind: ListeningChartKind, period: ListeningChartPeriod)? {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = ListeningChartKind(rawValue: parts[0]),
              let period = ListeningChartPeriod(rawValue: parts[1]) else { return nil }
        return (kind, period)
    }

    /// 收听历史汇总建成、带逐次收听了:三张榜、卡底合计、歌手展开都按本机历史算。见 12 章决策 139。
    var localMode: Bool { !debugComputing && owner.history.ready && owner.history.detailReady }

    // MARK: - 账号

    /// 账号变了(连上、断开、换人、换上假服务器):清空,换上新账号的缓存。
    func accountChanged(user next: String?) {
        epoch += 1
        user = next
        saveTask?.cancel()
        charts = [:]
        windows = [:]
        meta = [:]
        computing = []
        loading = []
        failed = []
        regions = [:]
        regionsMeta = [:]
        regionsComputing = []
        regionsFailed = []
        regionsLoading = []
        resetLocalRegions()
        onThisDay = nil
        onThisDayOutcome = .pending
        onThisDayUpdatedAt = nil
        dayListens = [:]
        fetchedAt = [:]
        regionsFetchedAt = [:]
        onThisDayFetchedAt = nil
        onThisDayDay = nil
        activity = [:]
        artistTracks = [:]
        artistTracksLoading = []
        artistTracksFailed = []
        localCovers = [:]
        localCoversInputs = nil
        pools = [:]
        mergeTokens = [:]
        recordings = [:]
        artistTracksTokens = [:]
        recordingMBIDs = [:]
        activityFetchedAt = [:]
        activityLoading = []
        localComputing = []
        localListens = [:]
        localStamps = [:]
        localTokens = [:]
        serverRows = [:]
        storedServerRows = [:]
        artistPools = [:]
        showingLocal = false
        guard let next, owner.persists else { return }
        let e = epoch
        let url = Self.cacheURL
        Task.detached(priority: .utility) { [weak self] in
            let cache = FileIO.read(url).flatMap { FileIO.decodeJSON(Cache.self, from: $0, source: url) }
            await self?.apply(cache, user: next, epoch: e)
        }
    }

    private struct Cache: Codable {
        var user: String
        var charts: [String: [ListeningChartEntry]]
        var windows: [String: ListeningChartWindow]
        var meta: [String: ListenBrainzStats.Meta]
        var regions: [String: ArtistRegions.Period]
        var regionsMeta: [String: ListenBrainzStats.Meta]
        var onThisDay: ListeningOnThisDay?
        var onThisDayDay: Date?
        var onThisDayUpdatedAt: Date?
        /// 下面几样是后加的,老缓存没有。
        var chartsVersion: Int?
        var activity: [String: ListenBrainzStats.Activity]?
        var artistAvatars: [String: URL]?
        var localListens: [String: Int]?
        var serverRows: [String: [ListenBrainzLocalCharts.StoredRow]]?
    }

    private func apply(_ cache: Cache?, user: String, epoch e: Int) {
        guard e == epoch, let cache, cache.user == user else { return }
        // 刷新先到的不拿旧的盖。合并口径不是这一版的榜单不用。
        let mergedCurrent = cache.chartsVersion == Self.chartsVersion
        for (k, v) in cache.charts where charts[k] == nil && mergedCurrent {
            charts[k] = v
            if let w = cache.windows[k] { windows[k] = w }
            if let m = cache.meta[k] { meta[k] = m }
        }
        for (k, v) in cache.localListens ?? [:] where localListens[k] == nil && mergedCurrent { localListens[k] = v }
        var restored = false
        for (k, v) in cache.serverRows ?? [:] where storedServerRows[k] == nil && !v.isEmpty {
            storedServerRows[k] = v
            restored = true
        }
        for (k, v) in cache.activity ?? [:] where activity[k] == nil { activity[k] = v }
        for (k, v) in cache.artistAvatars ?? [:] where artistAvatars[k] == nil { artistAvatars[k] = v }
        for (k, v) in cache.regions where regions[k] == nil {
            regions[k] = v
            if let m = cache.regionsMeta[k] { regionsMeta[k] = m }
        }
        if onThisDay == nil, let o = cache.onThisDay, let day = cache.onThisDayDay,
           Calendar.current.isDate(day, inSameDayAs: Date()) {
            onThisDay = o
            onThisDayDay = day
            onThisDayUpdatedAt = cache.onThisDayUpdatedAt
            onThisDayOutcome = .loaded
        }
        // 缓存里的榜(停播页、灵动岛先读到的就是它)按落盘的补号表重算一遍,不等界面点到那一档。
        if localMode {
            for key in Set(localStamps.keys).union(charts.keys) { refreshLocal(key: key, force: restored || localStamps[key] == nil) }
            prefetchServerRowsIfMissing()
        }
        prewarmCachedImages()
    }

    /// 缓存装回的榜单首屏、头像、那年今日的图提前解码进内存(同 Last.fm 快照),打开榜单卡时不先画一帧占位。
    private func prewarmCachedImages() {
        var urls: [URL] = []
        for key in charts.keys.sorted() {
            for e in charts[key]?.prefix(ChartVisibleRows.initial) ?? [] {
                if let u = e.imageURL { urls.append(u) }
                if e.detail.isEmpty, let u = avatar(for: e) { urls.append(u) }
            }
        }
        urls += onThisDay?.top.compactMap(\.track.imageURL) ?? []
        ImageMemoryCache.shared.prewarm(urls)
    }

    private func scheduleSave() {
        guard owner.persists, let user, !debugComputing else { return }
        let cache = Cache(user: user, charts: charts, windows: windows, meta: meta, regions: regions, regionsMeta: regionsMeta,
                          onThisDay: onThisDayOutcome == .loaded ? onThisDay : nil, onThisDayDay: onThisDayDay,
                          onThisDayUpdatedAt: onThisDayUpdatedAt, chartsVersion: Self.chartsVersion, activity: activity,
                          artistAvatars: artistAvatars, localListens: localListens,
                          serverRows: storedServerRows.isEmpty ? nil : storedServerRows)
        LastfmStatsService.shared.writePlatformPagesWanted()
        saveTask?.cancel()
        let url = Self.cacheURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let data = try? JSONEncoder().encode(cache) else { return }
            _ = FileIO.write(data, to: url)
        }
    }

    // MARK: - 榜单

    func refreshChart(kind: ListeningChartKind, period: ListeningChartPeriod, force: Bool = false) {
        let key = Self.key(kind, period)
        // 本机算榜时服务端只取当期(补 MBID、封面),不取上一期、不取收听合计。
        let local = localMode
        if local { refreshLocal(key: key, force: force) } else { refreshActivity(period, force: force) }
        // 切到一档还新鲜的歌手榜也补头像(同 Last.fm 那份)。
        if kind == .artists, let entries = charts[key] { resolveAvatars(Array(entries.prefix(ChartVisibleRows.initial))) }
        fetchServerChart(kind: kind, period: period, force: force)
    }

    /// 取一档服务端统计:服务端口径时出榜,本机口径时只补号。重取判据见 `ListenBrainzStats.needsRefetch`。
    private func fetchServerChart(kind: ListeningChartKind, period: ListeningChartPeriod, force: Bool = false) {
        let key = Self.key(kind, period)
        let local = localMode
        guard !debugComputing, let ep = owner.endpoint, !loading.contains(key),
              let entity = ListenBrainzStats.Entity(chartKind: kind.rawValue),
              let range = ListenBrainzStats.range(forPeriod: period.rawValue) else { return }
        if !force, !ListenBrainzStats.needsRefetch(fetchedAt: fetchedAt[key], lastUpdated: meta[key]?.lastUpdated, now: Date()) {
            return
        }
        fetchedAt[key] = Date()
        loading.insert(key)
        let e = epoch
        let limiter = owner.limiter
        // 三种榜都先合并再取前几十行,原始行取得比露出的多(同 Last.fm):专辑 / 歌曲榜同一首歌的另一种写法常排在一两百名开外,
        // 取到 ChartMerge.poolLimit;歌手榜交给引擎,取 artistPoolCount。
        let count = kind == .artists ? ListenBrainzStats.artistPoolCount : ChartMerge.poolLimit
        // 本机口径时服务端那份只补号,排在前台请求后面。
        let priority: ListenBrainzRateLimiter.Priority = local ? .background : .foreground
        Task { [weak self] in
            let current = await Self.fetchPages(ep, entity: entity, range: range, upTo: count, limiter: limiter, priority: priority)
            var previous: Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError>?
            if !local, case .success(.ready) = current.map(\.outcome), let prev = range.previous {
                previous = await Self.fetchPages(ep, entity: entity, range: prev, upTo: count, limiter: limiter, priority: priority).map(\.outcome)
            }
            await self?.finishChart(key: key, kind: kind, period: period, current: current, previous: previous, epoch: e)
        }
    }

    /// 从 `offset` 起一页页取(一页最多 `ListenBrainzStats.maxCount` 条),取到 `upTo` 条、某页不满或到了总数为止。
    /// `complete` = 这一档取全了。第一页没取到照实返回;后面的页没取到,返回已经到手的、`complete` 为 false。
    nonisolated static func fetchPages(_ ep: ListenBrainzEndpoint, entity: ListenBrainzStats.Entity, range: ListenBrainzStats.Range,
                                       upTo: Int, offset start: Int = 0, limiter: ListenBrainzRateLimiter,
                                       priority: ListenBrainzRateLimiter.Priority = .foreground) async
        -> Result<(outcome: ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, complete: Bool), ListenBrainzStatsService.FetchError> {
        var rows: [ListenBrainzStats.Row] = []
        var meta: ListenBrainzStats.Meta?
        var offset = start
        func partial() -> (outcome: ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, complete: Bool)? {
            meta.map { (.ready(ListenBrainzStats.Chart(rows: rows, meta: $0)), false) }
        }
        while offset < upTo {
            let n = min(ListenBrainzStats.maxCount, upTo - offset)
            switch await fetchChart(ep, entity: entity, range: range, count: n, offset: offset, limiter: limiter, priority: priority) {
            case .failure(let error):
                return partial().map { .success($0) } ?? .failure(error)
            case .success(.computing):
                return .success(partial() ?? (.computing, false))
            case .success(.ready(let page)):
                if meta == nil { meta = page.meta }
                rows += page.rows
                offset += n
                let reachedTotal = page.meta.total.map { offset >= $0 } ?? false
                if page.rows.count < n || reachedTotal {
                    return .success((.ready(ListenBrainzStats.Chart(rows: rows, meta: meta ?? page.meta)), true))
                }
            }
        }
        return .success(partial() ?? (.computing, false))
    }

    private nonisolated static func fetchChart(_ ep: ListenBrainzEndpoint, entity: ListenBrainzStats.Entity,
                                               range: ListenBrainzStats.Range, count: Int, offset: Int = 0,
                                               limiter: ListenBrainzRateLimiter,
                                               priority: ListenBrainzRateLimiter.Priority = .foreground) async
        -> Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError> {
        var request = URLRequest(url: ListenBrainzStats.chartURL(root: ep.root, user: ep.user, entity: entity, range: range, count: count,
                                                                 offset: offset)
            ?? URL(fileURLWithPath: "/"))
        request.timeoutInterval = 20
        switch await ListenBrainzStatsService.send(request, operation: "stats-\(entity.rawValue)", limiter: limiter, priority: priority) {
        case .failure(let e): return .failure(e)
        case .success(let r):
            guard (200..<300).contains(r.status) else { return .failure(.http(r.status)) }
            guard let outcome = ListenBrainzStats.parseChart(r.data, status: r.status, entity: entity) else { return .failure(.unreadable) }
            return .success(outcome)
        }
    }

    private func finishChart(key: String, kind: ListeningChartKind, period: ListeningChartPeriod,
                             current: Result<(outcome: ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, complete: Bool),
                                             ListenBrainzStatsService.FetchError>,
                             previous: Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError>?,
                             epoch e: Int) async {
        guard e == epoch else { return }
        guard !debugComputing else {
            loading.remove(key)
            return
        }
        var serverChanged = false
        if case .success(.ready(let chart)) = current.map(\.outcome) {
            serverChanged = serverRows[key] != chart.rows
            serverRows[key] = chart.rows
            storeServerRows(kind: kind)
        }
        if localMode {
            loading.remove(key)
            guard case .success(.ready(let chart)) = current.map(\.outcome) else { return }
            meta[key] = chart.meta
            // 补 MBID、封面的表是同一种统计各档的并集,歌手展开行的录音 MBID 来自歌曲统计。服务端那份没变就不重算
            // (每次重取都强制重算同一种统计的各档,榜单页开着时是白算一遍)。
            guard serverChanged else { scheduleSave(); return }
            for k in localStamps.keys where kind == .tracks || k.hasPrefix(kind.rawValue + "|") { refreshLocal(key: k, force: true) }
            scheduleSave()
            return
        }
        switch current.map(\.outcome) {
        case .failure:
            loading.remove(key)
            failed.insert(key)
            logger.notice("listenbrainz: chart fetch failed key=\(key, privacy: .public)")
        case .success(.computing):
            loading.remove(key)
            failed.remove(key)
            computing.insert(key)
            charts[key] = nil
            windows[key] = nil
            meta[key] = nil
        case .success(.ready(let chart)):
            var prevChart: ListenBrainzStats.Chart?
            if case .success(.ready(let p))? = previous { prevChart = p }
            var entries: [ListeningChartEntry]
            if kind == .artists {
                let token = UUID()
                mergeTokens[key] = token
                let enginePath = LyrimusePaths.bundledEnginePath
                let (current, previousRows) = (chart.rows, prevChart?.rows)
                artistPools[key] = Pool(kind: .artists, current: current, previous: previousRows)
                let naming = serverArtistNaming(key: key)
                let merged = await Task.detached(priority: .userInitiated) {
                    Self.mergedArtistEntries(current: current, previous: previousRows, names: naming.names, index: naming.index,
                                             enginePath: enginePath)
                }.value
                guard e == epoch, !debugComputing, !localMode, mergeTokens[key] == token else {
                    if e == epoch { loading.remove(key) }
                    return
                }
                if let merged {
                    entries = merged
                } else {
                    // 引擎没跑成(同 Last.fm 那份的退路):照原始行出榜,不盖新鲜戳,下次打开再取、再合并。
                    entries = Array(Self.entries(chart, previous: prevChart, kind: kind).prefix(ChartVisibleRows.fetchLimit))
                    fetchedAt[key] = nil
                }
            } else {
                let pool = Pool(kind: kind, current: chart.rows, previous: prevChart?.rows)
                pools[key] = pool
                if kind == .tracks, case .success(let fetched) = current {
                    recordings[period.rawValue] = Recordings(rows: chart.rows, complete: fetched.complete, fetchedAt: Date(),
                                                             lastUpdated: chart.meta.lastUpdated)
                }
                let token = UUID()
                mergeTokens[key] = token
                entries = await Task.detached(priority: .userInitiated) { Self.mergedEntries(pool) }.value
                guard e == epoch, !debugComputing, !localMode, mergeTokens[key] == token else {
                    if e == epoch { loading.remove(key) }
                    return
                }
            }
            loading.remove(key)
            failed.remove(key)
            computing.remove(key)
            charts[key] = entries
            meta[key] = chart.meta
            if let p = prevChart, let from = p.meta.from, let to = p.meta.to {
                windows[key] = ListeningChartWindow(from: from, to: to, listens: p.listens)
            } else {
                windows[key] = nil
            }
            if kind == .artists { resolveAvatars(Array(entries.prefix(ChartVisibleRows.initial))) }
            if kind != .albums { recomputeArtistTracks(period.rawValue) }
            if key == Self.key(.artists, .overall) {
                for (k, pool) in artistPools where k != key { remergeServerArtists(key: k, pool: pool) }
            }
            owner.refreshAppLinks()
            scheduleSave()
        }
    }

    /// 服务端口径歌手榜定名:显示名按「全部」档定、各档沿用(同本机算榜,决策 141),规范名取同一位歌手带 MBID 那一行的写法
    /// (全部档在前)。手上还没有全部档就排一次,回来后其它档重并。见 12 章决策 142。
    private func serverArtistNaming(key: String) -> (names: [ListenBrainzStats.Row]?, index: [String: ListenBrainzLocalCharts.Enrichment]) {
        let overallKey = Self.key(.artists, .overall)
        let overall = serverRows[overallKey]
        if overall == nil, key != overallKey { fetchServerChart(kind: .artists, period: .overall) }
        let names = key == overallKey ? nil : overall.map { Array($0.prefix(ListenBrainzStats.artistPoolCount)) }
        let index = ListenBrainzLocalCharts.serverIndex(kind: ListeningChartKind.artists.rawValue,
                                                        rows: [overall ?? [], serverRows[key] ?? []])
        return (names, index)
    }

    /// 「全部」档晚到:手上服务端口径的歌手榜按它重并,换上同一个显示名。引擎没跑成就留着原来那份。
    private func remergeServerArtists(key: String, pool: Pool) {
        guard let (_, period) = Self.parse(key) else { return }
        let naming = serverArtistNaming(key: key)
        let token = UUID()
        mergeTokens[key] = token
        let e = epoch
        let enginePath = LyrimusePaths.bundledEnginePath
        Task { [weak self] in
            let merged = await Task.detached(priority: .utility) {
                Self.mergedArtistEntries(current: pool.current, previous: pool.previous, names: naming.names, index: naming.index,
                                         enginePath: enginePath)
            }.value
            guard let self, let merged, e == self.epoch, !self.debugComputing, !self.localMode, self.mergeTokens[key] == token,
                  self.charts[key] != merged else { return }
            self.charts[key] = merged
            self.resolveAvatars(Array(merged.prefix(ChartVisibleRows.initial)))
            self.recomputeArtistTracks(period.rawValue)
            self.owner.refreshAppLinks()
            self.scheduleSave()
        }
    }

    /// 一种统计的补号表落盘那份跟着手上的原始行换(全部档在前),上回落盘的接在后面、按条数封顶。
    private func storeServerRows(kind: ListeningChartKind) {
        let lists = ListeningChartPeriod.allCases.reversed().compactMap { serverRows[Self.key(kind, $0)] }
        let limit = ListeningChartPeriod.allCases.count * (kind == .artists ? ListenBrainzStats.artistPoolCount : ChartMerge.poolLimit)
        storedServerRows[kind.rawValue] = ListenBrainzLocalCharts.storedServerRows(lists, previous: storedServerRows[kind.rawValue] ?? [],
                                                                                   limit: limit)
    }

    /// 本机口径下某一种统计一份补号行都没有(刚升级、从没打开过那一种):后台取一次那一种「全部」档的服务端统计,不等界面点到。
    /// 手上有歌手榜就连歌曲统计一起补:歌手展开行的录音 MBID 来自它。
    private func prefetchServerRowsIfMissing() {
        guard localMode else { return }
        var kinds = Set(charts.keys.compactMap { Self.parse($0)?.kind })
        if kinds.contains(.artists) { kinds.insert(.tracks) }
        for kind in ListeningChartKind.allCases where kinds.contains(kind) {
            let live = ListeningChartPeriod.allCases.contains { serverRows[Self.key(kind, $0)] != nil }
            if !live, (storedServerRows[kind.rawValue] ?? []).isEmpty { fetchServerChart(kind: kind, period: .overall) }
        }
    }

    /// 专辑 / 歌曲榜合并后取前 `ChartVisibleRows.fetchLimit` 行。封面取显示的写法的 Cover Art Archive 封面,它没有就取并进来的写法的;
    /// 行里都没有 MBID、封面时按 `index`(本机算榜时服务端统计那张表)补。
    nonisolated static func mergedEntries(_ pool: Pool, index: [String: ListenBrainzLocalCharts.Enrichment] = [:]) -> [ListeningChartEntry] {
        let key: ChartMerge.KeyMemo = pool.kind == .albums ? .albums() : .songs()
        return ListenBrainzStats.mergedChart(current: pool.current, previous: pool.previous, limit: ChartVisibleRows.fetchLimit, key: key,
                                             names: pool.names)
            .enumerated().map { i, r in
                let extra = r.mbid == nil && r.caaReleaseMBID == nil
                    ? ListenBrainzLocalCharts.enrichment(kind: pool.kind.rawValue, artist: r.artist, name: r.name, variants: r.variants,
                                                         index: index)
                    : nil
                return ListeningChartEntry(rank: i + 1, name: r.name, detail: r.artist, playcount: r.count,
                                           imageURL: ListenBrainzReadAPI.coverURL(caaReleaseMBID: r.caaReleaseMBID ?? extra?.caaReleaseMBID),
                                           previousRank: r.previousRank, variants: r.variants.isEmpty ? nil : r.variants,
                                           mbid: r.mbid ?? extra?.mbid)
            }
    }

    // MARK: - 本机算榜

    struct LocalInput: Sendable {
        let aggregate: ListenBrainzHistory.Aggregate
        let kind: ListeningChartKind
        let period: ListeningChartPeriod
        let now: Date
        /// 服务端同一种统计各档的原始行,全部档在前。
        let server: [[ListenBrainzStats.Row]]
        /// 服务端各档歌曲统计的原始行,给展开行里的歌补录音 MBID。
        let serverTracks: [[ListenBrainzStats.Row]]
        let enginePath: String
    }

    struct LocalBuild: Sendable {
        let entries: [ListeningChartEntry]
        let window: ListeningChartWindow?
        let listens: Int
        /// 这一档全部的歌曲行(带上服务端同名那一行的录音 MBID),歌手展开从这里归。
        let tracks: [ListenBrainzStats.Row]
        let engineFailed: Bool
    }

    /// 一档榜按本机收听历史算:专辑 / 歌曲取前 `ChartMerge.poolLimit` 行合并,歌手取前 `artistPoolCount` 行交给引擎合并(合唱归首位);
    /// 上一期同样取、同样并,名次升降跟它比;上一期一次收听都没有(本机历史没那么长)同 Last.fm 不比,全部档没有上一期。
    /// 显示名按「全部」档定、各档沿用(全部档自己取)。阻塞到引擎子进程退出,别在主线程上调。见 12 章决策 141。
    nonisolated static func buildLocal(_ i: LocalInput) -> LocalBuild {
        let t = ListenBrainzLocalCharts.period(i.aggregate, period: i.period.rawValue, now: i.now)
        let comparable = t.comparablePrevious
        let overall = i.period == .overall ? nil : ListenBrainzLocalCharts.tally(i.aggregate, after: nil, through: nil)
        let index = ListenBrainzLocalCharts.serverIndex(kind: i.kind.rawValue, rows: i.server)
        var engineFailed = false
        let entries: [ListeningChartEntry]
        if i.kind == .artists {
            func pool(_ tally: ListenBrainzLocalCharts.Tally) -> [ListenBrainzStats.Row] {
                ListenBrainzLocalCharts.withMBIDs(Array(tally.artists.prefix(ListenBrainzStats.artistPoolCount)), kind: i.kind.rawValue,
                                                  index: index)
            }
            let current = pool(t.current)
            let previous = comparable.map(pool)
            if let merged = mergedArtistEntries(current: current, previous: previous, names: overall.map(pool), index: index,
                                                enginePath: i.enginePath) {
                entries = merged
            } else {
                engineFailed = true
                entries = Array(rowEntries(current, previous: previous, kind: .artists).prefix(ChartVisibleRows.fetchLimit))
            }
        } else {
            let pool = Pool(kind: i.kind, current: Array(t.current.rows(i.kind.rawValue).prefix(ChartMerge.poolLimit)),
                            previous: comparable.map { Array($0.rows(i.kind.rawValue).prefix(ChartMerge.poolLimit)) },
                            names: overall.map { Array($0.rows(i.kind.rawValue).prefix(ChartMerge.poolLimit)) })
            entries = mergedEntries(pool, index: index)
        }
        var ids: [String: String] = [:]
        for rows in i.serverTracks {
            for r in rows { if let m = r.mbid, ids[r.artist + "\u{1F}" + r.name] == nil { ids[r.artist + "\u{1F}" + r.name] = m } }
        }
        let tracks = ids.isEmpty ? t.current.tracks : t.current.tracks.map { r in
            ids[r.artist + "\u{1F}" + r.name].map { ListenBrainzStats.Row(name: r.name, artist: r.artist, count: r.count, mbid: $0) } ?? r
        }
        var window: ListeningChartWindow?
        if let previous = t.previous, let from = t.previousFrom, let to = t.previousTo {
            window = ListeningChartWindow(from: from, to: to, listens: previous.listens)
        }
        return LocalBuild(entries: entries, window: window, listens: t.current.listens, tracks: tracks, engineFailed: engineFailed)
    }

    /// 本机算一档榜(后台算,晚到的旧结果丢掉)。同一版汇总、`localTTL` 以内算过的不重算;`force` 给服务端补来新行、别名表换代。
    /// 引擎没跑成时照原始行出榜,不记这次,下次打开再算。
    private func refreshLocal(key: String, force: Bool = false) {
        guard localMode, let (kind, period) = Self.parse(key) else { return }
        let history = owner.history
        if !force, let s = localStamps[key], s.revision == history.revision, Date().timeIntervalSince(s.at) < Self.localTTL { return }
        localStamps[key] = (history.revision, Date())
        let token = UUID()
        localTokens[key] = token
        localComputing.insert(key)
        let e = epoch
        let input = LocalInput(aggregate: history.merged, kind: kind, period: period, now: Date(),
                               server: serverLists(kind),
                               serverTracks: serverLists(.tracks),
                               enginePath: LyrimusePaths.bundledEnginePath)
        Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { Self.buildLocal(input) }.value
            guard let self, e == self.epoch, self.localTokens[key] == token else { return }
            self.localComputing.remove(key)
            guard self.localMode else { return }
            self.showingLocal = true
            if built.engineFailed { self.localStamps[key] = nil }
            self.computing.remove(key)
            self.failed.remove(key)
            if self.charts[key] != built.entries { self.charts[key] = built.entries }
            self.windows[key] = built.window
            self.localListens[period.rawValue] = built.listens
            let p = period.rawValue
            if self.recordings[p]?.rows != built.tracks || self.recordings[p]?.lastUpdated != nil {
                self.recordings[p] = Recordings(rows: built.tracks, complete: true, fetchedAt: Date(), lastUpdated: nil)
                self.recomputeArtistTracks(p)
            } else if kind == .artists {
                self.recomputeArtistTracks(p)
            }
            if kind == .artists { self.resolveAvatars(Array(built.entries.prefix(ChartVisibleRows.initial))) }
            self.owner.refreshAppLinks()
            self.scheduleSave()
        }
    }

    /// 歌手行补 MBID、规范名用的表(同本机算歌手榜那一份),停播页「你的常听」用。
    func artistServerIndex() -> [String: ListenBrainzLocalCharts.Enrichment] {
        ListenBrainzLocalCharts.serverIndex(kind: ListeningChartKind.artists.rawValue, rows: serverLists(.artists))
    }

    /// 补号用的服务端行:手上各档(全部档在前),落盘那份垫在最后。
    private func serverLists(_ kind: ListeningChartKind) -> [[ListenBrainzStats.Row]] {
        ListeningChartPeriod.allCases.reversed().compactMap { serverRows[Self.key(kind, $0)] }
            + [(storedServerRows[kind.rawValue] ?? []).map(\.row)]
    }

    /// 收听历史汇总换了一版(建成、尾段刷新、删除、重建):算过、手上有的榜按新汇总重算;汇总没了(换账号之外的重建、失败)
    /// 而手上是本机算的榜,清掉、退回服务端统计,手上有过的档重新取。
    func historyChanged() {
        if localMode {
            if !showingLocal {
                // 刚建成:手上服务端那份的展开行、合并池不再用。
                recordings = [:]
                artistTracks = [:]
                recordingMBIDs = [:]
                pools = [:]
                artistPools = [:]
            }
            for key in Set(localStamps.keys).union(charts.keys) { refreshLocal(key: key) }
            if localRegionsStamp != nil { refreshLocalRegions(force: false) }
            prefetchServerRowsIfMissing()
            return
        }
        if !localRegions.isEmpty || localRegionsStamp != nil {
            resetLocalRegions()
            regionsFetchedAt = [:]
        }
        guard showingLocal, !debugComputing else { return }
        showingLocal = false
        let keys = Array(charts.keys)
        charts = [:]
        windows = [:]
        localListens = [:]
        localStamps = [:]
        localTokens = [:]
        localComputing = []
        recordings = [:]
        artistTracks = [:]
        recordingMBIDs = [:]
        fetchedAt = [:]
        activityFetchedAt = [:]
        for key in keys {
            if let (kind, period) = Self.parse(key) { refreshChart(kind: kind, period: period) }
        }
    }

    /// 歌手榜交给引擎 `top-artists -stdin` 按 Last.fm 歌手榜同一套判据合并(`artistMergeGroups`,判据只在引擎里),取前
    /// `ChartVisibleRows.fetchLimit` 行;各行带上并进来的写法和 MBID,歌手展开按它们归歌。引擎没跑成、回包认不出时 nil。
    /// `names` 是定显示名的「全部」档原始行,`index` 给各行带上服务端规范名(显示名也由引擎挑)。
    /// 阻塞到子进程退出,别在主线程上调。见 12 章决策 134。
    nonisolated static func mergedArtistEntries(current: [ListenBrainzStats.Row], previous: [ListenBrainzStats.Row]?,
                                                names: [ListenBrainzStats.Row]? = nil,
                                                index: [String: ListenBrainzLocalCharts.Enrichment] = [:],
                                                enginePath: String) -> [ListeningChartEntry]? {
        guard let input = ListenBrainzStats.artistMergeInput(current: current, previous: previous, names: names,
                                                             canonical: { ListenBrainzLocalCharts.canonicalArtistName($0, index: index) }),
              let result = ProcessRunner.run(enginePath, ["top-artists", "-stdin", "-limit", String(ChartVisibleRows.fetchLimit)],
                                             timeout: 25, environment: LyrimusePaths.engineProcessEnvironment(), captureStderr: true,
                                             input: input)
        else { return nil }
        guard result.succeeded, let rows = ListenBrainzStats.parseArtistMerge(result.stdout, current: current) else {
            logger.notice("listenbrainz: top-artists -stdin failed (exit \(result.status)): \(String(result.stderrText.prefix(300)), privacy: .public)")
            return nil
        }
        return rows.enumerated().map { i, r in
            ListeningChartEntry(rank: i + 1, name: r.name, detail: "", playcount: r.count, imageURL: nil, previousRank: r.previousRank,
                                mbid: r.mbid, artistNames: r.names.count > 1 ? r.names : nil,
                                artistMBIDs: r.mbids.count > 1 ? r.mbids : nil)
        }
    }

    /// 引擎合并歌手用的证据变了(移除自定义歌词来源时,从它自报的署名推出来的歌手别名没了),同 Last.fm 那边的
    /// `LastfmStatsService.mergedArtistChartsWentStale`:本机算榜时算过的歌手档重算,服务端口径的歌手档按手上的原始行重新交给
    /// 引擎合并。专辑、歌曲榜不经引擎合并,不动。见 12 章决策 157。
    func artistMergeWentStale() {
        if localMode {
            for key in localStamps.keys where Self.parse(key)?.kind == .artists { refreshLocal(key: key, force: true) }
            return
        }
        for (key, pool) in artistPools { remergeServerArtists(key: key, pool: pool) }
    }

    /// 别名表变了:本机算榜时算过的档重算;否则专辑 / 歌曲榜按手上的原始行重新合并,歌手展开行重新归。只有这次运行里取过的才有原始行。
    func aliasTablesChanged() {
        if localMode {
            for key in localStamps.keys { refreshLocal(key: key, force: true) }
            if localRegionsStamp != nil { refreshLocalRegions(force: true) }
            return
        }
        for (key, pool) in pools {
            let token = UUID()
            mergeTokens[key] = token
            let e = epoch
            Task { [weak self] in
                let entries = await Task.detached(priority: .utility) { Self.mergedEntries(pool) }.value
                guard let self, e == self.epoch, !self.localMode, self.mergeTokens[key] == token, self.charts[key] != entries else { return }
                self.charts[key] = entries
                self.owner.refreshAppLinks()
                self.scheduleSave()
            }
        }
        for period in recordings.keys { recomputeArtistTracks(period) }
    }

    // MARK: - 收听合计

    /// 一档的收听合计(`listening-activity`),重取判据同榜单。
    func refreshActivity(_ period: ListeningChartPeriod, force: Bool = false) {
        let p = period.rawValue
        guard !debugComputing, let ep = owner.endpoint, !activityLoading.contains(p),
              let range = ListenBrainzStats.range(forPeriod: p) else { return }
        if !force, !ListenBrainzStats.needsRefetch(fetchedAt: activityFetchedAt[p], lastUpdated: activity[p]?.lastUpdated, now: Date()) {
            return
        }
        activityFetchedAt[p] = Date()
        activityLoading.insert(p)
        let e = epoch
        let limiter = owner.limiter
        Task { [weak self] in
            var request = URLRequest(url: ListenBrainzStats.activityURL(root: ep.root, user: ep.user, range: range) ?? URL(fileURLWithPath: "/"))
            request.timeoutInterval = 20
            let result = await ListenBrainzStatsService.send(request, operation: "stats-listening-activity", limiter: limiter)
            guard let self, e == self.epoch else { return }
            self.activityLoading.remove(p)
            guard !self.debugComputing, case .success(let r) = result, (200..<300).contains(r.status),
                  let outcome = ListenBrainzStats.parseActivity(r.data, status: r.status) else { return }
            switch outcome {
            case .computing: self.activity[p] = nil
            case .ready(let a): self.activity[p] = a
            }
            self.scheduleSave()
        }
    }

    /// 一档的收听合计。本机算榜时是窗口里的收听数(跟榜单同一份数据,同 Last.fm 不设下限)。之前:「全部」档用实时的收听总数
    /// (`ListenBrainzStats.overallListens`,跟统计卡「累计」对得上),其余档收听合计那份统计按这一档榜单的范围相加
    /// (`ListenBrainzStats.periodListens`);榜单取几种用最新算出来的那份比,手上几种榜已经数到的次数是合计的下限,比它小就不写。
    func listens(_ period: ListeningChartPeriod) -> Int? {
        if localMode { return localListens[period.rawValue] }
        let floor = ListeningChartKind.allCases.map { kind in
            ListenBrainzStats.listensFloor(entity: kind == .artists ? .artists : .recordings,
                                           counts: (charts[Self.key(kind, period)] ?? []).map(\.playcount))
        }.max() ?? 0
        if period == .overall, let total = owner.overview?.total {
            return ListenBrainzStats.overallListens(listenCount: total, floor: floor)
        }
        guard let a = activity[period.rawValue] else { return nil }
        let metas = ListeningChartKind.allCases.compactMap { meta[Self.key($0, period)] }
        guard let m = metas.max(by: { ($0.lastUpdated ?? .distantPast) < ($1.lastUpdated ?? .distantPast) }) else { return nil }
        return ListenBrainzStats.periodListens(activity: a, chart: m, floor: floor)
    }

    // MARK: - 歌手展开

    /// 歌手榜展开行要的歌。`full` = false 是看歌手榜时的预取:手上没有这一档的歌曲统计才取第 1 页;`full` = true 是点开一行时,
    /// 往后取到 `artistTracksPool` 条(手上歌曲榜那 500 条先拿来归,接着取后面的)。同一档同一时间只取一份;重取判据同榜单。
    func loadArtistTracks(period: ListeningChartPeriod, full: Bool, force: Bool = false) {
        let p = period.rawValue
        if localMode {
            // 本机算榜时这一档的歌全在手上(算榜时一起交出来),不取。
            if artistTracks[p] == nil {
                if recordings[p] != nil { recomputeArtistTracks(p) } else { refreshLocal(key: Self.key(.artists, period)) }
            }
            return
        }
        guard !debugComputing, let ep = owner.endpoint, let entries = charts[Self.key(.artists, period)], !entries.isEmpty,
              let range = ListenBrainzStats.range(forPeriod: p), !artistTracksLoading.contains(p) else { return }
        let have = recordings[p]
        let stale = have.map { ListenBrainzStats.needsRefetch(fetchedAt: $0.fetchedAt, lastUpdated: $0.lastUpdated, now: Date()) } ?? true
        let wanted = full ? Self.artistTracksPool : ListenBrainzStats.maxCount
        if !force, let have, !stale, have.complete || have.rows.count >= wanted {
            if artistTracks[p] == nil { recomputeArtistTracks(p) }
            return
        }
        let start = (force || stale) ? 0 : (have?.rows.count ?? 0)
        let kept = start == 0 ? [] : (have?.rows ?? [])
        artistTracksFailed.remove(p)
        artistTracksLoading.insert(p)
        let e = epoch
        let limiter = owner.limiter
        Task { [weak self] in
            let result = await Self.fetchPages(ep, entity: .recordings, range: range, upTo: wanted, offset: start, limiter: limiter)
            guard let self, e == self.epoch else { return }
            self.artistTracksLoading.remove(p)
            // 取的时候汇总建成、换成本机算榜了:本机那份录音是算榜时交出来的,别拿服务端的盖掉。
            guard !self.localMode else { return }
            switch result {
            case .success((.ready(let chart), let complete)):
                self.recordings[p] = Recordings(rows: kept + chart.rows, complete: complete, fetchedAt: Date(),
                                                lastUpdated: chart.meta.lastUpdated)
                self.recomputeArtistTracks(p)
            case .success((.computing, _)):
                if self.artistTracks[p] == nil { self.artistTracksFailed.insert(p) }
            case .failure:
                self.artistTracksFailed.insert(p)
                logger.notice("listenbrainz: artist tracks fetch failed period=\(p, privacy: .public)")
            }
        }
    }

    /// 按手上的歌曲统计重新归这一档歌手榜的展开行(后台算,晚到的旧结果丢掉)。
    private func recomputeArtistTracks(_ p: String) {
        guard let period = ListeningChartPeriod(rawValue: p), let entries = charts[Self.key(.artists, period)],
              let rec = recordings[p] else { return }
        let artists = entries.map {
            ListenBrainzStats.ChartArtist(name: $0.name, mbid: $0.mbid, names: $0.artistNames ?? [], mbids: $0.artistMBIDs ?? [])
        }
        let token = UUID()
        artistTracksTokens[p] = token
        let e = epoch
        Task { [weak self] in
            let (batch, ids) = await Task.detached(priority: .utility) { () -> (ArtistTracksBatch, [String: String]) in
                var ids: [String: String] = [:]
                for r in rec.rows { if let m = r.mbid, ids[r.artist + "\u{1F}" + r.name] == nil { ids[r.artist + "\u{1F}" + r.name] = m } }
                return (ListenBrainzStats.artistTracks(artists: artists, recordings: rec.rows, complete: rec.complete), ids)
            }.value
            guard let self, e == self.epoch, self.artistTracksTokens[p] == token else { return }
            self.recordingMBIDs[p] = ids
            if self.artistTracks[p] != batch { self.artistTracks[p] = batch }
        }
    }

    /// 展开行里一首歌的 MusicBrainz 录音页;没有录音 MBID 时按歌名 + 歌手去 MusicBrainz 搜。
    func artistTrackURL(period: ListeningChartPeriod, track: ArtistTopTracks.Track) -> URL? {
        ListenBrainzStats.pageOrSearchURL(entity: .recordings, mbid: recordingMBIDs[period.rawValue]?[track.artist + "\u{1F}" + track.name],
                                          name: track.name, artist: track.artist)
    }

    // MARK: - 头像、本机封面

    /// 一行歌手按哪几个名字找头像:显示名在前,再是并进来的写法(最多 `avatarNamesPerRow` 个)。
    nonisolated static func avatarNames(_ e: ListeningChartEntry) -> [String] {
        Array(([e.name] + (e.artistNames ?? [])).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .prefix(avatarNamesPerRow))
    }
    nonisolated static let avatarNamesPerRow = 3

    /// 一行歌手的头像:按 `avatarNames` 依次取第一个查到的。见 12 章决策 141。
    func avatar(for e: ListeningChartEntry) -> URL? {
        for n in Self.avatarNames(e) { if let u = artistAvatars[n] { return u } }
        return nil
    }

    /// 让引擎查这几行歌手的头像(按 `avatarNames`;已经有头像的行不再查别的写法)。
    func resolveAvatars(_ entries: [ListeningChartEntry]) {
        resolveAvatars(names: entries.filter { avatar(for: $0) == nil }.flatMap(Self.avatarNames))
    }

    /// 让引擎查一批歌手头像(同 Last.fm 那份:一个进程最多 10 个名字,几批依次跑;失败的名字下次再查)。
    func resolveAvatars(names: [String]) {
        let missing = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .filter { artistAvatars[$0] == nil && !avatarRequested.contains($0) }
        guard !missing.isEmpty, owner.endpoint != nil else { return }
        avatarRequested.formUnion(missing)
        let batches = stride(from: 0, to: missing.count, by: 10).map { Array(missing[$0..<min($0 + 10, missing.count)]) }
        let enginePath = LyrimusePaths.bundledEnginePath
        Task.detached(priority: .utility) { [weak self] in
            for batch in batches {
                let map = await LastfmStatsService.lookupAvatars(batch, enginePath: enginePath)
                await self?.avatarsArrived(map, batch: batch)
            }
        }
    }

    private func avatarsArrived(_ map: [String: URL]?, batch: [String]) {
        guard let map else {
            avatarRequested.subtract(batch)
            return
        }
        for (name, url) in map { artistAvatars[name] = url }
        scheduleSave()
    }

    /// 「显示更多」露出新的行时补头像(专辑 / 歌曲的封面是现成的地址,不用补)。
    func ensureChartImages(kind: ListeningChartKind, period: ListeningChartPeriod, from: Int, rows: Int) {
        guard kind == .artists, let entries = charts[Self.key(kind, period)], from < min(rows, entries.count) else { return }
        resolveAvatars(Array(entries[from..<min(rows, entries.count)]))
    }

    /// 没有 Cover Art Archive 封面的专辑 / 歌曲行按本机缓存补封面(查法同 Last.fm 那份,显示的写法查不到再按并进来的写法查)。
    /// 行和本机缓存都没变就不重算;本机缓存还没解过时交给后台解,解好再来。
    func refreshLocalCovers() {
        var wanted: [(key: String, kind: ListeningChartKind, spellings: [(artist: String, name: String)])] = []
        var seen = Set<String>()
        for (chartKey, entries) in charts {
            guard let kind = ListeningChartKind(rawValue: String(chartKey.prefix { $0 != "|" })), kind != .artists else { continue }
            for e in entries where e.imageURL == nil {
                let key = ChartAppLinksResolver.key(kind: kind, artist: e.detail, name: e.name)
                if seen.insert(key).inserted { wanted.append((key, kind, e.spellings)) }
            }
        }
        wanted.sort { $0.key < $1.key }
        let keys = wanted.map { w in w.key + w.spellings.dropFirst().map { "\u{1}" + $0.artist + "\u{2}" + $0.name }.joined() }
        let cacheVersion = EnrichCacheReader.decodedContentVersion
        if let last = localCoversInputs, last.keys == keys, last.cacheVersion == cacheVersion { return }
        if !wanted.isEmpty, EnrichCacheReader.prepareCoverLookupsInBackground({ [weak self] in self?.refreshLocalCovers() }) { return }
        localCoversInputs = (keys, cacheVersion)
        var out: [String: URL] = [:]
        for w in wanted {
            let url: URL? = w.kind == .tracks
                ? w.spellings.lazy.compactMap { EnrichCacheReader.coverURL(artist: $0.artist, title: $0.name, album: "") }.first
                : w.spellings.lazy.compactMap { EnrichCacheReader.albumCoverURL(artist: $0.artist, album: $0.name) }.first
            if let url { out[w.key] = url }
        }
        if out != localCovers { localCovers = out }
    }

    func localCover(kind: ListeningChartKind, entry e: ListeningChartEntry) -> URL? {
        localCovers[ChartAppLinksResolver.key(kind: kind, artist: e.detail, name: e.name)]
    }

    /// 回包的行 → 榜单的行:名次、上一期名次、专辑和歌曲的 Cover Art Archive 封面、MBID。
    static func entries(_ chart: ListenBrainzStats.Chart, previous: ListenBrainzStats.Chart?,
                        kind: ListeningChartKind) -> [ListeningChartEntry] {
        rowEntries(chart.rows, previous: previous?.rows, kind: kind)
    }

    nonisolated static func rowEntries(_ rows: [ListenBrainzStats.Row], previous: [ListenBrainzStats.Row]?,
                                       kind: ListeningChartKind) -> [ListeningChartEntry] {
        let ranks = ListenBrainzStats.previousRanks(current: rows, previous: previous)
        return rows.enumerated().map { i, row in
            ListeningChartEntry(rank: i + 1, name: row.name, detail: row.artist, playcount: row.count,
                                imageURL: kind == .artists ? nil : ListenBrainzReadAPI.coverURL(caaReleaseMBID: row.caaReleaseMBID),
                                previousRank: ranks[i], mbid: row.mbid)
        }
    }

    // MARK: - 歌手地区

    /// 卡上用的歌手地区:本机算榜、引擎那份已经出来时用它,之前(和没建成汇总时)用服务端的 artist-map。
    var shownRegions: [String: ArtistRegions.Period] { regionsLocal ? localRegions : regions }
    var regionsLocal: Bool { localMode && !localRegions.isEmpty }

    /// 卡片出现时、统计页每 2 分钟那一拍调。本机算榜时写引擎的输入、读它的结果,结果出来之前照旧取服务端那份垫着。
    func refreshRegions(force: Bool = false) {
        guard !debugComputing else { return }
        if localMode {
            refreshLocalRegions(force: force)
            readLocalRegions()
            if regionsLocal { return }
        }
        guard let ep = owner.endpoint else { return }
        for span in ListeningHours.Span.allCases {
            let key = ArtistRegions.period(for: span)
            guard !regionsLoading.contains(key) else { continue }
            if !force, !ListenBrainzStats.needsRefetch(fetchedAt: regionsFetchedAt[key], lastUpdated: regionsMeta[key]?.lastUpdated,
                                                       now: Date()) { continue }
            regionsFetchedAt[key] = Date()
            regionsLoading.insert(key)
            let e = epoch
            let limiter = owner.limiter
            let range = ListenBrainzStats.range(forSpan: span)
            Task { [weak self] in
                var request = URLRequest(url: ListenBrainzStats.artistMapURL(root: ep.root, user: ep.user, range: range)
                    ?? URL(fileURLWithPath: "/"))
                request.timeoutInterval = 30
                let result = await ListenBrainzStatsService.send(request, operation: "stats-artist-map", limiter: limiter, priority: .background)
                self?.finishRegions(key: key, result: result, epoch: e)
            }
        }
    }

    struct RegionsInput: Sendable {
        let aggregate: ListenBrainzHistory.Aggregate
        let user: String
        let now: Date
        /// 服务端各档歌手统计的原始行(全部档在前),补 MBID、规范名。
        let server: [[ListenBrainzStats.Row]]
        let url: URL
    }

    /// 本机算榜时歌手地区交给引擎的输入:三档(近 30 天 / 近一年 / 全部,窗口同榜单)各取本机歌手行前
    /// `artistRegionsPoolCount` 行,显示名按「全部」档定(同歌手榜)。同一版汇总、`localTTL` 以内写过的不重写;`force` 给别名表换代。
    /// 内容没变不写(引擎按文件修改时刻判断要不要重算);写了过一会儿读结果(引擎后台任务约 5 秒一拍,查国家另要时间)。
    private func refreshLocalRegions(force: Bool) {
        // 不落盘的实例(预览、调试)不写引擎读的那份输入。
        guard localMode, owner.persists, let user = owner.endpoint?.user else { return }
        let history = owner.history
        if !force, let s = localRegionsStamp, s.revision == history.revision, Date().timeIntervalSince(s.at) < Self.localTTL { return }
        localRegionsStamp = (history.revision, Date())
        let token = UUID()
        localRegionsToken = token
        let e = epoch
        let input = RegionsInput(aggregate: history.merged, user: user, now: Date(), server: serverLists(.artists),
                                 url: LyrimusePaths.cacheFile(ArtistRegions.listenBrainzInputFileName))
        let previous = localRegionsWrite
        let write = Task { [weak self] () -> Bool in
            _ = await previous?.value
            guard let self, e == self.epoch, self.localRegionsToken == token else { return false }
            return await Task.detached(priority: .utility) { Self.writeRegionsInput(input) }.value
        }
        localRegionsWrite = write
        Task { [weak self] in
            guard await write.value else { return }
            for delay in [8, 75] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, e == self.epoch, self.localRegionsToken == token else { return }
                self.readLocalRegions()
            }
        }
    }

    /// 写歌手地区输入,内容跟手上那份一样就不写。返回写了没有。
    nonisolated static func writeRegionsInput(_ i: RegionsInput) -> Bool {
        let index = ListenBrainzLocalCharts.serverIndex(kind: ListeningChartKind.artists.rawValue, rows: i.server)
        func pool(_ t: ListenBrainzLocalCharts.Tally, _ limit: Int) -> [ListenBrainzStats.Row] {
            ListenBrainzLocalCharts.withMBIDs(Array(t.artists.prefix(limit)), kind: ListeningChartKind.artists.rawValue, index: index)
        }
        let overall = ListenBrainzLocalCharts.tally(i.aggregate, after: nil, through: nil)
        var periods: [String: [ListenBrainzStats.Row]] = [:]
        for span in ListeningHours.Span.allCases {
            let key = ArtistRegions.period(for: span)
            let from = ListenBrainzLocalCharts.bounds(period: key, now: i.now).from
            let tally = from.map { ListenBrainzLocalCharts.tally(i.aggregate, after: $0, through: nil) } ?? overall
            periods[key] = pool(tally, ListenBrainzStats.artistRegionsPoolCount)
        }
        guard let data = ListenBrainzStats.artistRegionsInput(user: i.user, periods: periods,
                                                               names: pool(overall, ListenBrainzStats.artistPoolCount),
                                                               canonical: { ListenBrainzLocalCharts.canonicalArtistName($0, index: index) }),
              FileIO.read(i.url) != data
        else { return false }
        return FileIO.write(data, to: i.url)
    }

    /// 读引擎那份(按文件修改时刻,没变不读;属于别的账号当没有)。
    private func readLocalRegions() {
        guard localMode, let user = owner.endpoint?.user else { return }
        let url = LyrimusePaths.cacheFile(ArtistRegions.listenBrainzFileName)
        let version = FileIO.modificationDate(url)
        guard version != localRegionsVersion else { return }
        localRegionsVersion = version
        let parsed = FileIO.read(url).map { ArtistRegions.parse($0, user: user) } ?? [:]
        if parsed != localRegions { localRegions = parsed }
    }

    private func resetLocalRegions() {
        localRegions = [:]
        localRegionsStamp = nil
        localRegionsVersion = nil
        localRegionsToken = nil
    }

    private func finishRegions(key: String, result: Result<(status: Int, data: Data), ListenBrainzStatsService.FetchError>,
                               epoch e: Int) {
        guard e == epoch else { return }
        regionsLoading.remove(key)
        guard !debugComputing else { return }
        var outcome: ListenBrainzStats.Outcome<ListenBrainzStats.Regions>?
        if case .success(let r) = result, (200..<300).contains(r.status) {
            outcome = ListenBrainzStats.parseArtistMap(r.data, status: r.status)
        }
        switch outcome {
        case nil:
            if regions[key] == nil { regionsFailed.insert(key) }
            logger.notice("listenbrainz: artist-map fetch failed key=\(key, privacy: .public)")
        case .computing?:
            regionsFailed.remove(key)
            regionsComputing.insert(key)
            regions[key] = nil
            regionsMeta[key] = nil
        case .ready(let r)?:
            regionsFailed.remove(key)
            regionsComputing.remove(key)
            regions[key] = r.period
            regionsMeta[key] = r.meta
            scheduleSave()
        }
    }

    // MARK: - 那年今日、点开那一天

    /// 那年今日:日桶(收听历史汇总)排出要看的那几天(当天为空放宽到那一周,`OnThisDayPlanner`),从一年前往前最多三年,
    /// 取到第一份有收听的就停。跟 Last.fm 那份一样:失败也占住 6 小时,`force` 给「重试」。
    func refreshOnThisDay(force: Bool) {
        let now = Date()
        if !force {
            guard DailyRefreshGate.needsRefresh(lastFetchedAt: onThisDayFetchedAt, cachedDay: onThisDayDay, now: now, ttl: 6 * 3600)
            else { return }
        }
        guard let ep = owner.endpoint else { return }
        let history = owner.history
        // 汇总还没建成时不知道哪几天有记录:先不取,建成后由下一次刷新补上(不然三年都按当天发,白花请求)。
        guard history.ready else { return }
        onThisDayOutcome = .pending
        onThisDayFetchedAt = now
        onThisDayDay = now
        let windows = OnThisDayPlanner.plan(today: now, years: 3, dailyCounts: history.dailyCounts, synced: true,
                                            dayKey: { LastfmStatsService.dayKey($0) })
        if windows.isEmpty {
            onThisDay = nil
            onThisDayOutcome = .empty
            return
        }
        onThisDayGeneration += 1
        let generation = onThisDayGeneration
        let e = epoch
        let limiter = owner.limiter
        Task { [weak self] in
            var responses = 0
            for window in windows {
                guard let fetched = await Self.fetchWindow(ep, from: window.from, to: window.to, limiter: limiter) else { continue }
                guard let self, e == self.epoch, generation == self.onThisDayGeneration else { return }
                let rows = self.withoutDeleted(fetched)
                responses += 1
                let ranked = LastfmStatsService.rankDayTracks(rows)
                guard !ranked.isEmpty else { continue }
                self.onThisDay = ListeningOnThisDay(yearsAgo: window.yearsAgo, total: rows.count, top: Array(ranked.prefix(3)),
                                                    span: window.span)
                self.onThisDayUpdatedAt = Date()
                self.onThisDayOutcome = .loaded
                self.scheduleSave()
                return
            }
            guard let self, e == self.epoch, generation == self.onThisDayGeneration else { return }
            if responses == windows.count {
                self.onThisDay = nil
                self.onThisDayOutcome = .empty
            } else {
                self.onThisDayOutcome = .failed
            }
        }
    }

    /// 热力图上点开的 dayKey 那一天。正在取的不重发;取到过的除了今天都直接用;`force` 给「重试」。
    func loadDayListens(_ dayKey: String, force: Bool) {
        switch dayListens[dayKey] {
        case .loading?: return
        case .loaded?, .empty?:
            if !force && dayKey != LastfmStatsService.dayKey(Date()) { return }
        case .failed?, nil: break
        }
        guard let ep = owner.endpoint,
              let start = ListeningMilestones.parseDay(dayKey, calendar: .current),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: start).map({ Calendar.current.startOfDay(for: $0) })
        else {
            dayListens[dayKey] = .failed
            return
        }
        dayListens[dayKey] = .loading
        let e = epoch
        let limiter = owner.limiter
        Task { [weak self] in
            let fetched = await Self.fetchWindow(ep, from: start, to: end, limiter: limiter)
            guard let self, e == self.epoch else { return }
            guard let rows = fetched.map(self.withoutDeleted) else {
                self.dayListens[dayKey] = .failed
                return
            }
            let top = Array(LastfmStatsService.rankDayTracks(rows).prefix(LastfmStatsService.dayListensTopCount))
            self.dayListens[dayKey] = top.isEmpty ? .empty : .loaded(total: rows.count, top: top)
        }
    }

    /// 去掉本机已删、服务端还没删的收听(同最近记录那一页的 `visibleRows`):LB 删除要等后台任务跑完,按时间窗取回来的还带着它。
    private func withoutDeleted(_ rows: [ListeningRecentTrack]) -> [ListeningRecentTrack] {
        let history = owner.history
        return rows.filter { !history.isDeleted(id: ListenBrainzStatsService.deleteIdentity($0)) }
    }

    /// 删掉一条收听之后:点开过的那一天重取,那年今日要是可能含它(一年以前的收听)也重取,取回来按本机已删过滤。
    func listenDeleted(at date: Date) {
        let day = LastfmStatsService.dayKey(date)
        if dayListens[day] != nil { loadDayListens(day, force: true) }
        if onThisDay != nil, let yearAgo = Calendar.current.date(byAdding: .day, value: -360, to: Date()), date < yearAgo {
            refreshOnThisDay(force: true)
        }
    }

    /// `[from, to)` 里的收听,新的在前:从 `max_ts = to` 往回翻,一页 1000 条,翻到早于 `from` 为止,最多 5 页。任一页没取到 nil。
    private nonisolated static func fetchWindow(_ ep: ListenBrainzEndpoint, from: Date, to: Date,
                                                limiter: ListenBrainzRateLimiter) async -> [ListeningRecentTrack]? {
        let fromTs = Int64(from.timeIntervalSince1970)
        var maxTs = Int64(to.timeIntervalSince1970)
        var out: [ListenBrainzReadAPI.Listen] = []
        for _ in 0..<dayMaxPages {
            let url = ListenBrainzReadAPI.listensURL(root: ep.root, user: ep.user, count: ListenBrainzReadAPI.maxCount, maxTs: maxTs)
            guard case .success(let page) = await ListenBrainzStatsService.fetch(url, operation: "listens-day", limiter: limiter,
                                                                                parse: { ListenBrainzReadAPI.parseListens($0) })
            else { return nil }
            let inside = page.listens.filter { ($0.listenedAt ?? 0) >= fromTs }
            out += inside
            guard page.listens.count >= ListenBrainzReadAPI.maxCount, inside.count == page.listens.count,
                  let oldest = page.listens.compactMap(\.listenedAt).min(), oldest < maxTs else { break }
            maxTs = oldest
        }
        return ListenBrainzReadAPI.recentTracks(out)
    }

    // MARK: - 调试

    func setDebugComputing(_ on: Bool) {
        debugComputing = on
        if on {
            loading = []
            regionsLoading = []
        } else {
            fetchedAt = [:]
            regionsFetchedAt = [:]
            localStamps = [:]
        }
    }

    var debugState: [String: Any] {
        var chartsOut: [String: Any] = [:]
        for (k, v) in charts {
            var item: [String: Any] = ["rows": v.count, "first": v.first.map { "\($0.name) \($0.playcount)" } ?? ""]
            if let u = meta[k]?.lastUpdated { item["lastUpdated"] = ISO8601DateFormatter().string(from: u) }
            if windows[k] != nil { item["comparesPrevious"] = true }
            if let pool = pools[k] { item["poolRows"] = pool.current.count; item["previousPoolRows"] = pool.previous?.count ?? 0 }
            let merged = v.filter { !($0.variants ?? []).isEmpty }
            if !merged.isEmpty {
                item["mergedRows"] = merged.prefix(5).map { "\($0.name) <- \(($0.variants ?? []).map(\.name).joined(separator: " / "))" }
            }
            item["localCovers"] = v.filter { e in localCovers[ChartAppLinksResolver.key(kind: ListeningChartKind(rawValue: String(k.prefix { $0 != "|" })) ?? .tracks,
                                                                                   artist: e.detail, name: e.name)] != nil }.count
            item["avatars"] = v.filter { avatar(for: $0) != nil }.count
            item["mbids"] = v.filter { $0.mbid != nil }.count
            item["images"] = v.filter { $0.imageURL != nil }.count
            chartsOut[k] = item
        }
        var regionsOut: [String: Any] = [:]
        for (k, v) in shownRegions {
            regionsOut[k] = ["regions": v.regions.count, "top": v.regions.first?.code ?? "", "covered": v.covered, "pending": v.pending,
                             "unresolved": v.unresolved, "topArtists": v.topArtists,
                             "first": v.regions.first.map { "\($0.code) \($0.plays) \($0.artists.prefix(3).joined(separator: " / "))" } ?? ""]
        }
        return [
            "basis": localMode ? "local" : "server",
            "localComputing": Array(localComputing).sorted(),
            "localListens": localListens,
            "serverRows": serverRows.mapValues(\.count),
            "storedServerRows": storedServerRows.mapValues(\.count),
            "charts": chartsOut,
            "computing": Array(computing).sorted(),
            "failed": Array(failed).sorted(),
            "regions": regionsOut,
            "regionsBasis": regionsLocal ? "local" : "server",
            "regionsComputing": Array(regionsComputing).sorted(),
            "onThisDay": onThisDay.map { "\($0.yearsAgo)y \($0.total) \($0.top.first?.track.title ?? "")" as Any } ?? NSNull(),
            "onThisDayOutcome": "\(onThisDayOutcome)",
            "debugComputing": debugComputing,
            "listens": Dictionary(uniqueKeysWithValues: ListeningChartPeriod.allCases.compactMap { p in listens(p).map { (p.rawValue, $0) } }),
            "artistTracks": artistTracks.mapValues { b in
                ["artists": b.rows.count, "partial": b.partial,
                 "first": b.rows.sorted { $0.key < $1.key }.first.map { "\($0.key): \($0.value.tracks.prefix(3).map(\.name).joined(separator: " / "))" } ?? ""] as [String: Any]
            },
            "artistTracksLoading": Array(artistTracksLoading).sorted(),
            "recordingRows": recordings.mapValues { $0.rows.count },
        ]
    }
}
