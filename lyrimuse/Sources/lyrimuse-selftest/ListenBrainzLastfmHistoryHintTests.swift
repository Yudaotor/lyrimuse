import Foundation
import LyrimuseCore

// ListenBrainz 页「Last.fm 上更早的收听不在 ListenBrainz 上」:判据(连着 Last.fm、没导入过、没隐藏过才出,有 Pro 指同步)、
// 最近记录空着时的入口复用同一判据、「从文件导入」第一步、页头导出胶囊的悬停、「从 Last.fm 同步」没 Pro 档改指「从文件导入」。
// 见 12 章决策 178。

private typealias Hint = ListenBrainzLastfmHistoryHint

@MainActor
func runListenBrainzLastfmHistoryHintTests(tab: String, syncRow: String, app: (String) -> String) {
    func hint(lb: Bool = true, lastfm: Bool = true, readable: Bool = false, website: Bool = false,
              imported: Bool = false, dismissed: Bool = false) -> Hint? {
        Hint.evaluate(listenBrainzLinked: lb, lastfmConnected: lastfm, lastfmReadable: readable,
                      websiteImportsLastfm: website, imported: imported, dismissed: dismissed)
    }

    // ---- 判据 ----
    expectEqual(hint(), .importFile, "Last.fm 历史: 两边连着、没 Pro、没导入过、没隐藏过 → 指「从文件导入」")
    expectEqual(hint(readable: true), .syncFromLastfm, "Last.fm 历史: 读得了 Last.fm(有 Pro) → 指「从 Last.fm 同步」")
    expectEqual([hint(lastfm: false), hint(lb: false), hint(dismissed: true), hint(imported: true), hint(website: true),
                 hint(readable: true, dismissed: true), hint(readable: true, imported: true)].allSatisfy { $0 == nil }, true,
                "Last.fm 历史: 没连 Last.fm / ListenBrainz、隐藏过、导入过、网站在从 Last.fm 导入都不出")
    expectEqual([Hint.importFile.rowTitleKey, Hint.syncFromLastfm.rowTitleKey], ["从文件导入", "从 Last.fm 同步"],
                "Last.fm 历史: 入口跳到「规则」段对应那一行")
    let catalogTitles = Set(SettingsSearchCatalog.entries.filter { $0.sectionValue == "settings" }.map(\.titleKey))
    expectEqual(catalogTitles.contains(Hint.importFile.rowTitleKey) && catalogTitles.contains(Hint.syncFromLastfm.rowTitleKey), true,
                "Last.fm 历史: 跳转用的两行在设置搜索目录里(「规则」段)")
    let ok = ListenSyncRunResult(accepted: 3)
    expectEqual([Hint.countsAsImported(.nothing(listens: 5)), Hint.countsAsImported(.finished(ok))], [true, true],
                "Last.fm 历史: 补交添加了收听、或文件里的都已在 ListenBrainz 上 → 算导入过")
    expectEqual([Hint.countsAsImported(.idle), Hint.countsAsImported(.finished(ListenSyncRunResult(aborted: "x"))),
                 Hint.countsAsImported(.pending(count: 1, already: 0, oldest: 0, newest: 0, servicesUnknown: false)),
                 Hint.countsAsImported(.runFailed)].contains(true), false,
                "Last.fm 历史: 没选文件、一条没交上、只预览了要补交的、补交失败都不算")
    expectEqual(Hint.dismissedKey.hasPrefix("np:") && Hint.importedKey.hasPrefix("np:")
                && Hint.ExportSite.allCases.map(\.url.absoluteString) == ["https://lastfm.ghan.nl/export/", "https://lastfmstats.com/"]
                && Hint.ExportSite.allCases.map(\.name) == ["lastfm.ghan.nl", "lastfmstats.com"], true,
                "Last.fm 历史: 两个标记随配置导出(np: 前缀),导出网站依次是 lastfm.ghan.nl、lastfmstats.com")
    let portability = app("lyrimuse/Settings/ConfigPortability.swift")
    expectEqual(sourceBytes(portability, contain: Hint.dismissedKey) || sourceBytes(portability, contain: Hint.importedKey), false,
                "Last.fm 历史: 两个标记不在导出排除名单里")

    // ---- 接线 ----
    let store = app("lyrimuse/Settings/ListenBrainzLastfmHistoryHintRow.swift")
    expectEqual(sourceHas(sourceBody("func hint(ignoringDismissed: Bool = false)", in: store),
                          "imported: imported, dismissed: ignoringDismissed ? false : dismissed)")
                && sourceHas(store, "lastfmReadable: !Self.lastfmReadsBlocked(),")
                && sourceHas(syncRow, "private var lastfmReadsBlocked: Bool { ListenBrainzLastfmHistoryStore.lastfmReadsBlocked() }"), true,
                "Last.fm 历史: 判据走 Core,有没有 Pro 跟「从 Last.fm 同步」那一行同一个判断")
    expectEqual(sourceHas(sourceBody("private var listenBrainzSuggestionsGroup: some View", in: tab),
                          "let history = guide == nil ? lastfmHistory.hint() : nil\nif guide != nil || !hints.isEmpty || history != nil {")
                && sourceHas(sourceBody("private var listenBrainzSuggestionsGroup: some View", in: tab),
                             "if let history {\nif !hints.isEmpty { CardDivider() }\nListenBrainzLastfmHistoryHintRow(hint: history)\n}"), true,
                "建议分组: 那一条放进现有「建议」分组,排在网站重复提示后面;走着网站导入引导时不出(12 章决策 180)")
    let row = sourceBody("struct ListenBrainzLastfmHistoryHintRow: View {", in: store)
    expectEqual(sourceHas(row, "case .importFile:\nLastfmExportSiteMenu(title: L10n.t(\"导出…\"))")
                && sourceHas(row, "case .syncFromLastfm:\nButton(L10n.t(\"从 Last.fm 同步\")) { ListenBrainzLastfmHistoryStore.reveal(.syncFromLastfm) }")
                && sourceHas(row, "Button(L10n.t(\"选择文件…\")) {\nListenBrainzLastfmHistoryStore.reveal(.importFile)\nListenImportService.shared.chooseFile()\n}")
                && sourceHas(row, "Button(L10n.t(\"隐藏\")) { ListenBrainzLastfmHistoryStore.shared.dismiss() }")
                && sourceHas(row, "case .syncFromLastfm: return L10n.t(\"从 Last.fm 同步只补最近 30 天，更早的在导出网站导出后导入\")"), true,
                "建议条目: 没 Pro「导出…」「选择文件…」,有 Pro 指同步并说明只补 30 天,都能隐藏")
    let siteMenu = sourceBody("struct LastfmExportSiteMenu: View {", in: store)
    expectEqual(sourceHas(siteMenu, "var out: [SettingsGlassMenuEntry] = [.note(L10n.t(\"第三方网站，非 Last.fm 官方\"))]\nfor (index, site) in ListenBrainzLastfmHistoryHint.ExportSite.allCases.enumerated() {\nif index > 0 { out.append(.divider) }\nout.append(.action(site.name) { ExternalOpener.open(site.url) })\nout.append(.note(note(site)))")
                && sourceHas(siteMenu, "case .ghan: return L10n.t(\"导出 JSON 或 CSV\")")
                && sourceHas(siteMenu, "case .lastfmstats: return L10n.t(\"加载完成后再下载\")")
                && !sourceBytes(siteMenu, contain: "个人开发的第三方工具")
                && sourceHas(siteMenu, "SettingsGlassActionMenu(title: title,"), true,
                "导出网站下拉: 顶上一行灰字说明是第三方网站,每家一项加一行只写自己特点(ghan 导出 JSON / CSV;lastfmstats 加载完再下载),项之间分隔线")
    let section = app("lyrimuse/ListenBrainzStatsSection.swift")
    expectEqual(sourceHas(sourceBody("@ViewBuilder private var recentContent: some View", in: section),
                          "} else if stats.recentUpdatedAt != nil, let hint = lastfmHistory.hint(ignoringDismissed: true) {")
                && sourceHas(sourceBody("@ViewBuilder private var recentContent: some View", in: section),
                             "Text(L10n.t(\"暂无收听记录\")).foregroundStyle(.secondary)\nButton(L10n.t(\"导入 Last.fm 上的收听\")) { ListenBrainzLastfmHistoryStore.reveal(hint) }\n.buttonStyle(.link)\n}\n.font(.callout)\n.frame(maxWidth: .infinity)"), true,
                "空状态: 最近记录空着时的入口复用同一判据(不看隐藏过),灰色只给说明那句、不盖住链接")
    let service = app("lyrimuse/Settings/ListenImportService.swift")
    expectEqual(sourceHas(service, "previewFailed = (out == nil)\nListenBrainzLastfmHistoryStore.shared.noteImport(state)")
                && sourceHas(sourceBody("func startImport() {", in: service), "ListenBrainzLastfmHistoryStore.shared.noteImport(self.state)")
                && !sourceHas(sourceBody("func startImport() {", in: service), "noteImport(state)")
                && sourceHas(sourceBody("func noteImport(_ state: ListenImportRowState)", in: store),
                             "ListenBrainzStatsService.shared.debugServer == nil"), true,
                "导入过: 预览完、补交完都记一次(补交完按跑完之后的状态),换上假 ListenBrainz 时不记")
    let loadList = sourceBody("func loadList() {", in: service)
    let syncLoadList = sourceBody("func loadList() {", in: app("lyrimuse/Settings/ListenSyncService.swift"))
    expectEqual(sourceHas(loadList, "cancelList()\nlet gen = listGeneration\nlet lc = ChildPID()\nlistChild = lc")
                && sourceHas(loadList, "let out = await run(url, dryRun: true, list: true, listChild: lc)\nguard gen == listGeneration else { return }")
                && sourceHas(sourceBody("private func cancelList() {", in: service), "listGeneration += 1\nlistChild?.terminate()")
                && sourceHas(sourceBody("func startImport() {", in: service), "cancelList()")
                && sourceHas(sourceBody("func reset() {", in: service), "cancelList()")
                && sourceHas(syncLoadList, "listGeneration += 1")
                && sourceHas(syncLoadList, "listChild?.terminate()\nlet lc = ChildPID()\nlistChild = lc")
                && sourceHas(syncLoadList, "guard gen == listGeneration else { return }")
                && sourceHas(sourceBody("func loadList() {", in: app("lyrimuse/Settings/ListenBrainzBackfillService.swift")), "guard gen == listGeneration else { return }"), true,
                "清单: 换了文件、又点了「查看…」、开始补交后,晚到的旧清单不盖上来,旧那一趟的子命令停掉")

    // ---- 「从文件导入」第一步 ----
    let importRow = app("lyrimuse/Settings/ListenImportRow.swift")
    expectEqual(sourceHas(importRow, "case .idle: return L10n.t(\"先在导出网站导出收听记录\")")
                && sourceHas(importRow, "if Self.showsExportPage(state) {\nLastfmExportSiteMenu(title: L10n.t(\"打开导出页…\"))\n}")
                && sourceHas(sourceBody("static func showsExportPage(", in: importRow), "case .idle, .fileError: return true\ndefault: return false")
                && !sourceBytes(importRow, contain: "复制 Last.fm 用户名"), true,
                "导入行: 没选文件时副标题写先去导出,「选择文件…」前有「打开导出页…」下拉;不加复制用户名")

    // ---- 页头导出胶囊 ----
    let pill = sourceBody("private struct ListenBrainzHistoryHeaderPill: View {", in: tab)
    expectEqual(sourceHas(pill, ".help(status == .exporting ? \"\" : L10n.t(\"收听历史\"))\n.hoverNote(status == .exporting ? L10n.t(\"完成后 ListenBrainz 会发一封导出邮件，无需处理\") : nil)"), true,
                "导出胶囊: 悬停写明 ListenBrainz 会发邮件(hoverNote,App 不在前台也弹、debug/hover-note 找得到)")

    // ---- 从 Last.fm 同步 ----
    let trailing = sourceBody("private func trailing(", in: syncRow)
    expectEqual(sourceHas(trailing, "case .needsPro:\nHStack(spacing: 6) {\nButton(L10n.t(\"了解 Last.fm Pro\")) { openLastfmPro() }\nButton(L10n.t(\"从文件导入\")) { ListenBrainzLastfmHistoryStore.reveal(.importFile) }")
                && !sourceBytes(sourceBody("case .needsPro:", in: trailing), contain: "musicServicesPage"), true,
                "要 Pro 那档: 「前往 ListenBrainz…」换成指向下面「从文件导入」")
    expectEqual(sourceHas(syncRow, "? L10n.t(\"将最近 30 天仅在 Last.fm 上的收听添加到 ListenBrainz，两边都有的不会重复添加；更早的可从文件导入\")"), true,
                "同步行: 说明写明只同步最近 30 天、更早的从文件导入")
    let engineDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse-engine")
    let lookbackGo = (try? String(contentsOf: engineDir.appendingPathComponent("listensync.go"), encoding: .utf8)) ?? ""
    expectEqual(sourceBytes(lookbackGo, contain: "listenSyncLookback = 30 * 24 * time.Hour"), true,
                "同步行: 「最近 30 天」跟引擎回看期一致")
}
