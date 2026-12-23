import Combine
import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lastfm-stats")

/// Last.fm 信息页(AccountLinkingTab 的 Last.fm 卡)的数据层:档案数字、最近 scrobble、
/// 三种 Top 榜。请求全走只读接口,用桥接那把 API Key,不需要签名,由 Swift 直连;最近记录另有
/// 引擎落盘的 feed 当主来源(见 engine feed 一节)。
///
/// ## 请求节奏
///
/// 进页面拉 getInfo + 两个计数 + 最近列表 + 当前分段的榜单;其余分段**切到才请求**。
/// 结果按 15 分钟 TTL 缓存在内存里,期间重进不再请求 —— 这页在设置窗里,被反复开关是
/// 常态,不能每次都打五个请求出去。
///
/// ## 为什么用 JSONSerialization 而不是 Codable
///
/// Last.fm 的 JSON 键长这样:`@attr`、`#text`、数字全是字符串、单元素数组会塌成对象。
/// 给它建 Codable 模型要写一堆 CodingKeys + 兼容初始化器,换 JSONSerialization 按路径
/// 取反而直白,错了也只是那一块显示为空,不会整个解码失败把别的数据一起拖下水。
@MainActor
final class LastfmStatsService: ObservableObject {
    static let shared = LastfmStatsService()

    private init() {
        // 快照和前几页最近记录的翻页缓存都在启动时**主动**加载(不像 titleForms/dailySnapshot
        // 那样惰性、等第一次用到才读)——翻页缓存存在的意义就是"翻页那一刻立刻有内容"。
        // 读和解在后台,并进来之后再读第一份 feed(通常比快照新,要盖在快照上面)。
        loadPersistedState()
        startFeedWatcher()
        // 结论按配置里的个人 key 算:换 key、清 key 也要重算,引擎歇着时结论文件不变,不能只等它。
        engineReadBlockSub = LastfmMirrorStatusWatcher.shared.$keyHealth.map { _ in () }
            .merge(with: LastfmMirrorStatusWatcher.shared.$readsDebugOverride.map { _ in () },
                   ConfigStore.shared.$lastfmScrobbleAPIKey.map { _ in () },
                   ConfigStore.shared.$lastfmAPIKey.map { _ in () })
            .sink { [weak self] in
                Task { @MainActor in self?.refreshEngineReadBlock() }
            }
    }

    /// 只读请求被拒(统计类接口要 key 的所有者订阅 Last.fm Pro,scrobble 不受影响):这边自己的请求撞上了,或者引擎记的
    /// 结论里能用的 key 都被拒(桥接每轮都在读,通常比这边先撞上)。统计页、最近记录按它给出说明,不只是空着。
    /// 判据见 `LastfmErrorClassifier`、`LastfmKeyPolicy.readBlock`。写入那条线(状态文件)不看这里。
    /// `debug/lastfm-reads` 盖着时只看盖上去的那份,这边请求的真实结果不算。
    var keyRejected: Bool { (keyRejectedByRequest && !readsOverridden) || engineReadBlock.blocked }
    /// 这边最近一次请求被归成 key 被拒;下一次请求成功就复位。
    @Published private(set) var keyRejectedByRequest = false
    /// `keyRejectedByRequest` 置上的那一刻,`readsPaused` 从它起歇 `LastfmKeyPolicy.recheck`。
    private var keyRejectedByRequestAt: Date?

    /// 只读请求此刻歇着(判据 `LastfmKeyPolicy.readsPaused`):`requestDetailed` 一个都不发;榜单、那年今日、历史同步、
    /// 热力图上点开的那一天在入口就不起这一轮(不占 TTL、不记失败),界面按 `keyRejected` 写要 Pro 的说明。见 12 章决策 168。
    var readsPaused: Bool {
        LastfmKeyPolicy.readsPaused(engineBlocked: engineReadBlock.blocked,
                                    rejectedByRequestAt: keyRejectedByRequest ? keyRejectedByRequestAt : nil,
                                    overridden: readsOverridden, now: Date())
    }
    /// `track.getinfo` 在 key 被拒后歇着的记录(`requestTrackInfo`)。
    private var trackInfoHold = LastfmKeyPolicy.RejectionHold()
    /// 引擎记的只读请求结论(lyrimuse-lastfm-keys.json),`debug/lastfm-reads` 盖着时用它。
    @Published private(set) var engineReadBlock = LastfmKeyPolicy.ReadBlock.clear
    /// 这边最近一次被拒的请求用的是内置 key。
    @Published private(set) var requestRejectedKeyIsBuiltin = false
    private var engineReadBlockSub: AnyCancellable?

    /// 被拒的是内置 key:引擎结论里只读请求只走内置 key 且它被拒,或这边被拒的那次请求用的就是内置 key(只读请求的 key 由
    /// `LastfmAppKeys.readKey` 挑,没填个人 key 或个人 key 被拒时就是内置的)。`debug/state` 报它。
    var builtinKeyRejected: Bool {
        (engineReadBlock.blocked && engineReadBlock.builtin) || (keyRejectedByRequest && requestRejectedKeyIsBuiltin && !readsOverridden)
    }

    /// 个人 key 被拒、内置 key 也被拒(换回内置 key 同样读不通)。`debug/state` 报它。
    var builtinAlsoRejected: Bool { keyRejected && !builtinKeyRejected && engineReadBlock.builtinAlsoRejected }

    /// 个人 key 被拒、只读请求已改用内置 key,统计照常:统计、榜单两段顶部说一句。引擎结论里是这样(`fallback`,
    /// 跟 `LastfmKeyPolicy.readKey` 同一个判据),或这边的请求刚撞上个人 key 被拒、换内置 key 重发成功了。
    var readsUseBuiltinKey: Bool { !keyRejected && (engineReadBlock.fallback || (readsFellBackByRequest && !readsOverridden)) }
    /// 这边的请求个人 key 被拒、换内置 key 重发成功了;之后用个人 key 的请求成功、或个人 key 换了 / 清空了就复位。
    /// 清空个人 key 之后请求全走内置 key,不会再有用个人 key 成功的那一次,只靠前一条复位不了(见 12 章决策 123)。
    @Published private(set) var readsFellBackByRequest = false
    /// `refreshEngineReadBlock` 上次看到的个人只读 key,nil = 还没看过。
    private var lastOwnReadKey: String?

    private var readsOverridden: Bool { LastfmMirrorStatusWatcher.shared.readsDebugOverride != nil }

    /// 按只读请求先用的那把个人 key(同 `credentials`)重算引擎结论。
    private func refreshEngineReadBlock() {
        let c = ConfigStore.shared
        let ownKey = c.lastfmScrobbleAPIKey.isEmpty ? c.lastfmAPIKey : c.lastfmScrobbleAPIKey
        if let last = lastOwnReadKey, last != ownKey {
            if readsFellBackByRequest { readsFellBackByRequest = false }
            // 换了 key:上一把被拒的结论不算这一把的,不然新 key 也要跟着歇满 `LastfmKeyPolicy.recheck`。
            if keyRejectedByRequest { noteKeyRejection(false) }
        }
        lastOwnReadKey = ownKey
        let block = LastfmMirrorStatusWatcher.shared.readBlock(ownKey: ownKey)
        if block != engineReadBlock { engineReadBlock = block }
    }

    /// 这次被拒的是个人 key、还没换过、内置 key 没被拒时交回内置 key(换它重发一次),同时记下个人 key 被拒;否则 nil。
    private func builtinRetryKey(after key: String, fallbackFrom: String?) -> String? {
        guard let b = LastfmKeyPolicy.readRetryKey(rejectedKey: key, builtinFallback: LastfmAppKeys.builtinReadFallback,
                                                   alreadyRetried: fallbackFrom != nil, overridden: readsOverridden) else { return nil }
        LastfmAppKeys.noteOwnReadRejected(key)
        logger.notice("last.fm: own API key rejected for reads, retrying with the built-in key")
        return b
    }

    /// 一次应答归成 key 被拒时记下(连同用的是不是内置 key);这边的请求成功就撤掉。
    private func noteKeyRejection(_ rejected: Bool, key: String? = nil) {
        keyRejectedByRequestAt = rejected ? Date() : nil
        if keyRejectedByRequest != rejected { keyRejectedByRequest = rejected }
        let builtin = rejected && key != nil && key == LastfmAppKeys.builtin?.key
        if requestRejectedKeyIsBuiltin != builtin { requestRejectedKeyIsBuiltin = builtin }
    }

    /// 启动时读过的快照和翻页缓存已经并进来(或者文件不在、读不出)。这之前不读 feed:feed 先到、快照后到,
    /// 快照里更旧的最近记录会把它盖掉。
    private var persistedStateLoaded = false

    /// 启动时的快照和翻页缓存:读和解在后台(14 章决策 194),回主线程按原来的顺序并进来(先快照、再翻页缓存),
    /// 再读第一份 feed。期间换了账号(`resetAll`)就整份丢掉,翻页缓存等用到时按新账号再读。
    private func loadPersistedState() {
        recentPageCacheLoaded = true
        let epoch = accountEpoch
        let snapshotURL = Self.snapshotURL
        let pagesURL = Self.recentPageCacheURL
        Task.detached(priority: .utility) { [weak self] in
            let snapshot = Self.readSnapshot(snapshotURL)
            let pages = Self.readRecentPageCache(pagesURL)
            await self?.finishPersistedLoad(snapshot: snapshot, pages: pages, epoch: epoch)
        }
    }

    private func finishPersistedLoad(snapshot: StatsSnapshot?, pages: RecentPageCacheSnapshot?, epoch: Int) {
        persistedStateLoaded = true
        if epoch == accountEpoch {
            if let snapshot { applySnapshot(snapshot) }
            if let pages { applyRecentPageCache(pages) }
        }
        pollFeedFile()
    }

    // MARK: - engine feed
    //
    // 最近记录 / 正在播放 / 总 scrobble 数的**主来源**是引擎落盘的 lyrimuse-lastfm-recent-feed.json
    // (引擎为了 iPhone 桥接本来就每 15 s 拉一次同一个接口,见 lyrimuse-engine/lastfmfeed.go),App 自己
    // 每 110 s 直连拉一次只是 feed 陈旧时的退路。引擎那条链路更稳(实测 p50 0.4 s、1% 失败;App 直连
    // 走系统代理 p50 1.2 s、p90 6 s、16% 超时),而且"上一首刚 scrobble"引擎当场就知道、会提前拉一次
    // feed,App 这边 10 s 内看到。
    //
    // 数据流:pollFeedFile(5 s 一次 stat,mtime 变了才解码)→ ingestFeed → 跟网络响应
    // **完全同一条** applyRecent 路径落地(作废判据/封面/次数解析/写法收割全都照旧),再把
    // fetchedAt["baseline"] 盖上戳——于是既有的 refreshBaseline 轮询在 feed 健康期间自然早退,
    // feed 一旦陈旧(引擎不在了)轮询就自动接管,不需要一个显式的"模式切换"。
    // 换账号:feed 头部带 username,不符即忽略;引擎在配置变化时会重启重写。

    private static let feedURL = LyrimusePaths.configFile("lyrimuse-lastfm-recent-feed.json")
    private lazy var feedPoller = HiddenAwarePoller(.lastfmFeed) { [weak self] in self?.pollFeedFile() }
    private var feedMTime: Date?
    private let feedReads = SingleFlightBackgroundRead<(mtime: Date, feed: LastfmRecentFeed?)?>()
    private var lastFeed: LastfmRecentFeed?
    /// feed 里已完成的 50 行(RecentTrack 形态,新→旧),composeExactPage 的位置 0 起那份来源。
    private var feedCompletedRows: [RecentTrack] = []

    /// 引擎的 feed 此刻是否"活着"(3 分钟内有写入)。几处**自动**强刷(换歌后 10 s、
    /// 远端会话 45 s)先问它:feed 在的话那些刷新纯属重复,新内容会自己到。手动刷新不问。
    /// 屏幕看不见、这边停着没读时手上那份会变旧,不等于引擎停了:照算活着,补读那一拍之后再按真的判。
    var feedIsFresh: Bool { feedPoller.isBehind || (lastFeed?.isFresh() ?? false) }

    private func startFeedWatcher() {
        feedPoller.start()
    }

    /// 常态代价是一次 stat;mtime 没变什么都不做。stat、读、解都在后台,上一次没回来不再派,回主线程只 ingest(14 章决策 194)。
    private func pollFeedFile() {
        guard persistedStateLoaded, credentials != nil else { return }
        let url = Self.feedURL
        let known = feedMTime
        feedReads.start(read: { Self.readFeed(url, ifChangedFrom: known) }) { [weak self] result in
            guard let self, let result, result.mtime != self.feedMTime else { return }
            self.feedMTime = result.mtime
            if let feed = result.feed { self.ingestFeed(feed) }
        }
    }

    /// `debug/state` 用:启动时的快照并进来没有、读到的 feed 的 mtime(秒)和头部、最近记录第一页几行。
    var debugState: [String: Any] {
        ["persistedStateLoaded": persistedStateLoaded,
         "feedMTime": feedMTime.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
         "feedTotal": lastFeed.map { $0.total as Any } ?? NSNull(),
         "feedNowPlaying": lastFeed?.nowPlaying.map { $0.title as Any } ?? NSNull(),
         "recentRows": recent.count,
         "keyRejected": ["byRequest": keyRejectedByRequest, "byEngine": engineReadBlock.blocked, "builtin": builtinKeyRejected],
         "readsPaused": readsPaused,
         "familyIndex": familyIndexDebugState,
         "localAliases": ["revision": localAliasRevision, "refreshes": localAliasRefreshes, "applied": localAliasesApplied, "titleFormsLoaded": titleFormsLoaded,
                          "credentialsHidden": debugCredentialsHidden]]
    }

    /// 写法族索引有几族、几条写法、一份跟族内顺序无关的摘要(FNV-1a,按「族键 + 族内各写法的次数键」排序后算),后台是否正在建。
    private var familyIndexDebugState: [String: Any] {
        let lines = primaryCreditFamilies.map { key, family in
            ([key] + family.map { Self.playCountKey(artist: $0.artist, title: $0.title) }.sorted()).joined(separator: "\t")
        }.sorted()
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in lines.joined(separator: "\n").utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return ["families": primaryCreditFamilies.count, "forms": primaryCreditFamilies.values.reduce(0) { $0 + $1.count },
                "digest": String(hash, radix: 16), "building": familyIndexBuild != nil]
    }

    /// feed 的 mtime 跟 `known` 不同才读解;没变或文件不在是 nil。
    private nonisolated static func readFeed(_ url: URL, ifChangedFrom known: Date?) -> (mtime: Date, feed: LastfmRecentFeed?)? {
        guard let mtime = FileIO.modificationDate(url), mtime != known else { return nil }
        return (mtime, FileIO.read(url).flatMap(LastfmRecentFeed.decode))
    }

    /// Last.fm 给的图 URL → 过滤掉"万能占位星"后的 URL(规则在 LyrimuseCore.LastfmImage)。
    private static func filteredImageURL(_ raw: String?) -> URL? {
        LastfmImage.usable(raw).flatMap(URL.init(string:))
    }

    /// 设置侧栏身份区的头像 URL(见 Settings/SettingsSidebarChrome.swift):`user.getinfo`
    /// 的 image 数组里挑最大的那张;用户没设头像时 Last.fm 给的是占位星,过滤成 nil(由调用方退回
    /// 品牌图)。只认当前凭据对应的那个用户名,换过账号就不给旧账号取图。走统一的 request 通道,
    /// 限速与审计日志都在那边。
    func fetchUserAvatarURL(user: String) async -> URL? {
        guard let cred = credentials, cred.user == user else { return nil }
        guard let json = await request(method: "user.getinfo", cred: cred),
              let userObject = json["user"] as? [String: Any],
              let images = userObject["image"] as? [[String: Any]] else { return nil }
        for size in ["extralarge", "large", "medium", "small"] {
            if let raw = images.first(where: { ($0["size"] as? String) == size })?["#text"] as? String,
               let url = Self.filteredImageURL(raw) {
                return url
            }
        }
        return nil
    }

    /// `user.getinfo` 应答里的 `user` 对象(头像、Spotify 连接的到期时间都在这一层),连同查的是哪个账号;没有可用凭据、
    /// 或没问成时为 nil。后台优先级,不抢界面上正在等的请求。
    func fetchUserInfo() async -> (user: String, info: [String: Any])? {
        guard let cred = credentials,
              let json = await request(method: "user.getinfo", cred: cred, priority: .background),
              let info = json["user"] as? [String: Any] else { return nil }
        return (cred.user, info)
    }

    /// 当前凭据对应的 Last.fm 用户名;没有可用凭据时为 nil。
    var credentialUser: String? { credentials?.user }

    /// 简介兜底(`EditorialNotesStore`)的一次资料查询:`album.getInfo` / `artist.getInfo` / `track.getInfo`,走同一条限速与退避通道。
    /// 没连 Last.fm 账号返回 nil。`notFound` = Last.fm 明确没有这个条目(error 6)。
    func fetchEditorialInfo(method: String, extra: [String: String]) async -> (json: [String: Any]?, notFound: Bool)? {
        guard let cred = credentials else { return nil }
        return await requestDetailed(method: method, cred: cred, extra: extra, priority: .interactive)
    }

    /// 把一份 feed 并进界面状态。理由与流程见本节头注。
    private func ingestFeed(_ feed: LastfmRecentFeed) {
        guard let cred = credentials, feed.username == cred.user else { return }
        let fresh = feed.isFresh()
        // 心跳重写(内容没变、只有 fetchedAt 变了,引擎每 60 s 一次)只当"引擎还活着"
        // 的信号:盖 baseline 的戳就够,不必再把 50 行重新收割/重新 applyRecent 一遍——那会让
        // 列表每分钟白重排一次、还把正在飞的手动刷新响应作废掉。
        // "今天"要在这里算一遍(心跳路径也算):跨零点时没有任何新内容,但今天该归零。
        if !dailyLoaded { loadDailySnapshot() }
        let now = Date()
        let todayStart = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        let counted = todayCountedBase(todayStart: todayStart, now: now)
        let today = LastfmRecentFeed.todayCount(
            rowUTS: feed.tracks.compactMap(\.uts), todayStart: todayStart,
            countedToday: counted.count, countedThrough: counted.through)
        // 过了零点、日桶还停在昨天:补一轮增量(自带 15 分钟节流和单飞),不然「近 7 天」里昨天那格
        // 一直是半截。
        if dailySyncedThrough > 0, dailySyncedThrough < todayStart { syncHistoryIfNeeded() }
        if let prev = lastFeed, prev.total == feed.total, prev.nowPlaying == feed.nowPlaying,
           prev.tracks == feed.tracks {
            lastFeed = feed
            if today.exact {
                mergeOverview(total: nil, today: today.count, week: nil)
            } else {
                refreshTodayCountIfNeeded()
            }
            if fresh, overview != nil { fetchedAt["baseline"] = Date() }
            return
        }
        lastFeed = feed

        // feed 行 → RecentTrack,dup 编号规则跟 parseRecent 逐字一致(同一时刻+同一首歌才编号)。
        var dupCount: [String: Int] = [:]
        let toRow: (LastfmRecentFeed.Track) -> RecentTrack = { t in
            let dupKey = "\(t.uts.map { String(Int($0)) } ?? "np")|\(t.artist)|\(t.title)"
            let dup = dupCount[dupKey, default: 0]
            dupCount[dupKey] = dup + 1
            return RecentTrack(dup: dup, title: t.title, artist: t.artist, album: t.album,
                               imageURL: Self.filteredImageURL(t.image),
                               date: t.uts.map { Date(timeIntervalSince1970: $0) })
        }
        let completed = feed.tracks.filter { !$0.title.isEmpty }.map(toRow)
        if LastfmPageComposer.lateInsertDetected(
            previousUTS: feedCompletedRows.compactMap { $0.date?.timeIntervalSince1970 },
            currentUTS: completed.compactMap { $0.date?.timeIntervalSince1970 }) {
            dropDeepRecentPageCache(reason: "an older scrobble was inserted")
        }
        feedCompletedRows = completed
        wallRevision += 1
        var page1 = Array(completed.prefix(Self.recentPageSize))
        if let np = feed.nowPlaying, !np.title.isEmpty { page1.insert(toRow(np), at: 0) }

        // 写法索引的常态收割:50 行全收,不只显示的那 20 行(零请求,见 harvestTitleForm)。
        for r in completed where !r.artist.isEmpty { harvestTitleForm(artist: r.artist, title: r.title) }

        // 第 1 页(和凑得齐的第 2 页)进翻页缓存并盖新鲜戳——goToPage 翻回来零请求。
        recentPageCache[1] = page1
        recentPageCacheTotal[1] = feed.total
        fetchedAt[Self.recentPageCacheKey(1)] = Date()
        if completed.count >= Self.recentPageSize * 2 {
            recentPageCache[2] = Array(completed[Self.recentPageSize ..< Self.recentPageSize * 2])
            recentPageCacheTotal[2] = feed.total
            fetchedAt[Self.recentPageCacheKey(2)] = Date()
        }

        // 总数/总页数/今天:总数直接来自响应 @attr.total;总页数按 20/页换算(不等 page=1 的网络响应,
        // 冷启动那一屏翻页控件就有页数);今天已在上面从日桶 + feed 派生,
        // 只收精确值:下界拿去盖会把界面上的数字压低,真值由 refreshTodayCountIfNeeded 取回。
        mergeOverview(total: feed.total, today: today.exact ? today.count : nil, week: nil)
        recentTotalPages = LastfmRecentFeed.totalPages(total: feed.total, pageSize: Self.recentPageSize)
        if !today.exact { refreshTodayCountIfNeeded() }

        if recentPage == 1 {
            // 比任何在飞的 page=1 网络响应都新:抬一代,让旧响应回来时作废。
            baselineGen += 1
            applyRecent(page1)
        } else {
            // 停在后面的页时进来新 scrobble:缓存页整体下推,「这一页之前」可能空出一段。
            fillPrecedingRecentGaps()
        }
        // feed 活着 → 给轮询那道 TTL 闸盖戳,它就不会再为同一份数据发请求;feed 陈旧(引擎
        // 不在)→ 不盖,轮询在 110 s 内自然接管。`overview` 还是 nil(新账号第一次、或刚
        // resetAll)时也不盖:mergeOverview 在那种情况下要三个数都到齐才建,而 feed 给不出
        // 近 7 天——让轮询发一轮把 overview 建起来,之后 total/today 就由 feed 持续更新。
        if fresh, overview != nil { fetchedAt["baseline"] = now }
        scheduleSnapshotSave()
        scheduleRecentPageCacheSave()
    }

    /// 单独请求拿回的「今天」真值和拿到的时刻。之后 feed 只要往回够得着这个时刻,就在它上面
    /// 加新行(`todayCountedBase`),不必每来一首都再请求一次。
    private var todayFetched: (dayStart: TimeInterval, count: Int, at: TimeInterval)?

    /// 给 `LastfmRecentFeed.todayCount` 的已知计数:日桶和 `todayFetched` 里取时刻更晚的那个
    /// (不是今天的不算)。
    private func todayCountedBase(todayStart: TimeInterval, now: Date) -> (count: Int?, through: TimeInterval) {
        if let f = todayFetched, f.dayStart == todayStart, f.at > dailySyncedThrough {
            return (f.count, f.at)
        }
        return (dailyCounts[Self.dayKey(now)], dailySyncedThrough)
    }

    private func recordTodayFetched(dayStart: Date, count: Int) {
        todayFetched = (dayStart.timeIntervalSince1970, count, Date().timeIntervalSince1970)
    }

    /// feed 派生不出精确的"今天"(今天已听 >50 首,而且已知计数跟 feed 窗口之间有空档)时,
    /// 补一个最小请求把真值拿回来。走 baselineTTL 节流,后台优先级。
    private func refreshTodayCountIfNeeded() {
        guard !fresh("todaycount", ttl: baselineTTL), let cred = credentials else { return }
        fetchedAt["todaycount"] = Date()
        let epoch = accountEpoch
        Task {
            let dayStart = Calendar.current.startOfDay(for: Date())
            guard let json = await request(method: "user.getrecenttracks", cred: cred,
                                           extra: ["limit": "1", "from": String(Int(dayStart.timeIntervalSince1970))],
                                           priority: .background)
            else {
                if epoch == accountEpoch { fetchedAt["todaycount"] = nil }
                return
            }
            guard epoch == accountEpoch else { return }
            let count = attrTotal(json)
            recordTodayFetched(dayStart: dayStart, count: count)
            mergeOverview(total: nil, today: count, week: nil)
        }
    }

    // MARK: - 模型

    /// 榜单的模型跟 ListenBrainz 那边共用(`ListeningChartModels.swift`,存盘键名不变)。
    typealias ChartKind = ListeningChartKind
    typealias Period = ListeningChartPeriod
    typealias ChartEntry = ListeningChartEntry
    typealias ChartWindow = ListeningChartWindow

    /// 统计卡的三个数,跟 ListenBrainz 那边共用(Core `ListeningOverview`,存盘键名不变)。
    typealias Overview = ListeningOverview

    /// 最近记录的一行,跟 ListenBrainz 那边共用(Core `ListeningRecentTrack`,存盘键名不变)。
    typealias RecentTrack = ListeningRecentTrack

    // MARK: - 状态

    @Published private(set) var overview: Overview?
    @Published private(set) var recent: [RecentTrack] = []
    /// 最近记录一页放多少条。分页而不是一路展开:一路展开会把一页撑到上百行(整页越滚越长、
    /// 每页刷新都要给上百首查播放次数),而看历史本来就是翻页的事,不是无限长列表。
    static let recentPageSize = 20
    /// 当前第几页(1 起)。存在服务里而不是视图里 —— 定时刷新和换歌强刷都走
    /// refreshBaseline,得按用户正在看的那一页重拉。
    @Published private(set) var recentPage = 1
    /// 总页数(来自响应的 @attr.totalPages),给翻页控件显示和封顶。
    @Published private(set) var recentTotalPages = 1
    /// 正在翻页(按钮转圈用)。跟 baselineFailed 分开:翻页失败不该把整卡换成失败态,
    /// 当前这页还好好的。
    @Published private(set) var recentPaging = false
    /// 最近记录最后一次**成功**拉到内容的时刻。给卡片头显示"几分钟前更新"。
    /// 刻意不从快照恢复:那是上次会话的数据,标成"刚刚更新"是撒谎;首次刷新落地后才有值。
    @Published private(set) var recentUpdatedAt: Date?

    /// 每页最近记录的本地缓存,翻回看过的页不用再请求、不转圈。只缓存原始行(`RecentTrack`),
    /// 不缓存"第 N 次听"这类衍生值——那些是 LastfmStatsSection 的 `recentRuns` 从 `trackPlayCounts` 算的,
    /// 数字永远反映当下真实状态,不会因为翻页缓存而显示过期次数。
    ///
    /// 取舍:分页是"最新 N 条"上的偏移量,新增 scrobble 会让所有页码整体下移一格——
    /// 缓存的历史页因此不是绝对精确的"某一页永远长这样",而是"上次看到的样子"。用户翻页
    /// 浏览历史时几乎不会在两次访问之间产生大量新 scrobble 去挪动页码边界,而"每次翻页都
    /// 转圈"是每天都会撞上的体验问题。
    private var recentPageCache: [Int: [RecentTrack]] = [:]
    /// 每个缓存页**抓取时**的账号总数(`@attr.total`)。有它才能算出这一页在当下的真实偏移
    /// (总数每涨 k,所有页边界整体下移 k 行),见 LastfmPageComposer / composeExactPage。
    /// 没有记录的页(老文件)只能原样端上、背后重拉。
    private var recentPageCacheTotal: [Int: Int] = [:]
    /// recentPageCache 的新鲜度窗口。比 baselineTTL(110s,给"正在看的这一页"用)更长——
    /// 历史页比"当下"稳定得多,翻回去时没必要按同一把尺子频繁作废。
    private static let recentPageCacheTTL: TimeInterval = 5 * 60
    /// 主动预取 + 落盘的页数。只覆盖"前几页"而不是全部历史:分页浏览的页数可能上千,没必要也
    /// 不该把每一页都构造成完整 RecentTrack(封面/次数解析是按需的,提前对几千页做这件事就是
    /// 一次性打爆请求量)。10 页覆盖"刚连上账号就随手往前翻几页看看"这个最常见的场景。
    private static let recentPagePrefetchCount = 10
    /// 补「这一页之前」的空洞最多抓几页;缺得更多(直接跳到很深的页)就不补,那一页不显示次数。
    private static let recentGapFillMaxPages = 5
    /// 补完空洞、「这一页之前」的行变了时加一:`precedingRecentRows` 读的是不发布的翻页缓存,界面靠它重算「第 N 次听」。
    @Published private(set) var recentPrecedingRevision = 0
    /// 补空洞抓回来的页(页号、抓取时总数、原始行),只在内存里,当拼页的额外来源。不写进 `recentPageCache`:
    /// 那里按页号只存一份,覆盖掉的旧版本此刻正顶着更后面的位置,覆盖了空洞只会往后挪。
    private var recentGapSources: [(page: Int, total: Int, rows: [RecentTrack])] = []
    private var recentPageCacheLoaded = false
    private var recentPagesPrefetching = false
    private var recentPageCacheSaveTask: Task<Void, Never>?

    private struct RecentPageCacheSnapshot: Codable {
        var username: String
        /// 键用字符串——JSONEncoder 对 `[Int: T]` 的编码格式不直观(取决于 Foundation
        /// 版本,不是稳定的"数字字符串键"对象),不如显式转成 String,跟 charts 用
        /// 复合字符串键同一个理由。
        var pages: [String: [RecentTrack]]
        /// 「第 N 次听」次数,范围限定在 `pages` 里实际出现过的曲目。跨重启持久化:重开 App
        /// 不必把前几页的次数再问一遍 Last.fm。老快照文件没有这个字段,解码时为 nil,视作空——不是错误。
        var playCounts: [String: Int]?
        /// 写这份快照时次数表的口径版本(mergedCountsVersion)。对不上时 playCounts 不还原,同主快照:
        /// 旧口径的次数并回来会一直挂到翻到那一页、标过期重取为止。老文件没有 → nil,同样当作对不上。
        var mergedCountsVersion: Int?
        /// 已经问过、确认"那边没有次数"的曲目(同样限定在 `pages` 范围内)——没有这份
        /// 名单的话,这批曲目每次重启都要重新问一遍才能再得出同一个"没有"的结论,一样是
        /// 白白的重复请求。
        var playCountUnavailable: [String]?
        /// 每页抓取时的账号总数(页码字符串键,同 pages)。老文件没有 → nil。
        var totals: [String: Int]?
        /// "那边没有次数"结论的记录时刻(unix 秒)与连续命中次数,给退避重探用
        /// (PlayCountUnavailableBackoff)。老文件没有 → nil:名单里有、这两张表里
        /// 没有的键当作"欠一次重探",下轮 resolvePlayCounts 就重问一次(见 playCountUnavailableDue)。
        var playCountUnavailableAt: [String: Double]?
        var playCountUnavailableStrikes: [String: Int]?
        /// 写这份快照时「查不到次数」的判据版本(playCountRuleVersion)。版本对不上时,名单里的键
        /// 丢掉退避时间戳 —— 按上面那条「欠一次重探」的语义,下一轮立刻按新判据重查,不必等退避到期。
        /// 老文件没有 → nil,同样当作对不上。
        var playCountRule: Int?
        /// 封面兜底的结论,范围同 playCounts:第③级(track.getinfo)取到的图和同专辑共用的那张、第⑤级(Apple Music 目录)
        /// 取到的图,以及这两级「那边没有」的记录时刻与连续次数(CoverUnavailableLedger)。主快照只带第一页的这几样。
        /// 老文件没有 → nil。见 12 章决策 47。
        var recentTrackCovers: [String: URL]?
        var recentAlbumCovers: [String: URL]?
        var catalogCovers: [String: URL]?
        var coverUnavailableAt: [String: Double]?
        var coverUnavailableStrikes: [String: Int]?
        var catalogCoverUnavailableAt: [String: Double]?
        var catalogCoverUnavailableStrikes: [String: Int]?
        /// 写这份快照时第⑤级「那边没有」的判据版本(catalogCoverRuleVersion)。对不上时那份记录不恢复,下一轮按新判据重问。
        /// 老文件没有 → nil,同样当作对不上。
        var catalogCoverRule: Int?
    }

    /// 第⑤级(Apple Music 目录)「那边没有」的判据版本,判据变宽时加一。
    /// 1 = 非美区店面有结果但挑不出时再问美区(MusicCatalogSearch.storefrontAfterNoMatch,12 章决策 153)。
    static let catalogCoverRuleVersion = 1

    /// 「查不到次数」的判据版本。判据变宽(能把以前查不到的查出来)时加一,旧快照里那批「查不到」
    /// 才会马上重查一次,而不是按 1 h 到 6 h 到 24 h 的退避干等。
    /// 2 = track.getinfo 查无此条时回退 user.getTrackScrobbles。
    private static let playCountRuleVersion = 2

    private static let recentPageCacheURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-recent-pages.json")

    /// 启动时加载一次(见 init),resetAll 之后用到时再补加载;按 username 校验(跟
    /// loadTitleForms/loadDailySnapshot 同一套模式),换账号不吃旧缓存。刻意**不**恢复对应的
    /// fetchedAt:磁盘上写的是"上次退出时的样子",不代表"现在还新鲜"。让它走 goToPage 里的
    /// stale-while-revalidate——缓存内容立刻可用(不转圈),该不该在背后悄悄重取交给新鲜度判断。
    private func loadRecentPageCache() {
        recentPageCacheLoaded = true
        guard credentials != nil, let snap = Self.readRecentPageCache(Self.recentPageCacheURL) else { return }
        applyRecentPageCache(snap)
    }

    private nonisolated static func readRecentPageCache(_ url: URL) -> RecentPageCacheSnapshot? {
        guard let data = FileIO.read(url) else { return nil }
        return FileIO.decodeJSON(RecentPageCacheSnapshot.self, from: data, source: url)
    }

    /// 读好的翻页缓存并进内存。只补内存里还没有的页:启动时后台读回来之前,已经从网络或 feed 拿到的页更新。
    private func applyRecentPageCache(_ snap: RecentPageCacheSnapshot) {
        guard let cred = credentials, snap.username == cred.user else { return }
        for (k, v) in snap.pages {
            guard let page = Int(k), recentPageCache[page] == nil else { continue }
            recentPageCache[page] = v
            if let t = snap.totals?[k] { recentPageCacheTotal[page] = t }
        }
        // 用 merge/formUnion 而不是直接赋值:主快照(applySnapshot,只覆盖第一页)已经
        // 先加载过,这里只补它没有的键,不拿这份(可能更旧一点的)数据倒退已经更新的值——
        // 两者理论上不会真的冲突,但这个方向的合并成本为零,不需要争论"会不会撞上"。
        if snap.mergedCountsVersion == Self.mergedCountsVersion, let counts = snap.playCounts, !counts.isEmpty {
            trackPlayCounts.merge(counts) { current, _ in current }
        }
        if let unavailable = snap.playCountUnavailable, !unavailable.isEmpty {
            playCountUnavailable.formUnion(unavailable)
        }
        // 封面结论跟次数的判据版本无关,排在下面那道闸前面。
        restoreRecentPageCovers(from: snap)
        // 判据版本对不上:名单照收,但不恢复退避状态 —— 这批键下一轮按新判据重查一次(见 playCountRule)。
        guard snap.playCountRule == Self.playCountRuleVersion else { return }
        if let at = snap.playCountUnavailableAt {
            for (k, t) in at where playCountUnavailableAt[k] == nil {
                playCountUnavailableAt[k] = Date(timeIntervalSince1970: t)
            }
        }
        if let strikes = snap.playCountUnavailableStrikes {
            for (k, n) in strikes where playCountUnavailableStrikes[k] == nil { playCountUnavailableStrikes[k] = n }
        }
    }

    /// 翻页缓存里存着的封面结论并回内存:同上只补没有的键。并进了图的话,实时行复用的两张索引跟着重建。
    private func restoreRecentPageCovers(from snap: RecentPageCacheSnapshot) {
        var merged = false
        if let c = snap.recentTrackCovers, !c.isEmpty {
            recentTrackCovers.merge(c) { current, _ in current }
            merged = true
        }
        if let c = snap.recentAlbumCovers, !c.isEmpty {
            recentAlbumCovers.merge(c) { current, _ in current }
            merged = true
        }
        if let c = snap.catalogCovers, !c.isEmpty {
            catalogCovers.merge(c) { current, _ in current }
            merged = true
        }
        coverUnavailable.restore(markedAt: snap.coverUnavailableAt, strikes: snap.coverUnavailableStrikes)
        if snap.catalogCoverRule == Self.catalogCoverRuleVersion {
            catalogCoverUnavailable.restore(markedAt: snap.catalogCoverUnavailableAt, strikes: snap.catalogCoverUnavailableStrikes)
        }
        if merged { rebuildRecentCoverIndex() }
    }

