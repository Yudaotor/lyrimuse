import CryptoKit
import Foundation

/// 菜单栏面板顶部「喜欢 Lyrimuse？点个 star」那一行出不出的判据:用满 `minimumDays` 天、显示过歌词的歌满 `minimumSongs` 首,
/// 没点过也没关过。状态与界面在 App 侧 `StarPromptCenter`。见 14 章决策 368。
public enum StarPrompt {
    public static let minimumDays = 7
    public static let minimumSongs = 30

    /// 本机的记录:从哪天开始用的,显示过歌词的是哪些歌(`songID`,只留到 `minimumSongs` 首)。
    public struct Record: Equatable, Sendable {
        public var since: Date
        public var songs: [String]

        public init(since: Date, songs: [String] = []) {
            self.since = since
            self.songs = songs
        }
    }

    /// 用够了没有。开始时间在未来(系统时钟拨回过)算没满。
    public static func isDue(_ record: Record?, now: Date) -> Bool {
        guard let record else { return false }
        return now.timeIntervalSince(record.since) >= Double(minimumDays) * 86_400 && record.songs.count >= minimumSongs
    }

    /// 面板这一次打开时出不出。`otherBanner`:顶部已经有「已更新到 X」或「改用这种语言」,让它们先出,不同时摆两条。
    public static func shows(record: Record?, handled: Bool, onboarding: Bool, otherBanner: Bool, now: Date) -> Bool {
        !handled && !onboarding && !otherBanner && isDue(record, now: now)
    }

    /// 记一首显示过歌词的歌;记过了、记满了返回 nil(不用写)。
    public static func adding(_ song: String, to songs: [String]) -> [String]? {
        songs.count >= minimumSongs || songs.contains(song) ? nil : songs + [song]
    }

    /// 一首歌在记录里的样子:歌词缓存 key 的摘要,不存歌名、歌手。
    public static func songID(key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// 第一次跑到这套代码时的记录。老用户按本机已有的数据补:开始时间取 `knownSince` 里最早的一个,歌取 `played`;
    /// 新装的、以及什么都证明不了的从现在起算。
    public static func initialRecord(isExistingUser: Bool, knownSince: [Date], played: [String], now: Date) -> Record {
        guard isExistingUser else { return Record(since: now) }
        return Record(since: min(knownSince.min() ?? now, now), songs: Array(played.prefix(minimumSongs)))
    }

    /// 歌词缓存的精简索引(`lyrimuse-enrich-index.json`)里放过、又有歌词的歌:引擎给放过的条目记了播放器(`players`),
    /// 只是预先解析过、没放过的没有。`earliest` 是这些条目里最早的写入时间。解不出来当一首都没有。
    public static func played(index: Data) -> (songs: [String], earliest: Date?) {
        guard let entries = try? JSONDecoder().decode([String: IndexEntry].self, from: index) else { return ([], nil) }
        let played = entries.filter { $0.value.wasPlayedWithLyrics }
        let earliest = played.values.compactMap(\.ts).filter { $0 > 0 }.min().map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return (played.keys.sorted().prefix(minimumSongs).map(songID(key:)), earliest)
    }

    private struct IndexEntry: Decodable {
        let ts: Int64?
        let players: [String]?
        let lyricsSource: String?
        let plainLyricsSource: String?
        let instrumental: Bool?

        enum CodingKeys: String, CodingKey {
            case ts, players, instrumental
            case lyricsSource = "lyrics_source"
            case plainLyricsSource = "plain_lyrics_source"
        }

        /// 逐项拆开判:写成一整条 `?.isEmpty == false` 的 && / || 链,编译器带 `-O` 编这里会崩。
        var wasPlayedWithLyrics: Bool {
            guard let players, !players.isEmpty else { return false }
            if let instrumental, instrumental { return false }
            if let lyricsSource, !lyricsSource.isEmpty { return true }
            if let plainLyricsSource, !plainLyricsSource.isEmpty { return true }
            return false
        }
    }
}
