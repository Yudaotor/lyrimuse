import Foundation

/// 把本机识别出的几秒词对到单集文字稿上,算出「播放位置 − 文字稿时间」差多少(插播广告的总长)。全是纯函数,selftest 覆盖。
/// 识别结果只在内存里过一遍,不落盘、不进日志。见 02 章决策 423。
public enum TranscriptSpeechMatch {
    /// 一个词:从哪一秒开始、去掉大小写和标点之后的写法。中文、日文一字一个。
    public struct Token: Equatable, Sendable {
        public let time: Double
        public let text: String
        public init(time: Double, text: String) {
            self.time = time
            self.text = text
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// 说的是文字稿里的话:播放位置比文字稿时间多出 `offset` 秒,头尾两个对上的词在播放位置 `from`～`to`。
        case program(offset: Double, from: Double, to: Double)
        /// 话说得够多,文字稿里没有:插播的广告。
        case ad
        /// 词太少(停顿、音乐)或者对得似是而非,看不出来。
        case unclear
    }

    /// 至少对上这么多个词,而且不低于识别出的词的这个比例、不低于第二像的位置的这个倍数,才认。
    public static let minimumHits = 6
    public static let minimumHitShare = 0.45
    public static let runnerUpRatio = 2.0
    /// 识别出的词少于这么多个,没对上也不说是广告。
    public static let minimumWordsForAd = 10
    /// 对上的比例低于这个才说是广告,中间地带是 `unclear`(窗口跨着广告和节目)。
    static let adHitShare = 0.25
    /// 同一个偏移允许的误差:识别的词边界、说话人停顿都会差零点几秒。
    static let voteTolerance = 0.6

    /// 按文字拆成词:空格分词的语言一词一个,汉字、假名、谚文一字一个。
    public static func tokens(_ words: [(time: Double, text: String)]) -> [Token] {
        var out: [Token] = []
        var word = "", start = 0.0
        func flush() {
            if !word.isEmpty { out.append(Token(time: start, text: word)) }
            word = ""
        }
        for (time, text) in words {
            for scalar in text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).unicodeScalars {
                if isIdeographic(scalar) {
                    flush()
                    out.append(Token(time: time, text: String(scalar)))
                } else if CharacterSet.alphanumerics.contains(scalar) {
                    if word.isEmpty { start = time }
                    word.unicodeScalars.append(scalar)
                } else if scalar.properties.isWhitespace || scalar == "-" || scalar == "—" {
                    flush()
                }
            }
        }
        flush()
        return out
    }

    /// 汉字、假名、谚文:没有空格可分词,或者空格不可靠。
    static func isIdeographic(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xAC00...0xD7AF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    /// 文字稿一次建好、反复查的索引:连着几个词 → 它们出现在哪几处。
    public struct Index: Sendable {
        public let tokens: [Token]
        /// 连着几个词算一次命中:一字一个的语言单字太常见,多要一个。
        let span: Int
        private let places: [String: [Int]]

        public init(tokens: [Token]) {
            self.tokens = tokens
            let ideographic = tokens.prefix(400).filter { $0.text.unicodeScalars.count == 1 && isIdeographic($0.text.unicodeScalars.first!) }.count
            span = ideographic * 2 > min(400, tokens.count) ? 4 : 3
            var map: [String: [Int]] = [:]
            if tokens.count >= span {
                for i in 0...(tokens.count - span) { map[Self.key(tokens, i, span), default: []].append(i) }
            }
            places = map
        }

        static func key(_ t: [Token], _ i: Int, _ n: Int) -> String {
            t[i..<(i + n)].map(\.text).joined(separator: " ")
        }

        func lookup(_ key: String) -> [Int] { places[key] ?? [] }
    }

    /// `heard` 的时间是播放位置(秒)。每一处命中投一票「差多少秒」,票最集中的那一档就是偏移。
    /// `allowed` 之外的偏移不算票:插进来的总长有上限,也不会是负的。
    public static func match(heard: [Token], index: Index, allowed: ClosedRange<Double>) -> Verdict {
        let n = index.span
        var votes: [(offset: Double, word: Int)] = []
        if heard.count >= n {
            for i in 0...(heard.count - n) {
                for j in index.lookup(Index.key(heard, i, n)) {
                    for k in 0..<n {
                        let offset = heard[i + k].time - index.tokens[j + k].time
                        if allowed.contains(offset) { votes.append((offset, i + k)) }
                    }
                }
            }
        }
        votes.sort { ($0.offset, $0.word) < ($1.offset, $1.word) }
        var best: (hits: Int, offset: Double, words: [Int]) = (0, 0, [])
        var bins: [(hits: Int, offset: Double)] = []
        var low = 0
        var counts: [Int: Int] = [:]
        for high in votes.indices {
            counts[votes[high].word, default: 0] += 1
            while votes[high].offset - votes[low].offset > 2 * voteTolerance {
                let w = votes[low].word
                if counts[w] == 1 { counts[w] = nil } else { counts[w]! -= 1 }
                low += 1
            }
            let middle = votes[(low + high) / 2].offset
            bins.append((counts.count, middle))
            if counts.count > best.hits { best = (counts.count, middle, counts.keys.sorted()) }
        }
        let runnerUp = bins.filter { abs($0.offset - best.offset) > 2 * voteTolerance }.map(\.hits).max() ?? 0
        let share = heard.isEmpty ? 0 : Double(best.hits) / Double(heard.count)
        if best.hits >= minimumHits, share >= minimumHitShare, Double(best.hits) >= runnerUpRatio * Double(runnerUp),
           let first = best.words.first, let last = best.words.last {
            return .program(offset: best.offset, from: heard[first].time, to: heard[last].time)
        }
        if heard.count >= minimumWordsForAd, share < adHitShare { return .ad }
        return .unclear
    }
}

/// 只比「哪儿在出声、哪儿停着」,看此刻的声音还像不像文字稿这一段。每次不到十毫秒,像的时候就不用识别。纯函数。
public enum TranscriptRhythm {
    /// 一格多长(秒)。
    public static let step = 0.05
    /// 低于这个相关度就不像了,识别一次再定。
    public static let suspicious = 0.25
    /// 词的起点到真声大约晚零到三格,前后都试。
    private static let lags = -2...6

