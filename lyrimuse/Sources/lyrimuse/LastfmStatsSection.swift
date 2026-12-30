import Combine
import LyrimuseCore
import SwiftUI

/// Last.fm 卡的信息展示区(设计方案 A「档案页」,artifact):三个数字、
/// 一张分段榜单卡、最近记录。只在已连接时由 AccountLinkingTab 挂出来。
///
/// 从"四张卡顺序平铺"改成"AccountLinkingTab 那个 tab 选择器里的三段"
/// (「连接」不是 tab,常驻在 AccountLinkingTab 那边的选择器外面,见那边 LastfmSection
/// 头注)。 **这个 View 本身必须始终挂载,不能塞进外层按 tab 切换的 switch/if 分支
/// 里**——`selected` 只决定 `body` 画哪张卡,下面那段 onAppear/.task 常驻刷新逻辑
/// (数字/榜单/最近记录/那年今日共用同一轮拉取)靠的正是这个 View **从不因为切 tab 被
/// 卸载重建**——AccountLinkingTab 侧因此让它跟三段 tab 选择器同级、自己不套任何条件
/// 分支(仅在整体断开连接时不挂载,那时确实什么都不用刷)。早前的写法是四张卡一次性
/// 全部平铺,`.onAppear`/`.task` 挂在其中"常驻"的那张卡(`recentCard`)身上就够;
/// 拆 tab 之后同一个前提("这个锚点不会被拆掉重建")改由整个 View 的挂载/卸载来保证,
/// 不能再指望"其中一张卡"。
///
/// 「统计」段同时画 statsCard + recentCard——这两个数字/列表本来就是连着看的一件事,合回一段。
struct LastfmStatsSection: View {
    /// 各段的 tab 标识,跟 AccountLinkingTab.LastfmSection 一一对应。
    enum Tab: String, CaseIterable, Identifiable {
        case stats, chart, onThisDay
        /// 「设置」段:这一段的内容**不在这个 View 里**,由
        /// `AccountLinkingTab` 自己画(那些设置读的是 FeatureSettingsStore,跟统计数据
        /// 没关系)。这里加一个 case 只为了让这个 View 在那一段被选中时画**空**。
        ///
        /// 为什么不干脆在那一段不挂载这个 View:它的整套刷新逻辑建立在"从不因为切 tab
        /// 被卸载重建"上(见类型头注),卸载一次就会把已拉到的统计丢掉、回来重拉一轮。
        /// 所以照旧常驻,只是这一段什么都不画。
        case settings
        var id: Self { self }
    }

    /// 这一刻要画哪张卡。AccountLinkingTab 只在已连接时才挂这个 View,所以这里
    /// 不需要"没有选中项"这一态。
    var selected: Tab

    @ObservedObject private var stats = LastfmStatsService.shared
    /// 只读请求用不了时「最近记录」列的本机记录(`LastfmLocalRecent.source`)。
    @ObservedObject private var localRecent = LastfmLocalRecentStore.shared
    /// 本机记录翻到第几页(1 起)。只在这张卡里用,不进服务的 `recentPage`。
    @State private var localPage = 1
    /// 设置窗口看不看得见。右键菜单的链接只在统计区挂着、且窗口看得见时才算(见 LastfmStatsService.chartAppLinksOnScreen)。
    @Environment(\.previewHostVisible) private var windowVisible
    // 刻意**不**订阅 PlaybackCoordinator:它在放歌时每个歌词行边界都发布一次,整个
    // Section(三张卡、最多一百多行)跟着白白重算。所有跟播放状态相关的东西(正在记录行、
    // 换歌强刷、第 N 次听)都关进 LiveScrobbleRow 子视图,只有那一行随歌词节奏重渲染
                // (发散采纳)。
    // 分段/时段都持久化 —— 这页会被反复打开,每次都跳回默认档等于没记住用户在看什么。
    // 两张卡各自的折叠状态。持久化 —— 这页会被反复打开,收起来的卡每次都自己弹回来
    // 就等于没收。
    @AppStorage("np:lastfmChartCollapsed") private var chartCollapsed = false
    @AppStorage("np:lastfmRecentCollapsed") private var recentCollapsed = false
    @AppStorage("np:lastfmChartKind") private var kindRaw = LastfmStatsService.ChartKind.artists.rawValue
    @AppStorage("np:lastfmChartPeriod") private var periodRaw = LastfmStatsService.Period.month.rawValue

    /// 页码输入框的文本。跟 stats.recentPage 单向同步(那边变了就覆盖这里),
    /// 用户输入期间不打断 —— 只在提交或页码真的换了时才回写。
    @State private var pageInput = "1"
    // 点了手动刷新之后转圈,直到这一轮真的有结果。refreshBaseline 是 fire-and-forget、
    // 没有完成回调,所以靠观察它的两个出口关掉:成功会更新 recentUpdatedAt,失败会置
    // baselineFailed。这张卡只在已连接时才挂出来,所以"没有凭据直接 return"那条早退
    // 路径在这里不会发生(否则转圈会停不下来)。
    @State private var recentRefreshing = false
    /// 最近记录里哪几个「连续同一首」的折叠组是展开的,键是组里最新那一行的 id(RecentRun.id)。
    @State private var expandedRuns: Set<String> = []
    /// 最近记录的「第几次听」和连播分组,输入没变时直接用上次的(`RecentListMemo`,见 `recentRuns`)。引用类型、存在 `@State` 里:
    /// 读写都不触发重画。
    @State private var recentMemo = RecentListMemo()
    /// 热力图卡当前画的年份。0 = 还没选过,读的时候折成"最近一个有数据的年份"
    /// (见 heatmapYearBinding)—— 有哪几年要等日桶同步落地才知道,定不到初始值上。
    @State private var heatmapYear = 0
    /// 歌手榜展开的那一行(歌手名),同一时间只展开一行。
    @State private var expandedArtist: String?
    /// 展开区点过「显示 10 首」的歌手。
    @State private var artistShowsTen: Set<String> = []
    /// 「最近记录」尾格的宽度:卡片里那份隐形的 `RecentTrailingWidthProbe` 量出来的,不低于保底宽度。
    @State private var recentTrailingWidth = recentRowTrailingMinWidth

    private var kind: ListeningChartKind {
        .init(rawValue: kindRaw) ?? .artists
    }
    private var period: ListeningChartPeriod {
        .init(rawValue: periodRaw) ?? .month
    }

