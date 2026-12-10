import AppKit
import LyrimuseCore
import SwiftUI

/// 设置 ListenBrainz 页连接卡下面的分段内容:「统计」(统计卡今天 / 近 7 天 / 累计 + 最近记录,带正在播放、封面、「第 N 次」、每行的心,
/// 行的点开、悬停、连播折组、相对时间和右键菜单同 Last.fm 页;收听历史的同步状态)、「榜单」「足迹」(跟 Last.fm 页同一份视图 `ListeningChartCard` / `ListeningFootprintView`)和「规则」(「统计来源」)。
/// 数据只读 `ListenBrainzStatsService` / `ListenBrainzLoveModel`,不受「统计来源」偏好影响(详情页各看各的)。
/// 这个视图在连着时常驻挂载(切段只换 `selected`),热力图年份、歌手展开这些界面状态切段不丢。见 12 章决策 126、127、128。
struct ListenBrainzStatsSection: View {
    enum Tab: String {
        case stats, chart, footprint
        /// 「规则」段(深链和存下来的值是 settings,跟 Last.fm 页同一个叫法)。
        case settings
    }

    let selected: Tab

    @ObservedObject private var stats = ListenBrainzStatsService.shared
    @ObservedObject private var history = ListenBrainzStatsService.shared.history
    @ObservedObject private var love = ListenBrainzLoveModel.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var ordinalMemo = RecentListMemo()
    /// 展开着的连播组(组里最新那一行的 id)。
    @State private var expandedRuns: Set<String> = []
    /// 尾格宽度:卡片量出来的这一格在当前语言下最宽能有多宽(同 Last.fm 那张卡)。
    @State private var trailingWidth = recentRowTrailingMinWidth
    /// 设置窗口看不看得见。右键菜单的链接只在「统计」「榜单」段挂着、且窗口看得见时才算。
    @Environment(\.previewHostVisible) private var windowVisible
    /// 足迹段热力图的年份,0 = 最近一个有数据的年。
    @State private var heatmapYear = 0
    @State private var expandedArtist: String?
    @State private var artistShowsTen: Set<String> = []
    /// 「最近记录」卡收起(同 Last.fm 那张,各存一份)。
    @AppStorage("np:listenBrainzRecentCollapsed") private var recentCollapsed = false
    /// 翻页器页码框的文本:页码换了就覆盖,输入期间不打断(同 Last.fm 那张)。
    @State private var pageInput = "1"

    /// 一处要右键链接的地方挂上 / 撤下、窗口看得见与否,登记给服务(`setAppLinksOnScreen(_:surface:)`)。
    private struct AppLinksOnScreen: ViewModifier {
        let stats: ListenBrainzStatsService
        let surface: ListenBrainzStatsService.AppLinksSurface
        let visible: Bool

        func body(content: Content) -> some View {
            content
                .onAppear { stats.setAppLinksOnScreen(visible, surface: surface) }
                .onDisappear { stats.setAppLinksOnScreen(false, surface: surface) }
                .onChange(of: visible) { _, visible in stats.setAppLinksOnScreen(visible, surface: surface) }
        }
    }

    private static let coverSize: CGFloat = 30
    private static let coverRadius: CGFloat = 7

    var body: some View {
        switch selected {
        case .stats:
            statsCard
            recentCard
                .settingsPolling(every: 60, runsOnAppear: true) { stats.refreshBaseline() }
                // 本机缓存自己会变(引擎补上链接、封面):输入没变时只是一次比较。
                .settingsPolling(every: 10) { stats.refreshAppLinks() }
                .modifier(AppLinksOnScreen(stats: stats, surface: .recent, visible: windowVisible && !recentCollapsed))
                .modifier(DeleteListenAlerts(stats: stats))
            historyCard
                .task(id: stats.user ?? "") { history.ensureSynced(force: false) }
        case .chart:
            ListeningChartCard(stats: stats, keys: .listenBrainz, expandedArtist: $expandedArtist, artistShowsTen: $artistShowsTen)
                .background { LastfmGlassGlow() }
                // 右键链接、本机封面兜底同「统计」段一样按 10 秒比一次输入。
                .settingsPolling(every: 10) { stats.refreshAppLinks() }
                .modifier(AppLinksOnScreen(stats: stats, surface: .chart, visible: windowVisible))
        case .footprint:
            ListeningFootprintView(stats: stats, keys: .listenBrainz, heatmapYear: $heatmapYear)
                // 那年今日要等收听历史汇总建成(要靠日桶挑哪几天去取),建成之前这一轮是空操作,2 分钟后再来;跨零点也靠它。
                .settingsPolling(every: 120, runsOnAppear: true) {
                    history.ensureSynced(force: false)
                    stats.refreshOnThisDay(force: false)
                    stats.refreshArtistRegionsIfChanged()
                }
                .onChange(of: history.ready) { _, ready in if ready { stats.refreshOnThisDay(force: false) } }
        case .settings:
            ListeningStatsSourceCard(onlyWhenBothConnected: false)
        }
    }

