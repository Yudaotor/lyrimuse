import Foundation
import LyrimuseCoreBase

/// 「搜索候选歌词」右侧那只预览框里显示的文本。
///
/// # 为什么要有这一层
///
/// 预览框原来直接摊开候选的原始 LRC,于是最先映入眼帘的永远是那五六行**永远不会被显示**
/// 的东西(现象是「像是这种是不是不应该展示在右侧的框里面呢」):
///
/// ```
/// [ti:]
/// [ar:]
/// [al:]
/// [by:krc转qrc工具]
/// [offset:0]
/// [00:00.000] 作词 : Prince
/// ```
///
/// 前五行是 LRC 的元信息标签 —— `LRCParser.parse` 把它们整行跳过(去掉 `[...]` 后正文为空),
/// 一个字都到不了屏幕上;更糟的是这几个源常常把它们留成**空标签**,或者拿来签工具名。
/// 第六行起是署名/职员表,`LyricsSyncEngine` 播放时会用 `strippingCreditLines` 过滤掉。
/// 也就是说:预览框顶部这一整块,恰恰是这份歌词里唯一保证看不到的部分,而它挤掉的是
/// 用户真正要判断的东西 —— **第一句词对不对、时间轴准不准**。
///
/// 所以这里按**播放时的同一套判据**把它们摘掉,让预览等于"采纳之后你会看到的样子"。
///
/// # 三条边界
///
/// - **只影响预览,不影响落盘**:采纳写进缓存的仍然是候选的原始文本(`Candidate.lyrics`),
///   这个函数一个调用点都不在写入路径上。元信息里 `[offset:]` 是**有人消费的**
///   (`LRCParser.parseOffsetMs`,整份时间轴的偏移),要是连带把存的内容也剥了,这首歌的
///   歌词就会整体偏几百毫秒。
/// - **时间戳留着**:被摘掉的是"不会显示的行",不是"行首的时间戳"。预览里那一列
///   `[00:20.50]` 正是用户判断这份歌词有没有轴、轴密不密的依据。
/// - **署名过滤复用 Core 的同一个判据**(`LyricsSyncEngine.creditLineDropDecisions`),
///   不在这里另写一套关键词表:那张表被真实语料喂了十几轮(见 09 章),第二份必然漂移。
///   `LyricDuet.speakers` 的豁免同样要传 —— 对唱歌每句都带 `周杰伦：` 这种标记,天然满足
///   署名过滤"命中过半"的闸门,不给豁免就是整首被摘空(播放路径也是先认标记再过滤,
///   顺序不能反,见 LyricsSyncEngine 里那段注释)。
public enum LyricsPreviewText {
    /// 候选列表「N 行」:纯空白的行(段落之间的空行)不算一句。
    public static func lineCount(_ lyrics: String) -> Int {
        lyrics.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .reduce(0) { $0 + ($1.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1) }
    }

    /// 一行的分类:`blank` 真空行(纯文本候选靠它分段)、`hidden` 播放时永远不会显示的行(元信息标签 /
    /// 只有时间戳没正文 / 署名行)、`visible` 正文行。`raw` 是 trim 过的原样(带时间戳)。
    /// `forPreview` 与 `LyricsBodyEdit` 共用这一份判据 —— 两处必须同源,否则预览和编辑框会各摘各的。
    struct ClassifiedLine {
        enum Kind { case blank, hidden, visible }
        let raw: String
        let kind: Kind
    }

    // 一行的两副面孔:`raw` 是原样(带时间戳,要显示的就是它),`body` 是剥掉行首所有
    // `[...]` 之后的正文(喂给署名判据的就是它 —— 那套规则认的是词,不是时间戳)。
    private struct Line { let raw: String; let body: String; let isBlank: Bool }

