import AppKit
import LyrimuseCore
import SwiftUI

// 「最近听过」:按天分组、每行带封面与「第 N 次听」、底部翻页。
//
// 从 IdleStandbyView.swift 的 private IdleRecentPanel 搬出来、去掉 Idle 前缀、
// 改 internal —— 停播页(IdleStandbyView)和歌词窗口的「播放记录」面板(LyricsWindowView,
// 取代原来那个 AppleScript 拿不到目录内容时就失效的「待播清单」)现在共用同一份实现,
// 不是各写一份:「第 N 次听」那两把尺子(playCountKey vs PlayCountFold.familyKey)抄错
// 一处就是那个「第 15 次听下面紧跟第 21 次听」的成因,只该有一份能改。
//
// 同一天又加了 showsCard/onArtwork 两个外观参数:歌词窗口那边现象是
// "这个列表带了一张卡片背景,感觉像盖了一层东西,不是歌词真的被换掉了"——歌词文字本身
// 从来没有卡片背景,直接铺在封面模糊背景上;这个列表现在也能选择用同一种"裸铺"外观,
// 详见 showsCard/onArtwork 声明处的注释。停播页(IdleStandbyView)不传这两个参数、
// 维持原来"仪表盘式多张卡片"的样子,两处各自符合各自的视觉语言。

/// 通高的「最近听过」:按天分组、每行带封面与「第 N 次听」、底部翻页。
///
/// 两处必须知道的既有约束:
/// - **「第 N 次听」的换算走 Core 里那份共享实现**(`RecentPlayOrdinal`),不是在这里再抄一遍
///   减法 —— 那段有两把不同的尺子,抄错一处的表现就是「第 15 次听下面紧跟
///   第 21 次听」。
/// - **`recentPage` 是服务层的共享状态**:设置页那张「最近记录」卡、停播页、歌词窗口的
///   「播放记录」面板看的都是同一个页码。所以这里退场时把它拨回第 1 页 —— 不然翻到第 7 页
///   之后,别的消费方会一直停在第 7 页,而它的自动刷新只在第 1 页才跑(等于把那边的刷新
///   悄悄关掉了)。
/// - **只读请求用不了时列本机上传的记录**(`LastfmLocalRecent.source`,同设置页最近记录卡和统计段说明卡的判据
///   `keyRejected`):已收下的加待重发的,数据取 `LastfmLocalRecentStore`,没有「第 N 次」,翻页是本地的。见 12 章决策 122。
/// - **数据从当前数据源来**(`ListeningStatsHub.source`,Last.fm 或 ListenBrainz,按「统计来源」偏好),不直接认 Last.fm;
///   两个账号都连着时卡头挂来源小图标。见 12 章决策 126。
struct RecentListensPanel: View {
    let onOpenTrack: (String, String) -> Void
    /// 卡片外观(圆角磨砂底 + 描边)要不要画。默认 true,匹配停播页"多张卡片摆在一起"的
    /// 仪表盘式布局;歌词窗口的「播放记录」传 false —— 那边是**直接替换歌词文字本身**,
    /// 歌词从来没有卡片背景,这个列表也不该有,不然观感像"盖了一层"而不是"歌词真的
    /// 换了"(现象是)。
    var showsCard = true
    /// 文字/图标颜色要不要走"有封面背景就固定白色系"那套(跟整扇歌词窗口同一个判据
    /// `hasArtworkBackground`)。默认 false——停播页背景是统一柔光,不是铺满的封面模糊图,
    /// 系统语义色(`.primary`/`.secondary`/`.tertiary`)本来就够用;歌词窗口传 true。
    /// 主要跟 `showsCard=false` 搭配用:卡片自带的磨砂材质本来就能保证系统语义色在
    /// 任意背景上可读,`onArtwork` 是给"直接铺在背景上、没有材质垫底"这种情况准备的。
    var onArtwork = false

    @ObservedObject private var hub = ListeningStatsHub.shared
    @ObservedObject private var localRecent = LastfmLocalRecentStore.shared
    /// 本机记录翻到第几页(1 起)。只这块面板自己用,不动服务的 `recentPage`。
    @State private var localPage = 1
    /// 「第几次听」按输入记住结果(同设置页统计区的 `recentMemo`,12 章决策 105)。引用类型,读写不触发重画。
    @State private var ordinalMemo = RecentListMemo()
    @State private var hoveredID: String?
    /// 报给服务「这块面板在屏上」用的身份,见 LastfmStatsService.setLocalCoversConsumer。
    @State private var coverConsumerID = UUID()
    /// 停播页这块面板摆唱片墙还是列表(`RecentListStyle`),只在停播页(`showsCard`)有切换;歌词窗口的「播放记录」恒为列表。
    @AppStorage(RecentListStyle.defaultsKey) private var styleRaw = RecentListStyle.albums.rawValue
    /// 调试预览(`debug/idle-preview`)指定的样式,盖过偏好、切换也不写偏好。
    @Environment(\.idlePreviewOverride) private var previewOverride
    /// 唱片墙手上全部收听的分组和格子,按收听和今天是哪天记住:悬停、翻页不重算。
    @State private var wallMemo = KeyedMemo<WallKey, [WallDay]>()
    /// 唱片墙这一页的第一格(全部格子按天摊平后的下标)。窗口变高变矮时它不变,摆的是含它的那一页。
    @State private var wallAnchor = 0
    /// 唱片墙翻页条的高度,量出来的;摆格子时从可用高度里扣掉。
    @State private var wallPagerHeight: CGFloat = 34
    /// 唱片墙手上的收听不够摆时隔多久再补取一次。
    static let wallRetryInterval: TimeInterval = 30

