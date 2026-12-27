import AppKit
import Combine
import os

/// 锁屏期间把普通显示面(悬浮歌词、平时那份灵动岛)盖住:停发换句(`SurfaceFeedGate.setLocked`),整窗透明。锁屏时窗口仍在屏上,
/// 一解锁系统直接合成窗口已有的画面,所以停发时必须同时透明,否则露一帧锁屏前的旧句。掀开的次序固定:补算当前句(`willLift`)、
/// 开闸、排完版提交,下一圈运行循环才恢复不透明。锁屏上摆的那份灵动岛不接。见 05 章决策 232。
@MainActor
public final class ScreenLockVeil {
    public static let shared = ScreenLockVeil()
    public private(set) var isVeiled = false
    /// 掀开之前调:锁屏时歌词那一拍停着,由它先把当前句算到此刻。
    public var willLift: () -> Void = {}
    private var locked = false
    private let changes = PassthroughSubject<Bool, Never>()
    private var debugExpiry: Timer?
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "lock-veil")

    public init() {}

    /// 屏幕锁上 / 解锁。只认变化:锁屏界面收走时已经提前掀开(`lift`)的,解锁通知到之前再报一遍「锁着」不会又盖上。
    public func setLocked(_ locked: Bool) {
        guard self.locked != locked else { return }
        self.locked = locked
        setVeiled(locked)
    }

    /// 锁屏界面已经收走、解锁通知还没到:先掀开。
    public func lift() { setVeiled(false) }

    /// `debug/lock-veil`:当作锁上(`seconds` 秒后自己交还)/ 解锁;nil 当场交还给真实的锁屏状态。
    public func setDebug(locked debugLocked: Bool?, seconds: Int = 30) {
        debugExpiry?.invalidate()
        debugExpiry = nil
        setVeiled(debugLocked ?? locked)
        guard debugLocked == true else { return }
        debugExpiry = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.setDebug(locked: nil) }
        }
    }

    /// 盖着时把这一面收在下面。`window` 每次现取:灵动岛会换窗口。返回的订阅跟着控制器走。
    public func cover(_ gate: SurfaceFeedGate, window: @escaping () -> NSWindow?) -> AnyCancellable {
        if isVeiled { apply(true, gate: gate, window: window) }
        return changes.sink { [weak self] veiled in self?.apply(veiled, gate: gate, window: window) }
    }

    private func setVeiled(_ veiled: Bool) {
        guard isVeiled != veiled else { return }
        if !veiled { willLift() }
        isVeiled = veiled
        changes.send(veiled)
        Self.logger.notice("lyric surfaces \(veiled ? "veiled" : "lifted", privacy: .public)")
    }

    private func apply(_ veiled: Bool, gate: SurfaceFeedGate, window: @escaping () -> NSWindow?) {
        guard !veiled else {
            window()?.alphaValue = 0
            gate.setLocked(true)
            return
        }
        gate.setLocked(false)
        window()?.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isVeiled else { return }
            window()?.alphaValue = 1
        }
    }
}
