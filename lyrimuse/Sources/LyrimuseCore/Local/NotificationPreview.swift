import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 渠道编辑弹窗「预览」里那条示例报告:一份固定的假数据(不读真实听歌记录,打开就能看),标题、正文按引擎真推出去的
/// 逐字拼 —— 标题见 daily.go 的 dailyDigestTarget、weekly.go 的 weeklyDigestTitle,正文见 digest.go 的 digestBody。
/// 两边对得上靠共用样例 shared/testdata/notify/preview.json(引擎 notifypreview_test.go、selftest 各读一遍),
/// 改了引擎的文案这里跟着改。月报、年报跟周报同一个正文格式,只是标题不同,不单列。见 15 章决策 72。
/// 按平台排版时的几块(第一行、每类各行、新听的歌手)照 notifyrich.go 的 richSections 拼,见 15 章决策 75。
public enum NotificationPreview {
    public enum Kind: String, CaseIterable, Sendable {
        case daily, weekly

        /// 引擎推这一档时带的事件名(通用 Webhook 的 `event` 字段)。
        public var event: String {
            switch self {
            case .daily: return NotificationRouting.dailyDigest
            case .weekly: return NotificationRouting.weeklyDigest
            }
        }
    }

    /// 同引擎 digestTally:歌手 `sub` 为空;专辑、歌曲 `sub` 是歌手。
    public struct Tally: Equatable, Sendable {
        public let name: String
        public let sub: String
        public let count: Int

        public init(_ name: String, _ sub: String, _ count: Int) {
            self.name = name
            self.sub = sub
            self.count = count
        }

        /// 歌手。
        public init(_ name: String, _ count: Int) { self.init(name, "", count) }
    }

    /// 同引擎 digestStats 里推送要用的那几样。`prevPlays` 为 0 = 不跟上一期比(日报不比)。测试数据(`sample`)只填前面几样;
    /// 引擎算的真实报告(`NotificationTest.previewResult`)另带数据源、起止日期、封面和链接。
    public struct Stats: Equatable, Sendable {
        public let totalPlays: Int
        public let totalDurationMs: Int
        public let artists: [Tally]
        public let albums: [Tally]
        public let tracks: [Tally]
        public let prevPlays: Int
        public let prevLabel: String
        public let newArtists: Int
        public let newArtistNames: [String]
        public var truncated = false
        public var durationEstimated = false
        /// lastfm / listenbrainz;空 = 测试数据(按 Last.fm 画)。
        public var source = ""
        public var from = ""
        public var to = ""
        public var coverURL = ""
        public var link = ""

        public init(totalPlays: Int, totalDurationMs: Int, artists: [Tally], albums: [Tally], tracks: [Tally],
                    prevPlays: Int = 0, prevLabel: String = "", newArtists: Int = 0, newArtistNames: [String] = []) {
            self.totalPlays = totalPlays
            self.totalDurationMs = totalDurationMs
            self.artists = artists
            self.albums = albums
            self.tracks = tracks
            self.prevPlays = prevPlays
            self.prevLabel = prevLabel
            self.newArtists = newArtists
            self.newArtistNames = newArtistNames
        }

        /// 引擎 digestStats 的 JSON(json 标签见 digest.go)。
        public init(digestJSON o: [String: Any]) {
            func tallies(_ key: String) -> [Tally] {
                ((o[key] as? [[String: Any]]) ?? []).map { Tally($0["name"] as? String ?? "", $0["sub"] as? String ?? "", $0["count"] as? Int ?? 0) }
            }
            self.init(totalPlays: o["total_plays"] as? Int ?? 0, totalDurationMs: o["total_duration_ms"] as? Int ?? 0,
                      artists: tallies("top_artists"), albums: tallies("top_albums"), tracks: tallies("top_tracks"),
                      prevPlays: o["prev_plays"] as? Int ?? 0, prevLabel: o["prev_label"] as? String ?? "",
                      newArtists: o["new_artists"] as? Int ?? 0, newArtistNames: o["new_artist_names"] as? [String] ?? [])
            truncated = o["truncated"] as? Bool ?? false
            durationEstimated = o["duration_estimated"] as? Bool ?? false
            source = o["source"] as? String ?? ""
            from = o["from"] as? String ?? ""
            to = o["to"] as? String ?? ""
            coverURL = o["cover_url"] as? String ?? ""
            link = o["link"] as? String ?? ""
        }

