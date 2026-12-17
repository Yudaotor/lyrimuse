import Foundation
import LyrimuseCoreBase

/// 从整份歌词里挑「摆得出来的一句话」——停播页 hero 下面那条静默字幕带用。
///
/// **不能直接拿单行 LRC 当一句话**(现象是:「经常只显示半句,没有什么含义」)。
/// 根因:LRC 的行是**打轴单位、不是句子单位** —— 一句完整的话经常被拆到两三行上
/// (`我们` / `都有难忘的回忆`),单独摆出任何一半都不成话。本机全库实测:31,492 行里
/// 8.7% 是 ≤5 字的短行、2.0% 以悬挂词结尾,这些单摆出来都是半句。
///
/// 所以这里不是「过滤单行」而是「先把碎片并回乐句,再挑」。整条链:
/// 1. 归一化空白、按时间排序 —— **必须排序**:一行带多个时间戳(副歌复用)时 `LRCParser`
///    会按**文件顺序**各生成一条,数组并不按时间有序,不排序行间时间差会算出负数,断句全乱;
/// 2. `LyricDuet.plan` 剥掉对唱标记(`男：`)并丢掉只有标记的行;
/// 3. `LyricsSyncEngine.creditLineDropDecisions` 挡署名/职员表(演唱者当豁免喂进去,
///    否则「每句都带标记」的对唱歌会被整首删空);
/// 4. 本文件自己的噪音闸:段落标记(`Rap2：`)、字符复读(`面面面面面`)、括号伴唱、
///    标点占多数的行、以及「歌名 - 歌手」这类被当正文存进来的抬头行;
/// 5. 丢掉**回声行**:后一行是前一行的子串/后缀(和声重复,实测会产出
///    `我记得你爱喝的饮料 / 的饮料` 这种);
/// 6. 并句:**只在这一行本身看起来没说完时**才去并下一行,阈值用**这首歌自己的行间隔
///    中位数**而不是写死的毫秒数 —— 本机实测中位数 2810ms、p25 1930ms,写死 3000ms 会把
///    一半的正常相邻行也并起来,那样整页永远是两三行的大段,原设计「一句短句」的克制就没了;
/// 7. 收尾再验一遍:还是以悬挂词结尾、或以附着成分(`的 / 了 / 着 / 吗`)开头的,整条弃用
///    ——候选池很大(本机 551 首筛出约 12,000 条),宁可少挑几条也不摆半句话。
public enum LyricQuotePicker {
    public struct Line: Sendable {
        public let timeMs: Int
        public let text: String
        public init(timeMs: Int, text: String) {
            self.timeMs = timeMs
            self.text = text
        }
    }

    /// - Parameters:
    ///   - charRange: 一条候选**合起来**的字数区间。下限挡「Oh」这类没有意义的短句,
    ///     上限挡摆出来会折成三四行、把版面撑坏的长句。
    ///   - maxLines: 一条候选最多并几行(保留原始换行,渲染时直接多行显示)。
    /// - Returns: 每条候选是 1...maxLines 行原文;拿不到任何合规候选时返回空数组,
    ///   调用方按「整块缺席」处理(宁可没有,也不摆半句)。
    public static func phrases(
        _ lines: [Line], trackTitle: String = "", trackArtist: String = "",
        charRange: ClosedRange<Int> = 8 ... 32, maxLines: Int = 3
    ) -> [[String]] {
        let ordered = cleaned(lines, trackTitle: trackTitle, trackArtist: trackArtist)
        guard !ordered.isEmpty else { return [] }

        // ⑥ 并句
        let threshold = mergeThresholdMs(ordered)
        var segments: [[String]] = []
        var current: [String] = []
        var currentChars = 0
        for (i, line) in ordered.enumerated() {
            current.append(line.text)
            currentChars += line.text.count
            let next: Line? = i + 1 < ordered.count ? ordered[i + 1] : nil
            guard let next else { break }
            let gap = next.timeMs - line.timeMs
            let wantsMore = needsContinuation(line.text, next: next.text)
            let canTake = gap <= threshold
                && current.count < maxLines
                && currentChars + next.text.count <= charRange.upperBound
            if !(wantsMore && canTake) {
                segments.append(current)
                current = []
                currentChars = 0
            }
        }
        if !current.isEmpty { segments.append(current) }

        // ⑦ 收尾复验 + 去重
        var seen = Set<String>()
        return segments.filter { seg in
            let joined = seg.joined()
            guard charRange.contains(joined.count),
                  let first = seg.first, let last = seg.last,
                  !danglesAtEnd(last), !opensWithEnclitic(first),
                  hasEnoughWords(seg, joined: joined),
                  seen.insert(joined).inserted
            else { return false }
            return true
        }
    }

