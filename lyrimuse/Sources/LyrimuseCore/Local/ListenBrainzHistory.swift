import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 收听历史的汇总(「第 N 次听」、热力图、走势图用):只存按天、按钟点、按写法计数,不存逐条收听(跟 Last.fm 那边
/// `titleForms` + `dailyCounts` 同形)。纯值,发请求和落盘在 App
/// (`ListenBrainzHistorySync`)。见 12 章决策 127。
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

    /// 一种写法(歌手 + 歌名原样)的次数和最早 / 最近一次收听。
    public struct FormCount: Codable, Equatable, Sendable {
        public var artist: String
        public var title: String
        public var count: Int
        public var first: Int64
        public var last: Int64

        public init(artist: String, title: String, count: Int, first: Int64, last: Int64) {
            self.artist = artist
            self.title = title
            self.count = count
            self.first = first
            self.last = last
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
        public mutating func add(ts: Int64, artist: String, title: String, calendar: Calendar) {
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
                bucket[i].count += 1
                bucket[i].first = min(bucket[i].first, ts)
                bucket[i].last = max(bucket[i].last, ts)
            } else {
                bucket.append(FormCount(artist: a, title: t, count: 1, first: ts, last: ts))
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
                        bucket[i].count += f.count
                        bucket[i].first = min(bucket[i].first, f.first)
                        bucket[i].last = max(bucket[i].last, f.last)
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
    }

    /// "yyyy-MM-dd",跟 `LastfmStatsService.dayKey` 同一个写法。
    public static func dayKey(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return dayKey(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
    }

    /// 同一条收听的身份:时刻 + msid(没有时歌手 + 歌名)。翻页接缝处去重用。
    public static func identity(_ l: ListenBrainzReadAPI.Listen) -> String? {
        guard let ts = l.listenedAt else { return nil }
        return "\(ts)|" + (l.recordingMSID ?? (l.artist + "\u{1F}" + l.title))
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

    /// 按写法族归并:每种写法按 `PlayCountFold.familyKey(artist:title:)` 归到族上(跟 Last.fm「第 N 次听」同一把尺子,别名表也是同一份),
    /// 次数相加、最早取小、最近取大。
    public static func familyIndex(_ aggregate: Aggregate, familyKey: (String, String) -> String = PlayCountFold.familyKey) -> [String: FamilyStat] {
        var out: [String: FamilyStat] = [:]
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
            }
        }
        return out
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
    /// `cutoff` 不往回退(时钟拨回时水位不动)。
    public static func settle(settled: Aggregate, settledThrough: Int64, tailListens: [ListenBrainzReadAPI.Listen], cutoff: Int64,
                              calendar: Calendar) -> (settled: Aggregate, settledThrough: Int64, tail: Aggregate) {
        let through = max(settledThrough, cutoff)
        var add = Aggregate()
        var tail = Aggregate()
        var seen = Set<String>()
        for l in tailListens {
            guard let ts = l.listenedAt, ts > settledThrough, let id = identity(l), seen.insert(id).inserted else { continue }
            if ts <= through {
                add.add(ts: ts, artist: l.artist, title: l.title, calendar: calendar)
            } else {
                tail.add(ts: ts, artist: l.artist, title: l.title, calendar: calendar)
            }
        }
        return (settled.merged(with: add), through, tail)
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
                partial.add(ts: ts, artist: l.artist, title: l.title, calendar: calendar)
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
            ts = Int64(n.doubleValue.rounded(.down))
        } else if let s = raw["listened_at"] as? String, let d = Double(s) {
            ts = Int64(d.rounded(.down))
        } else {
            ts = nil
        }
        guard let ts else { return nil }
        let mapping = meta["mbid_mapping"] as? [String: Any]
        return ListenBrainzReadAPI.Listen(listenedAt: ts, title: title, artist: artist, album: text(meta["release_name"]),
                                          recordingMSID: text(raw["recording_msid"]),
                                          recordingMBID: text(mapping?["recording_mbid"]),
                                          caaReleaseMBID: text(mapping?["caa_release_mbid"]))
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
                                agg.add(ts: ts, artist: l.artist, title: l.title, calendar: calendar)
                            }
                        }
                    }
                    start = end + 1
                }
            }
        }
        return (agg, files.count, newest)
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
}
