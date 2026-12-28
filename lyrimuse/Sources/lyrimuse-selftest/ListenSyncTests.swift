import Foundation
import LyrimuseCore

// Last.fm 与 ListenBrainz 之间的收听同步:那一行画哪一种、什么时候能点「同步」、往 Last.fm 写之前确认、两页规则卡的接线、
// 调试深链只在两个假服务器上真跑;下面的「自动同步」:到没到点、那一行和侧栏写什么、往 Last.fm 打开先确认、读不了 Last.fm 时打不开。
// 判重、节流本身在引擎(listensync_test.go、listensyncauto_test.go)。见 12 章决策 160、161。

private typealias SyncRules = ListenSyncRules

@MainActor
func runListenSyncTests() {
    func state(_ dir: ListenSyncDirection, importing: Bool = false, blocked: Bool = false, counts: ListenSyncCounts? = nil,
               countFailed: Bool = false, running: Bool = false, progress: (done: Int, total: Int)? = nil,
               lookup: (done: Int, total: Int)? = nil, lastRun: ListenSyncRunResult? = nil, runFailed: Bool = false) -> ListenSyncRowState {
        SyncRules.rowState(direction: dir, websiteImportsLastfm: importing, lastfmReadsBlocked: blocked, counts: counts,
                           countFailed: countFailed, running: running, progress: progress, lookup: lookup, lastRun: lastRun,
                           runFailed: runFailed)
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
        expectEqual([state(dir, counts: pending, running: true, progress: (done: 3, total: 12), lookup: (done: 4, total: 9)),
                     state(dir, counts: pending, running: true, progress: (done: 3, total: 12), lookup: (done: 0, total: 0))],
                    [.lookingUp(done: 4, total: 9), .running(done: 3, total: 12)],
                    "同步(\(dir.rawValue)): 交之前查匹配条目时报查完几首 / 要查几首(12 章决策 173)")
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
                || SyncRules.canSync(.running(done: 0, total: 1), counts: pending) || SyncRules.canSync(.lookingUp(done: 0, total: 1), counts: pending)
                || SyncRules.canSync(.counting, counts: pending), false,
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
    expectEqual([ListenSyncRowState.countFailed, .runFailed].map { SyncRules.offersRetry($0, hasList: false) }, [true, true],
                "同步: 「加载失败」「无法完成同步」又没有清单时给「重试」")
    expectEqual(SyncRules.offersRetry(.runFailed, hasList: true) || SyncRules.offersRetry(.nothing(tooOld: 0), hasList: false)
                || SyncRules.offersRetry(.counting, hasList: false) || SyncRules.offersRetry(.finished(ListenSyncRunResult()), hasList: false), false,
                "同步: 有清单可点、没有要同步的、正在数、有结果时不放「重试」")

    // ---- 接线契约 ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String {
        strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? "")
    }
    let syncService = app("lyrimuse/Settings/ListenSyncService.swift")
    expectEqual(sourceHas(sourceBody("private func applyCount(_ out: Outcome?)", in: syncService), "if out == nil { countedAt = nil }")
                && sourceCount(syncService, "applyCount(") == 3 && !syncService.contains("countFailed = (recount == nil)"), true,
                "同步: 没数出来的不占 10 分钟间隔,下次打开就重数")
    expectEqual(sourceHas(app("lyrimuse/Settings/ListenSyncRow.swift"), "Button(L10n.t(\"重试\")) { service.refreshPending() }"), true,
                "同步: 「重试」重新数一次")
    expectEqual(["Settings/ListenSyncRow.swift", "Settings/ListenImportRow.swift", "AccountLinkingTab.swift"]
                    .filter { !sourceHas(app("lyrimuse/\($0)"), "service.listFailed { ListenListRetryRow { service.loadList() }") }, [],
                "同步: 三处收听清单没读出来都能重试")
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
    expectEqual(sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool", in: service),
                          "if let lfm = Self.debugLastfm {\nargs += [\"-lastfm-root\", lfm.root, \"-lastfm-user\", lfm.user]\n}")
                && sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool", in: service), "env[\"LISTENBRAINZ_TOKEN\"] = lb.token"), true,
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
    expectEqual(decodeCount, 36, "同步结果: 每个字段都 decodeIfPresent(Go 那边 omitempty 的缺 key 不 throw)")
    expectEqual(sourceHas(sourceBody("var body: some View", in: row), ".onAppear {\nservice.refreshIfStale()\nmonitor.refreshIfStale()\n}"),
                true, "打开「规则」段时按 10 分钟节流重数、顺带看网站服务")

    runListenSyncAutoTests(row: row, service: service, app: app)
    runListenImportTests(tab: tab, syncRow: row, app: app)
}

