import Foundation
import LyrimuseCore
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 设置页几处排法的判定:分段名后面的小点、「权限与服务」分到哪一处、翻译来源开着 / 没开的两截、
/// 「歌词窗口」预览没放歌时的示例歌、账号页底部保存状态、网页歌词和 OBS 没开时剩哪几行,以及几处排法契约。
func runSettingsLayoutTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func src(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }

    do {
        print("\n== 设置排法: 换句不带着整页重排 ==")
        let isolated = src("lyrimuse/UI/IsolatedPreview.swift"), menuStage = src("lyrimuse/UI/MenuBarEditorStage.swift")
        let bar = src("lyrimuse/UI/SectionPreviewBars.swift")
        expectEqual([sourceHas(menuStage, "IsolatedPreview(height: MenuBarPreviewBar<EmptyView>.totalHeight(reservesWidthLane: true)) {\nMenuBarPreviewBar(reservesWidthLane: true,"),
                     isolated.contains("private final class IsolatedPreviewHostingView: QuietHostingView<AnyView>"),
                     isolated.contains("view.sizingOptions = []"), isolated.contains("view.safeAreaRegions = []"),
                     sourceHas(isolated, "IsolatedPreviewHost(content: content()).frame(height: height)")],
                    Array(repeating: true, count: 5), "换句重排(契约): 菜单栏预览装在自己的托管视图里,高度定死,约束失效不往窗口根报")
        expectEqual([sourceHas(bar, "private var stageHeight: CGFloat { Self.stageHeight(reservesWidthLane: reservesWidthLane) }"),
                     sourceHas(bar, "stageHeight(reservesWidthLane: reservesWidthLane) + SectionPreviewMetrics.captionSpacing + SectionPreviewMetrics.captionHeight")],
                    [true, true], "换句重排(契约): 定的那个高度跟预览自己排的是同一条算式")
        // 环境值不穿过托管视图:设置窗口根上推下来的键漏转一个,预览里读到的就是默认值(比如窗口看不见时不停表)。
        let root = sourceBody("struct SettingsView: View {", in: src("lyrimuse/SettingsView.swift"))
        let pushed = root.components(separatedBy: "\n        .environment(\\.").dropFirst().map { String($0.prefix { $0 != "," }) }
        expectEqual([pushed.contains("previewHostVisible"), pushed.count >= 5], [true, true], "换句重排(契约): 认得出设置窗口根上推的环境值")
        expectEqual(pushed.filter { !isolated.contains(".environment(\\.\($0), outer.\($0))") }, [], "换句重排(契约): 设置窗口根上推的环境值都转交给隔开的预览")

        let overlay = src("lyrimuse/UI/OverlayEditorStage.swift")
        let stage = sourceBody("private func stage(stageWidth: CGFloat) -> some View {", in: overlay)
        expectEqual([overlay.contains("@State private var measurements = OverlayStageMeasurements()"),
                     sourceHas(stage, "let live = liveView\nreturn ZStack {"),
                     sourceHas(stage, "OverlayMeasuredLayers(measurements: measurements) {\ninCardSlot { canvas(live, visibleWidth: visibleWidth) }"),
                     overlay.components(separatedBy: "@ObservedObject var measurements: OverlayStageMeasurements").count == 2],
                    Array(repeating: true, count: 4), "换句重算(契约): 悬浮歌词量回来的高度和各行矩形只让舞台上那几层重算,真视图在闭包外面建好")
    }

    do {
        print("\n== 设置排法: 分段小点 ==")
        expectEqual([SettingsTabMark.resolve(needsAttention: true, isOn: true), .resolve(needsAttention: true, isOn: false),
                     .resolve(needsAttention: false, isOn: true), .resolve(needsAttention: false, isOn: false)],
                    [.attention, .attention, .enabled, nil], "分段小点: 只点一颗,要处理的优先于正开着")
        let settings = src("lyrimuse/SettingsView.swift")
        let on = sourceBody("private func isSurfaceOn(_ section: Section) -> Bool {", in: settings)
        expectEqual(["overlay: return settings.classicOverlayEnabled", "notch: return settings.notchOverlayEnabled",
                     "liveActivity: return settings.showLiveActivity", "menuBar: return settings.showLyricsInMenuBar",
                     "touchBar: return settings.showLyricsInTouchBar", "lyricsWindow: return false"].filter { !on.contains("case .\($0)") }, [],
                    "分段小点(契约): 每一段看自己的开关,歌词窗口没有开关不标")
        expectEqual(LiveActivityDebug.Notice.allCases.filter(\.needsAction), [.systemOff, .needsWindow],
                    "分段小点: 实时活动只有系统不让发、没有窗口两种算要处理,手动关掉和重叠说明不标橙")
        for (path, flag) in [("OverlayEditorStage", "settings.classicOverlayEnabled"), ("NotchEditorStage", "settings.notchOverlayEnabled"),
                             ("SectionPreviewBars", "settings.showLyricsInMenuBar"), ("LiveActivityPreviewStage", "settings.showLiveActivity"),
                             ("TouchBarPreviewStage", "settings.showLyricsInTouchBar")] {
            expectEqual(src("lyrimuse/UI/\(path).swift").contains("PreviewOffBadge(isOn: \(flag)"), true,
                        "预览角标(契约): \(path) 关着时写「未开启」,看的是同一个开关")
        }
    }

    do {
        print("\n== 设置排法: 预览底图不吃点击 ==")
        let surface = sourceBody("var body: some View {", in: src("lyrimuse/UI/OverlayDesktopSurface.swift"))
        expectEqual(sourceHas(strippingCommentLines(surface), "Color.clear .overlay { Image(nsImage: image).resizable().scaledToFill() } .clipped()"), true,
                    "预览底图(契约): 壁纸铺在外框里再裁,不把溢出的尺寸报给布局")
        expectEqual(sourceHas(strippingCommentLines(surface), "} .allowsHitTesting(false) .onAppear { wallpaper.loadSample() }"), true,
                    "预览底图(契约): 壁纸整张关掉命中测试,各处调用都不会盖住旁边的控件")
        let stage = sourceBody("var body: some View {", in: src("lyrimuse/UI/LiveActivityPreviewStage.swift"))
        expectEqual(sourceHas(strippingCommentLines(stage), ".allowsHitTesting(false) .accessibilityElement(children: .ignore)"), true,
                    "预览底图(契约): 实时活动预览整块不接点击,上面那排分段点得动")
        // 壁纸样图只有 OverlayDesktopSurface 一处在画;别处另画一份就绕过了上面两条。
        expectEqual(appCodeOccurrences(of: "wallpaper.sample"), ["lyrimuse/UI/OverlayDesktopSurface.swift"],
                    "预览底图(契约): 壁纸样图只在 OverlayDesktopSurface 里画")
    }

    do {
        print("\n== 设置排法: 权限分到哪一处 ==")
        func auto(_ grant: AutomationAlert.Grant?, notRunning: Bool = false, waiting: Bool = false) -> PermissionBoard.Group {
            PermissionBoard.automationGroup(grant: grant, notRunning: notRunning, awaitingUser: waiting)
        }
        expectEqual([auto(.authorized), auto(.authorized, notRunning: true)], [.granted, .granted], "权限分处: 已授权的收起,没在运行时按记下的算")
        expectEqual([auto(.denied), auto(.denied, notRunning: true), auto(.undetermined)], [.attention, .attention, .attention],
                    "权限分处: 被拒、在运行却没授权的要处理")
        expectEqual([auto(.undetermined, notRunning: true), auto(nil), auto(nil, notRunning: true)], [.idle, .idle, .idle],
                    "权限分处: 没在运行又没结论的、这次还没查过的不算要处理")
        expectEqual([auto(nil, waiting: true), auto(.authorized, waiting: true)], [.attention, .attention],
                    "权限分处: 系统对话框等着点的时候留在要处理")
        expectEqual([PermissionBoard.fullDiskAccessGroup(grant: .granted, restarting: false), PermissionBoard.fullDiskAccessGroup(grant: .denied, restarting: false),
                     PermissionBoard.fullDiskAccessGroup(grant: .unknown, restarting: false), PermissionBoard.fullDiskAccessGroup(grant: .granted, restarting: true)],
                    [.granted, .attention, .unconfirmed, .attention], "权限分处: 完全磁盘访问没探到时直接摆着,重启后台服务期间留在原处")

        let spotify = PermissionBoard.Item.automation(.spotify), music = PermissionBoard.Item.automation(.appleMusic)
        let mixed = PermissionBoard.Layout([(spotify, .idle), (music, .granted), (.fullDiskAccess, .attention), (.accessibility, .granted)])
        expectEqual([mixed.attention, mixed.granted, mixed.idle, mixed.unconfirmed],
                    [[.fullDiskAccess], [music, .accessibility], [spotify], []], "权限分处: 各组保持传入的先后")
        expectEqual([PermissionBoard.Layout.collapses([]), PermissionBoard.Layout.collapses([music]), PermissionBoard.Layout.collapses([music, .accessibility])], [false, false, true],
                    "权限分处: 两项起才收成一行")
        expectEqual(mixed.automationAnchor, music, "权限分处: 自动化权限的锚点按界面从上到下取第一家")
        expectEqual(PermissionBoard.Layout([(.fullDiskAccess, .granted), (spotify, .idle)]).automationAnchor, spotify, "权限分处: 只剩没打开的也有锚点")
        expectEqual(PermissionBoard.Layout([(.fullDiskAccess, .granted)]).automationAnchor, nil, "权限分处: 没有自动化权限时没有锚点")
        let accessibility = mixed.groupsToReveal { $0 == .accessibility }, automation = mixed.groupsToReveal(where: \.isAutomation)
        expectEqual([accessibility.granted, accessibility.idle], [true, false], "权限分处: 搜索点名的那一项在哪一组就展开哪一组")
        expectEqual([automation.granted, automation.idle], [true, false], "权限分处: 只有一项的那组本来就摆着,不用展开")
        let twoIdle = PermissionBoard.Layout([(spotify, .idle), (music, .idle), (.accessibility, .granted)]).groupsToReveal(where: \.isAutomation)
        expectEqual([twoIdle.granted, twoIdle.idle], [false, true], "权限分处: 点名的在没打开那组里就展开那组")
        expectEqual([[], ["甲"], ["甲", "乙"]].map { PermissionBoard.subtitle(status: "未获授权", reasons: $0) }, ["未获授权", "甲", "未获授权"],
                    "权限分处: 后果只有一段才写进副标题,好几段时只写状态")
        // (缺几家, 授没授权, 几段后果)
        expectEqual([(15, true, 4), (2, true, 1), (2, false, 1), (2, false, 3), (1, true, 1), (0, true, 0)].map {
            PermissionBoard.stepsPointAtListAbove(missing: $0.0, trusted: $0.1, reasons: $0.2)
        }, [true, true, true, false, false, false], "权限分处: 上面列过名字的步骤里不再列;上面只写「未获授权」、或只缺一家时照旧写名字")
        let settings = src("lyrimuse/SettingsView.swift")
        let guide = src("lyrimuse/Settings/AccessibilityPermission.swift")
        expectEqual([sourceHas(settings, "AccessibilityPermissionGuide(need: .players(targets), listedAbove: listedAbove)"),
                     sourceHas(guide, "func steps(_ need: Need, listedAbove: Bool = false) -> String"),
                     sourceHas(settings, "permission.steps(need)")], [true, true, true],
                    "权限分处(契约): 只有设置页那一行指上面的列表,跳广告那处上面没有列表、照旧点名")
        expectEqual([ConfigExportReceipt.withoutLibrary(libraryIsEmpty: true), ConfigExportReceipt.withoutLibrary(libraryIsEmpty: false)],
                    [.settingsOnly, .libraryNotPacked], "导出回执: 歌词库是空的也说导出成功,有歌词没打成包说只导出了设置")
        let export = sourceBody("guard let archive = await LyricsBackupStore.buildArchive() else {", in: settings)
        expectEqual(sourceHas(export, "configMessage = withCredentialNote(") && !export.contains("if !"), true, "导出回执(契约): 每条路都写回执")
        let proxy = src("lyrimuse/Settings/NetworkProxyServerRow.swift"), port = src("lyrimuse/Settings/WebLyricsSettingsCard.swift")
        expectEqual([proxy, port].map { sourceHas($0, "subtitleTint: problem == nil ? nil : .red)") && sourceHas($0, ".settingsGlassTextField(focused: focused, invalid: problem != nil)")
                        && sourceHas($0, ".onChange(of: text) { _, _ in problem = nil }") }, [true, true],
                    "填错提示(契约): 代理服务器跟网页歌词端口同一套,红字加红边,一改字就恢复")
        let design = src("lyrimuse/Settings/SettingsDesignSystem.swift"), tile = src("lyrimuse/Settings/PlayerChoiceCard.swift")
        let popover = sourceBody("struct SettingsGlassPopoverMenu<Item: Hashable>: View {", in: design)
        expectEqual([sourceHas(popover, "widestRow\n.padding(.trailing, Self.scrollerWidth)"),
                     sourceHas(sourceBody("private struct GlassPopoverMenuRow: View {", in: design), "Text(title).font(.system(size: 13)).lineLimit(1)"),
                     sourceHas(sourceBody("struct CompactTileLabel<Icon: View>: View {", in: tile), ".padding(.horizontal, -CompactTileSubline.overhang)"),
                     sourceHas(sourceBody("private func sourceTileContent(", in: settings), "if source != .applemusic || appleMusic.isConnected { sourceTestAccessory(source) }")],
                    [true, true, true, true], "窄处放得下(契约): 长菜单按最长一项加滚动条定宽,格子名字可伸进内边距,Apple Music 没连账号时不空出测试图标的位置")
        expectEqual(["PlayerHealthMonitor.fullDiskAccessReasons(targets)", "PlayerHealthMonitor.accessibilityReasons(missing)"].allSatisfy { sourceHas(settings, $0) }
                    && !sourceHas(settings, "PlayerHealthMonitor.accessibilityText(") && !sourceHas(settings, "PlayerHealthMonitor.fullDiskAccessText("), true,
                    "权限分处(契约): 几家共用的两行都不把好几段后果整串写进副标题")
        expectEqual(sourceHas(settings, ".onAppear { revealPermissions(layout) }")
                    && sourceHas(settings, ".onChange(of: highlightedTitles) { _, _ in revealPermissions(layout) }"), true,
                    "权限分处(契约): 设置搜索落进来时展开收起的那几行")
    }

    do {
        print("\n== 设置排法: 翻译来源两截 ==")
        func ids(_ entries: [TranslationEngineEntry]) -> [String] { entries.map { $0.id + ($0.on ? "+" : "-") } }
        let all = Set(TranslationEngine.allCases)
        let stored: [TranslationEngineEntry] = [.init(id: "google", on: true), .init(id: "deepl", on: false), .init(id: "apple", on: true),
                                                .init(id: "future", on: true), .init(id: "bergamot", on: false), .init(id: "mymemory", on: true)]
        let enabled: [TranslationEngine] = [.google, .apple, .mymemory]
        expectEqual(ids(TranslationEngineList.moved(stored, visible: Set(enabled), from: 2, to: 0)),
                    ["mymemory+", "deepl-", "google+", "future+", "bergamot-", "apple+"], "翻译来源: 只在开着的之间换位,没开的和不认识的留在原位")
        expectEqual(TranslationEngineList.disabled(listed: all, enabled: enabled), TranslationEngine.allCases.filter { !enabled.contains($0) },
                    "翻译来源: 没开的按固定次序排,不随存着的顺序跳")
        expectEqual(TranslationEngineList.disabled(listed: all.subtracting([.bergamot]), enabled: enabled).contains(.bergamot), false, "翻译来源: 列不出来的不进小格")
        expectEqual(TranslationEngineList.disabled(listed: all, enabled: TranslationEngine.allCases), [], "翻译来源: 全开着时没有下半截")
        let store = src("lyrimuse/Settings/FeatureSettingsStore.swift")
        expectEqual(sourceHas(sourceBody("func moveTranslationEngine(_ engine: TranslationEngine, toEnabledIndex to: Int) -> Bool {", in: store),
                              "TranslationEngineList.moved(translationEngines, visible: Set(enabled), from: from, to: to)"), true,
                    "翻译来源(契约): 拖动按开着的那几行换位")
        let rows = src("lyrimuse/Settings/TranslationEngineRows.swift")
        expectEqual(sourceBody("private func openForSearch() {", in: rows).contains("isTranslationEngineOn"), false,
                    "翻译来源(契约): 搜到语言包或模型时,那一家没开也展开")
        let tile = sourceBody("private func disabledSection(_ engines: [TranslationEngine]) -> some View {", in: rows)
        expectEqual(tile.contains("TranslationServiceKeyPanel(service: service)") && tile.contains("attachment(engine)"), true,
                    "翻译来源(契约): 没开的也能填密钥、下载")
    }

    do {
        print("\n== 设置排法: 歌词窗口示例歌 ==")
        let han = SampleTrack.lines(texts: ["一", "二二三三", "三", "四", "五"], romanization: "r", translation: "t")
        expectEqual(han.map(\.timeMs), [73_000, 80_000, 87_000, 94_000, 101_000], "示例歌: 五句按固定间隔排,当前句是第二句")
        expectEqual(han.map { $0.line.translation }, [nil, "t", nil, nil, nil], "示例歌: 译文只挂在当前句")
        expectEqual(han.map { $0.line.romanization }, [nil, "r", nil, nil, nil], "示例歌: 读音只挂在当前句")
        let words = han[SampleTrack.currentIndex].line.words ?? []
        expectEqual(words.map(\.text), ["二", "二", "三", "三"], "示例歌: 汉字逐字切")
        expectEqual(words.filter { $0.startMs + $0.durationMs <= SampleTrack.positionMs }.count, 2, "示例歌: 停的那一刻当前句正好唱到一半")
        expectEqual(words.last.map { $0.startMs + $0.durationMs }, 86_000, "示例歌: 逐字时间铺满整句")
        let latin = SampleTrack.lines(texts: ["", "A line of lyrics"], romanization: nil, translation: nil)
        expectEqual(latin[1].line.words?.map(\.text), ["A ", "line ", "of ", "lyrics"], "示例歌: 有空格的按词切,拼回去一字不差")
        expectEqual(latin[0].line.words?.count, 0, "示例歌: 空句没有词")
        expectEqual(SampleTrack.positionMs < SampleTrack.durationMs, true, "示例歌: 位置在曲长之内")

        let window = src("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceCount(window, "WindowPlayback(samplesWhenIdle: previewMode)"), 1, "示例歌(契约): 只有预览那份填示例歌,真窗口停播照旧是停播页")
        // 示例值只许填进预览那份 WindowPlayback 和实时活动的设置预览:别处一引用,就可能漏进播放状态、缓存、打卡或别的展示面。
        let allowed: Set<String> = ["LyricsWindowView.swift", "LyricsWindowSample.swift", "LyricsWindowPreviewStage.swift", "LiveActivityPreviewStage.swift"]
        var strays: [String] = [], scanned = 0
        let app = sources.appendingPathComponent("lyrimuse")
        for case let url as URL in FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) ?? .init()
        where url.pathExtension == "swift" {
            scanned += 1
            guard !allowed.contains(url.lastPathComponent), let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if sourceBytes(text, contain: "SampleTrack.") || sourceBytes(text, contain: "LyricsWindowSample(") || sourceBytes(text, contain: "samplesWhenIdle") {
                strays.append(url.lastPathComponent)
            }
        }
        expectEqual(scanned > 100, true, "示例歌(契约): 扫得到 App 源码(守卫没跑空)")
        expectEqual(strays, [], "示例歌(契约): 示例歌只给设置里的预览用")
        let sample = src("lyrimuse/UI/LyricsWindowSample.swift")
        expectEqual(["PlaybackCoordinator.shared.", "UserDefaults", "FileManager", "EnrichCache"].filter { sample.contains($0) }, [],
                    "示例歌(契约): 造示例歌不碰播放状态、偏好和磁盘")
    }

    do {
        print("\n== 设置排法: 悬浮歌词颜色分组 ==")
        let rows = sourceBody("struct OverlayColorSettingsRows: View", in: src("lyrimuse/UI/OverlayStyleSettingsRows.swift"))
        let titles = ["title: L10n.t(\"文字\")", "title: L10n.t(\"描边\")", "title: L10n.t(\"背景\")"]
        let at = titles.map { rows.range(of: $0)?.lowerBound }
        expectEqual(at.allSatisfy { $0 != nil } && zip(at, at.dropFirst()).allSatisfy { $0.0! < $0.1! }, true, "颜色分组(契约): 文字、描边、背景三组依次排")
    }

    do {
        print("\n== 设置排法: 网页歌词和 OBS 没开时 ==")
        func rows(_ enabled: Bool, failed: Bool = false, lan: Bool = true) -> [Bool] {
            let r = WebLyricsSettingsRows(enabled: enabled, failed: failed, allowsLAN: lan)
            return [r.showsAddress, r.offersCopy, r.showsRemoteAccess]
        }
        expectEqual([rows(false), rows(false, lan: false), rows(false, failed: true)], [[false, false, false], [false, false, false], [false, false, false]],
                    "网页歌词设置: 没开时不给地址、拷贝和局域网那几行,局域网开着也一样")
        expectEqual([rows(true), rows(true, lan: false)], [[true, true, true], [true, true, false]], "网页歌词设置: 开着时都给,局域网那几行看局域网开关")
        expectEqual(rows(true, failed: true), [true, false, false], "网页歌词设置: 开着却没起来时留地址(看得到端口),不给拷贝和局域网链接")
        let card = src("lyrimuse/Settings/WebLyricsSettingsCard.swift")
        for (name, enabled, lan) in [("LyricsWindowWebSettingsRows", "webLyricsEnabled", "webLyricsAllowLAN"), ("OverlayObsSettingsRows", "obsLyricsEnabled", "obsLyricsAllowLAN")] {
            let body = sourceBody("struct \(name): View {", in: card)
            expectEqual(sourceHas(body, "WebLyricsSettingsRows(enabled: settings.\(enabled), failed: server.failedToStart, allowsLAN: settings.\(lan))"), true,
                        "网页歌词设置(契约): \(name) 看自己的开关和自己的服务")
            expectEqual(sourceHas(body, "subtitle: rows.showsAddress ? server.localURL.absoluteString : L10n.t(\"开启后可用\"))"), true,
                        "网页歌词设置(契约): \(name) 没开时地址写「开启后可用」")
            expectEqual(sourceHas(body, "} } WebLyricsProblemRow(server: server)"), true, "网页歌词设置(契约): \(name) 错误那一行不套在条件里")
            expectEqual(sourceHas(body, "SettingsSwitch(isOn: $settings.\(lan)) }"), true, "网页歌词设置(契约): \(name) 局域网开关一直在")
        }
        expectEqual(sourceHas(sourceBody("struct OverlayObsSettingsRows: View {", in: card), "if rows.offersCopy { CopyLinkButton(url: server.localURL) }"), true,
                    "网页歌词设置(契约): OBS 地址的拷贝看 offersCopy")
        expectEqual(sourceHas(sourceBody("struct OverlayObsSettingsRows: View {", in: card), "WebLyricsProblemRow(server: server) CardDivider() SettingsRow(icon: \"music.note\""), true,
                    "网页歌词设置(契约): OBS 错误那一行紧跟着地址,不排到歌名卡后面")
        expectEqual(sourceCount(card, "if rows.showsRemoteAccess { WebLyricsFirewallStatus.shared.refresh() }"), 4, "网页歌词设置(契约): 防火墙只在那几行摆着时查")
    }

    do {
        print("\n== 设置排法: 账号页底部保存状态、掉线时的按钮 ==")
        let account = src("lyrimuse/AccountLinkingTab.swift")
        func bar(_ saving: Bool, _ saved: Bool) -> AutosaveBar? { AutosaveBar.resolve(isSaving: saving, justSaved: saved) }
        expectEqual(bar(false, false), nil, "保存状态: 没在保存、没有刚保存的,整条不画")
        expectEqual([bar(true, false), bar(true, true)], [.saving, .saving], "保存状态: 正在保存时先报这个")
        expectEqual(bar(false, true), .saved, "保存状态: 刚保存完报「上次保存」")
        expectEqual(AutosaveBar.savedHold >= .seconds(2) && AutosaveBar.savedHold <= .seconds(10), true, "保存状态: 「上次保存」够看清、不常驻")
        let view = sourceBody("private var autosaveStatusBar: some View {", in: account)
        expectEqual(sourceHas(view, "if let bar { VStack(spacing: 0) { Divider()"), true, "保存状态(契约): 分隔线跟着整条一起不画")
        expectEqual(sourceHas(view, ".task(id: lastSavedAt) { guard lastSavedAt != nil else { return } try? await Task.sleep(for: AutosaveBar.savedHold) if !Task.isCancelled { lastSavedAt = nil } }"),
                    true, "保存状态(契约): 「上次保存」到点收起")
        expectEqual(sourceHas(account, ".overlay(alignment: .bottom) { if destination != .discord { autosaveStatusBar } }"), true,
                    "保存状态(契约): 浮在底部不占布局,收起时内容不跳")
        expectEqual(view.contains("lastError"), false, "保存状态(契约): 保存失败只由窗口底部带「重试」的浮条报,这里不再画一遍")
        expectEqual(sourceHas(src("lyrimuse/Settings/EngineApplyStatusBar.swift"), "if let error = features.lastError ?? config.lastError { return .failed(error) }"), true,
                    "保存状态(契约): 浮条报账号凭据的保存失败")

        let discord = sourceBody("private var discordFields: some View {", in: account)
        let setup = discord.range(of: "discordSetupRow")?.lowerBound, preview = discord.range(of: "DiscordPresencePreview()")?.lowerBound
        expectEqual(setup != nil && preview != nil && setup! < preview!, true, "Discord(契约): 没连上时要做的那一步在预览上面")

        // 掉线时点了就能恢复的那一颗是主按钮,一处只有一颗。
        let lastfm = sourceBody("private var lastfmProfileActions: some View {", in: account)
        expectEqual(["重新登录", "使用自己的 API Key", "重新连接…"].filter { title in
            guard let at = lastfm.range(of: "L10n.t(\"\(title)\")") else { return true }
            let next = lastfm[at.upperBound...].split(separator: "\n").dropFirst().first ?? ""
            return !next.contains("settingsProminentGlassButton(tint: .accentColor)")
        }, [], "账号页头(契约): Last.fm 能修好它的按钮是主按钮")
        expectEqual(sourceCount(lastfm, "settingsProminentGlassButton("), 3, "账号页头(契约): Last.fm 每种出错状态只有一颗主按钮")
        expectEqual(sourceHas(account, "if listenBrainzTokenNeedsChange { Button(L10n.t(\"更改 Token…\")) { beginListenBrainzTokenChange() } .settingsProminentGlassButton(tint: .accentColor) } else {")
                        && sourceHas(account, "lbStatus.info != nil || listenBrainzSavedState == .invalid"), true,
                    "账号页头(契约): ListenBrainz 只在 Token 用不了时标主按钮,连不上不标")
    }

    do {
        print("\n== 设置排法: 歌手地区、热力图、次数和日期 ==")
        // 弹性占位格会分走行宽,跨列的文字会把横条列卡住,两样都会让网格撑不满卡片。
        let regions = strippingCommentLines(src("lyrimuse/ListeningArtistRegionsView.swift"))
        expectEqual(["gridCellColumns(", "gridCellUnsizedAxes("].filter { regions.contains($0) } + (regions.contains("Grid(") ? [] : ["没有 Grid"]), [],
                    "歌手地区(契约): 网格里没有跨列的格、没有弹性占位格")

        func plain(_ text: String) -> String { String(text.map { $0.isWhitespace ? " " : $0 }) }
        expectEqual(["zh-hans", "zh-hant", "en", "ja", "ko", "de", "th", "hi"].map { plain(UILanguage.groupedNumber(1835, pack: $0)) },
                    ["1,835", "1,835", "1,835", "1,835", "1,835", "1.835", "1,835", "1,835"], "次数: 上千的按界面语言分隔")
        expectEqual(["fr", "ru", "uk", "pt-br", "vi", "tr", "es", "it"].map { plain(UILanguage.groupedNumber(12_345, pack: $0)) },
                    ["12 345", "12 345", "12 345", "12.345", "12.345", "12.345", "12.345", "12.345"], "次数: 空格、句点分隔的语言")
        expectEqual(UILanguage.packs.filter { UILanguage.groupedNumber(925, pack: $0) != "925" }, [], "次数: 不到一千不分隔")
        expectEqual(sourceHas(src("lyrimuse/L10n.swift"), "func formatted() -> String { L10n.number(self) }"), true, "次数(契约): Int.formatted() 走界面语言")
        expectEqual(appCodeOccurrences(of: "次\"), \"\\(") + appCodeOccurrences(of: "次收听\"), \"\\(") + appCodeOccurrences(of: "L10n.t(\"%d 次\")"),
                    ["lyrimuse/ListeningFootprintView.swift"], "次数(契约): 「%@ 次」不直接插数字,都过 formatted();唯一一处插的是「%1$@ 年同期」的年份")

        // 格子一层层都会往上报默认值 0,取最后一个的 PreferenceKey 量不到宽度。
        let heatmap = strippingCommentLines(src("lyrimuse/ListeningHeatmapView.swift"))
        expectEqual(sourceHas(heatmap, ".padding(.vertical, 12) .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }")
                        && !heatmap.contains("PreferenceKey"), true, "热力图(契约): 宽度直接量卡身,不走会被 0 盖掉的 PreferenceKey")

        let shanghai = TimeZone(identifier: "Asia/Shanghai")!, zh = Locale(identifier: "zh-Hans")
        let morning: Int64 = 1_798_329_600 // 北京时间早上 8 点
        let sameDay = ListenDateRange(oldest: morning, newest: morning + 10 * 3600, locale: zh, timeZone: shanghai)
        expectEqual([sameDay.from, sameDay.to ?? "-"], ["2026年12月27日", "-"], "日期范围: 头尾同一天只给一个日期")
        let nextDay = ListenDateRange(oldest: morning, newest: morning + 17 * 3600, locale: zh, timeZone: shanghai)
        expectEqual([nextDay.from, nextDay.to ?? "-"], ["2026年12月27日", "2026年12月28日"], "日期范围: 跨了午夜就写两个,不按相差几小时算")
        expectEqual(ListenDateRange(oldest: morning, newest: morning + 10 * 3600, locale: zh, timeZone: TimeZone(identifier: "America/New_York")!).to != nil, true,
                    "日期范围: 哪天按本机时区算")
        for path in ["AccountLinkingTab.swift", "Settings/ListenSyncRow.swift", "Settings/ListenImportRow.swift"] {
            let text = strippingCommentLines(src("lyrimuse/" + path))
            expectEqual(text.contains("ListenDateRange(oldest: oldest, newest: newest, locale: L10n.locale)")
                            && sourceCount(text, "（%2$@ 至 %3$@）") == sourceCount(text, "（%2$@）"), true, "日期范围(契约): \(path) 每句「至」都有只写一天的那一句")
        }
    }

    do {
        print("\n== 设置排法: 卡头、统计来源、分段、按钮形状、浏览器菜单 ==")
        var headerLines: [String] = []
        let app = sources.appendingPathComponent("lyrimuse")
        for case let url as URL in FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) ?? .init() where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8), sourceBytes(text, contain: "SettingsCardHeader(") else { continue }
            let lines = strippingCommentLines(text).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for (line, next) in zip(lines, lines.dropFirst()) where line.hasPrefix("SettingsCardHeader(") && next == "CardDivider()" {
                headerLines.append(url.lastPathComponent + ": " + line)
            }
        }
        expectEqual(headerLines, [], "卡头(契约): 标题下面不画分隔线(14 章决策 76)")

        let content = sourceBody("struct ListeningStatsSourceRow: View {", in: src("lyrimuse/ListenBrainzStatsSection.swift"))
        expectEqual(sourceHas(content, "if hub.bothConnected { SettingsRowGroup { SettingsRow(") && !content.contains("CardDivider()"), true, "统计来源(契约): 自己带分组框")

        let design = src("lyrimuse/Settings/SettingsDesignSystem.swift")
        expectEqual(sourceHas(sourceBody("struct SettingsPillSegmentedControl<T: Hashable>: View {", in: design), "followsWindow && !inPopover && activeState == .inactive"), true,
                    "胶囊分段(契约): 只在设置页上跟着窗口变灰,浮层里不变")
        expectEqual(appCodeOccurrences(of: ".environment(\\.settingsSegmentsFollowWindow, true)"), ["lyrimuse/SettingsView.swift"],
                    "胶囊分段(契约): 只有设置窗口跟着变灰,从不激活的面板里不给")

        let settings = src("lyrimuse/SettingsView.swift")
        let menu = sourceBody("private func addBrowserMenuEntries(_ addable: [String], platformID: String) -> [SettingsGlassMenuEntry] {", in: settings)
        expectEqual(sourceHas(menu, ".action(FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID)"), true, "浏览器菜单(契约): 每条只写浏览器名")
        expectEqual(sourceHas(menu, "if addable.contains(where: { stores.trustedPlayers[$0] == nil }) { entries.append(.note(") && sourceCount(menu, "L10n.t(\"选择后同时添加到「其他 App」\")") == 1, true,
                    "浏览器菜单(契约): 说明只在有还没加进「其他 App」的时写一次,在最下面")

        // 设置行、开关小块的行尾按钮统一是胶囊,各页不用自己写。
        let plain = strippingCommentLines(design)
        expectEqual(sourceCount(plain, ".settingsGlassButtons() .buttonBorderShape(.capsule)"), sourceCount(plain, ".settingsGlassButtons()"),
                    "按钮形状(契约): 设计系统里挂玻璃按钮的插槽都带胶囊形状")
        expectEqual(sourceHas(src("lyrimuse/Settings/LyricsImportSettingsCard.swift"), ".settingsGlassButtons() .buttonBorderShape(.capsule)"), true, "按钮形状(契约): 「歌词导入」卡是胶囊")
    }
}
