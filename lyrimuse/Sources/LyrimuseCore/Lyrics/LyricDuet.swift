import Foundation
import LyrimuseCoreBase

// 对唱歌词的左右分栏 —— Apple Music 歌词页上那种"男声靠左、女声靠右"的排版。
//
// 数据从哪来:中文歌词源**把演唱者写在正文里当前缀**,不是独立字段(Apple 自己用的是
// TTML 的 ttm:agent,每句都有明确归属,那个源我们拿不到)。实测用户库里有**两种**写法,
// 缺一不可:
//
//   ① 行内前缀 —— 标记跟本行歌词同一行:
//        [00:21.15]男：周末守着烤箱
//        [00:25.88]情人节也落单          —— 没有前缀,归属沿用上一个标记
//   ② 独占一行 —— 标记自己占一行,歌词在下一行(实测比 ① 还多):
//        [00:24.83]周杰伦：
//        [00:26.49]没有了联络 后来的生活
//
// "一个标记管到下一个标记"是中文歌词的通行写法,所以往后延续是**读法**,不是猜测。
//
// 大改,原因是三个各自独立的漏洞:
//
//   A. **逐字路径只看第一个词**。真实 YRC 里标记会被拆开:`(881,30,0)男` `(931,20,0)：`
//      甚至 `(24838,154,0)周` `(24992,204,0)杰` `(25196,205,0)伦` `(25401,255,0)：`。
//      只看首词就永远匹配不上 `男：`。13 首带标记的歌**全部**有逐字数据,于是全部走这条路,
//      11 首直接归零(《好好说再见》LRC 里 40 个标记,走到这里剩 0 个)。
//   B. **独占一行的标记被当成没有标记**(旧 splitMarker 的 allowEmptyRest:false),
//      全库 165 处一处都不生效;更糟的是那一行还带着自己的时间戳留在歌词流里当一句词显示
//      ——实测 25 处停留超过 1 秒,《等你下课》里一行「Gary」在屏幕上挂 23.3 秒。
//   C. **只认男/女/合,不认人名**。实测库里的演唱者标记有 周杰伦/Jay/Gary/阿信/方大同/
//      杭盖/王力宏/杨瑞代/CT/MJ/巨炮/Lara/徐/黄/方/杰伦……人名才是更常见的写法。
//
// 逐字时间轴里剥前缀**不能按词删**:标记可能只占某个词的前半截(`男：周`),那个词扛着
// 「周」的发声时间。只能按**字符数**从词序列前端剥(见 strippingPrefix),剥到一半的词改文本、
// 保留时间戳。
public enum LyricDuet {
    /// 一行歌词摆在哪一边。
    public enum Side: String, Equatable, Sendable {
        case leading
        case trailing
        /// 合唱(两人一起)。UI 上居中,跟任何一边都区分得开。
        case center
    }

    // MARK: - 词表

    /// 明确的声部词。这些词本身没有别的意思,**单独出现就算数**,不用过下面那道整份闸。
    ///
    /// 这份名单必须**覆盖** LyricsSyncEngine.speakerLabels(署名过滤的豁免名单)。
    /// 两边曾经不一致:那边豁免了「男合/女合/男女/众/齐/白/旁白/念/说/对白/口白/伴唱」
    /// 这 12 个,这边一个都不认 —— 于是这些行既不会被当署名删掉(豁免了)、也不会被当
    /// 说话人剥掉前缀,原样显示成「旁白：」这种脏行。补齐。
    private static let soloMarkers = [
        "男声", "女声", "男合", "女合", "男", "女", "Male", "Female", "M", "F",
    ]
    private static let groupMarkers = [
        "合唱", "齐唱", "伴唱", "男女", "合", "众", "齐",
        "白", "旁白", "念", "说", "对白", "口白",
        "Both", "All", "Duet", "Chorus", "Together",
    ]

    /// 匿名声部标记 —— 给结构化歌词源(TTML 的 `ttm:agent="v1"`)用。
    ///
    /// TTML 里演唱者只有一个 id、没有名字也没有性别,转成我们的前缀形态时就原样写 `v1：`。
    /// 收进已知词表是为了让它**直通整份闸** —— agent 是上游人工标注的权威信息,不该再拿
    /// 「≥2 个不同标签 + ≥3 处 + 有重复」那套为民间夹带设计的启发式去二次判它。
    private static let anonymousMarkers = (1...8).flatMap { ["v\($0)", "V\($0)"] }

