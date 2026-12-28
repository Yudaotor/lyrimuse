import AppKit
import Foundation

/// 10-22 当日新功能审计(VOX 认文件、分享歌词)的源码契约。VOX 那几条挂在 vox 组末尾,分享那几条挂在 lyrics-window 组末尾。
func runVoxFileCacheContracts() {
    let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/VoxPlayerInfo.swift"), encoding: .utf8)) ?? ""
    let body = sourceBody("static func systemFile(title: String, pid: pid_t, now: Date)", in: src)
    expectEqual(sourceHas(body, "let key = \"\\(pid)|\\(title)\""), true,
                "VOX 认文件: 缓存按 VOX 进程和歌名记,不只按歌名")
    expectEqual(sourceHas(body, "let stillOpen = hit.found.map { audioPaths.contains($0.path) } ?? false")
                && sourceHas(body, "if (hit.exact && stillOpen) ||"), true,
                "VOX 认文件: 命中时核对文件还开着,只有按歌名对上的才一直用")
}

/// 日文读音假名档审计的 App 侧源码契约,挂在 romanization 组末尾。
func runKanaReadingContracts() {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    func read(_ path: String) -> String {
        (try? String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let links = read("Settings/DebugDeepLinks.swift")
    let restore = sourceBody("private static func restoreSettings(_ saved: Checkpoint)", in: links)
    expectEqual(sourceHas(sourceBody("private static func restore() {", in: links), "restoreSettings(saved)")
                && sourceHas(restore, "s.japaneseReadingStyle = saved.japaneseReading")
                && sourceHas(restore, "LocalPlaybackSource.shared.japaneseReading = saved.japaneseReading"), true,
                "假名档: debug/restore 把读音样式改回记下时的")
    expectEqual(sourceHas(read("LyricsManager/LyricsSearchSheet.swift"),
                          "previewMemo.rows(withStoredKana(c), scripts:"), true,
                "假名档: 搜索候选预览用条目现存的借来标注,跟采纳后一样")
}

func runLyricShareContracts() {
    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse/UI")
    func read(_ name: String) -> String {
        (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
    let share = read("LyricShareWindow.swift")
    expectEqual(sourceHas(share, ".task(id: renderKey) { rendered = (renderKey, render(snapshot)) }")
                && !sourceHas(share, "let image = render(snapshot)\nVStack(spacing: 16) {"), true,
                "分享歌词: 出图按选择和开关缓存,刷新提示文字不重画")
    expectEqual(sourceHas(share, "let copied = NSPasteboard.general.writeObjects([image])")
                && sourceHas(share, "feedback = copied ? L10n.t(\"已拷贝\") : nil"), true,
                "分享歌词: 写进剪贴板了才说「已拷贝」")
    expectEqual(sourceHas(share, ".onChange(of: renderKey) { feedback = nil }"), true, "分享歌词: 换句子、动开关后图变了,「已拷贝」跟着清掉")
    expectEqual(sourceHas(share, ".onAppear { scrollToSelection(proxy) }")
                && sourceHas(share, ".onChange(of: snapshotGeneration) { DispatchQueue.main.async { scrollToSelection(proxy) } }")
                && sourceHas(sourceBody("private func scrollToSelection(", in: share), "if let first = selection.first { proxy.scrollTo(first, anchor: .center) }"),
                true, "分享歌词: 打开时、窗口开着再点一次时,列表都滚到选中的那句")
    expectEqual(sourceCount(share, ".disabled(!actions.canExport)") == 2 && sourceCount(share, ".disabled(!actions.canShare)") == 1
                && sourceCount(share, "ShareLink(") == 1 && !sourceHas(share, "rendered?.key == renderKey {"), true,
                "分享歌词: 三颗按钮一直在原位,点不了的变灰")
    expectEqual(sourceHas(share, "if selection.isEmpty { Text(L10n.t(\"在左侧选择句子后，图片会显示在这里\"))"), true, "分享歌词: 一句没选时灰块里写一句话")
    expectEqual(sourceHas(sourceBody("private func lineRow(", in: share), ".accessibilityAddTraits(on ? .isSelected : [])"), true,
                "分享歌词: 每一行有已选中状态")
    // 窗口最窄 760:右栏扣掉列表 300、分隔线 1、左右边距 40,三颗按钮要排得下。
    let catalog = (try? Data(contentsOf: ui.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Localization/Localizable.xcstrings")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["strings"] as? [String: Any] ?? [:]
    let buttons = ["拷贝图片", "保存图片…", "分享…"].map { (catalog[$0] as? [String: Any])?["localizations"] as? [String: Any] ?? [:] }
    let widths = buttons[0].keys.sorted().map { language -> (String, CGFloat) in
        let titles = buttons.map { (($0[language] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? "" }
        return (language, titles.map { ceil(NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 13)]).size().width) + 28 }.reduce(20, +))
    }
    expectEqual(widths.count >= 15, true, "分享歌词: 读到了各语言的按钮文案(守卫自身没跑空)")
    expectEqual(widths.filter { $0.1 > 419 }.map { "\($0.0) \(Int($0.1))" }, [], "分享歌词: 窗口最窄时各语言三颗按钮都排得下、不截断")
    expectEqual(sourceHas(share, "let onHold = playback.isRadioTalkBreak || playback.isCurrentTrackAdBreak"), true,
                "分享歌词: 口白、广告期间不取上一首的歌词")
    expectEqual(sourceHas(read("LyricsWindowView.swift"), "if !playback.allLines.isEmpty, !lyricsOnHold {\nMoreMenuRow(title: L10n.t(\"分享歌词…\")) {"), true,
                "分享歌词: 菜单项在口白、广告期间不出现")
}
