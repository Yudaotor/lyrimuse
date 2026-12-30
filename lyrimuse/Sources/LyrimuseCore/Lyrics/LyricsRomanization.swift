import Foundation
import LyrimuseCoreBase

/// 把一整份逐行 LRC 转成一份**罗马音 LRC**(时间戳原样保留,正文换成读音)。
///
/// 在此之前罗马音只有两条路:歌词源自带(`lyrics_roma`)、或者 App 在播放时
/// 现算(`LyricsSyncEngine` 的客户端兜底)。现算那条有两个实打实的缺陷:
///  ① **导不出去**。`lyrics_roma` 会被写成 `.roma.lrc` 文件,现算的不会 —— 用户把歌词
///     文件夹拷到别处、或用别的播放器读,罗马音就丢了。
///  ② 统计口径对不上:本机 3566 条里只有 114 条带 `lyrics_roma`(3.2%),而实际显示罗马音的
///     远多于此,面板上那个数字怎么写都别扭。
///
/// 这个函数是给 `lyrics-romanize` helper 用的(引擎是 Go,调不了 CFStringTokenizer /
/// ICU,只能起一个 Swift 子进程 —— 跟 `lyrics-translate` 完全同一个形态)。
///
/// **逐行读音走 `Romanizer.lineReading`,跟播放引擎的客户端兜底是同一个函数**。这一点是
/// 这条特性能不能成立的前提:预生成的产物必须跟现算结果逐字一致,否则同一首歌"装了缓存"和
/// "现算"读音不一样,而且不报错、只表现成用户偶尔觉得"某句罗马音怎么变了"。
public enum LyricsRomanization {
    /// 行首那一串 `[...]` 标签(一行可能挂多个时间戳,副歌重复时常见)。
    private static let leadingTagsRegex = try! NSRegularExpression(pattern: #"^((?:\[[^\]]*\])+)"#)
    /// 判断那串标签里到底有没有**时间戳** —— `[ti:]`/`[by:]`/`[kana:]` 这些元信息行同样
    /// 匹配上面那个正则,但它们不该产出罗马音行。
    private static let timestampRegex = try! NSRegularExpression(
        pattern: #"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]"#)

    /// - Returns: 罗马音 LRC;整份一行都产不出读音(纯拉丁歌词、空输入等)时返回 `nil` ——
    ///   调用方按"这首歌没有罗马音"处理,别写一个空字符串进缓存(那会让
    ///   `LyricsSyncEngine` 的 `romaLines.isEmpty` 判据失真:非空但全无内容的 `lyrics_roma`
    ///   会**关掉**客户端兜底那条路,比没有更糟)。
    ///
    /// 喂给读音函数之前的预处理跟播放那条路逐项一致,顺序也一样,每一步都调同一个函数:
    ///  1. 同形异码字换回标准字(`HanCompatibility`),日文歌再修回被源写成简体的汉字(`JapaneseKanjiRepair`),
    ///     播放侧在 `LocalPlaybackSource` 交给引擎之前做;
    ///  2. 认出演唱者标签、按同一套规则判掉署名行(`LyricDuet.speakers` + `LyricsSyncEngine.strippingCreditLines`);
    ///  3. 「整首是不是日文歌」按**过滤后的正文**判 —— 按原文判会被元信息行、署名行里的日文人名带偏;
    ///  4. 每行先剥掉演唱者标签再算读音(否则读出「nán： zhōu mò」,引擎剥罗马音标签只认汉字那一形)。
    /// 少任何一步,有预生成结果的歌在播放时就跟现算的对不上(引擎优先用预生成的)。
    ///
    /// `kanaDonor`:引擎从别的源借来的假名标注(`lyrics_kana`),正文自己不带 `[kana:]` 时用,原样传缓存里那份。
    /// `mandarin`:逐字转写只用来认早先生成的那份(见 `refreshedGeneratedRomanization`),别拿它的结果存或显示。
    public static func romanizeLRC(
        _ lyrics: String, kanaDonor: String = "", mandarin: MandarinReading.Style = .byWord
    ) -> String? {
        guard !lyrics.isEmpty else { return nil }
        let prepared = readingRows(lyrics, kanaDonor: kanaDonor)
        var out: [String] = []
        for (tags, body) in prepared.rows {
            guard let reading = Romanizer.lineReading(
                body,
                songLooksJapanese: prepared.hanLinesJapanese,
                songScript: prepared.songScript,
                segments: Romanizer.japaneseSegments(
                    body, marks: prepared.annotation?.marks(forLine: body) ?? [],
                    songLooksJapanese: prepared.songLooksJapanese,
                    hanRuns: mandarin == .byWord ? .latin : .latinPerCharacter),
                mandarin: mandarin),
                !reading.isEmpty, reading != body
            else { continue }
            out.append(tags + reading)
        }
        // 只产出了个别几行时也照样交出去:`LyricsSyncEngine` 对 `romaLines` 是按行就近匹配的
        // (700ms 容差),缺行本来就是源自带罗马音的常态。
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    /// 缓存里的 `lyrics_roma` 去掉引擎按 `romanizeLRC` 预生成的那份(跟现算逐字一致的就是预生成的),剩下的才是歌词源
    /// 自带或手改的读音;是预生成的返回空串。「搜索候选歌词」里在用的那一版据此标不标「读音」:搜到的同一份候选
    /// 不带预生成读音,两边口径要一样(见 11 章决策 104)。两边先按行贴好标点再比(`attachingPunctuationByLine`)。
    public static func sourceProvidedRomanization(_ roma: String, lyrics: String, kanaDonor: String = "") -> String {
        guard !roma.isEmpty else { return "" }
        let stored = attachingPunctuationByLine(roma)
        // 还没重算到的存量是逐字转写的,一样是我们生成的。
        let generated = [MandarinReading.Style.byWord, .perCharacter].contains { style in
            romanizeLRC(lyrics, kanaDonor: kanaDonor, mandarin: style).map(attachingPunctuationByLine) == stored
        }
        return generated ? "" : roma
    }

    /// 读音 LRC 逐行贴好标点(`Romanizer.attachingPunctuation`,时间标签原样)。判「是不是我们生成的」时两边都先过它:
    /// 现算的读音标点已经贴在词上,早先预生成、存进缓存的那份标点两边还带空格,逐字比会把它们全当成歌词源给的。
    /// 见 10 章决策 77。
    public static func attachingPunctuationByLine(_ lrc: String) -> String {
        lrc.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { raw -> String in
                let line = String(raw)
                let ns = line as NSString
                guard let tagMatch = leadingTagsRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
                else { return Romanizer.attachingPunctuation(line) }
                return ns.substring(to: tagMatch.range.length)
                    + Romanizer.attachingPunctuation(ns.substring(from: tagMatch.range.length))
            }
            .joined(separator: "\n")
    }

    /// `roma` 是不是旧版韩文读音(ICU `Any-Latin` 逐字母转写)给这份正文算出来的。启动迁移靠它只换掉
    /// 引擎早先预生成的那份,歌词源给的对不上、不动(用户手改过的条目引擎那边整条跳过,不送来判)。
    /// 按含谚文的正文行逐行比:`roma` 里同一串时间标签的那一行跟这一行的 ICU 转写一字不差算一致,比得上的行里
    /// 一致的占八成以上才算。
    public static func isLegacyKoreanRomanization(_ roma: String, lyrics: String) -> Bool {
        guard !roma.isEmpty, !lyrics.isEmpty else { return false }
        let stored = taggedLines(roma)
        var compared = 0
        var same = 0
        for (tags, body) in readingRows(lyrics, kanaDonor: "").rows where Romanizer.containsHangul(body) {
            guard let line = stored[tags] else { continue }
            compared += 1
            if line == body.applyingTransform(.toLatin, reverse: false) { same += 1 }
        }
        return compared > 0 && same * 5 >= compared * 4
    }

    /// `roma` 是引擎早先按 `romanizeLRC` 预生成、读音算法改过之后已经过时的那份时,返回现在该存的那份;
    /// 跟现算一字不差、或者对不上(歌词源给的)返回 nil。启动迁移靠它只换掉我们自己生成的(手改过的条目
    /// 引擎那边整条跳过,不送来判)。按时间标签串逐行比:`roma` 的行里跟现算一字不差的占八成以上才算;两边都先贴好标点
    /// 再比(`attachingPunctuationByLine`),只差标点两边空格的不算过时、也不算对不上。
    /// 改了读音算法(`Romanizer`、这里的预处理)之后,引擎那边的迁移版本号加一,存量就会按新算法重算一遍。
    /// 带 `kanaDonor` 时现算的是用上借来标注的那份;借来的标注可能改掉很多行,所以「是不是我们生成的」跟
    /// 不用借来标注的现算也比一次,取对上多的那边。普通话读音从逐字转写改成按词读,一首歌会变掉一两成到一半的行,
    /// 所以还跟逐字转写的旧读法比一次。
    /// 返回空串:现在整首不该有读音,而 `roma` 是早先给「拉丁字母夹形近字母」的行生成的(见 `storedReadsLookalikeLines`),
    /// 该清掉。见 10 章决策 65。
    public static func refreshedGeneratedRomanization(_ roma: String, lyrics: String, kanaDonor: String = "") -> String? {
        guard !roma.isEmpty else { return nil }
        guard let fresh = romanizeLRC(lyrics, kanaDonor: kanaDonor) else {
            return storedReadsLookalikeLines(roma, lyrics: lyrics) ? "" : nil
        }
        let storedAttached = attachingPunctuationByLine(roma)
        guard attachingPunctuationByLine(fresh) != storedAttached else { return nil }
        let stored = taggedLines(storedAttached)
        guard !stored.isEmpty else { return nil }
        // 日英混排的行、括号写着唱法的行读法换过,早先生成的那份在这些行上本来就对不上,不拿来判(见 10 章决策 120);
        // 别的行不到 3 行、判不准时才全算。
        let bodies = taggedLines(lyrics)
        let steady = stored.filter { tags, _ in !(bodies[tags].map(Romanizer.readsInPieces) ?? false) }
        let judged = steady.count >= 3 ? steady : stored
        func same(_ lrc: String?) -> Int {
            guard let lrc else { return 0 }
            let current = taggedLines(attachingPunctuationByLine(lrc))
            return judged.filter { current[$0.key] == $0.value }.count
        }
        let generated = same(fresh) * 5 >= judged.count * 4
            || (!kanaDonor.isEmpty && same(romanizeLRC(lyrics)) * 5 >= judged.count * 4)
            || matchesPerCharacter(judged, lyrics: lyrics, bodies: bodies, kanaDonor: kanaDonor)
        return generated ? fresh : nil
    }

    /// 存着的行有八成以上跟逐字转写的旧读法一字不差。同一时间标签的那一行对不上时,再看它是不是正文里某一句中文的逐字转写:
    /// 早先署名行、对唱署名也照原文转写,正文后来换过时间戳的读音还挂在旧时间上。带声调、一字一音节的整句一字不差,不会是
    /// 歌词源碰巧给的。日文、韩文行只按时间标签比。
    private static func matchesPerCharacter(
        _ stored: [String: String], lyrics: String, bodies: [String: String], kanaDonor: String
    ) -> Bool {
        let old = romanizeLRC(lyrics, kanaDonor: kanaDonor, mandarin: .perCharacter)
            .map { taggedLines(attachingPunctuationByLine($0)) } ?? [:]
        let unmatched = stored.filter { old[$0.key] != $0.value }
        guard unmatched.count * 5 > stored.count else { return true }
        var mandarin = Set<String>()
        for (tags, raw) in bodies {
            let body = raw.trimmingCharacters(in: .whitespaces)
            guard Romanizer.containsHan(body), !Romanizer.looksJapanese(body), !Romanizer.containsHangul(body) else { continue }
            if let reading = old[tags] { mandarin.insert(reading) }
            if let reading = Romanizer.lineReading(body, songLooksJapanese: false, segments: [], mandarin: .perCharacter) {
                mandarin.insert(Romanizer.attachingPunctuation(reading))
            }
        }
        return unmatched.values.filter { !mandarin.contains($0) }.count * 5 <= stored.count
    }

    /// `roma` 的行有八成以上落在「拉丁字母夹形近字母」的歌词行上(`Romanizer.isLatinWithLookalikes`):那是只把形近字母换回
    /// 拉丁字母、跟原文看不出差别的读音,不会是歌词源给的。
    private static func storedReadsLookalikeLines(_ roma: String, lyrics: String) -> Bool {
        let stored = taggedLines(roma)
        guard !stored.isEmpty else { return false }
        let lines = taggedLines(lyrics)
        let echoes = stored.keys.filter { lines[$0].map(Romanizer.isLatinWithLookalikes) ?? false }.count
        return echoes * 5 >= stored.count * 4
    }

    /// 一份 LRC 按行首时间标签串分开:标签串 → 这一行的正文。没有标签的行跳过。
    private static func taggedLines(_ lrc: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in lrc.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let line = String(raw)
            let ns = line as NSString
            guard let tagMatch = leadingTagsRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: ns.length))
            else { continue }
            out[ns.substring(with: tagMatch.range(at: 1))] = ns.substring(from: tagMatch.range.length)
        }
        return out
    }

