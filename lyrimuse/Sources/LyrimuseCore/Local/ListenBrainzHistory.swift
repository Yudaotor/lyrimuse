import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 收听历史的汇总(「第 N 次听」、合并明细、热力图、走势图用):按天、按钟点、按写法计数,每种写法另存逐次收听的
/// 时刻和专辑(`FormCount.plays`)。纯值,发请求和落盘在 App(`ListenBrainzHistorySync`)。见 12 章决策 127、135。
///
/// 两段:
/// - **定账**(`settled`):`settledThrough` 及以前的收听,首次全量(导出包,或退回往回翻 `listens`)一次扫成,之后只往里并;
/// - **尾段**(`tail`):`settledThrough` 之后的收听,每次同步按 `listens?min_ts=settledThrough` 整段重数。晚到的收听(待重发队列
///   几小时后补交、带原来的时刻)只要还在尾段窗口里就能数进来;尾段里早于「现在 − `tailWindow`」的那部分并进定账,水位前移。
public enum ListenBrainzHistory {
    /// 尾段窗口:这么久以内的收听每次同步都重数,之后才定账。
    public static let tailWindow: TimeInterval = 3 * 86_400
    /// 一页最多多少条(服务端上限)。
    public static let pageSize = ListenBrainzReadAPI.maxCount
    /// 尾段最多往后翻几页(三天里不会超过这么多)。
    public static let tailMaxPages = 20

    /// 一次收听:时刻(秒)和记录里的专辑在 `FormCount.albums` 里的下标(nil = 没写专辑)。键名落盘,别改。
    public struct Play: Codable, Equatable, Sendable {
        public var t: Int64
        public var a: Int?

        public init(t: Int64, a: Int? = nil) {
            self.t = t
            self.a = a
        }
    }

    /// 一种写法(歌手 + 歌名原样)的次数、最早 / 最近一次收听和逐次收听。
    public struct FormCount: Codable, Equatable, Sendable {
        public var artist: String
        public var title: String
        public var count: Int
        public var first: Int64
        public var last: Int64
        /// 每一次收听,不排序,条数等于 `count`。nil = 只有次数(逐条之前的格式读进来的,或跟这种并过)。
        public var plays: [Play]?
        /// `plays` 用到的专辑名,去重。
        public var albums: [String]?

        public init(artist: String, title: String, count: Int, first: Int64, last: Int64, plays: [Play]? = nil, albums: [String]? = nil) {
            self.artist = artist
            self.title = title
            self.count = count
            self.first = first
            self.last = last
            self.plays = plays
            self.albums = albums
        }

        /// 逐次收听,新的在前;只有次数时 nil。
        public func playsNewestFirst() -> [(t: Int64, album: String?)]? {
            guard let plays else { return nil }
            return plays.sorted { $0.t > $1.t }.map { p in (p.t, p.a.flatMap { i in albums.flatMap { i < $0.count ? $0[i] : nil } }) }
        }

        mutating func record(ts: Int64, album: String?) {
            count += 1
            first = min(first, ts)
            last = max(last, ts)
            guard plays != nil else { return }
            let a = albumIndex(album)
            plays?.append(Play(t: ts, a: a))
        }

        private mutating func albumIndex(_ album: String?) -> Int? {
            guard let name = album?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            if let i = albums?.firstIndex(of: name) { return i }
            albums = (albums ?? []) + [name]
            return (albums?.count ?? 1) - 1
        }

        /// 并上同一写法的另一份;任一边只有次数时结果也只有次数。
        mutating func absorb(_ other: FormCount) {
            count += other.count
            first = min(first, other.first)
            last = max(last, other.last)
            guard let theirs = other.plays, plays != nil else {
                plays = nil
                albums = nil
                return
            }
            for p in theirs {
                let name = p.a.flatMap { i in other.albums.flatMap { i < $0.count ? $0[i] : nil } }
                let a = albumIndex(name)
                plays?.append(Play(t: p.t, a: a))
            }
        }

