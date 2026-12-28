import AppKit
import Foundation
import LyrimuseCore

// 菜单栏面板正在播放卡上跟着状态走的两样(没找到词时接「搜索歌词…」、没词可调时收起时间轴微调),和几页快捷设置的画法。
// 见 06 章决策 143。

func checkMenuBarPanelCard() {
    // ---- 1. 没找到词时给不给搜索:跟歌词窗口空状态逐档一致 ----
    var differs: [String] = []
    var offered = 0
    for bits in 0..<(1 << 8) {
        func on(_ i: Int) -> Bool { bits & (1 << i) != 0 }
        let transcript = on(7)
        let line = LyricsLineDisplay.resolve(hasWordTiming: false, hasCurrentLine: false, isAdBreak: on(0), isRadioTalk: on(1),
                                             isInstrumental: on(2), hasNoLyrics: on(3), engineNotRunning: on(4), networkDown: on(5),
                                             hasLyricsContent: false, isPlaying: on(6))
        let window = LyricsWindowEmptyState.resolve(.init(hasTitle: true, isAdBreak: on(0), isRadioTalkBreak: on(1), isInstrumental: on(2),
                                                          hasNoLyrics: on(3), usesTranscript: transcript, engineNotRunning: on(4),
                                                          engineNetworkDown: on(5), hasLyricsContent: false, isPlaying: on(6)))
        let here = line.offersSearch(usesTranscript: transcript)
        if here { offered += 1 }
        if here != (window.offersSearch && !transcript) { differs.append(String(bits, radix: 2)) }
    }
    expectEqual(differs, [], "面板搜索入口: 每一种状态组合都跟歌词窗口那颗一致")
    expectEqual(offered > 0, true, "面板搜索入口: 上面那一遍真的有给的")
    let all: [LyricsLineDisplay] = [.words, .plain, .adBreak, .radioTalk, .instrumental, .noLyrics, .engineNotRunning, .networkDown,
                                    .searching, .idle]
    expectEqual(all.filter { $0.offersSearch(usesTranscript: false) }, [.noLyrics, .networkDown],
                "面板搜索入口: 只有「暂无歌词」「网络连接失败」给,广告、口白、纯音乐、正在搜都不给")
    expectEqual(all.filter { $0.offersSearch(usesTranscript: true) }, [], "面板搜索入口: 播客哪一档都不给")

    // ---- 2. 时间轴微调画不画 ----
    expectEqual(all.filter { !$0.offersTimelineControls }, [.adBreak, .radioTalk, .instrumental, .noLyrics],
                "面板时间轴微调: 广告、口白、纯音乐、暂无歌词不画,正在搜索、断网、间奏照旧画")

    // ---- 3. 「歌词提前 / 延后」的图标 ----
    expectEqual([LyrimuseAction.lyricsAdvanceHotkey.iconName, LyrimuseAction.lyricsDelayHotkey.iconName], ["plus", "minus"],
                "歌词提前 / 延后: 图标是 ＋ 和 −,跟正在播放卡上那两颗一样")

    // ---- 4. 接线 ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let panel = source("lyrimuse/MenuBar/MenuBarPanel.swift")
    let quick = source("lyrimuse/MenuBar/MenuBarPanelQuickSettings.swift")
    let rows = source("lyrimuse/MenuBar/MenuBarPanelLyricsManagerQuick.swift")
    let lyricLine = sourceBody("private var lyricLine: some View {", in: panel)
    let status = sourceBody("private func lyricStatus(actionTitle: String", in: panel)
    expectEqual(sourceHas(lyricLine, "} else if lyricDisplay.offersSearch(usesTranscript: playback.currentTrackUsesTranscript) {\nlyricStatus(actionTitle: L10n.t(\"搜索歌词…\")) { AppActions.shared.openLyricsQuickSearch?() }")
                    && sourceHas(status, "close()\naction()"), true,
                "面板搜索入口: 判据走 Core,点了先收面板再开搜索小窗")
    expectEqual(sourceHas(lyricLine, "} else if lyricDisplay == .engineNotRunning {")
                    && sourceHas(lyricLine, "lyricStatus(actionTitle: L10n.t(\"打开设置…\")) {\nAppActions.shared.openSettings(path: SettingsDeepLink.engineServicePath)"), true,
                "面板引擎未运行: 灰字后面接「打开设置…」,落到看得到歌词引擎那一行的分段")
    checkPanelStatusWidths(root: root)
    checkPanelNotices(panel: panel)
    checkPanelTileIcon(panel: panel)
    expectEqual(sourceHas(panel, "showsOffsetControls: lyricDisplay.offersTimelineControls,")
                    && sourceHas(panel, "if showsOffsetControls { offsetControls } else { offsetControls.hidden() }"), true,
                "面板时间轴微调: 不画时照样占着原来那么大,两边的时间和卡片高度不动")
    expectEqual(sourceHas(panel, "Text(offsetText)\n.lineLimit(1)\n.minimumScaleFactor(0.6)"), true,
                "面板时间轴微调: 语言里「歌词」一词长时缩字,数值不被截掉")
    // ＋ 是提前(步长为正),− 是延后:卡片、快捷键、格子三处同一个方向。
    let controls = sourceBody("private var offsetControls: some View {", in: panel)
    let runner = source("lyrimuse/Settings/LyrimuseActionRunner.swift")
    expectEqual([sourceHas(controls, "offsetButton(\"plus\", help: nudgeHelp(L10n.t(\"提前\"))) {\n_ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: lyricsOffsetStepMs)"),
                 sourceHas(controls, "offsetButton(\"minus\", help: nudgeHelp(L10n.t(\"延后\"))) {\n_ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: -lyricsOffsetStepMs)"),
                 sourceHas(runner, "case .lyricsAdvanceHotkey:\nshowOffsetBanner(PlaybackCoordinator.shared.nudgeLyricsOffset(by: stepMs ??"),
                 sourceHas(runner, "case .lyricsDelayHotkey:\nshowOffsetBanner(PlaybackCoordinator.shared.nudgeLyricsOffset(by: -(stepMs ??")],
                [true, true, true, true], "歌词提前 / 延后: 卡片上的 ＋ − 跟快捷键、面板格子同一个方向")
    expectEqual(sourceHas(rows, "PanelQuickCaption(text: title == nil ? L10n.t(\"未在播放\") : L10n.t(\"正在播放\"))")
                    && rows.contains("caption(song?.title)"), true,
                "歌词管理背面: 没有歌时小标题只有「未在播放」一句")
    expectEqual([sourceHas(rows, "PanelQuickRow(L10n.t(\"搜索歌词…\"), dimmed: song == nil)"),
                 sourceHas(rows, "dimmed: song == nil && round == nil)"),
                 sourceHas(rows, "PanelQuickRow(L10n.t(\"标为纯音乐\"), dimmed: song == nil)"),
                 quick.components(separatedBy: ".foregroundStyle(titleStyle)").count == 3,
                 sourceHas(quick, "dimmed ? AnyShapeStyle(Color.primary.opacity(0.4)) : AnyShapeStyle(.primary)")],
                [true, true, true, true, true],
                "歌词管理背面: 没有歌时三行名字变淡(还能按的「停止重新匹配」不变淡),淡在字色里、不用视图透明度")
    let groups = sourceBody("@ViewBuilder private var displayedOnGroup: some View {", in: quick)
    let mainRows = sourceBody("@ViewBuilder private var rows: some View {", in: quick)
    expectEqual([groups.contains("$settings.overlayShowTranslation"), groups.contains("$settings.showTranslation"),
                 groups.contains("$settings.overlayShowRomanization"), groups.contains("$settings.showRomanization"),
                 mainRows.contains("ShowTranslation"), mainRows.contains("ShowRomanization"),
                 sourceHas(quick, "PanelQuickCaption(text: L10n.t(\"显示在\"))")], [true, true, true, true, false, false, true],
                "显示译文 / 读音背面: 「悬浮歌词」「歌词窗口」单独一组,上面小标题「显示在」")
    let reset = sourceBody("private struct PanelOffsetResetButton: View {", in: quick)
    expectEqual(sourceHas(reset, ".buttonBorderShape(.capsule)") && sourceHas(reset, ".disabled(offsetMs == 0)")
                    && sourceHas(reset, ".onReceive(PlaybackCoordinator.shared.$trackLyricsOffsetMs"), true,
                "歌词偏移背面: 「重置」是胶囊,没调过时灰着,调了当场跟上")
    // 面板里的玻璃按钮一律写明形状:漏了画成方角。
    let files = ["MenuBarPanel", "MenuBarPanelQuickSettings", "MenuBarPanelLyricsManagerQuick", "MenuBarPanelEditorial"]
    let bare = files.flatMap { name -> [String] in
        let parts = source("lyrimuse/MenuBar/\(name).swift").components(separatedBy: "\n")
        return parts.indices.filter { i in
            (parts[i].contains(".settingsGlassButtons()") || parts[i].contains(".settingsProminentGlassButton(")) && !parts[i].contains("//")
                && !parts[i..<min(i + 4, parts.count)].contains { $0.contains(".buttonBorderShape(") }
        }.map { "\(name):\($0 + 1)" }
    }
    expectEqual(bare, [], "面板: 玻璃按钮都写了形状(胶囊或圆)")
    let truncation = sourceBody("struct TruncatedTextHelp: ViewModifier {", in: quick)
    expectEqual(sourceHas(truncation, ".modifier(OptionalHelp(text: fullWidth > shownWidth + 0.5 ? text : nil))")
                    && panel.components(separatedBy: "TruncatedTextHelp(text: display").count - 1 == 5
                    && source("lyrimuse/MenuBar/MenuBarPanelIdleCard.swift").components(separatedBy: "TruncatedTextHelp(text: ").count - 1 == 5, true,
                "正在播放卡: 歌名、歌手、专辑被截断时才挂悬停提示,播放中和停播两种卡、两档大小都有")
}

