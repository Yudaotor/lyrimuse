import Foundation

/// 收听同步(引擎 `sync-listens`,listensync.go)的方向。rawValue 是子命令 `-dir` 的值。ListenBrainz 页「规则」段「从 Last.fm 同步」
/// 是 `lastfmToListenBrainz`,Last.fm 页「规则」段「从 ListenBrainz 同步」是 `listenBrainzToLastfm`。见 12 章决策 160。
public enum ListenSyncDirection: String, CaseIterable, Sendable {
    case lastfmToListenBrainz = "lfm2lb"
    case listenBrainzToLastfm = "lb2lfm"

    /// 往 Last.fm 写:写进去的删不掉,真跑前要确认。
    public var writesLastfm: Bool { self == .listenBrainzToLastfm }
}

/// 引擎报的「这个方向此刻不能跑」(`listenSyncOutcome.blocked`)。后两种只有自动同步报。
public enum ListenSyncBlock: String, Sendable {
    case notConnected = "not_connected"
    case listenBrainzImportsLastfm = "lb_lastfm_import"
    case lastfmReadNeedsPro = "lastfm_read_rejected"
    case servicesUnknown = "lb_services_unknown"
    case noSources = "no_sources"
}

/// 台账(`lyrimuse-listen-sync.json`,引擎 listensync.go)里某个方向最近一轮自动同步(`listenSyncAutoRun`),含没跑成的:`blocked` 是停手
/// 原因,`error` 是中断原因。
public struct ListenSyncAutoRun: Decodable, Equatable, Sendable {
    public var at: Int64
    public var sent: Int
    public var accepted: Int
    public var rejected: Int
    public var unknown: Int
    public var blocked: String?
    public var error: String?
    /// 最近一轮把窗口看完了的时刻(停手、中断的那一轮沿用上一轮的),引擎拿它定下一轮从哪看起;早先的台账没有,为 0。
    public var covered: Int64

    public init(at: Int64, sent: Int = 0, accepted: Int = 0, rejected: Int = 0, unknown: Int = 0, blocked: String? = nil, error: String? = nil,
                covered: Int64 = 0) {
        self.at = at
        self.sent = sent
        self.accepted = accepted
        self.rejected = rejected
        self.unknown = unknown
        self.blocked = blocked
        self.error = error
        self.covered = covered
    }

    private enum CodingKeys: String, CodingKey {
        case at
        case sent
        case accepted
        case rejected
        case unknown
        case blocked
        case error
        case covered
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decodeIfPresent(Int64.self, forKey: .at) ?? 0
        sent = try c.decodeIfPresent(Int.self, forKey: .sent) ?? 0
        accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
        rejected = try c.decodeIfPresent(Int.self, forKey: .rejected) ?? 0
        unknown = try c.decodeIfPresent(Int.self, forKey: .unknown) ?? 0
        blocked = try c.decodeIfPresent(String.self, forKey: .blocked)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        covered = try c.decodeIfPresent(Int64.self, forKey: .covered) ?? 0
    }
}

/// 台账里某个方向最近一次真跑(手动或自动,引擎 `listenSyncRun`),自动同步的节流也算它。
public struct ListenSyncLastRun: Decodable, Equatable, Sendable {
    public var at: Int64
    public var sent: Int
    public var accepted: Int
    public var error: String?

