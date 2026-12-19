import Foundation

/// 关着的窗口过一段时间再拆内容的定时器(App `ClosedWindowContent.releaseLater` 用):关窗时 `arm`,
/// 重开、或已经被锁屏 / 显示器睡眠拆掉时 `cancel`;到点只触发一次,再 `arm` 从头计时。见 11 章决策 203。
@MainActor
public final class ClosedWindowReleaseTimer {
    public let delay: Duration
    private let sleep: @MainActor (Duration) async -> Void
    private var task: Task<Void, Never>?

    public var isArmed: Bool { task != nil }

    /// `sleep` 只给 selftest 换成手动放行的等待;取消后它不必抛错,醒来时看 `Task.isCancelled`。
    public init(delay: Duration, sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.delay = delay
        self.sleep = sleep
    }

    public func arm(_ fire: @escaping @MainActor () -> Void) {
        task?.cancel()
        let delay = delay
        let sleep = sleep
        task = Task { @MainActor [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            fire()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
