import AppKit

/// 动作类菜单每一项都带图标(macOS 27 的菜单默认不画,要在菜单里声明)。选取值、靠勾选表示的菜单不配,列在下面的名单里。
/// 自己建的 `NSMenu` 由 listenbrainz 组的「菜单图标」几条守着。
func runMenuIconTests() {
    let files = appCodeFiles.filter { $0.label.hasPrefix("lyrimuse/") }
        .map { (name: ($0.label as NSString).lastPathComponent, code: strippingCommentLines($0.text)) }
    func code(_ name: String) -> String { files.first { $0.name == name }?.code ?? "" }
    func counts(_ pattern: String) -> [String: Int] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var out: [String: Int] = [:]
        for file in files {
            let n = regex.numberOfMatches(in: file.code, range: NSRange(file.code.startIndex..., in: file.code))
            if n > 0 { out[file.name] = n }
        }
        return out
    }
    /// 一段菜单内容里的按钮都带图标:只认 `Button(标题, systemImage: …)` 这一种写法。
    func allButtonsHaveIcons(_ body: String) -> Bool {
        !body.isEmpty && body.components(separatedBy: "Button(").count == body.components(separatedBy: "systemImage:").count
            && !body.contains("Button {") && !body.contains("Picker(") && !body.contains("Menu {")
    }

    expectEqual(sourceHas(code("MenuItemImageVisibility.swift"), "contextMenu { items().labelStyle(.titleAndIcon) }"), true,
                "动作菜单: actionContextMenu 声明图标和文字都要")

    // 直接写 `.contextMenu` 的只能是取值类菜单。新加动作类右键菜单用 `actionContextMenu`。
    expectEqual(counts(#"\.contextMenu\b"#),
                ["AccountLinkingTab.swift": 1, "RecentListensPanel.swift": 1, "IdleStandbyView.swift": 1, "LyricsWindowView.swift": 2],
                "动作菜单: 直接用 .contextMenu 的只有取值类菜单")
    expectEqual(["RecentListensPanel.swift", "IdleStandbyView.swift", "LyricsWindowView.swift"]
                    .map { sourceCount(code($0), ".contextMenu { if hub.bothConnected { ListeningSourceMenu() } }") }, [1, 1, 2],
                "动作菜单: 统计来源那几处是取值菜单")
    let digestMenu = sourceBody(".contextMenu {", in: code("AccountLinkingTab.swift"))
    expectEqual(digestMenu.contains("Picker(") && !digestMenu.contains("Button"), true, "动作菜单: 报告数据来源那一处是取值菜单")

    // 每一处 actionContextMenu:按钮都带图标;内容交给别的函数拼的,那个函数在下面单独查。
    let builders = ["PanelLayoutActionMenu", "savedItemMenu", "LyricPluginActionMenu", "menu"]
    let callPattern = try? NSRegularExpression(pattern: #"\b([A-Za-z]*[Mm]enu[A-Za-z]*)\("#)
    var blocks: [String] = []
    var bad: [String] = []
    for file in files where file.name != "MenuItemImageVisibility.swift" {
        for part in file.code.components(separatedBy: ".actionContextMenu").dropFirst() {
            let body = sourceBody("{", in: part)
            blocks.append(body)
            let calls = callPattern?.matches(in: body, range: NSRange(body.startIndex..., in: body))
                .compactMap { Range($0.range(at: 1), in: body).map { String(body[$0]) } } ?? []
            let delegated = !calls.isEmpty && calls.allSatisfy(builders.contains)
            let direct = calls.isEmpty && body.contains("Button(") && allButtonsHaveIcons(body)
            if !delegated && !direct { bad.append("\(file.name): \(body)") }
        }
    }
    expectEqual(blocks.count >= 11, true, "动作菜单: 找得到各处右键菜单")
    expectEqual(bad, [], "动作菜单: 右键菜单里的动作都带图标")

    let lastfm = code("LastfmStatsSection.swift")
    let appLinks = sourceBody("static func appLinksMenu(", in: lastfm)
    let saved = sourceBody("private func savedItemMenu(", in: code("PresetLibrarySection.swift"))
    let layout = code("MenuBarPanelLayoutSettings.swift")
    let layoutMenu = sourceBody("struct PanelLayoutActionMenu: View {", in: layout)
    let plugins = code("LyricPluginsPage.swift")
    let pluginMenu = sourceBody("@ViewBuilder var contextMenuItems: some View {", in: plugins)
    expectEqual([appLinks, saved, layoutMenu, pluginMenu].map(allButtonsHaveIcons), [true, true, true, true],
                "动作菜单: 榜单与最近记录、已保存预设、面板布局、歌词来源几份菜单都带图标")
    expectEqual(sourceHas(lastfm, "content.actionContextMenu { menu() }"), true, "动作菜单: 榜单与最近记录的右键菜单声明显示图标")
    // 最近记录另加的几项(`hasExtra`)和面板布局的动作项。
    let extras = files.flatMap { file in
        file.code.components(separatedBy: "hasExtra: stats.").dropFirst().map { sourceBody("{", in: $0) }
    }
    expectEqual(extras.count == 1 && extras.allSatisfy(allButtonsHaveIcons), true, "动作菜单: 最近记录另加的项带图标")
    let layoutActions = layout.components(separatedBy: "PanelLayoutAction(id:").dropFirst().map { $0.prefix { $0 != "{" } }
    expectEqual(layoutActions.count >= 5 && layoutActions.allSatisfy { $0.contains("symbol:") || $0.contains("checked:") }, true,
                "动作菜单: 面板布局的动作项都给图标(勾选项除外)")

    // SwiftUI 的 `Menu`:排序、面板下拉、统计来源小图标是取值;歌词库、详情、搜索歌词的「⋯」另有守卫。新加一处要先归类。
    expectEqual(counts(#"(?<![\w.])Menu\s*[\{\(]"#),
                ["LyricsManagerView.swift": 3, "LyricsSearchSheet.swift": 1, "MenuBarPanelQuickSettings.swift": 1, "SettingsDesignSystem.swift": 1],
                "动作菜单: SwiftUI Menu 的处数")
    expectEqual(counts(#"\.settingsIconMenu\("#), ["ListeningSourceBadge.swift": 1], "动作菜单: 图标点开的菜单只有统计来源")

    // 自己画的玻璃「⋯」浮层(歌词来源)跟右键菜单同一份,同样带图标。
    expectEqual(sourceCount(plugins, #"SettingsGlassActionMenu(systemImage: "ellipsis""#), 2, "动作菜单: 玻璃「⋯」的处数")
    expectEqual(sourceHas(plugins, "destructive ? .destructiveAction(title, symbol: symbol, perform) : .action(title, symbol: symbol, perform)")
                    && sourceHas(code("SettingsDesignSystem.swift"), "GlassPopoverMenuRow(title: title, symbol: symbol, checked: false, showsCheck: false)")
                    && sourceHas(code("SettingsDesignSystem.swift"), "GlassPopoverMenuRow(title: title, symbol: symbol, checked: false, showsCheck: false, destructive: true)"),
                true, "动作菜单: 玻璃「⋯」把图标传到行上")

    // 用到的图标名都画得出图。
    let pluginInit = sourceBody("struct LyricPluginActionMenu {", in: plugins)
    let nudge = sourceBody("var panelSymbol: String {", in: sourceBody("extension MenuBarPanelLayout.NudgeDirection {", in: layout))
    var literals: [String] = []
    func collect(_ pattern: Regex<(Substring, Substring)>, in text: String) {
        literals += text.matches(of: pattern).map { String($0.output.1) }
    }
    for body in blocks + [appLinks, saved] { collect(#/systemImage: "([a-z0-9.]+)"/#, in: body) }
    for body in [layout, pluginInit] { collect(#/symbol: "([a-z0-9.]+)"/#, in: body) }
    collect(#/return "([a-z0-9.]+)"/#, in: nudge)
    for match in pluginInit.matches(of: #/\? "([a-z0-9.]+)" : "([a-z0-9.]+)"/#) { literals += [String(match.output.1), String(match.output.2)] }
    let names = Set(literals)
    expectEqual(names.isSuperset(of: ["doc.on.doc", "trash", "minus.circle", "arrow.up", "info.circle", "arrow.down.circle", "arrow.up.forward.app"]), true,
                "动作菜单: 认得出用到的图标")
    expectEqual(names.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }.sorted(), [],
                "动作菜单: 图标名都画得出图")
}
