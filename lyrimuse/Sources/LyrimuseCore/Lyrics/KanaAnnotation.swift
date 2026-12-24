import Foundation
import LyrimuseCoreBase

/// 酷狗歌词自带的**假名标注**(furigana)——汉字该怎么读,由歌词源直接给出,不用再让
/// 形态分析器在多个合法读音里挑。
///
/// 为什么需要:CFStringTokenizer 只能给一个"词典里的某个读音",遇到多音词就未必是这首歌
/// 里唱的那个。实测对比 Apple Music:「明日」我们读 asu、Apple 读
/// ashita —— 两个都是这个词的合法读音,分词器无从判断。而酷狗的 LRC 里**明明白白写着**
/// 这里念 あした,只是这个标签一直没人读。
///
/// ## 格式(逆向 + 全曲对齐校验坐实)
///
/// LRC 里有一行 `[kana:...]`,内容是一串 `<单个数字><读音假名>` 条目:
///
///     [kana:1111 1う1た1だ1し …… 2あ(43121,327)し(43448,344)た(43792,504)1い(45296,241)ま……]
///
///   - 数字是**单个**数字(不是多位数),表示这条读音覆盖几个待标字符;
///   - 读音里可能夹着 `(起始毫秒,时长)`,是逐音节的时间戳(本类型目前只取文字,时间戳留着
///     以后做逐音节填色);
///   - 读音为空表示这几个字没有标注。
///
/// 条目按顺序对齐正文里的**标注单元**(`annotationUnits`),**不是**逐字覆盖全文 ——
/// 假名/拉丁字母/标点都不占条目。单元是一个汉字(含兼容汉字区)、`々` `〆` `ヶ`,或者一串连着的数字
/// (半角、全角都算,整串一个单元,读音常为空)。漏算任何一类都会从那个字开始整体错位,后面全歪,
/// 总数校验对不上整份弃用。见 10 章决策 71。
///
/// `2あした` 这条正是关键:数字 2 表示这个读音覆盖**两个**汉字(明+日),这是分词器给不出
/// 的信息。
///
/// ## 严格性
///
/// 对不齐就**整份弃用**、退回形态分析。半对半错地标歪比不标更糟:用户没法一眼看出哪一行
/// 的读音被串了,只会觉得这个功能不可信。
public struct KanaAnnotation {
    /// 一行里的一处标注:范围是这一行内的 UTF-16 区间。
    public struct Mark: Equatable {
        public let utf16Start: Int
        public let utf16Length: Int
        public let reading: String
        /// 用户手改的读音:比歌词括号里写的唱法(`Romanizer.glossedLine`)优先;源标注、借来的标注排在括号后面。
        public let fromUser: Bool
        public var utf16End: Int { utf16Start + utf16Length }

        public init(utf16Start: Int, utf16Length: Int, reading: String, fromUser: Bool = false) {
            self.utf16Start = utf16Start
            self.utf16Length = utf16Length
            self.reading = reading
            self.fromUser = fromUser
        }

        public func writtenByUser() -> Mark {
            Mark(utf16Start: utf16Start, utf16Length: utf16Length, reading: reading, fromUser: true)
        }
    }

    /// 行文本 → 这一行的标注。按行文本索引而不是行号:逐字歌词(YRC)的行集合跟 LRC 的
    /// 行集合不一定一一对应,用文本对得上就行。同一句重复出现时读音也一样,后写覆盖前写
    /// 没有影响。
    private let byLine: [String: [Mark]]
    /// 从标了的行里学到的读音,给没标的行用(`learnedMarks`):键见 `learnedKeys`,值是这一段里各处标注,偏移相对段首。
    private let learned: [String: [Mark]]

    private init(byLine: [String: [Mark]]) {
        self.byLine = byLine
        self.learned = Self.learn(byLine)
    }

    /// 这一行的标注:标注里有这一行就用它,没有就用同一首歌里学到的读音。
    public func marks(forLine line: String) -> [Mark] { byLine[line] ?? learnedMarks(line) }
    public var isEmpty: Bool { byLine.isEmpty }

