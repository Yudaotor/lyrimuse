import Foundation
import LyrimuseCoreBase

/// 普通话读音:系统逐字转写(ICU `.toLatin`)打底,多音字按词改。逐字转写不看上下文,「觉得」读成 jué dé、「音乐」读成 yīn lè。
///
/// 按词改的规则:
///  1. 整行转简体(ICU `Hant-Hans` 再过 `HanVariants`)交给系统中文分词器,取每个词的拉丁转写,切成一字一个音节;
///  2. 两个字以上的词用分词器的读音,单字的词只在分词器给轻声(得、地、着)时用;
///  3. 换上的读音得是这个字在《通用规范汉字字典》里的读音,或者其中某个读音的轻声(`isStandard`),否则留逐字转写的;
///  4. 只在逐字转写的结果里原位换音节,空格、标点、英文、数字不动。
///
/// 第 3 条不能省:系统分词器的中文读音带台湾审音(寂寞 jímò、星期 xīngqí),偶尔还给日文读音。
/// 哪一步对不上都留逐字转写的结果,所以分词器读音跟这里不一样的系统上最多是没改,不会少音节。
/// 规则的依据和量出来的错误率见 10 章决策 126。
public enum MandarinReading {
    /// `.perCharacter` 是只有逐字转写的旧读法,只给「存着的读音是不是我们早先生成的」用(`LyricsRomanization`),不拿来显示。
    public enum Style: Sendable { case byWord, perCharacter }

    /// 分词器切出来的一个词:在(简体)文字里的 UTF-16 区间,和它的拉丁转写。
    package struct Word {
        package var start: Int
        package var end: Int
        package var latin: String

        package init(start: Int, end: Int, latin: String) {
            self.start = start
            self.end = end
            self.latin = latin
        }
    }

    /// 整段文字转成拉丁字母。没有汉字的、含假名的(汉字归日文读)只做逐字转写。`words` 只有自测换。
    package static func latin(
        _ text: String, style: Style = .byWord, words: (String) -> [Word] = systemWords
    ) -> String? {
        guard let whole = text.applyingTransform(.toLatin, reverse: false) else { return nil }
        guard style == .byWord, text.unicodeScalars.contains(where: \.properties.isIdeographic),
              !Romanizer.looksJapanese(text)
        else { return whole }
        let pieces = Self.pieces(of: text)
        guard let base = transliterated(pieces.map(\.text)) else { return whole }
        let changed = corrections(pieces, base: base, words: words)
        guard !changed.isEmpty else { return whole }
        return replacing(changed, pieces: pieces, base: base, in: whole) ?? whole
    }

    /// 一串连着的汉字逐字的读音,一个码位一个;含别的文字、或哪个字没读音时为 nil。
    package static func syllables(_ han: String, style: Style = .byWord) -> [String]? {
        let pieces = Self.pieces(of: han)
        guard !pieces.isEmpty, pieces.allSatisfy(\.isHan), let base = transliterated(pieces.map(\.text)) else { return nil }
        guard style == .byWord else { return base }
        let changed = corrections(pieces, base: base, words: systemWords)
        return base.indices.map { changed[$0] ?? base[$0] }
    }

    /// 一个汉字,或两个汉字之间的一段别的文字。
    private struct Piece {
        var text: String
        var isHan: Bool
    }

    private static func pieces(of text: String) -> [Piece] {
        var out: [Piece] = []
        for scalar in text.unicodeScalars {
            if scalar.properties.isIdeographic {
                out.append(Piece(text: String(scalar), isHan: true))
            } else if let last = out.last, !last.isHan {
                out[out.count - 1].text.unicodeScalars.append(scalar)
            } else {
                out.append(Piece(text: String(scalar), isHan: false))
            }
        }
        return out
    }

    /// 每一片单独的逐字转写:用换行隔开一次转完。转完片数变了(原文带换行)时为 nil。
    private static func transliterated(_ pieces: [String]) -> [String]? {
        let joined = pieces.joined(separator: "\n")
        guard let latin = joined.applyingTransform(.toLatin, reverse: false) else { return nil }
        let parts = latin.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        return parts.count == pieces.count ? parts : nil
    }

