import AppKit
import Foundation
import LyrimuseCore

// 「搜索歌词…」小窗:逐句时间差和小结、候选行数、来源配色、空状态的提示和按钮、「采用」的说法。

private typealias C = LyricsCandidateComparison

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

        func luminance(_ c: LyricsSourceTint.HSB) -> Double {
            let rgb = NSColor(colorSpace: .sRGB, hue: c.hue, saturation: c.saturation, brightness: c.brightness, alpha: 1)
            return CoverAccentMath.relativeLuminance(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent)
        }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        // 深色窗口底 #1E1E1E、浅色 #FFFFFF。
        let dark = CoverAccentMath.relativeLuminance(r: 30 / 255, g: 30 / 255, b: 30 / 255)
        expectEqual(contrast(luminance(LyricsSourceTint.megalobiz(dark: true)), dark) >= 4, true, "Megalobiz 配色: 深色底上对比够 4:1")
        expectEqual(contrast(luminance(LyricsSourceTint.megalobiz(dark: false)), 1) >= 4, true, "Megalobiz 配色: 浅色底上对比够 4:1")
        expectEqual(source("lyrimuse/LyricsManager/LyricsManagerView.swift")
            .contains("LyricsSourceTint.megalobiz(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)"), true, "Megalobiz 配色(契约): 跟外观换")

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
