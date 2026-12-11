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
    /// `spotifySeenBefore`:这个账号上次查到时连着 Spotify。
    public static func hints(services: Set<String>?, spotifyListed: Bool, spotifyExcluded: Bool, lastfmScrobbling: Bool,
                             spotifySeenBefore: Bool = false) -> [Hint] {
        guard let services else { return [] }
        var out: [Hint] = []
        if services.contains(spotify), spotifyListed, !spotifyExcluded { out.append(.spotifyTwice) }
        if !services.contains(spotify), spotifySeenBefore, spotifyListed, spotifyExcluded { out.append(.spotifyDroppedWhileExcluded) }
        if services.contains(lastfm), lastfmScrobbling { out.append(.lastfmImportTwice) }
        return out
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
