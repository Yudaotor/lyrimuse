import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-charts")

/// ListenBrainz 的榜单、歌手地区、那年今日、热力图点开那一天(只读)。`ListenBrainzStatsService` 持有一份、转发它的变化,
/// 协议 `ListeningStatsSource` 的这几组成员都落到这里。
///
/// - 榜单:`stats/user/<名字>/artists|release-groups|recordings?range=this_week|this_month|this_year|all_time`(离线统计),
///   当期档另取上一期(`week` / `month` / `year`)排名次升降;204 = 还在算。
/// - 歌手地区:`stats/user/<名字>/artist-map?range=this_month|this_year|all_time`。
/// - 那年今日、点开那一天:`listens?max_ts=<那天结束>` 往回取到那天开始(实时),当天按同一首数次数(同 Last.fm 那份的排法)。
/// - 重取:同一档 15 分钟内不重取,手上那份算出来不到 6 小时也不重取(`ListenBrainzStats.needsRefetch`);那年今日按天判。
/// - 缓存:榜单、地区、那年今日落盘(`lyrimuse-listenbrainz-charts-cache.json`),启动先画旧的;换账号整份丢,本机假服务器不落盘。
/// 见 12 章决策 128。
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
    @Published private(set) var onThisDay: ListeningOnThisDay?
    @Published private(set) var onThisDayOutcome: ListeningOnThisDayOutcome = .pending
    @Published private(set) var onThisDayUpdatedAt: Date?
    @Published private(set) var dayListens: [String: ListeningDayListens] = [:]
    /// `debug/listenbrainz-stats?state=computing`:榜单、地区一律当作还在算。
    @Published private(set) var debugComputing = false

    private unowned let owner: ListenBrainzStatsService
    private var fetchedAt: [String: Date] = [:]
    private var regionsFetchedAt: [String: Date] = [:]
    private var regionsLoading: Set<String> = []
    private var onThisDayFetchedAt: Date?
    private var onThisDayDay: Date?
    private var onThisDayGeneration = 0
    private var epoch = 0
    private var user: String?
    private var saveTask: Task<Void, Never>?

    private static let cacheURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-charts-cache.json")
    /// 那年今日、点开那一天往回最多翻几页(每页 1000 条)。
    private static let dayMaxPages = 5

    init(owner: ListenBrainzStatsService) {
        self.owner = owner
    }

    static func key(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> String { "\(kind.rawValue)|\(period.rawValue)" }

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
        onThisDay = nil
        onThisDayOutcome = .pending
        onThisDayUpdatedAt = nil
        dayListens = [:]
        fetchedAt = [:]
        regionsFetchedAt = [:]
        onThisDayFetchedAt = nil
        onThisDayDay = nil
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
    }

    private func apply(_ cache: Cache?, user: String, epoch e: Int) {
        guard e == epoch, let cache, cache.user == user else { return }
        // 刷新先到的不拿旧的盖。
        for (k, v) in cache.charts where charts[k] == nil {
            charts[k] = v
            if let w = cache.windows[k] { windows[k] = w }
            if let m = cache.meta[k] { meta[k] = m }
        }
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
    }

    private func scheduleSave() {
        guard owner.persists, let user, !debugComputing else { return }
        let cache = Cache(user: user, charts: charts, windows: windows, meta: meta, regions: regions, regionsMeta: regionsMeta,
                          onThisDay: onThisDayOutcome == .loaded ? onThisDay : nil, onThisDayDay: onThisDayDay,
                          onThisDayUpdatedAt: onThisDayUpdatedAt)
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
        Task { [weak self] in
            let current = await Self.fetchChart(ep, entity: entity, range: range, count: ListenBrainzStats.chartCount, limiter: limiter)
            var previous: Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError>?
            if case .success(.ready) = current, let prev = range.previous {
                previous = await Self.fetchChart(ep, entity: entity, range: prev, count: ListenBrainzStats.previousCount, limiter: limiter)
            }
            self?.finishChart(key: key, kind: kind, current: current, previous: previous, epoch: e)
        }
    }

    private nonisolated static func fetchChart(_ ep: ListenBrainzEndpoint, entity: ListenBrainzStats.Entity,
                                               range: ListenBrainzStats.Range, count: Int, limiter: ListenBrainzRateLimiter) async
        -> Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError> {
        var request = URLRequest(url: ListenBrainzStats.chartURL(root: ep.root, user: ep.user, entity: entity, range: range, count: count)
            ?? URL(fileURLWithPath: "/"))
        request.timeoutInterval = 20
        switch await ListenBrainzStatsService.send(request, operation: "stats-\(entity.rawValue)", limiter: limiter) {
        case .failure(let e): return .failure(e)
        case .success(let r):
            guard (200..<300).contains(r.status) else { return .failure(.http(r.status)) }
            guard let outcome = ListenBrainzStats.parseChart(r.data, status: r.status, entity: entity) else { return .failure(.unreadable) }
            return .success(outcome)
        }
    }

    private func finishChart(key: String, kind: ListeningChartKind,
                             current: Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError>,
                             previous: Result<ListenBrainzStats.Outcome<ListenBrainzStats.Chart>, ListenBrainzStatsService.FetchError>?,
                             epoch e: Int) {
        guard e == epoch else { return }
        loading.remove(key)
        guard !debugComputing else { return }
        switch current {
        case .failure:
            failed.insert(key)
            logger.notice("listenbrainz: chart fetch failed key=\(key, privacy: .public)")
        case .success(.computing):
            failed.remove(key)
            computing.insert(key)
            charts[key] = nil
            windows[key] = nil
            meta[key] = nil
        case .success(.ready(let chart)):
            failed.remove(key)
            computing.remove(key)
            var prevChart: ListenBrainzStats.Chart?
            if case .success(.ready(let p))? = previous { prevChart = p }
            charts[key] = Self.entries(chart, previous: prevChart, kind: kind)
            meta[key] = chart.meta
            if let p = prevChart, let from = p.meta.from, let to = p.meta.to {
                windows[key] = ListeningChartWindow(from: from, to: to, listens: p.listens)
            } else {
                windows[key] = nil
            }
            scheduleSave()
        }
    }

    /// 回包的行 → 榜单的行:名次、上一期名次、专辑和歌曲的 Cover Art Archive 封面、MBID。
    static func entries(_ chart: ListenBrainzStats.Chart, previous: ListenBrainzStats.Chart?,
                        kind: ListeningChartKind) -> [ListeningChartEntry] {
        let ranks = ListenBrainzStats.previousRanks(current: chart.rows, previous: previous?.rows)
        return chart.rows.enumerated().map { i, row in
            ListeningChartEntry(rank: i + 1, name: row.name, detail: row.artist, playcount: row.count,
                                imageURL: kind == .artists ? nil : ListenBrainzReadAPI.coverURL(caaReleaseMBID: row.caaReleaseMBID),
                                previousRank: ranks[i], mbid: row.mbid)
        }
    }

    // MARK: - 歌手地区

    func refreshRegions(force: Bool = false) {
        guard !debugComputing, let ep = owner.endpoint else { return }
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
                let result = await ListenBrainzStatsService.send(request, operation: "stats-artist-map", limiter: limiter)
                self?.finishRegions(key: key, result: result, epoch: e)
            }
        }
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
                guard let rows = await Self.fetchWindow(ep, from: window.from, to: window.to, limiter: limiter) else { continue }
                guard let self, e == self.epoch, generation == self.onThisDayGeneration else { return }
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
            let rows = await Self.fetchWindow(ep, from: start, to: end, limiter: limiter)
            guard let self, e == self.epoch else { return }
            guard let rows else {
                self.dayListens[dayKey] = .failed
                return
            }
            let top = Array(LastfmStatsService.rankDayTracks(rows).prefix(LastfmStatsService.dayListensTopCount))
            self.dayListens[dayKey] = top.isEmpty ? .empty : .loaded(total: rows.count, top: top)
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
        }
    }

    var debugState: [String: Any] {
        var chartsOut: [String: Any] = [:]
        for (k, v) in charts {
            var item: [String: Any] = ["rows": v.count, "first": v.first.map { "\($0.name) \($0.playcount)" } ?? ""]
            if let u = meta[k]?.lastUpdated { item["lastUpdated"] = ISO8601DateFormatter().string(from: u) }
            if windows[k] != nil { item["comparesPrevious"] = true }
            chartsOut[k] = item
        }
        var regionsOut: [String: Any] = [:]
        for (k, v) in regions { regionsOut[k] = ["regions": v.regions.count, "top": v.regions.first?.code ?? ""] }
        return [
            "charts": chartsOut,
            "computing": Array(computing).sorted(),
            "failed": Array(failed).sorted(),
            "regions": regionsOut,
            "regionsComputing": Array(regionsComputing).sorted(),
            "onThisDay": onThisDay.map { "\($0.yearsAgo)y \($0.total) \($0.top.first?.track.title ?? "")" as Any } ?? NSNull(),
            "onThisDayOutcome": "\(onThisDayOutcome)",
            "debugComputing": debugComputing,
        ]
    }
}
