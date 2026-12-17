import Foundation

/// 关着的窗口过一段时间再拆内容的定时器(App `ClosedWindowContent.releaseLater` 用):关窗时 `arm`,
/// 重开、或已经被锁屏 / 显示器睡眠拆掉时 `cancel`;到点只触发一次,再 `arm` 从头计时。见 11 章决策 203。
@MainActor
public final class ClosedWindowReleaseTimer {
    public let delay: Duration
    private var task: Task<Void, Never>?

    public var isArmed: Bool { task != nil }

    public init(delay: Duration) {
        self.delay = delay
    }

    public func arm(_ fire: @escaping @MainActor () -> Void) {
        task?.cancel()
        let delay = delay
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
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
