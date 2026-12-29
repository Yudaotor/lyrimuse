import Foundation
import LyrimuseCoreBase

/// 同一段汉字文本的「另一种写法」(繁与简孪生)。放在 LyrimuseCore,selftest 才能对它写断言。
///
/// 用在「第 N 次听」的写法孪生候选,以及歌词署名行、候选比对里的简繁互认。scrobble 原样镜像本机播放,同一首歌从不同播放器放、
/// 歌名写法一繁一简,Last.fm 就记成两个曲目实体、两本账;autocorrect=1 帮不上忙,它只在查询的实体不存在时才改写。所以取次数时
/// 要把孪生写法也查一遍、求和。
///
/// 先试繁→简,有变化就用;没变化再试简→繁。都用 ICU(CFStringTransform),跟 EnrichCacheKeys.looseKey 同一套。简→繁是一对多
/// (发→發/髮),ICU 挑的未必是 Last.fm 上真实存在的写法,挑错只是那一次 getinfo 查不到、贡献 0 次;别把转换结果当权威写法去
/// 显示或者构造 key。
public enum HanScript {
    /// (歌手, 歌名) 的繁简孪生写法;两个字段都转不动(纯拉丁/写法本就相同)时返回 nil。
    /// 两个字段必须用**同一个方向**转 —— 一繁一简混拼出来的组合在 Last.fm 上不存在。
    public static func siblingPair(artist: String, title: String)
        -> (artist: String, title: String)?
    {
        let sa = transform(artist, "Hant-Hans"), st = transform(title, "Hant-Hans")
        if sa != artist || st != title { return (sa, st) }
        let ta = transform(artist, "Hans-Hant"), tt = transform(title, "Hans-Hant")
        if ta != artist || tt != title { return (ta, tt) }
        return nil
    }

    /// 单串版,给「歌手|歌名」这类**已经拼好**的 key 用(分隔符不是汉字,转换动不了它)。
    public static func sibling(_ s: String) -> String? {
        let t2s = transform(s, "Hant-Hans")
        if t2s != s { return t2s }
        let s2t = transform(s, "Hans-Hant")
        if s2t != s { return s2t }
        return nil
    }

    /// 转成简体写法(ICU `Hant-Hans`)。只拿来比对,不当显示或 key 的权威写法。
    public static func simplified(_ s: String) -> String { transform(s, "Hant-Hans") }

    /// 转成简体(ICU `Hant-Hans`)再按异体字表归到大陆规范字(`HanVariants`,妳→你、牠→它、祂→他)。ICU 不管异体字,
    /// 只转简体的话「為妳寫的歌」和「为你写的歌」对不上。只拿来比对,不当显示或 key 的权威写法。全是 ASCII 时原样返回。
    public static func foldedSimplified(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { !$0.isASCII }) else { return s }
        return HanVariants.normalizeToSimplified(simplified(s))
    }

    /// (歌手, 歌名) 都过 `foldedSimplified` 的写法;两个字段都没变时返回 nil。给「第 N 次听」多查一种写法:siblingPair 走 ICU,
    /// 转出来的简体里还留着「妳」「嶽」这类异体字(12 章决策 95)。跟 siblingPair 一样只拿来发起查询。
    public static func foldedSimplifiedPair(artist: String, title: String) -> (artist: String, title: String)? {
        let fa = foldedSimplified(artist), ft = foldedSimplified(title)
        return fa != artist || ft != title ? (fa, ft) : nil
    }

    private static func transform(_ s: String, _ id: String) -> String {
        let m = NSMutableString(string: s) as CFMutableString
        CFStringTransform(m, nil, id as CFString, false)
        return m as String
    }
}

/// 「第 N 次听」的写法孪生候选。同一首歌在 Last.fm 会被括号风格拆成多本账:`一口（The Day You Left Me）`(全角)、
/// `一口(The Day You Left Me)`(半角无空格)、`一口`,纯 ASCII 歌名反而很少分裂。候选顺序见 siblings。括号变体只对含汉字的
/// 歌名生成:纯英文的 `(feat. …)` 副题各来源写法一致,生成变体只会白烧限速额度。见 12 章 §7「写法孪生族合并」。
public enum PlayCountVariants {
    /// 繁体内部的字形变体对:「麽」(U+9EBD)和「麼」(U+9EBC)肉眼几乎相同,在 Last.fm 是两个实体。ICU 两个方向都到不了:t2s
    /// 时两个都折到同一个简体,s2t 却永远只生成其中一个,所以要显式列表。挑的都是歌名里真实出现过/高频的,发现新的分裂再添。
    static let hanVariantPairs: [Character: Character] = [
        "麼": "麽", "麽": "麼", "裡": "裏", "裏": "裡", "為": "爲", "爲": "為",
        "晚": "晩", "晩": "晚", "線": "綫", "綫": "線", "眾": "衆", "衆": "眾",
    ]

    /// 把字形变体表应用到整串(全部命中字符一起换);没有可换的字返回 nil。
    static func variantSwapped(_ s: String) -> String? {
        guard s.contains(where: { hanVariantPairs[$0] != nil }) else { return nil }
        return String(s.map { hanVariantPairs[$0] ?? $0 })
    }

    /// 返回不含本尊、已按 歌手|歌名 小写键去重的候选列表(封顶 6,每个候选是一次 getinfo,结果随总数一起缓存)。
    /// 顺序即优先级(按实测的账量):半角无空格(本字形→变体字形)> 全角(同序)> 半角带空格 > 纯名 > 繁简孪生 >
    /// 异体字归一(跟前面哪个候选或本尊折成同一个小写键就不再生成),封顶挤掉的永远是低优先级候选。
    public static func siblings(artist: String, title: String) -> [(artist: String, title: String)] {
        var out: [(artist: String, title: String)] = []
        var seen: Set<String> = [fold(artist, title)]
        func add(_ a: String, _ t: String) {
            let trimmed = t.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, out.count < 6, seen.insert(fold(a, trimmed)).inserted else { return }
            out.append((a, trimmed))
        }
        // 目录学噪音副题(remaster/feat 家族):不论是否含汉字都补一个「去副题」候选(`Automatic (Remastered 2014)` 和
        // `Automatic` 是两本账)。真版本((Live)/(Remix))不在此列,见 strippableSubtitle。
        if let (base, sub) = subtitleSplit(title) ?? bracketNoiseSplit(title), strippableSubtitle(base: base, sub: sub) {
            add(artist, base)
        }
        if let (base, sub) = subtitleSplit(title), containsHan(title) {
            let bases = [base] + (variantSwapped(base).map { [$0] } ?? [])
            for b in bases { add(artist, "\(b)(\(sub))") }
            for b in bases { add(artist, "\(b)（\(sub)）") }
            add(artist, "\(base) (\(sub))")
            for b in bases { add(artist, b) }
        } else if let swapped = variantSwapped(title) {
            // 无副题但含变体字:直接给字形变体候选
            add(artist, swapped)
        }
        if let sib = HanScript.siblingPair(artist: artist, title: title) {
            add(sib.artist, sib.title)
        }
        if let folded = HanScript.foldedSimplifiedPair(artist: artist, title: title) {
            add(folded.artist, folded.title)
        }
        return out
    }

