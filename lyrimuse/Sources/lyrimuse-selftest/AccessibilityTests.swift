import AppKit
import Foundation
import LyrimuseCore

/// 读屏、键盘、「降低透明度 / 增强对比度」的接线,和网页副屏「你的常听」分段的尺寸。
/// 「读屏念不出名字的控件」由 `ControlNameGate` 全仓扫,在 contracts-settings 组。
@MainActor
func runAccessibilityTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent("Sources/lyrimuse/" + rel), encoding: .utf8)) ?? ""
    }

    // MARK: 网页副屏「你的常听」分段(19 章决策 54)
    let catalog = (try? Data(contentsOf: root.appendingPathComponent("Localization/Localizable.xcstrings")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["strings"] as? [String: Any] ?? [:]
    func localizations(_ key: String) -> [String: Any] { (catalog[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:] }
    func text(_ key: String, _ language: String) -> String? {
        ((localizations(key)[language] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }
    func width(_ string: String) -> CGFloat {
        [NSFont.Weight.regular, .semibold].map {
            ceil(NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: $0)]).size().width)
        }.max() ?? 0
    }
    let languages = localizations("歌手").keys.filter { $0 != "zh-Hans" }.sorted()
    expectEqual(languages.count >= 15, true, "常听分段: 读到了各语言的标签(守卫自身没跑空)")
    var outside: [String] = [], squeezed: [String] = []
    for language in ["zh-Hans"] + languages {
        for keys in [["歌手", "专辑", "歌曲"], ["近 7 天", "近 30 天", "近一年", "全部"], ["本周", "本月", "今年", "全部"]] {
            let widths = keys.compactMap { language == "zh-Hans" ? $0 : text($0, language) }.map(width)
            if widths.count != keys.count { outside.append("\(language) 缺标签") }
            // 手机竖屏(320 宽减两边 8、内边距 10)、常见手机竖屏(390)、宽得放下的画面。
            for available in [CGFloat(284), 354, 900] {
                let row = WebLyricsSegments.row(widths, available: available)
                let total = row.cells.reduce(0, +) + WebLyricsSegments.gap * CGFloat(keys.count - 1) + 2 * WebLyricsSegments.gap
                if total > available + 0.01 { outside.append("\(language) \(keys[0]) \(Int(available)): \(Int(total))") }
                if zip(row.cells, row.textWidths).contains(where: { $0 < $1 }) { squeezed.append("\(language) \(keys[0]) \(Int(available))") }
            }
        }
    }
    expectEqual(outside, [], "常听分段: 每种语言、手机竖屏到大屏,整排都在面板里")
    expectEqual(squeezed, [], "常听分段: 每格都装得下留给字的宽")
    expectEqual(WebLyricsSegments.row([20, 30], available: 300), .init(cells: [64, 64], textScale: 1, textWidths: [20, 30]),
                "常听分段: 放得下时短标签各格一样宽,字不缩")
    expectEqual(WebLyricsSegments.row([100, 100], available: 218), .init(cells: [106, 106], textScale: 1, textWidths: [100, 100]),
                "常听分段: 差一点时先收左右的空,字不缩")
    let tight = WebLyricsSegments.row([100, 100], available: 174)
    expectEqual([tight.cells.reduce(0, +) == 168, tight.textScale == 0.8], [true, true], "常听分段: 空收到底再缩字")
    expectEqual(WebLyricsSegments.row([100, 100], available: 74).textScale, WebLyricsSegments.smallestTextScale, "常听分段: 字最多缩到这一档")
    expectEqual(WebLyricsSegments.row([], available: 100).cells, [], "常听分段: 没有标签时不出格子")
    let chrome = app("WebLyrics/WebLyricsChrome.swift")
    let panel = sourceBody("private func layoutChartsPanel(", in: chrome)
    expectEqual([sourceHas(panel, "max(WebLyricsSegments.naturalWidth(kindWidths), WebLyricsSegments.naturalWidth(periodWidths))"),
                 sourceHas(sourceBody("private func segmented(", in: chrome), "let row = WebLyricsSegments.row(texts, available: available)")],
                [true, true], "常听分段(契约): 面板按宽的那一排加宽,放不下时收进面板")
    expectEqual(sourceHas(panel, "let contentHeight = max(10 * (9 + WebLyricsDraw.lineHeight("), true,
                "常听分段(契约): 列表那块总留 10 行的高,换档时面板不变高、分段不移走")

    // MARK: 网页副屏失效链接页
    let server = app("WebLyrics/WebLyricsServer.swift")
    expectEqual([sourceHas(server, "detail: channel == .screen ? L10n.t(\"在 Mac 上打开 Lyrimuse「设置 › 歌词显示 › 歌词窗口 › 网页歌词」，重新扫描二维码\") : nil"),
                 sourceHas(sourceBody("static func messagePage(", in: app("WebLyrics/WebLyricsPages.swift")), "<span>\\(escapeHTML($0))</span>")],
                [true, true], "失效链接页(契约): 副屏那条说去哪里重新扫码,OBS 那条不说;文字转义")

    // MARK: 「降低透明度」「增强对比度」下的卡片底(06 章决策 149)
    let design = app("Settings/SettingsDesignSystem.swift")
    expectEqual(sourceHas(design, "reduceTransparency || contrast == .increased ? .regular : .clear"), true,
                "卡片底(契约): 两个系统开关任一开着就不用 .clear(那时它画成深灰,黑字看不清)")
    expectEqual([sourceHas(sourceBody("private struct OnboardingCardBackground: ViewModifier {", in: design),
                           "Glass.card(reduceTransparency: reduceTransparency, contrast: contrast)"),
                 sourceHas(sourceBody("private struct MenuBarPanelCardBackground: ViewModifier {", in: design),
                           ".card(reduceTransparency: reduceTransparency, contrast: contrast)")], [true, true],
                "卡片底(契约): 首次引导和菜单栏面板的卡片都走同一个判断")

    // MARK: 键盘(14 章决策 402、11 章决策 222)
    let controls = app("UI/AccessibleControls.swift")
    let pressable = sourceBody("private struct KeyboardPressable: ViewModifier {", in: controls)
    expectEqual([sourceHas(pressable, "guard enabled, focused else { return .ignored }"), sourceHas(pressable, "@Environment(\\.isFocused) private var isFocused"),
                 sourceHas(sourceBody("func keyboardPressable(", in: controls), "if holdsControls, !enabled { self } else {"),
                 sourceHas(app("ListenBrainzStatsSection.swift"), ".keyboardPressable(open != nil, holdsControls: true) { open?() }")],
                [true, true, true, true], "键盘可按(契约): 焦点在行里的开关、按钮上时空格归它们;按不动的行不挡里面的按钮")
    expectEqual([sourceHas(pressable, "focusable(enabled, interactions: .activate)"), sourceHas(pressable, ".onKeyPress(.space) {"),
                 pressable.contains(".return")], [true, true, false],
                "键盘可按(契约): 只在系统开着键盘导航时进 Tab 顺序,只认空格(认回车的话行里按钮的回车会冒上来)")
    for (file, code) in [("Settings/SettingsDesignSystem.swift", ".onTapGesture(perform: action) .keyboardPressable(action: action)"),
                         ("Settings/LabsPage.swift", ".onTapGesture(perform: action) .keyboardPressable(action: action)"),
                         ("SettingsView.swift", ".onTapGesture { toggleOtherScripts() } .keyboardPressable { toggleOtherScripts() }"),
                         ("UI/IdleStandbyView.swift", ".onTapGesture { onOpen(entry) } .keyboardPressable { onOpen(entry) }"),
                         ("Settings/NotificationChannelsSection.swift", ".onTapGesture { editing = channel } .keyboardPressable { editing = channel }")] {
        expectEqual(sourceHas(app(file), code), true, "键盘可按(契约): \(file) 整行可点的行,按空格跟点一下是同一个动作")
    }
    let preview = app("LyricsManager/LyricsPreviewScrollView.swift")
    let leave = sourceBody("private func leaveOnTab(_ event: NSEvent) -> NSEvent?", in: preview)
    expectEqual([sourceHas(preview, "return event.type == .keyDown ? self.leaveOnTab(event) : self.redirect(event)"),
                 sourceHas(preview, ".mouseMoved, .keyDown,"),
                 sourceHas(leave, "focused.isDescendant(of: self)"),
                 sourceHas(leave, "window.selectKeyView(following: self)"), sourceHas(leave, "window.selectKeyView(preceding: self)")],
                [true, true, true, true, true], "歌词管理预览(契约): 点选过歌词文字之后按 Tab 走得出来")
    expectEqual(sourceBytes(app("LyricsManager/LyricsManagerParts.swift"), contain: ".focusable(false)\n"), true,
                "歌词管理预览(契约): 整块预览不进 Tab 顺序,文字照样可选")

    // MARK: 歌词窗口的歌词行(07 章决策 266)
    let list = app("UI/LyricsLayerList.swift")
    expectEqual([sourceHas(sourceBody("override func accessibilityChildren() -> [Any]?", in: list), "if let accessibilityRows { return accessibilityRows }"),
                 sourceHas(sourceBody("override func accessibilityChildren() -> [Any]?", in: list), "accessibilityRows = rows"),
                 sourceHas(list, "rowSource = (key, ink) accessibilityRows = nil")], [true, true, true],
                "歌词行(契约): 给读屏的元素由列表留着(辅助功能只弱引用),换歌重建")
    let linePress = sourceBody("fileprivate func accessibilityPress(", in: list)
    expectEqual([sourceHas(linePress, "guard let onTapLine, canTapLines() else { return nil }\nreturn { onTapLine(i) }"),
                 sourceHas(sourceBody("override func isAccessibilitySelectorAllowed(", in: list), "list?.accessibilityPress(row) != nil"),
                 sourceHas(sourceBody("override func accessibilityPerformPress()", in: list), "guard let press = list?.accessibilityPress(row) else { return false }\npress()\nreturn true"),
                 sourceHas(app("UI/LyricsWindowView.swift"), "canTapLines: { PlaybackCoordinator.shared.acceptsSeek }"),
                 sourceHas(app("UI/NotchExpandedLyricList.swift"), "onTapLine: { seek(toLine: $0) },\ncanTapLines: { PlaybackCoordinator.shared.acceptsSeek },")],
                [true, true, true, true, true], "歌词行(契约): 读屏按下跟鼠标点一句同一个动作,跳不动的播放器不报能按")

    // MARK: 一颗按钮、一行只念一遍(14 章决策 401)
    expectEqual(sourceHas(app("UI/EditorToolbarButtonLabel.swift"), ".accessibilityElement(children: .combine) .help(title"), true,
                "工具栏按钮(契约): 先合成一个元素再挂提示,提示不按子视图各念一遍")
    expectEqual(sourceHas(sourceBody("private var otherScriptsRow: some View", in: app("SettingsView.swift")), ".accessibilityElement(children: .combine)"), true,
                "其他文字那行(契约): 整行是一颗按钮")

    // MARK: 悬浮歌词控制条(04 章决策 147)
    let overlay = app("UI/LyricsOverlayView.swift")
    let button = sourceBody("private func iconButton(", in: overlay)
    expectEqual([sourceHas(button, ".accessibilityElement() .accessibilityLabel(controlName(id))"),
                 sourceHas(button, ".accessibilityAction { overlayController.pressControl(id) }"),
                 sourceHas(button, "active ? [.isButton, .isSelected] : .isButton")], [true, true, true],
                "悬浮歌词控制条(契约): 每颗键报得出名字、是按钮、按得动")
    expectEqual(sourceHas(sourceBody("private var controlsSlot: some View", in: overlay), ".accessibilityHidden(previewLine != nil)"), true,
                "悬浮歌词控制条(契约): 设置页预览里那排按不动,不给读屏")
    let slot = sourceBody("private var controlsSlot: some View", in: overlay)
    expectEqual([sourceHas(slot, ".opacity(unlockPillVisible ? 1 : 0)\n.accessibilityHidden(!overlayController.showHoverControls)"),
                 sourceHas(slot, ".opacity(controlsVisible ? 1 : 0)\n.accessibilityHidden(!overlayController.showHoverControls)")], [true, true],
                "悬浮歌词控制条(契约): 没悬停时透明,读屏照样够得着")
    expectEqual(["SettingsGlassTabPicker<T: Hashable>: View {", "SettingsPillSegmentedControl<T: Hashable>: View {"].map {
        sourceHas(sourceBody("struct " + $0, in: design), ".namedGroupForAccessibility()")
    }, [true, true], "几选一(契约): 在带标题的行里合成一组,组名是行标题")

    // MARK: 菜单栏面板的格子和进度条(05 章决策 237)
    let menuPanel = app("MenuBar/MenuBarPanel.swift")
    expectEqual(sourceHas(sourceBody("private struct KnobTile: View {", in: menuPanel), "on ? [.isButton, .isSelected] : .isButton"), true,
                "面板格子(契约): 开着的格子报已选中")
    expectEqual([sourceHas(menuPanel, "PlaybackProgressAccessibility(durationMs: durationMs, seekable: seekable) { currentMs }"),
                 sourceHas(app("UI/NotchScrubber.swift"), "PlaybackProgressAccessibility(durationMs: durationMs, seekable: seekable) { positionMs(Date()) }"),
                 sourceHas(controls, "override func hitTest(_ point: NSPoint) -> NSView? { nil }"),
                 sourceHas(controls, "guard seekable, durationMs > 0 else { return false }")], [true, true, true, true],
                "进度条(契约): 面板和灵动岛都给读屏位置和增减,不挡拖动,不能拖的播放器不跳")

    // MARK: 设置行的控件名字(14 章决策 401)
    let name = app("Settings/SettingsControlName.swift")
    expectEqual(sourceHas(name, "Toggle(\"\", isOn: isOn).namedForAccessibility(name)"), true, "控件名字(契约): SettingsSwitch 取所在那一行的标题")
    expectEqual([sourceHas(sourceBody("struct SettingsRow<", in: design), ".settingsControlName(title)"),
                 sourceHas(sourceBody("struct SettingsSubRow<", in: design), ".settingsControlName(title)"),
                 sourceHas(sourceBody("struct SteppedSlider: View {", in: design), ".namedForAccessibility(name)"),
                 sourceHas(design, ".environment(\\.settingsControlName, nil)")], [true, true, true, true],
                "控件名字(契约): 行把标题给里面的控件,滑杆取它,浮层里不沿用外面那一行的")
    expectEqual(sourceHas(sourceBody("struct SettingsGlassActionMenu: View {", in: design), ".namedForAccessibility(title ?? help)"), true,
                "控件名字(契约): 只画图标的玻璃菜单按钮,名字取悬停提示那一句")
    expectEqual(sourceHas(sourceBody("private func footerItem<", in: menuPanel), ".namedForAccessibility(compact ? title : nil)"), true,
                "控件名字(契约): 面板底栏只画图标时按钮仍报名字")
    expectEqual(sourceHas(app("UI/LyricShareWindow.swift"), ".accessibilityLabel(L10n.t(\"预览\"))"), true, "控件名字(契约): 分享歌词的预览图报「预览」")

    // MARK: 共用的装饰图对读屏隐藏(14 章决策 404)
    let accounts = app("AccountLinkingTab.swift")
    let badge = sourceBody("func accountIconBadge(", in: accounts)
    expectEqual([sourceHas(sourceBody("struct LyrimuseAppIconImage: View {", in: app("Settings/AppIconResolver.swift")), ".accessibilityHidden(true)"),
                 sourceHas(sourceBody("struct LyrimuseFestivalAppIcon: View {", in: app("Settings/FestivalDockIconController.swift")), ".accessibilityHidden(true)"),
                 sourceHas(sourceBody("func lastfmBadge(", in: accounts), ".accessibilityHidden(true)"),
                 sourceCount(badge, ".accessibilityHidden(true)") == 2,
                 sourceHas(sourceBody("private struct IconBadge: View {", in: app("SettingsView.swift")), ".accessibilityHidden(true)"),
                 sourceHas(sourceBody("struct CachedImage<", in: app("UI/CachedImage.swift")), ".accessibilityHidden(true)")],
                [true, true, true, true, true, true],
                "装饰图(契约): App 图标、平台徽标、彩色方块图标、封面和头像不单独念")
    expectEqual([sourceHas(sourceBody("private func footerIcon(", in: menuPanel), "Image(systemName: item.panelSymbol).font(.system(size: 10.5)).accessibilityHidden(true)"),
                 sourceHas(app("OnboardingView.swift"), ".frame(width: 20) .accessibilityHidden(true) VStack(alignment: .leading, spacing: 1) { Text(liveHeadline(state))")],
                [true, true], "装饰图(契约): 面板编辑页底栏那几项、引导收尾页歌词状态的图标不单独念")
}
