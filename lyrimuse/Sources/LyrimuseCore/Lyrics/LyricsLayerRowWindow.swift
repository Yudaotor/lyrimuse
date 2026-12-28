import Foundation

/// 图层版歌词列表此刻建着图层的是哪几行。普通歌曲整首都建;行数到 `minimumPartialRows` 的长内容(播客、听书的转录)
/// 只建视口附近的:行数几千时一次建满,主线程要停好几秒、位图占一两个 GB(07 章决策 246)。
///
/// 歌词管理 / 搜索候选的预览也按它建(`LyricsPreviewRowStack`),从多少行起另算(`previewPartialRows`)。
///
/// 只管行号,不碰图层:列表按 `update` 给出的 `build` / `drop` 建和拆。
public struct LyricsLayerRowWindow: Sendable {
    /// 到这个行数才只建一部分。歌词行数绝大多数在 200 行以内,普通歌曲碰不到。
    public static let minimumPartialRows = 300

    /// 歌词管理 / 搜索候选的预览从多少行起只建一部分。预览的行是 SwiftUI 视图,Intel 机器上建一行慢得多,普通歌曲整份建就要
    /// 停几秒,所以从 80 行起(11 章决策 204)。
    public static func previewPartialRows(isIntel: Bool) -> Int { isIntel ? 80 : minimumPartialRows }
    /// 视口上下各多建几屏。换句位移给离视口一屏以内的行装动画(`LyricsLayerListView.relayout`),不能比那个小。
    public static let buildMargin: CGFloat = 1
    /// 离视口超过几屏的才拆:比 `buildMargin` 宽,来回滚一点时不反复建拆。
    static let keepMargin: CGFloat = 2

    /// 一处要看得见的地方:各行的顶边(升序)和滚动位置。
    public struct Area {
        let tops: [CGFloat]
        let scroll: CGFloat

        public init(tops: [CGFloat], scroll: CGFloat) {
            self.tops = tops
            self.scroll = scroll
        }
    }

    public struct Change: Equatable, Sendable {
        public var build: [Int] = []
        public var drop: [Int] = []
        public var isEmpty: Bool { build.isEmpty && drop.isEmpty }
    }

    public let count: Int
    /// 只建一部分;false = 整首都建,`update` 恒不改动。
    public let isPartial: Bool
    /// 建着的行号,升序。
    public private(set) var built: [Int]

    /// `partialFrom`:到这个行数才只建一部分。
    public init(rows: Int, partialFrom: Int = minimumPartialRows) {
        count = rows
        isPartial = rows >= partialFrom
        built = isPartial ? [] : Array(0..<rows)
    }

    public static func isPartial(rows: Int) -> Bool { rows >= minimumPartialRows }

    /// 补上 `areas` 附近和 `pinned` 里还没建的行;`trims` 为真时拆掉离每一处都远的行。`pinned`(当前行、跟它重叠的行)
    /// 滚到多远都建着:它们身上装着按时间轴走的动画。
    public mutating func update(areas: [Area], heights: [CGFloat], viewport: CGFloat, pinned: Set<Int>, trims: Bool) -> Change {
        guard isPartial, heights.count == count else { return Change() }
        func rows(_ margin: CGFloat) -> [Range<Int>] {
            areas.filter { $0.tops.count == count }.map {
                Self.rows(tops: $0.tops, heights: heights, from: $0.scroll - margin * viewport, to: $0.scroll + (1 + margin) * viewport)
            }
        }
        var wanted = pinned.filter { (0..<count).contains($0) }
        for r in rows(Self.buildMargin) { wanted.formUnion(r) }
        var change = Change()
        let current = Set(built)
        change.build = wanted.subtracting(current).sorted()
        if trims {
            let kept = rows(Self.keepMargin)
            change.drop = built.filter { i in !wanted.contains(i) && !kept.contains { $0.contains(i) } }
        }
        if !change.isEmpty { built = current.union(change.build).subtracting(change.drop).sorted() }
        return change
    }

    /// 跟 `from..<to` 这一段有交叠的行。各行从上往下排、互不重叠。
    static func rows(tops: [CGFloat], heights: [CGFloat], from: CGFloat, to: CGFloat) -> Range<Int> {
        let first = firstIndex(tops.count) { tops[$0] + heights[$0] > from }
        let end = firstIndex(tops.count) { tops[$0] >= to }
        return first..<max(first, end)
    }

    /// `y` 落在哪一行里;落在行与行之间的空当、上下留白里时为 nil。
    public static func row(at y: CGFloat, tops: [CGFloat], heights: [CGFloat]) -> Int? {
        let i = firstIndex(min(tops.count, heights.count)) { tops[$0] + heights[$0] > y }
        return i < min(tops.count, heights.count) && y >= tops[i] ? i : nil
    }

    /// 二分:`matches` 从某一位起恒为真,返回那一位;全不满足时返回 `count`。
    private static func firstIndex(_ count: Int, _ matches: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if matches(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