    var body: some View {
        Group {
            switch selected {
            case .stats:
                // 间距跟页面的卡片间距(SettingsPage 的 14)一致;色光垫在两张卡共同的背后,见 12 章决策 63。
                VStack(spacing: 14) {
                    keyRejectedNotice
                    statsCard
                    recentCard
                }
                .background { LastfmGlassGlow() }
            case .chart:
                VStack(spacing: 14) {
                    keyRejectedNotice
                    // 只读请求被拒(要 Pro)时整段只留上面那张说明卡:榜单读不了,不画骨架、不画「加载失败 · 重试」。见 12 章决策 168。
                    if !stats.keyRejected {
                        ListeningChartCard(stats: stats, keys: .lastfm, expandedArtist: $expandedArtist, artistShowsTen: $artistShowsTen)
                    }
                }
                .background { LastfmGlassGlow() }
            case .onThisDay:
                // 足迹全靠读收听记录:被拒(要 Pro)时整段换成一句说明,不画方块、热力图和那年今日。见 12 章决策 168。
                if stats.keyRejected {
                    SettingsCard(cornerRadius: 18) {
                        LastfmFootprintNeedsProRow()
                    }
                    .background { LastfmGlassGlow() }
                } else {
                    ListeningFootprintView(stats: stats, keys: .lastfm, heatmapYear: $heatmapYear)
                }
            // 见 Tab.settings:内容由 AccountLinkingTab 画,这里只保持挂载不掉线。
            case .settings: EmptyView()
            }
        }
        // onAppear/.task 必须挂在**这整个 View**上,不能挂在 switch 里的某一张卡上——
        // 那样切 tab 就相当于把它卸载重挂,详见类型头注。
        //
        // 那年今日的数据只能靠这里的刷新去拉,挂在某一张卡上的话,那张卡不在视图层级里时整个区会停在
        // "一个请求都没发过"的骨架态(档案数字全是"—"、榜单永远骨架、快照文件不生成)。
        .onAppear {
            stats.refreshBaseline()
            // 榜单收起时不查(那是一次引擎进程+网络请求);展开那一下由
            // onChange 补上。「那年今日」照常查。
            if !chartCollapsed { stats.refreshChart(kind: kind, period: period) }
            stats.refreshOnThisDay()
            pageInput = "\(stats.recentPage)"
            stats.setChartAppLinksOnScreen(windowVisible)
        }
        .onDisappear { stats.setChartAppLinksOnScreen(false) }
        .onChange(of: windowVisible) { _, visible in stats.setChartAppLinksOnScreen(visible) }
        .onChange(of: stats.recentPage) { _, page in pageInput = "\(page)" }
        // 切回 App 时补刷一次。此前**只有** onAppear 和那个 120 秒的轮询
        // 两条路:设置窗口一直开着、人去干别的事再切回来,最坏要干等 120 秒才看到新数据,
        // 而"切回来"恰恰是最想看到活数据的那一刻。
        //
        // 不怕被点爆:`refreshBaseline` 开头就是 TTL 闸(baselineTTL 110s),频繁切换只是
        // 几次字典查找;也刻意**不传** force —— force 是"现在就刷"那颗按钮的
        // 语义,切窗口不是。
        // 用 NSApplication.didBecomeActiveNotification 而不是 scenePhase:这个 App 是
        // .accessory,全仓已有 8 处用的都是这个通知(见 SettingsView / LyricsManagerView),
        // 不为这一处另起一套。
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            stats.refreshBaseline()
            stats.refreshOnThisDay()
        }
        // 页面开着不该是一张死快照:每 2 分钟刷一轮档案数字和最近记录(服务侧
        // baselineTTL 同为 2 分钟,正好放行),recent 重新赋值触发重渲染,"6 小时前"
        // 这些相对时间跟着重算。
        //
        // 用 settingsPolling 而不是 .onReceive(Timer.publish(...)):后者的 publisher 内联在
        // body 里,每次重渲染都是新实例,SwiftUI 会掐掉旧订阅重新订阅,倒计时清零 ——
        // 这页重渲染一频繁 120 秒就永远数不满。settingsPolling 的循环跟视图在场与否走,不受重渲染影响;
        // 设置窗口看不见时整个停掉,重新看得见时先补一次(onAppear 已经刷过,首次不重复跑)。
        .settingsPolling(every: 120) {
            // 「那年今日」也在这里过一遍,专为**跨零点**:它只在 .onAppear 里拉过
            // 一次,而设置窗口开着不动时 .onAppear 不会再触发 —— 页面开到第二天
            // 就会一直挂着昨天那份。放在 recentPage 那道
            // guard 前面:翻到第二页看历史跟这张卡没有关系,不该把它一起冻住。
            //
            // 平时的开销是一次字典查找:服务侧同时判 TTL 和日历天,没跨天就直接
            // 早退,不会每 2 分钟真发一轮请求(那是三年 ×最多三页的量)。
            stats.refreshOnThisDay()
            // 本机封面兜底表:enrich 缓存自己变了(引擎解析出封面 / 同专辑
            // 预取)不伴随任何 Last.fm 响应,得单独在这里过一遍,否则那些行会一直
            // 灰着(见 refreshLocalCoversIfCacheChanged)。mtime 没变就是一次 stat。
            stats.refreshLocalCoversIfCacheChanged()
            // **这里原来有一道 `guard stats.recentPage == 1 else { continue }`,
            // 删掉了。** 原注释的理由是"只自动刷第一页:后面几页是历史,内容
            // 不会变,重拉一遍纯属打扰(正看着的那一屏被替换掉)"。那句话对**最近记录那
            // 一列**成立,但它把整条 `refreshBaseline` 一起早退了 —— 而那一次调用同时还
            // 刷着上面三个数字(今天/近 7 天/总 scrobble),那三个跟页码毫无关系。后果是
            // 用户翻到第 2 页之后停在那儿,这整张卡(含三个数字)就**再也不会自动更新**,
            // 而回到第 1 页只发生在 `RecentListensPanel.onDisappear`(卡片离开视图层级时)。
            // 现象正是这个:「一直停留在十几小时之前,直到我手动点击刷新
            // 才去刷新」—— 手动那颗按钮走 `refreshBaseline(force: true)`,直接绕过了这道
            // guard,所以只有它有效。
            //
            // 现在无条件调。`refreshBaseline` 内部请求的本来就是**当前这一页**
            // (`let requestedPage = recentPage`),所以不会把人从第 5 页弹回第 1 页;
            // 代价是停在历史页时那一屏可能被"当前真实的第 5 页"替换掉 —— 而那只会在
            // **确实有新打卡、页边界移动了**的时候发生,那种时候显示移动后的内容比继续
            // 端着一份陈快照更接近事实。用"永远不会静默冻住"换"历史页可能被原地刷新",
            // 这个取舍是有意的,别再把 guard 加回来。
            stats.refreshBaseline()
        }
    }

    /// 最近记录每行的封面边长与圆角、行的上下内边距。历史行和实时行(LiveScrobbleRow)共用,两种行必须一样大,
    /// 「第 N 次收听」那一列才对齐;展开的明细行往里缩的也是这一个封面宽。
    static let recentCoverSize: CGFloat = 30
    static let recentCoverRadius: CGFloat = 7
    static let recentRowVerticalPadding: CGFloat = 6

    /// 「最近记录」翻页器页码输入框的宽度:按总页数的位数,每位 7.5pt,至少 4 位(30pt)。
    static func pageInputWidth(totalPages: Int) -> CGFloat {
        CGFloat(max(4, String(max(totalPages, 1)).count)) * 7.5
    }

    // MARK: - 三个数字

    /// 读接口用不了时统计卡填本机数(跟最近记录卡同一个判据):今天、近 7 天数本机已上传的,总数没有本机来源、保持「—」。见 12 章决策 122。
    private var localStats: Bool { LastfmLocalRecent.source(readsBlocked: stats.keyRejected) == .local }

    private var statsCard: some View {
        SettingsCard(cornerRadius: 18) {
            HStack(spacing: 0) {
                if localStats {
                    statCell(count: localRecent.counts?.today, label: L10n.t("今天"))
                    Divider().padding(.vertical, 10)
                    statCell(count: localRecent.counts?.week, label: L10n.t("近 7 天"))
                } else {
                    statCell(value: stats.overview?.today, label: L10n.t("今天"))
                    Divider().padding(.vertical, 10)
                    // 跟待机页那个「近 7 天」用**同一个口径**(自然日对齐,见
                    // IdleListeningStats.lastSevenDays)—— 两处显示同一个名字的数字,
                    // 算法必须一致,否则用户在设置页和待机页会看到两个不同的「近 7 天」。
                    statCell(value: weekValue, label: L10n.t("近 7 天"))
                }
                Divider().padding(.vertical, 10)
                statCell(value: localStats ? nil : stats.overview?.total, label: L10n.t("总 Scrobble"))
            }
            // 首次连接的后台引导同步。数字/最近记录本身不依赖这轮扫描
            // (轻请求,见 LastfmStatsService 的说明),这里只是说明"热力图/次数合并
            // 还在补全中",不是遮挡整卡的阻塞态。total > 3 跟 syncHistoryIfNeeded 里
            // dailySyncProgress 的既有分界线一致,日常 1-3 页 top-up 不弹这行字。
            if case .syncing(let page, let total) = stats.bootstrapState, total > 3 {
                CardDivider()
                // 疑问是"大概要多久、要不要加进度":这轮扫描本来就有页码
                // (bootstrapState 从 syncHistoryIfNeeded 逐页更新),之前这里只显示一句
                // 通用文案、把页码丢在一边——待机页(IdleStandbyView.syncNote)早就在用
                // 同一个状态画"首次同步历史中（N/M 页）",这里改成同一句、同一个 key,
                // 不是新造一条文案。
                Text(String(format: L10n.t("首次同步历史中（%1$@/%2$@ 页）"), "\(page)", "\(total)"))
                    .font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            // 只在**手上什么都没有**时画失败态。有快照/上一轮数据在显示时,一次
            // 超时不该让这张卡长出一行「重试」——本机链路 16% 超时,设置页常开时这行会反复
            // 冒出来又消失;失败的观感交给最近记录卡头那处"N 分钟前更新"变暗 + 小图标。
            // 读接口用不了时重试也拿不到,不画。
            if stats.baselineFailed, stats.overview == nil, !localStats {
                CardDivider()
                Self.retryRow { stats.refreshBaseline() }
            }
        }
    }

    /// 「近 7 天」的数值,跟待机页、菜单栏面板读同一份(`LastfmStatsService.lastSevenDaysCount`,自然日对齐、
    /// 跟环比百分比同源;首次全量同步期间退回 API 值)。
    private var weekValue: Int? { stats.lastSevenDaysCount }

    private func statCell(value: Int?, label: String) -> some View {
        statCell(text: value.map { $0.formatted() }, label: Text(label).font(.caption).foregroundStyle(.secondary))
    }

    /// 本机数那一格:标签后挂「本机」小标签;本机记录到了上限、窗口里可能更多时写成「200+」。
    private func statCell(count: LastfmLocalRecent.Count?, label: String) -> some View {
        statCell(text: count.map { $0.value.formatted() + ($0.atLeast ? "+" : "") },
                 label: LastfmLocalStatLabel(text: label, font: .caption))
    }

    private func statCell(text: String?, label: some View) -> some View {
        VStack(spacing: 2) {
            Text(text ?? "—")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(text == nil ? .secondary : .primary)
            label
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    // MARK: - 榜单

    /// 榜单行、最近记录行和实时行的右键菜单:只放能直接进 App 的(Apple Music / Spotify / KKBOX 打开,Kaset / QQ 音乐播放;
    /// 链接来自本机歌词缓存,没装的播放器不列)。落到浏览器的平台页不放;一项都没有的行不弹菜单。`artistName` 只在歌手行取歌手页时用。
    /// `track` 是歌曲行的歌名歌手:洛雪按歌名歌手自己搜,不要缓存里的链接,装了就给「播放」「稍后播放」两项(`LXMusicLinks`);
    /// 「稍后播放」的那首另记下来给引擎预解析(`LXMusicPlayLater`)。`search` 是歌手、专辑行在洛雪里搜的字,装了就给「搜索」。
    @ViewBuilder
    static func appLinksMenu(_ links: ChartAppLinks?, artistName: String, track: LXMusicLinks.Track? = nil,
                             search: String? = nil) -> some View {
        if let url = links?.appleMusic {
            Button(L10n.t("在 Apple Music 中打开"), systemImage: "arrow.up.forward.app") { Self.openInMusic(url) }
        } else if let url = links?.artistPages?.appleMusic {
            Button(L10n.t("在 Apple Music 中打开"), systemImage: "arrow.up.forward.app") { Self.openInMusic(url) }
        } else if let links, links.artistMBID != nil || links.artistAlbum != nil {
            Button(L10n.t("在 Apple Music 中打开"), systemImage: "arrow.up.forward.app") {
                Self.openArtistInMusic(name: artistName, mbid: links.artistMBID, album: links.artistAlbum)
            }
        }
        if let url = links?.spotify ?? links?.artistPages?.spotify, Self.isInstalled(.spotify) {
            Button(String(format: L10n.t("在 %@ 中打开"), "Spotify"), systemImage: "arrow.up.forward.app") { SpotifyReveal.open(url) }
        } else if let mbid = links?.artistMBID, Self.isInstalled(.spotify) {
            Button(String(format: L10n.t("在 %@ 中打开"), "Spotify"), systemImage: "arrow.up.forward.app") { Self.openArtistInSpotify(mbid: mbid) }
        }
        if let url = links?.kkbox, Self.isInstalled(.kkbox) {
            Button(String(format: L10n.t("在 %@ 中打开"), "KKBOX"), systemImage: "arrow.up.forward.app") { ExternalOpener.open(url) }
        }
        // Kaset 只有「从这首开始放」一种外部入口(会换掉它当前的队列),所以写「播放」不写「打开」。
        if let url = links?.kaset, Self.isInstalled(.kaset) {
            Button(String(format: L10n.t("在 %@ 中播放"), "Kaset"), systemImage: "play") { ExternalOpener.open(url) }
        }
        // Pear Desktop 经本机接口插在当前这首后面(「播放」再按一次下一首),不换掉它的队列;只在它开着、接口能用时出。
        if let pear = Self.pearTarget(links: links, track: track) {
            Button(String(format: L10n.t("在 %@ 中播放"), PlaybackPlayer.pearDesktop.displayName), systemImage: "play") { Self.playInPear(pear, now: true) }
            Button(String(format: L10n.t("添加到 %@ 的稍后播放"), PlaybackPlayer.pearDesktop.displayName), systemImage: "text.line.last.and.arrowtriangle.forward") {
                Self.playInPear(pear, now: false)
            }
        }
        // QQ 音乐同样只有「播放这一首」一种外部入口,点击时才去查链接要的数字歌曲 ID。
        if let mid = links?.qqSongMID, Self.isInstalled(.qqMusic) {
            Button(String(format: L10n.t("在 %@ 中播放"), PlaybackPlayer.qqMusic.displayName), systemImage: "play") { Self.playInQQMusic(mid: mid) }
        }
        if let track, Self.isInstalled(.lxMusic),
           let play = LXMusicLinks.searchPlayURL(track, playLater: false),
           let later = LXMusicLinks.searchPlayURL(track, playLater: true) {
            Button(String(format: L10n.t("在 %@ 中播放"), PlaybackPlayer.lxMusic.displayName), systemImage: "play") { ExternalOpener.open(play) }
            Button(String(format: L10n.t("添加到 %@ 的稍后播放"), PlaybackPlayer.lxMusic.displayName), systemImage: "text.line.last.and.arrowtriangle.forward") {
                Self.openInBackground(later)
                Task.detached(priority: .utility) { LXMusicPlayLater.record(track) }
            }
        }
        if let search, Self.isInstalled(.lxMusic), let url = LXMusicLinks.searchURL(keywords: search) {
            Button(String(format: L10n.t("在 %@ 中搜索"), PlaybackPlayer.lxMusic.displayName), systemImage: "magnifyingglass") { ExternalOpener.open(url) }
        }
    }

    /// 歌曲榜一行的歌名歌手(给洛雪那两项用);专辑榜、歌手榜不给。
    fileprivate static func lxTrack(kind: LastfmStatsService.ChartKind, entry e: LastfmStatsService.ChartEntry) -> LXMusicLinks.Track? {
        kind == .tracks ? LXMusicLinks.Track(title: e.name, artist: e.detail) : nil
    }

    /// 歌手榜、专辑榜一行在洛雪里搜什么:歌手名;专辑名加歌手名。歌曲榜不给(它有「播放」那两项)。
    fileprivate static func lxSearch(kind: LastfmStatsService.ChartKind, entry e: LastfmStatsService.ChartEntry) -> String? {
        switch kind {
        case .artists: return e.name
        case .albums: return [e.name, e.detail].filter { !$0.isEmpty }.joined(separator: " ")
        case .tracks: return nil
        }
    }

    /// 交给播放器、不把它带到前台:「稍后播放」不打断正在放的,用户也不用切过去。
    private static func openInBackground(_ url: URL) {
        ExternalOpener.open(url, activates: false)
    }

    static func appLinksHaveMenu(_ links: ChartAppLinks?, track: LXMusicLinks.Track? = nil, search: String? = nil) -> Bool {
        if track != nil || search != nil, Self.isInstalled(.lxMusic) { return true }
        if pearTarget(links: links, track: track) != nil { return true }
        guard let links else { return false }
        return links.appleMusic != nil || links.artistAlbum != nil || links.artistMBID != nil
            || links.artistPages?.appleMusic != nil
            || ((links.spotify ?? links.artistPages?.spotify) != nil && Self.isInstalled(.spotify))
            || (links.kkbox != nil && Self.isInstalled(.kkbox))
            || (links.kaset != nil && Self.isInstalled(.kaset))
            || (links.qqSongMID != nil && Self.isInstalled(.qqMusic))
    }

    /// 在 Pear Desktop 里放哪一首:缓存里有 YouTube Music 链接就用它的 videoId,没有就按歌名歌手搜。它没开着、接口不能用、
    /// 两样都没有时 nil(菜单不出这两项)。
    fileprivate static func pearTarget(links: ChartAppLinks?, track: LXMusicLinks.Track?)
        -> (videoID: String?, title: String, artist: String)? {
        guard Self.isInstalled(.pearDesktop), PearDesktopAPI.shared.canControl() else { return nil }
        let videoID = PearDesktopAPI.videoID(fromLink: links?.kaset)
        guard videoID != nil || track != nil else { return nil }
        return (videoID, track?.title ?? "", track?.artist ?? "")
    }

    fileprivate static func playInPear(_ target: (videoID: String?, title: String, artist: String), now: Bool) {
        Task.detached(priority: .userInitiated) {
            guard !PearDesktopAPI.shared.playOrQueue(videoID: target.videoID, title: target.title, artist: target.artist, now: now) else { return }
            await MainActor.run { NSSound.beep() }
        }
    }

    /// 装没装这个播放器,按 bundle id 记 30 秒:榜单每一行渲染都要问(Top 50 时一次渲染最多上百次),而整张卡
    /// 订阅了整个 LastfmStatsService,封面 / 头像每补一批都会整卡重算。装 / 卸一个播放器最多晚半分钟反映到右键菜单上。
    private static var installedCache: [String: (installed: Bool, at: Date)] = [:]

    private static func isInstalled(_ player: PlaybackPlayer) -> Bool {
        let id = player.bundleIdentifier
        if let hit = installedCache[id], Date().timeIntervalSince(hit.at) < 30 { return hit.installed }
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
        installedCache[id] = (installed, Date())
        return installed
    }

    /// music:// 深链交给 Music.app。Music 没在跑时直接 open 会被冷启动吞掉、停在上次的页面,先把它拉起来。
    private static func openInMusic(_ url: URL) {
        Task {
            await MusicAutomationPermission.ensureMusicAppRunning()
            ExternalOpener.open(url)
        }
    }

    /// Apple Music 歌手页:先用 MusicBrainz 上登记的歌手页;没有再取缓存里这位歌手一张专辑的 Apple Music 页面,
    /// 从署名里挑出歌手 ID。两条都只连 musicbrainz.org / music.apple.com,不依赖 iTunes Search(见 12 章)。取不到就响一声。
    private static func openArtistInMusic(name: String, mbid: String?, album: AlbumEditorialNotes.AlbumRef?) {
        Task.detached(priority: .userInitiated) {
            var url: URL?
            if let mbid { url = await ArtistPageCache.pages(mbid: mbid)?.appleMusic }
            if url == nil, let album {
                let storefronts = AlbumEditorialNotes.storefronts(region: Locale.current.region?.identifier,
                                                                  linkStorefront: album.storefront)
                if case .found(let page, let storefront) = await AlbumEditorialNotes.fetchAlbumPage(
                    albumID: album.id, storefronts: storefronts),
                   let artist = AlbumEditorialNotes.pickArtist(page.artists, localArtist: name) {
                    url = MusicCatalogSearch.musicSchemeURL(
                        AlbumEditorialNotes.artistPageURL(artistID: artist.id, storefront: storefront)?.absoluteString)
                }
            }
            guard let url else {
                await MainActor.run { NSSound.beep() }
                return
            }
            await MusicAutomationPermission.ensureMusicAppRunning()
            await MainActor.run { ExternalOpener.open(url) }
        }
    }

    /// 在 QQ 音乐里放这首:按 songmid 查到数字歌曲 ID,拼成 `qqmusicmac://` 交给 QQ 音乐。查不到就响一声。
    private static func playInQQMusic(mid: String) {
        Task {
            guard let song = await QQSongIDCache.song(mid: mid), let url = QQSongPlayLink.playURL(song) else {
                NSSound.beep()
                return
            }
            await launchQQMusicIfNeeded()
            ExternalOpener.open(url)
        }
    }

    /// QQ 音乐没开着时先在后台启动它,等启动完成再过 2 秒才发链接。链接别跟着启动一起送进去:那样它报给系统的
    /// 正在播放只有歌名、没有歌手和时长,见 12 章决策 21。
    private static func launchQQMusicIfNeeded() async {
        let id = PlaybackPlayer.qqMusic.bundleIdentifier
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        guard let app = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config) else { return }
        let deadline = Date().addingTimeInterval(10)
        while !app.isFinishedLaunching, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
    }

    /// Spotify 歌手页:MusicBrainz 上登记的 Spotify 歌手 ID,经 SpotifyReveal.open 交给 Spotify 客户端。取不到就响一声。
    private static func openArtistInSpotify(mbid: String) {
        Task {
            if let url = await ArtistPageCache.pages(mbid: mbid)?.spotify {
                SpotifyReveal.open(url)
            } else {
                NSSound.beep()
            }
        }
    }

    /// Last.fm 的实体页地址。路径段里的 "/" 必须转义 —— 专辑名里带斜杠(The Hits/The
    /// B-Sides)会把路径切开;urlPathAllowed 本身放行 "/",要从集合里挖掉。
    static func lastfmURL(kind: LastfmStatsService.ChartKind, entry: LastfmStatsService.ChartEntry) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        func enc(_ s: String) -> String? { s.addingPercentEncoding(withAllowedCharacters: allowed) }
        switch kind {
        case .artists:
            guard let a = enc(entry.name) else { return nil }
            return URL(string: "https://www.last.fm/music/\(a)")
        case .albums:
            guard let a = enc(entry.detail), let al = enc(entry.name) else { return nil }
            return URL(string: "https://www.last.fm/music/\(a)/\(al)")
        case .tracks:
            guard let a = enc(entry.detail), let t = enc(entry.name) else { return nil }
            return URL(string: "https://www.last.fm/music/\(a)/_/\(t)")
        }
    }

    static func trackURL(artist: String, title: String) -> URL? {
        lastfmURL(kind: .tracks, entry: .init(rank: 0, name: title, detail: artist, playcount: 0, imageURL: nil))
    }

    static func stableColor(for name: String) -> Color {
        var hash: UInt32 = 5381
        for u in name.unicodeScalars { hash = hash &* 33 &+ u.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.62)
    }

    // MARK: - 最近记录

    /// 读接口能用时列 Last.fm 的最近记录,能用的 key 只读请求都被拒时列本机上传的记录(`LastfmLocalRecent.source`)。见 12 章决策 121。
    @ViewBuilder
    private var recentCard: some View {
        switch LastfmLocalRecent.source(readsBlocked: stats.keyRejected) {
        case .lastfm: lastfmRecentCard
        case .local: localRecentCard
        }
    }

    private var lastfmRecentCard: some View {
        SettingsCard(cornerRadius: 18) {
            Self.collapsibleHeader(icon: "clock", title: L10n.t("最近记录"),
                              collapsed: $recentCollapsed, fixedTitle: true) {
                if let at = stats.recentUpdatedAt {
                    // 这一页的数据是轮询来的(远端会话 45 秒一轮、否则两分钟),标一下它
                    // 是什么时候的,免得看着一个不动的列表猜是不是卡住了。
                    //
                    // 上一轮刷新失败但手上有内容时,失败的观感就只在这里:文字变暗 + 一个小叹号,
                    // 悬停说明"显示的是缓存"。不弹整行「重试」——列表明明在,
                    // 说"失败"是吓人;而"这份内容是几分钟前的"才是用户真正需要知道的。
                    HStack(spacing: 3) {
                        if stats.baselineFailed {
                            Image(systemName: "exclamationmark.circle").font(.system(size: 9)).accessibilityHidden(true)
                        }
                        Text(String(format: L10n.t("%@更新"), Self.coarseRelative(at)))
                    }
                    .font(.caption)
                    .foregroundStyle(stats.baselineFailed ? .tertiary : .secondary)
                    .help(stats.baselineFailed
                          ? String(format: L10n.t("上次刷新失败，当前显示 %@ 的内容"), Self.absolute(at))
                          : String(format: L10n.t("上次刷新：%@"), Self.absolute(at)))
                }
                // 手动刷新。轮询最慢要等两分钟,而"刚听完一首歌想立刻看到它"正是这张卡
                // 最常见的用法 —— 干等不如给一颗按钮。
                //
                // 必须传 force:true。refreshBaseline 开头就是 `guard fresh(...) == false`,
                // 不传的话"刚拉过"会让它直接早退,按了等于没按 —— 而这恰恰是手动刷新最常
                // 发生的情形(用户就是因为刚才那次没带出新内容才来点它)。
                if recentRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        recentRefreshing = true
                        stats.refreshBaseline(force: true)
                        LastfmLovedTracks.shared.refreshIfNeeded(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11))
                    }
                    .buttonStyle(.glassIcon())
                    .foregroundStyle(.secondary)
                    .iconButtonName(L10n.t("立即刷新"))
                }
            }
            if !recentCollapsed {
            CardDivider()
            if stats.recent.isEmpty {
                if stats.baselineFailed {
                    Self.retryRow { stats.refreshBaseline() }
                } else {
                    Self.placeholderRow(L10n.t("暂无 Scrobble 记录"))
                }
            } else {
                // LazyVStack:展开到 100 行时行视图和封面按需实例化,不一口气全建
    // (发散采纳)。
                LazyVStack(spacing: 0) {
                    // 实时行说的是"此刻正在记录什么",只属于第一页;翻到历史页时它跟着
                    // 出现会很怪(那一屏讲的是几小时前的事)。
                    if stats.recentPage == 1 {
                        LiveScrobbleRow()
                    }
                    // 被实时行吸收的那一行(= 当前这次播放的中途 scrobble)不再单独显示,
                    // 见 LastfmStatsService.liveAbsorbedRecentID。注意只在渲染时跳过、
                    // 不从次数的换算里剔除(见 recentRuns) —— 它下面的同曲历史行算"第几次"仍要
                    // 把它数进去。
                    // 连续听同一首的几行折成一组(RecentRepeatRuns)。分组在剔除被实时行吸收的那一行
                    // **之后**做:看的是用户实际看到的相邻关系。
                    ForEach(recentRuns) { run in
                        if run.entries.count == 1 {
                            historyRow(run.entries[0])
                        } else {
                            let expanded = expandedRuns.contains(run.id)
                            historyRow(run.entries[0], repeatCount: run.entries.count, expanded: expanded) {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    if expanded { expandedRuns.remove(run.id) } else { expandedRuns.insert(run.id) }
                                }
                            }
                            if expanded {
                                ForEach(run.entries.dropFirst(), id: \.track.id) { entry in
                                    historyRow(entry, indented: true)
                                }
                            }
                        }
                    }
                    // 翻页(取代原来的"显示更多"一路展开):一路展开会把这一卡
                    // 撑到上百行 —— 整页越滚越长、每次刷新还要给上百首查播放次数,而看历史
                    // 本来就是翻页的事。
                    if stats.recentTotalPages > 1 {
                        // 两颗箭头夹着页码居中成一组;翻页中的转圈挂在组的右边,不挤动页码。
                        HStack(spacing: 10) {
                            pagerButton(systemImage: "chevron.left", label: L10n.t("上一页"),
                                        enabled: stats.recentPage > 1) {
                                stats.goToPage(stats.recentPage - 1)
                            }
                            // 页码可直接输入:一千多页只靠上/下一页翻不动。
                            // 回车提交,越界/乱输由 goToPage 夹到合法范围,再由 onChange 同步回来。
                            HStack(spacing: 5) {
                                Text(L10n.t("第")).font(.caption).foregroundStyle(.secondary)
                                // 跟两边 26pt 的玻璃小圆钮同高。宽度按总页数的位数,4 位以内 30pt:5 位页码(20 万条以上)
                                // 在 30pt 里放不下(见 12 章决策 125)。
                                TextField("", text: $pageInput)
                                    .accessibilityLabel(L10n.t("第"))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.center)
                                    .frame(width: Self.pageInputWidth(totalPages: stats.recentTotalPages))
                                    .settingsGlassTextField()
                                    .disabled(stats.recentPaging)
                                    .onSubmit { submitPageInput() }
                                Text(String(format: L10n.t("/ %@ 页"), stats.recentTotalPages.formatted()))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .overlay(alignment: .trailing) {
                                if stats.recentPaging {
                                    ProgressView().controlSize(.small).offset(x: 24)
                                }
                            }
                            pagerButton(systemImage: "chevron.right", label: L10n.t("下一页"),
                                        enabled: stats.recentPage < stats.recentTotalPages) {
                                stats.goToPage(stats.recentPage + 1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                    }
                }
                .padding(.vertical, 5)
                // 尾格宽度:垫一份隐形的量宽视图,量出这一格在当前语言下最宽能有多宽,每一行都按它画。
                .environment(\.recentTrailingWidth, recentTrailingWidth)
                .background(alignment: .topTrailing) {
                    RecentTrailingWidthProbe(times: Self.relativeSamples())
                }
                .onPreferenceChange(RecentTrailingWidthKey.self) { recentTrailingWidth = max(recentRowTrailingMinWidth, $0) }
            }
            }
        }
        // refreshBaseline 没有完成回调,靠观察它的两个出口关掉转圈:成功会更新
        // recentUpdatedAt,失败会置 baselineFailed,两者必居其一(见 recentRefreshing 注释)。
        .onChange(of: stats.recentUpdatedAt) { _, _ in recentRefreshing = false }
        .onAppear { LastfmLovedTracks.shared.refreshIfNeeded() }
        .onChange(of: stats.baselineFailed) { _, failed in if failed { recentRefreshing = false } }
    }

    /// 本机上传的记录:已收下的和待重发的,按时刻倒序、每页条数同 Last.fm 那份。没有次数、喜欢和实时行(那几样都要读接口)。
    private var localRecentCard: some View {
        SettingsCard(cornerRadius: 18) {
            // 来源说明放尾部,跟 Last.fm 那份的「N 分钟前更新」同一个位置和字号。
            Self.collapsibleHeader(icon: "clock", title: L10n.t("最近记录"), collapsed: $recentCollapsed, fixedTitle: true) {
                Text(L10n.t("本机上传的收听"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !recentCollapsed {
                CardDivider()
                if localRecent.rows.isEmpty {
                    if localRecent.loaded {
                        Self.placeholderRow(L10n.t("暂无本机上传记录"))
                    } else {
                        Color.clear.frame(height: 56)
                    }
                } else {
                    let paged = LastfmLocalRecent.page(localRecent.rows, page: localPage, pageSize: LastfmStatsService.recentPageSize)
                    LazyVStack(spacing: 0) {
                        ForEach(paged.rows) { localRow($0) }
                        if paged.totalPages > 1 {
                            HStack(spacing: 10) {
                                localPagerButton(systemImage: "chevron.left", label: L10n.t("上一页"), enabled: paged.page > 1) {
                                    localPage = paged.page - 1
                                }
                                Text(verbatim: "\(paged.page) / \(paged.totalPages)")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                localPagerButton(systemImage: "chevron.right", label: L10n.t("下一页"),
                                                 enabled: paged.page < paged.totalPages) {
                                    localPage = paged.page + 1
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                        }
                    }
                    .padding(.vertical, 5)
                    .environment(\.recentTrailingWidth, recentTrailingWidth)
                    .background(alignment: .topTrailing) {
                        RecentTrailingWidthProbe(times: Self.relativeSamples())
                    }
                    .onPreferenceChange(RecentTrailingWidthKey.self) { recentTrailingWidth = max(recentRowTrailingMinWidth, $0) }
                }
            }
        }
        .settingsPolling(every: 5, runsOnAppear: true) { localRecent.refresh() }
    }

    /// 本机记录的一行:封面(本机缓存)、歌名、歌手、待重发标记、相对时间。点一下开 Last.fm 上这首歌的页面。
    private func localRow(_ row: LastfmLocalRecent.Row) -> some View {
        HStack(spacing: 10) {
            CachedImage(url: localRecent.displayCoverURL(for: row)) {
                RoundedRectangle(cornerRadius: Self.recentCoverRadius).fill(.quaternary)
            }
            .frame(width: Self.recentCoverSize, height: Self.recentCoverSize)
            .clipShape(RoundedRectangle(cornerRadius: Self.recentCoverRadius))
            let shown = ScrobbleRewriteDisplay.display(artist: row.artist, title: row.title)
            VStack(alignment: .leading, spacing: 0) {
                Text(shown.title).font(.system(size: 13)).lineLimit(1)
                Text(shown.artist).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if row.status == .pending {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .help(L10n.t("等待重发"))
                    .accessibilityLabel(L10n.t("等待重发"))
            }
            RecentRowTrailingCell {
                Text(Self.relative(row.date))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .help(Self.absolute(row.date))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Self.recentRowVerticalPadding)
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = Self.trackURL(artist: row.artist, title: row.title) { ExternalOpener.open(url) }
        }
        .keyboardPressable {
            if let url = Self.trackURL(artist: row.artist, title: row.title) { ExternalOpener.open(url) }
        }
        .rowHoverHighlight()
    }

    /// 本机记录的翻页钮,样子同 `pagerButton`,不看服务的翻页状态。
    private func localPagerButton(systemImage: String, label: String,
                                  enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .settingsCardBackground(cornerRadius: 13)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!enabled)
    }

    /// 历史行:API 返回的 nowplaying 行(date 为 nil)丢掉 —— 那首歌由上面的实时行负责,
    /// 无论它在本机还是别的设备上放(见 LiveScrobbleRow.live 的两条分支);它还没结束、
    /// 也还没拿到 scrobble 时间,混进"最近记录"里会是一条没有时间的怪行。
    private var recentHistory: [LastfmStatsService.RecentTrack] {
        stats.recent.filter { $0.date != nil }
    }

    /// 最近记录的每一行 + 那一次是这首歌的第几次,按「连续同一首」分好组。
    ///
    /// 服务给的是**当前总数**(userplaycount,已含这一次),不是"那一刻是第几次"。换算:
    /// 当前总数 − 比这一行**更新**的同曲收听次数。列表是最近 N 条、按时间倒序,所以比
    /// 这一行更新的同曲收听必然也在这个窗口里,这个减法在窗口内精确、不需要额外请求。
    ///
    /// 正在播放那条不参与:它还没被 scrobble,不在 userplaycount 里(实时行自己 +1)。
    ///
    /// 换算本体 **下沉到 Core**(`RecentPlayOrdinal.ordinals`):停播页的
    /// 「最近听过」是第二个消费方,而这段里有两把不同的尺子(取总数用 playCountKey、数
    /// 「更新的同曲收听」用 PlayCountFold.familyKey 的折叠族),复制一份就等于把用户
    /// 报的「第 15 次听下面紧跟第 21 次听」的成因复制一份。细节与理由见那边的注释。
    ///
    /// 第 2 页起要减掉前几页里更新的同曲收听;前几页拼不齐时这一页不显示次数(见 precedingRecentRows)。
    /// 被实时行吸收的那一行不显示,但它下面的同曲历史行算"第几次"仍要把它数进去,所以只在分组时剔除。
    /// 分组在剔除之后做:看的是用户实际看到的相邻关系。
    /// 总数经 `ordinalPlayCountTotal` 取:已知少算、正在重取的那几格先不显示次数,不先显示偏小的数再跳。
    ///
    /// 每次重画都会读到这里,结果交给 `recentMemo` 按输入记住:输入没变(含别名表的版本号)就不再过 `familyKey`。见 12 章决策 105。
    /// id 取组里最新那一行的 id —— 新 scrobble 进来时下标全体后移,拿下标当 id 会让整张列表被当成替换
    /// (滚动位置被顶回去,见 RecentTrack.dup)。
    private var recentRuns: [RecentRun] {
        let history = recentHistory
        let absorbed = stats.liveAbsorbedRecentID
        let result = recentMemo.result(
            rows: history.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            rowTotals: history.map { stats.ordinalPlayCountTotal(artist: $0.artist, title: $0.title) },
            preceding: stats.precedingRecentRows()?.filter { $0.date != nil }.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            hidden: history.map { $0.id == absorbed })
        return result.groups.map { group in
            RecentRun(entries: group.map { (track: history[$0], count: result.counts[$0]) })
        }
    }

    fileprivate struct RecentRun: Identifiable {
        let entries: [(track: LastfmStatsService.RecentTrack, count: Int?)]
        var id: String { entries[0].track.id }
    }

    /// 最近记录的一行。
    /// - Parameters:
    ///   - repeatCount: 非 nil = 这一行是折叠组的组头(组里最新那一次),歌名后面挂「×N」,点它展开/收起。
    ///   - indented: 展开后组里较早的那几次,往里缩一格,读得出是上面那一行的明细。
    @ViewBuilder
    private func historyRow(_ entry: (track: LastfmStatsService.RecentTrack, count: Int?),
                            repeatCount: Int? = nil, expanded: Bool = false, indented: Bool = false,
                            onToggle: (() -> Void)? = nil) -> some View {
        let t = entry.track
        // 整行 = 打开 Last.fm 上这首歌的页面;「第 N 次听」那一格是自己的按钮(弹合并
        // 明细)。所以整行不再是 Button:Button 会吞掉 label 里一切内嵌
        // 控件的点击(见 collapsibleHeader 那个 "?" 的注释),改成容器 onTapGesture +
        // 内嵌 Button —— SwiftUI 里子视图的手势优先,点数字弹明细、点别处开网页。
        HStack(spacing: 10) {
            // 封面走三级兜底(自带 → getinfo 纠正 → 同专辑兄弟),理由见
            // LastfmStatsService.coverURL(for:)
            CachedImage(url: stats.coverURL(for: t)) {
                RoundedRectangle(cornerRadius: Self.recentCoverRadius).fill(.quaternary)
            }
            .frame(width: Self.recentCoverSize, height: Self.recentCoverSize)
            .clipShape(RoundedRectangle(cornerRadius: Self.recentCoverRadius))
            RecentRowNameColumn(shown: ScrobbleRewriteDisplay.display(artist: t.artist, title: t.title),
                                repeatCount: repeatCount, expanded: expanded,
                                onToggle: onToggle, onOpen: Self.trackURL(artist: t.artist, title: t.title).map { url in
                                    { ExternalOpener.open(url) }
                                })
            Spacer()
            // 次数没解析出来时它自己画 `···` 占位(安静的,不转、不闪):不是没有,
            // 是还没查到——不给占位的话,翻到新页这里会空一截,看着像坏了。已确定
            // 没有次数的曲目连占位都不给:给了的话,这类曲目会永远挂着占位,
            // 变成一个说谎的"正在加载"。
            RecentLoveHeart(artist: t.artist, title: t.title)
            PlayCountBadge(
                artist: t.artist, title: t.title, count: entry.count,
                unavailable: stats.isPlayCountUnavailable(artist: t.artist, title: t.title),
                anchorDate: t.date,
                expectedTotal: stats.trackPlayCounts[
                    LastfmStatsService.playCountKey(artist: t.artist, title: t.title)])
            if let date = t.date {
                // 跟实时行的状态格是同一种尾格,「第 N 次听」那一列才在两种行之间对齐(见 RecentRowTrailingCell)。
                RecentRowTrailingCell {
                    Text(Self.relative(date))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        // 相对时间悬停给精确时刻 —— "1 小时前"想核对到分钟时不用去网站查
                        .help(Self.absolute(date))
                }
            }
        }
        // 明细行往里缩一个封面宽,读得出是上面组头的展开。
        .padding(.leading, indented ? 14 + Self.recentCoverSize : 14)
        .padding(.trailing, 14)
        .padding(.vertical, Self.recentRowVerticalPadding)
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = Self.trackURL(artist: t.artist, title: t.title) { ExternalOpener.open(url) }
        }
        .keyboardPressable {
            if let url = Self.trackURL(artist: t.artist, title: t.title) { ExternalOpener.open(url) }
        }
        .rowHoverHighlight()
        .trackAppLinksMenu(stats.trackAppLinks(artist: t.artist, title: t.title), title: t.title, artist: t.artist, album: t.album)
    }

    // MARK: - 小件

    /// 提交页码输入:非数字/越界都交给 goToPage 夹,夹完由 onChange 把框里的值同步成
    /// 真正生效的那一页 —— 用户看到的永远是"实际在第几页",不会停在一个没生效的数字上。
    private func submitPageInput() {
        let raw = Int(pageInput.trimmingCharacters(in: .whitespaces)) ?? stats.recentPage
        let target = max(1, min(raw, max(stats.recentTotalPages, 1)))
        // 先把框里的值订正成"实际会生效的那一页"再决定跳不跳:输 0 或超出总页数时,
        // 夹完可能正好等于当前页,那样 goToPage 会直接返回、onChange 也不会触发,
        // 框里就会一直挂着那个根本没生效的数字。
        pageInput = "\(target)"
        guard target != stats.recentPage else { return }
        stats.goToPage(target)
    }

    /// 粗到分钟的相对时间。不到一分钟一律说"刚刚" —— 这行字每次刷新都会重算,秒级
    /// 精度会让它一直跳数字(28 秒→45 秒→刚过 1 分…),而"上次刷新是多久以前"本来也
    /// 不需要精确到秒。要精确时刻的话 tooltip 里有。
    static func coarseRelative(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? L10n.t("刚刚") : relative(date)
    }

    /// 卡片折叠表头。左半(图标+标题+副标题+箭头)整块可点,尾部控件只在展开时出现 ——
    /// 收起来之后分段选择器既看不到内容也改不了什么,留着只是噪音。
    ///
    /// 刻意不复用 SettingsRow:那个组件的整行不可点(它的尾部本来就放交互控件,再套一层
    /// Button 会把控件的点击吞掉)。这里手搭,但尺寸全部取自 SettingsRowMetrics,跟同一页
    /// 其它卡的图标列/文字起点/内边距严格对齐。
    /// - Parameter fixedTitle: true = 标题按原尺寸排、不缩字号(本机记录那张卡:缩放时在有行 / 空着两态之间会被压到最小字号,
    ///   见 12 章决策 121)。
    /// - Parameter help: 非 nil 时在折叠箭头后面挂一个 "?",悬停 0.5 秒或点一下弹出说明。
    ///   这个 "?" 必须留在折叠按钮**外面**——放进 Button 的 label 里点它只会折叠卡片,
    ///   Button 会吃掉 label 内部的 tap,说明根本弹不出来。为此 label 里那个撑满宽度的
    ///   Spacer 也要一并挪出来(否则 "?" 会被顶到最右边、离标题十万八千里),代价是标题
    ///   右侧那段空白不再能点着折叠。这个代价只落在传了 help 的那张卡上,其余保持原样。
    static func collapsibleHeader<Trailing: View>(
        icon: String, title: String, subtitle: String? = nil,
        help: String? = nil,
        collapsed: Binding<Bool>,
        accessory: AnyView? = nil,
        centered: Bool = false,
        fixedTitle: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        // centered:尾部控件比标题高一截(榜单那排 32pt 的玻璃胶囊)时按中线对齐,顶对齐的话标题看着偏上。
        HStack(alignment: centered ? .center : .top, spacing: help == nil ? 12 : 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { collapsed.wrappedValue.toggle() }
            } label: {
                HStack(alignment: .top, spacing: SettingsRowMetrics.iconTextSpacing) {
                    Image(systemName: icon)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary)
                        .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            // 一行放不下时缩字号,别在单词中间折行(尾部控件宽的语言里会被挤到只剩几个字母宽)
                            Text(title).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(fixedTitle ? 1 : 0.75)
                                .fixedSize(horizontal: fixedTitle, vertical: false)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(collapsed.wrappedValue ? -90 : 0))
                        }
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .layoutPriority(1)
                    if help == nil && accessory == nil { Spacer(minLength: 12) }
                }
                // 行内边距放在标签里:`.glassRow` 的淡底按标签往里收 4pt,标签只有字那么高时淡底只剩一条扁横条。
                // 其余几格各自垫同样的上下边距,整排高度不变。
                .padding(.leading, SettingsRowMetrics.horizontalPadding)
                .padding(.vertical, SettingsRowMetrics.verticalPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.glassRow)
            .help(collapsed.wrappedValue ? L10n.t("展开") : L10n.t("收起"))
            // 紧跟标题的控件(榜单的「Top N」):放在折叠按钮外面,空白处就不再是折叠的点击区
            if let accessory {
                accessory.settingsGlassButtons()
                    .padding(.vertical, SettingsRowMetrics.verticalPadding)
                Spacer(minLength: 12)
            }
            if let help {
                // 用 QuickHelpLabel 而不是 .help():后者落到 NSView.toolTip,延迟由系统全局
                // 控制、又只认悬停,正是现象是过"出得太慢、想点一下就出"的那两点。
                QuickHelpLabel(text: help) { EmptyView() }
                    .font(.system(size: 11))
                    .padding(.top, 2)
                    .padding(.vertical, SettingsRowMetrics.verticalPadding)
                Spacer(minLength: 12)
            }
            // trailing 一律渲染:收起时要不要藏由各卡自己决定(榜单的分段选择器收起后
            // 没有意义要藏;最近记录的"几分钟前更新"收起时照样有用,不藏)。
            trailing().labelsHidden().settingsGlassButtons()
                .padding(.vertical, SettingsRowMetrics.verticalPadding)
        }
        .padding(.trailing, SettingsRowMetrics.horizontalPadding)
    }

    private func pagerButton(systemImage: String, label: String,
                             enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        // 玻璃小圆钮;不可点时淡底不亮,字形变灰。
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .settingsCardBackground(cornerRadius: 13)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!enabled || stats.recentPaging)
    }

    /// 只读请求被拒时压在统计、榜单两段最上面的说明:数据停在旧的或空着,写明统计类功能要 Pro、Scrobble 照常,带赞助入口
    /// (`LastfmReadsNeedProRow`,哪把 key 被拒都同一张)。个人 key 被拒、统计已改用内置 key 时同一处换成告知那条(`readsUseBuiltinKey`)。
    /// 跟「Last.fm 账号建议」页同一种卡:行距由 `LastfmSuggestionRowLayout` 自己留,这里别再套 padding。
    @ViewBuilder
    private var keyRejectedNotice: some View {
        if stats.keyRejected {
            SettingsCard(cornerRadius: 18) {
                LastfmReadsNeedProRow()
            }
        } else if stats.readsUseBuiltinKey {
            SettingsCard(cornerRadius: 18) {
                LastfmReadsUseBuiltinRow()
            }
        }
    }

    static func placeholderRow(_ text: String) -> some View {
        Text(text)
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }

    static func retryRow(_ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(L10n.t("加载失败")).font(.callout).foregroundStyle(.secondary)
            Button(L10n.t("重试"), action: action).buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    // Formatter 是重对象,静态复用 —— 原来每行渲染各 new 一个,展开到 100 行时一次
    // 重渲染就是 ~200 次分配。语言可在设置里切,所以按 lang 失效重建;
    // 这个视图只在主线程渲染,静态可变量不需要锁。
    private static var fmtLang = ""
    private static var absFmt = DateFormatter()
    private static var relFmt = RelativeDateTimeFormatter()
    private static var relSamples: [String] = []

    private static func ensureFormatters() {
        // 按界面语言(L10n.locale):原来非英文一律映射成 zh_CN,繁体界面里是简体的「4分钟前」。
        let lang = L10n.current
        guard lang != fmtLang else { return }
        fmtLang = lang
        absFmt = DateFormatter()
        absFmt.dateStyle = .medium
        absFmt.timeStyle = .short
        absFmt.locale = L10n.locale
        // 跟尾格量宽度的取样是同一种格式(见 RecentRelativeTimeSamples)。
        relFmt = RecentRelativeTimeSamples.formatter(locale: L10n.locale)
        relSamples = RecentRelativeTimeSamples.samples(locale: L10n.locale)
    }

    /// 精确时刻("2026年8月11日 14:32"),给相对时间的悬停提示用。
    static func absolute(_ date: Date) -> String {
        ensureFormatters()
        return absFmt.string(from: date)
    }

    /// 相对时间("4 分钟前"),locale 跟着 App 语言走 —— RelativeDateTimeFormatter
    /// 默认跟系统语言,而这个 App 的语言可以在设置里单独切。
    static func relative(_ date: Date) -> String {
        ensureFormatters()
        return relFmt.localizedString(for: date, relativeTo: Date())
    }

    /// 当前语言下相对时间的每一种写法,给尾格量宽度(`RecentTrailingWidthProbe`)。
    static func relativeSamples() -> [String] {
        ensureFormatters()
        return relSamples
    }
}

