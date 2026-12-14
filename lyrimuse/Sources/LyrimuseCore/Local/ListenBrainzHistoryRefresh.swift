import Foundation

/// 收听历史跟上服务端早于尾段窗口的变化:补交本机记录后把补交的那一段重扫一遍(`RangeCollector` + `mergeRescan`),
/// 服务端 `listen-count` 持续比本机多出一大截时后台重建一次(`RebuildWatch`)。纯值,发请求和落盘在 App(`ListenBrainzHistorySync`)。
/// 见 12 章决策 155。
extension ListenBrainzHistory {
    /// 区间重扫最多翻几页。
    public static let rangeMaxPages = 50

    /// 往回翻 `[from, to]` 这一段:第一页 `max_ts = to + 1`(不含等号),之后从这一页最早那一秒加一接着取,同一条只收一次;
    /// 一整页都是收过的同一秒时跳过这一秒。翻到比 `from` 早的、或不满一页就停,最多 `rangeMaxPages` 页。
    public struct RangeCollector: Equatable, Sendable {
        public let from: Int64
        public let to: Int64
        public private(set) var nextMaxTs: Int64
        public private(set) var listens: [ListenBrainzReadAPI.Listen] = []
        public private(set) var pages = 0
        public private(set) var truncated = false
        private var seen: Set<String> = []

        public init(from: Int64, to: Int64) {
            self.from = from
            self.to = to
            nextMaxTs = to + 1
        }

        /// 交一页,返回下一页的 `max_ts`;nil = 取完了。
        public mutating func add(_ page: [ListenBrainzReadAPI.Listen], requested: Int) -> Int64? {
            pages += 1
            var oldest: Int64?
            var added = 0
            for l in page {
                guard let ts = l.listenedAt, let id = ListenBrainzHistory.identity(l) else { continue }
                oldest = min(oldest ?? ts, ts)
                guard ts >= from, ts <= to, seen.insert(id).inserted else { continue }
                listens.append(l)
                added += 1
            }
            guard page.count >= requested, let oldest, oldest >= from else { return nil }
            guard pages < ListenBrainzHistory.rangeMaxPages else {
                truncated = true
                return nil
            }
            nextMaxTs = added == 0 ? oldest : oldest + 1
            return nextMaxTs
        }
    }

    private struct RescanKey: Hashable {
        let artist: String
        let title: String
        let ts: Int64
    }

