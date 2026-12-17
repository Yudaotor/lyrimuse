import AppKit
import Combine
import Foundation

/// 只在所在窗口上了屏、没最小化、屏幕没锁时才走的定时拍子,给 Window 场景里要轮询的视图用(`.onReceive(ticker.ticks)`)。
/// 别在这类视图里内联 `.onReceive(Timer.publish(…).autoconnect())`:Window 场景关窗只 orderOut,视图树和订阅都留着,
/// 关着的窗口也收不到状态变化(App `ClosedWindowContent` 头注),计时器关窗后照样一直醒;`.task(id: 可见性)` 同样停不住。
/// 这里只看 AppKit 的窗口通知和 App 注入的屏幕锁状态,不靠 SwiftUI 把状态传进关着的窗口。被别的窗口挡着不停:挡在后面
/// 时也要轮询(例如引导页等用户在系统设置里授权完、再把自己带回前台)。见 14 章决策 335。
@MainActor
public final class WindowBoundTicker: ObservableObject {
    public let interval: TimeInterval
    /// 每拍发一次;重新上屏那一刻补一拍。
    public let ticks = PassthroughSubject<Void, Never>()
    /// 一共发过几拍(`debug/state` 的 `windowTickers` 读)。
    public private(set) var fired = 0
    public var running: Bool { timer != nil }
    /// 这扇窗此刻算不算看得见。App 注入屏幕锁那一项;selftest 换成替身。
    public var windowIsLive: (NSWindow) -> Bool

    private weak var window: NSWindow?
    private var timer: Timer?
    private var observers: [AnyCancellable] = []
    private let screenChanges: AnyPublisher<Void, Never>

    /// `screenHidden`:屏幕锁着 / 熄屏时为真;`screenChanges`:那一项变了时发。
    public init(name: String, interval: TimeInterval, screenHidden: @escaping (NSWindow) -> Bool = { _ in false },
                screenChanges: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()) {
        self.interval = interval
        self.screenChanges = screenChanges
        windowIsLive = { $0.isVisible && !$0.isMiniaturized && !screenHidden($0) }
        Self.registry[name] = WeakTicker(ticker: self)
    }

    /// 挂到视图所在的窗口上;已挂在这扇上就只重算一次。
    public func attach(_ window: NSWindow) {
        guard window !== self.window else {
            update()
            return
        }
        self.window = window
        let edges: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                          NSWindow.didDeminiaturizeNotification]
        observers = edges.map { Self.observe($0, of: window) { [weak self] in self?.update() } }
        observers.append(Self.observe(NSWindow.willCloseNotification, of: window) { [weak self] in self?.stop() })
        observers.append(screenChanges.sink { [weak self] in self?.update() })
        update()
    }

    /// 只收这扇窗发的通知,不攥窗口。别换成 `NotificationCenter.publisher(for:object:)`:那份订阅强引用 `object`,
    /// 拍子又在这扇窗自己的视图树里,成环,关掉的窗口连视图树一起放不掉。见 15 章决策 183。
    private static func observe(_ name: Notification.Name, of window: NSWindow,
                                _ action: @escaping @MainActor @Sendable () -> Void) -> AnyCancellable {
        let center = NotificationCenter.default
        let token = center.addObserver(forName: name, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        return AnyCancellable { center.removeObserver(token) }
    }

    /// 按窗口此刻的样子开 / 停。视图 onAppear 时也调一次(推到下一拍,窗口那时才上屏)。
    public func update() {
        let live = window.map(windowIsLive) ?? false
        guard live != running else { return }
        if live {
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.fire() }
            }
            timer.tolerance = interval / 4
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            fire()
        } else {
            stop()
        }
    }

    /// 关窗 / 视图消失时停。
    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 视图撤掉时调:停掉,也不再听窗口的通知(不然窗口一露面又开起来)。重新挂上时 `attach` 照常接上。
    public func detach() {
        stop()
        observers = []
        window = nil
    }

    deinit { timer?.invalidate() }

    private func fire() {
        fired += 1
        ticks.send()
    }

    private struct WeakTicker {
        weak var ticker: WindowBoundTicker?
    }

    private static var registry: [String: WeakTicker] = [:]

    public static var debugState: [String: Any] {
        registry.compactMapValues { $0.ticker }.mapValues { ["running": $0.running, "fired": $0.fired, "interval": $0.interval] }
    }
}
