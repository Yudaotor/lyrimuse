import Foundation
import LyrimuseCoreBase

public struct LyricLine: Equatable {
    public let timeMs: Int
    public let text: String
    public init(timeMs: Int, text: String) {
        self.timeMs = timeMs
        self.text = text
    }
}

// 逐行 LRC 解析,算法照抄 web/index.html 的 parseLRC():一行可能带多个时间戳(副歌重复出现),
// 每个时间戳各生成一条;跳过纯标签/元信息行([ti:]、[by:] 等,去掉所有 [...] 后文本为空)。
// 逐字写法(增强 LRC 的 `<mm:ss.xx>`、正文中间夹着的 `[mm:ss.xx]`)只取行首的时间戳、去掉正文里的时间标记:
// 引擎在存进缓存前已经把它们拆成逐行 + 逐字(wordtimedlrc.go),这里兜住拆之前存下的条目。网页两份 parseLRC 收的是引擎拆过的正文,不跟。
public enum LRCParser {
    /// 分钟收到三位:播客、听书的转录过了 99:59 接着往上写(`[100:00.00]`)。
    private static let tagRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let bracketRegex = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#)
    private static let wordTimeTagRegex = try! NSRegularExpression(pattern: #"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#)
    /// 包了两层的段落标记(`[[Verse 1]]`,有的源还把它夹在两句中间、粘成一行):连同两侧空白整段换成一个空格。
    /// 得在 `bracketRegex` 之前剥 —— 它只认到第一个「]」,会把第二个「]」留在正文里。web 两份 parseLRC 同步改。
    private static let doubleBracketRegex = try! NSRegularExpression(pattern: #"\s*(?:\[\[[^\[\]]*\]\]\s*)+"#)
    private static let offsetRegex = try! NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#)

    /// LRC 格式标准里的 `[offset:±毫秒]` 标签 —— 「这份歌词的全部时间戳整体偏移多少」。
    /// 打轴的人发现自己整份早了/晚了就写一个 offset,而不是逐行改几百个时间戳。
    ///
    /// `parse(_:)` 会把它当元信息行整个跳过(去掉 `[...]` 后正文为空),所以在此之前
    /// **这个字段全链路无人消费** —— 歌词源明确告诉了我们要偏多少,而我们没听。
    ///
    /// 符号约定跟 LRC 规范一致、也跟 `LyricsSyncEngine.offsetMs` 同号:**正数 = 歌词整体
    /// 提前显示**。规范原文是 "+ shifts the lyrics earlier";换算过来 `显示时刻 = 时间戳 −
    /// offset`,而引擎那边是「查询位置 = 播放位置 + offsetMs」再扫 `timeMs <= 查询位置`,
    /// 两者等价,所以可以直接相加、不用取反。
    ///
    /// 实测(本机 114 条缓存):**不是只有某一个源会带**——酷狗 50 条里 30 条带
    /// 这个标签(2 条非零:242 / 600),QQ 12 条**全部**带(本机恰好都是 0)。网易云
    /// 从不带,lrclib 样本只有 1 条不足为据(而它是社区上传的纯 LRC,格式上最有可能带)。
    /// 所以这件事必须放在通用解析层,不能对某个源特判。
    ///
    /// 找不到/解析不出返回 0。多个 offset 标签取**第一个** —— 那是文件头部的元信息区,
    /// 正文里再出现同样形状的东西不该被当成全局设置。
    public static func parseOffsetMs(_ text: String) -> Int {
        let ns = text as NSString
        guard let m = offsetRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let value = Int(ns.substring(with: m.range(at: 1)))
        else { return 0 }
        // 夹一个量级闸:正常的 offset 是几百毫秒到一两秒。见过畸形数据把整份歌词推到几十秒
        // 开外的形态,那种"修正"比不修正糟得多,宁可当它不存在。
        guard abs(value) <= maxOffsetMs else { return 0 }
        return value
    }

    /// `[offset:]` 的可信上限。10 秒:比任何真实的打轴误差都大一个量级,又不至于把
    /// 少数确实偏得多的社区歌词一并否掉。
    public static let maxOffsetMs = 10_000

    private static let headerTagRegex = try! NSRegularExpression(
        pattern: #"^\s*\[(ti|ar)\s*:([^\]\r\n]*)\]"#, options: [.caseInsensitive, .anchorsMatchLines])

    /// 歌词文件头部的 `[ti:]` / `[ar:]`:歌词源自己写的歌名、歌手。抬头行(「曲名 - 歌手」)用的是这一套写法,
    /// 跟播放器报的常不是同一种语种或写法,见 `LyricsSyncEngine.looksLikeHeaderLine(_:trackTitle:trackArtist:tags:)`。
    public struct HeaderTags: Equatable, Sendable {
        public var title: String
        public var artist: String
        /// 这首歌的别的写法(同曲条目里其他条目的歌名、歌手),认抬头时也当这首的歌名、歌手(见 LyricsSyncEngine.headerIdentities)。
        public var aliases: [HeaderIdentity]

        public init(title: String = "", artist: String = "", aliases: [HeaderIdentity] = []) {
            self.title = title
            self.artist = artist
            self.aliases = aliases
        }
    }

    /// 一组歌名、歌手。
    public struct HeaderIdentity: Equatable, Hashable, Sendable {
        public var title: String
        public var artist: String

        public init(title: String, artist: String) {
            self.title = title
            self.artist = artist
        }
    }

    /// 按顺序在这几份里找,各取第一个非空的。
    public static func headerTags(_ texts: String...) -> HeaderTags {
        var tags = HeaderTags()
        for text in texts {
            let ns = text as NSString
            for m in headerTagRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                if value.isEmpty { continue }
                if ns.substring(with: m.range(at: 1)).lowercased() == "ti" {
                    if tags.title.isEmpty { tags.title = value }
                } else if tags.artist.isEmpty {
                    tags.artist = value
                }
            }
        }
        return tags
    }

    /// Apple 歌词给空间音频(杜比全景声)版的偏移。Apple 的时间轴按立体声母带打,全景声混音跟它对不齐时,
    /// 引擎把 TTML 里 `<audio lyricOffset role="spatial">` 的值连同立体声版时长写成正文里的一行
    /// `[am-spatial:<偏移毫秒>/<立体声时长毫秒>]`(引擎 `applemusicspatial.go`)。
    ///
    /// `lyricOffsetMs` 按 Apple 的口径:**正数 = 放空间音频版时歌词要晚**,跟 `[offset:]` / 引擎的 `offsetMs`
    /// 符号相反;用不用、怎么换算见 `LocalPlaybackSource.spatialAudioOffsetMs`。
    public struct SpatialAudioCue: Equatable, Sendable {
        public let lyricOffsetMs: Int
        public let stereoDurationMs: Int
        public init(lyricOffsetMs: Int, stereoDurationMs: Int) {
            self.lyricOffsetMs = lyricOffsetMs
            self.stereoDurationMs = stereoDurationMs
        }
    }

    private static let spatialAudioRegex = try! NSRegularExpression(
        pattern: #"\[am-spatial:\s*([+-]?\d+)\s*/\s*(\d+)\s*\]"#)

    /// 解析 `[am-spatial:…]`。没有、偏移为 0 或超出 `maxOffsetMs`、时长不是正数时返回 nil。多个取第一个。
    public static func parseSpatialAudioCue(_ text: String) -> SpatialAudioCue? {
        let ns = text as NSString
        guard let m = spatialAudioRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let offset = Int(ns.substring(with: m.range(at: 1))),
              let stereo = Int(ns.substring(with: m.range(at: 2))),
              offset != 0, abs(offset) <= maxOffsetMs, stereo > 0
        else { return nil }
        return SpatialAudioCue(lyricOffsetMs: offset, stereoDurationMs: stereo)
    }

    public static func parse(_ text: String) -> [LyricLine] {
        scan(text).filter { !$0.text.isEmpty }
    }

    /// 一行(带时间戳的原样)里第一个时间戳的毫秒数,没有时间戳为 nil。跟 parse 同一个正则、同一种小数归一。
    public static func firstTimestampMs(_ line: String) -> Int? {
        scan(line).first?.timeMs
    }

    /// 只有时间戳、没有文字的行(`[01:23.45]` 独占一行)的时间,升序。打轴的人用它标「上一句到这儿
    /// 唱完」—— 后面往往是一段间奏。`parse(_:)` 把这种行丢掉(它不是一句歌词),行级歌词要知道一句
    /// 唱到几点就只能从这里拿(见 LyricsSyncEngine.gapLineEndMs)。
    public static func parseEndMarks(_ text: String) -> [Int] {
        scan(text).compactMap { $0.text.isEmpty ? $0.timeMs : nil }
    }

    /// `parse` 和 `parseEndMarks` 两份一起要时用它:整份歌词只扫一遍。
    public static func parseWithEndMarks(_ text: String) -> (lines: [LyricLine], endMarks: [Int]) {
        let all = scan(text)
        return (all.filter { !$0.text.isEmpty }, all.compactMap { $0.text.isEmpty ? $0.timeMs : nil })
    }

    /// parse / parseEndMarks 共用的扫描:带时间戳的每一行按每个时间戳各出一条,正文可以是空串。
    private static func scan(_ text: String) -> [LyricLine] {
        // 见 YRCParser.parse 同一处注释:CRLF 换行的社区上传内容(酷狗尤其常见)会让
        // split(separator:"\n") 按 Character 比较时把整份文本当一整行切不开。这里的
        // 后果比 YRCParser 更隐蔽也更严重——tagRegex(找 [mm:ss.xx])没有 `^` 锚点,会在
        // 这"一整行"里到处找到多个时间戳,但 stripped(去掉所有方括号标签后的正文)是
        // 对整份文本只算了一次,于是每个时间戳都各自生成一条 LyricLine、但 text 字段
        // 全部是同一份"整首歌歌词拼在一起"的巨大字符串——播放到任意一个时间戳都会把
        // 全曲歌词当成"这一行"整个显示出来,表现正是"整个桌面都是歌词"。
        var normalized = text
        if text.utf8.contains(UInt8(ascii: "\r")) {
            normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        // Foundation 返回的桥接字符串逐字节取很慢,先换成连续的 UTF-8 再切。
        normalized.makeContiguousUTF8()
        var out: [LyricLine] = []
        for rawLine in normalized.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            var line = Substring(rawLine).trimmingCharacters(in: .whitespaces)
            line.makeContiguousUTF8()
            if let single = singleStampLine(line) { out.append(single) } else { out += scanLine(line) }
        }
        return out.sorted { $0.timeMs < $1.timeMs }
    }

    /// 最常见的写法:行首一个时间戳,后面没有别的方括号、尖括号。这种行按字节取,不过正则,结果跟 `scanLine` 逐字相同;
    /// 别的写法返回 nil,交给 `scanLine`。`tagRegex` 收的格式改了这里要一起改。见 11 章决策 205。
    public static func singleStampLine(_ line: String) -> LyricLine? {
        let bytes = line.utf8
        var i = bytes.startIndex
        func digits(_ limit: Int) -> (value: Int, count: Int) {
            var value = 0, count = 0
            while count < limit, i < bytes.endIndex, bytes[i] >= UInt8(ascii: "0"), bytes[i] <= UInt8(ascii: "9") {
                value = value * 10 + Int(bytes[i] - UInt8(ascii: "0"))
                count += 1
                i = bytes.index(after: i)
            }
            return (value, count)
        }
        func take(_ byte: UInt8) -> Bool {
            guard i < bytes.endIndex, bytes[i] == byte else { return false }
            i = bytes.index(after: i)
            return true
        }
        guard take(UInt8(ascii: "[")) else { return nil }
        let minutes = digits(3)
        guard minutes.count > 0, take(UInt8(ascii: ":")) else { return nil }
        let seconds = digits(2)
        guard seconds.count == 2 else { return nil }
        var fracMs = 0
        if take(UInt8(ascii: ".")) || take(UInt8(ascii: ":")) {
            let frac = digits(3)
            guard frac.count > 0 else { return nil }
            fracMs = frac.value * [100, 10, 1][frac.count - 1]
        }
        guard take(UInt8(ascii: "]")) else { return nil }
        let rest = bytes[i...]
        guard !rest.contains(where: { $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "<") }) else { return nil }
        return LyricLine(timeMs: (minutes.value * 60 + seconds.value) * 1000 + fracMs,
                         text: String(line[i...]).trimmingCharacters(in: .whitespaces))
    }

    /// `scan` 里的一行:每个时间戳出一条,没有时间戳就一条都没有。
    public static func scanLine(_ line: String) -> [LyricLine] {
        var out: [LyricLine] = []
        guard !line.isEmpty else { return out }
        let nsLine = line as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)
        let matches = tagRegex.matches(in: line, range: fullRange)
        if matches.isEmpty { return out }
        let unbracketed = doubleBracketRegex.stringByReplacingMatches(in: line, range: fullRange, withTemplate: " ")
        let unwrapped = wordTimeTagRegex.stringByReplacingMatches(
            in: unbracketed, range: NSRange(location: 0, length: (unbracketed as NSString).length), withTemplate: "")
        let stripped = bracketRegex
            .stringByReplacingMatches(in: unwrapped, range: NSRange(location: 0, length: (unwrapped as NSString).length),
                                      withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
        for m in leadingTags(matches, in: nsLine) {
            let minutes = Int(nsLine.substring(with: m.range(at: 1))) ?? 0
            let seconds = Int(nsLine.substring(with: m.range(at: 2))) ?? 0
            var fracMs = 0
            let fracRange = m.range(at: 3)
            if fracRange.location != NSNotFound {
                // 小数位可能是 1~3 位(.5/.50/.500 都代表 500ms):右补两个0再截前3位,
                // 跟 JS 版 (m[3]+'00').slice(0,3) 是同一个归一化写法。
                var frac = nsLine.substring(with: fracRange)
                frac += "00"
                frac = String(frac.prefix(3))
                fracMs = Int(frac) ?? 0
            }
            let t = (minutes * 60 + seconds) * 1000 + fracMs
            out.append(LyricLine(timeMs: t, text: stripped))
        }
        return out
    }

    /// 行首连着的那几个时间戳(中间只隔空白)。正文中间夹着的是逐字时间,不另起一行;行首一个都没有时取第一个。
    private static func leadingTags(_ matches: [NSTextCheckingResult], in line: NSString) -> [NSTextCheckingResult] {
        var leading: [NSTextCheckingResult] = []
        var cursor = 0
        for m in matches {
            let gap = line.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            guard gap.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            leading.append(m)
            cursor = m.range.location + m.range.length
        }
        return leading.isEmpty ? Array(matches.prefix(1)) : leading
    }
}