    /// 待重扫的区间里加一段:相交或首尾相接的并起来,不相连的分开放(按 from 升序)。并成一个大区间的话,中间隔着几万条时
    /// 重扫翻到页数上限就截断,较早那一段一页都扫不到。
    public static func addRescanRange(_ ranges: [ClosedRange<Int64>], _ r: ClosedRange<Int64>) -> [ClosedRange<Int64>] {
        var lo = r.lowerBound, hi = r.upperBound
        var out: [ClosedRange<Int64>] = []
        for x in ranges {
            if x.upperBound + 1 < lo || x.lowerBound > hi + 1 {
                out.append(x)
            } else {
                lo = min(lo, x.lowerBound)
                hi = max(hi, x.upperBound)
            }
        }
        out.append(lo...hi)
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// 重扫到的一段并进定账:同一写法、同一时刻,服务端比定账里多几次就补几次,所以重复并同一段不会多算。只并 `settledThrough`
    /// 及以前的(之后的归尾段);`excluding` 里的(本机已删、服务端整点才删)不记。定账只有次数(没有逐条、对不了时刻)时不动。
    public static func mergeRescan(settled: Aggregate, settledThrough: Int64, listens: [ListenBrainzReadAPI.Listen],
                                   excluding: Set<String> = [], calendar: Calendar) -> (settled: Aggregate, added: Int) {
        guard settled.hasPlays else { return (settled, 0) }
        var server: [RescanKey: (n: Int, album: String?)] = [:]
        var order: [RescanKey] = []
        var seen = Set<String>()
        for l in listens {
            guard let ts = l.listenedAt, ts <= settledThrough, let id = identity(l), !excluding.contains(id),
                  seen.insert(id).inserted else { continue }
            let a = l.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = l.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !a.isEmpty, !t.isEmpty else { continue }
            let k = RescanKey(artist: a, title: t, ts: ts)
            if let cur = server[k] {
                server[k] = (cur.n + 1, cur.album)
            } else {
                server[k] = (1, l.album)
                order.append(k)
            }
        }
        var out = settled
        var added = 0
        for k in order {
            guard let s = server[k] else { continue }
            let have = settled.form(artist: k.artist, title: k.title)?.plays?.filter { $0.t == k.ts }.count ?? 0
            guard s.n > have else { continue }
            for _ in 0..<(s.n - have) {
                out.add(ts: k.ts, artist: k.artist, title: k.title, album: s.album, calendar: calendar)
                added += 1
            }
        }
        return (out, added)
    }

    /// 服务端比本机多出一大截时后台重建:网站上导入的历史、别的客户端补交的旧收听都早于尾段窗口,尾段数不到。
    /// `listen-count` 会落后(只会比本机少),所以只判「多出一大截」:差额(扣掉还在挡着的删除和上次重建后剩下的差)
    /// 不小于 `threshold`,并且隔至少 `confirmAfter` 两次都这样,距上一次自动重建又过了 `minInterval`,才建。键名落盘,别改。
    public struct RebuildWatch: Codable, Equatable, Sendable {
        /// 第一次看到多出一大截的时刻(秒);中间有一次没多出就清掉。
        public var overSince: Int64?
        /// 上一次自动重建开始的时刻(秒),成没成都算。
        public var lastStartedAt: Int64?
        /// 上一次自动重建建成后服务端仍比本机多的数(导出里本来就没有的那部分),之后算差额先扣掉它;负数按 0。
        public var residual: Int?
        /// 触发上一次自动重建时服务端的数。建成后、剩下的差还没记(`settleResidual`)时留着,记完清掉。
        public var triggerServerCount: Int?
        /// 自动重建开始了、还没建完(进程重启后接着建,断点里的导出任务接着等,不另建)。
        public var running: Bool?

        /// 差额至少这么多才算一大截(本机汇总的 2% 更大时取 2%)。
        public static let minExcess = 200
        public static let excessPercent = 2
        /// 两次观测至少隔这么久。
        public static let confirmAfter: Int64 = 3600
        /// 两次自动重建至少隔这么久(ListenBrainz 每次导出完给用户发一封邮件)。
        public static let minInterval: Int64 = 86_400

        public init() {}

        public static func threshold(localCount: Int) -> Int {
            max(minExcess, (max(0, localCount) * excessPercent + 99) / 100)
        }

        /// 服务端比本机多出的数:`heldDeletes` 是本机删掉、服务端整点才删的,`listen-count` 里还算着它们。
        public func excess(serverCount: Int, localCount: Int, heldDeletes: Int) -> Int {
            serverCount - heldDeletes - localCount - max(0, residual ?? 0)
        }

        /// 交一次观测,返回真 = 现在该开始自动重建(调用方接着调 `started`)。
        public mutating func observe(serverCount: Int, localCount: Int, heldDeletes: Int, now: Int64,
                                     confirmAfter: Int64 = Self.confirmAfter, minInterval: Int64 = Self.minInterval) -> Bool {
            guard running != true, !residualPending else { return false }
            guard excess(serverCount: serverCount, localCount: localCount, heldDeletes: heldDeletes)
                    >= Self.threshold(localCount: localCount) else {
                overSince = nil
                return false
            }
            guard let since = overSince else {
                overSince = now
                return false
            }
            guard now - since >= confirmAfter else { return false }
            if let last = lastStartedAt, now - last < minInterval { return false }
            return true
        }

        public mutating func started(now: Int64, serverCount: Int) {
            lastStartedAt = now
            triggerServerCount = serverCount
            overSince = nil
            running = true
        }

        /// 建成了、剩下的差还要等建成后第一次尾段重数完才记(建成那一刻尾段是空的,本机条数还不全)。
        public var residualPending: Bool { running != true && triggerServerCount != nil }

        /// 自动重建结束。建成时留着 `triggerServerCount` 等 `settleResidual`;没建成时差不动,`lastStartedAt` 照样挡着,
        /// `minInterval` 之内不再试。
        public mutating func finished(succeeded: Bool) {
            running = nil
            if !succeeded { triggerServerCount = nil }
        }

        /// 建成后第一次尾段重数完:按那时本机的总条数记下剩下的差(导出里本来就没有的那部分)。
        public mutating func settleResidual(localCount: Int, heldDeletes: Int) {
            guard residualPending, let server = triggerServerCount else { return }
            residual = max(0, server - heldDeletes - localCount)
            triggerServerCount = nil
        }
    }
}
