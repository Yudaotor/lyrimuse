import Foundation

/// 几处会同时要、算一遍很贵的后台结果:同一时刻最多算一份。正在算时又有人要,等那一份;等到了、输入却在这期间变过,
/// 几个等着的合起来只重算一次。取消调用方的任务停不下已经开始的计算,所以靠它挡住几份叠着跑。
@MainActor
public final class SharedRecompute<Value: Sendable> {
    private var running: (generation: Int, task: Task<Value?, Never>)?
    /// 一共真算过几遍。
    public private(set) var started = 0

    public init() {}

    /// `ready`:已经算好、还作数的那份;`generation`:输入的代号,变过就不同;`compute`:算一遍,自己负责把结果存起来。
    public func value(ready: () -> Value?, generation: () -> Int, compute: @escaping @MainActor () async -> Value?) async -> Value? {
        while let current = running {
            let value = await current.task.value
            if current.generation == generation() { return value }
        }
        if let value = ready() { return value }
        let task = Task { @MainActor [weak self] in
            let value = await compute()
            self?.running = nil
            return value
        }
        running = (generation(), task)
        started += 1
        return await task.value
    }
}
