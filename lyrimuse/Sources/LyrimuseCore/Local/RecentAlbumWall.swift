import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 停播页「最近播放」的唱片墙:手上从最新起连续的收听按天分组(`RelativeDay.groups`)后,同一天里同一张专辑的收听并成一格;
/// 没写专辑名的收听按同一首歌并成一格,格子标题是歌名。格子按各自最近一次收听排,从新到旧。一页按卡片大小摆满,按格子翻页
/// (`page`)。见 07 章决策 232;铺满与翻页见 07 章决策 234。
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
    /// (同专辑榜;歌手按 `ScrobbleRewriteDisplay.display` 换过的写法,跟格子上显示的一致),单曲按 `PlayCountFold.familyKey`
    /// 判同一首(同「第 N 次」)。
    public static func tiles(_ tracks: [ListeningRecentTrack], range: Range<Int>) -> [Tile] {
        var order: [String] = []
        var rows: [String: [Int]] = [:]
        var albums: [String: String] = [:]
        for i in range where tracks.indices.contains(i) {
            let t = tracks[i]
            let album = (t.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = album.isEmpty
                ? "t:" + PlayCountFold.familyKey(artist: t.artist, title: t.title)
                : "a:" + PlayCountFold.albumFamilyKey(artist: ScrobbleRewriteDisplay.display(artist: t.artist, title: t.title).artist,
                                                      album: album)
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

    // MARK: 一页摆几格

    /// 唱片墙一页的排法:列数、格子宽、可用高度。视图按它画、翻页按它算,两边用同一组数,算出来放得下就真放得下。
    /// 格子宽随卡宽自适应(至少 `minTile`、最多 `maxTile`,间距 `spacing`),封面正方形,下面两行字各占固定高度。
    public struct Layout: Equatable, Sendable {
        public static let minTile = 104.0
        public static let maxTile = 200.0
        public static let spacing = 14.0
        /// 组头:上边距 10 + 字行 13 + 下边距 8。
        public static let headerTextHeight = 13.0
        public static let headerHeight = 10 + headerTextHeight + 8
        /// 封面下的字:间距 7 + 标题行 + 间距 1 + 说明行。
        public static let titleHeight = 15.0
        public static let detailHeight = 14.0
        public static let captionHeight = 7 + titleHeight + 1 + detailHeight
        /// 一天的格子下面、下一天组头上面留的空;一页最后那一天下面不留。
        public static let dayGap = 6.0

        public let columns: Int
        /// 格子宽 = 封面边长。
        public let tile: Double
        /// 一页能用的高度(不含翻页条)。
        public let height: Double

        public init(width: Double, height: Double) {
            let w = max(width, 1)
            let n = max(1, Int(((w + Self.spacing) / (Self.minTile + Self.spacing)).rounded(.down)))
            columns = n
            tile = min(Self.maxTile, max(1, ((w - Self.spacing * Double(n - 1)) / Double(n)).rounded(.down)))
            self.height = max(height, 0)
        }

        public var tileHeight: Double { tile + Self.captionHeight }
    }

    /// 一页:全部格子(按天依次摊平)里的 `tiles` 这一段。
    public struct Page: Equatable, Sendable {
        /// 第几页,0 起。
        public let index: Int
        public let tiles: Range<Int>
        /// 摆到高度用完才停(页尾之后还有格子或还没取到的收听)。false = 手上的格子不够摆满这一页。
        public let filled: Bool
        /// 上一页的第一格;第 1 页 nil。
        public let previousStart: Int?
        /// 没摆满时还差大约几格(按剩下的高度估),给补取收听估条数用;摆满时 0。
        public let missingTiles: Int
    }

    /// 从第 `start` 格起摆一页:每天先摆组头(翻页切开的那天在下一页接着摆,组头再摆一次),再按行摆格子,一行摆满
    /// `columns` 格,一天的最后一行可以不满;下一行放不下、或下一天的组头连同它的第一行放不下就停(页底不留光秃秃的组头)。
    /// 页底不算 `dayGap`。一页至少摆一行,不然窗口再矮也翻不动。
    public static func pageEnd(from start: Int, dayTileCounts: [Int], layout: Layout) -> (end: Int, filled: Bool, missing: Int) {
        let cols = max(layout.columns, 1)
        var day = 0, offset = start
        while day < dayTileCounts.count, offset >= dayTileCounts[day] {
            offset -= dayTileCounts[day]
            day += 1
        }
        var g = start, y = 0.0, placed = false
        while day < dayTileCounts.count {
            let remaining = dayTileCounts[day] - offset
            if remaining > 0 {
                if placed, y + Layout.headerHeight + layout.tileHeight > layout.height {
                    return (g, true, 0)
                }
                y += Layout.headerHeight
                var r = 0
                while r * cols < remaining {
                    let rowHeight = layout.tileHeight + (r > 0 ? Layout.spacing : 0)
                    if placed, y + rowHeight > layout.height { return (g, true, 0) }
                    y += rowHeight
                    g += min(cols, remaining - r * cols)
                    placed = true
                    r += 1
                }
                y += Layout.dayGap
            }
            offset = 0
            day += 1
        }
        let rowsLeft = max(0, ((layout.height - y - Layout.headerHeight) / (layout.tileHeight + Layout.spacing)).rounded(.down))
        return (g, false, max(1, Int(rowsLeft) * cols))
    }

    /// 第一格是 `anchor` 的那一页所在的页:从第 1 页起按 `pageEnd` 一页页往后摆,停在含 `anchor` 的那页。
    /// 格子数随窗口高度变时 `anchor` 不变,摆出来的是含它的那一页,翻回原来的高度还是原来那页。
    public static func page(containing anchor: Int, dayTileCounts: [Int], layout: Layout) -> Page {
        var start = 0, index = 0
        var previous: Int?
        while true {
            let r = pageEnd(from: start, dayTileCounts: dayTileCounts, layout: layout)
            if anchor < r.end || !r.filled || r.end <= start {
                return Page(index: index, tiles: start..<r.end, filled: r.filled, previousStart: previous, missingTiles: r.missing)
            }
            previous = start
            start = r.end
            index += 1
        }
    }

    /// 手上全部格子一共摆几页(最后一页可以不满)。只在收听取到了头时才是总页数。
    public static func pageCount(dayTileCounts: [Int], layout: Layout) -> Int {
        let total = dayTileCounts.reduce(0, +)
        guard total > 0 else { return 1 }
        var start = 0, count = 0
        while start < total {
            let r = pageEnd(from: start, dayTileCounts: dayTileCounts, layout: layout)
            count += 1
            guard r.end > start else { break }
            start = r.end
        }
        return count
    }

    /// 一页里某一天占的那几格。
    public struct Slice: Equatable, Sendable, Identifiable {
        /// 第几天(全部收听按天分组后的下标)。
        public let day: Int
        /// 那天的格子里这一页摆的下标段。
        public let tiles: Range<Int>
        public var id: Int { day }

        public init(day: Int, tiles: Range<Int>) {
            self.day = day
            self.tiles = tiles
        }

        /// 这一天在上一页已经摆了一部分,这一页接着摆。
        public var continues: Bool { tiles.lowerBound > 0 }
    }

    /// 组头写什么。
    public enum Header: Equatable, Sendable {
        /// 只写日期:这一天还没取全。
        case date
        /// 日期 + 这一天整天的「N 首 · N 张专辑」:这一段从这天的第一格起,而且这天已经取全。
        case dateWithTotals
        /// 日期 + 接续标记:这一天在上一页摆了开头,条数只写在开头那段。
        case continued
    }

    /// `closed`:手上已经有比这一天更早的收听,或已经取到了头。一天被翻页切成几段时,条数只写在第一段(按整天算),
    /// 后面的段写接续标记,同一天的数不在两页各写一遍。见 07 章决策 237。
    public static func header(_ slice: Slice, closed: Bool) -> Header {
        if slice.continues { return .continued }
        return closed ? .dateWithTotals : .date
    }

    /// 这一页里各天占的格子。
    public static func slices(_ tiles: Range<Int>, dayTileCounts: [Int]) -> [Slice] {
        var out: [Slice] = []
        var first = 0
        for (day, count) in dayTileCounts.enumerated() {
            let lo = max(tiles.lowerBound, first), hi = min(tiles.upperBound, first + count)
            if lo < hi { out.append(Slice(day: day, tiles: (lo - first)..<(hi - first))) }
            first += count
            if first >= tiles.upperBound { break }
        }
        return out
    }

    /// 补取收听时要到几条:按手上每格平均几条,估出还差的格子要几条,每次补 20~100 条。
    public static func rowsWanted(rows: Int, tiles: Int, missingTiles: Int) -> Int {
        let perTile = tiles > 0 ? Double(rows) / Double(tiles) : 1
        let extra = Int((Double(max(missingTiles, 1)) * max(perTile, 1)).rounded(.up))
        return rows + min(100, max(20, extra))
    }
}
