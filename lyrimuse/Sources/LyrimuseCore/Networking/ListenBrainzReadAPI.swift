import Foundation
import LyrimuseCoreBase

/// 本机验证用的盖法(`debug/listenbrainz-stats?state=…`):收听统计当作没有收听 / 刷新失败但留着 3 小时前的数据 /
/// 一次都没取到 / 被限速 / 榜单和歌手地区还在算(ListenBrainz 回 204)。只改 App 内存,不发请求。
public enum ListenBrainzStatsPreview: String, CaseIterable, Sendable {
    case empty, stale, failed, computing
    case rateLimited = "ratelimited"
}

/// 本机验证用的盖法(`debug/listenbrainz-history?state=…`):收听历史当作正在导出 / 正在逐页读取(`progress` 0…1)/ 导出失败、
/// 改为逐页读取 / 被限速 / 同步失败 / 已同步 / 后台重建中(手上那份照常用)。只改 App 内存,不发请求。
public struct ListenBrainzHistoryPreview: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable {
        case exporting, paging, done, failed, rebuilding
        case exportFailed = "exportfailed"
        case rateLimited = "ratelimited"
    }

    public let state: State
    /// 只对 `paging` 有意义,0…1。
    public let progress: Double

    public init(state: State, progress: Double = 0.4) {
        self.state = state
        self.progress = min(1, max(0, progress))
    }
}

/// 本机验证用的盖法(`debug/listenbrainz-love?state=…`):当前这一首在 ListenBrainz 上当作已喜欢 / 没喜欢 / 上一次写入失败。
/// 只改 App 内存;盖着时点喜欢只翻这份状态,不发请求。
public enum ListenBrainzLovePreview: String, CaseIterable, Sendable {
    case loved, unloved, failed
}

/// ListenBrainz 只读接口的纯逻辑:地址、回包解析、统计卡的计数窗口、最近收听的翻页游标、限速闸。发请求在 App
/// (`ListenBrainzStatsService`)。这几个接口都是公开的,请求不带令牌。见 12 章决策 126。
///
/// 接口的实际行为(公开账号实测):
/// - `listens` 只带 `min_ts` 时回的是 `min_ts` 之后**最早**的 `count` 条、按时间倒序排;只带 `max_ts` 或都不带时回最新的
///   `count` 条。两个边界都不含等号。一次最多 1000 条。
/// - `listen-count`、`listens`、`playing-now` 是实时的;`playing-now` 没东西在放时 `listens` 是空数组。
/// - 回包头 `X-RateLimit-Limit` / `-Remaining` / `-Reset-In`(秒),超了回 429。
public enum ListenBrainzReadAPI {
    public static let defaultRoot = "https://api.listenbrainz.org"
    /// 一次最多回这么多条(服务端 `MAX_ITEMS_PER_GET`)。
    public static let maxCount = 1000
    /// 统计卡近 7 天那一窗最多翻几页;再多就写成「N+」。
    public static let windowMaxPages = 5

