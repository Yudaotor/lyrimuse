import Foundation
@testable import LyrimuseCore
import LyrimuseCoreBase

/// 浏览器替身:一组窗口、每扇窗口一组标签页,记下收到的每条事件。`dieAfter`:第几条事件之后浏览器退出(之后每条都报 `gone`)。
private final class FakeBrowser: BrowserTabDriving {
    struct Tab { var url: String; var result: Result<String, AppleEventTarget.Failure> = .success("NOTFOUND") }
    var windows: [(id: String, active: Int, tabs: [Tab])]
    var events: [String] = []
    var executed: [String] = []
    var dieAfter: Int?
    /// 问不出网址列表的窗口(不是网页的窗口)。
    var broken: Set<Int> = []

    init(_ windows: [(id: String, active: Int, tabs: [Tab])], dieAfter: Int? = nil) {
        self.windows = windows
        self.dieAfter = dieAfter
    }

    private func note(_ e: String) throws {
        if let dieAfter, events.count >= dieAfter { events.append("!" + e); throw AppleEventTarget.Failure.gone }
        events.append(e)
    }
    private func at(_ w: BrowserWindowRef) throws -> Int {
        switch w {
        case .index(let i) where windows.indices.contains(i - 1) && !broken.contains(i): return i - 1
        case .id(let id): if let i = windows.firstIndex(where: { $0.id == id }) { return i }
        default: break
        }
        throw AppleEventTarget.Failure.failed(code: -1719, message: "no window")
    }
    func windowCount() throws -> Int { try note("windows"); return windows.count }
    func url(_ tab: BrowserTabRef, in window: BrowserWindowRef) throws -> String {
        try note("url")
        let w = windows[try at(window)]
        if case .index(let i) = tab { return w.tabs[i - 1].url }
        return w.tabs[w.active - 1].url
    }
    func tabURLs(in window: BrowserWindowRef) throws -> [String] { try note("urls"); return windows[try at(window)].tabs.map(\.url) }
    func execute(_ js: String, in tab: BrowserTabRef, of window: BrowserWindowRef, timeout: TimeInterval) throws -> String {
        try note("execute")
        let wi = try at(window)
        let i: Int
        if case .index(let n) = tab { i = n } else { i = windows[wi].active }
        executed.append("\(wi + 1).\(i)\(tab == .active ? "*" : "")")
        return try windows[wi].tabs[i - 1].result.get()
    }
    func activeTabIndex(of window: BrowserWindowRef) throws -> Int { try note("activeIndex"); return windows[try at(window)].active }
    func windowID(of window: BrowserWindowRef) throws -> String { try note("id"); return windows[try at(window)].id }
    func selectTab(_ index: Int, in window: BrowserWindowRef) throws { try note("select"); windows[try at(window)].active = index }
    func raise(_ window: BrowserWindowRef) throws { try note("raise"); _ = try at(window) }
    func activate() throws { try note("activate") }
}

private typealias Tab = FakeBrowser.Tab
private typealias F = AppleEventTarget.Failure

