import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 离线统计(榜单、歌手地区)的纯逻辑:各档对应的 `range`、地址、回包解析、名次升降、「统计更新于」和重取判据。
/// 发请求在 App(`ListenBrainzStatsService`)。这些接口公开,请求不带令牌。见 12 章决策 128。
///
/// 接口的实际行为(公开账号实测):
/// - 统计是 ListenBrainz 离线算的:`this_week` / `this_month` / `this_year` 大约晚一天,`all_time` 和 `artist-map` 能晚一到三个月;
///   范围是按 UTC 的自然周(周一起)、自然月、自然年,`week` / `month` / `year` 是上一个完整周期。
/// - 回包带 `last_updated`(这份统计算出来的时刻)、`from_ts` / `to_ts`(范围;当期的 `to_ts` 是周期末,不是「算到哪天」)。
/// - 某个范围还没算出来时回 204、空正文。
/// - `recordings` 的 `all_time` 只算前 1000 首,`total_recording_count` 封顶 1000。
/// - `artist-map` 的国家码是 ISO 3166-1 三位码(`GBR`),`Locale.localizedString(forRegionCode:)` 认得。
public enum ListenBrainzStats {
    /// 榜单种类 ↔ 接口路径。
    public enum Entity: String, CaseIterable, Sendable {
        case artists
        case releaseGroups = "release-groups"
        case recordings

        /// 回包里列表的键、条目名的键、总数的键。
        var listKey: String {
            switch self {
            case .artists: return "artists"
            case .releaseGroups: return "release_groups"
            case .recordings: return "recordings"
            }
        }

        var nameKey: String {
            switch self {
            case .artists: return "artist_name"
            case .releaseGroups: return "release_group_name"
            case .recordings: return "track_name"
            }
        }

        var totalKey: String {
            switch self {
            case .artists: return "total_artist_count"
            case .releaseGroups: return "total_release_group_count"
            case .recordings: return "total_recording_count"
            }
        }

        var mbidKey: String {
            switch self {
            case .artists: return "artist_mbid"
            case .releaseGroups: return "release_group_mbid"
            case .recordings: return "recording_mbid"
            }
        }

        /// 榜单种类(Last.fm 那份的 `artists` / `albums` / `tracks`)对应的实体。
        public init?(chartKind: String) {
            switch chartKind {
            case "artists": self = .artists
            case "albums": self = .releaseGroups
            case "tracks": self = .recordings
            default: return nil
            }
        }
    }

    public enum Range: String, CaseIterable, Sendable {
        case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year", allTime = "all_time"
        case week, month, year

        /// 当期档对应的上一期;`all_time` 和上一期档自己没有。
        public var previous: Range? {
            switch self {
            case .thisWeek: return .week
            case .thisMonth: return .month
            case .thisYear: return .year
            default: return nil
            }
        }
    }

    /// 榜单四档(时段键沿用 Last.fm 那份的 `7day` / `1month` / `12month` / `overall`,界面叫「本周 / 本月 / 今年 / 全部」)
    /// 对应的当期 `range`。认不出的 nil。
    public static func range(forPeriod period: String) -> Range? {
        switch period {
        case "7day": return .thisWeek
        case "1month": return .thisMonth
        case "12month": return .thisYear
        case "overall": return .allTime
        default: return nil
        }
    }

    /// 歌手地区三档(跟收听时段共用一颗切换,`ListeningHours.Span`)对应的 `range`。
    public static func range(forSpan span: ListeningHours.Span) -> Range {
        switch span {
        case .month: return .thisMonth
        case .year: return .thisYear
        case .overall: return .allTime
        }
    }

    /// 接口一次最多给这么多条。
    public static let maxCount = 100

    public static func chartURL(root: String, user: String, entity: Entity, range: Range, count: Int, offset: Int = 0) -> URL? {
        statsURL(root: root, user: user, path: entity.rawValue, query: [
            URLQueryItem(name: "range", value: range.rawValue),
            URLQueryItem(name: "count", value: String(min(max(count, 1), maxCount))),
            URLQueryItem(name: "offset", value: String(max(offset, 0))),
        ])
    }

    public static func artistMapURL(root: String, user: String, range: Range) -> URL? {
        statsURL(root: root, user: user, path: "artist-map", query: [URLQueryItem(name: "range", value: range.rawValue)])
    }

