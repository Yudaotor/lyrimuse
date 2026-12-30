import AppKit
import Foundation
import LyrimuseCore

private func surfaceSource(_ rel: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
}

/// 恢复函数里 `settings.x = …` / `s.x = …` 写了哪些项。
private func assignedSettings(_ body: Substring) -> [String] {
    body.matches(of: #/(?:^|\n)\s*(?:settings|s)\.(\w+) = /#).map { String($0.1) }.sorted()
}

/// `static let <name>: [StyleResetField] = [ … ]` 里列了哪些项。
private func listedFields(_ name: String, in text: String) -> [String] {
    guard let from = text.range(of: "static let \(name): [StyleResetField] = ["),
          let to = text.range(of: "\n    ]", range: from.upperBound..<text.endIndex) else { return [] }
    return text[from.upperBound..<to.lowerBound].matches(of: #/\.init\(\\\.(\w+)\)/#).map { String($0.1) }.sorted()
}

func runSettingsSurfaceTests() {
    // ---- 恢复默认之后的「撤销」----
    let settingsView = surfaceSource("lyrimuse/SettingsView.swift")
    let overlayRows = surfaceSource("lyrimuse/UI/OverlayStyleSettingsRows.swift")
    let notchRows = surfaceSource("lyrimuse/UI/NotchSettingsRows.swift")
    let menuBarStage = surfaceSource("lyrimuse/UI/MenuBarEditorStage.swift")
    let touchBarRows = surfaceSource("lyrimuse/UI/TouchBarSettingsRows.swift")
    let windowRestore = sourceBody("static func restoreDefaults(mini: Bool)", in: settingsView)
    let halves = windowRestore.components(separatedBy: "} else {")
    let plain = "static func restoreDefaults()"
    for (name, restored, listed) in [
        ("悬浮歌词", sourceBody("static func restoreTextAndColors()", in: overlayRows), listedFields("resetFields", in: overlayRows)),
        ("灵动岛", sourceBody(plain, in: notchRows), listedFields("resetFields", in: notchRows)),
        ("菜单栏", sourceBody(plain, in: menuBarStage), listedFields("resetFields", in: menuBarStage)),
        ("触控栏", sourceBody(plain, in: touchBarRows), listedFields("resetFields", in: touchBarRows)),
        ("歌词窗口迷你", halves.first ?? "", listedFields("miniResetFields", in: settingsView)),
        ("歌词窗口完整", halves.last ?? "", listedFields("resetFields", in: settingsView)),
    ] {
        let assigned = assignedSettings(restored[...])
        expectEqual(assigned.count > 15 && Set(assigned).count == assigned.count, true, "撤销重置: 扫得到\(name)恢复默认写的各项(\(assigned.count) 项)")
        expectEqual(listed, assigned, "撤销重置: \(name)撤销时放回的各项跟恢复默认写的逐项对上(漏一项 = 点了撤销那一项回不来)")
    }
    let cardRows = surfaceSource("lyrimuse/Settings/LiveActivitySettingsRows.swift")
    let cardReset = sourceBody("enum LiveActivityCardDefaults", in: cardRows)
    expectEqual(sourceHas(cardReset, "settings.liveActivityCardOptions.reset(settings.liveActivityCardStyle)")
                && sourceHas(cardReset, "settings.liveActivityCardLines = LiveActivityCardMetrics.defaultListLines")
                && sourceHas(cardReset, "[.init(\\.liveActivityCardOptions), .init(\\.liveActivityCardLines), .init(\\.liveActivityCardStyle)]"), true,
                "撤销重置: 实时活动只恢复正选着的那一套,换了样式「撤销」就作废")
    let pillReset = sourceBody("enum LiveActivityPillDefaults", in: cardRows)
    expectEqual(sourceHas(pillReset, "settings.liveActivityPillStyle = .coverAndLyrics\nsettings.liveActivityPillSides = nil\nsettings.liveActivityPillWidths = .init()")
                && sourceHas(pillReset, "[.init(\\.liveActivityPillStyle), .init(\\.liveActivityPillSides), .init(\\.liveActivityPillWidths)]"), true,
                "撤销重置: 菜单栏胶囊两侧的内容和宽度一起恢复,也一起撤销")
    expectEqual(sourceHas(sourceBody("private func resetButton(_ form: StyleResetForm)", in: cardRows), ".onDisappear { undo.forgetAll() }"), true,
                "撤销重置: 离开实时活动这一段就作废")
    let undo = surfaceSource("lyrimuse/UI/StyleResetUndo.swift")
    let restoreBody = sourceBody("func restoreDefaults(_ form: StyleResetForm)", in: undo)
    let undoBody = sourceBody("func undo(_ form: StyleResetForm)", in: undo)
    expectEqual(sourceHas(restoreBody, "if before.allSatisfy({ $0.isCurrent(settings) }) { records[form] = nil }"), true,
                "撤销重置: 恢复默认什么都没改时不出「撤销」")
    expectEqual(sourceHas(undoBody, "guard record.after.allSatisfy({ $0.isCurrent(settings) }) else { return }"), true,
                "撤销重置: 撤销前再核一次,之后又改过就不盖")
    expectEqual(sourceHas(undoBody, "for (key, value) in record.stored where Self.same(storedNow[key], value.after) {")
                && (undoBody.range(of: "let storedNow = Self.storedPreferences()")?.lowerBound ?? undoBody.endIndex)
                    < (undoBody.range(of: "form.writing {")?.lowerBound ?? undoBody.startIndex)
                && sourceHas(restoreBody, "stored[key] = (storedBefore[key], storedAfter[key])"), true,
                "撤销重置: 恢复之后又被别处写过的键不带回去")
    expectEqual(sourceHas(undoBody, "if let value = value.before { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }"), true,
                "撤销重置: 原来没存过的键撤销后也不留下")
    expectEqual(sourceHas(sourceBody("private func dropChanged()", in: undo), "records.filter { !$0.value.after.allSatisfy { $0.isCurrent(settings) } }")
                && sourceHas(undo, "AppSettings.shared.objectWillChange .receive(on: DispatchQueue.main) .sink"), true,
                "撤销重置: 重置之后这一套里哪一项又变了就作废,不管从哪改的")
    expectEqual(sourceHas(sourceBody("private func syncObserver()", in: undo), "guard !records.isEmpty else { observer = nil closeObserver = nil return }"), true,
                "撤销重置: 没有可撤销的时候不盯设置")
    let menu = surfaceSource("lyrimuse/UI/EditorStageToolbarReserve.swift")
    let resetMenu = sourceBody("struct EditorToolbarResetMenu: View", in: menu)
    expectEqual(sourceHas(resetMenu, "if canUndo { undo.undo(form) } else { shown.toggle() }")
                && sourceHas(resetMenu, ".onDisappear { undo.forgetAll() }"), true,
                "撤销重置: 工具栏那颗原地换成「撤销」,离开这一段就作废")
    expectEqual(sourceHas(undo, "publisher(for: NSWindow.willCloseNotification)")
                && sourceHas(undo, ".filter { TelemetryHang.windowTag(identifier: $0) == \"settings\" } .sink { [weak self] _ in MainActor.assumeIsolated { self?.forgetAll() } }")
                && TelemetryHang.windowTag(identifier: "com_apple_SwiftUI_Settings_window") == "settings", true,
                "撤销重置: 关掉设置窗口就作废")
    expectEqual(sourceHas(sourceBody("struct StyleResetRowButton: View", in: menu), "if undo.canUndo(form) { Button(L10n.t(\"撤销\")) { undo.undo(form) } } else { Button(L10n.t(\"恢复\")) { undo.restoreDefaults(form) } }"), true,
                "撤销重置: 抽屉里那一行跟工具栏那颗同一份")
    let drawer = surfaceSource("lyrimuse/UI/OverlayAllSettingsDrawer.swift")
    let stages = surfaceSource("lyrimuse/UI/OverlayEditorStage.swift") + surfaceSource("lyrimuse/UI/NotchEditorStage.swift")
        + menuBarStage + touchBarRows + settingsView
    for form in [".overlay", ".notch", ".menuBar", ".touchBar", "lyricsWindowResetForm"] {
        expectEqual([sourceCount(stages, "EditorToolbarResetMenu(form: \(form),"), sourceCount(stages + drawer, "StyleResetRowButton(form: \(form))")],
                    [1, 1], "撤销重置: \(form) 工具栏和抽屉各一颗")
    }
    // 绕过 StyleResetUndo 直接调恢复函数,就没有「撤销」。
    let callers = stages + drawer + overlayRows + notchRows
    expectEqual(["OverlayStyleDefaults.restoreTextAndColors()", "NotchStyleDefaults.restoreDefaults()", "MenuBarStyleDefaults.restoreDefaults()",
                 "TouchBarStyleDefaults.restoreDefaults()", "LyricsWindowStyleDefaults.restoreDefaults("].filter { callers.contains($0) }, [],
                "撤销重置: 界面不直接调恢复函数")
    expectEqual(sourceHas(undo, "UnsavedNotchPresetSnapshot.keeping(AppSettings.shared) { NotchStyleDefaults.restoreDefaults() }")
                && overlayRows.contains("ColorTheme.rememberUnsaved(settings)"), true,
                "撤销重置: 悬浮歌词的配色、灵动岛没存过的那套照旧留底")

    // ---- 快捷键录制框 ----
    let recorder = surfaceSource("lyrimuse/Settings/ShortcutRecorder.swift")
    let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Localization/Localizable.xcstrings")
    let catalog = (try? Data(contentsOf: catalogURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    let strings = catalog?["strings"] as? [String: Any] ?? [:]
    let font = NSFont.systemFont(ofSize: CGFloat(ShortcutRecorderMetrics.textSize))
    var measured = 0
    var tooWide: [String] = []
    for key in ShortcutRecorderMetrics.textKeys {
        var texts = ["zh-Hans": key]
        for (lang, entry) in (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:] {
            texts[lang] = ((entry as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        for (lang, text) in texts {
            measured += 1
            let width = Double((text as NSString).size(withAttributes: [.font: font]).width)
            if width > ShortcutRecorderMetrics.maxTextWidth { tooWide.append("\(lang)「\(text)」\(Int(width.rounded(.up)))pt") }
        }
    }
    expectEqual(measured >= ShortcutRecorderMetrics.textKeys.count * 16, true, "录制框: 三句话每种语言都量到了(\(measured) 条)")
    expectEqual(tooWide.sorted(), [], "录制框: 每种语言的每句话都放得进框(最多 \(Int(ShortcutRecorderMetrics.maxTextWidth))pt;放不下换短译文,别加宽)")
    expectEqual(ShortcutRecorderMetrics.maxTextWidth <= ShortcutRecorderMetrics.minimumWidth - 6, true, "录制框: 字两头不碰描边")
    expectEqual(recorder.matches(of: #/drawCentered\(L10n\.t\(([^)]*)\)/#).map { String($0.1) }.sorted(),
                ["ShortcutRecorderMetrics.emptyKey", "ShortcutRecorderMetrics.hoverKey", "ShortcutRecorderMetrics.recordingKey"],
                "录制框: 框里画的话都在量宽度的名单里")
    expectEqual(sourceHas(recorder, "recordButton.heightAnchor.constraint(equalToConstant: ShortcutRecorderButton.height), recordButton.centerYAnchor.constraint(equalTo: centerYAnchor),")
                && !recorder.contains("recordButton.bottomAnchor.constraint(equalTo: bottomAnchor)"), true,
                "录制框: 定高居中,名字折两行时不跟着变高")
    let conflict = sourceBody("static func check(", in: surfaceSource("lyrimuse/Settings/ShortcutConflict.swift"))
    if let system = conflict.range(of: "isTakenBySystem(shortcut)"), let menuItem = conflict.range(of: "mainMenuItem(matching: event)") {
        expectEqual(system.lowerBound < menuItem.lowerBound, true, "撞键提示: 系统占用先于自家菜单(⌘空格两边都有)")
    } else {
        expectEqual(true, false, "撞键提示: check 里找不到系统占用 / 主菜单两道判断")
    }

    // ---- ⌘W ----
    let mainMenu = surfaceSource("lyrimuse/MenuBar/AppMainMenu.swift")
    expectEqual(sourceHas(mainMenu, "CommandGroup(replacing: .saveItem) { Button(L10n.t(\"关闭窗口\")) { AppMenuActions.closeFrontWindow() } .keyboardShortcut(\"w\", modifiers: .command) }"), true,
                "主菜单: 有「文件 › 关闭窗口」⌘W(录全局快捷键时靠它认出 ⌘W)")
    let close = sourceBody("static func closeFrontWindow()", in: mainMenu)
    expectEqual(sourceHas(close, "window.performClose(nil)") && !close.contains(".close()") && !close.contains("terminate")
                && sourceHas(close, "$0.styleMask.contains(.closable) && !WindowActivation.isHidden($0)"), true,
                "主菜单: 关闭窗口走 performClose,跟点红色关闭按钮一样;没有关闭按钮的窗口关不掉")

    // ---- 版式 ----
    let corner = sourceBody("private func cornerRadiusRow(", in: notchRows)
    expectEqual(sourceHas(corner, "ForEach([L10n.t(\"默认\"), L10n.t(\"跟随刘海\")], id: \\.self)") && sourceHas(corner, ".frame(minWidth: 92, alignment: .trailing) .fixedSize()")
                && !corner.contains(".frame(width: 92"), true, "圆角: 下拉按最宽的那个读数留位置,不盖滑杆")
    let footprint = surfaceSource("lyrimuse/ListeningFootprintView.swift")
    expectEqual(sourceHas(footprint, "func standsAlone() -> some View { fixedSize(horizontal: false, vertical: true) }")
                && [".standsAlone()", "detailTile(.hours).standsAlone()", "regionsSummaryTile.standsAlone()", "detailTile(.regions).standsAlone()",
                    "hoursSummaryTile.standsAlone()"].allSatisfy { footprint.contains($0) }
                && ["private var heatmapTile: some View", "private var onThisDayTile: some View"].allSatisfy { sourceBody($0, in: footprint).contains(".standsAlone()") }, true,
                "足迹: 单独占一行的方块按内容定高(不定的话封面被压矮、热力图卡底下空一截)")
    expectEqual(sourceHas(sourceBody("private var lyricsWindowBehaviorRows: some View", in: settingsView), "SettingsTileGrid(columns: 3) {"), true,
                "迷你尺寸: 「行为」浮层三列")
    expectEqual(sourceHas(sourceBody("struct MenuBarContentRows: View", in: menuBarStage),
                          "SettingsRowGroupStack { SettingsRowGroup { VStack(spacing: 0) { lineRows } } SettingsRowGroup { MenuBarLyricsIconRow() } }"), true,
                "菜单栏: 「内容」浮层拆两组,一列放不下时分两列")
    let refreshLook = "Image(systemName: \"arrow.clockwise\").font(.system(size: 11)) } .buttonStyle(.glassIcon()) .foregroundStyle(.secondary)"
    expectEqual(["LastfmStatsSection.swift", "ListenBrainzStatsSection.swift"].filter { !sourceHas(surfaceSource("lyrimuse/\($0)"), refreshLook) }, [],
                "统计: 两页的刷新按钮同一个样子")

    // ---- 浮层对齐、主按钮形状、淡字 ----
    let appRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
    var centered: [String] = []
    for case let rel as String in FileManager.default.enumerator(atPath: appRoot.path) ?? .init() where rel.hasSuffix(".swift") {
        if sourceBytes(surfaceSource("lyrimuse/\(rel)"), contain: ".frame(width: 380)") { centered.append(rel) }
    }
    expectEqual(centered, [], "清单浮层: 定宽要写 alignment: .leading,不写时短清单会居中")
    expectEqual(sourceHas(sourceBody("private struct PendingListenPopover<Content: View>: View", in: surfaceSource("lyrimuse/AccountLinkingTab.swift")),
                          ".lineLimit(nil) .padding(14) .frame(width: 380, alignment: .leading)"), true,
                "待补交浮层: 放开从胶囊继承来的只排一行,长句折行不截断")
    let design = surfaceSource("lyrimuse/Settings/SettingsDesignSystem.swift")
    expectEqual(sourceHas(sourceBody("private struct SettingsProminentGlassButton: ViewModifier", in: design),
                          "content.buttonStyle(.glassProminent).tint(tint).buttonBorderShape(.capsule)"), true, "主按钮: 玻璃那一支一律胶囊")
    let manager = surfaceSource("lyrimuse/LyricsManager/LyricsManagerView.swift")
    expectEqual(sourceCount(manager, ".settingsGlassButtons() .buttonBorderShape(.capsule)") >= 3
                && sourceHas(settingsView, "Label(L10n.t(\"官网\"), systemImage: \"globe\") } .settingsGlassButtons() .buttonBorderShape(.capsule)"), true,
                "主按钮: 同一排的玻璃按钮也写胶囊,不混两种形状")
    var faint: [String] = []
    for rel in ["LastfmStatsSection", "ListenBrainzStatsSection", "PlayCountBreakdownPopover", "AccountLinkingTab", "ListeningFootprintView",
                "ListeningArtistRegionsView", "ListeningHoursView", "ListeningHeatmapView", "Settings/ListenSyncRow", "Settings/ListenImportRow"] {
        let lines = surfaceSource("lyrimuse/\(rel).swift").components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where line.contains(".foregroundStyle(.tertiary)") {
            // 往上找到这个颜色落在哪个视图上:图标、分隔点和「–」占位可以淡,别的文字不行。
            guard let owner = (0...6).lazy.compactMap({ i - $0 >= 0 ? lines[i - $0] : nil }).first(where: { $0.contains("Text(") || $0.contains("Image(") }) else {
                faint.append("\(rel):\(i + 1)")
                continue
            }
            if owner.contains("Text("), !owner.contains("\"·\""), !owner.contains("\"–\"") { faint.append("\(rel):\(i + 1)") }
        }
    }
    expectEqual(faint, [], "账号与统计: 有内容的字不用 .tertiary(对比度约 2:1),最淡用 .secondary")

    // ---- 足迹、导入行 ----
    expectEqual(sourceHas(footprint, "ViewThatFits(in: .horizontal) { HStack(alignment: .center, spacing: 8) { sectionTitle(L10n.t(\"收听时段与歌手\")).fixedSize()"), true,
                "足迹: 标题和三段选择一行放不下就上下两行,标题不截断")
    expectEqual(sourceHas(footprint, "legendCell(start + 1, segments: segments, covered: covered, wholeName: true)")
                && sourceHas(footprint, "VStack(alignment: .leading, spacing: 4) { ForEach(segments.indices, id: \\.self) { legendCell($0, segments: segments, covered: covered) } }"), true,
                "足迹: 地区图例两列放不下全名就改一列")
    expectEqual(sourceHas(surfaceSource("lyrimuse/Settings/ListenImportRow.swift"), "if case .loadFailed = state { Button(L10n.t(\"重试\")) { service.retryPreview() } }"), true,
                "收听文件: 预览没读出来时能用同一个文件重试")
    expectEqual(sourceHas(sourceBody("func retryPreview()", in: surfaceSource("lyrimuse/Settings/ListenImportService.swift")), "open(url)"), true,
                "收听文件: 重试走选文件那条路")
}