/// Last.fm 的品牌红。**不要"顺手规范化"成 `.red` / `systemRed`** —— 这个值不是随手挑的
/// 警告红:原来写的 0.84/0.06/0.03,正是 Last.fm logo 红 #D51007 (213,16,7) 归一化后
/// 四舍五入到两位小数的结果,三个通道全部精确吻合。这一行点下去打开的就是 last.fm 的
/// 曲目页,拿它的品牌色当来源标识是刻意的,不是"红=出错"那套语义色。
///
/// 深色模式换一个更亮的值。品牌红自身相对亮度只有 0.145,压在深色卡片上只有 2.3~2.7:1,
/// 而这个 Label 连图标带「正在记录」四个 caption 字都吃这个颜色。深色值 #FF2419 跟品牌红
/// **同色相**(HSV 色相都是 2.6°),只是推到满明度、饱和度降到 0.90,在 #1E1E1E~#343432
/// 这一带的卡片底色上拿到 3.3~4.4:1。
///
/// 为什么不追 4.5:1:红在 WCAG 亮度公式里的系数只有 0.2126,同色相下把饱和度从 1.00 一路
/// 降到 0.75,相对亮度也只从 0.215 爬到 0.263 —— 任何还看得出是"红"的颜色在深色底上都
/// 够不到 4.5,Apple 自己的 systemRed 深色版(#FF4245)也只有 3.6~4.2。硬凑 4.5 得稀释成
/// #E77570 那种浅鲑鱼粉,品牌识别就没了。取 WCAG 对非文本图形/UI 部件的 3:1 门槛。
private let lastfmBrandRed = Color(nsColor: NSColor(name: "LastfmBrandRed") { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 255 / 255, green: 36 / 255, blue: 25 / 255, alpha: 1)  // #FF2419
        : NSColor(srgbRed: 213 / 255, green: 16 / 255, blue: 7 / 255, alpha: 1)   // #D51007
})