    private enum Item: Identifiable {
        case header(id: String, label: String)
        case row(ListeningRecentTrack, Int?)

        var id: String {
            switch self {
            case .header(let id, _): return "h:" + id
            case .row(let t, _): return "r:" + t.id
            }
        }
    }

    private enum LocalItem: Identifiable {
        case header(id: String, label: String)
        case row(LastfmLocalRecent.Row)

        var id: String {
            switch self {
            case .header(let id, _): return "h:" + id
            case .row(let r): return "l:" + r.id
            }
        }
    }

    private struct WallKey: Equatable {
        let ids: [String]
        let today: Date
        let locale: String
        /// 别名表换过就重算:格子按族键和 `ScrobbleRewriteDisplay` 的写法分,两者跟别名表一起换。
        let aliasRevision: Int
    }

    private struct WallDay: Identifiable {
        let id: String
        let label: String
        /// 这一天在手上收听里的下标段。
        let range: Range<Int>
        let tiles: [RecentAlbumWall.Tile]
    }

    /// 当前数据源;两个账号都没连时调用方不挂这块面板,这里退回 Last.fm 那一份只为类型完整。
    private var stats: any ListeningStatsSource { hub.source ?? hub.lastfm }

    /// 停播页、列的是数据源的收听时才有唱片墙;本机上传的记录只列表(没有专辑名)。
    private var style: RecentListStyle {
        guard showsCard, !showsLocal else { return .list }
        return previewOverride?.recentStyle ?? RecentListStyle(rawValue: styleRaw) ?? .albums
    }

    private var styleBinding: Binding<RecentListStyle> {
        Binding(get: { style }, set: { new in
            guard previewOverride?.recentStyle == nil else { return }
            styleRaw = new.rawValue
        })
    }

    private var showsLocal: Bool { stats.showsLocalFallback }

