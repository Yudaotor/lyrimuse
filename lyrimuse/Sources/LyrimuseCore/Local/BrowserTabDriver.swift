import Foundation
import LyrimuseCoreBase

/// 浏览器的一扇窗口:按前后次序(1 是最前面那扇),或按窗口 id。
public enum BrowserWindowRef: Equatable, Sendable {
    case index(Int)
    case id(String)
}

/// 窗口里的一枚标签页:当前那枚,或按序号(从 1 数)。
public enum BrowserTabRef: Equatable, Sendable {
    case active
    case index(Int)
}

/// 对浏览器窗口、标签页能做的事。真身是 `AppleEventBrowser`,selftest 用替身跑同一套扫描逻辑。
/// 出错一律抛 `AppleEventTarget.Failure`。
public protocol BrowserTabDriving {
    func windowCount() throws -> Int
    func url(_ tab: BrowserTabRef, in window: BrowserWindowRef) throws -> String
    /// 这扇窗口各标签页的网址,按标签页次序;没有网址的那枚是空串。
    func tabURLs(in window: BrowserWindowRef) throws -> [String]
    /// 在标签页里跑一段 JS,返回它交回的字符串。
    func execute(_ js: String, in tab: BrowserTabRef, of window: BrowserWindowRef, timeout: TimeInterval) throws -> String
    func activeTabIndex(of window: BrowserWindowRef) throws -> Int
    func windowID(of window: BrowserWindowRef) throws -> String
    func selectTab(_ index: Int, in window: BrowserWindowRef) throws
    /// 把这扇窗口提到这个浏览器各窗口的最前面。
    func raise(_ window: BrowserWindowRef) throws
    func activate() throws
}

/// 在浏览器的标签页里找网址对得上的那一枚。
public enum BrowserTabScan {
    /// 先看各窗口的当前标签页,再看全部标签页;网址含 `urlContains` 的交给 `visit`,它返回非 nil 就停。
    ///
    /// 当前标签页先看:Arc 会休眠非当前标签页,对休眠标签页执行 JS 一直不返回,每枚要等满一次超时;当前标签页是唯一保证
    /// 活着的,放歌的那枚很多时候就是它。单枚标签页、单扇窗口出错接着看下一个(扫到一半有窗口被关、有的窗口没有标签页);
    /// 浏览器没了或时限用完就整个抛出去,一条都不再发。`activeFirst` 为假时只按次序看全部标签页。`onTimeout`:有一条事件到点没回、
    /// 跳过去了,「没找到」就不一定是真没有。
    public static func first<T>(_ browser: any BrowserTabDriving, urlContains: String, activeFirst: Bool = true,
                                onTimeout: () -> Void = {}, visit: (BrowserWindowRef, BrowserTabRef) throws -> T?) throws -> T? {
        try first(browser, activeFirst: activeFirst, where: { $0.localizedCaseInsensitiveContains(urlContains) }, onTimeout: onTimeout,
                  visit: { window, tab, _ in try visit(window, tab) })
    }

    /// 同上,网址由 `matches` 挑,`visit` 多拿到那枚标签页的网址。
    public static func first<T>(_ browser: any BrowserTabDriving, activeFirst: Bool, where matches: (String) -> Bool,
                                onTimeout: () -> Void = {},
                                visit: (BrowserWindowRef, BrowserTabRef, String) throws -> T?) throws -> T? {
        let windows = try browser.windowCount()
        guard windows > 0 else { return nil }
        for wi in 1...windows where activeFirst {
            let found: T?? = try skippingFailures(onTimeout: onTimeout) {
                let url = try browser.url(.active, in: .index(wi))
                return matches(url) ? try visit(.index(wi), .active, url) : nil
            }
            if case let hit?? = found { return hit }
        }
        for wi in 1...windows {
            guard let urls = try skippingFailures(onTimeout: onTimeout, { try browser.tabURLs(in: .index(wi)) }) else { continue }
            for (i, url) in urls.enumerated() where matches(url) {
                let found: T?? = try skippingFailures(onTimeout: onTimeout) { try visit(.index(wi), .index(i + 1), url) }
                if case let hit?? = found { return hit }
            }
        }
        return nil
    }