    /// 清洗链 ①~⑤:归一化排序、剥对唱标记、挡署名、噪音闸、丢回声行。`phrases` 和 `passages` 共用这一份。
    static func cleaned(_ lines: [Line], trackTitle: String, trackArtist: String) -> [Line] {
        // ① 归一化 + 排序
        var ordered = lines
            .map { Line(timeMs: $0.timeMs, text: collapseWhitespace($0.text)) }
            .filter { !$0.text.isEmpty }
            .sorted { $0.timeMs < $1.timeMs }
        guard !ordered.isEmpty else { return [] }

        // ② 对唱标记:剥掉行首标记,丢掉只有标记的行
        let duet = LyricDuet.plan(lineTexts: ordered.map(\.text))
        if duet.texts.count == ordered.count, duet.dropped.count == ordered.count {
            var kept: [Line] = []
            for (i, line) in ordered.enumerated() where !duet.dropped[i] {
                let stripped = collapseWhitespace(duet.texts[i])
                if !stripped.isEmpty { kept.append(Line(timeMs: line.timeMs, text: stripped)) }
            }
            ordered = kept
        }
        guard !ordered.isEmpty else { return [] }

        // ③ 署名/职员表(引擎那份 public 的整份闸门,不在这里另抄一套正则)
        let texts = ordered.map(\.text)
        let drop = LyricsSyncEngine.creditLineDropDecisions(
            texts, trackTitle: trackTitle, trackArtist: trackArtist,
            speakerExemptions: LyricDuet.speakers(in: texts))
        if drop.count == ordered.count {
            ordered = zip(ordered, drop).compactMap { $0.1 ? nil : $0.0 }
        }

        // ④ 自己的噪音闸
        ordered = ordered.filter { !isNoise($0.text, trackTitle: trackTitle, trackArtist: trackArtist) }

        // ⑤ 回声行
        var deduped: [Line] = []
        for line in ordered {
            if let prev = deduped.last?.text, line.text.count <= prev.count,
               prev.contains(line.text) {
                continue
            }
            deduped.append(line)
        }
        return deduped
    }

    // MARK: - 按段挑(宽窗停播页唱片卡)

    /// 一段歌词:2~4 行原文,可带逐行对应的译文。
    public struct Passage: Equatable, Sendable {
        public let lines: [String]
        /// 跟 `lines` 一一对应;段里有一行配不上译文就整段不带(半段译文会错位)。
        public let translation: [String]?
        /// 矮窗只摆前几行(1~2):摆到这里不是半句。0 = 前两行里找不到能停的地方。
        public let shortCount: Int

        public init(lines: [String], translation: [String]?, shortCount: Int) {
            self.lines = lines
            self.translation = translation
            self.shortCount = shortCount
        }
    }

    /// 只摆前几行的那几档用哪一段:从 `start` 起往后轮,先找能停在两行的段,再找能停在一行的;都没有就是 `start` 那段。
    public static func compactIndex(_ passages: [Passage], from start: Int) -> Int {
        guard !passages.isEmpty else { return 0 }
        let base = ((start % passages.count) + passages.count) % passages.count
        let order = (0 ..< passages.count).map { (base + $0) % passages.count }
        return order.first { passages[$0].shortCount == 2 } ?? order.first { passages[$0].shortCount > 0 } ?? base
    }