    /// 防抖落盘,同 scheduleTitleFormsSave 的取舍。只落盘前 recentPagePrefetchCount 页——
    /// 翻到再深的历史页留在内存缓存(本次运行期间有效)就够,没必要让磁盘占用跟着"翻过
    /// 多少页历史"无界增长。
    ///
    /// 「第 N 次听」次数/"确认没有次数"名单跟着这份快照一起落盘,但限定在 `capped` 实际
    /// 覆盖的曲目范围内——跟 pages 本身一样有界,不会随"这个账号一共听过多少歌"无界增长:
    /// 只收当前 10 页里出现过的 key,不用另开一套裁剪逻辑。
    /// 封面兜底的结论(拿到的图、两级「没有」)按同一个范围带上,同专辑共用的图按这些行的专辑键。
    private func scheduleRecentPageCacheSave() {
        recentPageCacheSaveTask?.cancel()
        recentPageCacheSaveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let cred = credentials else { return }
            // 落盘前把 **now-playing 那一行**剔掉(`date == nil`):Last.fm 的 `user.getrecenttracks`
            // 会把"正在播放"那首放在**每一页**响应的第一条(它没有 date/uts),而这份缓存是按页存
            // 原始行的 —— 于是每一页都会存下"抓这一页那一刻在放什么",下次展示缓存页时会把一首
            // 早就放完的歌显示成「正在播放」。"正在播放"的真源是本机播放状态,不该由一份磁盘快照来回答。
            // 只在**落盘**这一层剔:内存里那份 `recentPageCache` 保持原样(它是"这一页响应长
            // 什么样"的忠实副本,`goToPage` 的 stale-while-revalidate 靠它立刻上屏),剔在
            // 落盘处才不会影响本次运行期间的行为。
            let capped = recentPageCache
                .filter { $0.key >= 1 && $0.key <= Self.recentPagePrefetchCount }
                .mapValues { $0.filter { $0.date != nil } }
            var scopedKeys = Set<String>()
            var scopedAlbumKeys = Set<String>()
            for rows in capped.values {
                for r in rows {
                    scopedKeys.insert(Self.playCountKey(artist: r.artist, title: r.title))
                    if let ak = Self.albumKey(artist: r.artist, album: r.album) { scopedAlbumKeys.insert(ak) }
                }
            }
            let scopedCounts = trackPlayCounts.filter { scopedKeys.contains($0.key) }
            let scopedUnavailable = playCountUnavailable.intersection(scopedKeys)
            let noCover = coverUnavailable.persisted(scope: scopedKeys)
            let noCatalogCover = catalogCoverUnavailable.persisted(scope: scopedKeys)
            let snap = RecentPageCacheSnapshot(
                username: cred.user,
                pages: Dictionary(uniqueKeysWithValues: capped.map { (String($0.key), $0.value) }),
                playCounts: scopedCounts,
                mergedCountsVersion: Self.mergedCountsVersion,
                playCountUnavailable: Array(scopedUnavailable),
                totals: Dictionary(uniqueKeysWithValues: capped.keys.compactMap { page in
                    recentPageCacheTotal[page].map { (String(page), $0) }
                }),
                playCountUnavailableAt: Dictionary(uniqueKeysWithValues: scopedUnavailable.compactMap { k in
                    playCountUnavailableAt[k].map { (k, $0.timeIntervalSince1970) }
                }),
                playCountUnavailableStrikes: Dictionary(uniqueKeysWithValues: scopedUnavailable.compactMap { k in
                    playCountUnavailableStrikes[k].map { (k, $0) }
                }),
                playCountRule: Self.playCountRuleVersion,
                recentTrackCovers: recentTrackCovers.filter { scopedKeys.contains($0.key) },
                recentAlbumCovers: recentAlbumCovers.filter { scopedAlbumKeys.contains($0.key) },
                catalogCovers: catalogCovers.filter { scopedKeys.contains($0.key) },
                coverUnavailableAt: noCover.markedAt, coverUnavailableStrikes: noCover.strikes,
                catalogCoverUnavailableAt: noCatalogCover.markedAt, catalogCoverUnavailableStrikes: noCatalogCover.strikes,
                catalogCoverRule: Self.catalogCoverRuleVersion)
            let url = Self.recentPageCacheURL
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snap) else { return }
                FileIO.write(data, to: url)
            }.value
        }
    }

    /// 主动把前 10 页补齐(缺哪页补哪页,不是"全有全无")。触发点两处:①首次全量扫描
    /// 收尾(见 syncHistoryIfNeeded 的 full 分支),覆盖"新账号首次连接";②
    /// ensureFirstSyncBootstrap 的"已经同步过"快速路径,覆盖"老账号还没预取过"——
    /// 两者共用同一个幂等函数,谁触发都行,缺什么补什么,不会因为历史扫描已经跑过就
    /// 永远跳过这一步。
    ///
    /// 只请求原始分页 JSON、存行数据,**不调** `applyRecent`——那个函数会把 `recent =
    /// rows` 直接写成"当前正在显示的那一页",对着一个此刻没人在看的预取页调它,会把真正
    /// 显示的那一页内容整个换掉,是个真正的正确性问题,不只是"浪费额度"。
    ///
    /// 「第 N 次听」那一列(`resolvePlayCounts`,一首一个 track.getinfo)也跟着这次预取用
    /// `.background` 优先级提前排上:这 10 页本来就是"大概率会被翻到"才值得预取,不排的话
    /// 翻到没看过的页,那一列要等好几秒才填出来。这跟"不调 applyRecent"不矛盾:
    /// `resolvePlayCounts` 只写 `trackPlayCounts`/`recentTrackCovers` 这些按曲目索引的全局字典,
    /// 不碰 `recent`/`recentPage` 这些描述"当前显示的是哪一页"的状态。
    /// 对**已经缓存过原始行**的页同样要跑 `resolvePlayCounts`,不能只对这次新抓到的页跑:
    /// 10 页原始行一旦补齐(包括上一次运行就预取落盘了),后续调用里"缺原始行的页"就是空集,
    /// 还没被人翻到过的那些页就永远没有机会补次数。所以对 1...N 全部扫一遍,原始行缺就先取、
    /// 不缺就直接拿缓存,拿到手之后一律调一次 `resolvePlayCounts`——它自己按 `trackPlayCounts`/
    /// `playCountsInFlight` 去重,对已经解析过的行重复调是免费的 no-op,不会多发请求。
    private func prefetchRecentPagesIfNeeded() {
        guard let cred = credentials, !recentPagesPrefetching else { return }
        if !recentPageCacheLoaded { loadRecentPageCache() }
        recentPagesPrefetching = true
        let epoch = accountEpoch
        Task {
            defer { recentPagesPrefetching = false }
            var totalPages = recentTotalPages
            var fetchedAny = false
            for page in 1...Self.recentPagePrefetchCount {
                // 总页数比预取范围还小(账号历史很短)时,后面的页码根本不存在,不用再问。
                if totalPages > 0, page > totalPages { break }
                // 没记"抓取时总数"的页(老格式的缓存)拼不进 composeExactPage,
                // 当成缺页补一次,补完就有了。
                if let cached = recentPageCache[page], recentPageCacheTotal[page] != nil {
                    resolvePlayCounts(for: cached, priority: .background)
                    continue
                }
                guard let rows = await fetchRawPage(page, cred: cred, priority: .background)
                else { continue } // 单页失败跳过,不拖累其它页;下次触发时这一页仍是"缺的"
                guard epoch == accountEpoch else { return }
                if recentTotalPages > 0 { totalPages = recentTotalPages }
                fetchedAny = true
                resolvePlayCounts(for: rows, priority: .background)
            }
            if fetchedAny { scheduleRecentPageCacheSave() }
        }
    }

    /// 正在后台拉原始行的页码(prefetchNeighborPage 用),防同一页连发。
    private var rawPageFetchesInFlight = Set<Int>()

    /// 拉一页原始行进 `recentPageCache` 并盖新鲜戳,**不动** `recent`/`recentPage`(不调
    /// applyRecent——理由见 prefetchRecentPagesIfNeeded 头注)。返回 nil = 请求失败。
    /// 顺手更新 `recentTotalPages`(响应里有 totalPages,翻页控件靠它)。
    private func fetchRawPage(_ page: Int, cred: (user: String, key: String),
                              priority: LastfmRateLimiter.Priority) async -> [RecentTrack]? {
        let epoch = accountEpoch
        guard let json = await request(method: "user.getrecenttracks", cred: cred,
                                       extra: ["limit": String(Self.recentPageSize),
                                               "page": String(page)],
                                       priority: priority)
        else { return nil }
        guard epoch == accountEpoch else { return nil }
        applyRecentPaging(json)
        let rows = parseRecent(json)
        // 这一页是刚现拉的,数据本身就新鲜——storeFetchedPage 顺手盖戳:不盖的话 goToPage 翻到
        // 这一页时 fresh() 查不到时间戳,会误判"不知道新不新鲜"又发一次 revalidateRecentPage,
        // 把刚展示出来的这批行立刻整批替换掉一遍,翻页落地那一下曲目顺序会抖一下。
        storeFetchedPage(page, rows: rows, json: json)
        return rows
    }

    /// 一页网络响应落进翻页缓存:原始行 + 抓取时总数 + 新鲜戳。四条网络路径(refreshBaseline /
    /// goToPage / revalidateRecentPage / fetchRawPage)都走这里,别各写各的——漏了总数那一页就
    /// 永远拼不进 composeExactPage。
    private func storeFetchedPage(_ page: Int, rows: [RecentTrack], json: [String: Any]) {
        recentPageCache[page] = rows
        let total = attrTotal(json)
        if total > 0 { recentPageCacheTotal[page] = total }
        fetchedAt[Self.recentPageCacheKey(page)] = Date()
        wallRevision += 1
    }

    // MARK: - 唱片墙

    /// 翻页缓存或 feed 变了(唱片墙读的 `wallRows` 不发布,界面靠它重算)。
    @Published private(set) var wallRevision = 0
    /// 唱片墙补取收听在路上。
    @Published private(set) var wallLoading = false
    /// 唱片墙一次补取最多抓几页(20 条一页)。
    private static let wallMaxPagesPerExtend = 5
    /// 唱片墙最多拼多少条。
    private static let wallRowLimit = 2000

    /// 唱片墙的总数和拼页来源:feed 活着时同翻页(feed 在最前);feed 停着时只用缓存页,总数取网络第 1 页抓取时的。
    private func wallSources() -> (total: Int, sources: [LastfmPageComposer.Source<RecentTrack>])? {
        if let feed = lastFeed, feed.isFresh() { return (feed.total, recentComposeSources(total: feed.total)) }
        guard let total = recentPageCacheTotal[1], total > 0 else { return nil }
        return (total, recentComposeSources(total: total, includeFeed: false))
    }

    /// 唱片墙手上的收听:feed 和翻页缓存从位置 0 起连续拼得出的那一段(同翻页一套位置模型,零请求)。见 07 章决策 234。
    var wallRows: ListeningWallRows {
        guard let ws = wallSources() else {
            return ListeningWallRows(rows: recentPage == 1 ? recent.filter { $0.date != nil } : [], exhausted: false)
        }
        let rows = LastfmPageComposer.composePrefix(limit: min(ws.total, Self.wallRowLimit), sources: ws.sources,
                                                    identity: Self.recentComposeIdentity)
        return ListeningWallRows(rows: rows, exhausted: rows.count >= ws.total)
    }

    /// 唱片墙要到 `count` 条:接不上的那几页(20 条一页,同翻页缓存)按页补抓,一次最多 `wallMaxPagesPerExtend` 页,抓回来进翻页缓存。
    func extendWallRows(to count: Int) {
        guard !wallLoading, let cred = credentials, let ws = wallSources() else { return }
        let total = ws.total, sources = ws.sources
        let have = LastfmPageComposer.composePrefix(limit: min(total, Self.wallRowLimit), sources: sources,
                                                    identity: Self.recentComposeIdentity).count
        let hi = min(count, total, Self.wallRowLimit)
        guard have < hi else { return }
        let holes = LastfmPageComposer.missingPositions(lo: have, hi: hi, sources: sources)
        // 没有洞却接不上 = 那个位置错位(同一条出现两次),重抓它所在的那页。
        let pages = LastfmPageComposer.pagesCovering(positions: holes.isEmpty ? [have] : holes, pageSize: Self.recentPageSize)
            .filter { !rawPageFetchesInFlight.contains($0) }
            .prefix(Self.wallMaxPagesPerExtend)
        guard !pages.isEmpty else { return }
        rawPageFetchesInFlight.formUnion(pages)
        wallLoading = true
        let epoch = accountEpoch
        Task {
            defer {
                rawPageFetchesInFlight.subtract(pages)
                wallLoading = false
                wallRevision += 1
            }
            var fetched = false
            for page in pages {
                guard epoch == accountEpoch else { return }
                if await fetchRawPage(page, cred: cred, priority: .interactive) != nil { fetched = true }
            }
            if fetched, epoch == accountEpoch { scheduleRecentPageCacheSave() }
        }
    }

    /// 用已知行按**绝对位置**拼出第 `page` 页(≥2;第 1 页由 feed 直接给,含 now-playing 行)。
    /// 拼齐 = 这一页此刻就是精确的,直接显示、不必重拉;拼不齐返回 nil。理由见 LastfmPageComposer。
    /// 只在 feed 活着时用(总数的权威来源就是它;feed 陈旧时总数不可信,退回旧办法)。
    private func composeExactPage(_ page: Int) -> [RecentTrack]? {
        guard page >= 2, let feed = lastFeed, feed.isFresh() else { return nil }
        return LastfmPageComposer.compose(page: page, pageSize: Self.recentPageSize, total: feed.total,
                                          sources: recentComposeSources(total: feed.total),
                                          identity: Self.recentComposeIdentity)
    }

    /// 当前这一页**之前**的所有已完成收听(绝对位置 0 起,倒序)—— 给「第 N 次听」减掉前几页里更新的同曲收听
    /// (`RecentPlayOrdinal.ordinals` 的 `preceding`)。第 1 页是空数组;拼不齐(feed 不新鲜、中间有页没缓存)返回
    /// nil,调用方这一页就不显示次数。
    func precedingRecentRows() -> [RecentTrack]? {
        guard recentPage >= 2 else { return [] }
        guard let feed = lastFeed, feed.isFresh() else { return nil }
        let hi = min((recentPage - 1) * Self.recentPageSize, feed.total)
        guard hi > 0 else { return [] }
        return LastfmPageComposer.composeRange(lo: 0, hi: hi, sources: recentComposeSources(total: feed.total),
                                               identity: Self.recentComposeIdentity)
    }

    /// 「这一页之前」有没人覆盖的位置时(新 scrobble 把缓存页整体下推,feed 和缓存页之间空出一段),这一页本身还拼得出来、
    /// 不会联网,「第 N 次听」却一直不显示。把盖住空洞的那几页在后台抓回来,抓到了让界面重算。缺的页超过
    /// `recentGapFillMaxPages` 不抓。见 12 章决策 92。
    private func fillPrecedingRecentGaps() {
        guard recentPage >= 3, let feed = lastFeed, feed.isFresh(), let cred = credentials else { return }
        let hi = min((recentPage - 1) * Self.recentPageSize, feed.total)
        let holes = LastfmPageComposer.missingPositions(lo: 0, hi: hi, sources: recentComposeSources(total: feed.total))
        let pages = LastfmPageComposer.pagesCovering(positions: holes, pageSize: Self.recentPageSize)
            .filter { !rawPageFetchesInFlight.contains($0) }
        guard !pages.isEmpty, pages.count <= Self.recentGapFillMaxPages else { return }
        rawPageFetchesInFlight.formUnion(pages)
        let epoch = accountEpoch
        Task {
            defer { rawPageFetchesInFlight.subtract(pages) }
            var fetched = false
            for page in pages {
                guard epoch == accountEpoch else { return }
                guard let json = await request(method: "user.getrecenttracks", cred: cred,
                                               extra: ["limit": String(Self.recentPageSize), "page": String(page)],
                                               priority: .interactive),
                      epoch == accountEpoch else { continue }
                let total = attrTotal(json)
                guard total > 0 else { continue }
                recentGapSources.removeAll { $0.page == page && $0.total == total }
                recentGapSources.append((page: page, total: total, rows: parseRecent(json)))
                fetched = true
            }
            guard fetched, epoch == accountEpoch else { return }
            if recentGapSources.count > Self.recentGapFillMaxPages * 2 {
                recentGapSources.removeFirst(recentGapSources.count - Self.recentGapFillMaxPages * 2)
            }
            recentPrecedingRevision += 1
        }
    }

    private static func recentComposeIdentity(_ r: RecentTrack) -> String {
        "\(r.date?.timeIntervalSince1970 ?? -1)|\(r.artist)|\(r.title)"
    }

    /// 深页缓存(第 3 页起)作废:它们的绝对位置是按「新增都在最上面」推的,记录插进中间(回填、手机离线补交)之后
    /// 就推错了。第 1、2 页由 feed 每次重写,不用动。
    func dropDeepRecentPageCache(reason: String) {
        recentGapSources.removeAll()
        let deep = recentPageCache.keys.filter { $0 >= 3 }
        guard !deep.isEmpty else { return }
        for p in deep {
            recentPageCache[p] = nil
            recentPageCacheTotal[p] = nil
            fetchedAt[Self.recentPageCacheKey(p)] = nil
        }
        logger.notice("recent page cache: dropped \(deep.count, privacy: .public) deep page(s) (\(reason, privacy: .public))")
        scheduleRecentPageCacheSave()
    }

    /// 拼页的数据源:feed 的 50 行在最前(最可信),缓存页按新鲜度降序排在后面。feed 停着时(`includeFeed` false)只用缓存页。
    private func recentComposeSources(total: Int, includeFeed: Bool = true) -> [LastfmPageComposer.Source<RecentTrack>] {
        typealias Src = LastfmPageComposer.Source<RecentTrack>
        var sources = includeFeed ? [Src(firstPosition: 0, rows: feedCompletedRows)] : []
        // 缓存页按新鲜度降序排在 feed 后面:同一位置有多份时先到先占,越新的越可信。
        let cachedPages = recentPageCacheTotal.keys.sorted {
            (fetchedAt[Self.recentPageCacheKey($0)] ?? .distantPast) > (fetchedAt[Self.recentPageCacheKey($1)] ?? .distantPast)
        }
        for p in cachedPages {
            guard let rows = recentPageCache[p], let t = recentPageCacheTotal[p],
                  let first = LastfmPageComposer.firstPosition(page: p, pageSize: Self.recentPageSize,
                                                                totalAtFetch: t, totalNow: total)
            else { continue }
            sources.append(Src(firstPosition: first, rows: rows.filter { $0.date != nil }))
        }
        // 补空洞抓回来的页排在最后:同一位置缓存页已经有了就用缓存页。
        for g in recentGapSources.reversed() {
            guard let first = LastfmPageComposer.firstPosition(page: g.page, pageSize: Self.recentPageSize,
                                                                totalAtFetch: g.total, totalNow: total)
            else { continue }
            sources.append(Src(firstPosition: first, rows: g.rows.filter { $0.date != nil }))
        }
        return sources
    }

    /// 翻页预读:用户落在第 N 页时,把 N+1 页的原始行悄悄拉进缓存,顺翻下一页
    /// 就跟前 10 页一样零等待(不预读的话第 11 页之后每翻一页都要等一次请求,本机链路 p50 2.8 s)。
    /// 只预读一页、只拉原始行(次数/封面等真翻到了再按需解析,跟 goToPage 缓存命中那条路一样),
    /// `.background` 优先级、不落盘(前 10 页之外的页缓存本来就只活在本次运行里)。
    private func prefetchNeighborPage(after page: Int) {
        let next = page + 1
        guard next <= recentTotalPages, recentPageCache[next] == nil,
              !rawPageFetchesInFlight.contains(next), let cred = credentials else { return }
        if composeExactPage(next) != nil { return } // 已知行就能拼出来,不用花请求
        rawPageFetchesInFlight.insert(next)
        Task {
            defer { rawPageFetchesInFlight.remove(next) }
            _ = await fetchRawPage(next, cred: cred, priority: .background)
        }
    }

    /// kind|period → 榜单。切分段/时段时旧内容还在,不闪空。
    @Published private(set) var charts: [String: [ChartEntry]] = [:]
    /// kind|period → 这一档对比的上一期窗口。没有这一项 = 没有可比的上一期(全部、上一期取数失败)。
    @Published private(set) var chartWindows: [String: ChartWindow] = [:]
    /// 时段(period)→ 歌手榜展开行要的「每位歌手听得最多的歌」,见 loadArtistTracks。只在内存里:
    /// 点开一行才用得到,不值得进快照。
    @Published private(set) var artistTracks: [String: ArtistTracksBatch] = [:]
    /// 歌曲榜、专辑榜合并前的原始行(本期 + 上一期),别名表变了按它重新合并(remergeCharts)。只在内存里:
    /// 快照里存的是合并好的榜。
    private var chartPools: [String: ChartPool] = [:]
    /// 每一档歌曲榜 / 专辑榜最近一次开始的合并。后台算完时已经不是它(又取了一次数、别名表又变了)就丢掉结果。
    private var chartMergeTokens: [String: UUID] = [:]
    /// 歌手展开行合并前的原始结果(引擎 artist-tracks 给的),同上。
    private var artistTracksRaw: [String: ArtistTracksBatch] = [:]
    private var artistTracksMergeTokens: [String: UUID] = [:]
    /// 上一次写给引擎的预取清单(见 writePlatformPagesWanted),没变就不重写。
    private var platformPagesWantedWritten: PlatformPagesWanted?

    private struct ChartPool: Equatable, Sendable {
        let kind: ChartKind
        let current: [ChartRow]
        /// nil = 这一档没有可比的上一期(全部、上一期取数失败或一条收听都没有)。
        let previous: [ChartRow]?
        /// 专辑榜各行 Last.fm 给的封面,键见 imageKey。歌曲的 image 是占位图,不收。
        let images: [String: URL]

        static func imageKey(artist: String, name: String) -> String { artist + "\u{1F}" + name }
    }
    /// 歌曲榜 / 专辑榜的本机封面兜底,见 refreshChartLocalCovers。发布出去:缓存变了单独重算时没有别的字段一起变。
    @Published private(set) var chartLocalCovers: [String: URL] = [:]
    /// 上一次算 chartLocalCovers 用的输入(要查的行 + 本机缓存版本),没变就不重算。
    private var chartLocalCoversInputs: (keys: [String], cacheVersion: EnrichCacheReader.ContentVersion)?
    /// 榜单每一行、最近记录每一行能直接进 App 打开的目标(右键菜单用),键同 chartLocalCovers(最近记录按歌曲榜的键)。
    /// 从本机歌词缓存现算,不进快照,见 refreshChartAppLinks。
    @Published private(set) var chartAppLinks: [String: ChartAppLinks] = [:]
    /// `artistAliases`:查不到时按歌手别名再查(见 EnrichCacheReader.chartAppLinks),别名表后台算完才灌进来,换了要重算。
    private var chartAppLinksInputs: (keys: [String], cacheVersion: EnrichCacheReader.ContentVersion, pagesVersion: Date?,
                                      artistAliases: [String: String])?
    /// 统计区此刻在不在屏上(挂着、且设置窗口看得见),由 LastfmStatsSection 报上来。右键菜单只在那里出现,
    /// 不在屏上时 refreshChartAppLinks 不算:整份建链接索引要几百毫秒主线程,而本机缓存播放中几秒就变一次,
    /// 设置是 `Settings {}` 场景、关窗不卸载视图,不拦的话关着窗也每变一次缓存重建一次。榜单的本机封面兜底
    /// (refreshChartLocalCovers)只在统计区显示,跟着同一个判据。
    private var chartAppLinksOnScreen = false

    func setChartAppLinksOnScreen(_ onScreen: Bool) {
        guard onScreen != chartAppLinksOnScreen else { return }
        chartAppLinksOnScreen = onScreen
        if onScreen {
            refreshChartAppLinks()
            refreshLocalCovers()
            refreshChartLocalCovers()
        } else {
            // 算好的 chartAppLinks 留着:行和缓存版本都没变时 refreshChartAppLinks 直接返回、用不到索引,变了本来就要按新版本重建。
            EnrichCacheReader.releaseChartLinkIndex()
        }
    }

    /// 此刻挂着的「最近听过」面板(歌词窗口的播放记录、停播页右列)。最近记录的本机封面兜底只给它们和统计区看,
    /// 都不在屏上时本机缓存推进不重算,露出来那一刻补算(见 refreshLocalCoversIfCacheChanged)。
    private var localCoversConsumers = Set<UUID>()

    func setLocalCoversConsumer(_ id: UUID, onScreen: Bool) {
        if onScreen {
            guard localCoversConsumers.insert(id).inserted else { return }
            refreshLocalCovers()
        } else {
            localCoversConsumers.remove(id)
        }
    }
    /// 统计页实时行那首歌(不一定在 recent 里:本机刚开播、Last.fm 还没确认时没有 nowplaying 条目)。
    /// refreshChartAppLinks 把它跟最近记录一起算进 chartAppLinks。
    private var liveLinksTrack: (artist: String, title: String)?
    /// 各时段的收听总次数(榜单卡底概况用),键是时段 rawValue。「全部」不在这里,直接用 overview.total。
    @Published private(set) var periodListens: [String: Int] = [:]
    @Published private(set) var artistTracksLoading: Set<String> = []
    @Published private(set) var artistTracksFailed: Set<String> = []
    /// 每个时段上次取完的时间、当时传给引擎的名字(榜上换了人要重取)、是不是取了全部分页。
    private var artistTracksFetched: [String: (at: Date, names: Set<String>, full: Bool)] = [:]
    /// 正在跑的那个 artist-tracks 进程和排在它后面的一个请求,见 loadArtistTracks。
    private var artistTracksQueue = ArtistTracksQueue()
    /// 在飞的 artist-tracks 进程写回前核对它;换账号时自增,旧账号的结果直接丢掉。
    private var artistTracksGen = 0
    private static let artistTracksTTL: TimeInterval = 15 * 60
    /// 正在拉取/拉取失败的榜单键(kind|period)。必须按键分别追踪,不能用共享状态:
    /// 歌手榜和歌曲榜并发拉取时会互相干扰,一个的完成/失败状态会盖到另一个头上。
    @Published private(set) var chartLoadingKeys: Set<String> = []
    @Published private(set) var chartFailedKeys: Set<String> = []

    func chartLoading(_ kind: ChartKind, _ period: Period) -> Bool {
        chartLoadingKeys.contains("\(kind.rawValue)|\(period.rawValue)")
    }
    func chartFailed(_ kind: ChartKind, _ period: Period) -> Bool {
        chartFailedKeys.contains("\(kind.rawValue)|\(period.rawValue)")
    }

    /// baseline(数字+最近记录)的代际计数器。refreshBaseline 和 goToPage 的 Task
    /// 都会写 overview/recent,彼此之间没有取消 —— 没有它的话,翻页拉回来的那批之后,
    /// 一个更早在飞的旧响应后到,会把列表又换回另一页(窗口就是一个网络 RTT)。
    /// 规则:发起时自增并捕获,写回前核对,旧代直接丢弃。所有读写都在 MainActor 上,
    /// check-then-write 天然原子。
    private var baselineGen = 0
    /// 歌手名 → 真头像 URL。由引擎的 artist-avatars 子命令解析(QQ 音乐优先、
    /// Deezer 兜底,14 天磁盘缓存,见 avatarcli.go)——Last.fm API 的歌手图是占位星。
    /// 查不到的名字**不会**出现在这里,UI 自然回落到首字母色块。
    @Published private(set) var artistAvatars: [String: URL] = [:]
    /// 这次运行里已经交给引擎查过头像的歌手名(查到没查到都算,失败会撤回)。查不到的名字
    /// 不进 artistAvatars,不记一下的话每切一次时段都要再起一个引擎进程。
    private var avatarRequested: Set<String> = []
    /// "歌手|歌名" → 这首歌所属专辑的封面。歌曲榜的 API 图也是占位星,真封面得按首
    /// 调 track.getInfo 拿它的专辑图 —— 榜单到手后并发补一轮,查不到的(无专辑的单曲)
    /// 不进字典,UI 回落到首字母色块。
    @Published private(set) var trackCovers: [String: URL] = [:]
    /// 每首歌**当前的**总收听次数(track.getinfo 的 userplaycount,含已 scrobble 的这一次)。
    /// 键用 playCountKey 归一。注意它是"到此刻为止的总数",不是"那一次是第几次"——
    /// 后者由视图侧减去更新的同曲收听算出,见 LastfmStatsSection.playCount(at:)。
    @Published private(set) var trackPlayCounts: [String: Int] = [:]
    /// 最近记录行的封面兜底。scrobble 记录自带的图常常是 Last.fm 的占位星星(被
    /// imageURL 滤成 nil)—— 那是因为 scrobble 上报的专辑名跟 Last.fm 的规范实体对不上
    /// (简繁、标点不同),落到了一个没有图的条目上。track.getinfo 带 autocorrect 能纠到
    /// 有图的那个,而它正是算播放次数时**已经在调**的同一个请求,封面白拿。
    @Published private(set) var recentTrackCovers: [String: URL] = [:]
    /// 按 scrobble 里那个专辑名归一后的封面。给"getinfo 连专辑都没返回"的曲目兜底:
    /// 同一张专辑里只要有一首纠正成功,这一整张的行都能共用它的封面。
    @Published private(set) var recentAlbumCovers: [String: URL] = [:]
    /// 已经问过 getinfo、但那边**确实没有**这一项的曲目。次数和封面分成两张表:合成一张的话
    /// 「有次数没封面」会永远满足重查条件、每轮刷新都重发一次请求,永不收敛。
    /// 只在请求**成功返回**但该项为空时才记;网络失败/限流不记,那种要留给下次重试。
    ///
    /// 还有一类"成功返回但不能当真"的:**刚 scrobble 完的曲目 userplaycount 会是 0**。
    /// Last.fm 的这个数不是实时的,新记录要过几分钟才并进去 —— 而"最近记录"最上面那几行
    /// 恰恰全是刚 scrobble 的,记进这张表那一行就不显示「第 N 次听」。所以 0 值只对**够老的行**
    /// 才记进来,见 playCountZeroGraceSecs。
    private var playCountUnavailable = Set<String>()
    /// 这张表不是永久的:Last.fm 对新条目的按用户计数有时滞后远超 15 分钟(实测落库后 14 分钟内
    /// 五次查都是 0),过了宽限就钉死的话,网页那边早已显示 1 次、这里却永远不重问。所以每条"没有"
    /// 记下**时刻 + 连续命中次数**,按 PlayCountUnavailableBackoff(1 h → 6 h → 24 h)到期重探;
    /// 取到正数就整套清掉。两张表跟名单一起随 recentPageCache 快照落盘;老快照里没有时间戳的键
    /// 当作"欠一次重探"。
    private var playCountUnavailableAt: [String: Date] = [:]
    private var playCountUnavailableStrikes: [String: Int] = [:]
    /// scrobble 之后多久之内,userplaycount=0 一律当成"还没并进去",留给下一轮重查。
    /// 15 分钟:实测几分钟就并好了,留足余量;超过这个岁数还是 0 才认为那边真的没有
    /// (那时行也快被新的 scrobble 顶下去了,重查的成本自然收敛)。
    private static let playCountZeroGraceSecs: TimeInterval = 15 * 60
    /// getinfo 成功返回却没带封面的行,按 CoverUnavailableLedger 退避重问,随翻页缓存落盘。第⑤级的时序闸也看它。
    private var coverUnavailable = CoverUnavailableLedger()
    /// 上一次 applyRecent 时看的是第几页。翻了页就不做下面那套"同曲次数变多 → 旧总数
    /// 作废"的判定:换了一批完全不同的行,那个比较没有意义。
    private var lastAppliedRecentPage = 0
    /// 正在查次数的曲目键 —— 挡住"2 分钟定时刷新又触发一轮同样的请求"这种重复。
    private var playCountsInFlight = Set<String>()
    /// 「已知过期、等着重取」的曲目键(stale-while-revalidate 的显示层)。
    ///
    /// 作废判据命中时只往这个集合里记一笔,`trackPlayCounts` 里的旧值**照旧显示**;
    /// `resolvePlayCounts` 把"在这个集合里"跟"压根没值"同等看待、照常重取,取到就移出。
    /// 别改成直接清 `trackPlayCounts[key]`:那一格会立刻退成 `···`、等重取回来才有数字
    /// (本机链路实测 p50 1.2 s、p90 6 s、16% 超时),而判据④每 24 小时对每一首必然命中一轮,
    /// 等于每天都要看一遍"数字消失再出现"。`nil` 只表示"从未有过"。
    /// 不持久化:重启后判据④(`playCountVerifiedAt` 落盘)会把该重查的重新标出来。
    private var stalePlayCountKeys = Set<String>()
    /// 标着过期、最近一次重取却没答上来(超时、限流、没带次数)的键。「第几次听」对它们退回旧值,
    /// 不一直挂着 `···`(见 `ordinalPlayCountTotal`);答上来就移出。
    private var playCountRefetchUnanswered = Set<String>()
    @Published private(set) var baselineFailed = false
    @Published private(set) var chartFailed = false
    /// Last.fm 侧当前回报的 nowplaying 条目(recenttracks 里 date 缺失的那行)。
    /// 「正在记录」红点的**真值来源**:引擎发出的 updateNowPlaying 被 Last.fm 收到
    /// 后才会出现在这里 —— 本地开始播放只能算「正在播放」,服务器确认过才算「正在记录」
    /// (红点不本地猜)。
    @Published private(set) var apiNowPlaying: RecentTrack?
    /// 我们第一次看到 apiNowPlaying 这一首的时刻(换了一首才重置)。
    /// 用途见 apiNowPlayingIsFresh —— Last.fm 的 nowplaying 不会在播放停止时立刻消失。
    @Published private(set) var apiNowPlayingSince: Date?
    /// 「这是你第 N 次听」:track.getinfo 带 username 的 userplaycount + 1。
    /// 换歌那一刻取一次,同一首歌不重取(取晚了这次播放被 scrobble 进去就会多算一)。
    ///
    /// 只取一次意味着这个数本身不会自愈——跟 trackPlayCounts(历史行用)不是一回事,那张表
    /// 有作废判据会持续纠正(尤其判据③,页内自相矛盾)。而换歌那一刻的 track.getinfo 偶尔会
    /// 拿到一个明显偏低的陈旧值(实测差过 11 次,不是几分钟并账延迟能解释的量级),所以由
    /// reconcileNowPlayingCount 拿 trackPlayCounts 的后续修正把它往上追。
    @Published private(set) var nowPlayingCount: Int?
    private var nowPlayingCountKey = ""
    /// nowPlayingCountKey 的 playCountKey 形态，给 reconcileNowPlayingCount 直接查
    /// trackPlayCounts 用——避免每次都重新拼一遍、也避免两处归一化逻辑不一致。
    private var nowPlayingCountPlayCountKey = ""
    /// nowPlayingCountKey 的写法族键(PlayCountFold.familyKey),判「这一次落库没有」用:本机写法、Last.fm 规范名
    /// (简繁、合唱串、别名)折到同一个键上。
    private var nowPlayingCountFamilyKey = ""
    /// 当前曲目的收听跨度(首次/上次听),歌词窗口「显示简介」的收听档案用。
    /// 数据来自 user.getTrackScrobbles(这首歌在这个账号下的全部 scrobble,带时间、可分页;
    /// 本地 listens.jsonl 靠不住 —— 它只在没连账号时才记,见 lyrimuse-engine/listenlog.go)。
    /// total 是**未合并孪生写法**的原始计数,可能略低于 nowPlayingCount 的合并口径,
    /// 两个数字刻意不混用:徽章说"第 N 次"用合并数,档案的首次/上次是时间点、不受影响。
    @Published private(set) var nowPlayingSpan: TrackScrobbleSpan?
    private var nowPlayingSpanKey = ""

    struct TrackScrobbleSpan: Equatable {
        let total: Int
        let first: Date?
        let last: Date?
    }
    /// 被「正在记录」实时行**吸收**的那条最近记录的 id。长歌播到 4 分钟/过半时 Last.fm
    /// 就已收到 scrobble(时间戳=开播时刻),于是同一次播放在列表里出现两行:上面
    /// "第 5 次听·正在记录"、下面"第 4 次听·4 分钟前"。由
    /// LiveScrobbleRow 维护(唯一同时看得到播放进度和最近记录的地方),列表渲染时跳过
    /// 这一行;播放结束/暂停实时行退场时置回 nil,该行随即以普通历史行身份回归。
    @Published var liveAbsorbedRecentID: String?
    /// 那年今日:去年(查不到再往前,最多三年)同一天的收听。没有可展示的结果时为 nil。
    ///
    /// 光看这个字段**分不出**"为什么没有" —— 见 onThisDayOutcome。界面必须靠它
    /// 区分四种不同处境,不能只判 onThisDay 是不是 nil(那样会把四种完全不同的
    /// 处境全渲染成一片空白)。
    @Published private(set) var onThisDay: OnThisDayResult?
    /// 「那年今日」这一轮到底发生了什么 —— 界面靠它决定画什么,不能只判 onThisDay 是不是 nil。
    ///
    /// 四种处境的 onThisDay 都可能是 nil,而它们该给用户看的东西完全不同:
    ///   - `.pending`  还没取过 / 正在取 → 该显示"正在查"
    ///   - `.loaded`   取到了 → 正常那张卡
    ///   - `.empty`    请求成功但 1~3 年前的今天**确实**都没有记录 → 该明说,而不是空白
    ///   - `.failed`   三年**全部**请求失败(网络/限流/API 抽风)→ 该明说并给「重试」
    ///
    /// `.empty` 和 `.failed` 必须分开,因为后者叠着一个更毒的行为:`fetchedAt["onthisday"]`
    /// 在**发请求之前**就写(见 refreshOnThisDay,那是刻意的 —— 否则一直失败会变成每次露面
    /// 都重试),于是一次失败会占住整整 6 小时:2 分钟那轮轮询会连着 6 小时全部早退,界面
    /// 一直空白,除非重启 App。所以失败态必须给一条能**绕过 TTL** 的重试路
    /// (refreshOnThisDay(force:))。
    typealias OnThisDayOutcome = ListeningOnThisDayOutcome
    @Published private(set) var onThisDayOutcome: OnThisDayOutcome = .pending
    /// 上面那份数据最后一次**成功**拉到的时刻,给卡片头显示"几小时前更新"。
    /// 跟 recentUpdatedAt 同一套语义:只在真的取到内容时才写(见 refreshOnThisDay 里
    /// 赋值的位置——那一句紧挨着 onThisDay 的赋值,不是开头占 TTL 的那个 fetchedAt)。
    /// 探完三年都没有记录时保持 nil,反正那时整张卡都不显示。
    @Published private(set) var onThisDayUpdatedAt: Date?
    /// 手上这份「那年今日」是按哪一天算出来的(存当天任意时刻即可)。它是 TTL 之外的
    /// 第二道判据,少了它 6 小时 TTL 会把昨天那份一路带过零点 —— 见 DailyRefreshGate。
    private var onThisDayDay: Date?

    /// 「那年今日」的结果跟 ListenBrainz 那边共用(`ListeningChartModels.swift`,存盘键名不变)。
    typealias OnThisDayResult = ListeningOnThisDay

    private var fetchedAt: [String: Date] = [:]
    /// 榜单的缓存时长 —— Top 榜一天都未必变一名,15 分钟足够。
    private let ttl: TimeInterval = 15 * 60
    /// 档案数字 + 最近记录的缓存时长。这块是页面上"活"的部分:刚听完的歌应该几分钟内
    /// 出现,页面常开时每次定时器到点也靠它放行,不能跟榜单共用 15 分钟。
    /// 必须**小于**页面那条定时轮的间隔(LastfmStatsSection 里是 120 秒)。两个数一样
    /// 大的时候,"睡够 120 秒"和"过期需要超过 120 秒"是同一条线上的两个端点,到点那一刻
    /// 究竟算不算过期取决于几毫秒的循环开销 —— 定时刷新变成抛硬币,有时候整轮什么都不发。
    /// 取 110 秒留 10 秒余量:既保证每一轮都真的放行,也不影响"刚听完的歌几分钟内出现"。
    private let baselineTTL: TimeInterval = 110

    func chart(_ kind: ChartKind, _ period: Period) -> [ChartEntry]? {
        charts["\(kind.rawValue)|\(period.rawValue)"]
    }

    func chartWindow(_ kind: ChartKind, _ period: Period) -> ChartWindow? {
        chartWindows["\(kind.rawValue)|\(period.rawValue)"]
    }

    func artistTracksBatch(_ period: Period) -> ArtistTracksBatch? {
        artistTracks[period.rawValue]
    }

    /// 榜单一行在本机缓存里的封面(Last.fm 那边没图时的兜底),见 refreshChartLocalCovers。
    func chartLocalCover(kind: ChartKind, entry e: ChartEntry) -> URL? {
        chartLocalCovers[Self.chartLocalCoverKey(kind: kind, artist: e.detail, name: e.name)]
    }

    /// 榜单一行能直接进 App 打开的目标,见 refreshChartAppLinks。
    func appLinks(kind: ChartKind, entry e: ChartEntry) -> ChartAppLinks? {
        chartAppLinks[Self.chartLocalCoverKey(kind: kind, artist: e.detail, name: e.name)]
    }

    /// 最近记录一行 / 实时行能直接进 App 打开的目标,跟歌曲榜同一口径。
    func trackAppLinks(artist: String, title: String) -> ChartAppLinks? {
        chartAppLinks[Self.chartLocalCoverKey(kind: .tracks, artist: artist, name: title)]
    }

    /// 实时行换歌时登记这首歌,让它也有右键菜单的链接;没有实时行时传 nil。
    func setLiveLinksTrack(artist: String?, title: String?) {
        let next = artist.flatMap { a in title.map { (artist: a, title: $0) } }
        guard next?.artist != liveLinksTrack?.artist || next?.title != liveLinksTrack?.title else { return }
        liveLinksTrack = next
        refreshChartAppLinks()
    }

    /// 一个时段的收听总次数;还没取到时 nil。
    func listens(_ period: Period) -> Int? {
        period == .overall ? overview?.total : periodListens[period.rawValue]
    }

    private static func chartLocalCoverKey(kind: ChartKind, artist: String, name: String) -> String {
        ChartAppLinksResolver.key(kind: kind, artist: artist, name: name)
    }

    /// 账号代际:`resetAll` 递增。没有自己那套代际号的异步写入(翻页重验 / 预取、次数解析、今日计数、
    /// 第 N 次听、首次 / 上次听、那年今日、别名发现)开工时记下它,落地前核对 —— 不核对的话,换账号时
    /// 还在飞的旧账号请求回来,会写进新账号的状态,再经各自的落盘路径以新用户名存下来,重启后照样端出来。
    private(set) var accountEpoch = 0

    /// 断开/换账号时把一切归零 —— 统计数字、榜单、头像、封面都是**上一个身份**的,
    /// 挂着不清,重连另一个账号后页面会先展示前任的数据。
    func resetAll() {
        accountEpoch += 1
        // 换账号:上一个账号请求被拒的结论不带过来(歇着的判据 `readsPaused` 只看这一个标记)。
        noteKeyRejection(false)
        baselineGen += 1
        overview = nil
        recent = []
        apiNowPlaying = nil
        apiNowPlayingSince = nil
        nowPlayingCount = nil
        nowPlayingCountKey = ""
        nowPlayingCountPlayCountKey = ""
        nowPlayingCountFamilyKey = ""
        nowPlayingSpan = nil
        nowPlayingSpanKey = ""
        onThisDay = nil
        onThisDayUpdatedAt = nil
        onThisDayDay = nil
        onThisDayOutcome = .pending
        dayListens = [:]
        snapshotSaveTask?.cancel()
        FileIO.remove(Self.snapshotURL)
        titleForms = [:]
        titleFormsGeneration += 1
        titleFormsSyncedThrough = 0
        titleFormsLoaded = false
        titleFormsLastTopUp = nil
        titleFormsSaveTask?.cancel()
        FileIO.remove(Self.titleFormsURL)
        primaryCreditFamilies = [:]
        // 热力图子系统也得清:loadDailySnapshot 靠 dailyLoaded 守卫"只加载一次",不连它一起清的话
        // 磁盘上的 username 校验形同虚设(根本不会再读盘),上一个账号的热力图数据会在内存里挂到
        // 下次 App 重启为止。
        dailyCounts = [:]
        hourlyCounts = [:]
        hourlyBackfillNeeded = false
        artistRegions = [:]
        artistRegionsVersion = nil
        dailySyncedThrough = 0
        dailyLoaded = false
        dailySyncing = false
        dailyFullSyncing = false
        historySyncGeneration += 1 // 在飞的那轮扫描作废,见声明处
        truncationRescanAttempted = false
        playCountVerifiedAt = [:]
        dailySyncFailed = false
        dailySyncProgress = nil
        todayFetched = nil
        FileIO.remove(Self.dailyURL)
        historyCheckpoint = nil
        historyCheckpointLoaded = false
        FileIO.remove(Self.historyCheckpointURL)
        bootstrapState = .notStarted
        charts = [:]
        chartWindows = [:]
        chartAppLinks = [:]
        chartAppLinksInputs = nil
        periodListens = [:]
        artistTracksGen += 1
        artistTracks = [:]
        artistTracksRaw = [:]
        artistTracksMergeTokens = [:]
        chartPools = [:]
        chartMergeTokens = [:]
        artistTracksLoading = []
        artistTracksFailed = []
        artistTracksFetched = [:]
        artistTracksQueue.reset()
        artistAvatars = [:]
        avatarRequested = []
        trackCovers = [:]
        trackPlayCounts = [:]
        recentTrackCovers = [:]
        recentAlbumCovers = [:]
        recentCoverByTrack = [:]
        recentCoverByAlbum = [:]
        localCovers = [:]
        // 判重记录跟着清 —— 不清的话下一次 refreshLocalCovers 会认为"输入没变"、直接返回,
        // 把刚清空的 localCovers 留在空状态。
        localCoversInputs = nil
        playCountsAwaitingCoverLookups = []
        playCountUnavailable = []
        playCountUnavailableAt = [:]
        playCountUnavailableStrikes = [:]
        coverUnavailable = CoverUnavailableLedger()
        playCountsInFlight = []
        stalePlayCountKeys = []
        playCountRefetchUnanswered = []
        playCountFetchedAt = [:]
        newestPlaySeen = [:]
        catalogCovers = [:]
        catalogCoverUnavailable = CoverUnavailableLedger()
        catalogCoversInFlight = []
        artistCorrections = [:]
        artistCorrectionTasks.values.forEach { $0.cancel() }
        artistCorrectionTasks = [:]
        lastAppliedRecentPage = 0
        chartLoadingKeys = []
        chartFailedKeys = []
        baselineFailed = false
        recentPaging = false
        recentPage = 1
        recentTotalPages = 1
        recentUpdatedAt = nil
        recentPageCache = [:]
        recentPageCacheTotal = [:]
        recentGapSources = []
        feedCompletedRows = []
        wallRevision += 1
        recentPageCacheLoaded = false
        recentPagesPrefetching = false
        recentPageCacheSaveTask?.cancel()
        FileIO.remove(Self.recentPageCacheURL)
        fetchedAt = [:]
        // feed 是引擎的文件、这里不删(它会在配置变化后重启重写);只把"上次读到哪"
        // 清掉,新账号的第一份 feed 到了要能立刻吃进去(username 校验在 ingestFeed)。
        lastFeed = nil
        feedMTime = nil
        feedReads.invalidate()
    }

    /// 「第 N 次听」:换歌那一刻取一次。key 守卫保证晚到的响应不会写到下一首歌头上,
    /// 也保证同一首歌不重取(播放中途重取会把这次已 scrobble 的计入,多算一)。
    func refreshNowPlayingCount(title: String, artist: String) {
        let key = "\(artist)|\(title)"
        guard key != nowPlayingCountKey else { return }
        nowPlayingCountKey = key
        nowPlayingCountPlayCountKey = Self.playCountKey(artist: artist, title: title)
        nowPlayingCountFamilyKey = PlayCountFold.familyKey(artist: artist, title: title)
        // 换歌那一刻先拿历史行那张表里这首歌的已知总数顶上(1 = 这一次),徽章/实时行不会
        // "先消失、等 1–9 秒再出现"(本机链路实测 p50 1.2 s、p90 6 s);
        // 下面真取回来再覆盖(通常同一个数,或只差 ±1)。表里没有这首歌时保持 nil ——
        // 那是"从未有过",占位是对的。
        nowPlayingCount = trackPlayCounts[nowPlayingCountPlayCountKey]
            .map { displayedNowPlayingCount(total: $0) }
        guard !title.isEmpty, let cred = credentials else { return }
        let epoch = accountEpoch
        Task {
            // 写法孪生实体(括号风格/去副题/繁简,见 PlayCountVariants 注释)在 Last.fm
            // 各记各的账 —— 逐个问、按规范身份去重后求和。身份去重防两类翻倍:孪生写法
            // 不存在时 autocorrect 折回本尊,以及两个变体折到同一个第三实体。
            //
            // 本尊 + 孪生**并发**取(孪生封顶 8 个,串行的话「第 N 次听」要排队九个来回才显示出来)。
            // 结果按下标收齐后,按「本尊在前、孪生按原顺序」折叠 —— 谁先返回不影响结果。
            let sibs = playCountSiblings(artist: artist, title: title)
            var results = [Int: (count: Int?, identity: String?)](minimumCapacity: sibs.count + 1)
            await withTaskGroup(of: (Int, (count: Int?, identity: String?)).self) { group in
                group.addTask { [weak self] in
                    (0, await self?.userPlayCount(artist: artist, title: title, cred: cred)
                        ?? (count: nil, identity: nil))
                }
                for (i, sib) in sibs.enumerated() {
                    group.addTask { [weak self] in
                        (i + 1, await self?.userPlayCount(artist: sib.artist, title: sib.title, cred: cred)
                            ?? (count: nil, identity: nil))
                    }
                }
                for await (i, r) in group { results[i] = r }
            }
            guard nowPlayingCountKey == key, epoch == accountEpoch else { return }
            // 本尊那一问没答上来(超时 / 限流 / 响应没带 userplaycount):孪生的合计只是半截,不写表、不改显示,
            // 放开 key 守卫,下次打开歌词窗口或简介面板时重问。不放的话这首歌整首播放期间都不再取。
            guard var total = results[0]?.count else {
                nowPlayingCountKey = ""
                return
            }
            // 求和规则跟 probePlayCountFamily 一致,两处要一起改。
            var identities = Set<String>()
            if let id = results[0]?.identity { identities.insert(id) }
            // 注:下面求和完之后会把这个新鲜总数写回 trackPlayCounts(见 adoptFreshTotal)
            // —— 那是历史行用的同一张表,而它自己只在"页内出现次数变多"时才作废,
            // 连播同一首歌时会冻结。这次取数本来就付过了,顺手刷新是白捡的。
            for i in sibs.indices {
                guard let r = results[i + 1], let c = r.count, let id = r.identity,
                      identities.insert(id).inserted else { continue }
                total += c
            }
            // 换歌那一刻 Last.fm 还可能答一个偏低的旧数(并账没跟上):比表里已知的小就不写表、显示照表里的,
            // 表里那个由 resolvePlayCounts 按作废判据去纠。
            let known = trackPlayCounts[nowPlayingCountPlayCountKey] ?? 0
            if total >= known {
                // 顺手把这个**新鲜的合并总数**写回历史行用的那张表(见 adoptFreshTotal)。
                adoptFreshTotal(total, artist: artist, title: title, siblings: sibs)
            }
            // userplaycount 是**过去**的次数,这一次通常还没被记进去 —— 所以通常 +1。
            // App 在歌已经播过 scrobble 门槛之后才启动/连上账号时,这一次早就落库了,
            // 不能再 +1(见 displayedNowPlayingCount)。
            nowPlayingCount = displayedNowPlayingCount(total: max(total, known))
        }
    }

    /// 让 nowPlayingCount 追上 trackPlayCounts 的后续修正。
    ///
    /// nowPlayingCount 只在换歌那一刻取一次(见 refreshNowPlayingCount 的守卫),取完之后
    /// 不会自己再重取 —— trackPlayCounts 却会持续被 resolvePlayCounts 刷新、被作废判据纠正。
    /// 不追的话,换歌那一刻取到的偏低值会一直挂到下一次换歌。
    ///
    /// 只在这里(resolvePlayCounts 每次合并新取到的 counts 时)调用就够:trackPlayCounts
    /// 的写入方只有这里和 adoptFreshTotal(nowPlayingCount 自己那次取数),后者跟当下
    /// 显示的数是同一个数,没有"追上"可言。取舍见 PlayCountRecency.reconciledNowPlayingCount
    /// 的注释——只能涨、不能跌,且接受一个刻意权衡过的窄边界。
    private func reconcileNowPlayingCount(with freshCounts: [String: Int]) {
        guard !nowPlayingCountPlayCountKey.isEmpty,
              let fresh = freshCounts[nowPlayingCountPlayCountKey],
              let updated = PlayCountRecency.reconciledNowPlayingCount(
                current: nowPlayingCount, freshTotal: fresh,
                currentPlayCounted: currentPlayIsScrobbled(familyKey: nowPlayingCountFamilyKey))
        else { return }
        nowPlayingCount = updated
    }

    /// 「第 N 次听」的显示值 = 已落库的总数 +(这一次还没落库 ? 1 : 0)。三个写入点
    /// (换歌那一刻的乐观顶值、取回真实总数、reconcile 追赶)必须同一个口径,散开写的话
    /// 总有一条路会多算一次。
    private func displayedNowPlayingCount(total: Int) -> Int {
        total + (currentPlayIsScrobbled(familyKey: nowPlayingCountFamilyKey) ? 0 : 1)
    }

    /// 当前这次播放是否已经被 Last.fm 计进 userplaycount。
    ///
    /// 三道闸,缺一条就按"没入账"算(+1,宁可多算也不凭空少算):
    ///  ① **本机正在播的就是这首**。比对写法族键(`PlayCountFold.familyKey`)而不是只比标题:本机没在播它
    ///     (在别的设备上播、或者刚换歌)时,下面那个开播时刻说的根本不是这首歌。这等价于
    ///     设置页实时行那条判据里的 `!live.remote`。
    ///  ② 有播放锚点 —— 开播时刻由它倒推(`fetchedAt − progressMs`),跟
    ///     `LiveScrobbleRow.absorbedRecent` 同一个算法。
    ///  ③ 这首歌最新一条**已落库**的 scrobble 跟开播时刻对得上(纯判据在 Core,有 selftest)。①③ 都按写法族比:
    ///     调用方传的可能是 Last.fm 的规范名(设置页实时行),历史行也是 Last.fm 的写法,本机播放器是本机写法。
    ///     取"这首歌自己的最新一条"而不是"整个列表的最新一条":中间插进来一条别的设备的
    ///     scrobble 时,后者会把这一条挤到第二行,而它明明就是这次播放。
    private func currentPlayIsScrobbled(familyKey key: String) -> Bool {
        let pc = PlaybackCoordinator.shared
        guard !key.isEmpty, PlayCountFold.familyKey(artist: pc.artist, title: pc.title) == key,
              let anchor = pc.anchor else { return false }
        let playStart = anchor.fetchedAt.addingTimeInterval(-Double(anchor.progressMs) / 1000)
        let newest = recent.first {
            !$0.nowPlaying && $0.date != nil
                && PlayCountFold.familyKey(artist: $0.artist, title: $0.title) == key
        }?.date
        return PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: newest, playStart: playStart)
    }

    /// 当前曲目的首次/上次听(user.getTrackScrobbles):limit=1 的第一页给最近一次 +
    /// @attr.total,首次听按 total 翻到最后一页再取一条 —— 共两个请求,只在「显示简介」
    /// 打开那一刻才取(refreshNowPlayingCount 那种换歌即取对这两个请求是纯浪费)。
    /// key 守卫语义同 refreshNowPlayingCount:晚到的响应不写到下一首头上、同曲不重取。
    func refreshNowPlayingSpan(title: String, artist: String) {
        let key = "\(artist)|\(title)"
        guard key != nowPlayingSpanKey else { return }
        nowPlayingSpanKey = key
        nowPlayingSpan = nil
        guard !title.isEmpty, credentials != nil else { return }
        let epoch = accountEpoch
        Task {
            // limit=1 的第 n 页 = 第 n 新那一条。解析在 fetchTrackScrobbles,跟「第 N 次听」合并明细
            // 共用(同一个接口别两处各解一遍,哪天 Last.fm 改了键名只会修到一处)。
            func page(_ n: Int) async -> (dates: [Date], total: Int)? {
                guard let p = await fetchTrackScrobbles(artist: artist, title: title, page: n, limit: 1)
                else { return nil }
                return (p.plays.map(\.date), p.total)
            }
            guard let head = await page(1) else {
                // 没取到:放开 key 守卫,下次打开简介面板时重取(否则这首歌再也不取)。
                if nowPlayingSpanKey == key, epoch == accountEpoch { nowPlayingSpanKey = "" }
                return
            }
            var first = head.dates.first
            var last = head.dates.first
            if head.total > 1 {
                // 尾页失败时 first 置 nil(那一行整体缺席),**不能**回落成头页日期 ——
                // 一首听了几年的歌显示「首次听=今天」比不显示误导得多。
                first = (await page(head.total))?.dates.first
            }
            // 排序兜底:getTrackScrobbles 按新→旧返回是与 recenttracks 家族一致的观察,
            // 但官方没写死 —— 万一哪天倒过来,交换一下也只是标签回正,不会显示错日期。
            if let f = first, let l = last, f > l { swap(&first, &last) }
            guard nowPlayingSpanKey == key, epoch == accountEpoch else { return }
            nowPlayingSpan = TrackScrobbleSpan(total: head.total, first: LastfmUndatedListens.dated(first),
                                               last: LastfmUndatedListens.dated(last))
        }
    }

    /// `user.getTrackScrobbles` 的一页:这首歌(**按精确写法**匹配,不 autocorrect)在这个账号下
    /// 的 scrobble,按新→旧分页。`total` 是 `@attr.total`,即这一写法在 Last.fm 上的总次数。
    struct TrackScrobblesPage {
        let total: Int
        let totalPages: Int
        let plays: [(date: Date, album: String?)]
    }

    /// 三个消费方:「显示简介」的首次/上次听(limit=1 取头尾两页,见 refreshNowPlayingSpan)、
    /// 「第 N 次听」合并明细(每种写法各查一页 200 条,见 PlayCountBreakdownLoader),以及最近记录
    /// 取次数时 track.getinfo 查无此条的回退(见 resolvePlayCounts)。
    /// 失败(网络/限流/响应不认识)返回 nil,不区分原因 —— 消费方都只需要知道「这次没拿到」。
    func fetchTrackScrobbles(artist: String, title: String, page: Int, limit: Int,
                             priority: LastfmRateLimiter.Priority = .interactive) async -> TrackScrobblesPage? {
        guard let cred = credentials else { return nil }
        // user 参数由 request 统一注入,extra 里不重复给。
        guard let json = await request(
            method: "user.gettrackscrobbles", cred: cred,
            extra: ["artist": artist, "track": title, "limit": "\(limit)", "page": "\(page)"],
            priority: priority)
        else { return nil }
        // 响应根节点是 trackscrobbles;这个方法文档化程度低,留一个 recenttracks
        // 的兜底键名,两个都不认就当失败。
        guard let rt = (json["trackscrobbles"] ?? json["recenttracks"]) as? [String: Any]
        else { return nil }
        let attr = rt["@attr"] as? [String: Any]
        let total = (attr?["total"] as? String).flatMap { Int($0) } ?? 0
        let totalPages = (attr?["totalPages"] as? String).flatMap { Int($0) } ?? 1
        // Last.fm 的怪癖(同 refreshDailyCounts):只有一条时 track 是对象不是数组。
        var tracks = (rt["track"] as? [[String: Any]]) ?? []
        if tracks.isEmpty, let single = rt["track"] as? [String: Any] { tracks = [single] }
        let plays = tracks.compactMap { t -> (date: Date, album: String?)? in
            guard let d = t["date"] as? [String: Any],
                  let uts = (d["uts"] as? String).flatMap({ TimeInterval($0) })
            else { return nil }
            let album = ((t["album"] as? [String: Any])?["#text"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
            return (Date(timeIntervalSince1970: uts), album)
        }
        return TrackScrobblesPage(total: total, totalPages: totalPages, plays: plays)
    }

    /// 「第 N 次听」合并明细用:这一行的写法族 —— 本尊在前,后面是查次数时真正去问过
    /// 的那批孪生写法(`playCountSiblings`,索引就绪时是历史里真实出现过的写法,封顶 8)。跟
    /// `resolvePlayCounts` 求合并总数用的是**同一个**候选集,明细列的才是「合并了哪些」的权威答案。
    func playCountFamily(artist: String, title: String) -> [(artist: String, title: String)] {
        [(artist, title)] + playCountSiblings(artist: artist, title: title)
    }

    /// 调试深链 `debug/playcount-family` 的结果:这首歌在「第 N 次听」里的写法族,带次数时每种写法的 userplaycount。
    struct PlayCountFamilyProbe: Encodable {
        struct Form: Encodable {
            let artist: String
            let title: String
            /// 这一写法的 userplaycount;没问、或没答上来是 nil。
            let count: Int?
            /// Last.fm 纠正后的规范身份(歌手|歌名 小写键);没问、或请求失败是 nil。
            let identity: String?
            /// 合计里算没算它。
            let counted: Bool
        }
        let artist: String
        let title: String
        /// `PlayCountFold.familyKey`:查族用的键(合唱归首位)。
        let familyKey: String
        /// `PlayCountFold.key`:写法索引按它分桶。
        let foldKey: String
        /// 写法索引建成没有;没建成时族是猜枚举出来的(`PlayCountVariants.siblings`)。
        let indexReady: Bool
        let countsRequested: Bool
        let connected: Bool
        /// 本尊在前,后面是 `playCountSiblings` 那批。
        let forms: [Form]
        /// 按 `refreshNowPlayingCount` 的规则求的合计;本尊没答上来是 nil。
        let total: Int?
    }

    /// 只读:不写次数表、不动作废状态和缓存。`withCounts` 时每种写法并发问一次 track.getinfo。
    func probePlayCountFamily(artist: String, title: String, withCounts: Bool) async -> PlayCountFamilyProbe {
        let family = playCountFamily(artist: artist, title: title)
        var results = [(count: Int?, identity: String?)](repeating: (nil, nil), count: family.count)
        let cred = withCounts ? credentials : nil
        if let cred {
            await withTaskGroup(of: (Int, (count: Int?, identity: String?)).self) { group in
                for (i, form) in family.enumerated() {
                    group.addTask { [weak self] in
                        (i, await self?.userPlayCount(artist: form.artist, title: form.title, cred: cred)
                            ?? (count: nil, identity: nil))
                    }
                }
                for await (i, r) in group { results[i] = r }
            }
        }
        // 合计规则跟 refreshNowPlayingCount 那段一致,两处要一起改:本尊没答上来就没有合计;
        // 孪生要带次数和身份,且身份没跟前面算过的重复才加。
        var counted = [Bool](repeating: false, count: family.count)
        var total: Int?
        if let own = results[0].count {
            var sum = own
            counted[0] = true
            var identities = Set<String>()
            if let id = results[0].identity { identities.insert(id) }
            for i in family.indices.dropFirst() {
                guard let c = results[i].count, let id = results[i].identity,
                      identities.insert(id).inserted else { continue }
                sum += c
                counted[i] = true
            }
            total = sum
        }
        let forms = family.indices.map {
            PlayCountFamilyProbe.Form(artist: family[$0].artist, title: family[$0].title, count: results[$0].count,
                                      identity: results[$0].identity, counted: counted[$0])
        }
        return PlayCountFamilyProbe(
            artist: artist, title: title,
            familyKey: PlayCountFold.familyKey(artist: artist, title: title),
            foldKey: PlayCountFold.key(artist: artist, title: title),
            indexReady: titleFormsSyncedThrough > 0, countsRequested: withCounts, connected: credentials != nil,
            forms: forms, total: total)
    }

    /// track.getinfo 的 userplaycount + 响应里的规范身份(纠正后的 歌手|歌名 小写键)。
    /// count nil = **没答上来**(请求失败 / error 6 / 响应没带 userplaycount);identity nil = 请求失败。
    /// 孪生查询这条路上 nil 一律只当"这一本少算了",不参与"那边确实没有"的定论
    /// (那个只看本尊那次响应,见 PlayCountOutcome)。
    /// identity 用来识别「孪生查询被 autocorrect 折回了同一个实体」—— 见调用处。
    private func userPlayCount(artist: String, title: String,
                               cred: (user: String, key: String),
                               priority: LastfmRateLimiter.Priority = .interactive)
        async -> (count: Int?, identity: String?)
    {
        let json = await requestTrackInfo(cred: cred,
                                          extra: ["artist": artist, "track": title,
                                                  "autocorrect": "1", "username": cred.user],
                                          priority: priority).json
        guard let json else { return (nil, nil) }
        let count = (dig(json, "track", "userplaycount") as? String).flatMap { Int($0) }
        var identity: String?
        if let name = dig(json, "track", "name") as? String,
           let art = dig(json, "track", "artist", "name") as? String {
            identity = Self.playCountKey(artist: art, title: name)
        }
        return (count, identity)
    }

    private var onThisDayGeneration = 0

    /// 那年今日:去年同一天(0 点到 24 点)的收听。整天为空自动再往前一年,最多探三年,
    /// 全空保持 nil(卡片整个隐藏)。6 小时 TTL —— 同一天之内内容不会变。
    ///
    /// TTL 必须跟**日历天**一起判,不能只判"过了多久":这张卡的内容按日历天定义,而 6 小时
    /// TTL 只知道经过了多少秒 —— 22:00 打开取到的那份,次日 02:00 再打开时 TTL 还没到期,界面就把
    /// 昨天那份继续挂在"今天"上,最长挂 6 小时。App 是常驻 launchd 服务、跨零点不重启,所以这不是
    /// 理论问题。跨过零点就把缓存作废。
    /// - Parameter force: 绕过 TTL/跨天那道闸,**无条件**重取一次。只给界面上失败态那颗
    ///   「重试」按钮用。没有它的话失败态那颗按钮点了什么都不会发生:
    ///   `fetchedAt["onthisday"]` 在发请求前就写了,一次失败要占住 6 小时。
    func refreshOnThisDay(force: Bool = false) {
        let now = Date()
        // 判据是 DailyRefreshGate 那个纯函数(TTL 或 跨天,取或),不是这个类里通用的
        // fresh() —— 后者只判 TTL,会把昨天那份带过零点。
        if !force {
            guard DailyRefreshGate.needsRefresh(
                lastFetchedAt: fetchedAt["onthisday"], cachedDay: onThisDayDay,
                now: now, ttl: 6 * 3600)
            else { return }
        }
        guard let cred = credentials else { return }
        // 只读请求歇着(要 Pro):不起这一轮、不占 TTL,读通后下一次调用照常取;界面那时写的是要 Pro 的说明。
        guard !readsPaused else { return }
        // 这一轮开始:先回到 pending,界面显示"正在查"而不是继续挂着上一轮的失败提示。
        // **不清 onThisDay 本身** —— 手上已有内容时重取(跨天/手动重试),清了会让那张卡
        // 先闪成空再回来;取到新的自然会覆盖,取不到也该继续显示旧的那份而不是变空。
        onThisDayOutcome = .pending
        // 两个字段同一时机写(而不是等取到内容):它们一起决定"这一天要不要再发请求",
        // 失败时同样占住 6 小时不重试,语义跟其它 fetchedAt 键保持一致。真正对用户可见的
        // "更新时间"是另一个字段 onThisDayUpdatedAt,那个才只在成功时写。
        fetchedAt["onthisday"] = now
        onThisDayDay = now
        // 取数计划由本地日桶排(见 OnThisDayPlanner):每年先看当天、当天为空放宽到
        // 那一周,日桶里为 0 的窗口不发请求。日桶还没同步过时退回"三年只看当天、都发"。
        if !dailyLoaded { loadDailySnapshot() }
        let windows = OnThisDayPlanner.plan(
            today: now, years: 3, dailyCounts: dailyCounts, synced: dailySyncedThrough > 0,
            dayKey: { Self.dayKey($0) })
        if windows.isEmpty {
            // 日桶说三年的今天(和那几周)都没有:零请求就能下结论。手上若还挂着**另一天**算出来
            // 的旧结果,要撤掉——"保留旧内容"只对"没取到"成立,"确认没有"就该是空。
            onThisDay = nil
            onThisDayOutcome = .empty
            return
        }
        let epoch = accountEpoch
        // 跨过零点、或重试和轮询并发时会有两轮在飞:只认最后起飞的那一轮,旧那轮晚落地不能把昨天的结果当成今天的写进来。
        onThisDayGeneration += 1
        let generation = onThisDayGeneration
        Task {
            // 区分「都没记录」和「请求全挂」:计划里的窗口**都**回来了才配说"都没有";有一个
            // 没回来就是"没能取到"+重试(只要任一年有响应就判 .empty 的话,慢链路上第 3 年超时时
            // 会把"没能取到"说成"都没有")。
            var responses = 0
            for window in windows {
                let yearsAgo = window.yearsAgo
                let base = ["from": String(Int(window.from.timeIntervalSince1970)),
                            "to": String(Int(window.to.timeIntervalSince1970)),
                            "limit": String(onThisDayPageSize)]
                guard let first = await request(method: "user.getrecenttracks", cred: cred, extra: base)
                else { continue }
                guard epoch == accountEpoch, generation == onThisDayGeneration else { return }
                responses += 1
                let total = attrTotal(first)
                var rows = parseRecent(first).filter { $0.date != nil }
                guard total > 0, !rows.isEmpty else { continue }
                // 统计口径必须跟"听了 N 次"这个数对得上:一页 200 条盖不住的重听大日子,
                // 再翻几页补齐,不然会出现"总数是全天的、最多那首却只从最近 200 条里挑"
                // 的混用。翻页上限兜住极端值,超出部分如实少算。
                let totalPages = Int(dig(first, "recenttracks", "@attr", "totalPages") as? String ?? "") ?? 1
                if totalPages > 1 {
                    for page in 2...min(totalPages, onThisDayMaxPages) {
                        guard let more = await request(method: "user.getrecenttracks", cred: cred,
                                                       extra: base.merging(["page": String(page)]) { _, new in new })
                        else { break }
                        guard epoch == accountEpoch, generation == onThisDayGeneration else { return }
                        rows.append(contentsOf: parseRecent(more).filter { $0.date != nil })
                    }
                }
                let ranked = Self.rankDayTracks(rows)
                guard !ranked.isEmpty else { continue }
                let top = Array(ranked.prefix(3))
                onThisDay = OnThisDayResult(yearsAgo: yearsAgo, total: total, top: top, span: window.span)
                onThisDayUpdatedAt = Date()
                onThisDayOutcome = .loaded
                scheduleSnapshotSave() // 这张卡进快照,下次启动直接端上桌
                // 这三首的封面走跟最近记录**完全同一套**兜底:本机 enrich 缓存 + getinfo
                // (必要时按纠正后的歌手名重查一次)。不补的话它们只剩 coverURL(for:) 的
                // 第一级可用,碰上占位星就是灰块 —— 见 refreshLocalCovers 的注释。
                //
                // 借道 resolvePlayCounts 而不是另写一个只取封面的:它一趟 getinfo 本来就同时
                // 拿次数和封面,顺带写进 trackPlayCounts 的次数是"这首歌的总收听次数",全局
                // 有效(最近记录里要是也有这首就白拿)。这张卡自己显示的「N 次」是当天次数,
                // 来自 entry.count,跟那张表无关,不会串。
                refreshLocalCovers()
                resolvePlayCounts(for: top.map(\.track))
                return
            }
            // 走到这儿 = 三年都没能给出可展示的结果。上面成功那一支是 `return` 出去的,
            // 所以这里只有两种可能,靠 responses 分开(它们该给用户看的东西完全不同,
            // 见 OnThisDayOutcome):
            //   - 有响应过 → 那几天确实没听歌,如实说"没有记录";
            //   - 一次都没回来 → 网络/限流/API 挂了,说"取不到"并给「重试」。
            //     这一支尤其要紧:失败已经占住了 6 小时 TTL(见函数开头),不给重试按钮
            //     就只能等 6 小时或重启 App,点进去一直是空白。
            guard epoch == accountEpoch, generation == onThisDayGeneration else { return }
            switch LastfmKeyPolicy.ReadRound.classify(answered: responses, planned: windows.count, readsRejected: keyRejected) {
            case .complete:
                onThisDay = nil // 确认没有:别让另一天的旧卡继续挂着(见上面 windows.isEmpty 那支)
                onThisDayOutcome = .empty
            case .paused:
                // 没回来的是被拒(要 Pro),不是没响应:不记失败、交还 TTL,读通后照常再取。
                fetchedAt["onthisday"] = nil
            case .failed:
                onThisDayOutcome = .failed
            }
        }
    }

    /// 一段时间里的收听按同一首歌(playCountKey)数次数,取样那一行是这段里最后一次。确定性排序:次数降序 → 最后一次
    /// 更晚的在前 → 歌名;少了后两级的话,并列时取谁全看字典迭代序,同一天刷两次能给出不同的「最多那首」。
    /// 「那年今日」和热力图点开的那一天共用。
    nonisolated static func rankDayTracks(_ rows: [RecentTrack]) -> [OnThisDayResult.TopTrack] {
        var counts: [String: Int] = [:]
        var sample: [String: RecentTrack] = [:]
        var lastPlayed: [String: Date] = [:]
        for r in rows {
            let k = playCountKey(artist: r.artist, title: r.title)
            counts[k, default: 0] += 1
            if sample[k] == nil { sample[k] = r } // 响应是倒序,首见即最后一次
            if let d = r.date, lastPlayed[k] == nil || d > lastPlayed[k]! { lastPlayed[k] = d }
        }
        return counts.keys.compactMap { key -> OnThisDayResult.TopTrack? in
            guard let track = sample[key], let n = counts[key] else { return nil }
            return OnThisDayResult.TopTrack(track: track, count: n, lastPlayed: lastPlayed[key])
        }.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            let ad = a.lastPlayed ?? .distantPast, bd = b.lastPlayed ?? .distantPast
            if ad != bd { return ad > bd }
            return a.track.title < b.track.title
        }
    }

    // MARK: - 热力图上点开的那一天

    /// 热力图上点开的那一天听得最多的几首。点开时按那一天(本地时区 0 点到次日 0 点)去 Last.fm 取收听、当场聚合,
    /// 不留逐条记录;取数分页上限和排序跟「那年今日」同一套。只在内存里:过去那一天的收听不会变,取到就一直用,
    /// 今天那一格每次点开重取;换账号时 resetAll 清掉。见 12 章决策 74。
    typealias DayListensState = ListeningDayListens

    /// 点开的那一天最多列几首。
    static let dayListensTopCount = 5

    /// dayKey(`yyyy-MM-dd`,本地时区) → 点开过的那一天。
    @Published private(set) var dayListens: [String: DayListensState] = [:]

    /// 点开热力图上的 dayKey 那一天。正在取的不重发;取到过的除了今天都直接用;force 给失败态那颗「重试」。
    func loadDayListens(_ dayKey: String, force: Bool = false) {
        switch dayListens[dayKey] {
        case .loading?:
            return
        case .loaded?, .empty?:
            if !force && dayKey != Self.dayKey(Date()) { return }
        case .failed?, nil:
            break
        }
        guard let cred = credentials, !readsPaused else { return }
        // 不用 dayKeyFormatter 解析:零点切夏令时的那一天它解出 nil,浮层会一直转圈。
        guard let start = ListeningMilestones.parseDay(dayKey, calendar: .current),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: start).map({ Calendar.current.startOfDay(for: $0) })
        else {
            dayListens[dayKey] = .failed
            return
        }
        dayListens[dayKey] = .loading
        let epoch = accountEpoch
        let base = ["from": String(Int(start.timeIntervalSince1970)), "to": String(Int(end.timeIntervalSince1970)),
                    "limit": String(onThisDayPageSize)]
        Task {
            guard let first = await request(method: "user.getrecenttracks", cred: cred, extra: base) else {
                if epoch == accountEpoch { dayListens[dayKey] = dayListensUnanswered() }
                return
            }
            guard epoch == accountEpoch else { return }
            var rows = parseRecent(first).filter { $0.date != nil }
            let totalPages = Int(dig(first, "recenttracks", "@attr", "totalPages") as? String ?? "") ?? 1
            if totalPages > 1 {
                for page in 2...min(totalPages, onThisDayMaxPages) {
                    // 后面几页有一页没取到就整次算失败(那一格有「重试」):拿缺页的部分结果排出来的前几首不准,
                    // 记成取到了的话过去那一天不会再重取。
                    guard let more = await request(method: "user.getrecenttracks", cred: cred,
                                                   extra: base.merging(["page": String(page)]) { _, new in new })
                    else {
                        if epoch == accountEpoch { dayListens[dayKey] = dayListensUnanswered() }
                        return
                    }
                    guard epoch == accountEpoch else { return }
                    rows.append(contentsOf: parseRecent(more).filter { $0.date != nil })
                }
            }
            let top = Array(Self.rankDayTracks(rows).prefix(Self.dayListensTopCount))
            let total = attrTotal(first)
            guard total > 0, !top.isEmpty else {
                dayListens[dayKey] = .empty
                return
            }
            dayListens[dayKey] = .loaded(total: total, top: top)
            // 封面走跟「那年今日」同一套兜底(本机 enrich 缓存 + getinfo),见 refreshOnThisDay 里同一处的注释。
            refreshLocalCovers()
            resolvePlayCounts(for: top.map(\.track))
        }
    }

    /// 点开的那一天没取全:被拒(要 Pro)时不记失败、撤掉这一格的状态,读通后点开照常取;别的才是失败(带重试)。
    private func dayListensUnanswered() -> DayListensState? {
        LastfmKeyPolicy.ReadRound.classify(answered: 0, planned: 1, readsRejected: keyRejected) == .paused ? nil : .failed
    }

    // MARK: - 播放热力图(每日计数)

    /// "yyyy-MM-dd"(本地时区) → 当日 scrobble 数。数据来自 user.getRecentTracks 全量
    /// 分页聚合:首次同步整个历史(每页 1000 条,只跑一次),之后增量重扫最近
    /// `dailyRescanDays` 天(通常 1 页)。独立缓存文件,删了无损、下次重建。
    @Published private(set) var dailyCounts: [String: Int] = [:]
    /// 跟 `dailyCounts` 同构、同一次扫描写入:"yyyy-MM-dd" → 当天 0…23 点各几次(收听时段卡,
    /// `ListeningHours`)。两份必须一起增、一起作废,别单独改其中一份。
    @Published private(set) var hourlyCounts: [String: [Int]] = [:]
    /// 盘上的日桶是没有 `hours` 字段的旧快照:按钟点的数补不出来,下一次同步整轮重扫。
    private var hourlyBackfillNeeded = false
    @Published private(set) var dailySyncing = false
    /// 正在跑的是首次全量(含截断自愈重扫):这时 dailyCounts 残缺,按天算的数(近 7 天、环比、
    /// 日均、走势图、收听足迹)都不能用。增量同步期间 dailyCounts 原样保留、收尾才整体替换,
    /// 照常可用,那些地方看这个而不是 `dailySyncing`,免得每轮增量都闪一下。
    @Published private(set) var dailyFullSyncing = false

    /// 「近 7 天」:按天的收听数 + 今天,自然日对齐(`IdleListeningStats.lastSevenDays`),跟环比百分比同源。设置页统计段、
    /// 待机页、歌词窗口待机那一行、菜单栏面板「今日收听」都读这一份,别各算各的。首次全量同步期间按天的数残缺,退回 API 的
    /// `overview.week`。
    var lastSevenDaysCount: Int? {
        guard !dailyFullSyncing else { return overview?.week }
        return IdleListeningStats.lastSevenDays(
            dailyCounts: dailyCounts, today: Date(),
            todayCount: overview?.today,
            dayKey: { Self.dayKey($0) })
    }
    /// 首次全量同步的进度文案;增量同步保持 nil 不占界面。
    @Published private(set) var dailySyncProgress: String?
    @Published private(set) var dailySyncFailed = false
    private var dailySyncedThrough: TimeInterval = 0
    private var dailyLoaded = false
    /// 增量同步每次至少重扫的天数,见 syncHistoryIfNeeded。
    private static let dailyRescanDays: TimeInterval = 14
    /// 历史扫描的世代号。`resetAll` 每次 +1;正在飞的那一轮扫描每次 await 回来都比对,
    /// 对不上就整轮作废、**一个字节都不写**。
    ///
    /// 不比对的话:一轮增量扫描在飞的时候 resetAll 把 dailyCounts/titleForms 清空、文件删掉,随后
    /// ensureFirstSyncBootstrap 又起了一轮首次全量;先前那轮增量收尾时会把**空表 + 自己那几页**当成
    /// 全部写回、水位盖成当下 —— 下次启动 `min(两个水位) > 0` 直接判 .done,首次全量再也不会跑,
    /// 热力图和写法索引就此截断。resetAll 只把 dailySyncing 置 false,拦不住已经起飞的 Task
    /// (refreshBaseline 那边同款竞态由 baselineGen 挡着)。
    private var historySyncGeneration = 0

    private struct DailySnapshot: Codable {
        var username: String
        var syncedThrough: TimeInterval
        var days: [String: Int]
        /// nil = 旧快照,见 `hourlyBackfillNeeded`。
        var hours: [String: [Int]]?
    }

    private static let dailyURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-daily-heatmap.json")

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    static func dayKey(_ date: Date) -> String { dayKeyFormatter.string(from: date) }

    private func loadDailySnapshot() {
        dailyLoaded = true
        guard let cred = credentials,
              let data = FileIO.read(Self.dailyURL),
              let snap = FileIO.decodeJSON(DailySnapshot.self, from: data, source: Self.dailyURL),
              snap.username == cred.user   // 换过账号不吃旧缓存
        else { return }
        dailyCounts = LastfmUndatedListens.droppingUndated(snap.days)
        hourlyCounts = LastfmUndatedListens.droppingUndated(snap.hours ?? [:])
        hourlyBackfillNeeded = snap.hours == nil && !snap.days.isEmpty
        dailySyncedThrough = snap.syncedThrough
    }

    private static let emptyHourRow = [Int](repeating: 0, count: ListeningHours.hoursPerDay)

    /// 按天逐钟点相加。长度不对的旧行当成空行重来,不跟着错位加。
    private static func addHours(_ add: [String: [Int]], into target: inout [String: [Int]]) {
        for (k, row) in add {
            var cur = target[k] ?? emptyHourRow
            if cur.count != ListeningHours.hoursPerDay { cur = emptyHourRow }
            for h in 0..<min(row.count, ListeningHours.hoursPerDay) { cur[h] += row[h] }
            target[k] = cur
        }
    }

    private var dailySaveTask: Task<Void, Never>?

    /// 快照在主线程上拼好,编码和写盘挪到后台(按钟点的数是天数 × 24,账号越老越大);按调用顺序串起来,
    /// 先拼的那份不会晚写、盖掉后拼的。
    private func saveDailySnapshot() {
        guard let cred = credentials else { return }
        let snap = DailySnapshot(username: cred.user, syncedThrough: dailySyncedThrough, days: dailyCounts,
                                 hours: hourlyCounts)
        let url = Self.dailyURL
        let previous = dailySaveTask
        dailySaveTask = Task.detached(priority: .utility) {
            await previous?.value
            guard let data = try? JSONEncoder().encode(snap) else { return }
            FileIO.write(data, to: url)
        }
    }

    // MARK: - 历史全量扫描断点
    //
    // 写法索引和热力图(refreshDailyCounts)必须共用同一次 user.getrecenttracks 全量分页扫描
    // (syncHistoryIfNeeded),不能各自独立扫描——两条独立扫描会让新账号首次连接时请求量翻倍、
    // 容易撞 Last.fm 限速。一页数据同时喂给两个消费者,两个水位(titleFormsSyncedThrough /
    // dailySyncedThrough)收尾时**一起**推进。
    //
    // 这里额外记的断点续传检查点,跟那两个水位是两回事:水位记的是"这个消费者的数据
    // 完整到什么时候",这里记的是"首次全量这一轮扫描本身进行到第几页"——网络抖动/
    // App 被杀之后接着扫,不是从头重来。
    // 只在"首次全量、尚未完成"期间有意义,完成后清空。
    private struct HistorySyncCheckpoint: Codable {
        var username: String
        var page: Int
        var from: TimeInterval
        var startedAt: TimeInterval
        /// `page` 是按每页几条数的。nil = 没存这个字段的旧断点,按 `LastfmHistoryPaging.fallbackPageSize` 算。
        /// 续跑必须沿用这个页大小,页码才对得上同一条记录。
        var limit: Int?
    }

    private static let historyCheckpointURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-history-checkpoint.json")
    private var historyCheckpoint: HistorySyncCheckpoint?
    private var historyCheckpointLoaded = false

    private func loadHistoryCheckpoint() {
        historyCheckpointLoaded = true
        guard let cred = credentials,
              let data = FileIO.read(Self.historyCheckpointURL),
              let cp = FileIO.decodeJSON(HistorySyncCheckpoint.self, from: data, source: Self.historyCheckpointURL),
              cp.username == cred.user
        else { return }
        historyCheckpoint = cp
    }

    private func saveHistoryCheckpoint() {
        guard let cp = historyCheckpoint, let data = try? JSONEncoder().encode(cp) else {
            FileIO.remove(Self.historyCheckpointURL)
            return
        }
        FileIO.write(data, to: Self.historyCheckpointURL)
    }

    // MARK: - 首次连接后台引导(bootstrap)

    enum BootstrapState: Equatable {
        case notStarted
        case syncing(page: Int, totalPages: Int)
        case done
        case failed
    }

    /// 三处 UI(设置账号页、歌词窗口常听面板、待机页)按它决定是显示"首次同步中"占位
    /// 还是照常渲染。纯内存,不持久化——它是 titleFormsSyncedThrough/dailySyncedThrough
    /// 这两个已有水位的观感包装,不是新的持久化状态。「是否完成过首次同步」直接从
    /// min(两个水位) > 0 派生(见 ensureFirstSyncBootstrap),这样已经扫过全量的账号
    /// 不会被强迫重新走一遍"首次同步中"UI。
    @Published private(set) var bootstrapState: BootstrapState = .notStarted

    /// 账号连接成功后调用一次(LastfmAuthFlow);也是 refreshBaseline 的兜底——App
    /// 重启/中途被杀导致首次全量没跑完时,下次打开账号页自动接着跑,不需要重新走一遍
    /// 认证。真正的扫描、进度更新、.done/.failed 收尾都在 syncHistoryIfNeeded 内部——
    /// 那边无论从这个入口触发还是三处 UI 直接调 refreshDailyCounts 触发,都会同样
    /// 更新 bootstrapState,不会有"正在扫但界面不知道"的空窗。
    func ensureFirstSyncBootstrap() {
        guard credentials != nil else { return }
        if !titleFormsLoaded { loadTitleForms() }
        if !dailyLoaded { loadDailySnapshot() }
        // 水位说同步过了、数据却明显截断(见 heatmapLooksTruncated)→ 不能判 .done,交给下面的
        // syncHistoryIfNeeded 自愈重扫 —— 这条路径是页面主刷新每次都走的,不用等用户打开热力图。
        if min(titleFormsSyncedThrough, dailySyncedThrough) > 0, !heatmapLooksTruncated() {
            bootstrapState = .done
            // 历史全量扫描早就跑过,但前几页翻页缓存只在首次全量收尾时补过一次,未必还齐——
            // 这里再补一次。prefetchRecentPagesIfNeeded 按"缺哪页补哪页"幂等,重复调用无害。
            prefetchRecentPagesIfNeeded()
            // 页面主刷新顺带补增量(15 分钟节流):「近 7 天」读的是日桶,只靠热力图 / 待机页
            // 触发的话,不开那两处时日桶可以停在好几天前。
            syncHistoryIfNeeded()
            return
        }
        syncHistoryIfNeeded()
    }

    /// 热力图的按天计数加起来比 Last.fm 报的总 scrobble 数少三成以上 → 判为截断(见 syncHistoryIfNeeded
    /// 里的自愈)。两个数都是"这个账号全部 scrobble"的口径,正常只差几十条。overview 还没取到时不判
    /// (nil → false),别在没有参照的时候把好数据当坏的。
    private func heatmapLooksTruncated() -> Bool {
        LastfmHeatmapTruncation.looksTruncated(dailyTotal: dailyCounts.values.reduce(0, +),
                                               reportedTotal: overview?.total,
                                               rescanAttempted: truncationRescanAttempted)
    }
    private var truncationRescanAttempted = false

    /// 打开热力图时调用。实现见 syncHistoryIfNeeded——跟写法索引首次建索引是**同一次**分页扫描。
    func refreshDailyCounts() {
        syncHistoryIfNeeded()
    }

    /// 合并扫描:写法索引 + refreshDailyCounts(热力图)共用同一次 user.getrecenttracks 全量分页
    /// 扫描——两条独立扫描会让新账号首次连接时请求量翻倍、容易撞 Last.fm 限速。一次分页扫描,
    /// 同一页数据同时喂给两个消费者,两个水位(titleFormsSyncedThrough / dailySyncedThrough)
    /// 在收尾时**一起**推进。共用 dailySyncing 当单飞守卫。
    ///
    /// 两种模式:
    /// - **首次全量**(两个水位都还是 0):边扫边把 dailyCounts/写法索引写进去、每
    ///   `LastfmHistoryPaging.checkpointRows` 条落一次断点(historyCheckpoint),网络抖动/App 被杀之后
    ///   从断点续跑,不用从头重来。
    /// - **增量 top-up**(水位 > 0):全部页成功才合并替换,失败原样保留旧数据。这条路径重扫最近
    ///   14 天(通常 1 页),重跑成本低,不值得为它引入检查点复杂度;更重要的是这条策略对热力图
    ///   "绝不展示不完整数据"的语义很关键,别把它也改成断点续传那一套(会引入"半途失败导致热力图
    ///   缺最近几天数据却不报错"的隐患)。15 分钟节流,时刻记在 titleFormsLastTopUp。
    ///
    /// 每页取 `LastfmHistoryPaging.pageSize` 条;某一页失败就从同一条记录起改用 `fallbackPageSize`
    /// 接着取,这一轮之后都按小页走(页码按条数换算,见 `LastfmHistoryPaging`)。
    private func syncHistoryIfNeeded() {
        guard !dailySyncing else { return }
        guard let cred = credentials else { return }
        // 只读请求歇着(要 Pro)时整轮不起,也不做下面的截断自愈、钟点补齐那两种清空:清了扫不回来,日桶就一直空着。
        guard !readsPaused else { return }
        if !dailyLoaded { loadDailySnapshot() }
        if !titleFormsLoaded { loadTitleForms() }
        if !historyCheckpointLoaded { loadHistoryCheckpoint() }

        // 两个水位取较早的那个作为"这次该从哪开始"的判据:正常情况下两者本该同步
        // 推进(本函数是唯一写入方),取较早值只是防御性的——万一盘上的两份数据
        // 分叉了,宁可多扫一点重叠窗口也不漏扫历史。
        var priorWatermark = min(titleFormsSyncedThrough, dailySyncedThrough)
        // 自愈:水位说"同步过了",可按天计数加起来比 Last.fm 报的总 scrobble 数少一大截,
        // 那这份热力图就是截断的(成因之一见 historySyncGeneration 的注释),不管它是怎么截断的,
        // 都不该顶着水位继续只补最近几页 —— 当成从没同步过,重跑首次全量。
        // 阈值 70%:两个数都是"这个账号全部 scrobble"的口径,正常只差几十条(刚落库的/被删的),
        // 差三成只可能是丢了历史。
        if priorWatermark > 0, heatmapLooksTruncated() {
            logger.notice("history sync: daily counts \(self.dailyCounts.values.reduce(0, +), privacy: .public) vs Last.fm total \(self.overview?.total ?? -1, privacy: .public) — heatmap truncated, forcing a full rescan")
            truncationRescanAttempted = true
            dailyCounts = [:]
            hourlyCounts = [:]
            dailySyncedThrough = 0
            titleFormsSyncedThrough = 0
            historyCheckpoint = nil
            saveHistoryCheckpoint()
            priorWatermark = 0
        }
        // 旧快照没有按钟点的数:整轮重扫补齐。断点也作废 —— 那一轮前面几页同样没记钟点,
        // 接着续跑的话早先那段历史的钟点就永远缺着。
        if hourlyBackfillNeeded {
            logger.notice("history sync: daily snapshot has no hourly counts — full rescan to backfill")
            hourlyBackfillNeeded = false
            dailyCounts = [:]
            hourlyCounts = [:]
            dailySyncedThrough = 0
            historyCheckpoint = nil
            saveHistoryCheckpoint()
            priorWatermark = 0
        }
        let full = priorWatermark <= 0
        if !full, let last = titleFormsLastTopUp, Date().timeIntervalSince(last) < 15 * 60 { return }

        dailySyncing = true
        dailyFullSyncing = full
        dailySyncFailed = false
        titleFormsLastTopUp = Date()
        let syncStartedAt = Date().timeIntervalSince1970
        var from: TimeInterval = 1
        // 全量扫描的上界(带 `to` 请求):这一场首次全量**最初**开扫的时刻,断点续跑沿用断点里记的那个。
        // 页码是从最新一条往回数的 —— 不钉上界的话,中断到续跑之间新增的 k 条会把所有页边界整体下移 k 行,
        // 续跑那一页的前 k 行在更早的日子里被算第二遍;收尾时水位也钉在这个上界,之后新增的由增量补上,
        // 不会因为水位被盖成「续跑那一刻」而漏掉中间那段。
        var scanUpTo = syncStartedAt
        var wipeFromDay: String?
        if !full {
            // 增量至少重扫最近 14 天,不能只从水位那天扫起:水位之后才到、时间戳落在更早日子的
            // scrobble(别的设备离线补交、回填)只能靠重扫收进来。Last.fm 不收 14 天以前的时间戳,
            // 所以这个窗口盖得住所有晚到的记录。
            let rescanStart = Calendar.current.startOfDay(
                for: Date(timeIntervalSince1970: syncStartedAt - Self.dailyRescanDays * 86400))
            let lastDayStart = min(
                Calendar.current.startOfDay(for: Date(timeIntervalSince1970: priorWatermark)),
                rescanStart)
            from = lastDayStart.timeIntervalSince1970
            wipeFromDay = Self.dayKey(lastDayStart)
        } else if let cp = historyCheckpoint, cp.username == cred.user {
            // 断点续传:接着上次成功落盘的那一页继续,不从头来。
            from = cp.from
            scanUpTo = cp.startedAt
        }

        let generation = historySyncGeneration
        Task {
            // 只在这一轮还是"当前世代"时才清忙标志:被 resetAll 作废之后新一轮可能已经起飞,
            // 这里再把 dailySyncing 置 false 会让第三轮插进来跟新一轮并跑。
            defer {
                if generation == historySyncGeneration {
                    dailySyncing = false
                    dailyFullSyncing = false
                }
            }
            let resumed = full ? historyCheckpoint : nil
            var page = resumed.map { $0.page + 1 } ?? 1
            var limit = resumed.map { $0.limit ?? LastfmHistoryPaging.fallbackPageSize } ?? LastfmHistoryPaging.pageSize
            // 初值取起始页而不是 1:续跑从第 N+1 页起,初值写 1 的话循环一次都不进,半截数据会被当成
            // 扫完了收尾(水位盖上、断点清掉),只剩截断自愈从头重扫兜底。第一页回来就换成真实值。
            var totalPages = page
            var requests = 0
            var failed = false
            var fresh: [String: Int] = [:] // 只有增量(!full)分支用:攒够了再一次性合并
            var freshHours: [String: [Int]] = [:] // 同上,按钟点那一份

            while page <= totalPages && requests < LastfmHistoryPaging.maxRequests {
                requests += 1
                var extra = ["limit": "\(limit)", "page": "\(page)", "from": "\(Int(from))"]
                if full { extra["to"] = "\(Int(scanUpTo))" }
                let response = await request(
                    method: "user.getrecenttracks", cred: cred, extra: extra, priority: .background)
                // resetAll 在这次请求飞着的时候把一切归零了:这一轮的每一页都已经无家可归,
                // 不写任何东西、不动任何标志,直接退出(新一轮由 ensureFirstSyncBootstrap 起)。
                guard generation == historySyncGeneration else {
                    logger.notice("history sync: generation changed mid-flight (reset), abandoning this run")
                    return
                }
                guard let obj = response, let (rows, pages) = LastfmRecentTracksPage.parse(obj) else {
                    // 大页失败(超时 / 5xx)先换小页从同一条记录接着取,小页也失败才算这一轮失败。被拒(要 Pro)换小页一样被拒,不换。
                    if limit != LastfmHistoryPaging.fallbackPageSize, !keyRejected,
                       let smaller = LastfmHistoryPaging.page(
                           page, convertingFrom: limit, to: LastfmHistoryPaging.fallbackPageSize) {
                        logger.notice("history sync: page \(page, privacy: .public) × \(limit, privacy: .public) failed, retrying as page \(smaller, privacy: .public) × \(LastfmHistoryPaging.fallbackPageSize, privacy: .public)")
                        page = smaller
                        limit = LastfmHistoryPaging.fallbackPageSize
                        totalPages = max(totalPages, page)
                        continue
                    }
                    failed = true
                    break
                }
                totalPages = pages
                var pageCounts: [String: Int] = [:]
                var pageHours: [String: [Int]] = [:]
                for row in rows {
                    // 顺手收割写法索引(nowplaying 行/畸形行也是真实写法,一并收)。
                    harvestTitleForm(artist: row.artist, title: row.title)
                    guard let uts = row.uts else { continue }
                    let date = Date(timeIntervalSince1970: uts)
                    let key = Self.dayKey(date)
                    pageCounts[key, default: 0] += 1
                    pageHours[key, default: Self.emptyHourRow][Calendar.current.component(.hour, from: date)] += 1
                }
                if full {
                    for (k, v) in pageCounts { dailyCounts[k, default: 0] += v }
                    Self.addHours(pageHours, into: &hourlyCounts)
                } else {
                    for (k, v) in pageCounts { fresh[k, default: 0] += v }
                    Self.addHours(pageHours, into: &freshHours)
                }
                if full && totalPages > 3 {
                    dailySyncProgress = String(
                        format: L10n.t("正在同步历史（%1$@/%2$@ 页）"), "\(page)", "\(totalPages)")
                }
                // bootstrapState 只在**首次全量**时更新——增量 top-up 不是"首次同步"这件事。
                // 无论这次扫描是从哪个入口触发的(ensureFirstSyncBootstrap 还是三处 UI
                // 直接调 refreshDailyCounts),都在这里统一更新,不然热力图先于账号页触发
                // 扫描时,界面会"正在扫但不知道"。
                if full { bootstrapState = .syncing(page: page, totalPages: totalPages) }
                if full {
                    // 按条数间隔落断点+当前 dailyCounts:中断后最多重扫这么多条。不做成每页都存 ——
                    // 每页一次同步磁盘 I/O,换来的精度对"断点续传"这个目标没有意义。
                    if LastfmHistoryPaging.shouldCheckpoint(afterPage: page, limit: limit) {
                        historyCheckpoint = HistorySyncCheckpoint(
                            username: cred.user, page: page, from: from, startedAt: scanUpTo, limit: limit)
                        saveHistoryCheckpoint()
                        saveDailySnapshot()
                    }
                }
                page += 1
                // 节流在 LastfmRateLimiter(全局 4 req/s),这里别再自己 sleep——
                // 跟全局限速叠加会变成每页至少 400ms。
            }
            dailySyncProgress = nil
            if failed {
                // 被拒(要 Pro)不是同步失败:不记失败、不占 15 分钟节流,首次全量也不标失败,读通后照常接着扫。
                let paused = LastfmKeyPolicy.ReadRound.classify(answered: 0, planned: 1, readsRejected: keyRejected) == .paused
                if paused {
                    titleFormsLastTopUp = nil
                } else {
                    dailySyncFailed = true
                }
                if full {
                    // 首次全量失败在半途:落一次断点,下次从这里接着扫,不回到第 1 页。
                    // page 此刻是"正要扫但失败了"的那一页,退一格才是"已确认成功"的页。
                    if page > 1 {
                        historyCheckpoint = HistorySyncCheckpoint(
                            username: cred.user, page: page - 1, from: from, startedAt: scanUpTo, limit: limit)
                        saveHistoryCheckpoint()
                    }
                    saveDailySnapshot()
                    bootstrapState = paused ? .notStarted : .failed
                }
                return
            }
            // 到了一轮的请求上限还没扫完(某页降成小页之后,400 页只够 8 万条):按中断处理,落断点、不盖水位,
            // 紧接着从断点再起一轮。当成扫完的话水位一盖、断点一清,最早那段历史再也扫不到。
            if full && page <= totalPages {
                historyCheckpoint = HistorySyncCheckpoint(
                    username: cred.user, page: page - 1, from: from, startedAt: scanUpTo, limit: limit)
                saveHistoryCheckpoint()
                saveDailySnapshot()
                logger.notice("history sync: request budget used up at page \(page, privacy: .public)/\(totalPages, privacy: .public), continuing from the checkpoint")
                Task { @MainActor in self.syncHistoryIfNeeded() }
                return
            }
            if !full {
                var days = dailyCounts
                var hours = hourlyCounts
                if let wipe = wipeFromDay {
                    // "yyyy-MM-dd" 字典序即时间序,直接字符串比较。
                    for k in days.keys where k >= wipe { days.removeValue(forKey: k) }
                    for k in hours.keys where k >= wipe { hours.removeValue(forKey: k) }
                }
                for (k, v) in fresh { days[k, default: 0] += v }
                Self.addHours(freshHours, into: &hours)
                dailyCounts = days
                hourlyCounts = hours
            }
            // 全量只扫到了 scanUpTo(见上面):水位钉在那里,之后新增的由下一次增量从水位那天起补上。
            let syncedThrough = full ? scanUpTo : syncStartedAt
            dailySyncedThrough = syncedThrough
            titleFormsSyncedThrough = syncedThrough
            scheduleTitleFormsSave()
            saveDailySnapshot()
            if full {
                historyCheckpoint = nil
                saveHistoryCheckpoint()
                // 索引首次就绪:此前猜枚举口径的总数已经落后 —— 整表标过期,按写法族重取
                // (旧值留着显示,重取回来再换,见 stalePlayCountKeys)。
                stalePlayCountKeys.formUnion(trackPlayCounts.keys)
                playCountUnavailable = []
                playCountUnavailableAt = [:]
                playCountUnavailableStrikes = [:]
                resolvePlayCounts(for: recent)
                // bootstrap 收尾:历史扫描是最耗请求量的部分,完成后顺手把 overview/最近
                // 记录/12 组常听榜单都预取一遍——不用等用户切到某个 tab 才发现要转圈。
                // fire-and-forget:.done 只代表"历史扫描完成",不等这些小请求也落地
                // (它们本身代价小、不阻塞,见 refreshBaseline/refreshChart 各自的 TTL)。
                refreshBaseline(force: true)
                for kind in ChartKind.allCases {
                    for period in Period.allCases { refreshChart(kind: kind, period: period) }
                }
                // 前几页翻页缓存——refreshBaseline 上面那行只会
                // 落地 recentPage(默认 1)这一页,第 2-10 页要单独补。
                prefetchRecentPagesIfNeeded()
                bootstrapState = .done
            }
        }
    }

    // MARK: - 写法索引(「第 N 次听」的数据驱动合并)
    //
    // 同一首歌因写法差异(全半角括号/繁简/麼麽字形/双语拼接/空格)在 Last.fm 被记成
    // 多本账,猜枚举(PlayCountVariants)永远补不全。这里从用户**自己的全量播放历史**
    // 建 折叠键(PlayCountFold)→ 真实写法族 的索引:查次数时按族查,数据驱动、自更新 ——
    // 新的分裂形态一旦在历史里出现就自动被族住,不需要再补表。userplaycount 只统计本用户
    // 的 scrobble,所以「历史里没有的写法」在 Last.fm 那边必然是 0,索引按构造即完备。
    //
    // 更新机制:①首次全量分页建索引(一次性,后台);②之后每一批**已经拉到手**的
    // scrobble 行(最近记录/热力图分页)顺手收割,零额外请求;③页面主刷新时从水位起低频
    // 增量补漏(App 关着期间产生的新写法,15 分钟节流,通常 1 页)。

    struct TitleForm: Codable, Equatable {
        var artist: String
        var title: String
    }

    private struct TitleFormsSnapshot: Codable {
        var username: String
        var syncedThrough: TimeInterval
        var forms: [String: [TitleForm]]
        /// 写这份文件时的折叠规则版本(PlayCountFold.foldVersion)。加载时版本一致
        /// 直接采用盘上的键;不一致(旧文件缺字段也算)才做一次性重折迁移。
        var foldVersion: Int?
        /// 上一次增量 top-up 的时刻。落盘是为了重启后照样守住 15 分钟节流,不必一启动就再跑一轮
        /// 1–3 页的增量扫描。老文件没有这个字段解成 nil,行为等同"从没 top-up 过"(照旧扫一次)。
        var lastTopUp: Date?
    }

    private static let titleFormsURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-title-forms.json")
    /// 折叠键 → 历史上真实出现过的写法族。
    private var titleForms: [String: [TitleForm]] = [:]
    /// 全量建成/增量补到的水位(uts)。0 = 从未建成,候选退回猜枚举。
    private var titleFormsSyncedThrough: TimeInterval = 0
    private var titleFormsLoaded = false
    private var titleFormsSyncing = false
    private var titleFormsLastTopUp: Date?
    private var titleFormsSaveTask: Task<Void, Never>?

    /// titleForms 的派生索引:桶的键把歌手换成「合唱 credit 的第一位」再聚一遍。
    ///
    /// titleForms 自己按**完整歌手串**分桶,于是同一首歌被两种 credit 写法(「A & B」与「A」)
    /// 记成两本账时,两边互相看不见、两行都显示「第 1 次听」—— 这个索引是唯一能把它们连起来的东西。
    ///
    /// 为什么派生一份而不是直接改 PlayCountFold.key 的歌手口径:那个键是整本统计账的身份,
    /// 改了要 foldVersion +1 并把盘上几千条写法全量重折(见 loadTitleForms 的迁移分支);
    /// 而这里要的只是"查孪生时多看一眼隔壁桶",派生索引在内存里现算就够,零迁移风险。
    private var primaryCreditFamilies: [String: [TitleForm]] = [:]

    /// 从 titleForms 全量重建派生索引。titleForms 整体换过(加载/迁移)时调。
    private func rebuildPrimaryCreditFamilies() {
        var out: [String: [TitleForm]] = [:]
        for family in titleForms.values {
            for form in family { Self.insertForm(form, into: &out) }
        }
        primaryCreditFamilies = out
    }

    /// 往派生索引里塞一条写法(按 歌手|歌名 小写键去重),加载与增量收割共用。
    private static func insertForm(_ form: TitleForm, into index: inout [String: [TitleForm]]) {
        insertForm(form, familyKey: PlayCountFold.familyKey(artist: form.artist, title: form.title), into: &index)
    }

    /// 同上,族键由调用方算好(后台按一份别名表建索引时用,见 buildFamilyIndex)。去重挡掉了返回 false。
    @discardableResult
    private nonisolated static func insertForm(_ form: TitleForm, familyKey key: String,
                                               into index: inout [String: [TitleForm]]) -> Bool {
        let raw = playCountKey(artist: form.artist, title: form.title)
        var fam = index[key] ?? []
        guard !fam.contains(where: { playCountKey(artist: $0.artist, title: $0.title) == raw })
        else { return false }
        fam.append(form)
        index[key] = fam
        return true
    }

    /// 按一份别名表建好的 primaryCreditFamilies,连同每条写法标过期要比的几种键(flushLocalAliasStaleMarks 用)。
    private struct FamilyIndex {
        var families: [String: [TitleForm]] = [:]
        var marks: [FormMarkKeys] = []
    }

    private struct FormMarkKeys {
        var playCountKey: String
        var canonicalArtistKey: String
        var artistKey: String
        var foldedTitle: String
        var baseFamilyKey: String
    }

    /// 按 `keys` 那份别名表建族索引,顺带算好每条写法标过期要比的键。只查 `keys`、不读 PlayCountFold 全局的别名表,
    /// 所以能在后台跑、跟主线程上还在用的旧表互不影响。跟 rebuildPrimaryCreditFamilies 同一个插入顺序和去重。
    private nonisolated static func buildFamilyIndex(_ forms: [String: [TitleForm]],
                                                     keys: EnrichCacheReader.AliasFamilyKeys) -> FamilyIndex {
        var index = FamilyIndex()
        for family in forms.values {
            for form in family {
                let base = keys.baseFamilyKey(artist: form.artist, title: form.title)
                guard insertForm(form, familyKey: keys.familyKey(base: base), into: &index.families) else { continue }
                index.marks.append(FormMarkKeys(
                    playCountKey: playCountKey(artist: form.artist, title: form.title),
                    canonicalArtistKey: keys.canonicalArtistKey(form.artist),
                    artistKey: LocalArtistAliases.artistKey(form.artist),
                    foldedTitle: PlayCountFold.foldTitle(form.title),
                    baseFamilyKey: base))
            }
        }
        return index
    }

    /// 把实时行刚取到的**新鲜合并总数**写进历史行用的 trackPlayCounts。
    ///
    /// 两条路径用的是两份数据 ——
    /// 实时行每次换歌**现取**(refreshNowPlayingCount),历史行读缓存,而那份缓存只在"页内
    /// 出现次数变多"时作废、连播同一首歌时会冻结。这次取数本来就付过了,顺手刷新是白捡的。
    ///
    /// 写本尊 + 全部孪生键:这张表存的就是**合并后的总数**、孪生行显示同一个数(见
    /// resolvePlayCounts 里那段注释),所以整族写同一个值才是自洽的。
    ///
    /// 语义对得上:trackPlayCounts 存"已落库的总次数",而 total 正是 userplaycount 的合并值
    /// (这次播放还没落库 —— 那 +1 是实时行自己加的,不写进表里)。
    ///
    /// 同时把 newestPlaySeen 里这一族的基线清掉:这次播放随后落库时,那条"出现了更新的
    /// 同曲收听"判据才会认出它、把这个数再刷一次。不清的话新落库那条会被当成"已经算过了"。
    private func adoptFreshTotal(_ total: Int, artist: String, title: String,
                                 siblings: [(artist: String, title: String)]) {
        var keys = [Self.playCountKey(artist: artist, title: title)]
        keys += siblings.map { Self.playCountKey(artist: $0.artist, title: $0.title) }
        for k in Set(keys) {
            trackPlayCounts[k] = total
            newestPlaySeen[k] = nil
            // 之前被判"那边没有这一项"的,拿到真数就该解除 —— 否则它永远不再取。
            clearPlayCountUnavailable(k)
            stalePlayCountKeys.remove(k) // 刚取的新鲜值,不再过期
        }
        scheduleSnapshotSave()
    }

    /// 「第 N 次听」的孪生实体候选。索引就绪 → 历史真实写法族(去掉本尊,封顶 8);
    /// 索引未建成(首次全量拉取中/失败过)→ 退回猜枚举。
    private func playCountSiblings(artist: String, title: String) -> [(artist: String, title: String)] {
        if !titleFormsLoaded { loadTitleForms() }
        guard titleFormsSyncedThrough > 0 else {
            return PlayCountVariants.siblings(artist: artist, title: title)
        }
        let selfKey = Self.playCountKey(artist: artist, title: title)
        // 查的是派生索引:同一首歌的"A & B"和"A"两种 credit 落在同一个桶里,两边都能
        // 看见对方,于是两行显示的次数是同一个合计数(不会一行 2 次、一行 1 次)。
        let family = primaryCreditFamilies[
            PlayCountFold.familyKey(artist: artist, title: title)] ?? []
        return family
            .filter { Self.playCountKey(artist: $0.artist, title: $0.title) != selfKey }
            .prefix(8)
            .map { ($0.artist, $0.title) }
    }

    /// 把一条真实出现过的写法收进索引(按 歌手|歌名 小写键去重)。
    private func harvestTitleForm(artist: String, title: String) {
        guard !artist.isEmpty, !title.isEmpty else { return }
        if !titleFormsLoaded { loadTitleForms() }
        let key = PlayCountFold.key(artist: artist, title: title)
        let raw = Self.playCountKey(artist: artist, title: title)
        var family = titleForms[key] ?? []
        guard !family.contains(where: { Self.playCountKey(artist: $0.artist, title: $0.title) == raw })
        else { return }
        let form = TitleForm(artist: artist, title: title)
        family.append(form)
        titleForms[key] = family
        // 派生索引跟着增量更新 —— 少了这一步,App 运行期间新收割到的写法要等下次启动
        // 重新加载才能参与合并。
        Self.insertForm(form, into: &primaryCreditFamilies)
        // 后台正按开工时那份 titleForms 建新族索引:这条换上之后再补进去(见 applyLocalAliases)。
        if familyIndexBuild != nil { formsHarvestedDuringBuild.append(form) }
        scheduleTitleFormsSave()
    }

    private func loadTitleForms() {
        titleFormsLoaded = true
        // 这个文件没有读写方,盘上留着的删掉(12 章决策 61)。
        FileIO.remove(LyrimusePaths.configFile("lyrimuse-lastfm-title-aliases-discovered.json"))
        // 本机 enrich 缓存推出来的别名表要在下面 rebuildPrimaryCreditFamilies 之前灌进 PlayCountFold,
        // 否则首次建出来的族没有它,要等缓存下一次变化才补上。
        lastLocalAliasRefreshAt = Date()
        refreshLocalAliases(rebuildFamilies: false)
        guard let cred = credentials,
              let data = FileIO.read(Self.titleFormsURL),
              let snap = FileIO.decodeJSON(TitleFormsSnapshot.self, from: data, source: Self.titleFormsURL),
              snap.username == cred.user   // 换过账号不吃旧索引
        else { return }
        if snap.foldVersion == PlayCountFold.foldVersion {
            // 折叠规则没变:盘上的键就是当前规则算出来的(保存路径永远写当前规则的键),
            // 直接采用、不重折:全部写法重折一遍(几千条 × 每条数次 ICU 繁简 transform,约百毫秒)
            // 会全压在主线程的首次触碰上。
            titleForms = snap.forms
            titleFormsGeneration += 1
            rebuildPrimaryCreditFamilies()
            flushLocalAliasStaleMarks()
        } else {
            // 折叠规则变过(或旧文件没有版本字段):按当前规则从真实写法重算全部键,
            // 一次性迁移 —— 不用重新全量拉几百页,写法总量几千条,纯本地计算;迁移完
            // 随手落盘(带上新版本号),下次启动走上面的免算路径。
            var refolded: [String: [TitleForm]] = [:]
            for family in snap.forms.values {
                for form in family {
                    let key = PlayCountFold.key(artist: form.artist, title: form.title)
                    let raw = Self.playCountKey(artist: form.artist, title: form.title)
                    var fam = refolded[key] ?? []
                    guard !fam.contains(where: { Self.playCountKey(artist: $0.artist, title: $0.title) == raw })
                    else { continue }
                    fam.append(form)
                    refolded[key] = fam
                }
            }
            titleForms = refolded
            titleFormsGeneration += 1
            rebuildPrimaryCreditFamilies()
            flushLocalAliasStaleMarks()
            scheduleTitleFormsSave()
        }
        titleFormsSyncedThrough = snap.syncedThrough
        // 上次 top-up 时刻跟着回来:15 分钟内重启不再多扫一轮(落在未来的戳视同没有——
        // 时钟回拨时宁可多扫一次)。
        if let last = snap.lastTopUp, last <= Date() { titleFormsLastTopUp = last }
    }

    /// 防抖落盘,编码+写文件挪出主线程 —— 同 scheduleSnapshotSave 的取舍。
    private func scheduleTitleFormsSave() {
        titleFormsSaveTask?.cancel()
        titleFormsSaveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let cred = credentials else { return }
            let snap = TitleFormsSnapshot(
                username: cred.user, syncedThrough: titleFormsSyncedThrough, forms: titleForms,
                foldVersion: PlayCountFold.foldVersion, lastTopUp: titleFormsLastTopUp)
            let url = Self.titleFormsURL
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snap) else { return }
                FileIO.write(data, to: url)
            }.value
        }
    }

    // MARK: 本机推断的别名表 —— 歌手 + 歌名

    /// 上一次灌进 PlayCountFold 的那两张本机别名表,用来判"有没有变"。表本身每次启动后台重算一次(几十毫秒):
    /// 它们是 enrich 缓存 + 引擎三份 MusicBrainz 缓存的派生物,那些本身就在盘上。启动后第一次套用拿来比的旧表
    /// 是盘上记的那份(见 AliasBaseline)。
    ///
    /// 不用编译进二进制的手写表:一切由通用逻辑覆盖,不做特殊化。证据与保守闸见
    /// LocalArtistAliases / EnrichTitleAliases 的头注。
    private var localAliasTables = EnrichCacheReader.LocalAliasTables.empty
    private var localAliasRefreshTask: Task<Void, Never>?
    /// 这次启动套用过别名表没有。没套用过时 localAliasTables 还是空表,不能拿它当旧表比。
    private var localAliasesApplied = false
    /// 盘上记着的那份(读进来的或刚写下的),跟它一样就不重写。
    private var aliasBaselineSaved: EnrichCacheReader.LocalAliasTables?
    private var aliasBaselineSaveTask: Task<Void, Never>?

    /// 受影响写法都标过期之后的那份别名表,连同当时的次数口径版本和折叠规则版本。启动后第一次套用时拿它当旧表比:
    /// 表没变就一个也不标。不记的话每次启动都跟空表比,别名表里几千个写法的次数全被标过期,一打开窗口就重取一遍
    /// (实测每次启动近 4000 个键、一两百个 track.getinfo,见 12 章决策 87)。
    /// 没有记录、哪个版本对不上时跟空表比,全部标一遍(首次装机就靠它把各写法自己的次数换成合并后的)。
    private struct AliasBaseline: Codable {
        var mergedCountsVersion: Int
        var foldVersion: Int
        var tables: EnrichCacheReader.LocalAliasTables
    }

    private static let aliasBaselineURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-alias-baseline.json")

    private static func loadAliasBaseline() -> EnrichCacheReader.LocalAliasTables? {
        guard let data = FileIO.read(aliasBaselineURL),
              let baseline = FileIO.decodeJSON(AliasBaseline.self, from: data, source: aliasBaselineURL),
              baseline.mergedCountsVersion == mergedCountsVersion, baseline.foldVersion == PlayCountFold.foldVersion
        else { return nil }
        return baseline.tables
    }

    /// 攒着的受影响写法都标完了才记下现在这份表:族还没建好、标记还攒着时不记,下次启动照旧拿旧记录比,该标的不漏。
    /// 标了但没等重取就退出的,由判据④在 24 小时内补上(见 stalePlayCountKeys)。
    private func saveAliasBaselineIfSettled() {
        guard localAliasesApplied, pendingLocalAliasTouched.isEmpty, pendingLocalArtistTouched.isEmpty,
              pendingEntityTouched.isEmpty, aliasBaselineSaved != localAliasTables else { return }
        aliasBaselineSaved = localAliasTables
        let baseline = AliasBaseline(mergedCountsVersion: Self.mergedCountsVersion, foldVersion: PlayCountFold.foldVersion,
                                     tables: localAliasTables)
        aliasBaselineSaveTask?.cancel()
        aliasBaselineSaveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            let url = Self.aliasBaselineURL
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(baseline) else { return }
                FileIO.write(data, to: url)
            }.value
        }
    }

    /// 重算两张表并套用(变了才动)。已算好的直接套用;没算好的起后台任务,算完回主线程套用。要重建族时族索引另在后台建,
    /// 建好才一起换上(见 applyLocalAliases)。
    /// 两个调用点:loadTitleForms(首次建族之前,`rebuildFamilies: false` —— 族马上会被那边建出来;
    /// 若那时表还没算好,后台算完会自己带 rebuild 回来)、refreshLocalCoversIfCacheChanged(enrich 缓存
    /// 变了,`true`:重建族并把受影响写法的次数标过期 —— 族的成员变了,合并总数必然变,旧值照显、
    /// 后台重取,见 stalePlayCountKeys)。
    private func refreshLocalAliases(rebuildFamilies: Bool) {
        localAliasRefreshes &+= 1
        if let ready = EnrichCacheReader.localAliasTablesIfComputed {
            applyLocalAliases(ready, rebuildFamilies: rebuildFamilies)
            return
        }
        localAliasRefreshTask?.cancel()
        localAliasRefreshTask = Task { @MainActor [weak self] in
            // nil = 缓存正在重建、读不到:什么都不套用,等下一次缓存变化再来(见 computeLocalAliasTables)。
            guard let tables = await EnrichCacheReader.computeLocalAliasTables() else { return }
            guard let self, !Task.isCancelled else { return }
            // 后台算的这段时间里族可能已经用空表建过了(首次启动就是这样),必须重建。
            self.applyLocalAliases(tables, rebuildFamilies: self.titleFormsLoaded)
        }
    }

    /// 别名表换代、要重建族时,新族索引在后台建(几千条写法 × 每条数次 ICU 繁简变换,主线程上要半秒);建好之前别名表、族索引
    /// 都还是旧的,回主线程一次换上(12 章决策 94)。同一时刻最多一份在建。
    private var familyIndexBuild: (id: Int, tables: EnrichCacheReader.LocalAliasTables)?
    private var familyIndexBuildCount = 0
    /// 后台建族索引期间收割到的写法:索引按开工时那份 titleForms 建,换上之后补进去。
    private var formsHarvestedDuringBuild: [TitleForm] = []
    /// titleForms 整份换过(加载、迁移、换账号)就 +1。后台建的族索引换上前对不上就不用,按现在的 titleForms 当场重建。
    private var titleFormsGeneration = 0

    private func applyLocalAliases(_ derived: EnrichCacheReader.LocalAliasTables, rebuildFamilies: Bool) {
        var tables = derived
        // 实体那一层和撤出表有开关(features.json 的 song_entity_phase1),关着时当空表,族退回原来的写法族(18 章决策 9、19);
        // 上送写法那一层建在实体那一层上,跟它一起关(12 章决策 73)。
        if !FeatureSettingsStore.shared.songEntityPhase1Enabled { tables.entities = [:]; tables.withdrawals = [:]; tables.rewrites = [:] }
        // 后台正为别的一份表建族索引:同一份就等它;不同就作废那份,这一份照常跟已经套用的那份比。
        if let building = familyIndexBuild {
            if rebuildFamilies && building.tables == tables { return }
            familyIndexBuild = nil
            formsHarvestedDuringBuild = []
        }
        guard !localAliasesApplied || tables != localAliasTables else { return }
        guard rebuildFamilies, !titleForms.isEmpty else {
            commitLocalAliases(tables, rebuildFamilies: rebuildFamilies, index: nil)
            return
        }
        familyIndexBuildCount += 1
        let id = familyIndexBuildCount, forms = titleForms, generation = titleFormsGeneration
        let keys = EnrichCacheReader.AliasFamilyKeys(tables)
        familyIndexBuild = (id, tables)
        formsHarvestedDuringBuild = []
        Task { @MainActor [weak self] in
            let index = await Task.detached(priority: .utility) { Self.buildFamilyIndex(forms, keys: keys) }.value
            guard let self, self.familyIndexBuild?.id == id else { return }
            let harvested = self.formsHarvestedDuringBuild
            self.familyIndexBuild = nil
            self.formsHarvestedDuringBuild = []
            self.commitLocalAliases(tables, rebuildFamilies: true,
                                    index: generation == self.titleFormsGeneration ? index : nil, harvested: harvested)
        }
    }

    /// 套用一份别名表:灌进 PlayCountFold、跟旧表比出受影响的写法、重排榜单,要重建族时换上族索引并标过期。`index` 是后台按这份表
    /// 建好的族索引,nil 时当场重建;`harvested` 是建索引期间收割到的写法,换上之后补进去。
    private func commitLocalAliases(_ tables: EnrichCacheReader.LocalAliasTables, rebuildFamilies: Bool,
                                    index: FamilyIndex?, harvested: [TitleForm] = []) {
        // 启动后第一次套用:跟盘上记的那份比(见 AliasBaseline),没有记录就跟空表比。
        let old: EnrichCacheReader.LocalAliasTables
        if localAliasesApplied {
            old = localAliasTables
        } else {
            aliasBaselineSaved = Self.loadAliasBaseline()
            old = aliasBaselineSaved ?? .empty
            localAliasesApplied = true
        }
        localAliasTables = tables
        localAliasRevision &+= 1
        PlayCountFold.setLocalArtistAliases(tables.artists)
        PlayCountFold.setLocalTitleAliases(tables.titles)
        PlayCountFold.setEntityFamilyAliases(tables.entities)
        PlayCountFold.setAliasWithdrawals(tables.withdrawals.mapValues(\.key))
        PlayCountFold.setScrobbleRewriteAliases(tables.rewrites)
        // 本机封面兜底按这张表查本机写法:表在列表封面算好之后才到时(启动时常见),当场重算一次
        if ScrobbleRewriteDisplay.setTable(tables.rewriteDisplay) { refreshLocalCovers() }
        // 受影响的写法先攒起来,等族建好/重建好再按族索引把它们的次数标过期(见 flushLocalAliasStaleMarks):
        // 歌手别名变了 → 这个歌手键、以及新旧代表写法的键;歌名别名变了 → 英文键 + 新旧中文歌名的折叠键。
        for key in Set(old.artists.keys).union(tables.artists.keys) where old.artists[key] != tables.artists[key] {
            pendingLocalArtistTouched.insert(key)
            if let v = old.artists[key] { pendingLocalArtistTouched.insert(LocalArtistAliases.artistKey(v)) }
            if let v = tables.artists[key] { pendingLocalArtistTouched.insert(LocalArtistAliases.artistKey(v)) }
        }
        for artistKey in Set(old.titles.keys).union(tables.titles.keys) {
            let before = old.titles[artistKey] ?? [:], after = tables.titles[artistKey] ?? [:]
            for eng in Set(before.keys).union(after.keys) where before[eng] != after[eng] {
                pendingLocalAliasTouched[artistKey, default: []].insert(eng)
                if let h = before[eng] { pendingLocalAliasTouched[artistKey, default: []].insert(PlayCountFold.foldTitle(h)) }
                if let h = after[eng] { pendingLocalAliasTouched[artistKey, default: []].insert(PlayCountFold.foldTitle(h)) }
            }
        }
        // 实体那一层和上送写法那一层合起来的映射变了 → 那个族键和新旧最终族键;里程碑报过的档跟着抄到新族键下。
        let oldFamilies = old.familyAliases, newFamilies = tables.familyAliases
        if oldFamilies != newFamilies {
            for key in Set(oldFamilies.keys).union(newFamilies.keys) where oldFamilies[key] != newFamilies[key] {
                pendingEntityTouched.insert(key)
                if let v = oldFamilies[key] { pendingEntityTouched.insert(v) }
                if let v = newFamilies[key] { pendingEntityTouched.insert(v) }
            }
            ListenMilestoneCenter.carryOverFamilies(from: oldFamilies, to: newFamilies)
        }
        // 撤出表变了 → 原来的族、撤出后的族,以及它们的最终族键。
        for key in Set(old.withdrawals.keys).union(tables.withdrawals.keys) where old.withdrawals[key] != tables.withdrawals[key] {
            for w in [old.withdrawals[key], tables.withdrawals[key]].compactMap({ $0 }) {
                for k in [w.family, w.key] {
                    pendingEntityTouched.insert(k)
                    if let v = oldFamilies[k] { pendingEntityTouched.insert(v) }
                    if let v = newFamilies[k] { pendingEntityTouched.insert(v) }
                }
            }
        }
        logger.notice("local aliases: \(tables.artists.count, privacy: .public) artist + \(tables.titles.values.reduce(0) { $0 + $1.count }, privacy: .public) title + \(tables.entities.count, privacy: .public) song-entity alias(es) + \(tables.withdrawals.count, privacy: .public) alias withdrawal(s) + \(tables.rewrites.count, privacy: .public) scrobble-rewrite alias(es) inferred from local caches")
        // 只记每张表这次变了几条,不记条目本身:条目是歌名、歌手,诊断包带着 App 日志(LogRedactor 只脱敏凭据),
        // 收听记录不进日志。
        func changedCount<V: Equatable>(_ a: [String: V], _ b: [String: V]) -> Int {
            Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.count
        }
        let titleChanges = Set(old.titles.keys).union(tables.titles.keys)
            .reduce(0) { $0 + changedCount(old.titles[$1] ?? [:], tables.titles[$1] ?? [:]) }
        logger.notice("local aliases changed: \(changedCount(old.artists, tables.artists), privacy: .public) artist, \(titleChanges, privacy: .public) title, \(changedCount(old.entities, tables.entities), privacy: .public) song-entity, \(changedCount(old.withdrawals, tables.withdrawals), privacy: .public) withdrawal, \(changedCount(old.rewrites, tables.rewrites), privacy: .public) scrobble-rewrite")
        remergeCharts()
        // 右键链接查不到时按歌手别名再查一次,别名表一变就重算(它自己按输入早退)。
        refreshChartAppLinks()
        guard rebuildFamilies else {
            saveAliasBaselineIfSettled()
            return
        }
        guard let index else {
            rebuildPrimaryCreditFamilies()
            flushLocalAliasStaleMarks()
            return
        }
        primaryCreditFamilies = index.families
        flushLocalAliasStaleMarks(precomputed: index.marks)
        for form in harvested { Self.insertForm(form, into: &primaryCreditFamilies) }
    }

    /// 别名变了但族索引还没建好时先记在这里(首次加载:loadTitleForms 先灌别名再建族)。
    private var pendingLocalAliasTouched: [String: Set<String>] = [:]   // 歌手键 → 歌名折叠键
    private var pendingLocalArtistTouched: Set<String> = []               // 歌手键(原始或代表)
    private var pendingEntityTouched: Set<String> = []                    // 族键(baseFamilyKey)

    /// 把攒下的受影响写法的次数标过期。族索引刚建好/重建好之后调;旧值照显、后台重取
    /// (stalePlayCountKeys 的语义)。首次装机后的第一次启动也走这里:缓存里存的是各写法自己的次数,
    /// 不标过期的话要等判据④的 24 小时窗口才会换成合并后的数。
    ///
    /// `precomputed` 是后台建族索引时按新表算好的每条写法的键(跟刚换上的 primaryCreditFamilies 一一对应),给了就只做集合查找。
    private func flushLocalAliasStaleMarks(precomputed: [FormMarkKeys]? = nil) {
        defer { saveAliasBaselineIfSettled() }
        guard !primaryCreditFamilies.isEmpty,
              !(pendingLocalAliasTouched.isEmpty && pendingLocalArtistTouched.isEmpty && pendingEntityTouched.isEmpty)
        else { return }
        let touchedTitles = pendingLocalAliasTouched, touchedArtists = pendingLocalArtistTouched
        let touchedFamilies = pendingEntityTouched
        pendingLocalAliasTouched = [:]
        pendingLocalArtistTouched = []
        pendingEntityTouched = []
        var marked = 0
        if let precomputed {
            for k in precomputed where Self.touchesChangedAlias(
                canonKey: k.canonicalArtistKey, artistKey: k.artistKey, foldedTitle: k.foldedTitle, baseFamilyKey: k.baseFamilyKey,
                titles: touchedTitles, artists: touchedArtists, families: touchedFamilies) {
                stalePlayCountKeys.insert(k.playCountKey)
                marked += 1
            }
        } else {
            for family in primaryCreditFamilies.values {
                for form in family where Self.touchesChangedAlias(
                    canonKey: PlayCountFold.canonicalArtistKey(form.artist), artistKey: LocalArtistAliases.artistKey(form.artist),
                    foldedTitle: PlayCountFold.foldTitle(form.title),
                    baseFamilyKey: PlayCountFold.baseFamilyKey(artist: form.artist, title: form.title),
                    titles: touchedTitles, artists: touchedArtists, families: touchedFamilies) {
                    stalePlayCountKeys.insert(Self.playCountKey(artist: form.artist, title: form.title))
                    marked += 1
                }
            }
        }
        if marked > 0 {
            logger.notice("local aliases: \(marked, privacy: .public) play-count key(s) marked stale")
        }
    }

    /// 一条写法沾没沾到这次变了的别名:歌手键、歌名折叠键、族键任一命中。后三个键用到才算(当场算时它们是 ICU 变换)。
    private static func touchesChangedAlias(canonKey: String, artistKey: @autoclosure () -> String,
                                            foldedTitle: @autoclosure () -> String, baseFamilyKey: @autoclosure () -> String,
                                            titles: [String: Set<String>], artists: Set<String>, families: Set<String>) -> Bool {
        if artists.contains(canonKey) || artists.contains(artistKey()) { return true }
        if let folded = titles[canonKey], folded.contains(foldedTitle()) { return true }
        return !families.isEmpty && families.contains(baseFamilyKey())
    }

    // MARK: - 快照(stale-while-revalidate)

    /// 把上一次的数字/榜单/头像/封面落盘,启动时先端上桌,不用空窗几秒等五个请求;
    /// 刷新照常在后台跑。快照就是缓存,删了无损。
    private struct StatsSnapshot: Codable {
        var username: String
        var overview: Overview?
        var recent: [RecentTrack]
        /// 老快照留下的阶梯档位,已不使用;字段保留为可选只为让老快照仍能解出来。
        var recentLimit: Int?
        var charts: [String: [ChartEntry]]
        var artistAvatars: [String: URL]
        var trackCovers: [String: URL]
        /// 老快照没有这几个字段,解码时给空表(不能让整份快照因为缺它而解不出来)。
        var trackPlayCounts: [String: Int]?
        var recentTrackCovers: [String: URL]?
        var recentAlbumCovers: [String: URL]?
        /// 第⑤级(Apple Music 目录)查回来的封面。查一次要一个 iTunes 请求,不持久化的话
        /// 每次冷启动整页缺图的行都要重查一轮。
        var catalogCovers: [String: URL]?
        /// 「每个 key 上次真正验证过 Last.fm 次数的时刻」,**持久化**——跟判据③用的
        /// playCountFetchedAt 是两个不同的字段,那个刻意不持久化(理由见它声明处的注释),这里不能
        /// 复用它。老快照没有这个字段,解码时给空表——效果等同"这些 key 从没被验证过",判据④
        /// (见 PlayCountRecency.stale)会在它们下次出现在最近记录时无条件重新拉取一次。
        /// 为什么必须持久化见 playCountVerifiedAt 属性声明处。
        var playCountVerifiedAt: [String: Date]?
        /// 次数表的口径版本(mergedCountsVersion)。改任何归并口径(别名表、折叠规则、
        /// familyKey 的分组依据)都必须让这个版本号 +1——忘了升版本,旧缓存里按旧口径
        /// 分组求和的数字会一直端上桌,不会自动失效重取(升级版本号前务必先核对本地缓存
        /// 文件里当前的 mergedCountsVersion 实际值,不能只凭代码里上次改到了几来推)。
        /// 缺失/更小 = 旧口径 —— 加载时把次数表整个作废重取。写法索引首次建成时运行期也会
        /// 整表作废一次(见 syncHistoryIfNeeded 首次全量收尾),这里的版本管的是**跨启动**的同一件事。
        /// 老快照里的 hanMergedCounts 布尔字段不再读取,解码时被忽略即视为旧口径。
        ///
        /// 当前版本号与每一版口径改动的真实案例,记在决策日志——这里不重复。
        var mergedCountsVersion: Int?
        /// 第一页的总页数。启动时默认值是 1,不存的话冷启动那一屏曲目已经端上桌,翻页控件那道
        /// `if stats.recentTotalPages > 1` 门槛却要等联网刷新回来才过,这段空窗里翻到列表最底下
        /// 看不到页码。老快照没有这个字段,解码时是 nil,`applySnapshot` 退回默认值 1。
        var recentTotalPages: Int?
        /// 「那年今日」那张卡:不进快照的话每次启动都要重新"正在查"(本机链路 1–9 秒、16% 概率
        /// 直接变成"没能取到")。内容按日历天定义,`onThisDayDay` 一起存——`DailyRefreshGate` 靠它
        /// 判断"这份是哪一天算的",跨天了照旧先显示旧的、背后重取。只在 `.loaded` 时写;empty/failed
        /// 不值得记。
        var onThisDay: OnThisDayResult?
        var onThisDayDay: Date?
        var onThisDayUpdatedAt: Date?
        /// 各刷新键的上次拉取时刻(只存白名单里的键:12 组榜单、baseline、onthisday)。不落盘的话
        /// **每次启动**都把榜单(含歌手榜那次 spawn 引擎进程)、那年今日、baseline 全部重拉一遍——数据
        /// 明明刚从快照端上桌,后面跟着一整轮白发的请求。落盘之后 TTL 跨重启仍然成立;`fresh()` 对
        /// "落在未来"的时间戳判过期(时钟回拨),这里正好靠它兜底。白名单**不含**任何播放次数相关的键:
        /// `playCountFetchedAt` 刻意不落盘(见其注释),别顺手把它塞进来。
        var fetchedAt: [String: Date]?
        /// 榜单对比的上一期窗口,跟 charts 一起存(老快照没有,解码为 nil)。
        var chartWindows: [String: ChartWindow]?
        /// 存盘时每档榜单取几条(ChartVisibleRows.fetchLimit)。跟现在的不一样(含老快照没有这个字段)时,
        /// 榜单照常端上桌,但不带回它们的新鲜戳:打开就按现在的条数重取,不然「显示更多」要等 15 分钟才出现。
        var chartLimit: Int?
        /// 榜单卡底概况的总次数(老快照没有,解码为 nil)。
        var periodListens: [String: Int]?
        /// 存盘时歌曲榜、专辑榜的合并口径(LastfmStatsService.mergedChartVersion)。跟现在的不一样(含老快照没有)时,
        /// 这两种榜照常端上桌,但不带回它们的新鲜戳:打开就按现在的口径重取。
        var mergedChartVersion: Int?
    }

    /// 歌曲榜、专辑榜的合并口径版本:改 ChartMerge 的分组规则、两种榜的折叠键或取数深度时 +1
    /// (见 StatsSnapshot.mergedChartVersion)。
    private static let mergedChartVersion = 11
    /// 次数表的口径版本,读写快照两处都用它,见 StatsSnapshot.mergedCountsVersion。
    private static let mergedCountsVersion = 27

    /// 快照里允许持久化的 `fetchedAt` 键。榜单键是 `"\(kind)|\(period)"`,跟 `refreshChart`
    /// 拼法一致。
    private static let persistedFetchedAtKeys: Set<String> = {
        var keys: Set<String> = ["baseline", "onthisday"]
        for kind in ChartKind.allCases {
            for period in Period.allCases { keys.insert("\(kind.rawValue)|\(period.rawValue)") }
        }
        return keys
    }()

    private static let snapshotURL = LyrimusePaths.cacheFile("lyrimuse-lastfm-stats-cache.json")
    private var snapshotSaveTask: Task<Void, Never>?

    private nonisolated static func readSnapshot(_ url: URL) -> StatsSnapshot? {
        guard let data = FileIO.read(url) else { return nil }
        return FileIO.decodeJSON(StatsSnapshot.self, from: data, source: url)
    }

    /// 读好的快照端上桌。
    private func applySnapshot(_ snap: StatsSnapshot) {
        // 换过账号就不吃旧快照 —— 那是前任的数据
        guard let cred = credentials, cred.user == snap.username else { return }
        // 后台读回来之前已经有请求发出去(打开了统计页)或内容到了:快照只是首屏的底,不拿更旧的去盖。
        guard fetchedAt.isEmpty, overview == nil, recent.isEmpty else {
            logger.notice("stats snapshot arrived after live data, skipped")
            return
        }
        overview = snap.overview
        recent = snap.recent
        // 快照里存的永远是第一页(见 scheduleSnapshotSave),重开也从第一页看起
        recentPage = 1
        // 翻页控件靠它,见 recentTotalPages 字段声明处注释;老快照没这个字段时退回 1。
        recentTotalPages = snap.recentTotalPages ?? 1
        charts = snap.charts
        chartWindows = snap.chartWindows ?? [:]
        periodListens = snap.periodListens ?? [:]
        refreshChartLocalCovers()
        refreshChartAppLinks()
        artistAvatars = snap.artistAvatars
        trackCovers = snap.trackCovers
        // 旧口径的次数不端上桌 —— 见 mergedCountsVersion 字段注释。改动合并口径必须
        // +1,否则存量缓存里按旧口径算出来的数会一直端上桌、永远显示错误的次数。
        trackPlayCounts = snap.mergedCountsVersion == Self.mergedCountsVersion ? (snap.trackPlayCounts ?? [:]) : [:]
        // 老快照没有这个字段,或者上面那行因为口径版本不对已经把 trackPlayCounts 整表
        // 作废——两种情况都不该留着旧的"验证时刻",否则判据④会误以为刚验证过、放过
        // 本该重新拉取的 key(见 playCountVerifiedAt 声明处注释)。
        playCountVerifiedAt = trackPlayCounts.isEmpty ? [:] : (snap.playCountVerifiedAt ?? [:])
        recentTrackCovers = snap.recentTrackCovers ?? [:]
        recentAlbumCovers = snap.recentAlbumCovers ?? [:]
        catalogCovers = snap.catalogCovers ?? [:]
        // 那年今日:有就先端上桌(哪怕是昨天算的——DailyRefreshGate 看 onThisDayDay 会安排
        // 重取,取到再换,跟运行中跨零点的处理一致)。
        if let day = snap.onThisDay {
            onThisDay = day
            onThisDayDay = snap.onThisDayDay
            onThisDayUpdatedAt = snap.onThisDayUpdatedAt
            onThisDayOutcome = .loaded
        }
        // 上次拉取时刻只认白名单里的键(防旧文件/手改塞进别的键),时间戳落在未来的由
        // fresh() 判过期,这里不额外处理。
        if let saved = snap.fetchedAt {
            for (k, v) in saved where Self.persistedFetchedAtKeys.contains(k) {
                // 戳只能跟着**内容**一起回来。这几条路径都是"发请求前先盖戳"(失败/被杀
                // 才清或根本没来得及清):快照里没有对应内容却把戳带回来,重启后就是"内容空、
                // 闸门却说新鲜"——那年今日会挂着"正在查"到 6 小时后,榜单会挂着骨架 15 分钟。
                switch k {
                case "onthisday": if snap.onThisDay == nil { continue }
                case "baseline": if snap.recent.isEmpty && snap.overview == nil { continue }
                default: // 榜单键
                    if snap.charts[k] == nil || snap.chartLimit != ChartVisibleRows.fetchLimit { continue }
                    let merged = k.hasPrefix(ChartKind.tracks.rawValue + "|") || k.hasPrefix(ChartKind.albums.rawValue + "|")
                    if merged, snap.mergedChartVersion != Self.mergedChartVersion { continue }
                }
                fetchedAt[k] = v
            }
        }
        // 本机封面兜底不进快照 —— 它是从 enrich 缓存现算的,存下来只会存一份可能已经过期的
        // 副本。但**必须在这里补算一次**:这条路径不经过 applyRecent,冷启动那一屏就是快照
        // 里的行,不算的话本机能给出封面的行要一直灰到下一次联网刷新回来才补上。
        refreshLocalCovers()
        // 同理:冷启动那一屏的实时行也要能复用快照里这些行的封面,不能等联网刷新回来
        rebuildRecentCoverIndex()
        // 快照里的图提前解码进内存:否则冷启动第一次打开这一页,每张图都要先画一帧占位符
        // 再从 URLCache 里异步取(见 ImageMemoryCache.prewarm)。
        ImageMemoryCache.shared.prewarm(
            Array(artistAvatars.values) + Array(recentTrackCovers.values)
                + Array(recentAlbumCovers.values) + Array(catalogCovers.values)
                + charts.values.flatMap { $0.compactMap(\.imageURL) }
                + recent.compactMap(\.imageURL)
                + (onThisDay?.top.compactMap(\.track.imageURL) ?? []))
        // 其余 fetchedAt 键(翻页缓存等)留空:那些刷新照常发生,快照只是首屏的底
    }

    /// 把榜单上合并后露出的专辑、歌曲连同并进来的其它写法交给引擎预取 Spotify 链接(PlatformPagesWanted)。
    /// 近期时段在前、名次在前,跟引擎查的先后一致。内容没变不重写。
    /// 两个服务的榜单一起写(Last.fm 的在前),ListenBrainz 榜单变了也调。
    func writePlatformPagesWanted() {
        var albums: [PlatformPagesWanted.Item] = []
        var tracks: [PlatformPagesWanted.Item] = []
        let lb = ListenBrainzStatsService.shared
        for source in [{ self.chart($0, $1) }, { lb.chart($0, $1) }] as [(ChartKind, Period) -> [ChartEntry]?] {
            for period in Period.allCases {
                for e in source(.albums, period) ?? [] { albums += e.spellings.map { .init(artist: $0.artist, name: $0.name) } }
                for e in source(.tracks, period) ?? [] { tracks += e.spellings.map { .init(artist: $0.artist, name: $0.name) } }
            }
        }
        let wanted = PlatformPagesWanted(albums: albums, tracks: tracks)
        guard wanted != platformPagesWantedWritten else { return }
        platformPagesWantedWritten = wanted
        let url = LyrimusePaths.configFile(PlatformPagesWanted.fileName)
        Task.detached(priority: .utility) {
            guard let data = wanted.encoded() else { return }
            FileIO.write(data, to: url)
        }
    }

    /// 防抖落盘:一轮刷新会连着改好几个字段,攒 2 秒写一次;nowplaying 行是瞬时状态,
    /// 不落盘(重启后它十有八九已经不是真的)。
    private func scheduleSnapshotSave() {
        snapshotSaveTask?.cancel()
        snapshotSaveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let cred = credentials else { return }
            writePlatformPagesWanted()
            // 最近记录只快照第一页:快照是给"重开时先端上桌"用的,端一页历史上来没有意义。停在历史页时用
            // 第 1 页的缓存顶上(不写的话榜单、头像、那年今日、刷新时间戳会一起丢,重启后全要重取);
            // 连第 1 页的缓存都没有才不写。
            let firstPage: [RecentTrack]
            if recentPage == 1 {
                firstPage = recent
            } else if let cached = recentPageCache[1] {
                firstPage = cached
            } else {
                return
            }
            // 只带**这一页用得上的**次数/封面下快照。这三张表在内存里随"听过多少歌、翻过
            // 多少页"只增不减,整份写盘的话文件会月复一月长大,而快照的用途只是"重开时先把
            // 第一页端上桌",多出来的键一个也用不上(否则是无界增长)。
            let rows = firstPage.filter { $0.date != nil }
            var keptCounts: [String: Int] = [:]
            var keptCovers: [String: URL] = [:]
            var keptAlbumCovers: [String: URL] = [:]
            var keptCatalogCovers: [String: URL] = [:]
            var keptVerifiedAt: [String: Date] = [:]
            for r in rows {
                let key = Self.playCountKey(artist: r.artist, title: r.title)
                if let n = trackPlayCounts[key] { keptCounts[key] = n }
                if let c = recentTrackCovers[key] { keptCovers[key] = c }
                if let c = catalogCovers[key] { keptCatalogCovers[key] = c }
                if let t = playCountVerifiedAt[key] { keptVerifiedAt[key] = t }
                if let ak = Self.albumKey(artist: r.artist, album: r.album), let c = recentAlbumCovers[ak] {
                    keptAlbumCovers[ak] = c
                }
            }
            // 那年今日的三首封面也可能走 ③④⑤ 级兜底——它们的键一并带进快照,冷启动那张卡
            // 才不会灰块(rows 里没有它们)。
            for t in onThisDay?.top.map(\.track) ?? [] {
                let key = Self.playCountKey(artist: t.artist, title: t.title)
                if let c = recentTrackCovers[key] { keptCovers[key] = c }
                if let c = catalogCovers[key] { keptCatalogCovers[key] = c }
                if let ak = Self.albumKey(artist: t.artist, album: t.album), let c = recentAlbumCovers[ak] {
                    keptAlbumCovers[ak] = c
                }
            }
            let snap = StatsSnapshot(
                username: cred.user, overview: overview,
                recent: rows,
                recentLimit: nil,
                charts: charts, artistAvatars: artistAvatars, trackCovers: trackCovers,
                trackPlayCounts: keptCounts,
                recentTrackCovers: keptCovers, recentAlbumCovers: keptAlbumCovers,
                catalogCovers: keptCatalogCovers,
                playCountVerifiedAt: keptVerifiedAt,
                mergedCountsVersion: Self.mergedCountsVersion,
                recentTotalPages: recentTotalPages,
                onThisDay: onThisDayOutcome == .loaded ? onThisDay : nil,
                onThisDayDay: onThisDayOutcome == .loaded ? onThisDayDay : nil,
                onThisDayUpdatedAt: onThisDayOutcome == .loaded ? onThisDayUpdatedAt : nil,
                // 正在取的榜单不带新鲜戳:戳是发请求前盖的,结果回来之前退出的话,戳会跟手上的旧内容一起落盘。
                // 见 12 章决策 28。
                fetchedAt: fetchedAt.filter { Self.persistedFetchedAtKeys.contains($0.key) && !chartLoadingKeys.contains($0.key) },
                chartWindows: chartWindows,
                chartLimit: ChartVisibleRows.fetchLimit,
                periodListens: periodListens,
                mergedChartVersion: Self.mergedChartVersion)
            // 编码 + 落盘放到主线程外:这个类是 @MainActor,Task{} 会继承它的隔离,不 detached 的话
            // JSONEncoder 和同步的 atomic 写(临时文件 + rename)全压在主线程上。
            let url = Self.snapshotURL
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snap) else { return }
                FileIO.write(data, to: url)
            }.value
        }
    }

    // MARK: - 凭据

    /// `debug/lastfm-credentials?state=none` 盖着时统计服务当作没有 Last.fm 凭据,配置不动。
    var debugCredentialsHidden = false

    /// 用户名以**授权返回的**为准(scrobbleUsername),空了才退回手填时代的 lastfmUser
    /// —— 跟卡片头部"已连接:X"的展示优先级一致,别反过来排:两个字段都有值且不同时,
    /// 头部显示 A、下面统计的却是 B 的账号。
    /// Key 优先账号卡那把,退回老的只读 Key,再经 `LastfmAppKeys.readKey` 挑(没填或被拒时用内置的),同引擎侧 lastfmBridgeAPIKey()。
    private var credentials: (user: String, key: String)? {
        guard !debugCredentialsHidden else { return nil }
        let c = ConfigStore.shared
        let user = c.lastfmScrobbleUsername.isEmpty ? c.lastfmUser : c.lastfmScrobbleUsername
        let key = LastfmAppKeys.readKey(own: c.lastfmScrobbleAPIKey.isEmpty ? c.lastfmAPIKey : c.lastfmScrobbleAPIKey)
        guard !user.isEmpty, !key.isEmpty else { return nil }
        return (user, key)
    }

    /// 有没有可用的 Last.fm 账号 —— 歌词窗口那些统计元素(第N次听徽章/欢迎态统计/
    /// 常听面板)按它显隐。非 @Published:凭据变化本来就伴随设置页操作,
    /// 消费方随下一次 body 重算取到新值就够了。
    var isConnected: Bool { credentials != nil }
    /// 连着的账号名(同 `isConnected` 的口径);没连为 nil。
    var connectedUsername: String? { credentials?.user }

    // MARK: - 拉取

    /// 给 SwiftUI `.refreshable`(下拉刷新手势)用:跟 `refreshBaseline` 做同一件事,
    /// 但等到真正拉完(成功/失败/超时)才返回。`refreshBaseline` 本身是即发即忘的——
    /// 内部自己起一个 `Task`,函数一调用就返回——直接塞进 `.refreshable` 的闭包会让
    /// 系统的下拉转圈立刻收起,实际请求其实还在飞,手感是"松手就没反应"。用
    /// `recentUpdatedAt`(成功路径,见 `applyRecent`)/`baselineFailed`(失败路径)的
    /// 变化当完成信号,而不是重新实现一遍 `refreshBaseline` 的请求逻辑——避免两份并行
    /// 维护、行为分裂。超时上限比 `request()` 单次请求的 10s 超时留一点余量,不然真撞上
    /// 慢网络时转圈会比实际请求提前收起。
    func refreshBaselineAndWait(force: Bool = true) async {
        let before = recentUpdatedAt
        refreshBaseline(force: force)
        guard credentials != nil else { return } // 没连账号,refreshBaseline 什么都没做
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if baselineFailed || recentUpdatedAt != before { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    /// 档案数字 + 最近记录。TTL 内重复调用是空操作;force 无视 TTL(换歌触发的
    /// 刷新用 —— 刚唱完的那首就该马上出现,不该被缓存挡两分钟)。
    func refreshBaseline(force: Bool = false) {
        // 历史全量扫描(写法索引+热力图合并后的引导同步)的冷启动/增量补漏/断点续跑
        // 兜底,都挂在这条页面主刷新路径上(内部自带单飞+节流)——这也是"App 重启/
        // 中途被杀导致首次全量没跑完"的兜底:不需要重新走一遍认证,下次打开账号页
        // 自动接着扫。
        ensureFirstSyncBootstrap()
        if force { fetchedAt["baseline"] = nil }
        // 两条早退各记一行,用来判断列表陈旧是哪道闸门早退导致的——这两行是纯诊断,
        // 平时 debug 级不落盘,出问题时用
        // `log show --predicate 'subsystem == "me.yudaotor.lyrimuse"' --last 1h` 就能看。
        guard fresh("baseline", ttl: baselineTTL) == false else {
            logger.debug("refreshBaseline early exit: TTL not expired (baselineTTL=\(self.baselineTTL, privacy: .public)s, force=\(force, privacy: .public))")
            return
        }
        guard let cred = credentials else {
            logger.debug("refreshBaseline early exit: no account credentials")
            return
        }
        fetchedAt["baseline"] = Date()
        baselineGen += 1
        let gen = baselineGen
        // 捕获此刻的页码作为缓存键——响应回来前 recentPage 理论上可能被 goToPage 改掉
        // (下面 guard gen == baselineGen 会挡掉那种情况让整批作废,但缓存键仍然按
        // "这次到底请求的是哪一页"来记,不跟着显示状态漂)。
        let requestedPage = recentPage
        // 同步清掉上一轮的失败标记:refreshBaselineAndWait 调完这个函数立刻就看它,放进 Task 里清的话那一刻还是旧的
        // true,上一次失败过的话下拉刷新一松手就收起。
        baselineFailed = false
        Task {
            // 总数不用单独打 user.getinfo:下面拉最近记录那次(不带 from)的 @attr.total
            // 本来就是全量 scrobble 数,一个请求两用。
            async let recentJSON = request(method: "user.getrecenttracks", cred: cred,
                                           extra: ["limit": String(Self.recentPageSize),
                                                   "page": String(requestedPage)])
            // 两个计数:recenttracks 带 from 时,@attr.total 就是区间内的条数,limit=1
            // 让响应体最小。
            let dayStart = Calendar.current.startOfDay(for: Date())
            async let todayJSON = request(method: "user.getrecenttracks", cred: cred,
                                          extra: ["limit": "1", "from": String(Int(dayStart.timeIntervalSince1970))])
            async let weekJSON = request(method: "user.getrecenttracks", cred: cred,
                                         extra: ["limit": "1", "from": String(Int(Date().timeIntervalSince1970 - 7 * 86400))])
            let (r, t, w) = await (recentJSON, todayJSON, weekJSON)
            guard gen == baselineGen else { return } // 已有更新一代在飞/已完成,这批作废
            // 三个响应**各自落地**,别写成 all-or-nothing:本机链路单次 16% 超时,三个都成功只有
            // 0.84³≈59%,整批作废的话四成的轮询刷新白发、还顺手弹一次「重试」。拿到哪个用哪个;
            // `baselineFailed` 只描述**最近记录那一列**(界面主体)有没有拿到——数字缺一两个不算失败,留旧值。
            if let r {
                let rows = parseRecent(r)
                // 只在还停在请求那一页时才换列表:goToPage 命中缓存的两条路不递增 baselineGen(不该连带作废
                // 今日 / 本周计数),这期间翻了页的话,这批是别的页,换上去就是「页码写第 2 页、列表是第 1 页」。
                // 缓存照样按请求的那一页记。
                if requestedPage == recentPage {
                    applyRecent(rows)
                    applyRecentPaging(r) // 总页数只在响应里,首次加载这条路径也得取(翻页控件靠它才出现)
                }
                // 顺手更新 recentPageCache:定时刷新本来就按"看的哪页刷哪页",存进缓存后
                // goToPage 翻回来不必再打一次一模一样的请求。
                storeFetchedPage(requestedPage, rows: rows, json: r)
            }
            mergeOverview(total: r.map(attrTotal), today: t.map(attrTotal), week: w.map(attrTotal))
            if let t { recordTodayFetched(dayStart: dayStart, count: attrTotal(t)) }
            if r == nil || t == nil || w == nil {
                fetchedAt["baseline"] = nil // 有失败就不占 TTL,下一拍能补
                logger.warning("refreshBaseline partially failed: recent=\(r != nil, privacy: .public) today=\(t != nil, privacy: .public) week=\(w != nil, privacy: .public)")
            }
            if r == nil {
                baselineFailed = true
                return
            }
            scheduleSnapshotSave()
        }
    }

    /// 把这一轮拿到的数字并进 `overview`:缺的字段保留旧值。`overview` 还是 nil(这个账号
    /// 从没成功过、也没有快照)时不凑数——三个都到齐才建,宁可继续显示"—"也不显示一个
    /// 假的 0。
    private func mergeOverview(total: Int?, today: Int?, week: Int?) {
        if var ov = overview {
            if let total { ov.total = total }
            if let today { ov.today = today }
            if let week { ov.week = week }
            overview = ov
        } else if let total, let today, let week {
            overview = Overview(total: total, today: today, week: week)
        }
    }

    /// 专辑封面表的键:歌手 + 专辑名,大小写/首尾空白不算差异;空专辑名返回 nil —— 空专辑不该
    /// 互相共享封面。**必须带歌手**:只用专辑名的话是个全局命名空间,两个不同歌手的同名专辑会
    /// 互相覆盖,第④级兜底就会拿到别人专辑的封面,还会随快照长期留存。
    nonisolated static func albumKey(artist: String, album: String?) -> String? {
        guard let a = album?.trimmingCharacters(in: .whitespaces), !a.isEmpty else { return nil }
        return artist.trimmingCharacters(in: .whitespaces).lowercased() + "|" + a.lowercased()
    }

    /// 一行最近记录该用哪张封面:①自带的(scrobble 记录里的真图)→ ②**本机缓存里引擎
    /// 解析出的那张** → ③getinfo 纠正后的曲目封面 → ④同专辑兄弟曲目的封面 → ⑤Apple Music
    /// 目录。都没有才留空位。
    ///
    /// 第二级(本地)的价值:Last.fm 对中文曲库缺图非常常见(只给全部缺图实体共用的
    /// 白星占位图,被 imageURL() 正确滤掉),而同一张专辑网易云往往是有图的,引擎
    /// 播放时早就解析并存进 enrich 缓存了。
    ///
    /// 放在第二级而不是第一级:scrobble 自带图能用的行就别换了(换了只是徒增变化,26pt
    /// 的显示尺寸也看不出清晰度差别);但要排在两级 Last.fm 网络兜底**之前** —— 本地
    /// 命中就不必再为这一行发 getinfo 请求了,见 resolvePlayCounts 里的 hasCover。
    func coverURL(for track: RecentTrack) -> URL? {
        if let own = track.imageURL {
            // 自带图的第二道纠正:本机缓存里有**封面归属已核实**的图
            // (cover_album 对得上这一行的专辑)时,它比 Last.fm 给这条 scrobble 挂的实体图
            // 更可信 —— Last.fm 会把一条 scrobble 对到它库里另一张专辑(比如同一首歌的另一场现场)
            // 的曲目实体上,自带图就是那张专辑的封面;同专辑其余行恰好没有自带图时,下面那道
            // "同专辑 ≥2 行自带图共识"无能为力(共识表是空的)。注意门槛:普通
            // localCovers(只按歌手+歌名命中、没核实过封面归属)**没有**这个资格,不然
            // 引擎解析错版本存下的图反而会把 Last.fm 对的图顶掉。
            if let verified = localAlbumVerifiedCovers[Self.playCountKey(artist: track.artist, title: track.title)],
               verified != own {
                return verified
            }
            // 自带图**不是无条件优先**:同一首歌被两种歌手写法拆成两个 Last.fm 实体时,两边挂的图
            // 可能不是同一张(一边是单曲封面、一边是专辑封面),同一张专辑连播的列表里就会孤零零
            // 混进一张别的图。
            //
            // 判据是"同专辑的其它行怎么挂"(≥2 行一致才算共识,见 ArtistCredit),不是
            // "本机缓存说什么" —— 只纠正**跟同伴不一致**的那一行,不整体改变封面来源。
            if let key = ArtistCredit.albumConsensusKey(artist: track.artist, album: track.album),
               let consensus = albumConsensusCovers[key], consensus != own {
                return consensus
            }
            return own
        }
        if let local = localCovers[Self.playCountKey(artist: track.artist, title: track.title)] {
            return local
        }
        if let byTrack = recentTrackCovers[Self.playCountKey(artist: track.artist, title: track.title)] {
            return byTrack
        }
        if let key = Self.albumKey(artist: track.artist, album: track.album),
           let byAlbum = recentAlbumCovers[key] { return byAlbum }
        // 第⑤级:Apple Music 目录(iTunes Search)。前四级里只有本机 enrich 缓存覆盖得了「Last.fm
        // 对中文曲库缺图」这一大类,而那一级**只有本机播过才有数据**:iPhone 听的歌、翻历史页看到的
        // 老歌天生在它的盲区里(实测抽样 205 首里 25% 缺图,getinfo 只救回 20%,整张 live 专辑都没图时
        // 同专辑兄弟一张都救不到)。
        // 排最后:前四级任一命中就不发这个请求,且匹配不上时留空位而不是硬塞一张,
        // 挑选规则见 MusicCatalogSearch.pickArtwork。
        return catalogCovers[Self.playCountKey(artist: track.artist, title: track.title)]
    }

    /// 第⑤级:Apple Music 目录查回来的封面(键跟 playCountKey 同口径)。
    ///
    /// 跟前四级的分工:①行自带图、③getinfo、④同专辑兄弟 都来自 Last.fm,②来自本机
    /// 引擎解析。这一级是唯一「Last.fm 没有、本机也没播过」时还能出图的来源。
    /// 进快照持久化 —— 查一次要一个 iTunes 请求,翻页来回不该重查。
    @Published private(set) var catalogCovers: [String: URL] = [:]
    /// 问过 Apple Music、那边也匹配不上的行。**匹配不上就留空位**,不退回搜索结果第一条
    /// (那样会配上完全无关的封面)。
    /// 只在请求**成功返回**但挑不出条目时才记,超时/限流留给下次重试。退避与落盘同 coverUnavailable。
    private var catalogCoverUnavailable = CoverUnavailableLedger()
    private var catalogCoversInFlight = Set<String>()
    /// 每一轮最多为几行查 Apple Music。iTunes Search 没有公开配额,社区实测约 20 次/分钟,
    /// 而缺图的行可能占满一整页 —— 分几轮慢慢补,别一次把额度打光(封面是锦上添花,
    /// 拖几轮没关系)。
    private static let catalogCoverBatch = 6

    /// 本机 enrich 缓存能给出封面的行(键跟 playCountKey 同口径)。
    ///
    /// 在 refreshLocalCovers 里一次性算好,而不是让视图每行现查:列表每次重绘都会把每一行过一遍,
    /// 每行一次缓存查询白烧主线程。
    private(set) var localCovers: [String: URL] = [:]

    /// localCovers 的严格子集:这张图的 cover_album 也对得上这一行的专辑(引擎核实
    /// 过封面归属)。只有这一档有资格排到 Last.fm 自带图**前面**,见 coverURL(for:) 的注释。
    private(set) var localAlbumVerifiedCovers: [String: URL] = [:]

    /// 上次算 localCovers 时本机缓存的已解码版本(decodedContentVersion)。
    private var localCoversStamp: EnrichCacheReader.ContentVersion?
    private let cacheDiskReads = SingleFlightBackgroundRead<EnrichCacheReader.DiskState>()

    /// 本机缓存推进了就跟上:别名表(「第 N 次」、榜单合并、ListenBrainz 写法族都读)两边共用,只要套用过就跟,不看 Last.fm 凭据;
    /// 本机封面兜底、平台链接只给 Last.fm 那份,要有凭据。由 `ListeningStatsHub` 5 秒一拍调:设置页统计卡那一拍是 2 分钟一次,
    /// 歌词窗口的停播页、榜单单独开着、又停着播时 feed 不再变化,没有别的入口推动重算。缓存那几份文件的状态在后台取好再交给读取器,
    /// 主线程不碰盘(14 章决策 252);版本没变只是一次比较。见 12 章决策 142。
    func refreshLocalCachesOnAdvance() {
        guard credentials != nil || localAliasesApplied else { return }
        let hint = EnrichCacheReader.diskHint
        cacheDiskReads.start(read: { EnrichCacheReader.readDiskState(hint: hint) }) { [weak self] disk in
            EnrichCacheReader.withDiskState(disk) {
                guard let self else { return }
                if let change = EnrichCacheReader.dropAliasTablesIfSidecarsMoved(), self.localAliasesFollowCache {
                    self.scheduleLocalAliasRefreshAfterCacheChange(immediately: change == .rewrites)
                }
                guard self.credentials != nil else {
                    self.refreshLocalAliasesIfCacheAdvanced()
                    return
                }
                guard EnrichCacheReader.decodedContentVersion != self.localCoversStamp else { return }
                self.refreshLocalCoversIfCacheChanged()
            }
        }
    }

    /// 别名表要跟着本机缓存重推:Last.fm 写法索引读过,或 ListenBrainz 收听历史已经套用过一版。
    private var localAliasesFollowCache: Bool { titleFormsLoaded || localAliasesApplied }

    /// 没连 Last.fm 时只跟别名表:读取器已解码的版本推进了(引擎补了歌名、歌手别名)就排一次节流的重推。不推动解码、
    /// 不算封面兜底和平台链接;读取器靠歌词那条路推进。
    private var localAliasCacheStamp: EnrichCacheReader.ContentVersion?
    private func refreshLocalAliasesIfCacheAdvanced() {
        guard localAliasesApplied, EnrichCacheReader.hasDecodedEntries else { return }
        let stamp = EnrichCacheReader.decodedContentVersion
        guard stamp != localAliasCacheStamp else { return }
        let first = localAliasCacheStamp == nil
        localAliasCacheStamp = stamp
        if !first { scheduleLocalAliasRefreshAfterCacheChange() }
    }

    /// 本机缓存变了就重算本机封面兜底表。
    ///
    /// 为什么需要单独一条路:本机 enrich 缓存会**自己**变——引擎解析出封面、
    /// 或者同专辑预取一次灌进来一整张专辑,都不伴随任何 Last.fm 响应。只在应用了一次
    /// Last.fm 响应时才重算(applyRecent / 那年今日 / 读盘缓存三处)的话,列表上那些行
    /// 会一直是灰块,直到下一次真的有响应被应用。
    ///
    /// 内容没变就直接返回,所以可以挂在定时轮上。stamp 必须用**已解码代**的版本
    /// (decodedContentVersion),不能用文件即时 mtime:Reader 在后台解码,拿文件 mtime 当 stamp 会在
    /// "写盘了但还没解码采纳"的窗口里把这次变化盖章烧掉——空闲态(没有 poll 在推进解码)引擎
    /// 的落盘在统计页就永远看不到了。先 refreshIfNeeded() 让 Reader 自己推进(空闲态这里
    /// 就是唯一的推进者),再按已解码版本判变化。
    func refreshLocalCoversIfCacheChanged() {
        // 本机缓存还没解过(冷启动)时 refreshIfNeeded 会在主线程同步整份解码:交给后台,解好再来(见 awaitCoverLookups)
        if !EnrichCacheReader.hasDecodedEntries, awaitCoverLookups(.cacheAdvance) { return }
        EnrichCacheReader.refreshIfNeeded()
        refreshArtistRegionsIfChanged()
        // 右键链接另外还跟着引擎的平台主页缓存走,放在下面那道判断前面(它自己按输入早退)
        refreshChartAppLinks()
        let stamp = EnrichCacheReader.decodedContentVersion
        guard stamp != localCoversStamp else { return }
        localCoversStamp = stamp
        // 两份本机封面兜底只给面板看:每行一次缓存查询,缓存一推进还要重建索引,一轮几十毫秒主线程,跟歌词滚动抢。
        // 没有面板在屏上时不算,露出来那一刻补算(setLocalCoversConsumer / setChartAppLinksOnScreen,12 章决策 40)。
        if chartAppLinksOnScreen || !localCoversConsumers.isEmpty { refreshLocalCovers() }
        if chartAppLinksOnScreen { refreshChartLocalCovers() }
        // 同一份缓存还派生第三层歌名别名:引擎刚给某首英文名的歌解析出跟
        // 中文名同一个网易云 id,这一拍就该并族、次数标过期,不等下次启动。写法索引没加载时
        // 不动 —— loadTitleForms 自己会在建族前灌一次。
        if localAliasesFollowCache { scheduleLocalAliasRefreshAfterCacheChange() }
    }

    /// 缓存变化触发的别名重算,节流到 `localAliasRefreshInterval` 一次。
    ///
    /// 两张表每次都要把本机缓存九千多条的歌词正文整份过一遍(`EnrichTitleAliases.derive`),一次就是几秒 CPU;
    /// 而缓存的已解码版本在补搜 / 全量扫库期间每处理一首就推进一次(约 13 秒),每推进一次就整份重算的话,
    /// 一个核心会断断续续地满载一整天。别名只影响「第 N 次听」按族合并,晚几分钟跟上没有代价:期间再有变化只排
    /// 一次到点的补算,不丢最后那一版。`immediately`:引擎刚写了编目结论(一首歌一次),不节流,排着的补算一起取消。
    private func scheduleLocalAliasRefreshAfterCacheChange(immediately: Bool = false) {
        let now = Date()
        guard !immediately, let last = lastLocalAliasRefreshAt,
              now.timeIntervalSince(last) < Self.localAliasRefreshInterval else {
            pendingLocalAliasRefresh?.cancel()
            pendingLocalAliasRefresh = nil
            lastLocalAliasRefreshAt = now
            refreshLocalAliases(rebuildFamilies: titleFormsLoaded)
            return
        }
        guard pendingLocalAliasRefresh == nil else { return }
        let wait = Self.localAliasRefreshInterval - now.timeIntervalSince(last)
        pendingLocalAliasRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.pendingLocalAliasRefresh = nil
            guard self.localAliasesFollowCache else { return }
            self.lastLocalAliasRefreshAt = Date()
            self.refreshLocalAliases(rebuildFamilies: self.titleFormsLoaded)
        }
    }

    private static let localAliasRefreshInterval: TimeInterval = 300
    /// 别名表每套用一版加一。ListenBrainz 的写法族索引(`ListenBrainzHistorySync`)跟着它重建,两边按同一份表归并。
    @Published private(set) var localAliasRevision = 0

    /// 别名表还没套用过(没连 Last.fm、写法索引没读过)时套用一次:ListenBrainz「第 N 次听」按写法族归并也读 `PlayCountFold` 全局那份表。
    func ensureLocalAliasesApplied() {
        guard !localAliasesApplied else { return }
        refreshLocalAliases(rebuildFamilies: titleFormsLoaded)
    }
    private var lastLocalAliasRefreshAt: Date?
    /// 别名表重算排过几次(表没变时不加 `localAliasRevision`),`debug/state` 用。
    private var localAliasRefreshes = 0
    private var pendingLocalAliasRefresh: Task<Void, Never>?

    /// 「歌手来自哪里」卡的数据(引擎 artistregions.go 写,`ArtistRegions`),键是 Last.fm 时段名。只读。
    @Published private(set) var artistRegions: [String: ArtistRegions.Period] = [:]
    private var artistRegionsVersion: Date?

    /// 按文件修改时间判断,没变不读。卡片出现时读一次,之后跟着统计页每 2 分钟那一拍(refreshLocalCoversIfCacheChanged)。
    func refreshArtistRegionsIfChanged() {
        let url = LyrimusePaths.cacheFile(ArtistRegions.fileName)
        let version = FileIO.modificationDate(url)
        // 跟引擎用同一个账号名比(它按 lastfm_user 取榜单),不是 credentials 优先取的打卡账号。
        let user = ConfigStore.shared.lastfmUser
        guard version != artistRegionsVersion, !user.isEmpty else { return }
        artistRegionsVersion = version
        let parsed = FileIO.read(url).map { ArtistRegions.parse($0, user: user) } ?? [:]
        if parsed != artistRegions { artistRegions = parsed }
    }

    /// 上一次算出 `localCovers` 用的输入:行的身份序列 + enrich 缓存的版本。
    ///
    /// 这条路径由 feed 文件轮询驱动(引擎每 15 秒重写一次那份文件),而行和缓存
    /// 绝大多数时候都没动。不判重就是每 15 秒把 recent 加"那年今日"的**每一行**重做两次
    /// 模糊匹配查封面 —— 全在主线程上,实测一轮约 200ms;悬浮歌词/灵动岛/菜单栏/歌词窗口
    /// 共用这条主线程,一停就是四个面一起停。
    private var localCoversInputs: (keys: [String], cacheVersion: EnrichCacheReader.ContentVersion)?

    /// 本机缓存的条目或封面索引还没备好时等着补算的几处(12 章决策 97)。
    private enum CoverLookupWaiter { case recent, charts, appLinks, cacheAdvance }
    private var coverLookupWaiters = Set<CoverLookupWaiter>()
    /// 等着的期间要补次数 / 封面的那几批行,备好时按原样重发。
    private var playCountsAwaitingCoverLookups: [(rows: [RecentTrack], priority: LastfmRateLimiter.Priority)] = []

    /// 本机缓存还没备好(冷启动还没解码,或者同步解完还没建索引):交给后台备(`EnrichCacheReader.prepareCoverLookupsInBackground`),
    /// 这一次先不查,备好时回来补算,返回 true。不能在这里当场查:第一次查询会在主线程上整份解码、逐份建索引,一停就是好几秒。
    /// 备不了(文件不在、这一版解不开、压力让出后正在重建)返回 false,照旧当场查。
    private func awaitCoverLookups(_ waiter: CoverLookupWaiter) -> Bool {
        if coverLookupWaiters.isEmpty {
            guard EnrichCacheReader.prepareCoverLookupsInBackground({ [weak self] in self?.coverLookupsPrepared() }) else {
                return false
            }
        }
        coverLookupWaiters.insert(waiter)
        return true
    }

    /// 备好了(或者期间内容换过代、那份作废):等着的几处各补算一次,还没备好的会再交一次。
    private func coverLookupsPrepared() {
        let waiters = coverLookupWaiters
        let counts = playCountsAwaitingCoverLookups
        coverLookupWaiters = []
        playCountsAwaitingCoverLookups = []
        if waiters.contains(.cacheAdvance) { refreshLocalCoversIfCacheChanged() }
        if waiters.contains(.appLinks) { refreshChartAppLinks() }
        if waiters.contains(.charts) { refreshChartLocalCovers() }
        if waiters.contains(.recent) { refreshLocalCovers() }
        for batch in counts { resolvePlayCounts(for: batch.rows, priority: batch.priority) }
    }

    /// 重算本机封面兜底。覆盖**列表上所有会显示封面的行**:最近记录那一页 +「那年今日」那三首
    /// (只算前者的话,那三首在 coverURL(for:) 里只有第一级可用,碰上占位星就是灰块)。
    ///
    /// 整体替换而不是往里 merge:这张表要跟着"当前屏幕上有哪些行"走,merge 会让它随翻页无界增长。
    ///
    /// 返回 false:本机缓存还没备好、这一次没算(冷启动),备好时自己补算(见 awaitCoverLookups)。
    @discardableResult
    private func refreshLocalCovers() -> Bool {
        let rows = recent + (onThisDay?.top.map(\.track) ?? [])
        // 行、缓存和改写显示表都没动 → 算出来跟上次逐字节相同,直接留着(理由见 localCoversInputs)。
        let keys = ["rewrites\u{1}\(ScrobbleRewriteDisplay.revision)"] + rows.map {
            "\(Self.playCountKey(artist: $0.artist, title: $0.title))\u{1}\($0.album ?? "")"
        }
        let cacheVersion = EnrichCacheReader.decodedContentVersion
        if let last = localCoversInputs, last.keys == keys, last.cacheVersion == cacheVersion {
            return true
        }
        // 已经显示的封面留着不清,备好时整表换上
        if !rows.isEmpty, awaitCoverLookups(.recent) { return false }
        localCoversInputs = (keys, cacheVersion)
        var out: [String: URL] = [:]
        var verified: [String: URL] = [:]
        for r in rows {
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            // 上送写法查不到时按改写成它的本机写法再查(ScrobbleRewriteDisplay)
            let spellings = ScrobbleRewriteDisplay.coverSpellings(artist: r.artist, title: r.title)
            if out[key] == nil,
               let url = spellings.lazy.compactMap({ EnrichCacheReader.coverURL(artist: $0.artist, title: $0.title, album: r.album ?? "") }).first {
                out[key] = url
            }
            // 专辑核实版单独一张表:只有 cover_album 也对上这一行专辑的图才进来 ——
            // 它有资格**纠正** Last.fm 自带图(见 coverURL(for:) 第①级),普通 localCovers
            // 只配当自带图缺失时的兜底。
            if verified[key] == nil, let album = r.album, !album.isEmpty,
               let url = spellings.lazy.compactMap({ EnrichCacheReader.albumVerifiedCoverURL(artist: $0.artist, title: $0.title, album: album) }).first {
                verified[key] = url
            }
        }
        localCovers = out
        localAlbumVerifiedCovers = verified
        return true
    }

    /// 重算榜单的本机封面兜底。Last.fm 对中文曲库缺图很常见(歌曲没挂专辑、专辑页一张图都没有),而榜单上的歌
    /// 大多在本机播过,本机缓存里有引擎解析出来的封面。只查 Last.fm 没给图的行:专辑榜里没有图的、
    /// 歌曲榜里 track.getInfo 还没补到封面的。每行一次 EnrichCacheReader 查询,所以按输入判重,行和缓存都没变
    /// 就不重算(同 localCoversInputs)。
    private func refreshChartLocalCovers() {
        var wanted: [(key: String, kind: ChartKind, spellings: [(artist: String, name: String)])] = []
        var seen = Set<String>()
        for (chartKey, entries) in charts {
            guard let kind = ChartKind(rawValue: String(chartKey.prefix { $0 != "|" })), kind != .artists else { continue }
            for e in entries {
                let missing = kind == .albums ? e.imageURL == nil : trackCovers["\(e.detail)|\(e.name)"] == nil
                let key = Self.chartLocalCoverKey(kind: kind, artist: e.detail, name: e.name)
                if missing, seen.insert(key).inserted { wanted.append((key, kind, e.spellings)) }
            }
        }
        wanted.sort { $0.key < $1.key }
        let keys = wanted.map { w in w.key + w.spellings.dropFirst().map { "\u{1}" + $0.artist + "\u{2}" + $0.name }.joined() }
        let cacheVersion = EnrichCacheReader.decodedContentVersion
        if let last = chartLocalCoversInputs, last.keys == keys, last.cacheVersion == cacheVersion { return }
        if !wanted.isEmpty, awaitCoverLookups(.charts) { return }
        chartLocalCoversInputs = (keys, cacheVersion)
        var out: [String: URL] = [:]
        for w in wanted {
            // 显示的写法查不到时按并进来的写法依次再查
            let url: URL? = w.kind == .tracks
                ? w.spellings.lazy.compactMap { EnrichCacheReader.coverURL(artist: $0.artist, title: $0.name, album: "") }.first
                : w.spellings.lazy.compactMap { EnrichCacheReader.albumCoverURL(artist: $0.artist, album: $0.name) }.first
            if let url { out[w.key] = url }
        }
        if out != chartLocalCovers { chartLocalCovers = out }
    }

    /// 给所有榜单行、当前这页最近记录和实时行那首算一遍能直接进 App 打开的目标(本机歌词缓存里存的链接、歌手的 MusicBrainz mbid、引擎
    /// 预取的平台主页,零网络)。统计区不在屏上时不算(见 chartAppLinksOnScreen);行没变、两份缓存版本都没变就不重算;
    /// 缓存还没加载好时这一轮什么都查不到,等缓存版本推进(refreshLocalCoversIfCacheChanged)再算。
    private func refreshChartAppLinks() {
        guard chartAppLinksOnScreen else { return }
        var rows: [String: ChartAppLinksResolver.Row] = [:]
        for (chartKey, entries) in charts {
            guard let kind = ChartKind(rawValue: String(chartKey.prefix { $0 != "|" })) else { continue }
            for e in entries {
                rows[Self.chartLocalCoverKey(kind: kind, artist: e.detail, name: e.name)] =
                    .init(kind: kind, artist: e.detail, name: e.name, variants: e.variants ?? [])
            }
        }
        for t in recent {
            let key = Self.chartLocalCoverKey(kind: .tracks, artist: t.artist, name: t.title)
            if rows[key] == nil { rows[key] = .init(kind: .tracks, artist: t.artist, name: t.title) }
        }
        if let live = liveLinksTrack {
            let key = Self.chartLocalCoverKey(kind: .tracks, artist: live.artist, name: live.title)
            if rows[key] == nil { rows[key] = .init(kind: .tracks, artist: live.artist, name: live.title) }
        }
        let keys = rows.keys.sorted().map { key in
            key + (rows[key]?.variants.map { "\u{1}" + $0.artist + "\u{2}" + $0.name }.joined() ?? "")
        }
        let cacheVersion = EnrichCacheReader.decodedContentVersion
        let pagesURL = LyrimusePaths.cacheFile(PlatformPagesCache.fileName)
        let pagesVersion = FileIO.modificationDate(pagesURL)
        if let last = chartAppLinksInputs, last.keys == keys, last.cacheVersion == cacheVersion,
           last.pagesVersion == pagesVersion, last.artistAliases == localAliasTables.artists { return }
        // 本机缓存还没解过(冷启动)时第一次查询在主线程同步整份解码:交给后台,解好再来
        if !EnrichCacheReader.hasDecodedEntries, awaitCoverLookups(.appLinks) { return }
        chartAppLinksInputs = (keys, cacheVersion, pagesVersion, localAliasTables.artists)
        let out = ChartAppLinksResolver.resolve(rows)
        if out != chartAppLinks { chartAppLinks = out }
    }

    /// 取一个时段的收听总次数(榜单卡底概况):`user.getrecenttracks` 带起止时间、只要 1 条,读 @attr.total。
    /// 窗口跟榜单同一组长度(ChartComparison.span),15 分钟内不重取;「全部」直接用 overview.total,不发请求。
    private func refreshPeriodListens(_ period: Period) {
        guard let span = ChartComparison.span(forPeriod: period.rawValue) else { return }
        let key = "listens|\(period.rawValue)"
        guard fresh(key) == false, let cred = credentials else { return }
        fetchedAt[key] = Date()
        // 核对的是账号代际,不是 baselineGen:后者每次刷新、翻页、feed 有新内容都会递增,这一行摘要一碰上就被作废,
        // 而 fetchedAt 已经占了 15 分钟,摘要就消失 15 分钟。这里要防的只是换账号时旧结果写进新账号。
        let epoch = accountEpoch
        Task {
            let now = Date()
            let json = await request(method: "user.getrecenttracks", cred: cred,
                                     extra: ["from": String(Int(now.addingTimeInterval(-span).timeIntervalSince1970)),
                                             "to": String(Int(now.timeIntervalSince1970)),
                                             "limit": "1"])
            guard epoch == accountEpoch else { return }
            guard let json, let s = dig(json, "recenttracks", "@attr", "total") as? String, let total = Int(s) else {
                fetchedAt[key] = nil
                return
            }
            if periodListens[period.rawValue] != total { periodListens[period.rawValue] = total }
            scheduleSnapshotSave()
        }
    }

    /// 「正在记录」那一行要复用的封面:列表里**这首歌 / 这张专辑**的历史行此刻正在显示的
    /// 那一张。跟 localCovers 一样不标 @Published —— 它永远跟着 recent /
    /// recentTrackCovers / recentAlbumCovers 这些 @Published 字段同批更新,那几个发出的
    /// objectWillChange 已经能让实时行重算 body、读到新值。
    ///
    /// 实时行的封面不能走另一条独立链路:直接拿本机播放器的位图
    /// (poller.artworkImage —— media-control 从 Apple Music 的 Now Playing 会话读到的
    /// 600×600 图)跟历史行的 coverURL(for:)(第一级是 Last.fm scrobble 自带的 174px 图)
    /// 互不知情地并存,会让同一首歌在同一张卡里显示两张不同的图——不只是清晰度差异,
    /// Apple 版与 Last.fm 版有时连色调都不同。
    private(set) var recentCoverByTrack: [String: URL] = [:]
    private(set) var recentCoverByAlbum: [String: URL] = [:]

    /// 同专辑共识封面:键按「合唱 credit 归到主歌手 + 专辑名」聚,值是这张
    /// 专辑在当前这一页里出现最多的那张 scrobble 自带图(至少两行一致才算)。见
    /// ArtistCredit.albumConsensusCovers 与 coverURL(for:) 里的用法。
    ///
    /// 跟 recentAlbumCovers 是两回事:那个是"这张专辑有没有一张能借用的图"(补给压根
    /// 没图的行),这个是"这张专辑的图应该长什么样"(纠正挂错图的行)。
    private var albumConsensusCovers: [String: URL] = [:]

    /// 重建 recentCoverByTrack / recentCoverByAlbum 两张索引(连同同专辑共识封面)。凡是会改变
    /// coverURL(for:) 结果的事情落地后都得调一次:换了一批行、getinfo 补回封面、本机缓存重算。
    ///
    /// 为什么建索引而不是让实时行现扫 recent:实时行是全 Section 里唯一订阅
    /// PlaybackCoordinator 的视图,它的 body 跟着播放状态高频重算(歌词推进、重锚都会发),
    /// 在里面线性扫 20 行、每行再做两次字符串归一是白烧 —— 跟 localCovers 同一个理由。
    private func rebuildRecentCoverIndex() {
        // 共识只看**行自带的图**:它要回答的问题是"Last.fm 给同一张专辑的各行挂了什么",
        // 掺进本机缓存/getinfo 的兜底图就变成拿两套来源互相投票,得不出干净结论。
        albumConsensusCovers = ArtistCredit.albumConsensusCovers(
            rows: recent.map { (artist: $0.artist, album: $0.album, image: $0.imageURL) })
        var byTrack: [String: URL] = [:]
        var byAlbum: [String: URL] = [:]
        for r in recent where !r.nowPlaying {
            guard let url = coverURL(for: r) else { continue }
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            if byTrack[key] == nil { byTrack[key] = url }
            // 同一张专辑取**最近的**那一行(recent 是倒序,首见即最新):整张专辑连播时,
            // 实时行跟着列表顶上那几行走。
            if let ak = Self.albumKey(artist: r.artist, album: r.album), byAlbum[ak] == nil {
                byAlbum[ak] = url
            }
        }
        recentCoverByTrack = byTrack
        recentCoverByAlbum = byAlbum
    }

    /// 「正在记录」这一行该用哪张封面。nil = 列表里没有可参照的行,由调用方回落到本机位图。
    ///
    /// 两级:先按歌手+歌名,再退到同一张专辑。第二级不是可有可无的兜底,而是常态 ——
    /// 本机播放器报的歌名跟 Last.fm 的规范名经常对不上(Last.fm 那边常多一截副题或括号注,
    /// 归一后仍然不等),第一级直接 miss;而两边的专辑名是一致的。
    func liveCoverURL(artist: String, title: String, album: String) -> URL? {
        if let url = recentCoverByTrack[Self.playCountKey(artist: artist, title: title)] { return url }
        if let ak = Self.albumKey(artist: artist, album: album) { return recentCoverByAlbum[ak] }
        return nil
    }

    /// 曲目在播放次数表里的键:大小写/首尾空白不算差异(跟红点的宽松比对同一套口径)。
    nonisolated static func playCountKey(artist: String, title: String) -> String {
        artist.trimmingCharacters(in: .whitespaces).lowercased()
            + "|" + title.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 给"第 N 次听"那一列的占位态用:区分"还没问出结果"(该显示"正在解析"占位)和
    /// "已经问过、确定没有"(该显示什么都不显示,不能让占位看起来像永远转不完)。
    func isPlayCountUnavailable(artist: String, title: String) -> Bool {
        playCountUnavailable.contains(Self.playCountKey(artist: artist, title: title))
    }

    /// 这个键现在能不能去问次数:不在"没有"名单里 → 能;在名单里但退避期已过(或老快照里
    /// 没有时间戳)→ 能,重探一次;否则不能。见 playCountUnavailableAt 的注释。
    private func playCountUnavailableDue(_ key: String, now: Date) -> Bool {
        guard playCountUnavailable.contains(key) else { return true }
        guard let at = playCountUnavailableAt[key] else { return true }
        return PlayCountUnavailableBackoff.isDue(markedAt: at, strikes: playCountUnavailableStrikes[key] ?? 1, now: now)
    }

    /// 记一次"那边没有":连续次数 +1、时刻刷新。
    private func markPlayCountUnavailable(_ key: String, at stamp: Date) {
        playCountUnavailable.insert(key)
        playCountUnavailableAt[key] = stamp
        playCountUnavailableStrikes[key] = (playCountUnavailableStrikes[key] ?? 0) + 1
    }

    /// 拿到真数了:整套解除。
    private func clearPlayCountUnavailable(_ key: String) {
        playCountUnavailable.remove(key)
        playCountUnavailableAt[key] = nil
        playCountUnavailableStrikes[key] = nil
    }

    private func applyRecent(_ rows: [RecentTrack]) {
        // Last.fm 侧漏进来的广告 nowplaying 行不展示。三个判据:歌手为空 / 标题是占位符「—」(真实
        // scrobble 必带歌手);以及**本机此刻正播着广告且同名** —— 广告可以带全 artist/title,只有本机
        // (AppleScript 权威判据,见 LocalPlaybackSource)知道它是广告。引擎侧不上报广告;这里是显示端
        // 兜底,已经到了 Last.fm 的广告 nowplaying 不原样端给用户。
        let localAdKey: String? = {
            let pc = PlaybackCoordinator.shared
            guard pc.isCurrentTrackAdBreak else { return nil }
            return Self.playCountKey(artist: pc.artist, title: pc.title)
        }()
        let rows = rows.filter { r in
            guard r.nowPlaying else { return true }
            if r.artist.isEmpty || r.title == "—" { return false }
            if let localAdKey, Self.playCountKey(artist: r.artist, title: r.title) == localAdKey {
                return false
            }
            return true
        }
        // 写法索引的常态收割:这批行是**真实出现过**的写法,顺手入索引(见 harvestTitleForm)
        for r in rows where !r.artist.isEmpty && !r.title.isEmpty {
            harvestTitleForm(artist: r.artist, title: r.title)
        }
        // 同一首歌在窗口里多出一次收听 → 它的总数已经变了,作废让它重取。四条判据:①②跟上一轮比、
        // ③只看当下这一页、④只看上次验证过去多久,理由分别见下。
        //
        // key → 任一行:作废孪生键要用行上的原始 歌手/歌名 生成变体(key 已折小写,
        // 但变体生成对大小写不敏感,folded 键一致即可)。
        var sample: [String: RecentTrack] = [:]
        for r in rows where !r.nowPlaying {
            let k = Self.playCountKey(artist: r.artist, title: r.title)
            if sample[k] == nil { sample[k] = r }
        }
        let newestNow = Self.newestPlayByKey(rows)
        var staleKeys = Set<String>()
        // 判据①②要跟**上一轮**比,只在还是同一页时成立(翻页那一下换的是完全不同的
        // 一批行,那个比较没有意义)。
        if lastAppliedRecentPage == recentPage {
            let before = countByKey(recent)
            // ① 页内出现次数变多。
            //
            // 只有这一条会漏掉一整类情况:countByKey 数的是**当前这一页里出现了几次**,
            // 而连着重播同一首歌时这一页很快被它占满 —— 新的挤进来、旧的挤出去,页内次数
            // **不再增长**,于是这个条件永远为假、缓存总数永久冻结,而真实次数一路往上爬。
            staleKeys.formUnion(countByKey(rows).compactMap { key, n in
                n > (before[key] ?? 0) ? key : nil
            })
            // ② 这首歌最新一条收听的时刻往前走了 = 多听了一次。这一条不会随页面被同一首歌
            // 占满而失效。两条并存:②要有 newestPlaySeen 基线才判得出,没基线的 key 仍按①走。
            for (key, newest) in newestNow {
                guard let seen = newestPlaySeen[key], newest > seen else { continue }
                staleKeys.insert(key)
            }
        }
        // ③ 页内自相矛盾。①②都依赖跨轮次的内存基线,而次数表是**持久化**的
        // —— App 重启、或统计页关着的那段时间之后基线被重设成「当下」,只要那首歌不再被播
        // 一次,盘上冻住的旧数字就永远不会被作废。这一条不跟历史比、无状态,重启后第一轮
        // 就生效,专门补这个稳态盲区。翻页时同样成立(它不依赖"上一轮是同一页")。
        staleKeys.formUnion(contradictedPlayCountKeys(rows, now: Date()))
        // ④ 距离上次验证太久。①②③全都可能被同时放过——一首很久没被主动
        // 播放/浏览到的老歌,这次只是随手又听一次重新出现在页面上,页内次数刚好没有超过
        // 冻住的旧缓存值,③的第一道闸直接判"没问题"。这一条不看页内次数,只问时间,补上
        // 这个盲区。见 playCountVerifiedAt 声明处。
        staleKeys.formUnion(staleByAgePlayCountKeys(rows, now: Date()))
        // 基线**无条件**记下 —— 它只是"我上次看到这个 key 的最新收听是什么时候",跟这一轮
        // 判不判作废无关。别挪进上面那个 if:重启后第一轮(lastAppliedRecentPage 还是 0)整段被
        // 跳过、连基线都没记上,要多等一轮才开始作废。
        // 取 max 而不是直接覆盖:翻到历史页时那一页的"最新"是很老的时刻,直接覆盖会把基线
        // **调低**,翻回第一页就凭空多判一次过期(无害,但白发一轮请求)。
        for (key, newest) in newestNow where (newestPlaySeen[key] ?? .distantPast) < newest {
            newestPlaySeen[key] = newest
        }
        for key in staleKeys {
            // 只标过期、不删值(见 stalePlayCountKeys):旧数字继续显示,重取回来再换。
            stalePlayCountKeys.insert(key)
            // 次数表里存的是写法孪生**合并后**的总数:这边多了一次,孪生行缓存的
            // 总数同样过期,一并标过期。变体生成落空时退化成等那行自己的 key 被标
            // —— 尽力而为,不影响正确性。
            if let r = sample[key] {
                for sib in playCountSiblings(artist: r.artist, title: r.title) {
                    stalePlayCountKeys.insert(Self.playCountKey(artist: sib.artist, title: sib.title))
                }
            }
        }
        lastAppliedRecentPage = recentPage
        recentUpdatedAt = Date()
        recent = rows
        // 本机封面兜底跟着这一批行重算一次。放在这里而不是视图里,理由见 localCovers。
        refreshLocalCovers()
        rebuildRecentCoverIndex()
        refreshChartAppLinks()
        let next = rows.first(where: \.nowPlaying)
        let nextKey = next.map { "\($0.artist)|\($0.title)" }
        let prevKey = apiNowPlaying.map { "\($0.artist)|\($0.title)" }
        if nextKey != prevKey {
            apiNowPlayingSince = next == nil ? nil : Date()
        }
        apiNowPlaying = next
        resolvePlayCounts(for: rows)
        // 第⑤级排在最后,内部靠 coverUnavailable 自己等前四级落定(见 resolveCatalogCovers)。
        resolveCatalogCovers(for: rows)
    }

    /// 每个 key 在这一批行里**最新**那条收听的时刻。给上面那条"多听了一次"的作废判据用 ——
    /// 它不像"页内出现次数"那样会随页面被同一首歌占满而饱和。
    ///
    /// 纯算术在 LyrimuseCore.PlayCountRecency(selftest 覆盖那一份),这里只负责把行映射成
    /// (key, date),顺手滤掉 nowPlaying 那条(还没落库,不在 userplaycount 里,实时行自己 +1)。
    nonisolated static func newestPlayByKey(_ rows: [RecentTrack]) -> [String: Date] {
        PlayCountRecency.newest(rows.filter { !$0.nowPlaying }.map {
            (key: playCountKey(artist: $0.artist, title: $0.title), date: $0.date)
        })
    }

    /// 上一次 applyRecent 时,每个 key 已知的最新收听时刻。只在内存里 —— 重启后第一次
    /// applyRecent 只是把基线记下来(不作废),之后新增的收听才触发。不持久化是刻意的:
    /// 持久化它意味着重启即判"全部过期",整页的行会一次性各打一个 getinfo 撞限速。
    ///
    /// 它只在内存、而 trackPlayCounts 是持久化的,这个错配留下一个**稳态**盲区:重启后
    /// 基线被重设成「当下」,那首歌不再被播一次的话,盘上冻住的旧数字永远等不到作废。判据③
    /// (contradictedPlayCountKeys)是专门补这个洞的,别把它当可有可无的加强项删掉。
    private var newestPlaySeen: [String: Date] = [:]

    /// 第⑤级封面兜底:给前四级全空的行去 Apple Music 目录查一张。
    ///
    /// 触发条件里的 `coverUnavailable.contains(key)` 是**时序闸**,不是可有可无的优化:
    /// 第③级(getinfo)是异步的,页面刚打开那一瞬间 recentTrackCovers / recentAlbumCovers
    /// 都还空着,这时判"四级全空"会把整页都算进来、白发一屏 iTunes 请求。等 getinfo 回来
    /// 并把这一行记进 coverUnavailable(= 那边确实没有)才动手,前四级就已经落定了。
    /// 代价是比 getinfo 晚一轮出图,换来的是不抢跑、不浪费额度。
    private func resolveCatalogCovers(for rows: [RecentTrack]) {
        let storefront = Locale.current.region?.identifier.lowercased() ?? "us"
        let now = Date()
        var seen = Set<String>()
        let all = rows.compactMap { r -> (key: String, artist: String, title: String, album: String?)? in
            guard !r.nowPlaying, !r.artist.isEmpty, !r.title.isEmpty else { return nil }
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            guard coverURL(for: r) == nil,          // 五级兜底(含这一级已有的)都没有
                  coverUnavailable.contains(key),   // getinfo 已经问过、那边确实没有
                  catalogCoverUnavailable.shouldAsk(key, now: now),   // 没判过目录里没有,或退避到期
                  !catalogCoversInFlight.contains(key),
                  seen.insert(key).inserted
            else { return nil }
            return (key, r.artist, r.title, r.album)
        }
        // 收成 Array 再截:下面的 addNext 按 0 起的下标取,ArraySlice 的下标随起点走 ——
        // 这里的 prefix 恰好从头开始所以等价,但别把这个巧合留给下一次改动。
        let targets = Array(all.prefix(Self.catalogCoverBatch))
        guard !targets.isEmpty else { return }
        targets.forEach { catalogCoversInFlight.insert($0.key) }
        Task {
            defer { targets.forEach { catalogCoversInFlight.remove($0.key) } }
            var found: [String: URL] = [:]
            var missed = Set<String>()
            // 并发 2:比 getinfo 那边(4)更保守 —— iTunes Search 的限流比 Last.fm 紧,
            // 而这是最后一级兜底,慢一点没有代价。
            await withTaskGroup(of: (String, MusicCatalogSearch.ArtworkLookup).self) { group in
                var index = 0
                func addNext() {
                    guard index < targets.count else { return }
                    let item = targets[index]
                    index += 1
                    group.addTask {
                        let outcome = await MusicCatalogSearch.resolveArtwork(
                            title: item.title, artist: item.artist, album: item.album,
                            storefront: storefront)
                        return (item.key, outcome)
                    }
                }
                for _ in 0..<min(2, targets.count) { addNext() }
                for await (key, outcome) in group {
                    switch outcome {
                    case .found(let hit):
                        found[key] = hit.url
                        logger.notice("catalog cover: \(hit.confidence.rawValue, privacy: .public) for \(key, privacy: .public)")
                    case .noMatch:
                        // 成功返回但挑不出能对上的条目 = 那边确实没有这一首,别每轮重问。
                        missed.insert(key)
                    case .unreached:
                        // 超时 / 限流 / 退避中:没问成,下一轮再试。
                        break
                    }
                    addNext()
                }
            }
            if !found.isEmpty {
                catalogCovers.merge(found) { _, new in new }
                // 实时行复用的那两张索引由 coverURL(for:) 派生,这一级填了要跟着重建
                rebuildRecentCoverIndex()
                scheduleSnapshotSave()
            }
            let markedAt = Date()
            for k in missed { catalogCoverUnavailable.mark(k, at: markedAt) }
            for k in found.keys { catalogCoverUnavailable.clear(k) }
            if !found.isEmpty || !missed.isEmpty { scheduleRecentPageCacheSave() }
        }
    }

    /// 每个 key 上一次真的问过 Last.fm 要次数的时刻。给判据③做节流。
    ///
    /// **刻意不持久化**,跟 newestPlaySeen 相反的理由:这里要的就是"重启后为空",
    /// 好让盘上那个可能已经冻住的旧数字在第一轮就被质疑一次。持久化它等于把盲区又焊回去。
    private var playCountFetchedAt: [String: Date] = [:]

    /// 每个 key 上一次真的验证过 Last.fm 次数的时刻。给判据④(见 PlayCountRecency.stale)
    /// 用,**必须持久化**——跟上面 playCountFetchedAt 正好相反的取舍。
    ///
    /// 判据①②③依赖"页内出现次数"这个信号,对一类歌有盲区:好久没被主动播放、这次只是
    /// 随手又听一次的老歌,重新出现在最近记录页面时 `onPage` 往往等于缓存里冻结的旧值,
    /// `onPage > cachedTotal`(判据③ `contradicted` 的第一道闸)不成立,判据③直接判
    /// "没问题",不会走到"上次验证是多久以前"这一步——缓存就此在某个历史时刻永久冻结。
    /// 这不是罕见边界情况:任何符合这个形状的老歌都会踩中。
    ///
    /// 判据④不依赖"页内次数"这个脆弱信号,只问"距离上次真验证过去了多久"——超过
    /// `playCountStaleAfter` 就无条件重新拉取,不管页内出没出现矛盾。这条判据**必须**记住
    /// "上次验证是什么时候"跨越 App 重启依然成立,否则每次冷启动它都会把所有 key 判成
    /// "从没验证过"、无条件全部重查一轮,白白烧掉 Last.fm 的限速额度——跟 playCountFetchedAt
    /// 刻意不持久化的理由正好相反,这里持久化才是对的。
    private var playCountVerifiedAt: [String: Date] = [:]

    /// 判据④的过期阈值。不能太短(会造成不必要的重复查询,浪费限速额度);不能太长(老歌的
    /// 次数会长期显示不准)。这条判据的触发频率天然受"这首歌有没有
    /// 重新出现在最近记录窗口里"这个前提约束(不是定时器主动扫全库),24 小时足够让"任何
    /// 重新被听到/翻到的曲目"在合理时间内被刷新一次,同时不会对同一首歌一天内查两次。
    private static let playCountStaleAfter: TimeInterval = 24 * 60 * 60

    /// 判据③命中后的重查节流。Last.fm 的 userplaycount 本身滞后几分钟(见
    /// playCountZeroGraceSecs),刚 scrobble 完重取回来还是同一个数、下一轮又矛盾 ——
    /// 不节流就是每轮刷新(baselineTTL 110s)都白发一个请求、永不收敛。
    private static let playCountContradictionRecheckSecs: TimeInterval = 5 * 60

    /// 判据③:这一页自己就能证伪缓存的那些 key。推导见 PlayCountRecency.contradicted。
    ///
    /// 按**折叠族**数页内收听数,不按 playCountKey 数 —— trackPlayCounts 存的是整族合并
    /// 总数,LastfmStatsSection.recentRuns 的减法也按族数,三处必须同一把尺子。
    private func contradictedPlayCountKeys(_ rows: [RecentTrack], now: Date) -> Set<String> {
        var onPage: [String: Int] = [:]
        for r in rows where !r.nowPlaying {
            onPage[PlayCountFold.familyKey(artist: r.artist, title: r.title), default: 0] += 1
        }
        var out = Set<String>()
        for r in rows where !r.nowPlaying {
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            guard let cached = trackPlayCounts[key], !out.contains(key) else { continue }
            let family = PlayCountFold.familyKey(artist: r.artist, title: r.title)
            guard PlayCountRecency.contradicted(
                    onPage: onPage[family] ?? 0, cachedTotal: cached,
                    lastFetched: playCountFetchedAt[key], now: now,
                    recheckAfter: Self.playCountContradictionRecheckSecs)
            else { continue }
            out.insert(key)
        }
        return out
    }

    /// 判据④:这一页里,距离上次真验证过太久的 key——不管页内次数对不对得上,时间到了
    /// 就该重新问一次。补的是判据③(上面 `contradictedPlayCountKeys`)的盲点,见
    /// `playCountVerifiedAt` 声明处。
    private func staleByAgePlayCountKeys(_ rows: [RecentTrack], now: Date) -> Set<String> {
        var out = Set<String>()
        for r in rows where !r.nowPlaying {
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            // trackPlayCounts[key] == nil 说明这个 key 本来就等着 resolvePlayCounts 去补,
            // 不需要这条判据再标记一遍。
            guard trackPlayCounts[key] != nil else { continue }
            if PlayCountRecency.stale(lastFetched: playCountVerifiedAt[key], now: now,
                                       maxAge: Self.playCountStaleAfter) {
                out.insert(key)
            }
        }
        return out
    }

    /// 拿来算「第几次听」的总数(`trackPlayCounts` 里这一格)。已知它少算了、重取还会来时给 nil,行上显示 `···`
    /// 等重取回来,不先显示一个偏小的数再跳。判据在 `PlayCountRecency.withholdsTotal`,见 12 章决策 106。
    func ordinalPlayCountTotal(artist: String, title: String) -> Int? {
        let key = Self.playCountKey(artist: artist, title: title)
        guard let total = trackPlayCounts[key] else { return nil }
        let pending = !playCountRefetchUnanswered.contains(key) && !playCountUnavailable.contains(key)
        return PlayCountRecency.withholdsTotal(markedStale: stalePlayCountKeys.contains(key), refetchPending: pending,
                                               lastVerified: playCountVerifiedAt[key], newestPlay: newestPlaySeen[key])
            ? nil : total
    }

    private func countByKey(_ rows: [RecentTrack]) -> [String: Int] {
        var out: [String: Int] = [:]
        for r in rows where !r.nowPlaying {
            out[Self.playCountKey(artist: r.artist, title: r.title), default: 0] += 1
        }
        return out
    }

    /// 给最近记录里还没有次数的曲目补 userplaycount。一首一个 track.getinfo(Last.fm 没有
    /// 批量接口),故并发压到 4 —— 预取前 10 页时这是一两百个请求,放开跑会撞限速(约 5 req/s),
    /// 而这些数字是锦上添花,不值得为它把整页的额度吃掉。失败静默:那一行不显示次数即可。
    ///
    /// - Parameter priority: 默认 `.interactive`——正常路径是 `applyRecent` 给当前正在看
    ///   的这一页补数据。`prefetchRecentPagesIfNeeded` 会显式传 `.background`,给还没人看的
    ///   预取页提前把这一批请求排上,不跟前台交互抢限速队列的优先位置。
    private func resolvePlayCounts(for rows: [RecentTrack], priority: LastfmRateLimiter.Priority = .interactive) {
        guard let cred = credentials else { return }
        // 下面判「封面还缺」要看本机封面兜底:面板都不在屏上时它没跟着缓存重算(见 refreshLocalCoversIfCacheChanged),
        // 先补齐,免得本机给得出封面的行也去发 getinfo。行和缓存都没变时只是一次比较。本机缓存还没备好(冷启动)就等
        // 备好再判,备好时按原样重发。
        guard refreshLocalCovers() else {
            playCountsAwaitingCoverLookups.append((rows, priority))
            return
        }
        var seen = Set<String>()
        let now = Date()
        let missing = rows.compactMap { r -> (key: String, artist: String, title: String,
                                              album: String?, wantsCount: Bool,
                                              zeroIsFinal: Bool, wantsCover: Bool)? in
            let key = Self.playCountKey(artist: r.artist, title: r.title)
            // 次数还缺、或已知过期(旧值仍在显示,见 stalePlayCountKeys),且没被判定为"那边没有"
            // —— 或虽判过"没有"但退避期已到、该重探了(playCountUnavailableDue)
            let needsCount = (trackPlayCounts[key] == nil || stalePlayCountKeys.contains(key))
                && playCountUnavailableDue(key, now: now)
            // 封面还缺:任何一级兜底(自带图 / 本机缓存 / getinfo / 同专辑兄弟 / Apple 目录)有值就不必为
            // 封面发请求,否则封面明明已经显示出来了还在每轮重查、白烧 Last.fm 的限速额度。
            let hasCover = r.imageURL != nil || localCovers[key] != nil || recentTrackCovers[key] != nil
                || catalogCovers[key] != nil
                || Self.albumKey(artist: r.artist, album: r.album).map { recentAlbumCovers[$0] != nil } ?? false
            // 判过「那边没有」的等退避到期再问(CoverUnavailableLedger)。
            let needsCover = !hasCover && coverUnavailable.shouldAsk(key, now: now)
            guard needsCount || needsCover, !playCountsInFlight.contains(key),
                  seen.insert(key).inserted, !r.artist.isEmpty, !r.title.isEmpty else { return nil }
            // 这一行是不是"够老":刚 scrobble 完的行拿到 0 不能当真(见 playCountUnavailable
            // 的注释)。nowPlaying 行没有时间戳,按最新处理。
            let age = r.date.map { now.timeIntervalSince($0) } ?? 0
            return (key, r.artist, r.title, r.album, needsCount,
                    age >= Self.playCountZeroGraceSecs, needsCover)
        }
        guard !missing.isEmpty else { return }
        missing.forEach { playCountsInFlight.insert($0.key) }
        let epoch = accountEpoch
        Task {
            defer { missing.forEach { playCountsInFlight.remove($0.key) } }
            var index = 0
            // 元组多带三项:artist(专辑键要用)、ok(请求本身成不成功 —— 只有成功返回
            // 才能断言"那边没有这一项",超时/限流不能记进 unavailable)和 wantsCount
            // (这一趟是不是为了取次数 —— 只为补封面的重查**不许**碰次数表,否则会拿
            // 本尊单账的数把已缓存的繁简合并总数冲掉)
            await withTaskGroup(of: (String, String, String?, Bool, Int?, URL?, Bool, Bool).self) { group in
                let maxConcurrent = 4
                func addNext() {
                    guard index < missing.count else { return }
                    let item = missing[index]
                    index += 1
                    group.addTask { [weak self] in
                        guard let self else {
                            return (item.key, item.artist, item.album, false, nil, nil,
                                    item.wantsCount, item.zeroIsFinal)
                        }
                        let res = await self.requestTrackInfo(cred: cred,
                                                              extra: ["artist": item.artist, "track": item.title,
                                                                      "autocorrect": "1", "username": cred.user],
                                                              priority: priority)
                        guard let json = res.json else {
                            // track.getinfo 查无此条,scrobble 却可能在:只有你一个人听过的新条目,
                            // Last.fm 常常不给它建 track 索引(几小时后仍 "Track not found"),
                            // 但你的收听记录里有。改问 user.getTrackScrobbles —— 按精确写法匹配你的
                            // scrobble 记录,@attr.total 就是这一写法的次数。只问本尊、不加孪生:
                            // 这个接口不 autocorrect,孪生写法各自的次数没法按规范身份去重,
                            // 加起来可能把同一批记录数两遍。
                            if res.notFound, item.wantsCount,
                               let page = await self.fetchTrackScrobbles(artist: item.artist, title: item.title,
                                                                         page: 1, limit: 1, priority: priority),
                               page.total > 0 {
                                return (item.key, item.artist, item.album, true, page.total, nil,
                                        item.wantsCount, item.zeroIsFinal)
                            }
                            // Last.fm 明确说"没有这个实体"(error 6):ok=true,让下面按 unavailable
                            // 记账,别每轮重问(见 requestDetailed 注释)。次数显式传 0 而不是 nil ——
                            // "压根没这个实体"跟"0 次"是同一个答案,而 nil 在 PlayCountOutcome 里
                            // 专门表示"这次没答上来"(见那个文件的头注)。
                            // 其它失败(超时/限流)照旧 ok=false,留给下次重试。
                            return (item.key, item.artist, item.album, res.notFound,
                                    res.notFound ? 0 : nil, nil,
                                    item.wantsCount, item.zeroIsFinal)
                        }
                        let parsed = await MainActor.run { () -> (Int?, URL?, String?) in
                            // nil 在这里的意思是「响应**没带** userplaycount 这个字段」,
                            // 跟"那边回答 0 次"是两件事 —— 别在下游把它们折成一件(见 PlayCountOutcome)。
                            let n = (self.dig(json, "track", "userplaycount") as? String).flatMap { Int($0) }
                            // 规范身份(纠正后的 歌手|歌名),给下面的孪生查询做同实体比对
                            var identity: String?
                            if let name = self.dig(json, "track", "name") as? String,
                               let art = self.dig(json, "track", "artist", "name") as? String {
                                identity = Self.playCountKey(artist: art, title: name)
                            }
                            // 封面从纠正后的规范专辑实体上取 —— scrobble 自带的那张多半是占位星星。
                            return (n, self.imageURL(self.dig(json, "track", "album", "image")), identity)
                        }
                        // 写法孪生实体(括号风格/去副题/繁简,见 PlayCountVariants 注释)在 Last.fm
                        // 各记各的账(半角括号、全角括号、只有正题的各一本)。逐个问、按规范身份去重后
                        // 求和,表里存**合并后的总数**,孪生行显示同一个数。孪生查询不另设缓存:总数随
                        // trackPlayCounts/快照一起缓存,失败退化成少算那一本。身份去重防两类翻倍:
                        // 孪生写法不存在时 autocorrect 折回本尊,以及两个变体折到同一个第三实体。
                        var count = parsed.0
                        if item.wantsCount {
                            var identities = Set<String>()
                            if let id = parsed.2 { identities.insert(id) }
                            for sib in await self.playCountSiblings(artist: item.artist, title: item.title) {
                                let twin = await self.userPlayCount(artist: sib.artist, title: sib.title,
                                                                    cred: cred, priority: priority)
                                guard let tc = twin.count, let tid = twin.identity,
                                      identities.insert(tid).inserted else { continue }
                                // 本尊那次**没带 userplaycount**(count == nil)时,孪生报回来的
                                // 0 不许替它凑出一个 0 —— 那会让下面的三态判据把"这次没答上来"
                                // 误判成"那边确实没有"。孪生报正数则照收:那是真问到了一本账。
                                if count == nil && tc == 0 { continue }
                                count = (count ?? 0) + tc
                            }
                        }
                        // 这一首在这个歌手名下没有专辑图 —— 换成 Last.fm 认的规范歌手名再试
                        // 一次。写成 if 而不是 ??:后者的右侧是 autoclosure,不能 await。
                        var cover = parsed.1
                        if cover == nil {
                            cover = await self.coverByCorrectedArtist(
                                artist: item.artist, title: item.title, cred: cred, priority: priority)
                        }
                        return (item.key, item.artist, item.album, true, count, cover,
                                item.wantsCount, item.zeroIsFinal)
                    }
                }
                // 结果先攒在本地,循环结束再一次性合并写回:@Published 字典每写一次就发一次
                // objectWillChange,而这些结果按网络节奏跨秒到达、SwiftUI 合并不了,逐条写
                // 就是二十次整段重渲染。
                var counts: [String: Int] = [:]
                var covers: [String: URL] = [:]
                var albumCovers: [String: URL] = [:]
                var noCount = Set<String>()
                var noCover = Set<String>()
                var countFetched = Set<String>()
                for _ in 0..<min(maxConcurrent, missing.count) { addNext() }
                for await (key, artist, album, ok, n, cover, wantsCount, zeroIsFinal) in group {
                    // wantsCount 守卫:只为补封面的那趟不碰次数表,理由见上面元组注释。
                    if wantsCount {
                        // 判据③的节流基准:记的是"为它问过一次次数",不是"问到了" ——
                        // 只有请求真的成功返回才算(超时/限流不该顶着节流让下一轮不敢重试)。
                        if ok { countFetched.insert(key) }
                        // 三态判据在 Core(PlayCountOutcome):「那边回答 0」和「响应没带这个字段」
                        // 必须分开,后者不能写成定论。
                        switch PlayCountOutcome.classify(requestSucceeded: ok, reportedCount: n,
                                                         rowIsOldEnough: zeroIsFinal) {
                        case .counted(let resolved):
                            counts[key] = resolved
                        case .definitivelyNone:
                            // 只有**够老**的行拿到 0 才算定论。刚 scrobble 完的 0 是
                            // Last.fm 还没并账,记进去就永久放弃了(见 playCountUnavailable)。
                            noCount.insert(key)
                        case .unanswered:
                            // 请求失败,或成功但没带 userplaycount —— 什么都不记,下一轮重问。
                            break
                        }
                    }
                    if let cover {
                        covers[key] = cover
                        // 同一张专辑的其它行(包括 getinfo 压根没返回专辑的那些)共用它
                        if let ak = Self.albumKey(artist: artist, album: album) { albumCovers[ak] = cover }
                    } else if ok {
                        noCover.insert(key)
                    }
                    addNext()
                }
                // 换过账号:这批是上一个账号的次数 / 封面,一个都不写。
                guard epoch == accountEpoch else { return }
                // 观测用:这一批一共问了多少首、拿到几个次数和封面(排查预取有没有真的在解析)。
                // 没解析出来的那几首把键名一起打出来,不然只有计数、对不上是哪一首;封顶 6 个,免得刷屏。
                // 次数、封面各数各的分母:只为补封面的那几行不问次数,别算进次数的分母。
                let wantedCounts = missing.filter(\.wantsCount)
                let wantedCovers = missing.filter(\.wantsCover)
                let unresolved = wantedCounts.filter { counts[$0.key] == nil }.map(\.key)
                let unresolvedNote = unresolved.isEmpty ? "" :
                    " (unresolved: \(unresolved.prefix(6).joined(separator: ", "))\(unresolved.count > 6 ? ", …" : ""))"
                let coversFound = wantedCovers.filter { covers[$0.key] != nil }.count
                logger.notice("resolvePlayCounts: resolved \(counts.count, privacy: .public)/\(wantedCounts.count, privacy: .public) counts, \(coversFound, privacy: .public)/\(wantedCovers.count, privacy: .public) covers\(unresolvedNote, privacy: .public)")
                // 没答上来的键「第几次听」退回旧值(见 ordinalPlayCountTotal);这一步不发布,补发一次让扣下的行回来。
                let unansweredKeys = Set(unresolved).subtracting(noCount)
                playCountRefetchUnanswered.subtract(counts.keys)
                playCountRefetchUnanswered.subtract(noCount)
                if !unansweredKeys.isSubset(of: playCountRefetchUnanswered) {
                    playCountRefetchUnanswered.formUnion(unansweredKeys)
                    if counts.isEmpty && noCount.isEmpty { objectWillChange.send() }
                }
                if !counts.isEmpty {
                    trackPlayCounts.merge(counts) { _, new in new }
                    // 取到新值 = 不再过期(见 stalePlayCountKeys)。
                    stalePlayCountKeys.subtract(counts.keys)
                    // 退避重探拿到正数:之前那个"没有"作废,整套清掉(见 playCountUnavailableAt)。
                    for k in counts.keys { clearPlayCountUnavailable(k) }
                    reconcileNowPlayingCount(with: counts)
                }
                if !covers.isEmpty { recentTrackCovers.merge(covers) { _, new in new } }
                if !albumCovers.isEmpty { recentAlbumCovers.merge(albumCovers) { _, new in new } }
                // "没有"带时间戳记账(第 1 次 1 小时后重探、再 6 小时、再 24 小时封顶),
                // 不是永久结论 —— 见 playCountUnavailableAt 的注释。
                let markedAt = Date()
                for k in noCount { markPlayCountUnavailable(k, at: markedAt) }
                // "那边确实没有"也是一个定论,同样解除过期标记,免得每轮重问;此时若还挂着
                // 一个过期旧值(用户删过 scrobble 之类),要一并撤掉——"没有"就不该再显示数字。
                stalePlayCountKeys.subtract(noCount)
                for k in noCount { trackPlayCounts[k] = nil }
                for k in noCover { coverUnavailable.mark(k, at: markedAt) }
                for k in covers.keys { coverUnavailable.clear(k) }
                // 新学到的次数/"确认没有"结论跟着落一次盘(recentPageCache 那份快照,
                // 内部按当前 10 页的曲目范围裁剪),不然只留在这次进程的内存里,下次
                // 重开 App 又要把这些已经问过的曲目重新问一遍。"新抓到一页原始行"的路径(goToPage 等)
                // 另有落盘,这里管的是"次数变了、但原始行没变"的这条路径。
                // 封面结论(拿到的图、「没有」)同样随这份快照落盘,见 RecentPageCacheSnapshot。
                if !counts.isEmpty || !noCount.isEmpty || !covers.isEmpty || !albumCovers.isEmpty || !noCover.isEmpty {
                    scheduleRecentPageCacheSave()
                }
                if !countFetched.isEmpty {
                    let stamp = Date()
                    for key in countFetched {
                        playCountFetchedAt[key] = stamp
                        // 判据④用,持久化——见 playCountVerifiedAt 声明处注释。
                        playCountVerifiedAt[key] = stamp
                    }
                }
                // coverUnavailable 刚更新 = 第⑤级的时序闸刚放行,立刻给它一次机会。
                // 不在这里调的话要等下一轮 applyRecent(110s),首次出图白等两分钟。
                // resolveCatalogCovers 自带 inFlight/unavailable 守卫,重复调用无害。
                if !noCover.isEmpty { resolveCatalogCovers(for: rows) }
                // 有行刚补上封面 → 实时行复用的那两张索引跟着作废重建
                if !covers.isEmpty || !albumCovers.isEmpty { rebuildRecentCoverIndex() }
            }
            scheduleSnapshotSave()
        }
    }

    // MARK: - 歌手名纠正(封面的最后一招)

    /// 歌手名 → Last.fm 认的规范名。"" = 问过了,那边没有可纠正的(或者请求失败)。
    private var artistCorrections: [String: String] = [:]
    /// 同一个歌手正在飞的那次 getcorrection。最近记录一页里同一位歌手往往连着好几首,
    /// 不去重的话它们会各发一次一模一样的请求。
    private var artistCorrectionTasks: [String: Task<String, Never>] = [:]

    /// getinfo 给不出专辑图时的最后一招:把歌手名换成 Last.fm 认的规范名,再查一遍。
    ///
    /// 为什么 autocorrect=1 不够:autocorrect 只在"这个 track 实体不存在"时才改写查询,而记在
    /// 歌手英文名下的那一本在 Last.fm 上**确实是一个存在的实体**,只是没有专辑图 —— autocorrect
    /// 原样放行,回来一个 album 为 null 的结果,前几级兜底全部落空,那一行就是灰块。换成规范名
    /// 再查同一首歌就有图,而 artist.getcorrection 正是 Last.fm 官方给这件事的接口。
    ///
    /// 只取封面,**不取** userplaycount:两个实体的次数是分开记的,拿纠正后的数字覆盖会把
    /// 「第 N 次听」显示错。
    private func coverByCorrectedArtist(artist: String, title: String,
                                        cred: (user: String, key: String),
                                        priority: LastfmRateLimiter.Priority = .interactive) async -> URL? {
        let corrected = await correctedArtistName(artist, cred: cred, priority: priority)
        guard !corrected.isEmpty, corrected != artist else { return nil }
        guard let json = await requestTrackInfo(cred: cred,
                                                extra: ["artist": corrected, "track": title,
                                                        "autocorrect": "1"],
                                                priority: priority).json
        else { return nil }
        return imageURL(dig(json, "track", "album", "image"))
    }

    private func correctedArtistName(_ artist: String,
                                     cred: (user: String, key: String),
                                     priority: LastfmRateLimiter.Priority = .interactive) async -> String {
        if let cached = artistCorrections[artist] { return cached }
        if let running = artistCorrectionTasks[artist] { return await running.value }
        let task = Task { [weak self] () -> String in
            guard let self else { return "" }
            let json = await self.request(method: "artist.getcorrection", cred: cred,
                                          extra: ["artist": artist], priority: priority)
            guard let json else { return "" }
            return self.dig(json, "corrections", "correction", "artist", "name") as? String ?? ""
        }
        artistCorrectionTasks[artist] = task
        let name = await task.value
        // 请求失败也记空:失败就当"没有别名可试",不为一张锦上添花的封面反复重试。
        artistCorrections[artist] = name
        artistCorrectionTasks[artist] = nil
        return name
    }

    /// Last.fm 的 nowplaying 条目在播放停止后**不会**立刻消失(服务端按自己的节奏过期,
    /// 常能残留好几分钟)。拿它当"正在记录"显示就必须自己设一个上限,否则手机早停了、
    /// 这边还红着说正在记录。以"我们第一次看到这首"为起点计时:对开页面前就开始放的
    /// 那首,这个起点偏晚,但它要的只是一个"别一直挂着"的封顶,不是精确播放时长。
    static let apiNowPlayingMaxAge: TimeInterval = 15 * 60

    /// 「那年今日」取当天记录的分页参数。200 是 Last.fm recenttracks 单页上限;
    /// 3 页 = 600 次播放,比任何一天的真实收听量都宽裕。
    private let onThisDayPageSize = 200
    private let onThisDayMaxPages = 3
    var apiNowPlayingIsFresh: Bool {
        guard apiNowPlaying != nil, let since = apiNowPlayingSince else { return false }
        return Date().timeIntervalSince(since) < Self.apiNowPlayingMaxAge
    }

    /// 翻到第 page 页(1 起)。页码在成功后才算数:失败回滚,不让翻页控件停在一个
    /// 内容根本没换过的页码上。
    ///
    /// 命中 recentPageCache 时**同步**完成,不经过 Task、不设 recentPaging——翻回刚看过
    /// 的页、或者翻到已经被 prefetchRecentPagesIfNeeded 预取好的前几页,都不该有转圈这
    /// 一拍。仍然整段调用 applyRecent:它内部的 resolvePlayCounts/
    /// resolveCatalogCovers 会先查"这一行是不是已经有次数/封面"才发请求,缓存页的行
    /// 本来就是已经处理过的,这两个函数在这里大多数时候是空转,不会因为"调用了
    /// applyRecent"就多打一轮网络请求——用同一条代码路径远比另写一套"缓存专用精简版"
    /// 更不容易漏同步状态(lastAppliedRecentPage/本机封面索引等)。
    ///
    /// 没有 feed 时走 stale-while-revalidate:缓存命中但已经过了新鲜度窗口(包括"App 刚启动、
    /// 磁盘上加载来的缓存,本次运行还一次都没验证过"这种情况——fetchedAt 不持久化,
    /// 见 loadRecentPageCache 的注释)时,**先原样展示缓存**,再在背后悄悄发一次真实
    /// 请求刷新——用户看到的永远是"立刻有内容",不会看到转圈。跟 StatsSnapshot 冷启动
    /// "先端上桌、刷新照常在后台跑"是同一个思路。feed 活着时第 2 页起按绝对位置拼、不背后重拉,见下面①。
    func goToPage(_ page: Int) {
        let target = max(1, min(page, max(recentTotalPages, 1)))
        guard target != recentPage, !recentPaging else { return }
        if !recentPageCacheLoaded { loadRecentPageCache() }
        // ① feed 活着:第 1 页就是 feed 给的(ingestFeed 每次都重写、含 now-playing 行);第 2 页起
        //   用已知行按绝对位置拼——拼齐即精确,直接显示、**不背后重拉**:重拉期间进来的新 scrobble
        //   会把页边界整体下移,重拉回来的"现在的第 N 页"跟端上桌的那版对不上,屏上过一会就突然
        //   换一批。拼不齐就走下面的网络路径:旧行留在屏上 + 翻页条转圈,加载是明确的、不是偷换。
        if let feed = lastFeed, feed.isFresh() {
            var exact = target == 1 ? recentPageCache[1] : composeExactPage(target)
            if target >= 2, exact != nil, let np = recentPageCache[1]?.first(where: \.nowPlaying) {
                // Last.fm 的每一页响应都带着 now-playing 那一行,网络路径落地时 applyRecent 靠它
                // 维持 apiNowPlaying;拼出来的页也补上,免得翻到历史页那一刻红点状态被清空。
                // 界面的历史列表本来就滤掉 date == nil 的行,不会显示出来。
                exact?.insert(np, at: 0)
            }
            if let exact {
                // 拼出来的页不写回成「抓取态」缓存:它完全由已有来源推出来,写回去再盖上现在的总数和新鲜戳,
                // 一次推错(记录插进了中间)就会被当成独立抓来的真值、之后一直自洽地错下去。
                recentPage = target
                applyRecent(exact)
                prefetchNeighborPage(after: target)
                fillPrecedingRecentGaps()
                return
            }
        } else if let cached = recentPageCache[target] {
            // ② 没有 feed(引擎不在):先端上缓存,过了新鲜期背后重拉。
            recentPage = target
            applyRecent(cached)
            if !fresh(Self.recentPageCacheKey(target), ttl: Self.recentPageCacheTTL) {
                revalidateRecentPage(target)
            }
            prefetchNeighborPage(after: target)
            return
        }
        let prev = recentPage
        recentPage = target
        recentPaging = true
        baselineGen += 1
        let gen = baselineGen
        Task {
            defer { recentPaging = false }
            guard let cred = credentials,
                  let json = await request(method: "user.getrecenttracks", cred: cred,
                                           extra: ["limit": String(Self.recentPageSize),
                                                   "page": String(target)])
            else {
                if gen == baselineGen { recentPage = prev }
                return
            }
            guard gen == baselineGen else { return }
            let rows = parseRecent(json)
            applyRecent(rows)
            applyRecentPaging(json)
            storeFetchedPage(target, rows: rows, json: json)
            scheduleSnapshotSave()
            scheduleRecentPageCacheSave()
            fetchedAt["baseline"] = Date() // 刚拉过,定时器下一拍不用再拉一遍
            prefetchNeighborPage(after: target) // 顺翻下一页零等待
            fillPrecedingRecentGaps()
        }
    }

    /// goToPage 缓存命中但已过期时的背后静默刷新。不设 recentPaging(不转圈,用户已经
    /// 看到缓存内容了),只在完成时**仍然停在这一页**才把新数据摆上去——用户可能这几百
    /// 毫秒里已经翻到别的页,那样就只更新缓存,不打扰当前显示(靠 baselineGen 判断,
    /// 跟 goToPage 主路径同一套"发起之后来一代新的就整批作废"的规矩)。
    private func revalidateRecentPage(_ target: Int) {
        guard let cred = credentials else { return }
        baselineGen += 1
        let gen = baselineGen
        let epoch = accountEpoch
        Task {
            guard let json = await request(method: "user.getrecenttracks", cred: cred,
                                           extra: ["limit": String(Self.recentPageSize),
                                                   "page": String(target)])
            else { return }
            guard epoch == accountEpoch else { return }
            let rows = parseRecent(json)
            storeFetchedPage(target, rows: rows, json: json)
            scheduleRecentPageCacheSave()
            guard gen == baselineGen, recentPage == target else { return }
            applyRecent(rows)
            applyRecentPaging(json)
            scheduleSnapshotSave()
        }
    }

    private static func recentPageCacheKey(_ page: Int) -> String { "recent-page-\(page)" }

    /// 从响应的 @attr 里取总页数。缺字段就保持原值,不把它当 1(那会让翻页按钮消失)。
    private func applyRecentPaging(_ json: [String: Any]) {
        if let s = dig(json, "recenttracks", "@attr", "totalPages") as? String, let n = Int(s), n > 0 {
            recentTotalPages = n
        }
    }

    func refreshChart(kind: ChartKind, period: Period) {
        // 只读请求歇着(要 Pro):不起引擎进程、不发请求、不记失败,读通后榜单卡露面时照常取。
        guard !readsPaused else { return }
        let key = "\(kind.rawValue)|\(period.rawValue)"
        refreshPeriodListens(period)
        // 切到一档还新鲜的歌手榜也要补头像:合并榜一次拉回四档,当时只补了正在看的那一档,
        // 这里不补的话,只在别的时段出现过的名字要等到榜单过期重拉、而且恰好正看着它才有头像。
        if kind == .artists, let entries = charts[key] {
            resolveAvatars(names: entries.prefix(ChartVisibleRows.initial).map(\.name))
        }
        guard fresh(key) == false else { return }
        guard let cred = credentials else { return }
        fetchedAt[key] = Date()
        // 歌手榜不直连 API:Last.fm 的原始记录会把同一个真人拆成多条(中英文艺名
        // "Dean Ting"/"丁世光"、繁简"周杰倫"/"周杰伦"、合唱 credit "Prince & The
        // Revolution"),走引擎的 top-artists 子命令拿**合并后**的榜 —— 那边复用
        // 网页版 Top 歌手已经在用的并查集(名字键+mbid,见 topartists.go),不在 Swift
        // 里重抄繁简表/别名表。专辑/歌曲榜照旧直连,同一张专辑 / 同一首歌的不同写法在 App 这边按「第 N 次听」那套
        // 折叠键并(ChartMerge,见 fetchChartDirect)。
        if kind == .artists {
            refreshMergedArtistChart(cacheKey: key, period: period)
            return
        }
        // 跟盖戳同步标成正在取:存快照时正在取的榜单不带新鲜戳(见 scheduleSnapshotSave)。
        chartLoadingKeys.insert(key)
        chartFailedKeys.remove(key)
        Task {
            defer { chartLoadingKeys.remove(key) }
            if !(await fetchChartDirect(kind: kind, period: period, key: key, cred: cred)) {
                chartFailedKeys.insert(key)
                fetchedAt[key] = nil
            }
        }
    }

    /// 直连 `user.gettop*` 拉一档榜单并落进 `charts[key]`。专辑/歌曲榜的正常路径;歌手榜只在
    /// 引擎子命令失败时当兜底(拿到的是**未合并**的原始榜——同一个人可能拆成几条,但比
    /// 一行「重试」强得多,见 refreshMergedArtistChart)。返回 false = 请求失败。
    /// 换过账号(accountEpoch 变了)时什么都不写、返回 true:那是上一个账号的榜,也不该给新账号记一次失败。
    private func fetchChartDirect(kind: ChartKind, period: Period, key: String,
                                  cred: (user: String, key: String)) async -> Bool {
        let epoch = accountEpoch
        // 上一期跟本期并发取、一起落地:分两次落的话,箭头那一列会在榜单出来之后才插进来、把整行挤一下。
        let window = ChartComparison.span(forPeriod: period.rawValue)
            .map { ChartComparison.previousWindow(span: $0, now: Date()) }
        async let previousChart = fetchPreviousChart(kind: kind, window: window, cred: cred)
        // 歌曲榜、专辑榜要先把同一首歌 / 同一张专辑的不同写法并起来再取前几十行,原始行取得多(ChartMerge.poolLimit)。
        let limit = kind == .artists ? ChartVisibleRows.fetchLimit : ChartMerge.poolLimit
        guard let json = await request(method: kind.method, cred: cred,
                                       extra: ["period": period.rawValue, "limit": String(limit)])
        else { return epoch != accountEpoch }
        let previous = await previousChart
        guard epoch == accountEpoch else { return true }
        let (outer, inner) = kind.listPath
        let items = (dig(json, outer, inner) as? [[String: Any]]) ?? []
        if kind == .artists {
            var entries: [ChartEntry] = []
            entries.reserveCapacity(items.count)
            for (idx, item) in items.enumerated() {
                let name = item["name"] as? String ?? ""
                guard !name.isEmpty else { continue }
                let detail = dig(item, "artist", "name") as? String ?? ""
                let count = Int(item["playcount"] as? String ?? "") ?? 0
                // 歌手的 image 是占位星,直接不取
                entries.append(ChartEntry(rank: idx + 1, name: name, detail: detail,
                                          playcount: count, imageURL: nil))
            }
            if let previous, previous.listens > 0 {
                let ranks = ChartComparison.previousRanks(
                    current: entries.map { ChartComparison.key(artist: $0.detail, name: $0.name) },
                    previous: previous.rows.map { ChartComparison.key(artist: $0.artist, name: $0.name) })
                for i in entries.indices { entries[i].previousRank = ranks[i] }
            }
            charts[key] = entries
        } else {
            var rows: [ChartRow] = []
            var images: [String: URL] = [:]
            rows.reserveCapacity(items.count)
            for item in items {
                let name = item["name"] as? String ?? ""
                guard !name.isEmpty else { continue }
                let artist = dig(item, "artist", "name") as? String ?? ""
                rows.append(ChartRow(artist: artist, name: name, playcount: Int(item["playcount"] as? String ?? "") ?? 0))
                // 只有专辑封面是真的,歌曲的 image 是占位星,直接不取
                if kind == .albums, let image = imageURL(item["image"]) {
                    images[ChartPool.imageKey(artist: artist, name: name)] = image
                }
            }
            let pool = ChartPool(kind: kind, current: rows, previous: previous.flatMap { $0.listens > 0 ? $0.rows : nil },
                                 images: images)
            chartPools[key] = pool
            let token = beginChartMerge(key)
            let merged = await Self.mergedEntriesInBackground(pool)
            guard epoch == accountEpoch else { return true }
            // 合并途中又开了一次更新的合并(别名表变了):榜单交给它,这里只落其余几样。
            if chartMergeTokens[key] == token { charts[key] = merged }
        }
        let entries = charts[key] ?? []
        refreshChartLocalCovers()
        refreshChartAppLinks()
        if let window, let previous {
            chartWindows[key] = ChartWindow(from: window.from, to: window.to, listens: previous.listens)
        } else {
            chartWindows[key] = nil
        }
        scheduleSnapshotSave()
        // 头像 / 封面只补默认露出的前 10 行,「显示更多」露出的行由 ensureChartImages 补。
        let visible = Array(entries.prefix(ChartVisibleRows.initial))
        switch kind {
        case .tracks: resolveTrackCovers(visible, cred: cred)
        case .artists: resolveAvatars(names: visible.map(\.name))
        case .albums: break
        }
        return true
    }

    /// 取上一期周榜并解析成对齐键。window 为 nil(全部)或请求 / 解析失败时返回 nil。
    private func fetchPreviousChart(kind: ChartKind, window: (from: Date, to: Date)?,
                                    cred: (user: String, key: String)) async -> (rows: [ChartRow], listens: Int)? {
        guard let window else { return nil }
        let chart = kind.weeklyChart
        guard let json = await request(method: chart.method, cred: cred,
                                       extra: ["from": String(Int(window.from.timeIntervalSince1970)),
                                               "to": String(Int(window.to.timeIntervalSince1970))])
        else { return nil }
        return ChartComparison.parseWeeklyChartRows(json, container: chart.container, item: chart.item)
    }

    /// 开始一档歌曲榜 / 专辑榜的合并,返回这次合并的凭据(见 chartMergeTokens)。
    private func beginChartMerge(_ key: String) -> UUID {
        let token = UUID()
        chartMergeTokens[key] = token
        return token
    }

    /// 歌曲榜按同一首歌、专辑榜按同一张专辑合并(ChartMerge)。一行的折叠键要一两百微秒,几百上千行放到后台算。
    private nonisolated static func mergedEntriesInBackground(_ pool: ChartPool) async -> [ChartEntry] {
        await Task.detached(priority: .userInitiated) { Self.mergedEntries(pool) }.value
    }

    /// 合并后取前 fetchLimit 行,带上一期名次(见 ChartMerge.chart)。专辑封面用显示的写法的,它没有就用并进来的写法的。
    private nonisolated static func mergedEntries(_ pool: ChartPool) -> [ChartEntry] {
        let key: ChartMerge.KeyMemo = pool.kind == .albums ? .albums() : .songs()
        return ChartMerge.chart(current: pool.current, previous: pool.previous, limit: ChartVisibleRows.fetchLimit, key: key)
            .enumerated().map { i, line in
                let spellings = [(line.row.artist, line.row.name)] + line.row.variants.map { ($0.artist, $0.name) }
                let image = spellings.lazy.compactMap { pool.images[ChartPool.imageKey(artist: $0.0, name: $0.1)] }.first
                return ChartEntry(rank: i + 1, name: line.row.name, detail: line.row.artist, playcount: line.row.playcount,
                                  imageURL: image, previousRank: line.previousRank,
                                  variants: line.row.variants.isEmpty ? nil : line.row.variants)
            }
    }

    /// 别名表变了:歌曲榜、专辑榜和歌手展开行按手上的原始行在后台重新合并。只有这次运行里取过的才有原始行,
    /// 快照里端上来的榜单等下次取数。
    private func remergeCharts() {
        for (key, pool) in chartPools {
            let token = beginChartMerge(key)
            Task { [weak self] in
                let entries = await Self.mergedEntriesInBackground(pool)
                guard let self, self.chartMergeTokens[key] == token, self.charts[key] != entries else { return }
                self.charts[key] = entries
                self.refreshChartLocalCovers()
                self.refreshChartAppLinks()
                self.scheduleSnapshotSave()
            }
        }
        for (period, raw) in artistTracksRaw {
            let token = UUID()
            artistTracksMergeTokens[period] = token
            Task { [weak self] in
                let merged = await Task.detached(priority: .utility) { raw.mergingSameSong() }.value
                guard let self, self.artistTracksMergeTokens[period] == token, self.artistTracksRaw[period] == raw else { return }
                self.artistTracks[period] = merged
            }
        }
    }

    /// 给一批歌曲榜条目补真封面。并发全放开也就 10 个轻量 JSON 请求,Last.fm 的
    /// 限速(约 5 req/s)对这个量级无感;失败静默 —— 封面是锦上添花。
    private func resolveTrackCovers(_ entries: [ChartEntry], cred: (user: String, key: String),
                                    priority: LastfmRateLimiter.Priority = .interactive) {
        let missing = entries.filter { trackCovers["\($0.detail)|\($0.name)"] == nil }
        guard !missing.isEmpty else { return }
        Task {
            await withTaskGroup(of: (String, URL?).self) { group in
                for e in missing {
                    group.addTask { [weak self] in
                        let key = "\(e.detail)|\(e.name)"
                        guard let self else { return (key, nil) }
                        let json = await self.requestTrackInfo(cred: cred,
                                                               extra: ["artist": e.detail, "track": e.name,
                                                                       "autocorrect": "1"],
                                                               priority: priority).json
                        guard let json else { return (key, nil) }
                        let image = await MainActor.run {
                            self.imageURL(self.dig(json, "track", "album", "image"))
                        }
                        return (key, image)
                    }
                }
                for await (key, url) in group {
                    if let url { trackCovers[key] = url }
                }
            }
            scheduleSnapshotSave()
        }
    }

    private func refreshMergedArtistChart(cacheKey: String, period: Period) {
        let enginePath = LyrimusePaths.bundledEnginePath
        chartLoadingKeys.insert(cacheKey)
        chartFailedKeys.remove(cacheKey)
        // 一个子进程四档全拿:这个账号的那个还在跑就等它,不再起第二个(连着切时段、首次同步收尾一次刷 12 档时,
        // 各起一个就是几个进程同时打 Last.fm,各自的限速互不相管)。
        if mergedArtistChartRunEpoch == accountEpoch {
            mergedArtistChartWaiting[cacheKey] = period
            return
        }
        let epoch = accountEpoch
        mergedArtistChartRunEpoch = epoch
        mergedArtistChartWaiting = [cacheKey: period]
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: enginePath)
            // 子命令必须跟本 App 同一份配置目录 / 日志文件,见 LyrimusePaths.engineEnvironment。
            process.environment = LyrimusePaths.engineProcessEnvironment()
            // -all-periods:四个时段一次进程拿全(Go 侧四路并发取数),切时段零等待、
            // 也免了每档各一次 spawn + 磁盘加载。
            // -with-previous:每档再带上一期(同一套合并对齐名次),输出形状见引擎 topArtistsPeriodOutput。
            process.arguments = ["top-artists", "-all-periods", "-with-previous",
                                 "-limit", String(ChartVisibleRows.fetchLimit)]
            let pipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errPipe
            var rows: [String: [String: Any]] = [:]
            do {
                try process.run()
                let stderrDrain = PipeDrain(errPipe.fileHandleForReading)
                // 看门狗:子命令自己有 15 秒网络超时,25 秒还没退就是卡死了 —— 不杀的话
                // readDataToEndOfFile 永远不返回,这个榜单转圈到天荒地老,fetchedAt 还把
                // 重试锁 15 分钟。terminate 后读端拿到 EOF,走下面
                // 的解码失败路径,fetchedAt 被清掉,下次能重试。
                let watchdog = Task.detached {
                    try? await Task.sleep(nanoseconds: 25_000_000_000)
                    if !Task.isCancelled, process.isRunning { process.terminate() }
                }
                let data = PipeRead.toEnd(pipe.fileHandleForReading)
                process.waitUntilExit()
                watchdog.cancel()
                guard process.terminationStatus == 0,
                      let arr = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
                else {
                    // 失败时把子命令的 stderr 带进日志,不然引擎侧 log.Fatal 的死因(配置缺失/网络全挂)
                    // 从这边完全看不见。
                    let err = String(data: stderrDrain.wait(), encoding: .utf8)?.prefix(300) ?? ""
                    logger.notice("top-artists failed (exit \(process.terminationStatus)): \(String(err), privacy: .public)")
                    throw CocoaError(.fileReadCorruptFile)
                }
                rows = arr
            } catch {
                // 引擎子命令失败(超时被看门狗杀掉 / 配置缺失):退回直连 API 拿**未合并**的原始榜 ——
                // 有榜可看总好过一行「重试」。子命令默认只读缓存、不联网查 MusicBrainz(见引擎
                // topartistscli.go 的 -mb-budget),这里是第二道保险。
                await MainActor.run {
                    let svc = LastfmStatsService.shared
                    guard svc.accountEpoch == epoch else { return } // 换过账号:新账号的状态 resetAll 已经清过
                    for (key, waitingPeriod) in svc.finishMergedArtistChartRun() {
                        Task {
                            defer { svc.chartLoadingKeys.remove(key) }
                            guard let cred = svc.credentials else {
                                svc.chartFailedKeys.insert(key)
                                svc.fetchedAt[key] = nil
                                return
                            }
                            if !(await svc.fetchChartDirect(kind: .artists, period: waitingPeriod, key: key, cred: cred)) {
                                svc.chartFailedKeys.insert(key)
                                svc.fetchedAt[key] = nil
                            }
                        }
                    }
                }
                return
            }
            var byKey: [String: [ChartEntry]] = [:]
            var windowsByKey: [String: ChartWindow] = [:]
            for (pd, period) in rows {
                let key = "\(ChartKind.artists.rawValue)|\(pd)"
                let periodRows = period["rows"] as? [[String: Any]] ?? []
                byKey[key] = periodRows.enumerated().compactMap { idx, row -> ChartEntry? in
                    guard let name = row["name"] as? String, !name.isEmpty else { return nil }
                    let count = row["playCount"] as? Int ?? 0
                    return ChartEntry(rank: idx + 1, name: name, detail: "", playcount: count, imageURL: nil,
                                      previousRank: row["prevRank"] as? Int)
                }
                if let previous = period["previous"] as? [String: Any],
                   let from = previous["from"] as? Int, let to = previous["to"] as? Int {
                    windowsByKey[key] = ChartWindow(from: Date(timeIntervalSince1970: TimeInterval(from)),
                                                    to: Date(timeIntervalSince1970: TimeInterval(to)),
                                                    listens: previous["listens"] as? Int ?? 0)
                }
            }
            let filled = byKey
            let filledWindows = windowsByKey
            await MainActor.run {
                let svc = LastfmStatsService.shared
                // 换过账号:这是上一个账号的榜(子进程起跑时读的是旧配置),不写、不落快照。
                guard svc.accountEpoch == epoch else { return }
                let waiting = svc.finishMergedArtistChartRun()
                let now = Date()
                for (key, entries) in filled {
                    svc.charts[key] = entries
                    svc.chartWindows[key] = filledWindows[key]
                    svc.fetchedAt[key] = now // 四档全部盖到 TTL,切时段不再各自重拉
                }
                svc.refreshChartAppLinks()
                // 等着的时段可能不在返回里(单时段失败被 Go 侧跳过):按失败态给重试入口
                for key in waiting.keys {
                    svc.chartLoadingKeys.remove(key)
                    if filled[key] == nil {
                        svc.chartFailedKeys.insert(key)
                        svc.fetchedAt[key] = nil
                    }
                }
                // 头像只解析当前时段默认露出的前 10 行 —— 其它时段大量重合,切过去时按需补(有磁盘缓存);
                // 「显示更多」露出的行由 ensureChartImages 补
                if let visible = filled[cacheKey] {
                    svc.resolveAvatars(names: visible.prefix(ChartVisibleRows.initial).map(\.name))
                }
                svc.scheduleSnapshotSave()
            }
        }
    }

    /// 在跑的 top-artists 子进程属于哪个账号世代(nil = 没在跑),和等它的那几档(缓存键 → 时段)。
    private var mergedArtistChartRunEpoch: Int?
    private var mergedArtistChartWaiting: [String: Period] = [:]

    /// 子进程跑完:清掉在跑标记,交回等着的那几档。
    private func finishMergedArtistChartRun() -> [String: Period] {
        let waiting = mergedArtistChartWaiting
        mergedArtistChartRunEpoch = nil
        mergedArtistChartWaiting = [:]
        return waiting
    }

    /// 「显示更多」露出新的行时补这些行的头像 / 封面。榜单到手时只补前 10 行:50 个名字一次交给
    /// 引擎查头像,冷缓存要好几分钟,而多数时候没人点开。
    /// 只补 from..<rows 这几行(之前露出的行已经补过;没有专辑的歌查不到封面,不这样的话每点一次都重问);
    /// 封面请求走后台档,不跟页面上的点击抢限速队列。
    func ensureChartImages(kind: ChartKind, period: Period, from: Int, rows: Int) {
        guard let entries = chart(kind, period), from < min(rows, entries.count) else { return }
        let visible = Array(entries[from..<min(rows, entries.count)])
        switch kind {
        case .artists: resolveAvatars(names: visible.map(\.name))
        case .tracks: if let cred = credentials { resolveTrackCovers(visible, cred: cred, priority: .background) }
        case .albums: break
        }
    }

    /// 取歌手榜展开行要的歌:引擎 `artist-tracks` 把这个时段 `user.getTopTracks` 的分页按歌手榜同一套合并
    /// 规则归到榜上显示的名字下(见 artisttracks.go)。
    ///
    /// full = false 是看歌手榜时的预取,只取歌曲榜第 1 页(一个请求):歌曲榜按次数降序,第 1 页里每位歌手的歌就是
    /// 完整结果的前几首,前 10 位的前 5 首实测都在里面,点开即出;共几首要取完才知道。full = true 是点开一行时,
    /// 取全部分页(子命令先吐第 1 页那行再吐最终那行)。同一时间只跑一个进程:引擎各进程的出站限速互不相干,
    /// 并发几个会一起打到 Last.fm 按 IP 的限速上;跑着的时候再来的请求只留最后一个,跑完接着跑。
    /// 15 分钟内、榜上的人没变、上次取的范围够用就不重取。
    func loadArtistTracks(period: Period, full: Bool, force: Bool = false) {
        let p = period.rawValue
        guard let entries = charts["\(ChartKind.artists.rawValue)|\(p)"], !entries.isEmpty,
              credentials != nil else { return }
        if !force, artistTracksFresh(p, names: entries.map(\.name), full: full) { return }
        artistTracksFailed.remove(p)
        let startNow = artistTracksQueue.submit(.init(period: p, full: full, force: force))
        artistTracksLoading = artistTracksQueue.loadingPeriods
        if startNow { startArtistTracks(period: p, names: entries.map(\.name), full: full) }
    }

    /// 引擎合并歌手榜用的证据变了(移除自定义歌词来源时,从它自报的署名推出来的歌手别名没了):各档歌手榜和展开行
    /// 标成过期,下次显示(refreshChart / loadArtistTracks)时重取,不等新鲜期过完;快照里的新鲜戳一并去掉。
    /// 榜上现有的行留着显示。启动时的快照还没并进来时不存快照:这一刻存下去的是一份空的。
    func mergedArtistChartsWentStale() {
        for period in Period.allCases {
            fetchedAt["\(ChartKind.artists.rawValue)|\(period.rawValue)"] = nil
        }
        artistTracksFetched = [:]
        if persistedStateLoaded { scheduleSnapshotSave() }
    }

    private func artistTracksFresh(_ p: String, names: [String], full: Bool) -> Bool {
        guard let last = artistTracksFetched[p], last.full || !full, artistTracks[p] != nil,
              Set(names).isSubset(of: last.names) else { return false }
        let age = Date().timeIntervalSince(last.at)
        return age >= 0 && age < Self.artistTracksTTL
    }

    private func startArtistTracks(period p: String, names: [String], full: Bool) {
        let gen = artistTracksGen
        let enginePath = LyrimusePaths.bundledEnginePath
        Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: enginePath)
            process.environment = LyrimusePaths.engineProcessEnvironment()
            // "--" 之后全是歌手名:名字以 "-" 开头时不会被当成参数。
            // 每位歌手多要几首:同一首歌的几种写法合并之后,露出的 10 首仍是满的。
            process.arguments = ["artist-tracks", "-period", p, "-tracks", "30"]
                + (full ? ["-progress"] : ["-max-pages", "1"]) + ["--"] + names
            let pipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errPipe
            var gotFinal = false
            var stderrDrain: PipeDrain?
            do {
                try process.run()
                stderrDrain = PipeDrain(errPipe.fileHandleForReading)
                // 看门狗:子命令自己 30 秒整体超时,45 秒还没退就是卡死了。
                let watchdog = Task.detached {
                    try? await Task.sleep(nanoseconds: 45_000_000_000)
                    if !Task.isCancelled, process.isRunning { process.terminate() }
                }
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard let parsed = ArtistTracksBatch.parse(Data(line.utf8)) else { continue }
                    if !parsed.partial { gotFinal = true }
                    // 只取第 1 页时,还有别的分页(complete=false)就是 partial:共几首不能用。
                    let batch = full ? parsed
                        : ArtistTracksBatch(rows: parsed.rows, complete: parsed.complete,
                                            partial: parsed.partial || !parsed.complete)
                    let merged = batch.mergingSameSong()
                    await MainActor.run {
                        let svc = LastfmStatsService.shared
                        guard svc.artistTracksGen == gen else { return }
                        // 第 1 页的结果不盖掉手上的完整结果(重取时旧结果仍可用)
                        if batch.partial, svc.artistTracks[p]?.partial == false { return }
                        svc.artistTracksRaw[p] = batch
                        svc.artistTracksMergeTokens[p] = nil
                        svc.artistTracks[p] = merged
                    }
                }
                process.waitUntilExit()
                watchdog.cancel()
            } catch {
                logger.notice("artist-tracks: \(error.localizedDescription, privacy: .public)")
            }
            let ok = gotFinal
            if !ok {
                let err = String(data: stderrDrain?.wait() ?? Data(), encoding: .utf8)?.suffix(300) ?? ""
                logger.notice("artist-tracks failed: \(String(err), privacy: .public)")
            }
            await MainActor.run {
                let svc = LastfmStatsService.shared
                guard svc.artistTracksGen == gen else { return }
                if ok {
                    svc.artistTracksFetched[p] = (Date(), Set(names), full)
                } else {
                    svc.artistTracksFailed.insert(p)
                }
                let next = svc.artistTracksQueue.finish()
                svc.artistTracksLoading = svc.artistTracksQueue.loadingPeriods
                if let next, let period = Period(rawValue: next.period) {
                    svc.loadArtistTracks(period: period, full: next.full, force: next.force)
                }
            }
        }
    }

    /// 停播页「你的常听」那几位查头像,同歌手榜(`resolveAvatars`)。
    func resolveIdleArtistAvatars(_ names: [String]) {
        resolveAvatars(names: names)
    }

    /// 「你的常听 · 近 7 天」:`start` 起的收听逐页取完(`user.getrecenttracks`,每页 200 条,最多 `weekArtistsMaxPages` 页),
    /// 按原样署名数成歌手行,合并写法交给调用方。正在播放那条不算。读接口歇着、页数超上限、哪一页没取到、中途换了账号时 nil:
    /// 拿部分收听数出来的前几位不准,宁缺不画。窗口跟「近 7 天」的日桶同一个起点,见 12 章决策 200。
    func weekArtistTally(from start: Date) async -> [ListenBrainzStats.Row]? {
        guard let cred = credentials, !readsPaused, !keyRejected else { return nil }
        let epoch = accountEpoch
        let base = ["from": String(Int(start.timeIntervalSince1970)), "limit": "200"]
        guard let first = await request(method: "user.getrecenttracks", cred: cred, extra: base, priority: .background),
              epoch == accountEpoch
        else { return nil }
        let totalPages = Int(dig(first, "recenttracks", "@attr", "totalPages") as? String ?? "") ?? 1
        guard totalPages <= Self.weekArtistsMaxPages else { return nil }
        var rows = parseRecent(first).filter { $0.date != nil }
        if totalPages > 1 {
            for page in 2...totalPages {
                guard let more = await request(method: "user.getrecenttracks", cred: cred,
                                               extra: base.merging(["page": String(page)]) { _, new in new }, priority: .background),
                      epoch == accountEpoch
                else { return nil }
                rows.append(contentsOf: parseRecent(more).filter { $0.date != nil })
            }
        }
        return IdleListeningStats.artistTally(rows.map(\.artist))
    }
    static let weekArtistsMaxPages = 10

    /// 让引擎去查一批歌手头像。失败静默 —— 头像是锦上添花,查不到就显示首字母,
    /// 不值得占一条错误提示。
    private func resolveAvatars(names: [String]) {
        let missing = names.filter { artistAvatars[$0] == nil && !avatarRequested.contains($0) }
        guard !missing.isEmpty else { return }
        avatarRequested.formUnion(missing)
        // 一个进程最多查 10 个名字(看门狗按 10 个名字的冷缓存最坏耗时定的),几批依次跑:同时起几个进程
        // 会一起打到头像源上。
        let batches = stride(from: 0, to: missing.count, by: 10).map {
            Array(missing[$0..<min($0 + 10, missing.count)])
        }
        let enginePath = LyrimusePaths.bundledEnginePath
        Task.detached(priority: .utility) {
            for batch in batches {
                let map = await Self.lookupAvatars(batch, enginePath: enginePath)
                await MainActor.run {
                    let svc = LastfmStatsService.shared
                    guard let map else {
                        svc.avatarRequested.subtract(batch)
                        return
                    }
                    for (name, url) in map { svc.artistAvatars[name] = url }
                    svc.scheduleSnapshotSave()
                }
            }
        }
    }

    /// 引擎 `artist-avatars` 查一批(最多 10 个)歌手头像:名字 → 头像地址,查不到的名字不在结果里;进程起不来、输出认不出时 nil。
    /// 两个服务的歌手榜共用。
    nonisolated static func lookupAvatars(_ missing: [String], enginePath: String) async -> [String: URL]? {
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: enginePath)
            // 子命令必须跟本 App 同一份配置目录 / 日志文件,见 LyrimusePaths.engineEnvironment。
            process.environment = LyrimusePaths.engineProcessEnvironment()
            process.arguments = ["artist-avatars"] + missing
            let pipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errPipe
            do {
                try process.run()
            } catch {
                logger.notice("artist-avatars: launch failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            let stderrDrain = PipeDrain(errPipe.fileHandleForReading)
            // 看门狗:冷缓存串行解析 10 个名字最坏约一分钟(每名 6s 超时),75 秒兜底,
            // 只防真正卡死的进程,不误杀正常的冷启动。
            let watchdog = Task.detached {
                try? await Task.sleep(nanoseconds: 75_000_000_000)
                if !Task.isCancelled, process.isRunning { process.terminate() }
            }
            let data = PipeRead.toEnd(pipe.fileHandleForReading)
            process.waitUntilExit()
            watchdog.cancel()
            guard let map = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                let err = String(data: stderrDrain.wait(), encoding: .utf8)?.prefix(300) ?? ""
                logger.notice("artist-avatars failed (exit \(process.terminationStatus)): \(String(err), privacy: .public)")
                return nil
            }
            var out: [String: URL] = [:]
            for (name, url) in map where !url.isEmpty {
                if let u = URL(string: url) { out[name] = u }
            }
            return out
        }
    }

    // MARK: - 解析

    /// 逐行解析与 dup 编号在 LyrimuseCore.LastfmRecentRows(selftest 覆盖)。
    private func parseRecent(_ json: [String: Any]) -> [RecentTrack] {
        LastfmRecentRows.parse(json).map { r in
            RecentTrack(
                dup: r.dup,
                title: r.title,
                artist: r.artist,
                album: r.album,
                imageURL: r.image.flatMap(URL.init(string:)),
                date: r.uts.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    private func attrTotal(_ json: [String: Any]) -> Int {
        Int(dig(json, "recenttracks", "@attr", "total") as? String ?? "") ?? 0
    }

    /// image 字段里挑一张(large 优先)并滤掉万能占位星,规则在 LyrimuseCore.LastfmImage。
    private func imageURL(_ value: Any?) -> URL? {
        LastfmImage.pick(value).flatMap(URL.init(string:))
    }

    private func dig(_ dict: [String: Any], _ path: String...) -> Any? {
        var cur: Any? = dict
        for key in path {
            cur = (cur as? [String: Any])?[key]
        }
        return cur
    }

    private func fresh(_ key: String, ttl overrideTTL: TimeInterval? = nil) -> Bool {
        guard let at = fetchedAt[key] else { return false }
        let age = Date().timeIntervalSince(at)
        // age < 0 表示那个时间戳落在**未来** —— 系统时钟被回拨(改时间、NTP 校正、
        // 跨时区带着改系统时钟)就会这样。别直接写 `age < ttl`:负数恒成立 → 这个 key **永远**算
        // "新鲜",所有走 fresh() 早退的自动刷新静默失效,而且 fetchedAt 不会自己回到过去,这个状态
        // 会一直挂到 App 重启(唯一逃生口是显式 `force`,它把 fetchedAt 置 nil)。
        // 判为过期是安全方向:最坏是多发一次请求,而不是永久不发。
        guard age >= 0 else {
            logger.warning("fresh(\(key, privacy: .public)): fetchedAt is \(-age, privacy: .public)s in the future, treating as expired (system clock rolled back?)")
            return false
        }
        return age < (overrideTTL ?? ttl)
    }

    /// - Parameter priority: 排队优先级,见 LastfmRateLimiter.Priority。默认 `.interactive`;没人在等的
    ///   后台活(历史全量扫描、预取页、今日计数这类)显式传 `.background`,不抢占用户当下在等的操作。
    private func request(method: String, cred: (user: String, key: String),
                         extra: [String: String] = [:],
                         priority: LastfmRateLimiter.Priority = .interactive) async -> [String: Any]? {
        await requestDetailed(method: method, cred: cred, extra: extra, priority: priority).json
    }

    /// 统计这边的 `track.getinfo`(收听次数、最近记录和歌曲榜的封面)都走这里:没问成且 key 被拒(`keyRejected`,要 Pro、key 失效)时
    /// 这个账号和 key 歇 `LastfmKeyPolicy.recheck`,期间不发、交回没答上来,调用处按「这次没拿到」处理、不记定论;问成了撤掉。
    /// 别的失败不歇,照旧下一轮重问。简介兜底那几问不走这里(`EditorialNotesStore` 自己歇)。见 12 章决策 119。
    private func requestTrackInfo(cred: (user: String, key: String), extra: [String: String],
                                  priority: LastfmRateLimiter.Priority = .interactive) async -> (json: [String: Any]?, notFound: Bool) {
        let holder = "\(cred.user)|\(cred.key)"
        let held = { [weak self] in self?.trackInfoHold.held(holder, now: Date()) ?? true }
        guard !held() else {
            logger.debug("track.getinfo: held after the key was rejected")
            return (nil, false)
        }
        let res = await requestDetailed(method: "track.getinfo", cred: cred, extra: extra, priority: priority, held: held)
        if res.json != nil || res.notFound {
            trackInfoHold.noteAnswered(holder)
        } else if keyRejected, !held() {
            trackInfoHold.noteRejected(holder, now: Date())
            logger.notice("track.getinfo: key rejected, holding play-count and cover lookups for \(Int(LastfmKeyPolicy.recheck), privacy: .public)s")
        }
        return res
    }

    /// 在后台线程解 JSON。这个类在主线程上,而上一期周榜(`user.getweekly*chart`)这类不限条数的响应
    /// 近一年能有几 MB,放主线程解会卡统计页。
    private nonisolated static func decodeJSONObject(_ data: Data) async throws -> [String: Any]? {
        try await Task.detached(priority: .userInitiated) {
            JSONObjectBox(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }.value.object
    }

    /// 跟 request 一样,但把「Last.fm 明确说没有这个实体」(api error 6,Track not found)单独
    /// 报出来:`resolvePlayCounts` 要把它跟超时/限流分开 —— 当成瞬时失败的话,Last.fm 根本没有的
    /// 条目(比如有声书章节)每次 applyRecent 都重发 getinfo、永不收敛。"没有"是定论,该跟
    /// "成功返回但为空"同等对待:记进 unavailable,不再问。
    ///
    /// 个人 key 被拒、内置 key 没被拒时当场换内置 key 重发一次(`fallbackFrom` 是被拒的那把个人 key),重发成功不算被拒;
    /// 那把个人 key 记进 `LastfmAppKeys.noteOwnReadRejected`,之后的请求直接用内置的。见 12 章决策 117。
    ///
    /// `held`:排到限速队列之后、发出去之前再看一眼,为真就不发、交回没答上来(排队期间别的请求撞上 key 被拒,见 `requestTrackInfo`)。
    private func requestDetailed(method: String, cred: (user: String, key: String),
                                 extra: [String: String] = [:],
                                 priority: LastfmRateLimiter.Priority = .interactive,
                                 fallbackFrom: String? = nil,
                                 held: (() -> Bool)? = nil)
        async -> (json: [String: Any]?, notFound: Bool)
    {
        // 只读请求歇着时一个都不发,交回没答上来(跟真的被拒同一个结果);到点放出去的那一个就是探测。
        guard !readsPaused else {
            logger.debug("\(method, privacy: .public): reads paused after the API key was rejected")
            return (nil, false)
        }
        var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/")!
        var pairs: [(name: String, value: String)] = [
            ("method", method),
            ("user", cred.user),
            ("api_key", cred.key),
            ("format", "json"),
        ]
        // extra 是字典,遍历顺序每次都不同 —— 排一下,同一组参数才会拼出同一个 URL
        // (抓包/日志比对时不至于每次长得不一样)。Last.fm 读接口不签名,顺序不影响结果。
        for k in extra.keys.sorted() { pairs.append((k, extra[k]!)) }
        // 不用 comps.queryItems:它按 urlQueryAllowed 编码,那套集合**放行 `+`**,
        // 而这个端点会把 query value 多解一次码、把 `+` 当成空格 —— 含加号的歌名
        // 于是永远 error 6。完整推导和实测见 LastfmQuery。
        comps.percentEncodedQuery = LastfmQuery.queryString(pairs)
        guard let url = comps.url else { return (nil, false) }
        var req = URLRequest(url: url)
        // 超时按优先级分级。本机链路实测成功请求 p90 6 s、p99 9 s,10 s 一刀切
        // 把整个长尾都判成失败(12 小时 172 次失败**全部**是 10 s 超时):失败会让 unavailable/
        // 重试逻辑白转一轮,下次还得重发。后台批量(预取页的次数、别名发现、历史扫描)没人在
        // 等,放宽到 20 s 把"慢成功"留住;前台仍 10 s——界面不等它(存量先显示),拖久了不如
        // 早点让位给下一批。
        req.timeoutInterval = priority == .background ? 20 : 10

        // 429/error 29(Rate Limit Exceeded)的退避重试。命中就让
        // LastfmRateLimiter 的全局队列一起冷却,再本地有限次重试——重试仍然经过
        // acquire(),不绕开限速(否则退避形同虚设)。退避时长本身就是冷却期,不需要
        // 额外再睡一次:continue 回到循环顶部重新 acquire 时,pump() 会自然等到冷却期过。
        // 总重试次数不能设太多:resolvePlayCounts/resolveTrackCovers 是 withTaskGroup
        // 批量调用,一个任务卡在这里重试会拖慢整批 for await 收敛。3 次、1s→2s→4s 递增
        // 冷却,封顶在 10 秒量级(保守值,没有实测依据)。
        let backoffCooldowns: [TimeInterval] = [1, 2, 4]
        for attempt in 0...backoffCooldowns.count {
            await LastfmRateLimiter.shared.acquire(priority: priority)
            if held?() == true { return (nil, false) }
            if readsPaused { return (nil, false) }
            // 每一次实际发出去的请求(含重试)都单独记一笔——见 NetworkAuditLog 头部
            // 注释,这是"所有对外请求都要记日志"里的一个调用点。
            let requestStart = Date()
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
                await LastfmRateLimiter.shared.reportResponse()
                NetworkAuditLog.record(service: "lastfm", operation: method, host: url.host ?? "ws.audioscrobbler.com",
                                       statusCode: status, durationMs: Date().timeIntervalSince(requestStart) * 1000, error: nil)
                if status == 429 {
                    logger.notice("\(method, privacy: .public): http 429, backing off (attempt \(attempt, privacy: .public))")
                    await LastfmRateLimiter.shared.reportThrottled(cooldown: backoffCooldowns[min(attempt, backoffCooldowns.count - 1)])
                    if attempt < backoffCooldowns.count { continue }
                    await LastfmRateLimiter.shared.reportRateLimitExhausted()
                    return (nil, false)
                }
                guard status == 200 else {
                    // 非 200 也读应答体:key 被拒是 403 + {"error":10 / 26},不读就只是一次没有原因的失败。
                    let (cls, code, message) = LastfmErrorClassifier.classify(httpStatus: status, body: data)
                    logger.notice("\(method, privacy: .public): http \(status) error \(code) \(message, privacy: .public)")
                    if cls == .keyRejected {
                        if let builtinKey = builtinRetryKey(after: cred.key, fallbackFrom: fallbackFrom) {
                            return await requestDetailed(method: method, cred: (cred.user, builtinKey), extra: extra,
                                                         priority: priority, fallbackFrom: cred.key, held: held)
                        }
                        noteKeyRejection(true, key: fallbackFrom ?? cred.key)
                    }
                    return (nil, false)
                }
                let obj = try await Self.decodeJSONObject(data)
                // Last.fm 的错误多以 200 + {"error":N} 返回(4xx 也带同样的应答体,见上面非 200 那支)。不识别
                // 它的话,失效的 key 会让页面显示"0 scrobble/还没有记录"——一套看起来很确定、
                // 实际全错的数据,比失败态糟糕得多。
                if let errCode = obj?["error"] as? Int {
                    if errCode == 29 {
                        logger.notice("\(method, privacy: .public): api error 29 (rate limit), backing off (attempt \(attempt, privacy: .public))")
                        await LastfmRateLimiter.shared.reportThrottled(cooldown: backoffCooldowns[min(attempt, backoffCooldowns.count - 1)])
                        if attempt < backoffCooldowns.count { continue }
                        await LastfmRateLimiter.shared.reportRateLimitExhausted()
                        return (nil, false)
                    }
                    let message = (obj?["message"] as? String) ?? ""
                    logger.notice("\(method, privacy: .public): api error \(errCode) \(message, privacy: .public)")
                    if LastfmErrorClassifier.classify(httpStatus: status, code: errCode, message: message) == .keyRejected {
                        if let builtinKey = builtinRetryKey(after: cred.key, fallbackFrom: fallbackFrom) {
                            return await requestDetailed(method: method, cred: (cred.user, builtinKey), extra: extra,
                                                         priority: priority, fallbackFrom: cred.key, held: held)
                        }
                        noteKeyRejection(true, key: fallbackFrom ?? cred.key)
                    }
                    return (nil, errCode == 6)
                }
                noteKeyRejection(false)
                if fallbackFrom != nil {
                    if !readsFellBackByRequest { readsFellBackByRequest = true }
                } else if cred.key != LastfmAppKeys.builtin?.key, readsFellBackByRequest {
                    readsFellBackByRequest = false
                }
                return (obj, false)
            } catch {
                NetworkAuditLog.record(service: "lastfm", operation: method, host: url.host ?? "ws.audioscrobbler.com",
                                       statusCode: nil, durationMs: Date().timeIntervalSince(requestStart) * 1000, error: error)
                logger.notice("\(method, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if LastfmRequestGate.isTransportFailure(error), let seconds = await LastfmRateLimiter.shared.reportTransportFailure() {
                    logger.notice("last.fm unreachable (repeated \(error.localizedDescription, privacy: .public)), pausing requests for \(Int(seconds), privacy: .public)s")
                }
                return (nil, false)
            }
        }
        return (nil, false)
    }
}

/// 把后台解出来的 JSON 字典交回主线程。只在 `decodeJSONObject` 里用:解完就交出去、后台不再碰它。
private struct JSONObjectBox: @unchecked Sendable {
    let object: [String: Any]?
    init(_ object: [String: Any]?) { self.object = object }
}

/// 子进程的 stderr 从起跑那一刻就在后台读空,要用时 `wait()` 取。只在读完 stdout / 进程退出之后再读 stderr 的话,
/// 子命令往 stderr 写满管道缓冲(64KB)就会阻塞在 write 上不退出,父进程在等它的 stdout EOF 或退出 —— 互相等死,
/// 直到看门狗杀掉它(同 ProcessRunner 头注那条)。`wait()` 在进程退出后调用,那时读端已经到 EOF,不会久等。
private final class PipeDrain: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        DispatchQueue.global(qos: .utility).async {
            let read = PipeRead.toEnd(handle)
            self.lock.lock()
            self.data = read
            self.lock.unlock()
            self.done.signal()
        }
    }

    func wait() -> Data {
        done.wait()
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// 榜单种类在 Last.fm 那边对应的接口和回包路径。
extension ListeningChartKind {
    var method: String {
        switch self {
        case .artists: return "user.gettopartists"
        case .albums: return "user.gettopalbums"
        case .tracks: return "user.gettoptracks"
        }
    }
    /// 响应里列表所在的路径:`topartists.artist` / `topalbums.album` / `toptracks.track`
    var listPath: (String, String) {
        switch self {
        case .artists: return ("topartists", "artist")
        case .albums: return ("topalbums", "album")
        case .tracks: return ("toptracks", "track")
        }
    }
    /// 上一期用的周榜接口与列表路径(带 from / to 取任意窗口,见 LyrimuseCore.ChartComparison)。
    var weeklyChart: (method: String, container: String, item: String) {
        switch self {
        case .artists: return ("user.getweeklyartistchart", "weeklyartistchart", "artist")
        case .albums: return ("user.getweeklyalbumchart", "weeklyalbumchart", "album")
        case .tracks: return ("user.getweeklytrackchart", "weeklytrackchart", "track")
        }
    }
}