    static func classify(_ lyrics: String, title: String, artist: String) -> [ClassifiedLine] {
        var lines: [Line] = []
        // 按 Unicode 标量切,不能 `split(separator: "\n")`:`\r\n` 是单个字素簇、跟 `"\n"`
        // 不相等,CRLF 的社区歌词(酷狗尤其常见)会整份切不开。同 ManualPickLock.canonicalLyrics
        // 那处踩过的坑,理由完整写在那边。
        for rawScalars in lyrics.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(String.UnicodeScalarView(rawScalars))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                // 真空行留着 —— 纯文本候选(lrclib 那种没有时间戳的)靠它分段。
                lines.append(Line(raw: "", body: "", isBlank: true))
                continue
            }
            var body = trimmed
            while body.hasPrefix("["), let end = body.firstIndex(of: "]") {
                body = String(body[body.index(after: end)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // 剥完什么都不剩 = 这一行只有标签:`[ti:]`/`[by:工具名]`/`[offset:0]` 这些元信息,
            // 或者一个孤零零、后面没词的时间戳。播放路径(LRCParser.parse)对两者都是整行跳过。
            lines.append(Line(raw: trimmed, body: body, isBlank: false))
        }

        let bodyLines = lines.filter { !$0.isBlank && !$0.body.isEmpty }
        let bodies = bodyLines.map(\.body)
        var drop: [Bool] = Array(repeating: false, count: bodies.count)
        if !bodies.isEmpty {
            // 起始时刻只有「0 秒处只写歌名的抬头」那条要看;纯文本候选没有时间戳,记成 -1,那条不生效。
            drop = LyricsSyncEngine.creditLineDropDecisions(
                bodies, trackTitle: title, trackArtist: artist,
                speakerExemptions: LyricDuet.speakers(in: bodies),
                startsMs: ParallelLineMap.map(bodyLines) { LRCParser.firstTimestampMs($0.raw) ?? -1 })
        }

        var out: [ClassifiedLine] = []
        var i = 0
        for line in lines {
            if line.isBlank {
                out.append(ClassifiedLine(raw: "", kind: .blank))
                continue
            }
            if line.body.isEmpty {
                out.append(ClassifiedLine(raw: line.raw, kind: .hidden))
                continue
            }
            defer { i += 1 }
            out.append(ClassifiedLine(raw: line.raw, kind: drop[i] ? .hidden : .visible))
        }
        return out
    }

    /// 摘掉元信息标签行与署名行之后的预览文本。`title` / `artist` 传候选自己那份元数据,
    /// 只用于署名过滤的豁免判断(播放路径传的是曲目元数据,同一个用途)。
    public static func forPreview(_ lyrics: String, title: String = "", artist: String = "") -> String {
        var out: [String] = []
        for line in classify(lyrics, title: title, artist: artist) {
            switch line.kind {
            case .blank: out.append("")
            case .hidden: continue
            case .visible: out.append(line.raw)
            }
        }
        // 头尾的空行是上面摘完之后剩下的空档,留着等于预览框顶部又空一截 —— 而"顶部这一截
        // 被浪费掉"正是这个函数存在的原因。中间的空行不动(纯文本候选的分段)。
        while out.first?.isEmpty == true { out.removeFirst() }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }
}

/// 「歌词管理」详情页「歌词(LRC)」编辑框显示的**正文**(用户圈图问「帮我把这些部分在歌词管理里面
/// 去掉,不需要显示,只需要显示歌词正文」—— 圈的是 `[id:]`/`[ar:]`/`[ti:]`…`[offset:0]` 十行元信息标签,加上
/// 开头 `[00:00.00]One Last Kiss - 宇多田光`、`[00:09.57]词: 宇多田ヒカル` 那几行署名)。
///
/// 摘行的判据跟 `LyricsPreviewText.forPreview` 完全同源(元信息标签行 + 署名行摘掉、时间戳留着),差别在这里是
/// **编辑框**:用户改完要点「保存修改」写回缓存,被摘掉的那几行不能因为没显示就跟着丢 —— `[offset:]` 是有人消费的
/// (`LRCParser.parseOffsetMs`,整份时间轴的偏移),丢了这首歌会整体偏几百毫秒;`[ar:]/[ti:]` 也是备份归档
/// (`LyricsBackupArchive`)认的头部。所以把摘掉的行**按位置留底**:第一条可见行之前的原样原序做前缀(元信息标签 +
/// 开头的署名),之后的(夹在正文中间 / 尾部的署名)原样原序接在正文后面 —— 它们播放时本来就被 strippingCreditLines
/// 过滤,在文件里的位置对 LRC 解析无关紧要。
///
/// 正文没被改过时 `reassembled` 返回原文**一个字节都不动**:「保存修改」的内容指纹(offset 的 key)与脏判定不受影响。
/// 改过才按上面的规则拼(每行的首尾空白、CRLF 会随之归一,这是编辑的副作用,不是丢数据)。
///
/// 视图侧的接法(LyricsManagerView.detailView):编辑框绑的是 `body`,两条 onChange 互不打圈 —— `editedLyrics` 变了
/// 且**不等于**当前正文拼回去的结果(说明是换曲 / 采纳候选写进来的),才重算 `body`;`body` 变了就用本结构拼回
/// `editedLyrics`。要是无条件重算,用户敲下的每个回车都会被上面的归一化吃掉。
public struct LyricsBodyEdit: Equatable, Sendable {
    /// 原文,一字不动。
    public let original: String
    /// 编辑框里显示的正文(摘掉隐藏行、去掉头尾空行后按 `\n` 拼)。
    public let body: String
    /// 第一条可见行之前被摘掉的行,原样原序。
    public let hiddenPrefix: [String]
    /// 第一条可见行之后被摘掉的行,原样原序;拼回去时接在正文后面。
    public let hiddenSuffix: [String]

