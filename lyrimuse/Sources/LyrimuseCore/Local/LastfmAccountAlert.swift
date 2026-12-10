import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 设置侧栏身份区 Last.fm 那一行行尾的提示:此刻最要紧的一种异常。纯值,单测见 LastfmTests。见 14 章决策 308。
public enum LastfmAccountAlert: Equatable, Sendable {
    /// 授权失效(引擎熔断落了状态文件),Scrobble 已暂停,要重新连接。
    case authRevoked
    /// 写入用的个人 key 被拒(要订阅 Last.fm Pro),Scrobble 已暂停。
    case keyRejected
    /// 写入用的个人 key 被拒、构建里的内置 key 能用:重新登录就能继续写。
    case relogin
    /// 写入用的内置 key 被拒,Scrobble 暂停,开通后自动补发。
    case builtinKeyRejected
    /// 待重发队列里有收听排了 `LastfmRetryQueue.stuckAfter` 以上还没交上去(网络或 Last.fm 服务异常),带当前账号名下的条数。
    case scrobbleBacklog(Int)
    /// ListenBrainz → Last.fm 的自动同步停下来了(带原因,见 `ListenSyncRules.autoState`)。
    case listenSyncPaused(ListenSyncAutoProblem)
    /// 只读请求能用的 key 都被拒:统计类功能暂停,Scrobble 照常。
    case readsNeedPro

    /// 要用户动手的(Scrobble 停了)是 `actionNeeded`,只是降级、会自己恢复的是 `degraded`。
    public enum Level: String, Sendable {
        case actionNeeded = "action"
        case degraded
    }

    public var level: Level {
        switch self {
        case .authRevoked, .keyRejected, .relogin, .builtinKeyRejected: return .actionNeeded
        case .scrobbleBacklog, .listenSyncPaused, .readsNeedPro: return .degraded
        }
    }

    /// `debug/state` 和测试用的名字。
    public var id: String {
        switch self {
        case .authRevoked: return "auth-revoked"
        case .keyRejected: return "key-rejected"
        case .relogin: return "relogin"
        case .builtinKeyRejected: return "builtin-key-rejected"
        case .scrobbleBacklog: return "scrobble-backlog"
        case .listenSyncPaused: return "listen-sync-paused"
        case .readsNeedPro: return "reads-need-pro"
        }
    }

    /// 此刻该亮哪一种,没有就 nil。只在连着账号时有:没连时这一行是「连接 Last.fm」,连接失败归账号建议。写入那条线四种的判定
    /// 顺序跟 `LastfmAccountSuggestion.current` 一样(key 被拒压过授权失效,再按被拒的是哪把 key 细分);都没有时积压先于统计暂停。
    /// 积压只在 Scrobble 开关开着时算:关着时引擎不重发,队列停着是用户自己的选择。积压之后是自动同步停下来(用户自己打开的功能停了,
    /// 比统计暂停具体)。Spotify 那条是建议、不是异常,不在这里。
    public static func current(connected: Bool, authRevoked: Bool, keyRejected: Bool, ownKeyNeedsRelogin: Bool,
                               builtinKeyRejected: Bool, scrobbling: Bool, scrobbleBacklog: Int,
                               readsBlocked: Bool, listenSync: ListenSyncAutoProblem? = nil) -> LastfmAccountAlert? {
        guard connected else { return nil }
        if keyRejected, ownKeyNeedsRelogin { return .relogin }
        if keyRejected, builtinKeyRejected { return .builtinKeyRejected }
        if keyRejected { return .keyRejected }
        if authRevoked { return .authRevoked }
        if scrobbling, scrobbleBacklog > 0 { return .scrobbleBacklog(scrobbleBacklog) }
        if let listenSync { return .listenSyncPaused(listenSync) }
        if readsBlocked { return .readsNeedPro }
        return nil
    }
}

/// 引擎的 Last.fm 待重发队列(lyrimuse-lastfm-retry.json,lyrimuse-engine/lfmretry.go):确定没写进 Last.fm 的收听,后台每 5 分钟
/// 按入队顺序重发一轮,交上去就移出。App 读条数和最早入队时刻,判 Scrobble 是不是一直交不上去;设置页「最近记录」列本机记录时
/// 把排着的收听标成待重发(`LastfmLocalRecent`)。
public enum LastfmRetryQueue {
    public static let fileName = "lyrimuse-lastfm-retry.json"
    /// 最早那条排了这么久还在(引擎已经重发过五六轮)才算积压;刚入队、下一轮就交上去的不算。
    public static let stuckAfter: TimeInterval = 30 * 60

    /// 队列里的一条。字段名跟引擎 `lfmRetryItem` 的 JSON 一致;收听本身那几项缺了照样解(只判积压时用不着)。
    public struct Entry: Decodable, Equatable, Sendable {
        /// 入队时那把授权的账号(引擎写的是小写)。
        public let user: String
        /// 入队时刻,Unix 秒。
        public let queuedAt: Int64
        /// 收听的开始时刻(Unix 秒)、歌手、歌名、专辑,即当初 track.scrobble 的参数。
        public let timestamp: Int64
        public let artist: String
        public let title: String
        public let album: String

        public init(user: String, queuedAt: Int64, timestamp: Int64 = 0, artist: String = "", title: String = "", album: String = "") {
            self.user = user
            self.queuedAt = queuedAt
            self.timestamp = timestamp
            self.artist = artist
            self.title = title
            self.album = album
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            user = try c.decode(String.self, forKey: .user)
            queuedAt = try c.decode(Int64.self, forKey: .queuedAt)
            timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
            artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        }

        enum CodingKeys: String, CodingKey {
            case user, timestamp, artist, title, album
            case queuedAt = "queued_at"
        }
    }

    /// 解队列文件;文件不在、读不出、格式不对都当空队列。
    public static func decode(_ data: Data?) -> [Entry] {
        guard let data, let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    /// 当前账号名下排着的条数;最早那条排了不到 `stuckAfter` 时是 0。`user` 按引擎 `lastfmScrobbleUser` 的口径比:去空白、不分大小写。
    /// 换过账号留下的旧条目引擎下一轮就丢,不算。
    public static func backlog(_ entries: [Entry], user: String, now: Date) -> Int {
        let account = accountKey(user)
        guard !account.isEmpty else { return 0 }
        let mine = entries.filter { accountKey($0.user) == account }
        guard let oldest = mine.map(\.queuedAt).min(),
              now.timeIntervalSince1970 - Double(oldest) >= stuckAfter else { return 0 }
        return mine.count
    }

    /// 账号的比法,同引擎 `lastfmScrobbleUser`:去空白、不分大小写。
    public static func accountKey(_ user: String) -> String {
        user.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
