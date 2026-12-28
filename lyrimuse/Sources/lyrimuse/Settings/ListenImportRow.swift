import AppKit
import LyrimuseCore
import SwiftUI

/// ListenBrainz 页「规则」段「从文件导入」那一行(连着 ListenBrainz 就有,不要求连 Last.fm):选 Last.fm 导出的收听记录文件,
/// 预览有几次不在 ListenBrainz 上,点「补交」才交;进度、结果、「查看…」浮层的写法同「从 Last.fm 同步」。状态机在 `ListenImportService`,
/// 画哪一种由 Core `ListenImportRules.rowState` 定。还没选文件时副标题写第一步、前面多一颗「打开导出页…」下拉(列各家导出网站)。
/// 见 12 章决策 171、178、179。
struct ListenImportRow: View {
    @ObservedObject private var service = ListenImportService.shared

    var body: some View {
        let state = service.state
        SettingsRow(icon: "square.and.arrow.down", title: L10n.t("从文件导入"), subtitle: subtitleWithUndated(state),
                    help: L10n.t("从导出网站导出的 JSON 或 CSV 中，将 ListenBrainz 上没有的收听添加过去；文件只在本机读取"),
                    trailingWrapsBelow: true, subtitleKeepsLine: true) {
            trailing(state)
        }
    }

    @ViewBuilder
    private func trailing(_ state: ListenImportRowState) -> some View {
        switch state {
        case .reading:
            ProgressView().controlSize(.small)
        case .running, .runningRead:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Button(L10n.t("停止")) { service.stop() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        case .pending:
            HStack(spacing: 6) {
                Button(L10n.t("选择文件…")) { service.chooseFile() }
                Button(L10n.t("查看…")) { service.listPresented = true }
                    .popover(isPresented: $service.listPresented, arrowEdge: .bottom) {
                        ListenImportListView(service: service)
                    }
                Button(L10n.t("补交")) { service.startImport() }
                    .disabled(service.busy)
            }
            .fixedSize()
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        default:
            HStack(spacing: 6) {
                if Self.showsExportPage(state) {
                    LastfmExportSiteMenu(title: L10n.t("打开导出页…"))
                }
                if case .loadFailed = state {
                    Button(L10n.t("重试")) { service.retryPreview() }
                }
                Button(L10n.t("选择文件…")) { service.chooseFile() }
                if ListenImportRules.canResume(state) {
                    Button(L10n.t("继续")) { service.startImport() }
                }
            }
            .fixedSize()
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
    }

    /// 「打开导出页…」在不在:还没选文件(第一步是去导出),和选的文件认不出、不是收听记录时(多半要重新导出)。
    static func showsExportPage(_ state: ListenImportRowState) -> Bool {
        switch state {
        case .idle, .fileError: return true
        default: return false
        }
    }

    private func subtitleWithUndated(_ state: ListenImportRowState) -> String? {
        guard let text = subtitle(state), let n = ListenImportRules.undatedNote(state, undated: service.undated) else { return subtitle(state) }
        return joined([text, String(format: L10n.plural("%@ 次没有日期，无法导入", count: n), n.formatted())])
    }

    private func subtitle(_ state: ListenImportRowState) -> String? {
        switch state {
        case .idle: return L10n.t("先在导出网站导出收听记录")
        case let .reading(read):
            guard read > 0 else { return withFile(L10n.t("正在读取…")) }
            return withFile(String(format: L10n.t("正在读取 ListenBrainz 上的收听（%@）"), read.formatted()))
        case let .loadFailed(reason):
            var parts = [L10n.t("加载失败")]
            if let reason { parts.append(reason) }
            return withFile(joined(parts))
        case let .fileError(error): return withFile(Self.fileErrorText(error))
        case .importing: return String(format: L10n.t("已暂停：%@"), ListenSyncAutoProblem.importing.text)
        case let .nothing(listens):
            return withFile(String(format: L10n.plural("文件中的 %@ 次收听都已在 ListenBrainz 上", count: listens), listens.formatted()))
        case let .pending(count, already, oldest, newest, servicesUnknown):
            let range = ListenDateRange(oldest: oldest, newest: newest, locale: L10n.locale)
            var parts = [range.to.map { String(format: L10n.plural("%1$@ 次收听不在 ListenBrainz 上（%2$@ 至 %3$@）", count: count), count.formatted(), range.from, $0) }
                ?? String(format: L10n.plural("%1$@ 次收听不在 ListenBrainz 上（%2$@）", count: count), count.formatted(), range.from)]
            if already > 0 {
                parts.append(String(format: L10n.plural("%@ 次已在 ListenBrainz 上", count: already), already.formatted()))
            }
            if servicesUnknown { parts.append(L10n.t("未能确认 ListenBrainz 网站的 Last.fm 导入状态")) }
            return withFile(joined(parts))
        case let .runningRead(read):
            return String(format: L10n.t("正在读取 ListenBrainz 上的收听（%@）"), read.formatted())
        case let .running(done, total):
            guard total > 0 else { return L10n.t("正在补交…") }
            return String(format: L10n.t("正在补交（%1$@/%2$@）"), done.formatted(), total.formatted())
        case let .finished(run): return resultText(run)
        case .runFailed: return L10n.t("无法完成补交")
        }
    }

    static func fileErrorText(_ error: ListenImportFileError) -> String {
        switch error {
        case .unreadable: return L10n.t("无法读取这个文件")
        case .tooLarge: return L10n.t("文件过大")
        case .unrecognized: return L10n.t("无法识别这个文件")
        case .lovedTracks: return L10n.t("这是喜欢的歌曲列表，不是收听记录")
        case .empty: return L10n.t("文件中没有收听记录")
        }
    }

    private func resultText(_ run: ListenSyncRunResult) -> String {
        var parts: [String] = []
        if !ListenImportRules.stoppedBeforeSending(run) {
            parts.append(String(format: L10n.plural("已补交 %@ 次收听", count: run.accepted), run.accepted.formatted()))
        }
        if run.rejected > 0 {
            parts.append(String(format: L10n.plural("%@ 次被 ListenBrainz 拒收", count: run.rejected), run.rejected.formatted()))
        }
        if run.unknown > 0 {
            parts.append(String(format: L10n.plural("%@ 次结果未知，不再重复发送", count: run.unknown), run.unknown.formatted()))
        }
        if let reason = run.aborted?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            parts.append(ListenImportRules.stoppedByUser(run) ? L10n.t("已停止") : String(format: L10n.t("已中断：%@"), reason))
            if run.remaining > 0 {
                parts.append(String(format: L10n.plural("剩余 %@ 次收听，可稍后继续", count: run.remaining), run.remaining.formatted()))
            }
        }
        return joined(parts)
    }

    /// 前面带上文件名,看得出说的是哪个文件。
    private func withFile(_ text: String) -> String {
        guard let name = service.fileURL?.lastPathComponent else { return text }
        return joined([name, text])
    }

    private func joined(_ parts: [String]) -> String { parts.joined(separator: L10n.clauseSeparator) }
}

/// 「查看…」浮层:只读列出要补交的收听(从新到旧),同「从 Last.fm 同步」那份。
private struct ListenImportListView: View {
    @ObservedObject var service: ListenImportService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("不在 ListenBrainz 上的收听"))
                .font(.system(size: 13, weight: .semibold))
            if let items = service.listedItems {
                if items.isEmpty {
                    Text(L10n.t("没有要补交的收听")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                ListenSyncListRow(item: item, sourceName: nil)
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
}
