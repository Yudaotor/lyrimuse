import CoreFoundation
import Foundation
import LyrimuseCoreLyrics

/// 把本机识别出的十几秒唱词对到歌词上,算出「播放位置 − 歌词时间」差多少秒:正数是声音比歌词晚,负数是声音比歌词早。
/// 唱词认错字很常见,所以按读音比:汉字比不带声调的拼音,日文比罗马音的一拍一拍。全是纯函数,selftest 覆盖。
/// 播客文字稿另有一套判据(`TranscriptSpeechMatch`),那边的差值只会是正的。见 02 章决策 455。
public enum SongSpeechMatch {
    public typealias Token = TranscriptSpeechMatch.Token

    /// 能对的几种语言,识别时各用哪个语言包。
    public enum Language: String, Sendable, CaseIterable {
        case mandarin = "zh"
        case cantonese = "yue"
        case english = "en"
        case japanese = "ja"

        /// 认不出、不在这几种里的是 nil;闽南语歌写的也是汉字,系统识别不了。`isEnglish` 只在整首是拉丁字母时才问(要系统认语言)。
        public static func of(script: LyricScript, isHokkien: Bool, isEnglish: () -> Bool) -> Language? {
            switch script {
            case .chinese where isHokkien: nil
            case .chinese: .mandarin
            case .cantonese: .cantonese
            case .japanese: .japanese
            case .other: isEnglish() ? .english : nil
            default: nil
            }
        }
    }

    /// 一窗声音对到歌词上的票数。
    public struct Vote: Equatable, Sendable {
        /// 听到多少个词、对上多少个、第二像的位置对上多少个。
        public let heard: Int
        public let hits: Int
        public let runnerUp: Int
        /// 差多少秒。
        public let offset: Double
        /// 只看每行第一个词算出来的差、有几行:逐行歌词里只有行首的时间是真的。
        public let lineOffset: Double
        public let lines: Int

        public init(heard: Int, hits: Int, runnerUp: Int, offset: Double, lineOffset: Double, lines: Int) {
            self.heard = heard
            self.hits = hits
            self.runnerUp = runnerUp
            self.offset = offset
            self.lineOffset = lineOffset
            self.lines = lines
        }
    }

    public static let minimumHits = 8
    public static let minimumHitShare = 0.35
    public static let runnerUpRatio = 2.0
    public static let minimumLines = 2
    /// 差得再多就不找了:前后各这么多秒。
    public static let reach = 40.0
    static let voteTolerance = 0.6
    /// 等下一句时提前这么多秒开始听。
    static let sungLead = 1.0
    /// 行首的词在歌词里从这一行起点起多少秒内。
    private static let headSlack = 0.4
    /// 逐行歌词把一行的字摊开时,一个字、一个词最多多长。
    private static let ideographSecs = 0.35
    private static let wordSecs = 0.45
    private static let lastLineSecs = 5.0
    /// 识别器把停顿算进下一个词的开头:一个字最多按这么长,起点往后收。
    private static let heardIdeographSecs = 0.45
    private static let heardWordSecs = 0.675

    /// 这一窗够不够格算数;够格时是差多少秒。
    public static func offset(of vote: Vote, wordTimed: Bool) -> Double? {
        guard vote.hits >= minimumHits, vote.heard > 0, Double(vote.hits) >= minimumHitShare * Double(vote.heard),
              Double(vote.hits) >= runnerUpRatio * Double(vote.runnerUp) else { return nil }
        if wordTimed { return vote.offset }
        return vote.lines >= minimumLines ? vote.lineOffset : nil
    }

    // MARK: - 歌词

    /// 一份歌词建好的索引,同一首歌反复查。
    public struct Index: Sendable {
        public let language: Language
        public let wordTimed: Bool
        /// 第一句、最后一句从第几秒开始。
        public let firstLine: Double
        public let lastLine: Double
        let tokens: [Token]
        private let span: Int
        private let heads: Set<Int>
        private let places: [String: [Int]]
        /// 每个词、每行头一个词的时间,升序。
        private let times: [Double]
        private let headTimes: [Double]