    public init(lyrics: String, title: String = "", artist: String = "") {
        original = lyrics
        var prefix: [String] = []
        var suffix: [String] = []
        var visible: [String] = []
        var seenVisible = false
        for line in LyricsPreviewText.classify(lyrics, title: title, artist: artist) {
            switch line.kind {
            case .blank:
                visible.append("")
            case .hidden:
                if seenVisible { suffix.append(line.raw) } else { prefix.append(line.raw) }
            case .visible:
                seenVisible = true
                visible.append(line.raw)
            }
        }
        while visible.first?.isEmpty == true { visible.removeFirst() }
        while visible.last?.isEmpty == true { visible.removeLast() }
        body = visible.joined(separator: "\n")
        hiddenPrefix = prefix
        hiddenSuffix = suffix
    }

    /// 预览时用的:不摘行,正文就是原文。摘行要把整份歌词过一遍署名规则,预览里没有编辑框、用不到;
    /// 进编辑前按 `init(lyrics:title:artist:)` 重拆(LyricsManagerView.discardStalePreviewBuffer)。见 11 章决策 205。
    public init(unsplit lyrics: String) {
        original = lyrics
        body = lyrics
        hiddenPrefix = []
        hiddenSuffix = []
    }

    /// 把编辑框里的正文拼回完整歌词。正文没变 → 原文原样;变了 → 前缀 + 新正文(逐行原样,用户加的空行也留着)+ 后缀,
    /// 原文以换行收尾的话拼出来也以换行收尾。
    public func reassembled(body newBody: String) -> String {
        if newBody == body { return original }
        var out = hiddenPrefix
        if !newBody.isEmpty {
            out.append(contentsOf: newBody.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }
        out.append(contentsOf: hiddenSuffix)
        var text = out.joined(separator: "\n")
        if original.hasSuffix("\n"), !text.isEmpty, !text.hasSuffix("\n") {
            text += "\n"
        }
        return text
    }
}

/// 「搜索候选歌词」预览里的一行,见 `LyricsPreviewText.rows`。
public struct LyricsPreviewRow: Equatable {
    /// 这一行的时间(毫秒,`[offset:]` 校正前,跟 LRC 里写的一致);nil = 没有时间戳(纯文本候选,或整份
    /// 解析不出一行时的原样兜底)。
    public let timeMs: Int?
    /// 正文;纯文本候选里的分段空行是空串。
    public let text: String
    /// 挂在这一句下面的译文,跟歌词窗口挂的是同一句;没有为 nil。
    public let translation: String?
    /// 这一句的读音,跟歌词窗口显示的同一份(源自带的,或按 `romanizationScripts` 现算的);没有为 nil。
    public let romanization: String?
    /// 这一句在这份歌词自己逐字轨里的逐字段(`LyricsPreviewText.attachingKaraoke`);没有逐字轨、或字对不上时为 nil。
    public var karaoke: [LyricsKaraokeSegment]?
    /// 读音对到字上的分组:一组字和标在它下面的读音,拼起来就是 `text`。分不出来时为 nil,读音整行排在下面。
    public var romanizationGroups: [LyricsRubyGroup]?