    // MARK: - 三个数

    private var statsCard: some View {
        SettingsCard(cornerRadius: 18) {
            HStack(spacing: 0) {
                statCell(stats.overview.map { $0.today.formatted() }, label: L10n.t("今天"))
                Divider().padding(.vertical, 10)
                statCell(stats.overview.map { $0.week.formatted() + (stats.weekIsLowerBound ? "+" : "") }, label: L10n.t("近 7 天"))
                Divider().padding(.vertical, 10)
                statCell(stats.overview.map { $0.total.formatted() }, label: L10n.t("累计"))
            }
            if stats.baselineFailed, stats.overview == nil, stats.rateLimitedUntil == nil, !stats.refreshing {
                CardDivider()
                HStack(spacing: 8) {
                    Text(L10n.t("未能获取最近记录")).font(.caption).foregroundStyle(.secondary)
                    Button(L10n.t("重试")) { stats.refreshBaseline(force: true) }
                        .controlSize(.small)
                        .buttonBorderShape(.capsule)
                        .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
        }
    }

    private func statCell(_ text: String?, label: String) -> some View {
        VStack(spacing: 2) {
            Text(text ?? "—")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(text == nil ? .secondary : .primary)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    // MARK: - 最近记录

    /// 卡头整块点着收起 / 展开(`LastfmStatsSection.collapsibleHeader`);收起时更新时刻和刷新照常在。见 12 章决策 137。
    private var recentCard: some View {
        SettingsCard(cornerRadius: 18) {
            LastfmStatsSection.collapsibleHeader(icon: "clock", title: L10n.t("最近记录"),
                                                 collapsed: $recentCollapsed, fixedTitle: true) {
                headerStatus
                Button {
                    stats.refreshBaseline(force: true)
                    love.reloadRows([stats.recentPage == 1 ? stats.nowPlaying : nil].compactMap { $0 } + stats.recent)
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.glassIcon())
                .disabled(stats.refreshing || stats.debugPreview != nil)
                .help(L10n.t("刷新"))
                .accessibilityLabel(L10n.t("刷新"))
            }
            if !recentCollapsed {
                CardDivider()
                recentContent
            }
        }
        .onAppear { pageInput = "\(stats.recentPage)" }
        .onChange(of: stats.recentPage) { _, page in pageInput = "\(page)" }
    }

    /// 卡头尾部:被限速时说一句会自动重试;否则「N 分钟前更新」,上一轮没刷成时变暗、带小叹号(同 Last.fm 那张卡)。
    @ViewBuilder private var headerStatus: some View {
        if stats.rateLimitedUntil != nil {
            Label(L10n.t("请求过多，稍后将自动重试"), systemImage: "hourglass")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if stats.refreshing, stats.recentUpdatedAt == nil {
            ProgressView().controlSize(.small)
        } else if let updated = stats.recentUpdatedAt {
            HStack(spacing: 3) {
                if stats.baselineFailed {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 10))
                }
                Text(Self.agoText(updated))
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .opacity(stats.baselineFailed ? 0.6 : 1)
            .lineLimit(1)
            .help(stats.baselineFailed
                  ? String(format: L10n.t("上次刷新失败，当前显示 %@ 的内容"), Self.absolute(updated))
                  : Self.absolute(updated))
        }
    }

    @ViewBuilder private var recentContent: some View {
        let rows = stats.recent
        let playing = stats.recentPage == 1 ? stats.nowPlaying : nil
        if rows.isEmpty, playing == nil {
            Group {
                if stats.refreshing || stats.recentPaging {
                    ProgressView().controlSize(.small)
                } else if stats.baselineFailed {
                    // 同 Last.fm 那张卡的「加载失败 · 重试」(LastfmStatsSection.retryRow);统计卡的重试只在一个数都没取到时才有。
                    HStack(spacing: 8) {
                        Text(L10n.t("未能获取最近记录"))
                        Button(L10n.t("重试")) { stats.refreshBaseline(force: true) }
                            .buttonStyle(.link)
                    }
                } else if stats.recentUpdatedAt != nil {
                    Text(L10n.t("暂无收听记录"))
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
        } else {
            LazyVStack(spacing: 0) {
                if let playing {
                    ListenBrainzPlayingRow(track: playing, cover: stats.coverURL(for: playing),
                                           coverSize: Self.coverSize, coverRadius: Self.coverRadius)
                }
                ForEach(recentGroups(rows)) { group in
                    if group.entries.count == 1 {
                        row(group.entries[0])
                    } else {
                        let expanded = expandedRuns.contains(group.id)
                        row(group.entries[0], repeatCount: group.entries.count, expanded: expanded) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if expanded { expandedRuns.remove(group.id) } else { expandedRuns.insert(group.id) }
                            }
                        }
                        if expanded {
                            ForEach(group.entries.dropFirst(), id: \.track.id) { row($0, indented: true) }
                        }
                    }
                }
                if stats.recentTotalPages > 1 { pager }
            }
            .padding(.vertical, 5)
            .environment(\.recentTrailingWidth, trailingWidth)
            .background(alignment: .topTrailing) {
                RecentTrailingWidthProbe(times: LastfmStatsSection.relativeSamples(), extra: AnyView(ListenBrainzPlayingLabel()))
            }
            .onPreferenceChange(RecentTrailingWidthKey.self) { trailingWidth = max(recentRowTrailingMinWidth, $0) }
            .onAppear { love.loadRows([playing].compactMap { $0 } + rows) }
            .onChange(of: rows.map(\.id)) { love.loadRows([playing].compactMap { $0 } + rows) }
        }
    }

    /// 一行和它是第几次。
    fileprivate typealias Entry = (track: ListeningRecentTrack, ordinal: Int?)

    /// 连续听同一首的几行折成的一组;id 取组里最新那一行的(新收听进来时下标全体后移,拿下标当 id 会让整张列表被当成替换)。
    fileprivate struct RecentGroup: Identifiable {
        let entries: [Entry]
        var id: String { entries[0].track.id }
    }

    /// 「第 N 次」:汇总里这一族的次数,第 2 页起减掉前几页里更新的同曲收听(拼不齐时不显示,同 Last.fm 那份)。汇总没建成时都不显示。
    /// 本机这一次已经交了、由「正在播放」那一行代表的那一行不显示,但仍算进它下面同曲各行的次数;分组在剔除之后做。
    private func recentGroups(_ rows: [ListeningRecentTrack]) -> [RecentGroup] {
        let absorbed = stats.recentPage == 1 ? stats.liveAbsorbedRecentID : nil
        let result = ordinalMemo.result(
            rows: rows.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            rowTotals: rows.map { stats.ordinalTotal(artist: $0.artist, title: $0.title) },
            preceding: stats.precedingRows()?.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            hidden: rows.map { $0.id == absorbed })
        return result.groups.map { group in RecentGroup(entries: group.map { (track: rows[$0], ordinal: result.counts[$0]) }) }
    }

    /// 最近记录的一行:点开这首歌在 MusicBrainz 上的录音页(没映射上的不可点)、悬停高亮、右键进 App。
    /// - Parameters:
    ///   - repeatCount: 非 nil = 这一行是连播组的组头,歌名后面挂「×N」,点它展开 / 收起。
    ///   - indented: 展开后组里较早的那几次,往里缩一个封面宽。
    private func row(_ entry: Entry, repeatCount: Int? = nil, expanded: Bool = false, indented: Bool = false,
                     onToggle: (() -> Void)? = nil) -> some View {
        let t = entry.track
        let open: (() -> Void)? = stats.trackPageURL(t).map { url in { _ = NSWorkspace.shared.open(url) } }
        return ListenBrainzRecentRow(track: t, ordinal: entry.ordinal, cover: stats.coverURL(for: t),
                                     loved: love.isRowLoved(t), canLove: love.canWrite || love.debugPreview != nil,
                                     coverSize: Self.coverSize, coverRadius: Self.coverRadius,
                                     repeatCount: repeatCount, expanded: expanded, onToggleRun: onToggle, onOpen: open) {
            love.toggleRow(t)
        }
        .padding(.leading, indented ? 14 + Self.coverSize : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { open?() }
        .rowHoverHighlight()
        .trackAppLinksMenu(stats.trackAppLinks(artist: t.artist, title: t.title), title: t.title, artist: t.artist, album: t.album,
                           hasExtra: stats.canDelete(t)) {
            Button(L10n.t("删除这条收听…"), role: .destructive) { stats.requestDelete(t) }
        }
    }

    /// 删除一条收听的确认框(右键「删除这条收听…」),和删除没成时的提示。
    private struct DeleteListenAlerts: ViewModifier {
        @ObservedObject var stats: ListenBrainzStatsService

        func body(content: Content) -> some View {
            content
                .alert(L10n.t("删除这条收听？"),
                       isPresented: Binding(get: { stats.pendingDelete != nil }, set: { if !$0 { stats.pendingDelete = nil } }),
                       presenting: stats.pendingDelete) { row in
                    Button(L10n.t("删除"), role: .destructive) { stats.confirmDelete(row) }
                    Button(L10n.t("取消"), role: .cancel) { stats.pendingDelete = nil }
                } message: { row in
                    Text(String(format: L10n.t("将从 ListenBrainz 删除「%@」的这次收听，整点后生效"), row.title))
                }
                .alert(L10n.t("删除失败，请重试"), isPresented: $stats.deleteFailed) {
                    Button(L10n.t("好"), role: .cancel) {}
                }
        }
    }

    // MARK: - 收听历史

    /// 同步状态;建成之后热力图、收听时段在「足迹」段。
    private var historyCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: "clock.arrow.circlepath", title: L10n.t("收听历史"), subtitle: historySubtitle) {
                historyTrailing
            }
        }
    }

    private var historySubtitle: String {
        if history.rateLimitedUntil != nil { return L10n.t("请求过多，稍后将自动重试") }
        if history.rebuilding, history.ready {
            return String(format: L10n.plural("已同步 %@ 次收听", count: history.listenCount), history.listenCount.formatted())
                + " · " + L10n.t("正在补入 ListenBrainz 上新增的收听")
        }
        switch history.phase {
        case .exporting, .downloading: return L10n.t("正在导出收听历史")
        case .paging(let page, let total):
            let progress = total.map { String(format: L10n.t("首次同步历史中（%1$@/%2$@ 页）"), "\(page)", "\(max($0, page))") }
                ?? L10n.t("正在同步历史")
            return history.exportFellBack ? L10n.t("导出失败，改为逐页读取") + " · " + progress : progress
        case .failed: return L10n.t("同步失败")
        case .done, .idle:
            if history.ready {
                return String(format: L10n.plural("已同步 %@ 次收听", count: history.listenCount), history.listenCount.formatted())
            }
            return L10n.t("正在同步…")
        }
    }

    @ViewBuilder private var historyTrailing: some View {
        switch history.phase {
        case .exporting, .downloading, .paging:
            ProgressView().controlSize(.small)
        case .failed:
            Button(L10n.t("重试")) { history.ensureSynced(force: true) }
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .settingsGlassButtons()
        case .done, .idle:
            if history.ready {
                Button(L10n.t("重新同步")) { history.resync() }
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                    .settingsGlassButtons()
                    .disabled(history.debugPreview != nil)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var pager: some View {
        HStack(spacing: 10) {
            pagerButton(systemImage: "chevron.left", label: L10n.t("上一页"), enabled: stats.recentPage > 1) {
                stats.goToPage(stats.recentPage - 1)
            }
            // 页码可直接输入,回车跳页(前一页没取过时按本机收听历史估,见 `ListenBrainzStatsService.goToPage`)。
            HStack(spacing: 5) {
                Text(L10n.t("第")).font(.caption).foregroundStyle(.secondary)
                TextField("", text: $pageInput)
                    .font(.caption)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .frame(width: LastfmStatsSection.pageInputWidth(totalPages: stats.recentTotalPages))
                    .settingsGlassTextField()
                    .disabled(stats.recentPaging || stats.debugPreview != nil)
                    .onSubmit { submitPageInput() }
                Text(String(format: L10n.t("/ %@ 页"), stats.recentTotalPages.formatted()))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .overlay(alignment: .trailing) {
                if stats.recentPaging { ProgressView().controlSize(.small).offset(x: 24) }
            }
            pagerButton(systemImage: "chevron.right", label: L10n.t("下一页"), enabled: stats.recentPage < stats.recentTotalPages) {
                stats.goToPage(stats.recentPage + 1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    /// 提交页码:乱输、越界夹到合法范围;没翻成(本机历史还没齐、估不出来)时框里回到实际所在的那页。
    private func submitPageInput() {
        let raw = Int(pageInput.trimmingCharacters(in: .whitespaces)) ?? stats.recentPage
        let target = max(1, min(raw, max(stats.recentTotalPages, 1)))
        pageInput = "\(target)"
        guard target != stats.recentPage else { return }
        stats.goToPage(target)
        if !stats.recentPaging { pageInput = "\(stats.recentPage)" }
    }

    private func pagerButton(systemImage: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        let usable = enabled && !stats.recentPaging && stats.debugPreview == nil
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(usable ? Color.primary : Color.secondary.opacity(0.5))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .settingsCardBackground(cornerRadius: 13)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!usable)
    }

    // MARK: - 规则:统计来源

    static func sourceLabel(_ preference: ListeningStatsSourcePreference) -> String {
        switch preference {
        case .auto: return L10n.t("自动")
        case .lastfm: return "Last.fm"
        case .listenBrainz: return "ListenBrainz"
        }
    }

    /// 只说选中的那一档。
    static func sourceSubtitle(_ preference: ListeningStatsSourcePreference) -> String {
        switch preference {
        case .auto: return L10n.t("Last.fm 统计可用时使用 Last.fm，否则使用 ListenBrainz")
        case .lastfm: return String(format: L10n.t("收听统计和喜欢使用 %@"), "Last.fm")
        case .listenBrainz: return String(format: L10n.t("收听统计和喜欢使用 %@"), "ListenBrainz")
        }
    }

    // MARK: - 时间

    private static func agoText(_ date: Date) -> String {
        let mins = Int(Date().timeIntervalSince(date) / 60)
        if mins < 1 { return L10n.t("刚刚更新") }
        if mins < 60 { return String(format: L10n.t("%@ 分钟前更新"), "\(mins)") }
        return String(format: L10n.t("%@ 小时前更新"), "\(mins / 60)")
    }

    private static func absolute(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: L10n.locale))
    }
}

/// ListenBrainz 页最近记录的一行:封面、歌名(连播组组头带「×N」)、歌手、「第 N 次」、心、相对时间(悬停给精确时刻)。
/// 已喜欢常驻实心红心,点它取消;没喜欢的只在悬停这一行时露出空心,点它喜欢(`ListenBrainzLoveModel.toggleRow`)。写不了(没令牌)时
/// 只显示已喜欢、不给点。点开、悬停高亮、右键菜单挂在外面(`ListenBrainzStatsSection.row`)。
private struct ListenBrainzRecentRow: View {
    let track: ListeningRecentTrack
    let ordinal: Int?
    let cover: URL?
    let loved: Bool?
    let canLove: Bool
    let coverSize: CGFloat
    let coverRadius: CGFloat
    let repeatCount: Int?
    let expanded: Bool
    let onToggleRun: (() -> Void)?
    let onOpen: (() -> Void)?
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ListenBrainzRowCover(url: cover, size: coverSize, radius: coverRadius)
            RecentRowNameColumn(title: track.title, artist: track.artist, repeatCount: repeatCount, expanded: expanded,
                                onToggle: onToggleRun, onOpen: onOpen)
            Spacer(minLength: 8)
            PlayCountBadge(artist: track.artist, title: track.title, count: ordinal, unavailable: true,
                           anchorDate: track.date, expectedTotal: nil, service: .listenBrainz)
            ListenBrainzRowHeart(loved: loved == true,
                                 canTap: canLove && (track.recordingMBID != nil || track.recordingMSID != nil), toggle: toggle)
            if let date = track.date {
                RecentRowTrailingCell {
                    Text(LastfmStatsSection.relative(date))
                        .font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                        .help(LastfmStatsSection.absolute(date))
                }
            }
        }
    }
}

/// 「正在播放」那一行(ListenBrainz 的 `playing-now`)。本机正在放的就是这一首时带心(当前这一首的喜欢,`ListenBrainzLoveModel.toggle`)
/// 和本机这一首的「第 N 次」(`nowPlayingCount`,跟歌词窗口同一个数),悬停说「ListenBrainz 已确认收到这次播放」;别的设备在放时
/// 次数按还没落进去的这一次算、心按行自己的号,悬停说在其他设备上播放;本机停在这一首(暂停)时那是本机刚才留下的,不显示。
/// 判据见 `RecentLivePlay`,同 Last.fm 的实时行。本机这一次已经交了时,列表最上面那一行由这一行代表(`liveAbsorbedRecentID`)。
/// 播放状态只经 `LiveRowPlayback` 窄订阅,歌词逐句推进不让它跟着重算。
private struct ListenBrainzPlayingRow: View {
    let track: ListeningRecentTrack
    let cover: URL?
    let coverSize: CGFloat
    let coverRadius: CGFloat
    @ObservedObject private var stats = ListenBrainzStatsService.shared
    @ObservedObject private var love = ListenBrainzLoveModel.shared
    @StateObject private var playback = LiveRowPlayback()

    private var kind: RecentLivePlay.Kind {
        RecentLivePlay.kind(rowTitle: track.title, localTitle: playback.title,
                            localPlaying: playback.isPlayingNow && !playback.isAdBreak)
    }

    private var absorbedID: String? {
        guard kind == .local, stats.recentPage == 1, let row = stats.recent.first,
              let anchor = PlaybackCoordinator.shared.anchor else { return nil }
        let playStart = anchor.fetchedAt.addingTimeInterval(-Double(anchor.progressMs) / 1000)
        return RecentLivePlay.absorbs(rowTitle: row.title, rowDate: row.date, localTitle: playback.title, playStart: playStart)
            ? row.id : nil
    }

    private var ordinal: Int? {
        switch kind {
        case .local: return stats.nowPlayingCount
        case .remote: return stats.remotePlayingOrdinal(artist: track.artist, title: track.title)
        case .staleLocal: return nil
        }
    }

    private var syncKey: String { "\(kind.rawValue)|\(playback.artist)|\(playback.title)|\(track.artist)|\(track.title)" }

    var body: some View {
        Group {
            if kind == .staleLocal {
                Color.clear.frame(height: 0)
            } else {
                HStack(spacing: 10) {
                    ListenBrainzRowCover(url: cover, size: coverSize, radius: coverRadius)
                    RecentRowNameColumn(title: track.title, artist: track.artist,
                                        onOpen: stats.trackPageURL(track).map { url in { NSWorkspace.shared.open(url) } })
                    Spacer(minLength: 8)
                    PlayCountBadge(artist: track.artist, title: track.title, count: ordinal, unavailable: true,
                                   anchorDate: nil, expectedTotal: nil, service: .listenBrainz)
                    if kind == .local {
                        ListenBrainzRowHeart(loved: love.loved == true, canTap: love.target != nil || love.debugPreview != nil) {
                            love.toggle()
                        }
                        .onAppear { love.retain() }
                        .onDisappear { love.release() }
                    } else {
                        ListenBrainzRowHeart(loved: love.isRowLoved(track) == true,
                                             canTap: (love.canWrite || love.debugPreview != nil)
                                                 && (track.recordingMBID != nil || track.recordingMSID != nil)) {
                            love.toggleRow(track)
                        }
                    }
                    RecentRowTrailingCell { ListenBrainzPlayingLabel() }
                        .help(kind == .local ? L10n.t("ListenBrainz 已确认收到这次播放") : L10n.t("在其他设备上播放，ListenBrainz 已收到"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let url = stats.trackPageURL(track) { NSWorkspace.shared.open(url) }
                }
                .rowHoverHighlight()
                .trackAppLinksMenu(stats.trackAppLinks(artist: track.artist, title: track.title),
                                   title: track.title, artist: track.artist, album: track.album)
            }
        }
        .onAppear { sync() }
        .onChange(of: syncKey) { _, _ in sync() }
        .onChange(of: absorbedID) { _, id in if stats.liveAbsorbedRecentID != id { stats.liveAbsorbedRecentID = id } }
        .onDisappear { stats.liveAbsorbedRecentID = nil }
    }

    /// 本机这一首的「第 N 次」跟歌词窗口用同一个键取;换歌、来源切换时重取。
    private func sync() {
        if kind == .local { stats.refreshNowPlayingCount(title: playback.title, artist: playback.artist) }
        if stats.liveAbsorbedRecentID != absorbedID { stats.liveAbsorbedRecentID = absorbedID }
    }
}

private struct ListenBrainzRowCover: View {
    let url: URL?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        CachedImage(url: url) {
            RoundedRectangle(cornerRadius: radius).fill(.quaternary)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}


/// 「正在播放」那一行尾格里的标签;量宽视图里也放一份,样式只写这一处。
private struct ListenBrainzPlayingLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform").font(.system(size: 10))
            Text(L10n.t("正在播放"))
        }
        .font(.caption)
        .foregroundStyle(Color.accentColor)
    }
}

/// 行尾的心:已喜欢常驻实心,点它取消;没喜欢的只在悬停这一行(`recentRowHovered`)时露出空心。格子固定宽,有没有心行尾都对齐。
private struct ListenBrainzRowHeart: View {
    let loved: Bool
    let canTap: Bool
    let toggle: () -> Void
    @Environment(\.recentRowHovered) private var rowHovered

    var body: some View {
        Group {
            if loved || (rowHovered && canTap) {
                Button(action: toggle) {
                    Image(systemName: loved ? "heart.fill" : "heart")
                        .font(.system(size: 11))
                        .foregroundStyle(loved ? Color.red : Color.secondary)
                }
                .buttonStyle(.glassIcon())
                .disabled(!canTap)
                .help(L10n.t(loved ? "已在 ListenBrainz 上喜欢" : "在 ListenBrainz 上喜欢"))
                .accessibilityLabel(L10n.t(loved ? "已在 ListenBrainz 上喜欢" : "在 ListenBrainz 上喜欢"))
            } else {
                Color.clear
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// 「规则」段的「统计来源」卡:共用展示面(停播页、歌词窗口、灵动岛……)的收听统计和喜欢读哪一边(`AppSettings.listeningStatsSource`)。
/// ListenBrainz 页常驻;Last.fm 页只在两个账号都连着时放(`onlyWhenBothConnected`,`ListeningStatsHub.bothConnected`),同一个偏好。
/// 见 12 章决策 131。
struct ListeningStatsSourceCard: View {
    let onlyWhenBothConnected: Bool

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var hub = ListeningStatsHub.shared

    var body: some View {
        if !onlyWhenBothConnected || hub.bothConnected {
            card
        }
    }

    private var card: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: "chart.bar.xaxis", title: L10n.t("统计来源"),
                        subtitle: ListenBrainzStatsSection.sourceSubtitle(settings.listeningStatsSource)) {
                SettingsGlassTabPicker(selection: $settings.listeningStatsSource,
                                       options: ListeningStatsSourcePreference.allCases,
                                       label: ListenBrainzStatsSection.sourceLabel, compact: true)
            }
        }
    }
}
