import LyrimuseCore
import Foundation

// 罗马音 / 分词 / 繁简与异体字。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias CV = LocalPlaybackSource
private typealias H = HanScript
private typealias JK = JapaneseKanjiRepair
private typealias N = ConfigSnapshotName
private typealias V = ChineseVariant

private final class MismatchCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@MainActor
func runRomanizationTests() {
    runExportRomanizationChecks()
    checkRomanizationPunctuation()
    checkUserReading()
    checkMixedLineReading()
    checkMandarinReading()
    // ---- Romanizer: 罗马音客户端兜底(服务端没给 lyrics_roma 时用系统 ICU 音译现算一份) ----

    expectEqual(Romanizer.romanize(""), nil, "Romanizer: 空输入返回 nil")
    expectEqual(Romanizer.romanize("hello"), nil, "Romanizer: 已经是拉丁字母,音译等于原文,不重复展示")
    expectEqual(Romanizer.romanize("你好") != nil, true, "Romanizer: 中文输入应该能现算出一份跟原文不同的音译")
    for latin in ["All you gotta do is", "ROSÉ café naïve", "Đà Nẵng ơi", "Oh！ yeah～", "Ｈｅｌｌｏ", "123 ♪ — …"] {
        expectEqual(Romanizer.needsRomanization(latin), false, "Romanizer.needsRomanization: 拉丁字母 / 标点不需要读音: \(latin)")
    }
    for other in ["아파트", "君の名は", "你好 hello", "Привет", "สวัสดี", "채영이가 random game"] {
        expectEqual(Romanizer.needsRomanization(other), true, "Romanizer.needsRomanization: 非拉丁文字要读音: \(other)")
    }
    // 拉丁字母的行里夹着冒充拉丁字母的西里尔、希腊字母:不标读音、不现算(10 章决策 63)。
    for lookalike in ["Bеrhadapan dengan partai yang sok suci", "Le faccе dei nemici come vedi sono pallide",
                      "Α un quedα n pα lα brα s", "Ѕunt vаgаbоntul реrfес", "Yеah, café nаïve",
                      "So fin е, you'll always be mine", "Pan F а-а-а-а",
                      "Ɔbaa wo hwɛ ne body aa Nutеlla"] {
        expectEqual(Romanizer.isLatinWithLookalikes(lookalike), true, "Romanizer.isLatinWithLookalikes: 夹形近字母的拉丁行: \(lookalike)")
        expectEqual(Romanizer.needsRomanization(lookalike), false, "Romanizer.needsRomanization: 夹形近字母的拉丁行不要读音: \(lookalike)")
        expectEqual(Romanizer.romanize(lookalike), nil, "Romanizer.romanize: 夹形近字母的拉丁行不现算: \(lookalike)")
    }
    for real in ["Я кажу I don't care", "Hey ура", "хо", "Еу", "Love you мама", "Привет world", "Hello Ελλάδα",
                 "hello world", "Hey ура yeah"] {
        expectEqual(Romanizer.isLatinWithLookalikes(real), false, "Romanizer.isLatinWithLookalikes: 真的西里尔 / 希腊词、三个字母以上整词形近、整行没有拉丁字母、没有形近字母都不算: \(real)")
    }
    expectEqual(Romanizer.needsRomanization("Я кажу I don't care"), true, "Romanizer.needsRomanization: 拉丁行里真的西里尔词照标")

    // 不建音译器的那几支(全 ASCII 判假、见到假名 / 谚文音节 / 常用汉字判真)跟整行音译比对是同一个结果。
    for line in ["Hello my friend", "Don't stop (feat. 123)", "", "  ", "ROSÉ café", "Ｈｅｌｌｏ", "Привет мир",
                 "君の名前を呼んだ", "明日はきっと晴れる", "사랑해요", "你好世界", "Oh！ yeah～", "カタカナ only",
                 "Love 愛してる", "Tom & Jerry's", "ゎゐゑ", "ー", "\t♪"] {
        let viaTransform = line.applyingTransform(.toLatin, reverse: false).map { $0 != line } ?? true
        expectEqual(Romanizer.needsRomanization(line), viaTransform, "Romanizer.needsRomanization: 跟整行音译比对一致: \(line)")
    }

    // 实测排查坐实的真实 bug 的回归测试:汉字是中文/日文共用的文字系统,
    // Romanizer.romanize 单靠"输出是否等于输入"分不清这两种语言,必须靠假名(日文独有、
    // 中文完全没有)反过来判定——见 Romanizer.looksJapanese/containsHan 的定义处注释。
    expectEqual(Romanizer.looksJapanese("你好"), false, "Romanizer.looksJapanese: 纯汉字没有假名,不是日文")
    expectEqual(Romanizer.looksJapanese("こんにちは"), true, "Romanizer.looksJapanese: 平假名足以判定是日文")
    expectEqual(Romanizer.looksJapanese("トマト"), true, "Romanizer.looksJapanese: 片假名同样判定是日文")
    expectEqual(Romanizer.containsHan("你好"), true, "Romanizer.containsHan: 汉字判定为真")
    expectEqual(Romanizer.containsHan("こんにちは"), false, "Romanizer.containsHan: 纯假名不含汉字")

    do {
        // 曾经把"中文"默认关掉,理由是纯中文歌曲(整首歌没有任何假名)被客户端
        // 兜底越权转成拼音展示是噪声(真实回归:方大同《叫我怎么说》)。
        // 改成拼音/日语/韩语/粤拼四项默认全开("开了总开关就该都看得到,不用逐项再勾一遍")——
        // 这里验证的是新默认下拼音确实会显示,不是重新引入那次回归;用户想要"没有拼音"的
        // 观感,现在的路径是关掉"拼音"这个子开关,不是指望默认值帮他们隐藏。
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]你好\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 10000)?.romanization != nil, true,
                    "SyncEngine(罗马音兜底): 默认配置(拼音默认开)下纯中文歌曲现算出拼音")
        // 关掉拼音这个子开关时,回到那条回归本来要守住的行为:纯中文歌不现算拼音。
        let engineOff = LyricsSyncEngine()
        engineOff.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                       romanizationScripts: [.japanese, .korean, .cantonese])
        expectEqual(engineOff.activeLine(atMs: 10000)?.romanization, nil,
                    "SyncEngine(罗马音兜底): 关掉拼音子开关后纯中文歌曲不现算拼音")
    }

    do {
        // 日文歌曲(整首歌任意一行出现过假名"のの")里含汉字的其它行("早安")仍应正常
        // 触发兜底——songLooksJapanese 按整首歌判一次,不是逐行判,不会因为这一行本身
        // 没有假名就被误判成中文。
        let engine = LyricsSyncEngine()
        let lrc = "[00:05.00]のの\n[00:10.00]早安\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 10000)?.romanization != nil, true, "SyncEngine(罗马音兜底): 日文歌曲(含假名)的汉字行应该正常现算罗马音")
    }

    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]你好\n[00:20.00]谢谢\n[00:30.00]再见\n[00:40.00]早安\n[00:50.00]晚安\n"
        // 服务端给了罗马音字段,但这一行本身在 700ms 容差内没匹配上——不应该在局部空档现算
        // 兜底,避免同一首歌一部分罗马音来自服务端、一部分是客户端现算,观感不一致。
        let roma = "[00:20.00]xie xie\n[00:30.00]zai jian\n[00:40.00]zao an\n[00:50.00]wan an\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 10000)?.romanization, nil, "SyncEngine(罗马音兜底): 服务端提供了罗马音字段时,不在没匹配上的单行现算兜底")
        expectEqual(engine.activeLine(atMs: 20000)?.romanization, "xie xie", "SyncEngine(罗马音兜底): 匹配上的行照用服务端那份")
    }

    do {
        // 源自带的罗马音给到的行不够多(实测宇多田光《Beautiful World》要标读音的 36 行只给到 21 行,副歌整段没有):
        // 整首不用它,全部现算。英文行不要读音,不算进分母。
        let engine = LyricsSyncEngine()
        let lrc = "[00:05.00]It's only love\n[00:10.00]もしも願い一つだけ叶うなら\n[00:20.00]君の側で眠らせて\n[00:30.00]どんな場所でもいいよ\n[00:40.00]迷わず君だけを見つめている\n"
        let roma = "[00:30.00]Donna basho demoiiyo\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "")
        let shown = engine.allLines(idPrefix: "c").map { $0.line.romanization }
        expectEqual(shown.dropFirst().allSatisfy { ($0 ?? "").isEmpty == false }, true,
                    "SyncEngine(源自带罗马音覆盖不够): 每一行日文都有读音")
        expectEqual(engine.activeLine(atMs: 30000)?.romanization != "Donna basho demoiiyo", true,
                    "SyncEngine(源自带罗马音覆盖不够): 给了的那一行也换成现算的,不混两种写法")
        expectEqual(shown.first ?? nil, nil, "SyncEngine(源自带罗马音覆盖不够): 英文行照旧没有读音")
    }

    do {
        // 覆盖够了时照旧:给了的行用源自带的,缺的那一行不补。
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]もしも願い一つだけ叶うなら\n[00:20.00]君の側で眠らせて\n[00:30.00]どんな場所でもいいよ\n[00:40.00]自分の美しさまだ知らないの\n[00:50.00]夢見てばっか\n"
        let roma = "[00:10.00]Moshimo negai hitotsu dake kanau nara\n[00:30.00]Donna basho demoiiyo\n[00:40.00]Jibun no utsukushi samada shira naino\n[00:50.00]Yumemi tebakka\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 30000)?.romanization, "Donna basho demoiiyo",
                    "SyncEngine(源自带罗马音覆盖够了): 给了的行用源自带的")
        expectEqual(engine.activeLine(atMs: 20000)?.romanization, nil,
                    "SyncEngine(源自带罗马音覆盖够了): 缺的那一行不现算")
    }

    do {
        // 源自带的整首罗马音(Apple Music 给韩英混唱歌的音译)连英文行也配了一行:照抄原文,有的还带上
        // 背景人声的括号。英文行底下不许再出一行几乎一样的英文;谚文行照旧给读音。
        let engine = LyricsSyncEngine()
        let lrc = "[00:06.67]아파트 아파트\n[00:42.11]All you gotta do is just meet me at the\n[00:46.00]I'm tryna kiss your lips for real\n"
        let roma = "[00:06.67]a pa teu  a pa teu\n[00:42.11]All you gotta do is just meet me at the\n[00:46.00]I'm tryna kiss your lips for real (Uh-huh, uh-huh)\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "")
        expectEqual(engine.activeLine(atMs: 7_000)?.romanization, "a pa teu  a pa teu",
                    "SyncEngine(源自带罗马音): 谚文行照旧给读音")
        expectEqual(engine.activeLine(atMs: 43_000)?.romanization, nil,
                    "SyncEngine(源自带罗马音): 英文行的读音只是原文再抄一遍,不显示")
        expectEqual(engine.activeLine(atMs: 47_000)?.romanization, nil,
                    "SyncEngine(源自带罗马音): 读音比原文多一段背景人声括号,同样不显示")
        expectEqual(engine.allLines(idPrefix: "t").compactMap(\.line.romanization), ["a pa teu  a pa teu"],
                    "SyncEngine(源自带罗马音): 歌词窗口的整首列表同一口径")
    }

    // 副歌重复句:两处出现的歌词文字完全相同(常见于"副歌"),activeLineIndex 必须靠时间戳
    // 扫下标区分是第几次出现——如果实现改成"拿 activeLine 的内容去 allLines 里找相同内容
    // 的下标",遇到这种重复句会永远选中第一次出现,这个用例专门堵住这种回归。
    do {
        let engine = LyricsSyncEngine()
        let lrc = "[00:10.00]副歌歌词\n[00:20.00]桥段歌词\n[00:30.00]副歌歌词\n"
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.activeLineIndex(atMs: 15000), 0, "SyncEngine.activeLineIndex: 第一次出现的副歌句命中下标 0")
        expectEqual(engine.activeLineIndex(atMs: 35000), 2, "SyncEngine.activeLineIndex: 第二次出现的副歌句命中下标 2(不是被内容匹配误判回 0)")
        expectEqual(engine.activeLineIndex(atMs: 5000), nil, "SyncEngine.activeLineIndex: 还没到第一句时是 nil")
    }

    do {
        let engine = LyricsSyncEngine()
        let yrc = "[10000,1000](10000,500,0)la (10500,500,0)la \n[20000,1000](20000,500,0)la (20500,500,0)la \n"
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
        let lines = engine.allLines(idPrefix: "test")
        expectEqual(lines.count, 2, "SyncEngine.allLines(YRC): 逐字歌词也能拿到完整行列表")
        expectEqual(lines.map { $0.line.words?.map(\.text) }, [["la ", "la "], ["la ", "la "]], "SyncEngine.allLines(YRC): 每行的逐字词数组保留完整")
        expectEqual(engine.activeLineIndex(atMs: 20500), 1, "SyncEngine.activeLineIndex(YRC): 逐字歌词同样按时间戳扫下标")
    }

    // ---- HanScript:繁简孪生写法 ----
    //
    // Last.fm 统计页「第 N 次听」的前提:scrobble 是本机播放的原样镜像,同一首歌从不同
    // 播放器放、报的歌名一繁一简,Last.fm 就记成两个曲目实体、两本分开的账(《我不是农人》
    // 11 次/《我不是農人》3 次,对拍坐实)。显示端拿孪生写法再查一次求和,
    // 这里锁死孪生写法的推导规则。 它只用于发起查询,绝不用于显示或构造 key。
    do {
        let t = H.siblingPair(artist: "方大同", title: "我不是農人")
        expectEqual(t?.artist ?? "", "方大同", "孪生写法: 繁→简 歌手同形不动")
        expectEqual(t?.title ?? "", "我不是农人", "孪生写法: 繁→简 歌名")
        let s = H.siblingPair(artist: "方大同", title: "我不是农人")
        expectEqual(s?.title ?? "", "我不是農人", "孪生写法: 简→繁(ICU 挑的候选)")
        let a = H.siblingPair(artist: "陳奕迅", title: "富士山下")
        expectEqual(a?.artist ?? "", "陈奕迅", "孪生写法: 歌手名也跟着转")
        expectEqual(a?.title ?? "", "富士山下", "孪生写法: 同形歌名不动")
        expectEqual(H.siblingPair(artist: "Taylor Swift", title: "Style") == nil, true,
                    "孪生写法: 纯拉丁没有孪生")
        expectEqual(H.sibling("方大同|我不是農人") ?? "", "方大同|我不是农人",
                    "孪生写法: 拼好的 key 整串转,分隔符不动")
    }

    // ---- 汇总 ----


    // 现象是的真实 bug:日文行里的汉字被按普通话读成了拼音。
    // Any-Latin 对汉字一律出拼音,不看上下文是不是日语 —— 日文必须走形态分析。
    expectEqual(
        Romanizer.romanize("火曜日の朝は", japanese: true)?.contains("kayou") ?? false, true,
        "Romanizer: 日文汉字要按日语读音(火曜日 → kayou…),不是拼音")
    expectEqual(
        Romanizer.romanize("火曜日の朝は", japanese: true)?.contains("huǒ") ?? true, false,
        "Romanizer: 日文行里绝不能出现普通话拼音")
    expectEqual(
        Romanizer.romanize("君のことが好きだから", japanese: true), "kimi no koto ga suki da kara",
        "Romanizer: 整句日文读音")
    // 促音「っ」被 ICU 单独转写成字面的 "~tsu",必须合并成双写辅音,不能露给用户。
    expectEqual(
        Romanizer.romanize("取った", japanese: true)?.contains("~tsu") ?? true, false,
        "Romanizer: 促音记号不能出现在结果里")
    expectEqual(
        Romanizer.romanize("取った", japanese: true), "totta",
        "Romanizer: 促音合并成双写辅音")
    // 非日文:韩文按读音(见下面 KoreanRomanization 那组),泰文、西里尔字母走 Any-Latin。
    expectEqual(
        Romanizer.romanize("사랑해"), "saranghae", "Romanizer: 韩文按读音转写")
    // 日文歌里夹的纯英文行不该被分词器加一堆空格当成"读音"
    expectEqual(
        Romanizer.romanize("Baby I love you", japanese: true), nil,
        "Romanizer: 日文歌里的英文行没有罗马音可言")

    // ---- 韩语片段:一个谚文音节一段,读音按音节切 ----
    do {
        // 按词连写的读音按音节切开,连读的收音归后一个音节。
        let one = Romanizer.koreanSegments("안녕하세요", romanization: "annyeonghaseyo")
        expectEqual(one?.map(\.latin), ["an", "nyeong", "ha", "se", "yo"], "韩语片段: 连写的读音按音节切开")
        expectEqual(one?.map(\.utf16Start), [0, 1, 2, 3, 4], "韩语片段: 一个音节一段,位置按音节")
        expectEqual(Romanizer.koreanSegments("음악이", romanization: "eumagi")?.map(\.latin), ["eu", "ma", "gi"],
                    "韩语片段: 连读挪过去的收音算后一个音节的")
        expectEqual(Romanizer.koreanSegments("사랑해요,", romanization: "Saranghaeyo,")?.map(\.latin),
                    ["Sa", "rang", "hae", "yo"], "韩语片段: 大小写原样、标点不进读音")
        expectEqual(Romanizer.koreanSegments("사랑해요,", romanization: "Saranghaeyo,")?.last.map { $0.utf16End },
                    "사랑해요,".utf16.count, "韩语片段: 词尾的标点并进最后一个音节")
        // 拼法跟我们的转写不一样(「neoleul」「salanghae」)的词照旧整个一段,对得上的(「naneun」)按音节切。
        let three = Romanizer.koreanSegments("나는 너를 사랑해", romanization: "naneun neoleul salanghae")
        expectEqual(three?.map(\.latin), ["na", "neun", "neoleul", "salanghae"], "韩语片段: 拼法对不上的词整个一段")
        // 词数对不上时放弃,不猜、不错位。
        expectEqual(
            Romanizer.koreanSegments("나는 너를 사랑해", romanization: "naneun salanghae") == nil,
            true, "韩语片段: 词数(2)与原文词数(3)对不上时放弃")
        expectEqual(Romanizer.koreanSegments("", romanization: "") == nil, true, "韩语片段: 空输入放弃")
        // 罗马音按音节加空格(词间两个空格、英文照抄):按音节对上,一个词的读音是它那几个音节连起来。
        let syllabic = Romanizer.koreanSegments("틀을 깨 Can't stop", romanization: "teu reul  kkae  Can't stop")
        expectEqual(syllabic?.map(\.latin), ["teu", "reul", "kkae", "Can't", "stop"],
                    "韩语片段: 罗马音按音节加空格时一个音节一段")
        expectEqual(syllabic?.map(\.utf16Start), [0, 1, 3, 5, 11], "韩语片段: 按音节对上时各段的位置")
        expectEqual(Romanizer.koreanSegments("봐, 지금", romanization: "bwa  ji geum")?.map(\.latin), ["bwa", "ji", "geum"],
                    "韩语片段: 罗马音里省掉的标点不占音节")
        // 按音节给读音:音变跨音节算,算完按音节切。
        let syl = KoreanRomanization.syllableReadings
        expectEqual(syl("같이"), ["ga", "chi"], "韩文音节读音: 腭化")
        expectEqual(syl("좋아"), ["jo", "a"], "韩文音节读音: ㅎ 收音碰上元音不念")
        expectEqual(syl("몰라"), ["mol", "la"], "韩文音节读音: ㄹㄹ 一边一个 l")
        expectEqual(syl("국민"), ["gung", "min"], "韩文音节读音: 鼻音化")
        expectEqual(syl("축하"), ["chu", "ka"], "韩文音节读音: 送气音并进后一个音节")
        expectEqual(syl("있는"), ["in", "neun"], "韩文音节读音: 紧音不写、鼻音化")
        expectEqual(syl("사랑 해") == nil, true, "韩文音节读音: 夹着空格不算一串音节")
        expectEqual(syl("") == nil, true, "韩文音节读音: 空串")
        expectEqual(KoreanRomanization.syllableReadings("안녕하세요")?.joined(), KoreanRomanization.romanize("안녕하세요"),
                    "韩文音节读音: 连起来跟整串转写一样")
        expectEqual(Romanizer.koreanSegments("愛해", romanization: "aehae")?.map(\.latin), ["aehae"],
                    "韩语片段: 词里夹汉字的不切")
        expectEqual(Romanizer.koreanSegments("나는", romanization: "naneun neoleul") == nil, true,
                    "韩语片段: 一个音节配上不像一个音节的罗马音时放弃")
        expectEqual(Romanizer.koreanSegments("이제 Pick", romanization: "i je  Kick") == nil, true,
                    "韩语片段: 英文跟原文不同时放弃")
        expectEqual(Romanizer.readingSpans("你好 baby", romanization: "nei5 hou2 baby")?.count, 3,
                    "罗马音对齐: 粤拼一个汉字一个音节、英文照抄")
        expectEqual(Romanizer.looksLikeOneSyllable("m4", needsVowel: false), true, "罗马音对齐: 粤拼「m」「ng」算一个音节")
        expectEqual(Romanizer.looksLikeOneSyllable("xiǎo", needsVowel: false), true, "罗马音对齐: 带声调符号的拼音算一个音节")
        // 按音节对上之后逐字歌词也能分组。
        let syllabicGroups = LyricsSyncEngine.buildWordGroups(
            words: [SyncedLyricWord(text: "틀을 ", startMs: 0, durationMs: 300),
                    SyncedLyricWord(text: "깨", startMs: 300, durationMs: 300)],
            line: "틀을 깨", japanese: false, koreanRomanization: "teu reul  kkae")
        expectEqual(syllabicGroups?.map(\.romanization), ["teu reul", "kkae"],
                    "韩语: 逐字词是整个词时,组里各音节的读音空格连起来")
        // 韩文整行罗马音逐段对不上(两种空格夹着写、多带一截和声):按英文锚点和读音长度切;英文对不上的不切。
        func offset(_ s: String, _ sub: String) -> Int { s.utf16.distance(from: s.utf16.startIndex, to: s.range(of: sub)!.lowerBound) }
        let mixedText = "간직해왔던 불꽃을 일으켜", mixedRoma = "ganji kae watdeon bul kkocheul  i reukyeo"
        expectEqual(Romanizer.romanizationCuts(text: mixedText, romanization: mixedRoma, script: .korean,
                                               at: [offset(mixedText, "불꽃을")]),
                    [offset(mixedRoma, "bul")], "罗马音对齐: 韩文空格写法混着时按读音长度切")
        let extraText = "Turn this 아파트 Into a club", extraRoma = "Turn this  a pa teu  Into a club (Uh-huh, uh-huh)"
        expectEqual(Romanizer.romanizationCuts(text: extraText, romanization: extraRoma, script: .korean,
                                               at: [offset(extraText, "Into")]),
                    [offset(extraRoma, "Into")], "罗马音对齐: 韩文罗马音多带一截时切在英文锚点上")
        let wrongText = "뇌리에 한방 날려 Punchline"
        expectEqual(Romanizer.romanizationCuts(text: wrongText, romanization: "Bring that beat back", script: .korean,
                                               at: [offset(wrongText, "날려")]) == nil, true,
                    "罗马音对齐: 英文对不上的罗马音(配错了行)不切")
    }

    // 逐词罗马音的分组:分词器的片段边界跟歌词源的逐字切分不一定对齐,分组必须两个方向都兜住。
    do {
        func w(_ t: String, _ s: Int, _ d: Int) -> SyncedLyricWord {
            SyncedLyricWord(text: t, startMs: s, durationMs: d)
        }
        // 酷狗常见的切法:一个汉字/假名一个词。「いつか」在分词器眼里是一个词,必须并成一组。
        let words = [w("い", 0, 100), w("つ", 100, 100), w("か", 200, 100),
                     w("誰", 300, 100), w("か", 400, 100)]
        let groups = LyricsSyncEngine.buildWordGroups(
            words: words, line: "いつか誰か", japanese: true)
        expectEqual(groups != nil, true, "日文行该分得出词组")
        if let groups {
            // 每个词都必须**恰好**出现在一个组里,不能丢也不能重复 —— 丢了那个字就不显示了。
            let flat = groups.flatMap { g in g.words.map { $0.text } }.joined()
            expectEqual(flat, "いつか誰か", "分组必须完整覆盖原行、且不重复")
            expectEqual(groups.contains { $0.words.count > 1 }, true,
                        "「いつか」这种跨多个逐字词的读音必须并成一组")
            expectEqual(groups.contains { ($0.romanization ?? "").isEmpty == false }, true,
                        "至少要有一组标出读音")
            // 组内时间必须递增且覆盖到组尾,下面那行罗马音的填色进度才对
            for g in groups {
                expectEqual(g.endMs >= g.startMs, true, "组的结束时间不能早于开始时间")
            }
        }
        // 中文歌不该被标成拼音 —— japanese=false 时直接不给组(也没传 hanRomanization)。
        expectEqual(
            LyricsSyncEngine.buildWordGroups(
                words: [w("我", 0, 100), w("爱", 100, 100)], line: "我爱", japanese: false) == nil,
            true, "不是日文歌时不该分组(否则汉字会被标成拼音)")

        // ---- 中文/粤语的逐字对齐:按字数与音节数一一对应,不用分词器 ----
        let yueWords = [w("你", 0, 300), w("好", 300, 300)]
        let yueGroups = LyricsSyncEngine.buildWordGroups(
            words: yueWords, line: "你好", japanese: false, hanRomanization: "nei5 hou2")
        expectEqual(yueGroups?.count, 2, "粤语: 字数与音节数相等 → 一字一组")
        expectEqual(yueGroups?.map(\.romanization), ["nei5", "hou2"], "粤语: 每组的读音跟对应的字一一配对,不串位")
        expectEqual(yueGroups?.allSatisfy { $0.words.count == 1 } ?? false, true,
                    "粤语: 中文/粤语没有日语那种多字并一组的歧义,每组恰好一个字")

        // 标点自成一个词时不占音节,其余照字配
        let withPunct = LyricsSyncEngine.buildWordGroups(
            words: [w("你", 0, 300), w("好", 300, 300), w("！", 600, 100)],
            line: "你好！", japanese: false, hanRomanization: "nei5 hou2")
        expectEqual(withPunct?.map(\.romanization), ["nei5", "hou2", nil], "粤语: 标点那个词不标读音")

        // 逐字数据把几个字并成一个词(Apple Music 粤语歌):按每个词的字数切读音,一个词标它那几个音节
        let merged = LyricsSyncEngine.buildWordGroups(
            words: [w("望", 0, 500), w("住 ", 500, 600), w("我怎麼敢去", 1600, 1900),
                    w("唱", 3500, 700), w("情", 4700, 500), w("歌", 5200, 600)],
            line: "望住 我怎麼敢去唱情歌", japanese: false,
            hanRomanization: "mong6 zyu6 ngo5 zam2 mo1 gam2 heoi3 coeng3 cing4 go1")
        expectEqual(merged?.map(\.romanization),
                    ["mong6", "zyu6", "ngo5 zam2 mo1 gam2 heoi3", "coeng3", "cing4", "go1"],
                    "粤语: 多字词标它那几个音节,前后不串位")
        expectEqual(merged?.map { $0.words.count }, [1, 1, 1, 1, 1, 1], "粤语: 不拆逐字词,一个词一组")
        expectEqual(LyricsSyncEngine.hanSyllableCount("OK啦"), 2, "字母串算一个音节、汉字各一个")
        expectEqual(LyricsSyncEngine.hanSyllableCount("don't 你"), 2, "撇号连着字母串算同一个")

        // 两种数法都对不上(词典缺字等)时保守放弃,不猜、不硬凑、不错位
        expectEqual(
            LyricsSyncEngine.buildWordGroups(
                words: [w("你", 0, 300), w("好嗎", 300, 300), w("呀", 600, 300)],
                line: "你好嗎呀", japanese: false, hanRomanization: "nei5 hou2") == nil,
            true, "粤语: 字数(4)、词数(3)都跟音节数(2)对不上时放弃分组,退回整行罗马音")
        // 两种数法都对得上时按字数切:一词一音节会把末尾的音节错配给标点
        let both = LyricsSyncEngine.buildWordGroups(
            words: [w("你", 0, 300), w("好嗎", 300, 300), w("！", 600, 100)],
            line: "你好嗎！", japanese: false, hanRomanization: "nei5 hou2 maa3")
        expectEqual(both?.map(\.romanization), ["nei5", "hou2 maa3", nil], "粤语: 先按字数切,标点不吃音节")

        // 日文优先于中文/粤语:同时给了 japanese=true 且行内确实有假名时,不该被 hanRomanization
        // 抢走(理论上调用方不会真的这么传,这里验证的是函数自身的优先级顺序稳)。
        let jaWords2 = [w("こ", 0, 100), w("ん", 100, 100)]
        let jaWithHan = LyricsSyncEngine.buildWordGroups(
            words: jaWords2, line: "こん", japanese: true, hanRomanization: "wrong wrong")
        expectEqual(jaWithHan?.first?.romanization != "wrong", true,
                    "日文行不该被 hanRomanization 顶替,分词器结果优先")

        // ---- 韩语的逐词对齐:酷狗式逐字切分一个音节一个逐字词 ----
        // 「나는」的读音按音节切开、各标各的;「너를」的拼法(neoleul)切不开,整个词标在两个逐字词合起来的那一组上。
        let koWords = [w("나", 0, 150), w("는", 150, 150), w(" ", 300, 0),
                       w("너", 300, 150), w("를", 450, 150)]
        let koGroups = LyricsSyncEngine.buildWordGroups(
            words: koWords, line: "나는 너를", japanese: false, koreanRomanization: "naneun neoleul")
        expectEqual(koGroups != nil, true, "韩语: 词跨多个逐字词时也该分得出组")
        if let koGroups {
            let flat = koGroups.flatMap { g in g.words.map(\.text) }.joined()
            expectEqual(flat, "나는 너를", "韩语: 分组必须完整覆盖原行、不丢字不重复")
            expectEqual(koGroups.contains { $0.words.count > 1 }, true,
                        "韩语: 切不开的词跨多个逐字词时并成一组")
            expectEqual(koGroups.map { $0.romanization }.compactMap { $0 },
                        ["na", "neun", "neoleul"], "韩语: 各音节、各词标对读音,不串位")
        }
        // 词数对不上时保守放弃。
        expectEqual(
            LyricsSyncEngine.buildWordGroups(
                words: [w("나", 0, 150), w("는", 150, 150)],
                line: "나는", japanese: false, koreanRomanization: "naneun neoleul") == nil,
            true, "韩语: 词数(1)与罗马字词数(2)对不上时放弃分组")

        // 韩英混行:英文单词的"读音"就是它自己,不该重复显示。
        let koEnWords = [w("피어오른", 0, 300), w(" ", 300, 0), w("Flame", 300, 300),
                          w(" ", 600, 0), w("yeah", 600, 300)]
        let koEnGroups = LyricsSyncEngine.buildWordGroups(
            words: koEnWords, line: "피어오른 Flame yeah", japanese: false,
            koreanRomanization: "pieooleun Flame yeah")
        expectEqual(koEnGroups?.first { $0.words.first?.text == "피어오른" }?.romanization,
                    "pieooleun", "韩英混行: 韩文词照常标读音")
        expectEqual(koEnGroups?.first { $0.words.first?.text == "Flame" }?.romanization, nil,
                    "韩英混行: 英文词读音跟原文一样,不该重复标出来")
        expectEqual(koEnGroups?.first { $0.words.first?.text == "yeah" }?.romanization, nil,
                    "韩英混行: 英文词读音跟原文一样,不该重复标出来(小写同样适用)")
    }

    // 助词 は/へ/を 读 wa/e/o,不是字面的 ha/he/wo —— Apple Music 标的是实际念法。
    // 判据是"单独成词",词内部的同一个假名不能被改掉。
    do {
        let cases: [(String, String, String)] = [
            ("今はまだ悲しい", "wa", "は 作助词该读 wa"),
            ("明日の今頃には", "wa", "には 里的 は 同样是助词"),
            ("本を読む", "o", "を 作助词该读 o(不是 wo)"),
            ("海へ行く", "e", "へ 作助词该读 e(不是 he)"),
        ]
        for (text, expect, label) in cases {
            let roma = Romanizer.romanize(text, japanese: true) ?? ""
            expectEqual(roma.split(separator: " ").contains(Substring(expect)), true,
                        "\(label):\(text) → \(roma)")
        }
        // 词**内部**的假名不能被误改 —— 「あなた」不该变成 「あな+wa」之类
        let anata = Romanizer.romanize("あなたはどこ", japanese: true) ?? ""
        expectEqual(anata.contains("anata"), true, "词内部的假名不能被助词规则改掉:\(anata)")
        expectEqual(anata.split(separator: " ").contains("wa"), true,
                    "同一句里的助词 は 仍要改成 wa:\(anata)")
        // 固定语整词切出来,规则套不上,靠单列的表兜住
        let konnichiwa = Romanizer.romanize("こんにちは", japanese: true) ?? ""
        expectEqual(konnichiwa, "konnichiwa", "こんにちは 该读 konnichiwa,实际 \(konnichiwa)")
    }

    // 歌词源自带的假名标注:多音词该念哪个由标注说了算,而不是让分词器在合法读音里挑。
    // 「明日」分词器给 asu、酷狗标注给 あした(Apple 也是 ashita)。
    do {
        // 一句真实歌词 + 它真实的标注(2 表示这条读音覆盖两个汉字:明+日)
        let lrc = "[00:43.12]明日の今頃には\n[kana:2あした1いま1ごろ]"
        let ann = KanaAnnotation.parse(lrc: lrc)
        expectEqual(ann != nil, true, "带 [kana:] 的 LRC 该解析出标注")
        let marks = ann?.marks(forLine: "明日の今頃には") ?? []
        expectEqual(marks.count, 3, "这一句该有 3 处标注(明日/今/頃),实际 \(marks.count)")
        expectEqual(marks.first?.reading ?? "", "あした", "「明日」的标注读音该是 あした")
        expectEqual(marks.first?.utf16Length ?? 0, 2, "「明日」这条标注该覆盖两个字")

        let roma = Romanizer.romanize("明日の今頃には", japanese: true, marks: marks) ?? ""
        expectEqual(roma.contains("ashita"), true, "有标注时该读 ashita,实际 \(roma)")
        expectEqual(roma.contains("asu"), false, "有标注时不该再出现分词器的 asu:\(roma)")
        expectEqual(roma.split(separator: " ").contains("wa"), true,
                    "助词规则仍要生效(は→wa):\(roma)")

        // 没有标注时退回分词器,行为不变
        let plain = Romanizer.romanize("明日の今頃には", japanese: true) ?? ""
        expectEqual(plain.isEmpty, false, "没有标注时仍要给得出读音")

        // 对不齐必须整份弃用 —— 标注条目覆盖 4 个字,这里只给 2 个字的量
        let bad = KanaAnnotation.parse(lrc: "[00:43.12]明日の今頃には\n[kana:2あした]")
        expectEqual(bad == nil, true, "覆盖字数对不上时必须整份弃用,不能半对半错地标歪")

        // 演唱者标签:补进正文的「合：」不在条目里,剥掉再对一次;源里本来带标签的行,显示时标签剥掉了也查得到。
        let injected = KanaAnnotation.parse(lrc: "[00:43.12]合：明日の今頃には\n[kana:2あした1いま1ごろ]")
        expectEqual(injected?.marks(forLine: "明日の今頃には").first?.reading, "あした",
                    "补进来的演唱者标签不让整份假名标注作废")
        let native = KanaAnnotation.parse(lrc: "[00:01.00]男：明日\n[kana:1おとこ2あした]")
        let nativeMarks = native?.marks(forLine: "明日") ?? []
        expectEqual(nativeMarks.count == 1 && nativeMarks.first?.utf16Start == 0 && nativeMarks.first?.reading == "あした", true,
                    "源里带标签的行按剥掉标签之后的文字也查得到标注,偏移挪到标签之后")

        // 标注只盖住词里一部分汉字(「京」那条读音为空):剩下的字不交给 .toLatin 读成拼音,整个词退回分词器。
        let partial = KanaAnnotation.parse(lrc: "[00:01.00]東京へ行く\n[kana:1とう11い]")
        let partialRoma = Romanizer.romanize("東京へ行く", japanese: true,
                                             marks: partial?.marks(forLine: "東京へ行く") ?? []) ?? ""
        expectEqual(partial != nil && !partialRoma.contains("jīng") && !partialRoma.lowercased().contains("jing")
                    && partialRoma.lowercased().hasPrefix("t"), true,
                    "假名标注缺字时整词退回分词器,不出普通话拼音:\(partialRoma)")

        // 同一首歌里推开:没标的行按学到的读音标。键是一段汉字加紧跟的平假名,两个字以上的再按汉字本身认。
        let learned = KanaAnnotation.parse(lrc: "[00:01.00]光る星\n[00:02.00]光を\n[00:03.00]明日へ\n[kana:1ひか1ほし1ひかり2あした]")
        expectEqual(learned?.marks(forLine: "光る夜").first?.reading, "ひか", "推开: 「光る」学到 ひか")
        expectEqual(learned?.marks(forLine: "光を").first?.reading, "ひかり", "推开: 标了的行照旧用自己的标注")
        expectEqual(learned?.marks(forLine: "光が").isEmpty, true, "推开: 单字后面跟的假名没见过就不推,交给分词器")
        expectEqual(learned?.marks(forLine: "明日が来る").first.map { [$0.utf16Start, $0.utf16Length] }, [0, 2],
                    "推开: 两个字以上的按汉字本身也认,整段盖住")
        let conflicted = KanaAnnotation.parse(lrc: "[00:01.00]何を見る\n[00:02.00]何を言う\n[kana:1なに1み1なん1い]")
        expectEqual(conflicted?.marks(forLine: "何を聞く").isEmpty, true, "推开: 同一个键这首歌里标得不一样就不推")
        let long = KanaAnnotation.parse(lrc: "[99:59.00]明日へ\n[100:02.50]星を\n[kana:2あした1ほし]")
        expectEqual(long?.marks(forLine: "星を").first?.reading, "ほし", "假名标注: 过了 99:59 的行照样对得上")
        // 正文自己不带标注时用借来的那份,自己带就用自己的。
        let donorOnly = KanaAnnotation.parse(lrc: "[00:01.00]明日へ", donor: "[kana:2あした]\n[00:00.00]明日へ")
        expectEqual(donorOnly?.marks(forLine: "明日へ").first?.reading, "あした", "借来的标注: 正文不带时用它")
        let own = KanaAnnotation.parse(lrc: "[00:01.00]明日へ\n[kana:2あす]", donor: "[kana:2あした]\n[00:00.00]明日へ")
        expectEqual(own?.marks(forLine: "明日へ").first?.reading, "あす", "借来的标注: 正文自己带就用自己的")

        // 读音样式选了假名:逐词只给汉字标平假名(去掉送假名),整行把汉字换成假名;源自带的罗马音不用。
        expectEqual(Romanizer.furigana("呼ん", reading: "よん"), "よ", "假名档: 送假名剥掉")
        expectEqual(Romanizer.furigana("取り扱い", reading: "とりあつかい"), "とりあつか", "假名档: 词中间夹的假名留着")
        expectEqual(Romanizer.furigana("が", reading: "が"), nil, "假名档: 没有汉字不标")
        expectEqual(Romanizer.furigana("光", reading: "ヒカリ"), "ひかり", "假名档: 片假名读音换成平假名")
        let kanaEngine = LyricsSyncEngine()
        kanaEngine.load(
            lyrics: "[00:01.00]明日が僕らを呼んだって\n[kana:2あした1ぼく1よ]", lyricsTr: "",
            lyricsRoma: "[00:01.00]asu ga bokura wo yon datte",
            lyricsYRC: "[1000,3000](1000,300,0)明日(1300,200,0)が(1500,300,0)僕(1800,200,0)ら(2000,200,0)を(2200,300,0)呼ん(2500,500,0)だって",
            romanizationScripts: [.japanese], japaneseReading: .kana)
        let kanaLine = kanaEngine.activeLine(atMs: 1500)
        expectEqual(kanaLine?.romanization, "あしたがぼくらをよんだって", "假名档: 整行把汉字换成标注的假名,不用源自带的罗马音")
        expectEqual(kanaLine?.wordGroups?.compactMap(\.romanization), ["あした", "ぼく", "よ"],
                    "假名档: 逐词只给汉字标,送假名剥掉")
        let partialKana = Romanizer.kanaReading("B級の夢", segments: [
            .init(utf16Start: 0, utf16Length: 2, latin: "B級"), .init(utf16Start: 2, utf16Length: 1, latin: "no"),
            .init(utf16Start: 3, utf16Length: 1, latin: "yume", kana: "ゆめ")])
        expectEqual(partialKana, "B級のゆめ", "假名档: 拿不到读音的汉字段留原文,别的照样标,不整行作废")
        let previewKana = LyricsPreviewText.rows(
            lyrics: "[00:01.00]明日へ", translation: "", romanizationScripts: [.japanese],
            kanaDonor: "[kana:2あした]\n[00:00.00]明日へ", japaneseReading: .kana).first?.romanization
        expectEqual(previewKana, "あしたへ", "假名档: 歌词管理的预览也用借来的标注和假名设置")
        let romajiEngine = LyricsSyncEngine()
        romajiEngine.load(
            lyrics: "[00:01.00]明日が僕らを呼んだって\n[kana:2あした1ぼく1よ]", lyricsTr: "", lyricsRoma: "",
            lyricsYRC: "[1000,3000](1000,300,0)明日(1300,200,0)が(1500,300,0)僕(1800,200,0)ら(2000,200,0)を(2200,300,0)呼ん(2500,500,0)だって",
            romanizationScripts: [.japanese])
        expectEqual(romajiEngine.activeLine(atMs: 1500)?.romanization?.hasPrefix("ashita ga boku"), true,
                    "罗马字档照旧:\(romajiEngine.activeLine(atMs: 1500)?.romanization ?? "")")
        let cutSegs: [Romanizer.JapaneseSegment] = [
            .init(utf16Start: 0, utf16Length: 1, latin: "kimi", kana: "きみ"), .init(utf16Start: 1, utf16Length: 1, latin: "no"),
            .init(utf16Start: 2, utf16Length: 2, latin: "namae", kana: "なまえ"), .init(utf16Start: 4, utf16Length: 1, latin: "wo"),
            .init(utf16Start: 5, utf16Length: 3, latin: "yonda", kana: "よんだ")]
        let kanaCut = Romanizer.kanaReadingCut("君の名前を呼んだ", segments: cutSegs)
        expectEqual([kanaCut(0), kanaCut(2), kanaCut(5), kanaCut(8), kanaCut(3)], [0, 3, 7, 10, nil],
                    "假名档: 原文切口对到整行假名里的位置,落在换成假名的片段中间对不上")
        let numeralKana = Romanizer.japaneseSegments("20人で").first?.kana
        expectEqual(numeralKana != nil && !(numeralKana ?? "").contains(where: \.isWhitespace), true,
                    "假名档: 「20人」拼起来的读音不夹空格:\(numeralKana ?? "nil")")
        let mixedKana = LyricsSyncEngine()
        mixedKana.load(
            lyrics: "[00:01.00]我爱你 君の名前を呼んだ\n[00:05.00]我们一起走\n[00:09.00]今天的天气很好", lyricsTr: "", lyricsRoma: "",
            lyricsYRC: "", romanizationScripts: [.japanese], japaneseReading: .kana)
        let mixedRow = mixedKana.activeLine(atMs: 1500)?.romanization ?? ""
        expectEqual(mixedRow.hasPrefix("我爱你 ") && mixedRow.hasSuffix("のなまえをよんだ"), true,
                    "假名档: 非日文歌里的日文行也标假名,换回原文的中文片段照抄:\(mixedRow)")

        // 叠字符号 々 也算待标字符 —— 漏算它会从那里开始整体错位
        expectEqual(KanaAnnotation.needsAnnotation("々"), true, "々 必须算作待标字符")
        expectEqual(KanaAnnotation.needsAnnotation("明"), true, "汉字是待标字符")
        expectEqual(KanaAnnotation.needsAnnotation("の"), false, "假名不占标注条目")

        // 标注单元:一串连着的数字(半角、全角)算一个,〆、ヶ 各算一个。署名行「4s4ki」的两串数字各占一个空读音条目,
        // 漏算会让整份标注对不齐作废。
        let units = KanaAnnotation.parse(lrc: "[00:01.00]作词：4s4ki 藤原\n[00:02.00]１０００回 2人で\n[00:03.00]関ヶ原〆切\n"
            + "[kana:1さく1し111ふじ1はら1せん1かい1ふた1り1せき1が1はら1しめ1きり]")
        func spans(_ line: String) -> [String] {
            (units?.marks(forLine: line) ?? []).map { "\($0.utf16Start),\($0.utf16Length),\($0.reading)" }
        }
        expectEqual(spans("作词：4s4ki 藤原"), ["0,1,さく", "1,1,し", "9,1,ふじ", "10,1,はら"],
                    "数字串各占一个空读音条目,后面的汉字照常对上")
        expectEqual(spans("１０００回 2人で"), ["0,4,せん", "4,1,かい", "6,1,ふた", "7,1,り"],
                    "一串数字整串一个单元、带一个读音")
        expectEqual(spans("関ヶ原〆切"), ["0,1,せき", "1,1,が", "2,1,はら", "3,1,しめ", "4,1,きり"], "ヶ、〆 各占一个单元")
        let futari = Romanizer.romanize("2人で", japanese: true,
                                        marks: KanaAnnotation.parse(lrc: "[00:01.00]2人で\n[kana:1ふた1り]")?.marks(forLine: "2人で") ?? []) ?? ""
        expectEqual(futari.hasPrefix("futari"), true, "数字上的标注读音进罗马音:\(futari)")
        expectEqual(KanaAnnotation.parse(lrc: "[00:01.00]4s4ki 藤原\n[kana:1ふじ1はら]") == nil, true,
                    "数字串没有对应条目时总数对不上,整份弃用")
    }

    // 一首歌开头那一堆制作人信息该被过滤掉 —— 用户实报。原有的关键词表只收了
    // 中文角色名和少数几个英文词,拉丁字母标签的整排漏网。
    do {
        let lrc = """
        [00:00.00]First Love - 宇多田光 (宇多田ヒカル)
        [00:03.31]词：宇多田ヒカル
        [00:10.18]Strings Arrange：河野圭
        [00:11.84]Keyboards Programming：河野圭
        [00:17.53]Guitar：秋山浩徳
        [00:21.89]最後のキスは
        [00:26.89]タバコのflavorがした
        [00:32.17]ニガくてせつない香り
        [00:43.12]明日の今頃には
        """
        let engine = LyricsSyncEngine()
        engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                    trackTitle: "First Love (Remastered 2014)", trackArtist: "宇多田ヒカル")
        let shown = engine.allLines(idPrefix: "t").compactMap { $0.line.plainText }
        expectEqual(shown.count, 4, "只该留下 4 行真歌词,实际留下 \(shown.count) 行:\(shown)")
        expectEqual(shown.first ?? "", "最後のキスは", "第一句该是真歌词,实际 \(shown.first ?? "")")
        for bad in ["Guitar", "Strings Arrange", "Keyboards", "词：", "First Love - "] {
            expectEqual(shown.contains { $0.contains(bad) }, false, "«\(bad)» 不该出现在歌词里")
        }

        // 反向:英文歌词里的半角冒号绝不能被当成署名删掉
        expectEqual(LyricsSyncEngine.looksLikeHeaderLine(
            "First Love", trackTitle: "First Love", trackArtist: "宇多田ヒカル"), false,
            "第一句歌词恰好就是歌名时不能删 —— 抬头必须同时含歌手名")
        let plain = """
        [00:01.00]Verse 1: here we go
        [00:02.00]I said: let's go
        [00:03.00]Baby you know
        """
        let e2 = LyricsSyncEngine()
        e2.load(lyrics: plain, lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(e2.allLines(idPrefix: "t").count, 3,
                    "英文歌词里带半角冒号的行一行都不能删")
    }

    // 歌词简繁切换。只改显示、不动原文,而且**绝不能碰日文**。
    do {
        expectEqual(ChineseVariant.traditional.converted("这是一首简单的小情歌"),
                    "這是一首簡單的小情歌", "简→繁")
        expectEqual(ChineseVariant.simplified.converted("這是一首簡單的小情歌"),
                    "这是一首简单的小情歌", "繁→简")
        expectEqual(ChineseVariant.off.converted("这是一首简单的小情歌"),
                    "这是一首简单的小情歌", "关掉时原样返回")

        // 日文汉字里有大量新字体(学/国/条),简繁转换会把它们改错 —— 带假名就一律不碰
        let jp = "明日の今頃には"
        expectEqual(ChineseVariant.traditional.converted(jp), jp, "日文行必须原样返回")
        let jp2 = "新しい歌 うたえるまで"
        expectEqual(ChineseVariant.traditional.converted(jp2), jp2, "含假名的行一律不转换")
        // 纯汉字的日文标题没有假名,兜不住是已知取舍,但至少中文歌要转对
        expectEqual(ChineseVariant.traditional.converted("头发"), "頭髮",
                    "词组级转换要对(不是无脑逐字)")
        expectEqual(ChineseVariant.traditional.converted("只有你"), "只有你",
                    "「只」在这里不该被转成「隻」")
        // 纠正词组表命中处逐字覆盖 ICU 的结果,原文、译文必须等长:不等长会写错位置,落在行尾还会越界
        let variantSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Lyrics/ChineseVariantConversion.swift"), encoding: .utf8)) ?? ""
        let phraseBlock = variantSource.range(of: "private static let phrasePairs: [(String, String)] = [").flatMap { start in
            variantSource[start.upperBound...].range(of: "\n    ]").map { String(variantSource[start.upperBound..<$0.lowerBound]) }
        } ?? ""
        let phrasePairs = (try? NSRegularExpression(pattern: #"\("([^"]+)", "([^"]+)"\)"#))?
            .matches(in: phraseBlock, range: NSRange(phraseBlock.startIndex..., in: phraseBlock))
            .compactMap { m -> (String, String)? in
                guard let a = Range(m.range(at: 1), in: phraseBlock), let b = Range(m.range(at: 2), in: phraseBlock) else { return nil }
                return (String(phraseBlock[a]), String(phraseBlock[b]))
            } ?? []
        expectEqual(phrasePairs.count > 200 && phrasePairs.allSatisfy { $0.0.unicodeScalars.count == $0.1.unicodeScalars.count },
                    true, "繁体纠正词组表: 每一条原文跟繁体等长(读得到整张表)")
        // 拉丁字母不受影响
        expectEqual(ChineseVariant.traditional.converted("First Love"), "First Love",
                    "英文原样返回")

        // 加:`affects` 是「简繁转换对这段文字有没有用」的**单一真源** —— 除了
        // converted() 自己的早退,还有两个显隐判据靠它(设置页的粘性 sawChineseLyrics、悬浮窗
        // 右键菜单的逐曲 currentLyricsSupportsChineseVariant)。这一组钉的正是那条不变量:
        // **affects 为真 ⟺ converted 真的会改动**。破了它就会出现"开关不见了、歌词还在被转"
        // (或者反过来"菜单在、点了没反应"),而这两种都是用户根本无从自查的状态。
        // 厂牌/平台的宣传出品语(无冒号),见 LyricsSyncEngine.matchesPromoCreditLine。
    // 用户在歌曲末尾看到「网易云音乐特别企划“星辰集”出品」被当成一句歌词。
    //
    // 这一组里**真歌词那半边比命中那半边重要**。判据是拿这台机器上 156433 行真实歌词量的:
    // 只要求"以出品/呈现这类角色词结尾"会命中 8 条,其中 6 条是真歌词、全部栽在「呈现」上;
    // 加上"整行含平台/厂牌词"才收敛到 2 条、0 误杀。下面把那 6 条真歌词逐条钉住 —— 谁要是
    // 以后把平台词那道闸去掉(它对出品/出版/发行/企划确实是多余的),这 6 条会立刻失败。
    expectEqual(LyricsSyncEngine.matchesPromoCreditLine("网易云音乐特别企划“星辰集”出品"), true,
                "宣传出品语: 用户报的那一行")
    expectEqual(LyricsSyncEngine.matchesPromoCreditLine("索尼唱片出版"), true,
                "宣传出品语: 厂牌+出版")
    expectEqual(LyricsSyncEngine.matchesPromoCreditLine("网易云音乐特别企划“星辰集”出品。"), true,
                "宣传出品语: 尾部标点要先剥掉")
    for real in ["下一页结局已经慢慢呈现", "少一点 完美的呈现", "机械的唇语不太够呈现",
                 "让你画面一直呈现", "发光的立体呈现", "发光的 立体呈现"] {
        expectEqual(LyricsSyncEngine.matchesPromoCreditLine(real), false,
                    "真歌词不能被吃掉(以「呈现」结尾但没有平台词): \(real)")
    }
    // 有冒号的写法归上面那两条主力规则管,这条不重复判 —— 免得同一行两条规则各说各话。
    expectEqual(LyricsSyncEngine.matchesPromoCreditLine("出品方：众乐纪"), false,
                "带冒号的交给关键词表/结构化规则,这条不认")
    // 光有平台词、不以角色词结尾的真歌词,一条都不能碰。
    expectEqual(LyricsSyncEngine.matchesPromoCreditLine("你最爱听的唱片"), false,
                "含平台词但不以角色词结尾: 真歌词")

    // 平台水印(无冒号、也不以角色词结尾),见 LyricsSyncEngine.matchesPlatformWatermarkLine。
    //
    // 这一组的判据只有"含平台**品牌名** + 无冒号",精度全部来自品牌名那半边:拿这台机器上
    // 1093042 行量过,含行业通名(唱片/娱乐/传媒/文化/Records)且无冒号的行有 165 种、里面
    // 大量真歌词;换成只认品牌名只剩 11 种 66 行、全是水印。下面把两边都钉住。
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("『听歌就在中国酷狗*星曜计划』"), true,
                "平台水印: 语料里出现最多的那一行")
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("本字幕由酷狗AI语音识别技术生成"), true,
                "平台水印: 一句完整的话,不以任何角色词结尾")
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("QQ音乐·银河计划x幻音方舟"), true,
                "平台水印: 另一家平台的写法")
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("酷狗国风品牌『国风新语』"), true,
                "平台水印: 品牌名在行首")
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("「释放你的音乐才华，AI作歌就选Vemus未音APP！」"), true,
                "平台水印: AI 作曲 App 的推广语")
    // 反向:行业通名一个都不许进品牌词表 —— 进了,下面这几条真歌词当场被吞。
    for real in ["你最爱听的唱片", "我只是进了这圈子叫娱乐", "找出几张老唱片",
                 "Put on your records and regret me", "我的爱不是供你娱乐的玩具"] {
        expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine(real), false,
                    "平台水印(反向): 行业通名不是品牌名: \(real)")
    }
    // 有冒号的归"角色 + 冒号"那一整排规则,这条不重复判(分工同 matchesPromoCreditLine)。
    expectEqual(LyricsSyncEngine.matchesPlatformWatermarkLine("发行: 杨佳妮@酷狗文化"), false,
                "平台水印: 带冒号的交给关键词表/结构化规则,这条不认")

    // 反盗版**口号**(不是法务声明,也没有品牌名),见 matchesAntiPiracySloganLine。
    //
    // 判据是「整行被一对全角括号包住 + 含反盗版词」,而括号那半边是精度的**全部**来源:
    // 本机 1101697 行里含「盗版」的真歌词有两行(`盗版是怎么回事` `盗版这怎么回事`),都没有
    // 括号 —— 光按词删就会把它们吃掉。下面正反两边都钉住。
    expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine("〖盗版者必不火歌〗"), true,
                "反盗版口号: 用户报的那一行")
    expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine("【版权所有 翻版必究】"), true,
                "反盗版口号: 换一种括号、换一个反盗版词")
    for real in ["盗版是怎么回事", "盗版这怎么回事"] {
        expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine(real), false,
                    "反盗版口号(反向): 语料里真出现过的、含「盗版」的真歌词: \(real)")
    }
    expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine("「君は綺麗だ」"), false,
                "反盗版口号(反向): 被括号包住但没有反盗版词的真歌词(日文台词)不算")
    expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine("〖盗版者必不火歌"), false,
                "反盗版口号(反向): 括号没闭合不算")
    expectEqual(LyricsSyncEngine.matchesAntiPiracySloganLine("【盗版】可耻【盗版】"), false,
                "反盗版口号(反向): 首尾像括号但内部还有同种括号,不是一整块")

    // 来源说明(AI 字幕水印 / 公司供词 / 采样出处),见 LyricNotices。
    // 三条都锚在整句句式上;「提供」「生成」「contains」单独出现的真歌词不能碰。
    for notice in ["本字幕由AI语音对齐技术生成", "本字幕由TME AI技术生成", "本字幕由酷狗AI语音识别技术生成",
                   "由星演国际有限公司提供",
                   "Contains an interpolation of “Weak” written by Brian Alexander Morgan,",
                   "Contains samples from \"Song\" performed by Someone"] {
        expectEqual(LyricNotices.matchesBody(notice), true, "来源说明: \(notice)")
    }
    for real in ["我会努力提供", "为反对纳粹的派对提供房间", "无声的贡献有天会懂", "由你决定",
                 "由我来提供温暖的怀抱", "新的世界正在生成", "It contains all of my love",
                 "Contains multitudes, like me"] {
        expectEqual(LyricNotices.matchesBody(real), false, "来源说明(反向): \(real)")
    }
    // 授权声明的「正式授权」写法走 LyricNotices.matchesBody;光秃秃一个「授权」照旧不认。
    expectEqual(LyricNotices.matchesBody("（此版本为正式授权翻唱作品）"), true,
                "授权声明: 正式授权")
    expectEqual(LyricNotices.matchesBody("我把心授权给你"), false,
                "授权声明(反向): 没有取得类动词或正版/正式/独家/官方修饰")
    // 走整份入口:来源说明行被删,前后真歌词留着。
    expectEqual(LyricsSyncEngine.creditLineDropDecisions(
                    ["本字幕由AI语音对齐技术生成", "我想今天是完美的日子", "由星演国际有限公司提供", "因为昨日不堪回首"]),
                [true, false, true, false], "来源说明: 整份入口里只删那两行")

    expectEqual(ChineseVariant.affects("这是一首简单的小情歌"), true, "affects: 纯中文")
        expectEqual(ChineseVariant.affects("First Love"), false, "affects: 纯英文没有汉字")
        expectEqual(ChineseVariant.affects(""), false, "affects: 空串")
        expectEqual(ChineseVariant.affects("君の名は"), false, "affects: 含假名判为日文")
        // 韩文歌里的汉字:`Romanizer.songScript` 会把它判成 .korean(谚文排在汉字之前),但
        // converted() 并没有谚文守卫、照样会转 —— 所以 affects 必须为真,菜单才不会"藏起来
        // 但还在转"。这条正是不能拿 songScript 当显隐判据的原因。
        expectEqual(ChineseVariant.affects("사랑 头发 노래"), true,
                    "affects: 韩文含汉字仍会被转换,判据必须为真(不能用 songScript 代替)")
        // 而且是真的会被改 —— 这条坐实"按 songScript 隐藏菜单 = 藏起来了还在转"那个风险
        // 不是理论推演:songScript 把它判成 .korean,converted 却照转不误。
        expectEqual(ChineseVariant.traditional.converted("사랑 头发 노래"), "사랑 頭髮 노래",
                    "韩文里的简体汉字确实会被转成繁体(所以菜单不能按 songScript 藏)")

        // 不变量:**affects 为假 ⟹ converted 一定不动它**。
        // 反方向不成立,别写成双向 —— 「漢字」本来就是繁体,affects 为真但转繁是空操作。
        // (写成双向会被这条用例当场打回,如实记在这里免得以后有人又"修正"回去。)
        for sample in ["这是一首简单的小情歌", "First Love", "君の名は", "사랑 头发 노래",
                       "头发", "漢字", ""] {
            if !ChineseVariant.affects(sample) {
                expectEqual(ChineseVariant.traditional.converted(sample), sample,
                            "affects 为假时 converted 必须原样返回: \(sample)")
                expectEqual(ChineseVariant.simplified.converted(sample), sample,
                            "affects 为假时 converted(简) 也必须原样返回: \(sample)")
            }
        }

        // 加:「简繁转换」这一项的显隐判据。不变量从「菜单显示 ⟺ 转换真的会发生」
        // 收紧成「⟺ 转换真的会发生、**而且看得见**」—— 译文那一支必须乘上"译文正在显示"。
        //
        // 例如米津玄师《Petrichor》,正文纯日文(带假名,affects 判 false,
        // 对的),但 enrich 缓存里带一份中文机翻 lyrics_tr(lyrics_tr_source: machine),
        // 老判据无条件把译文算进来,于是一首日文歌的悬浮窗菜单里出现了「简繁转换」。
        let jpLine = "これは夢かもしれない 深く霧の立ちこめた場所で"
        let cnTr = "这可能是一场梦，在雾气弥漫的地方"
        expectEqual(CV.supportsChineseVariant(lyrics: jpLine, translation: cnTr,
                                              translationVisible: false), false,
                    "显隐: 日文正文+中文译文,译文没在显示 → 不给(用户报的那一条)")
        expectEqual(CV.supportsChineseVariant(lyrics: jpLine, translation: cnTr,
                                              translationVisible: true), true,
                    "显隐: 同一首歌,译文正在显示 → 要给(那时屏幕上确实有会被转的中文)")
        expectEqual(CV.supportsChineseVariant(lyrics: jpLine, translation: "",
                                              translationVisible: true), false,
                    "显隐: 日文歌没有译文,开着显示翻译也不给")
        // 正文那一支跟译文开关**完全无关** —— 中文歌任何时候都要给。
        for visible in [true, false] {
            expectEqual(CV.supportsChineseVariant(lyrics: "这是一首简单的小情歌",
                                                  translation: "", translationVisible: visible),
                        true, "显隐: 中文正文一律要给(译文显示=\(visible))")
        }
        // 韩文歌里的汉字仍然走正文那一支(理由同上面那组:converted 没有谚文守卫、照转不误),
        // 不能因为这次收紧顺手把它也关掉。
        expectEqual(CV.supportsChineseVariant(lyrics: "사랑 头发 노래", translation: "",
                                              translationVisible: false), true,
                    "显隐: 韩文含汉字仍走正文那一支")
        expectEqual(CV.supportsChineseVariant(lyrics: "", translation: "",
                                              translationVisible: true), false,
                    "显隐: 什么都没有时不给")
        // 兜底不变量:判据为真 ⟹ 屏幕上真的有一段会被 converted 改动的文字。
        for (lyrics, tr, visible) in [(jpLine, cnTr, false), (jpLine, cnTr, true),
                                      ("这是一首简单的小情歌", "", false), (jpLine, "", true)] {
            let shown = CV.supportsChineseVariant(lyrics: lyrics, translation: tr,
                                                  translationVisible: visible)
            let visiblyChanges =
                ChineseVariant.traditional.converted(lyrics) != lyrics
                || (visible && ChineseVariant.traditional.converted(tr) != tr)
            expectEqual(shown, visiblyChanges,
                        "显隐 ⟺ 屏幕上真的有东西会变: lyrics=\(lyrics.prefix(8)) visible=\(visible)")
        }
    }

    // 简繁转换的纠正层(ChineseVariantConversion,08 章决策 35):ICU 写错的几类字要修对,
    // 会跨词误配、有歧义的写法一个都不能动。
    do {
        let toTrad = ChineseVariant.traditional.converted
        let toSimp = ChineseVariant.simplified.converted
        expectEqual(toTrad("回到梦里"), "回到夢裡", "繁: 「里面」义的「里」转「裡」")
        expectEqual(toTrad("走过千里路"), "走過千里路", "繁: 数字后的「里」是度量,不转")
        expectEqual(toTrad("离家几公里"), "離家幾公里", "繁: 公里不转")
        expectEqual(toTrad("荣归故里"), "榮歸故里", "繁: 固定词不转")
        expectEqual(toTrad("歇斯底里"), "歇斯底里", "繁: 音译词不转")
        expectEqual(toTrad("去佛罗里达"), "去佛羅里達", "繁: 地名音译不转")
        expectEqual(toTrad("克里斯"), "克里斯", "繁: 「里」后接音译常用字不转")
        expectEqual(toTrad("噼里啪啦"), "噼里啪啦", "繁: 拟声词不转")
        expectEqual(toTrad("保持沉默"), "保持沉默", "繁: 「沉」不写成「沈」")
        expectEqual(toTrad("无法挽回"), "無法挽回", "繁: 「挽」不写成「輓」")
        expectEqual(toTrad("一曲挽歌"), "一曲輓歌", "繁: 丧葬义照写「輓」")
        expectEqual(toTrad("无法想象"), "無法想像", "繁: 词组表")
        expectEqual(toTrad("不断重复"), "不斷重複", "繁: 词组表")
        expectEqual(toTrad("相信奇迹"), "相信奇蹟", "繁: 词组表")
        expectEqual(toTrad("把手松开"), "把手鬆開", "繁: 词组表")
        expectEqual(toTrad("明天刮风"), "明天颳風", "繁: 词组表")
        expectEqual(toTrad("今日斗酒"), "今日斗酒", "繁: 「斗」不写成「鬥」")
        expectEqual(toTrad("我钟意你"), "我鍾意你", "繁: 词组表")
        expectEqual(toTrad("一碗牛肉面"), "一碗牛肉麵", "繁: 词组表")
        expectEqual(toTrad("散发着光"), "散發著光", "繁: 「散发」是发出")
        expectEqual(toTrad("披头散发"), "披頭散髮", "繁: 只有「披头散发」是头发")
        // 跨词误配与有歧义的写法:纠正层一个字都不碰,结果跟 ICU 单独转一样。
        for text in ["我们关系紧密", "一笔划算的买卖", "在塑胶布下", "惊艳后即逝", "悸动荡漾", "晃晃荡荡",
                     "有一天后悔", "三天后见", "跳完舞后", "公转几周", "冷面杀手", "情绪冲垮"] {
            expectEqual(toTrad(text), text.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? text,
                        "繁: 不收的写法原样用 ICU 的结果: \(text)")
        }
        // 逐字歌词:时间标签原样保留,字隔着标签照样连成词来判。
        expectEqual(toTrad("[1000,2000](1000,300,0)回(1300,300,0)到(1600,300,0)梦(1900,300,0)里"),
                    "[1000,2000](1000,300,0)回(1300,300,0)到(1600,300,0)夢(1900,300,0)裡", "繁: 逐字里的「里」")
        expectEqual(toTrad("[1000,2000](1000,300,0)千(1300,300,0)里"),
                    "[1000,2000](1000,300,0)千(1300,300,0)里", "繁: 逐字里隔着标签也认得出前面的数字")
        expectEqual(toTrad("[0,1000](0,300,0)短(300,300,0)头(600,300,0)发"),
                    "[0,1000](0,300,0)短(300,300,0)頭(600,300,0)髮", "繁: 逐字里的词组交给 ICU 前先连成一句")
        expectEqual(toTrad("[00:12.34]回忆里"), "[00:12.34]回憶裡", "繁: 整行歌词的时间戳原样")
        expectEqual(toTrad("[56024,5529](57719,436,0)(梦(58155,437,0)里)"),
                    "[56024,5529](57719,436,0)(夢(58155,437,0)裡)", "繁: 字面括号算正文,时间元组才跳过")

        expectEqual(toSimp("俱樂部"), "俱乐部", "简: 「俱」不改成「具」")
        expectEqual(toSimp("这个俱乐部"), "这个俱乐部", "简: 本来就是简体的「俱」也不能被改")
        expectEqual(toSimp("萬念俱灰"), "万念俱灰", "简: 成语里的「俱」")
        expectEqual(toSimp("給我慰藉"), "给我慰藉", "简: 慰藉不改成「借」")
        expectEqual(toSimp("藉口"), "借口", "简: 别处的「藉」照常转")
        expectEqual(toSimp("瞭望"), "瞭望", "简: 瞭望不改")
        expectEqual(toSimp("瞭解"), "了解", "简: 瞭解照常转")
        expectEqual(toSimp("乾隆"), "乾隆", "简: 乾隆不改")
        expectEqual(toSimp("乾淨"), "干净", "简: 乾淨照常转")
        expectEqual(toSimp("宮商角徵羽"), "宫商角徵羽", "简: 角徵羽不改")
        expectEqual(toSimp("徵兆"), "征兆", "简: 徵兆照常转")
        expectEqual(toSimp("摔了一跤"), "摔了一跤", "简: 「跤」不改成「交」")
        expectEqual(toSimp("囍帖街"), "囍帖街", "简: 「囍」不改成「禧」")
        expectEqual(toSimp("聆聽內裡"), "聆听内里", "简: ICU 留下的「內」换成「内」")
        expectEqual(toSimp("留著你"), "留着你", "简: ICU 本来转对的照旧")
        expectEqual(toSimp("[0,1000](0,300,0)甚(300,300,0)麼"), "[0,1000](0,300,0)什(300,300,0)么",
                    "简: 逐字里的词组交给 ICU 前先连成一句")
    }

    do {
        print("\n== 配置文件名识别(iCloud 换机链路) ==")
        let real = "Lyrimuse-Config-2026-08-10-164500.json"
        expectEqual(N.realName(ofDirectoryEntry: real), real, "普通文件名原样认出")
        // 这一条是整条链路的命门:新电脑上那份配置几乎必然还没下载,只以占位符形态存在
        expectEqual(N.realName(ofDirectoryEntry: ".\(real).icloud"), real,
                    "iCloud 未下载占位符要还原成真名")
        expectEqual(N.realName(ofDirectoryEntry: "Lyrimuse-Config-x.txt"), nil, "扩展名不对不认")
        expectEqual(N.realName(ofDirectoryEntry: "other.json"), nil, "别人的 json 不认")
        expectEqual(N.realName(ofDirectoryEntry: ".hidden.json"), nil,
                    "只以点开头、不是 .icloud 占位符的隐藏文件不认")
        expectEqual(N.realName(ofDirectoryEntry: "Lyrimuse-Config-.json"), nil,
                    "只有前后缀、没有时间戳的不算导出产物")
    }

    do {
        // 上面那组的另一半:名字认出来之后,还要判断"这份现在能不能直接读"。这一档判错的
        // 代价是用户在另一台机器上报的 bug —— 备份还没从 iCloud 下载下来时点
        // 「导入」,提示"等一会儿再试",但下载**从来没被发起过**,等多久都没用。
        print("\n== iCloud 备份能不能直接读(换机链路的另一半) ==")
        expectEqual(ICloudFileReadiness.isReadyToRead(downloadingStatus: .current, realPathExists: true), true,
                    "已经是最新的本地副本 → 直接读")
        expectEqual(ICloudFileReadiness.isReadyToRead(downloadingStatus: .notDownloaded, realPathExists: true), false,
                    "dataless 占位(真名路径在、但还没下载)→ 先下载")
        expectEqual(ICloudFileReadiness.isReadyToRead(downloadingStatus: .downloaded, realPathExists: true), false,
                    "本地有旧副本、云端有更新 → 仍然先等最新那份")
        // 下一条就是修的那一档。`.<真名>.icloud` 形态下真名路径压根不存在,查状态会抛错,
        //   原来无条件当"能读",于是跳过 startDownloadingUbiquitousItem、读一个不存在的路径。
        expectEqual(ICloudFileReadiness.isReadyToRead(downloadingStatus: nil, realPathExists: false), false,
                    "查不到状态且真名路径不存在 = iCloud 占位符,必须先下载")
        expectEqual(ICloudFileReadiness.isReadyToRead(downloadingStatus: nil, realPathExists: true), true,
                    "查不到状态但文件就在那儿 = 普通本地文件(Dropbox/手动拷贝),能直接读")
    }

    // ---- 罗马音按语言开关 ----
    do {
        // 文字判定。顺序是有讲究的，不能重排：
        expectEqual(Romanizer.script(of: "こんにちは"), .japanese, "Script: 假名 → 日文")
        expectEqual(Romanizer.script(of: "안녕하세요"), .korean, "Script: 谚文 → 韩文")
        expectEqual(Romanizer.script(of: "你对我笑一次"), .chinese, "Script: 纯汉字 → 中文")
        expectEqual(Romanizer.script(of: "Hello world"), .other, "Script: 拉丁 → other")
        // 日文歌里大量夹汉字。假名必须先判，否则整首日文歌会被判成中文 —— 那正是
        // 修过的那个 bug 的形状。
        expectEqual(Romanizer.script(of: "受話器を取った君"), .japanese,
                    "Script: 汉字+假名混排 → 日文,不能判成中文")
        // 韩文歌词里夹汉字（人名/成语）少见但存在。
        expectEqual(Romanizer.script(of: "그대 漢字"), .korean, "Script: 谚文+汉字 → 韩文")

        // 默认值:四项全开——总开关一旦打开,不该还要用户逐项勾选才看得到。
        let zhUI = RomanizationScripts.defaultScripts(chineseUI: true)
        let otherUI = RomanizationScripts.defaultScripts(chineseUI: false)
        expectEqual(zhUI.contains(.chinese), false, "默认: 中文界面不标拼音(对认字的人是噪声)")
        expectEqual(zhUI.contains(.japanese) && zhUI.contains(.korean) && zhUI.contains(.cantonese), true,
                    "默认: 中文界面日文、韩文、粤拼照开")
        expectEqual(otherUI.contains(.japanese), true, "默认: 非中文界面日文开")
        expectEqual(otherUI.contains(.korean), true, "默认: 非中文界面韩文开")
        expectEqual(otherUI.contains(.chinese), true, "默认: 非中文界面拼音开")
        expectEqual(otherUI.contains(.cantonese), true, "默认: 非中文界面粤拼开")

        // ---- 引擎级：开关真的能挡住罗马音吗 ----
        func romanization(
            lyrics: String, roma: String, scripts: RomanizationScripts
        ) -> String? {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "",
                        romanizationScripts: scripts)
            return engine.activeLine(atMs: 1000)?.romanization
        }

        let jaLyrics = "[00:01.00]こんにちは"
        expectEqual(romanization(lyrics: jaLyrics, roma: "", scripts: [.japanese]) != nil, true,
                    "开关: 日文开 → 客户端兜底出罗马音")
        expectEqual(romanization(lyrics: jaLyrics, roma: "", scripts: [.korean, .chinese]), nil,
                    "开关: 日文关 → 没有罗马音")

        // 最要紧的一条：服务端给了 lyrics_roma 时，开关同样要管得住。
        // 只拦客户端兜底的话，恰好有服务端罗马音的歌照样会显示，开关就成了看运气的东西。
        let zhLyrics = "[00:01.00]你对我笑一次"
        let zhRoma = "[00:01.00]ni dui wo xiao yi ci"
        expectEqual(romanization(lyrics: zhLyrics, roma: zhRoma, scripts: [.chinese]),
                    "ni dui wo xiao yi ci", "开关: 中文开 → 用服务端给的罗马音")
        expectEqual(romanization(lyrics: zhLyrics, roma: zhRoma, scripts: [.japanese, .korean]), nil,
                    "开关: 中文关 → 连服务端给的罗马音也不显示")

        // 绝大多数中文歌**没有**服务端 lyrics_roma（网易云不给中文歌算），所以"打开中文"
        // 能不能出拼音，全看客户端兜底放不放行。真机验证时就栽在这儿：开关打开了，
        // 但引擎里另有一道硬编码的闸把中文兜底挡死，用户看到的是"开了等于没开"。
        let zhFallback = romanization(lyrics: zhLyrics, roma: "", scripts: [.chinese])
        expectEqual(zhFallback != nil, true, "开关: 中文开 + 服务端没给 → 客户端兜底出拼音")
        expectEqual(romanization(lyrics: zhLyrics, roma: "", scripts: [.japanese]), nil,
                    "开关: 中文关 + 服务端没给 → 依然没有")

        // 拼音默认是开的,所以默认配置下中文歌该有服务端给的罗马音。
        expectEqual(romanization(lyrics: zhLyrics, roma: zhRoma, scripts: .default),
                    "ni dui wo xiao yi ci", "开关: 默认配置下中文歌显示服务端给的罗马音")
        // 关掉拼音这一项时,哪怕服务端给了也不显示——跟中文默认关时的既有行为一致,
        // 只是现在默认值变了,行为本身没变。
        expectEqual(romanization(lyrics: zhLyrics, roma: zhRoma, scripts: [.japanese, .korean, .cantonese]),
                    nil, "开关: 单独关掉拼音 → 中文歌没有罗马音")

        // 韩文。
        let koLyrics = "[00:01.00]안녕하세요"
        expectEqual(romanization(lyrics: koLyrics, roma: "", scripts: [.korean]) != nil, true,
                    "开关: 韩文开 → 有罗马音")
        expectEqual(romanization(lyrics: koLyrics, roma: "", scripts: [.japanese]), nil,
                    "开关: 韩文关 → 没有罗马音")

        // 拉丁 / 希伯来这些文字不受语言开关管辖：源自带的读音照常显示，本地不现算。
        expectEqual(romanization(lyrics: "[00:01.00]Hello", roma: "", scripts: []), nil,
                    "开关: 拉丁原文本来就没有罗马音")
        expectEqual(romanization(lyrics: "[00:01.00]שלום", roma: "[00:01.00]Shalom", scripts: []),
                    "Shalom", "开关: other 文字不受语言开关管辖")
        for line in ["إنت حبيبي", "שלום עולם"] {
            expectEqual(romanization(lyrics: "[00:01.00]\(line)", roma: "", scripts: .default), nil,
                        "开关: 阿拉伯字母 / 希伯来字母本地不现算读音(不写短元音,按标准转不了):\(line)")
            expectEqual(Romanizer.lineReading(line, songLooksJapanese: false, segments: []), nil,
                        "整行读音: 阿拉伯字母 / 希伯来字母不出读音,预生成同口径:\(line)")
        }
        expectEqual(romanization(lyrics: "[00:01.00]إنت حبيبي", roma: "[00:01.00]Enta habibi", scripts: .default),
                    "Enta habibi", "开关: 阿拉伯语开着时照常显示源自带的读音(Apple Music 给阿拉伯语歌的音译)")
        expectEqual(romanization(lyrics: "[00:01.00]إنت حبيبي", roma: "[00:01.00]Enta habibi",
                                 scripts: RomanizationScripts.default.subtracting(.arabic)),
                    nil, "开关: 关掉阿拉伯语,源自带的读音也不显示")
        expectEqual(romanization(lyrics: "[00:01.00]사랑해 Привет", roma: "", scripts: .default) != nil, true,
                    "开关: 谚文行夹着别的文字照常现算")
        expectEqual(romanization(lyrics: "[00:01.00]Hello", roma: "[00:01.00]Hello", scripts: []),
                    nil, "开关: 拉丁原文即使源自带罗马音也不标(只是原文再抄一遍)")

        // ---- 「整首歌 vs 一行」:中文歌引用日文词不该让整首歌都出日文注音 ----
        //
        // 例子:《这样吧》是中文歌,但引用了三次「サヨナラ」。 判据不能是"整首歌出现过
        // 一个假名就算日文"——那会让每行汉字都走日语形态分析,「就从明天开始吧」出成了
        // 「就从 mei ten 开始 吧」(mei ten = 明天的日文音读)。

        // 判据本身:含假名的**行**占比。
        expectEqual(Romanizer.kanaLineRatio("你好\n世界"), 0, "行占比: 纯中文 0%")
        expectEqual(Romanizer.kanaLineRatio("你好\nサヨナラ\n世界\n再见"), 0.25, "行占比: 4 行里 1 行有假名")
        // 空行不计入分母(歌词里空行很多)。
        expectEqual(Romanizer.kanaLineRatio("你好\n\n   \nサヨナラ"), 0.5, "行占比: 空行不进分母")
        // CRLF:Swift 把 \r\n 当成一个字符,按 "\n" 切不开,整份被当成一行 → 有一个假名就是 100%。
        expectEqual(Romanizer.kanaLineRatio("你好\r\nサヨナラ\r\n世界\r\n再见"), 0.25, "行占比: CRLF 也按行算")
        // 假名标注在 CRLF 歌词里照样认得出来(原来 [kana:] 那行找不到,整份标注静默丢掉)。
        let crlfKana = "[kana:1あい]\r\n[00:01.00]愛\r\n[00:02.00]こころ"
        expectEqual(KanaAnnotation.parse(lrc: crlfKana) != nil,
                    KanaAnnotation.parse(lrc: crlfKana.replacingOccurrences(of: "\r\n", with: "\n")) != nil,
                    "假名标注: CRLF 跟 LF 解析结果一致")
        // 预生成罗马音:演唱者标签要先剥掉,不能读成「nán：…」。
        let duet = ["[00:01.00]男：周末守着烤箱", "[00:03.00]女：你在想什么", "[00:05.00]男：没什么",
                    "[00:07.00]女：那就好", "[00:09.00]男：嗯"].joined(separator: "\n")
        let duetRoma = LyricsRomanization.romanizeLRC(duet) ?? ""
        expectEqual(duetRoma.contains("nán") || duetRoma.contains("nǚ") || duetRoma.contains("："),
                    false, "预生成罗马音: 演唱者标签先剥掉再读")
        expectEqual(duetRoma.contains("zhōu mò"), true, "预生成罗马音: 正文照常出读音")
        expectEqual(Romanizer.kanaLineRatio(""), 0, "行占比: 空文本 0,不除零")
        // 分母只算含汉字 / 假名 / 谚文的行:英文多的日文歌照样是日文歌,韩文歌夹一行日文不是。
        expectEqual(Romanizer.kanaLineRatio("Hello\nworld"), 0, "行占比: 只有拉丁字母的行时 0")
        let englishHeavyJa = (Array(repeating: "Under the same sky", count: 30)
            + Array(repeating: "同じ空の下で 君を想う", count: 10)).joined(separator: "\n")
        expectEqual(Romanizer.kanaLineRatio(englishHeavyJa), 1, "行占比: 拉丁字母的行不进分母")
        expectEqual(Romanizer.looksJapaneseSong(englishHeavyJa), true, "整首: 英文多的日文歌仍是日文歌")
        let independentKanji = Romanizer.japaneseSegments(
            "下敷きになった犬小屋", songLooksJapanese: Romanizer.looksJapaneseSong(englishHeavyJa))
            .map(\.latin).joined(separator: " ")
        expectEqual(independentKanji.contains("quǎn") || independentKanji.contains("xiǎo"), false,
                    "整首: 英文多的日文歌里,行尾独立的汉字按日文读")
        let koreanWithJa = (Array(repeating: "똑똑똑 누구세요", count: 30) + ["是谁?", "だれ?"]).joined(separator: "\n")
        expectEqual(Romanizer.looksJapaneseSong(koreanWithJa), false, "整首: 谚文行进分母,韩文歌夹一行日文不算日文歌")
        expectEqual(Romanizer.songScript(of: koreanWithJa), .korean, "整首: 韩文歌夹日文仍是韩文")
        let englishChineseWithJa = (Array(repeating: "Hello world", count: 30)
            + Array(repeating: "你对我笑一次", count: 4) + ["サヨナラ"]).joined(separator: "\n")
        expectEqual(Romanizer.looksJapaneseSong(englishChineseWithJa), false, "整首: 中英混唱夹一行日文仍不算日文歌")

        // 日文歌里中文写的行(源加的翻译、译名、对白)按中文读、归拼音开关管(10 章决策 56)。
        expectEqual(Romanizer.looksChineseWritten("我爷爷再跟邻居大伯聊天"), true, "中文行: 好几个日文字集里没有的字")
        expectEqual(Romanizer.looksChineseWritten("改变自己"), true, "中文行: 一个字但占四分之一")
        expectEqual(Romanizer.looksChineseWritten("那么 感谢大家的支持"), true, "中文行: 两个字,不到四分之一也算")
        expectEqual(Romanizer.looksChineseWritten("努力 未来 美丽星辰"), false, "中文行: 日文行里一个字敲成简体不算")
        expectEqual(Romanizer.looksChineseWritten("未開拓領域"), false, "中文行: 日文的纯汉字行不算")
        expectEqual(Romanizer.looksChineseWritten("优しさに说"), false, "中文行: 有假名的不算")
        expectEqual(Romanizer.script(ofLine: "妈妈听见了说", song: .japanese), .chinese, "中文行: 日文歌里归中文")
        expectEqual(Romanizer.script(ofLine: "未開拓領域", song: .japanese), .japanese, "中文行: 日文的纯汉字行仍归日文")
        // 日文歌里没有假名的行(纯汉字、汉字夹英文)也按日文分词逐词标;中文写的行、中文歌的汉字行不按日文分(10 章决策 80)。
        do {
            let jaYRC = [
                "[1000,1000](1000,250,0)大(1250,250,0)胆(1500,250,0)party(1750,250,0) time",
                "[3000,1000](3000,200,0)未(3200,200,0)開(3400,200,0)拓(3600,200,0)領(3800,200,0)域",
                "[5000,1000](5000,500,0)那么 (5500,500,0)感谢大家的支持",
                "[7000,1000](7000,300,0)君(7300,300,0)の(7600,400,0)声",
                "[9000,1000](9000,500,0)手に(9500,500,0)触れた",
                "[11000,1000](11000,500,0)夢を(11500,500,0)見た",
                "[13000,1000](13000,500,0)願い(13500,500,0)よ",
            ].joined(separator: "\n")
            func jaLine(_ ms: Int, _ scripts: RomanizationScripts = [.japanese]) -> SyncedLyricLine? {
                let engine = LyricsSyncEngine()
                engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: jaYRC, romanizationScripts: scripts)
                return engine.activeLine(atMs: ms)
            }
            let mixed = jaLine(1100)?.wordGroups
            expectEqual(mixed?.map { $0.words.map(\.text).joined() }, ["大胆", "party", " time"],
                        "日文无假名行: 汉字夹英文按分词并组")
            expectEqual(mixed?.map(\.romanization), ["daitan", nil, nil], "日文无假名行: 汉字标日文读音,英文不标")
            expectEqual(jaLine(3100)?.wordGroups?.compactMap(\.romanization).isEmpty, false,
                        "日文无假名行: 纯汉字行逐词标")
            expectEqual(jaLine(3100, [.chinese])?.wordGroups, nil, "日文无假名行: 日文开关关着不标")
            expectEqual(jaLine(5100)?.wordGroups, nil, "日文无假名行: 中文写的行拼音关着不标")
            let zhInJa = jaLine(5100, [.japanese, .chinese])
            expectEqual(zhInJa?.wordGroups != nil && zhInJa?.wordGroups?.compactMap(\.romanization).joined(separator: " ") == zhInJa?.romanization, true,
                        "日文无假名行: 中文写的行拼音开着逐字标拼音,不按日文分")
            expectEqual(jaLine(7100)?.wordGroups?.map(\.romanization), ["kimi", "no", "koe"],
                        "日文无假名行: 有假名的行照旧")
            let jaPreview = LyricsSyncEngine()
            jaPreview.load(lyrics: "[00:01.00]未開拓領域\n[00:02.00]君の声\n[00:03.00]手に触れた", lyricsTr: "",
                           lyricsRoma: "", lyricsYRC: "", romanizationScripts: [.japanese])
            expectEqual(jaPreview.romanizationGroups(lineText: "未開拓領域", timeMs: 1000) != nil, true,
                        "日文无假名行: 预览的纯汉字行也逐词标")
            let zhYRC = [
                "[1000,1000](1000,500,0)你(1500,500,0)好",
                "[3000,1000](3000,500,0)怪不得(3500,500,0)你会点起火来",
            ].joined(separator: "\n")
            func zhLine(_ scripts: RomanizationScripts) -> SyncedLyricLine? {
                let engine = LyricsSyncEngine()
                engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: zhYRC, romanizationScripts: scripts)
                return engine.activeLine(atMs: 1100)
            }
            expectEqual(zhLine([.japanese])?.wordGroups, nil, "日文无假名行: 中文歌的汉字行拼音关着不标")
            let zhOn = zhLine([.japanese, .chinese])
            expectEqual(zhOn?.wordGroups != nil && zhOn?.wordGroups?.compactMap(\.romanization).joined(separator: " ") == zhOn?.romanization, true,
                        "日文无假名行: 中文歌的汉字行拼音开着逐字标拼音,不按日文分")
            let kanjiWords = "未開拓領域".map { SyncedLyricWord(text: String($0), startMs: 0, durationMs: 1) }
            expectEqual(LyricsSyncEngine.buildWordGroups(words: kanjiWords, line: "未開拓領域", japanese: true,
                                                         japaneseLine: true) != nil, true,
                        "日文无假名行: 调用方判成日文行时按分词分组")
            expectEqual(LyricsSyncEngine.buildWordGroups(words: kanjiWords, line: "未開拓領域", japanese: true), nil,
                        "日文无假名行: 不给判定时只认假名")
            let skipRoma = LyricsSyncEngine()
            skipRoma.load(lyrics: "", lyricsTr: "",
                          lyricsRoma: "[00:01.00]daitan party time\n[00:05.00]nà me gǎn xiè dà jiā de zhī chí\n[00:07.00]kimi no koe\n[00:09.00]te ni fureta\n[00:11.00]yume wo mita\n[00:13.00]negai yo",
                          lyricsYRC: jaYRC, romanizationScripts: [.japanese])
            let skipped = skipRoma.activeLine(atMs: 3100)
            expectEqual(skipped?.romanization == nil && skipped?.wordGroups == nil, true,
                        "日文无假名行: 源读音轨没给这一行时整行、逐词都不标:\(String(describing: skipped?.romanization)) \(String(describing: skipped?.wordGroups?.map(\.romanization)))")
            expectEqual(skipRoma.activeLine(atMs: 7100)?.wordGroups != nil, true, "日文无假名行: 源读音轨在时有假名的行照旧逐词标")
        }
        // 分词器把空白隔开的几段纯汉字整句猜成中文时,按段重分读日文(10 章决策 80)。
        expectEqual(Romanizer.japaneseSegments("大丈夫 大丈夫").map(\.latin), ["daijoubu", "daijoubu"],
                    "猜成中文: 空格隔开的纯汉字按段重分")
        expectEqual(Romanizer.japaneseSegments("未開拓領域 未開拓領域").map(\.latin).joined(separator: " "),
                    "mi kaitaku ryouiki mi kaitaku ryouiki", "猜成中文: 整段一起重分,读音带上下文")
        expectEqual(Romanizer.japaneseSegments("九匹 十匹").map(\.latin).contains { Romanizer.looksPinyin($0) }, false,
                    "猜成中文: 数词加量词也读日文")
        expectEqual(Romanizer.looksPinyin("dàzhàngfū"), true, "猜成中文: 声调符号认成拼音")
        expectEqual(Romanizer.looksPinyin("dēto sukāto"), false, "猜成中文: 赫本式长音符号不算拼音")
        // 只由符号组成的片段不读成词:「-」不读 kara(10 章决策 81)。
        for line in ["大空港 - 離婚伝説", "大空港-離婚伝説"] {
            let reading = Romanizer.lineReading(line, songLooksJapanese: true, segments: Romanizer.japaneseSegments(line)) ?? ""
            expectEqual(reading.contains("kara") || !reading.contains("-"), false, "符号片段: 「-」原样留着: \(line) → \(reading)")
            let fallback = Romanizer.romanize(line, japanese: true) ?? ""
            expectEqual(fallback.contains("kara"), false, "符号片段: 兜底路径同样不读: \(line) → \(fallback)")
        }
        expectEqual(Romanizer.lineReading("君の手、離さない。", songLooksJapanese: true,
                                          segments: Romanizer.japaneseSegments("君の手、離さない。")),
                    "kimi no te, hanasa nai.", "符号片段: 标点照旧换写")
        // 数词加量词按促音、浊化连读,源自带的假名标注不改(10 章决策 81)。
        for (text, reading) in [
            ("九匹", "kyuuhiki"), ("十匹", "juppiki"), ("三十三匹", "sanjuusanbiki"), ("三匹", "sanbiki"), ("一匹", "ippiki"),
            ("一本", "ippon"), ("三本", "sanbon"), ("六本", "roppon"), ("十本", "juppon"), ("二十本", "nijuppon"),
            ("一杯", "ippai"), ("三杯", "sanbai"), ("八杯", "happai"),
            ("一分", "ippun"), ("三分", "sanpun"), ("十分後", "juppun go"),
            ("一回", "ikkai"), ("六回", "rokkai"), ("十回", "jukkai"), ("百回", "hyakkai"), ("何回", "nankai"),
            ("一個", "ikko"), ("十個", "jukko"), ("何個", "nanko"),
            ("3匹", "sanbiki"), ("10本", "juppon"), ("千歩", "senpo"),
        ] {
            expectEqual(Romanizer.japaneseSegments(text).map(\.latin).joined(separator: " "), reading, "量词连读: \(text)")
        }
        expectEqual(Romanizer.japaneseSegments("十匹").first?.kana, "じゅっぴき", "量词连读: 假名读音跟着连读")
        for (text, kept) in [("十分な", "juubun"), ("千本桜", "senbon"), ("一本道", "ichi")] {
            expectEqual(Romanizer.japaneseSegments(text).first?.latin, kept, "量词连读: 本来是一个词的不拆: \(text)")
        }
        expectEqual(Romanizer.japaneseSegments("百分").map(\.latin).joined(), "hyakubun", "量词连读: 量词那段不是量词读法不动")
        expectEqual(Romanizer.japaneseSegments("1.5本").map(\.latin).contains { $0.contains("gohon") }, false,
                    "量词连读: 小数不连读")
        expectEqual(Romanizer.japaneseSegments("３．５杯").map(\.latin).contains { $0.contains("gohai") }, false,
                    "量词连读: 全角小数点后面的数不连读")
        if let annotation = KanaAnnotation.parse(lrc: "[00:01.00]猫が三匹\n[kana:1ねこ1さん1ひき]") {
            let marked = Romanizer.japaneseSegments("猫が三匹", marks: annotation.marks(forLine: "猫が三匹"))
            expectEqual(marked.map(\.latin).joined(separator: " "), "neko ga san hiki", "量词连读: 源标注过的片段不改")
        } else {
            expectEqual(false, true, "量词连读: 标注没解析出来")
        }
        // 汉字数字里的「〇」不读拼音:逐位写的数按数值读、接量词连读,单独的跟「零」同读 rei(10 章决策 81)。
        func zeroReading(_ text: String) -> String {
            Romanizer.japaneseSegments(text).map(\.latin).filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: " ")
        }
        for (text, reading) in [
            ("二〇匹", "nijuppiki"), ("一〇回", "jukkai"), ("三〇本", "sanjuppon"), ("一〇〇個", "hyakko"),
            ("二〇匹 三〇匹", "nijuppiki sanjuppiki"), ("猫が二〇匹いる", "neko ga nijuppiki iru"),
        ] {
            expectEqual(zeroReading(text), reading, "汉字数字〇: 数词加量词连读: \(text)")
        }
        for (text, reading) in [
            ("二〇二四年", "nisen'nijuuyon nen"), ("一〇〇円", "hyaku en"), ("二〇〇一年", "nisen'ichi nen"),
            ("一九二〇年", "senkyuuhyakunijuu nen"), ("二〇万円", "nijuu man en"),
        ] {
            expectEqual(zeroReading(text), reading, "汉字数字〇: 逐位写的数按数值读: \(text)")
        }
        expectEqual(Romanizer.japaneseSegments("二〇〇一年").first?.kana, "にせんいち", "汉字数字〇: 假名读音按数值、n 后接元音不连读")
        expectEqual(Romanizer.lineReading("西暦二〇二四年の夏", songLooksJapanese: true,
                                          segments: Romanizer.japaneseSegments("西暦二〇二四年の夏")),
                    "seireki nisen'nijuuyon nen no natsu", "汉字数字〇: 整行读音")
        for (text, reading) in [("〇", "rei"), ("〇から", "rei kara"), ("〇点", "rei ten"), ("〇三", "rei san"), ("〇〇", "rei rei")] {
            expectEqual(zeroReading(text), reading, "汉字数字〇: 单独的〇跟零同读: \(text)")
        }
        expectEqual(zeroReading("百二〇").contains { Romanizer.looksPinyin(String($0)) } || zeroReading("百二〇").contains("nijuu"),
                    false, "汉字数字〇: 跟十百千混写的不按逐位读: \(zeroReading("百二〇"))")
        expectEqual(Romanizer.romanize("〇から", japanese: true), "rei kara", "汉字数字〇: 兜底路径同样不读拼音")
        do {
            let zhLRC = ["我用琴鍵穿梭 一九二〇錯過的不朽", "一〇一 变不见 才惊喜", "你说的话我都记得", "这是我们的歌"]
                .enumerated().map { String(format: "[00:%02d.00]", $0.offset + 1) + $0.element }.joined(separator: "\n")
            let jaLRC = ["西暦二〇二四年の夏", "君の声が聞こえる", "夢を見ていた", "風に乗って"]
                .enumerated().map { String(format: "[00:%02d.00]", $0.offset + 1) + $0.element }.joined(separator: "\n")
            func reading(_ lrc: String, atMs: Int) -> String {
                let engine = LyricsSyncEngine()
                engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "", romanizationScripts: [.japanese, .chinese])
                return engine.activeLine(atMs: atMs)?.romanization ?? ""
            }
            let zh = [reading(zhLRC, atMs: 1100), reading(zhLRC, atMs: 2100)]
            let ja = reading(jaLRC, atMs: 1100)
            expectEqual(zh.map { $0.contains("líng") } + [Romanizer.looksPinyin(ja), ja.contains("nisen")], [true, true, false, true],
                        "汉字数字〇: 中文歌照旧读 líng,日文歌按日文读: \(zh) / \(ja)")
            let mixed = Romanizer.japaneseSegments("二〇二四年 さよなら", songLooksJapanese: false).map(\.latin).joined(separator: " ")
            expectEqual(mixed.contains("líng") && !mixed.contains("nisen"), true, "汉字数字〇: 非日文歌里独立的汉字段照旧拼音: \(mixed)")
        }
        // 整首判日文:装饰用的单个片假名不算;日中对照的双语歌,纯汉字行按中文读(10 章决策 81)。
        do {
            let decorated = ["Οο` KissGoodbye灬メ", "Οο` 不要害怕灬メ", "Οο` 唯一灬メ", "Οο` 一次Kiss Good灬メ",
                             "Οο` 沉默不离的感觉灬メ", "这些都是我们的歌OH", "可是我还想在写一首我们的歌送给你"].joined(separator: "\n")
            expectEqual(Romanizer.looksJapaneseSong(decorated), false, "整首判日文: 每行一个装饰片假名的中文歌不算")
            expectEqual(Romanizer.looksJapaneseSong("明日へ\n僕らの歌を"), true, "整首判日文: 只有一两行的短歌词照旧按假名判")
            expectEqual(Romanizer.script(ofLine: "不要害怕", song: Romanizer.songScript(of: decorated)), .chinese,
                        "整首判日文: 装饰片假名歌里的纯汉字行归中文")
            let bilingual = [
                "みんな笑（わら）っていた", "大家都笑了",
                "父（ちち）はそう妹（いもうと）に言（い）った", "爸爸这样对妹妹说“奶奶乘着风，去了很远的地方旅行”",
                "私（わたし）はそう思（おも）っていた", "我这样觉得",
                "妹（いもうと）はそう言った", "妈妈听见了说“真是的，在胡说什么”",
                "隣（となり）のおばさんは", "那时候的风，带着思念的味道",
            ].joined(separator: "\n")
            expectEqual(Romanizer.looksJapaneseSong(bilingual), true, "整首判日文: 日中对照的教学歌仍是日文歌")
            expectEqual(Romanizer.hanLinesLookChinese(bilingual), true, "整首判日文: 对照歌的纯汉字行是中文翻译")
            expectEqual(Romanizer.script(ofLine: "大家都笑了", song: Romanizer.songScript(of: bilingual)), .chinese,
                        "整首判日文: 对照歌里认不出中文写法的纯汉字行也归中文")
            let lrc = bilingual.split(separator: "\n").enumerated()
                .map { String(format: "[00:%02d.00]", $0.offset + 1) + $0.element }.joined(separator: "\n")
            func line(_ text: String, _ scripts: RomanizationScripts) -> SyncedLyricLine? {
                let engine = LyricsSyncEngine()
                engine.load(lyrics: lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: "", romanizationScripts: scripts)
                guard let index = bilingual.split(separator: "\n").firstIndex(where: { $0 == text }) else { return nil }
                return engine.activeLine(atMs: (index + 1) * 1000 + 100)
            }
            expectEqual(line("大家都笑了", [.japanese])?.romanization, nil, "整首判日文: 对照歌的中文行拼音关着不标")
            let pinyin = line("大家都笑了", [.japanese, .chinese])?.romanization ?? ""
            expectEqual(Romanizer.looksPinyin(pinyin), true, "整首判日文: 对照歌的中文行按拼音标: \(pinyin)")
            expectEqual(line("みんな笑（わら）っていた", [.japanese])?.romanization?.hasPrefix("min'na") ?? false, true,
                        "整首判日文: 对照歌的日文行照旧")
            expectEqual(LyricsRomanization.romanizeLRC(lrc)?.contains("taika") ?? true, false, "整首判日文: 预生成同样不按日文读")
            let kanjiHeavy = ["心像放映", "東京都渋谷区恵比寿", "未開拓領域", "君の声", "夢を見た", "風に乗って"].joined(separator: "\n")
            expectEqual(Romanizer.looksJapaneseSong(kanjiHeavy), true, "整首判日文: 汉字多、假名少的日文歌仍是日文歌")
            expectEqual(Romanizer.hanLinesLookChinese(kanjiHeavy), false, "整首判日文: 日文歌的纯汉字行不算中文翻译")
            expectEqual(Romanizer.script(ofLine: "心像放映", song: Romanizer.songScript(of: kanjiHeavy)), .japanese,
                        "整首判日文: 日文歌的纯汉字行仍归日文")
            let fewChinese = ["心像放映", "我们说过的话", "你还记得吗", "君の声", "夢を見た", "風に乗って"].joined(separator: "\n")
            expectEqual(["我们说过的话", "你还记得吗"].map(Romanizer.looksChineseWritten), [true, true], "整首判日文: 样本里两行是中文写法")
            expectEqual(Romanizer.script(ofLine: "心像放映", song: Romanizer.songScript(of: fewChinese)), .japanese,
                        "整首判日文: 中文写法的纯汉字行不到 3 行,其余纯汉字行仍归日文")
        }
        // 非日文歌里一整句日文的行不做混排兜底(10 章决策 57)。
        expectEqual(Romanizer.looksJapaneseSentence("手に触れた さよなら"), true, "整句日文: 假名多、汉字都是日文字")
        expectEqual(Romanizer.looksJapaneseSentence("三更半夜 さびし的我"), false, "整句日文: 汉字比假名多不算")
        expectEqual(Romanizer.looksJapaneseSentence("只听见おじさん骑着单车卖着馒头"), false, "整句日文: 有日文里没有的字不算")
        expectEqual(Romanizer.looksJapaneseSentence("未開拓領域"), false, "整句日文: 没有假名不算")
        expectEqual(Romanizer.looksJapaneseSentence("我的あなた"), false, "整句日文: 中文词拼在日文名词前面不算")
        expectEqual(Romanizer.looksJapaneseSentence("今日もいっぱい可愛い女の子を見た"), true, "整句日文: 汉字后面跟着送假名、助词")
        let sentenceInZh = Romanizer.japaneseSegments("手に触れた さよなら", songLooksJapanese: false)
            .map(\.latin).joined(separator: " ")
        expectEqual(sentenceInZh.hasPrefix("te ni"), true, "整句日文: 中文歌里行首的汉字照日文读:\(sentenceInZh)")
        let mixedInZh = Romanizer.japaneseSegments("三更半夜 さびし的我", songLooksJapanese: false)
            .map(\.latin).joined(separator: " ")
        expectEqual(mixedInZh.hasPrefix("sān gēng"), true, "整句日文: 混排行照旧兜底成拼音:\(mixedInZh)")
        let zhSong = ["[00:01.00]我们的城市吹着热带的风", "[00:02.00]怪不得你会点起火来", "[00:03.00]手に触れた さよなら",
                      "[00:04.00]希望一直沉睡"].joined(separator: "\n")
        let pinyinOff = LyricsSyncEngine()
        pinyinOff.load(lyrics: zhSong, lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                       romanizationScripts: RomanizationScripts.default.subtracting(.chinese))
        expectEqual(pinyinOff.activeLine(atMs: 3100)?.romanization?.hasPrefix("te ni"), true,
                    "整句日文: 拼音开关关着,整句日文的汉字也照标日文读音")
        expectEqual(Romanizer.looksJapaneseSentence("永遠不変愛情の歌を"), false, "整句日文: 汉字比假名多不算")
        expectEqual(Romanizer.looksJapaneseSentence("说して聞いてた"), false, "整句日文: 有日文字集里没有的字不算")
        expectEqual(Romanizer.looksJapaneseSentence("日本ドラマ中国アニメ"), false, "整句日文: 汉字后面跟片假名不算送假名")
        let zhSongRoma = ["[00:01.00]wo men de cheng shi", "[00:02.00]guai bu de", "[00:03.00]te ni fureta sayonara",
                          "[00:04.00]xi wang"].joined(separator: "\n")
        let pinyinOffSource = LyricsSyncEngine()
        pinyinOffSource.load(lyrics: zhSong, lyricsTr: "", lyricsRoma: zhSongRoma, lyricsYRC: "",
                             romanizationScripts: RomanizationScripts.default.subtracting(.chinese))
        expectEqual(pinyinOffSource.activeLine(atMs: 3100)?.romanization, "te ni fureta sayonara",
                    "整句日文: 拼音开关关着,整句日文照用源给的读音")
        let zhInJa = Romanizer.lineReading("妈妈听见了说", songLooksJapanese: true,
                                           segments: Romanizer.japaneseSegments("妈妈听见了说")) ?? ""
        expectEqual(zhInJa, "mā ma tīng jiàn le shuō", "中文行: 日文歌里按拼音读,不进日文分词器")
        let jaWithZh = ["[00:01.00]妹は「ねえ、かあちゃん」", "[00:02.00]妹妹说“呐，妈妈”", "[00:03.00]父はそう言った",
                        "[00:04.00]みんな笑っていた"].joined(separator: "\n")
        let zhOff = LyricsSyncEngine()
        zhOff.load(lyrics: jaWithZh, lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                   romanizationScripts: RomanizationScripts.default.subtracting(.chinese))
        expectEqual(zhOff.activeLine(atMs: 2100)?.romanization, nil, "中文行: 拼音开关关着就不标")
        expectEqual(zhOff.activeLine(atMs: 3100)?.romanization?.isEmpty, false, "中文行: 同一首的日文行照常标")

        // 阿拉伯数字连着汉字的词按汉字数字读:分词器对「2人」给拼音、对「２人」逐字硬读。
        expectEqual(Romanizer.japaneseSegments("2人だけの世界").first?.latin, "futari", "数字+汉字: 2人 读 futari")
        expectEqual(Romanizer.japaneseSegments("２人は一つに").first?.latin, "futari", "数字+汉字: 全角 ２人 也读 futari")
        let oneAlone = Romanizer.lineReading(
            "私は1人泣く", songLooksJapanese: true, segments: Romanizer.japaneseSegments("私は1人泣く")) ?? ""
        expectEqual(oneAlone.contains("hitori") && !oneAlone.contains("rén"), true, "数字+汉字: 整行读音里 1人 读 hitori")
        // 日文歌里夹汉字的韩文行:谚文按读音转写,不进日语分词器逐字母硬转。
        let koreanWithHan = Romanizer.lineReading(
            "사랑해 愛", songLooksJapanese: true, segments: Romanizer.japaneseSegments("사랑해 愛")) ?? ""
        expectEqual(koreanWithHan.contains("saranghae") && !koreanWithHan.contains("salanghae"), true,
                    "日文歌里的韩文行(带汉字)走韩文读音:\(koreanWithHan)")
        let threeCount = Romanizer.lineReading(
            "3つ数えて Honey", songLooksJapanese: true, segments: Romanizer.japaneseSegments("3つ数えて Honey")) ?? ""
        expectEqual(threeCount.contains("mittsu"), true, "数字+つ: 3つ 读 mittsu")
        expectEqual(Romanizer.japaneseSegments("10人の夢").first?.latin, "juu nin", "数字+人: 多位数按汉字数字读")
        expectEqual(Romanizer.japaneseSegments("3本の矢").map(\.latin).joined(separator: " ").contains("mimoto"), false,
                    "数字+汉字: 人 / つ 以外的量词照用分词器的读音(三本 会被读成人名)")

        // 分词器借来用、用完收回:多个线程同时切,切到数字时遍历途中再借一个,结果都跟单线程一样。
        expectEqual(Romanizer.japaneseSegments("2人だけの世界").map(\.latin), ["futari", "dake", "no", "sekai"],
                    "分词器复用: 切到数字时另借一个分词器读数字,这一行后面的词照常切完")
        let poolLines = ["2人だけの世界", "君が好きだってこと以外は", "3つ数えて Honey", "東京特許許可局ありがとう"]
        let serialSegments = poolLines.map { Romanizer.japaneseSegments($0).map(\.latin) }
        let serialBreaks = poolLines.map { line in
            LyricsSegmenter.WordBreaks(text: line, script: .japanese).map { wb in (0...line.utf16.count).map { wb.penalty(at: $0) } }
        }
        let mismatches = MismatchCount()
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for round in 0..<25 {
                let k = (worker + round) % poolLines.count
                let segments = Romanizer.japaneseSegments(poolLines[k]).map(\.latin)
                let breaks = LyricsSegmenter.WordBreaks(text: poolLines[k], script: .japanese)
                    .map { wb in (0...poolLines[k].utf16.count).map { wb.penalty(at: $0) } }
                if segments != serialSegments[k] || breaks != serialBreaks[k] { mismatches.add() }
            }
        }
        expectEqual(mismatches.value, 0, "分词器复用: 多线程同时切、遍历途中嵌套借用,结果跟单线程一样")

        // 真实形状:《这样吧》75 行里 3 行含假名(4.0%)→ 不是日文歌。
        let zhWithJa = (Array(repeating: "就从明天开始吧", count: 72) + Array(repeating: "サヨナラ", count: 3))
            .joined(separator: "\n")
        expectEqual(Romanizer.looksJapanese(zhWithJa), true, "旧判据: 出现过假名 → 会误判成日文")
        expectEqual(Romanizer.looksJapaneseSong(zhWithJa), false, "新判据: 4% 的行有假名 → 不是日文歌")
        expectEqual(Romanizer.songScript(of: zhWithJa), .chinese, "整首: 引用日文词的中文歌仍是中文")
        // 真·中日混唱(陶喆《My Anata》18/44 = 40.9%)同样不算日文歌 —— 它的日文行靠**按行**
        // 判定拿到罗马字,不需要把整首歌算成日文(那会连中文行一起注音)。
        let mixed = (Array(repeating: "我的あなた", count: 18) + Array(repeating: "你对我笑一次", count: 26))
            .joined(separator: "\n")
        expectEqual(Romanizer.looksJapaneseSong(mixed), false, "整首: 41% 的行有假名仍不算日文歌")
        // 真日文歌:几乎每行都含假名。
        let jaSong = Array(repeating: "こんにちは世界", count: 30).joined(separator: "\n")
        expectEqual(Romanizer.looksJapaneseSong(jaSong), true, "整首: 日文歌行行有假名 → 是日文歌")
        expectEqual(Romanizer.songScript(of: jaSong), .japanese, "整首: 日文歌 → japanese")

        // ---- 行内中日无缝拼接 ----
        //
        // 上面那条只验了"整首歌不算日文歌",没验**这一行本身**读音对不对——而这正是漏洞
        // 所在:"我的あなた"这一行本身含假名,looksJapanese(line) 会确证它是日文行,
        // 于是不管 songLooksJapanese 是不是 false,整行(含"我的"两个纯汉字)都会被扔进
        // 日语分词器,举例(《my-anata-...roma.lrc》缓存):
        // "三更半夜 さびし的我" 被读成 "sankou han'ya sabishi teki ware"——"三更半夜"
        // "的我"这两段纯中文被读出了音读/训读,而不是拼音。
        do {
            // 端到端:同一首歌里,纯汉字段(至少一侧挨空白/行首行尾)该出拼音,
            // 假名段仍出日语读音——两段拼在同一行里各管各的。
            func reading(_ line: String) -> String? {
                Romanizer.lineReading(
                    line, songLooksJapanese: false,
                    segments: Romanizer.japaneseSegments(line, songLooksJapanese: false))
            }
            let r1 = reading("三更半夜 さびし的我") ?? ""
            expectEqual(r1.contains("sabishi"), true, "行内拼接: 假名段仍出日语读音,实际 \(r1)")
            expectEqual(r1.contains("sankou"), false, "行内拼接: 「三更半夜」不该再读成音读 sankou,实际 \(r1)")
            expectEqual(r1.contains("teki"), false, "行内拼接: 「的」不该再读成音读 teki,实际 \(r1)")
            expectEqual(r1.lowercased().contains("gēng") || r1.lowercased().contains("geng"), true,
                        "行内拼接: 「更」该出拼音 geng,实际 \(r1)")

            // 中间没有任何空格(更严苛的形状):日文假名段前后的纯汉字段
            // 也要能分别拆成拼音,不能因为"整行没有空格"就放弃。
            let r2 = reading("只听见おじさん骑着单车卖着馒头") ?? ""
            expectEqual(r2.contains("ojisan") || r2.contains("oji"), true,
                        "行内拼接(无空格): 「おじさん」仍出日语读音,实际 \(r2)")
            expectEqual(r2.contains("dān") || r2.contains("dan"), true,
                        "行内拼接(无空格): 「单车」该出拼音,实际 \(r2)")

            // 反例守卫:两侧都没有硬边界(不挨空白/标点/行首行尾)的纯汉字段——本例是
            // 时间表达"時半"紧贴在数字"4"与假名"です"之间——不该被这次修法误伤,
            // 必须继续保留日语读音 ji/han,不能被拆成拼音 shí/bàn。
            let r3 = reading("4時半です") ?? ""
            expectEqual(r3.contains("ji"), true, "行内拼接反例: 两侧都不挨硬边界的「時」仍应是日语读音 ji,实际 \(r3)")
            expectEqual(r3.contains("han") && !r3.contains("hàn"), true,
                        "行内拼接反例: 「半」仍应是日语读音 han,实际 \(r3)")
            expectEqual(r3.contains("shí") || r3.contains("bàn"), false,
                        "行内拼接反例: 不该被误判成拼音 shí/bàn,实际 \(r3)")

            // songLooksJapanese 默认值(true)= 不做这层覆盖,保持这个函数原有行为 ——
            // 直接调用 japaneseSegments(不传 songLooksJapanese)的旧调用点(selftest 里
            // SyncEngineTests 那条等价断言、以及 romanize(japanese:true) 走的 japaneseReading)
            // 不受影响。
            let untouched = Romanizer.japaneseSegments("三更半夜 さびし的我")
            let untouchedLatins = untouched.map(\.latin).joined(separator: " ")
            expectEqual(untouchedLatins.contains("sankou"), true,
                        "行内拼接: 不传 songLooksJapanese(默认 true)时保持原行为不变,实际 \(untouchedLatins)")
        }

        // ---- 拼音开关关着时,混排行里的中文片段换回原文(HanRunReading.original) ----
        //
        // 上面那段把中文片段渲染成了拼音,而这一行的语言标签是日文(见到假名就确证)、
        // 整行由**日文**开关放行 —— 于是关掉拼音的人照样在这些行上看到一行拼音。
        // `.original` 是展示层对这件事的表达:同一批片段(同一份区间判据)换回原文,
        // 只留日文片段的罗马字。
        do {
            // 片段之间 joinLatin 会插空格("三更半夜"被分词器切成两个片段 → "三更 半夜"),
            // 所以"原样穿透"这件事比的是**汉字本身**,不是整串相等。
            func hanOnly(_ s: String) -> String {
                String(s.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }
                    .map(Character.init))
            }
            func masked(_ line: String) -> String? {
                Romanizer.lineReading(
                    line, songLooksJapanese: false,
                    segments: Romanizer.japaneseSegments(
                        line, songLooksJapanese: false, hanRuns: .original))
            }
            let m1 = masked("三更半夜 さびし的我") ?? ""
            expectEqual(m1.contains("sabishi"), true, "换回原文: 假名段仍出日语读音,实际 \(m1)")
            expectEqual(hanOnly(m1), hanOnly("三更半夜 さびし的我"),
                        "换回原文: 中文段一个汉字不少地穿透,实际 \(m1)")
            // 分词痕迹不该漏成空格:原文里连写的中文段,换回原文之后仍然连写
            // (mergingVerbatimRuns)。少了这条,整行会写成"三更 半夜 sabishi 的 我"。
            expectEqual(m1.contains("三更半夜") && m1.contains("的我"), true,
                        "换回原文: 原文里连写的中文段不被分词空格拆开,实际 \(m1)")
            expectEqual(m1.contains("gēng") || m1.contains("gèng") || m1.contains("geng"), false,
                        "换回原文: 中文段不该再出拼音,实际 \(m1)")
            expectEqual(m1.contains("sankou") || m1.contains("teki"), false,
                        "换回原文: 中文段也不该退回日语音读,实际 \(m1)")

            // 下面这两行:整行读音里一个带声调拼音都不该剩 —— 这条是这个开关
            // 到底有没有生效的判据,单看"某个词没了"会被别的变化蒙混过去。
            let toneMarks = CharacterSet(charactersIn: "āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ")
            func hasToneMark(_ s: String) -> Bool {
                s.unicodeScalars.contains(where: { toneMarks.contains($0) })
            }
            let m2 = masked("苦等着あなた两年三个月 没有消息") ?? ""
            expectEqual(m2.contains("anata"), true, "换回原文: 「あなた」仍出罗马字,实际 \(m2)")
            expectEqual(hanOnly(m2), hanOnly("苦等着两年三个月 没有消息"),
                        "换回原文: 中文段一个汉字不少地穿透,实际 \(m2)")
            expectEqual(m2.contains("苦等着") && m2.contains("两年三个月") && m2.contains("没有消息"),
                        true, "换回原文: 中文段保持原文的连写,实际 \(m2)")
            expectEqual(hasToneMark(m2), false, "换回原文: 整行不该剩任何带声调拼音,实际 \(m2)")
            let m3 = masked("请不要说你已不爱我 亲爱的あなた") ?? ""
            expectEqual(hasToneMark(m3), false, "换回原文: 整行不该剩任何带声调拼音,实际 \(m3)")
            // 对照:同一行在 .latin(默认)下正是满屏拼音 —— 断言"改法真的改到了东西"。
            let plain = Romanizer.lineReading(
                "苦等着あなた两年三个月 没有消息", songLooksJapanese: false,
                segments: Romanizer.japaneseSegments(
                    "苦等着あなた两年三个月 没有消息", songLooksJapanese: false)) ?? ""
            expectEqual(hasToneMark(plain), true, "对照: .latin 下中文段仍是拼音,实际 \(plain)")

            // 反例守卫:两侧都不挨硬边界的汉字(日语词根)不在这批片段里,照常出日语读音。
            let m4 = masked("4時半です") ?? ""
            expectEqual(m4.contains("ji") && m4.contains("han"), true,
                        "换回原文: 日语词根不受影响,实际 \(m4)")
        }

        // 按行判定:有假名/谚文的行按自己算,**纯汉字**行才退回整首歌。
        expectEqual(Romanizer.script(ofLine: "サヨナラ", song: .chinese), .japanese,
                    "按行: 中文歌里的假名行仍是日文")
        expectEqual(Romanizer.script(ofLine: "就从明天开始吧", song: .chinese), .chinese,
                    "按行: 中文歌里的纯汉字行是中文")
        expectEqual(Romanizer.script(ofLine: "明日", song: .japanese), .japanese,
                    "按行: 日文歌里的纯汉字行退回整首歌的判断(汉字读音中日歧义)")
        expectEqual(Romanizer.script(ofLine: "안녕", song: .japanese), .korean, "按行: 谚文行是韩文")
        expectEqual(Romanizer.script(ofLine: "Hello", song: .japanese), .other, "按行: 拉丁行不受管辖")
        // 粤语汉字跟普通话汉字长得一模一样,只能靠 song 这个外部信号分派,不能靠文字本身
        // (加,拼音/粤拼拆成两个开关之后才需要区分)。
        expectEqual(Romanizer.script(ofLine: "你好", song: .cantonese), .cantonese,
                    "按行: 粤语歌里的纯汉字行是粤语,不是中文")
        expectEqual(Romanizer.script(ofLine: "サヨナラ", song: .cantonese), .japanese,
                    "按行: 粤语歌里的假名行仍是日文(假名比 song 信号更确证)")

        // ---- 引擎级端到端:同一首歌里两种行各按各的开关 ----
        func romanizationAt(
            _ ms: Int, lyrics: String, scripts: RomanizationScripts, isCantonese: Bool = false
        ) -> String? {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                        romanizationScripts: scripts, songIsCantonese: isCantonese)
            return engine.activeLine(atMs: ms)?.romanization
        }
        // 《这样吧》的形状:大量中文行 + 三行「サヨナラ」。
        var songLines: [String] = []
        for i in 0..<24 {
            songLines.append(String(format: "[%02d:%02d.00]就从明天开始吧", i / 60, i % 60))
        }
        songLines.append("[00:30.00]サヨナラ")
        let zhSongWithJa = songLines.joined(separator: "\n")
        // 中文行:关掉拼音 → 一个字都不该注音(改动前它会出「就从 mei ten 开始 吧」)。这里
        // 刻意用显式 scripts 而不是 .default(默认全开,不能再靠默认值测"关"的
        // 行为),验证的是"按行判"本身,不是默认值。
        expectEqual(romanizationAt(1_000, lyrics: zhSongWithJa, scripts: [.japanese, .korean]), nil,
                    "端到端: 关掉拼音后中文歌的中文行不注音(哪怕歌里引用了日文词)")
        // 同一首歌的日文行:日文开 → 照样出罗马字。这是「按行判」相对「按整首歌判」的全部价值。
        let jaLineRoma = romanizationAt(30_000, lyrics: zhSongWithJa, scripts: [.japanese, .korean])
        expectEqual(jaLineRoma != nil, true, "端到端: 同一首歌里引用的日文行仍出罗马字")
        expectEqual(jaLineRoma?.contains("sayonara") ?? false, true,
                    "端到端: 那一行的罗马字是 sayonara(实际 \(jaLineRoma ?? "nil"))")
        // 把拼音也打开时,中文行出的必须是**拼音**、不是日文音读。
        let zhLineRoma = romanizationAt(1_000, lyrics: zhSongWithJa,
                                        scripts: [.japanese, .korean, .chinese])
        expectEqual(zhLineRoma?.contains("mei") ?? true, false,
                    "端到端: 中文行开了注音也是拼音,不是日文音读 mei ten(实际 \(zhLineRoma ?? "nil"))")
        expectEqual(zhLineRoma?.contains("m\u{00ED}ng") ?? false, true,
                    "端到端: 中文行的注音是带声调的拼音 m\u{00ED}ng(实际 \(zhLineRoma ?? "nil"))")

        // ---- 粤拼:粤语汉字跟普通话汉字长得一样,拼音/粤拼两个开关必须各管各的 ----
        let yueLyrics = "[00:01.00]你好"
        let yueRoma = "[00:01.00]nei5 hou2"
        // 先确认:不告诉引擎这是粤语歌(isCantonese 默认 false)时,粤拼开关管不到它——
        // 复用最前面定义的 romanization(不带 isCantonese 入参,固定 false)。
        expectEqual(romanization(lyrics: yueLyrics, roma: yueRoma, scripts: [.cantonese]), nil,
                    "开关: 不告诉引擎这是粤语歌(isCantonese 默认 false)时,粤拼开关管不到它")
        func yueRomanization(scripts: RomanizationScripts, isCantonese: Bool) -> String? {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: yueLyrics, lyricsTr: "", lyricsRoma: yueRoma, lyricsYRC: "",
                        romanizationScripts: scripts, songIsCantonese: isCantonese)
            return engine.activeLine(atMs: 1_000)?.romanization
        }
        expectEqual(yueRomanization(scripts: [.cantonese], isCantonese: true), "nei5 hou2",
                    "开关: 粤语歌 + 粤拼开 → 显示粤拼")
        // 同一首粤语歌,只开拼音、不开粤拼 → 不该显示(两个开关必须独立,不能"是中文字就通用")。
        expectEqual(yueRomanization(scripts: [.chinese], isCantonese: true), nil,
                    "开关: 粤语歌只开拼音不开粤拼 → 不显示")
        // 反过来:同样的汉字,不是粤语歌(isCantonese=false)时按拼音开关走,粤拼开关管不着它——
        // 哪怕 lyrics_roma 里存的其实是粤拼文本,只要引擎没被告知这是粤语歌,就按拼音开关判。
        expectEqual(yueRomanization(scripts: [.cantonese], isCantonese: false), nil,
                    "开关: 普通话歌(isCantonese=false)不受粤拼开关管辖")
        expectEqual(yueRomanization(scripts: [.chinese], isCantonese: false), "nei5 hou2",
                    "开关: 普通话歌走拼音开关")

        // ---- 台语歌:汉字行只显示源自带的读音(开关是「闽南语」),不现算(拼音按普通话读,对台语是错的读音);日文行照常 ----
        do {
            var lines: [String] = []
            for i in 0..<24 {
                lines.append(String(format: "[%02d:%02d.00]你袂记得阮", i / 60, i % 60))
            }
            lines.append("[00:30.00]サヨナラ")
            let hokLyrics = lines.joined(separator: "\n")
            func hokRomanization(_ ms: Int, roma: String, isHokkien: Bool,
                                 scripts: RomanizationScripts = [.chinese, .japanese]) -> String? {
                let engine = LyricsSyncEngine()
                engine.load(lyrics: hokLyrics, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "",
                            romanizationScripts: scripts, songIsHokkien: isHokkien)
                return engine.activeLine(atMs: ms)?.romanization
            }
            let tailo = "[00:01.00]lí bē kì tit gún"
            expectEqual(hokRomanization(1_000, roma: "", isHokkien: true), nil,
                        "台语歌: 开着拼音,汉字行也不现算")
            expectEqual(hokRomanization(1_000, roma: "", isHokkien: true, scripts: [.hokkien, .chinese, .japanese]), nil,
                        "台语歌: 开着「闽南语」也不现算")
            expectEqual(hokRomanization(1_000, roma: tailo, isHokkien: true, scripts: [.hokkien]), "lí bē kì tit gún",
                        "台语歌: 开着「闽南语」显示源自带的读音")
            expectEqual(hokRomanization(1_000, roma: tailo, isHokkien: true), nil,
                        "台语歌: 关着「闽南语」时源自带的读音也不显示(拼音开关管不着)")
            expectEqual(hokRomanization(1_000, roma: "", isHokkien: false) != nil, true,
                        "对照: 不是台语歌时汉字行照常出拼音")
            let jaRoma = hokRomanization(30_000, roma: "", isHokkien: true)
            expectEqual(jaRoma?.contains("sayonara") ?? false, true,
                        "台语歌: 歌里的日文行照常出罗马字(实际 \(jaRoma ?? "nil"))")
            // 预览(歌词管理、搜索候选)跟播放走同一条:按语种传 songIsHokkien,开关是「闽南语」。
            let preview = LyricsPreviewText.rows(lyrics: hokLyrics, translation: "", romanization: tailo,
                                                 romanizationScripts: [.hokkien], songLanguage: .hokkien)
            expectEqual(preview.first { $0.timeMs == 1_000 }?.romanization, "lí bē kì tit gún", "预览: 台语歌显示源自带的读音")
            let previewNoSource = LyricsPreviewText.rows(lyrics: hokLyrics, translation: "",
                                                         romanizationScripts: .default, songLanguage: .hokkien)
            expectEqual(previewNoSource.prefix(24).allSatisfy { $0.romanization == nil }, true,
                        "预览: 台语歌没有源读音时汉字行不现算")
            expectEqual(LyricsPreviewText.mayHaveRomanization("你袂记得阮", scripts: [.chinese], songLanguage: .hokkien), false,
                        "预览: 台语歌只开拼音时汉字行不算可标读音")
            expectEqual(LyricsPreviewText.mayHaveRomanization("你袂记得阮", scripts: [.hokkien], songLanguage: .hokkien), true,
                        "预览: 台语歌开着「闽南语」时汉字行算可标读音")
            expectEqual(LyricsPreviewText.mayHaveRomanization("你好", scripts: [.cantonese], songLanguage: .cantonese), true,
                        "预览: 粤语歌只开粤拼时汉字行算可标读音")
            expectEqual(LyricsPreviewText.mayHaveRomanization("你好", scripts: [.chinese], songLanguage: .cantonese), false,
                        "预览: 粤语歌只开拼音时汉字行不算可标读音")
            expectEqual(PreviewSongLanguage(engineCode: "nan"), .hokkien, "语种: nan → 台语")
            expectEqual(PreviewSongLanguage(engineCode: "yue"), .cantonese, "语种: yue → 粤语")
            expectEqual(PreviewSongLanguage(engineCode: "cmn"), .other, "语种: 其余 → other")
            expectEqual(RomanizationScripts.default.contains(.hokkien), true, "默认开着「闽南语」")
            expectEqual(RomanizationScripts.addingNewLanguages(storedRaw: RomanizationScripts.japanese.rawValue,
                                                               knownRaw: RomanizationScripts.world.union(RomanizationScripts.legacyKnown).rawValue)
                .contains(.hokkien), true, "老用户升级后「闽南语」默认开")
        }

        // ---- 逐字歌词的粤拼对齐:字要跟对应的音节配成一组,不是整行摆在下面 ----
        do {
            let yueYRC = "[0,1000](0,500,0)你 (500,500,0)好 \n"
            let yueRomaLRC = "[00:00.00]nei5 hou2\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: yueRomaLRC, lyricsYRC: yueYRC,
                        romanizationScripts: [.cantonese], songIsCantonese: true)
            let line = engine.activeLine(atMs: 200)
            expectEqual(line?.wordGroups?.count, 2, "端到端: 粤语逐字歌词能对齐出两组(一字一音节)")
            expectEqual(line?.wordGroups?.map(\.romanization), ["nei5", "hou2"],
                        "端到端: 每个字底下的粤拼是自己对应的那个音节,不是整行拼接")
            // 关掉粤拼开关时退回没有 wordGroups——视图据此退回整行罗马音,不是逐字对齐。
            let engineOff = LyricsSyncEngine()
            engineOff.load(lyrics: "", lyricsTr: "", lyricsRoma: yueRomaLRC, lyricsYRC: yueYRC,
                           romanizationScripts: [.chinese], songIsCantonese: true)
            expectEqual(engineOff.activeLine(atMs: 200)?.wordGroups, nil,
                        "端到端: 关掉粤拼开关后逐字歌词不再对齐出词组")
        }

        // ---- 粤语歌里的一句日文:粤拼轨里没有这一行,照常现算日文读音 ----
        do {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "[00:01.00]我愛你\n[00:02.00]我哋今日好開心\n[00:03.00]我愛你\n[00:04.00]我哋今日好開心\n[00:05.00]ありがとう\n",
                        lyricsTr: "",
                        lyricsRoma: "[00:01.00]ngo5 oi3 nei5\n[00:02.00]ngo5 dei6 gam1 jat6 hou2 hoi1 sam1\n[00:03.00]ngo5 oi3 nei5\n[00:04.00]ngo5 dei6 gam1 jat6 hou2 hoi1 sam1\n",
                        lyricsYRC: "",
                        romanizationScripts: [.cantonese, .japanese], songIsCantonese: true)
            expectEqual(engine.activeLine(atMs: 1200)?.romanization, "ngo5 oi3 nei5", "粤语歌: 汉字行照用粤拼轨")
            expectEqual(engine.activeLine(atMs: 5200)?.romanization?.contains("arigat") ?? false, true,
                        "粤语歌里的日文行: 粤拼轨没有这一行时现算日文读音")
        }

        // ---- 前奏里首句的逐词分组(TickResolution.nextWordGroups) ----
        // 悬浮歌词在「•••」下方预先画首句,罗马音要逐词对齐,而且跟开唱之后的分组逐组一致 ——
        // 不一致的话开唱那一刻列宽会变、读音会挪位。
        do {
            let yrc = "[5000,1000](5000,500,0)你 (5500,500,0)好 \n"
            let roma = "[00:05.00]nei5 hou2\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: roma, lyricsYRC: yrc,
                        romanizationScripts: [.cantonese], songIsCantonese: true)
            let intro = engine.tickQuery(atMs: 1000)
            expectEqual(intro.line == nil, true, "前奏首句分组: 1s 处还没有当前行")
            expectEqual(intro.nextWordGroups?.map(\.romanization), ["nei5", "hou2"],
                        "前奏首句分组: 首句每个字底下是自己的粤拼")
            let sung = engine.activeLine(atMs: 5200)?.wordGroups
            expectEqual(intro.nextWordGroups?.map { $0.words.map(\.text).joined() },
                        sung?.map { $0.words.map(\.text).joined() },
                        "前奏首句分组: 跟开唱后的分组逐组同字")
            expectEqual(intro.nextWordGroups?.map(\.romanization), sung?.map(\.romanization),
                        "前奏首句分组: 跟开唱后的分组逐组同读音")
        }

        // ---- 逐字数据把句中空格切成独立的零时长词时,仍要逐字对齐 ----
        //
        // 例子:《喜欢你 (G.E.M.重生版)》的酷狗逐字,"随处荡 多冰冷 Wooh" 这一行里两个
        // 空格各自是一个**零时长的词**(共 9 个词),而粤拼行只有 7 个音节(空格在那边只是
        // 音节分隔符)。 判据不能直接比 words.count(9 != 7 会让整行退回整行罗马音,
        // 粤拼堆成一行、没落在字底下);这首歌 36 行正文里 12 行是这个形状,
        // 全库 199 首粤拼歌 8395 行里 28 行是这个形状。
        do {
            let yrc = "[149664,8560](149664,768,0)随(150432,760,0)处(151192,1496,0)荡"
                + "(152688,0,0) (152688,792,0)多(153480,736,0)冰(154216,2289,0)冷"
                + "(156505,0,0) (156505,1719,0)Wooh\n"
            let roma = "[02:29.66]ceoi4 cyu3 dong6 do1 bing1 laang5 Wooh\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: roma, lyricsYRC: yrc,
                        romanizationScripts: [.cantonese], songIsCantonese: true)
            let line = engine.activeLine(atMs: 150_000)
            expectEqual(line?.wordGroups?.count, 9,
                        "空格词: 9 个逐字词照样出 9 组,不因为空格对不上而整行放弃")
            expectEqual(line?.wordGroups?.map(\.romanization),
                        ["ceoi4", "cyu3", "dong6", nil, "do1", "bing1", "laang5", nil, "Wooh"],
                        "空格词: 音节只发给非空白的词,两个空格组不标音节")
            expectEqual(line?.wordGroups?.map { $0.words.map(\.text).joined() },
                        ["随", "处", "荡", " ", "多", "冰", "冷", " ", "Wooh"],
                        "空格词: 空格原样留在组里占位,词与词之间那个空格不能被吞掉")
        }

        // ---- 逐字歌词的韩语对齐:酷狗式一个谚文字一个逐字词,要合并成"词"再对齐 ----
        do {
            // 「안녕」两个谚文字被切成两个逐字词(酷狗式一字一词),整词的罗马字("annyeong")按音节切开,
            // 一个逐字词一组、各标各的音节。
            let koYRC = "[0,1000](0,150,0)안(150,150,0)녕\n"
            let koRomaLRC = "[00:00.00]annyeong\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: koRomaLRC, lyricsYRC: koYRC,
                        romanizationScripts: [.korean])
            let line = engine.activeLine(atMs: 100)
            expectEqual(line?.wordGroups?.count, 2, "端到端: 韩语「안녕」两个逐字词各成一组")
            expectEqual(line?.wordGroups?.map(\.romanization), ["an", "nyeong"],
                        "端到端: 每组标自己那个音节的读音")
            // 关掉韩语罗马音开关后退回没有 wordGroups。
            let engineOff = LyricsSyncEngine()
            engineOff.load(lyrics: "", lyricsTr: "", lyricsRoma: koRomaLRC, lyricsYRC: koYRC,
                           romanizationScripts: [.japanese])
            expectEqual(engineOff.activeLine(atMs: 100)?.wordGroups, nil,
                        "端到端: 关掉韩语罗马音开关后逐字歌词不再对齐出词组")
        }
    }

    // MARK: - HanVariants:繁简转换之外的异体字规范化
    //
    // 例子《开不了口 (Live)》:
    // ICU 把 37 种字符全转对了,只剩「妳」没动而它出现 21 次。「妳」不是「你」的繁体,是异体字,
    // ICU 和 OpenCC 的繁简表里都没有它(gocc 三张字典全库 grep 过,零条目)。
    do {

        // ① 用户那一句的原文,端到端
        expectEqual(V.simplified.converted("整個畫面是妳 想妳想到睡不著"),
                    "整个画面是你 想你想到睡不着",
                    "《开不了口》那一句:繁体字和「妳」一起收拾干净")
        expectEqual(V.simplified.converted("今天的妳過的好不好"), "今天的你过的好不好",
                    "妳 -> 你")
        expectEqual(V.simplified.converted("我一定會呵護著妳也逗妳笑"), "我一定会呵护着你也逗你笑",
                    "一行里多个「妳」全部替换")

        // ② 表里其余四个字
        expectEqual(V.simplified.converted("祂與牠"), "他与它", "祂->他、牠->它")
        expectEqual(V.simplified.converted("細雨濛濛"), "细雨蒙蒙", "濛->蒙")
        expectEqual(V.simplified.converted("痲痺"), "麻痹", "痲->麻(痺 由 ICU 转)")

        // ③ 方向性:转繁体**绝不**反推异体字(简体只有「你」,反推要猜性别)
        expectEqual(V.traditional.converted("你"), "你", "转繁体不把「你」改成「妳」")
        expectEqual(V.traditional.converted("他"), "他", "转繁体不把「他」改成「祂」")
        expectEqual(V.traditional.converted("它"), "它", "转繁体不把「它」改成「牠」")
        // 转繁体该做的事照做
        expectEqual(V.traditional.converted("头发"), "頭髮", "转繁体本身不受这层影响")

        // ④ off 一律原样
        expectEqual(V.off.converted("整個畫面是妳"), "整個畫面是妳", "不转换:连异体字也不动")

        // ⑤ 日文守卫仍然优先 —— 含假名的整段一律不碰,免得把日文汉字写坏
        expectEqual(V.simplified.converted("妳の名前"), "妳の名前",
                    "含假名:整段跳过,异体字表也不生效")

        // ⑥ 刻意**不**收的字:收了会造成误改
        expectEqual(V.simplified.converted("神祇"), "神祇", "「祇」不进表:神祇 vs 只 有歧义")
        expectEqual(V.simplified.converted("乾坤"), "乾坤", "「乾」由 ICU 按上下文保留,不进表")
        expectEqual(V.simplified.converted("我嘅"), "我嘅", "粤语字不是异体字,不能转")
        expectEqual(V.simplified.converted("咁樣"), "咁样", "粤语「咁」保留,「樣」照常转")

        // ⑦ 没命中时必须原样返回(快路径),纯拉丁/纯简体都不该被动
        expectEqual(V.simplified.converted("First Love"), "First Love", "纯拉丁不动")
        expectEqual(V.simplified.converted("这是一首简单的小情歌"), "这是一首简单的小情歌",
                    "本来就是简体:原样")

        // ⑧ 表自身的约束:异体字不能映射到自己,也不能有链式映射(A->B 且 B->C)
        var selfMapped = 0, chained = 0
        for (k, v) in HanVariants.toSimplified {
            if k == v { selfMapped += 1 }
            if HanVariants.toSimplified[v] != nil { chained += 1 }
        }
        // 表是**生成**的(条目数见 HanVariants.txt 统计行),所以这两条从"逐条
        // 断言"改成"计数断言" —— 逐条会往输出里灌一千多行 ok,而要守的东西一个数字就够:
        // 映射到自己 = 无意义条目;成链 = 逐字替换只跑一遍、结果取决于遍历顺序。
        expectEqual(selfMapped, 0, "异体字表: 没有映射到自己的条目")
        expectEqual(chained, 0, "异体字表: 没有链式映射(A->B 且 B->C)")
        expectEqual(HanVariants.toSimplified.count > 100, true,
                    "异体字表: 条目数量级正常(生成产物没读空)")
        // 覆盖表纠正的两条(scripts/han-variant-overrides.txt):上游推导得出的「洿」「掉」意思都不对。
        expectEqual(HanVariants.toSimplified["汚"], "污", "异体字表: 汚 → 污(不是积水的「洿」)")
        expectEqual(HanVariants.toSimplified["櫂"], "棹", "异体字表: 櫂 → 棹(船桨,不是「掉」)")
        // 否决表剔掉的条目(08 章决策 69):上游关系只在古义、生僻读音上成立,目标字的现代字义是另一个字,不折。
        expectEqual(HanVariants.toSimplified["螆"], nil, "异体字表: 螆 不折成 蚝(蚝 是 蠔 的简体,牡蛎)")
        expectEqual(V.simplified.converted("如蚊螆"), "如蚊螆", "简体显示: 粤语 蚊螆 不变成 蚊蚝")
        expectEqual(V.simplified.converted("亂噏"), "乱噏", "简体显示: 粤语 噏 不变成 吸")
        expectEqual(HanVariants.toSimplified["尃"], nil, "异体字表: 尃 不折成 敷(人名用字)")
        expectEqual(V.simplified.converted("编曲:十尃"), "编曲:十尃", "简体显示: 署名 十尃 不变成 十敷")
        // 覆盖表改成正确目标的条目(08 章决策 70):上游推出的 孛 / 遭 / 跐 / 呃 / 勰 / 拈 / 朐 是另一个字。
        for (src, dst) in [("栢", "柏"), ("蹧", "糟"), ("跴", "踩"), ("阨", "厄"), ("恊", "协"), ("敁", "掂"), ("鸜", "鸲")] {
            expectEqual(HanVariants.toSimplified[Character(src)], Character(dst), "异体字表: \(src) → \(dst)")
        }
        expectEqual(V.simplified.converted("张栢芝 梁栢堅"), "张柏芝 梁柏坚", "简体显示: 栢 → 柏")
        expectEqual(V.simplified.converted("跴油門 阨運 恊助 敁量 鸜鵒"), "踩油门 厄运 协助 掂量 鸲鹆",
                    "简体显示: 跴 / 阨 / 恊 / 敁 / 鸜 折到正确目标")

        // ⑨ 逐字替换的前提:ICU 对**它确实不转的那批 key**,整条链路的产物必须等于表里的
        //    规范字。只对这一批断言,不是对全表 —— 其余条目 ICU 自己就转掉了(它们留在表里
        //    是为引擎侧的 OpenCC 缺口服务),拿它们断言等于在断言"ICU 和 OpenCC 对
        //    每个字的选择完全一致",那是另一件事、也不成立(实测有 5 个字 ICU 会转成更生僻
        //    的字形,见 09 章)。哪些 key 属于这一批是**生成时实测**出来的(han-icu-probe.swift)。
        var icuGapChecked = 0
        for k in HanVariants.icuGaps {
            guard let want = HanVariants.toSimplified[k] else { continue }
            icuGapChecked += 1
            if V.simplified.converted(String(k)) != String(want) {
                expectEqual(V.simplified.converted(String(k)), String(want),
                            "\(k) 单字过完整链路应得到规范字 \(want)")
            }
        }
        expectEqual(icuGapChecked > 50, true,
                    "异体字表: ICU 缺口那一批有被真的核过(\(icuGapChecked) 条)")

        // ⑩ 跨语言防漂:引擎(Go)侧 `//go:embed` 读的是同一次生成写出的
        //    dictionary/HanVariants.txt。这里直接读那份产物逐字对账 —— 两侧数据不一致的后果
        //    很隐蔽:搜索词按一套折、界面显示按另一套折,同一首歌"搜得到但显示还是繁体"
        //    (或反过来),而两边代码各自看着都对。漏跑生成器同样会在这里露馅。
        let txtURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // …/Sources/lyrimuse-selftest
            .deletingLastPathComponent()   // …/Sources
            .deletingLastPathComponent()   // …/lyrimuse
            .deletingLastPathComponent()   // 仓库根
            .appendingPathComponent("lyrimuse-engine/dictionary/HanVariants.txt")
        if let txt = try? String(contentsOf: txtURL, encoding: .utf8) {
            var fromFile: [Character: Character] = [:]
            for line in txt.split(separator: "\n") {
                if line.hasPrefix("#") { continue }
                let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard cols.count >= 2, cols[0].count == 1, cols[1].count == 1 else { continue }
                fromFile[cols[0].first!] = cols[1].first!
            }
            expectEqual(fromFile.count, HanVariants.toSimplified.count,
                        "异体字表/跨语言: .txt 与编译进 App 的表条目数一致(不一致就是漏跑生成器)")
            expectEqual(fromFile == HanVariants.toSimplified, true,
                        "异体字表/跨语言: .txt 与编译进 App 的表逐字一致")
        } else {
            expectEqual(false, true, "异体字表/跨语言: 读不到 lyrimuse-engine/dictionary/HanVariants.txt")
        }
    }

    // ---- 整份 LRC 的罗马音预生成(lyrics-romanize helper 用的那条) ----
    //
    // 这条特性的前提是"预生成的产物必须跟 App 播放时现算的逐字一致" —— 两者共用
    // `Romanizer.lineReading`(见 SourceContractTests 里那条闸)。这里测的是外面那层:
    // 时间戳保不保得住、元信息行滤不滤得掉、什么时候该返回 nil。
    do {
        // 日文:汉字必须按**日语**读,不能落成拼音。「轍」→ tetsu(拼音是 zhé)。
        let ja = LyricsRomanization.romanizeLRC(
            "[00:17.88]雨と風の吹く\n[00:21.97]轍が続いて")
        expectEqual(ja?.contains("ame") ?? false, true,
                    "整份罗马音: 日文行要出罗马字(ame …)")
        expectEqual(ja?.contains("tetsu") ?? false, true,
                    "整份罗马音: 日文歌里的汉字按日语读(轍→tetsu),不是拼音 zhé")
        expectEqual(ja?.contains("[00:17.88]") ?? false, true,
                    "整份罗马音: 时间戳原样保留")
        expectEqual(ja?.split(separator: "\n").count, 2,
                    "整份罗马音: 两行输入两行输出")

        // 中文:走 ICU 拼音。
        let zh = LyricsRomanization.romanizeLRC("[00:01.00]我爱你")
        expectEqual(zh?.contains("[00:01.00]") ?? false, true, "整份罗马音: 中文行保留时间戳")
        // 断言里必须**带声调符号**。写成 contains("ai") 会红:ICU 出的是
        // 带调拼音 "wǒ ài nǐ",裸 "ai" 根本不在里面。这不是实现的问题,是断言写错了,记下来
        // 免得下次有人看到红以为要去改 Romanizer。
        expectEqual(zh, "[00:01.00]wǒ ài nǐ", "整份罗马音: 中文行出带声调的拼音")

        // 纯拉丁:没有任何信息增量,整份返回 nil。
        // 必须是 nil 而不是空串 —— 空的 lyrics_roma 会让 LyricsSyncEngine 的
        // `romaLines.isEmpty` 判据失真,反而**关掉**客户端兜底那条路,比没有更糟。
        expectEqual(LyricsRomanization.romanizeLRC("[00:01.00]I'll be there") == nil, true,
                    "整份罗马音: 纯拉丁歌词返回 nil,不是空串")
        expectEqual(LyricsRomanization.romanizeLRC("") == nil, true,
                    "整份罗马音: 空输入返回 nil")

        // 元信息行(没有时间戳)整行跳过,不能被当成歌词注音。
        let meta = LyricsRomanization.romanizeLRC(
            "[ti:最高品質]\n[ar:9m88]\n[00:07.78]有时候要懂得闭嘴")
        expectEqual(meta?.contains("[ti:") ?? true, false,
                    "整份罗马音: [ti:] 这类元信息行不产出罗马音")
        expectEqual(meta?.split(separator: "\n").count, 1,
                    "整份罗马音: 三行里只有带时间戳那一行产出")

        // CRLF(社区上传内容常见,酷狗尤其多)不能让读音里混进看不见的 \r。
        let crlf = LyricsRomanization.romanizeLRC("[00:01.00]我爱你\r\n[00:02.00]你爱我")
        expectEqual(crlf?.contains("\r") ?? true, false,
                    "整份罗马音: CRLF 输入的产物里不该残留 \\r")
        expectEqual(crlf?.split(separator: "\n").count, 2,
                    "整份罗马音: CRLF 两行要切得开(不然整份被当成一行)")
    }

    // ---- 韩文按读音的罗马字(KoreanRomanization,移植自 koroman;见 10 章决策 33) ----
    do {
        let kr = KoreanRomanization.romanize
        // 上游测试里的国立国语院表记法例词(去掉那两条规则后结果不变的部分)。
        let upstream: [(String, String)] = [
            ("한글", "hangeul"), ("굳이", "guji"), ("문래", "mullae"), ("해돋이", "haedoji"),
            ("안녕하세요", "annyeonghaseyo"), ("선릉역", "seolleungyeok"), ("역량", "yeongnyang"),
            ("좋고", "joko"), ("놓다", "nota"), ("잡혀", "japyeo"), ("낳지", "nachi"), ("맞히다", "machida"),
            ("같이", "gachi"), ("흙", "heuk"), ("값", "gap"), ("잃어", "ireo"), ("않아", "ana"),
            ("닭이", "dalgi"), ("값이", "gapsi"), ("앉아", "anja"), ("밟다", "bapda"), ("밟는", "bamneun"),
            ("굳히다", "guchida"), ("꽃잎", "kkonnip"), ("많이", "mani"), ("벚꽃", "beotkkot"),
            ("백마", "baengma"), ("종로", "jongno"), ("왕십리", "wangsimni"), ("별내", "byeollae"),
            ("신라", "silla"), ("대관령", "daegwallyeong"), ("신문로", "sinmunno"), ("울릉", "ulleung"),
            ("압구정", "apgujeong"), ("광희문", "gwanghuimun"),
        ]
        for (hangul, latin) in upstream {
            expectEqual(kr(hangul), latin, "韩文读音: \(hangul) → \(latin)")
        }
        // 歌词里的高频词:鼻音化、ㄹㄹ、腭化、送气、连读、ㅎ 不发音。
        let lyricWords: [(String, String)] = [
            ("없는", "eomneun"), ("있는", "inneun"), ("멀리", "meolli"), ("끝이", "kkeuchi"),
            ("시작해", "sijakae"), ("행복합니다", "haengbokamnida"), ("사랑해", "saranghae"), ("없어", "eopseo"),
            ("걸음걸이", "georeumgeori"), ("좋으니", "joeuni"),
        ]
        for (hangul, latin) in lyricWords {
            expectEqual(kr(hangul), latin, "韩文读音(歌词高频词): \(hangul) → \(latin)")
        }
        // 标准发音法里补的几条:ㅅㅆㅊㅌ + ㅎ → ㅌ、ㄺ + ㄱ 念 ㄹ、ㄺㄼㄵ + ㅎ、收音碰上实词「없」先变代表音、ㅀㄾ + ㄴ、
        // ㄴ + ㄹ 一律 ㄹㄹ(例外词念 ㄴㄴ)。
        let standardRules: [(String, String)] = [
            ("못해", "motae"), ("따뜻한", "ttatteutan"), ("깨끗해", "kkaekkeutae"), ("꽃향기", "kkotyanggi"),
            ("붉게", "bulge"), ("읽고", "ilgo"), ("밝혀", "balkyeo"), ("넓혀", "neolpyeo"), ("앉혀", "anchyeo"),
            ("끝없이", "kkeudeopsi"), ("끝없는", "kkeudeomneun"), ("맛없어", "madeopseo"), ("맛있어", "masisseo"),
            ("잃는", "illeun"), ("싫네", "sille"), ("난로", "nallo"), ("본론", "bollon"),
            ("의견란", "uigyeonnan"), ("생산량", "saengsannyang"), ("횡단로", "hoengdanno"),
            ("닭이", "dalgi"), ("읽는", "ingneun"), ("맞혀", "machyeo"),
        ]
        for (hangul, latin) in standardRules {
            expectEqual(kr(hangul), latin, "韩文读音(标准发音法): \(hangul) → \(latin)")
        }
        expectEqual(KoreanRomanization.syllableReadings("못해"), ["mo", "tae"], "韩文音节读音: 送气音并进后一个音节")
        expectEqual(KoreanRomanization.syllableReadings("끝없이"), ["kkeu", "deop", "si"], "韩文音节读音: 代表音连到「없」上")
        expectEqual(KoreanRomanization.syllableReadings("잃는"), ["il", "leun"], "韩文音节读音: 流音化的 ll 一边一个")
        expectEqual(KoreanRomanization.syllableReadings("의견란"), ["ui", "gyeon", "nan"], "韩文音节读音: 例外词音节数不变")
        // 原版「ㄱ / ㄹ 收音 + ㅇ + y 元音 → 补 ㄴ」两条不收:词尾变化不能多出 ㄴ。代价是 열여섯、알약、학여울 也不补。
        let noNieun: [(String, String)] = [
            ("필요해", "piryohae"), ("움직여", "umjigyeo"), ("죽여", "jugyeo"), ("녹여", "nogyeo"),
            ("말야", "marya"), ("석양", "seogyang"),
            ("열여섯", "yeoryeoseot"), ("알약", "aryak"), ("학여울", "hagyeoul"),
        ]
        for (hangul, latin) in noNieun {
            expectEqual(kr(hangul), latin, "韩文读音(不补 ㄴ): \(hangul) → \(latin)")
        }
        // 只换谚文:英文保留大小写,空格、标点、换行原样(逐词对齐靠词数不变)。
        expectEqual(kr("Oh, oh 다 같이 불러봐"), "Oh, oh da gachi bulleobwa", "韩文读音: 英文保留大小写")
        expectEqual(kr("나는 너를 사랑해"), "naneun neoreul saranghae", "韩文读音: 词间空格原样")
        expectEqual(kr("여기는 선릉역 입니다.\n해돋이와 문래역"), "yeogineun seolleungyeok imnida.\nhaedojiwa mullaeyeok",
                    "韩文读音: 换行与标点原样")
        expectEqual(kr("君の名は hello"), "君の名は hello", "韩文读音: 没有谚文原样返回")
        expectEqual(kr("ㅋㅋㅋ"), "ㅋㅋㅋ", "韩文读音: 兼容字母不换,留给 ICU")
        // 接进 Romanizer:谚文先按读音,剩下的(韩文行里的汉字等)再走 ICU。
        expectEqual(Romanizer.romanize("사랑 愛"), "sarang ài", "Romanizer: 韩文行里的汉字照旧走 ICU")
        expectEqual(Romanizer.romanize("Привет"), "Privet", "Romanizer: 西里尔字母照旧走 ICU")
        expectEqual(Romanizer.koreanSegments("나는 너를 사랑해", romanization: Romanizer.romanize("나는 너를 사랑해") ?? "")?
                        .map(\.latin), ["na", "neun", "neo", "reul", "sa", "rang", "hae"],
                    "Romanizer: 客户端自己转写的读音每个音节都切得开")

        // 整份 LRC(引擎预生成那条)与启动迁移用的「是不是旧版」判定。
        let lyrics = "[00:01.00]사랑해\n[00:02.00]같이 가자\n[00:03.00]Yeah yeah"
        let fresh = LyricsRomanization.romanizeLRC(lyrics)
        expectEqual(fresh, "[00:01.00]saranghae\n[00:02.00]gachi gaja", "整份罗马音: 韩文行按读音、英文行不出")
        let isLegacy = LyricsRomanization.isLegacyKoreanRomanization
        expectEqual(isLegacy("[00:01.00]salanghae\n[00:02.00]gat-i gaja", lyrics), true,
                    "旧版判定: ICU 逐字母转写(旧版预生成写进缓存的样子)算旧版")
        expectEqual(isLegacy("[00:01.00]sa rang hae\n[00:02.00]ga chi  ga ja", lyrics), false,
                    "旧版判定: 歌词源给的(按音节空格)不算")
        expectEqual(isLegacy(fresh ?? "", lyrics), false, "旧版判定: 新版产出的不算,迁移跑第二遍不会再动它")
        expectEqual(isLegacy("[00:01.00]salanghae\n[00:02.00]ga chi ga ja", lyrics), false,
                    "旧版判定: 一致的不到八成不算")
        expectEqual(isLegacy("[00:09.00]salanghae", lyrics), false, "旧版判定: 时间标签对不上不算")
        expectEqual(isLegacy("", lyrics), false, "旧版判定: 空的不算")

        // 启动迁移用的「是不是我们早先预生成、按现在的算法已经过时的那份」判定。
        let ja = "[00:01.00]君の名前を呼んだ\n[00:02.00]明日はきっと晴れる\n[00:03.00]夜空に星が光る\n[00:04.00]遠くの空を見上げた\n[00:05.00]3つ数えて Honey"
        let jaFresh = LyricsRomanization.romanizeLRC(ja) ?? ""
        let refreshed = { LyricsRomanization.refreshedGeneratedRomanization($0, lyrics: $1) }
        let staleLines = jaFresh.split(separator: "\n").map(String.init)
        let stale = (staleLines.dropLast() + ["[00:05.00]3 tsu kazoe te Honey"]).joined(separator: "\n")
        expectEqual(staleLines.count == 5 && refreshed(stale, ja) == jaFresh, true,
                    "过时判定: 八成行跟现算一字不差、余下不同,换成现算的")
        expectEqual(refreshed(jaFresh, ja) == nil, true, "过时判定: 跟现算一字不差的不动,迁移跑第二遍不会再动它")
        expectEqual(refreshed("[00:01.00]kimi no namae wo yonda\n[00:02.00]ashita wa kitto hareru", ja) == nil, true,
                    "过时判定: 歌词源给的(多数行写法不同)不动")
        expectEqual(refreshed("", ja) == nil, true, "过时判定: 空的不算")
        // 拉丁字母夹形近字母的歌现在不标读音:早先给这些行生成的(只把形近字母换回拉丁字母)清掉;对不上这些行的不动。
        let lookalike = "[00:01.00]Bеrhadapan dengan partai yang sok suci\n[00:02.00]Le faccе dei nemici come vedi sono pallide"
        expectEqual(LyricsRomanization.romanizeLRC(lookalike) == nil, true, "过时判定前提: 形近字母的歌现在不出读音")
        expectEqual(refreshed("[00:01.00]Berhadapan dengan partai yang sok suci\n[00:02.00]Le facce dei nemici come vedi sono pallide",
                              lookalike), "", "过时判定: 早先给形近字母行生成的读音清掉")
        expectEqual(refreshed("[00:09.00]Berhadapan", lookalike) == nil, true, "过时判定: 时间标签对不上形近字母行的不清")
        // 借来的假名标注:读音按它标,同一首里没借到的行按学到的推开;借来的改掉了大半行,存着的不用借用的那份
        // 照样认得出是我们生成的。
        let borrowed = "[00:01.00]明日へ向かう\n[00:02.00]明日へ帰る"
        let donor = "[kana:2みょうにち1む]\n[00:00.00]明日へ向かう"
        let withDonor = LyricsRomanization.romanizeLRC(borrowed, kanaDonor: donor) ?? ""
        expectEqual(withDonor.components(separatedBy: "myōnichi").count - 1 == 2
                    || withDonor.components(separatedBy: "myounichi").count - 1 == 2, true,
                    "借来的标注: 借到的那行和没借到、同样写法的那行都按它读:\(withDonor)")
        let plainBorrowed = LyricsRomanization.romanizeLRC(borrowed) ?? ""
        expectEqual(LyricsRomanization.refreshedGeneratedRomanization(plainBorrowed, lyrics: borrowed, kanaDonor: donor)
                    == withDonor, true, "过时判定: 没用借来标注的预生成换成用上它的")
        expectEqual(LyricsRomanization.sourceProvidedRomanization(withDonor, lyrics: borrowed, kanaDonor: donor), "",
                    "存档读音: 按借来标注预生成的也不算自带")
        // 同形异码字(康熙部首)先换回标准字,跟播放侧一致。
        expectEqual(LyricsRomanization.romanizeLRC("[00:01.00]夢が\u{2F92}える"), LyricsRomanization.romanizeLRC("[00:01.00]夢が見える"),
                    "整份罗马音: 康熙部首形的「⾒」按标准字「見」读")
    }

    // 日文汉字修回(JapaneseKanjiRepair)。不维护任何表:「不能用 JIS X 0208 编码的汉字 →
    // ICU 简→繁 → 转出来的字能编码才换」,两道守卫(整首日文歌 + 该行含假名)。样例是本机缓存里
    // 神山羊《journey》酷狗版的真实受害行。
    do {
        expectEqual(JK.repairLine("あれに饮まれちまう奴は居ねえ"), "あれに飲まれちまう奴は居ねえ",
                    "日文修回: 饮→飲")
        expectEqual(JK.repairLine("はじまりの合図が闻こえたら"), "はじまりの合図が聞こえたら",
                    "日文修回: 闻→聞")
        expectEqual(JK.repairLine("远くに见えた 憧れたもの"), "遠くに見えた 憧れたもの",
                    "日文修回: 一行多个字")
        expectEqual(JK.repairLine("优しさ 热が出て 一度许せば"), "優しさ 熱が出て 一度許せば",
                    "日文修回: 优→優 热→熱 许→許")

        // 新字体与简体同形的字**绝不能**动 —— 这正是判据不能是「是不是简体字」的原因。
        let shinjitai = "国の学校で体を動かす会 点灯 双子 旧い 机の上 誉れ 辞める"
        expectEqual(JK.repairLine(shinjitai), shinjitai,
                    "日文修回: 国/学/体/会/点/灯/双/旧/机/誉/辞 都是日文新字体(在 JIS X 0208 里),不动")

        // 第二道守卫:没有假名的行不修(日文歌里源加的中文标题 / 译名行)。
        expectEqual(JK.repairLine("永远"), "永远", "日文修回: 无假名的行不动")
        expectEqual(JK.repairLine("[00:00.00]蔓越莓和煎饼"), "[00:00.00]蔓越莓和煎饼",
                    "日文修回: 纯中文的行不动")

        // 规则给不出答案的字原样留着:「你」不是简体字(ICU 不动)、「步」简繁同形而日文写「歩」。
        expectEqual(JK.repairLine("你が步く"), "你が步く",
                    "日文修回: ICU 不认的字 / 简繁同形的字都不动")

        // 已知边界(刻意接受,别当 bug 修成一张表):繁体 ≠ 新字体的字落在旧字体上。
        expectEqual(JK.repairLine("谁かの颜色"), "誰かの顏色",
                    "日文修回: 无表可查时落旧字体 顏(现行写法 顔),这是接受的边界")

        // 幂等:修过的行再修一遍一字不变。
        let once = JK.repairLine("远くに见えた 憧れたもの")
        expectEqual(JK.repairLine(once), once, "日文修回: 幂等")

        // 无关文本原样返回(空 / 拉丁 / 谚文 / 干净日文 / 时间戳)。
        for sample in ["", "First Love", "사랑 노래", "君の名は", "[00:01.00]", "明日の今頃には"] {
            expectEqual(JK.repairLine(sample), sample, "日文修回: 无关文本原样返回: \(sample)")
        }

        // 第一道守卫:中日混排的**中文歌**(陶喆《My Anata》那种)整首不是日文,一个字都不动。
        let chineseSong = """
        [00:01.00]我在东京的街头
        [00:02.00]只听见おじさん骑着单车卖着馒头
        [00:03.00]这是一首简单的小情歌
        [00:04.00]头发乱了
        """
        expectEqual(Romanizer.looksJapaneseSong(chineseSong), false, "日文修回: 1/4 行含假名不算日文歌")
        expectEqual(JK.repair(chineseSong, japaneseSong: Romanizer.looksJapaneseSong(chineseSong)),
                    chineseSong, "日文修回: 中文歌整首不动")
        expectEqual(JK.repair("あれに饮まれちまう奴は居ねえ", japaneseSong: false),
                    "あれに饮まれちまう奴は居ねえ", "日文修回: 调用方判定不是日文歌就一律不动")

        // 整首日文歌:含假名的行修、不含的行不修;CRLF 与时间戳原样保留(酷狗常见 CRLF,
        // Swift 把 \r\n 当一个字素,按 \n split 切不开,这里钉住换行符一个字节都不变)。
        let jpSong = "[00:00.00]蔓越莓和煎饼\r\n[00:29.73]あれに饮まれちまう奴は居ねえ\r\n"
            + "[00:34.22]はじまりの合図が闻こえたら\r\n[00:43.68]くだらん话はもうやめて"
        expectEqual(Romanizer.looksJapaneseSong(jpSong), true, "日文修回: 3/4 行含假名是日文歌")
        expectEqual(JK.repair(jpSong, japaneseSong: true),
                    "[00:00.00]蔓越莓和煎饼\r\n[00:29.73]あれに飲まれちまう奴は居ねえ\r\n"
                    + "[00:34.22]はじまりの合図が聞こえたら\r\n[00:43.68]くだらん話はもうやめて",
                    "日文修回: 整份按行修,中文行不动,CRLF 原样")

        // 逐字串整串修:时间戳数字不受影响,只碰汉字。
        expectEqual(JK.repair("[1000,2000](1000,500,0)饮(1500,500,0)まれ", japaneseSong: true),
                    "[1000,2000](1000,500,0)飲(1500,500,0)まれ", "日文修回: YRC 整串")

        // 干净的日文正文(本机缓存 MIYAVI《Under The Same Sky》几行)一字不动 —— 防过修。
        let clean = """
        [00:11.13]気づけばもう遠くまで来たね
        [00:16.47]日々に追われ ただがむしゃらで
        [00:21.35]ふと立ち止まって 真っ青な空を
        [01:04.41]子供の頃 思い描いてたような
        [02:19.18]向かう先 目指す未来は同じ
        """
        expectEqual(JK.repair(clean, japaneseSong: true), clean, "日文修回: 干净的日文正文一字不动")

        // 修回之后简繁转换仍然放过日文(两层各管各的,顺序无关)。
        let fixed = JK.repair("[00:29.73]あれに饮まれちまう奴は居ねえ", japaneseSong: true)
        expectEqual(ChineseVariant.traditional.converted(fixed), fixed, "日文修回: 修完的日文行简繁转换不碰")
        expectEqual(ChineseVariant.simplified.converted(fixed), fixed, "日文修回: 修完的日文行转简体也不碰")
    }

    // ---- 罗马音默认值:新装跟界面语言走,升级上来的老用户保留四项全开 ----
    do {
        expectEqual(RomanizationScripts.upgradeDefaultToPersist(storedRaw: nil, completedOnboarding: true, migrated: false), RomanizationScripts.default,
                    "罗马音默认值: 老用户(走完过引导、没手动改过)保留四项全开")
        expectEqual(RomanizationScripts.upgradeDefaultToPersist(storedRaw: nil, completedOnboarding: false, migrated: false), nil,
                    "罗马音默认值: 新装的人按界面语言取默认值")
        expectEqual(RomanizationScripts.upgradeDefaultToPersist(storedRaw: RomanizationScripts.japanese.rawValue, completedOnboarding: true, migrated: false), nil,
                    "罗马音默认值: 手动改过的不动")
        expectEqual(RomanizationScripts.upgradeDefaultToPersist(storedRaw: nil, completedOnboarding: true, migrated: true), nil,
                    "罗马音默认值: 只判一次,之后新装的人走完引导不会被当成老用户")
        let settings = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/AppSettings.swift"), encoding: .utf8)) ?? ""
        let migrateAt = settings.range(of: "RomanizationScripts.upgradeDefaultToPersist(")?.lowerBound
        let readAt = settings.range(of: "romanizationScripts = (defaults.object(forKey: Keys.romanizationScripts) as? Int)")?.lowerBound
        expectEqual(migrateAt != nil && readAt != nil && migrateAt! < readAt!, true,
                    "罗马音默认值(契约): 迁移在读取设置之前")
    }

    // ---- 歌词排字语言(缺字时系统挑哪一地区的字形)----
    do {
        func lang(_ text: String, translation: Bool = false, ja: Bool = false, hant: Bool = false) -> String? {
            LyricTypesetting.language(for: text, translation: translation, japaneseSong: ja, traditionalChinese: hant)
        }
        expectEqual(lang("君に夢中"), "ja", "排字语言: 含假名 → 日文")
        expectEqual(lang("夢中"), nil, "排字语言: 只有汉字、不是日文歌 → 不标")
        expectEqual(lang("夢中", ja: true), "ja", "排字语言: 日文歌里只有汉字的词也按日文(逐词量宽度时看不出语言)")
        expectEqual(lang("我们都是追梦人", translation: true, ja: true), nil, "排字语言: 日文歌的译文是中文,不按日文")
        expectEqual(lang("カタカナ", translation: true), nil, "排字语言: 译文行不认假名")
        expectEqual(lang("我們都是追夢人", hant: true), "zh-Hant", "排字语言: 显示设成繁体 → 繁体")
        expectEqual(lang("我們都是追夢人", translation: true, hant: true), "zh-Hant", "排字语言: 繁体设置也管译文")
        expectEqual(lang("米津・玄師"), nil, "排字语言: 中点「・」不算假名")
        expectEqual(lang("사랑해 Love you", ja: true, hant: true), nil, "排字语言: 没有汉字和假名 → 不标")
        let attrs = LyricTypesetting.attributes([:], for: "日本")
        expectEqual(attrs[LyricTypesetting.attributeKey] == nil, true, "排字语言: 不用标时属性原样返回")
        let probe = NSAttributedString.Key("probe")
        LyricTypesetting.setJapaneseSong(true)
        let tagged = LyricTypesetting.attributes([probe: 1], for: "夢中")
        expectEqual(tagged[LyricTypesetting.attributeKey] as? String, "ja", "排字语言: 当前是日文歌,标上 ja")
        expectEqual(tagged[probe] as? Int, 1, "排字语言: 原有属性留着")
        expectEqual(LyricTypesetting.attributes([:], for: "夢中", translation: true)[LyricTypesetting.attributeKey] == nil, true,
                    "排字语言: 日文歌的译文行不标")
        LyricTypesetting.setJapaneseSong(false)
        LyricTypesetting.setTraditionalChinese(true)
        expectEqual(LyricTypesetting.attributes([:], for: "夢中")[LyricTypesetting.attributeKey] as? String, "zh-Hant",
                    "排字语言: 显示设成繁体,标上 zh-Hant")
        LyricTypesetting.setTraditionalChinese(false)
        expectEqual(LyricTypesetting.attributes([:], for: "夢中")[LyricTypesetting.attributeKey] == nil, true,
                    "排字语言: 两个开关都关掉之后不标")
    }

    // ---- 同形异码字(康熙部首 / 部首补充 / 兼容表意文字)换回标准字 ----
    do {
        let n = HanCompatibility.normalized
        expectEqual(n("我看⾒這裡有⼈"), "我看見這裡有人", "同形异码字: 康熙部首换回标准字")
        expectEqual(n("如果⻘春"), "如果青春", "同形异码字: 部首补充换回标准字(NFKC 管不到这一段)")
        expectEqual(n("溺れて"), "溺れて", "同形异码字: 兼容表意文字换回标准字")
        expectEqual(n("[00:01.00]没有这类字 plain"), "[00:01.00]没有这类字 plain", "同形异码字: 不含时原样返回")
        // 换回之后下游才认得出:署名过滤、繁转简、拼音
        expectEqual(LyricsSyncEngine.creditLineDropDecisions([n("制作⼈：陶喆"), "第一句歌词", "第二句歌词"]),
                    [true, false, false], "同形异码字: 换回后「制作⼈：」按署名滤掉")
        expectEqual(OpenCCT2S.toSimplified(n("我看⾒這裡有⼈")), "我看见这里有人", "同形异码字: 换回后繁转简不漏字")
        expectEqual(Romanizer.romanize(n("如果⻘春")), "rú guǒ qīng chūn", "同形异码字: 换回后拼音不粘连")
        // 表本身:一个字换一个字(注音按字数对齐);康熙部首与兼容表意两段跟系统 NFKC 一致
        let scalars = Array(HanCompatibility.pairs.unicodeScalars)
        expectEqual(scalars.count % 2, 0, "同形异码字表: 两两成对")
        var nfkcMismatch: [String] = []
        for i in stride(from: 0, to: scalars.count - 1, by: 2) where scalars[i].value >= 0x2F00 {
            let nfkc = String(Character(scalars[i])).precomposedStringWithCompatibilityMapping
            if nfkc != String(Character(scalars[i + 1])) { nfkcMismatch.append(String(format: "U+%04X", scalars[i].value)) }
        }
        expectEqual(nfkcMismatch, [], "同形异码字表: 康熙部首 / 兼容表意两段跟 NFKC 一致")
        // 契约:引擎的署名判定用同一份表
        let goSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/hancompat.go"), encoding: .utf8)) ?? ""
        let goPairs = goSource.components(separatedBy: "const hanCompatPairs = `").dropFirst().first?
            .components(separatedBy: "`").first
        expectEqual(goPairs == HanCompatibility.pairs, true, "同形异码字表(契约): 引擎 hancompat.go 与 App 逐字相同")
        let source = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        let normalizeAt = source.range(of: "let text = HanCompatibility.normalized(raw)")?.lowerBound
        let repairAt = source.range(of: "JapaneseKanjiRepair.repair(text, japaneseSong: japaneseSong)")?.lowerBound
        expectEqual(normalizeAt != nil && repairAt != nil && normalizeAt! < repairAt!, true,
                    "同形异码字(契约): 载入歌词时先换回标准字,再做日文汉字修复与简繁转换")
    }
    runKanaReadingContracts()
    checkWorldRomanization()
}

