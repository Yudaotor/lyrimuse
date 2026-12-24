import CryptoKit
import Foundation
import LyrimuseCoreBase

/// 用户在歌词管理里手改的读音(10 章决策 119)。
///
/// - 振假名用青空文库那种写法编辑:`明日《あした》の空《そら》`,读音写在《》里,标在紧挨着的那段汉字上;要从别处起标
///   (标注里夹着假名)时在起点写 `｜`:`｜取り扱《とりあつか》い`。存成跟借来的标注同一种格式(`[kana:]` 加改过的那些行,
///   条目缓存字段 `lyrics_kana_user`),播放时逐行盖在歌词源自带的、借来的标注上。
/// - 罗马音:按句认,`lyrics_roma_user` 里指纹对得上的那几句(`userLines`)是用户写的,日文逐字行的逐词读音按它标
///   (`segments(_:adoptingReading:)`),对不上就退回整行显示。
public enum UserReading {
    // MARK: - 振假名标注

    /// 一行加它各段读音 → 标注文本。标注从一段汉字的开头起、整段盖住时直接写《》,否则在起点补 `｜`。
    public static func furiganaMarkup(_ line: String, marks: [KanaAnnotation.Mark]) -> String {
        let units = Array(line.utf16)
        var out = ""
        var cursor = 0
        func text(_ from: Int, _ to: Int) -> String {
            String(utf16CodeUnits: Array(units[from ..< to]), count: to - from)
        }
        for mark in marks.sorted(by: { $0.utf16Start < $1.utf16Start }) {
            guard mark.utf16Start >= cursor, mark.utf16End <= units.count, !mark.reading.isEmpty else { continue }
            out += text(cursor, mark.utf16Start)
            let body = text(mark.utf16Start, mark.utf16End)
            let before = mark.utf16Start > 0 ? text(0, mark.utf16Start).last : nil
            let needsBar = before.map(KanaAnnotation.isAlignmentBase) == true
                || !body.allSatisfy(KanaAnnotation.isAlignmentBase)
            out += (needsBar ? "｜" : "") + body + "《" + mark.reading + "》"
            cursor = mark.utf16End
        }
        return out + text(cursor, units.count)
    }

    /// 标注文本 → 去掉标注的正文和各段读音。写法不对时返回 nil:《》没配对、读音不是假名、标注起止不在汉字上、
    /// 一段标注盖了超过 9 个字(`[kana:]` 每条只有一位数字)。读音留空(`明日《》`)= 这段交给分词器。
    /// `asciiBar`:半角 `|` 也当起点记号;正文里本来就有 `|` 的行传 false。
    public static func parseFuriganaMarkup(_ markup: String, asciiBar: Bool = false) -> (text: String, marks: [KanaAnnotation.Mark])? {
        var text = ""
        var marks: [KanaAnnotation.Mark] = []
        var explicitStart: Int?
        var reading: String?
        // 上一处标注标到哪儿:紧挨着的下一处不写起点时从这里往后算(「今日《きょう》明日《あした》」是两处)。
        var closed = 0
        for ch in markup {
            if var r = reading {
                if ch == "》" {
                    guard let mark = closeMark(text: text, after: closed, explicitStart: explicitStart, reading: r) else { return nil }
                    if !mark.reading.isEmpty { marks.append(mark) }
                    closed = mark.utf16End
                    reading = nil
                    explicitStart = nil
                } else {
                    guard ch != "《", ch != "｜" else { return nil }
                    r.append(ch)
                    reading = r
                }
                continue
            }
            switch ch {
            case "｜":
                explicitStart = text.utf16.count
            case "|" where asciiBar:
                explicitStart = text.utf16.count
            case "《":
                reading = ""
            case "》":
                return nil
            default:
                text.append(ch)
            }
        }
        guard reading == nil, explicitStart == nil else { return nil }
        return (text, marks)
    }

    private static func closeMark(text: String, after closed: Int, explicitStart: Int?, reading: String) -> KanaAnnotation.Mark? {
        let trimmed = reading.trimmingCharacters(in: .whitespaces)
        guard trimmed.allSatisfy(isKana) else { return nil }
        let end = text.utf16.count
        let start: Int
        if let explicitStart {
            start = explicitStart
        } else {
            // 紧挨着的那段汉字(标注单元),不越过上一处标注。
            var pos = end
            for ch in text.reversed() {
                guard pos > closed, KanaAnnotation.isAlignmentBase(ch) else { break }
                pos -= ch.utf16.count
            }
            start = pos
        }
        let units = KanaAnnotation.annotationUnits(in: text).filter { $0.start >= start && $0.end <= end }
        guard let first = units.first, let last = units.last, first.start == start, last.end == end,
              units.count <= 9 else { return nil }
        return KanaAnnotation.Mark(utf16Start: start, utf16Length: end - start, reading: trimmed)
    }

