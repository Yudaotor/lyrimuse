import Foundation

/// 本机已上传到 Last.fm 的收听(`lyrimuse-lastfm-scrobbled.json`,引擎 lastfmscrobbled.go 写,App 只读),加上待重发队列里还排着的。
/// 设置页「最近记录」在只读请求用不了时列这份。纯值,单测见 LastfmTests。见 12 章决策 121。
public enum LastfmLocalRecent {
    public static let fileName = "lyrimuse-lastfm-scrobbled.json"
    /// 引擎每个账号留几条(`lastfmScrobbledPerUser`),这边列的也不超过这个数。
    public static let perUserLimit = 200

    /// 文件里的一条。字段名跟引擎 `lastfmScrobbledItem` 的 JSON 一致。
    public struct Entry: Decodable, Equatable, Sendable {
        /// 提交用的那把授权的账号(引擎写的是小写)。
        public let user: String
        /// 收听的开始时刻,Unix 秒。
        public let timestamp: Int64
        /// 上送的写法,Last.fm 上记的就是它。
        public let artist: String
        public let title: String
        public let album: String?
        /// 编目改写之前的写法,跟上送写法不同时才有。查本机封面用它。
        public let localArtist: String?
        public let localTitle: String?

        public init(user: String, timestamp: Int64, artist: String, title: String, album: String? = nil,
                    localArtist: String? = nil, localTitle: String? = nil) {
            self.user = user
            self.timestamp = timestamp
            self.artist = artist
            self.title = title
            self.album = album
            self.localArtist = localArtist
            self.localTitle = localTitle
        }

        enum CodingKeys: String, CodingKey {
            case user, timestamp, artist, title, album
            case localArtist = "local_artist"
            case localTitle = "local_title"
        }
    }

    /// 一行的状态:Last.fm 已收下,或还在待重发队列里排着。
    public enum Status: String, Sendable {
        case scrobbled
        case pending
    }

    /// 列表的一行。
    public struct Row: Identifiable, Equatable, Sendable {
        public let timestamp: Int64
        public let artist: String
        public let title: String
        public let album: String?
        /// 查本机封面用的写法:改写之前的(有的话),否则就是上送的写法。
        public let coverArtist: String
        public let coverTitle: String
        public var status: Status

        public var id: String { "\(timestamp)|\(title)" }
        public var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }
    }

    /// 最近记录列哪一份。
    public enum Source: Equatable, Sendable {
        /// Last.fm 的最近记录(引擎 feed 和翻页请求)。
        case lastfm
        /// 本机记录(这份文件 + 待重发队列)。
        case local
    }

    /// 读接口能用(有 Pro、或内置 key 能读)时照旧列 Last.fm 的:那边有别的设备的收听、次数和喜欢;能用的 key 只读请求都被拒
    /// (`LastfmStatsService.keyRejected`)时列本机记录。
    public static func source(readsBlocked: Bool) -> Source {
        readsBlocked ? .local : .lastfm
    }

    /// 解文件;不在、读不出、格式不对都当空。
    public static func decode(_ data: Data?) -> [Entry] {
        guard let data, let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    /// 当前账号的行,从新到旧,最多 `perUserLimit` 行:已收下的,加上待重发队列里还排着的(同一时刻同一首以已收下为准)。
    /// 账号比法同 `LastfmRetryQueue.accountKey`;没有账号名时为空。歌名或时刻缺了的条目不列。
    public static func rows(scrobbled: [Entry], pending: [LastfmRetryQueue.Entry], user: String) -> [Row] {
        let account = LastfmRetryQueue.accountKey(user)
        guard !account.isEmpty else { return [] }
        var rows: [Row] = []
        var seen = Set<String>()
        for e in scrobbled where LastfmRetryQueue.accountKey(e.user) == account && e.timestamp > 0 && !e.title.isEmpty {
            let row = Row(timestamp: e.timestamp, artist: e.artist, title: e.title, album: e.album.flatMap { $0.isEmpty ? nil : $0 },
                          coverArtist: nonEmpty(e.localArtist) ?? e.artist, coverTitle: nonEmpty(e.localTitle) ?? e.title,
                          status: .scrobbled)
            if seen.insert(row.id).inserted { rows.append(row) }
        }
        for e in pending where LastfmRetryQueue.accountKey(e.user) == account && e.timestamp > 0 && !e.title.isEmpty {
            let row = Row(timestamp: e.timestamp, artist: e.artist, title: e.title, album: nonEmpty(e.album),
                          coverArtist: e.artist, coverTitle: e.title, status: .pending)
            if seen.insert(row.id).inserted { rows.append(row) }
        }
        rows.sort { $0.timestamp != $1.timestamp ? $0.timestamp > $1.timestamp : $0.title < $1.title }
        return Array(rows.prefix(perUserLimit))
    }

    /// 本机验证用的盖法(`debug/lastfm-local-recent`)。
    public enum Preview: Equatable, Sendable {
        /// 当作一条本机记录都没有。
        case empty
        /// 把最新的这几行当作还在待重发。
        case pending(Int)
    }

    /// 按盖法改一份行;nil = 原样。
    public static func applying(_ preview: Preview?, to rows: [Row]) -> [Row] {
        switch preview {
        case nil: return rows
        case .empty: return []
        case .pending(let n):
            return rows.enumerated().map { i, row in
                var r = row
                if i < n { r.status = .pending }
                return r
            }
        }
    }

    /// 第 `page` 页(1 起,每页 `pageSize` 行)和总页数;页码越界夹到合法范围。
    public static func page(_ rows: [Row], page: Int, pageSize: Int) -> (rows: [Row], page: Int, totalPages: Int) {
        let size = max(1, pageSize)
        let total = max(1, (rows.count + size - 1) / size)
        let p = min(max(1, page), total)
        let start = (p - 1) * size
        return (Array(rows.dropFirst(start).prefix(size)), p, total)
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }
}