    private var primaryTextColor: Color { onArtwork ? .white : .primary }
    private var secondaryTextColor: Color { onArtwork ? .white.opacity(0.6) : .secondary }
    private var tertiaryTextColor: Color { onArtwork ? .white.opacity(0.4) : Color(nsColor: .tertiaryLabelColor) }
    private var hoverFillColor: Color { onArtwork ? .white.opacity(0.10) : Color.primary.opacity(0.07) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // 这里**不能**再跟一个 Spacer:ScrollView 和 Spacer 都是可伸缩的,同在一个
            // VStack 里会平分剩余高度,把列表压成半截。让 content 自己吃满,翻页条靠
            // VStack 自然排在它下面。
            if showsLocal {
                let paged = LastfmLocalRecent.page(localRecent.rows, page: localPage, pageSize: LastfmStatsService.recentPageSize)
                localContent(paged.rows)
                    .frame(maxHeight: .infinity, alignment: .top)
                if paged.totalPages > 1 {
                    pager(page: paged.page, total: paged.totalPages, busy: false) { localPage = $0 }
                }
            } else {
                Group {
                    if style == .albums { albumWall } else { content }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                if style == .list, stats.recentTotalPages > 1 {
                    pager(page: stats.recentPage, total: stats.recentTotalPages, busy: stats.recentPaging) { stats.goToPage($0) }
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .listPanelCard(showsCard)
        // 本机封面兜底只在有这块面板挂着时才跟着缓存重算(见 LastfmStatsService.setLocalCoversConsumer);换了数据源跟着换。
        .task(id: hub.currentService) {
            hub.setLocalCoversConsumer(coverConsumerID, onScreen: true)
            stats.surfaceAppeared()
            wallAnchor = 0
        }
        .onDisappear {
            hub.setLocalCoversConsumer(coverConsumerID, onScreen: false)
            if stats.recentPage != 1 { stats.goToPage(1) }
            wallAnchor = 0
        }
        // 本机记录只在列它、窗口看得见时盯文件:5 秒一次后台 stat,mtime 变了才读(同设置页最近记录卡)。
        .background { if showsLocal { WindowPoll("recent-local", every: 5) { localRecent.refresh() } } }
    }

    // MARK: 卡头

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L10n.t("播放记录"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(secondaryTextColor)
                .fixedSize()
            if hub.bothConnected {
                ListeningSourceBadge(service: stats.service, picksSource: true)
            }
            Spacer(minLength: 0)
            if showsCard, !showsLocal {
                SettingsGlassTabPicker(selection: styleBinding, options: RecentListStyle.allCases,
                                       label: { $0.title }, compact: true)
                    .fixedSize()
            }
            if showsLocal {
                // 来源说明,同设置页最近记录卡尾部那句;占 Last.fm 那份「N 分钟前更新」的位置。
                Text(L10n.t("本机上传的收听"))
                    .font(.system(size: 10))
                    .foregroundStyle(tertiaryTextColor)
                    .lineLimit(1)
            } else if let updated = stats.recentUpdatedAt {
                // 卡头放不下(窄窗 + 长译文)时整段收掉,刷新键留着;标题和分段不让位。
                ViewThatFits(in: .horizontal) {
                    updatedLabel(updated)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Button {
                if showsLocal { localRecent.refresh() } else { stats.refreshBaseline(force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.glassIcon())
            .foregroundStyle(secondaryTextColor)
            .disabled(!showsLocal && stats.recentPaging)
            .iconButtonName(L10n.t("刷新"))
        }
        .padding(.bottom, 10)
        .contentShape(Rectangle())
        .contextMenu { if hub.bothConnected { ListeningSourceMenu() } }
    }

    /// 「N 分钟前更新」。上一轮刷新失败但列表还在:只把这行时间变暗 + 小叹号,不换成失败态
    /// (跟设置页最近记录卡头同一套观感)。
    private func updatedLabel(_ updated: Date) -> some View {
        HStack(spacing: 3) {
            if stats.baselineFailed {
                Image(systemName: "exclamationmark.circle").font(.system(size: 9)).accessibilityHidden(true)
            }
            Text(Self.agoText(updated))
        }
        .font(.system(size: 10))
        .foregroundStyle(tertiaryTextColor.opacity(stats.baselineFailed ? 0.6 : 1))
        .fixedSize()
        .help(stats.baselineFailed
              ? String(format: L10n.t("上次刷新失败，当前显示 %@ 的内容"),
                       updated.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: L10n.locale)))
              : updated.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: L10n.locale)))
    }

    // MARK: 列表

    @ViewBuilder private var content: some View {
        let listed = self.items
        if listed.isEmpty {
            emptyState
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(listed) { item in
                        switch item {
                        case .header(_, let label):
                            Text(label)
                                .font(.system(size: 10.5))
                                .foregroundStyle(tertiaryTextColor)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                                .padding(.horizontal, 4)
                        case .row(let track, let count):
                            row(track, count)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            // 下拉刷新手势:跟表头那颗刷新按钮完全同一个动作
            // (refreshBaselineAndWait 只是那个动作的可 await 版本,见其声明处注释)——
            // 刷新的是当前正在看的这一页,不强制跳回第 1 页,跟按钮的既有行为保持一致。
            .refreshable { await stats.refreshBaselineAndWait(force: true) }
        }
    }

    private func row(_ track: ListeningRecentTrack, _ count: Int?) -> some View {
        let hovering = hoveredID == track.id
        return HStack(spacing: 10) {
            CachedImage(url: stats.coverURL(for: track)) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LastfmStatsSection.stableColor(for: track.artist).opacity(0.5))
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            titleArtist(ScrobbleRewriteDisplay.display(artist: track.artist, title: track.title))
            Spacer(minLength: 12)
            if let count {
                Text(String(format: L10n.t("第 %@ 次"), count.formatted()))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(secondaryTextColor)
            }
            if let date = track.date {
                Text(RelativeDayFormat.timeFormatter.string(from: date))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(tertiaryTextColor)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? hoverFillColor : .clear))
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? track.id : (hoveredID == track.id ? nil : hoveredID) }
        // 点击 = 在 Apple Music 里**打开**这首歌的页面。刻意不说「播放」:music:// 的语义
        // 就是原生跳页、不动播放队列,它不会起播(要真起播只能走资料库 AppleScript,
        // 纯流媒体曲目查不到)。
        .onTapGesture { onOpenTrack(track.title, track.artist) }
        .keyboardPressable { onOpenTrack(track.title, track.artist) }
        .help(L10n.t("在 Apple Music 中打开"))
        // 只挂 onTapGesture 的话键盘和读屏都点不到这一行:并成一个元素、标成按钮,动作跟点击同一个。
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.t("在 Apple Music 中打开")))
        .accessibilityAction { onOpenTrack(track.title, track.artist) }
    }