    /// 目录学噪音副题:同一份录音在不同曲库间的写法差异,不是真版本。口径以 `scripts/export-lastfm-tracks.py` 的 docstring
    /// (T1/T2 与「刻意不做」清单)为准,这里的判据要跟它保持一致。
    ///
    /// 两大类:
    ///  - 客串署名家族(署名是歌手信息、不是版本):`(feat. X)` / `(feat X)` / `(featuring X)` / `(ft. X)` / `(with X)`。
    ///    以 with 开头的词组副题(`(With or Without You)`)署名非空守卫拦不住,靠 `nonCreditHeadWords` 那道头词判断挡;
    ///    别去动「前缀后必须跟点/空格」那道守卫,那道是挡 "(Feathers)" 用的。
    ///  - 再版/发行标签家族(同一份录音在不同版本专辑、不同分级下的收录标记):`(Remastered 2014)` / `(2014 Remaster)` /
    ///    `(Remastered Version)`、`(Bonus Track)`、`(Explicit)`。
    ///
    /// 只认完整命中:`(Live)` / `(Remix)` / `(Acoustic)` 是真的不同录音,照旧分开;混着别的词的副题(`(Live 2014 Remaster)`)
    /// 也不动,宁可漏合。bonus 前面只允许挂地区/渠道限定词(`(Japanese Bonus Track)`),不允许任意词:「(Live Bonus Track)」
    /// 那种带版本信息的必须挡住。参考实现用的是括号内子串匹配,这里不跟,子串会让这道守卫挡不住。
    ///
    /// 不收的(与参考实现的「刻意不做」清单一致,别顺手加):
    ///  - `(Clean)`:消音版是另一份音频。selftest 钉着副题形态 `X (Simple and Clean)` 不折。
    ///  - `(original version)`:原始版与当代化版可能是两套制作。
    ///  - `(single version)` / `(7" Single Edit)`:单曲剪辑,是否算噪声因歌而异,不立通则。
    ///  - `(國)` / `(粵)`:同名國/粵两版是真的两份录音,通则会错合;要合只能逐一手工核对。
    ///
    /// 引擎 `lastfmcatalogkey.go` 的 `isCatalogNoiseSubtitle` 按同一口径决定收听记到 Last.fm 的哪一条:两边漂开,
    /// 这边数出来的「第 N 次听」就跟那边实际记的对不上。共用样例 shared/testdata/catalog-noise-subtitles.json 两边一起跑。
    public static func isCatalogNoiseSubtitle(_ sub: String) -> Bool {
        let normalized = sub.precomposedStringWithCompatibilityMapping
            .lowercased().trimmingCharacters(in: .whitespaces)
        // 地区/渠道限定词:附加曲标记常带发行地或渠道前缀。刻意是白名单而不是 `\\w+`。
        let region = "japan(ese)?|jp|us|uk|eu|international|digital|itunes|deluxe(\\s+edition)?|cd|hidden"
        for pattern in [
            "^(\\d{4}\\s+)?remaster(ed)?(\\s+\\d{4})?(\\s+version)?$",
            "^((\(region))\\s+)?bonus(\\s+track)?(\\s+version)?$",
            "^explicit(\\s+version)?$",
        ] where normalized.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        return isCreditSubtitle(normalized)
    }

    /// 客串署名副题:`feat. X` / `ft. X` / `featuring X` / `with X`。
    static func isCreditSubtitle(_ sub: String) -> Bool {
        let normalized = sub.precomposedStringWithCompatibilityMapping
            .lowercased().trimmingCharacters(in: .whitespaces)
        // 客串署名家族:前缀 + (点或空格) + 非空署名。"feathers"、"without you"、"withdrawal" 这类只是巧合同头的词靠「必须跟
        // 点/空格」挡住,这道守卫别动;空署名("(feat.)")不算,不折。
        for prefix in ["featuring", "feat", "ft", "with"] where normalized.hasPrefix(prefix) {
            let rest = normalized.dropFirst(prefix.count)
            guard let boundary = rest.first, boundary == "." || boundary == " " else { continue }
            let credit = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard !credit.isEmpty else { continue }
            // `with` 专属的第二道:feat./ft./featuring 是纯署名标记,语法上后面只能跟
            // 表演者;`with` 是介词,后面还可以跟乐队编制、音频内容,本身又能当歌名首词。
            // 这是 with 与 feat 的本质不对称,守卫不能照搬。
            if prefix == "with",
               let head = credit.split(whereSeparator: { $0.isWhitespace }).first,
               nonCreditHeadWords.contains(
                   String(head).trimmingCharacters(in: CharacterSet.alphanumerics.inverted)) {
                continue
            }
            // 混进环境声的另一份音频:`(with Ocean Sounds)`。
            if prefix == "with", credit.range(of: "(?<![a-z0-9_])sounds(?![a-z0-9_])", options: .regularExpression) != nil {
                continue
            }
            return true
        }
        return false
    }

