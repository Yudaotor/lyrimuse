import Foundation
import LyrimuseCore

// ListenBrainz 页「从文件导入」那一行:画哪一种、什么时候能点「补交」/「继续」、读不成文件的原因、规则卡接线、子命令参数、
// 停止发 SIGTERM、调试深链只在假 ListenBrainz 上真补交;顺带「从 Last.fm 同步」读不了 Last.fm 那档不指网站导入、页头待补交胶囊的悬停说明。
// 解析、判重、分批、续传本身在引擎(listenimportfile_test.go)。见 12 章决策 171。

@MainActor
func runListenImportTests(tab: String, syncRow: String, app: (String) -> String) {
    func state(previewing: Bool = false, read: Int = 0, preview: ListenImportPreview? = nil, previewFailed: Bool = false,
               running: Bool = false, progress: (done: Int, total: Int)? = nil, lastRun: ListenSyncRunResult? = nil,
               runFailed: Bool = false) -> ListenImportRowState {
        ListenImportRules.rowState(previewing: previewing, readCount: read, preview: preview, previewFailed: previewFailed, running: running,
                                   progress: progress, lastRun: lastRun, runFailed: runFailed)
    }
    let pending = ListenImportPreview(listens: 30, eligible: 12, already: 18, oldest: 100, newest: 200)

    // ---- 那一行的样子 ----
    expectEqual(state(), .idle, "导入: 没选文件")
    expectEqual(state(previewing: true, read: 3000, preview: pending), .reading(read: 3000), "导入: 预览中报读到的条数,压过上一份预览")
    expectEqual(state(previewFailed: true), .loadFailed(reason: nil), "导入: 子命令没跑成")
    expectEqual(state(preview: ListenImportPreview(fileError: .lovedTracks)), .fileError(.lovedTracks), "导入: 读不成文件报原因")
    expectEqual(ListenImportFileError(code: "too_large"), .tooLarge, "导入: 引擎的原因码")
    expectEqual(ListenImportFileError(code: "whatever"), .unrecognized, "导入: 认不出的原因码按认不出这个文件")
    expectEqual(state(preview: ListenImportPreview(eligible: 5, blocked: ListenSyncBlock.listenBrainzImportsLastfm.rawValue)), .importing,
                "导入: ListenBrainz 网站开着 Last.fm 导入时不补交")
    expectEqual(state(preview: ListenImportPreview(aborted: "listenbrainz history too long")),
                .loadFailed(reason: "listenbrainz history too long"), "导入: 读 ListenBrainz 没读完照实报")
    expectEqual(state(preview: ListenImportPreview(blocked: ListenSyncBlock.notConnected.rawValue)), .loadFailed(reason: nil),
                "导入: 别的停手原因按加载失败")
    expectEqual(state(preview: ListenImportPreview(listens: 30)), .nothing(listens: 30), "导入: 文件里的都已在 ListenBrainz 上")
    expectEqual(state(preview: pending), .pending(count: 12, already: 18, oldest: 100, newest: 200, servicesUnknown: false), "导入: 预览")
    expectEqual(state(preview: pending, running: true, progress: (done: 3, total: 12)), .running(done: 3, total: 12), "导入: 补交中报进度")
    expectEqual([state(read: 2000, preview: pending, running: true), state(read: 2000, running: true, progress: (done: 0, total: 12)),
                 state(preview: pending, running: true)],
                [.runningRead(read: 2000), .running(done: 0, total: 12), .running(done: 0, total: 0)],
                "导入: 补交中还在读 ListenBrainz 时报读到几条,算出要交几条后报 n/m(12 章决策 173)")
    let stopped = ListenSyncRunResult(accepted: 1000, remaining: 500, aborted: ListenImportRules.cancelledReason)
    expectEqual(state(preview: pending, lastRun: stopped), .finished(stopped), "导入: 补交结果压过预览")
    expectEqual(state(runFailed: true), .runFailed, "导入: 补交没跑成")

    // ---- 能不能点 ----
    expectEqual(ListenImportRules.canImport(state(preview: pending)), true, "导入: 有要补交的才能点「补交」")
    expectEqual([state(), state(preview: ListenImportPreview(listens: 30)), state(previewing: true), state(preview: pending, running: true)]
        .contains(where: ListenImportRules.canImport), false, "导入: 没选文件、都已有、预览中、补交中都点不了")
    expectEqual(ListenImportRules.canResume(.finished(stopped)) && ListenImportRules.stoppedByUser(stopped), true,
                "导入: 停下后还有剩下的给「继续」,写「已停止」")
    expectEqual(ListenImportRules.canResume(.finished(ListenSyncRunResult(accepted: 3, remaining: 2)))
                || ListenImportRules.canResume(.finished(ListenSyncRunResult(accepted: 3, aborted: "x"))), false,
                "导入: 没中断、或中断时已没有剩下的不给「继续」")
    let readFailed = ListenSyncRunResult(aborted: "listenbrainz unavailable")
    expectEqual(ListenImportRules.canResume(.finished(readFailed))
                && ListenImportRules.canResume(.finished(ListenSyncRunResult(aborted: ListenImportRules.cancelledReason)))
                && ListenImportRules.stoppedBeforeSending(readFailed), true,
                "导入: 读 ListenBrainz 时就中断或停下(还没算出剩几条)也给「继续」")
    expectEqual(ListenImportRules.canResume(.finished(ListenSyncRunResult(aborted: ListenImportRules.historyTooLongReason))), false,
                "导入: 读不完历史的重跑也读不完,不给「继续」")
    let engineDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse-engine")
    let importGo = (try? String(contentsOf: engineDir.appendingPathComponent("listenimportfile.go"), encoding: .utf8)) ?? ""
    expectEqual(sourceBytes(importGo, contain: "out.AbortedReason = \"\(ListenImportRules.historyTooLongReason)\""), true,
                "导入: 「读不完历史」的原因串跟引擎一致")

    // ---- 没有日期的 ----
    let finished = ListenImportRowState.finished(ListenSyncRunResult(accepted: 3))
    expectEqual([state(preview: pending), .nothing(listens: 3), finished, .fileError(.empty)].map { ListenImportRules.undatedNote($0, undated: 7) },
                [7, 7, 7, 7], "没有日期: 预览、都已有、补交结果、没有收听记录都写几次")
    expectEqual([.idle, .reading(read: 1), .running(done: 1, total: 2), .fileError(.lovedTracks), .importing, .runFailed]
        .compactMap { ListenImportRules.undatedNote($0, undated: 7) }, [], "没有日期: 读的时候、补交中、停手、没跑成的不写")
    expectEqual(ListenImportRules.undatedNote(finished, undated: 0), nil, "没有日期: 一次都没有不写")

    // ---- 接线 ----
    let row = app("lyrimuse/Settings/ListenImportRow.swift")
    expectEqual(sourceHas(sourceBody("private func resultText(", in: row),
                          "var parts: [String] = []\nif !ListenImportRules.stoppedBeforeSending(run) {"), true,
                "结果: 读 ListenBrainz 时就中断的不写「已补交 0 次收听」")
    let service = app("lyrimuse/Settings/ListenImportService.swift")
    expectEqual(sourceHas(row, "subtitle: subtitleWithUndated(state),") && sourceHas(service, "(lastRun ?? preview)?.file?.undated ?? 0"), true,
                "没有日期: 那一行接在副标题后面,次数取自引擎的文件统计")
    expectEqual(sourceHas(sourceBody("private var listenBrainzRulesCard: some View", in: tab),
                          "ListenSyncRow(direction: .lastfmToListenBrainz)\n}\nCardDivider()\nListenImportRow()\n}"), true,
                "规则卡: 「从文件导入」接在「从 Last.fm 同步」后面,不要求连 Last.fm")
    let run = sourceBody("private func run(_ file: URL, dryRun: Bool, list: Bool, listChild: ChildPID? = nil)", in: service)
    expectEqual(sourceHas(run, "var args = [Self.subcommand, \"-dir\", ListenSyncDirection.lastfmToListenBrainz.rawValue, \"-file\", file.path, \"-timeout\", String(seconds)]")
                && sourceHas(run, "env[\"LISTENBRAINZ_TOKEN\"] = lb.token")
                && !sourceBytes(run, contain: "-lastfm-root"), true,
                "子命令: 带文件路径、跟着假 ListenBrainz 走,不碰 Last.fm")
    expectEqual(sourceHas(sourceBody("func stop() {", in: service), "kill(pid, SIGTERM)")
                && sourceHas(run, "onLaunch: { child?.set($0) })"), true, "停止: 给正在跑的补交子命令发 SIGTERM")
    expectEqual(sourceHas(sourceBody("func debug(_ action: ListenImportDebugAction) {", in: service),
                          "case .start:\nguard ListenBrainzStatsService.shared.debugServer != nil else {"), true,
                "调试: 深链真补交只在换上假 ListenBrainz 时认")
    expectEqual(sourceHas(service, "panel.allowedContentTypes = ListenImportRules.fileExtensions.compactMap { UTType(filenameExtension: $0) }")
                && ListenImportRules.fileExtensions == ["json", "csv"], true, "选文件: 只给选 JSON、CSV")
    expectEqual(ListenImportFileError.allCases.allSatisfy { sourceBytes(sourceBody("static func fileErrorText(", in: row), contain: "case .\($0):") },
                true, "读不成文件: 每种原因都有一句")

    // ---- 从 Last.fm 同步读不了 Last.fm 那档 ----
    let needsPro = sourceBody("private func trailing(", in: syncRow)
    expectEqual(sourceHas(needsPro, "Button(L10n.t(\"从文件导入\")) { ListenBrainzLastfmHistoryStore.reveal(.importFile) }\n.hoverNote(")
                && !sourceBytes(syncRow, contain: "importPage"), true,
                "要 Pro 那档: 指向下面「从文件导入」,不引导去网站开 Last.fm 导入")
    expectEqual(sourceHas(sourceBody("private func listenBrainzPendingControls(", in: tab),
                          ".hoverNote(lbBackfill.listPresented ? nil : L10n.t(\"本机记录未连接 Last.fm 时的收听和未提交到 ListenBrainz 的收听；更早的 Last.fm 收听可在「规则」中从文件导入\"))")
                && !sourceBytes(tab, contain: "网站从 Last.fm 导入\")"), true,
                "待补交胶囊: 悬停指向「从文件导入」,不引导去网站开 Last.fm 导入")
    runListenBrainzLastfmHistoryHintTests(tab: tab, syncRow: syncRow, app: app)
}