        /// 「在 Last.fm 上看完整榜单」「数据来自 Last.fm」里的平台名(引擎 digestSourceName)。
        public var sourceName: String { source == "listenbrainz" ? "ListenBrainz" : "Last.fm" }
    }

    /// 排过版的一类:标题(歌手 / 专辑 / 歌曲,分栏的平台当栏名)、单独起一行时的小节名(`title`,「Top 歌手」)和每一行。
    public struct RichSection: Equatable, Sendable {
        public let heading: String
        public let title: String
        public let lines: [String]

        public init(heading: String, title: String? = nil, lines: [String]) {
            self.heading = heading
            self.title = title ?? "Top " + heading
            self.lines = lines
        }
    }

    /// 每类 10 条(「每类列出」的上限),按设置截前几条。周报的上一期叫法按报告语言写。
    public static func sample(_ kind: Kind, lang: ReportLanguage = .zhHans) -> Stats {
        switch kind {
        case .daily:
            return Stats(
                totalPlays: 42, totalDurationMs: 9_960_000,
                artists: [Tally("周杰伦", 12), Tally("方大同", 8), Tally("陈绮贞", 5), Tally("孙燕姿", 4), Tally("陶喆", 3),
                          Tally("王菲", 3), Tally("林忆莲", 2), Tally("卢广仲", 2), Tally("Prince", 1), Tally("D'Angelo", 1)],
                albums: [Tally("叶惠美", "周杰伦", 6), Tally("15", "方大同", 5), Tally("还是会寂寞", "陈绮贞", 4),
                         Tally("未完成", "孙燕姿", 3), Tally("黑色柳丁", "陶喆", 3), Tally("只爱陌生人", "王菲", 2),
                         Tally("范特西", "周杰伦", 2), Tally("野花", "林忆莲", 2), Tally("100 种生活", "卢广仲", 2),
                         Tally("橙月", "方大同", 1)],
                tracks: [Tally("晴天", "周杰伦", 4), Tally("春风吹", "方大同", 3), Tally("越洋电话", "陈绮贞", 3),
                         Tally("遇见", "孙燕姿", 2), Tally("爱很简单", "陶喆", 2), Tally("红豆", "王菲", 2),
                         Tally("以父之名", "周杰伦", 2), Tally("至少还有你", "林忆莲", 1), Tally("我爱你", "卢广仲", 1),
                         Tally("特别的人", "方大同", 1)],
                newArtists: 2, newArtistNames: ["Prince", "D'Angelo"])
        case .weekly:
            return Stats(
                totalPlays: 286, totalDurationMs: 64_320_000,
                artists: [Tally("方大同", 61), Tally("周杰伦", 48), Tally("Prince", 33), Tally("陈绮贞", 27), Tally("孙燕姿", 22),
                          Tally("陶喆", 18), Tally("D'Angelo", 15), Tally("王菲", 12), Tally("林忆莲", 9), Tally("卢广仲", 7)],
                albums: [Tally("JTW 西游记", "方大同", 29), Tally("叶惠美", "周杰伦", 21), Tally("For You", "Prince", 17),
                         Tally("还是会寂寞", "陈绮贞", 14), Tally("15", "方大同", 12), Tally("未完成", "孙燕姿", 11),
                         Tally("Voodoo", "D'Angelo", 10), Tally("黑色柳丁", "陶喆", 9), Tally("范特西", "周杰伦", 8),
                         Tally("只爱陌生人", "王菲", 7)],
                tracks: [Tally("NMW", "方大同", 11), Tally("晴天", "周杰伦", 9), Tally("For You", "Prince", 8),
                         Tally("越洋电话", "陈绮贞", 7), Tally("春风吹", "方大同", 7),
                         Tally("Untitled (How Does It Feel)", "D'Angelo", 6), Tally("遇见", "孙燕姿", 6),
                         Tally("爱很简单", "陶喆", 5), Tally("红豆", "王菲", 5), Tally("至少还有你", "林忆莲", 4)],
                prevPlays: 241, prevLabel: lang.words["prev_week"], newArtists: 5, newArtistNames: ["D'Angelo", "林忆莲", "卢广仲"])
        }
    }

