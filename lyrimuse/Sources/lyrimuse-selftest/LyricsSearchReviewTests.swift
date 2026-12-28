import AppKit
import Foundation
import LyrimuseCore

// 「搜索歌词…」小窗:逐句时间差和小结、候选行数、来源配色、空状态的提示和按钮、「采用」的说法。

private typealias C = LyricsCandidateComparison
private typealias T = LyricsSourceTint

@MainActor
func runLyricsSearchReviewTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let sheet = source("lyrimuse/LyricsManager/LyricsSearchSheet.swift")

    // MARK: 整体差一个固定时间(11 章决策 211)
    do {
        let words = ["第一句歌词", "第二行句子", "第三段唱腔", "第四处转折", "第五回重唱", "第六声收尾", "第七次回头", "第八盏路灯"]
        let base = words.enumerated().map { C.Line(timeMs: 1000 + $0.offset * 4000, text: $0.element) }
        func deltas(_ shift: Int, _ extra: [Int: Int] = [:]) -> (marks: [Int?], digest: C.RowDigest) {
            let candidate = base.enumerated().map { i, l in C.Line(timeMs: l.timeMs! + shift + (extra[i] ?? 0), text: l.text) }
            let pairs = C.align(candidate: candidate, current: base)
            let digest = C.rowDigest(pairs, candidate: candidate, current: base)
            return (C.lineDeltas(pairs, candidate: candidate, current: base, overallShiftMs: digest.overallShiftMs), digest)
        }
        expectEqual(deltas(600).marks, [nil, nil, nil, nil, nil, nil, nil, nil], "逐句时间差: 只差一个固定时间,一句都不标")
        let two = deltas(600, [1: 1500, 4: -900])
        expectEqual(two.marks, [nil, 2100, nil, nil, -300, nil, nil, nil], "逐句时间差: 只标扣掉整体差后仍对不上的那几句,值是实际差多少")
        expectEqual(two.marks.compactMap { $0 }.count, two.digest.residualRetimed, "逐句时间差: 标的句数等于小结里的处数")
        expectEqual(deltas(0, [2: 800]).marks, [nil, nil, 800, nil, nil, nil, nil, nil], "逐句时间差: 没有整体差时照旧标")
        expectEqual(sourceHas(sheet, "kind: pair.kind, continuation: pair.continuation, deltaMs: delta,")
                    && sourceHas(sheet, "pairs: comparison.pairs, deltas: comparison.lineDeltas)"), true, "逐句时间差(契约): 预览逐句那一列用扣过整体差的")
        expectEqual(sourceCount(sheet, "if d.overallShiftMs == nil, d.residualRetimed > 0 {"), 2,
                    "时间差小结(契约): 有整体差时不把个别句子拼进列表里并列")
        expectEqual(sourceHas(sheet, "guard d.overallShiftMs != nil, d.residualRetimed > 0 else { return text }")
                    && sourceCount(sheet, "withResidual(") == 6, true, "时间差小结(契约): 个别句子接在后面说「另有 N 处」")
    }

    // MARK: 搜索小窗的几处
    do {
        expectEqual(LyricsPreviewText.lineCount("[00:01.00]一\n\n[00:02.00]二\r\n   \r\n[00:03.00]三\r四\n"), 4, "候选行数: 空行、只有空格的行不算")
        expectEqual([LyricsPreviewText.lineCount(""), LyricsPreviewText.lineCount("\n \n")], [0, 0], "候选行数: 没有字就是 0")
        expectEqual(source("lyrimuse/LyricsManager/LyricsSearchService.swift")
            .contains("static func countLines(of lyrics: String) -> Int { LyricsPreviewText.lineCount(lyrics) }"), true, "候选行数(契约): 列表上的行数走它")

        checkSourceTints(source)

        expectEqual(sourceHas(sheet, """
                    Text(L10n.t("可重新搜索，或从本地文件导入歌词"))
                    } actions: {
                    HStack {
                    Button(L10n.t("重新搜索")) { Task { await load() } }
                    Button(L10n.t("导入文件…")) { chooseImportFiles() }
                    """), true, "都没找到(契约): 给一句提示和两颗按钮")
        expectEqual(sheet.contains("Text(L10n.t(\"可能是网络问题，并不代表这首歌曲无歌词\"))") && !sheet.contains("所有已启用的歌词源请求均失败"), true,
                    "断网说明(契约): 只留一句")
    }

    // MARK: 「采用」两颗按钮同一个动词
    do {
        expectEqual(sheet.contains("return c.isPlainTextOnly ? L10n.t(\"采用为静态文本\") : L10n.t(\"采用此候选\")"), true, "采用按钮(契约): 两种说法")
        let verbs = ["zh-hans": "采用", "zh-hant": "採用", "en": "Use ", "ja": "使用", "ko": "사용", "es": "Usar ", "fr": "Utiliser ", "de": " verwenden",
                     "it": "Usa ", "pt-br": "Usar ", "vi": "Dùng ", "ru": "Использовать ", "uk": "Використати ", "th": "ใช้", "tr": " Kullan", "hi": "इस्तेमाल करें"]
        func table(_ language: String) -> [String: String] {
            NSDictionary(contentsOf: sources.appendingPathComponent("lyrimuse/Resources/\(language).lproj/Localizable.strings")) as? [String: String] ?? [:]
        }
        for (language, verb) in verbs.sorted(by: { $0.key < $1.key }) {
            let t = table(language)
            expectEqual(["采用此候选", "采用为静态文本"].map { t[$0]?.contains(verb) ?? false }, [true, true], "采用按钮: \(language) 两颗同一个动词")
        }
        let shipped = (try? FileManager.default.contentsOfDirectory(atPath: sources.appendingPathComponent("lyrimuse/Resources").path)) ?? []
        expectEqual(Set(shipped.filter { $0.hasSuffix(".lproj") }.map { $0.dropLast(6).lowercased() }), Set(verbs.keys), "采用按钮: 每种界面语言都查到")
    }
}