/// LiveScrobbleRow 的窄订阅代理(性能审计 #3):这一行只需要下面六个**低频**
/// 字段,直接 @ObservedObject 整个 PlaybackCoordinator 会让它跟着 currentLine /
/// currentLineIndex / allLines / anchor 这些歌词级高频源一起重算 body —— 统计页开着时
/// 每句歌词一次。这里只转发去重后的所需字段,行的重渲染频率降到"换歌/播放态翻转/
/// 封面到货"。同款教训见「歌词管理 20Hz 过度重渲染」那次。
///
/// assign 的是 publisher 发出的**元素值**(新值),不是回头读属性 —— @Published 在
/// willSet 发射,回读属性拿到的是旧值(项目里实测踩过的坑,见 MenuBarStatusItem 订阅注释)。
@MainActor
final class LiveRowPlayback: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    /// 播放器没报专辑时 YouTube Music 上登记的那张(见 `PlaybackCoordinator.youtubeMusicAlbum`),配封面用。
    @Published private(set) var youtubeMusicAlbum = ""
    @Published private(set) var isPlayingNow = false
    @Published private(set) var isAdBreak = false
    /// 有声内容(`LocalPlaybackSource.isCurrentTrackSpokenAudio`):不记收听,实时行不显示。
    @Published private(set) var isSpokenAudio = false
    @Published private(set) var artworkImage: NSImage?
    /// 高清替代(见 `PlaybackCoordinator.highResArtworkImage`)。这一行只画到 26pt、分辨率
    /// 无所谓,但**画的是不是同一张图**有所谓:Chrome 里放 YouTube Music 时系统给的可能是
    /// 一帧 MV 画面(实测方大同《白发》给的是 150×84 的 MV 截帧),不取高清替代就会跟
    /// 歌词窗口/灵动岛显示成两张不同的图(表现就是这类不一致)。
    @Published private(set) var highResArtworkImage: NSImage?
    /// 该显示的那张 —— 别在调用点各写一遍 `?? `。
    var displayArtworkImage: NSImage? { highResArtworkImage ?? artworkImage }
    private var subs: [AnyCancellable] = []

    init() {
        let p = PlaybackCoordinator.shared
        subs = [
            p.$title.removeDuplicates().sink { [weak self] in self?.title = $0 },
            p.$artist.removeDuplicates().sink { [weak self] in self?.artist = $0 },
            p.$album.removeDuplicates().sink { [weak self] in self?.album = $0 },
            p.$youtubeMusicAlbum.removeDuplicates().sink { [weak self] in self?.youtubeMusicAlbum = $0 },
            p.$isPlayingNow.removeDuplicates().sink { [weak self] in self?.isPlayingNow = $0 },
            p.$isCurrentTrackAdBreak.removeDuplicates().sink { [weak self] in self?.isAdBreak = $0 },
            LocalPlaybackSource.shared.$isCurrentTrackSpokenAudio.removeDuplicates().sink { [weak self] in self?.isSpokenAudio = $0 },
            p.$artworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.artworkImage = $0 },
            // 高清替代是换歌后异步下载的,不订阅的话这一行会一直停在系统原图上。
            p.$highResArtworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.highResArtworkImage = $0 },
        ]
    }
}