    /// 日报按「今天 22 点推今天那期」的标题;周报是 `now` 所在周的上一周(周一到周日,同引擎 ListenBrainz 源)。
    public static func title(_ kind: Kind, now: Date, calendar: Calendar = .current, lang: ReportLanguage = .zhHans) -> String {
        let w = lang.words
        switch kind {
        case .daily:
            return w.f("title_today", [("date", w.date(now, calendar))])
        case .weekly:
            let today = calendar.startOfDay(for: now)
            // weekday:周日 1 … 周六 7;离本周一几天。
            let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
            let monday = calendar.date(byAdding: .day, value: -sinceMonday, to: today) ?? today
            let from = calendar.date(byAdding: .day, value: -7, to: monday) ?? monday
            let end = calendar.date(byAdding: .day, value: -1, to: monday) ?? monday
            return w.f("title_week", [("from", w.date(from, calendar)), ("to", w.date(end, calendar))])
        }
    }

    /// 同引擎 digestSummaryLine:总次数、跟上一期比(「前一周 241，↑19%」)、听了多久。
    public static func summaryLine(_ stats: Stats, lang: ReportLanguage = .zhHans) -> String {
        let w = lang.words
        var out: String
        if stats.truncated {
            out = w.count("plays_truncated", stats.totalPlays)
        } else {
            out = w.count("plays", stats.totalPlays)
            if stats.prevPlays > 0, !stats.prevLabel.isEmpty {
                out += w.f("compare", [("label", stats.prevLabel), ("prev", String(stats.prevPlays)),
                                       ("change", change(stats.totalPlays, stats.prevPlays, lang: lang))])
            }
        }
        if stats.totalDurationMs > 0 {
            let minutes = stats.totalDurationMs / 60000
            out += minutes >= 60 ? w.f("duration_hm", [("h", String(minutes / 60)), ("m", String(minutes % 60))])
                : w.f("duration_m", [("m", String(minutes))])
        }
        return out
    }

    /// 「↑12%」「↓32%」,四舍五入后是 0 写「持平」(同引擎 digestChange)。
    public static func change(_ cur: Int, _ prev: Int, lang: ReportLanguage = .zhHans) -> String {
        let pct = Int((Double(cur - prev) * 100 / Double(prev)).rounded())
        return pct > 0 ? "↑\(pct)%" : pct < 0 ? "↓\(-pct)%" : lang.words["flat"]
    }

    /// Bark 正文第一行是报告第一行(`summary`)时拆成副标题和其余几行;其余几行是空的就不拆。同引擎 barkSplitSummary。
    public static func barkSplit(_ text: String, summary: String) -> (subtitle: String, rest: String)? {
        guard text.hasPrefix(summary + "\n") else { return nil }
        let rest = text.dropFirst(summary.count + 1).drop(while: { $0 == "\n" })
        return rest.isEmpty ? nil : (summary, String(rest))
    }

    /// 同引擎 digestNewArtistsLine:「新听了 5 位歌手：A、B、C 等」;概况只写「新听了 5 位歌手」(引擎 richDigest.newLine);
    /// 一位都没有为空。
    public static func newArtistsLine(_ stats: Stats, style: DigestStyle = .full, lang: ReportLanguage = .zhHans) -> String {
        guard stats.newArtists > 0 else { return "" }
        let w = lang.words
        var line = w.count("new_artists", stats.newArtists)
        guard style != .overview, !stats.newArtistNames.isEmpty else { return line }
        line += w["names_lead"] + stats.newArtistNames.joined(separator: w["name_sep"])
        if stats.newArtists > stats.newArtistNames.count { line += w["more"] }
        return line
    }

    /// 每类截前 `n` 条;某类只有一条时不列(排名没意义),`n` 是 1 时照列(引擎 digestShown)。
    private static func shown(_ list: [Tally], _ n: Int) -> [Tally]? {
        let top = Array(list.prefix(n))
        return top.count > 1 || (top.count == 1 && n == 1) ? top : nil
    }

    /// 歌手、专辑、歌曲各自的第一名,一类一行(引擎 digestTopOnes)。
    private static func topOnes(_ stats: Stats, _ w: ReportWords, _ line: (String, Tally) -> String) -> [String] {
        [(w["label_artist"], stats.artists), (w["label_album"], stats.albums), (w["label_track"], stats.tracks)].compactMap { label, list in
            list.first.map { line(label, $0) }
        }
    }

