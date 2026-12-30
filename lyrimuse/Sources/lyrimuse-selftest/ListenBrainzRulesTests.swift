import Foundation
import LyrimuseCore

// ListenBrainz 第四期「补交、规则、提示」:网站上连着的服务(services)的解析与重复提示判据、「提交收听的播放器」两份名单的
// 接线(App 写的键、引擎热重读的键、两处开会话、LB 两个出口)、「补交本机记录」接到哪条子命令、菜单栏底栏与首启引导的
// ListenBrainz 项。见 12 章决策 129。

private typealias ServicesAPI = ListenBrainzServices
private typealias Running = ListenBrainzBackfillRunning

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
    func dropped(_ services: Set<String>?, seen: Bool = true, listed: Bool = true, excluded: Bool = true) -> [ServicesAPI.Hint] {
        ServicesAPI.hints(services: services, spotifyListed: listed, spotifyExcluded: excluded, lastfmScrobbling: false, spotifySeenBefore: seen)
    }
    expectEqual(dropped([]), [.spotifyDroppedWhileExcluded], "services: 上次连着 Spotify、这次没了、这边排除了 → 哪边都不记")
    expectEqual(dropped([], seen: false), [], "services: 从没见过连着 Spotify 不提示")
    expectEqual(dropped([], excluded: false), [], "services: 这边照交 Spotify 不提示")
    expectEqual(dropped([], listed: false), [], "services: Spotify 不在那一排候选里不提示")
    expectEqual(dropped(["spotify"]), [], "services: 还连着 Spotify 不算断开")
    expectEqual(dropped(nil), [], "services: 还没查成不提示")
    expectEqual(ServicesAPI.hints(services: ["spotify"], spotifyListed: true, spotifyExcluded: false, lastfmScrobbling: false,
                                  listenBrainzSubmitting: false), [], "services: 提交关着时 Spotify 不算记两次(只有网站导入那一份)")
    expectEqual(ServicesAPI.hints(services: [], spotifyListed: true, spotifyExcluded: true, lastfmScrobbling: false, spotifySeenBefore: true,
                                  listenBrainzSubmitting: false), [], "services: 提交关着时 Spotify 断开不提示(办法是在这边提交 Spotify,用不上)")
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
    let remember = sourceBody("private func rememberSpotify(", in: monitor)
    expectEqual(sourceHas(remember, "if services.contains(ListenBrainzServices.spotify) {\ndefaults.set(name, forKey: Self.spotifySeenKey)")
                && sourceHas(remember, "} else if let seen = defaults.string(forKey: Self.spotifySeenKey), seen != name {")
                && sourceHas(monitor, "self.rememberSpotify(services, user: ep.user)\nself.refreshHints(announce: true)")
                && sourceHas(monitor, "spotifySeenBefore: spotifySeenBefore,"), true,
                "services 监视: 按账号记着上次连没连 Spotify,断开后靠它认出来,换账号清掉")
    let sync = sourceBody("private func syncNotification(announce: Bool) {", in: monitor)
    expectEqual(sourceHas(sync, "guard debugPreview == nil, ListenBrainzWebImportStore.shared.debugPreview == nil, let user = lastCheck?.user,\nservices != nil else { return }")
                && sourceHas(sync, "guard announce, UserDefaults.standard.string(forKey: Self.announcedKey) != name else { return }")
                && sourceHas(app("lyrimuse/Settings/UnknownPlayerNotifier.swift"), "if category == ListenBrainzServicesMonitor.categoryID {"),
                true, "services 监视: 哪边都不记只在刚查成时弹一次通知,调试盖着不弹,点通知进 ListenBrainz 页")

    let backfill = app("lyrimuse/Settings/ListenBrainzBackfillService.swift")
    expectEqual(backfill.contains("private static let subcommand = \"backfill-listenbrainz\"")
                && sourceHas(backfill, "if let server, !dryRun {")
                && sourceHas(backfill, "env[\"LISTENBRAINZ_TOKEN\"] = server.token"), true,
                "补交: 调 backfill-listenbrainz,只有真跑且换了本机假服务器时才改发往别处")
    expectEqual(sourceHas(sourceBody("func runAgainstDebugServer() {", in: backfill),
                          "guard ListenBrainzStatsService.shared.debugServer != nil else {"), true,
                "补交: 调试深链真跑只在本机假服务器上")
    expectEqual(count(backfill, "decodeIfPresent(") == 9, true, "补交: 结果每个字段都 decodeIfPresent(Go 那边 omitempty 的缺 key 不 throw)")

    // 正在补交时胶囊报什么:读 ListenBrainz 上已有的收听那一步报读到几条,不停在「0/N」(12 章决策 172)。
    expectEqual([Running.state(total: nil, done: 0, phase: nil, read: 0), Running.state(total: 0, done: 0, phase: Running.readPhase, read: 5),
                 Running.state(total: 299, done: 0, phase: Running.readPhase, read: 0)],
                [.starting, .starting, .starting], "补交进度: 没有进度、总数为 0、刚开始读还一条没读到都写「正在补交…」")
    expectEqual([Running.state(total: 299, done: 0, phase: Running.readPhase, read: 3000),
                 Running.state(total: 2500, done: 1000, phase: Running.readPhase, read: 1000)],
                [.reading(read: 3000), .reading(read: 1000)], "补交进度: 在读 ListenBrainz 上已有的收听时报读到几条,后面几批也一样")
    expectEqual([Running.state(total: 2500, done: 1000, phase: Running.readPhase, read: 0), Running.state(total: 299, done: 257, phase: nil, read: 0),
                 Running.state(total: 299, done: 0, phase: "", read: 0)],
                [.submitting(done: 1000, total: 2500), .submitting(done: 257, total: 299), .submitting(done: 0, total: 299)],
                "补交进度: 后面一批刚开始读时报已有着落的条数,在交时报 n/m")
    // 交之前查匹配条目那一步报查完几首 / 要查几首(12 章决策 173)。
    expectEqual([Running.state(total: 299, done: 257, phase: Running.lookupPhase, read: 0, lookupDone: 50, lookupTotal: 42),
                 Running.state(total: 299, done: 257, phase: Running.lookupPhase, read: 0, lookupDone: 0, lookupTotal: 42),
                 Running.state(total: 299, done: 257, phase: Running.lookupPhase, read: 0)],
                [.lookingUp(done: 42, total: 42), .lookingUp(done: 0, total: 42), .submitting(done: 257, total: 299)],
                "补交进度: 查匹配条目时报查完几首 / 要查几首,没有要查的按在交")
    let goBackfill = engine("lbbackfill.go")
    expectEqual(goBackfill.contains("lbBackfillPhaseRead   = \"\(Running.readPhase)\"")
                && goBackfill.contains("lbBackfillPhaseLookup = \"\(Running.lookupPhase)\"")
                && goBackfill.contains("`json:\"phase,omitempty\"`") && goBackfill.contains("`json:\"read,omitempty\"`")
                && goBackfill.contains("`json:\"lookupDone,omitempty\"`") && goBackfill.contains("`json:\"lookupTotal,omitempty\"`"),
                true, "补交进度: 引擎进度文件的 phase / read / lookupDone / lookupTotal 字段名和两步的值跟 App 一致")
    let tabForProgress = app("lyrimuse/AccountLinkingTab.swift")
    let subtitle = sourceBody("private func listenBrainzBackfillSubtitle(", in: tabForProgress)
    let runningText = sourceBody("static func backfillRunningText(", in: tabForProgress)
    let runningLine = "if shown.running { return Self.backfillRunningText(shown.progress?.running ?? .starting) }"
    expectEqual(sourceHas(subtitle, runningLine) && sourceHas(runningText, "switch state {")
                && sourceHas(runningText, "case let .reading(read): return String(format: L10n.t(\"正在读取 ListenBrainz 上的收听（%@）\"), read.formatted())")
                && sourceHas(runningText, "case let .lookingUp(done, total): return String(format: L10n.t(\"正在查找匹配条目（%1$@/%2$@）\"), done.formatted(), total.formatted())"),
                true, "补交进度: 页头胶囊按进度文件的 phase 报在读、在查匹配条目还是在交")
    // Last.fm 补交同一份进度文件格式,没有读已有收听那一步;胶囊跟 ListenBrainz 共用出字(12 章决策 182)。
    let goLastfmBackfill = engine("backfill.go")
    expectEqual(goLastfmBackfill.contains("backfillPhaseLookup = \"\(Running.lookupPhase)\"")
                && goLastfmBackfill.contains("`json:\"phase,omitempty\"`") && goLastfmBackfill.contains("`json:\"lookupDone,omitempty\"`")
                && goLastfmBackfill.contains("`json:\"lookupTotal,omitempty\"`") && !goLastfmBackfill.contains("`json:\"read,omitempty\"`"),
                true, "补交进度(Last.fm): 引擎进度文件的 phase / lookupDone / lookupTotal 字段名和查匹配条目那一步的值跟 App 一致")
    let lastfmBackfillService = app("lyrimuse/Settings/ScrobbleBackfillService.swift")
    expectEqual(sourceHas(sourceBody("var running: ListenBrainzBackfillRunning {", in: lastfmBackfillService),
                          "ListenBrainzBackfillRunning.state(total: total, done: done, phase: phase, read: 0, lookupDone: lookupDone ?? 0, lookupTotal: lookupTotal ?? 0)")
                && sourceHas(sourceBody("private func lastfmPendingPillText(", in: tabForProgress), runningLine)
                && sourceHas(sourceBody("private var lastfmPendingControls: some View", in: tabForProgress),
                             "accountHeaderPendingLabel(lastfmPendingPillText(count: items.count, shown: shown), running: shown.running)")
                && sourceHas(sourceBody("var shownProgress: (running: Bool, progress: Progress?) {", in: lastfmBackfillService),
                             "if let debugProgress { return (true, debugProgress) } return (running, progress)"),
                true, "补交进度(Last.fm): 胶囊同 ListenBrainz 按 phase 报在查匹配条目还是在交,进度文件还没写出来时写正在补交")
    expectEqual([Running.state(total: 12, done: 3, phase: Running.lookupPhase, read: 0, lookupDone: 4, lookupTotal: 9),
                 Running.state(total: 12, done: 5, phase: nil, read: 0)],
                [.lookingUp(done: 4, total: 9), .submitting(done: 5, total: 12)],
                "补交进度(Last.fm): debug/lastfm-backfill?state=lookup|running 那两份分别报查匹配条目 4/9、在交 5/12")
    let lastfmDebugPending = sourceBody("func setDebugPending(count: Int?) {", in: lastfmBackfillService)
    expectEqual(lastfmDebugPending.range(of: "debugProgress = nil").map { hit in
                    lastfmDebugPending.range(of: "guard let count else").map { hit.lowerBound < $0.lowerBound } ?? false
                } ?? false,
                true, "补交进度(Last.fm): debug/lastfm-backfill?state=pending 收掉 state=running|lookup 造的进度,同 ListenBrainz 一次只造一档")
    let syncRowForProgress = app("lyrimuse/Settings/ListenSyncRow.swift")
    expectEqual(sourceHas(syncRowForProgress, "case let .lookingUp(done, total):")
                && sourceHas(syncRowForProgress, "case .running, .lookingUp, .counting:")
                && sourceHas(app("lyrimuse/Settings/ListenSyncService.swift"), "guard phase == ListenBrainzBackfillRunning.lookupPhase else { return nil }"),
                true, "收听同步进度: 交之前查匹配条目时那一行报查完几首,照样转圈")
    let importRowForProgress = app("lyrimuse/Settings/ListenImportRow.swift")
    expectEqual(sourceHas(importRowForProgress, "case .running, .runningRead:") && sourceHas(importRowForProgress, "case let .runningRead(read):")
                && sourceHas(sourceBody("func startImport(", in: app("lyrimuse/Settings/ListenImportService.swift")), "readCount = 0"),
                true, "从文件导入进度: 补交时读 ListenBrainz 那一段报读到几条、照样给「停止」,读数从 0 起")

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
    expectEqual(sourceHas(sourceBody("private var listenBrainzRulesCard: some View", in: tab),
                          "SettingsCard(cornerRadius: 18) {\nSettingsCardHeader(title: L10n.t(\"提交规则\"))\nif features.listenBrainzSubmit {"), true,
                "规则卡: 第一行是卡头「提交规则」(同 Last.fm「Scrobble 规则」)")
    // 页头的待补交:有待补交、正在补交、刚补交完时出现(同 Last.fm 页),只在连着账号时;规则卡里不再有补交(12 章决策 169)。
    let headerControls = sourceBody("private var accountHeaderControls: some View", in: tab)
    expectEqual(sourceHas(headerControls, "let pendingShown = Self.listenBrainzBackfillShowsInHeader(shown, listOpen: lbBackfill.listPresented)")
                && sourceHas(headerControls, "ListenBrainzHeaderControls(history: ListenBrainzStatsService.shared.history, pending: pendingShown, notes: [listenBrainzSubmitNote, listenBrainzBackfillNote(shown)].compactMap { $0 }) { listenBrainzPendingControls(shown) }")
                && sourceHas(sourceBody("private var listenBrainzPage: some View", in: tab), ".settingsPolling(every: 5) { lbBackfill.refreshIfLogChanged() }")
                && sourceHas(sourceBody("static func listenBrainzBackfillShowsInHeader(", in: tab),
                             "listOpen || shown.running || (shown.pending ?? 0) > 0 || shown.lastRun != nil")
                && !sourceHas(sourceBody("private var listenBrainzRulesCard: some View", in: tab), "Backfill"), true,
                "页头: 有待补交时看得到待补交胶囊;清单浮层开着时胶囊一直在,浮层里删空不收起、浮层不关;规则卡里没有补交")
    expectEqual(sourceHas(tab, "L10n.t(\"不再向 ListenBrainz 提交收听；未提交的收听留在本机，重新连接后可补交\")")
                && !sourceHas(tab, "重新连接后自动补交"), true,
                "断开确认框: 断开期间的收听要手动补交,不写「自动补交」")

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
    expectEqual(sourceCount(panel, "lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog, lbSubmitting: FeatureSettingsStore.shared.listenBrainzSubmit") == 2
                && sourceHas(panelSettings, "lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog, lbSubmitting: FeatureSettingsStore.shared.listenBrainzSubmit")
                && sourceHas(panel, "case .listenBrainz: return MenuBarPanelLayout.FooterItem.panelShows(listenBrainzStatus)")
                && sourceHas(panelSettings, "case .listenBrainz: return MenuBarPanelLayout.FooterItem.panelShows(listenBrainzStatus)"), true,
                "底栏 ListenBrainz: 面板和设置窗口同一个判据,积压、令牌被拒跟侧栏那一行同一个来源")
    expectEqual(MenuBarPanelLayout.FooterItem(rawValue: "listenbrainz") == .listenBrainz, true, "底栏 ListenBrainz: 存盘值")
    // 暂停提交时侧栏、页头、底栏都不报积压(同 Last.fm 看 scrobbling 开关):积压判据带开关,每处传积压的地方都传开关。
    expectEqual(sourceHas(sourceBody("func destinationStatus(for destination: AccountDestination", in: app("lyrimuse/AccountLinkingTab.swift")),
                          "if config.isListenBrainzConfigured, lbSubmitting, lbBacklog > 0 {"), true,
                "积压提示: 暂停提交时不报")
    var backlogWithoutSwitch: [String] = []
    if let walker = FileManager.default.enumerator(atPath: sources.appendingPathComponent("lyrimuse").path) {
        for case let rel as String in walker where rel.hasSuffix(".swift") {
            let text = app("lyrimuse/" + rel)
            guard sourceBytes(text, contain: "lbBacklog:") else { continue }
            if count(text, "lbBacklog:") != count(text, "lbSubmitting:") { backlogWithoutSwitch.append(rel) }
        }
    }
    expectEqual(backlogWithoutSwitch, [], "积压提示: 传积压的地方都一起传提交开关")
    // Last.fm 待重发积压:页头胶囊、底栏同 ListenBrainz 那支变橙,判据同侧栏提示,Scrobble 关着不报。
    let linkingTab = app("lyrimuse/AccountLinkingTab.swift")
    expectEqual(sourceHas(sourceBody("func destinationStatus(for destination: AccountDestination", in: linkingTab),
                          "if lastfmScrobbling, lastfmBacklog > 0 {\nreturn .warning(String(format: L10n.plural(\"Scrobble 发送失败，%@ 首待重发\", count: lastfmBacklog), \"\\(lastfmBacklog)\"))")
                && sourceCount(linkingTab, "lastfmBacklog: mirrorStatus.scrobbleBacklog, lastfmScrobbling: features.lastfmMirrorScrobble") == 2
                && sourceCount(panel, "lastfmBacklog: LastfmMirrorStatusWatcher.shared.scrobbleBacklog, lastfmScrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble") == 2
                && sourceHas(panelSettings, "lastfmBacklog: LastfmMirrorStatusWatcher.shared.scrobbleBacklog, lastfmScrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble"), true,
                "积压提示 Last.fm: 页头、侧栏行、菜单栏底栏都按同一份积压判,同 ListenBrainz")
    var lastfmBacklogWithoutSwitch: [String] = []
    if let walker = FileManager.default.enumerator(atPath: sources.appendingPathComponent("lyrimuse").path) {
        for case let rel as String in walker where rel.hasSuffix(".swift") {
            let text = app("lyrimuse/" + rel)
            guard sourceBytes(text, contain: "lastfmBacklog:") else { continue }
            if count(text, "lastfmBacklog:") != count(text, "lastfmScrobbling:") { lastfmBacklogWithoutSwitch.append(rel) }
        }
    }
    expectEqual(lastfmBacklogWithoutSwitch, [], "积压提示 Last.fm: 传积压的地方都一起传 Scrobble 开关")

    // ---- 提交规则:暂停开关、短曲目、提交时机、写法(12 章决策 133) ----
    let lbKeys: [(swift: String, json: String)] = [("listenBrainzSubmit", "listenbrainz_submit"),
                                                   ("listenBrainzShortTracks", "listenbrainz_short_tracks"),
                                                   ("listenBrainzScrobblePoint", "listenbrainz_scrobble_point"),
                                                   ("listenBrainzWriteMode", "listenbrainz_write_mode"),
                                                   ("listenBrainzMatchArtist", "listenbrainz_match_artist"),
                                                   ("listenBrainzMatchTrack", "listenbrainz_match_track"),
                                                   ("listenBrainzMatchFirstArtistOnly", "listenbrainz_match_first_artist_only")]
    for key in lbKeys {
        expectEqual(store.contains("case \(key.swift) = \"\(key.json)\"") && features.contains("json:\"\(key.json),omitempty\"")
                    && count(store, key.swift) >= 5, true,
                    "提交规则: \(key.json) 文件字段 / 键名 / 发布属性 / 快照写 / 读盘都接上,引擎认同一个键")
    }
    expectEqual([sourceHas(store, "listenBrainzSubmit = f.listenBrainzSubmit ?? true"),
                 sourceHas(store, "listenBrainzShortTracks = f.listenBrainzShortTracks ?? false"),
                 sourceHas(store, "listenBrainzScrobblePoint = f.listenBrainzScrobblePoint.flatMap(LastfmScrobblePoint.init(rawValue:)) ?? .half"),
                 sourceHas(store, "listenBrainzWriteMode = f.listenBrainzWriteMode.flatMap(LastfmMatchMode.init(rawValue:)) ?? .smart"),
                 sourceHas(store, "@Published public var listenBrainzSubmit = true"),
                 sourceHas(store, "@Published public var listenBrainzWriteMode: LastfmMatchMode = .smart")],
                [true, true, true, true, true, true],
                "提交规则: 缺键时照常提交、短曲目关、官方时机、写法智能,跟引擎缺键的默认一致")
    let writeMode = engine("lbwritemode.go")
    expectEqual(sourceHas(sourceBody("public enum LastfmMatchMode: String, CaseIterable, Identifiable, Codable {", in: store), "case smart, custom, raw")
                && sourceHas(sourceBody("public enum LastfmTrackRule: String, CaseIterable, Identifiable, Codable {", in: store), "case catalog, raw")
                && sourceHas(sourceBody("public enum LastfmArtistRule: String, CaseIterable, Identifiable, Codable {", in: store), "case catalog, firstOnly, raw")
                && features.contains("lastfmMatchSmart = \"smart\"") && features.contains("lastfmMatchCustom = \"custom\"")
                && features.contains("lastfmMatchRaw = \"raw\"") && writeMode.contains("const lbWriteLegacyMatch = \"match\"")
                && sourceHas(features, "ListenBrainzPaused:           !boolOr(f.ListenBrainzSubmit, true),"), true,
                "提交规则: 匹配模式跟 Last.fm 同一组三档(智能 / 自定义 / 原始)、存盘值跟引擎常量逐字相同,开关缺键 = 照常提交")
    let lbLoad = sourceBody("public func load() {", in: store)
    expectEqual(sourceHas(lbLoad, "if f.listenBrainzWriteMode == \"match\" {\nlistenBrainzWriteMode = .custom\nlistenBrainzMatchArtist = true\nlistenBrainzMatchTrack = true\nlistenBrainzMatchFirstArtistOnly = false")
                && sourceHas(features, "if f.ListenBrainzWriteMode == lbWriteLegacyMatch {\nreturn lastfmMatchSettings{Mode: lastfmMatchCustom, Artist: true, Track: true}"), true,
                "匹配模式迁移: 旧值「匹配条目」读成自定义、歌名歌手都匹配条目,App 写回前引擎也这样读(12 章决策 165)")
    expectEqual(sourceHas(sourceBody("public var effectiveListenBrainzMatchArtist: Bool {", in: store), "case .smart: return true\ncase .custom: return listenBrainzMatchArtist\ncase .raw: return false")
                && sourceHas(sourceBody("public var effectiveListenBrainzMatchTrack: Bool {", in: store), "case .smart: return true\ncase .custom: return listenBrainzMatchTrack\ncase .raw: return false")
                && sourceHas(store, "listenBrainzMatchArtist: effectiveListenBrainzMatchArtist,"), true,
                "匹配模式: 三个子键落盘按档位算出的有效值,同 Last.fm(智能恒为匹配条目)")
    let fields = sourceBody("private var listenBrainzFields: some View {", in: tab)
    let rules = sourceBody("private var listenBrainzRulesCard: some View {", in: tab)
    let backfillRow = sourceBody("private func listenBrainzPendingControls(", in: tab)
    expectEqual(sourceHas(headerControls, "case .listenBrainz: if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen {")
                && sourceHas(sourceBody("private var accountHeaderSubmitToggle: some View", in: tab),
                             "case .listenBrainz: if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen { listenBrainzSubmitToggle }")
                && !sourceHas(headerControls, "listenBrainzSubmitToggle")
                && sourceHas(sourceBody("private var listenBrainzSubmitToggle: some View {", in: tab),
                             "set: { features.listenBrainzSubmit = $0; Task { await features.save() } }"), true,
                "提交规则: 「提交收听到 ListenBrainz」在页头第一排「断开…」后面、连着账号才出现,拨了就存")
    let submitNote = sourceBody("private var listenBrainzSubmitNote: String? {", in: tab)
    expectEqual(sourceHas(submitNote, #"!features.listenBrainzSubmit ? L10n.t("收听仅记录在本机，可随时补交") : lbStatus.info != nil ? L10n.t("已暂停：Token 已失效，更换 Token 后自动补发") : nil"#)
                && sourceCount(tab, "已暂停：Token 已失效，更换 Token 后自动补发") == 1
                && sourceHas(headerControls, "notes: [listenBrainzSubmitNote, listenBrainzBackfillNote(shown)].compactMap { $0 })"), true,
                "提交开关: 开着而引擎报 Token 被拒时开关下面写已暂停和原因(同 Last.fm),关着时写只记本机、可随时补交")
    expectEqual(sourceHas(sourceBody("private var lastfmScrobbleNote: String? {", in: tab),
                          #"if !features.lastfmMirrorScrobble { return L10n.t("收听仅记录在本机，可随时补交") }"#)
                && sourceCount(tab, #"L10n.t("收听仅记录在本机，可随时补交")"#) == 2, true,
                "提交开关: 两页开关关着时写同一句(Last.fm「Scrobble 到 Last.fm」、ListenBrainz「提交收听到 ListenBrainz」,12 章决策 158)")
    let page = sourceBody("private var listenBrainzPage: some View {", in: tab)
    let suggestions = sourceBody("private var listenBrainzSuggestionsGroup: some View {", in: tab)
    expectEqual(sourceHas(page, "if listenBrainzFieldOpen { listenBrainzFields } listenBrainzSuggestionsGroup if config.isListenBrainzReadable")
                && sourceHas(suggestions, "let hints = listenBrainzSavedToken.isEmpty && webImport.debugPreview == nil ? [] : lbServices.hints")
                && sourceHas(suggestions, "accountSuggestionsGroup {") && sourceHas(suggestions, "ListenBrainzServicesHintRow(hint: hint)")
                && !sourceHas(rules, "ListenBrainzServicesHintRow") && sourceHas(page, "lbServices.refreshIfStale()"), true,
                "建议: 音乐服务连接的提示在页头下面的「建议」分组(同 Last.fm 页),四段都看得到,规则卡里不再放")
    let cardToken = sourceBody("private var listenBrainzCardTokenState: ListenBrainzTokenState {", in: tab)
    expectEqual(sourceHas(fields, "listenBrainzTokenStatus(listenBrainzCardTokenState)")
                && sourceHas(cardToken, "let state = listenBrainzDraftState")
                && sourceHas(cardToken, "case .checking, .invalid: if listenBrainzSavedToken.isEmpty { return .empty }"), true,
                "Token 状态: 页头胶囊已报的正在验证 / 无效卡里不再写一遍,改着已存 Token 时草稿的结论仍写在卡里")
    expectEqual(sourceHas(rules, "if features.listenBrainzSubmit {\nlistenBrainzSubmitRules\n} else {")
                && sourceHas(backfillRow, ".disabled(lbBackfill.busy || lbBackfill.debugPreview != nil)")
                && !sourceHas(backfillRow, "listenBrainzSubmit")
                && !sourceHas(sourceBody("func runLBBackfill(", in: engine("lbbackfill.go")), "lbSubmitPaused()"), true,
                "提交规则: 关着时规则四行换成提示;「补交」照样能点、引擎补交也不看开关(同 Last.fm 待补清单,12 章决策 158)")
    expectEqual(sourceHas(backfillRow, #"ListenBrainzBackfillListView(service: lbBackfill, summary: n > 0 && !shown.running ? listenBrainzBackfillSubtitle(shown) : nil)"#)
                && sourceHas(sourceBody("private struct ListenBrainzBackfillListView: View {", in: tab), "PendingListenPopover(summary: summary) {")
                && sourceHas(sourceBody("private struct PendingListenPopover<Content: View>: View {", in: tab), "if let summary {"), true,
                "待补交: 胶囊上只写次数,带日期范围的那句在浮层标题下面")
    let lastfmPendingRow = sourceBody("private var lastfmPendingControls: some View", in: tab)
    expectEqual(sourceHas(lastfmPendingRow, "LastfmBackfillListView(service: backfill, summary: !items.isEmpty && !shown.running ? lastfmPendingSummary(items) : nil)")
                && sourceHas(sourceBody("private struct LastfmBackfillListView: View {", in: tab), "PendingListenPopover(summary: summary) {")
                && sourceHas(sourceBody("private func lastfmPendingSummary(", in: tab),
                             "Self.pendingSummaryText(count: items.count, oldest: times.min() ?? 0, newest: times.max() ?? 0)")
                && sourceHas(sourceBody("private func listenBrainzBackfillSubtitle(", in: tab), "return Self.pendingSummaryText(count: n,")
                && sourceHas(sourceBody("static func pendingSummaryText(", in: tab), #"L10n.plural("%1$@ 次收听待补交（%2$@ 至 %3$@）", count: count)"#)
                && sourceHas(lastfmPendingRow, "if !items.isEmpty, !shown.running { Button(L10n.t(\"补交\")) { backfill.runBackfill() }"), true,
                "待补交(Last.fm): 浮层标题下同 ListenBrainz 写次数和日期范围(清单里最早到最晚),补交中藏起「补交」(12 章决策 182)")
    expectEqual(sourceHas(lastfmPendingRow, #".hoverNote(backfill.listPresented ? nil : L10n.t("本机记录未提交到 Last.fm 的收听；Last.fm 仅接受两周内的收听记录"))"#)
                && sourceHas(backfillRow, ".hoverNote(lbBackfill.listPresented ? nil : L10n.t(")
                && !sourceHas(lastfmPendingRow, ".help(") && !sourceHas(backfillRow, ".help("), true,
                "待补交胶囊: 两页都挂自绘悬停说明(debug/hover-note 弹得出),清单浮层开着时不弹")
    let backfillList = sourceBody("private struct ListenBrainzBackfillListView: View {", in: tab)
    let pendingRowForDelete = sourceBody("private struct PendingListenRow: View {", in: tab)
    let backfillListRow = sourceBody("private struct ListenBrainzBackfillListRow: View {", in: tab)
    expectEqual(sourceHas(backfillRow, #"Button { lbBackfill.listPresented = true } label: {"#)
                && sourceHas(backfillRow, ".popover(isPresented: $lbBackfill.listPresented, arrowEdge: .bottom) {")
                && sourceHas(sourceBody("func loadList() {", in: backfill), "let out = await Self.run(dryRun: true, list: true, server: nil)")
                && sourceHas(backfill, #"if dryRun, list { args.append("-list") }"#)
                && sourceHas(backfillListRow, "AccountLinkingTab.listenTimeText(item.uts)"), true,
                "补交: 待补交胶囊的浮层空跑加 -list 读清单,列出时刻、歌手、歌名、专辑")
    // 每行第二行两页同一种写法「歌手 · 专辑」(专辑会随收听交上去),不写播放器。
    let artistAlbum = #"Text([item.artist, item.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))"#
    expectEqual(sourceHas(backfillListRow, artistAlbum) && sourceHas(pendingRowForDelete, artistAlbum)
                && !backfillListRow.contains("playerDisplayName") && !backfillListRow.contains("item.player"), true,
                "待补清单: ListenBrainz 每行第二行同 Last.fm 写「歌手 · 专辑」,不写播放器")
    // 清单抽成一份,页头浮层和没连账号时「账号信息」卡里共用;卡里那份条数变了且对不上才重读 -list。
    let pendingList = sourceBody("private struct ListenBrainzPendingList: View {", in: tab)
    let localRow = sourceBody("private var listenBrainzLocalListensRow: some View", in: tab)
    expectEqual(sourceHas(backfillList, "ListenBrainzPendingList(service: service, maxHeight: 320)")
                && sourceHas(pendingList, "ListenBrainzBackfillListRow(item: item, busy: service.busy) { service.deleteListen(uts: item.uts) }")
                && sourceHas(pendingList, ".frame(maxHeight: maxHeight)")
                && sourceHas(localRow, ".task(id: n) { if lbBackfill.listedItems?.count != n { lbBackfill.loadList() } }")
                && sourceHas(localRow, "if let note = listenBrainzBackfillNote(shown) {")
                && sourceHas(sourceBody("private var listenBrainzPage: some View", in: tab), "lbBackfill.refreshIfLogChanged()\n }"), true,
                "没连账号的本机记录: 清单跟页头浮层同一份,页面出现就空跑数(不要 Token),条数变了重读清单")
    // 页面开着时盯收听日志:两页都 5 秒一拍、只比修改时刻,正忙时不数也不记下这次的时刻(下一拍再看)。
    let refreshIf = sourceBody("func refreshIfLogChanged() {", in: backfill)
    let busyAt = refreshIf.range(of: "guard !busy else { return }"), statAt = refreshIf.range(of: "ScrobbleBackfillService.listenLogModifiedAt()")
    expectEqual(busyAt != nil && statAt != nil && busyAt!.lowerBound < statAt!.lowerBound
                && sourceHas(refreshIf, "guard pending == nil || modified != countedLogAt else { return }")
                && sourceHas(tab, "try? await Task.sleep(for: .seconds(5))\n guard !Task.isCancelled else { break }\n let now = ScrobbleBackfillService.listenLogModifiedAt()\n guard now != listenLogSeen, !backfill.busy else { continue }"), true,
                "待补次数跟新: ListenBrainz 同 Last.fm 每 5 秒看收听日志的修改时刻,变了才重数,补交进行中不数")
    let lastfmBackfill = app("lyrimuse/Settings/ScrobbleBackfillService.swift")
    let dismissCLI = engine("dismisslistencli.go")
    expectEqual(sourceHas(sourceBody("private struct ListenBrainzPendingList: View {", in: tab),
                          "ListenBrainzBackfillListRow(item: item, busy: service.busy) { service.deleteListen(uts: item.uts) }")
                && sourceHas(backfillListRow, #"PendingListenDeleteButton(rowHovered: isHovered, busy: busy, help: L10n.t("不再补交到 ListenBrainz"), action: onDelete)"#)
                && sourceHas(pendingRowForDelete, #"PendingListenDeleteButton(rowHovered: isHovered, busy: busy, help: L10n.t("不再补交到 Last.fm"), action: onDelete)"#)
                && [backfillListRow, pendingRowForDelete].allSatisfy { sourceHas($0, ".pendingListenDeleteMenu(busy: busy, action: onDelete)") }
                && sourceHas(sourceBody("func deleteListen(uts: Int64) {", in: backfill), #"await ScrobbleBackfillService.runDismiss(service: "listenbrainz", uts: uts)"#)
                && sourceHas(sourceBody("func deleteListen(uts: Int64) {", in: lastfmBackfill), #"await Self.runDismiss(service: "lastfm", uts: uts)"#)
                && sourceHas(lastfmBackfill, #"path, ["dismiss-listen", "-service", service, "-uts", String(uts)], timeout: 15,"#)
                && sourceHas(dismissCLI, #"dismissServiceLastfm       = "lastfm""#) && sourceHas(dismissCLI, #"dismissServiceListenBrainz = "listenbrainz""#)
                && !lastfmBackfill.contains("\"delete-listen\""), true,
                "待补删除: 两页每行悬停出删除、右键「删除」,各自只从这一边的待补里拿掉(引擎 dismiss-listen -service 两个值两边一致,App 不再整条删)")
    let pendingCovers = app("lyrimuse/Settings/PendingListenCovers.swift")
    let pendingRow = sourceBody("private struct PendingListenRow: View {", in: tab)
    let pendingPanel = app("lyrimuse/UI/RecentListensPanel.swift").components(separatedBy: "struct PendingListensPanel: View {").dropFirst().joined()
    let coverTask = ".task(id: PendingListenCovers.key(artist: item.artist, title: item.title)) {"
    expectEqual([backfillListRow, pendingRow, pendingPanel].allSatisfy {
                    sourceHas($0, "url(artist: item.artist, title: item.title, album: item.album)") && sourceHas($0, coverTask)
                        && !$0.contains("EnrichCacheReader.coverURL(")
                }, true, "待补清单封面: LB 补交浮层、Last.fm 待补、播放记录待补三处都走 PendingListenCovers,行出现才查")
    let request = sourceBody("func request(artist: String, title: String, album: String?) async {", in: pendingCovers)
    expectEqual(sourceHas(request, "unavailable.shouldAsk(key, now: Date()), !inFlight.contains(key) else { return }")
                && sourceHas(request, "try await Task.sleep(for: Self.settle)")
                && sourceHas(request, "while inFlight.count >= Self.maxConcurrent")
                && sourceHas(request, "await MusicCatalogSearch.resolveArtwork(")
                && sourceHas(request, "case .noMatch:\nunavailable.mark(key, at: Date())"), true,
                "待补清单封面: 补查先过退避账本、停留一会儿再查、同时最多两个,目录挑不出才记退避(超时不记)")
    let submitRules = sourceBody("private var listenBrainzSubmitRules: some View {", in: tab)
    expectEqual(["get: { features.listenBrainzWriteMode }", "get: { features.listenBrainzScrobblePoint }",
                 "get: { features.listenBrainzShortTracks }", "excluded: features.listenBrainzExcludedBundles",
                 "get: { features.listenBrainzTrackRule }", "get: { features.listenBrainzArtistRule }"].allSatisfy { submitRules.contains($0) }
                && count(submitRules, "Task { await features.save() }") == 5 && !submitRules.contains("lastfmMatch")
                && !submitRules.contains("lastfmTrackRule") && !submitRules.contains("lastfmArtistRule"), true,
                "提交规则: 匹配模式(连自定义的歌名、歌手)、时机、短曲目写 ListenBrainz 自己的键,不碰 Last.fm 那份")
    let lastfmRules = sourceBody("private var lastfmScrobbleSettingsCard: some View", in: tab)
    expectEqual(sourceHas(submitRules, "options: LastfmMatchMode.allCases,") && sourceHas(lastfmRules, "options: LastfmMatchMode.allCases,")
                && sourceHas(submitRules, "if features.listenBrainzWriteMode == .custom {\nSettingsSubRow(\ntitle: L10n.t(\"歌名\"),")
                && sourceHas(submitRules, "options: LastfmTrackRule.allCases,") && sourceHas(submitRules, "options: LastfmArtistRule.allCases,")
                , true, "匹配模式: ListenBrainz 页跟 Last.fm 页同三档,选自定义才展开歌名、歌手两行(12 章决策 165)")
    // 规则页每一行的说明只写选中的那一档、换档跟着换,两页取自同一组枚举,不再挂问号。
    expectEqual(["listenBrainzWriteMode", "listenBrainzTrackRule", "listenBrainzArtistRule", "listenBrainzScrobblePoint"]
                    .filter { !submitRules.contains("subtitle: features.\($0).explanation") }
                + ["lastfmMatchMode", "lastfmTrackRule", "lastfmArtistRule", "lastfmScrobblePoint"]
                    .filter { !lastfmRules.contains("subtitle: features.\($0).explanation") }, [],
                "规则说明: 四行的说明跟着选中的那一档换")
    expectEqual([submitRules, lastfmRules].map { $0.contains("help: ") }, [false, false], "规则说明: 规则行不挂问号")
    expectEqual([submitRules, lastfmRules].map { sourceCount($0, "subtitle: L10n.t(\"开启后播放过半即记录\")") }, [1, 1],
                "规则说明: 短曲目那一行两页同一句")
    expectEqual(sourceHas(sourceBody("private func lastfmPendingPillText(count: Int, shown:", in: tab),
                          "L10n.plural(\"%@ 次收听待补交\", count: count), count.formatted())")
                && sourceHas(sourceBody("private func localListensPill(count: Int, expanded: Binding<Bool>) -> some View", in: tab),
                             "L10n.plural(\"本机已记录 %@ 次收听\", count: count), count.formatted())")
                && !tab.contains("首待补交") && !tab.contains("本机已记录 %@ 首"), true,
                "待补交胶囊: Last.fm 页跟 ListenBrainz 一样按收听次数写「N 次收听待补交」,数的是收听不是歌")
    let suggestionLayout = sourceBody("struct LastfmSuggestionRowLayout<Actions: View>: View {", in: app("lyrimuse/Settings/LastfmAccountSuggestions.swift"))
    expectEqual(sourceHas(suggestionLayout, "ViewThatFits(in: .horizontal) {")
                && sourceHas(suggestionLayout, ".frame(minWidth: 0, idealWidth: Self.detailMinWidth, alignment: .leading)")
                && sourceHas(suggestionLayout, "buttons\n.padding(.top, 6)"), true,
                "建议行: 按钮跟标题、说明排不下一行时挪到说明下面,说明不被挤成一词一行(12 章决策 165)")

    let onboarding = app("lyrimuse/OnboardingView.swift")
    let tiles = sourceBody("private var scrobbleTiles: some View {", in: onboarding)
    expectEqual(sourceHas(tiles, "destination: .lastfm") && sourceHas(tiles, "destination: .listenBrainz")
                && sourceHas(tiles, "config.isListenBrainzReadable"), true, "首启引导: 收听记录那一格有 Last.fm 和 ListenBrainz 两张小卡")

    // 界面状态键随「备份与迁移」导出(同 Last.fm 页的 np: 键),旧 settings: 键启动时搬过来。
    expectEqual(SettingsSearchCatalog.listenBrainzSectionKey.hasPrefix("np:"), true, "导出: ListenBrainz 页分段键用 np:")
    let chartKeys = app("lyrimuse/LastfmStatsSection.swift")
    let footprintKeys = app("lyrimuse/ListeningFootprintView.swift")
    let lbSection = app("lyrimuse/ListenBrainzStatsSection.swift")
    expectEqual(sourceHas(chartKeys, #"static let listenBrainz = ListeningChartCardKeys(collapsed: "np:listenBrainzChartCollapsed", kind: "np:listenBrainzChartKind", period: "np:listenBrainzChartPeriod", rows: "np:listenBrainzChartRows")"#)
                && sourceHas(footprintKeys, #"static let listenBrainz = ListeningFootprintKeys(span: "np:listenBrainzHoursSpan", detail: "np:listenBrainzFootprintDetail")"#)
                && !sourceHas(lbSection, #"@AppStorage("settings:"#), true,
                "导出: ListenBrainz 页榜单、足迹、最近记录的界面状态都用 np:")
    let portability = app("lyrimuse/Settings/ConfigPortability.swift")
    let renamed = sourceBody("static let renamedDefaultsKeys: [String: String] = [", in: portability)
    expectEqual(["settings:listenBrainzSection", "settings:listenBrainzChartCollapsed", "settings:listenBrainzChartKind",
                 "settings:listenBrainzChartPeriod", "settings:listenBrainzChartRows", "settings:listenBrainzHoursSpan",
                 "settings:listenBrainzFootprintDetail"].allSatisfy { renamed.contains("\"\($0)\":") }, true,
                "导出: 七个旧键都登记了改名")
    let migrate = sourceBody("static func migrateRenamedDefaults(", in: portability)
    expectEqual(sourceHas(migrate, "if defaults.object(forKey: new) == nil { defaults.set(value, forKey: new) }\ndefaults.removeObject(forKey: old)")
                && sourceHas(app("lyrimuse/Settings/AppSettings.swift"),
                             "if defaults === UserDefaults.standard { ConfigPortability.migrateRenamedDefaults() }\nif defaults === UserDefaults.standard { ConfigPortability.pruneObsoleteDefaults() }"), true,
                "导出: 启动时旧值搬到新键(新键有值不覆盖)、删旧键")
}
