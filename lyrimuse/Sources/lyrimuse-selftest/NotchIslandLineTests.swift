import CoreGraphics
import Foundation
import LyrimuseCore

private typealias Across = NotchTopRowAcrossNotch

/// 汉字、假名 13,空格 4,别的 7。
private func lineWidth(_ text: String) -> CGFloat {
    text.reduce(0) { $0 + ($1 == " " ? 4 : Across.glyph($1) == .other ? 13 : 7) }
}

/// 岛屏「中间」那一句某一刻摆在哪:每个字的左右边(屏幕坐标,0 = 系统灵动岛正中),以及它落在哪一段。
private struct IslandLine {
    static let gap: CGFloat = 152
    let band: CGFloat
    let text: String
    let rightToLeft: Bool
    let boundaries: [Across.Boundary]
    let frame: Across.LineFrame
    let width: CGFloat
    let natural: CGFloat

    init(_ text: String, band: CGFloat, alignment: LyricDuet.Side = .center) {
        self.band = band
        self.text = text
        rightToLeft = LyricTextDirection.isRightToLeft(text)
        boundaries = Across.islandBoundaries(words: [text], rightToLeft: rightToLeft, measure: lineWidth)
        width = lineWidth(text)
        frame = Across.islandFrame(bandWidth: band, textWidth: width, boundaries: boundaries, alignment: alignment,
                                   rightToLeft: rightToLeft, shiftLimit: 13)
        let side: LyricDuet.Side = !rightToLeft || alignment == .center ? alignment : alignment == .leading ? .trailing : .leading
        natural = width > frame.width ? 0 : side == .leading ? 0 : side == .center ? (band - width) / 2 : band - width
    }

    var scrolls: Bool { width > frame.width }
    var maxOffset: CGFloat { max(0, width - frame.width) }

    /// 每个字离句首多远(起、止)。
    var glyphs: [(start: CGFloat, end: CGFloat)] {
        var x: CGFloat = 0
        return text.map { ch in defer { x += lineWidth(String(ch)) }; return (x, x + lineWidth(String(ch))) }
    }

    /// 滚了 `offset` 时,离句首 `x` 的地方在带上哪里(读的方向)。
    func bandX(_ x: CGFloat, offset: CGFloat) -> CGFloat { frame.x + natural + x - offset }

    /// 带上一处在屏幕上哪里:先读的那一段贴着空当的边是 `leftEnd`(从右往左的句子先读的在右边)。
    func screenX(_ b: CGFloat, firstPart: Bool) -> CGFloat {
        let sides = Across.sides(frame, segment: band / 2, rightToLeft: rightToLeft, spaced: false)
        // 行视图里的位置换成看到的左右,再加那一份的位移。
        let inView = rightToLeft ? frame.width - (b - frame.x) : b - frame.x
        let onLeft = firstPart != rightToLeft
        return onLeft ? -Self.gap / 2 - band / 2 + sides.leftShift + inView : Self.gap / 2 + sides.rightShift + inView
    }

    /// 静止时被空当劈开的字、伸进系统灵动岛的字、看得见却落在两段之外的字。
    func faults(offset: CGFloat) -> [String] {
        var out: [String] = []
        for (i, (ch, g)) in zip(text, glyphs).enumerated() where ch != " " {
            let a = bandX(g.start, offset: offset), b = bandX(g.end, offset: offset)
            guard b > frame.x + 0.01, a < frame.x + frame.width - 0.01 else { continue }
            if a < frame.leftEnd - 0.01, b > frame.leftEnd + 0.01 { out.append("第 \(i) 个字劈开"); continue }
            let first = b <= frame.leftEnd + 0.01
            let edges = [screenX(a, firstPart: first), screenX(b, firstPart: first)].sorted()
            if edges[1] > -Self.gap / 2 + 0.01, edges[0] < Self.gap / 2 - 0.01 { out.append("第 \(i) 个字在系统岛下面") }
            if !scrolls, edges[0] < -Self.gap / 2 - band / 2 - 0.01 || edges[1] > Self.gap / 2 + band / 2 + 0.01 { out.append("第 \(i) 个字出界") }
        }
        return out
    }
}

