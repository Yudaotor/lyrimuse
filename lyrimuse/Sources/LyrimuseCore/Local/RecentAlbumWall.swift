import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 停播页「最近播放」的唱片墙:一页收听按天分组(`RelativeDay.groups`)后,同一天里同一张专辑的收听并成一格;没写专辑名的
/// 收听按同一首歌并成一格,格子标题是歌名。格子按各自最近一次收听排,从新到旧。见 07 章决策 232。
public enum RecentAlbumWall {
    public struct Tile: Equatable, Sendable, Identifiable {
        /// 这一天里格子的身份(专辑键或歌曲键);跨天不唯一,列表里要拼上那一天的组 id。
        public let id: String
        /// 专辑名(最近一次收听的写法);nil = 没写专辑名的单曲。
        public let album: String?
        /// 并进这一格的各行(输入里的下标,从新到旧)。第一个是最近一次收听,格子的封面、点开都看它。
        public let rows: [Int]

        public init(id: String, album: String?, rows: [Int]) {
            self.id = id
            self.album = album
            self.rows = rows
        }

        public var latest: Int { rows[0] }
        public var earliest: Int { rows[rows.count - 1] }
        public var plays: Int { rows.count }
    }

    /// `tracks` 里 `range` 这一段(同一天、按时间从新到旧)并成格子。专辑按 `PlayCountFold.albumFamilyKey` 判同一张
    /// (同专辑榜),单曲按 `PlayCountFold.familyKey` 判同一首(同「第 N 次」)。
    public static func tiles(_ tracks: [ListeningRecentTrack], range: Range<Int>) -> [Tile] {
        var order: [String] = []
        var rows: [String: [Int]] = [:]
        var albums: [String: String] = [:]
        for i in range where tracks.indices.contains(i) {
            let t = tracks[i]
            let album = (t.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = album.isEmpty
                ? "t:" + PlayCountFold.familyKey(artist: t.artist, title: t.title)
                : "a:" + PlayCountFold.albumFamilyKey(artist: t.artist, album: album)
            if rows[key] == nil {
                order.append(key)
                if !album.isEmpty { albums[key] = album }
            }
            rows[key, default: []].append(i)
        }
        return order.map { Tile(id: $0, album: albums[$0], rows: rows[$0] ?? []) }
    }

    /// 写进这一页的格子里有几张专辑(单曲格不算)。
    public static func albumCount(_ tiles: [Tile]) -> Int {
        tiles.filter { $0.album != nil }.count
    }

    /// 这一天的收听是不是整天都在这一页:第 2 页起本页第一组、还有下一页时本页最后一组,都可能被翻页切开。
    /// 切开的那天组头只写日期、不写条数(同列表的分隔行,一页里的部分数据不当全天的数)。
    public static func dayIsWhole(groupIndex: Int, groupCount: Int, page: Int, totalPages: Int) -> Bool {
        if groupIndex == 0 && page > 1 { return false }
        if groupIndex == groupCount - 1 && page < totalPages { return false }
        return true
    }
}
