import AppKit

/// 前台换了 App 就报它的 bundle id(触控栏「在指定 App 中收起」,见 17 章决策 71)。只听系统的激活通知,不轮询、不要权限;
/// 建的时候先报一次此刻的前台。
///
/// `NSRunningApplication` 的属性在自己的串行队列上读:读它要同步等系统服务回话,别挪回主线程。锁屏、登录界面到前台时不报,
/// 当作还停在原来那个 App。
final class FrontAppMonitor {
    private static let loginWindow = "com.apple.loginwindow"

    private let queue = DispatchQueue(label: "lyrimuse.front-app", qos: .userInitiated)
    private let onChange: (String?) -> Void
    private var activationObserver: NSObjectProtocol?

    /// `onChange` 在主线程上调。
    init(onChange: @escaping (_ bundleID: String?) -> Void) {
        self.onChange = onChange
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.report(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        report(NSWorkspace.shared.frontmostApplication)
    }

    func stop() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    private func report(_ app: NSRunningApplication?) {
        queue.async { [weak self] in
            let bundleID = app?.bundleIdentifier
            guard bundleID != Self.loginWindow else { return }
            DispatchQueue.main.async {
                guard let self, self.activationObserver != nil else { return }
                self.onChange(bundleID)
            }
        }
    }
}
