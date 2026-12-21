import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 最近记录里按上送写法记下的行,怎么显示、去哪找本机封面。引擎上送前按 Last.fm 编目把播放器报的写法改成编目条目的写法
/// (`ScrobbleRewriteFamilies`),Last.fm / ListenBrainz 的最近记录列的是改写后的那一份。
///
/// 显示:播放器报的歌手名只有中日韩文字、上送的歌手名一个中日韩字也没有(`周杰伦` → `Jay Chou`),而且播放器报的歌手名
/// (合唱归首位)本身在编目里有正规条目(`cataloguedArtists`)时,这一行按播放器报的写法显示,歌名按 `PlayCountFold.foldTitle`
/// 折叠后相同才一起换,不同就留上送的歌名。编目里没有这个中文名的(播放器给外国歌手配的中文译名)照旧显示上送的写法。
/// 只差繁简、外文改成中文这些改写也照旧:Last.fm 自己也会把歌手名纠成繁体,只换本机改写的那几行,列表里反而两种写法混排。
/// 见 12 章决策 210。封面:上送写法在本机缓存里查不到时,按播放器报的写法再查。
///
/// 只认一种本机写法:几种本机写法改写成同一个上送写法时不换显示,封面按本机写法依次查。键同
/// `LastfmStatsService.playCountKey`(去首尾空白、小写)。
public enum ScrobbleRewriteDisplay {
    public struct Form: Hashable, Codable, Sendable {
        public var artist: String
        public var title: String

        public init(artist: String, title: String) {
            self.artist = artist
            self.title = title
        }
    }

    public struct Entry: Hashable, Codable, Sendable {
        /// 改写成这个上送写法的本机写法,按歌手、歌名排好。
        public var locals: [Form]
        /// 显示用的写法,不换显示时是 nil。
        public var display: Form?

        public init(locals: [Form], display: Form?) {
            self.locals = locals
            self.display = display
        }
    }