    /// 出错返回 nil;浏览器没了、时限用完照抛。
    static func skippingFailures<T>(onTimeout: () -> Void = {}, _ body: () throws -> T) throws -> T? {
        do { return try body() } catch let failure as AppleEventTarget.Failure where !failure.endsConversation {
            if failure == .timedOut { onTimeout() }
            return nil
        }
    }
}

/// 同一个浏览器此刻开着的几份(各是一个进程,标签页互不相通),按问的次序。见 02 章决策 429。
public enum BrowserCopies {
    /// 逐份问,交回非 nil 就停。某一份中途退出、用完自己那段时限,接着问下一份。都没有时:有一份没回,或者没有一份问成,
    /// 就把那次失败抛出去,别当成「没有」;否则 nil。
    public static func first<B, T>(_ copies: [B], ask: (B) throws -> T?) throws -> T? {
        var failure: AppleEventTarget.Failure?
        var reached = false
        for copy in copies {
            do {
                if let hit = try ask(copy) { return hit }
                reached = true
            } catch let error as AppleEventTarget.Failure {
                if failure == nil || noReply(error) { failure = error }
            }
        }
        if let failure, !reached || noReply(failure) { throw failure }
        return nil
    }

    /// 同 `first`,给边问边攒结果的调用方(`held`:此刻攒到的,没有为 nil)。没有哪一份当场交回时交回攒到的,有一份没回也交;
    /// 什么都没攒到,照 `first` 抛出或 nil。
    static func first<B, T>(_ copies: [B], orHeld held: () -> T?, ask: (B) throws -> T?) throws -> T? {
        do { return try first(copies, ask: ask) ?? held() } catch {
            if let value = held() { return value }
            throw error
        }
    }

    private static func noReply(_ failure: AppleEventTarget.Failure) -> Bool { failure == .outOfTime || failure == .timedOut }

    /// 问的次序:报系统会话的那一份在放,最先问,其余照原来的次序。纯函数,selftest 覆盖。
    static func ordered(_ pids: [pid_t], session: pid_t?) -> [pid_t] {
        guard let session, pids.contains(session) else { return pids }
        return [session] + pids.filter { $0 != session }
    }

    /// 每一份最晚问到什么时候(占总时限的几分之几),共用一个总时限。知道哪一份在放时都到总时限为止;不知道时平分,
    /// 免得前面一份挂着不回、后面的一条都发不出去。纯函数,selftest 覆盖。
    static func shares(count: Int, knowsSession: Bool) -> [Double] {
        (0..<count).map { knowsSession ? 1 : Double($0 + 1) / Double(count) }
    }

    /// 这个浏览器最近那份系统会话是哪个进程报的。Safari 的由媒体进程报,换成它的负责进程;没记过为 nil。
    static func sessionPID(host: String) -> pid_t? {
        if host == BrowserAutomationPermission.safariBundleID,
           let media = MediaControlClient.reportingPID(reportedBundleID: MediaControlClient.safariMediaProcessBundleID),
           let owner = PlayerProcess.responsiblePID(of: media) { return owner }
        return MediaControlClient.reportingPID(reportedBundleID: host)
    }
}

/// 按进程号直接给浏览器发 Apple Event 的 `BrowserTabDriving`。同步阻塞,别在主线程上用。
///
/// Chromium 系、Safari、Arc、Ardia 几本脚本字典的四字符码不一样(`sdef <App>` 看得到):标签页和窗口的类、网址属性、执行 JS 的命令、
/// 切换标签页的办法。Arc 是 Chromium 系,但没有 `active tab index`,切换用 `select`,窗口 id 是文本;Ardia 标签页类是 `DiaT`、窗口 id 是文本。
public struct AppleEventBrowser: BrowserTabDriving {
    /// 一本脚本字典里用到的四字符码。
    public struct Dictionary: Equatable, Sendable {
        public let windowClass: String
        public let tabClass: String
        public let urlProperty: String
        public let activeTabProperty: String
        /// 当前标签页的序号是窗口的哪个属性;nil = 没有这个属性。
        public let activeTabIndexProperty: String?
        public let usesDoJavaScript: Bool
        public let textWindowIDs: Bool

