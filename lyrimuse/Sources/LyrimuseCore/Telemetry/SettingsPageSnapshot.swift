import Foundation
import LyrimuseCoreBase

/// 设置窗口此刻停在哪一页(`TelemetryHang.settingsPages` 里的取值;窗口关着为 nil)。
/// App 在主线程上换页时写,看门狗报卡顿时在自己的队列上读:加锁存着,主线程卡住时照样读得到,别改成卡顿时去问主线程。
public final class SettingsPageSnapshot: @unchecked Sendable {
    public static let shared = SettingsPageSnapshot()

    private let lock = NSLock()
    private var page: String?

    public init() {}

    /// 不在 `TelemetryHang.settingsPages` 里的记成 nil。
    public func set(_ page: String?) {
        let known = page.flatMap { TelemetryHang.settingsPages.contains($0) ? $0 : nil }
        lock.withLock { self.page = known }
    }

    public var current: String? {
        lock.withLock { page }
    }
}

/// 设置窗口页面列布局(App 的 `SettingsPageColumnLayout`)累计跑了几次:量尺寸、摆位置各算一次。
/// App 在主线程上进布局时先加一,看门狗投探测时记下起点、报卡顿时取差值(`TelemetryHang.settingsLayouts`):
/// 卡在一次很贵的整页布局里是一两次,布局来回打转是成百上千次。加锁存着,主线程卡住时照样读得到。见 14 章决策 347。
public final class SettingsLayoutCounter: @unchecked Sendable {
    public static let shared = SettingsLayoutCounter()

    private let lock = NSLock()
    private var passes: UInt64 = 0

    public init() {}

    public func tick() {
        lock.withLock { passes &+= 1 }
    }

    public var count: UInt64 {
        lock.withLock { passes }
    }
}