    public static func key(artist: String, title: String) -> String {
        artist.trimmingCharacters(in: .whitespaces).lowercased()
            + "|" + title.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 改写结论 → 上送写法的键 → 本机写法和显示写法。`catalogued` 是 `cataloguedArtists` 的结果。
    public static func derive(_ rewrites: [ScrobbleRewriteFamilies.Rewrite], catalogued: Set<String>) -> [String: Entry] {
        var groups: [String: (sent: Form, locals: Set<Form>)] = [:]
        for r in rewrites {
            let local = Form(artist: r.artist.trimmingCharacters(in: .whitespaces), title: r.title.trimmingCharacters(in: .whitespaces))
            let sent = Form(artist: r.sentArtist.trimmingCharacters(in: .whitespaces),
                            title: r.sentTitle.trimmingCharacters(in: .whitespaces))
            guard !local.artist.isEmpty, !local.title.isEmpty, !sent.artist.isEmpty, !sent.title.isEmpty,
                  key(artist: local.artist, title: local.title) != key(artist: sent.artist, title: sent.title) else { continue }
            let k = key(artist: sent.artist, title: sent.title)
            groups[k, default: (sent, [])].locals.insert(local)
        }
        var out: [String: Entry] = [:]
        for (k, g) in groups {
            let locals = g.locals.sorted { ($0.artist, $0.title) < ($1.artist, $1.title) }
            out[k] = Entry(locals: locals,
                           display: locals.count == 1 ? displayForm(local: locals[0], sent: g.sent, catalogued: catalogued) : nil)
        }
        return out
    }

    /// 一条改写该怎么显示,不换给 nil。
    static func displayForm(local: Form, sent: Form, catalogued: Set<String>) -> Form? {
        guard cjkOnly(local.artist), !containsCJK(sent.artist),
              catalogued.contains(artistKey(ArtistCredit.mergeArtist(local.artist))) else { return nil }
        let title = PlayCountFold.foldTitle(local.title) == PlayCountFold.foldTitle(sent.title) ? local.title : sent.title
        return Form(artist: local.artist, title: title)
    }

    public static func artistKey(_ artist: String) -> String {
        artist.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 编目里有正规条目的歌手名(`artistKey`):判成 `keep` 且原样那条有 mbid 或听众够数的,判成 `match` 的上送歌手名。
    /// 听众门槛同引擎 `lastfmCatalogListenersMin`。
    static let cataloguedListenersMin = 500

    private struct CatalogDecision: Decodable {
        struct Own: Decodable {
            var mbid: String?
            var listeners: Int?
        }
        var verdict: String?
        var artist: String?
        var own: Own?
    }

    public static func cataloguedArtists(fromCatalog data: Data, source: URL) -> Set<String> {
        guard let all = FileIO.decodeJSON([String: CatalogDecision].self, from: data, source: source) else { return [] }
        var out = Set<String>()
        for (key, d) in all {
            guard let nl = key.firstIndex(of: "\n") else { continue }
            let artist = d.artist.flatMap { $0.isEmpty ? nil : $0 } ?? String(key[..<nl])
            switch d.verdict {
            case "match":
                out.insert(artistKey(artist))
            case "keep" where !(d.own?.mbid ?? "").isEmpty || (d.own?.listeners ?? 0) >= cataloguedListenersMin:
                out.insert(artistKey(artist))
            default:
                break
            }
        }
        out.remove("")
        return out
    }

    /// 读引擎的 Last.fm 编目结论(`ScrobbleRewriteFamilies` 读的那一份),读不到给空。
    public static func loadCataloguedArtists(configDir: URL = LyrimusePaths.configDir) -> Set<String> {
        let url = configDir.appendingPathComponent(ScrobbleRewriteFamilies.catalogFileName)
        guard let data = FileIO.read(url) else { return [] }
        return cataloguedArtists(fromCatalog: data, source: url)
    }

    /// 字母都是汉字、假名、谚文,至少有一个;空格、标点、数字不算字母。
    public static func cjkOnly(_ s: String) -> Bool {
        var cjk = false
        for scalar in s.unicodeScalars where scalar.properties.isAlphabetic {
            guard isCJK(scalar) else { return false }
            cjk = true
        }
        return cjk
    }

    public static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.isAlphabetic && isCJK($0) }
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true // 汉字
        case 0x3005...0x3007, 0x3021...0x3029, 0x3038...0x303B: return true // 々〆〇、苏州码子
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return true // 假名
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF, 0xFFA0...0xFFDC: return true // 谚文
        default: return false
        }
    }

    // MARK: - 全局表

    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [String: Entry] = [:]
    nonisolated(unsafe) private static var revisionValue = 0

    /// 表换过几次。按它记住的结果(本机封面兜底)拿它判过没过期。
    public static var revision: Int {
        lock.lock()
        defer { lock.unlock() }
        return revisionValue
    }

    /// 灌入 `derive` 的结果(别名表套用时一起灌,`LastfmStatsService.commitLocalAliases`)。返回表变了没有。
    @discardableResult
    public static func setTable(_ newTable: [String: Entry]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard newTable != table else { return false }
        table = newTable
        revisionValue &+= 1
        return true
    }

    public static func entry(artist: String, title: String) -> Entry? {
        let k = key(artist: artist, title: title)
        lock.lock()
        defer { lock.unlock() }
        return table[k]
    }

    /// 这一行显示的歌手、歌名;不在表里、不换显示的原样给回。
    public static func display(artist: String, title: String) -> Form {
        entry(artist: artist, title: title)?.display ?? Form(artist: artist, title: title)
    }

    /// 查本机封面时依次试的写法:先是这一行自己的,再是改写成它的那几种本机写法。
    public static func coverSpellings(artist: String, title: String) -> [Form] {
        [Form(artist: artist, title: title)] + (entry(artist: artist, title: title)?.locals ?? [])
    }
}