        static let chromium = Self(windowClass: "cwin", tabClass: "CrTb", urlProperty: "URL ", activeTabProperty: "acTa",
                                   activeTabIndexProperty: "acTI", usesDoJavaScript: false, textWindowIDs: false)
        static let arc = Self(windowClass: "WiND", tabClass: "tAbB", urlProperty: "URL ", activeTabProperty: "acTa",
                              activeTabIndexProperty: nil, usesDoJavaScript: false, textWindowIDs: true)
        // Ardia 是 Chromium 系,但标签页类是 `DiaT`(发 `CrTb` 报 -1728),窗口 id 是文本;`acTI` 在,照 Chromium 走。
        static let ardia = Self(windowClass: "cwin", tabClass: "DiaT", urlProperty: "URL ", activeTabProperty: "acTa",
                                activeTabIndexProperty: "acTI", usesDoJavaScript: false, textWindowIDs: true)
        static let safari = Self(windowClass: "cwin", tabClass: "bTab", urlProperty: "pURL", activeTabProperty: "cTab",
                                 activeTabIndexProperty: nil, usesDoJavaScript: true, textWindowIDs: false)
    }

    let target: AppleEventTarget
    let words: Dictionary
    public var pid: pid_t { target.pid }

    /// 这个浏览器此刻开着的每一份,按该问的次序。没在跑、或者它不让读网页时是空的,不会启动它。`timeLimit` 是这一整件事的时限,
    /// 几份共用。同步问 LaunchServices,别在主线程上用。
    public static func copies(bundleID: String, family: BrowserAutomationPermission.Family, timeLimit: TimeInterval) -> [AppleEventBrowser] {
        guard !BrowserAutomationPermission.blocksPageReading(bundleID: bundleID) else { return [] }
        let start = Date(), session = BrowserCopies.sessionPID(host: bundleID)
        let pids = BrowserCopies.ordered(PlayerProcess.pids(exactBundleID: bundleID), session: session)
        let shares = BrowserCopies.shares(count: pids.count, knowsSession: pids.first == session)
        let words = dictionary(bundleID: bundleID, family: family)
        return zip(pids, shares).map {
            AppleEventBrowser(target: AppleEventTarget(pid: $0, deadline: start.addingTimeInterval(timeLimit * $1)), words: words)
        }
    }

    public init(target: AppleEventTarget, words: Dictionary) {
        self.target = target
        self.words = words
    }

    public static func dictionary(bundleID: String, family: BrowserAutomationPermission.Family) -> Dictionary {
        switch family {
        case .safari: return .safari
        case .chromium:
            if bundleID == BrowserTabFocus.arcBundleID { return .arc }
            if bundleID == "com.ardia.browser" { return .ardia }
            return .chromium
        }
    }

    // MARK: - 说明符

    private func object(_ window: BrowserWindowRef) -> NSAppleEventDescriptor {
        switch window {
        case .index(let i): return AppleEventObject.element(words.windowClass, i, of: AppleEventObject.application)
        case .id(let id):
            let value = words.textWindowIDs ? nil : Int32(id).map { NSAppleEventDescriptor(int32: $0) }
            return AppleEventObject.element(words.windowClass, id: value ?? NSAppleEventDescriptor(string: id),
                                            of: AppleEventObject.application)
        }
    }

    private func object(_ tab: BrowserTabRef, in window: BrowserWindowRef) -> NSAppleEventDescriptor {
        switch tab {
        case .active: return AppleEventObject.property(words.activeTabProperty, of: object(window))
        case .index(let i): return AppleEventObject.element(words.tabClass, i, of: object(window))
        }
    }

    private func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor? {
        try target.send("core", "getd", [("----", object)])
    }

    private func set(_ object: NSAppleEventDescriptor, to value: NSAppleEventDescriptor) throws {
        try target.send("core", "setd", [("----", object), ("data", value)])
    }