    /// 一行的「歌名 · 歌手」:歌名主色、歌手次一级,扫一眼先看到歌名。写法由调用处经 `ScrobbleRewriteDisplay.display` 换好。
    private func titleArtist(_ shown: ScrobbleRewriteDisplay.Form) -> some View {
        (Text(TrackNameDisplay.cleaned(shown.title)).foregroundStyle(primaryTextColor)
            + Text(" · " + TrackNameDisplay.cleaned(shown.artist)).foregroundStyle(secondaryTextColor))
            .font(.system(size: 12.5))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    // MARK: 唱片墙

    /// 手上连续的收听按天分组、并成格子,按卡片此刻的大小一页摆满(`RecentAlbumWall.page`),按格子翻页:
    /// 一格只在一页出现,翻页不漏。一页摆不满且没取到头时找服务补取。见 07 章决策 234。
    @ViewBuilder private var albumWall: some View {
        let feed = stats.wallRows
        if feed.rows.isEmpty {
            if stats.wallLoading {
                HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                    .padding(.vertical, 24)
            } else {
                emptyState
            }
        } else {
            GeometryReader { geo in
                albumWallPage(feed, size: geo.size)
            }
        }
    }

    private func albumWallPage(_ feed: ListeningWallRows, size: CGSize) -> some View {
        let days = wallDays(feed.rows)
        let counts = days.map(\.tiles.count)
        let totalTiles = counts.reduce(0, +)
        let anchor = feed.exhausted ? min(wallAnchor, max(totalTiles - 1, 0)) : wallAnchor
        let width = Double(size.width) - 8
        var layout = RecentAlbumWall.Layout(width: width, height: Double(size.height))
        var page = RecentAlbumWall.page(containing: anchor, dayTileCounts: counts, layout: layout)
        // 整份收听一页就摆得下时不出翻页条,不然扣掉翻页条的高度再摆。
        let single = page.index == 0 && !page.filled && feed.exhausted
        if !single {
            layout = RecentAlbumWall.Layout(width: width, height: Double(size.height - wallPagerHeight))
            page = RecentAlbumWall.page(containing: anchor, dayTileCounts: counts, layout: layout)
        }
        let short = !page.filled && !feed.exhausted
        let want = short ? RecentAlbumWall.rowsWanted(rows: feed.rows.count, tiles: totalTiles, missingTiles: page.missingTiles) : 0
        let total = feed.exhausted ? RecentAlbumWall.pageCount(dayTileCounts: counts, layout: layout) : nil
        let hasNext = page.filled && (page.tiles.upperBound < totalTiles || !feed.exhausted)
        let slices = RecentAlbumWall.slices(page.tiles, dayTileCounts: counts)
        let cols = layout.columns, tile = CGFloat(layout.tile)
        return VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(slices) { slice in
                        let day = days[slice.day]
                        let tiles = Array(day.tiles[slice.tiles])
                        Text(wallDayLabel(day, header: RecentAlbumWall.header(slice, closed: slice.day < days.count - 1 || feed.exhausted)))
                            .font(.system(size: 10.5))
                            .foregroundStyle(tertiaryTextColor)
                            .lineLimit(1)
                            .frame(height: RecentAlbumWall.Layout.headerTextHeight, alignment: .leading)
                            .padding(.top, 10)
                            .padding(.bottom, 8)
                            .padding(.horizontal, 4)
                        VStack(alignment: .leading, spacing: RecentAlbumWall.Layout.spacing) {
                            ForEach(Array(stride(from: 0, to: tiles.count, by: cols)), id: \.self) { i in
                                HStack(alignment: .top, spacing: RecentAlbumWall.Layout.spacing) {
                                    ForEach(tiles[i ..< min(i + cols, tiles.count)]) { t in
                                        albumTile(t, rows: feed.rows, dayID: day.id, size: tile)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, slice == slices.last ? 0 : RecentAlbumWall.Layout.dayGap)
                    }
                    if page.tiles.isEmpty, stats.wallLoading {
                        HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                            .padding(.vertical, 24)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .refreshable { await stats.refreshBaselineAndWait(force: true) }
            .frame(maxHeight: .infinity, alignment: .top)
            if !single {
                pager(page: page.index + 1, total: total, busy: short && stats.wallLoading, hasNext: hasNext) { target in
                    wallAnchor = target > page.index + 1 ? page.tiles.upperBound : (page.previousStart ?? 0)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wallPagerHeight = $0 }
            }
        }
        .task(id: want) {
            guard want > 0 else { return }
            // 拖窗口时高度一路在变,停稳了再要。
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            stats.extendWallRows(to: want)
        }
        // 隔一阵再要一次:补取失败、或进来超过一页新收听后串重起时墙会短下去,`want` 不变就没人再要
        // (够了时 extendWallRows 什么都不做)。跟着窗口走,被挡住、锁屏时停。
        .background { WindowPoll("recent-wall", every: Self.wallRetryInterval) { if want > 0 { stats.extendWallRows(to: want) } } }
    }

    /// 组头:日期;这一天已经取全时,从它第一格起的那段带整天的首数和专辑数,翻页后接着摆的那段写「日期（续）」。
    /// 见 `RecentAlbumWall.header`。
    private func wallDayLabel(_ day: WallDay, header: RecentAlbumWall.Header) -> String {
        switch header {
        case .date: return day.label
        case .continued: return String(format: L10n.t("%@（续）"), day.label)
        case .dateWithTotals: break
        }
        let plays = day.range.count
        var label = day.label + " · " + String(format: L10n.plural("%@ 首", count: plays), "\(plays)")
        let albums = RecentAlbumWall.albumCount(day.tiles)
        if albums > 0 {
            label += " · " + String(format: L10n.plural("%@ 张专辑", count: albums), "\(albums)")
        }
        return label
    }

    private func wallDays(_ rows: [ListeningRecentTrack]) -> [WallDay] {
        let key = WallKey(ids: rows.map(\.id), today: Calendar.current.startOfDay(for: Date()), locale: L10n.locale.identifier,
                          aliasRevision: PlayCountFold.aliasRevision)
        return wallMemo.value(for: key) {
            RelativeDayFormat.dayGroups(rows.map { $0.date ?? .distantPast }).map { day in
                WallDay(id: day.group.id, label: day.label, range: day.group.range,
                        tiles: RecentAlbumWall.tiles(rows, range: day.group.range))
            }
        }
    }

    /// 一格:封面 + 专辑名(单曲格写歌名)+ 一行说明。专辑格:只听了一首写「歌名 · 时刻」,多首写「N 首 · 起–止」;
    /// 单曲格写「歌手 · 时刻」,同一首听了几遍写「歌手 · N 次」。点开最近那一首。
    private func albumTile(_ tile: RecentAlbumWall.Tile, rows: [ListeningRecentTrack], dayID: String, size: CGFloat) -> some View {
        let latest = rows[tile.latest]
        let id = "w:" + dayID + ":" + tile.id
        let hovering = hoveredID == id
        let time = { (i: Int) in rows[i].date.map { RelativeDayFormat.timeFormatter.string(from: $0) } ?? "" }
        let shown = ScrobbleRewriteDisplay.display(artist: latest.artist, title: latest.title)
        let title = tile.album ?? TrackNameDisplay.cleaned(shown.title)
        let detail: String
        if tile.album != nil {
            detail = tile.plays == 1
                ? TrackNameDisplay.cleaned(shown.title) + " · " + time(tile.latest)
                : String(format: L10n.plural("%@ 首", count: tile.plays), "\(tile.plays)")
                    + " · " + time(tile.earliest) + "–" + time(tile.latest)
        } else {
            detail = TrackNameDisplay.cleaned(shown.artist) + " · "
                + (tile.plays == 1 ? time(tile.latest) : String(format: L10n.t("%@ 次"), tile.plays.formatted()))
        }
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(width: size, height: size)
                .overlay {
                    CachedImage(url: stats.coverURL(for: latest)) {
                        ZStack {
                            LastfmStatsSection.stableColor(for: latest.artist).opacity(0.5)
                            Image(systemName: "music.note")
                                .font(.system(size: 22))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(hovering ? 0.22 : 0.12), radius: hovering ? 8 : 4, y: hovering ? 4 : 2)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: RecentAlbumWall.Layout.titleHeight, alignment: .leading)
                .padding(.top, 7)
            Text(detail)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(secondaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: RecentAlbumWall.Layout.detailHeight, alignment: .leading)
                .padding(.top, 1)
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? id : (hoveredID == id ? nil : hoveredID) }
        .onTapGesture { onOpenTrack(latest.title, latest.artist) }
        .keyboardPressable { onOpenTrack(latest.title, latest.artist) }
        .help(L10n.t("在 Apple Music 中打开"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.t("在 Apple Music 中打开")))
        .accessibilityAction { onOpenTrack(latest.title, latest.artist) }
    }

    @ViewBuilder private var emptyState: some View {
        if stats.recentPaging {
            HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                .padding(.vertical, 24)
        } else if stats.baselineFailed {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("未能获取最近记录"))
                    .font(.system(size: 12))
                    .foregroundStyle(secondaryTextColor)
                Button(L10n.t("重试")) { stats.refreshBaseline(force: true) }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                    .environment(\.settingsGlassDisabled, !showsCard)
            }
            .padding(.vertical, 16)
        } else {
            Text(L10n.t("暂无收听记录"))
                .font(.system(size: 12))
                .foregroundStyle(tertiaryTextColor)
                .padding(.vertical, 16)
        }
    }

    // MARK: 翻页

    /// 停播页(有卡片)是两颗玻璃圆钮夹着页码,同设置页的玻璃按钮;歌词窗口里直接铺在封面上的那份(`showsCard == false`)
    /// 仍是两颗文字按钮,玻璃压在封面模糊图上读不出边。
    /// 列表翻的是服务的 `recentPage`(翻页时 `busy`),唱片墙翻的是面板自己的 `wallAnchor`(补取时 `busy`),本机记录翻的是 `localPage`。
    /// `total` 为 nil 时(唱片墙还没取到头,总页数不知道)只写当前页码,能不能往后翻看 `hasNext`。
    @ViewBuilder private func pager(page: Int, total: Int?, busy: Bool, hasNext: Bool? = nil,
                                    go: @escaping (Int) -> Void) -> some View {
        let label = total.map { "\(page) / \(max($0, 1))" } ?? "\(page)"
        let canNext = hasNext ?? (page < (total ?? 1))
        if showsCard {
            glassPager(page: page, label: label, canNext: canNext, busy: busy, go: go)
        } else {
            textPager(page: page, label: label, canNext: canNext, busy: busy, go: go)
        }
    }

    private func glassPager(page: Int, label: String, canNext: Bool, busy: Bool, go: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button { go(page - 1) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(page <= 1 || busy)
            .help(L10n.t("上一页"))
            .accessibilityLabel(L10n.t("上一页"))
            Text(label)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(secondaryTextColor)
            Button { go(page + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!canNext || busy)
            .help(L10n.t("下一页"))
            .accessibilityLabel(L10n.t("下一页"))
            Spacer(minLength: 0)
        }
        .settingsGlassButtons()
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .padding(.top, 10)
    }

    private func textPager(page: Int, label: String, canNext: Bool, busy: Bool, go: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            Button(L10n.t("上一页")) { go(page - 1) }
                .disabled(page <= 1 || busy)
            Text(label)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(secondaryTextColor)
            Button(L10n.t("下一页")) { go(page + 1) }
                .disabled(!canNext || busy)
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.top, 10)
    }

    // MARK: 数据

    /// 行 + 日期分隔行。正在播放那条(`date == nil`)整个排除:它还没被 scrobble,不在
    /// userplaycount 里,喂进 ordinals 会把整列次数错开一位;停播页本来也不该有它。
    private var items: [Item] {
        let rows = stats.recent.filter { $0.date != nil }
        guard !rows.isEmpty else { return [] }
        // 第 2 页起减掉前几页里更新的同曲收听,拼不齐时不显示次数;总数经 ordinalPlayCountTotal 取(已知少算的先不显示)。
        let counts = ordinalMemo.result(
            rows: rows.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            rowTotals: rows.map { stats.ordinalPlayCountTotal(artist: $0.artist, title: $0.title) },
            preceding: stats.precedingRecentRows()?.filter { $0.date != nil }.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            hidden: rows.map { _ in false }).counts
        var out: [Item] = []
        for day in RelativeDayFormat.dayGroups(rows.map { $0.date ?? .distantPast }) {
            out.append(.header(id: day.group.id, label: day.label))
            out += day.group.range.map { .row(rows[$0], counts[$0]) }
        }
        return out
    }

    // MARK: 本机记录

    /// 这一页的本机记录:按天分组,行跟 Last.fm 那份同样子,没有「第 N 次」,待重发的在时间前挂个图标。文件第一次还没读完时留空白。
    @ViewBuilder private func localContent(_ rows: [LastfmLocalRecent.Row]) -> some View {
        if rows.isEmpty {
            if localRecent.loaded {
                Text(L10n.t("暂无本机上传记录"))
                    .font(.system(size: 12))
                    .foregroundStyle(tertiaryTextColor)
                    .padding(.vertical, 16)
            }
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Self.localItems(rows)) { item in
                        switch item {
                        case .header(_, let label):
                            Text(label)
                                .font(.system(size: 10.5))
                                .foregroundStyle(tertiaryTextColor)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                                .padding(.horizontal, 4)
                        case .row(let row):
                            localRow(row)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func localRow(_ row: LastfmLocalRecent.Row) -> some View {
        let id = "l:" + row.id
        let hovering = hoveredID == id
        return HStack(spacing: 10) {
            CachedImage(url: localRecent.displayCoverURL(for: row)) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LastfmStatsSection.stableColor(for: row.artist).opacity(0.5))
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            titleArtist(ScrobbleRewriteDisplay.display(artist: row.artist, title: row.title))
            Spacer(minLength: 12)
            if row.status == .pending {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10))
                    .foregroundStyle(tertiaryTextColor)
                    .help(L10n.t("等待重发"))
                    .accessibilityLabel(L10n.t("等待重发"))
            }
            Text(RelativeDayFormat.timeFormatter.string(from: row.date))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(tertiaryTextColor)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? hoverFillColor : .clear))
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? id : (hoveredID == id ? nil : hoveredID) }
        .onTapGesture { onOpenTrack(row.title, row.artist) }
        .keyboardPressable { onOpenTrack(row.title, row.artist) }
        .help(L10n.t("在 Apple Music 中打开"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.t("在 Apple Music 中打开")))
        .accessibilityAction { onOpenTrack(row.title, row.artist) }
    }

