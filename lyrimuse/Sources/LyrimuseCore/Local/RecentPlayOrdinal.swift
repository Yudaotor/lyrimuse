import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 「最近记录里这一行是这首歌的第几次听」的换算。从 LastfmStatsSection 的
/// private `recentRows` **下沉**到 Core —— 停播页的「最近听过」是第二个消费方。
///
/// 为什么必须共享、不能各写一份:这段里有**两把不同的尺子**,抄错任何一处都会显示错次数 ——
/// 取总数用调用方注入的 `playCountKey`(表就是按它建的),而「比这一行更新的同曲收听」必须按
/// `PlayCountFold.familyKey` 的**折叠族**数(表里存的是整族合并后的总数)。抄错的表现是
/// 「第 15 次听下面紧跟第 21 次听」正是两把尺子不一致造出来的:同一首歌的两种写法是两个不同的
/// playCountKey,跨写法的更新收听一次都减不掉,于是同页两行显示同一个 N。第二个消费方一出现,
/// 复制这段就等于把那个 bug 的成因复制一份,所以这里落成一份实现 + selftest 钉住。
///
/// 算法:服务给的是**当前总数**(userplaycount,已含最近这一次),不是「那一刻是第几次」。
/// 换算 = 当前总数 − 比这一行更新的同族收听次数。列表按时间倒序,所以比某一行更新的同族收听
/// 必然也落在这个窗口里 —— 这个减法**窗口内精确**、不需要额外请求。翻到第 2 页起要把前几页的行一起给
/// (`preceding`),给不齐就不显示。
///
/// 整段**一次线性扫描**算完,不要写成「每行现算」:那样每行都要重跑一遍全表 filter、
/// 还要对它前面所有行重建归一化键,20 行就是 21 次数组分配 + 210 次字符串归一化,而这段跑在
/// SwiftUI body 的同步路径上(性能审阅坐实)。
public enum RecentPlayOrdinal {
    /// - Parameters:
    ///   - rows: 按时间**倒序**(最新在前)的行,只需要 歌手 / 歌名 两个字段。
    ///     正在播放那条**不要传进来**:它还没被 scrobble、不在 userplaycount 里(实时行自己 +1)。
    ///   - totals: 折叠族合并后的总收听数,键由 `playCountKey` 给出。
    ///   - playCountKey: 取 `totals` 用的键函数,由调用方注入 —— 保证跟建表时是**同一把尺子**。
    ///   - preceding: 比 `rows` 更新的所有已完成收听(最近记录里这一页之前的各页,同样倒序)。第 1 页是空数组;
    ///     第 2 页起调用方拼不齐前面几页时传 nil —— 这时前几页里更新的同曲收听减不掉,算出来的数会偏大,
    ///     一律返回 nil。只传当前这一页当成第 1 页算,就是「第 2 页最新那行也显示第 21 次」。
    /// - Returns: 与 `rows` 等长。查不到总数、或竞态(刚多了一次收听、总数还没重取)导致
    ///   算出 ≤ 0 的位置一律 nil ——**宁可不显示,也不显示错的**。
    public static func ordinals(
        rows: [(artist: String, title: String)],
        totals: [String: Int],
        playCountKey: (String, String) -> String,
        preceding: [(artist: String, title: String)]? = []
    ) -> [Int?] {
        ordinals(rows: rows, rowTotals: rows.map { totals[playCountKey($0.artist, $0.title)] }, preceding: preceding)
    }

    /// 同上,每行的总数由调用方先查好(`rowTotals` 与 `rows` 等长,查不到为 nil)。
    public static func ordinals(
        rows: [(artist: String, title: String)],
        rowTotals: [Int?],
        preceding: [(artist: String, title: String)]? = []
    ) -> [Int?] {
        guard let preceding else { return rows.map { _ in nil } }
        var newerSame: [String: Int] = [:]
        for row in preceding {
            newerSame[PlayCountFold.familyKey(artist: row.artist, title: row.title), default: 0] += 1
        }
        return rows.enumerated().map { i, row in
            let familyKey = PlayCountFold.familyKey(artist: row.artist, title: row.title)
            let newer = newerSame[familyKey, default: 0]
            newerSame[familyKey] = newer + 1
            guard i < rowTotals.count, let total = rowTotals[i] else { return nil }
            let n = total - newer
            return n > 0 ? n : nil
        }
    }
}

/// 「最近记录」里**连续**听同一首歌的几行折成一组(单曲循环时一屏全是同一首)。
///
/// 「同一首」用的是跟次数换算同一把尺子 `PlayCountFold.familyKey`:同一首歌的两种写法
/// (繁简 / 中英署名)在次数上是连着数的(第 5 次、第 6 次),折叠时也必须当成同一首,
/// 否则会出现「上一组第 1–5 次、紧挨着的下一组第 6–7 次」这种一眼就是同一首歌的两组。
public enum RecentRepeatRuns {
    /// - Parameter rows: 按时间倒序、实际要显示的行(调用方已剔除不显示的行)。
    /// - Returns: 覆盖全部下标的连续区间,顺序不变;长度 1 的区间就是不折叠的单行。
    public static func runs(rows: [(artist: String, title: String)]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        var currentKey: String?
        for (i, row) in rows.enumerated() {
            let key = PlayCountFold.familyKey(artist: row.artist, title: row.title)
            if key != currentKey {
                if i > start { out.append(start..<i) }
                start = i
                currentKey = key
            }
        }
        if rows.count > start { out.append(start..<rows.count) }
        return out
    }
}