        /// `words` 不空就用逐字的,否则把 `lines` 每行摊开。
        public init(lines: [LyricLine], words: [LyricLineWords], language: Language) {
            self.language = language
            wordTimed = !words.isEmpty
            var timed: [(time: Double, text: String)] = []
            var starts: [Double] = []
            if words.isEmpty {
                for (i, line) in lines.enumerated() {
                    let start = Double(line.timeMs) / 1000
                    let next = i + 1 < lines.count ? Double(lines[i + 1].timeMs) / 1000 : start + SongSpeechMatch.lastLineSecs
                    starts.append(start)
                    timed += SongSpeechMatch.spread(SongSpeechMatch.simplified(line.text), from: start, to: next)
                }
            } else {
                for line in words {
                    guard let first = line.words.first else { continue }
                    starts.append(Double(first.startMs) / 1000)
                    for word in line.words { timed.append((Double(word.startMs) / 1000, SongSpeechMatch.simplified(word.text))) }
                    timed.append(((timed.last?.time ?? 0) + 0.01, " "))
                }
            }
            tokens = SongSpeechMatch.readings(timed, language: language)
            firstLine = starts.first ?? 0
            lastLine = starts.last ?? 0
            // 日文按拍比,一拍太常见,多要两个。
            span = language == .japanese ? 5 : 3
            var heads = Set<Int>(), k = 0
            for start in starts {
                while k < tokens.count, tokens[k].time < start - 0.011 { k += 1 }
                if k < tokens.count, tokens[k].time < start + SongSpeechMatch.headSlack { heads.insert(k) }
            }
            self.heads = heads
            times = tokens.map(\.time).sorted()
            headTimes = heads.map { [tokens] in tokens[$0].time }.sorted()
            var map: [String: [Int]] = [:]
            if tokens.count >= span {
                for i in 0...(tokens.count - span) { map[Self.key(tokens, i, span), default: []].append(i) }
            }
            places = map
        }

        /// 从播放位置 `position` 往后,最早从哪开始听一窗(`span` 秒)字才够下结论:歌词按晚 `delay` 秒算,最低数同 `offset(of:wordTimed:)`。
        /// 现在就够返回 `position` 本身;要等的返回那一句前一秒;后面都不够是 nil。
        public func nextSung(at position: Double, delay: Double, span: Double) -> Double? {
            func enough(_ at: Double) -> Bool {
                Self.count(times, from: at - delay, span: span) >= SongSpeechMatch.minimumHits
                    && (wordTimed || Self.count(headTimes, from: at - delay, span: span) >= SongSpeechMatch.minimumLines)
            }
            if enough(position) { return position }
            return times[Self.firstIndex(times, notBefore: position - delay)...].lazy
                .map { max(position, $0 + delay - SongSpeechMatch.sungLead) }.first(where: enough)
        }

        private static func count(_ sorted: [Double], from: Double, span: Double) -> Int {
            firstIndex(sorted, notBefore: from + span) - firstIndex(sorted, notBefore: from)
        }

        private static func firstIndex(_ sorted: [Double], notBefore time: Double) -> Int {
            var low = 0, high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < time { low = middle + 1 } else { high = middle }
            }
            return low
        }

        private static func key(_ t: [Token], _ i: Int, _ n: Int) -> String {
            t[i..<(i + n)].map(\.text).joined(separator: " ")
        }

        /// `words` 的时间是播放位置(秒),照识别器给的写法原样交进来。
        public func vote(heard words: [(time: Double, text: String)]) -> Vote {
            let simplified = words.map { (time: $0.time, text: SongSpeechMatch.simplified($0.text)) }
            let heard = SongSpeechMatch.readings(SongSpeechMatch.trimmingPauses(simplified), language: language)
            var votes: [(offset: Double, word: Int)] = [], lineVotes: [(offset: Double, line: Int)] = []
            if heard.count >= span {
                for i in 0...(heard.count - span) {
                    for j in places[Self.key(heard, i, span)] ?? [] {
                        for k in 0..<span {
                            let offset = heard[i + k].time - tokens[j + k].time
                            guard abs(offset) <= SongSpeechMatch.reach else { continue }
                            votes.append((offset, i + k))
                            if heads.contains(j + k) { lineVotes.append((offset, j + k)) }
                        }
                    }
                }
            }
            votes.sort { ($0.offset, $0.word) < ($1.offset, $1.word) }
            let window = 2 * SongSpeechMatch.voteTolerance
            var best = (hits: 0, offset: 0.0), bins: [(hits: Int, offset: Double)] = []
            var low = 0, counts: [Int: Int] = [:]
            for high in votes.indices {
                counts[votes[high].word, default: 0] += 1
                while votes[high].offset - votes[low].offset > window {
                    let word = votes[low].word, left = (counts[word] ?? 1) - 1
                    counts[word] = left == 0 ? nil : left
                    low += 1
                }
                let middle = votes[(low + high) / 2].offset
                bins.append((counts.count, middle))
                if counts.count > best.hits { best = (counts.count, middle) }
            }
            var seen = Set<Int>(), near: [Double] = []
            lineVotes.sort { ($0.offset, $0.line) < ($1.offset, $1.line) }
            for vote in lineVotes where abs(vote.offset - best.offset) <= 1.5 * SongSpeechMatch.voteTolerance && seen.insert(vote.line).inserted {
                near.append(vote.offset)
            }
            return Vote(heard: heard.count, hits: best.hits,
                        runnerUp: bins.filter { abs($0.offset - best.offset) > window }.map(\.hits).max() ?? 0,
                        offset: best.offset, lineOffset: SongSpeechMatch.median(near) ?? best.offset, lines: near.count)
        }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: - 读音

