import AppKit
import LyrimuseCore
import SwiftUI

/// 设置 ListenBrainz 页连接卡下面的分段内容:「统计」(统计卡今天 / 近 7 天 / 累计 + 最近记录,带正在播放、封面、「第 N 次」、每行的心;
/// 收听历史的同步状态)、「榜单」「足迹」(跟 Last.fm 页同一份视图 `ListeningChartCard` / `ListeningFootprintView`)和「规则」(「统计来源」)。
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
    /// 足迹段热力图的年份,0 = 最近一个有数据的年。
    @State private var heatmapYear = 0
    @State private var expandedArtist: String?
    @State private var artistShowsTen: Set<String> = []

    private static let coverSize: CGFloat = 30
    private static let coverRadius: CGFloat = 7

    var body: some View {
        switch selected {
        case .stats:
            statsCard
            recentCard
                .settingsPolling(every: 60, runsOnAppear: true) { stats.refreshBaseline() }
            historyCard
                .task(id: stats.user ?? "") { history.ensureSynced(force: false) }
        case .chart:
            ListeningChartCard(stats: stats, keys: .listenBrainz, expandedArtist: $expandedArtist, artistShowsTen: $artistShowsTen)
                .background { LastfmGlassGlow() }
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
            sourceCard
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

    private var recentCard: some View {
        SettingsCard(cornerRadius: 18) {
            HStack(alignment: .firstTextBaseline, spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                Text(L10n.t("最近记录")).font(.system(size: 13))
                Spacer(minLength: 12)
                headerStatus
                Button { stats.refreshBaseline(force: true) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.glassIcon())
                .disabled(stats.refreshing || stats.debugPreview != nil)
                .help(L10n.t("刷新"))
                .accessibilityLabel(L10n.t("刷新"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            CardDivider()
            recentContent
        }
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
                    Text(L10n.t("未能获取最近记录"))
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
            let counts = ordinals(rows)
            LazyVStack(spacing: 0) {
                if let playing { row(playing, ordinal: nil) }
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, track in row(track, ordinal: counts[i]) }
                if stats.recentTotalPages > 1 { pager }
            }
            .padding(.vertical, 5)
            .onAppear { love.loadRows(rows) }
            .onChange(of: rows.map(\.id)) { love.loadRows(rows) }
        }
    }

    /// 「第 N 次」:汇总里这一族的次数,第 2 页起减掉前几页里更新的同曲收听(拼不齐时不显示,同 Last.fm 那份)。汇总没建成时都不显示。
    private func ordinals(_ rows: [ListeningRecentTrack]) -> [Int?] {
        ordinalMemo.result(
            rows: rows.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            rowTotals: rows.map { stats.ordinalTotal(artist: $0.artist, title: $0.title) },
            preceding: stats.precedingRows()?.map { RecentListMemo.Row(artist: $0.artist, title: $0.title) },
            hidden: rows.map { _ in false }).counts
    }

    private func row(_ track: ListeningRecentTrack, ordinal: Int?) -> some View {
        ListenBrainzRecentRow(track: track, ordinal: ordinal, cover: stats.coverURL(for: track),
                              loved: love.isRowLoved(track), canLove: love.canWrite || love.debugPreview != nil,
                              coverSize: Self.coverSize, coverRadius: Self.coverRadius,
                              timeText: track.date.map(Self.relative), timeHelp: track.date.map(Self.absolute)) {
            love.toggleRow(track)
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
            Text(verbatim: "\(stats.recentPage) / \(stats.recentTotalPages)")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            pagerButton(systemImage: "chevron.right", label: L10n.t("下一页"), enabled: stats.recentPage < stats.recentTotalPages) {
                stats.goToPage(stats.recentPage + 1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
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

    private var sourceCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: "chart.bar.xaxis", title: L10n.t("统计来源"), subtitle: Self.sourceSubtitle(settings.listeningStatsSource)) {
                SettingsGlassTabPicker(selection: $settings.listeningStatsSource,
                                       options: ListeningStatsSourcePreference.allCases,
                                       label: Self.sourceLabel, compact: true)
            }
        }
    }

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

    /// 今天的写 HH:mm,别的日子写月日和时刻(按界面语言)。
    private static func relative(_ date: Date) -> String {
        guard !Calendar.current.isDateInToday(date) else { return RelativeDayFormat.timeFormatter.string(from: date) }
        return date.formatted(Date.FormatStyle(locale: L10n.locale).month(.defaultDigits).day().hour().minute())
    }

    private static func absolute(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: L10n.locale))
    }
}

/// ListenBrainz 页最近记录的一行:封面、歌名、歌手、「第 N 次」、心、时间。已喜欢常驻实心红心,点它取消;没喜欢的只在悬停这一行时
/// 露出空心,点它喜欢(同 Last.fm 那份的交互,`ListenBrainzLoveModel.toggleRow`)。写不了(没令牌)时只显示已喜欢、不给点;
/// 正在播放那一行没有心和次数。
private struct ListenBrainzRecentRow: View {
    let track: ListeningRecentTrack
    let ordinal: Int?
    let cover: URL?
    let loved: Bool?
    let canLove: Bool
    let coverSize: CGFloat
    let coverRadius: CGFloat
    let timeText: String?
    let timeHelp: String?
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            CachedImage(url: cover) {
                RoundedRectangle(cornerRadius: coverRadius).fill(.quaternary)
            }
            .frame(width: coverSize, height: coverSize)
            .clipShape(RoundedRectangle(cornerRadius: coverRadius))
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.system(size: 13)).lineLimit(1)
                Text(track.artist).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let timeText {
                if let ordinal {
                    Text(String(format: L10n.t("第 %@ 次"), "\(ordinal)"))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                heart
                Text(timeText)
                    .font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                    .help(timeHelp ?? "")
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "waveform").font(.system(size: 10))
                    Text(L10n.t("正在播放"))
                }
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }

    /// 心那一格固定宽,有没有心行尾都对齐。
    @ViewBuilder private var heart: some View {
        let isLoved = loved == true
        let canTap = canLove && (track.recordingMBID != nil || track.recordingMSID != nil)
        Group {
            if isLoved || (hovered && canTap) {
                Button(action: toggle) {
                    Image(systemName: isLoved ? "heart.fill" : "heart")
                        .font(.system(size: 11))
                        .foregroundStyle(isLoved ? Color.red : Color.secondary)
                }
                .buttonStyle(.glassIcon())
                .disabled(!canTap)
                .help(L10n.t(isLoved ? "已在 ListenBrainz 上喜欢" : "在 ListenBrainz 上喜欢"))
                .accessibilityLabel(L10n.t(isLoved ? "已在 ListenBrainz 上喜欢" : "在 ListenBrainz 上喜欢"))
            } else {
                Color.clear
            }
        }
        .frame(width: 18, height: 18)
    }
}