    /// 同引擎 digestBodyStyled:精简、概况渲染各自的预设模板(`DigestTemplate.preset`);完整和自定义按默认正文拼
    /// (模板里的 `{body}` 就是它)。
    public static func body(_ stats: Stats, topN: Int, style: DigestStyle = .full, lang: ReportLanguage = .zhHans) -> String {
        let full = fullBody(stats, topN: topN, lang: lang)
        guard style == .brief || style == .overview, let preset = DigestTemplate.preset(style, lang: lang) else { return full }
        return preset.render(defaultTitle: "", defaultBody: full, stats: stats, topN: topN, lang: lang).body
    }

    /// 纯文本里一行:「1. 歌手 - 歌名（4）」,同引擎 digestBody 里那一行。
    static func plainItem(_ i: Int, _ t: Tally, _ w: ReportWords) -> String {
        w.f("item", [("i", String(i)), ("name", plainName(t, w)), ("n", String(t.count))])
    }

    /// 纯文本里的名字,专辑、歌曲带歌手,同引擎 digestTallyName。
    static func plainName(_ t: Tally, _ w: ReportWords) -> String {
        t.sub.isEmpty ? t.name : w.f("pair", [("artist", t.sub), ("name", t.name)])
    }

    private static func fullBody(_ stats: Stats, topN: Int, lang: ReportLanguage) -> String {
        let n = DigestTopN.resolved(topN)
        let w = lang.words
        var out = summaryLine(stats, lang: lang) + "\n"
        func section(_ heading: String, _ list: [Tally]) {
            guard let top = shown(list, n) else { return }
            out += "\n" + w[heading] + w["colon"] + "\n"
            for (i, t) in top.enumerated() { out += plainItem(i + 1, t, w) + "\n" }
        }
        section("head_artists", stats.artists)
        section("head_albums", stats.albums)
        section("head_tracks", stats.tracks)
        let line = newArtistsLine(stats, lang: lang)
        if !line.isEmpty { out += "\n" + line + "\n" }
        while out.hasSuffix("\n") { out.removeLast() }
        return out
    }

    /// 同引擎 richDigest.sections(不转义):完整列三类,歌手「1. 方大同 · 61」,专辑、歌曲「1. 叶惠美 — 周杰伦 · 21」;
    /// 精简只有一段「最常听」(「歌手：方大同 · 61」「专辑：JTW 西游记 — 方大同 · 29」);概况不列。
    public static func richSections(_ stats: Stats, topN: Int, style: DigestStyle = .full, lang: ReportLanguage = .zhHans) -> [RichSection] {
        let w = lang.words
        switch style {
        case .brief:
            let lines = topOnes(stats, w) { label, t in
                w.f("brief_line", [("label", label), ("name", t.sub.isEmpty ? t.name : "\(t.name) — \(t.sub)"), ("n", String(t.count))])
            }
            return lines.isEmpty ? [] : [RichSection(heading: w["most_played"], title: w["most_played"], lines: lines)]
        case .overview:
            return []
        case .full, .custom:
            break
        }
        let n = DigestTopN.resolved(topN)
        var out: [RichSection] = []
        for (heading, title, list) in [(w["col_artists"], w["head_artists"], stats.artists), (w["col_albums"], w["head_albums"], stats.albums),
                                       (w["col_tracks"], w["head_tracks"], stats.tracks)] {
            guard let top = shown(list, n) else { continue }
            out.append(RichSection(heading: heading, title: title, lines: top.enumerated().map { i, t in
                t.sub.isEmpty ? "\(i + 1). \(t.name) · \(t.count)" : "\(i + 1). \(t.name) — \(t.sub) · \(t.count)"
            }))
        }
        return out
    }

    /// App 侧真实预览缓存的键:哪一档、这一档的数据源偏好(空串 = 自动)、每类列几名、每日报告推当天还是前一天、报告语言。跟引擎
    /// digestpreview.go 的缓存键同一组输入(引擎那边是解析后的数据源和这一期的起点),任何一样变了就不用旧的结果。
    public static func previewCacheKey(_ kind: Kind, source: String, topN: Int, pushMinutes: Int, lang: ReportLanguage = .zhHans) -> String {
        let day = kind == .daily ? (DigestPushTime.dailyCoversSameDay(pushMinutes) ? "today" : "yesterday") : "-"
        return "\(kind.rawValue)|\(source)|\(DigestTopN.resolved(topN))|\(day)|\(lang.rawValue)"
    }

