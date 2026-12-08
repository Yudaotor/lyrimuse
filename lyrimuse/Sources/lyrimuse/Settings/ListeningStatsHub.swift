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

    /// `debug/listening-source` 盖上去的偏好、两边连没连;nil = 照真的。
    private(set) var debugPreference: ListeningStatsSourcePreference?
    private(set) var debugLastfmConnected: Bool?
    private(set) var debugListenBrainzConnected: Bool?

    private var subscriptions: Set<AnyCancellable> = []
    private var recomputeScheduled = false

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
    }

    /// 当前那一份;两个都没连时 nil。
    var source: (any ListeningStatsSource)? {
        switch currentService {
        case .lastfm: return lastfm
        case .listenBrainz: return listenBrainz
        case nil: return nil
        }
    }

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
            "nowPlayingCount": source?.nowPlayingCount.map { $0 as Any } ?? NSNull(),
        ]
        var overrides: [String: Any] = [:]
        if let p = debugPreference { overrides["preference"] = p.rawValue }
        if let c = debugLastfmConnected { overrides["lastfm"] = c }
        if let c = debugListenBrainzConnected { overrides["listenBrainz"] = c }
        out["debugOverride"] = overrides
        return out
    }
}
