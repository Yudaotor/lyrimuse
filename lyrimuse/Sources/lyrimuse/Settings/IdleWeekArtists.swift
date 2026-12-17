import Foundation
import LyrimuseCore

/// 停播页「你的常听 · 近 7 天」:当前数据源在「近 7 天」那个窗口里(`IdleListeningStats.weekWindowStart` 起)听得最多的几位歌手,
/// 写法合并走引擎 `top-artists -stdin`(同歌手榜)。
/// - ListenBrainz:按本机收听历史汇总(`history.merged`)数,汇总建成、不在首次全量同步时才算;汇总换一版重算。
/// - Last.fm:窗口里的收听逐页取完再数(`LastfmStatsService.weekArtistTally`),读接口用得了才取,同一个窗口 15 分钟取一次。
/// 取不到可信的数(汇总没建成、取不全、引擎没跑成)就是空的,整行不画。算好的那份认账号代际(`accountEpoch`),换了账号不画。
/// 前几位的右键菜单链接(`links`)跟着结果在后台算,见 07 章决策 236。
/// 见 12 章决策 200、201。
@MainActor
final class IdleWeekArtistsModel: ObservableObject {
    static let shared = IdleWeekArtistsModel()

    private struct Result: Equatable {
        let service: ListeningService
        let epoch: Int
        let windowStart: Date
        let entries: [ListeningChartEntry]
    }

    private struct Stamp: Equatable {
        let service: ListeningService
        let epoch: Int
        let windowStart: Date
        let revision: Int?
        let at: Date
    }

    @Published private var result: Result?
    /// 前 `shownCount` 位的右键菜单链接,键是显示名;查不到的不在里面。
    @Published private(set) var links: [String: ChartAppLinks] = [:]
    private var stamp: Stamp?
    private var token = UUID()
    static let lastfmTTL: TimeInterval = 15 * 60
    static let shownCount = 4

    /// 这个数据源此刻能画的几位:前 `shownCount` 位,加起来不超过「近 7 天」;算出来的不是这个源、不是这个账号、不是今天这个窗口,
    /// 「近 7 天」带「+」或用的是本机上传数时都不画,返回空。
    func top(for source: any ListeningStatsSource, now: Date = Date()) -> [ListeningChartEntry] {
        guard let result, result.service == source.service, result.epoch == source.accountEpoch,
              result.windowStart == IdleListeningStats.weekWindowStart(today: now),
              !source.lastSevenDaysIsLowerBound, !source.showsLocalFallback
        else { return [] }
        return IdleListeningStats.topArtists(result.entries, count: \.playcount, weekTotal: source.lastSevenDaysCount,
                                             limit: Self.shownCount)
    }

    func refresh(_ source: (any ListeningStatsSource)?) {
        let start = IdleListeningStats.weekWindowStart(today: Date())
        if let service = source as? ListenBrainzStatsService {
            refreshListenBrainz(service, start: start)
        } else if let service = source as? LastfmStatsService {
            refreshLastfm(service, start: start)
        }
    }

    private func refreshListenBrainz(_ service: ListenBrainzStatsService, start: Date) {
        let history = service.history
        guard history.ready, !history.fullSyncing else { return }
        let epoch = service.accountEpoch
        if let stamp, stamp.service == .listenBrainz, stamp.epoch == epoch, stamp.windowStart == start,
           stamp.revision == history.revision { return }
        stamp = Stamp(service: .listenBrainz, epoch: epoch, windowStart: start, revision: history.revision, at: Date())
        let t = UUID()
        token = t
        let aggregate = history.merged
        let index = service.chartsModel.artistServerIndex()
        let enginePath = LyrimusePaths.bundledEnginePath
        let after = Int64(start.timeIntervalSince1970) - 1
        Task { [weak self] in
            let entries = await Task.detached(priority: .utility) { () -> [ListeningChartEntry]? in
                func pool(_ tally: ListenBrainzLocalCharts.Tally) -> [ListenBrainzStats.Row] {
                    ListenBrainzLocalCharts.withMBIDs(Array(tally.artists.prefix(ListenBrainzStats.artistPoolCount)),
                                                      kind: ListeningChartKind.artists.rawValue, index: index)
                }
                let week = ListenBrainzLocalCharts.tally(aggregate, after: after, through: nil)
                guard !week.artists.isEmpty else { return [] }
                let overall = ListenBrainzLocalCharts.tally(aggregate, after: nil, through: nil)
                return ListenBrainzChartsModel.mergedArtistEntries(current: pool(week), previous: nil, names: pool(overall),
                                                                   index: index, enginePath: enginePath)
            }.value
            self?.arrived(entries, service: .listenBrainz, epoch: epoch, start: start, token: t) { service.chartsModel.resolveAvatars($0) }
        }
    }