    static func statsURL(root: String, user: String, path: String, query: [URLQueryItem]) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))),
              var components = URLComponents(string: ListenBrainzReadAPI.root(root) + "/1/stats/user/" + encoded + "/" + path)
        else { return nil }
        components.queryItems = query
        return components.url
    }

    /// 榜单一行在网上的页面:歌手、专辑组是 ListenBrainz 的歌手页、专辑页,录音是 MusicBrainz 的录音页(ListenBrainz 没有录音页)。
    /// 没有 MBID 的 nil。
    public static func pageURL(entity: Entity, mbid: String?) -> URL? {
        guard let id = mbid?.lowercased(), UUID(uuidString: id) != nil else { return nil }
        switch entity {
        case .artists: return URL(string: "https://listenbrainz.org/artist/\(id)/")
        case .releaseGroups: return URL(string: "https://listenbrainz.org/album/\(id)/")
        case .recordings: return URL(string: "https://musicbrainz.org/recording/\(id)")
        }
    }

    /// 没有 MBID 的行按名字去 MusicBrainz 搜。歌手走普通搜索(连别名、排序名一起搜);专辑组、录音走高级搜索,
    /// 名字和歌手各是一个短语,不然歌手名会被当成歌名的一部分去搜。名字是空的 nil。
    public static func searchURL(entity: Entity, name: String, artist: String) -> URL? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        func phrase(_ field: String, _ value: String) -> String {
            field + ":\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var components = URLComponents(string: "https://musicbrainz.org/search")!
        switch entity {
        case .artists:
            components.queryItems = [URLQueryItem(name: "type", value: "artist"), URLQueryItem(name: "query", value: name)]
        case .releaseGroups, .recordings:
            let field = entity == .recordings ? "recording" : "releasegroup"
            // 歌手同时比 artist(署名串)和 artistname(连歌手别名):署名是「G.E.M.」、播放器报「邓紫棋」时只有后者比得上。
            let query = artist.isEmpty ? phrase(field, name)
                : phrase(field, name) + " AND (" + phrase("artist", artist) + " OR " + phrase("artistname", artist) + ")"
            components.queryItems = [URLQueryItem(name: "type", value: entity == .recordings ? "recording" : "release_group"),
                                     URLQueryItem(name: "method", value: "advanced"), URLQueryItem(name: "query", value: query)]
        }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// 行点开去哪:有 MBID 去实体页(`pageURL`),没有就按名字搜(`searchURL`)。
    public static func pageOrSearchURL(entity: Entity, mbid: String?, name: String, artist: String) -> URL? {
        pageURL(entity: entity, mbid: mbid) ?? searchURL(entity: entity, name: name, artist: artist)
    }

    /// 一条收听点开去哪,依次:服务端映射的录音、提交时带的录音、这条带的(没带就用本机记下的)ISRC 唯一命中的录音
    /// (`isrcRecording`)、这个 ISRC 在 MusicBrainz 上的页面(一号多录音、还没问过时列出这个号下的录音)、按名字搜。
    /// 见 12 章决策 148。
    public static func recordingPageURL(mappedMBID: String?, submittedMBID: String?, isrc: String?, title: String, artist: String,
                                        isrcRecording: (String) -> String?) -> URL? {
        if let url = pageURL(entity: .recordings, mbid: mappedMBID) ?? pageURL(entity: .recordings, mbid: submittedMBID) {
            return url
        }
        if let code = isrc?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), isISRC(code) {
            if let url = pageURL(entity: .recordings, mbid: isrcRecording(code)) { return url }
            return URL(string: "https://musicbrainz.org/isrc/\(code)")
        }
        return searchURL(entity: .recordings, name: title, artist: artist)
    }

    /// ISRC 的形状:2 位国家 + 3 位登记者(字母数字)+ 7 位数字。
    static func isISRC(_ code: String) -> Bool {
        let chars = Array(code.utf8)
        guard chars.count == 12 else { return false }
        for (i, c) in chars.enumerated() {
            let digit = c >= 48 && c <= 57, upper = c >= 65 && c <= 90
            switch i {
            case 0, 1: if !upper { return false }
            case 2, 3, 4: if !(digit || upper) { return false }
            default: if !digit { return false }
            }
        }
        return true
    }

    // MARK: - 解析

    /// 榜单的一行。歌手榜 `artist` 是空串。
    public struct Row: Equatable, Sendable {
        public let name: String
        public let artist: String
        public let count: Int
        /// 这一行实体的 MBID(歌手 / 专辑组 / 录音),没映射上 nil。
        public let mbid: String?
        public let caaReleaseMBID: String?
        /// 专辑、歌曲行署名里各位歌手的 MBID(`artist_mbids`)和各自的署名写法(`artists[].artist_credit_name`);歌手榜为空。
        public let artistMBIDs: [String]
        public let credits: [String]

        public init(name: String, artist: String, count: Int, mbid: String? = nil, caaReleaseMBID: String? = nil,
                    artistMBIDs: [String] = [], credits: [String] = []) {
            self.name = name
            self.artist = artist
            self.count = count
            self.mbid = mbid
            self.caaReleaseMBID = caaReleaseMBID
            self.artistMBIDs = artistMBIDs
            self.credits = credits
        }

        /// 跟上一期对齐的键:同一实体的 MBID 优先,没有时按署名 + 名称(不分大小写)。
        public var key: String {
            if let mbid { return "mbid:" + mbid.lowercased() }
            return ChartComparison.key(artist: artist, name: name)
        }
    }

    /// 一档统计的元信息。
    public struct Meta: Equatable, Codable, Sendable {
        /// 这份统计算出来的时刻。
        public let lastUpdated: Date?
        public let from: Date?
        public let to: Date?
        /// 这一档一共多少条(`total_*_count`),`recordings` 的 `all_time` 封顶 1000。
        public let total: Int?

        public init(lastUpdated: Date?, from: Date?, to: Date?, total: Int?) {
            self.lastUpdated = lastUpdated
            self.from = from
            self.to = to
            self.total = total
        }
    }

    public struct Chart: Equatable, Sendable {
        public let rows: [Row]
        public let meta: Meta

        public init(rows: [Row], meta: Meta) {
            self.rows = rows
            self.meta = meta
        }

        /// 这一档的收听合计(行上的次数相加;只算取回来的那几行)。
        public var listens: Int { rows.reduce(0) { $0 + $1.count } }
    }

    /// 一次统计请求的结果:取到了,或者 ListenBrainz 还没算出这一档(204)。
    public enum Outcome<Value: Equatable & Sendable>: Equatable, Sendable {
        case ready(Value)
        case computing
    }

    static func payload(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["payload"] as? [String: Any]
    }

    static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func date(_ value: Any?) -> Date? {
        guard let n = int(value), n > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(n))
    }

    static func text(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// MBID 只认 UUID 形状(小写);别的当没有。
    static func mbid(_ value: Any?) -> String? {
        guard let s = text(value)?.lowercased(), UUID(uuidString: s) != nil else { return nil }
        return s
    }

    static func meta(_ p: [String: Any], totalKey: String?, cap: Int? = nil) -> Meta {
        var total = totalKey.flatMap { int(p[$0]) }
        if let cap, let t = total { total = min(t, cap) }
        return Meta(lastUpdated: date(p["last_updated"]), from: date(p["from_ts"]), to: date(p["to_ts"]), total: total)
    }

    /// 榜单回包。204 或空正文 = 还在算;认不出的 nil。没有名字的行丢掉。
    public static func parseChart(_ data: Data, status: Int, entity: Entity) -> Outcome<Chart>? {
        if status == 204 || data.isEmpty { return .computing }
        guard let p = payload(data), let list = p[entity.listKey] as? [[String: Any]] else { return nil }
        let rows: [Row] = list.compactMap { raw in
            guard let name = text(raw[entity.nameKey]) else { return nil }
            let artist = entity == .artists ? "" : (text(raw["artist_name"]) ?? "")
            let credits = entity == .artists ? [] : ((raw["artists"] as? [[String: Any]]) ?? []).compactMap { text($0["artist_credit_name"]) }
            let artistMBIDs = entity == .artists ? [] : ((raw["artist_mbids"] as? [Any]) ?? []).compactMap { mbid($0) }
            return Row(name: name, artist: artist, count: max(0, int(raw["listen_count"]) ?? 0),
                       mbid: mbid(raw[entity.mbidKey]), caaReleaseMBID: mbid(raw["caa_release_mbid"]),
                       artistMBIDs: artistMBIDs, credits: credits)
        }
        let cap = entity == .recordings && (p["range"] as? String) == Range.allTime.rawValue ? 1000 : nil
        return .ready(Chart(rows: rows, meta: meta(p, totalKey: entity.totalKey, cap: cap)))
    }

    /// 本期每一行在上一期里的名次:上一期没有这一档(全部、还在算、没取到)时全是 nil;上一期榜里没有的是 0。
    public static func previousRanks(current: [Row], previous: [Row]?) -> [Int?] {
        guard let previous else { return current.map { _ in nil } }
        return ChartComparison.previousRanks(current: current.map(\.key), previous: previous.map(\.key)).map { $0 }
    }

    /// `artist-map` 回包 → 歌手地区卡那一档的数据(同 Last.fm 那份的形状):各国家或地区按收听数从多到少,
    /// 每个地区列收听最多的几位歌手。ListenBrainz 只列查得到国家的歌手,所以没有「查询中」「未查到」。
    public static func parseArtistMap(_ data: Data, status: Int, namesPerRegion: Int = 6) -> Outcome<Regions>? {
        if status == 204 || data.isEmpty { return .computing }
        guard let p = payload(data), let list = p["artist_map"] as? [[String: Any]] else { return nil }
        var regions: [ArtistRegions.Region] = list.compactMap { raw in
            guard let code = text(raw["country"]) else { return nil }
            let plays = max(0, int(raw["listen_count"]) ?? 0)
            let artists = ((raw["artists"] as? [[String: Any]]) ?? [])
                .compactMap { a -> (String, Int)? in text(a["artist_name"]).map { ($0, int(a["listen_count"]) ?? 0) } }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
                .prefix(namesPerRegion).map(\.0)
            return ArtistRegions.Region(code: code.uppercased(), plays: plays, artists: Array(artists))
        }
        regions = regions.filter { $0.plays > 0 }.sorted { $0.plays != $1.plays ? $0.plays > $1.plays : $0.code < $1.code }
        let period = ArtistRegions.Period(topArtists: 0, covered: regions.reduce(0) { $0 + $1.plays }, pending: 0,
                                          pendingArtists: [], unresolved: 0, unresolvedArtists: [], regions: regions)
        return .ready(Regions(period: period, meta: meta(p, totalKey: nil)))
    }

    public struct Regions: Equatable, Sendable {
        public let period: ArtistRegions.Period
        public let meta: Meta

        public init(period: ArtistRegions.Period, meta: Meta) {
            self.period = period
            self.meta = meta
        }
    }

    // MARK: - 新鲜度

    /// 当期档离 `last_updated` 超过这么久就算落后(正常大约晚一天)。
    public static let currentLagThreshold: TimeInterval = 3 * 86_400
    /// `all_time`、`artist-map` 这类本来就几周才重算一次的,超过这么久才提。
    public static let allTimeLagThreshold: TimeInterval = 7 * 86_400

    /// 卡底那句「统计更新于 X」之外要不要再说一句「这一档 ListenBrainz 还没重新计算」:不知道什么时候算的不说。
    public static func lagging(range: Range, lastUpdated: Date?, now: Date) -> Bool {
        guard let lastUpdated else { return false }
        let age = now.timeIntervalSince(lastUpdated)
        return age > (range == .allTime ? allTimeLagThreshold : currentLagThreshold)
    }

    /// 同一档两次取数的最短间隔。
    public static let minRefetchInterval: TimeInterval = 15 * 60
    /// 手上这份统计算出来不到这么久时不重取(ListenBrainz 一天才重算一两次)。
    public static let freshFor: TimeInterval = 6 * 3600

    /// 这一档要不要去重取:没取过要;取过不到 15 分钟不要;手上那份算出来不到 6 小时不要;其余要。上一次是 204 时
    /// 没有 `lastUpdated`,只看 15 分钟。
    public static func needsRefetch(fetchedAt: Date?, lastUpdated: Date?, now: Date) -> Bool {
        guard let fetchedAt else { return true }
        if now.timeIntervalSince(fetchedAt) < minRefetchInterval, fetchedAt <= now { return false }
        if let lastUpdated, now.timeIntervalSince(lastUpdated) < freshFor, lastUpdated <= now { return false }
        return true
    }
}

extension ArtistRegions.Period {
    public init(topArtists: Int, covered: Int, pending: Int, pendingArtists: [String], unresolved: Int,
                unresolvedArtists: [String], regions: [ArtistRegions.Region]) {
        self.topArtists = topArtists
        self.covered = covered
        self.pending = pending
        self.pendingArtists = pendingArtists
        self.unresolved = unresolved
        self.unresolvedArtists = unresolvedArtists
        self.regions = regions
    }
}

extension ArtistRegions.Region {
    public init(code: String, plays: Int, artists: [String]) {
        self.code = code
        self.plays = plays
        self.artists = artists
    }
}