    /// 一页本机记录(已从新到旧)加日期分隔行,整页一次分组(同 `items`)。
    private static func localItems(_ rows: [LastfmLocalRecent.Row]) -> [LocalItem] {
        var out: [LocalItem] = []
        for day in RelativeDayFormat.dayGroups(rows.map(\.date)) {
            out.append(.header(id: day.group.id, label: day.label))
            out += day.group.range.map { .row(rows[$0]) }
        }
        return out
    }

    // MARK: 格式化

    private static func agoText(_ date: Date) -> String {
        let mins = Int(Date().timeIntervalSince(date) / 60)
        if mins < 1 { return L10n.t("刚刚更新") }
        if mins < 60 { return String(format: L10n.t("%@ 分钟前更新"), "\(mins)") }
        return String(format: L10n.t("%@ 小时前更新"), "\(mins / 60)")
    }
}

/// 停播页「播放记录」的两种摆法,存在 `np:idleRecentStyle`。见 07 章决策 232。
enum RecentListStyle: String, CaseIterable {
    case albums, list

    static let defaultsKey = "np:idleRecentStyle"

    var title: String {
        switch self {
        case .albums: return L10n.t("唱片")
        case .list: return L10n.t("列表")
        }
    }
}

/// 「今天 / 昨天 / 8月16日」这套日期分隔行文案,和 HH:mm 时间戳格式化——歌词窗口的
/// 「播放记录」面板两种状态(已连 Last.fm 的 RecentListensPanel / 未连的
/// PendingListensPanel,见 LyricsWindowView.swift)共用同一份,不各写一份让两个列表
/// 的日期分组标准跑偏。
///
/// 列表的分隔行**刻意不带条数** —— 一页可能只有一部分数据,写「今天 · 12 首」容易被读成
/// 全天真值;唱片墙的组头只在那一天整天都在这一页、而且这天已经取全时才带。
enum RelativeDayFormat {
    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 跟 App 界面语言走,理由同 IdleStandbyView.dayFormatter。今年以内的日子不带年,别的年份带年。
    private static var dayFormatterCache: (id: String, monthDay: DateFormatter, yearMonthDay: DateFormatter)?
    private static func dayFormatter(showsYear: Bool) -> DateFormatter {
        let locale = L10n.locale
        if let cached = dayFormatterCache, cached.id == locale.identifier {
            return showsYear ? cached.yearMonthDay : cached.monthDay
        }
        func make(_ template: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = locale
            f.setLocalizedDateFormatFromTemplate(template)
            return f
        }
        let cached = (id: locale.identifier, monthDay: make("Md"), yearMonthDay: make("yMd"))
        dayFormatterCache = cached
        return showsYear ? cached.yearMonthDay : cached.monthDay
    }