    /// 正文自己带 `[kana:]` 就用它;不带、或对不齐时用引擎从别的源借来的那份(`lyrics_kana`,格式同样是一行
    /// `[kana:]` 加若干正文行)。donor 要跟正文做过同样的文字变换(同形异码字、日文汉字修回、简繁),行文字才对得上。
    public static func parse(lrc: String, donor: String) -> KanaAnnotation? {
        parse(lrc: lrc) ?? (donor.isEmpty ? nil : parse(lrc: donor))
    }

    /// 同上,再把用户在歌词管理里手改的那份(`lyrics_kana_user`,格式同 donor)逐行盖上去:用户标了的行用用户的。
    /// 推开按盖完的那份学。user 要跟正文做过同样的文字变换,理由同 donor。
    public static func parse(lrc: String, donor: String, user: String) -> KanaAnnotation? {
        let base = parse(lrc: lrc, donor: donor)
        guard !user.isEmpty, let mine = parse(lrc: user) else { return base }
        return KanaAnnotation(byLine: (base?.byLine ?? [:]).merging(mine.byLine.mapValues { $0.map { $0.writtenByUser() } }) { _, new in new })
    }

    /// 这一份里明确标了的行(不含推开学到的)。
    public var annotatedLines: [String: [Mark]] { byLine }

    /// 需要标注的字符:汉字,以及叠字符号 `々`(它不在 CJK 统一表意文字区里,单独算)。
    public static func needsAnnotation(_ c: Character) -> Bool {
        if c == "々" { return true }
        return c.unicodeScalars.contains { CharacterSet.ideographicHan.contains($0) }
    }

    /// 跟 `[kana:]` 条目对齐时单独占一个单元的字符:待标字之外,还有 `〆` `ヶ` 和兼容汉字区。
    /// 引擎 lyricsfile.go 的 kanaAlignBase 是它的镜像,两边必须同步改。
    static func isAlignmentBase(_ c: Character) -> Bool {
        if needsAnnotation(c) || c == "〆" || c == "ヶ" { return true }
        return c.unicodeScalars.contains { (0xF900...0xFAFF).contains($0.value) }
    }

