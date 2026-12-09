import Foundation
import LyrimuseCoreBase

/// 启动时把上次开着的歌词窗口重新开出来:开一次,隔一会儿核对窗口上没上屏,没上屏再开,最多开
/// `checkDelays.count` 次。只管时序和判定,开窗、核对、记日志在 App 侧(`LyricsWindowLaunchRestorer`)。
/// 见 07 章决策 124。
public struct LyricsWindowLaunchRestore: Equatable {
    /// 第一次开窗前从启动等多久。启动太早 `openWindow` 静默无效,同引导那 0.5 秒。
    public static let firstDelay: TimeInterval = 0.5
    /// 第 n 次开窗之后隔多久核对。项数就是最多开几次。
    public static let checkDelays: [TimeInterval] = [1.5, 3, 5, 2]

    /// 核对那一刻的状况。
    public struct Probe: Equatable {
        /// 窗口在屏上(最小化也算)。
        public var onScreen: Bool
        /// 还该开:上次开着的记录还在(这期间用户没自己关窗),App 也没在退出。
        public var stillWanted: Bool

        public init(onScreen: Bool, stillWanted: Bool) {
            self.onScreen = onScreen
            self.stillWanted = stillWanted
        }
    }

    public enum Outcome: Equatable {
        /// 窗口上了屏。`attempts` 是开了几次,0 = 还没开它就已经在屏上。
        case restored(attempts: Int)
        /// 不该再开了:用户关了窗,或 App 在退出。
        case stopped(attempts: Int)
        /// 开满了还没上屏。
        case gaveUp(attempts: Int)
    }

    public enum Step: Equatable {
        /// 开一次窗口,隔 `checkAfter` 秒再来问下一步。
        case open(checkAfter: TimeInterval)
        case finish(Outcome)
    }

    /// 已经开了几次。
    public private(set) var attempts = 0

    public init() {}

    /// 到了核对时刻(第一次是启动后 `firstDelay`)问下一步。窗口在屏上优先于「还该不该开」。
    public mutating func next(_ probe: Probe) -> Step {
        if probe.onScreen { return .finish(.restored(attempts: attempts)) }
        if !probe.stillWanted { return .finish(.stopped(attempts: attempts)) }
        guard attempts < Self.checkDelays.count else { return .finish(.gaveUp(attempts: attempts)) }
        attempts += 1
        return .open(checkAfter: Self.checkDelays[attempts - 1])
    }
}

/// 启动阶段收到的 reopen(`open -g` 冷启动时 LaunchServices 也会发)不走激活 App 的那条开窗路:要重开歌词窗口时
/// 交给启动重开(不激活),启动计划还没定时先压着,定了再说。只管判定,App 侧 `LyricsWindowLaunchRestorer` 接线。
/// 见 07 章决策 227。
public struct LaunchReopenGate: Equatable {
    /// 启动计划没定时压着的 reopen 最多压多久,到点按「不重开」放行,别让启动计划没走到时 reopen 一直没反应。
    public static let holdLimit: TimeInterval = 5

    public enum Phase: Equatable {
        /// 启动计划还没定(SwiftUI 锚点窗口还没挂上)。
        case undecided
        /// 在重开上次开着的歌词窗口,还没核对到上屏。
        case restoring
        /// 启动阶段过了:不重开,或重开已经结束。
        case settled
    }

    public enum Decision: Equatable {
        /// 照常处理。
        case handle
        /// 先压着,等启动计划定了再看。
        case hold
        /// 启动重开会把窗口开出来,这一下不处理。
        case leaveToRestore
    }

    public private(set) var phase: Phase = .undecided
    /// 压着一次 reopen。
    public private(set) var holding = false

    public init() {}

    public mutating func reopen() -> Decision {
        switch phase {
        case .settled: return .handle
        case .restoring: return .leaveToRestore
        case .undecided:
            holding = true
            return .hold
        }
    }

    /// 启动计划定了。返回 true = 压着的那次 reopen 现在照常处理;要重开时压着的丢掉,由启动重开开窗。
    public mutating func planned(restoring: Bool) -> Bool {
        guard phase == .undecided else { return false }
        phase = restoring ? .restoring : .settled
        return takeHeld(unless: restoring)
    }

    /// 启动重开结束(上屏、用户关了窗、App 在退出、开满了)。
    public mutating func restoreFinished() {
        if phase == .restoring { phase = .settled }
    }

    /// 压满 `holdLimit` 启动计划还没定:按不重开放行。返回 true = 压着的那次现在照常处理。
    public mutating func holdExpired() -> Bool {
        guard phase == .undecided else { return false }
        phase = .settled
        return takeHeld(unless: false)
    }

    private mutating func takeHeld(unless dropped: Bool) -> Bool {
        defer { holding = false }
        return holding && !dropped
    }
}
