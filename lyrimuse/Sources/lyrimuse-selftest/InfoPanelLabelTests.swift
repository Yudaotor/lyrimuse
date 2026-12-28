import AppKit
import Foundation
import LyrimuseCore

/// 「显示简介」面板标签列的宽(`InfoPanelLabelColumn`):16 种语言真要显示的标签逐个量,加歌词窗口、网页歌词两处接线。
@MainActor
func runInfoPanelLabelTests() {
    expectEqual([InfoPanelLabelColumn.width(labels: []), InfoPanelLabelColumn.width(labels: ["歌名", "歌手"])], [52, 52], "简介列宽: 标签都短时是 52,不再收窄")
    let long = "Reproductor"
    expectEqual(InfoPanelLabelColumn.width(labels: ["Título", long]), ceil(InfoPanelLabelColumn.naturalWidth(long)) + 1, "简介列宽: 跟着最长的那个标签")
    expectEqual(InfoPanelLabelColumn.width(labels: [long, String(repeating: "W", count: 40)]), InfoPanelLabelColumn.maxWidth, "简介列宽: 再长也不超过上限")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let catalog = (try? Data(contentsOf: root.appendingPathComponent("Localization/Localizable.xcstrings")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["strings"] as? [String: Any] ?? [:]
    func text(_ key: String, _ language: String) -> String? {
        let entry = (catalog[key] as? [String: Any])?["localizations"] as? [String: Any]
        return ((entry?[language] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }
    let always = ["歌名", "歌手", "专辑", "时长", "播放器", "歌词", "来源", "提交者", "网页"]
    let listening = ["累计", "首次收听", "上次收听"]
    let languages = ((catalog["歌名"] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]).keys.filter { $0 != "zh-Hans" }.sorted()
    expectEqual(languages.count >= 15, true, "简介列宽: 读到了各语言的标签(守卫自身没跑空)")
    var broken: [String] = []
    for language in ["zh-Hans"] + languages {
        for keys in [always, always + listening] {
            let labels = keys.compactMap { language == "zh-Hans" ? $0 : text($0, language) }
            if labels.count != keys.count { broken.append("\(language) 缺标签") }
            let width = InfoPanelLabelColumn.width(labels: labels)
            for label in labels where InfoPanelLabelColumn.naturalWidth(label) > width {
                // 放不下的只许在词间折成两行:折行的一定是超过上限的,且每个词单独放得下。
                let words = label.split(separator: " ").map(String.init)
                if width < InfoPanelLabelColumn.maxWidth || words.count < 2 || words.contains(where: { InfoPanelLabelColumn.naturalWidth($0) > width }) {
                    broken.append("\(language)「\(label)」\(Int(InfoPanelLabelColumn.naturalWidth(label))) > \(Int(width))")
                }
            }
        }
    }
    expectEqual(broken, [], "简介列宽: 各语言的标签都不压住值、不从词中间断开")
    // 面板最宽 360、左右各 12。
    expectEqual(360 - 24 - InfoPanelLabelColumn.spacing - InfoPanelLabelColumn.maxWidth >= 200, true, "简介列宽: 标签列到上限时值那一列至少还有 200")

    func code(_ path: String) -> String {
        strippingCommentLines((try? String(contentsOf: root.appendingPathComponent("Sources/lyrimuse/" + path), encoding: .utf8)) ?? "")
    }
    let window = code("UI/LyricsWindowView.swift")
    let rows = sourceBody("private struct InfoPanelRows: View {", in: window)
    expectEqual(sourceHas(rows, "let rows = items + listeningItems let labelWidth = InfoPanelLabelColumn.width(labels: rows.map(\\.label))")
                && sourceHas(rows, "ForEach(rows) { InfoPanelRow(item: $0, labelWidth: labelWidth, onArtwork: onArtwork) }"), true,
                "简介列宽(契约): 歌词窗口按整块面板的标签定宽,收听档案三行算在里面")
    expectEqual(sourceHas(sourceBody("private struct InfoPanelRow: View {", in: window), ".frame(width: labelWidth, alignment: .leading)"), true,
                "简介列宽(契约): 歌词窗口的标签用定好的列宽")
    let web = sourceBody("private func layoutInfoPanel(", in: code("WebLyrics/WebLyricsChrome.swift"))
    expectEqual(sourceHas(web, "let labelWidth = InfoPanelLabelColumn.width(labels: s.infoRows.map(\\.label))")
                && sourceHas(web, "let valueLeft = labelWidth + InfoPanelLabelColumn.spacing")
                && sourceHas(web, "let valueWidth = width - 24 - valueLeft")
                && sourceHas(web, "item(entry.value, CGPoint(x: 12 + valueLeft, y: top))")
                && sourceHas(web, "CGRect(x: panel.frame.minX + 12 + valueLeft, y:"), true,
                "简介列宽(契约): 网页歌词同一条规则,值和链接的点击区都从标签列后面起")
}
