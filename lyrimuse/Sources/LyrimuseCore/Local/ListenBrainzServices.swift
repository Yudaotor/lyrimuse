import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 账号在 ListenBrainz 网站上连了哪些音乐服务(`GET /1/user/<名字>/services`,要带令牌,回
/// `{"user_name": …, "services": ["spotify", …]}`;没有到期时间这类字段)。连着 Spotify 时 ListenBrainz 自己会从 Spotify
/// 导入收听,Lyrimuse 也交 Spotify 上放的歌就是每首两条;连着 Last.fm 导入、Lyrimuse 又往 Last.fm 交时同样。
/// 判据照 `LastfmSpotifyLink`:Spotify 在「提交收听的播放器」那一排里、没被排除才算。见 12 章决策 129。
public enum ListenBrainzServices {
    /// ListenBrainz 那边的服务名。
    public static let spotify = "spotify"
    public static let lastfm = "lastfm"

    public static func url(root: String, user: String) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let escaped = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
        else { return nil }
        return URL(string: ListenBrainzReadAPI.root(root) + "/1/user/" + escaped + "/services")
    }

    /// 解回包;不是这个形状时 nil。服务名去空白、转小写。
    public static func parse(_ data: Data) -> Set<String>? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["services"] as? [Any] else { return nil }
        return Set(list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    /// 「提交收听的播放器」那一段下面的提示。
    public enum Hint: Hashable, Sendable {
        /// ListenBrainz 连着 Spotify、Lyrimuse 也交 Spotify 上放的歌:每首两条。
        case spotifyTwice
        /// ListenBrainz 从 Last.fm 导入、Lyrimuse 也往 Last.fm 交:每首两条。
        case lastfmImportTwice
        /// 上次查到 ListenBrainz 连着 Spotify、这次没了,Lyrimuse 这边又排除了 Spotify:Spotify 上放的歌哪边都不记。
        /// 服务列表不带到期时间,只能拿前后两次比(Last.fm 那边按到期时间判,`LastfmSpotifyLink.expiredWhileExcluded`)。
        case spotifyDroppedWhileExcluded
    }

    /// `spotifyListed`:Spotify 在那一排候选里;`spotifyExcluded`:被排除了;`lastfmScrobbling`:连着 Last.fm、开着 Scrobble;
    /// `spotifySeenBefore`:这个账号上次查到时连着 Spotify;`listenBrainzSubmitting`:「提交收听到 ListenBrainz」开着
    /// (关着时 Lyrimuse 一首都不交:网站导入是唯一一份、不重复;Spotify 断开那条给的办法「在 Lyrimuse 中提交 Spotify」也用不上,三条都不出)。
    public static func hints(services: Set<String>?, spotifyListed: Bool, spotifyExcluded: Bool, lastfmScrobbling: Bool,
                             spotifySeenBefore: Bool = false, listenBrainzSubmitting: Bool = true) -> [Hint] {
        guard let services else { return [] }
        var out: [Hint] = []
        guard listenBrainzSubmitting else { return [] }
        if services.contains(spotify), spotifyListed, !spotifyExcluded { out.append(.spotifyTwice) }
        if !services.contains(spotify), spotifySeenBefore, spotifyListed, spotifyExcluded { out.append(.spotifyDroppedWhileExcluded) }
        if services.contains(lastfm), lastfmScrobbling { out.append(.lastfmImportTwice) }
        return out
    }

    /// ListenBrainz 网站从 Last.fm 导入的进度(`GET /1/latest-import?user_name=<名字>&service=lastfm`,公开、不带令牌)。
    /// 回 `{"musicbrainz_id", "latest_import": <秒,没有为 0>, "status": {"state", "count"} | null, "error": {"retry", "message"} | null}`;
    /// 导入器写的 state 只有 Importing、Synced、Error 三种(listenbrainz-server `listens_importer/base.py`)。
    /// 网站上断开之后这一行还在,连没连着只看 `services`。见 12 章决策 180。
    public struct LatestImport: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case importing
            case synced
            case error
            case other(String)
        }

        /// nil = 从没开过网站导入(`status` 是 null)。
        public var state: State?
        /// 网站这个导入器一共导入了几次收听。
        public var count: Int
        /// 导到的最新一条收听的时刻(秒);0 记成 nil。
        public var latest: Int64?
        /// 出错时导入器写的原话;没有说明时空串。
        public var errorMessage: String?

        public init(state: State?, count: Int = 0, latest: Int64? = nil, errorMessage: String? = nil) {
            self.state = state
            self.count = count
            self.latest = latest
            self.errorMessage = errorMessage
        }

        /// 出错:state 是 Error,或带着 error 又不是 Importing / Synced(state 认不出时以 error 为准)。
        public var failed: Bool {
            switch state {
            case .error?: return true
            case .importing?, .synced?: return false
            case .other?, nil: return errorMessage != nil
            }
        }
    }

    public static func latestImportURL(root: String, user: String) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var components = URLComponents(string: ListenBrainzReadAPI.root(root) + "/1/latest-import") else { return nil }
        components.queryItems = [URLQueryItem(name: "user_name", value: name), URLQueryItem(name: "service", value: lastfm)]
        return components.url
    }

    /// 解 latest-import 回包;没有 `latest_import`、不是 JSON 时 nil。
    public static func parseLatestImport(_ data: Data) -> LatestImport? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let latestNumber = object["latest_import"] as? NSNumber else { return nil }
        let latest = latestNumber.int64Value > 0 ? latestNumber.int64Value : nil
        var errorMessage: String?
        if let error = object["error"] as? [String: Any] {
            errorMessage = (error["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard let status = object["status"] as? [String: Any] else {
            return LatestImport(state: nil, latest: latest, errorMessage: errorMessage)
        }
        let raw = ((status["state"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let state: LatestImport.State
        switch raw.lowercased() {
        case "importing": state = .importing
        case "synced": state = .synced
        case "error": state = .error
        default: state = .other(raw)
        }
        let count = max((status["count"] as? NSNumber)?.intValue ?? 0, 0)
        return LatestImport(state: state, count: count, latest: latest, errorMessage: errorMessage)
    }
}

/// `debug/listenbrainz-services?spotify=1|0` 盖上的服务列表(只改 App 内存,不发请求);`auto` 交还(nil)。
public enum ListenBrainzServicesPreview: String, CaseIterable, Sendable {
    case linked = "1"
    case unlinked = "0"

    public var services: Set<String> { self == .linked ? [ListenBrainzServices.spotify] : [] }
}

/// 待补交清单在哪一页:Last.fm 页卡片里的,或 ListenBrainz 页「查看…」浮层里的(`debug/pending-listen?page=…`)。
public enum PendingListenPage: String, Equatable, Sendable {
    case lastfm
    case listenbrainz
}

/// `debug/listenbrainz-backfill?state=pending&count=12|running|reading|lookup|done|aborted` 盖上的「补交本机记录」状态(只改 App 内存,不跑引擎);
/// `reading` = 正在补交、还在读 ListenBrainz 上已有的收听,`lookup` = 正在补交、交之前在查匹配条目,`aborted` = 补交完一部分、有拒收、
/// 中途中断还剩几次;`auto` 交还(nil)。
public enum ListenBrainzBackfillPreview: Equatable, Sendable {
    case pending(count: Int)
    case running
    case reading
    case lookingUp
    case done
    case aborted

    public static let maxCount = 100_000

    /// 深链里的 state 值。
    public var state: String {
        switch self {
        case .pending: return "pending"
        case .running: return "running"
        case .reading: return "reading"
        case .lookingUp: return "lookup"
        case .done: return "done"
        case .aborted: return "aborted"
        }
    }
}

/// 正在补交时页头待补交胶囊报什么,由引擎写的进度(lbbackfill.go `lbBackfillProgress`:total、done、phase、read、lookupDone、
/// lookupTotal)算出。一批交之前要先读 ListenBrainz 上同一段已有的收听、再查匹配条目,这两步各报读到几条、查完几首,不报停着不动的
/// 「0/N」(12 章决策 172、173)。
public enum ListenBrainzBackfillRunning: Equatable, Sendable {
    /// 还没读到进度,或刚开始读、一条都还没读到也还没有着落的。
    case starting
    /// 在读 ListenBrainz 上已有的收听,这一批读到 `read` 条。
    case reading(read: Int)
    /// 交之前在查匹配条目,这一批要查 `total` 首、查完 `done` 首。
    case lookingUp(done: Int, total: Int)
    /// 已有着落(ListenBrainz 已有、收下、拒收)的 `done` 条 / 共 `total` 条。
    case submitting(done: Int, total: Int)

    /// 进度里「在读」「在查匹配条目」两步的 phase,跟 lbbackfill.go 的 lbBackfillPhaseRead / lbBackfillPhaseLookup 同步改;
    /// 收听同步、从文件导入的进度文件用同样的值。
    public static let readPhase = "read"
    public static let lookupPhase = "lookup"

    public static func state(total: Int?, done: Int, phase: String?, read: Int, lookupDone: Int = 0, lookupTotal: Int = 0) -> Self {
        guard let total, total > 0 else { return .starting }
        if phase == lookupPhase, lookupTotal > 0 { return .lookingUp(done: min(lookupDone, lookupTotal), total: lookupTotal) }
        guard phase == readPhase else { return .submitting(done: done, total: total) }
        if read > 0 { return .reading(read: read) }
        return done > 0 ? .submitting(done: done, total: total) : .starting
    }
}
