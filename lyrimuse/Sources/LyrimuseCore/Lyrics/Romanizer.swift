import Foundation
import LyrimuseCoreBase

/// 歌词正文的简繁偏好。只影响**显示**,不动缓存里存的原文 —— 随时切回来都是无损的。
public enum ChineseVariant: String, CaseIterable, Sendable {
    case off, simplified, traditional

    /// `converted(_:)` 会不会真的改动这段文字 —— 也就是"简繁转换对它有没有用"。
    ///
    /// 抽成单独一个判据,是为了让**所有**依赖"这段文字算不算中文"的地方共用
    /// 同一份逻辑,不可能各自漂开:
    ///   - `converted(_:)` 自己的早退(下面);
    ///   - `LocalPlaybackSource.sawChineseLyrics`(粘性,设置页据它决定露不露出开关)——
    ///     那边原本就手抄了一份一模一样的条件,注释还专门写了"判据跟 ChineseVariant.converted
    ///     一致",正说明这是一份该被共享的逻辑,不是巧合;
    ///   - `LocalPlaybackSource.currentLyricsSupportsChineseVariant`(不粘,悬浮窗右键菜单
    ///     据它决定显不显示「简繁转换」)。
    ///
    /// 判据是"有汉字、且没有假名",**不是**"整首歌是不是中文歌"。这两者不等价,而且
    /// 用后者会出真 bug:
    ///   - `Romanizer.songScript(of:)` 把"含谚文"排在"含汉字"**之前**判,于是韩文歌里的
    ///     汉字(漢字)会让它返回 `.korean` —— 但 `converted(_:)` 并没有谚文守卫,照样会把
    ///     那些汉字转掉。按 songScript 隐藏菜单 = **正在转换、而开关不见了**,那正是
    ///     SettingsView 里那条「只要它还在起作用,就一定看得见」要防的最坏状态。
    ///   - 反方向:`looksJapaneseSong` 按**行占比**判,而这里按"有没有假名"判 —— 一首只有
    ///     3/75 行带假名的中文歌,前者说不是日文歌、后者说是,按前者显示菜单就成了"菜单在、
    ///     点了没反应"。
    /// 共用同一个判据之后,这两类不一致都不可能出现:**菜单显示 ⟺ 转换真的会发生**。
    public static func affects(_ text: String) -> Bool {
        !text.isEmpty && Romanizer.containsHan(text) && !Romanizer.looksJapanese(text)
    }

    /// 设置「歌词 › 语言」的「繁简」卡出不出现:系统首选语言里有中文、界面语言是中文(`uiLanguage` 是界面实际用的语言包)、
    /// 放过中文歌词,任一成立就出现;已经不是「不转换」时一定出现 —— 歌词正在被转换,开关不能不见。
    public static func settingsCardShown(readsChinese: Bool, uiLanguage: String, hasSeenChineseLyrics: Bool,
                                         current: ChineseVariant) -> Bool {
        readsChinese || UILanguage.isChineseFamilyTag(uiLanguage) || hasSeenChineseLyrics || current != .off
    }

    /// 只对**中文**歌词生效,日文歌一律原样返回。
    ///
    /// 日文汉字里有大量新字体(学/国/条…),简繁转换会把它们一起改掉(学→學、国→國),
    /// 那不是"转成繁体",是把日文写坏。判据用"这段文字里有没有假名"——有假名就是日文,
    /// 中文歌不会有假名。
    ///
    /// 转换本身交给 `ChineseVariantConversion`:按行抽出看得见的文字(跳过时间标签)交给 ICU 的
    /// Simplified-Traditional / Traditional-Simplified,再修 ICU 写错的几类字(「梦里」的「里」、「沈默」、
    /// 简体里的「具乐部」);日文/拉丁字符完全不动。见 08 章决策 35。
    ///
    /// 但 ICU(以及 OpenCC)只管**繁简**,不管**异体字**,转简体时必须再补一层
    /// `HanVariants` —— 现象是「开了简体还是看到繁体」,实例是《开不了口 (Live)》:
    /// ICU 把那首歌 37 种字符全转对了,只剩「妳」没动而它出现 21 次,整屏都是。「妳」不是
    /// 「你」的繁体,是大陆已淘汰、港台仍在用的异体字,所以两边的繁简表里都没有它。
    /// 完整判据和收录标准见 HanVariants。
    ///
    /// 反方向(转繁体)**刻意不做**异体字映射:简体只有「你」,转繁体时无从判断该写「你」
    /// 还是「妳」,那要猜被称呼者的性别。
    public func converted(_ text: String) -> String {
        guard self != .off, Self.affects(text) else { return text }
        return self == .simplified
            ? HanVariants.normalizeToSimplified(ChineseVariantConversion.toSimplified(text))
            : ChineseVariantConversion.toTraditional(text)
    }
}


// 罗马音兜底——LyricsSyncEngine 现有的罗马音字段完全依赖网易云服务端"恰好给这首歌算好了
// lyrics_roma"(见 enrich.go/引擎那边),源没给就是空,中文歌曲的拼音、日文歌曲的
// 罗马字完全没有客户端兜底。补上:在服务端没给这个字段时现算一份兜底(日文走系统分词器,
// 韩文按读音规则,其余走系统音译)——真正的专业标注仍然优先用服务端字段(见调用点)。
public enum Romanizer {
    /// 现算一份罗马音。`japanese` 由调用方按**整首歌**判定后传进来(见 looksJapanese)。
    ///
    /// 日文**必须**走形态分析,不能用 ICU 的 Any-Latin。汉字是中日共用的文字系统,而
    /// Any-Latin 对汉字一律按普通话读——现象是的正是这个:
    ///
    ///     火曜日の朝は   → Any-Latin: "huǒ yào rìno cháoha"   —— 拼音,完全不对
    ///                    → 形态分析: "kayou hi no asa ha"
    ///     受話器を取った君 → Any-Latin: "shòu huà qìwo qǔtta jūn"
    ///                    → 形态分析: "juwa ki wo totta kimi"
    ///
    /// 那次只解决了"别给纯中文歌加拼音"(靠 songLooksJapanese 整首拦掉),
    /// 但日文行里夹着的汉字照样走 Any-Latin,于是假名出罗马字、汉字出拼音,混在一行里。
    ///
    /// 韩文同样不能直接交给 Any-Latin:它是逐字母转写,不按读音(사랑해 → salanghae、없어 → eobs-eo),
    /// 所以谚文先由 `KoreanRomanization` 按读音转(saranghae、eopseo),剩下的字符再走 Any-Latin。见 10 章决策 33。
    /// 泰文、西里尔字母这类片段在这之前先由 `WorldRomanization` 按各自的标准转,见 10 章决策 49。
    /// 汉字的普通话读音由 `MandarinReading` 在 Any-Latin 的结果上按词改(觉得 jué de、音乐 yīn yuè)。
    public static func romanize(
        _ text: String, japanese: Bool = false,
        marks: [KanaAnnotation.Mark] = [], songScript: LyricScript = .other,
        mandarin: MandarinReading.Style = .byWord
    ) -> String? {
        guard !text.isEmpty else { return nil }
        // 日文歌里夹的纯英文行不要送进分词器:它会按词边界重新加空格,产出一份跟原文只差
        // 空格的"读音",纯属噪声。只有真的含假名/汉字的行才需要读音。
        if japanese, looksJapanese(text) || containsHan(text),
            let reading = japaneseReading(text, marks: marks), reading != text
        {
            return reading
        }
        // 输出等于输入(原文本来就是拉丁字母,音译是无操作)时返回 nil——不展示一份跟原文
        // 一模一样的"读音",那对用户没有任何信息增量,徒增一行重复文字。
        let world = WorldRomanization.romanize(text, song: songScript)
        let korean = containsHangul(world) ? KoreanRomanization.romanize(world) : world
        guard !isLatinWithLookalikes(text),
            let transformed = MandarinReading.latin(korean, style: mandarin),
            transformed != text
        else { return nil }
        return transformed
    }

