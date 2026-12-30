import Combine
import Foundation

/// 常驻的主线程轮询,屏幕看不见(锁屏、熄屏、切到别的用户)时停表或放慢,重新看得见后补一拍。
///
/// 只给界面看的数据停表(`WhileHidden.paused`);结果会变成系统通知的放慢(`.every`),锁着屏照样发得出。补的那一拍按
/// `catchUpDelay` 错开:几处轮询同时恢复时不挤在解锁那一下。补拍之前又看不见了就不补,等下一次。跟着某一扇窗口走的轮询用
/// `WindowBoundTicker`,不用这个。见 14 章决策 337。
///
/// 给了 `Idle` 的,看得见时也分两档:`isIdle` 为真按 `Idle.interval` 走,每走完一拍、`Idle.changes` 发一次都重看一眼。换档只改
/// 下一拍的时刻、不补拍,而且不会晚于原来排好的那一拍,来回换档不会把它一直往后推。见 14 章决策 389。
@MainActor
public final class HiddenAwarePoller {
    public enum WhileHidden: Equatable, Sendable {
        case paused
        case every(TimeInterval)
    }

    /// 看得见、但没什么可看的时候(没在放歌)放慢成几秒一拍。`changes` 在主线程上发,发的时候 `isIdle` 已是新值。
    public struct Idle {
        public let interval: TimeInterval
        public let isIdle: @MainActor () -> Bool
        public let changes: AnyPublisher<Void, Never>

        public init(interval: TimeInterval, isIdle: @escaping @MainActor () -> Bool, changes: AnyPublisher<Void, Never>) {
            self.interval = interval
            self.isIdle = isIdle
            self.changes = changes
        }
    }

    public let name: String
    public let interval: TimeInterval
    public let whileHidden: WhileHidden
    public let catchUpDelay: TimeInterval
    /// 一共走过几拍(含补的)、补过几拍(`debug/state` 的 `hiddenPollers` 读)。
    public private(set) var fired = 0
    public private(set) var caughtUp = 0
    public private(set) var started = false
    /// 停着表,或者恢复了还没补那一拍:手上的数据可能是旧的,旧不代表写的那一方停了。
    public var isBehind: Bool { whileHidden == .paused && (hidden || catchUpTimer != nil) }
    /// 此刻几秒一拍;停着为 nil。
    public var currentInterval: TimeInterval? { timer?.timeInterval }

    private let tolerance: TimeInterval
    private let isHidden: @MainActor () -> Bool
    private let action: @MainActor () -> Void
    private let changes: AnyPublisher<Void, Never>
    private let idle: Idle?
    private var subscription: AnyCancellable?
    private var idleSubscription: AnyCancellable?
    private var hidden = false
    private var timer: Timer?
    private var catchUpTimer: Timer?

    /// `isHidden`:此刻算不算看不见;`changes`:那一项可能变了时在主线程上发,发的时候 `isHidden` 已是新值。
    public init(name: String, interval: TimeInterval, tolerance: TimeInterval, whileHidden: WhileHidden, catchUpDelay: TimeInterval,
                idle: Idle? = nil, isHidden: @escaping @MainActor () -> Bool, changes: AnyPublisher<Void, Never>, action: @escaping @MainActor () -> Void) {
        self.name = name
        self.interval = interval
        self.tolerance = tolerance
        self.whileHidden = whileHidden
        self.catchUpDelay = catchUpDelay
        self.isHidden = isHidden
        self.changes = changes
        self.idle = idle
        self.action = action
        Self.registry[name] = WeakPoller(poller: self)
    }

    deinit {
        timer?.invalidate()
        catchUpTimer?.invalidate()
    }

    /// 开始走表(重复调只算一次)。第一拍在一个间隔之后,跟普通 `Timer` 一样。
    public func start() {
        guard !started else { return }
        started = true
        hidden = isHidden()
        subscription = changes.sink { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
        idleSubscription = idle?.changes.sink { [weak self] in
            MainActor.assumeIsolated { self?.updateIdle(next: self?.timer?.fireDate) }
        }
        schedule()
    }

    /// 停掉(单测收尾用)。
    public func stop() {
        started = false
        subscription = nil
        idleSubscription = nil
        timer?.invalidate()
        timer = nil
        catchUpTimer?.invalidate()
        catchUpTimer = nil
    }

    private func update() {
        let now = isHidden()
        guard started, now != hidden else { return }
        hidden = now
        catchUpTimer?.invalidate()
        catchUpTimer = nil
        schedule()
        guard !now else { return }
        let catchUp = Timer(timeInterval: catchUpDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.catchUpTimer = nil
                self.caughtUp += 1
                self.fire()
            }
        }
        RunLoop.main.add(catchUp, forMode: .common)
        catchUpTimer = catchUp
    }

    /// 看得见时此刻该几秒一拍。
    private var visibleInterval: TimeInterval {
        guard let idle, idle.isIdle() else { return interval }
        return idle.interval
    }

    /// 看得见时按 `Idle` 换档。`next`:原来排好的下一拍,新的下一拍不晚于它。
    private func updateIdle(next: Date?) {
        guard started, !hidden, idle != nil, visibleInterval != timer?.timeInterval else { return }
        schedule(noLaterThan: next)
    }

    private func schedule(noLaterThan next: Date? = nil) {
        timer?.invalidate()
        timer = nil
        let wanted: TimeInterval
        switch (hidden, whileHidden) {
        case (false, _): wanted = visibleInterval
        case (true, .every(let slow)): wanted = slow
        case (true, .paused): return
        }
        let first = Date().addingTimeInterval(wanted)
        // 原来那一拍已经到点、还没轮到走的,照原时刻排,当场就走
        let timer = Timer(fire: next.map { min($0, first) } ?? first, interval: wanted, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        timer.tolerance = hidden ? wanted / 5 : tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fire() {
        fired += 1
        action()
        updateIdle(next: nil)
    }

    private struct WeakPoller {
        weak var poller: HiddenAwarePoller?
    }

    private static var registry: [String: WeakPoller] = [:]

    public static var debugState: [String: Any] {
        registry.compactMapValues { $0.poller }.mapValues {
            ["interval": $0.currentInterval.map { $0 as Any } ?? NSNull(), "fired": $0.fired, "caughtUp": $0.caughtUp,
             "catchUpDelay": $0.catchUpDelay, "hidden": $0.hidden]
        }
    }
}