/// 歌词行「灰字状态 + 蓝字按钮」每种语言都放得进卡片(296pt 宽),灰字最多缩到八成。
private func checkPanelStatusWidths(root: URL) {
    let url = root.deletingLastPathComponent().appendingPathComponent("Localization/Localizable.xcstrings")
    let catalog = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let strings = catalog?["strings"] as? [String: Any] ?? [:]
    func values(_ key: String) -> [String: String] {
        let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
        var out = localizations.compactMapValues { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
        out["zh-Hans"] = key
        return out
    }
    func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium)]).width
    }
    let panel = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/MenuBar/MenuBarPanel.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("private func lyricStatus(actionTitle: String", in: panel), "lyricContent.minimumScaleFactor(0.8)"), true,
                "面板状态行: 灰字放不下时缩到八成")
    let pairs: [(String, String)] = [("歌词引擎未运行", "打开设置…"), ("网络连接失败", "搜索歌词…"), ("暂无歌词", "搜索歌词…")]
    for (status, action) in pairs {
        let actions = values(action), statuses = values(status)
        var tight: [String] = []
        for (language, text) in statuses {
            let needed: CGFloat = width(text) * 0.8 + width(actions[language] ?? "") + 10
            if needed > 296 { tight.append(language) }
        }
        expectEqual(statuses.count >= 16 && actions.count == statuses.count, true, "面板状态行: 「\(status)」「\(action)」各语言都取得到")
        expectEqual(tight.sorted(), [], "面板状态行: 「\(status)」接「\(action)」各语言都放得下")
    }
}

