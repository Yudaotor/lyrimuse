import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 榜单卡跟 Last.fm 那张对齐要的几样纯逻辑:卡底一档的收听合计(`listening-activity`)、专辑 / 歌曲榜的写法合并、
/// 歌手榜展开行的「这位歌手听得最多的歌」。发请求在 App(`ListenBrainzChartsModel`)。见 12 章决策 132。
extension ListenBrainzStats {
    // MARK: - 收听合计

    /// `listening-activity` 回包:按天(周、月档)、按月(年档)、按年(全部)的收听数。各档都连带上一期的桶。
    public struct Activity: Equatable, Codable, Sendable {
        public struct Bucket: Equatable, Codable, Sendable {
            public let from: Date
            public let count: Int

            public init(from: Date, count: Int) {
                self.from = from
                self.count = count
            }
        }

        public let buckets: [Bucket]
        public let lastUpdated: Date?

        public init(buckets: [Bucket], lastUpdated: Date?) {
            self.buckets = buckets
            self.lastUpdated = lastUpdated
        }
    }

    /// 收听合计比榜单那份统计旧超过这么久就不用:少算的那段会让「前 N 首占 X%」偏高。
    public static let activityLagTolerance: TimeInterval = 36 * 3600

    public static func activityURL(root: String, user: String, range: Range) -> URL? {
        statsURL(root: root, user: user, path: "listening-activity", query: [URLQueryItem(name: "range", value: range.rawValue)])
    }

    /// 204 或空正文 = 还在算;认不出的 nil。
    public static func parseActivity(_ data: Data, status: Int) -> Outcome<Activity>? {
        if status == 204 || data.isEmpty { return .computing }
        guard let p = payload(data), let list = p["listening_activity"] as? [[String: Any]] else { return nil }
        let buckets: [Activity.Bucket] = list.compactMap { raw in
            guard let from = date(raw["from_ts"]) else { return nil }
            return Activity.Bucket(from: from, count: max(0, int(raw["listen_count"]) ?? 0))
        }
        return .ready(Activity(buckets: buckets, lastUpdated: date(p["last_updated"])))
    }

    /// 一档榜单那段时间的收听合计:起点落在榜单范围 `[from, to)` 里的桶相加(没有范围的全加)。收听合计那份统计比榜单旧超过
    /// `activityLagTolerance` 时 nil(不写合计);比榜单新时照用,多算进来的是榜单还没算的收听,占比只会略低。
    /// `floor` 是榜单那边已经数到的次数(专辑 / 歌曲榜各行相加、歌手榜最多那一位),合计比它还小说明两份统计没算同一批收听
    /// (当期榜单会把刚导入的旧收听也算进来),这时 nil:合计和占比都是错的数,见 12 章决策 132。
    public static func periodListens(activity: Activity, chart: Meta, floor: Int = 0) -> Int? {
        if let a = activity.lastUpdated, let c = chart.lastUpdated, c.timeIntervalSince(a) > activityLagTolerance { return nil }
        let total = activity.buckets.reduce(0) { sum, b in
            if let from = chart.from, b.from < from { return sum }
            if let to = chart.to, b.from >= to { return sum }
            return sum + b.count
        }
        return total < floor ? nil : total
    }

    /// `periodListens` 的 `floor`:每行一次收听只算一行的榜(专辑、歌曲)各行相加;歌手榜合唱会算给每一位,只取最多那一位。
    public static func listensFloor(entity: Entity, counts: [Int]) -> Int {
        entity == .artists ? (counts.max() ?? 0) : counts.reduce(0, +)
    }

    // MARK: - 写法合并

    /// 合并后的一行:显示次数最多的那种写法,次数相加;MBID、封面取显示的写法的,它没有就取并进来的写法的。
    public struct MergedRow: Equatable, Sendable {
        public let name: String
        public let artist: String
        public let count: Int
        /// 上一期名次:0 = 上一期没有,nil = 没有可比的上一期。
        public let previousRank: Int?
        public let mbid: String?
        public let caaReleaseMBID: String?
        /// 并进来的其它写法。
        public let variants: [ChartRow]
    }