    public init(timeMs: Int?, text: String, translation: String?, romanization: String? = nil,
                romanizationGroups: [LyricsRubyGroup]? = nil) {
        self.timeMs = timeMs
        self.text = text
        self.translation = translation
        self.romanization = romanization
        self.romanizationGroups = romanizationGroups
    }
}

/// 预览里读音对字的一组:几个字和它们的读音(标点、空格这类没有读音的为 nil)。
public struct LyricsRubyGroup: Equatable, Sendable {
    public let text: String
    public let romanization: String?

    public init(text: String, romanization: String?) {
        self.text = text
        self.romanization = romanization
    }
}

/// 预览按哪种汉字读音处理这首歌:引擎记的语种(条目的 `song_language`、候选的 `song_language`)。
public enum PreviewSongLanguage: Sendable, Equatable {
    case cantonese, hokkien, other

    public init(engineCode: String) {
        switch engineCode {
        case "yue": self = .cantonese
        case "nan": self = .hokkien
        default: self = .other
        }
    }
}

extension LyricsPreviewText {
    /// 「时间 | 正文」两栏预览的行。带时间戳的候选走播放引擎同一条路(`LyricsSyncEngine.load` → `allLines`):
    /// 署名过滤、多时间戳展开、对唱标记、译文挂靠都跟歌词窗口一致,预览就是采纳之后看到的那些行。
    ///
    /// `yrc` 是这份歌词的逐字轨:交了就跟播放一样按逐字那份出行,行首时间是真正换句的时间(同一首歌的整行和逐字常差零点几
    /// 秒,网易云尤其多)。搜索候选的预览不交:两份候选逐句对照时间,两边都按整行 LRC 的时间戳比。不打时间轴归一化的
    /// 日志。读音默认不显示(`romanizationScripts` 空集,源自带的也不挂),「歌词管理」的「原文 + 读音」传缓存里那份
    /// 和用户设置里的文字种类,跟歌词窗口显示的一样。一行都解析不出(没有时间戳的纯文本)时退回 `forPreview` 的
    /// 原样文本,不带时间。`title` / `artist` 只用于署名过滤。`kanaDonor`(条目借来的假名标注)、`japaneseReading`
    /// 和这首歌是不是粤语 / 台语(`songLanguage`,引擎记的语种)跟播放时一样传,读音才对得上歌词窗口。
    public static func rows(lyrics: String, yrc: String = "", translation: String, romanization: String = "",
                            romanizationScripts: RomanizationScripts = [],
                            kanaDonor: String = "", kanaUser: String = "", romaUser: String = "",
                            japaneseReading: JapaneseReadingStyle = .romaji,
                            songLanguage: PreviewSongLanguage = .other,
                            title: String = "", artist: String = "") -> [LyricsPreviewRow] {
        let engine = LyricsSyncEngine()
        engine.logsTimelineSummary = false
        engine.load(lyrics: lyrics, lyricsTr: translation, lyricsRoma: romanization, lyricsYRC: yrc, kanaDonor: kanaDonor,
                    kanaUser: kanaUser, romaUser: romaUser,
                    trackTitle: title, trackArtist: artist, romanizationScripts: romanizationScripts,
                    japaneseReading: japaneseReading, songIsCantonese: songLanguage == .cantonese,
                    songIsHokkien: songLanguage == .hokkien)
        let lines = engine.allLines(idPrefix: "")
        if !lines.isEmpty {
            return lines.map {
                let text = $0.line.plainText ?? ""
                // 有读音的行顺带按字分组(跟歌词窗口逐词标注同一条路),预览把读音标在对应的字下面。
                let groups = $0.line.romanization == nil ? nil
                    : engine.romanizationGroups(lineText: text, timeMs: $0.timeMs)?.map {
                        LyricsRubyGroup(text: $0.words.map(\.text).joined(), romanization: $0.romanization)
                    }
                return LyricsPreviewRow(timeMs: $0.timeMs, text: text, translation: $0.line.translation,
                                        romanization: $0.line.romanization,
                                        romanizationGroups: groups.flatMap { $0.map(\.text).joined() == text ? $0 : nil })
            }
        }
        let text = forPreview(lyrics, title: title, artist: artist)
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { LyricsPreviewRow(timeMs: nil, text: String($0), translation: nil) }
    }

