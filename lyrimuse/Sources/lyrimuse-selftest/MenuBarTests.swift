import AppKit
import LyrimuseCore
import Foundation

// 菜单栏跑马灯 / 逐字染色 / 进度图标。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias H = MenuBarHoverControls
private typealias M = MarqueeMath
private typealias Rows = MenuBarLyricRows
private typealias S = PanelVolumeScroll
private typealias T = MenuBarLyricText
private typealias V = SystemVolumeStep

@MainActor
func runMenuBarTests() {
    // ---- 单行长图的框高装得下墨迹(高棉、藏文、缅甸、卡纳达、泰卢固的叠字出框),不超过状态栏按钮的高 ----
    do {
        func pads(_ top: CGFloat, _ bottom: CGFloat) -> [CGFloat] {
            let p = LyricInkExtent.menuBarPads(inkTop: top, inkBottom: bottom, box: 18, cap: 22)
            return [p.top, p.bottom]
        }
        expectEqual(pads(15, 2), [0, 0], "菜单栏框高: 墨迹在框里不补")
        expectEqual(pads(18.2, -1.2), [1, 2], "菜单栏框高: 出框多少补多少,对齐到整点")
        expectEqual(pads(21, -4), [2, 2], "菜单栏框高: 放不下时补满按钮的高,剩下的上下各裁一半")
        expectEqual(pads(17, -6), [0, 4], "菜单栏框高: 只出下面时整截补在下面")
        let font = NSFont.menuBarFont(ofSize: 13)
        let box = ceil(font.ascender - font.descender) + 2
        let cap: CGFloat = 22
        let samples = ["Hello world", "\u{4F60}\u{597D}\u{4E16}\u{754C}",
                       "\u{1796}\u{17D2}\u{179A}\u{17C7}\u{17A2}\u{17B6}\u{1791}\u{17B7}\u{178F}\u{17D2}\u{1799} \u{179F}\u{17D2}\u{179A}\u{179F}\u{17CB}",
                       "\u{0F56}\u{0F7C}\u{0F51}\u{0F0B}\u{0F40}\u{0FB1}\u{0F72}\u{0F0B}\u{0F66}\u{0F90}\u{0F51}\u{0F0B}\u{0F61}\u{0F72}\u{0F42}",
                       "\u{1019}\u{103C}\u{1014}\u{103A}\u{1019}\u{102C} \u{1000}\u{103C}\u{100A}\u{1037}\u{103A}\u{101B}\u{103E}\u{102F}",
                       "\u{0C95}\u{0CA8}\u{0CCD}\u{0CA8}\u{0CA1} \u{0CB8}\u{0CCD}\u{0CA4}\u{0CCD}\u{0CB0}\u{0CC0}",
                       "\u{0C24}\u{0C46}\u{0C32}\u{0C41}\u{0C17}\u{0C41} \u{0C38}\u{0C4D}\u{0C24}\u{0C4D}\u{0C30}\u{0C40}"]
        for (k, text) in samples.enumerated() {
            let attrs: [NSAttributedString.Key: Any] = LyricTypesetting.attributes([.font: font, .foregroundColor: NSColor.black],
                                                                                   for: text, translation: false)
            let string = NSAttributedString(string: text, attributes: attrs)
            let p = LyricInkExtent.menuBarPads(for: string, fontDescender: font.descender, box: box, cap: cap)
            let height = box + p.top + p.bottom
            // 照 `MenuBarMarqueeRenderer.prepare` 的画法真画一遍,数框外还有没有墨迹。
            let scale: CGFloat = 2, margin: CGFloat = 12
            let width = ceil(string.size().width)
            let w = Int((width + 2 * margin) * scale), h = Int((height + 2 * margin) * scale)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
                  let data = ctx.data else { continue }
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: margin, y: margin)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            string.draw(at: NSPoint(x: 0, y: 1 + p.bottom))
            NSGraphicsContext.restoreGraphicsState()
            let px = data.assumingMemoryBound(to: UInt8.self)
            var outside = 0
            for y in 0..<h {
                // 内存第 0 行在上;换成离框底多少点
                let fromBottom = (CGFloat(h - y) - 0.5) / scale - margin
                guard fromBottom < 0 || fromBottom > height else { continue }
                for x in 0..<w where px[y * w + x] > 32 { outside += 1 }
            }
            expectEqual(outside, 0, "菜单栏框高: 第 \(k) 个样例框高 \(height) ≥ 墨迹高(补 \(p.top) / \(p.bottom))")
            expectEqual(height <= cap, true, "菜单栏框高: 第 \(k) 个样例不超过按钮的高")
            if k < 2 { expectEqual([p.top, p.bottom], [0, 0], "菜单栏框高: 拉丁、汉字不补,框跟原来一样高") }
        }
    }

    // ---- 副行「无译文时 / 无读音时」:哪些档位下会有歌只排主行(「字号」据此显示滑杆还是「由副行决定」)----
    do {
        expectEqual(LyricSecondaryLine.allCases.map { $0.mayShowMainOnly(fallback: .nextLine) }, [true, false, false, false],
                    "副行回退: 换成下一句时只有副行关着才排一行")
        expectEqual(LyricSecondaryLine.allCases.map { $0.mayShowMainOnly(fallback: .mainOnly) }, [true, false, true, true],
                    "副行回退: 只显示歌词时译文 / 读音两档也会排一行")
    }

    // ---- 面板格子标题：没有空格的中日文只放一行，带空格 / 连字符的按词折行 ----
    do {
        for t in ["フローティング歌詞", "メニューバーの歌詞", "悬浮歌词", "選單列歌詞"] {
            expectEqual(TileTitleWrap.breaksInsideWords(t), true, "不折行: \(t)")
        }
        for t in ["Schwebender Text", "Menüleisten-Text", "Floating Lyrics", "메뉴 막대 가사", "Paroles de la barre des menus", ""] {
            expectEqual(TileTitleWrap.breaksInsideWords(t), false, "按词折行: \(t)")
        }
        for t in ["Wiedergabesteuerung", "Прослуховування", "Liedtext"] {
            expectEqual(TileTitleWrap.isSingleSpacedWord(t), true, "设置行标题一个词只排一行: \(t)")
        }
        for t in ["แสดงเนื้อเพลงบนแถบเมนู", "ຂໍ້ຄວາມ", "悬浮歌词", "Floating Lyrics", ""] {
            expectEqual(TileTitleWrap.isSingleSpacedWord(t), false, "设置行标题照常折行: \(t)")
        }
        for t in ["เนื้อเพลงในแถบเมนู", "ຂໍ້ຄວາມ", "ចម្រៀង", "သီချင်း"] {
            expectEqual(TileTitleWrap.prefersOneLine(t), true, "格子名先试一行: \(t)")
        }
        for t in ["เนื้อเพลงใน Touch Bar", "บรรทัดรอง: %@", "悬浮歌词", "Floating Lyrics", "Schwebender Text", ""] {
            expectEqual(TileTitleWrap.prefersOneLine(t), false, "格子名照旧排: \(t)")
        }
    }
    // ---- 菜单栏跑马灯:像素级偏移 ----
    do {
        // 一段固定的参数:滚 100pt，每秒 50pt（走完要 2 秒），首尾各停 1 秒。
        // 于是一个完整周期 = 1 + 2 + 1 = 4 秒。
        func offset(_ elapsed: Double) -> CGFloat {
            MenuBarMarquee.scrollOffset(
                elapsed: elapsed, maxOffset: 100, pointsPerSecond: 50, holdSeconds: 1)
        }

        // 装得下就不滚。这条最要紧：maxOffset<=0 时若不早退，下面的除法会算出无穷大。
        expectEqual(
            MenuBarMarquee.scrollOffset(
                elapsed: 5, maxOffset: 0, pointsPerSecond: 50, holdSeconds: 1), 0,
            "像素滚动: 装得下(maxOffset=0)就不滚")
        expectEqual(
            MenuBarMarquee.scrollOffset(
                elapsed: 5, maxOffset: -10, pointsPerSecond: 50, holdSeconds: 1), 0,
            "像素滚动: maxOffset 为负也不滚")
        // 速度非正是调用方算错了，退化成不滚，而不是除零。
        expectEqual(
            MenuBarMarquee.scrollOffset(
                elapsed: 5, maxOffset: 100, pointsPerSecond: 0, holdSeconds: 1), 0,
            "像素滚动: 速度为 0 不除零")

        // 开头停留：这一段是整个设计的重点，一句歌词最该看清的是开头。
        expectEqual(offset(0), 0, "像素滚动: 第 0 秒停在开头")
        expectEqual(offset(0.99), 0, "像素滚动: 停留期内一直在开头")
        // 停留一结束就开始走，且是连续的——按字符那版这里会直接跳一整个字。
        expectEqual(offset(1.5), 25, "像素滚动: 停留结束后匀速前进")
        expectEqual(offset(2.0), 50, "像素滚动: 走到一半")
        // 末尾必须夹住，不能因为浮点乘法多算出一点点而露出右边的空白。
        expectEqual(offset(3.0), 100, "像素滚动: 走到底正好是 maxOffset")
        expectEqual(offset(3.5), 100, "像素滚动: 末尾停留期停在最右")

        // 循环：一个周期之后回到开头。歌词通常几秒就换一句、走不完一整轮，这只是兜底，
        // 但不能卡在末尾不动。
        expectEqual(offset(4.0), 0, "像素滚动: 满一个周期回到开头")
        expectEqual(offset(5.5), 25, "像素滚动: 第二轮的位置跟第一轮一致")

        // 时钟回拨/传负数不能跳到奇怪的位置（CACurrentMediaTime 单调，但这函数是纯的，
        // 不该对调用方的取值做假设）。负数会被归一化到周期内的某个位置，那没问题——
        // 真正要守的不变式是**偏移永远落在 [0, maxOffset]**：小于 0 会让文字往右跑出窗口，
        // 大于 maxOffset 会在右边露出一条空白。
        var offsetOutOfRange = 0
        for i in -80 ... 400 {
            let v = offset(Double(i) / 20)
            if v < 0 || v > 100 { offsetOutOfRange += 1 }
        }
        expectEqual(offsetOutOfRange, 0, "像素滚动: 扫全区间(含负数/多个周期)偏移都在 [0,maxOffset]")

        // 同一时刻反复问必须得到同一个答案（这条保证了"偏移没变就不重画"那个优化是安全的）。
        expectEqual(offset(2.0), offset(2.0), "像素滚动: 纯函数,同输入同输出")
    }

    // ---- 菜单栏跑马灯:关键帧与逐帧采样必须描述同一段运动 ----
    //
    // 菜单栏从 MenuBarExtra 换成自建 NSStatusItem 之后，滚动不再由计时器逐帧
    // 驱动，而是把 scrollKeyframes 交给 Core Animation 去插值。换驱动方式最容易出的事故
    // 不是"不动了"（那一眼就看得见），而是**悄悄变了观感**：停留时长、速度、循环点任何
    // 一个抄错，滚动看起来都还挺正常，只是跟以前不一样了。
    //
    // 所以这里不去单独断言关键帧的几个数字，而是拿上面那个已经测透的 scrollOffset 当验收
    // 标准：对关键帧做线性插值（CA 的 .linear 就是这么算的），逐点跟 scrollOffset 对答案。
    do {
        let maxOffset: CGFloat = 100
        let pps: CGFloat = 50
        let hold = 1.0

        /// 验收标准：上面那个已经测透的逐帧采样函数，同一组参数。
        func offsetReference(_ elapsed: Double) -> CGFloat {
            MenuBarMarquee.scrollOffset(
                elapsed: elapsed, maxOffset: maxOffset, pointsPerSecond: pps, holdSeconds: hold)
        }

        guard let frames = MenuBarMarquee.scrollKeyframes(
            maxOffset: maxOffset, pointsPerSecond: pps, holdSeconds: hold) else {
            expectEqual(true, false, "关键帧: 该滚的参数却返回了 nil")
            fatalError("unreachable")
        }

        // 周期跟逐帧那版一致：停 1 + 走 2 + 停 1 = 4 秒。
        expectEqual(frames.duration, 4.0, "关键帧: 一个周期 4 秒")
        expectEqual(frames.keyTimes.count, frames.offsets.count,
                    "关键帧: keyTimes 与 offsets 一一对应")
        expectEqual(frames.keyTimes[0], 0, "关键帧: 从 0 开始")
        expectEqual(frames.keyTimes[frames.keyTimes.count - 1], 1, "关键帧: 到 1 结束")
        // keyTimes 必须单调不减，否则 CA 的插值结果是未定义的。
        var monotonic = true
        for i in 1 ..< frames.keyTimes.count where frames.keyTimes[i] < frames.keyTimes[i - 1] {
            monotonic = false
        }
        expectEqual(monotonic, true, "关键帧: keyTimes 单调不减")

        // CA 的 .linear 插值：给定周期内的时刻，在相邻两个关键帧之间线性取值。
        func interpolate(_ elapsed: Double) -> CGFloat {
            var t = elapsed.truncatingRemainder(dividingBy: frames.duration)
            if t < 0 { t += frames.duration }
            let normalized = t / frames.duration
            for i in 1 ..< frames.keyTimes.count {
                let t0 = frames.keyTimes[i - 1], t1 = frames.keyTimes[i]
                guard normalized <= t1 else { continue }
                guard t1 > t0 else { return frames.offsets[i] }
                let ratio = (normalized - t0) / (t1 - t0)
                return frames.offsets[i - 1]
                    + (frames.offsets[i] - frames.offsets[i - 1]) * CGFloat(ratio)
            }
            return frames.offsets[frames.offsets.count - 1]
        }

        // 扫两个完整周期，每 0.05 秒一个采样点，逐点跟 scrollOffset 对答案。
        var worstGap = 0.0
        var worstAt = 0.0
        for i in 0 ... 160 {
            let elapsed = Double(i) / 20
            let gap = abs(Double(interpolate(elapsed) - offsetReference(elapsed)))
            if gap > worstGap { worstGap = gap; worstAt = elapsed }
        }
        // 允许极小的浮点误差（两条路径的乘除顺序不同），但不能有真实的行为差异。
        expectEqual(worstGap < 0.001, true,
                    "关键帧: 与逐帧采样处处一致(最大偏差 \(worstGap) 出现在 t=\(worstAt)s)")

        // 装得下 / 速度非正 → 没有可滚的东西，必须是 nil 而不是一条跑不起来的空动画。
        expectEqual(
            MenuBarMarquee.scrollKeyframes(maxOffset: 0, pointsPerSecond: 50, holdSeconds: 1) == nil,
            true, "关键帧: 装得下就没有动画")
        expectEqual(
            MenuBarMarquee.scrollKeyframes(maxOffset: 100, pointsPerSecond: 0, holdSeconds: 1) == nil,
            true, "关键帧: 速度为 0 不生成动画(也不除零)")

        // 不停留(hold=0)时首尾两个关键帧会重合在同一时刻——这是合法的，但 keyTimes 仍然
        // 必须单调不减，不能出现 0.0 之后跟着一个负数这类会让 CA 插值发疯的输入。
        guard let noHold = MenuBarMarquee.scrollKeyframes(
            maxOffset: 100, pointsPerSecond: 50, holdSeconds: 0) else {
            expectEqual(true, false, "关键帧: hold=0 不该返回 nil")
            fatalError("unreachable")
        }
        expectEqual(noHold.keyTimes, [0, 0, 1, 1], "关键帧: 不停留时首尾各自重合")
        expectEqual(noHold.duration, 2.0, "关键帧: 不停留时周期就是走完全程的时间")
    }

    // ---- 菜单栏逐字染色:填色边界路径与剩余关键帧 ----
    //
    // 填色跟滚动同一套做法:整行进程编成一条 CA 关键帧,装好后主线程一帧都不碰。这里钉死三件事:路径构造对脏数据
    // 的钳制、词间空隙的"平保持"语义、以及"从任意时刻起步"的剩余关键帧跟静态取值(karaokeFillX)自洽。
    do {
        // 三个词:0-500ms 宽 10pt、500-1000ms 累计到 30pt、1200-1500ms 累计到 60pt。
        // 第二、三个词之间有 200ms 空隙(伴奏),边界应停在 30pt 不动。
        let words = [
            SyncedLyricWord(text: "甲", startMs: 0, durationMs: 500),
            SyncedLyricWord(text: "乙", startMs: 500, durationMs: 500),
            SyncedLyricWord(text: "丙", startMs: 1200, durationMs: 300),
        ]
        let path = MenuBarMarquee.karaokeFillPath(words: words, wordEndXs: [10, 30, 60])
        expectEqual(path.isEmpty, false, "填色路径: 正常输入不为空")
        var msMonotonic = true
        var xMonotonic = true
        for i in 1 ..< path.count {
            if path[i].ms <= path[i - 1].ms { msMonotonic = false }
            if path[i].x < path[i - 1].x { xMonotonic = false }
        }
        expectEqual(msMonotonic, true, "填色路径: 时间严格递增(词首尾相接也被钳开)")
        expectEqual(xMonotonic, true, "填色路径: 边界单调不减")
        expectEqual(path[path.count - 1].x, 60, "填色路径: 终点停在整句末端")

        // 静态取值:词中线性、词间空隙平保持、路径外取端点。
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: -100, path: path), 0, "填色取值: 开唱前是 0")
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: 250, path: path), 5, "填色取值: 词中线性插值")
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: 1100, path: path), 30, "填色取值: 词间空隙停住")
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: 9999, path: path), 60, "填色取值: 唱完停在末端")

        // 同文的下一句提前显示时使用自己的时间轴:上句已全填,新句在首字开始前保持未唱。
        let upcomingWords = words.map {
            SyncedLyricWord(text: $0.text, startMs: $0.startMs + 10_000, durationMs: $0.durationMs)
        }
        let upcomingPath = MenuBarMarquee.karaokeFillPath(words: upcomingWords, wordEndXs: [10, 30, 60])
        for ms in [5_000, 9_000, 9_999, 10_000] {
            expectEqual(MenuBarMarquee.karaokeFillX(atMs: ms, path: upcomingPath), 0,
                        "提前显示: \(ms)ms 时新句仍未填色")
        }
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: 10_250, path: upcomingPath), 5,
                    "提前显示: 首字开唱后按新句时间轴推进,暂停时也取同一边界")
        guard let earlyFrames = MenuBarMarquee.karaokeFillKeyframes(path: upcomingPath, nowMs: 5_000, rate: 1) else {
            expectEqual(true, false, "提前显示: 开唱前可以挂载填色动画")
            fatalError("unreachable")
        }
        expectEqual(Array(earlyFrames.widths.prefix(2)), [0, 0], "提前显示: 动画从零填色等到首字开唱")
        expectEqual(earlyFrames.keyTimes[1], 5_000.0 / 6_500, "提前显示: 动画保留完整的五秒等待")
        expectEqual(earlyFrames.duration, 6.5, "提前显示: 动画时长包含等待与演唱")
        expectEqual(MenuBarMarquee.karaokeFillKeyframes(path: upcomingPath, nowMs: 9_000, rate: 0) == nil,
                    true, "提前显示: 暂停时不启动填色动画")

        // 剩余关键帧:从 250ms(第一个词唱到一半)起步。
        guard let frames = MenuBarMarquee.karaokeFillKeyframes(path: path, nowMs: 250, rate: 1) else {
            expectEqual(true, false, "填色关键帧: 行没唱完却返回了 nil")
            fatalError("unreachable")
        }
        expectEqual(frames.widths[0], 5, "填色关键帧: 起点就是此刻的静态取值")
        expectEqual(frames.keyTimes[0], 0, "填色关键帧: 从 0 开始")
        expectEqual(frames.keyTimes[frames.keyTimes.count - 1], 1, "填色关键帧: 到 1 结束")
        expectEqual(frames.duration, 1.25, "填色关键帧: 时长 = 剩余毫秒 ÷ 1000 ÷ 速率")
        var ktMonotonic = true
        for i in 1 ..< frames.keyTimes.count where frames.keyTimes[i] <= frames.keyTimes[i - 1] {
            ktMonotonic = false
        }
        expectEqual(ktMonotonic, true, "填色关键帧: keyTimes 严格递增")
        expectEqual(frames.widths[frames.widths.count - 1], 60, "填色关键帧: 终点全填")

        // 速率折算:2x 播放剩余动画减半。
        expectEqual(MenuBarMarquee.karaokeFillKeyframes(path: path, nowMs: 250, rate: 2)?.duration,
                    0.625, "填色关键帧: 速率参与折算")
        // 没有可动余量的三种情况都必须是 nil,别留一条跑不起来的动画。
        expectEqual(MenuBarMarquee.karaokeFillKeyframes(path: path, nowMs: 1500, rate: 1) == nil,
                    true, "填色关键帧: 已唱完返回 nil")
        expectEqual(MenuBarMarquee.karaokeFillKeyframes(path: path, nowMs: 250, rate: 0) == nil,
                    true, "填色关键帧: 暂停(速率 0)返回 nil")
        expectEqual(MenuBarMarquee.karaokeFillKeyframes(path: [], nowMs: 0, rate: 1) == nil,
                    true, "填色关键帧: 空路径返回 nil")

        // 脏数据:时间戳乱序/重叠(酷狗偶发)钳成递增,x 跟着钳单调 —— CA 收到相等的
        // keyTimes 插值结果未定义,这层钳制是硬保证。
        let dirty = [
            SyncedLyricWord(text: "a", startMs: 300, durationMs: 400),
            SyncedLyricWord(text: "b", startMs: 200, durationMs: 100), // 起点倒退,还比前词早结束
        ]
        let dirtyPath = MenuBarMarquee.karaokeFillPath(words: dirty, wordEndXs: [20, 15]) // x 也倒退
        var dirtyOK = true
        for i in 1 ..< dirtyPath.count {
            if dirtyPath[i].ms <= dirtyPath[i - 1].ms || dirtyPath[i].x < dirtyPath[i - 1].x {
                dirtyOK = false
            }
        }
        expectEqual(dirtyOK, true, "填色路径: 乱序/倒退的脏数据被钳成合法单调序列")
        // 词数与宽度数组对不上是调用方 bug,宁可不染也不崩。
        expectEqual(MenuBarMarquee.karaokeFillPath(words: words, wordEndXs: [10]).isEmpty, true,
                    "填色路径: 词数与宽度数不一致返回空")
    }

    // ---- 菜单栏跟唱滚动:阅读位置路径与滚动偏移路径 ----
    //
    // 有逐字时间轴的句子,滚动跟着正在唱的字走:阅读位置 = 正在唱的词的左缘(词起点连线,词间空隙被吸收进运动里),
    // 滚动偏移 = clamp(阅读位置 − 锚点, 0, maxOffset)。这里钉死:空隙不停顿、钳位折点补齐后线性插值逐点等于钳位函数、
    // 装得下不滚、静态取值 / 剩余关键帧与填色那套同一条插值。
    do {
        let words = [
            SyncedLyricWord(text: "甲", startMs: 0, durationMs: 500),
            SyncedLyricWord(text: "乙", startMs: 500, durationMs: 500),
            SyncedLyricWord(text: "丙", startMs: 1200, durationMs: 300),
        ]
        let reading = MenuBarMarquee.followReadingPath(words: words, wordEndXs: [10, 30, 60])
        expectEqual(reading.count, 4, "跟唱阅读位置: 每个词起点一个点 + 句末一个点")
        expectEqual(reading[0].ms, 0, "跟唱阅读位置: 首词起唱的时刻")
        expectEqual(reading[0].x, 0, "跟唱阅读位置: 首词左缘是 0")
        expectEqual(reading[1].x, 10, "跟唱阅读位置: 第二个词起唱时在第一个词末端")
        expectEqual(reading[2].ms, 1200, "跟唱阅读位置: 第三个词起唱的时刻")
        expectEqual(reading[2].x, 30, "跟唱阅读位置: 第三个词起唱时在第二个词末端")
        expectEqual(reading[3].ms, 1500, "跟唱阅读位置: 末词唱完的时刻")
        expectEqual(reading[3].x, 60, "跟唱阅读位置: 末词唱完到整句末端")
        // 词间空隙(1000~1200ms)不停顿:阅读位置在 10 → 30 之间连续走,而填色边界那条此刻是停在 30 的。
        let midGap = MenuBarMarquee.karaokeFillX(atMs: 1100, path: reading)
        expectEqual(midGap > 10 && midGap < 30, true, "跟唱阅读位置: 词间空隙被吸收进运动,不停顿(\(midGap))")
        expectEqual(abs(midGap - (10 + 20 * 600 / 700)) < 0.01, true, "跟唱阅读位置: 空隙里按词起点连线线性插值")
        expectEqual(MenuBarMarquee.followReadingPath(words: words, wordEndXs: [10]).isEmpty, true,
                    "跟唱阅读位置: 词数与宽度数不一致返回空")

        // 偏移路径:格子宽 40、整句宽 60 → maxOffset 20;锚点 40 × 0.45 = 18。
        let path = MenuBarMarquee.followScrollPath(reading: reading, windowWidth: 40, textWidth: 60)
        expectEqual(path.isEmpty, false, "跟唱偏移: 放不下就有路径")
        expectEqual(path[0].ms, 0, "跟唱偏移: 从句首开始")
        expectEqual(path[0].x, 0, "跟唱偏移: 开唱前偏移 0")
        expectEqual(path[path.count - 1].x, 20, "跟唱偏移: 终点停在 maxOffset")
        var pathMonotonic = true
        for i in 1 ..< path.count where path[i].ms <= path[i - 1].ms || path[i].x < path[i - 1].x {
            pathMonotonic = false
        }
        expectEqual(pathMonotonic, true, "跟唱偏移: 时间严格递增、偏移单调不减")
        // 钳位折点:阅读位置 18 落在 500~1200ms 那段(10→30),t = 0.4 → 780ms;38 落在 1200~1500ms
        // (30→60),t = 8/30 → 1280ms。补了折点之后,线性插值必须逐点等于 clamp(阅读位置 − 18, 0, 20)。
        expectEqual(path.contains { $0.ms == 780 && $0.x == 0 }, true, "跟唱偏移: 穿过下钳位处补折点(780ms)")
        expectEqual(path.contains { $0.ms == 1280 && $0.x == 20 }, true, "跟唱偏移: 穿过上钳位处补折点(1280ms)")
        var worst: CGFloat = 0
        for ms in stride(from: -100, through: 1700, by: 10) {
            let expected = min(20, max(0, MenuBarMarquee.karaokeFillX(atMs: ms, path: reading) - 18))
            worst = max(worst, abs(MenuBarMarquee.followScrollOffset(atMs: ms, path: path) - expected))
        }
        expectEqual(worst < 0.05, true, "跟唱偏移: 线性插值逐点等于钳位函数(最大偏差 \(worst))")
        // 同值连跑的中间点被删掉:0~780ms 一路是 0,只留首尾两点。
        expectEqual(path.filter { $0.x == 0 }.count, 2, "跟唱偏移: 偏移为 0 的一段只留首尾两点")
        expectEqual(MenuBarMarquee.followScrollOffset(atMs: 1000, path: path) > 0, true,
                    "跟唱偏移: 唱过锚点之后开始滚")
        // 装得下 / 输入无效 → 空。
        expectEqual(MenuBarMarquee.followScrollPath(reading: reading, windowWidth: 60, textWidth: 60).isEmpty,
                    true, "跟唱偏移: 装得下不滚")
        expectEqual(MenuBarMarquee.followScrollPath(reading: reading, windowWidth: 0, textWidth: 60).isEmpty,
                    true, "跟唱偏移: 格子宽 0 不滚")

        // 按显示时长配速(没有逐字时间轴的行):开头停一会儿 到 匀速走到末端 到 停在句尾。
        // 字宽 10、溢出 60:基准 4 字/秒 = 40pt/s,上限 12 字/秒 = 120pt/s。
        let paced = MenuBarMarquee.pacedScrollPath(startMs: 10_000, dwellMs: 8_000, maxOffset: 60, averageCharWidth: 10)
        expectEqual(paced.count, 3, "按时长配速: 三个点")
        expectEqual(paced[0].ms, 10_000, "按时长配速: 从这一行开始显示的时刻起算")
        expectEqual(paced[0].x == 0 && paced[1].x == 0, true, "按时长配速: 开头停住不动")
        expectEqual(paced[2].x, 60, "按时长配速: 终点停在 maxOffset")
        expectEqual(paced[2].ms <= 18_000, true, "按时长配速: 显示窗口结束前走完(\(paced[2].ms))")
        expectEqual(MenuBarMarquee.karaokeFillX(atMs: 30_000, path: paced), 60, "按时长配速: 走完之后停在句尾")
        // 窗口很短:加速,但不越过 12 字/秒 —— 60pt 最快 0.5 秒。
        let tight = MenuBarMarquee.pacedScrollPath(startMs: 0, dwellMs: 1_000, maxOffset: 60, averageCharWidth: 10)
        expectEqual(tight[2].ms - tight[1].ms >= 500, true, "按时长配速: 短窗口加速但不超上限(\(tight[2].ms - tight[1].ms)ms)")
        // 不知道显示多久:退回基准速度 40pt/s,60pt 走 1.5 秒。
        let unknown = MenuBarMarquee.pacedScrollPath(startMs: 0, dwellMs: nil, maxOffset: 60, averageCharWidth: 10)
        expectEqual(unknown[2].ms - unknown[1].ms, 1_500, "按时长配速: 时长未知时按基准速度")
        expectEqual(MenuBarMarquee.pacedScrollPath(startMs: 0, dwellMs: 5_000, maxOffset: 0, averageCharWidth: 10).isEmpty,
                    true, "按时长配速: 装得下不滚")
        // 配速已经算好(状态栏那一格):开头停 headHold,按 pointsPerSecond 走完,跟按时长那条同形。
        let given = MenuBarMarquee.ScrollPacing(pointsPerSecond: 40, headHoldSeconds: 1.5, tailHoldSeconds: 2)
        let pacedGiven = MenuBarMarquee.pacedScrollPath(startMs: 20_000, pacing: given, maxOffset: 60)
        expectEqual(pacedGiven.map(\.ms), [20_000, 21_500, 23_000], "按给定配速: 停 1.5 秒、走 1.5 秒")
        expectEqual(pacedGiven.map(\.x), [0, 0, 60], "按给定配速: 从 0 走到 maxOffset")
        expectEqual(MenuBarMarquee.followScrollOffset(atMs: 22_250, path: pacedGiven), 30,
                    "按给定配速: 中途按播放位置取偏移(暂停就停在这里)")
        expectEqual(MenuBarMarquee.pacedScrollPath(startMs: 0, pacing: given, maxOffset: 0).isEmpty,
                    true, "按给定配速: 装得下不滚")
        // 起点认句:同一句(文字、下标都同)接着用;副歌重复的下一句文字相同、下标不同,要重记。
        let chorusStart = MenuBarMarquee.PacedScrollStart(text: "副歌这一句很长", line: 7, ms: 30_000)
        expectEqual(chorusStart.belongs(toText: "副歌这一句很长", line: 7), true, "按时钟配速起点: 同一句接着用")
        expectEqual(chorusStart.belongs(toText: "副歌这一句很长", line: 8), false,
                    "按时钟配速起点: 文字相同的下一句不沿用上一句的起点")
        expectEqual(chorusStart.belongs(toText: "下一句", line: 7), false, "按时钟配速起点: 换了文字重记")
        expectEqual(MenuBarMarquee.PacedScrollStart(text: "预览", line: nil, ms: 0).belongs(toText: "预览", line: nil), true,
                    "按时钟配速起点: 给不出下标时只按文字认")
        expectEqual(MenuBarMarquee.pacedScrollPath(
            startMs: 0, pacing: .init(pointsPerSecond: 0, headHoldSeconds: 1, tailHoldSeconds: 1), maxOffset: 60).isEmpty,
                    true, "按给定配速: 速度为 0 不滚")
        expectEqual(MenuBarMarquee.followScrollPath(reading: [], windowWidth: 40, textWidth: 60).isEmpty,
                    true, "跟唱偏移: 没有阅读位置不滚")
        // 锚点比例越界被钳到 [0, 1]:比例 5 → 锚点就是格子右缘,阅读位置到 40 才开始滚。
        let farAnchor = MenuBarMarquee.followScrollPath(reading: reading, windowWidth: 40, textWidth: 60,
                                                        anchorFraction: 5)
        expectEqual(MenuBarMarquee.followScrollOffset(atMs: 1200, path: farAnchor), 0,
                    "跟唱偏移: 锚点比例钳到 1,阅读位置 30 还没到 40 不滚")

        // 「唱到最后一定已经滚到最后」:路径末点的偏移必须**逐位等于** maxOffset。
        //
        // 这不是随便挑的边界 —— 单行面「唱完就切」会在唱完那一刻把这一句换走(灵动岛还多挂
        // CompactLyricLead.tailHoldMs),末端差一点点就是"最后几个字永远没露出来过"。
        // 数学上它恒成立(末点阅读位置 = textWidth,锚点 < windowWidth,所以
        // textWidth − 锚点 > textWidth − windowWidth = maxOffset,被上钳咬住),
        // 这里按真实形状的多组参数逐点验,免得将来改锚点比例或钳位时静默破掉。
        for (win, text, frac) in [(40.0, 60.0, 0.45), (40.0, 400.0, 0.45), (286.0, 300.0, 0.45),
                                  (100.0, 101.0, 0.0), (100.0, 5000.0, 1.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let p = MenuBarMarquee.followScrollPath(reading: reading, windowWidth: win,
                                                    textWidth: text, anchorFraction: frac)
            // reading 的末点 x 是 60(上面那三个词的整句末端),按比例缩到这组参数的 textWidth 上。
            let scaled = MenuBarMarquee.followReadingPath(
                words: words, wordEndXs: [text / 6, text / 2, text])
            let q = MenuBarMarquee.followScrollPath(reading: scaled, windowWidth: win,
                                                    textWidth: text, anchorFraction: frac)
            guard let last = q.last else {
                expectEqual(text - win <= 0, true, "跟唱末端: 只有装得下时才允许空路径(win=\(win) text=\(text))")
                continue
            }
            expectEqual(abs(last.x - (text - win)) < 1e-9, true,
                        "跟唱末端: 末点偏移 = maxOffset(win=\(win) text=\(text) frac=\(frac),得到 \(last.x))")
            _ = p
        }

        // 「不要一滚到底就立刻换行,眼睛得来得及看清」:这件事不需要额外的停留机制,锚点
        // 本身就给出了一段静止期 —— 偏移到顶的条件是 `阅读位置 >= 锚点 + maxOffset`,
        // 代入 `maxOffset = T - W`、`锚点 = frac·W` 得 `阅读位置 >= T - (1-frac)·W`。
        // 也就是说**文字还剩 (1-frac)·W 没唱完时就已经滚到底了**,剩下那一段是在文字
        // 完全静止的状态下唱完的。这个量只由槽宽和锚点比例决定,**与句子多长无关** ——
        // 再长的句子,末端静止的都是"最后 (1-frac)·W 宽的文字唱完所需的时间"。
        // frac 取 0.45,所以是 0.55 个槽宽;灵动岛歌词格约 240pt 时 ≈ 132pt ≈ 十个汉字。
        for (win, text) in [(240.0, 400.0), (240.0, 2000.0), (100.0, 101.0), (286.0, 900.0)]
            as [(CGFloat, CGFloat)] {
            let frac = MenuBarMarquee.followAnchorFraction
            let maxOffset = text - win
            let anchorX = win * frac
            // 偏移刚好到顶时的阅读位置。
            let plateauX = anchorX + maxOffset
            expectEqual(abs((text - plateauX) - (1 - frac) * win) < 1e-9, true,
                        "跟唱末端静止: 滚到底时仍剩 (1-frac)·槽宽 的文字没唱(win=\(win) text=\(text))")
            expectEqual(text - plateauX > 0, true,
                        "跟唱末端静止: 剩余量恒为正 —— 不存在'唱到最后一个字才刚好滚到底'")
        }
        expectEqual(MenuBarMarquee.followAnchorFraction < 1, true,
                    "跟唱末端静止: 锚点比例 < 1 是上面那段静止期存在的前提,调它要连这条一起想")
        // 剩余关键帧 / 静态取值跟填色那套是同一条插值。
        guard let frames = MenuBarMarquee.followScrollKeyframes(path: path, nowMs: 1000, rate: 1) else {
            expectEqual(true, false, "跟唱关键帧: 句子没唱完却返回了 nil")
            fatalError("unreachable")
        }
        expectEqual(frames.widths[0], MenuBarMarquee.followScrollOffset(atMs: 1000, path: path),
                    "跟唱关键帧: 起点就是此刻的静态取值")
        expectEqual(frames.widths[frames.widths.count - 1], 20, "跟唱关键帧: 终点停在 maxOffset")
        expectEqual(frames.duration, 0.5, "跟唱关键帧: 时长 = 剩余毫秒 ÷ 1000 ÷ 速率")
        expectEqual(MenuBarMarquee.followScrollKeyframes(path: path, nowMs: 1500, rate: 1) == nil, true,
                    "跟唱关键帧: 唱完返回 nil,静置在末端")
        expectEqual(MenuBarMarquee.followScrollKeyframes(path: path, nowMs: 1000, rate: 0) == nil, true,
                    "跟唱关键帧: 暂停返回 nil,静置在此刻偏移")
    }

    // ---- 菜单栏歌词旁那枚图标:整首歌的播放进度 ----
    //
    // 进度来自播放位置/曲长而不是歌词时间轴,范围是整首歌而不是这一句,而且是匀速的(所以是一条线性动画,不是关键帧)。
    //
    // 这里钉死三件事:① 边界取值线性、两端夹住;② 曲长缺失/非正一律退化成"不染"而不是画出格子或除零;
    // ③ ramp 的 duration 就是"剩下这段按当前速率要放多久"。
    do {
        let h: CGFloat = 15 // 图标高(菜单栏那一档 SF Symbol 的典型值)

        // ① 线性 + 夹两端。
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 0, durationMs: 200_000,
                                                      fullLength: h),
                    0, "进度取值: 开头是 0")
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 100_000, durationMs: 200_000,
                                                      fullLength: h),
                    h / 2, "进度取值: 一半就是一半")
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 200_000, durationMs: 200_000,
                                                      fullLength: h),
                    h, "进度取值: 放完是满格")
        // 位置越界不是假设、是真会发生的:锚点外推 + 播放器上报的曲长偏短,末尾几百毫秒里
        // position 会超过 duration。夹住,别画出格子外面去。
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 260_000, durationMs: 200_000,
                                                      fullLength: h),
                    h, "进度取值: 位置超过曲长夹在满格")
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: -5_000, durationMs: 200_000,
                                                      fullLength: h),
                    0, "进度取值: 位置为负夹在 0")

        // ② 曲长未知/非正 → 0(整枚基础色,不假装有进度),而不是崩或者除零。
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 50_000, durationMs: 0,
                                                      fullLength: h),
                    0, "进度取值: 曲长为 0 时不染")
        expectEqual(MenuBarMarquee.progressFillLength(positionMs: 50_000, durationMs: -1,
                                                      fullLength: h),
                    0, "进度取值: 曲长为负时不染")

        // ③ ramp:从此刻到放完。
        guard let ramp = MenuBarMarquee.progressFillRamp(
            positionMs: 60_000, durationMs: 180_000, rate: 1, fullLength: h) else {
            expectEqual(true, false, "进度动画: 播放中却返回了 nil")
            fatalError("unreachable")
        }
        expectEqual(ramp.from, h / 3, "进度动画: 起点就是此刻的边界")
        expectEqual(ramp.to, h, "进度动画: 终点是满格")
        expectEqual(ramp.duration, 120, "进度动画: 时长 = 剩余 2 分钟")
        // 倍速播放剩余时间要跟着折算 —— 跟逐字染色那条同一个口径。
        expectEqual(MenuBarMarquee.progressFillRamp(positionMs: 60_000, durationMs: 180_000,
                                                    rate: 2, fullLength: h)?.duration,
                    60, "进度动画: 2 倍速剩余时间减半")
        // ramp 的起点必须跟静态取值是同一个数 —— 两者算不到一起就是"装动画那一下边界跳一下"。
        expectEqual(ramp.from,
                    MenuBarMarquee.progressFillLength(positionMs: 60_000, durationMs: 180_000,
                                                      fullLength: h),
                    "进度动画: 起点与静态取值自洽")

        // 四种"不该动"的情况都返回 nil,调用方据此静置(留一条跑不起来的动画会让渲染层空转)。
        expectEqual(MenuBarMarquee.progressFillRamp(positionMs: 60_000, durationMs: 180_000,
                                                    rate: 0, fullLength: h) == nil,
                    true, "进度动画: 暂停(rate 0)没有行程")
        expectEqual(MenuBarMarquee.progressFillRamp(positionMs: 180_000, durationMs: 180_000,
                                                    rate: 1, fullLength: h) == nil,
                    true, "进度动画: 已经放完没有行程")
        expectEqual(MenuBarMarquee.progressFillRamp(positionMs: 60_000, durationMs: 0,
                                                    rate: 1, fullLength: h) == nil,
                    true, "进度动画: 曲长未知没有行程")
        expectEqual(MenuBarMarquee.progressFillRamp(positionMs: 60_000, durationMs: 180_000,
                                                    rate: 1, fullLength: 0) == nil,
                    true, "进度动画: 图标高度为 0(取不到图)没有行程")
    }

    // ---- 菜单栏跑马灯:按这一句的停留时长配速 ----
    //
    // 现象是的:"一句歌词比较长的时候滚动太慢，还没滚到底就切换到下一行了"。
    // 根因是速度写死成每秒 4 个字，跟这一句实际能显示多久完全脱钩——句子越长越看不到后半截。
    //
    // 下面这组断言把"能不能滚完"这件事本身钉死：不是断言某个速度数字，而是断言
    // **首停 + 走完全程 + 尾停 ≤ 这一句的停留时长**。
    do {
        /// 一句中文歌词的典型参数：13pt 菜单栏字，一个汉字约 13pt 宽。
        let charWidth: CGFloat = 13
        /// 用户设的显示宽度（默认档位附近）。
        let windowWidth: CGFloat = 80

        /// 这一句画出来有多宽 → 要滚多远。
        func maxOffset(chars: Int) -> CGFloat { CGFloat(chars) * charWidth - windowWidth }

        /// **滚到末尾**要多久（首停 + 走完全程）。这才是"看不看得到整句"的判据 ——
        /// 尾停是走完之后停在末尾等着换句，它超出 dwell 是故意的（见 loopGuardSeconds）。
        func finishTime(chars: Int, dwell: Double?) -> Double {
            let offset = maxOffset(chars: chars)
            let p = MenuBarMarquee.pacing(
                maxOffset: offset, averageCharWidth: charWidth, dwellSeconds: dwell)
            return p.headHoldSeconds + Double(offset / p.pointsPerSecond)
        }

        /// 以最快可读速度（上限）走完全程要多久 —— 比这还短的停留时长，物理上就滚不完。
        func travelAtCap(chars: Int) -> Double {
            Double(maxOffset(chars: chars) / (MenuBarMarquee.maxCharsPerSecond * charWidth))
        }

        // 不知道停留多久 → 完全维持改动之前的行为（这条是防回归：菜单栏歌词在拿不到
        // 歌词时间轴的场景下不该突然变快）。
        let unknown = MenuBarMarquee.pacing(
            maxOffset: 300, averageCharWidth: charWidth, dwellSeconds: nil)
        expectEqual(unknown.pointsPerSecond, MenuBarMarquee.baseCharsPerSecond * charWidth,
                    "配速: 不知道停留时长时用基准速度")
        expectEqual(unknown.headHoldSeconds, MenuBarMarquee.baseHoldSeconds, "配速: 未知时首停 1.5 秒")
        expectEqual(unknown.tailHoldSeconds, MenuBarMarquee.baseHoldSeconds, "配速: 未知时尾停 1.5 秒")

        // 那一类：30 字的长句，只显示 4 秒。
        //
        // 改动之前：速度 52pt/s，走完 310pt 要 5.96 秒，加上开头那 1.5 秒共 7.46 秒 ——
        // 而这一句 4 秒就换掉了，只滚过大约四成，后半截永远看不到。
        expectEqual(finishTime(chars: 30, dwell: nil) > 4.0, true,
                    "配速: 长句 + 固定速度确实滚不完（这就是被报的 bug）")
        expectEqual(finishTime(chars: 30, dwell: 4.0) <= 4.0 + 0.001, true,
                    "配速: 30 字长句在 4 秒内滚得完（\(finishTime(chars: 30, dwell: 4.0)) 秒）")

        // 扫一片真实取值范围。判据不是"全都滚得完"——句子长到一定程度、时间短到一定程度，
        // 在**可读速度上限之内**physically 就是走不完。所以断言的是那条真正的不变式：
        // **只要在上限速度下走得完，就必须走完**。
        var missed: [String] = []
        for chars in [12, 18, 24, 30, 40, 60] {
            for dwell in [2.0, 2.5, 3.0, 4.0, 5.0, 8.0, 12.0] {
                guard travelAtCap(chars: chars) <= dwell else { continue } // 物理上不可能，跳过
                if finishTime(chars: chars, dwell: dwell) > dwell + 0.001 {
                    missed.append("\(chars)字/\(dwell)秒")
                }
            }
        }
        expectEqual(missed, [], "配速: 只要上限速度内走得完就一定走完")

        // 句尾预留(现象是"一到最后一个字就马上到下一句了"):时间允许时,
        // 滚动必须比换句**提前** tailReadSeconds 走完,让末尾几个字来得及读。
        // 30 字 / 6 秒:改动前 travel 吃满 dwell - head,恰好 6.0 秒走完、尾停为 0。
        expectEqual(finishTime(chars: 30, dwell: 6.0)
                        <= 6.0 - MenuBarMarquee.tailReadSeconds + 0.001, true,
                    "配速: 时间允许时提前 \(MenuBarMarquee.tailReadSeconds) 秒滚完,句尾留得住"
                        + "(\(finishTime(chars: 30, dwell: 6.0)) 秒)")
        // 时间紧时尾停先让路(先于首停),整句可见仍然优先:2.1 秒里 30 字撞着上限刚好
        // 走得完,不能为了句尾预留把滚动挤到滚不完。
        expectEqual(finishTime(chars: 30, dwell: 2.1) <= 2.1 + 0.001, true,
                    "配速: 时间紧时尾停让路,不挤掉滚动本身")

        // 停留时间很长的句子不该被拖快——那是现有观感，没人抱怨，不动它。
        let roomy = MenuBarMarquee.pacing(
            maxOffset: maxOffset(chars: 14), averageCharWidth: charWidth, dwellSeconds: 20)
        expectEqual(roomy.pointsPerSecond, MenuBarMarquee.baseCharsPerSecond * charWidth,
                    "配速: 时间充裕时仍走基准速度，不会无谓地甩快")
        // 而且**只滚一轮**：走完就停在末尾等着换句，不会反复从头再来（那样很闹）。
        expectEqual(roomy.headHoldSeconds + Double(maxOffset(chars: 14) / roomy.pointsPerSecond)
                        + roomy.tailHoldSeconds >= 20, true,
                    "配速: 时间充裕时一句只滚一轮，不会循环重来")

        // 首尾停顿必须跟着句子时长缩：一句只显示 2 秒时，照搬 1.5+1.5 等于根本没滚。
        let tight = MenuBarMarquee.pacing(
            maxOffset: maxOffset(chars: 30), averageCharWidth: charWidth, dwellSeconds: 2.0)
        expectEqual(tight.headHoldSeconds < 2.0, true, "配速: 短句的开头停顿不会吃光整句时间")

        // 速度有上限，不会为了滚完把字甩成残影。
        let absurd = MenuBarMarquee.pacing(
            maxOffset: maxOffset(chars: 120), averageCharWidth: charWidth, dwellSeconds: 2.0)
        expectEqual(absurd.pointsPerSecond <= MenuBarMarquee.maxCharsPerSecond * charWidth,
                    true, "配速: 速度不超过每秒 12 个字的上限")
        // 而撞到上限之后它**确实滚不完** —— 这是明知的取舍，钉在这里免得以后被当成 bug 去"修"：
        // 比起把字甩成一片糊影，宁可少看几个字。
        expectEqual(finishTime(chars: 120, dwell: 2.0) > 2.0, true,
                    "配速: 极端长句撞上限后滚不完（已知且接受的取舍）")
        // 这种情况下开头那一停必须让到 0 —— 一秒都不该浪费在"停着"上。
        expectEqual(absurd.headHoldSeconds, 0, "配速: 时间不够时开头那一停让到 0")

        // 停留时间短到连停顿都塞不下时，不能除以一个≈0 的数算出无穷大速度。
        let sliver = MenuBarMarquee.pacing(
            maxOffset: 300, averageCharWidth: charWidth, dwellSeconds: 0.06)
        expectEqual(sliver.pointsPerSecond.isFinite && sliver.pointsPerSecond > 0, true,
                    "配速: 停留时间极短也算得出有限速度")

        // 关键帧和逐帧采样在**首尾不等长**时也必须描述同一段运动（上一组只验了等长的情况）。
        let pacing = MenuBarMarquee.pacing(
            maxOffset: maxOffset(chars: 30), averageCharWidth: charWidth, dwellSeconds: 4.0)
        let offset = maxOffset(chars: 30)
        guard let frames = MenuBarMarquee.scrollKeyframes(
            maxOffset: offset, pointsPerSecond: pacing.pointsPerSecond,
            headHoldSeconds: pacing.headHoldSeconds, tailHoldSeconds: pacing.tailHoldSeconds) else {
            expectEqual(true, false, "配速: 该滚的参数却没有关键帧")
            fatalError("unreachable")
        }
        func interpolate(_ elapsed: Double) -> CGFloat {
            var t = elapsed.truncatingRemainder(dividingBy: frames.duration)
            if t < 0 { t += frames.duration }
            let normalized = t / frames.duration
            for i in 1 ..< frames.keyTimes.count {
                let t0 = frames.keyTimes[i - 1], t1 = frames.keyTimes[i]
                guard normalized <= t1 else { continue }
                guard t1 > t0 else { return frames.offsets[i] }
                let ratio = (normalized - t0) / (t1 - t0)
                return frames.offsets[i - 1] + (frames.offsets[i] - frames.offsets[i - 1]) * CGFloat(ratio)
            }
            return frames.offsets[frames.offsets.count - 1]
        }
        var worst = 0.0
        for i in 0 ... 200 {
            let elapsed = Double(i) / 25
            let reference = MenuBarMarquee.scrollOffset(
                elapsed: elapsed, maxOffset: offset, pointsPerSecond: pacing.pointsPerSecond,
                headHoldSeconds: pacing.headHoldSeconds, tailHoldSeconds: pacing.tailHoldSeconds)
            worst = max(worst, abs(Double(interpolate(elapsed) - reference)))
        }
        expectEqual(worst < 0.001, true, "配速: 首尾不等长时关键帧仍与逐帧采样一致(最大偏差 \(worst))")

        // ---- 提前量:开唱之前一步都不许滚 ----
        //
        // 现象是的:「已经到下一行了,但是还没开始染色的时候不需要滚动,现在是会滚」。单行展示面
        // 会在上一句唱完、本句还没开唱之前就把本句亮出来(CompactLyricLead.revealMs,最长 5 秒),
        // 那段时间它是**没有染色**的;而 head 原来只看 baseHoldSeconds(1.5 秒),提前量一超过它,
        // 一句还没开唱的歌词就自己先滚起来了。实测提前量平均 0.90s、p90 1.75s、p95 3.03s
        // (12893 个行间隙),所以这不是边缘情况。
        //
        // 下面这组断言钉的是三件事:① 提前量之内绝不滚;② 提前量为 0 时逐字段维持旧行为;
        // ③ 扣掉提前量之后"能滚完就必须滚完"(提前量不能变成放弃滚完的借口)。

        /// 滚到末尾要多久(首停 + 走完全程),带提前量的版本。
        func finishTimeLed(chars: Int, dwell: Double?, lead: Double) -> Double {
            let offset = maxOffset(chars: chars)
            let p = MenuBarMarquee.pacing(
                maxOffset: offset, averageCharWidth: charWidth, dwellSeconds: dwell,
                leadInSeconds: lead)
            return p.headHoldSeconds + Double(offset / p.pointsPerSecond)
        }

        // ① 首停必须**至少**盖住提前量 —— 这就是"开唱之前不滚"落到参数上的形状。
        //    取值覆盖实测分布(中位 0.22、均值 0.90、p90 1.75、p95 3.03)和上限 5.0。
        var scrolledTooEarly: [String] = []
        var loopedTooSoon: [String] = []
        for lead in [0.0, 0.22, 0.9, 1.75, 3.03, 5.0] {
            for dwell in [2.0, 3.0, 4.0, 6.0, 12.0, 30.0] where dwell > lead {
                for chars in [12, 30, 60, 120] {
                    let p = MenuBarMarquee.pacing(
                        maxOffset: maxOffset(chars: chars), averageCharWidth: charWidth,
                        dwellSeconds: dwell, leadInSeconds: lead)
                    if p.headHoldSeconds + 1e-9 < lead {
                        scrolledTooEarly.append("\(chars)字/\(dwell)秒/提前\(lead)秒"
                            + "→首停\(p.headHoldSeconds)")
                    }
                    // 顺手钉住"一轮盖住整个显示窗口":提前量是折进首停的,而滚动动画
                    // repeatCount = .infinity —— 一旦周期短于显示窗口,第二轮会在句子还在唱
                    // 的时候把首停(现在含提前量,最长 5 秒)**再停一遍**,末尾几个字闪一下跳回
                    // 开头。loopGuardSeconds 那条老约束在带提前量时同样不能破。
                    let cycle = p.headHoldSeconds
                        + Double(maxOffset(chars: chars) / p.pointsPerSecond) + p.tailHoldSeconds
                    if cycle + 1e-9 < dwell + MenuBarMarquee.loopGuardSeconds {
                        loopedTooSoon.append("\(chars)字/\(dwell)秒/提前\(lead)秒→周期\(cycle)")
                    }
                }
            }
        }
        expectEqual(scrolledTooEarly, [], "配速: 提前量之内一步都不滚(首停 >= 提前量)")
        expectEqual(loopedTooSoon, [], "配速: 带提前量时一轮仍盖住显示窗口,不会在句中循环重停")

        // ② 提前量为 0 时必须跟改动前**逐字段**一致 —— 绝大多数换行(中位间隙 0.22s)靠这条
        //    保证观感没被顺手改掉;行级 LRC 的提前量恒为 0,整条也走这一档。
        var drifted: [String] = []
        for chars in [12, 30, 60] {
            for dwell in [nil, 2.0, 4.0, 8.0, 20.0] as [Double?] {
                let before = MenuBarMarquee.pacing(
                    maxOffset: maxOffset(chars: chars), averageCharWidth: charWidth,
                    dwellSeconds: dwell)
                let after = MenuBarMarquee.pacing(
                    maxOffset: maxOffset(chars: chars), averageCharWidth: charWidth,
                    dwellSeconds: dwell, leadInSeconds: 0)
                if before != after { drifted.append("\(chars)字/\(String(describing: dwell))") }
            }
        }
        expectEqual(drifted, [], "配速: 提前量为 0 时跟改动前逐字段一致")

        // ③ 扣掉提前量之后只要走得完就必须走完 —— 抬高 head 之后 travel 是从 dwell 里扣掉
        //    head 算的,所以不能滚的那段时间是**自动**从行程里去掉的,不会重蹈
        //    那个"按偏大的 dwell 配速、长句只滚出开头一小截"的坑。
        var missedWithLead: [String] = []
        for chars in [12, 18, 24, 30, 40] {
            for lead in [0.22, 0.9, 1.75, 3.0] {
                for dwell in [3.0, 4.0, 6.0, 8.0, 12.0] {
                    guard lead + travelAtCap(chars: chars) <= dwell else { continue } // 物理上不可能
                    if finishTimeLed(chars: chars, dwell: dwell, lead: lead) > dwell + 0.001 {
                        missedWithLead.append("\(chars)字/\(dwell)秒/提前\(lead)秒")
                    }
                }
            }
        }
        expectEqual(missedWithLead, [], "配速: 扣掉提前量之后能滚完的就一定滚完")

        // 一整轮(首停+行程+尾停)仍然覆盖整个显示窗口 —— 否则换句之前会先循环回开头,
        // 末尾几个字闪一下就跳走(loopGuardSeconds 那条老约束,提前量不能把它破掉)。
        let led = MenuBarMarquee.pacing(
            maxOffset: maxOffset(chars: 30), averageCharWidth: charWidth,
            dwellSeconds: 8.0, leadInSeconds: 5.0)
        expectEqual(led.headHoldSeconds, 5.0, "配速: 提前量 5 秒时首停就是 5 秒")
        expectEqual(led.headHoldSeconds + Double(maxOffset(chars: 30) / led.pointsPerSecond)
                        + led.tailHoldSeconds >= 8.0, true,
                    "配速: 带提前量时一整轮仍覆盖显示窗口,不会在换句前循环回开头")

        // 不知道停留多久那条路(最后一句/拿不到时间轴)也要等到开唱 —— 它原来固定 1.5 秒。
        let unknownLed = MenuBarMarquee.pacing(
            maxOffset: 300, averageCharWidth: charWidth, dwellSeconds: nil, leadInSeconds: 3.0)
        expectEqual(unknownLed.headHoldSeconds, 3.0, "配速: 停留时长未知时也要等到开唱才滚")

        // 脏数据:提前量比 revealMs 还长(上游时钟/时间轴出错)。head 是**死等**,不钳住的话
        // 一次脏数据就能把跑马灯钉死不动。
        let overlong = MenuBarMarquee.pacing(
            maxOffset: 300, averageCharWidth: charWidth, dwellSeconds: 2.0, leadInSeconds: 9.0)
        expectEqual(overlong.headHoldSeconds, Double(CompactLyricLead.revealMs) / 1000,
                    "配速: 提前量超出 revealMs 被钳住,不会把跑马灯钉死")
        expectEqual(overlong.pointsPerSecond.isFinite && overlong.pointsPerSecond > 0
                        && overlong.tailHoldSeconds >= 0, true,
                    "配速: 提前量脏数据下参数仍然有限且非负")
        // 负数(时钟回拨)按 0 处理,不能算出负的首停。
        expectEqual(MenuBarMarquee.pacing(maxOffset: 300, averageCharWidth: charWidth,
                                          dwellSeconds: 4.0, leadInSeconds: -3.0),
                    MenuBarMarquee.pacing(maxOffset: 300, averageCharWidth: charWidth,
                                          dwellSeconds: 4.0),
                    "配速: 提前量为负(时钟回拨)时按 0 处理")

        // 带提前量的关键帧同样必须跟逐帧采样描述同一段运动 —— 上面两组只验了提前量为 0 的情况,
        // 而 CA 那边真正跑的就是这条关键帧。
        /// 关键帧线性插值(CA 的 .linear 就是这么算的)。刻意不跟上面那个同名 helper 合并:
        /// 它捕获的是上面那组 frames,而**同一个文件里已经有两个 interpolate**了,再抽一层
        /// 公共函数只会让"这条断言在验哪一组关键帧"更难看清。
        func interpolateLed(_ frames: MenuBarMarquee.ScrollKeyframes, _ elapsed: Double) -> CGFloat {
            var t = elapsed.truncatingRemainder(dividingBy: frames.duration)
            if t < 0 { t += frames.duration }
            let normalized = t / frames.duration
            for i in 1 ..< frames.keyTimes.count {
                let t0 = frames.keyTimes[i - 1], t1 = frames.keyTimes[i]
                guard normalized <= t1 else { continue }
                guard t1 > t0 else { return frames.offsets[i] }
                let ratio = (normalized - t0) / (t1 - t0)
                return frames.offsets[i - 1] + (frames.offsets[i] - frames.offsets[i - 1]) * CGFloat(ratio)
            }
            return frames.offsets[frames.offsets.count - 1]
        }
        guard let ledFrames = MenuBarMarquee.scrollKeyframes(
            maxOffset: maxOffset(chars: 30), pointsPerSecond: led.pointsPerSecond,
            headHoldSeconds: led.headHoldSeconds, tailHoldSeconds: led.tailHoldSeconds) else {
            expectEqual(true, false, "配速: 带提前量该滚的参数却没有关键帧")
            fatalError("unreachable")
        }
        var ledWorst = 0.0
        for i in 0 ... 400 {
            let elapsed = Double(i) / 25
            let reference = MenuBarMarquee.scrollOffset(
                elapsed: elapsed, maxOffset: maxOffset(chars: 30),
                pointsPerSecond: led.pointsPerSecond,
                headHoldSeconds: led.headHoldSeconds, tailHoldSeconds: led.tailHoldSeconds)
            ledWorst = max(ledWorst, abs(Double(interpolateLed(ledFrames, elapsed) - reference)))
        }
        expectEqual(ledWorst < 0.001, true,
                    "配速: 带提前量时关键帧仍与逐帧采样一致(最大偏差 \(ledWorst))")
        // 提前量走完之前偏移必须**恒为 0**(这是"没染色不滚"最直接的形状)。
        var movedEarly: [String] = []
        for i in 0 ... 50 {
            let elapsed = 5.0 * Double(i) / 50
            let offset = MenuBarMarquee.scrollOffset(
                elapsed: elapsed, maxOffset: maxOffset(chars: 30),
                pointsPerSecond: led.pointsPerSecond,
                headHoldSeconds: led.headHoldSeconds, tailHoldSeconds: led.tailHoldSeconds)
            if offset != 0 { movedEarly.append("\(elapsed)s→\(offset)") }
        }
        expectEqual(movedEarly, [], "配速: 提前量 5 秒之内偏移恒为 0")
    }

    // MARK: - MarqueeMath:跑马灯溢出判定 + 右端渐隐带
    //
    // 歌词行右边紧挨一枚封面时,长歌词停在开头 hold 的那段时间里末端被硬切在间隙上,分不清是裁掉了还是被封面盖住;
    // 所以给那一端一条渐隐带,判据下沉到这里以便钉死边界。
    do {

        // ① 溢出判定与 4pt 死区
        expectEqual(M.overflow(contentWidth: 400, containerWidth: 286), 114, "overflow: 正数=装不下")
        expectEqual(M.overflow(contentWidth: 200, containerWidth: 286), -86, "overflow: 负数=装得下")
        expectEqual(M.isOverflowing(contentWidth: 400, containerWidth: 286), true, "溢出")
        expectEqual(M.isOverflowing(contentWidth: 200, containerWidth: 286), false, "装得下")
        expectEqual(M.isOverflowing(contentWidth: 290, containerWidth: 286), false,
                    "死区:只多 4pt 不算溢出(滚起来只是抖一下)")
        expectEqual(M.isOverflowing(contentWidth: 290.5, containerWidth: 286), true,
                    "死区是严格大于 4pt")

        expectEqual(M.isOverflowing(contentWidth: 400, containerWidth: 0), false,
                    "容器宽度还没测出来(首帧 0)时一律不算溢出——否则 distance 恒等于内容宽")

        // ② 渐隐带只在「溢出 + 停在开头」时给
        let fade: CGFloat = 10
        let lyricRow: CGFloat = 286   // 灵动岛稳态歌词区:360 - 32(padding) - 32(封面) - 10(间距)
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 400,
                                        containerWidth: lyricRow, offset: 0), 10,
                    "停在开头且溢出:给满宽渐隐——这正是用户看到「被封面挡住」的那一帧")
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 400,
                                        containerWidth: lyricRow, offset: 114), 0,
                    "滚到末端:必须不渐隐,否则真正的最后一个字被淡掉(信息损失,不是观感)")
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 400,
                                        containerWidth: lyricRow, offset: 50), 0,
                    "滚动途中不渐隐:文字在动,观感是滚过去而不是被挡住")
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 200,
                                        containerWidth: lyricRow, offset: 0), 0,
                    "短歌词装得下:右端不能莫名淡出")
        expectEqual(M.trailingFadeWidth(configured: 0, contentWidth: 400,
                                        containerWidth: lyricRow, offset: 0), 0,
                    "调用点没开渐隐(默认 0,顶行歌名/歌手走这条)")

        // ③ 容器被形态过渡插值到很窄时按一半封顶
        //    灵动岛收起态卡片 = notchWidth + 2*34 + 20;notchWidth=0 的屏上只有 88pt,
        //    歌词区在弹簧插值里会一路掠过十几 pt,不封顶那几帧整行会被渐隐糊掉。
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 400,
                                        containerWidth: 14, offset: 0), 7,
                    "极窄容器:渐隐带按容器一半封顶")
        expectEqual(M.trailingFadeWidth(configured: fade, contentWidth: 400,
                                        containerWidth: 30, offset: 0), 10,
                    "容器 30pt 已经容得下 10pt 渐隐带,不必封顶")

        // 量宽度按「文字 + 字体 + 标的语言」记住(源码契约):换句那一刻各面会把同一批字反复量好几遍
        do {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            let renderer = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/MenuBar/MenuBarMarqueeRenderer.swift"),
                                        encoding: .utf8)) ?? ""
            expectEqual(renderer.isEmpty, false, "量宽(契约): 读到源码")
            expectEqual(sourceBytes(renderer, contain: "let key = WidthKey(text: text, font: font, language: LyricTypesetting.language(for: text, translation: translation),"),
                        true, "量宽(契约): 键里带标的语言 —— 换日文歌 / 繁体设置会换字形,宽度跟着变")
            expectEqual(sourceBytes(renderer, contain: "if let cached = widthMemo[key] { return cached }"), true,
                        "量宽(契约): 量过的直接用")
        }

        // ④ 图层版跑马灯的周期(MarqueeCycle):关键帧逐段复刻 MarqueeText 的滚动循环
        expectEqual(M.cycle(contentWidth: 200, containerWidth: 286) == nil, true, "周期: 装得下没有周期")
        expectEqual(M.cycle(contentWidth: 290, containerWidth: 286) == nil, true, "周期: 死区以内没有周期")
        if let c = M.cycle(contentWidth: 607.5, containerWidth: 314.25) {
            func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
            expectEqual(near(Double(c.distance), 293.25), true, "周期: 距离 = 内容宽 − 容器宽")
            expectEqual(near(c.travel, 293.25 / 24), true, "周期: 每秒滚 24 点")
            expectEqual(near(c.period, 2.2 + c.travel + 1.1), true, "周期: 开头停 2.2 秒 + 滚 + 末尾停 1.1 秒")
            expectEqual(c.offsets, [0, 0, c.distance, c.distance], "周期: 开头静止、滚到底、末尾静止")
            expectEqual(c.keyTimes.first, 0, "周期: 关键帧从 0 开始")
            expectEqual(c.keyTimes.last, 1, "周期: 关键帧到 1 结束")
            expectEqual(near(c.keyTimes[1] * c.period, 2.2), true, "周期: 开头停够 2.2 秒才起滚")
            expectEqual(near(c.keyTimes[2] * c.period, 2.2 + c.travel), true, "周期: 滚完一遍接末尾停顿")
            // 首轮开头只停 1.1 秒(同 MarqueeText 首轮)
            expectEqual(c.offset(at: c.firstCycleTimeOffset + 1.0), 0, "周期: 首轮起播 1.0 秒时还停在开头")
            expectEqual(c.offset(at: c.firstCycleTimeOffset + 1.2) > 0, true, "周期: 首轮起播 1.1 秒后起滚")
            expectEqual(near(Double(c.offset(at: 2.2 + c.travel / 2)), Double(c.distance) / 2), true, "周期: 匀速,走一半时间滚一半")
            expectEqual(c.offset(at: 2.2 + c.travel + 1.0), c.distance, "周期: 滚到底停 1.1 秒")
            expectEqual(c.offset(at: c.period + 0.5), 0, "周期: 末尾停完瞬时回开头")
            expectEqual(c.offset(at: c.period + 2.1), 0, "周期: 之后每轮开头停 2.2 秒")
            let fades = c.fadeKeyframes(leading: 24, trailing: 32)
            expectEqual(fades.keyTimes.count == 5 && fades.leading.count == 5 && fades.trailing.count == 5, true,
                        "周期渐隐: 比滚动多一帧(左端长满那一刻)")
            expectEqual(fades.leading, [0, 0, 24, 24, 24], "周期渐隐: 左端开头为 0、滚出 24 点长满、之后不变")
            expectEqual(fades.trailing[0] == 32 && fades.trailing[1] == 32 && fades.trailing[3] == 0 && fades.trailing[4] == 0, true,
                        "周期渐隐: 右端开头满宽、滚到底为 0")
            expectEqual(near(fades.keyTimes[2] * c.period, 2.2 + c.travel * 24 / Double(c.distance)), true,
                        "周期渐隐: 左端在滚出 24 点那一刻长满")
            expectEqual(near(Double(fades.trailing[2]), 32 * (1 - 24 / Double(c.distance))), true,
                        "周期渐隐: 多出来那一帧右端仍在线性收窄的线上")
            expectEqual(near(fades.keyTimes[1], c.keyTimes[1]) && near(fades.keyTimes[3], c.keyTimes[2]) && fades.keyTimes[4] == 1, true,
                        "周期渐隐: 其余几帧跟滚动同一条时间线")
            expectEqual(c.leadingFade(forOffset: 0, full: 24), 0, "周期渐隐: 停在开头左端不淡")
            expectEqual(c.leadingFade(forOffset: 10, full: 24), 10, "周期渐隐: 滚出多远淡多宽")
            expectEqual(c.leadingFade(forOffset: 100, full: 24), 24, "周期渐隐: 到满宽封顶")
            let short = MarqueeCycle(distance: 10, travel: 10.0 / 24, hold: 1.1).fadeKeyframes(leading: 24, trailing: 32)
            expectEqual(short.keyTimes.count, 4, "周期渐隐: 滚不满 24 点时不加那一帧")
            expectEqual(short.leading, [0, 0, 10, 10], "周期渐隐: 滚不满 24 点时左端只长到滚出去的距离")
            expectEqual(MarqueeCycle(distance: 293, travel: 293.0 / 24, hold: 1.1).fadeKeyframes(leading: 0, trailing: 32).leading,
                        [0, 0, 0, 0], "周期渐隐: 不要左端渐隐时恒为 0、也不加帧")
            expectEqual(near(Double(c.trailingFade(forOffset: c.distance / 2, full: 32)), 16), true, "周期: 渐隐带跟滚动一起线性收窄")
            expectEqual(c.resumeTime(forOffset: 0), c.firstCycleTimeOffset, "周期: 停在开头,接着播时先停 1.1 秒")
            expectEqual(near(c.resumeTime(forOffset: c.distance), 2.2 + c.travel), true, "周期: 停在末端,接着播从末尾停顿起")
            let quarter = c.distance / 4
            expectEqual(near(Double(c.offset(at: c.resumeTime(forOffset: quarter))), Double(quarter)), true,
                        "周期: 中途停住,接着播从同一个偏移起")
            // 只滚一遍(灵动岛 / 悬浮歌词的歌词行)
            expectEqual(near(c.singlePassEnd, 2.2 + c.travel), true, "只滚一遍: 首轮滚到底那一刻停住")
            expectEqual(c.singlePassOffsets, [0, 0, c.distance], "只滚一遍: 开头静止、滚到底")
            expectEqual(near(c.singlePassKeyTimes[1] * (1.1 + c.travel), 1.1) && c.singlePassKeyTimes.last == 1, true,
                        "只滚一遍: 开头停 1.1 秒才起滚,末帧就是滚到底")
            let single = c.singlePassFadeKeyframes(leading: 24, trailing: 32)
            expectEqual(single.leading, [0, 0, 24, 24], "只滚一遍渐隐: 左端开头为 0、滚出 24 点长满")
            expectEqual(single.trailing.first == 32 && single.trailing.last == 0 && single.keyTimes.last == 1, true,
                        "只滚一遍渐隐: 右端开头满宽、滚到底为 0,没有末尾停顿那一帧")
            expectEqual(near(single.keyTimes[2] * (1.1 + c.travel), 1.1 + c.travel * 24 / Double(c.distance)), true,
                        "只滚一遍渐隐: 左端在滚出 24 点那一刻长满")
            // 宿主变宽变窄时换周期接着播
            if let wider = M.cycle(contentWidth: 607.5, containerWidth: 414.25) {
                expectEqual(near(c.carry(c.firstCycleTimeOffset + 0.5, to: wider), c.firstCycleTimeOffset + 0.5), true,
                            "换周期: 开头停着时保留已经停了多久")
                let mid = 2.2 + 100.0 / 24
                expectEqual(near(Double(wider.offset(at: c.carry(mid, to: wider))), 100), true, "换周期: 滚动中按此刻的偏移接上")
                let deep = 2.2 + 250.0 / 24
                expectEqual(near(c.carry(deep, to: wider), wider.singlePassEnd), true, "换周期: 已滚过新距离就落到末尾停顿起点")
                expectEqual(near(c.carry(c.singlePassEnd + 0.4, to: wider), wider.singlePassEnd + 0.4), true,
                            "换周期: 末尾停着时保留已经停了多久")
                expectEqual(near(c.carry(c.period + mid, to: wider), c.carry(mid, to: wider)), true, "换周期: 按周期取模")
            } else {
                expectEqual(true, false, "换周期: 变宽后仍装不下应该有周期")
            }
        } else {
            expectEqual(true, false, "周期: 装不下应该有周期")
        }
    }

    // ---- 菜单栏悬停三键:排布与命中 ----
    //
    // hover 这件事本身没法离线验(要有真鼠标进出才触发 mouseEntered,ImageRenderer 造不出来),
    // 所以按 AGENTS.md 那条"把判据下沉进 Core + selftest 钉死"办:排在哪、点中哪一个全在
    // MenuBarHoverControls 里,UI 层只剩一层薄绑定。
    do {
        // 用 98pt 的窄歌词槽检查三键的居中与命中;接管门槛另在下面检查。
        let fixedSlot = CGRect(x: 0, y: 0, width: 98, height: 22)

        expectEqual(H.minimumWidth, 72, "三键总宽 = 24pt 一格 × 3(命中区连续,键之间没有死缝)")

        // ① 窄到装不下就**放弃接管**(返回 nil),而不是挤成一坨
        expectEqual(H.layout(in: CGRect(x: 0, y: 0, width: 71.9, height: 22)) == nil, true,
                    "悬停三键: 比总宽差一点点也不接管")
        expectEqual(H.layout(in: CGRect(x: 0, y: 0, width: 72, height: 22)) == nil, false,
                    "悬停三键: 刚好等于总宽就接管")
        // 自适应模式下一句 ♪ 的槽宽实测约 24.5pt、标准图标槽为 22pt —— 两者都必须不接管。
        expectEqual(H.layout(in: CGRect(x: 0, y: 0, width: 24.5, height: 22)) == nil, true,
                    "悬停三键: 自适应模式的 ♪ 占位槽(~24.5pt)不接管")
        expectEqual(H.layout(in: CGRect(x: 0, y: 0, width: 22, height: 22)) == nil, true,
                    "悬停三键: 标准图标槽(22pt)不接管")
        expectEqual(H.layout(in: CGRect(x: 0, y: 0, width: 200, height: 0)) == nil, true,
                    "悬停三键: 高度为 0(尺寸还没落定)不接管")
        expectEqual(H.layout(in: fixedSlot) == nil, false,
                    "悬停三键: 98pt 的窄歌词槽装得下")

        // 下面这些都要三个格子在手。用 if let 而不是 guard-return:这一节现在排在最后,
        // 用 return 早退的话以后谁在后面加一节就被静默跳过了(else 分支照旧大声失败)。
        if let rects = H.layout(in: fixedSlot),
           let prev = rects[.previous], let mid = rects[.playPause], let nxt = rects[.next] {
            // ② 三格等宽、纵向占满、整块居中
            expectEqual(rects.count, 3, "悬停三键: 恰好三个键")
            expectEqual(prev.width, 24, "悬停三键: 每格 24pt 宽")
            expectEqual(mid.height, 22, "悬停三键: 命中区纵向占满(菜单栏只有 22pt 高)")
            expectEqual(prev.minX, 13, "悬停三键: 98pt 槽里整块居中 → 左边距 (98-72)/2")
            expectEqual(nxt.maxX, 85, "悬停三键: 右边距与左边距对称")

            // ③ 左→右必须是 上一曲 / 播放暂停 / 下一曲 —— 画的顺序和测的顺序是同一份表,
            //    顺序反了就是"看着点下一曲、实际切上一曲"。
            expectEqual(prev.minX < mid.minX && mid.minX < nxt.minX, true,
                        "悬停三键: 左→右 = 上一曲 / 播放暂停 / 下一曲")

            // ④ 命中:三格紧邻,共享的那条边只算给右边那一格(CGRect.contains 是
            //    minX <= x < maxX),所以格与格之间**没有**不命中的缝
            expectEqual(H.control(at: CGPoint(x: 13, y: 11), in: rects), .previous,
                        "命中: 最左那一格的左边界算命中")
            expectEqual(H.control(at: CGPoint(x: 36.9, y: 11), in: rects), .previous,
                        "命中: 边界前一点点还在上一曲")
            expectEqual(H.control(at: CGPoint(x: 37, y: 11), in: rects), .playPause,
                        "命中: 共享边归右边那一格,缝里不落空")
            expectEqual(H.control(at: CGPoint(x: 61, y: 11), in: rects), .next,
                        "命中: 第三格的左边界算命中")
            expectEqual(H.control(at: CGPoint(x: 84.9, y: 11), in: rects), .next,
                        "命中: 右边界前一点点还在下一曲")

            // ⑤ 三个键之外**不命中** —— 那块空地要落回默认动作(弹面板),不能被吞掉
            expectEqual(H.control(at: CGPoint(x: 12.9, y: 11), in: rects) == nil, true,
                        "命中: 左侧留白不命中(要让给弹面板)")
            expectEqual(H.control(at: CGPoint(x: 85, y: 11), in: rects) == nil, true,
                        "命中: 右侧留白不命中")
            expectEqual(H.control(at: CGPoint(x: 40, y: 22), in: rects) == nil, true,
                        "命中: 上边界外不命中(contains 的 maxY 是开区间)")

            // ⑥ 结果必须**稳定**。同 OverlayControlHitTest 那条:字典遍历顺序不确定,靠
            //    "取第一个命中的字典项"会让结果随机,是最难查的一类 bug。这里的实现按
            //    allCases 顺序取,这条断言钉住它别退化回字典遍历。
            var seen = Set<MenuBarTransportControl?>()
            for _ in 1...50 { seen.insert(H.control(at: CGPoint(x: 37, y: 11), in: rects)) }
            expectEqual(seen.count, 1, "命中: 同一点跑 50 次结果必须一致,不随字典顺序变")

            // ⑦ 字形在命中格里居中 —— 画和测同一份格子算出来,不会"看着在这儿、点着在那儿"
            expectEqual(H.glyphRect(in: prev, side: 12),
                        CGRect(x: 19, y: 5, width: 12, height: 12),
                        "字形: 在 24×22 的格子里居中")
        } else {
            expectEqual(true, false, "悬停三键: 98pt 的窄歌词槽应当排得出三个键(排不出 = 门槛算错了)")
        }

        // ⑧ 开着「歌词旁的图标」时,三个键只占**歌词那一格**,图标那一块整个留给"弹面板"
        //    ("图标依旧保留…点击图标范围之后依旧是唤起面板")。
        //    这里直接喂一个偏在右侧的格子,模拟"图标在左"那一档:整项 218pt、图标(经典款
        //    20.5)+ 间距 5 占掉最左那 25.5,歌词格 = x 98.5 起、宽 100。
        let lyricsSlot = CGRect(x: 98.5, y: 0, width: 100, height: 22)
        if let rects = H.layout(in: lyricsSlot), let prev = rects[.previous], let nxt = rects[.next] {
            expectEqual(prev.minX, 112.5, "歌词格里居中: 左边距 = (100-72)/2 从格子左边起算,不是从按钮左边")
            expectEqual(nxt.maxX, 184.5, "歌词格里居中: 右端不越出歌词格")
            expectEqual(prev.minX >= lyricsSlot.minX && nxt.maxX <= lyricsSlot.maxX, true,
                        "三个键完全落在歌词格内(越界就会画到图标上)")
            expectEqual(H.control(at: CGPoint(x: 10, y: 11), in: rects) == nil, true,
                        "命中: 图标那一块不属于任何键(点它要落回弹面板)")
            expectEqual(H.control(at: CGPoint(x: 98.5, y: 11), in: rects) == nil, true,
                        "命中: 歌词格左边缘但在三个键左侧的留白,同样不命中")
        } else {
            expectEqual(true, false, "悬停三键: 100pt 宽的歌词格应当排得出三个键")
        }
        // 歌词格窄到放不下就不接管 —— 图标占掉一截之后这件事比整块判定更容易发生
        expectEqual(H.layout(in: CGRect(x: 98.5, y: 0, width: 60, height: 22)) == nil, true,
                    "悬停三键: 歌词格只有 60pt(图标占掉一截)时不接管")

        // ⑨ 歌词格本身怎么算(修"点暂停生效上一首")。
        //    那个 bug 是同一格算出了两套位置:歌词层按 plan 算(易失,被清了就答不出)、
        //    状态栏项按槽宽算。现在只有这一份算式,两个入口都调它 —— 下面这组数就是用户
        //    真机那套配置(固定宽度 100 + 经典款图标在左 20.5+5 + 歌词态内边距 = 槽宽),
        //    真机日志(**改动前**)实测歌词格 {34.5, 100}、三个键 48.5/72.5/96.5。
        //
        // 整块内容改成**贴按钮前缘**(原来居中),上面那组真机值整体左移 9pt ——
        //    那 9pt 是 18pt 系统内边距补偿被平分到左边的一半,实测它让这一项跟左邻居的间距
        //    比别的项宽出一截(对拍逐列量:相邻系统图标之间 23pt,方块图标到我们这枚 29.5pt)。
        //    下面这组是改动后的算式值;真机那组留在上面一行作为**改动前**的历史记录,别把它
        //    当成现值去对 —— 改动后没有重新在真机上量过三键坐标。
        let iconReserved: CGFloat = 20.5 + 5
        // 歌词态内边距从 18 降到 4(见 MenuBarStatusItem.lyricsSlotPadding),
        // 槽宽随之 143.5 → 129.5。下面用的就是改后的这组数。
        let lyricsPad: CGFloat = 4
        let slotW: CGFloat = 100 + iconReserved + lyricsPad          // = 129.5
        if let slot = H.lyricsSlot(buttonWidth: slotW, contentWidth: slotW - lyricsPad,
                                   reservedIconWidth: iconReserved, iconLeading: true) {
            expectEqual(slot.x, 25.5, "歌词格: 图标在左时从图标块之后起算(贴前缘,不再加左边距)")
            expectEqual(slot.width, 100, "歌词格: 宽度 = 整块内容 - 图标块 = 用户设的最大宽度")
            // 两个入口必须算出同一格:歌词层那边喂的是 plan.windowWidth + reserved,
            // 状态栏项那边喂的是 item.length - 系统内边距,数值相等 → 结果必须逐点相同。
            if let viaLabel = H.lyricsSlot(buttonWidth: slotW, contentWidth: 100 + iconReserved,
                                           reservedIconWidth: iconReserved, iconLeading: true) {
                expectEqual(viaLabel.x, slot.x, "歌词格: 两个入口(按 plan / 按槽宽)算出同一个 x")
                expectEqual(viaLabel.width, slot.width, "歌词格: 两个入口算出同一个宽度")
            } else {
                expectEqual(true, false, "歌词格: 按 plan 那条入口不该算不出来")
            }
            // 三个键落在这一格里 —— 跟真机日志那组数对上
            if let rects = H.layout(in: CGRect(x: slot.x, y: 0, width: slot.width, height: 22)),
               let prev = rects[.previous], let mid = rects[.playPause], let nxt = rects[.next] {
                expectEqual(prev.minX, 39.5, "那套配置: 上一曲格(= 改动前 48.5 − 9)")
                expectEqual(mid.minX, 63.5, "那套配置: 播放暂停格")
                expectEqual(nxt.minX, 87.5, "那套配置: 下一曲格")
                // 回归钉子:退回"把三个键在整个按钮里居中"会得到 36/60/84 —— 那是
                //    那个"点暂停生效上一首"的形状。
                // 这条钉子在之后**变钝了**:内容贴前缘后正确值 39.5 跟
                //    错误值 36 只差 3.5pt(改动前差 12.5pt)。差得少 = 真踩上去危害也小,
                //    但别再拿"差得远"当这条的说服力。
                expectNotEqual(prev.minX, 36, "上一曲格不能退回按整个按钮居中的 36")
            } else {
                expectEqual(true, false, "真机那套配置: 100pt 的歌词格应当排得出三个键")
            }
        } else {
            expectEqual(true, false, "歌词格: 129.5pt 的槽应当算得出歌词格")
        }
        // 图标在右:歌词格贴前缘,右边让给图标
        if let slot = H.lyricsSlot(buttonWidth: slotW, contentWidth: slotW - lyricsPad,
                                   reservedIconWidth: iconReserved, iconLeading: false) {
            expectEqual(slot.x, 0, "歌词格: 图标在右(或没图标)时贴按钮前缘")
            expectEqual(slot.width, 100, "歌词格: 宽度与图标在哪边无关")
        } else {
            expectEqual(true, false, "歌词格: 图标在右这一档也该算得出来")
        }
        // 没有图标:整块就是歌词格
        expectEqual(H.lyricsSlot(buttonWidth: 118, contentWidth: 100,
                                 reservedIconWidth: 0, iconLeading: false)?.width, 100,
                    "歌词格: 没开图标时整块内容都是歌词格")
        // 算不出来的两种退化:内容宽非正、图标把整块吃光
        expectEqual(H.lyricsSlot(buttonWidth: 143.5, contentWidth: 0,
                                 reservedIconWidth: 0, iconLeading: false) == nil, true,
                    "歌词格: 内容宽为 0 时算不出来(返回 nil,调用方据此不接管)")
        expectEqual(H.lyricsSlot(buttonWidth: 60, contentWidth: 25.5,
                                 reservedIconWidth: 25.5, iconLeading: true) == nil, true,
                    "歌词格: 图标把整块吃光时算不出来")
    }
    // ---- 菜单栏槽宽:短命行不改槽(只管收缩;两个方向对称) ----
    //
    // 钉的是那条不变式:只有"活得比静默窗长"的行才有资格改几何 —— 于是下一行的换行时刻
    // 必然已经离上次重建 ≥ 静默窗,它的槽宽变化一定在换行那一刻当场落地,不会拖到句中。
    //
    // 这条不变式 ~09-11 之间**是不成立的**:那时只有收缩过时长判据,加宽豁免,
    // 于是短命行照样能靠加宽烧掉配额。复采 39 次重建里 14 次落在静默窗地板上(必然在句中),
    // 其中 11 次是加宽。实测现行、两组统计和取舍理由都在 MenuBarSlotPolicy 的声明处。
    do {
        let P = MenuBarSlotPolicy.self
        let quiet: Double = 3

        // / 09-11 这两条实测样本的期望在 **翻回 false**:偏差
        // (64.49pt / 77.39pt)双双越过 `shortLineDriftCeiling`。时长判据本身没变,只是
        // 不再无条件 —— 理由、实测时间线见 MenuBarSlotPolicy.shortLineDriftCeiling。
        // 这两条的期望 **又翻回 true** —— 上限从 30 提到 120 之后
        // 64pt / 77pt 都落在上限之内了。翻转的依据是闪烁的实测代价(一次重建 = 250ms
        // 内容空窗),完整数据见 shortLineDriftCeiling。
        expectEqual(P.skipsResize(currentLength: 121.19, targetLength: 56.70,
                                  dwellSeconds: 1.24, quietSecs: quiet), true,
                    "上限 120: 短命 + 差 64pt 在上限内 —— 暂缓,等真正值得重建时一起落地")
        expectEqual(P.skipsResize(currentLength: 56.70, targetLength: 134.09,
                                  dwellSeconds: 0.5, quietSecs: quiet), true,
                    "上限 120: 短命 + 差 77pt 同样暂缓(加宽方向)")
        // 越过 120 才照改 —— 上限本身仍然在起作用,不是把判据废掉了。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 60,
                                  dwellSeconds: 1.0, quietSecs: quiet), false,
                    "上限 120: 差 140pt 越过上限,照缩(否则整首歌又会冻在一个宽度上)")
        // 上限之内才轮到时长判据:这才是"为一句马上消失的行省一次重建"真正成立的场合。
        expectEqual(P.skipsResize(currentLength: 121.19, targetLength: 121.19 - 20,
                                  dwellSeconds: 1.24, quietSecs: quiet), true,
                    "短命行不改槽: 短命 + 差 20pt(上限内)照旧跳过")
        expectEqual(P.skipsResize(currentLength: 121.19, targetLength: 121.19 + 20,
                                  dwellSeconds: 0.5, quietSecs: quiet), true,
                    "短命行不改槽: 加宽方向同样只在上限内跳过")
        // 活得够久的行照旧改,自适应模式该省的空间还是省、该加宽的还是加。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 100,
                                  dwellSeconds: 4.5, quietSecs: quiet), false,
                    "短命行不改槽: 活得比静默窗长的行照旧收窄")
        expectEqual(P.skipsResize(currentLength: 100, targetLength: 200,
                                  dwellSeconds: 4.5, quietSecs: quiet), false,
                    "短命行不改槽: 活得比静默窗长的行照旧加宽")
        // 边界:恰好等于静默窗算"够久"(它换到下一行时静默窗刚好走完,不拖累下一行)。两个方向都钉。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 100,
                                  dwellSeconds: quiet, quietSecs: quiet), false,
                    "短命行不改槽: 恰好等于静默窗的行不算短命(收缩)")
        expectEqual(P.skipsResize(currentLength: 100, targetLength: 200,
                                  dwellSeconds: quiet, quietSecs: quiet), false,
                    "短命行不改槽: 恰好等于静默窗的行不算短命(加宽)")
        // 幅度刻意压在偏差上限之内(±20pt),否则上限会抢先放行、时长边界根本测不到。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 180,
                                  dwellSeconds: quiet - 0.001, quietSecs: quiet), true,
                    "短命行不改槽: 差一点点没到静默窗就算短命(收缩)")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 220,
                                  dwellSeconds: quiet - 0.001, quietSecs: quiet), true,
                    "短命行不改槽: 差一点点没到静默窗就算短命(加宽)")
        // 时长取不到(dwell 为 nil)时一律照旧 —— 判据不成立就不该改变既有行为。两个方向都钉。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 100,
                                  dwellSeconds: nil, quietSecs: quiet), false,
                    "短命行不改槽: 算不出这一句会显示多久时照旧收窄")
        expectEqual(P.skipsResize(currentLength: 100, targetLength: 200,
                                  dwellSeconds: nil, quietSecs: quiet), false,
                    "短命行不改槽: 算不出这一句会显示多久时照旧加宽")
        // 宽度**完全没变**必须返回 false 而不是 true:那是"形态翻转、槽宽不动"
        // (text(223.5) 与 fixed(223.5)),要交给 present 的 needsRebuild 走 `render` 把新形态
        // 画对;返回 true 会改走 interim,丢掉逐字染色 / 进度图标 / 双排。
        expectEqual(P.skipsResize(currentLength: 150, targetLength: 150,
                                  dwellSeconds: 0.2, quietSecs: quiet), false,
                    "短命行不改槽: 宽度没变不算改槽(交给 needsRebuild 走 render)")

        // ---- 偏差上限:短命行也不许把槽宽甩开太远 ----
        //
        // 治的是"一首歌的句子**普遍**短于静默窗"这一档:原来的时长判据是无条件的,于是整首歌
        // 一次都不改槽宽,每一句都在一个不属于自己的槽里左对齐画,右边空一大片。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 - P.shortLineDriftCeiling + 0.01,
                                  dwellSeconds: 0.5, quietSecs: quiet), true,
                    "偏差上限: 短命 + 差一点点没到上限,还是跳过(收缩)")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 - P.shortLineDriftCeiling,
                                  dwellSeconds: 0.5, quietSecs: quiet), false,
                    "偏差上限: 短命 + 恰好等于上限就照缩")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 + P.shortLineDriftCeiling,
                                  dwellSeconds: 0.5, quietSecs: quiet), false,
                    "偏差上限: 加宽方向同一个上限")
        // 现场回归(01:01:23.463):189.19 的槽卡着不缩,这一句只要 113.21,
        // 右边空 76pt —— 用户当天圈图问过这一幕。
        //
        // **这条钉的期望当晚就翻了**,必须说清楚翻在哪:加上限那天它钉的是"必须放行"
        // (76 > 30);上限提到 120 之后 76 < 120,**这一幕不再被立刻修正**,槽会保持到下一次
        // 真正值得重建时。这是"闪烁 vs 留白"那笔交易里让出去的部分 —— 但让出去的是留白的
        // **持续时长**,不是幅度:37 拍模拟里留白最大值反而从 124pt 降到 111pt、均值 58→62pt,
        // 而重建从 17 次降到 6 次。要换掉的正是「每次重建都闪一下、时间有点长」这个观感,
        // 拿这一档换的就是那个。要退回去只改 shortLineDriftCeiling 一个数。
        expectEqual(P.skipsResize(currentLength: 189.192383, targetLength: 113.209375,
                                  dwellSeconds: 1.774, quietSecs: quiet), true,
                    "上限 120: 用户圈图那一幕现在暂缓 —— 换的是闪烁次数减 65%")
        // **推翻**了这里原来那条哨兵(原文:「偏差上限 = 地板收缩容差,
        // 两处必须同源」,理由是"地板判了该缩、执行层不许否决它")。推翻它的是闪烁的实测:
        // 逐帧截图量到**一次重建 = 约 250ms 的内容空窗**,而其中我们自己只占 4~12ms
        // (removeCreate + render),其余全是系统 MenuBarAgent 在重排 —— 少闪的唯一办法
        // 是少重建。两个常量回答的根本不是同一个问题:地板容差管**留白**(目标宽度该不该缩),
        // 这条上限管**闪烁**(一次改动值不值一次重建)。37 拍真实序列模拟:上限 30→120 时
        // 重建从 17 次降到 6 次(闪烁占比 4.6%→1.6%),而留白只从均值 58 动到 62pt。
        // 完整数据见 MenuBarSlotPolicy.shortLineDriftCeiling 的声明处。
        expectEqual(P.shortLineDriftCeiling > MenuBarSlotFloor.shrinkTolerance, true,
                    "偏差上限与地板容差**已解绑**:上限管闪烁(重建次数)、容差管留白,别再合并")
        expectEqual(P.shortLineDriftCeiling, 120,
                    "偏差上限钉在 120 —— 实测收益到顶的最小值(再大也不会更少重建)")

        // ---- 死区:太小的变化一律不值一次重建 ----
        // 收缩侧实测原样:text(250.749512) -> text(250.438477),0.31pt 也触发整项重建。
        expectEqual(P.skipsResize(currentLength: 250.749512, targetLength: 250.438477,
                                  dwellSeconds: 12, quietSecs: quiet), true,
                    "死区: 0.31pt 的亚像素收缩跳过,哪怕这一句活得很久")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 - P.minimumShrinkPoints + 0.01,
                                  dwellSeconds: 12, quietSecs: quiet), true,
                    "死区: 收缩差一点点没到门槛就跳过")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 - P.minimumShrinkPoints,
                                  dwellSeconds: 12, quietSecs: quiet), false,
                    "死区: 收缩恰好等于门槛就照常收缩")
        // 加宽侧 **也有死区**(原来这条断言的期望是 false)。实测原样:
        // text(222.909180) -> fixed(223.500000),0.59pt 的加宽也在重建。
        expectEqual(P.skipsResize(currentLength: 222.909180, targetLength: 223.5,
                                  dwellSeconds: 12, quietSecs: quiet), true,
                    "死区: 0.59pt 的加宽跳过,哪怕这一句活得很久")
        expectEqual(P.skipsResize(currentLength: 250.438477, targetLength: 250.749512,
                                  dwellSeconds: 0.5, quietSecs: quiet), true,
                    "死区: 同样 0.31pt,加宽方向现在也跳过")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 + P.minimumWidenPoints - 0.01,
                                  dwellSeconds: 12, quietSecs: quiet), true,
                    "死区: 加宽差一点点没到门槛就跳过")
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 200 + P.minimumWidenPoints,
                                  dwellSeconds: 12, quietSecs: quiet), false,
                    "死区: 加宽恰好等于门槛就照常加宽")
        // 两个方向取同一个数 —— "肉眼分辨不出来"的量级是同一个,没理由给两个值。
        expectEqual(P.minimumWidenPoints == P.minimumShrinkPoints, true,
                    "死区: 加宽与收缩共用同一个门槛")
        // 死区不累积:每次都跟**当前槽宽**比,连着几句各小一点,越过门槛就照常收缩。
        expectEqual(P.skipsResize(currentLength: 200, targetLength: 185,
                                  dwellSeconds: 12, quietSecs: quiet), false,
                    "死区: 相对当前槽宽累到 15pt 就照常收缩,不会永远缩不回去")
    }

    // 换句、开唱每次都会重走一遍呈现;按钮的样子没变就不重赋,免得 AppKit 给每块屏各重拍一次状态项快照。见 06 章决策 151。
    do {
        func redraws(content: Bool = false, sameImage: Bool = true, imageOnly: Bool = true, title: Bool = false) -> Bool {
            MenuBarSlotPolicy.redrawsButton(contentChanged: content, sameImage: sameImage, imageOnly: imageOnly, hasTitle: title)
        }
        expectEqual(redraws(), false, "菜单栏按钮: 样子没变不重赋")
        expectEqual(redraws(content: true), true, "菜单栏按钮: 图层内容变了要重赋(别的屏的快照靠它重拍)")
        expectEqual(redraws(sameImage: false), true, "菜单栏按钮: 换了图要重赋")
        expectEqual(redraws(imageOnly: false), true, "菜单栏按钮: 从文字换回图片要重赋")
        expectEqual(redraws(title: true), true, "菜单栏按钮: 标题还留着字要重赋")
        let item = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar/MenuBarStatusItem.swift"), encoding: .utf8)) ?? ""
        expectEqual(["private func showIcon(", "private func showFixedWidth("].allSatisfy {
            let body = sourceBody($0, in: item)
            return !body.isEmpty && !sourceHas(body, "button.image =") && sourceHas(body, "showImageOnly(button, image:")
        }, true, "菜单栏按钮: 图标和图层两条路都经 showImageOnly 赋图")
        expectEqual(sourceHas(item, "imagePosition == .imageOnly"), false,
                    "菜单栏按钮: 不拿读回来的摆法跟 .imageOnly 比(状态栏按钮读出来是 .imageOverlaps,去重会失效)")
    }

    // ---- 占位槽按「即将到来的那一句」定宽(现象是"同一行歌词会变化两次")----
    //
    // 占位文字的宽度跟即将到来的歌词无关,所以那一次槽宽必然要改;这条把它挪到歌词出现
    // **之前**,歌词一出现几何已经对了。理由、代价与实测原样见 MenuBarSlotPolicy.slotWidth。
    do {
        let P = MenuBarSlotPolicy.self
        let maxW: CGFloat = 205.5

        // 实测那一幕:占位「♪ 歌名」自己只要 94.42,下一句要 205.5 → 现在就开到 205.5。
        expectEqual(P.slotWidth(naturalWidth: 94.42, upcomingWidth: 205.5,
                                isPlaceholder: true, maxWidth: maxW), 205.5,
                    "占位定宽: 占位态按下一句撑宽")
        // 下一句比占位还窄时不缩 —— 占位文字自己得装得下。
        expectEqual(P.slotWidth(naturalWidth: 120, upcomingWidth: 60,
                                isPlaceholder: true, maxWidth: maxW), 120,
                    "占位定宽: 下一句更窄时保住占位文字自己的宽度")
        // 下一句超上限 → 夹到上限,跟它到时候那个 .fixed 槽算出同一个数。
        expectEqual(P.slotWidth(naturalWidth: 94.42, upcomingWidth: 400,
                                isPlaceholder: true, maxWidth: maxW), maxW,
                    "占位定宽: 下一句超上限就等于最大宽度(与 .fixed 槽同一个数)")
        // 歌词还没解析出来(拿不到下一句,调用方传 0)→ 退化成占位文字自己的宽度。
        expectEqual(P.slotWidth(naturalWidth: 94.42, upcomingWidth: 0,
                                isPlaceholder: true, maxWidth: maxW), 94.42,
                    "占位定宽: 取不到下一句时退化成占位文字自己的宽度")
        // 非占位态**原样返回**,连上限都不夹 —— 正常歌词句的槽宽口径一个字不动。
        expectEqual(P.slotWidth(naturalWidth: 187.03, upcomingWidth: 400,
                                isPlaceholder: false, maxWidth: maxW), 187.03,
                    "占位定宽: 非占位态不受这条影响(下一句再宽也不管)")
        expectEqual(P.slotWidth(naturalWidth: 300, upcomingWidth: 0,
                                isPlaceholder: false, maxWidth: maxW), 300,
                    "占位定宽: 非占位态连上限都不夹(口径由调用方原样保留)")
    }

    // ---- 「♪ 歌名」占槽兜底----
    //
    // 整首没歌词 / 还在搜的歌,菜单栏此前直接塌回小图标(灵动岛 / 悬浮歌词都有占位文案,唯它没有)。
    // 判据在 MenuBarSlotPolicy.displayText,三条边界是刻意保留的:暂停不占宽、
    // 广告不显示广告标题、没歌名不做品牌兜底。
    do {
        func t(_ lyric: String, _ title: String, playing: Bool = true, ad: Bool = false,
               on: Bool = true, icon: Bool = false)
            -> (text: String, isFallback: Bool)? {
            MenuBarSlotPolicy.displayText(lyricText: lyric, title: title, isPlaying: playing, isAdBreak: ad,
                          showsTitleWhenNoLyrics: on, placeholderGlyph: "♪", iconBesideLyrics: icon)
        }
        // 前奏/间奏那一档进来的记号串。`MenuBarMarqueeRenderer` 住在 app target、selftest
        // 够不着,所以这里抄一份字面量,并在下面用**源码契约**钉住它没被改。
        let dots = "\u{2022}\u{2022}\u{2022}"
        expectEqual(t("对这个世界如果你有太多的抱怨", "稻香")?.text, "对这个世界如果你有太多的抱怨", "歌名兜底: 有歌词句就显示歌词句")
        expectEqual(t("对这个世界如果你有太多的抱怨", "稻香")?.isFallback, false, "歌名兜底: 歌词句不算兜底")
        // 前奏/间奏那一档进来的是三点的记号串(gapDotsToken),不是音符 —— 这条闸只管
        // "压根没有可显示的行",三点是有内容的一行,必须原样放过去。
        expectEqual(t(dots, "稻香")?.text, dots, "歌名兜底: 间奏三点原样保留,不换成歌名")
        expectEqual(t("", "稻香")?.text, "♪ 稻香", "歌名兜底: 没有可显示的行 → ♪ 歌名")
        expectEqual(t("", "稻香")?.isFallback, true, "歌名兜底: 标成兜底,配速不按歌词时长算")
        expectEqual(t("", "  稻香  ")?.text, "♪ 稻香", "歌名兜底: 歌名去首尾空白")
        expectEqual(t("", "稻香", playing: false) == nil, true, "歌名兜底: 暂停一律收回图标(2026-08-19「暂停不占宽」)")
        expectEqual(t("有词", "稻香", playing: false) == nil, true, "歌名兜底: 暂停时有词也收回,既有行为不变")
        expectEqual(t("", "Ad Title", ad: true) == nil, true, "歌名兜底: 广告态不显示广告标题")
        expectEqual(t("", "") == nil, true, "歌名兜底: 没歌名就还是图标,不做品牌兜底")
        expectEqual(t("", "稻香", on: false) == nil, true, "歌名兜底: 开关关着照旧收回图标")
        // 歌词旁那枚进度图标开着时不再加 ♪ 前缀:那个前缀说的是"这是歌名不是歌词",
        // 图标已经在说同一件事,两个音符并排是重复。
        expectEqual(t("", "稻香", icon: true)?.text, "稻香", "歌名兜底: 歌词旁有图标时不加 ♪ 前缀")
        expectEqual(t("", "稻香", icon: true)?.isFallback, true, "歌名兜底: 去掉前缀仍算兜底(配速口径不变)")
        expectEqual(t("", "  稻香  ", icon: true)?.text, "稻香", "歌名兜底: 去掉前缀时同样去首尾空白")
        expectEqual(t(dots, "稻香", icon: true)?.text, dots, "歌名兜底: 间奏三点不归这条管,照旧占住槽位")
        expectEqual(t("", "稻香", playing: false, icon: true) == nil, true,
                    "歌名兜底: 有图标也一样,暂停收回图标")

        // 「显示内容」选了歌名:不看歌词,恒显示「歌名 — 歌手」;暂停、广告、没歌名照旧收回图标。
        func song(_ lyric: String, _ title: String, _ artist: String, playing: Bool = true, ad: Bool = false)
            -> (text: String, isFallback: Bool)? {
            MenuBarSlotPolicy.displayText(lyricText: lyric, title: title, isPlaying: playing, isAdBreak: ad,
                          showsTitleWhenNoLyrics: false, placeholderGlyph: "♪", iconBesideLyrics: false,
                          songTitleOnly: true, artist: artist)
        }
        expectEqual(song("对这个世界如果你有太多的抱怨", "稻香", "周杰伦")?.text, "稻香 — 周杰伦", "只显示歌名: 有歌词句也显示歌名")
        expectEqual(song("", "稻香", "周杰伦")?.isFallback, true, "只显示歌名: 不是歌词句,配速按兜底")
        expectEqual(song(dots, " 稻香 ", "  ")?.text, "稻香", "只显示歌名: 没歌手只显示歌名,去首尾空白,间奏也不换回三点")
        expectEqual(song("有词", "稻香", "周杰伦", playing: false) == nil, true, "只显示歌名: 暂停收回图标")
        expectEqual(song("", "Ad Title", "Brand", ad: true) == nil, true, "只显示歌名: 广告不显示")
        expectEqual(song("有词", "", "周杰伦") == nil, true, "只显示歌名: 没歌名收回图标,不退回歌词")
        expectEqual(MenuBarSlotPolicy.songTitleText(title: "稻香", artist: "周杰伦"), "稻香 — 周杰伦", "只显示歌名: 歌名在前、歌手在后")

        // 「暂停时保留歌词」(06 章决策 106):暂停时只留歌词句,别的边界不变。
        func paused(_ lyric: String, _ title: String = "稻香", keep: Bool = true, ad: Bool = false, on: Bool = true,
                    songOnly: Bool = false) -> (text: String, isFallback: Bool)? {
            MenuBarSlotPolicy.displayText(lyricText: lyric, title: title, isPlaying: false, isAdBreak: ad,
                          showsTitleWhenNoLyrics: on, placeholderGlyph: "♪", iconBesideLyrics: false,
                          songTitleOnly: songOnly, artist: "周杰伦", keepsLyricsWhenPaused: keep)
        }
        expectEqual(paused("对这个世界如果你有太多的抱怨")?.text, "对这个世界如果你有太多的抱怨", "暂停保留: 开着时停在这一句")
        expectEqual(paused("对这个世界如果你有太多的抱怨")?.isFallback, false, "暂停保留: 留下的是歌词句,不算兜底")
        expectEqual(paused(dots)?.text, dots, "暂停保留: 停在间奏时三点照旧占住槽位")
        expectEqual(paused("有词", keep: false) == nil, true, "暂停保留: 关着时暂停照旧收回图标")
        expectEqual(paused("") == nil, true, "暂停保留: 没有歌词句(还在搜 / 没词)时不拿「♪ 歌名」占槽,照旧收回")
        expectEqual(paused("", "") == nil, true, "暂停保留: 停播清空了曲目和歌词行,照旧收回")
        expectEqual(paused("有词", songOnly: true) == nil, true, "暂停保留: 「显示内容」选歌名时照旧收回")
        expectEqual(MenuBarSlotPolicy.displayText(lyricText: "有词", title: "稻香", isPlaying: true, isAdBreak: false,
                                  showsTitleWhenNoLyrics: true, placeholderGlyph: "♪", iconBesideLyrics: false,
                                  keepsLyricsWhenPaused: true)?.text, "有词", "暂停保留: 播放中不受影响")
        expectEqual(MenuBarSlotPolicy.displayText(lyricText: "", title: "稻香", isPlaying: true, isAdBreak: false,
                                  showsTitleWhenNoLyrics: true, placeholderGlyph: "♪", iconBesideLyrics: false,
                                  keepsLyricsWhenPaused: true)?.text, "♪ 稻香", "暂停保留: 播放中「♪ 歌名」兜底照旧")

        // 源码契约:上面抄的那个记号串,以及「♪ 歌名」兜底与间奏三点是**两条**互不相干的路。
        let menuBar = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        let rendererSrc = (try? String(contentsOf: menuBar.appendingPathComponent("MenuBarMarqueeRenderer.swift"),
                                       encoding: .utf8)) ?? ""
        let statusSrc = (try? String(contentsOf: menuBar.appendingPathComponent("MenuBarStatusItem.swift"),
                                     encoding: .utf8)) ?? ""
        expectEqual(rendererSrc.isEmpty, false, "菜单栏三点(契约): 读到 MenuBarMarqueeRenderer.swift")
        expectEqual(statusSrc.isEmpty, false, "菜单栏三点(契约): 读到 MenuBarStatusItem.swift")
        expectEqual(statusSrc.contains("keepsLyricsWhenPaused: settings.menuBarKeepsLyricsWhenPaused)"), true,
                    "暂停保留(契约): 状态栏那一格把「暂停时保留歌词」喂给 displayText")
        expectEqual(statusSrc.contains("settings.$menuBarKeepsLyricsWhenPaused.dropFirst()"), true,
                    "暂停保留(契约): 开关一拨就重算,暂停中打开当场停回歌词、关掉当场收回")
        let stageSrc = (try? String(contentsOf: menuBar.deletingLastPathComponent()
            .appendingPathComponent("UI/MenuBarEditorStage.swift"), encoding: .utf8)) ?? ""
        let behaviorRows = sourceBody("struct MenuBarBehaviorRows", in: stageSrc)
        expectEqual(["MenuBarHoverControlsTile()", "MenuBarTitleFallbackTile()", "MenuBarKeepLyricsWhenPausedTile()"]
                        .filter { !sourceHas(behaviorRows, $0) }, [],
                    "暂停保留(契约): 「行为」浮层与抽屉共用的那一组里摆着三块开关")
        expectEqual(rendererSrc.contains("static let gapDotsToken = \"\\u{2022}\\u{2022}\\u{2022}\""), true,
                    "菜单栏三点(契约): 记号串仍是三个 U+2022(上面抄的那份还成立)")
        expectEqual(rendererSrc.contains("static let placeholderGlyph = \"♪\""), true,
                    "菜单栏三点(契约): 「♪ 歌名」兜底那个音符**没有**被一起换掉 —— 它说的是「这首歌没词」,不是间奏")
        expectEqual(statusSrc.contains("coordinator.menuBarLyrics.compactPlaceholder ? MenuBarMarqueeRenderer.gapDotsToken"), true,
                    "菜单栏三点(契约): 前奏/间奏占位喂的是三点记号串,不是音符")
        expectEqual(statusSrc.contains("let raw = coordinator.rawGapWindow"), true,
                    "菜单栏三点(契约): 点亮进度走**不设门槛**的 rawGapWindow —— 门槛版会让短前奏/短间奏拿不到窗口")
        expectEqual(sourceHas(statusSrc, "shownSecondaryLine.gapDotsWindow(\nraw, compactPlaceholder: coordinator.menuBarLyrics.compactPlaceholder)"), true,
                    "菜单栏三点(契约): 单行时下一句提前亮出来,点在那一刻走完(同灵动岛 gapDotsWindow;按这首实际的排法,两种译文排法、整首没译文只显示歌词都算单行)")
    }

    // ---- 间隙里不许闪图标(否则表现为「菜单栏歌词有时消失、过一会儿又回来」)----
    //
    // displayText 返回 nil 的那一刻(歌词间隙 / 暂停 / 广告 / 切歌那一拍 playing 掉 false),
    // 调用方给 present 传的是 collapseDelay = rebuildQuietSecs(3s 收缩观察窗)。观察窗原本
    // **只**省下几何重建,内容那一笔照画 —— 屏幕上歌词照样被图标顶掉、过一两秒又回来,
    // 正是 issue 报的那一幕。现在观察窗内一笔都不画。
    //
    // 这几条钉的是**判据身份**:认 observeRemaining 而不是 delay。delay 还含重建静默节流那
    // 一半,拿它当判据的话,"用户手动关掉菜单栏歌词"(collapseDelay 传 0)会因为撞在节流里
    // 而把歌词也留着不收 —— 那不是间隙,是结论。
    do {
        let item = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("Sources/lyrimuse/MenuBar/MenuBarStatusItem.swift")
        if let text = try? String(contentsOfFile: item.path, encoding: .utf8) {
            expectEqual(text.contains("collapseDelay: settings.showLyricsInMenuBar ? Self.slotReleaseSecs : 0"), true,
                        "间隙不闪: 开关开着才给观察窗;用户手动关掉是明确意图,传 0 立刻收")

            // ---- 内容 / 几何两个保持时长必须**拉开**----
            //
            // 实测媒体层会**凭空报假暂停**:`pause transition` 之后几秒又 `resume transition`,
            // 而 resume 那行的 `delta` 显示播放位置按墙钟**照样前进了** = 音乐从头到尾没停过。
            // 12 小时日志抓到 5 次:1.88 / 1.92 / 4.11 / 6.46 / 6.53 秒。
            // 两个数共用 3 秒时,后三次必然「缩一次再弹回来」—— 那正是用户看到的「消失又回来」。
            // 拉开之后:槽宽 8 秒不缩 → 恢复那一刻目标宽度跟原来相同 → needsRebuild 为假 →
            // 整个假暂停期间**零重建**,邻居一个像素都不动。
            expectEqual(text.contains("static let slotReleaseSecs: TimeInterval = 8"), true,
                        "内容/几何分离: 槽宽保持 8s(覆盖实测最长那次假暂停 6.53s 还有余量)")
            expectEqual(text.contains("static let iconContentHoldSecs: TimeInterval = 3"), true,
                        "内容/几何分离: 内容仍按用户 2026-09-16 选的 3s 换成图标")
            expectEqual(text.contains("heldFor >= Self.iconContentHoldSecs { render(button) }"), true,
                        "内容/几何分离: 画不画图标看「窗口已开多久」,不看 observeRemaining")
            expectEqual(text.contains("if observeRemaining <= 0 { render(button) }"), false,
                        "内容/几何分离(反例): 旧判据会让内容跟着几何一起等满 8s,真暂停要 8 秒才看到图标")
            expectEqual(text.contains("static let rebuildQuietSecs: TimeInterval = 3"), true,
                        "内容/几何分离: 重建静默节流仍是 3s(它管的是另一件事 —— 邻居重排)")
            // 反例哨兵:判据一旦从 observeRemaining 滑成 delay,上面那条源码串就不在了,
            // 而"无条件画图标"这个老形状也不许回来。
            // 结束锚点必须**从起点之后**再找:加「离开图标槽的落定窗」时,
            // 那里也有一句 `let work = DispatchWorkItem`,而它在文件里排在前面 ——
            // 不限定搜索范围的话 end < start,`text[start..<end]` 当场崩(实测)。
            if let start = text.range(of: "let delay = max(observeRemaining"),
               let end = text.range(of: "let work = DispatchWorkItem",
                                    range: start.upperBound..<text.endIndex) {
                let branch = String(text[start.lowerBound..<end.lowerBound])
                expectEqual(sourceHas(branch, "if cls == \"icon\" {\n                        render(button)"), false,
                            "间隙不闪(反例): 推迟分支里不许再出现无条件的 render(button)")
                expectEqual(branch.contains("if delay <= 0 { render(button) }"), false,
                            "间隙不闪(反例): 判据是 observeRemaining,不是 delay(delay 含节流那一半)")
            } else {
                expectEqual(true, false, "间隙不闪: 找不到推迟分支(改名了?)")
            }
        } else {
            expectEqual(true, false, "间隙不闪: 读不到 MenuBarStatusItem.swift(路径挪了?)")
        }
    }

    // ---- 歌词态的内边距与内容宽度反推必须同源 ----
    //
    // 图标态跟随系统标准方形宽度;歌词态自己摆图层并贴着前缘,只留 4pt 防裁边。
    // 申请槽宽和反推内容宽必须使用同一个内边距,否则悬停控制会与歌词错位。
    do {
        let item = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/lyrimuse/MenuBar/MenuBarStatusItem.swift")
        if let text = try? String(contentsOfFile: item.path, encoding: .utf8) {
            expectEqual(text.contains("static let lyricsSlotPadding: CGFloat = 4"), true,
                        "内边距: 歌词态只留 4pt 防裁边")
            expectEqual(text.contains("return max(NSStatusBar.system.thickness, ceil(footprint.width))"), true,
                        "内边距: 图标态取系统标准方形宽和图宽里大的那个,槽里不另留边")
            // 反推内容宽的两处必须跟申请用**同一个**常量,差一截就是
            // 「点暂停生效上一首」的形状。
            let lyricsUses = text.components(separatedBy: "Self.lyricsSlotPadding").count - 1
            expectEqual(lyricsUses, 11,
                        "内边距: 歌词态十一处(text 申请 / fixed 申请 / 两处反推 / 地板槽宽反推歌词格 / 菜单栏正中两处 / 正中悬停三键反推 / 收窄上限反推歌词格 / 藏掉时最窄整格 / 往后看峰值)同源,实际 \(lyricsUses)")
        } else {
            expectEqual(true, false, "内边距: 读不到 MenuBarStatusItem.swift(路径挪了?)")
        }
    }

    // ---- 离开图标槽前先让行落定(查「句中重建」查出来的)----
    //
    // 边界(图标槽 与 歌词槽)上,播放状态和歌词引擎是两条链路:前者一变 refresh() 立刻跑,
    // 后者要等歌词那一拍。实测那次抢跑只差 **17ms**,却让正确的宽度推迟 2.97s
    // 才落地、正好落在句中,还会级联(推迟落地把节流起点往后拖,连累后面本来合格的几次)。
    do {
        let item = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/lyrimuse/MenuBar/MenuBarStatusItem.swift")
        if let text = try? String(contentsOfFile: item.path, encoding: .utf8) {
            expectEqual(text.contains("static let iconExitSettleSecs: TimeInterval = 0.12"), true,
                        "落定窗: 120ms(实测抢跑只差 17ms / 46ms)")
            expectEqual(text.contains("displayClass == \"icon\" || targetIsProvisional"), true,
                        "落定窗: 两处赛跑都盖住 —— 离开图标槽 + 目标还不作数(占位)")
            // 换歌那一下:「♪ 歌名」占位先按自己的宽建一次,22ms 后下一句的宽才知道,
            // 于是第二次撞进节流窗、3 秒后才跳到位(实测 21:49:01 → 21:49:04)。
            // 占位内容同样等落定窗,就只建一次。
            expectEqual(text.contains("let provisional = placeholderNow || slotFloor.didResetOnLastCall"), true,
                        "落定窗: 占位内容**和换歌重置**都算「目标还不作数」")
            let provisional = text.components(separatedBy: "targetIsProvisional: provisional").count - 1
            expectEqual(provisional, 2, "落定窗: 自适应那两条 present 调用都传了,实际 \(provisional)")
            // 窗口一旦开了就得粘住:开窗那一拍目标不作数,下一拍往往已经作数,
            // 只看当拍的 provisional 会让窗口第二拍就失效、立刻建一次 = 等于没等。
            // 实测那一幕:14.980 建、14.996 开窗、15.132 就又建了。
            expectEqual(text.contains("let settleOpen = iconExitSettleBegan != nil"), true,
                        "落定窗: 开了就粘住,不看当拍的 provisional")
            expectEqual(text.contains("|| targetIsProvisional || settleOpen"), true,
                        "落定窗: 粘性条件接进判据")
            // 收进图标槽那条**不许**也标成 provisional —— 它有自己的收缩观察窗,
            // 两个窗叠上去会让"暂停后多久收回图标"变得没法解释。
            expectEqual(sourceHas(text, "collapseDelay: settings.showLyricsInMenuBar ? Self.slotReleaseSecs : 0,\n                    targetIsProvisional"), false,
                        "落定窗(反例): 图标那条不叠落定窗")
            // 固定窗,不因目标变化重新计时 —— 重新计时的话目标一直在变就永远建不出来。
            expectEqual(text.contains("let began = iconExitSettleBegan ?? now"), true,
                        "落定窗(反例): 起点取既有值,不是每次调用都重置")
            expectEqual(text.contains("iconExitSettleBegan = now\n"), false,
                        "落定窗(反例): 不许写成无条件重置起点(那会饿死,目标一变就永远到不了点)")
            // 记录一条**被否掉的**修法:把 lastRebuildAt 改成「原本该重建的时刻」。
            // 那样两次**真实重建**就可能落在 3 秒以内,而 3 秒静默窗存在的唯一理由正是
            // 「两次重建相隔 ~1s 会把邻居像素晾在旧位置且不自愈」那个 AppKit bug
            // (见 present 头注铁律 2)。为了修抖动去捅那个洞不划算,何况落定窗修好之后
            // 那次多余的重建根本不会发生,级联自然消失。
            expectEqual(text.contains("lastRebuildAt = Date()"), true,
                        "静默窗起点仍是**执行时刻**(别改成「原本该重建的时刻」,见此处注释)")
        } else {
            expectEqual(true, false, "落定窗: 读不到 MenuBarStatusItem.swift(路径挪了?)")
        }
    }

    // ---- 同一首歌内只涨不缩(用户要「视觉效果也要好,不能跳来跳去」)----
    //
    // 自适应模式每次槽宽变化都是一次整项重建、左边所有图标跟着挪一次。实测 25 分钟仍有 94 次
    // 放行(平均 16 秒一次),而且方向来回摆 —— 抓到过 106.1 → 113.1 → 106.1 三秒内一个来回。
    // 只涨不缩之后「缩了又扩」从根上不存在,重建只剩"出现了更长的句子"那几次,永远同一个方向。
    do {
        // 每句一个换句键、时刻往前走 1 秒:同一句反复求值只算一句(`lineKey` 相同)。
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var clock = 0.0
        func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }
        func w(_ fl: inout MenuBarSlotFloor, _ target: CGFloat, _ track: String, _ line: String) -> CGFloat {
            clock += 1
            return fl.width(target: target, trackKey: track, lineKey: line, now: at(clock))
        }
        var f = MenuBarSlotFloor()
        expectEqual(w(&f, 100, "A", "1"), 100, "地板: 第一句定基线")
        expectEqual(w(&f, 80, "A", "2"), 100, "地板: 小幅变窄不缩(差 20 < 容差 30)")
        expectEqual(w(&f, 130, "A", "3"), 130, "地板: 更宽就涨")
        expectEqual(w(&f, 110, "A", "4"), 130, "地板: 涨上去之后小幅回缩仍不缩(差 20)")
        // 明显变窄(差 35 > 容差 30)也不急着缩:连着两句都这么窄才缩,只窄一句(唱完就是用得上这个宽度的句子)不缩。
        expectEqual(w(&f, 95, "A", "5"), 130, "地板: 撑宽后只窄了一句不缩")
        expectEqual(w(&f, 95, "A", "5"), 130, "地板: 同一句反复求值仍算一句")
        expectEqual(w(&f, 95, "A", "6"), 95, "地板: 连着第二句也窄过容差才缩——不然就是占着不放")
        expectEqual(MenuBarSlotFloor.shrinkAfterLines, 2, "地板: 连着两句才缩")
        expectEqual(MenuBarSlotFloor.shrinkAfterSeconds, 10, "地板: 或连着窄满 10 秒")
        // 中间夹一句用得上这个宽度的(差不到容差)就重新数:离群长句和起步宽度交替时槽停在撑宽后的宽度。
        var alt = MenuBarSlotFloor()
        _ = w(&alt, 231.6, "BG", "1")
        expectEqual(w(&alt, 289.5, "BG", "2"), 289.5, "地板: 离群长句撑宽")
        expectEqual(w(&alt, 231.6, "BG", "3"), 289.5, "地板: 撑宽后第一句窄句不缩")
        expectEqual(w(&alt, 289.5, "BG", "4"), 289.5, "地板: 又一句长句")
        expectEqual(w(&alt, 231.6, "BG", "5"), 289.5, "地板: 交替出现时一直不缩(实测《Blue Gangsta》15 秒里重建 4 次)")
        expectEqual(w(&alt, 265, "BG", "6"), 289.5, "地板: 用得上这个宽度的句子(差 24.5)不缩")
        expectEqual(w(&alt, 231.6, "BG", "7"), 289.5, "地板: 夹了一句用得上的,窄句重新从一数起")
        // 一句很长的窄句:不等到下一句,连着窄满 10 秒就缩;nextDecisionAt 报出那一刻,调用方按它醒一次。
        var long = MenuBarSlotFloor()
        _ = long.width(target: 200, trackKey: "L", lineKey: "1", now: at(0))
        _ = long.width(target: 280, trackKey: "L", lineKey: "2", now: at(1))
        expectEqual(long.nextDecisionAt == nil, true, "地板: 没有在数的窄句时不用醒")
        expectEqual(long.width(target: 200, trackKey: "L", lineKey: "3", now: at(2)), 280, "地板: 长窄句刚开始不缩")
        expectEqual(long.nextDecisionAt == at(12), true, "地板: 窄句开始后 10 秒要醒一次")
        expectEqual(long.width(target: 200, trackKey: "L", lineKey: "3", now: at(11.9)), 280, "地板: 不到 10 秒不缩")
        expectEqual(long.width(target: 200, trackKey: "L", lineKey: "3", now: at(12)), 200, "地板: 同一句连着窄满 10 秒就缩")
        expectEqual(long.nextDecisionAt == nil, true, "地板: 缩完不用再醒")
        // 缺口 B:要滚的长句(.fixed,槽 = 最大宽度)也记进地板,下一句装得下、只窄了不到容差时不缩回
        // (实测《Chicago (Original Version)》在 274.8 和 289.5 之间来回,差 14.7)。
        var fx = MenuBarSlotFloor()
        _ = w(&fx, 274.8, "C", "1")
        expectEqual(w(&fx, 289.5, "C", "2"), 289.5, "地板: 要滚的长句按最大宽度记进地板")
        expectEqual(w(&fx, 274.8, "C", "3"), 289.5, "地板: fixed 之后装得下、差不到 30pt 不缩(不重建)")
        expectEqual(w(&fx, 289.5, "C", "4"), 289.5, "地板: 再来一句要滚的长句,槽宽没变")
        // 这一条正是实测抓到的那个乒乓:106 → 113 → 106,改后第三步不再重建。
        var pingpong = MenuBarSlotFloor()
        _ = w(&pingpong, 106.1, "S", "1")
        _ = w(&pingpong, 113.1, "S", "2")
        expectEqual(w(&pingpong, 106.1, "S", "3"), 113.1,
                    "地板: 实测那个 106→113→106 的来回(差 7),第三步不再改宽")
        // 另一次实测的抖动幅度是 17pt,同样要被吸收。
        var pp2 = MenuBarSlotFloor()
        _ = w(&pp2, 96.0, "S2", "1")
        _ = w(&pp2, 113.0, "S2", "2")
        expectEqual(w(&pp2, 96.0, "S2", "3"), 113.0, "地板: 17pt 的来回也吸收")
        expectEqual(MenuBarSlotFloor.shrinkTolerance, 30, "地板: 容差 30pt ≈ 两个汉字(取绝对值不取百分比)")
        // 换歌重置 —— 不继承上一首的地板,新歌按它自己的第一句定宽。
        expectEqual(w(&f, 70, "B", "1"), 70, "地板: 换歌重置成新歌第一句的宽")
        expectEqual(w(&f, 60, "B", "2"), 70, "地板: 新歌内照样只涨不缩")
        expectEqual(f.currentFloor, 70, "地板: currentFloor 跟得上")
        // 换歌那一刻的目标是过渡值(currentLineIndex 已清空、currentLine 还停在旧值),
        // 所以地板要把「这次是重置」报出来,让调用方等一个落定窗再建。
        var r = MenuBarSlotFloor()
        _ = w(&r, 100, "X", "1")
        expectEqual(r.didResetOnLastCall, true, "地板: 第一次(没有历史)也算重置")
        _ = w(&r, 120, "X", "2")
        expectEqual(r.didResetOnLastCall, false, "地板: 同曲内涨不算重置")
        _ = w(&r, 80, "X", "3")
        expectEqual(r.didResetOnLastCall, false, "地板: 同曲内被地板挡住也不算重置")
        _ = w(&r, 90, "Y", "1")
        expectEqual(r.didResetOnLastCall, true, "地板: 换歌才算重置")
        // 重置判的是**换歌**不是换行:同一首歌里任何时候都不缩,包括间奏 / 暂停回来 /
        // 「♪ 歌名」占位 —— 那几档正是老写法里"缩了又扩"的来源。
        var gap = MenuBarSlotFloor()
        _ = w(&gap, 150, "T", "1")
        // 目标缩到图标宽(150 → 38.5,差 111)**远超容差**,连着两句就缩。「暂停/间隙期间零重建」不靠地板兜,
        // 靠的是 slotReleaseSecs 那 8 秒(歌词消失后槽宽先不动)——两条各管一段,别再指望地板替它挡。
        _ = w(&gap, 38.5, "T", "2")
        expectEqual(w(&gap, 38.5, "T", "3"), 38.5,
                    "地板: 目标远小于地板时照缩(间隙期间的保持改由 slotReleaseSecs 负责)")

        // 换歌时新歌的歌词还在路上:保持原来的歌词槽、地板不重置,歌词出来只建一次
        // (实测换歌后约 0.13 秒先按「♪ 歌名」建窄槽,3 秒多后歌词出来再建一次,12-08 有 10 对)。
        let P = MenuBarSlotPolicy.self
        expectEqual(P.waitsForLyrics(isPlaceholder: true, upcomingWidth: 0, hasLyricsContent: false,
                                     lacksLyrics: false, onLyricSlot: true), true, "等歌词: 占位、量不到下一句、还在搜、已是歌词槽")
        expectEqual(P.waitsForLyrics(isPlaceholder: true, upcomingWidth: 0, hasLyricsContent: false,
                                     lacksLyrics: true, onLyricSlot: true), false, "等歌词: 确定没有歌词 / 纯音乐照旧收成占位宽度")
        expectEqual(P.waitsForLyrics(isPlaceholder: true, upcomingWidth: 0, hasLyricsContent: true,
                                     lacksLyrics: false, onLyricSlot: true), false, "等歌词: 歌词已经出来了就不等")
        expectEqual(P.waitsForLyrics(isPlaceholder: true, upcomingWidth: 180, hasLyricsContent: false,
                                     lacksLyrics: false, onLyricSlot: true), false, "等歌词: 量得到下一句就按它定宽(占位槽按下一句)")
        expectEqual(P.waitsForLyrics(isPlaceholder: false, upcomingWidth: 0, hasLyricsContent: false,
                                     lacksLyrics: false, onLyricSlot: true), false, "等歌词: 不是占位不等")
        expectEqual(P.waitsForLyrics(isPlaceholder: true, upcomingWidth: 0, hasLyricsContent: false,
                                     lacksLyrics: false, onLyricSlot: false), false, "等歌词: 从图标槽出来那一次本来就要建")
        var h = MenuBarSlotFloor()
        expectEqual(h.holdsForPendingLyrics(trackKey: "old", waiting: true, now: at(0)), false, "等歌词: 头一首没有原来的槽可保持")
        _ = h.width(target: 265, trackKey: "old", lineKey: "9", now: at(0))
        expectEqual(h.holdsForPendingLyrics(trackKey: "old", waiting: true, now: at(1)), false, "等歌词: 同一首歌不保持")
        expectEqual(h.holdsForPendingLyrics(trackKey: "new", waiting: true, now: at(2)), true, "等歌词: 换歌后歌词还在路上,保持原来的槽")
        expectEqual(h.nextDecisionAt == at(12), true, "等歌词: 等满 10 秒那一刻要醒一次")
        expectEqual(h.holdsForPendingLyrics(trackKey: "new", waiting: true, now: at(5)), true, "等歌词: 等的起点不因重算后移")
        expectEqual(h.currentFloor, 265, "等歌词: 保持期间地板不重置")
        expectEqual(h.holdsForPendingLyrics(trackKey: "new", waiting: false, now: at(5.5)), false, "等歌词: 歌词出来就不再保持")
        expectEqual(h.width(target: 210, trackKey: "new", lineKey: "0", now: at(5.5)), 210, "等歌词: 歌词出来按真实宽度建")
        expectEqual(h.didResetOnLastCall, true, "等歌词: 那一下才算换歌重置(调用方照旧等落定窗再建)")
        var timeout = MenuBarSlotFloor()
        _ = timeout.width(target: 265, trackKey: "old", lineKey: "9", now: at(0))
        expectEqual(timeout.holdsForPendingLyrics(trackKey: "new", waiting: true, now: at(1)), true, "等歌词: 开始等")
        expectEqual(timeout.holdsForPendingLyrics(trackKey: "new", waiting: true, now: at(11)), false,
                    "等歌词: 等满 10 秒(引擎没跑、断网)就按占位宽度建")
        expectEqual(MenuBarSlotFloor.pendingLyricsHoldSecs, 10, "等歌词: 最多等 10 秒")

        // 缩回之前往后看(06 章决策 127):窄够了要缩的那一刻,往后 30 秒里还有用得上当前槽宽的句子就不缩、重新数。
        expectEqual(MenuBarSlotPolicy.lookaheadSecs, 30, "往后看: 看 30 秒")
        var look = MenuBarSlotFloor()
        _ = w(&look, 231.6, "LA", "1")
        _ = w(&look, 289.5, "LA", "2")
        expectEqual(look.width(target: 231.6, trackKey: "LA", lineKey: "3", now: at(clock + 1), aheadPeak: 289.5), 289.5,
                    "往后看: 窄了一句照旧不缩")
        clock += 1
        expectEqual(look.width(target: 231.6, trackKey: "LA", lineKey: "4", now: at(clock + 1), aheadPeak: 265), 289.5,
                    "往后看: 窄够两句、后面有差不到容差的句子(差 24.5)就不缩")
        clock += 1
        expectEqual(look.nextDecisionAt == nil, true, "往后看: 不缩之后重新数,不用醒")
        expectEqual(look.width(target: 231.6, trackKey: "LA", lineKey: "5", now: at(clock + 1), aheadPeak: 240), 289.5,
                    "往后看: 重新数,第一句窄句不缩")
        clock += 1
        expectEqual(look.width(target: 231.6, trackKey: "LA", lineKey: "6", now: at(clock + 1), aheadPeak: 240), 231.6,
                    "往后看: 后面最宽那句也窄过容差(差 49.5)就照决策 126 缩")
        clock += 1
        var none = MenuBarSlotFloor()
        _ = w(&none, 231.6, "LN", "1")
        _ = w(&none, 289.5, "LN", "2")
        _ = none.width(target: 231.6, trackKey: "LN", lineKey: "3", now: at(clock + 1), aheadPeak: nil)
        expectEqual(none.width(target: 231.6, trackKey: "LN", lineKey: "4", now: at(clock + 2), aheadPeak: nil), 231.6,
                    "往后看: 后面 30 秒没有句子(nil)照决策 126 缩")
        clock += 2
        // 缩不下去的短句不落定:菜单栏那头不为它改槽宽(skipsResize),等下一句真改得动的再缩、再往后看。
        var defer1 = MenuBarSlotFloor()
        _ = defer1.width(target: 231.6, trackKey: "D", lineKey: "1", now: at(0))
        _ = defer1.width(target: 289.5, trackKey: "D", lineKey: "2", now: at(1))
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "3", now: at(2), dwellSeconds: 1.5, quietSecs: 3), 289.5,
                    "延后缩回: 短句")
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "4", now: at(3), dwellSeconds: 1.5, quietSecs: 3), 289.5,
                    "延后缩回: 窄够两句、这一句只显示 1.5 秒(菜单栏不为它改槽宽)先不缩")
        expectEqual(defer1.nextDecisionAt == nil, true, "延后缩回: 等下一句时不报醒点(不然一直醒)")
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "4", now: at(13), dwellSeconds: 1.5, quietSecs: 3), 289.5,
                    "延后缩回: 满 10 秒也不缩")
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "5", now: at(14), aheadPeak: 289.5,
                                 dwellSeconds: 5, quietSecs: 3), 289.5,
                    "延后缩回: 改得动的一句来了,那一刻往后看,后面还有长句就不缩")
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "6", now: at(15), dwellSeconds: 5, quietSecs: 3), 289.5,
                    "延后缩回: 不缩之后重新数")
        expectEqual(defer1.width(target: 231.6, trackKey: "D", lineKey: "7", now: at(16), dwellSeconds: 5, quietSecs: 3), 231.6,
                    "延后缩回: 再窄够两句、后面没有长句就缩")
        var big = MenuBarSlotFloor()
        _ = big.width(target: 289.5, trackKey: "BD", lineKey: "1", now: at(0))
        _ = big.width(target: 100, trackKey: "BD", lineKey: "2", now: at(1), dwellSeconds: 1, quietSecs: 3)
        expectEqual(big.width(target: 100, trackKey: "BD", lineKey: "3", now: at(2), dwellSeconds: 1, quietSecs: 3), 100,
                    "延后缩回: 差到短句上限(120)的短句菜单栏照改,地板照缩")
        // 换歌重置:起步宽度取这一句和后面 30 秒里最宽那句里宽的。
        var rs = MenuBarSlotFloor()
        _ = rs.width(target: 150, trackKey: "R1", lineKey: "1", now: at(0))
        expectEqual(rs.width(target: 200, trackKey: "R2", lineKey: "1", now: at(1), aheadPeak: 260), 260,
                    "换歌起步: 后面 30 秒有更宽的句子就按它起步,别先窄后宽")
        expectEqual(rs.didResetOnLastCall, true, "换歌起步: 照旧算重置(等落定窗)")
        expectEqual(rs.width(target: 200, trackKey: "R3", lineKey: "1", now: at(2), aheadPeak: 150), 200,
                    "换歌起步: 后面都更窄就按这一句")

        // 往后看的峰值:窗口 (此刻, 此刻 + 30 秒],每句从起步宽度起、上限最大宽度,空行不算。
        let starts = [0, 10_000, 20_000, 40_000, 41_000]
        let natural: [CGFloat?] = [300, 120, nil, 250, 90]
        func peak(_ now: Int, songRow: CGFloat? = 150, maxW: CGFloat = 260) -> CGFloat? {
            P.lookaheadPeakWidth(startsMs: starts, nowMs: now, songRowWidth: songRow, maxWidth: maxW) { natural[$0] }
        }
        expectEqual(peak(0), 150, "往后看峰值: 正在显示的这一句(开始时刻 = 此刻)不算;窄句按起步宽度算")
        expectEqual(peak(-1), 260, "往后看峰值: 装不下的句子按最大宽度算")
        expectEqual(peak(10_000, songRow: nil), 250, "往后看峰值: 恰好 30 秒处那句算进去")
        expectEqual(peak(9_999, songRow: nil), 120, "往后看峰值: 30 秒外一点的那句不算;没有起步宽度时就是那句自己的宽")
        expectEqual(P.lookaheadPeakWidth(startsMs: [5_000], nowMs: 0, songRowWidth: 150, maxWidth: 260) { _ in nil }, nil,
                    "往后看峰值: 30 秒内只有空行就是 nil")
        expectEqual(peak(41_000), nil, "往后看峰值: 后面没有句子就是 nil")
        // 「♪ 歌名」兜底:歌词已经有了时最多占到第一句歌词要的宽,更长的歌名在里面滚。
        expectEqual(P.titleFallbackWidth(maxWidth: 260, songRowWidth: 180, upcomingWidth: 200, lyricsKnown: true), 200,
                    "歌名兜底: 不超过起步宽度和下一句里宽的那个")
        expectEqual(P.titleFallbackWidth(maxWidth: 260, songRowWidth: 300, upcomingWidth: 0, lyricsKnown: true), 260,
                    "歌名兜底: 上限仍是最大宽度")
        expectEqual(P.titleFallbackWidth(maxWidth: 260, songRowWidth: 180, upcomingWidth: 0, lyricsKnown: false), 260,
                    "歌名兜底: 歌词还没有时不夹")
        expectEqual(P.titleFallbackWidth(maxWidth: 260, songRowWidth: nil, upcomingWidth: 0, lyricsKnown: true), 260,
                    "歌名兜底: 量不到歌词宽度时不夹")
        // 收窄上限(06 章决策 119～123):地板撑着、保持原来的槽,出来的长度都还要过 `slotLength` 的上限。
        expectEqual(MenuBarStatusItemFit.slotLength(fx.currentFloor, debugMinimum: 0, cap: 200), 200,
                    "收窄上限: 地板撑到的宽度照样夹进上限")
        expectEqual(MenuBarStatusItemFit.slotLength(265, debugMinimum: 0, cap: 180), 180,
                    "收窄上限: 等歌词时保持的旧槽宽照样夹进上限")
        expectEqual(MenuBarStatusItemFit.slotLength(look.currentFloor, debugMinimum: 0, cap: 200), 200,
                    "收窄上限: 往后看撑着的地板照样夹进上限")
        expectEqual(MenuBarStatusItemFit.slotLength(rs.currentFloor, debugMinimum: 0, cap: 180), 180,
                    "收窄上限: 换歌按后面最宽那句起步也夹进上限")

        // 接线契约:自适应下 .text 和 .fixed 两条分支共用一个地板;等歌词保持的长度跟地板一样过上限。
        let item = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/lyrimuse/MenuBar/MenuBarStatusItem.swift")
        if let text = try? String(contentsOfFile: item.path, encoding: .utf8) {
            expectEqual(text.contains("slotFloor.width("), true, "地板: 自适应分支确实走了它")
            expectEqual(text.contains("let slotTrackKey = coordinator.title"), true,
                        "地板: 用歌名+歌手当 trackKey,换歌才重置")
            let hits = text.components(separatedBy: "slotFloor.width(").count - 1
            expectEqual(hits, 2, "地板: .text 和 .fixed 各一处调用,实际 \(hits)")
            let refresh = sourceBody("private func refresh()", in: text)
            expectEqual(sourceHas(refresh, """
                if settings.menuBarLyricsWidthMode == .adaptive {
                _ = slotFloor.width(target: fixedLength, trackKey: slotTrackKey, lineKey: slotLineKey, now: slotNow)
                """), true, "地板: .fixed 在自适应下按夹上限之前的长度记进地板(固定宽度模式不记)")
            expectEqual(sourceHas(refresh, "targetIsProvisional: fixedProvisional,"), true,
                        "地板: .fixed 那条换歌重置时同样等落定窗")
            expectEqual(sourceHas(refresh, """
                let floored = heldLength ?? slotFloor.width(
                target: naturalSlotW, trackKey: slotTrackKey, lineKey: slotLineKey, now: slotNow,
                aheadPeak: aheadPeak, dwellSeconds: dwell, quietSecs: Self.rebuildQuietSecs)
                scheduleSlotFloorWake()
                """), true, "等歌词: 保持的长度和地板走同一个出口;往后看峰值、这一句显示多久、静默窗都喂给地板")
            expectEqual(sourceHas(refresh, "lookaheadPeakWidth(secondaryKind: secondaryKind, maxWidth: maxWidth).map { $0 + reserved + Self.lyricsSlotPadding }"),
                        true, "往后看: 峰值按跟这一句同一口径的槽长度喂(加图标与边距)")
            expectEqual(sourceHas(refresh, "windowWidth: presentWidth,"), true, "歌名兜底: 装得下还是要滚按夹过的宽度判")
            expectEqual(sourceHas(refresh, "lyricsKnown: coordinator.hasLyricsContent)"), true, "歌名兜底: 歌词有了才夹")
            let lookBody = sourceBody("private func lookaheadPeakWidth(", in: text)
            expectEqual(sourceHas(lookBody, "!settings.splitLongLyricLines, !settings.mergeShortLyricLines, coordinator.hasLyricsContent"),
                        true, "往后看: 开了按宽度断句、歌词还没有时不看(allLines 是没断开的原句)")
            expectEqual(sourceHas(lookBody, "startsMs: lines.map(\\.timeMs), nowMs: coordinator.lyricsTimelineMs(),"),
                        true, "往后看: 开始时刻和此刻在同一条歌词时间轴上")
            expectEqual(sourceHas(refresh, "let w = MenuBarStatusItemFit.slotLength(floored, debugMinimum: debugMinSlotLength, cap: fitCap)"),
                        true, "收窄上限: 保持 / 地板之后再夹上限")
            expectEqual(sourceHas(refresh, "hasLyricsContent: coordinator.hasLyricsContent, lacksLyrics: coordinator.currentTrackLacksLyrics,"),
                        true, "等歌词: 还在搜 / 确定没有读的是协调器那两项")
            expectEqual(sourceHas(text, "Publishers.Merge(coordinator.$hasLyricsContent.removeDuplicates(), coordinator.$currentTrackLacksLyrics.removeDuplicates())"),
                        true, "等歌词: 歌词出来 / 确定没有时重算(那一刻「♪ 歌名」的字不变)")
            expectEqual(sourceCount(refresh, "scheduleSlotFloorWake()"), 2, "地板: 两条分支求值后都按 nextDecisionAt 排醒")
        } else {
            expectEqual(true, false, "地板: 读不到 MenuBarStatusItem.swift(路径挪了?)")
        }
    }

    // ---- 菜单栏双排(副行，用户选 B 方案:主 10pt / 副 9pt)----
    //
    // 几何在 Core(MenuBarLyricRows),渲染侧只是照着摆图层。钉住的是:字号常量、两行落位(装不下时
    // 原文贴顶读音贴底、重叠恰 1pt;读音在上时两格各往外让 1pt;装得下时整块居中)、副行透明度的梯度、
    // 以及跟灵动岛共用的取值规则。
    do {
        expectEqual(Rows.buttonHeight, 22, "双排: 状态栏项按钮恒 22pt")
        expectEqual(Rows.mainPointSize, 10, "双排: 主行 10pt(B 方案)")
        expectEqual(Rows.secondaryPointSize, 9, "双排: 副行 9pt(B 方案)")
        expectEqual(Rows.mainPointSize > Rows.secondaryPointSize, true, "双排: 主副有别,主行更大")
        // 本机实测 10pt 字面高取整 12、9pt 取整 11:两行 23 > 22 → 主行贴顶、副行贴底、中间重叠 1pt
        let tight = Rows.layout(mainHeight: 12, secondaryHeight: 11, buttonHeight: 22)
        expectEqual(tight.mainY + tight.mainHeight, 22, "双排: 装不下时主行贴顶")
        expectEqual(tight.secondaryY, 0, "双排: 装不下时副行贴底")
        expectEqual((tight.secondaryY + tight.secondaryHeight) - tight.mainY, 1, "双排: 12 + 11 塞进 22 恰重叠 1pt")
        // 装得下:整块居中、主行在上
        let loose = Rows.layout(mainHeight: 10, secondaryHeight: 8, buttonHeight: 22)
        expectEqual(loose.secondaryY, 2, "双排: 装得下时下边距 (22-18)/2 = 2")
        expectEqual(loose.mainY, loose.secondaryY + loose.secondaryHeight, "双排: 主行紧挨副行之上(2 + 8 = 10)")
        expectEqual(loose.mainY, 10, "双排: 主行底边 = 副行顶边 = 10")
        expectEqual(loose.mainY + loose.mainHeight, 20, "双排: 上边距同为 2")
        // 不变量:主行永远在副行之上、两行都在按钮内、位图高原样带回
        for (m, s): (CGFloat, CGFloat) in [(12, 11), (10, 8), (13, 12), (16, 9), (11, 11)] {
            let l = Rows.layout(mainHeight: m, secondaryHeight: s, buttonHeight: 22)
            expectEqual(l.mainY >= l.secondaryY, true, "双排: 主行在副行之上 \(m)/\(s)")
            expectEqual(l.mainY + l.mainHeight <= 22, true, "双排: 主行不出按钮顶 \(m)/\(s)")
            expectEqual(l.secondaryY >= 0, true, "双排: 副行不出按钮底 \(m)/\(s)")
            expectEqual(l.mainHeight, m, "双排: 主行位图高原样带回 \(m)")
            expectEqual(l.secondaryHeight, s, "双排: 副行位图高原样带回 \(s)")
        }
        // 读音在上(副行是罗马音 +「注音位置」上方):两格对调,各往按钮外让 readingAboveOverhang
        let above = Rows.layout(mainHeight: 12, secondaryHeight: 11, buttonHeight: 22, secondaryOnTop: true)
        expectEqual(above.secondaryY, 22 - 11 + Rows.readingAboveOverhang, "双排读音在上: 读音那一格往上让 1pt")
        expectEqual(above.mainY, -Rows.readingAboveOverhang, "双排读音在上: 原文那一格往下让 1pt")
        expectEqual(above.secondaryY - (above.mainY + above.mainHeight), 1,
                    "双排读音在上: 两格之间空 1pt(不再重叠)")
        expectEqual([above.mainHeight, above.secondaryHeight], [12, 11], "双排读音在上: 两格的高不变")
        let aboveLoose = Rows.layout(mainHeight: 10, secondaryHeight: 8, buttonHeight: 22, secondaryOnTop: true)
        expectEqual([aboveLoose.secondaryY, aboveLoose.mainY], [12, 2],
                    "双排读音在上: 装得下时整块照旧居中、只换上下,不往外让")
        for (m, s): (CGFloat, CGFloat) in [(12, 11), (10, 8), (13, 12), (16, 9), (11, 11)] {
            let l = Rows.layout(mainHeight: m, secondaryHeight: s, buttonHeight: 22, secondaryOnTop: true)
            expectEqual(l.secondaryY >= l.mainY, true, "双排读音在上: 读音在原文之上 \(m)/\(s)")
            expectEqual(l.mainHeight, m, "双排读音在上: 原文位图高原样带回 \(m)")
            expectEqual(l.secondaryHeight, s, "双排读音在上: 读音位图高原样带回 \(s)")
        }
        // 两格对调之后两行墨迹还碰不碰:照渲染侧的画法(格子和基线恒按同字号系统字体,字画在基线上)离屏画一遍,
        // 量上面那行的墨迹底到下面那行的墨迹顶。原文在上时那 1pt 重叠落在两头的留白里;对调之后挨着的换成
        // 读音的 g / y / p 下伸(位图底下不留白)和原文的汉字顶(位图顶上不留白),不往外让就会叠 1pt。
        // 字体取系统的和两款中文字体(冬青黑体格子比墨迹小;宋体的墨迹余量跟楷体一致),各两档字重。
        // 只用文件在 /System/Library/Fonts 下的预装字体:楷体、兰亭黑这类按需下载的字体,按族名一取就当场同步下载,
        // 没下过的机器(CI)上整组卡到子进程超时。见 15 章决策 178。
        do {
            func metrics(_ size: CGFloat) -> (height: CGFloat, baseline: CGFloat) {
                let system = NSFont.menuBarFont(ofSize: size)
                return Rows.rowMetrics(ascender: system.ascender, descender: system.descender)
            }
            /// 一串字画进那一格后,墨迹离格顶 / 格底各多少点(格高按 `metrics`,字画在它给的基线上)。
            func pads(_ texts: [String], font: NSFont) -> (top: CGFloat, bottom: CGFloat)? {
                let m = metrics(font.pointSize)
                let scale: CGFloat = 2
                let width = 320
                let height = Int(m.height * scale)
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                ctx.scaleBy(x: scale, y: scale)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                for text in texts {
                    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
                        .draw(with: NSRect(x: 0, y: m.baseline, width: CGFloat(width), height: m.height), options: [])
                }
                NSGraphicsContext.restoreGraphicsState()
                guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let inked = (0..<height).filter { row in (0..<width).contains { data[(row * width + $0) * 4 + 3] > 20 } }
                guard let first = inked.first, let last = inked.last else { return nil }
                return (CGFloat(first) / scale, m.height - CGFloat(last + 1) / scale)
            }
            let originals = ["歌詞の光が", "我们的歌词", "사랑해요"]
            let readings = ["kagayaku hikari ga", "jypg quietly"]
            let families: [(family: String?, file: String?)] = [
                (nil, nil),
                ("Hiragino Sans GB", "/System/Library/Fonts/Hiragino Sans GB.ttc"),
                ("Songti SC", "/System/Library/Fonts/Supplemental/Songti.ttc"),
            ]
            for (family, file) in families {
                if let file, !FileManager.default.fileExists(atPath: file) {
                    expectEqual(true, false, "双排读音在上: \(family ?? "") 是预装字体(\(file) 在),不会触发下载")
                    continue
                }
                for weight: NSFont.Weight in [.regular, .bold] {
                    func font(_ size: CGFloat) -> NSFont {
                        guard let family else { return NSFont.systemFont(ofSize: size, weight: weight) }
                        let desc = NSFontDescriptor(fontAttributes: [
                            .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight],
                        ])
                        return NSFont(descriptor: desc, size: size) ?? NSFont.menuBarFont(ofSize: size)
                    }
                    let name = "\(family ?? "系统")/\(weight == .bold ? "bold" : "regular")"
                    guard let main = pads(originals, font: font(Rows.mainPointSize)),
                          let reading = pads(readings, font: font(Rows.secondaryPointSize)) else {
                        expectEqual(true, false, "双排读音在上: 量到了墨迹(\(name))")
                        continue
                    }
                    let l = Rows.layout(mainHeight: metrics(Rows.mainPointSize).height,
                                        secondaryHeight: metrics(Rows.secondaryPointSize).height,
                                        buttonHeight: Rows.buttonHeight, secondaryOnTop: true)
                    // 视图坐标 y 向上:读音的墨迹底 = 它那一格的 y + 底下那截留白;原文的墨迹顶 = 格顶 − 上面那截留白。
                    let gap = (l.secondaryY + reading.bottom) - (l.mainY + l.mainHeight - main.top)
                    expectEqual(gap >= 1, true, "双排读音在上: 两行墨迹之间至少空 1pt(\(name) \(gap))")
                    let readingInkTop = l.secondaryY + l.secondaryHeight - reading.top
                    expectEqual(readingInkTop <= Rows.buttonHeight, true,
                                "双排读音在上: 读音的字顶没被按钮顶裁掉(\(name) \(readingInkTop))")
                }
            }
        }
        // 行高与基线(按系统字体的上伸 / 下伸):本机 SF 10pt 9.67 / -2.11 → 12 / 3,9pt 8.70 / -1.90 → 11 / 2
        // (系统字体 draw(at:) 的实际落点,逐字节比对过)
        let main = Rows.rowMetrics(ascender: 9.67, descender: -2.11)
        expectEqual(main.height, 12, "双排行高: SF 10pt 取整 12")
        expectEqual(main.baseline, 3, "双排基线: SF 10pt 离底 3")
        let sec = Rows.rowMetrics(ascender: 8.70, descender: -1.90)
        expectEqual(sec.height, 11, "双排行高: SF 9pt 取整 11")
        expectEqual(sec.baseline, 2, "双排基线: SF 9pt 离底 2")
        expectEqual(Rows.rowMetrics(ascender: 10, descender: -2).height, 12, "双排行高: 整数不多进一")
        expectEqual(Rows.rowMetrics(ascender: 10, descender: -2).baseline, 2, "双排基线: 整数不多进一")

        // 副行透明度:译文最清楚、罗马音次之、下一句最淡、不显示为 0
        expectEqual(Rows.secondaryOpacity(for: .off), 0, "双排: 不显示 → 0")
        expectEqual(Rows.secondaryOpacity(for: .translation) > Rows.secondaryOpacity(for: .romanization), true,
                    "双排: 译文比罗马音清楚")
        expectEqual(Rows.secondaryOpacity(for: .romanization) > Rows.secondaryOpacity(for: .nextLine), true,
                    "双排: 罗马音比下一句清楚")
        expectEqual(Rows.secondaryOpacity(for: .nextLine) > 0.5, true,
                    "双排: 下一句 9pt 下不能淡过 0.5(灵动岛那档 0.45 在这里读不清)")
        expectEqual(Rows.tailFadeWidth > 0, true, "双排: 副行装不下时尾部渐隐宽度为正")

        // 副行取值规则(Core 一份,灵动岛与菜单栏共用)
        let line = SyncedLyricLine(romanization: " yume naraba ", translation: "如果是梦该有多好",
                                   mainText: "夢ならば", words: nil, wordGroups: nil, side: nil)
        expectEqual(LyricSecondaryLine.off.secondaryText(currentLine: line, nextLineText: "next"), nil,
                    "副行取值: 不显示 → nil")
        expectEqual(LyricSecondaryLine.nextLine.secondaryText(currentLine: line, nextLineText: "next"), "next",
                    "副行取值: 下一句")
        expectEqual(LyricSecondaryLine.translation.secondaryText(currentLine: line, nextLineText: "next"),
                    "如果是梦该有多好", "副行取值: 译文")
        expectEqual(LyricSecondaryLine.romanization.secondaryText(currentLine: line, nextLineText: "next"),
                    "yume naraba", "副行取值: 罗马音,首尾空白剔掉")
        expectEqual(LyricSecondaryLine.nextLine.secondaryText(currentLine: line, nextLineText: "  \n"), nil,
                    "副行取值: 空白算没有")
        expectEqual(LyricSecondaryLine.translation.secondaryText(currentLine: nil, nextLineText: "next"), nil,
                    "副行取值: 没有当前句就没有译文")
        expectEqual(LyricSecondaryLine.nextLine.secondaryText(currentLine: nil, nextLineText: "next"), "next",
                    "副行取值: 下一句不依赖当前句")
    }

    // ---- 自适应槽位的自然宽(本体与设置页预览共用) ----
    do {
        func w(_ kind: LyricSecondaryLine, twoRows: Bool = true) -> CGFloat {
            MenuBarSlotPolicy.naturalWidth(mainWidth: 80, secondaryWidth: 150, twoRows: twoRows,
                                           secondaryKind: kind, maxWidth: 120)
        }
        expectEqual(w(.nextLine), 80, "槽宽: 副行是下一句时不撑宽")
        expectEqual(w(.translation), 120, "槽宽: 译文撑宽、封顶最大宽度")
        expectEqual(w(.translation, twoRows: false), 80, "槽宽: 单行就是主行宽")
    }

    // ---- 自适应槽位从整首的起步宽度起(06 章决策 34;本体与设置页预览共用,06 章决策 4) ----
    do {
        let P = MenuBarSlotPolicy.self
        expectEqual(P.songSlotWidth(naturalWidth: 90, songRowWidth: 130, maxWidth: 250), 130,
                    "起步槽宽: 比起步宽度窄的句子按起步宽度占")
        expectEqual(P.songSlotWidth(naturalWidth: 170, songRowWidth: 130, maxWidth: 250), 170,
                    "起步槽宽: 更宽的句子照旧撑宽")
        expectEqual(P.songSlotWidth(naturalWidth: 90, songRowWidth: 400, maxWidth: 250), 250,
                    "起步槽宽: 起步宽度封顶最大宽度")
        expectEqual(P.songSlotWidth(naturalWidth: 90, songRowWidth: nil, maxWidth: 250), 90,
                    "起步槽宽: 取不到起步宽度就是这一句自己的宽")
    }

    // ---- 自适应下装得下的句子谁来画:格子比文字宽就走图层(按钮的 title 恒居中,06 章决策 56) ----
    do {
        func layers(fill: Bool = false, icon: Bool = false, twoRows: Bool = false,
                    window: CGFloat, text: CGFloat) -> Bool {
            MenuBarSlotPolicy.adaptiveDrawsWithLayers(hasFillPath: fill, hasIcon: icon, twoRows: twoRows,
                                                      windowWidth: window, textWidth: text)
        }
        expectEqual(layers(window: 98.5, text: 98.5), false, "画法: 格子正好等于文字宽、没有染色 / 图标 / 双排时按钮自己画")
        expectEqual(layers(window: 140, text: 98.5), true, "画法: 起步宽度撑出空位时走图层,跟逐字那几句同一个落点")
        expectEqual(layers(fill: true, window: 98.5, text: 98.5), true, "画法: 逐字染色走图层")
        expectEqual(layers(icon: true, window: 98.5, text: 98.5), true, "画法: 进度图标走图层")
        expectEqual(layers(twoRows: true, window: 98.5, text: 98.5), true, "画法: 双排走图层")
        expectEqual(MenuBarSlotPolicy.adaptiveDrawsWithLayers(hasFillPath: false, hasIcon: false, twoRows: false,
                                                              windowWidth: 98.5, textWidth: 98.5, inlineTranslation: true),
                    true, "画法: 同一行接着译文走图层(译文那段要画淡,button.title 只有一种颜色)")
        expectEqual(MenuBarSlotPolicy.adaptiveDrawsWithLayers(hasFillPath: false, hasIcon: false, twoRows: false,
                                                              windowWidth: 98.5, textWidth: 98.5, rainbow: true),
                    true, "画法: 彩虹走图层(button.title 叠不上流动渐变,06 章决策 76)")
    }

    // ---- 歌词旁的图标律动叠进度(06 章决策 104) ----
    do {
        func animates(_ on: Bool, _ playing: Bool, _ artwork: Bool) -> Bool {
            MenuBarSlotPolicy.lyricsIconAnimates(iconAnimates: on, playing: playing, drawsPicture: artwork)
        }
        expectEqual(animates(true, true, false), true, "歌词旁律动: 动画开着、在放、画单色款时律动")
        expectEqual(animates(false, true, false), false, "歌词旁律动: 「图标动画」关着是原来的静止进度填充")
        expectEqual(animates(true, false, false), false, "歌词旁律动: 暂停静止")
        expectEqual(animates(true, true, true), false, "歌词旁律动: 画封面、「App 图标」时不动(同只剩图标那一态)")

        let menuBar = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        func src(_ name: String) -> String {
            (try? String(contentsOfFile: menuBar.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let label = src("MenuBarScrollingLabel.swift")
        expectEqual(sourceHas(label, "animates: MenuBarSlotPolicy.lyricsIconAnimates(\niconAnimates: settings.menuBarIconAnimates,\nplaying: PlaybackCoordinator.shared.isPlayingNow,\ndrawsPicture: artwork != nil || !settings.menuBarIconStyle.hasAnimation))")
                    && sourceHas(label, "&& a.size == b.size && a.animates == b.animates"), true,
                    "歌词旁律动: 本体、正中、预览共用 IconBadge.current 的判据,律动与否进判等(换态要重画)")
        let progress = sourceBody("private func applyProgressFill()", in: label)
        expectEqual(sourceHas(progress, "removeLiveIconMaskAnimations()")
                    && sourceHas(progress, "(fill: liveIconFillMask, base: liveIconBaseMask)]")
                    && sourceHas(progress, "for pair in pairs {\n// 每对的三条动画显式共享同一个 beginTime")
                    && sourceHas(progress, "iconFillClipLayer.isHidden = true\nsetBoundary(0)")
                    && !sourceHas(label, "liveIconBase.alphaValue") && !sourceHas(label, "liveIconFill.alphaValue"), true,
                    "歌词旁律动: 两份活体图标的蒙版跟静态裁剪层同一套进度几何与动画,未唱那份全亮、不压淡(同静态进度填充)")
        let live = sourceBody("private func setLiveIcon(", in: label)
        expectEqual(sourceHas(live, "liveIconBase.tintOverride = base\nliveIconFill.tintOverride = fill\nliveIconBase.present(style: icon.style, size: icon.size)\nliveIconFill.present(style: icon.style, size: icon.size)")
                    && sourceHas(live, "liveIconBase.clear()\nliveIconFill.clear()"), true,
                    "歌词旁律动: 两份同一轮搭台、同一轮退场(相位对齐),颜色是未唱色 / 已唱色")
        expectEqual(sourceHas(sourceBody("func clear()", in: label), "removeLiveIconMaskAnimations()\nsetLiveIcon(nil)")
                    && !sourceHas(sourceBody("func clearLyricsKeepingIcon()", in: label), "setLiveIcon(nil)")
                    && sourceHas(label, "iconHostLayer.isHidden = plan.icon?.animates == true"), true,
                    "歌词旁律动: 收起时摘干净,悬停三键接管时图标留着;律动时静态那两张藏着")
        let item = src("MenuBarStatusItem.swift")
        expectEqual(sourceHas(item, "liveIconView.setAnimationsPaused(paused || reduceMotion)\nscrollingLabel.setIconAnimationsPaused(paused || reduceMotion)")
                    && sourceHas(src("MenuBarCenterLyrics.swift"), "slot.label.setIconAnimationsPaused(paused || reduceMotion)\nguard paused != slot.animationsPaused else { continue }")
                    && sourceHas(label, "view.setIconAnimationsPaused(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)"), true,
                    "歌词旁律动: 看不见、「减弱动态效果」时冻住(本体、正中、设置页预览三处)")
        let liveView = src("MenuBarLiveIconView.swift")
        expectEqual(sourceHas(liveView, "tintOverride ?? (highlighted ? .selectedMenuItemTextColor : .labelColor)")
                    && sourceHas(liveView, "|\\(tintOverride?.description ?? \"-\")\""), true,
                    "歌词旁律动: 活体图标可指定颜色,位图缓存键带上它(两份颜色不串)")
        expectEqual(sourceHas(label, "view.waveformInLayer = true")
                    && sourceHas(sourceBody("private func buildWaveform()", in: liveView), "if waveformInLayer {\nmovingPart.isHidden = false")
                    && sourceHas(sourceBody("private func installWaveformFrames()", in: liveView),
                                 "animation.beginTime = movingPart.convertTime(Self.waveformEpoch, from: nil)")
                    && sourceHas(liveView, "if currentStyle == .waveform, !waveformInLayer { addWaveformEffect() }"), true,
                    "歌词旁律动: 声波款不用符号动效(不吃蒙版),改图层逐帧,相位钉在共用起点")
        expectEqual(sourceHas(liveView, "static let waveformUnlitAlpha: CGFloat = 0.55")
                    && sourceHas(sourceBody("static func waveformFrames()", in: liveView),
                                 "for c in 0 ..< 4 { out[i + c] = UInt8(min(255, (CGFloat(dim[i + c]) * unlitGain).rounded())) }"), true,
                    "歌词旁律动: 声波款没亮的条抬到 waveformUnlitAlpha,两色分界在暗条上也看得出")
    }

    // ---- 主行显示译文 / 原文接着译文(06 章决策 70) ----
    do {
        expectEqual([T.mode(translationOnly: true, secondary: .nextLine, inline: false),
                     T.mode(translationOnly: false, secondary: .translation, inline: true),
                     T.mode(translationOnly: false, secondary: .translation, inline: false),
                     T.mode(translationOnly: false, secondary: .romanization, inline: true)],
                    [.translationOnly, .inlineTranslation, .original, .original],
                    "菜单栏译文: 「显示内容」选译文优先;「同一行」只在副行是译文时起作用")
        expectEqual([T.layoutSecondary(mode: .translationOnly, secondary: .romanization),
                     T.layoutSecondary(mode: .inlineTranslation, secondary: .translation),
                     T.layoutSecondary(mode: .original, secondary: .translation)],
                    [.off, .off, .translation], "菜单栏译文: 两种译文排法都按单行排版")
        expectEqual(T.text(plainText: "Hello", translation: " 你好 ", mode: .translationOnly).text, "你好",
                    "菜单栏译文: 只显示译文,首尾空白剔掉")
        expectEqual([T.text(plainText: "Hello", translation: nil, mode: .translationOnly).text,
                     T.text(plainText: "Hello", translation: "  ", mode: .translationOnly).text],
                    ["Hello", "Hello"], "菜单栏译文: 这一句没有译文时显示原文")
        let inline = T.text(plainText: "Hello", translation: "你好", mode: .inlineTranslation)
        expectEqual(inline.text, "Hello" + T.inlineSeparator + "你好", "菜单栏译文: 同一行是原文 + 分隔符 + 译文")
        expectEqual(inline.translationStart, 5, "菜单栏译文: 画淡从原文末尾(UTF-16 位置)起,分隔符一起淡")
        expectEqual(T.text(plainText: "😀é", translation: "x", mode: .inlineTranslation).translationStart,
                    ("😀é" as NSString).length, "菜单栏译文: 画淡位置按 UTF-16 数,不按字符数")
        expectEqual(T.text(plainText: "Hello", translation: nil, mode: .inlineTranslation).translationStart == nil
                    && T.text(plainText: "Hello", translation: "你好", mode: .original).text == "Hello",
                    true, "菜单栏译文: 同一行没有译文时只有原文、不画淡;原文排法不拼译文")
        expectEqual(T.text(plainText: "مرحبا", translation: "你好", mode: .inlineTranslation).text, "مرحبا",
                    "菜单栏译文: 原文从右往左时不拼进同一行")
        expectEqual([T.slotMaxWidth(maxWidth: 160, separatorWidth: 12, mode: .inlineTranslation, upperBound: 600),
                     T.slotMaxWidth(maxWidth: 400, separatorWidth: 12, mode: .inlineTranslation, upperBound: 600),
                     T.slotMaxWidth(maxWidth: 600, separatorWidth: 12, mode: .inlineTranslation, upperBound: 600),
                     T.slotMaxWidth(maxWidth: 160, separatorWidth: 12, mode: .translationOnly, upperBound: 600),
                     T.slotMaxWidth(maxWidth: 160, separatorWidth: 12, mode: .original, upperBound: 600)],
                    [332, 600, 600, 160, 160],
                    "菜单栏译文: 同一行时原文、译文各算一份最大宽度加分隔符,封顶滑杆上限;其余排法就是最大宽度")
        do {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            func read(_ rel: String) -> String {
                (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
            }
            let item = read("lyrimuse/MenuBar/MenuBarStatusItem.swift")
            let preview = read("lyrimuse/UI/SectionPreviewBars.swift")
            expectEqual(item.components(separatedBy: "settings.menuBarLyricsWidth,").count == 1
                        && item.components(separatedBy: "settings.menuBarLyricsWidth)").count == 1
                        && sourceHas(item, "let maxWidth = MenuBarStatusItemFit.lyricsWidth(\nmaxWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings), cap: fitCap,")
                        && item.contains("let cap = min(MenuBarMarqueeRenderer.lyricsMaxWidth(AppSettings.shared),")
                        && !preview.contains("settings.menuBarLyricsWidth)") && !preview.contains("settings.menuBarLyricsWidth,")
                        && !preview.contains("settings.menuBarLyricsWidth -"),
                        true, "菜单栏译文: 状态栏那一格、正中、预览排版都读 lyricsMaxWidth,不直接读最大宽度")
        }
    }

    // ---- 面板头部点歌名 / 歌手名 / 专辑名翻到简介(06 章决策 51) ----
    // 简介页画在面板里:独立浮框或 popover 是另一扇窗,点它面板就收起了。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let panel = source("lyrimuse/MenuBar/MenuBarPanel.swift")
        let page = source("lyrimuse/MenuBar/MenuBarPanelEditorial.swift")
        expectEqual(panel.isEmpty || page.isEmpty, false, "面板简介: 读到源码")
        expectEqual(panel.components(separatedBy: "EditorialLinkText(text: display").count - 1, 3,
                    "面板简介: 歌名、歌手、专辑三行都走 EditorialLinkText")
        expectEqual(panel.contains("available: titleOpensSongNotes,")
                    && panel.contains("editorial.song != nil && !playback.isCurrentTrackAdBreak && !playback.isRadioTalkBreak"), true,
                    "面板简介: 广告、电台口白时歌名那一行不接")
        expectEqual(panel.components(separatedBy: "EditorialNotesStore.shared.retain()").count - 1, 1, "面板简介: 开面板登记一次预取")
        expectEqual(panel.components(separatedBy: "EditorialNotesStore.shared.release()").count - 1, 1, "面板简介: 收面板放掉")
        expectEqual(panel.contains("PanelEditorialPage(card: card, back: { editorialKind = nil })")
                    && panel.contains("if missing { editorialKind = nil }"), true,
                    "面板简介: 翻到简介页有返回,换歌撤掉简介时退回钮块网格")
        expectEqual(page.contains("NSPanel") || page.contains(".popover("), false,
                    "面板简介: 简介页不另开窗口、不用 popover")
    }

    // ---- 「歌词管理」那一格的背面(06 章决策 43) ----
    // 面板里不许弹确认框(另一扇窗,点它面板就收起了),要确认的在行内问;重新匹配跟歌词窗口那颗共用一份实现。
    // ---- 面板逐字行走图层行(契约):别换回 30Hz TimelineView 逐帧重算整个面板(06 章决策 54) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let panel = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/MenuBar/MenuBarPanel.swift"),
                                 encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(panel, contain: "return OverlayScrollingLyricRow("), true,
                    "面板逐字行(契约): 有逐字时间轴的那一档走 OverlayScrollingLyricRow")
        expectEqual(sourceBytes(panel, contain: "TimelineView(.animation"), false,
                    "面板逐字行(契约): 面板里没有逐帧的 TimelineView")
        expectEqual(sourceBytes(panel, contain: "paused: !playback.lyricsClockRunning || playback.currentLineFillSettled,"), true,
                    "面板逐字行(契约): 没在放、这一行填完就停表")
        expectEqual(sourceBytes(panel, contain: "timingEpoch: LyricsTimingEpoch.of(anchor: playback.anchor, pausedPositionMs: playback.pausedPositionMs,")
                        && sourceBytes(panel, contain: "rate: playback.playbackRate,"), true,
                    "面板逐字行(契约): 调了歌词偏移、重锚当场按新基准重装,倍速按速率排")
    }

    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let panel = source("lyrimuse/MenuBar/MenuBarPanel.swift")
        let quick = source("lyrimuse/MenuBar/MenuBarPanelQuickSettings.swift")
        let rows = source("lyrimuse/MenuBar/MenuBarPanelLyricsManagerQuick.swift")
        let settingsView = source("lyrimuse/SettingsView.swift")
        let actions = source("lyrimuse/UI/LyricsWindowActions.swift")
        expectEqual(sourceHas(panel, "on: false, quick: .lyricsManager,\n                         action: openLyricsManagerAction)")
                    && panel.contains("case .lyricsManager: return openLyricsManagerAction"), true,
                    "歌词管理背面: 格子接上快捷设置,短按和头部「打开」是同一条闭包")
        expectEqual(quick.contains("case \"lyrics-manager\": self = .lyricsManager")
                    && quick.contains("PanelLyricsManagerRows(close: close, pending: $lyricsManagerPending)")
                    && quick.contains("case .lyricsManager: return SettingsSearchCatalog.lyricsManageSectionValue")
                    && quick.contains("UserDefaults.standard.set(section, forKey: SettingsSearchCatalog.lyricsSectionKey)"), true,
                    "歌词管理背面: 深链取值、两组行、「全部设置…」翻到「歌词 › 歌词库」")
        // 后加的几格也能翻面(06 章决策 92):深链取值来回认得,格子都接上了背面。
        let newTargets = [("translation", "translation"), ("romanization", "romanization"), ("overlay-font", "overlayFont"),
                          ("lyrics-offset", "lyricsOffset"), ("lock-position", "lockPosition"), ("mini-window", "miniWindow")]
        expectEqual(newTargets.allSatisfy { value, name in
            quick.contains("case \"\(value)\": self = .\(name)") && quick.contains("case .\(name): return \"\(value)\"")
        }, true, "面板背面: 新的几格深链取值两个方向都写了")
        expectEqual(["quick: .translation", "quick: .romanization", "quick: .overlayFont", "quick: .lyricsOffset",
                     "quick: .lockPosition", "quick: .miniWindow"].allSatisfy { panel.contains($0) }, true,
                    "面板背面: 译文、读音、字号、歌词偏移、锁定位置、迷你窗口几格都能长按翻面")
        expectEqual(SettingsSearchCatalog.lyricsManageSectionValue == "manage"
                    && settingsView.contains("case fetch, translation, display, manage"), true,
                    "歌词管理背面: 「管理」分段的取值跟设置页枚举对得上")
        expectEqual(!rows.contains(".alert(") && !rows.contains(".confirmationDialog(") && !rows.contains(".popover("), true,
                    "歌词管理背面: 不弹确认框 / popover(另一扇窗,点它面板就收起了),要确认的在行内问")
        expectEqual(rows.contains("guard let target = rematch.prepare() else { return }")
                    && actions.contains("guard let target = prepare() else { return }"), true,
                    "歌词管理背面: 重新匹配跟歌词窗口那颗共用 LyricsWindowRematch.prepare()")
        // 只放正在放的这首的动作;歌词库的批量匹配 / 扫描间隔 / 锁定手选歌词走「全部设置…」(用户嫌挤,拿掉了)。
        expectEqual(!rows.contains("LyricsFillSweep") && !rows.contains("manualPickLocksLyrics")
                    && !rows.contains("lyricsSweepGapSecs") && !rows.contains("LyricsExternalEditor"), true,
                    "歌词管理背面: 不收歌词库那一组,也不收外部编辑器")
        // 窗口跟着内容长高:尺寸由宿主视图在 layout() 里报。GeometryReader + PreferenceKey 那条在内容比窗口高时不来(06 章决策 44)。
        expectEqual(panel.contains("host.onFittingSizeChange = { [weak self] size in self?.place(size: size) }")
                    && sourceHas(panel, "guard MenuBarPanelPlacement.needsReport(fitting: fitting, current: bounds.size) else { return }\nreportingFittingSize = true\nonFittingSizeChange?(fitting)")
                    // 编辑布局时收集各格位置(拖动判定用)那一处不管尺寸,放行;别的 onPreferenceChange 一律不许。
                    && panel.components(separatedBy: "onPreferenceChange(").count
                        == panel.components(separatedBy: "onPreferenceChange(PanelTileFramesKey.self)").count, true,
                    "面板尺寸: 宿主视图 layout() 里当场报 fittingSize,不用 PreferenceKey、不推到下一拍")
        // 窗口尺寸只有摆位一个改动方:改 frame 前先把内容视图(玻璃底)设成新尺寸,不然 setFrame 里那次布局由约束按玻璃底
        // 旧尺寸再改一次窗口、往上推出可用区;改完再对齐一次(06 章决策 52)。主面板和「可添加」都走这一处(06 章决策 102)。
        let applyBody = sourceBody("private static func apply(_ frame: NSRect, to window: NSWindow)", in: panel)
        let alignContent = "if let content = window.contentView, content.frame.size != frame.size {\ncontent.frame = NSRect(origin: .zero, size: frame.size)\n}"
        expectEqual(sourceHas(applyBody, alignContent + "\nif window.frame != frame { window.setFrame(frame, display: true) }\n" + alignContent)
                    && panel.components(separatedBy: "setFrame(").count == 2
                    && sourceHas(sourceBody("private func place(size: CGSize)", in: panel),
                                 "let frame = MenuBarPanelPlacement.frame(fitting: size, anchor: buttonRect, visible: visible)")
                    && sourceHas(sourceBody("private func place(size: CGSize)", in: panel), "Self.apply(frame, to: window)")
                    && sourceHas(sourceBody("private func placeGallery()", in: panel), "Self.apply(frame, to: window)"), true,
                    "面板尺寸: 先把内容视图设成新尺寸再改窗口、改完再对齐,主面板和「可添加」都只经这一处改 frame")
        // 锚点窗口还没摆上屏(冷启动后系统还没排好新状态栏项)时按它摆,面板 1 点高、在屏外,宿主每轮布局都报尺寸,主线程一直在
        // 摆窗口(06 章决策 109)。摆位先判锚点在不在屏上,不在就借菜单栏下沿正中,锚点窗口挪到位再重摆;收起时不再盯。
        let placeBody = sourceBody("private func place(size: CGSize)", in: panel)
        let observeBody = sourceBody("private func observeAnchorWindow(_ anchorWindow: NSWindow?)", in: panel)
        expectEqual(sourceHas(placeBody, "if !MenuBarPanelPlacement.anchorIsPlaced(anchorWindow.frame, screens: NSScreen.screens.map(\\.frame)),")
                    && sourceHas(placeBody, "followsAnchorWindow = true\nvisible = screen.visibleFrame\nbuttonRect = MenuBarPanelPlacement.fallbackAnchor(screen: screen.frame, visible: visible)\n}\nlet frame = MenuBarPanelPlacement.frame(")
                    && sourceHas(sourceBody("func toggle(relativeTo anchor: NSView", in: panel), "open(quick: quick, editing: editing, anchorWindow: anchor.window)")
                    && sourceHas(sourceBody("private func open(quick: PanelQuickTarget?", in: panel), "observeAnchorWindow(anchorWindow)\nwindow.setContent(host)")
                    && sourceHas(sourceBody("func close()", in: panel), "observeAnchorWindow(nil)")
                    && sourceHas(observeBody, "followsAnchorWindow = false\nguard let anchorWindow else { return }")
                    && sourceHas(observeBody, "guard let self, self.followsAnchorWindow, let host = self.panelHost else { return }\nself.place(size: host.fittingSize)"), true,
                    "面板摆位: 锚点还没上屏时借菜单栏下沿正中、锚点窗口挪动时重摆,收起时拆掉")
        // 灵动岛上的键开的面板挂在一块屏幕矩形下面(05 章决策 167):不挂状态栏按钮(图标不反白、图标看不见也打得开)、不盯锚点窗口,
        // 收起的每条路都告诉打开的一方(放开撑着的展开卡),点那块矩形不算点到外面。
        let belowBody = sourceBody("func toggle(below anchor: @escaping () -> (rect: NSRect, visible: NSRect)?, onClose: @escaping () -> Void)", in: panel)
        expectEqual(sourceHas(belowBody, "anchorView = nil\nanchorRect = anchor\nself.onClose = onClose\nopen(quick: nil, editing: false, anchorWindow: nil)"), true,
                    "面板挂屏幕矩形: 清掉视图锚点、记下矩形和收起回调,不盯锚点窗口")
        expectEqual(sourceHas(sourceBody("func close()", in: panel), "anchorRect = nil\nisInvisible = false\nlet closed = onClose\nonClose = nil")
                    && sourceHas(sourceBody("func close()", in: panel), "onVisibilityChange?(false)\nclosed?()"), true,
                    "面板挂屏幕矩形: 收起时调一次收起回调、清掉矩形")
        expectEqual(sourceHas(placeBody, "if let anchorRect {\nguard let fixed = anchorRect() else { return }\n"
                              + "Self.apply(MenuBarPanelPlacement.frame(fitting: size, anchor: fixed.rect, visible: fixed.visible), to: window)"), true,
                    "面板挂屏幕矩形: 摆位用同一个 MenuBarPanelPlacement.frame,屏和可用区由锚点给")
        expectEqual(sourceHas(sourceBody("private var anchorScreenRect: NSRect?", in: panel), "if let anchorRect { return anchorRect()?.rect }"), true,
                    "面板挂屏幕矩形: 点那块矩形不算点到外面")
        let statusItem = source("lyrimuse/MenuBar/MenuBarStatusItem.swift")
        let statusToggle = sourceBody("func togglePanel(below anchor:", in: statusItem)
        expectEqual(sourceHas(statusToggle, "panelController.toggle(below: anchor, onClose: onClose)\nreturn panelIsOpen")
                    && !statusToggle.contains("statusItem"), true,
                    "面板挂屏幕矩形: 灵动岛那条不读状态栏按钮")
        // 内容贴顶:对不上高度的那一帧不许上下居中(翻面时整个面板抖一下),minHeight: 0 不能省(06 章决策 45)。
        expectEqual(panel.contains(".frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)"), true,
                    "面板尺寸: 内容贴着窗口顶边摆")
    }

    // ---- 菜单栏左键面板摆在哪(06 章决策 102) ----
    do {
        // 内建屏 1470×956、可用区 y 64…923,菜单栏图标在顶上;外接屏在它正上方。
        let visible = CGRect(x: 0, y: 64, width: 1470, height: 859)
        let anchor = CGRect(x: 1000, y: 923, width: 30, height: 33)
        let normal = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384), anchor: anchor, visible: visible)
        expectEqual(normal, CGRect(x: 847, y: 535, width: 336, height: 384), "面板摆位: 顶边贴锚点下沿留 4、水平居中在锚点下面")
        let tall = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 1500), anchor: anchor, visible: visible)
        expectEqual(tall.maxY <= visible.maxY && tall.maxY == 919 && tall.minY == visible.minY + MenuBarPanelPlacement.margin, true,
                    "面板摆位: 比可用区高时截短到可用区里,顶边不往上推到上面那块屏")
        let half = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336.5, height: 383.5), anchor: anchor, visible: visible)
        expectEqual(half.size, CGSize(width: 337, height: 384), "面板摆位: 宽高按整点向上取整(窗口尺寸落在整点上)")
        let edge = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 200), anchor: CGRect(x: 1450, y: 923, width: 20, height: 33), visible: visible)
        expectEqual(edge.maxX, visible.maxX - MenuBarPanelPlacement.margin, "面板摆位: 锚点贴屏幕右边时左挪到可用区里")
        // 冷启动后状态栏项窗口先在 (0, 0) 高 0,再挪到屏幕下沿外面,最后才到菜单栏上(06 章决策 109)。
        let screens = [CGRect(x: 0, y: 0, width: 1470, height: 956)]
        expectEqual(MenuBarPanelPlacement.anchorIsPlaced(CGRect(x: 1155, y: 923, width: 38, height: 33), screens: screens), true, "面板锚点: 菜单栏上的图标窗口算摆好了")
        expectEqual(MenuBarPanelPlacement.anchorIsPlaced(CGRect(x: 0, y: 0, width: 38, height: 0), screens: screens)
                    || MenuBarPanelPlacement.anchorIsPlaced(CGRect(x: 0, y: -33, width: 54, height: 33), screens: screens), false,
                    "面板锚点: 窗口高 0、在屏幕下沿外面的都不算摆好")
        expectEqual(MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384), anchor: CGRect(x: 0, y: 0, width: 38, height: 0), visible: visible).height, 1,
                    "面板锚点: 按没摆好的锚点摆,面板只剩 1 点高(所以要先判)")
        let fallback = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384),
                               anchor: MenuBarPanelPlacement.fallbackAnchor(screen: screens[0], visible: visible), visible: visible)
        expectEqual(fallback, CGRect(x: 567, y: 535, width: 336, height: 384), "面板锚点: 没摆好时摆在菜单栏下沿正中,高度照内容")
        // 灵动岛上的键当锚点(05 章决策 167):居中在键下面、顶边贴卡片下沿留 4,贴屏幕边时夹进可用区。
        let key = CGRect(x: 760, y: 868, width: 22, height: 22)
        let underKey = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384), anchor: MenuBarPanelPlacement.notchAnchor(button: key, cardBottom: 840), visible: visible)
        expectEqual(underKey, CGRect(x: 603, y: 452, width: 336, height: 384), "面板挂灵动岛: 水平居中在键下面、顶边在卡片下沿下面 4")
        expectEqual(underKey.midX == key.midX && underKey.maxY == 840 - MenuBarPanelPlacement.gap, true, "面板挂灵动岛: 不跟展开卡叠")
        let nearEdge = MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384),
                               anchor: MenuBarPanelPlacement.notchAnchor(button: CGRect(x: 1440, y: 900, width: 22, height: 22), cardBottom: 880), visible: visible)
        expectEqual(nearEdge.maxX, visible.maxX - MenuBarPanelPlacement.margin, "面板挂灵动岛: 键贴屏幕右边时左挪到可用区里")
        expectEqual(MenuBarPanelPlacement.notchAnchor(button: key, cardBottom: 900).height, 0, "面板挂灵动岛: 键在卡片下沿以下时高度不为负")
        expectEqual(MenuBarPanelPlacement.frame(fitting: CGSize(width: 336, height: 384), anchor: MenuBarPanelPlacement.notchAnchor(button: key, cardBottom: 950), visible: visible).maxY,
                    visible.maxY, "面板挂灵动岛: 卡片下沿高过菜单栏下沿时顶边夹在可用区里")
        expectEqual(MenuBarPanelPlacement.needsReport(fitting: CGSize(width: 336.5, height: 383.5), current: CGSize(width: 337, height: 384)), false,
                    "面板报尺寸: 跟摆位同一个整点口径,摆好之后不再觉得差半点")
        expectEqual(MenuBarPanelPlacement.needsReport(fitting: CGSize(width: 336, height: 385), current: CGSize(width: 336, height: 384)), true,
                    "面板报尺寸: 差到一点就报")
    }

    // ---- 状态栏那一格被系统藏掉:判位置、收窄一次、只留图标、地方回来了放宽(06 章决策 114、117) ----
    do {
        // 1470×956 的刘海屏,刘海 645.5～824.5(auxiliaryTopLeftArea / auxiliaryTopRightArea 实测)。
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let notched = [MenuBarStatusItemFit.Screen(frame: screen, notch: 645.5...824.5)]
        let plain = [MenuBarStatusItemFit.Screen(frame: screen, notch: nil)]
        // 新建 40 / 400 / 900pt 的状态栏项、停稳之后的按钮窗口(探针实测的 frame):40 报在刘海右边,窗口左缘比刘海右沿早 1.5、
        // 内容 831～871;400 和 900 都被挪到主屏下沿外面。只看 frame 的判法,不带「显示隐藏菜单栏项目」按钮。
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 823, y: 923, width: 56, height: 33), length: 40, screens: notched), .onMenuBar,
                    "状态栏放不下: 40pt 在菜单栏上,窗口两侧的边距压到刘海不算")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 0, y: -33, width: 416, height: 33), length: 400, screens: notched), .offScreen,
                    "状态栏放不下: 400pt 被挪到屏幕下沿外")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 0, y: -33, width: 916, height: 33), length: 900, screens: notched), .offScreen,
                    "状态栏放不下: 900pt 被挪到屏幕下沿外")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 600, y: 923, width: 416, height: 33), length: 400, screens: notched), .underNotch,
                    "状态栏放不下: 400pt 摆在菜单栏那一行但横跨刘海")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 600, y: 923, width: 416, height: 33), length: 400, screens: plain), .onMenuBar,
                    "状态栏放不下: 没有刘海的屏同一个位置算在菜单栏上")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 0, y: 0, width: 38, height: 0), length: 22, screens: notched), .pending,
                    "状态栏放不下: 冷启动头几秒窗口在 (0, 0) 高 0,不下结论")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: -2000, y: 923, width: 56, height: 33), length: 40, screens: plain), .offScreen,
                    "状态栏放不下: 被推到屏幕左边外面也算藏掉")
        let stacked = notched + [MenuBarStatusItemFit.Screen(frame: CGRect(x: -300, y: 956, width: 2560, height: 1440), notch: nil)]
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 1900, y: 2363, width: 56, height: 33), length: 40, screens: stacked), .onMenuBar,
                    "状态栏放不下: 摆在上面那块外接屏的菜单栏上")
        // 状态栏窗口全机一个高度:本机外接屏菜单栏 30pt(上沿 2396),窗口仍是内建屏那 33pt,实测 2365～2398,顶边高出上沿 2。
        // 内建屏菜单栏 38pt、外接屏 24pt 时同一扇窗口 2365～2403,顶边高出 7,按顶边判会当成屏外(06 章决策 118)。
        let external = notched + [MenuBarStatusItemFit.Screen(frame: CGRect(x: -553, y: 956, width: 2560, height: 1440), notch: nil)]
        expectEqual([MenuBarStatusItemFit.placement(window: CGRect(x: 1432, y: 2365, width: 306, height: 33), length: 289.5, screens: external),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 1432, y: 2365, width: 306, height: 38), length: 289.5, screens: external),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 1432, y: 2358.5, width: 306, height: 46), length: 289.5, screens: external)],
                    [.onMenuBar, .onMenuBar, .onMenuBar], "状态栏放不下: 窗口比这块屏的菜单栏高、上下各探出一截也算在菜单栏上")
        expectEqual([MenuBarStatusItemFit.placement(window: CGRect(x: 1432, y: 2398, width: 306, height: 33), length: 289.5, screens: external),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 1432, y: 2300, width: 306, height: 33), length: 289.5, screens: external),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 0, y: -33, width: 316, height: 33), length: 300, screens: external)],
                    [.offScreen, .offScreen, .offScreen], "状态栏放不下: 整扇在屏幕上沿外、在菜单栏下面、在主屏下沿外都不算在菜单栏上")
        // 主屏是 1920×1080@1x 外接屏、内建 14 寸刘海屏 1800×1169@2x 在右边(上沿 945)时诊断包里读到的窗口:全机 39pt,
        // 外接屏上 1046～1085 顶边高出 5,按顶边判会当成屏外;内建屏上 906～945(06 章决策 118)。
        let reporter = [MenuBarStatusItemFit.Screen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), notch: nil),
                        MenuBarStatusItemFit.Screen(frame: CGRect(x: 1920, y: -224, width: 1800, height: 1169), notch: 2710...2930)]
        expectEqual([MenuBarStatusItemFit.placement(window: CGRect(x: 1384, y: 1046, width: 38, height: 39), length: 22, screens: reporter),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 1229, y: 1046, width: 193, height: 39), length: 177.385992, screens: reporter),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 2930, y: 906, width: 266, height: 39), length: 250, screens: reporter),
                     MenuBarStatusItemFit.placement(window: CGRect(x: 0, y: -39, width: 38, height: 39), length: 22, screens: reporter)],
                    [.onMenuBar, .onMenuBar, .onMenuBar, .offScreen], "状态栏放不下: 主屏是外接屏、窗口顶边高出它 5pt 也算在菜单栏上,挪到主屏下沿外不算")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: MenuBarStatusItemFit.contentRect(window: CGRect(x: 1432, y: 2365, width: 306, height: 38), length: 289.5),
                                    screens: external, menusMaxX: nil, reservesOverflowButton: true), 2226,
                    "状态栏放不下: 窗口比菜单栏高时照样认出在哪块屏、按那块屏估长")
        expectEqual([MenuBarStatusItemFit.Placement.pending, .onMenuBar, .offScreen, .underNotch, .overflowed].map(\.isHidden),
                    [false, false, true, true, true], "状态栏放不下: 屏外、压刘海、在「显示隐藏菜单栏项目」按钮左边算藏掉")
        // MenuBarAgent 排的菜单栏(实测):305pt 窗口 872～1193 画得出来,「显示隐藏菜单栏项目」按钮在它左边 847～864.5;
        // 310pt 画面上没有,窗口却报 859～1185,按钮挪到 1168～1185.5。辅助功能坐标 y 1、高 30,换成 AppKit 是 925。
        let buttonLeft = CGRect(x: 847, y: 925, width: 17.5, height: 30)
        let buttonRight = CGRect(x: 1168, y: 925, width: 17.5, height: 30)
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 872, y: 923, width: 321, height: 33), length: 305, screens: notched,
                                overflowButton: buttonLeft), .onMenuBar, "状态栏放不下: 在那颗按钮右边算在菜单栏上")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 859, y: 923, width: 326, height: 33), length: 310, screens: notched,
                                overflowButton: buttonRight), .overflowed, "状态栏放不下: 窗口报在菜单栏上、压在那颗按钮底下算藏掉")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 859, y: 923, width: 326, height: 33), length: 310, screens: notched,
                                overflowButton: CGRect(x: 1168, y: 2360, width: 17.5, height: 30)), .onMenuBar,
                    "状态栏放不下: 那颗按钮在别的屏上不看它")
        expectEqual(MenuBarStatusItemFit.placement(window: CGRect(x: 872, y: 923, width: 321, height: 33), length: 305, screens: notched,
                                overflowButton: CGRect(x: 1250, y: 925, width: 17.5, height: 30)), .onMenuBar,
                    "状态栏放不下: 整颗在内容右边的按钮不算压着它")
        // 290pt 那一格窗口 887～1193(实测),内容右缘 1185:1185 - (刘海右沿 824.5 + 那颗按钮 40) - 16 = 304,放得下的 305 以内。
        let last = MenuBarStatusItemFit.contentRect(window: CGRect(x: 887, y: 923, width: 306, height: 33), length: 290)
        expectEqual(last, CGRect(x: 895, y: 923, width: 290, height: 33), "状态栏放不下: 内容那一段去掉窗口两侧边距")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: last, screens: notched, menusMaxX: 300, reservesOverflowButton: true), 304,
                    "状态栏放不下: MenuBarAgent 上按刘海右沿加上那颗按钮要占的那一截估")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: last, screens: notched, menusMaxX: 300), 344,
                    "状态栏放不下: 老系统有刘海时按刘海右沿估,不看 App 菜单")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: last, screens: plain, menusMaxX: 400), 769,
                    "状态栏放不下: 没有刘海时按前台 App 菜单的右缘估")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: last, screens: plain, menusMaxX: nil), 1169,
                    "状态栏放不下: 读不到 App 菜单按屏幕左缘估")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: CGRect(x: 0, y: -33, width: 40, height: 33), screens: notched, menusMaxX: nil), nil,
                    "状态栏放不下: 不在菜单栏上的位置估不出")
        // 本机实测:283.6pt 那一格窗口 893～1193,那颗按钮贴着它摆在 876～894;右边别家的项变宽把它挤到 851～1149(282pt)
        // 被藏掉。按此刻的位置估 1141 - 864.5 - 16 = 260 放得下;拿那颗按钮的右缘估会得出 282,跟现在一样长,收窄等于没收。
        let squeezed = MenuBarStatusItemFit.contentRect(window: CGRect(x: 851, y: 923, width: 298, height: 33), length: 282)
        expectEqual(MenuBarStatusItemFit.fittingLength(content: squeezed, screens: notched, menusMaxX: nil, reservesOverflowButton: true), 260,
                    "状态栏放不下: 被挤走时按此刻的位置估,收窄到真放得下的长度")
        expectEqual(MenuBarStatusItemFit.screen(of: squeezed, in: stacked)?.frame, screen, "状态栏放不下: 内容在哪块屏的菜单栏上")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 900, fittingLength: 352, narrowedBefore: false, halvedBefore: false, minimumLength: 111), .narrow(352),
                    "状态栏放不下: 头一次藏掉收窄到估出来的长度")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 352, fittingLength: 300, narrowedBefore: true, halvedBefore: true, minimumLength: 111), .iconOnly,
                    "状态栏放不下: 收窄过、减过半仍藏掉就只留图标,估出来更窄也不再试")
        expectEqual([MenuBarStatusItemFit.fallback(hiddenLength: 304, fittingLength: 304, narrowedBefore: true, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 200, fittingLength: nil, narrowedBefore: true, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 111, fittingLength: 90, narrowedBefore: true, halvedBefore: false, minimumLength: 111)],
                    [.narrow(152), .narrow(111), .iconOnly], "状态栏放不下: 收窄后的那一格也藏掉(估长偏大)再减半一次,不窄于最窄的歌词格")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 300, fittingLength: 100, narrowedBefore: false, halvedBefore: false, minimumLength: 111), .iconOnly,
                    "状态栏放不下: 估出来放不下最窄的歌词格就只留图标")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 300, fittingLength: nil, narrowedBefore: false, halvedBefore: false, minimumLength: 111), .iconOnly,
                    "状态栏放不下: 估不出就只留图标")
        expectEqual([MenuBarStatusItemFit.fallback(hiddenLength: 300, fittingLength: 400, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 289.5, fittingLength: 304, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 180, fittingLength: 304, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 111, fittingLength: 304, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                     MenuBarStatusItemFit.fallback(hiddenLength: 289.5, fittingLength: 304, narrowedBefore: true, halvedBefore: true, minimumLength: 111)],
                    [.narrow(150), .narrow(144), .narrow(111), .iconOnly, .iconOnly],
                    "状态栏放不下: 估出来不比现在短(估长不可信)先试一次整格减半,不窄于最窄的歌词格;收窄过就只留图标")
        // 固定 / 自适应来回切那次(06 章决策 137),本机 1470 宽的刘海屏,两颗胶囊 49 + 59,那颗按钮在 988～1006:摆在菜单栏上的
        // 125pt 那一格窗口 1013～1154;排成 285 被收进按钮,窗口报 845～1146;点开那颗按钮时摆在 324～625;收回去又报 845～1146。
        do {
            let button = CGRect(x: 988, y: 925, width: 18, height: 30)
            let placedAt = MenuBarStatusItemFit.contentRect(window: CGRect(x: 1013, y: 923, width: 141, height: 33), length: 125)
            let stowed = MenuBarStatusItemFit.contentRect(window: CGRect(x: 845, y: 923, width: 301, height: 33), length: 285)
            let tray = CGRect(x: 324, y: 923, width: 301, height: 33)
            let trayContent = MenuBarStatusItemFit.contentRect(window: tray, length: 285)
            func room(_ content: CGRect) -> CGFloat? {
                MenuBarStatusItemFit.fittingLength(content: content, screens: notched, menusMaxX: nil, reservesOverflowButton: true, neighbors: 140)
            }
            expectEqual([MenuBarStatusItemFit.placement(window: tray, length: 285, screens: notched, overflowButton: button, expandsLeftOfNotch: true),
                         MenuBarStatusItemFit.placement(window: tray, length: 285, screens: notched, overflowButton: nil, expandsLeftOfNotch: true),
                         MenuBarStatusItemFit.placement(window: tray, length: 285, screens: notched),
                         MenuBarStatusItemFit.placement(window: tray, length: 285, screens: plain, expandsLeftOfNotch: true)],
                        [.overflowed, .overflowed, .onMenuBar, .onMenuBar], "切宽度模式: 点开那颗按钮时临时摆在刘海左边的不算摆好了")
            expectEqual([room(MenuBarStatusItemFit.hiddenContent(stowed, lastPlaced: placedAt, screens: notched)),
                         room(MenuBarStatusItemFit.hiddenContent(trayContent, lastPlaced: placedAt, screens: notched)), room(placedAt)],
                        [125, 125, 125], "切宽度模式: 被藏掉之后估出来的跟切之前摆着的一样长")
            // 右边别家真变宽了 44pt(决策 117 那次)照此刻的位置估;没记过位置、挪出屏外的原样返回。
            let before = MenuBarStatusItemFit.contentRect(window: CGRect(x: 893, y: 923, width: 300, height: 33), length: 284)
            let off = CGRect(x: 0, y: -33, width: 285, height: 33)
            expectEqual([MenuBarStatusItemFit.hiddenContent(squeezed, lastPlaced: before, screens: notched),
                         MenuBarStatusItemFit.hiddenContent(stowed, lastPlaced: nil, screens: notched),
                         MenuBarStatusItemFit.hiddenContent(off, lastPlaced: placedAt, screens: notched),
                         MenuBarStatusItemFit.hiddenContent(stowed, lastPlaced: placedAt.offsetBy(dx: 0, dy: 1400), screens: stacked),
                         MenuBarStatusItemFit.hiddenContent(stowed, lastPlaced: stowed.offsetBy(dx: -8, dy: 0), screens: notched)],
                        [squeezed, stowed, off, stowed, stowed], "切宽度模式: 右边真变窄了、没有上一次位置、不在同一块屏时照此刻的位置估")
            expectEqual([MenuBarStatusItemFit.isLeftOfNotch(trayContent, screens: notched), MenuBarStatusItemFit.isLeftOfNotch(stowed, screens: notched),
                         MenuBarStatusItemFit.isLeftOfNotch(trayContent, screens: plain)], [true, false, false], "切宽度模式: 在不在刘海左边")
            // 没收窄过、摆着 110 时切成固定(285):先收到 125 再排,不先被藏掉一次。
            func ahead(_ length: CGFloat, _ room: CGFloat?, _ button: CGRect?) -> CGFloat? {
                MenuBarStatusItemFit.capAhead(length: length, room: room, content: placedAt, overflowButton: button, screens: notched, minimumLength: 105)
            }
            expectEqual([ahead(285, 125, button), ahead(126, 125, button), ahead(125, 125, button), ahead(285, 300, button)], [125, 125, nil, nil],
                        "切宽度模式: 菜单栏满了、估长不够时先收到估长再排,够就照常排")
            expectEqual([ahead(285, 125, nil), ahead(285, nil, button), ahead(285, 100, button), ahead(285, 125, button.offsetBy(dx: 200, dy: 0)),
                         ahead(285, 125, button.offsetBy(dx: 0, dy: 1400))], [nil, nil, nil, nil, nil],
                        "切宽度模式: 没有那颗按钮、估不出、不够最窄、按钮不在左边、在别的屏上时不先收")
        }
        // 左边要让给别家的宽度(06 章决策 119)。本机 12-05 实测:290pt 那一格(窗口 887～1193)被收进「显示隐藏菜单栏项目」按钮,
        // 按钮在 998.5～1016;RunCat、cmux、Dropover、Snug 右缘对齐按钮压在它底下,按钮右边还有两组系统项(26、22)
        // 和 LemonMonitor(44),右边是输入法、Siri、时钟那几组。辅助功能 y 换成 AppKit:高 24 的 927.5,高 33 的 923,高 22 的 928.5。
        let hiddenWide = MenuBarStatusItemFit.contentRect(window: CGRect(x: 887, y: 923, width: 306, height: 33), length: 289.5)
        let overflow = CGRect(x: 998.5, y: 925, width: 17.5, height: 30)
        let menuBarAgent: Int32 = 1, lemon: Int32 = 2, runCat: Int32 = 3, cmux: Int32 = 4, dropover: Int32 = 5, snug: Int32 = 6,
            input: Int32 = 7, siri: Int32 = 8
        let squeezedItems: [Int32: [CGRect]] = [
            menuBarAgent: [overflow, CGRect(x: 1031, y: 923, width: 26, height: 33), CGRect(x: 1073, y: 923, width: 22, height: 33),
                           CGRect(x: 1253, y: 923, width: 26, height: 33), CGRect(x: 1325, y: 923, width: 125, height: 33)],
            lemon: [CGRect(x: 1111, y: 928.5, width: 44, height: 22)],
            runCat: [CGRect(x: 942, y: 927.5, width: 74, height: 24)], cmux: [CGRect(x: 980, y: 927.5, width: 36, height: 24)],
            dropover: [CGRect(x: 984, y: 927.5, width: 24, height: 24)], snug: [CGRect(x: 984, y: 927.5, width: 24, height: 24)],
            input: [CGRect(x: 1200, y: 927.5, width: 46, height: 24)], siri: [CGRect(x: 1294, y: 927.5, width: 16, height: 24)],
        ]
        let kept = MenuBarStatusItemFit.neighbors(itemsByOwner: squeezedItems, content: hiddenWide, screens: notched,
                                                  overflowButton: overflow, remembered: nil)
        expectEqual(kept.width == 140 && kept.kept == [menuBarAgent, lemon], true,
                    "状态栏放不下: 有那颗按钮时只数按钮右边、自己右缘以左的别家(每项加 16 的间距),收进按钮的、右边的都不数")
        let keptRoom = MenuBarStatusItemFit.fittingLength(content: hiddenWide, screens: notched, menusMaxX: nil,
                                                          reservesOverflowButton: true, neighbors: kept.width)
        expectEqual(keptRoom, 164, "状态栏放不下: 估长扣掉左边让不出的别家,1184.75 - 864.5 - 16 - 140 = 164")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 289.5, fittingLength: keptRoom, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                    .narrow(164), "状态栏放不下: 按扣掉别家的估长收窄,不直接只留图标")
        // 只留图标之后那颗按钮不在了,收进去的几家都放回菜单栏上(本机同一时刻 Snug 866、cmux 896、Dropover 938、RunCat 968)。
        let iconContent = CGRect(x: 1171, y: 923, width: 22, height: 33)
        var openItems = squeezedItems
        openItems[menuBarAgent] = squeezedItems[menuBarAgent]?.filter { $0 != overflow }
        openItems[runCat] = [CGRect(x: 968, y: 927.5, width: 55, height: 24)]
        openItems[cmux] = [CGRect(x: 896, y: 927.5, width: 36, height: 24)]
        openItems[dropover] = [CGRect(x: 938, y: 927.5, width: 24, height: 24)]
        openItems[snug] = [CGRect(x: 866, y: 927.5, width: 24, height: 24)]
        let remembered = MenuBarStatusItemFit.neighbors(itemsByOwner: openItems, content: iconContent, screens: notched,
                                                        overflowButton: nil, remembered: kept.kept)
        expectEqual([remembered.width, MenuBarStatusItemFit.neighbors(itemsByOwner: openItems, content: iconContent, screens: notched,
                                                                     overflowButton: nil, remembered: nil).width],
                    [140, 0], "状态栏放不下: 没有那颗按钮时只数上次记下的那几家,没记过不扣")
        expectEqual(remembered.kept == nil, true, "状态栏放不下: 没有那颗按钮时不改记下的那几家")
        expectEqual(MenuBarStatusItemFit.fittingLength(content: iconContent, screens: notched, menusMaxX: nil,
                                                       reservesOverflowButton: true, neighbors: remembered.width), 172,
                    "状态栏放回来: 只留图标时按记下的那几家估,1193 - 864.5 - 16 - 140 = 172")
        expectEqual(MenuBarStatusItemFit.neighbors(itemsByOwner: squeezedItems, content: hiddenWide, screens: notched,
                                                   overflowButton: CGRect(x: 1250, y: 925, width: 17.5, height: 30), remembered: [lemon]).width,
                    60, "状态栏放不下: 整颗在自己右边的按钮不算,按没有按钮数")
        expectEqual(MenuBarStatusItemFit.neighbors(itemsByOwner: squeezedItems, content: CGRect(x: 0, y: -33, width: 290, height: 33),
                                                   screens: notched, overflowButton: overflow, remembered: nil).width,
                    0, "状态栏放不下: 不在菜单栏上的位置不数")
        // 体验审查那组读数:估长 304、左边还有 234 让不出,剩 70 放不下最窄的歌词格,只留图标;只留图标后估长 312 - 234 也不放宽。
        let crowded = MenuBarStatusItemFit.fittingLength(content: last, screens: notched, menusMaxX: nil,
                                                         reservesOverflowButton: true, neighbors: 234)
        expectEqual(crowded, 70, "状态栏放不下: 估长 304 扣掉别家 234")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 289.5, fittingLength: crowded, narrowedBefore: false, halvedBefore: false, minimumLength: 111),
                    .iconOnly, "状态栏放不下: 扣掉别家放不下最窄的歌词格就只留图标")
        expectEqual(MenuBarStatusItemFit.widening(room: MenuBarStatusItemFit.fittingLength(content: iconContent, screens: notched, menusMaxX: nil,
                                                                                          reservesOverflowButton: true, neighbors: 234),
                                                  cap: nil, iconOnly: true, fullLength: 305.5, minimumLength: 111), nil,
                    "状态栏放回来: 只留图标后估长扣掉别家仍放不下,不再试")
        // 地方回来了放宽(06 章决策 117):整格 283.6 是「最大宽度」260 加歌词旁图标和余量,最窄 111。
        expectEqual(MenuBarStatusItemFit.widening(room: 311, cap: nil, iconOnly: true, fullLength: 283.6, minimumLength: 111), .uncap,
                    "状态栏放回来: 只留图标时放得下整格就撤掉上限")
        expectEqual(MenuBarStatusItemFit.widening(room: 260, cap: nil, iconOnly: true, fullLength: 283.6, minimumLength: 111), .cap(260),
                    "状态栏放回来: 只留图标时放得下最窄的歌词格就放宽到估出来的长度")
        expectEqual(MenuBarStatusItemFit.widening(room: 100, cap: nil, iconOnly: true, fullLength: 283.6, minimumLength: 111), nil,
                    "状态栏放回来: 放不下最窄的歌词格就还只留图标")
        expectEqual(MenuBarStatusItemFit.widening(room: 270, cap: 260, iconOnly: false, fullLength: 283.6, minimumLength: 111), nil,
                    "状态栏放回来: 比现在的上限多不出 16 不重建")
        expectEqual(MenuBarStatusItemFit.widening(room: 280, cap: 260, iconOnly: false, fullLength: 300, minimumLength: 111), .cap(280),
                    "状态栏放回来: 收窄过时多出 16 以上就放宽")
        expectEqual(MenuBarStatusItemFit.widening(room: 290, cap: 282, iconOnly: false, fullLength: 283.6, minimumLength: 111), .uncap,
                    "状态栏放回来: 收窄过时放得下整格就撤掉上限")
        expectEqual([MenuBarStatusItemFit.widening(room: 900, cap: nil, iconOnly: false, fullLength: 283.6, minimumLength: 111),
                     MenuBarStatusItemFit.widening(room: nil, cap: nil, iconOnly: true, fullLength: 283.6, minimumLength: 111)],
                    [nil, nil], "状态栏放回来: 没收窄过、估不出都不动")
        // 放不下过的记录(06 章决策 136)。本机 12-25 上午:别家宽度在 0、38、109、140 之间跳是自己变宽变窄引起的,不算让出了地方。
        func at(_ secs: Double) -> Date { Date(timeIntervalSinceReferenceDate: secs) }
        func held(_ failure: MenuBarStatusItemFit.WidenFailure, _ attempt: CGFloat, liveActivities: CGFloat, rightEdge: CGFloat = 1154, at date: Date) -> Bool {
            failure.wait(attempt: attempt, liveActivities: liveActivities, rightEdge: rightEdge, at: date) > 0
        }
        let once = MenuBarStatusItemFit.WidenFailure(length: 312, liveActivities: 65, owners: [menuBarAgent, lemon], rightEdge: 1154, at: at(0))
        expectEqual([held(once, 312, liveActivities: 65, at: at(59)), held(once, 900, liveActivities: 65, at: at(59)),
                     held(once, 297, liveActivities: 65, at: at(59)), held(once, 296, liveActivities: 65, at: at(59)),
                     held(once, 312, liveActivities: 65, at: at(60))],
                    [true, true, true, false, false], "状态栏放回来: 放不下过,一分钟里不比它短 16 的都不试,满一分钟放行一次")
        let twice = once.adding(MenuBarStatusItemFit.WidenFailure(length: 265, liveActivities: 65, owners: [snug], rightEdge: 1150, at: at(70)))
        expectEqual([twice.length == 265, twice.failures == 2, twice.owners == [menuBarAgent, lemon, snug] && twice.rightEdge == 1150,
                     held(twice, 265, liveActivities: 65, at: at(3_669)), !held(twice, 249, liveActivities: 65, at: at(71))],
                    [true, true, true, true, true], "状态栏放回来: 又失败就取短的那次、次数累加,之后不再过一分钟就试")
        let later = once.adding(MenuBarStatusItemFit.WidenFailure(length: 330, liveActivities: 0, owners: [snug], rightEdge: 1154, at: at(3600)))
        expectEqual([later.length == 330, later.failures == 1, later.owners == [snug]], [true, true, true],
                    "状态栏放回来: 隔满一小时才又失败的从头记")
        // 左边少了图标认不出来(跟自己变宽变窄引起的跳动分不开),隔满一小时放行一次;那次又没放下,再等一小时,中间不补试。
        let hourly = twice.adding(MenuBarStatusItemFit.WidenFailure(length: 265, liveActivities: 65, owners: [snug], rightEdge: 1150, at: at(3_674)))
        expectEqual([held(twice, 265, liveActivities: 65, at: at(3_670)), hourly.failures == 2, held(hourly, 265, liveActivities: 65, at: at(3_800)),
                     held(hourly, 265, liveActivities: 65, at: at(7_273)), held(hourly, 265, liveActivities: 65, at: at(7_274))],
                    [false, true, true, true, false], "状态栏放回来: 失败两次之后隔满一小时放行一次,又没放下就再等一小时")
        // 右边关掉几个图标,自己那一格右移(菜单栏组审查的场景:1154 → 1270)。固有的 8pt 偏差不算;在两个位置之间来回跳时照样加倍等。
        expectEqual([held(twice, 265, liveActivities: 65, rightEdge: 1165.9, at: at(400)), held(twice, 265, liveActivities: 65, rightEdge: 1270, at: at(189)),
                     held(twice, 265, liveActivities: 65, rightEdge: 1270, at: at(190)), held(twice, 265, liveActivities: 65, rightEdge: 900, at: at(400))],
                    [true, true, false, true], "状态栏放回来: 右缘右移 16 以上算让出地方,第二次失败后隔 2 分钟")
        expectEqual([once.wait(attempt: 312, liveActivities: 65, rightEdge: 1154, at: at(20)), twice.wait(attempt: 265, liveActivities: 0, rightEdge: 1150, at: at(130)),
                     twice.wait(attempt: 265, liveActivities: 65, rightEdge: 1150, at: at(130)), twice.wait(attempt: 200, liveActivities: 65, rightEdge: 1150, at: at(71))],
                    [40, 60, 3540, 0], "状态栏放回来: 还要等多久是准的,到点补一次判定靠它")
        expectEqual([twice.isStale { $0 == lemon }, twice.isStale { $0 == siri }, twice.isStale { _ in false }], [true, false, false],
                    "状态栏放回来: 当时在场的哪家退出了,记录当场作废;不在场的不算")
        expectEqual([held(twice, 265, liveActivities: 50, at: at(3_000)), held(twice, 265, liveActivities: 49, at: at(3_000)),
                     held(twice, 265, liveActivities: 127, at: at(3_000)), held(twice, 265, liveActivities: 0, at: at(189)),
                     held(twice, 265, liveActivities: 0, at: at(190))], [true, false, true, true, false],
                    "状态栏放回来: 胶囊让出 16 以上才放行,第二次失败后至少隔 2 分钟")
        expectEqual([1, 2, 3, 5, 6, 99].map { MenuBarStatusItemFit.roomBackoff(failures: $0) }, [60, 120, 240, 960, 1800, 1800],
                    "状态栏放回来: 胶囊来去时隔多久放宽,1 分钟起加倍、半小时封顶")
        // 补判排在一小时后、这期间又有胶囊在场:取 min(一小时, roomBackoff),胶囊走了不用等满一小时才放宽。
        expectEqual([MenuBarStatusItemFit.retryWait(base: 3540, liveActivities: 0, failures: 2),
                     MenuBarStatusItemFit.retryWait(base: 3540, liveActivities: 65, failures: 2),
                     MenuBarStatusItemFit.retryWait(base: 3540, liveActivities: 65, failures: 4),
                     MenuBarStatusItemFit.retryWait(base: 40, liveActivities: 65, failures: 2)],
                    [3540, 120, 480, 40], "状态栏放回来: 胶囊在场时补判不排一小时后,取 min(wait, roomBackoff)")
        let statusWiden = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar/MenuBarStatusItem.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(statusWiden, "MenuBarStatusItemFit.retryWait(base: wait, liveActivities: lastLiveActivityWidth, failures: failure.failures)")
                    && sourceHas(statusWiden, "base: wait, liveActivities: lastLiveActivityWidth, failures: block.failure.failures)"), true,
                    "状态栏放回来(接线): 两处补判都走 retryWait 封顶")
        func waits(_ pills: CGFloat, room: CGFloat?, cap: CGFloat? = nil, iconOnly: Bool = true) -> Bool {
            MenuBarStatusItemFit.waitsForLiveActivities(pills, room: room, cap: cap, iconOnly: iconOnly, fullLength: 274, minimumLength: 105)
        }
        expectEqual([waits(65, room: 58), waits(65, room: 39), waits(65, room: 105), waits(0, room: 58), waits(65, room: nil),
                     waits(65, room: 162, cap: 162, iconOnly: false), waits(15, room: 162, cap: 162, iconOnly: false)],
                    [true, false, false, false, false, true, false],
                    "状态栏放回来: 只有胶囊走了就放得宽时才隔一会儿再看;现在就放得下、没有胶囊、走了也不够的都不看")
        // 放宽了几次、每次在第几秒:`rooms` 是一串(时刻, 估长, 胶囊宽度),`fits` 说排这么长放不放得下。
        func attempts(_ rooms: [(Double, CGFloat, CGFloat)], fits: (CGFloat, CGFloat) -> Bool) -> [Double] {
            var failure: MenuBarStatusItemFit.WidenFailure?
            var tries: [Double] = []
            for (secs, room, pills) in rooms where failure.map({ held($0, room, liveActivities: pills, at: at(secs)) }) != true {
                tries.append(secs)
                guard !fits(room, pills) else { continue }
                let next = MenuBarStatusItemFit.WidenFailure(length: room, liveActivities: pills, owners: [menuBarAgent], rightEdge: 1154, at: at(secs + 3.5))
                failure = failure?.adding(next) ?? next
            }
            return tries
        }
        // 上午 10:39:51～10:41:06 那一串估长(156、265、265,之后别家读数继续跳):改前每跳一次就试一次。
        expectEqual(attempts([(0, 156, 65), (5, 265, 65), (20, 189, 65), (75, 265, 65), (80, 227, 65), (200, 193, 65), (900, 265, 65), (4_000, 156, 65)],
                             fits: { _, _ in false }), [0, 75, 4_000],
                    "状态栏放回来(12-25 上午的日志): 估长跟着自己的宽窄跳,头一小时只试两次,之后每小时最多一次")
        // 四小时里第二颗胶囊每分钟来一次、走一次:只剩一颗时估长 200,放宽了下一颗一来就藏掉。
        do {
            var failure = MenuBarStatusItemFit.WidenFailure(length: 200, liveActivities: 127, owners: [menuBarAgent], rightEdge: 1154, at: at(0))
            var hidden = 0
            for minute in 0..<240 where !held(failure, 200, liveActivities: 65, at: at(Double(minute) * 60 + 30)) {
                hidden += 1
                failure = failure.adding(MenuBarStatusItemFit.WidenFailure(length: 200, liveActivities: 127, owners: [menuBarAgent], rightEdge: 1154,
                                                                           at: at(Double(minute + 1) * 60)))
            }
            expectEqual(hidden, 11, "状态栏放回来: 胶囊来来去去时放宽的间隔加倍,四小时只藏掉 11 次,不是 240 次")
            // 右边一项每分钟来一次、走一次(右缘 1154 ↔ 1190):跟胶囊同一套间隔。
            failure = MenuBarStatusItemFit.WidenFailure(length: 200, liveActivities: 65, owners: [menuBarAgent], rightEdge: 1154, at: at(0))
            hidden = 0
            for minute in 0..<240 where !held(failure, 200, liveActivities: 65, rightEdge: 1190, at: at(Double(minute) * 60 + 30)) {
                hidden += 1
                failure = failure.adding(MenuBarStatusItemFit.WidenFailure(length: 200, liveActivities: 65, owners: [menuBarAgent], rightEdge: 1154,
                                                                           at: at(Double(minute + 1) * 60)))
            }
            expectEqual(hidden, 11, "状态栏放回来: 右边一项来来去去时间隔同样加倍")
        }
        // 实时活动胶囊(06 章决策 136):排在那颗按钮左边、系统不收,估长总要扣。本机 12-25 逐档量:49pt 一颗加无线图标时 160 摆得下
        // (胶囊 851～900,最左到 849);49 + 46 两颗时 138、59 + 46 两颗时 128 刚好顶到 849。
        func pill(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 927.5, width: width, height: 24) }
        func pillRoom(_ pills: [CGRect], rightEdge: CGFloat = 1146, others: CGFloat = 0) -> CGFloat? {
            let content = CGRect(x: rightEdge - 100, y: 923, width: 100, height: 33)
            return MenuBarStatusItemFit.fittingLength(
                content: content, screens: notched, menusMaxX: nil, reservesOverflowButton: true,
                neighbors: others + MenuBarStatusItemFit.liveActivityWidth(pills, content: content, screens: notched))
        }
        expectEqual([pillRoom([]), pillRoom([pill(851, 49)]), pillRoom([pill(851, 49)], others: 38), pillRoom([pill(849, 49), pill(914, 46)]),
                     pillRoom([pill(849, 59), pill(924, 46)])], [265, 200, 162, 138, 128],
                    "状态栏放不下: 估长扣掉胶囊,跟本机量出来的最长一致;没有胶囊时不变窄")
        expectEqual(MenuBarStatusItemFit.fallback(hiddenLength: 265.45, fittingLength: pillRoom([pill(989, 49)], rightEdge: 1138),
                                                  narrowedBefore: false, halvedBefore: false, minimumLength: 105), .narrow(192),
                    "状态栏放不下(12-25 11:31 的日志): 265 藏掉后一步收到 192,不再先试 257、再减半到 128")
        expectEqual([MenuBarStatusItemFit.liveActivityWidth([pill(500, 49), pill(1160, 49)], content: CGRect(x: 1000, y: 923, width: 146, height: 33), screens: notched),
                     MenuBarStatusItemFit.liveActivityWidth([pill(900, 49)], content: CGRect(x: 0, y: -33, width: 146, height: 33), screens: notched),
                     MenuBarStatusItemFit.liveActivityWidth([CGRect(x: 900, y: 2370, width: 49, height: 24)], content: CGRect(x: 1000, y: 923, width: 146, height: 33), screens: stacked)],
                    [0, 0, 0], "状态栏放不下: 刘海左边的、自己右边的、别的屏上的胶囊不扣,自己不在菜单栏上也不扣")
        // 收窄之后又多了一颗胶囊:照估长再收一次,不减半;估长没短出 16 才减半。
        expectEqual([MenuBarStatusItemFit.fallback(hiddenLength: 200, fittingLength: 138, narrowedBefore: true, halvedBefore: false, minimumLength: 105),
                     MenuBarStatusItemFit.fallback(hiddenLength: 192, fittingLength: 192, narrowedBefore: true, halvedBefore: false, minimumLength: 105),
                     MenuBarStatusItemFit.fallback(hiddenLength: 200, fittingLength: 185, narrowedBefore: true, halvedBefore: false, minimumLength: 90),
                     MenuBarStatusItemFit.fallback(hiddenLength: 200, fittingLength: 90, narrowedBefore: true, halvedBefore: false, minimumLength: 105)],
                    [.narrow(138), .narrow(105), .narrow(100), .narrow(105)], "状态栏放不下: 收窄之后地方又少了照估长收,估长不可信才减半")
        expectEqual([MenuBarStatusItemFit.widening(room: pillRoom([]), cap: 138, iconOnly: false, fullLength: 265, minimumLength: 105),
                     MenuBarStatusItemFit.widening(room: pillRoom([pill(851, 49)]), cap: 138, iconOnly: false, fullLength: 265, minimumLength: 105),
                     MenuBarStatusItemFit.widening(room: pillRoom([pill(851, 49)]), cap: 192, iconOnly: false, fullLength: 265, minimumLength: 105)],
                    [.uncap, .cap(200), nil], "状态栏放回来: 胶囊没了、少了一颗就放宽,放得下整格时撤掉上限")
        expectEqual([MenuBarStatusItemFit.attemptLength(.uncap, fullLength: 289.5), MenuBarStatusItemFit.attemptLength(.cap(312), fullLength: 360)],
                    [289.5, 312], "状态栏放回来: 撤掉上限排整格,放宽到估长就排估长")
        expectEqual([MenuBarStatusItemFit.slotLength(200, debugMinimum: 0, cap: nil), MenuBarStatusItemFit.slotLength(200, debugMinimum: 900, cap: nil),
                     MenuBarStatusItemFit.slotLength(200, debugMinimum: 900, cap: 352), MenuBarStatusItemFit.slotLength(400, debugMinimum: 0, cap: 352)],
                    [200, 900, 352, 352], "状态栏放不下: 调试撑宽之后再夹进收窄后的上限")
        expectEqual([MenuBarStatusItemFit.lyricsWidth(maxWidth: 260, cap: nil, reserved: 31), MenuBarStatusItemFit.lyricsWidth(maxWidth: 260, cap: 200, reserved: 31),
                     MenuBarStatusItemFit.lyricsWidth(maxWidth: 260, cap: 100, reserved: 31)],
                    [260, 169, 80], "状态栏放不下: 收窄后「最大宽度」夹到那一格里,不窄于最窄的歌词格")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let item = source("lyrimuse/MenuBar/MenuBarStatusItem.swift")
        expectEqual(MenuBarStatusItemFit.minimumLyricsWidth == 80
                    && sourceHas(source("lyrimuse/Settings/AppSettings.swift"), "static let menuBarLyricsWidthRange: ClosedRange<Double> = 80...600"),
                    true, "状态栏放不下: 最窄的歌词格跟「最大宽度」滑杆的下限相同")
        // 每次重建都盯新窗口;窗口每挪一次重新计时,停稳 1.5 秒才判;判成藏掉要隔一个稳定窗再判一次、frame 没变才退。
        expectEqual(sourceHas(sourceBody("private func rebuildStatusItem(length: CGFloat)", in: item), "watchPlacement(of: item)\n// 上一代及更早的键"),
                    true, "状态栏放不下(契约): 重建之后盯住新窗口")
        let watch = sourceBody("private func watchPlacement(of item: NSStatusItem)", in: item)
        expectEqual(sourceHas(watch, "let names = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification]")
                    && sourceHas(watch, "MainActor.assumeIsolated { self?.schedulePlacementCheck() }")
                    && sourceHas(watch, "hiddenCandidate = nil") && sourceHas(watch, "}\n}\nschedulePlacementCheck()\n}"), true,
                    "状态栏放不下(契约): 窗口挪动、改尺寸、换屏都重新计时,盯上就排一次")
        let schedule = sourceBody("private func schedulePlacementCheck()", in: item)
        expectEqual(sourceHas(schedule, "placementCheck?.cancel()")
                    && sourceHas(schedule, "DispatchQueue.main.asyncAfter(deadline: .now() + Self.placementSettleSecs, execute: work)")
                    && sourceHas(item, "private static let placementSettleSecs: TimeInterval = 1.5"), true,
                    "状态栏放不下(契约): 防抖,窗口停稳 1.5 秒才判")
        expectEqual(sourceHas(schedule, "self?.readMenuBarAgent { [weak self] in\nguard let self, self.placementGeneration == generation else { return }\nself.checkPlacement()")
                    && !sourceHas(schedule, "readMenuBarAgent()\nplacementCheck?.cancel()"), true,
                    "状态栏放不下(契约): 停稳之后才读那颗按钮,读完再判,读的期间又排了一次就不判旧的")
        let check = sourceBody("private func checkPlacement()", in: item)
        expectEqual(sourceHas(check, "case .offScreen, .underNotch, .overflowed:") && sourceHas(check, "guard hiddenCandidate == frame else {\nhiddenCandidate = frame")
                    && sourceHas(check, "if lyricsWanted, !MenuBarOccupancy.shared.hasReadings(since: neighborScanMark), neighborWaits < Self.maxNeighborWaits {\nneighborWaits += 1\nschedulePlacementCheck()\nreturn\n}\nhiddenCandidate = nil")
                    && sourceHas(check, "hiddenCandidate = nil\nlet content = MenuBarStatusItemFit.hiddenContent(MenuBarStatusItemFit.contentRect(window: frame, length: item.length),\nlastPlaced: lastPlacedContent, screens: screens)\nif revertWiden(length: item.length, hiddenContent: content) { return }\nwithdrawHiddenSlot(length: item.length, hiddenContent: content)")
                    && sourceHas(check, "case .onMenuBar:\nhiddenCandidate = nil\nwithdrawHeld = false\nlet content = MenuBarStatusItemFit.contentRect(window: frame, length: item.length)\nlastPlacedContent = content")
                    && sourceHas(check, "lastWiden = nil\nfitHalved = false\n}\nupdateNeighborWatch()\nwidenIfRoom(content: content)")
                    && sourceHas(check, "overflowButton: overflowButtonFrame,\nexpandsLeftOfNotch: !Self.usesLegacyPositionDefaults)")
                    && sourceHas(check, "case .pending:\nhiddenCandidate = nil\nguard pendingRechecks < Self.maxPendingRechecks else { return }"), true,
                    "状态栏放不下(契约): 藏掉要连判两次同一个 frame,在菜单栏上时记下位置,高 0 不下结论")
        let withdraw = sourceBody("private func withdrawHiddenSlot(length: CGFloat, hiddenContent: CGRect)", in: item)
        expectEqual(sourceHas(withdraw, "guard displayClass == \"text\" || displayClass == \"fixed\", !fitIconOnly, !withdrawHeld else { return }")
                    && sourceHas(withdraw, "let narrowed = fitCap != nil") && sourceHas(withdraw, "narrowedBefore: narrowed,\nhalvedBefore: fitHalved,")
                    && sourceHas(withdraw, "if cap != room { fitHalved = true }")
                    && sourceHas(withdraw, "case .narrow(let cap):") && sourceHas(withdraw, "fitCap = cap")
                    && sourceHas(withdraw, "case .iconOnly:") && sourceHas(withdraw, "fitIconOnly = true")
                    && sourceHas(withdraw, "if narrowed || (room ?? .infinity) < length, let at, let screen = MenuBarStatusItemFit.screen(of: at, in: screens)?.frame {\nrecordFitFailure(length: length, rightEdge: at.maxX, screen: screen)\n}\nrefresh()\n}"), true,
                    "状态栏放不下(契约): 歌词那一格藏掉时收窄一次,再藏掉只留图标,然后重算")
        expectEqual(sourceHas(withdraw, "let at = MenuBarStatusItemFit.screen(of: hiddenContent, in: screens) != nil ? hiddenContent : lastPlacedContent"),
                    true, "状态栏放不下(契约): 还在菜单栏那一行上时按此刻的位置估,挪出屏外才用上一次的位置")
        // 只留图标时图标也判成藏掉:歌词放回去,判成在菜单栏上或重新试之前不再收(06 章决策 118)。
        expectEqual(sourceHas(withdraw, "if fitIconOnly, lyricsWanted {")
                    && sourceHas(withdraw, "withdrawHeld = true\nfitCap = nil\nfitIconOnly = false\nrefresh()\nreturn\n}\nguard displayClass"), true,
                    "状态栏放不下(契约): 只留图标时图标也藏掉就把歌词放回去,之后先不再收")
        let widen = sourceBody("private func widenIfRoom(content: CGRect)", in: item)
        expectEqual(sourceHas(widen, "guard neighborNeed != nil, fitCap != nil || fitIconOnly,\nMenuBarOccupancy.shared.hasReadings(since: neighborResumeMark) else { return }")
                    && sourceHas(widen, "let neighbors = neighborWidth(content: content, screens: screens)\nlet room = fittingLength(content: content, screens: screens, neighbors: neighbors)\nlet full = fullSlotLength")
                    && sourceHas(widen, "let length = MenuBarStatusItemFit.attemptLength(widening, fullLength: full)\nif let block = widenBlock, block.screen == screen {\nif block.failure.isStale(exited: Self.hasExited) {\nclearFitFailure()\n} else {\nlet wait = block.failure.wait(attempt: length, liveActivities: lastLiveActivityWidth, rightEdge: content.maxX, at: Date())\nguard wait <= 0 else {\nreturn scheduleWidenRetry(after: MenuBarStatusItemFit.retryWait(\nbase: wait, liveActivities: lastLiveActivityWidth, failures: block.failure.failures))\n}\n}\n}")
                    && sourceHas(widen, "lastWiden = (fitCap, fitIconOnly, length, room, neighbors, neighborOwners, content.maxX, screen)")
                    && sourceHas(widen, "fitIconOnly = false\nrefresh()\n}"), true,
                    "状态栏放回来(契约): 收窄过或只留图标时停稳在菜单栏上就按此刻的位置放宽,记下放宽前的样子")
        expectEqual(sourceHas(widen, "if widenRetry == nil, MenuBarStatusItemFit.waitsForLiveActivities(")
                    && sourceHas(widen, "liveActivityChecks += 1\nscheduleWidenRetry(after: MenuBarStatusItemFit.roomBackoff(failures: liveActivityChecks))\n}\nreturn\n}\nliveActivityChecks = 0")
                    && sourceHas(sourceBody("private func clearFitFailure()", in: item), "liveActivityChecks = 0"), true,
                    "状态栏放回来(契约): 到点时胶囊还占着就接着排下一次,间隔加倍")
        let revert = sourceBody("private func revertWiden(length: CGFloat, hiddenContent: CGRect) -> Bool", in: item)
        expectEqual(sourceHas(revert, "guard let widen = lastWiden else { return false }\nlastWiden = nil\nguard length > (widen.iconOnly ? iconSlotLength : widen.cap ?? .infinity) else { return false }")
                    && sourceHas(revert, "if hiddenOn == nil || hiddenOn == widen.screen {")
                    && sourceHas(revert, "recordFitFailure(length: min(length, widen.length), owners: widen.owners, rightEdge: widen.rightEdge, screen: widen.screen)")
                    && sourceHas(revert, "if hiddenOn != nil { _ = neighborWidth(content: hiddenContent, screens: screens) }")
                    && sourceHas(revert, "fitCap = widen.cap\nfitIconOnly = widen.iconOnly\nrefresh()\nreturn true"), true,
                    "状态栏放回来(契约): 放宽后又被藏掉退回放宽前,同一块屏上记下估长和那一刻按钮右边那几家")
        let failure = sourceBody("private func recordFitFailure(length: CGFloat, owners: Set<pid_t> = [], rightEdge: CGFloat, screen: CGRect)", in: item)
        expectEqual(sourceHas(failure, "liveActivities: lastLiveActivityWidth,\nowners: owners.union(neighborOwners), rightEdge: rightEdge, at: Date())")
                    && sourceHas(failure, "let failure = widenBlock.flatMap { $0.screen == screen ? $0.failure.adding(next) : nil } ?? next")
                    && sourceHas(failure, "let wait = failure.wait(attempt: length, liveActivities: lastLiveActivityWidth, rightEdge: rightEdge, at: Date())\nscheduleWidenRetry(after: MenuBarStatusItemFit.retryWait(base: wait, liveActivities: lastLiveActivityWidth, failures: failure.failures))")
                    && sourceHas(sourceBody("private func scheduleWidenRetry(after secs: TimeInterval)", in: item),
                                 "widenRetry?.cancel()\nlet work = DispatchWorkItem { [weak self] in\nself?.widenRetry = nil\nself?.schedulePlacementCheck()\n}\nwidenRetry = work\nDispatchQueue.main.asyncAfter(deadline: .now() + secs + 0.1, execute: work)"), true,
                    "状态栏放回来(契约): 同一块屏上放不下就累加,不看估长和别家宽度变没变;到了能再试的时刻补一次判定,同时只排一个")
        expectEqual(sourceHas(withdraw, "let neighbors = at.map { neighborWidth(content: $0, screens: screens) } ?? 0")
                    && sourceHas(withdraw, "let room = at.flatMap { fittingLength(content: $0, screens: screens, neighbors: neighbors) }")
                    && sourceHas(withdraw, "recordFitFailure(length: length, rightEdge: at.maxX, screen: screen)"), true,
                    "状态栏放不下(契约): 估长扣掉左边的别家,收窄后仍藏掉记一次失败")
        expectEqual(sourceHas(item, "MenuBarOccupancy.shared.onChange = { [weak self] in\nself?.scheduleRefresh()\nself?.recheckFitForNeighbors()\n}")
                    && sourceHas(sourceBody("private func recheckFitForNeighbors()", in: item), "guard neighborNeed != nil, fitCap != nil || fitIconOnly else { return }\nschedulePlacementCheck()")
                    && sourceHas(sourceBody("private func updateNeighborWatch()", in: item), "let adjusted = fitCap != nil || fitIconOnly\nlet need = MenuBarOccupancyReads.neighbors(\nlyricsWanted: lyricsWanted, adjusted: adjusted, judging: hiddenCandidate != nil,\nscreensHidden: screensHidden, isPlaying: PlaybackCoordinator.shared.isPlayingSmoothed,\nhasUnnotchedScreen: Self.fitScreens().contains { $0.notch == nil })")
                    && sourceHas(sourceBody("private func neighborWidth(content: CGRect, screens: [MenuBarStatusItemFit.Screen]) -> CGFloat", in: item),
                                 "if let kept = result.kept, let screen { keptNeighbors = (kept, screen) }")
                    && sourceHas(sourceBody("private func neighborWidth(content: CGRect, screens: [MenuBarStatusItemFit.Screen]) -> CGFloat", in: item),
                                 "items[pid] = frames.filter { !pills.contains($0) }.map(flipped)")
                    && sourceHas(source("lyrimuse/MenuBar/MenuBarCenterLyrics.swift"), "&& subrole as? String == \"AXLiveActivity\"")
                    && sourceHas(check, "neighborScanMark = MenuBarOccupancy.shared.completedScans\nneighborWaits = 0\nupdateNeighborWatch()\nMenuBarOccupancy.shared.rescanSoon()"), true,
                    "状态栏放回来(契约): 收窄过、只留图标、判藏掉时才读别家;别家读数变了重判一次,判藏掉时等藏掉之后的读数")
        expectEqual(sourceHas(sourceBody("private func refresh()", in: item), "if wantsLyrics, !lyricsWanted, fitIconOnly { schedulePlacementCheck() }\nlyricsWanted = wantsLyrics\nupdateNeighborWatch()\nguard settings.showLyricsInMenuBar, lyricsActive else {")
                    && sourceHas(sourceBody("func debugSlot(minWidth: Double?, room: Double?, reset: Bool, taller: Double? = nil, raise: Double? = nil)", in: item), "schedulePlacementCheck()")
                    && sourceHas(sourceBody("private func resetSlotFit()", in: item), "lastWiden = nil\nclearFitFailure()\nwithdrawHeld = false\nkeptNeighbors = nil\nfitHalved = false\n"), true,
                    "状态栏放回来(契约): 只留图标时歌词回来、调试值变了补一次判定;重新试时连放宽的记录一起清")
        let refresh = sourceBody("private func refresh()", in: item)
        expectEqual(sourceHas(refresh, "guard !fitIconOnly else {\npresent(class: \"icon\", length: iconSlotLength, collapseDelay: 0) {")
                    && sourceHas(refresh, "let maxWidth = MenuBarStatusItemFit.lyricsWidth(")
                    && sourceCount(refresh, "debugMinimum: debugMinSlotLength, cap: fitCap)") == 2, true,
                    "状态栏放不下(契约): 只留图标走图标槽,收窄后两种宽度模式都夹进上限")
        expectEqual(sourceHas(sourceBody("private func present(class cls: String", in: item), "item.length <= fitCap ?? .infinity,\nMenuBarSlotPolicy.skipsResize("),
                    true, "状态栏放不下(契约): 当前槽比收窄后的上限宽时,短命行也不跳过这次收窄")
        expectEqual(sourceCount(item, "self?.resetSlotFit()") == 2
                    && sourceHas(item, "self?.resetSlotFit()\n// 屏幕排列 / 分辨率变了"), true,
                    "状态栏放不下(契约): 屏幕参数、歌词位置变了才重新试")
        // 菜单栏能放多长跟宽度模式、「最大宽度」无关:切一下就清空的话,那一格先按整格排、被藏掉几秒再收回来(06 章决策 137)。
        let widthChanged = sourceBody("private func widthSettingChanged()", in: item)
        expectEqual(sourceCount(item, "self?.widthSettingChanged()") == 2
                    && sourceHas(item, "settings.$menuBarLyricsWidthMode.dropFirst().receive(on: DispatchQueue.main)\n.sink { [weak self] _ in self?.widthSettingChanged() }")
                    && sourceHas(widthChanged, "if fitCap != nil || fitIconOnly { schedulePlacementCheck() }\nreadMenuBarAgent { [weak self] in self?.scheduleRefresh() }")
                    && !widthChanged.contains("resetSlotFit"), true,
                    "切宽度模式(契约): 换宽度模式、改最大宽度留着收窄的上限,只重算、补一次判定")
        let capAhead = sourceBody("private func capAhead(of length: CGFloat) -> Bool", in: item)
        expectEqual(sourceHas(capAhead, "guard fitCap == nil, !fitIconOnly, !withdrawHeld, debugMinSlotLength == 0, lastPlacement == .onMenuBar,\nlet item = statusItem, length > item.length,")
                    && sourceHas(capAhead, "liveActivityWidth(agentLiveActivities ?? [], content: content, screens: screens)")
                    && sourceHas(capAhead, "fitCap = cap\nreturn true")
                    && sourceHas(refresh, "if capAhead(of: w) {\nslotFloor = floorBefore\nrefresh()\nreturn\n}")
                    && sourceHas(refresh, "if capAhead(of: fixedLength) {\nrefresh()\nreturn\n}\nif settings.menuBarLyricsWidthMode == .adaptive {")
                    && sourceHas(refresh, "if wantsLyrics, !lyricsWanted, fitCap == nil, !fitIconOnly { readMenuBarAgent {} }"), true,
                    "切宽度模式(契约): 两种宽度模式变宽之前都先估一次,收了上限就按收窄后的宽度重排")
        // 藏掉那一刻全量那一轮常常还没读完,胶囊跟那颗按钮一起现读。
        let agentRead = sourceBody("nonisolated private static func menuBarAgentItems(pid: pid_t) -> (button: CGRect?, liveActivities: [CGRect])?", in: item)
        expectEqual(sourceHas(agentRead, "subrole as? String == \"AXLiveActivity\"")
                    && sourceHas(agentRead, "if isLiveActivity { liveActivities.append(frame) } else { button = frame }")
                    && sourceHas(item, "lastLiveActivityWidth = MenuBarStatusItemFit.liveActivityWidth(agentLiveActivities ?? pills.map(flipped), content: content,")
                    && sourceHas(check, "if lastPlacedContent == nil,\nMenuBarStatusItemFit.isLeftOfNotch("), true,
                    "切宽度模式(契约): 胶囊跟那颗按钮一起现读,没有才用那一轮的;没记过位置时不在展开的那几秒里估")
        let stage = source("lyrimuse/UI/MenuBarEditorStage.swift")
        expectEqual(sourceHas(stage, "guard settings.menuBarLyricsPlacement == .statusItem, fit.lyricsWithdrawn else { return nil }\nreturn L10n.t(\"菜单栏右侧放不下歌词\")")
                    && sourceHas(stage, "subtitle: unavailableNote ?? withdrawnNote"), true,
                    "状态栏放不下(契约): 只留图标时设置页「歌词位置」那一行提示")
        let placementRow = sourceBody("struct MenuBarPlacementRow: View", in: stage)
        expectEqual(sourceHas(placementRow, "footer: withdrawnHint")
                    && sourceHas(placementRow, "guard withdrawnNote != nil else { return nil }")
                    && sourceHas(placementRow, "L10n.t(\"按住 ⌘ 拖动可调整菜单栏图标的顺序，或在系统设置中隐藏部分图标\")")
                    && sourceHas(placementRow, "L10n.t(\"按住 ⌘ 拖动可调整菜单栏图标的顺序\")")
                    && !sourceHas(placementRow, "openSystemSettings") && !sourceHas(placementRow, "Button(L10n.t(\"改放"), true,
                    "状态栏放不下(契约): 橙字下面接一句整理菜单栏图标的提示,只给文字不放按钮")
        // 「显示内容」四档在 470 宽的「内容」浮层里用下拉,胶囊放不下英文等语言、标题会被挤没(06 章决策 120)。
        let contentRow = sourceBody("struct MenuBarContentRow: View", in: stage)
        expectEqual(sourceHas(contentRow, "SettingsGlassMenuPicker(\nselection: $settings.menuBarLyricsContent,")
                    && sourceHas(contentRow, "compact: true")
                    && !sourceHas(contentRow, "SettingsPillSegmentedControl("), true,
                    "「内容」浮层: 显示内容四档用玻璃下拉")
        expectEqual(sourceHas(sourceBody("private struct NotchLyricsAlignmentRow: View", in: source("lyrimuse/SettingsView.swift")),
                              "help: L10n.t(\"仅作用于能完整显示的句子；「自动」按对唱声部对齐，合唱居中，无对唱信息时靠左\"),\ntrailingWrapsBelow: true"), true,
                    "灵动岛「歌词行」浮层: 对齐方式四档放不下时折到标题下面")
        // 暂停时长句回句首只给面板「正在播放」卡和设置页预览;状态栏那一格、菜单栏正中停在滚到的地方(06 章决策 108)。
        let panelSource = source("lyrimuse/MenuBar/MenuBarPanel.swift")
        let labelSource = source("lyrimuse/MenuBar/MenuBarScrollingLabel.swift")
        expectEqual(sourceHas(panelSource, "restsAtLineStart: !playback.isPlayingNow),")
                    && sourceHas(panelSource, "MarqueeText(id: playback.compactLine?.plainText ?? \"\", holdsAtStart: !playback.isPlayingNow) {")
                    && sourceCount(labelSource, "restsAtStartWhenPaused = true") == 1
                    && sourceHas(sourceBody("struct Representable: NSViewRepresentable", in: labelSource), "view.restsAtStartWhenPaused = true")
                    && !sourceHas(item, "restsAtStartWhenPaused")
                    && !sourceHas(source("lyrimuse/MenuBar/MenuBarCenterLyrics.swift"), "restsAtStartWhenPaused"), true,
                    "暂停回句首(契约): 面板和设置预览回句首,状态栏那一格和正中不回")
        let follow = sourceBody("private func applyFollowScroll() -> Bool", in: labelSource)
        expectEqual(sourceHas(follow, "} else if restsAtStartWhenPaused, !clock.playing,")
                    && sourceHas(follow, "ease.beginTime = contentLayer.convertTime(CACurrentMediaTime(), from: nil) + MarqueeMath.pausedRestDelay")
                    && sourceHas(follow, "if restsAtStartWhenPaused, karaokeClock?.playing == false, pausedRestText != nil, pausedRestText == plan?.text {\nreturn true"), true,
                    "暂停回句首(契约): 预览暂停一秒后缓回句首,同一句暂停期间不重装")
        expectEqual(sourceHas(source("lyrimuse/Settings/DebugDeepLinks.swift"), "\"statusItem\": MenuBarStatusItem.shared.statusItemDebugState,"),
                    true, "状态栏放不下(契约): debug/state 报状态栏那一格")
    }

    // ---- 菜单栏正中:落在哪块屏、哪一段(06 章「菜单栏正中」) ----
    do {
        let plain = MenuBarCenterLayout.ScreenCandidate()
        let noBar = MenuBarCenterLayout.ScreenCandidate(hasMenuBar: false)
        expectEqual(MenuBarCenterLayout.showsMenuBar(separateSpaces: true, isPrimary: false, frameMaxY: 1080, visibleFrameMaxY: 1055), true,
                    "正中选屏: 单独空间开着时副屏也有菜单栏")
        expectEqual(MenuBarCenterLayout.showsMenuBar(separateSpaces: false, isPrimary: false, frameMaxY: 1080, visibleFrameMaxY: 1055), false,
                    "正中选屏: 关了单独空间副屏没有菜单栏")
        expectEqual(MenuBarCenterLayout.showsMenuBar(separateSpaces: true, isPrimary: true, frameMaxY: 1080, visibleFrameMaxY: 1080), false,
                    "正中选屏: 菜单栏自动隐藏(visibleFrame 顶到上沿)时不算有菜单栏,歌词不悬在别的窗口上")
        expectEqual(MenuBarCenterLayout.pickScreens([plain, plain, plain], choice: .all), [0, 1, 2], "正中选屏: 全部屏幕每块各放一扇")
        expectEqual(MenuBarCenterLayout.pickScreens([noBar, plain, noBar], choice: .all), [1],
                    "正中选屏: 全部屏幕跳过没有菜单栏的")
        expectEqual(MenuBarCenterLayout.pickScreens([plain, plain], choice: .auto), [0], "正中选屏: 自动用主屏")
        expectEqual(MenuBarCenterLayout.pickScreens([noBar, plain], choice: .auto), [1], "正中选屏: 自动时主屏没有菜单栏换下一块")
        expectEqual(MenuBarCenterLayout.pickScreens([plain, plain], choice: .specific(1)), [1], "正中选屏: 指定哪块放哪块")
        expectEqual(MenuBarCenterLayout.pickScreens([plain, noBar], choice: .specific(1)), [], "正中选屏: 指定的屏没有菜单栏不挪到别的屏")
        expectEqual(MenuBarCenterLayout.pickScreens([noBar, plain], choice: .specific(nil)), [1], "正中选屏: 指定的屏没接着按自动")
        expectEqual(MenuBarCenterLayout.pickScreens([plain], choice: .specific(3)), [], "正中选屏: 下标越界不放")
        expectEqual(MenuBarCenterLayout.pickScreens([noBar], choice: .all).isEmpty && MenuBarCenterLayout.pickScreens([], choice: .auto).isEmpty, true,
                    "正中选屏: 唯一的屏没有菜单栏时不放正中")
        let center = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar/MenuBarCenterLyrics.swift").path, encoding: .utf8)) ?? ""
        expectEqual(!center.isEmpty && !center.contains("notchOverlayEnabled") && !center.contains("NotchLyricsWindowController"), true,
                    "正中选屏: 开着灵动岛也照放,不看灵动岛在哪块屏")
        let editorStage = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/MenuBarEditorStage.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(editorStage, "help: L10n.t(\"「全部屏幕」在每块屏幕的菜单栏上各显示一份")
                        && !editorStage.contains("灵动岛所在的屏幕不显示"), true,
                    "正中选屏: 「显示在」的说明不再说灵动岛所在的屏幕不显示")

        let span = MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1440, menusMaxX: 400, statusItemsMinX: 1000)
        expectEqual(span, 416...984, "正中区间: 两侧各让出 clearance")
        expectEqual(MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1440, menusMaxX: nil, statusItemsMinX: nil), 16...1424,
                    "正中区间: 两侧读不到按屏幕边缘算")
        expectEqual(MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1440, menusMaxX: 700, statusItemsMinX: 780), nil,
                    "正中区间: 中间放不下最小宽度就不放")
        expectEqual(MenuBarCenterLayout.usableSpan(screenMinX: 1440, screenMaxX: 2880, menusMaxX: 1800, statusItemsMinX: nil), 1816...2864,
                    "正中区间: 第二块屏按全局坐标")

        expectEqual(MenuBarCenterLayout.originX(width: 200, screenMidX: 720, span: 416...984), 620, "正中摆位: 放得下就以屏幕中线居中")
        expectEqual(MenuBarCenterLayout.originX(width: 200, screenMidX: 720, span: 700...1400), 700, "正中摆位: 左边菜单挤过来就往右让")
        expectEqual(MenuBarCenterLayout.originX(width: 200, screenMidX: 720, span: 16...800), 600, "正中摆位: 右边图标挤过来就往左让")
        expectEqual(MenuBarCenterLayout.originX(width: 900, screenMidX: 720, span: 416...984), 416, "正中摆位: 比区间宽时贴着区间左缘")

        // 刘海屏(1470 宽,刘海 645.5~824.5):刘海也算占掉的一段,取两侧宽的那段、紧挨着刘海。
        let notch: ClosedRange<CGFloat> = 645.5...824.5
        let right = MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1470, menusMaxX: 371, statusItemsMinX: 1200, notch: notch)
        expectEqual(right, 840.5...1184, "正中刘海: 右段更宽就放右段")
        expectEqual(right.map { MenuBarCenterLayout.originX(width: 200, screenMidX: 735, span: $0) }, 841,
                    "正中刘海: 中线落在刘海里,推出来紧挨着刘海右沿")
        let left = MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1470, menusMaxX: 200, statusItemsMinX: 900, notch: notch)
        expectEqual(left, 216...629.5, "正中刘海: 左段更宽就放左段")
        expectEqual(left.map { MenuBarCenterLayout.originX(width: 200, screenMidX: 735, span: $0) }, 429,
                    "正中刘海: 放左段时紧挨着刘海左沿")
        expectEqual(MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1470, menusMaxX: 600, statusItemsMinX: 870, notch: notch), nil,
                    "正中刘海: 刘海两侧都放不下就不放")
        expectEqual(MenuBarCenterLayout.usableSpan(screenMinX: 0, screenMaxX: 1470, menusMaxX: 700, statusItemsMinX: 1100, notch: notch),
                    840.5...1084, "正中刘海: 菜单伸过刘海时只剩右段")

        let screen0 = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screen1 = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let menus = [CGRect(x: 10, y: 0, width: 34, height: 24), CGRect(x: 43, y: 0, width: 377, height: 24)]
        expectEqual(MenuBarCenterLayout.menusMaxX(menuFrames: menus, screenFrames: [screen0, screen1], target: screen0), 420,
                    "正中左侧: 前台菜单右缘")
        expectEqual(MenuBarCenterLayout.menusMaxX(menuFrames: menus, screenFrames: [screen0, screen1], target: screen1), 1860,
                    "正中左侧: 菜单画在主屏上时按左缘偏移套到目标屏")
        expectEqual(MenuBarCenterLayout.menusMaxX(menuFrames: [], screenFrames: [screen0], target: screen0), nil, "正中左侧: 读不到菜单")

        let items = [CGRect(x: 1000, y: 0, width: 30, height: 24), CGRect(x: 1100, y: 2, width: 40, height: 22),
                     CGRect(x: 7, y: 944, width: 24, height: 24), CGRect(x: 900, y: 0, width: 0, height: 24)]
        expectEqual(MenuBarCenterLayout.statusItemsMinX(itemFrames: items, screenFrames: [screen0, screen1], target: screen0,
                                      primaryMaxY: 900, menuBarHeight: 24), 1000,
                    "正中右侧: 状态栏图标最左缘,收起藏到屏幕底部的、零宽的不算")
        expectEqual(MenuBarCenterLayout.statusItemsMinX(itemFrames: items, screenFrames: [screen0, screen1], target: screen1,
                                      primaryMaxY: 900, menuBarHeight: 24), 2920,
                    "正中右侧: 目标屏上没读到时按别的屏的右缘偏移换算")
        expectEqual(MenuBarCenterLayout.statusItemsMinX(itemFrames: [], screenFrames: [screen0], target: screen0,
                                      primaryMaxY: 900, menuBarHeight: 24), nil, "正中右侧: 读不到图标")
    }

    // ---- 菜单栏两侧占用:什么时候读 ----
    do {
        func neighbors(lyrics: Bool = true, adjusted: Bool = true, judging: Bool = false, hidden: Bool = false,
                       playing: Bool = true, unnotched: Bool = false) -> MenuBarOccupancyReads.Need? {
            MenuBarOccupancyReads.neighbors(lyricsWanted: lyrics, adjusted: adjusted, judging: judging, screensHidden: hidden,
                            isPlaying: playing, hasUnnotchedScreen: unnotched)
        }
        let events = MenuBarOccupancyReads.Need(frontMenus: false, polls: false), eventsAndMenus = MenuBarOccupancyReads.Need(frontMenus: true, polls: false)
        // 暂停时「暂停时保留歌词」开着 lyrics 仍为真、关着为假,两种都不读。
        expectEqual([neighbors(), neighbors(playing: false), neighbors(lyrics: false, playing: false),
                     neighbors(hidden: true), neighbors(hidden: true, playing: false)],
                    [events, nil, nil, nil, nil], "占用读取(图标旁): 放歌时只在有变化时读,暂停、锁屏熄屏时不读")
        expectEqual([neighbors(adjusted: false), neighbors(lyrics: false), neighbors(adjusted: false, judging: true),
                     neighbors(judging: true, playing: false), neighbors(judging: true, hidden: true)],
                    [nil, nil, events, events, nil],
                    "占用读取(图标旁): 没收窄过、没词不读;正判着藏没藏时暂停也读,屏幕看不见不读")
        expectEqual([neighbors(unnotched: true), neighbors(judging: true, playing: false, unnotched: true)], [eventsAndMenus, eventsAndMenus],
                    "占用读取(图标旁): 有没刘海的屏才要前台菜单")
        func center(_ wanted: Bool, hidden: Bool = false, playing: Bool = true) -> MenuBarOccupancyReads.Need? {
            MenuBarOccupancyReads.center(wanted: wanted, screensHidden: hidden, isPlaying: playing)
        }
        expectEqual([center(true), center(true, playing: false), center(true, hidden: true), center(true, hidden: true, playing: false), center(false)],
                    [MenuBarOccupancyReads.Need(frontMenus: true, polls: true), eventsAndMenus, nil, nil, nil],
                    "占用读取(正中): 放歌时定时复查,暂停时只在有变化时读,锁屏熄屏、没东西要摆时不读")
        expectEqual([MenuBarOccupancyReads.combined([MenuBarOccupancyReads.Need]()), MenuBarOccupancyReads.combined([events]), MenuBarOccupancyReads.combined([eventsAndMenus, MenuBarOccupancyReads.Need(frontMenus: false, polls: true)])],
                    [nil, events, MenuBarOccupancyReads.Need(frontMenus: true, polls: true)], "占用读取: 几方要的合起来,一方都不要就停")
        let polling = MenuBarOccupancyReads.Need(frontMenus: true, polls: true)
        expectEqual([MenuBarOccupancyReads.needsCatchUp(clientJoined: true, from: polling, to: polling), MenuBarOccupancyReads.needsCatchUp(clientJoined: false, from: eventsAndMenus, to: polling),
                     MenuBarOccupancyReads.needsCatchUp(clientJoined: false, from: events, to: eventsAndMenus), MenuBarOccupancyReads.needsCatchUp(clientJoined: false, from: polling, to: eventsAndMenus),
                     MenuBarOccupancyReads.needsCatchUp(clientJoined: false, from: polling, to: events)],
                    [true, true, true, false, false], "占用读取: 多了一方、恢复定时复查、开始要前台菜单时补一轮,少要了不补")
        expectEqual([MenuBarOccupancyReads.fullRoundDue(firstDone: false, inFlight: false, sinceLastFull: 0), MenuBarOccupancyReads.fullRoundDue(firstDone: false, inFlight: true, sinceLastFull: .infinity),
                     MenuBarOccupancyReads.fullRoundDue(firstDone: true, inFlight: false, sinceLastFull: 299), MenuBarOccupancyReads.fullRoundDue(firstDone: true, inFlight: false, sinceLastFull: 300)],
                    [true, false, false, true], "占用读取: 首轮没读成、离上次全量满 5 分钟按全量读,已经有一轮全量在跑不重复")

        var one = MenuBarOccupancyReads.Schedule()
        let launch = one.note(.launched(7), need: events, now: 100)
        expectEqual([launch.due == [.launchEarly: 102, .launchLate: 106], launch.menusNow], [true, false], "占用读取(排期): App 打开后隔 2、6 秒各读一轮")
        _ = one.note(.launched(8), need: events, now: 100.5)
        expectEqual([one.take(.launchEarly), one.take(.launchEarly), one.take(.launchLate), one.take(.settled)],
                    [MenuBarOccupancyReads.Round(statusItems: true, pids: [7, 8]), nil, MenuBarOccupancyReads.Round(statusItems: true, pids: [7, 8]), nil],
                    "占用读取(排期): 连着打开两个 App 并成同一轮,取走就没了")
        var burst = MenuBarOccupancyReads.Schedule()
        let quits = [0.0, 0.5, 1, 1.5, 2, 2.5, 3].map { burst.note(.quit, need: events, now: $0).due[.settled] ?? -1 }
        expectEqual(zip(quits, [0.6, 1.1, 1.6, 2.1, 2.6, 2.6, 2.6]).allSatisfy { abs($0 - $1) < 1e-9 }, true,
                    "占用读取(排期): 连发的通知往后推成一轮,最多比头一次晚 2 秒")
        expectEqual([burst.take(.settled), burst.take(.settled)], [MenuBarOccupancyReads.Round(statusItems: true), nil], "占用读取(排期): App 退出后读一轮状态栏图标")
        var switches = MenuBarOccupancyReads.Schedule()
        let ignored = switches.note(.activated, need: events, now: 0)
        expectEqual([ignored.due.isEmpty, ignored.menusNow, switches.take(.settled) == nil], [true, false, true], "占用读取(排期): 不要前台菜单时切前台什么都不读")
        let first = switches.note(.activated, need: eventsAndMenus, now: 0), second = switches.note(.activated, need: eventsAndMenus, now: 0.25)
        expectEqual([first.menusNow, second.menusNow, second.due == [.settled: 0.85]], [true, false, true], "占用读取(排期): 切前台当场读一次菜单、停稳再读,连着切时中间几次不读")
        expectEqual(switches.take(.settled), MenuBarOccupancyReads.Round(statusItems: true, frontMenus: true), "占用读取(排期): 没有定时复查时切前台连状态栏图标一起读")
        _ = switches.note(.quit, need: polling, now: 5)
        expectEqual(switches.note(.activated, need: polling, now: 5.125).menusNow, true, "占用读取(排期): 排着的那一轮不读菜单时,切前台照样当场读")
        _ = switches.take(.settled)
        _ = switches.note(.activated, need: polling, now: 9)
        expectEqual(switches.take(.settled), MenuBarOccupancyReads.Round(frontMenus: true), "占用读取(排期): 有定时复查时切前台只读菜单")
        _ = switches.note(.barChanged, need: eventsAndMenus, now: 12)
        expectEqual(switches.take(.settled), MenuBarOccupancyReads.Round(statusItems: true, frontMenus: true), "占用读取(排期): 屏幕变了两样都读")
        _ = switches.note(.launched(9), need: events, now: 20)
        switches.clear()
        expectEqual([switches.take(.launchEarly), switches.take(.launchLate)], [nil, nil], "占用读取(排期): 停下时排着的全撤")

        // 前台菜单读回来全是零宽(还没排版)不当成「左边没有菜单」(06 章决策 142)。
        let zero = Array(repeating: CGRect.zero, count: 6), laidOut = [CGRect(x: 0, y: 0, width: 34, height: 33), CGRect(x: 34, y: 0, width: 80, height: 33)]
        expectEqual([zero, laidOut, [.zero, laidOut[1]], []].map(MenuBarOccupancyReads.menusNotLaidOut), [true, false, false, false],
                    "前台菜单: 有项、没有一项有宽度才算没排版,真没有菜单照旧算空")
        var unlaid = MenuBarOccupancyReads.MenuRetries()
        var seen: [MenuBarOccupancyReads.MenuRetries.Outcome] = []
        for _ in 0..<5 {
            seen.append(unlaid.note(zero, of: 7, screensHidden: false))
            _ = unlaid.due(for: 7, screensHidden: false)
        }
        expectEqual(seen, [.keep(retryAfter: 0.3), .keep(retryAfter: 1), .keep(retryAfter: 3), .keep(retryAfter: nil), .keep(retryAfter: nil)],
                    "前台菜单: 全零沿用上一次的读数,隔 0.3、1、3 秒重读,用完就停")
        expectEqual([unlaid.note(zero, of: 8, screensHidden: false), unlaid.note(laidOut, of: 8, screensHidden: false), unlaid.note(zero, of: 8, screensHidden: false)],
                    [.keep(retryAfter: 0.3), .adopt, .keep(retryAfter: 0.3)], "前台菜单: 换了一家、读成过一次都重新数")
        var waiting = MenuBarOccupancyReads.MenuRetries()
        _ = waiting.note(zero, of: 7, screensHidden: false)
        expectEqual([waiting.note(zero, of: 7, screensHidden: false), waiting.note([], of: 7, screensHidden: false)], [.keep(retryAfter: nil), .adopt],
                    "前台菜单: 已经排着一次重读时不叠;空表照旧采用")
        expectEqual(waiting.due(for: 7, screensHidden: false), false, "前台菜单: 读成了,排着的重读作废")
        _ = waiting.note(zero, of: 7, screensHidden: false)
        expectEqual([waiting.due(for: 9, screensHidden: false), waiting.due(for: 7, screensHidden: true), waiting.due(for: 7, screensHidden: false)],
                    [false, false, false], "前台菜单: 到点时换了一家、屏幕看不见都不读,作废后不再补")
        expectEqual([waiting.note(zero, of: 5, screensHidden: true), waiting.note(zero, of: 5, screensHidden: false)], [.keep(retryAfter: nil), .keep(retryAfter: 0.3)],
                    "前台菜单: 锁屏、熄屏时不排重读,也不占次数")
        waiting.clear()
        expectEqual([waiting.due(for: 5, screensHidden: false), waiting.used == 0], [false, true], "前台菜单: 停下、切前台时排着的作废,次数清零")

        let menuBar = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        func src(_ name: String) -> String {
            (try? String(contentsOfFile: menuBar.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let occupancy = src("MenuBarCenterLyrics.swift"), item = src("MenuBarStatusItem.swift")
        expectEqual(sourceHas(sourceBody("private func updateTimer()", in: occupancy), "guard need?.polls == true else {\ntimer?.invalidate()\ntimer = nil\nreturn\n}")
                    && sourceCount(occupancy, "Timer(timeInterval: Self.pollSeconds") == 1, true, "占用读取(契约): 没有一方要定时复查就没有计时器")
        expectEqual(sourceHas(sourceBody("private func start()", in: occupancy), "announcesNextRound = true\nif dropReadingsIfUntrusted() { return }\nreadFrontMenus()\n// 停着的时候开了、退了哪些 App 不知道,重新开始时全量读一轮。\nscanAll()"), true,
                    "占用读取(契约): 恢复播放、解锁重新开始读时补一轮全量,读完没变也通知")
        let stop = sourceBody("private func stop()", in: occupancy)
        expectEqual(sourceHas(stop, "updateTimer()") && sourceHas(stop, "removeObserver($0)") && sourceHas(stop, "pendingRounds.values.forEach { $0.cancel() }")
                    && sourceHas(stop, "schedule.clear()"), true, "占用读取(契约): 停下时计时、监听、排着的几轮全撤")
        expectEqual(sourceHas(sourceBody("private func readFrontMenus(retryOf: pid_t? = nil)", in: occupancy), "guard need?.frontMenus == true, Self.mayReadEveryApp"), true,
                    "占用读取(契约): 没有一方要前台菜单时不读")
        expectEqual(sourceHas(sourceBody("private func appQuit(_ pid: pid_t) {", in: occupancy), "note(.quit)")
                    && sourceCount(occupancy, "self?.appQuit(pid)") == 1 && sourceHas(occupancy, "self?.note(.launched(pid))")
                    && sourceHas(occupancy, "let announces = self.announcesNextRound && self.firstScanDone"), true,
                    "占用读取(契约): App 打开、退出都触发一轮")
        expectEqual(sourceHas(item, "coordinator.$isPlayingSmoothed.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)\n.sink { [weak self] _ in\nself?.updateCenterWatch()\nself?.updateNeighborWatch()\n}"), true,
                    "占用读取(契约): 暂停、恢复播放当场改两方读不读,不等 refresh")
        let hiddenChanged = sourceBody("private func screensHiddenChanged(_ hidden: Bool)", in: item)
        expectEqual(sourceHas(item, "self?.screensHiddenChanged(hidden)")
                    && sourceHas(hiddenChanged, "hiddenCandidate = nil\nif placementCheck != nil { schedulePlacementCheck() }\n}\nupdateCenterWatch()\nupdateNeighborWatch()\nif !hidden, placementCheckDeferred { schedulePlacementCheck() }")
                    && sourceHas(sourceBody("private func schedulePlacementCheck()", in: item), "placementCheckDeferred = screensHidden\nguard !screensHidden else { return }"), true,
                    "占用读取(契约): 锁屏熄屏时两方都停、判定往后放,看得见之后补上")
        expectEqual(sourceHas(sourceBody("private func updateNeighborWatch()", in: item), "if resumed { neighborResumeMark = MenuBarOccupancy.shared.completedScans }\nMenuBarOccupancy.shared.setNeed(need, client: Self.neighborClient)\nif resumed, adjusted { schedulePlacementCheck() }"), true,
                    "占用读取(契约): 重新开始读时补一次判定,放宽只认这之后读完的一轮")
        expectEqual(sourceHas(occupancy, "logger.notice(\"center lyrics hidden\")\nonHidden?()")
                    && sourceHas(item, "centerLyrics.onHidden = { [weak self] in self?.scheduleRefresh() }"), true,
                    "占用读取(契约): 正中那几扇收掉后重算一次,不再替它读")
    }

    // ---- 菜单栏正中:窗口与接线 ----
    do {
        let menuBar = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        func src(_ name: String) -> String {
            (try? String(contentsOfFile: menuBar.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let center = src("MenuBarCenterLyrics.swift")
        expectEqual(center.contains("panel.ignoresMouseEvents = false")
                    && center.contains("panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]")
                    && !center.contains("fullScreenAuxiliary"), true,
                    "菜单栏正中: 窗口明说接点击(字缝里也点得中)、不进全屏 Space")
        expectEqual(sourceHas(center, "override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }")
                    && sourceHas(center, "override func rightMouseDown(with event: NSEvent) { onMouseDown?(self, event) }")
                    && sourceHas(center, "let menu = event.type == .rightMouseDown || flags.contains(.control)"), true,
                    "菜单栏正中: 第一下点击就算数,右键和⌃左键都弹菜单")
        let engage = sourceBody("func engageHoverControls(", in: center)
        expectEqual(sourceHas(engage, "guard slot.hoverControls.fitsControls else {")
                    && sourceHas(engage, "pendingHide?.cancel()\npendingHide = nil")
                    && sourceHas(engage, "if slot.label.showsIconBadge {\nslot.label.clearLyricsKeepingIcon()"), true,
                    "菜单栏正中悬停三键: 装不下不换、收起倒计时作废、歌词旁的图标留着")
        expectEqual(sourceHas(sourceBody("private func forgetPointer(on key: String)", in: center), "engagedKey = nil"), true,
                    "菜单栏正中悬停三键: 那一扇收掉时接管记录一起作废,refresh 不会一直早退")
        expectEqual(center.contains("label.alignmentOverride = .center"), true, "菜单栏正中: 标签固定居中,不读对齐设置")
        expectEqual(center.contains("AXUIElementSetMessagingTimeout(app, messagingTimeout)")
                    && center.contains("queue.async"), true,
                    "菜单栏正中: 辅助功能读两侧放后台队列、带超时")
        expectEqual(sourceHas(center, "for pid in failed { next[pid] = self.statusItemFrames[pid] }")
                    && sourceHas(center, "guard let frames = Self.menuBarFrames(pid: pid) else { return }")
                    && sourceHas(center, "if error == .attributeUnsupported || error == .noValue { return [] }"), true,
                    "菜单栏正中: 读两侧超时、出错沿用上一次的读数,不当成没有图标;没有那一栏才是空")
        let frontMenus = sourceBody("private func readFrontMenus(retryOf: pid_t? = nil)", in: center)
        expectEqual(sourceHas(sourceBody("queue.async", in: frontMenus), "let pid = app.processIdentifier")
                    && sourceCount(frontMenus, ".processIdentifier") == 1, true,
                    "菜单栏正中: 前台 App 的进程号在后台队列上读,主线程只拿对象")
        expectEqual(sourceHas(sourceBody("queue.async", in: frontMenus),
                              "if pid == getpid() {\nDispatchQueue.main.async { MainActor.assumeIsolated { self?.readOwnMenus(generation: generation) } }\nreturn\n}\n")
                    && sourceHas(sourceBody("queue.async", in: frontMenus), "// 读失败沿用上一次的读数,同上。\nguard let frames = Self.menuBarFrames(pid: pid)"), true,
                    "菜单栏正中: 前台是自己时菜单回主线程读,后台队列上不碰自己(06 章决策 141)")
        expectEqual(sourceHas(sourceBody("private func readOwnMenus(generation: Int)", in: center), "NSApp.activationPolicy() == .regular else { return }"), true,
                    "菜单栏正中: 自己不在 Dock 里显示时菜单栏上没有自己的菜单,沿用上一个 App 的读数")
        expectEqual(sourceHas(sourceBody("queue.async", in: frontMenus),
                              "guard ControlStripProcess.executablePath(of: pid)?.hasSuffix(\"/loginwindow\") != true else { return }"), true,
                    "菜单栏正中: 锁屏时前台是 loginwindow,它没有菜单栏,不当成左边没有菜单(06 章决策 142)")
        let setMenus = sourceBody("private func setFrontMenus(_ frames: [CGRect], of pid: pid_t, generation: Int)", in: center)
        expectEqual(sourceHas(setMenus, "case .keep(let delay):\nif let delay { scheduleMenuRetry(of: pid, after: delay) }\nreturn\ncase .adopt:")
                    && sourceHas(sourceBody("private func stop()", in: center), "cancelMenuRetry()")
                    && sourceHas(sourceBody("private func note(_ event: MenuBarOccupancyReads.Event)", in: center), "if event == .activated { cancelMenuRetry() }"), true,
                    "菜单栏正中: 没排版的读数不采用、不通知,按次数重读;停下、切前台时排着的作废")
        let scanFull = sourceBody("private func scan(full: Bool, resolvePIDs: @escaping @Sendable () -> [pid_t])", in: center)
        expectEqual(sourceHas(sourceBody("private func scanAll()", in: center),
                              "let apps = NSWorkspace.shared.runningApplications\n scan(full: true) { apps.filter { $0.activationPolicy != .prohibited }.map(\\.processIdentifier) }")
                    && sourceCount(center, "$0.activationPolicy") == 2
                    && sourceCount(center, ".processIdentifier") == 3
                    && sourceHas(sourceBody("queue.async", in: scanFull), "let pids = resolvePIDs()")
                    && sourceHas(scanFull, "if full { self.fullScanInFlight = false }\n guard !pids.isEmpty else { return }"), true,
                    "菜单栏正中: 全量扫描主线程只取 App 列表,激活策略、进程号在后台队列上读;后台算出空表什么都不动")
        expectEqual(sourceHas(sourceBody("queue.async", in: scanFull), "for pid in pids where pid != own {")
                    && sourceHas(scanFull, "if pids.contains(own) {\nif let items = Self.extras(pid: own, marksLiveActivities: false) {")
                    && sourceCount(scanFull, "Self.extras(") == 2, true,
                    "菜单栏正中: 扫状态栏图标时自己那一家留到主线程读(06 章决策 141)")
        // 只有菜单栏图标的 App 打开、退出系统都不发通知(06 章决策 140)。
        let occupancyStart = sourceBody("private func start()", in: center)
        expectEqual(sourceHas(occupancyStart, "runningAppsObservation = NSWorkspace.shared.observe(\\.runningApplications, options: [.new])")
                    && sourceHas(sourceBody("queue.async", in: occupancyStart), "apps.filter { $0.activationPolicy == .accessory }.map(\\.processIdentifier)")
                    && sourceHas(occupancyStart, "pids.forEach { self?.note(.launched($0)) }")
                    && sourceHas(sourceBody("private func stop()", in: center), "runningAppsObservation = nil"), true,
                    "占用读取: 读数开着时盯 App 表,新来的纯菜单栏 App 补读;属性在后台队列上读,停下就不盯")
        expectEqual(sourceHas(center, "self.watchExits(of: next.keys)")
                    && sourceHas(sourceBody("private func watchExits(of pids: some Sequence<pid_t>)", in: center), "DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)")
                    && sourceHas(sourceBody("private func appQuit(_ pid: pid_t)", in: center), "let held = statusItemFrames.removeValue(forKey: pid) != nil\nguard active else { return }\nif held { notifyChange() }\nnote(.quit)")
                    && !sourceBody("private func stop()", in: center).contains("exitSources"), true,
                    "占用读取: 有图标的那几家按进程号盯退出,退了去掉旧读数、补读一轮;停着时只去掉读数")
        let item = src("MenuBarStatusItem.swift")
        expectEqual(sourceHas(item, "let centerScreens = settings.showLyricsInMenuBar ? centerable : []")
                    && sourceHas(item, "centerWanted = !centerScreens.isEmpty && (lyricsActive || centerLyrics.isShowing)\nupdateCenterWatch()\nif !centerScreens.isEmpty {")
                    && sourceHas(item, "present(class: \"icon\", length: iconSlotLength, collapseDelay: 0)"),
                    true, "菜单栏正中: 用上时状态栏那一格只留图标")
        expectEqual(sourceHas(item, "for label in [scrollingLabel] + centerLyrics.labels {\nlabel.updateKaraokeClock(")
                    && sourceHas(item, "for label in [scrollingLabel] + centerLyrics.labels {\nlabel.updateProgressClock("), true,
                    "菜单栏正中: 染色和进度时钟每一扇都喂")
        expectEqual(sourceHas(item, "if lyricsActive, MenuBarOccupancy.shared.isReady || centerLyrics.isShowing {"), true,
                    "菜单栏正中: 两侧第一轮读全之前不出来,免得刘海屏上先落到右边再跳到左边;已经摆着的不因补读收回")
        expectEqual(sourceHas(item, "if lyricsActive { MenuBarOccupancy.shared.scanIfNotReady() }"), true,
                    "菜单栏正中: 晚授权那一刻当场补首轮扫描,不等下一次轮询")
        expectEqual(sourceHas(item, "centerLyrics.keep(only: placed)"), true,
                    "菜单栏正中: 这一轮没放上的屏(换了显示在、拔了显示器、两侧放不下)当场收掉")
        expectEqual(center.contains("if pollCount % Self.fullScanEvery == 0 || !firstScanDone {"), true,
                    "菜单栏正中: 首轮没扫成(后来才授权)时下一轮按全量补,别等到每 15 轮那次")
        expectEqual([scanFull, sourceBody("private func readOwnMenus(generation: Int)", in: center),
                     sourceBody("private func setFrontMenus(_ frames: [CGRect], of pid: pid_t, generation: Int)", in: center)]
                        .map { sourceCount($0, "self.generation == generation") }, [1, 1, 1],
                    "菜单栏正中: 关了又开时,上一轮后台结果按代数丢掉")
        expectEqual(sourceHas(center, "hasMenuBar: MenuBarCenterLayout.showsMenuBar(\nseparateSpaces: separateSpaces, isPrimary: index == 0,"), true,
                    "菜单栏正中: 选屏按菜单栏常不常驻(单独空间、自动隐藏)判")
        let stop = sourceBody("private func stop()", in: center)
        expectEqual(!stop.isEmpty && !stop.contains("statusItemFrames = [:]") && !stop.contains("firstScanDone = false"), true,
                    "菜单栏正中: 停下时读数留着,焦点在两块屏间来回、暂停后再开不用先空等一轮扫描")
        expectEqual(sourceHas(sourceBody("private func poll()", in: center), "if dropReadingsIfUntrusted() { return }"), true,
                    "菜单栏正中: 撤销授权后旧读数作废")
        let clicked = sourceBody("private func centerLyricsClicked(", in: item)
        expectEqual(sourceHas(clicked, "if let control = centerLyrics.hoverControl(in: view, at: point) {\nperformTransportControl(control)\nreturn\n}\npanelController.toggle(relativeTo: view)")
                    && sourceHas(clicked, "case .menu:\npopUpFullMenu(in: view, at: point)")
                    && sourceHas(item, "at: NSPoint(x: point.x, y: view.bounds.minY - Self.menuTopInset), in: view)"), true,
                    "菜单栏正中: 左键弹面板(挂在这一扇下面)、点在三键上是播放控制,右键弹完整菜单")
        expectEqual(sourceHas(item, "guard !hoverControlsEngaged, !centerLyrics.hoverEngaged, !hintActive else { return }")
                    && sourceHas(item, "let want = centerLyrics.isHovered && AppSettings.shared.menuBarHoverShowsControls && !panelShown"), true,
                    "菜单栏正中悬停三键: 接管期间 refresh 早退,面板开着不接管")
        expectEqual(sourceHas(item, "let highlighted = on && !self.panelController.isInvisible && self.panelController.isAnchored(to: self.statusItem?.button)"), true,
                    "菜单栏正中: 面板挂在正中时状态栏那一格不反白")
        expectEqual(sourceHas(src("MenuBarPanel.swift"), "func toggle(relativeTo anchor: NSView, quick: PanelQuickTarget? = nil, editing: Bool = false) {"), true,
                    "菜单栏面板: 能挂在任意视图下面")
        expectEqual(center.contains("AXUIElementSetMessagingTimeout(barElement, messagingTimeout)")
                    && center.contains("AXUIElementSetMessagingTimeout(item, messagingTimeout)"), true,
                    "菜单栏正中: 往下取到的菜单栏和各项也各设超时")
        expectEqual(sourceHas(item, "MenuBarOccupancy.shared.rescanSoon()\nself?.scheduleRefresh()"), true,
                    "菜单栏正中: 屏幕参数变了补读两侧")
        let rebuildTail = sourceBody("private func present(class cls: String", in: item)
        expectEqual(sourceCount(rebuildTail, "scheduleHoverResync()") == 2
                    && sourceHas(rebuildTail, "MenuBarOccupancy.shared.rescanSoon()"), true,
                    "菜单栏: 重建、换形态后按指针位置重判悬停接管,重建后补读自己那一格的位置")
        expectEqual(sourceHas(sourceBody("private func popUpFullMenu()", in: item), "if panelIsOpen { panelController.close() }"), true,
                    "菜单栏: 面板开着时右键 / ⌃左键同一个图标先收面板")
        expectEqual(sourceHas(sourceBody("func keep(only screens: [NSScreen])", in: center),
                              "where !wanted.contains(id) && isAnchoringPanel?(slot.content) != true {")
                    && sourceHas(sourceBody("private func hideNow()", in: center),
                                 "where slot.panel.isVisible && isAnchoringPanel?(slot.content) != true {")
                    && sourceHas(item, "centerLyrics.isAnchoringPanel = { [weak self] view in self?.panelController.isAnchored(to: view) ?? false }"),
                    true, "菜单栏正中: 面板锚着的那一扇不收不拆,面板收起后的重算再落地")
        expectEqual(item.contains("NSColor.systemColorsDidChangeNotification")
                    && sourceHas(item, "for label in [self.scrollingLabel] + self.centerLyrics.labels { label.systemColorsDidChange() }"), true,
                    "菜单栏: 换了系统强调色,状态栏那一格和正中几扇都重排")
        let liveIcon = src("MenuBarLiveIconView.swift")
        expectEqual(sourceHas(sourceBody("func systemColorsDidChange()", in: src("MenuBarScrollingLabel.swift")),
                              "liveIconBase.systemColorsDidChange()\nliveIconFill.systemColorsDidChange()")
                    && sourceHas(sourceBody("func systemColorsDidChange()", in: liveIcon), "tintCache.removeAll()\napplyColor()"), true,
                    "菜单栏: 换了系统强调色,歌词旁律动图标的两份清掉着色缓存重染")
        expectEqual(sourceHas(item, "followPath: followReadingPath(for: lineText), clockPaced: dwell != nil, icon: icon,"), true,
                    "菜单栏: 没有逐字时间轴的长句按播放时钟配速(状态栏那一格)")
        expectEqual(sourceHas(item, "let clockPaced = karaoke && dwell != nil"), true,
                    "菜单栏正中: 没有逐字时间轴的长句按播放时钟配速,快捷键回声照旧循环")
        expectEqual(sourceHas(src("MenuBarScrollingLabel.swift"), "if applyFollowScroll() { return }\nguard !plan.holdsStill, let pacing = plan.pacing,")
                    && sourceCount(item, "gapWindow: gapWindow(for: lineText), holdsStill: lyricHoldsStill)") == 2
                    && sourceHas(item, "!titleFallbackActive && !PlaybackCoordinator.shared.isPlayingNow")
                    && sourceHas(item, "gapWindow: gap, holdsStill: karaoke && !PlaybackCoordinator.shared.isPlayingNow)"), true,
                    "菜单栏: 暂停时保留的那句不按时钟走就不装墙钟循环,状态栏那一格和正中都停在对齐位置")
        let label = src("MenuBarScrollingLabel.swift")
        expectEqual(sourceHas(sourceBody("func present(text: String", in: label), "&& $0.holdsStill == next.holdsStill\n} ?? false)")
                    && sourceHas(sourceBody("func present(text: String", in: label),
                                 "if !scrollUnchanged || contentLayer.animation(forKey: Self.scrollAnimationKey) == nil {\nrestartAnimation()"), true,
                    "菜单栏标签: 暂停 / 恢复时 holdsStill 翻转算滚动参数变了,已在墙钟循环里的那句重装成静止 / 重新滚")
        expectEqual(sourceHas(sourceBody("private func clockScrollPath()", in: label),
                              "} else if plan.clockPaced, let start = pacedStart, start.belongs(toText: plan.text, line: plan.lineIndex) {"), true,
                    "菜单栏标签: 按时钟配速的路径从这一句记下的起点排")
        expectEqual(sourceHas(sourceBody("func present(text: String", in: label),
                              "if clockPaced, pacedStart?.belongs(toText: text, line: lineIndex) != true {")
                    && sourceHas(sourceBody("func updateKaraokeClock(", in: label),
                                 "pacedStart?.belongs(toText: plan.text, line: plan.lineIndex) != true {")
                    && sourceHas(sourceBody("func present(text: String", in: label), "&& $0.lineIndex == next.lineIndex"), true,
                    "菜单栏标签: 按时钟配速的起点按文字 + 句下标认,文字相同的下一句重记起点、重装滚动")
        expectEqual(sourceHas(item, "? (secondaryKind.showsSecondaryRow ? coordinator.menuBarLyrics.lineIndex : coordinator.menuBarLyrics.compactLineIndex)")
                    && sourceCount(item, "lineIndex: rowState.lineIndex, icon: icon,") == 2, true,
                    "菜单栏: 状态栏那一格和正中几扇都把显示那一句的下标交给标签")
        expectEqual(sourceHas(sourceBody("func clear()", in: label), "pacedStart = nil"), true,
                    "菜单栏标签: 收起后起点作废")
        expectEqual(sourceHas(sourceBody("private func applyFollowScroll()", in: label), "guard let path = clockScrollPath() else { return false }"), true,
                    "菜单栏标签: 跟唱和按时钟配速走同一条装动画的路")
        let menu = src("MenuBarStatusMenu.swift")
        expectEqual(menu.contains("if !coordinator.title.isEmpty, !coordinator.isCurrentTrackAdBreak, !coordinator.isRadioTalkBreak {"), true,
                    "右键菜单: 广告、电台串场不给偏移和搜索歌词")
        let quick = src("MenuBarPanelQuickSettings.swift")
        // `textformat.abc`、`character.book.closed` 会按界面语言换字形,菜单跟面板格子用同一枚不变字的(06 章决策 88)。
        expectEqual(sourceHas(menu, "L10n.t(\"显示译文\"), symbol: PanelQuickTarget.translation.symbolName,")
                    && sourceHas(menu, "L10n.t(\"显示读音\"), symbol: PanelQuickTarget.romanization.symbolName,")
                    && !menu.contains("\"textformat") && !menu.contains("\"character."), true,
                    "右键菜单: 显示译文、显示读音跟菜单栏面板同一枚符号")
        expectEqual(quick.contains("case .translation: return \"translate\"") && quick.contains("case .romanization: return \"character.phonetic\""), true,
                    "右键菜单: 那两枚符号不随界面语言变字")
        expectEqual(quick.components(separatedBy: "= SliderCommitThrottle()").count - 1, 9,
                    "面板快捷设置: 字号 / 宽度 / 高度 / 歌词窗口字号缩放 / 两耳不等宽时的灵动岛展开宽九根滑杆拖动中节流提交")
        expectEqual(sourceHas(sourceBody("override func mouseDown(with event: NSEvent)", in: quick),
                              "if event.modifierFlags.contains(.control) {\nholdWork?.cancel()\ndispatch(press.handle(.secondaryClick))"), true,
                    "面板钮块: ⌃左键当右键,翻出快捷设置")
        let panel = src("MenuBarPanel.swift")
        expectEqual(sourceHas(panel, "if let anchor, let total = ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: playingDurationMs),\n anchor.isFrozen {"), true,
                    "面板进度条: 锚点冻住时不挂 0.5 秒一拍的重画")
        let panelProgress = sourceBody("@ViewBuilder var body: some View", in: sourceBody("private struct PanelProgressSection: View", in: panel))
        expectEqual(sourceHas(panelProgress, "?? anchor.shownPositionMs(now: context.date, playingDurationMs: playingDurationMs)\nprogressBar(currentMs: current, durationMs: total)")
                    && sourceHas(panelProgress, "?? anchor.shownPositionMs(now: Date(), playingDurationMs: playingDurationMs)")
                    && !panelProgress.contains("anchor.durationMs") && !panelProgress.contains("extrapolatedPositionMs"), true,
                    "面板进度条: 播放中的分母、剩余时间、拖动换算用在放那一版的时长,位置夹进这个分母(05 章决策 186)")
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let stage = (try? String(contentsOf: ui.appendingPathComponent("UI/MenuBarEditorStage.swift"), encoding: .utf8)) ?? ""
        expectEqual(stage.components(separatedBy: "= SliderCommitThrottle()").count - 1, 3,
                    "菜单栏编辑台: 舞台宽度条、「最大宽度」行、字号行拖动中节流提交")
        // 预览上的可点区域(06 章决策 69):主行开「字体」,副行和歌词旁的图标开「内容」,正中时右边那枚图标开「布局」,
        // 浮层同工具栏那一份并换回窗口的深浅色。漏了不报错,只表现成点了没反应、浮层字和底同一档读不清,或旁白读不到。
        let preview = (try? String(contentsOf: ui.appendingPathComponent("UI/SectionPreviewBars.swift"), encoding: .utf8)) ?? ""
        expectEqual(stage.contains("MenuBarPreviewBar(reservesWidthLane: true, opensSettingsPopovers: true)")
                        && stage.contains("target.popoverContent()")
                        && preview.contains("spot.group.popoverContent()")
                        && preview.contains(".environment(\\.colorScheme, colorScheme)"), true,
                    "菜单栏预览: 可点区域跟工具栏弹同一份浮层,浮层换回窗口的深浅色")
        expectEqual(sourceHas(preview, "case .mainLine: return .font\ncase .secondaryLine, .icon: return .content\ncase .statusIcon: return .layout"),
                    true, "菜单栏预览: 主行开「字体」,副行和图标开「内容」,正中时的图标开「布局」")
        expectEqual(sourceHas(preview, "lyricsSlot(p)\n// 歌词格里是 AppKit 视图,不关掉它自己的点按,盖在上面的可点区域收不到点击。\n.allowsHitTesting(false)\n.accessibilityHidden(true)\n.overlay { slotHotspots }")
                        && preview.contains(".overlay { hotspot(.statusIcon) }")
                        && sourceHas(preview, "if readingOnTop { hotspot(.secondaryLine) }\nhotspot(.mainLine)\nif twoRows, !readingOnTop { hotspot(.secondaryLine) }"), true,
                    "菜单栏预览: 歌词格和正中时的图标挂了可点区域")
        expectEqual(sourceHas(preview, ".onReceive(PlaybackCoordinator.shared.$menuBarSongRowWidth) { songRowWidth = $0 }\n.onAppear { songWidthUse = PlaybackCoordinator.shared.trackMenuBarSlotWidth(while: Just(true)) }\n.onDisappear { songWidthUse = nil }\n}"), true,
                    "菜单栏预览: 整条不再整棵藏起来,可点区域要进无障碍树")
        let settingsSrc = (try? String(contentsOf: ui.appendingPathComponent("Settings/AppSettings.swift"), encoding: .utf8)) ?? ""
        expectEqual(settingsSrc.contains("(defaults.object(forKey: Keys.menuBarLyricsWidth) as? Double) ?? 250, to: Self.menuBarLyricsWidthRange))")
                    && settingsSrc.contains(".flatMap { LyricsRestingAlignment.menuBarOptions.contains($0) ? $0 : nil }"), true,
                    "菜单栏设置: 读盘时宽度夹回区间、对齐只认菜单栏三档")
    }

    // ---- 菜单栏面板的格子布局(06 章决策 82、84、86、87):坑位网格、存盘容错、添加、拖动落点、换尺寸、正在播放卡 ----
    do {
        let d = MenuBarPanelLayout.default
        // 默认就是这块面板原来的样子:最上面加宽的正在播放卡,三个小号一排、两个中号一排;触控栏歌词单起一排(没有触控栏时收起)。
        expectEqual(d.placements, [MenuBarPanelLayout.Placement(tile: .nowPlaying, size: .wide, column: 0, row: 0),
                                   MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 2), MenuBarPanelLayout.Placement(tile: .notch, size: .small, column: 2, row: 2),
                                   MenuBarPanelLayout.Placement(tile: .menuBar, size: .small, column: 4, row: 2), MenuBarPanelLayout.Placement(tile: .lyricsWindow, size: .medium, column: 0, row: 3),
                                   MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 3, row: 3), MenuBarPanelLayout.Placement(tile: .touchBar, size: .small, column: 0, row: 4)],
                    "面板布局: 默认坑位")
        expectEqual(d.rowCount() == 5 && d.rowCount { $0 != .touchBar } == 4, true, "面板布局: 没有触控栏时卡片两排 + 钮块两排,同原来")
        expectEqual(d.footer, [.settings, .lastfm, .version], "面板布局: 默认底栏是设置、Last.fm、版本号")
        expectEqual(MenuBarPanelLayout.Tile.allCases.map(\.rawValue),
                    ["now-playing", "overlay", "notch", "menubar", "lyrics-window", "touchbar", "live-activity", "lyrics-manager", "translation", "romanization",
                     "lock-position", "hide-all-lyrics", "search-lyrics", "mini-window", "font-larger", "font-smaller", "like", "open-player",
                     "lyrics-advance", "lyrics-delay", "lyrics-offset-reset", "volume", "today-listening", "notch-secondary-line",
                     "lyrics-window-pin", "lyrics-window-fullscreen"], "面板布局: 格子的存盘写法")
        expectEqual(MenuBarPanelLayout.Size.allCases.map { "\($0.columns)x\($0.rows)" }, ["2x1", "3x1", "3x2", "6x2", "6x1"],
                    "面板布局: 一排 6 列,小 2 列、中 3 列、大 3×2、加宽 6×2")
        // 几何:宽 316、行高 78、间距 9 → 小号 99.33 宽、中号 153.5 宽,同原来一排三个 / 两个。
        let geo = PanelGridGeometry(width: 316, rowHeight: 78, spacing: 9)
        expectEqual((geo.size(.small).width * 100).rounded() / 100, 99.33, "面板网格: 小号同原来一排三个的宽")
        expectEqual(geo.size(.medium), CGSize(width: 153.5, height: 78), "面板网格: 中号同原来一排两个的宽")
        expectEqual(geo.size(.large).height, 165, "面板网格: 大号两行高")
        expectEqual(geo.frame(column: 3, row: 1, size: .medium).origin, CGPoint(x: 162.5, y: 87), "面板网格: 中号在右半边第二排")
        expectEqual(geo.height(rows: 2), 165, "面板网格: 两排高")
        expectEqual(geo.nearestCell(to: CGPoint(x: 110, y: 40)) == (2, 0), true, "面板网格: 拖着的格子对准最近的坑位")
        expectEqual(geo.resizedSize(origin: .zero, pointer: CGPoint(x: 120, y: 70)), .small, "面板拉手: 没过小中之间的一半还是小号")
        expectEqual(geo.resizedSize(origin: .zero, pointer: CGPoint(x: 130, y: 70)), .medium, "面板拉手: 往右过了一半是中号")
        expectEqual(geo.resizedSize(origin: .zero, pointer: CGPoint(x: 60, y: 125)), .large, "面板拉手: 往下过了一行半是大号")
        expectEqual(MenuBarPanelLayout.decode(nil) == d && MenuBarPanelLayout.decode("") == d && MenuBarPanelLayout.decode("not json") == d, true, "面板布局: 没存过或读不出来是默认")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[]}"#).placements.isEmpty, true, "面板布局: 格子全移除也照存,不退回默认")
        let custom = MenuBarPanelLayout(placements: [MenuBarPanelLayout.Placement(tile: .lockPosition, size: .small, column: 4, row: 2), MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .large, column: 0, row: 0)],
                       footer: [.quit, .version])
        expectEqual(MenuBarPanelLayout.decode(custom.encoded()), custom, "面板布局: 存了读回来一样(坑位、空着的地方都留着)")
        expectEqual(custom.emptySlots(rows: 3).map { "\($0.column),\($0.row)" },
                    ["3,0", "4,0", "5,0", "3,1", "4,1", "5,1", "0,2", "1,2", "2,2", "3,2"],
                    "面板布局: 编辑时每个空着的单格都画一块")
        // 容错:认不出的、重复的丢掉,尺寸认不出退回中号,重叠或出界的挪到第一个对得齐的空位。
        let messy = #"{"grid":6,"version":2,"tiles":[{"id":"overlay","size":"small","col":0,"row":0},{"id":"bogus","col":2,"row":0},{"id":"overlay","col":2,"row":0},{"id":"notch","size":"huge","col":1,"row":0},{"id":"menubar","size":"small","col":5,"row":0}],"hiddenFooter":["version","nope"]}"#
        expectEqual(MenuBarPanelLayout.decode(messy), MenuBarPanelLayout(placements: [MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 0), MenuBarPanelLayout.Placement(tile: .notch, size: .medium, column: 3, row: 0),
                                                   MenuBarPanelLayout.Placement(tile: .menuBar, size: .small, column: 0, row: 1)], footer: [.settings, .lastfm]),
                    "面板布局: 认不出的和重复的丢掉、尺寸退回中号、压到前面或出界的挪到第一个对得齐的空位,认不出的底栏项丢掉")
        // 被导入配置改坏的存盘:极大 / 极小的行列不溢出崩溃,当没坑位挪到空位;半格的列对齐到这一档能落的列。
        let broken = #"{"grid":6,"version":2,"tiles":[{"id":"overlay","size":"small","col":9223372036854775807,"row":0},{"id":"notch","size":"small","col":0,"row":9223372036854775807},{"id":"menubar","size":"small","col":-9223372036854775808,"row":100000},{"id":"lyrics-window","size":"small","col":1,"row":3}]}"#
        let fixed = MenuBarPanelLayout.decode(broken)
        expectEqual(fixed.placements.count, 4, "面板布局: 坏行列的格子照样留着")
        expectEqual(fixed.placements.allSatisfy { $0.column >= 0 && $0.column + $0.size.columns <= MenuBarPanelLayout.columns && $0.row >= 0 && $0.row <= MenuBarPanelLayout.maxStoredRow }, true,
                    "面板布局: 坏行列夹进网格,不会算出 10 万行")
        expectEqual(fixed.placement(of: .lyricsWindow).map { "\($0.column),\($0.row)" }, "0,3", "面板布局: 半格的列对齐到最近那一列")
        // 更早的存法:坑位不作数,卡片放最上面,别的按原来先后依次放;按顺序排的那种旧中号、旧小号 → 小号,旧大号 → 中号。
        let legacy = #"{"tiles":[{"id":"overlay","size":"medium"},{"id":"notch","size":"large"},{"id":"favorite","size":"small"},{"id":"menubar","size":"small"}]}"#
        expectEqual(MenuBarPanelLayout.decode(legacy).placements, [MenuBarPanelLayout.Placement(tile: .nowPlaying, size: .wide, column: 0, row: 0),
                                                 MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 2), MenuBarPanelLayout.Placement(tile: .notch, size: .medium, column: 3, row: 2),
                                                 MenuBarPanelLayout.Placement(tile: .menuBar, size: .small, column: 0, row: 3)],
                    "面板布局: 按顺序排的旧存法按长相换算、依次放进对得齐的空位,挪走的喜欢丢掉")
        let fourColumn = #"{"tiles":[{"id":"notch","size":"small","col":1,"row":0},{"id":"overlay","size":"small","col":0,"row":0}]}"#
        expectEqual(MenuBarPanelLayout.decode(fourColumn).tiles, [.nowPlaying, .overlay, .notch], "面板布局: 4 列网格那一版按从左到右的先后重新放")
        // 正在播放卡还不是格子时存的 6 列布局:卡片补在最上面,别的格子原样往下挪两排(读回来跟原来长得一样)。
        let beforeCard = #"{"grid":6,"hiddenFooter":[],"tiles":[{"col":0,"id":"overlay","row":0,"size":"small"},{"col":2,"id":"notch","row":0,"size":"small"},{"col":4,"id":"menubar","row":0,"size":"small"},{"col":0,"id":"lyrics-window","row":1,"size":"medium"},{"col":3,"id":"lyrics-manager","row":1,"size":"medium"},{"col":0,"id":"touchbar","row":2,"size":"small"}]}"#
        expectEqual(MenuBarPanelLayout.decode(beforeCard), d, "面板布局: 卡片还不是格子时的存法读回来补上卡片、别的往下挪两排")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"tiles":[]}"#).tiles, [.nowPlaying], "面板布局: 卡片还不是格子时全移除了,也补回卡片")
        var noCard = d
        noCard.remove(.nowPlaying)
        expectEqual(MenuBarPanelLayout.decode(noCard.encoded()), noCard, "面板布局: 卡片是格子以后自己移除的,读回来不补")
        expectEqual(noCard.addable { _ in true }.first, .nowPlaying, "面板布局: 移除的卡片在可添加最前面")
        // 正在播放卡只有大号(3×2)和加宽(6×2):别的档换不上,添加、读盘时退回加宽。
        // 底栏:按顺序存;更早只记「藏了哪几项」的存法换算成默认三项去掉藏的;认不出的、重复的丢掉,最多五项。
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[],"footer":["quit","nope","settings","quit","about","feedback","whats-new","version"]}"#).footer,
                    [.quit, .settings, .about, .feedback, .whatsNew], "面板底栏: 按存的顺序,认不出的和重复的丢掉,最多五项")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[],"hiddenFooter":["lastfm"]}"#).footer, [.settings, .version],
                    "面板底栏: 早先「藏了哪几项」的存法换算过来")
        var bar = MenuBarPanelLayout(placements: [])
        bar.addFooter(.quit)
        bar.addFooter(.about)
        bar.addFooter(.feedback)
        expectEqual(bar.footer, [.settings, .lastfm, .version, .quit, .about], "面板底栏: 加到最后,满五项不再加")
        bar.moveFooter(.quit, toPositionOf: .settings)
        expectEqual(bar.footer, [.quit, .settings, .lastfm, .version, .about], "面板底栏: 往左挪落在那一项前面")
        bar.moveFooter(.quit, toPositionOf: .lastfm)
        expectEqual(bar.footer, [.settings, .lastfm, .quit, .version, .about], "面板底栏: 往右挪落在那一项后面")
        bar.removeFooter(.lastfm)
        expectEqual(bar.addableFooter, [.lastfm, .listenBrainz, .discord, .shortcuts, .whatsNew, .feedback, .website], "面板底栏: 可添加的是不在底栏里的那几项")
        expectEqual(MenuBarPanelLayout.decode(bar.encoded()).footer, bar.footer, "面板底栏: 存了读回来顺序不变")
        expectEqual(MenuBarPanelLayout.Tile.nowPlaying.sizes == [.large, .wide] && MenuBarPanelLayout.Tile.overlay.sizes == [.small, .medium, .large], true,
                    "面板布局: 正在播放卡只有大号和加宽")
        var card = noCard
        card.add(.nowPlaying, size: .medium)
        expectEqual(card.size(of: .nowPlaying), .wide, "面板添加: 卡片没有中号,按加宽放")
        expectEqual(card.resize(.nowPlaying, to: .small) == false && card.size(of: .nowPlaying) == .wide, true, "面板换尺寸: 卡片换不成小号")
        expectEqual(card.resize(.overlay, to: .wide), false, "面板换尺寸: 别的格子没有加宽")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[{"id":"now-playing","size":"small","col":0,"row":0}]}"#).size(of: .nowPlaying), .wide,
                    "面板布局: 存成卡片没有的那一档,读回来是加宽")
        var compact = d
        expectEqual(compact.resize(.nowPlaying, to: .large), true, "面板换尺寸: 卡片缩成大号")
        expectEqual(compact.move(.lyricsManager, toColumn: 3, row: 0), true, "面板拖动: 缩小后右边空出来的地方能放别的格子")
        expectEqual(compact.placement(of: .nowPlaying) == MenuBarPanelLayout.Placement(tile: .nowPlaying, size: .large, column: 0, row: 0)
                    && compact.placement(of: .lyricsManager) == MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 3, row: 0)
                    && compact.placements.allSatisfy { compact.fits($0, ignoring: nil) }, true,
                    "面板拖动: 大号卡片和中号格子并排")
        var grown = compact
        grown.resize(.nowPlaying, to: .wide)
        expectEqual(grown.placement(of: .nowPlaying) == MenuBarPanelLayout.Placement(tile: .nowPlaying, size: .wide, column: 0, row: 0)
                    && grown.placements.allSatisfy { grown.fits($0, ignoring: nil) } && grown.placements.count == d.placements.count, true,
                    "面板换尺寸: 卡片拉回加宽,压到的格子让开")
        var cardDown = d
        expectEqual(cardDown.move(.nowPlaying, toColumn: 0, row: 2), true, "面板拖动: 卡片往下拖两排")
        expectEqual(cardDown.placement(of: .nowPlaying)?.row == 2 && cardDown.placement(of: .overlay) == MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 0)
                    && cardDown.placement(of: .lyricsManager) == MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 3, row: 1)
                    && cardDown.placement(of: .touchBar) == MenuBarPanelLayout.Placement(tile: .touchBar, size: .small, column: 0, row: 4)
                    && cardDown.placements.allSatisfy { cardDown.fits($0, ignoring: nil) }, true,
                    "面板拖动: 压到的格子搬进卡片空出来的地方,整块对调,上面不留空排;没压到的不动")
        expectEqual(MenuBarPanelLayout.Size.wide.alignedColumns, [0], "面板布局: 加宽只落在第 0 列")
        // 长条只给「声音」「今日收听」:占满一排、一行高;拉手往右拉过大号和长条中间就是长条。
        expectEqual(MenuBarPanelLayout.Tile.volume.sizes.contains(.bar) && MenuBarPanelLayout.Tile.todayListening.sizes.contains(.bar)
                    && !MenuBarPanelLayout.Tile.overlay.sizes.contains(.bar) && !MenuBarPanelLayout.Tile.nowPlaying.sizes.contains(.bar), true,
                    "面板布局: 长条只给声音和今日收听")
        var strip = MenuBarPanelLayout(placements: [MenuBarPanelLayout.Placement(tile: .volume, size: .medium, column: 0, row: 0), MenuBarPanelLayout.Placement(tile: .overlay, size: .medium, column: 3, row: 0)])
        expectEqual(strip.resize(.volume, to: .bar) && strip.placement(of: .volume) == MenuBarPanelLayout.Placement(tile: .volume, size: .bar, column: 0, row: 0)
                    && strip.placements.allSatisfy { strip.fits($0, ignoring: nil) }, true, "面板换尺寸: 声音拉成长条,旁边的格子让开")
        let panelGrid = PanelGridGeometry.menuBarPanel
        expectEqual(panelGrid.resizedSize(origin: .zero, pointer: CGPoint(x: 300, y: 70), allowed: MenuBarPanelLayout.Tile.volume.sizes), .bar,
                    "面板拉手: 声音往右拉到头是长条")
        // 靠右的格子换宽后往左对齐、右边没地方拉:宽一档的分界收到面板右边缘(格子坐标 316,窗口边 326)。
        let rightMedium = panelGrid.frame(column: 3, row: 0, size: .medium).origin
        let rightSmall = panelGrid.frame(column: 4, row: 0, size: .small).origin
        let oneRow = panelGrid.rowHeight - 5
        expectEqual(panelGrid.resizedSize(origin: rightMedium, pointer: CGPoint(x: 310, y: oneRow), allowed: MenuBarPanelLayout.Tile.volume.sizes), .medium,
                    "面板拉手: 右列的声音没拉到面板边上还是中号")
        expectEqual(panelGrid.resizedSize(origin: rightMedium, pointer: CGPoint(x: 322, y: oneRow), allowed: MenuBarPanelLayout.Tile.volume.sizes), .bar,
                    "面板拉手: 右列的声音拉到面板边上是长条")
        expectEqual(panelGrid.resizedSize(origin: rightSmall, pointer: CGPoint(x: 322, y: oneRow)), .medium,
                    "面板拉手: 最右列的小号拉到面板边上是中号")
        expectEqual(panelGrid.resizedSize(origin: rightSmall, pointer: CGPoint(x: 330, y: oneRow), allowed: MenuBarPanelLayout.Tile.volume.sizes) == .medium
                    && panelGrid.resizedSize(origin: rightSmall, pointer: CGPoint(x: 350, y: oneRow), allowed: MenuBarPanelLayout.Tile.volume.sizes) == .bar, true,
                    "面板拉手: 最右列的声音过了面板边再往外一档是长条")
        expectEqual(panelGrid.resizedSize(origin: rightMedium, pointer: CGPoint(x: 322, y: panelGrid.height(rows: 2) - 5),
                                          allowed: MenuBarPanelLayout.Tile.nowPlaying.sizes), .wide, "面板拉手: 右列的卡片拉到面板边上是加宽")
        expectEqual(panelGrid.resizedSize(origin: .zero, pointer: CGPoint(x: 200, y: 140), allowed: MenuBarPanelLayout.Tile.volume.sizes), .large,
                    "面板拉手: 声音往下拉过一行半是大号")
        expectEqual(geo.size(.wide), CGSize(width: 316, height: 165), "面板网格: 加宽占满一排、两行高")
        // 面板实际用的那一份:大号(卡片的大号也是)是正方形,同控制中心;宽度跟面板内边距对得上。
        let panelGeo = PanelGridGeometry.menuBarPanel
        expectEqual(abs(panelGeo.size(.large).width - panelGeo.size(.large).height) < 0.001 && panelGeo.width == 316, true,
                    "面板网格: 大号是正方形")
        expectEqual((panelGeo.size(.small).width * 100).rounded() / 100 == 99.33 && panelGeo.size(.medium).width == 153.5, true,
                    "面板网格: 一排三个 / 两个的宽不变")
        let cardSizes = MenuBarPanelLayout.Tile.nowPlaying.sizes
        expectEqual(geo.resizedSize(origin: .zero, pointer: CGPoint(x: 200, y: 160), allowed: cardSizes), .large, "面板拉手: 卡片拉到中间偏左是大号")
        expectEqual(geo.resizedSize(origin: .zero, pointer: CGPoint(x: 260, y: 120), allowed: cardSizes), .wide, "面板拉手: 卡片拉到中间偏右是加宽")
        // 对齐的列:小号 0 / 2 / 4,中号、大号 0 / 3。
        expectEqual(MenuBarPanelLayout.Size.small.alignedColumns == [0, 2, 4] && MenuBarPanelLayout.Size.medium.alignedColumns == [0, 3] && MenuBarPanelLayout.Size.large.alignedColumns == [0, 3],
                    true, "面板布局: 每一档能落的列")
        expectEqual(MenuBarPanelLayout.Size.medium.alignedColumn(near: 5) == 3 && MenuBarPanelLayout.Size.small.alignedColumn(near: 3) == 2 && MenuBarPanelLayout.Size.medium.alignedColumn(near: 2) == 3,
                    true, "面板布局: 落到最近的对齐列")
        // 添加:第一个对得齐、放得下的空位,从上到下、从左到右;都放不下就新起一排。
        var adding = MenuBarPanelLayout(placements: [MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 0), MenuBarPanelLayout.Placement(tile: .notch, size: .medium, column: 3, row: 0)])
        adding.add(.menuBar)
        expectEqual(adding.placement(of: .menuBar), MenuBarPanelLayout.Placement(tile: .menuBar, size: .medium, column: 0, row: 1), "面板添加: 第一排放不下中号,放第二排开头")
        adding.add(.lyricsWindow, size: .small)
        expectEqual(adding.placement(of: .lyricsWindow), MenuBarPanelLayout.Placement(tile: .lyricsWindow, size: .small, column: 4, row: 1), "面板添加: 小号填进第一个对得齐的空位")
        adding.add(.lyricsWindow, size: .large)
        expectEqual(adding.size(of: .lyricsWindow), .small, "面板添加: 已在网格里的不重复添加")
        // 挤位:放到哪,压到的格子让开,按从上到下、从左到右往后顺延到第一个对得齐的空位;放完谁也不压谁。
        func tidy(_ l: MenuBarPanelLayout) -> Bool { l.placements.allSatisfy { l.fits($0, ignoring: nil) } }
        let base = MenuBarPanelLayout(placements: [MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 0, row: 0), MenuBarPanelLayout.Placement(tile: .notch, size: .small, column: 2, row: 0),
                                  MenuBarPanelLayout.Placement(tile: .menuBar, size: .small, column: 4, row: 0), MenuBarPanelLayout.Placement(tile: .lyricsWindow, size: .medium, column: 0, row: 1),
                                  MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 3, row: 1)])
        let inserted = base.placing(.translation, size: .small, column: 2, row: 0)
        expectEqual(inserted.placement(of: .translation), MenuBarPanelLayout.Placement(tile: .translation, size: .small, column: 2, row: 0), "面板挤位: 新格子塞到中间那一格")
        expectEqual(inserted.placement(of: .overlay)?.column == 0 && inserted.placement(of: .notch) == MenuBarPanelLayout.Placement(tile: .notch, size: .small, column: 4, row: 0)
                    && inserted.placement(of: .menuBar) == MenuBarPanelLayout.Placement(tile: .menuBar, size: .small, column: 0, row: 1), true,
                    "面板挤位: 被压的那格往后挪一格,后面的跟着顺延到下一排")
        expectEqual(tidy(inserted) && inserted.placements.count == 6, true, "面板挤位: 挤完不重叠、一格不少")
        expectEqual(inserted.tiles.last, .translation, "面板挤位: 新加的存在最后")
        var swapping = base
        expectEqual(swapping.move(.overlay, toColumn: 2, row: 0), true, "面板拖动: 拖到同尺寸的格子上")
        expectEqual(swapping.placement(of: .overlay)?.column == 2 && swapping.placement(of: .notch)?.column == 0, true,
                    "面板拖动: 同尺寸对齐的两格互换,不往后挤")
        var pushing = base
        pushing.move(.lyricsManager, toColumn: 0, row: 0)
        expectEqual(pushing.placement(of: .lyricsManager) == MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 0, row: 0) && tidy(pushing), true,
                    "面板拖动: 中号拖到第一排开头,小号们让开")
        func aligned(_ l: MenuBarPanelLayout) -> Bool { l.placements.allSatisfy { $0.size.alignedColumns.contains($0.column) } }
        expectEqual(aligned(pushing) && pushing.placement(of: .overlay) == MenuBarPanelLayout.Placement(tile: .overlay, size: .small, column: 4, row: 1), true,
                    "面板拖动: 小号搬进中号空出来的那块,落在对得齐的列上、不落半格(06 章决策 101)")
        expectEqual(MenuBarPanelLayout.decode(pushing.encoded()), pushing, "面板拖动: 挤完存盘再读回不变")
        var empty = base
        empty.move(.lyricsManager, toColumn: 0, row: 3)
        expectEqual(empty.placement(of: .lyricsManager)?.row == 3 && empty.isEmpty(column: 3, row: 1) && empty.placement(of: .overlay)?.row == 0, true,
                    "面板拖动: 拖到下面空着的排,原位空着,别的不动")
        var still = base
        expectEqual(still.move(.overlay, toColumn: 1, row: 0), false, "面板拖动: 对齐回原位不算挪")
        var clamped = base
        clamped.move(.lyricsWindow, toColumn: 5, row: 3)
        expectEqual(clamped.placement(of: .lyricsWindow)?.column, 3, "面板拖动: 右边越界的落到最近的对齐列")
        var sideways = base
        sideways.move(.overlay, toColumn: 3, row: 1)
        expectEqual(sideways.placement(of: .lyricsManager) == MenuBarPanelLayout.Placement(tile: .lyricsManager, size: .medium, column: 3, row: 2)
                    && sideways.placements.allSatisfy { sideways.fits($0, ignoring: nil) }, true,
                    "面板拖动: 空出来的地方装不下压到的格子(小号空位放不进中号),照旧往后顺延")
        // 换尺寸:左上角尽量不动(列对齐),压到的格子让开、往后顺延 —— 下面、旁边有格子也拉得大。
        var sizing = base
        expectEqual(sizing.resize(.overlay, to: .large), true, "面板换尺寸: 下面有格子也能变大号")
        expectEqual(sizing.placement(of: .overlay), MenuBarPanelLayout.Placement(tile: .overlay, size: .large, column: 0, row: 0), "面板换尺寸: 左上角不动")
        expectEqual(tidy(sizing) && sizing.placement(of: .notch) == MenuBarPanelLayout.Placement(tile: .notch, size: .small, column: 4, row: 0), true,
                    "面板换尺寸: 压到的格子让开、不重叠")
        var edge = base
        edge.resize(.menuBar, to: .medium)
        expectEqual(edge.placement(of: .menuBar)?.column == 3 && tidy(edge), true, "面板换尺寸: 最右边的小号变中号,落到对齐的第 3 列")
        expectEqual(edge.resize(.overlay, to: .small), true, "面板换尺寸: 同一档不算换")
        var gone = base
        gone.remove(.notch)
        expectEqual(gone.isEmpty(column: 2, row: 0) && gone.isEmpty(column: 3, row: 0) && gone.placement(of: .menuBar)?.column == 4, true,
                    "面板布局: 移除后坑位空着,别的格子不挪")
        expectEqual(MenuBarPanelLayout.default.addable { $0 != .touchBar && $0 != .liveActivity },
                    [.translation, .romanization, .lockPosition, .hideAllLyrics, .searchLyrics, .miniWindow, .fontLarger, .fontSmaller,
                     .like, .openPlayer, .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset, .volume, .todayListening,
                     .notchSecondaryLine, .lyricsWindowPin, .lyricsWindowFullScreen],
                    "面板布局: 可添加的新格子")
        // 「可添加」按显示方式分组:组按固定顺序、组里按格子顺序,空组不出;移除的主格子回到自己那一组。
        var trimmed = MenuBarPanelLayout.default
        trimmed.remove(.overlay)
        let groups = trimmed.addableGroups { $0 != .touchBar && $0 != .liveActivity }
        expectEqual(groups.map(\.group), [.nowPlaying, .overlay, .notch, .lyricsWindow, .lyrics], "面板可添加: 分组顺序,空组不出")
        expectEqual(groups.first { $0.group == .notch }?.tiles == [.notchSecondaryLine]
                    && groups.first { $0.group == .lyricsWindow }?.tiles == [.miniWindow, .lyricsWindowPin, .lyricsWindowFullScreen], true,
                    "面板可添加: 灵动岛副行、歌词窗口置顶 / 全屏在各自那一组")
        expectEqual(groups.first { $0.group == .overlay }?.tiles, [.overlay, .lockPosition, .fontLarger, .fontSmaller],
                    "面板可添加: 移除的悬浮歌词回到它那一组")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[{"id":"notch-show-lyrics","size":"small","col":0,"row":0}]}"#).placements.isEmpty, true,
                    "面板布局: 撤掉的设置格读到就丢掉")
        expectEqual(MenuBarPanelLayout.decode(#"{"grid":6,"version":2,"tiles":[{"id":"peek-notch","size":"small","col":0,"row":0}]}"#).placements.isEmpty, true,
                    "面板布局: 去掉的「临时展开灵动岛」读到就丢掉")
        expectEqual(MenuBarPanelLayout.decode(#"{"tiles":[{"id":"favorite","size":"small"}]}"#).contains(.like), false,
                    "面板布局: 早先存法里的 favorite 不会读成「喜欢」那一格")
        // 没有触控栏时编辑:拿掉「触控栏歌词」排,写回时原位还空着就放回去,被占了就不放。
        let noBar = MenuBarPanelLayout.default.without(.touchBar)
        expectEqual(noBar.contains(.touchBar), false, "面板布局: 编辑时拿掉用不了的格子")
        expectEqual(noBar.restoring(MenuBarPanelLayout.default.placement(of: .touchBar)), MenuBarPanelLayout.default, "面板布局: 原位空着,放回去")
        var occupied = noBar
        occupied.add(.translation, size: .small)
        expectEqual(occupied.placement(of: .translation)?.row == 4 && occupied.restoring(MenuBarPanelLayout.default.placement(of: .touchBar)) == occupied, true,
                    "面板布局: 原位被占了就不放回去")
        expectEqual(MenuBarPanelLayout(placements: []).addable { $0 != .touchBar }.contains(.touchBar), false, "面板布局: 没有触控栏时不进可添加")
        checkMenuBarPanelLayoutEditing()
        checkMenuBarPanelScroll()
        checkMenuBarPanelCard()

        // 源码契约:编辑时格子不接点按(拖动和角标归编辑那一层);「编辑」那一颗不受底栏显隐管;深链 quick=edit 进编辑;
        // 开面板回读一次喜欢 / 随机 / 循环。漏了不报错,只表现成拖不动、改完藏没了入口、或心的状态是旧的。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let panel = source("lyrimuse/MenuBar/MenuBarPanel.swift")
        let router = source("lyrimuse/Settings/DeepLinkRouter.swift")
        expectEqual(sourceHas(panel, "if !editing {\nTileMouseRouter("), true, "面板编辑: 编辑时不盖鼠标路由")
        expectEqual(sourceHas(panel, "nowPlayingTile(size)\n.allowsHitTesting(!editing)"), true, "面板编辑: 编辑时卡片不接点击,拖动和拉手归编辑那一层")
        expectEqual(sourceHas(panel, "updateLayout { $0.add(tile, size: .small) }"), true, "面板编辑: 「可添加」点一格按小号放进来")
        expectEqual(sourceHas(panel, "ForEach(p.tile.sizes, id: \\.self) { size in") && sourceHas(panel, "allowed: tile.sizes)"), true,
                    "面板编辑: 右键换档和拉手只给这一格有的档")
        expectEqual(sourceHas(panel, ".simultaneousGesture(gridResizeGesture)") && sourceHas(panel, "guard resizingTile == nil else { return }"), true,
                    "面板编辑: 换尺寸挂在整块网格上(挂在拉手上,格子换画法时手势被丢掉、一次只能换一档),拉的时候格子不跟着挪")
        expectEqual(sourceHas(panel, "AppSettings.shared.notchSecondaryLine = NotchQuickAction.nextSecondaryLine(after: AppSettings.shared.notchSecondaryLine)")
                    && sourceHas(panel, "if !LyricsWindowRemote.shared.isOpen { close() }\nLyricsWindowRemote.shared.togglePinned()")
                    && sourceHas(panel, "close()\nLyricsWindowRemote.shared.toggleFullScreen()"), true,
                    "面板格子: 副行读点下去那一刻的档位往后轮;置顶在窗口没开时、全屏一律先收面板(开窗、全屏都会激活 App)")
        let lyricsWindow = source("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(lyricsWindow, "func attach(_ window: NSWindow) {\nguard !ClosedWindowContent.isSettling(window) else { return }\nLyricsWindowRemote.shared.bind(self)")
                    && sourceHas(lyricsWindow, "if !LyricsWindowSession.requestForm(mini: false) { AppActions.shared.openLyricsWindow?() }"), true,
                    "面板格子: 歌词窗口每次 attach 都登记给面板;全屏时迷你先换完整尺寸")
        expectEqual(sourceHas(panel, "if event.isARepeat, [space, left, right].contains(event.keyCode) { return true }"), true,
                    "面板按键: 按住空格、← → 不连发(不然来回切播放 / 暂停、连跳几首)")
        expectEqual(sourceHas(panel, "playback.panelLayout.splittingUnavailable(available: tileAvailable).layout")
                    && sourceHas(panel, "MenuBarPanelLayout.edited(stored, hiddenFrom: hiddenFrom, available: tileAvailable, change)"), true,
                    "面板编辑: 此刻用不了的格子(没连 Last.fm 时的今日收听等)编辑时也拿掉,写回时放回原位(共用入口,见 checkMenuBarPanelLayoutEditing)")
        expectEqual(sourceHas(panel, "updateLayout(hiddenFrom: resizeStored) { $0 = resized }")
                    && sourceHas(panel, "resizeBase = editLayout\nresizeStored = AppSettings.shared.menuBarPanelLayout"), true,
                    "面板编辑: 拉拉手换尺寸时用不了的格子按开始拉那一刻的原位放回,中途压到过的缩回去还在")
        expectEqual(sourceHas(panel, "AppSettings.shared.menuBarPanelLayout = .default")
                    && !panel.contains("updateLayout { $0 = .default }"), true,
                    "面板编辑: 恢复默认直接写默认布局,不把用不了的格子放回去")
        expectEqual(sourceHas(panel, "draggingTile = nil\ndragBase = nil\ndragPreview = nil\ndragCell = []\nresizingTile = nil\nresizeBase = nil"), true,
                    "面板编辑: 进出编辑清掉拖动、换尺寸的中间状态")
        expectEqual(sourceHas(panel, "let items = playback.panelLayout.footer\n")
                    && sourceHas(panel, ".opacity(footerItemAvailable(item) && !MenuBarPanelDebugState.forcesUnavailable ? 1 : 0.45)"), true,
                    "面板编辑: 编辑页底栏画出存下的每一项,用不了的调淡,满不满按存下的项数")
        // 格子用不了时圆底、图标、名字各自乘透明度:名字是 `.primary`,玻璃里按加深混合画,整个内容 `.opacity` 在浅色下只压浅一个固定量(06 章决策 116)。
        let knobTile = sourceBody("private struct KnobTile: View {", in: panel)
        expectEqual([knobTile.contains(".opacity(enabled ? 1 : 0.4)"),
                     sourceHas(knobTile, ".foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.primary.opacity(layerOpacity)))"),
                     sourceHas(knobTile, ".foregroundStyle(enabled ? AnyShapeStyle(on ? Color.white : Color.secondary) : AnyShapeStyle((on ? Color.white : Color.secondary).opacity(layerOpacity)))"),
                     sourceHas(knobTile, ": AnyShapeStyle(Color(nsColor: .tertiarySystemFill))) .opacity(layerOpacity)"),
                     sourceHas(knobTile, "private var layerOpacity: Double { enabled ? 1 : Self.unavailableOpacity }")],
                    [false, true, true, true, true],
                    "面板格子: 用不了时名字、图标、圆底各自乘透明度,不在整格内容上写 .opacity")
        // 图标在上那几档按同一片里最高的名字统一留高,德语这类有的折两行、有的一行时图标和名字对齐(06 章决策 125)。
        expectEqual([sourceHas(knobTile, "Color.clear.preference(key: PanelTileTitleHeightPreference.self, value: proxy.size.height)"),
                     sourceHas(knobTile, ".frame(minHeight: titleHeight, alignment: .top)"),
                     sourceHas(sourceBody("private var knobGrid: some View {", in: panel), ".panelTileTitlesAligned()"),
                     sourceHas(sourceBody("private var editingSection: some View {", in: panel), ".panelTileTitlesAligned()"),
                     sourceHas(sourceBody("private var galleryBody: some View {", in: panel), ".panelTileTitlesAligned()")],
                    [true, true, true, true, true],
                    "面板格子: 名字报自己的高、按最高的留高;主网格、编辑页、「可添加」三处各统一一次")
        expectEqual(sourceHas(panel, "enabled: enabled && !MenuBarPanelDebugState.forcesUnavailable")
                    && sourceHas(panel, "let dimmed = full || MenuBarPanelDebugState.forcesUnavailable"), true,
                    "面板格子: debug/panel-look?unavailable=1 只改画法(格子、编辑页底栏、「可添加」底栏项)")
        expectEqual(sourceHas(source("lyrimuse/MenuBar/MenuBarPanelVolume.swift"), ".accessibilityAdjustableAction { direction in"), true,
                    "面板音量: 只在按着时写音量,辅助功能的增减单独接")
        let volumeTile = source("lyrimuse/MenuBar/MenuBarPanelVolume.swift")
        expectEqual(sourceHas(panel, "if event.type == .scrollWheel, PanelVolumeScrollAnchor.route(event, in: self) { return }")
                    && sourceHas(panel, ".background(PanelVolumeScrollAnchor(enabled: !editing && volume.volume != nil))"), true,
                    "面板音量滚动: 面板窗口先把滚动交给声音格,四档都垫锚;编辑时、设备调不了音量时不接")
        let handle = sourceBody("fileprivate func handle(_ event: NSEvent, at screenPoint: CGPoint) -> Bool {", in: volumeTile)
        expectEqual(sourceHas(handle, "guard bounds.contains(local) else { return false }\nguard enabled else {\nscroll.invalidate()\nreturn false\n}")
                    && sourceHas(handle, "VolumeMonitor.adjustSystemVolume(by: delta)")
                    && !handle.contains("setSystemVolume") && !handle.contains("model."), true,
                    "面板音量滚动: 只在落在格子上、接滚动时按增量写(经 adjustSystemVolume,记「自己调的」),不经滑杆的绑定")
        expectEqual(sourceHas(volumeTile, "if event.phase.isEmpty { return NotchScrollGesture.Phase.none }")
                    && !sourceHas(volumeTile, "if event.phase.isEmpty { return .none }"), true,
                    "面板音量滚动: 拆阶段返回可选型,没有阶段那一档写全类型名(裸 .none 是 nil,鼠标滚轮整个不认)")
        expectEqual(sourceHas(volumeTile, "override func hitTest(_ point: NSPoint) -> NSView? { nil }"), true,
                    "面板音量滚动: 锚视图不接点击,小号点按 / 长按、滑杆照常")
        let idleCard = source("lyrimuse/MenuBar/MenuBarPanelIdleCard.swift")
        expectEqual(sourceHas(panel, "if isIdleNoTrack {\nPanelIdleNowPlaying(wide: true, coverSide: Self.coverSide, openLyricsWindow: openLyricsWindowFromCard,\nopenPlayer: openIdlePlayer, transport: { transportRow }) {\nidleActionButton(prominent: true)")
                    && sourceHas(panel, "if isIdleNoTrack {\nPanelIdleNowPlaying(wide: false, coverSide: 48, openLyricsWindow: openLyricsWindowFromCard,\nopenPlayer: openIdlePlayer, transport: { compactTransportRow }) {\nidleActionButton()")
                    && sourceHas(idleCard, "@ObservedObject private var model = NotchIdleLastTrack.shared"), true,
                    "面板停播: 加宽、大号两档没有曲目时都画上次那首,数据跟灵动岛空闲面板同一份")
        expectEqual(sourceHas(idleCard, "transport()\n}\n.frame(maxWidth: .infinity, maxHeight: .infinity)\n}")
                    && sourceHas(panel, "private func playPauseOrResume() {\nPanelPlaybackKeys.playPauseOrResume(idleNoTrack: isIdleNoTrack)")
                    && sourceHas(panel, "static func playPauseOrResume(idleNoTrack: Bool) {\nif idleNoTrack {\nIdlePlaybackActions.resume(player: IdlePlaybackActions.player)")
                    && sourceHas(panel, "case space:\nlet c = PlaybackCoordinator.shared\nplayPauseOrResume(idleNoTrack: c.title.isEmpty && c.artist.isEmpty && !c.isCurrentTrackAdBreak)")
                    && sourceHas(panel, "controlButton(playback.isPlayingSmoothed ? \"pause.fill\" : \"play.fill\", size: 18, action: playPauseOrResume)")
                    && sourceHas(panel, "controlButton(playback.isPlayingSmoothed ? \"pause.fill\" : \"play.fill\", size: 16, action: playPauseOrResume)"), true,
                    "面板停播: 有上次那首时走带键就是播放时那一排,中间那颗和空格停播时都接着放上次那首")
        let playbackSource = source("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playbackSource, "if newIsPlayingNow, !newTitle.isEmpty, !adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack, recordsLastTrack,\n!PlaybackSimulation.isActive {\nlet now = Date()\nif snapshot.trackKey != lastPlayedAtWrite.key || now.timeIntervalSince(lastPlayedAtWrite.at) >= 60 {\nUserDefaults.standard.set(now.timeIntervalSince1970, forKey: \"np:lastTrackPlayedAt\")")
                    && sourceHas(playbackSource, "defaults.set(playedAt, forKey: \"np:lastTrackPlayedAt\")"), true,
                    "面板停播: 「上次播放」的时刻只在真在放时写(重启后认到暂停着的同一首不刷),晚到的广告确认一起撤回")
        expectEqual(sourceHas(panel, "if items.isEmpty { Spacer(minLength: 0) }\neditLayoutButton"), true,
                    "面板编辑: 「编辑」那一颗不跟着底栏显隐")
        expectEqual(sourceHas(panel, "if pendingUpdate != nil, !items.contains(.version) { items.append(.version) }"), true,
                    "面板编辑: 底栏里没有版本号,有新版本时升级提示照样出现")
        expectEqual(sourceHas(router, "editing: quick == \"edit\")"), true, "面板编辑: 深链 quick=edit 打开就进编辑")
        expectEqual(sourceHas(sourceBody("private var mainBody: some View {", in: panel), "PlaybackCoordinator.shared.refreshExtendedControls()\n"), true,
                    "面板走带: 开面板回读一次喜欢 / 随机 / 循环")
        expectEqual(sourceHas(panel, "if let favorited = playback.isFavorited, !playback.isCurrentTrackAdBreak {")
                    && sourceHas(panel, "if let mode = playback.playbackMode, playback.playbackModeOptions.contains(.shuffle) {")
                    && sourceHas(panel, "if let mode = playback.playbackMode, playback.playbackModeOptions.canRepeat {"), true,
                    "面板走带: 喜欢、随机、循环只在当前播放器有这回事时出现,广告时不给心")
        expectEqual(sourceHas(panel, "shuffleControl\n.frame(width: Self.transportSideWidth, alignment: .leading)")
                    && sourceHas(panel, "repeatControl\n.frame(width: Self.transportSideWidth, alignment: .trailing)"), true,
                    "面板走带: 左随机、右循环,两侧定宽,键藏起来时三个主键照样居中")
        expectEqual(sourceHas(panel, "Spacer(minLength: 0)\nfavoriteControl\n}\n.frame(height: Self.coverSide)"), true,
                    "面板走带: 喜欢在卡片右上角标下面,跟封面底边对齐")
        expectEqual(sourceHas(panel, "sideControl(favorited ? \"heart.fill\" : \"heart\", active: favorited, activeColor: .red,"), true,
                    "面板走带: 已喜欢的心是红色,不跟随机、循环用强调色")
    }

    // ---- 面板「声音」格滚动调音量(PanelVolumeScroll)、调一步之后的音量(SystemVolumeStep) ----
    do {
        let wheel = NotchScrollGesture.wheelStep, perPoint = NotchScrollGesture.volumePerPoint
        var s = S()
        expectEqual(s.feed(dx: 0, dy: 1, phase: .none, invertedFromDevice: false, preciseDeltas: false, pointerMoved: true), wheel,
                    "面板滚动: 鼠标滚轮往上一格调大 1/16")
        expectEqual(s.feed(dx: 0, dy: -3, phase: .none, invertedFromDevice: false, preciseDeltas: false, pointerMoved: true), -wheel,
                    "面板滚动: 滚轮一格就是一档,不按行数放大")
        expectEqual(s.feed(dx: 0, dy: -1, phase: .none, invertedFromDevice: true, preciseDeltas: false, pointerMoved: true), wheel,
                    "面板滚动: 开着自然滚动时按手指方向,往上仍是调大")
        expectEqual(s.feed(dx: 0, dy: 1, phase: .none, invertedFromDevice: false, preciseDeltas: false, pointerMoved: false), nil,
                    "面板滚动: 格子出现后指针没动过,滚轮不认")
        expectEqual(s.feed(dx: 0, dy: 2, phase: .none, invertedFromDevice: false, preciseDeltas: true, pointerMoved: true), 2 * perPoint,
                    "面板滚动: 平滑滚动的鼠标按位移调")
        expectEqual(s.feed(dx: 5, dy: 0, phase: .none, invertedFromDevice: false, preciseDeltas: false, pointerMoved: true), nil,
                    "面板滚动: 横着滚不调")
        // 触控板:从 began 起按位移连续调,小位移不攒阈值;指针没动过也认(手指放上去才开始)。
        var t = S()
        expectEqual(t.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true, preciseDeltas: true, pointerMoved: false), nil,
                    "面板滚动: 手指刚放上去不调")
        expectEqual(t.feed(dx: 0, dy: -2, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: false), nil,
                    "面板滚动: 没过认方向的距离先不调")
        expectEqual(t.feed(dx: 0, dy: -5, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: false), 5 * perPoint,
                    "面板滚动: 认成上下滑后按这一下的位移调")
        expectEqual(t.feed(dx: 0, dy: 1.5, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: false), -1.5 * perPoint,
                    "面板滚动: 往回滑一点点就调小一点点")
        expectEqual(t.feed(dx: 0, dy: -50, phase: .momentum, invertedFromDevice: true, preciseDeltas: true, pointerMoved: false), nil,
                    "面板滚动: 惯性余势不调")
        var h = S()
        _ = h.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true)
        let sideways = [h.feed(dx: -10, dy: 0, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true),
                        h.feed(dx: -60, dy: 0, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true),
                        h.feed(dx: 0, dy: -30, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true)]
        expectEqual(sideways, [nil, nil, nil], "面板滚动: 认成左右滑的那一次整段不调、也不切歌")
        var inv = S()
        _ = inv.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true)
        inv.invalidate()
        expectEqual(inv.feed(dx: 0, dy: -30, phase: .changed, invertedFromDevice: true, preciseDeltas: true, pointerMoved: true), nil,
                    "面板滚动: 中途作废(进了编辑)之后剩下的位移不调")
        expectEqual([S.pointerMoved(from: nil, to: CGPoint(x: 5, y: 5)),
                     S.pointerMoved(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5.3, y: 5.2)),
                     S.pointerMoved(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 6, y: 5))], [true, false, true],
                    "面板滚动: 指针挪开半个点以上才算动过,没记下出现位置按动过算")
        expectEqual([V.apply(current: 0.31, muted: false, delta: wheel).volume == 0.31 + wheel,
                     V.apply(current: 0.98, muted: false, delta: wheel).volume == 1,
                     V.apply(current: 0.02, muted: false, delta: -wheel).volume == 0,
                     V.apply(current: 0.5, muted: true, delta: wheel).unmute,
                     !V.apply(current: 0.5, muted: true, delta: -wheel).unmute,
                     V.apply(current: 0.5, muted: true, delta: -wheel).volume == 0.5 - wheel,
                     !V.apply(current: 0.5, muted: false, delta: wheel).unmute], [true, true, true, true, true, true, true],
                    "调一步音量: 落在 0...1 里;静音时调大顺手取消静音、按静音前的音量加,调小不碰静音")
    }
}