/// 「最近记录」每行**尾部那一格**(历史行的相对时间 / 实时行的「正在播放」「正在记录」)的保底宽度。
///
/// 这一列右对齐贴着行尾,它有多宽就把左边的「第 N 次听」顶到哪里,所以每一行的这一格必须同宽:
/// 一律经 `RecentRowTrailingCell` 画,宽度取卡片量出来的 `recentTrailingWidth`,即这一格在当前语言下
/// 可能放的每一种内容(`RecentTrailingWidthProbe`)里最宽的那个,不低于这个保底。中文、繁体最宽的是
/// 状态标签 58pt,整列就是 62;英文的「Scrobbling now」93pt,整列跟着放宽。新加的语言照样按它自己量。
let recentRowTrailingMinWidth: CGFloat = 62

/// 实时行尾部的状态标签:Last.fm 确认收到了是「正在记录」,还没确认是「正在播放」。
/// 样式只写这一份:量宽视图 `RecentTrailingWidthProbe` 里的那两份也是它,两边才量得一样宽。
private struct RecentLiveStatusLabel: View {
    let confirmed: Bool

    var body: some View {
        Label(confirmed ? L10n.t("正在记录") : L10n.t("正在播放"),
              systemImage: confirmed ? "circle.fill" : "circle.dotted")
            .font(.caption)
            .labelStyle(.titleAndIcon)
            .imageScale(.small)
    }
}

/// 「最近记录」每行的尾格。宽度取环境里的 `recentTrailingWidth`(卡片按 `RecentTrailingWidthProbe` 量出来的):
/// 这一行放的是时间还是状态、实时行在不在、状态有没有确认,整列都同宽,「第 N 次听」在哪种语言下都对齐。
struct RecentRowTrailingCell<Content: View>: View {
    @Environment(\.recentTrailingWidth) private var width
    @ViewBuilder let content: () -> Content

    var body: some View {
        content().frame(minWidth: width, alignment: .trailing)
    }
}

/// 尾格可能放的每一种内容叠在一起:两个状态标签,和当前语言下相对时间的每一种写法(`RecentRelativeTimeSamples`)。
/// 卡片在列表下面垫一份,隐形、不进旁白,量出来的宽度经 `RecentTrailingWidthKey` 报给卡片。
/// 样式必须跟行上一致:状态标签用同一个 `RecentLiveStatusLabel`,相对时间同样是 `.caption` 加等宽数字。
struct RecentTrailingWidthProbe: View {
    let times: [String]
    /// 别的页这一格还会放的状态标签(ListenBrainz 页「正在播放」那一行的),一起量。
    var extra: AnyView?

    var body: some View {
        ZStack {
            RecentLiveStatusLabel(confirmed: true)
            RecentLiveStatusLabel(confirmed: false)
            ForEach(times, id: \.self) { Text($0).font(.caption).monospacedDigit() }
            if let extra { extra }
        }
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .background(GeometryReader { geo in
            Color.clear.preference(key: RecentTrailingWidthKey.self, value: geo.size.width)
        })
    }
}

/// 量宽视图报上来的宽度。
struct RecentTrailingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct RecentTrailingWidthEnvironmentKey: EnvironmentKey {
    static let defaultValue = recentRowTrailingMinWidth
}

extension EnvironmentValues {
    /// 「最近记录」尾格的宽度,卡片量好之后往下传给每一行。
    var recentTrailingWidth: CGFloat {
        get { self[RecentTrailingWidthEnvironmentKey.self] }
        set { self[RecentTrailingWidthEnvironmentKey.self] = newValue }
    }
}

/// 「正在记录」活状态行,独立子视图:全 Section 里唯一挂着播放状态订阅的地方(经
/// LiveRowPlayback 窄化),歌词逐行推进引发的高频发布不再拖着这一行陪跑,更不拖三张卡
/// (发散采纳,再窄化)。换歌强刷和「第 N 次听」的取数也一并住在
/// 这里 —— 它们的触发源就是播放状态。
///
/// 不播放/开关关着时渲染成零高度占位而不是移出层级:onChange(poller.title) 得一直挂着,
/// 暂停状态下换歌(手动切曲再播放)也要能触发强刷。
private struct LiveScrobbleRow: View {
    @ObservedObject private var stats = LastfmStatsService.shared
    @StateObject private var playback = LiveRowPlayback()
    @ObservedObject private var features = FeatureSettingsStore.shared
    @State private var hovered = false
    @State private var pendingForceRefresh: Task<Void, Never>?
    /// 本机位图兜底那枚 26pt 小封面按像素预先重采样要知道显示倍率(见下面 live.artwork 那支)。
    @Environment(\.displayScale) private var displayScale

    /// 这一行说的是「**现在正在被 Last.fm 记录的**那首歌」,不是「本机正在放的歌」——
    /// 两者只在"播放源就是这台 Mac"时才重合。实测:手机在放、本机暂停时,
    /// Last.fm 明明有 nowplaying 条目(我们也早就拉下来存着了),这一行却整个不显示,
    /// 因为它当时只认本机播放状态。
    private struct LiveSource {
        var title: String
        var artist: String
        /// 取「第 N 次听」用的歌手名:本机这首用本机写法,跟歌词窗口取数同一个键,两边不会轮流换键重取。
        var countArtist: String
        /// 本机播放器现成的位图。**只是兜底** —— 列表里给得出封面时不用它,理由见下面
        /// LiveSource 的构造处和 LastfmStatsService.liveCoverURL。
        var artwork: NSImage?
        var imageURL: URL?     // 跟列表其它行同一张封面(或远端来源时 API 给的那张)
        var confirmed: Bool    // Last.fm 是否已确认收到
        var remote: Bool       // 播放源不是这台 Mac
    }

    private var live: LiveSource? {
        // ① 本机在放、且我们确实在往 Last.fm 记录(开关关着=这首没人在记,不该显示)。
        // 广告不显示(两次对拍的"广告正在播放行"都是**这一行**渲染的
        // 本机实时行,不是 Last.fm 数据 —— 空心圆=服务器从未确认,引擎侧其实拦住了):
        // 广告不会被记录,这一行的语义是"正在被 Last.fm 记录的歌",广告不配出现。
        // 判定来自 LocalPlaybackSource(字段启发式+棘轮+AppleScript 权威),SwiftUI 观察
        // 该标记,异步确认晚到几百毫秒也会即时把行收掉。有声内容同样不会被记录,同样不显示。
        if features.lastfmMirrorScrobble, playback.isPlayingNow, !playback.title.isEmpty,
           !playback.isAdBreak, !playback.isSpokenAudio {
            // 封面优先跟列表里这首歌/这张专辑的历史行用同一张,本机位图只在列表给不出时兜底(第一次听这首歌 /
            // 这张专辑的第一首)。别直接用 poller.artworkImage:那是 Now Playing 会话里的图,跟历史行走的
            // coverURL(for:)(第一级是 Last.fm scrobble 自带的图)常常不是同一张,同一首歌会在同一张卡里显示两张不同的图。
            let listCover = stats.liveCoverURL(artist: playback.artist, title: playback.title,
                                               album: LocalPlaybackSource.albumOrListed(
                                                   album: playback.album, youtubeMusicAlbum: playback.youtubeMusicAlbum))
            return LiveSource(title: playback.title,
                              artist: canonicalLiveArtist(localArtist: playback.artist),
                              countArtist: playback.artist,
                              artwork: playback.displayArtworkImage, imageURL: listCover,
                              confirmed: serverConfirms(playback.title), remote: false)
        }
        // ② 本机没在放,但 Last.fm 说有一首正在记录 —— 多半在手机/网页/别的设备上放。
        // 它按定义就是服务器确认过的(数据本身就来自服务器),直接红点。
        //
        // 但服务端那条跟本机当前曲目同名时不算:Last.fm 的 nowplaying 停播后不会立刻
        // 消失,这种情况几乎总是**我们自己**刚才播它时留下的残影(本机现在是暂停),
        // 拿它显示"正在记录"就是在撒谎。真在别的设备上放时,那首歌跟本机这首对不上。
        if let np = stats.apiNowPlaying, stats.apiNowPlayingIsFresh, !matchesLocalTrack(np.title) {
            return LiveSource(title: np.title, artist: np.artist, countArtist: np.artist, artwork: nil,
                              imageURL: stats.coverURL(for: np), confirmed: true, remote: true)
        }
        return nil
    }

    /// 本机这首是否已被 Last.fm 确认收到:recenttracks 里出现了同名的 nowplaying 条目,
    /// 说明引擎发的 updateNowPlaying 已经到了服务器 —— 红点只看本地状态的话,
    /// 网络断了/提交失败它照样红着(发散采纳,改为服务器确认制)。
    /// 标题宽松比对:大小写/首尾空白不算差异;艺人不参与(合唱串会被 collapse 改写)。
    private func serverConfirms(_ localTitle: String) -> Bool {
        guard let np = stats.apiNowPlaying else { return false }
        return looseSameTitle(np.title, localTitle)
    }

    /// 实时行的歌手名:优先用 Last.fm 认的规范写法。
    ///
    /// 对拍:实时行写「周杰伦」(Apple Music 的本地标签)、紧接着的历史行全是
    /// 「周杰倫」(Last.fm 规范名),同一首歌两种写法上下并排。本机标签只说明"我们这台机器
    /// 怎么写",而这一行的语义是"**Last.fm 正在记录的**那首歌"(见 LiveSource 的注释),
    /// 用它自己的写法才自洽 —— 而且下面历史行迟早会以规范名出现,提前统一就不会看着像
    /// 两首歌。
    ///
    /// 只在服务器那条 nowplaying 确实是同一首(标题对得上)时才换,否则退回本机写法,不猜。
    private func canonicalLiveArtist(localArtist: String) -> String {
        guard let np = stats.apiNowPlaying, !np.artist.isEmpty,
              matchesLocalTrack(np.title) else { return localArtist }
        return np.artist
    }

    /// 服务端这条 nowplaying 说的是不是本机播放器里当前这首(不论在放还是暂停)。
    private func matchesLocalTrack(_ title: String) -> Bool {
        !playback.title.isEmpty && looseSameTitle(title, playback.title)
    }

