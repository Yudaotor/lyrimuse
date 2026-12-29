import Foundation
import LyrimuseCoreBase

public struct SyncedLyricWord: Equatable {
    public let text: String
    // 真实起止时间戳(绝对播放位置,毫秒)。填色进度不在这里预烤成一个数字,由 View 层用 TimelineView 按渲染帧频、从连续
    // 时钟直接现算 fillFraction。别改成"这里预算 fillFraction、定时 tick 推进 @Published、View 端 .animation(.linear) 补间":
    // 补间时长比 tick 间隔长时总在上一段没放完就被重新触发,SwiftUI 对 .linear 这类不可合并的曲线动画是把新旧两段位移矢量
    // 相加而不是从当前值接续,逐字流转会卡顿。
    public let startMs: Int
    public let durationMs: Int

    public init(text: String, startMs: Int, durationMs: Int) {
        self.text = text
        self.startMs = startMs
        self.durationMs = durationMs
    }
}

/// 一组「共享同一段罗马音」的逐字词。
///
/// Apple Music 的日文歌词是把罗马音标在**对应内容的正下方**、而不是整行堆在上面一行,
/// 而且罗马音跟着逐字一起填色。要做到这个,就得知道"这段读音对应原文的哪几个字"——
/// 分词器给的片段边界跟歌词源的逐字切分**不一定对齐**(酷狗常常一个汉字一个词,而
/// 「いつか」在分词器眼里是一个词),所以按片段把逐字词并成组:一组一列,列宽取
/// 「主文字」和「罗马音」里更宽的那个 —— Apple 那边日文行间距不均匀,正是被下面的罗马音
/// 撑开的。
public struct SyncedLyricWordGroup: Equatable, Identifiable {
    public let id: Int
    public let words: [SyncedLyricWord]
    public let romanization: String?

    public init(id: Int, words: [SyncedLyricWord], romanization: String?) {
        self.id = id
        self.words = words
        self.romanization = romanization
    }

    /// 这一组整体的起止,用来给下面那行罗马音算填色进度(跟着整组走,不跟着单个字跳)。
    public var startMs: Int { words.first?.startMs ?? 0 }
    public var endMs: Int { words.last.map { $0.startMs + $0.durationMs } ?? 0 }
}

public struct SyncedLyricLine: Equatable {
    public let romanization: String?
    public let translation: String?
    public let mainText: String?         // 整行高亮时用(没有逐字数据)
    public let words: [SyncedLyricWord]? // 逐字高亮时用(有 yrc 数据)
    /// 逐字词按读音分好的组,只有"这一行确实能标罗马音"时才非空。视图可以选择用它做
    /// Apple 那种逐词标注,拿不到时退回 `romanization` 那一整行。
    public let wordGroups: [SyncedLyricWordGroup]?
    /// 这一行摆在哪一边 —— 对唱歌词的左右分栏,见 LyricDuet。
    /// **nil = 这首歌没有演唱者标记**(或还没到第一个标记),不是"靠左";各视图按自己的
    /// 默认排版兜底(歌词窗口 `?? .leading`、悬浮窗 `?? .center`)。
    public var side: LyricDuet.Side?
    /// 挂在这一句下面的背景人声(和声 / 回声),逐字,词带自己的时间,常常唱到主句结束之后。
    /// Apple Music / AMLL 自带的,或引擎从别的源主句括号里拆出来的(09 章决策 337);没有时为 nil。
    public let backgroundWords: [SyncedLyricWord]?
    /// 背景人声那一行的整行读音,按 `backgroundDisplayWords` 的文字现算,只有歌词窗口画。用户关了这种文字的罗马音、
    /// 这一行本来就是拉丁字母时为 nil。
    public let backgroundRomanization: String?

    // 不关心逐字填色进度、只要这一行的纯文本时用(比如状态栏显示)——mainText/words
    // 两种形态只会有一个非空,按判断顺序(有逐字数据优先逐字)取值。
    // 存储属性而不是计算属性:引擎构造行时本来就为 romanizationText 拼过同一份 words.map(\.text).joined(),消费方(菜单栏
    // refresh/各 body 重估)每次访问都重新 map+join 同一句纯属分配开销。
    public let plainText: String?

    /// `plainText` 传 nil 时按老计算属性的口径推导(mainText 优先于 words 拼接)——引擎的
    /// 构造点都显式传预拼好的值,这个默认路径只服务少数手写构造(如 selftest,所以 public)。
    public init(romanization: String?, translation: String?, mainText: String?,
                words: [SyncedLyricWord]?, wordGroups: [SyncedLyricWordGroup]?,
                side: LyricDuet.Side?, plainText: String? = nil,
                backgroundWords: [SyncedLyricWord]? = nil, backgroundRomanization: String? = nil) {
        self.romanization = romanization
        self.translation = translation
        self.mainText = mainText
        self.words = words
        self.wordGroups = wordGroups
        self.side = side
        self.backgroundWords = backgroundWords
        self.backgroundRomanization = backgroundRomanization
        // 显式传入的空串退回推导链:引擎对 words==[] 的行(对唱标记单独成词被整个删掉)
        // 预拼出来是 "",而旧计算属性对这种行返回 nil —— 灵动岛的 `plainText ?? "♪"`
        // 靠 nil 才能显示占位音符(对抗审查抓出的口径差)。
        if let plainText, !plainText.isEmpty {
            self.plainText = plainText
        } else if let mainText {
            self.plainText = mainText
        } else if let words, !words.isEmpty {
            self.plainText = words.map(\.text).joined()
        } else {
            self.plainText = nil
        }
    }

    /// 背景人声显示用的词:去掉整段首尾的括号(源里写成「(What you doing?)」,Apple Music 显示时不带)、去掉空白词。
    /// 歌词窗口两版列表都按它画,背景人声的读音也按它算。
    public static func backgroundDisplayWords(_ raw: [SyncedLyricWord]?) -> [SyncedLyricWord]? {
        guard var words = raw, !words.isEmpty else { return nil }
        func replaced(_ w: SyncedLyricWord, _ text: String) -> SyncedLyricWord {
            SyncedLyricWord(text: text, startMs: w.startMs, durationMs: w.durationMs)
        }
        if let first = words.first, let c = first.text.first, c == "(" || c == "（" {
            words[0] = replaced(first, String(first.text.dropFirst()))
        }
        if let last = words.last, let c = last.text.last, c == ")" || c == "）" {
            words[words.count - 1] = replaced(last, String(last.text.dropLast()))
        }
        words.removeAll { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        return words.isEmpty ? nil : words
    }

    /// 这一行的**整行**形态:逐字数据抹掉、正文落到 `mainText`,译文 / 罗马音 / 声部原样保留。
    ///
    /// 给"这个展示面关了卡拉OK效果"用(悬浮歌词 / 灵动岛 / 菜单栏各有一颗开关):
    /// 展示面在自己的消费点把行压成这个形态,后面的渲染就自然走它本来就有的"这首歌没有逐字
    /// 数据"那条路 —— 不用在每个渲染分支里再判一次开关。
    ///
    /// `wordGroups` 必须一起清:它是按读音分组的逐字词,悬浮歌词的逐词罗马音标注拿它里面的
    /// `words` 逐个做卡拉OK填色(`wordText(_:atMs:)`);只清 `words` 不清它,填色会从另一条路
    /// 漏回来。罗马音退回整行的 `romanization`。
    ///
    /// 本来就是整行的行原样返回(`==` 语义不变,`removeDuplicates` 照常工作)。
    public var lineLevel: SyncedLyricLine {
        guard words != nil || wordGroups != nil else { return self }
        return SyncedLyricLine(
            romanization: romanization, translation: translation,
            mainText: mainText ?? plainText, words: nil, wordGroups: nil,
            side: side, plainText: plainText)
    }
}

extension CharacterSet {
    /// 汉字 + 假名。给 LyricsSyncEngine 的抬头分段判定用(见 scriptRuns)。
    package static let hanLike: CharacterSet = {
        var s = CharacterSet()
        s.insert(charactersIn: "\u{3040}"..."\u{30FF}")   // 平假名 + 片假名
        s.insert(charactersIn: "\u{3400}"..."\u{4DBF}")   // 扩展 A
        s.insert(charactersIn: "\u{4E00}"..."\u{9FFF}")   // 基本区
        s.insert(charactersIn: "\u{F900}"..."\u{FAFF}")   // 兼容表意
        return s
    }()
}

/// 歌词窗口(完整可滚动歌词列表)的一行。activeLine(atMs:)/upcomingLineText(afterMs:) 只查单个时间点对应的一句,歌词窗口
/// 要的是整首歌全部行一次性拿出来(见 allLines(idPrefix:))。
///
/// id 不用裸的行下标:换到下一首后,新旧两份数组在相同下标位置渲染出内容不同的行时,SwiftUI 的 ForEach 会尝试把旧行"变形"
/// 成新行而不是整体替换,换歌瞬间有肉眼可见的串行/闪烁。id 是调用方给的曲目标识(idPrefix,通常是 currentOffsetKey)+ 行下标,
/// 换歌后 id 集合整体不同,ForEach 才会做一次干净的整体替换。
public struct LyricsWindowLine: Identifiable, Equatable {
    public let id: String
    public let timeMs: Int
    public let line: SyncedLyricLine
}

/// 歌词间奏点(歌词窗口的 Apple Music 式「•••」呼吸圆点)。
/// index == -1 表示前奏(第一句之前),其余表示"这一行唱完之后"。start/end 是这段间奏
/// 的活跃窗口,**歌词原始时间轴**(offsetMs 校正前)—— 视图侧比较时要用
/// 外推位置 + currentLyricsOffsetMs,跟逐字填色同一套时间基准。
public struct LyricsGapMarker: Equatable, Identifiable {
    public let index: Int
    public let startMs: Int
    public let endMs: Int
    public var id: Int { index }
}

/// 一段间奏窗口的边界,不带 index——悬浮歌词兜底(`rawActiveGapWindow`)只需要知道
/// "此刻这段窗口从哪到哪",不需要 `LyricsGapMarker` 那个用来在歌词窗口列表里定位插入点的 index。
public struct LyricsGapWindow: Equatable {
    public let startMs: Int
    public let endMs: Int
    public init(startMs: Int, endMs: Int) {
        self.startMs = startMs
        self.endMs = endMs
    }

    /// 这段窗口够不够格算「间奏」—— 歌词窗口的门槛版标记(`gapMarkers()`)里有没有同一段。
    /// 两版窗口的起点是同一个式子(`gapWindow(after:applyMinimumDuration:)`,只有终点差一段
    /// 熄灭余量),按起点认。悬浮歌词拿它决定句间空档要不要把上一句换成「•••」。
    public func isMarked(in markers: [LyricsGapMarker]) -> Bool {
        markers.contains { $0.startMs == startMs }
    }
}

// 按当前歌曲的四个歌词字段选基准 + 按外推位置算当前应该展示哪一行,算法照抄
// web/index.html 的 setLyrics()/syncLyrics():有 yrc(逐字)优先用,否则退化到 lyrics
// 整行;roma/tr 各自独立解析、用 700ms 容差的最近邻匹配贴到对应原文行。
public final class LyricsSyncEngine {
    private var baseLines: [LyricLine] = []
    private var wordLines: [LyricLineWords] = []
    // 跟上面两个数组逐行对应的左右分栏结果(对唱歌词)。没有演唱者标记的歌全是 .leading。
    private var baseSides: [LyricDuet.Side?] = []
    private var wordSides: [LyricDuet.Side?] = []
    private var romaLines: [LyricLine] = []
    private var trLines: [LyricLine] = []
    /// 背景人声轨(引擎 `lyrics_bg`),每行的 timeMs 是它所属主句的行头,见 backgroundWords(forLineAt:)。
    private var bgLines: [LyricLineWords] = []
    /// 行头声明的行长盖住了越过下一行的词、归一化照原样保留的那些行的行头时间(见 LyricTimelineNormalizer)。
    /// 只有一行位置的展示面换行时对这些行再套一次规则 3(buildLine)。
    private var keptOverlapLineTimes: Set<Int> = []
    /// 逐字时间轴归一化了几行要不要记日志。只为画一份预览而载入时关掉。
    var logsTimelineSummary = true
    /// 跟 wordLines 逐下标对应:这一行跟下一行真重叠时唱到哪一刻,不重叠是 nil(见 overlapHoldEnds)。
    private var overlapHoldEndMs: [Int?] = []
    /// 单行展示面按宽度重新断句(见 surfaceTick):每个展示面的宽度预算与断句进度。
    /// 拆长句、并短句都没开,或那个面还没报宽度时,它的断句就是一行一段。歌词窗口不受影响。
    private var lineBreaks = LineBreakOptions.off
    private var layoutBudgets: [LineBreakSurface: LineLayoutBudget] = [:]
    private var surfaceBreaks: [LineBreakSurface: SurfaceBreaks] = [:]

    /// 一个展示面的断句:从头一组一组往后断,只断到播放位置后面两段(断好的不会因为后面的行变),
    /// 不在加载时整首断完 —— 逐词读音要给每一句分词,整首一起做会在换歌时卡一下。
    private struct SurfaceBreaks {
        /// 已套缓存的预算;nil = 一行一段。
        var budget: LineLayoutBudget?
        var segments: [LyricsSegmenter.Segment] = []
        var starts: [Int] = []
        /// 下一组从第几行开始断;等于总行数就是断完了。
        var nextLine = 0
        /// 给断句用的第 k 行(按需构造)。
        var lines: [Int: LyricsSegmenter.Line] = [:]
        /// 第 k 段显示的那一句。
        var displayed: [Int: SyncedLyricLine] = [:]
    }
    /// 行级歌词里只有时间戳、没有文字的那些行的时间(升序,见 LRCParser.parseEndMarks)。逐字模式不用。
    private var baseEndMarks: [Int] = []
    /// 最后一句说完之后还有一段没有文字的内容(播客的片尾广告),到这一刻为止:当成虚拟的下一句,那一段跟间奏一样处理。
    /// 歌曲不给,最后一句照旧亮到曲终。
    private var silentUntilMs: Int?
    private var usingWords = false

    /// 内容匹配用的"歌词原文 → 译文/罗马音"字典。见 load() 里构建它
    /// 那一段的注释——解决的是逐字(YRC)算出来的行时间戳跟服务端整行 LRC(译文/罗马音
    /// 就是照这份 LRC 的时间戳生成的)对同一句词标的时间不一致、超出 nearestText 700ms
    /// 容差导致查不到译文的问题。查找时按内容优先,查不到才退回 nearestText 时间最近邻。
    private var trTextByPlainText: [String: String] = [:]
    private var romaTextByPlainText: [String: String] = [:]
    /// 同一句原文几次出现配的译文 / 罗马音不一样时,每次出现的(起点, 副行);查的时候取起点离这一行最近的那次。
    private var trVariantsByKey: [String: [SecondaryOccurrence]] = [:]
    private var romaVariantsByKey: [String: [SecondaryOccurrence]] = [:]
    /// 内容键查不到的行怎么就近兜底(不挂重复的 / 补漏),load 时按整首算好,见 `SecondaryLineFallback`。
    private var trFallback = SecondaryLineFallback()
    private var romaFallback = SecondaryLineFallback()

    /// 内容匹配 key:去掉**全部**空白(不止两端),含 NBSP(U+00A0)等 Unicode 空白变体——
    /// 不是只用 `.trimmingCharacters(in: .whitespaces)`。各家源在词组之间垫的空白字符
    /// 不统一(有的用 NBSP 标记换气停顿,有的用普通空格),`trimmingCharacters` 只削两端、
    /// 削不掉中间的差异,这里比较的是"是不是同一句唱词的内容",字词之间要不要留白纯粹是
    /// 排版习惯,不是内容的一部分。
    ///
    /// 再放宽到**只留字母和数字、统一小写**:标点符号(全角/半角括号等)同样是各家源的
    /// 排版细节,跟空白一样不该参与内容比对——引擎侧配对 LRC与YRC 行的
    /// normTimelineText 同样只留字母数字,这里跟它同一口径。大小写也折掉(同一句词一边
    /// "U're" 一边 "u're" 不该算两句)。只留字母数字后两句本来只差标点的词会撞同一个
    /// 键——那两句的译文本来就该一样,按 `contentDictionary` 的取法处理,不是问题。
    ///
    /// 纯 ASCII 的行直接按字节挑,结果一样:这个键每一行要算好几遍,几千行的英文转录逐个标量查字符集要在主线程上花掉一百多毫秒。
    public static func contentMatchKey(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return String(decoding: text.utf8.compactMap { b -> UInt8? in
                switch b {
                case 0x30...0x39, 0x61...0x7A: return b
                case 0x41...0x5A: return b + 0x20
                default: return nil
                }
            }, as: UTF8.self)
        }
        return String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    // 单曲歌词时间轴微调——毫秒,由 LyricsOffsetStore 按当前曲目 key 灌进来(见
    // LocalPlaybackSource 的 reloadCurrentLyrics())。正数=歌词整体提前
    // (显示得比原始时间戳更早),负数=延后,0=不校正。只在这里(匹配的最后一步)统一加
    // 到查询位置上,activeLine/upcomingLineText 的调用方(fastTick)完全不用关心
    // 这件事,换歌时只要换一次 offsetMs 就对新歌词生效。
    public var offsetMs: Int = 0

    /// 这份歌词**自己带的** `[offset:]`(LRC 格式标准的字段,见 `LRCParser.parseOffsetMs`),
    /// load() 时从内容里解析,用户碰不到。
    ///
    /// 跟 `offsetMs` **分开存**而不是加进去:那个是用户手调的值(全局/按播放器/单曲三层的
    /// 合成结果,由 LyricsOffsetStore 灌进来),这个是歌词内容的属性。混在一起的后果是换一份
    /// 歌词时旧的 LRC offset 会残留在用户那层里,而且用户在设置页看到的数字会莫名其妙多出
    /// 几百毫秒。分开之后还有一个实际好处:万一某个源的符号约定跟规范相反,用户用单曲微调
    /// 抵消掉即可,不需要我们去猜哪个源该取反。
    public private(set) var lrcOffsetMs: Int = 0

    /// 实际用于定位的总偏移。**所有**查询入口都必须用它,不能再直接用 `offsetMs`。
    public var effectiveOffsetMs: Int { offsetMs + lrcOffsetMs }

    /// 这份歌词带的空间音频版偏移(`LRCParser.SpatialAudioCue`),load() 时从内容里解析。引擎自己不加:
    /// 要不要用取决于播放器此刻放的是哪一版,由 LocalPlaybackSource 判断后并进 `offsetMs`。
    public private(set) var spatialAudioCue: LRCParser.SpatialAudioCue?

    /// 被署名过滤判掉的那些行里取出的作词 / 作曲者(`LyricSongwriters.names`),load() 时算好。完整歌词窗口
    /// 末尾的「创作者：…」在引擎没存 Apple 名单时用它。
    public private(set) var creditSongwriters: [String] = []

    // 署名/制作人员这类噪声行(作词/作曲/编曲/制作人等,常见于 LRC 开头几秒)在喂进
    // 同步引擎之前(而不是显示时)就剔除——这样歌曲刚开始播放、真歌词还没开始的那几秒
    // 会正确判定成"还没到第一句真歌词"(退回♪占位符,双行预览提前露出第一句真歌词),
    // 而不是把署名行当成一句正常歌词展示出来。
    //
    // 正则要覆盖三种写法,分别对应不同来源的实际格式:两字全称(作词/作曲等,网易云常见)、
    // 单字缩写(词/曲/编/唱/录/混/监,酷狗 KRC 数据常把"作曲"缩写成"曲："、"作词"缩写成
    // "词：",只认全称的正则会漏判)、以及"关键词 by："这种英文写法(可选的 `by`,酷狗 KRC
    // 混音版署名常见,比如"Arranged by："中间夹着"by"的写法要求关键词紧跟冒号的正则会
    // 漏判,导致整行十几个人名被当成一整行歌词展示,词数远超真实歌词,把悬浮窗的动态高度
    // ——见 LyricsOverlayWindowController.updateHeight——撑到远超正常高度)。
    //
    // 关键词可以**连写**(那个 `+`):「词曲：」这类两个角色词紧挨着也要认得出来,
    // 不能要求关键词紧跟冒号。下面那条结构化规则(shouldApplyStructuralCreditFilter)
    // 只在整份被职员表主导时才启用,单独几行署名的歌需要这条兜底。
    // 连写不会扩大误杀面:表里全是明确的角色名,连着出现只会更像署名行,不会更像歌词。
    //
    // 角色词之间允许夹**连接词**(和/与/及/、// /&),并允许"所有/全部"这类前缀量词。
    // 结构分两段:第一个角色词打底,后面每一节是"可选连接词 + 角色词",空白也当分隔
    // ("词 曲 编："仍然命中)。连接词后面必须再跟角色词才算数——"唱和："这种词后面没有
    // 角色词,回退到"唱"+冒号也对不上,不误杀。
    private static let creditLinePattern = try! NSRegularExpression(
        pattern: #"^(所有|全部|中文|英文|韩文|日文|粤语|中|英|韩|日)?\s*(唱片公司|发行公司|出品公司|专辑|翻译|作词|作曲|编曲|制作人|制作|监制|混音|录音|和声|吉他|贝斯|鼓|键盘|弦乐|乐器|编程|词|曲|编|唱|录|混|监|OP|SP|P\s*-\s*Line|C\s*-\s*Line|℗|©|lyrics|music|composed|produced|arranged|mixed|mastered|written)(\s*(和|与|及|、|/|&|＆)?\s*(唱片公司|发行公司|出品公司|专辑|翻译|作词|作曲|编曲|制作人|制作|监制|混音|录音|和声|吉他|贝斯|鼓|键盘|弦乐|乐器|编程|词|曲|编|唱|录|混|监|OP|SP|lyrics|music|composed|produced|arranged|mixed|mastered|written))*\s*(by\s*)?[:：]"#,
        options: [.caseInsensitive]
    )

    // 双字角色词表,给 matchesRoleWordCredit 用:标签的汉字部分(剔掉分隔符后 1~10 个汉字)包含任何一个双字角色词,就是职员表行。
    // "数字编辑"包含"编辑"、"母带处理"包含"母带"和"处理","XX编辑/XX制作/XX工程"这类组合词自动覆盖,不用逐词维护。
    //
    // 跟上面关键词表的分工:那张表管精确形态(单字缩写"词曲编"、拉丁"composed by"、连接词串),这张管组合词。只收双字词、
    // 不收单字,是精度的关键:对唱标签是歌手名("曲婉婷："),单字"曲"会误杀它,歌手名里嵌着完整双字角色词的概率可以忽略。
    private static let creditRoleWords: [String] = [
        "作词", "作曲", "编曲", "编辑", "编程", "制作", "监制", "混音", "母带", "处理",
        "录音", "录制", "和声", "吉他", "贝斯", "键盘", "弦乐", "乐器", "工程", "企划",
        "统筹", "发行", "出品", "演奏", "指挥", "后期", "音效", "版权", "鸣谢", "摄影",
        "设计", "封面",
        // 刻意**不收**「合唱」——对唱歌词里「合唱：」是分声部标记,后面跟的是真歌词,
        // 收了就是误杀(人名后接冒号也可能是对唱标签,不是署名,道理相同)。
        "演唱", "原唱", "翻唱",
        // 日文源的头部标注(収録/主題歌/片頭曲/片尾曲/挿入歌等)。本地缓存目前几乎全是
        // 华语、零样本命中,收这些词风险很低:它们做不了歌词句子,而且这条规则本来就要求
        // "标签全是汉字+紧跟冒号"。
        //
        // 只收**汉字**形态。假名(アニメ)进不来:matchesRoleWordCredit 要求标签
        // isIdeographic,片假名不满足。日文里更常见的「TVアニメ「XXX」オープニングテーマ」
        // 这种**不带冒号**的整行标注这里**没有覆盖**,本地零样本,不凭空猜。
        "収録", "収録", "主題", "片頭", "片尾", "挿入",
        // 简体对应写法(简繁互认由下面 matchesRoleWordCredit 里的 HanScript 兜,但
        // 「収」「挿」是日文新字体、不在简繁对照表里,仍要显式列)。
        "收录", "主题", "片头", "插入",
        // 同类工具的过滤表也收了这几个,同样是"带冒号才算"的安全形态。
        "歌手", "歌曲", "歌词",
        // 乐器/角色类标签。表里已有吉他/贝斯/键盘/弦乐/和声,这里补齐其余常见乐器——
        // 逐词枚举收敛不了,真正的通用解法是下面 matchesNameListCreditShape,这里
        // 只兜"整首只有一行署名"的场合(那条规则要求整份 ≥2 行才启用)。
        "钢琴", "箱琴", "笛子", "童声", "口琴", "二胡", "琵琶", "古筝", "长笛", "提琴",
        "唢呐", "手鼓", "打击", "合成", "采样", "编写", "小号", "萨克",
        // 刻意**不收**「主唱」「合作」:它们更可能被用作对唱/口白的说话人标签,
        // 交给 matchesNameListCreditShape 的整份闸去收更安全,单行关键词匹配容易误杀。
        "竖琴", "长号", "副唱", "和音", "三和",
        // 「著作」只在标签后紧跟冒号时才算(matchesRoleWordCredit 的门):真歌词里也会出现这两个字
        // (「自我执著作怪」),它没有冒号,selftest 里钉着这条反例。
        "著作", "推广",
        // 制作、宣发一侧的职务;「说唱」管「说唱词：」。「伴唱」刻意不收:它跟「男声 / 女声」一样是
        // `LyricDuet` 的声部标记,单独出现就按演唱者豁免。见 08 章决策 29。
        "合声", "人声", "剪辑", "厂牌", "感谢", "造型", "灯光", "宣发", "营销", "渠道", "说唱",
        // 「指导」「总监」「策划」「导演」这类词带冒号时几乎全是署名,不带冒号的多是真歌词
        // (如「进入你梦里 指导你演戏」)——正好被"标签后必须紧跟冒号"这道门分开。
        // 刻意**不收**「顾问」:它在本仓语料里只在真歌词中出现过(「当你的时尚顾问」),
        // 虽然没有冒号时进不了这条规则的门,但表里不该躺着一个只见于真歌词的词。
        // 这张表有**两个**消费点,加词时两边都要想:除了下面 matchesRoleWordCredit 的"标签含
        // 词 + 冒号"之外,englishCreditPattern 也把整张表 join 进正则当**可选中文前缀**
        // (「编曲 Arrangement by …」那条)——加「导演」同时也让「导演 Directed by X」这类
        // 走英文规则。所以"零误杀"必须用整份入口 creditLineDropDecisions 差分来证,不能只看冒号规则。
        // 全库差分时按 isNewline 切行——酷狗源里有 CRLF 数据,`split(separator: "\n")`
        // 会把整份当一行,验证加词零误杀时别用它切行。
        "指导", "总监", "策划", "导演",
        // 改编、填词、配唱这类制作署名和经纪、宣传、制片这类宣发 / 拍摄职务:同样靠冒号那道门生效,不带冒号的「改编」「宣传」是真歌词。见 08 章决策 72。
        "改编", "填词", "配唱", "监唱", "混缩", "原曲", "伴奏", "经纪", "经理", "宣传", "助理", "运营", "制片", "商务", "业务",
    ]

    /// 标签里允许出现的分隔符——一个人身兼两职时标签会写成"录音师/录音室"、"作词/作曲"、
    /// "混音&母带",中间的符号让"标签全是汉字"这条判定直接失败。把它们剔掉再判,而不是
    /// 放宽成"允许任意非汉字"(那会把英文场景标签也放进来)。
    private static let creditLabelSeparators = CharacterSet(charactersIn: "/／、&＆·・和与及,，")

    /// 标签尾巴上那段**英文对照**里出现的角色名。
    ///
    /// 只在"汉字头 + 拉丁尾"的双语标签里当第二判据用(见 matchesRoleWordCredit):汉字头是
    /// 「曲」「词」「鼓」这种单字时,表里那些双字词一个都够不着,而把单字加进 creditRoleWords
    /// 会把真歌词里的对白吃掉(「他：我不走」那一类)。
    /// 有英文对照在旁边,歧义就没了 —— 「曲 Composer：」不可能是对白。
    private static let englishRoleNounPattern = try! NSRegularExpression(
        pattern: #"\b(producers?|composers?|lyricists?|lyrics|arrang(?:er|ement|ed)|"#
            + #"engineers?|engineering|studios?|drums?|bass|guitars?|keyboards?|strings|"#
            + #"vocals?|chorus|programming|mixing|mixed|mastering|mastered|recording|recorded|"#
            + #"assistant|producti?on|publisher|label|orchestra|conductor|percussion|piano|"#
            + #"synth(?:esizer)?|sax(?:ophone)?|trumpet|violin|cello|harmonica|"#
            + #"photograph(?:y|er)|artwork|design(?:er)?|mv|director)\b"#,
        options: [.caseInsensitive]
    )

    /// 把双语标签拆成「汉字头」和「拉丁尾」。拆不出干净的两段时原样返回(拉丁尾为空),
    /// 让调用方走纯汉字那条路。
    ///
    /// 判据刻意收紧:拉丁尾只允许字母/空白/少量标点(不许出现数字、汉字),长度 ≤ 40 —— 它
    /// 应该是"Recording Studio""Background vocals by"这种角色名对照,不是一整句话。
    private static func splitBilingualLabel(_ label: String) -> (han: String, latin: String) {
        var han = ""
        var idx = label.startIndex
        while idx < label.endIndex {
            let ch = label[idx]
            let isHan = ch.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
            let isSep = ch.unicodeScalars.allSatisfy { creditLabelSeparators.contains($0) }
            guard isHan || isSep else { break }
            han.append(ch)
            idx = label.index(after: idx)
        }
        let tail = label[idx...].trimmingCharacters(in: .whitespaces)
        guard !han.isEmpty, !tail.isEmpty, tail.count <= 40 else { return (label, "") }
        // 两道守卫,都是拿真实歌词库量出来的(42880 行):
        //
        // 1. 标签里不许有括号。命中的反例是真歌词行「我们让彼此难过(SL:那些到底算是谁的错)
        //    都别争了」—— 第一个冒号落在行内注解 `(SL:` 里面,于是"冒号前"被当成标签,
        //    汉字头 7 个字、拉丁尾 "(SL" 全都符合形状。括号出现在冒号之前,几乎总意味着
        //    这个冒号属于某个行内注解,而不是标签分隔符。
        // 2. 拉丁尾必须以**字母**开头。同一件事的第二种说法,两条互相兜底。
        let brackets = CharacterSet(charactersIn: "()（）[]【】{}〔〕")
        guard !label.unicodeScalars.contains(where: { brackets.contains($0) }),
              tail.first?.isLetter == true
        else { return (label, "") }
        let allowed = CharacterSet.letters.union(.whitespaces)
            .union(CharacterSet(charactersIn: "&/.,'()-＆"))
        guard tail.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              tail.unicodeScalars.allSatisfy({ !$0.properties.isIdeographic })
        else { return (label, "") }
        return (han, tail)
    }

    /// 双语标签的免词表形状:汉字头 + 拉丁尾 + 冒号 + 值,不要求命中任何角色词表。乐器和职能名是开放集合(中提琴/竖琴/西塔琴/
    /// 二胡/古筝/特雷门……),两边词表都枚举不完(「西塔琴 Coral sitar: Jamie Wilson」西塔琴不在汉字表里、sitar 也不在英文表里)。
    ///
    /// 形状比词表松,必须配一道闸(见 strippingCreditLines 里的 bilingualHits):整份里至少 2 行是这个形状才生效。署名块从来
    /// 不会只有孤零零一行,万一真有一句歌词长成这样,它落单就不会被吃掉。
    public static func matchesBilingualCreditShape(_ text: String) -> Bool {
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = text[text.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return false }
        let (han, latin) = splitBilingualLabel(String(label))
        guard !latin.isEmpty else { return false }
        let core = han.components(separatedBy: creditLabelSeparators).joined()
        guard !core.isEmpty, (1...10).contains(core.count),
              core.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
        else { return false }
        // 说话人标签豁免走同一份名单(「男 Male:」这种对唱标注真实存在)。
        return !speakerLabels.contains(core)
    }

    /// 标签独占一行的双语署名:「录音室 Recording Studio：」冒号后为空,值换到了下一行。
    ///
    /// 冒号后为空的行别处一律不认(真歌词里「我对你说：」是语气停顿),所以这里只认**双语标签、
    /// 且英文半边本身就是角色名**(`englishRoleNounPattern`)的那一种 —— 纯中文标签哪怕含角色词
    /// (「我的制作人说：」)也不认。紧跟的值那一行由 `looksLikeCreditValueLine` 判,在
    /// `strippingCreditLines` 里连带删。
    public static func matchesLabelOnlyBilingualCredit(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last, last == ":" || last == "：" else { return false }
        let label = String(t.dropLast()).trimmingCharacters(in: .whitespaces)
        let (han, latin) = splitBilingualLabel(label)
        guard !latin.isEmpty else { return false }
        let core = han.components(separatedBy: creditLabelSeparators).joined()
        guard (1...10).contains(core.count),
              core.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              !speakerLabels.contains(core)
        else { return false }
        let range = NSRange(latin.startIndex..., in: latin)
        return englishRoleNounPattern.firstMatch(in: latin, range: range) != nil
    }

    /// 紧跟在「标签独占一行」后面的那一行像不像它的值:自己没有冒号(否则它是下一条署名,归别的
    /// 规则),且带名单的分隔符或括号注解(`Retro Records Studio (BJ)/Barzilay Studio (LA)`)。
    /// 两样都没有的多半是真歌词 —— 只删标签行,不连带它。
    static func looksLikeCreditValueLine(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(":"), !t.contains("：") else { return false }
        return t.contains(where: { "/／、,，&＆(（".contains($0) })
    }

