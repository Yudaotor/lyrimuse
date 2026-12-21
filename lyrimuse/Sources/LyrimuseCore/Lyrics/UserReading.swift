import Foundation

/// 用户在歌词管理里手改的读音(10 章决策 119)。
///
/// - 振假名用青空文库那种写法编辑:`明日《あした》の空《そら》`,读音写在《》里,标在紧挨着的那段汉字上;要从别处起标
///   (标注里夹着假名)时在起点写 `｜`:`｜取り扱《とりあつか》い`。存成跟借来的标注同一种格式(`[kana:]` 加改过的那些行,
///   条目缓存字段 `lyrics_kana_user`),播放时逐行盖在歌词源自带的、借来的标注上。
/// - 罗马音:条目的读音是用户写的(`lyrics_roma_user` 指纹对得上)时,日文逐字行的逐词读音按用户写的那行标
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
    public static func parseFuriganaMarkup(_ markup: String) -> (text: String, marks: [KanaAnnotation.Mark])? {
        var text = ""
        var marks: [KanaAnnotation.Mark] = []
        var explicitStart: Int?
        var reading: String?
        for ch in markup {
            if var r = reading {
                if ch == "》" {
                    guard let mark = closeMark(text: text, explicitStart: explicitStart, reading: r) else { return nil }
                    if !mark.reading.isEmpty { marks.append(mark) }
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
            case "｜", "|":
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

    private static func closeMark(text: String, explicitStart: Int?, reading: String) -> KanaAnnotation.Mark? {
        let trimmed = reading.trimmingCharacters(in: .whitespaces)
        guard trimmed.allSatisfy(isKana) else { return nil }
        let end = text.utf16.count
        let start: Int
        if let explicitStart {
            start = explicitStart
        } else {
            // 紧挨着的那段汉字(标注单元)。
            var pos = end
            for ch in text.reversed() {
                guard KanaAnnotation.isAlignmentBase(ch) else { break }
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
            guard let kana = seg.kana, seg.utf16End <= units.count else { continue }
            let piece = String(utf16CodeUnits: Array(units[seg.utf16Start ..< seg.utf16End]), count: seg.utf16Length)
            guard let span = furiganaSpan(piece, reading: kana) else { continue }
            out.append(KanaAnnotation.Mark(utf16Start: seg.utf16Start + span.head,
                                           utf16Length: seg.utf16Length - span.head - span.tail, reading: span.core))
        }
        return out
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
        Romanizer.lineReading(line, songLooksJapanese: true, songScript: .japanese,
                              segments: Romanizer.japaneseSegments(line, marks: marks, songLooksJapanese: true),
                              japaneseLine: true)
    }

    // MARK: - 用户写的罗马音逐词对回

    /// 用户写的整行罗马音换进日文分词片段,逐词读音按它标。先把片段拼成整行读音(`Romanizer.readingFromSegments`)的每个词
    /// 对回片段:按字母比,标点不算,连着的同一个字母当一个(促音并词「to~tsu」「ta」→「totta」);再按词的先后换成用户写的。
    /// 跟拼出来的一样时原样返回;词数不同、对不上、或者改了的词横跨几个片段时返回 nil(调用方退回整行显示)。
    public static func segments(_ segs: [Romanizer.JapaneseSegment], adoptingReading written: String, line: String)
        -> [Romanizer.JapaneseSegment]?
    {
        guard let computed = Romanizer.readingFromSegments(segs, original: line) else { return nil }
        let wanted = words(written), have = words(computed)
        if wanted == have { return segs }
        guard wanted.count == have.count, !have.isEmpty else { return nil }
        // 每个片段的词按先后归到整行读音的第几个词。
        var owner: [[Int]] = Array(repeating: [], count: have.count)
        var index = 0
        var acc = ""
        for (s, seg) in segs.enumerated() {
            for token in words(seg.latin) {
                let letters = squeezed(token.replacingOccurrences(of: "~tsu", with: ""))
                guard !letters.isEmpty else { continue }
                while index < have.count, squeezed(have[index]).isEmpty { index += 1 }
                guard index < have.count else { return nil }
                acc = squeezed(acc + letters)
                let target = squeezed(have[index])
                if !owner[index].contains(s) { owner[index].append(s) }
                if acc == target {
                    index += 1
                    acc = ""
                } else if !target.hasPrefix(acc) {
                    return nil
                }
            }
        }
        guard acc.isEmpty else { return nil }
        var latin: [Int: [String]] = [:]
        for (i, owners) in owner.enumerated() where !owners.isEmpty {
            if owners.count > 1 {
                guard wanted[i] == have[i] else { return nil }
                continue
            }
            latin[owners[0], default: []].append(wanted[i])
        }
        return segs.enumerated().map { s, seg in
            guard let replaced = latin[s], owner.allSatisfy({ !$0.contains(s) || $0.count == 1 }) else { return seg }
            return Romanizer.JapaneseSegment(utf16Start: seg.utf16Start, utf16Length: seg.utf16Length,
                                             latin: replaced.joined(separator: " "), kana: seg.kana)
        }
    }

    private static func words(_ s: String) -> [String] {
        s.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// 只留字母数字、小写,连着的同一个字母并成一个。
    private static func squeezed(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() where ch.isLetter || ch.isNumber {
            if out.last != ch { out.append(ch) }
        }
        return out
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
    /// 改过的句子清空 = 去掉这一句的手改,回到原来的读音。
    public static func resolve(kana: LyricsEditableLines, kanaBase: LyricsEditableLines, main: LyricsEditableLines,
                               storedUser: String, roma: String?, romaBase: String) -> Outcome {
        var user = KanaAnnotation.parse(lrc: storedUser)?.annotatedLines ?? [:]
        var owner: [Int: Int] = [:]
        for (m, k) in kana.pairing(to: main) { owner[k] = m }
        var fresh: [String: [KanaAnnotation.Mark]] = [:]
        for k in kana.changedIndices(from: kanaBase) {
            let markup = kana.lines[k].text.trimmingCharacters(in: .whitespaces)
            guard let m = owner[k] else {
                if markup.isEmpty { continue }
                return .invalid(line: lineNumber(of: nil, in: main, fallback: k))
            }
            let text = main.lines[m].text
            if markup.isEmpty {
                user[text] = nil
                continue
            }
            guard let parsed = UserReading.parseFuriganaMarkup(markup), parsed.text == text else {
                return .invalid(line: lineNumber(of: m, in: main, fallback: k))
            }
            user[text] = parsed.marks.isEmpty ? nil : parsed.marks
            fresh[text] = parsed.marks
        }
        var seen = Set<String>()
        let ordered = main.lines.map(\.text).filter { user[$0] != nil && seen.insert($0).inserted }
        let lrc = UserReading.userKanaLRC(ordered.map { ($0, user[$0] ?? []) })
        guard let roma, !roma.isEmpty, !fresh.isEmpty else { return .resolved(user: lrc, romaBody: nil) }
        let original = LyricsEditableLines(body: roma)
        var lines = original
        let handEdited = Set(original.changedIndices(from: LyricsEditableLines(body: romaBase)))
        let pairs = original.pairing(to: main)
        for (m, line) in main.lines.enumerated() {
            guard let marks = fresh[line.text], let r = pairs[m], !handEdited.contains(r),
                  let reading = UserReading.romaji(line.text, marks: marks) else { continue }
            lines = lines.replacing(r, text: reading)
        }
        return .resolved(user: lrc, romaBody: lines == original ? nil : lines.joined)
    }

    private static func lineNumber(of mainIndex: Int?, in main: LyricsEditableLines, fallback: Int) -> Int {
        guard let mainIndex else { return fallback + 1 }
        return main.lines[...mainIndex].filter { !$0.isBlank }.count
    }
}
