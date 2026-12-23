import Foundation
import LyrimuseCoreBase

/// 日文行交给系统分词器之前的两步:夹着拉丁字母单词的行按文字分段、各段单独分词;「運命(さだめ)」这种括号里写着唱法的,
/// 把括号摘出来当那个词的读音。见 10 章决策 120。
extension Romanizer {
    /// 分词器切出来的一个词。`foreign`:来自拉丁字母那一段,不取分词器的转写、照原文。
    struct LineToken {
        let range: CFRange
        let piece: String
        let latin: String
        let foreign: Bool
        var end: Int { range.location + range.length }
    }

    /// 一行日文分词。分词器按整段文字猜语言,行里英文一多,日文就切错、读错(止まらない → tome ma ra nai),英文也会被
    /// 改写成片假名腔(Hold me now → hōrudo me nau)。所以夹着拉丁字母单词的行拆成段,日文段等于单独一行去读,拉丁字母段
    /// 只借分词器切词、读音照原文。没有拉丁字母、或没有假名汉字的行整行分词。
    static func japaneseTokens(_ text: String) -> [LineToken] {
        let runs = scriptRuns(in: text)
        guard runs.contains(where: \.foreign), runs.contains(where: { !$0.foreign }) else {
            return tokenize(text, offset: 0, foreign: false)
        }
        let ns = text as NSString
        var wholeLine: [LineToken]?
        return runs.flatMap { run -> [LineToken] in
            let alone = tokenize(ns.substring(with: run.range), offset: run.range.location, foreign: run.foreign)
            guard !run.foreign, alone.contains(where: isMisread) else { return alone }
            // 很短的纯汉字段单独拿去会被猜成中文、或读不出:整行分词在这一段上读得出日文时用整行的。
            let whole = wholeLine ?? tokenize(text, offset: 0, foreign: false)
            wholeLine = whole
            let start = run.range.location, end = NSMaxRange(run.range)
            let within = whole.filter { $0.range.location < end && $0.end > start }
            guard !within.isEmpty, !within.contains(where: { $0.range.location < start || $0.end > end || isMisread($0) })
            else { return alone }
            return within
        }
    }

    /// 这一行是不是要拆开读的:日文里夹着拉丁字母单词,或者括号里写着唱法。
    static func readsInPieces(_ line: String) -> Bool {
        guard looksJapanese(line) || containsHan(line) else { return false }
        return scriptRuns(in: line).count > 1 || glossedLine(line, marks: []) != nil
    }

    /// 括号里的假名管着好几个词时(「千本桜(せんぼんざくら)」切成 千本、桜),并成一个词再套读音。并起来的头尾还带着
    /// 别的汉字时(「大人(おとな)気ない」切成 大人気、ない)在括号管的那几个字两边切开,多出来的那段自己读;只多出假名的
    /// (「抱(いだ)いて」的 いて)仍算同一个词。
    /// 用户写的标注套不上分词器切的词时(「｜運命の人《…》」盖着好几个词,或只标了一个词里的几个汉字)照同样的办法并、切:
    /// 用户写了就要生效。源标注、借来的标注不这么做,套不上就退回分词器。
    static func japaneseTokens(_ text: String, joining glossed: [Range<Int>], marks: [KanaAnnotation.Mark] = []) -> [LineToken] {
        var tokens = japaneseTokens(text)
        let written = marks.filter { m in
            m.fromUser && tokens.contains {
                let r = $0.range
                return r.location < m.utf16End && $0.end > m.utf16Start
                    && annotatedKana(in: text, utf16Start: r.location, utf16Length: r.length, marks: marks) == nil
            }
        }.map { $0.utf16Start ..< $0.utf16End }
        for range in glossed + written {
            let hit = tokens.indices.filter { tokens[$0].range.location < range.upperBound && tokens[$0].end > range.lowerBound }
            guard let first = hit.first, let last = hit.last else { continue }
            let ns = text as NSString
            func piece(_ from: Int, _ to: Int) -> String {
                from < to ? ns.substring(with: NSRange(location: from, length: to - from)) : ""
            }
            var start = tokens[first].range.location, end = tokens[last].end
            var before: [LineToken] = [], after: [LineToken] = []
            let head = piece(start, range.lowerBound), tail = piece(range.upperBound, end)
            if head.contains(where: KanaAnnotation.needsAnnotation) {
                before = tokenize(head, offset: start, foreign: false)
                start = range.lowerBound
            }
            if tail.contains(where: KanaAnnotation.needsAnnotation) {
                after = tokenize(tail, offset: range.upperBound, foreign: false)
                end = range.upperBound
            }
            guard hit.count > 1 || !before.isEmpty || !after.isEmpty else { continue }
            let joined = LineToken(range: CFRangeMake(start, end - start), piece: piece(start, end), latin: "", foreign: false)
            tokens.replaceSubrange(first ... last, with: before + [joined] + after)
        }
        return tokens
    }

