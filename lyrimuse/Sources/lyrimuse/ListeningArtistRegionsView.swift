import AppKit
import LyrimuseCore
import SwiftUI

/// 「足迹」段歌手地区点开后的完整内容:每个国家或地区一行横条(占比 + 次数),下面一行是这个地区播放最多的几位。
///
/// 数据是数据源的 `artistRegions`:Last.fm 和本机算榜的 ListenBrainz 是引擎后台汇总的(歌手榜前若干位,位数随文件给,
/// 按 MusicBrainz 登记的所属国家或地区加权),ListenBrainz 收听历史汇总建成之前是它离线算的 `artist-map`(只含查得到国家的歌手)。
/// 这里只画。范围由宿主(ListeningFootprintView)持有。
struct ListeningArtistRegionsView<Stats: ListeningStatsSource & ObservableObject>: View {
    @ObservedObject var stats: Stats
    @Environment(\.colorScheme) private var colorScheme
    let span: ListeningHours.Span

    var body: some View {
        // 出现就读一次:统计页那条 2 分钟的定时刷新是先等再刷,只靠它的话页面打开后要空等两分钟。
        content.onAppear { stats.refreshArtistRegionsIfChanged() }
    }

    @ViewBuilder
    private var content: some View {
        if let p = stats.artistRegions[ArtistRegions.period(for: span)], p.covered > 0 {
            let rows = ArtistRegions.rows(p)
            let peak = max(1, rows.map(\.plays).max() ?? 1)
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            Text(label(row.kind))
                                .font(.callout)
                                .foregroundStyle(row.kind == .unresolved || row.kind == .pending ? .secondary : .primary)
                                .lineLimit(1)
                            bar(fraction: CGFloat(row.plays) / CGFloat(peak), color: color(row.kind, isTop: i == 0))
                            Text(ListeningFootprintText.percent(row.plays, of: p.covered))
                                .font(.callout.weight(.semibold)).monospacedDigit()
                                .gridColumnAlignment(.trailing)
                            Text(String(format: L10n.t("%@ 次"), row.plays.formatted()))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                        }
                        if !row.artists.isEmpty {
                            GridRow {
                                // 占位格钉死零宽、歌手名只占横条那一列。`gridCellUnsizedAxes` 的弹性占位会分走一份行宽,跨列的文字
                                // 会把横条列卡在文字宽度,两样有一样网格就撑不满卡片(12 章决策 224)。
                                Color.clear.frame(width: 0, height: 0)
                                Text(row.artists.joined(separator: L10n.t("、")))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.tail)
                            }
                            .padding(.bottom, 5)
                        }
                    }
                }
                if let note = footnote(p) {
                    Text(note)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        } else {
            Text(ListeningFootprintText.regionsPlaceholder(stats, span: span))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
    }

    private func bar(fraction: CGFloat, color: Color) -> some View {
        GeometryReader { geo in
            UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3, style: .continuous)
                .fill(color)
                .frame(width: max(2, geo.size.width * min(1, fraction)))
        }
        .frame(height: 9)
        .frame(maxWidth: .infinity)
    }

    private func label(_ kind: ArtistRegions.Row.Kind) -> String {
        switch kind {
        case .region(let code): return L10n.locale.localizedString(forRegionCode: code) ?? code
        case .other: return L10n.t("其他")
        case .pending: return L10n.t("查询中")
        case .unresolved: return L10n.t("未查到")
        }
    }

    private func color(_ kind: ArtistRegions.Row.Kind, isTop: Bool) -> Color {
        guard case .region = kind else { return Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.18) }
        let levels = colorScheme == .dark ? ListeningHeatmapLevels.darkColors : ListeningHeatmapLevels.lightColors
        guard levels.count == 4 else { return .green }
        return isTop ? levels[3] : levels[2]
    }

    /// 「按前 N 位歌手统计」(N 是引擎写进文件的位数,老文件没写就不显示这一句);日桶同步好了再补「占这段时间
    /// X% 的收听」(日桶按本地天算,跟 Last.fm 的滚动窗口差不到一天,只作说明用)。
    private func footnote(_ p: ArtistRegions.Period) -> String? {
        guard p.topArtists > 0 else { return nil }
        let total = spanTotal()
        guard total > 0, !stats.dailyFullSyncing else {
            return String(format: L10n.plural("按收听最多的前 %@ 位歌手统计", count: p.topArtists), "\(p.topArtists)")
        }
        return String(format: L10n.plural("按收听最多的前 %1$@ 位歌手统计，占此期间收听量的 %2$@", count: p.topArtists),
                      "\(p.topArtists)", ListeningFootprintText.percent(min(p.covered, total), of: total))
    }

    private func spanTotal() -> Int {
        let days: Int? = switch span {
        case .month: 30
        case .year: 365
        case .overall: nil
        }
        guard let days else { return stats.dailyCounts.values.reduce(0, +) }
        let cal = Calendar.current
        guard let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: Date())) else { return 0 }
        let cutoff = LastfmStatsService.dayKey(start)
        return stats.dailyCounts.reduce(0) { $0 + ($1.key >= cutoff ? $1.value : 0) }
    }
}