func runBrowserTabDriverTests() {
    let ytm = "https://music.youtube.com/watch?v=a", other = "https://example.com/"
    func scan(_ b: FakeBrowser) -> String? {
        try? BrowserTabProbeScript.scan([b], hostMarker: "music.youtube.com", js: "1", eventTimeoutSeconds: 1).text
    }

    // ---- 浏览器中途退出:一条都不再发 ----
    let many = (0..<40).map { _ in Tab(url: ytm) }
    for n in [0, 1, 2, 3, 4, 10, 30] {
        let b = FakeBrowser([("1", 1, many)], dieAfter: n)
        expectEqual(scan(b), nil, "浏览器退出: 第 \(n) 条事件之后退出,这次探测作废")
        expectEqual(b.events.count, n + 1, "浏览器退出: 第 \(n) 条之后只有报错的那一条,不接着发")
    }
    for (name, run) in [
        ("进度", { _ = try BrowserPositionProbe.read([$0], urlContains: "music.youtube.com", js: "1") }),
        ("标题", { _ = try BrowserPositionProbe.identify([$0], rules: [("youtubeMusic", "music.youtube.com")]) }),
        ("翻标签页", { _ = try BrowserPositionProbe.reveal([($0, 1)], urlContains: "music.youtube.com") }),
        ("找广告页", { _ = try BrowserTabFocus.focus($0, hostMarker: "music.youtube.com", avoidFrontWindow: false, eventTimeoutSeconds: 1) }),
        ("切回", { try BrowserTabFocus.restore($0, windowID: "1", previousIndex: 1, tabIndex: 1) }),
        ("Safari 页面的钟", { _ = try SafariStallWatch.readClock([$0], platformIDs: ["youtubeMusic"]) }),
    ] as [(String, (FakeBrowser) throws -> Void)] {
        let b = FakeBrowser([("1", 1, many)], dieAfter: 1)
        var failure: F?
        do { try run(b) } catch { failure = error as? F }
        expectEqual(failure, .gone, "浏览器退出(\(name)): 往外抛,不当成没找到")
        expectEqual(b.events.count, 2, "浏览器退出(\(name)): 报错以后不再发")
    }

    // ---- 真发一条:进程已经没了只报错 ----
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try? p.run()
    p.waitUntilExit()
    var failure: F?
    do { _ = try AppleEventBrowser(target: .init(pid: p.processIdentifier, timeLimit: 3),
                                   words: AppleEventBrowser.dictionary(bundleID: "com.google.Chrome", family: .chromium)).windowCount() }
    catch { failure = error as? F }
    expectEqual(failure, .gone, "按进程号发: 进程已经没了报 gone")
    expectEqual(AppleEventBrowser.copies(bundleID: "me.yudaotor.lyrimuse.no-such-browser", family: .chromium, timeLimit: 1).isEmpty, true,
                "按进程号发: 没在跑就不发")
    failure = nil
    do { try AppleEventTarget(pid: p.processIdentifier, timeLimit: 0).send("core", "getd") } catch { failure = error as? F }
    expectEqual(failure, .outOfTime, "按进程号发: 时限用完不再发")
    expectEqual([-600, -609, -1712, -1743].map { AppleEventTarget.failure(code: $0, message: "m") },
                [.gone, .gone, .timedOut, .failed(code: -1743, message: "m")], "错误码: 进程没了 / 连接失效 / 超时 / 别的")
    // Ardia 后台还没加载好的标签页执行 JS 回 -10000「The tab hasn't loaded yet」:当这一页读不到,不是整个浏览器失败。
    expectEqual(AppleEventTarget.failure(code: -10000, message: "The tab hasn't loaded yet"), .failed(code: -10000, message: "The tab hasn't loaded yet"),
                "错误码: -10000 是这一页的错、不是进程没了")
    expectEqual(AppleEventTarget.failure(code: -10000, message: "x").endsConversation, false, "错误码: -10000 不停整件事")
    expectEqual([F.gone, .outOfTime, .timedOut, .failed(code: 1, message: "")].map(\.endsConversation), [true, true, false, false],
                "错误码: 只有进程没了和时限用完才整个停下")
    expectEqual(AppleEventTarget.dontReconnect.rawValue, 0x80, "按进程号发: 带 kAEDontReconnect")

    // ---- 扫描次序与挑选 ----
    let b1 = FakeBrowser([("1", 2, [Tab(url: ytm, result: .success("a")), Tab(url: other)]), ("2", 1, [Tab(url: ytm, result: .success("b"))])])
    expectEqual(scan(b1), "b", "扫描: 先看各窗口的当前标签页")
    expectEqual(b1.executed, ["2.1*"], "扫描: 命中就停")
    let b2 = FakeBrowser([("1", 1, [Tab(url: other), Tab(url: ytm, result: .failure(.timedOut)), Tab(url: ytm, result: .success("ok"))])])
    expectEqual(scan(b2), "ok", "扫描: 单枚标签页超时(休眠)接着看下一枚")
    let b3 = FakeBrowser([("1", 1, [Tab(url: ytm)]), ("2", 1, [Tab(url: other), Tab(url: ytm, result: .success("ok"))])])
    b3.broken = [1]
    expectEqual(scan(b3), "ok", "扫描: 数不出标签页的窗口跳过")
    let b4 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("PAUSED:旧")), Tab(url: ytm, result: .success("新"))])])
    expectEqual(scan(b4), "新", "扫描: 暂停的那页先记成备选,在放的优先")
    let b5 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("PAUSED:旧")), Tab(url: ytm, result: .success("PAUSED:更旧")), Tab(url: ytm)])])
    expectEqual(scan(b5), "旧", "扫描: 都没在放交第一个备选,去掉前缀")
    let b6 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("\"PAUSED:STATE:NONE|LIKE|40|0\""))])])
    expectEqual(scan(b6).map { BrowserTabProbeScript.decodedOutput($0, bundleID: BrowserTabFocus.arcBundleID) }, "STATE:NONE|LIKE|40|0",
                "扫描: Arc 包在引号里的 PAUSED: 去掉前缀、补回引号后解得开")
    expectEqual(scan(FakeBrowser([("1", 1, [Tab(url: other, result: .success("x"))])])), "NOTFOUND", "扫描: 网址对不上的不执行")
    expectEqual(scan(FakeBrowser([])), "NOTFOUND", "扫描: 一扇窗口都没有")
    // Ardia 后台标签页回 -10000:这一页读不到,接着看下一页,整个浏览器不作废。
    let a10000 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .failure(.failed(code: -10000, message: "The tab hasn't loaded yet"))),
                                        Tab(url: ytm, result: .success("ok"))])])
    expectEqual(scan(a10000), "ok", "扫描: Ardia -10000 的那页跳过,继续下一页")

    // ---- 进度 / 标题 / Safari 页面的钟 ----
    let r1 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("12|1")), Tab(url: ytm, result: .success("30|0"))])])
    expectEqual(try? BrowserPositionProbe.read([r1], urlContains: "music.youtube.com", js: "1"), "30|0", "进度: 跳过暂停的标签页")
    let t1 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("歌")), Tab(url: other, result: .success("不该读")),
                                    Tab(url: "https://open.spotify.com/", result: .success("别的歌"))])])
    expectEqual(try? BrowserPositionProbe.identify([t1], rules: [("youtubeMusic", "music.youtube.com"), ("spotifyWeb", "open.spotify.com")]),
                "youtubeMusic:歌\nspotifyWeb:别的歌\n", "标题: 每枚一行,前面是平台")
    let c1 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("CLOCK:1|1|0|1000")), Tab(url: ytm, result: .success("CLOCK:2|0|0|1000"))])])
    expectEqual((try? SafariStallWatch.readClock([c1], platformIDs: ["youtubeMusic"]))??.clock, 2, "Safari 页面的钟: 先交在放的")
    let c2 = FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("CLOCK:1|1|0|1000"))])])
    expectEqual((try? SafariStallWatch.readClock([c2], platformIDs: ["youtubeMusic"]))??.clock, 1, "Safari 页面的钟: 都没在放交第一个")
    expectEqual((try? SafariStallWatch.readClock([c2], platformIDs: ["spotifyWeb"])) ?? nil, nil, "Safari 页面的钟: 没配对的平台不读")

    // ---- 翻标签页 / 临时切过去再切回 ----
    let v1 = FakeBrowser([("1", 1, [Tab(url: other)]), ("2", 1, [Tab(url: other), Tab(url: ytm)])])
    expectEqual(try? BrowserPositionProbe.reveal([(v1, 5)], urlContains: "music.youtube.com"), 5, "翻标签页: 找到,交回是哪一份")
    expectEqual([v1.windows[1].active, v1.events.suffix(3).joined(separator: ",") == "select,raise,activate" ? 1 : 0], [2, 1],
                "翻标签页: 选中、提窗口、激活")
    let v2 = FakeBrowser([("1", 1, [Tab(url: ytm)])])
    _ = try? BrowserPositionProbe.reveal([(v2, 5)], urlContains: "music.youtube.com")
    expectEqual(v2.events.contains("select"), false, "翻标签页: 本来就是当前页不用再选")
    expectEqual((try? BrowserPositionProbe.reveal([(FakeBrowser([("1", 1, [Tab(url: other)])]), 5)], urlContains: "music.youtube.com")) ?? nil, nil,
                "翻标签页: 没有就交给调用方兜底")
    func focus(_ b: FakeBrowser, avoid: Bool) -> BrowserTabFocus.Result? {
        try? BrowserTabFocus.focus(b, hostMarker: "music.youtube.com", avoidFrontWindow: avoid, eventTimeoutSeconds: 1)
    }
    let adTab = Tab(url: ytm, result: .success("AD"))
    let f1 = FakeBrowser([("A1B2", 1, [Tab(url: other), Tab(url: ytm, result: .success("NOAD")), adTab])])
    expectEqual(focus(f1, avoid: true), .frontWindow, "切标签页: 用户在用这个浏览器时,最前面那扇窗口不切")
    expectEqual(f1.windows[0].active, 1, "切标签页: 不切就是没动")
    expectEqual(focus(f1, avoid: false), .switched(windowID: "A1B2", previousIndex: 1, tabIndex: 3), "切标签页: 切过去,记下怎么切回")
    expectEqual(f1.events.contains("activate") || f1.events.contains("raise"), false, "切标签页: 只换当前标签页,不激活浏览器")
    expectEqual(focus(f1, avoid: false), .alreadyCurrent, "切标签页: 已经是当前页就不动")
    try? BrowserTabFocus.restore(f1, windowID: "A1B2", previousIndex: 1, tabIndex: 3)
    expectEqual(f1.windows[0].active, 1, "切回: 当前页还是那一页才切回")
    f1.windows[0].active = 2
    try? BrowserTabFocus.restore(f1, windowID: "A1B2", previousIndex: 1, tabIndex: 3)
    expectEqual(f1.windows[0].active, 2, "切回: 用户自己点走了就不管")
    expectEqual(focus(FakeBrowser([("1", 2, [Tab(url: ytm, result: .success("\"AD\"")), Tab(url: other)])]), avoid: false),
                .switched(windowID: "1", previousIndex: 2, tabIndex: 1), "切标签页: Arc 交回带引号的 AD")
    expectEqual(focus(FakeBrowser([("1", 1, [Tab(url: ytm, result: .success("NOAD"))])]), avoid: false), .notFound, "切标签页: 没有标签页在放广告")

    // ---- 「检测」:能不能让它执行 JS ----
    func check(_ result: Result<String, F>, switchOff: Bool = false) -> BrowserPositionProbe.SelfTestResult {
        BrowserPositionProbe.selfTest(FakeBrowser([("1", 1, [Tab(url: other, result: result)])]), isSwitchOff: { switchOff })
    }
    let chromeRefusal = "Executing JavaScript through AppleScript is turned off. For more information: https://support.google.com/chrome/?p=applescript"
    expectEqual([check(.success("2")), check(.failure(.timedOut)), check(.failure(.outOfTime)), check(.failure(.gone))], [.ok, .noReply, .noReply, .noTab],
                "检测: 通过 / 收下不回 / 时限用完 / 中途退出")
    expectEqual([check(.failure(.failed(code: 12, message: chromeRefusal))), check(.failure(.failed(code: 1, message: "x")), switchOff: true)], [.blocked, .blocked],
                "检测: 认得出那道开关关着(Chrome 的原话、读得到开关)")
    expectEqual([check(.failure(.failed(code: -1743, message: "Not authorized"))), check(.failure(.failed(code: 7, message: "")))],
                [.failed("Not authorized"), .failed("error 7")], "检测: 别的错误带上原话,没有原话带错误码")
    expectEqual([BrowserPositionProbe.selfTest(FakeBrowser([]), isSwitchOff: { false }), BrowserPositionProbe.selfTest(FakeBrowser([("1", 1, [])]), isSwitchOff: { false })],
                [.noTab, .noTab], "检测: 没有窗口 / 没有标签页")

    // ---- 三本脚本字典 ----
    let chrome = AppleEventBrowser.dictionary(bundleID: "com.google.Chrome", family: .chromium)
    let arc = AppleEventBrowser.dictionary(bundleID: BrowserTabFocus.arcBundleID, family: .chromium)
    let safari = AppleEventBrowser.dictionary(bundleID: "com.apple.Safari", family: .safari)
    expectEqual([chrome.activeTabIndexProperty, arc.activeTabIndexProperty, safari.activeTabIndexProperty], ["acTI", nil, nil],
                "脚本字典: 只有 Chrome 一系有 active tab index")
    expectEqual([chrome.textWindowIDs, arc.textWindowIDs, safari.textWindowIDs], [false, true, false], "脚本字典: Arc 的窗口 id 是文本")
    expectEqual([chrome.usesDoJavaScript, arc.usesDoJavaScript, safari.usesDoJavaScript], [false, false, true], "脚本字典: 执行 JS 的命令")

    browserCopies()
    noScriptsToBrowsers()
    unreadableBrowserWiring()
}

