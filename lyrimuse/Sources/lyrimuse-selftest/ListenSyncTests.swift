import Foundation
import LyrimuseCore

// Last.fm 与 ListenBrainz 之间的收听同步(手动):那一行画哪一种、什么时候能点「同步」、往 Last.fm 写之前确认、
// 两页规则卡的接线、调试深链只在两个假服务器上真跑。判重本身在引擎(listensync_test.go)。见 12 章决策 160。

private typealias SyncRules = ListenSyncRules

@MainActor
func runListenSyncTests() {
    func state(_ dir: ListenSyncDirection, importing: Bool = false, blocked: Bool = false, counts: ListenSyncCounts? = nil,
               countFailed: Bool = false, running: Bool = false, progress: (done: Int, total: Int)? = nil,
               lastRun: ListenSyncRunResult? = nil, runFailed: Bool = false) -> ListenSyncRowState {
        SyncRules.rowState(direction: dir, websiteImportsLastfm: importing, lastfmReadsBlocked: blocked, counts: counts,
                           countFailed: countFailed, running: running, progress: progress, lastRun: lastRun, runFailed: runFailed)
    }
    let pending = ListenSyncCounts(eligible: 12, selected: 12, oldest: 100, newest: 200)

    // ---- 那一行的样子 ----
    for dir in ListenSyncDirection.allCases {
        expectEqual(state(dir, importing: true, counts: pending, running: true), .importing,
                    "同步(\(dir.rawValue)): ListenBrainz 网站开着 Last.fm 导入时两个方向都停,压过正在跑和待同步")
        expectEqual(state(dir, counts: ListenSyncCounts(blocked: ListenSyncBlock.listenBrainzImportsLastfm.rawValue)), .importing,
                    "同步(\(dir.rawValue)): 引擎报网站开着导入同样停")
        expectEqual(state(dir), .counting, "同步(\(dir.rawValue)): 没数过时「正在统计」")
        expectEqual(state(dir, countFailed: true), .countFailed, "同步(\(dir.rawValue)): 空跑失败")
        expectEqual(state(dir, counts: ListenSyncCounts(tooOld: 3)), .nothing(tooOld: 3), "同步(\(dir.rawValue)): 没有只在对面的")
        expectEqual(state(dir, counts: pending, running: true, progress: (done: 3, total: 12)), .running(done: 3, total: 12),
                    "同步(\(dir.rawValue)): 正在跑时报进度")
        expectEqual(state(dir, counts: pending, running: true), .running(done: 0, total: 0), "同步(\(dir.rawValue)): 还没有进度文件")
        expectEqual(state(dir, counts: pending, lastRun: ListenSyncRunResult(accepted: 12)), .finished(ListenSyncRunResult(accepted: 12)),
                    "同步(\(dir.rawValue)): 跑完报结果")
        expectEqual(state(dir, counts: pending, runFailed: true), .runFailed, "同步(\(dir.rawValue)): 子命令没跑成")
    }
    expectEqual(state(.lastfmToListenBrainz, blocked: true, counts: pending), .needsPro,
                "同步: 读不了 Last.fm(App 记的结论)时 Last.fm → ListenBrainz 置灰、写明要 Pro")
    expectEqual(state(.lastfmToListenBrainz, counts: ListenSyncCounts(blocked: ListenSyncBlock.lastfmReadNeedsPro.rawValue)), .needsPro,
                "同步: 引擎报读被拒同样置灰")
    expectEqual(state(.listenBrainzToLastfm, blocked: true, counts: pending),
                .pending(count: 12, oldest: 100, newest: 200, tooOld: 0, servicesUnknown: false),
                "同步: 读不了 Last.fm 不挡 ListenBrainz → Last.fm")
    let grouped = ListenSyncCounts(eligible: 5, selected: 0, tooOld: 2, sourceGrouped: true)
    expectEqual(state(.listenBrainzToLastfm, blocked: true, counts: grouped), .grouped(count: 5, selected: 0, tooOld: 2),
                "同步: 读不了 Last.fm 时按来源勾选")
    expectEqual(state(.listenBrainzToLastfm, counts: ListenSyncCounts(eligible: 12, oldest: 1, newest: 2, servicesUnknown: true)),
                .pending(count: 12, oldest: 1, newest: 2, tooOld: 0, servicesUnknown: true), "同步: 没能确认网站导入状态时照跑、带一句")

    // ---- 「同步」能不能点、要不要确认 ----
    expectEqual(SyncRules.canSync(state(.lastfmToListenBrainz, counts: pending), counts: pending), true, "同步: 有只在对面的就能点")
    expectEqual(SyncRules.canSync(.grouped(count: 5, selected: 0, tooOld: 0), counts: grouped), false, "同步: 按来源分组时默认一组都不勾,不能点")
    var picked = grouped
    picked.selected = 3
    expectEqual(SyncRules.canSync(.grouped(count: 5, selected: 3, tooOld: 0), counts: picked), true, "同步: 勾了有收听的来源才能点")
    expectEqual(SyncRules.canSync(.needsPro, counts: pending) || SyncRules.canSync(.importing, counts: pending)
                || SyncRules.canSync(.running(done: 0, total: 1), counts: pending) || SyncRules.canSync(.counting, counts: pending), false,
                "同步: 置灰、停着、在跑、在数时不能点")
    expectEqual(SyncRules.canSync(.finished(ListenSyncRunResult(accepted: 1)), counts: pending), true, "同步: 跑完重数后还有剩的照样能点")
    expectEqual(SyncRules.canSync(.nothing(tooOld: 0), counts: ListenSyncCounts()), false, "同步: 没有要同步的不能点")
    expectEqual(SyncRules.needsConfirmation(.listenBrainzToLastfm), true, "同步: 往 Last.fm 写之前确认(删不掉)")
    expectEqual(SyncRules.needsConfirmation(.lastfmToListenBrainz), false, "同步: 往 ListenBrainz 不确认(能删)")
    expectEqual(SyncRules.selectedCount(sources: [(key: "spotify", count: 4), (key: "pano", count: 2)], selected: ["pano"]), 2,
                "同步: 勾选的条数按勾了的来源相加")
    let now = Date(timeIntervalSince1970: 10_000)
    expectEqual(SyncRules.recountDue(lastCounted: nil, now: now)
                && SyncRules.recountDue(lastCounted: now.addingTimeInterval(-600), now: now)
                && !SyncRules.recountDue(lastCounted: now.addingTimeInterval(-599), now: now), true,
                "同步: 打开「规则」段时超过 10 分钟没数过才重数(空跑要联网)")

    // ---- 接线契约 ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String {
        strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? "")
    }
    let tab = app("lyrimuse/AccountLinkingTab.swift")
    let row = app("lyrimuse/Settings/ListenSyncRow.swift")
    let service = app("lyrimuse/Settings/ListenSyncService.swift")
    expectEqual(sourceHas(sourceBody("private var listenBrainzRulesCard: some View", in: tab),
                          "if lastfmConnected {\nCardDivider()\nListenSyncRow(direction: .lastfmToListenBrainz)\n}")
                && sourceHas(sourceBody("private var lastfmScrobbleSettingsCard: some View", in: tab),
                             "if config.isListenBrainzReadable {\nCardDivider()\nListenSyncRow(direction: .listenBrainzToLastfm)\n}")
                && !sourceBytes(tab, contain: "L10n.t(\"从 Last.fm 导入\")"), true,
                "规则卡: 两个账号都连着才有同步那一行,ListenBrainz 页那行换掉「从 Last.fm 导入」")
    let trailing = sourceBody("private func trailing(", in: row)
    expectEqual(sourceHas(trailing, "case .needsPro:\nHStack(spacing: 6) {\nButton(L10n.t(\"了解 Last.fm Pro\")) { openLastfmPro() }")
                && sourceHas(trailing, "Button(L10n.t(\"同步\")) {}.disabled(true)")
                && sourceHas(sourceBody("private func subtitle(", in: row), "case .needsPro: return L10n.t(\"读取 Last.fm 收听记录需要 Last.fm Pro\")"), true,
                "置灰: 读不了 Last.fm 时「同步」点不了、写明要 Pro、给「了解 Last.fm Pro」")
    expectEqual(sourceHas(trailing, "case .importing:")
                && sourceHas(sourceBody("private func subtitle(", in: row),
                             "case .importing: return L10n.t(\"ListenBrainz 网站正从 Last.fm 导入，同步已暂停\")")
                && sourceHas(row, "websiteImportsLastfm: monitor.services?.contains(ListenBrainzServices.lastfm) == true"), true,
                "网站导入: 用 ListenBrainzServicesMonitor 查到的服务判,两个方向都停、写原因")
    expectEqual(sourceHas(trailing, ".disabled(service.busy || !ListenSyncRules.canSync(state, counts: service.counts))")
                && sourceHas(trailing, "isPresented: $service.confirmPresented) {\nButton(L10n.t(\"同步\")) { service.startSync() }")
                && sourceHas(trailing, "Text(L10n.t(\"添加到 Last.fm 的收听无法删除\"))")
                && sourceHas(sourceBody("func requestSync() {", in: service),
                             "if ListenSyncRules.needsConfirmation(direction) {\nconfirmPresented = true\n} else {\nstartSync()\n}"), true,
                "确认框: 往 Last.fm 写之前弹、写明删不掉,点了确认才真跑")
    expectEqual(sourceHas(row, ".toggleStyle(.checkbox)")
                && sourceHas(row, "set: { service.setSource(source.key, on: $0) }")
                && sourceHas(service, "? Set(UserDefaults.standard.stringArray(forKey: Self.sourcesKey) ?? []) : []"), true,
                "按来源勾选: 每个来源一个勾选框,只认存下的勾选、默认一组都不勾")
    expectEqual(sourceHas(sourceBody("static func showsSourceChoices(", in: row), "case .grouped, .finished, .runFailed: return true")
                && sourceHas(row, "if Self.showsSourceChoices(state), service.pending?.sourceGrouped == true")
                && sourceHas(sourceBody("func refreshPending() {", in: service), "lastRun = nil\nrunFailed = false\nbusy = true"), true,
                "按来源勾选: 跑完一次后结果那一句下面照样能接着勾,重数时不再显示上一次的结果")
    expectEqual(sourceHas(sourceBody("func startSync() {", in: service), "guard Self.debugServersConsistent else {")
                && sourceHas(sourceBody("func debug(_ action: ListenSyncDebugAction) {", in: service), "guard Self.usingDebugServers else {"), true,
                "调试: 只换了一个假服务器时不真跑,深链真跑要两个都换上")
    expectEqual(sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool)", in: service),
                          "if let lfm = Self.debugLastfm {\nargs += [\"-lastfm-root\", lfm.root, \"-lastfm-user\", lfm.user]\n}")
                && sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool)", in: service), "env[\"LISTENBRAINZ_TOKEN\"] = lb.token"), true,
                "调试: 子命令跟着假服务器走,ListenBrainz 令牌经环境变量给")
    expectEqual(sourceHas(sourceBody("func startSync() {", in: service),
                          "if let out, out.accepted > 0, direction == .lastfmToListenBrainz {\nListenBrainzStatsService.shared.refreshBaseline(force: true)\nListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)\n}"),
                true, "同步后: 交给 ListenBrainz 的那段重扫进本机收听历史(决策 155)")
    var decodeCount = 0
    var rest = Substring(service)
    while let r = rest.range(of: "decodeIfPresent(") {
        decodeCount += 1
        rest = rest[r.upperBound...]
    }
    expectEqual(decodeCount, 26, "同步结果: 每个字段都 decodeIfPresent(Go 那边 omitempty 的缺 key 不 throw)")
    expectEqual(sourceHas(sourceBody("var body: some View", in: row), ".onAppear {\nservice.refreshIfStale()\nmonitor.refreshIfStale()\n}"),
                true, "打开「规则」段时按 10 分钟节流重数、顺带看网站服务")
}
