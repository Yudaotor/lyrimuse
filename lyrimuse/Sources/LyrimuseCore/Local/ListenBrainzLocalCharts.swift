import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 的三张榜按本机收听历史(`ListenBrainzHistory.Aggregate` 的逐次收听)算,口径同 Last.fm:滚动窗口
/// 近 7 / 30 / 365 天(`ChartComparison.span`)和全部,上一期是紧挨着本期之前、同样长的窗口;一条收听的署名照原样记给一行歌手
/// (合唱归首位交给引擎的歌手合并)。服务端的统计只用来按名字补 MBID、封面(`serverIndex` / `enrichment`)。
/// 本期窗口是 `(now - span, ∞)`,上一期是 `(now - 2span, now - span]`,两段不重叠。见 12 章决策 139。
public enum ListenBrainzLocalCharts {
    /// 一个窗口里的三种原始行(按次数从多到少,平手时最近听过的在前,再按写法排)和这个窗口的收听合计。
    /// 歌手行的 `artist` 为空;专辑行只数写了专辑的收听。
    public struct Tally: Equatable, Sendable {
        public let artists: [ListenBrainzStats.Row]
        public let albums: [ListenBrainzStats.Row]
        public let tracks: [ListenBrainzStats.Row]
        public let listens: Int

        public func rows(_ kind: String) -> [ListenBrainzStats.Row] {
            switch kind {
            case "artists": return artists
            case "albums": return albums
            default: return tracks
            }
        }
    }

    /// 一档的本期、上一期。全部档没有上一期。
    public struct PeriodTally: Equatable, Sendable {
        public let current: Tally
        public let previous: Tally?
        public let previousFrom: Date?
        public let previousTo: Date?

        /// 拿来比名次的上一期:上一期一次收听都没有(本机历史没那么长)同 Last.fm 不比,行上不出名次升降。
        public var comparablePrevious: Tally? {
            previous.flatMap { $0.listens > 0 ? $0 : nil }
        }
    }

    /// 本期下界(不含)和上一期 `(from, to]`;全部档本期没有下界、没有上一期。
    public static func bounds(period: String, now: Date) -> (from: Int64?, previous: (from: Int64, to: Int64)?) {
        guard let span = ChartComparison.span(forPeriod: period) else { return (nil, nil) }
        let w = ChartComparison.previousWindow(span: span, now: now)
        let from = Int64(w.to.timeIntervalSince1970)
        return (from, (Int64(w.from.timeIntervalSince1970), from))
    }

    public static func period(_ aggregate: ListenBrainzHistory.Aggregate, period: String, now: Date) -> PeriodTally {
        let b = bounds(period: period, now: now)
        let current = tally(aggregate, after: b.from, through: nil)
        guard let prev = b.previous else { return PeriodTally(current: current, previous: nil, previousFrom: nil, previousTo: nil) }
        return PeriodTally(current: current, previous: tally(aggregate, after: prev.from, through: prev.to),
                           previousFrom: Date(timeIntervalSince1970: TimeInterval(prev.from)),
                           previousTo: Date(timeIntervalSince1970: TimeInterval(prev.to)))
    }

    /// 一行的收听次数和最近一次收听时刻。
    private struct TallyAcc {
        var count = 0
        var last = Int64.min
        mutating func add(_ n: Int, _ t: Int64) {
            count += n
            last = max(last, t)
        }
    }

    /// `(after, through]` 里的收听;`after` 为 nil 不设下界,`through` 为 nil 不设上界。没有逐次收听的写法(老格式)只在两头都
    /// 不设界时按次数算,算不进有界的窗口。
    public static func tally(_ aggregate: ListenBrainzHistory.Aggregate, after: Int64?, through: Int64?) -> Tally {
        let unbounded = after == nil && through == nil
        func inside(_ t: Int64) -> Bool {
            if let after, t <= after { return false }
            if let through, t > through { return false }
            return true
        }
        var tracks: [String: (artist: String, name: String, acc: TallyAcc)] = [:]
        var albums: [String: (artist: String, name: String, acc: TallyAcc)] = [:]
        var artists: [String: TallyAcc] = [:]
        var listens = 0
        for bucket in aggregate.forms.values {
            for form in bucket {
                let raw = form.artist + "\u{1F}" + form.title
                guard let plays = form.plays else {
                    guard unbounded, form.count > 0 else { continue }
                    tracks[raw, default: (form.artist, form.title, TallyAcc())].acc.add(form.count, form.last)
                    artists[form.artist, default: TallyAcc()].add(form.count, form.last)
                    listens += form.count
                    continue
                }
                var n = 0
                var last = Int64.min
                for p in plays where inside(p.t) {
                    n += 1
                    last = max(last, p.t)
                    if let i = p.a, let names = form.albums, i < names.count {
                        let album = names[i].trimmingCharacters(in: .whitespacesAndNewlines)
                        if !album.isEmpty {
                            albums[form.artist + "\u{1F}" + album, default: (form.artist, album, TallyAcc())].acc.add(1, p.t)
                        }
                    }
                }
                guard n > 0 else { continue }
                tracks[raw, default: (form.artist, form.title, TallyAcc())].acc.add(n, last)
                artists[form.artist, default: TallyAcc()].add(n, last)
                listens += n
            }
        }
        func sorted(_ rows: [(artist: String, name: String, acc: TallyAcc)]) -> [ListenBrainzStats.Row] {
            rows.sorted { a, b in
                if a.acc.count != b.acc.count { return a.acc.count > b.acc.count }
                if a.acc.last != b.acc.last { return a.acc.last > b.acc.last }
                if a.artist != b.artist { return a.artist < b.artist }
                return a.name < b.name
            }.map { ListenBrainzStats.Row(name: $0.name, artist: $0.artist, count: $0.acc.count) }
        }
        return Tally(artists: sorted(artists.map { ("", $0.key, $0.value) }),
                     albums: sorted(Array(albums.values)), tracks: sorted(Array(tracks.values)), listens: listens)
    }