    /// 从整份歌词里切出「一段」——宽窗停播页唱片卡用,比 `phrases` 的一句话长。
    ///
    /// 走同一条清洗链,再按空档分节:相邻两行隔得比两倍并句阈值还久(间奏、换段)就断开。一节超过 `maxLines`
    /// 时在节内找切点:先要切点前那行说完了(`runsOn`),再要两边各至少 2 行,再选空档最大的,最后取两边最匀的。
    /// 每段里重复的行只留第一次(副歌「A / B / A / B」收成「A / B」),整段文字一样的只留一段。
    /// 段首那行接着上一行的下半句时从后面第一处说完的地方起;段尾停不住、或总宽超过 `widthCap` 时往回收到
    /// 最近一处说完的地方。单行太长(`lineWidthCap`,中日韩字算 2)的不进段、当作断点。
    /// 能切出 2 行以上的段时只给这些段,一段都没有才退回单行段。
    ///
    /// - Parameter translation: 译文行(`lyrics_tr` 的解析结果),按**精确起点**跟原文配对
    ///   (引擎写译文时每行起点照抄原文那一行,同 `LyricsSyncEngine.pairedSecondary`)。
    public static func passages(
        _ lines: [Line], translation: [Line] = [], trackTitle: String = "", trackArtist: String = "",
        maxLines: Int = 4, lineWidthCap: Int = 72, widthCap: Int = 150
    ) -> [Passage] {
        let ordered = cleaned(lines, trackTitle: trackTitle, trackArtist: trackArtist)
        guard !ordered.isEmpty else { return [] }
        let stanzaGap = mergeThresholdMs(ordered) * 2

        var stanzas: [[Line]] = []
        var current: [Line] = []
        for line in ordered {
            if displayWidth(line.text) > lineWidthCap {
                if !current.isEmpty { stanzas.append(current) }
                current = []
                continue
            }
            if let prev = current.last, line.timeMs - prev.timeMs > stanzaGap {
                stanzas.append(current)
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty { stanzas.append(current) }

        // 全曲拉丁行几乎都大写起头时,小写起头的行是上一行的下半句
        let heads = ordered.compactMap(\.text.first).filter { $0.isASCII && $0.isLetter }
        let capitalized = heads.count >= 8 && heads.filter(\.isUppercase).count * 100 >= heads.count * 85

        let speakers = LyricDuet.speakers(in: lines.map(\.text))
        var trByTime: [Int: String] = [:]
        for line in translation.sorted(by: { $0.timeMs < $1.timeMs }) where trByTime[line.timeMs] == nil {
            let text = collapseWhitespace(LyricDuet.strippingKnownLabel(line.text, speakers: speakers))
            if !text.isEmpty { trByTime[line.timeMs] = text }
        }

        var out: [Passage] = []
        var seen = Set<String>()
        for stanza in stanzas {
            for chunk in split(stanza[...], maxLines: maxLines, capitalized: capitalized) {
                let preceding = chunk.startIndex > stanza.startIndex ? stanza[chunk.startIndex - 1].text : nil
                let following = stanza.indices.contains(chunk.endIndex) ? stanza[chunk.endIndex].text : nil
                guard let p = passage(Array(chunk), preceding: preceding, following: following, widthCap: widthCap,
                                      trByTime: trByTime, capitalized: capitalized),
                      seen.insert(p.lines.joined(separator: "\n").lowercased()).inserted
                else { continue }
                out.append(p)
            }
        }
        let multi = out.filter { $0.lines.count >= 2 }
        return multi.isEmpty ? out : multi
    }

    /// 一节超过 `maxLines` 行时递归二分,切点规则见 `passages`。
    private static func split(_ s: ArraySlice<Line>, maxLines: Int, capitalized: Bool) -> [ArraySlice<Line>] {
        guard s.count > maxLines else { return [s] }
        var best = s.startIndex + 1
        var bestKey: (Int, Int, Int, Int)?
        for k in s.startIndex + 1 ..< s.endIndex {
            let key = (runsOn(s[k - 1].text, into: s[k].text, capitalizedLines: capitalized) ? 0 : 1,
                       k - s.startIndex >= 2 && s.endIndex - k >= 2 ? 1 : 0,
                       s[k].timeMs - s[k - 1].timeMs, -abs((k - s.startIndex) - (s.endIndex - k)))
            if bestKey.map({ key > $0 }) ?? true {
                best = k
                bestKey = key
            }
        }
        return split(s[s.startIndex ..< best], maxLines: maxLines, capitalized: capitalized)
            + split(s[best ..< s.endIndex], maxLines: maxLines, capitalized: capitalized)
    }

    /// 一块切好的行 → 一段:去段内重复行、段首跳过接着上一句的行、段尾收到说完的地方(同时不超总宽)、收尾复验、配译文。
    /// 不成段时 nil。
    private static func passage(_ chunk: [Line], preceding: String?, following: String?, widthCap: Int,
                                trByTime: [Int: String], capitalized: Bool) -> Passage? {
        var lines: [Line] = []
        var keys = Set<String>()
        for line in chunk where keys.insert(line.text.lowercased()).inserted {
            lines.append(line)
        }
        var start = 0
        while start < lines.count,
              let prev = start == 0 ? preceding : Optional(lines[start - 1].text),
              runsOn(prev, into: lines[start].text, capitalizedLines: capitalized) {
            start += 1
        }
        lines.removeFirst(start)
        func endsClean(_ count: Int) -> Bool {
            !runsOn(lines[count - 1].text, into: count < lines.count ? lines[count].text : following,
                    capitalizedLines: capitalized)
        }
        var width = 0
        let fits = lines.map { width += displayWidth($0.text); return width <= widthCap }
        guard let count = (1 ... max(1, lines.count)).reversed().first(where: { $0 <= lines.count && fits[$0 - 1] && endsClean($0) })
        else { return nil }
        let shortCandidates = [2, 1].filter { $0 <= count && endsClean($0) }
        lines.removeLast(lines.count - count)
        let texts = lines.map(\.text)
        let joined = texts.joined()
        guard let first = texts.first, !opensWithEnclitic(first), joined.count >= 8,
              hasEnoughWords(texts, joined: joined)
        else { return nil }
        // 矮窗摆的前几行同样过整段那道字数 / 词数复验,过不了就退到 1 行,还不过就不摆这段。
        let shortCount = shortCandidates.first { n in
            let head = Array(texts.prefix(n))
            let headJoined = head.joined()
            return headJoined.count >= 8 && hasEnoughWords(head, joined: headJoined)
        } ?? 0

        var tr: [String]? = lines.map { trByTime[$0.timeMs] ?? "" }
        if tr?.contains(where: \.isEmpty) == true
            || zip(texts, tr ?? []).allSatisfy({ squeeze($0) == squeeze($1) }) {
            tr = nil
        }
        return Passage(lines: texts, translation: tr, shortCount: shortCount)
    }

    /// 排版宽度的粗估:中日韩字算 2,其余算 1。拉丁字母一行 19pt 衬线斜体约 40 个字符宽,中文 18pt 约 20 个字。
    static func displayWidth(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { acc, u in
            let wide = u.properties.isIdeographic || (0x3040 ... 0x30FF).contains(u.value)
                || (0xAC00 ... 0xD7AF).contains(u.value) || (0xFF00 ... 0xFFEF).contains(u.value)
            return acc + (wide ? 2 : 1)
        }
    }

    // MARK: - 判据

    /// 并句阈值:这首歌自己的行间隔中位数,兜底 1800ms。
    ///
    /// 为什么用中位数而不是写死的毫秒:慢歌一行 4 秒、快歌一行 1 秒,同一个绝对阈值对两者
    /// 一个太松一个太紧。>15s 的间隔(间奏/前后奏)不参与中位数,否则会被拉高。
    static func mergeThresholdMs(_ lines: [Line]) -> Int {
        var gaps: [Int] = []
        for i in 0 ..< max(0, lines.count - 1) {
            let g = lines[i + 1].timeMs - lines[i].timeMs
            if g > 0, g < 15_000 { gaps.append(g) }
        }
        guard !gaps.isEmpty else { return 2500 }
        gaps.sort()
        return max(1800, gaps[gaps.count / 2])
    }

    /// 这一行看起来「没说完」吗 —— 只有它为真才会去并下一行。
    static func needsContinuation(_ text: String, next: String) -> Bool {
        guard let last = text.last else { return false }
        // 已经有终止标点:相信标点,不再并
        if terminalPunctuation.contains(last) { return false }
        if text.count <= 5 { return true }
        if danglesAtEnd(text) { return true }
        // 下一行以附着成分开头 → 它是这一行的尾巴
        if let head = next.first, encliticHeads.contains(head) { return true }
        return false
    }

    /// 按段挑的断点判据:停在 `text`、后面接 `next`(同一节的下一行,nil = 节尾)是不是半句。
    ///
    /// `needsContinuation` 之外多看这些(按句挑不用,全库量化见 07 章决策 235):
    /// - 行尾:逗号 / 冒号 / 破折号(后面还有行时);英文 if / because / and I 这类;日文格助词、韩文宾格助词与连接词尾。
    /// - 英文:整行是前置从句(`englishSubordinators`);后一行以系动词起头而不是倒装问句
    ///   (`All I wanna say / Is that …`),以 that + 主语、to / of / than 起头;行尾是 say / realize 这类等从句的动词、
    ///   后一行以主语起头;全曲大写起头(`capitalizedLines`)时后一行小写起头。
    /// - 中文:整行是没有主句的从句(`如果你愿意`、`就算忙碌 或者累坏`);行尾「以为 / 觉得 / 发现」;
    ///   后一行以「才 / 都 / 却 / 便 / 就 / 也」起头(主语在上一行)。
    static func runsOn(_ text: String, into next: String?, capitalizedLines: Bool = false) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let last = t.last else { return false }
        if terminalPunctuation.contains(last) { return false }
        if danglesAtEnd(t) { return true }
        let words = latinWords(t)
        let latinHead = t.first.map { $0.isASCII && $0.isLetter } ?? false
        let latinTail = last.isASCII
        if latinTail, let w = words.last, passageTailWords.contains(w) { return true }
        if latinTail, words.suffix(2) == ["and", "i"], words.dropLast(2).last != "you" { return true }
        let core = String(t.reversed().drop { softBreaks.contains($0) || $0 == " " }.reversed())
        if kanaParticleTails.contains(where: { core.hasSuffix($0) }), !core.hasSuffix("こんにちは"), !core.hasSuffix("こんばんは") {
            return true
        }
        if hangulTails.contains(where: { core.hasSuffix($0) }), !core.hasSuffix("최고") { return true }
        guard let next = next?.trimmingCharacters(in: .whitespaces), let head = next.first else { return false }
        if needsContinuation(t, next: next) || softBreaks.contains(last) { return true }

        let clause = words.first.map { ["and", "but", "so", "or", "oh", "now"].contains($0) } == true ? words.dropFirst() : words[...]
        if latinHead, let w = clause.first, englishSubordinators.contains(w), clause.count > 1,
           !auxiliaries.contains(clause[clause.startIndex + 1]),
           !t.dropLast().contains(where: { softBreaks.contains($0) }), !clause.dropFirst(3).contains(where: nominatives.contains) {
            return true
        }
        if head.isASCII, head.isLetter {
            let nw = latinWords(next)
            let first = nw.first ?? ""
            let second = nw.count > 1 ? nw[1] : ""
            let thatClause = second == "that" && nw.count > 2 && clauseSubjects.contains(nw[2])
            if copulas.contains(first), !next.hasSuffix("?"), !questionSubjects.contains(second) || thatClause { return true }
            if first == "that", clauseSubjects.contains(second) { return true }
            if ["to", "of", "than", "whom", "whose"].contains(first) { return true }
            if capitalizedLines, head.isLowercase, first != "i" { return true }
            if latinTail, let w = words.last, clauseVerbs.contains(w), clauseSubjects.contains(first) || first == "i'm",
               !words.dropLast().suffix(3).contains(where: { whWords.contains($0) }) {
                return true
            }
        }
        if let sub = zhSubordinators.first(where: { t.hasPrefix($0) }),
           !zhMainMarkers.contains(where: { t.dropFirst(sub.count).contains($0) }) {
            return true
        }
        if zhClauseVerbTails.contains(where: { core.hasSuffix($0) }) { return true }
        if zhPredicateHeads.contains(head), !["就算", "就像", "也许", "也許"].contains(where: { next.hasPrefix($0) }) { return true }
        return false
    }

    /// 拉丁字母的词,小写、去掉两头的撇号(`'Cause` → `cause`);中日韩字当分隔。
    static func latinWords(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) && $0 != "'" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    private static let softBreaks: Set<Character> = [",", "，", "、", ":", "：", "-", "–", "—"]
    /// `danglingTailWords` 之外按段挑才查的行尾词(从句引导词、缩写的主语 + 系动词)。不收 though / from / I:能结句。
    private static let passageTailWords: Set<String> = [
        "if", "because", "cause", "although", "unless", "whether", "whose", "nor", "into", "onto",
        "i'm", "you're", "we're", "they're", "every",
    ]
    /// 整行以它起头(前面可以有 and / but / so)、行里没有逗号、从它数第四个词起没有再出现主格代词
    /// (`If I can't be your lover I don't …` 主句在同一行)= 前置从句,主句在下一行(`If they say why / Tell them …`)。
    /// 不收 because / 'cause:多是后置的。
    private static let englishSubordinators: Set<String> = ["if", "when", "though", "although", "while", "until", "til", "till", "unless", "whenever"]
    private static let nominatives: Set<String> = [
        "i", "you", "we", "they", "he", "she", "i'm", "you're", "we're", "they're", "he's", "she's",
        "i'll", "you'll", "we'll", "they'll", "i'd", "you'd",
    ]
    /// 从句引导词后面紧跟助动词 = 疑问句(`When will I see you again`)。
    private static let auxiliaries: Set<String> = [
        "will", "would", "can", "could", "do", "does", "did", "is", "are", "was", "were", "have", "has", "should", "shall",
    ]
    private static let copulas: Set<String> = ["is", "are", "was", "were"]
    /// 系动词后面紧跟这些 = 倒装问句(`Was I what you wanted`、`Is that love`),不是上一行的下半句。
    private static let questionSubjects: Set<String> = ["i", "you", "u", "he", "she", "it", "we", "they", "there", "this", "that"]
    private static let clauseSubjects: Set<String> = [
        "i", "you", "u", "he", "she", "we", "they", "it", "there", "the", "my", "your", "this", "nobody", "everybody",
        "everyone", "everything", "nothing", "someone", "somebody", "something", "all", "you're", "it's", "there's",
        "we're", "they're", "she's", "he's",
    ]
    /// 后面等一个从句的动词。不收 know / tell / see:`I don't know` `I can't tell` 常单独结句。
    private static let clauseVerbs: Set<String> = [
        "say", "says", "said", "saying", "think", "thought", "realize", "realise", "believe", "hope", "wish",
        "swear", "guess", "pray", "promise",
    ]
    /// 行尾的 say / think 前面三个词以内有疑问词 / 关系词时,宾语已经有了(`what I say`、`the things that I said`)。
    private static let whWords: Set<String> = ["what", "how", "where", "when", "why", "who", "whatever", "that"]
    private static let kanaParticleTails = ["を", "が", "へ", "は"]
    private static let hangulTails = ["을", "를", "에게", "는데", "지만", "고"]
    /// 从句引导词。整行以它起头、行里又没有主句的标记(`zhMainMarkers`)= 这句话的主句在下一行。
    private static let zhSubordinators = [
        "如果", "假如", "要是", "倘若", "若是", "就算", "即使", "哪怕", "虽然", "雖然", "因为", "因為", "只要", "除非",
        "等到", "直到", "每当", "每當", "当我", "当你", "当他", "当她", "當我", "當你",
    ]
    private static let zhMainMarkers = ["也", "还", "還", "却", "卻", "但", "可", "所以", "仍", "依然", "都", "就", "才", "便", "又"]
    private static let zhClauseVerbTails = ["以为", "以為", "觉得", "覺得", "发现", "發現", "听说", "聽說", "告诉我", "告訴我", "告诉你", "告訴你"]
    /// 后一行以这些副词起头、前面没有主语 = 主语在上一行。不收「还」(`还记得` 常起新句)。
    private static let zhPredicateHeads: Set<Character> = ["才", "都", "却", "卻", "便", "就", "也"]

    private static let terminalPunctuation: Set<Character> = [
        "。", "！", "？", "!", "?", "…", "；", ";",
    ]

    /// 句尾悬挂:以这些字结尾说明后面还有话。
    /// 刻意**不含** `了 / 着 / 过 / 吗 / 呢 / 吧` —— 那些是句末语气/体标记,结尾很正常。
    private static let danglingTailChars: Set<Character> = [
        "的", "地", "和", "跟", "与", "及", "而", "但", "却", "把", "被", "让", "使",
        "向", "往", "从", "对", "给", "比", "像", "为", "在", "是", "有", "没", "无",
        "要", "想", "会", "能", "可", "就", "才", "也", "还", "更", "又", "很", "太",
        "最", "这", "那", "哪", "如", "若", "因", "所", "将", "由", "于", "被",
    ]

    /// 英文句尾悬挂词。刻意**不含** can / will / do / go —— 它们结句很正常
    /// (「Yes I can」「Let it go」),放进来会杀掉正常歌词。
    private static let danglingTailWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "of", "to", "in", "on", "at", "for",
        "with", "my", "your", "our", "his", "her", "its", "their", "is", "are",
        "was", "were", "be", "been", "so", "that", "this", "then", "than", "as",
        "does", "did", "would", "could", "should", "must", "gonna", "wanna", "gotta",
    ]

