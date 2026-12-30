import Darwin
import Foundation

/// 一次停顿里攒下的主线程读数,和看门狗自己那几拍晚了多少。只记探测还没被执行到时读的。见 14 章决策 388。
public struct HangScheduling: Equatable, Sendable {
    /// 主线程在内核调度器里的状态(`THREAD_EXTENDED_INFO` 的 `pth_run_state`)。`running` 含排着队、还没轮到 CPU 的:
    /// 几乎没用 CPU 却是 `running` = 排不上;`waiting` = 在等锁、等别的进程回话、等事件。
    /// Worker(telemetry-worker/src/index.js 的 HANG_THREAD_STATES)认同一份取值,两处一起改。见 14 章决策 388。
    public enum RunState: String, CaseIterable, Sendable {
        case running, stopped, waiting, uninterruptible, halted

        /// `pth_run_state` 的原始值(`TH_STATE_*`);认不出为 nil。
        public init?(rawRunState: Int32) {
            switch rawRunState {
            case TH_STATE_RUNNING: self = .running
            case TH_STATE_STOPPED: self = .stopped
            case TH_STATE_WAITING: self = .waiting
            case TH_STATE_UNINTERRUPTIBLE: self = .uninterruptible
            case TH_STATE_HALTED: self = .halted
            default: return nil
            }
        }
    }

    /// 上报优先级、看门狗晚醒毫秒数的上限,跟 Worker 的 MAX_HANG_THREAD_PRIORITY / MAX_HANG_WATCHDOG_LATE_MS 一致,两处一起改。
    public static let maxPriority = 127, maxLateMilliseconds = 3_600_000

    private var counts: [RunState: Int] = [:]
    private var latest: RunState?
    private var lowestPriority: Int32?
    private var late: TimeInterval?

    public init() {}

    public mutating func observe(runState: RunState?, priority: Int32?) {
        if let runState {
            counts[runState, default: 0] += 1
            latest = runState
        }
        if let priority { lowestPriority = min(lowestPriority ?? priority, priority) }
    }

    /// 看门狗的一拍本该在 `due` 走,实际在 `now` 才走。
    public mutating func noteTick(due: TimeInterval?, now: TimeInterval) {
        guard let due else { return }
        late = max(late ?? 0, now - due)
    }

    /// 看到次数最多的那种状态,一样多取最近看到的;没读到过为 nil。
    public var runState: RunState? {
        guard let most = counts.values.max() else { return nil }
        if let latest, counts[latest] == most { return latest }
        return RunState.allCases.first { counts[$0] == most }
    }

    /// 看到过的最低优先级。
    public var priority: Int? { lowestPriority.map { min(max(Int($0), 0), Self.maxPriority) } }

    /// 看门狗最晚的一拍晚了多少毫秒;这次停顿里一拍都没走过为 nil。计时器自带余量,几百毫秒以内是正常的。
    public var watchdogLateMilliseconds: Int? { late.map { Int(min($0 * 1000, Double(Self.maxLateMilliseconds))) } }

    /// 日志行尾的说明:` (main thread waiting, priority 31, watchdog 120 ms late)`;三样都没有时是空串。
    public var logNote: String {
        let parts = [runState.map { "main thread \($0.rawValue)" }, priority.map { "priority \($0)" },
                     watchdogLateMilliseconds.map { "watchdog \($0) ms late" }].compactMap { $0 }
        return parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
    }
}