    // MARK: - 服务端补 MBID、封面

    /// 服务端统计里一行能补给本机行的东西。`name` 是服务端那一行的写法(带 MBID 的行即 MusicBrainz 规范名),歌手榜拿它排显示名。
    public struct Enrichment: Equatable, Sendable {
        public let name: String
        public let mbid: String?
        public let caaReleaseMBID: String?
        public let artistMBIDs: [String]
    }

    /// 同一把尺子判「同一个」:歌曲 `PlayCountFold.familyKey`、专辑 `albumFamilyKey`、歌手 `canonicalArtistKey`(合唱归首位)。
    public static func matchKey(kind: String, artist: String, name: String) -> String {
        switch kind {
        case "artists": return PlayCountFold.canonicalArtistKey(name)
        case "albums": return PlayCountFold.albumFamilyKey(artist: artist, album: name)
        default: return PlayCountFold.familyKey(artist: artist, title: name)
        }
    }

    /// 服务端同一种统计的几份原始行(先给的优先,同一份里排前的优先)→ 按 `matchKey` 查的表。没有 MBID 的行不收。
    public static func serverIndex(kind: String, rows lists: [[ListenBrainzStats.Row]]) -> [String: Enrichment] {
        var out: [String: Enrichment] = [:]
        for rows in lists {
            for r in rows where r.mbid != nil || r.caaReleaseMBID != nil {
                let k = matchKey(kind: kind, artist: r.artist, name: r.name)
                if out[k] == nil {
                    out[k] = Enrichment(name: r.name, mbid: r.mbid, caaReleaseMBID: r.caaReleaseMBID, artistMBIDs: r.artistMBIDs)
                }
            }
        }
        return out
    }

    /// 合并后的一行按显示的写法、再按并进来的写法依次查表,取第一个查到的。
    public static func enrichment(kind: String, artist: String, name: String, variants: [ChartRow],
                                  index: [String: Enrichment]) -> Enrichment? {
        guard !index.isEmpty else { return nil }
        for (a, n) in [(artist, name)] + variants.map({ ($0.artist, $0.name) }) {
            if let hit = index[matchKey(kind: kind, artist: a, name: n)] { return hit }
        }
        return nil
    }

    /// 歌手行在服务端那边的规范名(`serverIndex` 里同一位歌手的写法),查不到 nil。
    public static func canonicalArtistName(_ row: ListenBrainzStats.Row, index: [String: Enrichment]) -> String? {
        index.isEmpty ? nil : index[matchKey(kind: "artists", artist: "", name: row.name)]?.name
    }

    /// 本机行带上服务端的 MBID、封面。每行要算一次折叠键,只给进合并池的那几百行用。
    public static func withMBIDs(_ rows: [ListenBrainzStats.Row], kind: String,
                                 index: [String: Enrichment]) -> [ListenBrainzStats.Row] {
        guard !index.isEmpty else { return rows }
        return rows.map { r in
            guard let e = index[matchKey(kind: kind, artist: r.artist, name: r.name)] else { return r }
            return ListenBrainzStats.Row(name: r.name, artist: r.artist, count: r.count, mbid: e.mbid, caaReleaseMBID: e.caaReleaseMBID,
                                         artistMBIDs: e.artistMBIDs, credits: r.credits)
        }
    }

    // MARK: - 补号表落盘

    /// 落盘的服务端补号行:只留补 MBID、封面、规范名、录音 MBID 用得上的字段。重启后不等服务端那份回来,本机算的榜就带得上。
    public struct StoredRow: Codable, Equatable, Sendable {
        public let name: String
        public let artist: String
        public let mbid: String?
        public let caa: String?
        public let artistMBIDs: [String]?

        public init(_ r: ListenBrainzStats.Row) {
            name = r.name
            artist = r.artist
            mbid = r.mbid
            caa = r.caaReleaseMBID
            artistMBIDs = r.artistMBIDs.isEmpty ? nil : r.artistMBIDs
        }

        public var row: ListenBrainzStats.Row {
            ListenBrainzStats.Row(name: name, artist: artist, count: 0, mbid: mbid, caaReleaseMBID: caa, artistMBIDs: artistMBIDs ?? [])
        }
    }

    /// 一种统计手上各档的原始行(优先的在前)接上回落盘的那份,只收带 MBID 或封面的行,按署名 + 名称去重(先见到的为准),
    /// 最多 `limit` 行。按这份查 `serverIndex`、对录音 MBID,跟按原来几份依次查结果一样。
    public static func storedServerRows(_ lists: [[ListenBrainzStats.Row]], previous: [StoredRow], limit: Int) -> [StoredRow] {
        var seen: Set<String> = []
        var out: [StoredRow] = []
        func add(_ r: StoredRow) {
            guard out.count < limit, r.mbid != nil || r.caa != nil, seen.insert(r.artist + "\u{1F}" + r.name).inserted else { return }
            out.append(r)
        }
        for rows in lists { for r in rows { add(StoredRow(r)) } }
        for r in previous { add(r) }
        return out
    }
}