    /// 拉丁字母的行里夹着冒充拉丁字母的西里尔、希腊字母(「Bеrhadapan」的 е 是西里尔字母):音译出来只是把那几个字母
    /// 换成长得一样的拉丁字母,当读音就是底下多一行看不出差别的原文。判据:拉丁字母以外的字母全是形近字母,而且冒充的
    /// 多于自成一词的。冒充的是混在拉丁字母词里的,以及行里有拉丁字母时一两个字母自成一词的(「fin е」);三个字母以上
    /// 整词都是形近字母的(「Hey ура」)照旧标。见 10 章决策 63。
    public static func isLatinWithLookalikes(_ text: String) -> Bool {
        var mixed = 0, short = 0, standalone = 0, lineLatin = false
        var wordLatin = false, wordLookalikes = 0
        func endWord() {
            if wordLatin {
                mixed += wordLookalikes
            } else if wordLookalikes <= 2 {
                short += wordLookalikes
            } else {
                standalone += wordLookalikes
            }
            wordLatin = false
            wordLookalikes = 0
        }
        for scalar in text.unicodeScalars {
            guard scalar.properties.isAlphabetic else {
                endWord()
                continue
            }
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x2AF, 0x1E00...0x1EFF:
                wordLatin = true
                lineLatin = true
            default:
                guard latinLookalikes.contains(scalar) else { return false }
                wordLookalikes += 1
            }
        }
        endWord()
        return lineLatin && mixed + short > standalone
    }

    /// 跟拉丁字母长得一样的西里尔、希腊字母。小写的 в к м н т 这类在多数字体里不像拉丁字母,不收。
    private static let latinLookalikes = Set(
        "АВЕКМНОРСТУХІЈЅԚԜаеорсухіјѕԁһӏԛԝ" + "ΑΒΕΖΗΙΚΜΝΟΡΤΥΧαιονυ"
    ).reduce(into: Set<Unicode.Scalar>()) { $0.formUnion($1.unicodeScalars) }

    /// 这一行里有没有需要标读音的文字:音译成拉丁字母之后跟原文不一样。英文(带不带重音)、数字、
    /// 标点、全角标点原样穿透,判假;谚文、假名、汉字、西里尔字母、泰文判真。跟 `romanize` 末尾
    /// 那道「输出等于输入就不给」同一个判据。音译失败时判真,不替调用方拦掉什么。
    /// 全是 ASCII 直接判假、见到假名 / 谚文音节 / 常用汉字直接判真,不建音译器(建一个比判一行贵得多);
    /// 其余的照旧整行音译比对。
    public static func needsRomanization(_ text: String) -> Bool {
        var onlyASCII = true
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0D, 0x20...0x7E: continue
            case 0x3041...0x3096, 0x30A1...0x30FA, 0xAC00...0xD7A3, 0x4E00...0x9FFF: return true
            // 僧伽罗文:系统 ICU 没有它的音译(原样返回),下面那道比对会判成不要读音;读音由 IndicRomanization 自带的表出。
            // 见 10 章决策 67。
            case 0x0D80...0x0DFF: return true
            default: onlyASCII = false
            }
        }
        if onlyASCII || isLatinWithLookalikes(text) { return false }
        guard let transformed = text.applyingTransform(.toLatin, reverse: false) else { return true }
        return transformed != text
    }

    // 系统自带的日语形态分析:按词切开,每个词问它的拉丁转写。这是 Apple 平台上拿日文读音
    // 的标准做法,kanji 的读音由词典决定,而不是逐字音译。
    private static let japaneseLocale = CFLocaleCreate(
        nil, CFLocaleIdentifier("ja_JP" as CFString))
    static let japaneseTokenizers = StringTokenizerPool(
        unit: kCFStringTokenizerUnitWordBoundary, locale: japaneseLocale)

    /// 助词读音修正。は/へ/を 作助词时读 wa/e/o,而分词器给的是**字面**读音 ha/he/wo ——
    /// Apple Music 标的是前者,这也是日语实际的念法。
    ///
    /// 判据是「这个 token 恰好就是这一个假名」。实测 CFStringTokenizer 对日文
    /// 的切分:助词总是被单独切成一个 token(「今/は/まだ/悲しい」「本/を/読む」
    /// 「海/へ/行く」),而词内部的同一个假名不会单独成词(「あなた」是一整个 token,不会
    /// 切出中间的「な」)。所以只改单独成词的那些,词里的假名一概不碰。
    ///
    /// 另外单列几个固定语:它们被当成**一个**词切出来(「こんにちは」→ 一个 token,读音
    /// kon'nichiha),规则套不上,但词尾那个は历史上同样是助词、实际就念 wa。这个表只收
    /// "整词固定、且词尾は必读wa"的少数几个,不做通用推测。
    ///
    /// 返回 nil 表示"这个片段不需要修正",照用分词器给的读音。
    static func particleLatin(for piece: String) -> String? {
        switch piece {
        case "は": return "wa"
        case "へ": return "e"
        case "を": return "o"
        case "こんにちは": return "konnichiwa"
        case "こんばんは": return "konbanwa"
        default: return nil
        }
    }

    /// 阿拉伯数字后面紧跟「人」「つ」的词(「2人」「３人」「3つ」)的读音:数字换成汉字数字再转写(二人 → futari、
    /// 三つ → mittsu)。这两个量词前面的数字读法不规则,分词器读不对:半角数字加「人」整个出拼音(2rén),别的是
    /// 数字单独切开、量词逐字硬读(2 nin、3 tsu)。别的量词(3時、100年)照用分词器的读音 —— 换成汉字数字反而会
    /// 读错(三本 → mimoto),见 10 章决策 35。不是这个形状、带小数点或千分位、数字换不成汉字数字的返回 nil。
    static func numeralReading(_ piece: String) -> String? {
        guard let first = piece.unicodeScalars.first, asciiDigit(first) != nil,
              let counter = piece.unicodeScalars.first(where: { asciiDigit($0) == nil }),
              counter == "人" || counter == "つ"
        else { return nil }
        var converted = ""
        var digits = ""
        func flushDigits() -> Bool {
            guard !digits.isEmpty else { return true }
            guard !(digits.count > 1 && digits.hasPrefix("0")), let value = Int(digits),
                  let kanji = kanjiNumeral(value)
            else { return false }
            converted += kanji
            digits = ""
            return true
        }
        for scalar in piece.unicodeScalars {
            if let digit = asciiDigit(scalar) {
                digits.unicodeScalars.append(digit)
                continue
            }
            if [".", ",", "．", "，"].contains(Character(scalar)) { return nil }
            guard flushDigits() else { return nil }
            converted.unicodeScalars.append(scalar)
        }
        guard flushDigits() else { return nil }
        let tokens = japaneseTokenizers.withTokenizer(for: converted as CFString) { tokenizer -> [String]? in
            var tokens: [String] = []
            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                guard let reading = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String, !reading.isEmpty
                else { return nil }
                tokens.append(reading)
            }
            return tokens
        }
        guard let tokens, !tokens.isEmpty else { return nil }
        return mergeSokuon(tokens).joined(separator: " ")
    }

    /// 半角或全角数字换成半角,其余返回 nil。
    private static func asciiDigit(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar.value {
        case 0x30...0x39: return scalar
        case 0xFF10...0xFF19: return Unicode.Scalar(scalar.value - 0xFF10 + 0x30)
        default: return nil
        }
    }

    /// 1 到 99999999 的汉字数字(2026 → 二千二十六),其余返回 nil。
    private static func kanjiNumeral(_ value: Int) -> String? {
        guard (1..<100_000_000).contains(value) else { return nil }
        let names = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        func belowTenThousand(_ v: Int) -> String {
            var out = ""
            var rest = v
            for (unit, name) in [(1000, "千"), (100, "百"), (10, "十")] {
                let d = rest / unit
                if d > 0 { out += (d == 1 ? "" : names[d]) + name }
                rest %= unit
            }
            return out + names[rest]
        }
        let man = value / 10_000
        return (man > 0 ? belowTenThousand(man) + "万" : "") + belowTenThousand(value % 10_000)
    }

    /// 分词器把数字单独切成一段、后面紧挨着「人」或「つ」开头的一段时(「２」「人」、「3」「つ」),两段并成一段、
    /// 按 `numeralReading` 读。
    private static func mergingNumeralCounters(_ segments: [JapaneseSegment], in text: String) -> [JapaneseSegment] {
        guard segments.count > 1 else { return segments }
        let units = Array(text.utf16)
        func piece(_ seg: JapaneseSegment) -> String? {
            guard seg.utf16End <= units.count else { return nil }
            return String(utf16CodeUnits: Array(units[seg.utf16Start..<seg.utf16End]), count: seg.utf16Length)
        }
        var out: [JapaneseSegment] = []
        var i = 0
        while i < segments.count {
            let seg = segments[i]
            if i + 1 < segments.count, segments[i + 1].utf16Start == seg.utf16End,
               let head = piece(seg), !head.isEmpty, head.unicodeScalars.allSatisfy({ asciiDigit($0) != nil }),
               let tail = piece(segments[i + 1]), let first = tail.first, first == "人" || first == "つ",
               let reading = numeralReading(head + tail)
            {
                out.append(JapaneseSegment(
                    utf16Start: seg.utf16Start, utf16Length: seg.utf16Length + segments[i + 1].utf16Length, latin: reading,
                    kana: kanaFromLatin(reading)))
                i += 2
                continue
            }
            out.append(seg)
            i += 1
        }
        return out
    }

    /// 只由符号组成的片段(「-」)被分词器读成了词(kara):读音用原文。标点本来就读不出字母,不受影响。见 10 章决策 81。
    static func readsSymbolAsWord(_ piece: String, _ latin: String) -> Bool {
        !piece.isEmpty && !piece.contains(where: { $0.isLetter || $0.isNumber || $0.isWhitespace })
            && latin.contains(where: { $0.isASCII && $0.isLetter })
    }

    /// 量词连读的读音,下标依次是前面的数为 1…9、十、百、千、何;`plain` 是分词器给量词单独那段的读音里算作量词读法的。
    private struct CounterForms {
        let forms: [String]
        let plain: Set<String>
    }

    private static let counterForms: [Character: CounterForms] = [
        "匹": CounterForms(forms: ["ippiki", "nihiki", "sanbiki", "yonhiki", "gohiki", "roppiki", "nanahiki", "happiki",
                                   "kyuuhiki", "juppiki", "hyappiki", "senbiki", "nanbiki"], plain: ["hiki", "piki", "biki"]),
        "本": CounterForms(forms: ["ippon", "nihon", "sanbon", "yonhon", "gohon", "roppon", "nanahon", "happon",
                                   "kyuuhon", "juppon", "hyappon", "senbon", "nanbon"], plain: ["hon", "pon", "bon"]),
        "杯": CounterForms(forms: ["ippai", "nihai", "sanbai", "yonhai", "gohai", "roppai", "nanahai", "happai",
                                   "kyuuhai", "juppai", "hyappai", "senbai", "nanbai"], plain: ["hai", "pai", "bai"]),
        "分": CounterForms(forms: ["ippun", "nifun", "sanpun", "yonpun", "gofun", "roppun", "nanafun", "happun",
                                   "kyuufun", "juppun", "hyappun", "senpun", "nanpun"], plain: ["fun", "pun"]),
        "歩": CounterForms(forms: ["ippo", "niho", "sanpo", "yonho", "goho", "roppo", "nanaho", "happo",
                                   "kyuuho", "juppo", "hyappo", "senpo", "nanpo"], plain: ["ho", "po"]),
        "回": CounterForms(forms: ["ikkai", "nikai", "sankai", "yonkai", "gokai", "rokkai", "nanakai", "hakkai",
                                   "kyuukai", "jukkai", "hyakkai", "senkai", "nankai"], plain: ["kai"]),
        "階": CounterForms(forms: ["ikkai", "nikai", "sangai", "yonkai", "gokai", "rokkai", "nanakai", "hakkai",
                                   "kyuukai", "jukkai", "hyakkai", "sengai", "nangai"], plain: ["kai", "gai"]),
        "個": CounterForms(forms: ["ikko", "niko", "sanko", "yonko", "goko", "rokko", "nanako", "hakko",
                                   "kyuuko", "jukko", "hyakko", "senko", "nanko"], plain: ["ko"]),
        "曲": CounterForms(forms: ["ikkyoku", "nikyoku", "sankyoku", "yonkyoku", "gokyoku", "rokkyoku", "nanakyoku",
                                   "hakkyoku", "kyuukyoku", "jukkyoku", "hyakkyoku", "senkyoku", "nankyoku"], plain: ["kyoku"]),
        "軒": CounterForms(forms: ["ikken", "niken", "sangen", "yonken", "goken", "rokken", "nanaken", "hakken",
                                   "kyuuken", "jukken", "hyakken", "sengen", "nangen"], plain: ["ken", "gen"]),
        "件": CounterForms(forms: ["ikken", "niken", "sanken", "yonken", "goken", "rokken", "nanaken", "hakken",
                                   "kyuuken", "jukken", "hyakken", "senken", "nanken"], plain: ["ken"]),
        "冊": CounterForms(forms: ["issatsu", "nisatsu", "sansatsu", "yonsatsu", "gosatsu", "rokusatsu", "nanasatsu",
                                   "hassatsu", "kyuusatsu", "jussatsu", "hyakusatsu", "sensatsu", "nansatsu"], plain: ["satsu"]),
        "頭": CounterForms(forms: ["ittou", "nitou", "santou", "yontou", "gotou", "rokutou", "nanatou", "hattou",
                                   "kyuutou", "juttou", "hyakutou", "sentou", "nantou"], plain: ["tou"]),
        "着": CounterForms(forms: ["icchaku", "nichaku", "sanchaku", "yonchaku", "gochaku", "rokuchaku", "nanachaku",
                                   "hacchaku", "kyuuchaku", "jucchaku", "hyakuchaku", "senchaku", "nanchaku"], plain: ["chaku"]),
    ]

    private static let kanjiDigits: [Character: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let kanjiUnits: [Character: Int] = ["十": 10, "百": 100, "千": 1000]

    /// 数词的值:汉字数字(一…九、十、百、千、万)或阿拉伯数字,「何」为 0;逐位写、带「〇」的(二〇二六)按各位拼成的数。
    /// 逐位写却没有「〇」的(一九九九)、「〇」打头的、汉字和阿拉伯数字混写的、超出 1 亿的返回 nil。
    static func numeralValue(_ s: String) -> Int? {
        if s == "何" { return 0 }
        guard !s.isEmpty else { return nil }
        if s.contains("〇") { return positionalValue(s) }
        if s.unicodeScalars.allSatisfy({ asciiDigit($0) != nil }) {
            let digits = String(String.UnicodeScalarView(s.unicodeScalars.compactMap(asciiDigit)))
            guard !(digits.count > 1 && digits.hasPrefix("0")), let v = Int(digits), (1..<100_000_000).contains(v)
            else { return nil }
            return v
        }
        var total = 0, section = 0, digit = 0, lastUnit = Int.max, sawMan = false
        for ch in s {
            if let d = kanjiDigits[ch] {
                guard digit == 0 else { return nil }
                digit = d
            } else if let u = kanjiUnits[ch] {
                guard u < lastUnit else { return nil }
                section += (digit == 0 ? 1 : digit) * u
                digit = 0
                lastUnit = u
            } else if ch == "万" {
                section += digit
                guard !sawMan, section > 0 else { return nil }
                total = section * 10_000
                section = 0
                digit = 0
                lastUnit = Int.max
                sawMan = true
            } else {
                return nil
            }
        }
        let value = total + section + digit
        return (1..<100_000_000).contains(value) ? value : nil
    }

    private static let digitLatin = ["", "ichi", "ni", "san", "yon", "go", "roku", "nana", "hachi", "kyuu"]

    /// 数的读音(三十三 → sanjuusan、三百 → sanbyaku、二千一 → nisen'ichi),0 为空串。
    static func numeralLatin(_ value: Int) -> String {
        func below(_ v: Int) -> String {
            let th = v / 1000, h = v / 100 % 10, t = v / 10 % 10, o = v % 10
            var out = ""
            if th > 0 { out += [1: "sen", 3: "sanzen", 8: "hassen"][th] ?? digitLatin[th] + "sen" }
            if h > 0 {
                out = joiningMorae(out, [1: "hyaku", 3: "sanbyaku", 6: "roppyaku", 8: "happyaku"][h] ?? digitLatin[h] + "hyaku")
            }
            if t > 0 { out = joiningMorae(out, (t == 1 ? "" : digitLatin[t]) + "juu") }
            return joiningMorae(out, digitLatin[o])
        }
        let man = value / 10_000
        return joiningMorae(man > 0 ? below(man) + "man" : "", below(value % 10_000))
    }

    /// 两段读音连写:前一段以 n 结尾、后一段以元音、y、n 开头时中间加撇号(sen'ichi、nisen'yon、sen'nana),
    /// 跟分词器的转写写法一致;不加的话换回假名会读错(senichi → せにち)。
    static func joiningMorae(_ head: String, _ tail: String) -> String {
        guard head.hasSuffix("n"), let first = tail.first, "aiueoyn".contains(first) else { return head + tail }
        return head + "'" + tail
    }

    /// 数加量词连读的读音(三十三匹 → sanjuusanbiki、二十本 → nijuppon、何回 → nankai):变音只看最后一位。
    /// 最后一位落在百、千以上的倍数(三百、二千、一万)返回 nil。
    static func counterLatin(_ value: Int, _ counter: Character) -> String? {
        guard let forms = counterForms[counter]?.forms else { return nil }
        if value == 0 { return forms[12] }
        let ones = value % 10
        if ones > 0 { return joiningMorae(numeralLatin(value - ones), forms[ones - 1]) }
        let tens = value / 10 % 10
        if tens > 0 { return joiningMorae(joiningMorae(numeralLatin(value - tens * 10), tens > 1 ? digitLatin[tens] : ""), forms[9]) }
        if value == 100 { return forms[10] }
        if value == 1000 { return forms[11] }
        return nil
    }

    private static func isNumeralPiece(_ piece: String) -> Bool {
        !piece.isEmpty && (piece == "何" || piece.allSatisfy { ch in
            kanjiDigits[ch] != nil || kanjiUnits[ch] != nil || ch == "万"
                || (ch.unicodeScalars.count == 1 && asciiDigit(ch.unicodeScalars.first!) != nil)
        } || positionalValue(piece) != nil)
    }

    /// 数词(汉字数字、阿拉伯数字、「何」、`readingKanjiZeros` 并好的逐位数)后面紧挨着一个量词(匹、本、杯、分、回、個……)时并成一段,按促音、浊化
    /// 连读(`counterLatin`)。分词器把量词切开、给固定读音(三匹 → san hiki,本一律读 pon),不随前面的数变音;
    /// 整段切成一个词、读成人名地名的(三本 mimoto、千歩 chiho)也换。不动的:整段读音以数的读音开头的(十分 juubun、
    /// 千本 senbon)、量词那段的读音不是量词读法的(百分 bun)、数词前面还连着数字或小数点的、带源假名标注的片段。
    /// 跟 `numeralReading` 不同,这里按表连读,不把阿拉伯数字换成汉字再分词(三本会读成 mimoto)。见 10 章决策 81。
    private static func joiningCounterReadings(
        _ segments: [JapaneseSegment], in text: String, annotated: Set<Int>
    ) -> [JapaneseSegment] {
        let ns = text as NSString
        func piece(_ seg: JapaneseSegment) -> String? {
            annotated.contains(seg.utf16Start) ? nil : ns.substringIfInBounds(location: seg.utf16Start, length: seg.utf16Length)
        }
        guard segments.contains(where: { seg in piece(seg)?.last.map { counterForms[$0] != nil } ?? false }) else {
            return segments
        }
        func joined(_ first: JapaneseSegment, _ last: JapaneseSegment, _ latin: String) -> JapaneseSegment {
            JapaneseSegment(utf16Start: first.utf16Start, utf16Length: last.utf16End - first.utf16Start, latin: latin,
                            kana: kanaFromLatin(latin))
        }
        func afterNumber(_ i: Int) -> Bool {
            guard i > 0, segments[i - 1].utf16End == segments[i].utf16Start, let prev = piece(segments[i - 1])
                ?? ns.substringIfInBounds(location: segments[i - 1].utf16Start, length: segments[i - 1].utf16Length),
                let ch = prev.last
            else { return false }
            return ch.isNumber || ".,．，".contains(ch) || kanjiDigits[ch] != nil || kanjiUnits[ch] != nil || ch == "万"
        }
        var out: [JapaneseSegment] = []
        var i = 0
        while i < segments.count {
            var j = i
            var numeral = ""
            if !afterNumber(i) {
                while j < segments.count, j == i || segments[j].utf16Start == segments[j - 1].utf16End,
                      let p = piece(segments[j]), isNumeralPiece(p), !(j > i && p == "何")
                {
                    numeral += p
                    j += 1
                }
            }
            if j > i, j < segments.count, segments[j].utf16Start == segments[j - 1].utf16End,
               let p = piece(segments[j]), p.count == 1, let counter = p.first,
               counterForms[counter]?.plain.contains(segments[j].latin.lowercased()) == true,
               let value = numeralValue(numeral), let latin = counterLatin(value, counter)
            {
                out.append(joined(segments[i], segments[j], latin))
                i = j + 1
                continue
            }
            let seg = segments[i]
            if !afterNumber(i), let p = piece(seg), p.count >= 2, let counter = p.last, counterForms[counter] != nil,
               let value = numeralValue(String(p.dropLast())), let latin = counterLatin(value, counter),
               !seg.latin.lowercased().hasPrefix(value == 0 ? "nan" : numeralLatin(value))
            {
                out.append(joined(seg, seg, latin))
                i += 1
                continue
            }
            out.append(seg)
            i += 1
        }
        return out
    }

    /// 逐位写、带「〇」的汉字数字(二〇二四、一〇〇)的值:只由一…九和「〇」组成、两到八位、不以「〇」打头,其余返回 nil。
    /// 不带「〇」的(七五三)不算,那多半是一个词。
    static func positionalValue(_ s: String) -> Int? {
        guard s.count >= 2, s.count <= 8, s.first != "〇", s.contains("〇") else { return nil }
        var value = 0
        for ch in s {
            guard let d = ch == "〇" ? 0 : kanjiDigits[ch] else { return nil }
            value = value * 10 + d
        }
        return value
    }

    /// 汉字数字里的「〇」:分词器的字典里没有它,单独切成一段、给普通话拼音(líng),日文语境的重分(`rereadingPinyinGuesses`)
    /// 也读不出来。逐位写、带「〇」的数(二〇二四、一〇〇、二〇)各位的片段并成一段,按数值读(nisen'nijuuyon、hyaku、
    /// nijuu),后面跟量词的再由 `joiningCounterReadings` 连读;前面挨着数字(含汉字数字、十百千万)、小数点,或后面挨着数字、
    /// 十百千的(百二〇,混写看不出位值)不并,后面的万、億照常跟着读。不成数的「〇」(单独一个、打头的)跟「零」同读 rei。
    /// 带源假名标注的片段不动。只在日文语境做:非日文歌的混排行照旧读拼音。见 10 章决策 81。
    private static func readingKanjiZeros(
        _ segments: [JapaneseSegment], in text: String, annotated: Set<Int>
    ) -> [JapaneseSegment] {
        guard text.contains("〇") else { return segments }
        let ns = text as NSString
        func piece(_ seg: JapaneseSegment) -> String? {
            annotated.contains(seg.utf16Start) ? nil : ns.substringIfInBounds(location: seg.utf16Start, length: seg.utf16Length)
        }
        func isDigitRun(_ p: String) -> Bool { !p.isEmpty && p.allSatisfy { kanjiDigits[$0] != nil || $0 == "〇" } }
        func isNumeralNeighbor(_ location: Int, before: Bool) -> Bool {
            guard let ch = ns.substringIfInBounds(location: location, length: 1)?.first else { return false }
            if before { return ch.isNumber || ".,．，・".contains(ch) }
            return kanjiDigits[ch] != nil || kanjiUnits[ch] != nil || ch == "〇"
                || (ch.unicodeScalars.count == 1 && asciiDigit(ch.unicodeScalars.first!) != nil)
        }
        func zeroOnly(_ seg: JapaneseSegment) -> JapaneseSegment {
            guard let p = piece(seg), !p.isEmpty, p.allSatisfy({ $0 == "〇" }), looksPinyin(seg.latin) else { return seg }
            let latin = Array(repeating: "rei", count: p.count).joined(separator: " ")
            return JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length, latin: latin, kana: kanaFromLatin(latin))
        }
        var out: [JapaneseSegment] = []
        var i = 0
        while i < segments.count {
            var j = i
            var digits = ""
            while j < segments.count, j == i || segments[j].utf16Start == segments[j - 1].utf16End,
                  let p = piece(segments[j]), isDigitRun(p)
            {
                digits += p
                j += 1
            }
            guard j > i else {
                out.append(segments[i])
                i += 1
                continue
            }
            let start = segments[i].utf16Start, end = segments[j - 1].utf16End
            if digits.contains("〇"), let value = positionalValue(digits),
               !isNumeralNeighbor(start - 1, before: true), !isNumeralNeighbor(end, before: false)
            {
                let latin = numeralLatin(value)
                out.append(JapaneseSegment(utf16Start: start, utf16Length: end - start, latin: latin, kana: kanaFromLatin(latin)))
            } else {
                out.append(contentsOf: segments[i..<j].map(zeroOnly))
            }
            i = j
        }
        return out
    }

    /// 一段日文按分词器切出来的片段:每片带它在原文里的 UTF-16 范围和拉丁读音。
    ///
    /// `japaneseReading` 把这些片段拼成一整行就丢掉了位置信息;要做 Apple Music 那种
    /// "罗马音跟着具体内容走"(每个词下面单独标注)就必须留着范围,才能把读音对回原文的
    /// 哪几个字。**整行一次性分词**而不是逐词分,是因为日文读音吃上下文:同样是「明日」,
    /// 单独喂给分词器和放在句子里给出的读音可能不同。
    public struct JapaneseSegment: Equatable {
        public let utf16Start: Int
        public let utf16Length: Int
        public let latin: String
        /// 含汉字的片段的平假名读音(整个片段的,含送假名),给读音样式选了假名时用;不含汉字、拿不到读音的为 nil。
        /// 已经当了前一个词读音的括号(`glossedLine`)`latin`、`kana` 都是空串:不读,假名那一行里也不留。
        public var kana: String? = nil
        public var utf16End: Int { utf16Start + utf16Length }

        public init(utf16Start: Int, utf16Length: Int, latin: String, kana: String? = nil) {
            self.utf16Start = utf16Start
            self.utf16Length = utf16Length
            self.latin = latin
            self.kana = kana
        }
    }

    /// 用歌词源自带的假名标注拼出这个 token 的读音;这个 token 上没有标注时返回 nil,
    /// 交回给分词器。
    ///
    /// 拼法是"标注段用标注的假名、空档处保留原字":「明日の」里 明日 换成 あした、の 原样
    /// 留着 → あしたの,再整体音译成罗马字。纯假名走 ICU 的 toLatin 是确定的、无歧义的
    /// (汉字才有拼音那个坑,见 romanize 的注释),所以这一步安全。
    /// `unitsHint`:调用方已物化好的整行 UTF-16 数组。japaneseSegments 对一行的每个 token
    /// 都要调进来,原来每个 token 各自 `Array(text.utf16)` 重新物化整行(性能
    /// 审计,只在带假名标注的酷狗日文歌上生效)。不传时自己物化,行为不变。
    static func annotatedReading(
        in text: String, utf16Start: Int, utf16Length: Int, marks: [KanaAnnotation.Mark],
        unitsHint: [UTF16.CodeUnit]? = nil
    ) -> String? {
        guard let kana = annotatedKana(
            in: text, utf16Start: utf16Start, utf16Length: utf16Length, marks: marks, unitsHint: unitsHint),
            let latin = kana.applyingTransform(.toLatin, reverse: false),
            latin != kana
        else { return nil }
        return latin.trimmingCharacters(in: .whitespaces)
    }

    /// 这个 token 按标注拼出来的假名读音(`annotatedReading` 转罗马字之前那一步);没有标注、标注跨出 token、
    /// 有汉字没盖住时返回 nil。
    static func annotatedKana(
        in text: String, utf16Start: Int, utf16Length: Int, marks: [KanaAnnotation.Mark],
        unitsHint: [UTF16.CodeUnit]? = nil
    ) -> String? {
        let end = utf16Start + utf16Length
        let hits = marks.filter { $0.utf16Start < end && $0.utf16End > utf16Start }
            .sorted { $0.utf16Start < $1.utf16Start }
        guard !hits.isEmpty else { return nil }
        let units = unitsHint ?? Array(text.utf16)
        guard end <= units.count else { return nil }
        var kana = ""
        var cursor = utf16Start
        for m in hits {
            // 标注可能超出 token 边界(整词标注跨过分词边界),超出就别用 —— 宁可退回
            // 分词器,也不要把邻词的读音塞进来。
            guard m.utf16Start >= utf16Start, m.utf16End <= end else { return nil }
            if m.utf16Start > cursor {
                kana += String(utf16CodeUnits: Array(units[cursor..<m.utf16Start]),
                               count: m.utf16Start - cursor)
            }
            kana += m.reading
            cursor = m.utf16End
        }
        if cursor < end {
            kana += String(utf16CodeUnits: Array(units[cursor..<end]), count: end - cursor)
        }
        // 标注没盖住这个词里的每个汉字(那几个字没给读音):剩下的汉字交给 .toLatin 会读成普通话拼音,整个词退回分词器。
        guard !kana.contains(where: KanaAnnotation.needsAnnotation), !kana.isEmpty else { return nil }
        return kana
    }

    // MARK: - 假名读音(读音样式选了假名)

    /// 片假名换成平假名,其余字符不动。
    public static func hiragana(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            (0x30A1...0x30F6).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u
        }))
    }

    /// 标在一组字底下的假名:读音去掉跟原文首尾相同的假名(送假名、夹在前面的假名),只留对着汉字的那段
    /// (「呼ん」よん → よ)。原文里没有汉字、剥完是空的返回 nil。
    public static func furigana(_ text: String, reading: String) -> String? {
        guard text.contains(where: KanaAnnotation.needsAnnotation) else { return nil }
        let t = Array(hiragana(text)), r = Array(hiragana(reading))
        var head = 0
        while head < t.count, head < r.count, t[head] == r[head], !KanaAnnotation.needsAnnotation(t[head]) { head += 1 }
        var tail = 0
        while tail < t.count - head, tail < r.count - head, t[t.count - 1 - tail] == r[r.count - 1 - tail],
              !KanaAnnotation.needsAnnotation(t[t.count - 1 - tail]) { tail += 1 }
        let core = String(r[head ..< r.count - tail])
        return core.isEmpty ? nil : core
    }

    /// 整行的假名读音:含汉字的片段换成它的平假名读音,其余原样。拿不到读音的片段(分词器给不出转写的生僻字、
    /// 跟拉丁字母连在一起的「B級」、非日文歌里换成拼音的中文片段)留原文,别的片段照样标。跟原文一样时返回 nil。
    public static func kanaReading(_ text: String, segments: [JapaneseSegment]) -> String? {
        let reading = kanaReplacements(text, segments: segments).reading
        return reading == text ? nil : reading
    }

    /// 原文里的切口(UTF-16 下标)落在 `kanaReading` 那一行的哪一位;切口落在换成假名的片段中间返回 nil。
    /// 长句拆开时整行假名按它跟着各段的字切,不能拿罗马音的对齐器(它靠空格和拉丁字母数估长度)。
    public static func kanaReadingCut(_ text: String, segments: [JapaneseSegment]) -> (Int) -> Int? {
        let spans = kanaReplacements(text, segments: segments).spans
        return { cut in
            var shift = 0
            for span in spans {
                if span.end <= cut {
                    shift += span.kanaLength - (span.end - span.start)
                } else if span.start < cut {
                    return nil
                } else {
                    break
                }
            }
            return cut + shift
        }
    }

    /// 整行假名和被换掉的那几段(原文 UTF-16 区间、换上的假名有几个 UTF-16 单位),其余字符原样照抄。
    private static func kanaReplacements(
        _ text: String, segments: [JapaneseSegment]
    ) -> (reading: String, spans: [(start: Int, end: Int, kanaLength: Int)]) {
        let units = Array(text.utf16)
        var out = ""
        var spans: [(start: Int, end: Int, kanaLength: Int)] = []
        var cursor = 0
        for seg in segments.sorted(by: { $0.utf16Start < $1.utf16Start }) where seg.utf16End <= units.count {
            let piece = String(utf16CodeUnits: Array(units[seg.utf16Start..<seg.utf16End]), count: seg.utf16Length)
            guard let kana = seg.kana, kana.isEmpty || piece.contains(where: KanaAnnotation.needsAnnotation),
                  seg.utf16Start >= cursor else { continue }
            out += String(utf16CodeUnits: Array(units[cursor..<seg.utf16Start]), count: seg.utf16Start - cursor) + kana
            spans.append((seg.utf16Start, seg.utf16End, kana.utf16.count))
            cursor = seg.utf16End
        }
        out += String(utf16CodeUnits: Array(units[cursor...]), count: units.count - cursor)
        return (out, spans)
    }

    /// 分词器给的拉丁转写换回平假名(它本来就是从假名转出来的,换回去是确定的)。转写里的空格(「20人」
    /// 这类拼起来的几个词)换完再去掉:先去掉会把词界两边连读(kin en → きねん)。
    static func kanaFromLatin(_ latin: String) -> String? {
        guard !latin.isEmpty, let kana = latin.applyingTransform(.latinToHiragana, reverse: false),
              !kana.contains(where: { $0.isASCII && $0.isLetter })
        else { return nil }
        return kana.filter { !$0.isWhitespace }
    }

    /// 把若干个片段的读音拼成一段罗马音。跟 `japaneseReading` 用同一套促音归并规则,
    /// 分组渲染时才不会跟整行渲染出现不一致的写法。标点片段不单独占一个词,贴到相邻的词上(`attachingPunctuation`)。
    public static func joinLatin(_ pieces: [String]) -> String {
        attachingPunctuation(mergeSokuon(pieces).joined(separator: " "))
    }

    /// 罗马音里单独成词的标点贴到相邻的词上:左括号、左引号贴后一个词,其余贴前一个词(「｢ suki da yo ｣」→「「suki da yo」」,
    /// 「hontou ni ? ano」→「hontou ni? ano」)。一段里收尾的标点后面连着左括号、左引号(「!(」「」「」)时拆开,
    /// 前半贴前一个词、后半贴后一个词。分词器把「。「」、・」转写成半角片假名区的「｡｢｣､･」,换成「.「」,·」。
    /// 破折号这类连接号照旧两边留空格;词与词之间原有的空白不动。见 10 章决策 76。
    public static func attachingPunctuation(_ reading: String) -> String {
        guard reading.unicodeScalars.contains(where: { isAttachablePunctuation($0) || halfwidthPunctuation[$0] != nil })
        else { return reading }
        let mapped = String(String.UnicodeScalarView(reading.unicodeScalars.flatMap { scalar -> [Unicode.Scalar] in
            guard let replacement = halfwidthPunctuation[scalar] else { return [scalar] }
            return Array(replacement.unicodeScalars)
        }))
        var pieces: [(gap: String, text: String)] = []
        var gap = ""
        var text = ""
        for ch in mapped {
            if ch.isWhitespace {
                if !text.isEmpty {
                    pieces.append((gap, text))
                    gap = ""
                    text = ""
                }
                gap.append(ch)
            } else {
                text.append(ch)
            }
        }
        if !text.isEmpty {
            pieces.append((gap, text))
            gap = ""
        }
        var out: [(gap: String, text: String)] = []
        var pending: (gap: String, text: String)?
        for piece in pieces {
            guard piece.text.unicodeScalars.allSatisfy(isAttachablePunctuation) else {
                if let held = pending {
                    out.append((held.gap, held.text + piece.text))
                    pending = nil
                } else {
                    out.append(piece)
                }
                continue
            }
            if let held = pending {
                pending = (held.gap, held.text + piece.text)
            } else if !out.isEmpty, !isOpeningPunctuation(piece.text) {
                let (closing, opening) = splittingTrailingOpening(piece.text)
                out[out.count - 1].text += closing
                if !opening.isEmpty { pending = (piece.gap, opening) }
            } else {
                pending = piece
            }
        }
        if let held = pending {
            if out.isEmpty { out.append(held) } else { out[out.count - 1].text += held.text }
        }
        return out.map { $0.gap + $0.text }.joined() + gap
    }

    /// 这一段是不是只有标点(含连接号、波浪号)。逐词读音里只有标点的片段不标读音。
    public static func isPunctuationOnly(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            isAttachablePunctuation($0) || halfwidthPunctuation[$0] != nil
                || $0.properties.generalCategory == .dashPunctuation || $0.properties.generalCategory == .otherPunctuation
        }
    }

    /// 贴到相邻词上的标点:括号、引号、句读、问叹号、省略号、波浪号。「&」「/」「·」「—」这类分隔用的照旧两边留空格。
    private static func isAttachablePunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation:
            return true
        default:
            return attachablePunctuation.contains(scalar)
        }
    }

    private static let attachablePunctuation = Set(".,!?:;…‥、。，．！？：；~～〜〰".unicodeScalars)

    /// 一段标点末尾连着的左括号、左引号拆出来:(前半, 末尾的左括号串)。末尾不是左括号时后半为空。
    private static func splittingTrailingOpening(_ text: String) -> (String, String) {
        var scalars = Array(text.unicodeScalars)
        var opening: [Unicode.Scalar] = []
        while let last = scalars.last, isOpeningPunctuation(String(last)) {
            opening.insert(scalars.removeLast(), at: 0)
        }
        return (String(String.UnicodeScalarView(scalars)), String(String.UnicodeScalarView(opening)))
    }

    private static func isOpeningPunctuation(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            $0.properties.generalCategory == .openPunctuation || $0.properties.generalCategory == .initialPunctuation
        }
    }

    private static let halfwidthPunctuation: [Unicode.Scalar: String] = [
        "\u{FF61}": ".", "\u{FF62}": "「", "\u{FF63}": "」", "\u{FF64}": ",", "\u{FF65}": "·",
    ]

    /// **整行罗马音的判定阶梯** —— 播放引擎的客户端兜底和 `lyrics-romanize` helper
    /// (引擎预生成那条路)**共用这一份**。
    ///
    /// 从 `LyricsSyncEngine.romanizationText` 里提出来。提的理由不是"整理代码":
    /// 预生成写进 `lyrics_roma` 之后,那份产物必须跟播放时现算的结果**逐字一致** ——
    /// 否则同一首歌"这次装了缓存"和"上次现算"读音不一样,而且这种不一致**不会报错**,
    /// 只会表现成用户偶尔觉得"某句罗马音怎么变了"。照抄一份阶梯就是给这件事开第二个漂移点。
    ///
    /// 两个条件是**或**的关系,不是"整首歌像日文"再判行:
    ///   · 行内有假名 → 这一行确证是日文,不管整首歌是什么(中文歌里引用的日文行);
    ///   · 纯汉字行 → 中日读音歧义,只有这种行才看整首歌的标记。
    /// 写成 `songLooksJapanese && (looksJapanese || containsHan)` 的话,中文歌一旦被整首
    /// 判成日文,它的**纯中文行**就靠 containsHan 一路走进日语形态分析。
    ///
    /// 不含假名、谚文、汉字的行交给 `WorldRomanization`(泰文、西里尔字母、希腊字母、印度系文字各按各的标准);
    /// 不交给 Any-Latin:它对这些文字是逐字母转写(คน → khn),不是读音(10 章决策 48)。阿拉伯字母、希伯来字母
    /// 这些不转,只显示歌词源自带的读音。含假名、谚文、汉字的行里夹着上面几种文字时,那几段先按各自的标准转,
    /// 剩下的再走原来的路。见 10 章决策 49。
    ///
    /// - Parameter segments: 用 `@autoclosure` 收 —— 只有走进日语分支时才需要分词
    ///   (CFStringTokenizer 不便宜),而调用方常常持有按行缓存的分词结果。求值必须是惰性的,
    ///   否则纯英文歌的每一行都要白分一次词。
    /// - Parameter songScript: 整首歌的文字种类,西里尔字母按它认出的语言转(App 和 helper 都按 `songScript(of:)` 算)。
    /// - Parameter japaneseLine: `line` 是一整行里的一段,调用方已判定那一行按日文读(源读音里没转的残留片段):
    ///   含汉字、假名的这一段不再自己判中日,一律按日文分词读;读不出返回 nil,不退到 ICU 音译。
    /// - Parameter mandarin: 汉字的普通话读音按词读还是逐字转写。显示和预生成都用默认的按词读;逐字转写只给「存着的读音
    ///   是不是早先生成的」用(`LyricsRomanization`)。
    public static func lineReading(
        _ line: String,
        songLooksJapanese: Bool,
        songScript: LyricScript = .other,
        segments: @autoclosure () -> [JapaneseSegment],
        japaneseLine: Bool = false,
        mandarin: MandarinReading.Style = .byWord
    ) -> String? {
        guard looksJapanese(line) || containsHangul(line) || containsHan(line) else {
            // 拉丁字母夹形近字母的行不标(同 needsRomanization),预生成(LyricsRomanization.romanizeLRC)也走这里。
            guard !isLatinWithLookalikes(line) else { return nil }
            let reading = WorldRomanization.romanize(line, song: songScript)
            return reading == line ? nil : reading
        }
        let japanese = (japaneseLine && !containsHangul(line)) || readsAsJapanese(line, songLooksJapanese: songLooksJapanese)
        if japanese, let reading = readingFromSegments(segments(), original: line) {
            return reading
        }
        if japanese, japaneseLine { return nil }
        return romanize(line, japanese: false, songScript: songScript, mandarin: mandarin)
    }

    /// 这一行走日文读音:有假名,或者整首像日文、有汉字、没有谚文(带谚文的行是韩文,夹的汉字是汉字词,
    /// 谚文走 KoreanRomanization)、不是中文写的(`looksChineseWritten`)。
    public static func readsAsJapanese(_ line: String, songLooksJapanese: Bool) -> Bool {
        looksJapanese(line)
            || (songLooksJapanese && containsHan(line) && !containsHangul(line) && !looksChineseWritten(line))
    }

    /// 这一行的汉字是不是都在日文字集(JIS X 0208)里。
    public static func kanjiAllJapanese(_ line: String) -> Bool {
        line.allSatisfy { ch in
            ch.unicodeScalars.count != 1 || !ch.unicodeScalars.first!.properties.isIdeographic
                || JapaneseKanjiRepair.isJapaneseKanjiCached(ch)
        }
    }

    /// 这一行是不是一整句日文:汉字全在日文字集(JIS X 0208)里,假名不比汉字少,汉字后面紧跟平假名(送假名、助词:
    /// 手に、触れた)至少两处。非日文歌里的这种行不做混排兜底(`applyCodeSwitchFallback`),行首、空格旁的汉字照日文读;
    /// 中日混排的行照旧兜底:「三更半夜 さびし的我」汉字多,「只听见おじさん」有日文里没有的字,「我的あなた」是中文词
    /// 拼在日文名词前面、汉字后面紧跟平假名只有一处。见 10 章决策 57。
    public static func looksJapaneseSentence(_ line: String) -> Bool {
        var kana = 0
        var han = 0
        var inflected = 0
        var previousIsHan = false
        for ch in line {
            guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else {
                previousIsHan = false
                continue
            }
            if (0x3040...0x30FF).contains(s.value) {
                kana += 1
                if previousIsHan, s.value <= 0x309F { inflected += 1 }
                previousIsHan = false
            } else if s.properties.isIdeographic {
                guard JapaneseKanjiRepair.isJapaneseKanjiCached(ch) else { return false }
                han += 1
                previousIsHan = true
            } else {
                previousIsHan = false
            }
        }
        return inflected >= 2 && kana >= han
    }

    /// 没有假名的这一行是不是中文写的:日文字集(JIS X 0208,跟 `JapaneseKanjiRepair` 同一个判据)里没有的汉字
    /// 至少 2 个,或者占这一行汉字的四分之一以上。日文歌里源加的中文译名、翻译行、现场对白靠它跟日文的纯汉字行
    /// (「未開拓領域」)分开;只有一个字敲成简体的日文行(「美丽星辰」)不算。全是 JIS 字的中文句认不出。
    /// 见 10 章决策 56。
    public static func looksChineseWritten(_ line: String) -> Bool {
        guard !looksJapanese(line) else { return false }
        var han = 0
        var foreign = 0
        for ch in line where ch.unicodeScalars.count == 1 && ch.unicodeScalars.first!.properties.isIdeographic {
            han += 1
            if !JapaneseKanjiRepair.isJapaneseKanjiCached(ch) { foreign += 1 }
        }
        return foreign >= 2 || (foreign > 0 && foreign * 4 >= han)
    }

    /// 从一份已分好词的片段直接派生整行读音 —— 语义等价于 `japaneseReading(text)`
    /// (两条管线的片段级优先级一致:particleLatin > 假名标注 > 分词器转写 > 原文,
    /// 尾部同走 mergeSokuon+join),给 LyricsSyncEngine 复用 segmentsCache 用:同一行
    /// 的整行读音和逐词分组共用**同一次** CFStringTokenizer,不再各分一遍(
    /// 性能审计)。返回 nil 的口径也对齐 romanize:片段为空(=分不出词)或读音跟原文
    /// 一模一样(没有信息增量)都算"没有读音",调用方照 romanize 的原语义退 ICU 音译。
    public static func readingFromSegments(
        _ segs: [JapaneseSegment], original text: String
    ) -> String? {
        guard !segs.isEmpty else { return nil }
        let joined = joinLatin(droppingSokuon(mergingVerbatimRuns(segs, in: text), in: text).map(\.latin).filter { !$0.isEmpty })
        // 刻意允许返回空串(整行只有促音「っ」这类病态行,归并后读音为空):旧路径
        // romanize(japanese:true) 对它返回 "" 而不落 ICU —— 落 ICU 会产出字面垃圾
        // "~tsu" 被展示出来。只有"读音跟原文一模一样"才算没有信息增量、交还 ICU 路径。
        guard joined != text else { return nil }
        return joined
    }

    /// 拉丁字母单词前面收尾的促音不双写它的首字母(「あっ baby」→「a baby」,不是「abbaby」),跟行尾的促音一样不出声。
    private static func droppingSokuon(_ segs: [JapaneseSegment], in text: String) -> [JapaneseSegment] {
        guard segs.contains(where: { $0.latin.hasSuffix("~tsu") }) else { return segs }
        let ns = text as NSString
        return segs.indices.map { i in
            let seg = segs[i]
            guard seg.latin.hasSuffix("~tsu"), i + 1 < segs.count,
                  let next = ns.substringIfInBounds(location: segs[i + 1].utf16Start, length: segs[i + 1].utf16Length),
                  next == segs[i + 1].latin
            else { return seg }
            return JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length,
                                   latin: String(seg.latin.dropLast(4)), kana: seg.kana)
        }
    }

    /// 原文里本来连写、读音又是原样穿透的相邻片段,拼接成整行时不该被拆出空格。
    ///
    /// 分词器把"苦等着"切成三个片段,读音换回原文(`HanRunReading.original`)之后
    /// `joinLatin` 会写成"苦 等 着"——那几个空格是**分词的痕迹**,不是原文的排版。
    /// 判据:两个片段在原文里紧邻(前一个的 `utf16End` 就是后一个的 `utf16Start`),
    /// 且各自的读音都跟自己那段原文一模一样。
    ///
    /// 只作用在**整行拼接**这一步,不动 `segments` 本身 —— 逐词分组(`buildWordGroups`)
    /// 按片段边界跟逐字词对齐,把片段并粗了会连带改变分组粒度和换行。
    /// 对读音不是原样穿透的片段(拼音、日语读音)判据天然不成立,所以 `.latin` 那条路
    /// 只有连续标点这类本来就该连写的片段会被合并。
    private static func mergingVerbatimRuns(
        _ segs: [JapaneseSegment], in text: String
    ) -> [JapaneseSegment] {
        guard segs.count > 1 else { return segs }
        let units = Array(text.utf16)
        func isVerbatim(_ seg: JapaneseSegment) -> Bool {
            guard seg.utf16Start >= 0, seg.utf16End <= units.count else { return false }
            let piece = String(
                utf16CodeUnits: Array(units[seg.utf16Start..<seg.utf16End]), count: seg.utf16Length)
            return seg.latin == piece
        }
        var out: [JapaneseSegment] = []
        for seg in segs {
            if let last = out.last, last.utf16End == seg.utf16Start,
                isVerbatim(last), isVerbatim(seg)
            {
                out[out.count - 1] = JapaneseSegment(
                    utf16Start: last.utf16Start,
                    utf16Length: last.utf16Length + seg.utf16Length,
                    latin: last.latin + seg.latin)
                continue
            }
            out.append(seg)
        }
        return out
    }

    /// 韩语一行的"片段"——跟 japaneseSegments 形状一致(UTF16 范围 + 读音),一个谚文音节一段,读音标在各自的音节下面,
    /// 归并成逐字词的组复用 mergeSegmentsIntoWordGroups 那套(一个逐字词横跨几个音节时,组里各音节的读音空格连起来)。
    ///
    /// 整行罗马音先按 `readingSpans` 跟原文逐段对上,对不上返回 nil(视图退回整行罗马音)。罗马音按音节加空格
    /// (「틀을 깨」→「teu reul  kkae」)时直接一个音节一段;按词连写(「사랑해요」→「saranghaeyo」)时按
    /// `KoreanRomanization.syllableReadings` 切成音节,切出来连起来跟那个词的读音字母一样才用(大小写原样取罗马音里的),
    /// 不一样(别的拼法,「salanghae」)或词里夹着汉字、英文时,这个词照旧整个一段。见 10 章决策 58。
    public static func koreanSegments(_ text: String, romanization: String) -> [JapaneseSegment]? {
        guard let spans = readingSpans(text, romanization: romanization) else { return nil }
        let roman = romanization as NSString
        let line = text as NSString
        var segs: [JapaneseSegment] = []
        for span in spans {
            guard let latin = roman.substringIfInBounds(location: span.romanStart, length: span.romanEnd - span.romanStart),
                  let piece = line.substringIfInBounds(location: span.textStart, length: span.textEnd - span.textStart)
            else { return nil }
            if let syllables = koreanSyllableSegments(piece, start: span.textStart, reading: latin) {
                segs.append(contentsOf: syllables)
            } else {
                segs.append(JapaneseSegment(utf16Start: span.textStart, utf16Length: span.textEnd - span.textStart,
                                            latin: latin))
            }
        }
        return segs.isEmpty ? nil : segs
    }

    /// 一个韩文词跟它连写的读音按音节切开(`koreanSegments` 那条按词连写的路)。词里的谚文音节得连成一段,前后只许有
    /// 标点;标点并进挨着的那个音节。只有一个音节、或对不上时返回 nil。
    static func koreanSyllableSegments(_ word: String, start: Int, reading: String) -> [JapaneseSegment]? {
        let runs = syllableRuns(word, offset: start)
        let hangul = runs.indices.filter { runs[$0].syllable }
        guard hangul.count >= 2, let first = hangul.first, let last = hangul.last,
              hangul == Array(first...last),
              hangul.allSatisfy({ runs[$0].text.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) } }),
              !runs.contains(where: { !$0.syllable && $0.text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }),
              let pieces = KoreanRomanization.syllableReadings(hangul.map { runs[$0].text }.joined())
        else { return nil }
        let letters = Array(reading).filter { $0.isLetter || $0.isNumber }
        guard String(letters).lowercased() == pieces.joined().lowercased() else { return nil }
        var out: [JapaneseSegment] = []
        var offset = 0
        for (n, index) in hangul.enumerated() {
            let length = pieces[n].count
            let segStart = n == 0 ? start : runs[index].start
            let segEnd = n == hangul.count - 1 ? start + word.utf16.count : runs[index].end
            out.append(JapaneseSegment(utf16Start: segStart, utf16Length: segEnd - segStart,
                                       latin: String(letters[offset..<offset + length])))
            offset += length
        }
        return out
    }

    /// 原文的一段(UTF-16 范围)跟整行罗马音里的一截(UTF-16 范围,首尾不含空白)。
    public struct ReadingSpan: Equatable, Sendable {
        public let textStart: Int
        public let textEnd: Int
        public let romanStart: Int
        public let romanEnd: Int
    }

    /// 韩文 / 中文一行跟它的整行罗马音逐段对上,按原文顺序。原文按空格分出的词数跟罗马音的词数相同、而且英文词
    /// 跟罗马音里那个词一样时一个词对一个;不然按音节对(罗马音按音节加空格,「틀을」→「teu reul」;拼音、粤拼一个汉字一个):一个谚文
    /// 音节、一个汉字各占罗马音的一个词、而且那个词得像一个音节(`looksLikeOneSyllable`),其余的字连成的一串占
    /// 一个、而且要跟原文相同(英文照抄),只有标点的那一串罗马音里可有可无。对不上返回 nil。
    public static func readingSpans(_ text: String, romanization: String) -> [ReadingSpan]? {
        let words = whitespaceSeparated(text)
        let tokens = whitespaceSeparated(romanization)
        guard !words.isEmpty, !tokens.isEmpty else { return nil }
        if words.count == tokens.count, zip(words, tokens).allSatisfy({ sameLatin($0.text, $1.text) }) {
            return zip(words, tokens).map {
                ReadingSpan(textStart: $0.start, textEnd: $0.end, romanStart: $1.start, romanEnd: $1.end)
            }
        }
        var spans: [ReadingSpan] = []
        var k = 0
        for word in words {
            for run in syllableRuns(word.text, offset: word.start) {
                if run.syllable {
                    let hangul = run.text.unicodeScalars.first.map { (0xAC00...0xD7AF).contains($0.value) } ?? false
                    guard k < tokens.count, looksLikeOneSyllable(tokens[k].text, needsVowel: hangul) else { return nil }
                } else if k >= tokens.count || !sameLatin(run.text, tokens[k].text) {
                    if run.text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) { return nil }
                    continue
                }
                spans.append(ReadingSpan(textStart: run.start, textEnd: run.end,
                                         romanStart: tokens[k].start, romanEnd: tokens[k].end))
                k += 1
            }
        }
        guard k == tokens.count else { return nil }
        return spans
    }

    /// 罗马音的一个词像不像一个音节:去掉声调符号后,元音字母(a e i o u w y)只连成一段。谚文音节一定有这一段;
    /// 汉字的读音可以没有(粤拼的「m」「ng」)。一个音节配上一整个词的读音(「나」配「naneun」)时靠这条对不上。
    public static func looksLikeOneSyllable(_ token: String, needsVowel: Bool) -> Bool {
        var runs = 0
        var inVowel = false
        for ch in token.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) where ch.isLetter {
            let vowel = "aeiouwy".contains(ch)
            if vowel && !inVowel { runs += 1 }
            inVowel = vowel
        }
        return runs == 1 || (!needsVowel && runs == 0)
    }

    /// 原文里不带谚文、汉字的一段跟罗马音的一个词是不是同一个(英文照抄):只比字母和数字,不分大小写。带谚文、
    /// 汉字的一段不比。
    static func sameLatin(_ text: String, _ token: String) -> Bool {
        if text.unicodeScalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) || $0.properties.isIdeographic }) {
            return true
        }
        func key(_ s: String) -> String {
            String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        }
        return key(text) == key(token)
    }

    /// 按空白分开的几段,各带 UTF-16 范围。
    static func whitespaceSeparated(_ text: String) -> [(start: Int, end: Int, text: String)] {
        var out: [(start: Int, end: Int, text: String)] = []
        var offset = 0
        var start: Int?
        var buf = ""
        for ch in text {
            if ch.isWhitespace {
                if let s = start { out.append((s, offset, buf)) }
                start = nil
                buf = ""
            } else {
                if start == nil { start = offset }
                buf.append(ch)
            }
            offset += ch.utf16.count
        }
        if let s = start { out.append((s, offset, buf)) }
        return out
    }

    /// 一个词按音节切:谚文音节、汉字一个一段(`syllable`),其余挨着的字连成一段。
    static func syllableRuns(_ word: String, offset: Int) -> [(start: Int, end: Int, text: String, syllable: Bool)] {
        var out: [(start: Int, end: Int, text: String, syllable: Bool)] = []
        var position = offset
        for ch in word {
            let length = ch.utf16.count
            let syllable = ch.unicodeScalars.first.map { scalar in
                (0xAC00...0xD7AF).contains(scalar.value) || scalar.properties.isIdeographic
            } ?? false
            if !syllable, let last = out.last, !last.syllable {
                out[out.count - 1] = (last.start, position + length, last.text + String(ch), false)
            } else {
                out.append((position, position + length, String(ch), syllable))
            }
            position += length
        }
        return out
    }

    /// 整行罗马音按原文的切口切开:`cuts` 是原文里的切口(UTF-16 下标,升序),返回罗马音里对应的切口(落在
    /// 罗马音词与词之间);对不上返回 nil。只切一次时用;同一句要按好几种切法试时用 `RomanizationAligner`。
    public static func romanizationCuts(text: String, romanization: String, script: LyricScript, at cuts: [Int]) -> [Int]? {
        guard !cuts.isEmpty else { return [] }
        return RomanizationAligner(text: text, romanization: romanization, script: script)?.cuts(at: cuts)
    }

    /// 一段罗马字读音的拍数(估):元音个数(带长音符号的算两拍)+ 拨音 n + 促音(双写的辅音)。标点没有拍数。
    public static func moraCount(_ latin: String) -> Int {
        let s = Array(latin.lowercased())
        var n = 0
        for (i, c) in s.enumerated() {
            if "aiueo".contains(c) {
                n += 1
            } else if "āīūēō".contains(c) {
                n += 2
            } else if c == "n", i + 1 >= s.count || !"aiueoy".contains(s[i + 1]) {
                n += 1
            } else if c.isLetter, i + 1 < s.count, s[i + 1] == c, !"aiueon".contains(c) {
                n += 1
            }
        }
        return n
    }

    /// 罗马音里每个切口前面的读音,允许跟分词器的读音长度差这么多(按比例,至少 2 个字母):两边的写法不完全
    /// 一样(「wo / o」「ou / ō」),整句越长差得越多。
    static let japaneseRomanizationCutTolerance = 0.12

    /// 一句原文跟它的整行罗马音的对齐:分词、读音这些只算一次,之后按切口查(拆一句时要试好几种切法)。
    /// 韩文、中文按 `readingSpans` 逐段对,切口落在一段中间就对不上。韩文逐段对不上时(按音节、按词两种空格夹着写,
    /// 或者多带了一截和声),原文里的英文词在罗马音里按顺序找同一个词当锚点,切口挨着英文词就切在它那里,其余按读音长度
    /// (`KoreanRomanization`)找最近的词界;英文词找不全、两边读音长度比超出 0.5~2 就对不上。日文用分词器的读音估每个
    /// 切口前面的读音有多长,在罗马音里找长度最接近的词界,差得太多就对不上。
    public struct RomanizationAligner {
        private let map: ([Int]) -> [Int]?

        public init?(text: String, romanization: String, script: LyricScript) {
            switch script {
            case .japanese:
                guard let m = Self.japanese(text: text, romanization: romanization) else { return nil }
                map = m
            case .korean, .chinese, .cantonese:
                if let spans = Romanizer.readingSpans(text, romanization: romanization) {
                    map = { cuts in
                        var out: [Int] = []
                        for cut in cuts {
                            guard !spans.contains(where: { $0.textStart < cut && cut < $0.textEnd }),
                                  let next = spans.first(where: { $0.textStart >= cut }) else { return nil }
                            out.append(next.romanStart)
                        }
                        return out
                    }
                } else if script == .korean, let m = Self.korean(text: text, romanization: romanization) {
                    map = m
                } else {
                    return nil
                }
            default:
                return nil
            }
        }

        /// 原文里的切口对应罗马音里的哪几处;对不上返回 nil。
        public func cuts(at cuts: [Int]) -> [Int]? { cuts.isEmpty ? [] : map(cuts) }

        private static func letters(_ s: String) -> Int {
            s.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }.count
        }

        private static func korean(text: String, romanization: String) -> (([Int]) -> [Int]?)? {
            let words = Romanizer.whitespaceSeparated(text)
            let tokens = Romanizer.whitespaceSeparated(romanization)
            guard words.count >= 2, tokens.count >= 2 else { return nil }
            var anchors: [Int: Int] = [:]
            var next = 0
            for (w, word) in words.enumerated() where !Romanizer.containsHangul(word.text) && letters(word.text) > 0 {
                guard let found = (next..<tokens.count).first(where: { Romanizer.sameLatin(word.text, tokens[$0].text) }) else {
                    return nil
                }
                anchors[w] = found
                next = found + 1
            }
            let ours = words.map {
                Romanizer.containsHangul($0.text) ? letters(KoreanRomanization.romanize($0.text)) : letters($0.text)
            }
            var prefix = [0]
            for token in tokens { prefix.append(prefix.last! + letters(token.text)) }
            let total = ours.reduce(0, +)
            guard total > 0, prefix.last! > 0 else { return nil }
            let ratio = Double(prefix.last!) / Double(total)
            guard ratio > 0.5, ratio < 2 else { return nil }
            return { cuts in
                var out: [Int] = []
                var lastToken = 0
                for cut in cuts {
                    guard !words.contains(where: { $0.start < cut && cut < $0.end }),
                          let w = words.firstIndex(where: { $0.start >= cut }), w > 0 else { return nil }
                    var boundary: Int?
                    if let a = anchors[w] {
                        boundary = a
                    } else if let a = anchors[w - 1] {
                        boundary = a + 1
                    } else if lastToken + 1 < tokens.count {
                        let target = Double(ours[0..<w].reduce(0, +)) * ratio
                        let best = ((lastToken + 1)..<tokens.count).min {
                            abs(Double(prefix[$0]) - target) < abs(Double(prefix[$1]) - target)
                        }
                        if let b = best,
                           abs(Double(prefix[b]) - target) <= max(2, target * Romanizer.japaneseRomanizationCutTolerance) {
                            boundary = b
                        }
                    }
                    guard let b = boundary, b > lastToken, b < tokens.count else { return nil }
                    out.append(tokens[b].start)
                    lastToken = b
                }
                return out
            }
        }

        private static func japanese(text: String, romanization: String) -> (([Int]) -> [Int]?)? {
            let segs = Romanizer.japaneseSegments(text)
            let tokens = Romanizer.whitespaceSeparated(romanization)
            guard !segs.isEmpty, tokens.count >= 2 else { return nil }
            let ours = segs.map { letters($0.latin) }
            let total = ours.reduce(0, +)
            var prefix = [0]
            for t in tokens { prefix.append(prefix.last! + letters(t.text)) }
            guard total > 0, prefix.last! > 0 else { return nil }
            let scale = Double(prefix.last!) / Double(total)
            return { cuts in
                var out: [Int] = []
                var lastToken = 0
                for cut in cuts {
                    guard !segs.contains(where: { $0.utf16Start < cut && cut < $0.utf16End }) else { return nil }
                    let before = zip(segs, ours).filter { $0.0.utf16End <= cut }.reduce(0) { $0 + $1.1 }
                    let target = Double(before) * scale
                    guard lastToken + 1 < tokens.count,
                          let t = ((lastToken + 1)..<tokens.count).min(by: {
                              abs(Double(prefix[$0]) - target) < abs(Double(prefix[$1]) - target)
                          }),
                          abs(Double(prefix[t]) - target) <= max(2, target * Romanizer.japaneseRomanizationCutTolerance)
                    else { return nil }
                    out.append(tokens[t].start)
                    lastToken = t
                }
                return out
            }
        }
    }

    /// - Parameter songLooksJapanese: 整首歌是不是日文歌(`Romanizer.looksJapaneseSong`)。
    ///   默认 `true`(= 不做下面这道行内覆盖,维持这个函数原有的"整段都当日文处理"的行为)——
    ///   `Romanizer.romanize(japanese:true)` 这类没有"整首歌"概念的直接调用(主要是 selftest)
    ///   靠这个默认值保持不变。只有真正按"整首歌 vs 一行"两级判定的调用方
    ///   (`LyricsSyncEngine`/`LyricsRomanization`)会传入真实算出来的值。
    public static func japaneseSegments(
        _ text: String, marks: [KanaAnnotation.Mark] = [], songLooksJapanese: Bool = true,
        hanRuns: HanRunReading = .latin
    ) -> [JapaneseSegment] {
        if let line = glossedLine(text, marks: marks) {
            return line.restoring(readSegments(line.text, marks: line.marks, songLooksJapanese: songLooksJapanese,
                                               hanRuns: hanRuns, glossed: line.glossed))
        }
        return readSegments(text, marks: marks, songLooksJapanese: songLooksJapanese, hanRuns: hanRuns, glossed: [])
    }

    /// `glossed`:读音由歌词括号给的那几段,非日文歌里也不换成拼音。
    private static func readSegments(
        _ text: String, marks: [KanaAnnotation.Mark], songLooksJapanese: Bool, hanRuns: HanRunReading, glossed: [Range<Int>]
    ) -> [JapaneseSegment] {
        // 整行 UTF-16 只物化一次,供 annotatedReading 的每个 token 共用(没有标注时它
        // 用不到,不白建)。
        let units: [UTF16.CodeUnit]? = marks.isEmpty ? nil : Array(text.utf16)
        var annotatedStarts = Set<Int>()
        var out: [JapaneseSegment] = []
        for token in japaneseTokens(text, joining: glossed, marks: marks) {
            let r = token.range
            let piece = token.piece
            var latin = token.latin
            if let numeral = numeralReading(piece) { latin = numeral }
            // 歌词源自带的假名标注优先于分词器 —— 多音词该念哪个,标注说了算。
            let annotatedKanaText = marks.isEmpty ? nil : annotatedKana(
                in: text, utf16Start: r.location, utf16Length: r.length, marks: marks,
                unitsHint: units)
            if let kana = annotatedKanaText, let annotated = kana.applyingTransform(.toLatin, reverse: false),
               annotated != kana
            {
                latin = annotated.trimmingCharacters(in: .whitespaces)
                annotatedStarts.insert(r.location)
            }
            let kana = piece.contains(where: KanaAnnotation.needsAnnotation)
                ? (annotatedKanaText.map(hiragana) ?? kanaFromLatin(latin)) : nil
            if let fixed = particleLatin(for: piece) { latin = fixed }
            if readsSymbolAsWord(piece, latin) { latin = piece }
            // 日文行里夹的西里尔、泰文这些片段,分词器给的是逐字母转写,换成各自标准的写法
            // (跟中文行里夹的同一套,见 10 章决策 49)。
            if let family = WorldRomanization.dominantFamily(piece), family != .arabic {
                latin = WorldRomanization.romanize(piece, song: .other)
            }
            if latin.isEmpty {
                // 拿不到读音的(标点/拉丁词本身)原样留着 —— 但纯空白不值得占一个片段。
                guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                latin = piece
            }
            // ICU 对促音「っ」会吐出字面的 "~tsu",单片段里也要按双写辅音归并
            // (mergeSokuon 是按片段序列做的,这里先各自留着,拼接时再交给它)。
            out.append(JapaneseSegment(
                utf16Start: r.location, utf16Length: r.length, latin: latin, kana: kana))
        }
        let japaneseContext = songLooksJapanese || looksJapaneseSentence(text)
        if japaneseContext {
            out = readingKanjiZeros(out, in: text, annotated: annotatedStarts)
            out = rereadingPinyinGuesses(out, in: text)
        }
        out = readingUnreadKanji(out, in: text)
        out = mergingNumeralCounters(out, in: text)
        out = joiningCounterReadings(out, in: text, annotated: annotatedStarts)
        guard !japaneseContext else { return out }
        return applyCodeSwitchFallback(to: out, in: text, reading: hanRuns, keeping: glossed)
    }

    /// 分词器按整句猜语言,日文 locale 也拦不住:空白隔开的几段纯汉字常被整句猜成中文、给出拼音
    /// (「大丈夫 大丈夫」「九匹 十匹」)。读成拼音的片段所在那一段(空白隔开)单独再分词,还是拼音就这个片段单独分;
    /// 都读不出日文读音就留原样。见 10 章决策 80。
    private static func rereadingPinyinGuesses(_ segs: [JapaneseSegment], in text: String) -> [JapaneseSegment] {
        let ns = text as NSString
        func guessedChinese(_ seg: JapaneseSegment) -> Bool {
            guard looksPinyin(seg.latin),
                let piece = ns.substringIfInBounds(location: seg.utf16Start, length: seg.utf16Length)
            else { return false }
            return containsHan(piece)
        }
        guard segs.contains(where: guessedChinese) else { return segs }
        func reread(_ location: Int, _ length: Int) -> [JapaneseSegment]? {
            guard length < ns.length, let sub = ns.substringIfInBounds(location: location, length: length) else { return nil }
            let read = japaneseSegments(sub)
            guard !read.contains(where: { looksPinyin($0.latin) }) else { return nil }
            return read.map {
                JapaneseSegment(utf16Start: $0.utf16Start + location, utf16Length: $0.utf16Length, latin: $0.latin, kana: $0.kana)
            }
        }
        var out: [JapaneseSegment] = []
        var i = 0
        while i < segs.count {
            let seg = segs[i]
            guard guessedChinese(seg) else {
                out.append(seg)
                i += 1
                continue
            }
            var start = seg.utf16Start
            while start > 0, !isWhitespaceUnit(ns.character(at: start - 1)) { start -= 1 }
            var end = seg.utf16Start + seg.utf16Length
            while end < ns.length, !isWhitespaceUnit(ns.character(at: end)) { end += 1 }
            var j = i
            while j < segs.count, segs[j].utf16Start < end { j += 1 }
            var k = i
            while k > 0, segs[k - 1].utf16Start >= start { k -= 1 }
            out.removeLast(i - k)
            let runSegs = segs[k..<j]
            if let run = reread(start, end - start) {
                out.append(contentsOf: run)
            } else {
                for s in runSegs {
                    if guessedChinese(s), let alone = reread(s.utf16Start, s.utf16Length) {
                        out.append(contentsOf: alone)
                    } else {
                        out.append(s)
                    }
                }
            }
            i = j
        }
        return out
    }

    static func isWhitespaceUnit(_ unit: UTF16.CodeUnit) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace
    }

    /// 带普通话声调符号(赫本式罗马字只有长音符号,不会出现这些)。
    public static func looksPinyin(_ latin: String) -> Bool {
        latin.precomposedStringWithCanonicalMapping.unicodeScalars.contains { pinyinToneMarks.contains($0) }
    }

    private static let pinyinToneMarks = Set("àáǎèéěìíǐòóǒùúǔǖǘǚǜü".unicodeScalars)

    /// 分词器没读出来、原样吐回的汉字(日文歌里混的简体字、异体字:梦、尘、铃木)按繁体再分词读一次,
    /// 读出来了才换。繁体是 ICU 的简繁转换,跟 `JapaneseKanjiRepair` 同一个来源。见 10 章决策 54。
    private static func readingUnreadKanji(_ segs: [JapaneseSegment], in text: String) -> [JapaneseSegment] {
        guard segs.contains(where: { containsHan($0.latin) }) else { return segs }
        let ns = text as NSString
        return segs.map { seg in
            guard containsHan(seg.latin),
                  let piece = ns.substringIfInBounds(location: seg.utf16Start, length: seg.utf16Length) else { return seg }
            guard let variant = piece.applyingTransform(StringTransform("Hans-Hant"), reverse: false),
                variant != piece
            else { return seg }
            let read = joinLatin(japaneseSegments(variant).map(\.latin))
            guard !read.isEmpty, !containsHan(read) else { return seg }
            let kana = piece.contains(where: KanaAnnotation.needsAnnotation) ? kanaFromLatin(read) : nil
            return JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length, latin: read, kana: kana)
        }
    }

    // MARK: - 行内中日无缝拼接
    //
    // 这类歌词的梗是日文词直接焊进中文句子、中间往往连空格都没有("三更半夜 さびし的我"
    // "只听见おじさん骑着单车卖着馒头")。整首歌 kanaLineRatio 只有 40.9%(< 50% 阈值,
    // looksJapaneseSong 判 false,不是日文歌),但**一行只要出现一个假名字符,
    // looksJapanese(line) 就确证这一行是日文**、把整行(含里面的中文部分)一起扔给日语
    // 分词器 —— 于是"三更半夜""只听见""骑着单车卖着馒头"这些纯中文片段被读成了
    // 音读/训读(sankou/han'ya/teki/ware),而不是拼音。
    //
    // 修法只在 songLooksJapanese 为 false 时生效(整首歌不像日文,纯汉字片段默认该是
    // 中文):把分词器切出来的片段按"是不是完整落在一段独立的纯汉字区间里"筛一遍,独立的
    // 纯汉字片段改用普通话拼音(`MandarinReading`)覆盖掉日文分词器给的日语读音。
    //
    // "独立"的判据是**这段纯汉字文字连续段至少一侧挨着空白/标点/行首行尾这种硬边界**——
    // 两侧都紧贴着别的文字(假名/拉丁/数字)时,当成被焊进日语词里的字根,不拆开:
    //   ·"さびし的我"里的"的我"右边是行尾 → 独立 → 改判中文(de wo)。
    //   ·"4時半です"里的"時半"左边挨着数字"4"、右边挨着假名"です",两侧都不是硬边界
    //     → 不独立,继续当日语处理(ji han)—— 这条时间表达本来就该保留日语读音,
    //     不能被这次修法误伤。
    // 局限:真正紧贴无硬边界的日语词根+假名(比如"愛してる"里孤零零的"愛")仍然分不出来、
    // 继续当日语处理——这类词根跟假名之间从定义上就没有空白可用,是这个修法承认漏不掉的
    // 残余风险,接受"宁可漏改,不错改"。
    //
    // 这些片段的读音给什么,由 `hanRuns` 决定 —— 见 `HanRunReading`。两种模式共用同一份
    // 区间判据(`independentHanUTF16Ranges`),差别只在命中之后写什么进 `latin`。

    /// 混排行里那些**独立纯汉字片段**的读音怎么给。两种模式落在同一批片段上。
    ///
    /// 这是"这一行里的中文部分该不该出读音"的唯一表达方式。行的语言标签由
    /// `script(ofLine:song:)` 判,见到假名就确证整行是日文、整行归**日文**开关管辖;
    /// 混排行里的中文片段却不属于日文,它该归拼音/粤拼开关管 —— 那个开关关着时,
    /// 展示层用 `.original` 把这些片段换回原文,只留日文片段的罗马字。
    public enum HanRunReading: Sendable {
        /// 拼音(`MandarinReading`,按词读)。片段是中文,读音就该是拼音而不是日语音读。
        case latin
        /// 拼音,逐字转写的旧读法。只给「存着的读音是不是早先生成的」用(`LyricsRomanization`)。
        case latinPerCharacter
        /// 原文汉字。片段原样穿透,`readingFromSegments` 拼出来的整行里它就是原文;
        /// 逐词那条路上 `buildWordGroups` 的 `joined == groupText` 判据会把这一组的
        /// 读音判成"没有信息增量"、自动标成 nil,不必另写一条分支。
        case original
    }

    private enum ScriptRunKind { case kana, han, hardBoundary, other }

    private static let kanaScalarSet: CharacterSet = {
        var s = CharacterSet()
        s.insert(charactersIn: Unicode.Scalar(0x3040)!...Unicode.Scalar(0x30FF)!)
        return s
    }()

    private static let hanScalarSet: CharacterSet = {
        var s = CharacterSet()
        s.insert(charactersIn: Unicode.Scalar(0x4E00)!...Unicode.Scalar(0x9FFF)!)
        s.insert(charactersIn: Unicode.Scalar(0x3400)!...Unicode.Scalar(0x4DBF)!)
        return s
    }()

    private static func scriptRunKind(of c: Character) -> ScriptRunKind {
        if c.unicodeScalars.contains(where: { kanaScalarSet.contains($0) }) { return .kana }
        if c.unicodeScalars.contains(where: { hanScalarSet.contains($0) }) { return .han }
        if c.isWhitespace
            || c.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) })
        {
            return .hardBoundary
        }
        return .other
    }

    private struct Run { let kind: ScriptRunKind; let start: Int; let end: Int }

    /// 纯汉字连续段的 UTF16 区间,且至少一侧挨着硬边界——判据见上面的注释。
    private static func independentHanUTF16Ranges(in text: String) -> [Range<Int>] {
        var runs: [Run] = []
        var utf16Pos = 0
        var runStart = 0
        var currentKind: ScriptRunKind?
        for ch in text {
            let kind = scriptRunKind(of: ch)
            if let ck = currentKind, ck != kind {
                runs.append(Run(kind: ck, start: runStart, end: utf16Pos))
                runStart = utf16Pos
            }
            currentKind = kind
            utf16Pos += ch.utf16.count
        }
        if let ck = currentKind {
            runs.append(Run(kind: ck, start: runStart, end: utf16Pos))
        }
        var result: [Range<Int>] = []
        for (i, run) in runs.enumerated() where run.kind == .han {
            let leftHard = i == 0 || runs[i - 1].kind == .hardBoundary
            let rightHard = i == runs.count - 1 || runs[i + 1].kind == .hardBoundary
            if leftHard || rightHard {
                result.append(run.start..<run.end)
            }
        }
        return result
    }

    /// 把完整落在"独立纯汉字区间"里的片段,读音从分词器给的日语读音换掉:`reading`
    /// 是 `.latin` 就换成拼音(整段汉字一起按词读,再分给各个片段),`.original` 就换回原文。
    /// 横跨区间边界、或只有部分落在区间里的片段(说明分词器认为它跟旁边的假名是同一个
    /// 日语词,比如"取った"的"取っ")一律不动——那正是"两侧都紧贴别的文字"的日语词根,
    /// 不该被拆开。
    private static func applyCodeSwitchFallback(
        to segments: [JapaneseSegment], in text: String, reading: HanRunReading, keeping glossed: [Range<Int>]
    ) -> [JapaneseSegment] {
        let ranges = independentHanUTF16Ranges(in: text)
        guard !ranges.isEmpty else { return segments }
        let units = Array(text.utf16)
        let style: MandarinReading.Style = reading == .latinPerCharacter ? .perCharacter : .byWord
        var pinyin: [Int: String] = [:]
        if reading != .original {
            for range in ranges {
                let run = String(utf16CodeUnits: Array(units[range]), count: range.count)
                guard let syllables = MandarinReading.syllables(run, style: style) else { continue }
                for (offset, syllable) in zip(range, syllables) { pinyin[offset] = syllable }
            }
        }
        return segments.map { seg in
            guard ranges.contains(where: { $0.lowerBound <= seg.utf16Start && $0.upperBound >= seg.utf16End }),
                  !glossed.contains(where: { $0.overlaps(seg.utf16Start ..< seg.utf16End) })
            else { return seg }
            guard seg.utf16End <= units.count else { return seg }
            let piece = String(utf16CodeUnits: Array(units[seg.utf16Start..<seg.utf16End]), count: seg.utf16Length)
            switch reading {
            case .original:
                return JapaneseSegment(
                    utf16Start: seg.utf16Start, utf16Length: seg.utf16Length, latin: piece)
            case .latin, .latinPerCharacter:
                let syllables = (seg.utf16Start..<seg.utf16End).compactMap { pinyin[$0] }
                // 汉字带异体字选择符时整段没有逐字读音,这个片段自己转。
                let latin = syllables.count == seg.utf16Length
                    ? syllables.joined(separator: " ")
                    : (MandarinReading.latin(piece, style: style) ?? piece).trimmingCharacters(in: .whitespaces)
                guard latin != piece else { return seg }
                return JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length, latin: latin)
            }
        }
    }

    /// 不带位置的整行读音:跟 `readingFromSegments(japaneseSegments(text))` 一致,后处理只有符号、「〇」两条。
    private static func japaneseReading(
        _ original: String, marks originalMarks: [KanaAnnotation.Mark] = []
    ) -> String? {
        let glossed = glossedLine(original, marks: originalMarks)
        let text = glossed?.text ?? original, marks = glossed?.marks ?? originalMarks
        var tokens: [String] = []
        for token in japaneseTokens(text, joining: glossed?.glossed ?? [], marks: marks) {
            let piece = token.piece
            if token.foreign, let last = tokens.last, last.hasSuffix("~tsu") {
                tokens[tokens.count - 1] = String(last.dropLast(4))
            }
            if let fixed = particleLatin(for: piece) {
                tokens.append(fixed)
            } else if let annotated = annotatedReading(
                in: text, utf16Start: token.range.location, utf16Length: token.range.length, marks: marks)
            {
                tokens.append(annotated)
            } else if !token.latin.isEmpty {
                if piece.allSatisfy({ $0 == "〇" }), looksPinyin(token.latin) {
                    tokens.append(Array(repeating: "rei", count: piece.count).joined(separator: " "))
                } else {
                    tokens.append(readsSymbolAsWord(piece, token.latin) ? piece : token.latin)
                }
            } else if !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                // 标点/符号之类拿不到读音的,原样保留,别把它们吞掉。
                tokens.append(piece)
            }
        }
        tokens.removeAll(where: \.isEmpty)
        guard !tokens.isEmpty else { return nil }
        return joinLatin(tokens)
    }

    /// 促音「っ」被单独切成一个词时,ICU 转写成字面的 "~tsu" —— 直接显示出来是乱码。
    /// 赫本式的写法是把后一个辅音双写:取った → "to~tsu" + "ta" → "totta"。
    private static func mergeSokuon(_ tokens: [String]) -> [String] {
        var out: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.hasSuffix("~tsu"), index + 1 < tokens.count,
                let consonant = tokens[index + 1].first, consonant.isASCII, consonant.isLetter
            {
                out.append(token.dropLast(4) + String(consonant) + tokens[index + 1])
                index += 2
            } else if token.hasSuffix("~tsu") {
                // 后面没词可双写(整行以促音结尾),丢掉这个记号,不要露给用户。
                let head = String(token.dropLast(4))
                if !head.isEmpty { out.append(head) }
                index += 1
            } else {
                out.append(token)
                index += 1
            }
        }
        return out
    }

    // 实测排查坐实的真实 bug:汉字本身是中文/日文共用的文字系统,
    // .toLatin 对纯中文歌词(比如"你对我笑一次")一样能音译出一份"看起来正常"的拼音,
    // 上面的 romanize() 单靠"输出是否等于输入"判断不出这首歌到底是不是真的需要罗马音——
    // 结果中文歌曲(NetEase 本来就不给它算 lyrics_roma,这本身就是"不需要罗马音"的正确
    // 信号)也被这套兜底逻辑摆上了一行拼音,而现实世界的歌词 App(几个主流播放器自带的
    // 歌词面和几个同类工具都看过)都不会这么做。
    //
    // 修法:平假名/片假名是日文独有、中文完全没有的两套文字系统,一首歌只要出现过一个
    // 假名字符就能确证"这是日文",借这个信号反过来判定该不该对含汉字的行启用兜底——
    // 调用方(LyricsSyncEngine)按"整首歌"粒度调一次、缓存结果,不是逐行判断,理由见
    // 调用点注释(极少数纯汉字的日文行不该因为局部特征被误判成中文)。
    private static let kanaPattern = try! NSRegularExpression(
        pattern: #"\p{Hiragana}|\p{Katakana}"#)

    public static func looksJapanese(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return kanaPattern.firstMatch(in: text, range: range) != nil
    }

    // 含汉字的行是"中文拼音 vs 日文罗马字"这个混淆的唯一来源——谚文跟汉字没有交集,
    // 不需要这层额外判断。
    private static let hanPattern = try! NSRegularExpression(pattern: #"\p{Han}"#)

    public static func containsHan(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return hanPattern.firstMatch(in: text, range: range) != nil
    }
}

/// 一份歌词整体属于哪种文字。**按整首歌判一次**,不逐行判 —— 理由见 Romanizer 里
/// looksJapanese 的注释:极少数纯汉字的日文行不该被局部特征误判成中文。
public enum LyricScript: String, Sendable, CaseIterable {
    case japanese, korean, chinese
    /// 粤语歌的汉字行。文字本身(汉字)跟 .chinese 没有任何差异,分不出普通话还是
    /// 粤语——这一档只能靠外部信号(引擎判定的 SongLanguage 真值,见
    /// EnrichCacheLyrics.isCantonese)分派,不能像日语假名/韩语谚文那样靠文字本身
    /// 判定。加,拼音/粤拼两个开关分开之后才需要区分。
    case cantonese
    /// 用西里尔字母写的几种语言,按 `CyrillicRomanization.detectLanguage` 整首歌认一次。
    case russian, ukrainian, bulgarian, belarusian, serbian, macedonian, kazakh
    case greek, thai
    /// 天城文(印地语,也包括马拉地语、尼泊尔语这些同用天城文的,读音都按 ISO 15919)。
    case hindi
    /// 孟加拉文(也包括阿萨姆语)。
    case bengali
    /// 古木基文。
    case punjabi
    case gujarati, tamil, telugu, kannada, malayalam, sinhala
    /// 阿拉伯字母。不现算读音,开关只管歌词源自带的那份(见 `WorldRomanization`)。
    case arabic
    /// 整首是西里尔字母、却认不出是支持的哪种语言(吉尔吉斯语、蒙古语等)。不现算读音,也别再逐行去认:
    /// 短行没有独有字母,逐行认会被当成俄语。
    case unsupportedCyrillic
    /// 拉丁字母、希伯来字母等等。本地不现算读音,只显示歌词源自带的那份,
    /// 不纳入按语言开关的管辖。
    case other

    public var option: RomanizationScripts? {
        switch self {
        case .japanese: return .japanese
        case .korean: return .korean
        case .chinese: return .chinese
        case .cantonese: return .cantonese
        case .russian: return .russian
        case .ukrainian: return .ukrainian
        case .bulgarian: return .bulgarian
        case .belarusian: return .belarusian
        case .serbian: return .serbian
        case .macedonian: return .macedonian
        case .kazakh: return .kazakh
        case .greek: return .greek
        case .thai: return .thai
        case .hindi: return .hindi
        case .bengali: return .bengali
        case .punjabi: return .punjabi
        case .gujarati: return .gujarati
        case .tamil: return .tamil
        case .telugu: return .telugu
        case .kannada: return .kannada
        case .malayalam: return .malayalam
        case .sinhala: return .sinhala
        case .arabic: return .arabic
        case .unsupportedCyrillic, .other: return nil
        }
    }

    /// 西里尔语言那几档的 rawValue 跟 `CyrillicLanguage` 一一相同。
    init(cyrillic: CyrillicLanguage) {
        self = LyricScript(rawValue: cyrillic.rawValue)!
    }

    var cyrillicLanguage: CyrillicLanguage? {
        CyrillicLanguage(rawValue: rawValue)
    }
}

/// 日文读音标成什么:罗马音,或者只给汉字标平假名(`Romanizer.furigana` / `Romanizer.kanaReading`)。
/// 只管日文,开不开日文读音仍由 `RomanizationScripts.japanese` 管。
public enum JapaneseReadingStyle: String, Sendable, CaseIterable {
    case romaji
    case kana
}

/// 哪几种文字需要标罗马音。用户可以按语言分别开关。
///
/// 为什么要分语言:同一个人对不同语言的需求是相反的 —— 听日文歌想要罗马字才跟得上,
/// 听中文歌却完全不需要拼音(对中文读者是纯噪声,就是因为这个才把中文歌的
/// 客户端兜底整个关掉的)。原来只有一个总开关,表达不了这件事。
public struct RomanizationScripts: OptionSet, Sendable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let japanese = RomanizationScripts(rawValue: 1 << 0)
    public static let korean = RomanizationScripts(rawValue: 1 << 1)
    /// 中文(普通话拼音)。设置页文案是"拼音",跟"粤拼"对举——枚举名保留 chinese 不改,
    /// 只是没必要为了改名字连带迁移已经落盘的用户设置(OptionSet 按 rawValue 持久化,
    /// 位不变就不用管旧设置怎么迁移)。
    public static let chinese = RomanizationScripts(rawValue: 1 << 2)
    /// 粤语(粤拼/Jyutping)。加——此前粤拼罗马音只在服务端无条件生成,
    /// 客户端完全没有开关能控制显不显示。
    public static let cantonese = RomanizationScripts(rawValue: 1 << 3)
    // 日 / 韩 / 中以外的语言(10 章决策 49)。位一旦落盘就不能改。
    public static let russian = RomanizationScripts(rawValue: 1 << 4)
    public static let ukrainian = RomanizationScripts(rawValue: 1 << 5)
    public static let bulgarian = RomanizationScripts(rawValue: 1 << 6)
    public static let belarusian = RomanizationScripts(rawValue: 1 << 7)
    public static let serbian = RomanizationScripts(rawValue: 1 << 8)
    public static let macedonian = RomanizationScripts(rawValue: 1 << 9)
    public static let kazakh = RomanizationScripts(rawValue: 1 << 10)
    public static let greek = RomanizationScripts(rawValue: 1 << 11)
    public static let thai = RomanizationScripts(rawValue: 1 << 12)
    public static let hindi = RomanizationScripts(rawValue: 1 << 13)
    public static let punjabi = RomanizationScripts(rawValue: 1 << 14)
    public static let tamil = RomanizationScripts(rawValue: 1 << 15)
    public static let sinhala = RomanizationScripts(rawValue: 1 << 16)
    public static let arabic = RomanizationScripts(rawValue: 1 << 17)
    public static let bengali = RomanizationScripts(rawValue: 1 << 18)
    public static let gujarati = RomanizationScripts(rawValue: 1 << 19)
    public static let telugu = RomanizationScripts(rawValue: 1 << 20)
    public static let kannada = RomanizationScripts(rawValue: 1 << 21)
    public static let malayalam = RomanizationScripts(rawValue: 1 << 22)
    /// 台语(闽南语)歌的汉字行:显示条目里的台语读音(歌词源自带的,没有时引擎标的台罗),客户端不现算(10 章决策 24)。
    public static let hokkien = RomanizationScripts(rawValue: 1 << 23)

    /// 用西里尔字母写的那几种语言。
    public static let cyrillic: RomanizationScripts = [
        .russian, .ukrainian, .bulgarian, .belarusian, .serbian, .macedonian, .kazakh,
    ]

    /// 日 / 韩 / 中以外的全部语言。
    public static let world: RomanizationScripts = RomanizationScripts.cyrillic.union([
        .greek, .thai, .hindi, .bengali, .punjabi, .gujarati, .tamil, .telugu, .kannada, .malayalam, .sinhala,
        .arabic,
    ])

    /// 全开。只作 Core 内部的占位初值(`LocalPlaybackSource` / `LyricsSyncEngine` 启动时
    /// 会被 App 的设置覆盖);用户没手动改过时的默认值走 `defaultScripts(chineseUI:)`。
    public static let `default`: RomanizationScripts = RomanizationScripts([.japanese, .korean, .chinese, .cantonese, .hokkien])
        .union(.world)

    /// 用户没手动改过时的默认值,跟界面语言走:中文界面(简体 / 繁体)不标普通话拼音 ——
    /// 对认字的人是噪声;其余语言照开。其它界面语言全开,「显示罗马音」一打开就看得到东西。
    public static func defaultScripts(chineseUI: Bool) -> RomanizationScripts {
        chineseUI ? RomanizationScripts.default.subtracting(.chinese) : .default
    }

    /// 按界面语言取默认值只给新装的人:升级上来、从没手动改过(`storedRaw == nil`)、已经走完过引导的老用户,
    /// 保留原来的四项全开,返回要落盘的值;其余情况返回 nil。App 只在第一次带这条逻辑启动时判一次
    /// (`migrated` 为真后不再判),之后新装的人走完引导也不会被当成老用户。
    public static func upgradeDefaultToPersist(storedRaw: Int?, completedOnboarding: Bool,
                                               migrated: Bool) -> RomanizationScripts? {
        guard !migrated, storedRaw == nil, completedOnboarding else { return nil }
        return .default
    }

    /// 这一版认得的全部语言。跟设置值一起记在 `np:romanizationScriptsKnown`(随配置导出)。
    public static let known: RomanizationScripts = .default

    /// 没记过认得哪些语言的设置值(只认得日 / 韩 / 中的版本存的)。
    public static let legacyKnown: RomanizationScripts = [.japanese, .korean, .chinese, .cantonese]

    /// 新加的语言默认开:已存的值(本机落过盘的,或导入的配置里的)并上存它那时还不认得、这一版认得的语言。
    /// 存它那时认得的语言照原样,用户关掉的不会被重新打开。`knownRaw` 是跟这个值一起记下的认得范围,
    /// 没记过按 `legacyKnown`。见 10 章决策 53。
    public static func addingNewLanguages(storedRaw: Int, knownRaw: Int?) -> RomanizationScripts {
        let knownThen = knownRaw.map(RomanizationScripts.init(rawValue:)) ?? .legacyKnown
        return RomanizationScripts(rawValue: storedRaw).union(known.subtracting(knownThen))
    }
}