    public init(at: Int64, sent: Int = 0, accepted: Int = 0, error: String? = nil) {
        self.at = at
        self.sent = sent
        self.accepted = accepted
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case at
        case sent
        case accepted
        case error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decodeIfPresent(Int64.self, forKey: .at) ?? 0
        sent = try c.decodeIfPresent(Int.self, forKey: .sent) ?? 0
        accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// 台账里 App 要看的两样(条目本身不解):每个方向最近一轮自动同步、最近一次真跑。键是方向的 rawValue。
public struct ListenSyncLedgerSummary: Decodable, Equatable, Sendable {
    public static let fileName = "lyrimuse-listen-sync.json"
    /// 子命令对着本机假服务器时写的那份。
    public static let debugFileName = "lyrimuse-listen-sync-debug.json"

    public var auto: [String: ListenSyncAutoRun]
    public var runs: [String: ListenSyncLastRun]

    public init(auto: [String: ListenSyncAutoRun] = [:], runs: [String: ListenSyncLastRun] = [:]) {
        self.auto = auto
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey {
        case auto
        case runs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        auto = try c.decodeIfPresent([String: ListenSyncAutoRun].self, forKey: .auto) ?? [:]
        runs = try c.decodeIfPresent([String: ListenSyncLastRun].self, forKey: .runs) ?? [:]
    }

    /// 文件不在、读不出、格式不对都当空的。
    public static func decode(_ data: Data?) -> ListenSyncLedgerSummary {
        guard let data, let summary = try? JSONDecoder().decode(ListenSyncLedgerSummary.self, from: data) else { return .init() }
        return summary
    }

    /// 这个方向最近一轮(自动或真跑)的时刻,Unix 秒;没有为 0。
    public func lastAttempt(_ direction: ListenSyncDirection) -> Int64 {
        max(auto[direction.rawValue]?.at ?? 0, runs[direction.rawValue]?.at ?? 0)
    }
}

/// 自动同步停下来的原因(那一行写「已暂停：…」,侧栏写「收听同步已暂停：…」)。
public enum ListenSyncAutoProblem: Equatable, Sendable {
    case importing
    case needsPro
    case servicesUnknown
    case noSources
    /// 引擎的中断原因原样(`last.fm unavailable`、`token rejected` 这类短句)。
    case failed(String)
}

/// 「自动同步」那一行此刻的样子。
public enum ListenSyncAutoState: Equatable, Sendable {
    case off
    /// 开着,打开之后还没跑过一轮。
    case waiting
    case synced(at: Int64, accepted: Int)
    case paused(ListenSyncAutoProblem)

    public var problem: ListenSyncAutoProblem? {
        if case let .paused(problem) = self { return problem }
        return nil
    }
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
    /// 往 ListenBrainz 交之前在查匹配条目,这一批要查 `total` 首、查完 `done` 首。
    case lookingUp(done: Int, total: Int)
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

    /// 那一行只写着「加载失败」「无法完成同步」、手里又没有清单时放「重试」。
    public static func offersRetry(_ state: ListenSyncRowState, hasList: Bool) -> Bool {
        switch state {
        case .countFailed, .runFailed: return !hasList
        default: return false
        }
    }

    /// 点「同步」时要不要先弹确认框:往 Last.fm 写一律要,往 ListenBrainz 写不要(那边能删)。
    public static func needsConfirmation(_ direction: ListenSyncDirection) -> Bool {
        direction.writesLastfm
    }

    /// 那一行此刻的样子。判据依次:ListenBrainz 网站开着 Last.fm 导入(监视器查到的,或引擎报的)、Last.fm → ListenBrainz 读不了
    /// Last.fm(App 记的只读结论,或引擎报的)、正在跑(`lookup` = 进度里在查匹配条目那一步的查完几首 / 要查几首)、上一次真跑的结果、
    /// 空跑结果。
    public static func rowState(direction: ListenSyncDirection, websiteImportsLastfm: Bool, lastfmReadsBlocked: Bool,
                                counts: ListenSyncCounts?, countFailed: Bool, running: Bool, progress: (done: Int, total: Int)?,
                                lookup: (done: Int, total: Int)? = nil,
                                lastRun: ListenSyncRunResult?, runFailed: Bool) -> ListenSyncRowState {
        let blocked = counts?.blocked.flatMap(ListenSyncBlock.init(rawValue:))
        if websiteImportsLastfm || blocked == .listenBrainzImportsLastfm { return .importing }
        if direction == .lastfmToListenBrainz, lastfmReadsBlocked || blocked == .lastfmReadNeedsPro { return .needsPro }
        if running {
            guard let progress, progress.total > 0 else { return .running(done: 0, total: 0) }
            if let lookup, lookup.total > 0 { return .lookingUp(done: min(lookup.done, lookup.total), total: lookup.total) }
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
        case .importing, .needsPro, .running, .lookingUp, .counting, .countFailed: return false
        default: break
        }
        guard let counts, counts.blocked == nil else { return false }
        return counts.sourceGrouped ? counts.selected > 0 : counts.eligible > 0
    }

    /// 自动一轮跑完要不要马上重数那一行:那一行数过,且这一轮交了收听、或停手原因跟那一行的空跑结果不同。不重数的话那一行停在
    /// 这一轮之前的结论上(「需要 Last.fm Pro」、还列着刚交掉的收听),跟下面「自动同步」那句对不上(见 12 章决策 162)。
    public static func recountAfterAuto(rowCounted: Bool, rowBlocked: String?, autoAccepted: Int, autoBlocked: String?) -> Bool {
        rowCounted && (autoAccepted > 0 || autoBlocked != rowBlocked)
    }

    /// 自动同步两轮之间至少隔多久(引擎 `listenSyncAutoInterval`,手动真跑也算一轮)。
    public static let autoInterval: TimeInterval = 3600

    /// 自动同步这一轮到没到:开着,距上一轮自动或手动真跑满 `interval`。引擎拿着运行锁会再判一次。
    public static func autoDue(enabledSince: Int64, lastAttempt: Int64, now: Date, interval: TimeInterval = autoInterval) -> Bool {
        guard enabledSince > 0 else { return false }
        return lastAttempt <= 0 || now.timeIntervalSince1970 - Double(lastAttempt) >= interval
    }

    /// 「自动同步」那一行。Last.fm → ListenBrainz 读不了 Last.fm 时(App 记的只读结论)不等引擎跑一轮就写要 Pro;打开之前的那一轮不算。
    public static func autoState(direction: ListenSyncDirection, enabledSince: Int64, run: ListenSyncAutoRun?,
                                 lastfmReadsBlocked: Bool) -> ListenSyncAutoState {
        guard enabledSince > 0 else { return .off }
        if direction == .lastfmToListenBrainz, lastfmReadsBlocked { return .paused(.needsPro) }
        guard let run, run.at >= enabledSince else { return .waiting }
        switch run.blocked.flatMap(ListenSyncBlock.init(rawValue:)) {
        case .listenBrainzImportsLastfm: return .paused(.importing)
        case .lastfmReadNeedsPro: return .paused(.needsPro)
        case .servicesUnknown: return .paused(.servicesUnknown)
        case .noSources: return .paused(.noSources)
        case .notConnected: return .waiting
        case nil: break
        }
        if let error = run.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty { return .paused(.failed(error)) }
        return .synced(at: run.at, accepted: run.accepted)
    }

    /// 打开自动同步时要不要先确认:往 Last.fm 写的那个方向要(写进去的删不掉),关掉、往 ListenBrainz 写都不要。
    public static func autoNeedsConfirmation(_ direction: ListenSyncDirection, turningOn: Bool) -> Bool {
        turningOn && direction.writesLastfm
    }

    /// 开关能不能拨:Last.fm → ListenBrainz 读不了 Last.fm 时打不开(关掉照样能关)。
    public static func autoToggleEnabled(_ direction: ListenSyncDirection, isOn: Bool, lastfmReadsBlocked: Bool) -> Bool {
        isOn || !(direction == .lastfmToListenBrainz && lastfmReadsBlocked)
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
    /// 当作拨了「自动同步」开关(往 Last.fm 打开时弹确认框)。
    case auto(Bool)
    /// 当作在打开自动同步的确认框里点了「开启」/「取消」。
    case confirmAuto(Bool)
    /// 自动同步的间隔改成这么多秒(nil = 回到一小时),只在内存里。
    case autoInterval(Int?)
    /// 马上看一次自动同步到没到点。
    case autoCheck
}