        /// 去掉时刻为 `ts` 的一次;有逐条时找不到这一次就不动,返回假。只有次数时次数减一。
        mutating func removeOne(ts: Int64) -> Bool {
            guard count > 0 else { return false }
            if var list = plays {
                guard let i = list.firstIndex(where: { $0.t == ts }) else { return false }
                list.remove(at: i)
                plays = list
                count -= 1
                if let lo = list.map(\.t).min(), let hi = list.map(\.t).max() {
                    first = lo
                    last = hi
                }
                return true
            }
            guard ts >= first, ts <= last else { return false }
            count -= 1
            return true
        }
    }

    /// 一段收听的汇总。键名落盘,别改。
    public struct Aggregate: Codable, Equatable, Sendable {
        /// "yyyy-MM-dd"(本地时区)→ 次数,同 Last.fm `dailyCounts` 的键。
        public var days: [String: Int] = [:]
        /// "yyyy-MM-dd" → 当天 0…23 点各几次。
        public var hours: [String: [Int]] = [:]
        /// `PlayCountFold.key` → 这个折叠键下的各种写法。
        public var forms: [String: [FormCount]] = [:]
        public var count = 0
        public var newest: Int64?
        public var oldest: Int64?

        public init() {}

        public var isEmpty: Bool { count == 0 }

