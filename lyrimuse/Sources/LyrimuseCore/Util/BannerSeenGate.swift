import Combine
import Foundation

/// 面板顶上那条「已更新」算不算出过:连着摆满 `dwell` 秒,或者用户点了它、点了关闭。刚打开面板时别的提示可能晚一步查到、把它换
/// 下去,一摆出来就算的话用户还没看清、以后又不再出。中途被换下去、面板关掉都从头数。见 06 章决策 147。
@MainActor
public final class BannerSeenGate {
    /// 过 `delay` 秒跑一次 `body`;返回值取消或释放就不跑了。
    public typealias Schedule = @MainActor (_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> AnyCancellable

    public nonisolated static let dwell: TimeInterval = 2

    private let schedule: Schedule
    private let seen: @MainActor () -> Void
    private var pending: AnyCancellable?

    public init(schedule: @escaping Schedule = BannerSeenGate.onMainQueue, seen: @escaping @MainActor () -> Void) {
        self.schedule = schedule
        self.seen = seen
    }

    public func appeared() {
        pending = schedule(Self.dwell) { [weak self] in self?.handled() }
    }

    /// 被别的提示换下去,或者面板关了。
    public func gone() { pending = nil }

    /// 摆满了,或者用户点了它、点了关闭。
    public func handled() {
        pending = nil
        seen()
    }

    public static func onMainQueue(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> AnyCancellable {
        let item = DispatchWorkItem { MainActor.assumeIsolated { body() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return AnyCancellable { item.cancel() }
    }
}