    private func refreshLastfm(_ service: LastfmStatsService, start: Date) {
        guard !service.dailyFullSyncing, !service.keyRejected, !service.readsPaused else { return }
        let epoch = service.accountEpoch
        if let stamp, stamp.service == .lastfm, stamp.epoch == epoch, stamp.windowStart == start,
           Date().timeIntervalSince(stamp.at) < Self.lastfmTTL { return }
        stamp = Stamp(service: .lastfm, epoch: epoch, windowStart: start, revision: nil, at: Date())
        let t = UUID()
        token = t
        let enginePath = LyrimusePaths.bundledEnginePath
        Task { [weak self] in
            guard let rows = await service.weekArtistTally(from: start) else {
                self?.arrived(nil, service: .lastfm, epoch: epoch, start: start, token: t) { _ in }
                return
            }
            let pool = Array(rows.prefix(ListenBrainzStats.artistPoolCount))
            let entries: [ListeningChartEntry]? = pool.isEmpty ? [] : await Task.detached(priority: .utility) {
                ListenBrainzChartsModel.mergedArtistEntries(current: pool, previous: nil, enginePath: enginePath)
            }.value
            self?.arrived(entries, service: .lastfm, epoch: epoch, start: start, token: t) { service.resolveIdleArtistAvatars($0.map(\.name)) }
        }
    }

    /// 晚到的旧结果丢掉。没算成时清掉手上那份、下一轮重算(别拿之前算的数接着画)。
    private func arrived(_ entries: [ListeningChartEntry]?, service: ListeningService, epoch: Int, start: Date, token t: UUID,
                         avatars: ([ListeningChartEntry]) -> Void) {
        guard token == t else { return }
        guard let entries else {
            stamp = nil
            result = nil
            links = [:]
            return
        }
        result = Result(service: service, epoch: epoch, windowStart: start, entries: entries)
        let shown = Array(entries.prefix(Self.shownCount))
        avatars(shown)
        resolveLinks(shown, token: t)
    }

    /// 只读 MusicBrainz 身份缓存和平台主页缓存(`ChartAppLinks.artist`),两份文件都在后台读;晚到的旧结果丢掉。
    private func resolveLinks(_ entries: [ListeningChartEntry], token t: UUID) {
        let wanted = entries.map { (name: $0.name, names: [$0.name] + ($0.artistNames ?? []), mbid: $0.mbid ?? $0.artistMBIDs?.first) }
        Task { [weak self] in
            let out = await Task.detached(priority: .utility) { () -> [String: ChartAppLinks] in
                let mbids = ArtistPlatformPages.loadMBIDs()
                let pages = PlatformPagesCache.load()
                var out: [String: ChartAppLinks] = [:]
                for w in wanted {
                    out[w.name] = ChartAppLinks.artist(names: w.names, serviceMBID: w.mbid, mbids: mbids, pages: pages)
                }
                return out
            }.value
            guard let self, self.token == t, out != self.links else { return }
            self.links = out
        }
    }

    /// `debug/state` 的 `idleWeekArtists`:当前数据源此刻能画的几位和各自次数,没有时空数组。
    func debugState(_ source: (any ListeningStatsSource)?) -> Any {
        guard let source else { return [Any]() }
        return top(for: source).map { ["name": $0.name, "count": $0.playcount, "names": $0.artistNames ?? [$0.name]] as [String: Any] }
    }
}
