import AppKit

/// 从 `call`(写到左括号为止)起、参数括号配对之后紧跟着的那个尾随闭包;每次调用一条,没有尾随闭包的不出现。
private func trailingClosures(of call: String, in text: String) -> [String] {
    var out: [String] = []
    var rest = text[...]
    while let hit = rest.range(of: call) {
        var depth = 1
        var i = hit.upperBound
        while i < rest.endIndex, depth > 0 {
            if rest[i] == "(" { depth += 1 } else if rest[i] == ")" { depth -= 1 }
            i = rest.index(after: i)
        }
        let after = rest[i...].drop { $0.isWhitespace }
        if after.first == "{" { out.append(String(rest[hit.lowerBound ..< i]) + sourceBody("{", in: after)) }
        rest = rest[hit.upperBound...]
    }
    return out
}

/// 设置页两列小格里的分段控件:分段按文字定宽、压不扁,最窄时长语言的档名会把它顶出格子。见 14 章决策 376。
func runSettingsCellSegmentContracts() {
    let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let appDir = packageDir.appendingPathComponent("Sources/lyrimuse")
    func app(_ name: String) -> String { (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? "" }

    let design = app("Settings/SettingsDesignSystem.swift")
    expectEqual(sourceHas(sourceBody("struct SettingsCellTabPicker<T: Hashable>: View {", in: design), """
                ViewThatFits(in: .horizontal) {
                    SettingsGlassTabPicker(selection: $selection, options: options, label: label, compact: true)
                    SettingsGlassMenuPicker(selection: $selection, options: options, label: label, compact: true)
                }
                """), true, "小格里的几选一: 分段放得下用分段,放不下退成下拉")
    expectEqual(sourceHas(strippingCommentLines(sourceBody("struct SettingsCellTabPicker<T: Hashable>: View {", in: design)), "} .layoutPriority(1)"), true,
                "小格里的几选一: 先于 Spacer 分宽,不然换到第二行时只分得到一半,放得下的分段也变成下拉")

    // 小格里直接摆的分段控件只许是下面这几处,别的一律用 SettingsCellTabPicker;加进名单之前先按各语言算过宽度。
    let segments = ["SettingsGlassTabPicker(", "SettingsPillSegmentedControl(", "AlignmentSegmentedControl(", "PlacementSegmentedControl(", "TouchBarSidePicker("]
    var found: [String] = []
    var adaptive = 0
    for rel in (FileManager.default.enumerator(atPath: appDir.path)?.allObjects as? [String] ?? []).sorted()
    where rel.hasSuffix(".swift") && rel != "Settings/SettingsDesignSystem.swift" {
        let text = app(rel)
        for cell in ["SettingsControlCell(", "SettingsToggleTile("] where sourceBytes(text, contain: cell) {
            for closure in trailingClosures(of: cell, in: strippingCommentLines(text)) {
                adaptive += sourceCount(closure, "SettingsCellTabPicker(")
                let title = closure.components(separatedBy: "title: L10n.t(\"").dropFirst().first.map { String($0.prefix { $0 != "\"" }) } ?? "?"
                found += segments.filter { closure.contains($0) }.map { "\(rel) \(title) \($0.dropLast())" }
            }
        }
    }
    expectEqual(found, ["AccountLinkingTab.swift 数据来源 SettingsGlassTabPicker",
                        "UI/OverlayStyleSettingsRows.swift 长句处理 SettingsPillSegmentedControl",
                        "UI/TouchBarSettingsRows.swift 显示封面 TouchBarSidePicker",
                        "UI/TouchBarSettingsRows.swift 显示播放控制 TouchBarSidePicker"],
                "小格里的分段: 只有这几处直接摆定宽分段,新加的用 SettingsCellTabPicker(放不下退成下拉)")
    expectEqual(adaptive >= 1, true, "小格里的分段: 扫描认得出 SettingsCellTabPicker(悬浮歌词「描边粗细」)")
    expectEqual(sourceHas(app("AccountLinkingTab.swift"),
                          "SettingsTileGrid(title: L10n.t(\"所有报告共用\"), columns: 1) { SettingsControlCell(icon: \"cylinder.split.1x2\", title: L10n.t(\"数据来源\"))"), true,
                "小格里的分段: 「数据来源」单独占一整行,不受半宽限制")

    // 最窄的卡片列 499:小格 = (499 − 两侧各 10 − 间距 6) / 2 = 236.5,去掉左右内边距各 10 剩 216.5;开关小块再让出开关(量出来 38)和间距 6。
    let cellWidth = (499.0 - 20 - 6) / 2 - 20
    let accessoryWidth = cellWidth - 38 - 6
    let data = (try? Data(contentsOf: packageDir.appendingPathComponent("Localization/Localizable.xcstrings"))) ?? Data()
    let catalog = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
    func labels(_ signature: String, _ file: String, inside outer: String? = nil) -> [String] {
        let text = app(file)
        return sourceBody(signature, in: outer.map { sourceBody($0, in: text) } ?? text)
            .components(separatedBy: "L10n.t(\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
    }
    func translations(_ key: String) -> [String: String] {
        var out = ["zh-Hans": key]
        for (lang, unit) in (catalog[key] as? [String: Any])?["localizations"] as? [String: [String: Any]] ?? [:] {
            out[lang] = (unit["stringUnit"] as? [String: Any])?["value"] as? String
        }
        return out
    }
    func textWidth(_ text: String, _ weight: NSFont.Weight) -> Double {
        Double((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight)]).width)
    }
    /// 超宽的「语言 宽度」。`item`:一档连内边距多宽;`edge`:整排两头的内边距合计。
    func tooWide(_ keys: [String], limit: Double, edge: Double, item: (String) -> Double) -> [String] {
        let tables = keys.map(translations)
        return (tables.first?.keys.sorted() ?? []).compactMap { lang in
            let width = tables.reduce(edge + 2 * Double(keys.count - 1)) { $0 + item($1[lang] ?? "") }
            return width > limit ? "\(lang) \(Int(width.rounded(.up)))" : nil
        }
    }
    let overflowLabels = labels("static func text(for value: OverlayLineOverflow) -> String", "UI/OverlayStyleSettingsRows.swift")
    let sideLabels = labels("var displayName: String", "TouchBar/TouchBarLyricsCell.swift", inside: "extension TouchBarSide {")
    expectEqual([overflowLabels, sideLabels], [["换行", "滚动"], ["左", "右"]], "小格里的分段: 从源码里取到了档名")
    expectEqual((overflowLabels + sideLabels).map { translations($0).count >= 16 }, [true, true, true, true], "小格里的分段: 档名读到了各语言译文")
    expectEqual(tooWide(overflowLabels, limit: cellWidth, edge: 4) { max(40, textWidth($0, .semibold)) + 12 }, [],
                "小格里的分段: 「长句处理」两档在各界面语言、卡片列 499pt 下都放得进半宽小格;超了就缩短译文")
    expectEqual(tooWide(sideLabels, limit: accessoryWidth, edge: 6) { textWidth($0, .medium) + 22 }, [],
                "小格里的分段: 触控栏「左 / 右」在各界面语言、卡片列 499pt 下都放得进开关小块;超了就缩短译文")
}