extension Romanizer {
    // 谚文。跟汉字没有交集,单独一个信号就能确证。
    private static let hangulPattern = try! NSRegularExpression(
        pattern: #"\p{Hangul}"#)

    public static func containsHangul(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return hangulPattern.firstMatch(in: text, range: range) != nil
    }

    /// 判定一份歌词整体是哪种文字。
    ///
    /// 顺序有讲究,不能重排:
    /// - 假名是日文独有的,一出现就确证日文 —— 必须排在汉字之前,否则日文歌里的汉字会
    ///   把它判成中文(这正是那个 bug 的形状)。
    /// - 谚文同样是韩文独有的。韩文歌词里夹汉字很少见但存在(人名/成语),所以也排在
    ///   汉字之前。
    /// - 剩下含汉字的才是中文。
    public static func script(of text: String) -> LyricScript {
        if looksJapanese(text) { return .japanese }
        if containsHangul(text) { return .korean }
        if containsHan(text) { return .chinese }
        return .other
    }

    // MARK: - 整首歌 vs 一行:两个不同粒度的判断
    //
    // 现象是「怎么中文也注音了」:《这样吧》(群星/动力火车翻唱)是一首中文歌,
    // 但它引用了三次「サヨナラ」。原来的判据是**「整首歌出现过一个假名字符就算日文」**,
    // 于是整首歌被判成日文,每一行汉字都去走日语形态分析 ——「就从明天开始吧」的罗马音
    // 出成了「就从 mei ten 开始 吧」(mei ten 是「明天」的日文音读)。
    //
    // 那个判据的原始理由是对的:假名是日文独有、中文完全没有,所以**一行里有假名**足以
    // 确证这一行是日文。错的是把它从「一行」放大到「整首歌」——引用外语词太常见了。
    //
    // 现在分成两层:
    //   · 一行里有假名/谚文 → 按这一行自己的文字算(确证,不看整首歌);
    //   · **纯汉字**的行才有中日歧义(同一个汉字两种读音),这种行退回整首歌的判断;
    //   · 整首歌的判断改成**含假名的行占比**,而不是「出现过没有」。
    //
    // 阈值取 50%:日语正字法离不开假名(助词 は/が/を/の、动词词尾、送り仮名),日文歌里含汉字的行
    // 几乎都带假名;中文歌引用几句日文、中日混唱都落在线下。依据见 10 章决策 34。

    /// 「整首歌是日文歌」的阈值,见 kanaLineRatio。
    public static let japaneseSongKanaLineRatio = 0.5

    /// 含假名的行占「含汉字、假名或谚文的行」的比例,一行都没有时返回 0。纯拉丁字母的行(英文歌词、
    /// 元信息标签)不进分母:它跟汉字按中文还是日文读无关,算进去的话英文多的日文歌会被拉到阈值以下;
    /// 谚文行进分母,韩文歌里夹一两行日文不算日文歌。
    public static func kanaLineRatio(_ text: String) -> Double {
        var total = 0
        var kana = 0
        // 按 isNewline 切,不能 `split(separator: "\n")`:Swift 把 `\r\n` 当成一个字符,跟 "\n" 不相等,
        // CRLF 歌词(酷狗源里很多)会被当成整份一行,任意一处有假名就判成整首日文歌。
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if looksJapanese(line) {
                kana += 1
                total += 1
            } else if containsHan(line) || containsHangul(line) {
                total += 1
            }
        }
        guard total > 0 else { return 0 }
        return Double(kana) / Double(total)
    }