/// 同一个浏览器开着好几份、以及 `NSRunningApplication` 漏报时(见 02 章决策 429)。
private func browserCopies() {
    let ytm = "https://music.youtube.com/watch?v=a", other = "https://example.com/"
    func one(_ url: String, _ result: Result<String, F> = .success("NOTFOUND")) -> FakeBrowser { FakeBrowser([("1", 1, [Tab(url: url, result: result)])]) }
    func scan(_ copies: [FakeBrowser]) -> BrowserTabProbeScript.Answer? {
        try? BrowserTabProbeScript.scan(copies, hostMarker: "music.youtube.com", js: "1", eventTimeoutSeconds: 1)
    }

    // 找进程
    let alive: (pid_t) -> Bool = { $0 != 9 }
    var scans = 0
    func usable(_ c: [(pid: pid_t, isTerminated: Bool)], known: pid_t? = nil, table: [pid_t] = []) -> [pid_t] {
        PlayerProcess.allUsable(c, known: known, isAlive: alive) { scans += 1; return table }
    }
    expectEqual(usable([(5, false), (7, false), (8, true), (9, false), (-1, false)]), [5, 7], "几份浏览器: 在跑的全要,退出的不要")
    expectEqual(usable([(7, false)], known: 5), [7, 5], "几份浏览器: 漏报了记下过的那个就补上")
    expectEqual(scans, 0, "几份浏览器: 查得到就不翻进程表")
    expectEqual([usable([], table: [5, 7]), usable([(8, true)], known: 5, table: [5])], [[5, 7], [5]], "几份浏览器: 一个都没报时按进程表找,不重复")

    // 次序与时限
    expectEqual([BrowserCopies.ordered([5, 7, 8], session: 7), BrowserCopies.ordered([5, 7], session: 6), BrowserCopies.ordered([5, 7], session: nil)],
                [[7, 5, 8], [5, 7], [5, 7]], "几份浏览器: 报系统会话的那份最先问,对不上就照原来的次序")
    expectEqual([BrowserCopies.shares(count: 1, knowsSession: false), BrowserCopies.shares(count: 2, knowsSession: false), BrowserCopies.shares(count: 2, knowsSession: true)],
                [[1], [0.5, 1], [1, 1]], "几份浏览器: 共用一个总时限,不知道哪份在放才平分")

    // 逐份问
    expectEqual(scan([one(other), one(ytm, .success("ok"))]), .found("ok"), "几份浏览器: 第一份没有这个标签页,接着问第二份")
    let second = one(ytm, .success("b"))
    expectEqual([scan([one(ytm, .success("a")), second]) == .found("a"), second.events.isEmpty], [true, true], "几份浏览器: 第一份有就不问第二份")
    expectEqual(scan([one(ytm, .success("PAUSED:旧")), one(ytm, .success("新"))]), .found("新"), "几份浏览器: 前一份暂停着,后一份在放的优先")
    expectEqual(scan([one(ytm, .success("PAUSED:旧")), one(other)]), .found("旧"), "几份浏览器: 都没在放交暂停的那页")
    let dead = one(ytm)
    dead.dieAfter = 0
    expectEqual(scan([dead, one(ytm, .success("ok"))]), .found("ok"), "几份浏览器: 一份刚退出,接着问另一份")
    expectEqual(scan([one(other), one(other)]), .notFound, "几份浏览器: 哪份都没有")
    expectEqual([scan([one(ytm, .failure(.timedOut))]), scan([one(ytm, .failure(.failed(code: 12, message: "x")))])], [.unanswered, .notFound],
                "扫描: 标签页到点没回不当成没有,别的错误照旧")
    func outcome(_ steps: [Result<Int?, F>]) -> Result<Int?, F> {
        do { return .success(try BrowserCopies.first(steps) { try $0.get() }) } catch { return .failure(error as? F ?? .gone) }
    }
    expectEqual([outcome([.failure(.outOfTime), .success(nil)]), outcome([.failure(.timedOut), .failure(.gone)]), outcome([.failure(.gone), .success(nil)]),
                 outcome([.failure(.gone)]), outcome([])],
                [.failure(.outOfTime), .failure(.timedOut), .success(nil), .failure(.gone), .success(nil)],
                "几份浏览器: 有一份没回就往外抛,不当成没有")
    let rules = [(platformID: "youtubeMusic", urlContains: "music.youtube.com")]
    expectEqual(try? BrowserPositionProbe.identify([one(ytm, .success("甲")), one(ytm, .success("乙"))], rules: rules), "youtubeMusic:甲\nyoutubeMusic:乙\n",
                "几份浏览器: 标题每份都读")
    expectEqual(try? BrowserPositionProbe.read([one(ytm, .success("12|1")), one(ytm, .success("30|0"))], urlContains: "music.youtube.com", js: "1"), "30|0",
                "几份浏览器: 进度取在放的那份")
    expectEqual((try? SafariStallWatch.readClock([one(ytm, .success("CLOCK:1|1|0|1000")), one(ytm, .success("CLOCK:2|0|0|1000"))], platformIDs: ["youtubeMusic"]))??.clock,
                2, "几份浏览器: 页面的钟取在放的那份")
    // 一份已经拿到结果、另一份用完时限:交回拿到的,哪份在前都一样。一份没有、另一份没回:照旧抛出,不说没有。
    func raises(_ body: () throws -> some Any) -> F? {
        do { _ = try body(); return nil } catch { return error as? F }
    }
    let silent = { one(ytm, .failure(.outOfTime)) }
    for (order, both) in [("后一份没回", { (hit: FakeBrowser) in [hit, silent()] }), ("前一份没回", { (hit: FakeBrowser) in [silent(), hit] })] {
        expectEqual((try? SafariStallWatch.readClock(both(one(ytm, .success("CLOCK:5|1|0|1000"))), platformIDs: ["youtubeMusic"]))??.clock,
                    5, "几份浏览器: \(order),页面的钟交回读到的暂停那份")
        expectEqual(scan(both(one(ytm, .success("PAUSED:旧")))), .found("旧"), "几份浏览器: \(order),网页脚本交回暂停的那页")
        expectEqual(try? BrowserPositionProbe.identify(both(one(ytm, .success("甲"))), rules: rules), "youtubeMusic:甲\n", "几份浏览器: \(order),标题交回读到的")
        expectEqual([raises { try SafariStallWatch.readClock(both(one(other)), platformIDs: ["youtubeMusic"]) },
                     raises { try BrowserTabProbeScript.scan(both(one(ytm)), hostMarker: "music.youtube.com", js: "1", eventTimeoutSeconds: 1) },
                     raises { try BrowserPositionProbe.identify(both(one(other)), rules: rules) },
                     raises { try BrowserPositionProbe.read(both(one(ytm)), urlContains: "music.youtube.com", js: "1") }],
                    [.outOfTime, .outOfTime, .outOfTime, .outOfTime], "几份浏览器: \(order),别的份都没有时往外抛,不当成没有")
    }
    let front = one(other), back = one(ytm)
    expectEqual(try? BrowserPositionProbe.reveal([(front, 5), (back, 7)], urlContains: "music.youtube.com"), 7, "几份浏览器: 交回有标签页的那份的进程号")
    expectEqual([front.events.contains("activate"), back.events.contains("activate")], [false, true], "几份浏览器: 只把有标签页的那份翻到台前")
    expectEqual([BrowserActivation.step(target: 7, front: 7, copies: [5, 7]), BrowserActivation.step(target: 7, front: 1, copies: [7]), BrowserActivation.step(target: 7, front: 1, copies: []),
                 BrowserActivation.step(target: 7, front: 5, copies: [5, 7]), BrowserActivation.step(target: 7, front: nil, copies: [7, 5])],
                [.none, .open, .open, .fromFront, .fromFront], "叫到前台: 已在前台不动,只开一份经系统打开,开着几份指名那个进程")
    let adCopy = FakeBrowser([("1", 1, [Tab(url: other), Tab(url: ytm, result: .success("AD"))])])
    expectEqual(try? BrowserTabFocus.focus([(one(other), 5), (adCopy, 7)], hostMarker: "music.youtube.com", avoidFrontWindow: false, eventTimeoutSeconds: 1),
                .switched(windowID: "1", previousIndex: 1, tabIndex: 2, pid: 7), "几份浏览器: 切标签页记下是哪一份")

    // 接线
    revealActivation()
    processLookups()
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
    func file(_ name: String) -> String { strippingCommentLines((try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8)) ?? "") }
    expectEqual(sourceHas(sourceBody("public static func restore(bundleID: String", in: file("BrowserTabFocus.swift")), "copies.first(where: { $0.pid == pid })"), true,
                "几份浏览器(守卫): 只在切过去的那一份里切回")
    expectEqual(["BrowserTabDriver.swift", "BrowserTabProbeScript.swift", "BrowserTabFocus.swift", "BrowserPositionProbe.swift", "SafariStallWatch.swift",
                 "SpotifyWebTranscriptLoader.swift", "SpotifyWebEpisodeProbe.swift", "AppleEventTarget.swift"]
                    .filter { file($0).isEmpty || sourceHas(file($0), "runningApplications(withBundleIdentifier:") }, [],
                "几份浏览器(守卫): 给浏览器发事件的代码不直接问 NSRunningApplication")
    expectEqual(sourceHas(file("MediaControlClient.swift"), "noteReportingPID(raw.processIdentifier, reportedBundleID: reportedBundleID)"), true,
                "几份浏览器(守卫): 系统会话的进程号记得下来")
    let polled = [("SeratoPlayerInfo.swift", "public static func isRunning()"), ("AudirvanaPlayerInfo.swift", "public static func runningBundleID()"),
                  ("PlayerBundleAliases.swift", "public static func isRunning(_ bundleID: String)")]
    expectEqual(polled.filter { !sourceHas(sourceBody($0.1, in: file($0.0)), "MediaControlClient.runningPID(") }.map(\.0), [],
                "找进程(守卫): 每拍问「在不在跑」的认记下的进程号,漏报一次不当成退出")
    expectEqual(["pearDesktop", "lxMusic", "ytmRs"].filter { !sourceHas(file("MediaControlClient.swift"), "runningPID(PlaybackPlayer.\($0).bundleIdentifier) != nil") }, [],
                "找进程(守卫): Pear、洛雪、Aeri 的连接同样")
    MediaControlClient.noteReportingPID(4321, reportedBundleID: "test.copies")
    let noted = BrowserCopies.sessionPID(host: "test.copies")
    MediaControlClient.noteReportingPID(nil, reportedBundleID: "test.copies")
    expectEqual([noted, BrowserCopies.sessionPID(host: "test.copies")], [4321, nil], "几份浏览器: 会话进程号按来源记,没报就清掉")
}