        /// 记一条收听。歌名或歌手空着的不记(LB 不收这种,防坏数据)。
        public mutating func add(ts: Int64, artist: String, title: String, album: String? = nil, calendar: Calendar) {
            let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !a.isEmpty, !t.isEmpty else { return }
            let date = Date(timeIntervalSince1970: TimeInterval(ts))
            let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            let day = ListenBrainzHistory.dayKey(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
            days[day, default: 0] += 1
            var row = hours[day] ?? Array(repeating: 0, count: 24)
            if row.count != 24 { row = Array(repeating: 0, count: 24) }
            row[min(23, max(0, c.hour ?? 0))] += 1
            hours[day] = row
            let key = PlayCountFold.key(artist: a, title: t)
            var bucket = forms[key] ?? []
            if let i = bucket.firstIndex(where: { $0.artist == a && $0.title == t }) {
                bucket[i].record(ts: ts, album: album)
            } else {
                var form = FormCount(artist: a, title: t, count: 0, first: ts, last: ts, plays: [])
                form.record(ts: ts, album: album)
                bucket.append(form)
            }
            forms[key] = bucket
            count += 1
            newest = max(newest ?? ts, ts)
            oldest = min(oldest ?? ts, ts)
        }

        /// 两段相加。
        public func merged(with other: Aggregate) -> Aggregate {
            var out = self
            for (k, v) in other.days { out.days[k, default: 0] += v }
            for (k, row) in other.hours {
                var cur = out.hours[k] ?? Array(repeating: 0, count: 24)
                if cur.count != 24 { cur = Array(repeating: 0, count: 24) }
                for h in 0..<min(24, row.count) { cur[h] += row[h] }
                out.hours[k] = cur
            }
            for (k, list) in other.forms {
                var bucket = out.forms[k] ?? []
                for f in list {
                    if let i = bucket.firstIndex(where: { $0.artist == f.artist && $0.title == f.title }) {
                        bucket[i].absorb(f)
                    } else {
                        bucket.append(f)
                    }
                }
                out.forms[k] = bucket
            }
            out.count += other.count
            if let n = other.newest { out.newest = max(out.newest ?? n, n) }
            if let o = other.oldest { out.oldest = min(out.oldest ?? o, o) }
            return out
        }

        /// 每种写法都有逐次收听(空汇总也算)。
        public var hasPlays: Bool { forms.values.allSatisfy { $0.allSatisfy { $0.plays != nil } } }

        /// 一种写法(歌手、歌名按原样去掉首尾空白比)。
        public func form(artist: String, title: String) -> FormCount? {
            let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return forms[PlayCountFold.key(artist: a, title: t)]?.first { $0.artist == a && $0.title == t }
        }

        /// 去掉一条收听(删除收听后本机先减掉):这种写法、这一时刻的那一次,连同按天、按钟点的数。没找到返回假、什么都不动。
        /// `newest` / `oldest` 不回算。
        public mutating func remove(ts: Int64, artist: String, title: String, calendar: Calendar) -> Bool {
            let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = PlayCountFold.key(artist: a, title: t)
            guard var bucket = forms[key], let i = bucket.firstIndex(where: { $0.artist == a && $0.title == t }),
                  bucket[i].removeOne(ts: ts) else { return false }
            if bucket[i].count <= 0 { bucket.remove(at: i) }
            forms[key] = bucket.isEmpty ? nil : bucket
            let date = Date(timeIntervalSince1970: TimeInterval(ts))
            let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            let day = ListenBrainzHistory.dayKey(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
            if let n = days[day] { days[day] = n > 1 ? n - 1 : nil }
            if var row = hours[day], row.count == 24 {
                let h = min(23, max(0, c.hour ?? 0))
                row[h] = max(0, row[h] - 1)
                hours[day] = row.allSatisfy { $0 == 0 } ? nil : row
            }
            count = max(0, count - 1)
            return true
        }
    }

    /// "yyyy-MM-dd",跟 `LastfmStatsService.dayKey` 同一个写法。
    public static func dayKey(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return dayKey(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
    }

    /// 同一条收听的身份:时刻 + msid(没有时歌手 + 歌名)。翻页接缝处去重、删除后挡住还没删掉的那条用。
    public static func identity(_ l: ListenBrainzReadAPI.Listen) -> String? {
        guard let ts = l.listenedAt else { return nil }
        return identity(ts: ts, msid: l.recordingMSID, artist: l.artist, title: l.title)
    }

    public static func identity(ts: Int64, msid: String?, artist: String, title: String) -> String {
        "\(ts)|" + (msid ?? (artist + "\u{1F}" + title))
    }

    // MARK: - 写法族

    /// 一个写法族(`PlayCountFold.familyKey`)的次数和最早 / 最近一次。
    public struct FamilyStat: Equatable, Sendable {
        public var count: Int
        public var first: Int64
        public var last: Int64

        public init(count: Int, first: Int64, last: Int64) {
            self.count = count
            self.first = first
            self.last = last
        }
    }

    /// 族里的一种写法:`forms` 的折叠键和原样的歌手、歌名。
    public struct FamilyMember: Equatable, Sendable {
        public let artist: String
        public let title: String
        public let count: Int

        public init(artist: String, title: String, count: Int) {
            self.artist = artist
            self.title = title
            self.count = count
        }
    }

    /// 按写法族归并:每种写法按 `PlayCountFold.familyKey(artist:title:)` 归到族上(跟 Last.fm「第 N 次听」同一把尺子,别名表也是同一份),
    /// 次数相加、最早取小、最近取大。
    public static func familyIndex(_ aggregate: Aggregate, familyKey: (String, String) -> String = PlayCountFold.familyKey) -> [String: FamilyStat] {
        familyIndexWithMembers(aggregate, familyKey: familyKey).stats
    }

    /// 同 `familyIndex`,另交每个族由哪几种写法组成(合并明细列写法用,次数多的在前)。
    public static func familyIndexWithMembers(_ aggregate: Aggregate, familyKey: (String, String) -> String = PlayCountFold.familyKey)
        -> (stats: [String: FamilyStat], members: [String: [FamilyMember]]) {
        var out: [String: FamilyStat] = [:]
        var members: [String: [FamilyMember]] = [:]
        for list in aggregate.forms.values {
            for f in list {
                let key = familyKey(f.artist, f.title)
                if var cur = out[key] {
                    cur.count += f.count
                    cur.first = min(cur.first, f.first)
                    cur.last = max(cur.last, f.last)
                    out[key] = cur
                } else {
                    out[key] = FamilyStat(count: f.count, first: f.first, last: f.last)
                }
                members[key, default: []].append(FamilyMember(artist: f.artist, title: f.title, count: f.count))
            }
        }
        for (k, list) in members where list.count > 1 {
            members[k] = list.sorted { $0.count != $1.count ? $0.count > $1.count : ($0.artist, $0.title) < ($1.artist, $1.title) }
        }
        return (out, members)
    }

    // MARK: - 累计

    /// 统计卡的累计:`listen-count` 是缓存出来的、会落后(实测比 `listens` 能翻到的少两百多条),汇总建成后取两者大的。
    public static func reconciledTotal(listenCount: Int, historyCount: Int) -> Int {
        max(listenCount, historyCount)
    }

    // MARK: - 「第 N 次听」

    /// 一首歌已经落进 LB 的次数:汇总里这一族的数,加上最近记录里比汇总更新、同一族的行(汇总还没同步到它们)。
    /// `newerRowTimes` 是这一族在最近记录里的各行时刻。
    public static func knownCount(familyStat: FamilyStat?, newerRowTimes: [Int64], coveredThrough: Int64?) -> Int {
        let base = familyStat?.count ?? 0
        guard let coveredThrough else { return base + newerRowTimes.count }
        return base + newerRowTimes.filter { $0 > coveredThrough }.count
    }

    /// 正在放的这一首的「第 N 次」= 已落进 LB 的次数 +(这一次还没落进去 ? 1 : 0)。这一次落没落进去:这一族最近一条收听的时刻跟本次开播
    /// 时刻差在 120 秒内(同 Last.fm `PlayCountRecency.currentPlayIsScrobbled`,LB 的 `listened_at` 也是开播时刻)。
    /// 汇总还没建成(`ready` 为假)时 nil,不显示。
    public static func nowPlayingOrdinal(ready: Bool, known: Int, newestListenAt: Int64?, playStart: Date?) -> Int? {
        guard ready else { return nil }
        let counted = PlayCountRecency.currentPlayIsScrobbled(
            newestScrobbleAt: newestListenAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }, playStart: playStart)
        return known + (counted ? 0 : 1)
    }

    // MARK: - 尾段与定账

    /// 一轮同步拿到的尾段收听(`settledThrough` 之后的全部)交给它:早于 `cutoff` 的并进定账、水位推到 `cutoff`,其余是新的尾段。
    /// `cutoff` 不往回退(时钟拨回时水位不动)。`excluding` 里的(本机已删除、服务端整点才删掉的,按 `identity`)不记。
    public static func settle(settled: Aggregate, settledThrough: Int64, tailListens: [ListenBrainzReadAPI.Listen], cutoff: Int64,
                              excluding: Set<String> = [], calendar: Calendar) -> (settled: Aggregate, settledThrough: Int64, tail: Aggregate) {
        let through = max(settledThrough, cutoff)
        var add = Aggregate()
        var tail = Aggregate()
        var seen = Set<String>()
        for l in tailListens {
            guard let ts = l.listenedAt, ts > settledThrough, let id = identity(l), !excluding.contains(id),
                  seen.insert(id).inserted else { continue }
            if ts <= through {
                add.add(ts: ts, artist: l.artist, title: l.title, album: l.album, calendar: calendar)
            } else {
                tail.add(ts: ts, artist: l.artist, title: l.title, album: l.album, calendar: calendar)
            }
        }
        return (settled.merged(with: add), through, tail)
    }

    // MARK: - 删除一条收听

    /// 删掉的收听在服务端整点才真删,这之前尾段、最近记录还会读到它,本机按身份挡这么久。
    public static let deleteHold: TimeInterval = 2 * 3600

    public static func deleteListenURL(root: String) -> URL? { URL(string: ListenBrainzReadAPI.root(root) + "/1/delete-listen") }

    /// 删除一条收听的请求:带令牌 `POST`,正文见 `deleteListenBody`。
    public static func deleteListenRequest(root: String, token: String, listenedAt: Int64, msid: String) -> URLRequest? {
        guard !token.isEmpty, !msid.isEmpty, let url = deleteListenURL(root: root) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("Token " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = deleteListenBody(listenedAt: listenedAt, msid: msid)
        return req
    }

    /// `POST /1/delete-listen` 的正文:`{"listened_at": <秒>, "recording_msid": "…"}`。
    public static func deleteListenBody(listenedAt: Int64, msid: String) -> Data {
        let body: [String: Any] = ["listened_at": listenedAt, "recording_msid": msid]
        return SafeSerialization.jsonData(body, options: [.sortedKeys]) ?? Data()
    }

    /// 本机删掉的一条收听。键名落盘,别改。
    public struct DeletedListen: Codable, Equatable, Sendable {
        /// `identity(ts:msid:artist:title:)`。
        public let id: String
        public let ts: Int64
        public let artist: String
        public let title: String
        /// 删除时刻(秒)。
        public let at: Int64

        public init(id: String, ts: Int64, artist: String, title: String, at: Int64) {
            self.id = id
            self.ts = ts
            self.artist = artist
            self.title = title
            self.at = at
        }
    }

    /// 还在挡着的删除:去掉删了超过 `deleteHold` 的。
    public static func activeDeletes(_ deletes: [DeletedListen], now: Int64) -> [DeletedListen] {
        deletes.filter { now - $0.at < Int64(deleteHold) }
    }

    /// 服务端整点跑完删除之后多久之内还当它没跑完(删除任务、`listen-count` 跟上要一会儿)。
    public static let deletePurgeGrace: Int64 = 600

    /// `listen-count` 里还算着的本机删除条数:服务端每个整点真删一次,删于最近一个整点之前的已经不算了,再扣就扣了两次。
    /// 刚过整点 `deletePurgeGrace` 之内,上一个小时删的也还算(那一轮可能还没跑完)。挡最近记录、尾段用的是 `activeDeletes`(挡满
    /// `deleteHold`),跟这里不是一回事。
    public static func uncountedDeleteCount(_ deletes: [DeletedListen], now: Int64) -> Int {
        let hour = now - ((now % 3600) + 3600) % 3600
        let cutoff = now - hour < deletePurgeGrace ? hour - 3600 : hour
        return activeDeletes(deletes, now: now).filter { $0.at >= cutoff }.count
    }

    /// 尾段往后翻:第一页 `min_ts = settledThrough`(不含等号);只带 `min_ts` 时回的是它之后最早的一页、倒序排,满一页就从这一页最新
    /// 那一秒的前一秒接着取,同一条只收一次。最多 `tailMaxPages` 页。
    public struct TailCollector: Equatable, Sendable {
        public private(set) var listens: [ListenBrainzReadAPI.Listen] = []
        public private(set) var pages = 0
        public private(set) var truncated = false
        private var seen: Set<String> = []
        public let firstMinTs: Int64

        public init(settledThrough: Int64) { firstMinTs = settledThrough }

        /// 交一页,返回下一页的 `min_ts`;nil = 取完了。
        public mutating func add(_ page: [ListenBrainzReadAPI.Listen], requested: Int) -> Int64? {
            pages += 1
            var newest: Int64?
            var added = 0
            for l in page {
                guard let ts = l.listenedAt, let id = ListenBrainzHistory.identity(l) else { continue }
                newest = max(newest ?? ts, ts)
                guard ts > firstMinTs, seen.insert(id).inserted else { continue }
                listens.append(l)
                added += 1
            }
            guard page.count >= requested, added > 0, let newest else { return nil }
            guard pages < ListenBrainzHistory.tailMaxPages else {
                truncated = true
                return nil
            }
            return newest - 1
        }
    }

    // MARK: - 首次全量:往回翻 listens(导出失败时的退路)

    /// 从 `cutoff` 往回一页页翻到最早一条,边翻边记进 `partial`。可整份落盘,中断后接着翻(断点续扫)。
    /// 请求带 `max_ts = nextMaxTs`(不含等号)。同一秒的几条可能被页边切开:下一页从这一页最早那一秒加一接着取,把这一秒再要一遍,
    /// 已经记过的(`boundary`)跳过。一整页都是同一秒、全记过时往前挪一秒,不原地打转。
    public struct BackfillPager: Codable, Equatable, Sendable {
        public let cutoff: Int64
        public private(set) var nextMaxTs: Int64
        public private(set) var boundaryTs: Int64?
        public private(set) var boundary: [String] = []
        public private(set) var pages = 0
        public private(set) var done = false
        public var partial = Aggregate()

        public init(cutoff: Int64) {
            self.cutoff = cutoff
            self.nextMaxTs = cutoff + 1
        }

        public mutating func add(_ page: [ListenBrainzReadAPI.Listen], requested: Int, calendar: Calendar) {
            pages += 1
            var pageOldest: Int64?
            var added = 0
            let carried = Set(boundary)
            for l in page {
                guard let ts = l.listenedAt, ts <= cutoff, let id = ListenBrainzHistory.identity(l) else { continue }
                pageOldest = min(pageOldest ?? ts, ts)
                if ts == boundaryTs, carried.contains(id) { continue }
                partial.add(ts: ts, artist: l.artist, title: l.title, album: l.album, calendar: calendar)
                added += 1
            }
            guard page.count >= requested, let oldest = pageOldest else {
                done = true
                return
            }
            if added == 0 {
                // 这一页全是记过的同一秒:跳过这一秒。
                nextMaxTs = oldest
                boundaryTs = nil
                boundary = []
                return
            }
            var ids = Set(page.filter { $0.listenedAt == oldest }.compactMap(ListenBrainzHistory.identity))
            if oldest == boundaryTs { ids.formUnion(carried) }
            nextMaxTs = oldest + 1
            boundaryTs = oldest
            boundary = ids.sorted()
        }
    }

    // MARK: - 导出包

    /// 导出包里的收听文件:`listens/<年>/<月>.jsonl`(listenbrainz-server `background/export.py`)。
    public static func isListenFile(_ name: String) -> Bool {
        name.hasPrefix("listens/") && name.hasSuffix(".jsonl")
    }

    /// 解一行导出的收听:`{"listened_at": <秒,可能带小数>, "recording_msid": …, "track_metadata": {…}}`。缺歌手、歌名、时刻的不要。
    public static func parseExportLine(_ line: Data) -> ListenBrainzReadAPI.Listen? {
        guard let raw = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let meta = raw["track_metadata"] as? [String: Any] else { return nil }
        func text(_ v: Any?) -> String? {
            guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        guard let title = text(meta["track_name"]), let artist = text(meta["artist_name"]) else { return nil }
        let ts: Int64?
        if let n = raw["listened_at"] as? NSNumber {
            ts = Int64(exactly: n.doubleValue.rounded(.down))
        } else if let s = raw["listened_at"] as? String, let d = Double(s) {
            ts = Int64(exactly: d.rounded(.down))
        } else {
            ts = nil
        }
        guard let ts else { return nil }
        let mapping = meta["mbid_mapping"] as? [String: Any]
        let info = meta["additional_info"] as? [String: Any]
        return ListenBrainzReadAPI.Listen(listenedAt: ts, title: title, artist: artist, album: text(meta["release_name"]),
                                          recordingMSID: text(raw["recording_msid"]),
                                          recordingMBID: text(mapping?["recording_mbid"]),
                                          caaReleaseMBID: text(mapping?["caa_release_mbid"]),
                                          submittedRecordingMBID: text(info?["recording_mbid"]), isrc: text(info?["isrc"]))
    }

    /// 把导出包里的全部收听记进汇总:`cutoff` 及以前的进定账,之后的不要(尾段由同步另取)。读不了包、或包里一个收听文件都没有时抛错。
    /// 返回定账和包里最新一条的时刻。
    public static func aggregateExport(_ zip: Data, cutoff: Int64, calendar: Calendar) throws -> (settled: Aggregate, files: Int, newest: Int64?) {
        let reader = try ZipArchiveReader(data: zip)
        let files = reader.entries.filter { isListenFile($0.name) }
        guard reader.entries.contains(where: { $0.name == "user.json" }) || !files.isEmpty else {
            throw ZipArchiveReader.ZipError.corrupt("no listens")
        }
        var agg = Aggregate()
        var seen = Set<String>()
        var newest: Int64?
        for entry in files {
            let body = try reader.extract(entry)
            body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                var start = 0
                let n = raw.count
                while start < n {
                    var end = start
                    while end < n, raw[end] != 0x0A { end += 1 }
                    if end > start {
                        let line = Data(bytes: base + start, count: end - start)
                        if let l = parseExportLine(line), let ts = l.listenedAt, let id = identity(l) {
                            newest = max(newest ?? ts, ts)
                            if ts <= cutoff, seen.insert(id).inserted {
                                agg.add(ts: ts, artist: l.artist, title: l.title, album: l.album, calendar: calendar)
                            }
                        }
                    }
                    start = end + 1
                }
            }
        }
        return (agg, files.count, newest)
    }

    // MARK: - 页头胶囊

    /// 收听历史同步走到哪一步(App `ListenBrainzHistorySync.Phase` 去掉进度说明,下载并进导出)。
    public enum SyncStage: Equatable, Sendable {
        case idle
        case exporting
        /// 往回翻 listens:第几页 / 大约共几页(nil = 还不知道)。
        case paging(page: Int, total: Int?)
        case done
        case failed
    }

    /// 设置 ListenBrainz 页页头的收听历史胶囊报什么。
    public enum HeaderStatus: Equatable, Sendable {
        case exporting
        /// `fellBack`:导出失败后改成的逐页读取。
        case paging(page: Int, total: Int?, fellBack: Bool)
        /// 还没建成、这一轮还没开始导出或翻页。
        case starting
        /// 后台自动重建,手上那份照常用。
        case rebuilding
        case rateLimited
        /// 带「重试」。
        case failed
    }

    /// 页头胶囊:同步好了(建成、没在重建、没失败、没被限速)给 nil,页头不出现;首次同步、旧格式升级、重建、被限速、失败各报一种。
    /// 被限速排最前(停着等的时候不管走到哪一步都报它),重建只在手上已有一份时报(没有就是首次同步那几种)。见 12 章决策 176。
    public static func headerStatus(stage: SyncStage, ready: Bool, rebuilding: Bool, rateLimited: Bool,
                                    exportFellBack: Bool) -> HeaderStatus? {
        if rateLimited { return .rateLimited }
        if rebuilding, ready { return .rebuilding }
        switch stage {
        case .exporting: return .exporting
        case let .paging(page, total): return .paging(page: page, total: total, fellBack: exportFellBack)
        case .failed: return .failed
        case .idle, .done: return ready ? nil : .starting
        }
    }

    // MARK: - 导出任务

    /// 导出任务的状态(`/1/export/` 各接口回的 `status`)。
    public enum ExportStatus: String, Sendable {
        case waiting
        case inProgress = "in_progress"
        case completed
        case failed
    }

    public struct ExportTask: Equatable, Sendable {
        public let id: Int
        public let status: ExportStatus?
        public let progress: String?

        public init(id: Int, status: ExportStatus?, progress: String?) {
            self.id = id
            self.status = status
            self.progress = progress
        }
    }

    public static func exportCreateURL(root: String) -> URL? { URL(string: ListenBrainzReadAPI.root(root) + "/1/export/") }
    public static func exportListURL(root: String) -> URL? { URL(string: ListenBrainzReadAPI.root(root) + "/1/export/list") }
    public static func exportTaskURL(root: String, id: Int) -> URL? { URL(string: ListenBrainzReadAPI.root(root) + "/1/export/\(id)") }
    public static func exportDownloadURL(root: String, id: Int) -> URL? {
        URL(string: ListenBrainzReadAPI.root(root) + "/1/export/\(id)/download")
    }
    public static func exportDeleteURL(root: String, id: Int) -> URL? {
        URL(string: ListenBrainzReadAPI.root(root) + "/1/export/\(id)/delete")
    }

    private static func task(_ o: [String: Any]) -> ExportTask? {
        guard let id = (o["export_id"] as? NSNumber)?.intValue else { return nil }
        return ExportTask(id: id, status: (o["status"] as? String).flatMap(ExportStatus.init(rawValue:)),
                          progress: o["progress"] as? String)
    }

    /// 建任务、查任务的回包(一个对象)。
    public static func parseExportTask(_ data: Data) -> ExportTask? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return task(o)
    }

    /// `/1/export/list` 的回包(按建的时刻倒序)里还在排队或在做的那一个:同一账号已经有一个时再建会回 400。
    public static func pendingExport(inList data: Data) -> ExportTask? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.compactMap(task).first { $0.status == .waiting || $0.status == .inProgress }
    }