/// 最近记录一页的「第几次听」和连播分组,输入没变就直接给上次的结果。设置页 Last.fm 统计区每次重画都要这两样,
/// 现算的话整页(翻到后面的页还连前几页)每行都要过一遍 `familyKey`。
///
/// 输入是每行的歌手 / 歌名、每行查好的总数、前几页的行、哪几行不显示(被实时行吸收的那一行),再加 `PlayCountFold.aliasRevision`:
/// 别名表换了 `familyKey` 跟着变,号一变就重算。结果跟直接调 `RecentPlayOrdinal.ordinals` 加 `RecentRepeatRuns.runs` 逐条一样
/// (lastfm 组钉着)。只在主线程用,不加锁。见 12 章决策 105。
public final class RecentListMemo {
    public struct Row: Equatable, Sendable {
        public let artist: String
        public let title: String

        public init(artist: String, title: String) {
            self.artist = artist
            self.title = title
        }
    }

    public struct Result: Equatable, Sendable {
        /// 跟输入的行等长:每行是第几次听,不显示为 nil。
        public let counts: [Int?]
        /// 要显示的行在输入里的下标(去掉 `hidden` 的)。
        public let shown: [Int]
        /// 在 `shown` 上的连播分组(下标指 `shown` 的位置)。
        public let runs: [Range<Int>]

        /// 按连播分好的组,每组是输入里的下标,组里最新那一行在前。两个详情页的最近记录都按它画:组头取第一个下标,
        /// 展开后的明细取其余几个,次数各取 `counts` 里自己那一格。
        public var groups: [[Int]] { runs.map { Array(shown[$0]) } }
    }

    private struct Input: Equatable {
        let rows: [Row]
        let rowTotals: [Int?]
        let preceding: [Row]?
        let hidden: [Bool]
        let aliasRevision: Int
    }

    private var last: (input: Input, result: Result)?
    /// 真算过几次(单测读)。
    public private(set) var computeCount = 0

    public init() {}

    /// - Parameters:
    ///   - rows: 按时间倒序的已完成收听(同 `RecentPlayOrdinal.ordinals` 的 `rows`)。
    ///   - rowTotals: 每行查好的总数。
    ///   - preceding: 同 `RecentPlayOrdinal.ordinals` 的 `preceding`。
    ///   - hidden: 跟 `rows` 等长,不显示的行为真;只影响分组,不影响次数。
    public func result(rows: [Row], rowTotals: [Int?], preceding: [Row]?, hidden: [Bool]) -> Result {
        let input = Input(rows: rows, rowTotals: rowTotals, preceding: preceding, hidden: hidden,
                          aliasRevision: PlayCountFold.aliasRevision)
        if let last, last.input == input { return last.result }
        let result = Self.compute(rows: rows, rowTotals: rowTotals, preceding: preceding, hidden: hidden)
        computeCount += 1
        last = (input, result)
        return result
    }

    /// 不记结果、直接算(单测拿它跟记住的那份比)。
    public static func compute(rows: [Row], rowTotals: [Int?], preceding: [Row]?, hidden: [Bool]) -> Result {
        let pairs = rows.map { (artist: $0.artist, title: $0.title) }
        let counts = RecentPlayOrdinal.ordinals(rows: pairs, rowTotals: rowTotals,
                                                preceding: preceding?.map { (artist: $0.artist, title: $0.title) })
        let shown = rows.indices.filter { !(hidden.indices.contains($0) && hidden[$0]) }
        let runs = RecentRepeatRuns.runs(rows: shown.map { pairs[$0] })
        return Result(counts: counts, shown: shown, runs: runs)
    }
}

/// 最近记录「正在播放」那一行跟本机这首的关系,ListenBrainz 页那一行用(Last.fm 页的实时行 `LiveScrobbleRow` 是同一套判据)。
/// 标题比对忽略大小写和首尾空白,歌手不参与(合唱串会被改写)。
public enum RecentLivePlay {
    public enum Kind: String, Sendable {
        /// 本机正在放的就是这一首。
        case local
        /// 别的设备在放。
        case remote
        /// 本机停在这一首(暂停、在放广告):服务端那条是本机刚才留下的,不显示。
        case staleLocal
    }

    public static func sameTitle(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// `localTitle` 是本机播放器当前这首(没有时空串),`localPlaying` 是它此刻在放、不是广告。
    public static func kind(rowTitle: String, localTitle: String, localPlaying: Bool) -> Kind {
        guard !localTitle.isEmpty, sameTitle(rowTitle, localTitle) else { return .remote }
        return localPlaying ? .local : .staleLocal
    }

    /// 第一页最新那条已完成的收听是不是本机这一次(长歌放到一半已经交了):标题相同、时刻跟本次开播差在 120 秒内
    /// (同 `PlayCountRecency.currentPlayIsScrobbled`)。是的话那一行由「正在播放」那一行代表,不另显示。
    public static func absorbs(rowTitle: String, rowDate: Date?, localTitle: String, playStart: Date?) -> Bool {
        guard !localTitle.isEmpty, sameTitle(rowTitle, localTitle) else { return false }
        return PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: rowDate, playStart: playStart)
    }
}
