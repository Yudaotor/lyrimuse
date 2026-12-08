import AppKit
import LyrimuseCore
import SwiftUI

/// 设置 ListenBrainz 页连接卡下面的分段内容:「统计」(统计卡今天 / 近 7 天 / 累计 + 最近记录,带正在播放和封面)和「规则」
/// (「统计来源」)。数据只读 `ListenBrainzStatsService`,不受「统计来源」偏好影响(详情页各看各的)。Last.fm 页的视图不复用到这里。
/// 见 12 章决策 126。
struct ListenBrainzStatsSection: View {
    enum Tab: String {
        case stats
        /// 「规则」段(深链和存下来的值是 settings,跟 Last.fm 页同一个叫法)。
        case settings
    }

    let selected: Tab

    @ObservedObject private var stats = ListenBrainzStatsService.shared
    @ObservedObject private var settings = AppSettings.shared

    private static let coverSize: CGFloat = 30
    private static let coverRadius: CGFloat = 7

    var body: some View {
        switch selected {
        case .stats:
            statsCard
            recentCard
                .settingsPolling(every: 60, runsOnAppear: true) { stats.refreshBaseline() }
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
            LazyVStack(spacing: 0) {
                if let playing { row(playing) }
                ForEach(rows) { row($0) }
                if stats.recentTotalPages > 1 { pager }
            }
            .padding(.vertical, 5)
        }
    }

    private func row(_ track: ListeningRecentTrack) -> some View {
        HStack(spacing: 10) {
            CachedImage(url: stats.coverURL(for: track)) {
                RoundedRectangle(cornerRadius: Self.coverRadius).fill(.quaternary)
            }
            .frame(width: Self.coverSize, height: Self.coverSize)
            .clipShape(RoundedRectangle(cornerRadius: Self.coverRadius))
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.system(size: 13)).lineLimit(1)
                Text(track.artist).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let date = track.date {
                Text(Self.relative(date))
                    .font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                    .help(Self.absolute(date))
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
        .accessibilityElement(children: .combine)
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
        case .lastfm: return String(format: L10n.t("停播页、播放记录和今日收听显示 %@ 的数据"), "Last.fm")
        case .listenBrainz: return String(format: L10n.t("停播页、播放记录和今日收听显示 %@ 的数据"), "ListenBrainz")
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