/// 来源名配色:每个来源在深浅外观的窗口底和选中行灰底上都够对比度。读的是真正拿去画的那个颜色。
@MainActor
private func checkSourceTints(_ source: (String) -> String) {
    func shown(_ color: NSColor, dark: Bool) -> T.RGB? {
        var out: T.RGB?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB).map { T.RGB(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent) }
        }
        return out
    }
    for dark in [true, false] {
        let tag = dark ? "深色" : "浅色"
        // 门槛写死一份:规则那边改松了这里会红。灰底读系统当下给的,跟规则里写的差不超过一级灰。
        let floors: [(level: Double, minimum: Double)] = dark ? [(30 / 255, 4), (70 / 255, 3)] : [(1, 4), (220 / 255, 3)]
        let row = shown(.unemphasizedSelectedContentBackgroundColor, dark: dark)
        expectEqual(row.map { abs($0.red - floors[1].level) <= 1.0 / 255 + 0.0001 }, true, "来源配色: \(tag)选中行的灰底还是规则里那一级")
        let dim = T.bases.keys.sorted().filter { name in
            guard let color = T.color(name).flatMap({ shown($0, dark: dark) }) else { return true }
            return !floors.allSatisfy { T.contrast(color, onGray: $0.level) >= $0.minimum }
        }
        expectEqual(dim, [], "来源配色: \(tag)下每个来源在窗口底上够 4:1、在选中行上够 3:1")
    }
    let bright = T.RGB(red: 0.9, green: 0.9, blue: 0.9)
    expectEqual([T.legible(bright, dark: true) == bright, T.legible(bright, dark: false) == bright], [true, false],
                "来源配色: 本来就够的不动,不够的才调")

    // 新加的来源漏了配色会落到中性灰。
    let features = source("lyrimuse/Settings/FeatureSettingsStore.swift")
    let names = features.components(separatedBy: "\n").drop { !$0.hasPrefix("public enum LyricsSource: String") }
        .first { $0.hasPrefix("    case ") }
        .map { $0.dropFirst(9).components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
    expectEqual(names.count >= 18, true, "来源配色: 读到 LyricsSource 的 case(守卫自身没跑空)")
    expectEqual(names.filter { T.bases[$0] == nil }, [], "来源配色: 每个歌词源都有底色")
    let view = source("lyrimuse/LyricsManager/LyricsManagerView.swift")
    expectEqual(sourceHas(view, "func sourceColor(_ source: String) -> Color { sourceColors[source] ?? .secondary }")
                && sourceHas(view, "out[source] = LyricsSourceTint.color(source).map { Color(nsColor: $0) }"), true,
                "来源配色(契约): 界面上的来源色都从那份规则取")
}