    static func dayLabel(_ date: Date) -> String { dayGroups([date])[0].label }

    /// 一串时刻(按时间排好)分成按天的组,各带分隔行文案。整张列表一次算:日历只按出现的天数查、每组只格式化一次,
    /// 别在列表里逐行调 `dayLabel`(见 07 章决策 225)。分组和组头的身份按那一天(`RelativeDayGroup`),不按文案(见 07 章决策 226)。
    static func dayGroups(_ dates: [Date]) -> [(group: RelativeDayGroup, label: String)] {
        RelativeDay.groups(dates).map { group in
            let label: String
            switch group.day {
            case .today: label = L10n.t("今天")
            case .yesterday: label = L10n.t("昨天")
            case .day(let midnight): label = dayFormatter(showsYear: group.showsYear).string(from: midnight)
            }
            return (group, label)
        }
    }
}

// MARK: - 没连 Last.fm 时的替代内容:本地待补提交

/// 没连 Last.fm 时,「播放记录」类面板显示的内容:本地静默记的、还没提交的收听
/// (引擎不管连没连账号都在往本地记,见 ScrobbleBackfillService 类头注释)。
/// 跟设置页「账号 → Last.fm」标签的 pendingListensRow 共用同一个数据源、同一套
/// "多久算太旧"的规则,不在这里另起一份判定;比那边多了一段 5 秒 mtime 轮询——那边
/// 挂在整张设置卡上跟着卡的生命周期走,这里没有更外层的卡可挂,自己管自己的。
///
/// 两处消费:歌词窗口的「播放记录」按钮(LyricsWindowView.ListenHistoryPane)
/// 和停播页右列(IdleStandbyView),跟 RecentListensPanel 同一个道理放在同一个文件——
/// 「连了 Last.fm 用哪份数据、没连用哪份数据」这套判断只该有一处。`showsCard`/`onArtwork`
/// 两个外观参数跟 RecentListensPanel 同一套,理由见那边的声明处注释。
///
/// 只读:不提供补提交/删除。补提交需要连账号(没连提交不到任何地方去,跟
/// 设置 Last.fm 页「补交」只在连着账号时给同一个理由);删除留给设置页那边
/// 已有的、更完整的管理入口(能悬停删单条),这里给一个"前往连接"的入口就够了。
struct PendingListensPanel: View {
    /// 点一行 = 在 Apple Music 里打开这首歌——跟 RecentListensPanel 的 onOpenTrack 同一个
    /// 语义、同一份实现(两处调用点本来就把同一个闭包传给了两个面板,见其声明处注释)。
    /// 补上:之前这个面板是纯只读展示,没有点击跳转,跟"已连接"那份体验不一致。
    var onOpenTrack: (String, String) -> Void
    var showsCard = true
    var onArtwork = false