    /// 整首歌是不是日文歌。**只**用来给纯汉字行的读音做兜底判断,行内有假名的一律按行算。
    /// 含假名的行过半,而且假名不是装饰(`kanaLooksDecorative`)。见 10 章决策 81。
    public static func looksJapaneseSong(_ text: String) -> Bool {
        // 整份没有假名时占比必为 0,不逐行数:几千行的转录逐行切一遍要几十毫秒。
        looksJapanese(text) && kanaLineRatio(text) >= japaneseSongKanaLineRatio && !kanaLooksDecorative(text)
    }

    /// 含假名的行至少 3 行,整首却只用到一两个假名:中文歌每行包一个装饰用的片假名(「灬メ」)。只有一两行的短歌词不算。
    static func kanaLooksDecorative(_ text: String) -> Bool {
        var seen = Set<Substring>()
        var kanaLines = 0
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            var hasKana = false
            kanaPattern.enumerateMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length)) { match, _, _ in
                guard let match, let range = Range(match.range, in: line) else { return }
                seen.insert(Substring(line[range]))
                hasKana = true
            }
            if hasKana { kanaLines += 1 }
            if seen.count >= 3 { return false }
        }
        return kanaLines >= 3
    }

    /// 日文歌里的纯汉字行是对照的中文翻译(日语教学歌这类日中对照的双语歌):纯汉字行里认得出是中文写的
    /// (`looksChineseWritten`)至少 3 行且过半。成立时纯汉字行整首按中文读,带假名的行照旧按日文。见 10 章决策 81。
    public static func hanLinesLookChinese(_ text: String) -> Bool {
        var han = 0
        var chinese = 0
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard containsHan(line), !looksJapanese(line), !containsHangul(line) else { continue }
            han += 1
            if looksChineseWritten(line) { chinese += 1 }
        }
        return chinese >= 3 && chinese * 2 >= han
    }

    /// 整首歌的文字种类。跟 script(of:) 的唯一区别是日文那一档按**行占比**判。
    public static func songScript(of text: String) -> LyricScript {
        if looksJapaneseSong(text) { return hanLinesLookChinese(text) ? .chinese : .japanese }
        if containsHangul(text) { return .korean }
        if containsHan(text) { return .chinese }
        guard let family = WorldRomanization.dominantFamily(text) else { return .other }
        if family == .cyrillic {
            return CyrillicRomanization.detectLanguage(text).map(LyricScript.init(cyrillic:)) ?? .unsupportedCyrillic
        }
        return WorldRomanization.script(of: family, text: text, song: .other)
    }

    /// **一行**的文字种类。行内有假名/谚文就按行自己算(确证);只有纯汉字行才有
    /// 中文/日文/粤语的歧义,那种行退回整首歌的判断——粤语和普通话的汉字长得
    /// 一模一样,光看这一行的文字本身分不出来,只能信 song 这个整首歌级别的判定
    /// (它来自引擎的 SongLanguage 真值,不是文字分析,见 isCantonese 的注释)。
    public static func script(ofLine line: String, song: LyricScript) -> LyricScript {
        if looksJapanese(line) { return .japanese }
        if containsHangul(line) { return .korean }
        if containsHan(line) {
            if song == .japanese { return looksChineseWritten(line) ? .chinese : .japanese }
            if song == .cantonese { return .cantonese }
            return .chinese
        }
        guard let family = WorldRomanization.dominantFamily(line) else { return .other }
        return WorldRomanization.script(of: family, text: line, song: song)
    }
}
