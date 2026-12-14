import Foundation
import LyrimuseCore

// ListenBrainz 网站自己的 Last.fm 导入器:latest-import 回包解析、导出网站下拉第三项的门槛、五步引导按 services / latest-import /
// 提交开关 / 待补交换步、重复提示在提交关着时不出,以及 App 侧接线。见 12 章决策 180。

private typealias Web = ListenBrainzWebImport
private typealias Status = ListenBrainzServices.LatestImport

@MainActor
func runListenBrainzWebImportTests() {
    // ---- latest-import 回包 ----
    func parse(_ json: String) -> Status? { ListenBrainzServices.parseLatestImport(Data(json.utf8)) }
    expectEqual(parse(#"{"musicbrainz_id":"a","latest_import":1700000000,"status":{"state":"Importing","count":3200},"error":null}"#),
                Status(state: .importing, count: 3200, latest: 1_700_000_000), "latest-import: Importing 带已导入条数和导到的时刻")
    expectEqual(parse(#"{"musicbrainz_id":"a","latest_import":1765000000,"status":{"state":"Synced","count":12480}}"#),
                Status(state: .synced, count: 12_480, latest: 1_765_000_000), "latest-import: Synced")
    expectEqual(parse(#"{"musicbrainz_id":"a","latest_import":0,"status":null}"#), Status(state: nil),
                "latest-import: 从没开过导入 → status 为 null、latest_import 0 记成 nil")
    let failed = parse(#"{"musicbrainz_id":"a","latest_import":5,"status":{"state":"Error","count":12},"error":{"retry":true,"message":" Rate limit "}}"#)
    expectEqual(failed, Status(state: .error, count: 12, latest: 5, errorMessage: "Rate limit"), "latest-import: Error 带原话(去空白)")
    expectEqual(failed?.failed, true, "latest-import: Error 算出错")
    expectEqual(parse(#"{"latest_import":0,"status":null,"error":{"retry":false}}"#)?.failed, true,
                "latest-import: 没有 status 但带 error 也算出错(原话空)")
    expectEqual(parse(#"{"latest_import":0,"status":{"state":"Paused","count":-3}}"#), Status(state: .other("Paused"), count: 0),
                "latest-import: 认不出的 state 原样留着,负数条数记 0")
    expectEqual(parse(#"{"status":null}"#) == nil && parse("oops") == nil && parse("[]") == nil, true,
                "latest-import: 没有 latest_import、不是对象都当没查成")
    expectEqual(ListenBrainzServices.latestImportURL(root: "https://api.listenbrainz.org/", user: " a b ")?.absoluteString,
                "https://api.listenbrainz.org/1/latest-import?user_name=a%20b&service=lastfm", "latest-import: 地址走 api_root、带用户名和 service")
    expectEqual(ListenBrainzServices.latestImportURL(root: "https://api.listenbrainz.org", user: " ") == nil, true,
                "latest-import: 没有用户名不拼")

    // ---- 下拉第三项的门槛 ----
    func offered(lb: Bool = true, count: Int? = 40, website: Bool = false, guiding: Bool = false) -> Bool {
        Web.offered(listenBrainzLinked: lb, listenCount: count, websiteImportsLastfm: website, guiding: guiding)
    }
    expectEqual([offered(), offered(count: 0), offered(count: Web.maxListens)], [true, true, true],
                "网站导入: ListenBrainz 上收听不超过 \(Web.maxListens) 条时给第三项(含门槛本身)")
    expectEqual(offered(count: Web.maxListens + 1), false, "网站导入: 超过门槛一条就不给")
    expectEqual([offered(count: nil), offered(lb: false), offered(website: true), offered(guiding: true)].contains(true), false,
                "网站导入: 收听数未知、没连 ListenBrainz、网站已连着 Last.fm、正在引导都不给")
    expectEqual(Web.maxListens, 200, "网站导入: 门槛 200 条")

    // ---- 五步 ----
    let importing = Status(state: .importing, count: 10, latest: 100)
    let synced = Status(state: .synced, count: 99)
    let errored = Status(state: .error, count: 3, errorMessage: "x")
    func step(submitting: Bool, linked: Bool?, seen: Bool = false, status: Status? = nil,
              pending: Int? = 0, running: Bool = false) -> Web.Step? {
        Web.step(submitting: submitting, linked: linked, seenLinked: seen, status: status, backfillPending: pending, backfillRunning: running)
    }
    expectEqual(step(submitting: true, linked: false), .pause, "引导: 刚开始、提交开着 → 第 1 步暂停")
    expectEqual(step(submitting: false, linked: false), .connect, "引导: 暂停了、网站没连 → 第 2 步去关联")
    expectEqual(step(submitting: false, linked: nil), .connect, "引导: 还没查成 services、没见过连着 → 第 2 步")
    expectEqual(step(submitting: false, linked: true, seen: true), .waitSync, "引导: 连上了、还没进度 → 第 3 步等")
    expectEqual(step(submitting: false, linked: true, seen: true, status: importing), .waitSync, "引导: 导着 → 第 3 步")
    expectEqual(step(submitting: false, linked: true, seen: true, status: errored), .waitSync, "引导: 出错仍在第 3 步(显示错误)")
    expectEqual(step(submitting: false, linked: true, seen: true, status: synced), .disconnect, "引导: Synced → 第 4 步去断开")
    expectEqual(step(submitting: true, linked: true, seen: true, status: synced), .pause, "引导: 连着时又开了提交 → 退回第 1 步")
    expectEqual(step(submitting: false, linked: nil, seen: true, status: synced), .disconnect,
                "引导: services 没查成时按上次见过连着算")
    expectEqual(step(submitting: false, linked: false, seen: true, status: synced), .resume, "引导: 断开了、提交关着 → 第 5 步恢复")
    expectEqual(step(submitting: true, linked: false, seen: true, pending: 9), .backfill, "引导: 恢复了、还有待补交 → 第 5 步补交")
    expectEqual(step(submitting: true, linked: false, seen: true, pending: nil), .backfill, "引导: 待补交还没数出来也停在补交")
    expectEqual(step(submitting: true, linked: false, seen: true, pending: 0, running: true), .backfill, "引导: 正在补交仍停在补交")
    expectEqual(step(submitting: true, linked: false, seen: true, pending: 0), nil, "引导: 断开、恢复、补完 → 走完")
    expectEqual(Web.Step.allCases.map(\.number), [1, 2, 3, 4, 5, 5], "引导: 恢复和补交同属第 5 步")

    expectEqual([Web.progress(nil), Web.progress(Status(state: nil)), Web.progress(Status(state: .importing, count: 0))],
                [.waiting, .waiting, .importing(count: 0, latest: nil)], "进度: 没查到、没开过 → 等待;Importing 即使 0 条也算导着")
    expectEqual(Web.progress(importing), .importing(count: 10, latest: 100), "进度: 导着带条数和时刻")
    expectEqual(Web.progress(synced), .synced(count: 99), "进度: Synced")
    expectEqual(Web.progress(errored), .failed("x"), "进度: 出错带原话")

    // ---- 重复提示:提交关着不算重复 ----
    func twice(submitting: Bool) -> [ListenBrainzServices.Hint] {
        ListenBrainzServices.hints(services: ["lastfm"], spotifyListed: false, spotifyExcluded: false, lastfmScrobbling: true,
                                   listenBrainzSubmitting: submitting)
    }
    expectEqual(twice(submitting: true), [.lastfmImportTwice], "重复提示: 网站连着 Last.fm、往 Last.fm 交、提交开着 → 提示")
    expectEqual(twice(submitting: false), [], "重复提示: 提交暂停时 Last.fm 导入是唯一一份,不提示")

    // ---- 调试盖法 ----
    let p = ListenBrainzWebImportPreview.self
    expectEqual(p.offered.inputs.listenCount <= Web.maxListens && p.crowded.inputs.listenCount > Web.maxListens, true,
                "调试盖法: offered 在门槛内,crowded 超过门槛")
    func previewStep(_ x: ListenBrainzWebImportPreview) -> Web.Step? {
        let i = x.inputs
        return Web.step(submitting: i.submitting, linked: i.services.contains(ListenBrainzServices.lastfm), seenLinked: i.seenLinked,
                        status: i.status, backfillPending: i.backfillPending, backfillRunning: false)
    }
    expectEqual([p.pause, .connect, .queued, .importing, .synced, .error, .resume, .backfill].map(previewStep),
                [.pause, .connect, .waitSync, .waitSync, .disconnect, .waitSync, .resume, .backfill],
                "调试盖法: 各状态落到对应那一步")
    expectEqual(p.allCases.filter { $0.inputs.guiding }.count, 8, "调试盖法: 引导中的 8 种,offered / crowded / twice 不在引导")
    let t = p.twice.inputs
    expectEqual(ListenBrainzServices.hints(services: t.services, spotifyListed: false, spotifyExcluded: false, lastfmScrobbling: true,
                                           listenBrainzSubmitting: t.submitting), [.lastfmImportTwice],
                "调试盖法: twice 造出重复提示")

    // ---- App 接线 ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ path: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
    }
    let monitor = app("Settings/ListenBrainzServicesMonitor.swift")
    let row = sourceBody("struct ListenBrainzServicesHintRow: View {", in: monitor)
    expectEqual(sourceHas(row, "case .lastfmImportTwice:\nButton(L10n.t(\"暂停提交到 ListenBrainz\")) { ListenBrainzWebImportStore.shared.setSubmitting(false) }\n.help(L10n.t(\"收听仅记录在本机，可随时补交\"))\nButton(L10n.t(\"前往 ListenBrainz…\")) { openMusicServices() }")
                && sourceHas(row, "guard hint == .lastfmImportTwice, let status = webImport.latestImport else { return hint.detail }"), true,
                "重复提示: Last.fm 那一条带暂停按钮,有进度时说明下面加一行")
    expectEqual(sourceHas(monitor, "listenBrainzSubmitting: web?.submitting ?? features.listenBrainzSubmit)")
                && sourceHas(monitor, "if services.contains(ListenBrainzServices.lastfm) || ListenBrainzWebImportStore.shared.guiding {\nself.fetchLatestImport(root: ep.root, user: ep.user)")
                && sourceHas(sourceBody("private func fetchLatestImport(", in: monitor), "operation: \"latest-import\", limiter: limiter)")
                && !sourceHas(sourceBody("private func fetchLatestImport(", in: monitor), "Authorization"), true,
                "监视器: 判据带提交开关;连着 Last.fm 或在引导时查导入进度,走同一个限速闸、不带令牌")
    let guide = app("Settings/ListenBrainzWebImportGuide.swift")
    let storeInit = sourceBody("private init() {", in: guide)
    expectEqual(sourceHas(storeInit, "Task { @MainActor [weak self] in self?.refresh() }")
                && !sourceHas(storeInit, ".sink { [weak self] in self?.refresh() })\nrefresh()")
                && sourceHas(monitor, "if let web = ListenBrainzWebImportStore.shared.debugPreview { return web.inputs.services }"), true,
                "单例: 引导 store 的 init 不同步 refresh(monitor.services 反过来读 store.shared,同步调会递归 dispatch_once 崩)")
    expectEqual(sourceHas(guide, "guard debugPreview == nil else { return }\nlet features = FeatureSettingsStore.shared\nfeatures.listenBrainzSubmit = on\nTask { await features.save() }")
                && sourceHas(guide, "let total = inputs?.listenCount ?? ListenBrainzStatsService.shared.overview?.total"), true,
                "引导: 暂停 / 恢复就是拨页头那颗提交开关,调试盖着时不拨;门槛看 ListenBrainz 上的收听总数")
    let menu = sourceBody("struct LastfmExportSiteMenu: View {", in: app("Settings/ListenBrainzLastfmHistoryHintRow.swift"))
    expectEqual(sourceHas(menu, "entries: Self.entries(webImport: webImport.offered))")
                && sourceHas(menu, "if webImport {\nout.append(.divider)\nout.append(.action(L10n.t(\"ListenBrainz 网站导入…\")) { ListenBrainzWebImportStore.shared.start() })\nout.append(.note(L10n.t(\"无需下载文件，分五步完成\")))\n}"), true,
                "下拉: 给第三项时排在两家导出网站后面,点了开始引导")
    let tab = app("AccountLinkingTab.swift")
    expectEqual(sourceHas(sourceBody("private var listenBrainzSuggestionsGroup: some View", in: tab),
                          "if let guide {\nListenBrainzWebImportGuideRow(step: guide)\n}"), true, "建议分组: 引导那一行排最前")
}