    /// 影视 / 游戏出处副题:`(From "Top Gun" Original Soundtrack)`。单曲、原声专辑、歌手自己的专辑里是同一份录音。
    /// 只认作品名带引号的写法(`(From The Vault)`、`(From Me to You)` 分不清是出处还是歌名本身),引号外面只许有
    /// `filmSourceWords` 里的词(`/ Japanese Version` 可能是另一份录音),带版本词的不算。能不能剥还要看剥完剩下什么,
    /// 见 `strippableSubtitle`。引擎 filmsourcetail.go 是同一套规则、同几张词表(Go 测试读这里逐词对账),共用样例
    /// shared/testdata/catalog-noise-subtitles.json。见 12 章决策 215。
    ///
    /// 中文出处(`(電影《後來的我們》主題曲)`、`(《步步驚心》電視劇插曲)`)同理,引号或书名号外面只许有类型、播出方和主题曲 /
    /// 插曲这类说法(`cjkFilm*` 几张表,繁简都列)。见 12 章决策 217。
    static func isFilmSourceSubtitle(_ sub: String) -> Bool {
        let s = sub.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in: .whitespaces)
        let matched = s.hasPrefix("from") && s.range(of: filmSourcePattern, options: .regularExpression) != nil || isCJKFilmSource(s)
        // 词边界只看 ASCII,跟 Go 的 \b 一致:ICU 的 \b 把汉字也算词,`《某某live》` 会漏掉。
        return matched && s.range(of: "(?<![a-z0-9_])(\(releaseTailVersionWords))(?![a-z0-9_])", options: .regularExpression) == nil
    }

    /// 小写后的副题是中文影视出处。英文版本词由 `isFilmSourceSubtitle` 另外挡。
    static func isCJKFilmSource(_ s: String) -> Bool {
        guard s.contains(where: { cjkFilmQuotes.contains($0) }) else { return false }
        let squeezed = String(s.filter { !$0.isWhitespace })
        return squeezed.range(of: cjkFilmSourcePattern, options: .regularExpression) != nil
            && squeezed.range(of: cjkFilmVersionWords, options: .regularExpression) == nil
    }

    static let cjkFilmQuotes = #""“”„«»「」『』《》〈〉<>＜＞"#
    static let cjkFilmKindWords = #"[电電]影|影片|影[视視][剧劇]?|[电電][视視](?:[剧劇]集?|[电電]影)?|[网網][络絡路]?(?:[剧劇]集?|影集|[电電]影)|[剧劇]集|影集|[戏戲][剧劇]|偶像[网網]?[剧劇]|[古韩韓日台臺陆陸华華美泰短][装裝]?[剧劇]|微[电電]影|[纪紀][录錄][片電]|[动動][画畫漫]片?"#
    static let cjkFilmQualifierWords = #"[0-9]+|第[一二三四五六七八九十0-9]+[季部集]|netflix|hbo|disney\+?|tvb|viutv|八大|三立|[中公华華台民][视視]|壹[电電][视視]|[无無][线線綫]|[亚亞][视視洲]|[丽麗]的"#
    static let cjkFilmRoleWords = #"(?:同名|情感|[爱愛]情|人物|主[题題]|插|片[头頭尾]|宣[传傳]|推[广廣])+[曲歌]|原[声聲][带帶]?|ost"#
    /// 作品名里带这些词的也不算:`(電影《X 演唱會》主題曲)` 是另一份录音。
    static let cjkFilmVersionWords = #"版|伴奏|[纯純]音[乐樂]|[现現][场場]|演唱[会會]|不插[电電]"#
    /// 中文配乐曲目的通用叫法,拼起来写的(`電影主題曲`、`片尾音樂`)也算。
    static let cjkGenericCuePattern = #"(?:[电電]影|[电電][视視][剧劇]|同名|情感|[爱愛]情|片[头頭尾]|插|宣[传傳]|推[广廣]|主[题題]|[开開结結][场場尾]|[终終尾])*(?:主[题題]|[曲歌]|音[乐樂]|配[乐樂]|原[声聲])"#
    private static let cjkFilmSourcePattern = "^(?:" + cjkFilmKindWords + "|" + cjkFilmQualifierWords + ")*"
        + "[" + cjkFilmQuotes + "]+[^" + cjkFilmQuotes + "]+[" + cjkFilmQuotes + "]+"
        + "(?:" + cjkFilmKindWords + "|" + cjkFilmQualifierWords + ")*(?:" + cjkFilmRoleWords + ")"
        + "(?:[/／&＆、,，·|｜和及暨]?(?:" + cjkFilmRoleWords + "))*$"

    static let filmSourceWords = #"the|original|official|motion|picture|movie|film|tv|television|series|show|anime|animated|cartoon|video|game|musical|soundtrack|ost|score|netflix|hbo|disney|season|\d+"#
    static let releaseTailVersionWords = #"live|remix|mix|demo|acoustic|instrumental|edit|mono|stereo|karaoke|unplugged|session|take|single|radio|extended"#
    private static let filmSourcePattern = #"^from\s+(?:(?:"# + filmSourceWords + #")\s+)*"#
        + #"(?:["“”„«»「」『』《》]+[^"“”„«»「」『』《》]+|['‘’]+(?:[^'‘’]|[\p{L}\p{M}]['‘’]\p{L})+)"#
        + #"["“”„«»「」『』《》'‘’]+(?:\s+(?:"# + filmSourceWords + #"))*$"#

    /// 配乐曲目的通用叫法。歌名只由这些词(和编号)组成时出处不能剥,剥了不同影片的主题曲会并成一首:
    /// `Main Theme (From "Jaws")` / `Main Theme (From "Psycho")`。
    static let genericCueTitleWords: Set<String> = [
        "the", "a", "main", "love", "end", "ending", "opening", "closing", "original", "title",
        "titles", "credit", "credits", "theme", "themes", "song", "track", "music", "score",
        "soundtrack", "bgm", "trailer", "suite", "overture", "prelude", "prologue", "epilogue", "intro",
        "introduction", "outro", "interlude", "finale", "medley", "reprise", "and", "from", "part",
        "pt", "no", "ii", "iii", "iv", "tema", "principal", "principale", "amor", "amore", "de", "d",
        "di", "thème", "générique", "テーマ", "メインテーマ", "オープニング", "エンディング", "主題歌", "主题歌", "主題曲", "主题曲",
        "片頭曲", "片头曲", "片尾曲", "插曲", "序曲",
    ]

    /// 歌名主体(第一个括号或两侧带空白的破折号之前那段)只由配乐的通用叫法和编号组成。后面跟着的编制、客串说明不算:
    /// `Main Theme (Piano)` 照样是通用叫法。
    static func isGenericCueTitle(_ title: String) -> Bool {
        var head = title.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in: .whitespaces)
        for pattern in ["(?<=.)[(\\[【]", "(?<=\\S)\\s+[-\u{2013}\u{2014}]\\s+"] {
            if let hit = head.range(of: pattern, options: .regularExpression) { head = String(head[..<hit.lowerBound]) }
        }
        let words = head.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.contains { !$0.isNumber } }
        return !words.isEmpty && words.allSatisfy {
            genericCueTitleWords.contains($0)
                || $0.range(of: "^" + cjkGenericCuePattern + "$", options: .regularExpression) != nil
        }
    }

    /// `base` 后面挂的副题 `sub` 是不是同一份录音的写法差异、剥掉不会并错。
    static func strippableSubtitle(base: String, sub: String) -> Bool {
        isCatalogNoiseSubtitle(sub) || (isFilmSourceSubtitle(sub) && !isGenericCueTitle(base))
    }

    /// 方括号里跟圆括号一样剥的两类:客串署名、影视出处。歌名已经有一对圆括号时平台把后面那段写成方括号
    /// (`One Name (From "Jailer 2") [feat. X]`、`Lily Was Here (feat. Candy Dulfer) [From "Lily Was Here"]`)。
    /// 再版、分级标记(`[Remastered 2014]`、`[Explicit]`)在方括号里不剥。见 12 章决策 216。
    static func bracketNoiseSplit(_ title: String) -> (base: String, sub: String)? {
        bracketSuffixSplit(title).flatMap { isCreditSubtitle($0.sub) || isFilmSourceSubtitle($0.sub) ? $0 : nil }
    }

    /// `(with …)` 后面跟的**不是人**的头词。两类:
    ///  ①乐队编制/音频内容(strings / orchestra / intro / backing …)—— 那标的是
    ///    **另一份录音**(重录的管弦版之类),不是署名;
    ///  ②冠词与连接词(the / a / or / out …)—— 说明副题是个**词组**而不是署名,
    ///    典型 `(With or Without You)` / `(With A Little Help From My Friends)`,
    ///    剥掉会把两首**不同的歌**并成一首。
    /// 这份用户索引里 19 条 `(with …)` 的头词全是真人名,这张表**当下 0 命中**——
    /// 也就是加它零行为变化。加的理由是折叠键会**永久**写进索引文件,而这个库里就有
    /// Horace Silver / Paul Desmond / Johnny Griffin / Nancy Wilson 这批爵士,
    /// 「with strings」正是该品类的标准写法,哪天进库就是错合。
    /// 代价:`with The Weeknd` 会被 `the` 漏掉 —— 符合本文件一贯的「宁可漏合,不错合」。
    /// 引擎 lastfmcatalogkey.go 的 catalogNonCreditHeadWords 是同一张表(Go 测试读这里逐词对账)。
    static let nonCreditHeadWords: Set<String> = [
        "the", "a", "an", "no", "or", "out", "my", "your", "all",
        "strings", "string", "orchestra", "orchestral", "choir", "chorus", "band",
        "intro", "outro", "interlude", "dialogue", "commentary", "narration",
        "vocal", "vocals", "backing", "drums", "beat", "beats", "rain", "lyrics",
        "弦乐", "弦樂", "交响", "交響", "乐团", "樂團", "伴奏", "和声", "和聲", "前奏",
    ]

    /// 版本/发行标记词:这一段不是"译名"而是"另一份录音的标记"。刻意**不**收 feat/with ——
    /// 那是署名(目录学噪音),该收敛;这里收的是"不同录音"。
    /// 输入都已过 PlayCountFold.normalized(NFKC + ICU 繁简 + 小写),所以只列**简体**形。
    static let versionMarkerWords: Set<String> = [
        "live", "demo", "remix", "mix", "acoustic", "instrumental", "inst", "karaoke",
        "unplugged", "reprise", "edit", "version", "remaster", "remastered", "acappella",
        "alternate", "reimagined", "session", "sessions", "medley", "dub",
    ]

    /// 中文的版本词。中文没有空格、分不了词,所以另走一条判据:整串以「版」收尾
    /// (钢琴版/独唱版/live版/国语版/完整版),或整串就是这几个词。
    static let cjkVersionWords: Set<String> = ["现场", "演唱会", "纯音乐", "伴奏", "原唱"]

    /// 这个尾缀是不是**版本标记**。给分隔符归一用(见 PlayCountFold.canonicalizeVersionSuffix)。
    static func isVersionSuffix(_ sub: String) -> Bool {
        let t = sub.trimmingCharacters(in: .whitespaces)
        let squeezed = String(t.filter { !$0.isWhitespace })
        // 「…版」/「…版本」都是中文的 version。`版本` 单独判是因为它以「本」收尾,hasSuffix("版") 接不住。
        if squeezed.hasSuffix("版") || squeezed.hasSuffix("版本") { return true }
        if cjkVersionWords.contains(squeezed) { return true }
        return t.split(whereSeparator: { $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }
            .contains { versionMarkerWords.contains($0) }
    }

    /// 裸场次标记:这类尾缀说明"是个现场版",但不说明是哪一场。同一个歌手的 `X - Live` 和 `X (Live)` 可能是两场不同的演唱会,
    /// 一个歌手可以有四五张现场专辑,所以裸 `live` 是信息缺失,不是"内容相同即同一录音"。见 12 章 §7「写法孪生族合并」。
    ///
    /// 分隔符归一要跳过这一类:归一的立论是「分隔符不携带信息、副题内容才携带」,对 `(钢琴版)`/`(single version)`/
    /// `(Instrumental)` 成立(那种版本一首歌通常只有一个),对裸 `live` 不成立。代价是同一场演唱会被两种写法记的会继续分开算
    /// (漏合,安全方向);带场次信息的(`[Live 08]` / `- 15 Khalil Live in HK 2011`)照旧归一。
    static let ambiguousConcertMarkers: Set<String> = [
        "live", "现场", "现场版", "live版", "演唱会", "演唱会版", "演唱会现场",
    ]

    /// 方括号尾缀:`南音 [Live 08]` → ("南音", "Live 08")。
    /// 整段切出来给分隔符归一用;剥目录学噪音走 bracketNoiseSplit,那边只认其中两类。
    package static func bracketSuffixSplit(_ title: String) -> (base: String, sub: String)? {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard let last = t.last, last == "]" || last == "】" else { return nil }
        let body = t.dropLast()
        guard let open = body.lastIndex(where: { $0 == "[" || $0 == "【" }) else { return nil }
        let base = String(body[..<open]).trimmingCharacters(in: .whitespaces)
        let sub = String(body[body.index(after: open)...]).trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, !sub.isEmpty else { return nil }
        return (base, sub)
    }

    /// 破折号版本尾缀:`Bad - 2012 Remaster` → ("Bad", "2012 Remaster")。破折号两侧必须有空白:参考实现 export-lastfm-tracks.py
    /// 用的 `\s*[-–]\s*` 会把 `Anti-Remastered` 切成 `Anti`,这里不照抄。副题是不是噪音由 isCatalogNoiseSubtitle 判,这里只负责切。
    package static func dashSuffixSplit(_ title: String) -> (base: String, sub: String)? {
        let t = title.trimmingCharacters(in: .whitespaces)
        // 取最后一个分隔符。别写 `options: [.regularExpression, .backwards]`:Foundation 里这两个 option 同用时 .backwards
        // 不生效,返回的是第一个匹配(`苏州河 - 慕容雪 - Mandarin Version` 会被切成 base=`苏州河`)。
        var lastRange: Range<String.Index>?
        var from = t.startIndex
        while let hit = t.range(of: "\\s+[-\u{2013}\u{2014}]\\s+",
                                options: .regularExpression, range: from..<t.endIndex) {
            lastRange = hit
            from = hit.upperBound
        }
        guard let r = lastRange else { return nil }
        let base = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        let sub = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, !sub.isEmpty else { return nil }
        return (base, sub)
    }

    /// 歌名结尾的括号副题:`一口（The Day You Left Me）` → ("一口", "The Day You Left Me")。
    /// 开/闭括号不要求同风格配对 —— 目的只是切出副题,不是校验语法。
    package static func subtitleSplit(_ title: String) -> (base: String, sub: String)? {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard let last = t.last, last == "）" || last == ")" else { return nil }
        let body = t.dropLast()
        guard let openIdx = body.lastIndex(where: { $0 == "（" || $0 == "(" }) else { return nil }
        let base = String(body[..<openIdx]).trimmingCharacters(in: .whitespaces)
        let sub = String(body[body.index(after: openIdx)...]).trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, !sub.isEmpty else { return nil }
        return (base, sub)
    }

    static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    private static func fold(_ a: String, _ t: String) -> String {
        a.trimmingCharacters(in: .whitespaces).lowercased()
            + "|" + t.trimmingCharacters(in: .whitespaces).lowercased()
    }
}

