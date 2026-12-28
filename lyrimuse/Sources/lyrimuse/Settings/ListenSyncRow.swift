import LyrimuseCore
import SwiftUI

/// 两页「规则」段的「从 Last.fm 同步」(ListenBrainz 页)/「从 ListenBrainz 同步」(Last.fm 页)那一行,两个账号都连着时才放。
/// 状态机在 `ListenSyncService`,画哪一种由 Core `ListenSyncRules.rowState` 定;进度、结果、「查看…」浮层的写法同「补交本机记录」。
/// ListenBrainz → Last.fm 读不了 Last.fm 时下面按来源一组一个勾选框,点「同步」先弹确认框。最下面是这个方向的「自动同步」
/// (`ListenSyncAutoRow`)。见 12 章决策 160、161。
struct ListenSyncRow: View {
    let direction: ListenSyncDirection
    @ObservedObject private var service: ListenSyncService
    @ObservedObject private var monitor = ListenBrainzServicesMonitor.shared
    @ObservedObject private var mirrorStatus = LastfmMirrorStatusWatcher.shared
    @ObservedObject private var config = ConfigStore.shared

    init(direction: ListenSyncDirection) {
        self.direction = direction
        _service = ObservedObject(wrappedValue: ListenSyncService.shared(direction))
    }

    // config、mirrorStatus 留着订阅:换 key、只读结论变了要重画。
    private var lastfmReadsBlocked: Bool { ListenBrainzLastfmHistoryStore.lastfmReadsBlocked() }

    private var state: ListenSyncRowState {
        service.rowState(websiteImportsLastfm: monitor.services?.contains(ListenBrainzServices.lastfm) == true,
                         lastfmReadsBlocked: lastfmReadsBlocked)
    }