    /// 专辑榜、歌曲榜按 Last.fm 那份同一把尺子(`ChartMerge`,`key` 给 `.songs()` / `.albums()`)合并,另外同一个 MBID 的行
    /// 一定并成一行(本期、上一期一起算:上一期某行跟本期某组的成员同一个 MBID,名次就对到那一组)。取合并后的前 `limit` 行。
    public static func mergedChart(current: [Row], previous: [Row]?, limit: Int, key: ChartMerge.KeyMemo) -> [MergedRow] {
        let all = current + (previous ?? [])
        func chartRow(_ r: Row) -> ChartRow { ChartRow(artist: r.artist, name: r.name, playcount: r.count) }
        func raw(_ artist: String, _ name: String) -> String { artist + "\u{1F}" + name }
        let family = all.map { key(chartRow($0)) }
        var parent = Array(all.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        var firstByFamily: [String: Int] = [:]
        var firstByMBID: [String: Int] = [:]
        for i in all.indices {
            if let j = firstByFamily[family[i]] { union(i, j) } else { firstByFamily[family[i]] = i }
            if let m = all[i].mbid {
                if let j = firstByMBID[m] { union(i, j) } else { firstByMBID[m] = i }
            }
        }
        // 每组的键取组里最靠前那一行的折叠键(根总是组里下标最小的那一行)。
        var groupKey: [String: String] = [:]
        for i in all.indices where groupKey[raw(all[i].artist, all[i].name)] == nil {
            groupKey[raw(all[i].artist, all[i].name)] = family[find(i)]
        }
        let memo = ChartMerge.KeyMemo { groupKey[raw($0.artist, $0.name)] ?? key($0) }
        var firstRow: [String: Row] = [:]
        for r in current where firstRow[raw(r.artist, r.name)] == nil { firstRow[raw(r.artist, r.name)] = r }
        let ranked = ChartMerge.chart(current: current.map(chartRow), previous: previous?.map(chartRow), limit: limit, key: memo)
        return ranked.map { line in
            let spellings = [raw(line.row.artist, line.row.name)] + line.row.variants.map { raw($0.artist, $0.name) }
            let rows = spellings.compactMap { firstRow[$0] }
            return MergedRow(name: line.row.name, artist: line.row.artist, count: line.row.playcount, previousRank: line.previousRank,
                             mbid: rows.lazy.compactMap(\.mbid).first, caaReleaseMBID: rows.lazy.compactMap(\.caaReleaseMBID).first,
                             variants: line.row.variants)
        }
    }

    // MARK: - 歌手展开

    /// 歌手榜上的一行:显示的名字和 MBID。
    public struct ChartArtist: Equatable, Sendable {
        public let name: String
        public let mbid: String?

        public init(name: String, mbid: String?) {
            self.name = name
            self.mbid = mbid
        }
    }

    /// 歌手榜每位歌手在这一档听得最多的歌,来自同一档的歌曲统计(`recordings` 按次数降序)。一首歌算给署名里的每一位歌手
    /// (ListenBrainz 的歌手榜也是这么数的):歌手的 MBID 在这首歌的 `artistMBIDs` 里,或者歌手名跟整串署名、署名里的某一位
    /// 是同一个人(`PlayCountFold.canonicalArtistKey`,繁简、大小写、罗马字艺名都算)。同一首歌的不同写法并成一首。
    /// `complete` = 这一档的歌取全了;没取全时 `partial`,每位歌手的歌是完整结果的前几首,共几首不能用。
    public static func artistTracks(artists: [ChartArtist], recordings: [Row], complete: Bool, perArtist: Int = 30) -> ArtistTracksBatch {
        var keyMemo: [String: String] = [:]
        func artistKey(_ name: String) -> String {
            if let hit = keyMemo[name] { return hit }
            let value = PlayCountFold.canonicalArtistKey(name)
            keyMemo[name] = value
            return value
        }
        var out: [String: ArtistTopTracks] = [:]
        for a in artists where out[a.name] == nil {
            let target = artistKey(a.name)
            var tracks: [ArtistTopTracks.Track] = []
            var count = 0
            var plays = 0
            for r in recordings {
                let byMBID = a.mbid.map { r.artistMBIDs.contains($0) } ?? false
                let byName = byMBID || artistKey(r.artist) == target || r.credits.contains { artistKey($0) == target }
                guard byName else { continue }
                count += 1
                plays += r.count
                if tracks.count < perArtist { tracks.append(.init(name: r.name, artist: r.artist, playCount: r.count)) }
            }
            if !tracks.isEmpty { out[a.name] = ArtistTopTracks(tracks: tracks, trackCount: count, playCount: plays) }
        }
        return ArtistTracksBatch(rows: out, complete: complete, partial: !complete).mergingSameSong()
    }
}