/// 读音行里的标点不单独成词:贴到相邻的词上;逐词读音里只有标点的格留空。见 10 章决策 76。
@MainActor
func checkRomanizationPunctuation() {
    let attached: [(String, String)] = [
        ("｢ suki da yo ｣", "「suki da yo」"),
        ("hontou ni ? ano yume ni ､ hontou ni ? tte ima mo", "hontou ni? ano yume ni, hontou ni? tte ima mo"),
        ("kimi wa ｡", "kimi wa."),
        ("Hello , sekai !", "Hello, sekai!"),
        ("nee ､ “ suki ” tte", "nee, “suki” tte"),
        ("( suki ) da yo !", "(suki) da yo!"),
        ("「 yume 」 ､ 「 kimi 」", "「yume」, 「kimi」"),
        ("aishi teru … !", "aishi teru…!"),
        ("kimi 〜 ne ～", "kimi〜 ne～"),
        ("nani ? ! ", "nani?! "),
        ("suki !( warai ) da yo", "suki! (warai) da yo"),
        ("「 yume 」「 kimi 」", "「yume」 「kimi」"),
        ("kimi ､｢ yume ｣", "kimi, 「yume」"),
        ("ne … “( a )", "ne… “(a)"),
    ]
    for (raw, want) in attached {
        expectEqual(Romanizer.attachingPunctuation(raw), want, "标点贴词: \(raw)")
    }
    for kept in ["rock & roll", "a — i", "a / b", "teu reul  kkae", "plain words", "", "  "] {
        expectEqual(Romanizer.attachingPunctuation(kept), kept, "标点贴词: 分隔用的符号、原有空白不动: [\(kept)]")
    }
    expectEqual(Romanizer.attachingPunctuation("ra ･ ra ･ rando"), "ra · ra · rando", "标点贴词: 中点换成 ·,两边照旧留空格")
    expectEqual(Romanizer.joinLatin(["｢", "suki", "da", "yo", "｣"]), "「suki da yo」", "标点贴词: joinLatin 拼接时就贴上")
    for (text, want) in [("｢", true), ("?", true), ("､", true), ("…!", true), ("—", true), ("a", false), ("a?", false), ("", false)] {
        expectEqual(Romanizer.isPunctuationOnly(text), want, "只有标点: \(text)")
    }

    // 分词器出来的整行读音(现算和引擎预生成是同一个函数):日文全角 / 半角括号、？、、、！
    let lines: [(String, String)] = [
        ("「好きだよ」", "「suki da yo」"),
        ("本当に？あの夢に、本当に？って今も", "hontou ni? ano yume ni, hontou ni? tte ima mo"),
        ("夏の夜、君と、並ぶ影が二つ", "natsu no yoru, kimi to, narabu kage ga futa tsu"),
        ("｢好き｣だよ!", "「suki」 da yo!"),
        ("(好き)だよ！", "(suki) da yo!"),
        ("愛してる…！", "aishi teru…!"),
        ("好き!(笑)だよ", "suki! (warai) da yo"),
        ("夢」「君", "yume」 「kimi"),
    ]
    for (line, want) in lines {
        let reading = Romanizer.lineReading(line, songLooksJapanese: true, songScript: .japanese, segments: Romanizer.japaneseSegments(line))
        expectEqual(reading, want, "整行读音: \(line) 的标点贴在相邻的词上")
        expectEqual(Romanizer.romanize(line, japanese: true), reading, "整行读音: \(line) 两条管线一致")
    }

    // 缓存里早先预生成的读音标点两边还带空格:判「是不是我们生成的」时照样认得出(两边先按行贴好标点再比)。
    let jaLyrics = ["本当に？あの夢に", "夏の夜、君と", "「好きだよ」", "君の名前を呼んだ", "明日はきっと晴れる！"]
        .enumerated().map { "[00:0\($0).00]\($1)" }.joined(separator: "\n")
    let jaFresh = LyricsRomanization.romanizeLRC(jaLyrics) ?? ""
    let spaced = { (lrc: String) -> String in
        lrc.split(separator: "\n").map { line -> String in
            let tags = String(line.prefix(10))
            var body = ""
            for ch in line.dropFirst(10) {
                body += ",?!「」".contains(ch) ? " \(ch) " : String(ch)
            }
            return tags + body.split(separator: " ").joined(separator: " ")
        }.joined(separator: "\n")
    }
    let oldStored = spaced(jaFresh)
    expectEqual(oldStored != jaFresh && oldStored.contains(" ?") && oldStored.contains("「 "), true,
                "旧缓存读音: 造出来的样子标点两边带空格:\(oldStored)")
    expectEqual(LyricsRomanization.sourceProvidedRomanization(oldStored, lyrics: jaLyrics), "",
                "旧缓存读音: 只差标点空格的仍算预生成,不标「自带读音」")
    expectEqual(LyricsRomanization.sourceProvidedRomanization("[00:00.00]hontou ni ano yume", lyrics: jaLyrics),
                "[00:00.00]hontou ni ano yume", "旧缓存读音: 写法不同的照旧算自带")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(oldStored, lyrics: jaLyrics) == nil, true,
                "旧缓存读音: 只差标点空格不算过时,不重写")
    let oldLines = oldStored.split(separator: "\n").map(String.init)
    let oldStale = (oldLines.dropLast() + ["[00:04.00]ashita wa kitto hare ru !"]).joined(separator: "\n")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(oldStale, lyrics: jaLyrics), jaFresh,
                "旧缓存读音: 标点带空格、八成行对得上的照样认成过时,换成现算的")
    // 中文行的拼音不贴标点(决策 76 只管日文行):现算那份里标点照旧两边带空格,比的时候同样两边都贴好。
    let zhLyrics = ["你好，世界", "我爱你！", "風吹過，雨停了", "明天見", "再見了，朋友"]
        .enumerated().map { "[00:0\($0).00]\($1)" }.joined(separator: "\n")
    let zhFresh = LyricsRomanization.romanizeLRC(zhLyrics) ?? ""
    let zhLines = zhFresh.split(separator: "\n").map(String.init)
    let zhStale = (zhLines.dropLast() + ["[00:04.00]zai jian le peng you"]).joined(separator: "\n")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(zhStale, lyrics: zhLyrics), zhFresh,
                "旧缓存读音: 中文行八成对得上照样认成过时:\(zhFresh)")
    // 韩文行的读音按原文的空白走,原文标点前有空格时现算那份里标点也单独成词:两边都贴好再逐行比,不然这些行永远对不上。
    let koLyrics = ["사랑해 , 같이 가자", "보고 싶어 !", "너를 , 기다려", "같이 가자 !", "사랑해"]
        .enumerated().map { "[00:0\($0).00]\($1)" }.joined(separator: "\n")
    let koFresh = LyricsRomanization.romanizeLRC(koLyrics) ?? ""
    let koLines = koFresh.split(separator: "\n").map(String.init)
    let koStale = (koLines.dropLast() + ["[00:04.00]sa rang hae"]).joined(separator: "\n")
    expectEqual(koFresh.contains(" ,") && koFresh.contains(" !"), true, "旧缓存读音: 韩文现算读音里标点单独成词:\(koFresh)")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(
        LyricsRomanization.attachingPunctuationByLine(koStale), lyrics: koLyrics), koFresh,
                "旧缓存读音: 存着的标点已贴、现算的没贴,八成行对得上照样认成过时")

    // 逐词读音:只有标点的格留空,词带着的标点不进读音。
    func words(_ texts: [String]) -> [SyncedLyricWord] {
        texts.enumerated().map { SyncedLyricWord(text: $1, startMs: $0 * 100, durationMs: 100) }
    }
    expectEqual(LyricsSyncEngine.buildWordGroups(words: words(["「", "好き", "だよ", "」"]), line: "「好きだよ」",
                                                  japanese: true)?.map(\.romanization),
                [nil, "suki", "da yo", nil], "逐词读音: 括号下面的格留空")
    expectEqual(LyricsSyncEngine.buildWordGroups(words: words(["本当に", "？", "あの", "夢に", "、"]), line: "本当に？あの夢に、",
                                                  japanese: true)?.map(\.romanization),
                ["hontou ni", nil, "ano", "yume ni", nil], "逐词读音: ？、下面的格留空")
    expectEqual(LyricsSyncEngine.buildWordGroups(words: words(["好きだよ」", "!"]), line: "好きだよ」!",
                                                  japanese: true)?.map(\.romanization),
                ["suki da yo", nil], "逐词读音: 词带着的标点不进读音")
    expectEqual(LyricsSyncEngine.buildWordGroups(words: words(["夢/", "君よ"]), line: "夢/君よ",
                                                  japanese: true)?.map(\.romanization),
                ["yume", "kimi yo"], "逐词读音: 「/」这类分隔符也不进读音")
    expectEqual(LyricsSyncEngine.buildWordGroups(words: words(["Yeah, ", "好き"]), line: "Yeah, 好き",
                                                  japanese: true)?.map(\.romanization),
                [nil, "suki"], "逐词读音: 英文词带着标点,读音跟原文只差标点时不标")

    // 屏上:源给的 / 存着的预生成读音照原样存,日文行显示时贴上;韩文行不动。
    let engine = LyricsSyncEngine()
    engine.load(lyrics: "[00:01.00]「好きだよ」\n[00:03.00]本当に？あの夢に、本当に？って今も\n[00:05.00]夜の空",
                lyricsTr: "",
                lyricsRoma: "[00:01.00]｢ suki da yo ｣\n[00:03.00]hontou ni ? ano yume ni ､ hontou ni ? tte ima mo\n[00:05.00]yoru no sora",
                lyricsYRC: "", romanizationScripts: .default, songIsCantonese: false)
    expectEqual(engine.activeLine(atMs: 1500)?.romanization, "「suki da yo」", "屏上读音: 存着的「｢ suki da yo ｣」贴上括号")
    expectEqual(engine.activeLine(atMs: 3500)?.romanization, "hontou ni? ano yume ni, hontou ni? tte ima mo",
                "屏上读音: 存着的读音里单独的 ? ､ 贴到前一个词")
    let korean = LyricsSyncEngine()
    korean.load(lyrics: "[00:01.00]사랑해 , 너를\n[00:03.00]보고 싶어", lyricsTr: "",
                lyricsRoma: "[00:01.00]saranghae , neoreul\n[00:03.00]bogo sipeo", lyricsYRC: "",
                romanizationScripts: .default, songIsCantonese: false)
    expectEqual(korean.activeLine(atMs: 1500)?.romanization, "saranghae , neoreul", "屏上读音: 韩文行源给的读音不动(逐词按词对)")
}
