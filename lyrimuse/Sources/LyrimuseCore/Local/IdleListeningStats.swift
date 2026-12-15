import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 停播页「收听总览」那三个参照数字的派生算术。
///
/// 为什么落在 Core 而不是写在 View 里:按本项目纪律,几何/算术进 Core 纯函数 + selftest 钉住。
/// 现存的迷你热力图把周锚算术写在 View 里、没有任何回归保护,这里不重复那个做法。
///
/// 数据源统一是 `LastfmStatsService.dailyCounts`(天粒度桶,键 "yyyy-MM-dd" 本地时区)。
/// 那份桶**只存非零天**(实测 316 个键、没有一个 0 值),所以 `dailyCounts.count` 就是
/// 「有记录多少天」,而某一天查不到 = 那天没听,不是数据缺失。
public enum IdleListeningStats {
    /// 最近 `days` 天(含 `today`)每天的收听数,按时间**正序**返回,缺的天补 0。
    ///
    /// dayKey 由调用方注入 —— 键的格式/时区必须跟建桶时**同一个** formatter,
    /// 在 Core 里另起一个 DateFormatter 就是第二把尺子。
    public static func series(
        dailyCounts: [String: Int], endingAt today: Date, days: Int,
        calendar: Calendar = .current, dayKey: (Date) -> String
    ) -> [Int] {
        guard days > 0 else { return [] }
        let start = calendar.startOfDay(for: today)
        return (0 ..< days).compactMap { i -> Int? in
            guard let d = calendar.date(byAdding: .day, value: i - (days - 1), to: start) else { return nil }
            return dailyCounts[dayKey(d)] ?? 0
        }
    }

    /// `series` 那几天各自是哪一天(同一套对齐口径)。走势图要拿它标出「最高那天是几号」、
    /// 以及悬停时报出具体日期 —— 在 View 里另算一遍日期偏移就是第二把尺子。
    public static func days(
        endingAt today: Date, days: Int, calendar: Calendar = .current
    ) -> [Date] {
        guard days > 0 else { return [] }
        let start = calendar.startOfDay(for: today)
        return (0 ..< days).compactMap {
            calendar.date(byAdding: .day, value: $0 - (days - 1), to: start)
        }
    }

    /// 「近 7 天」的**自然日对齐**口径:今天往回数 7 个自然日的收听总数。
    ///
    /// 存在的理由:界面上那个「近 7 天」数字块,**数值**原来取的是
    /// API 的 `overview.week`(从此刻往回滚动 168 小时),而紧挨着的**百分比**是本地桶按
    /// 自然日算的 —— 两个窗口定义不同,永远对不上。实测这台机器:API 给 781,桶给 669,
    /// 差 112 次(约 17%),用户看到「781 · 近 7 天 · 较上周 -47%」却核对不出来。
    /// 改成两者同源:数值也走这里,跟 `weekOverWeekDelta` 用**同一个窗口、同一份数据**。
    ///
    /// 代价必须知道:这个数会比 Last.fm 网页上的「last 7 days」略低,因为那边是滚动
    /// 168 小时、这边是自然日对齐 —— 不是算错了,是口径不同。宁可要「块内自洽、用户能
    /// 自己核对」,也不要「跟网页对得上但自己跟自己对不上」。
    ///
    /// `todayCount` 同 `weekOverWeekDelta`:桶同步到昨天为止,今天那一格要靠实时值补。
    /// 桶还没同步完时(dailySyncing)调用方应该退回 API 值 —— 那时候桶本身就是残缺的。
    public static func lastSevenDays(
        dailyCounts: [String: Int], today: Date, todayCount: Int? = nil,
        calendar: Calendar = .current, dayKey: (Date) -> String
    ) -> Int {
        var s = series(dailyCounts: dailyCounts, endingAt: today, days: 7,
                       calendar: calendar, dayKey: dayKey)
        if let todayCount, let last = s.indices.last {
            s[last] = todayCount
        }
        return s.reduce(0, +)
    }

