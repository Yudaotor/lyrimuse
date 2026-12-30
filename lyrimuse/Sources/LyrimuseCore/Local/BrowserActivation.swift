import AppKit
import os
import LyrimuseCoreBase

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "browser-activation")

/// 把指定的那一份浏览器带到前台。翻完标签页后用(`BrowserPositionProbe.revealPlayingTab`)。
///
/// 别直接调 `NSRunningApplication.activate()`:Lyrimuse 在后台时系统会拒掉它,前台不动。系统认的是
/// `NSWorkspace.openApplication`,和以眼下在前台的 App 为发起方的 `activate(from:)`。见 02 章决策 436。
public enum BrowserActivation {
    enum Step: Equatable {
        /// 已经在前台。
        case none
        /// 只开着这一份:经 `NSWorkspace.openApplication` 叫到前台。
        case open
        /// 同一个浏览器还开着别的份:`openApplication` 只认 App 不认进程,可能叫到另一份,所以指名激活这个进程。
        case fromFront
    }

    /// 发给浏览器的 `activate` 事件多久内见效就不用再叫它。
    static let settleTime: TimeInterval = 0.25

    /// 纯函数,selftest 覆盖。
    static func step(target: pid_t, front: pid_t?, copies: [pid_t]) -> Step {
        if target == front { return .none }
        return copies.contains { $0 != target } ? .fromFront : .open
    }

    /// 把 `pid` 那一份带到前台。进程没了或找不到它的 App 包时返回 false,由调用方兜底。同步,别在主线程上调。
    static func bringToFront(pid: pid_t, bundleID: String) -> Bool {
        let deadline = Date().addingTimeInterval(settleTime)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != pid, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let target = NSRunningApplication(processIdentifier: pid), !target.isTerminated,
              let url = target.bundleURL else { return false }
        let front = NSWorkspace.shared.frontmostApplication
        let next = step(target: pid, front: front?.processIdentifier, copies: PlayerProcess.pids(exactBundleID: bundleID))
        logger.notice("bring \(bundleID, privacy: .public) pid \(pid) to front: \(String(describing: next), privacy: .public), front was \(front?.bundleIdentifier ?? "-", privacy: .public)")
        switch next {
        case .none:
            return true
        case .fromFront:
            if let front, target.activate(from: front, options: []) { return true }
        case .open:
            break
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { opened, error in
            if let error {
                logger.notice("bring \(bundleID, privacy: .public) to front failed: \(String(describing: error), privacy: .public)")
            } else if let opened, opened.processIdentifier != pid {
                let ok = target.activate(from: opened, options: [])
                logger.notice("another copy (pid \(opened.processIdentifier)) came to front, handing over to \(pid) ok=\(ok, privacy: .public)")
            }
        }
        return true
    }
}
