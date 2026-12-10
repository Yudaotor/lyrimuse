import Foundation

/// 收听同步(引擎 `sync-listens`,listensync.go)的方向。rawValue 是子命令 `-dir` 的值。ListenBrainz 页「规则」段「从 Last.fm 同步」
/// 是 `lastfmToListenBrainz`,Last.fm 页「规则」段「从 ListenBrainz 同步」是 `listenBrainzToLastfm`。见 12 章决策 160。
public enum ListenSyncDirection: String, CaseIterable, Sendable {
    case lastfmToListenBrainz = "lfm2lb"
    case listenBrainzToLastfm = "lb2lfm"

    /// 往 Last.fm 写:写进去的删不掉,真跑前要确认。
    public var writesLastfm: Bool { self == .listenBrainzToLastfm }
}

/// 引擎报的「这个方向此刻不能跑」(`listenSyncOutcome.blocked`)。
public enum ListenSyncBlock: String, Sendable {
    case notConnected = "not_connected"
    case listenBrainzImportsLastfm = "lb_lastfm_import"
    case lastfmReadNeedsPro = "lastfm_read_rejected"
}

/// 空跑数出来的那几样(引擎 `listenSyncOutcome` 的子集)。
public struct ListenSyncCounts: Equatable, Sendable {
    public var blocked: String?
    public var eligible: Int
    public var selected: Int
    public var tooOld: Int
    public var oldest: Int64
    public var newest: Int64
    public var sourceGrouped: Bool
    public var servicesUnknown: Bool

    public init(blocked: String? = nil, eligible: Int = 0, selected: Int = 0, tooOld: Int = 0, oldest: Int64 = 0, newest: Int64 = 0,
                sourceGrouped: Bool = false, servicesUnknown: Bool = false) {
        self.blocked = blocked
        self.eligible = eligible
        self.selected = selected
        self.tooOld = tooOld
        self.oldest = oldest
        self.newest = newest
        self.sourceGrouped = sourceGrouped
        self.servicesUnknown = servicesUnknown
    }
}

/// 真跑一次的结果。
public struct ListenSyncRunResult: Equatable, Sendable {
    public var accepted: Int
    public var rejected: Int
    public var unknown: Int
    public var remaining: Int
    public var aborted: String?

    public init(accepted: Int = 0, rejected: Int = 0, unknown: Int = 0, remaining: Int = 0, aborted: String? = nil) {
        self.accepted = accepted
        self.rejected = rejected
        self.unknown = unknown
        self.remaining = remaining
        self.aborted = aborted
    }
}

/// 「从 X 同步」那一行此刻画哪一种。
public enum ListenSyncRowState: Equatable, Sendable {
    /// ListenBrainz 网站开着 Last.fm 导入:两个方向都停。
    case importing
    /// 读不了 Last.fm(要 Pro):Last.fm → ListenBrainz 停、置灰。
    case needsPro
    case counting
    case countFailed
    case nothing(tooOld: Int)
    case pending(count: Int, oldest: Int64, newest: Int64, tooOld: Int, servicesUnknown: Bool)
    /// ListenBrainz → Last.fm、读不了 Last.fm:按来源勾选,`selected` 是勾了的那几组的条数。
    case grouped(count: Int, selected: Int, tooOld: Int)
    case running(done: Int, total: Int)
    case finished(ListenSyncRunResult)
    case runFailed
}

public enum ListenSyncRules {
    /// 打开「规则」段时,上次空跑距今超过这么久才重数(空跑要联网读两边)。
    public static let recountAfter: TimeInterval = 600

    public static func recountDue(lastCounted: Date?, now: Date) -> Bool {
        guard let lastCounted else { return true }
        return now.timeIntervalSince(lastCounted) >= recountAfter
    }

    /// 点「同步」时要不要先弹确认框:往 Last.fm 写一律要,往 ListenBrainz 写不要(那边能删)。
    public static func needsConfirmation(_ direction: ListenSyncDirection) -> Bool {
        direction.writesLastfm
    }

    /// 那一行此刻的样子。判据依次:ListenBrainz 网站开着 Last.fm 导入(监视器查到的,或引擎报的)、Last.fm → ListenBrainz 读不了
    /// Last.fm(App 记的只读结论,或引擎报的)、正在跑、上一次真跑的结果、空跑结果。
    public static func rowState(direction: ListenSyncDirection, websiteImportsLastfm: Bool, lastfmReadsBlocked: Bool,
                                counts: ListenSyncCounts?, countFailed: Bool, running: Bool, progress: (done: Int, total: Int)?,
                                lastRun: ListenSyncRunResult?, runFailed: Bool) -> ListenSyncRowState {
        let blocked = counts?.blocked.flatMap(ListenSyncBlock.init(rawValue:))
        if websiteImportsLastfm || blocked == .listenBrainzImportsLastfm { return .importing }
        if direction == .lastfmToListenBrainz, lastfmReadsBlocked || blocked == .lastfmReadNeedsPro { return .needsPro }
        if running {
            guard let progress, progress.total > 0 else { return .running(done: 0, total: 0) }
            return .running(done: progress.done, total: progress.total)
        }
        if let lastRun { return .finished(lastRun) }
        if runFailed { return .runFailed }
        guard let counts else { return countFailed ? .countFailed : .counting }
        if counts.sourceGrouped, counts.eligible > 0 {
            return .grouped(count: counts.eligible, selected: counts.selected, tooOld: counts.tooOld)
        }
        guard counts.eligible > 0 else { return .nothing(tooOld: counts.tooOld) }
        return .pending(count: counts.eligible, oldest: counts.oldest, newest: counts.newest, tooOld: counts.tooOld,
                        servicesUnknown: counts.servicesUnknown)
    }

    /// 「同步」能不能点:有只在对面的收听(按来源分组时要勾了至少一组有收听的来源),没在跑,没被挡。
    public static func canSync(_ state: ListenSyncRowState, counts: ListenSyncCounts?) -> Bool {
        switch state {
        case .importing, .needsPro, .running, .counting, .countFailed: return false
        default: break
        }
        guard let counts, counts.blocked == nil else { return false }
        return counts.sourceGrouped ? counts.selected > 0 : counts.eligible > 0
    }

    /// 按来源分组时勾选了的组里一共多少次(勾选在 App 这边改,不重新空跑)。
    public static func selectedCount(sources: [(key: String, count: Int)], selected: Set<String>) -> Int {
        sources.reduce(0) { $0 + (selected.contains($1.key) ? $1.count : 0) }
    }
}

/// `debug/listen-sync` 的动作。
public enum ListenSyncDebugAction: Equatable, Sendable {
    /// 重新空跑数一次。
    case count
    /// 开 / 关「查看…」浮层。
    case list(Bool)
    /// 当作点了「同步」(往 Last.fm 时弹确认框)。
    case sync
    /// 当作在确认框里点了「同步」/「取消」。
    case confirm(Bool)
    /// 勾上 / 取消一个来源。
    case select(source: String, on: Bool)
}