    /// 拉丁文本的字数下限要单独把关:8 个字符对中文是三四个词,对英文只有两个单词
    /// (实测抽样命中过「Come true」),摆出来同样没有意义。判据是「拉丁字母占多数」时
    /// 至少要有 3 个词 —— 用词数而不是再抬字符下限,免得把 CJK 的短句一起收紧。
    static func hasEnoughWords(_ seg: [String], joined: String) -> Bool {
        let latin = joined.filter { $0.isASCII && $0.isLetter }.count
        guard latin * 2 > joined.count else { return true }
        let words = seg.joined(separator: " ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "\'" })
        return words.count >= 3
    }

    static func danglesAtEnd(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let last = t.last else { return true }
        if danglingTailChars.contains(last) { return true }
        // 英文按最后一个词判(中文没有词边界,上面按字判)
        if let raw = t.split(separator: " ").last {
            let word = raw.lowercased().filter { $0.isLetter || $0.isNumber }
            if !word.isEmpty, danglingTailWords.contains(word) { return true }
        }
        return false
    }

    /// 一句话不会从 `的 / 了 / 着 / 吗` 起头,出现就说明这是被切下来的尾巴。
    /// 刻意**不含** `但 / 却 / 就 / 也 / 还 / 更 / 又 / 而` —— 它们起头很正常(「但我还是想你」)。
    private static let encliticHeads: Set<Character> = [
        "的", "了", "着", "过", "吗", "呢", "吧", "啊", "呀", "嘛", "呐", "地", "得",
    ]

    static func opensWithEnclitic(_ text: String) -> Bool {
        guard let first = text.trimmingCharacters(in: .whitespaces).first else { return true }
        return encliticHeads.contains(first)
    }

    /// 段落标记 / 复读 / 括号伴唱 / 标点占多数 / 被当正文存进来的抬头行。
    static func isNoise(_ text: String, trackTitle: String, trackArtist: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        if sectionMarker.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return true }
        // 同一个字连着出现 ≥4 次:`面面面面面`、`嘿嘿嘿嘿`
        var run = 0
        var previous: Character?
        for c in t {
            if c == previous { run += 1; if run >= 3 { return true } } else { run = 0 }
            previous = c
        }
        // 整行都在括号里 = 伴唱/和声
        if (t.hasPrefix("(") && t.hasSuffix(")")) || (t.hasPrefix("（") && t.hasSuffix("）")) {
            return true
        }
        // 字母/数字/汉字不到一半 = 标点或符号堆
        let wordish = t.filter { $0.isLetter || $0.isNumber }.count
        if wordish * 2 < t.count { return true }
        // 「歌名 - 歌手」这类抬头行被当正文存进来。判据刻意收得很窄:**整行归一化后正好等于**
        // 歌名/歌手/两者拼接才算 —— 不能用「包含歌名」,那会把《成都》里「如果你正好在成都」
        // 这种正常歌词一起杀掉。
        let key = squeeze(t)
        if !key.isEmpty {
            let title = squeeze(trackTitle), artist = squeeze(trackArtist)
            if !title.isEmpty, key == title { return true }
            if !artist.isEmpty, key == artist { return true }
            if !title.isEmpty, !artist.isEmpty, key == title + artist || key == artist + title {
                return true
            }
        }
        return false
    }

    private static let sectionMarker = try! NSRegularExpression(
        pattern: "^(rap|chorus|verse|bridge|intro|outro|hook|pre-?chorus|间奏|間奏|副歌|主歌|前奏|尾奏|独白|獨白)\\s*\\d*\\s*[:：]?$",
        options: [.caseInsensitive])

    /// 归一化:去掉所有非字母数字汉字的字符再小写 —— 给「整行是不是就等于歌名」这类比较用。
    private static func squeeze(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 连续空白压成一个空格(部分源的正文带成串空格,实测出现过 `I  thought  i  heard`)。
    private static func collapseWhitespace(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
