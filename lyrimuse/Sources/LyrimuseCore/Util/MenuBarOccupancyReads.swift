import Foundation

/// 菜单栏两侧占用(`MenuBarOccupancy`)什么时候读:哪一方此刻要读什么,App 打开 / 退出、切换前台、菜单栏变样之后隔多久读一轮。
/// 读一轮要经辅助功能挨个问别的 App,所以没人看(锁屏、熄屏)、画面不会变(暂停)时不读。见 06 章决策 135。
public enum MenuBarOccupancyReads {
    /// 一方此刻要读什么。不要读时是 nil。状态栏图标总是要的。
    public struct Need: Equatable, Sendable {
        /// 也要前台 App 菜单的位置(切换前台时跟着读)。
        public var frontMenus: Bool
        /// 除了有变化时读,还要定时复查。
        public var polls: Bool

        public init(frontMenus: Bool, polls: Bool) {
            self.frontMenus = frontMenus
            self.polls = polls
        }
    }

    /// 「菜单栏正中」那一方。`wanted`:有屏要放,有词要显示或还摆着。它的窗口会盖住别家图标,放歌时定时复查;
    /// 暂停时歌词停着,只在有变化时读。
    public static func center(wanted: Bool, screensHidden: Bool, isPlaying: Bool) -> Need? {
        guard wanted, !screensHidden else { return nil }
        return Need(frontMenus: true, polls: isPlaying)
    }

    /// 「图标旁」那一方。`adjusted`:收窄过或只留图标;`judging`:正判着藏没藏,暂停时也要读,判完就停。
    /// 前台 App 的菜单只在没有刘海的屏上当界线(`MenuBarStatusItemFit.fittingLength`),每块屏都有刘海时不读。
    public static func neighbors(lyricsWanted: Bool, adjusted: Bool, judging: Bool, screensHidden: Bool,
                                 isPlaying: Bool, hasUnnotchedScreen: @autoclosure () -> Bool) -> Need? {
        guard lyricsWanted, !screensHidden, judging || (adjusted && isPlaying) else { return nil }
        return Need(frontMenus: hasUnnotchedScreen(), polls: false)
    }

    /// 几方合起来要读什么;一方都不要时 nil。
    public static func combined(_ needs: some Sequence<Need>) -> Need? {
        needs.reduce(nil) { sum, need in
            Need(frontMenus: need.frontMenus || sum?.frontMenus == true, polls: need.polls || sum?.polls == true)
        }
    }

    /// 几方要的东西变了、又一直开着:要不要补一轮。多了一方、开始要前台菜单、恢复定时复查时,手上的读数可能是早先的。
    public static func needsCatchUp(clientJoined: Bool, from old: Need, to new: Need) -> Bool {
        clientJoined || (new.polls && !old.polls) || (new.frontMenus && !old.frontMenus)
    }

    /// 有变化时读的那一轮要不要全量:首轮还没读成,或离上一次全量满 `fullRoundSecs`。已经有一轮全量在跑就不用。
    public static func fullRoundDue(firstDone: Bool, inFlight: Bool, sinceLastFull: TimeInterval) -> Bool {
        !inFlight && (!firstDone || sinceLastFull >= fullRoundSecs)
    }

    public static let fullRoundSecs: TimeInterval = 300

    /// 前台菜单有项、却没有一项有宽度:还没排版(App 没到过前台),或菜单栏上摆的不是它的菜单(只有菜单栏图标的 App)。
    /// 当成「左边没有菜单」会盖住此刻菜单栏上那一份。一项都没有是真没有菜单,不算。见 06 章决策 142。
    public static func menusNotLaidOut(_ frames: [CGRect]) -> Bool {
        !frames.isEmpty && !frames.contains { $0.width > 0 }
    }

    /// 前台菜单读到没排版的结果后隔多久重读、读几次。读成一次、换了一家、`clear()` 之后重新数;
    /// 次数用完就停,等下一次切换前台或定时复查。计时器归调用方。
    public struct MenuRetries: Sendable {
        public static let delays: [TimeInterval] = [0.3, 1, 3]

        public enum Outcome: Equatable, Sendable {
            case adopt
            /// 当作没读成,沿用上一次的读数;`retryAfter` 不是 nil 时隔这么久再读一次。
            case keep(retryAfter: TimeInterval?)
        }