    private func count(_ type: String, of container: NSAppleEventDescriptor) throws -> Int {
        let n = try target.send("core", "cnte", [("----", container), ("kocl", NSAppleEventDescriptor(typeCode: AppleEventTarget.code(type)))])
        return Int(n?.int32Value ?? 0)
    }

    /// 文本结果;不是文本(`missing value`)算失败。
    private static func text(_ value: NSAppleEventDescriptor?) throws -> String {
        guard let value, value.descriptorType != AppleEventTarget.code("msng"), value.descriptorType != AppleEventTarget.code("type"),
              let s = value.stringValue else { throw AppleEventTarget.Failure.failed(code: 0, message: "no text") }
        return s
    }

    // MARK: - BrowserTabDriving

    public func windowCount() throws -> Int {
        try count(words.windowClass, of: AppleEventObject.application)
    }

    public func url(_ tab: BrowserTabRef, in window: BrowserWindowRef) throws -> String {
        try Self.text(get(AppleEventObject.property(words.urlProperty, of: object(tab, in: window))))
    }

    /// 一条事件把整扇窗口的网址都要来;交回的不是列表就逐枚问。
    public func tabURLs(in window: BrowserWindowRef) throws -> [String] {
        let every = AppleEventObject.property(words.urlProperty, of: AppleEventObject.every(words.tabClass, of: object(window)))
        if let list = try BrowserTabScan.skippingFailures({ try get(every) }) ?? nil,
           list.descriptorType == AppleEventTarget.code("list") {
            guard list.numberOfItems > 0 else { return [] }
            return (1...list.numberOfItems).map { (try? Self.text(list.atIndex($0))) ?? "" }
        }
        let tabs = try count(words.tabClass, of: object(window))
        guard tabs > 0 else { return [] }
        return try (1...tabs).map { i in try BrowserTabScan.skippingFailures { try url(.index(i), in: window) } ?? "" }
    }

    public func execute(_ js: String, in tab: BrowserTabRef, of window: BrowserWindowRef, timeout: TimeInterval) throws -> String {
        let page = object(tab, in: window), code = NSAppleEventDescriptor(string: js)
        return try Self.text(words.usesDoJavaScript
            ? target.send("sfri", "dojs", [("----", code), ("dcnm", page)], timeout: timeout)
            : target.send("CrSu", "ExJa", [("----", page), ("JvSc", code)], timeout: timeout))
    }

    public func activeTabIndex(of window: BrowserWindowRef) throws -> Int {
        if let property = words.activeTabIndexProperty {
            return Int(try get(AppleEventObject.property(property, of: object(window)))?.int32Value ?? 0)
        }
        if words.usesDoJavaScript {
            return Int(try get(AppleEventObject.property("pidx", of: object(.active, in: window)))?.int32Value ?? 0)
        }
        // Arc:按当前标签页的 id 找回它的序号。
        let current = try Self.text(get(AppleEventObject.property("ID  ", of: object(.active, in: window))))
        let ids = try get(AppleEventObject.property("ID  ", of: AppleEventObject.every(words.tabClass, of: object(window))))
        guard let ids, ids.numberOfItems > 0 else { return 0 }
        return (1...ids.numberOfItems).first { ids.atIndex($0)?.stringValue == current } ?? 0
    }

    public func windowID(of window: BrowserWindowRef) throws -> String {
        try Self.text(get(AppleEventObject.property("ID  ", of: object(window))))
    }

    public func selectTab(_ index: Int, in window: BrowserWindowRef) throws {
        if let property = words.activeTabIndexProperty {
            try set(AppleEventObject.property(property, of: object(window)), to: NSAppleEventDescriptor(int32: Int32(clamping: index)))
        } else if words.usesDoJavaScript {
            try set(AppleEventObject.property(words.activeTabProperty, of: object(window)), to: object(.index(index), in: window))
        } else {
            try target.send("CrSe", "lect", [("----", object(.index(index), in: window))])
        }
    }

    public func raise(_ window: BrowserWindowRef) throws {
        try set(AppleEventObject.property("pidx", of: object(window)), to: NSAppleEventDescriptor(int32: 1))
    }

    public func activate() throws {
        try target.send("misc", "actv")
    }
}