    /// 文字稿每一格里有没有在说话:每个词从起点起按长短亮几格。
    public static func activity(_ tokens: [TranscriptSpeechMatch.Token]) -> [Float] {
        guard let last = tokens.last else { return [] }
        var out = [Float](repeating: 0, count: Int(last.time / step) + 40)
        for t in tokens where t.time >= 0 {
            let i = Int(t.time / step)
            let n = max(4, min(10, Int(Double(t.text.count + 1) * 1.3)))
            for k in i..<min(out.count, i + n) { out[k] = 1 }
        }
        return out
    }

    /// 一段声音按 `step` 一格的响度(dB)。倍速播放时一格对应的真实时长按倍速缩短。
    public static func levels(_ samples: [Float], sampleRate: Double, rate: Double) -> [Float] {
        let size = Int(step / max(rate, 0.1) * sampleRate)
        guard size > 0 else { return [] }
        return stride(from: 0, to: samples.count - size + 1, by: size).map { at in
            var sum: Float = 0
            for i in at..<(at + size) { sum += samples[i] * samples[i] }
            return 10 * log10(sum / Float(size) + 1e-10)
        }
    }

    /// 每格的响度(dB)跟文字稿从 `transcriptStart` 秒起那一段的相关度,-1…1。文字稿这一段几乎没有起伏、
    /// 或者超出范围时为 nil(比不了)。
    public static func score(levels: [Float], activity: [Float], transcriptStart: Double) -> Double? {
        guard levels.count >= 40 else { return nil }
        let sorted = levels.sorted()
        func percentile(_ p: Double) -> Float { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let low = percentile(0.10), high = percentile(0.95)
        guard high - low > 3 else { return nil }
        let threshold = low + 0.35 * (high - low)
        let voiced = levels.map { $0 > threshold ? Float(1) : 0 }
        let start = Int((transcriptStart / step).rounded())
        var best: Double?
        for lag in lags {
            let at = start - lag
            guard at >= 0, at + voiced.count <= activity.count else { continue }
            guard let r = correlation(voiced, activity[at..<(at + voiced.count)]) else { continue }
            best = max(best ?? -1, r)
        }
        return best
    }

    private static func correlation(_ a: [Float], _ b: ArraySlice<Float>) -> Double? {
        let n = Double(a.count)
        var sa = 0.0, sb = 0.0, sab = 0.0
        var j = b.startIndex
        for x in a {
            let y = Double(b[j]), x = Double(x)
            sa += x; sb += y; sab += x * y
            j += 1
        }
        // 两列都只有 0 和 1,平方和就是和。
        let va = sa - sa * sa / n, vb = sb - sb * sb / n
        guard va > 1, vb > 1 else { return nil }
        return (sab - sa * sb / n) / (va * vb).squareRoot()
    }
}
