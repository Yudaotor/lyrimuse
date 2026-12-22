import Combine
import Foundation
import LyrimuseCore

/// 收听数据源:共用展示面(停播页收听总览、停播页和歌词窗口的播放记录、菜单栏「今日收听」)只经这个协议读,不直接认某个服务。
/// Last.fm(`LastfmStatsService`)和 ListenBrainz(`ListenBrainzStatsService`)各实现一份;选哪一份由 `ListeningStatsHub`
/// 按「统计来源」偏好定。只读:写入(Scrobble / 提交)各走各的。见 12 章决策 126。
@MainActor
protocol ListeningStatsSource: AnyObject {
    var service: ListeningService { get }
    var isConnected: Bool { get }
    /// 账号代际:连上、断开、换人时变。别处按它认出算好的东西是不是上一个账号的。
    var accountEpoch: Int { get }
    /// 只读请求此刻能用(Last.fm 没被要求 Pro;ListenBrainz 恒 true)。「自动」档按 Last.fm 这一项切。
    var readsAvailable: Bool { get }
    /// 只读请求用不了、改列本机上传的记录(Last.fm 决策 121、122 那套);ListenBrainz 恒 false。
    var showsLocalFallback: Bool { get }

    // 基础:统计卡、最近收听
    var overview: ListeningOverview? { get }
    /// 「近 7 天」:跟停播页、菜单栏面板、设置页同一个口径(今天和前 6 个自然日)。
    var lastSevenDaysCount: Int? { get }
    /// 「近 7 天」数到上限没数完,显示时带「+」。
    var lastSevenDaysIsLowerBound: Bool { get }
    var recent: [ListeningRecentTrack] { get }
    var recentPage: Int { get }
    var recentTotalPages: Int { get }
    var recentPaging: Bool { get }
    var recentUpdatedAt: Date? { get }
    var baselineFailed: Bool { get }
    func goToPage(_ page: Int)
    /// 停播页唱片墙:手上从最新起连续的收听(跟列表的 `recentPage` 无关,按格子翻页)。见 07 章决策 234。
    var wallRows: ListeningWallRows { get }
    /// 唱片墙补取收听在路上。
    var wallLoading: Bool { get }
    /// 唱片墙要到 `count` 条:不够、也没取到头时在后台补取一批,已经有一批在路上时不发。
    func extendWallRows(to count: Int)
    func refreshBaseline(force: Bool)
    func refreshBaselineAndWait(force: Bool) async
    func coverURL(for track: ListeningRecentTrack) -> URL?
    /// 有展示面要本机封面兜底时报一声(Last.fm 按它决定要不要跟着缓存重算);ListenBrainz 不用。
    func setLocalCoversConsumer(_ id: UUID, onScreen: Bool)
    /// 共用展示面出现、或换成了这一份时调:要的话按自己的节流刷新(Last.fm 有引擎的 feed 一直在更新,不用)。
    func surfaceAppeared()

    // 次数与日桶(ListenBrainz 在扫历史之前都是空的)
    var dailyCounts: [String: Int] { get }
    /// 有按天计数(走势图、环比、日均要它);ListenBrainz 扫历史之前没有。
    var hasDailyCounts: Bool { get }
    var dailyFullSyncing: Bool { get }
    var dailySyncProgress: String? { get }
    /// 首次全量同步进行到第几页 / 共几页,没在首次同步时 nil。
    var historyBootstrapPages: (page: Int, total: Int)? { get }
    func refreshDailyCounts()
    /// 「第 N 次听」那一格用的总数;没有时 nil,那一格不显示。
    func ordinalPlayCountTotal(artist: String, title: String) -> Int?
    func precedingRecentRows() -> [ListeningRecentTrack]?