/// 「第 N 次听」写法索引的折叠键。跟 PlayCountVariants(猜枚举)相反的思路:不猜写法,把用户自己历史上真实出现过的写法按
/// 这个键归到同一族,查次数时按族查。这个键要折掉见过的全部分裂维度:
///  - 全角/半角括号与全角空格(NFKC);
///  - 繁简 + 同折简体的字形变体(ICU Hant-Hans:麼/麽都折到么)+ 异体字(HanVariants:妳→你、嶽→岳,12 章决策 95);
///  - 空格有无(全部剥除)、大小写;
///  - 「CJK 段 + 空格 + 拉丁段」的双语拼接名(`月食 The Weeping Woman` 与 `月食`):恰好两段时取 CJK 段,对应导出脚本的 R1 规则。
/// 不折一般括号副题:`一口(The Day You Left Me)` 与 `一口` 不同键,括号常携带版本信息((Live)/(Remix)),折掉会把不同录音
/// 并成一首(沿用导出脚本的取舍)。唯一例外是目录学噪音:remaster 家族、客串署名家族、影视出处(`(From "Top Gun")`)都是
/// 同一份录音的目录学差异,折掉,判定见 PlayCountVariants.strippableSubtitle。
/// 只用于索引查询,不用于显示、不用于构造别处的 key。改了折叠语义要抬 foldVersion。
public enum PlayCountFold {
    /// 折叠规则版本。凡改动 key/foldTitle 的语义必须 +1:写法索引文件把这个数存在身上,加载时版本一致就直接采用
    /// 盘上的键(零计算),不一致才做一次性重折迁移(见 LastfmStatsService.loadTitleForms)。装过机的每个版本号都可能
    /// 已经落在用户盘上,所以每次改都要再 +1、不能复用,否则「版本相等直接采用盘上旧键、永不迁移」。
    ///
    /// `familyKey`/`canonicalArtist`/歌名别名表的改动不算在内,不用 +1:这个版本号只管 `key()`/`foldTitle()` 落进
    /// `titleForms` 索引的键要不要重折;`familyKey` 是派生索引 `primaryCreditFamilies` 的键,`loadTitleForms` 两条分支
    /// (版本相等/不等)都无条件调用 `rebuildPrimaryCreditFamilies`,每次启动都用当前 `familyKey` 重新分组。
    public static let foldVersion = 12

