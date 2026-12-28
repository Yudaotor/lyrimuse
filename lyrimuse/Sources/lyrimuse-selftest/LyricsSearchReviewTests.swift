import AppKit
import Foundation
import LyrimuseCore

// 「搜索歌词…」小窗:逐句时间差和小结、候选行数、来源配色、空状态的提示和按钮、「采用」的说法。

private typealias C = LyricsCandidateComparison
private typealias T = LyricsSourceTint
private typealias TimedLyrics = (lrc: String, yrc: String)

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

    checkPlaybackTimes(sheet)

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

/// 预览行首、对照的整体差和逐句标注都按播放时换句的时间算(11 章决策 221)。期望值直接从播放引擎取,不照着实现再写一遍。
@MainActor
private func checkPlaybackTimes(_ sheet: String) {
    let words = ["第一句歌词", "第二行句子", "第三段唱腔", "第四处转折", "第五回重唱", "第六声收尾", "第七次回头", "第八盏路灯"]
    func stamp(_ ms: Int) -> String { String(format: "[%02d:%02d.%02d]", ms / 60000, ms / 1000 % 60, ms % 1000 / 10) }
    func start(_ i: Int) -> Int { 10_000 + i * 5000 }
    func lrc(_ shift: Int, offset: Int = 0) -> String {
        (offset == 0 ? "" : "[offset:\(offset)]\n") + words.enumerated().map { stamp(start($0.offset) + shift) + $0.element + "\n" }.joined()
    }
    func yrc(_ shift: Int, only: Int = 8, late: [Int: Int] = [:]) -> String {
        words.enumerated().prefix(only).map { i, text in
            let t = start(i) + shift + (late[i] ?? 0)
            return "[\(t),2000]" + text.enumerated().map { "(\(t + $0.offset * 400),400,0)\($0.element)" }.joined() + "\n"
        }.joined()
    }
    func played(_ l: TimedLyrics) -> [Int] {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: l.lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: l.yrc)
        return engine.allLines(idPrefix: "").map { $0.timeMs - engine.lrcOffsetMs }
    }
    func compared(_ l: TimedLyrics) -> [C.Line] {
        let embedded = LRCParser.parseOffsetMs(l.lrc)
        return C.lines(LyricsPreviewText.rows(lyrics: l.lrc, yrc: l.yrc, translation: ""),
                       embeddedOffsetMs: embedded != 0 ? embedded : LRCParser.parseOffsetMs(l.yrc))
    }
    func check(_ name: String, _ candidate: TimedLyrics, _ current: TimedLyrics, shift: Int?, marks: [Int: Int] = [:]) {
        let a = compared(candidate), b = compared(current)
        expectEqual([a.map(\.timeMs), b.map(\.timeMs)], [played(candidate).map(Optional.some), played(current).map(Optional.some)], "播放时间(\(name)): 行首就是播放换句的时间")
        let real = zip(played(candidate), played(current)).map { $0 - $1 }
        let pairs = C.align(candidate: a, current: b)
        let digest = C.rowDigest(pairs, candidate: a, current: b)
        expectEqual(digest.overallShiftMs, shift, "播放时间(\(name)): 整体差")
        expectEqual(real.sorted()[real.count / 2], shift ?? 0, "播放时间(\(name)): 整体差等于播放引擎换句时间的差")
        let deltas = C.lineDeltas(pairs, candidate: a, current: b, overallShiftMs: digest.overallShiftMs)
        expectEqual(deltas, words.indices.map { marks[$0] }, "播放时间(\(name)): 逐句标注")
        for (i, delta) in deltas.enumerated() where delta != nil { expectEqual(delta, real[i], "播放时间(\(name)): 第 \(i + 1) 句标的就是播放时的差") }
    }
    check("两边都有逐字", (lrc(0), yrc(-600)), (lrc(0), yrc(0)), shift: -600)
    check("只有候选有逐字", (lrc(0), yrc(700)), (lrc(0), ""), shift: 700)
    check("只有当前有逐字", (lrc(0), ""), (lrc(0), yrc(-400)), shift: 400)
    check("都没有逐字", (lrc(900), ""), (lrc(0), ""), shift: 900)
    check("整行错开、逐字对得上", (lrc(500), yrc(0)), (lrc(0), yrc(0)), shift: nil)
    check("个别句子另有差别", (lrc(0), yrc(600, late: [2: 1200])), (lrc(0), yrc(0)), shift: 600, marks: [2: 1800])
    check("逐字行太少退回整行", (lrc(500), yrc(3000, only: 3)), (lrc(0), ""), shift: 500)
    check("自带偏移", (lrc(0, offset: 500), yrc(0)), (lrc(0), yrc(0)), shift: -500)

    expectEqual([sourceCount(sheet, "LyricsPreviewText.rows("), sourceCount(sheet, "LyricsPreviewText.rows(lyrics: c.lyrics, yrc: c.lyricsYRC,"),
                 sourceCount(sheet, "LyricsPreviewText.rows(lyrics: input.lyrics, yrc: input.yrc,")], [4, 3, 1],
                "播放时间(契约): 预览两份、内容相同的签名、候选行的对照都交逐字轨")
    expectEqual(sourceHas(sheet, "String(Self.byteHash(c.lyricsYRC)), String(Self.byteHash(current.lyricsYRC)),"), true,
                "播放时间(契约): 只有逐字轨变了也重新对照")
    expectEqual(sourceHas(sheet, "onSeek: { ms in PlaybackCoordinator.shared.seek(toLyricsMs: ms, totalOffsetMs: highlight.seekOffsetMs) },"), true,
                "播放时间(契约): 点一句跳到那一行自己的时间")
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