/// 守卫:翻完标签页叫浏览器到前台,走系统认的写法。直接 `activate()` 在后台被系统拒掉(02 章决策 436)。
private func revealActivation() {
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
    func file(_ name: String) -> String { strippingCommentLines((try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8)) ?? "") }
    let reveal = sourceBody("public static func revealPlayingTab(bundleID: String, platformID: String) -> Bool {", in: file("BrowserPositionProbe.swift"))
    expectEqual([sourceCount(reveal, "BrowserActivation.bringToFront(pid:"), sourceCount(reveal, "activate(")], [2, 0],
                "叫到前台(守卫): 扩展和脚本事件两条路翻完都交给 BrowserActivation")
    expectEqual(sourceHas(reveal, "session: BrowserCopies.sessionPID(host: host)).first"), true, "叫到前台(守卫): 扩展那条路开着几份时取报会话的那份")
    let bring = sourceBody("static func bringToFront(pid: pid_t, bundleID: String) -> Bool {", in: file("BrowserActivation.swift"))
    expectEqual([sourceHas(bring, "configuration.activates = true"), sourceHas(bring, "NSWorkspace.shared.openApplication(at: url, configuration: configuration)"),
                 sourceHas(bring, "opened.processIdentifier != pid"), sourceCount(bring, ".activate(") == sourceCount(bring, "target.activate(from: ")],
                [true, true, true, true], "叫到前台(守卫): 经 openApplication,指名进程时带上发起方,不直接 activate()")
}

