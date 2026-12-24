import LyrimuseCore
import Foundation

// 歌词解析:LRC / YRC / 逐字时间轴归一化。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

@MainActor
func runLyricsParsingTests() {
    // ---- LyricTextDirection:整行从右往左还是从左往右 ----

    expectEqual(LyricTextDirection.isRightToLeft("\u{0627}\u{0646}\u{0627} \u{0628}\u{062D}\u{0628}\u{0643}"), true,
                "文字方向: 阿拉伯字母开头从右往左")
    expectEqual(LyricTextDirection.isRightToLeft("\u{05E9}\u{05DC}\u{05D5}\u{05DD}"), true, "文字方向: 希伯来字母从右往左")
    expectEqual(LyricTextDirection.isRightToLeft("\u{FEFB}"), true, "文字方向: 阿拉伯展示形式也认")
    expectEqual(LyricTextDirection.isRightToLeft("(\u{0661}\u{0662}) \u{0627}"), true,
                "文字方向: 括号、阿拉伯-印度数字、空白跳过")
    expectEqual(LyricTextDirection.isRightToLeft("Bitcha \u{0643}\u{0627}\u{062A}\u{0645}\u{0648}\u{062A} \u{0639}\u{0644}\u{064A}\u{0627}"), true,
                "文字方向: 拉丁词开头、阿拉伯字母占多数的行从右往左")
    expectEqual(LyricTextDirection.isRightToLeft("\u{200E}\u{0627}\u{0646}\u{0627} \u{0628}\u{062D}\u{0628}\u{0643} ok"), true,
                "文字方向: 开头的 LRM 跳过,按多数判")
    expectEqual(LyricTextDirection.isRightToLeft("\u{202B}\u{0639}\u{0646}\u{062F}\u{064A} Prada \u{0648}\u{062D}\u{0642}\u{0648}\u{062F}\u{064A}\u{0646}"), true,
                "文字方向: 开头的双向嵌入控制符跳过")
    expectEqual(LyricTextDirection.isRightToLeft("Money money money \u{05D5}\u{05E1}\u{05E7}\u{05E1} \u{05E2}\u{05DC}"), false,
                "文字方向: 拉丁字母占多数的行从左往右")
    expectEqual(LyricTextDirection.isRightToLeft("\u{05D0}\u{05D1} ab"), true, "文字方向: 两边一样多时看第一个字母(希伯来)")
    expectEqual(LyricTextDirection.isRightToLeft("ab \u{05D0}\u{05D1}"), false, "文字方向: 两边一样多时看第一个字母(拉丁)")
    expectEqual(LyricTextDirection.isRightToLeft("Habibi \u{062D}\u{0628}\u{064A}\u{0628}\u{064A}"), false,
                "文字方向: 拉丁字母在前按从左往右")
    expectEqual(LyricTextDirection.isRightToLeft("\u{4F60}\u{597D} \u{0627}"), false, "文字方向: 汉字在前按从左往右")
    expectEqual(LyricTextDirection.isRightToLeft("\u{C548}\u{B155}"), false, "文字方向: 韩文从左往右")
    expectEqual(LyricTextDirection.isRightToLeft("123 ... !"), false, "文字方向: 没有字母按从左往右")
    expectEqual(LyricTextDirection.isRightToLeft(""), false, "文字方向: 空串按从左往右")
    expectEqual(LyricTextDirection.trimmingTrailingWhitespace("\u{0639}\u{0646} \u{3000}"), "\u{0639}\u{0646}",
                "文字方向: 去尾空白含全角空格")
    expectEqual(LyricTextDirection.trimmingTrailingWhitespace(" a b"), " a b", "文字方向: 开头和中间的空白不动")
    expectEqual(LyricTextDirection.trimmingTrailingWhitespace("   "), "", "文字方向: 全是空白去成空串")

    // ---- LRCParser ----

    expectEqual(
        LRCParser.parse("[00:01.50]la la la\n[00:03.00]la la\n"),
        [LyricLine(timeMs: 1500, text: "la la la"), LyricLine(timeMs: 3000, text: "la la")],
        "LRC: 基本时间戳解析"
    )

    expectEqual(
        LRCParser.parse("[00:01.5]a\n[00:02.50]b\n[00:03.500]c\n").map(\.timeMs),
        [1500, 2500, 3500],
        "LRC: 1/2/3位小数归一化成毫秒"
    )

    expectEqual(
        LRCParser.parse("[00:01:25]x\n"),
        [LyricLine(timeMs: 1250, text: "x")],
        "LRC: 冒号做小数分隔符的变体"
    )

    expectEqual(
        LRCParser.parse("[99:59.90]a\n[100:00.00]b\n[205:46.10]c\n").map(\.timeMs),
        [5_999_900, 6_000_000, 12_346_100],
        "LRC: 过了 99:59 的行照收(播客、听书转录)"
    )
    expectEqual(LyricsRomanization.romanizeLRC("[99:59.00]さくら\n[100:00.00]はな")?.split(separator: "\n").count, 2,
                "LRC: 过了 99:59 的行同样有罗马音")

    expectEqual(
        LRCParser.parse("[00:10.00][00:40.00]repeat me\n"),
        [LyricLine(timeMs: 10000, text: "repeat me"), LyricLine(timeMs: 40000, text: "repeat me")],
        "LRC: 一行多个时间戳(副歌重复)各生成一条"
    )

    expectEqual(
        LRCParser.parse("[00:12.00]<00:12.00>Hello <00:12.50>world <00:13.20>\n"),
        [LyricLine(timeMs: 12000, text: "Hello world")],
        "LRC: 增强 LRC 的 <mm:ss.xx> 逐字时间不进正文"
    )
    expectEqual(
        LRCParser.parse("[00:12.00]Hello [00:12.50]world[00:13.20]\n"),
        [LyricLine(timeMs: 12000, text: "Hello world")],
        "LRC: 正文中间夹着的 [mm:ss.xx] 是逐字时间,一行只出一条"
    )
    expectEqual(
        LRCParser.parse("[00:10.00] [00:40.00]repeat me\n[00:20.00]I <3 you\n"),
        [LyricLine(timeMs: 10000, text: "repeat me"), LyricLine(timeMs: 20000, text: "I <3 you"),
         LyricLine(timeMs: 40000, text: "repeat me")],
        "LRC: 行首隔着空白的几个时间戳仍是副歌重复;正文里的尖括号不当时间标记"
    )

    // --- LRC 自带的 [offset:]  ---
    //
    // 这个字段此前全链路无人消费:parse() 把它当元信息行整个跳过,于是"歌词源明确告诉了我们
    // 要偏多少"这件事被静默丢掉。本机 114 条缓存实测:酷狗 50 条里 30 条带这个标签(2 条非零,
    // 242 / 600ms)、QQ 12 条全部带(恰好都是 0),网易云从不带 —— 不是单个源的
    // 特性,所以处理放在通用解析层。
    expectEqual(LRCParser.parseOffsetMs("[offset:242]\n[00:01.00]x\n"), 242, "LRC offset: 正数")
    expectEqual(LRCParser.parseOffsetMs("[offset:+500]\n"), 500, "LRC offset: 显式带加号")
    expectEqual(LRCParser.parseOffsetMs("[offset:-300]\n"), -300, "LRC offset: 负数")
    expectEqual(LRCParser.parseOffsetMs("[offset: 600 ]\n"), 600, "LRC offset: 冒号后/数字后允许空格")
    expectEqual(LRCParser.parseOffsetMs("[offset:0]\n"), 0, "LRC offset: 零就是没有偏移")
    expectEqual(LRCParser.parseOffsetMs("[ti:x]\n[00:01.00]y\n"), 0, "LRC offset: 没有这个标签返回 0")
    // 量级闸:见过畸形数据把整份歌词推到几十秒开外,那种"修正"比不修正糟得多。
    expectEqual(LRCParser.parseOffsetMs("[offset:99999]\n"), 0, "LRC offset: 超出可信上限一律不采纳")
    expectEqual(LRCParser.parseOffsetMs("[offset:-99999]\n"), 0, "LRC offset: 负向超限同样不采纳")
    expectEqual(LRCParser.parseOffsetMs("[offset:10000]\n"), 10000, "LRC offset: 上限本身仍然采纳")
    // 多个标签取第一个:文件头部才是元信息区,正文里再出现同形状的东西不该当成全局设置。
    expectEqual(LRCParser.parseOffsetMs("[offset:100]\n[offset:900]\n"), 100, "LRC offset: 多个取第一个")
    // parse() 的行为一点没变 —— offset 行仍然不产出歌词行。
    expectEqual(
        LRCParser.parse("[offset:242]\n[00:01.00]x\n"),
        [LyricLine(timeMs: 1000, text: "x")],
        "LRC offset: 标签行不会被当成一句歌词"
    )

    // 引擎侧:LRC offset 与用户偏移是**两层**,相加后才是定位用的总偏移。
    // 分开存的理由见 LyricsSyncEngine.lrcOffsetMs 的注释(换歌词时旧值不会残留在用户那层,
    // 且符号约定万一相反时用户能用单曲微调抵消)。
    do {
        let engine = LyricsSyncEngine()
        _ = engine.load(lyrics: "[offset:400]\n[00:10.00]a\n[00:20.00]b\n",
                        lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.lrcOffsetMs, 400, "引擎: 从歌词内容解析出 LRC offset")
        expectEqual(engine.effectiveOffsetMs, 400, "引擎: 用户偏移为 0 时总偏移=LRC offset")
        engine.offsetMs = 250
        expectEqual(engine.effectiveOffsetMs, 650, "引擎: 两层相加")
        // 正数=提前显示:第二行时间戳 20000,总偏移 650 时播放到 19400 就该切过去了。
        expectEqual(engine.activeLine(atMs: 19400)?.plainText, "b", "引擎: 正偏移让下一行提前出现")
        expectEqual(engine.activeLine(atMs: 19300)?.plainText, "a", "引擎: 差 100ms 还没到")
        // 换一份不带 offset 的歌词,那一层必须归零(不能残留)。
        _ = engine.load(lyrics: "[00:10.00]c\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.lrcOffsetMs, 0, "引擎: 换成不带 offset 的歌词后该层归零")
        expectEqual(engine.effectiveOffsetMs, 250, "引擎: 归零后只剩用户那层")
    }

    // 只有逐字数据、整行为空时,从 YRC 里取 —— 酷狗那两首非零的实测里 .lrc/.yrc 头部
    // 带的是同一个值(KRC 母版转出来的两种形态)。
    do {
        let engine = LyricsSyncEngine()
        _ = engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                        lyricsYRC: "[offset:600]\n[10000,2000](10000,2000,0)a\n")
        expectEqual(engine.lrcOffsetMs, 600, "引擎: 整行为空时从 YRC 取 offset")
    }

    // --- Apple 歌词带的空间音频版偏移 [am-spatial:<偏移毫秒>/<立体声时长毫秒>] ---
    //
    // 引擎从 TTML 的 <audio lyricOffset role="spatial"> 写进正文(数据取自 Dean Lewis《Be Alright》:
    // 立体声版 196.373s、空间音频版歌词晚 1.672s)。要不要用由 LocalPlaybackSource 定,解析层只负责读出来。
    let beAlrightCue = LRCParser.SpatialAudioCue(lyricOffsetMs: 1672, stereoDurationMs: 196373)
    expectEqual(LRCParser.parseSpatialAudioCue("[am-spatial:1672/196373]\n[00:04.10]I look up\n"), beAlrightCue,
                "空间音频: 读出偏移与立体声时长")
    expectEqual(LRCParser.parseSpatialAudioCue("[am-spatial:-131/178721]\n"),
                LRCParser.SpatialAudioCue(lyricOffsetMs: -131, stereoDurationMs: 178721), "空间音频: 负偏移")
    expectEqual(LRCParser.parseSpatialAudioCue("[am-spatial:0/196373]\n") == nil, true, "空间音频: 偏移为 0 等于没有")
    expectEqual(LRCParser.parseSpatialAudioCue("[am-spatial:1672/0]\n") == nil, true, "空间音频: 立体声时长未知不认")
    expectEqual(LRCParser.parseSpatialAudioCue("[am-spatial:20000/196373]\n") == nil, true, "空间音频: 超出可信上限不认")
    expectEqual(LRCParser.parseSpatialAudioCue("[offset:242]\n[00:01.00]x\n") == nil, true, "空间音频: 没有这行标签")
    expectEqual(LRCParser.parse("[am-spatial:1672/196373]\n[00:04.10]I look up\n"),
                [LyricLine(timeMs: 4100, text: "I look up")], "空间音频: 标签行不会被当成一句歌词")
    expectEqual(YRCParser.parse("[am-spatial:1672/196373]\n[4107,3178](4107,267,0)I\n").count, 1,
                "空间音频: 逐字解析同样跳过标签行")
    expectEqual(LRCParser.parseOffsetMs("[am-spatial:1672/196373]\n"), 0, "空间音频: 不会被当成 [offset:]")
    do {
        let engine = LyricsSyncEngine()
        _ = engine.load(lyrics: "[am-spatial:1672/196373]\n[00:04.10]a\n[00:07.28]b\n",
                        lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.spatialAudioCue, beAlrightCue, "空间音频: 引擎从整行正文读出")
        expectEqual(engine.effectiveOffsetMs, 0, "空间音频: 引擎自己不加,用不用由播放源定")
        _ = engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "",
                        lyricsYRC: "[am-spatial:1672/196373]\n[4107,3178](4107,267,0)a\n")
        expectEqual(engine.spatialAudioCue, beAlrightCue, "空间音频: 整行为空时从逐字正文读出")
        _ = engine.load(lyrics: "[00:04.10]a\n[00:07.28]b\n", lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.spatialAudioCue == nil, true, "空间音频: 换成不带标签的歌词后清掉")
    }

    expectEqual(
        LRCParser.parse("[ti:Test Song]\n[by:Someone]\n[00:00.00]actual line\n"),
        [LyricLine(timeMs: 0, text: "actual line")],
        "LRC: 跳过纯标签/元信息行"
    )

    expectEqual(LRCParser.parse("just plain text\n"), [], "LRC: 无时间戳的行整体忽略")
    expectEqual(
        LRCParser.parse("[00:31.90] [[Verse 1]]I was wandering\n[01:37.42] let me[[Chorus 1]]How does it feel\n"
                        + "[02:59.26] cold inside[[Chorus 2]] [[Verse 3]]Like stranger\n").map(\.text),
        ["I was wandering", "let me How does it feel", "cold inside Like stranger"],
        "LRC: 两层方括号的段落标记整段剥掉、不留「]」,夹在两句中间的换成一个空格"
    )
    expectEqual(LRCParser.parse(""), [], "LRC: 空输入")

    expectEqual(
        LRCParser.parse("[00:05.00]second\n[00:01.00]first\n").map(\.timeMs),
        [1000, 5000],
        "LRC: 输出按时间排序(输入乱序)"
    )

    // CRLF 换行(酷狗等社区上传内容常见 Windows 风格换行)——Swift 把 "\r\n" 当成一个扩展
    // 字形簇,split(separator:"\n") 按 Character 比较匹配不上,会导致整份文本切不开、
    // tagRegex(无 ^ 锚点)在这"一整行"里找到多个时间戳,但方括号剥离只对整份文本做了一次,
    // 于是每个时间戳都各自生成一条 LyricLine、text 却全部是同一份"整首歌拼在一起"的巨大
    // 字符串——这正是"酷狗歌词整个桌面都是歌词"这个坑的根因,回归测试要覆盖。
    expectEqual(
        LRCParser.parse("[00:01.00]first\r\n[00:02.00]second\r\n[00:03.00]third\r\n"),
        [LyricLine(timeMs: 1000, text: "first"), LyricLine(timeMs: 2000, text: "second"), LyricLine(timeMs: 3000, text: "third")],
        "LRC: CRLF换行正确切成三条独立行,而非合并成一整块"
    )

    // ---- YRCParser ----

    do {
        let text = "[1000,2000](1000,500,0)la (1500,500,0)la (2000,500,0)la "
        let lines = YRCParser.parse(text)
        expectEqual(lines.count, 1, "YRC: 单行解析出恰好一条")
        expectEqual(lines.first?.timeMs, 1000, "YRC: 行时间戳")
        expectEqual(lines.first?.words ?? [], [
            LyricWord(startMs: 1000, durationMs: 500, text: "la "),
            LyricWord(startMs: 1500, durationMs: 500, text: "la "),
            LyricWord(startMs: 2000, durationMs: 500, text: "la "),
        ], "YRC: 逐字词数组")
    }

    do {
        let text = "[0,1000](0,0,0)(500,500,0)word"
        let lines = YRCParser.parse(text)
        expectEqual(lines.first?.words ?? [], [LyricWord(startMs: 500, durationMs: 500, text: "word")], "YRC: 跳过零宽标记词")
    }

    expectEqual(YRCParser.parse("[0,1000](0,0,0)(100,0,0)"), [], "YRC: 整行全是零宽标记则整行跳过")
    expectEqual(YRCParser.parse("no header here (1,2,0)x"), [], "YRC: 没有行头的行忽略")

    do {
        // 行头之后、第一个字的时间戳之前的字并进第一个字,起点提前到行首;只有空白不算。
        let lines = YRCParser.parse("[311,775]歌名 (311,159,0)(版本)(470,184,0) - (654,168,0)歌手")
        expectEqual(lines.first?.words.map(\.text).joined(), "歌名 (版本) - 歌手", "YRC: 行首没带时间戳的字收进来")
        expectEqual(lines.first?.words.first, LyricWord(startMs: 311, durationMs: 159, text: "歌名 (版本)"),
                    "YRC: 行首那段字并进第一个字,字数不变")
        expectEqual(YRCParser.parse("[1000,2000](Calling )(1970,430,0) Live").first?.words ?? [],
                    [LyricWord(startMs: 1000, durationMs: 1400, text: "(Calling ) Live")],
                    "YRC: 并进去的字从行首开始,唱到第一个字结束")
        expectEqual(YRCParser.parse("[0,1000]   (0,500,0)word").first?.words ?? [],
                    [LyricWord(startMs: 0, durationMs: 500, text: "word")], "YRC: 行首只有空白不算")
    }

    do {
        // 修复:词文字本身含字面括号(和声/口白标注常见,比如"(oh)")时,不能被
        // 误判成"下一个时间戳元组开始了"而截断丢字,详见 wordRegex 定义处的注释。
        let text = "[0,3000](0,500,0)Hello(1600,400,0)(oh)(2100,300,0)world"
        let lines = YRCParser.parse(text)
        expectEqual(lines.first?.words ?? [], [
            LyricWord(startMs: 0, durationMs: 500, text: "Hello"),
            LyricWord(startMs: 1600, durationMs: 400, text: "(oh)"),
            LyricWord(startMs: 2100, durationMs: 300, text: "world"),
        ], "YRC: 词文字含字面括号时不会被误判丢字")
    }

    do {
        // 修复:那条修复的负向前瞻只认"紧跟着的是完整三段式
        // (数字,数字,数字)"才算真时间戳——真实缓存数据(Michael Jackson《Morphine》标题行
        // 括号注音部分)里给标点配的元组缺了第三段 flag,变成畸形两段式 (18040,2255),
        // 既不满足三段式、又不是真的该保留的字面文字(纯数字,不是人写的歌词内容),会被
        // 上面那条负向前瞻整个当成字面文字吃进相邻词里,把裸数字原样吐给用户看。
        let text = "[0,3000](0,500,0)Jackson(1600,500,0) ((1000,500)(2100,300,0)word(2400,300,0)(2700,300)"
        let lines = YRCParser.parse(text)
        expectEqual(lines.first?.words ?? [], [
            LyricWord(startMs: 0, durationMs: 500, text: "Jackson"),
            LyricWord(startMs: 1600, durationMs: 500, text: " ("),
            LyricWord(startMs: 2100, durationMs: 300, text: "word"),
        ], "YRC: 畸形两段式元组(缺 flag)被整体切掉,不会把裸数字吐给用户")
    }

    expectEqual(
        YRCParser.parse("[5000,1000](5000,500,0)second\n[1000,1000](1000,500,0)first\n").map(\.timeMs),
        [1000, 5000],
        "YRC: 输出按时间排序(输入乱序)"
    )

    expectEqual(YRCParser.parse(""), [], "YRC: 空输入")

    // 见上面 LRCParser 同一处注释——CRLF 换行会让 YRCParser 更彻底地失败:整份文本切不开后,
    // headRegex 有 ^ 锚点、匹配不上"一整行"开头(通常是元信息标签而非 [数字,数字]),直接
    // 整份解析结果为空(比 LRCParser 的"表面有行、内容全错"更隐蔽,会静默退化成没有逐字数据)。
    expectEqual(
        YRCParser.parse("[1000,500](1000,500,0)la \r\n[2000,500](2000,500,0)la \r\n"),
        [
            LyricLineWords(timeMs: 1000, words: [LyricWord(startMs: 1000, durationMs: 500, text: "la ")], durationMs: 500),
            LyricLineWords(timeMs: 2000, words: [LyricWord(startMs: 2000, durationMs: 500, text: "la ")], durationMs: 500),
        ],
        "YRC: CRLF换行正确切成两条独立行,而非整份解析失败"
    )

    // MARK: - LyricWordClusters:逐字词的边界对齐到字素簇(08 章决策 73)
    //
    // 按码位切开的逐字词,各展示面逐词单独排字,词首的组合符号会被画成虚线圈「◌」。
    do {
        func perScalar(_ text: String, step: Int = 100) -> [LyricWord] {
            text.unicodeScalars.enumerated().map { i, u in
                LyricWord(startMs: i * step, durationMs: step, text: String(Character(u)))
            }
        }
        func startsWithMark(_ text: String) -> Bool {
            guard let u = text.unicodeScalars.first else { return false }
            switch u.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return u.value == 0x200D
            }
        }
        func check(_ text: String, _ label: String) {
            let merged = LyricWordClusters.merging(perScalar(text))
            expectEqual(merged.map(\.text).joined(), text, "字素簇: \(label) 拼回去一字不差")
            expectEqual(merged.dropFirst().filter { startsWithMark($0.text) }.map(\.text), [],
                        "字素簇: \(label) 没有以组合符号 / ZWJ 开头的词")
            let splitsCluster = zip(merged, merged.dropFirst()).contains {
                ($0.text + $1.text).count != $0.text.count + $1.text.count
            }
            expectEqual(splitsCluster, false, "字素簇: \(label) 相邻两个词之间不切开一个字")
        }
        check("पाया मैंने तुम्हें", "天城文")
        check("สวัสดี ค่ะ น้ำ", "泰文上下标元音和声调")
        check("আমার সোনার", "孟加拉文")
        check("தமிழ் நாடு", "泰米尔文")
        check("مَرْحَبًا", "阿拉伯文元音符号")
        check("שָׁלוֹם", "希伯来文点符")
        check("e\u{301}te\u{301} o\u{323}\u{300}", "拉丁字母加组合重音")
        check("\u{1100}\u{1161}\u{11A8}\u{1102}\u{1165}", "谚文分解形式")
        check("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1E8}\u{1F1F3}\u{1F44D}\u{1F3FD}", "emoji ZWJ 序列、国旗、肤色")

        let hindi = LyricWordClusters.merging(perScalar("पाया"))
        expectEqual(hindi, [LyricWord(startMs: 0, durationMs: 200, text: "पा"), LyricWord(startMs: 200, durationMs: 200, text: "या")],
                    "字素簇: 并掉的词把上一个词的终点延到自己的终点,起点不动")
        let partial = LyricWordClusters.merging([LyricWord(startMs: 0, durationMs: 100, text: "प"),
                                                LyricWord(startMs: 100, durationMs: 300, text: "ाया")])
        expectEqual(partial, [LyricWord(startMs: 0, durationMs: 100, text: "पा"),
                              LyricWord(startMs: 100, durationMs: 300, text: "या")],
                    "字素簇: 词首挪走一截后剩下的部分时间不动")
        let whole = [LyricWord(startMs: 0, durationMs: 300, text: "पाया "), LyricWord(startMs: 300, durationMs: 300, text: "मैंने "),
                     LyricWord(startMs: 600, durationMs: 100, text: "a"), LyricWord(startMs: 700, durationMs: 100, text: "b")]
        expectEqual(LyricWordClusters.merging(whole), whole, "字素簇: 本来就按字切的词一个不动")
        expectEqual(LyricWordClusters.merging([LyricWord(startMs: 0, durationMs: 100, text: "\u{093E}x")]).map(\.text),
                    ["\u{093E}x"], "字素簇: 行首的词前面没有可并的,原样留着")

        // 整条加载路:逐字歌词按码位切的,歌词窗口拿到的词已经对齐到字。
        let yrc = "[1000,1800]" + "पाया मैंने".unicodeScalars.enumerated()
            .map { "(\(1000 + $0 * 100),100,0)\(String(Character($1)))" }.joined()
        let engine = LyricsSyncEngine()
        _ = engine.load(lyrics: "[00:01.00]पाया मैंने", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        let words = engine.allLines(idPrefix: "t").first?.line.words?.map(\.text) ?? []
        expectEqual(words, ["पा", "या", " ", "मैं", "ने"], "字素簇: 加载后天城文逐字词按字素簇切")
        expectEqual(words.filter { startsWithMark($0) }, [], "字素簇: 加载后没有以组合符号开头的逐字词")

        expectEqual(LyricsWordEmphasis.glyphRanges("पाया "), [0..<2, 2..<4], "字素簇: 长音逐字形按字素簇分,元音符号跟着基字")
        expectEqual(LyricsWordEmphasis.glyphRanges("मिलाया"), [0..<2, 2..<4, 4..<6],
                    "字素簇: 排在基字前面的短 i 元音符号也归它的基字")
        expectEqual(LyricsWordEmphasis.glyphRanges("e\u{301}x"), [0..<2, 2..<3], "字素簇: 组合重音跟字母算一个字形")
        expectEqual(LyricsWordEmphasis.glyphRanges("पाया ").count, LyricsWordEmphasis.glyphCount("पाया "),
                    "字素簇: 字形范围跟字形数一一对应")

        // 跨行:歌词源把行切在一个字中间,下一行开头是组合符号(泰文「…ในช」/「ีวิต」)。
        func scalarWords(_ text: String, from start: Int, step: Int = 50) -> [LyricWord] {
            text.unicodeScalars.enumerated().map { i, u in
                LyricWord(startMs: start + i * step, durationMs: step, text: String(Character(u)))
            }
        }
        let thai = [LyricLineWords(timeMs: 0, words: scalarWords("ในช", from: 0, step: 300)),
                    LyricLineWords(timeMs: 1000, words: [LyricWord(startMs: 1000, durationMs: 282, text: "\u{0E35}"),
                                                         LyricWord(startMs: 1282, durationMs: 94, text: "ว"),
                                                         LyricWord(startMs: 1376, durationMs: 47, text: "\u{0E34}"),
                                                         LyricWord(startMs: 1423, durationMs: 138, text: "ต")])]
        let thaiMerged = LyricWordClusters.mergingLineStarts(LyricWordClusters.merging(thai))
        expectEqual(thaiMerged.map { $0.words.map(\.text).joined() }, ["ในชี", "วิต"], "字素簇跨行: 行首的元音符号挪回上一行末尾")
        expectEqual(thaiMerged.filter { startsWithMark($0.words.first?.text ?? "") }.count, 0, "字素簇跨行: 没有以组合符号开头的行")
        expectEqual(thaiMerged[0].words.last, LyricWord(startMs: 600, durationMs: 400, text: "ชี"),
                    "字素簇跨行: 挪走的词时间并进上一行最后一个词,终点不越过这一行行头")
        expectEqual(thaiMerged[1].timeMs, 1000, "字素簇跨行: 行头时间不动")
        expectEqual(thaiMerged[1].words, [LyricWord(startMs: 1282, durationMs: 141, text: "วิ"),
                                          LyricWord(startMs: 1423, durationMs: 138, text: "ต")],
                    "字素簇跨行: 剩下的词时间不动")
        let arabic = [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 500, text: "وجرود")]),
                      LyricLineWords(timeMs: 800, words: [LyricWord(startMs: 800, durationMs: 300, text: "\u{0650}إنت "),
                                                          LyricWord(startMs: 1100, durationMs: 300, text: "إنت")])]
        expectEqual(LyricWordClusters.mergingLineStarts(arabic),
                    [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 500, text: "وجرود\u{0650}")]),
                     LyricLineWords(timeMs: 800, words: [LyricWord(startMs: 800, durationMs: 300, text: "إنت "),
                                                         LyricWord(startMs: 1100, durationMs: 300, text: "إنت")])],
                    "字素簇跨行: 只挪走词首一截时,上一个词的终点和剩下部分的时间都不动")
        let lone = [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 100, text: "ช")]),
                    LyricLineWords(timeMs: 500, words: [LyricWord(startMs: 500, durationMs: 900, text: "\u{0E35}")]),
                    LyricLineWords(timeMs: 1200, words: [LyricWord(startMs: 1200, durationMs: 100, text: "ว")])]
        expectEqual(LyricWordClusters.mergingLineStarts(lone),
                    [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 1200, text: "ชี")]),
                     LyricLineWords(timeMs: 1200, words: [LyricWord(startMs: 1200, durationMs: 100, text: "ว")])],
                    "字素簇跨行: 挪空的行整行并掉,终点不越过再下一行的行头")
        let firstLine = [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 100, text: "\u{0E35}ว")]),
                         LyricLineWords(timeMs: 500, words: [LyricWord(startMs: 500, durationMs: 100, text: "ต")])]
        expectEqual(LyricWordClusters.mergingLineStarts(firstLine), firstLine, "字素簇跨行: 第一行前面没有可并的,原样不动")
        let afterSpace = [LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 100, text: "ช ")]),
                          LyricLineWords(timeMs: 500, words: [LyricWord(startMs: 500, durationMs: 100, text: "\u{0E35}ว")])]
        expectEqual(LyricWordClusters.mergingLineStarts(afterSpace), afterSpace, "字素簇跨行: 上一行以空白结尾,不挪")
        let wholeLines = [LyricLineWords(timeMs: 0, words: scalarWords("पाया", from: 0)),
                          LyricLineWords(timeMs: 500, words: [LyricWord(startMs: 500, durationMs: 100, text: "मैं")])]
        expectEqual(LyricWordClusters.mergingLineStarts(wholeLines), wholeLines, "字素簇跨行: 行首是基字的合不成一个簇,原样不动")
        expectEqual(LyricWordClusters.mergingLineStarts([LyricLine(timeMs: 0, text: "สิ่งที่สวยงามในช"), LyricLine(timeMs: 1000, text: "\u{0E35}วิต"),
                                                         LyricLine(timeMs: 2000, text: "\u{0E35}")]),
                    [LyricLine(timeMs: 0, text: "สิ่งที่สวยงามในชี"), LyricLine(timeMs: 1000, text: "วิต\u{0E35}")],
                    "字素簇跨行: 整行歌词同样挪,挪完只剩组合符号的行并掉")

        // 整条加载路:逐字、整行两份都挪,译文仍按原来那一行挂。
        let lineA = "สิ่งที่สวยงามในช", lineB = "\u{0E35}วิต"
        func yrcLine(_ start: Int, _ text: String) -> String {
            "[\(start),\(text.unicodeScalars.count * 100)]" + text.unicodeScalars.enumerated()
                .map { "(\(start + $0 * 100),100,0)\(String(Character($1)))" }.joined()
        }
        let thaiEngine = LyricsSyncEngine()
        _ = thaiEngine.load(lyrics: "[00:01.00]\(lineA)\n[00:03.00]\(lineB)\n[00:05.00]ที่พบเจอ",
                            lyricsTr: "[00:01.00]生命中美好的事物\n[00:03.00]生命\n[00:05.00]遇见的",
                            lyricsRoma: "", lyricsYRC: [yrcLine(1000, lineA), yrcLine(3000, lineB), yrcLine(5000, "ที่พบเจอ")].joined(separator: "\n"))
        let thaiLines = thaiEngine.allLines(idPrefix: "th").map(\.line)
        expectEqual(thaiLines.map { $0.words?.map(\.text).joined() ?? "" }, ["สิ่งที่สวยงามในชี", "วิต", "ที่พบเจอ"],
                    "字素簇跨行: 加载后逐字行的行首没有组合符号")
        expectEqual(thaiLines.map(\.translation), ["生命中美好的事物", "生命", "遇见的"], "字素簇跨行: 挪过之后译文仍挂在原来那一行")
        let lrcOnly = LyricsSyncEngine()
        _ = lrcOnly.load(lyrics: "[00:01.00]\(lineA)\n[00:03.00]\(lineB)", lyricsTr: "[00:01.00]甲\n[00:03.00]乙",
                         lyricsRoma: "", lyricsYRC: "")
        expectEqual(lrcOnly.allLines(idPrefix: "tl").map { [$0.line.mainText ?? "", $0.line.translation ?? ""] },
                    [["สิ่งที่สวยงามในชี", "甲"], ["วิต", "乙"]], "字素簇跨行: 只有整行歌词时同样挪,译文对得上")

        // 跨行只挪本身不能起头的码位:上一行以「辅音 + virama」结尾、下一行以辅音开头,Unicode 15.1 起的运行时按 GB9c
        // 把两段算成一个字素簇,但换行就是词界,不挪。断言不随运行时的 Unicode 版本变。
        let conjunctPairs = [("നിന്റെ കണ്ണിലെ നിറം കണ്ട് കയ്യിലെ വള കണ്ട്", "കാലിലെ കൊലുസിട്ട് എന്നെ നീ കുടുക്കി"),
                             ("गलेऽवलम्ब्य लम्बितां भुजङ्गतुङ्गमालिकाम्", "डमड्डमड्डमड्डमन्निनादवड्डमर्वयं"),
                             ("రామ్", "రఘునందన రఘు రఘునందన")]
        for (upper, lower) in conjunctPairs {
            let plain = [LyricLine(timeMs: 0, text: upper), LyricLine(timeMs: 1000, text: lower)]
            expectEqual(LyricWordClusters.mergingLineStarts(plain), plain, "字素簇跨行: 上一行以 virama 结尾、下一行以辅音开头不挪(整行)「\(lower)」")
            let pieces = upper.split(separator: " ")
            let upperWords = pieces.enumerated().map { i, w in
                LyricWord(startMs: i * 100, durationMs: 100, text: i + 1 < pieces.count ? String(w) + " " : String(w))
            }
            let worded = [LyricLineWords(timeMs: 0, words: upperWords),
                          LyricLineWords(timeMs: 1000, words: [LyricWord(startMs: 1000, durationMs: 300, text: lower)])]
            expectEqual(LyricWordClusters.mergingLineStarts(worded), worded, "字素簇跨行: 上一行以 virama 结尾、下一行以辅音开头不挪(逐字)「\(lower)」")
        }
        expectEqual(LyricWordClusters.mergingLineStarts([LyricLine(timeMs: 0, text: "क"), LyricLine(timeMs: 1000, text: "\u{094D}षा")]),
                    [LyricLine(timeMs: 0, text: "क\u{094D}"), LyricLine(timeMs: 1000, text: "षा")],
                    "字素簇跨行: 行首的 virama 挪回去,后面的辅音留在本行")
        expectEqual(LyricWordClusters.mergingLineStarts([LyricLine(timeMs: 0, text: "ท"), LyricLine(timeMs: 1000, text: "\u{0E33}งาน")]),
                    [LyricLine(timeMs: 0, text: "ท\u{0E33}"), LyricLine(timeMs: 1000, text: "งาน")],
                    "字素簇跨行: 行首的泰文 ำ(类别是字母)仍挪回上一行")
        expectEqual(LyricWordClusters.mergingLineStarts([LyricLineWords(timeMs: 0, words: [LyricWord(startMs: 0, durationMs: 100, text: "ｺ")]),
                                                         LyricLineWords(timeMs: 500, words: [LyricWord(startMs: 500, durationMs: 100, text: "\u{FF9E}"),
                                                                                             LyricWord(startMs: 600, durationMs: 100, text: "ﾚ")])]).map { $0.words.map(\.text).joined() },
                    ["ｺ\u{FF9E}", "ﾚ"], "字素簇跨行: 行首的半角浊点(类别是字母)仍挪回上一行")
        expectEqual(["\u{0E35}", "\u{0E33}", "\u{FF9E}", "\u{094D}", "\u{093E}", "\u{0650}", "\u{200D}", "\u{1F3FD}", "\u{0301}"]
                        .map { LyricWordClusters.cannotStartCluster($0.unicodeScalars.first!) },
                    Array(repeating: true, count: 9), "字素簇跨行: 组合符号、spacing mark、泰文 ำ、半角浊点、ZWJ、肤色不能起头")
        expectEqual(["क", "ക", "ర", "ष", "ก", "ｺ", "a", "\u{1F1E8}", "\u{1161}"].map { LyricWordClusters.cannotStartCluster($0.unicodeScalars.first!) },
                    Array(repeating: false, count: 9), "字素簇跨行: 辅音、字母、区域指示符、谚文元音能起头")

        // 长音强调的字母数门槛:下限按码位(至少 2),上限按含字母的字素簇(至多 7)。
        func eligible(_ text: String) -> Bool { LyricsWordEmphasis.isEligible(text: text, durationMs: 1500) }
        func eligibleByScalars(_ text: String) -> Bool {
            LyricsWordEmphasis.letterRange.contains(text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count)
        }
        expectEqual([eligible("evth\u{00ED}ni"), eligible("evthi\u{0301}ni")], [true, true], "长音门槛: 重音合成、分解两种写法判得一样")
        expectEqual([eligible("יִשְׂרָאֵל"), eligible("ישראל")], [true, true], "长音门槛: 带不带点符判得一样")
        expectEqual([eligible("वासुदेवाय"), eligible("ไม่อยากจำ")], [true, true], "长音门槛: 上限按字素簇数,天城文、泰文短语进得来")
        expectEqual([eligible("है"), eligible("हैं"), eligible("รู้"), eligible("e\u{0300}")], [true, true, true, true],
                    "长音门槛: 一个字素簇、两个以上码位的词照旧够格")
        expectEqual([eligible("I "), eligible("beautiful"), eligible("abcdefgh")], [false, false, false],
                    "长音门槛: 单个字母、超过 7 个字素簇的照旧不够格")
        let gateSamples = ["heart", "alone", "cold?", "lone ", "पाया", "मैंने ", "तुम्हें", "है", "हैं", "हो", "สวัสดี", "ค่ะ", "รู้", "น้ำ",
                           "আমার", "தமிழ்", "போ", "ஹே,", "مَرْحَبًا", "شو ", "שָׁלוֹם", "e\u{0301}te\u{0301}", "o\u{0323}\u{0300}", "e\u{0300}",
                           "Thành", "ọ̀ ", "naïve", "Ελλάδα", "привет", "abcdefg", "o\u{0308}k", "a1b2", "-ok-"]
        expectEqual(gateSamples.filter { eligibleByScalars($0) && !eligible($0) }, [],
                    "长音门槛: 按码位数够格的样例全部仍够格")
    }

    // MARK: - LyricTimelineNormalizer:逐字时间轴合法性归一化
    //
    // 规则与阈值的依据见 LyricTimelineNormalizer 头注(全库 3071 首实测)。这里钉住每条规则的
    // 数值行为:夹到哪、终点动不动、什么情况退化、退化成什么形状、边界(最后一行 / 同时间戳 / 空)。
    do {
        let W = LyricTimelineNormalizer.tailWindowMs
        func line(_ t: Int, _ ws: [(Int, Int, String)]) -> LyricLineWords {
            LyricLineWords(timeMs: t, words: ws.map { LyricWord(startMs: $0.0, durationMs: $0.1, text: $0.2) })
        }
        expectEqual(W, KaraokeFill.lineTailLeadMs + KaraokeFill.minTailFillMs,
                    "时间轴归一化: 拉回窗口 = 换行提前量 + 最短填色时长,跟 KaraokeFill 绑定")

        // 合法数据原样返回,报告为空
        let ok = [line(1000, [(1000, 300, "a"), (1300, 300, "b")]), line(2000, [(2000, 500, "c")])]
        let r0 = LyricTimelineNormalizer.normalize(ok)
        expectEqual(r0.lines, ok, "时间轴归一化: 合法数据一个字不动")
        expectEqual(r0.report.isEmpty, true, "时间轴归一化: 合法数据报告为空")

        // 字起点早于行首 ≤250ms:夹到行首,终点不动
        let before = [line(1000, [(900, 400, "a"), (1300, 300, "b")]), line(2000, [(2000, 500, "c")])]
        let r1 = LyricTimelineNormalizer.normalize(before)
        expectEqual(r1.lines[0].words[0], LyricWord(startMs: 1000, durationMs: 300, text: "a"),
                    "时间轴归一化: 早于行首 100ms 的字夹到行首、终点不动")
        expectEqual(r1.lines[0].words[1], LyricWord(startMs: 1300, durationMs: 300, text: "b"),
                    "时间轴归一化: 同行其它字不受影响")
        expectEqual(r1.report.clampedToLineStart, 1, "时间轴归一化: 行首夹取计数")

        // 早于行首 >250ms:整行退化成一个字,文字拼接,从行首扫到下一行开始
        let far = [line(1000, [(600, 400, "a"), (1300, 300, "b")]), line(2000, [(2000, 500, "c")])]
        let r2 = LyricTimelineNormalizer.normalize(far)
        expectEqual(r2.lines[0].words, [LyricWord(startMs: 1000, durationMs: 1000, text: "ab")],
                    "时间轴归一化: 早于行首 400ms → 整行退化为单字匀速扫过,文字不丢")
        expectEqual(r2.report.degradedLines[.wordBeforeLine], 1, "时间轴归一化: 退化原因 word_before_line")
        expectEqual(r2.lines[1], far[1], "时间轴归一化: 退化只影响那一行")

        // 起点正好等于下一行开始(网易云行尾标点、时长 0):拉到 next - W,终点不动 → 时长变成 W
        let punct = [line(1000, [(1000, 300, "a"), (2000, 0, "?")]), line(2000, [(2000, 500, "c")])]
        let r3 = LyricTimelineNormalizer.normalize(punct)
        expectEqual(r3.lines[0].words[1], LyricWord(startMs: 2000 - W, durationMs: W, text: "?"),
                    "时间轴归一化: 起点=下一行起点的字拉回换行前 W 毫秒,终点不动")
        expectEqual(r3.report.clampedBeforeNextLine, 1, "时间轴归一化: 下一行夹取计数")

        // 晚于下一行 100ms 的真词(酷狗/QQ 形态):同样拉回,终点保留
        let late = [line(1000, [(1000, 300, "a"), (2100, 200, "b")]), line(2000, [(2000, 500, "c")])]
        let r4 = LyricTimelineNormalizer.normalize(late)
        expectEqual(r4.lines[0].words[1], LyricWord(startMs: 2000 - W, durationMs: 2300 - (2000 - W), text: "b"),
                    "时间轴归一化: 晚于下一行 100ms 的字拉回 next-W,终点 2300 不动")

        // 晚于下一行 >250ms:整行退化
        let veryLate = [line(1000, [(1000, 300, "a"), (2400, 200, "b")]), line(2000, [(2000, 500, "c")])]
        let r5 = LyricTimelineNormalizer.normalize(veryLate)
        expectEqual(r5.report.degradedLines[.wordAfterNextLine], 1, "时间轴归一化: 晚 400ms → 退化 word_after_next_line")
        expectEqual(r5.lines[0].words, [LyricWord(startMs: 1000, durationMs: 1000, text: "ab")],
                    "时间轴归一化: 退化行从行首扫到下一行开始")

        // 起点倒退:整行退化
        let dec = [line(1000, [(1000, 300, "a"), (1500, 300, "b"), (1200, 300, "c")]), line(3000, [(3000, 500, "d")])]
        let r6 = LyricTimelineNormalizer.normalize(dec)
        expectEqual(r6.lines[0].words, [LyricWord(startMs: 1000, durationMs: 2000, text: "abc")],
                    "时间轴归一化: 字起点倒退 → 整行退化")
        expectEqual(r6.report.degradedLines[.wordStartDecreased], 1, "时间轴归一化: 退化原因 word_start_decreased")

        // 最后一行没有下一行:晚起点不判;退化时长到原最后一字终点
        let last = [line(1000, [(1000, 300, "a"), (9000, 200, "b")])]
        expectEqual(LyricTimelineNormalizer.normalize(last).lines, last, "时间轴归一化: 最后一行没有边界,晚起点不动")
        let lastDec = [line(1000, [(1000, 300, "a"), (1500, 300, "b"), (1200, 800, "c")])]
        expectEqual(LyricTimelineNormalizer.normalize(lastDec).lines[0].words,
                    [LyricWord(startMs: 1000, durationMs: 1000, text: "abc")],
                    "时间轴归一化: 最后一行退化时长 = 原最后一字终点(2000) - 行首")

        // 相邻行同一时间戳(对唱两声部/重复行):没有可用边界,不能把整行判成越过下一行
        let same = [line(1000, [(1000, 300, "a"), (1300, 300, "b")]), line(1000, [(1000, 300, "c")]), line(2000, [(2000, 100, "d")])]
        let r7 = LyricTimelineNormalizer.normalize(same)
        expectEqual(r7.lines[0].words, same[0].words, "时间轴归一化: 同时间戳的下一行不算边界")
        expectEqual(r7.report.isEmpty, true, "时间轴归一化: 同时间戳场景报告为空")

        // 拉回 next-W 时不能倒退到前一个字之前,也不能早于行首
        let crowd = [line(1000, [(1000, 300, "a"), (1900, 50, "b"), (2000, 50, "c")]), line(2000, [(2000, 500, "d")])]
        let r8 = LyricTimelineNormalizer.normalize(crowd)
        expectEqual(r8.lines[0].words[2].startMs, 1900, "时间轴归一化: 拉回不越过前一个字的起点")
        let short = [line(1900, [(2000, 50, "a")]), line(2000, [(2000, 500, "b")])]
        let r9 = LyricTimelineNormalizer.normalize(short)
        expectEqual(r9.lines[0].words[0].startMs, 1900, "时间轴归一化: 行比 W 短时拉回到行首为止")

        expectEqual(LyricTimelineNormalizer.normalize([]).lines, [], "时间轴归一化: 空输入")

        // 行头声明的行长盖住了越过下一行的词(对唱重叠):照原样保留,单行展示面另用 singleLineForm 套规则 3。
        func declared(_ t: Int, _ dur: Int, _ ws: [(Int, Int, String)]) -> LyricLineWords {
            LyricLineWords(timeMs: t, words: ws.map { LyricWord(startMs: $0.0, durationMs: $0.1, text: $0.2) },
                           durationMs: dur)
        }
        let duet = [declared(1000, 1600, [(1000, 300, "a"), (2400, 200, "b")]), declared(2000, 500, [(2000, 500, "c")])]
        let rd = LyricTimelineNormalizer.normalize(duet)
        expectEqual(rd.lines[0].words, duet[0].words, "时间轴归一化: 声明行长盖住的重叠词原样保留")
        expectEqual(rd.keptOverlapLineTimes, [1000], "时间轴归一化: 记下保留重叠的行")
        expectEqual(LyricTimelineNormalizer.singleLineForm(rd.lines[0], nextStart: 2000).words,
                    [LyricWord(startMs: 1000, durationMs: 1000, text: "ab")],
                    "时间轴归一化: 单行展示面拿规则 3 的退化形态")
        expectEqual(rd.report.keptDeclaredOverlap, 1, "时间轴归一化: 保留重叠计数")
        expectEqual(rd.report.degradedLineCount, 0, "时间轴归一化: 保留的行不算退化")
        let nearDuet = [declared(1000, 1400, [(1000, 300, "a"), (2100, 300, "b")]), declared(2000, 500, [(2000, 500, "c")])]
        let rn = LyricTimelineNormalizer.normalize(nearDuet)
        expectEqual(rn.lines[0].words, nearDuet[0].words, "时间轴归一化: 越过 100ms 的重叠词也不拉回")
        expectEqual(LyricTimelineNormalizer.singleLineForm(rn.lines[0], nextStart: 2000).words[1].startMs, 2000 - W,
                    "时间轴归一化: 单行形态照旧拉回")
        let overrun = [declared(1000, 1000, [(1000, 300, "a"), (2400, 200, "b")]), declared(2000, 500, [(2000, 500, "c")])]
        let ro = LyricTimelineNormalizer.normalize(overrun)
        expectEqual(ro.lines[0].words, [LyricWord(startMs: 1000, durationMs: 1000, text: "ab")],
                    "时间轴归一化: 词超出声明行长的照旧退化")
        expectEqual(ro.keptOverlapLineTimes.isEmpty, true, "时间轴归一化: 超出声明行长的不算保留重叠")
        expectEqual(YRCParser.parse("[1000,1600](1000,300,0)a(2400,200,0)b\n").first?.durationMs, 1600,
                    "YRC 解析: 保留行头声明的行长")
    }

    // ---- LyricsPreviewText ----
    //
    // 「搜索候选歌词」右侧预览框摘掉"永远不会显示的那几行"。判据必须跟播放路径同源,
    // 所以这里钉的是**边界**:该摘的摘干净、不该摘的一行都不能少。
    do {
        let head = "[ti:]\n[ar:]\n[al:]\n[by:krc转qrc工具]\n[offset:0]\n[00:20.50]One more card\n"
        expectEqual(
            LyricsPreviewText.forPreview(head),
            "[00:20.50]One more card",
            "预览: 元信息标签行(含空标签/工具签名/offset)整块摘掉"
        )

        expectEqual(
            LyricsPreviewText.forPreview("[00:00.00] 作词 : Prince\n[00:01.00] 作曲 : Prince\n[00:02.00] 制作人 : Prince\n[00:20.50]One more card\n"),
            "[00:20.50]One more card",
            "预览: 署名行走 creditLineDropDecisions 同一套判据"
        )

        // 时间戳是用户判断"有没有轴"的依据,摘行不等于摘时间戳。
        expectEqual(
            LyricsPreviewText.forPreview("[00:20.50]a\n[00:24.25]b\n"),
            "[00:20.50]a\n[00:24.25]b",
            "预览: 正文行连时间戳原样留着"
        )

        // 只有时间戳、后面没词的孤立行,播放路径(LRCParser.parse)也是整行跳过。
        expectEqual(
            LyricsPreviewText.forPreview("[00:20.50]\n[00:24.25]b\n"),
            "[00:24.25]b",
            "预览: 只有时间戳没正文的行摘掉"
        )

        // CRLF:按标量切才分得开(同 ManualPickLock 那处的坑),按字素簇切会整份不分行、
        // 于是一行都摘不掉。
        expectEqual(
            LyricsPreviewText.forPreview("[ti:]\r\n[00:20.50]a\r\n"),
            "[00:20.50]a",
            "预览: CRLF 换行照样分得开"
        )

        // 对唱标记每句都命中署名过滤的形状,豁免没传就是整首被摘空。
        let duet = "[00:10.00]周杰伦：我送你离开\n[00:12.00]周杰伦：千里之外\n[00:14.00]周杰伦：醉解千愁\n"
        expectEqual(
            LyricsPreviewText.forPreview(duet),
            duet.trimmingCharacters(in: .newlines),
            "预览: 对唱标记行带豁免,不被当署名摘掉"
        )

        // 纯文本候选(lrclib 那种没有时间戳的)靠空行分段,中间的空行要留着。
        expectEqual(
            LyricsPreviewText.forPreview("first verse\n\nsecond verse\n"),
            "first verse\n\nsecond verse",
            "预览: 纯文本候选中间的空行保留"
        )

        expectEqual(LyricsPreviewText.forPreview(""), "", "预览: 空输入")
        expectEqual(LyricsPreviewText.forPreview("[ti:]\n[ar:]\n"), "", "预览: 整份只有元信息 → 空")
    }

    // ---- LyricsPreviewText.rows ----
    //
    // 两栏预览的行跟歌词窗口走同一条路:署名行摘掉、一行多个时间戳展开、译文挂在同一时间那句下面;
    // 纯文本不带时间、分段空行留着。
    do {
        let lrc = "[ti:]\n[00:00.00] 作词 : Prince\n[00:01.00] 作曲 : Prince\n[00:02.00] 制作人 : Prince\n"
            + "[00:20.50]One more card\n[00:24.25][01:30.00]Hold on\n"
        let tr = "[00:20.50]再来一张\n[00:24.25]等一下\n"
        let rows = LyricsPreviewText.rows(lyrics: lrc, translation: tr)
        expectEqual(rows.map(\.timeMs), [20_500, 24_250, 90_000], "预览两栏: 元信息和署名行摘掉,一行两个时间戳展开成两行")
        expectEqual(rows.map(\.text), ["One more card", "Hold on", "Hold on"], "预览两栏: 正文不带时间戳")
        expectEqual(rows.first?.translation, "再来一张", "预览两栏: 译文挂在同一时间那句下面")
        expectEqual(LyricsPreviewText.rows(lyrics: "[00:20.50]a\n", translation: "").first?.translation, nil,
                    "预览两栏: 没有译文就是 nil")
        let plain = LyricsPreviewText.rows(lyrics: "first verse\n\nsecond verse\n", translation: "")
        expectEqual(plain.map(\.text), ["first verse", "", "second verse"], "预览两栏: 纯文本的分段空行留着")
        expectEqual(plain.allSatisfy { $0.timeMs == nil }, true, "预览两栏: 纯文本不带时间")
        expectEqual(LyricsPreviewText.rows(lyrics: "", translation: ""), [], "预览两栏: 空输入")
        expectEqual(LyricsPreviewText.timeLabel(22_310), "00:22.31", "预览两栏: 时间写成 mm:ss.xx")
        expectEqual(LyricsPreviewText.timeLabel(3_723_459), "62:03.45", "预览两栏: 分钟不封顶、百分秒截断")
    }

    // ---- LyricsBodyEdit ----
    //
    // 「歌词管理」详情页「歌词(LRC)」编辑框只显示正文,但保存时被摘掉的行一行都不能丢(`[offset:]` 有人消费)。
    // 用户圈图那首(宇多田光《One Last Kiss》,QQ 源)的真实形状:十行元信息标签 + 「曲名 - 歌手」+「词:」「曲:」三行署名。
    do {
        let raw = "[id:$00000000]\n[ar:宇多田光 (宇多田ヒカル)]\n[ti:One Last Kiss (最后一吻)]\n[by:]\n[hash:]\n[al:One Last Kiss]\n[sign:]\n[qq:]\n[total:0]\n[offset:0]\n[00:00.00]One Last Kiss - 宇多田光 (宇多田ヒカル)\n[00:09.57]词: 宇多田ヒカル\n[00:14.67]曲: 宇多田ヒカル\n[00:20.69]初めてのルーブルは\n[00:23.01]なんてことはなかったわ\n[03:00.00]词: 宇多田ヒカル\n"
        let edit = LyricsBodyEdit(lyrics: raw, title: "One Last Kiss", artist: "宇多田光")
        expectEqual(edit.body, "[00:20.69]初めてのルーブルは\n[00:23.01]なんてことはなかったわ", "正文编辑: 元信息标签 + 开头「曲名 - 歌手」/ 词 / 曲 署名全部摘掉,只剩正文")
        expectEqual(edit.hiddenPrefix.count, 13, "正文编辑: 第一条正文之前的 13 行原样留底(10 标签 + 3 署名)")
        expectEqual(edit.hiddenPrefix.first ?? "", "[id:$00000000]", "正文编辑: 留底原序 —— 首行")
        expectEqual(edit.hiddenPrefix.last ?? "", "[00:14.67]曲: 宇多田ヒカル", "正文编辑: 留底原序 —— 末行")
        expectEqual(edit.hiddenSuffix, ["[03:00.00]词: 宇多田ヒカル"], "正文编辑: 正文之后的署名留底到后缀")
        expectEqual(edit.reassembled(body: edit.body), raw, "正文编辑: 没改过 → 原文一字不动(指纹 / 脏判定不受影响)")
        expectEqual(
            edit.reassembled(body: "[00:20.69]改过的第一句\n[00:23.01]なんてことはなかったわ"),
            "[id:$00000000]\n[ar:宇多田光 (宇多田ヒカル)]\n[ti:One Last Kiss (最后一吻)]\n[by:]\n[hash:]\n[al:One Last Kiss]\n[sign:]\n[qq:]\n[total:0]\n[offset:0]\n[00:00.00]One Last Kiss - 宇多田光 (宇多田ヒカル)\n[00:09.57]词: 宇多田ヒカル\n[00:14.67]曲: 宇多田ヒカル\n[00:20.69]改过的第一句\n[00:23.01]なんてことはなかったわ\n[03:00.00]词: 宇多田ヒカル\n",
            "正文编辑: 改过 → 前缀 + 新正文 + 后缀,offset 等标签不丢,尾部换行保留"
        )
        // 用户在正文里加空行 / 删行也照样拼回去,不做任何归一。
        expectEqual(
            LyricsBodyEdit(lyrics: "[offset:0]\n[00:01.00]a\n[00:02.00]b").reassembled(body: "[00:01.00]a\n\n[00:02.00]b"),
            "[offset:0]\n[00:01.00]a\n\n[00:02.00]b",
            "正文编辑: 正文里新加的空行原样保留,原文不以换行收尾就不补"
        )
        expectEqual(LyricsBodyEdit(lyrics: "").body, "", "正文编辑: 空输入")
        expectEqual(LyricsBodyEdit(lyrics: "").reassembled(body: ""), "", "正文编辑: 空输入拼回仍为空")
        expectEqual(LyricsBodyEdit(lyrics: "[00:20.50]a\n[00:24.25]b").body, "[00:20.50]a\n[00:24.25]b", "正文编辑: 没有可摘的行时正文 = 原文")
        // 跟预览同一套判据 —— 两处必须同源。
        expectEqual(LyricsPreviewText.forPreview(raw, title: "One Last Kiss", artist: "宇多田光"), edit.body, "正文编辑: 与预览框摘的行完全一致")
        // 纯元信息 → 正文为空,全部留底在前缀,拼回空正文 = 原文。
        let metaOnly = LyricsBodyEdit(lyrics: "[ti:]\n[ar:]\n")
        expectEqual(metaOnly.body, "", "正文编辑: 整份只有元信息 → 正文空")
        expectEqual(metaOnly.reassembled(body: ""), "[ti:]\n[ar:]\n", "正文编辑: 整份只有元信息 → 拼回原文")
        // 只看预览时不摘行:正文就是原文,拼回去也是原文。
        let unsplit = LyricsBodyEdit(unsplit: raw)
        expectEqual([unsplit.body, unsplit.reassembled(body: unsplit.body)], [raw, raw], "正文编辑: 预览时不摘行,拼回仍是原文")
        expectEqual(unsplit.hiddenPrefix + unsplit.hiddenSuffix, [], "正文编辑: 预览时没有留底的行")
    }

    // ---- 一行一个时间戳的快路跟正则那条结果一样 ----
    do {
        let plain = ["[00:01.00]a", "[1:02]b", "[100:00.5] c d ", "[00:01.05]é", "[00:01:123]\u{3000}全角空格\u{3000}", "[00:02.00]", "[00:01.00]\u{301}x", "[99:99.999]>尖"]
        expectEqual(plain.map { LRCParser.singleStampLine($0).map { [$0] } ?? [] }, plain.map { LRCParser.scanLine($0) }, "LRC 快路: 时间、正文都跟正则那条一样")
        // 别的写法一律不走快路。
        let others = ["", "没有时间", "[ti:歌名]", "[00:01.00][00:02.00]a", "[00:01.00]a[00:02.00]b", "[00:01.00]<00:01.00>a", "[0000:01.00]a",
                      "[00:1.00]a", "[00:01.]a", "[00:01.0000]a", "前面[00:01.00]a", "[00:01.00", "[００:01.00]a", "[00:01.00]a [[Verse]]"]
        expectEqual(others.filter { LRCParser.singleStampLine($0) != nil }, [], "LRC 快路: 多个时间戳、逐字、标签这些交给正则")
    }

    // ---- 几千行的歌词逐行算时分给几个核 ----
    do {
        for count in [0, 1, ParallelLineMap.minimumCount - 1, ParallelLineMap.minimumCount, 1000, 1024] {
            let items = Array(0..<count)
            expectEqual(ParallelLineMap.map(items) { $0 * 3 }, items.map { $0 * 3 }, "多核逐行: \(count) 行的结果和顺序跟逐个算一样")
        }
        // 长内容前后夹着署名和标签:整份的闸(双语形状 ≥2 行、开头抬头、夹心补漏)照旧按整份算。
        let head = ["[ti:长谈]", "[00:00.00]长谈 - 某人", "[00:01.00]作词：甲", "[00:02.00]箫：水玥儿", "[00:03.00]作曲：乙"]
        func stamp(_ i: Int) -> String { String(format: "[%02d:%02d.00]", i / 60, i % 60) }
        let body = (10..<2010).map { "\(stamp($0))第\($0)句说的话" }
        let tail = ["\(stamp(2020))制作人：丙"]
        let long = (head + body + tail).joined(separator: "\n")
        let edit = LyricsBodyEdit(lyrics: long, title: "长谈", artist: "某人")
        expectEqual(edit.body == body.joined(separator: "\n"), true, "多核逐行: 2000 行的正文一句不多一句不少")
        expectEqual([edit.hiddenPrefix, edit.hiddenSuffix], [head, tail], "多核逐行: 长内容头尾的署名、标签照样摘掉")
        let rows = LyricsPreviewText.rows(lyrics: long, translation: "", title: "长谈", artist: "某人")
        expectEqual(rows.count == body.count && zip(rows, 10...).allSatisfy { $0.timeMs == $1 * 1000 && $0.text == "第\($1)句说的话" }, true,
                    "多核逐行: 2000 行的预览行按时间排好、跟正文一一对应")
    }

    // ---- 主歌词正文指纹(LyricsBodyFingerprint,引擎 lyricsBodyFingerprint) ----
    do {
        let lrc = "[00:01.00]hello\n[00:05.00]world"
        let yrc = "[1000,500](1000,500,0)hello"
        expectEqual(LyricsBodyFingerprint.of(lyrics: lrc, lyricsYRC: yrc), "8bef5a361f6e",
                    "正文指纹: 跟引擎 lyricsBodyFingerprint 同一组输入同一个输出")
        expectEqual(LyricsBodyFingerprint.of(lyrics: "\u{FEFF}" + lrc, lyricsYRC: "\u{FEFF}\u{FEFF}" + yrc), "8bef5a361f6e",
                    "正文指纹: 开头的 BOM 不算内容")
        expectEqual(LyricsBodyFingerprint.of(lyrics: lrc, lyricsYRC: ""), "aaf35c2bbdc7",
                    "正文指纹: 只有整行歌词")
        let entry = try? JSONDecoder().decode(EnrichCacheEntry.self,
                                              from: Data(#"{"lyrics":"[00:01.00]a","lyrics_speakers":"oops"}"#.utf8))
        expectEqual(entry != nil, true, "缓存条目: 老条目带着已不再读的字段照常解码")
    }

    // ---- 按播放器的那份(引擎 player_lyrics,PlayerLyricsVersion) ----
    do {
        let lrc = "[00:01.00]hello\n[00:05.00]world"
        let yrc = "[1000,500](1000,500,0)hello"
        let soda = "com.soda.music"
        let alt = PlayerLyricsVersion(mainFingerprint: "8bef5a361f6e", source: "soda", lyrics: "[00:03.00]hello", shiftMs: 2000)
        expectEqual(PlayerLyricsVersion.chosen([soda: alt], bundleID: soda, lyrics: lrc, lyricsYRC: yrc), alt,
                    "按播放器的那份: 播放器对得上、主歌词指纹对得上 → 用它")
        expectEqual(PlayerLyricsVersion.chosen([soda: alt], bundleID: "com.apple.Music", lyrics: lrc, lyricsYRC: yrc), nil,
                    "按播放器的那份: 别的播放器不用")
        expectEqual(PlayerLyricsVersion.chosen([soda: alt], bundleID: nil, lyrics: lrc, lyricsYRC: yrc), nil,
                    "按播放器的那份: 不知道是哪个播放器不用")
        expectEqual(PlayerLyricsVersion.chosen([soda: alt], bundleID: soda, lyrics: lrc + "\n[00:09.00]x", lyricsYRC: yrc), nil,
                    "按播放器的那份: 主歌词换过(指纹对不上)不用")
        let aligned = PlayerLyricsVersion(mainFingerprint: "8bef5a361f6e", source: "soda", lyrics: "")
        expectEqual(PlayerLyricsVersion.chosen([soda: aligned], bundleID: soda, lyrics: lrc, lyricsYRC: yrc), nil,
                    "按播放器的那份: 只记了「比过、对齐了」的不换")

        let json = #"{"main_fp":"8bef5a361f6e","source":"soda","lyrics":"[00:03.00]hello","yrc":"y","tr":"t","tr_lang":"zh","bg":"b","shift_ms":-1500,"at":1,"origin":"local"}"#
        let decodedAlt = try? JSONDecoder().decode(PlayerLyricsVersion.self, from: Data(json.utf8))
        expectEqual(decodedAlt, PlayerLyricsVersion(mainFingerprint: "8bef5a361f6e", source: "soda", lyrics: "[00:03.00]hello",
                                                    lyricsYRC: "y", lyricsTr: "t", lyricsTrLang: "zh", lyricsBG: "b", shiftMs: -1500,
                                                    origin: "local"),
                    "按播放器的那份: 键名跟引擎 playerLyricsAlt 的 json 标签一致")
        let sparse = try? JSONDecoder().decode(PlayerLyricsVersion.self, from: Data(#"{"main_fp":"a","source":"soda"}"#.utf8))
        expectEqual(sparse?.lyrics, "", "按播放器的那份: 只有标记的一项也解得出来")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let playback = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path,
                                    encoding: .utf8)) ?? ""
        let reload = sourceBody("func reloadCurrentLyrics(", in: playback)
        expectEqual([sourceHas(reload, "PlayerLyricsVersion.chosen("),
                     sourceHas(reload, "let raw = playerVersion?.lyrics ?? found?.lyrics ?? \"\""),
                     sourceHas(reload, "lyrics: raw, lyricsYRC: shownYRC"),
                     sourceHas(playback, "if !trackChanged, syncEngine.hasContent { reloadCurrentLyrics() applyOffsets() }")],
                    [true, true, true, true], "按播放器的那份 接线: 取词挑这份、校正值按显示的正文算 key、同一首换播放器重载")
        expectEqual([sourceHas(playback, "private var offsetPinKey: String { currentPlayerLyricsSource == nil ? currentPinKey : \"\" }"),
                     sourceHas(sourceBody("private func applyOffsets(", in: playback),
                               "syncPinToOffset(forKey: currentOffsetKey, pinKey: offsetPinKey)"),
                     playback.components(separatedBy: "pinKey: currentPinKey").count - 1],
                    [true, true, 0] as [AnyHashable], "按播放器的那份 接线: 显示它时单曲校正值不钉主歌词、不在两份间挪值")
        let sheet = (try? String(contentsOfFile: root.appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchSheet.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual([sourceHas(reload, "PlayerLyricsShown(bundleID: snapshot.bundleIdentifier ?? \"\", source: $0.source, shiftMs: $0.shiftMs)"),
                     sourceHas(sheet, "LocalPlaybackSource.shared.$currentPlayerLyricsShown"),
                     sourceHas(sourceBody("private var currentSection: some View", in: sheet),
                               "if isSongPlaying, let shown = nowPlaying.playerLyrics {")],
                    [true, true, true], "按播放器的那份 接线: 搜索面板正在放这首、屏上换成它时在「当前使用」下面说明")
    }
}