    /// 近 7 个自然日的环比:(最近 7 天 − 前一个 7 天) ÷ 前一个 7 天。
    ///
    /// 分母为 0 时返回 nil ——「从 0 涨到 N」没有百分比可言,这时整行该缺席而不是显示 ∞ 或 0%。
    /// 两个窗口都在同一份日桶里算,跟界面上「近 7 天」那个大数字同源(都是 `lastSevenDays` 的自然日口径)。
    ///
    /// `todayCount`:今天那一格的实时值。**桶是同步到昨天为止的**,今天
    /// 的格子通常压根不存在 —— 不传这个参数的话,今天会被当成 0 计进最近 7 天,把环比
    /// 系统性地拉低。走势图早就在补这一格了(`IdleStandbyView.series` 用 `overview.today`
    /// 盖掉最后一根),而这里没补,同一个「今天还没进桶」的问题两处处理方式不一致 ——
    /// 实测这台机器:不补是 -48%,补上是 -47%,差得不多但方向是系统性偏负。
    /// 传 nil = 明确表示"今天的实时值也拿不到",这时维持旧行为(当 0)。
    public static func weekOverWeekDelta(
        dailyCounts: [String: Int], today: Date, todayCount: Int? = nil,
        calendar: Calendar = .current, dayKey: (Date) -> String
    ) -> Double? {
        var s = series(dailyCounts: dailyCounts, endingAt: today, days: 14,
                       calendar: calendar, dayKey: dayKey)
        // 跟走势图同一个补法:只盖最后一格(今天),不动历史 —— 历史那些天桶里是权威的。
        if let todayCount, let last = s.indices.last {
            s[last] = todayCount
        }
        guard s.count == 14 else { return nil }
        let prev = s[0 ..< 7].reduce(0, +)
        let last = s[7 ..< 14].reduce(0, +)
        guard prev > 0 else { return nil }
        return (Double(last) - Double(prev)) / Double(prev)
    }

    /// 「日均 N · 共 M 天」。两个数都只在桶里算,自洽。
    ///
    /// 桶还没同步完时算出来的是**假日均**(只同步了 60 天就会得到一个虚高的值),
    /// 所以调用方必须先用 `dailySyncing` 把这一行挡掉 —— 这里不知道同步状态,不负责这件事。
    public static func dailyAverage(dailyCounts: [String: Int]) -> (average: Int, days: Int)? {
        let days = dailyCounts.count
        guard days > 0 else { return nil }
        let total = dailyCounts.values.reduce(0, +)
        return (Int((Double(total) / Double(days)).rounded()), days)
    }

    /// 「近 7 天」窗口的起点:`lastSevenDays` 数的第一天零点。「你的常听 · 近 7 天」按这个时刻起取收听,跟那个数同一个窗口。
    public static func weekWindowStart(today: Date, calendar: Calendar = .current) -> Date {
        days(endingAt: today, days: 7, calendar: calendar).first ?? calendar.startOfDay(for: today)
    }

    /// 走势图那几天的日均(没听的日子按 0 算进分母)。一次都没听时 nil。跟「累计 · 日均」不同:那个是全部有记录的日子的日均。
    public static func windowAverage(_ series: [Int]) -> Int? {
        let total = series.reduce(0, +)
        guard !series.isEmpty, total > 0 else { return nil }
        return Int((Double(total) / Double(series.count)).rounded())
    }

    /// 「你的常听」取前 `limit` 位。这几位加起来超过「近 7 天」(`weekTotal`)、或「近 7 天」没有数时整行不画,返回空:
    /// 两个数不同源时宁缺不画。次数为 0 的行不要。
    public static func topArtists<T>(_ rows: [T], count: (T) -> Int, weekTotal: Int?, limit: Int = 4) -> [T] {
        guard let weekTotal, limit > 0 else { return [] }
        let top = Array(rows.filter { count($0) > 0 }.prefix(limit))
        guard top.reduce(0, { $0 + count($1) }) <= weekTotal else { return [] }
        return top
    }

    /// 一串收听的署名(原样写法,一条收听一个)数成歌手行:次数多的在前,平手时先出现的(更近的)在前。空白署名不算。
    /// 合并不同写法交给引擎(`top-artists -stdin`),这里不折叠。
    public static func artistTally(_ names: [String]) -> [ListenBrainzStats.Row] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return order.sorted { a, b in
            let ca = counts[a] ?? 0, cb = counts[b] ?? 0
            return ca != cb ? ca > cb : (rank[a] ?? 0) < (rank[b] ?? 0)
        }.map { ListenBrainzStats.Row(name: $0, artist: "", count: counts[$0] ?? 0) }
    }
}