@MainActor
private func runListenSyncAutoTests(row: String, service: String, app: (String) -> String) {
    // ---- 到没到点 ----
    let now = Date(timeIntervalSince1970: 1_000_000)
    let t = Int64(now.timeIntervalSince1970)
    expectEqual(SyncRules.autoDue(enabledSince: 0, lastAttempt: 0, now: now), false, "自动同步: 关着不跑")
    expectEqual(SyncRules.autoDue(enabledSince: t - 60, lastAttempt: 0, now: now), true, "自动同步: 打开后还没跑过,马上跑一轮")
    expectEqual(SyncRules.autoDue(enabledSince: t - 9_000, lastAttempt: t - 3_599, now: now), false, "自动同步: 一小时之内不再跑")
    expectEqual(SyncRules.autoDue(enabledSince: t - 9_000, lastAttempt: t - 3_600, now: now), true, "自动同步: 满一小时再跑")
    expectEqual(SyncRules.autoDue(enabledSince: t - 9_000, lastAttempt: t - 61, now: now, interval: 60), true,
                "自动同步: 调试把间隔调短时照短的算")

    // ---- 那一行的样子 ----
    func auto(_ dir: ListenSyncDirection, since: Int64 = t - 7_200, run: ListenSyncAutoRun?, blocked: Bool = false) -> ListenSyncAutoState {
        SyncRules.autoState(direction: dir, enabledSince: since, run: run, lastfmReadsBlocked: blocked)
    }
    for dir in ListenSyncDirection.allCases {
        expectEqual(auto(dir, since: 0, run: ListenSyncAutoRun(at: t, error: "x")), .off, "自动同步(\(dir.rawValue)): 关着就是关着")
        expectEqual(auto(dir, run: nil), .waiting, "自动同步(\(dir.rawValue)): 打开后还没跑过")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t - 9_000, error: "rate limited")), .waiting,
                    "自动同步(\(dir.rawValue)): 打开之前那一轮的原因不算")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t, sent: 3, accepted: 3)), .synced(at: t, accepted: 3),
                    "自动同步(\(dir.rawValue)): 跑完写上次同步")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t, blocked: ListenSyncBlock.listenBrainzImportsLastfm.rawValue)), .paused(.importing),
                    "自动同步(\(dir.rawValue)): 网站开着 Last.fm 导入时两个方向都停、写原因")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t, blocked: ListenSyncBlock.servicesUnknown.rawValue)), .paused(.servicesUnknown),
                    "自动同步(\(dir.rawValue)): 没能确认网站导入状态时停")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t, error: "token rejected")), .paused(.failed("token rejected")),
                    "自动同步(\(dir.rawValue)): 中断写引擎的原因")
        expectEqual(auto(dir, run: ListenSyncAutoRun(at: t, blocked: ListenSyncBlock.notConnected.rawValue)), .waiting,
                    "自动同步(\(dir.rawValue)): 没连账号不当出错(那一行本来就不在)")
    }
    expectEqual(auto(.lastfmToListenBrainz, run: ListenSyncAutoRun(at: t, accepted: 2), blocked: true), .paused(.needsPro),
                "自动同步: 读不了 Last.fm 时 Last.fm → ListenBrainz 不等引擎就写要 Pro")
    expectEqual(auto(.lastfmToListenBrainz, run: ListenSyncAutoRun(at: t, blocked: ListenSyncBlock.lastfmReadNeedsPro.rawValue)),
                .paused(.needsPro), "自动同步: 引擎报读被拒同样写要 Pro")
    expectEqual(auto(.listenBrainzToLastfm, run: ListenSyncAutoRun(at: t, accepted: 2), blocked: true), .synced(at: t, accepted: 2),
                "自动同步: 读不了 Last.fm 不挡 ListenBrainz → Last.fm(按勾过的来源交)")
    expectEqual(auto(.listenBrainzToLastfm, run: ListenSyncAutoRun(at: t, blocked: ListenSyncBlock.noSources.rawValue)), .paused(.noSources),
                "自动同步: 没 Pro 又没勾过来源时不推、写明原因")
    expectEqual(ListenSyncAutoState.paused(.noSources).problem == .noSources && ListenSyncAutoState.waiting.problem == nil, true,
                "自动同步: 只有停下来的才算出错")

    // ---- 自动一轮跑完重数那一行 ----
    let needsPro = ListenSyncBlock.lastfmReadNeedsPro.rawValue
    expectEqual(SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: needsPro, autoAccepted: 2, autoBlocked: nil)
                && SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: needsPro, autoAccepted: 0, autoBlocked: nil)
                && SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: nil, autoAccepted: 0, autoBlocked: needsPro), true,
                "自动同步: 这一轮的停手原因跟那一行的空跑结果不同时重数,那一行不会写要 Pro、下面却写已同步")
    expectEqual(SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: nil, autoAccepted: 3, autoBlocked: nil), true,
                "自动同步: 这一轮交了收听就重数,那一行不再列着刚交掉的")
    expectEqual(SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: needsPro, autoAccepted: 0, autoBlocked: needsPro)
                || SyncRules.recountAfterAuto(rowCounted: true, rowBlocked: nil, autoAccepted: 0, autoBlocked: nil)
                || SyncRules.recountAfterAuto(rowCounted: false, rowBlocked: nil, autoAccepted: 5, autoBlocked: nil), false,
                "自动同步: 什么都没变、或那一行还没数过(下次打开再数)时不重数")

    // ---- 开关 ----
    expectEqual(SyncRules.autoNeedsConfirmation(.listenBrainzToLastfm, turningOn: true), true, "自动同步: 往 Last.fm 打开先确认(删不掉)")
    expectEqual(SyncRules.autoNeedsConfirmation(.listenBrainzToLastfm, turningOn: false)
                || SyncRules.autoNeedsConfirmation(.lastfmToListenBrainz, turningOn: true), false, "自动同步: 关掉、往 ListenBrainz 打开不确认")
    expectEqual(SyncRules.autoToggleEnabled(.lastfmToListenBrainz, isOn: false, lastfmReadsBlocked: true), false,
                "自动同步: 读不了 Last.fm 时 Last.fm → ListenBrainz 打不开")
    expectEqual(SyncRules.autoToggleEnabled(.lastfmToListenBrainz, isOn: true, lastfmReadsBlocked: true)
                && SyncRules.autoToggleEnabled(.listenBrainzToLastfm, isOn: false, lastfmReadsBlocked: true), true,
                "自动同步: 开着的照样能关,ListenBrainz → Last.fm 不受读接口影响")

    // ---- 台账 ----
    let ledger = Data(#"{"entries":[{"dir":"lb2lfm","uts":1,"artist":"a","title":"b","at":2}],"runs":{"lb2lfm":{"at":500,"sent":1,"accepted":1}},"auto":{"lb2lfm":{"at":400,"sent":0,"accepted":0,"blocked":"no_sources"},"lfm2lb":{"at":900,"sent":2,"accepted":2}}}"#.utf8)
    let summary = ListenSyncLedgerSummary.decode(ledger)
    expectEqual(summary.auto["lb2lfm"]?.blocked == "no_sources" && summary.auto["lfm2lb"]?.accepted == 2
                && summary.lastAttempt(.listenBrainzToLastfm) == 500 && summary.lastAttempt(.lastfmToListenBrainz) == 900, true,
                "台账: 读出两个方向最近一轮自动同步,节流按自动和手动里晚的那次")
    expectEqual(ListenSyncLedgerSummary.decode(Data("nope".utf8)) == ListenSyncLedgerSummary() && ListenSyncLedgerSummary.decode(nil).auto.isEmpty,
                true, "台账: 读不出当没有")

    // ---- 侧栏 ----
    func lastfmAlert(backlog: Int = 0, reads: Bool = false, sync: ListenSyncAutoProblem?) -> LastfmAccountAlert? {
        LastfmAccountAlert.current(connected: true, authRevoked: false, keyRejected: false, ownKeyNeedsRelogin: false, builtinKeyRejected: false,
                                   scrobbling: true, scrobbleBacklog: backlog, readsBlocked: reads, listenSync: sync)
    }
    expectEqual(lastfmAlert(reads: true, sync: .noSources), .listenSyncPaused(.noSources), "侧栏: 自动同步停下来压过统计暂停")
    expectEqual(lastfmAlert(backlog: 3, sync: .noSources), .scrobbleBacklog(3), "侧栏: Scrobble 积压压过自动同步停下来")
    expectEqual(LastfmAccountAlert.listenSyncPaused(.importing).level, .degraded, "侧栏: 自动同步停下来是橙色")

    // ---- 接线契约 ----
    let autoRow = sourceBody("struct ListenSyncAutoRow: View {", in: row)
    expectEqual(sourceHas(sourceBody("var body: some View", in: row), "CardDivider()\nListenSyncAutoRow(direction: direction, service: service, lastfmReadsBlocked: lastfmReadsBlocked)")
                && sourceHas(autoRow, "SettingsSwitch(isOn: Binding(get: { isOn }, set: { service.requestAuto($0) }))")
                && sourceHas(autoRow, ".disabled(!ListenSyncRules.autoToggleEnabled(direction, isOn: isOn,"), true,
                "自动同步: 每个方向那一行下面一个开关,拨它走 requestAuto,读不了 Last.fm 时按规则置灰")
    expectEqual(sourceHas(autoRow, ".alert(L10n.t(\"自动同步到 Last.fm？\"), isPresented: $service.autoConfirmPresented) {\nButton(L10n.t(\"开启\")) { service.applyAuto(true) }")
                && sourceHas(autoRow, "Text(L10n.t(\"仅在 ListenBrainz 上的收听会每小时自动添加到 Last.fm，添加后无法删除\"))")
                && sourceHas(sourceBody("func requestAuto(_ on: Bool) {", in: service),
                             "if ListenSyncRules.autoNeedsConfirmation(direction, turningOn: on && !autoEnabled) {\nautoConfirmPresented = true\n} else {\napplyAuto(on)\n}"),
                true, "自动同步: 往 Last.fm 打开先弹确认框、写明以后自动写且删不掉,点「开启」才打开")
    expectEqual(sourceHas(sourceBody("static func subtitle(", in: row), "case let .paused(problem): return String(format: L10n.t(\"已暂停：%@\"), problem.text)")
                && sourceHas(sourceBody("static func subtitle(", in: row), "String(format: L10n.t(\"上次同步：%@\")")
                && sourceHas(row, "var sidebarText: String { String(format: L10n.t(\"收听同步已暂停：%@\"), text) }"), true,
                "自动同步: 那一行写上次同步或停下来的原因,侧栏同一个原因")
    let sidebar = app("lyrimuse/Settings/LinkedPlatformsRow.swift")
    let alerts = app("lyrimuse/Settings/LastfmAccountSuggestions.swift")
    expectEqual(sourceHas(sidebar, "lbSync: ListenSyncService.lastfmToListenBrainzAutoProblem)")
                && sourceHas(sidebar, "guard let lbSync, snapshot.state == .connected else { return snapshot }")
                && sourceHas(alerts, "listenSync: ListenSyncService.listenBrainzToLastfm.autoState(lastfmReadsBlocked: false).problem)")
                && sourceHas(alerts, "ListenSyncService.listenBrainzToLastfm.$autoRun"), true,
                "侧栏: Last.fm → ListenBrainz 停下来报在「关联平台」ListenBrainz 那一格,ListenBrainz → Last.fm 报在 Last.fm 那一行,跟着台账变")
    let applyLedger = sourceBody("private func applyLedger(", in: service)
    expectEqual(sourceHas(applyLedger, "guard since > 0, !running, !autoRunning, Self.debugServersConsistent,")
                && sourceHas(applyLedger, "ListenSyncRules.autoDue(enabledSince: since, lastAttempt: summary.lastAttempt(direction), now: now,")
                && sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool", in: service), "args += [\"-auto\", \"-since\", String(autoSince)]")
                && sourceHas(sourceBody("private func run(dryRun: Bool, list: Bool", in: service),
                             "if let interval = Self.debugAutoInterval { args += [\"-interval\", String(Int(interval))] }"), true,
                "自动同步: 开着、到点、没在跑、两个假服务器要么都换要么都没换才起一轮,带打开的那一刻;调试间隔传给引擎")
    let debug = sourceBody("func debug(_ action: ListenSyncDebugAction) {", in: service)
    expectEqual(sourceHas(debug, "case let .auto(on):\nguard !on || Self.usingDebugServers else {")
                && sourceHas(debug, "case let .confirmAuto(on):\nguard on else {\nautoConfirmPresented = false\nreturn\n}\nguard Self.usingDebugServers else {"),
                true, "调试: 深链只在两个假服务器都换上时打开自动同步")
    let store = app("lyrimuse/Settings/FeatureSettingsStore.swift")
    expectEqual(sourceHas(store, "case listenSyncAutoLastfmToListenBrainzSince = \"listen_sync_auto_lfm2lb_since\"")
                && sourceHas(store, "case listenSyncAutoListenBrainzToLastfmSince = \"listen_sync_auto_lb2lfm_since\"")
                && sourceHas(sourceBody("func setListenSyncAuto(", in: store), "guard (listenSyncAutoSince(direction) > 0) != on else { return true }"),
                true, "自动同步: 开关记在 features.json(打开的那一刻),已经开着再开不刷新起点")
    expectEqual(sourceHas(app("lyrimuse/AppDelegate.swift"), "ListenSyncService.startAutoScheduler()"), true, "自动同步: App 启动就开始看点")
    expectEqual(sourceHas(sourceBody("private func runAuto(since: Int64) {", in: service),
                          "countedAt = nil\nif ListenSyncRules.recountAfterAuto(rowCounted: pending != nil, rowBlocked: pending?.blocked,\nautoAccepted: out.accepted, autoBlocked: out.blocked) {\nrefreshPending()\n}"),
                true, "自动同步: 一轮跑完按规则马上重数那一行,不等下次打开")
    expectEqual(sourceHas(sourceBody("var body: some View", in: row), "trailingWrapsBelow: true, subtitleKeepsLine: true) {"), true,
                "收听同步那一行: 按钮跟副标题排不下一行时挪到副标题下面,副标题不被挤成末行一两个词")
}