    @ObservedObject private var backfill = ScrobbleBackfillService.shared
    @ObservedObject private var pendingCovers = PendingListenCovers.shared
    @State private var hoveredID: String?
    /// 排好序、分好组的行,按待补清单换过几次和今天是哪天记住:悬停、轮询空跑都不重排(见 07 章决策 226)。
    @State private var itemsMemo = KeyedMemo<ItemsKey, [Item]>()
    /// 行里的封面在 body 里现查本机缓存(见 row):缓存换了内容要重绘一次,不然启动那一刻没解码完查空的行一直是占位。
    @State private var enrichVersion: EnrichCacheReader.ContentVersion?

    private enum Item: Identifiable {
        case header(id: String, label: String)
        case row(ScrobbleBackfillService.Item)
        var id: String {
            switch self {
            case .header(let id, _): return "h:" + id
            case .row(let i): return "r:\(i.uts)"
            }
        }
    }

    /// 上一拍看到的收听日志修改时间;外层 nil 是还没看过,内层 nil 是文件不在。
    @State private var listenLogSeen: Date??

    /// 分组结果取决于哪份清单、今天是哪天(「今天 / 昨天」)、界面语言(组头文案)。
    private struct ItemsKey: Equatable {
        let generation: Int
        let today: Date
        let locale: String
    }

    private var primaryTextColor: Color { onArtwork ? .white : .primary }
    private var secondaryTextColor: Color { onArtwork ? .white.opacity(0.6) : .secondary }
    private var tertiaryTextColor: Color { onArtwork ? .white.opacity(0.4) : Color(nsColor: .tertiaryLabelColor) }
    private var hoverFillColor: Color { onArtwork ? .white.opacity(0.10) : Color.primary.opacity(0.07) }

