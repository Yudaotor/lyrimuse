import Foundation
import LyrimuseCoreBase

/// 灵动岛被人展开了几次、其中手指点开几次(每日活动的 `notch_expanded` / `notch_expanded_touch`)。
///
/// 卡片收回去时才算这一次:横扫路过那种展开完当场收回的(`discard`)要去掉,指针被手指带过来的要等按下才知道是手指。
/// 几块屏各有一份灵动岛,共用一个计数:快捷键会让它们一起展开,只算一次。时刻是开机后的秒数。见 14 章决策 406。
public struct NotchExpansionTally: Sendable {
    /// 卡片是被什么撑开的。
    public enum Cause: Equatable, Sendable {
        /// 指针悬停、点按、快捷键、右键编辑。
        case user
        /// 手指点开。
        case finger
        /// 提醒、报喜自己撑开的,或者调试链接造出来的:都不算。
        case ignored

        public init(byUser: Bool, finger: Bool, debug: Bool) {
            self = debug || !byUser ? .ignored : finger ? .finger : .user
        }
    }

    /// 收回后这么久以内又展开,算同一次:指针在卡片边上来回蹭,每蹭一下都会真的收一次、展一次。
    public static let mergeWindow: TimeInterval = 2

    private struct Session {
        let openedAt: TimeInterval
        var finger: Bool
    }
    private var sessions: [ObjectIdentifier: Session] = [:]
    /// 最近算进去的那一次什么时候收回的,那一次记没记过手指。
    private var lastClosedAt: TimeInterval?
    private var lastWasFinger = false

    public init() {}

    /// 这块屏上的卡片展开了。
    public mutating func opened(_ surface: ObjectIdentifier, by cause: Cause, at time: TimeInterval) {
        sessions[surface] = cause == .ignored ? nil : Session(openedAt: time, finger: cause == .finger)
    }

    /// 按悬停展开之后才认出是手指按下来的:刚展开的那一下改算手指点开,展开了一阵再碰的不改。
    public mutating func touched(_ surface: ObjectIdentifier, at time: TimeInterval) {
        guard let session = sessions[surface], time - session.openedAt <= NotchTouchSession.settleWindow else { return }
        sessions[surface]?.finger = true
    }

    /// 这一次不算(指针横扫路过)。
    public mutating func discard(_ surface: ObjectIdentifier) { sessions[surface] = nil }

    /// 这块屏上的卡片收回了,返回要记的动作。
    public mutating func closed(_ surface: ObjectIdentifier, at time: TimeInterval) -> [TelemetryAction] {
        guard let session = sessions.removeValue(forKey: surface) else { return [] }
        let merged = lastClosedAt.map { session.openedAt - $0 < Self.mergeWindow } ?? false
        let countsFinger = session.finger && !(merged && lastWasFinger)
        lastClosedAt = time
        lastWasFinger = session.finger || (merged && lastWasFinger)
        return (merged ? [] : [.notchExpanded]) + (countsFinger ? [.notchExpandedTouch] : [])
    }
}
