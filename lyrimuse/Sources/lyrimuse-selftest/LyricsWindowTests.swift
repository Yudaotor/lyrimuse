import LyrimuseCore
import CoreGraphics
import Foundation

// 歌词窗口:空状态优先级 / 字号公式 / 景深 / 迷你两行选取 / 窗口位置恢复 / 文字色调 / AM vibrancy /
// Last.fm 喜欢的写法与编解码 / 迷你顶部显示项,以及逐字填色、进度条共用的进度外推时钟。
// 由 main.swift 的注册表按组调用。窗口视图本身在 App target 里,这里测的是它调用的 Core 规则。

private typealias A = TitlebarDoubleClickAction
private typealias CS = LyricsWindowControlScale
private typealias D = LyricsWindowDepth
private typealias E = LyricsWindowEmptyState
private typealias F = LyricsWindowKaraokeFill
private typealias I = LyricsWindowSubLines.Item
private typealias K = LyricsWindowKeyCommand
private typealias P = FloatingPanelPlacement
private typealias R = LyricsListRelayout
private typealias V = AMVibrancy

/// 浮点比较:保留三位小数。
private func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
private func r3(_ x: CGFloat) -> Double { r3(Double(x)) }

@MainActor
func runLyricsWindowTests() {
    // ---- 进度条每秒一拍的起点不随重算变(07 章决策 222) ----
    do {
        let view = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        let section = sourceBody("private struct WindowProgressSection: View", in: view)
        let body = sourceBody("var body: some View", in: section).split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        expectEqual(sourceHas(body, "TimelineView(.periodic(from: anchor.fetchedAt, by: 1))")
                    && sourceHas(body, "progressBar(positionMs: anchor.shownPositionMs(now: anchor.fetchedAt, playingDurationMs: durationMs),\n durationMs: ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: durationMs) ?? 0)")
                    && !sourceHas(body, "Date()") && !sourceHas(body, "from: .now"), true,
                    "歌词窗口进度条(契约): 起点取锚点收到的时刻、看不见那一支不拿当下时刻算,onChange 写状态不会在同一帧里来回触发")
        expectEqual(sourceHas(section, ".onChange(of: fraction) { _, f in"), true, "歌词窗口进度条(契约): 进度变化仍由 onChange(of: fraction) 接")
        expectEqual(sourceHas(body, "positionMs: anchor.shownPositionMs(now: context.date, playingDurationMs: durationMs),\n durationMs: ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: durationMs) ?? 0,")
                    && !body.contains("anchor.durationMs"), true,
                    "歌词窗口进度条(契约): 播放中的分母用在放那一版的时长,跟暂停那一支同一个数,位置夹进这个分母(05 章决策 186)")
    }

    // ---- 歌名显示清洗:汉字 / 假名 / 韩文后的组合包围符号去掉,其余原样 ----
    do {
        let mark = "\u{20E0}"
        expectEqual(TrackNameDisplay.cleaned("琵\(mark) 琶\(mark) 語\(mark)(Bootleg)"), "琵 琶 語(Bootleg)",
                    "歌名显示: 汉字后的禁止号去掉")
        expectEqual(TrackNameDisplay.cleaned("あ\u{20DD}ア\u{20DE}한\u{20E4}"), "あア한", "歌名显示: 假名 / 韩文后的包围符号去掉")
        expectEqual(TrackNameDisplay.cleaned("琵\u{FE0F}\(mark)"), "琵\u{FE0F}", "歌名显示: 隔着变体选择符也认得出前一个字")
        expectEqual(TrackNameDisplay.cleaned("A\(mark) 0\(mark)"), "A\(mark) 0\(mark)", "歌名显示: 拉丁字母、数字后的照留")
        expectEqual(TrackNameDisplay.cleaned("1\u{FE0F}\u{20E3} 歌"), "1\u{FE0F}\u{20E3} 歌", "歌名显示: 数字键帽表情不动")
        expectEqual(TrackNameDisplay.cleaned("晴天"), "晴天", "歌名显示: 没有包围符号原样返回")
    }

    // ---- 标题栏双击:照系统「双击窗口标题栏以」那一项 ----
    do {
        expectEqual(A.resolve(action: nil, miniaturizeOnDoubleClick: false), .zoom, "标题栏双击: 没设过按放大")
        expectEqual(A.resolve(action: "Maximize", miniaturizeOnDoubleClick: false), .zoom, "标题栏双击: 缩放")
        expectEqual(A.resolve(action: "Fill", miniaturizeOnDoubleClick: false), .zoom, "标题栏双击: 填充也是放大")
        expectEqual(A.resolve(action: "Minimize", miniaturizeOnDoubleClick: false), .minimize, "标题栏双击: 最小化")
        expectEqual(A.resolve(action: "None", miniaturizeOnDoubleClick: true), .none, "标题栏双击: 不执行任何操作")
        expectEqual(A.resolve(action: nil, miniaturizeOnDoubleClick: true), .minimize, "标题栏双击: 只有旧的最小化开关")
        expectEqual(A.resolve(action: "Maximize", miniaturizeOnDoubleClick: true), .zoom, "标题栏双击: 新那一项优先于旧开关")
        expectEqual(A.resolve(action: "Something", miniaturizeOnDoubleClick: false), .zoom, "标题栏双击: 认不得的取值按放大")
        let titlebarPrefs = InMemoryUserDefaults.make()!
        titlebarPrefs.set("Minimize", forKey: "AppleActionOnDoubleClick")
        expectEqual(A.current(titlebarPrefs), .minimize, "标题栏双击: 从偏好里读")
        let capsules = [CGRect(x: 102, y: 8, width: 100, height: 36), CGRect(x: 1300, y: 8, width: 165, height: 36)]
        expectEqual(A.isBlankTitlebar(CGPoint(x: 338, y: 19.5), titlebarHeight: 32, controls: capsules), true,
                    "标题栏双击: 两颗胶囊之间的空白算")
        expectEqual(A.isBlankTitlebar(CGPoint(x: 150, y: 20), titlebarHeight: 32, controls: capsules), false,
                    "标题栏双击: 点在左上胶囊上不算")
        expectEqual(A.isBlankTitlebar(CGPoint(x: 101, y: 20), titlebarHeight: 32, controls: capsules), false,
                    "标题栏双击: 胶囊描边外 2pt 以内不算")
        expectEqual(A.isBlankTitlebar(CGPoint(x: 338, y: 32), titlebarHeight: 32, controls: capsules), false,
                    "标题栏双击: 标题栏以下不算")
        expectEqual(A.isBlankTitlebar(CGPoint(x: 338, y: 10), titlebarHeight: 0, controls: []), false,
                    "标题栏双击: 没有标题栏(全屏)不算")
    }

    // ---- 标题栏双击不能靠 SwiftUI 垫透明条(源码契约) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "标题栏双击(契约): 读到源码")
        expectEqual(sourceHas(window, ".onTapGesture(count: 2) { windowController.titlebarDoubleClicked() }"), false,
                    "标题栏双击(契约): 不在 SwiftUI 里垫接双击的透明条 —— 可命中的视图会让整条标题栏拖不动")
        expectEqual(sourceHas(window, "installTitlebarDoubleClick()\n        chromeFadeObserver ="), true,
                    "标题栏双击(契约): 窗口挂上来时装 AppKit 那一层的双击旁听")
    }

    checkLyricsWindowHoverFade()
    checkLyricsWindowMiniAutoHide()
    checkLyricsWindowChromeIdle()
    checkLyricsWindowTrafficLights()
    checkLyricsWindowLaunchRestore()
    // ---- 歌词窗口的空格 / ← / → ----
    do {
        print("\n== 歌词窗口按键 ==")
        func cmd(_ code: UInt16, mods: Bool = false, repeated: Bool = false, focus: Bool = false) -> K? {
            K.command(keyCode: code, hasModifiers: mods, isRepeat: repeated, keyboardFocusElsewhere: focus)
        }
        expectEqual(cmd(K.spaceKeyCode), .togglePlayPause, "歌词窗口按键: 空格播放 / 暂停")
        expectEqual(cmd(K.leftArrowKeyCode), .previousTrack, "歌词窗口按键: ← 上一首")
        expectEqual(cmd(K.rightArrowKeyCode), .nextTrack, "歌词窗口按键: → 下一首")
        expectEqual(K.spaceKeyCode, 49, "歌词窗口按键: 空格是 kVK_Space")
        expectEqual(K.leftArrowKeyCode, 123, "歌词窗口按键: ← 是 kVK_LeftArrow")
        expectEqual(K.rightArrowKeyCode, 124, "歌词窗口按键: → 是 kVK_RightArrow")
        expectEqual(cmd(53), nil, "歌词窗口按键: Esc 不接(留给退出全屏)")
        expectEqual(cmd(126), nil, "歌词窗口按键: ↑ 不接")
        expectEqual(cmd(36), nil, "歌词窗口按键: 回车不接")
        expectEqual(cmd(K.spaceKeyCode, mods: true), nil, "歌词窗口按键: 带修饰键的组合放行给菜单和系统")
        expectEqual(cmd(K.rightArrowKeyCode, mods: true), nil, "歌词窗口按键: ⌘→ 这类组合放行")
        expectEqual(cmd(K.spaceKeyCode, repeated: true), nil, "歌词窗口按键: 按住空格的自动重复不再来回切")
        expectEqual(cmd(K.rightArrowKeyCode, repeated: true), nil, "歌词窗口按键: 按住 → 不连跳")
        expectEqual(cmd(K.spaceKeyCode, focus: true), nil, "歌词窗口按键: 焦点在输入框或控件上时空格放行")
        expectEqual(cmd(K.leftArrowKeyCode, focus: true), nil, "歌词窗口按键: 焦点在滑块上时方向键放行")
        // 焦点:悬浮歌词 / 灵动岛 / 菜单栏点了之后 key window 仍是歌词窗口,但焦点已经不在它身上。
        var focus = K.Focus()
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 起点不在")
        focus.windowBecameKey()
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 窗口成为 key 时在")
        focus.mouseDown(inLyricsWindow: false)
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 点了本 App 别的窗口(悬浮歌词 / 灵动岛)就不在")
        focus.mouseDown(inLyricsWindow: true)
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 再点回歌词窗口又在")
        focus.windowResignedKey()
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 窗口失去 key 就不在")
        focus.windowBecameKey()
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 切回来窗口重新成为 key,不用再点一次")
        expectEqual(K.Focus(isFocused: true).isFocused, true, "歌词窗口焦点: 装上时窗口已经是 key 就从「在」开始")
    }

    // MARK: - 空状态:顺序就是优先级
    do {
        let everything = E.Inputs(hasTitle: true, isAdBreak: true, isRadioTalkBreak: true,
                                  isInstrumental: true, hasNoLyrics: true, engineNotRunning: true,
                                  engineNetworkDown: true, hasLyricsContent: false, isPlaying: true)
        expectEqual(E.resolve(E.Inputs(hasTitle: false, isAdBreak: true, isPlaying: true)), .notPlaying,
                    "空状态: 曲名为空时一律「没有在播放」,哪怕别的标志还挂着")
        expectEqual(E.resolve(everything), .adBreak, "空状态: 广告排在口白 / 纯音乐 / 搜索之前")
        var i = everything
        i.isAdBreak = false
        expectEqual(E.resolve(i), .radioTalk, "空状态: 口白排在纯音乐之前(元数据还停在上一首)")
        i.isRadioTalkBreak = false
        expectEqual(E.resolve(i), .instrumental, "空状态: 纯音乐排在暂无歌词之前")
        i.isInstrumental = false
        expectEqual(E.resolve(i), .noLyrics, "空状态: 暂无歌词(明确结论)排在引擎未运行之前")
        i.usesTranscript = true
        expectEqual(E.resolve(i), .noTranscript, "空状态: 词只来自文字稿的节目说「暂无文字稿」")
        i.hasNoLyrics = false
        expectEqual(E.resolve(i), .engineNotRunning, "空状态: 文字稿还没有定论时照常往下判")
        i.usesTranscript = false
        i.hasNoLyrics = true
        i.hasNoLyrics = false
        expectEqual(E.resolve(i), .engineNotRunning, "空状态: 引擎未运行排在网络失败、搜索中之前")
        i.isPlaying = false
        expectEqual(E.resolve(i), .networkDown, "空状态: 没在放时不报引擎未运行(只替换「搜索中」那一档)")
        i.isPlaying = true
        i.engineNotRunning = false
        expectEqual(E.resolve(i), .networkDown, "空状态: 断网且没有歌词内容 → 网络连接失败,不是一直「搜索中」")
        i.engineNetworkDown = false
        expectEqual(E.resolve(i), .searching, "空状态: 在放、没有内容、没有定论 → 搜索中")
        i.isPlaying = false
        expectEqual(E.resolve(i), .none, "空状态: 暂停且没有内容 → 兜底「无歌词」")
        expectEqual(E.resolve(E.Inputs(hasTitle: true, engineNetworkDown: true, hasLyricsContent: true,
                                       isPlaying: true)), .none,
                    "空状态: 有歌词内容时断网不算失败(内容已经在手里)")
        expectEqual(E.resolve(E.Inputs(hasTitle: true, engineNotRunning: true, hasLyricsContent: true,
                                       isPlaying: true)), .none,
                    "空状态: 有歌词内容时引擎不在不算(内容已经在手里)")
        let allStates: [E] = [.notPlaying, .adBreak, .radioTalk, .instrumental, .noLyrics, .noTranscript, .engineNotRunning, .networkDown,
                              .searching, .none]
        expectEqual(allStates.filter(\.offersSearch), [.noLyrics, .networkDown],
                    "空状态: 只有「暂无歌词」「网络连接失败」给搜索入口")
        expectEqual(allStates.filter(\.offersEngineSettings), [.engineNotRunning],
                    "空状态: 只有「歌词引擎未运行」给「打开设置」")
        expectEqual(E.radioTalk.icon, "dot.radiowaves.left.and.right", "空状态: 口白图标")
    }

    // MARK: - 字号公式
    do {
        expectEqual(r3(LyricsWindowTypography.listFontSize(columnWidth: 896.7, viewportHeight: 845)), r3(845 * 0.0598),
                    "列表字号: AM 标定窗口下高度锚 0.0598×视口高")
        expectEqual(r3(LyricsWindowTypography.listFontSize(columnWidth: 500, viewportHeight: 845)), r3(500 * 0.0564),
                    "列表字号: 栏偏窄时宽度锚 0.0564×栏宽接管")
        expectEqual(LyricsWindowTypography.listFontSize(columnWidth: 200, viewportHeight: 200), 22, "列表字号: 下限 22")
        expectEqual(r3(LyricsWindowTypography.listFontSize(columnWidth: 0, viewportHeight: 0)), r3(min(640 * 0.0598, 460 * 0.0564)),
                    "列表字号: 还没量到栏尺寸时按 460×640 算")
        expectEqual(LyricsWindowTypography.listFontSize(columnWidth: 2000, viewportHeight: 2000, cap: 34), 34,
                    "列表字号: 迷你多行吃字号上限")
        expectEqual(LyricsWindowTypography.listFontSize(columnWidth: 200, viewportHeight: 200, cap: 34), 22,
                    "列表字号: 上限只压大不抬小")
        expectEqual(r3(LyricsWindowTypography.miniFontSize(CGSize(width: 420, height: 250), cap: 40)), r3(420 * 0.075),
                    "迷你字号: 默认尺寸下宽度锚 0.075×宽")
        expectEqual(LyricsWindowTypography.miniFontSize(CGSize(width: 2000, height: 2000), cap: 30), 30,
                    "迷你字号: 大窗口按用户上限")
        expectEqual(LyricsWindowTypography.miniFontSize(CGSize(width: 100, height: 50), cap: 30), 12,
                    "迷你字号: 下限 12")
    }

    // MARK: - 景深
    do {
        expectEqual(D.distance(index: 5, anchorIndex: 5, inGap: false), 0, "景深: 当前行距离 0")
        expectEqual(D.distance(index: 3, anchorIndex: 5, inGap: false), -2, "景深: 上面唱过的行距离为负")
        expectEqual(D.distance(index: 7, anchorIndex: 5, inGap: false), 2, "景深: 下面没唱到的行距离为正")
        expectEqual(D.distance(index: 5, anchorIndex: 5, inGap: true), -1, "景深: 间奏中刚唱完那行在「•••」上面第 1 行")
        expectEqual(D.distance(index: 6, anchorIndex: 5, inGap: true), 1, "景深: 间奏中下一句在「•••」下面第 1 行")
        expectEqual(D.distance(index: 3, anchorIndex: 5, inGap: true), -3, "景深: 间奏中更早的行从「•••」往上数")
        expectEqual(D.distance(index: 0, anchorIndex: 40, inGap: false), -D.maxDistance, "景深: 往上封顶 4")
        expectEqual(D.distance(index: 40, anchorIndex: 0, inGap: false), D.maxDistance, "景深: 往下封顶 4")
        expectEqual(D.distance(index: 3, anchorIndex: nil, inGap: false), nil, "景深: 没有锚点 → nil")
        expectEqual(D.opacity(distance: 0), 1, "景深: 当前行不透明度 1")
        expectEqual(r3(D.opacity(distance: 1)), 0.56, "景深: 下面第 1 行 0.56")
        expectEqual(r3(D.opacity(distance: -1)), 0.36, "景深: 上面第 1 行 0.36")
        expectEqual(r3(D.opacity(distance: 2)), 0.54, "景深: 下面第 2 行 0.54")
        expectEqual(r3(D.opacity(distance: -4)), 0.22, "景深: 上面第 4 行到底 0.22")
        expectEqual((1...D.maxDistance).allSatisfy { D.opacity(distance: $0) > D.opacity(distance: -$0) }, true,
                    "景深: 一样远时下面没唱到的比上面唱过的亮")
        expectEqual((1..<D.maxDistance).allSatisfy {
            D.opacity(distance: $0 + 1) <= D.opacity(distance: $0)
                && D.opacity(distance: -$0 - 1) <= D.opacity(distance: -$0)
        }, true, "景深: 越远越暗")
        expectEqual(D.opacity(distance: nil), 0.45, "景深: 没有锚点 0.45")
        expectEqual(D.blurRadius(distance: 0, fontSize: 50), 0, "景深: 当前行不糊")
        expectEqual(r3(D.blurRadius(distance: 1, fontSize: 100)), 4.2, "景深: 下面第 1 行 0.042×字号")
        expectEqual(r3(D.blurRadius(distance: -1, fontSize: 100)), 5.5, "景深: 上面第 1 行 0.055×字号,比下面糊")
        expectEqual(r3(D.blurRadius(distance: 3, fontSize: 100) - D.blurRadius(distance: 2, fontSize: 100)), 1.9,
                    "景深: 每远一行加 0.019×字号")
        expectEqual(r3(D.blurRadius(distance: nil, fontSize: 100)), 3, "景深: 没有锚点 0.03×字号")
    }

    // MARK: - 完整尺寸的排版与景深调节(LyricsWindowListTuning,07 章决策 216)
    do {
        let std = LyricsWindowListTuning.standard
        // 默认值下跟加这项设置前写死的那些数逐数相等(不取整、不留误差)。
        let upcoming: [Double] = [0.56, 0.54, 0.44, 0.34], past: [Double] = [0.36, 0.31, 0.26, 0.22]
        var exact = true
        for f in [22.0, 31.7, 37.3, 50.6, 68.25] as [CGFloat] {
            exact = exact && std.fontSize(auto: f) == f
                && std.romanizationFontSize(f) == f * 0.54 && std.translationFontSize(f) == f * 0.57
                && std.lineSpacing(f) == f * 0.98
                && std.romanizationGap(f) == 6 && std.perWordRomanizationOffset(f) == 0
                && std.translationGap(f) == 6 + f * 0.12
                && D.blurRadius(distance: nil, fontSize: f, tuning: std.depth) == f * 0.03
            for d in -4...4 where d != 0 {
                let rows = CGFloat(abs(d))
                exact = exact && D.blurRadius(distance: d, fontSize: f, tuning: std.depth)
                    == f * ((d > 0 ? 0.023 : 0.036) + 0.019 * rows)
            }
            exact = exact && LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: Double(f), extraSpacingEm: Double(std.extraLineSpacingEm))
                == Int((800 / (2.1 * Double(f))).rounded(.up)) + LyricsLineStagger.reachMarginRows
                && LyricsLineStagger.delayMs(distanceFromTop: 240, fontSize: Double(f), extraSpacingEm: Double(std.extraLineSpacingEm))
                == min(400, 240 / (3.0 * Double(f)) * 50)
        }
        for d in 1...4 {
            exact = exact && D.opacity(distance: d, tuning: std.depth) == upcoming[d - 1]
                && D.opacity(distance: -d, tuning: std.depth) == past[d - 1]
        }
        exact = exact && D.opacity(distance: 0, tuning: std.depth) == 1 && D.opacity(distance: nil, tuning: std.depth) == 0.45
            && D.opacity(distance: 5, tuning: std.depth) == 0.34
        expectEqual(exact, true, "排版景深: 九项默认时字号、读音 / 译文字号、行距、行内间距、各行不透明度、模糊半径、错开跟原来逐数相等")
        expectEqual(std.depth == .standard && LyricsWindowListTuning() == std && std.isStandard
                    && LyricsWindowListTuning.Item.allCases.allSatisfy { std[$0] == $0.defaultPercent && $0.range.contains($0.defaultPercent) },
                    true, "排版景深: 默认值都在各自范围里,景深三项默认都是 1 倍")

        // 变暗强度 k:0 不变暗,随距离渐变的形状不变,夹在 0…1;模糊强度 0 不糊。
        let off = LyricsWindowListTuning([.upcomingDim: 0, .pastDim: 0, .blur: 0]).depth
        expectEqual(([nil] + (-4...4).map { Optional($0) }).allSatisfy {
            D.opacity(distance: $0, tuning: off) == 1 && D.blurRadius(distance: $0, fontSize: 50, tuning: off) == 0
        }, true, "排版景深: 变暗 0% 时各行都不变暗(含还没唱到第一句),模糊 0% 时都不糊")
        let half = LyricsWindowListTuning([.upcomingDim: 50, .pastDim: 150, .blur: 200]).depth
        expectEqual(r3(D.opacity(distance: 1, tuning: half)), 0.78, "排版景深: 未唱变暗 50% → 1 − 0.44 × 0.5")
        expectEqual(r3(D.opacity(distance: nil, tuning: half)), 0.725, "排版景深: 还没唱到第一句按未唱那一项")
        expectEqual(r3(D.opacity(distance: -1, tuning: half)), 0.04, "排版景深: 已唱变暗 150% → 1 − 0.64 × 1.5")
        expectEqual(D.opacity(distance: -4, tuning: half), 0, "排版景深: 变暗再强也不低于 0")
        expectEqual((1..<4).allSatisfy { D.opacity(distance: -$0 - 1, tuning: half) <= D.opacity(distance: -$0, tuning: half)
                        && D.opacity(distance: $0 + 1, tuning: half) <= D.opacity(distance: $0, tuning: half) },
                    true, "排版景深: 调过强度仍是越远越暗")
        expectEqual(r3(D.blurRadius(distance: -1, fontSize: 100, tuning: half)), 11, "排版景深: 模糊 200% 半径翻倍")

        // 字号缩放乘在自动字号上,下限 22 跟着乘;副行大小是占正文的比例;间距三项是多出多少个字号的百分之几。
        let t = LyricsWindowListTuning([.fontScale: 150, .romanizationSize: 70, .translationSize: 40, .lineSpacing: -50,
                   .romanizationGap: 10, .translationGap: -20])
        let auto = LyricsWindowTypography.listFontSize(columnWidth: 100, viewportHeight: 100)
        expectEqual(t.fontSize(auto: auto), 33, "排版: 字号缩放 150% 时下限 22 也乘成 33")
        expectEqual([r3(t.romanizationFontSize(40)), r3(t.translationFontSize(40))], [28, 16], "排版: 读音 / 译文字号按占正文的比例")
        expectEqual(r3(t.lineSpacing(40)), 19.2, "排版: 行间距 −50% → (0.98 − 0.5) × 字号")
        expectEqual([r3(t.romanizationGap(40)), r3(t.perWordRomanizationOffset(40))], [10, 4],
                    "排版: 读音间距 +10% → 整行读音 6 + 4、逐词读音往下挪 4")
        expectEqual(r3(t.translationGap(40)), 2.8, "排版: 译文间距 −20% → 6 + (0.12 − 0.2) × 40")
        expectEqual(LyricsWindowListTuning([.translationGap: -20, .romanizationGap: -10]).translationGap(200) == 0
                    && LyricsWindowListTuning([.romanizationGap: -10]).romanizationGap(200) == 0, true, "排版: 行内间距不小于 0")
        expectEqual([LyricsWindowListTuning([.fontScale: 10])[.fontScale], LyricsWindowListTuning([.blur: 999])[.blur], LyricsWindowListTuning([.lineSpacing: .nan])[.lineSpacing]], [60, 200, 0],
                    "排版景深: 越界夹回范围,坏值按默认")
        expectEqual([LyricsWindowListTuning.Item.lineSpacing.percentText(10), LyricsWindowListTuning.Item.lineSpacing.percentText(0), LyricsWindowListTuning.Item.romanizationGap.percentText(-5),
                     LyricsWindowListTuning.Item.fontScale.percentText(120)], ["+10%", "0%", "\u{2212}5%", "120%"],
                    "排版景深: 间距带正负号,别的照常")
        expectEqual(t.layoutOnly == t && LyricsWindowListTuning([.blur: 0, .lineSpacing: 20]).layoutOnly == LyricsWindowListTuning([.lineSpacing: 20]), true,
                    "排版景深: 进重建键的那份只留排版几项,调景深不重建列表")
        expectEqual(std.overriding([.blur: 40])[.blur] == 40 && std.overriding([.blur: 40])[.fontScale] == 100, true,
                    "排版景深: 拖动途中的草稿只盖被拖的那一项")

        // 行间距调小,换句错开按实际行距:相邻两行起步差仍是 50ms,一屏多放下的行也带上。
        let tight = Double(LyricsWindowListTuning([.lineSpacing: -50]).extraLineSpacingEm)
        expectEqual(r3(LyricsLineStagger.delayMs(distanceFromTop: 2.5 * 50, fontSize: 50, extraSpacingEm: tight)), 50,
                    "错开: 行间距 −50% 时往下一行(2.5 倍字号)晚 50ms")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 48, extraSpacingEm: tight)
                    > LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 48), true,
                    "错开范围: 行间距调小,带上的行变多")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 48, extraSpacingEm: -5)
                    == Int((800 / (1.1 * 48)).rounded(.up)) + 4, true, "错开范围: 一行最矮按 1.1 倍字号算,不除到 0")

        // 图层版列表:行间距变了当场重排(不进重建键),锚点 / 间奏变了照换句走。
        let base = R.Inputs(scrollLineIndex: 4, currentGapIndex: nil, lineSpacing: 49)
        var spaced = base
        spaced.lineSpacing = 30
        var moved = spaced
        moved.scrollLineIndex = 5
        var gap = base
        gap.currentGapIndex = 4
        expectEqual([R.between(previous: nil, next: base), R.between(previous: base, next: base), R.between(previous: base, next: spaced),
                     R.between(previous: base, next: moved), R.between(previous: base, next: gap)],
                    [.none, .none, .geometry, .anchor, .anchor],
                    "排版: 只有行间距变了当场重排,锚点 / 间奏变了照换句的过渡走")
    }

    // MARK: - 完整尺寸的排版与景深调节(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let layer = source("lyrimuse/UI/LyricsLayerList.swift")
        let row = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let web = source("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        expectEqual(sourceHas(window, "guard !showsMiniLayout else { return .standard }\n        return playback.fullListTuning.overriding(listTuningOverride)"),
                    true, "排版景深(契约): 迷你「多行」共用列表但一律按默认画,完整尺寸叠上设置页预览的草稿")
        expectEqual(sourceBytes(window, contain: "listTuning.fontSize(auto: LyricsWindowTypography.listFontSize(")
                    && sourceBytes(window, contain: "private var lyricLineSpacing: CGFloat { listTuning.lineSpacing(lyricFontSize) }")
                    && sourceBytes(window, contain: "layout: listTuning.layoutOnly, subLines: subLines),")
                    && sourceBytes(window, contain: "depth: listTuning.depth, showsScrollIndicator: !centered,"),
                    true, "排版景深(契约): 图层版列表拿到字号、行距、行内间距和景深")
        expectEqual(sourceHas(layer, "let change = LyricsListRelayout.between(previous: previous?.relayoutInputs, next: next.relayoutInputs)")
                    && sourceHas(layer, "} else if change == .geometry {\n            relayout(next, transition: .none)"),
                    true, "排版(契约): 图层版列表行间距变了当场重排,暂停时拖滑杆也动")
        expectEqual(sourceBytes(layer, contain: "LyricsWindowDepth.opacity(distance: d, tuning: s.depth)")
                    && sourceBytes(layer, contain: "extraSpacingEm: Double(s.extraLineSpacingEm)"),
                    true, "景深(契约): 图层版各行和末尾创作者按景深滑杆,换句错开按实际行距")
        expectEqual(sourceBytes(row, contain: "y += style.layout.romanizationGap(style.fontSize)")
                    && sourceBytes(row, contain: "y += style.layout.translationGap(style.fontSize)")
                    && sourceBytes(row, contain: "style.layout.perWordRomanizationOffset(style.fontSize)"),
                    true, "排版(契约): 整行读音、逐词读音、译文的间距按滑杆")
        expectEqual(sourceBytes(web, contain: "playback.fullListTuning.fontSize(auto: LyricsWindowTypography.listFontSize(")
                    && sourceBytes(web, contain: "lineSpacing: tuning.lineSpacing(fs), extraLineSpacingEm: tuning.extraLineSpacingEm,")
                    && sourceBytes(web, contain: "depth: tuning.depth, showsScrollIndicator:"),
                    true, "网页歌词(契约): 字号、行距、间距、景深跟歌词窗口完整尺寸那九项")
        expectEqual(SettingsSearchCatalog.lyricsWindowFullOnlyTitles.isSuperset(of: ["字号缩放", "读音大小", "译文大小", "行间距", "读音间距",
                                                                                      "译文间距", "未唱变暗", "已唱变暗", "模糊"]),
                    true, "排版景深: 九项设置搜索只在完整尺寸")
    }

    // MARK: - 完整尺寸读音行、译文行各自的字体、粗细、颜色(LyricsWindowSubLineStyle,07 章决策 217)
    do {
        let follow = LyricsWindowSubLines.follow
        // 全跟随时跟加这项设置前写死的那些逐个相等:字体同正文,粗细读音细 2 档、译文细 1 档(正文粗体时是中等 / 半粗),
        // 颜色白字 0.73、跟随系统用次级色、深色档黑 0.5、自定义正文色 × 0.73,逐词读音正文色 × 0.75。
        var exact = true
        for main in ["", "PingFang SC", "Lato"] {
            exact = exact && follow.romanization.resolvedFontFamily(main: main) == main
                && follow.translation.resolvedFontFamily(main: main) == main
        }
        for w in OverlayFontWeight.allCases {
            exact = exact && follow.romanization.resolvedWeight(main: w, line: .romanization) == w.lighter(by: 2)
                && follow.translation.resolvedWeight(main: w, line: .translation) == w.lighter(by: 1)
        }
        exact = exact && follow.romanization.resolvedWeight(main: .bold, line: .romanization) == .medium
            && follow.translation.resolvedWeight(main: .bold, line: .translation) == .semibold
        let tones: [(LyricsWindowTextColorMode.Tone, LyricsWindowSubLineColor)] = [
            (.white, .white(opacity: 0.73)), (.systemPrimary, .systemSecondary),
            (.dark, .black(opacity: 0.5)), (.custom, .textColor(opacity: 0.73)),
        ]
        for (tone, expected) in tones {
            exact = exact && follow.romanization.color(textTone: tone) == expected && follow.translation.color(textTone: tone) == expected
                && LyricsWindowSubLineStyle.followColor(tone) == expected
        }
        exact = exact && follow.romanization.perWordColor == .textColor(opacity: 0.75)
            && follow.romanization.fixedColor == nil && follow.translation.fixedColor == nil
        expectEqual(exact, true, "读音译文样式: 全跟随时字体、粗细、颜色跟原来逐个相等")
        expectEqual(follow.isFollow && LyricsWindowSubLines() == follow && LyricsWindowSubLineStyle() == .follow
                    && LyricsWindowSubLines.Item.allCases.allSatisfy { follow[$0] == "" }, true,
                    "读音译文样式: 默认六项都是跟随(存空串)")

        // 自动 / 浅色 / 深色三种配色下的取值:跟随时按配色变,指定颜色时三种配色都用它、不再降透明度。
        let auto = LyricsWindowTextColorMode.auto
        expectEqual([follow.translation.color(textTone: auto.tone(hasArtworkBackground: true)),
                     follow.translation.color(textTone: auto.tone(hasArtworkBackground: false)),
                     follow.translation.color(textTone: LyricsWindowTextColorMode.light.tone(hasArtworkBackground: false)),
                     follow.translation.color(textTone: LyricsWindowTextColorMode.dark.tone(hasArtworkBackground: true))],
                    [.white(opacity: 0.73), .systemSecondary, .white(opacity: 0.73), .black(opacity: 0.5)],
                    "读音译文颜色: 跟随时自动(封面背景 / 别的背景)、浅色、深色各按正文色调")
        let orange = LyricsWindowSubLineStyle(colorHex: "#FF6A00")
        let rgba = LyricsWindowSubLineColor.RGBA(red: 1, green: Double(0x6A) / 255, blue: 0, alpha: 1)
        expectEqual([auto.tone(hasArtworkBackground: true), auto.tone(hasArtworkBackground: false),
                      LyricsWindowTextColorMode.light.tone(hasArtworkBackground: false),
                      LyricsWindowTextColorMode.dark.tone(hasArtworkBackground: false)].map { orange.color(textTone: $0) },
                     Array(repeating: .fixed(rgba), count: 4), "读音译文颜色: 指定颜色时三种配色都用它,不降透明度")
        expectEqual(orange.perWordColor, .fixed(rgba), "读音译文颜色: 逐词读音同样用指定颜色")
        expectEqual(LyricsWindowSubLineStyle(colorHex: "#FF6A0080").fixedColor?.alpha == Double(0x80) / 255, true, "读音译文颜色: 指定颜色带不透明度")
        expectEqual(LyricsWindowSubLineStyle(colorHex: "坏了").color(textTone: .white), .white(opacity: 0.73), "读音译文颜色: 认不出来的颜色按跟随")

        // 字体:系统字体用记号存,解析成空串交给 NSFont.overlayFont;指定的族不可用(删掉了)时回落跟随正文。
        expectEqual([LyricsWindowSubLineStyle(fontFamily: LyricsWindowSubLineStyle.systemFontFamily).resolvedFontFamily(main: "Lato"), LyricsWindowSubLineStyle(fontFamily: "Georgia").resolvedFontFamily(main: "Lato")],
                    ["", "Georgia"], "读音译文字体: 系统字体解析成空串,指定的族原样")
        let gone = LyricsWindowSubLines(romanization: LyricsWindowSubLineStyle(fontFamily: "Deleted Font", weight: .light),
                                        translation: LyricsWindowSubLineStyle(fontFamily: LyricsWindowSubLineStyle.systemFontFamily))
        let dropped = gone.droppingMissingFonts(available: ["Lato", "Georgia"])
        expectEqual(dropped.romanization.resolvedFontFamily(main: "Lato"), "Lato", "读音译文字体: 指定的字体删掉之后回落跟随正文")
        expectEqual(dropped.romanization.weight == .light && dropped.translation == gone.translation, true,
                    "读音译文字体: 回落只改字体,粗细不动,系统字体记号不当成缺的字体")
        expectEqual(gone.droppingMissingFonts(available: nil) == gone
                    && gone.droppingMissingFonts(available: ["Deleted Font"]) == gone, true,
                    "读音译文字体: 可用字体还没读到、或字体还在时原样")
        expectEqual(LyricsWindowSubLineStyle(weight: .heavy).resolvedWeight(main: .light, line: .romanization), .heavy, "读音译文粗细: 指定的粗细不看正文")

        // 存着的字符串 ↔ 调试深链里的写法(往返不变);认不出来的粗细按跟随。
        expectEqual([I.romanizationFont.storedValue(fromQuery: "follow"), I.translationFont.storedValue(fromQuery: "System"),
                     I.romanizationFont.storedValue(fromQuery: "PingFang SC"), I.romanizationWeight.storedValue(fromQuery: "Light"),
                     I.translationColor.storedValue(fromQuery: "ff6a00"), I.translationColor.storedValue(fromQuery: "#FF6A0080"),
                     I.romanizationWeight.storedValue(fromQuery: "thin"), I.romanizationColor.storedValue(fromQuery: "red"),
                     I.romanizationFont.storedValue(fromQuery: " ")],
                    ["", LyricsWindowSubLineStyle.systemFontFamily, "PingFang SC", "light", "#FF6A00FF", "#FF6A0080", nil, nil, nil],
                    "读音译文深链: 跟随、系统字体、族名、粗细、颜色各认得,认不出来的不收")
        let stored = LyricsWindowSubLines(romanization: LyricsWindowSubLineStyle(fontFamily: "Georgia", weight: .light, colorHex: "#FF6A00FF"),
                                          translation: LyricsWindowSubLineStyle(fontFamily: LyricsWindowSubLineStyle.systemFontFamily))
        expectEqual(I.allCases.allSatisfy { $0.storedValue(fromQuery: $0.queryValue(stored: stored[$0])) == stored[$0] }, true,
                    "读音译文深链: 存着的值写成深链再读回来不变")
        var edited = follow
        edited[.translationWeight] = "semibold"
        edited[.romanizationWeight] = "不是粗细"
        expectEqual([edited.translation.weight, edited.romanization.weight], [.semibold, nil], "读音译文粗细: 按项写,认不出来的按跟随")
        expectEqual(follow.overriding([.romanizationColor: "#FF6A00FF"]).romanization.colorHex == "#FF6A00FF"
                    && follow.overriding([.romanizationColor: "#FF6A00FF"]).translation == .follow, true,
                    "读音译文样式: 深链只改带了的那几项")
    }

    // MARK: - 完整尺寸读音行、译文行的样式(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let row = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let web = source("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(window, "private var subLines: LyricsWindowSubLines {\n        showsMiniLayout ? .follow : playback.fullSubLines\n    }")
                    && sourceHas(window, "layout: listTuning.layoutOnly, subLines: subLines),")
                    && sourceHas(window, "tuning: rowTuning,\n                            subLines: rowSubLines"),
                    true, "读音译文样式(契约): 迷你「多行」共用列表但一律跟随,完整尺寸的两份列表都拿到设置")
        expectEqual(sourceHas(window, ".map { lines, available in lines.droppingMissingFonts(available: available) }"), true,
                    "读音译文字体(契约): 指定的字体不可用时窗口按跟随正文画")
        expectEqual(sourceHas(window, "romaFontFamily: resolvedRomaFontFamily,\n            romaWeight: resolvedRomaWeight))")
                    && sourceHas(window, "base: romaColor ?? base.opacity(LyricsWindowSubLineStyle.perWordFollowOpacity)"),
                    true, "读音译文样式(契约): 逐词读音的字体、粗细进排版缓存键,颜色跟随时同原来正文色 × 0.75")
        expectEqual(sourceHas(row, "romaStyle.resolvedWeight(main: style.weight, line: .romanization)")
                    && sourceHas(row, "translationStyle.resolvedWeight(main: style.weight, line: .translation)")
                    && sourceHas(row, "romanization = romaStyle.fixedColor?.nsColor.cgColor ?? secondary")
                    && sourceHas(row, "romaColor fixedRomaColor: CGColor?, color: CGColor,"),
                    true, "读音译文样式(契约): 图层版列表的读音、译文、逐词读音按各自的字体、粗细、颜色")
        expectEqual(sourceHas(web, "subLines: playback.fullSubLines)")
                    && sourceHas(web, "switch LyricsWindowSubLineStyle.followColor(tone) {"),
                    true, "网页歌词(契约): 读音、译文的字体、粗细、颜色跟歌词窗口完整尺寸")
        expectEqual(sourceHas(settingsView, "s.lyricsWindowListTuning = .standard\n            s.lyricsWindowSubLines = .follow"), true,
                    "读音译文样式(契约): 完整尺寸「重置」把六项恢复成跟随")
    }

    // MARK: - 换句逐行错开
    do {
        expectEqual(LyricsLineStagger.progress(elapsedMs: 0), 0, "错开: 起步那一刻不动")
        expectEqual(LyricsLineStagger.progress(elapsedMs: -30), 0, "错开: 没到起步时刻不动")
        let half = (1...400).first { LyricsLineStagger.progress(elapsedMs: Double($0)) >= 0.5 } ?? 0
        expectEqual((140...165).contains(half), true, "错开: 约 0.15 秒走到一半(Apple 录屏拟合)")
        let peak = (1...1500).map { LyricsLineStagger.progress(elapsedMs: Double($0)) }.max() ?? 0
        expectEqual(peak < 1.01, true, "错开: 不回弹,过冲不到 1%(Apple 录屏拟合)")
        expectEqual(LyricsLineStagger.springDampingRatio < 1, true, "错开: 阻尼比小于 1(progress 按欠阻尼解算)")
        expectEqual(abs(LyricsLineStagger.progress(elapsedMs: LyricsLineStagger.springSettleMs) - 1) <= 0.005, true, "错开: 落定时刻剩余不到千分之五")
        expectEqual(LyricsLineStagger.delayMs(distanceFromTop: -100, fontSize: 50), 0, "错开: 视口顶上面的行不等")
        expectEqual(r3(LyricsLineStagger.delayMs(distanceFromTop: 150, fontSize: 50)), 50, "错开: 往下 3 倍字号晚 50ms")
        expectEqual(LyricsLineStagger.delayMs(distanceFromTop: 100_000, fontSize: 50), LyricsLineStagger.maxDelayMs, "错开: 起步延迟封顶")
        expectEqual(LyricsLineStagger.remaining(elapsedMs: 30, delayMs: 50), 1, "错开: 起步前整段垫着")
        expectEqual(abs(LyricsLineStagger.remaining(elapsedMs: LyricsLineStagger.settleMs, delayMs: LyricsLineStagger.maxDelayMs)) <= 0.005, true,
                    "错开: settleMs 时最晚起步的那行也落定")
    }

    // MARK: - 跑马灯的滚动动画(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let marquee = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/MarqueeText.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(marquee.isEmpty, false, "跑马灯(契约): 读到源码")
        expectEqual(sourceHas(marquee, ".transaction { $0.animation = nil }\n            .geometryGroup()\n            .offset(x: -offset)"),
                    true, "跑马灯(契约): 内容摘掉动画之后先 geometryGroup 再 offset —— 少了它 offset 的滚动动画一起被摘掉,一步跳到终点")
    }

    // MARK: - 在动的可点内容不常驻命中(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "命中(契约): 读到源码")
        expectEqual(sourceHas(window, ".modifier(LineStagger(model: staggers ? stagger : .inert, fontSize: fontSize,\n"
                              + "extraSpacingEm: tuning.extraLineSpacingEm))\n        .allowsHitTesting(false)\n"),
                    true, "命中(契约): 歌词行的错开位移连同行内容不参与命中,悬停 / 点按由外面不动的矩形接 —— 在动的可命中内容让主线程每帧重算标题栏拖窗区")
    }

    // MARK: - 逐帧时钟节流(FrameCadence)
    do {
        expectEqual(FrameCadence.isDue(sinceLast: 1.0 / 60, minimumInterval: 1.0 / 60), true, "节流: 60Hz 屏上要 60Hz,每帧都刷")
        expectEqual(FrameCadence.isDue(sinceLast: 0.0160, minimumInterval: 1.0 / 60), true, "节流: 帧间隔抖短 0.7ms 仍算到点,不隔帧")
        expectEqual(FrameCadence.isDue(sinceLast: 1.0 / 120, minimumInterval: 1.0 / 60), false, "节流: 120Hz 屏上要 60Hz,隔一帧刷")
        expectEqual(FrameCadence.isDue(sinceLast: 2.0 / 120, minimumInterval: 1.0 / 60), true, "节流: 120Hz 屏上第二帧到点")
        expectEqual(FrameCadence.isDue(sinceLast: 0.001, minimumInterval: 0), true, "节流: 间隔 0 每帧都刷")
        var updates = 0
        var last = -1.0
        for k in 0..<60 {
            let t = Double(k) / 60
            if FrameCadence.isDue(sinceLast: t - last, minimumInterval: 0.25) {
                updates += 1
                last = t
            }
        }
        expectEqual(updates, 4, "节流: 0.25 秒档在 60Hz 屏上每秒刷 4 次")
    }

    // MARK: - 封面背景的颜色、几何与转动(AMBackdrop,07 章决策 186)
    do {
        let m = AMBackdrop.colorMatrix(darken: 0.65)
        func apply(_ c: [Double]) -> [Double] { m.rows.map { r in zip(r, c).map(*).reduce(0, +) + m.bias } }
        let gray = apply([0.5, 0.5, 0.5])
        expectEqual(abs(gray[0] - gray[1]) < 1e-9 && abs(gray[1] - gray[2]) < 1e-9, true, "背景颜色: 灰进灰出")
        let k = AMBackdrop.contrast, pivot = AMBackdrop.contrastPivot
        expectEqual(abs(gray[0] - (k * (0.9 * 0.65 * 0.5 + 0.1) + (1 - k) * pivot)) < 1e-9, true,
                    "背景颜色: 压暗 0.65、混 10% 白,再绕支点拉对比度")
        let warm = apply([0.6, 0.4, 0.4])
        expectEqual(abs((warm[0] - warm[1]) - k * 0.9 * 0.65 * 0.2 * AMBackdrop.saturation) < 1e-9, true, "背景颜色: 通道差按饱和倍数放大")
        let flat = AMBackdrop.colorMatrix(darken: 0.65, contrast: 1)
        expectEqual(abs(flat.bias - 0.1) < 1e-9, true, "背景颜色: 不拉对比度时纯黑混进 10% 白")
        expectEqual(apply([0.2, 0.2, 0.2])[0] < flat.rows[0].reduce(0, +) * 0.2 + flat.bias, true, "背景颜色: 对比度把暗色压得更暗")

        for v in [0.0, 0.3, 0.7, 1.0] {
            let c = AMBackdrop.lutCorrect(v, v, v)
            expectEqual(abs(c.0 - v) < 0.02 && abs(c.1 - v) < 0.02 && abs(c.2 - v) < 0.02, true, "背景色表: 灰阶基本不动(\(v))")
        }
        let red = AMBackdrop.lutCorrect(1, 0, 0), blue = AMBackdrop.lutCorrect(0, 0, 1)
        expectEqual(red.0 < 0.8 && blue.2 < 0.8, true, "背景色表: 压纯红、纯蓝")
        let yellow = AMBackdrop.lutCorrect(1, 1, 0), green = AMBackdrop.lutCorrect(0, 1, 0)
        expectEqual(yellow.0 > 0.95 && yellow.1 > 0.95 && green.1 > 0.95, true, "背景色表: 黄、绿不压")
        let wild = AMBackdrop.lutCorrect(1.7, -0.4, 0.2)
        expectEqual([wild.0, wild.1, wild.2].allSatisfy { (0...1).contains($0) }, true, "背景色表: 越界输入先夹再算")
        expectEqual(AMBackdrop.colorCube(dimension: 5).count, 5 * 5 * 5 * 16, "背景色表: 色立方按 RGBA Float32 排")

        let size = CGSize(width: 1000, height: 600)
        let p0 = AMBackdrop.placement(layer: 0, viewSize: size, time: 0)
        expectEqual(p0.center == CGPoint(x: 500, y: 300) && p0.angle == 0 && p0.halfSide == 700, true,
                    "背景几何: 第一份居中、半边长 1.4 × 长边一半")
        let p2 = AMBackdrop.placement(layer: 2, viewSize: size, time: 0)
        expectEqual(abs(p2.center.x - 850) < 1e-9 && abs(p2.center.y - 650) < 1e-9, true, "背景几何: 第三份起点偏右上")
        let q2 = AMBackdrop.placement(layer: 2, viewSize: size, time: 60)
        expectEqual(abs(q2.center.x - 850) < 1e-6 && abs(q2.center.y - (-50)) < 1e-6, true,
                    "背景几何: 第三份跟着第一份公转(240 秒一圈,60 秒顺时针转四分之一)")
        expectEqual(abs(q2.angle - (-2 * Double.pi * 60 / 180 - Double.pi / 2)) < 1e-9, true, "背景几何: 第三份总转角 = 自转 + 公转")
        let tall = AMBackdrop.placement(layer: 0, viewSize: CGSize(width: 400, height: 900), time: 0)
        expectEqual(tall.halfSide, 630, "背景几何: 竖窗按长边铺")

        let a = AMBackdrop.turnAngles(period: 140, start: 0)
        expectEqual(a.count, 1401, "背景转动: 140 秒一圈按 10Hz 取 1400 档")
        expectEqual(a.first, 0, "背景转动: 从起点出发")
        expectEqual(abs(a.last! + 2 * Double.pi) < 1e-9, true, "背景转动: 转满一整圈(顺时针),循环接得上")
        expectEqual(zip(a, a.dropFirst()).allSatisfy { $1 < $0 }, true, "背景转动: 一路同向")
        expectEqual(zip(a, a.dropFirst()).map { ($0 - $1) * 180 / .pi }.max()! < 0.3, true, "背景转动: 一档转不到 0.3°")
        let b = AMBackdrop.turnAngles(period: 240, start: 60)
        expectEqual(abs(b[0] + Double.pi / 2) < 1e-9, true, "背景转动: 起点按动画起点取")
        expectEqual((0..<50).allSatisfy { (0..<AMBackdrop.cycle).contains(AMBackdrop.startTime(seed: UInt64($0) &* 0x9E37_79B9_7F4A_7C15)) },
                    true, "背景转动: 起点落在一个完整周期里")

        let window = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(window, contain: "spin.calculationMode = .discrete"), true,
                    "背景转动(契约): 走离散关键帧(07 章决策 172)")
        expectEqual(sourceBytes(window, contain: "CABasicAnimation(keyPath: \"transform.rotation.z\")"), false,
                    "背景转动(契约): 不用连续插值的旋转动画")
    }

    // MARK: - 封面背景烘焙(AMBackdrop.bake,07 章决策 173、186)
    do {
        let n = 64
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n / 2, height: n / 2))
        if let baked = AMBackdrop.bake(ctx.makeImage()!) {
            expectEqual(baked.base.width == 240 && baked.overlay.width == 240, true, "背景烘焙: 两张位图都存 240²(07 章决策 173)")
            func alpha(_ img: CGImage, _ x: Int, _ y: Int) -> UInt8 {
                let data = img.dataProvider!.data! as Data
                return data[y * img.bytesPerRow + x * img.bitsPerPixel / 8 + 3]
            }
            expectEqual(alpha(baked.base, 0, 0), 255, "背景烘焙: 底层外延到角上仍不透明")
            expectEqual(alpha(baked.overlay, 0, 0), 0, "背景烘焙: 上层四角透明")
            expectEqual(alpha(baked.overlay, 120, 120) > 240, true, "背景烘焙: 上层中间不透明")
            expectEqual(baked.meanColor.r > baked.meanColor.b, true, "背景烘焙: 均色随封面主色(红多蓝少)")
        } else {
            expectEqual(true, false, "背景烘焙: 合成图烘得出来")
        }
    }

    // MARK: - 逐帧时钟降频(FrameCadence.linkRate,07 章决策 140)
    do {
        expectEqual(FrameCadence.linkRate(intervals: [0.25], displayRate: 60), 4, "降频: 只剩 0.25 秒档时 60Hz 屏上降到 4Hz")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 0.25], displayRate: 120), 4, "降频: 120Hz 屏上同样降到 4Hz")
        expectEqual(FrameCadence.linkRate(intervals: [1.0 / 30], displayRate: 60), 30, "降频: 30Hz 档在 60Hz 屏上降到 30Hz")
        expectEqual(FrameCadence.linkRate(intervals: [1.0 / 60], displayRate: 120), 60, "降频: 60Hz 档在 120Hz 屏上降到 60Hz")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 1.0 / 60], displayRate: 120), 60, "降频: 120Hz 屏上 4Hz 加 60Hz 降到 60Hz")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 1.0 / 30], displayRate: 120), 60, "降频: 30 帧和 4 帧取公约数 2 帧")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 1.0 / 60], displayRate: 60), nil, "降频: 60Hz 屏上要 60Hz 就是跟屏幕走")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 0], displayRate: 60), nil, "降频: 有要逐帧的(过渡)不降")
        expectEqual(FrameCadence.linkRate(intervals: [0.25, 1.0 / 30], displayRate: 60), nil, "降频: 15 帧和 2 帧没有大于 1 的公约数,不降")
        expectEqual(FrameCadence.linkRate(intervals: [0.25], displayRate: 75), nil, "降频: 0.25 秒不是整数个 75Hz 帧,不降")
        expectEqual(FrameCadence.linkRate(intervals: [], displayRate: 60), nil, "降频: 没有在用的票")
        expectEqual(FrameCadence.linkRate(intervals: [0.25], displayRate: 0), nil, "降频: 屏幕刷新率读不到不降")
        expectEqual(FrameCadence.linkRate(intervals: [0.25], displayRate: 59.94), 3.996, "降频: 59.94Hz 屏上 0.25 秒按 15 帧算")
        expectEqual(FrameCadence.linkRate(intervals: [0.25], displayRate: 1 / 0.0166666), 4, "降频: 帧长读数的零头不改档位")
        expectEqual(FrameCadence.animationCeiling(displayMaximum: 120), 120, "图层动画帧率: 120Hz 屏上限 120")
        expectEqual(FrameCadence.animationCeiling(displayMaximum: 144), 144, "图层动画帧率: 144Hz 外接屏上限跟到 144")
        expectEqual(FrameCadence.animationCeiling(displayMaximum: 60), 60, "图层动画帧率: 60Hz 屏上限 60")
        expectEqual(FrameCadence.animationCeiling(displayMaximum: 48), FrameCadence.animationFloor, "图层动画帧率: 不到 60Hz 的屏按下限,区间不倒挂")
        expectEqual(FrameCadence.animationCeiling(displayMaximum: 0), FrameCadence.animationFloor, "图层动画帧率: 读不到屏幕按下限")
        // 降下来之后每一档照旧按自己的间隔准点刷新:10 秒里刷的次数正好是 10 / 间隔
        let cases: [([Double], Double)] = [([0.25], 60), ([0.25], 120), ([0.25], 144), ([0.25], 59.94),
                                           ([1.0 / 30], 60), ([0.25, 1.0 / 60], 120), ([0.25, 1.0 / 30], 120)]
        for (intervals, display) in cases {
            guard let rate = FrameCadence.linkRate(intervals: intervals, displayRate: display) else {
                expectEqual(true, false, "降频: \(intervals) 在 \(display)Hz 屏上应该降")
                continue
            }
            let ticks = Int((rate * 10).rounded())
            for interval in intervals {
                var updates = 0
                var last = -1.0
                for k in 0..<ticks {
                    let t = Double(k) / rate
                    if FrameCadence.isDue(sinceLast: t - last, minimumInterval: interval) {
                        updates += 1
                        last = t
                    }
                }
                let expected = Int((10 / interval).rounded())
                expectEqual(updates, expected, "降频: \(display)Hz 屏降到 \(rate)Hz 时 \(interval) 秒档 10 秒刷 \(expected) 次")
            }
        }
    }

    // MARK: - 各行景深的过渡曲线(LyricsDepthMotion,07 章决策 106)
    do {
        expectEqual(LyricsDepthMotion.progress(.line, elapsed: 0), 0, "景深过渡: 换句弹簧从 0 起")
        expectEqual(abs(LyricsDepthMotion.progress(.line, elapsed: 0.225) - 0.8210) < 0.001, true,
                    "景深过渡: 半个 response 走到 82%(同 SwiftUI .smooth(duration: 0.45) 那条临界阻尼弹簧)")
        expectEqual(abs(LyricsDepthMotion.progress(.line, elapsed: 0.45) - 0.9864) < 0.001, true, "景深过渡: 一个 response 走到 98.6%")
        expectEqual(abs(LyricsDepthMotion.settleSeconds(.line) - 0.6613) < 0.001, true, "景深过渡: 离终点不到千分之一算走完,约 0.66 秒")
        expectEqual(LyricsDepthMotion.progress(.line, elapsed: LyricsDepthMotion.settleSeconds(.line)), 1, "景深过渡: 走完恒为 1")
        let ramp = stride(from: 0.0, through: 0.7, by: 0.005).map { LyricsDepthMotion.progress(.line, elapsed: $0) }
        expectEqual(zip(ramp, ramp.dropFirst()).allSatisfy { $1 >= $0 }, true, "景深过渡: 换句弹簧单调、不过冲")
        expectEqual(abs(LyricsDepthMotion.progress(.hover, elapsed: 0.08) - 0.6846) < 0.001, true,
                    "景深过渡: 悬停走一半时间到 68.5%(同 SwiftUI .easeOut(duration: 0.16))")
        expectEqual(abs(LyricsDepthMotion.progress(.hover, elapsed: 0.04) - 0.3781) < 0.001, true, "景深过渡: 悬停走四分之一时间到 37.8%")
        expectEqual(LyricsDepthMotion.progress(.hover, elapsed: 0.16), 1, "景深过渡: 悬停 0.16 秒到位")
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var ch = LyricsDepthMotion.Channel(value: 0.3, now: t0)
        expectEqual(ch.isMoving(at: t0), false, "景深过渡: 新建时不动")
        ch.retarget(to: 1, curve: .line, now: t0)
        let t1 = t0.addingTimeInterval(0.1)
        let mid = ch.value(at: t1)
        expectEqual(mid > 0.3 && mid < 1, true, "景深过渡: 走到一半在两端之间(\(mid))")
        ch.retarget(to: 0.2, curve: .line, now: t1)
        expectEqual(abs(ch.value(at: t1) - mid) < 1e-12, true, "景深过渡: 中途换目标从此刻画着的值接着走,不跳")
        expectEqual(ch.isMoving(at: t1.addingTimeInterval(0.3)), true, "景深过渡: 换目标之后还在走")
        let done = t1.addingTimeInterval(LyricsDepthMotion.settleSeconds(.line))
        expectEqual(ch.value(at: done), 0.2, "景深过渡: 走完停在新目标")
        expectEqual(ch.isMoving(at: done), false, "景深过渡: 走完不再动")
        expectEqual(ch.end, done, "景深过渡: 走完的时刻 = 开始 + 这条曲线的时长")
        ch.retarget(to: 0.9, curve: nil, now: t0.addingTimeInterval(5))
        expectEqual(ch.value(at: t0.addingTimeInterval(5)), 0.9, "景深过渡: 瞬时那一种直接落到目标")
        expectEqual(ch.isMoving(at: t0.addingTimeInterval(5)), false, "景深过渡: 瞬时不开时钟")
    }

    // MARK: - 各行景深逐帧推、不挂隐式动画(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "景深(契约): 读到源码")
        expectEqual(sourceBytes(window, contain: ".animation(LyricsWindowView.lineTransition, value: distance)"), false,
                    "景深(契约): 歌词行和创作者行不挂 SwiftUI 隐式动画 —— 进程里有 SwiftUI ScrollView 时它每帧渲染两次")
        expectEqual(sourceBytes(window, contain: ".animation(isActive ? nil : LyricsWindowView.lineTransition"), false,
                    "景深(契约): 当前行的不透明度也不靠隐式动画")
        expectEqual(window.components(separatedBy: ".modifier(RowDepth(inputs: .init(").count - 1, 2,
                    "景深(契约): 歌词行和创作者行都走 RowDepth")
        expectEqual(sourceBytes(window, contain: "o.retarget(to: new.opacity, curve: curve == .line && new.isActive ? nil : curve, now: now)"), true,
                    "景深(契约): 换句时当前行的不透明度瞬时到位(跟着爬会跟填色相乘出先暗一拍的凹陷)")
        expectEqual(window.components(separatedBy: "FrameTimeline(timebase: .transition, paused: !moving) { now in").count - 1, 2,
                    "景深(契约): 时钟是这扇窗的 display link(各行景深与滚动指示条)")
        expectEqual(sourceHas(window, "isActive: isActive)))\n        // 外层的动画"), true,
                    "景深(契约): 整行外面挡一道外层动画,景深自己逐帧走")
        expectEqual(sourceBytes(window, contain: "static let lineTransition: Animation = .smooth(duration: 0.45)"), true,
                    "景深(契约): 进出间奏那条曲线还是 0.45 秒")
        expectEqual(LyricsDepthMotion.lineResponse, 0.45, "景深(契约): 各行逐帧算的弹簧跟 lineTransition 同一个时长")
        expectEqual(sourceBytes(window, contain: ".animation(metrics.glides ? Self.glide : nil, value: f)"), false,
                    "景深(契约): 滚动指示条换句那一下也不挂 SwiftUI 隐式动画")
        expectEqual(sourceBytes(window, contain: "ch.retarget(to: new, curve: metrics.glides ? .line : nil, now: now)"), true,
                    "景深(契约): 指示条换句时沿同一条弹簧逐帧推,用户自己滚时直接跟手")
    }

    // MARK: - 歌词窗口逐帧时钟走 display link(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        let frame = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/FrameTimeline.swift"),
                                 encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty || frame.isEmpty, false, "逐帧时钟(契约): 读到源码")
        expectEqual(sourceBytes(window, contain: "TimelineView(.animation("), false,
                    "逐帧时钟(契约): 歌词窗口不用 TimelineView(.animation) —— 进程里有 SwiftUI ScrollView 时它驱动的每一帧要完整渲染两次")
        expectEqual(sourceBytes(window, contain: "FrameTimeline(minimumInterval: WordKaraokeGradient.windowRefreshInterval,"), true,
                    "逐帧时钟(契约): 逐字填色细时钟走 FrameTimeline")
        expectEqual(sourceBytes(window, contain: "FrameTimeline(minimumInterval: Self.coarseInterval,"), true,
                    "逐帧时钟(契约): 逐字填色粗时钟走 FrameTimeline")
        expectEqual(sourceBytes(window, contain: "FrameTimeline(timebase: .transition, paused: shifts.isEmpty)"), true,
                    "逐帧时钟(契约): 换句错开走 FrameTimeline")
        expectEqual(sourceBytes(window, contain: ".environment(\\.frameClock, frameClock)"), true,
                    "逐帧时钟(契约): 时钟挂在这一份所在的窗口上")
        expectEqual(sourceBytes(frame, contain: "displayLink(target: proxy, selector: selector)"), true,
                    "逐帧时钟(契约): 时钟是宿主窗口的 display link")
        let layerList = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsLayerList.swift"),
                                     encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(layerList, contain: "FrameCadence.animationCeiling(displayMaximum: window?.screen?.maximumFramesPerSecond ?? 0)"), true,
                    "图层动画帧率(契约): 图层列表的动画上限取所在屏幕的最高刷新率")
        expectEqual(sourceBytes(layerList, contain: "CAFrameRateRange(minimum: 60"), false,
                    "图层动画帧率(契约): 图层列表不写死帧率区间")
        expectEqual(sourceBytes(frame, contain: "let rate = FrameCadence.linkRate(intervals: tickets.map(\\.minimumInterval), displayRate: display)"), true,
                    "逐帧时钟(契约): display link 按在用的票要的间隔降频")
        expectEqual(frame.components(separatedBy: "retune(").count - 1, 4,
                    "逐帧时钟(契约): 起链、换票、每一拍都重新定档(三处调用加定义)")
        expectEqual(sourceBytes(frame, contain: "if faster, lastFrame != nil { lastFrame = CACurrentMediaTime() }"), true,
                    "逐帧时钟(契约): 换到更快的一档时从这一刻算卡顿 —— 慢档最后一拍的目标时刻还在后面")
    }

    // MARK: - 图层列表的时间轴(LyricsLayerTiming)
    do {
        let band = KaraokeFill.wordEdgeSoftenBand
        let f = LyricsLayerTiming.fillTrack(startMs: 1000, durationMs: 500, nowMs: 900, rate: 1)
        expectEqual(abs(f.beginOffset - (1000 - band * 500 - 900) / 1000) < 1e-9, true,
                    "图层时间轴: 填色从开唱前 band 个时长起走,离此刻多少秒")
        expectEqual(abs(f.duration - (1 + 2 * band) * 0.5) < 1e-9, true, "图层时间轴: 软边从左外走到右外共 (1+2band) 个时长")
        let fast = LyricsLayerTiming.fillTrack(startMs: 1000, durationMs: 500, nowMs: 900, rate: 2)
        expectEqual(abs(fast.duration - f.duration / 2) < 1e-9 && abs(fast.beginOffset - f.beginOffset / 2) < 1e-9, true,
                    "图层时间轴: 倍速时墙钟时长按速率缩短")
        let short = LyricsLayerTiming.fillTrack(startMs: 0, durationMs: 10, nowMs: 0, rate: 1)
        expectEqual(abs(short.duration - (1 + 2 * band) * Double(KaraokeFill.minWordDurationMs) / 1000) < 1e-9, true,
                    "图层时间轴: 太短的词按最短可扫时长走,同 fillFraction")
        expectEqual(LyricsLayerTiming.fillCenter(startMs: 1000, durationMs: 500, atMs: 0), LyricsLayerTiming.unsungCenter, "图层时间轴: 开唱前整词未唱")
        expectEqual(LyricsLayerTiming.fillCenter(startMs: 1000, durationMs: 500, atMs: 9000), LyricsLayerTiming.sungCenter, "图层时间轴: 唱完整词已唱")
        expectEqual(abs(LyricsLayerTiming.fillCenter(startMs: 1000, durationMs: 500, atMs: 1250) - 0.5) < 1e-9, true,
                    "图层时间轴: 唱到一半软边中心在词中间")
        let rise = LyricsLayerTiming.Motion(riseStartMs: 1000, amplitude: 3)
        expectEqual(rise.pose(atMs: 1000).lift, 0, "图层时间轴: 开唱那一刻还没浮")
        expectEqual(rise.pose(atMs: 1000 + Double(KaraokeLift.durationMs)).lift, 3, "图层时间轴: 上浮曲线走完到顶")
        expectEqual(rise.activeRangeMs, 1000...(1000 + Double(KaraokeLift.durationMs)), "图层时间轴: 只有上浮时变化段就是那 1.4 秒")
        let span = LyricsWordEmphasis.Span(startMs: 1000, endMs: 3000)
        let emph = LyricsLayerTiming.Motion(riseStartMs: 1000, amplitude: 3, emphasis: span)
        let mid = emph.pose(atMs: 2000)
        expectEqual(abs(mid.lift - (KaraokeLift.progress(elapsedMs: 1000) * 3 + LyricsWordEmphasis.frame(for: span, atMs: 2000).extraLift * 3)) < 1e-9,
                    true, "图层时间轴: 长音强调的额外上浮跟普通上浮同一个幅度,叠在上面")
        expectEqual(mid.scale > 1 && mid.glow > 0, true, "图层时间轴: 强调窗口里有放大和辉光")
        expectEqual(emph.activeRangeMs.upperBound, 3000, "图层时间轴: 有强调时变化段走到词尾")
        expectEqual(LyricsLayerTiming.poseTrack(rise, nowMs: 5000, rate: 1) == nil, true, "图层时间轴: 已经走完的不排关键帧,画终态")
        if let early = LyricsLayerTiming.poseTrack(rise, nowMs: 500, rate: 1) {
            expectEqual(abs(early.beginOffset - 0.5) < 1e-9, true, "图层时间轴: 还没开唱的从开唱那一刻起排")
            expectEqual(early.poses.first, .rest, "图层时间轴: 关键帧从静止的样子起")
            expectEqual(early.keyTimes.first == 0 && early.keyTimes.last == 1 && zip(early.keyTimes, early.keyTimes.dropFirst()).allSatisfy { $0 < $1 },
                        true, "图层时间轴: 关键帧时刻从 0 到 1 递增")
            expectEqual(early.poses.count >= Int(Double(KaraokeLift.durationMs) / 1000 * LyricsLayerTiming.samplesPerSecond), true,
                        "图层时间轴: 每秒至少 60 个关键帧")
        } else {
            expectEqual(true, false, "图层时间轴: 还没开唱的应当排出关键帧")
        }
        if let late = LyricsLayerTiming.poseTrack(rise, nowMs: 1700, rate: 1) {
            expectEqual(late.beginOffset, 0, "图层时间轴: 走到一半的从此刻起排")
            expectEqual(abs(late.poses.first!.lift - rise.pose(atMs: 1700).lift) < 1e-9, true, "图层时间轴: 第一帧就是此刻的姿态")
        } else {
            expectEqual(true, false, "图层时间轴: 走到一半的应当排出关键帧")
        }
    }

    // MARK: - 图层列表非当前行的定格:只重套样子变了的行(LyricsLayerRestLedger)
    do {
        var ledger = LyricsLayerRestLedger()
        var current = 10, lift = 2.5, rises = true
        func pose(_ i: Int) -> LyricsLayerRestPose { LyricsLayerRestPose(raised: rises && i <= current, lift: lift) }
        func step(rows: Int = 100, active: Set<Int>? = nil) -> [Int] {
            ledger.repaints(rows: rows, active: active ?? [current], pose: pose).map(\.row)
        }
        expectEqual(step().count, 99, "定格: 新表除当前行外每行都套一次")
        expectEqual(step(), [], "定格: 拖完松手(强制重排)、样子都没变 —— 一行也不重套")
        current = 11
        expectEqual(step(), [10], "定格: 换句只重套刚唱完的那一行(它之前按时间轴走过)")
        expectEqual(step(active: [11, 12]), [], "定格: 重叠着唱的下一行转成按时间轴走,不重套别的行")
        expectEqual(step(), [12], "定格: 重叠那一行退回定格时重套")
        lift = 3
        expectEqual(step(), Array(0...10), "定格: 上浮高度变了(字号变)—— 唱过的行全部重套,没唱过的不浮、样子没变")
        rises = false
        expectEqual(step(), Array(0...10), "定格: 关掉上浮 —— 唱过的行全部落回")
        expectEqual(step(rows: 100).count, 0, "定格: 同一张表再来一次不重套")
        expectEqual(step(rows: 101).count, 100, "定格: 换了一张表(行数变)—— 除当前行外全部重套")
        var fresh = LyricsLayerRestLedger()
        _ = fresh.repaints(rows: 5, active: [], pose: { _ in LyricsLayerRestPose(raised: false, lift: 4) })
        expectEqual(fresh.repaints(rows: 5, active: [], pose: { _ in LyricsLayerRestPose(raised: false, lift: 9) }).count, 0,
                    "定格: 没唱过的行不看上浮高度")
        expectEqual(fresh.repaints(rows: 5, active: [], pose: { _ in LyricsLayerRestPose(raised: true, lift: 9) }).count, 5,
                    "定格: 从没唱过变成唱过,每行都重套")
        var partial = LyricsLayerRestLedger()
        func fill(_ built: [Int], active: Set<Int> = []) -> [Int] {
            partial.repaints(rows: 1000, built: built, active: active) { _ in LyricsLayerRestPose(raised: true, lift: 3) }.map(\.row)
        }
        expectEqual(fill([4, 5, 6], active: [5]), [4, 6], "定格: 长内容只套建着图层的行")
        expectEqual(fill([4, 6, 7]), [7], "定格: 补建一行只套那一行")
        partial.forget(4)
        partial.forget(5000)
        expectEqual(fill([4, 6, 7]), [4], "定格: 图层拆掉再建出来的行必套一次")
    }

    // MARK: - 长内容只建视口附近的行(LyricsLayerRowWindow)
    do {
        let normal = LyricsLayerRowWindow(rows: LyricsLayerRowWindow.minimumPartialRows - 1)
        expectEqual(normal.isPartial, false, "长内容: 普通歌曲不分段")
        expectEqual(normal.built.count, LyricsLayerRowWindow.minimumPartialRows - 1, "长内容: 普通歌曲整首都建")
        var untouched = normal
        expectEqual(untouched.update(areas: [.init(tops: (0..<299).map { CGFloat($0 * 50) }, scroll: 0)], heights: Array(repeating: 40, count: 299),
                                     viewport: 400, pinned: [], trims: true).isEmpty, true, "长内容: 普通歌曲滚动时不建不拆")

        // 6000 行,每行高 40、间距 10;视口 400(八行)。
        let n = 6000, viewport: CGFloat = 400
        let tops = (0..<n).map { CGFloat(100 + $0 * 50) }, heights = [CGFloat](repeating: 40, count: n)
        var w = LyricsLayerRowWindow(rows: n)
        expectEqual(w.isPartial && w.built.isEmpty, true, "长内容: 几千行的一张表装上时一行都不建")
        func move(_ scroll: CGFloat, also: CGFloat? = nil, pinned: Set<Int> = [], trims: Bool = true) -> LyricsLayerRowWindow.Change {
            w.update(areas: ([scroll] + (also.map { [$0] } ?? [])).map { .init(tops: tops, scroll: $0) }, heights: heights,
                     viewport: viewport, pinned: pinned, trims: trims)
        }
        func covers(_ scroll: CGFloat, margin: CGFloat) -> Bool {
            let built = Set(w.built)
            return (0..<n).allSatisfy { i in
                tops[i] + heights[i] <= scroll - margin * viewport || tops[i] >= scroll + (1 + margin) * viewport || built.contains(i)
            }
        }
        let first = move(100_000)
        expectEqual(first.build == w.built && first.drop.isEmpty, true, "长内容: 第一次只有补建")
        expectEqual(w.built.count < 40, true, "长内容: 6000 行只建三屏左右,不会一次建满(建了 \(w.built.count))")
        expectEqual(covers(100_000, margin: 1), true, "长内容: 视口上下各一屏都建好,换句的位移动画要用")
        expectEqual(move(100_000).isEmpty, true, "长内容: 没滚动就不再建拆")
        expectEqual(move(100_300).drop, [], "长内容: 滚一点只补不拆")
        let before = w.built
        expectEqual(move(250_000, trims: false).drop, [], "长内容: 位移动画没走完之前不拆")
        expectEqual(covers(250_000, margin: 1) && Set(before).isSubset(of: w.built), true, "长内容: 跳到远处时新旧两处都在")
        expectEqual(Set(move(250_000).drop), Set(before), "长内容: 动画走完,旧的那一处全拆")
        _ = move(20_000, also: 250_000, pinned: [5990])
        expectEqual(covers(20_000, margin: 1) && covers(250_000, margin: 1) && w.built.contains(5990), true,
                    "长内容: 换句那一笔新旧位置和正在唱的行都建着")
        _ = move(20_000, pinned: [5990])
        expectEqual(w.built.contains(5990), true, "长内容: 滚开多远,正在唱的那一行都不拆")
        _ = move(20_000, pinned: [-1, n + 3])
        expectEqual(w.built.allSatisfy { (0..<n).contains($0) } && w.built == w.built.sorted(), true, "长内容: 行号不越界、保持升序")
        var most = 0
        for step in stride(from: CGFloat(0), through: 300_000, by: 700) {
            _ = move(step)
            most = max(most, w.built.count)
            if !covers(step, margin: 0) { expectEqual(true, false, "长内容: 滚到 \(step) 留白"); break }
        }
        expectEqual(most < 60, true, "长内容: 从头滚到尾,同时建着的行数不涨(最多 \(most))")
        _ = move(-500)
        expectEqual(w.built.first, 0, "长内容: 滚过头(回弹)照样建着第一行")
        expectEqual(w.update(areas: [.init(tops: [1, 2], scroll: 0)], heights: [1, 2], viewport: viewport, pinned: [], trims: true).isEmpty, true,
                    "长内容: 行高对不上这张表时不动")
        expectEqual([99, 100, 139, 140, 150, 299_990].map { LyricsLayerRowWindow.row(at: $0, tops: tops, heights: heights) }, [nil, 0, 0, nil, 1, nil],
                    "长内容: 按位置找行,落在行间空当里是 nil")
        expectEqual(LyricsLayerRowWindow.row(at: 5, tops: [], heights: []), nil, "长内容: 空表找不到行")
    }

    // MARK: - 歌词管理 / 搜索候选预览的长内容(LyricsPreviewRowStack)
    do {
        let n = 6000, viewport: CGFloat = 400
        var stack = LyricsPreviewRowStack(estimates: Array(repeating: 40, count: n), spacing: 10, top: 24, bottom: 60)
        expectEqual([stack.tops[0], stack.tops[1], stack.contentHeight], [24, 74, 24 + 6000 * 50 - 10 + 60], "预览长内容: 按估高排好位置")
        expectEqual(stack.built, [], "预览长内容: 装上时一行都不建")
        expectEqual(stack.show(scrolls: [0], viewport: viewport, trims: true), true, "预览长内容: 打开时建最前面几行")
        expectEqual(stack.built.first == 0 && stack.built.count < 40, true, "预览长内容: 6000 行不会一次建满(建了 \(stack.built.count))")
        expectEqual(stack.show(scrolls: [0], viewport: viewport, trims: true), false, "预览长内容: 没滚动不重复建")

        // 门槛由用它的一方判(Intel 从 80 行起),给了它就只建视口附近的,行数不到 300 也一样。
        for rows in [80, 120, 299] {
            var short = LyricsPreviewRowStack(estimates: Array(repeating: 40, count: rows), spacing: 10, top: 24, bottom: 60)
            _ = short.show(scrolls: [0], viewport: viewport, trims: true)
            expectEqual(short.built.first == 0 && short.built.count < 30, true, "预览长内容: \(rows) 行也只建视口附近的(建了 \(short.built.count))")
        }
        expectEqual([LyricsLayerRowWindow.previewPartialRows(isIntel: true), LyricsLayerRowWindow.previewPartialRows(isIntel: false)], [80, 300],
                    "预览长内容: Intel 从 80 行起只建一部分,Apple 芯片仍是 300 行")

        // 视口顶上那一行上面的行换上真高,那一行在屏上的位置不变。
        let scroll: CGFloat = 100_013
        _ = stack.show(scrolls: [scroll], viewport: viewport, trims: true)
        expectEqual(stack.isMeasured(from: scroll, viewport: viewport), false, "预览长内容: 刚建出来的行还没量")
        let anchor = stack.anchor(at: scroll)!
        let before = stack.contentHeight
        expectEqual(stack.measure(stack.built.map { ($0, 55) }), true, "预览长内容: 真高跟估高不一样要报")
        let above = stack.built.filter { $0 < anchor.row }.count
        expectEqual(above > 0, true, "预览长内容: 视口上方也多建了几行")
        expectEqual(stack.y(of: anchor), scroll + CGFloat(above) * 15, "预览长内容: 上面的行长高多少,滚动位置跟着挪多少")
        expectEqual(stack.contentHeight, before + CGFloat(stack.built.count) * 15, "预览长内容: 总高只加量过的那几行的差")
        expectEqual(stack.isMeasured(from: scroll, viewport: viewport), true, "预览长内容: 看得见的都量过了")
        expectEqual(stack.measure(stack.built.map { ($0, 55) }), false, "预览长内容: 再量一遍没变化")

        let target = stack.scroll(centering: 5000, viewport: viewport)!
        expectEqual(stack.tops[5000] + 20 - 200, target, "预览长内容: 当前句摆到正中")
        _ = stack.show(scrolls: [scroll, target], viewport: viewport, trims: true)
        expectEqual(stack.built.contains(5000) && stack.built.contains(anchor.row) && stack.built.count < 80, true,
                    "预览长内容: 跳到远处时两头都建着,中间不建")
        expectEqual(stack.scroll(centering: n, viewport: viewport), nil, "预览长内容: 没有的行不滚")

        stack.replaceEstimates(Array(repeating: 80, count: n))
        expectEqual(stack.isMeasured(from: stack.y(of: anchor)!, viewport: viewport), false, "预览长内容: 换宽度后量过的行也重新量")
        expectEqual(stack.built.contains(5000), true, "预览长内容: 换宽度时建着的行照旧建着")
        _ = stack.show(scrolls: [stack.scroll(centering: 5000, viewport: viewport)!], viewport: viewport, trims: true)
        expectEqual(stack.built.contains(5000) && !stack.built.contains(anchor.row) && stack.built.count < 40, true, "预览长内容: 滚远了的拆掉")
        expectEqual(LyricsPreviewRowStack(estimates: [], spacing: 10, top: 24, bottom: 60).anchor(at: 0), nil, "预览长内容: 空表没有锚点")
    }

    // 估高:拉丁字母宽 10、空格 5、汉字 20,行高 20(汉字 24)。
    do {
        var asked = 0
        var wrap = LyricsWrapEstimate { scalar in
            asked += 1
            return .init(advance: scalar == " " ? 5 : scalar.value < 128 ? 10 : 20, lineHeight: scalar.value < 128 ? 20 : 24)
        }
        expectEqual(wrap.width("ab c"), 35, "估高: 单行宽")
        expectEqual([wrap.height("", width: 100), wrap.height("abc", width: 100)], [20, 20], "估高: 空行和一行都是一行高")
        expectEqual(wrap.height("aaaa bbbb cccc", width: 90), 40, "估高: 按词折行")
        expectEqual(wrap.height("aaaa bbbb", width: 85), 20, "估高: 刚好放得下不折")
        expectEqual(wrap.height("aaaaaaaaaaaa", width: 50), 60, "估高: 一个词比栏还宽时从中间断开")
        expectEqual(wrap.height("今天天气很好", width: 60), 48, "估高: 汉字处处能折,按它那种字体的行高")
        expectEqual(wrap.height("aa\nbb", width: 100), 40, "估高: 换行符另起一行")
        let known = asked
        _ = wrap.height("aaaa bbbb 今天", width: 90)
        expectEqual(asked, known, "估高: 量过的字符不再量")
    }

    // MARK: - 图层版歌词列表的几条硬约束(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let row = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let text = source("lyrimuse/UI/LyricsLayerListText.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(list.isEmpty || row.isEmpty || text.isEmpty || window.isEmpty, false, "图层列表(契约): 读到源码")
        expectEqual(sourceBytes(text, contain: "ctx.scaleBy(x: 1, y: -1)\n            ctx.textMatrix = .identity")
                        && !sourceBytes(text, contain: "textMatrix = CGAffineTransform(scaleX: 1, y: -1)"), true,
                    "图层列表(契约): 剪影翻回 y 向上再画,不只翻文字矩阵(不然元音符号等字形的竖直偏移跟着翻反)")
        expectEqual(sourceBytes(text, contain: "return Metrics(width: width, ascent: ascent, height: height, pad: max(pad, (overflow + 1).rounded(.up)))")
                        && sourceBytes(row, contain: "let pad = plan.pad"), true,
                    "图层列表(契约): 剪影留白按墨迹出框量放大,元素按自己的留白摆遮罩")
        expectEqual(sourceBytes(row, contain: "let colored = LyricsLayerListText.hasColorGlyphs(word.text, font: font, translation: false)")
                        && sourceBytes(row, contain: "c.contents = colorImage"), true,
                    "图层列表(契约): 逐字词里的彩色字形单独画成 RGBA、不进透明度遮罩")
        expectEqual(sourceBytes(list, contain: """
                override func viewDidChangeBackingProperties() {
                    super.viewDidChangeBackingProperties()
                    guard let scale = window?.backingScaleFactor,
                          scale != (building?.key.style.scale ?? builtKey?.style.scale) else { return }
                    discardBuilds()
            """), true, "图层列表(契约): 倍率回调先比倍率,真变了才整张重建(04 章决策 53)")
        let applyBody = sourceBody("func apply(_ next: LyricsLayerList.Spec, force: Bool = false)", in: list)
        expectEqual([sourceHas(applyBody, "if key == builtKey {"),
                     sourceHas(applyBody, "building?.ticket.cancel()\n building = nil\n } else if building?.key != key {")], [true, true],
                    "图层列表(契约): 换回眼下这张表的输入时,后台还在画的那张作废")
        expectEqual(sourceHas(applyBody, "let returning = !rowsCurrent && builtKey?.lines == next.lines let previous = returning ? rowSpec : spec let force = force || (returning && rowSpec == nil) spec = next"), true,
                    "图层列表(契约): 换走又换回来时跟这张表上一次套上的那份比,中间那几拍没动过表,不拿来当上一拍(07 章决策 248)")
        expectEqual(sourceBytes(list, contain: "let visible = (spec?.showsScrollIndicator ?? false) && content > viewH + 4"), true,
                    "图层列表(契约): 指示条只在调用方要的时候画")
        expectEqual(sourceBytes(window, contain: "showsScrollIndicator: !centered"), true,
                    "图层列表(契约): 迷你「多行」不画滚动指示条")
        expectEqual(sourceHas(window, "if !centered {\n                    LyricsScrollIndicator("), true,
                    "SwiftUI 版列表(契约): 迷你「多行」不画滚动指示条")
        expectEqual(sourceBytes(row, contain: "a.beginTime = gradient.convertTime(mediaNow, from: nil) + track.beginOffset"), true,
                    "图层列表(契约): 逐字填色按播放位置绝对对齐 —— 起步留给提交那一刻的话会跟演唱错开一截")
        expectEqual(sourceBytes(row, contain: "fill.mask = mask"), true,
                    "图层列表(契约): 字形遮罩挂在填色那一层,不挂在外层 —— 挂外层会把辉光也裁成字形")
        expectEqual(sourceHas(list, "spring.beginTime = delay\n            spring.fillMode = .backwards\n            let group = CAAnimationGroup()"),
                    true, "图层列表(契约): 换句位移的错开延迟放在组动画里面,组的起步留给提交那一刻 —— 装完之后主线程再卡也不会一下跳过一截")
        expectEqual(sourceBytes(list, contain: "spring.isAdditive = true"), true,
                    "图层列表(契约): 换句位移是加法动画,连续换句几笔叠着各自走完")
        expectEqual(sourceBytes(list, contain: "guard bounds.size != laidOutSize else { return }"), true,
                    "图层列表(契约): 宿主随时会叫 layout,尺寸没变不重排、不重装动画")
        expectEqual(sourceBytes(list, contain: "with: \"gaussianBlur\""), true,
                    "图层列表(契约): 景深模糊用 Core Animation 自己的 gaussianBlur —— 换成 CIGaussianBlur,渲染服务每帧要多花一倍多,窗口掉到二十几帧")
        expectEqual(sourceBytes(list, contain: "DispatchQueue.concurrentPerform(iterations: lines.count)"), true,
                    "图层列表(契约): 建表的排版、画字在后台按行并行算 —— 放回主线程,换歌那一下要卡两三百毫秒")
        let install = sourceBody("private func install(", in: list), fill = sourceBody("private func fillRows(", in: list)
        expectEqual(sourceHas(sourceBody("private func startBuild(", in: list), "silhouettes: partial ? nil : pass)")
                        && sourceHas(install, "rows = plans.map { rowWindow.isPartial ? nil : LyricsLayerRow($0, scale: key.style.scale) }")
                        && sourceHas(fill, "for (i, plan) in zip(change.build, drawPlans(change.build, source: source)) {")
                        && list.components(separatedBy: "LyricsLayerRow($0, scale: key.style.scale)").count == 3, true,
                    "图层列表(契约): 几千行的转录不一次画满、建满 —— 后台只量高度,图层滚到附近才建(07 章决策 246)")
        expectEqual(sourceHas(sourceBody("@objc private func boundsChanged(", in: list),
                              "if let rowSpec {\n fillRows(rowSpec, areas: [.init(tops: rowY, scroll: scrollY)]"), true,
                    "图层列表(契约): 滚动时在同一拍里补建,不留白;换歌途中照旧表自己的那份状态补")
        expectEqual(sourceHas(sourceBody("static func paragraph(", in: text), "guard draws else { return Paragraph(height: height, image: nil, frame: .zero) }")
                        && sourceHas(row, "guard let silhouettes else { return ([], height, lines) }"), true,
                    "图层列表(契约): 只量高度走的是画字那同一条排版,量出来的高跟画出来的一样")
        expectEqual(sourceBytes(list, contain: "guard rowsCurrent else { return }"), true,
                    "图层列表(契约): 新歌词那张还在后台画时,不拿新下标去动旧的那张")
        let karaoke = sourceBody("private func updateKaraoke(", in: list)
        let rest = sourceBody("private func showRest(", in: list)
        expectEqual(sourceHas(karaoke, "lastRestRepaints = showRest(s, built: rowWindow.built, active: active)")
                        && sourceHas(rest, "let repaints = restLedger.repaints(rows: rows.count, built: built, active: active) {")
                        && sourceHas(rest, "for (i, pose) in repaints { rows[i]?.showRest(pose) }")
                        && list.components(separatedBy: ".showRest(").count == 2
                        && !sourceBytes(karaoke, contain: "force || sungState")
                        && sourceHas(sourceBody("private func install(", in: list), "restLedger = LyricsLayerRestLedger()"), true,
                    "图层列表(契约): 非当前行的定格按各行上一次的样子比,强制重排(拖完窗口)也不整张重套;换表时清账")
        expectEqual(sourceHas(sourceBody("func showRest(_ pose: LyricsLayerRestPose)", in: row), "LyricsLayerTiming.Pose(lift: pose.lift, scale: 1, glow: 0)")
                        && !sourceBytes(sourceBody("func showRest(_ pose: LyricsLayerRestPose)", in: row), contain: "style"), true,
                    "图层列表(契约): showRest 只读 LyricsLayerRestPose 里的东西 —— 多读一样,那一样变了列表不会重套")
        expectEqual(sourceBytes(text, contain: "vImageBoxConvolve_Planar8"), true,
                    "图层列表(契约): 辉光在 CPU 上糊 —— 走 Core Image 要排 GPU 的队,整首歌并行也快不了")
        expectEqual(sourceBytes(text, contain: "bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue"), true,
                    "图层列表(契约): 剪影、辉光、单色的整段字画成单通道遮罩 —— 画成 RGBA 一首歌的位图大四倍,App 一份、渲染服务再拷一份")
        expectEqual(sourceBytes(list, contain: "self.silhouettes.keep(generation: pass.generation)"), true,
                    "图层列表(契约): 剪影装好之后只留这一次建表用到的 —— 不清的话前几首歌的、拖窗口时每一档字号的都攒着")
        expectEqual(sourceBytes(text, contain: ".cropping(to:"), false,
                    "图层列表(契约): 整段字裁空白要拷进新图 —— 只取子图的话底下还是整张,不省内存")
        expectEqual(sourceBytes(text, contain: "@MainActor"), false,
                    "图层列表(契约): 画字、量字不绑主线程 —— 后台建表要调")
    }

    // MARK: - 按代留的缓存(图层列表的字形剪影用,GenerationCache)
    do {
        let cache = GenerationCache<String, Int>()
        var made = 0
        func get(_ key: String, _ gen: Int) -> Int {
            cache.value(for: key, generation: gen) {
                made += 1
                return made
            }
        }
        let g1 = cache.nextGeneration()
        expectEqual(get("a", g1), 1, "按代缓存: 没有就现做")
        expectEqual(get("a", g1), 1, "按代缓存: 同一个 key 再查拿到同一个值,不重做")
        expectEqual(get("b", g1), 2, "按代缓存: 别的 key 另做")
        let g2 = cache.nextGeneration()
        expectEqual(g2 > g1, true, "按代缓存: 代号递增")
        expectEqual(get("a", g2), 1, "按代缓存: 新一代查到上一代的照样复用")
        expectEqual(get("c", g2), 3, "按代缓存: 新一代新做的")
        cache.keep(generation: g2)
        expectEqual(cache.count, 2, "按代缓存: 只留这一代碰过的(a、c),上一代没再碰的 b 放掉")
        let g3 = cache.nextGeneration()
        expectEqual(get("b", g3), 4, "按代缓存: 放掉的再要就重做")
        cache.keep(generation: g2)
        expectEqual(cache.count, 3, "按代缓存: 留的是这一代和更晚碰过的")
    }

    // MARK: - 位图里有墨迹的列(BitmapInk,图层列表裁整段字左右空白用)
    do {
        func ink(_ pixels: [UInt8], width: Int, height: Int, bpp: Int, alpha: Int, rowPad: Int = 0) -> Range<Int>? {
            pixels.withUnsafeBytes {
                BitmapInk.columns(in: $0, width: width, height: height, bytesPerRow: width * bpp + rowPad,
                                  bytesPerPixel: bpp, alphaOffset: alpha)
            }
        }
        var a8 = [UInt8](repeating: 0, count: 10 * 3)
        a8[1 * 10 + 3] = 40
        a8[2 * 10 + 6] = 1
        expectEqual(ink(a8, width: 10, height: 3, bpp: 1, alpha: 0), 3..<7, "墨迹列: 单通道取各行并起来的头尾")
        expectEqual(ink([UInt8](repeating: 0, count: 30), width: 10, height: 3, bpp: 1, alpha: 0), nil, "墨迹列: 全透明没有")
        var rgba = [UInt8](repeating: 0, count: 4 * 5 * 2)
        rgba[(1 * 5 + 2) * 4 + 0] = 255
        expectEqual(ink(rgba, width: 5, height: 2, bpp: 4, alpha: 3), nil, "墨迹列: RGBA 只看透明度,颜色通道有值不算")
        rgba[(1 * 5 + 2) * 4 + 3] = 9
        rgba[(0 * 5 + 4) * 4 + 3] = 9
        expectEqual(ink(rgba, width: 5, height: 2, bpp: 4, alpha: 3), 2..<5, "墨迹列: RGBA 按透明度那一字节")
        var padded = [UInt8](repeating: 0, count: (4 + 2) * 2)
        padded[4] = 7
        expectEqual(ink(padded, width: 4, height: 2, bpp: 1, alpha: 0, rowPad: 2), nil, "墨迹列: 行尾补齐的字节不算")
        padded[6 + 1] = 7
        expectEqual(ink(padded, width: 4, height: 2, bpp: 1, alpha: 0, rowPad: 2), 1..<2, "墨迹列: 第二行按行跨度找")
        expectEqual(ink([1, 2], width: 4, height: 2, bpp: 1, alpha: 0), nil, "墨迹列: 字节数不够整张的不读")
    }

    // MARK: - 过渡的时间轴扣掉主线程卡住的那段(FrameStall,07 章决策 108)
    do {
        let f60 = 1.0 / 60, f120 = 1.0 / 120
        expectEqual(FrameStall.missedSeconds(gap: f60, frame: f60), 0, "卡顿: 正常一帧不算")
        expectEqual(FrameStall.missedSeconds(gap: 2 * f60, frame: f60), 0, "卡顿: 偶尔掉一帧不算")
        expectEqual(FrameStall.missedSeconds(gap: 2 * f120, frame: f120), 0,
                    "卡顿: 120Hz 屏降到 60Hz 跑不算 —— 算的话每一帧都是卡顿,过渡慢一半")
        expectEqual(FrameStall.missedSeconds(gap: 0.028, frame: f120), 0, "卡顿: 不到 30ms 的空档不算")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.072, frame: f60) - (0.072 - f60)) < 1e-12, true,
                    "卡顿: 卡了几帧,多出一帧的那段都扣掉")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.05, frame: f60) - (0.05 - f60)) < 1e-12, true,
                    "卡顿: 60Hz 屏上卡三帧(50ms)就算 —— 起步那一顿常常就这么长")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.04, frame: f120) - (0.04 - f120)) < 1e-12, true,
                    "卡顿: 120Hz 屏上 40ms 的空档算")
        expectEqual(FrameStall.missedSeconds(gap: 0.3, frame: f60), 0,
                    "卡顿: 长过 0.25 秒的空档不扣(窗口被盖住、系统睡眠),过渡照真实时间走")
        expectEqual(FrameStall.missedSeconds(gap: 0.072, frame: 0), 0, "卡顿: 帧长读不到时不扣")
    }

    // MARK: - 过渡走过渡时刻、逐字填色走墙钟(源码契约,07 章决策 108)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        let frame = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/FrameTimeline.swift"),
                                 encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty || frame.isEmpty, false, "过渡时刻(契约): 读到源码")
        expectEqual(sourceBytes(frame, contain: "stalledSeconds += FrameStall.missedSeconds(gap: target - last, frame: target - link.timestamp)"), true,
                    "过渡时刻(契约): 每帧把漏掉的那段记进累计卡顿")
        expectEqual(sourceBytes(frame, contain: "if idle { lastFrame = nil } else if lastFrame == nil { lastFrame = CACurrentMediaTime() }"), true,
                    "过渡时刻(契约): 停着的时钟恢复时从恢复那一刻算 —— 恢复它的那次更新卡住了也要算")
        expectEqual(sourceBytes(frame, contain: "content(timebase == .transition ? clock.transitionDate(ticket.date) : ticket.date)"), true,
                    "过渡时刻(契约): 过渡拿到的是扣掉卡顿的时刻")
        expectEqual(sourceBytes(window, contain: "lineStagger.begin(clock: frameClock,"), true,
                    "过渡时刻(契约): 换句错开的起点跟各行逐帧取值同一个时钟")
        expectEqual(sourceHas(window, ".onChange(of: inputs) { old, new in\n            let now = clock.transitionNow()"), true,
                    "过渡时刻(契约): 景深的起点按过渡时刻记")
        expectEqual(sourceHas(window, ".onChange(of: f) { old, new in\n                        let now = clock.transitionNow()"), true,
                    "过渡时刻(契约): 指示条的起点按过渡时刻记")
        expectEqual(sourceHas(window, "FrameTimeline(minimumInterval: WordKaraokeGradient.windowRefreshInterval,\n                      paused: !isPlaying || !isLive)"), true,
                    "过渡时刻(契约): 逐字填色细时钟照旧走墙钟 —— 扣掉卡顿就跟演唱错开")
        expectEqual(sourceHas(window, "FrameTimeline(minimumInterval: Self.coarseInterval,\n                      paused: !isActive || !isPlaying || fillSettled)"), true,
                    "过渡时刻(契约): 逐字填色粗时钟照旧走墙钟")
    }

    // MARK: - 换句错开只带视口附近的行(LyricsLineStagger.reachRows,07 章决策 109)
    do {
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 48), 12,
                    "错开范围: 800pt 高、48pt 字 → 视口放得下 8 行,再加 4 行")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 0, fontSize: 48), Int.max, "错开范围: 还没量出尺寸时全都带上")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 0), Int.max, "错开范围: 字号读不到时全都带上")
        // 跳 3 行、用户滚开四分之一视口的最坏情况下,原来看着的行(锚点上面约 37%、下面约 63%)都还在范围里
        for (h, f) in [(800.0, 48.0), (1200.0, 30.0), (500.0, 60.0), (900.0, 16.0)] {
            let v = h / (LyricsLineStagger.minimumRowPitchEm * f)
            let worst = Double(LyricsLineStagger.maxStaggerJumpRows) + v * (0.63 + LyricsLineStagger.maxStaggerDriftFraction)
            expectEqual(worst <= Double(LyricsLineStagger.reachRows(viewportHeight: h, fontSize: f)), true,
                        "错开范围: \(Int(h))pt 高、\(Int(f))pt 字时原来看着的行都还在范围里")
        }
    }

    // MARK: - 换句错开只带视口附近的行(源码契约,07 章决策 109)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "错开范围(契约): 读到源码")
        expectEqual(sourceBytes(window, contain: ".modifier(LineStagger(model: staggers ? stagger : .inert, fontSize: fontSize,"), true,
                    "错开范围(契约): 离得远的行挂从不开始的那一份")
        expectEqual(sourceBytes(window, contain: "&& a.staggers == b.staggers"), true,
                    "错开范围(契约): 参不参与进行的 ==,换句时只有跨过边界的行重算")
        expectEqual(sourceBytes(window, contain: "staggers: staggerAnchor.map { abs(index - $0) <= staggerReach } ?? true"), true,
                    "错开范围(契约): 按离滚动锚几行算")
        expectEqual(sourceBytes(window, contain: "jumpRows <= LyricsLineStagger.maxStaggerJumpRows,"), true,
                    "错开范围(契约): 一次跳得远时整页带动画滚 —— 离得远的行不会被垫回原处")
        expectEqual(sourceBytes(window, contain: "if let landed = landedScroll, abs(before - landed) > maxDrift {"), true,
                    "错开范围(契约): 用户自己滚开了整页带动画滚回来")
        expectEqual(sourceBytes(window, contain: "if left > 0.001 { self.clearWhenSettled(after: left) } else { self.clear() }"), true,
                    "错开范围(契约): 走完收掉时不清落定的滚动量 —— 清了的话下一次换句永远没有参照")
    }

    // MARK: - 歌词窗口间奏三点按时间点亮(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let dots = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsGapDots.swift"),
                                encoding: .utf8)) ?? ""
        expectEqual(dots.isEmpty, false, "窗口三点(契约): 读到源码")
        expectEqual(sourceHas(dots, "case .window:\n            return GapDotsCurve.windowOpacity(dot: dot,"), true,
                    "窗口三点(契约): 定格时按此刻的进度画亮度,不是恒满 —— 一开始就三颗实心看不出间奏走到哪")
        expectEqual(sourceBytes(dots, contain: "installFade(on: dot, frames: GapDotsCurve.windowOpacityKeyframes(dot: i,"), true,
                    "窗口三点(契约): 装动画时把点亮交给 Core Animation")
        expectEqual(sourceBytes(dots, contain: "let scales: [Double] = c.reduceMotion ? [] :"), true,
                    "窗口三点(契约): 减弱动态效果只停大小,点亮照走")
        let layerList = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsLayerList.swift"),
                                     encoding: .utf8)) ?? ""
        let windowView = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                      encoding: .utf8)) ?? ""
        expectEqual(sourceHas(layerList, "style: .window,\n              anchor: s.style.listSide)"), true,
                    "窗口三点(契约): 图层版按这排点靠的那一侧张开 —— 靠左时涨满不越过正文左缘")
        expectEqual(sourceHas(windowView, "style: .window,\n                anchor: listSide(centered: centered)"), true,
                    "窗口三点(契约): SwiftUI 版同上")
        let notch = notchCardSource { (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/" + $0), encoding: .utf8)) ?? "" }
        expectEqual(dots.components(separatedBy: "reduceMotion: reduceMotion, timingEpoch: timingEpoch, shadow: shadow,").count - 1, 2,
                    "三点(契约): 时间基准指纹一路传进配置 —— 暂停时拖进度,别的入参都没变,不进配置就不重排")
        expectEqual(sourceHas(layerList, "timingEpoch: s.timingEpoch,\n              shadow: nil, style: .window,"), true,
                    "窗口三点(契约): 图层版接时间基准指纹")
        expectEqual(windowView.components(separatedBy: "timingEpoch: lyricsTimingEpoch").count - 1, 3,
                    "窗口三点(契约): SwiftUI 版完整、迷你两处三点和图层版列表都接同一份时间基准指纹")
        expectEqual(sourceBytes(notch, contain: "timingEpoch: LyricsTimingEpoch.of(anchor: playback.anchor, pausedPositionMs: playback.pausedPositionMs,"), true,
                    "三点(契约): 灵动岛接时间基准指纹")
    }

    // MARK: - 歌词窗口看不见时不做隐式动画(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "看不见停动画(契约): 读到源码")
        expectEqual(sourceHas(window, "        }\n        // 窗口看不见时整窗不做隐式动画"), true,
                    "看不见停动画(契约): 闸挂在根部那个 Group 上,迷你 / 完整两套布局和各处浮层胶囊都在它下面")
        expectEqual(sourceHas(window, ".transaction { transaction in\n            guard !windowController.isSurfaceVisible else { return }\n            transaction.disablesAnimations = true\n            transaction.animation = nil\n        }"),
                    true, "看不见停动画(契约): 看不见时关掉隐式动画 —— SwiftUI 不替被盖住的窗口停动画,换句的景深每帧照跑")
        let idle = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/IdleStandbyView.swift"), encoding: .utf8)) ?? ""
        expectEqual(window.contains("surfaceVisible: windowController.isSurfaceVisible)")
                    && idle.contains("onOpenAlbum: onOpenAlbum, surfaceVisible: surfaceVisible)")
                    && idle.contains("LayerBreathing(animating: !reduceMotion && surfaceVisible)"), true,
                    "看不见停动画(契约): 停播宽版欢迎态那颗呼吸的音符也跟窗口可见性走")
    }

    // MARK: - 系统判为看不见时算盖住(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let monitor = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/WindowCoverageMonitor.swift"),
                                   encoding: .utf8)) ?? ""
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(monitor.isEmpty, false, "覆盖(契约): 读到源码")
        expectEqual(sourceHas(monitor, "static let activeInterval: TimeInterval = 2")
                        && sourceHas(monitor, "static let idleInterval: TimeInterval = 10")
                        && sourceHas(sourceBody("func setActive(_ active: Bool)", in: monitor), "interval = wanted")
                        && sourceHas(sourceBody("func setActive(_ active: Bool)", in: monitor), "startTimer()\n if active { tick() }"), true,
                    "覆盖(契约): 不在播放时补查降到 10s(一次重算是一趟 WindowServer 往返),报回播放当场补查一次")
        expectEqual(sourceHas(window, "coverageActivityObserver = PlaybackCoordinator.shared.$isPlayingNow\n .removeDuplicates()\n .sink { [weak self] playing in self?.coverageMonitor?.setActive(playing) }"), true,
                    "覆盖(契约): 歌词窗口把播放状态报给遮挡补查")
        expectEqual(sourceBytes(monitor, contain: "guard window.isVisible, !window.isMiniaturized, WindowSurfaceState.occlusionVisible(window) else { return true }"), true,
                    "覆盖(契约): 没上屏 / 最小化 / 被遮住 / 屏幕锁着直接算盖住 —— 窗口一上屏就被整扇盖住时系统不发遮挡通知,宿主的初值停在「可见」")
    }

    // MARK: - 锁屏 / 解锁后照常走表:宿主按当下重读遮挡状态,不只信通知(源码契约,11 章决策 188)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let monitor = source("lyrimuse/UI/WindowCoverageMonitor.swift")
        let surface = source("lyrimuse/UI/PreviewHostVisibility.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let clock = source("lyrimuse/UI/FrameTimeline.swift")
        expectEqual([monitor, surface, window, clock].contains(where: \.isEmpty), false, "解锁后走表(契约): 读到源码")
        let apply = sourceBody("private func apply(_ covered: Bool)", in: monitor)
        expectEqual(sourceHas(apply, "isCovered = covered\nonUpdate(covered)") && !sourceHas(apply, "covered != isCovered"), true,
                    "解锁后走表(契约): 遮挡检测每次重算都回调,不只在结果变了时 —— 宿主靠这一下按当下重读遮挡状态")
        expectEqual(sourceHas(monitor, "visibleObservation = window.observe(\\.isVisible, options: [.new])")
                    && sourceHas(monitor, "screenObserver = WindowSurfaceState.screenChanges.sink"), true,
                    "解锁后走表(契约): 窗口上屏 / 收起、屏幕锁上 / 解锁时遮挡检测立刻重算并接上计时器,不等遮挡变化通知")
        let occlusion = sourceBody("static func occlusionVisible(_ window: NSWindow) -> Bool", in: monitor)
        expectEqual(sourceHas(occlusion, "guard !screenHidden(window) else { return false }")
                    && sourceHas(sourceBody("static func screenHidden(_ window: NSWindow) -> Bool", in: monitor), "ScreenVisibility.shared.isHidden"), true,
                    "解锁后走表(契约): 屏幕锁着、熄屏、切到别的用户时窗口一律算看不见")
        let reread = "if let window, window.isVisible { occlusionVisible = WindowSurfaceState.occlusionVisible(window) }"
        expectEqual(sourceHas(sourceBody("private func refresh()", in: surface), reread)
                    && sourceHas(sourceBody("private func refreshSurfaceVisible()", in: window), reread), true,
                    "解锁后走表(契约): 设置 / 歌词管理 / 搜索歌词窗口和歌词窗口每次重算都按当下重读遮挡状态")
        expectEqual(sourceHas(sourceBody("private func reportVisibility()", in: clock), "WindowSurfaceState.occlusionVisible"), true,
                    "解锁后走表(契约): 预览的逐帧时钟同一个判据")
        expectEqual([surface, window, clock].filter { sourceBytes($0, contain: "occlusionState.contains(.visible)") }.count, 0,
                    "解锁后走表(契约): 这几处宿主不直接读 occlusionState,经 WindowSurfaceState")
    }

    // MARK: - 左栏跑马灯走图层、看不见时不滚(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        let marquee = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LayerMarquee.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty || marquee.isEmpty, false, "图层跑马灯(契约): 读到源码")
        expectEqual(sourceHas(window, "LayerMarquee(id: displayTitle,\n                         edgeFadeWidth: Self.trackInfoTrailingFade,\n                         leadingFadeWidth: Self.trackInfoLeadingFade,\n                         isActive: windowController.isSurfaceVisible,\n                         pausesOnHover: songNotes) {"),
                    true, "图层跑马灯(契约): 歌名走图层、按窗口可见性停(有歌曲简介、歌名能点时悬停停住) —— SwiftUI 跑马灯在这扇窗里每帧要完整渲染两次")
        expectEqual(sourceHas(window, "LayerMarquee(id: displayArtistAlbum,\n                         edgeFadeWidth: Self.trackInfoTrailingFade,\n                         leadingFadeWidth: Self.trackInfoLeadingFade,\n                         isActive: windowController.isSurfaceVisible,\n                         pausesOnHover: true) {"),
                    true, "图层跑马灯(契约): 副标题走图层、悬停时停住 —— 里面的歌手 / 专辑链接要落在看到的位置上")
        expectEqual(sourceBytes(marquee, contain: "animation.repeatCount = .infinity"), true,
                    "图层跑马灯(契约): 关键帧重复播放,装好之后主线程不再参与")
        expectEqual(sourceBytes(marquee, contain: "MenuBarAnimation.capped(animation, fps: MenuBarAnimation.scrollFPS)"), true,
                    "图层跑马灯(契约): 文字横移声明 60Hz,不交给系统降档")
        expectEqual(sourceBytes(marquee, contain: "animating: isActive && !reduceMotion"), true,
                    "图层跑马灯(契约): 看不见或减弱动态效果时不滚")
        expectEqual(sourceBytes(marquee, contain: "scroller.layer?.add(move, forKey: Self.scrollKey)"), true,
                    "图层跑马灯(契约): 滚动动画挂在内层视图的图层上 —— 跟渐隐遮罩挂同一个图层时 sublayerTransform 连遮罩一起挪,文字滑出左边界")
        expectEqual(sourceBytes(marquee, contain: "        layer?.mask = fadeMask\n"), true,
                    "图层跑马灯(契约): 渐隐遮罩挂在外层本视图的图层上")
        expectEqual(sourceBytes(window, contain: "trackInfoOverhang"), false,
                    "图层跑马灯(契约): 可见区左缘跟封面、进度条齐,不往左伸")
        expectEqual(sourceBytes(marquee, contain: "cycle.fadeKeyframes(leading: leadingFadeWidth, trailing: restingFade)"), true,
                    "图层跑马灯(契约): 两端渐隐按周期关键帧走,左端随滚动长出来")
        expectEqual(sourceBytes(marquee, contain: "cycle.leadingFade(forOffset: offset, full: leadingFadeWidth)"), true,
                    "图层跑马灯(契约): 悬停停住时左端渐隐按停住的偏移算")
        expectEqual(sourceHas(marquee, "if abs(bounds.width - laidOutWidth) > 0.5 {\n refit()")
                    && sourceHas(marquee, "install(next, from: old.carry(phase, to: next))"), true,
                    "图层跑马灯(契约): 宽度变了从此刻的位置换到新周期接着播,不从头来(05 章决策 99)")
        expectEqual(sourceHas(marquee, "let measured = measuredContentSize"), true,
                    "图层跑马灯(契约): 每次更新都量内容尺寸,同一个 id 下内容变宽变窄也跟上")
        // 量内容读宿主的固有尺寸:fittingSize 每读一次都让宿主跑一遍更新约束,update 又在外层 SwiftUI 更新的半路上(15 章决策 109)。
        expectEqual(sourceHas(sourceBody("private var measuredContentSize: CGSize", in: marquee), "let size = hosting.intrinsicContentSize")
                    && !marquee.contains("hosting.fittingSize"), true,
                    "图层跑马灯(契约): 量内容尺寸读 intrinsicContentSize,不读 fittingSize")
        expectEqual(sourceHas(marquee, "move.beginTime = (scroller.layer?.convertTime(now, from: nil) ?? now) - played")
                    && sourceHas(marquee, "animation.isRemovedOnCompletion = false"), true,
                    "图层跑马灯(契约): 只滚一遍时往前拨 beginTime、停在末帧,不用 timeOffset(会从头补上跳过的那段)")
        // 停 / 接着滚由 Core 的 MarqueeHold 定:暂停和悬停任一还在就停着,两样都没了才接着滚。
        do {
            let playing = MarqueeHold()
            let paused = MarqueeHold(paused: true)
            let hoverOn = MarqueeHold(pausesOnHover: true)
            let hovered = MarqueeHold(pausesOnHover: true, hovering: true)
            let hoveredPaused = MarqueeHold(paused: true, pausesOnHover: true, hovering: true)
            let pausedHoverOn = MarqueeHold(paused: true, pausesOnHover: true)
            expectEqual([paused.change(from: playing), playing.change(from: paused)], [.freeze, .resume],
                        "跑马灯停住: 暂停原地停住,恢复播放接着滚")
            expectEqual([hoveredPaused.change(from: hovered), pausedHoverOn.change(from: hoveredPaused),
                         hovered.change(from: hoveredPaused)], [MarqueeHold.Change.none, .none, .none],
                        "跑马灯停住: 悬停中暂停、暂停中移开光标、悬停中恢复播放都接着停着")
            expectEqual([hoverOn.change(from: pausedHoverOn), hovered.change(from: hoverOn), hoverOn.change(from: hovered)],
                        [.resume, .freeze, .resume], "跑马灯停住: 光标不在上面时恢复播放接着滚;悬停暂停照旧")
            expectEqual(MarqueeHold(hovering: true).change(from: playing), MarqueeHold.Change.none,
                        "跑马灯停住: 没开悬停暂停时光标压上去不停")
            expectEqual(paused.change(from: paused), MarqueeHold.Change.none, "跑马灯停住: 状态没翻不动")
        }
        expectEqual(sourceHas(marquee, "private func freeze() {\n guard frozenOffset == nil, let cycle,")
                    && sourceHas(marquee, "guard let offset = frozenOffset, !hold.holds else { return }")
                    && sourceHas(sourceBody("private func restart()", in: marquee), "if hold.holds {\n frozenOffset = 0\n return\n }")
                    && sourceHas(marquee, "hold.paused = paused"), true,
                    "图层跑马灯(契约): 暂停 / 停播走 MarqueeHold 原地停住、恢复时从停住的地方接着滚;停着时重来也不装动画")
        expectEqual(sourceHas(marquee, "if resized {\n refit()\n } else if anchorChanged, cycle == nil {\n settle()\n }\n // 尺寸先排好再停 / 接着滚")
                    && sourceHas(marquee, "apply(hold.change(from: oldHold))"), true,
                    "图层跑马灯(契约): 恢复播放和内容变长同时到时先按新尺寸排周期再接着滚;停靠方式变了照样重摆")
        expectEqual(sourceHas(window, ".environment(\\.marqueePaused, !playback.isPlayingNow)"), true,
                    "图层跑马灯(契约): 歌词窗口暂停 / 停播时窗里所有跑马灯原地冻住")
    }

    // MARK: - 迷你两行选取
    do {
        expectEqual(MiniLyricsSelection.currentIndex(currentLineIndex: 3, lineCount: 10), 3, "迷你两行: 当前行")
        expectEqual(MiniLyricsSelection.nextIndex(currentLineIndex: 3, lineCount: 10), 4, "迷你两行: 下一行")
        expectEqual(MiniLyricsSelection.currentIndex(currentLineIndex: nil, lineCount: 10), nil, "迷你两行: 还没唱到第一句没有当前行")
        expectEqual(MiniLyricsSelection.nextIndex(currentLineIndex: nil, lineCount: 10), 0, "迷你两行: 还没唱到第一句时把第一句当预告")
        expectEqual(MiniLyricsSelection.nextIndex(currentLineIndex: 9, lineCount: 10), nil, "迷你两行: 最后一句没有下一行")
        expectEqual(MiniLyricsSelection.currentIndex(currentLineIndex: 12, lineCount: 10), nil, "迷你两行: 越界下标(换歌瞬间)不取")
        expectEqual(MiniLyricsSelection.nextIndex(currentLineIndex: nil, lineCount: 0), nil, "迷你两行: 没有歌词时两行都空")
        // 罗马音 / 译文:当前句挂;前奏 / 间奏里只剩下一句时它也挂,有当前句时下一句不挂。
        expectEqual(MiniLyricsSelection.showsSubLines(isCurrentRow: true, hasCurrentLine: true), true, "迷你副行: 当前句挂译文")
        expectEqual(MiniLyricsSelection.showsSubLines(isCurrentRow: false, hasCurrentLine: true), false, "迷你副行: 有当前句时下一句只是预告")
        expectEqual(MiniLyricsSelection.showsSubLines(isCurrentRow: false, hasCurrentLine: false), true,
                    "迷你副行: 前奏 / 间奏里下一句是唯一的一句,同悬浮歌词带上译文")
        let reelRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reelSource = (try? String(contentsOf: reelRoot.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                      encoding: .utf8)) ?? ""
        expectEqual(reelSource.contains("MiniLyricsSelection.showsSubLines(isCurrentRow: row.role == .current,"), true,
                    "迷你副行契约: reel 走 Core 的 showsSubLines")
        expectEqual(reelSource.contains("if row.role == .current, showTranslation,"), false,
                    "迷你副行契约: 不再只认当前句")
    }

    // MARK: - 迷你歌词布局:单行 / 双行 / 多行
    do {
        expectEqual(LyricsWindowMiniLyricsLayout.allCases, [.oneLine, .twoLines, .list], "迷你布局: 分段顺序 单行 → 双行 → 多行")
        expectEqual(LyricsWindowMiniLyricsLayout.twoLines.rawValue, "compact", "迷你布局: 双行的存盘值固定是 compact")
        expectEqual(LyricsWindowMiniLyricsLayout(rawValue: "compact"), .twoLines, "迷你布局: 已存的 compact 读出来是双行")
        expectEqual(LyricsWindowMiniLyricsLayout(rawValue: "list"), .list, "迷你布局: 已存的 list 读出来还是多行")
        expectEqual(MiniLyricsSelection.showsNextLine(layout: .oneLine), false, "迷你单行: 不画下一句那一行(那一格空着时由接下来那一句占住)")
        expectEqual(MiniLyricsSelection.showsNextLine(layout: .twoLines), true, "迷你双行: 下一句恒画")
        expectEqual(MiniLyricsSelection.showsNextLine(layout: .list), true, "迷你多行退回两行那套时照两行画")
        // 当前那一格(07 章决策 126,单行 / 双行同一份):空着的那几刻由接下来那一句以开唱前的样子占住,到点只开始唱。
        // 间奏点:前奏(-1)和第 3 句之后各一个。
        func slot(_ current: Int?, scroll: Int?, inGap: Bool = false, markers: [Int] = [-1, 3]) -> MiniLyricsSelection.Slot? {
            MiniLyricsSelection.slot(currentLineIndex: current, scrollLineIndex: scroll, lineCount: 10, inGap: inGap,
                   gapMarkerIndices: markers)
        }
        expectEqual(slot(nil, scroll: nil, inGap: true), nil, "迷你当前那一格: 前奏三颗点亮着时是点")
        expectEqual(slot(nil, scroll: 0), MiniLyricsSelection.Slot(index: 0, upcoming: true),
                    "迷你当前那一格: 前奏点熄灭后到开唱,第一句以开唱前的样子占住")
        expectEqual(slot(nil, scroll: nil, markers: [3]), MiniLyricsSelection.Slot(index: 0, upcoming: true),
                    "迷你当前那一格: 短到不配三颗点的前奏,也是第一句占住")
        expectEqual(slot(0, scroll: 0), MiniLyricsSelection.Slot(index: 0, upcoming: false), "迷你当前那一格: 开唱后是当前句(同一句,只是开始唱)")
        expectEqual(slot(3, scroll: 3), MiniLyricsSelection.Slot(index: 3, upcoming: false), "迷你当前那一格: 间奏点亮起之前还是当前句")
        expectEqual(slot(3, scroll: 3, inGap: true), nil, "迷你当前那一格: 间奏三颗点亮着时是点")
        expectEqual(slot(3, scroll: 4), MiniLyricsSelection.Slot(index: 4, upcoming: true),
                    "迷你当前那一格: 间奏点熄灭后到下一句开唱,下一句占住,不再把唱完的上一句亮一次")
        expectEqual(slot(5, scroll: 6), MiniLyricsSelection.Slot(index: 5, upcoming: false),
                    "迷你当前那一格: 没有间奏点的短间隙,上一句照旧留到下一句开唱")
        expectEqual(slot(9, scroll: 9, markers: [9]), MiniLyricsSelection.Slot(index: 9, upcoming: false), "迷你当前那一格: 最后一句后面没有下一句可顶")
        expectEqual(slot(12, scroll: 12), nil, "迷你当前那一格: 越界下标(换歌瞬间)不取")
        expectEqual(MiniLyricsSelection.slot(currentLineIndex: nil, scrollLineIndex: nil, lineCount: 0, inGap: false, gapMarkerIndices: []),
                    nil, "迷你当前那一格: 没有歌词时空着")
        // 双行下面那一句跟着当前那一格走;那一格是三颗点时,是点后面要唱的那一句。
        expectEqual(MiniLyricsSelection.nextIndex(after: MiniLyricsSelection.Slot(index: 3, upcoming: false), currentLineIndex: 3, lineCount: 10), 4,
                    "迷你双行: 唱着第 3 句时下面是第 4 句")
        expectEqual(MiniLyricsSelection.nextIndex(after: MiniLyricsSelection.Slot(index: 4, upcoming: true), currentLineIndex: 3, lineCount: 10), 5,
                    "迷你双行: 间奏点熄灭后第 4 句占住那一格,下面是第 5 句")
        expectEqual(MiniLyricsSelection.nextIndex(after: MiniLyricsSelection.Slot(index: 0, upcoming: true), currentLineIndex: nil, lineCount: 10), 1,
                    "迷你双行: 前奏结束后第一句占住那一格,下面是第二句")
        expectEqual(MiniLyricsSelection.nextIndex(after: nil, currentLineIndex: 3, lineCount: 10), 4, "迷你双行: 间奏三颗点下面是点后面要唱的那一句")
        expectEqual(MiniLyricsSelection.nextIndex(after: nil, currentLineIndex: nil, lineCount: 10), 0, "迷你双行: 前奏三颗点下面是第一句")
        expectEqual(MiniLyricsSelection.nextIndex(after: MiniLyricsSelection.Slot(index: 9, upcoming: false), currentLineIndex: 9, lineCount: 10), nil,
                    "迷你双行: 最后一句下面没有")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(window, "current: slot.map { lyricLines[$0.index] },\n                currentIsUpcoming: slot?.upcoming ?? false,\n"
                                + "                next: (showsNext && !lyricsOnHold) ? miniReelNextLine(after: slot) : nil,"),
                    true, "迷你当前那一格接线: reel 的当前那一格走 miniReelSlot、带上是不是还没开唱,下一行只在放得下(showsNext)时跟着它走")
        expectEqual(sourceHas(window, "return MiniLyricsSelection.slot(currentLineIndex: playback.currentLineIndex,\n"
                                + "                                        scrollLineIndex: playback.scrollLineIndex,"),
                    true, "迷你当前那一格接线: 单行 / 双行都按 Core 的 slot 选,带上滚动锚")
        expectEqual(window.components(separatedBy: "paused: !isPlaying || (!currentIsUpcoming && fillSettled),").count - 1, 2,
                    "迷你当前那一格接线: 两档图层当前行都是还没开唱的那一句不拿引擎的定格(否则画成已唱完)")
        let reelBody = window.components(separatedBy: "private struct MiniLyricsReel: View, Equatable {").dropFirst().first?
            .components(separatedBy: "private struct MiniReelRowBox: Layout {").first ?? ""
        expectEqual(!reelBody.isEmpty && !reelBody.contains("windowDimOpacity) : color")
                    && sourceCount(reelBody, ".foregroundStyle(color)\n                .lyricTypesetting(row.line.line.plainText)") == 2,
                    true, "迷你当前那一格接线: 整行歌词(含卡拉OK关着)开唱前不压暗,到点不会先灰再亮")
    }

    // MARK: - 迷你尺寸的「卡拉OK效果」(07 章决策 116)
    do {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "[00:01.00]说好的\n[00:03.00]幸福呢\n", lyricsTr: "[00:01.00]promised\n", lyricsRoma: "",
                    lyricsYRC: "[1000,1500](1000,500,0)说(1500,500,0)好(2000,500,0)的\n[3000,1500](3000,700,0)幸福(3700,800,0)呢\n")
        let timed = engine.allLines(idPrefix: "t")
        expectEqual(timed.count == 2 && timed.allSatisfy { $0.line.words != nil }, true, "迷你卡拉OK: 样本两行都带逐字时间轴")
        expectEqual(MiniLyricsSelection.lines(timed, karaoke: true), timed, "迷你卡拉OK: 开着原样")
        let flat = MiniLyricsSelection.lines(timed, karaoke: false)
        expectEqual(flat.allSatisfy { $0.line.words == nil && $0.line.wordGroups == nil }, true,
                    "迷你卡拉OK: 关着压成整行,去掉逐字和逐词读音")
        expectEqual(flat.map(\.id), timed.map(\.id), "迷你卡拉OK: 压行不改 id")
        expectEqual(flat.map(\.timeMs), timed.map(\.timeMs), "迷你卡拉OK: 压行不改时间")
        expectEqual(flat.map(\.line.plainText), timed.map(\.line.plainText), "迷你卡拉OK: 压行不改正文")
        expectEqual(flat.map(\.line.translation), timed.map(\.line.translation), "迷你卡拉OK: 译文留着")
        expectEqual(flat.first?.line.translation, "promised", "迷你卡拉OK: 样本的译文对上了第一句")
        let plain = LyricsSyncEngine()
        plain.load(lyrics: "[00:01.00]说好的\n[00:03.00]幸福呢\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        let lineOnly = plain.allLines(idPrefix: "p")
        expectEqual(MiniLyricsSelection.lines(lineOnly, karaoke: false), lineOnly, "迷你卡拉OK: 本来就没有逐字数据的行原样")
        // 背景人声:压成整行时留着(完整尺寸照样显示,整行形态下静态画),逐字照样去掉(07 章决策 163)。
        let bg = [SyncedLyricWord(text: "(oh ", startMs: 1200, durationMs: 300), SyncedLyricWord(text: "yeah)", startMs: 1500, durationMs: 300)]
        let withBG = SyncedLyricLine(romanization: nil, translation: nil, mainText: nil,
                                     words: [SyncedLyricWord(text: "Hold me", startMs: 1000, durationMs: 800)], wordGroups: nil,
                                     side: nil, plainText: "Hold me", backgroundWords: bg)
        let keptBG = MiniLyricsSelection.lineLevelKeepingBackground(withBG)
        expectEqual(keptBG.words == nil && keptBG.backgroundWords == bg && keptBG.plainText == "Hold me", true,
                    "卡拉OK关着: 逐字去掉、背景人声留着")
        expectEqual(withBG.lineLevel.backgroundWords == nil, true, "卡拉OK关着: lineLevel 本身仍不带背景人声(别的展示面不画)")
        expectEqual(MiniLyricsSelection.lineLevelKeepingBackground(keptBG), keptBG, "卡拉OK关着: 已经是整行的再压一次原样")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        let appSettings = source("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(window, "Publishers.CombineLatest(lines.removeDuplicates(), s.$lyricsWindowMiniLyricsKaraoke.removeDuplicates())\n                .map { MiniLyricsSelection.lines($0, karaoke: $1) }"),
                    true, "迷你卡拉OK接线: 窗口模型按开关算迷你那份行")
        expectEqual(sourceBytes(window, contain: "private var lyricLines: [LyricsWindowLine] { showsMiniLayout ? playback.miniLines : playback.fullLines }"),
                    true, "迷你卡拉OK接线: 迷你取 miniLines、完整取 fullLines")
        expectEqual(window.components(separatedBy: "let lines = lyricLines\n").count - 1, 2, "迷你卡拉OK接线: 当前句、下一句都从 lyricLines 取")
        expectEqual(sourceBytes(window, contain: "ForEach(Array(lyricLines.enumerated()), id: \\.element.id)")
                    && sourceBytes(window, contain: "lines: lyricLines,"), true,
                    "迷你卡拉OK接线: 多行的 SwiftUI 列表和图层版列表都画 lyricLines")
        expectEqual(sourceBytes(window, contain: "ForEach(Array(playback.allLines.enumerated())"), false,
                    "迷你卡拉OK接线: 列表不直接画 allLines")
        expectEqual(sourceBytes(appSettings, contain: "lyricsWindowMiniLyricsKaraoke = (defaults.object(forKey: Keys.lyricsWindowMiniLyricsKaraoke) as? Bool) ?? true"),
                    true, "迷你卡拉OK: 没存过时默认开")
        expectEqual(sourceBytes(settingsView, contain: "karaoke: $settings.lyricsWindowMiniLyricsKaraoke")
                    && sourceHas(settingsView, "SettingsToggleTile(icon: \"sparkles\", title: L10n.t(\"卡拉OK效果\"),\nhelp: L10n.t(\"逐字歌词随演唱逐字高亮；无逐字数据的歌曲整行高亮\"),\nisOn: karaoke)"), true,
                    "迷你卡拉OK: 「颜色」浮层摆这颗开关,带说明")
        expectEqual(sourceBytes(settingsView, contain: "s.lyricsWindowMiniLyricsKaraoke = true"), true, "迷你卡拉OK: 「重置」恢复成开")
        let hits = SettingsSearchMatcher.ranked(SettingsSearchCatalog.entries, query: "卡拉OK效果", title: { $0.titleKey },
                                                secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.contains { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue && $0.pathKeys.last == "颜色" },
                    true, "迷你卡拉OK: 设置搜索搜得到,落在歌词窗口的「颜色」")
    }

    // MARK: - 迷你的粗细、已唱颜色,切换迷你/完整尺寸的快捷键(07 章决策 117)
    do {
        expectEqual(OverlayFontWeight.bold.lighter(by: OverlayFontWeight.lyricsWindowRomanizationSteps), .medium, "迷你粗细: 默认档推出的读音还是原来的稍粗")
        expectEqual(OverlayFontWeight.bold.lighter(by: OverlayFontWeight.lyricsWindowTranslationSteps), .semibold, "迷你粗细: 默认档推出的译文还是原来的较粗")
        expectEqual(OverlayFontWeight.regular.lighter(by: OverlayFontWeight.lyricsWindowRomanizationSteps), .light, "迷你粗细: 细档推出的读音夹在最细")

        expectEqual(F.allCases, [.text, .artwork, .custom], "已唱颜色: 三档顺序 跟随未唱颜色 → 跟随封面 → 自定义")
        expectEqual(F(rawValue: "artwork"), .artwork, "已唱颜色: 存盘值")
        func luma(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }
        let navy = F.accent(r: 0.05, g: 0.08, b: 0.45, darkBackdrop: true)
        expectEqual(luma(navy) >= 0.62 - 1e-9, true, "已唱颜色: 深底时把深色封面色调亮到感知亮度下限以上")
        let lifted = LocalPlaybackSource.brightenedAccent(r: 0.05, g: 0.08, b: 0.45)
        let notch = LocalPlaybackSource.accentForDarkBackdrop(r: lifted.r, g: lifted.g, b: lifted.b)
        expectEqual(navy == notch, true, "已唱颜色: 深底时跟灵动岛同一套调法")
        let pale = F.accent(r: 0.98, g: 0.92, b: 0.55, darkBackdrop: false)
        let paleContrast = LocalPlaybackSource.contrastRatio(
            LocalPlaybackSource.relativeLuminance(r: pale.r, g: pale.g, b: pale.b), 1)
        expectEqual(paleContrast >= 2.99, true, "已唱颜色: 浅底时把浅色封面色压暗到跟白底对比度够 3")
        let deep = F.accent(r: 0.15, g: 0.10, b: 0.30, darkBackdrop: false)
        expectEqual(deep == (r: 0.15, g: 0.10, b: 0.30), true, "已唱颜色: 浅底时本来就够深的颜色原样")
        // 浅色、灰色封面补彩度(07 章决策 127)。
        let cream = (r: 0xE8 / 255.0, g: 0xDC / 255.0, b: 0xC8 / 255.0)
        let creamHue = F.lab(r: cream.r, g: cream.g, b: cream.b).hue
        let creamDark = F.accent(r: cream.r, g: cream.g, b: cream.b, darkBackdrop: true)
        let creamDarkLab = F.lab(r: creamDark.r, g: creamDark.g, b: creamDark.b)
        expectEqual(creamDarkLab.chroma >= F.minChroma - 0.5, true, "已唱颜色: 深底时米白封面的颜色把彩度抬到下限")
        expectEqual(abs(creamDarkLab.hue - creamHue) < 3, true, "已唱颜色: 抬彩度保留封面的色调")
        expectEqual(luma(creamDark) >= 0.62 - 1e-9, true, "已唱颜色: 抬完彩度仍在感知亮度下限以上")
        let creamLight = F.accent(r: cream.r, g: cream.g, b: cream.b, darkBackdrop: false)
        let creamLightLab = F.lab(r: creamLight.r, g: creamLight.g, b: creamLight.b)
        let creamDimmed = LocalPlaybackSource.accentAgainstStroke(
            r: cream.r, g: cream.g, b: cream.b, strokeR: 1, strokeG: 1, strokeB: 1)
        expectEqual(creamLightLab.chroma >= F.minChroma - 0.5, true, "已唱颜色: 浅底时米白封面压暗后同样抬彩度")
        expectEqual(abs(creamLightLab.l - F.lab(r: creamDimmed.r, g: creamDimmed.g, b: creamDimmed.b).l) < 0.5, true,
                    "已唱颜色: 抬彩度不动明度(跟白底的对比度不变)")
        let systemBlue = (r: 0.0, g: 0x7A / 255.0, b: 1.0)
        let neutralGray = F.accent(r: 0.78, g: 0.78, b: 0.78, darkBackdrop: true, fallback: systemBlue)
        expectEqual(neutralGray == F.accent(r: systemBlue.r, g: systemBlue.g, b: systemBlue.b, darkBackdrop: true), true,
                    "已唱颜色: 中性封面退回系统强调色")
        expectEqual(F.accent(r: 0.01, g: 0.01, b: 0.02, darkBackdrop: true, fallback: systemBlue) == neutralGray, true,
                    "已唱颜色: 近黑封面同样退回系统强调色")
        let red = F.neutralFallback
        expectEqual(F.accent(r: 0.78, g: 0.78, b: 0.78, darkBackdrop: true, fallback: (r: 0.55, g: 0.55, b: 0.55))
                    == F.accent(r: red.r, g: red.g, b: red.b, darkBackdrop: true), true,
                    "已唱颜色: 系统强调色也是中性(石墨)时用默认红")
        let rose = F.accent(r: 0.784, g: 0.196, b: 0.196, darkBackdrop: true)
        let roseLifted = LocalPlaybackSource.brightenedAccent(r: 0.784, g: 0.196, b: 0.196)
        expectEqual(rose == LocalPlaybackSource.accentForDarkBackdrop(r: roseLifted.r, g: roseLifted.g, b: roseLifted.b),
                    true, "已唱颜色: 本来有颜色的封面原样不动")

        expectEqual(LyricsWindowMiniToggle.targetIsMini(windowOpen: false, isMini: false), true, "切换迷你快捷键: 窗口没开就开成迷你")
        expectEqual(LyricsWindowMiniToggle.targetIsMini(windowOpen: false, isMini: true), true, "切换迷你快捷键: 没开时不管上次是什么形态都开成迷你")
        expectEqual(LyricsWindowMiniToggle.targetIsMini(windowOpen: true, isMini: false), true, "切换迷你快捷键: 完整尺寸开着就切成迷你")
        expectEqual(LyricsWindowMiniToggle.targetIsMini(windowOpen: true, isMini: true), false, "切换迷你快捷键: 迷你开着就切回完整尺寸")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let layerRows = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        let appSettings = source("lyrimuse/Settings/AppSettings.swift")
        let reel = window.components(separatedBy: "private struct MiniLyricsReel: View, Equatable {").dropFirst().first?
            .components(separatedBy: "private struct MiniReelRowBox: Layout {").first ?? ""
        expectEqual(!reel.isEmpty && !reel.contains("weight: .bold") && !reel.contains("weight: .medium")
                    && !reel.contains("weight: .semibold"), true, "迷你粗细接线: reel 里没有写死的字重")
        expectEqual(sourceBytes(window, contain: "weight: playback.miniFontWeight,\n"), true, "迷你粗细接线: reel 拿迷你那一档")
        expectEqual(window.components(separatedBy: "weight: lyricFontWeight,").count - 1 == 2
                    && sourceBytes(window, contain: "private var lyricFontWeight: OverlayFontWeight { showsMiniLayout ? playback.miniFontWeight : playback.fullFontWeight }"),
                    true, "迷你粗细接线: 多行的 SwiftUI 列表和图层版列表都按此刻尺寸那一档画")
        expectEqual(sourceHas(window, "fontFamily: fontFamily,\n            weight: weight,\n            romaOffset: romaOffset,"), true,
                    "迷你粗细接线: 逐字行的排版缓存键带上粗细(和逐词读音的间距)")
        expectEqual(sourceBytes(layerRows, contain: "main = style.font(style.fontSize, style.weight)"), true,
                    "迷你粗细接线: 图层版列表的正文按 style.weight")
        expectEqual(sourceBytes(window, contain: "if let fill, !forceFilled {"), true, "已唱颜色接线: 非当前行不用填色颜色")
        expectEqual(sourceBytes(window, contain: "fillColor: NSColor(fill ?? color),"), true, "已唱颜色接线: 滚动档当前行按填色颜色")
        expectEqual(sourceHas(window, "fill: karaokeFillColor,\n                            forcedSide: lyricForcedSide")
                    && sourceBytes(window, contain: "fillColor: karaokeFillColor.map { NSColor($0) }, forcedSide: lyricForcedSide,")
                    && sourceHas(window, "fill: karaokeFillColor,\n                showRomanization"),
                    true, "已唱颜色接线: reel 和两份列表都带此刻尺寸那一套的填色颜色")
        expectEqual(sourceBytes(window, contain: "let mode = showsMiniLayout ? playback.miniKaraokeFill : playback.fullKaraokeFill")
                    && sourceBytes(window, contain: "case .custom: return showsMiniLayout ? playback.miniKaraokeFillColor : playback.fullKaraokeFillColor"),
                    true, "已唱颜色接线: 档位和自定义色都按此刻的尺寸取")
        expectEqual(layerRows.components(separatedBy: "e.setActive(true)").count - 1, 3,
                    "已唱颜色接线: 图层版当前行(在播 / 停着 / 定格)换上已唱色")
        expectEqual(layerRows.components(separatedBy: "e.setActive(false)").count - 1, 1, "已唱颜色接线: 图层版非当前行换回文字颜色")
        expectEqual(sourceBytes(layerRows, contain: "\"colors\": NSNull()"), true, "已唱颜色接线: 换色不做隐式动画")
        expectEqual(sourceBytes(window, contain: ".map { system, highRes in highRes ?? system }"), true,
                    "已唱颜色接线: 跟随封面取高清替代那份的均值色,没有才用系统那份")
        expectEqual(sourceBytes(window, contain: "let system = NSColor.controlAccentColor.usingColorSpace(.sRGB)")
                    && sourceBytes(window, contain: "fallback: system.map { (r: $0.redComponent, g: $0.greenComponent, b: $0.blueComponent) }"),
                    true, "已唱颜色接线: 中性封面退回的是系统强调色")
        expectEqual(sourceBytes(window, contain: "case .systemPrimary: return colorScheme == .dark"), true,
                    "已唱颜色接线: 文字色跟随系统时按此刻的深浅外观判断底色")
        expectEqual(sourceBytes(settingsView, contain: "selection: fontWeight,")
                    && sourceBytes(settingsView, contain: "selection: karaokeFill,"),
                    true, "迷你粗细 / 已唱颜色: 「字体」「颜色」浮层里摆这两行")
        expectEqual(sourceHas(appSettings, ".flatMap(OverlayFontWeight.init(rawValue:)) ?? .bold\n        lyricsWindowMiniKaraokeFill"),
                    true, "迷你粗细: 没存过时默认加粗")
        expectEqual(sourceBytes(appSettings, contain: ".flatMap(LyricsWindowKaraokeFill.init(rawValue:)) ?? .text"), true,
                    "已唱颜色: 没存过时跟随文字颜色")
        expectEqual(sourceBytes(settingsView, contain: "fontWeight: $settings.lyricsWindowMiniFontWeight,")
                    && sourceBytes(settingsView, contain: "karaokeFill: $settings.lyricsWindowMiniKaraokeFill,"), true,
                    "迷你粗细 / 已唱颜色: 设置页迷你那一套绑迷你的两颗")
        expectEqual(sourceHas(settingsView, "s.lyricsWindowMiniFontWeight = .bold\n            s.lyricsWindowMiniKaraokeFill = .text\n"),
                    true, "迷你粗细 / 已唱颜色: 「重置」恢复默认")
        expectEqual(LyrimuseAction.toggleLyricsWindowMiniHotkey.titleKey == "切换迷你/完整尺寸"
                    && LyrimuseAction.shortcutLayout.first { $0.group == .window }?.actions.contains(.toggleLyricsWindowMiniHotkey) == true
                    && sourceBytes(source("lyrimuse/Settings/LyrimuseActionRunner.swift"),
                                   contain: "let mini = on ?? LyricsWindowMiniToggle.targetIsMini("),
                    true, "切换迷你快捷键: 摆在「打开窗口」卡、有标题、按开没开切形态")
        func hits(_ q: String) -> [SettingsSearchEntry] {
            SettingsSearchMatcher.ranked(SettingsSearchCatalog.entries, query: q, title: { $0.titleKey },
                                         secondary: { $0.keywords + $0.pathKeys })
        }
        expectEqual(hits("粗细").contains { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue }, true,
                    "迷你粗细: 设置搜索搜得到歌词窗口那一条")
        expectEqual(hits("已唱颜色").contains { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue }, true,
                    "已唱颜色: 设置搜索搜得到")
        expectEqual(hits("切换迷你").contains { $0.titleKey == "切换迷你/完整尺寸" }, true, "切换迷你快捷键: 设置搜索搜得到")
    }

    // MARK: - 「歌词窗口」设置的分组:工具栏、抽屉、设置搜索同名,字体 / 颜色两组同另外三个形态
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let settingsView = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/SettingsView.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(settingsView, "EditorToolbarContentWidthRow(spacing: 8) {\nlyricsWindowToolbarButton(.background)\n"
                                + "lyricsWindowToolbarButton(.font)\nlyricsWindowToolbarButton(.color)\n}\n.layoutPriority(1)\n"
                                + "Spacer(minLength: 8)\nEditorToolbarResetMenu("),
                    true, "设置分组: 工具栏第一行两种尺寸都是背景、字体、颜色,按内容分宽(04 章决策 87)")
        expectEqual(sourceHas(settingsView, "if lyricsWindowPreviewShowsMini {\nlyricsWindowToolbarButton(.behavior)\n}\n"
                                + "lyricsWindowToolbarButton(.content)\nlyricsWindowToolbarButton(.layout)\n"
                                + "if !lyricsWindowPreviewShowsMini {\nlyricsWindowToolbarButton(.depth)\n}\n"
                                + "lyricsWindowToolbarButton(.info)\nlyricsWindowToolbarButton(.web)\n"),
                    true, "设置分组: 第二行迷你是行为、内容、布局、顶部信息、网页歌词,完整是内容、布局、景深、封面、网页歌词")
        // 网页歌词那一组(19 章):工具栏浮层和抽屉同一份行,抽屉里排在最后,原来那张单独的卡不要了。
        let webCard = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/WebLyricsSettingsCard.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(settingsView, "SettingsGroupCard(title: L10n.t(\"网页歌词\"), beta: true) { LyricsWindowWebSettingsRows() }\n"
                                + "                    SettingsCard(cornerRadius: 18) {\n                        lyricsWindowResetRow")
                    && sourceHas(settingsView, "SettingsPopoverShell(title: L10n.t(\"网页歌词\"), beta: true, width: 460) {\n"
                                   + "                LyricsWindowWebSettingsRows()")
                    && !settingsView.contains("WebLyricsScreenCard()") && !webCard.contains("struct WebLyricsScreenCard"),
                    true, "网页歌词: 工具栏浮层和抽屉最后一组同一份行,没有单独的卡")
        expectEqual(sourceBytes(settingsView, contain: "private static var outsideTitleKeys: [String] { [\"歌词窗口\"] }"), true,
                    "网页歌词: 搜到网页歌词那几行会展开抽屉")
        let webHits = SettingsSearchCatalog.entries.filter {
            $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue
                && ["本机地址", "允许局域网访问", "端口"].contains($0.titleKey)
        }
        expectEqual(webHits.count == 3 && webHits.allSatisfy { $0.pathKeys.last == "网页歌词" && $0.lyricsWindowMini == nil }, true,
                    "网页歌词: 搜索里那几行归「网页歌词」组,两种尺寸都有")
        expectEqual(sourceBytes(settingsView, contain: "static let lyricsWindowToolbarFirstRow: [LyricsWindowToolbarItem] = [.background, .font, .color]")
                    && sourceBytes(settingsView, contain: "Self.lyricsWindowToolbarFirstRow.contains(item) ? lyricsWindowRow1Probe : lyricsWindowRow2Probe"),
                    true, "设置分组: 浮层按第一行(背景、字体、颜色)量高度")
        expectEqual(sourceHas(settingsView, "SettingsGroupCard(title: L10n.t(\"背景\")) { lyricsWindowAppearanceRows(.background) }\n"
                                + "SettingsGroupCard(title: L10n.t(\"字体\")) { lyricsWindowAppearanceRows(.font) }\n"
                                + "SettingsGroupCard(title: L10n.t(\"颜色\")) { lyricsWindowAppearanceRows(.color) }\n"),
                    true, "设置分组: 抽屉按背景、字体、颜色分组,跟工具栏同名")
        expectEqual(sourceHas(settingsView, "{ lyricsWindowAppearanceRows(.color) }\n"
                                + "if lyricsWindowPreviewShowsMini {\n"
                                + "SettingsGroupCard(title: L10n.t(\"行为\")) { lyricsWindowBehaviorRows }\n"),
                    true, "设置分组: 抽屉里迷你在颜色后面是行为,跟工具栏同序")
        func part(_ head: String, until tail: String) -> String {
            settingsView.components(separatedBy: head).dropFirst().first?.components(separatedBy: tail).first ?? ""
        }
        func ordered(_ text: String, _ titles: [String]) -> Bool {
            let positions = titles.map { text.range(of: "L10n.t(\"\($0)\")")?.lowerBound }
            return !text.isEmpty && positions.allSatisfy { $0 != nil } && zip(positions, positions.dropFirst()).allSatisfy { $0! < $1! }
        }
        let fontPart = part("        case .font:\n            // 字体 → 粗细 → 字号", until: "        case .color:\n")
        let colorPart = part("        case .color:\n            // 卡拉OK效果 → 文字颜色", until: "        case .layout:\n            if let miniLyricsLayout {")
        expectEqual(ordered(fontPart, ["字体", "粗细", "字号"]) && !fontPart.contains("卡拉OK效果"), true,
                    "设置分组: 「字体」里按字体、粗细、字号排")
        expectEqual(ordered(colorPart, ["卡拉OK效果", "未唱颜色", "已唱颜色", "HDR 高亮"]), true,
                    "设置分组: 「颜色」里按卡拉OK效果、文字颜色(未唱颜色)、已唱颜色、HDR 高亮排")
        expectEqual(sourceHas(colorPart, "title: karaoke?.wrappedValue == true ? L10n.t(\"未唱颜色\") : L10n.t(\"文字颜色\"),")
                    && sourceHas(colorPart, "if karaoke?.wrappedValue == true, let karaokeFill, let karaokeFillColor {"), true,
                    "设置分组: 卡拉OK效果开着时文字颜色叫未唱颜色、才摆已唱颜色")
        let layoutPart = settingsView.components(separatedBy: "        case .layout:\n            if let miniLyricsLayout {").dropFirst().first?
            .components(separatedBy: "    /// 迷你顶部那一行的某一样勾没勾。").first ?? ""
        expectEqual(!layoutPart.isEmpty && !layoutPart.contains("卡拉OK效果") && !layoutPart.contains("lyricsWindowMiniFadeOnHover"), true,
                    "设置分组: 「布局」只剩歌词布局、长句处理")
        func group(_ title: String) -> String? {
            SettingsSearchCatalog.entries.first {
                $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue && $0.titleKey == title
            }?.pathKeys.last
        }
        expectEqual(["背景", "方向", "玻璃浓淡", "底部颜色"].map(group), Array(repeating: Optional("背景"), count: 4),
                    "设置分组: 搜索里背景那几样归「背景」")
        expectEqual(["字体", "粗细", "字号"].map(group), Array(repeating: Optional("字体"), count: 3),
                    "设置分组: 搜索里字体那几样归「字体」")
        expectEqual(["卡拉OK效果", "文字颜色", "指定颜色", "已唱颜色", "HDR 高亮"].map(group), Array(repeating: Optional("颜色"), count: 5),
                    "设置分组: 搜索里颜色那几样归「颜色」")
        expectEqual(["歌词布局", "长句处理"].map(group), [Optional("布局"), Optional("布局")], "设置分组: 搜索里歌词布局、长句处理归「布局」")
        expectEqual(group("悬停时淡化"), Optional("行为"), "设置分组: 搜索里悬浮淡化归「行为」")
        expectEqual(group("对齐方式"), Optional("布局"), "设置分组: 搜索里对齐方式归「布局」")
    }

    // MARK: - 整行形态下的背景人声、纯文本歌词跟样式设置走(07 章决策 163)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let layerRows = source("lyrimuse/UI/LyricsLayerListRow.swift")
        expectEqual(sourceBytes(window, contain: "if let bgWords = backgroundDisplayWords, item.line.words == nil {")
                    && sourceBytes(layerRows, contain: "if let bg = backgroundShown, line.words == nil {"),
                    true, "背景人声: 两版列表在整行形态下都画背景人声(静态)")
        expectEqual(sourceBytes(window, contain: "if showRomanization, backgroundDisplayWords != nil, let bgRoma = item.line.backgroundRomanization {")
                    && sourceBytes(layerRows, contain: "let backgroundRomaPara = style.showRomanization && backgroundShown != nil")
                    && sourceBytes(layerRows, contain: "? line.backgroundRomanization.flatMap {"),
                    true, "背景人声读音: 两版列表都在显示背景人声、开着读音时画它")
        expectEqual(sourceHas(window, "rises: false,\n                    weight: weight\n"), true,
                    "背景人声: SwiftUI 版逐字的背景人声也跟「粗细」走")
        expectEqual(OverlayFontWeight.bold.lighter(by: OverlayFontWeight.lyricsWindowPlainLyricsSteps), .regular,
                    "纯文本歌词: 默认粗细推出来是一直以来的常规字重")
        let plain = window.components(separatedBy: "private func plainLyricsPage(").dropFirst().first?
            .components(separatedBy: "private var emptyState: some View").first ?? ""
        expectEqual(!plain.isEmpty && plain.contains("familyName: activeFontFamily")
                    && plain.contains("lyricFontWeight.lighter(by: OverlayFontWeight.lyricsWindowPlainLyricsSteps)")
                    && plain.contains("lyricTextColor.opacity(") && plain.contains(".multilineTextAlignment(side.textAlignment)")
                    && plain.contains("let side = lyricForcedSide ?? .leading")
                    && sourceHas(plain, "Text(LyricTextDirection.directed(playback.currentTrackPlainLyrics))\n                    .font(.overlayFont("),
                    true, "纯文本歌词: 字体、粗细、文字颜色、对齐跟这一尺寸的设置走")
    }

    // MARK: - 完整尺寸的卡拉OK效果、粗细、已唱颜色、对齐方式(07 章决策 161)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let layerRows = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let layerList = source("lyrimuse/UI/LyricsLayerList.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        let appSettings = source("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(window, "Publishers.CombineLatest(lines.removeDuplicates(), s.$lyricsWindowLyricsKaraoke.removeDuplicates())\n                .map { MiniLyricsSelection.lines($0, karaoke: $1) }\n                .sink { [weak self] in self?.fullLines = $0 }"),
                    true, "完整卡拉OK接线: 窗口模型按完整尺寸那颗开关算 fullLines")
        expectEqual(sourceBytes(window, contain: "s.$lyricsWindowFontWeight.removeDuplicates().sink { [weak self] in self?.fullFontWeight = $0 }")
                    && sourceBytes(window, contain: "s.$lyricsWindowKaraokeFill.removeDuplicates().sink { [weak self] in self?.fullKaraokeFill = $0 }")
                    && sourceBytes(window, contain: "s.$lyricsWindowLyricsAlignment.removeDuplicates().sink { [weak self] in self?.fullAlignment = $0 }"),
                    true, "完整尺寸接线: 粗细、已唱颜色、对齐都订阅完整尺寸那一套")
        // 对齐:「自动」和迷你不强制,左 / 中 / 右时所有行按它排、不给对唱留白,间奏点和末尾创作者跟着走。
        expectEqual(sourceBytes(window, contain: "private var lyricForcedSide: LyricDuet.Side? { showsMiniLayout ? nil : playback.fullAlignment.forcedDuetSide }")
                    && sourceHas(appSettings, "case .automatic: return nil\n        case .leading: return .leading\n        case .center: return .center\n        case .trailing: return .trailing"),
                    true, "完整对齐: 只在完整尺寸强制,自动 = 不强制")
        expectEqual(sourceBytes(window, contain: "private var side: LyricDuet.Side { forcedSide ?? item.line.side ?? (centered ? .center : .leading) }")
                    && sourceBytes(window, contain: "guard forcedSide == nil, let s = item.line.side else { return (0, 0) }")
                    && sourceBytes(window, contain: "&& a.forcedSide == b.forcedSide"),
                    true, "完整对齐(SwiftUI 版): 行按强制方向排、不给对唱留白、参与比较")
        expectEqual(sourceBytes(window, contain: "VStack(alignment: listSide(centered: centered).horizontalAlignment")
                    && sourceBytes(window, contain: "anchor: listSide(centered: centered).unitPoint")
                    && sourceBytes(window, contain: "side: listSide(centered: centered),"),
                    true, "完整对齐(SwiftUI 版): 间奏点和末尾创作者跟着对齐")
        expectEqual(sourceBytes(layerRows, contain: "let side = style.forcedSide ?? line.side ?? (style.centered ? .center : .leading)")
                    && sourceBytes(layerRows, contain: "duetInsets(style.forcedSide == nil ? line.side : nil, unit: style.duetInsetUnit)")
                    && sourceBytes(layerRows, contain: "alignment: textAlignment(style.listSide)")
                    && sourceBytes(layerList, contain: "switch s.style.listSide {")
                    && sourceBytes(layerList, contain: "fadeOut(old, side: s.style.listSide)"),
                    true, "完整对齐(图层版): 行、末尾创作者、间奏点都按强制方向")
        // 完整尺寸这几项没存过时的默认值,「重置」恢复成它。
        expectEqual(sourceBytes(appSettings, contain: "lyricsWindowLyricsKaraoke = (defaults.object(forKey: Keys.lyricsWindowLyricsKaraoke) as? Bool) ?? true")
                    && sourceHas(appSettings, "lyricsWindowFontWeight = defaults.string(forKey: Keys.lyricsWindowFontWeight)\n            .flatMap(OverlayFontWeight.init(rawValue:)) ?? .bold")
                    && sourceHas(appSettings, "lyricsWindowKaraokeFill = defaults.string(forKey: Keys.lyricsWindowKaraokeFill)\n            .flatMap(LyricsWindowKaraokeFill.init(rawValue:)) ?? .text")
                    && sourceBytes(appSettings, contain: ".flatMap(LyricsRestingAlignment.init(rawValue:)) ?? .automatic"),
                    true, "完整尺寸: 没存过时卡拉OK开、加粗、跟随文字颜色、自动对齐")
        expectEqual(sourceHas(settingsView, "s.lyricsWindowFontFamily = \"\"\n            s.lyricsWindowLyricsKaraoke = true\n"
                                + "            s.lyricsWindowFontWeight = .bold\n            s.lyricsWindowKaraokeFill = .text\n"
                                + "            s.lyricsWindowKaraokeFillColorHex = AppSettings.defaultLyricsWindowMiniKaraokeFillColorHex\n"
                                + "            s.lyricsWindowLyricsAlignment = .automatic\n"
                                + "            s.lyricsWindowControlScalePercent = LyricsWindowControlScale.defaultPercent\n"
                                + "            s.lyricsWindowTitleScalePercent = LyricsWindowTitleScale.defaultPercent\n"
                                + "            s.lyricsWindowHDRHighlight = false\n"
                                + "            s.lyricsWindowListTuning = .standard\n"),
                    true, "完整尺寸: 「重置」恢复这几项,含 HDR 高亮和排版 / 景深九项")
        expectEqual(sourceHas(settingsView, "karaoke: $settings.lyricsWindowLyricsKaraoke,\n                fontWeight: $settings.lyricsWindowFontWeight,\n"
                                + "                karaokeFill: $settings.lyricsWindowKaraokeFill,")
                    && sourceBytes(settingsView, contain: "alignment: $settings.lyricsWindowLyricsAlignment,\n                showsControlScale: true,\n                showsListTuning: true)")
                    && sourceBytes(settingsView, contain: "LyricsAlignmentSegmentedControl(selection: alignment, options: LyricsRestingAlignment.notchOptions)"),
                    true, "完整尺寸: 设置页绑完整那一套,对齐四档含自动")
        let hits = SettingsSearchMatcher.ranked(SettingsSearchCatalog.entries, query: "对齐方式", title: { $0.titleKey },
                                                secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.contains { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue && $0.lyricsWindowMini == false },
                    true, "完整对齐: 设置搜索搜得到,命中时预览切到完整尺寸")

        // 「控件大小」:100% 跟原来一模一样;放大的是播放控制、歌名旁圆钮、右下那排,不动歌词和封面。
        expectEqual([100, 130, 165, 200].map { LyricsWindowControlScale.factor(percent: $0) }, [1, 1.3, 1.65, 2],
                    "控件大小: 百分比按线性换成倍数")
        expectEqual([40, 250, .nan].map { LyricsWindowControlScale.factor(percent: $0) }, [1, 2, 1],
                    "控件大小: 越界的值夹回 100%～200%,坏值按 100%")
        // 歌名旁圆钮:左栏窄、倍数大时收小,歌名那两行至少留 80(07 章决策 200)。
        let titleNarrow = CS.titleButtonsFactor(columnWidth: 250, buttons: 3, requested: 2)
        expectEqual(titleNarrow < 2 && titleNarrow > 1, true, "歌名旁圆钮: 左栏 250、三颗、200% 时收小")
        expectEqual(abs(250 - (CS.titleMinTextWidth + 20 + 2 * 8 + 3 * 26 * titleNarrow)) < 0.001, true,
                    "歌名旁圆钮: 收到歌名正好留 80")
        expectEqual(CS.titleButtonsFactor(columnWidth: 178.6, buttons: 3, requested: 2), 1,
                    "歌名旁圆钮: 640 宽窗口(左栏 178.6)放不下放大的,按 100% 画")
        expectEqual([CS.titleButtonsFactor(columnWidth: 400, buttons: 3, requested: 2),
                     CS.titleButtonsFactor(columnWidth: 178.6, buttons: 3, requested: 1),
                     CS.titleButtonsFactor(columnWidth: 60, buttons: 3, requested: 2)], [2, 1, 1],
                    "歌名旁圆钮: 放得下照给;100% 不动;再窄也不小于 100%")
        expectEqual(CS.titleButtonsFactor(columnWidth: 250, buttons: 2, requested: 2) > titleNarrow, true,
                    "歌名旁圆钮: 没有星(两颗)时能放得更大")
        // 网页歌词照歌词窗口画、圆钮也按「控件大小」放大:左栏窄时同样收小,文字和圆钮之间的空隙是 32。
        let webNarrow = CS.titleButtonsFactor(columnWidth: 200, buttons: 2, requested: 2, gaps: CS.webTitleRowGaps)
        expectEqual(webNarrow < 2 && abs(200 - (CS.titleMinTextWidth + 32 + 8 + 2 * 26 * webNarrow)) < 0.001, true,
                    "网页歌词圆钮: 左栏 200、星和「…」两颗、200% 时收到歌名正好留 80")
        expectEqual(CS.titleButtonsFactor(columnWidth: 150, buttons: 2, requested: 2, gaps: CS.webTitleRowGaps), 1,
                    "网页歌词圆钮: 左栏 150 放不下放大的,按 100% 画")
        let webScreen = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/WebLyrics/WebLyricsScreen.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private func layoutTitleRow(", in: webScreen),
                              "columnWidth: w, buttons: next.favorited == nil ? 1 : 2, requested: next.controlScale,")
                        && !sourceHas(sourceBody("private func layoutTitleRow(", in: webScreen), "let d = 26 * next.controlScale"),
                    true, "网页歌词圆钮(契约): 按实际圆钮数和左栏宽收小,不直接乘「控件大小」")
        expectEqual(LyricsWindowControlScale.percentRange == 100...200 && LyricsWindowControlScale.percentStep == 5
                    && LyricsWindowControlScale.defaultPercent == 100, true, "控件大小: 滑杆 100%～200%、一格 5%、默认 100%")
        func legacy(_ w: CGFloat) -> [CGFloat] {
            func ctrl(_ r: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(hi, max(lo, w * r)) }
            return [ctrl(0.043, 11, 18), ctrl(0.060, 13, 25), ctrl(0.079, 17, 33), ctrl(0.10, 22, 38), ctrl(0.116, 18, 48)]
        }
        func values(_ m: LyricsTransportMetrics) -> [CGFloat] {
            [m.modeFontSize, m.skipFontSize, m.playFontSize, m.playCellWidth, m.spacing]
        }
        expectEqual([120, 178, 300, 410, 460].allSatisfy { values(LyricsTransportMetrics(width: $0)) == legacy($0) }, true,
                    "控件大小: 100% 时播放控制尺寸跟原公式完全一样")
        let wide = LyricsTransportMetrics(width: 410, requested: 1.6)
        expectEqual(wide.factor, 1.6, "控件大小: 封面够宽时 160% 照 1.6 倍放大")
        expectEqual(abs(wide.playFontSize - legacy(410)[2] * 1.6) < 0.001 && abs(wide.spacing - legacy(410)[4] * 1.3) < 0.001,
                    true, "控件大小: 键按倍数放大,间距只放大一半")
        func rowWidth(_ m: LyricsTransportMetrics) -> CGFloat {
            2 * m.modeCellWidth + 24 + 2 * 1.54 * m.skipFontSize + m.playCellWidth + 2 * m.spacing
        }
        let narrow = LyricsTransportMetrics(width: 200, requested: 1.6)
        expectEqual(narrow.factor < 1.6 && narrow.factor >= 1 && rowWidth(narrow) <= 200.001, true,
                    "控件大小: 窄窗口里放不下就收小倍数,一排不超出左栏")
        expectEqual(LyricsTransportMetrics(width: 120, requested: 1.6).factor, 1,
                    "控件大小: 连 100% 都挤的窄窗口不往小缩,保持原样")
        expectEqual(LyricsTransportMetrics(width: 410, requested: 0.5).factor, 1, "控件大小: 倍数不低于 1")
        // 主三键命中区(07 章决策 204):各种左栏宽 × 控件大小下,相邻主键命中区不重叠、上 / 下一首不伸进随机 / 循环格,
        // 高至少 44;往上扩出这一排的量(按一排高 ≈ 播放字号算)小于播放控制跟上方时间行之间的 17。
        let hitCases = [120, 178, 200, 300, 410, 460].flatMap { w in [1, 1.3, 1.6, 2].map { LyricsTransportMetrics(width: CGFloat(w), requested: $0) } }
        expectEqual(hitCases.allSatisfy { m in
            m.playHitReach + m.skipHitReach <= m.spacing + 0.001 && m.skipHitReach >= 0 && m.playHitReach > 0
                && m.skipHitReach <= LyricsTransportMetrics.hitReach && m.playHitReach <= LyricsTransportMetrics.hitReach
        }, true, "播放控制命中区: 相邻主键各扩不超过一半间距,每边最多 22")
        expectEqual(zip([120, 178, 200, 300, 410, 460].flatMap { w in [CGFloat](repeating: CGFloat(w), count: 4) }, hitCases).allSatisfy { w, m in
            let group = 2 * 1.54 * m.skipFontSize + m.playCellWidth + 2 * m.spacing
            return m.skipHitReach <= max(0, (w - 2 * m.modeCellWidth - group) / 2) / 2 + 0.001
        }, true, "播放控制命中区: 上 / 下一首往外扩不超过跟随机 / 循环格之间那段空的一半")
        expectEqual(hitCases.allSatisfy { m in m.hitHeight >= 44 && m.hitHeight >= m.playFontSize && (m.hitHeight - m.playFontSize) / 2 < 17 },
                    true, "播放控制命中区: 至少 44 高、不比播放键矮,往上扩不到进度条时间行")
        let wideHit = LyricsTransportMetrics(width: 410)
        expectEqual([wideHit.skipHitReach, wideHit.playHitReach, wideHit.hitHeight], [22, 22, 44],
                    "播放控制命中区: 封面 410 标准档时上 / 下一首、播放键横向各扩 22,高 44")
        let transportBody = sourceBody("private func transportKey<", in: window)
        expectEqual(sourceHas(transportBody, "return shape.hidden().overlay {\n Button(action: action) {\n shape.padding(.horizontal, reach)\n .frame(height: transportMetrics.hitHeight)\n .contentShape(Rectangle())\n }\n .fixedSize()")
                    && sourceCount(sourceBody("private var playbackControls:", in: window), "transportKey(reach: metrics.") == 3
                    && sourceHas(sourceBody("private var playbackControls:", in: window), "transportKey(reach: metrics.skipHitReach, label: L10n.t(\"上一首\"))")
                    && sourceHas(sourceBody("private var playbackControls:", in: window), "transportKey(reach: metrics.playHitReach, label: L10n.t(\"播放/暂停\"))")
                    && sourceHas(sourceBody("private var playbackControls:", in: window), "transportKey(reach: metrics.skipHitReach, label: L10n.t(\"下一首\"))"),
                    true, "播放控制命中区(契约): 主三键是浮在隐藏字形上的放大按钮,命中区是矩形、不跟字形镂空")
        expectEqual(WebLyricsControlsLayout.minimumHitSize == LyricsTransportMetrics.minimumHitSize
                    && WebLyricsControlsLayout.hitReach == LyricsTransportMetrics.hitReach, true,
                    "播放控制命中区: 网页歌词跟歌词窗口用同一组命中区常数")
        expectEqual(sourceHas(window, "s.$lyricsWindowControlScalePercent.map(LyricsWindowControlScale.factor(percent:)).removeDuplicates()\n                .sink { [weak self] in self?.fullControlScale = $0 }")
                    && sourceBytes(window, contain: "LyricsTransportMetrics(width: controlScale, requested: controlFactor)")
                    && !sourceBytes(window, contain: "ctrl(0.")
                    && sourceBytes(window, contain: ".frame(width: LyricsWindowControlScale.titleButtonSide * titleButtonFactor,")
                    && sourceBytes(window, contain: "LyricsWindowControlScale.titleButtonsFactor(columnWidth: controlScale, buttons: playback.isFavorited == nil ? 2 : 3,")
                    && sourceBytes(window, contain: "onSearch: { openLyricsSearch() }, scale: controlFactor,")
                    && sourceBytes(window, contain: ".padding(.bottom, 11 + 36 * controlFactor + 8)"),
                    true, "控件大小: 播放控制走共用尺寸,圆钮(放不下时收小)、右下那排、说明条位置跟着倍数")
        expectEqual(sourceBytes(window, contain: "indicatorBottomInset: controlFactor > 1 ? 11 + 36 * controlFactor + 8 : 40,")
                    && sourceBytes(layerList, contain: "bottomInset = spec?.indicatorBottomInset ?? 40"),
                    true, "控件大小: 放大后歌词滚动条停在右下那排上方,100% 时照旧离底 40")
        expectEqual(sourceHas(appSettings, "lyricsWindowControlScalePercent = Self.clamped(\n            (defaults.object(forKey: Keys.lyricsWindowControlScalePercent) as? Double)\n                ?? LyricsWindowControlScale.defaultPercent,\n            to: LyricsWindowControlScale.percentRange)")
                    && sourceBytes(source("lyrimuse/UI/LyricsWindowControlScaleDraft.swift"),
                                   contain: "range: LyricsWindowControlScale.percentRange, step: LyricsWindowControlScale.percentStep)")
                    && sourceBytes(settingsView, contain: "LyricsWindowControlScaleSlider()")
                    && SettingsSearchCatalog.lyricsWindowFullOnlyTitles.contains("控件大小"),
                    true, "控件大小: 读盘夹回范围、默认 100%,设置页是滑杆,设置搜索只在完整尺寸")
        // 拖动中只写草稿给设置页预览、松手才写设置(07 章决策 198):逐格写设置会连带重排真窗口、整页设置和网页歌词。
        let scaleDraft = source("lyrimuse/UI/LyricsWindowControlScaleDraft.swift")
        let previewStage = source("lyrimuse/UI/LyricsWindowPreviewStage.swift")
        expectEqual(sourceHas(scaleDraft, "if dragging {\n                        if draft[keyPath: draftPercent] != v { draft[keyPath: draftPercent] = v }\n                    } else {\n                        commit(v)\n                    }")
                    && sourceHas(scaleDraft, "guard !began else { return }\n                if let v = draft[keyPath: draftPercent] { commit(v) }\n                draft[keyPath: draftPercent] = nil")
                    && sourceHas(scaleDraft, "LyricsWindowDraftPercentSlider(setting: \\.lyricsWindowControlScalePercent, draftPercent: \\.percent,")
                    && sourceHas(scaleDraft, "LyricsWindowDraftPercentSlider(setting: \\.lyricsWindowTitleScalePercent, draftPercent: \\.titlePercent,"),
                    true, "控件大小 / 歌名大小拖动: 拖动中只写各自的草稿,松手写设置并清草稿,键盘增减直接写")
        expectEqual(sourceBytes(previewStage, contain: ".environment(\\.lyricsWindowControlScaleOverride, controlScaleDraft.percent.map(LyricsWindowControlScale.factor(percent:)))")
                    && sourceBytes(window, contain: "private var controlFactor: CGFloat { controlScaleOverride ?? playback.fullControlScale }"),
                    true, "控件大小拖动: 草稿只经预览的环境值生效,真窗口照设置")
        expectEqual(sourceBytes(settingsView, contain: "LyricsWindowControlScaleDraft")
                    || sourceBytes(window, contain: "LyricsWindowControlScaleDraft"),
                    false, "控件大小拖动: 整个设置页和歌词窗口都不观察草稿(只有滑杆那一行和预览舞台观察)")
        let sizeHits = SettingsSearchMatcher.ranked(SettingsSearchCatalog.entries, query: "控件大小", title: { $0.titleKey },
                                                    secondary: { $0.keywords + $0.pathKeys })
        expectEqual(sizeHits.first.map { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue && $0.lyricsWindowMini == false },
                    true, "控件大小: 设置搜索搜得到,命中时预览切到完整尺寸")

        // 「歌名大小」:100% 跟原来一模一样;放大的只有歌名、「歌手 — 专辑」两行的字和行框(07 章决策 242)。
        expectEqual(LyricsWindowTitleScale.percentRange == 100...200 && LyricsWindowTitleScale.percentStep == 5 && LyricsWindowTitleScale.defaultPercent == 100, true,
                    "歌名大小: 滑杆 100%～200%、一格 5%、默认 100%")
        expectEqual([100, 130, 165, 200].map { LyricsWindowTitleScale.factor(percent: $0) }, [1, 1.3, 1.65, 2], "歌名大小: 百分比按线性换成倍数")
        expectEqual([40, 250, .nan].map { LyricsWindowTitleScale.factor(percent: $0) }, [1, 2, 1], "歌名大小: 越界的值夹回 100%～200%,坏值按 100%")
        let titleBase = LyricsWindowTitleScale.Metrics()
        expectEqual([titleBase.titleFontSize, titleBase.subtitleFontSize, titleBase.lineHeight, titleBase.lineSpacing,
                     titleBase.subtitleTop, titleBase.height], [17, 15.5, 22, -3, 19, 41],
                    "歌名大小: 100% 时歌名 17、副行 15.5、行框 22、两行叠 3,整组高 41")
        let titleDouble = LyricsWindowTitleScale.Metrics(factor: 2)
        expectEqual([titleDouble.titleFontSize, titleDouble.subtitleFontSize, titleDouble.lineHeight, titleDouble.lineSpacing,
                     titleDouble.subtitleTop, titleDouble.height], [34, 31, 44, -6, 38, 82],
                    "歌名大小: 200% 时字、行框、两行的叠量一起翻倍")
        expectEqual(LyricsWindowTitleScale.Metrics(factor: 0.5), titleBase, "歌名大小: 倍数不小于 1")
        let titleTexts = sourceBody("private var trackInfoTexts:", in: window)
        expectEqual(sourceHas(titleTexts, "VStack(alignment: .leading, spacing: metrics.lineSpacing)")
                    && sourceHas(titleTexts, ".font(.system(size: metrics.titleFontSize, weight: .semibold))")
                    && sourceHas(titleTexts, ".font(.system(size: metrics.subtitleFontSize))")
                    && sourceCount(titleTexts, ".frame(height: metrics.lineHeight)") == 2
                    && !sourceHas(titleTexts, ".frame(height: 22)") && !sourceHas(titleTexts, "size: 17"),
                    true, "歌名大小(契约): 歌名、副行的字号、行框、间距都取自同一份尺寸,不写字面量")
        expectEqual(sourceHas(window, "s.$lyricsWindowTitleScalePercent.map(LyricsWindowTitleScale.factor(percent:)).removeDuplicates()\n                .sink { [weak self] in self?.fullTitleScale = $0 }")
                    && sourceHas(window, "LyricsWindowTitleScale.Metrics(factor: titleScaleOverride ?? playback.fullTitleScale)")
                    && sourceBytes(previewStage, contain: ".environment(\\.lyricsWindowTitleScaleOverride, controlScaleDraft.titlePercent.map(LyricsWindowTitleScale.factor(percent:)))"),
                    true, "歌名大小: 真窗口照设置,草稿只经预览的环境值生效")
        expectEqual(sourceHas(appSettings, "lyricsWindowTitleScalePercent = Self.clamped(\n            (defaults.object(forKey: Keys.lyricsWindowTitleScalePercent) as? Double)\n                ?? LyricsWindowTitleScale.defaultPercent,\n            to: LyricsWindowTitleScale.percentRange)")
                    && sourceBytes(settingsView, contain: "LyricsWindowTitleScaleSlider()")
                    && SettingsSearchCatalog.lyricsWindowFullOnlyTitles.contains("歌名大小"),
                    true, "歌名大小: 读盘夹回范围、默认 100%,设置页是滑杆,设置搜索只在完整尺寸")
        let titleHits = SettingsSearchMatcher.ranked(SettingsSearchCatalog.entries, query: "歌名大小", title: { $0.titleKey },
                                                     secondary: { $0.keywords + $0.pathKeys })
        expectEqual(titleHits.first.map { $0.titleKey == "歌名大小" && $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue
                                            && $0.lyricsWindowMini == false },
                    true, "歌名大小: 设置搜索搜得到,命中时预览切到完整尺寸")
        // 网页歌词照同一份尺寸画,左栏整组的高、手机那一行的高跟着变。
        let titleWeb = source("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        let titleRow = sourceBody("private func layoutTitleRow(", in: titleWeb)
        expectEqual(sourceHas(titleRow, "let text = LyricsWindowTitleScale.Metrics(factor: next.titleScale)")
                    && sourceHas(titleRow, "font: .systemFont(ofSize: text.titleFontSize, weight: .semibold)")
                    && sourceHas(titleRow, "font: .systemFont(ofSize: text.subtitleFontSize)")
                    && sourceHas(titleRow, "y: y + text.subtitleTop, width: textWidth, height: text.lineHeight)")
                    && sourceHas(titleRow, "let centerY = y + text.height / 2"),
                    true, "歌名大小(契约): 网页歌词两行的字号、行框、圆钮的竖直中线取自同一份尺寸")
        expectEqual(sourceHas(titleWeb, "titleScale: playback.fullTitleScale))")
                    && sourceHas(titleWeb, "w + 19 + LyricsWindowTitleScale.Metrics(factor: titleScale).height + 19 + 6 + 5 + 13 + 17")
                    && sourceHas(titleWeb, "y += LyricsWindowTitleScale.Metrics(factor: next.titleScale).height + 19")
                    && sourceHas(titleWeb, "let total = titleHeight + 18 + 6 + 5 + 13 + 16 + controlsHeight")
                    && sourceHas(titleWeb, "max(compactCover, LyricsWindowTitleScale.Metrics(factor: titleScale).height)")
                    && sourceHas(titleWeb, "rowTop: (top + (header - titleHeight) / 2).rounded(),"),
                    true, "歌名大小(契约): 网页歌词左栏整组的高、平板那一块、手机顶上那一行都按放大后的两行算")
    }

    // MARK: - 设置页预览照真窗口的外形:系统窗口的圆角、投影和边线(07 章决策 207)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let chrome = source("lyrimuse/UI/SystemWindowChrome.swift")
        let stage = source("lyrimuse/UI/LyricsWindowPreviewStage.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let overlayStage = source("lyrimuse/UI/OverlayEditorStage.swift")
        // 投影只画在窗口外面(挖掉窗口那块,半透明窗口里面不被压暗),随缩放比缩;边线一像素、按窗口内容的不透明度调淡。
        expectEqual(sourceHas(chrome, "shape.fill(Color.black)\n.shadow(color: .black.opacity(chrome.shadowOpacity * opacity),\nradius: chrome.shadowRadius * scale, y: chrome.shadowY * scale)\n.mask(SystemWindowOutsideShape(inner: shape, outset: outset).fill(style: FillStyle(eoFill: true)))")
                    && sourceHas(chrome, "shape.inset(by: -pixel)\n.strokeBorder(Color.black.opacity(chrome.outerEdgeOpacity * opacity), lineWidth: pixel)")
                    && sourceHas(chrome, "let chrome = SystemWindowChrome.of(kind, dark: colorScheme == .dark)"),
                    true, "预览窗口外形: 投影只在窗外、按缩放比缩,外沿暗线一像素,深浅按所在那层的外观取")
        // 歌词窗口预览:圆角是系统窗口的(随缩放比缩),外形挂 SystemWindowChrome,不再自己描一圈灰边;舞台底下按 1:1 的投影留地方。
        let preview = sourceBody("private func preview(scale: CGFloat) -> some View {", in: stage)
        expectEqual(sourceHas(preview, "let shape = RoundedRectangle(cornerRadius: SystemWindowChrome.titledCornerRadius * scale, style: .continuous)")
                    && sourceHas(preview, ".clipShape(shape)")
                    && sourceHas(preview, ".systemWindowChrome(.titled, shape: shape, scale: scale, opacity: windowOpacity)")
                    && sourceHas(preview, ".allowsHitTesting(false)")
                    && !preview.contains("strokeBorder("),
                    true, "歌词窗口预览: 系统窗口的圆角、投影和边线,圆角和投影随缩放比缩")
        expectEqual(sourceHas(sourceBody("private var stage: some View {", in: stage), ".padding(.bottom, Self.shadowRoom)")
                    && sourceHas(sourceBody("private static var shadowRoom: CGFloat {", in: stage),
                                 "SystemWindowChrome.of(.titled, dark: $0).shadowExtentBelow(scale: miniScale)"),
                    true, "歌词窗口预览: 舞台底下给投影留地方,两档、两种外观同一个数(切档不挪位置)")
        // 窗口透明时真窗口没有投影和边线:预览报窗口内容的不透明度,舞台照它调淡。
        expectEqual(sourceHas(window, ".preference(key: LyricsWindowPreviewOpacityKey.self, value: previewMode ? windowContentOpacity : 1)")
                    && sourceHas(sourceBody("private var windowContentOpacity: Double {", in: window), "case .solid:\nreturn alpha(activeBackgroundColorHex)")
                    && sourceHas(stage, ".onPreferenceChange(LyricsWindowPreviewOpacityKey.self) { windowOpacity = $0 }"),
                    true, "歌词窗口预览: 投影和边线按窗口内容的不透明度调淡")
        // 悬浮歌词编辑台:背景开着时挂无边框面板那一套,外形是背景那块圆角卡片(真视图报的 .card,不含透明的按钮槽位);
        // 深浅跟真窗口一样按系统走(挂在 followsSystemAppearance 里面)。
        let canvas = sourceBody("private func canvas(_ live: LyricsOverlayView<OverlayPreviewChrome>, visibleWidth: CGFloat) -> some View {", in: overlayStage)
        let clipped = canvas.range(of: ".clipped()")
        let chromed = canvas.range(of: ".systemWindowChrome(.borderless,")
        let follows = canvas.range(of: ".followsSystemAppearance()")
        expectEqual(clipped != nil && chromed != nil && follows != nil
                    && clipped!.lowerBound < chromed!.lowerBound && chromed!.lowerBound < follows!.lowerBound
                    && sourceHas(canvas, "if let card = contentRowRects[.card] {\nColor.clear\n.frame(width: card.width, height: card.height)\n.systemWindowChrome(.borderless,\nshape: RoundedRectangle(cornerRadius: Self.windowCornerRadius, style: .continuous),\nopacity: windowChromeOpacity)\n.offset(x: card.minX, y: card.minY)")
                    && sourceHas(source("lyrimuse/UI/LyricsOverlayView.swift"), "Color.clear.preference(key: ContentRowRectsPreferenceKey.self,\nvalue: [.card: proxy.frame(in: .named(space))])")
                    && sourceHas(sourceBody("private var windowChromeOpacity: Double {", in: overlayStage),
                                 "guard settings.backgroundIsVisible else { return 0 }\nif settings.overlayBackgroundGlass { return 1 }"),
                    true, "悬浮歌词编辑台: 背景开着时画系统窗口投影和边线(跟着系统深浅,背景关着时没有)")
    }

    // MARK: - 记的那块屏不在时借屏、回来时送回去
    do {
        let both: Set<String> = ["内建", "外接"], builtin: Set<String> = ["内建"]
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: nil, connected: builtin, borrowing: false),
                    .keep, "借屏: 没存过位置不管")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: both, borrowing: false),
                    .keep, "借屏: 记的屏接着、没在借屏 → 不动")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: builtin, borrowing: false),
                    .startBorrowing, "借屏: 记的屏拔掉了 → 开始借屏,之后不写盘")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: builtin, borrowing: true),
                    .keep, "借屏: 已经在借屏、屏还没回来 → 不动")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: both, borrowing: true),
                    .returnHome, "借屏: 记的屏插回来了 → 送回去")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: "外接", windowScreenID: "内建", connected: both,
                                                        userMoved: false),
                    true, "落定期: 记的屏接着、窗口被挪到别的屏 → 送回去")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: "外接", windowScreenID: "外接", connected: both,
                                                        userMoved: false),
                    false, "落定期: 窗口就在记的屏上 → 不动")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: "外接", windowScreenID: "内建", connected: both,
                                                        userMoved: true),
                    false, "落定期: 用户亲手挪的 → 不动")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: "外接", windowScreenID: "内建", connected: builtin,
                                                        userMoved: false),
                    false, "落定期: 记的屏不在 → 交给借屏")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: nil, windowScreenID: "内建", connected: builtin,
                                                        userMoved: false),
                    false, "落定期: 没存过位置不管")
        expectEqual(WindowScreenAffinity.shouldResettle(savedScreenID: "外接", windowScreenID: nil, connected: both,
                                                        userMoved: false),
                    true, "落定期: 窗口所在屏认不出、记的屏接着 → 送回去")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        let restore = sourceBody("private func restorePersistedFrame(_ window: NSWindow) -> Bool", in: source)
        expectEqual(sourceHas(restore, "window.setFrame(frame, display: false)\n settleHome = frame"), true,
                    "落定期(契约): 启动恢复摆好位置就开落定期")
        let persist = sourceBody("private func persistFrame()", in: source)
        expectEqual(sourceHas(persist, "if resettleIfDisplaced(window) { return }\n // 先对账再写"), true,
                    "落定期(契约): 落盘之前先过落定期,被挪走的位置不写盘")
        let manager = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/LyricsManager/LyricsManagerView.swift"),
                                   encoding: .utf8)) ?? ""
        let managerPersist = sourceBody("private func persistFrame()", in: manager)
        expectEqual(sourceHas(managerPersist, "reconcileScreens(window)\n guard !isBorrowingScreen else { return }"), true,
                    "借屏(契约): 歌词管理落盘前同样对账,拔屏时系统搬的位置不写盘")
    }

    // MARK: - 窗口位置恢复
    do {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        expectEqual(WindowFrameFit.clamp(CGRect(x: 100, y: 100, width: 800, height: 600), into: visible),
                    CGRect(x: 100, y: 100, width: 800, height: 600), "窗口位置: 放得下就原样")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 1200, y: 100, width: 800, height: 600), into: visible),
                    CGRect(x: 640, y: 100, width: 800, height: 600), "窗口位置: 右边挂出去 → 推回来贴右缘")
        expectEqual(WindowFrameFit.clamp(CGRect(x: -300, y: -50, width: 800, height: 600), into: visible),
                    CGRect(x: 0, y: 25, width: 800, height: 600), "窗口位置: 左下挂出去 → 贴左缘和可见区底")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 0, y: 0, width: 3000, height: 2000), into: visible),
                    visible, "窗口位置: 比屏幕大(换了小屏)→ 先缩到放得下")
        // 恢复时夹进能待的范围:整屏扣掉菜单栏,Dock 那条算在内(04 章决策 117)。
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let reachable = WindowFrameFit.reachableFrame(screen: screen, visible: CGRect(x: 0, y: 70, width: 1440, height: 805))
        expectEqual(reachable, CGRect(x: 0, y: 0, width: 1440, height: 875), "窗口位置: Dock 在底边时能待的范围含 Dock 那条")
        expectEqual(WindowFrameFit.reachableFrame(screen: screen, visible: CGRect(x: 80, y: 0, width: 1360, height: 875)),
                    reachable, "窗口位置: Dock 在侧边时同样只扣菜单栏")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 1100, y: 10, width: 300, height: 200), into: reachable),
                    CGRect(x: 1100, y: 10, width: 300, height: 200), "窗口位置: 放在 Dock 旁边、低于 Dock 顶边 → 原样")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 1300, y: -40, width: 300, height: 200), into: reachable),
                    CGRect(x: 1140, y: 0, width: 300, height: 200), "窗口位置: 挂出屏幕的部分照样推回来")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 100, y: 800, width: 300, height: 200), into: reachable).maxY, 875,
                    "窗口位置: 顶边不进菜单栏")
        let size = CGSize(width: 420, height: 250), minimum = CGSize(width: 300, height: 110)
        expectEqual(WindowFrameFit.miniSize(saved: nil, defaultSize: size, minimum: minimum, visible: nil), size,
                    "迷你尺寸: 没拖过用默认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 387, height: 359), defaultSize: size,
                                            minimum: minimum, visible: nil),
                    CGSize(width: 387, height: 359), "迷你尺寸: 拖过的尺寸优先")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 0, height: 359), defaultSize: size,
                                            minimum: minimum, visible: nil), size,
                    "迷你尺寸: 存坏的尺寸(宽或高为 0)不认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 200, height: 80), defaultSize: size,
                                            minimum: minimum, visible: nil), minimum,
                    "迷你尺寸: 不小于下限")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 900, height: 700), defaultSize: size,
                                            minimum: minimum, visible: CGSize(width: 800, height: 600)),
                    CGSize(width: 800, height: 600), "迷你尺寸: 不大于屏幕可见区")
        let retired = [CGSize(width: 420, height: 180)]
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 420, height: 180), defaultSize: size,
                                            minimum: minimum, visible: nil, retiredDefaults: retired), size,
                    "迷你尺寸: 存的是旧默认(只挪过窗、没拖过大小)→ 换成现在的默认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 420, height: 181), defaultSize: size,
                                            minimum: minimum, visible: nil, retiredDefaults: retired),
                    CGSize(width: 420, height: 181), "迷你尺寸: 跟旧默认差一点的是用户拖出来的,照用")
    }

    // MARK: - 文字色调
    do {
        expectEqual(LyricsWindowTextColorMode.auto.tone(hasArtworkBackground: true), .white, "文字色: 自动档 + 封面背景 → 白(老行为)")
        expectEqual(LyricsWindowTextColorMode.auto.tone(hasArtworkBackground: false), .systemPrimary, "文字色: 自动档 + 纯色背景 → 跟随系统(老行为)")
        expectEqual(LyricsWindowTextColorMode.light.tone(hasArtworkBackground: false), .white, "文字色: 浅色档钉死白,不看背景")
        expectEqual(LyricsWindowTextColorMode.dark.tone(hasArtworkBackground: true), .dark, "文字色: 深色档钉死深色,不看背景")
        expectEqual(LyricsWindowTextColorMode.custom.tone(hasArtworkBackground: true), .custom, "文字色: 自定义档用用户的颜色")
    }

    // MARK: - AM vibrancy 亮度档
    do {
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0.3, backgroundSaturation: 0.6, minContrast: 0.25), 0.85,
                    "vibrancy: 暗背景对比度够,用基础档")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.7, backgroundSaturation: 0.6, minContrast: 0.25)), 0.95,
                    "vibrancy: 背景亮起来 → 提亮到背景 +0.25")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.75, backgroundSaturation: 0.9, minContrast: 0.25)), 0.97,
                    "vibrancy: 提亮封顶 0.97")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.9, backgroundSaturation: 0.2, minContrast: 0.25)), 0.58,
                    "vibrancy: 近白封面(又亮又淡)→ 唯一压暗分支,背景 −0.32")
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0.9, backgroundSaturation: 0.2, minContrast: nil), 0.85,
                    "vibrancy: 不传最小对比度(控件类)→ 不调")
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0, backgroundSaturation: 0.2, minContrast: 0.25), 0.85,
                    "vibrancy: 背景亮度未知(0)→ 不调")
    }

    // MARK: - Last.fm 喜欢:打在哪个写法上 / 编解码
    do {
        let np = LastfmLove.Target(artist: "寶石Gem", title: "执子之手")
        expectEqual(LastfmLove.resolveTarget(localArtist: "宝石Gem", localTitle: "执子之手", nowPlaying: np, nowPlayingFresh: true),
                    np, "Last.fm 喜欢: nowplaying 新鲜且歌名对得上 → 用上送的写法")
        expectEqual(LastfmLove.resolveTarget(localArtist: "宝石Gem", localTitle: " 执子之手 ", nowPlaying: LastfmLove.Target(artist: "寶石Gem", title: "執子之手"),
                                    nowPlayingFresh: true),
                    LastfmLove.Target(artist: "宝石Gem", title: "执子之手"),
                    "Last.fm 喜欢: 歌名对不上(繁简不同)→ 退回本机写法(已知边界)")
        expectEqual(LastfmLove.resolveTarget(localArtist: "A", localTitle: "Song", nowPlaying: LastfmLove.Target(artist: "B", title: "song"),
                                    nowPlayingFresh: false),
                    LastfmLove.Target(artist: "A", title: "Song"), "Last.fm 喜欢: nowplaying 不新鲜(停播残影)→ 不用")
        expectEqual(LastfmLove.resolveTarget(localArtist: "A", localTitle: "Song", nowPlaying: LastfmLove.Target(artist: "", title: "Song"),
                                    nowPlayingFresh: true),
                    LastfmLove.Target(artist: "A", title: "Song"), "Last.fm 喜欢: nowplaying 歌手为空 → 不用")
        expectEqual(LastfmLove.resolveTarget(localArtist: "A", localTitle: "SONG ", nowPlaying: LastfmLove.Target(artist: "A & B", title: "song"),
                                    nowPlayingFresh: true),
                    LastfmLove.Target(artist: "A & B", title: "song"), "Last.fm 喜欢: 大小写 / 首尾空白不算差异")
        expectEqual(LastfmLove.resolveTarget(localArtist: "", localTitle: "Song", nowPlaying: nil, nowPlayingFresh: false), nil,
                    "Last.fm 喜欢: 本机歌手为空 → 没有目标")
        expectEqual(LastfmLove.formBody(["track": "夜曲+窃爱 (Live)", "artist": "A B", "method": "track.love"]),
                    "artist=A%20B&method=track.love&track=%E5%A4%9C%E6%9B%B2%2B%E7%AA%83%E7%88%B1%20%28Live%29",
                    "Last.fm 喜欢: 表单体键按字母序、+ 编成 %2B(不是空格)、不做读接口那种双重转义")
        expectEqual(LastfmLove.parseUserLoved(["track": ["userloved": "1"]]), true, "Last.fm 喜欢: userloved \"1\"")
        expectEqual(LastfmLove.parseUserLoved(["track": ["userloved": "0"]]), false, "Last.fm 喜欢: userloved \"0\"")
        expectEqual(LastfmLove.parseUserLoved(["track": ["userloved": 1]]), true, "Last.fm 喜欢: 数字形态也认")
        expectEqual(LastfmLove.parseUserLoved(["error": 6, "message": "Track not found"]), false,
                    "Last.fm 喜欢: error 6(没收录)算没喜欢")
        expectEqual(LastfmLove.parseUserLoved(["error": 29]), nil, "Last.fm 喜欢: 其它错误 → 没读到")
        expectEqual(LastfmLove.parseUserLoved(["track": ["name": "x"]]), nil, "Last.fm 喜欢: 缺字段 → 没读到")
        expectEqual(LastfmLove.writeSucceeded([:]), true, "Last.fm 喜欢: 写成功是空对象")
        expectEqual(LastfmLove.writeSucceeded(["error": 9, "message": "Invalid session key"]), false,
                    "Last.fm 喜欢: HTTP 200 带 error 也是失败")

        // 喜欢列表(最近记录每行的心)。
        expectEqual(LastfmLove.lovedKey(artist: " Taylor Swift ", title: "Love Story"),
                    LastfmLove.lovedKey(artist: "taylor swift", title: "LOVE STORY"), "喜欢列表: 大小写 / 首尾空白不算差异")
        expectEqual(LastfmLove.lovedKey(artist: "A", title: "Song") != LastfmLove.lovedKey(artist: "A", title: "Song (Live)"), true,
                    "喜欢列表: 版本后缀不同就是另一首")
        expectEqual(LastfmLove.lovedKey(artist: "", title: "Song"), nil, "喜欢列表: 空歌手没有键")
        let page = LastfmLove.parseLovedTracksPage(["lovedtracks": [
            "track": [["name": "Love Story", "artist": ["name": "Taylor Swift"]],
                      ["name": "", "artist": ["name": "X"]]],
            "@attr": ["totalPages": "3", "total": "2001"]]])
        expectEqual(page?.targets, [LastfmLove.Target(artist: "Taylor Swift", title: "Love Story")],
                    "喜欢列表: 歌手读 artist.name,空歌名丢掉")
        expectEqual(page?.totalPages, 3, "喜欢列表: 总页数读 @attr.totalPages 字符串")
        expectEqual(LastfmLove.parseLovedTracksPage(["lovedtracks": [
            "track": ["name": "Only", "artist": ["name": "One"]], "@attr": ["totalPages": "1"]]])?.targets,
                    [LastfmLove.Target(artist: "One", title: "Only")], "喜欢列表: 只有一首时 track 是对象也认")
        expectEqual(LastfmLove.parseLovedTracksPage(["lovedtracks": ["track": [], "@attr": ["totalPages": "0", "total": "0"]]])?.targets.isEmpty,
                    true, "喜欢列表: 一首都没有 → 空列表(不是没读到)")
        expectEqual(LastfmLove.parseLovedTracksPage(["lovedtracks": ["track": [], "@attr": ["totalPages": "0"]]])?.totalPages, 1,
                    "喜欢列表: 总页数至少 1")
        expectEqual(LastfmLove.parseLovedTracksPage(["error": 6, "message": "User not found"]) == nil, true,
                    "喜欢列表: API 错误 → 没读到")
        // 合并:拉取先于写落地发出 / 读接口还没跟上时,窗口内以本机为准。
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let m1 = LastfmLove.mergeLoved(fetched: ["a\nx"], overrides: ["b\ny": .init(loved: true, at: t0)],
                              now: t0.addingTimeInterval(5), window: 600)
        expectEqual(m1.keys, ["a\nx", "b\ny"], "喜欢列表合并: 刚点的喜欢不被旧列表盖掉")
        let m2 = LastfmLove.mergeLoved(fetched: ["a\nx"], overrides: ["a\nx": .init(loved: false, at: t0)],
                              now: t0.addingTimeInterval(5), window: 600)
        expectEqual(m2.keys.isEmpty, true, "喜欢列表合并: 刚取消的不被旧列表加回来")
        let m3 = LastfmLove.mergeLoved(fetched: [], overrides: ["b\ny": .init(loved: true, at: t0)],
                              now: t0.addingTimeInterval(601), window: 600)
        expectEqual(m3.keys.isEmpty && m3.overrides.isEmpty, true, "喜欢列表合并: 过了窗口以服务端为准、本机记录丢掉")
        expectEqual(m1.overrides.count, 1, "喜欢列表合并: 窗口内的本机记录留着")
    }

    // MARK: - 迷你顶部信息宽度(窗口宽度的百分比)
    do {
        expectEqual(LyricsWindowMiniHeaderWidth.percentRange, 40...100, "迷你顶部宽度: 范围 40%…100%")
        expectEqual(LyricsWindowMiniHeaderWidth.percentStep, 5, "迷你顶部宽度: 步长 5%")
        expectEqual(LyricsWindowMiniHeaderWidth.percentRange.contains(LyricsWindowMiniHeaderWidth.defaultPercent), true, "迷你顶部宽度: 默认值在范围里")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: 420, percent: LyricsWindowMiniHeaderWidth.defaultPercent), 273, "迷你顶部宽度: 默认 65% × 420 = 273pt")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: 420, percent: 100), 420, "迷你顶部宽度: 100% = 整窗宽")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: 600, percent: 50), 300, "迷你顶部宽度: 跟着窗口宽度走")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: 420, percent: 10), 168, "迷你顶部宽度: 存坏的过小值按 40% 算")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: 420, percent: 150), 420, "迷你顶部宽度: 越界的过大值按 100% 算")
        expectEqual(LyricsWindowMiniHeaderWidth.width(windowWidth: -5, percent: 65), 0, "迷你顶部宽度: 量到负宽时给 0,不给负数 frame")
    }

    // MARK: - 「设置 › 打开」按预览的形态开窗:请求只认刚发出的
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let request = LyricsWindowFormRequest(mini: true, issuedAt: t0)
        expectEqual(LyricsWindowFormRequest.lifetime, 3, "开窗形态请求: 有效期 3 秒")
        expectEqual(request.isFresh(now: t0), true, "开窗形态请求: 刚发出的算数")
        expectEqual(request.isFresh(now: t0.addingTimeInterval(3)), true, "开窗形态请求: 3 秒整还算数")
        expectEqual(request.isFresh(now: t0.addingTimeInterval(3.1)), false,
                    "开窗形态请求: 过了 3 秒不算(那次没开成,之后别的入口打开不该被它带成迷你)")
        expectEqual(request.isFresh(now: t0.addingTimeInterval(-1)), false, "开窗形态请求: 时钟往回拨过也不算")
    }

    // MARK: - 迷你顶部信息高度(窗口高度的百分比,内容等比缩放)
    do {
        func r3(_ v: CGFloat) -> Double { (Double(v) * 1000).rounded() / 1000 }
        expectEqual(LyricsWindowMiniHeaderSize.percentRange, 8...25, "迷你顶部高度: 范围 8%…25%")
        expectEqual(LyricsWindowMiniHeaderSize.percentStep, 1, "迷你顶部高度: 步长 1%")
        expectEqual(LyricsWindowMiniHeaderSize.percentRange.contains(LyricsWindowMiniHeaderSize.defaultPercent), true, "迷你顶部高度: 默认值在范围里")
        expectEqual(r3(LyricsWindowMiniHeaderSize.referenceHeight), 44.9, "迷你顶部高度: 基准 = (12+11+10)×1.3 + 两道行距")
        expectEqual(abs(LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: LyricsWindowMiniHeaderSize.defaultPercent) - 1) < 0.01, true,
                    "迷你顶部高度: 默认 14% 在默认 320 高的窗口里倍率约 1(跟没有这颗设置时一样大)")
        expectEqual(r3(LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 25)), r3(320 * 0.25 / LyricsWindowMiniHeaderSize.referenceHeight),
                    "迷你顶部高度: 倍率 = 窗口高度 × 百分比 ÷ 基准高度")
        expectEqual(LyricsWindowMiniHeaderSize.scale(windowHeight: 640, percent: 14) > LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 14), true,
                    "迷你顶部高度: 窗口拖高,顶部信息跟着变大")
        expectEqual(LyricsWindowMiniHeaderSize.scale(windowHeight: 110, percent: 8), 0.8, "迷你顶部高度: 窗口再矮也不小于 0.8 倍")
        expectEqual(LyricsWindowMiniHeaderSize.scale(windowHeight: 5000, percent: 25), 3, "迷你顶部高度: 窗口再高也不超过 3 倍")
        expectEqual(LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 1), LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 8),
                    "迷你顶部高度: 存坏的过小值按 8% 算")
        expectEqual(LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 90), LyricsWindowMiniHeaderSize.scale(windowHeight: 320, percent: 25),
                    "迷你顶部高度: 越界的过大值按 25% 算")
    }

    // MARK: - 迷你顶部显示项
    do {
        expectEqual(LyricsWindowMiniHeaderFields.default.visibleValues(title: "歌", artist: "人", album: "专辑"), ["歌", "人"],
                    "迷你顶部: 默认歌名 + 歌手")
        expectEqual(LyricsWindowMiniHeaderFields([.album, .title]).visibleValues(title: "歌", artist: "人", album: "专辑"), ["歌", "专辑"],
                    "迷你顶部: 顺序固定 歌名 → 歌手 → 专辑,跟选择顺序无关")
        expectEqual(LyricsWindowMiniHeaderFields([.title, .artist, .album]).visibleValues(title: "歌", artist: "人", album: "  "), ["歌", "人"],
                    "迷你顶部: 选了但值为空白的那项跳过(不画「歌 - 」尾巴)")
        expectEqual(LyricsWindowMiniHeaderFields([]).visibleValues(title: "歌", artist: "人", album: "专辑"), [], "迷你顶部: 全关就是空")
        expectEqual(LyricsWindowMiniHeaderFields([.title, .artist, .album]).visibleParts(title: "歌", artist: " 人 ", album: "专辑"),
                    [.init(field: .title, value: "歌"), .init(field: .artist, value: "人"), .init(field: .album, value: "专辑")],
                    "迷你顶部: 分段带上字段类型(歌手 / 专辑各自接看简介的点击),值同 visibleValues 一样收空白")
        expectEqual(LyricsWindowMiniHeaderFields([.artist, .album]).visibleParts(title: "歌", artist: "人", album: "").map(\.field), [.artist],
                    "迷你顶部: 空的那项连段一起跳过")
        expectEqual(LyricsWindowMiniHeaderFields.default.visibleValues(title: " 歌 ", artist: "人", album: ""), ["歌", "人"],
                    "迷你顶部: 首尾空白去掉")
    }

    // MARK: - 进度外推(逐字填色 / 进度条 / 间奏点共用的时间基准)
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func anchor(progress: Int = 10_000, rate: Double = 1, ts: Int? = nil, age: Int? = nil,
                    duration: Int = 200_000) -> ProgressAnchor {
            ProgressAnchor(durationMs: duration, progressMs: progress, rate: rate, progressTs: ts,
                           baseAgeMs: age, fetchedAt: t0)
        }
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(2)), 12_000,
                    "进度外推: 锚点年龄 + 本机走过的时间 × 倍速")
        expectEqual(anchor(age: 500).extrapolatedPositionMs(now: t0.addingTimeInterval(1)), 11_500,
                    "进度外推: 服务器给的锚点年龄要加上")
        expectEqual(anchor(rate: 2, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(1)), 12_000,
                    "进度外推: 倍速 2")
        expectEqual(anchor(rate: 0, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(5)), 10_000,
                    "进度外推: 暂停(倍速 0)不动")
        let tsMs = Int(t0.timeIntervalSince1970 * 1000)
        expectEqual(anchor(ts: tsMs).extrapolatedPositionMs(now: t0.addingTimeInterval(3)), 13_000,
                    "进度外推: 没有锚点年龄时退回服务器时间戳")
        expectEqual(anchor().extrapolatedPositionMs(now: t0.addingTimeInterval(3)), 10_000,
                    "进度外推: 年龄和时间戳都没有 → 不外推")
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(91)), 101_000,
                    "进度外推: 不限龄(锚点放了 91s 照常外推,不回跳)")
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(-2)), 10_000,
                    "进度外推: 本机时钟倒退(年龄为负)不往回走")
        expectEqual(anchor(progress: 199_000, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(5)), 200_000,
                    "进度外推: 不超过曲长")
    }

    // ---- 输出设备:跟着系统切换走、列表只由监听刷新(源码契约) ----
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let audio = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/AudioOutputDevices.swift"),
                                 encoding: .utf8)) ?? ""
        let view = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                encoding: .utf8)) ?? ""
        expectEqual(audio.isEmpty || view.isEmpty, false, "输出设备(契约): 读到两份源码")
        expectEqual(audio.contains("for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {")
                    && audio.contains("AudioObjectAddPropertyListenerBlock("), true,
                    "输出设备(契约): 监听默认输出与设备增减,控制中心 / AirPods 自动接管时输出键跟着变")
        expectEqual(audio.contains("guard hasOutputStreams(id), !isHidden(id), canBeDefaultOutput(id),"), true,
                    "输出设备(契约): 隐藏设备与不能当默认输出的设备不进列表")
        expectEqual(view.contains("AudioOutputDeviceManager.outputDevices()"), false,
                    "输出设备(契约): 歌词窗口不在渲染时现枚举设备,只读 AudioOutputMonitor")
        expectEqual(sourceHas(view, "output.isExternal\n                                    ? AnyShapeStyle(Color.red)"), true,
                    "输出设备(契约): 输出键染红读监听结果")
        expectEqual(view.contains("output.select(device.id) { ok in if ok { close() } }"), true,
                    "输出设备(契约): 切换失败不关面板")
    }

    // ---- 窗内自绘浮层落在窗口里(输出面板、「⋯」菜单那一族) ----
    do {
        // 输出键离窗口右缘约 210pt,面板首选从键左边 16pt 起、宽 240:原样摆右缘伸出窗口 4pt。
        for width in [520.0, 1020.0] {
            let frame = P.frame(preferred: CGPoint(x: width - 226, y: 58), size: CGSize(width: 240, height: 76),
                                bounds: CGRect(x: 0, y: 0, width: width, height: 480))
            expectEqual(frame.maxX, width - P.margin, "浮层落点: 宽 \(Int(width)) 的窗里输出面板右缘推回窗内、离边 8")
            expectEqual(frame.minY, 58, "浮层落点: 宽 \(Int(width)) 的窗里输出面板纵向不动")
        }
        expectEqual(P.frame(preferred: CGPoint(x: 120, y: 58), size: CGSize(width: 240, height: 76),
                            bounds: CGRect(x: 0, y: 0, width: 1020, height: 660)).origin, CGPoint(x: 120, y: 58),
                    "浮层落点: 放得下就照首选位置")
        // 设备名很长:宽度先收到 窗宽 − 16,再贴左边距。
        let long = P.maxLength(container: 520)
        expectEqual(long, 504, "浮层落点: 最大宽度 = 窗宽减两侧边距")
        expectEqual(P.frame(preferred: CGPoint(x: 294, y: 58), size: CGSize(width: long, height: 76),
                            bounds: CGRect(x: 0, y: 0, width: 520, height: 480)).minX, 8, "浮层落点: 收满宽的面板贴左边距")
        // 向上长的面板(「⋯」那一族):可以伸进内容区上面那截标题栏(顶部 safe area 32),再往上才往下推。
        let titled = CGRect(x: 0, y: -32, width: 640, height: 512)
        expectEqual(P.frame(preferred: CGPoint(x: 216, y: -24), size: CGSize(width: 200, height: 316),
                            bounds: titled).minY, -24, "浮层落点: 伸进标题栏那一截照首选")
        expectEqual(P.frame(preferred: CGPoint(x: 216, y: -100), size: CGSize(width: 200, height: 400),
                            bounds: titled).minY, -24, "浮层落点: 上缘不出窗口(离窗口上缘 8)")
        expectEqual(P.maxLength(container: 10), 0, "浮层落点: 容器比两侧边距还窄时最大宽度是 0")

        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                encoding: .utf8)) ?? ""
        expectEqual(view.isEmpty, false, "浮层落点(契约): 读到源码")
        expectEqual(sourceHas(view, "FloatingPanelLayout(x: r.minX - 16, y: buttonBottom + 8, grows: .bottom) { outputDevicePanel"), true,
                    "浮层落点(契约): 输出面板经 FloatingPanelLayout 摆,出了窗口往回推")
        let anchored = sourceBody("private func anchoredPanel<Panel: View>(", in: view)
        expectEqual(sourceHas(anchored, "FloatingPanelDismissCatcher(dismiss) FloatingPanelLayout(x: x, y: y, grows: .top, topInset: topInset) {")
                        ? view.components(separatedBy: "anchoredPanel(x: x, y: y, topInset: topInset, dismiss:").count - 1 : 0, 4,
                    "浮层落点(契约): 「⋯」菜单、简介、专辑简介、你的常听四块都经 FloatingPanelLayout 摆")
        expectEqual(view.contains(".padding(.leading, anchor.maxX)") || view.contains(".padding(.leading, max(8, r.minX - 16))"), false,
                    "浮层落点(契约): 这几块面板不再按锚点直接 padding(那样不夹进窗口)")
        let layoutBody = sourceBody("private struct FloatingPanelLayout: Layout", in: view)
        expectEqual([P.width(ideal: 300, needed: 300, container: 641), P.width(ideal: 300, needed: 425, container: 641), P.width(ideal: 300, needed: 900, container: 641)],
                    [300, 425, 625], "浮层落点: 里面比理想宽放得宽时按实际的宽摆,再宽也不超过窗口")
        expectEqual(layoutBody.contains("FloatingPanelPlacement.width(ideal: size.width, needed: needed, container: bounds.width)"), true,
                    "浮层落点(契约): 摆之前按理想宽再量一次实际多宽")
        expectEqual(layoutBody.contains("FloatingPanelPlacement.frame(") && layoutBody.contains("FloatingPanelPlacement.maxLength("), true,
                    "浮层落点(契约): FloatingPanelLayout 收宽、夹位置都走 FloatingPanelPlacement")
        expectEqual(view.contains("moreMenuPanels(anchor: rect, topInset: geo.safeAreaInsets.top)"), true,
                    "浮层落点(契约): 向上长的四块把顶部 safe area 算进窗口,不被压到「⋯」按钮上")
        // 点外面关:六块浮层都垫同一层捕手,它认激活窗口的那一下(App 不在前台时第一下点外面就关)。
        for state in ["showsMoreMenu = false", "showsInfoPanel = false", "editorialPanel = nil", "showsChartsPanel = false",
                      "showsTranslationMenu = false", "showsOutputMenu = false"] {
            expectEqual(view.contains("FloatingPanelDismissCatcher { \(state) }") || view.contains("dismiss: { \(state) }) {"), true,
                        "浮层点外面关(契约): \(state) 那块垫 FloatingPanelDismissCatcher")
        }
        expectEqual(view.contains("Color.black.opacity(0.001)"), false,
                    "浮层点外面关(契约): 不再用 Color + onTapGesture 当捕手(收不到激活窗口的那一下)")
        let catcherBody = sourceBody("private struct FloatingPanelDismissCatcher: NSViewRepresentable", in: view)
        expectEqual(sourceHas(catcherBody, "override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }")
                    && sourceHas(catcherBody, "override func mouseDown(with event: NSEvent) { press() }"), true,
                    "浮层点外面关(契约): 捕手认第一下点击、按下就关")
    }

    // ---- 窗口控制器的收尾与窗口不可见时停表(源码契约) ----
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                encoding: .utf8)) ?? ""
        let monitor = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/UI/WindowCoverageMonitor.swift"),
                                   encoding: .utf8)) ?? ""
        // LyricsWindowController 里每个 `private var xxxObserver: NSObjectProtocol?` 都要出现在 deinit 那张摘除表里。
        let controller = view.components(separatedBy: "private final class LyricsWindowController").dropFirst().first
            .flatMap { $0.components(separatedBy: "\nprivate struct LyricsWindowCapture").first } ?? ""
        let declared = controller.matches(of: #/private var (\w+Observer): NSObjectProtocol\?/#).map { String($0.1) }
        let deinitBody = controller.components(separatedBy: "deinit {").dropFirst().first ?? ""
        let removeList = deinitBody.components(separatedBy: "].compactMap").first ?? ""
        expectEqual(declared.count >= 10, true, "窗口收尾(契约): 扫到了控制器里的观察者声明(\(declared.count) 个)")
        expectEqual(declared.filter { !removeList.contains($0) }, [],
                    "窗口收尾(契约): attach 挂的观察者 deinit 都要摘掉")
        expectEqual(view.contains("if window.isVisible { restoreAfterReopen(window) }")
                    && sourceHas(view, "guard win.isVisible else { return }\n                self?.restoreAfterReopen(win)")
                    && sourceHas(view, "private func restoreAfterReopen(_ window: NSWindow) { if coverageMonitor == nil { startCoverageMonitor(window) reconcileScreens(window) } }"),
                    true, "窗口收尾(契约): 同一扇窗关了再开(attach 不一定再走),遮挡检测要补回、屏幕补对一次账;菜单项系统自己会加回,别再加")
        expectEqual(monitor.contains("deinit {") && monitor.contains("timer?.invalidate()"), true,
                    "窗口收尾(契约): 遮挡检测被放手时自己停表")
        expectEqual(view.contains("if let anchor, isVisible {")
                    && view.contains("isVisible: windowController.isSurfaceVisible,"), true,
                    "进度条(契约): 窗口面看不见时停掉每秒一次的推进")
        // 设置窗口(与「歌词管理」窗口)的可见性同样要过「几乎整扇被盖住」这一关,不能只看 occlusionState
        let surface = (try? String(contentsOf: sourcesRoot.appendingPathComponent("lyrimuse/UI/PreviewHostVisibility.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(surface.contains("coverageMonitor = WindowCoverageMonitor(window: window)"), true,
                    "设置窗口可见性(契约): 接上窗口时挂遮挡检测")
        expectEqual(surface.contains("let visible = debugOverride ?? (occlusionVisible && !coveredByOthers)"), true,
                    "设置窗口可见性(契约): 系统报可见、且没被整扇盖住才算看得见(只有 debug 深链能盖过它)")
    }
    // 右下箭头菜单里的动态封面开关(07 章决策 223):拨的是设置里那个总开关(PlaybackCoordinator 订阅着、当场重算),
    // 左栏封面卡在就摆、不看这首有没有动态封面;胶囊本身仍是三颗;深链跟点那一项走同一处。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let actions = source("lyrimuse/UI/LyricsWindowActions.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let debug = source("lyrimuse/Settings/DebugDeepLinks.swift")
        let coordinator = source("lyrimuse/PlaybackCoordinator.swift")
        expectEqual(sourceHas(sourceBody("static func set(_ on: Bool)", in: actions), "AppSettings.shared.motionCoverEnabled = on")
                    && sourceHas(actions, "Button { LyricsWindowMotionCover.toggle() } label:")
                    && sourceHas(actions, "Image(systemName: on ? \"livephoto\" : \"livephoto.slash\")")
                    && sourceHas(actions, "let label = on ? L10n.t(\"关闭动态封面\") : L10n.t(\"开启动态封面\")"), true,
                    "动态封面开关(接法): 写设置里的总开关,开 / 关换符号,悬停提示说点了会怎样")
        let capsuleRow = sourceBody("HStack(spacing: 2) {", in: actions)
        expectEqual(sourceHas(sourceBody("private var menuPanel: some View", in: actions),
                              "if showsMotionCover {\n                LyricsWindowMotionCoverSlot(")
                    && !capsuleRow.contains("LyricsWindowMotionCoverSlot")
                    && sourceHas(window, "showsMotionCover: showPlayerPane)"), true,
                    "动态封面开关(接法): 只在左栏封面卡在时摆,摆在箭头弹出的小菜单里,胶囊本身不多一颗")
        expectEqual(sourceHas(debug, "if let on { LyricsWindowMotionCover.set(on) } else { LyricsWindowMotionCover.toggle() }")
                    && sourceHas(coordinator, "settings.$motionCoverEnabled\n                .dropFirst()\n                .sink { [weak self] enabled in self?.refreshMotionCover(enabled: enabled) }"), true,
                    "动态封面开关(接法): debug/motion-cover 跟点那一格同一处;关掉当场重算、退回静态封面")
    }
    // 快捷键回声能不能落到歌词窗口(07 章决策 132):完整那扇和迷你面板各报各的、关窗只撤自己那一条。共用一个布尔、
    // 关窗就清的话,形态交接时旧窗后关会把新窗刚报的「看得见」抹掉。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let actions = source("lyrimuse/UI/LyricsWindowActions.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(actions.contains("private static let visibleOwners = NSHashTable<AnyObject>.weakObjects()")
                    && actions.contains("static var visible: Bool { !visibleOwners.allObjects.isEmpty }"), true,
                    "快捷键回声面(契约): 按 controller 记谁看得见,controller 放掉了自动不算")
        expectEqual(window.contains("LyricsWindowHintSurface.report(visible, from: self)")
                    && window.contains("LyricsWindowHintSurface.report(false, from: self)")
                    && !window.contains("LyricsWindowHintSurface.visible ="), true,
                    "快捷键回声面(契约): 可见性变化报自己那一条、关窗只撤自己那一条")
    }
    // 「搜索歌词…」不挂在歌词窗口上:跟悬浮窗 ⚙ 那几个入口开同一扇独立窗口,尺寸、采纳后的行为只有一份。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let window = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"),
                                  encoding: .utf8)) ?? ""
        // 「搜索歌词…」开悬浮窗 ⚙ 那几个入口同一扇独立窗口,不在歌词窗口上另挂 sheet(11 章决策 130)。
        expectEqual(sourceHas(window, "private func openLyricsSearch() {\n        AppActions.shared.openLyricsQuickSearch?()\n    }")
                    && !window.contains(".sheet(item:") && !window.contains("LyricsSearchSheet("),
                    true, "搜索歌词(契约): 开「搜索歌词…」独立窗口,歌词窗口不另挂 sheet")
    }
    // ---- HDR 高亮(LyricsWindowHDR,07 章决策 165) ----
    do {
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let boosted = LyricsWindowHDR.boosted(white)
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let parts = (boosted.converted(to: linear, intent: .defaultIntent, options: nil)?.components ?? []).map { ($0 * 100).rounded() / 100 }
        expectEqual(parts, [LyricsWindowHDR.gain, LyricsWindowHDR.gain, LyricsWindowHDR.gain, 1], "HDR 高亮: 三个通道一起乘倍数,透明度不动")
        expectEqual(LyricsWindowHDR.exceedsStandardRange(white), false, "HDR 高亮: 普通白不算超过")
        expectEqual(LyricsWindowHDR.exceedsStandardRange(boosted), true, "HDR 高亮: 提亮后的白超过普通白,那几层要声明扩展范围")
        expectEqual(LyricsWindowHDR.boosted(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.4)).alpha, 0.4, "HDR 高亮: 透明度不跟着乘")
        expectEqual(LyricsWindowHDR.exceedsStandardRange(LyricsWindowHDR.boosted(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))), false,
                    "HDR 高亮: 深色乘了倍数还在普通范围里,不声明扩展范围(浅色背景上本来就不起作用)")
        let red = CGColor(srgbRed: 252.0 / 255, green: 60.0 / 255, blue: 68.0 / 255, alpha: 1)
        expectEqual(LyricsWindowHDR.boosted(red) === red || LyricsWindowHDR.boosted(red) == red, true,
                    "HDR 高亮: 带颜色的已唱色(自定义 / 跟随封面)不提亮,没有余量的屏幕上各通道截断会偏色")
        expectEqual(LyricsWindowHDR.exceedsStandardRange(LyricsWindowHDR.boosted(CGColor(srgbRed: 0.92, green: 0.92, blue: 0.95, alpha: 1))), true,
                    "HDR 高亮: 略带冷暖的浅灰白仍算不带颜色,照样提亮")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let rows = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let appSettings = source("lyrimuse/Settings/AppSettings.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        expectEqual(sourceBytes(appSettings, contain: "lyricsWindowHDRHighlight = (defaults.object(forKey: Keys.lyricsWindowHDRHighlight) as? Bool) ?? false"),
                    true, "HDR 高亮: 没存过时默认关")
        expectEqual(sourceBytes(window, contain: "s.$lyricsWindowHDRHighlight.removeDuplicates().sink { [weak self] in self?.fullHDRHighlight = $0 }")
                    && sourceBytes(window, contain: "hdrHighlight: !showsMiniLayout && playback.fullHDRHighlight"),
                    true, "HDR 高亮: 只在完整尺寸开,改了样式就重建,切换当场生效")
        expectEqual(sourceBytes(rows, contain: "self.activeText = style.hdrHighlight ? LyricsWindowHDR.boosted(activeText) : activeText")
                    && sourceHas(rows, "if LyricsWindowHDR.exceedsStandardRange(plan.activeSung) {\n            for layer in [container, fill, gradient] { Self.allowExtendedRange(layer) }"),
                    true, "HDR 高亮: 只提亮当前行已唱那一端,颜色超过普通白的那几层才声明扩展范围")
        expectEqual(sourceHas(rows, "if #available(macOS 26.0, *) { preferHighDynamicRange(layer) }")
                    && sourceHas(rows, "@available(macOS 26.0, *)\n    @inline(never)\n    private static func preferHighDynamicRange(_ layer: CALayer) {\n        layer.preferredDynamicRange = .high"),
                    true, "HDR 高亮: macOS 26 才有的 CADynamicRange.high 只在不内联的函数里读,优化器提不到版本判断之前")
        expectEqual(sourceBytes(settingsView, contain: "hdrHighlight: $settings.lyricsWindowHDRHighlight,"),
                    true, "HDR 高亮: 设置页只有完整尺寸那一支传这颗开关")
    }

    // ---- 歌词窗口审计的修复(07 章决策 167) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let dots = source("lyrimuse/UI/LyricsGapDots.swift")
        let morph = source("lyrimuse/UI/LyricsWindowFormMorph.swift")
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceBytes(window, contain: "var lyricsClockRunning: Bool { isPlayingNow && !(anchor?.isFrozen ?? false) }")
                    && sourceBytes(window, contain: "isPlaying: playback.lyricsClockRunning, surfaceVisible: windowController.isSurfaceVisible,")
                    && sourceBytes(window, contain: "isPlaying: playback.lyricsClockRunning && windowController.isSurfaceVisible,")
                    && !sourceBytes(list, contain: "s.rate > 0"),
                    true, "暂停回跳: 锚点冻住时图层版逐字和间奏三点按停着画;别拿速率 0 判冻住(没报速率时也是 0)")
        let playbackSource = source("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playbackSource, "baseAgeMs: nil,\n            fetchedAt: now,\n            isFrozen: true)"), true,
                    "暂停回跳: 暂停通知冻住外推的那份锚点带上 isFrozen")
        expectEqual(sourceBytes(dots, contain: "fade.duration = remainingMs / 1000 / rate")
                    && sourceBytes(dots, contain: "size.duration = remainingMs / 1000 / rate")
                    && sourceBytes(dots, contain: "let predicted = at.posMs + (CACurrentMediaTime() - at.media) * 1000 * at.rate"),
                    true, "间奏三点: 动画时长和对表都按播放速率换算")
        expectEqual(sourceHas(dots, "deinit {\n        resyncTimer?.invalidate()"), true,
                    "间奏三点: 整棵视图直接释放(离屏渲染)时对表计时器也停")
        expectEqual(sourceHas(list, "guard old?.opacity != opacity || old?.blur != blur else {\n                depthTargets[i]?.hovered = hovered"),
                    true, "景深: 透明度、模糊都没变时也写回悬停标记,换句不误走悬停那条曲线")
        expectEqual(sourceBytes(list, contain: "CATransaction.setCompletionBlock { [weak layer] in")
                    && sourceBytes(list, contain: "layer.animation(forKey: Self.depthAnimationKey + \"filters.blur.inputRadius\") == nil"),
                    true, "景深: 模糊对焦到 0 收尾后摘掉滤镜,不再每帧走离屏")
        expectEqual(sourceHas(morph, "destination.level = levelAfterMorph ?? wanted ?? level\n            levelAfterMorph = nil\n            destination.orderFrontRegardless()"),
                    true, "形态切换: 首张截图没截到、放弃动画时也把压到桌面以下的那扇还回层级")
        expectEqual(sourceBytes(morph, contain: "        destination.level = levelAfterMorph ?? wanted ?? destinationLevel\n        // 迷你面板不当 main")
                    && !sourceBytes(morph, contain: "if destination.isVisible {\n            destination.level"),
                    true, "形态切换: 落地时目标窗口被规则藏起也还层级,下次摆出来不在桌面以下")
        expectEqual(sourceBytes(window, contain: "track(p.$currentLyricsOffsetMs) { _ in 0 }.removeDuplicates().sink { [weak self] in self?.lyricsOffsetMs = $0 }")
                    && sourceBytes(window, contain: "offsetMs: playback.lyricsOffsetMs)")
                    && !sourceBytes(window, contain: "offsetMs: PlaybackCoordinator.shared.currentLyricsOffsetMs"),
                    true, "歌词偏移: 订阅合起来那份偏移,只改全局 / 播放器那档时逐字时间基准也重算")
        expectEqual(sourceBytes(window, contain: "_logChanges"), false, "主 body 不留 SwiftUI 诊断探针")
    }

    // ---- 歌词窗口第三轮审计的修复(07 章决策 179) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let window = source("lyrimuse/UI/LyricsWindowView.swift")
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let dots = source("lyrimuse/UI/LyricsGapDots.swift")
        let notch = notchCardSource { source("lyrimuse/UI/" + $0) }
        let runner = source("lyrimuse/Settings/LyrimuseActionRunner.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        let appSettings = source("lyrimuse/Settings/AppSettings.swift")
        let menu = source("lyrimuse/UI/LyricsMoreMenuModel.swift")

        expectEqual(window.components(separatedBy: "isPlaying: playback.lyricsClockRunning, isVisible: windowController.isSurfaceVisible,").count - 1, 2,
                    "间奏三点: 迷你那一格和完整列表那一行都按「在播且锚点没冻」判在不在跑")
        expectEqual(window.components(separatedBy: "rate: playback.anchor?.rate ?? 1,").count - 1 == 2
                    && sourceBytes(dots, contain: "running: isPlaying && isVisible, rate: rate,")
                    && sourceHas(notch, "offsetMs: playback.lyricsOffsetMs), rate: playback.playbackRate,"),
                    true, "间奏三点: 共用视图把播放速率交给图层,歌词窗口两处、灵动岛都传")

        expectEqual(sourceHas(runner, "if !LyricsWindowSession.requestForm(mini: mini) { AppActions.shared.openLyricsWindow?() }")
                    && sourceBytes(window, contain: "if toggleMini(animated: animated) { LyricsWindowSession.noteFormSwitchStarted() }"),
                    true, "切迷你快捷键: 开着的窗口当场接走、开始切换时不再 open(不激活 App、不多冒一扇面板)")
        expectEqual(sourceBytes(window, contain: "first(where: \\.isMiniaturized)")
                    && sourceBytes(window, contain: "minimized.deminiaturize(nil)"),
                    true, "最小化时切形态: 先还原那一扇,不另开一扇")
        expectEqual(sourceBytes(window, contain: "if !handoff, !(note.object is LyricsMiniPanel) { self?.setAlwaysOnTop(false) }"),
                    true, "置顶: 用户关掉完整那扇时清掉,复用的窗口下次打开从不置顶开始")
        expectEqual(sourceBytes(window, contain: "self?.closeCount += 1")
                    && sourceHas(window, ".onChange(of: windowController.closeCount) { _, _ in showsMoreMenu = false showsInfoPanel = false showsChartsPanel = false showsTranslationMenu = false showsOutputMenu = false editorialPanel = nil }"),
                    true, "关窗收起弹出面板: ⋯ / 简介 / 榜单 / 译文 / 输出 / 专辑简介,重开不再挂着")
        expectEqual(sourceBytes(window, contain: "self?.forceExit()\n                self?.clearNativeFullScreen()"),
                    true, "原生全屏里直接关窗: 关窗时清全屏状态,不靠系统一定发 didExitFullScreen")

        expectEqual(sourceHas(window, "ZStack { if let stats = hub.nowPlayingSource, !title.isEmpty, let n = stats.nowPlayingCount {")
                    && !sourceHas(window, "Group { if let stats = hub.nowPlayingSource, !title.isEmpty, let n = stats.nowPlayingCount {"),
                    true, "收听次数徽标: 取数的 onAppear / onChange 挂在常驻容器上,不挂在条件内容的 Group 上")

        expectEqual(sourceHas(window, "let smooth = progressPrimed && !reduceMotion && scrubbingFraction == nil && ProgressFillGeometry.tweens(from: shownFraction, to: f, durationMs: durationMs)"),
                    true, "进度条: 跳变超过补间上限时直接到位")
        expectEqual(ProgressFillGeometry.tweens(from: 0.5, to: 0.5 + 1000.0 / 200_000, durationMs: 200_000), true, "进度条补间: 每秒一档照常补间")
        expectEqual(ProgressFillGeometry.tweens(from: 0.99, to: 0, durationMs: 200_000), false, "进度条补间: 换歌从末尾回到开头直接到位")
        expectEqual(ProgressFillGeometry.tweens(from: 0.2, to: 0.5, durationMs: 200_000), false, "进度条补间: 跳转直接到位")
        expectEqual(ProgressFillGeometry.tweens(from: 0.2, to: 0.2, durationMs: 0), false, "进度条补间: 没有时长不补间")

        expectEqual(window.components(separatedBy: "ScrubOrigin.key(title:").count - 1 >= 3
                    && sourceBytes(window, contain: "miniScrubOrigin.track == miniScrubTrack(total: total)")
                    && sourceBytes(window, contain: "scrubOrigin.track == ScrubOrigin.key(title: title, artist: artist, durationMs: durationMs)"),
                    true, "拖进度: 按下时记下是哪一首,拖到一半换了歌松手不跳(完整、迷你两条)")
        expectEqual(sourceBytes(settingsView, contain: "miniFontSizeThrottle.update($0, commit: commit)")
                    && sourceBytes(settingsView, contain: "miniHeaderWidthThrottle.update($0, commit: commitMiniHeaderWidth)")
                    && sourceBytes(settingsView, contain: "miniHeaderHeightThrottle.update($0, commit: commitMiniHeaderHeight)"),
                    true, "迷你三根滑杆: 拖动中节流提交")
        expectEqual(sourceBody("static func openCatalogPage", in: menu).components(separatedBy: "NSSound.beep()").count - 1, 2,
                    "前往专辑 / 歌手: 搜不到、换算不出链接都响一声")
        expectEqual(sourceBytes(appSettings, contain: "to: LyricsWindowMiniHeaderWidth.percentRange)")
                    && sourceBytes(appSettings, contain: "to: LyricsWindowMiniHeaderSize.percentRange)")
                    && sourceBytes(appSettings, contain: "to: Self.lyricsWindowMiniFontSizeRange)"),
                    true, "迷你字号、顶部宽 / 高: 读盘夹回滑杆范围")
        expectEqual(sourceBytes(window, contain: "let buttonBottom = r.maxY + 6")
                    && !sourceBytes(window, contain: "r.maxY - geo.safeAreaInsets.top"),
                    true, "输出面板: 锚点已经是挪到窗顶之后的位置,别再减 safe area(面板会贴死胶囊)")
        expectEqual(sourceBytes(window, contain: ".accessibilityLabel(L10n.t(\"播放进度\"))")
                    && sourceBytes(window, contain: ".accessibilityLabel(L10n.t(\"音量\"))")
                    && window.components(separatedBy: ".accessibilityAdjustableAction").count - 1 >= 2,
                    true, "读屏: 进度条和音量滑杆有值、能增减")

        expectEqual(sourceBytes(list, contain: "override func acceptsFirstMouse(for event: NSEvent?) -> Bool { window is LyricsMiniPanel }"),
                    true, "图层列表: 迷你面板里认第一下点击,点行能跳")
        expectEqual(sourceHas(list, "let under = line(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) setHovered(LyricsScrollHover.line(under: under) {")
                    && sourceHas(list, "return NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber })")
                    && list.components(separatedBy: "NSWindow.windowNumber(at:").count - 1 == 1,
                    true, "图层列表: 滚动时重判悬停只在指针下面最上层是这扇窗时,问 WindowServer 只经 LyricsScrollHover")
        do {
            var asked = 0
            let outside = LyricsScrollHover.line(under: nil) { asked += 1; return true }
            expectEqual(outside == nil && asked == 0, true, "滚动重判悬停: 指针不在任何一行上直接清悬停,不问 WindowServer")
            let covered = LyricsScrollHover.line(under: 3) { asked += 1; return false }
            expectEqual(covered == nil && asked == 1, true, "滚动重判悬停: 指针在行上但最上层不是这扇窗,清悬停")
            let own = LyricsScrollHover.line(under: 3) { asked += 1; return true }
            expectEqual(own == 3 && asked == 2, true, "滚动重判悬停: 指针在行上且最上层是这扇窗,点亮那一行")
        }
        expectEqual(sourceBytes(list, contain: "language: songwriters.isEmpty ? \"\" : L10n.current"),
                    true, "图层列表: 有创作者那一行时建表键带界面语言,切语言当场重画")
        expectEqual(sourceHas(list, "if force { pendingRepositionWhileHidden = false")
                    && sourceHas(list, "pendingRepositionWhileHidden = false relayout(next, transition: transitionStyle("),
                    true, "图层列表: 恢复可见那一拍已经滚回当前行时清掉隐藏期标记")
    }
    checkLyricsWindowFormMorph()

    runLyricShareContracts()
}