    private static func isKana(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { s in
            (0x3041...0x309F).contains(s.value) || (0x30A0...0x30FF).contains(s.value) || (0x31F0...0x31FF).contains(s.value)
        }
    }

    /// 这一行现在显示的汉字读音:先用标注(用户的、歌词源自带的、借来的、同一首歌里推开的),没标的那几段用分词器的读音,
    /// 去掉送假名、夹在前面的假名(`Romanizer.furigana` 同一口径)。编辑振假名时拿它预填。
    public static func effectiveMarks(_ line: String, annotation: KanaAnnotation?) -> [KanaAnnotation.Mark] {
        let segments = Romanizer.japaneseSegments(line, marks: annotation?.marks(forLine: line) ?? [], songLooksJapanese: true)
        let units = Array(line.utf16)
        var out: [KanaAnnotation.Mark] = []
        for seg in segments {
            guard let kana = seg.kana, !kana.isEmpty, seg.utf16End <= units.count else { continue }
            let piece = String(utf16CodeUnits: Array(units[seg.utf16Start ..< seg.utf16End]), count: seg.utf16Length)
            guard let span = furiganaSpan(piece, reading: kana) else { continue }
            out.append(KanaAnnotation.Mark(utf16Start: seg.utf16Start + span.head,
                                           utf16Length: seg.utf16Length - span.head - span.tail, reading: span.core))
        }
        return out
    }

    /// 编辑振假名时这一句的底稿:有汉字的句子写成标注文本,读音是现在显示的那份;标注写不进去的那一段(「B級」这种起点不在汉字
    /// 上的)不标。没有汉字、或者正文自己就带《》｜、写出来解析不回去的,给空串。
    public static func furiganaDraft(_ line: String, annotation: KanaAnnotation?) -> String {
        guard line.contains(where: KanaAnnotation.needsAnnotation) else { return "" }
        let units = KanaAnnotation.annotationUnits(in: line)
        let marks = effectiveMarks(line, annotation: annotation).filter { mark in
            let covered = units.filter { $0.start >= mark.utf16Start && $0.end <= mark.utf16End }
            return covered.first?.start == mark.utf16Start && covered.last?.end == mark.utf16End && covered.count <= 9
                && mark.reading.allSatisfy(isKana)
        }
        let markup = furiganaMarkup(line, marks: marks)
        guard let parsed = parseFuriganaMarkup(markup), parsed.text == line, parsed.marks == marks else { return "" }
        return markup
    }

    /// `Romanizer.furigana` 剥掉的首尾假名各占几个 UTF-16 单位(假名都在基本平面,一个字一个单位)。
    static func furiganaSpan(_ text: String, reading: String) -> (head: Int, tail: Int, core: String)? {
        guard let core = Romanizer.furigana(text, reading: reading) else { return nil }
        let t = Array(Romanizer.hiragana(text)), r = Array(Romanizer.hiragana(reading))
        var head = 0
        while head < t.count, head < r.count, t[head] == r[head], !KanaAnnotation.needsAnnotation(t[head]) { head += 1 }
        var tail = 0
        while tail < t.count - head, tail < r.count - head, t[t.count - 1 - tail] == r[r.count - 1 - tail],
              !KanaAnnotation.needsAnnotation(t[t.count - 1 - tail]) { tail += 1 }
        return (head, tail, core)
    }

    /// 各行的标注 → `lyrics_kana_user` 那份小 LRC:一行 `[kana:]` 加这些行(时间戳是占位)。一行里没标的单元写空读音;
    /// 一处标注都没有的行不写。
    public static func userKanaLRC(_ lines: [(text: String, marks: [KanaAnnotation.Mark])]) -> String {
        var tag = "", body = ""
        var seen = Set<String>()
        for (text, marks) in lines where !marks.isEmpty && seen.insert(text).inserted {
            var entries = ""
            var pending: (count: Int, mark: KanaAnnotation.Mark)?
            for unit in KanaAnnotation.annotationUnits(in: text) {
                if let open = pending {
                    pending = (open.count + 1, open.mark)
                    if unit.end == open.mark.utf16End {
                        entries += "\(open.count + 1)\(open.mark.reading)"
                        pending = nil
                    }
                    continue
                }
                if let mark = marks.first(where: { $0.utf16Start == unit.start }) {
                    if unit.end == mark.utf16End {
                        entries += "1\(mark.reading)"
                    } else {
                        pending = (1, mark)
                    }
                } else {
                    entries += "1"
                }
            }
            guard pending == nil else { continue }
            tag += entries
            body += "\n[00:00.00]" + text
        }
        return body.isEmpty ? "" : "[kana:" + tag + "]" + body
    }

