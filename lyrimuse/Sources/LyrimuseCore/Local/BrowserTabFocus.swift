import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "ytmusic-skip")

/// 把正在放广告的 YT Music 标签页**临时**设成它那扇窗口的当前标签页,按完跳过键再切回去。
///
/// 为什么要切:跳过键只认真实用户输入,唯一走得通的是辅助功能 `AXPress`(见 `AccessibilitySkipPress`),
/// 而 Safari / Chromium 只把每扇窗口的**当前**标签页挂进 AX 树,后台标签页按不到。门槛那段只读 JS
/// 在后台标签页里照样跑得通,所以"能跳了"是知道的,缺的只是按键那一下够不着。
///
/// 切的边界(`avoidFrontWindow`):浏览器就是用户此刻在用的 App、而那个标签页又在它最前面那扇窗口里时
/// **不切** —— 那是用户正在看的页面,切走一秒会打断阅读或输入,回 `.frontWindow`。其余情形(浏览器在后台、
/// 或者标签页在另一扇窗口里)切过去按完再切回来,只改那扇窗口的当前标签页,不激活浏览器、不动窗口顺序。
///
/// 切回去之前先确认那扇窗口的当前标签页**还是**我们切过去的那个:用户在这一两秒里自己点了别的标签页,
/// 就不替他切回旧的那个。
///
/// 通道同 `BrowserTabProbeScript`:按进程号发 Apple Event,JS 里不许出现双引号和反斜杠。
/// Firefox 系浏览器(`family` 为 nil)由 Lyrimuse 扩展的 `focusAdTab` / `restoreTab` 命令做,回同样的字符串;
/// 那时 `windowID` 是扩展的窗口编号,`previousIndex` / `tabIndex` 是标签页编号而不是序号。
public enum BrowserTabFocus {
    public enum Result: Equatable, Sendable {
        /// 那个标签页本来就是它那扇窗口的当前标签页,不用切。
        case alreadyCurrent
        /// 切过去了。`windowID` 是那扇窗口的脚本 id,`previousIndex` 是切之前的当前标签页序号,
        /// `tabIndex` 是 YT Music 那一页的序号 —— 切回去时用。
        /// `windowID` 按字符串存:Arc 的窗口 id 是文本,Chrome / Safari 是整数。
        /// `pid` 是那扇窗口在这个浏览器的哪一份里,切回去时只问它(两份的窗口 id 会重);扩展那条路没有。
        case switched(windowID: String, previousIndex: Int, tabIndex: Int, pid: pid_t? = nil)
        /// 标签页在用户正在看的那扇窗口里,不切。
        case frontWindow
        /// 没有哪个 YT Music 标签页处于广告态。
        case notFound
    }

    /// 认"正在放广告的那一页":`#movie_player` 挂着 `ad-showing`。只读。
    public static let adTabJS = "(function(){var p=document.querySelector('#movie_player');return (p&&p.classList.contains('ad-showing'))?'AD':'NOAD';})()"

    /// Arc 的 bundle id。它是 Chromium 系,但脚本字典跟 Chrome 不一样(见 `AppleEventBrowser`)。
    public static let arcBundleID = "company.thebrowser.Browser"

    /// 找到正在放广告的那一页,该切就切过去。
    public static func focus(_ browser: any BrowserTabDriving, hostMarker: String, avoidFrontWindow: Bool,
                             eventTimeoutSeconds: Int) throws -> Result {
        try BrowserTabScan.first(browser, urlContains: hostMarker, activeFirst: false) { window, tab -> Result? in
            guard case .index(let ti) = tab else { return nil }
            let r = try browser.execute(adTabJS, in: tab, of: window, timeout: TimeInterval(eventTimeoutSeconds))
            // Arc 交回的带着引号。
            guard r == "AD" || r == "\"AD\"" else { return nil }
            let current = try browser.activeTabIndex(of: window)
            if current == ti { return .alreadyCurrent }
            if avoidFrontWindow, window == .index(1) { return .frontWindow }
            let id = try browser.windowID(of: window)
            try browser.selectTab(ti, in: window)
            return .switched(windowID: id, previousIndex: current, tabIndex: ti)
        } ?? .notFound
    }