        private var pid: Int32?
        private var waiting = false
        /// 这一家已经排过几次重读。
        public private(set) var used = 0

        public init() {}

        /// 读回来一次。屏幕看不见时不排重读。
        public mutating func note(_ frames: [CGRect], of pid: Int32, screensHidden: Bool) -> Outcome {
            if self.pid != pid { clear() }
            guard MenuBarOccupancyReads.menusNotLaidOut(frames) else {
                clear()
                return .adopt
            }
            self.pid = pid
            guard !waiting, !screensHidden, used < Self.delays.count else { return .keep(retryAfter: nil) }
            waiting = true
            used += 1
            return .keep(retryAfter: Self.delays[used - 1])
        }

        /// 排着的那一次到点了:还要不要读。
        public mutating func due(for pid: Int32, screensHidden: Bool) -> Bool {
            guard waiting else { return false }
            waiting = false
            return self.pid == pid && !screensHidden
        }

        public mutating func clear() { self = MenuRetries() }
    }

    public enum Event: Equatable, Sendable {
        case launched(Int32)
        case quit
        case activated
        /// 屏幕排列变了、自己那一格重建了、要补一轮。
        case barChanged
    }

    /// 变化之后隔多久读。App 的状态栏图标在它起来之后才建,早晚各问一次。
    public enum Stage: CaseIterable, Sendable {
        case settled
        case launchEarly
        case launchLate

        public var delay: TimeInterval {
            switch self {
            case .settled: return 0.6
            case .launchEarly: return 2
            case .launchLate: return 6
            }
        }
    }

    /// 一轮读什么。`pids` 是已知有图标的那几家之外还要问的。
    public struct Round: Equatable, Sendable {
        public var statusItems = false
        public var frontMenus = false
        public var pids: Set<Int32> = []

        public init(statusItems: Bool = false, frontMenus: Bool = false, pids: Set<Int32> = []) {
            self.statusItems = statusItems
            self.frontMenus = frontMenus
            self.pids = pids
        }
    }

    /// 排着的几轮。同一档里连着来的通知并成一轮、往后推,最多比头一次晚 `maxSlip`。时刻由调用方给,计时器也归调用方。
    public struct Schedule: Sendable {
        public static let maxSlip: TimeInterval = 2

        private struct Pending: Sendable {
            var latest: TimeInterval
            var round: Round
        }

        private var pending: [Stage: Pending] = [:]

        public init() {}

        /// 记下一次变化。返回要(重新)定到什么时刻的几档,以及要不要当场先读一次前台菜单。
        public mutating func note(_ event: Event, need: Need, now: TimeInterval) -> (due: [Stage: TimeInterval], menusNow: Bool) {
            switch event {
            case .launched(let pid):
                let round = Round(statusItems: true, pids: [pid])
                return ([.launchEarly: add(round, to: .launchEarly, now: now),
                         .launchLate: add(round, to: .launchLate, now: now)], false)
            case .quit:
                return ([.settled: add(Round(statusItems: true), to: .settled, now: now)], false)
            case .barChanged:
                return ([.settled: add(Round(statusItems: true, frontMenus: need.frontMenus), to: .settled, now: now)], false)
            case .activated:
                guard need.frontMenus else { return ([:], false) }
                // 菜单常在激活后才换好:当场读一次,停稳再读一次。连着切换时中间几次只等停稳那一次。
                let menusNow = pending[.settled]?.round.frontMenus != true
                return ([.settled: add(Round(statusItems: !need.polls, frontMenus: true), to: .settled, now: now)], menusNow)
            }
        }

        /// 这一档到点了:取走攒下的那一轮。
        public mutating func take(_ stage: Stage) -> Round? {
            pending.removeValue(forKey: stage)?.round
        }

        public mutating func clear() { pending = [:] }

        private mutating func add(_ round: Round, to stage: Stage, now: TimeInterval) -> TimeInterval {
            var entry = pending[stage] ?? Pending(latest: now + stage.delay + Self.maxSlip, round: Round())
            entry.round.statusItems = entry.round.statusItems || round.statusItems
            entry.round.frontMenus = entry.round.frontMenus || round.frontMenus
            entry.round.pids.formUnion(round.pids)
            pending[stage] = entry
            return min(now + stage.delay, entry.latest)
        }
    }
}
