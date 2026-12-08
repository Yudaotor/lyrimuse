import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lastfm-breakdown")

/// 「第 N 次听」合并明细的取数。一个弹框一个实例,弹出时建、关掉即弃,不缓存 ——
/// 这是用户主动点开的一次性核对,每次都该看到 Last.fm 此刻的账,而不是上次点开时的快照。
///
/// 取法:`LastfmStatsService.playCountFamily` 给出本尊 + 查次数时真正问过的那批孪生写法,每种
/// 写法各查一页 `user.getTrackScrobbles`(limit 200,并发,走同一个限速队列、interactive 优先级),
/// 合成 `PlayCountBreakdown`。绝大多数歌一轮就拉完;几百次的歌由「加载更早的」按写法逐页补。
///
/// 取数**失败**的写法不静默丢:那会让「合并了哪些」这个清单缺一项而用户毫无察觉 —— 正好违背这个
/// 弹框的目的。失败的写法留在清单里标出来,合计不算它,编号整体停掉(见 PlayCountBreakdown.Variant.failed)。
/// 请求成功但 `total == 0` 的写法才是真的「不存在」(索引未建成时退回的猜枚举会有这种),不显示。
///
/// ListenBrainz 的行(`service == .listenBrainz`)不发请求:各写法的逐次收听取自本机收听历史
/// (`ListenBrainzStatsService.breakdownFamily`),同样每种写法 200 条一页,「加载更早的」往下切。见 12 章决策 135。
@MainActor
final class PlayCountBreakdownLoader: ObservableObject {
    enum State: Equatable { case loading, loaded, failed }

    static let pageSize = 200

    let artist: String
    let title: String
    let service: ListeningService

    @Published private(set) var state: State = .loading
    @Published private(set) var breakdown: PlayCountBreakdown?
    @Published private(set) var loadingOlder = false

    /// 各写法的累积输入(跨「加载更早的」几轮),`build` 每次从这里整份重算。
    private var inputs: [PlayCountBreakdownMath.VariantInput] = []
    /// 各写法已拉到第几页(0 = 还没拉过/失败)。
    private var pagesFetched: [Int] = []
    /// `load()` 每跑一次加一。`loadOlder()` 每等完一页都要核对:等的时候用户点了「重试」,`inputs` 已经整份换成
    /// 新的一批(可能更短),按旧下标写进去会越界崩溃,就算不越界也是写错了行。
    private var generation = 0
    /// ListenBrainz:各写法全部的逐次收听(新的在前),跟 `inputs` 同序;「加载更早的」从这里多切一页。
    private var localPlays: [[(date: Date, album: String?)]] = []

    init(artist: String, title: String, service: ListeningService = .lastfm) {
        self.artist = artist
        self.title = title
        self.service = service
    }

    func load() async {
        generation += 1
        let myGeneration = generation
        state = .loading
        if service == .listenBrainz {
            await loadListenBrainz(myGeneration)
            return
        }
        let family = LastfmStatsService.shared.playCountFamily(artist: artist, title: title)
        let base = family[0]
        // 并发拉每种写法的第一页。结果按 index 归位,顺序不依赖谁先回来。
        var pages = [LastfmStatsService.TrackScrobblesPage?](repeating: nil, count: family.count)
        await withTaskGroup(of: (Int, LastfmStatsService.TrackScrobblesPage?).self) { group in
            for (i, member) in family.enumerated() {
                group.addTask { @MainActor in
                    (i, await LastfmStatsService.shared.fetchTrackScrobbles(
                        artist: member.artist, title: member.title, page: 1, limit: Self.pageSize))
                }
            }
            for await (i, page) in group { pages[i] = page }
        }
        // 等的时候又点了一次「重试」:结果归那一次,这一次作废。
        guard myGeneration == generation else { return }
        var built: [PlayCountBreakdownMath.VariantInput] = []
        var fetched: [Int] = []
        for (i, member) in family.enumerated() {
            let isSelf = i == 0
            guard let page = pages[i] else {
                // 本尊都没拿到 → 整个弹框失败态(没有主体可展示);孪生失败 → 留一行标出来。
                if isSelf {
                    logger.error("breakdown: self fetch failed for \(member.artist, privacy: .public) - \(member.title, privacy: .public)")
                    state = .failed
                    return
                }
                built.append(.init(artist: member.artist, title: member.title, total: 0, isSelf: false,
                                   reasons: PlayCountFoldExplainer.reasons(base: base, variant: member),
                                   plays: [], failed: true))
                fetched.append(0)
                continue
            }
            // 真的没有这个条目(猜枚举里不存在的写法)—— 不是合并进来的东西,不列。本尊 0 次也照列:
            // 用户点的就是它,空着比消失好懂。
            if !isSelf && page.total == 0 { continue }
            built.append(.init(artist: member.artist, title: member.title, total: page.total, isSelf: isSelf,
                               reasons: isSelf ? [] : PlayCountFoldExplainer.reasons(base: base, variant: member),
                               plays: page.plays))
            fetched.append(1)
        }
        inputs = built
        pagesFetched = fetched
        breakdown = PlayCountBreakdownMath.build(inputs)
        state = .loaded
        logger.notice("breakdown: \(base.artist, privacy: .public) - \(base.title, privacy: .public) → \(built.count, privacy: .public) variants, \(self.breakdown?.plays.count ?? 0, privacy: .public) plays loaded, total \(self.breakdown?.total ?? 0, privacy: .public)")
    }

