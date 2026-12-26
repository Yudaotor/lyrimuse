import Foundation
import LyrimuseCore
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 设置页几处排法的判定:分段名后面的小点、「权限与服务」分到哪一处、翻译来源开着 / 没开的两截、
/// 「歌词窗口」预览没放歌时的示例歌。
func runSettingsLayoutTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func src(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }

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
        let settings = src("lyrimuse/SettingsView.swift")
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
}