    private static func isMisread(_ token: LineToken) -> Bool {
        containsHan(token.piece) && (token.latin.isEmpty || looksPinyin(token.latin) || containsHan(token.latin))
    }

    private static func tokenize(_ text: String, offset: Int, foreign: Bool) -> [LineToken] {
        let cf = text as CFString
        return japaneseTokenizers.withTokenizer(for: cf) { tokenizer -> [LineToken]? in
            var out: [LineToken] = []
            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                let latin = foreign ? "" : CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String ?? ""
                out.append(LineToken(
                    range: CFRangeMake(r.location + offset, r.length),
                    piece: CFStringCreateWithSubstring(nil, cf, r) as String? ?? "", latin: latin, foreign: foreign))
            }
            return out
        } ?? []
    }

    /// 按文字分段:拉丁字母单词(含连着的数字、撇号)和它们之间的空格标点是一段,其余是一段。日文段首尾的标点(「, 君と (」)
    /// 单独成段,不跟日文一起分词:留着会照样把分词器带偏。段首尾的空白不要。
    /// 紧挨着假名、汉字的数字归日文段(「Baby 2人の」的 2)。
    package static func scriptRuns(in text: String) -> [(range: NSRange, foreign: Bool)] {
        let ns = text as NSString
        guard text.unicodeScalars.contains(where: isLatinLetter) else { return [(NSRange(location: 0, length: ns.length), false)] }
        var foreign: [NSRange] = []
        for match in latinWordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let last = foreign.last {
                let gap = ns.substring(with: NSRange(location: NSMaxRange(last), length: match.range.location - NSMaxRange(last)))
                if !gap.unicodeScalars.contains(where: { $0.properties.isAlphabetic || $0.properties.isIdeographic }) {
                    foreign[foreign.count - 1].length = NSMaxRange(match.range) - last.location
                    continue
                }
            }
            foreign.append(match.range)
        }
        var out: [(range: NSRange, foreign: Bool)] = []
        func add(_ from: Int, _ to: Int) {
            var start = from, end = to
            while start < end, isWhitespaceUnit(ns.character(at: start)) { start += 1 }
            while end > start, isWhitespaceUnit(ns.character(at: end - 1)) { end -= 1 }
            if end > start { out.append((NSRange(location: start, length: end - start), false)) }
        }
        func addNative(_ from: Int, _ to: Int) {
            let whole = NSRange(location: from, length: to - from)
            let first = ns.rangeOfCharacter(from: wordCharacters, options: [], range: whole)
            guard first.location != NSNotFound else { return add(from, to) }
            let last = ns.rangeOfCharacter(from: wordCharacters, options: .backwards, range: whole)
            add(from, first.location)
            add(first.location, NSMaxRange(last))
            add(NSMaxRange(last), to)
        }
        var cursor = 0
        for range in foreign {
            addNative(cursor, range.location)
            out.append((range, true))
            cursor = NSMaxRange(range)
        }
        addNative(cursor, ns.length)
        return out
    }

    private static let wordCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "〇"))
    private static let latinWordPattern = try! NSRegularExpression(
        pattern: #"[\p{Nd}'’]*\p{Latin}[\p{Latin}\p{M}\p{Nd}'’]*"#)

    private static func isLatinLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return true
        default: return false
        }
    }

    // MARK: - 括号里写着唱法

    /// 摘掉读音括号之后的一行:`text` 是摘掉之后的文字,`marks` 是换算到它上面的标注(原有的加上括号里写的),
    /// `glossed` 是读音照括号里写的那几段(用户手改过的不算),`parens` 是摘掉的括号(在原文里的区间、在 `text` 里的位置)。
    struct GlossedLine {
        var text: String
        var marks: [KanaAnnotation.Mark]
        var glossed: [Range<Int>]
        var parens: [(original: Range<Int>, at: Int)]

        /// `text` 上切出来的片段换回原文的位置;摘掉的括号各补一个没有读音的片段。
        func restoring(_ segments: [JapaneseSegment]) -> [JapaneseSegment] {
            let mapped = segments.map { seg -> JapaneseSegment in
                let start = seg.utf16Start + parens.filter { $0.at <= seg.utf16Start }.reduce(0) { $0 + $1.original.count }
                let end = seg.utf16End + parens.filter { $0.at < seg.utf16End }.reduce(0) { $0 + $1.original.count }
                return JapaneseSegment(utf16Start: start, utf16Length: end - start, latin: seg.latin, kana: seg.kana)
            }
            let silent = parens.map(\.original).filter { p in
                !mapped.contains { $0.utf16Start < p.lowerBound && $0.utf16End > p.lowerBound }
            }.map { JapaneseSegment(utf16Start: $0.lowerBound, utf16Length: $0.count, latin: "", kana: "") }
            return (mapped + silent).sorted { $0.utf16Start < $1.utf16Start }
        }
    }

    /// 汉字后面紧跟着的括号里全是假名、又像读音的(「運命(さだめ)」「抱(いだ)いて」),当那个词的读音,只读一次。
    /// 没有这种括号返回 nil。跟词典读音一样的一定是读音;不一样的(義訓)还要排除和声、感叹(ラララ、ねえ)、补充的助词
    /// (だけ、なのに)和长得不像一个词读音的整句。用户手改过读音的词照用户的,括号仍然不另读。
    static func glossedLine(_ text: String, marks: [KanaAnnotation.Mark]) -> GlossedLine? {
        guard text.contains(where: { $0 == "(" || $0 == "（" }) else { return nil }
        let candidates = glossCandidates(in: text)
        guard !candidates.isEmpty else { return nil }
        let stripped = removing(candidates.map(\.paren), from: text)
        let tokens = japaneseTokens(stripped.text)
        var accepted: [(base: Range<Int>, paren: Range<Int>, reading: String)] = []
        for c in candidates {
            let shift = c.base.lowerBound - stripped.position(c.base.lowerBound)
            guard let base = glossBase(c.base.lowerBound - shift ..< c.base.upperBound - shift, reading: c.reading, tokens: tokens),
                  matchesDictionary(base, reading: c.reading, tokens: tokens, in: stripped.text)
                    || isPlausibleGloss(c.reading, kanjiCount: base.count)
            else { continue }
            accepted.append((base.lowerBound + shift ..< base.upperBound + shift, c.paren, c.reading))
        }
        guard !accepted.isEmpty else { return nil }
        let clean = removing(accepted.map(\.paren), from: text)
        var outMarks: [KanaAnnotation.Mark] = []
        var userWritten: [Range<Int>] = []
        for m in marks {
            let span = m.utf16Start ..< m.utf16End
            guard m.fromUser || !accepted.contains(where: { $0.paren.overlaps(span) || $0.base.overlaps(span) }) else { continue }
            if m.fromUser { userWritten.append(span) }
            // 用户的一处标注可以盖过括号(「｜運命(さだめ)の人《…》」),长度按摘掉括号之后的算。
            let start = clean.position(span.lowerBound), length = clean.position(span.upperBound) - start
            guard length > 0 else { continue }
            outMarks.append(KanaAnnotation.Mark(utf16Start: start, utf16Length: length, reading: m.reading, fromUser: m.fromUser))
        }
        var glossed: [Range<Int>] = []
        for a in accepted {
            let start = clean.position(a.base.lowerBound)
            guard !userWritten.contains(where: { $0.overlaps(a.base) }) else { continue }
            glossed.append(start ..< start + a.base.count)
            outMarks.append(KanaAnnotation.Mark(utf16Start: start, utf16Length: a.base.count, reading: a.reading))
        }
        return GlossedLine(text: clean.text, marks: outMarks, glossed: glossed,
                           parens: accepted.map { ($0.paren, clean.position($0.paren.lowerBound)) })
    }

    /// 原文里「汉字(假名)」的地方:括号前面连着的那串汉字、括号、括号里的假名。
    private static func glossCandidates(in text: String) -> [(base: Range<Int>, paren: Range<Int>, reading: String)] {
        let chars = Array(text)
        var starts = [0]
        for ch in chars { starts.append(starts[starts.count - 1] + ch.utf16.count) }
        var out: [(base: Range<Int>, paren: Range<Int>, reading: String)] = []
        for i in chars.indices where (chars[i] == "(" || chars[i] == "（") && i > 0 && KanaAnnotation.needsAnnotation(chars[i - 1]) {
            var j = i + 1
            while j < chars.count, isReadingKana(chars[j]) { j += 1 }
            guard j > i + 1, j < chars.count, chars[j] == ")" || chars[j] == "）" else { continue }
            var b = i
            while b > 0, KanaAnnotation.needsAnnotation(chars[b - 1]) { b -= 1 }
            out.append((starts[b] ..< starts[i], starts[i] ..< starts[j + 1], String(chars[(i + 1) ..< j])))
        }
        return out
    }

    private static func isReadingKana(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) || $0 == "ー" }
    }

    private static func removing(_ ranges: [Range<Int>], from text: String) -> (text: String, position: (Int) -> Int) {
        let ns = NSMutableString(string: text)
        for r in ranges.reversed() { ns.deleteCharacters(in: NSRange(location: r.lowerBound, length: r.count)) }
        return (ns as String, { at in at - ranges.filter { $0.lowerBound < at }.reduce(0) { $0 + min($1.upperBound, at) - $1.lowerBound } })
    }

    /// 括号管前面连着的那串汉字里的哪几个字:字数不多于假名数时整串都是(「千本桜(せんぼんざくら)」);多于时一个字分不到
    /// 一个假名,只取最后够分的那几个词(「二人運命(さだめ)」的 運命),一个词都不够分就不算读音。
    private static func glossBase(_ run: Range<Int>, reading: String, tokens: [LineToken]) -> Range<Int>? {
        if run.count <= reading.count { return run }
        let covering = tokens.filter { $0.range.location < run.upperBound && $0.end > run.lowerBound }
        if covering.count == 1 { return run }
        guard let start = covering.map(\.range.location).filter({ $0 > run.lowerBound && run.upperBound - $0 <= reading.count }).min()
        else { return nil }
        return start ..< run.upperBound
    }

    /// 盖住 `base` 的那几个词,把 `base` 换成括号里的假名,跟分词器自己的读音一样。
    private static func matchesDictionary(_ base: Range<Int>, reading: String, tokens: [LineToken], in text: String) -> Bool {
        let covering = tokens.filter { $0.range.location < base.upperBound && $0.end > base.lowerBound }
        guard let first = covering.first, let last = covering.last, first.range.location <= base.lowerBound else { return false }
        let ns = text as NSString
        let written = ns.substring(with: NSRange(location: first.range.location, length: base.lowerBound - first.range.location))
            + reading + ns.substring(with: NSRange(location: base.upperBound, length: last.end - base.upperBound))
        let known = covering.compactMap { kanaFromLatin($0.latin) }
        return known.count == covering.count && hiragana(known.joined()) == hiragana(written)
    }

    /// 跟词典读音不一样的假名像不像这几个汉字的唱法。
    private static func isPlausibleGloss(_ reading: String, kanjiCount: Int) -> Bool {
        let kana = hiragana(reading)
        guard kana.count <= max(kanjiCount * 4, kana == reading ? 0 : 8) else { return false }
        if exclamations.contains(kana) || (kana.count > 1 && kana.allSatisfy { "あいうえおぁぃぅぇぉーっん".contains($0) }) { return false }
        // 同一段连唱两遍以上:ララ、ラララー、ウォウウォウ。
        if kana.range(of: #"^(.{1,3})\1+[ーっ]*$"#, options: .regularExpression) != nil { return false }
        let attached = LyricsSegmenter.WordBreaks.japaneseAttached
        if attached.contains(kana) || supplements.contains(kana) { return false }
        // 「だけを」「からね」:两个假名以上的助词打头,后面还是助词。
        return !(2 ..< max(2, kana.count)).contains { n in
            attached.contains(String(kana.prefix(n))) && attached.contains(String(kana.dropFirst(n)))
        }
    }

    private static let exclamations: Set<String> = [
        "ねえ", "ねぇ", "ほら", "さあ", "さぁ", "はい", "へい", "いぇい", "いぇーい", "うぉう", "うぉー", "わお", "わぉ", "やあ", "やぁ",
        "ふう", "ふぅ", "へえ", "へぇ", "よう", "よお", "らん", "らー", "やー", "べいべー",
    ]
    private static let supplements: Set<String> = [
        "なの", "なのに", "なのさ", "なのよ", "なんだ", "だよ", "だね", "だぜ", "だわ", "かな", "かも", "でも", "とか", "きり",
        "たち", "ら", "さん", "ちゃん", "くん", "さま", "です", "だった", "じゃない",
    ]
}