    /// 要算读音的正文行(时间标签串 + 剥掉演唱者标签后的正文)和整首的判定,预处理见 `romanizeLRC` 的说明。
    private struct ReadingRows {
        var rows: [(tags: String, body: String)]
        var songLooksJapanese: Bool
        /// 纯汉字行按日文读(同引擎的 `hanLinesJapanese`)。
        var hanLinesJapanese: Bool
        var songScript: LyricScript
        var annotation: KanaAnnotation?
    }

    private static func readingRows(_ lyrics: String, kanaDonor: String) -> ReadingRows {
        // 同形异码字(康熙部首等)先换回标准字,同播放侧交给引擎之前那一步。
        let compatible = HanCompatibility.normalized(lyrics)
        let japaneseSong = Romanizer.looksJapaneseSong(compatible)
        let repaired = JapaneseKanjiRepair.repair(compatible, japaneseSong: japaneseSong)
        // 酷狗那类把假名标注写进同一份 LRC 的源,读音优先用标注 —— 播放引擎也是从同一份
        // 歌词里 `KanaAnnotation.parse(lrc:donor:)` 出来的,这里照做才能保证两条路读音一致。
        // 借来的标注做跟正文一样的变换(按正文判的整首日文),行文字才对得上。
        let annotation = KanaAnnotation.parse(
            lrc: repaired,
            donor: JapaneseKanjiRepair.repair(HanCompatibility.normalized(kanaDonor), japaneseSong: japaneseSong))
        // CRLF 归一化:社区上传内容(酷狗尤其常见)带 \r\n,不归一化的话按 "\n" 切出来的
        // 每一行尾部都挂着一个 \r,读音里会混进一个看不见的控制字符。见 LRCParser.parse
        // 同一处注释。
        let normalized = repaired.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 先收齐带时间戳的正文行(标签串 + 正文),署名 / 演唱者 / 整首日文判定都要整份一起看。
        var rows: [(tags: String, body: String)] = []
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)
            guard let tagMatch = leadingTagsRegex.firstMatch(in: line, range: full) else { continue }
            let tags = ns.substring(with: tagMatch.range(at: 1))
            // 没有时间戳的纯标签行(元信息、假名标注轨)整行跳过。
            guard timestampRegex.firstMatch(
                in: tags, range: NSRange(location: 0, length: (tags as NSString).length)) != nil
            else { continue }
            let body = ns.substring(from: tagMatch.range.length)
                .trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            rows.append((tags, body))
        }
        let bodies = rows.map(\.body)
        let speakers = LyricDuet.speakers(in: bodies)
        let dropped = LyricsSyncEngine.strippingCreditLines(bodies, speakerExemptions: speakers)
        let kept = zip(rows, dropped).filter { !$0.1 }.map(\.0)
        let keptText = kept.map(\.body).joined(separator: "\n")
        let songLooksJapanese = Romanizer.looksJapaneseSong(keptText)
        let readable = kept.compactMap { tags, rawBody -> (tags: String, body: String)? in
            let body = LyricDuet.strippingKnownLabel(rawBody, speakers: speakers)
            return body.isEmpty ? nil : (tags, body)
        }
        return ReadingRows(rows: readable, songLooksJapanese: songLooksJapanese,
                           hanLinesJapanese: songLooksJapanese && !Romanizer.hanLinesLookChinese(keptText),
                           songScript: Romanizer.songScript(of: keptText), annotation: annotation)
    }
}