    /// key 的 memo:单次 key 要走 2 次 NFKC + 2 次 ICU 繁简
    /// transform(各自新建 CFMutableString),几十 µs 量级;而每次刷新最近记录都对同一批
    /// 行反复算。输入是有限集合(用户听过的写法),按原始串缓存。上锁而不是挂 @MainActor:
    /// 现有调用方都在主线程,但这个类型在 LyrimuseCore,不该替它锁死并发前提。
    /// 只增不清:一条 ~100 字节,进程生命周期内到不了需要淘汰的量级。
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var keyCache: [String: String] = [:]

    public static func key(artist: String, title: String) -> String {
        let raw = artist + "\u{1F}" + title
        cacheLock.lock()
        let hit = keyCache[raw]
        cacheLock.unlock()
        if let hit { return hit }
        let value = stripSpaces(normalized(artist)) + "|" + foldTitle(title)
        cacheLock.lock()
        keyCache[raw] = value
        cacheLock.unlock()
        return value
    }

    /// 查「写法族」用的键:歌手先归合唱首位(mergeArtist),再把罗马字写法折到中文本名(canonicalArtist,本机推断的歌手别名表);
    /// 歌名走 foldTitle,另外查歌名别名(本机推断表)把歌名维度的罗马字/译名也折到中文本名。
    ///
    /// 三个调用点必须完全用这一个函数(LastfmStatsService 的 insertForm / playCountSiblings、LastfmStatsSection 的 recentRuns),
    /// 不能各自拼 `key(artist: mergeArtist(...), title:)`:任一处漏改就会出现「取数用的是合并总数、减法用的是另一套键」这种
    /// 自相矛盾(「第 15 次听」下面紧跟「第 21 次听」)。
    ///
    /// 只作用在派生索引 primaryCreditFamilies 的键上,不改 PlayCountFold.key 本身的歌手口径:那个键是整本统计账的身份,
    /// 这里要的只是「查族时多看一眼隔壁桶」。
    /// 最后再查两层:实体别名表(同一个歌曲实体的写法并成一族,18 章决策 9)、上送写法别名表(智能档上送的写法并回本机写法
    /// 那一族,12 章决策 73)。
    public static func familyKey(artist: String, title: String) -> String {
        let base = baseFamilyKey(artist: artist, title: title)
        let entity = lookupEntityFamilyAlias(base) ?? base
        return lookupScrobbleRewriteAlias(entity) ?? entity
    }