    // MARK: - 从头建与导出

    /// 为什么要从头建收听历史(首次全量那条路)。
    public enum FirstSyncReason: String, Sendable {
        /// 盘上没有汇总:从没建过,或缓存目录被系统清掉、被「清理缓存」删掉。
        case noFile = "no-file"
        /// 盘上那份是别的账号的。
        case accountChanged = "account-changed"
        /// 用户点了「重新读取全部收听历史」。
        case manual
        /// 服务端多出一大截,后台自动重建。
        case rebuild
        /// 只有次数的旧格式升级。
        case upgrade
    }

    /// 首次全量建不建导出;不建时写明为什么(进事件日志)。
    public enum ExportDecision: String, Sendable {
        case allowed
        /// 这个账号在本机建成过:只逐页读。
        case builtBefore = "built-before"
        case upgrade
        /// 本机验证的写闸挡着。
        case writeHold = "write-hold"
    }

    /// ListenBrainz 每做完一次导出给用户发一封邮件,所以导出只留给两种情况:这个账号在本机从没建成过,或用户手动重新读取。
    /// 建成过的账号缓存被删、自动重建都只逐页读(只发 GET);旧格式升级一直只逐页读。见 12 章决策 203。
    public static func exportDecision(reason: FirstSyncReason, builtBefore: Bool, writesAllowed: Bool) -> ExportDecision {
        switch reason {
        case .upgrade: return .upgrade
        case .manual: return writesAllowed ? .allowed : .writeHold
        case .noFile, .accountChanged, .rebuild:
            if builtBefore { return .builtBefore }
            return writesAllowed ? .allowed : .writeHold
        }
    }