    // 正在放的这一首(歌词窗口时间行、「显示简介」、灵动岛耳朵、里程碑、网页歌词)
    /// 「这是你第 N 次听」(已把正在放的这一次算进去);取不到时 nil,展示面留白。
    var nowPlayingCount: Int? { get }
    /// 换歌时调:按歌手 + 歌名取 / 算这一首的次数。同一首重复调不重取。
    func refreshNowPlayingCount(title: String, artist: String)
    /// 这一首最早 / 最近一次收听;没有时 nil。
    var nowPlayingSpanDates: (first: Date?, last: Date?)? { get }
    func refreshNowPlayingSpan(title: String, artist: String)
    /// 点「收听次数」去设置里哪一页。
    var accountDestination: AccountDestination { get }

    // 榜单(两个详情页的「榜单」段、歌词窗口和网页歌词的「你的常听」)
    func chart(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> [ListeningChartEntry]?
    /// 这一档对比的上一期窗口;没有可比的上一期时 nil(不画升降)。
    func chartWindow(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> ListeningChartWindow?
    func chartLoading(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool
    func chartFailed(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool
    /// 服务还没算出这一档(ListenBrainz 回 204);Last.fm 恒 false。
    func chartComputing(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool
    /// 这一档统计算出来的时刻(ListenBrainz 的 `last_updated`,卡底写「统计更新于 X」);Last.fm 是实时的,nil。
    func chartUpdatedAt(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Date?
    func refreshChart(kind: ListeningChartKind, period: ListeningChartPeriod)
    /// 档名:Last.fm「近 7 天 / 近 30 天 / 近一年」;ListenBrainz 收听历史汇总建成后同 Last.fm,建成之前「本周 / 本月 / 今年」。
    func chartPeriodName(_ period: ListeningChartPeriod) -> String
    /// 这一档一共多少次收听(卡底概况);不知道时 nil、不写。
    func listens(_ period: ListeningChartPeriod) -> Int?
    /// 榜单一行在网上的页面(Last.fm 实体页 / ListenBrainz、MusicBrainz 页,ListenBrainz 没有 MBID 的去 MusicBrainz 按名字搜);没有时 nil,那一行不可点。
    func chartEntryURL(kind: ListeningChartKind, entry: ListeningChartEntry) -> URL?
    /// 榜单一行能直接进 App 打开的目标(右键菜单),从本机缓存现算(`ChartAppLinksResolver`)。
    func appLinks(kind: ListeningChartKind, entry: ListeningChartEntry) -> ChartAppLinks?
    /// 专辑 / 歌曲行没有服务给的封面时的兜底(本机缓存);歌手行不用。
    func chartCover(kind: ListeningChartKind, entry: ListeningChartEntry) -> URL?
    /// 歌手行的头像;还没查到时 nil。
    func artistAvatar(_ entry: ListeningChartEntry) -> URL?
    /// 「显示更多」露出 `from..<rows` 这几行时补图。
    func ensureChartImages(kind: ListeningChartKind, period: ListeningChartPeriod, from: Int, rows: Int)
    /// 歌手榜展开行:各歌手在这一档听得最多的歌;还没取到时 nil。
    func artistTracksBatch(_ period: ListeningChartPeriod) -> ArtistTracksBatch?
    func artistTracksPending(_ period: ListeningChartPeriod) -> Bool
    func artistTracksDidFail(_ period: ListeningChartPeriod) -> Bool
    /// `full` = false 是看歌手榜时的预取(只取第一页),true 是点开一行时取全部。
    func loadArtistTracks(period: ListeningChartPeriod, full: Bool, force: Bool)
    /// 展开行里一首歌在网上的页面;没有时 nil,那一行不可点。
    func artistTrackURL(period: ListeningChartPeriod, track: ArtistTopTracks.Track) -> URL?

    // 足迹(两个详情页的「足迹」段、窄窗停播页)
    var hourlyCounts: [String: [Int]] { get }
    /// 榜单和收听时段的「周 / 月 / 年」按 UTC 自然周、月、年算(ListenBrainz 收听历史汇总建成之前的统计口径);Last.fm、
    /// 本机算榜的 ListenBrainz 是往回数 7 / 30 / 365 天。
    var footprintNaturalSpans: Bool { get }
    /// 歌手地区,键是 `ArtistRegions.period(for:)`。
    var artistRegions: [String: ArtistRegions.Period] { get }
    func refreshArtistRegionsIfChanged()
    /// 服务还没算出这一档歌手地区(ListenBrainz 回 204)。
    func regionsComputing(_ span: ListeningHours.Span) -> Bool
    /// 这一档歌手地区上次没取到、手上也没有。
    func regionsFailed(_ span: ListeningHours.Span) -> Bool
    /// 这一档歌手地区算出来的时刻(ListenBrainz);Last.fm nil。
    func regionsUpdatedAt(_ span: ListeningHours.Span) -> Date?
    var onThisDay: ListeningOnThisDay? { get }
    var onThisDayOutcome: ListeningOnThisDayOutcome { get }
    var onThisDayUpdatedAt: Date? { get }
    func refreshOnThisDay(force: Bool)
    /// 热力图上点开过的那几天。
    var dayListens: [String: ListeningDayListens] { get }
    func loadDayListens(_ dayKey: String, force: Bool)
    /// 按天计数正在同步(热力图卡底转圈);首次全量看 `dailyFullSyncing`。
    var dailySyncing: Bool { get }
    var dailySyncFailed: Bool { get }
    /// 一首歌在网上的页面(最近记录、那年今日、热力图点开那天的行;ListenBrainz 没有录音 MBID 的去 MusicBrainz 按名字搜);没有时 nil。
    func trackPageURL(_ track: ListeningRecentTrack) -> URL?
}

/// 唱片墙手上的收听:从最新起连续、带时刻的已完成收听(新到旧);`exhausted` = 已经接到最早那条。
struct ListeningWallRows {
    var rows: [ListeningRecentTrack]
    var exhausted: Bool
}

extension ListeningStatsSource {
    /// 服务名(界面上说「X 未响应」「X 上无记录」时用)。
    var serviceName: String { service == .lastfm ? "Last.fm" : "ListenBrainz" }
}

extension LastfmStatsService: ListeningStatsSource {
    var service: ListeningService { .lastfm }
    var readsAvailable: Bool { !keyRejected }
    var showsLocalFallback: Bool { LastfmLocalRecent.source(readsBlocked: keyRejected) == .local }
    var lastSevenDaysIsLowerBound: Bool { false }
    var hasDailyCounts: Bool { true }
    func surfaceAppeared() {}
    var historyBootstrapPages: (page: Int, total: Int)? {
        if case .syncing(let page, let total) = bootstrapState { return (page, total) }
        return nil
    }
    var nowPlayingSpanDates: (first: Date?, last: Date?)? {
        guard let span = nowPlayingSpan, span.total > 0 else { return nil }
        return (span.first, span.last)
    }
    var accountDestination: AccountDestination { .lastfm }
    func chartComputing(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Bool { false }
    func chartUpdatedAt(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> Date? { nil }
    func chartPeriodName(_ period: ListeningChartPeriod) -> String { period.displayName }
    func chartEntryURL(kind: ListeningChartKind, entry: ListeningChartEntry) -> URL? {
        LastfmStatsSection.lastfmURL(kind: kind, entry: entry)
    }
    func chartCover(kind: ListeningChartKind, entry e: ListeningChartEntry) -> URL? {
        trackCovers["\(e.detail)|\(e.name)"] ?? chartLocalCover(kind: kind, entry: e)
    }
    func artistAvatar(_ entry: ListeningChartEntry) -> URL? { artistAvatars[entry.name] }
    func artistTracksPending(_ period: ListeningChartPeriod) -> Bool { artistTracksLoading.contains(period.rawValue) }
    func artistTracksDidFail(_ period: ListeningChartPeriod) -> Bool { artistTracksFailed.contains(period.rawValue) }
    func artistTrackURL(period: ListeningChartPeriod, track: ArtistTopTracks.Track) -> URL? {
        LastfmStatsSection.trackURL(artist: track.artist, title: track.name)
    }
    var footprintNaturalSpans: Bool { false }
    func regionsComputing(_ span: ListeningHours.Span) -> Bool { false }
    func regionsFailed(_ span: ListeningHours.Span) -> Bool { false }
    func regionsUpdatedAt(_ span: ListeningHours.Span) -> Date? { nil }
    func trackPageURL(_ track: ListeningRecentTrack) -> URL? {
        LastfmStatsSection.trackURL(artist: track.artist, title: track.title)
    }
}

/// 共用展示面的「当前数据源」。按「统计来源」偏好(`ListeningStatsSourcePreference`,默认自动)和两个服务的连接状态选出一个,
/// 只转发它的变化;两个都没连时 `source` 为 nil。`debug/listening-source` 的盖法只在内存里。
@MainActor
final class ListeningStatsHub: ObservableObject {
    static let shared = ListeningStatsHub()

    let lastfm: LastfmStatsService
    let listenBrainz: ListenBrainzStatsService

    /// 此刻共用展示面读哪一边。
    @Published private(set) var currentService: ListeningService?
    /// 正在放的是有声内容(`LocalPlaybackSource.isCurrentTrackSpokenAudio`)。
    @Published private(set) var nowPlayingIsSpoken = false

    /// `debug/listening-source` 盖上去的偏好、两边连没连;nil = 照真的。
    private(set) var debugPreference: ListeningStatsSourcePreference?
    private(set) var debugLastfmConnected: Bool?
    private(set) var debugListenBrainzConnected: Bool?

    private var subscriptions: Set<AnyCancellable> = []
    private var recomputeScheduled = false
    private lazy var cachePoller = HiddenAwarePoller(.statsCache) { [weak self] in self?.lastfm.refreshLocalCachesOnAdvance() }

    private init() {
        lastfm = LastfmStatsService.shared
        listenBrainz = ListenBrainzStatsService.shared
        currentService = resolved()
        lastfm.objectWillChange
            .sink { [weak self] in self?.sourceWillChange(.lastfm) }
            .store(in: &subscriptions)
        listenBrainz.objectWillChange
            .sink { [weak self] in self?.sourceWillChange(.listenBrainz) }
            .store(in: &subscriptions)
        AppSettings.shared.$listeningStatsSource
            .sink { [weak self] _ in self?.scheduleRecompute() }
            .store(in: &subscriptions)
        LocalPlaybackSource.shared.$isCurrentTrackSpokenAudio
            .removeDuplicates()
            .sink { [weak self] in self?.nowPlayingIsSpoken = $0 }
            .store(in: &subscriptions)
        startCacheTimer()
    }

    /// 5 秒一拍跟本机缓存:别名表两边共用,只连 ListenBrainz 也要跟(`LastfmStatsService.refreshLocalCachesOnAdvance`
    /// 自己分哪些要 Last.fm 凭据)。别挂回 Last.fm 那份的定时器上:那边按凭据早退。见 12 章决策 142。
    private func startCacheTimer() {
        cachePoller.start()
    }

    /// 当前那一份;两个都没连时 nil。
    var source: (any ListeningStatsSource)? {
        switch currentService {
        case .lastfm: return lastfm
        case .listenBrainz: return listenBrainz
        case nil: return nil
        }
    }

    /// 正在放的这一首的收听次数、首次 / 上次收听读哪一份。有声内容不记收听,没有这几个数:nil,展示面留白、也不去取。
    /// 歌词窗口、「显示简介」、灵动岛耳朵、里程碑、网页歌词都经它,别直接用 `source` 读 `nowPlayingCount`。
    /// 换歌时歌名先到、是不是有声内容随后才定,取数的触发条件里要带上 `nowPlayingIsSpoken`。见 12 章决策 212。
    var nowPlayingSource: (any ListeningStatsSource)? { nowPlayingIsSpoken ? nil : source }

    var preference: ListeningStatsSourcePreference { debugPreference ?? AppSettings.shared.listeningStatsSource }
    var lastfmConnected: Bool { debugLastfmConnected ?? lastfm.isConnected }
    var listenBrainzConnected: Bool { debugListenBrainzConnected ?? listenBrainz.isConnected }
    /// 两边都连着:共用展示面挂来源小图标。
    var bothConnected: Bool { lastfmConnected && listenBrainzConnected }

    private func resolved() -> ListeningService? {
        preference.resolve(lastfmConnected: lastfmConnected, lastfmReadable: lastfm.readsAvailable,
                           listenBrainzConnected: listenBrainzConnected)
    }

    /// 某一边要变了:是当前那一边就转发;连接、只读请求能不能用都可能跟着变,下一拍重选。
    private func sourceWillChange(_ service: ListeningService) {
        if service == currentService { objectWillChange.send() }
        scheduleRecompute()
    }

    /// `objectWillChange` 在值变之前发,重选放到下一拍、合成一次。
    private func scheduleRecompute() {
        guard !recomputeScheduled else { return }
        recomputeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.recomputeScheduled = false
            self.recompute()
        }
    }

    func recompute() {
        let next = resolved()
        if next != currentService { currentService = next }
    }

    /// 共用展示面的本机封面兜底只挂在当前那一份上(`ListeningStatsSource.setLocalCoversConsumer`),换了数据源时另一份撤掉。
    func setLocalCoversConsumer(_ id: UUID, onScreen: Bool) {
        lastfm.setLocalCoversConsumer(id, onScreen: onScreen && currentService == .lastfm)
        listenBrainz.setLocalCoversConsumer(id, onScreen: onScreen && currentService == .listenBrainz)
    }

    /// `debug/listening-source`:盖上偏好、两边连没连。外层 nil = 这一项不动,内层 nil = 交还、照真的。
    func setDebugOverride(preference: ListeningStatsSourcePreference??, lastfm: Bool??, listenBrainz: Bool??) {
        if let preference { debugPreference = preference }
        if let lastfm { debugLastfmConnected = lastfm }
        if let listenBrainz { debugListenBrainzConnected = listenBrainz }
        objectWillChange.send()
        recompute()
    }

    /// `debug/state` 的 `listeningStats` 一节。
    var debugState: [String: Any] {
        func sourceState(_ s: any ListeningStatsSource, connected: Bool) -> [String: Any] {
            var out: [String: Any] = [
                "connected": connected,
                "readsAvailable": s.readsAvailable,
                "localFallback": s.showsLocalFallback,
                "recentRows": s.recent.count,
                "recentPage": s.recentPage,
                "recentTotalPages": s.recentTotalPages,
                "baselineFailed": s.baselineFailed,
                "wallRows": s.wallRows.rows.count,
                "wallExhausted": s.wallRows.exhausted,
                "wallLoading": s.wallLoading,
            ]
            if let o = s.overview { out["overview"] = ["today": o.today, "week": o.week, "total": o.total] }
            if let u = s.recentUpdatedAt { out["updatedAt"] = ISO8601DateFormatter().string(from: u) }
            return out
        }
        var lb = sourceState(listenBrainz, connected: listenBrainzConnected)
        lb.merge(listenBrainz.debugExtras) { $1 }
        lb["history"] = listenBrainz.history.debugState
        lb["nowPlayingCount"] = listenBrainz.nowPlayingCount.map { $0 as Any } ?? NSNull()
        lb["debugServer"] = listenBrainz.debugServer.map { $0.root as Any } ?? NSNull()
        var out: [String: Any] = [
            "preference": preference.rawValue,
            "savedPreference": AppSettings.shared.listeningStatsSource.rawValue,
            "current": currentService.map { $0.rawValue as Any } ?? NSNull(),
            "bothConnected": bothConnected,
            "lastfm": sourceState(lastfm, connected: lastfmConnected),
            "listenBrainz": lb,
            "love": ListeningLoveCoordinator.shared.debugState,
            "nowPlayingIsSpoken": nowPlayingIsSpoken,
            "nowPlayingCount": nowPlayingSource?.nowPlayingCount.map { $0 as Any } ?? NSNull(),
        ]
        var overrides: [String: Any] = [:]
        if let p = debugPreference { overrides["preference"] = p.rawValue }
        if let c = debugLastfmConnected { overrides["lastfm"] = c }
        if let c = debugListenBrainzConnected { overrides["listenBrainz"] = c }
        out["debugOverride"] = overrides
        return out
    }
}
