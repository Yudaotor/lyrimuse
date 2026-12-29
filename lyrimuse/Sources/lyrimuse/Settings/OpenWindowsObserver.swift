import AppKit
import LyrimuseCore

/// 把开着哪几种窗口告诉 `OpenWindowsRecorder`,崩溃报告用(见 `CrashOpenWindows`)。
///
/// 三路更新:开窗入口在开窗之前 `expect`(崩在第一次布局里也记得到)、窗口开关和遮挡的通知、看门狗每次探测顺带的 `refresh`
/// (兜住不发通知的显隐)。通知同一拍里的多次合成一次。这里只列一遍窗口,写盘由记录器在自己的队列上做、没变就不写。
@MainActor
enum OpenWindowsObserver {
    private static var observers: [NSObjectProtocol] = []
    private static var refreshScheduled = false

    static func start(notesDirectory: URL) {
        guard observers.isEmpty, let started = StorageMigrationRunner.processStartTime(getpid()) else { return }
        let names = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { scheduleRefresh() }
            }
        }
        SettingsPageSnapshot.shared.setOnChange { OpenWindowsRecorder.shared.setSettingsPage($0) }
        OpenWindowsRecorder.shared.start(directory: notesDirectory, pid: Int(getpid()), processStarted: started)
    }

    /// 马上要开的窗口:场景标识或 `CrashOpenWindows.kinds` 里的种类。
    static func expect(_ identifier: String) {
        guard let kind = TelemetryHang.windowTag(identifier: identifier)
                ?? (CrashOpenWindows.kinds.contains(identifier) ? identifier : nil) else { return }
        OpenWindowsRecorder.shared.expect(kind)
    }

    static func refresh() {
        OpenWindowsRecorder.shared.setOpen(NSApp.windows.compactMap { window in
            // 启动占位窗只活一拍、用户看不见,不算开着的窗口。
            guard window.isVisible || window.isMiniaturized,
                  window.identifier?.rawValue.hasPrefix(LaunchPlaceholderWindow.sceneID) != true else { return nil }
            return CrashOpenWindows.kind(identifier: window.identifier?.rawValue, className: NSStringFromClass(type(of: window)),
                                         isSheet: window.isSheet, isTitled: window.styleMask.contains(.titled))
        })
    }

    /// 排到下一拍:`willClose` 那一刻窗口还算可见。
    private static func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                refreshScheduled = false
                refresh()
            }
        }
    }
}