    /// 配置里的 `api_root`(引擎同一个字段)规整成根地址:去空白、去结尾的 `/`;空的、不是 http(s) 的用官方地址。
    public static func root(_ configured: String) -> String {
        var s = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return defaultRoot }
        return s
    }

    private static func userURL(root: String, user: String, path: String, query: [URLQueryItem] = []) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#")))
        else { return nil }
        guard var components = URLComponents(string: Self.root(root) + "/1/user/" + encoded + "/" + path) else { return nil }
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    /// `GET /1/user/<名字>/listens`。`min_ts`、`max_ts` 只能给一个(接口文档原文 "not both in one call",两个都给时服务端只认
    /// `min_ts`),都给时不发。
    public static func listensURL(root: String, user: String, count: Int, minTs: Int64? = nil, maxTs: Int64? = nil) -> URL? {
        if minTs != nil && maxTs != nil { return nil }
        var query = [URLQueryItem(name: "count", value: String(min(max(count, 1), maxCount)))]
        if let minTs { query.append(URLQueryItem(name: "min_ts", value: String(minTs))) }
        if let maxTs { query.append(URLQueryItem(name: "max_ts", value: String(maxTs))) }
        return userURL(root: root, user: user, path: "listens", query: query)
    }

    /// `GET /1/user/<名字>/listen-count`。
    public static func listenCountURL(root: String, user: String) -> URL? {
        userURL(root: root, user: user, path: "listen-count")
    }

    /// `GET /1/user/<名字>/playing-now`。
    public static func playingNowURL(root: String, user: String) -> URL? {
        userURL(root: root, user: user, path: "playing-now")
    }

    // MARK: - 解析

    /// 一条收听。`listenedAt` 为 nil 的是正在播放那一条。
    public struct Listen: Equatable, Sendable {
        public let listenedAt: Int64?
        public let title: String
        public let artist: String
        public let album: String?
        public let recordingMSID: String?
        public let recordingMBID: String?
        /// Cover Art Archive 上有封面的那张发行的 MBID(`mbid_mapping.caa_release_mbid`),没映射上时 nil。
        public let caaReleaseMBID: String?
        /// 提交时带的 `additional_info.recording_mbid`,服务端没映射上时它还在;只拿来定点开去哪。
        public let submittedRecordingMBID: String?
        /// 提交时带的 `additional_info.isrc`。
        public let isrc: String?

        public init(listenedAt: Int64?, title: String, artist: String, album: String? = nil, recordingMSID: String? = nil,
                    recordingMBID: String? = nil, caaReleaseMBID: String? = nil, submittedRecordingMBID: String? = nil,
                    isrc: String? = nil) {
            self.listenedAt = listenedAt
            self.title = title
            self.artist = artist
            self.album = album
            self.recordingMSID = recordingMSID
            self.recordingMBID = recordingMBID
            self.caaReleaseMBID = caaReleaseMBID
            self.submittedRecordingMBID = submittedRecordingMBID
            self.isrc = isrc
        }
    }

    /// `listens` 一页:收听(服务端给的顺序,倒序)和账号最新 / 最早一条的时刻。
    public struct ListensPage: Equatable, Sendable {
        public let listens: [Listen]
        public let latestListenTs: Int64?
        public let oldestListenTs: Int64?
    }

    private static func payload(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["payload"] as? [String: Any]
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private static func text(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// 解一条 listen;没有歌名或歌手的不要。`playingNow` 时不要求 `listened_at`。
    static func listen(_ raw: [String: Any], playingNow: Bool) -> Listen? {
        guard let meta = raw["track_metadata"] as? [String: Any],
              let title = text(meta["track_name"]), let artist = text(meta["artist_name"]) else { return nil }
        let listenedAt = int64(raw["listened_at"])
        if !playingNow, listenedAt == nil { return nil }
        let mapping = meta["mbid_mapping"] as? [String: Any]
        let info = meta["additional_info"] as? [String: Any]
        return Listen(listenedAt: playingNow ? nil : listenedAt, title: title, artist: artist,
                      album: text(meta["release_name"]),
                      recordingMSID: text(raw["recording_msid"]) ?? text(info?["recording_msid"]),
                      recordingMBID: text(mapping?["recording_mbid"]),
                      caaReleaseMBID: text(mapping?["caa_release_mbid"]),
                      submittedRecordingMBID: text(info?["recording_mbid"]), isrc: text(info?["isrc"]))
    }

    /// `listens` 的回包;不是这个形状时 nil。
    public static func parseListens(_ data: Data) -> ListensPage? {
        guard let p = payload(data), let rows = p["listens"] as? [[String: Any]] else { return nil }
        return ListensPage(listens: rows.compactMap { listen($0, playingNow: false) },
                           latestListenTs: int64(p["latest_listen_ts"]), oldestListenTs: int64(p["oldest_listen_ts"]))
    }

    /// `listen-count` 的回包(`{"payload":{"count":N}}`)。
    public static func parseListenCount(_ data: Data) -> Int? {
        guard let p = payload(data), let n = int64(p["count"]), n >= 0 else { return nil }
        return Int(n)
    }

    /// `playing-now` 的回包。外层 nil = 回包认不出;内层 nil = 此刻没东西在放。
    public static func parsePlayingNow(_ data: Data) -> Listen?? {
        guard let p = payload(data), let rows = p["listens"] as? [[String: Any]] else { return nil }
        return .some(rows.lazy.compactMap { listen($0, playingNow: true) }.first)
    }

    /// Cover Art Archive 上那张发行的正面封面(250px)。MBID 不是 UUID 形状时 nil,不拼进地址。
    public static func coverURL(caaReleaseMBID: String?) -> URL? {
        guard let mbid = caaReleaseMBID?.lowercased(), UUID(uuidString: mbid) != nil else { return nil }
        return URL(string: "https://coverartarchive.org/release/\(mbid)/front-250")
    }

    /// 一页收听 → 最近收听的行(没有时刻的丢掉)。同一时刻同一首歌重复出现时编号(同 Last.fm 那份的 `dup`),封面取 Cover Art Archive。
    public static func recentTracks(_ listens: [Listen]) -> [ListeningRecentTrack] {
        var seen: [String: Int] = [:]
        return listens.compactMap { l in
            guard let ts = l.listenedAt else { return nil }
            let key = "\(ts)|\(l.artist)|\(l.title)"
            let dup = seen[key, default: 0]
            seen[key] = dup + 1
            return track(l, dup: dup)
        }
    }

    public static func track(_ l: Listen, dup: Int) -> ListeningRecentTrack {
        ListeningRecentTrack(dup: dup, title: l.title, artist: l.artist, album: l.album,
                             imageURL: coverURL(caaReleaseMBID: l.caaReleaseMBID),
                             date: l.listenedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                             recordingMSID: l.recordingMSID, recordingMBID: l.recordingMBID,
                             submittedRecordingMBID: l.submittedRecordingMBID, isrc: l.isrc)
    }

    // MARK: - 统计卡:今天、近 7 天

    /// 今天零点、近 7 天的起点(今天和前 6 个自然日,本地时区),跟 `IdleListeningStats.lastSevenDays` 同口径。
    public static func windowStarts(now: Date, calendar: Calendar) -> (today: Date, week: Date) {
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today.addingTimeInterval(-6 * 86_400)
        return (today, week)
    }

    /// 删掉 `ts` 那一条之后的今天、近 7 天:落在哪个窗口就减哪个。
    public static func windowCountsAfterRemoving(ts: Int64, today: Int, week: Int, now: Date, calendar: Calendar) -> (today: Int, week: Int) {
        let starts = windowStarts(now: now, calendar: calendar)
        let inToday = ts >= Int64(starts.today.timeIntervalSince1970)
        let inWeek = ts >= Int64(starts.week.timeIntervalSince1970)
        return (max(0, today - (inToday ? 1 : 0)), max(0, week - (inWeek ? 1 : 0)))
    }

    /// 今天、近 7 天各几条;`atLeast` = 翻满 `windowMaxPages` 页还没数完,实际更多。
    public struct WindowCount: Equatable, Sendable {
        public let today: Int
        public let week: Int
        public let atLeast: Bool

        public init(today: Int, week: Int, atLeast: Bool) {
            self.today = today
            self.week = week
            self.atLeast = atLeast
        }
    }

    /// 近 7 天那一窗逐页累加。第一页请求 `min_ts = firstMinTs`;之后每页把回包交给 `add`,它返回下一页的 `min_ts`,nil = 数完了。
    /// 同一条(时刻 + msid / 歌名)只算一次:下一页从这一页最新那一秒的前一秒接着取,同一秒的几条会再回来一次。
    public struct WindowTally: Equatable, Sendable {
        public let todayStart: Int64
        public let weekStart: Int64
        public private(set) var today = 0
        public private(set) var week = 0
        public private(set) var pages = 0
        public private(set) var truncated = false
        /// 本机删过、服务端还没处理的收听:照常翻页,不计数。键和 `ListenBrainzHistory.identity` 同一写法,两处必须同步改。
        public var skip: Set<String> = []
        private var seen: Set<String> = []

        public init(todayStart: Date, weekStart: Date) {
            self.todayStart = Int64(todayStart.timeIntervalSince1970)
            self.weekStart = Int64(weekStart.timeIntervalSince1970)
        }

        /// 第一页的 `min_ts`(服务端不含等号,往前让一秒)。
        public var firstMinTs: Int64 { weekStart - 1 }

        public mutating func add(_ listens: [Listen], requested count: Int) -> Int64? {
            pages += 1
            var newest: Int64?
            var added = 0
            for l in listens {
                guard let ts = l.listenedAt else { continue }
                newest = max(newest ?? ts, ts)
                let id = "\(ts)|" + (l.recordingMSID ?? (l.artist + "\u{1F}" + l.title))
                guard ts >= weekStart, seen.insert(id).inserted else { continue }
                added += 1
                if skip.contains(id) { continue }
                week += 1
                if ts >= todayStart { today += 1 }
            }
            guard listens.count >= count, added > 0, let newest else { return nil }
            guard pages < ListenBrainzReadAPI.windowMaxPages else {
                truncated = true
                return nil
            }
            return newest - 1
        }

        public var result: WindowCount { WindowCount(today: today, week: week, atLeast: truncated) }
    }

    // MARK: - 最近收听翻页

    /// LB 没有页码,只能带 `max_ts` 往前翻:记下每一页要带的 `max_ts`(上一页最早那条的时刻)。第 1 页取最新的。
    public struct RecentCursor: Equatable, Sendable {
        public enum Query: Equatable, Sendable {
            case newest
            case before(Int64)
            /// 前一页还没取过,翻不到这一页。
            case unknown
        }

        public let pageSize: Int
        private var maxTs: [Int: Int64] = [:]

        public init(pageSize: Int) { self.pageSize = max(1, pageSize) }

        public func query(for page: Int) -> Query {
            if page <= 1 { return .newest }
            return maxTs[page].map { .before($0) } ?? .unknown
        }

        /// 第 `page` 页取回来了:满一页时记下下一页的 `max_ts`;不满一页说明到底了,后面的页作废。
        public mutating func record(page: Int, listens: [Listen]) {
            let oldest = listens.compactMap(\.listenedAt).min()
            for p in maxTs.keys where p > page + 1 { maxTs[p] = nil }
            if listens.count >= pageSize, let oldest {
                maxTs[page + 1] = oldest
            } else {
                maxTs[page + 1] = nil
            }
        }

        /// 跳到前一页没取过的第 `page` 页(输页码):从已知 `max_ts` 的最远一页(不超过 `page`,第 1 页从最新算)起,
        /// 按本机收听时刻往前数整页,取第 `page - 1` 页最早那条的时刻。`timesNewestFirst` 是本机全部收听时刻、新的在前;
        /// 本机不够数时 `.unknown`。见 12 章决策 137。
        public func estimatedQuery(for page: Int, timesNewestFirst times: [Int64]) -> Query {
            let direct = query(for: page)
            guard direct == .unknown else { return direct }
            let anchor = maxTs.keys.filter { $0 <= page }.max() ?? 1
            let start: Int
            if anchor <= 1 {
                start = 0
            } else {
                guard let ts = maxTs[anchor] else { return .unknown }
                start = times.firstIndex { $0 < ts } ?? times.count
            }
            let index = start + (page - anchor) * pageSize - 1
            guard index >= 0, index < times.count else { return .unknown }
            return .before(times[index])
        }

        /// 估出来的第 `page` 页 `max_ts` 取成功了,记下来(往回翻一页、刷新这一页都接着用)。
        public mutating func assume(page: Int, maxTs ts: Int64) {
            guard page > 1 else { return }
            maxTs[page] = ts
        }

        public mutating func reset() { maxTs = [:] }

        /// 总页数:总数按每页条数向上取整,至少 1。总数还没取到时按已知能翻到的最远一页算。
        public func totalPages(total: Int?) -> Int {
            if let total { return max(1, (total + pageSize - 1) / pageSize) }
            return max(1, maxTs.keys.max() ?? 1)
        }
    }

    /// 最近收听各页(这一轮会话里取到过的),翻回去直接显示,过了 `ttl` 背后按游标重取。第 1 页刷新后更深的页照留。
    /// 只在内存里。见 12 章决策 185。
    public struct RecentPages: Equatable, Sendable {
        public static let ttl: TimeInterval = 5 * 60

        public private(set) var rows: [Int: [ListeningRecentTrack]] = [:]
        public private(set) var fetchedAt: [Int: Date] = [:]

        public init() {}

        /// 存一页。第 1 页换了内容(来了新收听)时,更深的页整体错开了:行照留,新鲜戳作废,翻过去时背后重取。
        public mutating func store(page: Int, rows r: [ListeningRecentTrack], at: Date) {
            if page == 1, let old = rows[1], old != r {
                for p in fetchedAt.keys where p != 1 { fetchedAt[p] = .distantPast }
            }
            rows[page] = r
            fetchedAt[page] = at
        }

        /// 去掉一行(删除生效),不改新鲜戳。
        public mutating func remove(id: String) {
            for (p, r) in rows { rows[p] = r.filter { $0.id != id } }
        }

        public func isFresh(page: Int, now: Date) -> Bool {
            guard let at = fetchedAt[page] else { return false }
            return now.timeIntervalSince(at) < Self.ttl && at <= now
        }

        public mutating func reset() {
            rows = [:]
            fetchedAt = [:]
        }
    }

    // MARK: - 基线请求数

    /// 收听历史建好时(没在首次全量、没在重建)基线只发 `listen-count`、尾段、`playing-now` 三个请求:
    /// 「今天」「近 7 天」取本机日桶,第 1 页取尾段最新的一页。见 12 章决策 185。
    public static func leanBaseline(historyReady: Bool, fullSyncing: Bool, rebuilding: Bool) -> Bool {
        historyReady && !fullSyncing && !rebuilding
    }

    /// 按收听时刻新到旧排,同一秒保持原序。
    public static func newestFirst(_ listens: [Listen]) -> [Listen] {
        listens.enumerated().sorted { a, b in
            let ta = a.element.listenedAt ?? .min
            let tb = b.element.listenedAt ?? .min
            return ta != tb ? ta > tb : a.offset < b.offset
        }.map(\.element)
    }

    /// 第 1 页从尾段(新到旧)出:取最新 `pageSize` 条。尾段不满一页、而汇总里还有更早的收听(`historyCount` 比尾段多)时 nil,
    /// 照常请求第 1 页。
    public static func firstPage(fromTail newestFirst: [Listen], historyCount: Int, pageSize: Int) -> [Listen]? {
        if newestFirst.count >= pageSize { return Array(newestFirst.prefix(pageSize)) }
        guard historyCount <= newestFirst.count else { return nil }
        return newestFirst
    }

    /// 本机交上一条收听后提前刷什么:有展示面在看,刷整轮基线和尾段;没人看时只刷尾段(收听历史没建好就都不刷,
    /// 展示面露出来时按 TTL 刷)。见 12 章决策 185。
    public static func submitNudge(surfaceOnScreen: Bool, historyReady: Bool) -> (baseline: Bool, tail: Bool) {
        (surfaceOnScreen, historyReady)
    }

    // MARK: - 限速

    /// 回包头里的限速信息。头名不分大小写。
    public struct RateHeaders: Equatable, Sendable {
        public let limit: Int?
        public let remaining: Int?
        public let resetIn: TimeInterval?

        public init(limit: Int? = nil, remaining: Int? = nil, resetIn: TimeInterval? = nil) {
            self.limit = limit
            self.remaining = remaining
            self.resetIn = resetIn
        }

        public static func parse(_ headers: [AnyHashable: Any]) -> RateHeaders {
            var lower: [String: String] = [:]
            for (k, v) in headers {
                guard let key = (k as? String)?.lowercased() else { continue }
                lower[key] = (v as? String) ?? (v as? NSNumber)?.stringValue
            }
            func int(_ name: String) -> Int? { lower[name].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
            return RateHeaders(limit: int("x-ratelimit-limit"), remaining: int("x-ratelimit-remaining"),
                               resetIn: int("x-ratelimit-reset-in").map(TimeInterval.init))
        }
    }

    /// 请求闸:两次请求至少隔 `minInterval`;回包说这一窗用完了(`remaining` 为 0)就停到 `resetIn` 之后;429 按
    /// `resetIn` 和退避(10 秒起翻倍,封顶 5 分钟)取大的那个停,成功一次退避清零。
    /// 连不上(超时、断网、DNS / TLS 失败)另记一份:连续 3 次整条队列停 15 秒,停完试探还不通再升到 30 / 60 / 120 / 300 秒,
    /// 门槛和档位同 Last.fm 那条队列(`LastfmRequestGate`);拿到任何回包清零。见 12 章决策 131。
    public struct RateGate: Equatable, Sendable {
        public static let minInterval: TimeInterval = 1
        public static let backoffBase: TimeInterval = 10
        public static let backoffCap: TimeInterval = 300

        public private(set) var nextAllowed: Date = .distantPast
        public private(set) var cooldownUntil: Date?
        public private(set) var strikes = 0
        /// 连不上而停到什么时候;跟 `cooldownUntil` 分开记,界面不把它说成「请求过多」。
        public private(set) var unreachableUntil: Date?
        public private(set) var transportFailures = 0
        private var transportStep = 0
        /// 两次请求之间至少隔多久(单测调短)。
        public let interval: TimeInterval

        public init(interval: TimeInterval = RateGate.minInterval) { self.interval = interval }

        /// 现在发请求要先等多久(秒,0 = 立刻)。
        public func delay(now: Date) -> TimeInterval {
            let until = max(nextAllowed, cooldownUntil ?? .distantPast, unreachableUntil ?? .distantPast)
            return max(0, until.timeIntervalSince(now))
        }

        /// 被 429 或用完一窗停着。
        public func isCoolingDown(now: Date) -> Bool { (cooldownUntil ?? .distantPast) > now }

        /// 因为连不上停着。
        public func isUnreachable(now: Date) -> Bool { (unreachableUntil ?? .distantPast) > now }

        /// 记一次连不上。连续达到门槛、且不在连不上的冷却期内时整条队列停下一级时长,返回停多少秒;否则 nil。
        /// 冷却期内再失败(同一批在途请求一起超时)不跳级。
        public mutating func noteTransportFailure(now: Date) -> TimeInterval? {
            transportFailures += 1
            guard transportFailures >= LastfmRequestGate.transportFailureThreshold, !isUnreachable(now: now) else { return nil }
            let steps = LastfmRequestGate.transportBackoff
            let seconds = steps[min(transportStep, steps.count - 1)]
            transportStep += 1
            unreachableUntil = now.addingTimeInterval(seconds)
            return seconds
        }

        public mutating func noteSent(now: Date) {
            nextAllowed = now.addingTimeInterval(interval)
        }

        /// `status` 为 nil = 没拿到回包,不改限速状态;连不上的走 `noteTransportFailure`。拿到回包说明链路通了,连不上的计数和冷却清零。
        public mutating func noteResponse(status: Int?, headers: RateHeaders, now: Date) {
            guard let status else { return }
            transportFailures = 0
            transportStep = 0
            unreachableUntil = nil
            if status == 429 {
                strikes += 1
                let backoff = min(Self.backoffCap, Self.backoffBase * pow(2, Double(strikes - 1)))
                cooldownUntil = now.addingTimeInterval(max(headers.resetIn ?? 0, backoff))
                return
            }
            if (200..<300).contains(status) { strikes = 0 }
            if let remaining = headers.remaining, remaining <= 0 {
                cooldownUntil = now.addingTimeInterval(max(1, headers.resetIn ?? Self.backoffBase))
            } else if let until = cooldownUntil, until <= now {
                cooldownUntil = nil
            }
        }
    }
}