    /// 这一轮走不走导出:放行时走;不放行(建成过、写闸)但断点里记着一个已经建好的导出时也接着等它——续等只发 GET,
    /// 那封邮件在建导出时就注定了,改逐页读省不掉它。旧格式升级一直只逐页读。见 12 章决策 204。
    public static func usesExport(_ decision: ExportDecision, resumingExport: Bool) -> Bool {
        decision == .allowed || resumingExport && decision != .upgrade
    }

    /// 「这个账号在本机建成过」标记存的值:服务端根地址 + 小写用户名。
    public static func builtKey(root: String, user: String) -> String {
        ListenBrainzReadAPI.root(root) + "|" + user.lowercased()
    }

    /// 账号切换时清不清「建成过」的标记。`previous` / `next` 是统计服务的账号键(小写用户名,本机假服务器带 `debug:` 前缀)。
    /// 真账号断开、换成另一个真账号时清;启动时头一次读到账号、换上或换下本机假服务器不清。
    public static func clearsBuiltMarker(previous: String?, next: String?) -> Bool {
        guard let previous, !previous.hasPrefix(debugAccountPrefix) else { return false }
        if let next, next.hasPrefix(debugAccountPrefix) { return false }
        return next != previous
    }

    /// 本机假服务器的账号键前缀(`ListenBrainzStatsService.syncAccount`)。
    public static let debugAccountPrefix = "debug:"
}