    /// 改过振假名的一行按新读音算的罗马音(跟播放时现算同一个函数)。
    public static func romaji(_ line: String, marks: [KanaAnnotation.Mark]) -> String? {
        lineRomaji(line, marks: marks.map { $0.writtenByUser() })
    }

    /// 一行按这几处标注算的罗马音,标注是谁写的照它自己记的。
    static func lineRomaji(_ line: String, marks: [KanaAnnotation.Mark]) -> String? {
        Romanizer.lineReading(line, songLooksJapanese: true, songScript: .japanese,
                              segments: Romanizer.japaneseSegments(line, marks: marks, songLooksJapanese: true),
                              japaneseLine: true)
    }

    // MARK: - 用户写的罗马音

    /// 一句读音(去掉时间戳和首尾空白)的指纹。引擎 userkana.go 的 romaLineDigest 是它的镜像,两边要同步改。
    public static func romaLineDigest(_ text: String) -> String {
        SHA256.hash(data: Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)).prefix(4)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 读音 `roma` 里哪几句是用户手改过的:`digests` 是条目的 `lyrics_roma_user`(空格隔开的指纹)。
    public static func userLines(roma: String, digests: String) -> [String] {
        let known = Set(digests.split(separator: " ").map(String.init))
        guard !known.isEmpty else { return [] }
        return LRCParser.parse(roma).map(\.text).filter { known.contains(romaLineDigest($0)) }
    }