    /// 半角、全角数字。连着的一串在对齐时算一个单元。
    static func isAlignmentDigit(_ c: Character) -> Bool {
        guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return false }
        return (0x30...0x39).contains(v) || (0xFF10...0xFF19).contains(v)
    }

    /// 一行里的标注单元(行内 UTF-16 区间),按先后。
    static func annotationUnits(in line: String) -> [(start: Int, end: Int)] {
        var out: [(start: Int, end: Int)] = []
        var pos = 0
        var inDigits = false
        for ch in line {
            let w = utf16Width(ch)
            if isAlignmentDigit(ch) {
                if inDigits { out[out.count - 1].end += w } else { out.append((pos, pos + w)) }
                inDigits = true
            } else {
                inDigits = false
                if isAlignmentBase(ch) { out.append((pos, pos + w)) }
            }
            pos += w
        }
        return out
    }

    /// 从整份 LRC 里解析。没有 `[kana:]` 标签、或对不齐时返回 nil。
    public static func parse(lrc: String) -> KanaAnnotation? {
        guard let raw = kanaTag(in: lrc) else { return nil }
        let entries = parseEntries(raw)
        guard !entries.isEmpty else { return nil }

        var lines = bodyLines(of: lrc)
        // 先做总数校验 —— 对不上就整份弃用,不冒着"从某一行开始全歪"的风险硬塞。
        // 正文行首的演唱者标签(如「合：」)可能不在条目里:总数对不上时剥掉行首标签再对一次,对上才用。
        let total = entries.reduce(0, { $0 + $1.count })
        func need(_ lines: [String]) -> Int { lines.reduce(0) { $0 + annotationUnits(in: $1).count } }
        if need(lines) != total {
            lines = lines.map { line in
                guard let (_, rest, _) = LyricDuet.splitLabel(line), !rest.isEmpty else { return line }
                return rest
            }
        }
        guard need(lines) == total, total > 0 else { return nil }

        var byLine: [String: [Mark]] = [:]
        var entryIdx = 0
        var pendingInEntry = 0 // 当前条目还剩几个单元没消费(跨行的整词标注)
        for line in lines {
            var marks: [Mark] = []
            // 一条读音可能覆盖好几个单元(「明日」→ あした),这几个单元连同夹在中间的字并成一个 Mark。
            var open: (start: Int, end: Int)?
            func close() {
                if let o = open, !entries[entryIdx].reading.isEmpty {
                    marks.append(Mark(utf16Start: o.start, utf16Length: o.end - o.start, reading: entries[entryIdx].reading))
                }
                open = nil
            }
            for unit in annotationUnits(in: line) {
                if pendingInEntry == 0 {
                    guard entryIdx < entries.count else { return nil }
                    pendingInEntry = entries[entryIdx].count
                }
                open = (open?.start ?? unit.start, unit.end)
                pendingInEntry -= 1
                if pendingInEntry == 0 {
                    close()
                    entryIdx += 1
                }
            }
            // 这条标注跨到了下一行(理论上不该发生):这一行先标上,剩下的单元留给下一行继续消费
            if open != nil { close() }
            if !marks.isEmpty { byLine[line] = marks }
        }
        // 显示的行剥掉了行首的演唱者标签:按剥掉之后的文字另登记一份,偏移挪到标签之后。
        for line in lines {
            guard let marks = byLine[line], let (_, rest, prefixCount) = LyricDuet.splitLabel(line),
                  !rest.isEmpty, byLine[rest] == nil else { continue }
            let offset = line.prefix(prefixCount).utf16.count
            let shifted = marks.filter { $0.utf16Start >= offset }
                .map { Mark(utf16Start: $0.utf16Start - offset, utf16Length: $0.utf16Length, reading: $0.reading) }
            if !shifted.isEmpty { byLine[rest] = shifted }
        }
        guard !byLine.isEmpty else { return nil }
        return KanaAnnotation(byLine: byLine)
    }

    // MARK: - 同一首歌里推开

    /// 一段连着的待标字。start / end 是行内 UTF-16 偏移,next 是紧跟在后面的那个字符。
    private struct Run {
        let start: Int
        let end: Int
        let text: String
        let next: Character?
    }

    private static func runs(in line: String) -> [Run] {
        var out: [Run] = []
        var pos = 0
        var start = -1
        var text = ""
        for ch in line {
            if needsAnnotation(ch) {
                if start < 0 {
                    start = pos
                    text = ""
                }
                text.append(ch)
            } else if start >= 0 {
                out.append(Run(start: start, end: pos, text: text, next: ch))
                start = -1
            }
            pos += utf16Width(ch)
        }
        if start >= 0 { out.append(Run(start: start, end: pos, text: text, next: nil)) }
        return out
    }

    /// 学读音用的键,按先后查:这一段字加紧跟的平假名(送假名、助词定了读法:「光る」ひか、「光を」ひかり),
    /// 两个字以上的再按这一段字本身记一份。单字不按本身记,否则「生きる」学到的 い 会标到「生まれ」上。
    /// 推开的取舍和实测见 10 章决策 44。
    private static func learnedKeys(_ run: Run) -> [String] {
        let next = run.next.map { c in
            c.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) } ? String(c) : ""
        } ?? ""
        let primary = run.text + "|" + next
        return run.text.count >= 2 ? [primary, run.text] : [primary]
    }

    /// 标了的行里,每一段待标字被标注整段盖住(没有标注跨出段外)的,按 `learnedKeys` 记下这段的标注;
    /// 同一个键在这首歌里标得不一样的不收。
    private static func learn(_ byLine: [String: [Mark]]) -> [String: [Mark]] {
        var seen: [String: [Mark]] = [:]
        var conflicted: Set<String> = []
        for (line, marks) in byLine {
            for run in runs(in: line) {
                guard !marks.contains(where: {
                    $0.utf16Start < run.end && $0.utf16End > run.start && ($0.utf16Start < run.start || $0.utf16End > run.end)
                }) else { continue }
                let inside = marks.filter { $0.utf16Start >= run.start && $0.utf16End <= run.end }
                    .sorted { $0.utf16Start < $1.utf16Start }
                guard inside.reduce(0, { $0 + $1.utf16Length }) == run.end - run.start else { continue }
                let relative = inside.map {
                    Mark(utf16Start: $0.utf16Start - run.start, utf16Length: $0.utf16Length, reading: $0.reading, fromUser: $0.fromUser)
                }
                for key in learnedKeys(run) {
                    if let prev = seen[key], prev != relative {
                        conflicted.insert(key)
                    } else {
                        seen[key] = relative
                    }
                }
            }
        }
        for key in conflicted { seen[key] = nil }
        return seen
    }

    private func learnedMarks(_ line: String) -> [Mark] {
        guard !learned.isEmpty else { return [] }
        var out: [Mark] = []
        for run in Self.runs(in: line) {
            guard let relative = Self.learnedKeys(run).lazy.compactMap({ self.learned[$0] }).first else { continue }
            out += relative.map {
                Mark(utf16Start: run.start + $0.utf16Start, utf16Length: $0.utf16Length, reading: $0.reading, fromUser: $0.fromUser)
            }
        }
        return out
    }

    // MARK: - 解析细节

    /// 一个 Character 占几个 UTF-16 码元 —— 原来写 `String(ch).utf16.count`,每个字符都
    /// 白造一个临时 String(性能审计,只在带 [kana:] 标注的酷狗日文歌上生效)。
    private static func utf16Width(_ c: Character) -> Int {
        var w = 0
        for scalar in c.unicodeScalars { w += scalar.value > 0xFFFF ? 2 : 1 }
        return w
    }

    // 两处都按 isNewline 切:`\r\n` 在 Swift 里是一个字符,按 "\n" 切不开 CRLF 歌词,[kana:] 那行就找不到。
    private static func kanaTag(in lrc: String) -> String? {
        // 多数歌词没有这个标签,先按字节找,找不到就不逐字切行。
        var bytes = lrc
        let mayHaveTag = bytes.withUTF8 { text in
            "[kana:".utf8.withContiguousStorageIfAvailable { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil }
        }
        if mayHaveTag == false { return nil }
        for line in lrc.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix("[kana:"), s.hasSuffix("]") else { continue }
            return String(s.dropFirst("[kana:".count).dropLast())
        }
        return nil
    }

    struct Entry: Equatable {
        let count: Int
        let reading: String
    }

    /// `<单个数字><读音>` 序列。读音里的 `(起始,时长)` 先剥掉(逐音节时间戳,暂未使用)。
    static func parseEntries(_ raw: String) -> [Entry] {
        var out: [Entry] = []
        var idx = raw.startIndex
        while idx < raw.endIndex {
            guard let digit = raw[idx].wholeNumberValue, raw[idx].isNumber else {
                idx = raw.index(after: idx) // 落单的杂字符,跳过
                continue
            }
            idx = raw.index(after: idx)
            var reading = ""
            while idx < raw.endIndex {
                let c = raw[idx]
                if c.isNumber { break }
                if c == "(" {
                    // 跳过整个 (起始,时长)
                    while idx < raw.endIndex, raw[idx] != ")" { idx = raw.index(after: idx) }
                    if idx < raw.endIndex { idx = raw.index(after: idx) }
                    continue
                }
                reading.append(c)
                idx = raw.index(after: idx)
            }
            out.append(Entry(count: max(1, digit), reading: reading))
        }
        return out
    }

    /// 正文行:带时间戳、且去掉时间戳后非空的行。跟标注对齐用的就是这一组、这个顺序。
    static func bodyLines(of lrc: String) -> [String] {
        var out: [String] = []
        for raw in lrc.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let m = lrcTimeTag.firstMatch(
                in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            _ = m
            let text = lrcTimeTag.stringByReplacingMatches(
                in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { out.append(text) }
        }
        return out
    }

    private static let lrcTimeTag = try! NSRegularExpression(
        pattern: #"\[\d{1,2}:\d{2}(?:[.:]\d{1,3})?\]"#)
}

extension CharacterSet {
    /// CJK 统一表意文字(含扩展 A)。`々` 不在其中,由 needsAnnotation 单独收。
    fileprivate static let ideographicHan: CharacterSet = {
        var s = CharacterSet()
        s.insert(charactersIn: Unicode.Scalar(0x4E00)!...Unicode.Scalar(0x9FFF)!)
        s.insert(charactersIn: Unicode.Scalar(0x3400)!...Unicode.Scalar(0x4DBF)!)
        return s
    }()
}