/// 守卫:LyrimuseCore 里按 bundle id 找进程都经 `PlayerProcess` / `MediaControlClient.runningPID`。`NSRunningApplication` 在后台线程上
/// 偶尔漏报正在跑的 App(02 章决策 429)。名单里是它们自己的实现,和漏一次不要紧的几处;数目只减不增。
private func processLookups() {
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore")
    let allowed = ["PlayerProcess.swift": 2, "MediaControlClient.swift": 2, "PlayerBundleAliases.swift": 1]
    var found: [String: Int] = [:]
    for case let url as URL in FileManager.default.enumerator(at: core, includingPropertiesForKeys: nil) ?? .init() where url.pathExtension == "swift" {
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("runningApplications(") else { continue }
        let count = sourceCount(strippingCommentLines(text), "runningApplications(withBundleIdentifier:")
        if count > 0 { found[url.lastPathComponent] = count }
    }
    expectEqual(found, allowed, "找进程(守卫): 不直接问 NSRunningApplication,经 PlayerProcess")
}

/// 守卫:读不到网页的浏览器(Dia、Opera)那道判断在每个该问它的地方都接着 —— 发事件的总入口、配对时的授权请求、两张卡的气泡和引导页。
private func unreadableBrowserWiring() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func file(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let blocked = "BrowserAutomationPermission.blocksPageReading(bundleID: "
    expectEqual(sourceHas(sourceBody("public static func copies(bundleID: String, family: BrowserAutomationPermission.Family, timeLimit: TimeInterval)",
                                     in: file("LyrimuseCore/Local/BrowserTabDriver.swift")), "guard !\(blocked)bundleID) else { return [] }"), true,
                "读不到网页(守卫): 按 bundle id 发事件的总入口先问")
    let pairing = file("lyrimuse/Settings/BrowserPairing.swift")
    expectEqual(sourceHas(pairing, "guard !\(blocked)bundleID),\nMusicAutomationPermission.isRunning(bundleID: bundleID) else { return }"), true,
                "读不到网页(守卫): 配对时不请求自动化授权")
    expectEqual(sourceHas(sourceBody("static func chooseFromApplications(", in: pairing), blocked), false,
                "读不到网页(守卫): 从应用程序里照样选得进来,不拒收")
    let settings = file("lyrimuse/SettingsView.swift")
    for body in ["private func browserPermissionPopover(", "private func trustedPlayerPopover(", "private func browserAvatarButton("] {
        expectEqual(sourceHas(sourceBody(body, in: settings), "BrowserPairing.pageReadingNote(forBundleID: bundleID,"), true,
                    "读不到网页(守卫): \(body) 带说明")
    }
    let popover = sourceBody("private func browserPermissionPopover(", in: settings)
    for gate in ["if unreadableNote == nil, !browserJSLikelyWorking(", "if unreadableNote == nil, browserJSLikelyWorking(",
                 "if unreadableNote == nil, automation != .authorized"] {
        expectEqual(sourceHas(popover, gate), true, "读不到网页(守卫): 气泡里开关指引、检测、授权都收起(\(gate))")
    }
    expectEqual(sourceHas(file("lyrimuse/OnboardingView.swift"), "BrowserPairing.pageReadingNote("), true, "读不到网页(守卫): 引导页带说明")
    expectEqual(sourceHas(popover, "ViewThatFits(in: .horizontal) {\nHStack {\nbrowserCheckButton(bundleID: bundleID)"), true,
                "浏览器气泡(守卫): 检测、打开两颗按钮并排放不下就上下排,译名长的语言不截断")
}