    /// 要换的音节:片的下标 → 新读音。
    private static func corrections(
        _ pieces: [Piece], base: [String], words: (String) -> [Word]
    ) -> [Int: String] {
        let standard = standardForms(pieces)
        let text = standard.forms.joined()
        // 规范字自己的逐字转写。跟原字不同的才用得上:「怎麽」的 麽 读 mó、么 读 me。
        let standardBase = zip(standard.forms, pieces).allSatisfy { $0 == $1.text } ? base
            : transliterated(standard.forms) ?? base
        var out: [Int: String] = [:]
        // 异体字逐字转写给的是它自己的读音(妳 nǎi)。规范字没有这个读音时用规范字的(你 nǐ)。
        for i in standard.variants where standardBase[i] != base[i] {
            guard !(polyphones[standard.forms[i]] ?? []).contains(base[i]) else { continue }
            out[i] = standardBase[i]
        }
        var pieceAt: [Int: Int] = [:]
        var offset = 0
        for (i, form) in standard.forms.enumerated() {
            pieceAt[offset] = i
            offset += form.utf16.count
        }
        for word in words(text) {
            guard let first = pieceAt[word.start] else { continue }
            var last = first
            var end = word.start
            while last < pieces.count, end < word.end, pieces[last].isHan {
                end += standard.forms[last].utf16.count
                last += 1
            }
            guard end == word.end else { continue }
            let guide = (first..<last).map { out[$0] ?? base[$0] }
            guard let readings = split(word.latin, guide: guide) else { continue }
            let neutral = readings.allSatisfy { toneless($0) == $0 }
            if guide.count == 1 {
                guard neutral else { continue }
            } else if neutral, zip(readings, guide).contains(where: { $0 != toneless($1) }) {
                // 整个词都没有声调、音节又跟逐字转写对不上:日文读音。
                continue
            }
            for (k, reading) in readings.enumerated()
            where reading != guide[k] && isStandard(reading, for: standard.forms[first + k], base: standardBase[first + k]) {
                out[first + k] = reading
            }
        }
        return out
    }

    /// 每一片换成大陆规范字(非汉字的片原样)。`variants` 是其中异体字(`HanVariants`)的下标。
    private static func standardForms(_ pieces: [Piece]) -> (forms: [String], variants: [Int]) {
        var forms = pieces.map(\.text)
        let original = forms.joined()
        if let simplified = original.applyingTransform(StringTransform("Hant-Hans"), reverse: false), simplified != original {
            let scalars = Array(simplified.unicodeScalars)
            // 转完码位数变了就对不回片上,照原字切词。
            if scalars.count == original.unicodeScalars.count {
                var i = 0
                for (k, piece) in pieces.enumerated() {
                    let count = piece.text.unicodeScalars.count
                    if piece.isHan { forms[k] = String(scalars[i]) }
                    i += count
                }
            }
        }
        var variants: [Int] = []
        for (k, piece) in pieces.enumerated() where piece.isHan {
            if let form = HanVariants.toSimplified[Character(forms[k])] { forms[k] = String(form) }
            if HanVariants.toSimplified[Character(piece.text)] != nil { variants.append(k) }
        }
        return (forms, variants)
    }

    private static let tokenizers = StringTokenizerPool(
        unit: kCFStringTokenizerUnitWordBoundary, locale: Locale(identifier: "zh") as CFLocale)