    /// 给各行挂上这份歌词自己逐字轨里的逐字段(搜索候选歌词的预览,当前句逐字染色用)。逐字轨按播放引擎同一条路解析
    /// (时间轴归一化、署名过滤、覆盖率不够时不用逐字),每一行在时间离它 `windowMs` 之内的逐字句里挑字对得上的、
    /// 最近的那一句(`karaokeSegments`);整行歌词和逐字歌词的句首差零点几秒很常见。逐字时间跟行时间一样是 `[offset:]`
    /// 校正前的。没有逐字轨、引擎退回整行时原样返回。
    public static func attachingKaraoke(_ rows: [LyricsPreviewRow], lyrics: String, yrc: String,
                                        title: String = "", artist: String = "",
                                        windowMs: Int = 2000) -> [LyricsPreviewRow] {
        guard !yrc.isEmpty, rows.contains(where: { $0.timeMs != nil }) else { return rows }
        let engine = LyricsSyncEngine()
        engine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc,
                    trackTitle: title, trackArtist: artist)
        let wordLines: [(timeMs: Int, words: [SyncedLyricWord])] = engine.allLines(idPrefix: "").compactMap {
            guard let words = $0.line.words, !words.isEmpty else { return nil }
            return ($0.timeMs, words)
        }
        guard !wordLines.isEmpty else { return rows }
        return rows.map { row in
            guard let time = row.timeMs, !row.text.isEmpty else { return row }
            let nearby = wordLines.filter { abs($0.timeMs - time) <= windowMs }
                .sorted { abs($0.timeMs - time) < abs($1.timeMs - time) }
            var out = row
            out.karaoke = nearby.lazy.compactMap { karaokeSegments(text: row.text, words: $0.words) }.first
            return out
        }
    }