    public static func matchesRoleWordCredit(_ text: String) -> Bool {
        // 分隔符里有「·」(U+00B7 中间点):部分 QQ 音乐 KRC 转出来的署名块不用冒号
        // 分隔标签和值,用的是「·」。只加在这条规则(冒号后面还要过角色词表这道关,误杀面
        // 跟冒号版本同一个量级),不加进 matchesBilingualCreditShape/matchesNameListCreditShape
        // 那两条**不查角色词表**的免词表规则——「·」在真歌词里(「爱·恨」这类风格化写法)
        // 出现的概率比冒号高得多,不能不加角色词锚点就跟着放宽。
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" || $0 == "·" }) else { return false }
        let label = text[text.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        // 冒号后必须有内容 —— 纯粹以冒号结尾的句子是真歌词里的语气停顿,不算。
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        // 「Rap词：」:拉丁前缀 + 单字「词」,下面按汉字判的路径只剩一个「词」,认不出来。
        if !rest.isEmpty, label.lowercased().filter({ !$0.isWhitespace }) == "rap词" { return true }
        // 「汉字角色词 + 英文对照」的双语标签(酷狗/QQ 的中文曲库很常见):
        // 「制作人 Producer：陶喆」「鼓 Drums：Ash Soan」。
        //
        // label 取的是冒号前的整段(如"制作人 Producer"),下面那条判定要求剔掉分隔符后
        // 全是汉字——拉丁字母一进来整条就会失败,所以先拆出汉字/拉丁两段分别处理。
        let (hanLabel, latinLabel) = splitBilingualLabel(String(label))
        // 长度按**剔掉分隔符之后**算:"录音师/录音室"有 7 个字符,但真正的标签内容是 6 个汉字。
        var core = hanLabel.components(separatedBy: creditLabelSeparators).joined()
        // 标签里混着拉丁字母/型号/括号时,只看**汉字那一部分**。
        // 语料里的漏网形态:「Protools编辑：…」(拉丁在前、汉字在后,splitBilingualLabel 只认
        // 汉字头+拉丁尾)、「键盘乐器 DX7 and synths：…」、「键盘乐器 Keyboards (Piano and
        // synth) by：…」。判据仍然落在汉字角色词上,不要求"标签必须全是汉字"。
        // 前提:标签的非汉字部分必须是字母/数字/空格/括号这类**标注性**内容,不能像句子
        // (否则「Oh 我说：」这种真歌词的标签会被放进来 —— 那种情况汉字部分也命不中角色词,
        // 双保险)。
        if !core.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) || core.isEmpty {
            let hanOnly = String(label).unicodeScalars
                .filter { $0.properties.isIdeographic }
                .map(Character.init)
            let nonHanOK = String(label).unicodeScalars.allSatisfy { u in
                u.properties.isIdeographic || CharacterSet.alphanumerics.contains(u)
                    || " ./&()（）'’-：:".unicodeScalars.contains(u)
            }
            if nonHanOK, !hanOnly.isEmpty { core = String(hanOnly) }
        }
        if !rest.isEmpty, latinLabel.isEmpty, matchesRoleWordListLabel(hanLabel) { return true }
        // 上限 10:放宽到 20 会撞既有断言「标签超过 8 字不像职员表」(长句子里嵌一个
        // 角色词就会被当署名)。真正的长标签(「中音萨克斯/次中音萨克斯/上低音萨克斯：」)
        // 交给 matchesNameListCreditShape —— 它有整份 ≥2 行的闸,放宽长度是安全的。
        // 纯拉丁标签也**不在这条管**(既有断言钉着分工),归 matchesLatinCreditPattern。
        guard !rest.isEmpty, (1...10).contains(core.count), !core.isEmpty,
              core.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
        else { return false }
        // 繁体标签(「作詞」「編曲」「主題歌」)不用在表里双写一份,转成孪生写法和归一写法再比一次就行(roleWordForms):把繁简两种写法
        // 都手工列进表,表长一倍还容易漏(有「作詞」也有「作词」,但「録音」就只有「录音」)。
        // 分隔符里有「和 / 与 / 及」,切完「和音」只剩「音」:不切的原标签也比一次。
        let unsplit = String(hanLabel.unicodeScalars.filter { $0.properties.isIdeographic }.map(Character.init))
        let forms = roleWordForms(core) + roleWordForms(unsplit)
        if creditRoleWords.contains(where: { word in forms.contains { $0.contains(word) } }) {
            return true
        }
        // 汉字头没命中,但旁边那段英文对照本身就是明确的角色名 —— 见 englishRoleNounPattern。
        guard !latinLabel.isEmpty else { return false }
        let range = NSRange(latinLabel.startIndex..., in: latinLabel)
        return englishRoleNounPattern.firstMatch(in: latinLabel, range: range) != nil
    }

    /// 一人身兼多职、标签用分隔符串成一长串(「制作人/编曲/混音/母带/其他乐器：」):整串超过
    /// `matchesRoleWordCredit` 的 10 字上限,但每段都是短标签。≥2 段、每段 1~6 个汉字、至少两段
    /// 各含一个角色词才认 —— 句子切不出这种形状。只认 `/ ／ 、 & ＆`,不认「和 / 与 / 及」。
    /// 见 08 章决策 49。
    private static func matchesRoleWordListLabel(_ hanLabel: String) -> Bool {
        let parts = hanLabel.components(separatedBy: CharacterSet(charactersIn: "/／、&＆"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2,
              parts.allSatisfy({ (1...6).contains($0.count) && $0.unicodeScalars.allSatisfy { $0.properties.isIdeographic } })
        else { return false }
        let roleParts = parts.filter { part in
            let forms = roleWordForms(part)
            return creditRoleWords.contains { word in forms.contains { $0.contains(word) } }
        }
        return roleParts.count >= 2
    }

    /// 「这个行首标签本身像不像职员表里的角色名」—— `matchesRoleWordCredit` 的**只看标签**版。
    ///
    /// 存在的理由:`LyricDuet.plausibleSpeakerName` 要否决长得像角色名的说话人标签,而它手上
    /// 只有标签、没有冒号后面那段内容;`matchesRoleWordCredit` 要求「标签 + 冒号 + 非空内容」
    /// 三件齐全(冒号后什么都没有的是真歌词里的语气停顿),直接拿光秃秃一个标签去问恒为 false。
    /// 拼一段占位内容再问,判据就跟过滤那边逐字同源,不必另写一份词表。
    public static func labelLooksLikeCreditRole(_ label: String) -> Bool {
        matchesRoleWordCredit(label + "：" + creditRoleLabelProbeRest)
    }

    /// 只为凑满上面那道「冒号后必须有内容」。内容本身不参与判定 —— `matchesRoleWordCredit`
    /// 看的是冒号**左边**。
    private static let creditRoleLabelProbeRest = "某某"

    /// 纯英文的职员表行,**没有冒号**那一类("Mixed by X" / "Produced by X" / "Recorded
    /// at Y"这类习惯写法)。
    ///
    /// 收窄到不误杀真歌词:必须**整行以角色词开头**(不是出现在句中),角色词后面必须紧跟
    /// by 或 at,再后面必须还有内容。英文歌词里"written by"之类出现在行首、且后面跟人名的
    /// 概率极低;而真出现在句中的("a song written by fate")不会被这条吃掉。
    ///
    /// 可选的中文角色词前缀(复用 creditRoleWords,不新开一张表):署名行有时
    /// 前面缀着中文角色词(如"编曲 Arrangement by …"),不是纯英文起句,`^\s*` 之后直接
    /// 要求英文角色词的话汉字字符会把锚点卡死。真歌词不可能以这些角色词起句、紧接着又跟
    /// 一个英文角色词+by,加上可选前缀不扩大误杀面。
    ///
    /// `arranged|arrangement` 两种都收:「Arrangement by X」是名词形态的署名
    /// 写法,跟已有的「Arranged by X」动词形态并存。
    ///
    /// 中文前缀后面接的 `\p{Han}{0,4}`:creditRoleWords 只收了词根(「制作」),没有单独收
    /// 「制作人」这个复合词,alternation 精确命中「制作」2 个字后剩下的「人」会卡在紧跟着
    /// 要求的 `\s*` 前面导致整条 regex 失配。matchesRoleWordCredit 那边靠 `contains` 语义
    /// 天然免疫这个问题,这里放过最多 4 个额外汉字来兜——上限参考
    /// matchesRoleWordCredit 里"标签超过 8 字不像职员表"同一个量级的克制,不放到没有上限。
    private static let englishCreditPattern = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:\#(creditRoleWords.joined(separator: "|")))\p{Han}{0,4}\s*)?(mixed|mastered|produced|written|composed|arranged|arrangement|recorded|engineered|performed|lyrics|music|vocals?|guitars?|bass|drums|keyboards?|strings|programming|artwork|photography|design)\b[^\n]{0,20}?\s+(by|at)\s+\S"#,
        options: [.caseInsensitive]
    )

    public static func matchesEnglishCredit(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return englishCreditPattern.firstMatch(in: text, range: range) != nil
    }

    // 结构化署名规则:认"短汉字标签 + 冒号 + 内容"这个形状,不逐词维护(角色名的取值空间枚举法堵不完:指挥/混音师/贝斯/
    // 中提琴/母带工程师/和声编写……),跟引擎侧的 genericHanCreditLineRe(match.go)是同一条规则。1~8 个汉字紧跟冒号,大概率
    // 就是"角色:姓名"的职员表格式,真正在唱的歌词句子极少长这个样子。只在整份被职员表主导时启用,见
    // shouldApplyStructuralCreditFilter。
    //
    // 三个收窄,都是为了不误杀真歌词:
    // ① 只认汉字标签(不含数字/字母),避免误伤"1、2、3:"这类编号或英文场景标签;
    // ② 上限 8 个汉字,再长就不像标签了;
    // ③ 冒号后必须有非空白内容(\S),纯粹以冒号结尾的句子(真歌词里的语气停顿)不算。
    //
    // 别照抄 `^.{1,20}\s*[:：]\s*.+` 那种宽松写法:`.` 能匹配任何字符,会把"他说:我不走"这类正常带冒号的歌词整行吃掉。
    private static let genericHanCreditLinePattern = try! NSRegularExpression(
        pattern: #"^\p{Han}{1,8}\s*[:：]\s*\S"#
    )

    // 拉丁字母标签的职员表行(「Guitar：秋山浩徳」「Keyboards Programming：河野圭」
    // 这类)。上面那张关键词表只收了中文角色名和少数几个英文词,覆盖不到。
    //
    // 判据不是"英文角色名"的枚举(枚举收敛不了,见 genericHanCreditLinePattern 那段),
    // 而是**全角冒号**这个形状:这类署名块来自中日文歌词源,标签用拉丁字母、冒号却是全角
    // 的「：」。英文歌词里出现全角冒号几乎不可能,所以这一条几乎没有误杀空间。
    //
    // 半角冒号只在**冒号后面跟着中日文**时才认 —— 同样是"中日文源的署名块"这个信号,
    // 而英文歌词里的冒号("I said: let's go")后面不会跟汉字/假名。单靠半角冒号 + 拉丁
    // 标签是不敢删的:"Verse 1: ..." 这类真会出现在歌词里。标签长度上限 40。
    private static let latinCreditFullWidthPattern = try! NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9 .&/'’()\-]{0,40}：\s*\S"#
    )
    // 半角那条:CJK 不必紧跟在冒号后的第一个词里 —— ℗/© 版权行常见的形态是数字年份紧跟
    // 冒号、汉字标签隔了一段距离才出现(如「P - Line: 2016 北京…」),不能要求紧跟。
    private static let latinCreditHalfWidthPattern = try! NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9 .&/'’()\-]{0,40}:[^\p{Han}\p{Hiragana}\p{Katakana}]{0,24}[\p{Han}\p{Hiragana}\p{Katakana}]"#
    )

    /// 英文里人名 / 团体名不会用到的词,给 latinCreditRestLooksLikeSentence 判"右边是句子"用,跟 nonNameChars 同一个思路的
    /// 拉丁版。不收 the/and/of/a/at/by/for/in/on/with:它们大量出现在真实署名里(`SOYEON of (G)I-DLE`、
    /// `The Hong Kong Children's Choir`、`Additional Vocal Production by`),收了就把真署名放过去。只收代词/系动词/否定/常见谓语。
    private static let nonNameWordsLatin: Set<String> = [
        "i", "im", "i'm", "you", "you're", "youre", "we", "we're", "he", "she", "they",
        "me", "my", "your", "our", "am", "is", "are", "was", "were", "be", "been",
        "do", "dont", "don't", "doesnt", "doesn't", "did", "can", "cant", "can't",
        "will", "wont", "won't", "not", "never", "gonna", "wanna", "gotta",
        "love", "know", "feel", "need", "want", "say", "said", "tell", "come",
        "go", "going", "gone", "let", "lets", "let's", "get", "got", "make", "made",
        "why", "how", "when", "where", "what", "who", "yeah", "oh", "ooh",
    ]