    var body: some View {
        let state = state
        SettingsRow(icon: "arrow.triangle.2.circlepath", title: title, subtitle: subtitle(state), help: help,
                    trailingWrapsBelow: true, subtitleKeepsLine: true) {
            trailing(state)
        }
        .onAppear {
            service.refreshIfStale()
            monitor.refreshIfStale()
        }
        if Self.showsSourceChoices(state), service.pending?.sourceGrouped == true, let sources = service.pending?.sources, !sources.isEmpty {
            ForEach(sources, id: \.key) { source in
                CardDivider()
                SettingsSubRow(title: Self.sourceName(source),
                               subtitle: String(format: L10n.plural("%@ 次收听", count: source.count), source.count.formatted())) {
                    SettingsSwitch(isOn: Binding(get: { service.selectedSources.contains(source.key) },
                                             set: { service.setSource(source.key, on: $0) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(service.running)
                }
            }
        }
        CardDivider()
        ListenSyncAutoRow(direction: direction, service: service, lastfmReadsBlocked: lastfmReadsBlocked)
    }

    /// 按来源分组时勾选框在不在:分组那一态,和跑完之后结果那一句下面(剩下的来源接着勾)。
    static func showsSourceChoices(_ state: ListenSyncRowState) -> Bool {
        switch state {
        case .grouped, .finished, .runFailed: return true
        default: return false
        }
    }

    private var title: String {
        direction == .lastfmToListenBrainz ? L10n.t("从 Last.fm 同步") : L10n.t("从 ListenBrainz 同步")
    }

    private var help: String {
        direction == .lastfmToListenBrainz
            ? L10n.t("将最近 30 天仅在 Last.fm 上的收听添加到 ListenBrainz，两边都有的不会重复添加；更早的可从文件导入")
            : L10n.t("将仅在 ListenBrainz 上的收听添加到 Last.fm，两边都有的收听不会重复添加")
    }

    @ViewBuilder
    private func trailing(_ state: ListenSyncRowState) -> some View {
        switch state {
        case .importing:
            Button(L10n.t("前往 ListenBrainz…")) {
                monitor.recheckWhenBack()
                ExternalOpener.open(ListenBrainzLinks.musicServicesPage)
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        case .needsPro:
            HStack(spacing: 6) {
                Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }
                // 没 Pro 时把历史带过来走下面「从文件导入」,不指 ListenBrainz 网站的 Last.fm 导入(会跟这边提交的重复)。
                Button(L10n.t("从文件导入")) { ListenBrainzLastfmHistoryStore.reveal(.importFile) }
                    .hoverNote(L10n.t("先在导出网站导出，再在下方选择文件"))
                Button(L10n.t("同步")) {}.disabled(true)
            }
            .fixedSize()
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        case .running, .lookingUp, .counting:
            ProgressView().controlSize(.small)
        default:
            if hasList {
                HStack(spacing: 6) {
                    Button(L10n.t("查看…")) { service.listPresented = true }
                        .popover(isPresented: $service.listPresented, arrowEdge: .bottom) {
                            ListenSyncListView(service: service)
                        }
                    Button(L10n.t("同步")) { service.requestSync() }
                        .disabled(service.busy || !ListenSyncRules.canSync(state, counts: service.counts))
                        .alert(String(format: L10n.plural("将 %@ 次收听添加到 Last.fm？", count: service.counts?.selected ?? 0),
                                      (service.counts?.selected ?? 0).formatted()),
                               isPresented: $service.confirmPresented) {
                            Button(L10n.t("同步")) { service.startSync() }
                            Button(L10n.t("取消"), role: .cancel) { service.confirmPresented = false }
                        } message: {
                            Text(L10n.t("添加到 Last.fm 的收听无法删除"))
                        }
                }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
            } else if ListenSyncRules.offersRetry(state, hasList: hasList) {
                Button(L10n.t("重试")) { service.refreshPending() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
    }

    private var hasList: Bool { (service.pending?.eligible ?? 0) > 0 }

    private func subtitle(_ state: ListenSyncRowState) -> String {
        switch state {
        case .importing: return L10n.t("ListenBrainz 网站正从 Last.fm 导入，同步已暂停")
        case .needsPro: return L10n.t("读取 Last.fm 收听记录需要 Last.fm Pro")
        case .counting: return L10n.t("正在统计…")
        case .countFailed: return L10n.t("加载失败")
        case .runFailed: return L10n.t("无法完成同步")
        case let .running(done, total):
            guard total > 0 else { return L10n.t("正在同步…") }
            return String(format: L10n.t("正在同步（%1$@/%2$@）"), done.formatted(), total.formatted())
        case let .lookingUp(done, total):
            return String(format: L10n.t("正在查找匹配条目（%1$@/%2$@）"), done.formatted(), total.formatted())
        case let .finished(run): return resultText(run)
        case let .nothing(tooOld): return joined([L10n.t("无需要同步的收听")] + tooOldText(tooOld))
        case let .grouped(_, _, tooOld):
            return joined([L10n.t("无法读取 Last.fm 收听记录，请选择 Last.fm 上没有的来源")] + tooOldText(tooOld))
        case let .pending(count, oldest, newest, tooOld, servicesUnknown):
            let range = ListenDateRange(oldest: oldest, newest: newest, locale: L10n.locale)
            let summary: String
            if let to = range.to {
                let format = direction == .lastfmToListenBrainz
                    ? L10n.plural("%1$@ 次收听仅在 Last.fm 上（%2$@ 至 %3$@）", count: count)
                    : L10n.plural("%1$@ 次收听仅在 ListenBrainz 上（%2$@ 至 %3$@）", count: count)
                summary = String(format: format, count.formatted(), range.from, to)
            } else {
                let format = direction == .lastfmToListenBrainz
                    ? L10n.plural("%1$@ 次收听仅在 Last.fm 上（%2$@）", count: count)
                    : L10n.plural("%1$@ 次收听仅在 ListenBrainz 上（%2$@）", count: count)
                summary = String(format: format, count.formatted(), range.from)
            }
            var parts = [summary] + tooOldText(tooOld)
            if servicesUnknown { parts.append(L10n.t("未能确认 ListenBrainz 网站的 Last.fm 导入状态")) }
            return joined(parts)
        }
    }

    private func tooOldText(_ n: Int) -> [String] {
        guard direction == .listenBrainzToLastfm, n > 0 else { return [] }
        return [String(format: L10n.t("另有 %@ 条记录过旧，Last.fm 不再接受"), n.formatted())]
    }

    private func resultText(_ run: ListenSyncRunResult) -> String {
        var parts = [String(format: L10n.plural("已同步 %@ 次收听", count: run.accepted), run.accepted.formatted())]
        if run.rejected > 0 {
            let format = direction == .lastfmToListenBrainz
                ? L10n.plural("%@ 次被 ListenBrainz 拒收", count: run.rejected) : L10n.plural("%@ 次被 Last.fm 拒收", count: run.rejected)
            parts.append(String(format: format, run.rejected.formatted()))
        }
        if run.unknown > 0 {
            parts.append(String(format: L10n.plural("%@ 次结果未知，不再重复发送", count: run.unknown), run.unknown.formatted()))
        }
        if let reason = run.aborted?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            parts.append(String(format: L10n.t("已中断：%@"), reason))
            if run.remaining > 0 {
                parts.append(String(format: L10n.plural("剩余 %@ 次收听，可稍后继续", count: run.remaining), run.remaining.formatted()))
            }
        }
        return joined(parts)
    }

    private func joined(_ parts: [String]) -> String { parts.joined(separator: L10n.clauseSeparator) }

    /// 来源的显示名:ListenBrainz 网站的 Spotify 导入、认不出来源的有自己的说法,别的照客户端报的名字。
    static func sourceName(_ source: ListenSyncService.Outcome.Source) -> String {
        switch source.key {
        case "spotify": return L10n.t("Spotify（ListenBrainz 网站导入）")
        case "unknown": return L10n.t("未知来源")
        default: return source.name.isEmpty ? L10n.t("未知来源") : source.name
        }
    }
}

/// 收听同步那一行下面的「自动同步」:开关,和上一轮的结果或停下来的原因(只在这里和侧栏写,不弹通知)。往 Last.fm 打开时先确认;
/// Last.fm → ListenBrainz 读不了 Last.fm 时打不开。见 12 章决策 161。
struct ListenSyncAutoRow: View {
    let direction: ListenSyncDirection
    @ObservedObject var service: ListenSyncService
    @ObservedObject private var features = FeatureSettingsStore.shared
    let lastfmReadsBlocked: Bool

    var body: some View {
        let state = service.autoState(lastfmReadsBlocked: lastfmReadsBlocked)
        let isOn = features.listenSyncAutoSince(direction) > 0
        SettingsSubRow(title: L10n.t("自动同步"), subtitle: Self.subtitle(state)) {
            SettingsSwitch(isOn: Binding(get: { isOn }, set: { service.requestAuto($0) }))
                .labelsHidden()
                .disabled(!ListenSyncRules.autoToggleEnabled(direction, isOn: isOn,
                                                             lastfmReadsBlocked: lastfmReadsBlocked && ListenSyncService.debugLastfm == nil))
                .alert(L10n.t("自动同步到 Last.fm？"), isPresented: $service.autoConfirmPresented) {
                    Button(L10n.t("开启")) { service.applyAuto(true) }
                    Button(L10n.t("取消"), role: .cancel) { service.autoConfirmPresented = false }
                } message: {
                    Text(L10n.t("仅在 ListenBrainz 上的收听会每小时自动添加到 Last.fm，添加后无法删除"))
                }
        }
        .onAppear { ListenSyncService.checkAuto() }
    }

    static func subtitle(_ state: ListenSyncAutoState) -> String? {
        switch state {
        case .off: return nil
        case .waiting: return L10n.t("每小时同步一次开启后的收听")
        case let .synced(at, accepted):
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)
            var parts = [String(format: L10n.t("上次同步：%@"), Date(timeIntervalSince1970: TimeInterval(at)).formatted(style))]
            if accepted > 0 {
                parts.append(String(format: L10n.plural("已同步 %@ 次收听", count: accepted), accepted.formatted()))
            }
            return parts.joined(separator: L10n.clauseSeparator)
        case let .paused(problem): return String(format: L10n.t("已暂停：%@"), problem.text)
        }
    }
}

extension ListenSyncAutoProblem {
    /// 原因那半句(「已暂停：…」「收听同步已暂停：…」)。中断原因是引擎的英文短句,原样写。
    var text: String {
        switch self {
        case .importing: return L10n.t("ListenBrainz 网站正从 Last.fm 导入")
        case .needsPro: return L10n.t("需要 Last.fm Pro")
        case .servicesUnknown: return L10n.t("未能确认 ListenBrainz 网站的 Last.fm 导入状态")
        case .noSources: return L10n.t("未勾选要同步的来源")
        case let .failed(reason): return reason
        }
    }

    /// 侧栏那一句。
    var sidebarText: String { String(format: L10n.t("收听同步已暂停：%@"), text) }
}

/// 「查看…」浮层:只读列出只在对面的收听(从新到旧),同「补交本机记录」那份。
private struct ListenSyncListView: View {
    @ObservedObject var service: ListenSyncService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(service.direction == .lastfmToListenBrainz ? L10n.t("仅在 Last.fm 上的收听") : L10n.t("仅在 ListenBrainz 上的收听"))
                .font(.system(size: 13, weight: .semibold))
            if let items = service.listedItems {
                if items.isEmpty {
                    Text(L10n.t("无需要同步的收听")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                ListenSyncListRow(item: item, sourceName: sourceName(item))
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if service.listFailed {
                ListenListRetryRow { service.loadList() }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }

    private func sourceName(_ item: ListenSyncService.Outcome.Item) -> String? {
        guard let key = item.source, !key.isEmpty else { return nil }
        let source = service.pending?.sources.first { $0.key == key } ?? ListenSyncService.Outcome.Source(key: key, name: key, count: 0)
        return ListenSyncRow.sourceName(source)
    }
}

/// 清单的一行:封面(`PendingListenCovers`)、歌名、歌手 · 来源、收听时刻。「从文件导入」的浮层也用。
struct ListenSyncListRow: View {
    let item: ListenSyncService.Outcome.Item
    let sourceName: String?
    @ObservedObject private var covers = PendingListenCovers.shared

    var body: some View {
        HStack(spacing: 10) {
            CachedImage(url: covers.url(artist: item.artist, title: item.title, album: item.album)) {
                ZStack {
                    Color.primary.opacity(0.08)
                    Image(systemName: "music.note")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: LastfmStatsSection.recentCoverSize, height: LastfmStatsSection.recentCoverSize)
            .clipShape(RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius, style: .continuous))
            .task(id: PendingListenCovers.key(artist: item.artist, title: item.title)) {
                await covers.request(artist: item.artist, title: item.title, album: item.album)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text([item.artist, sourceName ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(AccountLinkingTab.listenTimeText(item.uts))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 5)
    }
}

/// 收听清单浮层(同步、从文件导入、待补交)没读出来时的那一行。
struct ListenListRetryRow: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.t("加载失败")).foregroundStyle(.secondary)
            Button(L10n.t("重试"), action: retry).buttonStyle(.link)
        }
        .font(.system(size: 12))
    }
}