/// 岛屏「中间」那一句跨过系统灵动岛,由 `runNotchIslandTests` 末尾接着跑。见 05 章决策 227。
func notchIslandLineChecks() {
    print("\n== 岛屏:「中间」那一句跨过系统灵动岛 ==")
    /// 缝在第几个字前面(每个字按 1 宽量)。
    func cuts(_ words: [String], rightToLeft: Bool = false) -> [Int] {
        Across.islandBoundaries(words: words, rightToLeft: rightToLeft) { CGFloat($0.count) }.map { Int($0.x) }
    }
    expectEqual(cuts(["把今天唱"]), [0, 1, 2, 3, 4], "跨系统岛断字: 汉字之间都能断")
    expectEqual([cuts(["「你好」，再见"]), cuts(["ずっと", "も"])], [[0, 2, 5, 6, 7], [0, 2, 3, 4]],
                "跨系统岛断字: 开头标点跟后一个字,收尾标点、小写假名跟前一个字")
    let halfOpening = "([{".map { cuts(["我\($0)在"]) }, halfClosing = ")]},.!?:;".map { cuts(["我\($0)在"]) }
    expectEqual([halfOpening, halfClosing], [Array(repeating: [0, 1, 3], count: 3), Array(repeating: [0, 2, 3], count: 9)],
                "跨系统岛断字: 半角左括号跟后一个字,半角右括号、逗号、句号、叹号、问号、冒号、分号跟前一个字")
    expectEqual(["\"", "'"].map { cuts(["我\($0)在"]) }, [[0, 1, 2, 3], [0, 1, 2, 3]], "跨系统岛断字: 半角直引号分不出开合,两边都能断")
    expectEqual(cuts(["人々〜だ"]), [0, 3, 4], "跨系统岛断字: 叠字符、波浪号跟折行用同一份表")
    // 静止时先读那一段的最后一个字、后读那一段的头一个字,各种宽度都不该是孤零零的括号、标点。
    var strays: [String] = []
    for text in ["我还在等着你(等着你)回到我身边", "你说过的话,我都记得!真的吗?", "我说(oh)不要走[不要走]好吗;好"] {
        for band in stride(from: CGFloat(120), through: 260, by: 6) {
            for side in [LyricDuet.Side.leading, .center, .trailing] {
                let line = IslandLine(text, band: band, alignment: side)
                guard let cut = line.frame.breakX, let next = line.glyphs.firstIndex(where: { $0.start >= cut - 0.01 }), next > 0 else { continue }
                let chars = Array(text)
                if "([{".contains(chars[next - 1]) || ")]},.!?:;".contains(chars[next]) { strays.append("\(text.prefix(4)) 带 \(band) \(side.rawValue)") }
            }
        }
    }
    expectEqual(strays, [], "跨系统岛: 中文里夹半角标点的三句 × 24 种宽 × 左中右,左括号不留在空当前、收尾标点不落在空当后")
    expectEqual([cuts(["เธอไป"]), cuts(["จะทำ"])], [[0, 2, 3, 5], [0, 2, 3]], "跨系统岛断字: 泰文前置、后置元音跟着辅音")
    expectEqual([cuts(["क्षमा"]), cuts(["👨\u{200D}👩\u{200D}👧你🇨🇳"])], [[0, 1, 2], [0, 1, 2, 3]], "跨系统岛断字: 天城文音节簇、合成 emoji 和旗帜当一个字")
    let marked = "a" + String(UnicodeScalar(0x0301)!)
    expectEqual(cuts(["n", String(marked.unicodeScalars.last!), "b"]).contains(1), false, "跨系统岛断字: 逐字时间轴把组合符号单独切出来时也不跟前一个字分开")
    let mixed = Across.islandBoundaries(words: ["שלום hello world שוב"], rightToLeft: true) { CGFloat($0.count) }.map { Int($0.x) }
    expectEqual(mixed.filter { $0 > 5 && $0 < 16 }, [], "跨系统岛断字: 从右往左的句子里夹着的几个拉丁词连成一段,不在里面断")
    expectEqual(cuts(["שלום 2024 שוב"], rightToLeft: true).filter { $0 > 5 && $0 < 9 }, [], "跨系统岛断字: 从右往左的句子里数字不拆")

    // 各语种 × 带宽(60 = 252 画成 312、228 = 480、548 = 800)× 左中右:放得下的静止那一帧、放不下的开头和句尾两帧。
    let lines = ["在一起", "把今天唱成一首歌给你听", "有一条弯弯的小河一直流到很远很远的大海边去", "好想把我的 全部都给你", "Rock the night away",
                 "I keep walking down this long and winding road until morning", "אני הולך לבד בלילה הארוך", "אני הולך לבד בדרך הארוכה הזאת עד שהבוקר יבוא אלינו שוב",
                 "أغني لك في الليل الطويل", "เธอทำให้ฉันยิ้มได้ทุกวัน", "मैं इस लंबी राह पर सुबह होने तक चलता रहूँगा", "나는 이 길을 계속 걸어가고 있어", "Say 你好 to the 夜晚 again"]
    var faults: [String] = [], drifts: [String] = []
    for text in lines {
        for band in [60, 92, 118, 192, 228, 300, 548] as [CGFloat] {
            for side in [LyricDuet.Side.leading, .center, .trailing] {
                let line = IslandLine(text, band: band, alignment: side)
                let where_ = "\(text.prefix(6)) 带 \(band) \(side.rawValue)"
                for offset in line.scrolls ? [0, line.maxOffset] : [0] { faults += line.faults(offset: offset).map { where_ + " " + $0 } }
                // 居中:跨过空当的两半一样宽,差不过一个词(汉字差不过一个字)。
                if side == .center, !line.scrolls, let cut = line.frame.breakX, line.frame.leftEnd == band / 2,
                   abs(2 * cut - line.width) > max(26, line.width * 0.45) { drifts.append(where_) }
            }
        }
    }
    expectEqual(faults, [], "跨系统岛: 十三句 × 七种宽 × 左中右,静止时没有字被劈开、没有字在系统灵动岛下面、放得下的不出界")
    expectEqual(drifts, [], "跨系统岛: 居中时左右两半摆得匀")

    let short = IslandLine("在一起", band: 228), across = IslandLine("把今天唱成一首歌给你听", band: 228), pause = IslandLine("把我的 全部都给你吧", band: 228)
    expectEqual([short.frame.breakX, across.frame.breakX, pause.frame.breakX], [nil, 65, 43], "跨系统岛: 短句整句在一侧;长一点的从正中最近的字缝断;空格离正中不远时从空格断")
    expectEqual(short.screenX(short.bandX(39, offset: 0), firstPart: true), -80, "跨系统岛: 短句在左边一侧,离空当 4")
    let hebrew = IslandLine("אני כאן", band: 228)
    expectEqual(hebrew.screenX(hebrew.bandX(0, offset: 0), firstPart: true) > hebrew.screenX(hebrew.bandX(46, offset: 0), firstPart: true)
                && hebrew.screenX(hebrew.bandX(46, offset: 0), firstPart: true) == 80, true, "跨系统岛: 从右往左的短句在右边一侧,句首在右")
    let trimmed = [false, true].map { rightToLeft in
        let sides = Across.sides(.init(x: 5, width: 100, breakX: 40, leftEnd: 50), segment: 60, rightToLeft: rightToLeft, spaced: true)
        return [sides.leftShift, sides.rightShift, sides.leftTrim, sides.rightTrim]
    }
    expectEqual(trimmed, [[5, -45, 11, 0], [5, -45, 0, 11]], "跨系统岛两段: 先读的那一段收到 leftEnd,再让一点给越过词首的笔画;从右往左时收的是右段")

    // 跟唱滚动:每 20ms 看一次。读到的位置只往前走,一拍走不过几点;正在唱的那个字一直看得见,滚动途中不被空当拆开。
    var jumps: [String] = [], hidden: [String] = [], split: [String] = []
    for text in lines {
        for band in [60, 118, 228] as [CGFloat] {
            let line = IslandLine(text, band: band)
            guard line.scrolls else { continue }
            let glyphs = line.glyphs, per = 200
            let words = zip(text, glyphs).enumerated().map { i, g in SyncedLyricWord(text: String(g.0), startMs: i * per, durationMs: per) }
            let reading = MenuBarMarquee.followReadingPath(words: words, wordEndXs: glyphs.map(\.end))
            let anchor = Across.followAnchor(line.frame, glyphWidth: 15)
            let scroll = MenuBarMarquee.followScrollPath(reading: reading, windowWidth: line.frame.width, textWidth: line.width,
                                                         anchorFraction: anchor / line.frame.width)
            var last: CGFloat?
            for ms in stride(from: 0, through: words.count * per, by: 20) {
                let x = MenuBarMarquee.karaokeFillX(atMs: ms, path: reading), offset = MenuBarMarquee.karaokeFillX(atMs: ms, path: scroll)
                let at = line.bandX(x, offset: offset), tag = "\(text.prefix(6)) 带 \(band) \(ms)ms"
                if let last, at < last - 0.2 || at > last + 2 { jumps.append(tag) }
                last = at
                if at < line.frame.x - 0.01 || at > line.frame.x + line.frame.width + 0.01 { hidden.append(tag) }
                guard offset > 0.01, offset < line.maxOffset - 0.01, let g = glyphs.last(where: { $0.start <= x }) else { continue }
                let a = line.bandX(g.start, offset: offset), b = line.bandX(g.end, offset: offset)
                if a < line.frame.leftEnd - 0.01, b > line.frame.leftEnd + 0.01 { split.append(tag) }
                if a < line.frame.x - 15 { hidden.append(tag) }
            }
        }
    }
    expectEqual(jumps.count, 0, "跨系统岛跟唱: 填色位置连续往前,不停顿跳变、不倒退 \(jumps.prefix(3))")
    expectEqual(hidden.count, 0, "跨系统岛跟唱: 正在唱的字一直看得见 \(hidden.prefix(3))")
    expectEqual(split.count, 0, "跨系统岛跟唱: 滚动途中正在唱的字不被空当拆开 \(split.prefix(3))")

    // 几何:空当只在岛屏变,卡片按它抬宽。
    let hole = NotchIsland.earGap(cutoutWidth: 59)
    expectEqual([NotchTopRowLyrics.lineGap(notchWidth: 59, islandEarGap: hole), NotchTopRowLyrics.lineGap(notchWidth: 179, islandEarGap: 0),
                 NotchTopRowLyrics.lineGap(notchWidth: 0, islandEarGap: 0)], [152, 179, 0], "跨系统岛空当: 岛屏 152,刘海屏还是刘海宽,无刘海屏 0")
    func card(_ steady: CGFloat) -> [CGFloat] {
        let fit = NotchTopRowLyrics.fit(steadyWidth: steady, earWidth: 40, cardPadding: 10, notchWidth: 152)
        return [fit.cardWidth, fit.lyricWidth]
    }
    expectEqual([card(252), card(312), card(480), card(800)], [[312, 60], [312, 60], [480, 228], [800, 548]], "跨系统岛宽度: 封面加音浪时设 252 画 312")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func ui(_ name: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/" + name), encoding: .utf8)) ?? ""
    }
    let topRow = ui("NotchLyricsView+TopRow.swift"), chrome = ui("NotchChromeSource.swift"), preview = ui("NotchPreviewChrome.swift")
    let body = sourceBody("private var acrossIslandLyrics: some View {", in: topRow)
    expectEqual([sourceHas(body, "Color.clear.frame(width: controller.topRowLineGap)"),
                 sourceHas(body, "singleLyricLine(restingAlignment: resting, followAnchorX: anchor)"),
                 sourceHas(chrome, "NotchTopRowLyrics.lineGap(notchWidth: notchWidth, islandEarGap: island.earGap)"),
                 sourceHas(preview, "notchWidth: yieldsToIsland ? topRowLineGap : notchWidth)"),
                 sourceHas(ui("NotchLyricsWindowController.swift"), "notchWidth: NotchTopRowLyrics.lineGap(notchWidth: geo.notchWidth, islandEarGap: geo.island.earGap))"),
                 sourceHas(ui("OverlayScrollingLyricRow.swift"), "spec?.followAnchorX != next.followAnchorX")],
                Array(repeating: true, count: 6), "跨系统岛接线: 视图、真窗口、预览同一个空当,跟唱锚点传到图层行、变了重新摆")
}