    /// 逐份找,切过去的那一份的进程号记进结果。
    public static func focus(_ copies: [(browser: any BrowserTabDriving, pid: pid_t)], hostMarker: String, avoidFrontWindow: Bool,
                             eventTimeoutSeconds: Int) throws -> Result {
        try BrowserCopies.first(copies) { copy -> Result? in
            switch try focus(copy.browser, hostMarker: hostMarker, avoidFrontWindow: avoidFrontWindow, eventTimeoutSeconds: eventTimeoutSeconds) {
            case .notFound: return nil
            case let .switched(windowID, previousIndex, tabIndex, _):
                return .switched(windowID: windowID, previousIndex: previousIndex, tabIndex: tabIndex, pid: copy.pid)
            case let other: return other
            }
        } ?? .notFound
    }

    /// 那扇窗口的当前标签页还是 `tabIndex` 才切回 `previousIndex`。
    public static func restore(_ browser: any BrowserTabDriving, windowID: String, previousIndex: Int, tabIndex: Int) throws {
        guard try browser.activeTabIndex(of: .id(windowID)) == tabIndex else { return }
        try browser.selectTab(previousIndex, in: .id(windowID))
    }

    /// 扩展命令的返回 → `Result`。纯函数,selftest 钉着。
    public static func parse(_ raw: String) -> Result? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "ALREADY": return .alreadyCurrent
        case "FRONTWINDOW": return .frontWindow
        case "NOTFOUND": return .notFound
        case "SWITCHED":
            guard parts.count == 4, !parts[1].isEmpty, let prev = Int(parts[2]), let ti = Int(parts[3]) else { return nil }
            return .switched(windowID: parts[1], previousIndex: prev, tabIndex: ti)
        default: return nil
        }
    }

    /// 找到正在放广告的 YT Music 标签页,需要就切过去。同步阻塞,调用方放后台。
    /// nil = 浏览器没在跑、没问成或扩展的返回看不懂。
    public static func focusAdTab(bundleID: String, family: BrowserAutomationPermission.Family?,
                                  avoidFrontWindow: Bool) -> Result? {
        guard let family else {
            let out = BrowserExtensionStore.shared.run(bundleID: bundleID, host: YouTubeMusicAdProbe.hostMarker, action: "focusAdTab",
                                                       args: ["avoidFrontWindow": avoidFrontWindow],
                                                       timeout: YouTubeMusicAdProbe.processTimeout)
            logger.notice("focus (extension): \(out ?? "nil", privacy: .public) avoidFront=\(avoidFrontWindow, privacy: .public)")
            return out.flatMap(parse)
        }
        let copies = AppleEventBrowser.copies(bundleID: bundleID, family: family, timeLimit: YouTubeMusicAdProbe.processTimeout)
        guard !copies.isEmpty, let result = try? focus(copies.map { ($0, $0.pid) }, hostMarker: YouTubeMusicAdProbe.hostMarker,
                                                       avoidFrontWindow: avoidFrontWindow,
                                                       eventTimeoutSeconds: YouTubeMusicAdProbe.eventTimeoutSeconds)
        else {
            logger.notice("focus: could not ask the browser")
            return nil
        }
        logger.notice("focus: \(String(describing: result), privacy: .public) avoidFront=\(avoidFrontWindow, privacy: .public)")
        return result
    }

    /// 切回去(那扇窗口的当前标签页还是 YT Music 那一页时才切)。
    public static func restore(bundleID: String, family: BrowserAutomationPermission.Family?,
                               windowID: String, previousIndex: Int, tabIndex: Int, pid: pid_t?) {
        guard let family else {
            let out = BrowserExtensionStore.shared.run(bundleID: bundleID, host: YouTubeMusicAdProbe.hostMarker, action: "restoreTab",
                                                       args: ["window": Int(windowID) ?? -1, "previous": previousIndex, "tab": tabIndex],
                                                       timeout: YouTubeMusicAdProbe.processTimeout)
            logger.notice("focus (extension): restore window \(windowID, privacy: .public) -> \(out ?? "nil", privacy: .public)")
            return
        }
        var ok = false
        let copies = AppleEventBrowser.copies(bundleID: bundleID, family: family, timeLimit: YouTubeMusicAdProbe.processTimeout)
        if let browser = copies.first(where: { $0.pid == pid }) {
            ok = (try? restore(browser, windowID: windowID, previousIndex: previousIndex, tabIndex: tabIndex)) != nil
        }
        logger.notice("focus: restore window \(windowID, privacy: .public) tab \(previousIndex) ok=\(ok, privacy: .public)")
    }
}
