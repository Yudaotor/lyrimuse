import Foundation

/// 收听统计从哪个服务读。共用展示面(停播页收听总览、停播页和歌词窗口的播放记录、菜单栏「今日收听」)经 App 的
/// `ListeningStatsHub` 只认其中一个;设置里两个服务各自的详情页各看各的。见 12 章决策 126。
public enum ListeningService: String, CaseIterable, Codable, Sendable {
    case lastfm
    case listenBrainz = "listenbrainz"
}

/// 「统计来源」偏好:自动 / 固定 Last.fm / 固定 ListenBrainz,存 UserDefaults `storageKey`,默认自动。
/// 喜欢(两边都连着时只打统计来源那一边)也按 `resolve` 的结果走。
public enum ListeningStatsSourcePreference: String, CaseIterable, Sendable {
    case auto
    case lastfm
    case listenBrainz = "listenbrainz"

    public static let storageKey = "np:listeningStatsSource"
    public static let defaultValue: ListeningStatsSourcePreference = .auto

    /// 共用展示面此刻读哪一边,两个都没连时 nil。
    /// - 固定的那一边连着就用它(Last.fm 只读请求被拒时也用它,展示面列本机上传的记录);没连着就用另一边。
    /// - 自动:Last.fm 连着且只读请求能用 → Last.fm;否则连着 ListenBrainz → ListenBrainz;都不行时连着的 Last.fm(本机记录)。
    public func resolve(lastfmConnected: Bool, lastfmReadable: Bool, listenBrainzConnected: Bool) -> ListeningService? {
        switch self {
        case .lastfm:
            if lastfmConnected { return .lastfm }
            return listenBrainzConnected ? .listenBrainz : nil
        case .listenBrainz:
            if listenBrainzConnected { return .listenBrainz }
            return lastfmConnected ? .lastfm : nil
        case .auto:
            if lastfmConnected, lastfmReadable { return .lastfm }
            if listenBrainzConnected { return .listenBrainz }
            return lastfmConnected ? .lastfm : nil
        }
    }
}

/// 统计卡的三个数:总数、今天、近 7 天。存盘键名不能改(Last.fm 统计快照里就是这三个键)。
public struct ListeningOverview: Equatable, Codable, Sendable {
    public var total: Int
    public var today: Int
    public var week: Int

    public init(total: Int, today: Int, week: Int) {
        self.total = total
        self.today = today
        self.week = week
    }
}

/// 最近收听的一行。存盘键名不能改(Last.fm 统计快照、翻页缓存里存的就是它)。
public struct ListeningRecentTrack: Identifiable, Equatable, Codable, Sendable {
    /// 同一时刻 + 同一首歌重复出现时的序号(双端同时提交等罕见情况),几乎恒为 0。
    ///
    /// 不能放「在这批响应里的行号」:每来一条新收听,后面所有行的 id 全变,SwiftUI 把整张列表当成被替换掉、滚动位置跟着跳。
    /// 老快照没有这个键,解码为 nil。
    public var dup: Int?
    public let title: String
    public let artist: String
    /// 记录里带的专辑名(可能为空),同专辑的兄弟曲目共享封面用。老快照没有这个键,解码为 nil。
    public var album: String?
    public let imageURL: URL?
    /// nil = 这行是「正在播放」。
    public let date: Date?
    /// ListenBrainz 这条收听的 `recording_msid`(原样标签的身份),Last.fm 没有。
    public var recordingMSID: String?
    /// ListenBrainz 服务端映射到的 `recording_mbid`,没映射上时 nil;Last.fm 没有。喜欢 / 反馈按它认这一首。
    public var recordingMBID: String?
    /// ListenBrainz 这条收听提交时带的 `recording_mbid` / `isrc`(`additional_info`)。只定点开去哪
    /// (`ListenBrainzStats.recordingPageURL`),不当喜欢 / 反馈的身份。老快照没有这两个键,解码为 nil。
    public var submittedRecordingMBID: String?
    public var isrc: String?

    public var nowPlaying: Bool { date == nil }
    public var id: String { "\(date?.timeIntervalSince1970 ?? -1)|\(artist)|\(title)|\(dup ?? 0)" }

    public init(dup: Int?, title: String, artist: String, album: String?, imageURL: URL?, date: Date?,
                recordingMSID: String? = nil, recordingMBID: String? = nil, submittedRecordingMBID: String? = nil,
                isrc: String? = nil) {
        self.dup = dup
        self.title = title
        self.artist = artist
        self.album = album
        self.imageURL = imageURL
        self.date = date
        self.recordingMSID = recordingMSID
        self.recordingMBID = recordingMBID
        self.submittedRecordingMBID = submittedRecordingMBID
        self.isrc = isrc
    }
}

/// 唱片墙接在第 1 页后面的那串收听(新到旧、连续):起串时那份第 1 页,加上往后补取的。每来一条新收听,第 1 页最旧那条
/// 就被挤出去;串里留着起串时那份第 1 页,挤出去的照样接得上。第 1 页最旧那条比串最新那条还新(中间进来了超过一页的
/// 新收听)才接不上、整串重起。见 07 章决策 239。
public struct ListeningWallChain: Equatable, Sendable {
    public private(set) var rows: [ListeningRecentTrack]
    /// 最后一批没取满(到头了)。
    public private(set) var exhausted = false
    /// 起串时第 1 页最新那条的时刻。
    public let newest: Int64

    /// `head` 是当时的第 1 页(新到旧);不带时刻的行不收,一行都没有时是 nil。
    public init?(head: [ListeningRecentTrack]) {
        let dated = head.filter { $0.date != nil }
        guard let first = dated.first.flatMap(Self.timestamp) else { return nil }
        rows = dated
        newest = first
    }

    /// 串里最旧那条的时刻,往后补取从它往前取。
    public var oldest: Int64? { rows.last.flatMap(Self.timestamp) }

    /// 跟现在的第 1 页(最旧那条在 `headOldest`)接得上。
    public func continues(headOldest: Int64) -> Bool { newest >= headOldest }

    /// 接在现在的第 1 页后面的那段:比它最旧那条还旧的。
    public func tail(below headOldest: Int64) -> [ListeningRecentTrack] {
        rows.filter { (Self.timestamp($0) ?? .max) < headOldest }
    }

    public mutating func append(_ more: [ListeningRecentTrack], exhausted: Bool) {
        rows += more.filter { $0.date != nil }
        self.exhausted = exhausted
    }

    static func timestamp(_ row: ListeningRecentTrack) -> Int64? { row.date.map { Int64($0.timeIntervalSince1970) } }
}
