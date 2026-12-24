import ApplicationServices
import Foundation
import LyrimuseCoreBase
import os

/// 菜单栏读得到、却认不出要找的那几项时记一行日志:播放器更新改了菜单标题或快捷键,按钮只会悄悄不显示、按了没反应,日志里
/// 要看得出是哪家的哪一处。每个播放器的每一处每次启动最多记一行。刚启动时菜单会先空一截,所以隔 `settle` 秒以上两次都
/// 认不出、中间没认出过才记。没授权、没在跑、菜单栏读不到(锁屏、超时)都不算认不出。见 02 章决策 399。
public final class MenuDriftLog: @unchecked Sendable {
    /// 找的是哪一处。
    public enum Part: String, Sendable {
        case transport, mode, favorite, volumeSteps = "volume-steps"
    }

    public static let shared = MenuDriftLog { bundleID, part in
        logger.notice("menu items not recognized player=\(bundleID, privacy: .public) part=\(part.rawValue, privacy: .public)")
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "player-menu")

    /// 头一次认不出之后,过这么久(秒)还认不出才记。
    static let settle: TimeInterval = 10
    /// 有内容的顶层菜单到这么多个,才算菜单栏读到了。
    static let readableMenus = 2

    private struct Key: Hashable {
        let bundleID: String
        let part: Part
    }

    private let lock = NSLock()
    private var firstMiss: [Key: TimeInterval] = [:]
    private var logged: Set<Key> = []
    private let emit: @Sendable (String, Part) -> Void

    public init(emit: @escaping @Sendable (String, Part) -> Void) { self.emit = emit }

    /// 认出来了:之前的认不出不作数。
    public func found(_ bundleID: String, _ part: Part) {
        lock.withLock { _ = firstMiss.removeValue(forKey: Key(bundleID: bundleID, part: part)) }
    }

    /// 整条菜单栏翻完没认出来。`readable` 回答菜单栏是不是真读到了,记过的那一处不再问它。
    public func missed(_ bundleID: String, _ part: Part, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                       readable: () -> Bool) {
        let key = Key(bundleID: bundleID, part: part)
        guard !lock.withLock({ logged.contains(key) }), readable() else { return }
        let due = lock.withLock { () -> Bool in
            guard let first = firstMiss[key] else {
                firstMiss[key] = now
                return false
            }
            return now - first >= Self.settle && logged.insert(key).inserted
        }
        if due { emit(bundleID, part) }
    }

    /// 同上,拿翻过的那条菜单栏判读没读到。
    public func missed(_ bundleID: String, _ part: Part, in bar: AXUIElement) {
        missed(bundleID, part) {
            MenuBarAX.menuChildren(bar).lazy.filter { !MenuBarAX.menuChildren($0).isEmpty }.prefix(Self.readableMenus).count
                == Self.readableMenus
        }
    }
}

extension Optional {
    /// 一处菜单读取的结果:有值记「认出来了」,没有记「认不出」,原样返回。
    func notingMenu(_ bundleID: String, _ part: MenuDriftLog.Part, in bar: AXUIElement) -> Wrapped? {
        if self == nil {
            MenuDriftLog.shared.missed(bundleID, part, in: bar)
        } else {
            MenuDriftLog.shared.found(bundleID, part)
        }
        return self
    }
}