    private func loadListenBrainz(_ myGeneration: Int) async {
        let groups = await ListenBrainzStatsService.shared.breakdownFamily(artist: artist, title: title)
        guard myGeneration == generation else { return }
        guard let groups, let base = groups.first else {
            logger.error("breakdown: listenbrainz history not ready for \(self.artist, privacy: .public) - \(self.title, privacy: .public)")
            state = .failed
            return
        }
        var built: [PlayCountBreakdownMath.VariantInput] = []
        var all: [[(date: Date, album: String?)]] = []
        for (i, g) in groups.enumerated() {
            let plays = g.plays.map { (date: Date(timeIntervalSince1970: TimeInterval($0.t)), album: $0.album) }
            built.append(.init(artist: g.artist, title: g.title, total: plays.count, isSelf: i == 0,
                               reasons: i == 0 ? [] : PlayCountFoldExplainer.reasons(base: (base.artist, base.title),
                                                                                    variant: (g.artist, g.title)),
                               plays: Array(plays.prefix(Self.pageSize))))
            all.append(plays)
        }
        localPlays = all
        inputs = built
        pagesFetched = Array(repeating: 1, count: built.count)
        breakdown = PlayCountBreakdownMath.build(inputs)
        state = .loaded
    }

    /// 给每个还没拉完的写法再拉一页。串行、按写法顺序 —— 这是用户点了才发生的补页,不值得并发。
    func loadOlder() async {
        guard !loadingOlder, let current = breakdown, current.canLoadOlder else { return }
        if service == .listenBrainz {
            for i in inputs.indices where i < localPlays.count && i < pagesFetched.count {
                pagesFetched[i] += 1
                inputs[i].plays = Array(localPlays[i].prefix(Self.pageSize * pagesFetched[i]))
            }
            breakdown = PlayCountBreakdownMath.build(inputs)
            return
        }
        loadingOlder = true
        defer { loadingOlder = false }
        let myGeneration = generation
        for (i, variant) in current.variants.enumerated() where !variant.failed && !variant.exhausted {
            guard i < pagesFetched.count else { break }
            let next = pagesFetched[i] + 1
            guard let page = await LastfmStatsService.shared.fetchTrackScrobbles(
                artist: variant.artist, title: variant.title, page: next, limit: Self.pageSize)
            else { continue } // 这一页没拿到:原地不动,下次再点再试;不把这一写法标成 failed
            // 等这一页的时候点了「重试」:inputs 已经是新的一批,这一轮补页整个作废。
            guard myGeneration == generation, i < inputs.count else { return }
            // 两页之间进来了新收听时,新一页开头会重复上一页末尾那几行(见 appendingPage)。
            inputs[i].plays = PlayCountBreakdownMath.appendingPage(
                existing: inputs[i].plays, page: page.plays, previousTotal: inputs[i].total, newTotal: page.total)
            // total 以最新一页为准(期间可能又 scrobble 了一次)。
            inputs[i].total = page.total
            pagesFetched[i] = next
        }
        breakdown = PlayCountBreakdownMath.build(inputs)
    }
}