    private static let groupMarkerSet = Set(groupMarkers)
    private static let knownMarkerSet = Set(soloMarkers + groupMarkers + anonymousMarkers)

    /// 同一位歌手的不同写法归成同一个身份。
    ///
    /// 不做归并的话「男」和「男声」会各占一个 order 席位,被当成两位不同的歌手 ——
    /// 「男 → 女 → 男声」会排成 左 → 右 → 左(第 3 位 %2==0),看着对,纯属运气;
    /// 「男 → 男声 → 女」就排成 左 → 右 → 左,同一个人被拆到两边。
    /// amll-ttml-db 的提交规范把这条写成硬要求:同一演唱者在同一首歌里必须始终同侧。
    private static let canonicalMarker: [String: String] = [
        "男声": "男", "男合": "男", "Male": "男", "M": "男",
        "女声": "女", "女合": "女", "Female": "女", "F": "女",
    ]

    /// 合唱类标记:已知的合唱词,以及「Joe Jonas/Nick Jonas」这种几个名字连写的标签(几个人一起唱)。
    private static func isGroup(_ marker: String) -> Bool { groupMarkerSet.contains(marker) || isMultiNameLabel(marker) }

    /// 把标记归一成"身份键"。已知声部词走上面那张表;人名原样返回。
    public static func identity(of marker: String) -> String { canonicalMarker[marker] ?? marker }