/// 面板顶上几条横条只摆一条,权限最先。
private func checkPanelNotices(panel: String) {
    func shown(_ wants: Set<MenuBarPanelNotice>) -> MenuBarPanelNotice? { MenuBarPanelNotice.shown(wants.contains) }
    expectEqual([shown([]), shown([.automation]), shown([.starPrompt, .whatsNew, .automation, .languageOffer]),
                 shown([.whatsNew, .starPrompt]), shown([.starPrompt])],
                [nil, .automation, .automation, .whatsNew, .starPrompt],
                "面板横条: 权限最先,一次只出一条,它没了轮到下一条")
    let notice = sourceBody("@ViewBuilder private var topNotice: some View {", in: panel)
    let body = sourceBody("private var mainBody: some View {", in: panel)
    expectEqual([sourceHas(notice, "case .automation: automationAlert.alert != nil"),
                 sourceHas(notice, "AutomationAlertBanner(player: alert.player) {\nclose()\nAutomationAlertMonitor.shared.resolve()"),
                 sourceHas(panel, "@ObservedObject private var automationAlert = AutomationAlertMonitor.shared"),
                 sourceHas(body, "topNotice\n") && !body.contains("Banner("),
                 sourceHas(body, "AutomationAlertMonitor.shared.refresh()")],
                [true, true, true, true, true],
                "面板权限横条: 数据和动作跟右键菜单同一份,开面板时查一次,横条都从同一处出")
}

/// 有名字折成两行时图标缩一圈,只有一行时一点不变。
private func checkPanelTileIcon(panel: String) {
    // 名字 11pt 半粗:一行约 14,两行约 27;还没量到是 0。
    let heights: [CGFloat] = [0, 13, 14, 26, 27], sizes: [CGFloat] = [36, 36, 36, 30, 30]
    expectEqual(heights.map { PanelTileIcon.diameter(titleHeight: $0) }, sizes,
                "面板格子图标: 有一格名字折成两行时整片从 36 缩到 30")
    let glyphs: [CGFloat] = [PanelTileIcon.glyph(16, diameter: 36), PanelTileIcon.glyph(16, diameter: 30)], expected: [CGFloat] = [16, 13]
    expectEqual(glyphs, expected, "面板格子图标: 符号跟着圆底缩")
    // 两行名字:圆底 + 间距 5 + 两行,上下各留得出 4pt。
    let room: CGFloat = PanelGridGeometry.menuBarPanel.rowHeight - 5 - 27
    expectEqual([PanelTileIcon.compactDiameter, PanelTileIcon.diameter].map { (d: CGFloat) -> Bool in room - d >= 8 }, [true, false],
                "面板格子图标: 缩小之后上下留得出空")
    let knob = sourceBody("private struct KnobTile: View {", in: panel)
    expectEqual(sourceHas(knob, "let diameter = PanelTileIcon.diameter(titleHeight: titleHeight)")
                    && sourceHas(knob, "iconCircle(diameter, glyph: PanelTileIcon.glyph(16, diameter: diameter))"), true,
                "面板格子图标: 按同一片里最高的名字定大小")
}