    /// 系统中文分词器切出来的、有拉丁转写的词。
    package static func systemWords(_ text: String) -> [Word] {
        tokenizers.withTokenizer(for: text as CFString) { tokenizer in
            var out: [Word] = []
            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
                else { continue }
                out.append(Word(start: range.location, end: range.location + range.length, latin: latin))
            }
            return out
        } ?? []
    }

    /// 一个词连写的读音切成 `guide.count` 个音节,切不出来为 nil。切法不止一种时取跟逐字转写最像的。
    package static func split(_ latin: String, guide: [String]) -> [String]? {
        // 分词器把 ü 写成带声调的 v(旅行 lv̌xíng)。按码位换(`.literal`):默认的查找不认后面跟着声调符号的 v。
        let letters = Array(
            latin.decomposedStringWithCanonicalMapping
                .replacingOccurrences(of: "v", with: "u\u{308}", options: .literal)
                .precomposedStringWithCanonicalMapping
        ).filter { $0 != "'" && $0 != "\u{2019}" && $0 != " " }
        let plain = letters.map { Character(toneless(String($0))) }
        var best: [String]?
        var bestScore = -1
        var taken: [String] = []
        func walk(_ from: Int, _ score: Int) {
            let k = taken.count
            if k == guide.count {
                if from == letters.count, score > bestScore {
                    bestScore = score
                    best = taken
                }
                return
            }
            for to in stride(from: min(letters.count, from + 6), to: from, by: -1) {
                guard knownSyllables.contains(String(plain[from..<to])),
                      (from..<to).filter({ plain[$0] != letters[$0] }).count <= 1
                else { continue }
                let syllable = String(letters[from..<to])
                taken.append(syllable)
                let likeness = syllable == guide[k] ? 3 : toneless(syllable) == toneless(guide[k]) ? 1 : 0
                walk(to, score + likeness)
                taken.removeLast()
            }
        }
        walk(0, 0)
        return best
    }

    /// `reading` 是不是 `character`(大陆规范字)的规范读音,或某个规范读音的轻声。单音字不在表里,拿它的逐字转写 `base` 当规范读音。
    package static func isStandard(_ reading: String, for character: String, base: String) -> Bool {
        let standard = polyphones[character] ?? [base]
        return standard.contains(reading) || standard.contains { toneless($0) == reading }
    }

    /// 在整段转写 `whole` 里把 `changed` 那几个音节换掉。顺着原文一片一片对过去:ICU 整段转跟逐片转只差片之间的空格,
    /// 和少数按整词读的(重庆)。有一片对不上就返回 nil。不能按音节文本查找:「hide 地球」里先找到的 de 在英文里。
    private static func replacing(_ changed: [Int: String], pieces: [Piece], base: [String], in whole: String) -> String? {
        let source = Array(whole.unicodeScalars)
        var out = String.UnicodeScalarView()
        var at = 0
        func matches(_ text: some Collection<Unicode.Scalar>) -> Bool {
            at + text.count <= source.count && source[at..<(at + text.count)].elementsEqual(text)
        }
        for (i, piece) in pieces.enumerated() {
            while at < source.count, source[at] == " " {
                out.append(" ")
                at += 1
            }
            let expected = base[i].trimmingCharacters(in: CharacterSet(charactersIn: " ")).unicodeScalars
            if matches(expected) {
                out.append(contentsOf: (changed[i] ?? String(expected)).unicodeScalars)
                at += expected.count
            } else if piece.isHan, let other = polyphones[piece.text]?.first(where: { matches($0.unicodeScalars) }) {
                out.append(contentsOf: (changed[i] ?? other).unicodeScalars)
                at += other.unicodeScalars.count
            } else {
                return nil
            }
        }
        guard source[at...].allSatisfy({ $0 == " " }) else { return nil }
        out.append(contentsOf: source[at...])
        return String(out)
    }

    /// 去掉四声的符号,ü 的两点留着。
    package static func toneless(_ syllable: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in syllable.decomposedStringWithCanonicalMapping.unicodeScalars where !toneMarks.contains(s) { scalars.append(s) }
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    private static let toneMarks: Set<Unicode.Scalar> = ["\u{304}", "\u{301}", "\u{30C}", "\u{300}"]

    private static let polyphones: [String: Set<String>] = {
        var out: [String: Set<String>] = [:]
        for entry in MandarinReadingsTable.polyphones.split(whereSeparator: \.isWhitespace) {
            guard let character = entry.first else { continue }
            out[String(character)] = Set(entry.dropFirst().split(separator: ",").map(String.init))
        }
        return out
    }()

    private static let knownSyllables = Set(
        MandarinReadingsTable.syllables.split(whereSeparator: \.isWhitespace).map(String.init))
}