    /// familyKey 去掉实体那一层:只按合唱归首位、歌手别名表、歌名别名表折。实体别名表的键就是它。
    /// 撤出表(setAliasWithdrawals)里有这条写法的原始族键时,不套两张别名表,直接给撤出后的族键。
    public static func baseFamilyKey(artist: String, title: String) -> String {
        if let withdrawn = lookupAliasWithdrawal(artist: artist, title: title) { return withdrawn }
        let canonArtist = canonicalArtist(artist)
        let artistKey = canonicalArtistKey(canonArtist)
        let foldedTitle = foldTitle(title)
        let canonTitle = lookupLocalTitleAlias(artistKey: artistKey, foldedTitle: foldedTitle) ?? title
        return key(artist: canonArtist, title: canonTitle)
    }

    /// 同 baseFamilyKey,歌手、歌名两张表和撤出表由参数给(刚推出来、还没灌进全局的;推实体别名表时用)。两个版本必须
    /// 同一把尺子,selftest 拿同一份表核对。
    public static func baseFamilyKey(artist: String, title: String, artists: [String: String],
                                     titles: [String: [String: String]], withdrawals: [String: String] = [:]) -> String {
        if !withdrawals.isEmpty, let withdrawn = withdrawals[plainFamilyKey(artist: artist, title: title)] { return withdrawn }
        let canonArtist = canonicalArtist(artist, table: artists)
        let artistKey = artistKey(canonicalArtist(canonArtist, table: artists))
        let canonTitle = titles[artistKey]?[foldTitle(title)] ?? title
        return key(artist: canonArtist, title: canonTitle)
    }

    private static func canonicalArtist(_ artist: String, table: [String: String]) -> String {
        let fold = artistFold(artist)
        return table[fold.key] ?? fold.primary
    }

    /// 不套歌手、歌名两张别名表的族键(只归合唱首位、走 key 的折叠),等于两张表都给空表时的 baseFamilyKey。撤出表的键是它。
    public static func plainFamilyKey(artist: String, title: String) -> String {
        key(artist: artistFold(artist).primary, title: title)
    }

    /// 专辑榜判同一张专辑的键:歌手跟 familyKey 同一把尺子(合唱归首位、罗马字艺名折到中文本名),专辑名走 foldTitle
    /// (繁简、全半角、空格与大小写、再版 / feat. / 影视出处这类目录学噪音、中英双语拼接名取中文段)。不查歌名别名表:那张表的证据
    /// (同一个歌曲 id、同一份歌词)说的是歌,不是专辑。Deluxe、周年纪念这类加料版本不并,跟歌名一样只折
    /// strippableSubtitle 认的那几类。见 12 章决策 28。
    public static func albumFamilyKey(artist: String, album: String) -> String {
        key(artist: canonicalArtist(artist), title: album)
    }

    /// `familyKey` 拼外层键那一步单独拎出来 —— 歌名别名推断(EnrichTitleAliases.derive)按「同一个歌手」分桶,
    /// 得用**跟 familyKey 完全同一把尺子**算歌手键,不能自己另写一遍归一逻辑(两处稍有出入就会出现
    /// "别名表写的键,familyKey 查的时候对不上"的静默失效)。
    /// 参数接受原始歌手写法即可(内部会先 canonicalArtist),不要求调用方先归一。
    public static func canonicalArtistKey(_ artist: String) -> String {
        artistKey(canonicalArtist(artist))
    }

    /// 一个歌名折叠键里完全不含汉字/假名 —— 判定"这是候选的罗马字/译名写法,值得去
    /// 找它的中文对应"的信号。复用 LyricsSyncEngine 里给歌词抬头分段判定用的
    /// `CharacterSet.hanLike`(汉字 + 假名),不新造一套字符集判断。
    public static func hasNoHanLikeChars(_ s: String) -> Bool {
        !s.unicodeScalars.contains { CharacterSet.hanLike.contains($0) }
    }

    /// 合唱归首位 + 歌手写法归并(罗马字艺名 / 乐队别名 → 本机数据里的代表写法)。查不到就原样返回(交给 key() 去做常规归一)。
    ///
    /// 不加手写表:查的是 App 启动/enrich 缓存变化时由 `LocalArtistAliases.derive` 从本机数据推出来、经 `setLocalArtistAliases`
    /// 灌进来的表(证据:引擎的 MusicBrainz 缓存 + 两种写法名下曲目共享 ≥ 2 个歌曲 id,详见那个文件的头注)。Last.fm 上同名多人、
    /// 大杂烩实体的歌手名靠那边两道闸挡:MusicBrainz 别名去空格后短于 3 个字符不用、共享 id 单个不算。
    public static func canonicalArtist(_ artist: String) -> String {
        let fold = artistFold(artist)
        return lookupLocalArtistAlias(fold.key) ?? fold.primary
    }

    /// 歌手写法查别名表之前那一段:合唱归首位后的写法,和拿它查表用的键。
    public struct ArtistFold: Equatable, Sendable {
        public let primary: String
        public let key: String
    }

    /// `artistFold`、`artistKey` 的结果按原串记住:两个都是纯函数(合唱归首位、NFKC、繁简、小写、去空格),跟别名表无关,
    /// 别名表换了不用清;查表那一步每次现查,换表当场生效。最近记录每次刷新都要对整页的歌手各折几遍,大头是繁简变换。
    /// 上限同 `foldMemo`。见 12 章决策 105。
    public static let artistFoldMemo = BoundedMemo<ArtistFold>(limit: 20_000)
    public static let artistKeyMemo = BoundedMemo<String>(limit: 20_000)

    public static func artistFold(_ artist: String) -> ArtistFold {
        artistFoldMemo.value(for: artist) { raw in
            let primary = ArtistCredit.mergeArtist(raw)
            return ArtistFold(primary: primary, key: stripSpaces(normalized(primary)))
        }
    }

    /// 歌手写法 → 别名表与歌名别名表外层用的键(`stripSpaces(normalized(写法))`),不查别名表。
    package static func artistKey(_ artist: String) -> String {
        artistKeyMemo.value(for: artist) { stripSpaces(normalized($0)) }
    }

    private static let artistLock = NSLock()
    nonisolated(unsafe) private static var localArtistAliases: [String: String] = [:]

    /// 灌入 `LocalArtistAliases.derive` 的结果:`stripSpaces(normalized(mergeArtist(写法))) → 代表写法`。
    public static func setLocalArtistAliases(_ table: [String: String]) {
        artistLock.lock()
        localArtistAliases = table
        artistLock.unlock()
        bumpAliasRevision()
    }

    private static let revisionLock = NSLock()
    nonisolated(unsafe) private static var aliasRevisionValue = 0

    /// 五张别名表(歌手、歌名、撤出、实体、上送写法)任一张换过就加一。按 `familyKey` 算好、存起来的结果拿它判过没过期
    /// (`RecentListMemo`)。表先换、再加一:读到新号时表已经是新的。
    public static var aliasRevision: Int {
        revisionLock.lock()
        defer { revisionLock.unlock() }
        return aliasRevisionValue
    }

