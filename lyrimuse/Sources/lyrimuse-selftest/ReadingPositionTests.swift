import Foundation
import JavaScriptCore
import LyrimuseCore

private typealias Position = PerWordReadingPosition

/// 「注音位置」:逐词读音标在字的上方还是下方(`PerWordReadingPosition`)。设置的默认值与存值、列里字和读音的竖直落点,
/// 以及各展示面(歌词窗口图层行、悬浮歌词位图行与下一句逐词列、歌词管理预览、分享卡片、OBS 页)都按它排。
func runReadingPositionTests() {
    print("\n[注音位置]")

    // ---- 设置:默认值与存值 ----
    expectEqual(Position.standard, .below, "注音位置: 默认标在下方(老用户看不出变化)")
    expectEqual([Position.stored(nil), Position.stored(""), Position.stored("over"), Position.stored("Above")],
                [.below, .below, .below, .below], "注音位置: 没存过、存了认不出的值都按下方")
    expectEqual([Position.stored("above"), Position.stored("below")], [.above, .below], "注音位置: 存的原始值原样读回")
    expectEqual(Position.allCases.map { Position.stored($0.rawValue) }, Position.allCases, "注音位置: 每一档写进去再读出来不变")
    expectEqual(Position.allCases.map(\.rawValue), ["above", "below"], "注音位置: 原始值(设置存盘、遥测、深链共用)")

    // ---- 竖直落点(y 向下) ----
    let below = Position.below.offsets(mainHeight: 50, readingHeight: 24, gap: 3)
    expectEqual([below.main, below.reading], [0, 53], "注音位置: 下方时字在列顶,读音在字下面隔一个间距")
    let above = Position.above.offsets(mainHeight: 50, readingHeight: 24, gap: 3)
    expectEqual([above.main, above.reading], [27, 0], "注音位置: 上方时读音在列顶,字在读音下面隔一个间距")
    expectEqual(above.reading + 24 + 3 <= above.main && above.reading < above.main, true,
                "注音位置: 上方时读音整格落在字的上面")
    expectEqual(max(above.main + 50, above.reading + 24), max(below.main + 50, below.reading + 24),
                "注音位置: 两档整列一样高,换档不改行高")
    let short = Position.above.offsets(mainHeight: 50, readingHeight: 20, gap: 3, readingBand: 24)
    expectEqual([short.main, short.reading + 20], [27, 24],
                "注音位置: 上方时各列读音贴着读音带的底边,高矮不一的读音跟字的距离一样")
    let tight = Position.above.offsets(mainHeight: 50, readingHeight: 24, gap: -4)
    expectEqual([tight.main, tight.reading], [20, 0], "注音位置: 间距是负的时读音往字那边压,仍在列顶")
    expectEqual(Position.above.offsets(mainHeight: 50, readingHeight: 0, gap: 0).main, 0,
                "注音位置: 这一行没有读音时字照样在列顶")

    // ---- 悬浮歌词:读音标在字下方时,紧跟着的译文不压到读音上(04 章决策 120) ----
    var overlaps: [String] = []
    for gap in [OverlayRowSpacing.perWordReadingGap(-4), 0, OverlayRowSpacing.perWordReadingGap(20)] {
        for value in stride(from: OverlayRowSpacing.range.lowerBound, through: OverlayRowSpacing.range.upperBound, by: 1) {
            let block = OverlayRowLayout.blockHeight(main: 30, roma: 13, romaGap: gap)
            let reading = Position.below.offsets(mainHeight: 30, readingHeight: 13, gap: gap).reading
            let top = block + CGFloat(OverlayRowSpacing.spacing(value, belowReadings: .below))
            if top < reading + 13 { overlaps.append("gap \(gap) 译文 \(value)") }
        }
    }
    expectEqual(overlaps, [], "注音位置: 下方时读音带底边不低于译文行顶边,译文间距调到最小也一样")
    expectEqual([OverlayRowSpacing.spacing(-8, belowReadings: .below), OverlayRowSpacing.spacing(-0.5, belowReadings: .below),
                 OverlayRowSpacing.spacing(4, belowReadings: .below), OverlayRowSpacing.spacing(20, belowReadings: .below)],
                [0, 0, 4, 20], "注音位置: 下方时只把负的译文间距夹到 0,正的原样")
    expectEqual(stride(from: -8.0, through: 20, by: 0.5).allSatisfy {
                    OverlayRowSpacing.spacing($0, belowReadings: .above) == $0 && OverlayRowSpacing.spacing($0, belowReadings: nil) == $0
                }, true, "注音位置: 上方、或上面不是逐词读音时译文间距原样(排版不变)")

    // ---- OBS 页 ----
    func obsStyle(_ position: Position) -> [String: Any] {
        let json = WebLyricsObsPayload.style(.init(
            fontFamily: "", fontSize: 30, weights: [700, 500, 500, 500], sung: "#fff", unsung: "#888", stroke: nil, card: nil,
            showRomanization: true, showTranslation: true, showNextLine: true, karaoke: true, alignment: .automatic,
            overflow: .wrap, spacing: .standard, width: 800, hideWhenPaused: false, lineChangeAnimation: false,
            duetStageInset: 0, duetCenterInset: 0, readingPosition: position))
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }
    expectEqual([obsStyle(.above)["rubyUp"] as? Bool, obsStyle(.below)["rubyUp"] as? Bool], [true, nil],
                "注音位置: OBS 样式上方时带 rubyUp,下方不带(老网页照旧)")

    // ---- 各展示面的接线(源码契约) ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let settings = read("lyrimuse/Settings/AppSettings.swift")
    expectEqual([sourceHas(settings, "static let perWordReadingPosition = \"np:perWordReadingPosition\""),
                 sourceHas(settings, "defaults.set(perWordReadingPosition.rawValue, forKey: Keys.perWordReadingPosition)"),
                 sourceHas(settings, "perWordReadingPosition = PerWordReadingPosition.stored(defaults.string(forKey: Keys.perWordReadingPosition))")],
                [true, true, true], "注音位置: 设置按 np:perWordReadingPosition 存原始值,读回走 stored(没存过 = 下方)")
    let ruby = sourceBody("struct LyricsRubyLine: View", in: read("lyrimuse/LyricsManager/LyricsManagerParts.swift"))
    expectEqual([sourceHas(ruby, "@AppStorage(\"np:perWordReadingPosition\")"),
                 sourceHas(ruby, "if above { reading(cell.group) }"), sourceHas(ruby, "if !above { reading(cell.group) }")],
                [true, true, true], "注音位置: 歌词管理预览 / 设置示例直读同一个键,读音按它排在字前或字后")
    // 分享卡片:注音位置进卡片和出图的键,窗口开着时改设置当场重画;读音列只看卡片里那一份,不直读设置(直读的话缓存的图不重画,
    // 预览、拷贝、保存都是旧位置)。
    let shareWindow = read("lyrimuse/UI/LyricShareWindow.swift")
    let share = sourceBody("private func rubyLine(", in: shareWindow)
    expectEqual([sourceHas(share, "let above = card.readingPosition == .above"),
                 sourceHas(share, "AppSettings.shared"),
                 sourceHas(sourceBody("private struct RenderKey: Equatable {", in: shareWindow),
                           "let readingPosition: PerWordReadingPosition"),
                 sourceHas(sourceBody("private var renderKey: RenderKey {", in: shareWindow), "readingPosition: readingPosition,"),
                 sourceHas(sourceBody("private func card(", in: shareWindow), "readingPosition: readingPosition)"),
                 sourceHas(sourceBody("struct Card {", in: shareWindow), "let readingPosition: PerWordReadingPosition"),
                 sourceHas(shareWindow,
                           ".onReceive(AppSettings.shared.$perWordReadingPosition.removeDuplicates()) { readingPosition = $0 }")],
                [true, false, true, true, true, true, true],
                "注音位置: 分享卡片的读音列按卡片里的注音位置排,它进出图的键、窗口开着时跟着设置变")
    let layerRow = read("lyrimuse/UI/LyricsLayerListRow.swift")
    let block = sourceBody("private static func wordBlock(", in: layerRow)
    expectEqual([sourceHas(block, "style.readingPosition.offsets(mainHeight: unit.mainHeight"),
                 sourceHas(block, "y: p.origin.y + column.main + unitAscent - inkMetrics.ascent"),
                 sourceHas(block, "y: p.origin.y + column.reading,"),
                 sourceHas(block, "let rideAlong = rises && style.readingPosition == .above")],
                [true, true, true, true], "注音位置: 歌词窗口逐词列的字和读音都按 offsets 落点,上方时读音随组上浮")
    let window = read("lyrimuse/UI/LyricsWindowView.swift")
    expectEqual([sourceHas(window, "s.$perWordReadingPosition.removeDuplicates().sink { [weak self] in self?.readingPosition = $0 }"),
                 sourceHas(window, "readingPosition: playback.readingPosition,"),
                 sourceHas(read("lyrimuse/WebLyrics/WebLyricsScreen.swift"), "readingPosition: playback.readingPosition,")],
                [true, true, true], "注音位置: 歌词窗口和副屏网页的行样式带上设置")
    let raster = read("lyrimuse/UI/OverlayScrollingLyricRow.swift")
    let origins = sourceBody("static func origins(", in: raster)
    expectEqual([sourceHas(origins, "spec.readingPosition.offsets(mainHeight: g.mainHeight, readingHeight: g.romaHeight, gap: g.romaGap)"),
                 sourceHas(sourceBody("private static func drawText(", in: raster), "origins(g, spec: spec, base: g.inset + g.inkPadBottom)"),
                 sourceHas(sourceBody("static func inkOverflow(", in: raster), "origins(g, spec: spec, base: g.inset)")],
                [true, true, true], "注音位置: 悬浮歌词位图行出图和量墨迹按同一个落点函数画字和读音")
    let overlay = read("lyrimuse/UI/LyricsOverlayView.swift")
    expectEqual([sourceCount(overlay, "readingPosition: playback.readingPosition,"),
                 sourceHas(overlay, "s.$perWordReadingPosition.removeDuplicates().sink { [weak self] in self?.readingPosition = $0 }") ? 1 : 0,
                 sourceHas(sourceBody("private func upcomingGroupColumns(", in: overlay),
                           "if !above { upcomingGroupReading(g, color: color)") ? 1 : 0],
                [3, 1, 1], "注音位置: 悬浮歌词当前句(滚动 / 换行)、上下交替的下一句、下一句逐词列都跟设置")
    // 下一句逐词列的读音格、间距(读音在下方时连同字格)按开唱后图层行等比缩小,换句动画起步那一帧字和读音不竖直错开
    // (04 章决策 125、128)。
    let columns = sourceBody("private func upcomingGroupColumns(", in: overlay)
    let cell = sourceBody("private var upcomingReadingCell: OverlayRowLayout.UpcomingReadingCell", in: overlay)
    let readingCell = "upcomingGroupReading(g, color: color) .padding(.bottom, cell.bottomInset) .frame(height: cell.height, alignment: .bottom)"
    expectEqual([sourceHas(columns, "VStack(alignment: .leading, spacing: cell.gap) {"),
                 sourceHas(columns, "if above { " + readingCell + " }"),
                 sourceHas(columns, "cellHeight: cell.mainHeight)")
                    && sourceHas(sourceBody("private struct UpcomingGroupText: View {", in: overlay),
                                 ".frame(height: cellHeight, alignment: .top)"),
                 sourceHas(columns, "if !above { " + readingCell + " }"),
                 sourceCount(columns, readingCell) == 2,
                 sourceHas(cell, "position: playback.readingPosition,"),
                 sourceHas(cell, "mainHeight: playback.scrollTextHeight(playback.overlayNSFonts.main),"),
                 sourceHas(cell, "readingHeight: playback.scrollTextHeight(playback.overlayNSFonts.romanization),"),
                 sourceHas(cell, "gap: rowSpacing.perWordReadingGap, scale: nextRowNow.scale)")],
                [true, true, true, true, true, true, true, true, true],
                "注音位置: 下一句逐词列的读音格、间距和读音在下方时的字格,按开唱后图层行、下一句比例缩小")
    expectEqual([sourceCount(overlay, ".padding(.top, translationSpacing(afterReadings: translationFollowsLineReadings))"),
                 sourceCount(overlay, ".padding(.top, translationSpacing(afterReadings: translationFollowsLineReadings, "
                                      + "afterRomanizationRow: romanizationRowBelow))"),
                 sourceCount(overlay, "translationSpacing(afterReadings: translationFollowsNextReadings))"),
                 sourceCount(overlay, ".padding(.top, CGFloat(alternateSpacing.currentTranslation))"),
                 sourceCount(overlay, ".padding(.top, CGFloat(alternateSpacing.nextTranslation))"),
                 sourceCount(overlay, ".padding(.top, upcomingTranslationSpacing)"),
                 sourceCount(overlay, "CGFloat(rowSpacing.translation)")],
                [0, 2, 0, 2, 2, 2, 0], "注音位置: 悬浮歌词译文那一行(不交替、换句动画尾巴各一处带整行读音,前奏两处经 upcomingTranslationSpacing)都按读音位置算间距,上下交替两格的真行和占位行同一个值(OverlayRowSpacing.alternateSlots)")
    expectEqual([sourceHas(sourceBody("private func translationSpacing(", in: overlay),
                           "OverlayRowSpacing.spacing(rowSpacing.translation,"),
                 sourceHas(sourceBody("private func translationSpacing(", in: overlay),
                           "belowReadings: afterRomanizationRow ? .below : afterReadings ? playback.readingPosition : nil))"),
                 sourceHas(sourceBody("private var upcomingTranslationSpacing: CGFloat", in: overlay),
                           "translationSpacing(afterReadings: translationFollowsNextReadings, afterRomanizationRow: romanizationRowBelow)"),
                 sourceHas(sourceBody("private var translationFollowsLineReadings: Bool", in: overlay),
                           "line != nil && usesPerWordRomanization && romanizationRowText == nil"),
                 sourceHas(sourceBody("private var translationFollowsNextReadings: Bool", in: overlay),
                           "playback.showNextLinePreview && nextLineText != nil && upcomingWordGroups != nil"),
                 sourceHas(sourceBody("private var translationFollowsNextReadings: Bool", in: overlay),
                           "&& romanizationRowText == nil")],
                [true, true, true, true, true, true],
                "注音位置: 译文间距只在紧跟逐词读音时按读音位置夹,中间隔着读音行、「下一句」关着没画那一块时原样")
    expectEqual(sourceHas(sourceBody("private func rowSpec(", in: read("lyrimuse/UI/WrappedKaraokeRows.swift")),
                          "readingPosition: spec.readingPosition,"), true, "注音位置: 换行模式每一行原样带上")
    let page = read("lyrimuse/WebLyrics/WebLyricsPages.swift")
    expectEqual([sourceHas(page, "#card.rubyup .col { flex-direction: column-reverse; }"),
                 sourceHas(page, "card.classList.toggle('rubyup', !!style.rubyUp);")], [true, true],
                "注音位置: OBS 页上方时把逐词列倒过来")
    // OBS 页译文行顶的间距:逐词读音标在字下方时负值夹到 0,标在上方时跟没有读音的行一样原样(同原生的
    // `OverlayRowSpacing.spacing`)。把拼行的几个函数切出来在 JavaScriptCore 里拼一句看 margin-top。
    do {
        func slice(_ from: String, _ to: String) -> String? {
            guard let a = page.range(of: from), let b = page.range(of: to, range: a.upperBound..<page.endIndex) else { return nil }
            return String(page[a.lowerBound..<b.lowerBound]).replacingOccurrences(of: "\\\\", with: "\\")
        }
        let helper = slice("          const esc = (s) =>", "          function now() {")
        let rows = slice("          function color(pct) {", "          function nextRow(")
        func translationTop(rubyUp: Bool, perWord: Bool, roma: Bool = true) -> String {
            let ctx = JSContext()
            ctx?.evaluateScript("var style = { karaoke: true, roma: true, tr: true, rubyUp: \(rubyUp), rainbow: null, "
                                + "weights: [700, 500, 400, 300], scale: [.6, .65, .7], spacing: [4, -8, 6] }; function unit() { return 1; }")
            for part in [helper, rows] { if let part { ctx?.evaluateScript(part) } }
            // 逐词那种行真实数据里也带整行读音 `roma`(网页只是不画那一行)。
            let groups = (perWord ? ", g: [[1, 'kimi']]" : "") + (roma ? ", roma: 'kimi'" : "")
            let html = ctx?.evaluateScript("secondaryRows({ text: '君', w: [[0, 100, '君']]\(groups), tr: 'you' }, null, '')")?
                .toString() ?? ""
            // 译文是最后一行,取最后一处 margin-top(前面可能还有整行读音那一行)。
            guard ctx?.exception == nil, let r = html.range(of: "margin-top:", options: .backwards) else { return "nil" }
            return String(html[r.upperBound...].prefix { $0 != "p" && $0 != "\"" })
        }
        expectEqual([translationTop(rubyUp: false, perWord: true), translationTop(rubyUp: true, perWord: true),
                     translationTop(rubyUp: false, perWord: false, roma: false), translationTop(rubyUp: true, perWord: false, roma: false),
                     translationTop(rubyUp: true, perWord: false)],
                    ["0", "-8", "-8", "-8", "-8"],
                    "注音位置: OBS 页读音在字下方时紧跟的译文负间距夹到 0,在上方时(逐词或整行)译文上面是字、跟没有读音的行一样原样")
        // 原文下面的几行:整行读音只在下方档出现在这里(上方档由 render 排在原文上面)。返回每一行的 margin-top。
        func belowTops(rubyUp: Bool) -> [String] {
            let ctx = JSContext()
            ctx?.evaluateScript("var style = { karaoke: true, roma: true, tr: true, rubyUp: \(rubyUp), rainbow: null, "
                                + "weights: [700, 500, 400, 300], scale: [.6, .65, .7], spacing: [-4, -8, 6] }; function unit() { return 1; }")
            for part in [helper, rows] { if let part { ctx?.evaluateScript(part) } }
            let html = ctx?.evaluateScript("secondaryRows({ text: 'Billie Jean', tr: 'x', roma: 'b' }, null, '') + '|' + "
                                           + "romaAbove({ text: 'Billie Jean', roma: 'b' })")?.toString() ?? ""
            guard ctx?.exception == nil else { return ["exception"] }
            let parts = html.components(separatedBy: "|")
            return html.components(separatedBy: "margin-top:").dropFirst().map { String($0.prefix { $0 != "p" && $0 != "\"" }) }
                + [parts.last ?? ""]
        }
        expectEqual([belowTops(rubyUp: false), belowTops(rubyUp: true)],
                    [["-4", "0", "false"], ["-8", "true"]],
                    "注音位置: OBS 页整行读音下方档排在原文下面、译文紧跟它夹到 0;上方档不在原文下面,译文原样")
        // 前奏 / 间奏:读音、译文跟着下一句的预览走,「下一句」关着时只显示「•••」;上方档读音接在「•••」下面(「下一句」那一项夹到 0),
        // 下一句顶上是读音那一项。唱着时上方档读音排在原文上面。
        let render = slice("          function render(v) {", "          function rainbowDelay() {") ?? ""
        expectEqual([sourceHas(render, "if (up && style.next) {"),
                     sourceHas(render, "html += romaRow(up, up.s, 'sub', Math.max(0, style.spacing[2]));"),
                     sourceHas(render, "html += nextRow(up, 1, style.weights[0], true, style.spacing[0]);"),
                     sourceHas(render, "html += secondaryRows(up, up.s, 'sub');"),
                     sourceHas(render, "if (romaAbove(line)) html += romaRow(line, line.s, 'sub', 0);"),
                     sourceHas(render, "html += mainRow(line, romaAbove(line) ? style.spacing[0] : 0) + secondaryRows(line, line.s, 'sub');")],
                    Array(repeating: true, count: 6),
                    "悬浮歌词前奏: OBS 页「下一句」关着时前奏只显示「•••」;整行读音上方档排在原文上面")
        // 下一句那一行(04 章决策 123):紧跟「•••」、紧跟读音带(没有译文时的整行读音 / 标在字下方的逐词读音),或它自己顶上是逐词读音时
        // 负间距夹到 0。返回唱着时当前句之后那一行下一句的 margin-top。
        let nextRows = slice("          function nextRow(", "          function render(")
        func nextTop(line: String, next: String, rubyUp: Bool, tr: Bool, tight: String? = nil) -> String {
            let ctx = JSContext()
            ctx?.evaluateScript("var style = { karaoke: true, roma: true, tr: \(tr), rubyUp: \(rubyUp), rainbow: null, "
                                + "weights: [700, 500, 400, 300], scale: [.6, .65, .7], spacing: [-4, -8, -8] }; function unit() { return 1; }")
            for part in [helper, rows, nextRows] { if let part { ctx?.evaluateScript(part) } }
            let html = ctx?.evaluateScript("var L = \(line); nextRow(\(next), .7, 300, \(tight ?? "endsWithReading(L)"))")?.toString() ?? ""
            guard ctx?.exception == nil, let r = html.range(of: "margin-top:") else { return "nil" }
            return String(html[r.upperBound...].prefix { $0 != "p" && $0 != "\"" })
        }
        let perWordLine = "{ text: '君', w: [[0, 100, '君']], g: [[1, 'kimi']], roma: 'kimi', tr: 'you' }"
        let wholeLine = "{ text: '君', roma: 'kimi', tr: 'you' }"
        let plainLine = "{ text: '君', tr: 'you' }"
        let plainNext = "{ text: '名' }"
        let perWordNext = "{ text: '名', w: [[0, 100, '名']], g: [[1, 'na']] }"
        expectEqual([nextTop(line: perWordLine, next: plainNext, rubyUp: false, tr: false),
                     nextTop(line: wholeLine, next: plainNext, rubyUp: false, tr: false),
                     nextTop(line: plainLine, next: plainNext, rubyUp: false, tr: false),
                     nextTop(line: perWordLine, next: plainNext, rubyUp: false, tr: true),
                     nextTop(line: wholeLine, next: plainNext, rubyUp: false, tr: true),
                     nextTop(line: perWordLine, next: plainNext, rubyUp: true, tr: false),
                     nextTop(line: plainLine, next: perWordNext, rubyUp: true, tr: true),
                     nextTop(line: plainLine, next: perWordNext, rubyUp: false, tr: true),
                     nextTop(line: plainLine, next: plainNext, rubyUp: false, tr: true, tight: "true"),
                     nextTop(line: wholeLine, next: plainNext, rubyUp: true, tr: false)],
                    ["0", "0", "-8", "-8", "-8", "-8", "0", "-8", "0", "-8"],
                    "行间距: OBS 页下一句紧跟读音带(逐词在下 / 整行读音在下)、顶上是逐词读音、紧跟「•••」时负间距夹到 0,两行字之间(整行读音在上方)原样")
        expectEqual([sourceHas(page, "html += nextRow(up, 1, style.weights[0], true);"),
                     sourceHas(page, "html += nextRow(next, big ? 1 : rowEm(2), style.weights[big ? 0 : 3], endsWithReading(line));")],
                    [true, true], "行间距: OBS 页前奏的下一句按紧跟「•••」算,唱着时按当前句最后是不是读音带算")
    }
    let debug = read("lyrimuse/Settings/DebugDeepLinks.swift")
    expectEqual([sourceHas(debug, "AppSettings.shared.perWordReadingPosition = position"),
                 sourceHas(debug, "if s.perWordReadingPosition != saved.readingPosition { s.perWordReadingPosition = saved.readingPosition }")],
                [true, true], "注音位置: 调试深链改的设置,debug/restore 还原")
    expectEqual([sourceHas(debug, "if let showNext { AppSettings.shared.showNextLinePreview = showNext }"),
                 sourceHas(debug, "if s.showNextLinePreview != saved.nextLinePreview { s.showNextLinePreview = saved.nextLinePreview }")],
                [true, true], "注音位置: debug/overlay-layout?show-next 切「下一句」,debug/restore 还原(验前奏里译文间距用)")
    expectEqual([sourceHas(debug, "AppSettings.shared.overlayNextLineSpacing = OverlayRowSpacing.clamped(nextGap, to: OverlayRowSpacing.range)"),
                 sourceHas(debug, "overlayRowSpacing: (s.overlayRomanizationSpacing, s.overlayTranslationSpacing, s.overlayNextLineSpacing),"),
                 sourceHas(debug, "if s.overlayRomanizationSpacing != gaps.romanization { s.overlayRomanizationSpacing = gaps.romanization }"),
                 sourceHas(debug, "if s.overlayTranslationSpacing != gaps.translation { s.overlayTranslationSpacing = gaps.translation }"),
                 sourceHas(debug, "if s.overlayNextLineSpacing != gaps.nextLine { s.overlayNextLineSpacing = gaps.nextLine }")],
                [true, true, true, true, true], "行间距: debug/overlay-layout 设「排版」三项间距(按范围夹),debug/restore 还原")
}
