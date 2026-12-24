import Foundation
import LyrimuseCore

@MainActor
private final class RecomputeRig {
    let shared = SharedRecompute<Int>()
    var generation = 0
    var ready: Int?
    /// 正在算的那几份各自的放行口。
    var gates: [CheckedContinuation<Void, Never>] = []
    var results: [Int?] = []

    /// 算出来的值就是开算那一刻的代号;作废过的不存。
    func ask() {
        Task { @MainActor in
            let value = await shared.value(ready: { self.ready }, generation: { self.generation }) {
                let mine = self.generation
                await withCheckedContinuation { self.gates.append($0) }
                if mine == self.generation { self.ready = mine }
                return mine
            }
            results.append(value)
        }
    }

    func settle(until done: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    }

    func release() {
        let open = gates
        gates = []
        open.forEach { $0.resume() }
    }
}

/// 贵的后台结果同一时刻最多算一份(`SharedRecompute`,12 章决策 219)。
@MainActor
func checkSharedRecompute() {
    print("\n== 同一时刻最多算一份 ==")
    let rig = RecomputeRig()
    for _ in 0..<3 { rig.ask() }
    rig.settle { rig.gates.count == 1 }
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    expectEqual([rig.gates.count, rig.shared.started], [1, 1], "同一时刻最多算一份: 三处同时要只起一份")
    rig.release()
    rig.settle { rig.results.count == 3 }
    expectEqual(rig.results, [0, 0, 0], "同一时刻最多算一份: 三处拿到同一份结果")
    rig.ask()
    rig.settle { rig.results.count == 4 }
    expectEqual([rig.results.last ?? nil, rig.shared.started], [0, 1], "同一时刻最多算一份: 算好的还作数就直接用")

    // 算到一半输入变了:先来的拿到旧的那份,后来的几处合起来只重算一次。
    rig.results = []
    rig.ready = nil
    rig.generation = 1
    rig.ask()
    rig.settle { rig.gates.count == 1 }
    rig.generation = 2
    for _ in 0..<3 { rig.ask() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    expectEqual([rig.gates.count, rig.shared.started], [1, 2], "同一时刻最多算一份: 输入变了也先等正在算的那份,不叠着起")
    rig.release()
    rig.settle { rig.gates.count == 1 }
    expectEqual([rig.results, [rig.shared.started]], [[1], [3]], "同一时刻最多算一份: 等着的几处只重算一次")
    rig.release()
    rig.settle { rig.results.count == 4 }
    expectEqual(rig.results, [1, 2, 2, 2], "同一时刻最多算一份: 后来的都拿到新的那份")
}