    private static func bumpAliasRevision() {
        revisionLock.lock()
        aliasRevisionValue &+= 1
        revisionLock.unlock()
    }

    private static func lookupLocalArtistAlias(_ key: String) -> String? {
        artistLock.lock()
        let value = localArtistAliases[key]
        artistLock.unlock()
        return value
    }

    /// 歌名别名:从**本机 enrich 缓存**推出来的「英文/罗马字歌名 → 中文歌名」。
    ///
    /// 证据是引擎替每首播过的歌做过的检索:两种写法各自落到同一个网易云 / QQ 的歌曲 id,或者带着同一个 ISRC,
    /// 或者时长和歌词都对得上(EnrichTitleAliases.derive,纯函数,selftest 钉住),零网络、零新请求,
    /// App 侧 enrich 缓存一变就重算。结构:外层键 = `canonicalArtistKey`,内层键 = `foldTitle`,值 = 中文歌名原始写法。
    private static let localLock = NSLock()
    nonisolated(unsafe) private static var localTitleAliasesByArtist: [String: [String: String]] = [:]

    public static func setLocalTitleAliases(_ table: [String: [String: String]]) {
        localLock.lock()
        localTitleAliasesByArtist = table
        localLock.unlock()
        bumpAliasRevision()
    }

    private static let entityLock = NSLock()
    nonisolated(unsafe) private static var entityFamilyAliases: [String: String] = [:]

    /// 灌入 `SongEntityFamilies.derive` 的结果:族键(baseFamilyKey)→ 代表族键。开关关着时灌空表。
    public static func setEntityFamilyAliases(_ table: [String: String]) {
        entityLock.lock()
        entityFamilyAliases = table
        entityLock.unlock()
        bumpAliasRevision()
    }

    private static let withdrawalLock = NSLock()
    nonisolated(unsafe) private static var aliasWithdrawals: [String: String] = [:]

    /// 灌入 `SongEntityFamilies.withdrawals` 的结果:原始族键(plainFamilyKey)→ 撤出后的族键。开关关着时灌空表。
    public static func setAliasWithdrawals(_ table: [String: String]) {
        withdrawalLock.lock()
        aliasWithdrawals = table
        withdrawalLock.unlock()
        bumpAliasRevision()
    }

    private static func lookupAliasWithdrawal(artist: String, title: String) -> String? {
        withdrawalLock.lock()
        let table = aliasWithdrawals
        withdrawalLock.unlock()
        guard !table.isEmpty else { return nil }
        return table[plainFamilyKey(artist: artist, title: title)]
    }

    private static func lookupEntityFamilyAlias(_ key: String) -> String? {
        entityLock.lock()
        let value = entityFamilyAliases[key]
        entityLock.unlock()
        return value
    }

    private static let rewriteLock = NSLock()
    nonisolated(unsafe) private static var scrobbleRewriteAliases: [String: String] = [:]

    /// 灌入 `ScrobbleRewriteFamilies.derive` 的结果:到实体那一层为止的族键 → 代表族键。开关关着时灌空表。
    public static func setScrobbleRewriteAliases(_ table: [String: String]) {
        rewriteLock.lock()
        scrobbleRewriteAliases = table
        rewriteLock.unlock()
        bumpAliasRevision()
    }

    private static func lookupScrobbleRewriteAlias(_ key: String) -> String? {
        rewriteLock.lock()
        let value = scrobbleRewriteAliases[key]
        rewriteLock.unlock()
        return value
    }

    private static func lookupLocalTitleAlias(artistKey: String, foldedTitle: String) -> String? {
        localLock.lock()
        let value = localTitleAliasesByArtist[artistKey]?[foldedTitle]
        localLock.unlock()
        return value
    }

    /// foldTitle 的结果按原串记住:它是纯函数(只看输入,词表和繁简变换都是固定的),一次约 20 微秒,大头是繁简变换;
    /// 别名表(EnrichTitleAliases.derive)每算一轮要把全库歌名折好几遍,收听统计也反复折同一批歌名。上限要大过全库的歌名
    /// 写法数(三万首的库约两万八千种):小于它的话每一轮都装满清空,等于没记。见 15 章决策 27、12 章决策 233。
    public static let foldMemo = BoundedMemo<String>(limit: 60_000)

    public static func foldTitle(_ title: String) -> String {
        foldMemo.value(for: title, compute: computeFoldTitle)
    }

    private static func computeFoldTitle(_ title: String) -> String {
        let n = normalized(title)
        let stripped = stripCatalogNoise(n)
        // 中文歌名的 Live/Demo 版不能被 R1 当译名收进录音室版(`流沙 - Live` 不是 `流沙`):英文歌名的 `Melody - Live` 不含
        // CJK 段、本来就进不了 R1,两边要一致,也跟 isCatalogNoiseSubtitle 里「Live/Remix/Acoustic 照旧分开」一致。见 12 章 §7。
        //
        // 两步分工别搞反:
        // ① canonicalizeVersionSuffix 干绝大部分活:尾缀是版本标记时归一成括号形,而 R1 见括号就 bail,所有「尾缀型」版本词
        //    自然被挡住。
        // ② collapseBilingualGuardingVersionMarkers 对原串也生效,承重的是版本词不在尾缀位置、切不出来的形态
        //    (`Something Stupid [Live 08] featuring 薛凱琪`,方括号在中间)。别因为它只钉着一条断言就删掉:那一条是把一整首歌
        //    折成人名的硬错。
        // 归一之后要再剥一次目录学噪音:归一会把方括号里的内容翻成括号形,而 stripCatalogNoise 只认括号,少了这一步
        // `一口 [Remastered 2014]` 会从 `一口` 拆出去。
        let canon = stripCatalogNoise(canonicalizeVersionSuffix(stripped))
        return stripSpaces(collapseBilingualGuardingVersionMarkers(canon))
    }

