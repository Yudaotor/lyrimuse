import Foundation
import CoreGraphics
import LyrimuseCore

// 灵动岛展开卡顶行音浪点开的声音面板(05 章决策 198):能不能开、收回条件、点设备切不切、面板摆位、自绘滑杆的取值、
// 深链命令;源码契约钉住深链与真实点击同一入口、面板开着时卡片不收起、收回条件接线。

private typealias F = NotchCardPanelFollow
private typealias P = NotchSoundPanel

func runNotchSoundPanelTests() {

    // ---- 开关条件 ----
    do {
        expectEqual([P.allowed(visible: true, surfaceVisible: true, hasTrack: true, showsEqualizer: true, quickEditing: false),
                     P.allowed(visible: false, surfaceVisible: true, hasTrack: true, showsEqualizer: true, quickEditing: false),
                     P.allowed(visible: true, surfaceVisible: false, hasTrack: true, showsEqualizer: true, quickEditing: false),
                     P.allowed(visible: true, surfaceVisible: true, hasTrack: false, showsEqualizer: true, quickEditing: false),
                     P.allowed(visible: true, surfaceVisible: true, hasTrack: true, showsEqualizer: false, quickEditing: false),
                     P.allowed(visible: true, surfaceVisible: true, hasTrack: true, showsEqualizer: true, quickEditing: true)],
                    [true, false, false, false, false, false],
                    "开关: 灵动岛关了 / 看不见、没有曲目、关了音浪、在就地编辑时都不许开")
        expectEqual([P.waveClickable(expanded: true, quickEditing: false), P.waveClickable(expanded: false, quickEditing: false),
                     P.waveClickable(expanded: true, quickEditing: true)], [true, false, false],
                    "开关: 只有展开着、没在编辑时音浪接点击(收起态 / 稳态那份不接)")
    }

    // ---- 收回条件 ----
    do {
        expectEqual(P.leaveCloseSeconds, 1.5, "收回: 指针离开 1.5 秒,同就地编辑")
        expectEqual([P.shouldCountDownLeave(open: true, cardHovered: false, panelHovered: false),
                     P.shouldCountDownLeave(open: true, cardHovered: true, panelHovered: false),
                     P.shouldCountDownLeave(open: true, cardHovered: false, panelHovered: true),
                     P.shouldCountDownLeave(open: false, cardHovered: false, panelHovered: false)],
                    [true, false, false, false], "收回: 指针在卡片上或面板上都不倒数,关着不倒数")
        expectEqual([P.pointerDown(open: true, onWave: false, inWindow: true), P.pointerDown(open: true, onWave: true, inWindow: true),
                     P.pointerDown(open: false, onWave: false, inWindow: true), P.pointerDown(open: false, onWave: true, inWindow: true)],
                    [.close, .pass, .pass, .pass], "收回: 开着时按在卡片别处收回并吞掉,按在音浪上交给音浪自己;关着一律放行")
        expectEqual(P.pointerDown(open: true, onWave: false, inWindow: false), .pass,
                    "收回: 落在窗口外的按下(合成事件先派的那一次)不算按在卡片别处")
    }

    // ---- 点设备 ----
    do {
        expectEqual([P.shouldSelect(42, current: 7), P.shouldSelect(7, current: 7), P.shouldSelect(7, current: nil)],
                    [true, false, true], "点设备: 点的是当前那台不切,其余都切(读不到当前那台也切)")
        let ids: [UInt32] = [73, 91, 120]
        expectEqual([P.device(at: 0, in: ids), P.device(at: 2, in: ids), P.device(at: 3, in: ids), P.device(at: -1, in: ids),
                     P.device(at: 0, in: [])], [73, 120, nil, nil, nil], "点设备: 序号按列表顺序从 0 数,越界不认")
    }

    // ---- 面板摆位 ----
    do {
        // 卡片中线 800,可用区 0～1600;面板宽 260。
        let right = P.originX(waveMinX: 1000, waveMaxX: 1028, cardMidX: 800, visibleMinX: 0, visibleMaxX: 1600)
        expectEqual(right + P.width, 1028 + P.outerInset, "摆位: 音浪贴右耳时面板右沿对着音浪右沿再往外一点")
        let left = P.originX(waveMinX: 560, waveMaxX: 588, cardMidX: 800, visibleMinX: 0, visibleMaxX: 1600)
        expectEqual(left, 560 - P.outerInset, "摆位: 音浪贴左耳时面板左沿对着音浪左沿再往外一点")
        expectEqual(P.originX(waveMinX: 1580, waveMaxX: 1598, cardMidX: 1400, visibleMinX: 0, visibleMaxX: 1600) + P.width,
                    1600 - P.screenMargin, "摆位: 右边出屏时夹回可用区")
        expectEqual(P.originX(waveMinX: 2, waveMaxX: 30, cardMidX: 200, visibleMinX: 0, visibleMaxX: 1600), P.screenMargin,
                    "摆位: 左边出屏时夹回可用区")
        expectEqual(P.originX(waveMinX: 1000, waveMaxX: 1028, cardMidX: 800, visibleMinX: 1440, visibleMaxX: 2000), 1440 + P.screenMargin,
                    "摆位: 可用区在别的屏(副屏坐标)时同样夹进去")
        expectEqual(P.originX(waveMinX: 100, waveMaxX: 128, cardMidX: 120, visibleMinX: 0, visibleMaxX: 200), P.screenMargin,
                    "摆位: 屏比面板还窄时贴左边")
    }

    // ---- 自绘滑杆取值 ----
    do {
        expectEqual([P.fraction(at: 6, width: 112, knob: 12), P.fraction(at: 106, width: 112, knob: 12), P.fraction(at: 56, width: 112, knob: 12)],
                    [0, 1, 0.5], "滑杆: 两头各让半个滑块,中点是一半")
        expectEqual([P.fraction(at: -40, width: 112, knob: 12), P.fraction(at: 400, width: 112, knob: 12)], [0, 1],
                    "滑杆: 拖出两头夹在 0～1")
        expectEqual(P.fraction(at: 5, width: 10, knob: 12), 0, "滑杆: 没有可走的行程时是 0")
    }

    // ---- 深链命令 ----
    do {
        func command(_ query: [String: String]) -> P.Command? { P.Command(query: { query[$0] }) }
        expectEqual([command(["open": "1"]), command(["close": "1"]), command(["select": "2"])], [.open, .close, .select(2)],
                    "深链: open / close / select 各认一个")
        expectEqual([command([:]), command(["open": "0"]), command(["open": "1", "close": "1"]), command(["select": "-1"]),
                     command(["select": "a"]), command(["close": "maybe"])].map { $0.map { "\($0)" } }, [String?](repeating: nil, count: 6),
                    "深链: 空、open=0、一次两个、负序号、不是数、认不出的布尔都不认")
        for value in [P.Command.open, .close, .select(5)] {
            let items = Dictionary(uniqueKeysWithValues: value.queryItems.map { ($0.name, $0.value ?? "") })
            expectEqual(command(items), value, "深链: \(value) 往返")
        }
    }

    // ---- 卡片下沿变了:挂在下面的面板跟着挪 ----
    do {
        expectEqual([F.topEdge(cardBottom: 700, gap: 4, current: 760), F.topEdge(cardBottom: 760, gap: 4, current: 700),
                     F.topEdge(cardBottom: 704, gap: 4, current: 700), F.topEdge(cardBottom: 704.3, gap: 4, current: 700),
                     F.topEdge(cardBottom: 704.6, gap: 4, current: 700)],
                    [696, 756, nil, nil, 700.6],
                    "跟随: 卡片变高(下沿往下)面板跟着往下、变矮跟着往上,上沿贴下沿下面 gap;差不到半点不重摆")
    }

    // ---- 源码契约 ----
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String { (try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let controller = read("lyrimuse/UI/NotchLyricsWindowController.swift")
    let topRow = read("lyrimuse/UI/NotchLyricsView+TopRow.swift")
    let buttons = read("lyrimuse/UI/NotchButtons.swift")
    let panel = read("lyrimuse/UI/NotchSoundPanelWindow.swift")
    let window = read("lyrimuse/UI/NotchLyricsWindow.swift")
    let debug = read("lyrimuse/Settings/DebugDeepLinks.swift")
    do {
        // 真点击和深链走同一个入口。
        expectEqual(sourceHas(sourceBody("private var equalizerBars: some View", in: topRow), "controller.toggleSoundPanel()"), true,
                    "同一入口: 点音浪调 toggleSoundPanel")
        expectEqual(sourceHas(sourceBody("func toggleSoundPanel()", in: controller), "setSoundPanel(open: !soundPanelOpen, reason: .toggle)"), true,
                    "同一入口: 点音浪走 setSoundPanel")
        let route = sourceBody("case let .notchSoundPanel(command):", in: debug)
        expectEqual(["notch.setSoundPanel(open: true, reason: .debug)", "notch.setSoundPanel(open: false, reason: .debug)",
                     "notch.soundPanelSelect(index: index)"].allSatisfy { sourceHas(route, $0) }, true,
                    "同一入口: 深链开 / 关走 setSoundPanel,选设备走 soundPanelSelect")
        expectEqual(sourceHas(controller, "onSelect: { [weak self] id in self?.soundPanelSelect(id) }")
                    && sourceHas(panel, "{ onSelect(device.id) }")
                    && sourceHas(sourceBody("func soundPanelSelect(index: Int)", in: controller), "soundPanelSelect(id)"), true,
                    "同一入口: 面板里点一台和 select= 都落到 soundPanelSelect(id)")
        let select = sourceBody("func soundPanelSelect(_ id: AudioDeviceID)", in: controller)
        expectEqual(sourceHas(select, "guard soundPanelOpen else { return }")
                    && sourceHas(select, "guard NotchSoundPanel.shouldSelect(id, current: output.defaultID) else { return }")
                    && sourceHas(select, "output.select(id)"), true,
                    "点设备: 面板没开着不切、点当前那台不切,切走 AudioOutputMonitor.select")
        let open = sourceBody("func setSoundPanel(open: Bool, reason: NotchSoundPanel.CloseReason)", in: controller)
        expectEqual(sourceHas(open, "guard !soundPanelOpen, NotchSoundPanel.waveClickable(expanded: isExpanded, quickEditing: quickEditing),")
                    && sourceHas(open, "let wave = (window as? NotchLyricsWindow)?.waveScreenRect else { return }"), true,
                    "开关: 只在展开、没在编辑、画着音浪时开")
        // 音浪那颗键:收起态 / 稳态不接点击,身份不随形态变;音浪本身不接事件,命中区垫着标记。
        expectEqual(sourceHas(topRow, "enabled: NotchSoundPanel.waveClickable(expanded: controller.isExpanded,\nquickEditing: controller.quickEditing),")
                    && sourceHas(sourceBody("private var equalizerBars: some View", in: topRow), ".allowsHitTesting(false)\n"), true,
                    "音浪: 只在展开时接点击,条子本身不接事件")
        let wave = sourceBody("struct NotchWaveButton: View", in: buttons)
        expectEqual(sourceHas(wave, ".allowsHitTesting(enabled)") && sourceHas(wave, ".background(NotchQuickEditMarker(kind: .wave))")
                    && sourceHas(wave, "NotchIconButtonStyle(") && sourceHas(wave, "hovering: enabled && hovering"), true,
                    "音浪: 悬停淡底同其它键,命中区垫音浪标记")
        expectEqual(sourceHas(sourceBody("func waveContains(", in: window), "quickMarkerRects(.wave)"), true, "音浪: 窗口按标记认按在音浪上")
        // 面板开着时卡片不收起。
        expectEqual(sourceHas(sourceBody("private func refreshExpanded()", in: controller), "|| quickEditing || soundPanelOpen"), true,
                    "不收起: 面板开着是展开的一个输入")
        expectEqual(sourceHas(sourceBody("private func reassertCardCursor()", in: controller),
                              "(NotchSoundPanelWindow.shared.frame(ifOwner: window)?.contains(mouse) ?? false)"), true,
                    "不收起: 指针在面板上不算离开卡片")
        // 收回条件接线。
        let handler = sourceBody("private func handlePointerButton(", in: controller)
        expectEqual(sourceHas(handler, "if NotchSoundPanel.pointerDown(open: soundPanelOpen, onWave: panel.waveContains(point),\ninWindow: NSRect(origin: .zero, size: panel.frame.size).contains(point)) == .close {\nsetSoundPanel(open: false, reason: .blankClick)"), true,
                    "收回: 点卡片别处收回")
        expectEqual(sourceHas(sourceBody("private func syncSoundPanelLeave()", in: controller),
                              "NotchSoundPanel.shouldCountDownLeave(open: soundPanelOpen, cardHovered: cardHovered, panelHovered: soundPanelHovered)")
                    && sourceHas(controller, "syncQuickEditLeave()\nsyncSoundPanelLeave()")
                    && sourceHas(controller, "self.setSoundPanel(open: false, reason: .pointerLeft)"), true,
                    "收回: 指针离开卡片和面板后倒数,卡片悬停一变就重判")
        expectEqual(sourceHas(controller, ".map { NotchSoundPanel.allowed(visible: $0.0, surfaceVisible: $0.1, hasTrack: $0.2, showsEqualizer: $0.3, quickEditing: $1) }")
                    && sourceHas(controller, "if !allowed { self?.setSoundPanel(open: false, reason: .unavailable) }"), true,
                    "收回: 音浪没了、进了编辑就收回")
        expectEqual(sourceHas(panel, "MainActor.assumeIsolated { self?.close(reason: .outsideClick) }")
                    && sourceHas(panel, "self?.close(reason: .windowMoved)"), true, "收回: 点外面、灵动岛挪位置收回")
        expectEqual(sourceHas(sourceBody("private func soundPanelClosed(", in: controller), "soundPanelOpen = false")
                    && sourceHas(sourceBody("private func soundPanelClosed(", in: controller), "refreshExpanded()"), true,
                    "收回: 不管谁关的,收尾都放开卡片")
        expectEqual(sourceHas(sourceBody("private static func restore()", in: debug),
                              "NotchLyricsWindowController.shared.setSoundPanel(open: false, reason: .debug)"), true,
                    "收回: debug/restore 收掉面板")
        // 卡片下沿变了,三块挂在卡片下面的面板都跟着挪;换桌面换窗口时挂在旧窗口下面的都收掉。
        let follow = sourceBody("private func followCardBottom()", in: controller)
        expectEqual(["NotchSoundPanelWindow.shared.follow(cardBottom: card.minY, owner: window)",
                     "NotchQuickAddPanel.shared.follow(cardBottom: card.minY, owner: window)",
                     "NotchEditorialPanel.shared.follow(cardBottom: card.minY, owner: window)"].filter { !sourceHas(follow, $0) }, [],
                    "跟随: 控制器在卡片下沿变了时叫声音面板、「+」列表、简介浮框跟上")
        expectEqual(sourceHas(controller, ".sink { [weak self] _ in MainActor.assumeIsolated { self?.followCardBottom() } }"), true,
                    "跟随: 挂在控制器的 objectWillChange 上(卡片高度的各个输入都在它上面发)")
        let quickEdit = read("lyrimuse/UI/NotchQuickEdit.swift")
        let editorial = read("lyrimuse/UI/NotchEditorialPanel.swift")
        expectEqual([sourceHas(sourceBody("func follow(cardBottom: CGFloat, owner: NSWindow?)", in: panel),
                               "let next = NotchCardPanelFollow.topEdge(cardBottom: Double(cardBottom), gap: NotchSoundPanel.gap,\ncurrent: Double(topEdge)) else { return }\ntopEdge = CGFloat(next)\nplace()"),
                     sourceHas(sourceBody("func follow(cardBottom: CGFloat, owner: NSWindow?)", in: quickEdit),
                               "let next = NotchCardPanelFollow.topEdge(cardBottom: Double(cardBottom), gap: Double(Self.gap),\ncurrent: Double(topEdge)) else { return }\ntopEdge = CGFloat(next)\nplace(anchorMidX: nil)"),
                     sourceHas(sourceBody("func follow(cardBottom: CGFloat, owner: NSWindow?)", in: editorial),
                               "topEdge = CGFloat(next)\npanel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: topEdge - panel.frame.height))")],
                    [true, true, true], "跟随: 三块面板按新下沿改上沿再重摆,横向不动")
        let replace = sourceBody("private func replacePanelForActiveSpace(from oldPanel: NotchLyricsWindow)", in: controller)
        expectEqual(["NotchEditorialPanel.shared.close(ifOwner: oldPanel)",
                     "NotchSoundPanelWindow.shared.close(ifOwner: oldPanel, reason: .spaceChanged)",
                     "NotchQuickAddPanel.shared.close(ifOwner: oldPanel)"].filter { !sourceHas(replace, $0) }, [],
                    "收回: 换桌面换窗口前收掉挂在旧窗口下面的面板(换完按新窗口收不掉,卡片会一直撑着)")
        expectEqual([sourceHas(panel, "AppSettings.shared.$notchHideDuringScreenCapture.dropFirst().removeDuplicates()"),
                     sourceHas(quickEdit, "AppSettings.shared.$notchHideDuringScreenCapture.dropFirst().removeDuplicates()")],
                    [true, true], "面板: 开着时改「截屏时隐藏」跟着改,同简介浮框")
        // 弹出方式:卡片下方自绘面板,不用 popover / 菜单(决策 197 踩过)。
        expectEqual(panel.contains("NSPopover") || panel.contains(".popover(") || panel.contains("NSMenu"), false,
                    "面板: 不用 popover / 菜单")
        // 预览里点不开。
        let preview = read("lyrimuse/UI/NotchPreviewChrome.swift")
        expectEqual(sourceHas(preview, "var soundPanelOpen: Bool { false }") && sourceHas(preview, "func toggleSoundPanel() {}"), true,
                    "预览: 编辑台预览恒不开面板、动作空实现")
    }

    // ---- 面板用到的文案各语言齐全 ----
    do {
        let catalogText = (try? String(contentsOf: base.deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings"), encoding: .utf8)) ?? ""
        let strings = ((try? JSONSerialization.jsonObject(with: Data(catalogText.utf8))) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        func languages(_ key: String) -> Set<String> {
            let locs = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            return Set(locs.compactMap { lang, value in
                let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any]
                return ((unit?["value"] as? String) ?? "").isEmpty ? nil : lang
            })
        }
        let reference = languages("空格子").subtracting(["zh-Hans"])
        expectEqual(reference.count >= 15, true, "文案: 参照键至少 15 种语言")
        for key in ["声音", "输出设备", "静音", "取消静音", "当前输出设备不支持调节音量", "播放器音量"] {
            expectEqual(reference.subtracting(languages(key)).sorted(), [], "文案: 「\(key)」各语言齐全")
            expectEqual(sourceHas(panel + buttons, "L10n.t(\"\(key)\")"), true, "文案: 「\(key)」界面在用")
        }
    }
}
