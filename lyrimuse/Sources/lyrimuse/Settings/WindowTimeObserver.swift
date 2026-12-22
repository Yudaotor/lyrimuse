import AppKit
import LyrimuseCore

/// 把歌词窗口、设置窗口「用户此刻看不看得见」的变化告诉 `TelemetryActivity`,算当天的可见时长(见 `TelemetryWindowTime`)。
///
/// 两扇窗各自算出可见性(`LyricsWindowController.isSurfaceVisible`、`SettingsWindowSurface.isVisible`)时顺带报过来,这里不另起
/// 定时器,没有变化不碰记账那边的锁。隐身开的验证窗口(`WindowActivation.isHidden`)用户看不见,不算;`countsHidden` 只给调试开。
@MainActor
enum WindowTimeObserver {
    private struct Entry {
        weak var owner: AnyObject?
        weak var window: NSWindow?
    }

    /// 报了「看得见」的窗口。歌词窗口的完整尺寸和迷你各有一份 controller,换形态时可能同时在,任何一份看得见就算。
    private static var entries: [TelemetryWindowTime.Kind: [ObjectIdentifier: Entry]] = [:]
    private static var counting: Set<TelemetryWindowTime.Kind> = []

    /// `debug/window-time?hidden=1`:隐身开的窗口也计时。
    static var countsHidden = false {
        didSet { reconcile() }
    }

    /// `visible` 是宿主自己停不停画用的那个值;窗口还没上屏时宿主先按可见算,这里要真的在屏上才计。
    static func report(_ kind: TelemetryWindowTime.Kind, visible: Bool, window: NSWindow?, from owner: AnyObject) {
        entries[kind, default: [:]][ObjectIdentifier(owner)] = visible ? Entry(owner: owner, window: window) : nil
        update(kind)
    }

    /// 按窗口此刻的状态重核一遍。每次性能读数之前调:宿主没报「看不见」就放手的,最多多算到这时。
    static func reconcile() {
        TelemetryWindowTime.Kind.allCases.forEach(update)
    }

    private static func update(_ kind: TelemetryWindowTime.Kind) {
        entries[kind] = entries[kind]?.filter { $0.value.owner != nil }
        let visible = (entries[kind] ?? [:]).values.contains { entry in
            guard let window = entry.window, window.isVisible else { return false }
            return countsHidden || !WindowActivation.isHidden(window)
        }
        guard visible != counting.contains(kind) else { return }
        if visible { counting.insert(kind) } else { counting.remove(kind) }
        TelemetryActivity.shared.noteWindow(kind, visible: visible)
    }

    /// `debug/state`:哪几扇正在计时。
    static var debugState: [String: Any] {
        ["counting": counting.map(\.rawValue).sorted(), "countsHidden": countsHidden]
    }
}