    var body: some View {
        let _ = enrichVersion
        VStack(alignment: .leading, spacing: 0) {
            header
            content
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .listPanelCard(showsCard)
        .onAppear { backfill.refreshPending() }
        .onReceive(LocalPlaybackSource.shared.$enrichContentVersion.removeDuplicates()) { enrichVersion = $0 }
        // 面板看得见的这段时间里盯住收听日志:同 AccountLinkingTab.pendingListensRow
        // 那份 5 秒 mtime 轮询(理由同它的注释:按秒轮询引擎子进程太重,
        // stat 一个文件几乎免费,变了才真去重算)。看不见期间变过的,重新露出来那一拍补上。
        .background { WindowPoll("pending-listens", every: 5) { refreshIfListenLogMoved() } }
    }

    private func refreshIfListenLogMoved() {
        let now = ScrobbleBackfillService.listenLogModifiedAt()
        guard let seen = listenLogSeen else {
            listenLogSeen = .some(now)
            return
        }
        guard now != seen, !backfill.busy else { return }
        listenLogSeen = .some(now)
        backfill.refreshPending()
    }

    // MARK: 卡头

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // 开这块面板的入口(歌词窗口那颗胶囊、停播页)都叫「播放记录」,卡头跟它同名,不叫
            // 「待补交的收听」那种一看像出错待办的话(见 12 章决策 228)。
            Text(L10n.t("播放记录"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(secondaryTextColor)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if backfill.busy { ProgressView().controlSize(.small) }
            // 这份收听两边都能补交:放得下时两颗「连接 Last.fm…」「连接 ListenBrainz…」,窄到放不下退成一颗「连接账号…」进 Last.fm 页
            // (那页的欢迎卡讲两边怎么连),再窄只留图标。标题先占位,按钮让着它。见 12 章决策 131。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    connectButton(L10n.t("连接 Last.fm…"), to: .lastfm)
                    connectButton(L10n.t("连接 ListenBrainz…"), to: .listenBrainz)
                }
                connectButton(L10n.t("连接账号…"), to: .lastfm)
                connectIconButton
            }
        }
        .padding(.bottom, 10)
    }

    /// 深链到设置的账号详情页——跟歌词窗口"收听次数"那行(见 InfoPanelListeningRows)同一套跳转机制:requestSettings 落信箱 +
    /// NSApp.activate + openSettings,两条路都要发,窗口未建/已开着都能对(见 AppActions.requestSettings 注释)。
    private func connectButton(_ title: String, to destination: AccountDestination) -> some View {
        Button {
            AppActions.shared.requestSettings(.account(destination))
            NSApp.activate(ignoringOtherApps: true)
            AppActions.shared.openSettings?()
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(.glassIcon())
        .foregroundStyle(secondaryTextColor)
    }

    /// 窄到连「连接账号…」都放不下时只留图标,去处同它。
    private var connectIconButton: some View {
        Button {
            AppActions.shared.requestSettings(.account(.lastfm))
            NSApp.activate(ignoringOtherApps: true)
            AppActions.shared.openSettings?()
        } label: {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(.glassIcon())
        .foregroundStyle(secondaryTextColor)
        .help(L10n.t("连接账号…"))
        .accessibilityLabel(L10n.t("连接账号…"))
    }

    // MARK: 列表

    @ViewBuilder private var content: some View {
        let listed = self.items
        if listed.isEmpty {
            // 居中写明这块是什么:没连账号时本机照样记,连上就补交(见 12 章决策 228)。
            VStack(spacing: 6) {
                Text(L10n.t("暂无播放记录"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(secondaryTextColor)
                Text(L10n.t("这里显示本机记录的播放，连接账号可同步"))
                    .font(.system(size: 11))
                    .foregroundStyle(tertiaryTextColor)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(listed) { item in
                        switch item {
                        case .header(_, let label):
                            Text(label)
                                .font(.system(size: 10.5))
                                .foregroundStyle(tertiaryTextColor)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                                .padding(.horizontal, 4)
                        case .row(let listen):
                            row(listen)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ item: ScrobbleBackfillService.Item) -> some View {
        let hovering = hoveredID == "r:\(item.uts)"
        return HStack(spacing: 10) {
            // 待补条目本身不带图:本机缓存、Last.fm 统计查到过的、按需查 Apple Music 目录(PendingListenCovers)。
            // 都没有时画按歌手着色的音符占位,跟 RecentListensPanel 未命中时一致。
            CachedImage(url: pendingCovers.url(artist: item.artist, title: item.title, album: item.album)) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LastfmStatsSection.stableColor(for: item.artist).opacity(0.5))
                    Image(systemName: "music.note")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .task(id: PendingListenCovers.key(artist: item.artist, title: item.title)) {
                await pendingCovers.request(artist: item.artist, title: item.title, album: item.album)
            }
            Text("\(item.title) · \(item.artist)")
                .font(.system(size: 12.5))
                .foregroundStyle(primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            Text(RelativeDayFormat.timeFormatter.string(
                from: Date(timeIntervalSince1970: TimeInterval(item.uts))))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(tertiaryTextColor)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? hoverFillColor : .clear))
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? "r:\(item.uts)" : (hoveredID == "r:\(item.uts)" ? nil : hoveredID) }
        // 跟 RecentListensPanel 同一个语义:music:// 原生跳页,不动播放队列、不算起播。
        .onTapGesture { onOpenTrack(item.title, item.artist) }
        .keyboardPressable { onOpenTrack(item.title, item.artist) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.t("在 Apple Music 中打开")))
        .accessibilityAction { onOpenTrack(item.title, item.artist) }
        .help(L10n.t("在 Apple Music 中打开"))
    }

    // MARK: 数据

    /// 行 + 日期分隔行,倒序(最近的在最上面,跟 RecentListensPanel 一致)。
    private var items: [Item] {
        let key = ItemsKey(generation: backfill.pendingGeneration, today: Calendar.current.startOfDay(for: Date()),
                           locale: L10n.locale.identifier)
        return itemsMemo.value(for: key) { Self.grouped(backfill.pending?.items ?? []) }
    }

    private static func grouped(_ pending: [ScrobbleBackfillService.Item]) -> [Item] {
        let rows = pending.sorted { $0.uts > $1.uts }
        var out: [Item] = []
        for day in RelativeDayFormat.dayGroups(rows.map { Date(timeIntervalSince1970: TimeInterval($0.uts)) }) {
            out.append(.header(id: day.group.id, label: day.label))
            out += day.group.range.map { .row(rows[$0]) }
        }
        return out
    }
}

extension View {
    /// 停播页里这两块面板的卡片:玻璃卡,同设置页(`settingsCardBackground`)。歌词窗口那边传 `showsCard: false`,不画。
    @ViewBuilder
    func listPanelCard(_ shows: Bool) -> some View {
        if shows {
            settingsCardBackground(cornerRadius: 18)
        } else {
            self
        }
    }
}