    /// 这一期的起止日期(含两头,YYYY-MM-DD),通用 Webhook 的 data 里写。日报是 `now` 那天,周报是上一周的周一到周日。
    public static func period(_ kind: Kind, now: Date, calendar: Calendar = .current) -> (from: String, to: String) {
        let today = calendar.startOfDay(for: now)
        switch kind {
        case .daily:
            return (isoDay(today, calendar), isoDay(today, calendar))
        case .weekly:
            let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
            let monday = calendar.date(byAdding: .day, value: -sinceMonday, to: today) ?? today
            let from = calendar.date(byAdding: .day, value: -7, to: monday) ?? monday
            let end = calendar.date(byAdding: .day, value: -1, to: monday) ?? monday
            return (isoDay(from, calendar), isoDay(end, calendar))
        }
    }

    private static func isoDay(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 通用 Webhook 的 data 里这一期的起止日期和每类条数。
    public struct WebhookPeriod: Sendable {
        public let from: String
        public let to: String
        public let topN: Int

        public init(from: String, to: String, topN: Int) {
            self.from = from
            self.to = to
            self.topN = topN
        }
    }

    /// 通用 Webhook 会 POST 的 JSON(引擎 notify.go 的 webhookPayload,报告多带 notifyrich.go 的 webhookDigestData),
    /// 字段顺序、转义同 Go 的 json.Marshal,只是这里分行缩进给人看(真发出去的是一行)。数据源按 Last.fm 画;
    /// 测试数据没有封面地址和榜单链接,`data` 里就不写;引擎算的真实报告有就带。
    public static func webhookJSON(event: String, title: String, body: String, sentAt: Date,
                                   data: Stats? = nil, period: WebhookPeriod? = nil) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(identifier: "UTC")
        var lines = [("app", "lyrimuse"), ("event", event), ("title", title), ("body", body), ("sent_at", iso.string(from: sentAt))]
            .map { "  \(jsonString($0.0)): \(jsonString($0.1))" }
        if let d = data, let p = period {
            let n = DigestTopN.resolved(p.topN)
            func tallies(_ list: [Tally]) -> String {
                let items = list.prefix(n).map { t in
                    var f = ["\"name\": \(jsonString(t.name))"]
                    if !t.sub.isEmpty { f.append("\"artist\": \(jsonString(t.sub))") }
                    f.append("\"count\": \(t.count)")
                    return "      {" + f.joined(separator: ", ") + "}"
                }
                return items.isEmpty ? "[]" : "[\n" + items.joined(separator: ",\n") + "\n    ]"
            }
            let from = d.from.isEmpty ? p.from : d.from, to = d.to.isEmpty ? p.to : d.to
            var f = ["    \"from\": \(jsonString(from))", "    \"to\": \(jsonString(to))",
                     "    \"source\": \(jsonString(d.source.isEmpty ? "lastfm" : d.source))", "    \"total_plays\": \(d.totalPlays)"]
            if d.truncated { f.append("    \"truncated\": true") }
            if d.prevPlays > 0 { f.append("    \"previous_plays\": \(d.prevPlays)") }
            if d.totalDurationMs / 60000 > 0 { f.append("    \"duration_minutes\": \(d.totalDurationMs / 60000)") }
            if d.durationEstimated { f.append("    \"duration_estimated\": true") }
            f += ["    \"top_artists\": \(tallies(d.artists))", "    \"top_albums\": \(tallies(d.albums))",
                  "    \"top_tracks\": \(tallies(d.tracks))"]
            if d.newArtists > 0 {
                let names = d.newArtistNames.map(jsonString).joined(separator: ", ")
                f.append("    \"new_artists\": {\"count\": \(d.newArtists), \"names\": [\(names)]}")
            }
            if !d.coverURL.isEmpty { f.append("    \"cover_url\": \(jsonString(d.coverURL))") }
            if !d.link.isEmpty { f.append("    \"link\": \(jsonString(d.link))") }
            lines.append("  \"data\": {\n" + f.joined(separator: ",\n") + "\n  }")
        }
        return "{\n" + lines.joined(separator: ",\n") + "\n}"
    }

    /// Go encoding/json 的字符串转义:引号、反斜杠、\n \r \t,其余控制字符 \u00XX,< > & 也转(Go 默认的 HTML 安全转义)。
    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "<", ">", "&", "\u{2028}", "\u{2029}": out += String(format: "\\u%04x", u.value)
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