    /// 尾缀是版本标记时,把它的分隔符归一成半角括号:分隔符不携带信息,副题内容才携带(`沙滩 (钢琴版)` 与 `沙灘 - 鋼琴版`
    /// 是同一族)。要跟 R1 的版本标记守卫一起用:只有守卫的话,破折号形态的版本尾缀从本尊拆出来后又会跟括号形态各成一族。
    /// 裸场次标记不归一,见 ambiguousConcertMarkers。
    ///
    /// 只对版本尾缀归一:`月食 - The Weeping Woman` 这种译名尾缀要留给 R1 收敛到 `月食`,一并归一会把它们拆开。判定见
    /// PlayCountVariants.isVersionSuffix。切法按「圆括号 → 方括号 → 破折号」顺序试,命中即止,只归一最外层那一个尾缀。
    package static func canonicalizeVersionSuffix(_ s: String) -> String {
        let splits = [PlayCountVariants.subtitleSplit,
                      PlayCountVariants.bracketSuffixSplit,
                      PlayCountVariants.dashSuffixSplit]
        for split in splits {
            guard let (base, sub) = split(s), PlayCountVariants.isVersionSuffix(sub) else { continue }
            // 裸场次标记不归一 —— 它不说明是哪一场,归一会把两场不同的演唱会并成一首。
            // 判据与理由见 PlayCountVariants.ambiguousConcertMarkers。
            let squeezed = String(sub.filter { !$0.isWhitespace }).lowercased()
            if PlayCountVariants.ambiguousConcertMarkers.contains(squeezed) { return s }
            return base + "(" + sub + ")"
        }
        return s
    }

    /// 带版本标记守卫的 R1:任一拉丁词命中标记表就整串不动(宁可漏合)。
    /// 按词比对而不是子串 —— 否则《寂寞的季節 Lonely Season》里的 "season" 之类
    /// 会连带误伤;词两端的标点先剥掉(`[live` / `2009]` 这种方括号残片要能对上)。
    static func collapseBilingualGuardingVersionMarkers(_ s: String) -> String {
        let words = s.split(whereSeparator: { $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }
        if words.contains(where: isVersionToken) { return s }
        return collapseBilingual(s)
    }

    /// 单个词是不是版本标记。除了词表,还认「以 版 / 版本 收尾」:中文没有空格,`Live版` / `现场版` / `国语版` 是一个词,
    /// 词表接不住。裸场次标记不归一,`All Night - Live版` 会走 R1,R1 的「CJK 全在后缀」分支会把整首歌折成 `live版`、
    /// 把不同的歌焊成一族,这道判据是唯一防线。
    static func isVersionToken(_ w: String) -> Bool {
        if PlayCountVariants.versionMarkerWords.contains(w) { return true }
        return w.hasSuffix("版") || w.hasSuffix("版本")
    }

    /// 循环剥掉结尾的目录学噪音副题(可能叠多层:`x (feat. y) (remastered 2014)`)。
    /// 输入已经 normalized(NFKC+小写),括号必为半角。放在 collapseBilingual 之前:
    /// 剥掉副题后「CJK 段 + 拉丁段」的双语拼接名才有机会走 R1 收敛。
    package static func stripCatalogNoise(_ s: String) -> String {
        var t = s
        // 括号副题与破折号尾缀**交替**循环 —— 单独跑两遍的话
        // `X - 2012 Remaster (feat. Y)` 只掉一层。
        while true {
            if let (base, sub) = PlayCountVariants.subtitleSplit(t) ?? PlayCountVariants.bracketNoiseSplit(t),
               PlayCountVariants.strippableSubtitle(base: base, sub: sub) {
                t = trimTrailingJoiners(base); continue
            }
            if let (base, sub) = PlayCountVariants.dashSuffixSplit(t),
               PlayCountVariants.strippableSubtitle(base: base, sub: sub) {
                t = trimTrailingJoiners(base); continue
            }
            break
        }
        return t
    }

    /// 剥完之后本尊尾巴上可能还挂着连接符(`X - 2012 Remaster (feat. Y)` 剥两层后是 `X -`)。
    /// 不能指望 collapseBilingual 碰巧擦干净 —— 它见空格分词,`x -` 会原样留着那个横杠。
    private static func trimTrailingJoiners(_ s: String) -> String {
        var t = s
        while let last = t.last,
              last.isWhitespace || "-\u{2013}\u{2014}:,\u{3001}".contains(last) {
            t.removeLast()
        }
        return t
    }

    /// 去掉看不见的格式字符(stripInvisible) → NFKC(全角→半角) → 繁简(ICU)并归一异体字(HanScript.foldedSimplified) → 小写。
    /// 模块内可见:PlayCountFoldExplainer 要沿这条流水线逐级比对给出「为什么并进来」,
    /// 必须用同一个函数而不是再写一遍归一。
    package static func normalized(_ s: String) -> String {
        let nfkc = stripInvisible(s).precomposedStringWithCompatibilityMapping
        return HanScript.foldedSimplified(nfkc).lowercased()
    }

    /// R1:恰好「CJK 段 + 拉丁段」(顺序不限、以空格分界、不含括号)的双语拼接名
    /// → 取 CJK 段。含括号或段落交错的不动 —— 宁可漏合,不错合。
    static func collapseBilingual(_ s: String) -> String {
        guard !s.contains("("), !s.contains(")") else { return s }
        let t = s.trimmingCharacters(in: .whitespaces)
        let tokens = t.split(separator: " ").map(String.init)
        guard tokens.count >= 2 else { return t }
        let flags = tokens.map { PlayCountVariants.containsHan($0) }
        guard flags.contains(true), flags.contains(false) else { return t }
        // 拉丁段只有编号(`回家之路 II`)的不是译名,折掉会把第一首、第二首并成一首。
        let latin = zip(tokens, flags).filter { !$0.1 }.map(\.0)
        if latin.allSatisfy({ $0.range(of: "^(?:[0-9]+|[ivxIVX]+)$", options: .regularExpression) != nil }) { return t }
        // CJK 全在前缀:后面全是拉丁
        if flags[0], let cut = flags.firstIndex(of: false), !flags[cut...].contains(true) {
            let han = tokens[..<cut].joined()
            if han.count >= 2 { return han }
        }
        // CJK 全在后缀:前面全是拉丁
        if !flags[0], let cut = flags.firstIndex(of: true), !flags[cut...].contains(false) {
            let han = tokens[cut...].joined()
            if han.count >= 2 { return han }
        }
        return t
    }

    /// 去掉看不见的格式字符(Unicode 一般类别 Cf:零宽空格、U+2060 字连接符、BOM、方向标记……),只差这些的两种写法
    /// 算同一种(12 章决策 76)。按码点去,别按 Character 过滤:零宽连接符、零宽非连接符粘在前一个字形簇里,按簇去不掉。
    /// 模块内可见,理由同 normalized。
    package static func stripInvisible(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.properties.generalCategory == .format }) else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format }))
    }

    /// 模块内可见,理由同 normalized。
    package static func stripSpaces(_ s: String) -> String {
        String(s.filter { !$0.isWhitespace })
    }
}