    private func looseSameTitle(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased()
            == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 远端会话看着还活着吗 —— 决定要不要用 45 秒的快节奏轮询。
    ///
    /// 不能只看"此刻有没有 nowplaying":换歌的空档、手机侧桥接偶尔漏发 now-playing,都会让
    /// 它瞬间为 nil,而刷新恰好落在那一刻的话,快轮询就把自己关掉了 —— 接下来只能等父视图
    /// 两分钟那一拍,期间恢复播放也看不到实时行。
    /// 补上"最近十分钟内有过 scrobble"这条:刚听过就说明这个会话还在,值得继续盯着。
    private var remoteSessionLikelyActive: Bool {
        if stats.apiNowPlaying != nil { return true }
        guard let newest = stats.recent.first(where: { $0.date != nil })?.date else { return false }
        return Date().timeIntervalSince(newest) < 10 * 60
    }

    /// 给 onChange 用的身份串:本机换歌、远端换歌、本机与远端来源切换都算变化。
    private var liveKey: String {
        guard let live else { return "" }
        return "\(live.remote ? "r" : "l")|\(live.artist)|\(live.title)"
    }

    /// 最近记录里"就是当前这次播放"的那一行。长歌播到 4 分钟/过半时 Last.fm 已收到
    /// scrobble(时间戳=开播时刻),它会以历史行身份出现在列表顶上,跟实时行并存看着
    /// 像重复记录(对拍:"第 5 次听·正在记录"叠着"第 4 次听·4 分钟前")。
    /// 判定:最新一条有时间的记录、标题宽松相同、且开播时刻对得上(锚点反推的本次
    /// 开播时间 ±2 分钟 —— 单曲循环的上一次播放差整整一首歌的时长,不会误伤)。
    /// 只认本机播放:远端(手机)拿不到精确的开播时刻,宁可维持旧观感也不冒险
    /// 隐藏一条真实的历史行。
    ///
    /// count 是这一行已经落库的次数(含这一次)—— 顶替换歌时取的 nowPlayingCount:
    /// 那个数是 userplaycount+1,若取数发生在这次 scrobble 落库之后就会多算一
    /// (正是截图里 5 vs 4 的来源),而这一行的数永远是 scrobble 后的权威值。
    ///
    /// service 侧自己也认这件事了(`LastfmStatsService.currentPlayIsScrobbled`
    /// 用的就是下面这个判据、同一个 120 秒容差),`nowPlayingCount` 本身不再多算 —— 这里
    /// 的顶替因此退成兜底:判据漏判时(比如最近记录还没刷到这条 scrobble)仍由这一行的
    /// 落库权威值兜住。两处刻意保留,不是忘了删。
    private var absorbedRecent: (id: String, count: Int?)? {
        guard let live, !live.remote, let anchor = PlaybackCoordinator.shared.anchor else { return nil }
        guard let row = stats.recent.first(where: { $0.date != nil }), let date = row.date,
              looseSameTitle(row.title, live.title) else { return nil }
        let playStart = anchor.fetchedAt.addingTimeInterval(-Double(anchor.progressMs) / 1000)
        guard abs(date.timeIntervalSince(playStart)) < 120 else { return nil }
        return (row.id, stats.ordinalPlayCountTotal(artist: row.artist, title: row.title))
    }

    var body: some View {
        Group {
            if let live {
                // 容器 onTapGesture + 内嵌「第 N 次听」按钮,不再套 Button —— 理由同历史行(Button 会
                // 吞掉 label 内嵌控件的点击),改。
                HStack(spacing: 10) {
                    Group {
                        // 顺序刻意是 URL 优先、本机位图兜底(从反过来改成
                        // 这样):这一行要跟它下面那些历史行长一样,而那些行用的就是
                        // 这个 URL。本机位图只在列表里找不到参照时才上场 —— 见
                        // LiveSource.artwork 与 LastfmStatsService.liveCoverURL。
                        if let url = live.imageURL {
                            CachedImage(url: url) {
                                RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius).fill(.quaternary)
                            }
                        } else if let img = live.artwork {
                            // 预先重采样成封面边长 × 倍率的位图再贴,不在运行期缩(同灵动岛 / 菜单栏面板
                            // 的小封面:半调网点封面线性缩小会变成摩尔纹黑斑,见 ArtworkThumbnail)。
                            let scale = max(1, displayScale)
                            if let bitmap = ArtworkThumbnailCache.bitmap(for: img, pixelSide: Int((LastfmStatsSection.recentCoverSize * scale).rounded())) {
                                Image(decorative: bitmap, scale: scale)
                            } else {
                                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).accessibilityHidden(true)
                            }
                        } else {
                            RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius).fill(.quaternary)
                        }
                    }
                    .frame(width: LastfmStatsSection.recentCoverSize, height: LastfmStatsSection.recentCoverSize)
                    .clipShape(RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius))
                    RecentRowNameColumn(shown: ScrobbleRewriteDisplay.display(artist: live.artist, title: live.title),
                                        onOpen: LastfmStatsSection.trackURL(artist: live.artist, title: live.title).map { url in
                                            { ExternalOpener.open(url) }
                                        })
                    Spacer()
                    // 这次播放已被 scrobble 时用落库的权威次数,否则用换歌时取的
                    // nowPlayingCount(见 absorbedRecent 注释:后者取晚了会多算一)。
                    // 老歌重逢的小情绪点:"第 208 次听" —— 点一下看这 208 次是哪几种写法凑的。
                    // unavailable 传 true:实时行没有次数时什么都不画,不给 `···` 占位(原样)。
                    // expectedTotal 传 nil:这个数含还没落库的这一次,跟明细合计对不上是正常的。
                    RecentLoveHeart(artist: live.artist, title: live.title)
                    PlayCountBadge(
                        artist: live.artist, title: live.title,
                        count: absorbedRecent?.count ?? stats.nowPlayingCount,
                        unavailable: true, anchorDate: nil, expectedTotal: nil)
                    // 尾格跟历史行的时间格是同一种,「第 N 次听」才落在同一列(见 RecentRowTrailingCell)。
                    if live.confirmed {
                        RecentRowTrailingCell {
                            RecentLiveStatusLabel(confirmed: true).foregroundStyle(lastfmBrandRed)
                        }
                        .help(live.remote
                              ? L10n.t("在其他设备上播放，Last.fm 已收到")
                              : L10n.t("Last.fm 已确认收到这次播放"))
                    } else {
                        RecentRowTrailingCell {
                            RecentLiveStatusLabel(confirmed: false).foregroundStyle(.secondary)
                        }
                        .help(L10n.t("等待 Last.fm 确认（通常几秒内）"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, LastfmStatsSection.recentRowVerticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? Color.secondary.opacity(0.10) : .clear)
                        .padding(.horizontal, 6))
                .contentShape(Rectangle())
                .onTapGesture {
                    if let url = LastfmStatsSection.trackURL(artist: live.artist, title: live.title) {
                        ExternalOpener.open(url)
                    }
                }
                .keyboardPressable {
                    if let url = LastfmStatsSection.trackURL(artist: live.artist, title: live.title) {
                        ExternalOpener.open(url)
                    }
                }
                .environment(\.recentRowHovered, hovered)
                .onHover { hovered = $0 }
                .trackAppLinksMenu(stats.trackAppLinks(artist: live.artist, title: live.title), title: live.title, artist: live.artist)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .onAppear {
            if let live { stats.refreshNowPlayingCount(title: live.title, artist: live.countArtist) }
            stats.setLiveLinksTrack(artist: live?.artist, title: live?.title)
            stats.liveAbsorbedRecentID = absorbedRecent?.id
        }
        .onChange(of: liveKey) { _, _ in
            // 本机换歌、远端换歌、来源切换都要重取"第 N 次听"
            if let live { stats.refreshNowPlayingCount(title: live.title, artist: live.countArtist) }
            stats.setLiveLinksTrack(artist: live?.artist, title: live?.title)
        }
        // 吸收状态是从(播放进度 × 最近记录)算出来的,两个源任何一个动了都可能翻转 ——
        // onChange 在每次 body 重算时都重评这个值,变了才写回 service(列表靠它隐藏行)。
        .onChange(of: absorbedRecent?.id) { _, id in
            if stats.liveAbsorbedRecentID != id { stats.liveAbsorbedRecentID = id }
        }
        .onChange(of: playback.title) { _, _ in
            // 本机换歌 = 上一首刚被 scrobble。给引擎十秒把记录提交出去,然后无视缓存
            // 强刷一次 —— 刚唱完的歌马上出现在列表顶上,顺带把 apiNowPlaying 换成新歌
            // (红点的服务器确认就是靠这次刷新到位的)。
            pendingForceRefresh?.cancel()
            pendingForceRefresh = Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, stats.recentPage == 1 else { return }
                // 引擎的 feed 活着时不发:它在镜像 scrobble 成功后 5 s 就会提前拉一次、
                // 落盘,这边 ≤5 s 内读到——同样 ~10 s 见到上一首,却是 0 个 App 请求
                // (见 LastfmStatsService 的引擎 feed 一节)。
                guard !stats.feedIsFresh else { return }
                stats.refreshBaseline(force: true)
            }
        }
        // 远端会话(在别的设备上放)时,这一行的唯一数据来源就是轮询:父视图那轮 2 分钟
        // 对一首三四分钟的歌太慢,整首歌可能只露一次面。这里在远端会话看着还活着时加密到
        // 45 秒;本机在放不发请求(那边由 poller 实时驱动,不需要轮询)。设置窗口看不见时停掉(settingsPolling)。
        .settingsPolling(every: 45) {
            // 跟父视图那条 2 分钟轮询同一条守卫:翻到历史页时别把用户正看的那屏
            // 换掉(强刷会无视 TTL,原来这两条路径都漏了这个判断)。
            // feed 活着时也不发:远端会话正是引擎 15 s 一拍在盯的东西,这里再拉是重复。
            guard stats.recentPage == 1, !playback.isPlayingNow, remoteSessionLikelyActive,
                  !stats.feedIsFresh else { return }
            stats.refreshBaseline(force: true)
        }
        .onDisappear { pendingForceRefresh?.cancel() }
    }
}


/// 行级悬停高亮。
///
/// 刻意做成**每行自己持有 @State**,而不是父视图存一个"当前悬停的是哪一行"的字符串:
/// 那样任何一次 hover 进/出都会让整个 Section(三张卡、三十多行)的 body 重算 —— 鼠标从
/// 列表顶划到底就是四十次整段重渲染,换来的可见变化只有一行背景色(性能审阅
/// 坐实)。行内化之后,hover 只让这一行的这层包装重画,顺带也省掉了每帧为每行拼
/// "recent|<id>" 这类比较用字符串。
private struct RowHoverHighlight: ViewModifier {
    var enabled: Bool = true
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .environment(\.recentRowHovered, hovered)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(hovered && enabled ? Color.secondary.opacity(0.10) : .clear)
                    .padding(.horizontal, 6))
            .onHover { hovered = $0 }
    }
}

private struct RecentRowHoveredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 鼠标在不在这一行上。行里的控件据此决定悬停时才露出来的那部分(没喜欢的行只在悬停时给空心)。
    var recentRowHovered: Bool {
        get { self[RecentRowHoveredKey.self] }
        set { self[RecentRowHoveredKey.self] = newValue }
    }
}

/// 「最近记录」每行的 Last.fm 喜欢:已喜欢常驻实心心,点它取消;没喜欢的只在鼠标悬停这一行时给一颗
/// 空心,点它喜欢。没有写权限(缺 session key)时只显示已喜欢、不给点。列宽固定,两种行的「第 N 次听」
/// 才落在同一列。
private struct RecentLoveHeart: View {
    let artist: String
    let title: String
    @ObservedObject private var store = LastfmLovedTracks.shared
    @Environment(\.recentRowHovered) private var rowHovered

    var body: some View {
        let loved = store.isLoved(artist: artist, title: title) == true
        let canWrite = store.canWrite
        Group {
            if loved || (rowHovered && canWrite) {
                Button {
                    store.toggle(artist: artist, title: title)
                } label: {
                    Image(systemName: loved ? "heart.fill" : "heart")
                        .font(.system(size: 11))
                        .foregroundStyle(loved ? AnyShapeStyle(lastfmBrandRed) : AnyShapeStyle(.secondary))
                        .frame(width: recentLoveColumnWidth, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glassIcon())
                .disabled(!canWrite)
                .help(loved ? L10n.t("已在 Last.fm 上喜欢") : L10n.t("在 Last.fm 上喜欢"))
                .accessibilityLabel(loved ? L10n.t("已在 Last.fm 上喜欢") : L10n.t("在 Last.fm 上喜欢"))
            } else {
                Color.clear.frame(width: recentLoveColumnWidth, height: 16)
            }
        }
    }
}

/// 喜欢那一列的宽度,历史行和实时行共用。
private let recentLoveColumnWidth: CGFloat = 16

extension View {
    func rowHoverHighlight(enabled: Bool = true) -> some View {
        modifier(RowHoverHighlight(enabled: enabled))
    }
}

/// 榜单行的右键菜单:没有可放的项时整个不挂,右键不弹一个空菜单。
private struct ChartRowContextMenu<Menu: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let menu: () -> Menu

    func body(content: Content) -> some View {
        if enabled {
            content.actionContextMenu { menu() }
        } else {
            content
        }
    }
}

extension View {
    /// 最近记录一行(两个详情页的历史行、Last.fm 的实时行、ListenBrainz 的「正在播放」行)的右键菜单:进 App 打开 / 播放 / 搜索 /
    /// 稍后播放,内容同榜单那份(`LastfmStatsSection.appLinksMenu`),一项都没有的行不挂。
    func trackAppLinksMenu(_ links: ChartAppLinks?, title: String, artist: String, album: String? = nil) -> some View {
        let track = LXMusicLinks.Track(title: title, artist: artist, album: album)
        return modifier(ChartRowContextMenu(enabled: LastfmStatsSection.appLinksHaveMenu(links, track: track)) {
            LastfmStatsSection.appLinksMenu(links, artistName: artist, track: track)
        })
    }

    /// 同上,菜单末尾另加几项(`hasExtra` 为假时不加;进 App 的项一项都没有、也没有另加的时不挂)。
    func trackAppLinksMenu<Extra: View>(_ links: ChartAppLinks?, title: String, artist: String, album: String? = nil,
                                        hasExtra: Bool, @ViewBuilder extra: @escaping () -> Extra) -> some View {
        let track = LXMusicLinks.Track(title: title, artist: artist, album: album)
        let hasLinks = LastfmStatsSection.appLinksHaveMenu(links, track: track)
        return modifier(ChartRowContextMenu(enabled: hasLinks || hasExtra) {
            LastfmStatsSection.appLinksMenu(links, artistName: artist, track: track)
            if hasExtra {
                if hasLinks { Divider() }
                extra()
            }
        })
    }

    /// 歌手的右键菜单,内容同歌手榜那一行(打开歌手页、洛雪里搜这位歌手);一项都没有时不挂。
    func artistAppLinksMenu(_ links: ChartAppLinks?, artist: String) -> some View {
        modifier(ChartRowContextMenu(enabled: LastfmStatsSection.appLinksHaveMenu(links, search: artist)) {
            LastfmStatsSection.appLinksMenu(links, artistName: artist, search: artist)
        })
    }
}

/// 最近记录一行的名字列:歌名(连播组组头后面挂「×N」)、歌手。点开详情靠外面整行的点按手势;读屏把歌名当一颗按钮,读出歌名和歌手、
/// 按下同点整行(`onOpen`,nil 时不可按),「×N」仍是独立按钮。两个详情页的历史行和正在播放行共用。
/// 动作挂在歌名这一个元素上,别改成整行 `.accessibilityElement(children: .contain)`:macOS 上动作会被丢掉。
/// 显示的写法由调用处经 `ScrobbleRewriteDisplay.display` 换好再传进来(表换了父视图重画时跟着换);链接、次数、喜欢仍按行自己的写法。
struct RecentRowNameColumn: View {
    let title: String
    let artist: String
    var repeatCount: Int?
    var expanded = false
    var onToggle: (() -> Void)?
    let onOpen: (() -> Void)?