    static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }

    private static func isIdeographic(_ token: Token) -> Bool {
        token.text.unicodeScalars.count == 1 && token.text.unicodeScalars.first.map(TranscriptSpeechMatch.isIdeographic) == true
    }

    private static func isHan(_ s: Unicode.Scalar) -> Bool {
        (0x3400...0x9FFF).contains(s.value) || (0xF900...0xFAFF).contains(s.value) || (0x20000...0x3FFFF).contains(s.value)
    }

    /// 一行没有逐字时间的歌词:字按不超过平常唱速摊在这一行里。
    private static func spread(_ text: String, from start: Double, to next: Double) -> [(time: Double, text: String)] {
        let units = TranscriptSpeechMatch.tokens([(time: 0, text: text)])
        guard !units.isEmpty else { return [] }
        let ideographic = units.filter(isIdeographic).count * 2 > units.count
        let length = min(max(0, next - start), Double(units.count) * (ideographic ? ideographSecs : wordSecs))
        return units.enumerated().map { i, unit in
            (start + length * Double(i) / Double(units.count), ideographic ? unit.text : unit.text + " ")
        }
    }

    private static func trimmingPauses(_ words: [(time: Double, text: String)]) -> [(time: Double, text: String)] {
        words.enumerated().map { i, word in
            guard i + 1 < words.count else { return word }
            let units = TranscriptSpeechMatch.tokens([(time: 0, text: word.text)])
            let longest = units.first.map(isIdeographic) == true ? heardIdeographSecs * Double(units.count) : heardWordSecs
            return (max(word.time, words[i + 1].time - longest), word.text)
        }
    }

    static func readings(_ words: [(time: Double, text: String)], language: Language) -> [Token] {
        if language == .japanese { return morae(words) }
        var cache: [String: String] = [:]
        return TranscriptSpeechMatch.tokens(words.map { word in
            (time: word.time, text: word.text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: ""))
        }).map { token in
            guard let scalar = token.text.unicodeScalars.first, token.text.unicodeScalars.count == 1, isHan(scalar) else { return token }
            if let known = cache[token.text] { return Token(time: token.time, text: known) }
            let latin = (token.text.applyingTransform(.mandarinToLatin, reverse: false) ?? token.text)
                .folding(options: .diacriticInsensitive, locale: nil).lowercased()
            cache[token.text] = latin
            return Token(time: token.time, text: latin)
        }
    }

    /// 日文整段分词转罗马音,再切成一拍一拍;时间在词里均摊。
    private static func morae(_ words: [(time: Double, text: String)]) -> [Token] {
        var text = "", times: [Double] = []
        for (i, word) in words.enumerated() {
            let count = word.text.utf16.count
            guard count > 0 else { continue }
            let units = Double(count), next = i + 1 < words.count ? words[i + 1].time : word.time + 0.2 * units
            let length = min(max(0.02, next - word.time), 0.5 * units)
            for k in 0..<count { times.append(word.time + length * Double(k) / units) }
            text += word.text
        }
        guard !times.isEmpty else { return [] }
        let source = text as CFString
        guard let tokenizer = CFStringTokenizerCreate(nil, source, CFRangeMake(0, CFStringGetLength(source)), kCFStringTokenizerUnitWord,
                                                      Locale(identifier: "ja_JP") as CFLocale) else { return [] }
        var out: [Token] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            else { continue }
            var beats: [String] = [], beat = ""
            for letter in latin.folding(options: .diacriticInsensitive, locale: nil).lowercased() where letter.isASCII && letter.isLetter {
                beat.append(letter)
                if "aeiou".contains(letter) { beats.append(beat); beat = "" }
            }
            if !beat.isEmpty { beats.append(beat) }
            guard !beats.isEmpty else { continue }
            let start = times[min(range.location, times.count - 1)], end = range.location + range.length
            let next = end < times.count ? times[end] : start + 0.2 * Double(beats.count)
            let length = min(max(0.02, next - start), 0.6 * Double(beats.count))
            for (k, beat) in beats.enumerated() { out.append(Token(time: start + length * Double(k) / Double(beats.count), text: beat)) }
        }
        return out
    }
}
