import Combine
import Foundation
import LyrimuseCore

/// 彩蛋链接 `lyrimuse://confetti`:在灵动岛下沿撒一把金色碎屑(同收听里程碑那一把,`NotchMilestoneConfetti`)。
///
/// 灵动岛没开、不在屏时什么都不做,不为它开窗;3 秒内只认一次(`NotchConfettiGate`)。不激活 App、不抢焦点。
/// 只由灵动岛控制器订阅、登记自己在不在屏(同 `ListenMilestoneCenter`);这里不引用控制器的单例,一读就会建出窗口。
/// 见 14 章决策 346。
@MainActor
final class NotchConfettiCenter {
    static let shared = NotchConfettiCenter()

    /// 每放一把发一次;各个灵动岛实例收到后自己再看一眼在不在屏。
    let bursts = PassthroughSubject<Void, Never>()

    private var gate = NotchConfettiGate()
    private var surfaces: [ObjectIdentifier: () -> Bool] = [:]
    /// 最近一次请求的结果(`debug/state` 读):fired / throttled / hidden,还没来过是 none。
    private(set) var lastOutcome = "none"
    private(set) var firedCount = 0

    private init() {}

    func registerSurface(_ owner: AnyObject, canShow: @escaping () -> Bool) {
        surfaces[ObjectIdentifier(owner)] = canShow
    }

    func unregisterSurface(_ owner: AnyObject) {
        surfaces[ObjectIdentifier(owner)] = nil
    }

    /// 来一把。灵动岛开关关着、或者没有实例在屏时不放。
    func request(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let visible = AppSettings.shared.notchOverlayEnabled && surfaces.values.contains { $0() }
        guard gate.accept(at: time, surfaceVisible: visible) else {
            lastOutcome = visible ? "throttled" : "hidden"
            return
        }
        lastOutcome = "fired"
        firedCount += 1
        bursts.send()
    }

    var debugState: [String: Any] {
        ["lastOutcome": lastOutcome, "fired": firedCount, "surfaces": surfaces.count]
    }
}
