import CoreGraphics
import Foundation

/// 问到的那一刻屏幕是什么状态。系统的锁屏、熄屏、切换用户通知只报变化,App 启动时靠它取初值,见 14 章决策 375。
public struct ScreenSnapshot: Equatable, Sendable {
    public var locked: Bool
    /// 主屏熄着。
    public var displayAsleep: Bool
    /// 这个登录会话不在台前(切到了别的用户)。
    public var sessionInactive: Bool

    public init(locked: Bool = false, displayAsleep: Bool = false, sessionInactive: Bool = false) {
        self.locked = locked
        self.displayAsleep = displayAsleep
        self.sessionInactive = sessionInactive
    }

    /// `session` 是 `CGSessionCopyCurrentDictionary` 的内容。没锁屏时锁屏那一项不存在;台前那一项明确为假才算切走了,
    /// 整份读不到(nil)按看得见算。
    public init(session: [String: Any]?, displayAsleep: Bool) {
        self.init(locked: Self.locked(in: session), displayAsleep: displayAsleep,
                  sessionInactive: session?["kCGSSessionOnConsoleKey"] as? Bool == false)
    }

    /// 启动参数里造的状态:`locked`、`asleep`、`inactive` 用逗号隔开,`none` 是都不成立。有认不出的词返回 nil。
    public init?(debug text: String) {
        self.init()
        for word in text.split(separator: ",") {
            switch word {
            case "locked": locked = true
            case "asleep": displayAsleep = true
            case "inactive": sessionInactive = true
            case "none": break
            default: return nil
            }
        }
    }

    public var isHidden: Bool { locked || displayAsleep || sessionInactive }

    static func locked(in session: [String: Any]?) -> Bool {
        session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// 两次发给 WindowServer 的同步消息,只在启动时调。
    public static func read() -> ScreenSnapshot {
        ScreenSnapshot(session: CGSessionCopyCurrentDictionary() as? [String: Any],
                       displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
    }
}