/// 守卫:会把退出的 App 重新启动的写法(osascript、`tell application`、JXA 的 `Application(…)`)只许出现在下面这些文件里,
/// 给浏览器发事件的代码一律走 `AppleEventBrowser`。加一个文件进来之前先看 02 章决策 424:要发的对象是浏览器、或者要连着发
/// 好几条的,用 `AppleEventTarget` 按进程号发。
private func noScriptsToBrowsers() {
    let allowed: [String: String] = [
        "LocalPlaybackSource.swift": "Spotify 曲目链接,一条",
        "PlayerQueryServer.swift": "Apple Music / Spotify / VOX / Kaset 的待播与模式,引擎要时才问",
        "PermissionDiagnostics.swift": "诊断页手动点的只读探测",
        "SwinsianPlayerInfo.swift": "Swinsian 读数", "VoxPlayerInfo.swift": "VOX 读数与封面",
        "AudirvanaPlayerInfo.swift": "Audirvana 读数与控制", "SpotifyPositionProbe.swift": "Spotify 位置",
        "AppleMusicLocalFile.swift": "Apple Music 当前文件", "MediaControlClient.swift": "各播放器读数的常驻 osascript",
        "MusicPlaybackController.swift": "播放控制,用户点了才发", "JXARunningApp.swift": "读数脚本的开头",
        "AppleEventTarget.swift": "头注里说明为什么不用",
    ]
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var found: Set<String> = [], browserScripts: [String] = []
    for target in ["LyrimuseCore", "LyrimuseCoreBase", "LyrimuseCoreLyrics", "lyrimuse"] {
        guard let walk = FileManager.default.enumerator(at: core.appendingPathComponent(target), includingPropertiesForKeys: nil) else { continue }
        for case let url as URL in walk where url.pathExtension == "swift" {
            guard let data = try? Data(contentsOf: url) else { continue }
            let markers = ["/usr/bin/osascript", "tell application", "Application(\"", "Application(Number(", "NSUserAppleScriptTask", "SBApplication"]
            guard markers.contains(where: { data.range(of: Data($0.utf8)) != nil }) else { continue }
            found.insert(url.lastPathComponent)
            let text = String(decoding: data, as: UTF8.self)
            for marker in ["execute (", "do JavaScript", "doJavaScript", "active tab", "com.google.Chrome", "BrowserAutomationPermission"]
            where allowed[url.lastPathComponent] != nil && text.split(separator: "\n").contains(where: {
                $0.contains(marker) && ($0.contains("tell ") || $0.contains("javascript \""))
            }) {
                browserScripts.append("\(url.lastPathComponent): \(marker)")
            }
        }
    }
    expectEqual(found.isEmpty, false, "不启动对方(守卫): 读得到源码")
    expectEqual(found.subtracting(allowed.keys).sorted(), [], "不启动对方(守卫): 名单之外的文件不用 osascript / tell application")
    expectEqual(browserScripts, [], "不启动对方(守卫): 名单里的文件也不给浏览器发脚本")
}