    init(shown: ScrobbleRewriteDisplay.Form, repeatCount: Int? = nil, expanded: Bool = false,
         onToggle: (() -> Void)? = nil, onOpen: (() -> Void)?) {
        title = shown.title
        artist = shown.artist
        self.repeatCount = repeatCount
        self.expanded = expanded
        self.onToggle = onToggle
        self.onOpen = onOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                titleText
                if let repeatCount {
                    RecentRepeatBadge(count: repeatCount, expanded: expanded) { onToggle?() }
                }
            }
            Text(artist).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityHidden(onOpen != nil)
        }
    }

    @ViewBuilder private var titleText: some View {
        let text = Text(title).font(.system(size: 13)).lineLimit(1)
        if let onOpen {
            text
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: "\(title), \(artist)"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }
        } else {
            text
        }
    }
}

/// 最近记录连播组组头歌名后面的「×N」:连续听了 N 次,点它展开 / 收起。自己是一颗按钮:整行的点击是打开这首歌的页面,
/// 子视图的手势优先。两个详情页共用。
struct RecentRepeatBadge: View {
    let count: Int
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(verbatim: "×\(count)").monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .contentShape(Capsule())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle())
        .settingsCardBackground(cornerRadius: .greatestFiniteMagnitude)
        .help(expanded ? L10n.t("收起") : String(format: L10n.t("连续收听 %d 次，点按展开每一次"), count))
        .accessibilityLabel(String(format: L10n.t("连续收听 %d 次，点按展开每一次"), count))
        .accessibilityValue(expanded ? L10n.t("展开") : L10n.t("收起"))
    }
}

/// QQ 音乐 songmid 对应的数字歌曲 ID,按 mid 记在内存里:同一首在这次运行里只查一次。查询失败不记,下次点还会再查。
@MainActor
private enum QQSongIDCache {
    private static var songs: [String: QQSongPlayLink.Song] = [:]

    static func song(mid: String) async -> QQSongPlayLink.Song? {
        if let hit = songs[mid] { return hit }
        guard let url = QQSongPlayLink.lookupURL(mid: mid) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            NetworkAuditLog.record(service: "qq", operation: "song.detail", host: url.host ?? "c.y.qq.com",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            guard status == 200, let song = QQSongPlayLink.parse(data) else { return nil }
            songs[mid] = song
            return song
        } catch {
            NetworkAuditLog.record(service: "qq", operation: "song.detail", host: url.host ?? "c.y.qq.com",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return nil
        }
    }
}

/// 歌手在 MusicBrainz 上登记的平台主页,按 mbid 记在内存里:同一位歌手在这次运行里只查一次。
/// 查询失败不记,下次点还会再查。
@MainActor
private enum ArtistPageCache {
    private static var pages: [String: ArtistPlatformPages.Pages] = [:]

    static func pages(mbid: String) async -> ArtistPlatformPages.Pages? {
        if let hit = pages[mbid] { return hit }
        guard let url = ArtistPlatformPages.lookupURL(mbid: mbid) else { return nil }
        // 跟引擎共用 MusicBrainz 的跨进程窗口(同一个出口 IP 合起来算限额):没到就等一会儿,等太久(被 503
        // 停手)这次不查;发之前把窗口往后推一个间隔。
        let store = OutboundCooldownStore.shared
        if let until = store.freshUntil(OutboundCooldowns.musicBrainzKey) {
            let wait = until.timeIntervalSinceNow
            if wait > 3 { return nil }
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
        store.publish(OutboundCooldowns.musicBrainzKey, until: Date().addingTimeInterval(OutboundCooldowns.musicBrainzInterval))
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        // MusicBrainz 要求调用方在 User-Agent 里标明应用名、版本和联系方式,跟引擎同一个写法。
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        request.setValue("lyrimuse/\(version) (+https://github.com/Yudaotor/lyrimuse)", forHTTPHeaderField: "User-Agent")
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            NetworkAuditLog.record(service: "musicbrainz", operation: "artist.url-rels", host: url.host ?? "musicbrainz.org",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            if status == 503 || status == 429 {
                store.publish(OutboundCooldowns.musicBrainzKey, until: Date().addingTimeInterval(10))
            }
            guard status == 200 else { return nil }
            let parsed = ArtistPlatformPages.parse(data)
            pages[mbid] = parsed
            return parsed
        } catch {
            NetworkAuditLog.record(service: "musicbrainz", operation: "artist.url-rels", host: url.host ?? "musicbrainz.org",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return nil
        }
    }
}

/// 本机数那一格的标签:标签文字后挂「本机」小标签,悬停「本机上传的收听」。放不下一行(长语言、窄窗)时小标签换到标签下面。
/// 设置页统计卡和停播页「收听总览」共用。见 12 章决策 122。
struct LastfmLocalStatLabel: View {
    let text: String
    let font: Font
    var alignment: HorizontalAlignment = .center

    var body: some View {
        let tag = Text(L10n.t("本机"))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
            .lineLimit(1)
            .fixedSize()
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                Text(text).font(font).foregroundStyle(.secondary).fixedSize()
                tag
            }
            VStack(alignment: alignment, spacing: 2) {
                Text(text).font(font).foregroundStyle(.secondary)
                tag
            }
        }
        .help(L10n.t("本机上传的收听"))
        .accessibilityElement(children: .combine)
    }
}

/// 「榜单」段的卡片存哪几个偏好(折叠、种类、时段、露出几行)。两页都用 `np:` 键、随配置导出,各存一份;ListenBrainz 页的旧
/// `settings:` 键启动时搬过来(`ConfigPortability.renamedDefaultsKeys`)。
struct ListeningChartCardKeys {
    let collapsed: String
    let kind: String
    let period: String
    let rows: String

    static let lastfm = ListeningChartCardKeys(collapsed: "np:lastfmChartCollapsed", kind: "np:lastfmChartKind",
                                               period: "np:lastfmChartPeriod", rows: "np:lastfmChartRows")
    static let listenBrainz = ListeningChartCardKeys(collapsed: "np:listenBrainzChartCollapsed",
                                                     kind: "np:listenBrainzChartKind",
                                                     period: "np:listenBrainzChartPeriod",
                                                     rows: "np:listenBrainzChartRows")

    /// `debug/stats-view?expand=` 展开 / 收起歌手榜某一行:`object` 是那张卡的 `kind` 键,`userInfo["artist"]` 是歌手名(空 = 收起)。
    static let debugExpand = Notification.Name("lyrimuse.debug.chartExpandArtist")
}

/// 两个详情页「榜单」段的那张卡:时段、种类、Top N,名次升降,歌手行点开看他的歌,右键进 App 打开,头像和本机封面兜底,
/// 卡底概况。数据读 `ListeningStatsSource`,两个服务共用一份视图。ListenBrainz 的统计离线算:卡底 ⓘ 说口径和更新时刻,
/// 还没算出来的档写「统计还在计算」。见 12 章决策 128、132。
struct ListeningChartCard<Stats: ListeningStatsSource & ObservableObject>: View {
    @ObservedObject var stats: Stats
    /// 歌手榜展开的那一行(歌手名)、点过「显示 10 首」的歌手:宿主持有,切到别的段再回来不收起。
    @Binding var expandedArtist: String?
    @Binding var artistShowsTen: Set<String>
    @AppStorage private var chartCollapsed: Bool
    @AppStorage private var kindRaw: String
    @AppStorage private var periodRaw: String
    /// 「听得最多」露出几行:标题旁「Top N」选的档位(ChartVisibleRows.choices),记住。
    @AppStorage private var chartRowsRaw: Int
    /// 这张卡的种类键,认 `debug/stats-view?expand=` 是不是发给自己的。
    private let kindKey: String

    init(stats: Stats, keys: ListeningChartCardKeys, expandedArtist: Binding<String?>, artistShowsTen: Binding<Set<String>>) {
        _stats = ObservedObject(wrappedValue: stats)
        _expandedArtist = expandedArtist
        _artistShowsTen = artistShowsTen
        _chartCollapsed = AppStorage(wrappedValue: false, keys.collapsed)
        _kindRaw = AppStorage(wrappedValue: ListeningChartKind.artists.rawValue, keys.kind)
        _periodRaw = AppStorage(wrappedValue: ListeningChartPeriod.month.rawValue, keys.period)
        _chartRowsRaw = AppStorage(wrappedValue: ChartVisibleRows.initial, keys.rows)
        kindKey = keys.kind
    }

    private var chartVisibleRows: Int { ChartVisibleRows.clamped(chartRowsRaw) }
    private var kind: ListeningChartKind { .init(rawValue: kindRaw) ?? .artists }
    private var period: ListeningChartPeriod { .init(rawValue: periodRaw) ?? .month }

    var body: some View { chartCard }

    private enum ChartKindPickerStyle { case tabs, compactTabs, menu }

    private func chartFilters(kindStyle: ChartKindPickerStyle) -> some View {
        let kindBinding = Binding(
            get: { kind },
            set: {
                kindRaw = $0.rawValue
                resetChartExpansion()
                stats.refreshChart(kind: kind, period: period)
            }
        )
        return HStack(spacing: 8) {
            SettingsGlassMenuPicker(
                selection: Binding(
                    get: { period },
                    set: {
                        periodRaw = $0.rawValue
                        resetChartExpansion()
                        stats.refreshChart(kind: kind, period: period)
                    }
                ),
                options: ListeningChartPeriod.allCases,
                label: { stats.chartPeriodName($0) }
            )
            switch kindStyle {
            case .tabs, .compactTabs:
                SettingsGlassTabPicker(selection: kindBinding, options: ListeningChartKind.allCases,
                                       label: \.displayName, compact: kindStyle == .compactTabs)
            case .menu:
                SettingsGlassMenuPicker(selection: kindBinding, options: ListeningChartKind.allCases,
                                        label: \.displayName)
            }
            SettingsGlassMenuPicker(
                selection: chartRowsBinding,
                options: ChartVisibleRows.choices,
                label: { "Top \($0)" }
            )
        }
    }

    private var chartCard: some View {
        SettingsCard(cornerRadius: 18) {
            // 标题和三颗玻璃胶囊同一排。收起后筛选控件既看不到内容也改不了什么,一起藏起来。
            // 标题不缩字号:「统计还在计算」「此时段暂无记录」这种只有一行占位的态会把它压到最小字号(同本机记录那张卡,12 章决策 121)。
            LastfmStatsSection.collapsibleHeader(icon: "chart.bar", title: L10n.t("收听最多"),
                              collapsed: $chartCollapsed, centered: true, fixedTitle: true) {
                if !chartCollapsed {
                    // 三颗都是自己定宽的,放不下(档名长的语言、窗口拖窄)时逐档换窄:种类换紧凑档,再换下拉;硬排会把整个分栏撑出窗口。
                    ViewThatFits(in: .horizontal) {
                        chartFilters(kindStyle: .tabs)
                        chartFilters(kindStyle: .compactTabs)
                        chartFilters(kindStyle: .menu)
                    }
                }
            }
            if !chartCollapsed {
            CardDivider()
            if let entries = stats.chart(kind, period) {
                if entries.isEmpty {
                    LastfmStatsSection.placeholderRow(L10n.t("此时段暂无记录"))
                } else {
                    let window = stats.chartWindow(kind, period)
                    chartList(Array(entries.prefix(chartVisibleRows)), showMovement: (window?.listens ?? 0) > 0)
                    chartFooter(summary: chartSummaryText(entries), window: window)
                }
            } else if stats.chartComputing(kind, period) {
                LastfmStatsSection.placeholderRow(L10n.t("统计还在计算"))
                chartFooter(summary: nil, window: nil)
            } else if stats.chartFailed(kind, period) {
                LastfmStatsSection.retryRow { stats.refreshChart(kind: kind, period: period) }
            } else {
                // 骨架:10 行(跟真实榜单等行数),专辑/歌曲榜带第二行小字(真实行是两行),
                // 加载完成不跳版;interactive: false —— 骨架不是内容,不该能悬停、更不该
                // 点开 last.fm/music/占位占位(这个链接确实可点)。
                chartList((1...10).map {
                    .init(rank: $0, name: "占位占位", detail: kind == .artists ? "" : "占位",
                          playcount: 0, imageURL: nil)
                }, interactive: false)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
            }
            }
        }
        // 收起时不查榜:那是一次引擎进程 + 一轮网络请求,收起来了就别花
        // (展开时补上,见下面的 onChange)
        .onChange(of: chartCollapsed) { _, nowCollapsed in
            if nowCollapsed { resetChartExpansion() }
            if !nowCollapsed { stats.refreshChart(kind: kind, period: period) }
        }
        // 选了 Top 25 / 50 时,榜单到手只补了前 10 行的头像 / 封面:打开卡片、切种类 / 时段、榜单到点刷新换进来新名字,
        // 都给露出的其余行补上(已经查过的不会重查)
        .onChange(of: stats.chart(kind, period)?.map(\.name) ?? []) { _, _ in fillVisibleChartImages() }
        .onAppear { fillVisibleChartImages() }
        // 种类、档不管从哪改的(卡头选择器、`debug/stats-view`),露出来的这一档都按自己的节流取一次。
        .task(id: "\(kindRaw)|\(periodRaw)") {
            if !chartCollapsed { stats.refreshChart(kind: kind, period: period) }
        }
        .task(id: artistTracksPrefetchID) {
            if artistTracksPrefetchID != nil { stats.loadArtistTracks(period: period, full: false, force: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ListeningChartCardKeys.debugExpand)) { note in
            guard note.object as? String == kindKey, let name = note.userInfo?["artist"] as? String else { return }
            expandedArtist = name.isEmpty ? nil : name
            if !name.isEmpty { stats.loadArtistTracks(period: period, full: true, force: false) }
        }
    }

    /// 看歌手榜时预取这一档的「歌手 → 歌」(只取歌曲榜第 1 页),点开一行时多半已经有了。榜单条数变了就重新判
    /// 一次(loadArtistTracks 自己按 15 分钟和榜上的名字判要不要真的去取)。
    private var artistTracksPrefetchID: String? {
        guard kind == .artists, !chartCollapsed,
              let n = stats.chart(.artists, period)?.count, n > 0 else { return nil }
        return "\(period.rawValue)|\(n)"
    }

    private func fillVisibleChartImages() {
        if chartVisibleRows > ChartVisibleRows.initial {
            stats.ensureChartImages(kind: kind, period: period, from: ChartVisibleRows.initial, rows: chartVisibleRows)
        }
    }

    private func resetChartExpansion() {
        expandedArtist = nil
        artistShowsTen = []
    }

    /// 卡头右边的「Top 10 / 25 / 50」。调大时补新露出那几行的头像 / 封面;调小时展开的那一行如果不在范围里,一并收起。
    private var chartRowsBinding: Binding<Int> {
        Binding(
            get: { chartVisibleRows },
            set: { next in
                let previous = chartVisibleRows
                if let name = expandedArtist,
                   let rank = stats.chart(kind, period)?.first(where: { $0.name == name })?.rank, rank > next {
                    expandedArtist = nil
                }
                chartRowsRaw = next
                if next > previous { stats.ensureChartImages(kind: kind, period: period, from: previous, rows: next) }
            }
        )
    }

    /// 歌手榜某一行展开后的内容:这段时间听这位歌手最多的 5 首(可以再露出到 10 首),底部是这位歌手在服务上的页面。
    /// 歌来自 `stats.loadArtistTracks`;还在取的时候先显示已经到手的前几首。
    @ViewBuilder
    private func artistTracksPanel(_ e: ListeningChartEntry, indent: CGFloat) -> some View {
        let batch = stats.artistTracksBatch(period)
        let top = batch?.rows[e.name]
        let limit = artistShowsTen.contains(e.name) ? 10 : 5
        let loading = stats.artistTracksPending(period)
        let entryURL = stats.chartEntryURL(kind: .artists, entry: e)
        VStack(alignment: .leading, spacing: 0) {
            if let top, !top.tracks.isEmpty {
                let shown = Array(top.tracks.prefix(limit))
                let maxCount = max(shown.map(\.playCount).max() ?? 1, 1)
                ForEach(Array(shown.enumerated()), id: \.offset) { i, t in
                    artistTrackRow(index: i + 1, track: t, rowName: e.name, maxCount: maxCount, indent: indent)
                }
                // 只有第 1 页的结果:歌是完整结果的前几首,可能不够数。还在取就说一声;取失败了给重试。
                if batch?.partial == true, top.tracks.count < limit {
                    if loading {
                        Text(L10n.t("正在读取其余歌曲…"))
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .padding(.leading, indent + 24).padding(.vertical, 3)
                    } else if stats.artistTracksDidFail(period) {
                        Button(L10n.t("重试")) { stats.loadArtistTracks(period: period, full: true, force: true) }
                            .buttonStyle(.link).font(.system(size: 10.5))
                            .padding(.leading, indent + 24).padding(.vertical, 3)
                    }
                }
            } else if loading {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        Text("占位占位占位占位").font(.system(size: 12))
                    }
                }
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
                .padding(.leading, indent + 24).padding(.vertical, 4)
            } else if stats.artistTracksDidFail(period) {
                HStack(spacing: 8) {
                    Text(L10n.t("加载失败")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Button(L10n.t("重试")) { stats.loadArtistTracks(period: period, full: true, force: true) }
                        .buttonStyle(.link).font(.system(size: 11))
                }
                .padding(.leading, indent + 24).padding(.vertical, 4)
            } else {
                Text(L10n.t("此期间的歌曲排行中无该歌手的歌曲"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.leading, indent + 24).padding(.vertical, 4)
            }
            HStack(spacing: 10) {
                if let top, limit < 10, top.tracks.count > limit {
                    Button(L10n.t("显示 10 首")) { artistShowsTen.insert(e.name) }.buttonStyle(.link)
                }
                if let entryURL {
                    Button((stats.service == .lastfm ? L10n.t("在 Last.fm 上打开")
                            : ListenBrainzStats.pageURL(entity: .artists, mbid: e.mbid) == nil ? L10n.t("在 MusicBrainz 上搜索") : L10n.t("在 ListenBrainz 上打开")) + " ↗") {
                        ExternalOpener.open(entryURL)
                    }
                    .buttonStyle(.link)
                }
            }
            .font(.system(size: 10.5))
            .padding(.leading, indent + 24)
            .padding(.top, 3)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.05))
    }

