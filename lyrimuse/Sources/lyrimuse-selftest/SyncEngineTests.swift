import LyrimuseCore
import Foundation

// 歌词同步引擎:当前行 / 滚动 / 填色 / 提前量 / 对唱分栏。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias G = GapDotsCurve
private typealias L = CompactLyricLead

@MainActor
func runSyncEngineTests() {
    checkSyncEngineAudit3()
    // ---- 分享卡片:能选哪几句、怎么选(LyricShareCard) ----
    do {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "[00:01.00]君に会えない\n[00:03.00]声を聞けば\n[00:05.00]Sun will shine\n[00:07.00]It's automatic\n[00:09.00]側にいるだけで\n",
                    lyricsTr: "[00:01.00]见不到你\n[00:05.00]阳光将会照耀\n", lyricsRoma: "", lyricsYRC: "")
        let all = engine.allLines(idPrefix: "s")
        let lines = LyricShareCard.lines(from: all)
        expectEqual(lines.count, 5, "分享卡片: 每句有正文的都能选")
        expectEqual(lines[0].translation, "见不到你", "分享卡片: 带着那一句的译文")
        expectEqual(lines[1].translation, nil, "分享卡片: 没有译文的句子是 nil,不是空串")
        let order = lines.map(\.id)
        var picked = LyricShareCard.initialSelection(lines: lines, allLineIDs: all.map(\.id), currentIndex: 2)
        expectEqual(picked, [order[2]], "分享卡片: 打开时选中歌词窗口当前那句")
        expectEqual(LyricShareCard.initialSelection(lines: lines, allLineIDs: all.map(\.id), currentIndex: nil), [order[0]],
                    "分享卡片: 还没唱到时选第一句")
        for id in [order[4], order[0], order[1]] { picked = LyricShareCard.toggled(picked, id, order: order) }
        expectEqual(picked, [order[0], order[1], order[2], order[4]], "分享卡片: 按先后排,不按点的顺序")
        expectEqual(LyricShareCard.toggled(picked, order[3], order: order), order,
                    "分享卡片: 不限句数,整首都能选")
        expectEqual([1, 4, 5, 8, 9, 40].map { LyricShareCard.fontSize(lineCount: $0) }, [31, 31, 26, 26, 22, 22],
                    "分享卡片: 句子越多字越小")
        expectEqual(LyricShareCard.toggled(picked, order[1], order: order), [order[0], order[2], order[4]],
                    "分享卡片: 再点一次取消")
        let actions = [(0, true), (0, false), (1, false), (2, true)].map { LyricShareCard.Actions(selectionCount: $0.0, imageIsCurrent: $0.1) }
        expectEqual(actions.map { [$0.canExport, $0.canShare] }, [[false, false], [false, false], [true, false], [true, true]],
                    "分享卡片: 一句没选时三颗按钮都变灰;分享另要图跟当前选择对得上")
        expectEqual(LyricShareCard.fileName(title: "AC/DC: Live", artist: "宇多田ヒカル"), "AC DC  Live - 宇多田ヒカル.png",
                    "分享卡片: 文件名去掉不能用的字符")
        let roma = LyricsSyncEngine()
        roma.load(lyrics: "[00:01.00]側にいるだけで\n[00:03.00]体中が熱く\n", lyricsTr: "",
                  lyricsRoma: "", lyricsYRC: "", romanizationScripts: [.japanese])
        let romaAll = roma.allLines(idPrefix: "r")
        let ruby = LyricShareCard.lines(from: romaAll) { roma.romanizationGroups(lineText: $0, timeMs: $1) }
        expectEqual(ruby.first?.rubyGroups?.map(\.text).joined(), "側にいるだけで", "分享卡片: 读音按字分组,拼起来是原句")
        expectEqual(ruby.first?.rubyGroups?.contains { $0.text.contains("側") && $0.romanization != nil }, true,
                    "分享卡片: 汉字那组带读音")
        let mismatched = LyricShareCard.lines(from: romaAll) { _, timeMs in
            [SyncedLyricWordGroup(id: 0, words: [SyncedLyricWord(text: "x", startMs: timeMs, durationMs: 1)], romanization: "x")]
        }
        expectEqual(mismatched.first?.rubyGroups == nil, true, "分享卡片: 分组拼不回原句就不用,读音整句放下面")
    }

    // ---- 间奏点(歌词窗口的 Apple Music 式「•••」) ----
    do {
        let engine = LyricsSyncEngine()
        // 逐字:前奏 8s(≥5s → 标);第一句唱到 9s、第二句 25s 开始(静默 16s ≥ 6s → 标);
        // 第二句唱到 26s、第三句 28s 开始(静默 2s → 不标)。
        let yrc = "[8000,1000](8000,500,0)aa (8500,500,0)bb \n"
            + "[25000,1000](25000,500,0)cc (25500,500,0)dd \n"
            + "[28000,1000](28000,500,0)ee (28500,500,0)ff \n"
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        expectEqual(engine.gapMarkers().map(\.index), [-1, 0],
                    "间奏点: 前奏 + 第一句后各一个,静默太短的不标")
        expectEqual(engine.activeGapIndex(atMs: 3000), -1, "间奏点: 前奏进行中")
        expectEqual(engine.activeGapIndex(atMs: 8200), nil, "间奏点: 唱着的时候不算间奏(词尾余量)")
        expectEqual(engine.activeGapIndex(atMs: 15000), 0, "间奏点: 第一句唱完后的静默段")
        expectEqual(engine.activeGapIndex(atMs: 24700), nil, "间奏点: 下一句开始前 leadMs 先熄灭")
        // 行级 LRC 不知道一行唱多久:两句起点差 ≥15s 才标(宁可漏合,别在普通句间闪点)。
        let engine2 = LyricsSyncEngine()
        let lrc = "[00:01.00]aa\n[00:13.00]bb\n[00:40.00]cc\n"
        engine2.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine2.gapMarkers().map(\.index), [1], "间奏点(LRC): 只有 ≥15s 的起点差才标")
    }

    // ---- 行级 LRC 的空时间戳行 = 上一句唱完 ----
    do {
        let lrc = "[00:01.00]aa\n[00:04.00]\n[00:13.00]bb\n[00:15.00]cc\n"
        expectEqual(LRCParser.parseEndMarks(lrc), [4000], "空戳行: 解析出时间")
        expectEqual(LRCParser.parse(lrc).map(\.text), ["aa", "bb", "cc"], "空戳行: 不算一句歌词")
        let both = LRCParser.parseWithEndMarks(lrc)
        expectEqual(both.lines, LRCParser.parse(lrc), "空戳行: 一次扫出来的句子跟单取的一样")
        expectEqual(both.endMarks, LRCParser.parseEndMarks(lrc), "空戳行: 一次扫出来的时间跟单取的一样")
        let engine = LyricsSyncEngine()
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        // 起点差只有 12s(不到行级的 15s 门槛),但知道第一句 4s 就唱完了:静默 9s ≥ 6s,按逐字的规则标。
        expectEqual(engine.gapMarkers().map(\.index), [0], "空戳行: 按真实结束判间奏")
        expectEqual(engine.activeGapIndex(atMs: 8000), 0, "空戳行: 间奏里不再算上一句")
        expectEqual(engine.activeGapIndex(atMs: 2000), nil, "空戳行: 唱着的时候不是间奏")
        // 没有空戳行的对照组:维持原来的保守判法。
        let plain = LyricsSyncEngine()
        plain.load(lyrics: "[00:01.00]aa\n[00:13.00]bb\n[00:15.00]cc\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(plain.gapMarkers(), [], "空戳行: 没有它时照旧按 15s 起点差")
    }

    // ---- 最后一句之后还有一段没有文字的内容(播客片尾广告) ----
    do {
        let yrc = "[1000,1000](1000,500,0)aa (1500,500,0)bb \n[3000,1000](3000,500,0)cc (3500,500,0)dd \n"
        func loaded(_ silent: Int?, words: Bool = true) -> LyricsSyncEngine {
            let e = LyricsSyncEngine()
            e.setLayoutBudget(LineLayoutBudget(key: "tail", main: .init(maxWidth: 400, measure: { CGFloat($0.count) * 10 })), for: .overlay)
            e.load(lyrics: "[00:01.00]aa bb\n[00:03.00]cc dd\n[00:04.00]\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: words ? yrc : "",
                   silentUntilMs: silent)
            return e
        }
        for words in [true, false] {
            let e = loaded(60_000, words: words), t = e.tickQuery(atMs: 30_000, trackEndMs: 60_000)
            expectEqual(e.gapMarkers().map(\.index), [1], "片尾空段: 歌词窗口最后一句后面标间奏点(逐字 \(words))")
            expectEqual([t.gapIndex == 1, t.rawGapWindow != nil, t.compactPlaceholder, e.surfaceTick(.overlay, atMs: 30_000, trackEndMs: 60_000).compactPlaceholder],
                        [true, true, true, true], "片尾空段: 各展示面都不再亮着最后一句(逐字 \(words))")
            expectEqual([e.tickQuery(atMs: 3500).gapIndex == nil, e.tickQuery(atMs: 3500).compactLine?.plainText?.hasPrefix("cc dd") == true], [true, true],
                        "片尾空段: 最后一句说着的时候照常亮(逐字 \(words))")
        }
        let song = loaded(nil), t = song.tickQuery(atMs: 30_000, trackEndMs: 60_000)
        expectEqual([song.gapMarkers().isEmpty, t.gapIndex == nil, !t.compactPlaceholder,
                     !song.surfaceTick(.overlay, atMs: 30_000, trackEndMs: 60_000).compactPlaceholder], [true, true, true, true],
                    "片尾空段: 没说有就照旧亮到结尾")
    }

    // ---- 起点相同的几行并成一行 ----
    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:01.00]aa\n[00:05.00]Romancipation\n[00:05.00]You'll never know\n[00:09.00]cc\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.allLines(idPrefix: "t").count, 3, "同起点: 行级两行并成一行")
        expectEqual(engine.activeLine(atMs: 6000)?.plainText, "Romancipation You'll never know",
                    "同起点: 并起来的那一行两截都在,中间补空格")
        let words = LyricsSyncEngine()
        let yrc = "[1000,800](1000,400,0)aa (1400,400,0)bb \n"
            + "[5000,0](5000,0,0)3D (5000,0,0)(alright)\n"
            + "[5000,1500](5000,500,0)You (5500,500,0)know\n"
            + "[9000,800](9000,400,0)cc (9400,400,0)dd \n"
        words.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        expectEqual(words.allLines(idPrefix: "t").count, 3, "同起点: 逐字两行并成一行")
        expectEqual(words.activeLine(atMs: 5600)?.words?.map(\.text).joined(), "3D (alright) You know",
                    "同起点: 逐字按原顺序接上,接缝补空格")
        expectEqual(LyricsSyncEngine.needsJoinSpace("你", "好"), false, "同起点: 汉字之间不补空格")
        expectEqual(LyricsSyncEngine.needsJoinSpace("a ", "b"), false, "同起点: 已有空白不补")
    }

    // ---- 不设门槛的间奏窗口(悬浮歌词兜底,rawActiveGapWindow / TickResolution.rawGapWindow) ----
    do {
        // 前奏 2s(< minIntroMs 5000)、句间静默两处都是 3s(< minGapMs 6000)——门槛版
        // 一处都不标,但 `currentLine` 在前奏这段确实是 nil(还没到第一句,没有"沿用上一行"
        // 这条退路),悬浮歌词的兜底必须不看门槛也能拿到窗口,否则就是这次要修的
        // 「有时候还是能看到♪」(短前奏 / 短间奏比 ≥5s/≥6s 的场景常见得多)。
        let yrc = "[2000,1000](2000,500,0)aa (2500,500,0)bb \n"
            + "[6000,1000](6000,500,0)cc (6500,500,0)dd \n"
            + "[10000,1000](10000,500,0)ee (10500,500,0)ff \n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        expectEqual(engine.gapMarkers(), [], "间奏窗口(不设门槛): 门槛版确认三段都不达标,对照组")
        expectEqual(engine.activeGapIndex(atMs: 1000), nil, "间奏窗口(不设门槛): 门槛版前奏不算间奏")
        expectEqual(engine.activeGapIndex(atMs: 4500), nil, "间奏窗口(不设门槛): 门槛版句间静默(3s)不算间奏")
        expectEqual(engine.rawActiveGapWindow(atMs: 1000), LyricsGapWindow(startMs: 0, endMs: 2000),
                    "间奏窗口(不设门槛): 前奏哪怕不到 5s,兜底也要能拿到窗口(0~第一句开始,不扣 leadMs)")
        expectEqual(engine.rawActiveGapWindow(atMs: 500)?.startMs, 0, "间奏窗口(不设门槛): 前奏窗口起点是 0")
        expectEqual(engine.rawActiveGapWindow(atMs: 4500), LyricsGapWindow(startMs: 4200, endMs: 6000),
                    "间奏窗口(不设门槛): 第一句后 3s 静默哪怕不到 6s,兜底也要能拿到窗口(词尾+1200 ~ 下一句开始,不扣 leadMs)")
        expectEqual(engine.rawActiveGapWindow(atMs: 8500), LyricsGapWindow(startMs: 8200, endMs: 10000),
                    "间奏窗口(不设门槛): 第二句后同样 3s 静默也一样")
        expectEqual(engine.rawActiveGapWindow(atMs: 2200), nil, "间奏窗口(不设门槛): 正在唱的时候仍然不算(词尾余量)")
        // 窗口尾部必须顶到下一句真正开始那一刻,跟 currentLine 变回非 nil 的时刻严丝合缝:
        // 下一句开始前一瞬间(5900)窗口仍要开着,不能提前关掉——提前关掉就会在"点熄灭"和
        // "下一句出现"之间空出一段静默,退回静态「♪」。
        expectEqual(engine.rawActiveGapWindow(atMs: 5900), LyricsGapWindow(startMs: 4200, endMs: 6000),
                    "间奏窗口(不设门槛): 窗口一直开到下一句开始前一刻,不提前熄灭")
        expectEqual(engine.rawActiveGapWindow(atMs: 6000), nil,
                    "间奏窗口(不设门槛): 下一句真正开始那一刻窗口关闭,此时 currentLine 已经非 nil,衔接不留缝")
        // 跟 tickQuery 的 rawGapWindow 字段必须同源,不能两条各算各的。
        expectEqual(engine.tickQuery(atMs: 1000).rawGapWindow, engine.rawActiveGapWindow(atMs: 1000),
                    "间奏窗口(不设门槛): tickQuery.rawGapWindow 与独立入口一致(前奏)")
        expectEqual(engine.tickQuery(atMs: 4500).rawGapWindow, engine.rawActiveGapWindow(atMs: 4500),
                    "间奏窗口(不设门槛): tickQuery.rawGapWindow 与独立入口一致(句间)")
        // 门槛版(歌词窗口用)的 leadMs 熄灭余量只在 applyMinimumDuration=true 生效,不受这条
        // 不设门槛路径的影响;门槛版本身的"下一句开始前 leadMs 先熄灭"由上一个测试块
        // (8s 前奏那份 fixture)的 activeGapIndex(atMs: 24700) 覆盖。
        expectEqual(engine.gapWindow(after: -1, applyMinimumDuration: false)?.end, 2000,
                    "间奏窗口: applyMinimumDuration=false 时前奏窗口不扣 leadMs")
    }

    // ---- 够格的间奏(LyricsGapWindow.isMarked):悬浮歌词在句间空档里换不换成「•••」 ----
    do {
        // 第一句唱完(3000)到第二句(12000)静默 9s,够格;第二句唱完(13000)到第三句(16000)只有 3s。
        let yrc = "[2000,1000](2000,500,0)aa (2500,500,0)bb \n"
            + "[12000,1000](12000,500,0)cc (12500,500,0)dd \n"
            + "[16000,1000](16000,500,0)ee (16500,500,0)ff \n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        let markers = engine.gapMarkers()
        let long = engine.rawActiveGapWindow(atMs: 8000)
        expectEqual(long?.isMarked(in: markers), true, "够格间奏: 9s 静默的原始窗口认得出门槛版标记")
        expectEqual(engine.tickQuery(atMs: 8000).index, 0, "够格间奏: 引擎在间奏里仍把上一句当当前行(悬浮歌词自己换)")
        // 门槛版终点提前熄灭,原始窗口一直开到下一句开始 —— 熄灭余量那段里也得认得出。
        expectEqual(engine.rawActiveGapWindow(atMs: 11950)?.isMarked(in: markers), true, "够格间奏: 下一句开始前一刻仍算")
        expectEqual(engine.rawActiveGapWindow(atMs: 14500)?.isMarked(in: markers), false, "够格间奏: 3s 的句间停顿不算")
        expectEqual(engine.rawActiveGapWindow(atMs: 2500), nil, "够格间奏: 正在唱时没有窗口")
    }

    // ---- 一行歌词的显示窗口(LyricDisplayWindow):按时长配速的滚动都读它 ----
    do {
        let W = LyricDisplayWindow.self
        let starts = [1_000, 4_000, 9_500]
        expectEqual(W.of(index: 0, starts: starts, trackDurationMs: 60_000), W.init(startMs: 1_000, dwellMs: 3_000),
                    "显示窗口: 本句时间戳到下一句时间戳")
        expectEqual(W.of(index: 2, starts: starts, trackDurationMs: 12_000), W.init(startMs: 9_500, dwellMs: 2_500),
                    "显示窗口: 最后一句用曲长兜底")
        expectEqual(W.of(index: 2, starts: starts, trackDurationMs: nil), W.init(startMs: 9_500, dwellMs: nil),
                    "显示窗口: 最后一句不知道曲长时时长为 nil(起点照给)")
        expectEqual(W.of(index: 2, starts: starts, trackDurationMs: 9_000)?.dwellMs, nil,
                    "显示窗口: 曲长早于最后一句的时间戳不给负数")
        expectEqual(W.of(index: 0, starts: [1_000, 1_000], trackDurationMs: nil)?.dwellMs, nil,
                    "显示窗口: 时间戳重复不给 0")
        expectEqual(W.of(index: 0, starts: [2_000, 1_500], trackDurationMs: nil)?.dwellMs, nil,
                    "显示窗口: 时间戳乱序不给负数")
        expectEqual(W.of(index: 0, starts: [1_000, 1_050], trackDurationMs: nil)?.dwellMs, nil,
                    "显示窗口: 窗口不超过 50ms 当算不出来")
        expectEqual(W.of(index: 0, starts: [1_000, 1_051], trackDurationMs: nil)?.dwellMs, 51,
                    "显示窗口: 超过 50ms 就给")
        expectEqual(W.of(index: nil, starts: starts, trackDurationMs: 60_000) == nil, true, "显示窗口: 没有当前行")
        expectEqual(W.of(index: 3, starts: starts, trackDurationMs: 60_000) == nil, true, "显示窗口: 下标越界")
        expectEqual(W.of(index: 0, starts: [Int](), trackDurationMs: 60_000) == nil, true, "显示窗口: 没有歌词")
    }

    // ---- 前奏/间奏「•••」下方那句的罗马音/译文(TickResolution.nextRomanization/nextTranslation) ----
    do {
        // 同上一块的时间轴(前奏 2s、句间静默两处各 3s),每句都配一条罗马音/译文,时间戳
        // 跟 YRC 对齐——验的是"line 为 nil 时那句该有的罗马音/译文,跟它变成当前行时
        // allLines 里的罗马音/译文逐字一致",不是另一套简化规则。
        // 占位歌词用希腊字母:拉丁字母的行本来就不标罗马音(见 Romanizer.needsRomanization),写成
        // aa / bb 的话这里验的就成了"没有罗马音"。
        let yrc = "[2000,1000](2000,500,0)αα (2500,500,0)ββ \n"
            + "[6000,1000](6000,500,0)γγ (6500,500,0)δδ \n"
            + "[10000,1000](10000,500,0)εε (10500,500,0)ζζ \n"
        let roma = "[00:02.00]roma-aa-bb\n[00:06.00]roma-cc-dd\n[00:10.00]roma-ee-ff\n"
        let tr = "[00:02.00]tr-aa-bb\n[00:06.00]tr-cc-dd\n[00:10.00]tr-ee-ff\n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: tr, lyricsRoma: roma, lyricsYRC: yrc)
        expectEqual(engine.tickQuery(atMs: 1000).nextRomanization, "roma-aa-bb",
                    "下一行罗马音: 前奏期间(还没到第一句)就该拿到第一句的罗马音")
        expectEqual(engine.tickQuery(atMs: 1000).nextTranslation, "tr-aa-bb",
                    "下一行译文: 前奏期间(还没到第一句)就该拿到第一句的译文")
        expectEqual(engine.tickQuery(atMs: 4500).nextRomanization, "roma-cc-dd",
                    "下一行罗马音: 句间静默里指向下一句的罗马音")
        expectEqual(engine.tickQuery(atMs: 4500).nextTranslation, "tr-cc-dd",
                    "下一行译文: 句间静默里指向下一句的译文")
        // 跟这句变成当前行之后 allLines 里的值必须逐字一致——不是简化版,是同一份数据。
        let lines = engine.allLines(idPrefix: "t")
        expectEqual(engine.tickQuery(atMs: 4500).nextRomanization, lines[1].line.romanization,
                    "下一行罗马音: 与这句变成当前行后 allLines 里的值一致")
        expectEqual(engine.tickQuery(atMs: 4500).nextTranslation, lines[1].line.translation,
                    "下一行译文: 与这句变成当前行后 allLines 里的值一致")
    }

    // ---- 滚动先于染色(歌词窗口 AM 式提前滚动,tickQuery.scrollIndex) ----
    do {
        // 同上面间奏点块的时间轴:前奏 8s(标 -1、窗口熄于 7200);第一句 8~9s 唱完,
        // 第二句 25s 开始(长间奏,标 0、窗口 10200~24200);第二句 25~26s 唱完,
        // 第三句 28s 开始(短间隙 2s,不标)。
        let engine = LyricsSyncEngine()
        let yrc = "[8000,1000](8000,500,0)aa (8500,500,0)bb \n"
            + "[25000,1000](25000,500,0)cc (25500,500,0)dd \n"
            + "[28000,1000](28000,500,0)ee (28500,500,0)ff \n"
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        expectEqual(engine.tickQuery(atMs: 3000).scrollIndex, nil, "提前滚动: 前奏「•••」亮着时还不滚第一句")
        expectEqual(engine.tickQuery(atMs: 7500).scrollIndex, 0, "提前滚动: 前奏收尾 leadMs 先把第一句挪到常规锚位")
        expectEqual(engine.tickQuery(atMs: 8500).scrollIndex, 0, "提前滚动: 唱着的时候滚动锚=当前行")
        expectEqual(engine.tickQuery(atMs: 15000).scrollIndex, 0, "提前滚动: 长间奏点亮期间滚动停在「•••」,锚不动")
        expectEqual(engine.tickQuery(atMs: 24500).scrollIndex, 1, "提前滚动: 长间奏收尾 leadMs 先滚向下一句")
        expectEqual(engine.tickQuery(atMs: 25500).scrollIndex, 1, "提前滚动: 第二句唱着时锚=第二句")
        expectEqual(engine.tickQuery(atMs: 26500).scrollIndex, 2, "提前滚动: 短间隙里一唱完就滚向下一句")
        expectEqual(engine.tickQuery(atMs: 26500).index, 1, "提前滚动: 同一时刻染色下标还停在唱完的那行")
        expectEqual(engine.tickQuery(atMs: 28500).scrollIndex, 2, "提前滚动: 最后一行没有下一句,锚=当前行")
        // 行级 LRC 不知道一行唱到几点,短间隙不抢跑(两个下标恒等,行为与改动前一致)。
        let engine2 = LyricsSyncEngine()
        let lrc = "[00:01.00]aa\n[00:05.00]bb\n"
        engine2.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine2.tickQuery(atMs: 3000).scrollIndex, 0, "提前滚动(LRC): 行级不知道唱完时刻,不抢跑")
        expectEqual(engine2.tickQuery(atMs: 3000).index, 0, "提前滚动(LRC): 两个下标一致")
    }

    // ---- 背景人声(引擎 lyrics_bg):按行头挂到主句下面,这一行唱到背景人声唱完 ----
    do {
        // 照《Leave The Door Open》的形状:主句 13719~14301 唱完,背景人声 14457~15143 才开口,
        // 下一句 15253 开始。第三行的背景人声行头对不上任何主句,不挂。
        let engine = LyricsSyncEngine()
        let yrc = "[13719,582](13719,144,0)What(13863,176,0) you(14039,262,0) doing?\n"
            + "[15253,680](15253,300,0)Where(15553,380,0) at?\n"
        let bg = "[13719,582](14457,218,0)(What(14675,205,0) you(14880,263,0) doing?)\n"
            + "[40000,500](40100,300,0)(stray)\n"
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lyricsBG: bg)
        let lines = engine.allLines(idPrefix: "t")
        expectEqual(lines[0].line.backgroundWords?.map(\.text), ["(What", " you", " doing?)"],
                    "背景人声: 按行头挂到所属主句")
        expectEqual(lines[0].line.backgroundWords?.first?.startMs, 14457, "背景人声: 词带自己的时间")
        expectEqual(lines[1].line.backgroundWords == nil, true, "背景人声: 行头对不上的不挂")
        expectEqual(engine.activeLine(atMs: 14000)?.backgroundWords?.count, 3, "背景人声: 当前行也带着")
        expectEqual(engine.tickQuery(atMs: 14600).scrollIndex, 0, "背景人声: 主句唱完、背景人声还在唱,不换行")
        expectEqual(engine.tickQuery(atMs: 15200).scrollIndex, 1, "背景人声: 背景人声唱完才滚向下一句")
        expectEqual(lines[0].line.lineLevel.backgroundWords == nil, true, "背景人声: 整行形态不带背景人声")

        let plain = LyricsSyncEngine()
        plain.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        expectEqual(plain.tickQuery(atMs: 14600).scrollIndex, 1, "背景人声: 没有背景人声时照旧一唱完就滚")
    }

    // ---- 背景人声的读音:按去掉首尾括号的文字现算,不取源自带那份(那份按主句时间挂);跟主句同一套开关 ----
    do {
        let yrc = "[1000,800](1000,800,0)사랑해\n[3000,800](3000,800,0)Hold me\n[5000,800](5000,800,0)君が好き\n"
        let bg = "[1000,800](1900,400,0)(사랑해)\n[3000,800](3900,400,0)(oh yeah)\n[5000,800](5900,400,0)(ずっと)\n"
        let roma = "[00:01.00]sa rang hae\n[00:05.00]kimi ga suki\n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: roma, lyricsYRC: yrc, lyricsBG: bg,
                    romanizationScripts: [.korean, .japanese])
        let lines = engine.allLines(idPrefix: "r")
        let korean = Romanizer.lineReading("사랑해", songLooksJapanese: false, segments: [])
        expectEqual(korean != nil && lines[0].line.backgroundRomanization == korean, true, "背景人声读音: 谚文现算")
        expectEqual(lines[0].line.romanization, "sa rang hae", "背景人声读音: 主句照旧用源自带那份")
        expectEqual(lines[1].line.backgroundRomanization == nil, true, "背景人声读音: 拉丁字母不标")
        expectEqual(lines[2].line.backgroundRomanization?.contains("zutto"), true, "背景人声读音: 假名出罗马字")
        expectEqual(MiniLyricsSelection.lineLevelKeepingBackground(lines[0].line).backgroundRomanization, korean,
                    "背景人声读音: 压成整行时跟背景人声一起留着")

        let off = LyricsSyncEngine()
        off.load(lyrics: "", lyricsTr: "", lyricsRoma: roma, lyricsYRC: yrc, lyricsBG: bg, romanizationScripts: [.japanese])
        expectEqual(off.allLines(idPrefix: "o")[0].line.backgroundRomanization == nil, true, "背景人声读音: 关了韩文罗马音不标")

        let kana = LyricsSyncEngine()
        kana.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lyricsBG: bg,
                  romanizationScripts: [.korean, .japanese], japaneseReading: .kana)
        expectEqual(kana.allLines(idPrefix: "k")[2].line.backgroundRomanization == nil, true,
                    "背景人声读音: 读音选假名时全是假名的那行不再抄一遍")
    }

    // ---- 两行同时在唱(对唱重叠):歌词窗口一起点亮,单行展示面照旧按下一行起点换行 ----
    do {
        // 第一句声明行长 2600,末字 3000 才开口,比第二句的起点 2000 晚 1 秒:真重叠(《于是》的形状)。
        let engine = LyricsSyncEngine()
        let yrc = "[1000,2600](1000,500,0)a1 (1500,500,0)a2 (3000,500,0)a3\n"
            + "[2000,1500](2000,700,0)b1 (2700,800,0)b2\n"
            + "[5000,1000](5000,1000,0)c\n"
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        let lines = engine.allLines(idPrefix: "d")
        expectEqual(lines[0].line.words?.map(\.startMs), [1000, 1500, 3000], "重叠: 歌词窗口保留越过下一行的词的真实时间")
        expectEqual(engine.windowLineWords(at: 0)?.last?.durationMs, 500, "重叠: 窗口版末字不压")
        expectEqual(engine.activeLine(atMs: 1500)?.words?.count, 1, "重叠: 单行展示面照旧退化成匀速扫过")
        expectEqual(engine.tickQuery(atMs: 2500).index, 1, "重叠: 当前行按起点换到第二句")
        expectEqual(engine.tickQuery(atMs: 2500).overlappingIndices, [0], "重叠: 第一句还没唱完,一起点亮")
        expectEqual(engine.tickQuery(atMs: 3600).overlappingIndices, [], "重叠: 第一句唱完就熄")
        expectEqual(engine.tickQuery(atMs: 1500).overlappingIndices, [], "重叠: 第一句自己是当前行时不算重叠")

        // 各家给末字加的一截尾巴(越界 300ms、没有声明行长盖住):不算重叠,照旧压末字。
        let tail = LyricsSyncEngine()
        tail.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                  lyricsYRC: "[1000,1000](1000,500,0)x (1500,800,0)y\n[2000,1000](2000,1000,0)z\n")
        expectEqual(tail.tickQuery(atMs: 2100).overlappingIndices, [], "重叠: 300ms 的尾巴不算重叠")
        expectEqual(tail.windowLineWords(at: 0).map { $0.last!.startMs + $0.last!.durationMs }.map { $0 <= 2000 }, true,
                    "重叠: 尾巴照旧压到换行之前")

        // 背景人声唱进下一句 ≥100ms:真重叠。
        let bg = LyricsSyncEngine()
        bg.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                lyricsYRC: "[1000,900](1000,900,0)p\n[2000,1000](2000,1000,0)q\n",
                lyricsBG: "[1000,900](1500,700,0)(oh)\n")
        expectEqual(bg.tickQuery(atMs: 2100).overlappingIndices, [0], "重叠: 背景人声唱进下一句也一起点亮")
        expectEqual(bg.tickQuery(atMs: 2250).overlappingIndices, [], "重叠: 背景人声唱完就熄")
    }

    // ---- 单行展示面按宽度重新断句:长句拆开、短句合并,各展示面按自己的宽度,歌词窗口不变 ----
    do {
        // 量宽:每个字符 10pt,期望值可以手算。
        let measure: (String) -> CGFloat = { CGFloat($0.count) * 10 }
        func budget(_ width: CGFloat) -> LineLayoutBudget {
            LineLayoutBudget(key: width, maxWidth: width, measure: measure)
        }
        // 《Wanna Be Startin' Somethin'》1:10 那一段:整句后面跟一句很短的「Yeah yeah」,最后一句是长句。
        let yrc = "[69920,1900](69920,1900,0)You got to be startin' somethin'\n"
            + "[71860,1400](71860,1400,0)It's too high to get over\n"
            + "[73260,600](73260,600,0)Yeah yeah\n"
            + "[73890,1300](73890,1300,0)Too low to get under\n"
            + "[75160,600](75160,600,0)Yeah yeah\n"
            + "[75780,3000](75780,1000,0)You're stuck, (76780,1000,0)in the middle (77780,1000,0)of it all\n"
            + "[80000,2000](80000,2000,0)yes\n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .all)
        engine.setLayoutBudget(budget(400), for: .overlay)
        engine.setLayoutBudget(budget(300), for: .menuBar)

        expectEqual(engine.surfaceTick(.overlay, atMs: 70500).line?.plainText, "You got to be startin' somethin'",
                    "按宽度断句: 两句完整的句子不往一起粘")
        expectEqual(engine.surfaceTick(.overlay, atMs: 72000).line?.plainText, "It's too high to get over Yeah yeah",
                    "按宽度断句: 很短的一句接在前一句后面")
        expectEqual(engine.surfaceTick(.overlay, atMs: 73500).line, engine.surfaceTick(.overlay, atMs: 72000).line,
                    "按宽度断句: 唱到合成句的后半截还是同一句")
        expectEqual(engine.surfaceTick(.menuBar, atMs: 72000).line?.plainText, "It's too high to get over",
                    "按宽度断句: 窄的展示面放不下就不合并")
        let long = engine.surfaceTick(.overlay, atMs: 76000)
        expectEqual(long.line?.plainText, "You're stuck, in the middle of it all", "按宽度断句: 放得下的长句不拆")
        let narrowFirst = engine.surfaceTick(.menuBar, atMs: 76000)
        expectEqual(narrowFirst.line?.plainText, "You're stuck,", "按宽度断句: 放不下的长句拆开,优先断在标点后面")
        expectEqual(narrowFirst.nextText, "in the middle of it all", "按宽度断句: 拆开的后半句是下一段")
        expectEqual(engine.surfaceTick(.menuBar, atMs: 77000).line?.words?.first?.startMs, 76780,
                    "按宽度断句: 后半句按它自己的词时间开始")
        expectEqual(engine.tickQuery(atMs: 76000).line?.plainText, "You're stuck, in the middle of it all",
                    "按宽度断句: 逐行结果不受影响")
        expectEqual(engine.allLines(idPrefix: "s").count, 7, "按宽度断句: 歌词窗口仍然一句一行")
        expectEqual(engine.surfaceTick(.notch, atMs: 72000).line?.plainText, "It's too high to get over",
                    "按宽度断句: 还没报宽度的展示面一句一句换")

        let off = LyricsSyncEngine()
        off.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        off.setLayoutBudget(budget(300), for: .menuBar)
        expectEqual(off.surfaceTick(.menuBar, atMs: 76000).line?.plainText, "You're stuck, in the middle of it all",
                    "按宽度断句: 开关关着时不拆也不合并")

        // 两个开关各管一件事:只拆时短句照旧一句一句换,只并时放不下的长句原样一段。
        let splitOnly = LyricsSyncEngine()
        splitOnly.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc,
                       lineBreaks: .init(splitsLongLines: true))
        splitOnly.setLayoutBudget(budget(300), for: .menuBar)
        splitOnly.setLayoutBudget(budget(400), for: .overlay)
        expectEqual(splitOnly.surfaceTick(.menuBar, atMs: 76000).line?.plainText, "You're stuck,",
                    "按宽度断句: 只开拆长句时照样拆")
        expectEqual(splitOnly.surfaceTick(.overlay, atMs: 72000).line?.plainText, "It's too high to get over",
                    "按宽度断句: 只开拆长句时不合并短句")
        let mergeOnly = LyricsSyncEngine()
        mergeOnly.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc,
                       lineBreaks: .init(mergesShortLines: true))
        mergeOnly.setLayoutBudget(budget(300), for: .menuBar)
        mergeOnly.setLayoutBudget(budget(400), for: .overlay)
        expectEqual(mergeOnly.surfaceTick(.overlay, atMs: 72000).line?.plainText, "It's too high to get over Yeah yeah",
                    "按宽度断句: 只开并短句时照样合并")
        expectEqual(mergeOnly.surfaceTick(.menuBar, atMs: 76000).line?.plainText, "You're stuck, in the middle of it all",
                    "按宽度断句: 只开并短句时放不下的长句原样一段")

        // 只有逐行时间的歌:放不下也拆,每段几点开唱按它前面文字的宽度估。
        let lrcEngine = LyricsSyncEngine()
        lrcEngine.load(lyrics: "[00:10.00]It's a very long line that does not fit\n[00:14.00]ok\n[00:20.00]yes\n",
                       lyricsTr: "", lyricsRoma: "", lyricsYRC: "", lineBreaks: .all)
        lrcEngine.setLayoutBudget(budget(150), for: .overlay)
        let lrcFirst = lrcEngine.surfaceTick(.overlay, atMs: 10100)
        expectEqual(lrcFirst.line?.plainText, "It's a very", "按宽度断句: 逐行歌词的长句也拆")
        expectEqual(lrcFirst.line?.words == nil, true, "按宽度断句: 估出来的时间不拿去填色")
        expectEqual(lrcFirst.nextText, "long line that", "按宽度断句: 逐行长句拆出来的下一段")
        let lrcSecond = lrcEngine.surfaceTick(.overlay, atMs: 12400)
        expectEqual(lrcSecond.line?.plainText, "long line that", "按宽度断句: 估时到点换到后一段")
        expectEqual(lrcEngine.surfaceTick(.overlay, atMs: 11000).line?.plainText, "It's a very",
                    "按宽度断句: 估时之前还是前一段")

        // 译文 / 罗马音 / 下一句也要放得下:主行放得下、译文放不下时照样拆,译文按段摊开。
        let trEngine = LyricsSyncEngine()
        trEngine.load(lyrics: "", lyricsTr: "[00:01.00]这一句的译文特别特别长长长长\n",
                      lyricsRoma: "",
                      lyricsYRC: "[1000,2000](1000,1000,0)short (2000,1000,0)line\n[5000,1000](5000,1000,0)x\n",
                      lineBreaks: .all)
        trEngine.setLayoutBudget(LineLayoutBudget(
            key: "tr", main: .init(maxWidth: 100, measure: measure),
            translation: .init(maxWidth: 100, measure: measure)), for: .overlay)
        let trFirst = trEngine.surfaceTick(.overlay, atMs: 1100)
        expectEqual(trFirst.line?.plainText, "short", "按宽度断句: 译文放不下时主行也跟着拆")
        expectEqual(trFirst.line?.translation, "这一句的译文特别", "按宽度断句: 译文切成放得下的几截(按词界)")
        expectEqual(trEngine.surfaceTick(.overlay, atMs: 2100).line?.translation, "特别长长长长",
                    "按宽度断句: 后一段显示译文的后一截")

        // 一个词比整行还宽:按字硬切,时间按字数平分。
        let wideEngine = LyricsSyncEngine()
        wideEngine.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                        lyricsYRC: "[1000,2000](1000,2000,0)Supercalifragilistic\n[4000,500](4000,500,0)x\n",
                        lineBreaks: .all)
        wideEngine.setLayoutBudget(budget(100), for: .menuBar)
        let wideFirst = wideEngine.surfaceTick(.menuBar, atMs: 1000).line?.plainText ?? ""
        expectEqual(wideFirst.count <= 10 && !wideFirst.isEmpty, true, "按宽度断句: 比整行还宽的词按字切开")

        // 整句只标成一个词又放不下(跟下一句真重叠的行在单行展示面上就是这样):按字切开以后句里的空格照常能断,
        // 不把一个词拆到两段。
        let oneWordText = "Every hero dreams of chivalry"
        let oneWordLine = LyricsSegmenter.Line(
            startMs: 1000, nextStartMs: 5000, text: oneWordText,
            words: [SyncedLyricWord(text: oneWordText, startMs: 1000, durationMs: 3000)],
            side: nil, sungEndMs: 4000, mergeable: true, gapAfter: false)
        expectEqual(LyricsSegmenter.segments([oneWordLine], budget: budget(200)).compactMap { $0.part?.text },
                    ["Every hero dreams", "of chivalry"], "按宽度断句: 整句一个词按字切开时只断在词与词之间")

        // 主行放得下、只是译文放不下:能断的地方断不开就截断译文,不为了摊译文把一个词拆成几段。
        let shortWord = LyricsSyncEngine()
        shortWord.load(lyrics: "", lyricsTr: "[00:01.00]这是一句特别特别长的译文\n", lyricsRoma: "",
                       lyricsYRC: "[1000,1000](1000,1000,0)Oh\n[5000,500](5000,500,0)x\n", lineBreaks: .all)
        shortWord.setLayoutBudget(LineLayoutBudget(
            key: "short", main: .init(maxWidth: 60, measure: measure),
            translation: .init(maxWidth: 60, measure: measure)), for: .overlay)
        let shortLine = shortWord.surfaceTick(.overlay, atMs: 1500).line
        expectEqual(shortLine?.plainText, "Oh", "按宽度断句: 主行放得下时不为译文拆词")
        expectEqual(shortLine?.translation, "这是一句特…", "按宽度断句: 断不开就截断译文")

        // 对唱行跟普通行同宽:断句预算不按声部让宽。
        let duetWords = [SyncedLyricWord(text: "abcdef ", startMs: 1000, durationMs: 1000),
                         SyncedLyricWord(text: "ghij", startMs: 2000, durationMs: 1000)]
        func duetLine(_ side: LyricDuet.Side?) -> [LyricsSegmenter.Line] {
            [LyricsSegmenter.Line(startMs: 1000, nextStartMs: 5000, text: "abcdef ghij", words: duetWords,
                                  side: side, sungEndMs: 3000, mergeable: true, gapAfter: false),
             LyricsSegmenter.Line(startMs: 5000, text: "x", words: [SyncedLyricWord(text: "x", startMs: 5000, durationMs: 500)],
                                  side: side, sungEndMs: 5500, mergeable: true, gapAfter: false)]
        }
        let duetBudget = LineLayoutBudget(key: "duet", main: .init(maxWidth: 115, measure: measure))
        for side: LyricDuet.Side? in [nil, .leading, .trailing, .center] {
            expectEqual(LyricsSegmenter.segments(duetLine(side), budget: duetBudget).count, 2,
                        "按宽度断句: 对唱行跟普通行同宽,放得下就不拆(side=\(String(describing: side)))")
        }

        // 主行宽(断句判「放不放得下」和悬浮歌词算对唱留白共用):逐词相加与整串取大,逐词读音按组量。
        let kerned: (String) -> CGFloat = { CGFloat($0.count) * 10 - ($0.count >= 6 ? 6 : 0) }
        let twoWords = [SyncedLyricWord(text: "abc", startMs: 0, durationMs: 100),
                        SyncedLyricWord(text: "def", startMs: 100, durationMs: 100)]
        expectEqual(LyricsSegmenter.mainWidth(words: twoWords, groups: nil, text: "abcdef", measure: kerned,
                                              wordRomanization: nil), 60,
                    "主行宽: 逐词相加比整串宽时取逐词")
        expectEqual(LyricsSegmenter.mainWidth(words: nil, groups: nil, text: "abcdef", measure: kerned,
                                              wordRomanization: nil), 54,
                    "主行宽: 没有逐词时按整串")
        let readingGroups = [SyncedLyricWordGroup(id: 0, words: [twoWords[0]], romanization: "xxxxxxxx"),
                             SyncedLyricWordGroup(id: 1, words: [twoWords[1]], romanization: nil)]
        expectEqual(LyricsSegmenter.mainWidth(words: twoWords, groups: readingGroups, text: "abcdef", measure: kerned,
                                              wordRomanization: .init(measure: { CGFloat($0.count) * 5 }, sidePadding: 3)),
                    76, "主行宽: 逐词读音按组量,一组取词宽与读音宽 + 两侧留白的较大者")
        let spacedWord = [SyncedLyricWord(text: "a ", startMs: 0, durationMs: 100)]
        expectEqual(LyricsSegmenter.mainWidth(words: spacedWord,
                                              groups: [SyncedLyricWordGroup(id: 0, words: spacedWord, romanization: "xxxxxxxx")],
                                              text: "a ", measure: kerned,
                                              wordRomanization: .init(measure: { CGFloat($0.count) * 5 }, sidePadding: 3)),
                    56, "主行宽: 组末尾的空格让在读音后面(同图层行的列宽)")

        // 悬浮歌词对唱的合唱行贴满一行时,弹性留白算富余要用「主行宽 + 两侧描边预留」(跟排版占的一样)。
        let overlayCardWidth: CGFloat = 402 - 40
        let chorusInset = LyricDuetLayout.insets(for: .leading, availableWidth: overlayCardWidth, fontSize: 34).trailing * 2
        let overlayStroke: CGFloat = 2.4
        let packedLine = overlayCardWidth - overlayStroke * 2 - 1
        func chorusWrapWidth(natural: CGFloat) -> CGFloat {
            let scale = OverlayCardGeometry.elasticInsetScale(totalInset: chorusInset, availableWidth: overlayCardWidth,
                                                             naturalContentWidth: natural)
            return overlayCardWidth - chorusInset * scale - overlayStroke * 2
        }
        expectEqual(chorusWrapWidth(natural: packedLine + overlayStroke * 2) >= packedLine, true,
                    "对唱留白: 合唱行贴满一行时,让完留白还放得下")
        expectEqual(chorusWrapWidth(natural: packedLine) < packedLine, true,
                    "对唱留白: 富余漏算描边预留时留白会挤掉末尾的字(上一条防的就是这个)")
        // 合唱行放得下、富余又不够一整份留白时,内容宽对齐到像素少掉 1pt 也还放得下:正好卡在自然宽上的话,
        // 排版少零点几点就把末尾那个词挤到第二行(8 个 32.21pt 的字是实测会折的那一句,见 04 章决策 45)。
        var tipped: [CGFloat] = []
        for tenth in 1500...3550 {
            let lineWidth = CGFloat(tenth) / 10
            if chorusWrapWidth(natural: lineWidth + overlayStroke * 2) - 1 < lineWidth { tipped.append(lineWidth) }
        }
        expectEqual(tipped, [], "对唱留白: 合唱行行宽 150~355pt,内容宽对齐到像素少 1pt 也放得下")
        expectEqual(chorusWrapWidth(natural: 32.21 * 8 + overlayStroke * 2) - 1 >= 32.21 * 8, true,
                    "对唱留白: 402pt 窗 / 34pt 字号下 8 个字的合唱行不再把末尾的词折下去")
        let overlayViewSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/UI/LyricsOverlayView.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(overlayViewSrc.contains("widest = max(widest, LyricsSegmenter.mainWidth(")
                    && overlayViewSrc.contains("return widest + strokeInset * 2\n"),
                    true, "对唱留白契约: 卡片「不换行要多宽」按断句同一个主行量法,并加上描边预留")

        // 主行一个字切不开、译文放不下:主行整句一段,译文截断到放得下。
        let oneChar = LyricsSyncEngine()
        oneChar.load(lyrics: "[00:01.00]5\n[00:05.00]yes\n", lyricsTr: "[00:01.00]这是一句特别特别长的译文\n",
                     lyricsRoma: "", lyricsYRC: "", lineBreaks: .all)
        oneChar.setLayoutBudget(LineLayoutBudget(
            key: "one", main: .init(maxWidth: 60, measure: measure),
            translation: .init(maxWidth: 60, measure: measure)), for: .overlay)
        let oneLine = oneChar.surfaceTick(.overlay, atMs: 1500).line
        expectEqual(oneLine?.plainText, "5", "按宽度断句: 切不开的主行整句一段")
        expectEqual(oneLine?.translation, "这是一句特…", "按宽度断句: 放不下的译文截断")
        expectEqual(oneChar.widestRow(.overlay), 60, "按宽度断句: 整首最宽一行按主行与各行量")
        expectEqual(oneChar.widestRow(.overlay, mainOnly: true), measure("yes"), "按宽度断句: 只量主行时不算译文")
        expectEqual(oneChar.widestRow(.overlay, mainOnly: true, withSecondaryRows: true), measure("这是一句特…"),
                    "按宽度断句: 主行带译文时译文行也量(截断后那份)")
        expectEqual(LyricsSyncEngine().widestRow(.menuBar), nil, "按宽度断句: 没报宽度时不给整首最宽")

        // 没开重新断句:按原句量,取从窄到宽第九成那一行;译文算进这一行的宽,空行不算。
        let plain = LyricsSyncEngine()
        let tenLines = zip(1...10, "abcdefghij").map { n, c in
            String(format: "[00:%02d.00]", n * 3) + String(repeating: c, count: n)
        }
        plain.load(lyrics: tenLines.joined(separator: "\n") + "\n[00:40.00]\n",
                   lyricsTr: "[00:03.00]一句十二个字那么长的一句译文\n", lyricsRoma: "", lyricsYRC: "")
        expectEqual(plain.rowWidth(.menuBar, atQuantile: 0.9), nil, "起步槽宽: 没报宽度时为 nil")
        plain.setLayoutBudget(LineLayoutBudget(key: "q", main: .init(maxWidth: 200, measure: measure),
                                               translation: .init(maxWidth: 200, measure: measure)), for: .menuBar)
        expectEqual(plain.widestRow(.menuBar), nil, "起步槽宽: 没开重新断句时不给整首最宽")
        expectEqual(plain.rowWidth(.menuBar, atQuantile: 0.9), measure(String(repeating: "j", count: 10)),
                    "起步槽宽: 取第九成那一行")
        expectEqual(plain.rowWidth(.menuBar, atQuantile: 1, mainOnly: true), measure(String(repeating: "j", count: 10)),
                    "起步槽宽: 只量主行时不算译文")
        expectEqual(plain.rowWidth(.menuBar, atQuantile: 1, mainOnly: true, withSecondaryRows: true),
                    measure("一句十二个字那么长的一句译文"), "起步槽宽: 主行带译文时译文行也量")
        let romaOnly = LyricsSyncEngine()
        romaOnly.load(lyrics: "[00:01.00]こんにちは\n", lyricsTr: "", lyricsRoma: "[00:01.00]konnichiwa desu\n", lyricsYRC: "")
        romaOnly.setLayoutBudget(LineLayoutBudget(key: "r", main: .init(maxWidth: 200, measure: measure),
                                                  romanization: .init(maxWidth: 200, measure: measure)), for: .overlay)
        expectEqual([romaOnly.rowWidth(.overlay, atQuantile: 1, mainOnly: true),
                     romaOnly.rowWidth(.overlay, atQuantile: 1, mainOnly: true, withSecondaryRows: true)],
                    [measure("こんにちは"), measure("konnichiwa desu")], "起步槽宽: 主行带整行读音时读音行也量")

        // 只量主行时有逐字就逐字相加与整串取大:整串量会丢掉跨切口的字距,比画出来的逐字行窄(04 章决策 94)。
        let syllableWidth: (String) -> CGFloat = { CGFloat($0.count) * 10 - CGFloat(max(0, $0.count - 1)) }
        let syllables = LyricsSyncEngine()
        syllables.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                       lyricsYRC: "[1000,1500](1000,500,0)A(1500,500,0)VA(2000,500,0)TAR\n[3000,500](3000,500,0)x\n")
        syllables.setLayoutBudget(LineLayoutBudget(key: "k", main: .init(maxWidth: 400, measure: syllableWidth)), for: .overlay)
        expectEqual(syllables.rowWidth(.overlay, atQuantile: 1, mainOnly: true), syllableWidth("A") + syllableWidth("VA") + syllableWidth("TAR"),
                    "整首最宽(只量主行): 逐字相加比整串宽时取逐字相加")
        expectEqual(syllables.rowWidth(.overlay, atQuantile: 1), syllableWidth("AVATAR"), "整首最宽(含各行): 照旧按整串量")
        let syllablesSplit = LyricsSyncEngine()
        syllablesSplit.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                            lyricsYRC: "[1000,1500](1000,500,0)A(1500,500,0)VA(2000,500,0)TAR\n[3000,500](3000,500,0)x\n",
                            lineBreaks: .all)
        syllablesSplit.setLayoutBudget(LineLayoutBudget(key: "k", main: .init(maxWidth: 400, measure: syllableWidth)), for: .overlay)
        expectEqual(syllablesSplit.widestRow(.overlay, mainOnly: true), syllableWidth("A") + syllableWidth("VA") + syllableWidth("TAR"),
                    "整首最宽(重新断句、只量主行): 逐字相加比整串宽时取逐字相加")
        expectEqual(plain.rowWidth(.menuBar, atQuantile: 1), measure("一句十二个字那么长的一句译文"),
                    "起步槽宽: 译文算进这一行的宽")

        // 最后两句也能并:最后一句的停留按它唱完的时刻算。
        func tail(_ start: Int, _ text: String, _ end: Int) -> LyricsSegmenter.Line {
            LyricsSegmenter.Line(startMs: start, text: text,
                                 words: [SyncedLyricWord(text: text, startMs: start, durationMs: end - start)],
                                 side: nil, sungEndMs: end, mergeable: true, gapAfter: false)
        }
        let ending = LyricsSegmenter.segments(
            [tail(0, "first long line text", 4000), tail(5000, "Oh", 5800), tail(6000, "last line", 7500)],
            budget: LineLayoutBudget(key: "tail", maxWidth: 400, measure: measure))
        expectEqual(ending.map { [$0.firstLine, $0.lastLine] }, [[0, 0], [1, 2]], "按宽度断句: 最后两句也能合并")
        let lrcEnding = LyricsSegmenter.segments(
            [LyricsSegmenter.Line(startMs: 5000, text: "Oh", words: nil, side: nil, sungEndMs: nil,
                                  mergeable: true, gapAfter: false),
             LyricsSegmenter.Line(startMs: 6000, text: "last line", words: nil, side: nil, sungEndMs: nil,
                                  mergeable: true, gapAfter: false)],
            budget: LineLayoutBudget(key: "tail-lrc", maxWidth: 400, measure: measure))
        expectEqual(lrcEnding.count, 2, "按宽度断句: 行级歌词最后一句不知道停多久,不并")
        // 日文假名按半个字计:五六个假名的碎片也算很短的一句。
        let jaMerge = LyricsSegmenter.segments(
            [tail(0, "泣きそうで", 1400), tail(1500, "消えてしまい", 2900), tail(3000, "長い長い一つの文がここに続いている", 8000)],
            budget: LineLayoutBudget(key: "ja-merge", maxWidth: 400, measure: measure))
        expectEqual(jaMerge.map { [$0.firstLine, $0.lastLine] }, [[0, 1], [2, 2]],
                    "按宽度断句(合并): 日文五六个假名的碎片也合并")

        // 保证:随机宽度下,每一段的主行、译文、下一句都放得下。
        let fuzzYRC = (0..<30).map { k -> String in
            let start = 1000 + k * 1500
            let words = (0..<(1 + k % 7)).map { w in "(\(start + w * 100),100,0)w\(k)x\(w) " }.joined()
            return "[\(start),1500]" + words
        }.joined(separator: "\n") + "\n"
        let fuzzTr = (0..<30).map { k -> String in
            let start = 1000 + k * 1500
            let ms = start % 1000, sec = (start / 1000) % 60, min = start / 60000
            return String(format: "[%02d:%02d.%02d]", min, sec, ms / 10) + String(repeating: "译", count: 3 + k % 9)
        }.joined(separator: "\n") + "\n"
        var fuzzFailures = 0
        for width in stride(from: CGFloat(40), through: 200, by: 7) {
            let e = LyricsSyncEngine()
            e.load(lyrics: "", lyricsTr: fuzzTr, lyricsRoma: "", lyricsYRC: fuzzYRC, lineBreaks: .all)
            e.setLayoutBudget(LineLayoutBudget(
                key: width, main: .init(maxWidth: width, measure: measure),
                preview: .init(maxWidth: width, measure: measure),
                translation: .init(maxWidth: width, measure: measure)), for: .notch)
            for ms in stride(from: 1000, to: 47000, by: 50) {
                let t = e.surfaceTick(.notch, atMs: ms)
                let main = t.line?.plainText ?? ""
                if measure(main) > width + 0.5 { fuzzFailures += 1 }
                if let tr = t.line?.translation, measure(tr) > width + 0.5 { fuzzFailures += 1 }
                if let next = t.nextText, measure(next) > width + 0.5 { fuzzFailures += 1 }
            }
        }
        expectEqual(fuzzFailures, 0, "按宽度断句: 随机宽度下每一行都放得下")
        // 歌词那一拍的「下一个会变的时刻」(nextChangeMs,08 章决策 47):只会早不会晚。前奏 6 秒;短间隙;第 4、5 句
        // 真重叠(主句末字越过下一句 500ms);第 6 句前 9 秒长间奏、背景人声唱到主句之后;三个展示面都窄,
        // 长句会被拆开、短句会被并起来。第一句句内停顿三处、最后一句中间停 7 秒:拆开的前一段唱完到后一段开唱之间
        // 各有几个时刻,词首尾相接时它们跟后一段的起点重合、测不出来。整行歌词那首带一个空时间戳(打轴标的
        // 「到这儿唱完」)。三个展示面都没开时只剩整行那一套时刻,单独跑一遍:开着时展示面的分段时刻会把整行那边漏掉的盖住。
        let tickYRC = "[6000,3100](6000,300,0)Hello(6300,300,0) there(6800,300,0) this(7100,200,0) is(7600,200,0) a(7800,300,0) rather(8300,300,0) long(8600,300,0) opening(8900,200,0) line\n"
            + "[9200,600](9200,300,0)Oh(9500,300,0) yeah\n"
            + "[10000,1200](10000,400,0)Short(10400,400,0) one(10800,400,0) here\n"
            + "[11500,2000](11500,500,0)Overlap(12000,500,0)ping(12500,1000,0) voice\n"
            + "[13000,2000](13000,1000,0)Second(14000,1000,0) singer\n"
            + "[24000,3000](24000,1000,0)After(25000,1000,0) the(26000,1000,0) break\n"
            + "[29000,3000](29000,1500,0)Last(30500,1500,0) line\n"
            + "[34000,9500](34000,500,0)Wait(34500,500,0) for(42000,500,0) it(42500,1000,0) now\n"
        let tickBG = "[24000,3000](26500,1000,0)(the(27500,1000,0) break)\n"
        let tickLRC = "[00:06.00]First line of the plain song here\n[00:09.00]Second line\n[00:12.00]\n"
            + "[00:20.00]Third line after a long break here\n[00:25.00]Last\n"
        func tickEngine(lyrics: String, yrc: String, bg: String, breaks: LineBreakOptions, offset: Int,
                        surfaces: Bool = true) -> LyricsSyncEngine {
            let e = LyricsSyncEngine()
            e.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lyricsBG: bg, lineBreaks: breaks)
            e.offsetMs = offset
            let measure: (String) -> CGFloat = { CGFloat($0.count) * 10 }
            for (surface, width) in [(LineBreakSurface.overlay, CGFloat(150)), (.notch, 100), (.menuBar, 80)] where surfaces {
                e.setLayoutBudget(LineLayoutBudget(
                    key: "w\(width)", main: .init(maxWidth: width, measure: measure),
                    preview: .init(maxWidth: width, measure: measure),
                    translation: .init(maxWidth: width, measure: measure)), for: surface)
            }
            return e
        }
        for offset in [0, 300, -450] {
            for (name, breaks, surfaces) in [("断句开", LineBreakOptions.all, true), ("断句关", LineBreakOptions.off, true),
                                             ("展示面都没开", LineBreakOptions.all, false)] {
                let words = tickEngine(lyrics: "", yrc: tickYRC, bg: tickBG, breaks: breaks, offset: offset, surfaces: surfaces)
                expectEqual(nextChangeViolations(words, from: -1500, through: 47000, step: 10, snapStep: 50, trackEndMs: 47000), [],
                            "下一个会变的时刻(逐字,\(name),偏移 \(offset)): 只会早不会晚")
                let plain = tickEngine(lyrics: tickLRC, yrc: "", bg: "", breaks: breaks, offset: offset, surfaces: surfaces)
                expectEqual(nextChangeViolations(plain, from: -1500, through: 33000, step: 10, snapStep: 50, trackEndMs: 33000), [],
                            "下一个会变的时刻(整行,\(name),偏移 \(offset)): 只会早不会晚")
            }
        }
        // 醒得少:逐字那首从头到尾按它排拍,醒的次数不到每 50ms 一拍(48.5 秒 970 拍)的十分之一。
        let sparse = tickEngine(lyrics: "", yrc: tickYRC, bg: tickBG, breaks: .all, offset: 0)
        var wakes = 0
        var wakeAt = -1500
        while let n = sparse.nextChangeMs(afterRaw: wakeAt), n <= 47000 {
            wakes += 1
            wakeAt = n
        }
        expectEqual(wakes > 0 && wakes < 97, true, "下一个会变的时刻: 逐字那首整首醒 \(wakes) 次(每 50ms 一拍是 970 次)")
        // 歌词那一拍按「下一个会变的时刻」排(源码契约)。
        let playbackSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(playbackSource.isEmpty, false, "歌词那一拍(契约): 读到源码")
        expectEqual(sourceBytes(playbackSource, contain: "let timer = Timer(timeInterval: seconds, repeats: false)")
                    && !sourceBytes(playbackSource, contain: "Timer(timeInterval: 1.0 / 20.0, repeats: true)"), true,
                    "歌词那一拍(契约): 一次性定时器,不再每 50ms 一拍")
        expectEqual(sourceHas(playbackSource, "        updateLineFillSettled(line: r.line, index: r.index, atRawMs: pos)\n        scheduleNextTick(atRawMs: pos, anchor: anchor)\n"), true,
                    "歌词那一拍(契约): 每拍结束时按下一个会变的时刻排下一拍")
        // 选句位置小退保持:每拍选句、各展示面按停住的位置,填色和下一拍按实际位置;几处重置点都清掉。
        expectEqual(sourceBytes(playbackSource, contain: "let selectPos = LineSelectionHold.position(raw: pos, held: lineSelectionHeldMs)")
                    && sourceBytes(playbackSource, contain: "let r = syncEngine.tickQuery(atMs: selectPos, trackEndMs: currentDurationMs)")
                    && sourceBytes(playbackSource, contain: "publishSurfaceLyrics(atRawMs: selectPos)")
                    && playbackSource.components(separatedBy: "lineSelectionHeldMs = nil").count - 1 == 4, true,
                    "选句小退保持(契约): fastTick 按停住的位置选句,切歌 / 重载 / 跳转 / 暂停 / 清空时清掉")
        // 判定本身:往回不超过 800ms 停在上一拍,往回更多或往前照实际位置。
        expectEqual(LineSelectionHold.position(raw: 1000, held: nil), 1000, "选句小退保持: 没有上一拍时照实际位置")
        expectEqual(LineSelectionHold.position(raw: 1500, held: 1000), 1500, "选句小退保持: 往前照实际位置")
        expectEqual(LineSelectionHold.position(raw: 600, held: 1044), 1044, "选句小退保持: 往回 0.44s(开播钟起步晚)停在上一拍")
        expectEqual(LineSelectionHold.position(raw: 244, held: 1044), 1044, "选句小退保持: 往回正好 800ms 仍停住")
        expectEqual(LineSelectionHold.position(raw: 243, held: 1044), 243, "选句小退保持: 往回超过 800ms(拖进度)照实际位置")
        // 一句起点在 900ms:先唱到 1044 亮出这一句,钟往回拉到 592,这一句不收回去;实际位置追过 1044 之后照常走。
        do {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "[00:00.90]first\n[00:03.00]second\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
            var held: Int? = nil
            var shown: [String?] = []
            for raw in [500, 1044, 592, 800, 1100, 3100] {
                let pos = LineSelectionHold.position(raw: raw, held: held)
                held = pos
                shown.append(engine.tickQuery(atMs: pos, trackEndMs: nil).line?.plainText)
            }
            expectEqual(shown, [nil, "first", "first", "first", "first", "second"],
                        "选句小退保持: 开播钟往回拉跨过第一句起点时,第一句不收回去")
        }
        expectEqual(sourceBytes(playbackSource, contain: "var next = syncEngine.nextChangeMs(afterRaw: pos, trackEndMs: currentDurationMs, surfaces: Self.tickedSurfaces)")
                    && sourceBytes(playbackSource, contain: "let settle = settledThresholdMs - syncEngine.effectiveOffsetMs")
                    && sourceBytes(playbackSource, contain: "if mv.timeline.holdsSong(atVideoMs: pos) {"), true,
                    "歌词那一拍(契约): 下一拍取引擎的时刻、这一行填完的时刻、MV 插段里的节奏里最早的")
        expectEqual(sourceHas(playbackSource, "            fastTick()\n        } else {\n            // 在播、但引擎里没有任何歌词内容"), true,
                    "歌词那一拍(契约): 每次 poll 按新锚点补一拍(锚点一改,排好的时刻就不准了)")
        expectEqual(sourceCount(playbackSource, "        retickSoon()\n    }"), 2,
                    "歌词那一拍(契约): 偏移、展示面宽度变了马上补一拍")
        if let dir = ProcessInfo.processInfo.environment["LYRIMUSE_NEXTCHANGE_LIBRARY"] {
            expectEqual(nextChangeLibraryFailures(bodiesDir: dir), 0, "下一个会变的时刻: 全库只会早不会晚")
        }
        if let dir = ProcessInfo.processInfo.environment["LYRIMUSE_RESEGMENT_BENCH"] {
            resegmentBenchmark(bodiesDir: dir, stride: Int(ProcessInfo.processInfo.environment["LYRIMUSE_RESEGMENT_BENCH_STRIDE"] ?? "") ?? 30)
        }
        if let dir = ProcessInfo.processInfo.environment["LYRIMUSE_RESEGMENT_LIBRARY"] {
            expectEqual(resegmentLibraryFailures(bodiesDir: dir), 0, "按宽度断句: 全库每一段每一行都放得下")
        }
        if let out = ProcessInfo.processInfo.environment["LYRIMUSE_PAIRING_DUMP"] {
            translationPairingDump(outPath: out)
        }

        expectEqual(LyricsSegmenter.displayWidth("Your peacock 你好"), 4, "按宽度断句: 字数按拉丁词和汉字计")
        expectEqual(LyricsSegmenter.displayWidth("泣きそうで"), 3, "按宽度断句(合并): 假名按半个字计")
        expectEqual(LyricsSegmenter.displayWidth("サテライト・ベイビー"), 4.5, "按宽度断句(合并): 片假名中点不计")
        expectEqual(LyricsSegmenter.displayWidth("사랑해 너를"), 5, "按宽度断句(合并): 谚文一个字计 1")
        expectEqual(LyricsSegmenter.cutPenalty(after: "你", before: "，"), nil, "按宽度断句: 标点不放到下一段开头")
        expectEqual(LyricsSegmenter.cutPenalty(after: "ooh-", before: "ooh"), 0.1, "按宽度断句: 连字符后面能断")
        expectEqual(LyricsSegmenter.cutPenalty(after: "가", before: "까"), nil, "按宽度断句: 谚文一个词的音节之间不断")
        expectEqual(LyricsSegmenter.cutPenalty(after: "무 ", before: "가"), 0.05, "按宽度断句: 谚文在空格处断")

        // 禁则:小假名、长音、叠字符、右括号不放到下一段开头,左括号不留在上一段末尾;右括号后面能断。
        expectEqual(LyricsSegmenter.cutPenalty(after: "ポケ", before: "ット"), nil, "按宽度断句(禁则): 小假名不放到下一段开头")
        expectEqual(LyricsSegmenter.cutPenalty(after: "スト", before: "ーリー"), nil, "按宽度断句(禁则): 长音不放到下一段开头")
        expectEqual(LyricsSegmenter.cutPenalty(after: "先祖代", before: "々"), nil, "按宽度断句(禁则): 叠字符不放到下一段开头")
        expectEqual(LyricsSegmenter.cutPenalty(after: "なんでもない", before: "」"), nil, "按宽度断句(禁则): 右括号不放到下一段开头")
        expectEqual(LyricsSegmenter.cutPenalty(after: "「", before: "守る"), nil, "按宽度断句(禁则): 左括号不留在上一段末尾")
        expectEqual(LyricsSegmenter.cutPenalty(after: "他说“", before: "再见"), nil, "按宽度断句(禁则): 左引号不留在上一段末尾")
        expectEqual(LyricsSegmenter.cutPenalty(after: "「さよなら」", before: "「"), 0, "按宽度断句(禁则): 右括号后面能断")
        expectEqual(LyricsSegmenter.cutPenalty(after: "don’", before: "t"), nil, "按宽度断句(禁则): 撇号后面照旧不断")
        func lrcLine(_ text: String) -> LyricsSegmenter.Line {
            LyricsSegmenter.Line(startMs: 1000, nextStartMs: 7000, text: text, words: nil, side: nil, sungEndMs: 7000,
                                 mergeable: true, gapAfter: false)
        }
        expectEqual(LyricsSegmenter.segments([lrcLine("「さよなら」「へいきだよ」")], budget: budget(90))
                        .compactMap { $0.part?.text }, ["「さよなら」", "「へいきだよ」"],
                    "按宽度断句(禁则): 括号成对留在同一段")
        // 悬浮歌词、歌词窗口折行用同一份禁则。
        expectEqual(WrapLayoutMath.breakOpportunities(texts: ["君", "が", "好", "き", "っ", "て", "。", "「", "嘘", "」"]),
                    [true, true, true, false, false, false, false, true, false, false],
                    "换行断点(禁则、词界): 小假名、句号、右括号不放到行首,左括号不留在行尾,标点后面能断,「好き」「って」中间不断")

        // 中日文按分词器的词界断:词中间不断;切在助词 / 虚字前面代价高,切在日文助词后面代价低。
        let jaBreaks = LyricsSegmenter.WordBreaks(text: "君が好きだってこと以外は", script: .japanese)
        expectEqual(jaBreaks?.penalty(at: 1), 0.3, "按宽度断句(词界): 日文助词前面代价高")
        expectEqual(jaBreaks?.penalty(at: 2), 0.1, "按宽度断句(词界): 日文助词后面代价低")
        expectEqual(jaBreaks?.penalty(at: 6), .some(nil), "按宽度断句(词界): 日文一个词中间不断")
        expectEqual(jaBreaks?.penalty(at: 9), 0.15, "按宽度断句(词界): 日文两个实词之间照常")
        let zhBreaks = LyricsSegmenter.WordBreaks(text: "然后发现你的改变孤单的今后", script: .chinese)
        expectEqual(zhBreaks?.penalty(at: 7), .some(nil), "按宽度断句(词界): 中文一个词中间不断")
        expectEqual(zhBreaks?.penalty(at: 5), 0.3, "按宽度断句(词界): 中文虚字前面代价高")
        expectEqual(zhBreaks?.penalty(at: 8), 0.15, "按宽度断句(词界): 中文两个词之间照常")
        expectEqual(LyricsSegmenter.WordBreaks(text: "나를 사랑해", script: .korean) == nil, true,
                    "按宽度断句(词界): 韩文不分词(按空格断)")
        expectEqual(LyricsSegmenter.segments([lrcLine("然后发现你的改变孤单的今后")], budget: budget(80))
                        .compactMap { $0.part?.text }, ["然后发现你的", "改变孤单的今后"],
                    "按宽度断句(词界): 中文不切在词中间")
        expectEqual(LyricsSegmenter.segments([lrcLine("我想念你的温柔")], budget: budget(50))
                        .compactMap { $0.part?.text }, ["我想念", "你的温柔"],
                    "按宽度断句(词界): 中文不把「的」放到下一段开头")
        expectEqual(LyricsSegmenter.segments([lrcLine("君が好きだってこと以外は")], budget: budget(70))
                        .compactMap { $0.part?.text }, ["君が好きだって", "こと以外は"],
                    "按宽度断句(词界): 日文断在助词后面")
        // 逐字一字一个词(酷狗式)也按词界断。
        let perChar = "君が好きだってこと以外は".map { String($0) }
        let perCharLine = LyricsSegmenter.Line(
            startMs: 1000, nextStartMs: 7000, text: perChar.joined(),
            words: perChar.enumerated().map { SyncedLyricWord(text: $1, startMs: 1000 + $0 * 400, durationMs: 400) },
            side: nil, sungEndMs: 6000, mergeable: true, gapAfter: false)
        expectEqual(LyricsSegmenter.segments([perCharLine], budget: budget(70)).compactMap { $0.part?.text },
                    ["君が好きだって", "こと以外は"], "按宽度断句(词界): 逐字一字一个词时同样按词界断")
        let engineSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Lyrics/LyricsSyncEngine.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(engineSrc.contains("script: Romanizer.script(ofLine: text, song: songScript))"), true,
                    "按宽度断句(词界契约): 引擎按整首歌给每行定文字种类,只有汉字的日文行也按日文分词")

        // 拆开后没有逐词读音的段:整行罗马音按主行的切口切,读音跟着这一段的字走;对不上才每段显示整句。
        func romaLine(_ text: String, _ romanization: String) -> LyricsSegmenter.Line {
            LyricsSegmenter.Line(startMs: 1000, nextStartMs: 7000, text: text, words: nil, romanization: romanization,
                                 side: nil, sungEndMs: 7000, mergeable: true, gapAfter: false)
        }
        let romaBudget = LineLayoutBudget(key: "roma", main: .init(maxWidth: 80, measure: measure),
                                          romanization: .init(maxWidth: 400, measure: measure))
        let koParts = LyricsSegmenter.segments([romaLine("나는 너를 사랑해 Baby", "na neun  neo reul  sa rang hae  Baby")],
                                               budget: romaBudget).compactMap(\.part)
        expectEqual(koParts.map(\.text), ["나는 너를", "사랑해 Baby"], "按宽度断句(罗马音): 韩文在空格处拆开")
        expectEqual(koParts.map(\.romanization), ["na neun  neo reul", "sa rang hae  Baby"],
                    "按宽度断句(罗马音): 韩文整行罗马音按音节对上切开")
        let jaParts = LyricsSegmenter.segments([romaLine("本当の幸せを探したときに", "hontou no shiawase wo sagashi ta toki ni")],
                                               budget: LineLayoutBudget(key: "roma-ja", main: .init(maxWidth: 70, measure: measure),
                                                                        romanization: .init(maxWidth: 400, measure: measure)))
            .compactMap(\.part)
        expectEqual(jaParts.map(\.text), ["本当の幸せを", "探したときに"], "按宽度断句(罗马音): 日文断在助词后面")
        expectEqual(jaParts.map(\.romanization), ["hontou no shiawase wo", "sagashi ta toki ni"],
                    "按宽度断句(罗马音): 日文整行罗马音按读音长度对上切开(写法不同的「wo」照样对上)")
        let unmatched = LyricsSegmenter.segments([romaLine("나는 너를 사랑해 Baby", "something else entirely here")],
                                                 budget: romaBudget).compactMap(\.part)
        expectEqual(unmatched.map(\.romanization), [nil, nil], "按宽度断句(罗马音): 对不上又放得下时每段显示整句")
        let kanaText = "本当の幸せを探したときに"
        let kanaSegs = Romanizer.japaneseSegments(kanaText)
        let kanaRow = Romanizer.kanaReading(kanaText, segments: kanaSegs) ?? ""
        let kanaParts = LyricsSegmenter.segments(
            [LyricsSegmenter.Line(startMs: 1000, nextStartMs: 7000, text: kanaText, words: nil, romanization: kanaRow,
                                  romanizationCut: Romanizer.kanaReadingCut(kanaText, segments: kanaSegs),
                                  side: nil, sungEndMs: 7000, mergeable: true, gapAfter: false)],
            budget: LineLayoutBudget(key: "kana-ja", main: .init(maxWidth: 70, measure: measure),
                                     romanization: .init(maxWidth: 400, measure: measure))).compactMap(\.part)
        expectEqual(kanaParts.map(\.text), ["本当の幸せを", "探したときに"], "按宽度断句(假名): 日文断在助词后面")
        expectEqual(kanaParts.map(\.romanization), ["ほんとうのしあわせを", "さがしたときに"],
                    "按宽度断句(假名): 整行假名跟着各段的字切开,不每段挂整句:\(kanaParts.map(\.romanization))")

        // 合并时补不补空格:日文后一句以助词 / 助动词或行首禁则字开头时连写,别的补空格。
        expectEqual(LyricsSegmenter.mergeSeparator(after: "おのおの", before: "のスマイルで", script: .japanese), "",
                    "按宽度断句(合并): 后一句以助词开头时连写")
        expectEqual(LyricsSegmenter.mergeSeparator(after: "天候すら超える", before: "ようこそ", script: .japanese), " ",
                    "按宽度断句(合并): 后一句是独立的词时补空格")
        expectEqual(LyricsSegmenter.mergeSeparator(after: "あのビルの先", before: "手を伸ばして", script: .japanese), " ",
                    "按宽度断句(合并): 只看后一句自己的第一个词,不把接缝两边拼起来分词")
        expectEqual(LyricsSegmenter.mergeSeparator(after: "我爱你", before: "的心", script: .chinese), " ",
                    "按宽度断句(合并): 中文照旧补空格")
        expectEqual(LyricsSegmenter.mergeSeparator(after: "どこにも行けないんだと", before: "だからこそ", script: .japanese), " ",
                    "按宽度断句(合并): 也能开新句子的词(だから / でも / なんて)开头时补空格")
        let jaJoin = LyricsSyncEngine()
        jaJoin.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                    lyricsYRC: "[1000,1400](1000,1400,0)おのおの\n[2500,1400](2500,1400,0)のスマイルで\n"
                        + "[4000,3000](4000,3000,0)長い長い一つの文がここに続いている\n", lineBreaks: .all)
        jaJoin.setLayoutBudget(budget(400), for: .overlay)
        expectEqual(jaJoin.surfaceTick(.overlay, atMs: 1200).line?.plainText, "おのおののスマイルで",
                    "按宽度断句(合并): 合成句里接续的两句连写")
        // 一长串片假名被分词器认成一个词时,连续重复的那几段之间能断。
        let katakana = LyricsSegmenter.WordBreaks(text: "プリーズプリーズヘルプミー", script: .japanese)
        expectEqual(katakana?.penalty(at: 8), 0.15, "按宽度断句(词界): 重复的片假名之间能断")
        expectEqual(katakana?.penalty(at: 2), .some(nil), "按宽度断句(词界): 片假名词里别处照旧不断")
        let rotated = LyricsSegmenter.WordBreaks(text: "アイタイアイタイアイシテ", script: .japanese)
        expectEqual(rotated?.penalty(at: 4), 0.15, "按宽度断句(词界): 重复片假名断在每一遍之间")
        expectEqual(rotated?.penalty(at: 6), .some(nil), "按宽度断句(词界): 重复片假名不断在错开一位的地方")
        expectEqual(LyricsSegmenter.WordBreaks(text: "アイタイアイタイアイタイシテ", script: .japanese)?.penalty(at: 12), 0.15,
                    "按宽度断句(词界): 重复三遍时第三遍后面也能断")
        expectEqual(LyricsSegmenter.segments([lrcLine("プリーズプリーズヘルプミー")], budget: budget(90))
                        .compactMap { $0.part?.text }, ["プリーズプリーズ", "ヘルプミー"],
                    "按宽度断句(词界): 重复的片假名断在重复处")
        // 只有逐行时间的日文按读音的拍数估每段几点开唱:汉字多的前半句唱得久,后半句开唱得晚。
        let moraParts = LyricsSegmenter.segments([lrcLine("東京特許許可局ありがとう")], budget: budget(90)).compactMap(\.part)
        if moraParts.count == 2 {
            let byWidth = 1000 + 6000 * moraParts[0].text.count / 12
            expectEqual(moraParts[1].startMs - byWidth > 250, true, "按宽度断句(估时): 日文按拍数估,汉字多的前半句唱得久")
        } else {
            expectEqual(moraParts.count, 2, "按宽度断句(估时): 测试句拆成两段")
        }
        expectEqual(Romanizer.moraCount("toukyou"), 4, "按宽度断句(估时): 拍数按元音数")
        expectEqual(Romanizer.moraCount("motta"), 3, "按宽度断句(估时): 促音算一拍")
        expectEqual(Romanizer.moraCount("shinjitsu"), 4, "按宽度断句(估时): 拨音算一拍")

        // 促音后面不断:断开的话前一段的读音少一个辅音。
        expectEqual(LyricsSegmenter.cutPenalty(after: "行っ", before: "たって"), nil, "按宽度断句: 促音后面不断")
        expectEqual(LyricsSegmenter.cutPenalty(after: "あっ ", before: "見て"), 0.05, "按宽度断句: 促音后面隔着空格照常能断")
        // 译文摊到各段时同样按词界切。
        let trLine = LyricsSegmenter.Line(
            startMs: 1000, nextStartMs: 5000, text: "abc def",
            words: [SyncedLyricWord(text: "abc ", startMs: 1000, durationMs: 1000),
                    SyncedLyricWord(text: "def", startMs: 2000, durationMs: 1000)],
            translation: "然后发现你的改变孤单的今后", side: nil, sungEndMs: 3000, mergeable: true, gapAfter: false)
        let trParts = LyricsSegmenter.segments([trLine], budget: LineLayoutBudget(
            key: "tr-words", main: .init(maxWidth: 80, measure: measure),
            translation: .init(maxWidth: 80, measure: measure))).compactMap(\.part)
        expectEqual(trParts.map(\.translation), ["然后发现你的", "改变孤单的今后"], "按宽度断句: 译文摊到各段时不切在词中间")
        // 悬浮歌词、歌词窗口折行不在一个词中间换行。
        func wrapped(_ text: String, _ maxWidth: CGFloat) -> [String] {
            let texts = text.map { String($0) }
            return WrapLayoutMath.rows(sizes: texts.map { _ in CGSize(width: 10, height: 10) }, maxWidth: maxWidth,
                                       horizontalSpacing: 0, breakBefore: WrapLayoutMath.breakOpportunities(texts: texts))
                .map { $0.indices.map { texts[$0] }.joined() }
        }
        expectEqual(wrapped("ウーバーイーツでなんか頼んで", 100), ["ウーバーイーツで", "なんか頼んで"], "换行断点(词界): 日文不在一个词中间换行")
        expectEqual(wrapped("吹了一整天的头发", 40), ["吹了", "一整天的", "头发"], "换行断点(词界): 中文不在一个词中间换行")
    }

    // ---- LyricsSyncEngine: 单曲歌词时间轴微调(offsetMs) ----

    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]第一句\n[00:20.00]第二句\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 15000)?.mainText, "第一句", "SyncEngine(offset): 校正前 15s 还是第一句")
        engine.offsetMs = 6000 // 提前 6 秒
        expectEqual(engine.activeLine(atMs: 15000)?.mainText, "第二句", "SyncEngine(offset): 提前 6s 后 15s 已经算第二句")
        engine.offsetMs = -6000 // 延后 6 秒
        expectEqual(engine.activeLine(atMs: 15000)?.mainText, nil, "SyncEngine(offset): 延后 6s 后 15s 还没到第一句")
    }

    // ---- LyricsSyncEngine: allLines()/activeLineIndex(atMs:) ("歌词窗口"用) ----

    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:00.00]作词 : 甲\n[00:10.00]第一句\n[00:20.00]第二句\n[00:30.00]第三句\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        let lines = engine.allLines(idPrefix: "test")
        expectEqual(lines.count, 3, "SyncEngine.allLines: 署名行被过滤后只剩 3 条真歌词行")
        expectEqual(lines.map { $0.line.mainText }, ["第一句", "第二句", "第三句"], "SyncEngine.allLines: 行内容按时间顺序排列")
        expectEqual(lines.map(\.id), ["test#0", "test#1", "test#2"], "SyncEngine.allLines: id 按 idPrefix#下标 拼接")
    }

    // ---- LyricsSyncEngine: 热路径记忆化(性能审计落地) ----
    // activeLine/upcomingLineText 按行下标缓存构建结果(20Hz 的 fastTick 约 99% 的调用命中
    // 同一行)。这里钉住两条不变量:①记忆化不改变语义 —— 行内反复查询、跨行、倒回都跟
    // 无缓存时逐字一致;②load() 换歌词内容后缓存必须失效 —— 新歌同一个下标是完全不同的
    // 内容,忘了失效会把上一首歌的行返回出去。

    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]第一句\n[00:20.00]第二句\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 12000)?.mainText, "第一句", "SyncEngine(记忆化): 首次查询正常构建")
        expectEqual(engine.activeLine(atMs: 13000)?.mainText, "第一句", "SyncEngine(记忆化): 同一行内反复查询命中缓存,内容不变")
        expectEqual(engine.activeLine(atMs: 21000)?.mainText, "第二句", "SyncEngine(记忆化): 跨到下一行后缓存随下标失效")
        expectEqual(engine.activeLine(atMs: 5000)?.mainText, nil, "SyncEngine(记忆化): 倒回第一句之前(下标 -1)同样正确")
        expectEqual(engine.upcomingLineText(afterMs: 12000), "第二句", "SyncEngine(记忆化): 下一行预览正常")
        expectEqual(engine.upcomingLineText(afterMs: 21000), nil, "SyncEngine(记忆化): 最后一行之后没有下一句")
        expectEqual(engine.upcomingLineText(afterMs: 12000), "第二句", "SyncEngine(记忆化): 倒回后下一行缓存随下标失效")
    }

    do {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "[00:10.00]旧歌词\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 15000)?.mainText, "旧歌词", "SyncEngine(记忆化): 换歌前正常")
        expectEqual(engine.upcomingLineText(afterMs: 5000), "旧歌词", "SyncEngine(记忆化): 换歌前下一行预览正常")
        engine.load(lyrics: "[00:10.00]新歌词\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 15000)?.mainText, "新歌词", "SyncEngine(记忆化): load 换内容后同一下标的行缓存必须失效")
        expectEqual(engine.upcomingLineText(afterMs: 5000), "新歌词", "SyncEngine(记忆化): load 换内容后下一行缓存同样失效")
    }

    // ---- KaraokeFill.lineFillSettledMs: 整行填色定格时刻(悬浮歌词行尾停表用) ----
    // 阈值 = startMs + 有效时长 × (1 + wordEdgeSoftenBand),整行取所有词/组的最大值。
    // 词:(1000, 500) → 1000 + ceil(500×1.08) = 1540;极短词吃 minWordDurationMs(80)地板:
    // (1000, 10) → 1000 + ceil(80×1.08) = 1087;逐词罗马音按整组伪词(跨度可能远大于单词)
    // 填色,组也要算进最大值,否则罗马音还在填、行就被提前定格。

    do {
        let w1 = SyncedLyricWord(text: "aa", startMs: 1000, durationMs: 500)
        let w2 = SyncedLyricWord(text: "bb", startMs: 1500, durationMs: 500)
        expectEqual(KaraokeFill.lineFillSettledMs(words: [w1], groups: nil), 1540,
                    "lineFillSettledMs: 单词阈值 = start + 时长×(1+软化带)")
        expectEqual(KaraokeFill.lineFillSettledMs(words: [SyncedLyricWord(text: "a", startMs: 1000, durationMs: 10)], groups: nil), 1087,
                    "lineFillSettledMs: 极短词按 minWordDurationMs 地板算")
        expectEqual(KaraokeFill.lineFillSettledMs(words: [w1, w2], groups: nil), 2040,
                    "lineFillSettledMs: 整行取所有词的最大值")
        let group = SyncedLyricWordGroup(id: 0, words: [w1, w2], romanization: "aabb")
        expectEqual(KaraokeFill.lineFillSettledMs(words: [w1, w2], groups: [group]), 2080,
                    "lineFillSettledMs: 整组伪词(跨度 1000)的阈值 2080 盖过词级最大值 2040")
        // 长音强调在词唱完时归零,不延后定格:(1000, 2000) 仍按填色定格在 3160。
        let held = SyncedLyricWord(text: "lone", startMs: 1000, durationMs: 2000)
        expectEqual(KaraokeFill.lineFillSettledMs(words: [held], groups: nil), 3160,
                    "lineFillSettledMs: 长音强调不延后定格")
    }

    // ---- KaraokeLift: 歌词窗口里正在唱的词往上浮(Apple Music 实测拟合的阻尼弹簧) ----
    do {
        expectEqual(KaraokeLift.progress(elapsedMs: 0), 0, "lift: 开唱那一刻还没浮")
        expectEqual(KaraokeLift.progress(elapsedMs: 120) < 0.12, true, "lift: 起步慢慢加速")
        expectEqual(abs(KaraokeLift.progress(elapsedMs: 436) - 0.5) < 0.02, true, "lift: 约 0.44 秒浮到一半")
        expectEqual(abs(KaraokeLift.progress(elapsedMs: 934) - 0.9) < 0.02, true, "lift: 约 0.93 秒浮到九成")
        expectEqual(KaraokeLift.progress(elapsedMs: Double(KaraokeLift.durationMs)), 1, "lift: 到时长正好到顶")
        let samples = stride(from: 0.0, through: Double(KaraokeLift.durationMs), by: 10)
            .map { KaraokeLift.progress(elapsedMs: $0) }
        expectEqual(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 }, true, "lift: 一路往上、不回落")
        // 短词跟长词同一条曲线:定格要等最后一个词唱完再浮一整段。
        let line = [SyncedLyricWord(text: "has ", startMs: 1000, durationMs: 250),
                    SyncedLyricWord(text: "gone", startMs: 1250, durationMs: 900)]
        expectEqual(KaraokeLift.lineSettledMs(words: line), 2150 + KaraokeLift.durationMs,
                    "lift: 一行等最后一个词唱完、再浮到顶才定格")
    }

    // ---- LyricsWordEmphasis: 歌词窗口的长音强调(Apple Music 实测参数,只对拉丁字母的词) ----
    do {
        let why = SyncedLyricWord(text: "Why, ", startMs: 0, durationMs: 800)
        let lone = SyncedLyricWord(text: "lone", startMs: 800, durationMs: 4110)
        let spans = LyricsWordEmphasis.spans(for: [why, lone])
        expectEqual(spans[0], nil, "emphasis: 800ms 的词不强调")
        expectEqual(spans[1], LyricsWordEmphasis.Span(startMs: 800, endMs: 4910), "emphasis: 4.1 秒的词强调")

        // 音节拆开、中间没有空格的 token 合成一个词,整词共用同一个强调区间。
        let a = SyncedLyricWord(text: "a", startMs: 0, durationMs: 300)
        let rest = SyncedLyricWord(text: "lone ", startMs: 300, durationMs: 1800)
        let merged = LyricsWordEmphasis.spans(for: [a, rest])
        expectEqual(merged[0], LyricsWordEmphasis.Span(startMs: 0, endMs: 2100), "emphasis: 音节合成一个词")
        expectEqual(merged[1], merged[0], "emphasis: 同一个词的 token 共用区间")

        let kai = SyncedLyricWord(text: "開", startMs: 0, durationMs: 3280)
        let te = SyncedLyricWord(text: "て", startMs: 0, durationMs: 2950)
        expectEqual(LyricsWordEmphasis.spans(for: [kai]), [nil], "emphasis: 中文长音不强调")
        expectEqual(LyricsWordEmphasis.spans(for: [te]), [nil], "emphasis: 日文长音不强调")
        expectEqual(LyricsWordEmphasis.spans(for: [SyncedLyricWord(text: "I ", startMs: 0, durationMs: 3000)]), [nil],
                    "emphasis: 单个字母的词不强调")
        expectEqual(LyricsWordEmphasis.spans(for: [SyncedLyricWord(text: "beautifully", startMs: 0, durationMs: 3000)]), [nil],
                    "emphasis: 超过 7 个字母的词不强调")

        let span = LyricsWordEmphasis.Span(startMs: 1000, endMs: 5110)
        expectEqual(LyricsWordEmphasis.frame(for: span, atMs: 1000), .none, "emphasis: 开唱之前没有效果")
        let scalePeak = LyricsWordEmphasis.frame(for: span, atMs: 1000 + Int(4110 * 0.6))
        expectEqual(abs(scalePeak.scale - (1 + min(0.07, 0.02 + 0.011 * 4.11))) < 1e-9, true,
                    "emphasis: 55%–70% 放大在峰值")
        let glowPeak = LyricsWordEmphasis.frame(for: span, atMs: 1000 + Int(4110 * 0.82))
        expectEqual(abs(glowPeak.glow - 0.55) < 1e-9, true, "emphasis: 80%–85% 辉光最亮")
        let mid = LyricsWordEmphasis.frame(for: span, atMs: 1000 + 4110 / 2)
        expectEqual(abs(mid.extraLift - 1) < 1e-3, true, "emphasis: 额外上浮在词的一半处最高")
        let tail = LyricsWordEmphasis.frame(for: span, atMs: 5100)
        expectEqual(tail.scale < 1.001 && tail.glow < 0.01 && tail.extraLift < 0.01, true,
                    "emphasis: 唱完前三样都已收回")
        expectEqual(LyricsWordEmphasis.frame(for: span, atMs: 5110), .none, "emphasis: 唱完之后没有效果")

        // 逐字形错开:音节拆开的词按整词数字形,标点也算一个。
        let slots = LyricsWordEmphasis.glyphSlots(for: [why, a, rest], spans: [nil, merged[0], merged[1]])
        expectEqual(slots, [nil, .init(offset: 0, count: 5), .init(offset: 1, count: 5)],
                    "emphasis: 每个 token 知道自己从整词第几个字形开始")
        expectEqual(LyricsWordEmphasis.glyphCount("be? "), 3, "emphasis: 问号算一个字形,空格不算")

        // 1.5 秒、4 个字形:一步 187.5ms(Apple 实测约 190ms),最后一个字形正好在词尾收完。
        let held = LyricsWordEmphasis.Span(startMs: 1000, endMs: 2500)
        let first = LyricsWordEmphasis.glyphWindow(for: held, glyph: 0, of: 4)
        let last = LyricsWordEmphasis.glyphWindow(for: held, glyph: 3, of: 4)
        expectEqual(first.startMs, 1000, "emphasis: 第一个字形跟词一起起动")
        expectEqual(abs(last.startMs - 1562.5) < 1e-9, true, "emphasis: 每个字形晚一步(词长的 12.5%)")
        expectEqual(abs(last.startMs + last.lengthMs - 2500) < 1e-9 && first.lengthMs == last.lengthMs, true,
                    "emphasis: 每个字形窗口一样长,最后一个字形在词尾收完")
        let seventh = LyricsWordEmphasis.glyphWindow(for: held, glyph: 6, of: 7)
        expectEqual(abs(seventh.startMs - 1750) < 1e-9, true, "emphasis: 字形多时整排错开封顶半个词长")

        // 第一个字形已经在抬、最后一个还没动;唱完时每个字形都收回。
        expectEqual(LyricsWordEmphasis.glyphFrame(for: held, glyph: 0, of: 4, atMs: 1400).extraLift > 0.5, true,
                    "emphasis: 第一个字形先抬")
        expectEqual(LyricsWordEmphasis.glyphFrame(for: held, glyph: 3, of: 4, atMs: 1400), .none,
                    "emphasis: 最后一个字形还没轮到")
        expectEqual((0..<4).allSatisfy { LyricsWordEmphasis.glyphFrame(for: held, glyph: $0, of: 4, atMs: 2500) == .none },
                    true, "emphasis: 逐字形三样也在词尾全部收回")
    }

    // ---- LyricDuet: 对唱歌词的左右分栏 ----
    //
    // 用例全部照真实数据写:演唱者信息是**塞在正文里的前缀**(男：/女：/合：),而且只有部分行
    // 带标记(《真爱等一下 (feat. 蔡健雅)》65 行里 22 行),其余按"一个标记管到下一个标记"延续。
    do {
        let D = LyricDuet.self

        // ---- splitLabel: 只认形状,不判断这个标签是不是演唱者 ----
        expectEqual(D.splitLabel("男：周末守着烤箱")?.label, "男", "对唱: 全角冒号识别")
        expectEqual(D.splitLabel("男：周末守着烤箱")?.rest, "周末守着烤箱", "对唱: 前缀从正文里剥掉")
        expectEqual(D.splitLabel("女: 偏爱年轻女伴")?.rest, "偏爱年轻女伴", "对唱: 半角冒号+空格")
        expectEqual(D.splitLabel("合：何时想戒掉流浪")?.label, "合", "对唱: 合唱标记")
        expectEqual(D.splitLabel("男声：测试")?.rest, "测试", "对唱: 标签整段取到冒号(男声 不是 男+声)")
        expectEqual(D.splitLabel("情人节也落单") == nil, true, "对唱: 无冒号的行没有标签")
        // 标签里不许有空白/标点 —— 这是"标签"跟"带冒号的歌词句子"唯一的形状差别
        expectEqual(D.splitLabel("Baby, I said: hello") == nil, true, "对唱: 含标点的长句不是标签")
        expectEqual(D.splitLabel("Chris Tucker: Oh man") == nil, true, "对唱: 含空格的全名不当标签(已知取舍)")
        expectEqual(D.splitLabel("一二三四五六七八九十一：x") == nil, true, "对唱: 标签超过 10 字不认")
        // prefixCount 以**原串**为准(逐字路径按它跨词剥),含冒号和冒号后的空格
        expectEqual(D.splitLabel("男：周末")?.prefixCount, 2, "对唱: prefixCount 含冒号")
        expectEqual(D.splitLabel("女: 偏爱")?.prefixCount, 3, "对唱: prefixCount 含冒号后空格")

        // ---- speakers(in:): 整份判定,已知声部词直通、人名要过闸 ----
        // 已知声部词单独出现就算数
        expectEqual(D.speakers(in: ["男：一", "女：二"]), Set(["男", "女"]), "对唱: 男/女 直接算演唱者")
        // 署名行不算 —— 「词/曲」既不是已知声部词,也过不了下面那道闸
        expectEqual(D.speakers(in: ["词：葛大为", "曲：陶喆/蔡健雅", "真歌词"]).isEmpty, true,
                    "对唱: 一次性的署名标签不算演唱者")
        // 人名标记:≥2 个不同 + 合计 ≥3 处 + 至少一个重复,三条都满足才算
        do {
            // 《圣诞星》的真实形态:周杰伦 x2 + 杨瑞代 x1
            let s = D.speakers(in: ["周杰伦：", "一", "杨瑞代：", "二", "周杰伦：", "三"])
            expectEqual(s, Set(["周杰伦", "杨瑞代"]), "对唱: 人名标记过闸(2 个/3 处/有重复)")
        }
        do {
            // 《好走不见》的真实形态:Rap x1 + Rap2 x1 —— 段落标记,只有 2 处,不该算
            let s = D.speakers(in: ["Rap：", "一", "Rap2：", "二"])
            expectEqual(s.isEmpty, true, "对唱: 只有 2 处的一次性标记不算")
        }
        do {
            // 《红尘客栈》的真实形态:5 个标签各 1 次 —— 职员表,每个角色只出现一次
            let s = D.speakers(in: ["执行制作：甲", "录音师：乙", "混音师：丙", "录音室：丁", "混音室：戊", "歌词"])
            expectEqual(s.isEmpty, true, "对唱: 都不重复的多标签是职员表,不是对唱")
        }
        do {
            // 《Wonderful Tonight》译文的真实形态:「我说」x3 +「然后她问我」x2 —— 计数够,
            // 但它们是叙事句不是名字,靠 nonNameCharacters 挡住
            let s = D.speakers(in: ["我说：是的", "然后她问我：好吗", "我说：好", "然后她问我：真的", "我说：真的"])
            expectEqual(s.isEmpty, true, "对唱: 含代词/动词的叙事标签不是演唱者")
        }
        do {
            // 漏网的乐器署名:计数可能凑够,但词根挡住
            let s = D.speakers(in: ["小号：涂", "小打击乐器组：Joni", "小号：涂"])
            expectEqual(s.isEmpty, true, "对唱: 乐器/职能词根不是演唱者")
        }

        // ---- strippingKnownLabel: 译文/罗马音行的标签剥离 ----
        // 正文行的标签由 plan/planWords 剥,译文和罗马音走的是另一条路,得单独剥一次。
        do {
            let speakers = Set(["v1", "v2"])
            // 真实形态(《Heal the World》):TTML 的 agent 是小写 v1,机器翻译回吐的是大写 V1
            expectEqual(D.strippingKnownLabel("V1：留出一点空间", speakers: speakers), "留出一点空间",
                        "译文剥标签: 大小写不敏感(原文 v1 / 译文 V1)")
            expectEqual(D.strippingKnownLabel("v1：Make a little space", speakers: speakers),
                        "Make a little space", "译文剥标签: 原样小写也剥")
            // 只剥这一份歌词自己认定过的标签,别见到"短标签 + 冒号"就动手
            expectEqual(D.strippingKnownLabel("他说：我不走了", speakers: speakers), "他说：我不走了",
                        "译文剥标签: 不在 speakers 里的一律不碰(真句子)")
            expectEqual(D.strippingKnownLabel("Rap：欢迎来到我的房间", speakers: speakers),
                        "Rap：欢迎来到我的房间", "译文剥标签: 没被判成演唱者的段落标记不剥")
            // 剥完什么都不剩的行保持原样:那种行正文侧会被整行丢掉,译文跟着按时间戳落空即可,
            // 在这里造一个空串出来反而要下游每处都防一遍。
            expectEqual(D.strippingKnownLabel("v1：", speakers: speakers), "v1：",
                        "译文剥标签: 剥完为空的不动")
            expectEqual(D.strippingKnownLabel("v1：x", speakers: []), "v1：x",
                        "译文剥标签: 这首歌没认出演唱者就不剥")
        }
        do {
            // 串烧 Live 的真实形态(《大笨钟+暗号+彩虹+龙卷风 (Live)》):每首各带一份署名,
            // 于是「词」x4「曲」x4 —— 计数三条全过,只能靠 exactCreditLabels 在形状这层拦。
            // 这条是回归护栏:漏掉单字署名词的话,全库扫描能抓到两首串烧被误判。
            let s = D.speakers(in: [
                "词：方文山", "曲：周杰伦", "歌词一",
                "词：方文山", "曲：周杰伦", "歌词二",
                "词：黄俊郎", "曲：周杰伦", "歌词三",
                "词：方文山", "曲：周杰伦", "歌词四",
            ])
            expectEqual(s.isEmpty, true, "对唱: 串烧 Live 里重复出现的单字署名词不是演唱者")
        }
        do {
            // 反例:单字署名词只能**等值**排除 ——「曲」是姓,「曲婉婷」得照样认出来
            let s = D.speakers(in: ["曲婉婷：一", "李健：二", "曲婉婷：三"])
            expectEqual(s, Set(["曲婉婷", "李健"]), "对唱: 姓「曲」的人名不被单字署名词误杀")
        }
        do {
            // 整份闸是全份一起过的:真演唱者把门槛顶开之后,同一份里的署名残余不能跟着被收编。
            // 收编 = 拿到署名过滤豁免 = 那行既不被删、又被剥掉前缀,变成一行假歌词「某某」。
            // 审查发现的活回归,回归护栏。
            let s = D.speakers(in: [
                "周杰伦：", "一", "阿信：", "二", "周杰伦：", "三",
                "和声：陈某某", "监制：李某某", "母带处理：王某某",
            ])
            expectEqual(s, Set(["周杰伦", "阿信"]),
                        "对唱: 真演唱者顶开门槛后,同份里的署名残余不被连带收编")
        }

        // 标记向后延续 + 按出现顺序分左右(不写死性别)
        do {
            let markers: [String?] = [nil, "男", nil, nil, "女", nil, "合", nil, "男"]
            let sides = D.sides(for: markers)
            expectEqual(sides[0], nil, "对唱: 第一个标记之前没有对唱信息(不是靠左)")
            expectEqual(sides[1], .leading, "对唱: 先出现的那位靠左")
            expectEqual(sides[2], .leading, "对唱: 标记向后延续")
            expectEqual(sides[3], .leading, "对唱: 标记继续延续")
            expectEqual(sides[4], .trailing, "对唱: 第二位靠右")
            expectEqual(sides[5], .trailing, "对唱: 第二位的延续")
            expectEqual(sides[6], .center, "对唱: 合唱居中")
            expectEqual(sides[7], .center, "对唱: 合唱也向后延续")
            expectEqual(sides[8], .leading, "对唱: 回到第一位仍然靠左")
        }
        // 女声先开口的歌:靠左的是**她**,不是按性别写死
        do {
            let sides = D.sides(for: ["女", "男"])
            expectEqual(sides[0], .leading, "对唱: 女声先开口时她靠左")
            expectEqual(sides[1], .trailing, "对唱: 后出现的男声靠右")
        }
        // 同义归并:同一位歌手的两种写法必须始终同侧(amll-ttml-db 提交规范的硬要求)
        do {
            expectEqual(D.identity(of: "男声"), "男", "对唱身份: 男声 归并成 男")
            expectEqual(D.identity(of: "男合"), "男", "对唱身份: 男合 归并成 男")
            expectEqual(D.identity(of: "Female"), "女", "对唱身份: Female 归并成 女")
            expectEqual(D.identity(of: "周杰伦"), "周杰伦", "对唱身份: 人名原样")
            let sides = D.sides(for: ["男", "男声", "女"])
            expectEqual(sides[0], .leading, "对唱身份: 男 靠左")
            expectEqual(sides[1], .leading, "对唱身份: 男声 跟 男 同一个人,还是靠左")
            expectEqual(sides[2], .trailing, "对唱身份: 女 才是第二位,靠右")
        }
        // 补齐 speakerLabels 缺的那 12 个 —— 它们此前既不被删也不被认,原样显示成脏行
        do {
            let s = D.speakers(in: ["旁白：从前有座山", "男：一", "女：二", "口白：完"])
            expectEqual(s.contains("旁白"), true, "对唱: 旁白 是认得的声部词")
            expectEqual(s.contains("口白"), true, "对唱: 口白 是认得的声部词")
            let sides = D.sides(for: ["旁白", "男", "女"])
            expectEqual(sides[0], .center, "对唱: 口白类居中,不占左右席位")
            expectEqual(sides[1], .leading, "对唱: 口白之后 男 仍是第一位")
            expectEqual(sides[2], .trailing, "对唱: 女 是第二位")
        }
        // 身份数下限:少于两个能分左右的身份,整首不判左右(丢行/剥前缀照旧,那是另一件事)
        do {
            expectEqual(D.sides(for: ["合", nil, "合"]).compactMap { $0 }.isEmpty, true,
                        "对唱: 只有合唱标记时没有左右可言")
            expectEqual(D.sides(for: ["男", nil, "男"]).compactMap { $0 }.isEmpty, true,
                        "对唱: 只有一位歌手时不判左右(否则单人歌在悬浮窗上会从居中变靠左)")
            expectEqual(D.sides(for: ["男", "合", "男"]).compactMap { $0 }.isEmpty, true,
                        "对唱: 一位歌手 + 合唱仍然不够两个身份")
            expectEqual(D.sides(for: ["v1", nil, "v2"])[2], .trailing,
                        "对唱: TTML 的匿名声部 v1/v2 是认得的身份")
            expectEqual(D.speakers(in: ["v1：一", "v2：二"]), Set(["v1", "v2"]),
                        "对唱: 匿名声部直通整份闸(agent 是上游权威标注)")
        }
        // 整首的比例闸:左右两边唱得少的那一边不到一成(结构化歌词源给几乎一个人唱完的歌标的第二位,只有一两句),
        // 整首当没有对唱信息;刚好一成照旧分左右。见 08 章决策 67。
        do {
            func song(_ v1: Int, _ v2: Int) -> [String?] {
                ["v1"] + Array(repeating: nil, count: v1 - 1) + ["v2"] + Array(repeating: nil, count: v2 - 1)
            }
            expectEqual(D.sides(for: song(80, 1)).compactMap { $0 }.isEmpty, true,
                        "对唱比例: 80 句对 1 句不按对唱排(The System《Don't Disturb This Groove》那种)")
            expectEqual(D.sides(for: song(91, 9)).compactMap { $0 }.isEmpty, true, "对唱比例: 9% 不算对唱")
            expectEqual(D.sides(for: song(90, 10)).last, .trailing, "对唱比例: 刚好一成照旧分左右")
            expectEqual(D.sides(for: song(42, 15))[42], .trailing, "对唱比例: 真对唱(26%)照旧分左右")
            // 合唱和第一个标记之前的行不进句数:不然一首大半是合唱的歌,两位独唱各一两句也会被算成"太少"。
            let withChorus: [String?] = ["v1", nil, "合"] + Array(repeating: nil, count: 30) + ["v2", nil]
            expectEqual(D.sides(for: withChorus).first, .leading, "对唱比例: 合唱行不算进左右的句数")
            // 独占一行、剥完会丢的标记行不算句数:12 句对 1 句是 1/13,不到一成;把两行标记也算上就成了 2/15,会被误放过。
            let standalone = ["男："] + Array(repeating: "你什么都没有", count: 12) + ["女：", "电话开始躲"]
            expectEqual(D.plan(lineTexts: standalone).dropped.filter { $0 }.count, 2, "对唱比例: 两行独占标记都会丢")
            expectEqual(D.plan(lineTexts: standalone.map { $0 == "男：" ? "男：开场" : $0 } + ["电话开始躲"])
                            .sides.last, .trailing, "对唱比例: 13 句对 2 句(2/15)照旧分左右")
            expectEqual(D.plan(lineTexts: standalone).sides.compactMap { $0 }.isEmpty, true,
                        "对唱比例: 独占一行的标记行不算句数")
            expectEqual(D.hasBalancedVoices([.leading, .leading, .trailing, nil, .center], counted: [true, true, false, true, true]),
                        false, "对唱比例: counted 为假的行不算(剩下 2 对 0)")
            expectEqual(D.hasBalancedVoices([.leading, .trailing], counted: nil), true, "对唱比例: 不给 counted 时每行都算")
        }
        // 剥离与定边是两件事:身份不够也照样剥前缀、丢独占行
        do {
            let plan = D.plan(lineTexts: ["合：", "何时想戒掉流浪", "普通一行"])
            expectEqual(plan.dropped, [true, false, false], "对唱: 身份不够也照样丢掉独占标记行")
            expectEqual(plan.sides.compactMap { $0 }.isEmpty, true, "对唱: 但不判左右")
        }
        // group 不参与左右交替(AMLL 同款):「男-合-女」不能因为中间的合唱把侧算反
        do {
            let sides = D.sides(for: ["男", "合", "女", "合", "男"])
            expectEqual(sides[0], .leading, "对唱: 男 靠左")
            expectEqual(sides[1], .center, "对唱: 合 居中")
            expectEqual(sides[2], .trailing, "对唱: 合唱不打乱交替,女 仍是第二位靠右")
            expectEqual(sides[4], .leading, "对唱: 回到男 仍靠左")
        }
        // 整首没有标记的歌:全是 nil。这一条是**回归护栏** —— 混成 .leading 的话,悬浮窗上
        // 每一首普通歌都会从居中变成靠左。
        do {
            let sides = D.sides(for: [nil, nil, nil])
            expectEqual(sides.compactMap { $0 }.isEmpty, true, "对唱: 没有标记的歌全程无对唱信息")
        }
        // plan:剥正文 + 定边 + 标出该丢的行,一次算完
        do {
            let plan = D.plan(lineTexts: ["男：周末守着烤箱", "情人节也落单", "女：偏爱年轻女伴"])
            expectEqual(plan.texts, ["周末守着烤箱", "情人节也落单", "偏爱年轻女伴"], "对唱: plan 剥掉全部前缀")
            expectEqual(plan.sides, [.leading, .leading, .trailing], "对唱: plan 定边")
            expectEqual(plan.dropped, [false, false, false], "对唱: 行内前缀不丢行")
        }
        // 独占一行的标记(《说好不哭》的真实形态):剥完为空 → 整行丢掉,但**归属照样延续**
        do {
            let plan = D.plan(lineTexts: ["周杰伦：", "没有了联络", "阿信：", "电话开始躲", "周杰伦：", "你什么都没有"])
            expectEqual(plan.dropped, [true, false, true, false, true, false], "对唱: 独占标记行整行丢掉")
            expectEqual(plan.sides, [.leading, .leading, .trailing, .trailing, .leading, .leading],
                        "对唱: 独占标记的归属延续到下一个标记")
            expectEqual(plan.texts[1], "没有了联络", "对唱: 独占标记的下一行正文不受影响")
        }

        // ---- planWords: 逐字路径。标记在真实 YRC 里会被拆成好几个词 ----
        func w(_ start: Int, _ dur: Int, _ t: String) -> LyricWord {
            LyricWord(startMs: start, durationMs: dur, text: t)
        }
        do {
            // 《好好说再见》的真实形态:`(881,30)男` `(911,40)：` `(951,..)我` ——
            // 标记独立成词、冒号又是另一个词。旧实现只看第一个词,"男" 匹配不上 "男："。
            let lines = [
                LyricLineWords(timeMs: 881, words: [w(881, 30, "男"), w(911, 40, "："), w(951, 200, "我"), w(1151, 200, "爱")]),
                LyricLineWords(timeMs: 31038, words: [w(31038, 170, "女"), w(31208, 170, "："), w(31378, 200, "时"), w(31578, 200, "间")]),
            ]
            let plan = D.planWords(lines)
            expectEqual(plan.lines[0].words.map(\.text), ["我", "爱"], "对唱逐字: 标记独立成词也能剥掉")
            expectEqual(plan.lines[0].words[0].startMs, 951, "对唱逐字: 剥完首词的时间戳是真正第一个字的")
            expectEqual(plan.sides, [.leading, .trailing], "对唱逐字: 定边")
            expectEqual(plan.dropped, [false, false], "对唱逐字: 有正文的行不丢")
        }
        do {
            // 粘连形态:`男：周` 是一个词,扛着「周」的发声时间 —— 只能改文本,不能删词
            let lines = [
                LyricLineWords(timeMs: 21155, words: [w(21155, 180, "男：周"), w(21335, 320, "末")]),
                LyricLineWords(timeMs: 40310, words: [w(40310, 180, "女：偏"), w(40490, 320, "爱")]),
            ]
            let plan = D.planWords(lines)
            expectEqual(plan.lines[0].words.map(\.text), ["周", "末"], "对唱逐字: 粘连形态只改文本不删词")
            expectEqual(plan.lines[0].words[0].startMs, 21155, "对唱逐字: 粘连词保留原时间戳")
            expectEqual(plan.lines[0].words[0].durationMs, 180, "对唱逐字: 粘连词保留原时长")
        }
        do {
            // 人名逐字拆开 + 独占一行:`周` `杰` `伦` `：` 整行剥空 → 丢掉
            let lines = [
                LyricLineWords(timeMs: 24838, words: [w(24838, 154, "周"), w(24992, 204, "杰"), w(25196, 205, "伦"), w(25401, 255, "：")]),
                LyricLineWords(timeMs: 26499, words: [w(26499, 203, "没"), w(26702, 255, "有")]),
                LyricLineWords(timeMs: 113700, words: [w(113700, 200, "阿"), w(113900, 200, "信"), w(114100, 200, "：")]),
                LyricLineWords(timeMs: 114800, words: [w(114800, 200, "电"), w(115000, 200, "话")]),
                LyricLineWords(timeMs: 172200, words: [w(172200, 154, "周"), w(172354, 204, "杰"), w(172558, 205, "伦"), w(172763, 255, "：")]),
                LyricLineWords(timeMs: 173500, words: [w(173500, 200, "你"), w(173700, 200, "什")]),
            ]
            let plan = D.planWords(lines)
            expectEqual(plan.dropped, [true, false, true, false, true, false], "对唱逐字: 独占标记行整行丢掉")
            expectEqual(plan.sides, [.leading, .leading, .trailing, .trailing, .leading, .leading],
                        "对唱逐字: 人名标记的归属延续")
            expectEqual(plan.lines[1].words.map(\.text), ["没", "有"], "对唱逐字: 正文行不受影响")
        }
        do {
            // 回归护栏:普通歌(没有任何标记)逐字路径一个词都不能少
            let lines = [
                LyricLineWords(timeMs: 1000, words: [w(1000, 200, "情"), w(1200, 200, "人")]),
                LyricLineWords(timeMs: 2000, words: [w(2000, 200, "节"), w(2200, 200, "也")]),
            ]
            let plan = D.planWords(lines)
            expectEqual(plan.lines.map { $0.words.map(\.text) }, [["情", "人"], ["节", "也"]], "对唱逐字: 普通歌原样不动")
            expectEqual(plan.dropped, [false, false], "对唱逐字: 普通歌一行不丢")
            expectEqual(plan.sides.compactMap { $0 }.isEmpty, true, "对唱逐字: 普通歌没有对唱信息")
        }
    }

    // ---- KaraokeFill ----
    //
    // 逐字填色的数值部分。这段算法之前混在 LyricsOverlayView 里，每次改都只能盯着屏幕看
    // 对不对；下面每一条都对应一个真出过的 bug。
    do {
        func word(_ start: Int, _ dur: Int) -> SyncedLyricWord {
            SyncedLyricWord(text: "x", startMs: start, durationMs: dur)
        }
        func rounded(_ stops: [KaraokeFill.Stop]) -> [[Double]] {
            stops.map { [($0.location * 10000).rounded() / 10000, ($0.intensity * 10000).rounded() / 10000] }
        }

        // fillFraction 故意**不**夹到 [0,1]：夹住的话，一句里所有还没唱到的字都会得到 0，
        // 跟"刚好唱到最前一刻"无法区分，于是每个未唱字的开头都会冒出一小截高亮。
        expectEqual(KaraokeFill.fillFraction(for: word(1000, 500), atMs: 0) < 0, true,
                    "KaraokeFill: 还没唱到的字必须给负数,不能夹成 0")
        expectEqual(KaraokeFill.fillFraction(for: word(1000, 500), atMs: 2000) > 1, true,
                    "KaraokeFill: 早就唱完的字必须大于 1")
        expectEqual(KaraokeFill.fillFraction(for: word(1000, 500), atMs: 1250), 0.5,
                    "KaraokeFill: 正中间是 0.5")

        // durationMs=0 的极短词（英文歌词常见）按下限算，否则瞬间 0→1 会很跳。
        expectEqual(KaraokeFill.fillFraction(for: word(0, 0), atMs: 40), 0.5,
                    "KaraokeFill: durationMs=0 按 minWordDurationMs 下限算")

        // 离得远的字：整片暗色，不能有任何过渡带残留。
        expectEqual(rounded(KaraokeFill.stops(left: -0.5, right: -0.34)),
                    [[0, 0], [1, 0]], "KaraokeFill: 还没唱到 → 整片暗色")
        // 唱完很久的字：整片亮色。
        expectEqual(rounded(KaraokeFill.stops(left: 1.2, right: 1.36)),
                    [[0, 1], [1, 1]], "KaraokeFill: 早就唱完 → 整片亮色")

        // 正常中间态：亮 → 过渡 → 暗，四个分段点。
        expectEqual(rounded(KaraokeFill.stops(left: 0.2, right: 0.36)),
                    [[0, 1], [0.2, 1], [0.36, 0], [1, 0]],
                    "KaraokeFill: 中间态四个分段点")

        // 过渡带跨过左边界：0 这一点的强度要**现算**，不能硬写成 1 —— 否则 0 处同时存在
        // 强度 1 和过渡带算出的另一个值，渲染时互相抢占，边界会闪。
        expectEqual(rounded(KaraokeFill.stops(left: -0.05, right: 0.11)),
                    [[0, 0.6875], [0.11, 0], [1, 0]],
                    "KaraokeFill: 过渡带跨左边界时 0 处强度要现算")
        // 跨右边界同理。
        expectEqual(rounded(KaraokeFill.stops(left: 0.95, right: 1.11)),
                    [[0, 1], [0.95, 1], [1, 0.6875]],
                    "KaraokeFill: 过渡带跨右边界时 1 处强度要现算")

        // 全局不变式，扫一遍整个进度区间：
        //   ① location 单调不减 —— 这正是网页端"提前上色"那个 bug 的判据（渐变 stop 一旦
        //      逆序，渲染层会把它钳回去，视觉上表现为颜色跑到前面去了）
        //   ② location 始终落在 [0,1]
        //   ③ intensity 始终落在 [0,1]
        //   ④ 强度沿着位置单调不增（唱过的在左边，越往右越暗）
        var monotonic = true, inRange = true, intensityOK = true, intensityDesc = true
        for step in -30...130 {
            let fraction = Double(step) / 100
            let s = KaraokeFill.stops(left: fraction - KaraokeFill.wordEdgeSoftenBand,
                                      right: fraction + KaraokeFill.wordEdgeSoftenBand)
            for (i, stop) in s.enumerated() {
                if stop.location < 0 || stop.location > 1 { inRange = false }
                if stop.intensity < 0 || stop.intensity > 1 { intensityOK = false }
                if i > 0 {
                    if stop.location < s[i - 1].location - 1e-12 { monotonic = false }
                    if stop.intensity > s[i - 1].intensity + 1e-12 { intensityDesc = false }
                }
            }
        }
        expectEqual(monotonic, true, "KaraokeFill: stop 位置始终单调不减(逆序=提前上色)")
        expectEqual(inRange, true, "KaraokeFill: stop 位置始终在 [0,1]")
        expectEqual(intensityOK, true, "KaraokeFill: 强度始终在 [0,1]")
        expectEqual(intensityDesc, true, "KaraokeFill: 强度沿位置单调不增")
    }

    // ---- 末字填色必须在换行前填满 ----
    //
    // 现象是「主动调过某首歌的歌词延迟之后,每句歌词最后一点不走完就下一句」。查下来跟偏移
    // 无关(引擎判行和四处填色加的是同一个 offsetMs),是歌词数据本身:"填满"的时刻是
    // 字.start+字.duration,"换行"的时刻是下一行的 timeMs,两个独立的数字。全库实测
    // 667 首/37610 行:25.9% 正好相等、3.0% 真越过、12.2% 余量不足 120ms —— 合计约四成。

    do {
        let lead = KaraokeFill.lineTailLeadMs      // 140
        let floorMs = KaraokeFill.minTailFillMs    // 120
        func words(_ specs: [(String, Int, Int)]) -> [SyncedLyricWord] {
            specs.map { SyncedLyricWord(text: $0.0, startMs: $0.1, durationMs: $0.2) }
        }
        func tail(_ ws: [SyncedLyricWord], _ next: Int?) -> [Int] {
            KaraokeFill.tailClamped(ws, nextLineStartMs: next).map(\.durationMs)
        }

        // 余量为 0(占全库 25.9%):末字填满与换行同一毫秒 → 压到换行前 lead
        expectEqual(tail(words([("a", 0, 500), ("b", 1000, 500)]), 1500), [500, 500 - lead],
                    "末字: 余量为 0 的行压到换行前 \(lead)ms 填满")
        // 真越过(3.0%,中位 295ms):同样压到换行前 lead
        expectEqual(tail(words([("a", 1000, 1000)]), 1500), [1500 - lead - 1000],
                    "末字: 越过下一行开始的照样压回来")
        // 越过太多:按下限兜住,不做成"啪"地跳满
        expectEqual(tail(words([("a", 1000, 1000)]), 1050), [floorMs],
                    "末字: 压不下去时按 \(floorMs)ms 下限兜住")
        // 余量充足:一个字都不动
        expectEqual(tail(words([("a", 1000, 300)]), 2000), [300],
                    "末字: 余量充足时原样不动")
        // 整首最后一句:没有"换行"这回事
        expectEqual(tail(words([("a", 1000, 5000)]), nil), [5000],
                    "末字: 最后一句不压(没有下一行)")
        // 只动最后一个字,前面的一律不碰
        expectEqual(tail(words([("a", 0, 900), ("b", 900, 900), ("c", 1800, 900)]), 2700),
                    [900, 900, 2700 - lead - 1800],
                    "末字: 只压最后一个字,前面的原样")
        // duration 为 0 的极短词(英文歌词常见)走 minWordDurationMs,压缩不该把它压更短
        expectEqual(tail(words([("a", 1000, 0)]), 9000), [0],
                    "末字: 零时长词余量充足时不动(填色本来就按 80ms 下限走)")
        // 空行不炸
        expectEqual(tail([], 1000), [], "末字: 空词数组安全返回")

        // 压完之后填色必须真的能到 1.0,而且比换行早
        let clamped = KaraokeFill.tailClamped(words([("a", 1000, 500)]), nextLineStartMs: 1500)
        let w = clamped[0]
        expectEqual(KaraokeFill.fillFraction(for: w, atMs: 1500 - lead) >= 1.0, true,
                    "末字: 换行前 \(lead)ms 时填色已经到 1.0")
        expectEqual(KaraokeFill.fillFraction(for: w, atMs: 1500 - lead - 60) < 1.0, true,
                    "末字: 再早 60ms 时还没填满(不是提前一大截就满)")
    }

    // ---- 歌词行状态的判定顺序 ----
    //
    // 这条链的三处硬约束原本只写在三个 View 的注释里,誊了三遍还各自内联了一份实现。
    // 顺序错了不编译报错、不崩,只会长期显示一句似是而非的状态(纯音乐永远"搜索歌词中…"),
    // 所以拿断言钉住。

    do {
        func d(words: Bool = false, line: Bool = false, ad: Bool = false, talk: Bool = false,
               inst: Bool = false, noLyrics: Bool = false, engineDown: Bool = false, netDown: Bool = false,
               content: Bool = false, playing: Bool = true) -> LyricsLineDisplay {
            LyricsLineDisplay.resolve(
                hasWordTiming: words, hasCurrentLine: line, isAdBreak: ad, isRadioTalk: talk,
                isInstrumental: inst, hasNoLyrics: noLyrics, engineNotRunning: engineDown, networkDown: netDown,
                hasLyricsContent: content, isPlaying: playing)
        }

        expectEqual(d(words: true, line: true, content: true), .words, "歌词行: 有逐字数据就唱")
        expectEqual(d(line: true, content: true), .plain, "歌词行: 只有整行文本走 plain")
        expectEqual(d(), .searching, "歌词行: 在放但还没有任何歌词 = 搜索中")
        expectEqual(d(playing: false), .idle, "歌词行: 没在放就什么都不显示")
        expectEqual(d(line: true, content: true, playing: false), .plain,
                    "歌词行: 暂停时仍显示当前这一句")

        // 三条"必须排在谁前面"的硬约束
        expectEqual(d(inst: true), .instrumental, "歌词行: 纯音乐排在「搜索中」前(否则永远转圈)")
        expectEqual(d(ad: true), .adBreak, "歌词行: 广告排在「搜索中」前")
        // 电台口白 / 台卡:开台后有几十秒是主持人说话,没有歌词可搜,这段时间会一直转圈搜。
        expectEqual(d(talk: true), .radioTalk, "歌词行: 电台口白排在「搜索中」前(否则永远转圈)")
        expectEqual(d(talk: true, noLyrics: true), .radioTalk,
                    "歌词行: 口白排在「暂无歌词」前 —— 那段本来就不是歌,说「没有歌词」是答非所问")
        expectEqual(d(ad: true, talk: true), .adBreak, "歌词行: 广告仍然优先(它有跳过键那一整套)")
        expectEqual(d(words: true, line: true, talk: true, content: true), .words,
                    "歌词行: 真有词就唱 —— 口白判定不该压掉已经在唱的那一句")
        expectEqual(d(noLyrics: true, netDown: true), .noLyrics,
                    "歌词行: 「暂无歌词」排在「网络失败」前(搜完了确实没有)")
        expectEqual(d(netDown: true), .networkDown, "歌词行: 「网络失败」排在「搜索中」前")
        expectEqual(d(engineDown: true), .engineNotRunning, "歌词行: 「歌词引擎未运行」排在「搜索中」前(没人去搜)")
        expectEqual(d(engineDown: true, netDown: true), .engineNotRunning,
                    "歌词行: 「歌词引擎未运行」排在「网络失败」前(断网标记是引擎写的,它不在时可能是陈旧的)")
        expectEqual(d(noLyrics: true, engineDown: true), .noLyrics, "歌词行: 缓存里已有的「暂无歌词」照旧作数")
        expectEqual(d(inst: true, engineDown: true), .instrumental, "歌词行: 纯音乐排在「歌词引擎未运行」前")
        expectEqual(d(line: true, engineDown: true, content: true), .plain, "歌词行: 歌词已在手时引擎不在不影响显示")
        expectEqual(d(engineDown: true, playing: false), .idle, "歌词行: 没在放时不报引擎未运行(只替换「搜索中」那一档)")

        // 有词优先于一切状态 —— 跟另外三处展示面保持同一口径
        expectEqual(d(words: true, line: true, ad: true, inst: true, noLyrics: true), .words,
                    "歌词行: 已经有逐字数据时状态位不抢戏")
        // 网络断了但歌词已经在手 = 照常显示,不该报错
        expectEqual(d(line: true, netDown: true, content: true), .plain,
                    "歌词行: 歌词已在手时网络断了不影响显示")
    }

    // ---- 歌词引擎性能审计落地的行为守卫 ----
    do {
        // ① load() 入参指纹早退:同参第二次装载返回 false(整段跳过、缓存保住),任一参数
        //    变化恢复 true。
        let engine = LyricsSyncEngine()
        let lrc = "[00:01.00] hello world\n[00:05.00] second line\n[00:09.00] third line"
        expectEqual(engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: ""),
                    true, "load 指纹: 首次装载返回 true")
        expectEqual(engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: ""),
                    false, "load 指纹: 同参重复装载早退返回 false")
        expectEqual(engine.hasContent, true, "load 指纹: 早退后引擎内容原样保留")
        expectEqual(engine.load(lyrics: lrc, lyricsTr: "[00:01.00] 译文", lyricsRoma: "", lyricsYRC: ""),
                    true, "load 指纹: 任一入参变化恢复全量装载")
        expectEqual(engine.load(lyrics: lrc, lyricsTr: "[00:01.00] 译文", lyricsRoma: "", lyricsYRC: "",
                                trackTitle: "另一首"),
                    true, "load 指纹: 曲名变化也算内容变化(它参与抬头行判定)")

        // ② tickQuery 与四个独立入口逐位一致(含单调推进和倒退 seek 两个方向 —— 单调窗口
        //    记忆化的验证失败路径必须正确回退全扫)。
        let engine2 = LyricsSyncEngine()
        engine2.load(
            lyrics: "[00:01.00] alpha\n[00:10.00] beta\n[00:30.00] gamma",
            lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        // 采样点覆盖:第一句之前 / 各句内 / 长间奏(10s→30s 之间,gapWindow 会亮)/ 倒退。
        for ms in [0, 500, 1_500, 9_999, 12_000, 20_000, 31_000, 2_000, 500, 31_000, 1_500] {
            let r = engine2.tickQuery(atMs: ms)
            expectEqual(r.line, engine2.activeLine(atMs: ms), "tickQuery(\(ms)): line 与 activeLine 一致")
            expectEqual(r.nextText, engine2.upcomingLineText(afterMs: ms),
                        "tickQuery(\(ms)): nextText 与 upcomingLineText 一致")
            expectEqual(r.index, engine2.activeLineIndex(atMs: ms),
                        "tickQuery(\(ms)): index 与 activeLineIndex 一致")
            expectEqual(r.gapIndex, engine2.activeGapIndex(atMs: ms),
                        "tickQuery(\(ms)): gapIndex 与 activeGapIndex 一致")
        }
        expectEqual(engine2.tickQuery(atMs: 1_500).line?.plainText, "alpha", "tickQuery: 命中第一句")
        expectEqual(engine2.tickQuery(atMs: 12_000).line?.plainText, "beta", "tickQuery: 命中第二句")
        expectEqual(engine2.tickQuery(atMs: 0).index, nil, "tickQuery: 第一句之前 index 为 nil")

        // ③ nearestText(经 allLines 的译文贴合观察)改二分后的并列语义与旧线性扫一致:
        //    同距并列取时间戳更晚的那条;同时间戳重复取排在最后的那条。
        let engine3 = LyricsSyncEngine()
        engine3.load(
            lyrics: "[00:01.00] main line",
            // 300ms 与 1700ms 距 1000ms 同为 700(都在容差上),旧扫描后见者胜 → 取 late。
            lyricsTr: "[00:00.30] early\n[00:01.70] late",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine3.allLines(idPrefix: "t").first?.line.translation, "late",
                    "nearestText 并列: 同距取时间戳更晚的那条(旧线性扫语义)")
        let engine4 = LyricsSyncEngine()
        engine4.load(
            lyrics: "[00:01.00] main line",
            lyricsTr: "[00:01.20] first\n[00:01.20] second",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine4.allLines(idPrefix: "t").first?.line.translation, "second",
                    "nearestText 重复时间戳: 取排在最后的那条(旧线性扫语义)")
        let engine5 = LyricsSyncEngine()
        engine5.load(
            lyrics: "[00:01.00] main line",
            lyricsTr: "[00:02.50] too far",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine5.allLines(idPrefix: "t").first?.line.translation, nil,
                    "nearestText 容差: 超过 700ms 不贴")

        // ③.5 说话人标签空行不抢近邻译文/罗马音(对拍坐实的真 bug):
        // 陶喆《All for Joy》原始数据实拍——「合：」独立成行(逐字里是「合」+「：」两个词,
        // 共享同一时间戳)、178ms 后紧跟真歌词行,译文只有一条、几乎贴着真歌词的时间戳
        // (6ms)但同样落在标签行的 700ms 容差内(174ms)。旧行为:两行各自"就近"命中同一条
        // 译文,连续两行显示同一句中文。
        let engineTag = LyricsSyncEngine()
        let tagYRC = "[121936,3302](121936,443,0)Crowds (122379,513,0)roaring (122892,173,0)fills (123065,485,0)the (123550,1688,0)atmosphere \n"
            + "[125676,178](125676,51,0)合(125727,127,0)：\n"
            + "[125856,6271](125856,967,0)Reminds (126823,275,0)me (127098,656,0)that (127754,733,0)games (128487,585,0)are (129072,794,0)more (129866,741,0)than (130607,1520,0)rules\n"
        engineTag.load(
            lyrics: "", lyricsTr: "[02:01.93]人群的咆哮充满了气氛\n[02:05.85]提醒我，游戏不仅仅是规则",
            lyricsRoma: "", lyricsYRC: tagYRC)
        let tagLines = engineTag.allLines(idPrefix: "t")
        // 改:这一行现在**根本不进歌词流**。
        //
        // 上面那段注释描述的是同一个 bug 的下游症状(标签行抢走了近邻译文),当时的修法是
        // isBareSpeakerTag —— 让它别抢,但那一行照样显示。真正的问题是它压根不是一句歌词:
        // 它带着自己的时间戳,到点就在屏幕上顶掉真歌词(全库实测 157 处,《等你下课》里
        // 一行「Gary」挂 23.3 秒)。现在 LyricDuet.planWords 认出"剥完为空"直接整行丢掉,
        // 抢译文的问题跟着一起没了。
        //
        // isBareSpeakerTag 保留不动,当第二道防线:LyricDuet 的整份判据认不出的标签
        // (比如整首只出现一次的人名),那一行仍会留在流里,那时还得靠它别去抢译文。
        expectEqual(tagLines.count, 2, "说话人标签: 「合：」独立成行不是歌词,整行丢掉")
        expectEqual(tagLines[0].line.plainText, "Crowds roaring fills the atmosphere ",
                    "说话人标签: 标签前的真歌词不受影响")
        expectEqual(tagLines[1].line.plainText, "Reminds me that games are more than rules",
                    "说话人标签: 标签后的真歌词补上原来标签行的位置")
        expectEqual(tagLines[1].line.translation, "提醒我，游戏不仅仅是规则",
                    "说话人标签: 真歌词行照常拿到属于自己的译文")
        // side 是 nil 而不是 .center —— 这三行里只有「合」一个标记,认不出第二个身份,
        // 就没有"左右"可言(见 LyricDuet.hasEnoughIdentities)。丢行和定边是两件事:
        // 标记行照样丢掉(上面 count == 2),但整首退回"没有对唱信息"、各视图用自己的兜底。
        // 不这么做的话,只有一个合唱标记的歌会全程居中 —— 悬浮窗兜底本来就是居中(白做),
        // 歌词窗口却会从左对齐凭空变成居中(动了排版)。
        expectEqual(tagLines[1].line.side, nil, "说话人标签: 只认出一个身份时不判左右")

        // 反例:标签后面跟着真内容的行(「合：Hey hey ho ho」)不受影响,该有译文照样有——
        // isBareSpeakerTag 只认"冒号后完全没内容"这一种形状。
        let engineTaggedContent = LyricsSyncEngine()
        engineTaggedContent.load(
            lyrics: "[00:01.00]合：真的歌词内容", lyricsTr: "[00:01.20]真实的翻译",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(engineTaggedContent.allLines(idPrefix: "t").first?.line.translation, "真实的翻译",
                    "说话人标签反例: 冒号后有真内容的行不受影响,照常匹配译文")

        // ③.6 内容匹配优先于时间最近邻(真实坐实:Prince《Christopher Tracy's
        // Parade》网易云的逐字(YRC)和整行(LRC)时间戳系统性漂移 0.7~3.2 秒——机器翻译
        // (lyrics_tr)忠实继承的是整行 LRC 的时间戳,播放时却拿逐字算出来的(漂移过的)
        // 时间去查译文,超过 nearestText 700ms 容差,大部分句子查不到译文。这里用等价的
        // 最小复现:主歌词行标在 1000ms,译文/罗马音精确复制同一个时间戳(引擎的
        // assembleTranslationLRC 保证这个性质——写出来的时间戳直接从源行抄,不是"接近"),
        // 逐字数据把同一句词标在 3000ms(漂移 2000ms,远超 700ms 容差)。旧逻辑会因为超容差
        // 返回 nil(前面 engine5 那组已经钉死这个行为不能变),内容匹配不看时间,只要
        // plainText 对得上就能查到。
        // 占位歌词用希腊字母,理由同上面「下一行罗马音」那块。
        let engineDrift = LyricsSyncEngine()
        engineDrift.load(
            lyrics: "[00:01.00]δριφτ λάιν",
            lyricsTr: "[00:01.00]漂移行的译文",
            lyricsRoma: "[00:01.00]piao yi hang de yi wen",
            lyricsYRC: "[3000,500](3000,300,0)δριφτ (3300,200,0)λάιν")
        expectEqual(engineDrift.allLines(idPrefix: "t").first?.line.translation, "漂移行的译文",
                    "内容匹配: YRC/LRC 时间戳漂移超过容差时,按内容而不是时间找到译文")
        expectEqual(engineDrift.allLines(idPrefix: "t").first?.line.romanization, "piao yi hang de yi wen",
                    "内容匹配: 罗马音同理,按内容匹配不受时间漂移影响")

        // ③.6b 内容匹配要对"空白差异"免疫,不能只对逐字一致才生效(真实坐实:
        // 陈奕迅《冲口而出 (Live)》"若你 想欣赏 有没有 金曲奖"这一行——真实缓存里主 LRC 用
        // NBSP(U+00A0)标换气停顿,YRC 逐字数据在同样的词组边界嵌的是普通空格,两边可读内容
        // 完全一样、只是空白字符种类不同;旧版 contentMatchKey 只用 trimmingCharacters 削两端,
        // 削不掉中间这几个空白,内容匹配因此 miss。更巧的是这一行的 YRC 起始时间比它在主 LRC
        // 里的时间戳晚 706ms——比 nearestText 的 700ms 容差多 6ms,时间兜底也刚好卡在门外,
        // 两条路同时失手,这一行才彻底没有罗马音(不是缺失,是两个近似匹配各差一点点)。这里用
        // 等价的最小复现还原这两个条件:主 LRC 行内嵌 NBSP;YRC 把同一句词标在漂移 706ms 之外
        // 的时间,词组边界改用普通空格。
        let engineNbspVsSpace = LyricsSyncEngine()
        engineNbspVsSpace.load(
            lyrics: "[00:01.000]若你\u{A0}想欣赏\u{A0}有没有\u{A0}金曲奖",
            lyricsTr: "",
            lyricsRoma: "[00:01.000]joek6 nei5 soeng2 jan1 soeng2 jau5 mut6 jau5 gam1 kuk1 zoeng2",
            lyricsYRC: "[1706,1100](1706,100,0)若(1806,100,0)你 (1906,100,0)想(2006,100,0)欣" +
                "(2106,100,0)赏 (2206,100,0)有(2306,100,0)没(2406,100,0)有 (2506,100,0)金" +
                "(2606,100,0)曲(2706,100,0)奖")
        let nbspLine = engineNbspVsSpace.allLines(idPrefix: "t").first?.line
        expectEqual(nbspLine?.romanization,
                    "joek6 nei5 soeng2 jan1 soeng2 jau5 mut6 jau5 gam1 kuk1 zoeng2",
                    "内容匹配: 主LRC用NBSP、YRC词组边界用普通空格时,内容匹配应无视空白差异命中罗马音")
        expectEqual(nbspLine?.wordGroups?.count, 11,
                    "内容匹配: 命中之后逐字对齐应正常生效(11字11音节严格一一对应,不退回整行)")

        // ③.6c 逐字数据把几个汉字记成一个词(Apple Music 粤语歌):加载时按时长均分拆成一字一个词,读音一个音节标一个字
        let engineSplit = LyricsSyncEngine()
        engineSplit.load(
            lyrics: "[00:18.616]望住 我怎麼敢去唱情歌",
            lyricsTr: "",
            lyricsRoma: "[00:18.616]mong6 zyu6 ngo5 zam2 mo1 gam2 heoi3 coeng3 cing4 go1",
            lyricsYRC: "[18616,5881](18616,543,0)望(19159,657,0)住 (20263,1930,0)我怎麼敢去" +
                "(22192,744,0)唱(23370,518,0)情(23888,609,0)歌")
        let splitLine = engineSplit.allLines(idPrefix: "t").first?.line
        expectEqual(splitLine?.words?.map(\.text), ["望", "住 ", "我", "怎", "麼", "敢", "去", "唱", "情", "歌"],
                    "多字词: 拆成一字一个词,词尾空格留在原来那个字上")
        expectEqual(splitLine?.words?[2...6].map(\.startMs), [20263, 20649, 21035, 21421, 21807],
                    "多字词: 按时长均分,首字从原词起点开始")
        expectEqual(splitLine?.words.map { $0[6].startMs + $0[6].durationMs }, 22193, "多字词: 末字收在原词终点")
        expectEqual(splitLine?.wordGroups?.map(\.romanization),
                    ["mong6", "zyu6", "ngo5", "zam2", "mo1", "gam2", "heoi3", "coeng3", "cing4", "go1"],
                    "多字词: 拆开后读音一个音节对一个字")
        let kept = LyricsSyncEngine.splittingHanWords([
            LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 400, text: "東京"),
                                              LyricWord(startMs: 400, durationMs: 200, text: "へ")]),
            LyricLineWords(timeMs: 1000, words: [LyricWord(startMs: 1000, durationMs: 400, text: "OK啦"),
                                                 LyricWord(startMs: 1400, durationMs: 300, text: "好")]),
        ])
        expectEqual(kept.map { $0.words.map(\.text) }, [["東京", "へ"], ["OK啦", "好"]],
                    "多字词: 行里有假名、或词里夹着字母时不拆")

        // ③.6d 逐字数据把相邻两句整行并成一行:它的键是两句键拼起来的,单句键查不到,时间兜底
        // 只会挂上其中一句。合并行要同时带两句的译文;第三句是独立的逐字行,照常按单句键命中。
        let engineMerged = LyricsSyncEngine()
        engineMerged.load(
            lyrics: "[00:10.00]The devil's gotten to me\n[00:12.00]Through this dance\n[00:15.00]I'm full of funky fever",
            lyricsTr: "[00:10.00]恶魔通过这舞步\n[00:12.00]将我掌控\n[00:15.00]我充满放克狂热",
            lyricsRoma: "",
            lyricsYRC: "[9500,4000](9500,2000,0)The devil's gotten to me (11500,2000,0)Through this dance\n" +
                "[15000,2000](15000,2000,0)I'm full of funky fever")
        let mergedLines = engineMerged.allLines(idPrefix: "t").map(\.line)
        expectEqual(mergedLines.first?.translation, "恶魔通过这舞步 将我掌控",
                    "内容匹配: 逐字把两句整行并成一行时,合并行带上两句的译文")
        expectEqual(mergedLines.dropFirst().first?.translation, "我充满放克狂热",
                    "内容匹配: 独立的逐字行照常按单句键命中,不受拼接键影响")

        // 同一句原文出现几次、每次配的译文不一样:每次挂自己那一次的,不挂最后一次的。逐字行起点比整行早一点也照样分得开。
        let engineRepeat = LyricsSyncEngine()
        engineRepeat.load(lyrics: "[00:10.00]I miss you so\n[00:20.00]Other\n[00:30.00]I miss you so",
                          lyricsTr: "[00:10.00]译文一\n[00:20.00]别的\n[00:30.00]译文二",
                          lyricsRoma: "", lyricsYRC: "")
        expectEqual(engineRepeat.allLines(idPrefix: "t").map(\.line.translation), ["译文一", "别的", "译文二"],
                    "内容匹配: 重复的原文句各挂自己那一次的译文(08 章决策 76)")
        let engineRepeatWords = LyricsSyncEngine()
        engineRepeatWords.load(lyrics: "[00:10.00]I miss you so\n[00:20.00]Other\n[00:30.00]I miss you so",
                               lyricsTr: "[00:10.00]译文一\n[00:20.00]别的\n[00:30.00]译文二",
                               lyricsRoma: "",
                               lyricsYRC: "[8800,1000](8800,1000,0)I miss you so\n[19000,1000](19000,1000,0)Other\n" +
                                   "[28800,1000](28800,1000,0)I miss you so")
        expectEqual(engineRepeatWords.allLines(idPrefix: "t").map(\.line.translation), ["译文一", "别的", "译文二"],
                    "内容匹配: 逐字行起点漂开超过容差时,重复句仍按离得最近的那次挂译文")
        let engineRepeatRoma = LyricsSyncEngine()
        engineRepeatRoma.load(lyrics: "[00:10.00]あい\n[00:20.00]こい\n[00:30.00]あい",
                              lyricsTr: "", lyricsRoma: "[00:10.00]ai one\n[00:20.00]koi\n[00:30.00]ai two",
                              lyricsYRC: "")
        expectEqual(engineRepeatRoma.allLines(idPrefix: "t").map(\.line.romanization), ["ai one", "koi", "ai two"],
                    "内容匹配: 重复句的读音同样各挂自己那一次的")

        // 同一时间戳几行整行、几条译文:显示时并成一行,挂这一时刻的全部译文、按先后、不重复。
        let engineSameStart = LyricsSyncEngine()
        engineSameStart.load(lyrics: "[00:10.00]Hello my friend\n[00:10.00]Goodbye my love\n[00:14.00]Next",
                             lyricsTr: "[00:10.00]你好朋友\n[00:10.00]再见爱人\n[00:14.00]下一句",
                             lyricsRoma: "", lyricsYRC: "")
        expectEqual(engineSameStart.allLines(idPrefix: "t").map(\.line.translation), ["你好朋友 再见爱人", "下一句"],
                    "内容匹配: 同一时刻的两行并成一行时带上两条译文,不是最后一条重复两遍(08 章决策 76)")
        let engineSameStart3 = LyricsSyncEngine()
        engineSameStart3.load(lyrics: "[00:10.00]Aa\n[00:10.00]Bb\n[00:10.00]Cc\n[00:14.00]Next",
                              lyricsTr: "[00:10.00]甲\n[00:10.00]乙\n[00:10.00]丙\n[00:14.00]下一句",
                              lyricsRoma: "", lyricsYRC: "")
        expectEqual(engineSameStart3.allLines(idPrefix: "t").first?.line.translation, "甲 乙 丙",
                    "内容匹配: 同一时刻三行并成一行,三条译文都在")
        // 纯 ASCII 走按字节的快路径:补一个不进键的非 ASCII 标点就走通用路径,两条得一样。
        let ascii = (0..<128).map { String(UnicodeScalar(UInt8($0))) }.joined()
        for text in [ascii, "U're (My) Star-Light, 1999!", "  ", ""] {
            expectEqual(LyricsSyncEngine.contentMatchKey(text), LyricsSyncEngine.contentMatchKey(text + "…"),
                        "对键: 纯 ASCII 的快路径跟通用路径同一个键")
        }
        expectEqual(LyricsSyncEngine.contentMatchKey("U're (My) Star, 19!"), "uremystar19", "对键: 只留字母数字、转小写")
        expectEqual(LyricsSyncEngine.pairedSecondary(
            lines: [LyricLine(timeMs: 10, text: "a"), LyricLine(timeMs: 10, text: "b"), LyricLine(timeMs: 20, text: "c")],
            secondary: [LyricLine(timeMs: 10, text: "一"), LyricLine(timeMs: 20, text: "三"), LyricLine(timeMs: 20, text: "三")]),
                    ["一", "一", "三"],
                    "内容匹配: 同一时刻条数对不上时这一时刻的副行拼成一条给每一行,相邻重复的只留一份")

        // ③.6c 内容匹配还要对"标点差异"免疫(现象是 Prince《Cream (Without Rap
        // Monologue)》里带括号和声的句子全都没有译文)。真实缓存坐实:网易云整行 LRC 写
        // "U're so fine (U're so fine)"(ASCII 括号),YRC 逐字数据同一句写 "U're so fine （U're so
        // fine）"(全角括号),两边可读内容一样;而这首歌 YRC 行起点比 LRC 系统性早 1.4~1.6 秒
        // (LRC 53 行 / YRC 49 行,行结构对不上,引擎那边的 rehang 依前提放弃),700ms 的
        // 时间兜底也够不着——所以恰好只有带括号和声的句子没译文。这里按真实数据的形状复现:
        // LRC/译文在 175600ms,YRC 同一句在 174240ms(早 1360ms),括号一边半角一边全角。
        let engineParenStyle = LyricsSyncEngine()
        engineParenStyle.load(
            lyrics: "[02:55.60]U're so fine (U're so fine)",
            lyricsTr: "[02:55.60]你如此耀眼（你如此耀眼）",
            lyricsRoma: "",
            lyricsYRC: "[174240,1500](174240,300,0)U're (174540,300,0)so (174840,300,0)fine " +
                "(175140,300,0)（U're (175440,300,0)so (175740,300,0)fine）")
        expectEqual(engineParenStyle.allLines(idPrefix: "t").first?.line.translation, "你如此耀眼（你如此耀眼）",
                    "内容匹配: LRC 半角括号、YRC 全角括号、时间漂移超容差时,按字母数字内容仍应命中译文")
        // 大小写差异同理("U're" vs "u're" 是同一句词)。
        let engineCase = LyricsSyncEngine()
        engineCase.load(
            lyrics: "[00:01.00]U got the horn",
            lyricsTr: "[00:01.00]号角在手",
            lyricsRoma: "",
            lyricsYRC: "[3000,900](3000,300,0)u (3300,300,0)got (3600,300,0)the horn")
        expectEqual(engineCase.allLines(idPrefix: "t").first?.line.translation, "号角在手",
                    "内容匹配: 大小写差异不该让同一句词查不到译文")

        // 反例:内容对不上(比如逐字重建出来的文本跟整行 LRC 字面不一致)时,内容匹配字典
        // 查不到,老老实实退回时间最近邻——这里查询时间(3000ms)漂移量超过容差,应仍是 nil,
        // 不能因为加了内容匹配就意外放宽了容差本身的语义。
        let engineDriftNoMatch = LyricsSyncEngine()
        engineDriftNoMatch.load(
            lyrics: "[00:01.00]completely different text",
            lyricsTr: "[00:01.00]漂移行的译文",
            lyricsRoma: "", lyricsYRC: "[3000,500](3000,300,0)drifted (3300,200,0)line")
        expectEqual(engineDriftNoMatch.allLines(idPrefix: "t").first?.line.translation, nil,
                    "内容匹配反例: 内容对不上时退回 nearestText,容差语义不受影响")

        // ③.6f 译文只是把原文照抄一遍的行不挂(见 10 章决策 37):去掉标点空白、转小写后相同,或者再繁转简后相同;
        // 差一两个字的照挂(日文「の」译成「的」是真翻译)。按内容配上的、按时间就近找到的都要拦。
        let restated = LyricsSyncEngine()
        restated.load(
            lyrics: "[00:01.00]火箭菜的沙拉有一点苦\n[00:04.00]I think I know\n[00:07.00]Oh oh\n[00:10.00]Sofly\n"
                + "[00:13.00]說好的幸福呢\n[00:16.00]红莲の弓矢\n[00:19.00]你好\n[00:22.00]就近这一句",
            lyricsTr: "[00:01.00]火箭菜的沙拉有一点苦\n[00:04.00]我想我知道\n[00:07.00]Oh oh!\n[00:10.00]so fly\n"
                + "[00:13.00]说好的幸福呢\n[00:16.00]红莲的弓矢\n[00:19.00]你好呀\n[00:22.40]就近这一句",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(restated.allLines(idPrefix: "t").map(\.line.translation),
                    [nil, "我想我知道", nil, nil, nil, "红莲的弓矢", "你好呀", nil],
                    "译文照抄原文: 一样的、只差标点空白大小写或繁简的不挂,真翻译照挂")
        let restatedYRC = LyricsSyncEngine()
        restatedYRC.load(
            lyrics: "[00:01.00]火箭菜的沙拉有一点苦",
            lyricsTr: "[00:01.00]火箭菜的沙拉有一点苦",
            lyricsRoma: "",
            lyricsYRC: "[1000,2000](1000,1000,0)火箭菜的(2000,1000,0)沙拉有一点苦")
        expectEqual(restatedYRC.surfaceTick(.overlay, atMs: 1500).line?.translation, nil,
                    "译文照抄原文: 逐字行同样不挂(悬浮歌词走的是这条)")

        // 译文行带替换字符(源里存坏了)的不挂,同一首里好的照挂(见 10 章决策 74)。
        let garbledTr = LyricsSyncEngine()
        garbledTr.load(
            lyrics: "[00:01.00]They go with the flow\n[00:04.00]Not like us",
            lyricsTr: "[00:01.00]他们随波逐流 \u{FFFD}非我辈\n[00:04.00]不像我们",
            lyricsRoma: "", lyricsYRC: "")
        expectEqual(garbledTr.allLines(idPrefix: "t").map(\.line.translation), [nil, "不像我们"],
                    "译文行带替换字符: 那一行不挂,别的行照挂")

        // ③.6e 内容键查不到时的就近兜底(SecondaryLineFallback):已经显示在原句下面的那条不再挂到不相干的行上;
        // 改过几个字的同一句照挂;附近没有的从没显示过的整行里补。网易云形状:译文跟着整行走,逐字整体晚 1.2 秒。
        func pairing(_ lrc: String, _ tr: String, _ yrc: String, roma: String = "") -> [(String, String?, String?)] {
            let e = LyricsSyncEngine()
            e.load(lyrics: lrc, lyricsTr: tr, lyricsRoma: roma, lyricsYRC: yrc)
            return e.allLines(idPrefix: "p").map { ($0.line.plainText ?? "", $0.line.translation, $0.line.romanization) }
        }
        let adlib = pairing(
            "[00:10.00]You gotta tell me what's your motive\n[00:14.00]No need to sugarcoat a lie",
            "[00:10.00]告诉我你内心意图\n[00:14.00]无需将谎言包裹上糖衣",
            "[11200,1500](11200,1500,0)You gotta tell me what's your motive\n[13500,300](13500,300,0)Yeah\n" +
                "[15200,1500](15200,1500,0)No need to sugarcoat a lie")
        expectEqual(adlib.map(\.1), ["告诉我你内心意图", nil, "无需将谎言包裹上糖衣"],
                    "就近兜底: 语气词行不再挂上已经显示在原句下面的那条译文")
        let variant = pairing(
            "[00:10.00]And no message could have been any clearer\n[00:30.00]And no message could have been any clearer",
            "[00:10.00]这讯息再清晰不过\n[00:30.00]这讯息再清晰不过",
            "[10300,1500](10300,1500,0)No message could have been any clearer\n" +
                "[31200,1500](31200,1500,0)And no message could have been any clearer")
        expectEqual(variant.map(\.1), ["这讯息再清晰不过", "这讯息再清晰不过"],
                    "就近兜底: 同一句改了几个字(另一次出现已按内容认领)照挂,不当成重复")
        let kugou = pairing(
            "[00:58.66]Woo\n[00:58.88]Balls hanging low",
            "[00:58.881]我在游艇上打开香槟酒",
            "[58664,217](58664,217,0)Woo\n[58881,1200](58881,400,0)Balls (59281,400,0)hanging (59681,400,0)low")
        expectEqual(kugou.map(\.1), [nil, "我在游艇上打开香槟酒"],
                    "就近兜底: 整行只精确到 10ms、译文精确到 1ms 时,离译文更近的那一行认领它,语气词行不挂")
        let corrected = pairing(
            "[00:18.00]So every girl that I meet yeah this is what I say",
            "[00:18.00]我会对在这里遇到的每个女孩说",
            "[20000,1500](20000,1500,0)To every girl that I meet here this is what I say")
        expectEqual(corrected.first?.1, "我会对在这里遇到的每个女孩说",
                    "就近兜底: 改了几个字、时间又差出容差的那一句,从没显示过的整行里补上译文")
        let fragment = pairing(
            "[00:18.00]I love it when we cruise together",
            "[00:18.00]和你一起兜风真好",
            "[20000,1500](20000,1500,0)I love it when we cruise")
        expectEqual(fragment.first?.1, nil, "就近兜底: 比整行短太多的半句不补整句的译文")
        let romaSameLength = pairing(
            "[00:18.00]望着天 手牵手", "",
            "[20000,1500](20000,750,0)望著天 (20750,750,0)手牵手", roma: "[00:18.00]wàng zhe tiān shǒu qiān shǒu")
        expectEqual(romaSameLength.first?.2, "wàng zhe tiān shǒu qiān shǒu",
                    "就近兜底: 罗马音在两行一样长(只差字形)时补上")
        let romaLonger = pairing(
            "[00:18.00]风盘旋烟雾弥漫", "",
            "[20000,1500](20000,1500,0)盘旋烟雾弥漫", roma: "[00:18.00]fēng pán xuán yān wù mí màn")
        expectEqual(romaLonger.first?.2 == "fēng pán xuán yān wù mí màn", false,
                    "就近兜底: 罗马音逐字对应,整行多一个字就不补(否则多出一个音)")
        expectEqual(SecondaryLineFallback.similarity("abc", "abc"), 1, "就近兜底: 相似度 同串为 1")
        expectEqual(SecondaryLineFallback.unrelated("yeah", owner: "nonedtosugarcoatalie"), true,
                    "就近兜底: 语气词跟原句不相干")
        expectEqual(SecondaryLineFallback.unrelated("lookingforloveiamhopeless", owner: "lookingforlove"), false,
                    "就近兜底: 原句整句出现在这一行里(多带一句和声)不算不相干")

        // ④ plainText 存储化后语义不变:两种形态、以及"引擎构造时预拼"与"默认推导"一口径。
        let wordLine = SyncedLyricLine(
            romanization: nil, translation: nil, mainText: nil,
            words: [SyncedLyricWord(text: "ab", startMs: 0, durationMs: 100),
                    SyncedLyricWord(text: "cd", startMs: 100, durationMs: 100)],
            wordGroups: nil, side: nil)
        expectEqual(wordLine.plainText, "abcd", "plainText 存储化: words 形态默认推导拼接")
        let mainLine2 = SyncedLyricLine(
            romanization: nil, translation: nil, mainText: "hello",
            words: nil, wordGroups: nil, side: nil)
        expectEqual(mainLine2.plainText, "hello", "plainText 存储化: mainText 形态原样")

        // ⑤ 整行读音与逐词分组共用同一次分词后,两条管线仍然等价:
        //    readingFromSegments(japaneseSegments(x)) ≡ romanize(x, japanese: true)。
        for text in ["今はまだ悲しい", "受話器を取った君", "明日の朝"] {
            let viaSegments = Romanizer.readingFromSegments(
                Romanizer.japaneseSegments(text), original: text)
            expectEqual(viaSegments, Romanizer.romanize(text, japanese: true),
                        "分词管线合一: \(text) 两条管线读音一致")
        }

        // ⑥ WrapLayoutMath 带 rows 的重载与原入口逐位一致(WrapLayout 壳缓存 rows 后走的
        //    是新重载,两条路径必须描述同一套排布)。
        let sizes = [CGSize(width: 40, height: 10), CGSize(width: 40, height: 12),
                     CGSize(width: 40, height: 10), CGSize(width: 90, height: 10)]
        let rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: 100, horizontalSpacing: 2)
        expectEqual(
            WrapLayoutMath.totalSize(rows: rows, maxWidth: 100, verticalSpacing: 3),
            WrapLayoutMath.totalSize(sizes: sizes, maxWidth: 100, horizontalSpacing: 2, verticalSpacing: 3),
            "WrapLayoutMath: totalSize(rows:) 与原入口一致")
        expectEqual(
            WrapLayoutMath.placements(rows: rows, sizes: sizes,
                                      bounds: CGRect(x: 0, y: 0, width: 100, height: 100),
                                      horizontalSpacing: 2, verticalSpacing: 3, rowAlignment: .center),
            WrapLayoutMath.placements(sizes: sizes,
                                      bounds: CGRect(x: 0, y: 0, width: 100, height: 100),
                                      horizontalSpacing: 2, verticalSpacing: 3, rowAlignment: .center),
            "WrapLayoutMath: placements(rows:) 与原入口一致")

        // ⑥b wordGroupCache 按"首词时间戳+行文本"做 key:副歌重复句(同文本、不同时间)各自
        //    拿到自己的时间轴,不再共享第一次出现的词组(对抗审查抓出的预存在 bug)。
        let engineDup = LyricsSyncEngine()
        engineDup.load(
            lyrics: "",
            lyricsTr: "", lyricsRoma: "",
            lyricsYRC: "[10000,2000](10000,500,0)い(10500,500,0)つ(11000,500,0)か\n"
                + "[30000,2000](30000,500,0)い(30500,500,0)つ(31000,500,0)か")
        let dupLines = engineDup.allLines(idPrefix: "dup")
        expectEqual(dupLines.count, 2, "重复句词组: 两行都在")
        expectEqual(dupLines.first?.line.wordGroups?.first?.startMs, 10000,
                    "重复句词组: 第一次出现用自己的时间轴")
        expectEqual(dupLines.last?.line.wordGroups?.first?.startMs, 30000,
                    "重复句词组: 第二次出现不再借用第一次的时间轴")

        // ⑥c parseTimestamp(播放核心审计):formatter 静态化+顺序换成先试无小数秒
        //    (实测 media-control 恒无小数秒)后,两种形态都仍解析正确、垃圾串仍返回 nil。
        expectEqual(MediaControlClient.parseTimestamp("2026-08-20T10:00:00Z") != nil, true,
                    "parseTimestamp: 无小数秒(常态)解析成功")
        expectEqual(MediaControlClient.parseTimestamp("2026-08-20T10:00:00.123Z") != nil, true,
                    "parseTimestamp: 带小数秒兜底解析成功")
        expectEqual(MediaControlClient.parseTimestamp("not a date"), nil,
                    "parseTimestamp: 垃圾串返回 nil")
        expectEqual(MediaControlClient.parseTimestamp(nil), nil, "parseTimestamp: nil 入参")
        expectEqual(MediaControlClient.parseTimestamp("2026-08-20T10:00:00Z"),
                    MediaControlClient.parseTimestamp("2026-08-20T10:00:00.000Z"),
                    "parseTimestamp: 两种写法的同一时刻解析相等")

        // ⑦ KaraokeFill 纯色快路径改静态常量后语义不变;裸起止版 fillFraction 与词版一致。
        expectEqual(KaraokeFill.stops(left: 1.2, right: 1.4), KaraokeFill.allSungStops,
                    "KaraokeFill: left>=1 走全唱常量")
        expectEqual(KaraokeFill.stops(left: -0.4, right: -0.2), KaraokeFill.allUnsungStops,
                    "KaraokeFill: right<=0 走未唱常量")
        let w = SyncedLyricWord(text: "x", startMs: 1000, durationMs: 40) // 40 < minWordDurationMs
        expectEqual(KaraokeFill.fillFraction(for: w, atMs: 1040),
                    KaraokeFill.fillFraction(startMs: 1000, durationMs: 40, atMs: 1040),
                    "KaraokeFill: 裸起止版 fillFraction 与词版一致(含短词下限)")
    }

    // ---- tickQuery.nextSide 独立于当前行分栏(《All Night》悬浮窗"下一句预览"
    // 案)----
    //
    // 副歌逐句男女交替的歌,悬浮窗"下一句预览"要显示在下一句自己那一边:LyricsOverlayView 用的是
    // tickQuery(...).nextSide,它必须取**下一行自己的**标记,不能借当前行的 duetSide、跟当前行
    // side 相等(除非两行真的同一位演唱者)。
    do {
        let engine = LyricsSyncEngine()
        // 形状照抄真实歌词:标记独占一行(唱完即丢,见 LyricDuet.plan 的 dropped),
        // 歌词紧跟在下一行——男/女交替,时间戳故意挨得很近(1s 一句),复刻原曲那段
        // "All night / U got to dance all night"高频切边的节奏。
        engine.load(
            lyrics: """
            [00:01.00]男：
            [00:02.00]All night
            [00:03.00]女：
            [00:04.00]U got to dance all night
            [00:05.00]男：
            [00:06.00]All night yeah
            """,
            lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        let onFirstMale = engine.tickQuery(atMs: 2_500)
        expectEqual(onFirstMale.line?.plainText, "All night",
                    "nextSide 案: 2.5s 命中第一句男声")
        expectEqual(onFirstMale.line?.side, .leading,
                    "nextSide 案: 首个出现的标记(男)排左边")
        expectEqual(onFirstMale.nextText, "U got to dance all night",
                    "nextSide 案: 下一句预览文字仍是女声那句(行为不变)")
        expectEqual(onFirstMale.nextSide, .trailing,
                    "nextSide 案: 下一句(女声)必须排右边,不能继承当前行(男声)的左边——" +
                    "这正是用户报的 bug:改之前悬浮窗会把它摆在跟当前句同一边")
        expectNotEqual(onFirstMale.line?.side, onFirstMale.nextSide,
                       "nextSide 案: 当前行与下一行演唱者不同,两者的 side 不该相等")

        // 5000ms 那行是被丢掉的独占标记(见上面加载的歌词),不占下标——上一句真歌词
        // (4000ms「U got to dance all night」)要撑到 6000ms 那句真歌词开始才让位,所以
        // 查询点必须晚于 6000ms,查 5500ms 命中的其实还是女声那句。
        let onSecondMale = engine.tickQuery(atMs: 6_500)
        expectEqual(onSecondMale.line?.plainText, "All night yeah",
                    "nextSide 案: 6.5s 命中第二句男声")
        expectEqual(onSecondMale.line?.side, .leading,
                    "nextSide 案: 同一身份(男)始终排在同一边")
        expectEqual(onSecondMale.nextSide, nil,
                    "nextSide 案: 最后一句之后没有下一行,nextSide 如实为 nil")

        // upcomingLineText(独立公开 API,PlaybackCoordinator 之外没人直接用 tickQuery 时的
        // 退路)必须跟 tickQuery.nextText 逐位一致——这条本来就在跑(见上面那个
        // do 块的②),这里只是确认重写 nextTextAt→nextAt 之后没有破坏它。
        expectEqual(engine.upcomingLineText(afterMs: 2_500), onFirstMale.nextText,
                    "nextSide 案: upcomingLineText 与 tickQuery.nextText 仍然一致")
    }

    // MARK: - CompactLyricLead:单行展示面「唱完就切到下一句」
    //
    // 灵动岛/菜单栏是"这句唱完就切走"(不是"下一句开始才换行"),
    // 好提前看到下一句跟唱。这套规则跟歌词窗口的 scrollLeadIndex **不是同一套**(那个服务
    // 多行列表、间奏里有「•••」可停靠),两者的差别正是这些断言要钉住的东西。
    do {
        let reveal = L.revealMs   // 5000

        // ① 还在唱这一句 → 显示本行
        expectEqual(L.resolve(activeIdx: 3, posMs: 9_000, lineEndMs: 10_000, nextStartMs: 12_000),
                    .line(3), "还没唱完:显示本行")

        // ② 短间隙(2s < reveal):唱完那一刻立刻切到下一句 —— 这就是用户要的主场景。
        //    实测该用户曲库里 97.7% 的行间隙 < 6s,绝大多数落这一档。
        expectEqual(L.resolve(activeIdx: 3, posMs: 10_000, lineEndMs: 10_000, nextStartMs: 12_000),
                    .line(4), "短间隙:唱完即切到下一句")
        expectEqual(L.resolve(activeIdx: 3, posMs: 9_999, lineEndMs: 10_000, nextStartMs: 12_000),
                    .line(3), "边界:差 1ms 还不算唱完")

        // ③ 长间奏(30s):唱完再停 tailHoldMs,之后切成占位(「•••」),离下一句 reveal 毫秒时才亮出它。
        //    ——已经唱完的句子不该继续占着那一行冒充"在唱"。
        let hold = L.tailHoldMs   // 1200
        expectEqual(hold, LyricsSyncEngine.GapRule.tailMarginMs, "占位前的停留 == 间奏窗口的起点余量")
        expectEqual(L.resolve(activeIdx: 3, posMs: 10_000, lineEndMs: 10_000, nextStartMs: 40_000),
                    .line(3), "长间奏开头:唱完先停在本行")
        expectEqual(L.resolve(activeIdx: 3, posMs: 10_000 + hold - 1, lineEndMs: 10_000, nextStartMs: 40_000),
                    .line(3), "边界:停留还差 1ms")
        expectEqual(L.resolve(activeIdx: 3, posMs: 10_000 + hold, lineEndMs: 10_000, nextStartMs: 40_000),
                    .placeholder, "长间奏中段:占位")
        //    间隙比 reveal 长、却不够停满(5.5s):停在本行,直接换成下一句,不闪占位。
        for pos in stride(from: 10_000, to: 15_500, by: 100) {
            expectEqual(L.resolve(activeIdx: 3, posMs: pos, lineEndMs: 10_000, nextStartMs: 15_500) != .placeholder, true,
                        "停不满的间隙: 不出占位(pos=\(pos))")
        }
        expectEqual(L.resolve(activeIdx: 3, posMs: 40_000 - reveal - 1, lineEndMs: 10_000, nextStartMs: 40_000),
                    .placeholder, "边界:提前量窗口外还是 ♪")
        expectEqual(L.resolve(activeIdx: 3, posMs: 40_000 - reveal, lineEndMs: 10_000, nextStartMs: 40_000),
                    .line(4), "边界:进入提前量窗口就亮出下一句")

        // ④ 保守边界 1:行级 LRC 不知道一行唱多久 → 一律不抢跑(维持"下一句开始才换"的旧行为)。
        //    猜早了会在人还在唱这句的时候把它换掉,比现状更糟。
        expectEqual(L.resolve(activeIdx: 3, posMs: 30_000, lineEndMs: nil, nextStartMs: 40_000),
                    .line(3), "行级 LRC:不抢跑")

        // ⑤ 保守边界 2:最后一句(没有下一句)唱完也不切走 —— 切成 ♪ 只会让尾奏变空屏。
        expectEqual(L.resolve(activeIdx: 9, posMs: 99_000, lineEndMs: 10_000, nextStartMs: nil),
                    .line(9), "最后一句:唱完仍显示它")

        // ⑥ 还没到第一句:维持现状(前奏里刻意不提前亮出第一句,那是另一个场景)
        expectEqual(L.resolve(activeIdx: -1, posMs: 500, lineEndMs: nil, nextStartMs: 3_000),
                    .line(-1), "前奏:不动")

        // ⑦ displayDurationMs:菜单栏跑马灯的配速依据。
        //    这一项**必须**跟着显示窗口走 —— 沿用旧的「本句时间戳→下句时间戳」会在
        //    "长句 + 后面接长间奏"时把 dwell 算大,MenuBarMarquee.pacing 按它配速,
        //    句子会只滚出开头一小截就被换掉(比改动前更糟)。
        //    上一句 8s 唱完、本句 10s 开始、13s 唱完、下一句 40s 开始:
        //      出现 = max(8000, 10000-5000) = 8000;消失 = 13000 + tailHoldMs(唱完再停一会儿就下场)→ 6200ms
        expectEqual(L.displayDurationMs(prevLineEndMs: 8_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: 40_000, fallbackEndMs: nil),
                    6_200, "长间奏在后:窗口到本行下场为止,不能算到下一句开始")
        //    停不满:13s 唱完、下一句 18.5s → 13.5s 进提前量窗口就下场 → 5500ms
        expectEqual(L.displayDurationMs(prevLineEndMs: 8_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: 18_500, fallbackEndMs: nil),
                    5_500, "停不满的间隙:进提前量窗口那一刻下场")
        // 窗口终点必须跟 resolve 换走本行的时刻逐毫秒一致,两个下一句位置都验。
        for next in [14_000, 18_500, 40_000] {
            let dwell = L.displayDurationMs(prevLineEndMs: 8_000, startMs: 10_000,
                                            lineEndMs: 13_000, nextStartMs: next, fallbackEndMs: nil) ?? 0
            let vanish = 8_000 + dwell
            expectEqual(L.resolve(activeIdx: 3, posMs: vanish - 1, lineEndMs: 13_000, nextStartMs: next), .line(3),
                        "下场前 1ms 还是本行(next=\(next))")
            expectEqual(L.resolve(activeIdx: 3, posMs: vanish, lineEndMs: 13_000, nextStartMs: next) != .line(3), true,
                        "下场那一刻已换走(next=\(next))")
        }
        //    占位期间「•••」的窗口:终点提前 reveal,短到不够时收成零长
        expectEqual(L.placeholderDotsWindow(LyricsGapWindow(startMs: 14_200, endMs: 40_000)),
                    LyricsGapWindow(startMs: 14_200, endMs: 35_000), "占位三点: 下一句提前亮出那一刻走完")
        expectEqual(L.placeholderDotsWindow(LyricsGapWindow(startMs: 14_200, endMs: 18_000)),
                    LyricsGapWindow(startMs: 14_200, endMs: 14_200), "占位三点: 终点不早于起点")
        //    短间隙:上一句 9.8s 唱完、本句 10s 开始、13s 唱完 → 出现 9800、消失 13000
        expectEqual(L.displayDurationMs(prevLineEndMs: 9_800, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: 14_000, fallbackEndMs: nil),
                    3_200, "短间隙:出现于上一句唱完那一刻")
        // 不变式:出现时刻恒 <= 本句开始(停留再长也不许把这一句推到它已经在唱之后)。
        for prevEnd in [0, 9_000, 9_800, 9_999, 10_000, 11_000] {
            expectEqual(L.leadInMs(prevLineEndMs: prevEnd, startMs: 10_000) >= 0, true,
                        "leadIn 不为负(prevEnd=\(prevEnd))")
        }
        //    长间奏在前:上一句 2s 就唱完、本句 10s 开始 → 出现被 reveal 夹在 5000
        expectEqual(L.displayDurationMs(prevLineEndMs: 2_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: 14_000, fallbackEndMs: nil),
                    8_000, "长间奏在前:出现时刻被 revealMs 夹住,不会早于此")
        //    脏数据:上一句"唱完"比本句开始还晚 → 出现时刻不能算成晚于本句开始
        expectEqual(L.displayDurationMs(prevLineEndMs: 11_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: 14_000, fallbackEndMs: nil),
                    3_000, "时间戳交叠:出现时刻夹到本句开始")
        //    行级 LRC:不知道唱完时刻 → 退回"下一句开始"
        expectEqual(L.displayDurationMs(prevLineEndMs: nil, startMs: 10_000,
                                        lineEndMs: nil, nextStartMs: 14_000, fallbackEndMs: nil),
                    4_000, "行级 LRC:窗口退回下一句开始")
        //    最后一句:引擎不知道曲长,给 nil → 由 PlaybackCoordinator 退回既有公式
        expectEqual(L.displayDurationMs(prevLineEndMs: 9_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: nil, fallbackEndMs: nil),
                    nil, "最后一句:引擎算不出,交给上层用曲目时长兜底")
        expectEqual(L.displayDurationMs(prevLineEndMs: 9_000, startMs: 10_000,
                                        lineEndMs: 13_000, nextStartMs: nil, fallbackEndMs: 30_000),
                    21_000, "最后一句:给了曲末兜底就用它")

        // ⑧ leadInMs:这一行**出现之后、开唱之前**那段"已显示但还没染色"的提前量。
        //    菜单栏跑马灯拿它当"起步前至少等多久" —— 现象是「还没开始染色的时候不需要滚动,
        //    现在是会滚」就是这段时间里滚了。用例跟上面 ⑦ 一一对应,因为两者**必须**用同一个
        //    "出现"(appearMs):一个算窗口有多长、一个算窗口前半段有多长,漂了就是"提前量比
        //    整个窗口还长"。
        expectEqual(L.leadInMs(prevLineEndMs: 8_000, startMs: 10_000), 2_000,
                    "提前量:上一句 8s 唱完、本句 10s 开唱 → 提前 2s")
        expectEqual(L.leadInMs(prevLineEndMs: 9_800, startMs: 10_000), 200,
                    "提前量:短间隙就是那点间隙本身")
        expectEqual(L.leadInMs(prevLineEndMs: 2_000, startMs: 10_000), reveal,
                    "提前量:长间奏在前时被 revealMs 夹住")
        expectEqual(L.leadInMs(prevLineEndMs: 11_000, startMs: 10_000), 0,
                    "提前量:时间戳交叠(上一句'唱完'比本句开始还晚)时为 0,不出负数")
        expectEqual(L.leadInMs(prevLineEndMs: nil, startMs: 10_000), 0,
                    "提前量:行级 LRC 恒为 0(resolve 对它从不抢跑),不会被无谓地推迟滚动")

        //    不变式:提前量 + 开唱到下场那段 == 整个显示窗口。两者共用 appearMs 就是为了这条。
        for (prevEnd, start, end) in [(8_000, 10_000, 13_000), (9_800, 10_000, 13_000),
                                      (2_000, 10_000, 13_000), (11_000, 10_000, 13_000)] {
            let window = L.displayDurationMs(prevLineEndMs: prevEnd, startMs: start,
                                             lineEndMs: end, nextStartMs: 40_000, fallbackEndMs: nil)
            expectEqual(L.leadInMs(prevLineEndMs: prevEnd, startMs: start) + (end + L.tailHoldMs - start), window,
                        "提前量 + 开唱到下场 == 整个显示窗口(prevEnd=\(prevEnd))")
        }
    }

    // MARK: - 提前量经引擎出到 TickResolution
    //
    // 上面那组只测了 CompactLyricLead 这个纯函数,测不到引擎**喂给它什么**。而 tickQuery 里
    // 那句 `prevLineEndMs: gapLineEndMs(at: i - 1)` 的 `i - 1` 正是最容易写错的地方 ——
    // 写成 `i` 编译一样过、纯函数断言一条都不会红,但提前量会恒等于 0(拿本行的结束当上一行的
    // 结束),整个修复静默失效。所以这里从 YRC 一路测到 TickResolution。
    do {
        // 三行逐字:第 0 行 10.0~11.0s、第 1 行 13.0~14.0s(与上一行隔 2.0s = 提前量)、
        // 第 2 行 30.0s(第 1 行后面接一段长间奏,所以第 1 行唱完就下场)。
        let yrc = "[10000,1000](10000,500,0)aa (10500,500,0)bb \n"
            + "[13000,1000](13000,500,0)cc (13500,500,0)dd \n"
            + "[30000,1000](30000,500,0)ee (30500,500,0)ff \n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)

        // 第 0 行还在唱:显示本行,它前面没有行 → 提前量 0(不能因为"没有上一行"就算出负数)。
        let singing = engine.tickQuery(atMs: 10_500)
        expectEqual(singing.compactLine?.plainText, "aa bb ", "引擎提前量: 还在唱时显示本行")
        expectEqual(singing.compactLeadInMs, 0, "引擎提前量: 第一行没有上一行 → 0")

        // 第 0 行唱完(11.0s)→ 短间隙,立刻亮出第 1 行,但它 13.0s 才开唱 → 提前量 2000ms。
        // 这条就是 `i - 1` 的照妖镜:取成 `i` 会算成 leadInMs(prevEnd: 14000, start: 13000) = 0。
        let lead = engine.tickQuery(atMs: 11_500)
        expectEqual(lead.compactLine?.plainText, "cc dd ", "引擎提前量: 唱完即切到下一句")
        expectEqual(lead.compactLeadInMs, 2_000, "引擎提前量: 上一行 11.0s 唱完、本行 13.0s 开唱 → 2000ms")
        // 提前量是这一行**显示窗口的属性**,不是"还剩多久开唱" —— 窗口里任意时刻都是同一个值,
        // 否则 pacing 会随每次 refresh 变、把跑马灯反复打回开头。
        expectEqual(engine.tickQuery(atMs: 12_999).compactLeadInMs, 2_000,
                    "引擎提前量: 窗口内恒定,不随播放位置递减")
        // 跟 dwell 同一个"出现"原点:2000(提前) + 1000(开唱到唱完) + 1200(后面是长间奏,再停 tailHoldMs) = 4200。
        expectEqual(lead.compactDwellMs, 4_200, "引擎提前量: 显示窗口 = 提前量 + 开唱到下场")

        // 长间奏中段(第 1 行 14.0s 唱完、第 2 行 30.0s 才开始):♪ 占位,没有行也就没有提前量。
        let idle = engine.tickQuery(atMs: 20_000)
        expectEqual(idle.compactLine == nil && idle.compactPlaceholder, true, "引擎提前量: 长间奏中段是占位")
        // 占位跟「•••」的窗口同一刻开始:早一刻只能画静态 ♪。
        expectEqual(engine.tickQuery(atMs: 15_199).compactLine?.plainText, "cc dd ", "引擎: 占位前停在本行")
        let dotsStart = engine.tickQuery(atMs: 15_200)
        expectEqual(dotsStart.compactPlaceholder && dotsStart.rawGapWindow?.startMs == 15_200, true,
                    "引擎: 占位开始那一刻就有间奏窗口")
        expectEqual(idle.compactLeadInMs, nil, "引擎提前量: 没有可显示的行时为 nil")

        // 长间奏尾段(第 2 行开始前 5s 内)→ 亮出第 2 行,提前量被 revealMs 夹住。
        let capped = engine.tickQuery(atMs: 26_000)
        expectEqual(capped.compactLine?.plainText, "ee ff ", "引擎提前量: 进入提前量窗口亮出下一句")
        expectEqual(capped.compactLeadInMs, CompactLyricLead.revealMs,
                    "引擎提前量: 长间奏在前时被 revealMs 夹住")

        // ---- 最后一句:曲长喂进来之后窗口也是**行常量** ----
        //
        // 不喂曲长时最后一句的 compactDwellMs 恒为 nil,上层退回 currentLineDwellSeconds ——
        // 那个值按 currentLineIndex 取行,提前量窗口里指的是**已唱完的上一句**(错基数),
        // 而且开唱那一刻 currentLineIndex 前进 → 值突变 → pacing 变 → 滚动被重装。首停含
        // 提前量,重装就等于把提前量**再等一遍**(最长 5 秒),最后一句可能整段唱完都不滚。
        // 所以这两条断言钉的是「同一句在开唱前后拿到同一个窗口」——它才是"不重装"的前提。
        let last = engine.tickQuery(atMs: 26_000, trackEndMs: 40_000)   // 第 2 行的提前量窗口内
        let lastSinging = engine.tickQuery(atMs: 30_500, trackEndMs: 40_000) // 同一行,已开唱
        // 出现 = max(第 1 行唱完 14000, 30000 − reveal 5000) = 25000;消失 = 曲末 40000。
        expectEqual(last.compactDwellMs, 15_000, "引擎提前量: 最后一句用曲末兜底算出窗口")
        expectEqual(lastSinging.compactDwellMs, last.compactDwellMs,
                    "引擎提前量: 最后一句的窗口在开唱前后**不变**(否则 pacing 变→滚动重装→提前量白等两遍)")
        expectEqual(lastSinging.compactLeadInMs, last.compactLeadInMs,
                    "引擎提前量: 最后一句的提前量在开唱前后也不变")
        // 不给曲长仍然退回 nil —— 这是上层兜底存在的唯一理由,别让它悄悄消失。
        expectEqual(engine.tickQuery(atMs: 26_000).compactDwellMs, nil,
                    "引擎提前量: 不给曲长时最后一句仍算不出窗口(交给上层兜底)")
        // 非最后一句跟曲长无关,喂了也一样。
        expectEqual(engine.tickQuery(atMs: 11_500, trackEndMs: 40_000).compactDwellMs, 4_200,
                    "引擎提前量: 非最后一句的窗口不受曲长影响")

        // 行级 LRC 一律不抢跑 → 提前量恒为 0,滚动行为一字不变。
        let lineLevel = LyricsSyncEngine()
        lineLevel.load(lyrics: "[00:10.00]aabb\n[00:13.00]ccdd\n", lyricsTr: "", lyricsRoma: "",
                       lyricsYRC: "")
        let lrcTick = lineLevel.tickQuery(atMs: 11_500)
        expectEqual(lrcTick.compactLine?.plainText, "aabb", "引擎提前量: 行级 LRC 不抢跑")
        expectEqual(lrcTick.compactLeadInMs, 0, "引擎提前量: 行级 LRC 提前量恒为 0")
    }

    // ---- SyncedLyricLine.lineLevel(按展示面各自关「卡拉OK效果」时把行压成整行) ----
    //
    // 引擎始终解析逐字数据(没有全局开关),"关了卡拉OK"这件事全靠展示面在消费点做这一步
    // 压平。压错了不报错:少清一个字段(尤其 wordGroups)填色就从另一条路漏回来,多清一个字段
    // 译文/罗马音/声部就凭空丢了。
    do {
        print("\n== 整行压平 ==")
        let engine = LyricsSyncEngine()
        let yrc = "[1000,2000](1000,1000,0)君 (2000,1000,0)へ \n"
        engine.load(lyrics: "", lyricsTr: "[00:01.00]给你", lyricsRoma: "", lyricsYRC: yrc,
                    romanizationScripts: [.japanese])
        guard let word = engine.activeLine(atMs: 1500) else {
            expectEqual(false, true, "整行压平: 先拿到一条逐字行"); return
        }
        expectEqual(word.words?.isEmpty, false, "整行压平: 前置——引擎给的是逐字行")
        let flat = word.lineLevel
        expectEqual(flat.words == nil, true, "整行压平: words 清掉")
        expectEqual(flat.wordGroups == nil, true, "整行压平: wordGroups 也清掉(逐词罗马音那条路会漏填色)")
        expectEqual(flat.mainText, word.plainText, "整行压平: 正文落到 mainText")
        expectEqual(flat.plainText, word.plainText, "整行压平: plainText 不变")
        expectEqual(flat.translation, word.translation, "整行压平: 译文原样保留")
        expectEqual(flat.romanization != nil || word.romanization == nil, true, "整行压平: 整行罗马音保留(有的话)")
        expectEqual(flat.side, word.side, "整行压平: 声部原样保留")
        expectEqual(flat.lineLevel, flat, "整行压平: 幂等")

        let plain = SyncedLyricLine(romanization: nil, translation: "t", mainText: "aabb", words: nil, wordGroups: nil, side: nil)
        expectEqual(plain.lineLevel, plain, "整行压平: 本来就是整行的原样返回(== 语义不变)")
    }

    // ---- 混排行里的中文片段跟拼音开关走(陶喆《My Anata》实测形状) ----
    //
    // 行内有假名 → 这一行的语言标签是日文 → 整行由**日文**开关放行;但行里的中文片段
    // 不是日文,它该归拼音开关。拼音关着时中文片段换回原文,整行读音里不该剩任何带声调
    // 拼音 —— 包括源自带/预生成的那份 `lyrics_roma`:它是完整版、事后切不出哪段是中文,
    // 这种行必须绕过它现算(见 LyricsSyncEngine.romanizationText 那段注释)。
    do {
        print("\n== 混排行的拼音开关 ==")
        let mixed = "苦等着あなた两年三个月 没有消息"
        // 整首必须**不像日文歌**(含假名的行占比 < 50%),否则汉字读的是日语音读、本来就
        // 归日文开关,这道过滤根本不该跑 —— 跟《My Anata》18/44 同一个形状。
        var lrc = ["[00:01.00]\(mixed)"]
        for i in 0..<9 {
            lrc.append("[00:\(String(format: "%02d", 10 + i)).00]我不会怪你")
        }
        let lyrics = lrc.joined(separator: "\n") + "\n"
        // 源自带的那份每一行都给了(只给混排那一行时覆盖不到一半,整首改成现算,见 10 章决策 41)。
        var romaLines = ["[00:01.00]kǔ děng zhe anata liǎng nián sān gè yuè méiyǒu xiāoxí"]
        for i in 0..<9 {
            romaLines.append("[00:\(String(format: "%02d", 10 + i)).00]wǒ bú huì guài nǐ")
        }
        let sourceRoma = romaLines.joined(separator: "\n") + "\n"
        let toneMarks = CharacterSet(charactersIn: "āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ")
        func hasToneMark(_ s: String) -> Bool {
            s.unicodeScalars.contains(where: { toneMarks.contains($0) })
        }

        let off = LyricsSyncEngine()
        off.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: sourceRoma, lyricsYRC: "",
                 romanizationScripts: [.japanese])
        expectEqual(off.activeLine(atMs: 2_000)?.plainText, mixed, "混排行: 前置——拿到那一行")
        let offRoma = off.activeLine(atMs: 2_000)?.romanization ?? ""
        expectEqual(offRoma.contains("anata"), true,
                    "混排行: 拼音关着时日文段仍出罗马字,实际 \(offRoma)")
        expectEqual(hasToneMark(offRoma), false,
                    "混排行: 拼音关着时整行不该剩拼音(预生成那份是完整版,要绕过),实际 \(offRoma)")
        // 片段之间 joinLatin 会插空格,所以"原样穿透"比的是汉字本身、不是整串相等。
        func hanOnly(_ s: String) -> String {
            String(s.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }
                .map(Character.init))
        }
        expectEqual(hanOnly(offRoma), hanOnly("苦等着两年三个月 没有消息"),
                    "混排行: 中文段一个汉字不少地穿透,位置对得上原文,实际 \(offRoma)")
        expectEqual(off.activeLine(atMs: 11_000)?.romanization, nil,
                    "混排行: 纯中文行照旧被拼音开关整行挡住")

        let on = LyricsSyncEngine()
        on.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: sourceRoma, lyricsYRC: "",
                romanizationScripts: [.japanese, .chinese])
        expectEqual(on.activeLine(atMs: 2_000)?.romanization,
                    "kǔ děng zhe anata liǎng nián sān gè yuè méiyǒu xiāoxí",
                    "混排行: 拼音开着时原样用源自带那份,不绕道现算")

        // 逐词那条路(逐字歌词每个词底下各标一份)同样跟着开关走:中文词组的读音跟原文
        // 一模一样 → buildWordGroups 判它没有信息增量 → 标成 nil,假名词组照常出罗马字。
        func yrcLine(_ text: String, start: Int) -> String {
            var out = "[\(start),\(text.count * 500)]"
            for (i, ch) in text.enumerated() {
                out += "(\(start + i * 500),500,0)\(ch) "
            }
            return out
        }
        let yrc = ([yrcLine("我的あなた", start: 1_000)]
            + (0..<9).map { yrcLine("我不会怪你", start: 10_000 + $0 * 3_000) })
            .joined(separator: "\n") + "\n"
        let wordsOff = LyricsSyncEngine()
        wordsOff.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc,
                      romanizationScripts: [.japanese])
        let groupsOff = wordsOff.activeLine(atMs: 1_500)?.wordGroups ?? []
        func romaOf(_ groups: [SyncedLyricWordGroup], containing ch: String) -> String?? {
            groups.first { $0.words.map(\.text).joined().contains(ch) }?.romanization
        }
        expectEqual(groupsOff.isEmpty, false, "混排行逐词: 前置——拿到词组")
        expectEqual(romaOf(groupsOff, containing: "あ") ?? nil != nil, true,
                    "混排行逐词: 假名词组仍标罗马字")
        expectEqual(romaOf(groupsOff, containing: "我") ?? nil, nil,
                    "混排行逐词: 拼音关着时中文词组不标读音")
        let wordsOn = LyricsSyncEngine()
        wordsOn.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc,
                     romanizationScripts: [.japanese, .chinese])
        let groupsOn = wordsOn.activeLine(atMs: 1_500)?.wordGroups ?? []
        expectEqual(romaOf(groupsOn, containing: "我") ?? nil != nil, true,
                    "混排行逐词: 拼音开着时中文词组照常标拼音")
    }

    // ---- GapDotsCurve:前奏/间奏「•••」三颗呼吸圆点的曲线 ----
    //
    // 悬浮歌词 / 灵动岛 / 菜单栏共用上半部分:前两面走 SwiftUI 的 LyricsGapDotsView,
    // 菜单栏那一面是 CALayer 手排、把这条曲线采样成 CAKeyframeAnimation。视图搬不过去,
    // 曲线必须是同一份,否则两套渲染的节奏迟早各漂各的 —— 下面这些断言就是钉这件事。
    // 歌词窗口走 window 那一份,断言在最后。
    do {

        // 进度:线性、夹在 0…1、零长窗口不炸
        expectEqual(G.progress(posMs: 1_000, startMs: 1_000, endMs: 5_000), 0, "三点进度: 窗口起点 = 0")
        expectEqual(G.progress(posMs: 5_000, startMs: 1_000, endMs: 5_000), 1, "三点进度: 窗口终点 = 1")
        expectEqual(G.progress(posMs: 3_000, startMs: 1_000, endMs: 5_000), 0.5, "三点进度: 正中 = 0.5")
        expectEqual(G.progress(posMs: 500, startMs: 1_000, endMs: 5_000), 0, "三点进度: 窗口之前夹到 0")
        expectEqual(G.progress(posMs: 9_000, startMs: 1_000, endMs: 5_000), 1, "三点进度: 窗口之后夹到 1")
        expectEqual(G.progress(posMs: 1_000, startMs: 1_000, endMs: 1_000), 0,
                    "三点进度: 零长窗口不除零(span 兜底 1ms)")

        // 点亮:第 i 颗在进度 i/3 之后才开始亮,地板永不穿透
        expectEqual(G.opacity(dot: 0, progress: 0), G.opacityFloor, "三点点亮: 刚进间奏时第一颗也只在地板上")
        expectEqual(G.opacity(dot: 2, progress: 0.5), G.opacityFloor, "三点点亮: 进度没到 2/3 时第三颗还没起亮")
        expectEqual(G.opacity(dot: 0, progress: 1.0 / 3), G.opacityFloor + G.opacitySpan,
                    "三点点亮: 第一颗在 1/3 处刚好满亮")
        expectEqual(G.opacity(dot: 2, progress: 1), G.opacityFloor + G.opacitySpan,
                    "三点点亮: 走完整段时第三颗满亮")
        let ramp = stride(from: 0.0, through: 1.0, by: 0.02).map { G.opacity(dot: 1, progress: $0) }
        expectEqual(zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 }, true, "三点点亮: 单调递增,不会亮了又暗回去")
        expectEqual(ramp.allSatisfy { $0 >= G.opacityFloor && $0 <= G.opacityFloor + G.opacitySpan }, true,
                    "三点点亮: 恒在地板与满亮之间")
        // 三颗依次点亮,任一时刻靠前的那颗不会比靠后的暗
        expectEqual(stride(from: 0.0, through: 1.0, by: 0.02).allSatisfy { p in
            G.opacity(dot: 0, progress: p) >= G.opacity(dot: 1, progress: p)
                && G.opacity(dot: 1, progress: p) >= G.opacity(dot: 2, progress: p)
        }, true, "三点点亮: 恒按从左到右的顺序亮,不会中间那颗先亮")

        // 呼吸:周期 7s、两端相接(循环不跳)、振幅有界、贴地那一段停留最久
        expectEqual(G.breathe(atMs: 0), G.breatheMin, "三点呼吸: 周期起点在最小倍率")
        expectEqual(abs(G.breathe(atMs: Int(G.breathePeriodMs)) - G.breatheMin) < 1e-12, true,
                    "三点呼吸: 一个周期之后回到起点(循环接得上,不会每 7s 跳一下)")
        expectEqual(abs(G.breathe(atMs: Int(G.breathePeriodMs / 2)) - (G.breatheMin + G.breatheSpan)) < 1e-12, true,
                    "三点呼吸: 半个周期在峰值")
        let cycle = (0 ..< 200).map { G.breathe(atMs: Int(G.breathePeriodMs) * $0 / 200) }
        expectEqual(cycle.allSatisfy { $0 >= G.breatheMin - 1e-12 && $0 <= G.breatheMin + G.breatheSpan + 1e-12 },
                    true, "三点呼吸: 倍率恒在 breatheMin…breatheMin+breatheSpan")
        expectEqual(G.breatheMin < 1, true, "三点呼吸: 贴地那一段比原尺寸小,鼓起来才看得出是在呼吸")
        expectEqual(G.breatheMin > 0.5, true,
                    "三点呼吸: 贴地也不能太小 —— 停留最久的正是这一段,缩过头就看不清是个圆")
        // raised-cosine 平方的意义:低处平、高处陡("停留久、鼓得快")。取靠近两端的同样
        // 步长比一下斜率,低处必须比高处平缓。
        let step = Int(G.breathePeriodMs) / 100
        let nearFloor = G.breathe(atMs: step) - G.breathe(atMs: 0)
        let nearPeak = abs(G.breathe(atMs: Int(G.breathePeriodMs / 2)) - G.breathe(atMs: Int(G.breathePeriodMs / 2) - step))
        expectEqual(nearFloor < nearPeak, true, "三点呼吸: 贴地段比峰顶段平缓(raised-cosine²「停留久、鼓得快」)")

        // 减弱动态效果:不呼吸,但点亮进度照旧 —— 那是信息,不是装饰
        expectEqual(G.breathe(atMs: 1_234, reduceMotion: true), 1, "三点呼吸: reduceMotion 恒 1,不缩放")
        expectEqual(G.opacity(dot: 1, progress: 0.5) > G.opacityFloor, true,
                    "三点点亮: 点亮进度跟 reduceMotion 无关(它是信息不是装饰)")

        expectEqual(G.dotCount, 3, "三点: 就是三颗 —— 四个展示面与菜单栏的槽宽算式都按它算")

        // 歌词窗口那一份(07 章决策 91):出现、周期变大变小、结束前涨回顶
        let ws: (Double) -> Double = { G.windowScale(atMs: $0, startMs: 10_000, endMs: 30_000) }
        expectEqual(abs(ws(10_000) - G.windowAppearScale) < 1e-9, true, "窗口三点: 出现那一刻是出现倍率")
        expectEqual(abs(ws(9_000) - G.windowAppearScale) < 1e-9, true, "窗口三点: 间奏开始之前按出现那一刻画")
        expectEqual(abs(ws(10_000 + G.windowAppearMs) - G.windowPeakScale) < 1e-9, true, "窗口三点: 出现之后涨到顶")
        expectEqual(abs(ws(10_000 + G.windowAppearMs + G.windowBreathePeriodMs / 2) - 1) < 1e-9, true,
                    "窗口三点: 半个周期缩到排版尺寸")
        let wcurve = stride(from: 9_000.0, through: 31_000.0, by: 50).map(ws)
        expectEqual(wcurve.allSatisfy { $0 >= 1 - 1e-9 && $0 <= G.windowPeakScale + 1e-9 }, true,
                    "窗口三点: 倍率恒在 1…顶")
        expectEqual(zip(wcurve, wcurve.dropFirst()).allSatisfy { abs($1 - $0) < 0.05 }, true,
                    "窗口三点: 每 50ms 变化不到 0.05,没有跳变")
        expectEqual(ws(30_000 - G.windowSwellMs - 500) < G.windowPeakScale - 0.01, true,
                    "窗口三点: 离结束还远时不提前涨")
        expectEqual(abs(ws(30_000 - G.windowSwellMs * 0.1) - G.windowPeakScale) < 1e-9, true, "窗口三点: 结束前涨回顶")
        expectEqual(abs(ws(30_500) - G.windowPeakScale) < 1e-9, true, "窗口三点: 过了结束停在顶上")
        expectEqual(G.windowScale(atMs: 12_345, startMs: 10_000, endMs: 30_000, reduceMotion: true), 1,
                    "窗口三点: 减弱动态效果时不变大小")
        expectEqual(G.windowOffset(dot: 1, scale: 1.3, dotSize: 10, anchor: .center), 0, "窗口三点: 居中时中间那颗不挪")
        expectEqual(abs(G.windowOffset(dot: 0, scale: 1.3, dotSize: 10, anchor: .center) + 3) < 1e-9
                        && abs(G.windowOffset(dot: 2, scale: 1.3, dotSize: 10, anchor: .center) - 3) < 1e-9, true,
                    "窗口三点: 居中时两侧各往外挪一个放大量,间隙不变")
        // 排版:点 10、间隙 5,第 i 颗中心在 5 + 15i,整排宽 40。量放大后三颗的外缘与间隙。
        func spread(_ anchor: LyricDuet.Side, scale: Double) -> (left: Double, right: Double, gaps: [Double]) {
            let half = 5 * scale
            let centers = (0..<3).map { 5 + 15 * Double($0) + G.windowOffset(dot: $0, scale: scale, dotSize: 10, anchor: anchor) }
            return (centers[0] - half, centers[2] + half, zip(centers, centers.dropFirst()).map { $1 - $0 - 2 * half })
        }
        let peak = G.windowPeakScale
        expectEqual(abs(spread(.leading, scale: peak).left) < 1e-9, true, "窗口三点: 靠左时涨满左缘也不越过正文左缘")
        expectEqual(abs(spread(.trailing, scale: peak).right - 40) < 1e-9, true, "窗口三点: 靠右时涨满右缘也不越过正文右缘")
        expectEqual([LyricDuet.Side.leading, .center, .trailing].allSatisfy { a in
                        spread(a, scale: peak).gaps.allSatisfy { abs($0 - 5) < 1e-9 } }, true,
                    "窗口三点: 哪一侧对齐间隙都不变")

        // 歌词窗口的点亮(07 章决策 105):进度同悬浮歌词那一份,还没轮到的点更淡
        let wf = G.windowOpacityFloor
        expectEqual(G.windowOpacity(dot: 0, progress: 0), wf, "窗口三点点亮: 刚进间奏时三颗都在地板上")
        expectEqual(G.windowOpacity(dot: 2, progress: 0.5), wf, "窗口三点点亮: 进度没到 2/3 时第三颗还没起亮")
        expectEqual(abs(G.windowOpacity(dot: 0, progress: 1.0 / 3) - 1) < 1e-12, true, "窗口三点点亮: 走完第一段第一颗满亮")
        let mid = G.windowOpacity(dot: 1, progress: 0.5)
        expectEqual(mid > wf && mid < 1, true, "窗口三点点亮: 第二颗在自己那一段里平滑爬升(\(mid))")
        expectEqual((0..<G.dotCount).allSatisfy { abs(G.windowOpacity(dot: $0, progress: 1) - 1) < 1e-12 }, true,
                    "窗口三点点亮: 间奏结束时三颗都满亮")
        expectEqual(wf < G.opacityFloor, true, "窗口三点点亮: 歌词窗口的地板比悬浮歌词低(Apple 同窗口约 12%)")
        expectEqual(G.windowOpacity(dot: 1, progress: 0.5) == G.windowOpacity(dot: 1, progress: 0.5), true,
                    "窗口三点点亮: 只看进度,跟减弱动态效果无关")
    }
}
