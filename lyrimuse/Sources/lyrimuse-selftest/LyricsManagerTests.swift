import LyrimuseCore
import Foundation

// 歌词管理:侧栏筛选与搜索 / 逐句编辑 / 写回合并 / 备份归档 / 重匹配 / 锁定 / 排序。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias A = LyricsBackupArchive
private typealias B = CanonicalArtistBorrow
private typealias F = LyricsFullScan
private typealias FS = LyricsFullScan
private typealias G = LyricsCandidateGroups
private typealias L = LyricsSourceLink
private typealias O = LyricsOffsetInput
private typealias P = EnrichSourcePresence
private typealias Q = LyricsManagerSearch
private typealias R = EnrichCacheReader
private typealias T = EnrichLookupTime
private typealias W = LyricsManagerSidebarWidth
private typealias X = LyricsEditConflict

@MainActor
func runLyricsManagerTests() {
    checkLyricsManagerAudit()
    checkLyricsEditUndo()
    // ---- 预览逐字染色那一层只在它那句是当前句、或刚换走还在淡出时画(见 11 章决策 199) ----
    do {
        let grace = KaraokeLayerLease.fadeOutGrace
        var lease = KaraokeLayerLease()
        expectEqual(lease.allowsDrawing(3, now: 0), true, "逐字染色归属: 还没标过当前句时照画")
        lease.note(3, now: 10)
        expectEqual([lease.allowsDrawing(3, now: 10), lease.allowsDrawing(3, now: 500)], [true, true],
                    "逐字染色归属: 当前句那一层一直画(间奏里停在上一句也画)")
        lease.note(4, now: 20)
        expectEqual([lease.allowsDrawing(3, now: 20 + grace / 2), lease.allowsDrawing(4, now: 20 + grace / 2)], [true, true],
                    "逐字染色归属: 刚换走的那一层在淡出时间里还画")
        expectEqual([lease.allowsDrawing(3, now: 20 + grace), lease.allowsDrawing(4, now: 20 + grace)], [false, true],
                    "逐字染色归属: 淡出时间过了,换走的那一层不画、只剩当前句")
        lease.note(4, now: 40)
        expectEqual(lease.allowsDrawing(3, now: 40), false, "逐字染色归属: 同一句再标不算换句,旧的那一层不会重新画出来")
        lease.note(5, now: 50)
        lease.note(6, now: 50 + grace / 4)
        expectEqual([lease.allowsDrawing(4, now: 50 + grace * 0.9), lease.allowsDrawing(5, now: 50 + grace * 0.9),
                     lease.allowsDrawing(4, now: 50 + grace * 1.3), lease.allowsDrawing(6, now: 50 + grace * 1.3)],
                    [true, true, false, true],
                    "逐字染色归属: 连着换几句时按最后一次换句算淡出,之后只剩当前句")
        lease.note(nil, now: 60)
        expectEqual([lease.current == nil, lease.allowsDrawing(6, now: 60 + grace)], [true, false],
                    "逐字染色归属: 当前句没了(暂停在句间、换歌)也按淡出收掉")
        expectEqual(grace > 0.35, true, "逐字染色归属: 淡出余量盖得住预览换句过渡(0.35 秒)")
    }
    // ---- 「搜索歌词…」、占位行按正在放的那首取时长:挑录音变体那份,不读进度条的在放时长(见 11 章决策 198) ----
    do {
        R.notePlayingDuration(artist: "Artist A", title: "Song A", album: "Album A", secs: 353)
        expectEqual(R.playingLookupDurationSecs(artist: "Artist A", title: "Song A", album: "Album A"), 353,
                    "搜索时长: 正在放的那首取 notePlayingDuration 记下的那份")
        expectEqual(R.playingLookupDurationSecs(artist: "artist a", title: "SONG A", album: "album a"), 353,
                    "搜索时长: 宽松 key 相同也认(跟挑时长变体同一套比法)")
        expectEqual(R.playingLookupDurationSecs(artist: "Artist B", title: "Song B", album: "Album A"), nil,
                    "搜索时长: 不是正在放的那首没有")
        expectEqual(R.playingLookupDurationSecs(artist: "Artist A", title: "", album: "Album A"), nil, "搜索时长: 空歌名没有")
        R.notePlayingDuration(artist: "Artist A", title: "Song A", album: "Album A", secs: nil)
        expectEqual(R.playingLookupDurationSecs(artist: "Artist A", title: "Song A", album: "Album A"), nil,
                    "搜索时长: 电台 / MV / 没报时长时没有(各源按时长未知比)")
        expectEqual([R.searchDuration(resolved: 353, stored: 365.792, playing: 365.792),
                     R.searchDuration(resolved: nil, stored: 353, playing: 365.792),
                     R.searchDuration(resolved: 0, stored: 353, playing: 365.792),
                     R.searchDuration(resolved: nil, stored: nil, playing: 365.792),
                     R.searchDuration(resolved: nil, stored: 0, playing: nil)],
                    [353, 353, 353, 365.792, 0],
                    "搜索时长: 条目的 resolved_duration_secs → duration_secs → 挑录音变体那份 → 0,不是正数的跳过")
        expectEqual([R.searchDuration(resolved: 240, stored: 240, playing: 353),
                     R.searchDuration(resolved: nil, stored: 240, playing: 353),
                     R.searchDuration(resolved: 240, stored: 240, playing: nil)],
                    [353, 353, 240],
                    "搜索时长: 条目时长差过 12%(时长变体位还空着、取到的是另一份录音的基条目)时用正在放的那份")
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".swift") }.sorted()
        let readers = files.filter { name in
            let text = (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
            return sourceBytes(text, contain: "currentDurationMs")
        }
        expectEqual(files.count > 5 ? readers : ["只读到 \(files.count) 个文件"], [],
                    "搜索时长: 歌词管理 / 搜索歌词各文件不读 currentDurationMs(在放那一版的时长,空间音频版跟目录差十几秒)")
        let read = { (name: String) in (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        expectEqual(sourceHas(sourceBody("private func loadContext(", in: read("LyricsQuickSearchWindow.swift")),
                              "let durationSecs = EnrichCacheReader.nowPlayingSearchDurationSecs(key: key, artist: artist, title: title, album: album)")
                    && sourceHas(sourceBody("private func refreshPlaceholder(", in: read("LyricsManagerView.swift")),
                                 "durationSecs: EnrichCacheReader.nowPlayingSearchDurationSecs("), true,
                    "搜索时长: 「搜索歌词…」跟随播放、歌词管理占位行都取 nowPlayingSearchDurationSecs")
    }
    // ---- 歌词来源处的链接:只有 `LyricsSourceLink.pageHosts` 里的源存了它自己的 https 页面才有(见 09 章决策 386、388) ----
    do {
        expectEqual(L.url(source: "megalobiz", stored: "https://megalobiz.com/lrc/323234/mode-de-vie")?.absoluteString,
                    "https://megalobiz.com/lrc/323234/mode-de-vie", "来源链接: Megalobiz 存了歌词页就是链接")
        expectEqual(L.url(source: "megalobiz", stored: "https://megalobiz.com:443/lrc/1/x")?.absoluteString,
                    "https://megalobiz.com:443/lrc/1/x", "来源链接: 写明默认端口也认")
        expectEqual(L.url(source: "megalobiz", stored: " https://www.megalobiz.com/lrc/1/x\n")?.absoluteString,
                    "https://www.megalobiz.com/lrc/1/x", "来源链接: 去掉首尾空白,www 也认")
        for (source, stored, why) in [("megalobiz", nil, "没存地址"), ("megalobiz", "", "空地址"),
                                      ("megalobiz", "http://megalobiz.com/lrc/1/x", "不是 https"),
                                      ("megalobiz", "https://megalobiz.com.evil.example/lrc/1", "别的主机"),
                                      ("megalobiz", "https://user@megalobiz.com/lrc/1", "带用户名"),
                                      ("megalobiz", "https://megalobiz.com:8443/lrc/1", "别的端口"),
                                      ("lrclib", "https://megalobiz.com/lrc/1/x", "别的源不加链接"),
                                      ("", "https://megalobiz.com/lrc/1/x", "没来源")] as [(String, String?, String)] {
            expectEqual(L.url(source: source, stored: stored) == nil, true, "来源链接: \(why)不做链接")
        }
        expectEqual(L.url(source: nil, stored: "https://megalobiz.com/lrc/1/x") == nil, true, "来源链接: 来源为 nil 不做链接")
        let amllFile = "https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/1824020871.ttml"
        expectEqual(L.url(source: "amll", stored: amllFile)?.absoluteString, amllFile, "来源链接: AMLL 链回仓库里那份 TTML")
        expectEqual(L.url(source: "amll", stored: "https://github.com/amll-dev/amll-ttml-db")?.absoluteString,
                    "https://github.com/amll-dev/amll-ttml-db", "来源链接: AMLL 仓库主页也认")
        for (stored, why) in [("https://github.com/someone/else/blob/main/x.ttml", "github.com 上别的仓库"),
                              ("https://github.com/amll-dev/amll-ttml-db-fork/blob/main/x.ttml", "名字带前缀的别的仓库"),
                              ("https://github.com/amll-dev/applemusic-like-lyrics", "同组织别的仓库"),
                              ("https://github.com/amll-dev", "只到组织"),
                              ("https://github.com/amll-dev/amll-ttml-db/", "结尾斜杠"),
                              ("https://github.com/amll-dev/amll-ttml-db/../../evil/x", "点段"),
                              ("https://github.com/amll-dev/amll-ttml-db/%2e%2e/%2e%2e/evil", "编码过的点段"),
                              ("https://github.com/amll-dev/amll-ttml-db//blob", "空段"),
                              ("https://github.com/amll-dev/amll-ttml-db?tab=readme", "带查询串"),
                              ("https://github.com/amll-dev/amll-ttml-db#readme", "带片段"),
                              ("http://github.com/amll-dev/amll-ttml-db", "不是 https"),
                              ("https://github.com:8443/amll-dev/amll-ttml-db", "别的端口"),
                              ("https://user@github.com/amll-dev/amll-ttml-db", "带用户名"),
                              ("https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/x", "别的主机")] {
            expectEqual(L.url(source: "amll", stored: stored) == nil, true, "来源链接: AMLL \(why)不做链接")
        }
        expectEqual(L.url(source: "megalobiz", stored: amllFile) == nil && L.url(source: "lrclib", stored: amllFile) == nil, true,
                    "来源链接: AMLL 仓库的地址只给 AMLL 用")

        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String { (try? String(contentsOf: src.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let window = read("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(window, "infoLyricsSourceLink = sourceInfo?.lyricsSourceLink")
                    && sourceHas(window, "rows.append(.init(label: L10n.t(\"来源\"), value: sourceDisplayName(source), link: infoLyricsSourceLink.map { link in .init(url: link, help: LyricsSourceLinkOpener.help(source: source))")
                    && sourceHas(window, "LyricsSourceLinkOpener.open(link)"), true,
                    "来源链接: 歌词窗口简介的「来源」行有链接时写成「平台名 ↗」,点了经 LyricsSourceLinkOpener 打开")
        let web = read("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        expectEqual(sourceHas(web, "rows.append(.init(label: L10n.t(\"来源\"), value: sourceDisplayName(source), link: infoDetails?.sourceLink))")
                    && sourceHas(web, "sourceInfo?.lyricsSource, sourceInfo?.lyricsSourceLink,"), true,
                    "来源链接: 网页歌词简介的「来源」行带上同一个链接")
        let manager = read("lyrimuse/LyricsManager/LyricsManagerView.swift")
        let tags = sourceBody("private func headerTags(", in: manager)
        expectEqual(sourceHas(tags, "if let link = LyricsSourceLink.url(source: summary.lyricsSource, stored: summary.lyricsSourceURL)")
                    && sourceHas(tags, "text: sourceDisplayName(summary.lyricsSource) + \" ↗\"")
                    && sourceHas(tags, ".help(LyricsSourceLinkOpener.help(source: summary.lyricsSource))")
                    && sourceHas(tags, "LyricsSourceLinkOpener.open(link)"), true,
                    "来源链接: 歌词管理详情的来源胶囊带「↗」、悬停说明、点了打开")
        let opener = read("lyrimuse/UI/LyricsSourceLinkOpener.swift")
        expectEqual(sourceHas(read("LyrimuseCore/Local/ExternalOpener.swift"), "if holding { held.append(url.absoluteString)")
                    && sourceHas(opener, "ExternalOpener.open(url)")
                    && sourceHas(opener, "String(format: L10n.t(\"在 %@ 上查看这首歌的歌词\"), source == \"ytmrs\" ? LyricsCredit.siteName : sourceDisplayName(source))"), true,
                    "来源链接: 用默认浏览器打开,debug/hold-opens 开着时只记下")
        let quick = read("lyrimuse/LyricsManager/LyricsQuickSearchWindow.swift")
        expectEqual(sourceHas(quick, "sourceURL: candidate.sourceURL, credit: candidate.credit, undoable: true"), true,
                    "来源链接: 采纳候选时把候选的歌词页交给引擎(条目的 lyrics_source_url)")
        let sheet = read("lyrimuse/LyricsManager/LyricsSearchSheet.swift")
        let badge = sourceBody("private func sourceBadge(", in: sheet)
        expectEqual(sourceHas(sheet, "sourceBadge(c.source, link: LyricsSourceLink.url(source: c.source, stored: c.sourceURL))")
                    && sourceHas(sheet, "sourceBadge(source, link: LyricsSourceLink.url(source: source, stored: c.sourceURL))")
                    && sourceHas(sheet, "stored.sourceURL = entry.lyricsSourceURL")
                    && sourceHas(badge, "sourceDisplayName(source) + (link == nil ? \"\" : \" ↗\")")
                    && sourceHas(badge, "LyricsSourceLinkOpener.open(link)")
                    && sourceHas(badge, ".help(LyricsSourceLinkOpener.help(source: source))"), true,
                    "来源链接: 搜索候选歌词面板(列表行、预览、当前使用那条)的来源标带「↗」、悬停说明、点了打开")
        let versions = read("lyrimuse/LyricsManager/SongVersionsSheet.swift")
        expectEqual(sourceHas(versions, "sourceLink: LyricsSourceLink.url(source: s.lyricsSource, stored: s.lyricsSourceURL)")
                    && sourceHas(versions, "currentLink: c.sourceLink, otherLink: v.sourceLink")
                    && sourceHas(sourceBody("private func compareValue(", in: versions), "LyricsSourceLinkOpener.open(link)"), true,
                    "来源链接: 歌词版本对照表的「歌词来源」格(这张表下面有逐行歌词对比)带链接")
    }
    // ---- 三选一放不下时换短档名;跟随播放、对照表头随界面语言刷新(见 11 章决策 184) ----
    do {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager")
        func read(_ name: String) -> String {
            (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let parts = read("LyricsManagerParts.swift")
        let picker = sourceBody("struct LyricsManagerModePicker: View {", in: parts)
        expectEqual(sourceHas(sourceBody("var body: some View {", in: picker),
                              "ViewThatFits(in: .horizontal) { segments(compact: false) segments(compact: true) }"),
                    true, "三选一短档名: 先放完整档名,放不下换短写法")
        let segments = sourceBody("private func segments(compact: Bool)", in: picker)
        expectEqual(sourceHas(segments, "Text(compact ? option.compactTitle : option.title)")
                    && sourceHas(segments, ".modifier(FullTitleHelp(title: compact && enabled ? option.title : nil))")
                    && sourceHas(segments, ".accessibilityLabel(option.title)"),
                    true, "三选一短档名: 短写法悬停和无障碍都给全称")
        let compact = sourceBody("var compactTitle: String {", in: parts)
        expectEqual(sourceHas(compact, #"L10n.t("原文")"#) && sourceHas(compact, #"L10n.t("+ 译文")"#)
                    && sourceHas(compact, #"L10n.t("+ 读音")"#), true, "三选一短档名: 原文 / + 译文 / + 读音")
        let view = read("LyricsManagerView.swift")
        let sheet = read("LyricsSearchSheet.swift")
        let rowSpot = sourceBody("private func controlsRow(", in: view)
        let sheetSpot = sourceBody("private func previewControls(", in: sheet)
        for (name, spot) in [("歌词管理控制行", rowSpot), ("搜索候选预览", sheetSpot)] {
            let flow = sourceBody("SettingsFlowRow(spacing:", in: spot)
            expectEqual(sourceHas(flow, "LyricsManagerModePicker(") && !sourceHas(spot, "HStack(spacing: 10) { LyricsManagerModePicker("),
                        true, "三选一短档名: \(name)把三选一放在 SettingsFlowRow 里(它按整行宽度问超宽项)")
        }
        expectEqual(sourceHas(rowSpot, "SettingsTrailingAccessoryRow(spacing: 28, lineSpacing: 10) { SettingsFlowRow(spacing: 10, centersRowItems: true) {")
                    && !sourceHas(rowSpot, "Spacer(minLength:"), true,
                    "三选一短档名: 控制行走 SettingsTrailingAccessoryRow,左边最宽那一样放不下时「编辑歌词」单占一行")
        for signature in ["struct LyricsManagerFollowButton: View {", "struct LyricsCompareHeader: View {",
                          "struct LyricsManagerModePicker: View {"] {
            expectEqual(sourceHas(sourceBody(signature, in: parts),
                                  "@ObservedObject private var languageSettings = AppLanguageObserver.shared"),
                        true, "界面语言刷新: \(signature) 自己取文案、输入不随语言变,要订阅 AppLanguageObserver")
        }
    }
    // ---- 窗口关掉时放下挂在窗上的面板 / 确认框 / 浮层(见 11 章决策 167) ----
    do {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let view = sourceBody("struct LyricsManagerView: View {", in: text)
        var names: [String] = []
        for pattern in [#"isPresented: \$(\w+)"#, #"\.sheet\(item: \$(\w+)"#] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in re.matches(in: view, range: NSRange(view.startIndex..., in: view)) {
                if let r = Range(m.range(at: 1), in: view) { names.append(String(view[r])) }
            }
        }
        let reset = sourceBody("private func dismissWindowPresentations()", in: view)
        let missing = names.filter { !sourceHas(reset, "\($0) = false") && !sourceHas(reset, "\($0) = nil") }
        expectEqual(names.count >= 15 && missing.isEmpty, true,
                    "关窗复位: 每个挂在歌词管理上的弹出状态都在 dismissWindowPresentations 里放下(漏了 \(missing))")
        expectEqual(sourceHas(reset, "decisionSlots = nil") && sourceHas(reset, "restoreSnapshotResult = nil")
                    && sourceHas(reset, "writeback.cancel()") && sourceHas(reset, "writeback.failure = nil"), true,
                    "关窗复位: 决策面板内容、恢复结果框、写入歌曲文件的确认 / 失败框一起放下")
        var closeHooks = 0
        var rest = view[...]
        while let r = rest.range(of: ".onDisappear {") {
            let body = sourceBody(".onDisappear {", in: rest[r.lowerBound...])
            if sourceHas(body, #"AuxiliaryWindowActivation.windowDidDisappear("lyrics-manager")"#),
               sourceHas(body, "dismissWindowPresentations()") { closeHooks += 1 }
            rest = rest[r.upperBound...]
        }
        expectEqual(closeHooks, 1, "关窗复位: 窗口关掉那一处 onDisappear 调 dismissWindowPresentations")
    }
    // ---- 「正在搜索」占位行:引擎常驻进程不在时说「歌词引擎未运行」(见 15 章决策 115) ----
    // 引擎不在就没人去搜,占位行那句「搜索歌词中…」不会有下文。漏接哪一环都不报错,只会照旧一直挂着「搜索中」。
    do {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager")
        func read(_ name: String) -> String {
            (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let view = read("LyricsManagerView.swift")
        let table = read("LyricsManagerSongTable.swift")
        let parts = read("LyricsManagerParts.swift")
        let observer = sourceBody("final class LyricsManagerNowPlayingObserver", in: view)
        expectEqual(sourceHas(observer, "p.$engineNotRunning .removeDuplicates() .sink { [weak self] in self?.engineNotRunning = $0 }"),
                    true, "引擎未运行占位行: 窄代理转发 PlaybackCoordinator.engineNotRunning")
        expectEqual(sourceHas(sourceBody("private func syncListNowPlaying()", in: view),
                              "engineNotRunning: nowPlaying.engineNotRunning")
                    && sourceHas(view, ".onChange(of: nowPlaying.engineNotRunning) { _, _ in syncListNowPlaying() }"),
                    true, "引擎未运行占位行: 引擎状态变了同步给列表各行")
        let detail = sourceBody("private func placeholderDetailView(", in: view)
        let downBranch = sourceBody("if nowPlaying.engineNotRunning {", in: detail)
        expectEqual(sourceHas(downBranch, #"Label(L10n.t("歌词引擎未运行"), systemImage: "exclamationmark.triangle")"#)
                    && sourceHas(downBranch, "AppActions.shared.openSettings(path: SettingsDeepLink.engineServicePath)")
                    && !sourceHas(downBranch, "cancelPlaceholderSearch()")
                    && !sourceHas(downBranch, #"L10n.t("正在搜索歌词…")"#),
                    true, "引擎未运行占位行: 详情页说「歌词引擎未运行」、给「打开设置」、不给「停止搜索」")
        expectEqual(sourceHas(detail, #"} else { ContentUnavailableView { Label(L10n.t("正在搜索歌词…"), systemImage: "magnifyingglass")"#),
                    true, "引擎未运行占位行: 引擎在时详情页照旧「正在搜索歌词…」")
        expectEqual(sourceHas(sourceBody("struct LyricsManagerSongListRow: View", in: table),
                              "engineNotRunning: nowPlaying.engineNotRunning,")
                    && sourceHas(sourceBody("func update(key: String?, artwork: NSImage?, engineNotRunning: Bool)", in: table),
                                 "if engineNotRunning != self.engineNotRunning { self.engineNotRunning = engineNotRunning }"),
                    true, "引擎未运行占位行: 列表各行从 LyricsManagerListNowPlaying 读引擎状态")
        expectEqual(sourceHas(sourceBody("struct LyricsManagerSongStatus: View", in: parts),
                              #"if summary.isSearching { Text(engineNotRunning ? L10n.t("歌词引擎未运行") : L10n.t("搜索歌词中…"))"#),
                    true, "引擎未运行占位行: 列表行右边说「歌词引擎未运行」,引擎在时照旧「搜索歌词中…」")
    }
    // ---- 搜索候选:按播放器的时长一个能用的都没有时,不看时长补搜到的那几条在弹窗里有说法 ----
    do {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ path: String) -> String {
            (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let match = read("lyrimuse-engine/match.go")
        let service = read("lyrimuse/Sources/lyrimuse/LyricsManager/LyricsSearchService.swift")
        expectEqual(sourceHas(match, #"scoreRejectSourceDurationOff = "rejectSourceDurationOff""#), true,
                    "搜索候选: 引擎把不看时长补搜到的判成 rejectSourceDurationOff")
        expectEqual(sourceCount(service, #"case "rejectSourceDurationOff":"#), 2,
                    "搜索候选: 弹窗给「时长与正在播放的不符」配了名字和说明(两处)")
    }
    // ---- 列表:没有 canonical_artist 的条目借同一张专辑、同一原始写法下认出来的名字(CanonicalArtistBorrow) ----
    do {
        let key: (String) -> String = { $0.lowercased() }
        let table = B.table([("Leehom Wang", "Open Fire", "王力宏"), ("Leehom Wang", "Open Fire", ""),
                             ("leehom wang ", "open fire", "王力宏"),
                             ("Jay", "Mix", "周杰伦"), ("Jay", "Mix", "Jay Park"),
                             ("A & B", "Duet", ""), ("", "Open Fire", "孤儿"), ("Solo", "", "某人")], key: key)
        expectEqual(table, ["leehom wang\u{1F}open fire": "王力宏"],
                    "借名表: 同专辑同写法认出同一个名字才收,认出两个的不收,没写法或没专辑的跳过")
        expectEqual(B.resolve(artist: "Leehom Wang", album: "Open Fire", own: "", table: table, key: key), "王力宏",
                    "借名: 自己没有时借同专辑同写法的")
        expectEqual(B.resolve(artist: "Leehom Wang", album: "Revolution", own: "", table: table, key: key), "",
                    "借名: 别的专辑不借")
        expectEqual(B.resolve(artist: "Leehom Wang", album: "Open Fire", own: "Wang Leehom", table: table, key: key),
                    "Wang Leehom", "借名: 自己有的不换")
        expectEqual(B.resolve(artist: "Jay", album: "Mix", own: "", table: table, key: key), "",
                    "借名: 同专辑同写法认出过两个名字的不借")
    }

    // ---- 侧栏:状态胶囊(LyricsManagerStatus)、宽度(LyricsManagerSidebarWidth)、搜索相关度与高亮 ----
    do {
        func facts(_ kind: LyricsKind, manual: Bool = false, pinned: Bool = false, low: Bool = false) -> LyricsManagerStatus.Facts {
            LyricsManagerStatus.Facts(kind: kind, isManual: manual, isPinned: pinned, isLowConfidence: low)
        }
        expectEqual(LyricsManagerStatus.missing.matches(facts(.none)), true, "状态胶囊: 没词算缺歌词")
        expectEqual(LyricsManagerStatus.missing.matches(facts(.plainText)), false, "状态胶囊: 有纯文本兜底的不算缺歌词")
        expectEqual(LyricsManagerStatus.missing.matches(facts(.instrumental)), false, "状态胶囊: 纯音乐不算缺歌词")
        expectEqual(LyricsManagerStatus.instrumental.matches(facts(.instrumental)) && !LyricsManagerStatus.instrumental.matches(facts(.none)), true,
                    "状态胶囊: 纯音乐按成色阶梯")
        expectEqual(LyricsManagerStatus.adjusted.matches(facts(.wordByWord, manual: true))
                    && LyricsManagerStatus.adjusted.matches(facts(.lineByLine, pinned: true))
                    && !LyricsManagerStatus.adjusted.matches(facts(.lineByLine)), true,
                    "状态胶囊: 改过歌词、调过时间轴偏移都算手动调整")
        let counts = LyricsManagerStatus.counts([facts(.none), facts(.none, pinned: true), facts(.plainText),
                               facts(.instrumental, manual: true), facts(.lineByLine, low: true)])
        expectEqual([counts[.all], counts[.missing], counts[.instrumental], counts[.adjusted], counts[.lowConfidence]],
                    [5, 2, 1, 2, 1], "状态胶囊: 计数一遍扫完,各档互不干扰")
        expectEqual(LyricsManagerStatus.lowConfidence.matches(facts(.lineByLine, low: true)) && !LyricsManagerStatus.lowConfidence.matches(facts(.lineByLine)), true,
                    "状态胶囊: 低可信按 isLowConfidence 认")
        func low(_ score: Int, _ kind: LyricsKind, manual: Bool = false, pick: Bool = false, confirmed: Bool = false) -> Bool {
            LyricsManagerStatus.isLowConfidence(score: score, kind: kind, isManual: manual, hasManualPick: pick, isConfirmed: confirmed)
        }
        expectEqual([low(1, .lineByLine), low(1, .wordByWord), low(2, .lineByLine), low(0, .lineByLine), low(1, .plainText),
                     low(1, .instrumental), low(1, .lineByLine, manual: true), low(1, .lineByLine, pick: true),
                     low(1, .lineByLine, confirmed: true)],
                    [true, true, false, false, false, false, false, false, false],
                    "状态胶囊: 低可信 = 自动选的、带时间轴、只得 1 分;手动采纳的(带 manual_pick_sha)、点过「歌词正确」的不算")

        // 列表上面那一行的标题:筛选弹层里选着东西就不说「全部歌曲」,也不说成某一类;只选状态胶囊写那一类;在搜优先。
        expectEqual([LyricsManagerListHeading.of(searching: false, popoverFilters: false, status: .all),
                     LyricsManagerListHeading.of(searching: false, popoverFilters: true, status: .all),
                     LyricsManagerListHeading.of(searching: false, popoverFilters: true, status: .adjusted),
                     LyricsManagerListHeading.of(searching: false, popoverFilters: false, status: .adjusted),
                     LyricsManagerListHeading.of(searching: true, popoverFilters: true, status: .adjusted)],
                    [.all, .filtered, .filtered, .status, .found], "列表标题: 五种情形")

        // 筛选单选表:按归并键数,展示名取表里的,没有展示名的(没有专辑的歌)不列,按展示名排。
        let facets = LyricsManagerFacet.tally(["b", "a", "b", "", "b", "x"], titles: ["a": "Zed", "b": "Alpha"])
        expectEqual(facets, [LyricsManagerFacet(key: "b", title: "Alpha", count: 3), LyricsManagerFacet(key: "a", title: "Zed", count: 1)],
                    "筛选单选表: 首数按归并键数,没有展示名的不列,按展示名排")

        // 按专辑分组:组头歌手取这一组里最多的写法,跟排序无关;行里只写时长,歌手不一样时照写。
        let fold: (String) -> String = { $0.lowercased() }
        expectEqual([LyricsManagerAlbumGrouping.headerArtist(["A & B", "A", "a", "A & C"], key: fold), LyricsManagerAlbumGrouping.headerArtist(["A & B", "A"], key: fold),
                     LyricsManagerAlbumGrouping.headerArtist([], key: fold)],
                    ["A", "A & B", ""], "按专辑分组: 组头歌手取最多的写法,一样多取先出现的")
        func subtitle(_ artist: String, header: String, _ duration: String) -> String {
            LyricsManagerAlbumGrouping.rowSubtitle(shownArtist: artist, rowArtist: artist, headerArtist: header, duration: duration, key: fold)
        }
        expectEqual([subtitle("a", header: "A", "3:46"), subtitle("A & B", header: "A", "3:46"), subtitle("A", header: "A", ""),
                     subtitle("A & B", header: "A", "")],
                    ["3:46", "A & B · 3:46", "A", "A & B"], "按专辑分组: 行里不重复组头的歌手,不一样时照写,没有时长也不留空行")
        expectEqual(LyricsManagerAlbumGrouping.rowSubtitle(shownArtist: "Leehom Wang", rowArtist: "王力宏", headerArtist: "王力宏", duration: "4:00", key: fold),
                    "4:00", "按专辑分组: 同一位歌手的另一种写法不算不一样")

        expectEqual(LyricsManagerCleanup.isInvalid(artist: "", kind: .none, isManual: false, isPinned: false, durationSecs: 30), true,
                    "清理无效记录: 没歌手、没歌词的算")
        expectEqual(LyricsManagerCleanup.isInvalid(artist: "热可可", kind: .none, isManual: false, isPinned: false, durationSecs: 7381), true,
                    "清理无效记录: 超过 20 分钟、没歌词的算")
        expectEqual(LyricsManagerCleanup.isInvalid(artist: "Prince", kind: .none, isManual: false, isPinned: false, durationSecs: 240), false,
                    "清理无效记录: 有歌手、长度正常的不算")
        expectEqual(LyricsManagerCleanup.isInvalid(artist: "Artist", kind: .none, isManual: false, isPinned: false, durationSecs: 1199), false,
                    "清理无效记录: 不到 20 分钟不算")
        expectEqual(LyricsManagerCleanup.isInvalid(artist: "", kind: .lineByLine, isManual: false, isPinned: false, durationSecs: 200)
                    || LyricsManagerCleanup.isInvalid(artist: "", kind: .plainText, isManual: false, isPinned: false, durationSecs: 200)
                    || LyricsManagerCleanup.isInvalid(artist: "", kind: .instrumental, isManual: false, isPinned: false, durationSecs: 30), false,
                    "清理无效记录: 有歌词、有纯文本、标了纯音乐的不算")
        expectEqual(LyricsManagerCleanup.isInvalid(artist: "", kind: .none, isManual: true, isPinned: false, durationSecs: 30)
                    || LyricsManagerCleanup.isInvalid(artist: "", kind: .none, isManual: false, isPinned: true, durationSecs: 30), false,
                    "清理无效记录: 人工修正、校准过时间轴的不算")

        expectEqual(W.clamped(300), W.minimum, "侧栏宽度: 不窄于下限")
        expectEqual(W.clamped(900), W.maximum, "侧栏宽度: 不宽于上限")
        expectEqual(W.clamped(.nan), W.standard, "侧栏宽度: 坏值回到默认")
        expectEqual(W.shown(stored: 600, windowWidth: 1460, inset: 10), 600, "侧栏宽度: 窗口够宽就照存的画")
        expectEqual(W.shown(stored: 600, windowWidth: 1000, inset: 10), 510, "侧栏宽度: 窗口窄时给右边留出最小宽度")
        expectEqual(W.shown(stored: 600, windowWidth: 800, inset: 10), W.minimum, "侧栏宽度: 再窄也不小于下限")

        expectEqual([SongVersionsListWidth.clamped(100), SongVersionsListWidth.clamped(900), SongVersionsListWidth.clamped(.infinity)], [SongVersionsListWidth.minimum, SongVersionsListWidth.maximum, SongVersionsListWidth.standard],
                    "同曲条目列宽: 夹进上下限,坏值回到默认")
        expectEqual(SongVersionsListWidth.shown(stored: SongVersionsListWidth.standard, panelWidth: 760), SongVersionsListWidth.standard, "同曲条目列宽: 面板最小宽时默认宽照样放得下")
        expectEqual(SongVersionsListWidth.shown(stored: 500, panelWidth: 1200), 500, "同曲条目列宽: 面板够宽就照存的画")
        expectEqual(SongVersionsListWidth.shown(stored: 500, panelWidth: 800), 360, "同曲条目列宽: 面板窄时给右边对照留出最小宽度")
        expectEqual(SongVersionsListWidth.shown(stored: 500, panelWidth: 600), SongVersionsListWidth.minimum, "同曲条目列宽: 再窄也不小于下限")

        expectEqual(Q.relevance(query: "you", title: "you are not alone", artists: ["michael jackson"], album: "history"), 0,
                    "相关度: 歌名开头命中最靠前")
        expectEqual(Q.relevance(query: "alone", title: "you are not alone", artists: [], album: ""), 1, "相关度: 歌名里命中")
        expectEqual(Q.relevance(query: "jack", title: "thriller", artists: ["mj", "michael jackson"], album: "thriller"), 2,
                    "相关度: 歌手命中(原始写法或官方名)")
        expectEqual(Q.relevance(query: "history", title: "scream", artists: ["michael jackson"], album: "history"), 3,
                    "相关度: 专辑命中")
        expectEqual(Q.relevance(query: "xyz", title: "scream", artists: [], album: ""), nil, "相关度: 都不命中为 nil")
        let text = "Not Alone · not alone"
        expectEqual(Q.matchRanges(of: "not alone", in: text).map { String(text[$0]) }, ["Not Alone", "not alone"],
                    "高亮: 不分大小写、每一处都标")
        expectEqual(Q.matchRanges(of: "", in: text).count, 0, "高亮: 没在搜不标")
    }

    // ---- 逐句编辑(LyricsEditableLines)----
    do {
        let body = "[00:01.00]第一句\n[00:05.50][01:20.00]第二句  \n\n没有时间戳的一行\n[00:09.123]第三句"
        let lines = LyricsEditableLines(body: body)
        expectEqual(lines.joined, body, "逐句编辑: 没改时拼回去逐字节相同")
        expectEqual(lines.lines.map(\.stamps), ["[00:01.00]", "[00:05.50][01:20.00]", "", "", "[00:09.123]"],
                    "逐句编辑: 行首的时间戳原样拆出来,连写的算一组")
        expectEqual(lines.lines.map(\.timeMs), [1000, 5500, nil, nil, 9123], "逐句编辑: 第一个时间戳的毫秒数")
        expectEqual(lines.lines[1].text, "第二句  ", "逐句编辑: 文字原样(含行尾空白)")
        expectEqual(lines.lines[2].isBlank, true, "逐句编辑: 空行")
        let edited = lines.replacing(0, text: "第一句改")
        expectEqual(edited.joined, "[00:01.00]第一句改\n[00:05.50][01:20.00]第二句  \n\n没有时间戳的一行\n[00:09.123]第三句",
                    "逐句编辑: 只换那一句的文字")
        expectEqual(edited.changedIndices(from: lines), [0], "逐句编辑: 改过的行")
        expectEqual(lines.replacing(9, text: "x"), lines, "逐句编辑: 下标越界原样返回")
        expectEqual(LyricsEditableLines(body: "[ar:歌手]\n[00:01]a").lines.map(\.stamps), ["", "[00:01]"],
                    "逐句编辑: 元信息标签不当时间戳")
        expectEqual(LyricsEditableLines.isValidStamps("[01:02.03]") && !LyricsEditableLines.isValidStamps("[01:02.03]x")
                    && !LyricsEditableLines.isValidStamps("[1:75.00]") && !LyricsEditableLines.isValidStamps(""), true,
                    "逐句编辑: 时间戳校验")
        let tr = LyricsEditableLines(body: "[00:01.00]first\n[00:05.52]second")
        expectEqual(tr.index(matching: 1000), 0, "逐句编辑: 译文按时间挂到对应那一句")
        expectEqual(tr.index(matching: 5500), 1, "逐句编辑: 差几十毫秒以内也挂得上")
        expectEqual(tr.index(matching: 9000), nil, "逐句编辑: 对不上就不挂")
        // 整段文本里增删过行之后按行对齐,不按下标比(11 章决策 92)。
        let base3 = LyricsEditableLines(body: "[00:01.00]a\n[00:02.00]b\n[00:03.00]c")
        let inserted = LyricsEditableLines(body: "[00:00.50]new\n[00:01.00]a\n[00:02.00]b\n[00:03.00]c")
        expectEqual(inserted.alignment(to: base3), [nil, 0, 1, 2], "逐句编辑: 开头加一句,后面几句仍对得上")
        expectEqual(inserted.changedIndices(from: base3), [0], "逐句编辑: 只有新加的那句算改过")
        expectEqual(inserted.changeCount(from: base3), 1, "逐句编辑: 加一句算改了一处")
        let deleted = LyricsEditableLines(body: "[00:02.00]b\n[00:03.00]c")
        expectEqual(deleted.alignment(to: base3), [1, 2], "逐句编辑: 删掉第一句,剩下的对回原来那两句")
        expectEqual(deleted.changedIndices(from: base3), [], "逐句编辑: 删句不让后面的句子算改过")
        expectEqual(deleted.changeCount(from: base3), 1, "逐句编辑: 删一句算改了一处")
        let mixed = LyricsEditableLines(body: "[00:00.50]new\n[00:01.00]a\n[00:02.00]B!\n[00:03.00]c")
        expectEqual(mixed.alignment(to: base3), [nil, 0, 1, 2], "逐句编辑: 改过的那句跟原来那句配成一对")
        expectEqual(mixed.changeCount(from: base3), 2, "逐句编辑: 新加一句、改一句算两处")
        expectEqual(inserted.removing(0), base3, "逐句编辑: 去掉新加的那句就回到原样")
        expectEqual(base3.removing(7), base3, "逐句编辑: 去掉越界的下标原样返回")
        // 时间戳口径跟播放时读 LRC 一样(LRCParser:分钟一到三位、秒正好两位):这里认了、播放不认,存了这一句就没了。
        expectEqual(LyricsEditableLines.isValidStamps("[1:05.00]") && LyricsEditableLines.isValidStamps("[100:00.00]"), true, "逐句编辑: 分钟一位、三位也认")
        expectEqual(LyricsEditableLines.isValidStamps("[00:5.00]") || LyricsEditableLines.isValidStamps("[1000:00.00]"), false,
                    "逐句编辑: 秒不是两位、分钟四位不认")
        expectEqual(LyricsEditableLines(body: "[99:59.90]a\n[100:00.10]b").lines.map(\.timesMs), [[5_999_900], [6_000_100]],
                    "逐句编辑: 过了 99:59 的行照样有时间戳")
        expectEqual(LyricsEditableLines(body: "[00:01.00]a\r\n[00:02.00]b\r[00:03.00]c").lines.map(\.text), ["a", "b", "c"],
                    "逐句编辑: \\r\\n、\\r 也算换行")
        expectEqual(LyricsEditableLines(body: "[00:12.00][01:20.00]副歌").lines[0].timesMs, [12000, 80000],
                    "逐句编辑: 一行几个时间戳都拆出来")
        // 译文挂到哪一句:先认完全相同的,剩下的 700 毫秒内找最近的,两句正文挨得近时只挂到离得最近的那句。
        let pairMain = LyricsEditableLines(body: "[00:01.00]a\n[00:05.00]b\n[00:05.30]c\n[00:10.00]d\n[00:20.00]e")
        let pairTr = LyricsEditableLines(body: "[00:01.00]A\n[00:05.40]C\n[00:10.60]D\n[00:30.00]X")
        expectEqual(pairTr.pairing(to: pairMain), [0: 0, 2: 1, 3: 2],
                    "逐句编辑: 译文差几百毫秒也挂得上,不重复挂,对不上的不挂")
        // 正文改了时间戳,挂在它下面的译文 / 读音跟着挪(11 章决策 197)。
        let stampMain = LyricsEditableLines(body: "[00:10.00]one\n[00:12.00]two\n[00:14.00]three\n[00:16.00]four")
        let stampTr = LyricsEditableLines(body: "[00:10.00]A\n[00:12.00]B\n[00:14.00]C\n[00:16.00]D")
        let movedOne = stampMain.replacing(1, stamps: "[00:12.90]")
        let followedOne = stampTr.restamped(from: stampMain, to: movedOne)
        expectEqual(followedOne.joined, "[00:10.00]A\n[00:12.90]B\n[00:14.00]C\n[00:16.00]D",
                    "逐句编辑: 一句改了时间戳,它的译文跟着换成同一个时间戳")
        expectEqual(followedOne.pairing(to: movedOne), [0: 0, 1: 1, 2: 2, 3: 3], "逐句编辑: 改完时间戳每句仍挂原来那条译文")
        let rows = LyricsPreviewText.rows(lyrics: movedOne.joined, translation: followedOne.joined)
        expectEqual(rows.map(\.translation), ["A", "B", "C", "D"], "逐句编辑: 预览里改过时间戳那句仍是原来那条译文")
        let shifted = LyricsEditableLines(body: "[00:11.50]one\n[00:13.50]two\n[00:15.50]three\n[00:17.50]four")
        expectEqual(stampTr.restamped(from: stampMain, to: shifted).joined,
                    "[00:11.50]A\n[00:13.50]B\n[00:15.50]C\n[00:17.50]D",
                    "逐句编辑: 整段文本把整首往后挪 1.5 秒,译文一起挪,不错一行")
        let nearTr = LyricsEditableLines(body: "[00:10.20]A\n[00:12.00]B")
        expectEqual(nearTr.restamped(from: stampMain, to: shifted).joined, "[00:11.70]A\n[00:13.50]B",
                    "逐句编辑: 只差几百毫秒的译文按正文挪的量平移")
        let inserted2 = LyricsEditableLines(body: "[00:09.00]zero\n[00:11.00]one\n[00:12.00]two\n[00:14.00]three\n[00:16.00]four")
        expectEqual(stampTr.restamped(from: stampMain, to: inserted2).joined,
                    "[00:11.00]A\n[00:12.00]B\n[00:14.00]C\n[00:16.00]D",
                    "逐句编辑: 前面加了一句,新旧正文按文字对行,只挪改过时间戳的那句")
        expectEqual(stampTr.restamped(from: stampMain, to: stampMain), stampTr, "逐句编辑: 时间戳没改原样返回")
        expectEqual(followedOne.restamped(from: stampMain, to: movedOne), followedOne,
                    "逐句编辑: 已经挪到新时间戳上的不再挪一遍")
    }

    // ---- 时间轴偏移输入框(LyricsOffsetInput)----
    do {
        expectEqual(O.milliseconds(from: " 1.5 "), 1500, "偏移输入: 秒换成毫秒,首尾空白不算")
        expectEqual(O.milliseconds(from: "-0.25"), -250, "偏移输入: 负数")
        expectEqual(O.milliseconds(from: "1,5"), nil, "偏移输入: 解析不了不当 0")
        expectEqual([O.milliseconds(from: "nan"), O.milliseconds(from: "inf"), O.milliseconds(from: "-infinity"),
                     O.milliseconds(from: "1e20")], [nil, nil, nil, nil],
                    "偏移输入: 不是有限数或大到装不进整数的不收(直接转 Int 会崩)")
        expectEqual(O.milliseconds(from: "600"), 600_000, "偏移输入: 上限本身收")
        expectEqual(O.milliseconds(from: "600.001"), nil, "偏移输入: 超出 ±10 分钟不收")
    }

    // ---- 搜索候选歌词:跟当前使用逐字对照 ----
    do {
        func l(_ t: Int?, _ text: String) -> LyricsCandidateComparison.Line { LyricsCandidateComparison.Line(timeMs: t, text: text) }
        func kinds(_ pairs: [LyricsCandidateComparison.Pair]) -> [LyricsCandidateComparison.Kind] { pairs.map(\.kind) }

        let same = LyricsCandidateComparison.align(candidate: [l(1000, "Hello, world"), l(5000, "第二句")],
                           current: [l(1200, "hello world"), l(5100, "第二句")])
        expectEqual(kinds(same), [.same, .same], "对照: 标点大小写空格不同、时间差 0.5 秒以内算一样")
        expectEqual(same.map(\.deltaMs), [nil, nil], "对照: 0.5 秒以内不写时间差")
        expectEqual(LyricsCandidateComparison.summary(same).isIdentical, true, "对照: 一样时小结为逐句一致")

        let retimed = LyricsCandidateComparison.align(candidate: [l(1800, "第一句")], current: [l(1000, "第一句")])
        expectEqual(retimed.map(\.deltaMs), [800], "对照: 同一句晚 0.8 秒写时间差,正数是候选晚")
        expectEqual(kinds(retimed), [.same], "对照: 只是时间差,字仍算一样")

        // 一句长句在另一边拆成三句:字全对得上,归成一块、算分行不同,不算改字也不算多出来的。
        let split = LyricsCandidateComparison.align(candidate: [l(1000, "不要哭"), l(2000, "我最亲爱的人"), l(3000, "我最好的玩伴"), l(9000, "下一句")],
                            current: [l(1000, "不要哭 我最亲爱的人 我最好的玩伴"), l(9000, "下一句")])
        expectEqual(kinds(split), [.resegmented, .resegmented, .resegmented, .same], "对照: 分行不同归成一块")
        expectEqual(split.map(\.current), [[0], [], [], [1]], "对照: 当前那句只摆在块的第一行")
        expectEqual(split.map(\.continuation), [false, true, true, false], "对照: 块里后面几行是接续")
        let splitSummary = LyricsCandidateComparison.summary(split)
        expectEqual(splitSummary, LyricsCandidateComparison.Summary(resegmented: 1), "对照: 分行不同按块计一处")
        expectEqual(splitSummary.isIdentical, true, "对照: 只是分行不同仍算一致")
        let reverseSplit = LyricsCandidateComparison.align(candidate: [l(1000, "甲乙丙丁")], current: [l(1000, "甲乙"), l(1500, "丙丁")])
        expectEqual(reverseSplit.map(\.current), [[0, 1]], "对照: 候选一句对当前两句,两句都摆在右边")

        // 改了字:只标对不上的那几个字(按字符下标,标点不算)。
        let changed = LyricsCandidateComparison.align(candidate: [l(1000, "第一句"), l(5000, "我爱你中国"), l(9000, "第三句")],
                              current: [l(1000, "第一句"), l(5000, "我爱我中国"), l(9000, "第三句")])
        expectEqual(kinds(changed), [.same, .changed, .same], "对照: 同一句改了一个字")
        expectEqual(changed[1].candidateMarks, [2], "对照: 候选里只标改了的那个字")
        expectEqual(changed[1].currentMarks, [[2]], "对照: 当前那句只标改了的那个字")

        let extra = LyricsCandidateComparison.align(candidate: [l(1000, "一二三"), l(3000, "多出来的"), l(9000, "四五六")],
                            current: [l(1000, "一二三"), l(9000, "四五六")])
        expectEqual(kinds(extra), [.same, .onlyCandidate, .same], "对照: 只有候选有的一句")
        let missing = LyricsCandidateComparison.align(candidate: [l(1000, "一二三"), l(9000, "四五六")],
                              current: [l(1000, "一二三"), l(3000, "少了的"), l(9000, "四五六")])
        expectEqual(kinds(missing), [.same, .onlyCurrent, .same], "对照: 只有当前使用有的一句")
        expectEqual(missing[1].candidate, nil, "对照: 只有当前有的那一行左边没有下标")

        // 零星一个字对上(「的」)不把两句不相干的串成一块。
        let weak = LyricsCandidateComparison.align(candidate: [l(1000, "春天的花"), l(20000, "夏天")],
                           current: [l(1000, "春天的花"), l(10000, "秋天的月亮挂在天上"), l(20000, "夏天")])
        expectEqual(kinds(weak), [.same, .onlyCurrent, .same], "对照: 只对上一个字的句子不连成块")

        // 两句一个字也对不上、时间又隔得远:各算一边多出来的,按时间先后。
        let far = LyricsCandidateComparison.align(candidate: [l(1000, "一二三"), l(20000, "甲乙丙"), l(40000, "四五六")],
                          current: [l(1000, "一二三"), l(10000, "子丑寅"), l(40000, "四五六")])
        expectEqual(kinds(far), [.same, .onlyCurrent, .onlyCandidate, .same], "对照: 时间相距超过 2 秒不当成改字")

        // 繁简写法不同:不标字、不算改了字,小结单独记一处。
        let script = LyricsCandidateComparison.align(candidate: [l(1000, "總愛對涼薄的人扯著笑臉"), l(5000, "第二句")],
                             current: [l(1000, "总爱对凉薄的人扯着笑脸"), l(5000, "第二句")])
        expectEqual(kinds(script), [.same, .same], "对照: 繁简写法不同不算改字")
        expectEqual(script[0].candidateMarks, [], "对照: 繁简写法不同不标字")
        expectEqual(LyricsCandidateComparison.summary(script), LyricsCandidateComparison.Summary(scriptVariants: 1), "对照: 繁简写法不同在小结里单独记")

        // 异体字(ICU 不转的妳/牠/祂,对照专用的祢)跟繁简一样归一;ICU 已转的裡/裏/著照旧。
        for (variant, standard) in [("妳", "你"), ("牠", "它"), ("祂", "他"), ("祢", "你"), ("裡", "里"), ("裏", "里"), ("著", "着")] {
            expectEqual(LyricsCandidateComparison.folded(variant), standard, "对照: \(variant) 归到 \(standard)")
        }
        expectEqual(LyricsCandidateComparison.folded("她他它你"), "她他它你", "对照: 规范字原样")
        // 《晴天》PetitLyrics 对 QQ 音乐的真实几句:只差繁简和「妳」,算繁简写法不同、不算改字。
        let qingtian = LyricsCandidateComparison.align(
            candidate: [l(56680, "為妳翹課的那一天 花落的那一天"), l(84810, "颳風這天 我試過握著妳手"),
                        l(133370, "但故事的最後妳好像還是說了拜拜")],
            current: [l(56720, "为你翘课的那一天"), l(58830, "花落的那一天"), l(84910, "刮风这天我试过握着你手"),
                      l(133500, "但故事的最后你好像还是说了拜拜")])
        expectEqual(qingtian.allSatisfy { $0.candidateMarks.isEmpty && $0.kind != .changed }, true,
                    "对照:《晴天》妳/你 不标字、不算改字")
        expectEqual(LyricsCandidateComparison.summary(qingtian), LyricsCandidateComparison.Summary(resegmented: 1, scriptVariants: 3),
                    "对照:《晴天》只剩分行和繁简写法不同")
        // 真换了人称不合并:妳/她、祢/他 照样标出那个字。
        let pronoun = LyricsCandidateComparison.align(candidate: [l(1000, "妳說這一句很有夏天的感覺"), l(5000, "祢的愛")],
                              current: [l(1000, "她说这一句很有夏天的感觉"), l(5000, "他的爱")])
        expectEqual(kinds(pronoun), [.changed, .changed], "对照: 妳/她、祢/他 是改了字")
        expectEqual(pronoun[0].candidateMarks, [0], "对照: 只标换了的那个人称")

        let rows = [LyricsPreviewRow(timeMs: 2000, text: "x", translation: nil)]
        expectEqual(LyricsCandidateComparison.lines(rows, embeddedOffsetMs: 500), [l(1500, "x")], "对照: 时间减去歌词自带的 [offset:]")

        let summary = LyricsCandidateComparison.summary(LyricsCandidateComparison.align(
            candidate: [l(1000, "一二三"), l(3000, "多出来的"), l(6000, "我爱你中国"), l(9800, "七八九")],
            current: [l(1000, "一二三"), l(6000, "我爱我中国"), l(9000, "七八九")]))
        expectEqual(summary, LyricsCandidateComparison.Summary(changed: 1, onlyCandidate: 1, onlyCurrent: 0, retimed: 1),
                    "对照: 小结按种类计数")

        // 候选列表每一行的结论(rowDigest):整体错开、扣掉错开之后还差多少、是不是大部分对不上。
        func digest(_ candidate: [LyricsCandidateComparison.Line], _ current: [LyricsCandidateComparison.Line])
            -> LyricsCandidateComparison.RowDigest {
            LyricsCandidateComparison.rowDigest(LyricsCandidateComparison.align(candidate: candidate, current: current),
                                                candidate: candidate, current: current)
        }
        let base = [l(1000, "第一句歌词"), l(5000, "第二句歌词"), l(9000, "第三句歌词"), l(13000, "第四句歌词")]
        func shifted(_ ms: Int, extra: [Int: Int] = [:]) -> [LyricsCandidateComparison.Line] {
            base.enumerated().map { i, line in l(line.timeMs.map { $0 + ms + (extra[i] ?? 0) }, line.text) }
        }
        let identical = digest(base, base)
        expectEqual([identical.overallShiftMs == nil, identical.residualRetimed == 0, !identical.mostlyDifferent,
                     identical.summary.isIdentical], [true, true, true, true], "行结论: 一样时没有整体差、没有时间差、不算大部分不同")
        let late = digest(shifted(800), base)
        expectEqual([late.overallShiftMs, late.residualRetimed, late.summary.retimed], [800, 0, 4],
                    "行结论: 每句都晚 0.8 秒记成整体晚 800ms,不再各算一处时间差")
        let lateOneOff = digest(shifted(800, extra: [2: 1500]), base)
        expectEqual([lateOneOff.overallShiftMs, lateOneOff.residualRetimed], [800, 1],
                    "行结论: 扣掉整体差之后仍差 0.5 秒以上的块单独计数")
        let early = digest(shifted(-420), base)
        expectEqual(early.overallShiftMs, -420, "行结论: 整体早记负数,不到 0.5 秒的整体差也写")
        expectEqual(digest(shifted(200), base).overallShiftMs, nil, "行结论: 整体差不到 0.3 秒不写")
        let twoBlocks = Array(base.prefix(2))
        expectEqual(digest(twoBlocks.map { l($0.timeMs.map { $0 + 800 }, $0.text) }, twoBlocks).overallShiftMs, nil,
                    "行结论: 带时间的块不到 3 块不判整体差")
        let scattered = digest(shifted(0, extra: [0: 800, 1: -900, 2: 2000]), base)
        expectEqual([scattered.overallShiftMs == nil, scattered.residualRetimed == scattered.summary.retimed], [true, true],
                    "行结论: 各块差得东一个西一个时不算整体错开,时间差按原样计数")
        let other = digest([l(1000, "完全不同的一首歌"), l(5000, "另外一些词句")], base)
        expectEqual(other.mostlyDifferent, true, "行结论: 一半以上的字对不上算大部分不同")
        let oneWord = digest([l(1000, "第一句歌词"), l(5000, "第二句歌曲"), l(9000, "第三句歌词"), l(13000, "第四句歌词")], base)
        expectEqual([oneWord.mostlyDifferent, oneWord.summary.changed == 1], [false, true], "行结论: 改了一个字不算大部分不同")
        let wobbly = digest(shifted(800, extra: [1: 150, 2: -200, 3: 100]), base)
        expectEqual([wobbly.overallShiftMs, wobbly.residualRetimed], [900, 0],
                    "行结论: 各块离中位数都不超过 0.3 秒时取中位数当整体差,不要求各块一模一样")
        let threeBlocks = Array(base.prefix(3))
        expectEqual(digest(threeBlocks.map { l($0.timeMs.map { $0 + 800 }, $0.text) }, threeBlocks).overallShiftMs, 800,
                    "行结论: 刚好 3 块带时间就判整体差")
        expectEqual(digest(zip(threeBlocks, [800, 800, 3000]).map { line, ms in l(line.timeMs.map { $0 + ms }, line.text) }, threeBlocks)
                        .overallShiftMs, nil,
                    "行结论: 离中位数不超过 0.3 秒的块不到七成(3 块里 2 块)不算整体错开")
        let quarter = digest([l(1000, "第一句歌词"), l(5000, "第二句歌词"), l(9000, "第三句歌词"), l(13000, "春夏秋冬天")], base)
        let threeQuarters = digest([l(1000, "第一句歌词"), l(5000, "山川河流水"), l(9000, "东南西北风"), l(13000, "春夏秋冬天")], base)
        expectEqual([quarter.mostlyDifferent, threeQuarters.mostlyDifferent], [false, true],
                    "行结论: 四句里一句对不上不算大部分不同,三句对不上算")
        let mostlyExtra = digest([l(1000, "第一句歌词"), l(3000, "春夏秋冬天"), l(5000, "山川河流水"), l(7000, "东南西北风"),
                                  l(9000, "日月星辰光"), l(11000, "花草树木林")], [l(1000, "第一句歌词")])
        expectEqual(mostlyExtra.mostlyDifferent, true, "行结论: 只有候选有的句子里的字也算对不上")
    }

    // ---- 搜索候选歌词:「内容相同」按显示出来的行比,跟对照同一个标准 ----
    do {
        let withCredits = LyricsPreviewText.rows(
            lyrics: "[00:00.00]作词：甲\n[00:01.00]作曲：乙\n[00:10.00]喔～眼泪轻轻地擦\n[00:15.00]别忘那童年梦话", translation: "")
        let plain = LyricsPreviewText.rows(lyrics: "[00:10.30]喔眼泪轻轻地擦\n[00:15.20]别忘那童年梦话", translation: "")
        let a = LyricsCandidateDuplicates.displaySignature(withCredits, embeddedOffsetMs: 0)
        let b = LyricsCandidateDuplicates.displaySignature(plain, embeddedOffsetMs: 0)
        expectEqual(a.fingerprint == b.fingerprint && !a.fingerprint.isEmpty, true,
                    "内容相同: 署名行、标点不同不影响按显示行比")
        let tolerance = LyricsCandidateComparison.retimeThresholdMs
        expectEqual(LyricsCandidateDuplicates.firstMatches([("netease", a.fingerprint, a.timeline), ("qq", b.fingerprint, b.timeline)],
                                   toleranceMs: tolerance),
                    ["qq": LyricsCandidateDuplicates.Match(anchor: "netease", sameTimeline: true)], "内容相同: 时间差 0.5 秒以内算内容相同")
        let late = LyricsCandidateDuplicates.displaySignature(
            LyricsPreviewText.rows(lyrics: "[00:10.90]喔眼泪轻轻地擦\n[00:15.00]别忘那童年梦话", translation: ""),
            embeddedOffsetMs: 0)
        expectEqual(LyricsCandidateDuplicates.firstMatches([("netease", a.fingerprint, a.timeline), ("qq", late.fingerprint, late.timeline)],
                                   toleranceMs: tolerance),
                    ["qq": LyricsCandidateDuplicates.Match(anchor: "netease", sameTimeline: false)], "内容相同: 差 0.9 秒只算文字相同")
        expectEqual(LyricsCandidateDuplicates.displaySignature([], embeddedOffsetMs: 0).fingerprint, "", "内容相同: 没有词不当锚")
    }

    // ---- 预览:读音对到字上 ----
    do {
        let rows = LyricsPreviewText.rows(lyrics: "[00:01.00]あの日見渡した渚を\n[00:05.00]Hello world",
                                          translation: "", romanizationScripts: [.japanese])
        let ja = rows.first { $0.text.hasPrefix("あの日") }
        let groups = ja?.romanizationGroups ?? []
        expectEqual(!groups.isEmpty && groups.map(\.text).joined() == ja?.text, true,
                    "读音对字: 日文行分出读音组,拼起来就是正文")
        expectEqual(groups.contains { ($0.romanization ?? "").isEmpty == false }, true, "读音对字: 组上带读音")
        expectEqual(rows.first { $0.text == "Hello world" }?.romanizationGroups, nil, "读音对字: 没有读音的行不分组")
        let off = LyricsPreviewText.rows(lyrics: "[00:01.00]あの日見渡した渚を", translation: "")
        expectEqual(off.first?.romanizationGroups, nil, "读音对字: 不标读音时不分组")
    }

    // ---- 搜索候选歌词:侧栏分组、源自报曲长 ----
    do {
        func t(_ source: String, excluded: Bool = false, word: Bool = false, tr: Bool = false, roma: Bool = false) -> G.Traits {
            G.Traits(source: source, excluded: excluded, hasWordTiming: word, hasTranslation: tr, hasRomanization: roma)
        }
        let items = [t("qq", word: true, tr: true), t("lrclib"), t("netease", word: true), t("kugou", tr: true, roma: true),
                     t("deezer", excluded: true), t("migu")]
        let dups: [String: LyricsCandidateDuplicates.Match] = ["lrclib": LyricsCandidateDuplicates.Match(anchor: "qq", sameTimeline: true), "netease": LyricsCandidateDuplicates.Match(anchor: "qq", sameTimeline: true),
                                 "kugou": LyricsCandidateDuplicates.Match(anchor: "qq", sameTimeline: true), "migu": LyricsCandidateDuplicates.Match(anchor: "qq", sameTimeline: false)]
        let groups = G.groups(items, duplicates: dups)
        expectEqual(groups["qq"], .main, "候选分组: 锚本身在正常那一组")
        expectEqual(groups["lrclib"], .sameAsAnother, "候选分组: 内容相同、没多带东西的收进「内容相同」")
        expectEqual(groups["netease"], .sameAsAnother, "候选分组: 逐字轨锚也有,不算多带")
        expectEqual(groups["kugou"], .main, "候选分组: 多带读音的留在列表里")
        expectEqual(groups["deezer"], .excluded, "候选分组: 评分时被排除的收进「不可用」")
        expectEqual(groups["migu"], .main, "候选分组: 只有文字相同、时间不同的留在列表里(比的就是时间轴)")
        let anchorExcluded = G.groups([t("a", excluded: true), t("b")], duplicates: ["b": LyricsCandidateDuplicates.Match(anchor: "a", sameTimeline: true)])
        expectEqual(anchorExcluded["b"], .main, "候选分组: 锚被排除时不收,不然列表里看不到跟它一样的那条")
        expectEqual(LyricsCandidateDuration.differenceSecs(candidate: 283.4, song: 271.0), 12, "候选曲长: 长多少秒,四舍五入")
        expectEqual(LyricsCandidateDuration.differenceSecs(candidate: 260.0, song: 271.0), -11, "候选曲长: 短为负")
        expectEqual(LyricsCandidateDuration.differenceSecs(candidate: 0, song: 271.0), nil, "候选曲长: 源没给时长不比")
        expectEqual(LyricsCandidateDuration.differenceSecs(candidate: 271.0, song: 0), nil, "候选曲长: 不知道这首多长不比")
        expectEqual(LyricsCandidateDuration.isOff(candidate: 300, song: 266), false, "候选曲长: 差 11.3% 不算另一个版本")
        expectEqual(LyricsCandidateDuration.isOff(candidate: 300, song: 260), true, "候选曲长: 差 13.3%(分母取较长那方)算另一个版本,同引擎 12% 门槛")
        expectEqual(LyricsCandidateDuration.isOff(candidate: 0, song: 260), false, "候选曲长: 不知道时长不下结论")
        expectEqual([LyricsCandidateDuration.clock(271.4), LyricsCandidateDuration.clock(59.6), LyricsCandidateDuration.clock(3725)], ["4:31", "0:59", "1:02:05"], "候选曲长: 分:秒,一小时以上带小时")
        expectEqual(LyricsCandidateDuration.clock(258.573), "4:18", "候选曲长: 不足一秒舍去,同歌词窗口(258.57 秒写 4:18)")
        let zh = "[00:29.67]风吹乱头发\n[00:32.92]小孩不听话"
        let generated = LyricsRomanization.romanizeLRC(zh) ?? ""
        expectEqual(generated.isEmpty, false, "存档读音: 中文正文生成得出读音(守卫自身没跑空)")
        expectEqual(LyricsRomanization.sourceProvidedRomanization(generated, lyrics: zh), "",
                    "存档读音: 跟现算逐字一致的是引擎预生成的,不算自带")
        expectEqual(LyricsRomanization.sourceProvidedRomanization("[00:29.67]feng chui", lyrics: zh), "[00:29.67]feng chui",
                    "存档读音: 跟现算不一样的是源自带或手改的,留着")
        expectEqual(LyricsRomanization.sourceProvidedRomanization("", lyrics: zh), "", "存档读音: 没有读音还是空")
        let storedSheet = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchSheet.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(sourceHas(storedSheet, "LyricsRomanization.sourceProvidedRomanization( entry.lyricsRoma, lyrics: text, kanaDonor: entry.lyricsKana)"), true,
                    "存档读音: 搜索面板里在用的那一版去掉预生成的读音再标「读音」")
    }

    // ---- 预览:当前句、读音 ----
    do {
        expectEqual(LyricsPreviewText.currentRow(times: [1000, nil, 5000, 9000], lineTimeMs: 5000), 2, "预览当前句: 时间相同的那一行")
        expectEqual(LyricsPreviewText.currentRow(times: [1000, 5000, 9000], lineTimeMs: 4990), 1, "预览当前句: 差几毫秒也认")
        expectEqual(LyricsPreviewText.currentRow(times: [1000, 5000], lineTimeMs: 500), nil, "预览当前句: 还没到第一句")
        expectEqual(LyricsPreviewText.candidateOffsetMs(currentTotalMs: 1700, currentTrackMs: 500, currentEmbeddedMs: 200,
                                                        candidateEmbeddedMs: 0, isCurrent: true), 1700,
                    "候选预览偏移: 在用的就是这一条时照搬总偏移")
        expectEqual(LyricsPreviewText.candidateOffsetMs(currentTotalMs: 1700, currentTrackMs: 500, currentEmbeddedMs: 200,
                                                        candidateEmbeddedMs: -300, isCurrent: false), 700,
                    "候选预览偏移: 别的候选去掉单曲微调和当前正文自带的 [offset:],换上候选自己的")
        let chorusTimes: [Int?] = [169_380, 172_740, 189_660]
        let chorusTexts = ["Too many times before", "And her heart is", "Too many times before"]
        expectEqual(LyricsPreviewText.currentRow(times: chorusTimes, texts: chorusTexts, lineTimeMs: 172_360,
                                                 lineText: "And her heart is"), 1,
                    "预览当前句: 逐字比整行早零点几秒时按字找到这一行,不落在上一行")
        expectEqual(LyricsPreviewText.currentRow(times: chorusTimes, texts: chorusTexts, lineTimeMs: 189_280,
                                                 lineText: "too many times, before"), 2,
                    "预览当前句: 副歌重复时取时间最近的那一行,不分大小写和标点")
        expectEqual(LyricsPreviewText.currentRow(times: chorusTimes, texts: chorusTexts, lineTimeMs: 172_360,
                                                 lineText: "Something else"), 0,
                    "预览当前句: 字对不上时退回按时间找")
        func word(_ text: String, _ startMs: Int) -> SyncedLyricWord { SyncedLyricWord(text: text, startMs: startMs, durationMs: 100) }
        let spaced = LyricsPreviewText.karaokeSegments(text: "Hello world", words: [word("Hello ", 0), word("world", 500)])
        expectEqual(spaced?.map(\.text), ["Hello ", "world"], "逐字染色: 词自带空格")
        let syllables = LyricsPreviewText.karaokeSegments(
            text: "Hello world", words: [word("Hel", 0), word("lo", 200), word("world", 500)])
        expectEqual(syllables?.map(\.text), ["Hel", "lo ", "world"], "逐字染色: 词里没有空格时,空白算进前一个字")
        expectEqual(syllables?.map(\.startMs), [0, 200, 500], "逐字染色: 每段带唱它的那个字的起点")
        expectEqual(LyricsPreviewText.karaokeSegments(text: " 你好", words: [word("你", 0), word("好", 300)])?.map(\.text),
                    [" 你", "好"], "逐字染色: 行首空白算进第一个字")
        let mixed = "Baby, 你 好"
        let mixedSegments = LyricsPreviewText.karaokeSegments(
            text: mixed, words: [word("Baby,", 0), word(" ", 100), word("你", 200), word("好", 300)])
        expectEqual(mixedSegments?.map(\.text).joined(), mixed, "逐字染色: 各段拼起来就是这一行的正文")
        expectEqual(mixedSegments?.count, 3, "逐字染色: 只有空白的词不单成一段")
        expectEqual(LyricsPreviewText.karaokeSegments(text: "你好吗", words: [word("你", 0), word("好", 300)]) == nil, true,
                    "逐字染色: 正文多出字就不铺")
        expectEqual(LyricsPreviewText.karaokeSegments(text: "你好", words: [word("你", 0), word("好", 300), word("吗", 600)]) == nil,
                    true, "逐字染色: 逐字多出字就不铺")
        expectEqual(LyricsPreviewText.karaokeSegments(text: "你好", words: [word("你", 0), word("们", 300)]) == nil, true,
                    "逐字染色: 字不一样就不铺")
        expectEqual(LyricsPreviewText.karaokeSegments(text: "", words: [word("你", 0)]) == nil, true, "逐字染色: 空行不铺")
        expectEqual(LyricsPreviewText.karaokeSegments(text: "I won't say", words: [word("I ", 0), word("Won’t ", 100), word("say", 200)])?
                        .map(\.text), ["I ", "won't ", "say"], "逐字染色: 标点、引号和大小写不一样也铺,段里用预览的写法")
        // 候选自己的逐字轨挂到整行预览上:第二句逐字比整行早 0.35 秒照样挂上,第三句两份写法不同就不挂。
        let karaokeLRC = "[00:10.00]Hello world\n[00:14.00]你好 世界\n[00:18.00]Good night\n"
        let karaokeYRC = "[10000,3000](10000,500,0)Hello (10500,800,0)world\n"
            + "[13650,3000](13650,300,0)你(13950,300,0)好(14250,300,0)世(14550,300,0)界\n"
            + "[18000,3000](18000,500,0)Good (18500,500,0)evening\n"
        let karaokeRows = LyricsPreviewText.attachingKaraoke(
            LyricsPreviewText.rows(lyrics: karaokeLRC, translation: ""), lyrics: karaokeLRC, yrc: karaokeYRC)
        expectEqual(karaokeRows.map(\.text), ["Hello world", "你好 世界", "Good night"], "候选逐字: 挂逐字段不改行")
        let wordRows = LyricsPreviewText.rows(lyrics: karaokeLRC, yrc: karaokeYRC, translation: "")
        let wordKaraoke = LyricsPreviewText.attachingKaraoke(wordRows, lyrics: karaokeLRC, yrc: karaokeYRC)
        expectEqual(wordKaraoke.map { $0.karaoke?.first?.startMs }, wordRows.map(\.timeMs), "候选逐字: 行取自逐字那份时每行都挂上,从行首染起")
        // 歌词管理的预览交逐字轨:行首时间跟播放换句、跟逐句编辑写的是同一份,译文照样挂得上。
        let played = LyricsPreviewText.rows(lyrics: karaokeLRC, yrc: karaokeYRC, translation: "[00:14.00]Hello, world\n")
        let playback = LyricsSyncEngine()
        playback.load(lyrics: karaokeLRC, lyricsTr: "", lyricsRoma: "", lyricsYRC: karaokeYRC)
        expectEqual(played.map(\.timeMs), [10000, 13650, 18000], "预览行首: 有逐字歌词就用逐字的时间")
        expectEqual(played.map(\.timeMs), playback.allLines(idPrefix: "").map { Optional($0.timeMs) }, "预览行首: 跟播放时换句的时间一样")
        expectEqual(played.map(\.timeMs), LyricsEditableLines(body: LyricsWordTimingEdit.editableText(yrc: karaokeYRC)).lines
            .filter { !$0.isBlank }.map(\.timesMs.first), "预览行首: 跟逐句编辑里写的一样")
        expectEqual(played.map(\.translation), [nil, "Hello, world", nil], "预览行首: 译文按内容挂到逐字那一句下面")
        let managerView = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"), encoding: .utf8)) ?? ""
        expectEqual([sourceCount(managerView, "LyricsPreviewText.rows(lyrics: lyrics, yrc: yrc, translation: tr,"),
                     sourceCount(managerView, "LyricsPreviewText.rows("),
                     sourceCount(managerView, "refreshPreviewRows(key: key, summary: summary, lyrics: loadedLyrics, yrc: loadedYRC,"),
                     sourceCount(managerView, "refreshPreviewRows(key: key, summary: summary, lyrics: d.lyrics, yrc: loadedYRC,")], [2, 2, 2, 1],
                    "预览行首(契约): 歌词管理两份预览行都交逐字轨")
        expectEqual(karaokeRows.first?.karaoke?.map(\.startMs), [10000, 10500], "候选逐字: 字对得上的那一句挂上逐字段")
        expectEqual(karaokeRows.dropFirst().first?.karaoke?.map(\.text), ["你", "好 ", "世", "界"],
                    "候选逐字: 逐字句首早零点几秒也挂上,段按预览的正文切")
        expectEqual(karaokeRows.last?.karaoke == nil, true, "候选逐字: 两份写法不同的那句不挂,整行高亮")
        expectEqual(LyricsPreviewText.attachingKaraoke(LyricsPreviewText.rows(lyrics: karaokeLRC, translation: ""),
                                                       lyrics: karaokeLRC, yrc: "").allSatisfy { $0.karaoke == nil },
                    true, "候选逐字: 没有逐字轨就都不挂")
        expectEqual(LyricsPreviewText.mayHaveRomanization("こんにちは", scripts: [.japanese]), true, "读音能不能点: 假名")
        expectEqual(LyricsPreviewText.mayHaveRomanization("안녕", scripts: [.japanese]), false, "读音能不能点: 没开韩文就不算谚文")
        expectEqual(LyricsPreviewText.mayHaveRomanization("Hello", scripts: .default), false, "读音能不能点: 拉丁字母")
        let rows = LyricsPreviewText.rows(lyrics: "[00:01.00]こんにちは\n[00:03.00]さようなら", translation: "",
                                          romanization: "[00:01.00]konnichiwa\n[00:03.00]sayounara",
                                          romanizationScripts: [.japanese])
        expectEqual(rows.map(\.romanization), ["konnichiwa", "sayounara"], "预览读音: 缓存里存的读音挂到对应那一句")
        expectEqual(LyricsPreviewText.rows(lyrics: "[00:01.00]こんにちは", translation: "",
                                           romanization: "[00:01.00]konnichiwa").map(\.romanization),
                    [nil], "预览读音: 没传文字种类时不挂(搜索候选歌词面板)")
    }

    // ---- 歌词库备份归档(LyricsBackupArchive)----
    //
    // 这一组里最要紧的是**文件名安全**:归档是一份外来文件(别人的机器、或被人手改过),而恢复
    // 就是拿里面的名字去拼路径写文件。不挡住的话 "../../../.ssh/authorized_keys" 这种名字会把
    // 内容写到歌词目录外面去。这类洞在单元测试里几秒钟就能钉住,靠肉眼 review 极容易放过。
    do {

        // sidecar 命名:同名同时间戳,只把 -Config- 换成 -Lyrics-。
        expectEqual(A.sidecarName(forConfigName: "Lyrimuse-Config-2026-08-21-181500.json"),
                    "Lyrimuse-Lyrics-2026-08-21-181500.json.z",
                    "歌词备份: sidecar 跟配置包同名同时间戳")
        // 用户在保存面板里改过名字(认不出规律)也要给出一个确定的名字,不能返回空。
        expectEqual(A.sidecarName(forConfigName: "我的备份.json").hasSuffix(".json.z"), true,
                    "歌词备份: 认不出命名规律时也给一个确定的 sidecar 名")

        // ---- 文件名安全 ----
        expectEqual(A.sanitizedFileName("周杰伦 - 枫 - 十一月的萧邦.lrc") != nil, true,
                    "歌词备份: 正常歌词文件名放行")
        expectEqual(A.sanitizedFileName("x.tr.lrc") != nil, true, "歌词备份: 译文后缀放行")
        expectEqual(A.sanitizedFileName("x.roma.lrc") != nil, true, "歌词备份: 罗马音后缀放行")
        expectEqual(A.sanitizedFileName("x.yrc") != nil, true, "歌词备份: 逐字后缀放行")
        // 目录穿越:三种形态都必须挡住。
        expectEqual(A.sanitizedFileName("../../.ssh/authorized_keys.lrc"), nil,
                    "歌词备份: 带 ../ 的名字一律拒收")
        expectEqual(A.sanitizedFileName("sub/dir/x.lrc"), nil, "歌词备份: 带路径分隔符的拒收")
        // 名字里含 `..` **不再**拒收 —— 实测:专辑名以句点结尾(陶喆《I'm O.K.》、
        // Wale《everything is a lot.》)导出的文件名天然长这样,那一版规则把它们**静默**踢出
        // 备份,一次漏掉 23 个文件而界面上什么都看不到。`..` 只有作为完整路径分量才危险,而带
        // 分隔符的名字上面那条已经拒了。
        expectEqual(A.sanitizedFileName("陶喆 - 天天 - I'm O.K..yrc") != nil, true,
                    "歌词备份: 专辑名以句点结尾的文件名必须放行(实测漏备份 23 个)")
        expectEqual(A.sanitizedFileName("Wale - Watching Us - everything is a lot..lrc") != nil, true,
                    "歌词备份: 同上,英文专辑名以句点结尾")
        expectEqual(A.sanitizedFileName("a..b.lrc") != nil, true, "歌词备份: 中间含 .. 的普通名字放行")
        // 但 `..` 作为完整分量、或以点开头的,照旧拒收。
        expectEqual(A.sanitizedFileName("..lrc"), nil, "歌词备份: 以点开头的照旧拒收")
        expectEqual(A.sanitizedFileName("\\tmp\\x.lrc"), nil, "歌词备份: 反斜杠也算路径分隔符")
        expectEqual(A.sanitizedFileName(".hidden.lrc"), nil, "歌词备份: 隐藏文件拒收")
        // 后缀白名单:歌词备份里不该有别的东西。
        expectEqual(A.sanitizedFileName("payload.sh"), nil, "歌词备份: 非歌词后缀拒收")
        expectEqual(A.sanitizedFileName("x.lrc.sh"), nil, "歌词备份: 后缀要在结尾,不能只是出现过")
        expectEqual(A.sanitizedFileName(""), nil, "歌词备份: 空名字拒收")
        // 单个文件名的文件系统上限,超了写入本来就会失败,提前挡掉。
        expectEqual(A.sanitizedFileName(String(repeating: "a", count: 260) + ".lrc"), nil,
                    "歌词备份: 超长名字拒收")

        // ---- 恢复的账 ----
        let plan = A.plan(incoming: ["a.lrc", "b.yrc", "../evil.lrc", "c.lrc"],
                          existing: ["a.lrc", "z.lrc"])
        expectEqual(plan.added, ["b.yrc", "c.lrc"], "歌词备份: 目标目录没有的算新增")
        expectEqual(plan.overwritten, ["a.lrc"], "歌词备份: 已存在的算覆盖(恢复就是要盖)")
        expectEqual(plan.rejected, ["../evil.lrc"], "歌词备份: 不安全的名字进拒收账")
        // 目标目录里本来就有、而归档里没有的(z.lrc)一个都不许动 —— 恢复只写不删。
        expectEqual(plan.added.contains("z.lrc") || plan.overwritten.contains("z.lrc"), false,
                    "歌词备份: 归档里没有的本机文件不受影响(只写不删)")
        // 顺序稳定:同一份归档两次恢复的账要一样(字典遍历顺序不稳,plan 内部排过序)。
        let again = A.plan(incoming: ["c.lrc", "../evil.lrc", "b.yrc", "a.lrc"],
                           existing: ["a.lrc", "z.lrc"])
        expectEqual(again, plan, "歌词备份: 输入顺序不影响结果")

        // ---- 落盘前的最后一道闸(restoreTarget)----
        // 不依赖名字规则:这里直接喂 sanitizedFileName 会拒掉的名字,确认第二道自己也挡得住。
        let lyricsDir = URL(fileURLWithPath: "/Users/nobody/lyrimuse-restore-test/lyrics", isDirectory: true)
        let dirPath = lyricsDir.standardizedFileURL.path
        expectEqual(A.restoreTarget(named: "a.lrc", in: lyricsDir)?.path, dirPath + "/a.lrc", "歌词备份落盘: 普通名字落在歌词目录下")
        expectEqual(A.restoreTarget(named: "陶喆 - 天天 - I'm O.K..yrc", in: lyricsDir)?.path,
                    dirPath + "/陶喆 - 天天 - I'm O.K..yrc", "歌词备份落盘: 名字里带 .. 但不是路径分量的照常落盘")
        expectEqual(A.restoreTarget(named: "sub/../a.lrc", in: lyricsDir)?.path, dirPath + "/a.lrc",
                    "歌词备份落盘: 绕一圈仍在歌词目录里的按解析后的位置落")
        for bad in ["../evil.lrc", "x/../../evil.lrc", "../../../.ssh/authorized_keys", "sub/a.lrc", "", "."] {
            expectEqual(A.restoreTarget(named: bad, in: lyricsDir) == nil, true, "歌词备份落盘: 拒绝 \"\(bad)\"(解析后不在歌词目录本层)")
        }
        let plainDir = URL(fileURLWithPath: "/Users/nobody/lyrimuse-restore-test/lyrics")
        expectEqual(A.restoreTarget(named: "a.lrc", in: plainDir)?.path, dirPath + "/a.lrc", "歌词备份落盘: 目录 URL 不带结尾斜杠也一样")
        let dottedDir = URL(fileURLWithPath: "/Users/nobody/lyrimuse-restore-test/x/../lyrics", isDirectory: true)
        expectEqual(A.restoreTarget(named: "a.lrc", in: dottedDir)?.path, dirPath + "/a.lrc",
                    "歌词备份落盘: 用户自定义目录本身带 .. 时按解析后的目录比")

        // ---- 磁盘格式契约 ----
        //
        // 字段名一改,旧机器导出的包在新版本上就解不出来 —— 而且是**静默**的:decode 失败只表现为
        // "这份备份不带歌词",用户不会收到任何报错,几千首歌的歌词和校正值就这么没跟过来。所以这里
        // 对**压缩后再解出来的 JSON 原文**断言字段名(照 pins 文件那条跨语言契约断言的范式)。
        let payload = A.Payload(at: "2026-08-21T10:00:00Z", device: "Mac",
                                files: ["周杰伦 - 枫.lrc": "[00:01.00]枫"],
                                pins: ["周杰伦|枫|十一月的萧邦": 1787296579])
        guard let archived = A.encode(payload) else {
            expectEqual(true, false, "歌词备份: encode 不该失败")
            exit(1)
        }
        // 压缩过的:zlib 头是 0x78,而明文 JSON 第一个字节是 '{'。
        expectEqual(archived.first != UInt8(ascii: "{"), true, "歌词备份: 归档是压缩过的")
        let plain = String(data: (try! (archived as NSData).decompressed(using: .zlib)) as Data,
                           encoding: .utf8) ?? ""
        for field in ["\"v\"", "\"at\"", "\"device\"", "\"files\"", "\"pins\""] {
            expectEqual(plain.contains(field), true, "歌词备份: 落盘 JSON 带 \(field) 字段")
        }
        // 往返不丢内容(尤其歌词正文里的换行和头部标签)。
        expectEqual(A.decode(archived), payload, "歌词备份: 压缩往返内容不变")
        // 明文 JSON 也要认 —— 手改过的包、或将来改成不压缩,都还能读出来。
        let raw = try! JSONEncoder().encode(payload)
        expectEqual(A.decode(raw), payload, "歌词备份: 未压缩的归档同样能读")
        // 完全不是归档的数据不能崩,返回 nil。
        expectEqual(A.decode(Data("not an archive".utf8)) == nil, true, "歌词备份: 垃圾数据返回 nil")
        // 加密的 .qrc / .krc 不是文本,按字节放在 bin 里,往返不变;没有 bin 的旧包照样解。
        let withBin = A.Payload(at: "2026-10-24T00:00:00Z", device: "Mac", files: ["a.lrc": "[00:01.00]x"], pins: [:],
                                bin: ["a.qrc": Data([0x98, 0x25, 0xb0, 0x00, 0xff])])
        expectEqual(A.encode(withBin).flatMap(A.decode), withBin, "歌词备份: 二进制歌词文件往返不变")
        expectEqual(A.decode(try! JSONEncoder().encode(payload))?.bin == nil, true, "歌词备份: 没有 bin 的旧包照样解")
        expectEqual(A.sanitizedFileName("周杰伦 - 枫.qrc"), "周杰伦 - 枫.qrc", "歌词备份: 各种逐字格式的文件都收")
        expectEqual(A.sanitizedFileName("周杰伦 - 枫.enhanced.lrc"), "周杰伦 - 枫.enhanced.lrc", "歌词备份: 增强 LRC 的文件也收")

        // ---- enrich 缓存的非歌词字段(meta)----
        //
        // 实测撞上的那个 bug:「在另外电脑导入了配置,但是并没有把歌曲的决策解析给带过来」。
        // 根因是这份 sidecar 此前只带 `lyrics/` 文件族(六个歌词字段),而决策存档
        // (lyrics_decision)、手点「采纳为静态文本」(plain_lyrics)、手动选定凭据
        // (manual_pick_sha)、打分版本(lyrics_scoring_version)全在 enrich 缓存里、不在任何备份里。
        // 见 LyricsBackupArchive 头注。

        // 这六个名字必须跟引擎侧 enrichEntry 的 json tag 一字不差。对不上的失效方式是
        // **静默**的:多带的字段会在恢复时盖掉刚从文件导进去的正文,少带的永远不会被搬走。
        expectEqual(A.lyricFieldKeys,
                    ["lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc", "lyrics_source", "manual_lyrics"],
                    "歌词备份 meta: 剥掉的六个字段名跟引擎的 json tag 对齐")

        // 剥离:六个歌词字段一个不留,其余原样保留(含嵌套对象)。
        let cacheJSON = """
        {
          "周杰伦|枫|十一月的萧邦": {
            "lyrics": "[00:01.00]正文", "lyrics_tr": "译文", "lyrics_roma": "读音",
            "lyrics_yrc": "逐字", "lyrics_source": "netease", "manual_lyrics": true,
            "lyrics_decision": {"winner": "netease", "path": "rescore"},
            "lyrics_scoring_version": 9, "canonical_artist": "周杰伦", "plain_lyrics": "纯文本"
          },
          "只有歌词的条目|x|y": {"lyrics": "[00:01.00]只有正文", "lyrics_source": "qq"}
        }
        """
        guard let strippedData = A.strippedMeta(fromCacheJSON: Data(cacheJSON.utf8)),
              let strippedRoot = try? JSONSerialization.jsonObject(with: strippedData) as? [String: Any]
        else {
            expectEqual(true, false, "歌词备份 meta: strippedMeta 不该失败")
            exit(1)
        }
        let strippedEntry = strippedRoot["周杰伦|枫|十一月的萧邦"] as? [String: Any] ?? [:]
        for field in A.lyricFieldKeys {
            expectEqual(strippedEntry[field] == nil, true, "歌词备份 meta: \(field) 必须被剥掉")
        }
        expectEqual(strippedEntry["lyrics_scoring_version"] as? Int, 9,
                    "歌词备份 meta: 打分版本要带走(丢了会把全库排进重新打分队列)")
        expectEqual(strippedEntry["canonical_artist"] as? String, "周杰伦",
                    "歌词备份 meta: 统一歌手名要带走")
        expectEqual(strippedEntry["plain_lyrics"] as? String, "纯文本",
                    "歌词备份 meta: 纯文本采纳要带走(它压根没有导出文件,此前 100% 丢失)")
        expectEqual((strippedEntry["lyrics_decision"] as? [String: Any])?["winner"] as? String, "netease",
                    "歌词备份 meta: 决策存档整块带走(历史快照,重新解析补不回来)")
        // 剥完只剩空壳的条目不该占位置 —— 它没有任何值得搬的东西。
        expectEqual(strippedRoot["只有歌词的条目|x|y"] == nil, true,
                    "歌词备份 meta: 剥完为空的条目整条丢掉")
        // 不是缓存 JSON、或者缓存是空的,返回 nil 让调用方把 meta 留空(而不是塞一个空对象)。
        expectEqual(A.strippedMeta(fromCacheJSON: Data("不是 JSON".utf8)) == nil, true,
                    "歌词备份 meta: 垃圾输入返回 nil")
        expectEqual(A.strippedMeta(fromCacheJSON: Data("{}".utf8)) == nil, true,
                    "歌词备份 meta: 空缓存返回 nil")

        // 磁盘格式契约:带 meta 的包,字段名和往返都要钉住。
        let metaPayload = A.Payload(at: "2026-09-02T03:00:00Z", device: "Mac",
                                    files: ["a.lrc": "[00:01.00]a"],
                                    pins: [:], meta: strippedData)
        guard let metaArchived = A.encode(metaPayload) else {
            expectEqual(true, false, "歌词备份 meta: encode 不该失败")
            exit(1)
        }
        let metaPlain = String(data: (try! (metaArchived as NSData).decompressed(using: .zlib)) as Data,
                               encoding: .utf8) ?? ""
        expectEqual(metaPlain.contains("\"meta\""), true, "歌词备份 meta: 落盘 JSON 带 \"meta\" 字段")
        expectEqual(A.decode(metaArchived), metaPayload, "歌词备份 meta: 压缩往返内容不变")
        expectEqual(A.decode(metaArchived)?.meta, strippedData, "歌词备份 meta: 字节逐位还原")

        // 两个方向都能互读,所以不需要迁移代码:
        //  - v1 老包在这一版解出来 meta == nil(可选字段缺省);
        //  - v2 新包在只认 v1 的旧版本上,meta 作为未知字段被忽略、歌词部分照常恢复。
        expectEqual(A.payloadVersion, 2, "歌词备份: 载荷版本 2(多了 meta)")
        let v1JSON = """
        {"v":1,"at":"2026-08-21T10:00:00Z","device":"Old","files":{"a.lrc":"x"},"pins":{}}
        """
        let v1Decoded = A.decode(Data(v1JSON.utf8))
        expectEqual(v1Decoded?.files["a.lrc"], "x", "歌词备份 meta: v1 老包照样能解出歌词")
        expectEqual(v1Decoded?.meta == nil, true, "歌词备份 meta: v1 老包解出来 meta 为空")
    }

    // ---- 「解析决策」各源回话分四类(DecisionSourceReplies)----
    do {
        let enabled = ["qq", "netease", "lrclib", "kugou", "migu"]
        let recorded = DecisionSourceReplies(responded: ["qq"], skipped: ["kugou", "migu"], empty: ["migu", "gone", "netease"],
                                             unanswered: ["lrclib"], enabled: enabled)
        expectEqual(recorded.empty, ["netease", "migu", "gone"], "各源回话: 正常答了没有的单列,按用户的先后、关掉的排后面")
        expectEqual(recorded.unanswered, ["lrclib"], "各源回话: 未应答只有没问成的")
        expectEqual(recorded.skipped, ["kugou"], "各源回话: 原名问成、换写法才被跳过的不算跳过")
        expectEqual(recorded.asked, 5, "各源回话: 分母 = 三类之和")
        let legacy = DecisionSourceReplies(responded: ["qq"], skipped: ["kugou"], empty: nil, unanswered: nil, enabled: enabled)
        expectEqual(legacy.unanswered, [], "各源回话: 老判决没有逐源记录,不断言未应答")
        expectEqual(legacy.empty, ["netease", "lrclib", "migu"], "各源回话: 老判决减出来的归「未返回候选」")
        expectEqual(DecisionSourceReplies(responded: nil, skipped: nil, empty: nil, unanswered: nil, enabled: enabled).isListable, false,
                    "各源回话: 老判决一个候选都没有时不列")
        expectEqual(DecisionSourceReplies(responded: nil, skipped: nil, empty: ["qq"], unanswered: nil, enabled: enabled).isListable, true,
                    "各源回话: 有逐源记录、没有候选时照列")
    }

    // ---- 判决记录的候选明细旁路文件(DecisionSidecar,引擎 decisionstore.go 同一套约定)----
    do {
        // 文件名逐字节跟引擎一致:sha256(key) 前 16 字节小写十六进制(期望值由 Python hashlib 独立算出)。
        expectEqual(DecisionSidecar.fileName(forKey: "王子|Purple Rain|"), "55248cfcc659699af70190eca1ba1e17.json",
                    "判决旁路: 文件名 = sha256(key) 前 32 位十六进制 + .json")
        let slot: [String: Any] = ["path": "first-resolve", "decided_at": NSNumber(value: 100),
                                   "scoring_version": NSNumber(value: 23), "winner": "kugou",
                                   "details_external": true]
        let details: [String: Any] = ["path": "first-resolve", "decided_at": NSNumber(value: 100),
                                      "scoring_version": NSNumber(value: 23), "winner": "kugou",
                                      "candidates": [["source": "kugou", "score": 1100]],
                                      "queries_tried": [["artist": "王子"]],
                                      "sources_empty": ["migu"], "sources_unanswered": ["qq"]]
        let sameRecord: [String: Any] = ["key": "k", "latest": details, "applied_same": true]
        let hydrated = DecisionSidecar.hydrate(slot, record: sameRecord)
        expectEqual((hydrated["candidates"] as? [[String: Any]])?.count, 1, "判决旁路: 指纹对得上就补回候选")
        expectEqual(hydrated["queries_tried"] != nil, true, "判决旁路: 查询词一并补回")
        expectEqual(hydrated["sources_empty"] as? [String], ["migu"], "判决旁路: 没给候选的源名单一并补回")
        expectEqual(hydrated["sources_unanswered"] as? [String], ["qq"], "判决旁路: 没问成的源名单一并补回")
        expectEqual(hydrated["details_external"] == nil, true, "判决旁路: 补回来之后去掉「明细在外面」标记")

        var otherRound = slot
        otherRound["decided_at"] = NSNumber(value: 999)
        let untouched = DecisionSidecar.hydrate(otherRound, record: sameRecord)
        expectEqual(untouched["candidates"] == nil, true, "判决旁路: 指纹对不上绝不拿别的轮次的候选来配")
        expectEqual(untouched["details_external"] as? Bool, true, "判决旁路: 补不回来时标记保留,弹窗据此显示「明细缺失」")

        // applied 槽单独存(一轮没被采纳的升级评估只换了 latest)时,按指纹找到 applied 那份。
        var upgrade = details
        upgrade["path"] = "upgrade"; upgrade["decided_at"] = NSNumber(value: 200)
        let splitRecord: [String: Any] = ["key": "k", "latest": upgrade, "applied": details]
        expectEqual((DecisionSidecar.hydrate(slot, record: splitRecord)["candidates"] as? [[String: Any]])?.count, 1,
                    "判决旁路: 两槽分开存时按指纹找到对应那份")

        // 本来就带候选(老条目 / 还没被拆过)原样返回;winner 缺失按空串比(引擎 omitempty)。
        var inline = slot
        inline["candidates"] = [["source": "qq", "score": 1]]
        expectEqual((DecisionSidecar.hydrate(inline, record: sameRecord)["candidates"] as? [[String: Any]])?.first?["source"] as? String,
                    "qq", "判决旁路: 已带候选的不动")
        var a = slot; a.removeValue(forKey: "winner")
        var b = details; b.removeValue(forKey: "winner")
        expectEqual(DecisionSidecar.sameFingerprint(a, b), true, "判决旁路: 缺失的 winner 按空串比")
        var revised = details
        revised["scoring_revision"] = NSNumber(value: 1)
        expectEqual(DecisionSidecar.sameFingerprint(slot, revised), false, "判决旁路: 打分修订号不同算另一轮")

        // 两槽相同时盘上只有 lyrics_decision + 标记;applied 那一槽在就以它为准。
        let compact: [String: Any] = ["lyrics_decision": slot, "lyrics_decision_applied_same": true]
        expectEqual((DecisionSidecar.appliedSlot(of: compact) as? [String: Any])?["winner"] as? String, "kugou",
                    "判决两槽: 标记在、applied 不在时取 lyrics_decision")
        let explicit: [String: Any] = ["lyrics_decision": upgrade, "lyrics_decision_applied": slot,
                                       "lyrics_decision_applied_same": true]
        expectEqual((DecisionSidecar.appliedSlot(of: explicit) as? [String: Any])?["path"] as? String, "first-resolve",
                    "判决两槽: applied 那一槽在就以它为准")
        expectEqual(DecisionSidecar.appliedSlot(of: ["lyrics_decision": slot]) == nil, true,
                    "判决两槽: 没有标记也没有 applied 就是没有")
    }

    // ---- 「重新自动匹配」的通道与结论(LyricsRematch)----
    //
    // 换不换、写什么都在引擎(lyricsrematch.go,Go 单测覆盖);这里钉 App 这一侧:请求的格式、等结论的
    // 几个阶段、结论码到那一句的映射,以及两边的结论码对得上。
    do {
        // 请求:引擎的 parseLyricsRematchRequest 认 id / key / cancel 三个键。
        let start = (try? JSONSerialization.jsonObject(with: LyricsRematch.requestBody(id: "r1", key: "周杰伦|晴天|叶惠美"))) as? [String: Any] ?? [:]
        expectEqual(start["id"] as? String, "r1", "重新匹配: 请求带 id")
        expectEqual(start["key"] as? String, "周杰伦|晴天|叶惠美", "重新匹配: 请求里的缓存 key 原样")
        let stop = (try? JSONSerialization.jsonObject(with: LyricsRematch.cancelBody(id: "r1"))) as? [String: Any] ?? [:]
        expectEqual(stop["cancel"] as? Bool, true, "重新匹配: 停止请求带 cancel")
        expectEqual(stop["id"] as? String, "r1", "重新匹配: 停止请求只停那一轮")

        // 等结论的几个阶段。
        let t0 = Date(timeIntervalSince1970: 1_000)
        expectEqual(LyricsRematch.phase(id: "r1", status: nil, requestedAt: t0, now: t0.addingTimeInterval(3)), .waiting,
                    "重新匹配: 还没有状态文件 = 引擎还没接手")
        expectEqual(LyricsRematch.phase(id: "r1", status: nil, requestedAt: t0, now: t0.addingTimeInterval(LyricsRematch.pickupTimeout + 1)), .lost,
                    "重新匹配: 一直没接手就别干等")
        let previousRound = LyricsRematch.Status(id: "r0", key: "k", running: false, startedAt: 900, updatedAt: 900, finishedAt: 900,
                                     result: LyricsRematch.Conclusion(outcome: "changed"))
        expectEqual(LyricsRematch.phase(id: "r1", status: previousRound, requestedAt: t0, now: t0.addingTimeInterval(1)), .waiting,
                    "重新匹配: 状态文件里是上一轮的收据,不算这一轮的结论")
        let running = LyricsRematch.Status(id: "r1", key: "k", running: true, done: 3, total: 9, startedAt: 1_001, updatedAt: 1_002)
        expectEqual(LyricsRematch.phase(id: "r1", status: running, requestedAt: t0, now: t0.addingTimeInterval(5)),
                    .running(done: 3, total: 9), "重新匹配: 跑着时报几个源回了话")
        expectEqual(LyricsRematch.phase(id: "r1", status: running, requestedAt: t0,
                            now: Date(timeIntervalSince1970: 1_002 + LyricsRematch.stallTimeout + 1)), .lost,
                    "重新匹配: 跑着跑着没了动静(引擎退出)就别干等")
        let unchanged = LyricsRematch.Conclusion(outcome: "unchanged", winner: "qq", winnerScore: 900)
        let finished = LyricsRematch.Status(id: "r1", key: "k", running: false, startedAt: 1_001, updatedAt: 1_010, finishedAt: 1_010,
                                result: unchanged)
        expectEqual(LyricsRematch.phase(id: "r1", status: finished, requestedAt: t0, now: t0.addingTimeInterval(12)),
                    .finished(unchanged), "重新匹配: 跑完带结论")

        // 引擎写状态带 omitempty:还没有源回话时没有 done / total,跑完前没有 result —— 照样解得开。
        let bare = #"{"id":"r1","key":"k","running":true,"startedAt":1,"updatedAt":2}"#
        expectEqual((try? JSONDecoder().decode(LyricsRematch.Status.self, from: Data(bare.utf8)))?.running, true,
                    "重新匹配: 缺 omitempty 字段的状态照样解得开")

        // 结论码 → 那一句。
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "changed", winner: "qq", winnerScore: 980, textChanged: true)),
                    .filled(source: "qq", score: 980), "重新匹配: 原来没词 → 补上了")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "changed", winner: "qq", winnerScore: 980, previous: "kugou", hadLyrics: true,
                                  textChanged: true)),
                    .switched(source: "qq", score: 980, previous: "kugou"), "重新匹配: 换了来源")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "changed", winner: "qq", winnerScore: 980, previous: "qq", hadLyrics: true,
                                  timingChanged: true)),
                    .refreshed(source: "qq", score: 980, text: false, timing: true), "重新匹配: 同一个源只换了逐字")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "changed", winner: "qq", winnerScore: 980, hadLyrics: true, textChanged: true)),
                    .switched(source: "qq", score: 980, previous: ""), "重新匹配: 手改过的词(没记来源)换成冠军算换了来源")
        expectEqual(LyricsRematch.line(for: unchanged), .unchanged(source: "qq", score: 900), "重新匹配: 没换")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "not_decidable", previous: "netease", noReply: true)),
                    .notDecidable(previous: "netease", noReply: true), "重新匹配: 当前来源没应答")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "not_decidable", previous: "netease")),
                    .notDecidable(previous: "netease", noReply: false), "重新匹配: 当前来源正常答了没有这首,不说它没应答")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "not_decidable", hadLyrics: true)), .notDecidable(previous: "", noReply: false),
                    "重新匹配: 没记来源的词要全部源都应答")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "kept_word_timing", winner: "lrclib", winnerScore: 700, previous: "qq")),
                    .keptWordTiming(previous: "qq"), "重新匹配: 保住逐字")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "plain_text")), .plainText, "重新匹配: 纯文本兜底")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "offline")).tone, .empty, "重新匹配: 断网归「没搜到」那一类")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "edited")).tone, .kept, "重新匹配: 期间被改过 = 这一轮没动")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "busy")).tone, .failed, "重新匹配: 没接 = 没拿到结论那一类")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "cancelled")), .failed, "重新匹配: 被停掉 = 没拿到结论")
        expectEqual(LyricsRematch.line(for: LyricsRematch.Conclusion(outcome: "something_new")), .failed, "重新匹配: 认不出的结论码按没拿到结论说")

        // 引擎能写出的每个结论码 App 都认得(lyricsrematch.go 里 lyricsRematch* = "..." 那一组)。
        let goSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/lyricsrematch.go"), encoding: .utf8)) ?? ""
        let codePattern = try? NSRegularExpression(pattern: #"\n\tlyricsRematch\w+\s*=\s*"([a-z_]+)""#)
        let codes = (codePattern?.matches(in: goSource, range: NSRange(goSource.startIndex..., in: goSource)) ?? [])
            .compactMap { Range($0.range(at: 1), in: goSource).map { String(goSource[$0]) } }
        expectEqual(codes.count, 12, "重新匹配: 从 lyricsrematch.go 读出全部结论码(守卫自身没跑空)")
        expectEqual(codes.filter { LyricsRematch.Outcome(rawValue: $0) == nil }, [], "重新匹配: 引擎的结论码 App 都认得")

        // 自动匹配 / 全量扫库跑着时按钮置灰:引擎那时不接。
        let view = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(view.contains("rematchRunningKey != nil || rematchActivity.isRunning || fillSweepStatus?.running == true || fillSweepPending")
                    && view.contains(".disabled(rematchBlocked || editMode != .preview)"), true,
                    "重新匹配: 自动匹配 / 全量扫库跑着时按钮置灰")
    }

    // ---- 「手动选定歌词后锁定」开关的追溯判据(ManualPickLock) ----
    //
    // 这个开关打开时要把"之前手动选过的歌"一并锁成 manual_lyrics,判对判错的
    // 后果不对称:判宽了会锁住一份用户**从没选过**的内容(而且锁上之后所有自动改进都不再碰
    // 它,用户很难发现),判窄了只是开关看起来没生效。整个功能的正确性就压在 shouldFlip 上,
    // 所以它被特意从 EnrichCacheStore(App target,selftest 链不到)挪进 LyrimuseCore。
    do {
        // A / B 是**同一份词的两种排版**:B 换了全部时间戳、改成 CRLF、加了元数据标签和行尾
        // 空白、把两句挂成多时间戳、插了空行。C 换了词。
        let lyricsA = "[ti:测试]\n[00:01.00]第一句\n[00:05.00]第二句\n"
        let lyricsB = "[ar:某人]\r\n[offset:120]\r\n[00:02.34]第一句  \r\n\r\n[00:09.99][01:20.00]第二句\t\r\n"
        let lyricsC = "[00:01.00]第一句\n[00:05.00]完全不同的第二句\n"
        let sha = ManualPickLock.fingerprint(lyrics: lyricsA)

        // ---- 跨语言金标准:Go 侧 manualPickFingerprint 必须算出**一模一样**的值 ----
        //
        // 引擎的存量迁移(manualpickmigrate.go)负责把老用户的 lyrics_source_choice 转成
        // manual_pick_sha,而拿这个指纹去比对的是这边的 shouldFlip。两边漂开的后果是**静默**的:
        // 老用户打开开关一首都锁不上,缓存里的指纹看上去还完全正常。Go 侧
        // TestManualPickFingerprintMatchesSwift 钉着同样的输入和期望值。值由独立的第三方实现
        // (Python hashlib)算出。
        expectEqual(sha, "13ec24ce7207", "手动选定锁: 指纹与 Go 侧金标准一致")

        // 这条是**核心不变量**。指纹**不能**对 lyrics+YRC 的原始字节取,
        // 而引擎启动时的规范化(migrateYRCWhitespaceTokens 重排逐字词条、
        // migrateLyricTimelines 重挂行时间轴)会在采纳后**几秒内**改写内容 —— 指纹当场失配,
        // 开关一首都锁不上,而且完全静默。实测抓到的那条:阿肆《浮光掠影》,lyrics 一字节没变、
        // YRC 被重排,留痕 3c4fe3efb6e8 vs 当前 6625fc9d1d36。
        // 根因是把问题定义错了:要回答的是"自动路径有没有把用户选的那份**换掉**",不是"字节有
        // 没有变" —— 规范化不是替换。
        expectEqual(ManualPickLock.fingerprint(lyrics: lyricsB), sha,
                    "手动选定锁: 重排时间轴/换行/空白/元数据都不改变指纹(否则引擎启动时的规范化会让开关静默失效)")
        expectEqual(ManualPickLock.fingerprint(lyrics: lyricsC) == sha, false,
                    "手动选定锁: 词变了要判成『已被换掉』")
        expectEqual(ManualPickLock.canonicalLyrics(lyricsA), "第一句\n第二句",
                    "手动选定锁: 归一化只留词")
        expectEqual(ManualPickLock.fingerprint(lyrics: "[ti:只有元数据]\n\n"), "",
                    "手动选定锁: 归一化后没有词 = 没有留痕(空串,不是空串的哈希)")
        expectEqual(ManualPickLock.fingerprint(lyrics: ""), "", "手动选定锁: 空正文给空串")
        expectEqual(sha.count, 12, "手动选定锁: 指纹取 12 位十六进制")

        // 正常路径:用户选过、内容还是那份、当前没锁 → 开关打开时要锁上。
        expectEqual(ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsA,
                                              isLocked: false, locking: true), true,
                    "手动选定锁: 选过+内容没变+没锁 → 打开开关时锁上")
        // 排版被规范化过的同一份词,同样要能锁上 —— 这才是真机上的常态。
        expectEqual(ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsB,
                                              isLocked: false, locking: true), true,
                    "手动选定锁: 引擎规范化过排版之后仍然锁得上")
        // 已经是目标状态的不重复计数(否则"已锁定 N 首"会虚高)。
        expectEqual(ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsA,
                                              isLocked: true, locking: true), false,
                    "手动选定锁: 已经锁着的不再计进本次改动")
        expectEqual(ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsA,
                                              isLocked: true, locking: false), true,
                    "手动选定锁: 关掉开关时,因它而锁的要能解开")

        // 内容被真正换掉(词变了)时**必须不锁**,否则锁的是一份用户从没选过的内容。
        expectEqual(ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsC,
                                              isLocked: false, locking: true), false,
                    "手动选定锁: 内容已被自动换掉 → 绝不锁(锁的会是用户没选过的东西)")
        // 没留痕的歌一律不碰 —— 手改正文产生的 manual_lyrics 就落在这一支,关开关时不该被解开。
        expectEqual(ManualPickLock.shouldFlip(sha: nil, lyrics: lyricsA,
                                              isLocked: true, locking: false), false,
                    "手动选定锁: 没有 manual_pick_sha(如手改正文锁的)→ 关开关时不解它")
        expectEqual(ManualPickLock.shouldFlip(sha: "", lyrics: lyricsA,
                                              isLocked: true, locking: false), false,
                    "手动选定锁: 空指纹跟没有指纹同等对待")

        // ---- 三态分类:界面靠它把"一首都没动"说成人话 ----
        //
        // 三种"0 首"对用户是完全不同的三件事,不能压成一个 Bool 再静默返回。
        expectEqual(ManualPickLock.state(sha: nil, lyrics: lyricsA), .neverPicked,
                    "手动选定锁三态: 没留痕 = 从没手动选过")
        expectEqual(ManualPickLock.state(sha: "", lyrics: lyricsA), .neverPicked,
                    "手动选定锁三态: 空留痕同等对待")
        expectEqual(ManualPickLock.state(sha: sha, lyrics: lyricsB), .original,
                    "手动选定锁三态: 只是排版被规范化 = 还是当初选的那一份")
        expectEqual(ManualPickLock.state(sha: sha, lyrics: lyricsC), .replaced,
                    "手动选定锁三态: 词变了 = 已被换掉(要跟「从没选过」区分开说)")
        // shouldFlip 必须就是"三态里的 original + 状态相反",不能两处各判各的。
        for locked in [true, false] {
            for locking in [true, false] {
                expectEqual(
                    ManualPickLock.shouldFlip(sha: sha, lyrics: lyricsA,
                                              isLocked: locked, locking: locking),
                    ManualPickLock.state(sha: sha, lyrics: lyricsA) == .original
                        && locked != locking,
                    "手动选定锁: shouldFlip 与三态判定一致(locked=\(locked) locking=\(locking))")
            }
        }

        // ---- 「当前使用」挂的手动选定标记 ----
        expectEqual(ManualPickLock.mark(sha: sha, lyrics: lyricsB, manualLyrics: false), .picked,
                    "手动选定标记: 排版被规范化后仍标手动选定")
        expectEqual(ManualPickLock.mark(sha: sha, lyrics: lyricsA, manualLyrics: true), .pickedLocked,
                    "手动选定标记: 采纳时锁定的标「已锁定」")
        expectEqual(ManualPickLock.mark(sha: sha, lyrics: lyricsC, manualLyrics: true), .none,
                    "手动选定标记: 词已被换掉 → 不标(哪怕 manual_lyrics 为真)")
        expectEqual(ManualPickLock.mark(sha: nil, lyrics: lyricsA, manualLyrics: true), .none,
                    "手动选定标记: 手改正文锁的(没有指纹)不标手动选定")
    }

    // ---- 列表那张表格:选中、右键菜单按行号和 key 互换(LyricsManagerListTable,见 11 章决策 170) ----
    do {
        // 分组时的一张表:0 组头、1 a、2 b、3 组头、4 c。
        let table: [String?] = [nil, "a", "b", nil, "c"]
        let key: (Int) -> String? = { table.indices.contains($0) ? table[$0] : nil }
        expectEqual(LyricsManagerListTable.rows(of: ["c", "a"], count: table.count, key: key), IndexSet([1, 4]),
                    "列表表格: 选中按 key 换算成行号,屏幕外的行也对得上")
        expectEqual(LyricsManagerListTable.rows(of: ["gone"], count: table.count, key: key), IndexSet(),
                    "列表表格: 不在列表里的 key 没有行(筛掉的选中不画)")
        expectEqual(LyricsManagerListTable.rows(of: [], count: table.count, key: key), IndexSet(), "列表表格: 没选中就没有行")
        expectEqual(LyricsManagerListTable.keys(atRows: IndexSet([0, 1, 3, 4, 9]), key: key), ["a", "c"],
                    "列表表格: 表格报上来的行换回 key,组头和越界的行不算")
        expectEqual(LyricsManagerListTable.menuKeys(clickedRow: 2, selectedRows: IndexSet([1, 2, 4]), key: key), ["a", "b", "c"],
                    "列表表格: 右键点在选中区里,菜单作用于整个选区")
        expectEqual(LyricsManagerListTable.menuKeys(clickedRow: 4, selectedRows: IndexSet([1, 2]), key: key), ["c"],
                    "列表表格: 右键点在没选中的歌上,菜单只作用于那一首")
        expectEqual(LyricsManagerListTable.menuKeys(clickedRow: -1, selectedRows: IndexSet([1, 2]), key: key), [],
                    "列表表格: 右键点在空白处,菜单作用于空集(只给「全选」)")
        expectEqual(LyricsManagerListTable.menuKeys(clickedRow: 3, selectedRows: IndexSet([1, 2]), key: key), [],
                    "列表表格: 右键点在组头上,菜单作用于空集")
        expectEqual(LyricsManagerListTable.rightClickSelection(clickedRow: 4, selectedRows: IndexSet([1, 2]), mayMoveSelection: true,
                                                               key: key), IndexSet([4]),
                    "列表表格: 右键点在没选中的歌上,选中先收到那一行")
        expectEqual(LyricsManagerListTable.rightClickSelection(clickedRow: 4, selectedRows: IndexSet(), mayMoveSelection: true,
                                                               key: key), IndexSet([4]),
                    "列表表格: 什么都没选时右键点一首,选中那一首")
        expectEqual([LyricsManagerListTable.rightClickSelection(clickedRow: 2, selectedRows: IndexSet([1, 2]), mayMoveSelection: true,
                                                                key: key),
                     LyricsManagerListTable.rightClickSelection(clickedRow: -1, selectedRows: IndexSet([1]), mayMoveSelection: true,
                                                                key: key),
                     LyricsManagerListTable.rightClickSelection(clickedRow: 3, selectedRows: IndexSet([1]), mayMoveSelection: true,
                                                                key: key),
                     LyricsManagerListTable.rightClickSelection(clickedRow: 9, selectedRows: IndexSet([1]), mayMoveSelection: true,
                                                                key: key),
                     LyricsManagerListTable.rightClickSelection(clickedRow: 4, selectedRows: IndexSet([1]), mayMoveSelection: false,
                                                                key: key)],
                    [nil, nil, nil, nil, nil],
                    "列表表格: 右键点在选中区里、空白处、组头、越界,或有没保存的修改时,选中不动")
        expectEqual([LyricsManagerListTable.selectionMatches(["a", "c"], selectedRows: IndexSet([1, 4]), key: key),
                     LyricsManagerListTable.selectionMatches([], selectedRows: IndexSet(), key: key)],
                    [true, true], "列表表格: 表格上选中的恰好就是这几首,写回选中不用整表换算")
        expectEqual([LyricsManagerListTable.selectionMatches(["a"], selectedRows: IndexSet([1, 4]), key: key),
                     LyricsManagerListTable.selectionMatches(["a", "c"], selectedRows: IndexSet([1]), key: key),
                     LyricsManagerListTable.selectionMatches(["a", "b"], selectedRows: IndexSet([1, 4]), key: key),
                     LyricsManagerListTable.selectionMatches(["a"], selectedRows: IndexSet([0, 1]), key: key)],
                    [false, false, false, false],
                    "列表表格: 多一行、少一首、换了一首、多选中了组头,都要整表换算")
        // 选中跟过去之后菜单按新的选中建:作用于那一首。
        let moved = LyricsManagerListTable.rightClickSelection(clickedRow: 4, selectedRows: IndexSet([1, 2]), mayMoveSelection: true,
                                                               key: key) ?? IndexSet([1, 2])
        expectEqual(LyricsManagerListTable.menuKeys(clickedRow: 4, selectedRows: moved, key: key), ["c"],
                    "列表表格: 选中跟到右键那一行后,菜单作用于那一首")
        expectEqual([LyricsManagerListTable.refresh(sameData: false, rowInputsChanged: false),
                     LyricsManagerListTable.refresh(sameData: false, rowInputsChanged: true),
                     LyricsManagerListTable.refresh(sameData: true, rowInputsChanged: true),
                     LyricsManagerListTable.refresh(sameData: true, rowInputsChanged: false)],
                    [.reload, .reload, .visibleRows, .none],
                    "列表表格: 换了一份数据整表重载,只是行上的字变了重画屏上的行,都没变不动")
    }

    // ---- LyricsSortOrder(「歌词管理」列表排序) ----
    // 「仅无歌词」筛选 + 「更新时间新到旧」排序时,列表可能看着纹丝不动、还是默认的
    // 歌手字母序。根因不是比较器写错,是**这批数据让排序无从下手**——没歌词的条目按定义
    // 没有导出歌词文件,`lyricsUpdatedAt` 全是 nil,于是整屏落进同一个"无时间戳"桶、
    // 全部由 (歌手,专辑,歌名) 这个平局键决定顺序,而那恰好就是默认排序。
    // 「来源」两档同样:那一屏可能 lyrics_source 全为空。
    // 修法是给这两个尾块一个真实的组内次级键(`resolvedAt`,缓存里的 ts)。下面最后两条
    // 断言直接钉的就是这个 bug 本身。
    do {
        func k(
            _ title: String,
            artist: String = "aa",
            album: String = "al",
            source: String = "",
            updated: Double? = nil,
            resolved: Double? = nil,
            responded: Int = 0
        ) -> LyricsSortKey {
            LyricsSortKey(
                normPrimaryArtist: artist,
                normAlbum: album,
                title: title,
                searchTitleLower: title.lowercased(),
                sourceDisplayName: source.isEmpty ? "无来源" : source,
                hasSource: !source.isEmpty,
                lyricsUpdatedAt: updated.map { Date(timeIntervalSince1970: $0) },
                resolvedAt: resolved.map { Date(timeIntervalSince1970: $0) },
                sourcesRespondedCount: responded
            )
        }
        func order(_ keys: [LyricsSortKey], _ o: LyricsSortOrder) -> [String] {
            keys.sorted { o.less($0, $1) }.map(\.title)
        }

        // —— 基本档位:点名的字段随升降序反转,平局键恒按升序 ——
        let byName = [
            k("c", artist: "b", album: "a2"),
            k("a", artist: "a", album: "a1"),
            k("b", artist: "a", album: "a1"),
        ]
        expectEqual(order(byName, .defaultOrder), ["a", "b", "c"], "排序: 默认 = (歌手,专辑,歌名)")
        expectEqual(order(byName, .title(ascending: true)), ["a", "b", "c"], "排序: 歌名 A→Z")
        expectEqual(order(byName, .title(ascending: false)), ["c", "b", "a"], "排序: 歌名 Z→A")
        expectEqual(order(byName, .artist(ascending: false)), ["c", "a", "b"], "排序: 歌手 Z→A —— 歌手降序,同歌手内仍按 (专辑,歌名) 升序断平局")
        expectEqual(order(byName, .album(ascending: false)), ["c", "a", "b"], "排序: 专辑 Z→A —— 同上,平局键不跟着反转")

        // —— 更新时间:有 mtime 的按 mtime ——
        let mixed = [
            k("old", artist: "b", updated: 1000),
            k("new", artist: "a", updated: 3000),
            k("mid", artist: "c", updated: 2000),
        ]
        expectEqual(order(mixed, .updated(ascending: false)), ["new", "mid", "old"], "排序: 更新时间 新→旧")
        expectEqual(order(mixed, .updated(ascending: true)), ["old", "mid", "new"], "排序: 更新时间 旧→新")

        // —— 没有歌词文件的行:两个方向都排最后(不是当成"最早") ——
        let withGap = [
            k("noFile", artist: "a", updated: nil, resolved: 9999),
            k("hasFile", artist: "z", updated: 1000),
        ]
        expectEqual(order(withGap, .updated(ascending: false)), ["hasFile", "noFile"], "排序: 无歌词文件的行排最后(新→旧)")
        expectEqual(
            order(withGap, .updated(ascending: true)), ["hasFile", "noFile"],
            "排序: 无歌词文件的行**旧→新也**排最后 —— 不把未知当成'很久以前'塞到开头"
        )

        // —— 本次修复:无 mtime 的尾块内部改按 resolvedAt(ts)排 ——
        let allMissing = [
            k("A", artist: "a", resolved: 100),  // 歌手字母序最前、但 ts 最旧
            k("B", artist: "b", resolved: 300),
            k("C", artist: "c", resolved: 200),
        ]
        expectEqual(
            order(allMissing, .updated(ascending: false)), ["B", "C", "A"],
            "排序: 全是无歌词文件的行时,新→旧按 ts 排(修复前整屏退化成歌手字母序 = 看起来'选了没反应')"
        )
        expectEqual(order(allMissing, .updated(ascending: true)), ["A", "C", "B"], "排序: 同上,旧→新")
        expectNotEqual(
            order(allMissing, .updated(ascending: false)), order(allMissing, .defaultOrder),
            "排序: 「仅无歌词」那一屏选更新时间,结果必须与默认排序不同(用户报的 bug 本身)"
        )
        // 连 ts 都没有的,在尾块内部再排最后 —— 两个方向都一样。
        let noTS = [k("hasTS", artist: "z", resolved: 500), k("noTS", artist: "a")]
        expectEqual(order(noTS, .updated(ascending: false)), ["hasTS", "noTS"], "排序: 尾块内连 ts 都没有的再排最后(新→旧)")
        expectEqual(order(noTS, .updated(ascending: true)), ["hasTS", "noTS"], "排序: 尾块内连 ts 都没有的再排最后(旧→新)")

        // —— 应答源数:证据最薄的排最前,"不知道"(0)两个方向都最后 ——
        let byEvidence = [
            k("thick", artist: "a", responded: 6),
            k("thin", artist: "z", responded: 2),
            k("mid", artist: "m", responded: 4),
        ]
        expectEqual(
            order(byEvidence, .evidence(ascending: true)), ["thin", "mid", "thick"],
            "排序: 应答源最少 —— 证据最薄的排最前(这一档存在的全部理由)"
        )
        // 0 = **老条目没有 lyrics_sources_responded 字段**(不知道),不是"零个源应答"。
        // 跟 hasSource / lyricsUpdatedAt 两档对缺失值的处置逐字同构:两个方向都收进尾块,
        // 不能让一屏"不知道"占住开头 —— 那正是那个"选了没反应"的形状。
        let withUnknown = [
            k("unknown", artist: "a", resolved: 9999, responded: 0),
            k("known", artist: "z", responded: 2),
        ]
        expectEqual(
            order(withUnknown, .evidence(ascending: true)), ["known", "unknown"],
            "排序: 应答源数未知(0)的行排最后,不是当成'最薄'塞到开头"
        )
        // 尾块内部按 ts 排,而不是退回歌手字母序 —— 否则老库(整屏都没有这个字段)选这一档
        // 会整体退化成默认排序。 ts 顺序与歌手字母序**相反**,否则这条断言等于没测
        // (同上面「来源」那组变异测试逮到过的写法)。
        let allUnknown = [
            k("A", artist: "a", resolved: 100),
            k("B", artist: "b", resolved: 300),
            k("C", artist: "c", resolved: 200),
        ]
        expectEqual(
            order(allUnknown, .evidence(ascending: true)), ["A", "C", "B"],
            "排序: 全是未知应答源数的行时,尾块内按 ts 排(不退化成默认排序)"
        )
        expectNotEqual(
            order(allUnknown, .evidence(ascending: true)), order(byEvidence, .defaultOrder),
            "排序: 未知尾块的结果不该跟默认排序撞上"
        )

        // —— 来源:有来源按展示名排,无来源两个方向都最后 ——
        let bySource = [
            k("q", artist: "b", source: "QQ音乐"),
            k("n", artist: "a", source: "网易云音乐"),
            k("none", artist: "a", resolved: 700),
        ]
        expectEqual(order(bySource, .source(ascending: true)), ["q", "n", "none"], "排序: 来源 A→Z,无来源排最后")
        expectEqual(
            order(bySource, .source(ascending: false)), ["n", "q", "none"],
            "排序: 来源 Z→A —— 有来源的反转,无来源的**仍然**在最后,不跟着翻到开头"
        )
        // 同一来源内部保持 (歌手,专辑,歌名),不动 —— 「来源」这一档表达的是分组,不是组内次序。
        // ts 必须与歌手字母序**相反**,否则两种规则给出同一个顺序、这条断言等于没测
        // (变异测试逮到过一版就是这么写的:把组内改成按 ts 排,断言照样通过)。
        let sameSource = [
            k("y", artist: "b", source: "QQ音乐", resolved: 100),
            k("x", artist: "a", source: "QQ音乐", resolved: 900),
        ]
        expectEqual(
            order(sameSource, .source(ascending: true)), ["x", "y"],
            "排序: 同一来源内部仍按 (歌手,专辑,歌名),不改成按 ts(ts 顺序与之相反,足以区分)"
        )
        expectEqual(
            order(sameSource, .source(ascending: false)), ["x", "y"],
            "排序: 同一来源内部的次序不随来源升降序反转"
        )

        // —— 本次修复:全都没有来源时,尾块内部按 ts 排 ——
        let allNoSource = [
            k("A", artist: "a", resolved: 100),
            k("B", artist: "b", resolved: 300),
            k("C", artist: "c", resolved: 200),
        ]
        expectEqual(
            order(allNoSource, .source(ascending: false)), ["B", "C", "A"],
            "排序: 全是无来源的行时,来源 Z→A 按 ts 排(「仅无歌词」那一屏 14 条 source 全为空)"
        )
        expectNotEqual(
            order(allNoSource, .source(ascending: true)), order(allNoSource, .defaultOrder),
            "排序: 「仅无歌词」那一屏选来源,结果必须与默认排序不同"
        )
    }

    // ---- 歌词库统计:成色分类的优先级阶梯(设置页那块统计面板) ----
    //
    // 为什么值得钉:这是一次**有优先级的判定**,不是四个独立布尔。一条条目常常同时满足
    // 好几个条件(`lyrics_yrc` 是在 `lyrics` 之上补的,所以"有逐字"的几乎一定也"有逐行"),
    // 阶梯排错了**完全不报错**,只是统计面板里各项之和悄悄超过总数 —— 而那正是用户一眼
    // 就能看出"这个面板在瞎报"的那种错。
    //
    // 期望值写成一张**16 行的显式表**,不是照着实现再写一遍 if 链 —— 后者是拿同一个
    // 假设验证它自己,阶梯整体挪位置照样全绿。
    do {
        func classify(_ word: Bool, _ line: Bool, _ plain: Bool, _ inst: Bool) -> LyricsKind {
            LyricsKind.classify(
                hasWordTiming: word, hasLyrics: line,
                hasPlainTextFallback: plain, isInstrumental: inst)
        }
        // (逐字, 逐行, 纯文本, 纯音乐) → 该落进哪个桶
        let table: [(Bool, Bool, Bool, Bool, LyricsKind)] = [
            (true,  true,  true,  true,  .instrumental),
            (true,  true,  true,  false, .wordByWord),
            (true,  true,  false, true,  .instrumental),
            (true,  true,  false, false, .wordByWord),
            (true,  false, true,  true,  .instrumental),
            (true,  false, true,  false, .wordByWord),
            (true,  false, false, true,  .instrumental),
            (true,  false, false, false, .wordByWord),
            (false, true,  true,  true,  .instrumental),
            (false, true,  true,  false, .lineByLine),
            (false, true,  false, true,  .instrumental),
            (false, true,  false, false, .lineByLine),
            (false, false, true,  true,  .instrumental),
            (false, false, true,  false, .plainText),
            (false, false, false, true,  .instrumental),
            (false, false, false, false, .none),
        ]
        expectEqual(table.count, 16, "歌词库统计: 期望表必须覆盖全部 16 种组合")
        for (word, line, plain, inst, expected) in table {
            expectEqual(
                classify(word, line, plain, inst), expected,
                "歌词库统计: 逐字=\(word) 逐行=\(line) 纯文本=\(plain) 纯音乐=\(inst) 应归入 \(expected.rawValue)")
        }
        // 桶必须正好五个:统计面板按 allCases 铺格子,少一个就有一批条目算进了总数却没有
        // 任何一格显示它们(各项之和 < 总数),多一个则是排版被挤。
        expectEqual(LyricsKind.allCases.count, 5, "歌词库统计: 成色桶应为 5 个")
        // 确证过的纯音乐**不能**跟"没搜到"混为一谈 —— 在歌词管理列表里修过
        // 一次(一整批 LoL 原声带被显示成刺眼的红色「无歌词」),统计面板不该重犯。
        expectNotEqual(
            classify(false, false, false, true), LyricsKind.none,
            "歌词库统计: 确证过的纯音乐不该被算进「暂无」")
    }

    // ---- 歌词库统计:译文是"源自带社区翻译"还是"引擎机翻" ----
    do {
        func source(_ has: Bool, _ raw: String) -> LyricsTranslationSource {
            LyricsTranslationSource.classify(hasTranslation: has, trSource: raw)
        }
        // **必须先判 hasTranslation**。`lyrics_tr_source` 为空既可能是"社区译文"也可能是
        // "压根没有译文",光看那个字段分不出来 —— 漏了这一步,本机三千多条没译文的歌会全部
        // 被算成社区译文,面板上那个数字直接翻十倍。
        expectEqual(source(false, ""), .none, "译文来源: 没有译文时不该算成社区译文")
        expectEqual(source(false, "machine"), .none, "译文来源: 没有译文时哪怕字段是 machine 也算没有")
        expectEqual(source(true, ""), .community, "译文来源: 空字段 = 歌词源自带的社区翻译(老条目正是这样)")
        expectEqual(source(true, "machine"), .machine, "译文来源: machine = 引擎机翻补的")
        // 认不出的值退回"社区":宁可把一份机翻显示成社区译文,也别把三千条源自带译文
        // 误报成机翻 —— 两个方向的错代价不对等。
        expectEqual(source(true, "mt"), .community, "译文来源: 不认识的值退回社区,不当机翻")
    }

    // ---- 跨源同词标注 + 「当前使用」双判据----
    //
    // 「搜索候选歌词」列表:不同源常给出一样的词,后到的那几条标「歌词内容 / 文字与 X 相同」(只标注不隐藏);
    // 「当前使用」从只比来源改成来源 + 词双判据。分组与判据都在 LyricsCandidateDuplicates(Core),面板只是消费。
    do {
        let t1: [[Int]] = [[1000], [2000]], t2: [[Int]] = [[1000], [2600]]
        let ordered: [(source: String, fingerprint: String, timeline: [[Int]])] = [
            ("kugou", "aaa", t1), ("qq", "bbb", t1), ("netease", "aaa", t1), ("lrclib", "", t1), ("migu", "aaa", t1),
            ("amll", "", t1),
        ]
        let m = LyricsCandidateDuplicates.firstMatches(ordered)
        expectEqual(m["kugou"], nil, "同词标注: 每组首条不标")
        expectEqual(m["netease"], LyricsCandidateDuplicates.Match(anchor: "kugou", sameTimeline: true), "同词标注: 后来者指向排在前面的那条")
        expectEqual(m["migu"], LyricsCandidateDuplicates.Match(anchor: "kugou", sameTimeline: true), "同词标注: 第三条仍指向首条,不是链式指向上一条")
        expectEqual(m["qq"], nil, "同词标注: 独一份的不标")
        expectEqual(m["lrclib"], nil, "同词标注: 指纹为空的不标")
        expectEqual(LyricsCandidateDuplicates.firstMatches([("lrclib", "", t1), ("amll", "", t1)]).isEmpty, true, "同词标注: 空指纹互相不算相同")
        expectEqual(LyricsCandidateDuplicates.firstMatches([]).isEmpty, true, "同词标注: 空列表")
        // 词一样、每行时间不一样的只算文字相同;后面又有跟它时间也一样的,指向它而不是首条。
        let mixed = LyricsCandidateDuplicates.firstMatches([("qq", "aaa", t1), ("lrclib", "aaa", t2), ("deezer", "aaa", t2)])
        expectEqual(mixed["lrclib"], LyricsCandidateDuplicates.Match(anchor: "qq", sameTimeline: false), "同词标注: 每行时间不一样只算文字相同")
        expectEqual(mixed["deezer"], LyricsCandidateDuplicates.Match(anchor: "lrclib", sameTimeline: true), "同词标注: 优先指向词和时间都一样的那条")
        // 每行时间:取行规则跟只取词的指纹一样;行首认不出时间的标签不算,一行挂几个时间就记几个。
        let timed = "[ti:歌名]\n[00:11.13]第一句\n\n[00:12.00][01:05.5]副歌\n 没时间戳 \n[00:30.00]"
        expectEqual(LyricsCandidateDuplicates.lineTimestamps(timed), [[11130], [12000, 65500], []], "每行时间: 剥标签、空行不算、一行几个时间都记")
        expectEqual(LyricsCandidateDuplicates.lineTimestamps(timed).count, ManualPickLock.canonicalLyrics(timed).split(separator: "\n").count,
                    "每行时间: 行数跟只取词的规整结果一致")
        // 候选来自网络:解出无穷大、乘出来超过 Int 的时间标签不当时间戳(原来直接转 Int 会崩)
        expectEqual(LyricsCandidateDuplicates.lineTimestamps("[00:1e400]甲\n[9999999999999999:00]乙\n[00:99999999999999999]丙\n[00:01.50]丁"),
                    [[], [], [], [1500]], "每行时间: 畸形的时间标签不算时间戳,也不崩")
        expectEqual(LyricsCandidateDuplicates.sameTimeline([[11134], [12000]], [[11130], [12000]]), true, "每行时间: 毫秒和百分秒写法的取整差算一样")
        expectEqual(LyricsCandidateDuplicates.sameTimeline([[11141]], [[11130]]), false, "每行时间: 差出 10 毫秒就不一样")
        expectEqual(LyricsCandidateDuplicates.sameTimeline([[1000, 2000]], [[1000]]), false, "每行时间: 一行挂的时间个数不同就不一样")
        expectEqual(LyricsCandidateDuplicates.sameTimeline([[1000]], [[1000], [2000]]), false, "每行时间: 行数不同就不一样")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "qq", candidateFingerprint: "x", currentSource: "qq", currentFingerprint: "x"), true,
                    "当前使用: 源同词同")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "qq", candidateFingerprint: "x", currentSource: "qq", currentFingerprint: "y"), false,
                    "当前使用: 同源但正文被改过,不标")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "kugou", candidateFingerprint: "x", currentSource: "qq", currentFingerprint: "x"), false,
                    "当前使用: 词相同但来源不同,不标")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "qq", candidateFingerprint: "x", currentSource: "qq", currentFingerprint: nil), true,
                    "当前使用: 拿不到当前指纹退回只比来源")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "qq", candidateFingerprint: "", currentSource: "qq", currentFingerprint: "x"), true,
                    "当前使用: 候选没有词时退回只比来源")
        expectEqual(LyricsCandidateDuplicates.isCurrent(candidateSource: "qq", candidateFingerprint: "x", currentSource: nil, currentFingerprint: "x"), false,
                    "当前使用: 没有当前来源就没有当前")
        do {
            // 在用的是上一轮搜到的 QQ 那条、存着的那一版拿不到:这一轮 QQ 没回,「当前使用」照样有那条。
            let isQQ: (String) -> Bool = { $0.hasPrefix("qq") }
            expectEqual(LyricsCandidateDuplicates.currentShown(round: ["lrclib", "kugou"], stored: nil, kept: "qq-上一轮", isCurrent: isQQ),
                        "qq-上一轮", "当前使用: 这一轮那个源没回、没有存着的那一版时留着上一轮认出的那条")
            expectEqual(LyricsCandidateDuplicates.currentShown(round: [String](), stored: nil, kept: "qq-上一轮", isCurrent: isQQ),
                        "qq-上一轮", "当前使用: 重新搜索刚开始、一条结果都还没到时也留着")
            expectEqual(LyricsCandidateDuplicates.currentShown(round: ["lrclib", "qq-这一轮"], stored: "qq-存着", kept: "qq-上一轮", isCurrent: isQQ),
                        "qq-这一轮", "当前使用: 这一轮搜到同一份时用搜到的那条")
            expectEqual(LyricsCandidateDuplicates.currentShown(round: ["lrclib"], stored: "qq-存着", kept: "qq-上一轮", isCurrent: isQQ),
                        "qq-存着", "当前使用: 没搜到时存着的那一版排在上一轮那条前面")
            expectEqual(LyricsCandidateDuplicates.currentShown(round: ["lrclib"], stored: "kugou-存着", kept: "qq-上一轮", isCurrent: isQQ),
                        "qq-上一轮", "当前使用: 存着的那一版跟当前使用对不上时用上一轮那条")
            expectEqual(LyricsCandidateDuplicates.currentShown(round: ["lrclib"], stored: nil, kept: "kugou-上一轮", isCurrent: isQQ),
                        nil, "当前使用: 上一轮那条已经不是当前使用(换采了别的)就不摆")
        }
        // 面板开着期间后台换了正文:快速搜索小窗跟着重算来源 / 指纹,面板以宿主给的新值为准。
        do {
            let managerDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/LyricsManager")
            let quick = (try? String(contentsOf: managerDir.appendingPathComponent("LyricsQuickSearchWindow.swift"),
                                     encoding: .utf8)) ?? ""
            let sheet = (try? String(contentsOf: managerDir.appendingPathComponent("LyricsSearchSheet.swift"),
                                     encoding: .utf8)) ?? ""
            expectEqual(quick.contains(".onReceive(PlaybackCoordinator.shared.$allLines.dropFirst()) { _ in refreshCurrentMarker() }"), true,
                        "当前使用契约: 快速搜索小窗在当前这首歌词重载时重算")
            expectEqual(quick.contains("guard key == old.key else { return }"), true,
                        "当前使用契约: 只在还是面板里那首时重算,换了歌不动")
            // 后台换了来源、正文一字不差时歌词行不变,上面那条不触发:缓存文件一变也重算一次。
            expectEqual(quick.contains("let mtime = EnrichCacheReader.fileModificationDate")
                            && quick.contains("guard mtime != markedCacheMTime || version != markedContentVersion || (current && !markedCacheCurrent) else { return }"), true,
                        "当前使用契约: 快速搜索小窗在缓存文件变了时也重算(换了来源、正文相同),新的一版解码完再重算一次")
            let service = (try? String(contentsOf: managerDir.appendingPathComponent("LyricsSearchService.swift"),
                                       encoding: .utf8)) ?? ""
            expectEqual(service.contains("let summary = Self.completionSummary(")
                            && service.contains("box.lastUpdate = raw"), true,
                        "搜索汇总契约: 每次搜索收尾(含被停掉)写一行汇总:给了候选的源、没给的原因、轮次、耗时")
            expectEqual(sourceHas(sheet, ".onChange(of: currentSource) { _, value in\n            host.source = value\n            appliedSource = nil"), true,
                        "当前使用契约: 宿主给的来源变了,面板记的采纳结果让位")
            expectEqual(sourceHas(sheet, ".onChange(of: currentFingerprint) { _, value in\n            host.fingerprint = value\n            appliedSource = nil"), true,
                        "当前使用契约: 宿主给的指纹变了,面板记的采纳结果让位")
            // 选中的就是在用的那一份时不画采用按钮,「当前使用」只由徽标说一次;正在采用的那条照画(11 章决策 174)。
            let applyTitle = sourceBody("private func applyButtonTitle(for c: LyricsSearchService.Candidate) -> String", in: sheet)
            expectEqual([!applyTitle.isEmpty && !applyTitle.contains("当前使用"),
                          sourceHas(sheet, "if !isCurrentCandidate(c) || applyingSource == c.source {\n// 纯文本那条写")
                              && sheet.contains("Button(applyButtonTitle(for: c)) {"),
                          !sheet.contains(".disabled(isCurrentCandidate(c))")], [true, true, true],
                        "当前使用契约: 选中在用的那份时不画采用按钮(按钮不再写「当前使用」、不再挂置灰),正在采用的那条照画")
            // 窗口不跟着换歌,但放过这首之后换了歌,预览顶上说现在放的是哪首、「搜这首」改搜它(11 章决策 174)。
            let actions = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/AppActions.swift"), encoding: .utf8)) ?? ""
            let banner = sourceBody("private var nowPlayingBanner: some View", in: sheet)
            expectEqual([sourceHas(sheet, ".onChange(of: isSongPlaying, initial: true) { _, playing in\nif playing { playedWhileOpen = true }"),
                         sourceHas(sheet, "subjectGeneration += 1\nplayedWhileOpen = isSongPlaying"),
                         banner.contains("if playedWhileOpen, !isSongPlaying, let playing = nowPlaying.displayText {"),
                         banner.contains("L10n.t(\"正在播放：%@\")") && banner.contains("Button(L10n.t(\"搜这首\"))")
                             && banner.contains(".settingsGlassButtons()"),
                         banner.contains("AppActions.shared.retargetLyricsSearchToNowPlaying()"),
                         sourceHas(sourceBody("func retargetLyricsSearchToNowPlaying()", in: actions),
                                   "lyricsSearchTarget = nil\nquickSearchRefreshRequests.send()"),
                         sourceHas(sheet, "detailToolbar\nnowPlayingBanner\ninstrumentalBanner")],
                        [true, true, true, true, true, true, true],
                        "换歌提示: 放过这首、换了歌才出「正在播放」那一行,换查询对象时按此刻在不在放重置;「搜这首」清掉指定目标、让窗口改搜正在放的")
            // 面板按 defaultSize 打开,标题行的按钮放得下(11 章决策 56)。
            expectEqual(sheet.contains("idealWidth: Self.defaultSize.width") && sheet.contains("idealHeight: Self.defaultSize.height"),
                        true, "面板尺寸: 打开时按 defaultSize,不是挤在最小尺寸里")
        }
        // 指纹本身是 ManualPickLock 的既有口径:时间戳全变、CRLF、词不变 → 相同。
        let a = ManualPickLock.fingerprint(lyrics: "[00:01.00]你好\n[00:05.00]世界")
        let b = ManualPickLock.fingerprint(lyrics: "[00:02.50]你好\r\n[00:06.10]世界\n")
        expectEqual(a == b && !a.isEmpty, true, "同词标注: 复用只取词的指纹,时间戳/CRLF 不影响")
    }


    // ---- 查询词分组摘要(LyricQueryDigest)----
    //
    // 逐条平铺查询词分组时,曲名/源名单会大量重复(如曲名重复 9 遍、同一串源名单重复 8 遍),
    // 20 多个视觉行里真正的信息可能只有"换了几个歌手名"。
    do {
        let SRC = ["netease", "qq", "lrclib", "amll", "kuwo", "migu"]
        let TITLE = "Beautiful World (Da Capo Version) [Instrumental]"
        // 对拍里那一轮的真实形状:首轮 1 组 + 别名轮 8 组,曲名与源名单全同。
        let rounds = [LyricQueryRound(artist: "Utada", title: TITLE, reason: "", sources: [])]
            + ["Hikaru Utada", "宇多田ヒカル", "Cubic U", "Hikki",
               "Utada Hikaru", "ヒッキー", "宇多田光", "うただひかる"].map {
                LyricQueryRound(artist: $0, title: TITLE, reason: "alias-missing", sources: SRC)
            }
        let d = LyricQueryDigestBuilder.build(rounds)
        expectEqual(d.total, 9, "查询摘要: total 保留压缩前的条数(压缩不该让人以为只问了两次)")
        expectEqual(d.sharedTitle, TITLE, "查询摘要: 曲名全同 → 提取到顶部说一次")
        expectEqual(d.groups.count, 2, "查询摘要: 9 条压成 2 组(首轮 + 别名轮),这是可读性的全部来源")
        expectEqual(d.groups[0].reason, "", "查询摘要: 第一组是首轮")
        expectEqual(d.groups[0].queries, [LyricQueryPair(artist: "Utada", title: "")],
                    "查询摘要: 曲名被提取后,组内只剩歌手名(曲名字段留空)")
        expectEqual(d.groups[1].queries.count, 8, "查询摘要: 八个别名并进同一组")
        expectEqual(d.groups[1].queries.first?.artist, "Hikaru Utada", "查询摘要: 组内按出现顺序,不排序")
        expectEqual(d.groups[1].sources, SRC, "查询摘要: 源名单每组只留一份")

        // 曲名变过(标题反查轮)→ 不提取,曲名并回每一条,不丢信息。
        let mixed = [
            LyricQueryRound(artist: "方大同", title: "Love Love Love", reason: "", sources: []),
            LyricQueryRound(artist: "方大同", title: "爱爱爱", reason: "title-from-artist-search", sources: []),
        ]
        let dm = LyricQueryDigestBuilder.build(mixed)
        expectEqual(dm.sharedTitle, nil, "查询摘要: 曲名变过就不提取(标题反查轮改写过标题)")
        // **刻意不在 Core 里拼成「歌手 - 曲名」**:那是展示决定。对拍报
        // 「需要能看出来分别是歌名、歌手、专辑」——拼起来之后连"这是几个值"都读不出来
        // (值里本来就有顿号/连字符)。Core 只给字段,View 自己加标签和「」。
        expectEqual(dm.groups[0].queries,
                    [LyricQueryPair(artist: "方大同", title: "Love Love Love")],
                    "查询摘要: 不提取时曲名并回每一条,且**分字段**给出、不在 Core 里拼字符串")
        expectEqual(dm.groups[1].queries,
                    [LyricQueryPair(artist: "方大同", title: "爱爱爱")],
                    "查询摘要: 反查轮那条带改写后的曲名")

        // 分组按首次出现排序,不按字母/来路排 —— 先问什么后问什么本身是复盘信息。
        let ordered = [
            LyricQueryRound(artist: "A", title: "T", reason: "title-split", sources: []),
            LyricQueryRound(artist: "B", title: "T", reason: "", sources: []),
            LyricQueryRound(artist: "C", title: "T", reason: "title-split", sources: []),
        ]
        let dord = LyricQueryDigestBuilder.build(ordered)
        expectEqual(dord.groups.map(\.reason), ["title-split", ""], "查询摘要: 组按首次出现顺序,不排序")
        expectEqual(dord.groups[0].queries.map(\.artist), ["A", "C"],
                    "查询摘要: 同组的后来者并回原组,不新开一组")

        // 同一来路但源名单不同 = 两组(定向重查问了哪几个源是关键差异,不能合并)。
        let diffSrc = [
            LyricQueryRound(artist: "A", title: "T", reason: "alias-missing", sources: ["qq"]),
            LyricQueryRound(artist: "B", title: "T", reason: "alias-missing", sources: ["kugou"]),
        ]
        expectEqual(LyricQueryDigestBuilder.build(diffSrc).groups.count, 2,
                    "查询摘要: 来路相同但源名单不同要分开 —— 问了哪几个源是关键差异")

        // 出处跟着每一条查询词走:同一组里的几个名字各带各的出处,首轮那条没有出处。
        let withOrigin = LyricQueryDigestBuilder.build([
            LyricQueryRound(artist: "角色甲(CV:声优甲)", title: "T", reason: "", sources: []),
            LyricQueryRound(artist: "声优甲", title: "T", reason: "alias-rescue", sources: [], origin: "cv-actor"),
            LyricQueryRound(artist: "Seiyuu A", title: "T", reason: "alias-rescue", sources: [], origin: "musicbrainz-alias"),
        ])
        expectEqual(withOrigin.groups.map(\.queries), [
            [LyricQueryPair(artist: "角色甲(CV:声优甲)", title: "")],
            [LyricQueryPair(artist: "声优甲", title: "", origin: "cv-actor"),
             LyricQueryPair(artist: "Seiyuu A", title: "", origin: "musicbrainz-alias")],
        ], "查询摘要: 出处跟着每一条走,同组的名字各带各的出处")
        let sameNameTwoOrigins = LyricQueryDigestBuilder.build([
            LyricQueryRound(artist: "声优甲", title: "T", reason: "alias-missing", sources: [], origin: "cv-actor"),
            LyricQueryRound(artist: "Seiyuu A", title: "T", reason: "alias-missing", sources: [], origin: "musicbrainz-alias"),
            LyricQueryRound(artist: "声优甲", title: "T", reason: "alias-missing", sources: [], origin: "musicbrainz-chinese"),
        ])
        expectEqual(sameNameTwoOrigins.groups.map(\.queries), [
            [LyricQueryPair(artist: "声优甲", title: "", origin: "cv-actor"),
             LyricQueryPair(artist: "Seiyuu A", title: "", origin: "musicbrainz-alias")],
        ], "查询摘要: 组内去重不看出处,同一个名字只留第一次出现的那条")

        // 组内去重(引擎侧只挡得住相邻重复,跨轮撞上的挡不住)。
        let dup = [
            LyricQueryRound(artist: "A", title: "T", reason: "primary-artist-variant", sources: []),
            LyricQueryRound(artist: "B", title: "T", reason: "primary-artist-variant", sources: []),
            LyricQueryRound(artist: "A", title: "T", reason: "primary-artist-variant", sources: []),
        ]
        let ddup = LyricQueryDigestBuilder.build(dup)
        expectEqual(ddup.queriesFlatCount, 2, "查询摘要: 组内去重(A 出现两次只留一条)")
        expectEqual(ddup.total, 3, "查询摘要: 去重不改 total —— 它数的是原始记录条数")

        expectEqual(LyricQueryDigestBuilder.build([]).groups.count, 0, "查询摘要: 空输入不崩")
        // 曲名全为空时不该提取出一个空字符串当"共享曲名"。
        let noTitle = [LyricQueryRound(artist: "A", title: "", reason: "", sources: [])]
        expectEqual(LyricQueryDigestBuilder.build(noTitle).sharedTitle, nil,
                    "查询摘要: 曲名全空不算共享曲名")
        expectEqual(LyricQueryDigestBuilder.build(noTitle).groups[0].queries,
                    [LyricQueryPair(artist: "A", title: "")],
                    "查询摘要: 没有曲名时只列歌手名,不留一个孤零零的分隔符")
    }


    // ---- 解析决策:判词 / 差值分解 / 共有项(LyricsDecisionAnalysis)----
    //
    // 起因:同一天第三次改「解析决策」面板。前两次压的是查询词,这次是候选表本身 ——
    // 全库 5200 条缓存的只读统计:打分明细中位 27 行、32% 的行在每条候选上一模一样、
    // 24% 的对局冠亚分差 ≤1 分(其中 78% 纯粹差在「行数」)。
    //
    // 下面两组夹具是**真实存档**原样搬过来的,不是编的:
    //   A. back number《Hanataba》—— 最常见的形状:五个源给的是同一份词,1 分定胜负;
    //   C. Blondie《Call Me (Instrumental)》—— 硬骨头:两条吃了版本不符 −600、一条被拒、
    //      一条分项合计 −353 被夹到 1。
    // 挑这两条是因为它们的需求**相反**(一个要"别废话说结论",一个要"把证据摆全"),
    // 只在其中一种上成立的判据是错的。
    do {
        func term(_ k: String, _ p: Int) -> LyricsScoreTermValue {
            LyricsScoreTermValue(kind: k, points: p)
        }
        func cand(_ src: String, _ score: Int, _ t: [(String, Int)],
                  instrumental: Bool? = nil, peers: [String] = []) -> LyricsScoredCandidate {
            LyricsScoredCandidate(source: src, score: score, terms: t.map { term($0.0, $0.1) },
                                  instrumental: instrumental, consensusPeers: peers)
        }

        // ---- A:back number《Hanataba》(匹配到《水平線》)----
        let peersA = ["netease", "qq", "kugou", "lrclib", "deezer"]
        let sampleA = [
            cand("qq", 945, [("duration", 164), ("wordTiming", 400), ("lines", 51),
                             ("consensus", 250), ("translation", 50), ("romanization", 30)],
                 peers: peersA),
            cand("kugou", 944, [("duration", 164), ("wordTiming", 400), ("lines", 50),
                                ("consensus", 250), ("translation", 50), ("romanization", 30)]),
            cand("netease", 942, [("duration", 163), ("wordTiming", 400), ("lines", 49),
                                  ("consensus", 250), ("translation", 50), ("romanization", 30)]),
            cand("deezer", 892, [("duration", 164), ("wordTiming", 400), ("lines", 28),
                                     ("consensus", 250), ("translation", 50)]),
            cand("lrclib", 460, [("duration", 180), ("lines", 30), ("consensus", 250)]),
        ]
        let vA = LyricsVerdictBuilder.build(candidates: sampleA, winner: "qq")
        expectEqual(vA, .sameLyrics(contenders: 5, gap: 1,
                                    gapPercent: 100.0 / 945.0, nearTie: true,
                                    separator: .single(term("lines", 1))),
                    "判词A: 五个源都有 consensus → 同一份词;1 分之差 → nearTie;唯一差异是行数 +1")

        // 这一条是整个重设计的支点:面板原来要靠肉眼 diff 两段七行文字才看得出「差在行数」。
        let dA = LyricsVerdictBuilder.deltas(champion: sampleA[0], others: Array(sampleA.dropFirst()))
        expectEqual(dA.count, 4, "差值A: 冠军不在落选名单里")
        expectEqual(dA[0].scoreGap, -1, "差值A: 酷狗落后 1 分")
        expectEqual(dA[0].terms, [term("lines", -1)],
                    "差值A: 相同的项自动消失,只剩「行数 −1」——那 32% 的冗余就是这么消掉的")
        expectEqual(dA[1].terms, [term("lines", -2), term("duration", -1)],
                    "差值A: 多项有差时按绝对值从大到小")
        expectEqual(dA[2].terms, [term("romanization", -30), term("lines", -23)],
                    "差值A: 冠军有、自己没有的项(罗马音)记成负差值")
        expectEqual(dA[3].scoreGap, -485, "差值A: 总分差用存档里的总分相减")
        expectEqual(dA.allSatisfy { $0.clampedRawSum == nil }, true,
                    "差值A: 没有一条被夹过分,不该冒出「分项合计」那句话")

        // 共有项:五条里只有 consensus 的 kind 和分值都一样(逐字/译文/罗马音 LRCLIB 没有)。
        expectEqual(LyricsVerdictBuilder.sharedTerms(among: sampleA), [term("consensus", 250)],
                    "共有项A: kind 和分值都相同才算,种类相同但分值不同的(时长/行数)不算")

        // ---- C:Blondie《Call Me (Instrumental)》----
        let sampleC = [
            cand("kugou", 850, [("duration", 276), ("wordTiming", 400), ("lines", 39),
                                ("album", 75), ("titleMatch", 60)]),
            cand("netease", 629, [("duration", 278), ("wordTiming", 400), ("lines", 41),
                                  ("versionTags", -600), ("album", 150), ("titleMatch", 60),
                                  ("consensus", 250), ("translation", 50)]),
            cand("qq", 429, [("duration", 275), ("wordTiming", 400), ("lines", 44),
                             ("versionTags", -600), ("titleMatch", 60), ("consensus", 250)]),
            cand("deezer", 1, [("durationOvershoot", -700), ("lines", 77),
                                   ("album", 150), ("titleMatch", 120)]),
            cand("lrclib", -1, [("rejectPlainTextOnly", 0)]),
        ]
        expectEqual(LyricsVerdictBuilder.build(candidates: sampleC, winner: "kugou"),
                    .decisiveNegative(term: term("versionTags", -600), loser: "netease", gap: 221),
                    "判词C: 亚军吃了冠军没有的 −600,绝对值 ≥ 221 分的分差 → 这一项就是决定性差异")
        // 被拒的那条(rejectPlainTextOnly,存档里 score 恒为 -1)不参赛 —— 它进了候选表就会
        // 把 ranked/champion/共有项全带偏,而那个 -1 是内部手段不是评价。
        expectEqual(LyricsVerdictBuilder.ranked(sampleC).map(\.source), ["kugou", "netease", "qq", "deezer"],
                    "参赛: 被拒的候选不参与排名")
        expectEqual(sampleC[4].isRejected, true, "参赛: 首项 kind 以 reject 开头即被拒")
        expectEqual(LyricsVerdictBuilder.sharedTerms(among: sampleC), [],
                    "共有项C: 四条各匹配到不同的东西,没有一项是全员共有的")

        // 夹分兜底:分项合计 −353,存档里的总分是 1(引擎 match.go 把负分统一夹到 1)。
        // 全库 644 行(3.74%)、443 份存档(10%)是这个形状 —— 不交代的话,逐项差值加起来
        // 对不上总分差,谁真去加一遍都会以为界面算错了。
        expectEqual(sampleC[3].rawTermSum, -353, "夹分: 分项之和")
        expectEqual(sampleC[3].clampedRawSum, -353, "夹分: 和 ≠ 总分时给出原始和")
        expectEqual(sampleC[0].clampedRawSum, nil, "夹分: 对得上就不该冒出这句话")
        let dC = LyricsVerdictBuilder.deltas(champion: sampleC[0], others: Array(sampleC[1 ... 3]))
        expectEqual(dC[2].clampedRawSum, -353, "夹分: 差值分解把它带出来")
        expectEqual(dC[2].terms.first, term("durationOvershoot", -700),
                    "差值C: 最大的那一项排第一 —— 用户在问的是「它凭什么输」")

        // ---- 判词的其余分档与边界 ----
        // 真平局:打分项完全相同(全库 134 场)。存档里的 winner 是引擎挑的那条,
        // 优先认它 —— 界面上戴皇冠的必须跟判词说的"胜者"是同一个。
        let tie = [cand("qq", 500, [("duration", 250), ("consensus", 250)]),
                   cand("kugou", 500, [("duration", 250), ("consensus", 250)])]
        expectEqual(LyricsVerdictBuilder.build(candidates: tie, winner: "kugou"),
                    .sameLyrics(contenders: 2, gap: 0, gapPercent: 0.0, nearTie: true,
                                separator: .identical),
                    "判词: 打分项完全相同 → identical,分差 0")
        expectEqual(LyricsVerdictBuilder.champion(among: tie, winner: "kugou")?.source, "kugou",
                    "取胜者: 并列最高分时认存档里的 winner,而不是数组顺序")
        expectEqual(LyricsVerdictBuilder.champion(among: tie, winner: "netease")?.source, "kugou",
                    "取胜者: winner 不在并列最高分里就退回最高分那条(qq/kugou 同分,按源名定序)")
        let instrumentalMarker = LyricsScoredCandidate(source: "netease", score: -1, terms: [], instrumental: true)
        expectEqual(LyricsVerdictBuilder.champion(among: tie + [instrumentalMarker], winner: nil)?.source, nil,
                    "取胜者: 没有 winner、有纯音乐标记 → 按纯音乐处理,没有冠军")
        expectEqual(LyricsVerdictBuilder.build(candidates: tie + [instrumentalMarker], winner: nil), nil,
                    "判词: 按纯音乐处理时不出判词")
        expectEqual(LyricsVerdictBuilder.champion(among: tie + [instrumentalMarker], winner: "qq")?.source, "qq",
                    "取胜者: 有 winner 时照常认它")
        expectEqual(LyricsVerdictBuilder.champion(among: tie, winner: nil)?.source, "kugou",
                    "取胜者: 没有 winner、也没有纯音乐标记 → 照旧退回最高分那条")
        // 「曲库里有这首、平台上没有歌词文本」的 -1 分伪候选不参赛;老存档没这个字段,按形状认。
        let noLyrics = LyricsScoredCandidate(source: "netease", score: -1, terms: [], trackFoundNoLyrics: true)
        expectEqual(noLyrics.isContender, false, "参赛: 「有歌无词」标记不参赛")
        expectEqual(LyricsScoredCandidate(source: "qq", score: -1, terms: []).isNoLyricsMarker, true,
                    "参赛: 老存档按形状认「有歌无词」(负分、没有打分项、不是纯音乐标记)")
        expectEqual(LyricsVerdictBuilder.build(candidates: tie + [noLyrics], winner: "kugou"), LyricsVerdictBuilder.build(candidates: tie, winner: "kugou"),
                    "判词: 「有歌无词」标记不影响判词")
        expectEqual(LyricsVerdictBuilder.sharedTerms(among: tie + [noLyrics]), LyricsVerdictBuilder.sharedTerms(among: tie),
                    "共有项: 「有歌无词」标记不让共有项变空")
        // 采用的不是最高分那条(顺序优先、最高分那条吃了扣分):皇冠戴在采用的那条上,判词不出,界面另说一句。
        let ordered = [cand("qq", 900, [("duration", 300)]), cand("kugou", 600, [("duration", 200)])]
        expectEqual(LyricsVerdictBuilder.champion(among: ordered, winner: "kugou")?.source, "kugou", "取胜者: 采用的不是最高分也认它")
        expectEqual(LyricsVerdictBuilder.ranked(ordered, winner: "kugou").first?.source, "kugou", "排名: 采用的那条排第一")
        expectEqual(LyricsVerdictBuilder.build(candidates: ordered, winner: "kugou"), nil, "判词: 采用的不是最高分时不出判词")
        expectEqual(LyricsVerdictBuilder.isOutscored(among: ordered, winner: "kugou"), true, "采用的不是最高分: 说一句")
        expectEqual(LyricsVerdictBuilder.isOutscored(among: ordered, winner: "qq"), false, "采用的就是最高分: 不说")

        // 差在多项上 → .multiple,**什么都不说**。此前实测否掉过一版「一句话解释凭什么赢」:
        // 只有 13.2% 的对局存在单一强势维度能真的解释分差,其余硬写一句就是编。
        // 这一组同时验另一条分水岭:网易云没有 consensus → 不是「全员一致」,退到 tooClose。
        let tooCloseMulti = [
            cand("qq", 700, [("duration", 300), ("lines", 150), ("consensus", 250)]),
            cand("kugou", 696, [("duration", 297), ("lines", 149), ("consensus", 250)]),
            cand("netease", 100, [("duration", 100)]),
        ]
        expectEqual(LyricsVerdictBuilder.build(candidates: tooCloseMulti, winner: "qq"),
                    .tooClose(contenders: 3, corroborated: 2, gap: 4,
                              gapPercent: 400.0 / 700.0, separator: .multiple),
                    "判词: 不是全员 consensus → tooClose;差在两项上 → multiple,不挑一项当理由")
        // 计数要给准:只说「不是每条候选都有印证」时,读的人眼睛在冠亚两行上,
        // 容易读成"这两份不是同一份词"——而这里冠亚**都**有印证,没有的是第三名。
        if case let .tooClose(n, ok, _, _, _)? = LyricsVerdictBuilder.build(candidates: tooCloseMulti, winner: "qq") {
            expectEqual([n, ok], [3, 2], "判词: tooClose 带出「3 条里 2 条拿到印证」")
        }

        // 冠军排第一:同分时按源名定序会把没戴皇冠的排前面(实测方大同《1234567》
        // 酷狗与 QQ 同为 1219 分、存档 winner 是 QQ,按源名却是酷狗在前)——
        // 列表第一行不是胜者,读起来像出了错。
        expectEqual(LyricsVerdictBuilder.ranked(tie).map(\.source), ["kugou", "qq"],
                    "排序: 不传 winner 时同分按源名定序")
        expectEqual(LyricsVerdictBuilder.ranked(tie, winner: "qq").map(\.source), ["qq", "kugou"],
                    "排序: 传了 winner 且它并列最高分 → 提到第一位")
        expectEqual(LyricsVerdictBuilder.ranked(sampleA, winner: "qq").map(\.source).first, "qq",
                    "排序: 冠军本来就是第一时不动")
        expectEqual(LyricsVerdictBuilder.ranked(tie, winner: "netease").map(\.source), ["kugou", "qq"],
                    "排序: winner 不在并列最高分里就不动次序")

        // nearTie 的两条判据都要:低分局里 1% 还不到 2 分,高分局里 1% 是 12 分。
        expectEqual(LyricsVerdictBuilder.isNearTie(gap: 1, championScore: 50), true, "nearTie: ≤1 分绝对算")
        expectEqual(LyricsVerdictBuilder.isNearTie(gap: 5, championScore: 1200), true, "nearTie: 高分局 5/1200 <1%")
        expectEqual(LyricsVerdictBuilder.isNearTie(gap: 5, championScore: 200), false, "nearTie: 低分局 5/200 =2.5%,不算")
        expectEqual(LyricsVerdictBuilder.isNearTie(gap: 2, championScore: 0), false, "nearTie: 冠军分非正时只认绝对值")

        // 命不中任何一档 → nil,面板整块不渲染(常驻一块「暂无判词」的灰框只会占地方)。
        let noVerdict = [cand("qq", 900, [("duration", 300), ("wordTiming", 400), ("lines", 200)]),
                         cand("kugou", 500, [("duration", 300), ("lines", 200)])]
        expectEqual(LyricsVerdictBuilder.build(candidates: noVerdict, winner: "qq"), nil,
                    "判词: 既非全员一致、又不接近、也没有否决性负分 → 不编,返回 nil")
        expectEqual(LyricsVerdictBuilder.build(candidates: [sampleA[0]], winner: "qq"), nil, "判词: 独苗没有对局")
        expectEqual(LyricsVerdictBuilder.build(candidates: [], winner: nil), nil, "判词: 空输入不崩")

        // 纯音乐标记(score<0 且 instrumental)同样不参赛 —— 它是信号不是候选。
        let withMarker = tie + [cand("lrclib", -1, [], instrumental: true)]
        expectEqual(LyricsVerdictBuilder.ranked(withMarker).count, 2, "参赛: 纯音乐标记不参与排名")
        expectEqual(LyricsVerdictBuilder.sharedTerms(among: withMarker), [term("duration", 250), term("consensus", 250)],
                    "共有项: 只看参赛的两条,不被纯音乐标记的空 terms 清零")

        // 否决性负分要**冠军自己没有**才算 —— 两边都吃了同一项就不是胜负手。
        let bothPenalized = [
            cand("qq", 400, [("duration", 300), ("versionTags", -600), ("lines", 700)]),
            cand("kugou", 100, [("duration", 300), ("versionTags", -600), ("lines", 400)]),
        ]
        expectEqual(LyricsVerdictBuilder.build(candidates: bothPenalized, winner: "qq"), nil,
                    "判词: 冠军也吃了同一项负分 → 它解释不了分差,不算胜负手")
    }

    // ---- 「源里有歌、无词」判据(EnrichSourcePresence)----
    //
    // 网易云 url 只在真的匹配到曲目时才写;QQ 那条有"搜索页兜底"这一档,不需要网络就能拼出来,
    // 不构成"平台上有这首歌"的证据(跟引擎侧 isQQSearchFallbackURL 同一个理由)。
    do {
        expectEqual(P.knownOnSources(neteaseURL: "https://music.163.com/song?id=3421955553", qqMusicURL: nil), true,
                    "源里有歌: 网易云拿到 song id 即算")
        expectEqual(P.knownOnSources(neteaseURL: nil, qqMusicURL: "https://y.qq.com/n/ryqq/songDetail/0015Wy5y3rO14w"), true,
                    "源里有歌: QQ songDetail 页算")
        expectEqual(P.knownOnSources(neteaseURL: "", qqMusicURL: "https://y.qq.com/n/ryqq/search?w=%E8%8C%83%E9%80%B8%E8%87%A3+%E9%9D%A9%E5%91%BD"), false,
                    "源里有歌: QQ 搜索页兜底不算(本地拼的,不是证据)")
        expectEqual(P.knownOnSources(neteaseURL: nil, qqMusicURL: nil), false, "源里有歌: 两个都没有就是没有")

        // 没词的原因,从 JSONSerialization 解出来的条目取(歌词管理建列表那条路;遥测那条在 telemetry 组)。
        func miss(_ json: String) -> TelemetryLyricsMiss? {
            P.missReason(entry: (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:])
        }
        let listedURL = #""netease_url":"https://music.163.com/song?id=1""#
        expectEqual(miss(#"{"lyrics_decision":{"sources_reached":true}}"#), .notFound, "没词的原因: 各源都答了没有这首,是没找到,不是没应答")
        expectEqual(miss("{\(listedURL),\"lyrics_decision\":{\"sources_reached\":false}}"), .noReply, "没词的原因: 一个源都没应答,排在收录前面")
        expectEqual([miss(#"{"lyrics_decision":{}}"#), miss("{\(listedURL),\"lyrics_decision\":{\"sources_responded\":[]}}"), miss("{\(listedURL)}")],
                    [nil, nil, nil], "没词的原因: 老判决没记有没有应答、也没候选的,和没有判决的,判不出就不猜")
        expectEqual([miss(#"{"lyrics_decision":{"sources_responded":["soda"]}}"#), miss("{\(listedURL),\"lyrics_decision\":{\"sources_responded\":[\"qq\"]}}")],
                    [.notFound, .listed], "没词的原因: 老判决里有源给过候选就是应答过,再按收录没收录分")
    }

    // ---- 最近一次解析时刻(EnrichLookupTime)----
    //
    // 记录用 JSONSerialization 解(整数是 NSNumber),跟 EnrichCacheStore 读缓存同一条路。
    do {
        func entry(_ json: String) -> [String: Any] {
            ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]) ?? [:]
        }
        expectEqual(T.latest(in: entry(#"{"ts":1790399265,"lyrics_fill_ts":1791263741}"#))?.timeIntervalSince1970, 1791263741,
                    "解析时刻: 没词的歌补搜过(手动重新自动匹配也写 lyrics_fill_ts)就取补搜那次,不是首次解析的 ts")
        expectEqual(T.latest(in: entry(#"{"ts":1790399265,"lyrics_retry_ts":1790500000,"lyrics_rescore_ts":1790600000}"#))?.timeIntervalSince1970,
                    1790600000, "解析时刻: 升级重试、重评谁晚取谁")
        expectEqual(T.latest(in: entry(#"{"ts":1790399265}"#))?.timeIntervalSince1970, 1790399265,
                    "解析时刻: 只解析过一次就是 ts")
        expectEqual(T.latest(in: entry(#"{"ts":0}"#)), nil, "解析时刻: 全是 0 或缺失为 nil")
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let enrich = try? String(contentsOfFile: repoRoot.appendingPathComponent("lyrimuse-engine/enrich.go").path,
                                    encoding: .utf8) {
            for field in T.fields {
                expectEqual(enrich.contains("json:\"\(field)\"") || enrich.contains("json:\"\(field),omitempty\""), true,
                            "解析时刻: \(field) 要跟引擎 enrichEntry 的 JSON 标签一致,改名不会编译失败,只会让日期停在旧值")
            }
        } else {
            expectEqual(true, false, "解析时刻: 读不到 lyrimuse-engine/enrich.go(路径挪了?)")
        }
    }

    // ---- 补空扫描通道(LyricsFillSweep)----
    //
    // 请求文件的形状是引擎侧 parseLyricsFillRequest 的契约:一行 "all" 或每行一个 key;
    // 进度文件是引擎的 lyricsFillStatus 逐字段 JSON。两侧各自有测试,这里钉 Swift 这半。
    do {
        expectEqual(LyricsFillSweep.requestBody(keys: []), "all\n", "补空请求: 空 keys = 全部")
        expectEqual(LyricsFillSweep.requestBody(keys: ["周杰伦|晴天|叶惠美", "A|B|C"]), "周杰伦|晴天|叶惠美\nA|B|C\n",
                    "补空请求: 指定 key 一行一个、末尾换行")
        let json = """
        {"running":true,"manual":true,"total":82,"done":3,"filled":1,"current":"范逸臣|革命|無樂不作","startedAt":1788700000,"updatedAt":1788700100}
        """
        let info = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data(json.utf8))
        expectEqual(info?.running, true, "补空进度: running 解出来")
        expectEqual(info?.total, 82, "补空进度: total")
        expectEqual(info?.current, "范逸臣|革命|無樂不作", "补空进度: current")
        expectEqual(info?.finishedAt, nil, "补空进度: 跑着的时候没有 finishedAt(omitempty)")
        let done = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":false,"manual":false,"total":40,"done":40,"filled":6,"startedAt":1,"updatedAt":2,"finishedAt":3,"cancelled":true}
        """.utf8))
        expectEqual(done?.cancelled, true, "补空进度: cancelled 解出来")
        expectEqual(done?.finishedAt, 3, "补空进度: finishedAt 解出来")
        expectEqual(done?.isOffline, false, "补空进度: 没有 offline 键(omitempty)读成 false")
        let offline = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":false,"manual":true,"total":80,"done":12,"filled":3,"startedAt":1,"updatedAt":2,"finishedAt":3,"offline":true}
        """.utf8))
        expectEqual(offline?.isOffline, true, "补空进度: 断网停下的 offline 解出来")
        expectEqual(info?.skippedCount, 0, "补空进度: 没有 skipped 键(omitempty / 旧版)读成 0")
        expectEqual(info?.recent, nil, "补空进度: 没有 recent 键读成 nil")
        let detailed = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":true,"manual":true,"total":167,"done":10,"filled":3,"skipped":2,"startedAt":1,"updatedAt":2,
         "recent":[{"key":"范逸臣|革命|無樂不作","result":"filled"},{"key":"A|B|C","result":"missed"}]}
        """.utf8))
        expectEqual(detailed?.skippedCount, 2, "补空进度: skipped 解出来")
        expectEqual(detailed?.deferredCount, 0, "全量进度: 没有 deferred 键(omitempty / 旧版)读成 0")
        let deferred = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":true,"manual":true,"full":true,"total":5000,"done":10,"filled":3,"deferred":2,"startedAt":1,"updatedAt":2}
        """.utf8))
        expectEqual(deferred?.deferredCount, 2, "全量进度: deferred 解出来")
        expectEqual(detailed?.missedCount, 5, "补空进度: 没找到 = done - filled - skipped")
        expectEqual(detailed?.recent?.first, LyricsFillSweep.Info.Recent(key: "范逸臣|革命|無樂不作", result: "filled"),
                    "补空进度: recent 解出来、新的在前")
        expectEqual(LyricsFillSweep.displayName(key: "范逸臣|革命|無樂不作"), "革命 — 范逸臣", "补空进度: key 显示成「歌名 — 歌手」")
        expectEqual(LyricsFillSweep.displayName(key: "|革命|"), "革命", "补空进度: 歌手空只写歌名")
        expectEqual(LyricsFillSweep.displayName(key: "没有竖线"), "没有竖线", "补空进度: 拆不开原样显示")
        let eta = LyricsFillSweep.Info(running: true, manual: true, total: 100, done: 10, filled: 0, current: nil,
                         startedAt: 1_000, updatedAt: 1_200, finishedAt: nil, cancelled: nil)
        expectEqual(LyricsFillSweep.remainingSeconds(eta, now: Date(timeIntervalSince1970: 1_200), fallbackSecondsPerTrack: 20), 1_800,
                    "补空剩余: 按这一轮实测速度(200 秒 10 首)外推剩下 90 首")
        let fresh = LyricsFillSweep.Info(running: true, manual: true, total: 30, done: 0, filled: 0, current: nil,
                           startedAt: 1_000, updatedAt: 1_000, finishedAt: nil, cancelled: nil)
        expectEqual(LyricsFillSweep.remainingSeconds(fresh, now: Date(timeIntervalSince1970: 1_005), fallbackSecondsPerTrack: 20), 600,
                    "补空剩余: 一首都没跑完时按估计值")

        // 请求写下、引擎还没接手:按钮置灰的那几秒。
        func sweepInfo(running: Bool, startedAt: Int64, filled: Int = 0) -> LyricsFillSweep.Info {
            LyricsFillSweep.Info(running: running, manual: true, total: 10, done: 0, filled: filled, current: nil,
                   startedAt: startedAt, updatedAt: startedAt, finishedAt: running ? nil : startedAt, cancelled: nil)
        }
        let asked = Date(timeIntervalSince1970: 1_788_700_000.6)
        expectEqual(LyricsFillSweep.isPending(requestedAt: nil, status: nil, now: asked), false, "补空等待: 没点过就不在等")
        expectEqual(LyricsFillSweep.isPending(requestedAt: asked, status: nil, now: asked.addingTimeInterval(1)), true,
                    "补空等待: 状态文件还没有(引擎这个进程没跑过)时在等")
        expectEqual(LyricsFillSweep.isPending(requestedAt: asked, status: sweepInfo(running: false, startedAt: 1_788_600_000),
                                now: asked.addingTimeInterval(2)), true,
                    "补空等待: 状态文件还是上一轮的就接着等")
        expectEqual(LyricsFillSweep.isPending(requestedAt: asked, status: sweepInfo(running: true, startedAt: 1_788_700_001),
                                now: asked.addingTimeInterval(2)), false,
                    "补空等待: 出现晚于请求的一轮就是接手了")
        expectEqual(LyricsFillSweep.isPending(requestedAt: asked, status: sweepInfo(running: false, startedAt: 1_788_700_000),
                                now: asked.addingTimeInterval(2)), false,
                    "补空等待: 一条候选都没有、一开工就收尾的那一轮也算接手(按整秒比)")
        expectEqual(LyricsFillSweep.isPending(requestedAt: asked, status: nil, now: asked.addingTimeInterval(LyricsFillSweep.pendingTimeout + 1)), false,
                    "补空等待: 引擎没在跑,等超时就放弃、按钮恢复")

        // 扫描期间什么时候值得整份重读缓存。
        let r1 = sweepInfo(running: true, startedAt: 100)
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: r1, current: r1), false,
                    "补空重读: 同一轮、没补出东西 → 不重读(缓存文件每条都变,列表上什么都没变)")
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: r1, current: sweepInfo(running: true, startedAt: 100, filled: 1)), true,
                    "补空重读: 补出了一首 → 重读")
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: r1, current: sweepInfo(running: false, startedAt: 100)), true,
                    "补空重读: 这一轮结束 → 重读一次收尾")
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: r1, current: sweepInfo(running: true, startedAt: 200)), true,
                    "补空重读: 换了一轮 → 重读")
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: nil, current: r1), true, "补空重读: 第一次读到状态 → 重读")
        expectEqual(LyricsFillSweep.changesVisibleRows(previous: nil, current: nil), false, "补空重读: 从没跑过 → 不因它重读")

        // 自动那一轮因为低电量模式停着:引擎在进度里带 pausedLowPower(键名同 lyricsFillStatus),那一行写「已暂停」。
        func receipt(_ json: String) -> LyricsFillSweep.Receipt? {
            LyricsFillSweep.receipt(try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data(json.utf8)))
        }
        expectEqual(receipt(#"{"running":false,"manual":false,"total":40,"done":12,"filled":5,"startedAt":1,"updatedAt":2,"finishedAt":2,"pausedLowPower":true}"#),
                    .pausedLowPower, "补空暂停: 低电量停下、还有剩的 → 已暂停,不写「上次自动匹配」")
        expectEqual(receipt(#"{"running":false,"manual":false,"total":0,"done":0,"filled":0,"startedAt":0,"updatedAt":2,"pausedLowPower":true}"#),
                    .pausedLowPower, "补空暂停: 到点就开着低电量、一轮都没跑过 → 已暂停")
        expectEqual(receipt(#"{"running":false,"manual":true,"full":true,"total":9,"done":9,"filled":1,"startedAt":1,"updatedAt":2,"finishedAt":2,"pausedLowPower":true}"#),
                    .pausedLowPower, "补空暂停: 文件里留着全量那一轮的数也照写")
        expectEqual(receipt(#"{"running":true,"manual":true,"total":40,"done":12,"filled":5,"startedAt":1,"updatedAt":2,"pausedLowPower":true}"#),
                    nil, "补空暂停: 手动在跑 → 不写")
        expectEqual(receipt(#"{"running":true,"manual":false,"total":28,"done":0,"filled":0,"startedAt":3,"updatedAt":3}"#),
                    nil, "补空暂停: 关掉低电量接着跑 → 回到进度")
        expectEqual(receipt(#"{"running":false,"manual":false,"total":40,"done":40,"filled":9,"startedAt":1,"updatedAt":2,"finishedAt":2}"#),
                    .counts(done: 40, filled: 9), "补空暂停: 搜完了 → 写上一轮的结果")
        expectEqual(receipt(#"{"running":false,"manual":true,"total":40,"done":3,"filled":0,"startedAt":1,"updatedAt":2,"finishedAt":2,"offline":true}"#),
                    .offline, "补空收据: 断网停下 → 说原因")
        expectEqual([receipt(#"{"running":false,"manual":true,"total":0,"done":0,"filled":0,"startedAt":1,"updatedAt":2,"finishedAt":2}"#),
                     receipt(#"{"running":false,"manual":true,"full":true,"total":9,"done":9,"filled":1,"startedAt":1,"updatedAt":2,"finishedAt":2}"#),
                     LyricsFillSweep.receipt(nil)], [nil, nil, nil], "补空收据: 一首没搜、全量那一轮、没跑过都不给")

        // 收尾通知:只弹这个进程里结束的、用户点出来的那一轮。
        func finished(manual: Bool = true, full: Bool? = nil, done: Int = 10, filled: Int = 3, skipped: Int? = 2,
                      startedAt: Int64 = 2_000, cancelled: Bool? = nil, offline: Bool? = nil) -> LyricsFillSweep.Info {
            LyricsFillSweep.Info(running: false, manual: manual, full: full, total: 10, done: done, filled: filled, current: nil,
                   startedAt: startedAt, updatedAt: startedAt + 60, finishedAt: startedAt + 60,
                   cancelled: cancelled, offline: offline, skipped: skipped)
        }
        expectEqual(LyricsFillSweep.finishNotice(finished(), startedSince: 1_000, sawRunning: false),
                    .fillDone(done: 10, filled: 3, missed: 5, skipped: 2), "收尾通知: 手动补搜跑完 → 结果(没找到 = 10 − 3 − 2)")
        expectEqual(LyricsFillSweep.finishNotice(finished(offline: true), startedSince: 1_000, sawRunning: false),
                    .fillOffline(done: 10, filled: 3), "收尾通知: 手动补搜断网停下 → 说原因")
        expectEqual(LyricsFillSweep.finishNotice(finished(manual: false), startedSince: 1_000, sawRunning: true), nil,
                    "收尾通知: 每天自动跑的补空不弹")
        expectEqual(LyricsFillSweep.finishNotice(finished(cancelled: true), startedSince: 1_000, sawRunning: true), nil,
                    "收尾通知: 被停下的不弹(用户自己按的,或重启打断)")
        expectEqual(LyricsFillSweep.finishNotice(finished(full: true, done: 5_300, filled: 412), startedSince: 1_000, sawRunning: false),
                    .fullDone(done: 5_300, filled: 412), "收尾通知: 全量扫库跑完 → 整场累计的数")
        expectEqual(LyricsFillSweep.finishNotice(finished(full: true, offline: true), startedSince: 1_000, sawRunning: false), .fullOffline,
                    "收尾通知: 全量扫库断网暂停")
        expectEqual(LyricsFillSweep.finishNotice(finished(startedAt: 500), startedSince: 1_000, sawRunning: false), nil,
                    "收尾通知: App 启动前就结束的上一轮收据不弹")
        expectEqual(LyricsFillSweep.finishNotice(finished(startedAt: 500), startedSince: 1_000, sawRunning: true),
                    .fillDone(done: 10, filled: 3, missed: 5, skipped: 2), "收尾通知: 开工早于启动、但看见过它在跑 → 照弹")
        expectEqual(LyricsFillSweep.finishNotice(sweepInfo(running: true, startedAt: 2_000), startedSince: 1_000, sawRunning: true), nil,
                    "收尾通知: 还在跑不弹")
        expectEqual(LyricsFillSweep.finishNotice(finished(done: 0, filled: 0, skipped: nil), startedSince: 1_000, sawRunning: false),
                    .fillDone(done: 0, filled: 0, missed: 0, skipped: 0), "收尾通知: 一首候选都没有也弹(说没有需要补搜的)")
        let notifier = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LyricsSweepNotifier.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private func poll()", in: notifier), "Task.detached(priority: .utility)")
                    && sourceHas(sourceBody("private func poll()", in: notifier), "LyricsFillSweep.current")
                    && !sourceHas(sourceBody("private func tick(", in: notifier), "LyricsFillSweep.current"), true,
                    "收尾通知(契约): 状态文件在后台读,主线程上不 stat")
        // 歌词管理、设置页歌词库的轮询:两份状态文件都经 readWithFullScan 在后台读,别处不同步读(14 章决策 194)。
        let fillSweepSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/LyricsFillSweep.swift"), encoding: .utf8)) ?? ""
        let pendingBody = sourceBody("public static func isPending(status: Info?) -> Bool", in: fillSweepSource)
        expectEqual(sourceHas(sourceBody("public static func readWithFullScan()", in: fillSweepSource),
                              "await Task.detached(priority: .utility) { (current, LyricsFullScan.current) }.value")
                    && appCodeOccurrences(of: "LyricsFullScan.current") == ["LyrimuseCore/Local/LyricsFillSweep.swift"]
                    && appCodeOccurrences(of: "LyricsFillSweep.current") == ["lyrimuse/Settings/LyricsSweepNotifier.swift"]
                    && sourceHas(pendingBody, "requestLock.lock()") && !pendingBody.contains("current")
                    && !pendingBody.contains(" lock.lock()"), true,
                    "扫库状态(契约): 两份状态文件只在后台读;判 pending 用传进来的状态、不跟读文件抢同一把锁")
        let managerSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"), encoding: .utf8)) ?? ""
        let decisionSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager/LyricsDecisionSheet.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceCount(managerSource, "await LyricsFillSweep.readWithFullScan()") == 2
                    && sourceHas(managerSource, "LyricsFillSweep.isPending(status: sweep)")
                    && sourceHas(managerSource, "fullScan: fullScanState)")
                    && sourceHas(decisionSource, "let current = fullScan, current.scoringVersion > 0"), true,
                    "歌词管理(契约): 窗口可见时的轮询在后台读状态文件,决策面板用歌词管理读好的打分版本")
        let statsSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LyricsLibraryStats.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceCount(statsSource, "await LyricsFillSweep.readWithFullScan()") == 2
                    && sourceHas(statsSource, "LyricsFillSweep.isPending(status: sweep)"), true,
                    "设置页歌词库(契约): 页面可见时的轮询在后台读状态文件")
    }

    // ---- 全量重新扫库(LyricsFullScan)的状态文件 ----
    //
    // 待跟进的条数由引擎按它的分层规则数好发布(`pending`),App 只显示;这里钉状态文件里各个键
    // 缺席时怎么读、两个入口确实只读这个数。
    do {
        // 状态文件:引擎用 omitempty,没有待续的一轮时 active/startedAt 整个键都不出现。
        // 声明成非可选会让这份文件整个解不开,连打分版本号也一起读不到 —— 那才是真正的故障。
        let idle = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":19,"updatedAt":1789500000}
        """.utf8))
        expectEqual(idle?.scoringVersion, 19, "全量状态: 版本号解出来")
        expectEqual(idle?.scoringRevision, 0, "全量状态: 修订号缺席(正式版 / 老引擎)读成 0")
        expectEqual(idle?.active, false, "全量状态: active 缺席 = 没有待续的一轮,不是解码失败")
        let revised = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":29,"scoringRevision":1,"updatedAt":1789500000}
        """.utf8))
        expectEqual(revised?.scoringRevision, 1, "全量状态: 开发修订号解出来")
        let resuming = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":19,"active":true,"startedAt":1789500000,"updatedAt":1789600000}
        """.utf8))
        expectEqual(resuming?.active, true, "全量状态: 待续标记解出来")
        expectEqual(resuming?.startedAt, 1789500000, "全量状态: 起始时刻解出来")

        // 每首耗时估计由引擎发布。界面此前写死 25 秒,引擎把全量
        // 那一档 gap 从 15 秒改成 5 秒时那个数当场就错了、还没有任何东西会报错 —— 跟
        // scoringVersion 不能硬编码同一条理由,所以走同一份状态文件。
        let paced = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":19,"updatedAt":1789500000,"secondsPerTrack":10}
        """.utf8))
        expectEqual(paced?.secondsPerTrack, 10, "全量状态: 每首耗时估计解出来")
        // 老引擎的文件里没有这个键(omitempty),必须读成 0 让调用方退回兜底,
        // 而不是让整份文件解不开 —— 那会连版本号一起丢掉,整行界面消失。
        expectEqual(idle?.secondsPerTrack, 0, "全量状态: 老引擎没这个键时读成 0,不是解码失败")
        // 「扫描间隔」换档后预计时长当场跟着变:发布值去掉它当时的间隔、换上新档;老引擎没写间隔就原样用。
        let stamped = FS.State(scoringVersion: 19, active: false, secondsPerTrack: 13, sweepGapSecs: 5)
        expectEqual(FS.secondsPerTrack(stamped, gapSecs: 2), 10, "扫描间隔: 13 秒(5 秒间隔)换到 2 秒档是 10 秒")
        expectEqual(FS.secondsPerTrack(stamped, gapSecs: 5), 13, "扫描间隔: 同一档原样")
        expectEqual(FS.secondsPerTrack(FS.State(scoringVersion: 19, active: false, secondsPerTrack: 13), gapSecs: 2), 13,
                    "扫描间隔: 老引擎没写间隔时不换算")
        expectEqual(FS.secondsPerTrack(FS.State(scoringVersion: 19, active: false), gapSecs: 2), nil,
                    "扫描间隔: 没有发布值交给调用方兜底")
        let decodedGap = try? JSONDecoder().decode(FS.State.self, from: Data(#"{"scoringVersion":19,"updatedAt":1,"secondsPerTrack":13,"sweepGapSecs":5}"#.utf8))
        expectEqual(decodedGap?.sweepGapSecs, 5, "扫描间隔: 状态文件里的 sweepGapSecs 解出来")
        // 待跟进的条数:0 是「无待重新匹配的歌曲」,键不在是「还没数过」(界面不显示数字),两者要分得开。
        let counted = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":19,"updatedAt":1789500000,"pending":5472}
        """.utf8))
        expectEqual(counted?.pending, 5472, "全量状态: 引擎数好的待跟进条数解出来")
        let caughtUp = try? JSONDecoder().decode(F.State.self, from: Data("""
        {"scoringVersion":19,"updatedAt":1789500000,"pending":0}
        """.utf8))
        expectEqual(caughtUp?.pending, 0, "全量状态: 0 = 已全部跟进")
        expectEqual(idle != nil && idle?.pending == nil, true, "全量状态: 没有这个键读成 nil(还没数过),不是解码失败")
        // 两个入口只显示引擎发布的数,App 不再留分层规则的镜像(源码契约)。
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func appSource(_ path: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let statsPanel = appSource("Settings/LyricsLibraryStats.swift")
        let managerView = appSource("LyricsManager/LyricsManagerView.swift")
        let cacheStore = appSource("LyricsManager/EnrichCacheStore.swift")
        expectEqual(statsPanel.contains("if let state = fullScanState, let pending = state.pending {")
                    && managerView.contains("pending: state.pending ?? 0"), true,
                    "全量待跟进: 设置页与歌词管理都读引擎发布的数")
        expectEqual(cacheStore.contains("fullScanTier") || cacheStore.contains("pollutedKeys")
                    || statsPanel.contains("fullScanPendingCount"), false,
                    "全量待跟进: App 不再按分层规则自己数")
        // 决策面板的「旧版评分规则」按引擎发布的打分版本号判,App 不写死一份;主版本号、开发修订号
        // 两段一起比(源码契约)。
        let decisionSheet = appSource("LyricsManager/LyricsDecisionSheet.swift")
        expectEqual(decisionSheet.contains("let current = fullScan, current.scoringVersion > 0")
                    && decisionSheet.contains("(version, decision.scoringRevision ?? 0) < (current.scoringVersion, current.scoringRevision)")
                    && !decisionSheet.contains("currentLyricsScoringVersion"), true,
                    "旧版评分规则: 按引擎发布的打分版本号与修订号判,不写死")
        // 没存过位置时按 defaultWindowSize 开窗:场景要挂 .defaultSize,只写根视图的 idealWidth 会按最小尺寸开(11 章决策 129)。
        expectEqual(sourceHas(appSource("App.swift"), "LyricsManagerView() } .defaultSize(LyricsManagerView.defaultWindowSize)")
                    && sourceHas(managerView, "idealWidth: Self.defaultWindowSize.width")
                    && sourceHas(managerView, "idealHeight: Self.defaultWindowSize.height"), true,
                    "窗口尺寸: 首次打开按默认尺寸,不是最小尺寸")

        // 请求动词。引擎侧 parseLyricsFillRequest 认的是这一个词,写错一个字母就会被
        // 当成一个不存在的缓存 key、空跑一轮,而且**不报错**。
        expectEqual(LyricsFillSweep.requestBody(keys: ["full"]), "full\n",
                    "全量请求: 动词就是 full,跟引擎的 parseLyricsFillRequest 对齐")
        // 进度文件多一个 full 字段,而补空那一轮不写它(omitempty)——两边都要解得动。
        let fullRunning = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":true,"manual":true,"full":true,"total":5472,"done":12,"filled":3,"startedAt":1,"updatedAt":2}
        """.utf8))
        expectEqual(fullRunning?.isFullScan, true, "全量进度: full 字段解出来")
        expectEqual(fullRunning?.total, 5472, "全量进度: total 是全量的量级")
        let fillRunning = try? JSONDecoder().decode(LyricsFillSweep.Info.self, from: Data("""
        {"running":true,"manual":true,"total":104,"done":3,"filled":1,"startedAt":1,"updatedAt":2}
        """.utf8))
        expectEqual(fillRunning?.total, 104, "全量进度: 补空那一轮照常解得动")
        expectEqual(fillRunning?.isFullScan, false,
                    "全量进度: 补空那一轮不写 full 字段,必须读成 false 而不是解码失败")
    }

    // ---- 「解析决策」面板里的纯音乐标记----
    //
    // 对拍问「它怎么是空的,并且是 -1?」:面板最后一行只有一个 LRCLIB 徽章和一个红色
    // -1,标题/歌手/专辑/打分明细全空。那不是候选,是引擎借候选列表搭车传出来的
    // 「这首是纯音乐」信号(见 LyricsDecisionRow 头注)。
    do {
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: true, score: -1), true,
                    "纯音乐标记: 引擎塞的那条就是 instrumental=true + 负分")
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: nil, score: -1), false,
                    "纯音乐标记: 老存档没有 instrumental 字段(nil),只能继续按普通候选显示 —— 存档不能事后补")
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: false, score: -1), false,
                    "纯音乐标记: 负分但没标 instrumental 的,是被判废的真候选,不是标记")
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: true, score: 0), false,
                    "纯音乐标记: 第二道保险 —— 非负分不算标记")
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: true, score: 1208), false,
                    "纯音乐标记: 万一某个源既给了词又标 instrumental,那是能被选中的真候选,不许当空壳吞掉")
        expectEqual(LyricsDecisionRow.isInstrumentalMarker(instrumental: nil, score: 1208), false,
                    "纯音乐标记: 普通胜者不受影响")
    }

    // 面板与「拷贝」出去的纯文本必须**用同一个判据**分流 —— 界面上改好了、拷出去还是
    // 一行看不懂的 "LRCLIB · -1",等于没修(这个面板存在的意义就是贴进 issue 复盘)。
    //
    // 重设计时口径**扩了一类**:不参赛的其实有两种,纯音乐标记(148 行)和
    // 被判不可用的候选(604 行 / 301 个条目,rejectPlainTextOnly 占大头)。当初对拍问
    // 「它怎么是空的,并且是 -1?」时只修了前者,后者还印着红色 -1 —— 而它**常见 4 倍**。
    // 两类现在共用 sidelinedRow,守卫也一起盯。
    do {
        let sheet = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("Sources/lyrimuse/LyricsManager/LyricsDecisionSheet.swift")
        if let text = try? String(contentsOfFile: sheet.path, encoding: .utf8) {
            // 判据本身住在 Core(LyricsScoredCandidate.isInstrumentalMarker → LyricsDecisionRow),
            // 面板只负责调用 —— 渲染和 dumpLines 两处都要调,少一处就是一边对一边错。
            let marker = text.components(separatedBy: "isInstrumentalMarker").count - 1
            expectEqual(marker >= 2, true,
                        "不参赛的候选: 面板渲染和 dumpLines 都要走 isInstrumentalMarker,实际 \(marker) 处")
            let rejected = text.components(separatedBy: "isRejected").count - 1
            expectEqual(rejected >= 2, true,
                        "不参赛的候选: 被拒那一类同样要两处都分流,实际 \(rejected) 处")
            expectEqual(text.contains("sidelinedRow"), true,
                        "不参赛的候选: 走自己那条渲染分支,不混进 candidateRow")
            // 这两类都绝不能再印分数:存档里它们的 score 恒为 -1,那是让选词函数跳过这条的
            // 手段,不是对歌词的评价。 只禁**裸印分数**,不禁把 score 传给 explanation ——
            // 后者对被拒的候选吐的是「不可用:X」那句话,正是这里要显示的东西。
            if let start = text.range(of: "private func sidelinedRow"),
               let end = text.range(of: "private func scoreBar") {
                let row = String(text[start.lowerBound..<end.lowerBound])
                expectEqual(row.contains("Text(\"\\(c.score)\")"), false,
                            "不参赛的候选: 不准裸印分数(-1 是内部实现细节,印出来只会让人以为某个源给了份烂词)")
            } else {
                expectEqual(true, false, "不参赛的候选: 找不到 sidelinedRow / scoreBar(改名了?)")
            }
        } else {
            expectEqual(true, false, "不参赛的候选: 读不到 LyricsDecisionSheet.swift(路径挪了?)")
        }
    }

    // ---- 「本轮输入与过程」的版面 ----
    //
    // 会**静默**退回去的就是下面这几条 —— 改回一整句话不会编译报错,
    // 只会在某首专辑名长的歌上重新变成一团。
    do {
        let sheet = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("Sources/lyrimuse/LyricsManager/LyricsDecisionSheet.swift")
        if let text = try? String(contentsOfFile: sheet.path, encoding: .utf8) {
            // ① 查询词是**一行一个字段**的表,不是拼成一句话。老写法
            // `查询词：歌手「A」歌名「B」专辑「C」` 在真实曲目上要折两行,而折下来那半行
            // 的左边缘跟下一个字段的行首重合,读的人分不出是续行还是新字段。
            let labels = text.components(separatedBy: "inputFieldLabel(").count - 1
            expectEqual(labels >= 9, true,
                        "输入与经过: 各字段(歌手/歌名/专辑/时长/已返回候选/未返回候选/未应答/已跳过)各占一行 + 定义处,实际 \(labels) 处")
            // 那句拼起来的「查询词：%@」只剩「拷贝」出去的纯文本在用 —— 纯文本没有列可对齐。
            if let start = text.range(of: "private func inputsSection"),
               let end = text.range(of: "// MARK: - 候选表") {
                let section = String(text[start.lowerBound..<end.lowerBound])
                expectEqual(section.contains("查询词：%@"), false,
                            "输入与经过: 界面上不准再把几个字段拼成一句「查询词：…」(那是 dumpLines 专用)")
                expectEqual(section.contains("sourceNamesText(replies.candidates, dimmed: false)"), true,
                            "输入与经过: 返回候选那行的源名带各自品牌色,跟下面候选表里的胶囊对得上")
                expectEqual(section.contains("dimmed: true"), true,
                            "输入与经过: 没给候选的那几行统一压暗 —— 两行一亮一暗,不读标签也分得出")
            } else {
                expectEqual(true, false, "输入与经过: 找不到 inputsSection / 候选表分界(改名了?)")
            }
            // ② 逐段上色走 AttributedString,不准回到 `Text(a) + Text(b)` ——
            // 那个 `+` 在 macOS 26 SDK 里已 deprecated(本仓部署目标 14,现在不报警告,
            // 抬部署目标那天会突然冒一片)。
            for fn in ["private func sourceNamesText", "private func groupQueriesLine"] {
                guard let start = text.range(of: fn) else {
                    expectEqual(true, false, "输入与经过: 找不到 \(fn)")
                    continue
                }
                let body = String(text[start.lowerBound...].prefix(1400))
                expectEqual(body.contains("AttributedString"), true,
                            "输入与经过: \(fn) 逐段上色用 AttributedString,别退回 deprecated 的 Text + Text")
            }
            // ③ 界面把「哪一轮」和「问了谁」拆成了两行,但**拷贝出去的纯文本仍然合成一行**
            // (纯文本没有字重和缩进可用,拆行反而更难读)——靠 groupHeading 复用 groupScopeText
            // 兜住。少了这一步,拷出去的那份会静默丢掉「只问 X、Y」。
            expectEqual(text.contains("private func groupScopeText"), true,
                        "输入与经过: 问的范围抽成 groupScopeText,界面与拷贝共用一份")
            if let start = text.range(of: "private func groupHeading") {
                let heading = String(text[start.lowerBound...].prefix(400))
                expectEqual(heading.contains("groupScopeText"), true,
                            "输入与经过: groupHeading(拷贝那条路)必须走 groupScopeText,否则纯文本丢掉「只问 X、Y」")
            }
        } else {
            expectEqual(true, false, "输入与经过: 读不到 LyricsDecisionSheet.swift(路径挪了?)")
        }
    }

    // ---- 候选行:折叠态一个字都不印,「差在哪」住在展开态 ----
    //
    // 两步改法的落点。第一步治**措辞**:冠军行摊绝对分、落选行摊差值,两行却是同一个格式
    // (`名字 ±数字`)、同字号同颜色,而这批项名多是「有没有」型判断 ——「与当前播放器同源
    // -250」字面意思是"因为跟播放器同源而被扣 250 分",这句话压根不成立。第二步治**重复**:
    // 白话化之后七条候选就是七行几乎一样的「比胜者少 逐字时间轴 400 · …」,于是折叠态干脆
    // 一个字不印,差值整块搬进展开态。
    // 下面这几条退回去都不会编译报错,只会让面板重新变成一屏读不动的字。
    do {
        let sheet = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("Sources/lyrimuse/LyricsManager/LyricsDecisionSheet.swift")
        if let text = try? String(contentsOfFile: sheet.path, encoding: .utf8) {
            // ① 差值的方向写成话、分值取绝对值 —— 界面和「拷贝」出去的纯文本共用同一句
            //    (定义 1 处 + 展开态 1 处 + dumpLines 1 处)。少了拷贝那处就是两份口径,
            //    而这个面板存在的意义就是贴进 issue 复盘。
            let summary = text.components(separatedBy: "deltaSummary(").count - 1
            expectEqual(summary >= 3, true,
                        "候选行: deltaSummary 要被展开态和 dumpLines 都调到(含定义 ≥3 处),实际 \(summary) 处")
            expectEqual(text.contains("差在：%@"), false,
                        "候选行: 拷贝那条路不准再走「差在：X -250」,跟界面同走 deltaSummary")
            expectEqual(text.contains("private func magnitudeTerms"), true,
                        "候选行: 差值两组取绝对值(方向由「比胜者少 / 多」那句话交代)")
            // ② `if isOpen` 那一块**只有展开分支** —— 这是"外面不印文字"的机械判据。
            // 不能笼统查 `} else {`:同一个函数里 `.onHover` 那行就是
            //    `if inside { push() } else { pop() }`,会误伤。所以钉的是这三行的形状,
            //    多一个 else 分支就是把那七行几乎一样的摘要请回来了。
            if let start = text.range(of: "private func candidateRow"),
               let end = text.range(of: "private func expandedDetail") {
                let row = String(text[start.lowerBound..<end.lowerBound])
                // 判据跟缩进无关:剥掉空白之后,`if isOpen {` 后面必须紧跟展开调用和收尾
                // 花括号,中间不许塞别的。
                let after = (row.components(separatedBy: "if isOpen {").last ?? "")
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .prefix(2).joined(separator: " | ")
                expectEqual(after, "expandedDetail(row, delta: delta) | }",
                            "候选行: 折叠态不准再印任何文字(if isOpen 那块只能有展开分支),实际「\(after)」")
                expectEqual(row.contains("compactTerms("), false,
                            "候选行: candidateRow 不准用带「+」的 compactTerms(那是共有项那一行专用)")
                expectEqual(row.contains("deltaSummary("), false,
                            "候选行: 差值属于展开态,不该在 candidateRow 里")
            } else {
                expectEqual(true, false, "候选行: 找不到 candidateRow / expandedDetail(改名了?)")
            }
            // ③ 差值必须真的在展开态 —— 少了这一处,「差在哪」就只剩「拷贝」出去的纯文本
            //    还留着,界面上彻底消失,等于把整个差值分解废掉。
            if let start = text.range(of: "private func expandedDetail"),
               let end = text.range(of: "private func sidelinedRow") {
                let detail = String(text[start.lowerBound..<end.lowerBound])
                expectEqual(detail.contains("deltaSummary("), true,
                            "候选行: 展开态必须印差值,否则「差在哪」在界面上没有任何入口")
            } else {
                expectEqual(true, false, "候选行: 找不到 expandedDetail / sidelinedRow(改名了?)")
            }
            // ④ 折叠态那两个专用函数已经删了,别让它们随手长回来(长回来就意味着折叠态
            //    又开始印分项了)。
            expectEqual(text.contains("private func plainTerms"), false,
                        "候选行: plainTerms 是折叠态冠军行的遗物,已随折叠态一起删除")
            expectEqual(text.contains("private func championTerms"), false,
                        "候选行: championTerms 同上")
        } else {
            expectEqual(true, false, "候选行: 读不到 LyricsDecisionSheet.swift(路径挪了?)")
        }
    }

    // ---- 确认框的说明文字只在弹出时才算 ----
    //
    // confirmationDialog 的 message 闭包不管弹没弹,每次 body 求值都会执行;这两段要把整库过一遍。
    do {
        let view = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(view.contains("if confirmFullScan { Text(fullScanConfirmMessage) }"), true,
                    "确认框说明: 全量扫库那段按 confirmFullScan 门住,不弹时不把整库过一遍")
        expectEqual(view.contains("if showBatchDeleteConfirm { Text(batchDeleteMessage) }"), true,
                    "确认框说明: 批量删除那段按 showBatchDeleteConfirm 门住")
        expectEqual(view.contains("Text(fullScanConfirmMessage)\n"), false, "确认框说明: 全量扫库那段别改回不门住")
    }

    // ---- 窗口开着时多久问一次磁盘(LyricsManagerRefresh)----
    do {
        expectEqual(LyricsManagerRefresh.shouldPoll(busy: true, sinceLastIdle: 0), true, "列表刷新: 占位行在等 / 扫描在跑时每拍都问")
        expectEqual(LyricsManagerRefresh.shouldPoll(busy: false, sinceLastIdle: 5), false, "列表刷新: 闲着时不每拍都问")
        expectEqual(LyricsManagerRefresh.shouldPoll(busy: false, sinceLastIdle: LyricsManagerRefresh.idleInterval - 0.1), false, "列表刷新: 闲时间隔没到不问")
        expectEqual(LyricsManagerRefresh.shouldPoll(busy: false, sinceLastIdle: LyricsManagerRefresh.idleInterval), true, "列表刷新: 闲时间隔到了就问(窗口一直开着也能看到新补的译文)")
        expectEqual(LyricsManagerRefresh.shouldPoll(busy: false, sinceLastIdle: Date().timeIntervalSince(.distantPast)), true,
                    "列表刷新: 开窗后第一拍就问一次")
        let view = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(view.contains("LyricsManagerRefresh.shouldPoll(busy: busy"), true, "列表刷新: 歌词管理的轮询走这条判定")
        expectEqual(view.contains(".task(id: windowSurface.isVisible)") && view.contains("guard windowSurface.isVisible else { return }"),
                    true, "列表刷新: 窗口看不见时轮询整个停掉(补搜期间不然会跟着反复解析整份缓存)")
        expectEqual(view.contains("LyricsFillSweep.changesVisibleRows(previous: previous, current: sweep)"), true,
                    "列表刷新: 扫描跑着时只在补出一首 / 一轮开始或结束时紧跟,别改回「在跑就每拍重读」")
        expectEqual(view.contains("if let status, status.finishedAt != nil, !status.isFullScan,"), true,
                    "补搜收据: 侧栏「⋯」菜单不拿全量扫库那一轮的累计数当补搜收据")
        let sweepGo = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/lyricsfillsweep.go"), encoding: .utf8)) ?? ""
        expectEqual(sweepGo.contains("`json:\"offline,omitempty\"`"), true,
                    "补搜进度: 引擎写的 offline 键跟 LyricsFillSweep.Info.offline 同名")
    }

    // ---- 搜索框:首尾空白不算关键词(LyricsManagerSearch)/「重新匹配」撑到收尾 ----
    do {
        expectEqual(Q.query("  周杰伦  "), "周杰伦", "搜索框: 去掉首尾半角空格")
        expectEqual(Q.query("\u{3000}晴天\u{3000}"), "晴天", "搜索框: 全角空格同样去掉")
        expectEqual(Q.query("\tBe Alright\n"), "Be Alright", "搜索框: 粘贴带进来的制表符和换行去掉")
        expectEqual(Q.query("周 杰伦"), "周 杰伦", "搜索框: 中间的空格照留")
        expectEqual(Q.query("   "), "", "搜索框: 只有空格等于没搜")
        let view = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(view.contains("let query = LyricsManagerSearch.query(searchText)") && view.contains("committedSearchText = query"),
                    true, "搜索框: 提交时用去掉首尾空白的关键词")
        expectEqual(view.contains("searchText = query"), false, "搜索框: 框里打的内容不改,只是搜的时候不带首尾空白")
        let sheet = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchSheet.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(sheet.contains("artist: LyricsManagerSearch.query(artist),")
                    && sheet.contains("title: LyricsManagerSearch.query(title),")
                    && sheet.contains("album: LyricsManagerSearch.query(album),"),
                    true, "搜索候选歌词: 歌名 / 歌手 / 专辑去掉首尾空白再交出去搜")
        expectEqual(sourceHas(sheet, "storedCandidate = makeStoredCandidate()\n        loadError = nil\n")
                    && sheet.contains("selectedSource = shownCandidates.first?.id")
                    && sheet.contains("EnrichCacheReader.storedEntry(forKey: songKey)")
                    && sheet.contains("LyricsCandidateDuplicates.currentShown(")
                    && sheet.contains("return candidates.filter { $0.id != current.id }")
                    && sheet.contains("ForEach(layout.main) { c in"),
                    true, "搜索候选歌词: 打开就先摆出缓存里在用的那一版并选中,搜到同一份时换成搜到的那条")
        if let current = sheet.range(of: "            currentSection\n"), let header = sheet.range(of: "            candidatesHeader\n") {
            expectEqual(current.lowerBound < header.lowerBound, true,
                        "搜索候选歌词: 在用的那一版单独一块,摆在候选表头上面,不混进搜索结果")
        } else {
            expectEqual(false, true, "搜索候选歌词: 侧栏要有「当前使用」那一块和候选表头")
        }
        expectEqual(sheet.contains("Text(\"\\(searchResults.count)\")"), true, "搜索候选歌词: 候选计数只算搜索结果")
        let serviceSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchService.swift"),
            encoding: .utf8)) ?? ""
        let quickWindow = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsQuickSearchWindow.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sheet, "            importedSection\n            currentSection\n")
                    && sourceHas(sheet, "            importedCandidate = nil\n            takePendingImport()\n")
                    && sheet.contains("(importedCandidate.map { [$0] } ?? []) + (current.map { [$0] } ?? []) + searchResults")
                    && quickWindow.contains("markManual: candidate.isImported || AppSettings.shared.manualPickLocksLyrics")
                    && serviceSource.contains("var isImported = false") && serviceSource.contains("imported.isImported = true"), true,
                    "导入歌词: 导入的那条单独一块摆在「当前使用」上面、换歌清掉、能预览,采用时一律按手改锁定")
        let storeSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/EnrichCacheStore.swift"),
            encoding: .utf8)) ?? ""
        let batchSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsBatchImport.swift"),
            encoding: .utf8)) ?? ""
        let planSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Lyrics/LyricsBatchImportPlan.swift"),
            encoding: .utf8)) ?? ""
        let snapshotThenCommit = storeSource.range(of: "guard await takeAutoSnapshot(reason: \"import\"").flatMap { snap in
            storeSource.range(of: "commit(\"import_lyrics_batch\"").map { snap.lowerBound < $0.lowerBound }
        } ?? false
        expectEqual(snapshotThenCommit
                    && view.contains("LyricsBatchImportSheet(folder: request.folder)") && view.contains("chooseBatchImportFolder()")
                    && batchSource.contains("[\"plan-lyrics-import\", staging.path]")
                    && batchSource.contains("environment: LyrimusePaths.engineProcessEnvironment()")
                    && planSource.contains("case prefer, manual, fill")
                    && planSource.contains("case .unmatched: return item.canStore == true && !notStored.contains(item.id)")
                    && batchSource.contains("[\"id\": item.id, \"key\": \"\", \"store\": true]"), true,
                    "导入歌词文件夹: 歌词管理「⋯」里的入口弹预览面板,预览走引擎 plan-lyrics-import,写入前先打自动快照")
        let librarySource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsImportLibrary.swift"),
            encoding: .utf8)) ?? ""
        let delegateSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/AppDelegate.swift"), encoding: .utf8)) ?? ""
        let librarySlice = storeSource.range(of: "func importLyricsLibrary(").map {
            String(storeSource[$0.lowerBound...].prefix(400))
        } ?? ""
        expectEqual(delegateSource.contains("LyricsImportWatcher.shared.start()")
                    && librarySlice.contains("\"mode\": \"library\"") && !librarySlice.contains("takeAutoSnapshot")
                    && librarySource.contains("EnrichCacheStore.shared.importLyricsLibrary(")
                    && librarySource.contains("EnrichCacheStore.shared.dropImportedLyrics(")
                    && librarySource.contains("LyricsBatchImport.discardStaleStaging(olderThan: 0)")
                    && view.contains("LyricsImportLibrarySheet()"), true,
                    "导入库: 启动时开始监视并清掉残留暂存,监视按 library 方式写入、不打快照,删除走引擎改动请求")
        expectEqual(batchSource.contains(".interactiveDismissDisabled(importPhase != nil)")
                    && batchSource.contains("if Task.isCancelled || closed {")
                    && batchSource.contains("(importing.songs + importing.stored).compactMap")
                    && batchSource.contains("tooLarge: true")
                    && planSource.contains("if mode == .fill, item.plainText == true, t.hasPlain == true { return .hasLyrics }"), true,
                    "导入歌词文件夹: 导入中关不了面板、读取中关了面板删暂存、同一首只发一组、超限文件只交文件名、只补不换已有纯文本")
        let backupSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LyricsBackupStore.swift"), encoding: .utf8)) ?? ""
        expectEqual(librarySource.contains("kFSEventStreamCreateFlagWatchRoot")
                    && librarySource.contains("guard !overlaps(folder, lyricsDir: lyricsDir) else { return .overlapsLyricsFolder }")
                    && librarySource.contains("EnrichCacheStore.shared.dropImportedFromWatchFiles(")
                    && librarySource.contains("for path in prepared.stagedPaths where changed.contains(path)")
                    && librarySource.contains("for chunk in Self.chunks(changed: changed, fingerprints: current)")
                    && librarySource.contains("L10n.plural(\"上次自动导入：%1$@，共 %2$@ 份\"")
                    && backupSource.contains("return await restore(from: data, snapshotAt: snapshot.date)"), true,
                    "监视文件夹: 跟着文件夹改名删除、不跟歌词文件夹重叠、删了文件作废记录、只记读进去的、分批交引擎;快照恢复带上快照时刻")
        expectEqual(sheet.contains("let groups = LyricsCandidateGroups.groups(")
                    && sheet.contains("if layout.sameExpanded {") && sheet.contains("if layout.excludedExpanded {")
                    && sheet.contains("layout.excludedForced = layout.current == nil && layout.imported == nil && layout.main.isEmpty && layout.same.isEmpty")
                    && sourceHas(sheet, ".onChange(of: selectedSource) { _, _ in\n            revealSelection()"), true,
                    "搜索候选歌词: 内容相同、不可用的候选收进折叠组,只剩不可用时那一组一直展开,选中落在收起的组里时展开")
        expectEqual(sourceHas(sheet, "            revealSelection()\n            followPlayback = true\n        }"), true,
                    "搜索候选歌词: 换选一条候选时重新跟随播放")
        expectEqual(sourceHas(sheet, "            searchConclusion\n            Spacer(minLength: 0)")
                    && sheet.contains("if !isSearching, loadError == nil, searchResults.isEmpty, currentShown != nil {"), true,
                    "搜索候选歌词: 搜完只剩「当前使用」那条时,结论挂在侧栏")
        // 搜到的在用那条没封面时补这首自己的;只剩「不可用」时挂结论、展开那一组;⌘R 重新搜索,列表出来就拿焦点。
        let shownCurrent = sourceBody("private var currentShown: LyricsSearchService.Candidate?", in: sheet)
        // 「当前使用」不只看这一轮的结果:上一轮认出的那条(含刚采纳的)留着,这一轮那个源没回也不丢;换歌清掉,撤销摆回去。
        let keepHit = sourceBody("private func keepCurrentHit()", in: sheet)
        let applyBody = sourceBody("private func apply(_ c: LyricsSearchService.Candidate) async", in: sheet)
        let undoBody = sourceBody("private func undoApply() async", in: sheet)
        expectEqual([sourceHas(shownCurrent, "LyricsCandidateDuplicates.currentShown( round: candidates, stored: storedCandidate, kept: keptCurrentHit, isCurrent: isCurrentCandidate)"),
                     sourceHas(keepHit, "if let hit = candidates.first(where: isCurrentCandidate) { keptCurrentHit = hit }"),
                     sourceHas(sheet, "candidates = update.candidates candidatesRevision &+= 1 keepCurrentHit()"),
                     sourceHas(applyBody, "if !c.isImported, !c.isStored { keptCurrentHit = c }"),
                     sourceHas(sheet, "keptCurrentHit = nil importedCandidate = nil takePendingImport()"),
                     sourceHas(undoBody, "keptCurrentHit = pending.keptCurrentHit"),
                     !sourceHas(sourceBody("private func load() async", in: sheet), "keptCurrentHit = nil")],
                    [true, true, true, true, true, true, true],
                    "搜索候选歌词: 「当前使用」留着上一轮认出的那条,重新搜索时那个源没回也不整块消失")
        let excludedCard = sourceBody("private var excludedConclusion: some View", in: sheet)
        let listFocus = sourceBody("private func takeListFocus()", in: sheet)
        let loadBody = sourceBody("private func load() async", in: sheet)
        expectEqual([sourceHas(shownCurrent, "if shown.coverURL == nil { shown.coverURL = storedCandidate?.coverURL } return shown"),
                     sourceHas(sheet, "var onlyExcluded: Bool { main.isEmpty && same.isEmpty && !excluded.isEmpty }"),
                     sourceHas(sheet, "} else { excludedConclusion candidateList }")
                         && sourceHas(excludedCard, "if !isSearching, loadError == nil, layout.onlyExcluded {")
                         && excludedCard.contains("L10n.t(\"其他候选均不可用\")")
                         && excludedCard.contains("L10n.plural(\"其余 %@ 个源未返回候选\", count: silentCount)"),
                     sourceHas(loadBody, "if sidebarLayout.onlyExcluded { showsExcludedGroup = true } takeListFocus() }")
                         && loadBody.range(of: "isSearching = false").map { flag in
                             loadBody.range(of: "if sidebarLayout.onlyExcluded").map { flag.upperBound < $0.lowerBound } ?? false
                         } ?? false,
                     sourceHas(sheet, ".settingsGlassButtons() .keyboardShortcut(\"r\", modifiers: .command) .help(L10n.t(\"快捷键：⌘R\"))"),
                     sourceHas(loadBody, "listFocusPending = true searchedQuery = [title, artist, album]")
                         && sourceHas(sheet, ".onMoveCommand { direction in moveSelection(direction, proxy: proxy) } .onAppear { takeListFocus() }")
                         && sourceHas(listFocus, "guard listFocusPending, !searchResults.isEmpty, [title, artist, album] == searchedQuery else { return }")
                         && listFocus.contains("candidateListFocused = true")],
                    [true, true, true, true, true, true],
                    "搜索候选歌词: 当前使用补封面、只剩不可用时挂结论并展开、⌘R 重新搜索、列表出来就拿焦点(没在改查询词时)")
        expectEqual(sheet.contains("metaLine(c, font: .caption2)") && sheet.contains("metaLine(c, font: .caption)")
                    && sheet.contains("LyricsCandidateDuration.isOff(candidate: c.sourceDurationSecs, song: durationSecs)"), true,
                    "搜索候选歌词: 列表和预览都写源自报曲长、跟这首比")
        // 候选行不截歌名 / 歌手 / 专辑,标签只画图标、悬停看名字,跟预览那排是同一组(11 章决策 174)。
        let candidateRowBody = sourceBody("private func candidateRow(_ c: LyricsSearchService.Candidate) -> some View", in: sheet)
        let rowIcons = sourceBody("private func characteristicIcons(", in: sheet)
        let previewBadges = sourceBody("private func characteristicBadges(", in: sheet)
        let badgeNames = ["无时间戳", "逐字时间轴", "译文", "自带读音", "歌词内容与 %@ 相同", "歌词文字与 %@ 相同", "当前使用"]
        expectEqual([!candidateRowBody.isEmpty && !candidateRowBody.contains(".lineLimit(")
                         && !candidateRowBody.contains("truncationMode"),
                     candidateRowBody.contains("Text(c.title)") && candidateRowBody.contains("[c.artist, c.album]"),
                     candidateRowBody.contains("characteristicIcons(c, isCurrent: isCurrentCandidate(c),")
                         && !candidateRowBody.contains("characteristicBadges("),
                     badgeNames.allSatisfy { rowIcons.contains("L10n.t(\"\($0)\")") && previewBadges.contains("L10n.t(\"\($0)\")") },
                     rowIcons.contains("effectiveCurrentPick.badgeText") && previewBadges.contains("effectiveCurrentPick.badgeText"),
                     sourceBody("private func characteristicIcon(", in: sheet).contains(".hoverNote(")],
                    [true, true, true, true, true, true],
                    "搜索候选歌词: 候选行歌名 / 歌手 / 专辑不截断,标签只画图标、悬停看名字,跟预览那排同一组")
        // 候选行上的「跟当前使用差在哪」:对齐只在后台算、按内容缓存,面板不观察结果,只有行上的悬停说明跟着重算(11 章决策 193)。
        let rowDiffStore = sourceBody("final class CandidateRowDiffStore: ObservableObject", in: sheet)
        let rowDiffRefresh = sourceBody("func refresh(_ candidates: [LyricsSearchService.Candidate], current:", in: rowDiffStore)
        let rowDiffWorker = sourceBody("let out = await Task.detached(priority: .utility)", in: rowDiffRefresh)
        let rowDiffLabel = sourceBody("private struct CandidateRowDiffNote: ViewModifier", in: sheet)
        expectEqual(sourceHas(rowDiffRefresh, "guard !Task.isCancelled else { return }\nlet keep = Set(inputs.map(\\.key) + [cur.key])"), true,
                    "搜索候选歌词: 换了一批被取消的那一轮不剪结果,剪留给新一轮")
        expectEqual([sourceCount(sheet, "LyricsCandidateComparison.align(") == 2
                         && rowDiffWorker.contains("LyricsCandidateComparison.align(")
                         && sourceBody("private func comparison(_ c: LyricsSearchService.Candidate", in: sheet)
                             .contains("comparisonMemo.aligned("),
                     sourceCount(sheet, "LyricsCandidateComparison.rowDigest(") == 2 && rowDiffWorker.contains("rowDigest(")
                         && rowDiffWorker.contains("Self.lines(input)") && rowDiffWorker.contains("Self.lines(cur)"),
                     sourceHas(rowDiffStore, "nonisolated private static func lines(_ input: Input)"),
                     sourceHas(sheet, "@State private var rowDiffs = CandidateRowDiffStore()")
                         && !sheet.contains("@StateObject private var rowDiffs") && !sheet.contains("@ObservedObject private var rowDiffs"),
                     sourceHas(rowDiffLabel, "@ObservedObject var store: LyricsSearchSheet.CandidateRowDiffStore"),
                     sourceHas(rowDiffRefresh, "guard let current, !candidates.isEmpty else { return }")
                         && sourceHas(rowDiffRefresh, "let todo = inputs.filter { results[Self.resultKey($0.key, cur.key)] == nil }"),
                     sourceHas(sheet, ".task(id: rowDiffInputs) {")
                         && candidateRowBody.contains(".modifier(rowDiffNote(c, isSelected: isSelected))")],
                    [true, true, true, true, true, true, true],
                    "搜索候选歌词: 行上的差别后台对齐(主线程只剩预览那一对)、面板不观察结果只重算悬停说明、重搜开头列表空时不清缓存、只算没算过的")
        // 差别那句不常显:卡片里不占一行,悬停整张卡片在右侧弹,选中那张不弹,整句留在无障碍标签里(11 章决策 200)。
        let rowDiffNoteBody = sourceBody("func body(content: Content) -> some View", in: rowDiffLabel)
        expectEqual([!candidateRowBody.contains("rowDiffLabel(") && !candidateRowBody.contains("CandidateRowDiff")
                         && !sheet.contains("CandidateRowDiffLabel"),
                     sourceHas(rowDiffNoteBody, ".hoverNote(popsUp ? full ?? (pending ? L10n.t(\"对照中…\") : nil) : nil, arrowEdge: .trailing)"),
                     !rowDiffNoteBody.contains("Text(") && !rowDiffNoteBody.contains("Label {"),
                     sourceHas(sourceBody("private func rowDiffNote(_ c: LyricsSearchService.Candidate, isSelected: Bool)", in: sheet),
                               "return CandidateRowDiffNote(store: rowDiffs, key: key, popsUp: !isSelected)"),
                     sourceHas(rowDiffNoteBody, ".accessibilityLabel(full)")],
                    [true, true, true, true, true],
                    "搜索候选歌词: 候选卡片上不常显跟当前使用的差别,悬停整张卡片在右侧弹、选中那张不弹,无障碍标签里留整句")
        expectEqual([sourceHas(rowDiffLabel, "L10n.t(\"文字一致 · 繁简写法不同\")"), sourceHas(rowDiffLabel, "L10n.t(\"文字一致 · 分行不同\")"),
                     sourceHas(rowDiffLabel, "String(format: L10n.t(\"文字一致 · %@\"), parts.joined(separator: \" · \"))"),
                     sourceHas(rowDiffLabel, "L10n.t(\"文字一致\")")],
                    [true, true, true, false],
                    "搜索候选歌词: 行上「文字一致 · …」用整句键,不拿「文字一致」标签跟片段拼(11 章决策 193)")
        let compareParts = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerParts.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("static func secondsText(_ deltaMs: Int) -> String", in: compareParts),
                              "String(format: value < 1 ? \"%.2f\" : \"%.1f\", locale: L10n.locale, value)"), true,
                    "搜索候选歌词: 时间差的秒数按界面语言写小数点,跟译文手写的「0,5 秒」同一行不打架(11 章决策 193)")
        let rowDiffInput = sourceBody("struct Input: Sendable", in: rowDiffStore)
        expectEqual([sourceHas(rowDiffInput, "LyricsSearchSheet.byteHash(c.lyrics)"), ["lyrics", "lyricsTr", "lyricsYRC"].contains { sheet.contains($0 + ".hashValue") }], [true, false],
                    "搜索候选歌词: 行对照、重复判定、预览对照的缓存 key 按 UTF-8 字节取哈希,主线程上不逐字符做 String.hashValue(11 章决策 193)")
        expectEqual(sheet.contains(".keyboardShortcut(.return, modifiers: .command)"), true, "搜索候选歌词: ⌘↩ 采用选中的候选")
        let service = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchService.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(service.contains("case sourceReportedDurationSecs = \"source_reported_duration_secs\"")
                    && service.contains("case borrowedDurationSecs = \"borrowed_duration_secs\"")
                    && service.contains("let borrowed = reported > 0 ? 0 : raw.borrowedDurationSecs ?? 0")
                    && service.contains("sourceDurationSecs: reported > 0 ? reported : borrowed,"), true,
                    "搜索候选歌词: 候选带上引擎给的源自报曲长,源自己没报时用借来的(amll),悬停写借自哪家")
        expectEqual(service.contains("case borrowedCoverURL = \"borrowed_cover_url\"")
                    && service.contains("coverURL: [raw.coverURL, raw.borrowedCoverURL].compactMap { $0 }.first { !$0.isEmpty }"), true,
                    "搜索候选歌词: 候选自己没有封面时显示引擎借来的同一条录音的封面")
        let parts = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerParts.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(parts.contains("static let defaultsKey = \"np:lyricsPreviewDisplayMode\"")
                    && sheet.contains("@AppStorage(LyricsManagerDisplayMode.defaultsKey) private var displayMode")
                    && view.contains("@AppStorage(LyricsManagerDisplayMode.defaultsKey) private var displayMode"), true,
                    "预览显示档位: 歌词管理和搜索候选歌词记在同一个偏好键")
        expectEqual(view.contains("try? await Task.sleep(for: .milliseconds(150))") && view.contains("searchCommitTask?.cancel()"),
                    true, "搜索框: 边打边筛,停手 150 毫秒才真的过滤一次")
        expectEqual(view.contains("if LyricsManagerSearch.query(newValue).isEmpty && !committedSearchText.isEmpty {"), true,
                    "搜索框: 删到只剩空格就回到全量列表")
        expectEqual(sourceHas(view, "await store.reload(onlyIfChanged: true)\n        guard generation == rematchGeneration else { return }\n        finishRematch(key: key, line: line)"),
                    true, "重新匹配: 「正在重新匹配」撑到列表重读完再清,中间不空一下、按钮不提前解禁")
    }

    // ---- 保存修改前按盘上现状核对(LyricsEditConflict) ----
    do {
        let word = "[1000,2000](1000,1000,0)第(2000,1000,0)一"
        let loaded = X.Cells(lyrics: "[00:01.00]第一", yrc: word, tr: "[00:01.00]one", roma: "")
        expectEqual(X.conflicts(loaded: loaded, disk: loaded, edits: X.Edits(main: true, tr: true, roma: true)), false,
                    "保存核对: 盘上没变,改了哪几格都照存")
        var newTr = loaded
        newTr.tr = "[00:01.00]first"
        expectEqual(X.conflicts(loaded: loaded, disk: newTr, edits: X.Edits(main: true)), false,
                    "保存核对: 只改正文、引擎换了译文:没动的译文交盘上的新值,照存")
        expectEqual(X.conflicts(loaded: loaded, disk: newTr, edits: X.Edits(tr: true)), true,
                    "保存核对: 改过的译文盘上也变了,不存")
        var newRoma = loaded
        newRoma.roma = "[00:01.00]di yi"
        expectEqual(X.conflicts(loaded: loaded, disk: newRoma, edits: X.Edits(roma: true)), true,
                    "保存核对: 改过的读音盘上也变了,不存")
        var newLyrics = loaded
        newLyrics.lyrics = "[00:01.00]第壹"
        expectEqual(X.conflicts(loaded: loaded, disk: newLyrics, edits: X.Edits(main: true)), true,
                    "保存核对: 改正文时盘上正文已被换掉,不存")
        expectEqual(X.conflicts(loaded: loaded, disk: newLyrics, edits: X.Edits(tr: true)), true,
                    "保存核对: 只改了译文、盘上正文已被换掉:译文按句对着旧正文,不存")
        var newWord = loaded
        newWord.yrc = "[1000,2000](1000,500,0)第(1500,1500,0)一"
        expectEqual(X.conflicts(loaded: loaded, disk: newWord, edits: X.Edits(main: true)), true,
                    "保存核对: 改逐字时盘上逐字已被换掉,不存(逐字和整行不来自同一份)")
        var gainedWord = X.Cells(lyrics: loaded.lyrics, yrc: "", tr: loaded.tr)
        expectEqual(X.conflicts(loaded: gainedWord, disk: loaded, edits: X.Edits(main: true)), true,
                    "保存核对: 改整行歌词时盘上补上了逐字,不存")
        gainedWord.yrc = "[ti:x]"
        expectEqual(X.conflicts(loaded: gainedWord, disk: X.Cells(lyrics: loaded.lyrics, yrc: "[ar:y]", tr: loaded.tr),
                                edits: X.Edits(main: true)), false,
                    "保存核对: 没有能摊开的逐字行的那份 yrc 变了不算")
        expectEqual(X.conflicts(loaded: loaded, disk: X.Cells(), edits: X.Edits()), false, "保存核对: 什么都没改不算冲突")

        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let view = (try? String(contentsOf: appDir.appendingPathComponent("LyricsManager/LyricsManagerView.swift"),
                                encoding: .utf8)) ?? ""
        let store = (try? String(contentsOf: appDir.appendingPathComponent("LyricsManager/EnrichCacheStore.swift"),
                                 encoding: .utf8)) ?? ""
        if let start = view.range(of: "private func saveEdits(key: String"),
           let end = view.range(of: "let saved = await store.saveEdit(key: key", range: start.upperBound..<view.endIndex) {
            let body = String(view[start.upperBound..<end.lowerBound])
            let reload = body.range(of: "await store.reloadIfStale()")
            let read = body.range(of: "let disk = store.detail(for: key)")
            expectEqual(reload != nil && read != nil && reload!.lowerBound < read!.lowerBound, true,
                        "保存核对: saveEdits 先按盘上现状重读、再取盘上那份")
            expectEqual(body.contains("LyricsEditConflict.conflicts(") && body.contains("store.reportEditConflict()"), true,
                        "保存核对: saveEdits 冲突时不交给引擎,亮红字")
        } else {
            expectEqual(false, true, "保存核对: 找不到 saveEdits")
        }
        expectEqual(store.contains("|| Self.fileFingerprint(PlayingEntrySnapshot.url) != loadedOverlayFingerprints.playing")
                    && store.contains("|| Self.fileFingerprint(EnrichPendingEntries.url) != loadedOverlayFingerprints.pending")
                    && store.contains("loadedOverlayFingerprints = (box.pendingFingerprint, box.playingFingerprint)"), true,
                    "保存核对: reloadIfStale 连单条快照、待落盘条目一起看(轮询那条不为已在列表里的正在放那首重读)")

        // 正文补不回来时回主缓存:主缓存里没有这一条也当补不回来(不拿空正文当完整条目),一次记下这一版里所有精简的条目。
        if let start = store.range(of: "private func hydrate(_ key: String"),
           let end = store.range(of: "raw[key] = EnrichCacheSlim.restoreBodies(entry, from: fromMain)",
                                 range: start.upperBound..<store.endIndex) {
            let body = String(store[start.upperBound..<end.lowerBound])
            expectEqual(body.contains("guard let fromMain = obj[key], !EnrichCacheSlim.isSlim(fromMain) else {"), true,
                        "正文回退: 主缓存里没有这一条、或也是精简的,都返回补不回来")
            expectEqual(body.contains("leanInMainCache = (mainFingerprint, Set(obj.lazy.filter { EnrichCacheSlim.isSlim($0.value) }.map(\\.key)))"),
                        true, "正文回退: 解过一遍就记下这一版主缓存里全部精简的条目,别的几条不再各解一遍")
        } else {
            expectEqual(false, true, "正文回退: 找不到 hydrate")
        }
        expectEqual(store.contains("Self.digestWriteQueue.async {") && !sourceHas(store, "Task.detached(priority: .utility) {\n            if let digest"),
                    true, "歌词库摘要: 写盘排在同一条串行队列上,后写的不会被先发起的旧值盖掉")
        let quick = (try? String(contentsOf: appDir.appendingPathComponent("LyricsManager/LyricsQuickSearchWindow.swift"),
                                 encoding: .utf8)) ?? ""
        expectEqual(sourceHas(quick, "trFrom: candidate.lyricsTrFrom)\n                    }\n                    PlaybackCoordinator.shared.refreshLyricsForCurrentTrack()")
                    || !sourceHas(store, "        PlaybackCoordinator.shared.refreshLyricsForCurrentTrack()\n        // 上面读过盘的话"), false,
                    "搜索歌词小窗: 采纳后不再自己重读当前歌词(commit 收尾时已经做了)")

        // 外部编辑器:打开它的编辑器退出、没有还没套用的修改就结束会话,会话都结束了停掉每秒那一拍。
        let editor = (try? String(contentsOf: appDir.appendingPathComponent("LyricsManager/LyricsExternalEditor.swift"),
                                  encoding: .utf8)) ?? ""
        if let start = editor.range(of: "private func endSessionsWhoseEditorQuit()"),
           let end = editor.range(of: "private static func processEnded", range: start.upperBound..<editor.endIndex) {
            let body = String(editor[start.upperBound..<end.lowerBound])
            expectEqual(body.contains("!session.applying, !session.awaitingRebase")
                        && body.contains("stamp == session.seen")
                        && body.contains("timer?.invalidate()"), true,
                        "外部编辑: 编辑器退出、没有在存 / 等读取器 / 还没看过的修改才结束会话;都结束了停计时器")
        } else {
            expectEqual(false, true, "外部编辑: 找不到 endSessionsWhoseEditorQuit")
        }
        expectEqual(sourceHas(editor, "for key in Array(sessions.keys) { check(key) }\n        endSessionsWhoseEditorQuit()")
                    && editor.contains("if let pid { LyricsExternalEditor.shared.sessions[key]?.editorPID = pid }"), true,
                    "外部编辑: 每拍先看文件、再收结束的会话;编辑器进程号在打开成功后记下")

        // 改动请求 id:时间戳只增不减,时钟往回调时连发的改动顺序不颠倒。
        let channel = (try? String(contentsOf: appDir.appendingPathComponent("LyricsManager/EnrichEditChannel.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(channel.contains("last = max(now, last &+ 1)") && channel.contains("OSAllocatedUnfairLock(initialState: UInt64(0))"),
                    true, "改动通道: 请求 id 的时间戳单调递增")

        // 动态封面:盘上那份判不出(视频自己坏了)就删掉,下次换到这张专辑重下,不留着每次刷新白解一遍。
        let motion = (try? String(contentsOf: appDir.appendingPathComponent("MotionCoverStore.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(motion, "case .undecidable:")
                    && sourceHas(motion, "try? fm.removeItem(at: file)\n return nil")
                    && !motion.contains("cachedUndecidable"), true,
                    "动态封面: 盘上那份判不出就删掉重下")
    }
}