    /// 用户写的一行罗马音按字母切开,换进日文分词片段,逐词读音按它标。用户和歌词源的断词常跟分词器不同(「boku ga」/
    /// 「bokuga」、「wo」/「o」),所以不比词:找一种切法,让每段跟那个片段原来的读音改动最少,差不多时切在用户写的空格上。
    /// 标点片段照旧,单独的促音片段并进后一段。整行差得太多(改动超过六成字母)时返回 nil,调用方退回整行显示。
    public static func segments(_ segs: [Romanizer.JapaneseSegment], adoptingReading written: String)
        -> [Romanizer.JapaneseSegment]?
    {
        let chars = Array(written)
        let at = chars.indices.filter { chars[$0].isLetter || chars[$0].isNumber }
        let letters = at.map { folded(chars[$0]) }
        let voiced: [(index: Int, letters: [String])] = segs.enumerated().compactMap { i, seg in
            let own = seg.latin.replacingOccurrences(of: "~tsu", with: "").filter { $0.isLetter || $0.isNumber }.map(folded)
            return own.isEmpty ? nil : (i, own)
        }
        let n = letters.count
        guard !voiced.isEmpty, n >= voiced.count else { return nil }
        // best[j]:前几个片段正好用掉前 j 个字母的最少改动;from[片段][j]:这一段从第几个字母起。
        let far = Double.infinity
        var best = [Double](repeating: far, count: n + 1)
        best[0] = 0
        var from: [[Int]] = []
        for (_, own) in voiced {
            var next = [Double](repeating: far, count: n + 1)
            var start = [Int](repeating: 0, count: n + 1)
            for k in 0 ..< n where best[k] < far {
                var row = Array(0 ... own.count)
                for j in k + 1 ... min(n, k + own.count * 3 + 6) {
                    var diagonal = row[0]
                    row[0] = j - k
                    for m in 1 ... own.count {
                        let swap = diagonal + (own[m - 1] == letters[j - 1] ? 0 : 1)
                        diagonal = row[m]
                        row[m] = min(swap, row[m] + 1, row[m - 1] + 1)
                    }
                    let onGap = j == n || at[j] > at[j - 1] + 1
                    let cost = best[k] + Double(row[own.count]) + (onGap ? 0 : 0.25)
                    if cost < next[j] {
                        next[j] = cost
                        start[j] = k
                    }
                }
            }
            best = next
            from.append(start)
        }
        let size = max(n, voiced.reduce(0) { $0 + $1.letters.count })
        guard best[n] <= Double(size) * 0.6 else { return nil }
        var pieces: [Int: String] = [:]
        var end = n
        for i in voiced.indices.reversed() {
            let begin = from[i][end]
            pieces[voiced[i].index] = String(chars[at[begin] ... at[end - 1]])
            end = begin
        }
        return segs.enumerated().compactMap { i, seg in
            guard let piece = pieces[i] else { return seg.latin.contains("~tsu") ? nil : seg }
            return Romanizer.JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length, latin: piece, kana: seg.kana)
        }
    }

    /// 比字母用:不分大小写、不分长音符号。
    private static func folded(_ c: Character) -> String {
        String(c).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// 歌词管理存盘时怎么处理振假名那一列(10 章决策 119)。
public enum LyricsKanaEdit {
    public enum Outcome: Equatable {
        /// 第几句(正文里不算空行的第几句,从 1 起)写法不对。
        case invalid(line: Int)
        /// 要交的 `lyrics_kana_user` 整份;读音那一列重算过的正文(nil = 不用改)。
        case resolved(user: String, romaBody: String?)
    }

    /// - kana / kanaBase:振假名那一列现在的 / 打开编辑时的;main:正文现在的(逐字歌词是逐字拼出来的那份)。
    /// - storedUser:条目里原来的 `lyrics_kana_user`,没改的句子照留,正文里没有了的句子去掉。
    /// - roma / romaBase:读音那一列现在的 / 打开时的正文。改过振假名的句子,读音那一行这次没手改的,按新读音重算
    ///   (`UserReading.romaji`);roma 为 nil 或空时不重算。
    /// 改过的句子清空(或一处读音都不留)= 去掉这一句的手改,回到原来的读音。读音那一行正是照旧手改算出来的才跟着退回,
    /// 退到 `lrc` 自带的、`donor` 借来的标注(播放时用的同一份),都没有就用分词器的;用户另写的罗马字不动。
    public static func resolve(kana: LyricsEditableLines, kanaBase: LyricsEditableLines, main: LyricsEditableLines,
                               storedUser: String, roma: String?, romaBase: String,
                               lrc: String = "", donor: String = "") -> Outcome {
        // 存着的行、标注都按去掉首尾空白的文字认(同 KanaAnnotation.bodyLines)。
        func key(_ line: LyricsEditableLines.Line) -> String { line.text.trimmingCharacters(in: .whitespaces) }
        let before = KanaAnnotation.parse(lrc: storedUser)?.annotatedLines ?? [:]
        var user = before
        var owner: [Int: Int] = [:]
        for (m, k) in kana.pairing(to: main) { owner[k] = m }
        var fresh: [String: [KanaAnnotation.Mark]] = [:]
        var dropped: [String: [KanaAnnotation.Mark]] = [:]
        // 同一句唱几遍的共用一份手改,一处改、一处清空时后一处算数。
        func drop(_ text: String) {
            user[text] = nil
            fresh[text] = nil
            dropped[text] = before[text]
        }
        for k in kana.textChangedIndices(from: kanaBase) {
            let markup = kana.lines[k].text.trimmingCharacters(in: .whitespaces)
            guard let m = owner[k] else {
                if markup.isEmpty { continue }
                return .invalid(line: lineNumber(of: nil, in: main, fallback: k))
            }
            let text = key(main.lines[m])
            if markup.isEmpty {
                drop(text)
                continue
            }
            guard let parsed = UserReading.parseFuriganaMarkup(markup, asciiBar: !text.contains("|")),
                  parsed.text == text else {
                return .invalid(line: lineNumber(of: m, in: main, fallback: k))
            }
            if parsed.marks.isEmpty {
                drop(text)
            } else {
                user[text] = parsed.marks
                fresh[text] = parsed.marks
                dropped[text] = nil
            }
        }
        var seen = Set<String>()
        let ordered = main.lines.map(key).filter { user[$0] != nil && seen.insert($0).inserted }
        let stored = UserReading.userKanaLRC(ordered.map { ($0, user[$0] ?? []) })
        guard let roma, !roma.isEmpty, !fresh.isEmpty || !dropped.isEmpty else { return .resolved(user: stored, romaBody: nil) }
        let annotation = dropped.isEmpty ? nil : KanaAnnotation.parse(lrc: lrc, donor: donor, user: stored)
        let original = LyricsEditableLines(body: roma)
        var lines = original
        let handEdited = Set(original.textChangedIndices(from: LyricsEditableLines(body: romaBase)))
        let pairs = original.pairing(to: main)
        for (m, line) in main.lines.enumerated() {
            let text = key(line)
            guard let r = pairs[m], !handEdited.contains(r) else { continue }
            let reading: String?
            if let marks = fresh[text] {
                reading = UserReading.romaji(text, marks: marks)
            } else if let old = dropped[text],
                      UserReading.romaji(text, marks: old) == original.lines[r].text.trimmingCharacters(in: .whitespaces) {
                reading = UserReading.lineRomaji(text, marks: annotation?.marks(forLine: text) ?? [])
            } else {
                continue
            }
            if let reading { lines = lines.replacing(r, text: reading) }
        }
        return .resolved(user: stored, romaBody: lines == original ? nil : lines.joined)
    }

    private static func lineNumber(of mainIndex: Int?, in main: LyricsEditableLines, fallback: Int) -> Int {
        guard let mainIndex else { return fallback + 1 }
        return main.lines[...mainIndex].filter { !$0.isBlank }.count
    }
}
