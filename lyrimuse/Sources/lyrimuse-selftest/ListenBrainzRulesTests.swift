import Foundation
import LyrimuseCore

// ListenBrainz 第四期「补交、规则、提示」:网站上连着的服务(services)的解析与重复提示判据、「提交收听的播放器」两份名单的
// 接线(App 写的键、引擎热重读的键、两处开会话、LB 两个出口)、「补交本机记录」接到哪条子命令、菜单栏底栏与首启引导的
// ListenBrainz 项。见 12 章决策 129。

private typealias ServicesAPI = ListenBrainzServices

@MainActor
func runListenBrainzRulesTests() {
    // ---- services 回包与提示判据 ----
    let body = Data(#"{"user_name":"hwnrwx","services":["spotify"," LastFM ",""]}"#.utf8)
    expectEqual(ListenBrainzServices.parse(body), ["spotify", "lastfm"], "services: 解出服务名,去空白转小写、丢空串")
    expectEqual(ListenBrainzServices.parse(Data(#"{"user_name":"x"}"#.utf8)) == nil
                && ListenBrainzServices.parse(Data("oops".utf8)) == nil, true, "services: 没有 services 数组、不是 JSON 都当没查成")
    expectEqual(ListenBrainzServices.url(root: "https://api.listenbrainz.org/", user: "a b")?.absoluteString,
                "https://api.listenbrainz.org/1/user/a%20b/services", "services: 地址走 api_root、用户名转义")
    expectEqual(ListenBrainzServices.url(root: "https://api.listenbrainz.org", user: "  ") == nil, true, "services: 没有用户名不拼")

    func hints(_ services: Set<String>?, listed: Bool = true, excluded: Bool = false, lastfm: Bool = false) -> [ServicesAPI.Hint] {
        ServicesAPI.hints(services: services, spotifyListed: listed, spotifyExcluded: excluded, lastfmScrobbling: lastfm)
    }
    expectEqual(hints(["spotify"]), [.spotifyTwice], "services: 连着 Spotify、这边也交 Spotify → 每首两条")
    expectEqual(hints(["spotify"], excluded: true), [], "services: 这边排除了 Spotify 就不提示")
    expectEqual(hints(["spotify"], listed: false), [], "services: Spotify 不在那一排候选里不提示")
    expectEqual(hints([]), [], "services: 什么都没连不提示")
    expectEqual(hints(nil, lastfm: true), [], "services: 还没查成不提示")
    expectEqual(hints(["lastfm"], lastfm: true), [.lastfmImportTwice], "services: 从 Last.fm 导入、这边也往 Last.fm 交 → 每首两条")
    expectEqual(hints(["lastfm"], lastfm: false), [], "services: 没往 Last.fm 交时 Last.fm 导入不算重复")
    expectEqual(hints(["spotify", "lastfm"], lastfm: true), [.spotifyTwice, .lastfmImportTwice], "services: 两条都成立时都提示,Spotify 在前")
    expectEqual(ListenBrainzServicesPreview.linked.services == ["spotify"] && ListenBrainzServicesPreview.unlinked.services.isEmpty,
                true, "services: 调试盖法 1 = 连着 Spotify,0 = 什么都没连")

    // ---- 接线契约 ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let repo = sources.deletingLastPathComponent().deletingLastPathComponent()
    func code(_ url: URL) -> String {
        strippingCommentLines((try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }
    func app(_ rel: String) -> String { code(sources.appendingPathComponent(rel)) }
    func engine(_ name: String) -> String { code(repo.appendingPathComponent("lyrimuse-engine/" + name)) }
    func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    let monitor = app("lyrimuse/Settings/ListenBrainzServicesMonitor.swift")
    expectEqual(sourceHas(monitor, "request?.setValue(\"Token \" + ep.token, forHTTPHeaderField: \"Authorization\")")
                && sourceHas(monitor, "ListenBrainzStatsService.send(request, operation: \"services\", limiter: limiter)")
                && sourceHas(monitor, "LastfmSpotifyLink.checkDue(lastChecked: previous?.at, now: Date(), maxAge: maxAge, wouldAnnounce: false)"),
                true, "services 监视: 带令牌、经同一个限速闸、查的节奏照 Last.fm 那份")
    expectEqual(sourceHas(monitor, "spotifyExcluded: features.listenBrainzExcludedBundles.contains(PlaybackPlayer.spotify.bundleIdentifier)")
                && sourceHas(monitor, "let spotifyListed = LastfmSpotifyLinkMonitor.spotifyListed()"), true,
                "services 监视: 排除看的是 ListenBrainz 那份名单,候选跟 Last.fm 那份同一套")
    expectEqual(sourceHas(app("lyrimuse/AppDelegate.swift"), "ListenBrainzServicesMonitor.shared.start()"), true, "services 监视: 启动时开")

    let backfill = app("lyrimuse/Settings/ListenBrainzBackfillService.swift")
    expectEqual(backfill.contains("private static let subcommand = \"backfill-listenbrainz\"")
                && sourceHas(backfill, "if let server, !dryRun {")
                && sourceHas(backfill, "env[\"LISTENBRAINZ_TOKEN\"] = server.token"), true,
                "补交: 调 backfill-listenbrainz,只有真跑且换了本机假服务器时才改发往别处")
    expectEqual(sourceHas(sourceBody("func runAgainstDebugServer() {", in: backfill),
                          "guard ListenBrainzStatsService.shared.debugServer != nil else {"), true,
                "补交: 调试深链真跑只在本机假服务器上")
    expectEqual(count(backfill, "decodeIfPresent(") == 8, true, "补交: 结果每个字段都 decodeIfPresent(Go 那边 omitempty 的缺 key 不 throw)")

    let tab = app("lyrimuse/AccountLinkingTab.swift")
    expectEqual(sourceHas(tab, "excluded: features.listenBrainzExcludedBundles")
                && sourceHas(tab, "features.updateListenBrainzExclusion(submitted: on ? [bundleID] : [], excluded: on ? [] : [bundleID])")
                && count(tab, "PlayerBundleChipsRow(") == 3, true,
                "提交收听的播放器: 同一个芯片组件、同一套候选,写 ListenBrainz 那份名单")
    expectEqual(sourceHas(tab, "if listenBrainzSection == .settings {\nlistenBrainzRulesCard\n}"), true, "规则卡只在「规则」段")
    let lbResult = sourceBody("private func listenBrainzBackfillResultText(", in: tab)
    expectEqual(sourceHas(lbResult, "[String(format: L10n.plural(\"%@ 次被 ListenBrainz 拒收\", count: run.rejected), run.rejected.formatted())] : []")
                && sourceHas(lbResult, "parts.append(String(format: L10n.t(\"已中断：%@\"), reason))")
                && sourceHas(lbResult, "guard aborted || run.accepted + run.alreadyThere + run.rejected > 0 || pending == 0 else { return nil }")
                && sourceHas(tab, "if let run = shown.lastRun, let text = listenBrainzBackfillResultText(run, pending: shown.pending) { return text }")
                && !sourceBytes(tab, contain: "joined(separator: \"，\")"), true,
                "补交结果: 报被拒条数和中断原因(同 Last.fm),分句逗号按界面语言")

    let store = app("lyrimuse/Settings/FeatureSettingsStore.swift")
    expectEqual(store.contains("case listenBrainzExcludedBundles = \"listenbrainz_excluded_bundles\"")
                && count(store, "listenBrainzExcludedBundles") >= 6, true,
                "提交收听的播放器: 文件字段 / 键名 / 发布属性 / 快照写 / 读盘 / update 都接上")
    let features = engine("features.go"), exclude = engine("lastfmexclude.go"), poller = engine("poller.go")
    expectEqual(features.contains("json:\"listenbrainz_excluded_bundles,omitempty\"")
                && exclude.contains("json:\"listenbrainz_excluded_bundles\""), true,
                "提交收听的播放器: 引擎启动读和热重读认同一个键,跟 App 写的一字不差")
    expectEqual(count(poller, "= lbExcluded(p.cur.Bundle)") == 2 && poller.contains("if !lbSkip {")
                && poller.contains("if sess.lbExcluded {") && poller.contains("!tooShortForLB(p.sess.meta.Duration) && !p.sess.lbExcluded"),
                true, "提交收听的播放器: 两处开会话算标记,正在播放、收听提交、退出兜底三个出口都挡")

    let panel = app("lyrimuse/MenuBar/MenuBarPanel.swift"), panelSettings = app("lyrimuse/UI/MenuBarPanelLayoutSettings.swift")
    expectEqual(count(panel, "lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog") == 2
                && sourceHas(panelSettings, "lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog")
                && sourceHas(panel, "case .listenBrainz: return MenuBarPanelLayout.FooterItem.panelShows(listenBrainzStatus)")
                && sourceHas(panelSettings, "case .listenBrainz: return MenuBarPanelLayout.FooterItem.panelShows(listenBrainzStatus)"), true,
                "底栏 ListenBrainz: 面板和设置窗口同一个判据,积压、令牌被拒跟侧栏那一行同一个来源")
    expectEqual(MenuBarPanelLayout.FooterItem(rawValue: "listenbrainz") == .listenBrainz, true, "底栏 ListenBrainz: 存盘值")

    // ---- 提交规则:暂停开关、短曲目、提交时机、写法(12 章决策 133) ----
    let lbKeys: [(swift: String, json: String)] = [("listenBrainzSubmit", "listenbrainz_submit"),
                                                   ("listenBrainzShortTracks", "listenbrainz_short_tracks"),
                                                   ("listenBrainzScrobblePoint", "listenbrainz_scrobble_point"),
                                                   ("listenBrainzWriteMode", "listenbrainz_write_mode")]
    for key in lbKeys {
        expectEqual(store.contains("case \(key.swift) = \"\(key.json)\"") && features.contains("json:\"\(key.json),omitempty\"")
                    && count(store, key.swift) >= 5, true,
                    "提交规则: \(key.json) 文件字段 / 键名 / 发布属性 / 快照写 / 读盘都接上,引擎认同一个键")
    }
    expectEqual([sourceHas(store, "listenBrainzSubmit = f.listenBrainzSubmit ?? true"),
                 sourceHas(store, "listenBrainzShortTracks = f.listenBrainzShortTracks ?? false"),
                 sourceHas(store, "listenBrainzScrobblePoint = f.listenBrainzScrobblePoint.flatMap(LastfmScrobblePoint.init(rawValue:)) ?? .half"),
                 sourceHas(store, "listenBrainzWriteMode = f.listenBrainzWriteMode.flatMap(ListenBrainzWriteMode.init(rawValue:)) ?? .smart"),
                 sourceHas(store, "@Published public var listenBrainzSubmit = true"),
                 sourceHas(store, "@Published public var listenBrainzWriteMode: ListenBrainzWriteMode = .smart")],
                [true, true, true, true, true, true],
                "提交规则: 缺键时照常提交、短曲目关、官方时机、写法智能,跟引擎缺键的默认一致")
    let writeMode = engine("lbwritemode.go")
    expectEqual(sourceHas(store, "case smart, match, raw") && writeMode.contains("lbWriteRaw   = \"raw\"")
                && writeMode.contains("lbWriteSmart = \"smart\"") && writeMode.contains("lbWriteMatch = \"match\"")
                && sourceHas(features, "ListenBrainzPaused:           !boolOr(f.ListenBrainzSubmit, true),"), true,
                "提交规则: 写法三档的存盘值跟引擎常量逐字相同,开关缺键 = 照常提交")
    let fields = sourceBody("private var listenBrainzFields: some View {", in: tab)
    let rules = sourceBody("private var listenBrainzRulesCard: some View {", in: tab)
    let backfillRow = sourceBody("private var listenBrainzBackfillRow: some View {", in: tab)
    expectEqual(sourceHas(fields, "if !listenBrainzSavedToken.isEmpty {\nCardDivider()\nlistenBrainzSubmitToggleRow\n}")
                && sourceHas(sourceBody("private var listenBrainzSubmitToggleRow: some View {", in: tab),
                             "set: { features.listenBrainzSubmit = $0; Task { await features.save() } }"), true,
                "提交规则: 「提交收听到 ListenBrainz」在连接卡、连着账号才出现,拨了就存")
    expectEqual(sourceHas(rules, "if features.listenBrainzSubmit {\nlistenBrainzSubmitRules\n} else {")
                && sourceHas(backfillRow, ".disabled(lbBackfill.busy || lbBackfill.debugPreview != nil || !features.listenBrainzSubmit)"), true,
                "提交规则: 关着时规则四行换成提示、「补交」按钮置灰")
    let submitRules = sourceBody("private var listenBrainzSubmitRules: some View {", in: tab)
    expectEqual(["get: { features.listenBrainzWriteMode }", "get: { features.listenBrainzScrobblePoint }",
                 "get: { features.listenBrainzShortTracks }", "excluded: features.listenBrainzExcludedBundles"].allSatisfy { submitRules.contains($0) }
                && count(submitRules, "Task { await features.save() }") == 3, true,
                "提交规则: 写法、时机、短曲目三行写 ListenBrainz 自己的键,不碰 Last.fm 那份")

    let onboarding = app("lyrimuse/OnboardingView.swift")
    let tiles = sourceBody("private var scrobbleTiles: some View {", in: onboarding)
    expectEqual(sourceHas(tiles, "destination: .lastfm") && sourceHas(tiles, "destination: .listenBrainz")
                && sourceHas(tiles, "config.isListenBrainzReadable"), true, "首启引导: 收听记录那一格有 Last.fm 和 ListenBrainz 两张小卡")
}
