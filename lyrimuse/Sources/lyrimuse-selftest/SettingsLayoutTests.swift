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
}