    /// 展开区里的一首歌。合唱署名在歌名后面用小字标出完整署名(跟行上的名字一样时不标,比如本名就带「&」的乐队);
    /// 点一下打开这首歌在服务上的页面(`artistTrackURL`)。
    private func artistTrackRow(index: Int, track t: ArtistTopTracks.Track, rowName: String,
                                maxCount: Int, indent: CGFloat) -> some View {
        Button {
            if let url = stats.artistTrackURL(period: period, track: t) { ExternalOpener.open(url) }
        } label: {
            HStack(spacing: 10) {
                Text("\(index)")
                    .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 14, alignment: .trailing)
                HStack(spacing: 4) {
                    Text(t.name).font(.system(size: 12)).lineLimit(1)
                    if ArtistTopTracks.isCollaboration(t.artist), t.artist.lowercased() != rowName.lowercased() {
                        Text(t.artist).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(width: 210, alignment: .leading)
                GeometryReader { geo in
                    Capsule().fill(Color.accentColor.opacity(0.45))
                        .frame(width: max(geo.size.width * CGFloat(t.playCount) / CGFloat(maxCount), 3))
                        .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 4)
                Text(String(format: L10n.t("%@ 次"), t.playCount.formatted()))
                    .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width: 54, alignment: .trailing)
            }
            .padding(.leading, indent + 10)
            .padding(.trailing, 34)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowHoverHighlight()
    }

    private func chartList(_ entries: [ListeningChartEntry], interactive: Bool = true,
                           showMovement: Bool = false) -> some View {
        let maxCount = max(entries.map(\.playcount).max() ?? 1, 1)
        return VStack(spacing: 0) {
            ForEach(entries) { e in
                let expanded = interactive && kind == .artists && expandedArtist == e.name
                let links = stats.appLinks(kind: kind, entry: e)
                Button {
                    guard interactive else { return }
                    // 歌手行点一下是展开 / 收起它听得最多的歌,实体页链接挪进展开区底部;别的行打开实体页。
                    if kind == .artists {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            expandedArtist = expandedArtist == e.name ? nil : e.name
                        }
                        stats.loadArtistTracks(period: period, full: true, force: false)
                    } else if let url = stats.chartEntryURL(kind: kind, entry: e) {
                        ExternalOpener.open(url)
                    }
                } label: {
                HStack(spacing: 10) {
                    Text("\(e.rank)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .trailing)
                    if showMovement {
                        movementLabel(ChartMovement.of(rank: e.rank, previousRank: e.previousRank))
                    }
                    thumb(for: e)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(e.name).font(.system(size: 13)).lineLimit(1)
                        if !e.detail.isEmpty {
                            Text(e.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(width: 170, alignment: .leading)
                    // 播放量条:相对榜首的比例。GeometryReader 只包这一个条,不影响行布局
                    GeometryReader { geo in
                        Capsule()
                            .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(geo.size.width * CGFloat(e.playcount) / CGFloat(maxCount), 3))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 6)
                    Text(String(format: L10n.t("%@ 次"), e.playcount.formatted()))
                        .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        // 越南语、泰语的量词长,上万次时比列宽多两三点。
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: 64, alignment: .trailing)
                    if kind == .artists {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(expanded ? Color.accentColor : Color.secondary.opacity(0.6))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .frame(width: 10)
                            .opacity(interactive ? 1 : 0)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!interactive)
                .rowHoverHighlight(enabled: interactive)
                .modifier(ChartRowContextMenu(enabled: interactive && LastfmStatsSection.appLinksHaveMenu(links,
                                                                                         track: LastfmStatsSection.lxTrack(kind: kind, entry: e),
                                                                                         search: LastfmStatsSection.lxSearch(kind: kind, entry: e))) {
                    LastfmStatsSection.appLinksMenu(links, artistName: e.name, track: LastfmStatsSection.lxTrack(kind: kind, entry: e),
                                      search: LastfmStatsSection.lxSearch(kind: kind, entry: e))
                })
                if expanded {
                    // 缩进对齐到缩略图那一列:名次 16 + 间距 10(有升降列再加 34 + 10)
                    artistTracksPanel(e, indent: showMovement ? 76 : 32)
                }
            }
        }
        .padding(.vertical, 5)
    }

    /// 卡底概况:这段时间共多少次、前 N 名占多少。总次数还没取到时不显示。时段不写:卡头胶囊上就是。
    /// 不写条目数:三种榜都是合并过的,Last.fm 的原始条目数把繁简 / 中英写法各算一条,跟榜单对不上。
    private func chartSummaryText(_ entries: [ListeningChartEntry]) -> String? {
        guard let total = stats.listens(period), total > 0 else { return nil }
        var parts = [String(format: L10n.plural("共 %@ 次", count: total), total.formatted())]
        let top = min(chartVisibleRows, entries.count)
        if let share = ChartSummary.topShare(counts: entries.prefix(top).map(\.playcount), total: total) {
            let format: String
            switch kind {
            case .artists: format = L10n.t("前 %1$d 位占 %2$d%%")
            case .albums: format = L10n.t("前 %1$d 张占 %2$d%%")
            case .tracks: format = L10n.t("前 %1$d 首占 %2$d%%")
            }
            parts.append(String(format: format, top, share))
        }
        return parts.joined(separator: " · ")
    }

    /// 卡底一行:左边概况,右边 ⓘ 说明升降箭头跟哪一段比;上一期一条收听都没有时换成橙色感叹号,说明为什么没有箭头。
    /// ListenBrainz 收听历史汇总建成之前用离线统计(`footprintNaturalSpans`):ⓘ 里先说按 UTC 的自然周、月、年统计和更新时刻
    /// (收听合计没取到时左边写「统计更新于 X」),这一档落后太久时换成橙色感叹号、说一句还没重新计算(`ListenBrainzStats.lagging`);
    /// 建成后本机算,同 Last.fm。
    @ViewBuilder
    private func chartFooter(summary: String?, window: ListeningChartWindow?) -> some View {
        let natural = stats.footprintNaturalSpans
        let updated = stats.chartUpdatedAt(kind, period)
        if summary != nil || window != nil || natural {
            HStack(spacing: 8) {
                if let summary {
                    Text(summary)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let updated {
                    Text(String(format: L10n.t("统计更新于 %@"), LastfmStatsSection.coarseRelative(updated)))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(LastfmStatsSection.absolute(updated))
                }
                Spacer(minLength: 0)
                if natural {
                    let lagging = ListenBrainzStats.lagging(range: ListenBrainzStats.range(forPeriod: period.rawValue) ?? .allTime,
                                                            lastUpdated: updated, now: Date())
                    GlassInfoButton(text: naturalNote(window: window, lagging: lagging, updated: summary == nil ? nil : updated),
                                    warning: lagging || window.map { $0.listens == 0 } == true)
                } else if let window {
                    GlassInfoButton(text: chartWindowNote(window), warning: window.listens == 0)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
    }

    /// ListenBrainz 卡底 ⓘ 里的几句:统计口径、更新时刻(左边写着概况时)、落后时的说明、升降对比的是哪一段。
    private func naturalNote(window: ListeningChartWindow?, lagging: Bool, updated: Date?) -> String {
        var lines = [L10n.t("按 UTC 时间的自然周、月、年统计")]
        if let updated { lines.append(String(format: L10n.t("统计更新于 %@"), LastfmStatsSection.coarseRelative(updated))) }
        if lagging { lines.append(L10n.t("ListenBrainz 尚未重新计算这一档，最近的收听可能还没算进来")) }
        if let window { lines.append(chartWindowNote(window)) }
        return lines.joined(separator: "\n")
    }

    /// 名次升降:▲n 前进、▼n 后退、「新」上一期没进榜、– 没变。名次差超过 99 显示 99+(见 ChartMovement)。
    @ViewBuilder
    private func movementLabel(_ movement: ChartMovement?) -> some View {
        Group {
            switch movement {
            case .up?:
                Text("▲" + (movement?.stepText ?? "")).foregroundStyle(.green)
                    .help(String(format: L10n.t("比上一期上升 %@ 名"), movement?.stepText ?? ""))
            case .down?:
                Text("▼" + (movement?.stepText ?? "")).foregroundStyle(.red)
                    .help(String(format: L10n.t("比上一期下降 %@ 名"), movement?.stepText ?? ""))
            case .same?:
                Text("–").foregroundStyle(.tertiary)
                    .help(L10n.t("名次与上一期相同"))
            case .new?:
                // 这一列固定 34pt 宽:译文较长时缩字号,别截断
                Text(L10n.t("新"))
                    .font(.system(size: 9.5, weight: .medium))
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 4)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    .help(L10n.t("上一期未上榜"))
            case nil:
                Color.clear
            }
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: 34, alignment: .leading)
    }

    /// ⓘ 里那句:对比的是哪一段;上一期一条收听都没有时说明为什么没有箭头。两头都在今年就不写年份。
    private func chartWindowNote(_ window: ListeningChartWindow) -> String {
        let calendar = Calendar.current
        let thisYear = calendar.component(.year, from: Date())
        let sameYear = calendar.component(.year, from: window.from) == thisYear
            && calendar.component(.year, from: window.to) == thisYear
        // 日期跟界面语言走(不指定 locale 就是系统语言:英文界面配中文系统时句子是英文、日期是中文)。
        let style = sameYear
            ? Date.FormatStyle.dateTime.month().day().locale(L10n.locale)
            : Date.FormatStyle.dateTime.year().month().day().locale(L10n.locale)
        let from = window.from.formatted(style)
        let to = window.to.formatted(style)
        return window.listens > 0
            ? String(format: L10n.t("排名升降对比的是上一期（%@ – %@）"), from, to)
            : String(format: L10n.t("上一期（%@ – %@）无收听记录，不显示排名变化"), from, to)
    }

    /// 榜单行的图:专辑有真封面;歌手/歌曲的 API 图是白星占位(见 LastfmStatsService
    /// 的注释),画首字母色块 —— 色相由名字哈希决定,同一个名字永远同一个颜色。
    @ViewBuilder
    private func thumb(for e: ListeningChartEntry) -> some View {
        // 歌手榜(detail 为空的就是歌手行)优先用引擎解析的真头像,圆形;
        // 还没解析出来/查不到时落回首字母色块 —— 头像是异步补上的,先字母后照片。
        // 专辑 / 歌曲榜(detail 非空、imageURL 为 nil 的行):服务补出来的封面,没有时退到本机缓存的封面(`chartCover`)
        if e.imageURL == nil, !e.detail.isEmpty, let cover = stats.chartCover(kind: kind, entry: e) {
            CachedImage(url: cover) {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            }
            .frame(width: 30, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if e.imageURL == nil, e.detail.isEmpty, let avatar = stats.artistAvatar(e) {
            CachedImage(url: avatar) {
                Circle().fill(LastfmStatsSection.stableColor(for: e.name))
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())
        } else if let url = e.imageURL {
            CachedImage(url: url) {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            }
            .frame(width: 30, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            Circle()
                .fill(LastfmStatsSection.stableColor(for: e.name))
                .frame(width: 30, height: 30)
                .overlay(
                    Text(e.name.prefix(1).uppercased())
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
    }

}
