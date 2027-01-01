import AppKit
import LyrimuseCore
import Foundation

// 桌面悬浮歌词 / 歌词窗口的几何与命中测试。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias A = OverlayNextLineArrangement
private typealias FZ = OverlayFontZoom
private typealias P = OverlayRowPlan
private typealias Slot = OverlayRowSpacing.AlternateSlotLine
private typealias W = OverlayTextStrokeWidth

@MainActor
func runOverlayTests() {
    do {
        let initial = LyricsGlassTuning(stored: nil)
        expectEqual([initial.blur, initial.dim], [100, 0], "旧配置保留标准原生材质，不额外压暗")
        expectEqual(LyricsGlassTuning(blur: .nan, dim: .infinity), initial, "玻璃设置非有限值使用默认值")
        let high = LyricsGlassTuning(stored: ["blur": 222, "dim": 102])
        let low = LyricsGlassTuning(stored: ["blur": -23, "dim": -20])
        expectEqual([high.blur, high.dim, low.blur, low.dim], [100, 70, 0, 0], "导入越界值不允许完全遮住背景")
        let custom = LyricsGlassTuning(blur: 43, dim: 22)
        expectEqual(LyricsGlassTuning(stored: custom.stored), custom, "标准玻璃两个滑杆独立持久化")
        expectEqual(LyricsGlassTuning(stored: ["dim": 21]), LyricsGlassTuning(blur: 100, dim: 21),
                    "缺失的参数独立取默认值")
        expectEqual(LyricsGlassTuning(stored: ["blur": 43, "dim": 22]), custom, "旧数据默认保留原有玻璃浓度并开启实时刷新")
        let tuned = LyricsGlassTuning(blur: 82, dim: 19, transparency: 37.2, liveRefresh: false)
        expectEqual([initial.liveRefresh, tuned.liveRefresh], [true, false], "实时刷新默认开启，可以单独关掉")
        expectEqual([initial.opacity, tuned.opacity, tuned.adjusting(transparency: 101).opacity,
                     tuned.adjusting(transparency: -10).opacity, tuned.adjusting(transparency: .nan).opacity],
                    [1, 0.63, 0, 1, 1], "背景透明度百分比限制范围，反向换算到原生图层")
        expectEqual(LyricsGlassTuning(stored: tuned.stored), tuned, "玻璃透明度与刷新开关一起持久化")
        expectEqual(tuned.adjusting(dim: 42).adjusting(blur: 12).adjusting(transparency: 65),
                    LyricsGlassTuning(blur: 12, dim: 42, transparency: 65, liveRefresh: false),
                    "连续调整参数只改变目标值，保留实时刷新选择")
    }
    checkSongWidthDemand()
    checkOverlayFullScreenHide()
    checkOverlayNoLyricsTitle()
    checkToolbarPalette()
    checkOverlayHoverFade()
    checkOverlayHoverControlsTrigger()
    checkOverlayLockSwitch()
    // ---- 下一句上下交替:当前句按下标奇偶占上下两行,前奏 / 间奏 / 最后一句也按奇偶摆,对唱也交替(04 章决策 89、96、97) ----
    do {
        func place(_ arrangement: A = .alternate, shows: Bool = true, index: Int? = 0, hasLine: Bool = true,
                   hasNext: Bool = true) -> A.AlternatePlacement? {
            A.alternatePlacement(arrangement: arrangement, showsNextLine: shows, lineIndex: index, hasLine: hasLine,
                                 hasNextLine: hasNext)
        }
        expectEqual(place(index: 0), A.AlternatePlacement(currentOnTop: true), "上下交替: 第 0 句在上一行")
        expectEqual(place(index: 1), A.AlternatePlacement(currentOnTop: false), "上下交替: 第 1 句在下一行")
        expectEqual(place(index: 6)?.currentOnTop, true, "上下交替: 偶数句在上一行")
        expectEqual(place(index: 7)?.currentOnTop, false, "上下交替: 奇数句在下一行")
        expectEqual([place(index: 0)?.currentSide, place(index: 0)?.nextSide], [.leading, .trailing],
                    "上下交替: 上一行靠左、下一行靠右")
        expectEqual([place(index: 1)?.currentSide, place(index: 1)?.nextSide], [.trailing, .leading],
                    "上下交替: 当前句在下一行时靠右,下一句在上一行靠左")
        expectEqual(place(.below), nil, "上下交替: 排法选「跟在下面」照常排")
        expectEqual(place(shows: false), nil, "上下交替: 下一句关着照常排")
        expectEqual(place(index: nil), nil, "上下交替: 没有当前句下标照常排")
        expectEqual(place(index: nil, hasLine: false), A.AlternatePlacement(currentOnTop: false),
                    "上下交替: 前奏时第 0 句等在上一行,「•••」在下一行")
        expectEqual([place(index: 3, hasLine: false)?.currentOnTop, place(index: 4, hasLine: false)?.currentOnTop],
                    [false, true], "上下交替: 间奏时「•••」占刚唱完那一句的行,下一句落在自己那一行")
        expectEqual(place(index: -2, hasLine: false), nil, "上下交替: 间奏下标不合理照常排")
        expectEqual(place(index: 5, hasNext: false)?.currentOnTop, false, "上下交替: 最后一句没有下一句照样留在自己那一行")
        expectEqual(place(hasLine: false, hasNext: false), nil, "上下交替: 既没有当前句也没有下一句(状态文案)照常排")
        expectEqual(A.effectiveAlignment(.automatic, arrangement: .alternate, showsNextLine: true), .center,
                    "上下交替: 对齐方式「自动」当居中,对唱歌不按声部分左右、照样交替")
        expectEqual([A.effectiveAlignment(.leading, arrangement: .alternate, showsNextLine: true),
                     A.effectiveAlignment(.trailing, arrangement: .alternate, showsNextLine: true)], [.leading, .trailing],
                    "上下交替: 选了左 / 右照选的")
        expectEqual([A.effectiveAlignment(.automatic, arrangement: .below, showsNextLine: true),
                     A.effectiveAlignment(.automatic, arrangement: .alternate, showsNextLine: false)], [.automatic, .automatic],
                    "上下交替: 跟随排法或下一句关着时「自动」照旧按声部")
        expectEqual(place(index: -1), nil, "上下交替: 下标是负数照常排")

        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = (try? String(contentsOf: src.appendingPathComponent("lyrimuse/UI/LyricsOverlayView.swift"), encoding: .utf8)) ?? ""
        expectEqual(view.components(separatedBy: "playback.duetAlignmentOverride").count - 1, 2,
                    "上下交替(契约): 视图只在 alignmentOverride 里读设置的对齐方式(注释一处 + 代码一处),别处都读交错折算过的那份")
        expectEqual(sourceHas(sourceBody("private func nextLinePreviewContent(_ next: String) -> some View", in: view),
                              "} else if alternatePlacement != nil, still {\n            alternateNextScrollRow(next)")
                    && sourceHas(sourceBody("private func alternateNextScrollRow(_ next: String) -> some View", in: view), "still: true")
                    && sourceHas(sourceBody("private func alternateNextScrollRow(_ next: String) -> some View", in: view),
                                 "alignment: nextLineDuetSide"), true,
                    "上下交替(契约): 滚动模式的下一句用开唱后同一种图层行、静止,开唱时不挪")
        expectEqual(sourceHas(sourceBody("@ViewBuilder private var alternateNextSlot: some View", in: view),
                              "alternateRowPlaceholder(text: alternateMainRowIsText(words: line?.words))")
                    && sourceHas(sourceBody("private var alternateMainSlot: some View", in: view),
                                 "if line == nil { alternateRowPlaceholder(text: alternateMainRowIsText(words: playback.nextLineWords)) }"), true,
                    "上下交替(契约): 没有下一句时空一行、「•••」撑到一行歌词的高,另一行不挪")
        // 换行模式下 SwiftUI 一行字比图层行的行高式子矮 2～3pt:画 SwiftUI 字的格子占位也用同字体的隐藏字。
        let placeholder = sourceBody("@ViewBuilder private func alternatePlaceholder(font: Font, nsFont: NSFont, text: Bool) -> some View", in: view)
        expectEqual(sourceHas(placeholder, "Text(verbatim: \"X\").font(font).padding(playback.textStrokeInset).hidden()")
                    && sourceHas(placeholder, "Color.clear.frame(height: playback.scrollRowHeight(nsFont))")
                    && sourceHas(sourceBody("private func alternateMainRowIsText(words: [SyncedLyricWord]?) -> Bool", in: view),
                                 "playback.lineOverflow != .scroll && (words?.isEmpty ?? true)")
                    && sourceHas(sourceBody("private func alternateSecondaryPlaceholder(translation: Bool) -> some View", in: view),
                                 "text: playback.lineOverflow != .scroll)"), true,
                    "上下交替(契约): 换行模式画 SwiftUI 字的格子用同字体隐藏字占位,图层行按行高式子")
        // 隐藏字只有一个字宽:下一格整行空着(最后一句)、读音 / 译文行空着时不横向撑满,两格的块宽缩回唱着那句的宽、被摆到正中。
        expectEqual(sourceHas(sourceBody("@ViewBuilder private var alternateNextSlot: some View", in: view),
                              "alternateRowPlaceholder(text: alternateMainRowIsText(words: line?.words)).frame(maxWidth: .infinity)")
                    && sourceHas(sourceBody("private func alternateSecondaryPlaceholder(translation: Bool) -> some View", in: view),
                                 ".frame(maxWidth: .infinity)"), true,
                    "上下交替(契约): 下一格空着、读音 / 译文行空着时占位横向撑满,最后一句不横移到正中")
        let rowsSrc = (try? String(contentsOf: src.appendingPathComponent("lyrimuse/UI/OverlayStyleSettingsRows.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(rowsSrc, ".disabled(!settings.showNextLinePreview || settings.overlayNextLineArrangement == .alternate)"), true,
                    "上下交替(契约): 交错时「下一句大小」置灰")
        expectEqual(sourceHas(sourceBody("private var nextLinePreviewFont: Font", in: view),
                              "if alternatePlacement != nil { return playback.mainFont }"), true,
                    "上下交替(契约): 下一句用主字号,开唱时只换颜色")
        expectEqual(sourceHas(sourceBody("private var animatesLineChange: Bool", in: view),
                              "!(playback.showNextLinePreview && playback.nextLineArrangement == .alternate)"), true,
                    "上下交替(契约): 交替开着时不做换句动画")
        expectEqual(sourceHas(sourceBody("private var translationRowText: String?", in: view),
                              "alternatePlacement == nil || line != nil ? rowPlan.translation?.text : nil")
                    && sourceHas(sourceBody("private var romanizationRowText: String?", in: view),
                                 "alternatePlacement == nil || line != nil ? rowPlan.romanization?.text : nil")
                    && sourceHas(sourceBody("@ViewBuilder private var alternateMainReadingRow: some View", in: view),
                                 "romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)")
                    && sourceHas(sourceBody("private var alternateMainSlot: some View", in: view),
                                 "translationRow.reportsContentRow(.translation, in: contentRowRectsSpace)"),
                    true, "上下交替(契约): 当前句带自己的整行读音和译文,「•••」那一格不带")
        expectEqual(sourceHas(sourceBody("@ViewBuilder private var alternateNextReadingRow: some View", in: view),
                              "if let roma = alternateNextRomanization {\n            alternateNextSecondaryRow(roma, translation: false)")
                    && sourceHas(sourceBody("@ViewBuilder private var alternateNextSlot: some View", in: view),
                                 "if let tr = alternateNextTranslation {\n                alternateNextSecondaryRow(tr, translation: true)")
                    && sourceHas(sourceBody("private var alternateNextRomanization: String?", in: view),
                                 "!rowPlan.nextPerWordRomanization else { return nil }")
                    && sourceHas(sourceBody("private var alternateNextTranslation: String?", in: view),
                                 "showingPreviewLine ? previewLine?.nextLineTranslation : playback.nextLineTranslation"),
                    true, "上下交替(契约): 下一句带自己的整行读音(逐词标了就不带)和译文,设置页示例行用示例那句的")
        expectEqual(sourceHas(sourceBody("private var alternateReservesTranslation: Bool", in: view),
                              "alternatePlacement != nil && (translationRowText != nil || alternateNextTranslation != nil)")
                    && sourceHas(sourceBody("private var alternateReservesRomanization: Bool", in: view),
                                 "alternatePlacement != nil && (romanizationRowText != nil || alternateNextRomanization != nil)")
                    && ["private var alternateMainSlot: some View", "@ViewBuilder private var alternateMainReadingRow: some View",
                        "@ViewBuilder private var alternateNextSlot: some View", "@ViewBuilder private var alternateNextReadingRow: some View"]
                        .allSatisfy { sourceBody($0, in: view).components(separatedBy: "alternateSecondaryPlaceholder(translation: ").count == 2 },
                    true, "上下交替(契约): 两句里有一句带读音 / 译文,两格都留出那一行,唱着的那句不被挤动")
        // 注音位置选上方时两格的读音行(或占位)都排在句子上面,句子顶上隔读音那一项;下方时排在句子下面(04 章决策 133)。
        expectEqual(["private var alternateMainSlot: some View": "alternateMainReadingRow",
                     "@ViewBuilder private var alternateNextSlot: some View": "alternateNextReadingRow"].allSatisfy { slot, row in
                        let body = sourceBody(slot, in: view)
                        return sourceHas(body, "if alternateReadingRowsAbove { \(row) }")
                            && sourceHas(body, "if !alternateReadingRowsAbove {\n                \(row).padding(.top, CGFloat(rowSpacing.romanization))")
                            && sourceHas(body, ".padding(.top, alternateReadingRowsAbove && alternateReservesRomanization ? CGFloat(rowSpacing.romanization) : 0)")
                    }
                    && sourceHas(sourceBody("private var alternateReadingRowsAbove: Bool", in: view), "playback.readingPosition == .above"),
                    true, "上下交替(契约): 整行读音跟「注音位置」排在句子上面或下面")
        expectEqual(sourceHas(sourceBody("@ViewBuilder private func alternateNextSecondaryRow(_ text: String, translation: Bool) -> some View", in: view),
                              "still: true")
                    && sourceHas(sourceBody("@ViewBuilder private func alternateNextSecondaryRow(_ text: String, translation: Bool) -> some View", in: view),
                                 "alignment: nextLineDuetSide"),
                    true, "上下交替(契约): 滚动模式下一句的读音 / 译文用静止图层行,开唱换成配速行时不挪")
        let sourceSrc = (try? String(contentsOf: src.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private func updateOverlayWidestMainRow()", in: sourceSrc),
                              "syncEngine.widestRow(.overlay, mainOnly: true, withSecondaryRows: true)")
                    && sourceHas(sourceBody("private func updateOverlayWidestMainRow()", in: sourceSrc),
                                 "syncEngine.rowWidth(.overlay, atQuantile: 1, mainOnly: true, withSecondaryRows: true)"),
                    true, "上下交替(契约): 两行那一块按整首主行和读音 / 译文行里最宽的定宽,一首歌里不变")
        expectEqual(sourceHas(view, ".frame(maxWidth: alternateBlockWidth)\n                .frame(maxWidth: .infinity, alignment: alternateBlockAlignment)")
                    && sourceHas(sourceBody("private var alternateBlockWidth: CGFloat", in: view),
                                 "guard let widest = playback.songWidestMainRow, widest > 0 else { return .infinity }")
                    && sourceHas(sourceBody("private var alternateBlockWidth: CGFloat", in: view),
                                 "return max(widest + strokeInset * 2, cardNaturalWidth)"), true,
                    "上下交替(契约): 两行收在按整首最宽一段定宽的一块里,块放在对齐方式那一侧(自动 / 居中放正中)")
        expectEqual(sourceHas(sourceBody("private func nextLinePreviewContent(_ next: String) -> some View", in: view),
                              "if alternatePlacement != nil, !still, let words = upcomingWords {\n            // 上下交替")
                    && sourceHas(sourceBody("private func alternateNextSpec(_ next: String, words: [SyncedLyricWord]) -> WrappedKaraokeRows.Spec", in: view),
                                 "var spec = wrappedKaraokeSpec(lineKey: next, words: words, groups: upcomingWordGroups, rowAlignment: nextLineRowAlignment)"),
                    true, "上下交替(契约): 带逐字的下一句跟当前句同一套图层画,开唱时不挪")
    }
    // ---- GapDotsCurve.opacityKeyframes:间奏三点交给 Core Animation 的亮度关键帧 ----
    do {
        let start = 10_000, end = 22_000
        for dot in 0..<GapDotsCurve.dotCount {
            for from in [10_000.0, 13_500.0, 17_000.0, 21_999.0] {
                let frames = GapDotsCurve.opacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from)
                expectEqual(frames.first?.ms, from, "间奏三点关键帧: 从装动画那一刻起排(dot \(dot) from \(from))")
                expectEqual(frames.last?.ms, Double(end), "间奏三点关键帧: 排到间奏结束")
                // 关键帧之间线性插值必须逐点等于现算的 opacity —— 这正是「4 个关键帧就精确」的前提。
                var exact = true
                var t = from
                while t <= Double(end) {
                    let k = frames.lastIndex(where: { $0.ms <= t }) ?? 0
                    let a = frames[k], b = frames[min(k + 1, frames.count - 1)]
                    let f = b.ms > a.ms ? (t - a.ms) / (b.ms - a.ms) : 0
                    let interp = a.opacity + (b.opacity - a.opacity) * f
                    let want = GapDotsCurve.opacity(dot: dot, progress: GapDotsCurve.progress(posMs: Int(t), startMs: start, endMs: end))
                    if abs(interp - want) > 0.002 { exact = false }
                    t += 37
                }
                expectEqual(exact, true, "间奏三点关键帧: 线性插值逐点等于现算亮度(dot \(dot) from \(from))")
            }
        }
        expectEqual(GapDotsCurve.opacityKeyframes(dot: 0, startMs: start, endMs: end, fromMs: 22_000).isEmpty, true,
                    "间奏三点关键帧: 已到结束时间不排")
        // 歌词窗口那一份(07 章决策 105):时刻同一套,线性插值同样逐点等于现算的 windowOpacity
        for dot in 0..<GapDotsCurve.dotCount {
            for from in [10_000.0, 15_000.0, 21_999.0] {
                let frames = GapDotsCurve.windowOpacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from)
                expectEqual(frames.map(\.ms), GapDotsCurve.opacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from).map(\.ms),
                            "窗口三点关键帧: 时刻跟悬浮歌词那一份相同(dot \(dot) from \(from))")
                var exact = true
                var t = from
                while t <= Double(end) {
                    let k = frames.lastIndex(where: { $0.ms <= t }) ?? 0
                    let a = frames[k], b = frames[min(k + 1, frames.count - 1)]
                    let f = b.ms > a.ms ? (t - a.ms) / (b.ms - a.ms) : 0
                    let interp = a.opacity + (b.opacity - a.opacity) * f
                    let want = GapDotsCurve.windowOpacity(dot: dot, progress: GapDotsCurve.progress(posMs: Int(t), startMs: start, endMs: end))
                    if abs(interp - want) > 0.002 { exact = false }
                    t += 37
                }
                expectEqual(exact, true, "窗口三点关键帧: 线性插值逐点等于现算亮度(dot \(dot) from \(from))")
            }
        }
    }

    // ---- WindowCoverage:几乎被别的窗口整扇盖住(补 occlusionState 的盲区) ----
    do {
        // 实测那组几何:歌词窗口 (0,33,1470×863),终端只盖到 y=880,底下露一条 16pt 的缝。
        let lw = CGRect(x: 0, y: 33, width: 1470, height: 863)
        let term = CGRect(x: 0, y: 33, width: 1470, height: 847)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [term]), true,
                    "窗口遮挡: 只露一条 16pt 的缝(实测那组)算看不见")
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: []), false,
                    "窗口遮挡: 没有遮挡物时可见")
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [lw]), true,
                    "窗口遮挡: 整扇盖住算看不见")
        let fortyGap = CGRect(x: 0, y: 33, width: 1470, height: 823)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [fortyGap]), false,
                    "窗口遮挡: 露一条 40pt(一行歌词露得出来)仍算可见")
        let far = CGRect(x: 2000, y: 0, width: 800, height: 600)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [far]), false,
                    "窗口遮挡: 不相交的窗口不算遮挡")
        // 两扇窗拼起来盖住:左右各一半,中间不留缝。
        let left = CGRect(x: 0, y: 0, width: 735, height: 1000)
        let right = CGRect(x: 735, y: 0, width: 735, height: 1000)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [left, right]), true,
                    "窗口遮挡: 两扇窗拼起来整扇盖住也算")
        let area = WindowCoverage.uncoveredArea(target: lw, covers: [term])
        expectEqual(abs(area - 1470 * 16) < 1470 * 4, true, "窗口遮挡: 露出面积 ≈ 1470×16(实测 \(area))")
    }

    // ---- OverlayControlHitTest: 悬浮窗按钮的命中测试 ----
    // (结构性改动:悬浮窗改成常年 ignoresMouseEvents=true,胶囊上五个按钮的点击
    // 由控制器拿全局鼠标监听的屏幕坐标比对矩形自己分发。这段判定是整条链路上唯一能脱离
    // 窗口/事件系统单独验证的部分。)

    do {
        // 按 HStack 排开的五个按钮:26/30/26 宽,间距 18,y 都一样。
        let rects: [OverlayControlID: CGRect] = [
            .previous: CGRect(x: 100, y: 200, width: 26, height: 26),
            .playPause: CGRect(x: 144, y: 198, width: 30, height: 30),
            .next: CGRect(x: 192, y: 200, width: 26, height: 26),
            .favorite: CGRect(x: 236, y: 200, width: 26, height: 26),
            .lock: CGRect(x: 299, y: 200, width: 26, height: 26),
        ]
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 113, y: 213), in: rects), .previous,
                    "命中测试: 上一首中心")
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 159, y: 213), in: rects), .playPause,
                    "命中测试: 播放/暂停中心")
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 311, y: 213), in: rects), .lock,
                    "命中测试: 锁定中心")
        // 按钮之间的空隙(间距 18)不该命中任何一个 —— 否则点在缝里会误触发相邻按钮。
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 135, y: 213), in: rects) == nil, true,
                    "命中测试: 两个按钮之间的空隙不命中")
        // 胶囊之外(比如歌词文字上)一律不命中 —— 那里要留给长按拖动。
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 400, y: 300), in: rects) == nil, true,
                    "命中测试: 胶囊之外不命中")
        // 空表(控制排没显示)不命中 —— 控制器靠这个避免"看不见却挡手"。
        expectEqual(OverlayControlHitTest.control(at: CGPoint(x: 113, y: 213), in: [:]) == nil, true,
                    "命中测试: 没显示控制排时一个都不命中")
    }

    do {
        // 重叠时取面积最小的那个,而且结果必须**稳定** —— 字典遍历顺序不确定,"取第一个命中的"
        // 会让重叠情形随机命中,是最难查的一类 bug。跑多次断言结果一致。
        let overlapping: [OverlayControlID: CGRect] = [
            .previous: CGRect(x: 0, y: 0, width: 100, height: 100),
            .next: CGRect(x: 10, y: 10, width: 20, height: 20),
        ]
        var results = Set<OverlayControlID?>()
        for _ in 1...50 {
            results.insert(OverlayControlHitTest.control(at: CGPoint(x: 15, y: 15), in: overlapping))
        }
        expectEqual(results.count, 1, "命中测试: 重叠情形下结果必须稳定,不随字典顺序变")
        expectEqual(results.first ?? nil, .next, "命中测试: 重叠时命中面积更小的那个")
    }

    // ---- OverlayControlHitTest.hoveredControl: 该把哪一颗按钮画亮 ----
    //
    // 跟上面"点击派给谁"是两个问题:点击本来就只在按钮显示时才分发,而这个每次鼠标移动都要
    // 求值,可见性得它自己兜住 —— 画亮一颗其实没显示的按钮是"看得见的 bug"。
    do {
        let rects: [OverlayControlID: CGRect] = [
            .playPause: CGRect(x: 144, y: 198, width: 30, height: 30),
            .unlockPill: CGRect(x: 240, y: 198, width: 22, height: 22),
        ]
        let onPlay = CGPoint(x: 159, y: 213)
        let onUnlock = CGPoint(x: 251, y: 209)
        let H = OverlayControlHitTest.self

        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: true, hovering: true, positionLocked: false,
                                     hoverControlsEnabled: true),
                    .playPause, "悬停高亮: 压在播放键上就亮播放键")
        // 窗口常年点击穿透、监听器是全局的:指针早跑到别的 App 上去了照样有事件进来。
        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: false, hovering: true, positionLocked: false,
                                     hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 指针不在窗口里就不亮(全局监听器照样会送事件进来)")
        // 锁定态那一格只画得出解锁一颗,别的矩形是上一轮布局的残留。
        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: true, hovering: true, positionLocked: true,
                                     hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 锁定态不认播放键(那颗此刻根本没画出来)")
        expectEqual(H.hoveredControl(at: onUnlock, in: rects, insideWindow: true, hovering: true, positionLocked: true,
                                     hoverControlsEnabled: true),
                    .unlockPill, "悬停高亮: 锁定态只认解锁键")
        expectEqual(H.hoveredControl(at: onUnlock, in: rects, insideWindow: true, hovering: true, positionLocked: false,
                                     hoverControlsEnabled: true),
                    .unlockPill, "悬停高亮: 未锁定时解锁键自己也照常(显示与否由上报矩形决定)")
        // 缝里/胶囊外/没上报矩形三种"没压着"都该是 nil,不能留着上一颗亮着。
        expectEqual(H.hoveredControl(at: CGPoint(x: 200, y: 213), in: rects,
                                     insideWindow: true, hovering: true, positionLocked: false, hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 两颗之间的缝里不亮")
        expectEqual(H.hoveredControl(at: onPlay, in: [:], insideWindow: true, hovering: true, positionLocked: false,
                                     hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 没有上报矩形时一颗都不亮")
        // 锁定态下解锁键自己也要过 hoverControlsEnabled 这一闸——「悬停时显示控制条」
        // 关掉时那一格压根不画,矩形却仍会无条件上报,不拦住就是"高亮一颗没画出来的按钮"。
        expectEqual(H.hoveredControl(at: onUnlock, in: rects, insideWindow: true, hovering: true, positionLocked: true,
                                     hoverControlsEnabled: false) == nil,
                    true, "悬停高亮: 锁定 + 悬停控制条关掉 → 解锁键也不亮")
        // 这个结果同时决定整扇窗要不要收回点击穿透。没悬停时控制排是藏着的,按钮矩形却照样上报:
        // 压在这排看不见的槽位上不能算,否则悬浮窗底下的别的窗口在那块位置一点就被它截走。
        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: true, hovering: false, positionLocked: false,
                                     hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 没悬停、控制排藏着 → 压在播放键槽位上也不算(不接管点击)")
        expectEqual(H.hoveredControl(at: onUnlock, in: rects, insideWindow: true, hovering: false, positionLocked: true,
                                     hoverControlsEnabled: true) == nil,
                    true, "悬停高亮: 锁定且没悬停、解锁键藏着 → 不算")
        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: true, hovering: true, positionLocked: false,
                                     hoverControlsEnabled: false) == nil,
                    true, "悬停高亮: 悬停控制条关掉 → 控制排不画,也不算")
        // 「调整宽度」模式控制排一直露着,不靠悬停。
        expectEqual(H.hoveredControl(at: onPlay, in: rects, insideWindow: true, hovering: false, positionLocked: false,
                                     hoverControlsEnabled: true, adjustingWidth: true),
                    .playPause, "悬停高亮: 调整宽度模式控制排常显 → 没悬停也认")
        // 判据跟视图画不画控制排是同一个:逐个组合对拍,两边不许长歪。
        for hovering in [false, true] {
            for locked in [false, true] {
                for enabled in [false, true] {
                    for adjusting in [false, true] {
                        let shown = locked
                            ? H.unlockPillShown(hovering: hovering, positionLocked: true, hoverControlsEnabled: enabled)
                            : H.controlsShown(hovering: hovering, positionLocked: false, hoverControlsEnabled: enabled,
                                              adjustingWidth: adjusting)
                        let probe = locked ? onUnlock : onPlay
                        let got = H.hoveredControl(at: probe, in: rects, insideWindow: true, hovering: hovering,
                                                   positionLocked: locked, hoverControlsEnabled: enabled,
                                                   adjustingWidth: adjusting)
                        expectEqual(got != nil, shown,
                                    "悬停高亮/对拍: hovering=\(hovering) locked=\(locked) enabled=\(enabled) adjusting=\(adjusting) 跟画不画一致")
                    }
                }
            }
        }
        // 悬浮窗把**刚更新过的**悬停态传进来:传错(比如传个常量)单元测试照样绿,所以把调用点也钉住。
        let controllerSource = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/LyricsOverlayWindowController.swift").path, encoding: .utf8)) ?? ""
        expectEqual(controllerSource.contains("at: localPoint, insideWindow: insideWindow,")
                        && controllerSource.contains("hoverControlsEnabled: showHoverControls, adjustingWidth: isAdjustingWidth,")
                        && controllerSource.contains("setControlCapture(controls.takesClicks)"),
                    true, "悬停高亮(契约): 悬浮窗用当前悬停态 / 调整宽度态求命中,接管点击跟着它走")
    }

    // ---- OverlayControlHitTest.chromeHoverZone: 控制排该不该露出来的命中区域 ----
    //
    // 从"整扇窗"收紧成"歌词 ∪ 控制排"。这一组守的是收紧之后**按钮还点不点得到**:按钮在歌词
    // 外面(卡片内边距 + 槽位 4+4pt),区域漏掉按钮或漏掉中间那道缝,整排按钮就会在指针挪过去
    // 的路上消失。
    do {
        let H = OverlayControlHitTest.self
        // 一屏典型布局(SwiftUI 内容坐标,y 向下):控制排在上、歌词卡在下,中间隔着 8pt 的缝。
        let pill = CGRect(x: 400, y: 4, width: 216, height: 30)
        let buttons: [OverlayControlID: CGRect] = [
            .previous: CGRect(x: 410, y: 8, width: 22, height: 22),
            .playPause: CGRect(x: 440, y: 8, width: 22, height: 22),
        ]
        let lyrics = CGRect(x: 120, y: 62, width: 780, height: 46)
        // 不用 guard/return:这一组失败也不该把后面几组测试一起带走(整个文件是顺序执行的)。
        let zone = H.chromeHoverZone(lyrics: lyrics, controlsPill: pill, controlRects: buttons) ?? .null
        expectEqual(zone.contains(CGPoint(x: 500, y: 80)), true, "控制排命中区: 歌词文字上命中")
        expectEqual(zone.contains(CGPoint(x: 450, y: 18)), true, "控制排命中区: 按钮上命中")
        // 缝里必须命中 —— 包围盒存在的全部理由。分开判的话指针穿过这里控制排会闪一下。
        expectEqual(zone.contains(CGPoint(x: 450, y: 48)), true, "控制排命中区: 歌词与按钮之间的缝里命中")
        // 窗口四周的空白不该命中 —— 这次收紧要解决的正是这个(旧判据是整扇窗)。
        expectEqual(zone.contains(CGPoint(x: 20, y: 20)), false, "控制排命中区: 窗口左上角空白不命中")
        expectEqual(zone.contains(CGPoint(x: 500, y: 160)), false, "控制排命中区: 歌词下方空白不命中")

        // 锁定态:胶囊热区压根不上报,只有"🔒 解锁"那一颗按钮 —— 不并按钮矩形就再没有解锁出路。
        let unlock: [OverlayControlID: CGRect] = [.unlockPill: CGRect(x: 494, y: 8, width: 28, height: 22)]
        let locked = H.chromeHoverZone(lyrics: lyrics, controlsPill: nil, controlRects: unlock)
        expectEqual(locked?.contains(CGPoint(x: 508, y: 18)) ?? false, true,
                    "控制排命中区: 锁定态解锁键上命中(那时没有胶囊热区)")

        // 三份都没有 = 这一轮谁都没上报,返回 nil 让调用点退回整窗判定,别让功能整个失灵。
        expectEqual(H.chromeHoverZone(lyrics: nil, controlsPill: nil, controlRects: [:]) == nil, true,
                    "控制排命中区: 什么都没上报时为 nil(调用点退回整窗)")
        // .zero 按缺席处理:算进去会把包围盒拉到内容块左上角,在窗口角上留一块看不见的命中区。
        let zeroed = H.chromeHoverZone(lyrics: lyrics, controlsPill: .zero, controlRects: [.lock: .zero])
        expectEqual(zeroed == lyrics, true, "控制排命中区: .zero 矩形按缺席处理,不把包围盒拉到原点")
        expectEqual(H.chromeHoverZone(lyrics: .zero, controlsPill: nil, controlRects: [:]) == nil, true,
                    "控制排命中区: 只有 .zero 等于什么都没有")

        // 并集与顺序无关(字典遍历顺序不确定),结果必须稳定。
        let repeated = (1...50).map {
            _ in H.chromeHoverZone(lyrics: lyrics, controlsPill: pill, controlRects: buttons) ?? .null
        }
        expectEqual(repeated.allSatisfy { $0 == zone }, true, "控制排命中区: 结果不随字典遍历顺序变")
    }

    // ---- OverlayControlHitTest.chromeHoverHit: 进入严、退出宽的滞后闸 ----
    //
    // 上面那组用的歌词矩形宽 780、胶囊才 216 —— 歌词比按钮排宽,恰好把这个 bug 藏住了。
    // 真实的「暂无歌词」是反过来的:四个字 ~96pt,按钮排 216pt,包围盒被按钮排撑到 216 还带
    // 上下两截,于是文字左右一大片空白照样把整排按钮叫出来。
    do {
        let H = OverlayControlHitTest.self
        // 「暂无歌词」这一屏:控制排在上(y 4..34),歌词卡在下,文字只有中间那一小截。
        let pill = CGRect(x: 400, y: 4, width: 216, height: 30)
        let buttons: [OverlayControlID: CGRect] = [
            .previous: CGRect(x: 410, y: 8, width: 22, height: 22),
            .playPause: CGRect(x: 440, y: 8, width: 22, height: 22),
        ]
        let lyrics = CGRect(x: 460, y: 52, width: 96, height: 40)   // 窄:只有四个字
        let chrome = H.chromeHoverZone(lyrics: lyrics, controlsPill: pill, controlRects: buttons)

        // ① 正题:还没露出来时,文字**左右两侧**的空白不许把按钮叫出来 —— 那两点都在包围盒里,
        //    旧的单档判据在这里恒为 true,这两条就是这次的红/绿。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 410, y: 70), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: false), false,
                    "滞后闸: 未显示时文字左侧空白不叫出控制排")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 600, y: 70), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: false), false,
                    "滞后闸: 未显示时文字右侧空白不叫出控制排")
        // 文字上照样要能叫出来,否则功能直接没了。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 500, y: 70), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: false), true,
                    "滞后闸: 未显示时压在文字上要叫出控制排")

        // ② 反面:已经露出来之后判据放宽到包围盒 —— 这几条守的是 chromeHoverZone 注释里那三条
        //    (按钮在歌词外面、中间那道缝、锁定态的解锁出路)一条都没被这次收紧带走。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 18), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: true), true,
                    "滞后闸: 已显示时按钮上命中(按钮在歌词外面)")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 44), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: true), true,
                    "滞后闸: 已显示时歌词与按钮之间的缝里命中")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 410, y: 70), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: true), true,
                    "滞后闸: 已显示时文字左侧空白仍命中(指针斜着挪向最左那颗按钮的必经之路)")
        // 出了包围盒就该收 —— 滞后不是"进去就再也出不来"。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 900, y: 200), lyrics: lyrics, chrome: chrome,
                                     alreadyShowing: true), false,
                    "滞后闸: 已显示时离开包围盒要收回去")

        // ③ 严格档 ⊆ 宽松档 —— 不存在"严格判 true 而宽松判 false"的点,否则状态会每帧翻转。
        //   在这一屏上铺一张网穷举,比挑几个点更能守住这条不变式。
        var monotone = true
        for x in stride(from: 380.0, through: 660.0, by: 7.0) {
            for y in stride(from: 0.0, through: 120.0, by: 4.0) {
                let p = CGPoint(x: x, y: y)
                let strict = H.chromeHoverHit(at: p, lyrics: lyrics, chrome: chrome, alreadyShowing: false)
                let loose = H.chromeHoverHit(at: p, lyrics: lyrics, chrome: chrome, alreadyShowing: true)
                if strict == true && loose != true { monotone = false }
            }
        }
        expectEqual(monotone, true, "滞后闸: 严格档恒含于宽松档(不会在边界上抖)")

        // ④ 歌词矩形这一轮没上报 → 严格档退回包围盒,别让按钮整个叫不出来。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 18), lyrics: nil, chrome: chrome,
                                     alreadyShowing: false), true,
                    "滞后闸: 没有歌词矩形时进入判定退回包围盒")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 18), lyrics: .zero, chrome: chrome,
                                     alreadyShowing: false), true,
                    "滞后闸: .zero 歌词矩形按缺席处理,同上")
        // 谁都没上报 = nil,调用点退回整窗判定(旧行为)。
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 18), lyrics: nil, chrome: nil,
                                     alreadyShowing: false) == nil, true,
                    "滞后闸: 什么都没上报时为 nil(调用点退回整窗)")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 450, y: 18), lyrics: nil, chrome: nil,
                                     alreadyShowing: true) == nil, true,
                    "滞后闸: 什么都没上报时为 nil(已显示这一档同样)")

        // ⑤ 锁定态:没有胶囊热区,包围盒 = 歌词 ∪ 解锁键。进入仍只认文字,进去之后够得到解锁键
        //    —— 不然锁定之后就再没有解锁出路了。
        let unlock: [OverlayControlID: CGRect] = [.unlockPill: CGRect(x: 494, y: 8, width: 28, height: 22)]
        let lockedChrome = H.chromeHoverZone(lyrics: lyrics, controlsPill: nil, controlRects: unlock)
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 500, y: 70), lyrics: lyrics, chrome: lockedChrome,
                                     alreadyShowing: false), true,
                    "滞后闸: 锁定态压在文字上要露出解锁键")
        expectEqual(H.chromeHoverHit(at: CGPoint(x: 508, y: 18), lyrics: lyrics, chrome: lockedChrome,
                                     alreadyShowing: true), true,
                    "滞后闸: 锁定态露出后够得到解锁键")
    }

    // ---- LyricDuetLayout: 对唱行的两侧内缩 ----
    do {
        let L = LyricDuetLayout.self
        // 没有对唱信息的行一律 0 —— 普通歌的排版必须逐像素不变,这是回归护栏
        do {
            let i = L.insets(for: nil, availableWidth: 400, fontSize: 30)
            expectEqual(i.leading, 0, "对唱内缩: 无声部信息不留白(leading)")
            expectEqual(i.trailing, 0, "对唱内缩: 无声部信息不留白(trailing)")
        }
        // 左声部远侧(右边)留得比近侧(左边)多,右声部反过来——近侧非零是
        // 加的:不让字贴着卡片真边缘,近侧永远是远侧的一半。
        do {
            let i = L.insets(for: .leading, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 30, "对唱内缩: 左声部近侧(左边)也留,是远侧的一半")
            expectEqual(i.trailing, 60, "对唱内缩: 左声部远侧(右边)留 15%")
        }
        do {
            let i = L.insets(for: .trailing, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 60, "对唱内缩: 右声部远侧(左边)留 15%")
            expectEqual(i.trailing, 30, "对唱内缩: 右声部近侧(右边)也留,是远侧的一半")
        }
        // 合唱两边都留 —— 它既不属于左也不属于右
        do {
            let i = L.insets(for: .center, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 60, "对唱内缩: 合唱左边也留")
            expectEqual(i.trailing, 60, "对唱内缩: 合唱右边也留")
        }
        // 字号封顶接管:窗口很宽时 15% 会变成一大片空白,4 个字宽就够读出偏向了
        // (近侧同理按一半的字宽封顶)。
        do {
            let i = L.insets(for: .leading, availableWidth: 4000, fontSize: 30)
            expectEqual(i.trailing, 120, "对唱内缩: 宽窗口下远侧由 4 字宽封顶接管(不是 600)")
            expectEqual(i.leading, 60, "对唱内缩: 宽窗口下近侧由 2 字宽封顶接管(不是 300)")
        }
        // 退化输入不产生负值/NaN(近侧同步核一遍,不止远侧)
        do {
            let zeroWidth = L.insets(for: .leading, availableWidth: 0, fontSize: 30)
            expectEqual(zeroWidth.trailing, 0, "对唱内缩: 宽度为 0 时远侧不留白")
            expectEqual(zeroWidth.leading, 0, "对唱内缩: 宽度为 0 时近侧不留白")
            let negWidth = L.insets(for: .leading, availableWidth: -100, fontSize: 30)
            expectEqual(negWidth.trailing, 0, "对唱内缩: 负宽度远侧不产生负内缩")
            expectEqual(negWidth.leading, 0, "对唱内缩: 负宽度近侧不产生负内缩")
            let zeroFont = L.insets(for: .leading, availableWidth: 400, fontSize: 0)
            expectEqual(zeroFont.trailing, 0, "对唱内缩: 字号为 0 时远侧封顶为 0")
            expectEqual(zeroFont.leading, 0, "对唱内缩: 字号为 0 时近侧封顶为 0")
        }
        // 不变式:任意合法输入下远侧内缩必须 ≥ 近侧——分栏的方向感不能被磨平。
        do {
            for (w, f) in [(400.0, 200.0), (4000.0, 30.0), (100.0, 12.0), (1200.0, 48.0)] {
                let i = L.insets(for: .leading, availableWidth: w, fontSize: f)
                expectEqual(i.trailing >= i.leading, true,
                            "对唱内缩不变式(w=\(w),f=\(f)): 远侧(\(i.trailing)) 必须 ≥ 近侧(\(i.leading))")
            }
        }
    }

    // ---- OverlayDuetAlignmentOverride: 悬浮歌词「对齐方式」覆盖 ----
    do {
        let D = LyricDuet.Side.self
        // automatic:两个函数都等价于旧行为——对齐值原样兜底居中,装饰值原样传回。
        for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            expectEqual(OverlayDuetAlignmentOverride.automatic.effectiveAlignmentSide(realSide: real), real ?? .center,
                        "覆盖-自动: 对齐值等价旧的 ?? .center 兜底(real=\(String(describing: real)))")
            expectEqual(OverlayDuetAlignmentOverride.automatic.effectiveDecorationSide(realSide: real), real,
                        "覆盖-自动: 装饰值原样传回(real=\(String(describing: real)))")
        }
        // 非自动:对齐值固定成选定的方向,不管真实声部是什么(包括完全没有对唱标记的普通歌)。
        for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            expectEqual(OverlayDuetAlignmentOverride.center.effectiveAlignmentSide(realSide: real), .center,
                        "覆盖-居中: 对齐值恒为居中(real=\(String(describing: real)))")
            expectEqual(OverlayDuetAlignmentOverride.leading.effectiveAlignmentSide(realSide: real), .leading,
                        "覆盖-左对齐: 对齐值恒为左(real=\(String(describing: real)))")
            expectEqual(OverlayDuetAlignmentOverride.trailing.effectiveAlignmentSide(realSide: real), .trailing,
                        "覆盖-右对齐: 对齐值恒为右(real=\(String(describing: real)))")
        }
        // 核心安全约束:非自动时装饰值(两侧内缩用)必须恒为 nil——
        // 否则覆盖会让完全没有对唱标记的普通歌也冒出内缩,那不是
        // issue 要的效果(见 OverlayDuetAlignmentOverride 声明处注释)。
        for override in [OverlayDuetAlignmentOverride.center, OverlayDuetAlignmentOverride.leading, OverlayDuetAlignmentOverride.trailing] {
            for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
                expectEqual(override.effectiveDecorationSide(realSide: real), nil,
                            "覆盖-\(override): 装饰值恒为 nil,不管真实声部是什么(real=\(String(describing: real)))")
            }
        }
    }

    // ---- OverlayCardGeometry: 卡片内容块与它上方那排控制按钮的横向落点 ----
    //
    // 控制排若只吃外层 VStack 默认的 .center,而卡片按声部靠边,对唱歌一把歌词甩到
    // 右半边就会差出大半个窗宽。这一组钉的就是"两者贴同一条边"这条不变式:算法只有几行,
    // 但它必须跟卡片那一边逐字一致,而本仓已经为"同一个视觉属性两条渲染路径"付过三次账
    // (第 04 章:预览条对齐写死 leading / 灵动岛手搓预览 / 编辑台简化复刻件)。
    do {
        let G = OverlayCardGeometry.self
        let D = LyricDuet.Side.self
        // 1016pt 窗宽 / 31pt 字号那一档的实测 unit;具体数值不重要,不变式才重要。
        let unit: CGFloat = 124
        // = OverlayPlayback.cardHorizontalPadding(那个常量在 App target 里,core 侧拿不到)。
        let pad: CGFloat = 20

        // 卡片内缩:左右声部不留远侧空白,是哪一边看文字贴哪条边(见 04 章决策 51)。nil = 没有对唱信息
        // (普通歌的每一行、对唱歌第一个标记之前的前奏、非自动的「对齐方式」覆盖)——两侧恒为 0,
        // 普通歌排版逐像素不变。合唱两侧仍留 unit。
        expectEqual(G.cardInsets(for: nil, unit: unit).leading, 0, "卡片内缩: 无声部时左侧 0")
        expectEqual(G.cardInsets(for: nil, unit: unit).trailing, 0, "卡片内缩: 无声部时右侧 0")
        expectEqual(G.cardInsets(for: D.leading, unit: unit).leading, 0, "卡片内缩: 左声部近侧不留")
        expectEqual(G.cardInsets(for: D.leading, unit: unit).trailing, 0, "卡片内缩: 左声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit).leading, 0, "卡片内缩: 右声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit).trailing, 0, "卡片内缩: 右声部近侧不留")
        expectEqual(G.cardInsets(for: D.center, unit: unit).leading, unit, "卡片内缩: 合唱两侧都留(左)")
        expectEqual(G.cardInsets(for: D.center, unit: unit).trailing, unit, "卡片内缩: 合唱两侧都留(右)")

        // 核心不变式:控制排的两侧留白 = 卡片内缩 + 卡片水平内边距。两者再按同一个方向
        // 靠边,按钮排的近侧边缘就跟歌词块的近侧边缘严格重合 —— 这条一破,控制排立刻又不在
        // "对应歌词上面"了,而这种偏移只有对唱歌才看得见,极易漏到对拍里才发现。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let card = G.cardInsets(for: side, unit: unit)
            let ctrl = G.controlsInsets(for: side, unit: unit, cardHorizontalPadding: pad)
            let tag = String(describing: side)
            expectEqual(ctrl.leading - card.leading, pad, "控制排落点: 左侧比卡片多且只多一份内边距(side=\(tag))")
            expectEqual(ctrl.trailing - card.trailing, pad, "控制排落点: 右侧比卡片多且只多一份内边距(side=\(tag))")
        }

        // 回归护栏:没有对唱信息(绝大多数歌)和真正的合唱,两侧留白必须**对称** —— 这两种
        // 情况对齐方向都是 .center,对称才能保证控制排的位置逐像素稳定。
        for side: LyricDuet.Side? in [nil, D.center] {
            let ctrl = G.controlsInsets(for: side, unit: unit, cardHorizontalPadding: pad)
            expectEqual(ctrl.leading, ctrl.trailing,
                        "控制排落点: 无声部/合唱两侧对称,居中位置跟改动前不变(side=\(String(describing: side)))")
        }

        // 「对齐方式」覆盖生效时(非自动),装饰声部恒为 nil —— 控制排跟卡片一起退回"当成
        // 普通歌",两侧只剩卡片内边距,不会因为用户选了左/右对齐就凭空缩进一大块。
        for override in [OverlayDuetAlignmentOverride.center, .leading, .trailing] {
            for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
                let decoration = override.effectiveDecorationSide(realSide: real)
                let ctrl = G.controlsInsets(for: decoration, unit: unit, cardHorizontalPadding: pad)
                expectEqual(ctrl.leading, pad,
                            "控制排落点: 覆盖-\(override) 下左侧只剩卡片内边距(real=\(String(describing: real)))")
                expectEqual(ctrl.trailing, pad,
                            "控制排落点: 覆盖-\(override) 下右侧只剩卡片内边距(real=\(String(describing: real)))")
            }
        }
    }

    // ---- OverlayCardGeometry.duetStageInset: 对唱舞台 ----
    //
    // 「如果歌词已经拉得很宽,这时候遇上对唱类歌词,左右两句就会分得很开……哪怕宽度拉得
    // 很宽,也尽量还是居中显示;剩余的宽度留给很长的歌词做冗余」。左右声部只在卡片正中一条
    // 固定宽度的带(舞台)里分栏:近侧多缩进"舞台两侧各让出的量",远侧不留白;带外的宽度是
    // 长句的冗余。
    do {
        let G = OverlayCardGeometry.self
        let D = LyricDuet.Side.self
        let pad: CGFloat = 20 // = OverlayPlayback.cardHorizontalPadding(App target 里的常量)
        let ref = G.duetStageReferenceWidth
        expectEqual(ref, 448, "对唱舞台: 基准宽度 = 默认窗宽 488 − 两侧 20pt 卡片内边距")

        // 回归护栏:不比默认宽的窗口(含默认本身)舞台就是整张卡片,一个像素都不挪。
        expectEqual(G.duetStageInset(availableWidth: 448, fontSize: 31), 0, "对唱舞台: 默认窗宽下不缩进")
        expectEqual(G.duetStageInset(availableWidth: 300, fontSize: 31), 0, "对唱舞台: 比默认窄也不缩进")
        // 拉宽:多出来的宽度两侧各分一半 —— 1400 窗宽可用 1360,减 448 舞台,各让 456。
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 31), 456,
                    "对唱舞台: 1400 窗宽 / 31pt 两侧各让 (1360−448)/2")
        // 大字号按 12 个字宽兜底:48pt × 12 = 576 > 448,舞台按 576 算。
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 48), (1360 - 576) / 2,
                    "对唱舞台: 大字号时舞台按 12 个字宽兜底")
        // 字宽兜底不会把舞台撑出卡片:可用 500、字号 48 → 舞台 min(500, 576) = 500 → 不缩进。
        expectEqual(G.duetStageInset(availableWidth: 500, fontSize: 48), 0,
                    "对唱舞台: 12 字宽超过可用宽度时舞台就是整张卡片")
        // 退化输入不产生负值/NaN。
        expectEqual(G.duetStageInset(availableWidth: 0, fontSize: 31), 0, "对唱舞台: 宽度 0 → 0")
        expectEqual(G.duetStageInset(availableWidth: -100, fontSize: 31), 0, "对唱舞台: 负宽度 → 0")
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 0), 456, "对唱舞台: 字号 0 时只剩基准宽度")
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: -5), 456, "对唱舞台: 负字号同字号 0")

        // 1400 窗宽 / 31pt 那一档:unit 走 LyricDuetLayout(15% 被 4 字宽封顶 = 124),现在只喂给
        // 合唱用(左右声部不再用它)。
        let unit = LyricDuetLayout.insets(for: .leading, availableWidth: 1360, fontSize: 31).trailing
        expectEqual(unit, 124, "对唱舞台: 合唱用的内缩是 4 字宽封顶的 124")
        let stage = G.duetStageInset(availableWidth: 1360, fontSize: 31)

        // 舞台进 cardInsets:近侧 = 舞台让出的量,远侧不再留白(指示条已经够用);合唱
        // 本来就居中、不需要舞台,两侧仍是 unit;nil(普通歌 / 前奏 / 覆盖生效)恒 0。
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: stage).leading, stage, "对唱舞台: 左声部近侧缩进舞台让出的量")
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: stage).trailing, 0, "对唱舞台: 左声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).leading, 0, "对唱舞台: 右声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).trailing, stage, "对唱舞台: 右声部近侧缩进舞台让出的量")
        expectEqual(G.cardInsets(for: D.center, unit: unit, stageInset: stage).leading, unit, "对唱舞台: 合唱左侧不加舞台")
        expectEqual(G.cardInsets(for: D.center, unit: unit, stageInset: stage).trailing, unit, "对唱舞台: 合唱右侧不加舞台")
        expectEqual(G.cardInsets(for: nil, unit: unit, stageInset: stage).leading, 0, "对唱舞台: 无声部左侧仍是 0")
        expectEqual(G.cardInsets(for: nil, unit: unit, stageInset: stage).trailing, 0, "对唱舞台: 无声部右侧仍是 0")
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: -10).leading, 0, "对唱舞台: 负的舞台量不产生负内缩")

        // 缺省 stageInset = 0 就是改动前的结果 —— 不传的调用方(歌词窗口那套不走这里,但护栏要在)行为不变。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let old = G.cardInsets(for: side, unit: unit)
            let new = G.cardInsets(for: side, unit: unit, stageInset: 0)
            let tag = String(describing: side)
            expectEqual(old.leading, new.leading, "对唱舞台: stageInset 缺省时左侧同旧值(side=\(tag))")
            expectEqual(old.trailing, new.trailing, "对唱舞台: stageInset 缺省时右侧同旧值(side=\(tag))")
        }

        // 控制排不变式带着舞台照样成立:两侧留白 = 卡片内缩 + 一份卡片内边距 —— 按钮排跟着
        // 歌词块一起收进舞台,不会歌词进了正中、按钮还钉在窗口两端。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let card = G.cardInsets(for: side, unit: unit, stageInset: stage)
            let ctrl = G.controlsInsets(for: side, unit: unit, stageInset: stage, cardHorizontalPadding: pad)
            let tag = String(describing: side)
            expectEqual(ctrl.leading - card.leading, pad, "对唱舞台: 控制排左侧只比卡片多一份内边距(side=\(tag))")
            expectEqual(ctrl.trailing - card.trailing, pad, "对唱舞台: 控制排右侧只比卡片多一份内边距(side=\(tag))")
        }

        // 几何核算(1400 窗宽 / 31pt):左声部的字从 x=20+456=476 起,右声部的字到 1400−20−456=924
        // 止 —— 两栏落在正中一条 448 宽的带里,而不是像改动前那样隔着 1360。
        let leftStart = pad + G.cardInsets(for: D.leading, unit: unit, stageInset: stage).leading
        let rightEnd = 1400 - pad - G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).trailing
        expectEqual(leftStart, 476, "对唱舞台: 左声部起笔 x")
        expectEqual(rightEnd, 924, "对唱舞台: 右声部收笔 x")
        expectEqual(rightEnd - leftStart, ref, "对唱舞台: 两栏之间正好一个舞台宽")
        expectEqual((leftStart + rightEnd) / 2, 700, "对唱舞台: 舞台在窗口正中")
        let oldLeftStart = pad + G.cardInsets(for: D.leading, unit: unit).leading
        let oldRightEnd = 1400 - pad - G.cardInsets(for: D.trailing, unit: unit).trailing
        expectEqual(oldRightEnd - oldLeftStart, 1360, "对唱舞台: 改动前两栏隔着整个可用宽度(对照)")

        // 长句冗余:左声部远侧不再留白,换行点一路排到卡片右边缘(1400−20−0=1380)—— 舞台
        // 只挪近侧的起笔位置,不吃掉长句能用的宽度。
        let leftWrapAt = 1400 - pad - G.cardInsets(for: D.leading, unit: unit, stageInset: stage).trailing
        expectEqual(leftWrapAt, 1380, "对唱舞台: 左声部换行点")
        expectEqual(leftWrapAt, 1400 - pad - G.cardInsets(for: D.leading, unit: unit).trailing,
                    "对唱舞台: 左声部换行点跟不加舞台时相同")
    }

    // ---- OverlayCardGeometry.elasticInsetScale:留白只吃"这一行本来就用不到"的富余 ----
    //
    // 判据是**填没填满**,不是**会不会多折一行**:一句话不管让不让留白都要折两行,但让开
    // 之后第一行能多装一个词、右边那截空白才填得上。真实环境里的自然宽由 SwiftUI 的
    // `sizeThatFits(.unspecified)` 量,这里直接喂数字。
    do {
        let G = OverlayCardGeometry.self
        let pad: CGFloat = 20 // = OverlayPlayback.cardHorizontalPadding(App target 里的常量)

        // 没有留白可让:恒 1。绝大多数歌(非对唱 / 窗口不比默认宽)走这一支。
        expectEqual(G.elasticInsetScale(totalInset: 0, availableWidth: 526, naturalContentWidth: 900), 1,
                    "弹性留白: 没有留白可让时恒 1")

        // 短句:富余 126 比理想留白 39 还多,留白照留(排版逐像素不变)。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 400), 1,
                    "弹性留白: 短句留白照留")
        // 富余(扣掉 2pt 余量)正好等于理想留白:还是全留。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 485), 1,
                    "弹性留白: 富余正好够时全留")

        // 富余不够一整份:按比例退,内容宽比自然宽多出 2pt 余量,对齐到像素也不会少到折行边界以下。
        let k1 = G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 500)
        expectEqual(k1, 24.0 / 39, "弹性留白: 富余不够时按比例退")
        expectEqual(526 - 39 * k1, 502, "弹性留白: 退完之后内容宽比自然宽多 2pt")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 525), 0,
                    "弹性留白: 富余不到 2pt 余量也整份让开")

        // 一行装不下:留白整份让开,换行前先把整宽吃满。**这一条就是"左侧都没满就换行了"**
        // 的修法 —— 按行数判的旧判据在这里会判成 1(让不让都是两行),空白留着不填。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 527), 0,
                    "弹性留白: 差一点装不下就整份让开")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 771), 0,
                    "弹性留白: 一行装不下时整份让开")

        // 退化输入:自然宽为负 / 0 当没有内容(全留);可用宽为 0 → 全让。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: -100), 1,
                    "弹性留白: 负自然宽当空内容,全留")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 0, naturalContentWidth: 100), 0,
                    "弹性留白: 可用宽 0 时全让")
        // 留白比可用宽还大:照样只吃富余那么多,内容宽正好落在自然宽上,不会被缩成负数。
        let k2 = G.elasticInsetScale(totalInset: 600, availableWidth: 526, naturalContentWidth: 100)
        expectEqual(k2, 424.0 / 600, "弹性留白: 留白超过可用宽时也只吃掉富余")
        expectEqual(526 - 600 * k2, 102, "弹性留白: 超大留白下内容宽仍比自然宽多 2pt")

        // 控制排跟着同一份系数走 —— 让开多少按钮排就让开多少,不变式仍是"只比卡片多一份内边距"。
        let unit = LyricDuetLayout.insets(for: .leading, availableWidth: 526, fontSize: 36).trailing
        let stage = G.duetStageInset(availableWidth: 526, fontSize: 36)
        expectEqual(stage, 39, "弹性留白: 566 窗宽 / 36pt 的舞台缩进")
        for side: LyricDuet.Side? in [nil, .leading, .trailing, .center] {
            for scale: CGFloat in [0, 0.5, 1] {
                let card = G.cardInsets(for: side, unit: unit, stageInset: stage)
                let ctrl = G.controlsInsets(for: side, unit: unit, stageInset: stage, scale: scale,
                                            cardHorizontalPadding: pad)
                let tag = "side=\(String(describing: side)) scale=\(scale)"
                expectEqual(ctrl.leading - card.leading * scale, pad, "弹性留白: 控制排左侧跟着让开(\(tag))")
                expectEqual(ctrl.trailing - card.trailing * scale, pad, "弹性留白: 控制排右侧跟着让开(\(tag))")
            }
            // scale 缺省 = 1 = 改动前的结果,不传的调用点行为不变。
            let old = G.controlsInsets(for: side, unit: unit, stageInset: stage, cardHorizontalPadding: pad)
            let one = G.controlsInsets(for: side, unit: unit, stageInset: stage, scale: 1, cardHorizontalPadding: pad)
            expectEqual(old.leading, one.leading, "弹性留白: 控制排 scale 缺省同旧值(左)")
            expectEqual(old.trailing, one.trailing, "弹性留白: 控制排 scale 缺省同旧值(右)")
        }
        // 越界的 scale 被夹住,不会算出负留白或者超过一份留白。
        let clampedLow = G.controlsInsets(for: .leading, unit: unit, stageInset: stage, scale: -3, cardHorizontalPadding: pad)
        let clampedHigh = G.controlsInsets(for: .leading, unit: unit, stageInset: stage, scale: 9, cardHorizontalPadding: pad)
        expectEqual(clampedLow.leading, pad, "弹性留白: 负 scale 夹到 0")
        expectEqual(clampedHigh.leading, stage + pad, "弹性留白: 超过 1 的 scale 夹到 1")
    }

    // ---- OverlayControlHitTest.windowLocalRect:SwiftUI 矩形 → AppKit 窗口本地 ----
    //
    // 这套换算不能**直接转成屏幕坐标存起来** —— 窗口一移动,SwiftUI 布局没变、
    // PreferenceKey 不重发,存的屏幕坐标就还停在旧位置,按钮和热区当场失效。
    // 只存窗口本地坐标,判定时把鼠标点转进来。
    do {
        let H = OverlayControlHitTest.self
        // y 翻转:SwiftUI 的 y 从顶部往下,AppKit 从底部往上
        expectEqual(H.windowLocalRect(swiftUI: CGRect(x: 10, y: 0, width: 30, height: 20), windowHeight: 100),
                    CGRect(x: 10, y: 80, width: 30, height: 20), "窗口本地: 贴顶的矩形翻到贴顶(y=80)")
        expectEqual(H.windowLocalRect(swiftUI: CGRect(x: 10, y: 80, width: 30, height: 20), windowHeight: 100),
                    CGRect(x: 10, y: 0, width: 30, height: 20), "窗口本地: 贴底的矩形翻到 y=0")
        // x 和尺寸不动
        expectEqual(H.windowLocalRect(swiftUI: CGRect(x: 7, y: 30, width: 13, height: 5), windowHeight: 60).minX,
                    7, "窗口本地: x 不变")
        expectEqual(H.windowLocalRect(swiftUI: CGRect(x: 7, y: 30, width: 13, height: 5), windowHeight: 60).width,
                    13, "窗口本地: 宽不变")
        // 翻两次回到原处 —— 换算是自逆的
        do {
            let a = CGRect(x: 4, y: 12, width: 20, height: 8)
            let once = H.windowLocalRect(swiftUI: a, windowHeight: 50)
            expectEqual(H.windowLocalRect(swiftUI: once, windowHeight: 50), a, "窗口本地: 翻两次回到原处")
        }
    }

    // ---- OverlayRowPlan:一帧里各行显示什么、动不动、怎么动 ----
    //
    // 真值表。改判据之前先看这张表:每一格都是真机上踩过的 —— 滚完跳回开头、下一句跟着滚、
    // 前奏首句读音没对齐、示例行拿不到时间轴。
    do {
        func plan(_ o: OverlayLineOverflow, line: Bool = true, words: Bool = true, groups: Bool = false,
                  preview: Bool = false, timing: Bool = true, roma: Bool = true, nextGroups: Bool = false) -> P.Plan {
            P.resolve(.init(overflow: o, hasLine: line, lineHasWords: words, lineHasWordGroups: groups,
                            lineRomanization: "cur-roma", lineTranslation: "cur-tr",
                            isPreviewLine: preview, hasTimingWindow: timing,
                            showRomanization: roma, showTranslation: true, showNextLinePreview: true,
                            nextText: "next", nextRomanization: "next-roma", nextTranslation: "next-tr",
                            nextHasWordGroups: nextGroups))
        }
        func row(_ t: String, _ m: P.Motion) -> P.Row { P.Row(text: t, motion: m) }

        // 换行模式:什么都不滚。
        let wrap = plan(.wrap)
        expectEqual(wrap.main, .wrap, "行排版: 换行模式主行折行")
        expectEqual(wrap.romanization, row("cur-roma", .wrap), "行排版: 换行模式罗马音折行")
        expectEqual(wrap.translation, row("cur-tr", .wrap), "行排版: 换行模式译文折行")
        expectEqual(wrap.next, row("next", .wrap), "行排版: 换行模式下一句折行")

        // 滚动模式 + 带逐字 + 有时间窗口:主行跟唱,当前行副行按时长配速,下一句不动。
        let follow = plan(.scroll)
        expectEqual(follow.main, .follow, "行排版: 带逐字的当前行跟唱滚动")
        expectEqual(follow.romanization, row("cur-roma", .paced), "行排版: 当前行罗马音按时长配速")
        expectEqual(follow.translation, row("cur-tr", .paced), "行排版: 当前行译文按时长配速")
        expectEqual(follow.next, row("next", .still), "行排版: 下一句还没唱,滚动模式下不动")

        // 没有逐字:有时间窗口按时长配速,没有就退回固定速度跑马灯。
        expectEqual(plan(.scroll, words: false).main, .paced, "行排版: 没有逐字的主行按时长配速")
        let noTiming = plan(.scroll, words: false, timing: false)
        expectEqual(noTiming.main, .marquee, "行排版: 拿不到时间窗口时主行退回固定速度")
        expectEqual(noTiming.translation, row("cur-tr", .marquee), "行排版: 拿不到时间窗口时副行退回固定速度")

        // 设置页示例行没有时间轴:哪怕协调器那边有窗口(真实在播的那首)也不能拿来配速。
        let preview = plan(.scroll, words: false, preview: true)
        expectEqual(preview.main, .marquee, "行排版: 示例行不按真实歌曲的窗口配速")
        expectEqual(preview.romanization?.motion, .marquee, "行排版: 示例行的副行同样退回固定速度")

        // 没有当前行(前奏 / 间奏「•••」):下方那几行是接下来那句,滚动模式下全都不动。
        let gap = plan(.scroll, line: false)
        expectEqual(gap.main, nil, "行排版: 间奏没有主行")
        expectEqual(gap.romanization, row("next-roma", .still), "行排版: 间奏里显示接下来那句的罗马音,不动")
        expectEqual(gap.translation, row("next-tr", .still), "行排版: 间奏里显示接下来那句的译文,不动")
        expectEqual(gap.next, row("next", .still), "行排版: 间奏里的下一句不动")
        expectEqual(plan(.wrap, line: false).romanization, row("next-roma", .wrap), "行排版: 换行模式间奏照旧折行")

        // 逐词罗马音:当前行分得出词组就标在每个词底下,整行罗马音那一行不出现。
        let perWord = plan(.scroll, groups: true)
        expectEqual(perWord.perWordRomanization, true, "行排版: 当前行分得出词组就逐词标")
        expectEqual(perWord.romanization == nil, true, "行排版: 逐词标时整行罗马音让位")
        // 间奏里接下来那句分得出词组:同样逐词标在它底下。
        let gapPerWord = plan(.scroll, line: false, nextGroups: true)
        expectEqual(gapPerWord.nextPerWordRomanization, true, "行排版: 前奏首句分得出词组就逐词标")
        expectEqual(gapPerWord.romanization == nil, true, "行排版: 前奏首句逐词标时整行罗马音让位")
        // 唱着时的下一句预览也逐词标,开唱那一刻各列不挪位;当前行的整行罗马音不受它影响。
        let nextPerWord = plan(.scroll, nextGroups: true)
        expectEqual(nextPerWord.nextPerWordRomanization, true, "行排版: 唱着时下一句预览分得出词组也逐词标")
        expectEqual(nextPerWord.romanization, row("cur-roma", .paced), "行排版: 下一句逐词标时当前行的整行罗马音照旧")
        expectEqual(plan(.scroll, roma: false, nextGroups: true).nextPerWordRomanization, false,
                    "行排版: 罗马音关掉下一句预览也不逐词标")

        // 开关关掉就不出现。
        let romaOff = plan(.scroll, groups: true, roma: false)
        expectEqual(romaOff.romanization == nil && !romaOff.perWordRomanization, true, "行排版: 罗马音关掉哪儿都不出现")
        expectEqual(plan(.scroll, line: false, roma: false, nextGroups: true).nextPerWordRomanization, false,
                    "行排版: 罗马音关掉前奏首句也不逐词标")
        let nextOff = P.resolve(.init(overflow: .scroll, hasLine: true, showNextLinePreview: false, nextText: "next"))
        expectEqual(nextOff.next == nil, true, "行排版: 双行关掉没有下一句")
        let noNext = P.resolve(.init(overflow: .scroll, hasLine: true, showNextLinePreview: true, nextText: nil))
        expectEqual(noNext.next == nil, true, "行排版: 没有下一句就不出这一行")
        // 当前行自己没有罗马音时不借用下一句的(只有没有当前行时才用接下来那句的)。
        let curNoRoma = P.resolve(.init(overflow: .scroll, hasLine: true, lineRomanization: nil,
                                        showRomanization: true, nextRomanization: "next-roma"))
        expectEqual(curNoRoma.romanization == nil, true, "行排版: 当前行没有罗马音时不借下一句的")

        // 「下一句」开关 × 有没有当前行 × 接下来那句分不分得出词组 × 注音位置(04 章决策 133)。
        // 前奏 / 间奏(没有当前行)时下面几行全是接下来那句的:「下一句」关着就只剩「•••」,读音、译文都不提前出来。
        for nextOn in [true, false] {
            for hasLine in [true, false] {
                for nextGroups in [true, false] {
                    for position in [PerWordReadingPosition.above, .below] {
                        let r = P.resolve(.init(overflow: .scroll, hasLine: hasLine, lineHasWords: true,
                                                lineRomanization: "cur-roma", lineTranslation: "cur-tr",
                                                showRomanization: true, showTranslation: true,
                                                showNextLinePreview: nextOn,
                                                nextText: "next", nextRomanization: "next-roma", nextTranslation: "next-tr",
                                                nextHasWordGroups: nextGroups, readingPosition: position))
                        let tag = "next=\(nextOn) line=\(hasLine) groups=\(nextGroups) \(position)"
                        let roma: String? = hasLine ? "cur-roma" : (nextOn && !nextGroups ? "next-roma" : nil)
                        let tr: String? = hasLine ? "cur-tr" : (nextOn ? "next-tr" : nil)
                        expectEqual(r.romanization?.text, roma, "行排版: 整行罗马音 \(tag)")
                        expectEqual(r.translation?.text, tr, "行排版: 译文 \(tag)")
                        expectEqual(r.next?.text, nextOn ? "next" : nil, "行排版: 下一句 \(tag)")
                        expectEqual(r.nextPerWordRomanization, nextOn && nextGroups, "行排版: 下一句逐词读音 \(tag)")
                        expectEqual(r.romanizationAbove, roma != nil && position == .above,
                                    "行排版: 整行罗马音跟「注音位置」走 \(tag)")
                    }
                }
            }
        }
        expectEqual(P.resolve(.init(overflow: .scroll, hasLine: true, lineRomanization: "cur-roma",
                                    showRomanization: true)).romanizationAbove, false,
                    "行排版: 注音位置默认下方")
    }

    // ---- OverlayRowLayout:图层行的横向排版(字的起止、读音落点、长图总宽) ----
    //
    // 字宽按「字数 × 10」、读音按「字数 × 6」测,每个数都能手算。
    do {
        func w(_ t: String) -> SyncedLyricWord { SyncedLyricWord(text: t, startMs: 0, durationMs: 100) }
        let main: (String) -> CGFloat = { CGFloat($0.count) * 10 }
        let roma: (String) -> CGFloat = { CGFloat($0.count) * 6 }
        let pad = OverlayRowLayout.romaSidePadding

        // 一行字:逐个紧挨着排,左右各一份 inset。
        let plain = OverlayRowLayout.layOut(words: [w("你"), w("好吗")], groups: nil, inset: 3, measureMain: main, measureRoma: roma)
        expectEqual(plain.wordStartXs, [3, 13], "图层排版: 字从 inset 起逐个紧挨")
        expectEqual(plain.wordEndXs, [13, 33], "图层排版: 每个字的右缘")
        expectEqual(plain.boxWidth, 36, "图层排版: 总宽 = 字宽之和 + 两侧 inset")
        expectEqual(plain.romaPlacements.isEmpty, true, "图层排版: 没开逐词罗马音就没有读音")

        // 逐词罗马音:读音比字宽时列宽取读音 + 两侧留白,读音从列首 + 留白起画。
        let g1 = SyncedLyricWordGroup(id: 0, words: [w("痛")], romanization: "tung3")   // 字 10,读音 30+4
        let g2 = SyncedLyricWordGroup(id: 1, words: [w("到没")], romanization: "d")      // 字 20,读音 6+4
        let grouped = OverlayRowLayout.layOut(words: [], groups: [g1, g2], inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(grouped.wordStartXs, [0, 30 + 2 * pad], "图层排版: 下一组从上一列的列宽之后起")
        expectEqual(grouped.romaPlacements, [OverlayRowLayout.RomaPlacement(x: pad, text: "tung3"),
                                             OverlayRowLayout.RomaPlacement(x: 30 + 2 * pad + pad, text: "d")],
                    "图层排版: 读音从各自列首 + 留白起画")
        expectEqual(grouped.boxWidth, 30 + 2 * pad + 20, "图层排版: 字比读音宽时列宽取字宽")
        expectEqual(grouped.flatWords.map(\.text), ["痛", "到没"], "图层排版: 摊平的字保持排版顺序")
        expectEqual(plain.fillEndXs, plain.wordEndXs, "图层排版: 没有读音时填色右缘就是字的右缘")
        expectEqual(grouped.fillEndXs, [30 + 2 * pad, 30 + 2 * pad + 20],
                    "图层排版: 填色右缘延到列尾,读音比字宽的那组唱完时读音也填满(每行最后一组同理)")
        let twoWords = OverlayRowLayout.layOut(words: [], groups: [SyncedLyricWordGroup(id: 0, words: [w("心"), w("の")], romanization: "kokorono")],
                                inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(twoWords.fillEndXs, [10, 48 + 2 * pad], "图层排版: 一组几个字时只有最后一个字的右缘延到列尾")

        // 没有读音的组(混语言行里的英文词)按一个空格占位,不画读音、列宽照样算留白。
        let bare = SyncedLyricWordGroup(id: 0, words: [w("a")], romanization: nil)   // 字 10,占位 6+4
        let noRoma = OverlayRowLayout.layOut(words: [], groups: [bare, g1], inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(noRoma.romaPlacements.map(\.text), ["tung3"], "图层排版: 没有读音的组不画读音")
        expectEqual(noRoma.wordStartXs[1], max(10, 6 + 2 * pad), "图层排版: 没有读音的组按空格占位算列宽")

        // 相邻两组读音之间至少隔两份留白,不会首尾相接读成一串。
        let tight = OverlayRowLayout.layOut(words: [], groups: [g1, SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")],
                             inset: 0, measureMain: main, measureRoma: roma)
        let firstEnd = tight.romaPlacements[0].x + roma("tung3")
        expectEqual(tight.romaPlacements[1].x - firstEnd, 2 * pad, "图层排版: 相邻读音之间隔两份留白")

        // 组末尾带空白(词与词之间的空格)时读音后面再让出这段空白,读音比字宽的组不会吃掉词间的空格。
        let spaced = SyncedLyricWordGroup(id: 0, words: [w("면 ")], romanization: "myeon")   // 字 20,读音 30+4,空白 10
        let afterSpace = OverlayRowLayout.layOut(words: [], groups: [spaced, SyncedLyricWordGroup(id: 1, words: [w("끝")], romanization: "kkeu")],
                                  inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(afterSpace.wordStartXs[1], 30 + 2 * pad + 10, "图层排版: 组末尾的空格让在读音后面,词间的空格不被读音吃掉")
        expectEqual(OverlayRowLayout.columnWidth(main: 40, roma: 10, trailingSpace: 10), 40, "图层排版: 字比读音 + 空格宽时列宽仍取字宽")
        expectEqual(OverlayRowLayout.trailingWhitespace(of: [w("가"), w("나 ")]), " ", "图层排版: 组末尾的空白取整组的最后一段")
        expectEqual(OverlayRowLayout.trailingWhitespace(of: [w("가 "), w("나")]), "", "图层排版: 组中间的空白不算")

        // 描边开着:每侧再让一份描边外扩,描边之外看到的字缝跟不描边时一样宽。
        let stroke: CGFloat = 2.4
        expectEqual(OverlayRowLayout.romaSidePadding(strokeInset: 0), pad, "图层排版: 不描边时留白就是基础值")
        expectEqual(OverlayRowLayout.romaSidePadding(strokeInset: stroke), pad + stroke, "图层排版: 描边时每侧多让一份描边外扩")
        let stroked = OverlayRowLayout.layOut(words: [], groups: [g1, SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")],
                               inset: 0, strokeInset: stroke, measureMain: main, measureRoma: roma)
        let strokedGap = stroked.romaPlacements[1].x - (stroked.romaPlacements[0].x + roma("tung3"))
        expectEqual(abs(strokedGap - 2 * stroke - 2 * pad) < 0.001, true, "图层排版: 描边时扣掉两侧描边,看得见的字缝仍是两份基础留白")
        expectEqual(abs(stroked.romaPlacements[0].x - (pad + stroke)) < 0.001, true, "图层排版: 描边时读音从列首 + 加宽后的留白起画")
    }

    // ---- 按组排读音的列宽(契约):各处都按 OverlayRowLayout.columnWidth 算;歌词窗口各列等高 ----
    do {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOf: src.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        for rel in ["lyrimuse/UI/WrappedKaraokeRows.swift", "lyrimuse/UI/LyricsLayerListRow.swift",
                    "LyrimuseCore/Lyrics/LyricsSegmenter.swift"] {
            expectEqual(sourceHas(read(rel), "OverlayRowLayout.columnWidth("), true,
                        "读音列宽(契约): \(rel) 按 OverlayRowLayout.columnWidth 算列宽")
        }
        expectEqual(sourceHas(read("lyrimuse/UI/LyricsOverlayView.swift"), "OverlayRowLayout.trailingWhitespace(of: g.words)"),
                    true, "读音列宽(契约): 前奏首句的逐词列也把组末尾的空白让在读音后面")
        expectEqual(sourceHas(read("lyrimuse/UI/LyricsLayerListRow.swift"), "units[k].mainHeight = mainTallest"), true,
                    "读音列宽(契约): 歌词窗口各列字那一格等高,读音对成一条线")
    }

    // ---- OverlayRowSpacing:读音 / 译文 / 下一句各自离上一行多远 ----
    do {
        expectEqual(OverlayRowSpacing.defaultValue, 4, "行间距: 默认 4pt,跟卡片里各行原来的间距一样")
        expectEqual(OverlayRowSpacing.range.contains(OverlayRowSpacing.defaultValue) && OverlayRowSpacing.romanizationRange.contains(OverlayRowSpacing.defaultValue), true,
                    "行间距: 默认值落在两种范围里")
        expectEqual(OverlayRowSpacing.range.lowerBound < 0 && OverlayRowSpacing.romanizationRange.lowerBound < 0, true,
                    "行间距: 两种范围都能调成负的(比默认更紧)")
        expectEqual(OverlayRowSpacing.romanizationRange.lowerBound > OverlayRowSpacing.range.lowerBound, true,
                    "行间距: 读音下限比译文 / 下一句高(逐词读音再往上会压到主行的描边)")
        expectEqual(OverlayRowSpacing.clamped(-30, to: OverlayRowSpacing.range), OverlayRowSpacing.range.lowerBound, "行间距: 低于下限夹回下限")
        expectEqual(OverlayRowSpacing.clamped(99, to: OverlayRowSpacing.range), OverlayRowSpacing.range.upperBound, "行间距: 高于上限夹回上限")
        expectEqual(OverlayRowSpacing.clamped(.nan, to: OverlayRowSpacing.range), OverlayRowSpacing.defaultValue, "行间距: 读到 nan 按默认值")
        expectEqual(OverlayRowSpacing.clamped(.infinity, to: OverlayRowSpacing.range), OverlayRowSpacing.defaultValue, "行间距: 读到无穷按默认值")
        // 逐词读音按设置值比默认值多出的那一截挪:默认值下不动,跟整行读音挪同样的量。
        expectEqual(OverlayRowSpacing.perWordReadingGap(OverlayRowSpacing.defaultValue), 0, "行间距: 默认值下逐词读音紧贴主行、排版不变")
        expectEqual(OverlayRowSpacing.perWordReadingGap(10), 6, "行间距: 调大 6pt,逐词读音往下挪 6pt")
        expectEqual(OverlayRowSpacing.perWordReadingGap(-20), CGFloat(OverlayRowSpacing.romanizationRange.lowerBound - OverlayRowSpacing.defaultValue),
                    "行间距: 逐词读音的偏移也夹在读音范围里")
        // 三项一组:构造和按项改值都夹回各自的范围。
        let clampedSet = OverlayRowSpacing.Values(romanization: -30, translation: 99, nextLine: 6)
        expectEqual([clampedSet.romanization, clampedSet.translation, clampedSet.nextLine],
                    [OverlayRowSpacing.romanizationRange.lowerBound, OverlayRowSpacing.range.upperBound, 6], "行间距: 一组三项各自夹回自己的范围")
        var edited = OverlayRowSpacing.Values.standard
        edited[.translation] = -100
        expectEqual(edited[.translation], OverlayRowSpacing.range.lowerBound, "行间距: 按项改值也夹回范围")
        expectEqual([edited[.romanization], edited[.nextLine]], [OverlayRowSpacing.defaultValue, OverlayRowSpacing.defaultValue],
                    "行间距: 改一项不动另外两项")
        expectEqual(OverlayRowSpacing.Values.standard.perWordReadingGap, 0, "行间距: 默认一组的逐词读音偏移为 0")
        expectEqual(OverlayRowSpacing.Item.romanization.range, OverlayRowSpacing.romanizationRange, "行间距: 读音那一项用读音的范围")
        expectEqual(OverlayRowSpacing.Item.nextLine.range, OverlayRowSpacing.range, "行间距: 下一句那一项用通用范围")
        // 「下一句」那一行:紧挨着圆点、读音带,或它自己顶上是读音时负值夹到 0;都不是时原样(两行字之间的负间距照用)。
        // 不小于 0 的值任何组合都原样:没调成负的人排版不变。见 04 章决策 123。
        let dotsValues = Array(stride(from: OverlayRowSpacing.range.lowerBound, through: OverlayRowSpacing.range.upperBound, by: 0.5))
        let flags = [false, true]
        var nextLineBad: [String] = []
        for dots in flags { for band in flags { for top in flags { for v in dotsValues {
            let got = OverlayRowSpacing.spacing(nextLine: v, belowIntroDots: dots, belowReadings: band, readingsOnTop: top)
            let want = (dots || band || top) ? max(v, 0) : v
            if got != want { nextLineBad.append("\(dots)/\(band)/\(top) \(v) → \(got)") }
        } } } }
        expectEqual(nextLineBad, [], "行间距: 下一句紧挨圆点 / 读音带、或顶上是读音时负值夹到 0,其余原样")
        expectEqual([OverlayRowSpacing.spacing(nextLine: -8, belowIntroDots: false, belowReadings: false, readingsOnTop: false),
                     OverlayRowSpacing.spacing(nextLine: -8, belowIntroDots: true, belowReadings: false, readingsOnTop: false),
                     OverlayRowSpacing.spacing(nextLine: -8, belowIntroDots: false, belowReadings: true, readingsOnTop: false),
                     OverlayRowSpacing.spacing(nextLine: -8, belowIntroDots: false, belowReadings: false, readingsOnTop: true),
                     OverlayRowSpacing.spacing(nextLine: 4, belowIntroDots: true, belowReadings: true, readingsOnTop: true)],
                    [-8, 0, 0, 0, 4], "行间距: 下一句的四种边各自生效,正值原样")
        // 换句动画两格之间:下一格里没画「下一句」时负值夹到 0(前奏时下一格顶上是紧跟圆点的读音 / 译文,平时下一格是空的)。
        expectEqual([OverlayRowSpacing.spacing(lineChangeStage: -8, nextLineDrawn: false), OverlayRowSpacing.spacing(lineChangeStage: -0.5, nextLineDrawn: false),
                     OverlayRowSpacing.spacing(lineChangeStage: 4, nextLineDrawn: false), OverlayRowSpacing.spacing(lineChangeStage: 20, nextLineDrawn: false),
                     OverlayRowSpacing.spacing(lineChangeStage: -8, nextLineDrawn: true), OverlayRowSpacing.spacing(lineChangeStage: 4, nextLineDrawn: true)],
                    [0, 0, 4, 20, -8, 4], "行间距: 换句动画下一格没画「下一句」时两格间距负值夹到 0,画着时照传进来的值")
        // 上下交替两格(04 章决策 98、100):两格都留出这一对句子里任一句带的读音行 / 译文行,没带的那一格画同高的占位行。
        // 间距只能看这一行位上画不画东西:哪一格是真行、哪一格是占位行一换,两格就不一样高,换句时另一格上下跳(见 04 章决策 124)。
        // 一句的三种读音(逐词、整行、没有)× 有无译文。
        let slotLines = [false, true].flatMap { tr in
            [Slot(perWordReadings: true, readingRow: false, translationRow: tr),
             Slot(perWordReadings: false, readingRow: true, translationRow: tr),
             Slot(perWordReadings: false, readingRow: false, translationRow: tr)]
        }
        let altValues = [-8.0, 0, 6].flatMap { tr in [-8.0, 0, 6].map { OverlayRowSpacing.Values(romanization: 0, translation: tr, nextLine: $0) } }
        // 一格的高:主行(逐词读音那一块更高)+ 留着的读音行 + 留着的译文行(真行和占位行一样高)。
        func slotHeight(_ slot: Slot, pair: (Slot, Slot), translationGap: Double, values: OverlayRowSpacing.Values) -> Double {
            let reading = pair.0.readingRow || pair.1.readingRow
            let translation = pair.0.translationRow || pair.1.translationRow
            return (slot.perWordReadings ? 58 : 41) + (reading ? values.romanization + 19 : 0)
                + (translation ? translationGap + 21 : 0)
        }
        var altBad: [String] = []
        var altSeen: [String: OverlayRowSpacing.AlternateSlotSpacing] = [:]
        for position in [PerWordReadingPosition.below, .above] { for values in altValues {
            for current in slotLines { for next in slotLines {
                let got = OverlayRowSpacing.alternateSlots(current: current, next: next, values: values, readingPosition: position)
                let reading = current.readingRow || next.readingRow
                let translation = current.translationRow || next.translationRow
                let tag = "\(position) tr\(values.translation) nx\(values.nextLine) \(current) / \(next)"
                // 同一对保留标记、同样的逐词读音,换哪一格是真行结果都一样。
                let key = "\(position) \(values) \(current.perWordReadings) \(next.perWordReadings) \(reading) \(translation)"
                if let seen = altSeen[key], seen != got { altBad.append("真行 / 占位换了间距就变: " + tag) }
                altSeen[key] = got
                if current.perWordReadings == next.perWordReadings, got.currentTranslation != got.nextTranslation {
                    altBad.append("两格行结构一样、译文间距不一样: " + tag)
                }
                // 不压到读音上:读音行(真行或占位)下面的译文、最后是读音带的那一格下面、顶上是读音的那一格。读音行跟「注音位置」
                // 排在原文下面或上面:上面时译文紧跟原文,两格之间下面那一格顶上是读音行。
                if reading, position == .below, min(got.currentTranslation, got.nextTranslation) < 0 {
                    altBad.append("译文压到读音行上: " + tag)
                }
                if reading, position == .above, min(got.gapBelowCurrent, got.gapBelowNext) < 0 {
                    altBad.append("顶上是读音行的那一格被压: " + tag)
                }
                if !reading, current.perWordReadings, position == .below, got.currentTranslation < 0 {
                    altBad.append("当前句译文压到逐词读音上: " + tag)
                }
                if !translation, (reading || current.perWordReadings) && position == .below, got.gapBelowCurrent < 0 {
                    altBad.append("下一格压到当前句的读音带上: " + tag)
                }
                if next.perWordReadings, position == .above, got.gapBelowCurrent < 0 { altBad.append("下一句顶上的读音被压: " + tag) }
                // 哪儿都没有读音时原样。
                if !reading, !current.perWordReadings, !next.perWordReadings,
                   got != OverlayRowSpacing.AlternateSlotSpacing(currentTranslation: values.translation, nextTranslation: values.translation,
                                                 gapBelowCurrent: values.nextLine, gapBelowNext: values.nextLine) {
                    altBad.append("没有读音也改了间距: " + tag)
                }
            } }
            // 换句:A 唱时 A 在上、B 在下;换到 B 唱,B 留在下面那一格,上面那一格换成 C(反过来 B 在上也一样)。两对的保留标记一样、
            // A 和 C 的逐词读音一样时,B 离卡片上沿(或下沿)的距离不变。
            for a in slotLines { for b in slotLines { for c in slotLines
            where a.perWordReadings == c.perWordReadings
                && (a.readingRow || b.readingRow) == (b.readingRow || c.readingRow)
                && (a.translationRow || b.translationRow) == (b.translationRow || c.translationRow) {
                let before = OverlayRowSpacing.alternateSlots(current: a, next: b, values: values, readingPosition: position)
                let after = OverlayRowSpacing.alternateSlots(current: b, next: c, values: values, readingPosition: position)
                let fromTop = (slotHeight(a, pair: (a, b), translationGap: before.currentTranslation, values: values)
                                   + before.gapBelowCurrent,
                               slotHeight(c, pair: (b, c), translationGap: after.nextTranslation, values: values)
                                   + after.gapBelowNext)
                if fromTop.0 != fromTop.1 {
                    altBad.append("换句时下面那一格挪了 \(fromTop.1 - fromTop.0): \(position) \(values) \(a) \(b) \(c)")
                }
                let fromBottom = (before.gapBelowNext + slotHeight(a, pair: (a, b), translationGap: before.currentTranslation,
                                                                   values: values),
                                  after.gapBelowCurrent + slotHeight(c, pair: (b, c), translationGap: after.nextTranslation,
                                                                     values: values))
                if fromBottom.0 != fromBottom.1 {
                    altBad.append("换句时上面那一格挪了 \(fromBottom.1 - fromBottom.0): \(position) \(values) \(a) \(b) \(c)")
                }
                // 留在原格的 B 自己那一格也一样高:卡片竖直居中或锚在 B 那一侧时,B 的位置取决于它自己的高。
                let stayed = (slotHeight(b, pair: (a, b), translationGap: before.nextTranslation, values: values),
                              slotHeight(b, pair: (b, c), translationGap: after.currentTranslation, values: values))
                if stayed.0 != stayed.1 {
                    altBad.append("换句时留在原格那一句的格高变了 \(stayed.1 - stayed.0): \(position) \(values) \(a) \(b) \(c)")
                }
            } } }
        } }
        expectEqual(altBad, [], "行间距: 上下交替两格按这一对句子的保留标记算间距,真行和占位行一样,换句时另一格不挪、不压到读音上")
        // 04 章决策 124 那个例子:整行读音、译文间距 −8,当前句没译文、下一句有译文,两格的译文行(一格占位、一格真行)都夹到 0。
        let wholeLine = OverlayRowSpacing.alternateSlots(current: Slot(perWordReadings: false, readingRow: true, translationRow: false),
                                         next: Slot(perWordReadings: false, readingRow: true, translationRow: true),
                                         values: OverlayRowSpacing.Values(romanization: 0, translation: -8, nextLine: -8), readingPosition: .below)
        expectEqual([wholeLine.currentTranslation, wholeLine.nextTranslation, wholeLine.gapBelowCurrent, wholeLine.gapBelowNext],
                    [0, 0, -8, -8], "行间距: 上下交替整行读音下面的译文占位行跟真行一样夹到 0,两格之间隔着译文行、照设置值")
        // 一句带读音、一句不带,都没译文:上面那一格最后是读音行(真行或占位)时两格之间都夹到 0。
        let readingOnly = OverlayRowSpacing.alternateSlots(current: Slot(perWordReadings: false, readingRow: false, translationRow: false),
                                           next: Slot(perWordReadings: false, readingRow: true, translationRow: false),
                                           values: OverlayRowSpacing.Values(romanization: 0, translation: -8, nextLine: -8), readingPosition: .below)
        expectEqual([readingOnly.gapBelowCurrent, readingOnly.gapBelowNext], [0, 0],
                    "行间距: 上下交替读音占位行下面跟真读音行下面一样夹到 0")
        // 「注音位置」选上方:整行读音排在原文上面,译文紧跟原文照设置值;两格之间下面那一格顶上是读音行(真行或占位),夹到 0(04 章决策 133)。
        let wholeLineAbove = OverlayRowSpacing.alternateSlots(current: Slot(perWordReadings: false, readingRow: true, translationRow: false),
                                              next: Slot(perWordReadings: false, readingRow: true, translationRow: true),
                                              values: OverlayRowSpacing.Values(romanization: 0, translation: -8, nextLine: -8),
                                              readingPosition: .above)
        expectEqual([wholeLineAbove.currentTranslation, wholeLineAbove.nextTranslation, wholeLineAbove.gapBelowCurrent,
                     wholeLineAbove.gapBelowNext], [-8, -8, 0, 0],
                    "行间距: 上下交替读音在上方时译文照设置值,两格之间顶上是读音行、夹到 0")
        let plainAbove = OverlayRowSpacing.alternateSlots(current: Slot(perWordReadings: false, readingRow: false, translationRow: true),
                                          next: Slot(perWordReadings: false, readingRow: false, translationRow: true),
                                          values: OverlayRowSpacing.Values(romanization: 0, translation: -8, nextLine: -8),
                                          readingPosition: .above)
        expectEqual([plainAbove.gapBelowCurrent, plainAbove.gapBelowNext], [-8, -8],
                    "行间距: 上下交替读音在上方、两句都没读音时两格之间照设置值")
        // 图层行一行字的高度:位图、换行模式行距、滚动模式行框三处共用。
        expectEqual(OverlayRowLayout.blockHeight(main: 43, roma: nil, romaGap: 6), 43, "行间距: 没有逐词读音时行高只有主行,读音间距不起作用")
        expectEqual(OverlayRowLayout.blockHeight(main: 43, roma: 26), 69, "行间距: 逐词读音默认紧贴主行")
        expectEqual(OverlayRowLayout.blockHeight(main: 43, roma: 26, romaGap: 6), 75, "行间距: 读音间距加进行高")
        expectEqual(OverlayRowLayout.blockHeight(main: 43, roma: 26, romaGap: -8), 61, "行间距: 负的读音间距让行高变矮")
        // 下一句逐词列的字格、读音格:换句动画按块顶对齐、按下一句比例缩放起步,字和读音离列顶都要是图层行里那段距离 × 比例,
        // 起步那一帧不竖直错开(04 章决策 125、128)。期望值按图层行的排法直接写:字格 43;上方 = 读音格、间距、字格,下方 =
        // 字格、间距、读音格;读音画在自己那一格底上方 1pt。间距不小于 −8、读音格不小于 15,上方档不会夹。
        var upcomingBad: [String] = []
        let mainCell: CGFloat = 43
        for reading in [15.0, 17, 21, 24] as [CGFloat] { for gap in stride(from: CGFloat(-8), through: 20, by: 2) {
            for scale in [0.4, 0.7, 0.85, 1] as [CGFloat] {
                func near(_ a: CGFloat?, _ b: CGFloat) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
                let up = OverlayRowLayout.upcomingReadingCell(position: .above, mainHeight: mainCell, readingHeight: reading, gap: gap, scale: scale)
                if !near(up.height + up.gap, (reading + gap) * scale) || !near(up.height - up.bottomInset, (reading - 1) * scale)
                    || !near(up.height, reading * scale) || up.mainHeight != nil {
                    upcomingBad.append("上方 \(reading)/\(gap)/\(scale) → \(up)")
                }
                let down = OverlayRowLayout.upcomingReadingCell(position: .below, mainHeight: mainCell, readingHeight: reading, gap: gap, scale: scale)
                let readingTop = down.mainHeight.map { $0 + down.gap }
                if !near(down.mainHeight, mainCell * scale) || !near(readingTop, (mainCell + gap) * scale)
                    || !near(readingTop.map { $0 + down.height - down.bottomInset }, (mainCell + gap + reading - 1) * scale)
                    || !near(readingTop.map { $0 + down.height }, (mainCell + gap + reading) * scale)
                    || !near(down.height, reading * scale) {
                    upcomingBad.append("下方 \(reading)/\(gap)/\(scale) → \(down)")
                }
            }
        } }
        expectEqual(upcomingBad, [], "行间距: 下一句逐词列的字格、读音格和间距是图层行那一段按下一句比例缩小,上方、下方两档")
        expectEqual([OverlayRowLayout.upcomingReadingCell(position: .above, mainHeight: 43, readingHeight: 17, gap: 16, scale: 0.5),
                     OverlayRowLayout.upcomingReadingCell(position: .below, mainHeight: 43, readingHeight: 17, gap: 16, scale: 0.5),
                     OverlayRowLayout.upcomingReadingCell(position: .below, mainHeight: 40, readingHeight: 20, gap: -4, scale: 0.75)],
                    [OverlayRowLayout.UpcomingReadingCell(height: 8.5, bottomInset: 0.5, gap: 8),
                     OverlayRowLayout.UpcomingReadingCell(height: 8.5, bottomInset: 0.5, gap: 8, mainHeight: 21.5),
                     OverlayRowLayout.UpcomingReadingCell(height: 15, bottomInset: 0.75, gap: -3, mainHeight: 30)],
                    "行间距: 下一句逐词列格子的样例(上方 17/16/0.5、下方 17/16/0.5、下方 20/−4/0.75)")
    }

    // ---- 图层行的倍率回调(契约):SwiftUI 做几何动画时每帧都会调,只在倍率真变了时重画(04 章决策 53) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let row = (try? String(contentsOf: ui.appendingPathComponent("OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        let marker = "override func viewDidChangeBackingProperties() {"
        let callback = sourceBody(marker, in: row)
        expectEqual(callback.isEmpty, false, "倍率回调(契约): 找得到图层行的 viewDidChangeBackingProperties")
        let guardRange = callback.range(of: "guard let spec, bitmapScale != imageScale else { return }")
        let rebuildRange = callback.range(of: "rebuildImages(spec: spec)")
        expectEqual(guardRange != nil && rebuildRange != nil
                        && guardRange!.lowerBound < rebuildRange!.lowerBound, true,
                    "倍率回调(契约): 图层行先比倍率、相等就返回,才重画长图")
        expectEqual(sourceHas(row, "    private func adopt(_ g: OverlayRowGeometry, images: OverlayRowImages) {\n        imageScale = g.scale\n"),
                    true, "倍率回调(契约): 换上长图时记下它按哪个倍率画的")
    }

    // ---- 从右往左的句子(契约):逐词画的三条路都按 LyricTextDirection 镜像 ----
    do {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func text(_ path: String) -> String {
            (try? String(contentsOf: src.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let row = text("UI/OverlayScrollingLyricRow.swift")
        expectEqual(sourceHas(row, "let rightToLeft = spec.rightToLeft") && sourceHas(row, "rightToLeft: rightToLeft)"), true,
                    "从右往左(契约): 图层行按整行文字判方向(`LyricLayerRowSpec.rightToLeft`)")
        expectEqual(sourceHas(row, "mirrorLayer.addSublayer(contentLayer)"), true,
                    "从右往左(契约): 图层行的内容挂在镜像层下")
        expectEqual(sourceHas(row, "ctx.scaleBy(x: -1, y: 1)"), true, "从右往左(契约): 图层行逐词镜像着画")
        let list = text("UI/LyricsLayerListRow.swift")
        expectEqual(sourceHas(list, "let rightToLeft = LyricTextDirection.isRightToLeft(words.map(\\.text).joined())"), true,
                    "从右往左(契约): 歌词窗口列表行按整行文字判方向")
        expectEqual(sourceHas(list, "CGFloat(rightToLeft ? 1 - center : center) * frame.width - gradientWidth / 2"), true,
                    "从右往左(契约): 歌词窗口列表行的填色从词的右端走")
        expectEqual(sourceHas(list, "word = SyncedLyricWord(text: body, startMs: word.startMs, durationMs: word.durationMs)"), true,
                    "从右往左(契约): 歌词窗口列表行的词元素不含尾空格")
        let renderer = text("MenuBar/MenuBarMarqueeRenderer.swift")
        expectEqual(sourceHas(renderer, "guard body.count < text.count, LyricTextDirection.isRightToLeft(text)"),
                    true, "从右往左(契约): 量宽把从右往左的尾空格补回来")
        let bar = text("MenuBar/MenuBarScrollingLabel.swift")
        expectEqual(sourceHas(bar, "rightToLeft = LyricTextDirection.isRightToLeft(plan.text)"), true,
                    "从右往左(契约): 菜单栏按整句判方向")
        expectEqual(sourceHas(bar, "mirrorLayer.addSublayer(contentLayer)"), true,
                    "从右往左(契约): 菜单栏的滚动内容挂在镜像层下")
        expectEqual(sourceHas(bar, "case .leading, .automatic: alignedX = rightToLeft ? slack.rounded() : 0"), true,
                    "从右往左(契约): 菜单栏静止对齐翻转后仍在用户选的那一侧")
        expectEqual(sourceHas(bar, "x = rightToLeft ? slack.rounded() : 0"), true,
                    "从右往左(契约): 菜单栏副行装不下时露出句首")
        expectEqual(sourceHas(list, "return CGRect(x: mirror.mirroredMinX(f.minX, width: f.width, row: row, shift: trailingSpace(row: row)), y: f.minY,")
                        && sourceHas(list, "let mirror = rightToLeft ? WrapLayoutMath.RowMirror(rows: rows, placements: placements) : nil"), true,
                    "从右往左(契约): 歌词窗口列表按折行号镜像、折行扣掉行尾空格")
        expectEqual(sourceHas(text("UI/WrappedKaraokeRows.swift"), "if geo.rightToLeft { indent -= trailing }"), true,
                    "从右往左(契约): 悬浮歌词换行模式行尾空格从左边扣")
        let window = text("UI/LyricsWindowView.swift")
        expectEqual(sourceHas(window, ".environment(\\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)")
                        && sourceHas(window, "WrapLayout(rowAlignment: rightToLeft ? rowAlignment.mirrored : rowAlignment"), true,
                    "从右往左(契约): 歌词窗口 SwiftUI 逐词行按从右往左摆、对齐不变")
    }

    // ---- 逐词行按折行号镜像、按基线对齐(歌词窗口图层列表 / SwiftUI 版共用 WrapLayoutMath) ----
    do {
        let font = NSFont.systemFont(ofSize: 44, weight: .bold)
        func metrics(_ t: String) -> (width: CGFloat, ascent: CGFloat, height: CGFloat) {
            let attrs = LyricTypesetting.attributes([.font: font], for: t, translation: false)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: attrs))
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let w = CTLineGetTypographicBounds(line, &a, &d, &l)
            return (CGFloat(w), a, ceil(a + d + l))
        }
        func layout(_ words: [String], maxWidth: CGFloat, baselines: Bool) -> (rows: [WrapLayoutMath.Row], placements: [WrapLayoutMath.Placement]) {
            let ms = words.map(metrics)
            let sizes = ms.map { CGSize(width: $0.width, height: $0.height) }
            let ascents = baselines ? ms.map(\.ascent) : nil
            var rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: maxWidth, horizontalSpacing: 0)
            if let ascents { rows = WrapLayoutMath.baselineRows(rows, sizes: sizes, ascents: ascents) }
            let placements = WrapLayoutMath.placements(rows: rows, sizes: sizes, bounds: CGRect(x: 0, y: 0, width: maxWidth, height: 10_000),
                                                       horizontalSpacing: 0, verticalSpacing: 2, rowAlignment: .leading, ascents: ascents)
            return (rows, placements)
        }
        // 希伯来行:带尾空格的词(空格落在 SF 上)和不带的行框高矮不一,同一折行的 y 不相等。
        let hebrew = ["\u{05D0}\u{05E0}\u{05D9} ", "\u{05D0}\u{05D5}\u{05D4}\u{05D1}", " \u{05D0}\u{05D5}\u{05EA}\u{05DA} ",
                      "\u{05DE}\u{05D0}\u{05D5}\u{05D3} ", "\u{05D4}\u{05D9}\u{05D5}\u{05DD}"]
        expectEqual(Set(hebrew.map { metrics($0).height }).count > 1, true, "折行镜像: 样例里真有行框高矮不一的词")
        // 整行一次双向排字后各词的视觉顺序(从右往左读):按每个词最靠左的字形排。
        let joined = hebrew.joined()
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: joined, attributes: LyricTypesetting.attributes([.font: font], for: joined, translation: false)))
        var bounds: [Int] = []
        var offset = 0
        for w in hebrew { offset += (w as NSString).length; bounds.append(offset) }
        var minX = [CGFloat](repeating: .infinity, count: hebrew.count)
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let n = CTRunGetGlyphCount(run)
            var idx = [CFIndex](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
            CTRunGetStringIndices(run, CFRange(location: 0, length: n), &idx)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
            for k in 0..<n {
                guard let w = bounds.firstIndex(where: { idx[k] < $0 }) else { continue }
                if (joined as NSString).character(at: idx[k]) != 0x20 { minX[w] = min(minX[w], pos[k].x) }
            }
        }
        let visual = hebrew.indices.sorted { minX[$0] > minX[$1] }
        for baselines in [false, true] {
            let tag = baselines ? "按基线摆" : "各自居中"
            let one = layout(hebrew, maxWidth: 10_000, baselines: baselines)
            let mirror = WrapLayoutMath.RowMirror(rows: one.rows, placements: one.placements)
            let xs = one.placements.map { mirror.mirroredMinX($0.origin.x, width: $0.size.width, row: mirror.rowOf[$0.index]) }
            expectEqual(one.placements.indices.sorted { xs[$0] > xs[$1] }.map { one.placements[$0].index }, visual,
                        "折行镜像(\(tag)): 一行时镜像后的词序等于整行双向排字的视觉顺序")
            let total = hebrew.map { metrics($0).width }.reduce(0, +)
            let two = layout(hebrew, maxWidth: total * 0.6, baselines: baselines)
            expectEqual(two.rows.count, 2, "折行镜像(\(tag)): 折成两行")
            let m2 = WrapLayoutMath.RowMirror(rows: two.rows, placements: two.placements)
            let ok = two.rows.indices.allSatisfy { r in
                let items = two.placements.filter { m2.rowOf[$0.index] == r }
                let order = items.sorted { m2.mirroredMinX($0.origin.x, width: $0.size.width, row: r)
                    > m2.mirroredMinX($1.origin.x, width: $1.size.width, row: r) }.map(\.index)
                return order == items.map(\.index).sorted()
            }
            expectEqual(ok, true, "折行镜像(\(tag)): 折行后每一行里从右往左仍是读的顺序")
        }
        // 混排的折行按基线对齐:各词基线差不超过 0.5pt。
        let mixed = [["\u{C0AC}\u{B791}\u{D574} ", "baby ", "\u{B108}\u{B9CC} ", "\u{BCF4}\u{C5EC}"],
                     ["\u{0BA8}\u{0BBE}\u{0BA9}\u{0BCD} ", "love ", "\u{0B89}\u{0BA9}\u{0BCD}\u{0BA9}\u{0BC8}"],
                     ["\u{092E}\u{0948}\u{0902} ", "tumse ", "pyaar ", "\u{0915}\u{0930}\u{0924}\u{093E}"]]
        for words in mixed {
            let ms = words.map(metrics)
            let laid = layout(words, maxWidth: 10_000, baselines: true)
            let baselines = laid.placements.map { $0.origin.y + ms[$0.index].ascent }
            let spread = (baselines.max() ?? 0) - (baselines.min() ?? 0)
            expectEqual(spread <= 0.5, true, "混排基线: \(words[0].trimmingCharacters(in: .whitespaces)) 夹英文同一折行基线差 \(spread) ≤ 0.5pt")
            let row = laid.rows[0]
            expectEqual(laid.placements.allSatisfy { $0.origin.y >= 0 && $0.origin.y + $0.size.height <= row.height + 0.001 }, true,
                        "混排基线: 行高放得下最高的上沿和最深的下沿")
        }
        // 没混排的行(各词上沿、高都一样)按基线摆跟各自居中逐位相同,行高也不变。
        for words in [["Hello ", "world ", "again"], ["\u{4F60}", "\u{597D}", "\u{4E16}", "\u{754C}"], ["\u{3053}", "\u{3093}", "\u{306B}", "\u{3061}\u{306F}"]] {
            let a = layout(words, maxWidth: 200, baselines: true), b = layout(words, maxWidth: 200, baselines: false)
            expectEqual(a.placements == b.placements && a.rows == b.rows, true, "混排基线: \(words.joined()) 不混排的行位置、行高不变")
        }
    }

    // ---- 混了两种方向的计时词:从右往左的行里按整行的方向单独排字(04 章决策 115) ----
    do {
        let font = NSFont.systemFont(ofSize: 44, weight: .bold)
        func rtlStyle() -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = .rightToLeft
            return style
        }
        // 同 App 的 `MenuBarMarqueeRenderer.wordAttributes`:排字语言,混方向的词再定成从右往左。
        func wordAttrs(_ t: String, forced: Bool) -> [NSAttributedString.Key: Any] {
            var a = LyricTypesetting.attributes([.font: font], for: t, translation: false)
            if forced { a[.paragraphStyle] = rtlStyle() }
            return a
        }
        func glyphMinX(_ line: CTLine, ranges: [Range<Int>], skip: (Int) -> Bool) -> [CGFloat] {
            var minX = [CGFloat](repeating: .infinity, count: ranges.count)
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let n = CTRunGetGlyphCount(run)
                var idx = [CFIndex](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                CTRunGetStringIndices(run, CFRange(location: 0, length: n), &idx)
                CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
                for k in 0..<n where !skip(idx[k]) {
                    if let r = ranges.firstIndex(where: { $0.contains(idx[k]) }) { minX[r] = min(minX[r], pos[k].x) }
                }
            }
            return minX
        }
        // 按空白切成小段(拉丁词、阿拉伯词各一段),记下每段在整行里的 UTF-16 范围和是不是拉丁段。
        func pieces(_ words: [String]) -> [(range: Range<Int>, word: Int, latin: Bool)] {
            var out: [(range: Range<Int>, word: Int, latin: Bool)] = []
            var offset = 0
            for (w, text) in words.enumerated() {
                var start: Int?
                var latin = true
                let units = Array(text.utf16)
                for i in 0...units.count {
                    let u = i < units.count ? units[i] : 0x20
                    if u == 0x20 {
                        if let s = start { out.append((offset + s..<offset + i, w, latin)) }
                        start = nil
                        latin = true
                    } else {
                        if start == nil { start = i }
                        if (0x0590...0x08FF).contains(Int(u)) { latin = false }
                    }
                }
                offset += text.utf16.count
            }
            return out
        }
        // 从右往左读的顺序;相邻的几段拉丁按原文顺序记(连续独立的拉丁词逐词画时词序倒过来是有意的取舍,04 章决策 73)。
        func readingOrder(_ xs: [CGFloat], _ ps: [(range: Range<Int>, word: Int, latin: Bool)]) -> [Int] {
            let visual = ps.indices.sorted { xs[$0] > xs[$1] }
            var out: [Int] = [], chunk: [Int] = []
            for i in visual {
                if ps[i].latin { chunk.append(i); continue }
                out += chunk.sorted()
                chunk = []
                out.append(i)
            }
            return out + chunk.sorted()
        }
        // 整行一次双向排字(段落方向从右往左,同菜单栏)。
        func wholeLine(_ words: [String]) -> [Int] {
            let joined = words.joined()
            let ps = pieces(words)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: joined, attributes: wordAttrs(joined, forced: true)))
            return readingOrder(glyphMinX(line, ranges: ps.map(\.range), skip: { (joined as NSString).character(at: $0) == 0x20 }), ps)
        }
        // 逐词单独排字再整行镜像(同图层行:词去掉尾空格镜像着画,整行再翻回来)。`fixed` = 混方向的词按整行方向排。
        func perWord(_ words: [String], fixed: Bool) -> [Int] {
            let lineRTL = LyricTextDirection.isRightToLeft(words.joined())
            let ps = pieces(words)
            var xs = [CGFloat](repeating: 0, count: ps.count)
            var cells: [(x: CGFloat, body: CGFloat)] = []
            var x: CGFloat = 0
            for w in words {
                let forced = fixed && LyricTextDirection.wordNeedsRightToLeftBase(w, lineRightToLeft: lineRTL)
                let a = wordAttrs(w, forced: forced)
                let body = LyricTextDirection.trimmingTrailingWhitespace(w)
                var width = (w as NSString).size(withAttributes: a).width
                if body.count < w.count, LyricTextDirection.isRightToLeft(w) || forced {
                    width += (String(w.dropFirst(body.count)) as NSString).size(withAttributes: wordAttrs(w, forced: false)).width
                }
                cells.append((x, (body as NSString).size(withAttributes: a).width))
                x += width
            }
            var offset = 0
            for (k, w) in words.enumerated() {
                let forced = fixed && LyricTextDirection.wordNeedsRightToLeftBase(w, lineRightToLeft: lineRTL)
                let body = LyricTextDirection.trimmingTrailingWhitespace(w)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: body, attributes: wordAttrs(w, forced: forced)))
                let mine = ps.indices.filter { ps[$0].word == k }
                let local = glyphMinX(line, ranges: mine.map { (ps[$0].range.lowerBound - offset)..<(ps[$0].range.upperBound - offset) },
                                      skip: { (body as NSString).character(at: $0) == 0x20 })
                for (j, i) in mine.enumerated() { xs[i] = x - cells[k].x - cells[k].body + local[j] }
                offset += w.utf16.count
            }
            return readingOrder(xs, ps)
        }
        // 缓存里真实出现的两句:拉丁词和阿拉伯词合成了一个计时词。
        let samples = [["Oui \u{063A}\u{0627} ", "\u{0628}\u{063A}\u{064A}\u{0646}\u{064A} ", "\u{0645}\u{0627}\u{062A}\u{062E}\u{0644}\u{064A}\u{0646}\u{064A}\u{0634} ",
                        "\u{0646}\u{062A}\u{064A} ", "\u{0644}\u{064A} ", "\u{062F}\u{0627}\u{064A}\u{0645}\u{0629} ", "\u{0644}\u{064A}\u{0627}"],
                       ["Eh ", "b\u{00E9}b\u{00E9} \u{062A}\u{0643}\u{0627}\u{064A}\u{0633}\u{064A} ", "\u{0639}\u{0644}\u{064A}\u{0627}"]]
        for words in samples {
            let tag = words[0].trimmingCharacters(in: .whitespaces)
            expectEqual(LyricTextDirection.isRightToLeft(words.joined()), true, "混方向的词(\(tag)): 整行判成从右往左")
            let whole = wholeLine(words)
            expectEqual(perWord(words, fixed: true), whole, "混方向的词(\(tag)): 逐词排字镜像后的读序等于整行双向排字")
            expectEqual(perWord(words, fixed: false) != whole, true, "混方向的词(\(tag)): 词按自己第一个字母排时读序是乱的(样例真能测出来)")
        }
        // 只有空白的一段定成从右往左量出来是 0:尾空格要不带段落方向单独量,不然混方向的词跟下一个词粘在一起。
        expectEqual((" " as NSString).size(withAttributes: wordAttrs(" ", forced: true)).width, 0,
                    "混方向的词: 空格定成从右往左量出来是 0(样例真能测出来)")
        expectEqual((" " as NSString).size(withAttributes: wordAttrs(" ", forced: false)).width > 0, true,
                    "混方向的词: 空格不定方向量得出宽")
        let latin = "Eh ", arabic = "\u{0639}\u{0644}\u{064A}\u{0627}"
        expectEqual(LyricTextDirection.wordNeedsRightToLeftBase(samples[0][0], lineRightToLeft: true), true,
                    "混方向的词: 从右往左的行里拉丁加阿拉伯的词按整行方向排")
        expectEqual(LyricTextDirection.wordNeedsRightToLeftBase(samples[0][0], lineRightToLeft: false), false,
                    "混方向的词: 从左往右的行不动")
        for w in [latin, "Eh, ", arabic, "\u{0639}\u{0644}\u{064A}\u{0627} ", "(\u{0661}\u{0662}) \u{0627}", "123 ", "\u{200F}"] {
            expectEqual(LyricTextDirection.wordNeedsRightToLeftBase(w, lineRightToLeft: true), false,
                        "混方向的词: 只有一种方向的词不定方向、画法不变(\(w.debugDescription))")
        }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
        func text(_ path: String) -> String { (try? String(contentsOf: src.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        let renderer = text("MenuBar/MenuBarMarqueeRenderer.swift")
        expectEqual(sourceHas(renderer, "let attrs = wordAttributes([.font: font], for: text, translation: translation, lineRightToLeft: lineRightToLeft)")
                        && sourceHas(renderer, "if LyricTextDirection.wordNeedsRightToLeftBase(text, lineRightToLeft: lineRightToLeft) {"), true,
                    "混方向的词(契约): 量宽和画字共用 wordAttributes")
        expectEqual(sourceHas(renderer, "return width + (trailing as NSString).size(withAttributes: plain).width"), true,
                    "混方向的词(契约): 尾空格不带段落方向单独量")
        expectEqual(sourceHas(text("UI/OverlayScrollingLyricRow.swift"), "let attrs = MenuBarMarqueeRenderer.wordAttributes(mainAttrs, for: w.text, translation: spec.translation,"),
                    true, "混方向的词(契约): 图层行逐词画按整行方向")
        let listText = text("UI/LyricsLayerListText.swift")
        expectEqual(sourceHas(listText, "MenuBarMarqueeRenderer.wordAttributes([.font: font, .foregroundColor: NSColor.white], for: text,")
                        && sourceHas(listText, "rightToLeftBase: LyricTextDirection.wordNeedsRightToLeftBase(text, lineRightToLeft: lineRightToLeft))"), true,
                    "混方向的词(契约): 歌词窗口图层列表的量字、剪影按整行方向,剪影缓存分开记")
        expectEqual(sourceHas(text("UI/LyricsLayerListRow.swift"), "let wordMetrics = words.map { LyricsLayerListText.metrics($0.text, font: font, lineRightToLeft: rightToLeft) }"),
                    true, "混方向的词(契约): 歌词窗口图层列表逐词量宽传整行方向")
        let window = text("UI/LyricsWindowView.swift")
        expectEqual(sourceHas(window, "private var shownText: String { rightToLeftBase ? Self.rightToLeftMark + word.text : word.text }")
                        && sourceHas(window, "rightToLeftBase: LyricTextDirection.wordNeedsRightToLeftBase(")
                        && !sourceHas(window, "Text(word.text)"), true,
                    "混方向的词(契约): 歌词窗口 SwiftUI 逐词行给混方向的词加 RLM")
        expectEqual(sourceHas(text("UI/WrappedKaraokeRows.swift"), "MenuBarMarqueeRenderer.width(of: $0.text, font: font, lineRightToLeft: rightToLeft)"),
                    true, "混方向的词(契约): 悬浮歌词换行模式量宽跟图层行同一个方向")
    }

    // ---- 整行一次画、逐折行画的段落方向跟着整行的多数(04 章决策 116) ----
    do {
        let font = NSFont.systemFont(ofSize: 16)
        // 不带段落样式整行排字(同 SwiftUI `Text`:段落方向按第一个有方向的字母判),各字的字形 x 按字符下标(UTF-16)记。
        func glyphXs(_ text: String) -> [Int: CGFloat] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            var out: [Int: CGFloat] = [:]
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let n = CTRunGetGlyphCount(run)
                var idx = [CFIndex](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                CTRunGetStringIndices(run, CFRange(location: 0, length: n), &idx)
                CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
                for k in 0..<n where out[idx[k]] == nil { out[idx[k]] = pos[k].x }
            }
            return out
        }
        // 句首的拉丁字母落在所有阿拉伯字母右边 = 段落从右往左;落在左边 = 从左往右。`prefixed`:按歌词管理的画法加方向标记。
        func startsRightOfArabic(_ text: String, prefixed: Bool) -> Bool {
            let prefix = prefixed ? LyricTextDirection.paragraphPrefix(text) : ""
            let shown = (prefix + text) as NSString
            let xs = glyphXs(shown as String)
            let first = (prefix as NSString).length
            guard let x0 = xs[first] else { return false }
            return xs.filter { (0x0600...0x06FF).contains(Int(shown.character(at: $0.key))) }.allSatisfy { $0.value < x0 }
        }
        let latinFirst = "Bitcha \u{0643}\u{0627}\u{062A}\u{0645}\u{0648}\u{062A} \u{0639}\u{0627}\u{0644}\u{0644}\u{0648}\u{0646} \u{062A}\u{0627}\u{0644}\u{0642}\u{0631}\u{0641}\u{0629}"
        let v1 = "v1\u{FF1A}\u{064A}\u{0648}\u{0645} \u{0627}\u{0644}\u{063A}\u{0627}\u{0628}\u{0648} \u{0639}\u{064A}\u{0648}\u{0646}\u{0643}"
        for (tag, text) in [("拉丁词开头", latinFirst), ("v1： 开头", v1)] {
            expectEqual(LyricTextDirection.paragraphPrefix(text), LyricTextDirection.rightToLeftMark,
                        "整行段落方向(\(tag)): 歌词管理给这一行加 RLM")
            expectEqual(startsRightOfArabic(text, prefixed: true), true, "整行段落方向(\(tag)): 加了 RLM 段落从右往左,句首在阿拉伯文右边")
            expectEqual(startsRightOfArabic(text, prefixed: false), false,
                        "整行段落方向(\(tag)): 不加时句首在左边(样例真能测出来)")
        }
        // 反过来:以阿拉伯文开头、拉丁字母占多数的行加 LRM,阿拉伯词留在最左边。
        let arabicFirst = "\u{0627}\u{0644}\u{0639}\u{064A}\u{0646} (oh yeah)"
        func startsLeftOfLatin(_ prefix: String) -> Bool {
            let shown = (prefix + arabicFirst) as NSString
            let xs = glyphXs(shown as String)
            let arabic = xs.filter { (0x0600...0x06FF).contains(Int(shown.character(at: $0.key))) }.map(\.value)
            let latin = xs.filter { (0x61...0x7A).contains(Int(shown.character(at: $0.key))) }.map(\.value)
            guard let a = arabic.max(), let l = latin.min() else { return false }
            return a < l
        }
        expectEqual(LyricTextDirection.paragraphPrefix(arabicFirst), LyricTextDirection.leftToRightMark, "整行段落方向(阿拉伯词开头、拉丁占多数): 加 LRM")
        expectEqual([startsLeftOfLatin(LyricTextDirection.paragraphPrefix(arabicFirst)), startsLeftOfLatin("")], [true, false],
                    "整行段落方向(阿拉伯词开头、拉丁占多数): 加了 LRM 阿拉伯词在最左边,不加时在右边(样例真能测出来)")
        expectEqual([arabicFirst, "Hello \u{0627}", "abc", "\u{0661} a"].map(LyricTextDirection.startsRightToLeft), [true, false, false, false],
                    "文字方向: 第一个有方向的字母是不是从右往左,数字、标点跳过")
        // 只有一种方向的行:从左往右的字不加,本来就从右往左的字加了 RLM 字形位置逐位不变。
        for text in ["Take me home to the place I belong", "\u{6211}\u{4EEC}\u{4E00}\u{8D77}\u{770B}\u{6D77}",
                     "\u{3042}\u{306A}\u{305F}\u{306E}\u{3053}\u{3068}\u{3092}"] {
            expectEqual(LyricTextDirection.paragraphPrefix(text), "", "整行段落方向: 从左往右的行不加(\(text))")
        }
        for text in ["\u{0642}\u{0644}\u{0628}\u{064A} \u{062D}\u{0628}\u{064A}\u{0628}\u{062A}\u{064A}\u{064A}\u{064A}\u{064A}",
                     "\u{05D4}\u{05D5} \u{05DE}\u{05DC}\u{05D5}\u{05D3}\u{05D9} \u{05D1}\u{05D5}\u{05D0}\u{05D9}",
                     "\u{064A}\u{0648}\u{0645} \u{0639}\u{0646}\u{064A} \u{0634}\u{0648} \u{062A}\u{0645}\u{0646}\u{064A}\u{062A}\u{061F}"] {
            let bare = glyphXs(text), marked = glyphXs(LyricTextDirection.rightToLeftMark + text)
            let shifted = Dictionary(uniqueKeysWithValues: bare.map { ($0.key + 1, $0.value) })
            expectEqual(marked.filter { $0.key > 0 } == shifted, true, "整行段落方向: 纯从右往左的行加 RLM 字形位置不变(\(text.prefix(6)))")
        }
        // 悬浮歌词换行模式:一折行的方向跟着整句,不按这一折行自己的字判。
        let words = ["\u{0635}\u{0648}\u{0631}\u{064A}\u{060C} ", "\u{0639}\u{0646}\u{062F}\u{064A} ", "\u{0628}\u{0644}\u{0627}\u{0635}\u{0629} ",
                     "\u{0641}\u{0642}\u{0644}\u{0628}\u{064A} ", "for ", "ma ", "mamacita"]
        let big = NSFont.systemFont(ofSize: 30, weight: .bold)
        let sizes = words.map { CGSize(width: ($0 as NSString).size(withAttributes: [.font: big]).width, height: 40) }
        let rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: sizes[4...].reduce(0) { $0 + $1.width } + 2, horizontalSpacing: 0)
        let rowTexts = rows.map { $0.indices.map { words[$0] }.joined() }
        let latinRow = rowTexts.firstIndex { !LyricTextDirection.isRightToLeft($0) }
        expectEqual(LyricTextDirection.isRightToLeft(words.joined()) && latinRow != nil, true,
                    "换行模式整句方向: 样例整句从右往左、有一折行拉丁字母占多数(\(rowTexts))")
        if let latinRow {
            let synced = rows[latinRow].indices.map { SyncedLyricWord(text: words[$0], startMs: 0, durationMs: 100) }
            func spec(_ line: Bool?) -> LyricLayerRowSpec {
                LyricLayerRowSpec(lineKey: "x#\(latinRow)", words: synced, font: big, romaFont: big, baseColor: .white,
                                  fillColor: .white, romaBaseColor: .white, romaFillColor: .white, alignment: .leading,
                                  paused: true, lineRightToLeft: line)
            }
            expectEqual([spec(true).rightToLeft, spec(nil).rightToLeft], [true, false],
                        "换行模式整句方向: 拉丁占多数的一折行带上整句方向就镜像,不带按自己的字判")
            expectEqual(LyricLayerRowSpec.sameImages(spec(true), spec(nil)), false, "换行模式整句方向: 方向不同算两张长图")
        }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
        func text(_ path: String) -> String { (try? String(contentsOf: src.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        let wrapped = text("UI/WrappedKaraokeRows.swift")
        expectEqual(sourceHas(wrapped, "spec: rowSpec(spec, row: row, index: i, rightToLeft: geo.rightToLeft))")
                        && sourceHas(wrapped, "lineRightToLeft: rightToLeft)"), true,
                    "换行模式整句方向(契约): 各折行的规格带上整句的方向")
        expectEqual(sourceBytes(text("UI/OverlayScrollingLyricRow.swift"), contain: "LyricTextDirection.isRightToLeft(spec.words"), false,
                    "换行模式整句方向(契约): 图层行只认 spec.rightToLeft,不自己按这一行的字判")
        let manager = text("LyricsManager/LyricsManagerParts.swift")
        expectEqual([sourceHas(manager, "let prefix = LyricTextDirection.paragraphPrefix(shown)"),
                     sourceHas(manager, "guard !marks.isEmpty else { return AttributedString(prefix + shown) }"),
                     sourceHas(manager, "let prefix = LyricTextDirection.paragraphPrefix(segments.map(\\.text).joined())"),
                     sourceHas(manager, "return segments.indices.reduce(Text(verbatim: prefix)) { text, index in"),
                     sourceHas(manager, "|| LyricTextDirection.wordNeedsRightToLeftBase(segment.text, lineRightToLeft: lineRightToLeft)")],
                    [true, true, true, true, true],
                    "整行段落方向(契约): 歌词管理正文和逐字染色那一层加同一个方向标记,混方向的段从右端染")
        let share = text("UI/LyricShareWindow.swift"), versions = text("LyricsManager/SongVersionsSheet.swift")
        expectEqual([share.components(separatedBy: "Text(verbatim: LyricTextDirection.paragraphPrefix(line.text) + line.text)").count - 1,
                     share.components(separatedBy: "Text(line.text)").count - 1,
                     sourceHas(versions, "var out = AttributedString(LyricTextDirection.paragraphPrefix(text))") ? 1 : 0],
                    [2, 0, 1],
                    "整行段落方向(契约): 分享卡片的列表行和卡片正文、版本对比的 marked 都按整行加方向标记")
        let mixedLine = "Oui \u{064A}\u{0648}\u{0645} \u{0627}\u{0644}\u{063A}\u{0627}\u{0628}\u{0648}"
        expectEqual([LyricTextDirection.paragraphPrefix(mixedLine) == LyricTextDirection.rightToLeftMark,
                     LyricTextDirection.paragraphPrefix("Hello world") == "",
                     LyricTextDirection.paragraphPrefix("\u{6211}\u{4EEC}\u{4E00}\u{8D77}") == ""],
                    [true, true, true], "整行段落方向: 分享卡片 / 版本对比用的判法,拉丁词开头的阿拉伯行带 RLM,英文、中文不带")
    }

    // ---- 字形出框:每一行按实际墨迹补长图,上下加高、左右加宽出血,可视窗跟着让出 ----
    do {
        func over(_ l: CGFloat, _ r: CGFloat, _ b: CGFloat, _ t: CGFloat, inset: CGFloat = 2.4, scale: CGFloat = 2) -> LyricInkExtent.Overflow {
            LyricInkExtent.overflow(inkLeft: l, inkRight: r, inkBottom: b, inkTop: t,
                                    boxWidth: 200, boxHeight: 35, inset: inset, scale: scale)
        }
        expectEqual(over(3, 197, 3, 30), .none, "字形出框: 墨迹在预留圈以内不补")
        let tall = over(3, 197, 1, 34.2)
        expectEqual(tall.top, 2, "字形出框: 顶上超出预留圈 1.6pt,2x 屏对齐到 2pt")
        expectEqual(tall.bottom, 1.5, "字形出框: 底下超出预留圈 1.4pt,2x 屏对齐到 1.5pt")
        expectEqual(tall.side, 0, "字形出框: 只出上下时不加宽")
        expectEqual(over(1.4, 197, 3, 30).side, 1, "字形出框: 首字往左超出 1pt,两侧出血各加 1pt")
        expectEqual(over(3, 199.1, 3, 30).side, 1.5, "字形出框: 末字往右超出 1.5pt,取两边较大的")
        expectEqual(over(1.9, 198.8, 3, 30).side, 1.5, "字形出框: 两边都出时取较大的一边")
        expectEqual(over(0, 200, 0, 36.2, inset: 0, scale: 1), LyricInkExtent.Overflow(top: 2, bottom: 0, side: 0),
                    "字形出框: 没有描边时以长图边沿为界,1x 屏对齐到整点")
        let row = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(row, "let ink = knownInk ?? OverlayRowRaster.inkOverflow(first, spec: spec)")
                        && sourceHas(row, "var g = ink.side > 0 ? layout(spec: spec, scale: scale, extraBleed: ink.side) : first"), true,
                    "字形出框(契约): 排版后量墨迹,左右出框的加宽出血重排")
        expectEqual(sourceHas(row, "let (mainY, romaY) = origins(g, spec: spec, base: g.inset + g.inkPadBottom)"), true,
                    "字形出框(契约): 出图时字往上挪底下加高的那一截")
        expectEqual(sourceHas(row, "clipLayer.masksToBounds = true") && !sourceHas(row, "layer?.masksToBounds = true"), true,
                    "字形出框(契约): 可视窗交给 clipLayer,视图自己的图层不裁")
        expectEqual(sourceHas(row, "height: bounds.height + inkPadTop + inkPadBottom)"), true,
                    "字形出框(契约): 可视窗上下让出加高的部分")
        expectEqual(sourceHas(row, "if clipLayer.mask !== fadeMask { clipLayer.mask = fadeMask }"), true,
                    "字形出框(契约): 尾部渐隐遮罩挂在可视窗上")
        expectEqual(sourceHas(row, "let sideRoom = layoutW <= viewW ? bleed : 0"), true,
                    "字形出框(契约): 装得下时可视窗左右让出出血,滚动时不让")
    }

    // ---- 图层行不设帧率区间(契约):设了系统按上限跑满,不设反而画得更少(04 章决策 68) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let row = (try? String(contentsOf: ui.appendingPathComponent("OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        expectEqual(row.contains("func installFill("), true, "图层行帧率(契约): 找得到图层行的填色动画")
        expectEqual(row.contains(".preferredFrameRateRange ="), false,
                    "图层行帧率(契约): 填色、滚动动画不设 preferredFrameRateRange")
    }

    // ---- 行间距接线(契约):三处行高同一个式子;卡片的 VStack 不另加间距,各行自己加 ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let view = src("LyricsOverlayView.swift")
        let scroll = src("OverlayScrollingLyricRow.swift")
        let wrapped = src("WrappedKaraokeRows.swift")
        expectEqual([view, scroll, wrapped].allSatisfy { $0.contains("OverlayRowLayout.blockHeight(") }, true,
                    "行间距接线: 位图高、换行模式行距、滚动模式行框都按 blockHeight 算")
        expectEqual(sourceHas(scroll, "let block = g.mainHeight + g.romaGap + g.romaHeight")
                        && sourceHas(scroll, "offsets(mainHeight: g.mainHeight, readingHeight: g.romaHeight, gap: g.romaGap)"), true,
                    "行间距接线: 图层行的主行跟读音之间隔出读音间距")
        expectEqual(view.contains("VStack(alignment: duetAlignment, spacing: 0)"), true,
                    "行间距接线: 卡片的 VStack 不加间距,不然跟各行自己的间距叠在一起")
        // 下一句那一行:唱着时照「下一句」那一项;前奏 / 间奏读音排在它上面时隔读音那一项(`upcomingPlainRows`)。
        let rows: [(String, [String])] = [
            (".reportsContentRow(.romanization, in: contentRowRectsSpace)", [".padding(.top, CGFloat(rowSpacing.romanization))"]),
            (".reportsContentRow(.translation, in: contentRowRectsSpace)", [".padding(.top, translationSpacing(afterReadings:"]),
            (".reportsContentRow(.nextLine, in: contentRowRectsSpace)",
             [".padding(.top, nextLineSpacing)",
              ".padding(.top, romanizationRowAbove ? CGFloat(rowSpacing.romanization) : nextLineSpacing)"]),
        ]
        // 按去掉缩进之后的文本数:关着换句动画时两种行序各一处,开着时那两格里读音、译文又各一处(下一句的间距挂在格子外面)。
        let flatView = view.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.drop(while: { $0 == " " }) }.joined(separator: "\n")
        for (report, paddings) in rows {
            let found = paddings.reduce(0) { $0 + flatView.components(separatedBy: report + "\n" + $1).count - 1 }
            expectEqual(found >= 2, true,
                        "行间距接线: 两种行序下这一行都在上报矩形之后加自己的间距(" + paddings.joined(separator: " / ") + ")")
        }
        expectEqual(view.contains("VStack(alignment: .leading, spacing: cell.gap) {")
                    && sourceHas(sourceBody("private var upcomingReadingCell: OverlayRowLayout.UpcomingReadingCell", in: view),
                                 "gap: rowSpacing.perWordReadingGap, scale: nextRowNow.scale)"), true,
                    "行间距接线: 前奏首句的逐词列按同一个差值排")
        // 拖动中只改临时值、松手才写设置:只有编辑台预览跟手,真窗口不在拖动中重排。
        let settingsRows = src("OverlayStyleSettingsRows.swift")
        expectEqual(view.contains("overlayController.rowSpacingDraft ?? playback.rowSpacing"), true,
                    "行间距接线: 视图先看拖动中的临时值")
        expectEqual(settingsRows.contains("value: Binding(get: { value }, set: { draft.set(item, to: $0) })")
                        && settingsRows.contains("if !editing { draft.commit() }"), true,
                    "行间距接线: 滑杆拖动中只写临时值,松手才提交")
        expectEqual(["overlayRomanizationSpacing", "overlayTranslationSpacing", "overlayNextLineSpacing"]
                        .allSatisfy { !settingsRows.contains("$settings.\($0)") }, true,
                    "行间距接线: 滑杆不直接绑设置(那样每一格都广播、都重排真窗口)")
        expectEqual(src("OverlayEditorStage.swift").contains("OverlayRowSpacingDraft.shared.$values"), true,
                    "行间距接线: 编辑台预览转发拖动中的临时值")
        expectEqual(src("LyricsOverlayWindowController.swift").contains("rowSpacingDraft"), false,
                    "行间距接线: 真窗口不接临时值,松手提交后才跟上")
    }

    // ---- 文字不透明度:整块文字一起淡,默认 100% 不变,跟随封面时照样生效 ----
    do {
        expectEqual([OverlayTextOpacity.defaultValue, OverlayTextOpacity.clamped(nil)], [1, 1], "文字不透明度: 默认 / 没存过 = 100%,现有用户看到的不变")
        expectEqual([OverlayTextOpacity.clamped(.nan), OverlayTextOpacity.clamped(.infinity), OverlayTextOpacity.clamped(0), OverlayTextOpacity.clamped(-1), OverlayTextOpacity.clamped(3), OverlayTextOpacity.clamped(0.4)],
                    [1, 1, OverlayTextOpacity.range.lowerBound, OverlayTextOpacity.range.lowerBound, 1, 0.4], "文字不透明度: 夹回 20%~100%,不是有限数按默认")
        expectEqual(OverlayTextOpacity.range.lowerBound > 0 && OverlayTextOpacity.range.upperBound == 1, true, "文字不透明度: 淡不到看不见,也不超过原样")
        expectEqual([OverlayTextOpacity.percentText(0.4), OverlayTextOpacity.percentText(1), OverlayTextOpacity.percentText(0.35)], ["40%", "100%", "35%"],
                    "文字不透明度: 读数是百分比")
        expectEqual([OverlayTextOpacity.summaryText(1), OverlayTextOpacity.summaryText(0.999), OverlayTextOpacity.summaryText(0.95), OverlayTextOpacity.summaryText(0.2)], [nil, nil, "95%", "20%"],
                    "文字不透明度: 编辑台摘要只在不是 100% 时带读数")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let settings = src("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(settings, "overlayTextOpacity = OverlayTextOpacity.clamped(defaults.object(forKey: Keys.overlayTextOpacity) as? Double)"),
                    true, "文字不透明度接线: 启动时没存过就是默认的 100%,不往配置里写")
        let overlay = src("lyrimuse/UI/LyricsOverlayView.swift")
        expectEqual(sourceHas(overlay, "s.$overlayTextOpacity.map { OverlayTextOpacity.clamped($0) }.removeDuplicates()\n .sink { [weak self] in self?.textOpacity = $0 },"),
                    true, "文字不透明度接线: 悬浮窗只从这一项设置取,不看文字颜色从哪来")
        let card = sourceBody("private var lyricsCard: some View", in: overlay)
        let content = sourceBody("private var lyricsCardContent: some View", in: overlay)
        expectEqual([sourceHas(card, "lyricsCardContent\n .padding(.leading,"), sourceHas(card, "textOpacity"),
                     sourceHas(content, "lyricsRows\n .compositingGroup()\n .shadow(color: glassTextShadow, radius: 1.3, y: 0.5)\n .opacity(playback.textOpacity)\n hintRow\n }")],
                    [true, false, true], "文字不透明度接线: 歌词各行先合成再淡,连描边一起,套在背景之前(跟随封面、自定义、彩虹都吃)")
        let lyricsRows = sourceBody("private var lyricsRows: some View", in: overlay)
        let hintRow = sourceBody("private var hintRow: some View", in: overlay)
        expectEqual([lyricsRows.isEmpty, sourceHas(lyricsRows, "transientHint"), sourceHas(lyricsRows, "showDragHint"),
                     sourceHas(hintRow, "overlayController.transientHint"), sourceHas(hintRow, "overlayController.showDragHint"),
                     sourceHas(hintRow, "opacity(playback.textOpacity")],
                    [false, false, false, true, true, false], "文字不透明度接线: 操作回声和拖动提示在被淡的那一块外面,调低了照样看得清")
        expectEqual(sourceCount(overlay, "playback.textOpacity"), 1, "文字不透明度接线: 只在卡片内容那一处用,不按颜色来源分支")
        expectEqual(sourceHas(sourceBody("private var overlayBackground", in: overlay), "textOpacity"), false,
                    "文字不透明度接线: 背景不跟着淡")

        let rows = src("lyrimuse/UI/OverlayStyleSettingsRows.swift")
        let colorRows = sourceBody("struct OverlayColorSettingsRows: View", in: rows)
        let nativeBackground = sourceBody("if let style = playback.liquidGlassStyle {", in: overlay)
        let themePreview = src("lyrimuse/UI/OverlayThemeGallery.swift")
        expectEqual(sourceHas(nativeBackground, "LyricsPanelGlass(shape: shape, style: style, tuning: playback.glassTuning, radius: overlayBackgroundCornerRadius)")
                    && !nativeBackground.contains(".fill(") && !nativeBackground.contains("backgroundColor")
                    && sourceHas(themePreview, "LyricsPanelGlass(shape: shape, style: style, tuning: theme.glassTuning, radius: 6)"), true,
                    "悬浮歌词和主题预览都使用原生档位和独立调整值，不叠旧主题色")
        let glassSettings = src("lyrimuse/UI/OverlayGlassIntensity.swift")
        let picker = sourceBody("struct LyricsGlassPicker: View", in: glassSettings)
        let resetGlass = sourceBody("Button {", in: picker)
        expectEqual(sourceHas(glassSettings, "static let `default` = LyricsGlassStyle.clear")
                    && sourceHas(resetGlass, "selection = .default\ntuning = .init()")
                    && sourceHas(picker, "let isDefault = selection == .default && tuning == .init()")
                    && sourceHas(picker, ".disabled(isDefault)")
                    && !picker.contains("AppSettings") && !picker.contains("restoreDefaults"), true,
                    "玻璃重置只还原本窗口绑定的样式和全部参数，清透下单独调整透明度或刷新后也能重置")
        let controls = sourceBody("struct LyricsGlassControls: View", in: glassSettings)
        expectEqual(sourceHas(colorRows, "if settings.overlayBackgroundStyle == .liquidGlass {\nLyricsGlassControls(style: settings.overlayGlassStyle, tuning: $settings.overlayGlassTuning)")
                    && sourceHas(controls, "isOn: $tuning.liveRefresh")
                    && sourceHas(controls, "tuning = tuning.adjusting(transparency: $0)")
                    && sourceHas(controls, "if style == .regular {\nGlassSlider(title: L10n.t(\"模糊\")")
                    && sourceHas(controls, "tuning = tuning.adjusting(dim: $0)")
                    && sourceHas(rows, "settings.overlayGlassTuning = .init()")
                    && sourceHas(overlay, "s.$overlayGlassTuning.removeDuplicates()")
                    && !colorRows.contains("notchGlassTuning"), true,
                    "悬浮歌词透明度和刷新独立设置，标准样式再提供模糊、变暗，重置不影响灵动岛")
        expectEqual(sourceHas(overlay, "Publishers.CombineLatest3(s.$overlayBackgroundGlass, s.$overlayUsesLiquidGlass, s.$overlayGlassStyle)")
                    && sourceHas(overlay, "enabled && native ? style : nil")
                    && sourceHas(colorRows, "LyricsGlassPicker(selection: $settings.overlayGlassStyle, tuning: $settings.overlayGlassTuning)")
                    && !colorRows.contains("notchGlassStyle")
                    && sourceHas(settings, "overlayGlassStyle = defaults.string(forKey: Keys.overlayGlassStyle)\n.flatMap(LyricsGlassStyle.init(rawValue:)) ?? .default"), true,
                    "悬浮歌词的独立玻璃档位默认清透，设置实时同步到窗口")
        expectEqual(sourceHas(rows, "settings.overlayUsesLiquidGlass = false\nsettings.overlayGlassStyle = .default")
                    && sourceHas(colorRows, "if settings.overlayBackgroundStyle == .frostedGlass {")
                    && sourceHas(colorRows, "selection: $settings.overlayGlassIntensity,")
                    && sourceHas(src("lyrimuse/UI/LyricsOverlayWindow.swift"), "hidesOnDeactivate = false"), true,
                    "保留原毛玻璃五档、恢复默认和非活动窗口显示")
        let customOnly = sourceBody("if textColorSource.wrappedValue == .custom", in: colorRows)
        expectEqual([sourceHas(colorRows, "OverlayTextOpacityCell()"), customOnly.isEmpty, sourceHas(customOnly, "OverlayTextOpacityCell")],
                    [true, false, false], "文字不透明度接线: 滑杆在「颜色」组里常驻,不只在「自定义」颜色下出现")
        expectEqual(sourceHas(rows, "settings.overlayTextOpacity = OverlayTextOpacity.defaultValue"), true,
                    "文字不透明度接线: 「恢复默认文字与配色」带上它")
        expectEqual(sourceHas(sourceBody("static var color: String", in: rows),
                              "[text, background, OverlayTextOpacity.summaryText(s.overlayTextOpacity)].compactMap { $0 }.joined(separator: \" · \")"),
                    true, "文字不透明度接线: 「颜色」按钮摘要末尾接上不是 100% 的读数")

        // 译文颜色独立于已唱 / 未唱色,只有跟随时才打折、套彩虹。
        expectEqual(sourceHas(colorRows, "SubLineColorPicker(hex: $settings.overlayTranslationColorHex)")
                        && !sourceHas(sourceBody("if pairedKaraokeColors", in: colorRows), "overlayTranslationColorHex")
                        && sourceHas(rows, "settings.overlayTranslationColorHex = ColorTheme.defaultTheme.translationColorHex"), true,
                    "译文颜色: 不受卡拉OK和彩虹开关限制,恢复默认时回到跟随")
        expectEqual(sourceHas(src("lyrimuse/Settings/AppearanceHelpers.swift"), "var overlayTranslation: Color { opacity(0.75) }")
                        && sourceHas(overlay, "fixedTranslationColor ?? displayForegroundColor.overlayTranslation")
                        && sourceHas(overlay, "rainbow && (!translation || fixedTranslationColor == nil)"), true,
                    "译文颜色: 只给跟随的译文降不透明度、套正文的彩虹")
        expectEqual(sourceCount(sourceBody("private var translationRow: some View", in: overlay), "playback.displayTranslationColor"), 3,
                    "译文颜色: 当前句的配速、静止和换行同色")
        let alternate = sourceBody("private func alternateNextSecondaryRow", in: overlay)
        expectEqual(sourceHas(alternate, "translation ? playback.displayTranslationColor : playback.displayForegroundColor.opacity(0.6)")
                        && sourceCount(overlay, "rainbow: playback.usesRainbow(translation: translation)") == 3, true,
                    "译文颜色: 上下交替的下一句同色,读音不变,SwiftUI、配速和下一句图层按同一条件开彩虹")
        // `lyricStroke` 的 translation 默认 false,漏传照样编译,彩虹会盖掉自定义的译文色。
        let still = sourceBody("private func stillUpcomingText", in: overlay)
        expectEqual(sourceHas(sourceBody("private var translationRow: some View", in: overlay), ".overlayLineFit(playback.lineOverflow), ink: playback.displayTranslationColor, translation: true)")
                        && sourceHas(alternate, ".overlayLineFit(playback.lineOverflow), ink: color, translation: translation)")
                        && sourceHas(still, "lyricStroke(base, ink: color, translation: translation)")
                        && sourceHas(still, "alignment: .leading), ink: color, translation: translation)"), true,
                    "译文颜色: SwiftUI 画译文的四处描边都带上译文标记,彩虹不盖自定义色")
        expectEqual(sourceHas(colorRows, "PlaybackCoordinator.shared.displayForegroundColor.overlayTranslation.hexStringWithAlpha")
                        && sourceHas(colorRows, ".disabled(!settings.overlayShowTranslation)"), true,
                    "译文颜色: 切到自定义先填此刻跟随出来的颜色,关着译文时这一格置灰")
    }

    // ---- 控制胶囊的底和「喜欢」的红心 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let overlay = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/LyricsOverlayView.swift"), encoding: .utf8)) ?? ""
        let capsule = sourceBody("func overlayCapsuleBackground(", in: overlay)
        expectEqual([capsule.isEmpty, sourceHas(capsule, ".tint("),
                     sourceHas(capsule, "background(palette?.plateColor ?? overlayCapsuleShade, in: shape)\n .glassEffect(.regular, in: shape)")],
                    [false, false, true], "控制胶囊: 深色靠叠在玻璃上的一层黑,不靠玻璃 tint(悬浮窗不是激活外观,系统不画 tint)")
        let button = sourceBody("private func iconButton(", in: overlay)
        expectEqual([sourceHas(button, ".foregroundStyle(tint ?? toolbarInk)"),
                     sourceHas(overlay, "iconButton(.favorite, favorited ? \"heart.fill\" : \"heart\", tint: favorited ? playback.toolbarPalette?.heartColor ?? overlayHeartRed : nil)")],
                    [true, true], "控制胶囊: 点亮的「喜欢」把红色传进按钮里,外层再套颜色会被图标自己的盖掉")
    }

    // ---- 描边粗细:三档,默认档 σ 1.2,两条描边路和按描边预留算的排版读同一档 ----
    do {
        expectEqual([W.default == .standard, W.standard.points == 1.2, W.standard.inset == 2.4], [true, true, true],
                    "描边粗细: 默认「标准」= 原来的 σ 1.2、四周预留 2.4,没碰过这项的人描边逐像素不变")
        expectEqual(W.allCases, [.thin, .standard, .thick], "描边粗细: 三档,由细到粗")
        expectEqual(W.allCases.map(\.points), [0.8, 1.2, 1.6], "描边粗细: 偏细 / 标准 / 偏粗 的 σ")
        expectEqual(W.allCases.allSatisfy { $0.inset == $0.points * 2 }, true, "描边粗细: 每档的预留都是 σ 的两倍")
        expectEqual(W.allCases.map { W.inset(enabled: false, width: $0) }, [0, 0, 0], "描边粗细: 描边关着时哪一档都不留预留")
        expectEqual(W.allCases.map { W.inset(enabled: true, width: $0) }, W.allCases.map(\.inset), "描边粗细: 开着时预留随档变")
        expectEqual(W(rawValue: "standard"), .standard, "描边粗细: 存的是英文名")

        // 按描边预留算的排版随档变:读音两侧留白、逐组列宽、下一句断行宽。
        let pads = W.allCases.map { OverlayRowLayout.romaSidePadding(strokeInset: $0.inset) }
        expectEqual(pads[0] < pads[1] && pads[1] < pads[2], true, "描边粗细: 读音两侧留白随档变宽")
        expectEqual(pads[1], OverlayRowLayout.romaSidePadding + 2.4, "描边粗细: 默认档的读音留白跟原来一样")
        func w(_ t: String) -> SyncedLyricWord { SyncedLyricWord(text: t, startMs: 0, durationMs: 100) }
        let groups = [SyncedLyricWordGroup(id: 0, words: [w("痛")], romanization: "tung3"),
                      SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")]
        let boxes = W.allCases.map {
            OverlayRowLayout.layOut(words: [], groups: groups, inset: $0.inset, strokeInset: $0.inset,
                     measureMain: { CGFloat($0.count) * 10 }, measureRoma: { CGFloat($0.count) * 6 }).boxWidth
        }
        expectEqual(boxes[0] < boxes[1] && boxes[1] < boxes[2], true, "描边粗细: 图层行长图宽随档变")
        let breaks = W.allCases.map {
            OverlayCardGeometry.previewBreakWidth(width: 400, ratio: 0.7, inset: $0.inset, unscaledWidth: 500)
        }
        expectEqual(breaks[0] < breaks[1] && breaks[1] < breaks[2], true, "描边粗细: 下一句收窄时描边预留按这一档留、不缩")

        // 图层行输入(`LyricLayerRowSpec`)只差描边粗细:长图要重画、换行出图缓存不能复用、文字占的宽随档变。
        func layerRow(_ stroke: LyricLayerStroke?) -> LyricLayerRowSpec {
            LyricLayerRowSpec(lineKey: "k", words: [w("痛"), w("到")],
                              font: .systemFont(ofSize: 30), romaFont: .systemFont(ofSize: 18),
                              baseColor: .white, fillColor: .white, romaBaseColor: .white, romaFillColor: .white,
                              stroke: stroke, alignment: .center, paused: false)
        }
        let layerRows = W.allCases.map { layerRow(LyricLayerStroke(color: .black, width: $0)) }
        expectEqual([LyricLayerRowSpec.sameImages(layerRows[0], layerRows[1]), LyricLayerRowSpec.sameImages(layerRows[1], layerRows[2]),
                     LyricLayerRowSpec.sameImages(layerRows[1], layerRow(LyricLayerStroke(color: .black, width: .standard)))],
                    [false, false, true], "描边粗细: 只差粗细的两行图层输入,长图判为不同")
        var restingRow = layerRows[1]
        restingRow.paused = true
        restingRow.restsAtLineStart = true
        expectEqual(LyricLayerRowSpec.sameImages(layerRows[1], restingRow) && restingRow != layerRows[1], true,
                    "暂停回句首: 只改摆位,不重画长图,但算输入变了(要重摆)")
        var retimed = layerRows[1]
        retimed.words = retimed.words.map { SyncedLyricWord(text: $0.text, startMs: $0.startMs + 500, durationMs: 300) }
        retimed.paused = true
        retimed.pacedWindow = LyricLayerRowSpec.PacedWindow(startMs: 0, dwellMs: 900)
        var restyled = retimed
        restyled.stroke?.width = .thick
        expectEqual([LyricLayerRowSpec.sameImageKey(layerRows[0], layerRows[1]), LyricLayerRowSpec.sameImageKey(layerRows[1], layerRows[2]),
                     LyricLayerRowSpec.sameImageKey(layerRows[1], retimed), LyricLayerRowSpec.sameImageKey(layerRows[1], restyled)],
                    [false, false, true, false], "描边粗细: 换行出图缓存按粗细分开认,只差时间戳 / 停走 / 显示窗口的仍复用")
        var paused = layerRows[1]
        paused.paused = true
        paused.pacedWindow = LyricLayerRowSpec.PacedWindow(startMs: 0, dwellMs: 900)
        paused.timingEpoch = 7
        paused.rate = 1.5
        paused.still = true
        paused.rainbowPaused = true
        expectEqual(LyricLayerRowSpec.sameImages(layerRows[1], paused), true,
                    "图层行: 停 / 走、显示窗口、时间基准、速率、减弱动态、彩虹停不停只影响动画,不重画长图")
        let rectWidths = ([layerRow(nil)] + layerRows).map {
            $0.textRect(width: 500, height: 40, measureMain: { CGFloat($0.count) * 30 }, measureRoma: { CGFloat($0.count) * 18 }).width
        }
        expectEqual(zip(rectWidths.map { $0 - rectWidths[0] }, [0] + W.allCases.map { $0.inset * 2 }).map { abs($0 - $1) < 0.001 },
                    [true, true, true, true], "描边粗细: 图层行文字占的宽 = 不描边的宽 + 两侧各一份这一档的预留")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let overlay = src("lyrimuse/UI/LyricsOverlayView.swift")
        let row = src("lyrimuse/UI/OverlayScrollingLyricRow.swift")
        let wrapped = src("lyrimuse/UI/WrappedKaraokeRows.swift")
        let budgets = src("lyrimuse/UI/LineLayoutBudgets.swift")
        expectEqual([overlay, row, wrapped, budgets].map { $0.isEmpty }, [false, false, false, false],
                    "描边粗细接线: 读得到四个源文件")
        expectEqual([sourceHas(overlay, "s.$textStrokeWidth.removeDuplicates().sink { [weak self] in self?.textStrokeWidth = $0 },"),
                     sourceHas(sourceBody("var textStrokeInset: CGFloat", in: overlay),
                               "OverlayTextStrokeWidth.inset(enabled: textStrokeEnabled, width: textStrokeWidth)"),
                     sourceHas(sourceBody("var layerStroke: LyricLayerStroke?", in: overlay), "width: textStrokeWidth"),
                     sourceHas(sourceBody("var scrollStrokePadding: CGFloat", in: overlay), "textStrokeInset * 2")],
                    [true, true, true, true], "描边粗细接线: 悬浮窗从这一项设置取档,预留、图层描边、滚动行高都由它算")
        // SwiftUI 那条(换行模式、读音 / 译文 / 下一句)每一处都带上这一档。
        expectEqual(sourceCount(overlay, ".lyricsTextStroke(playback.textStrokeEnabled,"),
                    sourceCount(overlay, ".lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth,"),
                    "描边粗细接线: SwiftUI 描边每一处都传这一档")
        expectEqual(sourceCount(overlay, "LyricStrokeRainbow(rainbow:"),
                    sourceCount(overlay, "strokeEnabled: playback.textStrokeEnabled, strokeWidth: playback.textStrokeWidth,"),
                    "描边粗细接线: 彩虹那条描边也传这一档")
        strokeMaskTests()
        // 图层那条(滚动模式、换行模式的逐字行)只经 `layerStroke` 拿颜色和档。
        expectEqual([sourceCount(overlay, "stroke: playback.layerStroke,") >= 5, sourceHas(overlay, "? NSColor(playback.textStrokeColor)")],
                    [true, false],
                    "描边粗细接线: 图层行的描边都经 layerStroke 带上这一档")
        expectEqual([sourceHas(row, "let inset = (spec.stroke?.inset ?? 0) + bleed"),
                     sourceHas(row, "strokeInset: spec.stroke?.inset ?? 0,"),
                     sourceHas(wrapped, "let inset = spec.stroke?.inset ?? 0")],
                    [true, true, true], "描边粗细接线: 图层行四周预留和读音留白按同一档")
        expectEqual(sourceHas(budgets, "OverlayTextStrokeWidth.inset(enabled: $0, width: $1)"), true,
                    "描边粗细接线: 长句拆分的行宽扣的描边预留跟着档变")
        expectEqual([sourceHas(row, "typealias Spec = LyricLayerRowSpec"),
                     sourceHas(sourceBody("static func sameImageKey(", in: wrapped), "OverlayScrollingLyricRow.Spec.sameImageKey(a, b)"),
                     sourceHas(sourceBody("static func textRect(spec: OverlayScrollingLyricRow.Spec", in: row), "spec.textRect(")],
                    [true, true, true], "描边粗细接线: 图层行、换行出图缓存、命中矩形用的就是上面验过的 Core 判据")
        let stale = ["LyricsTextStrokeMetrics.inset", "LyricsTextStrokeMetrics.width"]
        expectEqual([overlay, row, wrapped, budgets].map { text in stale.contains { text.contains($0) } }, [false, false, false, false],
                    "描边粗细接线: 不再有写死粗细的常量可读")
        expectEqual([sourceHas(overlay, "let strokeInset = playback.textStrokeInset"),
                     sourceHas(overlay, "private var strokeInset: CGFloat { playback.textStrokeInset }"),
                     sourceHas(overlay, "strokeInset: playback.textStrokeInset))")],
                    [true, true, true], "描边粗细接线: 卡片自然宽、交错块宽、下一句列宽和断点都读同一个预留")

        let settings = src("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(settings, "textStrokeWidth = defaults.string(forKey: Keys.textStrokeWidth).flatMap(OverlayTextStrokeWidth.init(rawValue:)) ?? .default"),
                    true, "描边粗细接线: 没存过按默认档,启动不写回")
        let rows = src("lyrimuse/UI/OverlayStyleSettingsRows.swift")
        let strokeOn = sourceBody("if settings.textStrokeEnabled {", in: sourceBody("struct OverlayColorSettingsRows: View", in: rows))
        let colorAt = strokeOn.range(of: "L10n.t(\"描边颜色\")")?.lowerBound
        let widthAt = strokeOn.range(of: "L10n.t(\"描边粗细\")")?.lowerBound
        expectEqual([colorAt != nil, widthAt != nil, colorAt.flatMap { c in widthAt.map { c < $0 } } ?? false,
                     sourceHas(strokeOn, "SettingsCellTabPicker(\n selection: $settings.textStrokeWidth,")],
                    [true, true, true, true], "描边粗细接线: 玻璃分段在「颜色」组、开着描边时紧跟在描边颜色后面")
        expectEqual(sourceHas(rows, "settings.textStrokeWidth = .default"), true, "描边粗细接线: 「恢复默认」带上它")
        let page = src("lyrimuse/WebLyrics/WebLyricsPages.swift")
        expectEqual([sourceHas(page, "const sigma = (style.strokeWidth || \\(OverlayTextStrokeWidth.default.points)) * u;"),
                     sourceHas(src("lyrimuse/WebLyrics/WebLyricsObsFeed.swift"), "strokeWidth: s.textStrokeWidth")],
                    [true, true], "描边粗细接线: OBS 页的描边跟悬浮歌词同一档")
    }

    // ---- 副行字号比例:读音 / 译文 / 下一句各占主句多少 ----
    do {
        expectEqual(OverlayRowFontScale.Values.standard, OverlayRowFontScale.Values(romanization: 0.65, translation: 0.7, nextLine: 0.7),
                    "副行字号: 默认比例 = 原来写死的 0.65 / 0.7 / 0.7")
        let wild = OverlayRowFontScale.Values(romanization: 0.1, translation: 3, nextLine: .nan)
        expectEqual([wild.romanization, wild.translation, wild.nextLine], [OverlayRowFontScale.range.lowerBound, 1, 0.7],
                    "副行字号: 夹回 0.4~1,不是有限数按那一项的默认值")
        expectEqual(OverlayRowFontScale.range.upperBound, 1, "副行字号: 上限 1,副行不比主句大")
        expectEqual(OverlayRowFontScale.Item.allCases.map { OverlayRowFontScale.Values.standard[$0] }, [0.65, 0.7, 0.7], "副行字号: 按项取值")
        expectEqual([OverlayRowFontScale.percentText(0.65), OverlayRowFontScale.percentText(0.7), OverlayRowFontScale.percentText(1)], ["65%", "70%", "100%"],
                    "副行字号: 读数是占主句的百分比")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let settings = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/AppSettings.swift"),
                                    encoding: .utf8)) ?? ""
        let fonts = sourceBody("private func recomputeFonts()", in: settings)
        expectEqual(fonts.contains("0.65") || fonts.contains("0.7"), false,
                    "副行字号接线: 四行字体不再写死比例")
        expectEqual(["size * scale.romanization", "size * scale.translation", "size * scale.nextLine"]
                        .allSatisfy { fonts.components(separatedBy: $0 + ",").count - 1 == 2 }, true,
                    "副行字号接线: SwiftUI 字体和 AppKit 孪生各用一次同一个比例")
        expectEqual(["overlayRomanizationScale", "overlayTranslationScale", "overlayNextLineScale"].allSatisfy {
            sourceHas(settings, "defaults.set(\($0), forKey: Keys.\($0))\n            recomputeFonts()")
        }, true, "副行字号接线: 三项改了都重算字体")
        let rows = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/OverlayStyleSettingsRows.swift"),
                                encoding: .utf8)) ?? ""
        expectEqual(sourceHas(rows, "settings.overlayRomanizationScale = OverlayRowFontScale.Item.romanization.defaultValue")
                        && sourceHas(rows, "settings.overlayTranslationScale = OverlayRowFontScale.Item.translation.defaultValue")
                        && sourceHas(rows, "settings.overlayNextLineScale = OverlayRowFontScale.Item.nextLine.defaultValue"), true,
                    "副行字号接线: 「恢复默认文字与配色」带上三项比例")
        expectEqual(sourceHas(rows, ".disabled(!settings.overlayShowRomanization)")
                        && sourceHas(rows, "OverlayRowFontScaleCell(item: .nextLine"), true,
                    "副行字号接线: 三格在「字体」组里,那一行关着时置灰")
        let stage = (try? String(contentsOfFile: sources.appendingPathComponent("lyrimuse/UI/OverlayEditorStage.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual([sourceHas(stage, "case .content: OverlayContentSettingsRows(showsRowSizes: true)"),
                     sourceHas(sourceBody("struct OverlayContentSettingsRows: View", in: rows),
                               "SettingsTileGrid(title: L10n.t(\"字号\"), columns: 3) { OverlayRowFontScaleCells() }")],
                    [true, true], "副行字号接线: 点预览读音 / 译文 / 下一句那块打开的「内容」浮层里也有三格大小")
        expectEqual(fonts.components(separatedBy: "size * scale.nextLine * scale.romanization").count - 1, 2,
                    "副行字号接线: 下一句逐词读音按读音比例再乘下一句比例,SwiftUI 字体和 AppKit 孪生各一次")
        let overlay = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/LyricsOverlayView.swift"),
                                   encoding: .utf8)) ?? ""
        let columns = sourceBody("private func upcomingGroupColumns(", in: overlay)
            + sourceBody("private func upcomingGroupReading(", in: overlay)
        let columnsKey = sourceBody("private func upcomingGroupColumnsKey", in: overlay)
        expectEqual([sourceHas(columns, ".font(nextLineReadingFont)"), sourceHas(columns, "contentKey: upcomingGroupColumnsKey(key)"),
                     sourceHas(columnsKey, "romaFont: nextLineReadingFont"),
                     sourceHas(columns, ".font(playback.romanizationFont)")], [true, true, true, false],
                    "副行字号接线: 下一句逐词列的读音用缩小的那份字体,折行缓存键跟着它")
        let nextRow = sourceBody("@ViewBuilder private var nextLinePreviewRow", in: overlay)
        let nextRect = sourceBody("private func reportingNextLineRect", in: overlay)
        expectEqual([sourceHas(nextRow, "reportingNextLineRect(nextLinePreviewContent(next), next: next)"),
                     sourceHas(columns, "contentRectSink: upcomingContentSink"),
                     sourceHas(sourceBody("private func upcomingWordRows", in: overlay), "contentRectSink: upcomingContentSink"),
                     sourceHas(nextRect, "upcomingContentSink.owner"),
                     sourceHas(nextRect, "upcomingGroupColumnsKey(next)"),
                     sourceHas(nextRect, "upcomingWordRowsKey($0)")],
                    [true, true, true, true, true, true],
                    "悬浮淡化命中区: 下一句折行时按文字实际矩形上报,不按撑满整宽的 WrapLayout frame(04 章决策 85)")
        expectEqual(sourceHas(overlay, "romaGap: perWordReadingGap,\noverflow: playback.lineOverflow))")
                    && sourceHas(overlay, "romaFont: nextLinePreviewFont, romaGap: 0, overflow: playback.lineOverflow),")
                    && sourceHas(overlay, "romaGap: rowSpacing.perWordReadingGap, overflow: playback.lineOverflow),"), true,
                    "悬浮淡化命中区: 主行、下一句的矩形身份带着长句处理,换了模式不读上一种模式写的矩形")
        let scrollRowSource = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/OverlayScrollingLyricRow.swift"),
                                           encoding: .utf8)) ?? ""
        let scrollSizing = sourceBody("func sizeThatFits(_ proposal: ProposedViewSize, nsView: OverlayLyricScrollView", in: scrollRowSource)
        expectEqual([sourceHas(scrollSizing, "OverlayLyricScrollView.textRect("), sourceHas(scrollSizing, "return nil"),
                     sourceHas(sourceBody("static func textRect(spec: OverlayScrollingLyricRow.Spec", in: scrollRowSource),
                               "spec.textRect(width: width, height: height,"),
                     sourceHas(sourceBody("private func layerScrollingKaraokeRow", in: overlay), "contentRectSink: wrapContentSink"),
                     sourceHas(sourceBody("@ViewBuilder private var translationRow", in: overlay), "reportingSinkRect("),
                     sourceHas(sourceBody("@ViewBuilder private var romanizationRow", in: overlay), "reportingSinkRect(")],
                    [true, true, true, true, true, true],
                    "悬浮淡化命中区: 滚动模式的图层行按文字实际矩形上报,尺寸照旧走默认(04 章决策 86)")
        let preview = sourceBody("private func nextLinePreviewContent", in: overlay)
        let wordRows = sourceBody("private func upcomingWordRows", in: overlay)
        let breakWidths = sourceBody("private func upcomingBreakWidths", in: overlay)
        let karaoke = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/WrappedKaraokeRows.swift"),
                                   encoding: .utf8)) ?? ""
        let wrapLayout = sourceBody("struct WrapLayout: Layout", in: overlay)
        expectEqual([sourceHas(columns, "breakWidths: upcomingBreakWidths(words: groups.flatMap(\\.words), groups: groups)"),
                     sourceHas(wordRows, "breakWidths: upcomingBreakWidths(words: words, groups: nil)"),
                     sourceHas(wordRows, "breakBefore: WrapLayoutMath.breakOpportunities(texts: words.map(\\.text))"),
                     sourceHas(breakWidths, "WrappedKaraokeRowsView.Geometry.itemWidths("),
                     sourceHas(breakWidths, "font: playback.overlayNSFonts.main"),
                     sourceHas(sourceBody("init(spec: WrappedKaraokeRows.Spec, width: CGFloat?)", in: karaoke),
                               "Self.itemWidths(words: spec.words, groups: spec.groups"),
                     sourceHas(wrapLayout, "var rows = breakWidths.map {\n            WrapLayoutMath.rows(sizes: cache.sizes, breakWidths: $0")],
                    [true, true, true, true, true, true, true],
                    "下一句断行: 逐词列和逐字的下一句按开唱后主行的字宽、同一个量法定断点")
        expectEqual([sourceHas(preview, "lyricStroke(upcomingWordRows(words), ink: color)"),
                     sourceHas(preview, "ScaledWidthProposal(ratio: nextLineBreakWidthRatio, inset: strokeInset,\n                                unscaledWidth: nextLineMainNaturalWidth.map { $0 + strokeInset * 2 }) {\n                lyricStroke(Text(LyricTextDirection.directed(next))")],
                    [true, true], "下一句断行: 换行模式下逐字的下一句走按主行断点的那一支,整行文字按宽度比收窄,收窄套在描边外面")
        expectEqual(OverlayCardGeometry.previewBreakWidth(width: 404.8, ratio: 0.7, inset: 2.4, unscaledWidth: 380), 404.8,
                    "下一句断行: 主字号一行放得下就不收窄")
        expectEqual(abs(OverlayCardGeometry.previewBreakWidth(width: 404.8, ratio: 0.5, inset: 2.4, unscaledWidth: 600) - (400 * 0.5 + 4.8)) < 0.001, true,
                    "下一句断行: 放不下时文字那一截按比例收窄,描边预留不缩")
        expectEqual(OverlayCardGeometry.previewBreakWidth(width: 300, ratio: 1, inset: 2.4, unscaledWidth: 900), 300,
                    "下一句断行: 比例是 1(同字号)不收窄")
        expectEqual(OverlayCardGeometry.previewBreakWidth(width: 300, ratio: 0.5, inset: 0, unscaledWidth: nil), 150,
                    "下一句断行: 不知道主字号多宽时照比例收窄")
        expectEqual(sourceHas(wordRows, ".frame(width: MenuBarMarqueeRenderer.width(of: w.text, font: nextLinePreviewNSFont), alignment: .leading)"),
                    true, "下一句断行: 逐字的下一句每个字按 AppKit 量宽,字尾空格不丢")
        expectEqual([sourceHas(columns, ".frame(width: upcomingColumnWidth(g), alignment: .leading)"),
                     sourceHas(sourceBody("private func upcomingColumnWidth", in: overlay),
                               "font: nextLinePreviewNSFont, romaFont: nextLineReadingNSFont")],
                    [true, true], "下一句断行: 逐词列的列宽按图层行的式子用预览字号算,组末尾的空格不丢")
        expectEqual([sourceHas(wordRows, "Text(Self.droppingTrailingWhitespace(w.text))"),
                     sourceHas(columns, "UpcomingGroupText(text: Self.droppingTrailingWhitespace(g.words.map(\\.text).joined()),")
                        && sourceHas(sourceBody("private struct UpcomingGroupText: View {", in: overlay), "Text(text)")],
                    [true, true], "下一句断行: 字尾空格不进 Text,靠右对齐时字不被顶右一格")
        let ratio = sourceBody("private var nextLineBreakWidthRatio: CGFloat", in: overlay)
        expectEqual([sourceHas(ratio, "OverlayNaturalWidth.width(next, font: nextLinePreviewNSFont) / main"),
                     sourceHas(ratio, "guard let next = nextLineText, nextLinePreviewNSFont != playback.overlayNSFonts.main,")],
                    [true, true], "下一句断行: 收窄比例 = 这一句预览字号宽 / 主字号宽,下一句用主字号时不收窄")
    }

    // ---- WrapLayoutMath ----
    //
    // 逐字歌词那个自动换行容器的几何(放在 Core 里才测得到，见「分层边界」)。
    do {
        func sz(_ w: CGFloat, _ h: CGFloat = 10) -> CGSize { CGSize(width: w, height: h) }
        func rowIndices(_ rows: [WrapLayoutMath.Row]) -> [[Int]] { rows.map { $0.indices } }

        // 装得下就一行。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(10), sz(10)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0, 1, 2]], "WrapLayout: 装得下就一行")

        // 装不下就换行。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(60), sz(60), sz(60)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0], [1], [2]], "WrapLayout: 装不下逐个换行")

        // 间距要算进"还装不装得下"里：3 个 30 宽 + 2 个 10 间距 = 110 > 100。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(30), sz(30), sz(30)], maxWidth: 100, horizontalSpacing: 10)),
                    [[0, 1], [2]], "WrapLayout: 间距要计入换行判断")

        // 宽度按整句量、正好卡满:13 个等宽字按词块累加比逐字累加大最后几位(《米店》上下交替实测,30pt 半粗),也要放成一行。
        do {
            let glyph: CGFloat = 28.50563909774436055
            let exact = (0..<13).reduce(CGFloat(0)) { acc, _ in acc + glyph }
            let clusters = [true, true, false, true, false, true, false, true, false, true, false, true, false]
            expectEqual([rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact,
                                                        horizontalSpacing: 0, breakBefore: clusters)).count,
                         rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact,
                                                        horizontalSpacing: 0)).count,
                         rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact - 1,
                                                        horizontalSpacing: 0, breakBefore: clusters)).count],
                        [1, 1, 2], "WrapLayout: 宽度正好卡满时浮点误差不折行;真差 1pt 照样折")
        }

        // 单个元素本身就超宽时，必须独占一行且**保留**——这正是"长歌词行整行变成一串
        // 省略号"那个 bug 的修法。谁要是在这里加个"太宽就跳过"，这条会立刻红。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(500)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0]], "WrapLayout: 单个超宽元素独占一行,不能被丢掉")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(500), sz(10)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0], [1], [2]], "WrapLayout: 超宽元素夹在中间也不丢")

        // 断点按另一组宽度定(下一句预览按开唱后主字号的宽度断),行宽行高按画出来的尺寸报。
        let small = [sz(30, 7), sz(30, 7), sz(30, 7)]
        let split = WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45], maxWidth: 100, horizontalSpacing: 0)
        expectEqual(rowIndices(split), [[0, 1], [2]], "按主字号断: 小字号一行放得下,按主字号的宽度断成两行")
        expectEqual(split.map(\.width), [60, 30], "按主字号断: 行宽按画出来的尺寸")
        expectEqual(split.map(\.height), [7, 7], "按主字号断: 行高按画出来的尺寸")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45], maxWidth: 100,
                                                   horizontalSpacing: 0, breakBefore: [true, false, true])),
                    [[0, 1], [2]], "按主字号断: 守同一份断行禁则")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45, 45, 45], maxWidth: 100,
                                                   horizontalSpacing: 0)),
                    [[0, 1, 2]], "按主字号断: 个数对不上按自己的尺寸断")

        // 行内对齐扣掉行尾那一项的末尾空白:靠右的行贴右边,居中的行不左偏。
        let words = [sz(40), sz(40)]
        let wordRows = WrapLayoutMath.rows(sizes: words, maxWidth: 100, horizontalSpacing: 0)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 10)
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .trailing,
                                              trailingSpaces: [4, 4]).map(\.origin.x), [24, 64],
                    "行尾空白: 靠右的行扣掉最后一项的末尾空白再贴右")
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .center,
                                              trailingSpaces: [4, 4]).map(\.origin.x), [12, 52],
                    "行尾空白: 居中的行按去掉末尾空白的宽居中")
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .trailing,
                                              trailingSpaces: [4]).map(\.origin.x), [20, 60],
                    "行尾空白: 个数对不上不扣")

        // 画的时候按多宽折行:跟定高度时的提议宽度只差像素对齐那一点,就按提议宽度折。
        expectEqual(WrapLayoutMath.drawWidth(sized: 261.1, bounds: 260.5), 261.1, "折行宽: 只差像素对齐那一点时按定高度那次的宽度")
        expectEqual(WrapLayoutMath.drawWidth(sized: 261.1, bounds: 300), 300, "折行宽: 真换了宽度就按实际宽度")
        expectEqual(WrapLayoutMath.drawWidth(sized: nil, bounds: 260.5), 260.5, "折行宽: 没量过就按实际宽度")
        // 8 个 32pt 的字、两侧各 2.4pt 描边预留:按提议宽度折是一行,按 1 倍屏对齐到 260pt 的宽度折是两行(差 0.8pt,
        // 超过折行容差;高度只留了一行,多出来那行就压到下面);按 drawWidth 折跟定高度时一样是一行。
        let eight = Array(repeating: sz(32), count: 8)
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: 261.1 - 4.8, horizontalSpacing: 0).count, 1,
                    "折行宽: 定高度时按提议宽度折成一行")
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: 260 - 4.8, horizontalSpacing: 0).count, 2,
                    "折行宽: 按对齐后的宽度会多折一行")
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: WrapLayoutMath.drawWidth(sized: 261.1, bounds: 260.5) - 4.8,
                                        horizontalSpacing: 0).count, 1,
                    "折行宽: 按 drawWidth 折,画出来的行数跟定高度时一样")

        // 空输入不该炸，也不该造出一个空行。
        expectEqual(WrapLayoutMath.rows(sizes: [], maxWidth: 100, horizontalSpacing: 0).count, 0,
                    "WrapLayout: 空输入没有行")

        // 逐字歌词的英文按音节切:只在词边界断,一个词不拆到两行。
        let syllables = ["beau", "ti", "ful ", "girl"]
        let breaks = WrapLayoutMath.breakOpportunities(texts: syllables)
        expectEqual(breaks, [true, false, false, true], "WrapLayout: 音节之间不能断,空白后能断")
        // 「a beautiful」:逐项贪心会排成 [a beau ti][ful],按词排是 [a][beautiful]。
        let wordLead = WrapLayoutMath.breakOpportunities(texts: ["a ", "beau", "ti", "ful"])
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(20), sz(30), sz(20), sz(30)], maxWidth: 90,
                                                   horizontalSpacing: 0, breakBefore: wordLead)),
                    [[0], [1, 2, 3]], "WrapLayout: 装不下整词时整词换行")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(30), sz(20), sz(30), sz(30)], maxWidth: 90,
                                                   horizontalSpacing: 0, breakBefore: breaks)),
                    [[0, 1, 2], [3]], "WrapLayout: 按词折行,不在音节中间断")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(30), sz(20), sz(30)], maxWidth: 50,
                                                   horizontalSpacing: 0,
                                                   breakBefore: [true, true, false, false])),
                    [[0], [1, 2], [3]], "WrapLayout: 一个词独占一行都放不下时退回逐项断")
        // 中文逐字、中英混排:汉字两侧都能断。
        expectEqual(WrapLayoutMath.breakOpportunities(texts: ["你", "好", "a", "b", "-", "c"]),
                    [true, false, true, false, false, true], "WrapLayout: 汉字跟拉丁字母之间能断、一个词(「你好」)中间不断,连字符后能断")

        // 长音强调:一个词的几个 token 都绕整词中心放大,放大后首尾仍然相接(不互相压住)。
        do {
            let widths = [10.0, 30.0]
            let xs = LyricsWordEmphasis.scaleAnchorXs(widths: widths)
            expectEqual(xs, [2.0, 1.0 / 3.0], "emphasis: 锚点都落在整词中心")
            let scale = 1.07
            func scaled(_ start: Double, _ w: Double, _ ax: Double) -> (Double, Double) {
                let pivot = start + ax * w
                return (pivot + (start - pivot) * scale, pivot + (start + w - pivot) * scale)
            }
            let first = scaled(0, widths[0], xs[0])
            let second = scaled(widths[0], widths[1], xs[1])
            expectEqual(abs(first.1 - second.0) < 1e-9, true, "emphasis: 放大后相邻 token 首尾相接")
            expectEqual(LyricsWordEmphasis.scaleAnchorXs(widths: [0, 20]), [0.5, 0.5],
                        "emphasis: 零宽 token 取 0.5")
        }
        // 没有宽度约束时的兜底尺寸:全部铺成一行,宽 = 各宽之和 + (n-1) 个间距,高 = 最高那个。
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [sz(30, 10), sz(40, 24), sz(20, 12)], horizontalSpacing: 5),
                    CGSize(width: 100, height: 24), "WrapLayout: 无约束尺寸 = 宽之和 + 间距,高取最大")
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [sz(30, 10)], horizontalSpacing: 5),
                    CGSize(width: 30, height: 10), "WrapLayout: 单个元素不加间距")
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [], horizontalSpacing: 5), .zero,
                    "WrapLayout: 空输入尺寸为 0,不出负数间距")

        // 行高取本行最高的那个；总高度 = 各行行高 + 行距。
        let twoRows = WrapLayoutMath.totalSize(
            sizes: [sz(60, 20), sz(60, 30)], maxWidth: 100, horizontalSpacing: 0, verticalSpacing: 5)
        expectEqual(twoRows, CGSize(width: 100, height: 55), "WrapLayout: 两行高度 = 20+30+5 行距")

        // 三种对齐：同一行内容宽 60、容器宽 100，剩 40 的空隙。
        func firstX(_ alignment: WrapLayoutMath.RowAlignment) -> CGFloat {
            WrapLayoutMath.placements(
                sizes: [sz(60)], bounds: CGRect(x: 0, y: 0, width: 100, height: 50),
                horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: alignment
            ).first?.origin.x ?? -1
        }
        expectEqual(firstX(.leading), 0, "WrapLayout: leading 贴左")
        expectEqual(firstX(.center), 20, "WrapLayout: center 居中")
        expectEqual(firstX(.trailing), 40, "WrapLayout: trailing 贴右")

        // bounds 不是从原点开始时，位置要跟着平移（悬浮窗里就不是原点）。
        let offsetPlacement = WrapLayoutMath.placements(
            sizes: [sz(60)], bounds: CGRect(x: 7, y: 3, width: 100, height: 50),
            horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: .leading).first
        expectEqual(offsetPlacement?.origin.x, 7, "WrapLayout: 位置跟随 bounds.minX")

        // 行内竖直居中：本行高 30，这个元素高 10，应该往下让 10。
        let vcenter = WrapLayoutMath.placements(
            sizes: [sz(10, 10), sz(10, 30)], bounds: CGRect(x: 0, y: 0, width: 100, height: 50),
            horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: .leading)
        expectEqual(vcenter.first?.origin.y, 10, "WrapLayout: 矮的元素在行内竖直居中")

        // 全局不变式：顺序保持、每个元素都被放置、不会超出 bounds 左边界、y 不倒退。
        var orderOK = true, allPlaced = true, noLeftOverflow = true, noOverlap = true
        for count in 1...12 {
            var sizes: [CGSize] = []
            for i in 0..<count {
                let w: CGFloat = CGFloat(20 + (i * 13) % 70)
                let h: CGFloat = CGFloat(10 + (i * 7) % 20)
                sizes.append(sz(w, h))
            }
            for alignment in [WrapLayoutMath.RowAlignment.leading, .center, .trailing] {
                let bounds = CGRect(x: 5, y: 5, width: 120, height: 500)
                let ps = WrapLayoutMath.placements(
                    sizes: sizes, bounds: bounds, horizontalSpacing: 3, verticalSpacing: 2,
                    rowAlignment: alignment)
                if ps.count != sizes.count { allPlaced = false }
                let indices: [Int] = ps.map { $0.index }
                if indices != Array(0..<sizes.count) { orderOK = false }
                for p in ps where p.origin.x < bounds.minX - 1e-9 { noLeftOverflow = false }
                // 不许有任何两个元素叠在一起。比"y 单调"强,也比它正确 —— 行内是**竖直
                // 居中**的,同一行里矮的元素 y 本来就比高的大,逐个比 y 会误判成倒退。
                for a in 0..<ps.count {
                    for b in (a + 1)..<ps.count {
                        let ra = CGRect(origin: ps[a].origin, size: ps[a].size)
                        let rb = CGRect(origin: ps[b].origin, size: ps[b].size)
                        if ra.insetBy(dx: 1e-6, dy: 1e-6).intersects(rb.insetBy(dx: 1e-6, dy: 1e-6)) {
                            noOverlap = false
                        }
                    }
                }
            }
        }
        expectEqual(allPlaced, true, "WrapLayout: 每个元素都要被放置,一个都不能少")
        expectEqual(orderOK, true, "WrapLayout: 顺序必须保持")
        expectEqual(noLeftOverflow, true, "WrapLayout: 不会跑到 bounds 左边界外")
        expectEqual(noOverlap, true, "WrapLayout: 任意两个元素都不重叠")

        // ---- contentBounds:文字真正占据的矩形(给「指针划过歌词才让开」当命中判据) ----
        //
        // 跟 totalSize 是两回事:那个恒返回 maxWidth(撑满是刻意的,对唱左右对齐要靠它),
        // 这个返回内容自己的包围盒。 hover 判据不能用整个窗口矩形:指针在歌词**附近**的
        // 空白处也会触发淡出。
        do {
            let bounds = CGRect(x: 0, y: 0, width: 200, height: 40)
            // 单行、宽 60:三种对齐分别贴左 / 居中 / 贴右
            let one = WrapLayoutMath.rows(sizes: [sz(60, 20)], maxWidth: 200, horizontalSpacing: 0)
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 0, y: 0, width: 60, height: 20), "内容矩形: 靠左时贴左缘")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .center),
                CGRect(x: 70, y: 0, width: 60, height: 20), "内容矩形: 居中时两边等分")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .trailing),
                CGRect(x: 140, y: 0, width: 60, height: 20), "内容矩形: 靠右时贴右缘")
            // 多行:宽度取最宽那行,高度含行距
            let two = WrapLayoutMath.rows(sizes: [sz(120, 20), sz(120, 20)], maxWidth: 150, horizontalSpacing: 0)
            expectEqual(two.count, 2, "内容矩形: 前置条件——两个 120 宽在 150 里装不下,折成两行")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: two, bounds: CGRect(x: 0, y: 0, width: 150, height: 50),
                                             verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 0, y: 0, width: 120, height: 42), "内容矩形: 多行取最宽行 + 行距计入高度")
            // bounds 原点非零时跟着平移
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: CGRect(x: 30, y: 7, width: 200, height: 40),
                                             verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 30, y: 7, width: 60, height: 20), "内容矩形: 跟随 bounds 原点平移")
            // 退化输入不产生垃圾矩形
            expectEqual(
                WrapLayoutMath.contentBounds(rows: [], bounds: bounds, verticalSpacing: 2, rowAlignment: .center),
                .zero, "内容矩形: 没有行时返回 zero")
            // 内容比容器宽时钳到容器宽(不往外溢出,否则热区会盖到窗口之外)
            let wide = WrapLayoutMath.rows(sizes: [sz(300, 20)], maxWidth: 200, horizontalSpacing: 0)
            expectEqual(
                WrapLayoutMath.contentBounds(rows: wide, bounds: bounds, verticalSpacing: 2, rowAlignment: .leading).width,
                200, "内容矩形: 单个超宽子视图不让矩形溢出容器")
        }

    }

    // ---- OverlayPlacement ----
    //
    // 拔掉外接屏之后悬浮窗还找得回来吗。这台开发机只有一块内置屏，"两块屏拔掉一块"没法真机
    // 复现，这些断言是唯一覆盖它的手段。
    // 测试里不关心菜单栏和 Dock 时,一块屏的整屏和可见区取同一个矩形。
    func area(_ r: CGRect) -> OverlayPlacement.ScreenArea { .init(frame: r, visibleFrame: r) }

    do {
        let mainScreen = CGRect(x: 0, y: 0, width: 1470, height: 900)
        let secondScreen = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        let overlaySize = CGSize(width: 900, height: 166)

        // 窗口好端端待在主屏上：不该动它。
        let onMain = CGRect(origin: CGPoint(x: 285, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: onMain, screens: [area(mainScreen)]) == nil, true,
                    "OverlayPlacement: 窗口在屏内不动它")

        // 窗口在副屏上，两块屏都在：同样不该动。
        let onSecond = CGRect(origin: CGPoint(x: 1600, y: 100), size: overlaySize)
        expectEqual(
            OverlayPlacement.repositionIfOffscreen(frame: onSecond, screens: [area(mainScreen), area(secondScreen)]) == nil, true,
            "OverlayPlacement: 窗口在副屏上、副屏还在,不动它")

        // 同一个窗口，副屏被拔掉 —— 这就是这次要修的场景。
        let rescued = OverlayPlacement.repositionIfOffscreen(frame: onSecond, screens: [area(mainScreen)])
        expectEqual(rescued?.x, 570, "OverlayPlacement: 拔掉副屏后夹回主屏右边界内 (1470-900)")
        expectEqual(rescued?.y, 100, "OverlayPlacement: y 本来就在范围内,保持不变")

        // 保守判据：用户主动把窗口拖到边缘、只露一部分，是正常用法，不许"纠正"。
        // 露出 200pt 宽，远超 60pt 阈值。
        let mostlyOff = CGRect(origin: CGPoint(x: 1270, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: mostlyOff, screens: [area(mainScreen)]) == nil, true,
                    "OverlayPlacement: 只露一部分但够得着,不动它")

        // 只剩 30pt 露在屏内，低于 60pt 阈值 → 救回来。
        let slivered = CGRect(origin: CGPoint(x: 1440, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: slivered, screens: [area(mainScreen)]) != nil, true,
                    "OverlayPlacement: 只剩一丝可见时救回来")

        // 窗口比屏幕还宽：夹取不能把它推到右边界外面去（先 max 再 min 的顺序问题）。
        let tooWide = CGRect(x: 3000, y: 100, width: 2000, height: 166)
        let clampedWide = OverlayPlacement.clamped(frame: tooWide, into: mainScreen)
        expectEqual(clampedWide.x, 0, "OverlayPlacement: 比屏还宽时贴左边,不能被推出右边界")

        // 屏幕原点不是 (0,0) 时也要跟着走（多屏排列里副屏常有负坐标）。
        let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let strayFrame = CGRect(x: -5000, y: 0, width: 900, height: 166)
        expectEqual(OverlayPlacement.clamped(frame: strayFrame, into: leftScreen).x, -1920,
                    "OverlayPlacement: 夹取跟随屏幕自己的原点,不假设从 0 开始")

        // 窗口比阈值还小时，阈值要退让到窗口尺寸，否则它永远判不出"可见"。
        let tiny = CGRect(x: 10, y: 10, width: 20, height: 10)
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: tiny, screens: [area(mainScreen)]), true,
                    "OverlayPlacement: 比阈值还小的窗口只要整个在屏内就算可见")
        // 露出多少才算够:宽 ≥ 60 且高 ≥ 30,两样缺一不可;跨两块屏时看任意一块。
        let main1920 = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let peek = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 446, height: 154) }
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(1920 - 60, 500), screens: [area(main1920)]), true,
                    "OverlayPlacement: 右边只露 60pt 仍算够得着")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(1920 - 59, 500), screens: [area(main1920)]), false,
                    "OverlayPlacement: 右边只露 59pt 不够")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(500, 1080 - 29), screens: [area(main1920)]), false,
                    "OverlayPlacement: 宽度够但只露 29pt 高也不够")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(5000, 5000), screens: [area(main1920)]), false,
                    "OverlayPlacement: 完全不沾屏不可见")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(-300, 500),
                                                           screens: [area(main1920), area(CGRect(x: -1920, y: 0, width: 1920, height: 1080))]),
                    true, "OverlayPlacement: 落在副屏上也算可见")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(100, 100), screens: []), false,
                    "OverlayPlacement: 没有屏幕时不算可见")

        // 一块屏都没有（理论上不会发生）时别崩、别乱动。
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: onMain, screens: []) == nil, true,
                    "OverlayPlacement: 没有任何屏幕时不动")

        // 夹取结果跟原位置相同时不返回移动 —— 免得白白触发一次位置持久化。
        let exactlyAtEdge = CGRect(origin: CGPoint(x: 570, y: 100), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: exactlyAtEdge, screens: [area(mainScreen)]) == nil, true,
                    "OverlayPlacement: 已经在合法位置时不发多余的移动")
    }

    // ---- OverlayPlacement:启动还原不许跨屏搬家 ----
    //
    // 用户主诉"悬浮歌词经常在我主屏幕和副屏幕之间切换位置"的那条根因。几何全部取自这台机器的
    // 真实读数,不是编的:
    //   内置屏 visibleFrame = (0, 70, 1470, 853)      —— NSScreen.main
    //   外接屏 visibleFrame = (-526, 956, 2560, 1440)
    //   盘上锚点 np:overlayPositionTop = "849.0,1202.0"(x, 顶边),窗口宽 900、初始高 120
    // 旧代码在 restoredOrigin 里把这个锚点无条件夹进 NSScreen.main.visibleFrame,于是每次启动
    // 都把好端端待在外接屏上的窗口拽回内置屏 (570, 803);用户拖回去,下次启动再拽一次。
    do {
        let builtIn = OverlayPlacement.ScreenArea(frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                  visibleFrame: CGRect(x: 0, y: 70, width: 1470, height: 853))
        let external = area(CGRect(x: -526, y: 956, width: 2560, height: 1440))
        let size = CGSize(width: 900, height: 120)
        // 锚点存的是顶边,还原成 AppKit 的左下角 origin:1202 − 120 = 1082。
        let saved = CGRect(origin: CGPoint(x: 849, y: 1082), size: size)

        // 两块屏都在 → 原样保留,一个点都不许动(这是这次修的主判据)。
        let kept = OverlayPlacement.restored(frame: saved, screens: [builtIn, external])
        expectEqual(kept.origin.x, 849, "OverlayPlacement: 副屏上的锚点原样保留 x")
        expectEqual(kept.origin.y, 1082, "OverlayPlacement: 副屏上的锚点原样保留 y")
        expectEqual(kept.wasRescued, false, "OverlayPlacement: 看得见就不算救援")

        // 外接屏不在了(拔掉/休眠)→ 才允许借主屏摆,并且标记成"借来的"(调用方据此不写盘)。
        let rescued = OverlayPlacement.restored(frame: saved, screens: [builtIn])
        expectEqual(rescued.origin.x, 570, "OverlayPlacement: 一块屏都看不见时夹回主屏 (1470-900)")
        expectEqual(rescued.origin.y, 803, "OverlayPlacement: 一块屏都看不见时夹回主屏 (923-120)")
        expectEqual(rescued.wasRescued, true, "OverlayPlacement: 借屏落位必须标记出来")

        // 一块屏都枚举不到(理论上不会发生)→ 原样返回,别摆到凭空算出来的坐标上。
        let noScreens = OverlayPlacement.restored(frame: saved, screens: [])
        expectEqual(noScreens.origin.y, 1082, "OverlayPlacement: 没有屏幕时不动锚点")
        expectEqual(noScreens.wasRescued, false, "OverlayPlacement: 没有屏幕时不算救援")

        // hostVisibleFrame:窗口自身的钳制要按**它落在的那块屏**算,不是按 NSScreen.main。
        let host = OverlayPlacement.hostVisibleFrame(of: saved, screens: [builtIn, external])
        expectEqual(host?.minY, 956, "OverlayPlacement: 副屏上的窗口拿到副屏的可见区域")
        // 跨在两块屏之间时取相交面积大的那块:内置屏 200×23=4600,外接屏 200×144=28800。
        let straddling = CGRect(x: 0, y: 900, width: 200, height: 200)
        expectEqual(OverlayPlacement.hostVisibleFrame(of: straddling, screens: [builtIn, external])?.minY, 956,
                    "OverlayPlacement: 跨屏时取相交面积更大的那块")
        // 一块都不沾 → nil,调用方据此"那就不夹了",而不是硬按主屏算把窗口往主屏方向推。
        let nowhere = CGRect(x: 9000, y: 9000, width: 100, height: 100)
        expectEqual(OverlayPlacement.hostVisibleFrame(of: nowhere, screens: [builtIn, external]) == nil, true,
                    "OverlayPlacement: 不沾任何屏时没有可信边界")
    }

    // ---- OverlayPlacement:放在 Dock 旁边、低于 Dock 顶边的窗口启动时不被推上去(04 章决策 117) ----
    //
    // 几何取这台机器内置屏的真实读数:整屏 (0, 0, 1470, 956),可见区 (0, 74, 1470, 849)(Dock 在底部占 74pt、
    // 菜单栏 33pt)。Dock 在底边时 visibleFrame 扣掉的是整个屏宽那一条,按它判可见,整个在这条里的窗口会被救回可见区。
    do {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let bottomDock = OverlayPlacement.ScreenArea(frame: screen, visibleFrame: CGRect(x: 0, y: 74, width: 1470, height: 849))
        expectEqual(bottomDock.reachable, CGRect(x: 0, y: 0, width: 1470, height: 923),
                    "Dock 旁: 能待的范围 = 整屏扣掉菜单栏,Dock 那条算在内")

        // 存的锚点 "1160,60"、窗口 300×120:窗口在 y −60…60,一半伸出屏幕底边,整个低于 Dock 顶边。
        let besideDock = CGRect(x: 1160, y: -60, width: 300, height: 120)
        let kept = OverlayPlacement.restored(frame: besideDock, screens: [bottomDock])
        expectEqual(kept.origin, besideDock.origin, "Dock 旁: 整个低于 Dock 顶边的窗口启动时原样保留")
        expectEqual(kept.wasRescued, false, "Dock 旁: 不算救援")
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: besideDock, screens: [bottomDock]) == nil, true,
                    "Dock 旁: 屏幕参数变了的对账也不动它")
        expectEqual(OverlayPlacement.hostVisibleFrame(of: besideDock, screens: [bottomDock]), bottomDock.visibleFrame,
                    "Dock 旁: 认得出窗口在这块屏上,钳制用这块屏的可见区")
        // 屏内只剩 29pt 高:够不着,救回来。
        let barelyIn = CGRect(x: 1160, y: -91, width: 300, height: 120)
        expectEqual(OverlayPlacement.restored(frame: barelyIn, screens: [bottomDock]).wasRescued, true,
                    "Dock 旁: 伸出屏幕底边、屏内只剩 29pt 时仍救回")

        // 菜单栏那条仍然避开:窗口在屏内只露在菜单栏后面(923 以上)的 23pt,算看不见,救回可见区。
        let underMenuBar = CGRect(x: 100, y: 900, width: 300, height: 120)
        let fromMenuBar = OverlayPlacement.restored(frame: underMenuBar, screens: [bottomDock])
        expectEqual(fromMenuBar.wasRescued, true, "Dock 旁: 只露在菜单栏后面的窗口仍救回")
        expectEqual(fromMenuBar.origin.y, 803, "Dock 旁: 救回时贴可见区顶边 (923−120)")

        // 救援落点仍按可见区:屏幕没了的窗口救回主屏时不落进 Dock 那条。
        let lostBelow = CGRect(x: 100, y: -900, width: 300, height: 120)
        let rescued = OverlayPlacement.restored(frame: lostBelow, screens: [bottomDock])
        expectEqual(rescued.wasRescued, true, "Dock 旁: 屏幕没了照样救援")
        expectEqual(rescued.origin.y, 74, "Dock 旁: 救回时夹进可见区,落在 Dock 顶边之上")
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: lostBelow, screens: [bottomDock])?.y, 74,
                    "Dock 旁: 对账救援同样夹进可见区")

        // Dock 在左边:可见区扣掉左边 80pt 那一条,放在那条里的窗口同样保留。
        let leftDock = OverlayPlacement.ScreenArea(frame: screen, visibleFrame: CGRect(x: 80, y: 0, width: 1390, height: 923))
        let besideLeftDock = CGRect(x: -100, y: 30, width: 170, height: 120)
        expectEqual(OverlayPlacement.restored(frame: besideLeftDock, screens: [leftDock]).wasRescued, false,
                    "Dock 旁: Dock 在左边时放在那条里的窗口保留")
        expectEqual(leftDock.reachable, CGRect(x: 0, y: 0, width: 1470, height: 923),
                    "Dock 旁: Dock 在侧边时能待的范围同样是整屏扣掉菜单栏")

        // 外接屏在上方:Dock 那条里的窗口认的是内置屏,不是因为不沾可见区就返回 nil。
        let external = area(CGRect(x: -553, y: 956, width: 2560, height: 1440))
        expectEqual(OverlayPlacement.hostVisibleFrame(of: besideDock, screens: [external, bottomDock]),
                    bottomDock.visibleFrame, "Dock 旁: 多屏时按能待的范围认宿主屏")
    }

    // ---- 位置预设:自由 / 顶部居中 / 底部居中 ----
    //
    // 几何取这台机器内置屏的真实 visibleFrame (0, 70, 1470, 853):Dock 在底部占掉 70pt,菜单栏在
    // 顶上扣掉之后可见区顶边在 923。窗口 488×120(默认宽 / 地板高)。
    do {
        let screen = CGRect(x: 0, y: 70, width: 1470, height: 853)
        let size = CGSize(width: 488, height: 120)

        // 模式本身:rawValue 是持久化格式,别改;默认 free 才能让老用户零迁移。
        expectEqual(OverlayPlacementMode(rawValue: "free"), .free, "位置预设: rawValue free")
        expectEqual(OverlayPlacementMode(rawValue: "topCenter"), .topCenter, "位置预设: rawValue topCenter")
        expectEqual(OverlayPlacementMode(rawValue: "bottomCenter"), .bottomCenter, "位置预设: rawValue bottomCenter")
        expectEqual(OverlayPlacementMode.free.isPreset, false, "位置预设: free 不是预设")
        expectEqual(OverlayPlacementMode.topCenter.isPreset, true, "位置预设: topCenter 是预设")
        expectEqual(OverlayPlacementMode.bottomCenter.anchorsBottom, true, "位置预设: 只有 bottomCenter 守底边")
        expectEqual(OverlayPlacementMode.topCenter.anchorsBottom, false, "位置预设: topCenter 守顶边")
        expectEqual(OverlayPlacementMode.free.anchorsBottom, false, "位置预设: free 守顶边(现状)")
        expectEqual(OverlayPlacementMode.allCases.count, 3, "位置预设: 三档")

        // 自由:没有预设落点,调用方"那就别动"。
        expectEqual(OverlayPlacement.presetFrame(mode: .free, size: size, visibleFrame: screen) == nil, true,
                    "位置预设: free 不给落点")

        // 顶部居中 = x 居中、顶边贴着可见区顶(菜单栏底)。
        let top = OverlayPlacement.presetFrame(mode: .topCenter, size: size, visibleFrame: screen)
        expectEqual(top?.midX, 735, "位置预设: 顶部居中 x 居中 (1470/2)")
        expectEqual(top?.maxY, 923, "位置预设: 顶部居中顶边贴着可见区顶(菜单栏底边)")
        expectEqual(top?.size.height, 120, "位置预设: 顶部居中不改尺寸")
        expectEqual(OverlayPlacement.presetTopMargin, 0, "位置预设: 顶部边距 0(卡片贴着菜单栏,不是默认落点那个 40)")
        expectEqual(OverlayPlacement.presetBottomMargin, 0, "位置预设: 底部边距 0(卡片贴着 Dock 顶)")

        // 底部居中 = 底边贴着可见区底边(Dock 顶)。
        let bottom = OverlayPlacement.presetFrame(mode: .bottomCenter, size: size, visibleFrame: screen)
        expectEqual(bottom?.midX, 735, "位置预设: 底部居中 x 居中")
        expectEqual(bottom?.minY, 70, "位置预设: 底部居中底边贴着可见区底(Dock 顶)")
        expectEqual(bottom?.size.width, 488, "位置预设: 底部居中不改尺寸")

        // 屏幕原点不是 (0,0)(外接屏常有负坐标)时跟着屏走。
        let external = CGRect(x: -526, y: 956, width: 2560, height: 1440)
        let onExternal = OverlayPlacement.presetFrame(mode: .bottomCenter, size: size, visibleFrame: external)
        expectEqual(onExternal?.midX, external.midX, "位置预设: 外接屏上按外接屏居中")
        expectEqual(onExternal?.minY, 956, "位置预设: 外接屏上贴外接屏的底边")

        // 跟随当前窗口:换屏后保持在屏内的相对位置,所有屏共用一份;放不下时夹进目标屏。
        let builtIn = CGRect(x: 0, y: 70, width: 1470, height: 853)
        let leftThird = CGRect(x: 1470 * 0.3 - 244, y: 923 - 85 - 120, width: 488, height: 120)
        let followed = OverlayPlacement.relocated(frame: leftThird, from: builtIn, to: external)
        expectEqual(abs(followed.midX - (external.minX + 0.3 * external.width)) < 0.001, true,
                    "跟随当前窗口: 中心横坐标按可见区宽的比例换算")
        expectEqual(abs((external.maxY - followed.maxY) - 85.0 / 853 * 1440) < 0.001, true,
                    "跟随当前窗口: 顶边离可见区顶边的距离按可见区高的比例换算")
        expectEqual(followed.size, leftThird.size, "跟随当前窗口: 不改尺寸")
        let back = OverlayPlacement.relocated(frame: followed, from: external, to: builtIn)
        expectEqual(abs(back.minX - leftThird.minX) < 0.001 && abs(back.maxY - leftThird.maxY) < 0.001, true,
                    "跟随当前窗口: 搬过去再搬回来回到原位")
        let rightEdge = CGRect(x: 1470 - 488, y: 500, width: 488, height: 120)
        let narrow = CGRect(x: 2000, y: 0, width: 600, height: 400)
        let squeezed = OverlayPlacement.relocated(frame: rightEdge, from: builtIn, to: narrow)
        expectEqual(squeezed.maxX <= narrow.maxX && squeezed.minX >= narrow.minX && squeezed.minY >= narrow.minY
                    && squeezed.maxY <= narrow.maxY, true, "跟随当前窗口: 靠边的窗口到了窄屏上整个夹进可见区")

        // 认焦点屏:窗口服务器坐标(主屏左上原点、y 往下)翻成 AppKit 坐标再按重叠面积挑屏。布局照真机:外接屏在内置屏上方、往左错开。
        let screenFrames = [CGRect(x: 0, y: 0, width: 1470, height: 956), CGRect(x: -553, y: 956, width: 2560, height: 1440)]
        expectEqual(OverlayPlacement.screenIndex(ofWindowBounds: CGRect(x: 0, y: 33, width: 1470, height: 845), screens: screenFrames), 0,
                    "认焦点屏: 内置屏上铺满的窗口在内置屏")
        expectEqual(OverlayPlacement.screenIndex(ofWindowBounds: CGRect(x: -300, y: -1200, width: 800, height: 600), screens: screenFrames), 1,
                    "认焦点屏: y 为负(主屏上方)的窗口在外接屏")
        expectEqual(OverlayPlacement.screenIndex(ofWindowBounds: CGRect(x: 100, y: -100, width: 400, height: 400), screens: screenFrames), 0,
                    "认焦点屏: 跨两块屏时归重叠多的那块")
        expectEqual(OverlayPlacement.screenIndex(ofWindowBounds: CGRect(x: 100, y: -300, width: 400, height: 400), screens: screenFrames), 1,
                    "认焦点屏: 跨两块屏、上半截多时归外接屏")
        expectEqual(OverlayPlacement.screenIndex(ofWindowBounds: CGRect(x: 5000, y: 5000, width: 100, height: 100), screens: screenFrames), nil,
                    "认焦点屏: 一块屏都不沾时不认")

        // 跟随当前窗口在后台问焦点屏,问着时新来的请求并成一个(ActiveScreenAsk):有一个要跟就跟,有一个要 force 就 force。
        expectEqual([ActiveScreenAsk.check.merged(with: .check), ActiveScreenAsk.check.merged(with: .follow(force: false)),
                     ActiveScreenAsk.follow(force: true).merged(with: .check), ActiveScreenAsk.follow(force: false).merged(with: .follow(force: true)),
                     ActiveScreenAsk.follow(force: false).merged(with: .follow(force: false))],
                    [.check, .follow(force: false), .follow(force: true), .follow(force: true), .follow(force: false)],
                    "跟随当前窗口: 排着的请求并成一个,跟和 force 都不丢")
        // 跟随当前窗口的换屏判据(ActiveScreenSettle):换了先等,稳定够久才跟;跟着的那块不再触发。
        do {
            var settle = ActiveScreenSettle()
            let t0 = Date(timeIntervalSince1970: 1_000_000)
            let half = ActiveScreenSettle.delay / 2
            expectEqual(settle.observe("A", at: t0), .none, "换屏判据: 还没开始盯时看到什么都不动")
            settle.start()
            expectEqual(settle.observe("A", at: t0), .wait, "换屏判据: 还没跟过时看到一块屏,先等")
            expectEqual(settle.observe("A", at: t0.addingTimeInterval(half)), .none, "换屏判据: 没稳定够久不跟")
            expectEqual(settle.observe("A", at: t0.addingTimeInterval(ActiveScreenSettle.delay)), .follow, "换屏判据: 稳定够久了跟过去")
            settle.followed("A")
            expectEqual(settle.observe("A", at: t0.addingTimeInterval(5)), .none, "换屏判据: 已经在这块屏上不再触发")
            expectEqual(settle.observe("B", at: t0.addingTimeInterval(6)), .wait, "换屏判据: 换到另一块,先等")
            expectEqual(settle.observe("A", at: t0.addingTimeInterval(6 + half)), .none, "换屏判据: 又切回原来那块,作罢")
            expectEqual(settle.observe("B", at: t0.addingTimeInterval(7)), .wait, "换屏判据: 再切过去从头计时")
            expectEqual(settle.observe("C", at: t0.addingTimeInterval(7 + half)), .wait, "换屏判据: 等着时又换一块,按新的从头等")
            expectEqual(settle.observe("C", at: t0.addingTimeInterval(7 + half + ActiveScreenSettle.delay)), .follow,
                        "换屏判据: 新的那块稳定够久跟过去")
            expectEqual(settle.observe("D", at: t0.addingTimeInterval(10)), .wait, "换屏判据: 等着另一块")
            settle.followed("C")
            expectEqual(settle.observe("D", at: t0.addingTimeInterval(10 + ActiveScreenSettle.delay + 1)), .wait,
                        "换屏判据: 当场跟过一次(屏幕参数变了)之后,等着的那块从头计时")
            settle.stop()
            expectEqual(settle.observe("D", at: t0.addingTimeInterval(21)), .none,
                        "换屏判据: 停止盯之后(关掉跟随、宿主藏起来),之前排下的复查到点了也不搬")
            settle.start()
            expectEqual(settle.observe("D", at: t0.addingTimeInterval(22)), .wait, "换屏判据: 重新开始盯,等着的那块作废、从头等")
            settle.followed("C")
            settle.reset()
            expectEqual(settle.followedID, nil, "换屏判据: 重新打开开关忘掉跟过的屏")
            expectEqual(settle.observe("C", at: t0.addingTimeInterval(30)), .wait, "换屏判据: 重新打开之后同一块屏也要跟一次")
        }

        // 「自由」模式控制排放卡片上方还是下方,按卡片位置判:卡片上方放得下整个槽位才放上方。
        let slot = OverlayPlacement.controlsSlotHeight
        expectEqual(slot, 30, "控制排翻面: 槽位高 = 胶囊 22 + 上下各 4")
        expectEqual(OverlayPlacement.controlsBelowCard(cardTop: screen.maxY - slot, visibleTop: screen.maxY), false,
                    "控制排翻面: 卡片上方正好放得下一个槽位时放上方")
        expectEqual(OverlayPlacement.controlsBelowCard(cardTop: screen.maxY - slot + 1, visibleTop: screen.maxY), true,
                    "控制排翻面: 卡片上方差 1pt 放不下时放下方")
        expectEqual(OverlayPlacement.controlsBelowCard(cardTop: screen.maxY + 10, visibleTop: screen.maxY), true,
                    "控制排翻面: 卡片伸进菜单栏时放下方")
        // 卡片离可见区顶边 0~60pt 每个位置都停得住:按卡片定好上下、换算出窗口顶边,卡片顶边原样回来,
        // 槽位放上方时不伸进菜单栏。
        var stuckGaps: [CGFloat] = []
        for gap in stride(from: CGFloat(0), through: 60, by: 0.5) {
            let card = screen.maxY - gap
            let below = OverlayPlacement.controlsBelowCard(cardTop: card, visibleTop: screen.maxY)
            let windowTop = OverlayPlacement.windowTop(cardTop: card, controlsBelow: below)
            if OverlayPlacement.cardTop(windowTop: windowTop, controlsBelow: below) != card
                || (!below && windowTop > screen.maxY + 0.5) { stuckGaps.append(gap) }
        }
        expectEqual(stuckGaps, [], "控制排翻面: 卡片离菜单栏 0~60pt 的每个位置都停得住")
        // 旧版本按窗口顶边判(碰到可见区顶边就翻)存下的位置,按新判据算上下一样:升级后卡片不挪。
        var flippedOnUpgrade: [CGFloat] = []
        for offset in stride(from: CGFloat(-60), through: 80, by: 0.5) {
            let windowTop = screen.maxY - offset
            let oldBelow = windowTop >= screen.maxY - 0.5
            let card = OverlayPlacement.cardTop(windowTop: windowTop, controlsBelow: oldBelow)
            if OverlayPlacement.controlsBelowCard(cardTop: card, visibleTop: screen.maxY) != oldBelow {
                flippedOnUpgrade.append(offset)
            }
        }
        expectEqual(flippedOnUpgrade, [], "控制排翻面: 旧版本存下的位置按新判据算,上下不变")

        // 松手护位:松手后系统把窗口挪走(拖进菜单栏松手被摆到屏幕正中)就挪回松手的位置。
        let released = CGRect(x: 1100, y: screen.maxY - 120, width: 900, height: 120)
        let anchor = OverlayPlacement.ReleaseAnchor(frame: released, now: 10)
        expectEqual(anchor.restoredOrigin(for: released), nil, "松手护位: 没挪不动")
        expectEqual(anchor.restoredOrigin(for: CGRect(x: 1100.4, y: released.minY - 0.4, width: 900, height: 120)), nil,
                    "松手护位: 亚像素不算挪动")
        expectEqual(anchor.restoredOrigin(for: CGRect(x: 1100, y: released.minY - 40, width: 900, height: 160)), nil,
                    "松手护位: 换行变高守顶边,不算挪动")
        expectEqual(anchor.restoredOrigin(for: CGRect(x: 1100, y: released.minY - 5, width: 900, height: 120)),
                    CGPoint(x: 1100, y: released.minY), "松手护位: 系统往下挪了一点(摆到正中的第一帧)也挪回去")
        expectEqual(anchor.restoredOrigin(for: CGRect(x: 585, y: 300, width: 900, height: 160)),
                    CGPoint(x: 1100, y: screen.maxY - 160), "松手护位: 被摆到正中时挪回去,按当前高度守顶边")
        expectEqual(anchor.expired(at: 10.5), false, "松手护位: 系统那段挪窗口的动画(松手后约 0.35 秒)全程都管")
        expectEqual(anchor.expired(at: 11), true, "松手护位: 一秒后不再管")

        // 增高:守顶边向下长(现状,逐字对得上 updateHeight 原逻辑)。
        let topFrame = top!
        let grownDown = OverlayPlacement.grownFrame(
            current: topFrame, contentHeight: 150.4, minHeight: 120, anchorsBottom: false, visibleFrame: screen)
        expectEqual(grownDown.maxY, topFrame.maxY, "增高: 守顶边时顶边不动")
        expectEqual(grownDown.height, 151, "增高: 高度 = ceil(内容高)")
        expectEqual(grownDown.minX, topFrame.minX, "增高: x 不动")
        // 地板:内容比 120 矮时窗口仍是 120。
        expectEqual(OverlayPlacement.grownFrame(
            current: topFrame, contentHeight: 70, minHeight: 120, anchorsBottom: false, visibleFrame: screen).height,
            120, "增高: 不低于地板")
        // 夹取:守顶边时底边不许越过可见区底边 —— 顶边 911(923−12)、可见区底 70,最多 841。
        let tallDown = OverlayPlacement.grownFrame(
            current: topFrame, contentHeight: 2000, minHeight: 120, anchorsBottom: false, visibleFrame: screen)
        expectEqual(tallDown.minY, 70, "增高: 守顶边时底边夹到可见区底边")
        expectEqual(tallDown.height, topFrame.maxY - 70, "增高: 守顶边时上限 = 顶边 − 可见区底边")

        // 增高:守底边向上长(底部居中)。 手动拖到底边贴着 Dock 顶的窗口
        // 照旧向下长的话,上限 = 顶边 − 可见区底边 = 120 = 地板,一点都长不了,译文直接被裁;
        // 底部预设的底边就贴着 Dock 顶,守顶边同样一点都长不了。
        let flush = CGRect(x: 491, y: 70, width: 488, height: 120)
        let stuck = OverlayPlacement.grownFrame(
            current: flush, contentHeight: 150, minHeight: 120, anchorsBottom: false, visibleFrame: screen)
        expectEqual(stuck.height, 120, "增高: 底边贴 Dock 的窗口守顶边时长不了(坐实 issue #5 的坑)")
        let bottomFrame = bottom!
        let stuckPreset = OverlayPlacement.grownFrame(
            current: bottomFrame, contentHeight: 150, minHeight: 120, anchorsBottom: false, visibleFrame: screen)
        expectEqual(stuckPreset.height, 120, "增高: 底部预设位置守顶边时一点都长不了(底边就是 Dock 顶),150 装不下")
        let grownUp = OverlayPlacement.grownFrame(
            current: bottomFrame, contentHeight: 150, minHeight: 120, anchorsBottom: true, visibleFrame: screen)
        expectEqual(grownUp.minY, bottomFrame.minY, "增高: 守底边时底边不动")
        expectEqual(grownUp.height, 150, "增高: 守底边时按内容长到 150")
        expectEqual(grownUp.maxY, bottomFrame.minY + 150, "增高: 守底边时顶边上移")
        // 夹取对称:守底边时顶边不许越过可见区顶边 —— 底边 70、可见区顶 923,最多 853。
        let tallUp = OverlayPlacement.grownFrame(
            current: bottomFrame, contentHeight: 2000, minHeight: 120, anchorsBottom: true, visibleFrame: screen)
        expectEqual(tallUp.maxY, 923, "增高: 守底边时顶边夹到可见区顶边")
        expectEqual(tallUp.height, 853, "增高: 守底边时上限 = 可见区顶边 − 底边")
        // 一块屏都不沾:不夹。
        expectEqual(OverlayPlacement.grownFrame(
            current: bottomFrame, contentHeight: 2000, minHeight: 120, anchorsBottom: true, visibleFrame: nil).height,
            2000, "增高: 没有可信边界时不夹")

        // 热区换算:内容贴底时内容块顶边离窗口顶边 = 窗高 − 内容高,按钮矩形要多扣这一截。
        expectEqual(OverlayControlHitTest.contentTopInset(anchorsBottom: false, windowHeight: 120, contentHeight: 70), 0,
                    "热区: 贴顶时 inset 恒为 0")
        expectEqual(OverlayControlHitTest.contentTopInset(anchorsBottom: true, windowHeight: 120, contentHeight: 70), 50,
                    "热区: 贴底时 inset = 窗高 − 内容高")
        expectEqual(OverlayControlHitTest.contentTopInset(anchorsBottom: true, windowHeight: 120, contentHeight: 150), -30,
                    "热区: 内容比窗还高(从顶上溢出)时 inset 为负")
        // 内容块里顶部 (y 0…20) 的一排按钮,在 120pt 窗里贴底放、内容高 70:按钮实际占窗口的 y 50…70。
        let btn = CGRect(x: 10, y: 0, width: 30, height: 20)
        let local = OverlayControlHitTest.windowLocalRect(swiftUI: btn, windowHeight: 120, contentTopInset: 50)
        expectEqual(local.minY, 50, "热区: 贴底换算后按钮底边在窗口本地 y=50")
        expectEqual(local.maxY, 70, "热区: 贴底换算后按钮顶边在窗口本地 y=70")
        expectEqual(local.minX, 10, "热区: x 不受对齐影响")
        // inset 默认 0 = 原口径,既有调用点不变。
        expectEqual(OverlayControlHitTest.windowLocalRect(swiftUI: btn, windowHeight: 120),
                    OverlayControlHitTest.windowLocalRect(swiftUI: btn, windowHeight: 120, contentTopInset: 0),
                    "热区: 不传 inset 等于贴顶")
    }

    // ---- 圆钮块的短按 / 长按 / 右键判定 ----
    //
    // 菜单栏面板里那三个「歌词展示形态」的格子:短按 = 开关,长按或右键 = 展开它自己的快捷
    // 设置。真正容易写错的只有一点 —— **长按已经触发过之后,松手不能再当短按用一次**
    // (SwiftUI Button 的 action 认的就是松手,这也是那些格子不再用 Button 的原因)。

    do {
        func run(_ events: [TilePressState.Event]) -> [TilePressState.Action] {
            var state = TilePressState()
            return events.map { state.handle($0) }
        }

        expectEqual(run([.down, .up]), [.none, .primary], "钮块: 按下松开 = 主动作")
        expectEqual(run([.down, .holdElapsed]), [.none, .secondary], "钮块: 按住到点 = 快捷设置")
        expectEqual(run([.down, .holdElapsed, .up]), [.none, .secondary, .none],
                    "钮块: 长按之后松手不再补一次主动作")
        expectEqual(run([.secondaryClick]), [.secondary], "钮块: 右键直接进快捷设置")
        expectEqual(run([.down, .secondaryClick, .up]), [.none, .secondary, .none],
                    "钮块: 左键按着时右键 = 只出快捷设置")
        expectEqual(run([.down, .dragOutside, .up]), [.none, .none, .none],
                    "钮块: 拖出格子再松手什么都不做")
        expectEqual(run([.down, .dragOutside, .holdElapsed]), [.none, .none, .none],
                    "钮块: 拖出去之后晚到的长按计时器不算")
        expectEqual(run([.down, .dragOutside, .dragInside, .up]), [.none, .none, .none, .primary],
                    "钮块: 拖出去又拖回来,松手仍算主动作(跟原生按钮一致)")
        expectEqual(run([.down, .up, .up]), [.none, .primary, .none],
                    "钮块: 同一轮不会放出两次主动作")
        expectEqual(run([.down, .up, .down, .up]), [.none, .primary, .none, .primary],
                    "钮块: 下一轮按下重新计数")

        // 按压态视觉:按下亮、拖出去灭、拖回来又亮、长按到点即灭(此时快捷设置已经顶上来了)。
        var visual = TilePressState()
        _ = visual.handle(.down)
        expectEqual(visual.isPressing, true, "钮块: 按下进按压态")
        _ = visual.handle(.dragOutside)
        expectEqual(visual.isPressing, false, "钮块: 拖出格子退出按压态")
        _ = visual.handle(.dragInside)
        expectEqual(visual.isPressing, true, "钮块: 拖回格子重回按压态")
        _ = visual.handle(.holdElapsed)
        expectEqual(visual.isPressing, false, "钮块: 长按触发后退出按压态")
    }

    // MARK: - ProgressFillGeometry:歌词窗口进度条"已播段"的移出量
    //
    // 不能用 scaleEffect(x: f) 横向压缩满宽胶囊来画已播段:会把两端圆头一起压扁,
    // f 越小越方。改成满宽 + offset 移出 + 固定胶囊裁剪,圆头形状与 f 无关。这里钉住
    // 那个移出量,尤其是两头的夹值。
    do {
        let w: CGFloat = 300

        // ① 常规刻度:可见宽 = 容器宽 × f,移出量是补数
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: 0.5), 150, "可见宽 = w×f")
        expectEqual(ProgressFillGeometry.leadingOffset(containerWidth: w, fraction: 0.5), 150, "移出量 = w - 可见宽")
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: 1), 300, "播完:整条可见")
        expectEqual(ProgressFillGeometry.leadingOffset(containerWidth: w, fraction: 1), 0, "播完:不移出")

        // ② 下限:f=0 也要留一个 4pt 见方的小圆点,不能缩没
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: 0), ProgressFillGeometry.minimumVisibleWidth,
                    "f=0 留下限那一小截")
        expectEqual(ProgressFillGeometry.leadingOffset(containerWidth: w, fraction: 0), 296, "f=0 的移出量 = w - 4")
        // 对拍那一档(3 分钟的歌播到 0:04,f≈0.022):真实可见宽 6.6pt,已超过下限
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: 0.022) > ProgressFillGeometry.minimumVisibleWidth, true,
                    "f≈0.022 时用真实宽度而不是下限")

        // ③ 越界的 fraction 一律夹回 [0,1],不靠调用点保证
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: -1), ProgressFillGeometry.minimumVisibleWidth,
                    "负 fraction 夹成 0")
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: w, fraction: 2), 300, "超 1 的 fraction 夹成 1")

        // ④ 退化容器:这层 min 是防 offset 变成正数把填充往右推、露出胶囊左半截
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: 2, fraction: 0), 2,
                    "容器比下限还窄:可见宽夹到容器宽,不是 4")
        expectEqual(ProgressFillGeometry.leadingOffset(containerWidth: 2, fraction: 0), 0,
                    "退化容器的移出量必须 >= 0(负数会把填充往右推)")
        expectEqual(ProgressFillGeometry.visibleWidth(containerWidth: 0, fraction: 0.5), 0, "容器宽 0(首帧):不画")
        expectEqual(ProgressFillGeometry.leadingOffset(containerWidth: 0, fraction: 0.5), 0, "容器宽 0:移出量 0")

        // ⑤ 移出量恒非负 —— 这是 offset 方向正确的前提,扫一遍网格
        var negatives = 0
        for wi in [0, 1, 2, 4, 8, 120, 300, 900] as [CGFloat] {
            for fi in [-0.5, 0, 0.001, 0.022, 0.5, 0.999, 1, 1.5] as [CGFloat] {
                if ProgressFillGeometry.leadingOffset(containerWidth: wi, fraction: fi) < 0 { negatives += 1 }
            }
        }
        expectEqual(negatives, 0, "移出量在 8×8 组容器宽/进度组合上恒非负")
    }

    // ---- OverlayControlHitTest.controlsShown / unlockPillShown: 控制排 / 解锁提示
    //      该不该露出来(加开关,让解锁提示也接上开关) ----
    //
    // 这条判据以前散在两处(View 的 controlsVisible、控制器的 controlsShown),加「悬停时显示控制条」
    // 开关时合并进 Core。这一组守的是合并后**两处等价**,以及两支(播放控制排 / 解锁提示)
    // 在「悬停时显示控制条」开关下的表现。
    do {
        let H = OverlayControlHitTest.self

        // ① 基线:开关开着时行为跟改动前逐字一致 —— 悬停且未锁定才显示。
        expectEqual(H.isCovered(hitWindow: 9924, ownWindow: 9922, windowsAbove: [9924, 55]), true,
                    "被盖住: 命中的是叠在悬浮窗上面的那扇(别的 App 的菜单)→ 不当成点悬浮窗")
        expectEqual(H.isCovered(hitWindow: 55, ownWindow: 9922, windowsAbove: [9924]), false,
                    "被盖住: 悬浮窗点击穿透时命中的是下面那扇 → 不算盖住(锁定态的解锁照常)")
        expectEqual(H.isCovered(hitWindow: 9922, ownWindow: 9922, windowsAbove: [9924]), false, "被盖住: 命中自己")
        expectEqual(H.isCovered(hitWindow: 0, ownWindow: 9922, windowsAbove: [0]), false, "被盖住: 读不到命中窗口时不拦")
        expectEqual(H.controlsShown(hovering: true, positionLocked: false, hoverControlsEnabled: true),
                    true, "控制排: 开关开 + 悬停 + 未锁定 → 显示")
        expectEqual(H.controlsShown(hovering: false, positionLocked: false, hoverControlsEnabled: true),
                    false, "控制排: 没悬停不显示")
        expectEqual(H.controlsShown(hovering: true, positionLocked: true, hoverControlsEnabled: true),
                    false, "控制排: 锁定位置时不显示(那一格换成解锁提示)")
        expectEqual(H.unlockPillShown(hovering: true, positionLocked: true, hoverControlsEnabled: true),
                    true, "解锁提示: 开关开 + 悬停 + 锁定 → 显示")

        // ② 正题:开关关掉后,播放控制排 / 解锁提示都不显示——「悬停时显示控制条」
        //    关掉时锁定态也不该在悬浮窗上冒出解锁图标,那本身就是开关没生效的表现;窗口之外还有
        //    菜单栏面板/菜单/全局热键三条解锁出路,不会把用户困住(见 unlockPillShown 声明处)。
        var shownWhileOff = 0
        for hovering in [false, true] {
            for locked in [false, true] {
                if H.controlsShown(hovering: hovering, positionLocked: locked, hoverControlsEnabled: false) {
                    shownWhileOff += 1
                }
                if H.unlockPillShown(hovering: hovering, positionLocked: locked, hoverControlsEnabled: false) {
                    shownWhileOff += 1
                }
            }
        }
        expectEqual(shownWhileOff, 0, "控制排/解锁提示: 开关关掉后 4 种悬停/锁定组合一律不显示")

        // ③ 两支恒不同时为真 —— 它们共用同一个槽位,同时为真就是两颗胶囊叠画。互斥性只系于
        //    positionLocked(controlsShown 要求 !locked、unlockPillShown 要求 locked),
        //    因此在 enabled 的所有组合下都该成立,不止 enabled=true 这一种。
        var bothTrue = 0
        for hovering in [false, true] {
            for locked in [false, true] {
                for enabled in [false, true] {
                    if H.controlsShown(hovering: hovering, positionLocked: locked, hoverControlsEnabled: enabled),
                       H.unlockPillShown(hovering: hovering, positionLocked: locked, hoverControlsEnabled: enabled) {
                        bothTrue += 1
                    }
                }
            }
        }
        expectEqual(bothTrue, 0, "控制排与解锁提示在 8 种组合下互斥(同一个槽位)")

        // ④ 「调整宽度」模式:不悬停也显示;锁定、关掉「悬停时显示控制条」时照样不显示。
        expectEqual(H.controlsShown(hovering: false, positionLocked: false, hoverControlsEnabled: true, adjustingWidth: true),
                    true, "控制排: 调整宽度模式下不悬停也显示")
        expectEqual(H.controlsShown(hovering: false, positionLocked: true, hoverControlsEnabled: true, adjustingWidth: true),
                    false, "控制排: 调整宽度模式也压不过锁定")
        expectEqual(H.controlsShown(hovering: true, positionLocked: false, hoverControlsEnabled: false, adjustingWidth: true),
                    false, "控制排: 调整宽度模式也压不过「悬停时显示控制条」关掉")
    }

    // MARK: - 悬浮歌词:换句动画的起步几何与时序(OverlayLineRise,04 章决策 54)
    do {
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }
        let position = CGPoint(x: 0, y: 40)
        let anchor = CGPoint(x: 200, y: 40)
        let offset = CGVector(dx: 0, dy: 90)
        let t = OverlayLineRise.startTransform(scale: 0.7, anchor: anchor, position: position, offset: offset)
        expectEqual(near(OverlayLineRise.rendered(anchor, transform: t, position: position), CGPoint(x: 200, y: 130)), true,
                    "换句起步: 终点顶边上那一点落在上一拍下一句那一格的顶边上")
        expectEqual(near(OverlayLineRise.rendered(CGPoint(x: 0, y: 40), transform: t, position: position), CGPoint(x: 60, y: 130)), true,
                    "换句起步: 顶边左端按 0.7 倍向那一点收拢")
        expectEqual(near(OverlayLineRise.rendered(CGPoint(x: 200, y: 140), transform: t, position: position), CGPoint(x: 200, y: 200)), true,
                    "换句起步: 那一点下方的距离也按 0.7 倍缩")
        let movedAnchor = CGPoint(x: 200, y: 90)
        let t2 = OverlayLineRise.startTransform(scale: 0.7, anchor: anchor, position: movedAnchor, offset: offset)
        expectEqual(near(OverlayLineRise.rendered(anchor, transform: t2, position: movedAnchor), CGPoint(x: 200, y: 130)), true,
                    "换句起步: 跟图层自己的锚点落在哪无关")
        expectEqual(OverlayLineRise.startTransform(scale: 1, anchor: anchor, position: position, offset: .zero), .identity,
                    "换句起步: 比例 1、不挪就是恒等")
        expectEqual(OverlayLineRise.startOpacity(strokeEnabled: true, mainUsesUnsungColor: false, unsungAlpha: 0.35), 1,
                    "换句起步: 描边开着时预览跟主句差不多亮,不压暗")
        expectEqual(OverlayLineRise.startOpacity(strokeEnabled: false, mainUsesUnsungColor: false, unsungAlpha: 0.35), OverlayLineRise.previewOpacity,
                    "换句起步: 主句画前景色时从预览的不透明度起步")
        expectEqual(abs(OverlayLineRise.startOpacity(strokeEnabled: false, mainUsesUnsungColor: true, unsungAlpha: 0.8) - 0.5) < 1e-9, true,
                    "换句起步: 主句画未唱色时按两者不透明度之比")
        expectEqual(OverlayLineRise.startOpacity(strokeEnabled: false, mainUsesUnsungColor: true, unsungAlpha: 0.35), 1,
                    "换句起步: 未唱色比预览还淡时不再压,最多 1")
        expectEqual(OverlayLineRise.startOpacity(strokeEnabled: false, mainUsesUnsungColor: true, unsungAlpha: 0), 1,
                    "换句起步: 未唱色全透明时不压")
        // 换句舞台四块(主句上面的读音、主句、主句下面的读音和译文、下一句那一格)从上往下摆;读音在上方时主句往下让出 head 那块(04 章决策 133)。
        let column = OverlayLineRise.stageColumn(head: 20, main: 40, tail: 30, spacing: 6, next: 25)
        expectEqual([column.headY, column.mainY, column.tailY, column.nextY, column.height], [0, 20, 60, 96, 121],
                    "换句舞台: head 在最上,主句、tail、间距、下一句依次往下,总高是各块之和")
        let noHead = OverlayLineRise.stageColumn(head: 0, main: 40, tail: 30, spacing: -4, next: 25)
        expectEqual([noHead.headY, noHead.mainY, noHead.tailY, noHead.nextY, noHead.height], [0, 0, 40, 66, 91],
                    "换句舞台: 没有 head 时主句贴顶,负间距照算")
        expectEqual([OverlayLineRise.riseAlignsHead(fromLeadsWithHead: true, hasHead: true),
                     OverlayLineRise.riseAlignsHead(fromLeadsWithHead: true, hasHead: false),
                     OverlayLineRise.riseAlignsHead(fromLeadsWithHead: false, hasHead: true),
                     OverlayLineRise.riseAlignsHead(fromLeadsWithHead: false, hasHead: false)], [true, false, false, false],
                    "换句起步: 上一拍那一格顶上是读音、这一句也有 head 时读音对读音,否则主句对上一拍那句")
        expectEqual(OverlayLineRise.duration, 0.25, "换句时序: 走上来 0.25 秒(同 LyricsX)")
        expectEqual(OverlayLineRise.curve.x1 == 0.4 && OverlayLineRise.curve.y1 == 0 && OverlayLineRise.curve.x2 == 0.2 && OverlayLineRise.curve.y2 == 1, true,
                    "换句时序: cubic-bezier(0.4, 0, 0.2, 1)")
        expectEqual(OverlayLineRise.fadeOutDuration, 0.12, "换句时序: 旧的一句 0.12 秒淡完")
        expectEqual(abs(OverlayLineRise.lateInDelay + OverlayLineRise.lateInDuration - OverlayLineRise.duration) < 1e-9, true,
                    "换句时序: 新的下一句在走上来的那一句到位时正好淡完")
    }

    // MARK: - 悬浮歌词:拖窗口边缘改宽度(OverlayWidthDrag)
    do {
        let size = CGSize(width: 400, height: 150)
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 3, y: 70), windowSize: size), .leading, "调宽: 左缘 10pt 内算左边")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 395, y: 10), windowSize: size), .trailing, "调宽: 右缘 10pt 内算右边")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 200, y: 70), windowSize: size), nil, "调宽: 中间不算边缘")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 11, y: 70), windowSize: size), nil, "调宽: 离左缘 11pt 已经不算")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: -2, y: 70), windowSize: size), nil, "调宽: 窗口外不算(那是下层 App 的)")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 3, y: 151), windowSize: size), nil, "调宽: 窗口上下之外不算")
        expectEqual(OverlayWidthDrag.edge(at: CGPoint(x: 9, y: 5), windowSize: CGSize(width: 24, height: 50)), nil,
                    "调宽: 窗口很窄时每侧最多四分之一宽")

        let start = CGRect(x: 100, y: 500, width: 400, height: 150)
        let range: ClosedRange<CGFloat> = 300 ... 1400
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // 自由位置:拖哪边动哪边。
        var r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 60, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r, CGRect(x: 100, y: 500, width: 460, height: 150), "调宽: 拖右缘右移 60 → 左缘不动、宽 +60")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .leading, deltaX: -50, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r, CGRect(x: 50, y: 500, width: 450, height: 150), "调宽: 拖左缘左移 50 → 右缘不动、宽 +50")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .leading, deltaX: 30, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r.maxX, start.maxX, "调宽: 拖左缘右移时右缘仍不动")
        // 宽度夹进区间。
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: -300, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r.width, 300, "调宽: 不窄于下限")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .leading, deltaX: 200, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r, CGRect(x: 200, y: 500, width: 300, height: 150), "调宽: 左缘拖到下限时右缘仍不动")
        // 被拖的边不越过可见区。
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 2000, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r.maxX, screen.maxX, "调宽: 右缘最多拖到可见区右边")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .leading, deltaX: -2000, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r.minX, screen.minX, "调宽: 左缘最多拖到可见区左边")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 2000, symmetric: false, widthRange: range, visibleFrame: nil)
        expectEqual(r.width, 1400, "调宽: 不沾任何屏时只受区间上限")
        // 预设位置:对称伸缩,中心不动。
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 40, symmetric: true, widthRange: range, visibleFrame: screen)
        expectEqual(r, CGRect(x: 60, y: 500, width: 480, height: 150), "调宽: 预设下拖右缘 40 → 两边各长 40")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .leading, deltaX: 40, symmetric: true, widthRange: range, visibleFrame: screen)
        expectEqual(r.midX, start.midX, "调宽: 预设下拖左缘右移仍居中")
        expectEqual(r.width, 320, "调宽: 预设下拖左缘右移 40 → 窄 80")
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 5000, symmetric: true, widthRange: range, visibleFrame: screen)
        expectEqual(r.width, 1400, "调宽: 预设下对称放大也受区间上限")
        expectEqual(r.minX >= screen.minX && r.maxX <= screen.maxX, true, "调宽: 预设下对称放大不出可见区")
        // 取整。
        r = OverlayWidthDrag.resizedFrame(start: start, edge: .trailing, deltaX: 10.4, symmetric: false, widthRange: range, visibleFrame: screen)
        expectEqual(r.width, 410, "调宽: 宽度取整")
    }

    // MARK: - 歌词窗口:自定义背景色该配白字还是深色字(LyricsWindowBackgroundLuma)
    //
    // 这一组钉的是"用户填了背景色之后,窗里的文字还看不看得见"。歌词窗口的正文一直是白的,
    // 那是因为封面背景按 AM 的配方压暗(AMBackdrop);能自己填色之后这个前提
    // 就没了。判据里有 sRGB 线性化、alpha 与窗口底色混合、渐变取平均三处,算错了不会崩、
    // 只会让某个配色下文字静默糊掉,肉眼盯界面是发现不了边界的。
    do {

        // ---- hex 解析:三种合法写法 + 认不出来就是认不出来 ----
        expectEqual(LyricsWindowBackgroundLuma.parse(hex: "#000000")?.a, 1, "背景色: 6 位 hex 的 alpha 补满")
        expectEqual(LyricsWindowBackgroundLuma.parse(hex: "000000FF")?.a, 1, "背景色: 井号可省")
        expectEqual(LyricsWindowBackgroundLuma.parse(hex: "#00000080").map { ($0.a * 100).rounded() / 100 }, 0.5,
                    "背景色: 8 位 hex 读出 alpha")
        expectEqual(LyricsWindowBackgroundLuma.parse(hex: "#12345") == nil, true, "背景色: 位数不对 → nil(不要自己编默认色)")
        expectEqual(LyricsWindowBackgroundLuma.parse(hex: "#GGGGGG") == nil, true, "背景色: 非十六进制 → nil")

        // ---- 不透明色:两端 ----
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#000000FF"], darkAppearance: false), true,
                    "背景色: 纯黑 → 白字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#FFFFFFFF"], darkAppearance: false), false,
                    "背景色: 纯白 → 深色字")
        // 浅黄正是"白字会直接消失"的那一类,加这颗设置之前它必然出事
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#FFE680FF"], darkAppearance: true), false,
                    "背景色: 浅黄 → 深色字(不因为系统是深色模式就维持白字)")
        // 默认的自定义色必须落在白字一侧 —— 否则用户切到「纯色」第一眼就是文字翻转
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#2B2D42FF"], darkAppearance: false), true,
                    "背景色: 默认深蓝灰 → 白字")

        // ---- 半透明:同一个颜色,结论跟着系统外观走 ----
        // 半透明黑盖在浅色窗口底上,实际看到的是中灰偏亮,白字在上面是看不清的。
        // 这条最容易写错成"只看颜色自己的亮度",那样两种外观会给出同一个答案。
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#00000080"], darkAppearance: false), false,
                    "背景色: 半透明黑 + 浅色外观 → 混出中灰,该用深色字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#00000080"], darkAppearance: true), true,
                    "背景色: 同一个半透明黑 + 深色外观 → 仍然是暗底,白字")
        // 全透明 = 整个就是窗口底色,结论完全由外观决定
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#FFFFFF00"], darkAppearance: true), true,
                    "背景色: alpha 0 → 看的是窗口底色,深色外观下白字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#00000000"], darkAppearance: false), false,
                    "背景色: alpha 0 + 浅色外观 → 深色字")

        // ---- 渐变:取两端平均 ----
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#000000FF", "#FFFFFFFF"], darkAppearance: false), false,
                    "背景色: 黑到白渐变取平均(0.5)→ 越过阈值,深色字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#000000FF", "#333333FF"], darkAppearance: false), true,
                    "背景色: 黑到深灰渐变 → 主体仍是暗的,白字")

        // ---- 透明窗口下给了壁纸亮度:按壁纸混,不按系统外观猜 ----
        // 深色外观配一张浅色壁纸,20% 黑背景:按窗口底色猜会判成暗底配白字,实际是浅壁纸上的白字、看不见。
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#00000033"], darkAppearance: true, backdropLuma: 0.8), false,
                    "背景色: 半透明黑 + 深色外观 + 浅色壁纸 → 深色字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#FFFFFF33"], darkAppearance: false, backdropLuma: 0.02), true,
                    "背景色: 半透明白 + 浅色外观 + 深色壁纸 → 白字")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["#FFFFFFFF"], darkAppearance: false, backdropLuma: 0.02), false,
                    "背景色: 不透明色不受壁纸影响")

        // ---- 认不出来时维持这扇窗原来的样子,不要翻转 ----
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: ["坏值"], darkAppearance: false), true,
                    "背景色: 颜色认不出来 → 维持白字(不拿坏配置去翻转文字)")
        expectEqual(LyricsWindowBackgroundLuma.prefersLightText(hexes: [], darkAppearance: false), true,
                    "背景色: 一个颜色都没有 → 维持白字")

        // ---- 档位:一档跟封面,两档自定义完全不碰封面 ----
        expectEqual(LyricsWindowBackgroundMode.artwork.usesArtwork, true, "背景档: 跟随封面用封面")
        expectEqual(LyricsWindowBackgroundMode.solid.usesArtwork, false, "背景档: 纯色不碰封面")
        expectEqual(LyricsWindowBackgroundMode.gradient.usesArtwork, false, "背景档: 渐变不碰封面")
        expectEqual(LyricsWindowBackgroundMode.glass.usesArtwork, false, "背景档: 毛玻璃不碰封面")
        // 颜色那一行只该在这两档出现 —— 毛玻璃画的是系统材质、不读颜色,跟随封面更不读。
        expectEqual(LyricsWindowBackgroundMode.solid.usesCustomColor, true, "背景档: 纯色要给颜色")
        expectEqual(LyricsWindowBackgroundMode.gradient.usesCustomColor, true, "背景档: 渐变要给颜色")
        expectEqual(LyricsWindowBackgroundMode.glass.usesCustomColor, false,
                    "背景档: 毛玻璃**不**读颜色(别再让颜色行跟着冒出来)")
        expectEqual(LyricsWindowBackgroundMode.artwork.usesCustomColor, false, "背景档: 跟随封面不读颜色")
        expectEqual(LyricsWindowBackgroundMode.allCases.count, 4, "背景档: 就四档")
        // 毛玻璃折射的是窗口背后的桌面 —— 窗口自己不透明的话它只折射得到窗口底色,看着是块死灰。
        // 这条不是观感取舍,是这一档能不能成立的前提,所以钉在类型上、不留给调用方记着。
        expectEqual(LyricsWindowBackgroundMode.glass.alwaysNeedsTransparentWindow, true,
                    "背景档: 毛玻璃必须让窗口透出去")
        for mode in [LyricsWindowBackgroundMode.artwork, .solid, .gradient] {
            expectEqual(mode.alwaysNeedsTransparentWindow, false,
                        "背景档: 只有毛玻璃恒需透明窗口(\(mode.rawValue) 另看 alpha)")
        }
        // 删掉的那一档:存过它的配置必须认不出来,这样 AppSettings 那边的
        // `flatMap(init(rawValue:)) ?? .artwork` 才会把它退回默认档,而不是卡在一个不存在的状态。
        expectEqual(LyricsWindowBackgroundMode(rawValue: "artworkBlur") == nil, true,
                    "背景档: 已删的「模糊封面」rawValue 认不出来 → 调用方回落默认档")

        // ---- 渐变方向 ----
        expectEqual(LyricsWindowGradientDirection.allCases.count, 2, "渐变方向: 竖向 / 横向")
        expectEqual(LyricsWindowGradientDirection(rawValue: "vertical"), .vertical, "渐变方向: 竖向 rawValue")
        expectEqual(LyricsWindowGradientDirection(rawValue: "horizontal"), .horizontal, "渐变方向: 横向 rawValue")
    }

    // ---- 悬浮歌词审计那一批的接线(契约) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        /// `signature` 起到与它之后第一个 `{` 配对的 `}` 为止;找不到返回空串。
        let view = src("LyricsOverlayView.swift")
        let controller = src("LyricsOverlayWindowController.swift")
        expectEqual(view.components(separatedBy: "timingEpoch: playback.timingEpoch").count - 1, 4,
                    "悬浮接线: 三处图层行和间奏三点都接时间基准指纹(拖进度 / 调偏移当场重排)")
        expectEqual(view.components(separatedBy: "rate: playback.playbackRate").count - 1, 4,
                    "悬浮接线: 三处图层行和间奏三点都按播放速率排关键帧")
        expectEqual(sourceHas(controller, "setControlCapture(controls.takesClicks)"), true,
                    "悬浮接线: 指针在按钮上时收回点击穿透,点按钮不再连带点到下层")
        expectEqual(sourceHas(controller, "isBorrowingScreen = true\n            moveDebounceTimer?.invalidate()"), true,
                    "悬浮接线: 锚点那块屏不在了就算借屏,并作废已排队的落盘")
        expectEqual(view.contains("!surfaceVisible") && controller.contains("didChangeOcclusionStateNotification"), true,
                    "悬浮接线: 看不见时停表")
        expectEqual(controller.contains("let below = OverlayPlacement.controlsBelowCard(cardTop: cardTop, visibleTop: visible.maxY)"),
                    true, "悬浮接线: 「自由」模式控制排翻不翻按卡片位置判")
        expectEqual(controller.contains("guard !isDragArmed, animatingTargetFrame == nil,"), true,
                    "悬浮接线: 拖动中不翻面,卡片全程跟手")
        let preDrag = controller.range(of: "if enterDrag(window) {")
        let dragCall = controller.range(of: "window.performDrag(with: syntheticDown)")
        expectEqual(preDrag != nil && dragCall != nil && preDrag!.lowerBound < dragCall!.lowerBound
                    && sourceHas(sourceBody("private func enterDrag(_ window: NSWindow) -> Bool {", in: controller),
                                 "guard placementMode == .free, !controlsBelowCard else { return false } setControlsBelowCard(true, keepingCardIn: window) return true"), true,
                    "悬浮接线: 开始拖之前控制排换到卡片下方,卡片能一路贴到菜单栏")
        expectEqual(view.contains("adjustingWidth: overlayController.isAdjustingWidth) && !overlayController.isDragArmed"), true,
                    "悬浮接线: 拖动中不显示控制排")
        expectEqual(sourceHas(controller, "window.performDrag(with: syntheticDown)\n        guard NSEvent.pressedMouseButtons & 1 != 0 else {\n            finishArmedDrag()"),
                    true, "悬浮接线: performDrag 当场返回时等左键松开才收尾,不在开拖那一刻收尾")
        expectEqual(controller.contains("dragReleasePoll = poll"), true, "悬浮接线: 系统接手拖动后轮询左键松没松")
        expectEqual(sourceHas(controller, "dragFrameWhilePressed = window.frame\n        window.performDrag(with: syntheticDown)")
                    && sourceHas(controller, "if NSEvent.pressedMouseButtons & 1 != 0 {\n                        self.dragFrameWhilePressed = panel.frame"),
                    true, "悬浮接线: 拖动中记下左键还按着时的窗口位置")
        expectEqual(sourceHas(controller, "} else if self.dragReleasePoll != nil {\n                        // 左键已经松了、轮询还没认出来:这一帧是系统在挪,当场收尾、挪回松手的位置。\n                        self.finishArmedDrag()"),
                    true, "悬浮接线: 松手后系统一挪窗口就收尾,不等轮询")
        expectEqual(controller.contains(
            "let released = OverlayPlacement.ReleaseAnchor(frame: dragFrameWhilePressed ?? window.frame, now: CACurrentMediaTime())")
                    && controller.contains("if let origin = released.restoredOrigin(for: window.frame) { window.setFrameOrigin(origin) }"),
                    true, "悬浮接线: 落点以左键还按着时的位置为准,认出松手前系统挪的那几帧挪回去")
        expectEqual(controller.contains("dragReleaseAnchor = OverlayPlacement.ReleaseAnchor(frame: window.frame, now: CACurrentMediaTime())"),
                    true, "悬浮接线: 松手时记下窗口的 x 和顶边")
        expectEqual(sourceHas(controller, "} else if let origin = anchor.restoredOrigin(for: panel.frame) {\n                        panel.setFrameOrigin(origin)"),
                    true, "悬浮接线: 松手后系统接着挪窗口(拖进菜单栏摆到正中、贴边平铺)时挪回松手的位置")
        for (site, what) in [
            ("isDragArmed = true\n        dragReleaseAnchor = nil", "再拖一次"),
            ("dragReleaseAnchor = nil\n                widthDrag = (edge, loc.x, baseFrame(of: window))", "拖宽度"),
            ("func setWidth(_ width: CGFloat) {\n        guard let window else { return }\n        dragReleaseAnchor = nil", "设宽度"),
            ("placementMode = mode\n        dragReleaseAnchor = nil", "换位置模式"),
            ("private func reconcilePlacementWithScreens() {\n        guard let window else { return }\n        dragReleaseAnchor = nil",
             "屏幕变了"),
        ] {
            expectEqual(sourceHas(controller, site), true, "悬浮接线: \(what)时先作废松手护位,不被当成系统挪动挪回去")
        }
        expectEqual(sourceHas(controller, "if enterDrag(window) {\n            let timer = Timer(timeInterval: dragStartRenderDelay, repeats: false)"),
                    true, "悬浮接线: 开拖前换了布局就等它画出来、窗口位置落到系统那边再拖")
        expectEqual(sourceHas(controller, "if let pending = dragStartTimer {\n            pending.invalidate()"), true,
                    "悬浮接线: 等着开拖时被取消,作废这次拖动并放回控制排")
        expectEqual(sourceHas(controller, "if let poll = dragReleasePoll {\n            poll.invalidate()"), true,
                    "悬浮接线: 拖动中被锁定或隐藏时停掉等松手的轮询,放回控制排")
        expectEqual(sourceHas(controller, "recomputeControlsBelowCard()\n        dragReleaseAnchor = OverlayPlacement.ReleaseAnchor(frame: window.frame, now: CACurrentMediaTime())"),
                    true, "悬浮接线: 松手时按卡片落点判一次,判完再记护位")
        expectEqual(controller.contains("window.setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))"), true,
                    "悬浮接线: 翻面时窗口反向挪一个槽位,卡片不动")
        expectEqual(view.contains(".frame(height: OverlayPlacement.controlsSlotHeight)"), true,
                    "悬浮接线: 控制排那一格按 controlsSlotHeight 定高,跟翻面补偿同一个数")
        expectEqual(view.contains("controlsSlotBelow && !playback.backgroundIsVisible ? 0 : OverlayMetrics.cardBottomPadding")
                    && view.contains(".padding(.bottom, cardBottomPadding)"), true,
                    "悬浮接线: 背景透明且控制排在下方时卡片不留底边距,歌词和控制排之间不空一截")
        let overlayWindow = src("LyricsOverlayWindow.swift")
        expectEqual(sourceHas(controller, "setLyricsCapture(insideLyrics && lyricsHotZoneLocal != nil && !isPositionLocked\n                             && !placementMode.isPreset && !AppSettings.shared.overlayDragNeedsLongPress\n                             && !clickReplayInFlight)"),
                    true, "悬浮接线: 「长按拖动」关着时指针停在歌词文字上先接住点击,按下和拖动都不漏给下层")
        expectEqual(controller.contains("guard !edgeCaptured, !controlCaptured, !lyricsCaptured, !fontZoomCaptured, !isDragArmed else { return }"), true,
                    "悬浮接线: 歌词文字、调字号接管着时不还原穿透")
        expectEqual(sourceBody("private func finishArmedDrag() {", in: controller).contains("restorePointerCaptureAfterDrag()")
                    && !sourceHas(controller, "ignoresMouseEvents = true\n            isDragArmed = false")
                    && !sourceHas(controller, "ignoresMouseEvents = true\n            recomputeControlsBelowCard()"),
                    true, "悬浮接线: 拖完或拖动作废时按接管状态还原,指针还在字上就接着接住")
        expectEqual(sourceHas(sourceBody("func setLocked(_ locked: Bool) {", in: controller), "lyricsCaptured = false"), true,
                    "悬浮接线: 锁定时一并放掉歌词文字的接管")
        expectEqual(sourceCount(controller, "setControlCapture(false)\n        setLyricsCapture(false)\n    }"), 1,
                    "悬浮接线: 悬停态清零时按钮和歌词文字两处接管一起还原")
        expectEqual(sourceHas(controller, "setControlCapture(false)\n        setLyricsCapture(false)\n        // 「调整宽度」时停在可拖的边上同理,不然停在边上每一格都被吞、下层滚不动;正拖着边改宽时不放。\n        if widthDrag == nil { releaseEdgeCapture() }"), true,
                    "悬浮接线: 滚轮让开时按钮、歌词文字、可拖的边三处接管一起还原")
        expectEqual(sourceHas(overlayWindow, "if event.type == .scrollWheel {\n            onScrollWheel?(event)\n            return\n        }")
                    && controller.contains("panel.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) }")
                    && sourceHas(controller, "guard event.modifierFlags.contains(OverlayFontZoom.modifier), fontZoomCaptured || isPointerOnLyricsText() else {\n            yieldPointerCaptureToScroll()\n            return"),
                    true, "悬浮接线: 接管期间收到没按 ⌘ 的滚轮就让开,同一手势后面的滚动到下层")
        // 按住 ⌘ 在歌词上滚动调字号(04 章决策 62)。
        expectEqual(sourceHas(controller, "// 锁定、长按模式也接(见 fontZoomCaptured)。\n            refreshFontZoomCapture()"), true,
                    "调字号: 每次指针移动都判一次,锁定、长按模式也接")
        expectEqual(controller.contains("setFontZoomCapture(commandHeld && (fontZoomCaptured ? window.frame.contains(loc) : onLyrics))"), true,
                    "调字号: 按着 ⌘ 停在歌词文字上才接,接住后指针不出窗口就一直接着")
        expectEqual(FZ.modifierPollInterval(pointerStillFor: 0, engaged: false) == 1.0 / 30
                    && FZ.modifierPollInterval(pointerStillFor: 1.9, engaged: false) == 1.0 / 30
                    && FZ.modifierPollInterval(pointerStillFor: 2, engaged: false) == 1.0 / 10
                    && FZ.modifierPollInterval(pointerStillFor: 60, engaged: true) == 1.0 / 30, true,
                    "调字号: 指针停着 2 秒后 ⌘ 轮询降到 10Hz,动了、按着 ⌘ 或正接着时 30Hz")
        expectEqual(controller.contains("if polling, fontZoomModifierPoll == nil || fontZoomPollInterval != interval {"), true,
                    "调字号: 轮询间隔换档时重建定时器")
        expectEqual(sourceHas(sourceBody("func setLocked(_ locked: Bool) {", in: controller), "fontZoomCaptured = false"), true,
                    "调字号: 锁定时一并放掉,按着 ⌘ 还在字上由轮询重新接住")
        expectEqual(controller.contains("next = AppSettings.steppedOverlayFontSize(from: next, direction: steps > 0 ? 1 : -1)"), true,
                    "调字号: 跟 ⚙ 菜单、快捷键同一个步长和范围")
        expectEqual(sourceBody("private func removeMouseMonitors() {", in: controller).contains("stopFontZoom()")
                    && sourceHas(controller, "if isHoveringFadeZone { isHoveringFadeZone = false }\n            }\n            stopFontZoom()"),
                    true, "调字号: 卸监听器、窗口隐藏时停掉轮询、放掉接管")
        overlayFontZoomChecks()
        // 按在歌词上拖出一段才开拖,没拖就松手算单击、补发给下层(04 章决策 55)。
        expectEqual(sourceHas(controller, "pendingLyricsPress = PendingPress(location: loc, modifiers: modifiers, clickCount: clickCount,\n                                                  swallowed: local)\n                return"),
                    true, "悬浮接线: 按在歌词上先不武装,只记下这一下")
        expectEqual(sourceHas(controller, "if OverlayClickReplay.isDrag(from: start, to: loc) {\n                    pendingLyricsPress = nil\n                    armDragIfStillPressed()"),
                    true, "悬浮接线: 拖出一段才武装开拖(这时才描边、换布局)")
        expectEqual(sourceHas(controller, "cancelPendingPress()\n            if let press { replayClickBelow(press, button: .left, upAt: loc) }"),
                    true, "悬浮接线: 没拖就松手算单击,补发给下层")
        expectEqual(sourceHas(controller, "guard press.swallowed else { return }\n        guard AccessibilityAccess.canPostEvents else {"),
                    true, "悬浮接线: 只补发被这扇窗接住的那一下,没有辅助功能权限不发")
        expectEqual(sourceHas(controller, "clickReplayInFlight = true\n        setLyricsCapture(false)"), true,
                    "悬浮接线: 补发前放掉歌词文字的接管、还原穿透")
        expectEqual(sourceHas(controller, "if info.replayed {\n            // 自己补发的那一下不是用户的操作,不进手势处理;松开回来了就算补发完。\n            if info.type == .leftMouseUp || info.type == .rightMouseUp { clickReplayLanded() }\n            return\n        }"),
                    true, "悬浮接线: 监听器跳过自己补发的事件,补发的松开回来才恢复接管")
        expectEqual(controller.contains("let timer = Timer(timeInterval: OverlayClickReplay.landingTimeout, repeats: false)"), true,
                    "悬浮接线: 补发的松开没回来也按时恢复接管")
        expectEqual(controller.contains("pendingRightPress = local && onLyrics && !onControl")
                    && controller.contains("replayClickBelow(press, button: .right, upAt: loc)")
                    && controller.contains(".rightMouseDown, .rightMouseUp]"),
                    true, "悬浮接线: 右键点在歌词上同样补发给下层")
        expectEqual(sourceHas(controller, "pressStartLocation = nil\n        pendingLyricsPress = nil\n        pendingRightPress = nil"), true,
                    "悬浮接线: 作废这次按下时连待定的单击一起清掉")
        let compensate = controller.range(
            of: "window.setFrameOrigin(NSPoint(x: frame.minX + now.x - start.x, y: frame.minY + now.y - start.y))")
        expectEqual(compensate != nil && dragCall != nil && compensate!.lowerBound < dragCall!.lowerBound, true,
                    "悬浮接线: 开拖前先把窗口挪过指针已经走出的那一段,卡片不落后")
        overlayClickReplayChecks()
        let karaokeRows = src("WrappedKaraokeRows.swift")
        expectEqual(sourceHas(karaokeRows, "if let width = WrapLayoutMath.usableWidth(proposal.width) { nsView.sizedWidth = width")
                    && karaokeRows.contains("var geo = geometry(spec: spec, width: WrapLayoutMath.drawWidth(sized: sizedWidth, bounds: bounds.width))"),
                    true, "悬浮接线: 逐字折行按定高度时的提议宽度画,行数跟留出的高度一致")
    }

    // ---- UI 共用组件那一批的接线(契约) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        expectEqual(src("CachedImage.swift").contains("private nonisolated static func load("), true,
                    "UI 接线: 图片解码不跑在主线程(View 里的静态方法默认主线程隔离)")
        expectEqual(src("DirectFirstImageLoad.swift").contains("case .serverAnswered:"), true,
                    "UI 接线: 直连拿到 404 不拉黑主机、不再走代理")
        expectEqual(src("CachedImage.swift").contains("var maxPixel: CGFloat { self == .thumbnail ? 256 : 1024 }")
                    && src("DirectFirstImageLoad.swift").contains("ImageMemoryCache.Variant.original.decode(data)"), true,
                    "UI 接线: 高清封面解码封顶 1024px(歌词窗口封面卡最大 920px),直连那条也按这一档降采样")
        expectEqual(src("SectionPreviewBars.swift").contains("MenuBarSlotPolicy.naturalWidth("), true,
                    "UI 接线: 菜单栏预览跟本体共用槽宽算式")
        // 起步槽宽、画法判据、副行按译文量:预览跟本体同一份(06 章决策 4、34)。
        let previewBar = src("SectionPreviewBars.swift")
        let statusItem = (try? String(contentsOf: ui.deletingLastPathComponent()
            .appendingPathComponent("MenuBar/MenuBarStatusItem.swift"), encoding: .utf8)) ?? ""
        for (name, text) in [("预览", previewBar), ("本体", statusItem)] {
            expectEqual(text.contains("MenuBarSlotPolicy.songSlotWidth(") && text.contains("MenuBarSlotPolicy.adaptiveDrawsWithLayers("), true,
                        "UI 接线: 菜单栏\(name)的自适应格宽从整首起步宽度起、画法判据走同一个函数")
        }
        expectEqual(previewBar.contains("$menuBarSongRowWidth") && !statusItem.contains("menuBarSongRowWidth.map {"), true,
                    "UI 接线: 预览喂的是本体同一份 menuBarSongRowWidth,本体不再自己写一份起步宽度算式")
        expectEqual(sourceHas(previewBar, "font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,\ntranslation: secondaryKind == .translation)"), true,
                    "UI 接线: 预览量副行宽度时跟本体一样按译文量")
        expectEqual(src("ProgressFillLayer.swift").contains("override func viewDidChangeEffectiveAppearance()"), true,
                    "UI 接线: 进度条切深浅色时重解颜色")
        expectEqual(src("MarqueeText.swift").contains("guard isOverflowing, !reduceMotion, !holdsAtStart else { return }"), true,
                    "UI 接线: 跑马灯遵从减弱动态效果")
    }
}