    /// 冒号右边像不像"一句话"(而不是一串名字),给拉丁标签那条规则当否决闸:拉丁字母的说话人标签长得跟拉丁角色名
    /// 一模一样(「Rain：给我大声地说我爱你」「S:只会让我不小心」「Rap:欢迎来到我的房间」),只看"拉丁标签 + 冒号"
    /// 会把真歌词整行删掉。命中任一即认为是句子、放它过去:
    ///  - 含中文虚词(nonNameChars)或英文里名字不会用到的词(nonNameWordsLatin);
    ///  - 含谚文且至少两个空格 —— 韩文人名是 2~4 个字连写,不会带两个空格;
    ///  - 以句末标点收尾(。！？…)。
    /// 「Guitar：秋山浩徳」「Written by：Prince」「Choir：The Hong Kong Children's Choir」「P/C：2020 Riot Games」
    /// 这些右边是干净的人名/团体名,照旧判成署名。见 08 章「署名行过滤」的全库语料回归。
    static func latinCreditRestLooksLikeSentence(_ rest: String) -> Bool {
        if rest.contains(where: { nonNameChars.contains($0) }) { return true }
        // 英文句子:按**空白**切词,再剥掉词首尾的标点,比整词。
        //
        // 不能按"所有非字母数字"切:「(G)I-DLE/Bea Miller/Wolftyla」那样会切出一个孤立的
        // "i",而 "i" 是停用词 —— 于是真署名被当成句子放过去(语料里
        // 「合作艺人：(G)I-DLE/…」「主唱：SOYEON of (G)I-DLE/…」正是这么漏的)。
        let punct = CharacterSet(charactersIn: "()[]{}'’\"“”,.!?;:/&-_~…")
        let words = rest.lowercased()
            .components(separatedBy: .whitespaces)
            .map { $0.trimmingCharacters(in: punct) }
            .filter { !$0.isEmpty }
        if words.contains(where: { nonNameWordsLatin.contains($0) }) { return true }
        if rest.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }),
           rest.filter({ $0 == " " }).count >= 2 { return true }
        if let last = rest.last, "，。！？!?…；;".contains(last) { return true }
        return false
    }

    /// 国际标准录音码(ISRC)那一行。
    ///
    /// 形如 `ISRC TWB870211301` / `ISRC: TW-B87-02-11301`。它**没有冒号也没有角色词**,
    /// 上面那一整排以"角色+冒号"为形状的规则一条都够不着;结构性过滤同样够不着(它要冒号)。
    /// 判据是 ISRC 这个词 + 它固定的 12 位编码形状(2 位国家码 + 3 位登记者 + 2 位年份 +
    /// 5 位序号),歌词里不可能出现,所以不设否决闸。
    private static let isrcPattern = try! NSRegularExpression(
        pattern: #"^ISRC[\s:：-]*[A-Za-z]{2}[-\s]?[A-Za-z0-9]{3}[-\s]?\d{2}[-\s]?\d{5}\b"#,
        options: [.caseInsensitive]
    )

    /// 不带 ISRC 这个词、整行只有编码的写法(`TWV451500005`、`TW-EW7-20-01006`)。少了这个词作佐证,
    /// 形状收紧:整行只有这一串(调用方先去掉首尾空白)、字母只认大写、分段只认连字符。见 08 章决策 51。
    private static let bareISRCPattern = try! NSRegularExpression(
        pattern: #"^[A-Z]{2}-?[A-Z0-9]{3}-?\d{2}-?\d{5}$"#)

    /// 「英文角色名 : 拉丁人名」——半角冒号、而且冒号右边**没有**中日文的那一档署名行。
    ///
    /// 为什么现有两条拉丁规则都够不着:全角那条要求冒号是「：」;半角那条要求冒号右边出现
    /// 中日文(`latinCreditHalfWidthPattern`)——那个要求是**故意**的,它的注释写着"单靠
    /// 半角冒号 + 拉丁标签是不敢删的:`Verse 1: ...` 这类真会出现在歌词里"。同一份歌词里
    /// `Executive Producer : 林暐哲` 被删掉、`Publisher : Sam Duann` 留下来,差别就在这儿。
    ///
    /// 所以这一条**不放宽形状,只收窄标签**:标签必须落在一张"绝不会当段落标记用"的英文
    /// 角色名白名单里。
    ///
    /// 白名单**刻意不收** chorus / verse / bridge / intro / outro / hook / rap / refrain
    /// ——那几个正是段落标记,后面跟的是真歌词,收了就是成片误杀。乐器与声部名(guitar / vocals /
    /// drums / bass / piano…)不进这张白名单:它们只在标签**整个**由角色词组成时才认,见
    /// `matchesLatinRoleWordLabel`。
    private static let latinRoleColonPattern = try! NSRegularExpression(
        pattern: #"^(?:executive\s+|assistant\s+|co-)?"#
            + #"(producers?|production|publishers?|labels?|composers?|lyricists?|"#
            + #"arrang(?:er|ement|ed)|engineers?|engineering|studios?|"#
            + #"mixing|mixed|mastering|mastered|recording|recorded|"#
            + #"orchestra|conductor|photograph(?:y|er)|artwork|design(?:er)?|director)"#
            + #"\s*:\s*\S"#,
        options: [.caseInsensitive]
    )

    /// 标签**整个**由英文角色词组成 + 冒号 + 右边非空(`Vocals: Harry Styles`、
    /// `Drum Programming: Kid Harpoon`、`Lead & Background Vocals : Michael Jackson`)。
    ///
    /// 标签里**每一个词**都必须在下面两张表里,且至少有一个核心词。段落标记(chorus / verse /
    /// bridge / intro / outro / hook / rap / refrain)和人名都不在表里,天然放过;`solo`、`fx`
    /// 这类单独做标签有歧义的只收在修饰词表里,不能单独成立。只判形状,右边像不像一句话由
    /// `matchesLatinCreditPattern` 统一否决。
    private static let latinRoleCoreWords: Set<String> = [
        "vocal", "vocals", "vox", "guitar", "guitars", "bass", "drum", "drums", "keyboard", "keyboards", "keys",
        "synth", "synths", "synthesizer", "synthesizers", "piano", "percussion", "programming",
        "strings", "horns", "brass", "organ", "engineer", "engineers", "mixing", "mastering",
        "recording", "editing", "production", "producer", "producers", "arrangement", "arranger",
        "arrangers", "cello", "violin", "violins", "viola", "flute", "trumpet", "trombone", "saxophone",
        "sax", "clarinet", "harp", "harmonica", "whistle", "glockenspiel", "ukulele", "banjo", "mandolin",
        "accordion", "loop", "loops", "handclaps", "claps",
        "recorded", "mixed", "mix", "mastered", "engineered", "edited", "produced", "written", "writer", "writers",
        "composed", "arranged", "programmed", "performed",
        "title", "album", "singer", "artist",
        "conducted", "conductor", "orchestrated", "orchestration", "orchestrator", "coordination", "coordinator",
        "arrangements", "choir", "choirs", "whistling", "bells", "wurli", "saxophones", "instrument", "instruments",
        "mellotron",
    ]
    private static let latinRoleModifierWords: Set<String> = [
        "lead", "background", "backing", "additional", "rhythm", "electric", "acoustic", "upright",
        "digital", "audio", "computer", "solo", "fx", "noise", "assistant", "executive", "co", "by", "slide",
        "for", "in", "dolby", "atmos", "original", "song", "songs",
        "string", "orchestral", "rhodes", "moog", "pad", "nylon", "grand", "pump", "tubular", "beat", "hand",
        "studio", "studios", "ep", "lap", "steel", "program", "bv", "tweaks", "live",
    ]

    public static func matchesLatinRoleWordLabel(_ text: String) -> Bool {
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return !rest.isEmpty && isLatinRoleWordLabel(text[..<colon].trimmingCharacters(in: .whitespaces))
    }

    /// 标签每个词都在 `latinRoleCoreWords` / `latinRoleModifierWords` 里、且至少一个核心词。
    /// 冒号版(`matchesLatinRoleWordLabel`)、by 版(`matchesLatinRoleWordByCredit`)和
    /// `LyricDuet.plausibleSpeakerName` 共用。长度上限只防病态输入,精度靠逐词查表。
    static func isLatinRoleWordLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 120,
              label.allSatisfy({ ($0.isASCII && $0.isLetter) || " &/,-".contains($0) })
        else { return false }
        let words = label.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: " &/,-"))
            .filter { !$0.isEmpty && $0 != "and" }
        return !words.isEmpty
            && words.allSatisfy { latinRoleCoreWords.contains($0) || latinRoleModifierWords.contains($0) }
            && words.contains { latinRoleCoreWords.contains($0) }
    }

    private static let latinByPattern = try! NSRegularExpression(pattern: #"\s+by\s+"#, options: [.caseInsensitive])

    /// 没有冒号的「英文角色词标签 + by + 名字」(`Strings Arranged & Conducted by 陈珀`、`Mastering by Alex Psaroudakis`、
    /// `Beat Programming, Synthesizers, Hand Percussion and Drums by James McAlister`)。
    ///
    /// 标签按第一个 by 切,判词跟冒号版同一套(`isLatinRoleWordLabel`),不限起头词、不限长度;`matchesEnglishCredit`
    /// 只认那几个起头词、到 by 不超过 20 个字符。by 右边必须以大写字母或非拉丁字符起头(名字),
    /// 再过 `latinCreditRestLooksLikeSentence`:「Piano by the window」这类小写起头的介词短语不认。
    /// 标签是一件乐器、by 是介词的句子(`Bells By The River`、`Loop by Loop`)由 `latinByReadsAsPhrase` 放过。
    /// 过否决闸前先剥掉括注:地名缩写「(Portland, ME)」「(Cincinnati, OH)」会撞上停用词 me / oh。见 08 章决策 77。
    public static func matchesLatinRoleWordByCredit(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        let r = NSRange(t.startIndex..., in: t)
        guard let m = latinByPattern.firstMatch(in: t, range: r),
              let byRange = Range(m.range, in: t) else { return false }
        let rest = t[byRange.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let first = rest.first, !(first.isASCII && first.isLowercase),
              isLatinRoleWordLabel(String(t[..<byRange.lowerBound])),
              !latinByReadsAsPhrase(label: String(t[..<byRange.lowerBound]), rest: rest)
        else { return false }
        let unparenthesized = latinParenPattern.stringByReplacingMatches(
            in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: " ")
        return !latinCreditRestLooksLikeSentence(unparenthesized.trimmingCharacters(in: .whitespaces))
    }

    /// 能出现在歌词句子里、后面跟 by 当介词用的乐器 / 人物名词。不收 guitar / bass(`Guitar by The Edge` 是真署名)
    /// 和动作词(`Written by The Weeknd`、`Mastering by The Lodge`)。
    private static let latinPhraseNouns: Set<String> = [
        "bells", "strings", "horns", "keys", "drum", "drums", "piano", "organ", "harp", "violin", "violins", "flute",
        "trumpet", "whistle", "loop", "loops", "claps", "handclaps", "choir", "singer", "artist",
    ]
    private static let latinPossessives: Set<String> = ["my", "your", "our", "his", "her", "their", "its"]

    /// 「标签 by 右边」读起来是一句话而不是署名。只管标签是一个词的:
    /// - by 两边是同一个词(「Loop by Loop」);
    /// - 标签是 `latinPhraseNouns` 里的名词,右边以物主词起头(「Piano By My Window」),或者正好是冠词加一个词
    ///   (「Bells By The River」)。冠词后面不止一个词的照旧当署名:「Horns by The Memphis Horns」。见 08 章决策 79。
    static func latinByReadsAsPhrase(label: String, rest: String) -> Bool {
        let noun = label.trimmingCharacters(in: .whitespaces).lowercased()
        let words = rest.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        guard !noun.contains(" "), let first = words.first else { return false }
        if words == [noun] { return true }
        guard latinPhraseNouns.contains(noun) else { return false }
        return latinPossessives.contains(first) || (["the", "a", "an"].contains(first) && words.count == 2)
    }

    private static let latinParenPattern = try! NSRegularExpression(pattern: #"[(（][^()（）]*[)）]"#)

    private static func matchesLatinCreditPattern(_ text: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        let shapeHit = latinCreditFullWidthPattern.firstMatch(in: text, range: r) != nil
            || latinCreditHalfWidthPattern.firstMatch(in: text, range: r) != nil
            // 白名单角色名 + 半角冒号 + 拉丁人名(见 latinRoleColonPattern)。
            // 它跟上面两条共用下面那道"右边像不像一句话"的否决闸。
            || latinRoleColonPattern.firstMatch(in: text, range: r) != nil
            || matchesLatinRoleWordLabel(text)
        guard shapeHit else { return false }
        // 形状命中之后再看右边像不像一句话 —— 见 latinCreditRestLooksLikeSentence。
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        var rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let roleLabel = matchesLatinRoleWordLabel(text)
        // 白名单角色标签后面是名单,行尾偶尔多带一个逗号(「Dale Becker，」),不算句子收尾。
        if roleLabel { rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "，, ")) }
        // 白名单角色标签(Bass / Background Vocals by / Recorded by)+ 全角冒号:全角冒号只出自中日文源的署名块,
        // 右边是名单。这时只按虚词和句末标点否决,不按英文停用词、韩文空格 —— 人名里的
        // 「Cass Love」、韩文名字「원호/이난 (ENAN)」、录音室「김광민 @ 개나리싸운드」会被那两道闸当成句子。
        if text[colon] == "：", roleLabel {
            let sentenceEnd = rest.last.map { "，。！？!?…；;".contains($0) } ?? false
            return !rest.contains(where: { nonNameChars.contains($0) }) && !sentenceEnd
        }
        return !latinCreditRestLooksLikeSentence(rest)
    }

    /// 歌词文件开头那行「曲名 - 歌手」抬头。它没有冒号,上面所有规则都够不着,但它同样
    /// 不是歌词 —— 用户看到的第一句就是它。
    ///
    /// 判据要求这一行**同时**含曲名和歌手名,而且必须是正文第一行。只看曲名是不行的:
    /// 很多歌的第一句歌词本来就是歌名(「First Love」)。歌手名对不上(抬头用罗马字而我们
    /// 记的是日文名)时宁可不删。
    public static func looksLikeHeaderLine(_ text: String, trackTitle: String, trackArtist: String) -> Bool {
        guard !trackTitle.isEmpty, !trackArtist.isEmpty else { return false }
        func norm(_ s: String) -> String { headerKey(s) }
        // 抬头写的常是**裸曲名**,而本地标签带着 "(Remastered 2014)" 这类后缀 —— 两边直接
        // 比会对不上(就栽在这儿,抬头一行没删掉)。去掉括号段再比一次。
        func stripBrackets(_ s: String) -> String {
            var out = "", depth = 0
            for c in s {
                if c == "(" || c == "[" || c == "（" || c == "［" { depth += 1 }
                else if c == ")" || c == "]" || c == "）" || c == "］" { depth = max(0, depth - 1) }
                else if depth == 0 { out.append(c) }
            }
            return out
        }
        // 判据是形状 + 等值,不是"歌名出现在行内":整行必须能切成两段,一段(去掉括号后)正好等于歌名、另一段含歌手名。
        //
        // 别写成"任一个歌名段出现在行内即可":真歌词里可能同时出现歌名和歌手名(「新的经典 蛋堡 x Jabberloop」是蛋堡
        // 《经典!》的歌词,selftest 钉着),展示过滤误杀一行就是静默吞掉一句真歌词。等值判定下真歌词天然不成立(句子里总有
        // 别的词),而抬头这个格式本身就是「歌名 - 歌手」两段结构。代价是少数写法抓不到(歌名里自带多个连字符、或者压根没有
        // 分隔符的抬头),那是刻意的:宁可漏治,不可删空。
        let titles = Set(headerTitleForms(trackTitle).map(norm)).subtracting([""])
        let artists = headerMatchVariants(of: trackArtist).map(norm).filter { !$0.isEmpty }
        // 「翻唱者 - 原唱《歌名》」:书名号里等于歌名、书名号外含歌手。
        if let open = text.firstIndex(of: "《"), let close = text[open...].firstIndex(of: "》") {
            let inside = norm(String(text[text.index(after: open)..<close]))
            let outside = norm(String(text[..<open]) + String(text[text.index(after: close)...]))
            if titles.contains(inside), artists.contains(where: { outside.contains($0) }) { return true }
        }
        // 一段里还能再拆出来的歌名写法:括号里的(「가위바위보 (Rock Paper Scissors)」,本地记的是英文名)、
        // 按字形切开的(「日出君 Sunrise again」,本地记的是中文名)。只跟**完整**歌名比
        // (`fullTitles`,不含歌名按字形切出的段):两边都切段再比,只要共有一段(「再会吧」)就算,太松。
        let fullTitles = Set([trackTitle, stripBracketsForHeaderMatch(trackTitle)]
            .flatMap { [$0, HanScript.sibling($0)].compactMap { $0 } }.map(norm)).subtracting([""])
        func extraTitleForms(_ side: String) -> [String] {
            var out = scriptRuns(stripBracketsForHeaderMatch(side))
            var depth = 0, inner = ""
            for c in side {
                if "(（[［".contains(c) { depth += 1; if depth == 1 { inner = "" }; continue }
                if ")）]］".contains(c) { if depth == 1 { out.append(inner) }; depth = max(0, depth - 1); continue }
                if depth > 0 { inner.append(c) }
            }
            return out.map(norm).filter { !$0.isEmpty }
        }
        for (lhs, rhs) in headerSplitCandidates(text) {
            // 歌名侧要去括号后等值(抬头写裸歌名,本地标签常带 "(Remastered)" 后缀);歌手侧只做 contains,而且用原文不去括号:
            // 抬头里歌手名经常就写在括号里(「First Love - 宇多田光 (宇多田ヒカル)」,本地标签记的是括号里那个写法),selftest 钉着。
            let leftTitle = norm(stripBracketsForHeaderMatch(lhs))
            let rightTitle = norm(stripBracketsForHeaderMatch(rhs))
            let leftRaw = norm(lhs), rightRaw = norm(rhs)
            guard !leftRaw.isEmpty, !rightRaw.isEmpty else { continue }
            // 歌名侧去括号、不去括号各比一次:反过来的情形也有 —— 抬头把歌名的一部分写进括号
            // (「达尔文 II (进化版)」配本地「达尔文 II 进化版」)。
            let leftIsTitle = titles.contains(leftTitle) || titles.contains(leftRaw)
                || extraTitleForms(lhs).contains(where: fullTitles.contains)
            let rightIsTitle = titles.contains(rightTitle) || titles.contains(rightRaw)
                || extraTitleForms(rhs).contains(where: fullTitles.contains)
            // 两种摆法都有:「歌名 - 歌手」和「歌手 - 歌名」。
            if leftIsTitle, artists.contains(where: { rightRaw.contains($0) }) { return true }
            if rightIsTitle, artists.contains(where: { leftRaw.contains($0) }) { return true }
        }
        return false
    }

    /// 带标签的抬头(「Artist: Queen」「Songs Title：teach me」):标签后的值**等于**歌名的某种写法,
    /// 或**含**歌手名的某种写法。值可以是任意词,不能交给署名规则的"右边像不像句子"那道闸判,
    /// 所以按歌名 / 歌手等值来认;只在开头那段署名里用(见 strippingCreditLines)。
    static func looksLikeLabeledHeaderLine(_ text: String, trackTitle: String, trackArtist: String) -> Bool {
        guard !trackTitle.isEmpty, !trackArtist.isEmpty else { return false }
        func norm(_ s: String) -> String { headerKey(s) }
        // 歌名、歌手两个标签写在同一行、标签后面可以没有冒号(「歌曲名 X 歌手名 Y」):歌名等值或歌手对得上一个就算。
        // 见 08 章决策 55。
        let r = NSRange(text.startIndex..., in: text)
        if let m = pairedHeaderLabelPattern.firstMatch(in: text, range: r),
           let t = Range(m.range(at: 1), in: text), let a = Range(m.range(at: 2), in: text) {
            let titles = Set(headerTitleForms(trackTitle).map(norm)).subtracting([""])
            let value = String(text[t])
            return titles.contains(norm(value)) || titles.contains(norm(stripBracketsForHeaderMatch(value)))
                || headerMatchVariants(of: trackArtist).map(norm).filter { !$0.isEmpty }
                    .contains { norm(String(text[a])).contains($0) }
        }
        // 两个标签各占一行、同样可以没有冒号(洛雪、咪咕:「歌曲名 天天」「歌手名 陶喆」,起点相同、过滤完才并成一行,
        // 所以得逐行认)。认法同上:歌名等值、歌手对得上。见 08 章决策 56。
        if let m = singleHeaderLabelPattern.firstMatch(in: text, range: r),
           let l = Range(m.range(at: 1), in: text), let v = Range(m.range(at: 2), in: text) {
            let value = String(text[v])
            if text[l].hasPrefix("歌手") {
                return headerMatchVariants(of: trackArtist).map(norm).filter { !$0.isEmpty }
                    .contains { norm(value).contains($0) }
            }
            let titles = Set(headerTitleForms(trackTitle).map(norm)).subtracting([""])
            return titles.contains(norm(value)) || titles.contains(norm(stripBracketsForHeaderMatch(value)))
        }
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = norm(String(text[..<colon]))
        let value = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !norm(value).isEmpty else { return false }
        switch label {
        case "title", "songtitle", "songstitle":
            let titles = Set(headerTitleForms(trackTitle).map(norm)).subtracting([""])
            return titles.contains(norm(value)) || titles.contains(norm(stripBracketsForHeaderMatch(value)))
        case "artist", "artists":
            return headerMatchVariants(of: trackArtist).map(norm).filter { !$0.isEmpty }
                .contains { norm(value).contains($0) }
        default:
            return false
        }
    }

    private static let pairedHeaderLabelPattern = try! NSRegularExpression(
        pattern: #"^(?:歌曲名|歌名)[\s:：]+(.+?)[\s,，]+(?:歌手名|歌手)[\s:：]+(.+)$"#
    )

    private static let singleHeaderLabelPattern = try! NSRegularExpression(
        pattern: #"^(歌曲名|歌名|歌手名|歌手)[\s:：]+(.+)$"#
    )

    /// 抬头里的歌名 / 歌手除了播放器报的,还认这份歌词自己的 `[ti:]` / `[ar:]`(`LRCParser.headerTags`):抬头是歌词源按
    /// 自己的写法写的,播放器报的常是另一种语种或写法(罗马字对假名)。播放器的和标签的两两搭配逐一判,任一成立就算;
    /// 判据本身(形状、等值、长度下限)一条没放宽。Go 侧 lyricheader.go 的 looksLikeLyricHeaderLineTagged 同一个做法。
    static func looksLikeHeaderLine(_ text: String, trackTitle: String, trackArtist: String,
                                    tags: LRCParser.HeaderTags) -> Bool {
        headerIdentities(trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
            .contains { looksLikeHeaderLine(text, trackTitle: $0.title, trackArtist: $0.artist) }
    }

    /// 带标签的抬头(`looksLikeLabeledHeaderLine`),歌名 / 歌手同上两两搭配。
    static func looksLikeLabeledHeaderLine(_ text: String, trackTitle: String, trackArtist: String,
                                           tags: LRCParser.HeaderTags) -> Bool {
        headerIdentities(trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
            .contains { looksLikeLabeledHeaderLine(text, trackTitle: $0.title, trackArtist: $0.artist) }
    }

    /// 播放器报的和歌词标签里的歌名、歌手两两搭配,再加上这首歌别的写法(`tags.aliases`,成组用、不跟别的搭配:同曲条目里
    /// 「方大同 - 诗人的情人」认得出 Amazon 报「Khalil Fong - The Poet's Lover」那条的中文抬头);空的、重复的不算。判据本身
    /// (形状、等值、长度下限)不因为多几组候选放宽。
    private static func headerIdentities(trackTitle: String, trackArtist: String,
                                         tags: LRCParser.HeaderTags) -> [(title: String, artist: String)] {
        var out: [(title: String, artist: String)] = []
        func add(_ title: String, _ artist: String) {
            guard !title.isEmpty, !artist.isEmpty, !out.contains(where: { $0.title == title && $0.artist == artist }) else { return }
            out.append((title, artist))
        }
        for title in [trackTitle, tags.title] {
            for artist in [trackArtist, tags.artist] { add(title, artist) }
        }
        for alias in tags.aliases { add(alias.title, alias.artist) }
        return out
    }

    /// 署名判定之前把等价写法换成同一种,只用于判定、不改显示:同形异码字换回标准字
    /// (`HanCompatibility`)、冒号的竖排 / 小号变体换成「：」、全角拉丁字母与数字换成半角(「ＯＰ：」)。
    static func creditProbeText(_ text: String) -> String {
        let han = HanCompatibility.normalized(text)
        func mapped(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
            switch scalar.value {
            case 0xFE13, 0xFE30, 0xFE55: return "："
            case 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return Unicode.Scalar(scalar.value - 0xFEE0)
            default: return nil
            }
        }
        guard han.unicodeScalars.contains(where: { mapped($0) != nil }) else { return han }
        var out = String.UnicodeScalarView()
        for scalar in han.unicodeScalars { out.append(mapped(scalar) ?? scalar) }
        return String(out)
    }

    /// 把一行切成"抬头的两段"的所有候选切法。
    ///
    /// 先试**带空格的** " - "(抬头最常见的写法,另有 " – " " — " " － " 和「——」),这样
    /// 「W-H-Y - 王力宏」这种歌名自带连字符的也能正确切开;出现多处时每个分隔处各切一次。
    /// 带空格的都没有时,退回"整行只有一个裸连字符"的情形(「陳柏宇-最後的擁抱」)。
    /// 引擎 `lyricheader.go` 有逐条镜像,改一边必须同步改另一边。
    private static func headerSplitCandidates(_ text: String) -> [(String, String)] {
        for sep in [" - ", " – ", " — ", " － ", "——"] {
            let parts = text.components(separatedBy: sep)
            if parts.count == 2 { return [(parts[0], parts[1])] }
            // 歌名自己带分隔符(「月を見ていた - Moongazing - 米津玄師」):每个分隔处都切一次,
            // 判据仍是一段等于歌名、另一段含歌手,切法多了也不会放进真歌词。
            if parts.count > 2 {
                return (1..<parts.count).map {
                    (parts[..<$0].joined(separator: sep), parts[$0...].joined(separator: sep))
                }
            }
        }
        let dashes: Set<Character> = ["-", "–", "—", "－"]
        guard text.filter({ dashes.contains($0) }).count == 1,
              let idx = text.firstIndex(where: { dashes.contains($0) })
        else { return [] }
        return [(String(text[text.startIndex..<idx]), String(text[text.index(after: idx)...]))]
    }

    /// 抬头、演唱者名比对用的归一:转简体并归一异体字(`HanScript.foldedSimplified`)、只留字母数字、转小写。
    /// 行这一侧和歌名 / 歌手那一侧都过这一步再比,「為妳寫的歌」才对得上「为你写的歌」:只给歌名、歌手加 ICU 孪生写法的话,
    /// ICU 不转的异体字(妳 / 牠 / 祂)两边永远对不上。Go 侧 lyricheader.go 的 headerKey 同一个做法。见 08 章决策 68。
    static func headerKey<S: StringProtocol>(_ s: S) -> String {
        HanScript.foldedSimplified(String(s)).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 拿去跟角色词表(只写简体)比的几种写法:原样、简繁孪生(`HanScript.sibling`)、转简体并归一异体字
    /// (`HanScript.foldedSimplified`)。见 08 章决策 68。
    private static func roleWordForms(_ s: String) -> [String] {
        var out = [s]
        for form in [HanScript.sibling(s), HanScript.foldedSimplified(s)] {
            if let form, !out.contains(form) { out.append(form) }
        }
        return out
    }

    /// 歌名可以长成的样子:原样、去括号、去掉「 - 版本」尾巴(Apple Music 的
    /// 「Love Outrolude - Instrumental」,抬头只写「Love Outrolude」)、按字形切出的段(双语拼接靠它),
    /// 各自加简繁孪生。**不设长度下限** —— 上面是等值判定,一两个字的歌名(「追」「GF」)不会因此误杀。
    private static func headerTitleForms(_ s: String) -> [String] {
        let stripped = stripBracketsForHeaderMatch(s)
        var out = [s, stripped]
        let dashParts = stripped.components(separatedBy: " - ")
        if dashParts.count == 2 { out.append(dashParts[0]) }
        out.append(contentsOf: scriptRuns(stripped))
        var seen = Set<String>()
        var result: [String] = []
        for raw in out {
            let p = raw.trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty, seen.insert(p).inserted else { continue }
            result.append(p)
            if let sib = HanScript.sibling(p), seen.insert(sib).inserted { result.append(sib) }
        }
        return result
    }

    /// 把标签拆成"可以单独比对"的若干段——整串、去括号、按分隔符拆出的每一段、按字形
    /// (汉字段 / 拉丁段)切出的每一段,以及每一段的简繁孪生写法。只给抬头判定用。
    ///
    /// 长度下限是刻意分开的:汉字段 ≥2 字,拉丁段 ≥4 字。拉丁段放宽到 2 会把 "The"/"You"
    /// 这类冠词代词当成歌名段,而英文歌词里几乎必然出现,那就成了误杀机器。下限只筛**拆出来的段**:
    /// 整串标签本身(原样 / 去括号)有 2 个字母数字就算(「Jam」「SZA」「BY2」)。
    private static func headerMatchVariants(of s: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for whole in [s, stripBracketsForHeaderMatch(s)] {
            let p = whole.trimmingCharacters(in: .whitespaces)
            guard p.filter({ $0.isLetter || $0.isNumber }).count >= 2 else { continue }
            if seen.insert(p).inserted { out.append(p) }
            if let sib = HanScript.sibling(p), seen.insert(sib).inserted { out.append(sib) }
        }
        var pieces: [String] = []
        let separators = CharacterSet(charactersIn: "&/、,，;；|-–—")
        for base in [s, stripBracketsForHeaderMatch(s)] where !base.isEmpty {
            pieces.append(base)
            let flattened = base.replacingOccurrences(
                of: "feat.", with: "/", options: .caseInsensitive)
            pieces.append(contentsOf: flattened.components(separatedBy: separators))
            pieces.append(contentsOf: scriptRuns(base))
        }
        for raw in pieces {
            let p = raw.trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty, longEnoughForHeaderMatch(p) else { continue }
            if seen.insert(p).inserted { out.append(p) }
            if let sib = HanScript.sibling(p), seen.insert(sib).inserted { out.append(sib) }
        }
        return out
    }

    /// 汉字段和拉丁段各自的长度下限,见 headerMatchVariants 的注释。
    private static func longEnoughForHeaderMatch(_ s: String) -> Bool {
        let han = s.unicodeScalars.filter { CharacterSet.hanLike.contains($0) }.count
        if han > 0 { return han >= 2 }
        return s.filter { $0.isLetter || $0.isNumber }.count >= 4
    }

    /// 按字形把一段文本切成"连续汉字/假名"和"连续拉丁"两类子串——双语拼接的标签
    /// (「日出 The Dawn」「月食 The Weeping Woman」)靠它拆开。
    private static func scriptRuns(_ s: String) -> [String] {
        var runs: [String] = []
        var current = ""
        var currentIsHan: Bool?
        for ch in s {
            guard ch.isLetter || ch.isNumber else {
                if !current.isEmpty { runs.append(current) }
                current = ""; currentIsHan = nil
                continue
            }
            let isHan = ch.unicodeScalars.allSatisfy { CharacterSet.hanLike.contains($0) }
            if let was = currentIsHan, was != isHan {
                if !current.isEmpty { runs.append(current) }
                current = ""
            }
            currentIsHan = isHan
            current.append(ch)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    private static func stripBracketsForHeaderMatch(_ s: String) -> String {
        var out = "", depth = 0
        for c in s {
            if c == "(" || c == "[" || c == "（" || c == "［" { depth += 1 }
            else if c == ")" || c == "]" || c == "）" || c == "］" { depth = max(0, depth - 1) }
            else if depth == 0 { out.append(c) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// 标点 + 符号 + 空白的并集,一次查询顶三次(CharacterSet.contains 每次都是一趟 ObjC 桥接,strippingCreditLines 对每行每字符跑)。
    private static let symbolOnlyIgnorable: CharacterSet =
        CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(.whitespacesAndNewlines)

    /// 整行只有符号/标点的行(单独一行 `-` 这种)。它不是歌词,也不是署名,就是分隔用的排版残渣;逐行规则里没有任何一条够得着它。
    ///
    /// 判据写成"去掉标点/符号/空白之后什么都不剩",而不是枚举符号:破折号、省略号、全角波浪线、下划线一次覆盖完。不能把它并进
    /// "整行括号注释"一起治:那一类(`（開心啊）`)里有真歌词。
    public static func isSymbolOnlyLine(_ text: String) -> Bool {
        // 单遍 + 早退:出现任何"真内容"字符立刻 false(绝大多数歌词行第一个字符就退出)。返回 true 还要求至少有一个不属于
        // .whitespaces 的字符;注意 .whitespaces 不含换行,跟 symbolOnlyIgnorable 里的 .whitespacesAndNewlines 刻意不同,
        // 别"顺手统一"。
        var sawNonWhitespace = false
        for scalar in text.unicodeScalars {
            if !symbolOnlyIgnorable.contains(scalar) { return false }
            if !sawNonWhitespace, !CharacterSet.whitespaces.contains(scalar) {
                sawNonWhitespace = true
            }
        }
        return sawNonWhitespace
    }

    /// 段落标记:整行被一对括号包住,括号里是段落名(`LyricDuet.sectionWords` 或 `bracketOnlySectionWords`)加可选编号,
    /// 冒号后面可以跟演唱者(「[Verse 1]」「(Chorus)」「[Pre-Chorus]」「[Verse 1: 演唱者]」「(Speak)」)。不是唱的内容,
    /// 在哪一行都删。括号里还有别的词的不认:那是唱出来的括号句。见 08 章决策 52、64。
    public static func matchesSectionMarkerLine(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        let pairs: [Character: Character] = ["[": "]", "(": ")", "（": "）", "【": "】"]
        guard t.count >= 3, let open = t.first, let close = pairs[open], t.last == close else { return false }
        let inner = t.dropFirst().dropLast()
        guard !inner.contains(where: { pairs.keys.contains($0) || pairs.values.contains($0) }) else { return false }
        let name = inner.split(whereSeparator: { $0 == ":" || $0 == "：" }).first.map(String.init) ?? ""
        let key = name.lowercased().filter { $0.isLetter }
        return LyricDuet.sectionWords.contains(key) || bracketOnlySectionWords.contains(key)
    }

    /// 只在整行括号里才算段落名的词。不放进 `LyricDuet.sectionWords`:那张表也用来判人名标签,这两个词会出现在艺名里。
    /// 别收「(Music)」「(Talk)」这类:它们常是跟着上一句唱的回声。
    private static let bracketOnlySectionWords: Set<String> = ["speak", "lyrics"]

    /// 结束标记:整行去掉首尾的标点、符号、空白之后只剩「end」或「the end」(「END」「The end~」「——END——」「（end）」)。
    /// strippingCreditLines 只从最后一行往上认,歌词中间唱的「The end」不动。见 08 章决策 52。
    public static func matchesEndMarkerLine(_ text: String) -> Bool {
        let core = text.trimmingCharacters(in: symbolOnlyIgnorable).lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return core == "end" || core == "the end"
    }

    /// 结束标记跟上一句歌词的起点至少隔这么久才删:标记放在唱完之后,紧跟上一句的「The end」是念白的最后一句。
    /// 量法见 08 章决策 52。
    static let endMarkerMinGapMs = 2000

    /// 只有演唱者名 + 冒号、冒号后什么都没有的一行(「歌手名：」「甲/乙：」)。对唱标记认够了的歌,
    /// 这种行由 LyricDuet 剥空丢掉;整首标记太少、对唱的整份闸门没打开时,它会原样显示成一行人名。名字按「/ & 、 , +」
    /// 拆开,每一段都得是这首歌的演唱者(`performerKeys`)才删:冒号收尾的行也可能是歌词里的停顿,下一行接着唱。
    /// 见 08 章决策 52。
    static func matchesLonePerformerLabel(_ text: String, performers: Set<String>) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !performers.isEmpty, let last = t.last, last == "：" || last == ":" else { return false }
        let body = t.dropLast()
        guard !body.contains(where: { $0 == "：" || $0 == ":" }) else { return false }
        let parts = body.components(separatedBy: CharacterSet(charactersIn: "/／&＆、,，+＋"))
            .map { performerKey($0) }.filter { !$0.isEmpty }
        return !parts.isEmpty && parts.allSatisfy(performers.contains)
    }

    /// 不带冒号的署名:角色词后面空一格直接写名字(「作词 代岳东」「演唱 卢广仲」)。值里不能有句子标点、冒号或竖线
    /// (「作曲 Music｜JOYCE」那种整份双语职员表另有规则)。单独一行不认,只在开头连成至少 2 行的一块里认,见 strippingCreditLines。
    private static let spacedRoleCreditPattern = try! NSRegularExpression(
        pattern: #"^(作词|作詞|作曲|编曲|編曲|制作人|製作人|制作|製作|监制|監製|演唱|主唱|原唱|词曲|詞曲|混音|录音|錄音|和声|和聲)[ \u3000]+([^，。！？,!?：:｜|]{1,30})$"#)

    public static func matchesSpacedRoleCredit(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return spacedRoleCreditPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// 角色词后面(空格可有可无)跟着这首歌的演唱者(「演唱 郑中基」「编曲方大同」「作曲 Jae Chong&李玖哲」)。名字对上演唱者
    /// 才认,所以单字角色词(词 / 曲 / 唱)也收,出现在哪一行都算。
    private static let performerRoleCreditPattern = try! NSRegularExpression(
        pattern: #"^(作词|作詞|作曲|编曲|編曲|制作人|製作人|制作|製作|监制|監製|演唱|主唱|原唱|词曲|詞曲|混音|录音|錄音|和声|和聲|词|詞|曲|唱)[ \u3000]*([^，。！？,!?：:｜|]{1,30})$"#)

    static func matchesPerformerRoleCredit(_ text: String, performers: Set<String>) -> Bool {
        guard !performers.isEmpty else { return false }
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let m = performerRoleCreditPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r = Range(m.range(at: 2), in: t) else { return false }
        return t[r].components(separatedBy: CharacterSet(charactersIn: "&＆/／、,，+＋"))
            .map { performerKey($0) }.contains { !$0.isEmpty && performers.contains($0) }
    }

    /// 影视说明行:书名号里是作品名,后面跟「插曲 / 主题曲 / 片尾曲…」,整行可以被括号包住,书名号前后各允许一小段
    /// (「电影」「电视剧」「月亮河 电影」)。书名号后面带「的」的不认(「我唱着《晴天》的主题曲」是句子)。
    private static let tieInNotePattern = try! NSRegularExpression(
        pattern: #"^[（(]?\s*[^（）()《》，。！？,!?]{0,12}《[^》]{1,40}》[^（）()《》，。！？,!?的]{0,12}(插曲|主题曲|主題曲|主题歌|主題歌|片头曲|片頭曲|片尾曲|推广曲|推廣曲|宣传曲|宣傳曲|印象曲|角色曲|人物曲|插入曲|挿入歌|OST)\s*[）)]?$"#)

    public static func matchesTieInNoteLine(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return tieInNotePattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// 洛雪本地歌词抬头的两种标签行(「歌曲名 天天」「歌手名 陶喆」),各返回 "song" / "artist",别的返回 nil。
    private static let songArtistLabelPattern = try! NSRegularExpression(pattern: #"^(歌曲名|歌手名)[ \u3000]*[:：]?[ \u3000]*\S"#)

    static func songArtistLabelKind(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let m = songArtistLabelPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r = Range(m.range(at: 1), in: t) else { return nil }
        return t[r] == "歌曲名" ? "song" : "artist"
    }

    /// 比演唱者名用的归一形式,同 `headerKey`(空格、点号、大小写、繁简和异体字写法不同的同一个名字比得上)。
    private static func performerKey<S: StringProtocol>(_ s: S) -> String { headerKey(s) }

    /// 这首歌的演唱者:播放器报的、歌词 [ar:] 标签里的、同曲别的写法里的歌手,按「& / 、 , ; | feat.」拆成单人,
    /// 各取原样、去括号和简繁孪生的归一形式。
    private static func performerKeys(trackArtist: String, tags: LRCParser.HeaderTags) -> Set<String> {
        var out = Set<String>()
        let separators = CharacterSet(charactersIn: "&＆/／、,，;；|")
        for artist in [trackArtist, tags.artist] + tags.aliases.map(\.artist) where !artist.isEmpty {
            let flattened = artist.replacingOccurrences(of: "feat.", with: "/", options: .caseInsensitive)
            for raw in [artist] + flattened.components(separatedBy: separators) {
                for form in [raw, stripBracketsForHeaderMatch(raw), HanScript.sibling(raw) ?? ""] {
                    let key = performerKey(form)
                    if !key.isEmpty { out.insert(key) }
                }
            }
        }
        return out
    }

    /// 0 秒处只写歌名、不带歌手的第一行(「歌名」「《歌名》」「歌名（版本）」)。三个条件同时成立才算:
    /// 是第一行、从 0 秒开始(调用方判)、后面不再出现同样的一行。只看「等于歌名」不行,很多歌第一句唱的就是歌名
    /// (见 looksLikeHeaderLine 的注释):第一句等于歌名、不在 0 秒、后面也不再唱的真歌词不少;开口就在 0 秒唱歌名的
    /// 歌,后面都会再唱。歌名写法同抬头规则(headerTitleForms,含 [ti:] 和同曲别的写法),
    /// 整行被一对括号或书名号包住的先剥掉那一层。见 08 章决策 52。
    static func looksLikeTitleOnlyHeaderLine(_ texts: [String], trackTitle: String, trackArtist: String,
                                             tags: LRCParser.HeaderTags) -> Bool {
        guard let first = texts.first, texts.count > 1 else { return false }
        func norm(_ s: String) -> String { headerKey(s) }
        let titles = Set(headerIdentities(trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
            .flatMap { headerTitleForms($0.title) }.map(norm)).subtracting([""])
        let pairs: [Character: Character] = ["《": "》", "(": ")", "（": "）", "[": "]", "【": "】"]
        func forms(_ s: String) -> Set<String> {
            var t = s.trimmingCharacters(in: .whitespaces)
            if t.count >= 2, let open = t.first, let close = pairs[open], t.last == close {
                t = String(t.dropFirst().dropLast())
            }
            return Set([t, stripBracketsForHeaderMatch(t)].map(norm)).subtracting([""])
        }
        let firstForms = forms(first)
        guard !firstForms.isDisjoint(with: titles) else { return false }
        return !texts.dropFirst().contains { !forms($0).isDisjoint(with: firstForms) }
    }

    /// 厂牌/平台的宣传出品语,没有冒号:「网易云音乐特别企划“星辰集”出品」。别的规则都要求冒号,这种完整的一句话
    /// 够不着,跟 LyricNotices.matchesBody / matchesDateStampLine 同属"无冒号、靠形状锚定"那一档。
    ///
    /// 判据是两个条件同时成立:去掉尾部标点引号后以出品/出版/发行/企划/呈现/呈献结尾,并且整行里出现平台/厂牌词。
    /// 平台词那半边是必需的:只看结尾会误杀含「呈现」的真歌词(「下一页结局已经慢慢呈现」),它们都不含平台词。
    /// 不带平台名的写法(「星辰集出品」)因此会漏:漏一行只是多显示一行,误杀是静默吞掉真歌词。也不按"是不是最后一行"
    /// 来判,收到末尾两行也救不回那些「呈现」误杀。语料数据见 08 章「署名行过滤」的宣传出品语一条。
    private static let promoRoleTailPattern = try! NSRegularExpression(
        pattern: #"(出品|出版|发行|企划|呈现|呈献)$"#
    )
    private static let promoLabelPattern = try! NSRegularExpression(
        pattern: #"网易云音乐|网易音乐|QQ ?音乐|酷狗|酷我|腾讯音乐|环球|索尼|华纳|摩登天空|唱片|娱乐|传媒|文化|厂牌|Records|Entertainment"#,
        options: [.caseInsensitive]
    )
    /// 尾部要剥掉的标点/引号/括号 —— 「…“星辰集”出品」结尾干净,但「…出品。」「…出品）」
    /// 这类同样要认出来。
    private static let promoTrailingTrim = CharacterSet.punctuationCharacters
        .union(.symbols)
        .union(.whitespacesAndNewlines)

    public static func matchesPromoCreditLine(_ text: String) -> Bool {
        // 有冒号的写法交给上面那两条主力规则,这里只管没有冒号的 —— 不重复判定,也避免
        // 两条规则对同一行给出不同结论时难查是谁干的。
        guard !text.contains(":"), !text.contains("：") else { return false }
        let tail = String(text.unicodeScalars.reversed()
            .drop { promoTrailingTrim.contains($0) }.reversed().map(Character.init))
        guard !tail.isEmpty else { return false }
        let tailRange = NSRange(tail.startIndex..., in: tail)
        guard promoRoleTailPattern.firstMatch(in: tail, range: tailRange) != nil else { return false }
        let full = NSRange(text.startIndex..., in: text)
        return promoLabelPattern.firstMatch(in: text, range: full) != nil
    }

    /// 音乐平台盖在歌词里的**水印 / 推广语**:「『听歌就在中国酷狗*星曜计划』」
    /// 「本字幕由酷狗AI语音识别技术生成」「QQ音乐·银河计划x幻音方舟」「联合『酷狗音乐人 • 星曜计划』」。
    ///
    /// 为什么上面那条 `matchesPromoCreditLine` 够不着:它要求整行以 出品/出版/发行/企划/
    /// 呈现/呈献 收尾,而这类水印是一句完整的广告语,收尾是「计划」「生成」「幻音方舟」,
    /// 一个都不沾;其余规则各要冒号 / 角色词 / 版权标记,也都够不着。
    ///
    /// 判据只有两条:整行含**音乐平台自己的品牌名**,且整行没有冒号(有冒号的归那一整排
    /// "角色 + 冒号"的规则,不重复判定,分工同 `matchesPromoCreditLine`)。
    ///
    /// 品牌词表里**只放平台的名字**,绝不放「唱片 / 娱乐 / 传媒 / 文化 / Records /
    /// Entertainment」这类行业通名 —— 隔壁 `promoLabelPattern` 里两者是混在一起的,那也正是
    /// 它必须再要一个"角色词收尾"当第二判据才敢删的原因。拿本机 1101697 行量过:含行业通名、
    /// 没有冒号的行有 165 种,里面「你最爱听的唱片」「我只是进了这圈子叫娱乐」「Put on your
    /// records and regret me」全是真歌词;换成只认品牌名,同一份语料只剩 **11 种 34 行,全部
    /// 是平台水印,0 误杀**。所以这条不设第二道闸 —— 再加一条就得把 8 种水印一起放掉。
    ///
    /// 剩下的敞口是歌词里点名某个平台(说唱报品牌那种写法),当前语料一例都没有。真遇到了
    /// 再按语料收窄,别先把判据放软去迎合想象中的写法:一软就退回 165 种那个量级。
    private static let platformBrandPattern = try! NSRegularExpression(
        pattern: #"酷狗|酷我|网易云音乐|網易雲音樂|QQ ?音[乐樂]|腾讯音乐|騰訊音樂|咪咕|汽水音[乐樂]|Vemus|未音 ?APP"#,
        options: [.caseInsensitive]
    )

    public static func matchesPlatformWatermarkLine(_ text: String) -> Bool {
        guard !text.contains(":"), !text.contains("：") else { return false }
        let full = NSRange(text.startIndex..., in: text)
        return platformBrandPattern.firstMatch(in: text, range: full) != nil
    }

    /// 反盗版**口号** —— `〖盗版者必不火歌〗` 这类。
    ///
    /// 跟 `LyricNotices.matchesBody` 不是一回事:那边认的是成句的**法务声明**(未经…许可 /
    /// 不得翻录 / 版权所有 / 已获得…授权),这一句一个法务词都没有,它是喊话。跟
    /// `matchesPlatformWatermarkLine` 也不是一回事:那条锚在平台品牌名上,这句里没有品牌名。
    ///
    /// 判据两条同时成立:整行被一对全角括号**完整**包住(内部不再出现同种括号),且里面出现
    /// 一个反盗版词(盗版 / 侵权 / 维权 / 必究 / 举报 / 翻版,含繁体写法)。
    ///
    /// **括号那半边不是保险,是精度的全部来源**。拿本机 1101697 行量过:含「盗版」二字的
    /// 真歌词有两行 —— `盗版是怎么回事` `盗版这怎么回事`,都没有括号;光按词删就会把它们
    /// 吃掉,加上"整行被括号包住"这道形状,同一份语料里只剩这一条口号。代价是不带括号的
    /// 口号会漏,那是刻意选的方向(漏治只多显示一行,误杀是静默吞掉一句真歌词)。
    ///
    /// 也刻意**不**靠括号种类本身:`〖〗` 在整份语料里只出现在这一行,但 `【】「」『』` 在真
    /// 歌词里到处都是(日文歌成串的引号台词),按括号种类分档只会换一种形态的误杀。
    private static let antiPiracyWordPattern = try! NSRegularExpression(
        pattern: #"盗版|盜版|侵权|侵權|维权|維權|必究|举报|舉報|翻版"#
    )

    public static func matchesAntiPiracySloganLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let pairs: [(Character, Character)] = [
            ("〖", "〗"), ("【", "】"), ("『", "』"), ("「", "」"),
            ("（", "）"), ("(", ")"), ("［", "］"), ("〔", "〕"),
        ]
        guard let pair = pairs.first(where: { trimmed.first == $0.0 && trimmed.last == $0.1 })
        else { return false }
        let inner = String(trimmed.dropFirst().dropLast())
        guard !inner.contains(pair.0), !inner.contains(pair.1) else { return false }
        return antiPiracyWordPattern.firstMatch(
            in: inner, range: NSRange(inner.startIndex..., in: inner)) != nil
    }


    /// 带版权标记的著作权行:「著作权人：+© 2019、赋音乐」「℗ 2016 北京享耳音乐」。
    ///
    /// 别的规则各差一点:creditLinePattern 的关键词表里有「©」「℗」,但它是 `^` 锚定的,只认版权标记开头的行;
    /// matchesNameListCreditShape 卡在右侧的字符集校验上(`+` 和 `©` 既不是汉字也不是字母数字),刻意不放宽那道校验:逐段的
    /// 字符集是那条规则唯一的精度来源(它没有词表锚点,只有"整份 ≥2 行"这一道闸);LyricNotices.matchesBody 认的是「未经…许可」
    /// 「不得翻录」这类成句的法务声明,这种行只有标记 + 年份 + 公司名。
    ///
    /// 判据:整行同时出现 ①版权/录音版权标记(© ℗ 及其圆圈变体,或加括号的 (C)/(P))和 ②一个四位年份。跟位置、冒号、标签形状
    /// 全都无关,没有冒号、没有汉字标签的写法一并覆盖。
    ///
    /// 误杀面:本机 4579 份歌词、233128 行正文里,版权标记总共只出现 1 次,就是这样一行;加括号的 (C)/(P) 形态 0 次。年份那半边在
    /// 当前语料上是冗余的(光看标记也是 0 误杀),仍然要求它:漏掉一行只是多显示一行,误杀一行是静默吞掉用户的一句歌词,两个方向
    /// 的代价不对称(同 matchesPromoCreditLine)。
    private static let copyrightMarks: Set<Character> = ["©", "℗", "Ⓒ", "Ⓟ", "ⓒ", "ⓟ"]
    private static let parenCopyrightPattern = try! NSRegularExpression(
        pattern: #"\(\s*[CP]\s*\)"#, options: [.caseInsensitive])
    private static let fourDigitYearPattern = try! NSRegularExpression(
        pattern: #"(?:19|20)\d{2}"#)

    public static func matchesCopyrightMarkLine(_ text: String) -> Bool {
        let full = NSRange(text.startIndex..., in: text)
        guard fourDigitYearPattern.firstMatch(in: text, range: full) != nil else { return false }
        if text.contains(where: { copyrightMarks.contains($0) }) { return true }
        return parenCopyrightPattern.firstMatch(in: text, range: full) != nil
    }

    /// 纯日期戳注解行,没有冒号也没有角色词("July 18, 2012 at 5:25 PM")。这类日期戳
    /// 常见于早年手工整理的 LRC/KRC:词曲作者在职员表最前面顺手记一句"写于哪年哪天几点"。
    ///
    /// 判据收得很紧,首尾锚定:整行必须**只**是"英文月份 日, 年份",可选再跟一段
    /// "at 时:分 AM/PM"——真歌词几乎不可能长这个形状,不需要额外的整份阈值兜底。
    private static let dateStampPattern = try! NSRegularExpression(
        pattern: #"^(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec)\.?\s+\d{1,2},\s*\d{4}(\s+at\s+\d{1,2}:\d{2}\s*[ap]m)?$"#,
        options: [.caseInsensitive]
    )

    /// 见 `isrcPattern`、`bareISRCPattern`。
    public static func matchesISRCLine(_ text: String) -> Bool {
        if isrcPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return bareISRCPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
    }

    public static func matchesDateStampLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return dateStampPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
    }


    /// internal(不是 private):LyricDuet 拿它来否决"长得像角色名"的说话人标签,
    /// 复用同一张词表,免得两边各维护一份还对不齐。
    ///
    /// 表里只写简体。繁体 / 日文字形(「詞：」「編：」;日文歌词里的简体「词」会先被 `JapaneseKanjiRepair`
    /// 修成「詞」)按 `roleWordForms` 的孪生写法和归一写法再比一次,跟 `matchesRoleWordCredit` 同一种简繁互认。
    /// 正则要求冒号,没冒号的行不转。引擎 lyricspeaker.go 的说话人否决同样转简体再比,两边一起改。见 08 章决策 37。
    static func matchesKeywordCreditPattern(_ text: String) -> Bool {
        if creditLinePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
        guard text.contains(where: { $0 == ":" || $0 == "：" }) else { return false }
        return roleWordForms(text).dropFirst().contains { form in
            creditLinePattern.firstMatch(in: form, range: NSRange(form.startIndex..., in: form)) != nil
        }
    }

    /// 文字里有没有英文的署名角色名(`englishRoleNounPattern`)。LyricDuet 判单独一行的名字标签时用。
    static func matchesEnglishRoleNoun(_ text: String) -> Bool {
        englishRoleNounPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 对唱/口白类歌词的说话人标签:跟职员表标签形状完全一样("短汉字 + 冒号"),但冒号后面跟的是真歌词正文,绝对不能删。
    ///
    /// 这份豁免名单是必须的:这类 LRC 把每一句都标成「男：」「女：」「合：」,形状 100% 命中结构正则,下面那道"命中 ≥3 行且过半"
    /// 的门反而天然被满足。门是为了区分"零星对白"和"整份职员表",可这种歌是"整份都带标签的真歌词",占比判据分不开,一旦过线
    /// 就是整首歌被静默删空。
    private static let speakerLabels: Set<String> = [
        "男", "女", "合", "男合", "女合", "男女", "众", "齐",
        "白", "旁白", "念", "说", "对白", "口白",
        "男声", "女声", "合唱", "伴唱",
    ]

    /// 夹心补漏用的长标签:标签只由汉字和 `/ ／ 、 & ＆` 组成、去掉分隔符后 1~16 个汉字、冒号前最后一段含角色词
    /// (含简繁孪生)、冒号后有内容(「立体声/杜比全景声混音工程师：…」)。单独出现时不认(段超过 6 字、只有一段含角色词的
    /// 长标签按 matchesRoleWordListLabel 不算署名),两侧都是署名时才认。见 08 章决策 62。
    static func matchesLongRoleLabelCredit(_ text: String) -> Bool {
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = text[text.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let separators = CharacterSet(charactersIn: "/／、&＆")
        guard !rest.isEmpty,
              label.unicodeScalars.allSatisfy({ $0.properties.isIdeographic || separators.contains($0) })
        else { return false }
        let core = label.unicodeScalars.filter { $0.properties.isIdeographic }.count
        guard (1...16).contains(core),
              let last = label.components(separatedBy: separators).last(where: { !$0.isEmpty })
        else { return false }
        let forms = roleWordForms(last)
        return creditRoleWords.contains { word in forms.contains { $0.contains(word) } }
    }

    private static func matchesStructuralCreditPattern(
        _ text: String, exemptions: Set<String> = []
    ) -> Bool {
        guard genericHanCreditLinePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else {
            return false
        }
        // 命中形状之后再看标签本身是不是说话人标签——是就豁免(既不算 hits、也不会被删)。
        //
        // exemptions 是**这一首歌**认出来的演唱者标签(LyricDuet.speakers),跟上面那份写死的
        // speakerLabels 是两回事:那份管「男/女/合」这类通用声部词,这份管人名/艺名 ——
        // 「巨炮：」「杭盖：」形状跟职员表一模一样,只有放在整首歌里数过才知道它在唱歌。
        guard let sep = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = text[text.startIndex..<sep].trimmingCharacters(in: .whitespaces)
        return !speakerLabels.contains(label) && !exemptions.contains(String(label))
    }

    /// 结构化规则该不该对这一整份歌词生效。
    ///
    /// 这道整份判定是必须的。引擎侧同一条结构正则(match.go 的 genericHanCreditLineRe)用在"整份候选要不要拒收"的计数上,
    /// 误判一行无害;这边用在"这一行删不删"的展示过滤上,误判一行就是静默吞掉一句真歌词。同一条规则,爆炸半径完全不同,不能
    /// 原样搬:「他说：我不走」(2 个汉字 + 冒号 + 内容)形状完全命中,selftest 钉着这条反例。
    ///
    /// 判据:真正要治的是"网易云给纯音乐/配乐类曲目返回一整份职员表当歌词",特征是整份都是这个形状;正常歌曲里的对白冒号只是
    /// 零星一两句。所以要求命中行既达到绝对下限(≥3 行,一两句对白够不着),又占到半数以上(整份被主导)。两个条件缺一不可:
    /// 只看比例,一首只有 2 句歌词的短曲里一句对白就过半;只看行数,一首 50 行的歌里 3 句对白就被误杀。
    private static func shouldApplyStructuralCreditFilter(
        _ texts: [String], exemptions: Set<String> = []
    ) -> Bool {
        guard !texts.isEmpty else { return false }
        // 豁免行既不被删、也不算 hits。两者缺一不可:只做前者的话,一首每句都带人名标记的对唱歌会靠这些行把闸门顶过线,
        // 连累同一份里真正长成这个形状的歌词句子(selftest 里那句「他说：我不走」)跟着被删。
        let hits = ParallelLineMap.map(texts) { matchesStructuralCreditPattern($0, exemptions: exemptions) }.filter { $0 }.count
        return hits >= 3 && hits * 2 > texts.count
    }

    /// 冒号右侧绝不会出现在人名/团名里的字:虚词、代词、否定、语气词。这是 matchesNameListCreditShape 的精度来源:
    /// 形状只看"短汉字标签 + 冒号"会把「他说：我不走」这种真对白吃掉,右侧带这些字(「我不走」里的「我」「不」)的
    /// 一律不认,而「柳森」「赵雷/喜子」「亚洲爱乐国际乐团」全是干净的名字。只收这一类字、不做词表:角色名的取值空间
    /// 堵不完,人名里不会出现的虚词是个稳定得多的小集合。
    private static let nonNameChars = Set("的了是不我你他她它们在也都就很没着过吗呢吧啊呀什么谁别把被让这那要会能又再却但而已经没有想")

    /// 冒号右侧的分隔符(一个角色多个人:「赵雷/喜子」「朵朵、天天」)。
    private static let nameListSeparators = CharacterSet(charactersIn: "/／、&＆,，")

    /// 「汉字标签 + 冒号 + 一串名字」这个形状:职员表里最常见、也最难用词表堵完的那种。头部职员表里常有词表不认的乐器名
    /// (钢琴/箱琴/笛子/童声),而结构化规则被"整份过半"那道闸拦着(署名十几行、正文三十多行时占不到半数),往词表里继续加词
    /// 收敛不了。
    ///
    /// 判据:
    ///  1. 标签侧:剔掉分隔符后 2~20 个汉字(允许「弦乐编写」这类组合、允许 `/` 之类分隔符),不是说话人标签;
    ///  2. 右侧:总长 ≤60,按名单分隔符切成 1~6 段,每段 2~8 个字符(带拉丁字母的段 2~30)、只由汉字/字母/数字/空格/`()'’.-` 组成;
    ///  3. 单段时右侧不能像一句话(latinCreditRestLooksLikeSentence);≥2 段时斜杠并列本身就是够强的结构信号。
    ///
    /// 启用门是"整份 ≥2 行命中"(跟 matchesBilingualCreditShape 同款):一整首歌里孤零零一行长成这样,更可能是真歌词(「妈妈：晚安」),
    /// 职员表从来是成片出现的。
    public static func matchesNameListCreditShape(_ text: String) -> Bool {
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = text[text.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, !rest.isEmpty, !speakerLabels.contains(String(label)) else { return false }
        // 标签:剔掉分隔符后必须全是汉字。上限 20:「中音萨克斯/次中音萨克斯/上低音萨克斯：孟庆泽」剔掉分隔符是 16 个汉字。
        let labelCore = String(label).components(separatedBy: creditLabelSeparators).joined()
        // 标签至少两个汉字:单字标签正是说话人标签的地盘(「王：」「靖：」「男/女/合：」后面跟的是真歌词),而单字的角色词
        // (词/曲/编/唱/录/混/监/鼓)早就在关键词表里逐行生效,不靠这条免词表规则。英文名段的上限是 30 字,没有这道护栏的话
        // 「王：Hey hey ho ho」这类行会被当成署名删掉(英文短句里没有停用词,句子否决拦不住)。
        guard (2...20).contains(labelCore.count),
              labelCore.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
        else { return false }
        let segments = rest.components(separatedBy: nameListSeparators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // 右侧:不能像一句话。中文虚词/英文停用词/句末标点三条都在这一个函数里
        // (跟拉丁标签那条规则共用同一道否决,别再各写一份)。
        //
        // 这道闸只在**单段**(标签后面只有一个名字,没有 `/、&,` 这类名单
        // 分隔符)时才生效。`latinCreditRestLooksLikeSentence` 按单字扫 `nonNameChars`,
        // 真实姓名可能恰好含着停用词字——多段(≥2)本身就是够强的结构信号:歌词几乎不会
        // 写成"甲/乙/丙"这种斜杠并列的短句,段数够多时只靠下面逐段的长度/字符集校验
        // 把关。单段时这道闸还留着,防的是「他说：我不走」这类真对白——单个短句混进来,
        // 没有"多人并列"这个结构信号能兜底,必须继续拦。
        guard segments.count >= 2 || !latinCreditRestLooksLikeSentence(rest) else { return false }
        // 段数/长度上限按书写系统分档:中文名 2~8 字,英文名/团体名长得多
        // (`Michael Maganuco` 16、`SOYEON of (G)I-DLE` 18),不能一刀切按中文名的长度算。
        guard rest.count <= 60, (1...6).contains(segments.count) else { return false }
        return segments.allSatisfy { seg in
            let hasLatin = seg.unicodeScalars.contains { CharacterSet.letters.contains($0) && !$0.properties.isIdeographic }
            let limit = hasLatin ? 30 : 8
            return (2...limit).contains(seg.count)
                && seg.unicodeScalars.allSatisfy { u in
                    u.properties.isIdeographic || CharacterSet.alphanumerics.contains(u)
                        || " ()'’.-".unicodeScalars.contains(u)
                }
        }
    }

    /// 「整行被括号包住 + 内部用 `/` 分隔成 ≥3 段人名」这个形状:演唱/和声/制作的参与者名单
    /// (如 `(Natalia Cheung/Hung Man Ting/Edan Yau/…/Hin Chan)`)。这行既没有角色词、也没有冒号,上面那一整排规则一条都够不着,
    /// 而结构化规则要"≥3 行命中且过半",闸门不开。
    ///
    /// 判据(拿本机 10,799 份 LRC、543,555 行歌词量出来的):
    ///  1. 整行 trim 后被一对括号包住,且内部不再出现同种括号(排除 `(a) 某某 (b)` 这类);
    ///  2. 内部按 `/` 切成 ≥3 段,这是精度的全部来源:用 `/` 分隔的括号行,2 段的 12 行全是真歌词(`(U were dancing so hard/strong)`
    ///     这种"A/B 表示两个词可替换"),≥3 段的 4 行全是署名;
    ///  3. 每段 2~30 字符、只由汉字/字母/数字/空格/`'’.-` 组成,且一个 `nonNameChars` 都不含。
    ///
    /// 分隔符只认 `/`,不收 `、&,，`:收了逗号会把 `(Straight up, straight up, straight up)`、`(Ooh, yeah)` 这类和声整片吃掉。
    /// 只治带括号的:不带括号的裸名单(`A/B/C`)当前语料里一例都没有,去掉括号这个强信号后误杀面大得多,真遇到了再按语料加。
    ///
    /// 逐行生效(不受"整份主导"闸门管),理由同关键词表:这个形状在 543,555 行里只命中 4 行、无一误伤。
    public static func matchesParenNameListCreditShape(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let pairs: [(Character, Character)] = [("(", ")"), ("（", "）")]
        guard let pair = pairs.first(where: { trimmed.first == $0.0 && trimmed.last == $0.1 })
        else { return false }
        let inner = trimmed.dropFirst().dropLast()
        // 内部不能再出现同种括号:`(和声) 某某 (和声)` 首尾也长这样,但它不是一整块名单。
        guard !inner.contains(pair.0), !inner.contains(pair.1) else { return false }
        let segments = inner.components(separatedBy: CharacterSet(charactersIn: "/／"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard segments.count >= 3 else { return false }
        return segments.allSatisfy { seg in
            (2...30).contains(seg.count)
                && !seg.contains(where: { nonNameChars.contains($0) })
                && seg.unicodeScalars.allSatisfy { u in
                    u.properties.isIdeographic || CharacterSet.alphanumerics.contains(u)
                        || " '’.-".unicodeScalars.contains(u)
                }
        }
    }

    /// 测试接缝:把一整份行文本过一遍署名行过滤,返回"这一行删不删"。
    ///
    /// 整份闸门(≥2 行、过半…)是这套规则的一半,只测单行匹配函数测不到它;而从 `allLines()` 的输出反推"哪行被删了"会被另外
    /// 两件事污染:对唱标记会被 LyricDuet 从正文里剥掉、一行多时间戳会被展开成多行,两者都让"文本对不上"却不是过滤造成的。
    /// 直接曝光这一层,语料统计和单测都拿它当唯一判据。`startsMs` 是每行的起始时刻(load 传解析出来的时间戳),
    /// 只有「0 秒处只写歌名的抬头」那条要看,不传时那条不生效。
    public static func creditLineDropDecisions(
        _ texts: [String], trackTitle: String = "", trackArtist: String = "",
        tags: LRCParser.HeaderTags = LRCParser.HeaderTags(), speakerExemptions: Set<String> = [],
        startsMs: [Int]? = nil
    ) -> [Bool] {
        strippingCreditLines(
            texts, trackTitle: trackTitle, trackArtist: trackArtist, tags: tags,
            speakerExemptions: speakerExemptions, startsMs: startsMs)
    }

    /// 过滤掉署名/职员表行。关键词表逐行生效(它枚举的都是明确的角色名,误判空间很小);
    /// 结构化规则只在整份被主导时才生效,见 shouldApplyStructuralCreditFilter。
    // 模块内可见:预生成罗马音(LyricsRomanization.romanizeLRC)要按同一套规则认署名行。
    static func strippingCreditLines(
        _ texts: [String], trackTitle: String = "", trackArtist: String = "",
        tags: LRCParser.HeaderTags = LRCParser.HeaderTags(), speakerExemptions: Set<String> = [],
        startsMs: [Int]? = nil
    ) -> [Bool] {
        let texts = ParallelLineMap.map(texts, creditProbeText)
        let useStructural = shouldApplyStructuralCreditFilter(texts, exemptions: speakerExemptions)
        // 免词表的双语形状:整份 ≥2 行才认(理由见 matchesBilingualCreditShape)。
        let bilingualHits = ParallelLineMap.map(texts, matchesBilingualCreditShape).filter { $0 }.count
        let useBilingualShape = bilingualHits >= 2
        // 免词表的「标签 + 名字串」形状:同样整份 ≥2 行才认(理由见 matchesNameListCreditShape)。
        let nameListHits = ParallelLineMap.map(texts, matchesNameListCreditShape).filter { $0 }.count
        let useNameListShape = nameListHits >= 2
        let performers = performerKeys(trackArtist: trackArtist, tags: tags)
        // 0 秒处只写歌名的第一行,见 looksLikeTitleOnlyHeaderLine。
        let titleOnlyHeader = startsMs?.first == 0
            && looksLikeTitleOnlyHeaderLine(texts, trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
        // 认抬头之前先剥掉已认出的演唱者标签:演唱者标签也会落在抬头那一行上
        // (「v1：歌名 - 歌手」),带着标签认不出抬头。见 08 章决策 52。
        func headerProbe(_ text: String) -> String {
            guard let (label, rest, _) = LyricDuet.splitLabel(text), speakerExemptions.contains(label) else { return text }
            return rest
        }
        var base = ParallelLineMap.map(Array(texts.enumerated())) { i, text -> Bool in
            // 演唱者标签行一律放行。放在所有规则**最前面**,而不是只补进
            // 结构化那一条:人名标签同时够得着好几条规则,逐条打补丁迟早漏。
            //
            // 独占一行的标记(`周杰伦：` 后面什么都没有)也走这里保留下来 —— 它确实不该
            // 显示,但该由 LyricDuet 按"剥完为空"丢掉,不是由署名过滤删:两者判据不同,
            // 让署名过滤兼这个职,等于把"这行是不是署名"和"这行有没有正文"混成一件事。
            // 对唱闸门没打开、这里没放行的独占一行人名,名字对得上演唱者时由下面的 matchesLonePerformerLabel 删
            // (译文按时间戳跟着丢);开头剥掉演唱者标签后是抬头的,由下面从上往下认抬头那一段删(见 headerProbe)。
            if let (label, _, _) = LyricDuet.splitLabel(text), speakerExemptions.contains(label) {
                return false
            }
            if useBilingualShape, matchesBilingualCreditShape(text) { return true }
            if useNameListShape, matchesNameListCreditShape(text) { return true }
            if matchesKeywordCreditPattern(text) { return true }
            if matchesLatinCreditPattern(text) { return true }
            // 双字角色词判定跟关键词表一样逐行生效(不受"整份主导"闸门管):双字词的
            // 误杀面足够小,见 creditRoleWords 上的注释。
            if matchesRoleWordCredit(text) { return true }
            // 纯英文、没有冒号的那类("Mixed by X at Y")。同样逐行生效:它要求整行以角色词
            // 开头且紧跟 by/at,误杀面很小。
            if matchesEnglishCredit(text) { return true }
            // 同上没有冒号,标签整个由英文角色词组成、起头词和长度不限(「Strings Arranged & Conducted by 陈珀」)。
            if matchesLatinRoleWordByCredit(text) { return true }
            // 源塞进来的声明行:版权 / 授权 / 译文版权 / 来源说明(「未经著作权人许可不得翻录翻唱或使用」
            // 「本字幕由AI语音对齐技术生成」)。规则跟引擎共用 shared/lyric-notices.json,见 LyricNotices。
            if LyricNotices.matchesBody(text) { return true }
            // 带版权标记的著作权行(「著作权人：+© 2019、赋音乐」「℗ 2016 北京享耳音乐」)。
            // 跟上面那条"成句的法务声明"不是一回事:那条认法务词,这条认版权标记 + 年份,
            // 见 matchesCopyrightMarkLine(那里记着四条现有规则各差在哪一步)。
            if matchesCopyrightMarkLine(text) { return true }
            // 纯日期戳注解("July 18, 2012 at 5:25 PM")——同样没有冒号也不是角色词开头,
            // 见 dateStampPattern。
            if matchesDateStampLine(text) { return true }
            // 国际标准录音码行(`ISRC TWB870211301`)——没有冒号、也不是角色词开头,
            // 上面所有以"角色+冒号"为形状的规则都够不着,见 isrcPattern。
            if matchesISRCLine(text) { return true }
            // 括号包着的一串 `/` 分隔人名(`(A/B/C/…)`)——参与者名单,同样既没角色词也没冒号,
            // 见 matchesParenNameListCreditShape(那里记着"2 段是真歌词、≥3 段才是署名"
            // 这条分界是拿全库 543,555 行量出来的)。
            if matchesParenNameListCreditShape(text) { return true }
            // 厂牌/平台的宣传出品语(「网易云音乐特别企划"星辰集"出品」)——同样没有冒号,
            // 见 matchesPromoCreditLine(那里记着平台词这道闸是拿 15 万行真实歌词量出来的,
            // 不加会误杀 6 条含「呈现」的真歌词)。
            if matchesPromoCreditLine(text) { return true }
            // 平台水印(「『听歌就在中国酷狗*星曜计划』」)——同样没有冒号,而且不以角色词
            // 收尾,上面那条宣传语规则够不着,见 matchesPlatformWatermarkLine。
            if matchesPlatformWatermarkLine(text) { return true }
            // 反盗版口号(「〖盗版者必不火歌〗」)——没有法务词也没有品牌名,上面两条都够不着,
            // 见 matchesAntiPiracySloganLine。
            if matchesAntiPiracySloganLine(text) { return true }
            // 整行只有符号(单独一行 `-` 之类),见 isSymbolOnlyLine。
            if isSymbolOnlyLine(text) { return true }
            // 段落标记(「[Verse 1]」「(Chorus)」),见 matchesSectionMarkerLine。
            if matchesSectionMarkerLine(text) { return true }
            // 只有演唱者名 + 冒号的一行(「歌手名：」),见 matchesLonePerformerLabel。
            if matchesLonePerformerLabel(text, performers: performers) { return true }
            if matchesPerformerRoleCredit(text, performers: performers) { return true }
            // 抬头只在第一行认 —— 别的位置出现同样的字样多半是真歌词。
            if i == 0, titleOnlyHeader
                || looksLikeHeaderLine(text, trackTitle: trackTitle, trackArtist: trackArtist, tags: tags) {
                return true
            }
            return useStructural && matchesStructuralCreditPattern(text, exemptions: speakerExemptions)
        }
        // 标签独占一行的双语署名,连同紧跟的值那一行(见 matchesLabelOnlyBilingualCredit)。
        // 写回 base,下面的夹心补漏也看得到这两行。
        for i in texts.indices where !base[i] && matchesLabelOnlyBilingualCredit(texts[i]) {
            if let (label, _, _) = LyricDuet.splitLabel(texts[i]), speakerExemptions.contains(label) { continue }
            base[i] = true
            if i + 1 < texts.count, !base[i + 1], looksLikeCreditValueLine(texts[i + 1]) {
                base[i + 1] = true
            }
        }
        // 开头连成一块、不带冒号的「角色词 + 空格 + 名字」(「作词 代岳东」「编曲 郑楠」),这一块至少 2 行才删:
        // 单独一行可能是真歌词。每行都要自己长成这个形状,不是从头往下按笼统形状扩展(那样会吃掉真对白,见 08 章决策 16)。
        // 写回 base,下面认抬头、夹心补漏都看得到。见 08 章决策 57
        var spacedLead: [Int] = []
        for i in texts.indices {
            if base[i] { continue }
            guard matchesSpacedRoleCredit(texts[i]) else { break }
            spacedLead.append(i)
        }
        if spacedLead.count >= 2 { for i in spacedLead { base[i] = true } }
        // 洛雪本地歌词开头两行「歌曲名 天天」「歌手名 陶喆」:两个标签同时在前两行时不再对值(播放器报的是外文歌名时,
        // looksLikeLabeledHeaderLine 按值对不上)。只有一个标签的照旧交给它。见 08 章决策 57
        if texts.count > 2, Set(texts.prefix(2).compactMap(songArtistLabelKind)) == ["song", "artist"] {
            base[0] = true
            base[1] = true
        }
        // 开头的影视说明行(「（《致，第三者》电视剧片尾曲）」「《陆小凤之谁家天下》主题曲」):从第一行往下、跳过已判掉的行,
        // 连着是这个形状的都删,碰到第一行别的就停。只在开头认,歌词中间同样字样的不动。见 08 章决策 58
        for i in texts.indices {
            if base[i] { continue }
            guard matchesTieInNoteLine(texts[i]) else { break }
            base[i] = true
        }
        // 抬头也会排在开头那段署名后面(「作词：陈家丽」下一行才是「张学友 - 谁想轻轻偷走我的吻」)。
        // 从头往下,前面全是署名的那一行也按抬头认;碰到第一句不是署名、也不是抬头的就停 ——
        // 进了正文再出现同样字样的多半是真歌词。
        for i in texts.indices {
            if base[i] { continue }
            let probe = headerProbe(texts[i])
            guard looksLikeHeaderLine(texts[i], trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
                || looksLikeLabeledHeaderLine(texts[i], trackTitle: trackTitle, trackArtist: trackArtist, tags: tags)
                || (probe != texts[i]
                    && looksLikeHeaderLine(probe, trackTitle: trackTitle, trackArtist: trackArtist, tags: tags))
            else { break }
            base[i] = true
        }
        // 夹心补漏:前后都被上面那些规则判成署名的那一行,自己也是署名,哪怕它的标签一张表都没收。治的是逐词枚举
        // 收不住的那些:单字乐器(「箫：水玥儿」,双字角色词那条规则按设计不收单字)、罕见职务(「项目协力：」
        // 「爱尔兰哨笛：」)、繁体写法(「編曲：」),以及词表刻意不收的「合唱：」「独白：」「男声：」—— 那几个词
        // 单独出现时可能是对唱分声部标记,夹在两条已确认署名之间时不可能是。
        //
        // 必须两侧都是署名:只要求一侧的话,紧跟头部署名的第一句真对白(selftest 钉着的「他说：我不走」)会被吃掉,
        // 见 08 章决策 16。形状判据复用 matchesStructuralCreditPattern,它自带说话人标签豁免(写死的男/女/合,
        // 加上这首歌自己认出来的演唱者名),对唱歌不会因为这条多丢一行。
        //
        // 只读上一轮的结果(base),不吃自己的输出:连着两行未知标签时不做链式扩散。多漏治一行,远好过多吃一句真歌词。
        var drop = base
        for i in base.indices.dropFirst().dropLast() where !base[i] {
            guard base[i - 1], base[i + 1] else { continue }
            guard matchesStructuralCreditPattern(texts[i], exemptions: speakerExemptions)
                || matchesLongRoleLabelCredit(texts[i]) else { continue }
            drop[i] = true
        }
        // 结尾的结束标记(「END」「The end~」),见 matchesEndMarkerLine。从最后一行往上,跳过已经判掉的行(结尾那段署名),
        // 碰到第一句别的就停:只认结尾,歌词中间唱的「The end」不动。给了起始时刻时,跟上一句没判掉的歌词起点隔不到
        // endMarkerMinGapMs 的不删(念出来的「The end」)。
        for i in drop.indices.reversed() where !drop[i] {
            guard matchesEndMarkerLine(texts[i]) else { break }
            if let starts = startsMs, starts.count == texts.count,
               let prev = drop.indices[..<i].last(where: { !drop[$0] }),
               starts[i] - starts[prev] < endMarkerMinGapMs {
                break
            }
            drop[i] = true
        }
        // 兜底闸门:展示过滤永远不把整份删空。全部行都被判成署名,说明判据碰上了没预料到的写法,这时整片空白比多显示
        // 几行职员表糟得多。跟引擎侧 isCreditOnlyLRC 的整份拒收是两回事:那边拒了还有别的源或纯音乐标记兜底,这边删空了
        // 就真的什么都没有。这道闸不管靠哪条规则判的都生效;整首只有职员表的候选该由引擎侧拒收,别为它削弱这道闸
        // (见 08 章「署名行过滤」第十三轮)。
        if drop.allSatisfy({ $0 }) && !texts.isEmpty {
            // 歌词标签只用来多认几行抬头,不能靠它把整份推到这道闸门上(那样职员表会整份放回来):
            // 带标签删空时按不带标签重判,见 08 章决策 38。texts 已归一化过,creditProbeText 再套一次不变。
            if tags != LRCParser.HeaderTags() {
                return strippingCreditLines(
                    texts, trackTitle: trackTitle, trackArtist: trackArtist, speakerExemptions: speakerExemptions,
                    startsMs: startsMs)
            }
            return texts.map { _ in false }
        }
        return drop
    }

    // 别按"从头尾向内扩展署名块"删 LRC:YRC 那样做是在读格式自带的 credit 块标记,LRC 没有标记,只能拿结构化形状去猜,
    // 紧跟头部署名的真对白(「他说：我不走」)会被吃掉。要做得看时间戳(署名块贴在开头几秒),不看文本形状。见 08 章决策 16。


    public init() {}

    /// load 全部入参的完整快照。它们是 load 输出的**全部**输入(load 不读引擎其它
    /// 状态),快照相等 到 解析/过滤/派生状态必然相等 到 可以整段跳过。
    private struct LoadFingerprint: Equatable {
        let lyrics, lyricsTr, lyricsRoma, lyricsYRC, lyricsBG, kanaDonor, kanaUser: String
        let romaUser: String
        let trackTitle, trackArtist: String
        let headerAliases: [LRCParser.HeaderIdentity]
        let romanizationScripts: RomanizationScripts
        let japaneseReading: JapaneseReadingStyle
        let songIsCantonese: Bool
        let songIsHokkien: Bool
        let lineBreaks: LineBreakOptions
        let creditLine: String
        let spokenText: Bool
        let silentUntilMs: Int?
    }
    private var loadedFingerprint: LoadFingerprint?

    /// 返回值:内容真的变了吗(false = 入参与上次完全一致,整段跳过)。
    ///
    /// 早退闸:enrich 缓存是全库单文件,引擎给别的歌写盘(专辑预取/译文回填/重打分)也会 bump mtime,调用方(reloadCurrentLyrics)
    /// 按 mtime 失效就会带着一字未变的入参反复调进来。不早退的话每次都全量重跑解析 + 署名过滤,还会清空 romanizer/wordGroup/
    /// segments 三个按行缓存,逐拍路径和 allLines 全部重算(日文逐字歌一次 10-40ms 主线程,正撞上 30Hz 填色渲染)。字符串 ==
    /// 在相等时要逐字节比,但几十 KB 也只是 µs 级。入参全等时保住全部缓存:输入相等则派生状态必然相等。
    @discardableResult
    public func load(
        lyrics: String, lyricsTr: String, lyricsRoma: String, lyricsYRC: String, lyricsBG: String = "",
        kanaDonor: String = "", kanaUser: String = "", romaUser: String = "",
        trackTitle: String = "", trackArtist: String = "", headerAliases: [LRCParser.HeaderIdentity] = [],
        romanizationScripts: RomanizationScripts = .default, japaneseReading: JapaneseReadingStyle = .romaji,
        songIsCantonese: Bool = false,
        songIsHokkien: Bool = false, lineBreaks: LineBreakOptions = .off, creditLine: String = "",
        spokenText: Bool = false, silentUntilMs: Int? = nil
    ) -> Bool {
        let fingerprint = LoadFingerprint(
            lyrics: lyrics, lyricsTr: lyricsTr, lyricsRoma: lyricsRoma, lyricsYRC: lyricsYRC, lyricsBG: lyricsBG,
            kanaDonor: kanaDonor, kanaUser: kanaUser, romaUser: romaUser,
            trackTitle: trackTitle, trackArtist: trackArtist, headerAliases: headerAliases,
            romanizationScripts: romanizationScripts, japaneseReading: japaneseReading, songIsCantonese: songIsCantonese,
            songIsHokkien: songIsHokkien, lineBreaks: lineBreaks, creditLine: creditLine, spokenText: spokenText,
            silentUntilMs: silentUntilMs)
        if fingerprint == loadedFingerprint { return false }
        loadedFingerprint = fingerprint
        self.romanizationScripts = romanizationScripts
        self.japaneseReading = japaneseReading
        self.songIsHokkien = songIsHokkien
        self.lineBreaks = lineBreaks
        self.creditLine = creditLine
        self.silentUntilMs = silentUntilMs
        // 逐字时间轴先过一遍合法性归一化(LyricTimelineNormalizer):字起点早于行首 /
        // 落在下一行开始之后的小偏差夹回来,乱序或偏差太大的行退化成均匀扫过。放在署名过滤之前——
        // 归一化要看相邻行的时间戳,得在完整的行列表上做。每次加载只记一行汇总日志。
        // 逐字数据始终解析:要不要逐字填色是悬浮歌词 / 灵动岛 / 菜单栏各自的开关,由各展示面在消费点把行压成整行
        // (`SyncedLyricLine.lineLevel`),引擎不替任何一个面做这个决定。
        let normalizedYRC = LyricTimelineNormalizer.normalize(YRCParser.parse(lyricsYRC))
        let yrc = Self.splittingHanWords(LyricWordClusters.mergingLineStarts(LyricWordClusters.merging(normalizedYRC.lines)))
        keptOverlapLineTimes = normalizedYRC.keptOverlapLineTimes
        if logsTimelineSummary { LyricTimelineNormalizer.logSummary(normalizedYRC.report, track: trackTitle) }
        // 过滤前先把整份的文本取出来判一次(结构化规则是整份粒度的,见
        // shouldApplyStructuralCreditFilter),不能逐行独立 filter。
        //
        // 两种来源都先各自解析+过滤出来,再决定用哪个 —— 不能无条件"有 YRC 就一定用
        // YRC":有些源给的逐字数据是**退化**的,只有寥寥几行、其中大半又被署名过滤判掉
        // (strippingCreditLines 对"整份都被判成署名"留了兜底,不会一行不剩,但退化到只剩
        // 一两行时,activeLine 取"时间戳 <= 当前位置的最后一行"会让整首歌卡在那一行上不动,
        // 看起来像歌词坏了)。
        //
        // 判据是**覆盖率**而不是"YRC 是否为空":逐字行数不到整行歌词的一半就认为它没覆盖
        // 这首歌,退回整行模式(整行歌词是完整的,只是没有逐字填色)。LRC 本身为空时没得选,
        // 仍然用逐字数据。
        // 这份歌词自己带的 [offset:]。先看 LRC 正文,为 0 再看 YRC —— 酷狗带非零值的条目,
        // .lrc 和 .yrc 两份文件头部都带着同一个值(KRC 母版转出来的两种形态),
        // 所以逐字模式同样要吃它;整行为空、只有逐字的条目也才有得可取。
        lrcOffsetMs = {
            let fromBase = LRCParser.parseOffsetMs(lyrics)
            return fromBase != 0 ? fromBase : LRCParser.parseOffsetMs(lyricsYRC)
        }()
        spatialAudioCue = LRCParser.parseSpatialAudioCue(lyrics) ?? LRCParser.parseSpatialAudioCue(lyricsYRC)
        // 整行这份跟逐字那份同样把行首的组合符号并回上一行:译文、罗马音按整行文字配到逐字行上,两边得是同一口径。
        let scannedBase = LRCParser.parseWithEndMarks(lyrics)
        let parsedBase = LyricWordClusters.mergingLineStarts(scannedBase.lines)
        // 演唱者标签要在署名过滤**之前**认出来,再回头当豁免喂给它 —— 顺序不能反:
        // 「每句都带标记」的对唱歌天然满足署名过滤"命中 ≥3 行且过半"的闸门,先过滤就是
        // 整首被删空(speakerLabels 那份写死名单也是同一个理由)。
        let baseTexts = parsedBase.map(\.text)
        let baseSpeakers = LyricDuet.speakers(in: baseTexts)
        // 正文两条路径(整行 / 逐字)各自认出来的演唱者标签的并集,下面剥译文和罗马音用。
        var allSpeakers = baseSpeakers
        // 抬头里的歌名 / 歌手也认这份歌词自己的 [ti:] / [ar:](整行那份优先,缺的从逐字那份补)。
        var lrcHeaderTags = LRCParser.headerTags(lyrics, lyricsYRC)
        lrcHeaderTags.aliases = headerAliases
        // 说话内容的转录(spokenText)没有署名块:不过滤,每一句都留着。一集有几千句,逐行过一遍规则要在主线程上花很久。见 08 章决策 80
        let baseDrop = spokenText ? baseTexts.map { _ in false } : Self.strippingCreditLines(
            baseTexts, trackTitle: trackTitle, trackArtist: trackArtist, tags: lrcHeaderTags,
            speakerExemptions: baseSpeakers, startsMs: parsedBase.map(\.timeMs))
        let filteredBase = zip(parsedBase, baseDrop).compactMap { $0.1 ? nil : $0.0 }
        // 被判成署名的那些**时间戳**。译文/罗马音跟着它走,见下面 romaLines/trLines 的注释。
        var creditTimesMs = Set(zip(parsedBase, baseDrop).compactMap { $0.1 ? $0.0.timeMs : nil })
        var creditTexts = zip(baseTexts, baseDrop).compactMap { $0.1 ? $0.0 : nil }
        var candidateWords: [LyricLineWords] = []
        if !yrc.isEmpty {
            // 逐字侧单独认一遍:同一首歌 .lrc 和 .yrc 的标记未必一致(有两份都带的,也有只有一份带的)。
            let texts = yrc.map { $0.words.map(\.text).joined() }
            let wordSpeakers = LyricDuet.speakers(in: texts)
            // 译文/罗马音要拿这一份去剥标签,而这两样**未必**跟着 LRC 走:只有逐字数据的
            // 条目 baseTexts 是空的,baseSpeakers 也就是空集。两边并起来才不会漏。
            allSpeakers.formUnion(wordSpeakers)
            let drop = spokenText ? texts.map { _ in false } : Self.strippingCreditLines(
                texts, trackTitle: trackTitle, trackArtist: trackArtist, tags: lrcHeaderTags,
                speakerExemptions: wordSpeakers, startsMs: yrc.map(\.timeMs))
            candidateWords = zip(yrc, drop).compactMap { $0.1 ? nil : $0.0 }
            creditTimesMs.formUnion(zip(yrc, drop).compactMap { $0.1 ? $0.0.timeMs : nil })
            creditTexts += zip(texts, drop).compactMap { $0.1 ? $0.0 : nil }
        }
        creditSongwriters = LyricSongwriters.names(fromCreditLines: creditTexts)
        usingWords = !candidateWords.isEmpty
            && (filteredBase.isEmpty || candidateWords.count * 2 >= filteredBase.count)
        // 对唱标记的剥离(见 LyricDuet)。两条路径都会剥掉行首标记、给出每行摆哪一边,
        // 并且把**独占一行的标记**(`[00:24.83]周杰伦：` 这种,剥完什么都不剩)整行丢掉 ——
        // 它带着自己的时间戳,不丢就是屏幕上凭空多出一句词(一行人名能在屏上挂二十几秒)。
        //
        // 过滤 sides 只能 filter+map,**不能用 compactMap**:元素本身就是 `Side?`,
        // 「第一个标记之前的行」正常值就是 nil,compactMap 会把它们连同被丢掉的行一起
        // 摘掉,sides 就比 lines 短一截、整条对唱归属集体错位一格。
        if usingWords {
            let plan = LyricDuet.planWords(candidateWords)
            let kept = zip(zip(plan.lines, plan.sides), plan.dropped).filter { !$0.1 }
            (wordLines, wordSides) = Self.mergingSameStart(kept.map { $0.0.0 }, sides: kept.map { $0.0.1 })
            baseLines = []
            baseSides = []
        } else {
            let plan = LyricDuet.plan(lineTexts: filteredBase.map(\.text))
            wordLines = []
            wordSides = []
            let kept = zip(zip(zip(filteredBase, plan.texts), plan.sides), plan.dropped)
                .filter { !$0.1 }
            (baseLines, baseSides) = Self.mergingSameStart(
                kept.map { LyricLine(timeMs: $0.0.0.0.timeMs, text: $0.0.0.1) }, sides: kept.map { $0.0.1 })
        }
        baseEndMarks = usingWords ? [] : scannedBase.endMarks
        // 译文和罗马音也要剥掉演唱者标签(理由见 LyricDuet.strippingKnownLabel):这两条
        // 是独立于正文的路径,`plan`/`planWords` 剥标签那一步它们走不到,不在这儿剥就没人剥。
        //
        // 署名行这两条也要跟着丢,但判据**不是重跑一遍署名过滤,而是认正文已经判掉的那些
        // 时间戳** —— 引擎的 assembleTranslationLRC 把每条译文/罗马音的时间戳原样从
        // 正文那一行抄过来(见下面 trTextByPlainText 的注释),所以"正文这一行是署名"直接就是
        // "它的译文/罗马音也是署名",不需要再判一次。
        //
        // 别把署名过滤直接跑在译文/罗马音的**文字**上,两个方向都会错(拿本机 7084 份
        // 附属文件 / 339098 行量过):
        //  - **漏的才是大头**:罗马音里的署名是拼音/粤拼(`qū： fāng dà tóng`、`zuò cí :
        //    fāng wén shān`),汉字角色词表一条都够不着 —— 这类光靠文字判会漏掉 12970 行,
        //    而认时间戳全都接得住。
        //  - **同时还会吃真歌词**:译文/罗马音里说话人标签被一起音译成 `hap6 ：`(合)、
        //    `naam4 ：`(男)、`Rap：`、`Y：`,形状跟署名一模一样,而 `allSpeakers` 是从**汉字**
        //    正文认出来的、对不上这些音译标签;真按文字判会多删 257 行,其中绝大多数是真歌词
        //    (`hap6 ： go1 jiu4 zai3`、`这就是我的命运：用一生去补偿`)。
        //
        // 同一个时间戳上如果还留着一行真歌词(整行和逐字两条路径都算),这个戳就不算署名 ——
        // 留下来的那行真歌词的译文/罗马音正挂在上面,丢了就是白丢一行。实测本机 7210 首里
        // 有 86 处这种撞车(多数是 `[00:00.00]` 上抬头行和第一句挤在一起)。
        creditTimesMs.subtract(filteredBase.map(\.timeMs))
        creditTimesMs.subtract(candidateWords.map(\.timeMs))
        // 背景人声不过时间轴归一化:那一步把词夹回行的起止之内,而背景人声本来就常常唱到主句结束之后。
        // 署名行被删掉的那几行主句,它们的背景人声按行头挂不上任何一行,自然就不显示。
        bgLines = LyricWordClusters.merging(YRCParser.parse(lyricsBG))
        overlapHoldEndMs = overlapHoldEnds()
        userRomaTexts = Set(UserReading.userLines(roma: lyricsRoma, digests: romaUser)
            .map { LyricDuet.strippingKnownLabel($0, speakers: allSpeakers) })
        romaLines = LRCParser.parse(lyricsRoma).filter { !creditTimesMs.contains($0.timeMs) }.map {
            LyricLine(timeMs: $0.timeMs, text: LyricDuet.strippingKnownLabel($0.text, speakers: allSpeakers))
        }
        trLines = LRCParser.parse(lyricsTr).filter { !creditTimesMs.contains($0.timeMs) }.map {
            LyricLine(timeMs: $0.timeMs, text: LyricDuet.strippingKnownLabel($0.text, speakers: allSpeakers))
        }
        // 内容匹配字典(查找细节见类头 trTextByPlainText 的注释)。用
        // filteredBase 而不是上面的 baseLines 属性——usingWords 为真时 baseLines 会被
        // 清空(供非逐字模式展示用,这里只是借它的"整行 LRC 解析结果"这份数据,跟
        // usingWords 无关,两者刻意不共用同一个数组)。
        //
        // 配对靠**精确** timeMs 相等,不是 nearestText 那种带容差的最近邻——引擎的
        // assembleTranslationLRC 生成译文/罗马音时,每一条写出来的时间戳都是原样从
        // filteredBase 对应那一行的 timeMs 抄过去的,不是"接近",是同一个数字。所以能
        // 100% 精确配对,不需要猜。
        //
        // 键用原文;带演唱者标签的行另按剥掉标签的文字补一个(见下面 addStrippedLabelKeys):显示行(plan / planWords 的输出)
        // 已经剥过标签,只按原文建的话对唱歌的带标签行查不到,只能退回就近兜底。
        do {
            let trPaired = Self.pairedSecondary(lines: filteredBase, secondary: trLines)
            let romaPaired = Self.pairedSecondary(lines: filteredBase, secondary: romaLines)
            (trTextByPlainText, trVariantsByKey) = Self.contentDictionary(lines: filteredBase, paired: trPaired)
            (romaTextByPlainText, romaVariantsByKey) = Self.contentDictionary(lines: filteredBase, paired: romaPaired)
            // 同一起点的几行显示时并成一行,先登记并起来那一行的键,下面的相邻两句拼接键不再盖它。
            Self.addSameStartKeys(into: &trTextByPlainText, lines: filteredBase, paired: trPaired)
            Self.addSameStartKeys(into: &romaTextByPlainText, lines: filteredBase, paired: romaPaired)
            // 逐字数据偶尔把相邻两句整行并成一行,它的键是两句键拼起来的:单句键查不到,
            // nearestText 又会挂上其中一句、甚至别的句子的译文。单句键登记完之后再补相邻两句的
            // 拼接键,已有同名键的不覆盖(真实单句永远优先)。见决策 18。
            Self.addAdjacentPairKeys(into: &trTextByPlainText, lines: filteredBase, paired: trPaired)
            Self.addAdjacentPairKeys(into: &romaTextByPlainText, lines: filteredBase, paired: romaPaired)
            Self.addStrippedLabelKeys(into: &trTextByPlainText, lines: filteredBase, secondary: trLines, speakers: allSpeakers)
            Self.addStrippedLabelKeys(into: &romaTextByPlainText, lines: filteredBase, secondary: romaLines, speakers: allSpeakers,
                                      transform: Self.droppingSpokenLabel)
            // 显示行的键要跟 translationText / romanizationText 收到的原文同一口径(displayLineText)。
            let displayKeys = (usingWords
                ? wordLines.map { ($0.timeMs, $0.words.map(\.text).joined()) }
                : baseLines.map { ($0.timeMs, $0.text) })
                .filter { !Self.isBareSpeakerTag($0.1) }
                .map { (timeMs: $0.0, key: Self.contentMatchKey($0.1)) }
            let baseKeys = filteredBase.flatMap { line -> [(timeMs: Int, key: String)] in
                let own = Self.contentMatchKey(line.text)
                let stripped = Self.contentMatchKey(LyricDuet.strippingKnownLabel(line.text, speakers: allSpeakers))
                return stripped == own ? [(line.timeMs, own)] : [(line.timeMs, own), (line.timeMs, stripped)]
            }
            let trDict = trTextByPlainText, romaDict = romaTextByPlainText
            trFallback = SecondaryLineFallback.plan(
                display: displayKeys, base: baseKeys, secondary: trLines, matched: { trDict[$0] != nil },
                adoptLengthRatio: 0.75...Double.infinity)
            romaFallback = SecondaryLineFallback.plan(
                display: displayKeys, base: baseKeys, secondary: romaLines, matched: { romaDict[$0] != nil },
                adoptLengthRatio: 1...1)
            // 源自带的罗马音给到的行不够多(romaSourceMinCoverage)时整首不用它、全部现算:缺的行不补是为了不混两种写法(见
            // romanizationText),可缺得多了整段副歌都没有读音,还不如统一换成现算的那份(10 章决策 41)。
            // 台语歌、粤语歌不清:客户端没有台罗和粤拼,清掉之后现算出来的是普通话拼音。
            if !songIsHokkien, !songIsCantonese, !romaLines.isEmpty {
                let displayTexts = usingWords
                    ? wordLines.map { ($0.timeMs, $0.words.map(\.text).joined()) }
                    : baseLines.map { ($0.timeMs, $0.text) }
                let fallback = romaFallback, romaSource = romaLines
                let coverage = Self.secondaryCoverage(
                    lines: displayTexts.filter { !Self.isBareSpeakerTag($0.1) && Romanizer.needsRomanization($0.1) },
                    found: { timeMs, text in
                        let key = Self.contentMatchKey(text)
                        if romaDict[key] != nil { return true }
                        if fallback.adopted[timeMs]?.key == key { return true }
                        if fallback.suppressed[timeMs] == key { return false }
                        return Self.nearestLine(romaSource, timeMs) != nil
                    })
                if let coverage, coverage < Self.romaSourceMinCoverage {
                    // 用户手改过的那几句留着。
                    let mine = userRomaTexts
                    romaLines = []
                    romaTextByPlainText = romaTextByPlainText.filter { mine.contains($0.value) }
                    romaVariantsByKey = romaVariantsByKey.filter { romaTextByPlainText[$0.key] != nil }
                    romaFallback = romaFallback.keepingAdopted(mine.contains)
                }
            }
        }
        // 罗马音该不该对这首歌生效、以及汉字按哪种语言读 —— 都按"整首歌"粒度判一次
        // (不逐行判:极少数纯汉字的日文行会被局部误判成中文,见 Romanizer.romanize 的注释)。
        //
        // 判定样本是**过滤掉署名行之后的正文**,不是原始的 lyrics/lyricsYRC 字段。
        //
        // 不能扫原始字段(含署名行)来判——中文歌的署名行里带日文原作者名是常态(如
        // 「词：れるりり」这类),若把署名行也算进"是否出现过假名",会把纯中文的翻唱歌
        // 误判成日文整首,连累用户关着的"中文罗马音"开关完全不起作用(闸看的是整首歌的
        // 语言),每一行中文的字都被按日语分词器强行注音。
        //
        // 用正文判还有一层好处:署名行本来就不是"这首歌唱的是什么语言"的证据,它说的是
        // "谁写的"。真正的日文歌正文里假名遍地,判定结果不变。
        let contentSample = filteredBase.map(\.text).joined(separator: "\n")
        let contentWordSample = candidateWords
            .map { $0.words.map(\.text).joined() }
            .joined(separator: "\n")
        // 两份正文都空(压根没歌词)时退回原始字段:没有正文可判时,原始字段是唯一的信息。
        let scriptSample: String = {
            if !contentSample.isEmpty { return contentSample }
            if !contentWordSample.isEmpty { return contentWordSample }
            return lyrics.isEmpty ? lyricsYRC : lyrics
        }()
        // 判据是**含假名的行占比**,不是"出现过假名没有"(改,理由见
        // Romanizer 里「整首歌 vs 一行」那段:中文歌引用一个日文词就会被整首判成日文,
        // 于是每行汉字都出日文音读)。这个整首歌级别的标记**只**给纯汉字行兜底用。
        songLooksJapanese = Romanizer.looksJapaneseSong(contentSample)
            || Romanizer.looksJapaneseSong(contentWordSample)
            || (contentSample.isEmpty && contentWordSample.isEmpty
                && (Romanizer.looksJapaneseSong(lyrics) || Romanizer.looksJapaneseSong(lyricsYRC)))
        // 整首歌的文字种类,给"按语言开关罗马音"兜底用(逐行判不出来的纯汉字行)。
        // 粒度/样本跟上面完全一致。
        songScript = Romanizer.songScript(of: scriptSample)
        hanLinesJapanese = songLooksJapanese && !Romanizer.hanLinesLookChinese(scriptSample)
        songTextSample = scriptSample
        // 粤语汉字跟普通话汉字长得一模一样,songScript(of:) 纯靠文字分析永远只会判成
        // .chinese——粤语这一档必须由调用方喂进来的外部信号(引擎的 SongLanguage
        // 真值)覆盖,不能指望从歌词文字里分析出来。只在判成 .chinese 时才覆盖:已经因为
        // 假名/谚文判成日文/韩文的行(比如粤语歌里引用了一句日文)不该被这个信号打断。
        // 判成韩文也盖:songScript(of:) 见到一个谚文就判韩文,粤语歌里一句韩文会让纯汉字行全按普通话走。
        if songScript == .chinese || songScript == .korean, songIsCantonese {
            songScript = .cantonese
        }
        // 整首判成别的语言、里面夹着泰文的也预热:词典第一次现解析约 45ms,读音在主线程上算。
        if songScript == .thai || ThaiRomanization.containsThai(lyrics) { ThaiRomanization.prewarm() }
        // 歌词源自带的假名标注(酷狗的 [kana:] 标签),不带时用引擎从别的源借来的那份(kanaDonor)。对不齐时
        // parse 返回 nil,读音自动退回形态分析 —— 见 KanaAnnotation 顶部注释里"半对半错比不标更糟"那段。
        // 用户在歌词管理里手改的那份(kanaUser)逐行优先。
        kanaAnnotation = KanaAnnotation.parse(lrc: lyrics, donor: kanaDonor, user: kanaUser)
        // 换歌词内容清空——见 romanizationText() 的缓存注释,纯粹是内存卫生考虑(避免
        // 常年挂着的进程把每一句听过的歌词文本都无限期缓存下去),不清空也不会算错,
        // 只是没必要让它跨曲目继续增长。
        romanizerFallbackCache.removeAll()
        residueCache.removeAll()
        wordGroupCache.removeAll()
        segmentsCache.removeAll()
        needsRomanizationCache.removeAll()
        // 换歌词内容后,按下标记忆化的"当前行/下一行"缓存必须一并失效 —— 新歌的同一个
        // 下标对应的是完全不同的内容,忘了这一步会把上一首歌的行当成这一首的返回出去。
        cachedActiveIdx = Int.min
        cachedActiveLine = nil
        cachedNextIdx = Int.min
        cachedNextText = nil
        cachedNextSide = nil
        cachedNextRomanization = nil
        cachedNextTranslation = nil
        cachedNextWordGroups = nil
        cachedLeadIdx = Int.min
        cachedLeadLine = nil
        lastScanIdx = Int.min
        for surface in LineBreakSurface.allCases { rebuildSegments(for: surface) }
        return true
    }

    private var songLooksJapanese = false
    /// 纯汉字行按日文读:日文歌,而且纯汉字行不是对照的中文翻译(`Romanizer.hanLinesLookChinese`)。
    /// 带假名的行的分词上下文仍看 `songLooksJapanese`。
    private var hanLinesJapanese = false
    private var songScript: LyricScript = .other
    /// 判 `songScript` 用的那份正文(去掉了署名行)。
    private var songTextSample = ""
    /// 台语(闽南语)歌:汉字行只显示条目里的台语读音(歌词源自带的,没有时引擎按词典标的台罗),开关是 `.hokkien`;
    /// 客户端不现算:这边的汉字罗马音只有普通话拼音和粤拼,按普通话读台语是错的读音(「袂」台语读 bē,拼音是 mèi)。
    /// 引擎那边普通话拼音不留(见 lyrimuse-engine/hokkien.go、hokkienroma.go、tailo.go)。日文 / 韩文行照常。
    private var songIsHokkien = false
    private var romanizationScripts: RomanizationScripts = .default
    private var japaneseReading: JapaneseReadingStyle = .romaji

    /// 这一行该不该标罗马音:由它的文字种类和用户开关共同决定。`.other`(拉丁/泰文/西里尔…)不受管辖,始终允许。
    ///
    /// 按行而不是按整首歌:一首中文歌里引用的日文行(「サヨナラ」)该按日文开关走、出罗马字,同一首歌的中文行该按中文开关走
    /// (默认关 → 不显示)。按整首歌判只能二选一:要么中文行被塞注音,要么中日混唱歌的日文行一起丢掉罗马音。判定本身在
    /// Romanizer.script(ofLine:song:)。
    private func romanizationAllowed(for line: String) -> Bool {
        let script = Romanizer.script(ofLine: line, song: songScript)
        if songIsHokkien, script == .chinese { return romanizationScripts.contains(.hokkien) }
        guard let option = script.option else {
            return true
        }
        return romanizationScripts.contains(option)
    }

    /// 这一行按假名标读音:读音样式选了假名、这一行走日文读音(判据同 `Romanizer.lineReading`)。混排行里要换回原文的
    /// 中文片段(`masksHanRuns`)不带假名,整行、逐词都照抄原文,日文片段照样标。
    private func readsAsKana(_ line: String) -> Bool {
        japaneseReading == .kana && Romanizer.readsAsJapanese(line, songLooksJapanese: hanLinesJapanese)
    }

    /// 这一行里的**中文片段**要不要换回原文 —— 只对混排行(行内既有假名又有汉字)有意义。
    ///
    /// 上面那道 `romanizationAllowed` 管的是整行:见到假名就确证这一行是日文,整行归
    /// **日文**开关。但混排行里的中文片段不是日文,`Romanizer.japaneseSegments` 默认把它们
    /// 渲染成拼音(见 `HanRunReading`)——日文开关开着、拼音开关关着时那份拼音照样被整行
    /// 放出去,拼音开关就落空了。判真时片段按 `.original` 渲染,只留日文片段的罗马字。
    ///
    /// 整首歌像日文时不适用:那种歌里的汉字读的是日语音读(`applyCodeSwitchFallback`
    /// 本来就只在 `!songLooksJapanese` 时跑),本来就归日文开关,跟拼音无关。
    /// 粤语歌的汉字片段查粤拼那一档 —— 判据跟 `script(ofLine:song:)` 对纯汉字行的分派
    /// 一致(汉字本身分不出普通话还是粤语,只能信 songScript 这个外部信号)。
    private func masksHanRuns(in line: String) -> Bool {
        guard !songLooksJapanese, Romanizer.looksJapanese(line), Romanizer.containsHan(line),
            !Romanizer.looksJapaneseSentence(line)
        else { return false }
        return songIsHokkien || !romanizationScripts.contains(songScript == .cantonese ? .cantonese : .chinese)
    }
    private var kanaAnnotation: KanaAnnotation?
    /// 用户在歌词管理 / 歌词文件夹里手改过的那几句读音(`lyrics_roma_user` 指纹对得上的):照原样显示,不套源读音那几道修正,
    /// 整份因覆盖不够弃用时也留着;日文逐字行的逐词读音按它标。没改的句子照旧。见 10 章决策 119。
    private var userRomaTexts: Set<String> = []

    public var hasContent: Bool { usingWords ? !wordLines.isEmpty : !baseLines.isEmpty }
    /// 现在显示的是逐字时间轴。
    public var showsWordTiming: Bool { usingWords && !wordLines.isEmpty }
    /// 对着声音听要的那几样:显示着的行、逐字时间(没有逐字时空的)、判语言用的文字种类和样本。时间是歌词自己的,没加任何偏移。
    public struct AlignmentLyrics: Sendable {
        public let lines: [LyricLine]
        public let words: [LyricLineWords]
        public let script: LyricScript
        public let isHokkien: Bool
        public let sample: String
    }

    public var alignmentLyrics: AlignmentLyrics {
        AlignmentLyrics(lines: baseLines, words: usingWords ? wordLines : [], script: songScript, isHokkien: songIsHokkien, sample: songTextSample)
    }

    /// 这首歌的语言(遥测用),没有能显示的歌词时为 nil。拉丁字母这类要系统认语言,慢,别在主线程上调。
    public var telemetryLanguage: TelemetrySongLanguage? {
        telemetryLanguageSample.map { TelemetrySongLanguage(script: $0.script, text: $0.text) }
    }
    /// 判语言要的整首文字种类和正文样本,没有能显示的歌词时为 nil。只取值不判,主线程上拿它、到后台再判。
    public var telemetryLanguageSample: (script: LyricScript, text: String)? {
        hasContent ? (songScript, songTextSample) : nil
    }

    /// 说话人标签独立成行、冒号后没有真内容(如「合：」,YRC 里逐字数据把标签拆成
    /// 「合」+「：」两个字、共享同一个时间戳,见 usingWords 分支的注释)——
    /// 这类标签行往往只有一百多毫秒,紧挨着后面那句真歌词(同一次
    /// "合唱开始"标注),`nearestText` 的 700ms 容差下两行都会独立地就近认领同一条翻译/
    /// 罗马音,视觉上连续两行显示同一句中文——真正拥有这条词条的是后面那句真歌词
    /// (时间戳几乎重合,天然更近),标签行本身在译文/罗马音源文件里根本没有对应词条。
    /// 复用 speakerLabels(职员表过滤那份豁免名单,同一个"合/男/女/…"集合),但这里用途
    /// 相反:那边判定"这行该不该被当署名删掉",这里判定"这行有没有资格去抢一条近邻词条"。
    private static func isBareSpeakerTag(_ text: String) -> Bool {
        // 先按字节筛掉没有冒号的行(0x9A 是「：」的末字节),逐字符找只留给剩下的。
        guard text.utf8.contains(where: { $0 == 0x3A || $0 == 0x9A }),
              let sep = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = text[text.startIndex..<sep].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: sep)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty && speakerLabels.contains(String(label))
    }

    /// 起点完全相同的相邻几行并成一行(边取第一行的)。同一个起点上的两行,按「最后一个起点 ≤ 当前位置」
    /// 找当前行时前一行永远轮不到;逐字模式下它的末字还会被 `KaraokeFill.tailClamped` 按「下一行紧接着
    /// 就开始」压到最短。过滤署名 / 剥掉独占一行的演唱者标签之后还撞在一起的,多是同一句被拆成两截、
    /// 或者一截零时长的碎片,并起来显示最接近原意。
    static func mergingSameStart(_ lines: [LyricLine], sides: [LyricDuet.Side?]) -> ([LyricLine], [LyricDuet.Side?]) {
        guard lines.count > 1 else { return (lines, sides) }
        var outLines: [LyricLine] = []
        var outSides: [LyricDuet.Side?] = []
        for (i, line) in lines.enumerated() {
            if let last = outLines.last, last.timeMs == line.timeMs {
                let sep = needsJoinSpace(last.text, line.text) ? " " : ""
                outLines[outLines.count - 1] = LyricLine(timeMs: last.timeMs, text: last.text + sep + line.text)
                continue
            }
            outLines.append(line)
            outSides.append(i < sides.count ? sides[i] : nil)
        }
        return (outLines, outSides)
    }

    /// 逐字版:词按原顺序接上,接缝处该有空格就补在前一截最后一个词上(词的时间不动)。
    static func mergingSameStart(_ lines: [LyricLineWords], sides: [LyricDuet.Side?]) -> ([LyricLineWords], [LyricDuet.Side?]) {
        guard lines.count > 1 else { return (lines, sides) }
        var outLines: [LyricLineWords] = []
        var outSides: [LyricDuet.Side?] = []
        for (i, line) in lines.enumerated() {
            if let last = outLines.last, last.timeMs == line.timeMs {
                var words = last.words
                if let tail = words.last,
                   needsJoinSpace(tail.text, line.words.first?.text ?? "") {
                    words[words.count - 1] = LyricWord(startMs: tail.startMs, durationMs: tail.durationMs,
                                                       text: tail.text + " ")
                }
                outLines[outLines.count - 1] = LyricLineWords(timeMs: last.timeMs, words: words + line.words)
                continue
            }
            outLines.append(line)
            outSides.append(i < sides.count ? sides[i] : nil)
        }
        return (outLines, outSides)
    }

    /// 两截拼起来时中间要不要补空格:任一侧本来就有空白、或接缝两边有汉字 / 假名时不补。
    public static func needsJoinSpace(_ a: String, _ b: String) -> Bool {
        guard let x = a.unicodeScalars.last, let y = b.unicodeScalars.first else { return false }
        if x.properties.isWhitespace || y.properties.isWhitespace { return false }
        return !(CharacterSet.hanLike.contains(x) || CharacterSet.hanLike.contains(y))
    }

    /// 带演唱者标签的行,按剥掉标签的文字再登记一个键,已有的不盖(同一句重复出现时照旧用不带标签那几行的那条)。认不准的不补,
    /// 留给就近兜底:那个时间戳上有好几行副行(对唱两声部同一刻各一行,按时间只取得到其中一行),或者同一句几次出现配的副行
    /// 不一样(重复的那几次各带各的和声译文,按内容只能给成同一条)。
    static func addStrippedLabelKeys(into dict: inout [String: String], lines: [LyricLine], secondary: [LyricLine],
                                     speakers: Set<String>, transform: (String) -> String = { $0 }) {
        guard !speakers.isEmpty, !secondary.isEmpty else { return }
        var countByTime: [Int: Int] = [:]
        var textByTime: [Int: String] = [:]
        for s in secondary {
            countByTime[s.timeMs, default: 0] += 1
            textByTime[s.timeMs] = s.text
        }
        var found: [String: Set<String>] = [:]
        for line in lines {
            let stripped = LyricDuet.strippingKnownLabel(line.text, speakers: speakers)
            guard stripped != line.text else { continue }
            let key = contentMatchKey(stripped)
            guard !key.isEmpty, dict[key] == nil, countByTime[line.timeMs] == 1,
                  let value = textByTime[line.timeMs], !value.isEmpty else { continue }
            found[key, default: []].insert(transform(value))
        }
        for (key, values) in found where values.count == 1 {
            dict[key] = values.first
        }
    }

    /// 源读音开头念出来的演唱者标签(「cài：」「giu1 ：」「v 1 :」)去掉:冒号落在前 16 个字符里才算,后面没东西时原样留着。
    static func droppingSpokenLabel(_ roma: String) -> String {
        guard let colon = roma.prefix(16).firstIndex(where: { $0 == ":" || $0 == "：" }) else { return roma }
        let rest = roma[roma.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? roma : rest
    }

    /// 把相邻两句整行的拼接键登记进内容匹配字典,值是两句各自配到的译文 / 罗马音用空格连起来(只有一句有就只用那一句,
    /// 两句配到的是同一条只留一份)。已有同名键的不覆盖。`paired` 是 `pairedSecondary` 的输出。
    static func addAdjacentPairKeys(into dict: inout [String: String], lines: [LyricLine], paired: [String?]) {
        guard lines.count >= 2, paired.count == lines.count else { return }
        for i in 0..<(lines.count - 1) {
            guard let joined = joinedDistinct([paired[i], paired[i + 1]].compactMap { $0 }) else { continue }
            let a = contentMatchKey(lines[i].text), b = contentMatchKey(lines[i + 1].text)
            guard !a.isEmpty, !b.isEmpty, dict[a + b] == nil else { continue }
            dict[a + b] = joined
        }
    }

    /// 同一句原文某一次出现时配到的副行。
    struct SecondaryOccurrence: Equatable {
        let timeMs: Int
        let text: String
    }

    /// 每一行整行按精确起点配到的副行(译文 / 罗马音),跟 `lines` 一一对应。同一起点有几行整行、副行也是几条时按先后
    /// 一一配(引擎生成副行时同一起点的几行各写一条);条数对不上时这一起点的副行按先后拼成一条(相邻重复的只留一份),
    /// 给这一起点的每一行。
    public static func pairedSecondary(lines: [LyricLine], secondary: [LyricLine]) -> [String?] {
        guard !secondary.isEmpty else { return Array(repeating: nil, count: lines.count) }
        var byTime: [Int: [String]] = [:]
        for line in secondary { byTime[line.timeMs, default: []].append(line.text) }
        var linesAt: [Int: Int] = [:]
        for line in lines { linesAt[line.timeMs, default: 0] += 1 }
        var seen: [Int: Int] = [:]
        return lines.map { line -> String? in
            guard let texts = byTime[line.timeMs] else { return nil }
            let k = seen[line.timeMs, default: 0]
            seen[line.timeMs] = k + 1
            if texts.count == linesAt[line.timeMs], k < texts.count {
                return texts[k].isEmpty ? nil : texts[k]
            }
            return joinedDistinct(texts)
        }
    }

    /// 内容键 → 副行(同一句出现几次时取最后一次的),以及几次出现配的副行不止一种的那些键每次出现的(起点, 副行)。
    static func contentDictionary(lines: [LyricLine], paired: [String?])
        -> (byKey: [String: String], variants: [String: [SecondaryOccurrence]])
    {
        var byKey: [String: String] = [:]
        var occurrences: [String: [SecondaryOccurrence]] = [:]
        for (line, value) in zip(lines, paired) {
            guard let value else { continue }
            let key = contentMatchKey(line.text)
            guard !key.isEmpty else { continue }
            byKey[key] = value
            occurrences[key, default: []].append(SecondaryOccurrence(timeMs: line.timeMs, text: value))
        }
        return (byKey, occurrences.filter { Set($0.value.map(\.text)).count > 1 })
    }

    /// 同一起点的几行整行显示时并成一行(`mergingSameStart`),它的内容键是这几行的键接起来;登记成这几行配到的副行
    /// 按先后用空格连起来(相邻重复的只留一份)。已有同名键的不覆盖。
    static func addSameStartKeys(into dict: inout [String: String], lines: [LyricLine], paired: [String?]) {
        guard paired.count == lines.count else { return }
        var i = 0
        while i < lines.count {
            var j = i + 1
            while j < lines.count, lines[j].timeMs == lines[i].timeMs { j += 1 }
            if j - i > 1 {
                let key = lines[i..<j].map { contentMatchKey($0.text) }.joined()
                if !key.isEmpty, dict[key] == nil, let joined = joinedDistinct(paired[i..<j].compactMap { $0 }) {
                    dict[key] = joined
                }
            }
            i = j
        }
    }

    /// 几条副行用空格连起来,空的跳过、相邻重复的只留一份;一条都不剩时为 nil。
    static func joinedDistinct(_ parts: [String]) -> String? {
        var out: [String] = []
        for part in parts where !part.isEmpty && part != out.last { out.append(part) }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    /// 同一句原文几次出现里,起点离 `timeMs` 最近的那次配的副行。
    static func nearestOccurrence(_ occurrences: [SecondaryOccurrence], to timeMs: Int) -> String? {
        occurrences.min { abs($0.timeMs - timeMs) < abs($1.timeMs - timeMs) }?.text
    }

    /// 译文查找的统一入口,说话人标签行不认领(理由见 isBareSpeakerTag 的注释)。先按这一行的原文精确查 trTextByPlainText
    /// (不依赖任何时间戳,不受 YRC/LRC 时间基准不一致影响),查不到(对唱歌被剥过说话人标记的行、或这行内容跟服务端 LRC
    /// 字面对不上)才退回 nearestText 时间最近邻。带替换字符 U+FFFD 的译文行(源里存坏了、字节已经丢了)不挂,见 10 章决策 74。
    private func translationText(timeMs: Int, plainText: String) -> String? {
        guard !Self.isBareSpeakerTag(plainText),
              let found = translationCandidate(timeMs: timeMs, plainText: plainText),
              !Self.translationRestatesOriginal(found, plainText),
              !found.unicodeScalars.contains("\u{FFFD}") else { return nil }
        return found
    }

    private func translationCandidate(timeMs: Int, plainText: String) -> String? {
        let key = Self.contentMatchKey(plainText)
        if let byContent = trTextByPlainText[key] {
            return trVariantsByKey[key].flatMap { Self.nearestOccurrence($0, to: timeMs) } ?? byContent
        }
        // 补上的先查:被判不挂的行也会进补漏,补上了就用补上的那条。
        if let adopted = trFallback.adopted[timeMs], adopted.key == key { return adopted.text }
        if trFallback.suppressed[timeMs] == key { return nil }
        return nearestText(trLines, timeMs)
    }

    /// 译文只是把原文照抄了一遍:两边去掉标点空白、转小写后相同,或者再一起转成简体(跟引擎 `scriptVariantKey`
    /// 同一张 OpenCC 表)后相同。只认完全相同,不认差一两个字:日文「红莲の弓矢」译成「红莲的弓矢」是真翻译。
    /// 见 10 章决策 37。
    private static func translationRestatesOriginal(_ translation: String, _ original: String) -> Bool {
        let tr = contentMatchKey(translation)
        guard !tr.isEmpty else { return false }
        let orig = contentMatchKey(original)
        if tr == orig { return true }
        func hasHan(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.hanLike.contains($0) } }
        guard hasHan(tr), hasHan(orig) else { return false }
        return contentMatchKey(OpenCCT2S.toSimplified(translation)) == contentMatchKey(OpenCCT2S.toSimplified(original))
    }

    private func nearestText(_ arr: [LyricLine], _ t: Int, tolerance: Int = 700) -> String? {
        Self.nearestLine(arr, t, tolerance: tolerance)?.text
    }

    /// 源自带的罗马音至少要给到这么多要标读音的行,才照它显示(见 load 里用它的那段)。本机全库按显示时的查法量:日文、韩文歌
    /// 除了三首(6%、58%、58%)都在 90% 以上,中文歌 4893 首在 90% 以上、21 首低于 80%。
    static let romaSourceMinCoverage = 0.8

    /// 这些行里有几成能从源自带的那一轨拿到(`found` 按显示时的查法判)。一行都没有时为 nil。
    static func secondaryCoverage(lines: [(Int, String)], found: (Int, String) -> Bool) -> Double? {
        guard !lines.isEmpty else { return nil }
        return Double(lines.filter { found($0.0, $0.1) }.count) / Double(lines.count)
    }

    /// 离 `t` 最近、不超过 `tolerance` 的那一行。`SecondaryLineFallback` 按它判「就近会挂上哪一条」,两边必须是同一个函数。
    static func nearestLine(_ arr: [LyricLine], _ t: Int, tolerance: Int = 700) -> LyricLine? {
        // 数组按 timeMs 升序(LRCParser.parse 尾部 sorted),二分找插入点、只比较左右邻居——
        // 复杂度 O(log n),避免 allLines 构建时每行都线性扫一遍。
        // 语义:`d <= bestDiff` 是后见者胜 —— 同距并列取时间戳更晚的那条,同时间戳重复取
        // 排在最后的那条(selftest 对拍钉着这条不变式)。
        guard !arr.isEmpty else { return nil }
        // upperBound:第一个 timeMs > t 的下标。
        var lo = 0
        var hi = arr.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if arr[mid].timeMs > t { hi = mid } else { lo = mid + 1 }
        }
        var best: LyricLine?
        var bestDiff = tolerance
        if lo > 0 {
            // arr[lo-1] 已是"timeMs <= t 里最后一条"——同时间戳重复天然取最后一条。
            let d = t - arr[lo - 1].timeMs
            if d <= bestDiff { bestDiff = d; best = arr[lo - 1] }
        }
        if lo < arr.count {
            let d = arr[lo].timeMs - t
            if d <= bestDiff {
                // 右侧同时间戳的重复也要取最后一条(旧扫描后见者胜)。
                var r = lo
                while r + 1 < arr.count, arr[r + 1].timeMs == arr[lo].timeMs { r += 1 }
                best = arr[r]
            }
        }
        return best
    }

    // 罗马音字段的服务端来源 + 客户端兜底组合:romaLines 完全为空(这首歌整体就没有服务端罗马音)时才现算兜底,不在"这一行
    // 没匹配上、但别的行有"这种局部空档里现算:混着展示"服务端标注的几行"+"现算兜底的几行"观感不一致,不如那一行没有罗马音。
    //
    // 按 plainText 记忆化:activeLine(atMs) 由 LocalPlaybackSource.fastTick() 每一拍都调,没有服务端罗马音的歌(比如纯英文
    // 歌词)不缓存的话每一拍都重跑一遍 Romanizer.romanize() 的 ICU 音译,主线程每拍白做字符串音译,悬浮窗/歌词窗口的进度会
    // 跟不上播放。同一句歌词文本只在第一次真正算一遍。
    private var romanizerFallbackCache: [String: String?] = [:]

    /// 按行缓存「这一行要不要标读音」(见 Romanizer.needsRomanization)。romanizationText 每一拍都
    /// 被调用,ICU 音译不便宜,理由同 romanizerFallbackCache。
    private var needsRomanizationCache: [String: Bool] = [:]

    private func lineNeedsRomanization(_ line: String) -> Bool {
        if let cached = needsRomanizationCache[line] { return cached }
        let needs = Romanizer.needsRomanization(line)
        needsRomanizationCache[line] = needs
        return needs
    }

    private func romanizationText(timeMs: Int, plainText: String) -> String? {
        // 这道闸必须在**服务端字段之前**。用户关掉某种语言的罗马音,意思是"别给我看",
        // 不是"别去现算" —— 只拦客户端兜底的话,服务端恰好给了 lyrics_roma 的那些歌照样
        // 会显示,开关就成了个看运气的东西。
        guard romanizationAllowed(for: plainText) else { return nil }
        // 同一个"标签行抢近邻词条"的坑,见 isBareSpeakerTag 的注释——罗马音跟译文共用
        // 同一套 nearestText+700ms 容差,症状对称。
        guard !Self.isBareSpeakerTag(plainText) else { return nil }
        // 这一行本来就是拉丁字母(英文句子、已经是罗马字的行),读音只会是原文再抄一遍 —— 跟下面现算
        // 兜底里 Romanizer.romanize「音译是无操作就不给」同一口径,这道闸把它提到源自带的罗马音前面:
        // Apple Music 给韩英混唱歌的整首音译连英文行也配了一行(照抄原文,有的还带上背景人声的括号),
        // 不拦的话英文句子底下会多出一行几乎一样的英文。
        guard lineNeedsRomanization(plainText) else { return nil }
        // 读音样式选了假名:日文行一律现算假名,源自带 / 预生成的那份是罗马字,不用。
        if readsAsKana(plainText) { return computedReading(plainText) }
        if let written = userRoma(timeMs: timeMs, plainText: plainText) { return written }
        // 混排行要把中文片段换回原文时,源自带/预生成那份整行罗马音用不了:它是**完整版**
        // (生成侧一律按拼音渲染中文片段、不看开关 —— 开关随时能改,按开关生成的话用户
        // 一打开拼音,存量几千首就得全部回补),而且是拼好的一整个字符串,事后切不出
        // 哪一段对应中文片段。这种行绕过整段来源查找,直接现算一份过滤过的。
        // 代价是这一行的展示跟导出的 `.roma.lrc` 不一致 —— 那正是"生成完整、展示按开关
        // 过滤"这条分工的应有之义。
        if !masksHanRuns(in: plainText) {
            // 内容匹配优先,理由跟 translationText 那段一致(同一个 trTextByPlainText/
            // romaTextByPlainText 的建法,对称处理)。
            switch storedRoma(timeMs: timeMs, plainText: plainText) {
            case .line(let stored): return sourceReading(stored, for: plainText)
            case .suppressed: return nil
            case .none: break
            }
            // 中文 / 粤语歌的读音轨只管汉字行(粤拼查不到假名、谚文),里面一行日文 / 韩文 / 泰文这些没有对应,照常现算。
            let foreignLine = (songScript == .cantonese || songScript == .chinese)
                && (Romanizer.looksJapanese(plainText) || Romanizer.containsHangul(plainText)
                    || (!Romanizer.containsHan(plainText) && WorldRomanization.dominantFamily(plainText) != nil))
            guard romaLines.isEmpty || foreignLine else { return nil }
        }
        // 不在这里替用户决定"中文不要拼音":那是用户自己的开关(上面的 romanizationAllowed,中文默认关)。绝大多数中文歌没有
        // 服务端 lyrics_roma,用户打开中文罗马音时,能出拼音的唯一途径就是这里的客户端兜底。
        return computedReading(plainText)
    }

    private enum StoredRoma { case line(String), suppressed, none }

    /// 缓存里挂在这一行上的读音:内容匹配优先,再看兜底计划(采用 / 压掉),最后按时间就近。
    private func storedRoma(timeMs: Int, plainText: String) -> StoredRoma {
        let key = Self.contentMatchKey(plainText)
        if let byContent = romaTextByPlainText[key] {
            let occurrence = romaVariantsByKey[key].flatMap { Self.nearestOccurrence($0, to: timeMs) }
            return .line(occurrence ?? byContent)
        }
        if let adopted = romaFallback.adopted[timeMs], adopted.key == key { return .line(adopted.text) }
        if romaFallback.suppressed[timeMs] == key { return .suppressed }
        return nearestText(romaLines, timeMs).map(StoredRoma.line) ?? .none
    }

    /// 挂在这一行上的读音是用户手改过的那句时给它,不是给 nil。
    private func userRoma(timeMs: Int, plainText: String) -> String? {
        guard !userRomaTexts.isEmpty, case .line(let stored) = storedRoma(timeMs: timeMs, plainText: plainText),
              userRomaTexts.contains(stored) else { return nil }
        return stored
    }

    /// 源给这一行的读音:照源给的,补上没转的原文片段。没有中文成分的日文、韩文行(没有汉字;带假名的行在日文歌里
    /// 且汉字都是日文字集里的,或者是一整句日文),补完是按中文给的(`SourceReadingResidue.readsAsChinese`:源把汉字按普通话读了,或者给的是中文谐音字)时整行现算。
    /// 中日、中韩混排的行里中文部分本来就标拼音,照源给的。见 10 章决策 57。
    private func sourceReading(_ source: String, for line: String) -> String? {
        let filled = fillingResidue(source, line: line)
        let noChinese = Romanizer.looksJapanese(line)
            ? !Romanizer.containsHan(line) || (songLooksJapanese && Romanizer.kanjiAllJapanese(line))
                || Romanizer.looksJapaneseSentence(line)
            : Romanizer.containsHangul(line) && !Romanizer.containsHan(line)
        if noChinese, SourceReadingResidue.readsAsChinese(filled, original: line),
            let computed = computedReading(line)
        {
            return computed
        }
        // 日文行源给的 / 存着的预生成读音里单独成词的标点贴到相邻的词上,跟现算同一个写法;缓存里的原样不动。
        // 韩文、中文行不动:逐词读音按整行罗马音的词跟原文对(`readingSpans`)。见 10 章决策 76。
        guard Romanizer.readsAsJapanese(line, songLooksJapanese: hanLinesJapanese) else { return filled }
        return Romanizer.attachingPunctuation(filled)
    }

    /// 源读音里没转的原文片段按现算补上(`SourceReadingResidue`)。按源读音行缓存:每一拍都调。
    private var residueCache: [String: String] = [:]

    /// 日文歌里按日文读的行,片段里的汉字、假名按日文分词读,开关跟整行走(调用方已按整行判过):孤立的一个简体字
    /// 单独判会判成中文写的(`looksChineseWritten`),拼音关着时留原文、开着时补成普通话。其余片段单独判开关、单独现算。
    private func fillingResidue(_ source: String, line: String) -> String {
        let japaneseLine = songLooksJapanese && Romanizer.readsAsJapanese(line, songLooksJapanese: hanLinesJapanese)
        let cacheKey = japaneseLine ? "ja\u{1F}" + source : source
        if let cached = residueCache[cacheKey] { return cached }
        let patched = SourceReadingResidue.patched(source) { residue in
            if japaneseLine, !Romanizer.containsHangul(residue),
                Romanizer.containsHan(residue) || Romanizer.looksJapanese(residue)
            {
                return Romanizer.lineReading(
                    residue, songLooksJapanese: true, songScript: songScript,
                    segments: cachedJapaneseSegments(for: residue), japaneseLine: true)
            }
            guard romanizationAllowed(for: residue) else { return nil }
            // 客户端没有粤拼,粤语歌的汉字现算出来是普通话拼音。
            if songScript == .cantonese, Romanizer.containsHan(residue) { return nil }
            return computedReading(residue)
        }
        residueCache[cacheKey] = patched
        return patched
    }

    /// 背景人声那一行的读音:只现算。源自带 / 预生成的罗马音按主句的时间挂,同一个时间点取到的是主句那一行。
    private func backgroundRomanizationText(_ background: [SyncedLyricWord]?) -> String? {
        guard let words = SyncedLyricLine.backgroundDisplayWords(background) else { return nil }
        let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        guard romanizationAllowed(for: text), lineNeedsRomanization(text) else { return nil }
        return computedReading(text)
    }

    /// 客户端现算的整行读音:读音样式选了假名的日文行出假名,其余走 `Romanizer.lineReading`。按行文本缓存。
    private func computedReading(_ plainText: String) -> String? {
        if songIsHokkien, Romanizer.script(ofLine: plainText, song: songScript) == .chinese { return nil }
        if let cached = romanizerFallbackCache[plainText] { return cached }
        if readsAsKana(plainText) {
            let result = Romanizer.kanaReading(plainText, segments: cachedJapaneseSegments(for: plainText))
            romanizerFallbackCache[plainText] = result
            return result
        }
        // songLooksJapanese 仍然要传进去:它决定走日语形态分析还是 ICU 音译(汉字在两种语言里读音完全不同,见 Romanizer.romanize
        // 的注释)。
        // 日文行的整行读音从 segmentsCache 派生,与 wordGroups 共用同一次分词。读音优先级跟 Romanizer.romanize 一致
        // (particleLatin > 假名标注 > 分词器转写 > 原文,尾部同走 mergeSokuon,见 Romanizer.readingFromSegments),selftest 有
        // 两者一致的断言。派生不出读音(整行拉丁/读音等于原文)时退到 ICU 音译。
        // 判定阶梯本体在 `Romanizer.lineReading`,别在这里再写一份:引擎侧的 `lyrics-romanize` helper 预生成 `lyrics_roma` 时走的
        // 是同一个函数,两份实现一旦漂开,同一首歌"装了缓存"和"现算"的读音就会不一样,而且不报错。selftest 有闸。
        //
        // `cachedJapaneseSegments(for:)` 作为 @autoclosure 传进去,只有真的走日语分支时才求值。
        let result = Romanizer.lineReading(
            plainText,
            songLooksJapanese: hanLinesJapanese,
            songScript: songScript,
            segments: cachedJapaneseSegments(for: plainText))
        romanizerFallbackCache[plainText] = result
        return result
    }

    // 行文本 → 分词片段。romanizationText(整行读音兜底)和 wordGroups(逐词罗马音)各要一份同一行的分词结果,按行缓存一份共用。
    // 两个消费方各有自己的门(整行读音走 Romanizer.lineReading 的判据,逐词走 wordGroups 里的 japaneseLine),缓存放在两道门
    // 之前、由各自的门决定用不用,不能拿 wordGroupCache 的结果顶替分词结果:逐词分不出组(nil)时整行读音照样要分词。
    private var segmentsCache: [String: [Romanizer.JapaneseSegment]] = [:]

    /// 缓存 key 只有行文本,而片段读音还取决于 `romanizationScripts`(见 masksHanRuns)——
    /// 靠的是开关改了必然走 `load()`:它是 `LoadFingerprint` 的一部分,指纹不等就整段重跑,
    /// 这三个按行缓存一起清空。别把开关从 load 的入参里挪走,那会让这份缓存跨开关变化存活。
    private func cachedJapaneseSegments(for line: String) -> [Romanizer.JapaneseSegment] {
        if let cached = segmentsCache[line] { return cached }
        let segs = Romanizer.japaneseSegments(
            line, marks: kanaAnnotation?.marks(forLine: line) ?? [],
            songLooksJapanese: songLooksJapanese,
            hanRuns: masksHanRuns(in: line) ? .original : .latin)
        segmentsCache[line] = segs
        return segs
    }

    // 行文本 → 词组。跟 romanizerFallbackCache 同样按行缓存:同一行在播放期间会被反复
    // 查询(逐拍定位 + 每帧填色),分词是纯 CPU 活,不该每次重算。
    private var wordGroupCache: [String: [SyncedLyricWordGroup]?] = [:]

    /// 没有逐字时间的一句按读音分组,给预览把读音对到字上(`LyricsPreviewText.rows`)。每个字当成一个「词」
    /// (时间是假的,只占位),走跟逐字行同一条 `wordGroups`:怎么分、用哪份读音跟歌词窗口的逐词标注一致。
    /// 这一行不标读音、或字数跟音节对不上时为 nil。
    public func romanizationGroups(lineText: String, timeMs: Int) -> [SyncedLyricWordGroup]? {
        let words = lineText.enumerated().map { SyncedLyricWord(text: String($1), startMs: timeMs + $0, durationMs: 1) }
        return wordGroups(for: words, line: lineText)
    }

    /// 把逐字词按读音分好组,并给每组配上罗马音——日文按分词器的片段边界并组,中文/粤语
    /// 按字数一一对应(见 buildWordGroups 的分支注释)。
    ///
    /// 日文关键点是**整行一次性分词**再按 UTF-16 范围对回去,而不是逐词单独求读音 ——
    /// 日文读音吃上下文,单独喂「明日」和放在句子里给出的读音可能不一样。
    ///
    /// 边界不对齐是常态:酷狗的逐字常常一个汉字一个词,而分词器眼里「いつか」是一个词。
    /// 所以一个片段横跨几个词时就把这几个词并成一组(下面那段罗马音标在整组底下);反过来
    /// 一个词里落进好几个片段时,把这些片段的读音拼起来给这一个词。
    /// `line` 由调用方传入(= words.map(\.text).joined()):activeLine/allLines 本来就要为
    /// romanizationText 拼这一份,这里复用,别再拼第二遍。
    /// `lineTimeMs`:这一行的起点,整行读音按它查(「不挂 / 补上的」两张表按行起点记);不给按首词起点(断句拆出来的段)。
    private func wordGroups(for words: [SyncedLyricWord], line: String, lineTimeMs: Int? = nil) -> [SyncedLyricWordGroup]? {
        guard !words.isEmpty else { return nil }
        // 缓存 key 必须带上时间身份(首词 startMs),不能只按行文本:词组里内嵌绝对时间戳,副歌重复句(同文本、不同时间)只按
        // 文本缓存会让第二次出现拿到第一次的时间轴,逐词罗马音那一组从一开始就显示成已唱满。segmentsCache/romanizerFallbackCache
        // 只存文本派生物、与时间无关,仍按纯文本共享。
        // 词数也进 key:按宽度断句会把同一句按字重新分组,词的粒度不同,分出来的组也不同。
        // 整行的逐字时间也进 key:同一行有几种时间版本(歌词窗口保留真重叠的原始时间,单行展示面压末字、拉回越界的字),
        // 首词起点、词数、文本都一样,只按这三样会让后建的那一版拿到先建那一版的时间。
        var timing = Hasher()
        for w in words {
            timing.combine(w.startMs)
            timing.combine(w.durationMs)
        }
        let lookupMs = lineTimeMs ?? words[0].startMs
        let key = "\(words[0].startMs)|\(words.count)|\(lookupMs)|\(timing.finalize())|\(line)"
        if let cached = wordGroupCache[key] { return cached }
        // 逐词读音受同一道按语言开关的管辖 —— 关掉某种语言的罗马音之后,逐字歌词下面
        // 也不该再标读音。哪种语言能真的标出来(日文分词 / 中文粤语一字一音节)由
        // buildWordGroups 内部按 segments/hanRomanization 是否非空决定。
        let allowed = romanizationAllowed(for: line)
        let script = Romanizer.script(ofLine: line, song: songScript)
        // 按日文分词逐词标:有假名,或者没有假名但这一行归日文(日文歌里的纯汉字行、汉字夹英文的行,
        // `looksChineseWritten` 判成中文写的除外,那种归 .chinese)。没有假名的行还要整行有读音:源自带读音轨却没给这一行
        // (标题行、源当中文跳过的句子)时整行不标,逐词也不标。见 10 章决策 80。
        let japaneseLine = Romanizer.looksJapanese(line)
            || (Romanizer.containsHan(line) && script == .japanese
                && romanizationText(timeMs: lookupMs, plainText: line) != nil)
        // 分词结果与 romanizationText 共用 segmentsCache;门先于分词,门不开就不白分。
        var segments: [Romanizer.JapaneseSegment]? =
            (allowed && japaneseLine) ? cachedJapaneseSegments(for: line) : nil
        // 这一句读音是用户写的:逐词按它标,对不上就不分组、整行显示用户写的。
        if let segs = segments, !readsAsKana(line), let written = userRoma(timeMs: lookupMs, plainText: line)
        {
            guard let adopted = UserReading.segments(segs, adoptingReading: written) else {
                wordGroupCache[key] = .some(nil)
                return nil
            }
            segments = adopted
        }
        // 中文/粤语/韩语的逐字(逐词)对齐:只在这一行确证不是日文行时
        // (segments 为 nil,日文优先)才取整行罗马音——直接复用 romanizationText 那套
        // "内容匹配优先 + 时间兜底 + ICU 现算兜底"完整优先级链,不能自己另起一份简化版,
        // 否则两处一旦命中不一致,画面上会出现"整行罗马音"跟"逐字/逐词罗马音"文字对不上
        // 的诡异情况。哪种语言真能标出来(字数/词数对不对得上)由 buildWordGroups 内部判定。
        var hanRoma: String?
        var koreanRoma: String?
        if allowed, segments == nil {
            if script == .chinese || script == .cantonese {
                hanRoma = romanizationText(timeMs: lookupMs, plainText: line)
            } else if script == .korean {
                koreanRoma = romanizationText(timeMs: lookupMs, plainText: line)
            }
        }
        let result = Self.buildWordGroups(
            words: words, line: line, japanese: allowed, japaneseLine: japaneseLine,
            marks: kanaAnnotation?.marks(forLine: line) ?? [],
            segments: segments, hanRomanization: hanRoma, koreanRomanization: koreanRoma,
            songLooksJapanese: songLooksJapanese, kana: readsAsKana(line))
        wordGroupCache[key] = result
        return result
    }

    // nonisolated static:纯函数,不碰引擎自身状态,selftest 直接覆盖。
    //
    // 三条独立路径,互斥,按优先级尝试:
    // - 日文:分词器切出变长片段,片段跟逐字词的边界不对齐时把几个词并成一组
    //   (见 mergeSegmentsIntoWordGroups)——「いつか」分词器眼里是一个词,逐字数据却
    //   常常一字一词。
    // - 中文/粤语(hanRomanization):汉字没有"一个字对应半个词"的歧义,
    //   引擎生成拼音/粤拼时就是**严格一字一音节、空格分隔**(见 jyutping.go
    //   toJyutpingLine 的注释),不需要分词,直接按下标一一配对(空白词不算字、
    //   不占音节,见下面那段);一个词里有好几个字时按每个词的音节数切读音
    //   (`hanSyllableCount`),两种数法都对不上时保守放弃,让视图退回整行罗马音,不猜、不硬凑。
    // - 韩语(koreanRomanization):一个谚文音节一个片段(Romanizer.koreanSegments),
    //   逐字词横跨几个音节时复用同一套合并算法。
    //
    // `japaneseLine`:这一行按日文分词,调用方按整首歌判过(没有假名的纯汉字行要看整首歌);不给时只认行内有假名。
    public static func buildWordGroups(
        words: [SyncedLyricWord], line: String, japanese: Bool,
        japaneseLine: Bool? = nil,
        marks: [KanaAnnotation.Mark] = [],
        segments: [Romanizer.JapaneseSegment]? = nil,
        hanRomanization: String? = nil,
        koreanRomanization: String? = nil,
        songLooksJapanese: Bool = true,
        kana: Bool = false
    ) -> [SyncedLyricWordGroup]? {
        if japanese, japaneseLine ?? Romanizer.looksJapanese(line) {
            // segments 非 nil 时是调用方(引擎的 segmentsCache)预分好的同一行结果,别再分一遍。
            let segs = segments ?? Romanizer.japaneseSegments(
                line, marks: marks, songLooksJapanese: songLooksJapanese)
            return mergeSegmentsIntoWordGroups(words: words, segs: segs, kana: kana)
        }
        if let hanRomanization, !hanRomanization.isEmpty {
            let tokens = hanRomanization.split(separator: " ", omittingEmptySubsequences: true)
            // 空白词不参与配对。酷狗一类的逐字数据会把句中的空格切成一个独立的零时长词,而粤拼/拼音行里空格只是音节分隔符、
            // 不产出任何音节:
            //   [149664,8560](149664,768,0)随…(151192,1496,0)荡(152688,0,0) (152688,792,0)多…
            //   ceoi4 cyu3 dong6 do1 bing1 laang5 Wooh
            // 前者 9 个词(两个是纯空格)、后者 7 个音节,按 words.count 直接比永远差这几个,整行退回整行罗马音。空格不是字,
            // 不该占一个音节的位置。空白词只是不配音节,不能从 groups 里丢掉:它们得原样留着占位,否则画出来的词与词之间就
            // 没了那个空格(退回整行的那条路同样把空格当一个词画)。
            let sungIndices = words.indices.filter {
                !words[$0].text.trimmingCharacters(in: .whitespaces).isEmpty
            }
            guard !sungIndices.isEmpty else { return nil }
            var romaByIndex: [Int: String] = [:]
            // 先按每个词占几个音节切:逐字数据常把几个字并成一个词(Apple Music 的粤语歌:「望」「住 」
            // 「我怎麼敢去」「唱」…),读音仍是一字一音节,一个词下面标它那几个音节;标点词不占音节。
            // 数不对再退回一词一音节。见 10 章决策 69。
            let counts = words.map { hanSyllableCount($0.text) }
            if counts.reduce(0, +) == tokens.count {
                var cursor = 0
                for (i, n) in counts.enumerated() where n > 0 {
                    romaByIndex[i] = tokens[cursor ..< cursor + n].joined(separator: " ")
                    cursor += n
                }
            } else if tokens.count == sungIndices.count {
                for (i, token) in zip(sungIndices, tokens) { romaByIndex[i] = String(token) }
            } else {
                return nil
            }
            return words.indices.map { i in
                SyncedLyricWordGroup(id: i, words: [words[i]], romanization: romaByIndex[i])
            }
        }
        if let koreanRomanization, !koreanRomanization.isEmpty,
           let segs = Romanizer.koreanSegments(line, romanization: koreanRomanization)
        {
            return mergeSegmentsIntoWordGroups(words: words, segs: segs)
        }
        return nil
    }

    /// 中文行里一个逐字词含好几个汉字时(Apple Music 常把「我怎麼敢去」记成一个词),按时长均分拆成一字一个词,
    /// 逐词读音才能一个音节标在一个字下面。汉字等宽,均分后填色扫过的速度跟整段一样。只拆全是汉字的词,
    /// 词首、词尾的空白跟着第一个、最后一个字走;行里有假名或谚文时整行不拆。见 10 章决策 70。
    public static func splittingHanWords(_ lines: [LyricLineWords]) -> [LyricLineWords] {
        lines.map { line in
            guard line.words.contains(where: { hanCore(of: $0.text) != nil }),
                  !line.words.contains(where: { $0.text.unicodeScalars.contains(where: isKanaOrHangul) })
            else { return line }
            var words: [LyricWord] = []
            for w in line.words {
                guard let (leading, chars, trailing) = hanCore(of: w.text) else {
                    words.append(w)
                    continue
                }
                let n = chars.count
                for (i, c) in chars.enumerated() {
                    let start = w.startMs + w.durationMs * i / n
                    let end = w.startMs + w.durationMs * (i + 1) / n
                    let text = (i == 0 ? leading : "") + String(c) + (i == n - 1 ? trailing : "")
                    words.append(LyricWord(startMs: start, durationMs: end - start, text: text))
                }
            }
            return LyricLineWords(timeMs: line.timeMs, words: words, durationMs: line.durationMs)
        }
    }

    /// 词去掉首尾空白后是两个以上汉字(每个字一个码位)时,返回首空白、各字、尾空白;否则 nil。
    private static func hanCore(of text: String) -> (String, [Character], String)? {
        let leading = String(text.prefix { $0.isWhitespace })
        let rest = text.dropFirst(leading.count)
        let trailing = String(rest.reversed().prefix { $0.isWhitespace }.reversed())
        let chars = Array(rest.dropLast(trailing.count))
        guard chars.count >= 2, chars.allSatisfy({
            $0.unicodeScalars.count == 1 && $0.unicodeScalars.first!.properties.isIdeographic
        }) else { return nil }
        return (leading, chars, trailing)
    }

    private static func isKanaOrHangul(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F,
             0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: true
        default: false
        }
    }

    /// 一个逐字词在拼音 / 粤拼行里占几个音节:每个汉字一个,一串连着的字母、数字(含撇号)算一个,
    /// 标点和空白不占。跟引擎生成读音的切法一致(jyutping.go `toJyutpingLine`)。
    public static func hanSyllableCount(_ text: String) -> Int {
        var count = 0
        var inRun = false
        for scalar in text.unicodeScalars {
            let props = scalar.properties
            if props.isIdeographic {
                count += 1
                inRun = false
            } else if props.isAlphabetic || props.numericType != nil
                        || (inRun && (scalar == "'" || scalar == "\u{2019}")) {
                if !inRun { count += 1 }
                inRun = true
            } else {
                inRun = false
            }
        }
        return count
    }

    /// 把"片段"(带 UTF16 范围和读音)跟逐字词按边界合并成组——日语/韩语共用同一套算法,
    /// 片段是怎么来的(分词器 vs 按空格切词)对这段逻辑透明,它只关心 UTF16 范围。
    ///
    /// 边界不对齐是常态:酷狗的逐字常常一个字一个词,而片段(日语的词/韩语的空格分词)
    /// 可能横跨好几个逐字词。所以一个片段跨过这一组的右边界时就把下一个词也吃进来
    /// (下面那段罗马音标在整组底下);反过来一个词里落进好几个片段时,把这些片段的
    /// 读音拼起来给这一个词。
    /// `kana`:读音样式选了假名 —— 每组标它里面含汉字的片段去掉送假名的平假名(`Romanizer.furigana`),
    /// 不含汉字的组不标。
    private static func mergeSegmentsIntoWordGroups(
        words: [SyncedLyricWord], segs: [Romanizer.JapaneseSegment], kana: Bool = false
    ) -> [SyncedLyricWordGroup]? {
        guard !segs.isEmpty else { return nil }

        var starts: [Int] = []
        var cursor = 0
        for w in words {
            starts.append(cursor)
            cursor += w.text.utf16.count
        }

        let lineUnits = kana ? Array(words.map(\.text).joined().utf16) : []
        var groups: [SyncedLyricWordGroup] = []
        var i = 0
        while i < words.count {
            var j = i
            var end = starts[j] + words[j].text.utf16.count
            // 有片段跨过这一组的右边界 → 把下一个词也吃进来,直到边界落在片段之间。
            var grew = true
            while grew {
                grew = false
                for seg in segs where seg.utf16Start < end && seg.utf16End > end {
                    guard j + 1 < words.count else { break }
                    j += 1
                    end = starts[j] + words[j].text.utf16.count
                    grew = true
                    break
                }
            }
            let start = starts[i]
            let inGroup = segs.filter { $0.utf16Start < end && $0.utf16End > start }
            if kana {
                let readings = inGroup.compactMap { seg -> String? in
                    guard let k = seg.kana, seg.utf16End <= lineUnits.count else { return nil }
                    let piece = String(utf16CodeUnits: Array(lineUnits[seg.utf16Start..<seg.utf16End]), count: seg.utf16Length)
                    return Romanizer.furigana(piece, reading: k)
                }
                groups.append(SyncedLyricWordGroup(
                    id: groups.count, words: Array(words[i...j]),
                    romanization: readings.isEmpty ? nil : readings.joined()))
                i = j + 1
                continue
            }
            // 标点片段不标读音:只有标点的组读音格留空,词带着标点(「よ」」)只标词的读音。见 10 章决策 76。
            let latins = inGroup.map(\.latin).filter { !$0.isEmpty && !Romanizer.isPunctuationOnly($0) }
            let joined = latins.isEmpty ? nil : Romanizer.joinLatin(latins)
            // 组里混进的纯拉丁词(中日韩歌词夹的英文单词)读音就是它自己 —— 跟原文一模一样
            // 没有信息增量,不该占一行重复自己。这条判据在整行罗马音那一层本来就有
            // (Romanizer.readingFromSegments 的 `joined != text`),这里是把它下沉到逐词这一级——
            // 混合语言行整行判据不会触发(韩文部分读音确实不同),必须逐组各自比对。只差标点、空白的也算一样。
            let groupText = words[i...j].map(\.text).joined().trimmingCharacters(in: .whitespaces)
            let romanization = joined.map { Self.letterKey($0) == Self.letterKey(groupText) } == true ? nil : joined
            groups.append(SyncedLyricWordGroup(
                id: groups.count,
                words: Array(words[i...j]),
                romanization: romanization))
            i = j + 1
        }
        // 一组罗马音都配不上(整行都是拉丁字母之类)时当作没有,让视图退回整行罗马音。
        return groups.contains { $0.romanization != nil } ? groups : nil
    }

    /// 只留字母、数字、汉字假名这些「字」,去掉标点和空白:逐词读音跟原文只差标点空白时算没有信息增量。
    private static func letterKey(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0.properties.isIdeographic
        }))
    }

    // ---- 逐拍热路径的两级省功 --------------------------
    //
    // ① 定位扫描提前 break:baseLines/wordLines 都按 timeMs 升序(LRCParser/YRCParser 解析时排序),越过 posMs 之后剩余迭代
    //    必然无效,`for … where` 会把整个数组扫到尾。
    // ② 构建结果按行下标记忆化:activeLine 每次调用都全量重建 SyncedLyricLine(词数组 map、两次整行字符串拼接、罗马音/译文
    //    各一次最近邻扫描),而 fastTick 每一拍都调它,换行几秒才发生一次,约 99% 的 tick 构建完即被调用方的 != 比较丢弃。下标
    //    没变直接返回上一次的同一个实例,构建和深比较(String/Array 共享存储走同一性快路径)一起塌缩掉。缓存只在 load()(换歌词
    //    内容)时失效;offsetMs 只影响"落在哪一行"的判定、不影响某一行的内容,所以偏移变化天然安全。
    private var cachedActiveIdx = Int.min
    private var cachedActiveLine: SyncedLyricLine?
    private var cachedNextIdx = Int.min
    private var cachedNextText: String?
    private var cachedNextSide: LyricDuet.Side?
    /// 前奏/间奏「•••」下方那句(没有当前行陪衬时)要按正常行的规格展示罗马音/译文——
    /// 随 text/side 同一次记忆化,不额外多扫一遍数组。
    private var cachedNextRomanization: String?
    private var cachedNextTranslation: String?
    private var cachedNextWordGroups: [SyncedLyricWordGroup]?
    // 单行展示面的「领先行」独立占一个槽:它跟 activeIdx 只在提前量窗口里
    // 不同(下标差 1),共用一个槽的话那段时间里两个下标每 tick 互相踢缓存,上面那段注释
    // 描述的塌缩("约 99% 的 tick 构建完即被丢弃")就整个失效 —— 而 lineAt 的构建正是
    // tailClamped + wordGroups + 两次最近邻扫描,每一拍跑两遍是这个仓库栽过的那类
    // 热路径回归。失效点跟上面两组一致(load() 里一起清)。
    private var cachedLeadIdx = Int.min
    private var cachedLeadLine: SyncedLyricLine?

    /// 最后一个 timeMs <= posMs 的行下标,没有则 -1。数组必须按 timeMs 升序。
    private static func lastIndex(atOrBefore posMs: Int, times: (Int) -> Int, count: Int) -> Int {
        var idx = -1
        for i in 0 ..< count {
            if times(i) > posMs { break }
            idx = i
        }
        return idx
    }

    // ③(审计追加)定位扫描的单调窗口记忆化:播放位置单调推进,~99% 的 tick
    //   落在上次命中行的 [timeMs[idx], timeMs[idx+1]) 窗口内,O(1) 验证即返回,不必每次
    //   从下标 0 重扫。验证失败(seek/换行/offset 变化)回退全量扫,语义不变。Int.min =
    //   无效(load() 时与 cachedActiveIdx 同点失效)。
    private var lastScanIdx = Int.min

    private func activeIndexCorrected(_ posMs: Int) -> Int {
        let count = usingWords ? wordLines.count : baseLines.count
        let time: (Int) -> Int =
            usingWords ? { self.wordLines[$0].timeMs } : { self.baseLines[$0].timeMs }
        if lastScanIdx >= -1, lastScanIdx < count {
            // 窗口两端:idx == -1 表示"还没到第一行"(下界天然成立);idx == count-1 表示
            // 最后一行(上界天然成立)。
            let lowOK = lastScanIdx == -1 || time(lastScanIdx) <= posMs
            let highOK = lastScanIdx + 1 >= count || time(lastScanIdx + 1) > posMs
            if lowOK && highOK { return lastScanIdx }
        }
        let idx = Self.lastIndex(atOrBefore: posMs, times: time, count: count)
        lastScanIdx = idx
        return idx
    }

    public func activeLine(atMs rawPosMs: Int) -> SyncedLyricLine? {
        lineAt(activeIndexCorrected(rawPosMs + effectiveOffsetMs))
    }

    /// activeLine 的按下标本体(记忆化缓存所在)。tickQuery 与 activeLine 共用。
    private func lineAt(_ idx: Int) -> SyncedLyricLine? {
        if idx == cachedActiveIdx { return cachedActiveLine }
        let line = buildLine(idx)
        cachedActiveIdx = idx
        cachedActiveLine = line
        return line
    }

    /// 单行展示面的「领先行」取词(见 CompactLyricLead)。绝大多数时刻它等于 activeIdx,
    /// 直接吃 active 那个槽;只有在提前量窗口里才落到自己的槽上。
    private func leadLineAt(_ idx: Int) -> SyncedLyricLine? {
        if idx == cachedActiveIdx { return cachedActiveLine }
        if idx == cachedLeadIdx { return cachedLeadLine }
        let line = buildLine(idx)
        cachedLeadIdx = idx
        cachedLeadLine = line
        return line
    }

    /// lineAt / leadLineAt 共用的构建本体(不碰缓存)。
    private func buildLine(_ idx: Int) -> SyncedLyricLine? {
        let line: SyncedLyricLine?
        if idx < 0 {
            line = nil
        } else if usingWords {
            let nextStart = idx + 1 < wordLines.count ? wordLines[idx + 1].timeMs : nil
            // 这一行给只有一行位置的展示面(悬浮歌词 / 灵动岛 / 菜单栏)用,下一行开始就换走:跟下一行
            // 重叠着唱的行照规则 3 压回去,跟归一化保留重叠之前一样。歌词窗口用 windowWords,不走这里。
            let ln: LyricLineWords
            if let nextStart, keptOverlapLineTimes.contains(wordLines[idx].timeMs) {
                ln = LyricTimelineNormalizer.singleLineForm(wordLines[idx], nextStart: nextStart)
            } else {
                ln = wordLines[idx]
            }
            // 末字的填色终点压到"换行前一点",理由见 KaraokeFill.tailClamped(实测约四成的行
            // 会出现"最后一点不走完就换行")。必须在 wordGroups 之前做 —— 逐词罗马音那一组
            // 的填色跟着同一份时长走。
            let words = KaraokeFill.tailClamped(
                ln.words.map { w in
                    SyncedLyricWord(text: w.text, startMs: w.startMs, durationMs: w.durationMs)
                },
                nextLineStartMs: nextStart)
            // 整行文本只拼一次:romanizationText / wordGroups / plainText 三个消费方共用。
            let joined = words.map(\.text).joined()
            line = SyncedLyricLine(
                romanization: romanizationText(timeMs: ln.timeMs, plainText: joined),
                translation: translationText(timeMs: ln.timeMs, plainText: joined),
                mainText: nil,
                words: words,
                wordGroups: wordGroups(for: words, line: joined, lineTimeMs: ln.timeMs),
                side: wordSides.indices.contains(idx) ? wordSides[idx] : nil,
                plainText: joined,
                backgroundWords: backgroundWords(forLineAt: ln.timeMs)
            )
        } else {
            let ln = baseLines[idx]
            line = SyncedLyricLine(
                romanization: romanizationText(timeMs: ln.timeMs, plainText: ln.text),
                translation: translationText(timeMs: ln.timeMs, plainText: ln.text),
                mainText: ln.text,
                words: nil,
                wordGroups: nil,
                side: baseSides.indices.contains(idx) ? baseSides[idx] : nil,
                plainText: ln.text,
                backgroundWords: backgroundWords(forLineAt: ln.timeMs)
            )
        }
        return line
    }

    /// fastTick 每一拍的打包查询:当前行/下一句预览/行下标/间奏下标要的是同一个 posMs 的同一次定位,这里下标只算一次,
    /// 几个值一起返回。
    public struct TickResolution {
        public let index: Int?
        /// 歌词窗口的**滚动锚**下标 —— AM 的滚动先于染色(对拍):一句
        /// 唱完、下一句还没开始的空档里,页面已经滚到下一句的位置,只是还没给它染色。
        /// 染色/加粗/虚化仍看 index,滚动看这个;非空档时刻两者相等。语义见
        /// scrollLeadIndex(activeIdx:posMs:)。
        public let scrollIndex: Int?
        /// 跟当前行重叠着、还没唱完的前几行(升序),歌词窗口把它们跟当前行一起点亮。只收真重叠
        /// (见 overlapHoldEndMs),时间轴误差造成的一点点越界不算。平时是空数组。
        public let overlappingIndices: [Int]
        public let line: SyncedLyricLine?
        /// 单行展示面(灵动岛 / 菜单栏)该显示的那一行 —— 跟 line 的区别是**唱完就切走**:
        /// 本行唱完之后它指向下一句(提前量,给跟唱用),长间奏中段则是 nil。规则与两条
        /// 保守边界见 CompactLyricLead。
        ///
        /// 跟 scrollIndex 不是一回事,别合并:那个服务多行列表(间奏里有「•••」可停靠,
        /// 所以窗口结束前才领先),这个服务单行(没地方停,已经唱完的句子不该继续占着)。
        public let compactLine: SyncedLyricLine?
        /// compactLine == nil 的两种成因要分开:这个为 true 表示"本行唱完了、下一句还早"
        /// (调用方画 ♪);为 false 表示压根还没有可显示的行(还没到第一句/没歌词),那种
        /// 空态由调用方各自既有的分支接管(搜索中/无歌词/广告…)。
        public let compactPlaceholder: Bool
        /// compactLine **总共会显示多久**(毫秒),nil = 算不出来。菜单栏跑马灯拿它配速 ——
        /// 显示窗口跟 currentLineDwellSeconds 那套不一样了,用错会让长句在长间奏前滚不完
        /// (比改动前更糟)。算法与理由见 CompactLyricLead.displayDurationMs。
        public let compactDwellMs: Int?
        /// compactLine **出现之后、开唱之前**那段"已显示但还没染色"的提前量(毫秒),
        /// nil = 没有可显示的行。菜单栏跑马灯拿它当"起步前至少等多久" —— 没染色就不该滚,
        /// 算法与理由见 CompactLyricLead.leadInMs。跟 compactDwellMs 同一个"出现"原点。
        public let compactLeadInMs: Int?
        public let nextText: String?
        /// 下一行摆在哪一边(见 SyncedLyricLine.side)。**独立于 `line.side` 算**——对唱歌
        /// 交替演唱时,下一句的演唱者往往跟当前句不是同一位,不能假定它继承当前行的边。
        public let nextSide: LyricDuet.Side?
        /// 下一行的罗马音/译文——跟 `line?.romanization`/`line?.translation` 同一对查找函数、
        /// 同一套语言/标签闸算出来的,不是简化版。`line` 为 nil(前奏/间奏「•••」下方没有
        /// 当前行陪衬)时,那句其实是接下来的第一句本身,该按正常行的规格展示这两项。
        public let nextRomanization: String?
        public let nextTranslation: String?
        /// 下一行的逐词分组(同 `SyncedLyricLine.wordGroups`,同一个 `wordGroups(for:line:)` 算出来)。
        /// `line` 为 nil 时悬浮歌词拿它把罗马音标到每个词底下,跟这一句变成当前行之后的排版一致。
        public let nextWordGroups: [SyncedLyricWordGroup]?
        public let gapIndex: Int?
        /// `gapIndex` 的不设门槛版本(见 `gapWindow(after:applyMinimumDuration:)`)——`line`
        /// 为 nil 时悬浮歌词拿它兜底画「•••」,不看这段间隔够不够格进歌词窗口的 `gapMarkers()`。
        public let rawGapWindow: LyricsGapWindow?
    }

    /// - Parameter trackEndMs: 这首歌有多长(毫秒)。**只**给最后一句的显示窗口兜底 ——
    ///   引擎自己不知道曲长,不给的话最后一句的 compactDwellMs 恒为 nil,得由上层退回
    ///   `currentLineDwellSeconds`。那条退路有两个毛病(审出):① 它按
    ///   `currentLineIndex` 取行,而提前量窗口里那是**已经唱完的上一句** —— 拿错基数;
    ///   ② 它的值在开唱那一刻(currentLineIndex 前进)会**突变**,于是 pacing 变、
    ///   plan 变、滚动被重装 —— 而首停含提前量,重装等于把提前量再等一遍,最后一句可能
    ///   整段唱完都不滚。喂进曲长之后最后一句的窗口也是行常量,这两件事一起消失。
    public func tickQuery(atMs rawPosMs: Int, trackEndMs: Int? = nil) -> TickResolution {
        let posMs = rawPosMs + effectiveOffsetMs
        // 曲长是播放时间,行起点是歌词时间(播放时间 + 总偏移):换到同一条时间轴上再给最后一句兜底。
        let trackEndMs = trackEndMs.map { $0 + effectiveOffsetMs }
        let idx = activeIndexCorrected(posMs)
        let gap: Int?
        if let window = gapWindow(after: idx), posMs >= window.start, posMs < window.end {
            gap = idx
        } else {
            gap = nil
        }
        // 不设门槛的原始窗口,给悬浮歌词兜底用(见 TickResolution.rawGapWindow 头注)——
        // 跟 `gap` 各自独立算一遍(不是"gap 为 nil 时才算":门槛只影响 gap,不影响这个)。
        let rawGap: LyricsGapWindow?
        if let window = gapWindow(after: idx, applyMinimumDuration: false), posMs >= window.start, posMs < window.end {
            rawGap = LyricsGapWindow(startMs: window.start, endMs: window.end)
        } else {
            rawGap = nil
        }
        // 单行展示面的取词:跟上面的 index/scrollIndex 共用同一次定位,不再扫一遍数组。
        let compact = CompactLyricLead.resolve(
            activeIdx: idx, posMs: posMs,
            lineEndMs: gapLineEndMs(at: idx),
            nextStartMs: gapLineStartMs(at: idx + 1))
        let compactLine: SyncedLyricLine?
        let compactPlaceholder: Bool
        let compactDwellMs: Int?
        let compactLeadInMs: Int?
        switch compact {
        case .line(let i):
            compactLine = leadLineAt(i)
            compactPlaceholder = false
            // fallbackEndMs 只在最后一句用得上(见 displayDurationMs 的 vanish 三级兜底)。
            // 调用方给了曲长就用它 —— 见 trackEndMs 那段:不给的话最后一句要走上层那条
            // 错基数、还会在开唱那一刻突变的退路。
            compactDwellMs = gapLineStartMs(at: i).flatMap { start in
                CompactLyricLead.displayDurationMs(
                    prevLineEndMs: gapLineEndMs(at: i - 1),
                    startMs: start,
                    lineEndMs: gapLineEndMs(at: i),
                    nextStartMs: gapLineStartMs(at: i + 1),
                    fallbackEndMs: trackEndMs)
            }
            compactLeadInMs = gapLineStartMs(at: i).map { start in
                CompactLyricLead.leadInMs(prevLineEndMs: gapLineEndMs(at: i - 1), startMs: start)
            }
        case .placeholder:
            compactLine = nil
            compactPlaceholder = true
            compactDwellMs = nil
            compactLeadInMs = nil
        }
        let next = nextAt(idx + 1)
        return TickResolution(
            index: idx >= 0 ? idx : nil,
            scrollIndex: scrollLeadIndex(activeIdx: idx, posMs: posMs),
            overlappingIndices: overlappingIndices(activeIdx: idx, posMs: posMs),
            line: lineAt(idx),
            compactLine: compactLine,
            compactPlaceholder: compactPlaceholder,
            compactDwellMs: compactDwellMs,
            compactLeadInMs: compactLeadInMs,
            nextText: next.text,
            nextSide: next.side,
            nextRomanization: next.romanization,
            nextTranslation: next.translation,
            nextWordGroups: next.wordGroups,
            gapIndex: gap,
            rawGapWindow: rawGap)
    }

    /// 播放位置 `rawPosMs` 之后,`tickQuery` 和各展示面 `surfaceTick` 的结果最早可能在哪个播放位置变(毫秒,
    /// 播放位置时间轴);nil = 往后再也不会变。歌词那一拍按它排下一拍(见 08 章决策 47)。只会早不会晚:两边判据
    /// 用到的时刻全列在这里,取第一个晚于此刻的 —— 列早了只是白醒一次,漏列一个,那一样就要等别的原因醒来才变。
    /// 两边的判据加了新的时刻,这里要跟着加(selftest 沿时间轴细扫核对)。
    /// `surfaces`:只看这几个面。
    public func nextChangeMs(afterRaw rawPosMs: Int, trackEndMs: Int? = nil,
                             surfaces: [LineBreakSurface] = LineBreakSurface.allCases) -> Int? {
        let posMs = rawPosMs + effectiveOffsetMs
        var best = Int.max
        func consider(_ t: Int?) {
            if let t, t > posMs, t < best { best = t }
        }
        // CompactLyricLead.resolve 的三个阈值:唱完、唱完再停 tailHoldMs、下一句前 revealMs。
        func considerLead(end: Int?, next: Int?) {
            guard let end else { return }
            consider(end)
            consider(end + CompactLyricLead.tailHoldMs)
            if let next { consider(next - CompactLyricLead.revealMs) }
        }
        let idx = activeIndexCorrected(posMs)
        consider(gapLineStartMs(at: idx + 1))
        for applyMinimum in [true, false] {
            if let window = gapWindow(after: idx, applyMinimumDuration: applyMinimum) {
                consider(window.start)
                consider(window.end)
            }
        }
        // 滚动锚「唱完即滚」用的是这一行唱完的时刻,跟提前量的第一个阈值是同一个。
        considerLead(end: gapLineEndMs(at: idx), next: gapLineStartMs(at: idx + 1))
        for j in max(0, idx - 3) ..< max(0, idx) where overlapHoldEndMs.indices.contains(j) {
            consider(overlapHoldEndMs[j])
        }
        for surface in surfaces where surfaceBreaks[surface]?.budget != nil {
            extendSegments(surface, coveringMs: posMs)
            guard let starts = surfaceBreaks[surface]?.starts, !starts.isEmpty else { continue }
            let k = Self.segmentIndex(starts: starts, atOrBefore: posMs)
            consider(segmentStart(surface, k + 1))
            considerLead(end: segmentSungEndMs(surface, k), next: segmentStart(surface, k + 1))
        }
        for window in creditWindows(trackEndMs: trackEndMs.map { $0 + effectiveOffsetMs }) {
            consider(window.lowerBound)
            consider(window.upperBound == Int.max ? nil : window.upperBound)
        }
        return best == Int.max ? nil : best - effectiveOffsetMs
    }

    /// 滚动锚下标(TickResolution.scrollIndex 的本体):空档里指向下一行,其余时刻等于
    /// activeIdx。三种空档:
    /// ① 短间隙(没有「•••」间奏点):逐字歌词知道这一行唱到几点(最后一个词的结束),
    ///    唱完即滚。行级 LRC 不知道一行唱多久,不抢跑 —— 维持"下一句开始才滚"的既有行为。
    /// ② 长间奏(有「•••」):点亮期间滚动停在「•••」那排(由 gapIndex 驱动,这里锚
    ///    不动),窗口结束(下一句前 leadMs)才指向下一句 —— AM 的点先收起、下一句移到
    ///    常规锚位、开唱时只染色不再滚动。
    /// ③ 前奏(-1 号间奏点):同②,倒计时结束先把第一句从开场位(0.52)挪到常规锚位。
    ///    没有 -1 号间奏点的歌(前奏 <5s)不抢跑,第一句开始时正常滚。
    private func scrollLeadIndex(activeIdx idx: Int, posMs: Int) -> Int? {
        if idx < 0 {
            if let w = gapWindow(after: -1), posMs >= w.end, gapLineCount > 0 { return 0 }
            return nil
        }
        guard idx + 1 < gapLineCount else { return idx }
        if let w = gapWindow(after: idx) {
            return posMs >= w.end ? idx + 1 : idx
        }
        if let end = gapLineEndMs(at: idx), posMs >= end { return idx + 1 }
        return idx
    }

    // 双行显示用:当前行的下一行纯文本预览,不需要逐字高亮细节(还没轮到它,不用算填色)。
    // 故意不要求 idx>=0——播放位置还没到第一句(idx=-1)时 nextIdx 自然等于 0,直接把
    // 第一句真歌词当预览提前露出来。署名行过滤上线后这个"还没到第一句"的窗口会变得
    // 更常见(署名行被剔除、真歌词往往要再等几十秒才开始),这时候提前露出第一句歌词
    // 比干等着更有用。
    public func upcomingLineText(afterMs rawPosMs: Int) -> String? {
        nextAt(activeIndexCorrected(rawPosMs + effectiveOffsetMs) + 1).text
    }

    /// upcomingLineText 的按下标本体(记忆化缓存所在)。tickQuery 与 upcomingLineText 共用。
    ///
    /// 连同 side 一起返回:下一句预览要能独立于当前行分栏——对唱歌交替
    /// 演唱时,下一句的演唱者常常跟当前句不是同一位,预览文字摆在跟当前句
    /// 同一边的话,视觉上像是同一个人接着唱下一句。side 取自跟 text 同一份 wordSides/baseSides
    /// (跟 wordLines/baseLines 逐下标对齐,见 LyricDuet.planWords/plan 的产出),不是猜的。
    private func nextAt(_ nextIdx: Int) -> (text: String?, side: LyricDuet.Side?, romanization: String?, translation: String?,
                                            wordGroups: [SyncedLyricWordGroup]?) {
        // 按下一行下标记忆化,理由同 activeLine 的缓存注释:不缓存的话逐字路径的 map+join 每个 tick 都重做一遍,拼的却是
        // 几十秒不变的同一句。
        if nextIdx == cachedNextIdx {
            return (cachedNextText, cachedNextSide, cachedNextRomanization, cachedNextTranslation, cachedNextWordGroups)
        }
        let text: String?
        let side: LyricDuet.Side?
        let timeMs: Int?
        if usingWords {
            text = nextIdx < wordLines.count ? wordLines[nextIdx].words.map(\.text).joined() : nil
            side = nextIdx < wordSides.count ? wordSides[nextIdx] : nil
            timeMs = nextIdx < wordLines.count ? wordLines[nextIdx].timeMs : nil
        } else {
            text = nextIdx < baseLines.count ? baseLines[nextIdx].text : nil
            side = nextIdx < baseSides.count ? baseSides[nextIdx] : nil
            timeMs = nextIdx < baseLines.count ? baseLines[nextIdx].timeMs : nil
        }
        // 跟 buildLine 共用同一对查找函数、同一套语言/标签闸——这一句一旦变成当前行,
        // 罗马音/译文该长什么样在这里就先算好了,不是另一套简化规则。
        var romanization: String?
        var translation: String?
        if let text, let timeMs {
            romanization = romanizationText(timeMs: timeMs, plainText: text)
            translation = translationText(timeMs: timeMs, plainText: text)
        }
        cachedNextIdx = nextIdx
        cachedNextText = text
        cachedNextSide = side
        cachedNextRomanization = romanization
        // 逐词分组跟 buildLine 同一个函数;时间戳只影响填色,这里只拿来排版,不用做末字压缩。
        var groups: [SyncedLyricWordGroup]?
        if usingWords, let text, nextIdx >= 0, nextIdx < wordLines.count {
            let words = wordLines[nextIdx].words.map {
                SyncedLyricWord(text: $0.text, startMs: $0.startMs, durationMs: $0.durationMs)
            }
            groups = wordGroups(for: words, line: text)
        }
        cachedNextTranslation = translation
        cachedNextWordGroups = groups
        return (text, side, romanization, translation, groups)
    }

    // "歌词窗口"用:整首歌全部行一次性拿出来,构造方式跟 activeLine(atMs:) 完全一致
    // (同一个 nearestText 贴罗马音/译文),只是对每一行都做一次,而不是只对查询命中的
    // 那一行做。idPrefix 由调用方传入(通常是当前曲目的标识,比如 currentOffsetKey),
    // 拼进每个 id 里——见 LyricsWindowLine 的类型注释,这是为了让 SwiftUI 在换歌时做
    // 一次干净的整体替换,而不是逐行"变形"旧内容。
    public func allLines(idPrefix: String) -> [LyricsWindowLine] {
        if usingWords {
            return wordLines.enumerated().map { i, ln in
                let words = self.windowWords(at: i)
                let joined = words.map(\.text).joined()
                let background = self.backgroundWords(forLineAt: ln.timeMs)
                let line = SyncedLyricLine(
                    romanization: romanizationText(timeMs: ln.timeMs, plainText: joined),
                    translation: translationText(timeMs: ln.timeMs, plainText: joined),
                    mainText: nil,
                    words: words,
                    wordGroups: wordGroups(for: words, line: joined, lineTimeMs: ln.timeMs),
                    side: self.wordSides.indices.contains(i) ? self.wordSides[i] : nil,
                    plainText: joined,
                    backgroundWords: background,
                    backgroundRomanization: backgroundRomanizationText(background)
                )
                return LyricsWindowLine(id: "\(idPrefix)#\(i)", timeMs: ln.timeMs, line: line)
            }
        }
        return baseLines.enumerated().map { i, ln in
            let background = self.backgroundWords(forLineAt: ln.timeMs)
            let line = SyncedLyricLine(
                romanization: romanizationText(timeMs: ln.timeMs, plainText: ln.text),
                translation: translationText(timeMs: ln.timeMs, plainText: ln.text),
                mainText: ln.text,
                words: nil,
                wordGroups: nil,
                side: self.baseSides.indices.contains(i) ? self.baseSides[i] : nil,
                plainText: ln.text,
                backgroundWords: background,
                backgroundRomanization: backgroundRomanizationText(background)
            )
            return LyricsWindowLine(id: "\(idPrefix)#\(i)", timeMs: ln.timeMs, line: line)
        }
    }

    // "歌词窗口"用:跟 activeLine(atMs:) 扫的是同一个数组、加同一个 offsetMs 校正,
    // 只是返回下标而不是内容——故意不用"拿 activeLine 的内容去 allLines() 里找相同
    // 内容的下标"这种实现,副歌重复句会有多个内容相同的行,内容匹配选不准具体是哪一次
    // 出现,必须像这里一样直接按时间戳扫下标。
    public func activeLineIndex(atMs rawPosMs: Int) -> Int? {
        let posMs = rawPosMs + effectiveOffsetMs
        let idx = activeIndexCorrected(posMs)
        return idx >= 0 ? idx : nil
    }

    // ---- 间奏点(歌词窗口的 Apple Music 式「•••」) --------------------

    /// 间奏判定参数。逐字歌词知道每一行唱到几点(最后一个词的结束),真实静默 ≥ minGapMs
    /// 才算间奏;行级 LRC 不知道一行唱多久,只能保守地要求两句**起点**差 ≥
    /// minPlainIntervalMs(一句歌词很少唱超过 15 秒),并假定前一句最多唱了间隔的三分之一
    /// (封顶 8 秒)。前奏单独一档:第一句开始得晚于 minIntroMs 才配一个间奏点。
    /// 窗口两端留余量:词尾后 tailMarginMs 才亮(别跟收尾的余音抢),下一句前 leadMs
    /// 熄灭(给滚动/换行让路)——leadMs 这道余量只在 `applyMinimumDuration=true`(歌词窗口)
    /// 时生效,悬浮歌词的不设门槛路径没有"下一句滚入"这回事,提前熄灭只会在熄灭到
    /// `currentLine` 真正非 nil 之间空出一段静默,见 `gapWindow(after:applyMinimumDuration:)`。
    public enum GapRule {
        public static let minGapMs = 6000
        public static let minIntroMs = 5000
        public static let minPlainIntervalMs = 15000
        public static let tailMarginMs = 1200
        public static let leadMs = 800
        public static let plainAssumedSingingCapMs = 8000
    }

    private var gapLineCount: Int { usingWords ? wordLines.count : baseLines.count }

    private func gapLineStartMs(at index: Int) -> Int? {
        if index > 0, index == gapLineCount { return silentUntilMs }
        if usingWords {
            return wordLines.indices.contains(index) ? wordLines[index].timeMs : nil
        }
        return baseLines.indices.contains(index) ? baseLines[index].timeMs : nil
    }

    /// 这一行唱完的时间:逐字取最后一个词的结束;行级不可知,给 nil。
    /// 背景人声唱到主句结束之后时,这一行要唱到背景人声唱完:换行(短间隙的滚动锚)和间奏点都从这里算,
    /// 早了背景人声就落在已经滚走的非当前行上。
    ///
    /// 行级歌词一般不可知;这一句和下一句之间要是有一行空的时间戳(打轴的人标的「到这儿唱完」),
    /// 就拿它当结束 —— 间奏点、单行展示面的「♪」、换行滚动因此跟逐字歌词一样按真实结束来判,
    /// 不再让上一句一直亮到下一句开唱。
    private func gapLineEndMs(at index: Int) -> Int? {
        if !usingWords {
            guard baseLines.indices.contains(index) else { return nil }
            let start = baseLines[index].timeMs
            let next = index + 1 < baseLines.count ? baseLines[index + 1].timeMs : Int.max
            return baseEndMarks.first { $0 > start && $0 < next }
        }
        // 取最晚唱完的那个字,不是最后一个字:起点相同的两截合成一行时字按原顺序接上(mergingSameStart),
        // 后一截可能是贴着行首的碎片。同 overlapHoldEnds 的口径。
        guard wordLines.indices.contains(index),
              let end = wordLines[index].words.map({ $0.startMs + max(0, $0.durationMs) }).max() else { return nil }
        guard let bgEnd = backgroundLine(forLineAt: wordLines[index].timeMs)?.words
            .map({ $0.startMs + max(0, $0.durationMs) }).max() else { return end }
        return max(end, bgEnd)
    }

    /// 背景人声行头跟主句行头的最大差值。两者来自同一行的起点,逐字行完全相等;逐行 LRC 只有 10ms 精度。
    static let backgroundLineToleranceMs = 30

    /// 主句末字越过下一行起点至少这么多才算真重叠。更小的越界多是各家给末字加的一截尾巴(中位约 300ms),
    /// 按真重叠处理会平白多出一行同时高亮;那种由 KaraokeFill.tailClamped 压回去。
    static let overlapMainMinMs = 500
    /// 背景人声唱进下一句至少这么多就算真重叠:背景人声是人工逐字对过的,越界就是真在唱。
    static let overlapBackgroundMinMs = 100

    /// 每一行跟下一行真重叠时唱到哪一刻(主句末字与背景人声末字的较晚者),不重叠是 nil。真重叠 = 归一化
    /// 按声明行长保留了越过下一行的词,或者主句末字越界 ≥ overlapMainMinMs,或者背景人声越界 ≥
    /// overlapBackgroundMinMs。
    private func overlapHoldEnds() -> [Int?] {
        guard usingWords else { return [] }
        return wordLines.indices.map { i -> Int? in
            guard i + 1 < wordLines.count else { return nil }
            let ln = wordLines[i]
            let next = wordLines[i + 1].timeMs
            let mainEnd = ln.words.map { $0.startMs + max(0, $0.durationMs) }.max() ?? ln.timeMs
            let bgEnd = backgroundLine(forLineAt: ln.timeMs)?.words.last.map { $0.startMs + max(0, $0.durationMs) }
            let intentional = keptOverlapLineTimes.contains(ln.timeMs)
                || mainEnd - next >= Self.overlapMainMinMs
                || (bgEnd.map { $0 - next >= Self.overlapBackgroundMinMs } ?? false)
            return intentional ? max(mainEnd, bgEnd ?? mainEnd) : nil
        }
    }

    /// 此刻还在跟当前行重叠着唱的前几行。只往前看三行:真实数据里重叠最多跨一两行。
    private func overlappingIndices(activeIdx idx: Int, posMs: Int) -> [Int] {
        guard usingWords, idx > 0 else { return [] }
        return (max(0, idx - 3)..<idx).filter { j in
            overlapHoldEndMs.indices.contains(j) && (overlapHoldEndMs[j].map { posMs < $0 } ?? false)
        }
    }

    /// 歌词窗口那一版的逐字词:跟下一行真重叠的行保留真实时间(窗口里它跟下一行同时亮着,唱完为止),
    /// 其余行跟单行展示面一样压末字(KaraokeFill.tailClamped)。
    private func windowWords(at i: Int) -> [SyncedLyricWord] {
        let ln = wordLines[i]
        let words = ln.words.map { SyncedLyricWord(text: $0.text, startMs: $0.startMs, durationMs: $0.durationMs) }
        if overlapHoldEndMs.indices.contains(i), overlapHoldEndMs[i] != nil { return words }
        return KaraokeFill.tailClamped(words, nextLineStartMs: i + 1 < wordLines.count ? wordLines[i + 1].timeMs : nil)
    }

    /// 第 index 行在歌词窗口里的逐字词(allLines 用的同一份);没有逐字时是 nil。填色定格阈值要按它算。
    public func windowLineWords(at index: Int) -> [SyncedLyricWord]? {
        guard usingWords, wordLines.indices.contains(index) else { return nil }
        return windowWords(at: index)
    }

    // ---- 单行展示面按宽度重新断句(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏,见 08 章决策 25) ----

    /// 一个展示面此刻要显示的内容。各面按自己的断句算,同一刻未必是同一句。字段语义跟 TickResolution
    /// 的同名项一致,只是按这个面的段而不是按歌词行算。
    public struct SurfaceLyrics: Equatable {
        public var line: SyncedLyricLine?
        /// 当前这一段的显示窗口(开始时刻 + 显示多久),按时长配速的滚动用。
        public var lineWindow: LyricDisplayWindow?
        public var compactLine: SyncedLyricLine?
        public var compactPlaceholder = false
        public var compactDwellMs: Int?
        public var compactLeadInMs: Int?
        /// 正在唱的那一段(`line`)在这个面的段里的下标;还没到第一句为 nil。
        public var lineIndex: Int?
        /// 「要显示的那一句」(`compactLine`)在这个面的段里的下标:提前亮出下一句时比 `lineIndex` 大一,占位、没有时为 nil。
        /// 判「显示的换了一句」认它:拿 `lineIndex` 判的话,提前亮出的那句开唱时会被当成又换了一句。
        public var compactLineIndex: Int?
        public var nextText: String?
        public var nextSide: LyricDuet.Side?
        public var nextRomanization: String?
        public var nextTranslation: String?
        public var nextWordGroups: [SyncedLyricWordGroup]?
        /// 下一句的逐字(没有逐字时间轴时为 nil)。悬浮歌词开着换句动画时拿它在后台预先按主句的样式出图,
        /// 换句那一刻新主句直接装上,不在主线程当场画(04 章决策 72)。
        public var nextWords: [SyncedLyricWord]?
        /// 「要显示的那一句」(`compactLine`)的下一句:提前亮出下一句时是下下句;显示占位、还没到第一句时没有
        /// `compactLineIndex`,按正在唱的那一段数,跟 `nextText` 一样。灵动岛展开区的预览接在主行下面,
        /// 得接主行显示的那一句,见 05 章决策 77。
        public var compactNextText: String?
        public var compactNextSide: LyricDuet.Side?
        /// `nextText` / `compactNextText` 那两句的整句(逐字、声部原样),灵动岛耳朵里等着的那一句按它画。
        public var nextLine: SyncedLyricLine?
        public var compactNextLine: SyncedLyricLine?
        /// 「要显示的那一句」(`compactLine`)从开唱到被换走的窗口:起点是它的开唱时刻,时长 = `compactDwellMs` 减掉提前量。
        /// 没有逐字时间轴的句子按它配速滚动,开唱之前不滚(同菜单栏 `MenuBarMarquee.pacing` 的提前量下限)。
        public var compactLineWindow: LyricDisplayWindow?

        /// 此刻显示的是唱完之后的署名行(见 `creditLine`),不是歌词。
        public var isCredit = false

        public init() {}
        public static let empty = SurfaceLyrics()

        /// 当前这一段会显示多久(秒);算不出来是 nil(调用方拿它做除数)。
        public var lineDwellSeconds: Double? { lineWindow?.dwellMs.map { Double($0) / 1000 } }
        /// 「要显示的那一句」会显示多久(秒),口径同 PlaybackCoordinator.compactDwellSeconds。
        public var compactDwellSeconds: Double? {
            if let ms = compactDwellMs, ms > 50 { return Double(ms) / 1000 }
            return lineDwellSeconds
        }
        /// 「要显示的那一句」出现之后、开唱之前的提前量(秒)。
        public var compactLeadInSeconds: Double {
            guard let ms = compactLeadInMs, ms > 0 else { return 0 }
            return Double(ms) / 1000
        }
    }

    /// 设一个展示面的宽度预算;预算的 key 没变就什么都不做。返回断句是否要重来(要的话调用方立刻重发一拍)。
    @discardableResult
    public func setLayoutBudget(_ budget: LineLayoutBudget?, for surface: LineBreakSurface) -> Bool {
        if budget?.key == layoutBudgets[surface]?.key, (budget == nil) == (layoutBudgets[surface] == nil) { return false }
        layoutBudgets[surface] = budget
        rebuildSegments(for: surface)
        return true
    }

    private var displayLineCount: Int { usingWords ? wordLines.count : baseLines.count }

    // MARK: - 收尾的署名行

    /// 只显示一两行的展示面唱完最后一句后显示的署名行(`LyricsCredit.line`),这份歌词不用署名时为空串。它不是歌词:
    /// `allLines`、`tickQuery` 里都没有,只出现在 `surfaceTick` 和 `surfaceWindowLines`。
    private var creditLine = ""

    /// 唱完再等这么久才换成署名行。
    static let creditAfterSungMs = 500
    /// 曲子快放完了还没轮到时,最晚在离曲终这么久的时候换上。
    static let creditBeforeEndMs = 2_500
    /// 换上之前最后那一句至少显示这么久。
    static let creditMinLineMs = 1_000

    /// 署名行显示的时段(歌词时间轴毫秒)。最后一句唱完之后一直显示到曲终;不知道唱到哪一刻的(没有逐字、也没有收尾标记)按字数估。
    /// 曲长已知时保证曲终之前显示得到。歌词比曲子长(试听片段)、放不到最后一句的,另在曲终前显示一段,遇到下一句就让回去。
    private func creditWindows(trackEndMs: Int?) -> [Range<Int>] {
        guard !creditLine.isEmpty, displayLineCount > 0, let lastStart = gapLineStartMs(at: displayLineCount - 1) else { return [] }
        let last = displayLineCount - 1
        let sung = gapLineEndMs(at: last) ?? lastStart + min(8_000, max(3_000, displayLineText(last).count * 250))
        var start = max(lastStart + Self.creditMinLineMs, sung + Self.creditAfterSungMs)
        var out: [Range<Int>] = []
        if let trackEndMs, trackEndMs > 0 {
            if trackEndMs > lastStart + Self.creditMinLineMs {
                start = min(start, max(lastStart + Self.creditMinLineMs, trackEndMs - Self.creditBeforeEndMs))
            } else {
                let cut = activeIndexCorrected(trackEndMs - Self.creditMinLineMs)
                if let from = gapLineStartMs(at: cut), let next = gapLineStartMs(at: cut + 1) {
                    let lower = max(from + Self.creditMinLineMs, trackEndMs - Self.creditBeforeEndMs)
                    if lower < next { out.append(lower..<next) }
                }
            }
        }
        out.append(start..<Int.max)
        return out
    }

    private var creditSyncedLine: SyncedLyricLine {
        SyncedLyricLine(romanization: nil, translation: nil, mainText: creditLine, words: nil, wordGroups: nil,
                        side: nil, plainText: creditLine)
    }

    /// 署名行那一刻一个展示面显示什么;`index` 是它接在第几段后面。
    private func creditTick(startMs: Int, index: Int, trackEndMs: Int?) -> SurfaceLyrics {
        var out = SurfaceLyrics()
        out.isCredit = true
        out.line = creditSyncedLine
        out.compactLine = out.line
        out.lineIndex = index
        out.compactLineIndex = index
        out.lineWindow = LyricDisplayWindow.of(index: 0, starts: [startMs], trackDurationMs: trackEndMs)
        out.compactLineWindow = out.lineWindow
        out.compactDwellMs = out.lineWindow?.dwellMs
        return out
    }

    private func displayLineText(_ i: Int) -> String {
        usingWords ? wordLines[i].words.map(\.text).joined() : baseLines[i].text
    }

    private func displayLineSide(_ i: Int) -> LyricDuet.Side? {
        usingWords ? (wordSides.indices.contains(i) ? wordSides[i] : nil)
                   : (baseSides.indices.contains(i) ? baseSides[i] : nil)
    }

    /// 第 i 行给单行展示面用的逐字词:跟下一行真重叠、归一化照原样保留了越界词的行,先照规则 3 压回去
    /// (同 buildLine)。不压末字。
    private func singleLineWords(_ i: Int) -> [SyncedLyricWord] {
        var ln = wordLines[i]
        if i + 1 < wordLines.count, keptOverlapLineTimes.contains(ln.timeMs) {
            ln = LyricTimelineNormalizer.singleLineForm(ln, nextStart: wordLines[i + 1].timeMs)
        }
        return ln.words.map { SyncedLyricWord(text: $0.text, startMs: $0.startMs, durationMs: $0.durationMs) }
    }

    /// 实时活动的胶囊不能滚动,放不下的长句一律拆,不跟「长句拆开」走。
    private func breakOptions(for surface: LineBreakSurface) -> LineBreakOptions {
        surface == .liveActivity ? LineBreakOptions(splitsLongLines: true, mergesShortLines: false) : lineBreaks
    }

    private func rebuildSegments(for surface: LineBreakSurface) {
        let n = displayLineCount
        var breaks = SurfaceBreaks()
        if breakOptions(for: surface).isActive, let budget = layoutBudgets[surface], budget.main.maxWidth > 0, n > 0 {
            breaks.budget = budget.memoized()
        } else {
            breaks.segments = LyricsSegmenter.identity(lineCount: n)
            breaks.starts = breaks.segments.map(segmentStartMs)
            breaks.nextLine = n
        }
        surfaceBreaks[surface] = breaks
    }

    /// 给断句用的第 i 行,按需构造、按展示面缓存。
    private func segmenterLine(_ surface: LineBreakSurface, _ i: Int, budget: LineLayoutBudget) -> LyricsSegmenter.Line? {
        guard i >= 0, i < displayLineCount else { return nil }
        if let cached = surfaceBreaks[surface]?.lines[i] { return cached }
        func holds(_ k: Int) -> Bool { overlapHoldEndMs.indices.contains(k) && overlapHoldEndMs[k] != nil }
        let start = gapLineStartMs(at: i) ?? 0
        // 译文 / 罗马音按行自己的时间查,同 buildLine / buildPartLine:按起点查可能对到别的行。
        let lookupMs = usingWords ? wordLines[i].timeMs : baseLines[i].timeMs
        let text = displayLineText(i)
        let words = usingWords ? singleLineWords(i) : nil
        let romanization = budget.romanization != nil ? romanizationText(timeMs: lookupMs, plainText: text) : nil
        let line = LyricsSegmenter.Line(
            startMs: start,
            nextStartMs: gapLineStartMs(at: i + 1),
            text: text,
            words: words,
            groups: budget.wordRomanization != nil ? words.flatMap { wordGroups(for: $0, line: text) } : nil,
            groupsFor: budget.wordRomanization != nil && usingWords
                ? { [unowned self] ws, t in wordGroups(for: ws, line: t) } : nil,
            translation: budget.translation != nil ? translationText(timeMs: lookupMs, plainText: text) : nil,
            romanization: romanization,
            romanizationCut: romanization != nil && readsAsKana(text)
                ? Romanizer.kanaReadingCut(text, segments: cachedJapaneseSegments(for: text)) : nil,
            side: displayLineSide(i),
            sungEndMs: gapLineEndMs(at: i),
            mergeable: !holds(i),
            gapAfter: gapWindow(after: i) != nil,
            script: Romanizer.script(ofLine: text, song: songScript))
        surfaceBreaks[surface]?.lines[i] = line
        return line
    }

    /// 往后断,直到播放位置后面至少还有两段(当前段的下一段、再下一段的起点都要用);`posMs` 为 nil 断完整首。
    private func extendSegments(_ surface: LineBreakSurface, coveringMs posMs: Int?) {
        guard let budget = surfaceBreaks[surface]?.budget else { return }
        let n = displayLineCount
        // 每一步只读出要的几个数,不拿整份 SurfaceBreaks 的拷贝:拷贝活着时往里写(追加段、缓存行)会把整个
        // 数组 / 字典复制一遍。
        while let next = surfaceBreaks[surface]?.nextLine, next < n {
            if let posMs, let count = surfaceBreaks[surface]?.starts.count, count >= 2,
               let secondLast = surfaceBreaks[surface]?.starts[count - 2], secondLast > posMs { return }
            var segs = LyricsSegmenter.step(from: next, line: { [unowned self] k in
                segmenterLine(surface, k, budget: budget)
            }, budget: budget, options: breakOptions(for: surface))
            guard let last = segs.last else { return }
            if surface == .liveActivity {
                segs = LiveActivityText.paced(segs, endMs: gapLineEndMs(at: last.lastLine) ?? gapLineStartMs(at: last.lastLine + 1),
                                              minMs: budget.minSegmentMs ?? LiveActivityText.minSegmentMs)
            }
            surfaceBreaks[surface]?.segments += segs
            surfaceBreaks[surface]?.starts += segs.map(segmentStartMs)
            surfaceBreaks[surface]?.nextLine = last.lastLine + 1
        }
    }

    /// 最后一个起点 <= posMs 的段下标,没有为 -1。starts 升序。
    private static func segmentIndex(starts: [Int], atOrBefore posMs: Int) -> Int {
        var lo = 0, hi = starts.count - 1, k = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= posMs { k = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return k
    }

    private func segmentStartMs(_ seg: LyricsSegmenter.Segment) -> Int {
        seg.part?.startMs ?? gapLineStartMs(at: seg.firstLine) ?? 0
    }

    /// 一段唱完的时刻:逐字句拆开的前几段取它最后一个词的结束,行级句拆开的前几段不知道(nil),
    /// 其余同 gapLineEndMs(整行 / 合成句的末行)。
    private func segmentSungEndMs(_ surface: LineBreakSurface, _ k: Int) -> Int? {
        guard let segs = surfaceBreaks[surface]?.segments, segs.indices.contains(k) else { return nil }
        let seg = segs[k]
        if let part = seg.part, part.index + 1 < part.count {
            // 实时活动每段有最短显示时长,前几段停到下一段的起点,不唱完就换。
            if surface == .liveActivity { return nil }
            guard !part.estimated, let w = part.words.last else { return nil }
            return w.startMs + w.durationMs
        }
        return gapLineEndMs(at: seg.lastLine)
    }

    private func segmentStart(_ surface: LineBreakSurface, _ k: Int) -> Int? {
        guard let breaks = surfaceBreaks[surface] else { return nil }
        if breaks.starts.indices.contains(k) { return breaks.starts[k] }
        // 断到最后一行了才有虚拟的下一句。
        guard k > 0, k == breaks.starts.count, let last = breaks.segments.last, last.lastLine == gapLineCount - 1 else { return nil }
        return silentUntilMs
    }

    /// 第 k 段要显示的那一句(按展示面缓存)。
    private func segmentLine(_ surface: LineBreakSurface, _ k: Int) -> SyncedLyricLine? {
        guard let segs = surfaceBreaks[surface]?.segments, segs.indices.contains(k) else { return nil }
        if let cached = surfaceBreaks[surface]?.displayed[k] { return cached }
        let seg = segs[k]
        let line: SyncedLyricLine?
        if let part = seg.part {
            line = buildPartLine(seg.firstLine, part, nextStartMs: segmentStart(surface, k + 1))
        } else if seg.lastLine > seg.firstLine {
            line = buildMergedLine(seg.firstLine, seg.lastLine)
        } else {
            line = buildLine(seg.firstLine)
        }
        surfaceBreaks[surface]?.displayed[k] = line
        return line
    }

    /// 一个展示面断好的全部段,按顺序。全库回放核对「每一行都放得下」用。
    public func surfaceLines(_ surface: LineBreakSurface) -> [SyncedLyricLine] {
        extendSegments(surface, coveringMs: nil)
        return (surfaceBreaks[surface]?.segments ?? []).indices.compactMap { segmentLine(surface, $0) }
    }

    /// 一个展示面断好的全部段,带每段的开始时刻(歌词时间轴,同 `allLines` 的 `timeMs`)。网页歌词 OBS 那条照悬浮歌词断句用。
    /// 要署名的歌词带上署名行(见 `addingCreditLines`)。
    public func surfaceWindowLines(_ surface: LineBreakSurface, idPrefix: String, trackEndMs: Int? = nil) -> [LyricsWindowLine] {
        extendSegments(surface, coveringMs: nil)
        guard let starts = surfaceBreaks[surface]?.starts else { return [] }
        let out = starts.indices.compactMap { k in
            segmentLine(surface, k).map { LyricsWindowLine(id: "\(idPrefix)-s\(k)", timeMs: starts[k], line: $0) }
        }
        return addingCreditLines(out, idPrefix: idPrefix, trackEndMs: trackEndMs)
    }

    /// 按句跳(`LyricLineSeek`)用的整首句子。`surface` 给了就按那个面断好的段,没给、或那个面没在断句时按歌词行
    /// (同 `allLines`)。`revealsNextEarly`:那个面唱完就提前亮出下一句(`CompactLyricLead`),否则这一句停到间奏开始。
    /// `seekMs` 把歌词时间换成发给播放器的位置。
    public func seekLines(surface: LineBreakSurface?, revealsNextEarly: Bool, trackEndMs: Int?,
                          seekMs: (Int) -> Int) -> [LyricLineSeek.Line] {
        var starts: [Int] = []
        if let surface {
            extendSegments(surface, coveringMs: nil)
            starts = surfaceBreaks[surface]?.starts ?? []
        }
        let segmented = starts.isEmpty ? nil : surface
        if segmented == nil { starts = (0 ..< displayLineCount).compactMap(gapLineStartMs) }
        let credits = segmented == nil ? [] : creditWindows(trackEndMs: trackEndMs.map { $0 + effectiveOffsetMs })
        return starts.indices.map { k in
            let start = starts[k]
            let next = k + 1 < starts.count ? starts[k + 1] : nil
            // 拆开的前几段后面紧跟着同一行的下一段,没有间奏;整行、合成句、最后一段看它末行后面。
            let segment = segmented.flatMap { surfaceBreaks[$0]?.segments[k] }
            let isLinePart = segment?.part.map { $0.index + 1 < $0.count } ?? false
            let sungEnd = segmented.map { segmentSungEndMs($0, k) } ?? gapLineEndMs(at: k)
            var leaves: Int?
            if revealsNextEarly {
                if let sungEnd, let next {
                    leaves = max(sungEnd, min(sungEnd + CompactLyricLead.tailHoldMs, next - CompactLyricLead.revealMs))
                }
            } else if !isLinePart {
                leaves = gapWindow(after: segment?.lastLine ?? k)?.start
            }
            for credit in credits where credit.lowerBound > start && credit.lowerBound < next ?? .max {
                leaves = min(leaves ?? .max, credit.lowerBound)
            }
            let text = displayLineText(segment?.firstLine ?? k)
            let blank = text.allSatisfy(\.isWhitespace) || Self.isSymbolOnlyLine(text)
            return LyricLineSeek.Line(startMs: start, leavesAtMs: leaves, seekMs: seekMs(start), isBlank: blank)
        }
    }

    /// 整首的行里插上署名行:`creditWindows` 的每一段各一行,落在那一段里的原句去掉,那一段过后回到原句。显示方按时刻取
    /// 最后一个已开始的行,就跟 `surfaceTick` 逐刻一致。`lines` 按时刻升序;空的、不用署名的原样交回。
    public func addingCreditLines(_ lines: [LyricsWindowLine], idPrefix: String, trackEndMs: Int?) -> [LyricsWindowLine] {
        guard !lines.isEmpty else { return lines }
        var out = lines
        for (n, window) in creditWindows(trackEndMs: trackEndMs.map { $0 + effectiveOffsetMs }).enumerated() {
            let resumed = out.last { $0.timeMs <= window.upperBound }
            out.removeAll { window.contains($0.timeMs) }
            let at = out.firstIndex { $0.timeMs >= window.upperBound } ?? out.count
            var added = [LyricsWindowLine(id: "\(idPrefix)-credit\(n)", timeMs: window.lowerBound, line: creditSyncedLine)]
            if window.upperBound != .max, let resumed, resumed.timeMs != window.upperBound {
                added.append(LyricsWindowLine(id: "\(resumed.id)-resumed", timeMs: window.upperBound, line: resumed.line))
            }
            out.insert(contentsOf: added, at: at)
        }
        return out
    }

    /// 一个展示面整首里最宽的一行:每一段的主行,和这个面显示的下一句 / 译文 / 罗马音那一行,按它的预算量,
    /// 取最宽的。没开重新断句、那个面没报宽度、没有歌词时为 nil。菜单栏自适应宽度拿它给整首定一个槽宽。
    /// 只用断句时的那份文字、译文、罗马音量,不建显示行(建显示行要算读音和逐词分组)。`mainOnly` 只量主行,
    /// 再带 `withSecondaryRows` 时主行和整行罗马音 / 译文那两行(这个面显示它们时)里取宽的。
    public func widestRow(_ surface: LineBreakSurface, mainOnly: Bool = false, withSecondaryRows: Bool = false) -> CGFloat? {
        guard let budget = surfaceBreaks[surface]?.budget else { return nil }
        extendSegments(surface, coveringMs: nil)
        guard let segments = surfaceBreaks[surface]?.segments else { return nil }
        var widest: CGFloat?
        for seg in segments {
            let lines = (seg.firstLine...seg.lastLine).compactMap { segmenterLine(surface, $0, budget: budget) }
            let text: String, translation: String?, romanization: String?, words: [SyncedLyricWord]?
            if let part = seg.part {
                text = part.text
                words = part.estimated ? nil : part.words
                translation = part.translation ?? lines.first?.translation
                romanization = part.romanization ?? lines.first?.romanization
            } else {
                words = LyricsSegmenter.joinedWords(lines)
                text = LyricsSegmenter.mergedText(lines, words: words)
                translation = LyricsSegmenter.joinedText(lines.map(\.translation))
                romanization = LyricsSegmenter.joinedText(lines.map(\.romanization))
            }
            var w = mainOnly ? Self.mainRowWidth(words: words, text: text, budget: budget) : budget.main.measure(text)
            if mainOnly, withSecondaryRows {
                if let row = budget.translation, let tr = translation { w = max(w, row.measure(tr)) }
                if let row = budget.romanization, let ro = romanization { w = max(w, row.measure(ro)) }
            }
            if !mainOnly {
                if let row = budget.preview { w = max(w, row.measure(text)) }
                if let row = budget.translation, let tr = translation { w = max(w, row.measure(tr)) }
                if let row = budget.romanization, let ro = romanization { w = max(w, row.measure(ro)) }
            }
            widest = max(widest ?? 0, w)
        }
        return widest
    }

    /// 只量主行时一行多宽:有逐字时逐字相加与整串取大(`LyricsSegmenter.mainWidth`,同画出来的逐字行),音节切开会丢跨切口的字距,
    /// 只量整串会比画出来的窄几点。见 04 章决策 94。
    private static func mainRowWidth(words: [SyncedLyricWord]?, text: String, budget: LineLayoutBudget) -> CGFloat {
        LyricsSegmenter.mainWidth(words: words, groups: nil, text: text, measure: budget.main.measure, wordRomanization: nil)
    }

    /// 一个展示面按原句(不重新断句)量出的每一行的宽,从窄到宽排好后取第 `quantile` 处的那个。一行的宽是
    /// 主行和这个面显示的译文 / 罗马音那一行里宽的那个;「下一句」不算,同 `MenuBarSlotPolicy.naturalWidth`。
    /// 那个面没报宽度、没有歌词时为 nil。菜单栏自适应宽度在没开重新断句时拿它给整首定起步槽宽。`mainOnly` 只量主行,
    /// `withSecondaryRows` 同 `widestRow`。
    public func rowWidth(_ surface: LineBreakSurface, atQuantile quantile: Double, mainOnly: Bool = false,
                         withSecondaryRows: Bool = false) -> CGFloat? {
        guard let budget = layoutBudgets[surface], budget.main.maxWidth > 0 else { return nil }
        var widths: [CGFloat] = []
        for i in 0..<displayLineCount {
            let text = displayLineText(i)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let lookupMs = usingWords ? wordLines[i].timeMs : baseLines[i].timeMs
            var w = mainOnly ? Self.mainRowWidth(words: usingWords ? singleLineWords(i) : nil, text: text, budget: budget)
                : budget.main.measure(text)
            if !mainOnly || withSecondaryRows, let row = budget.translation,
               let tr = translationText(timeMs: lookupMs, plainText: text) {
                w = max(w, row.measure(tr))
            }
            if !mainOnly || withSecondaryRows, let row = budget.romanization,
               let ro = romanizationText(timeMs: lookupMs, plainText: text) {
                w = max(w, row.measure(ro))
            }
            widths.append(w)
        }
        guard !widths.isEmpty else { return nil }
        widths.sort()
        let k = Int((Double(widths.count) * quantile).rounded(.up)) - 1
        return widths[min(widths.count - 1, max(0, k))]
    }

    /// 一个展示面此刻该显示什么,规则跟 tickQuery 的单行几项相同,只是按这个面的段算。
    public func surfaceTick(_ surface: LineBreakSurface, atMs rawPosMs: Int, trackEndMs: Int? = nil) -> SurfaceLyrics {
        let posMs = rawPosMs + effectiveOffsetMs
        // 同 tickQuery:曲长换到歌词时间。
        let trackEndMs = trackEndMs.map { $0 + effectiveOffsetMs }
        extendSegments(surface, coveringMs: posMs)
        guard let starts = surfaceBreaks[surface]?.starts, !starts.isEmpty else { return .empty }
        let k = Self.segmentIndex(starts: starts, atOrBefore: posMs)
        if let credit = creditWindows(trackEndMs: trackEndMs).first(where: { $0.contains(posMs) }) {
            return creditTick(startMs: credit.lowerBound, index: k + 1, trackEndMs: trackEndMs)
        }
        var out = SurfaceLyrics()
        out.line = k >= 0 ? segmentLine(surface, k) : nil
        out.lineIndex = k >= 0 ? k : nil
        out.lineWindow = LyricDisplayWindow.of(index: k >= 0 ? k : nil, starts: starts, trackDurationMs: trackEndMs)
        switch CompactLyricLead.resolve(activeIdx: k, posMs: posMs,
                                        lineEndMs: segmentSungEndMs(surface, k),
                                        nextStartMs: segmentStart(surface, k + 1)) {
        case .line(let i):
            out.compactLine = i >= 0 ? segmentLine(surface, i) : nil
            out.compactLineIndex = i >= 0 ? i : nil
            out.compactDwellMs = segmentStart(surface, i).flatMap { start in
                CompactLyricLead.displayDurationMs(
                    prevLineEndMs: segmentSungEndMs(surface, i - 1), startMs: start,
                    lineEndMs: segmentSungEndMs(surface, i), nextStartMs: segmentStart(surface, i + 1),
                    fallbackEndMs: trackEndMs)
            }
            out.compactLeadInMs = segmentStart(surface, i).map { start in
                CompactLyricLead.leadInMs(prevLineEndMs: segmentSungEndMs(surface, i - 1), startMs: start)
            }
            out.compactLineWindow = segmentStart(surface, i).map { start in
                LyricDisplayWindow.sung(startMs: start, displayMs: out.compactDwellMs, leadInMs: out.compactLeadInMs)
            }
        case .placeholder:
            out.compactPlaceholder = true
        }
        if let next = segmentLine(surface, k + 1) {
            out.nextText = next.plainText
            out.nextSide = next.side
            out.nextRomanization = next.romanization
            out.nextTranslation = next.translation
            out.nextWordGroups = next.wordGroups
            out.nextWords = next.words
            out.nextLine = next
        }
        if let after = segmentLine(surface, (out.compactLineIndex ?? k) + 1) {
            out.compactNextText = after.plainText
            out.compactNextSide = after.side
            out.compactNextLine = after
        }
        return out
    }

    /// 实时活动点开后的卡片要的:当前这一整句(胶囊那边可能拆成了几段)和它前后几句。
    public struct LiveActivityCardLines: Equatable {
        /// 前奏、间奏里没有。
        public var line: SyncedLyricLine?
        /// 都按从早到晚排,空行、只有符号的行不算。
        public var before: [String] = []
        public var after: [String] = []
        /// 胶囊把这一句拆成了哪几段、此刻是第几段;没拆时空。
        public var parts: [String] = []
        public var partIndex = 0

        public init(line: SyncedLyricLine? = nil, before: [String] = [], after: [String] = [], parts: [String] = [], partIndex: Int = 0) {
            (self.line, self.before, self.after, self.parts, self.partIndex) = (line, before, after, parts, partIndex)
        }
    }

    /// `tick` 是同一刻 `surfaceTick(.liveActivity, …)` 的结果。
    public func liveActivityCardLines(_ tick: SurfaceLyrics, before: Int, after: Int) -> LiveActivityCardLines {
        var out = LiveActivityCardLines()
        guard let segs = surfaceBreaks[.liveActivity]?.segments, !segs.isEmpty else { return out }
        // 前面到哪一行为止、后面从哪一行起。
        var above = -1, below = 0
        if tick.isCredit {
            out.line = tick.compactLine
            above = (tick.compactLineIndex).map { segs[min(max($0 - 1, 0), segs.count - 1)].lastLine } ?? -1
            below = displayLineCount
        } else if let k = tick.compactLineIndex, segs.indices.contains(k) {
            out.line = segs[k].part == nil ? tick.compactLine : buildLine(segs[k].firstLine)
            if let part = segs[k].part {
                out.parts = segs[max(k - part.index, 0)..<min(k - part.index + part.count, segs.count)].compactMap(\.part?.text)
                out.partIndex = part.index
            }
            above = segs[k].firstLine - 1
            below = segs[k].lastLine + 1
        } else if let k = tick.lineIndex, segs.indices.contains(k) {
            above = segs[k].lastLine
            below = above + 1
        }
        func text(_ i: Int) -> String? {
            let text = displayLineText(i).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || Self.isSymbolOnlyLine(text) ? nil : text
        }
        while above >= 0, out.before.count < before {
            if let text = text(above) { out.before.insert(text, at: 0) }
            above -= 1
        }
        while below < displayLineCount, out.after.count < after {
            if let text = text(below) { out.after.append(text) }
            below += 1
        }
        return out
    }

    /// 第 i 行拆开后的一段:词取这一段的(逐字句末字按下一段起点压;行级句只取文字),逐词读音按段内的组重建;
    /// 译文 / 罗马音取这一段自己的那截,整句那一行放得下时每段都带整句的;背景人声挂在它开口时所在的那一段,
    /// 都不在就挂最后一段。
    private func buildPartLine(_ i: Int, _ part: LyricsSegmenter.Part, nextStartMs: Int?) -> SyncedLyricLine {
        let timeMs = usingWords ? wordLines[i].timeMs : baseLines[i].timeMs
        let full = displayLineText(i)
        let text = part.text
        let romanization = part.romanization ?? romanizationText(timeMs: timeMs, plainText: full)
        let translation = part.translation ?? translationText(timeMs: timeMs, plainText: full)
        guard !part.estimated else {
            return SyncedLyricLine(
                romanization: romanization, translation: translation, mainText: text,
                words: nil, wordGroups: nil, side: displayLineSide(i), plainText: text)
        }
        let words = KaraokeFill.tailClamped(part.words, nextLineStartMs: nextStartMs)
        var groups: [SyncedLyricWordGroup]?
        if let sizes = part.groupSizes, sizes.reduce(0, +) == words.count {
            var offset = 0
            groups = sizes.enumerated().map { k, size in
                defer { offset += size }
                return SyncedLyricWordGroup(id: k, words: Array(words[offset..<(offset + size)]),
                                            romanization: part.groupRomanizations?[k])
            }
        } else {
            groups = wordGroups(for: words, line: text)
        }
        var partBackground: [SyncedLyricWord]?
        if let background = backgroundWords(forLineAt: timeMs), let bgStart = background.first?.startMs {
            let partEnd = part.index + 1 < part.count ? (nextStartMs ?? Int.max) : Int.max
            if (part.index == 0 || bgStart >= part.startMs) && bgStart < partEnd { partBackground = background }
        }
        return SyncedLyricLine(
            romanization: romanization, translation: translation,
            mainText: nil, words: words, wordGroups: groups,
            side: displayLineSide(i), plainText: text, backgroundWords: partBackground)
    }

    /// 第 f…l 行合成的一句:逐字词首尾相接(句与句之间按 `LyricsSegmenter.mergeSeparator` 补空格或连写,跟断句量宽同一口径),
    /// 末字按下一段的起点压;译文 / 罗马音各自用空格连起来;背景人声接在一起。
    private func buildMergedLine(_ f: Int, _ l: Int) -> SyncedLyricLine {
        let nextStart = gapLineStartMs(at: l + 1)
        func joinedSecondary(_ pick: (Int, String) -> String?) -> String? {
            let parts = (f...l).compactMap { k -> String? in
                let t = usingWords ? wordLines[k].timeMs : baseLines[k].timeMs
                guard let v = pick(t, displayLineText(k)), !v.isEmpty else { return nil }
                return v
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        let romanization = joinedSecondary { romanizationText(timeMs: $0, plainText: $1) }
        let translation = joinedSecondary { translationText(timeMs: $0, plainText: $1) }
        if usingWords {
            var words: [SyncedLyricWord] = []
            var background: [SyncedLyricWord] = []
            for k in f...l {
                var ws = wordLines[k].words.map {
                    SyncedLyricWord(text: $0.text, startMs: $0.startMs, durationMs: $0.durationMs)
                }
                if k < l, let tail = ws.last, tail.text.last?.isWhitespace != true,
                   !LyricsSegmenter.mergeSeparator(after: displayLineText(k), before: displayLineText(k + 1),
                                                   script: Romanizer.script(ofLine: displayLineText(k + 1), song: songScript)).isEmpty {
                    ws[ws.count - 1] = SyncedLyricWord(text: tail.text + " ", startMs: tail.startMs, durationMs: tail.durationMs)
                }
                words += ws
                background += backgroundWords(forLineAt: wordLines[k].timeMs) ?? []
            }
            words = KaraokeFill.tailClamped(words, nextLineStartMs: nextStart)
            let joined = words.map(\.text).joined()
            return SyncedLyricLine(
                romanization: romanization, translation: translation, mainText: nil,
                words: words, wordGroups: wordGroups(for: words, line: joined),
                side: displayLineSide(f), plainText: joined,
                backgroundWords: background.isEmpty ? nil : background)
        }
        var text = ""
        for k in f...l {
            if k > f {
                text += LyricsSegmenter.mergeSeparator(after: baseLines[k - 1].text, before: baseLines[k].text,
                                                       script: Romanizer.script(ofLine: baseLines[k].text, song: songScript))
            }
            text += baseLines[k].text
        }
        return SyncedLyricLine(
            romanization: romanization, translation: translation, mainText: text,
            words: nil, wordGroups: nil, side: displayLineSide(f), plainText: text)
    }

    /// 行头在 timeMs 这一句的背景人声行;没有是 nil。gapLineEndMs 每个 tick 都问,这里不分配。
    private func backgroundLine(forLineAt timeMs: Int) -> LyricLineWords? {
        guard !bgLines.isEmpty else { return nil }
        return bgLines.first { abs($0.timeMs - timeMs) <= Self.backgroundLineToleranceMs && !$0.words.isEmpty }
    }

    private func backgroundWords(forLineAt timeMs: Int) -> [SyncedLyricWord]? {
        backgroundLine(forLineAt: timeMs)?.words.map {
            SyncedLyricWord(text: $0.text, startMs: $0.startMs, durationMs: $0.durationMs)
        }
    }

    /// 第 index 行之后(index == -1 为前奏)的间奏活跃窗口。nil = 这里没有值得标记的间奏。
    /// `applyMinimumDuration` 默认 true(`GapRule` 那几道门槛,决定"值不值得在歌词窗口插一整排
    /// 三点/记进 `gapMarkers()`",连带控制 leadMs 熄灭余量)——传 false 跳过门槛+leadMs,只算
    /// geometry 本身、窗口尾部顶到下一句真正开始的时刻。悬浮歌词的兜底要这个:它没有"沿用
    /// 上一行继续显示"这条退路(`currentLine` 一旦为 nil 就必须画点什么),leadMs 这段熄灭余量
    /// 在这里只会在"点熄灭"和"下一句真正出现(`currentLine` 变回非 nil 的那一刻)"之间空出
    /// 一段静态占位的间隙——见 `rawActiveGapWindow`。
    public func gapWindow(after index: Int, applyMinimumDuration: Bool = true) -> (start: Int, end: Int)? {
        let leadMs = applyMinimumDuration ? GapRule.leadMs : 0
        if index == -1 {
            guard let first = gapLineStartMs(at: 0) else { return nil }
            // 前奏从「播放位置 0 对应的歌词时间」算起:总偏移为负(MV 扣掉片头、用户往后调)时,
            // 开头那段歌词时间是负的,窗口从 0 开始就接不住,悬浮窗会落到兜底的静态「♪」。
            let start = min(0, effectiveOffsetMs)
            if applyMinimumDuration { guard first - start >= GapRule.minIntroMs else { return nil } }
            return (start, max(start, first - leadMs))
        }
        guard let start = gapLineStartMs(at: index),
              let next = gapLineStartMs(at: index + 1) else { return nil }
        if let end = gapLineEndMs(at: index) {
            if applyMinimumDuration { guard next - end >= GapRule.minGapMs else { return nil } }
            return (end + GapRule.tailMarginMs, next - leadMs)
        }
        if applyMinimumDuration { guard next - start >= GapRule.minPlainIntervalMs else { return nil } }
        let assumedEnd = start + min((next - start) / 3, GapRule.plainAssumedSingingCapMs)
        return (assumedEnd, next - leadMs)
    }

    /// 整首歌全部间奏点(含前奏的 -1)。纯由时间轴决定,换歌/换词源后重算一次即可。
    public func gapMarkers() -> [LyricsGapMarker] {
        var out: [LyricsGapMarker] = []
        if let w = gapWindow(after: -1) {
            out.append(LyricsGapMarker(index: -1, startMs: w.start, endMs: w.end))
        }
        for i in 0 ..< max(0, silentUntilMs == nil ? gapLineCount - 1 : gapLineCount) {
            if let w = gapWindow(after: i) {
                out.append(LyricsGapMarker(index: i, startMs: w.start, endMs: w.end))
            }
        }
        return out
    }

    /// 此刻在不在某个间奏里(返回间奏点的 index,-1 = 前奏)。offsetMs 校正跟
    /// activeLine 同一处、同一方向 —— 这里已经加过,内部不能再调 activeLineIndex。
    public func activeGapIndex(atMs rawPosMs: Int) -> Int? {
        let posMs = rawPosMs + effectiveOffsetMs
        let idx = activeIndexCorrected(posMs)
        guard let window = gapWindow(after: idx) else { return nil }
        return (posMs >= window.start && posMs < window.end) ? idx : nil
    }

    /// `activeGapIndex` 的不设门槛版本,悬浮歌词兜底专用(见 `gapWindow(after:applyMinimumDuration:)`
    /// 头注)。`currentLine` 为 nil 时——在正常有歌词的歌里这只发生在还没唱到第一句——
    /// 这个函数给出此刻真实所在的窗口,不管它够不够格进 `gapMarkers()`。
    public func rawActiveGapWindow(atMs rawPosMs: Int) -> LyricsGapWindow? {
        let posMs = rawPosMs + effectiveOffsetMs
        let idx = activeIndexCorrected(posMs)
        guard let window = gapWindow(after: idx, applyMinimumDuration: false),
              posMs >= window.start, posMs < window.end else { return nil }
        return LyricsGapWindow(startMs: window.start, endMs: window.end)
    }
}