    /// 这份歌词里有没有可能标出读音的字(假名、谚文,或者设置里开了这首歌的汉字读音时的汉字)。只用来决定
    /// 「原文 + 读音」能不能点,宁宽勿严:真正显示什么还是按 `rows` 算出来的那份。粤语 / 台语歌的汉字只看粤语 / 台语那一格。
    public static func mayHaveRomanization(_ text: String, scripts: RomanizationScripts,
                                           songLanguage: PreviewSongLanguage = .other) -> Bool {
        let hanOption: RomanizationScripts = switch songLanguage {
        case .cantonese: .cantonese
        case .hokkien: .hokkien
        case .other: [.chinese, .cantonese]
        }
        let wantsHan = !scripts.isDisjoint(with: hanOption) || scripts.contains(.japanese)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF: if scripts.contains(.japanese) { return true }
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: if scripts.contains(.korean) { return true }
            case 0x3400...0x4DBF, 0x4E00...0x9FFF: if wantsHan { return true }
            case 0x0370...:
                // 日 / 韩 / 中以外会现算读音的文字(阿拉伯字母只有源自带的,不算);西里尔字母不细分语言。
                guard let family = WorldRomanization.Family.allCases.first(where: { $0.contains(scalar) }),
                    family != .arabic
                else { continue }
                let wanted: RomanizationScripts = family == .cyrillic
                    ? .cyrillic
                    : WorldRomanization.script(of: family, text: "", song: .other).option ?? []
                if !scripts.isDisjoint(with: wanted) { return true }
            default: continue
            }
        }
        return false
    }

    /// 正在唱的是预览里的哪一行。搜索候选的预览行取自整行歌词,播放那边的当前句常取自逐字歌词,两份的句首差零点几秒很常见
    /// (网易云同一首逐字比整行早 0.3～0.4 秒),只按时间找会一直落在上一行。所以先在当前句(`lineTimeMs`)前后
    /// `windowMs` 之内找字对得上的那一行(见 `matchKey`),几行都对得上(副歌)取时间最近的;找不到再按时间找。
    /// `times` 按时间先后排,跟 `texts` 一一对应,没有时间的行跳过。
    public static func currentRow(times: [Int?], texts: [String], lineTimeMs: Int, lineText: String?,
                                  windowMs: Int = 2000, toleranceMs: Int = 30) -> Int? {
        if let lineText {
            let key = matchKey(lineText)
            if !key.isEmpty {
                var best: Int?
                var bestDistance = Int.max
                for (index, time) in times.enumerated() {
                    guard let time, index < texts.count else { continue }
                    let distance = abs(time - lineTimeMs)
                    guard distance <= windowMs, distance < bestDistance, matchKey(texts[index]) == key else { continue }
                    best = index
                    bestDistance = distance
                }
                if let best { return best }
            }
        }
        return currentRow(times: times, lineTimeMs: lineTimeMs, toleranceMs: toleranceMs)
    }

    /// 只按时间找:时间不晚于当前句(放宽 `toleranceMs`)的最后一行,没有时间的行跳过。`times` 按时间先后排。
    public static func currentRow(times: [Int?], lineTimeMs: Int, toleranceMs: Int = 30) -> Int? {
        var found: Int?
        for (index, time) in times.enumerated() {
            guard let time else { continue }
            guard time <= lineTimeMs + toleranceMs else { break }
            found = index
        }
        return found
    }

    /// 搜索候选歌词的预览按这条候选自己的时间轴找「此刻唱到哪一句」时,播放位置要叠的偏移(正数 = 歌词提前)。在用的
    /// 就是这一条时照搬播放侧的总偏移;别的候选去掉只属于当前正文的两样:单曲微调(按正文存,换一份正文不带过去)和
    /// 当前正文自带的 `[offset:]`,换上这条候选自带的 `[offset:]`。全局 / 按播放器的基准和 MV、空间音频那几层留着。
    public static func candidateOffsetMs(currentTotalMs: Int, currentTrackMs: Int, currentEmbeddedMs: Int,
                                         candidateEmbeddedMs: Int, isCurrent: Bool) -> Int {
        if isCurrent { return currentTotalMs }
        return currentTotalMs - currentTrackMs - currentEmbeddedMs + candidateEmbeddedMs
    }

    /// 时间列的写法:`mm:ss.xx`(百分之一秒截断),跟 LRC 时间戳同一个形状;分钟不封顶。
    public static func timeLabel(_ ms: Int) -> String {
        let t = max(ms, 0)
        return String(format: "%02d:%02d.%02d", t / 60_000, t / 1000 % 60, t % 1000 / 10)
    }

    /// 把正在唱的那一句的逐字时间铺到预览这一行的正文上。每一段是正文里连续的一截,全部拼起来一字不差就是 `text`,
    /// 预览照常排这一行、只按段上色。两边的字母和数字逐个对得上(不分大小写)才铺:预览的正文取自整行歌词,逐字时间
    /// 取自逐字歌词,空格、标点、引号常常写得不一样;字对不上(两份歌词写法不同、分句不同)返回 nil,这一行退回整行
    /// 高亮。空白和标点算进它前面那个字,行首的算进第一个字。
    public static func karaokeSegments(text: String, words: [SyncedLyricWord]) -> [LyricsKaraokeSegment]? {
        var expected: [(character: String, word: Int)] = []
        for (index, word) in words.enumerated() {
            for character in word.text where isMatchable(character) {
                expected.append((character.lowercased(), index))
            }
        }
        guard !expected.isEmpty else { return nil }
        var segments: [LyricsKaraokeSegment] = []
        var pending = ""
        var owner: Int?
        var next = 0
        for character in text {
            if isMatchable(character) {
                guard next < expected.count, expected[next].character == character.lowercased() else { return nil }
                let word = expected[next].word
                next += 1
                if let current = owner, current != word {
                    segments.append(LyricsKaraokeSegment(text: pending, word: words[current]))
                    pending = ""
                }
                owner = word
            }
            pending.append(character)
        }
        guard next == expected.count, let last = owner else { return nil }
        segments.append(LyricsKaraokeSegment(text: pending, word: words[last]))
        return segments
    }

    /// 两份歌词对字时只看字母和数字(含汉字、假名、谚文),不分大小写。
    static func matchKey(_ text: String) -> String {
        String(text.lowercased().filter(isMatchable))
    }

    private static func isMatchable(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// 预览当前句逐字染色的一段:这一行正文里连续的一截,和唱它的那个字(词)的起止,见 `LyricsPreviewText.karaokeSegments`。
public struct LyricsKaraokeSegment: Equatable, Sendable {
    public let text: String
    public let startMs: Int
    public let durationMs: Int

    public init(text: String, startMs: Int, durationMs: Int) {
        self.text = text
        self.startMs = startMs
        self.durationMs = durationMs
    }

    init(text: String, word: SyncedLyricWord) {
        self.init(text: text, startMs: word.startMs, durationMs: word.durationMs)
    }
}