    /// 剥掉这一行开头的演唱者标签 —— 给**译文/罗马音**行用。
    ///
    /// 正文行的标签由 `plan` / `planWords` 在排版那一步剥掉,译文和罗马音走的却是另一条路
    /// (`LRCParser.parse` 出来直接按时间戳配对显示),中间没有任何人管它们。表现是主歌词
    /// 显示「Make a little space」、底下译文却是「V1：留出一点空间」(实测 Michael Jackson
    /// 《Heal the World》,applemusic 源 + 机器翻译,95 行全中)。
    ///
    /// 大小写**不敏感**。TTML 的 `ttm:agent` 是小写 `v1`,而机器翻译把它当句首词、
    /// 回吐的是大写 `V1` —— 拿原文那一份 speakers 去精确比对会一行都匹配不上。
    ///
    /// 只认这一份歌词**自己认定过**的标签(speakers 由 `speakers(in:)` 对正文判出来),
    /// 不是见到"短标签 + 冒号"就剥:译文里「他说：我不走了」这种真句子必须留着。
    public static func strippingKnownLabel(_ text: String, speakers: Set<String>) -> String {
        guard !speakers.isEmpty,
              let (label, rest, _) = splitLabel(text),
              !rest.isEmpty,
              speakers.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame })
        else { return text }
        return rest
    }

    // MARK: - 行首标签拆分

    /// 短标签里**不允许**出现的字符:空白和标点(标签跟冒号之间的空白例外,见 splitShortLabel)。
    ///
    /// 这道限制是"标签"和"带冒号的歌词句子"之间的形状差别:行内的 `Chris Tucker: Oh man!` 这种
    /// 带空格的全名因此认不出来,放开空格会把一整类英文歌词句子("Baby: I told you")误判成标签。
    /// 整行只有一个名字加冒号的单独一行另走 standaloneNameLabel,那种形状跟歌词句子分得开。
    private static let labelBreakers: Set<Character> = [
        " ", "\t", "\u{3000}",
        "，", ",", "。", ".", "！", "!", "？", "?", "；", ";",
        "（", "(", "）", ")", "[", "]", "【", "】", "「", "」", "、", "…", "—", "-",
        "\"", "'", "“", "”", "‘", "’",
    ]

    private static let maxLabelCount = 10

    /// 拆出行首的「标签 + 冒号」。
    ///
    /// **只认形状,不判断这个标签是不是演唱者** —— 那是 speakers(in:) 的整份判定要做的事,
    /// 两件事必须分开:合在一个词表里判断,想支持人名就只能把词表整个放开,一放开就把
    /// 「词：方文山」这类署名行也吞进来。
    ///
    /// prefixCount 是标签连同冒号、以及冒号后紧跟的空白在**原串**里占掉的字符数 ——
    /// 逐字路径按这个数字从词序列前端剥(见 strippingPrefix),所以它必须以原串为准,
    /// 不能拿 trim 过的串去算。
    ///
    /// 短标签(splitShortLabel)认不出时,整行只有一个名字标签加冒号的单独一行另走 standaloneNameLabel,
    /// 这时整行都是标签,prefixCount 是整行的字符数。跟引擎 lyricSplitLabel 同一套口径。
    public static func splitLabel(_ text: String) -> (label: String, rest: String, prefixCount: Int)? {
        if let short = splitShortLabel(text) { return short }
        if let name = standaloneNameLabel(text) { return (name, "", text.count) }
        return nil
    }

    /// 短标签:标签里不许有空白和标点(labelBreakers)、最多 maxLabelCount 个字。
    private static func splitShortLabel(_ text: String) -> (label: String, rest: String, prefixCount: Int)? {
        var idx = text.startIndex
        // 跳过行首空白(有些源会在时间戳后面留一个空格)。
        while idx < text.endIndex, text[idx].isWhitespace { idx = text.index(after: idx) }
        let labelStart = idx
        var labelEnd = idx
        var count = 0
        // 标签跟冒号之间允许有空白(`男 : 第一句` 跟 `男：第一句` 是同一种东西),标签**内部**不允许 ——
        // 空白后面又来了别的字,这行就是带冒号的歌词句子。跟引擎 lyricSplitLabel 同一条规则:不认的话
        // 引擎那边算演唱者、拿署名过滤豁免,这边既不剥前缀也不分左右,两侧对同一行给出两种结论。
        var sawSpace = false
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "：" || ch == ":" { break }
            if ch == " " || ch == "\t" || ch == "\u{3000}" {
                sawSpace = true
                idx = text.index(after: idx)
                continue
            }
            if sawSpace || labelBreakers.contains(ch) { return nil }
            count += 1
            if count > maxLabelCount { return nil }
            idx = text.index(after: idx)
            labelEnd = idx
        }
        guard idx < text.endIndex, count > 0 else { return nil }
        let label = String(text[labelStart..<labelEnd])
        var after = text.index(after: idx) // 跳过冒号
        while after < text.endIndex, text[after].isWhitespace { after = text.index(after: after) }
        let prefixCount = text.distance(from: text.startIndex, to: after)
        return (label, String(text[after...]), prefixCount)
    }

    // MARK: - 单独一行的名字标签

    /// 单独一行的拉丁字母名字标签:短标签不许空白和标点,带空格的全名(「Demi Lovato」)、「Anderson .Paak」
    /// 「Lily-Rose Depp」这类认不出来;整行只有「名字 + 冒号」的单独一行另走这一条。行内的「Name Surname: 歌词」
    /// 照旧不认 —— 它跟「Baby, I told you: …」这类带冒号的歌词句子分不开。跟引擎 lyricStandaloneNameLabel
    /// 同一套口径,改一边必须改另一边。
    static func standaloneNameLabel(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last, last == "：" || last == ":" else { return nil }
        let body = String(t.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.contains(":"), !body.contains("："), nameShapedLabel(body) else { return nil }
        return body
    }

    private static let maxNameLabelCount = 40
    private static let maxNameLabelWords = 4

    /// 段落名。单独一行的「Verse 1:」「Pre-Chorus:」不是人;署名过滤认整行段落标记
    /// (`LyricsSyncEngine.matchesSectionMarkerLine`)也用这一张。
    static let sectionWords: Set<String> = [
        "verse", "chorus", "prechorus", "postchorus", "bridge", "hook",
        "intro", "outro", "refrain", "interlude", "breakdown", "instrumental",
        "spoken", "rap", "part", "skit", "coda", "drop",
    ]

    /// 像一个或几个人名的拉丁字母标签 —— 几个名字之间用「/」「&」「,」连起来,每个名字 1~4 个词,每个词首字母大写
    /// 或是数字(词前可以带「.」),词里只有拉丁字母(isLatinLetter)、数字和「.」「-」「'」;整个标签最多 40 个字;
    /// 不含段落名,也不像署名角色(`LyricsSyncEngine.matchesEnglishRoleNoun`)。按 Unicode 标量数,跟引擎一致。
    static func nameShapedLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.unicodeScalars.count <= maxNameLabelCount,
              !LyricsSyncEngine.matchesEnglishRoleNoun(label) else { return false }
        for part in nameParts(label) {
            let words = part.split(whereSeparator: { $0.isWhitespace })
            if words.isEmpty || words.count > maxNameLabelWords { return false }
            for word in words {
                let scalars = Array(word.unicodeScalars.drop(while: { $0 == "." }))
                guard let first = scalars.first, first.properties.isUppercase || isASCIIDigit(first) else { return false }
                for s in scalars where !(isLatinLetter(s) || isASCIIDigit(s) || s == "." || s == "-" || s == "'" || s == "’") {
                    return false
                }
                let core = String(String.UnicodeScalarView(scalars)).replacingOccurrences(of: "-", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: ".'’0123456789")).lowercased()
                if sectionWords.contains(core) { return false }
            }
        }
        return true
    }

    /// 按「/」「&」「＆」「,」拆开的几个名字。
    private static func nameParts(_ label: String) -> [Substring] {
        label.split(whereSeparator: { $0 == "/" || $0 == "&" || $0 == "＆" || $0 == "," })
    }

    /// 「Joe Jonas/Nick Jonas」这种几个名字连写的标签。
    private static func isMultiNameLabel(_ label: String) -> Bool {
        nameParts(label).count >= 2 && nameShapedLabel(label)
    }

    /// 基本拉丁、Latin-1 增补、扩展 A / B、扩展附加区里的字母。跟引擎 lyricLatinLetter 同一张范围表。
    private static func isLatinLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x41...0x5A, 0x61...0x7A: return true
        case 0xC0...0x24F: return s.value != 0xD7 && s.value != 0xF7
        case 0x1E00...0x1EFF: return true
        default: return false
        }
    }

    private static func isASCIIDigit(_ s: Unicode.Scalar) -> Bool { s.value >= 0x30 && s.value <= 0x39 }

    // MARK: - 未知标签的形状闸

    /// 人名标签里**绝不会出现**的字:代词、虚词、动词、语气词。
    ///
    /// 这是把"演唱者"和"叙事/对白句"分开的那道闸。实测挡住的真实例子:
    /// 《Wonderful Tonight》译文里的「我说：」「然后她问我：」(各出现 2~3 次,光靠重复
    /// 次数是挡不住的)、《P. Control》译文里的「她说：」「这位女子说：」。
    private static let nonNameCharacters: Set<Character> = Set(
        "我你他她它们的了着过吗呢吧啊呀哦嗯不没很就都也还又再和跟与及说问答讲道是有在会要能可想觉得看听之乎者然后最先但而且或如果因为所以这那些")

    /// 乐器/职能名的词根。署名行过滤(LyricsSyncEngine 那套)是**逐行**判的,漏网的那些
    /// 会在这里第二次被挡下来 —— 实测漏到这一层的有:乌克丽丽、喇叭、录音工程、数字编辑、
    /// 母带处理、Mellotron、Scratch、Beatbox、第一小提琴、执行制作……
    ///
    /// 跟 LyricsSyncEngine 的角色词表刻意**不共用**:那份表管的是"这行要不要删",误判会
    /// 静默吞掉真歌词;这份表管的是"这个标签算不算演唱者",误判只是少分个栏。爆炸半径不同,
    /// 这边可以放心写宽。
    private static let instrumentRoots = [
        "琴", "鼓", "号", "笛", "箫", "筝", "胡", "铃", "钹", "提琴", "吉他", "贝斯",
        "弦乐", "打击", "合成", "口琴", "竖琴", "单簧", "双簧", "萨克斯", "定音", "电子",
        "乐器", "乐团", "乐队", "编曲", "录音", "混音", "制作", "母带", "工程", "监制",
        "演出", "数字", "执行", "统筹", "企划", "发行", "出品", "作词", "作曲",
        "Scratch", "Beatbox", "Mellotron", "Sample", "Programming",
    ]

    /// **整个标签正好是这个词**才算署名 —— 只能等值比,不能包含比。
    ///
    /// 这批是单字/短词署名标签(「词：方文山」「曲：周杰伦」),用包含判定会当场误杀真人名:
    /// 「曲」是姓(曲婉婷)、「监」在名字里也出现得了。LyricsSyncEngine 那份角色词表出于
    /// 同样的理由"刻意只收双字不收单字",这里换个方式把单字补回来。
    ///
    /// 为什么非补不可(实测抓到的真误判):**串烧 Live 里署名行会重复出现** ——
    /// 《夜曲+窃爱 (Live)》两首各带一份署名,于是「词」x2「曲」x2;
    /// 《大笨钟+暗号+彩虹+龙卷风 (Live)》四首串烧,「词」x4「曲」x4。两者都满足
    /// "≥2 个不同标签 + ≥3 处 + 至少一个重复",整份判据拦不住,只能在形状这一层拦。
    private static let exactCreditLabels: Set<String> = [
        "词", "詞", "曲", "编", "編", "唱", "录", "錄", "混", "监", "監", "译", "譯",
        "词曲", "詞曲", "原唱", "演唱", "歌手", "出品", "发行", "發行", "策划", "策劃",
        "翻唱", "原曲", "歌名", "歌曲", "专辑", "專輯", "标题", "標題", "歌词", "歌詞",
        "OP", "SP", "Vocal", "Lyrics", "Music", "Composer", "Arranger", "Producer",
    ]
    private static let exactCreditLabelsLowered = Set(exactCreditLabels.map { $0.lowercased() })

    /// 未知标签得先长得像个名字,才有资格进入下面的计数。
    ///
    /// 这道形状闸必须够狠,因为下面那道整份闸是**全份一起过**的:一旦某个真演唱者把
    /// 门槛顶开,同一份里其它"长得像名字"的标签会跟着一起被收编。收编的后果不只是多分一
    /// 个栏 —— 它还会拿到署名过滤的豁免(strippingCreditLines 第一条就放行演唱者标签),
    /// 于是「和声：某某」既不会被删、又被剥掉前缀,变成一行看起来像歌词的「某某」。
    /// 审查发现的活回归,靠这里的角色词否决堵住。
    private static func plausibleSpeakerName(_ label: String) -> Bool {
        if label.isEmpty || (label.count > maxLabelCount && !nameShapedLabel(label)) { return false }
        // 不分大小写(「op」「Op」「OP」都是署名),跟引擎那边统一转小写再比同一口径。
        if exactCreditLabelsLowered.contains(label.lowercased()) { return false }
        // 复用署名过滤那张角色词表(和声/监制/母带/翻译…),不再自己重复枚举。
        // 它天然放过真人名:「曲婉婷：」里「曲」虽是角色词,但正则要求它后面紧跟冒号或
        // 另一个角色词,「婉」两者都不是,整条匹配失败 —— 这正是我们想要的行为。
        if LyricsSyncEngine.matchesKeywordCreditPattern(label + "：") { return false }
        // 同一张词表的另一条判据(标签里**含**一个双字角色词)。上面那条是精确角色名的正则,
        // 「版权方」「总策划」「人声编辑」「封面设计」这种"角色词 + 一两个尾字"够不着它,于是
        // 被收进说话人名单 —— 而那份名单回头是署名过滤的豁免,豁免那道门排在所有规则**最前面**,
        // 一进去就再也不看别的判据了。表现:一首每句都带人名标记的对唱歌里,`版权方：…` 原样
        // 显示在第一行,而同一条 `matchesRoleWordCredit` 本来判得出它是署名。
        if LyricsSyncEngine.labelLooksLikeCreditRole(label) { return false }
        // 英文那半边:标签整个由英文角色词组成(「Bass」「Keyboard」「Background Vocal」)。职员表整段重复一遍时
        // 它们凑得够下面的整份闸,认成演唱者就进了署名过滤的豁免。见 08 章决策 77。
        if LyricsSyncEngine.isLatinRoleWordLabel(label) { return false }
        if label.contains(where: { nonNameCharacters.contains($0) }) { return false }
        // 纯数字/纯符号不是名字(「2000瓦：」这种)。
        if !label.contains(where: { $0.isLetter || $0.unicodeScalars.first?.properties.isIdeographic == true }) {
            return false
        }
        let lowered = label.lowercased()
        for root in instrumentRoots where lowered.contains(root.lowercased()) { return false }
        return true
    }

    // MARK: - 整份判定

    /// 未知标签要过的整份闸:≥2 个不同标签、合计 ≥3 处、且至少一个重复出现。
    ///
    /// 三个条件各挡一类东西,缺一不可(数字都是拿用户全库 938 个歌词文件跑出来的):
    /// - **≥2 个不同**:对唱至少两个人。挡掉《PRINCE - Love》里孤零零一个「精神富足时话由心生：」。
    /// - **合计 ≥3 处**:挡掉《好走不见》的「Rap：」+「Rap2：」(段落标记,各 1 次)、
    ///   《早上好》的「小号：」+「小打击乐器组：」(漏网署名)。
    /// - **至少一个重复**:这是最有力的一条。职员表里每个角色只出现一次
    ///   (词 1 次、曲 1 次、编曲 1 次…),而演唱者必然反复开口。挡掉《红尘客栈》那串
    ///   「执行制作/录音师/混音师/录音室/混音室」(5 个标签、5 处,但每个都只 1 次)。
    ///
    /// 实测结果:接受 20 个文件(15 首独立歌曲)全部是真对唱,拒绝的 20 个全部是署名残余
    /// 或一次性标记 —— 零误判、零漏判。
    private static let minDistinctUnknown = 2
    private static let minUnknownOccurrences = 3
    private static let minUnknownRepeat = 2

    /// 既是职员表角色、又会当声部标签用的词。`plausibleSpeakerName` 一律不认它们;`speakers(in:)` 另外计数:自己出现
    /// ≥2 次、同一份里还有一个普通演唱者标签也出现 ≥2 次,才跟着算(「Kirk：」「Choir：」轮流唱)。
    /// 引擎 lyricChoralVoiceLabels 是同一张表。见 08 章决策 79。
    private static let choralVoiceLabels: Set<String> = ["choir", "choirs", "singer", "singers"]

    /// 这份歌词里,哪些行首标签是演唱者。
    ///
    /// 必须拿**署名行过滤之前**的原始行来算,而且算出来的结果要回头喂给署名行过滤当
    /// 豁免名单(见 LyricsSyncEngine.strippingCreditLines 的 speakerExemptions):
    /// 「每一句都带人名标记」的歌(《好好说再见》53 行里 40 行)天然满足署名过滤那道
    /// "命中 ≥3 行且过半"的闸门,不豁免就是整首被删空。
    public static func speakers(in lineTexts: [String]) -> Set<String> {
        var known = Set<String>()
        var unknownCounts: [String: Int] = [:]
        var choralCounts: [String: Int] = [:]
        for text in lineTexts {
            guard let (label, _, _) = splitLabel(text) else { continue }
            if knownMarkerSet.contains(label) {
                known.insert(label)
            } else if plausibleSpeakerName(label) {
                unknownCounts[label, default: 0] += 1
            } else if choralVoiceLabels.contains(label.lowercased()) {
                choralCounts[label, default: 0] += 1
            }
        }
        if unknownCounts.values.contains(where: { $0 >= minUnknownRepeat }) {
            unknownCounts.merge(choralCounts.filter { $0.value >= minUnknownRepeat }) { $0 + $1 }
        }
        var speakers = known
        if unknownCounts.count >= minDistinctUnknown,
           unknownCounts.values.reduce(0, +) >= minUnknownOccurrences,
           unknownCounts.values.contains(where: { $0 >= minUnknownRepeat })
        {
            speakers.formUnion(unknownCounts.keys)
        }
        // 这里**不加**"至少两个身份"的门槛。认出是说话人标记(→ 剥前缀、丢掉独占行、
        // 拿到署名过滤豁免)和判定左右,是两件独立的事:一首只在副歌标了「合：」的歌,
        // 那几行照样不该显示,但它没有"左右"可言。门槛加在 sides(for:) 里。
        return speakers
    }

    /// 至少要认出**两个能分左右的身份**,这一份才谈得上左右。
    ///
    /// 归并之后算(男/男声/男合 是同一个人),而且合唱类不算 —— 它天生居中、不占左右席位。
    /// 只认出一个身份时整首退回"没有对唱信息":
    /// - 只有「合」的歌:若判成"第一个合唱标记之后全程居中",而悬浮窗的 nil 兜底本来就是
    ///   居中 —— 等于白做,还顺带把歌词窗口从左对齐改成了居中,凭空动了排版。
    /// - 只有一位歌手的歌(TTML 规范要求**单人歌也要标** `ttm:agent="v1"`,所以这是常态):
    ///   若判成全程 `.leading`,歌词窗口兜底恰好也是 leading 看不出来,但悬浮窗兜底是
    ///   居中 —— 每一首单人歌都会莫名其妙从居中变成靠左。
    private static func hasEnoughIdentities(_ speakers: Set<String>) -> Bool {
        var solo = Set<String>()
        for m in speakers where !isGroup(m) { solo.insert(identity(of: m)) }
        return solo.count >= 2
    }

    // MARK: - 定边

    /// 给整首歌逐行定边。
    ///
    /// - 标记**向后延续**到下一个标记(见类型注释里那段真实数据)。
    /// - 左右按标记**首次出现的顺序**分,不写死性别:先出现的那位靠左。这样人名前缀也能用,
    ///   而且遇到"女声先开口"的歌不会莫名把她推到右边。
    /// - 合唱类一律居中。
    /// - 第一个标记出现之前的行(前奏,以及整首都没有标记的歌)是 **nil = 没有对唱信息**,
    ///   不是 leading。这个区分很要紧:歌词窗口的默认排版是左对齐、悬浮窗的默认排版是
    ///   居中,把"没信息"和"左边那位"混成同一个值,悬浮窗上每一首普通歌都会莫名其妙从
    ///   居中变成靠左。各视图自己决定 nil 时用什么(`?? .leading` / `?? .center`)。
    ///
    /// 定完边还要过一道整首的比例闸(`hasBalancedVoices`):左右两边里唱得少的那一边不到 `minVoiceShare` 时整首退回
    /// "没有对唱信息"。`counted` 标出哪些行算句数(独占一行、剥完会丢掉的标记行不算);不给时每行都算。
    public static func sides(for markers: [String?], counted: [Bool]? = nil) -> [Side?] {
        guard hasEnoughIdentities(Set(markers.compactMap { $0 })) else {
            return markers.map { _ in nil }
        }
        var order: [String] = [] // 已出现过的独唱标记,按首次出现排
        var current: Side?
        var out: [Side?] = []
        out.reserveCapacity(markers.count)
        for marker in markers {
            if let marker {
                if isGroup(marker) {
                    current = .center
                } else {
                    // 按**身份**排席位,不是按标记原文 —— 见 canonicalMarker。
                    let marker = identity(of: marker)
                    if !order.contains(marker) { order.append(marker) }
                    // 第 1 位靠左、第 2 位靠右;第 3 位及以后(极少见)回到左边,
                    // 总比凭空造出第三种排版好。
                    current = (order.firstIndex(of: marker) ?? 0) % 2 == 0 ? .leading : .trailing
                }
            }
            out.append(current)
        }
        guard hasBalancedVoices(out, counted: counted) else { return markers.map { _ in nil } }
        return out
    }

    /// 左右两边里唱得少的那一边,句数至少占左右两边合计的这一份,才按对唱分左右。
    public static let minVoiceShare = 0.1

    /// 左右两边的句数够不够得上对唱:数定完边之后靠左、靠右的行(标记向后延续的行也算,合唱和没有对唱信息的行不算)。
    /// 结构化歌词源会给几乎一个人唱完的歌标上第二位演唱者(只有一两句和声、插话),按对唱排的话整首都贴着一条边线,
    /// 短的译文、下一句看着就是靠左。见 08 章决策 67。
    public static func hasBalancedVoices(_ sides: [Side?], counted: [Bool]?) -> Bool {
        var leading = 0, trailing = 0
        for (i, side) in sides.enumerated() where counted.map({ i < $0.count ? $0[i] : true }) ?? true {
            switch side {
            case .leading: leading += 1
            case .trailing: trailing += 1
            case .center, nil: break
            }
        }
        let total = leading + trailing
        guard total > 0 else { return true }
        return Double(min(leading, trailing)) >= Double(total) * minVoiceShare
    }

    // MARK: - 整行路径

    /// 一次算完:逐行剥掉标记、给出每行摆哪一边、以及**哪几行该整行丢掉**。
    ///
    /// dropped 是这次重写新加的:独占一行的标记(`[00:24.83]周杰伦：`)剥完什么都不剩,
    /// 它不是一句歌词,不该占着自己的时间戳在屏幕上显示。调用方按 dropped 过滤掉这些行。
    public static func plan(lineTexts texts: [String]) -> (texts: [String], sides: [Side?], dropped: [Bool]) {
        let speakerSet = speakers(in: texts)
        var outTexts: [String] = []
        var markers: [String?] = []
        var dropped: [Bool] = []
        outTexts.reserveCapacity(texts.count)
        markers.reserveCapacity(texts.count)
        dropped.reserveCapacity(texts.count)
        for text in texts {
            guard let (label, rest, _) = splitLabel(text), speakerSet.contains(label) else {
                outTexts.append(text)
                markers.append(nil)
                dropped.append(false)
                continue
            }
            outTexts.append(rest)
            markers.append(label)
            dropped.append(rest.isEmpty)
        }
        return (outTexts, sides(for: markers, counted: dropped.map { !$0 }), dropped)
    }

    // MARK: - 逐字路径

    /// 从词序列前端剥掉 count 个字符,可以跨词。
    ///
    /// 剥到一半的词**改文本、保留时间戳** —— 它扛着后半截字的发声时间(`男：周` 里的「周」)。
    /// 整个被剥完的词才丢掉。
    static func strippingPrefix(_ words: [LyricWord], count: Int) -> [LyricWord] {
        var remaining = count
        var out = words
        while remaining > 0, let first = out.first {
            let len = first.text.count
            if len <= remaining {
                remaining -= len
                out.removeFirst()
            } else {
                let kept = String(first.text.dropFirst(remaining))
                out[0] = LyricWord(startMs: first.startMs, durationMs: first.durationMs, text: kept)
                remaining = 0
            }
        }
        // 剥完可能剩个前导空格词。
        while let first = out.first, first.text.trimmingCharacters(in: .whitespaces).isEmpty {
            out.removeFirst()
        }
        return out
    }

    /// 逐字版的 plan。
    ///
    /// 判定必须在**整行拼起来**的文本上做,不能只看第一个词 —— 这正是重写前那个让 11 首歌
    /// 归零的 bug:真实 YRC 里 `男：` 是 `男` + `：` 两个词,`周杰伦：` 是四个词。
    public static func planWords(_ lines: [LyricLineWords]) -> (lines: [LyricLineWords], sides: [Side?], dropped: [Bool]) {
        let joined = lines.map { $0.words.map(\.text).joined() }
        let speakerSet = speakers(in: joined)
        var outLines: [LyricLineWords] = []
        var markers: [String?] = []
        var dropped: [Bool] = []
        outLines.reserveCapacity(lines.count)
        markers.reserveCapacity(lines.count)
        dropped.reserveCapacity(lines.count)
        for (line, text) in zip(lines, joined) {
            guard let (label, rest, prefixCount) = splitLabel(text), speakerSet.contains(label) else {
                outLines.append(line)
                markers.append(nil)
                dropped.append(false)
                continue
            }
            let stripped = strippingPrefix(line.words, count: prefixCount)
            outLines.append(LyricLineWords(timeMs: line.timeMs, words: stripped))
            markers.append(label)
            dropped.append(rest.isEmpty || stripped.isEmpty)
        }
        return (outLines, sides(for: markers, counted: dropped.map { !$0 }), dropped)
    }
}
