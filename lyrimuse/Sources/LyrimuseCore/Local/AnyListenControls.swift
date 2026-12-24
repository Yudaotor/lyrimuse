import AppKit
import ApplicationServices
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// any-listen 网页界面上的键:焦点被别的 App 占着时的上一首 / 播放暂停 / 下一首、「收藏」、播放顺序。它没有脚本接口,菜单栏只有窗口、
/// 编辑;托盘菜单默认关着。它是 Electron 应用,网页树要对 App 元素设 `AXManualAccessibility` 才建,设上之后约 2.1 秒建好,关掉就拆。
/// 它窗口被整个挡住时页面不更新,这时才设树建不出来:每个进程第一次看到它在报就设上(`prepareTree`),之后不再关回去;
/// 按键时树不在再设一次、等它建好。树从没建好过、窗口又被整个盖住时按不了:失焦控制画灰(`treeUnreachable`),按了也立刻回,
/// 不在命令队列上空等。不激活它、不发按键。
///
/// 认键只按 aria-label(它界面简体、繁体、英文三套写法都认,`Labels`):
/// - 播放控制:同一层里挨着的三颗键依次是「上一曲」「播放 / 暂停」「下一曲」(`transportStart`)。设置页的快捷键列表里也有这几个名字,
///   但排法不同、在列表里(类名 `list-item`),不会认成播放条;歌曲详情页开着时它的页脚另有一组,按哪组都一样。
/// - 收藏:播放条那一层里描述是「收藏歌曲」/「取消收藏」的那颗。描述会落后于它的真实状态,状态只看库;按完等库里「我喜欢」真的变了才算到。
/// - 播放顺序:描述是档名的那颗;按下弹出五档,按要的那一档,它自己收起弹层。按完等 config.json 真的变了才算到。
/// 描述、弹层在它窗口被盖住时会落后几秒到几分钟(页面按后台节流跑),状态一律看它的库和 config.json,不看描述;
/// 窗口整个被盖住(几扇拼起来盖满也算)时弹层弹不出来,播放顺序不写。
/// 音量键弹出的滑块按得动,但那个弹层只在鼠标移开时收起,按完会一直挂在它窗口里,音量只读不写。见 02 章决策 327。
public enum AnyListenControls {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "anylisten")
    public static let bundleID = PlaybackPlayer.anyListen.bundleIdentifier

    /// 设上 `AXManualAccessibility` 之后等网页树建好最多多久(实测约 2.1 秒)。
    static let treeWait: TimeInterval = 3.5
    /// 按完等状态变过来:最多等这么久、隔这么久看一次。
    static let confirmWait: TimeInterval = 2.5
    static let confirmPollInterval: TimeInterval = 0.1
    /// 按下播放顺序键之后最多等多久(弹层进网页树、按下那一档、设置写盘);按下那一档之后等设置变过来多久。
    static let modeWait: TimeInterval = 6
    static let optionSettle: TimeInterval = 1

    /// 它界面三种语言里这几颗键的 aria-label(取自它 0.10.1 的语言包,繁体旧版与新版的收藏写法都收)。
    public enum Labels {
        public static let previous: Set<String> = ["上一曲", "Previous song"]
        public static let next: Set<String> = ["下一曲", "Next song"]
        public static let playPause: Set<String> = ["播放", "暂停", "暫停", "Play", "Pause"]
        public static let collect: Set<String> = ["收藏歌曲", "加入最愛", "Favorite songs"]
        public static let uncollect: Set<String> = ["取消收藏", "從最愛移出", "Cancel favorites"]
        /// 播放顺序五档:`player.togglePlayMethod` 的值 → 三种语言的档名。
        public static let playMethods: [String: Set<String>] = [
            "listLoop": ["列表循环", "清單循環", "List loop"],
            "random": ["列表随机", "清單隨機", "List random"],
            "list": ["顺序播放", "順序播放", "Play sequentially"],
            "singleLoop": ["单曲循环", "單曲循環", "Single loop"],
            "none": ["禁用歌曲切换", "停用歌曲切換", "Disable song switching"],
        ]
    }

    /// 一组兄弟元素(按出现顺序,`labels` 是各自的描述,`inList` 是不是快捷键列表里那种列表项)里播放控制那三颗键从第几颗起;
    /// 没有「上一曲、播放 / 暂停、下一曲」挨着的三颗为 nil。纯函数,selftest 覆盖。
    public static func transportStart(labels: [String], inList: [Bool]) -> Int? {
        guard labels.count >= 3, inList.count == labels.count else { return nil }
        return (0...(labels.count - 3)).first { i in
            !inList[i] && !inList[i + 1] && !inList[i + 2]
                && Labels.previous.contains(labels[i]) && Labels.playPause.contains(labels[i + 1]) && Labels.next.contains(labels[i + 2])
        }
    }

    /// 播放控制 → 三颗键里第几颗。
    public static func offset(of command: PlaybackMenuControl.Command) -> Int {
        switch command {
        case .previousTrack: return 0
        case .playPause: return 1
        case .nextTrack: return 2
        }
    }

    /// 收藏键的描述 → 收藏了没有;认不出为 nil。纯函数,selftest 覆盖。
    public static func favorited(heartLabel: String) -> Bool? {
        if Labels.uncollect.contains(heartLabel) { return true }
        if Labels.collect.contains(heartLabel) { return false }
        return nil
    }

    /// 播放顺序键(或弹层里那一档)的描述 → `player.togglePlayMethod` 的值;认不出为 nil。纯函数,selftest 覆盖。
    public static func playMethod(label: String) -> String? {
        Labels.playMethods.first { $0.value.contains(label) }?.key
    }

    // MARK: 按键

    /// 按得动它网页上的键(辅助功能权限放行了它)。没有时收藏、播放顺序两颗键不显示,失焦控制回 `.notTrusted`。
    public static var canWrite: Bool { AccessibilityAccess.allows(bundleID) }

    /// 读写一次只走一个:按收藏、换播放顺序都要先读再按,叠在一起会按错。
    private static let lock = NSLock()
    /// 换播放顺序一次只走一个(等弹层的这几秒只持它,不持 `lock`)。
    private static let modeLock = NSLock()
    /// 给哪个进程设过 `AXManualAccessibility`(只用来每个进程记一行日志;它读不回这个属性,树在不在看 `ready`)。
    nonisolated(unsafe) private static var enabledPID: pid_t?

    /// 按播放条上的一项播放控制。只回报 AXPress 送没送出,不等播放状态变(由下一拍轮询读回)。会阻塞(第一次最多 `treeWait`),
    /// 别在主线程调;由 `PlaybackMenuControl.press` 转来,排在播放控制的命令队列里。
    public static func press(_ command: PlaybackMenuControl.Command) -> PlaybackMenuControl.Outcome {
        guard AXIsProcessTrusted() else { return .notTrusted }
        if AccessibilityAccess.refuses(bundleID: bundleID) { return .notTrusted }
        lock.lock()
        defer { lock.unlock() }
        if unreachableNow() { return .menuUnavailable }
        guard let ax = tree(ready: { playBar($0) != nil }) else {
            return MenuBarAX.application(bundleID: bundleID) == nil ? .playerNotRunning : .menuUnavailable
        }
        guard let bar = playBar(ax) else { return .menuUnavailable }
        let result = AXUIElementPerformAction(bar.transport[offset(of: command)], kAXPressAction as CFString)
        return result == .success ? .pressed : .pressFailed(code: result.rawValue)
    }

    /// 设成收藏 / 不收藏,返回到没到。先按库里的状态判要不要按;按完 `confirmWait` 内库里「我喜欢」变过来才算到。
    /// 收藏键的描述只用来认出这颗键,不拿来判状态:它窗口在后台时网页树里的描述跟不上,按完一下还是旧的,库是准的。
    /// 会阻塞,别在主线程调。
    /// `shown` 是点的时候屏上那一首,在放的已经换了就不按(见 `FavoriteTrackCheck`)。
    public static func setFavorited(_ value: Bool, shown: PlaybackStateFile.Tags?) -> FavoriteWriteResult {
        guard AXIsProcessTrusted() else { return .ignored }
        lock.lock()
        defer { lock.unlock() }
        return MenuTitleFavorite.attempt(value, stillSame: { FavoriteTrackCheck.stillPlaying(shown, player: .anyListen) }, read: { AnyListenPlayerInfo.readFavorited() }, press: {
            guard !unreachableNow(), let ax = tree(ready: { playBar($0)?.heart != nil }), let heart = playBar(ax)?.heart else { return false }
            return AXUIElementPerformAction(heart, kAXPressAction as CFString) == .success
        }, polls: Int(confirmWait / confirmPollInterval), interval: confirmPollInterval)
    }

    /// 切到某个播放模式,返回到没到:按播放顺序键弹出五档、按要的那一档,config.json 里的播放顺序变过来才算到。已经是这一档不按。
    /// 弹层靠它页面里一个 0.1 秒的定时器弹出;它窗口被别的窗口整个盖住时页面按后台节流,那个定时器一分多钟都不走,
    /// 按下去的弹层要等它窗口露出来才弹。所以窗口整个被盖住时不按、直接回没写成(`mainWindowCovered`),免得它窗口露出来时
    /// 莫名弹着一个弹层。没盖住时在 `modeWait` 内每找到一次要的那一档就按一下、等 `optionSettle` 看设置变没变(收起之后
    /// 旧弹层还会留在树里一会儿,按了不生效);弹层一直没出来就再按一次播放顺序键,把挂着的那次开合抵消掉(页面里两次按序执行)。
    /// 等弹层时只持 `modeLock`,不挡播放控制和收藏。会阻塞,别在主线程调。
    public static func setMode(_ mode: MusicPlaybackController.MusicPlaybackMode) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let target = AnyListenPlayerInfo.playMethod(for: mode)
        func reached() -> Bool { AnyListenPlayerInfo.currentSettings()?.mode == mode }
        modeLock.lock()
        defer { modeLock.unlock() }
        if reached() { return true }
        if let pid = PlayerProcess.pid(bundleID: bundleID), mainWindowCovered(pid: pid) {
            logger.notice("any-listen: its window is covered by other windows, play mode \(target, privacy: .public) not written")
            return false
        }
        lock.lock()
        let opened = tree(ready: { playBar($0)?.mode != nil }).flatMap { ax in
            playBar(ax)?.mode.flatMap { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success ? ax : nil }
        }
        lock.unlock()
        guard let ax = opened else { return false }
        let deadline = Date().addingTimeInterval(modeWait)
        var presses = 0
        while Date() < deadline {
            lock.lock()
            let pressed = popupOption(ax, playMethod: target).map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
            lock.unlock()
            if pressed {
                presses += 1
                if MenuBarAX.waitFor(true, polls: Int(optionSettle / confirmPollInterval), interval: confirmPollInterval, read: { reached() }) {
                    return true
                }
            } else {
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        if presses == 0 {
            lock.lock()
            let cancelled = playBar(ax)?.mode.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
            lock.unlock()
            logger.notice("any-listen: play-mode popup never showed, pressed the mode button again to cancel it (\(cancelled ? "sent" : "failed", privacy: .public))")
        }
        logger.notice("any-listen: play mode \(target, privacy: .public) not reached (option pressed \(presses) times)")
        return reached()
    }

    /// 设过 `AXManualAccessibility` 的进程(`prepareTree` 用,跟 `lock` 分开:按键那边可能正等着树,别让每拍读快照跟着等)。
    private static let preparedPID = OSAllocatedUnfairLock<pid_t?>(initialState: nil)

    /// 每个进程第一次看到它在报时就设上 `AXManualAccessibility`、不等树建好。它窗口被别的窗口整个挡住时页面不更新,这时才设
    /// 网页树一直建不出来;趁它刚打开、窗口还在屏上时设上,树建好之后窗口再被挡住也还在,按键照样管用。在读快照的后台线程上调。
    public static func prepareTree() {
        // 进程号按内核核过的(`PlayerProcess`):后台线程上 `NSRunningApplication` 会留着刚退出那一份,重开后认不出新进程。
        guard AXIsProcessTrusted(), let pid = PlayerProcess.pid(bundleID: bundleID) else { return }
        guard preparedPID.withLock({ firstSighting(of: pid, previous: &$0) }) else { return }
        let result = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        logger.notice("any-listen: AXManualAccessibility set early for pid \(pid), result \(result.rawValue)")
    }

    /// 这个进程是不是头一回看到(记下它)。同一个进程别再设 `AXManualAccessibility`:再设一次它把树拆了重建。纯函数,selftest 覆盖。
    public static func firstSighting(of pid: pid_t, previous: inout pid_t?) -> Bool {
        defer { previous = pid }
        return previous != pid
    }

    // MARK: 网页树够不够得着

    /// 网页树建好过(找到过播放条)的进程。
    private static let builtPID = OSAllocatedUnfairLock<pid_t?>(initialState: nil)
    /// 最近一次 `refreshTreeState` 的结论和时刻。
    private static let unreachableState = OSAllocatedUnfairLock<(at: Date, value: Bool)?>(initialState: nil)
    /// `refreshTreeState` 最多隔多久算一次。
    static let treeStateInterval: TimeInterval = 1
    /// 后台找播放条接连落空的次数和下次再找的时刻(按进程记;找到、换了进程清零)。
    private static let playBarSearch = OSAllocatedUnfairLock<(pid: pid_t, misses: Int, next: Date)?>(initialState: nil)

    /// 后台找播放条接连落空 `misses` 次之后隔多久再找:前 3 次照每秒(设上 `AXManualAccessibility` 之后约 2 秒才建好),之后 5 秒,
    /// 10 次以上 30 秒。树建好了却认不出播放条(它改了按钮的 aria-label、换了结构)时整棵树每次遍历都是几千次跨进程调用,
    /// 不能每秒一遍。纯函数,selftest 覆盖。见 02 章决策 333。
    public static func playBarSearchBackoff(misses: Int) -> TimeInterval {
        misses < 3 ? treeStateInterval : misses < 10 ? 5 : 30
    }

    /// 按不了它网页上的键:这个进程的网页树从没建好过,窗口又被整个盖住(这时设上 `AXManualAccessibility` 也建不出来)。纯函数,selftest 覆盖。
    public static func treeUnreachable(builtPID: pid_t?, pid: pid_t, covered: Bool) -> Bool {
        builtPID != pid && covered
    }

    /// 在读快照的后台线程上调(紧跟 `prepareTree`):树没建好过时看一眼建好没有、窗口盖没盖住,记下 `treeUnreachable`。
    /// `treeStateInterval` 内只算一次;没有辅助功能权限、它没在跑时清掉。
    public static func refreshTreeState(now: Date = Date()) {
        guard AXIsProcessTrusted(), let pid = PlayerProcess.pid(bundleID: bundleID) else {
            unreachableState.withLock { $0 = nil }
            return
        }
        if let last = unreachableState.withLock({ $0 }), now.timeIntervalSince(last.at) >= 0,
           now.timeIntervalSince(last.at) < treeStateInterval { return }
        let value = unreachable(pid: pid, now: now, backoff: true)
        unreachableState.withLock { $0 = (now, value) }
    }

    /// 最近一次 `refreshTreeState` 的结论,不读界面(主线程判画不画灰用)。没算过为 false。
    public static func treeUnreachableNow() -> Bool { unreachableState.withLock { $0?.value ?? false } }

    /// 当场判一次 `treeUnreachable`(会读窗口列表;窗口被盖住、树没建好过时才找播放条)。`backoff`:后台每秒那一拍按
    /// `playBarSearchBackoff` 退避找播放条,退避期间按没找到算;按键前当场判时不退避。
    private static func unreachable(pid: pid_t, now: Date = Date(), backoff: Bool = false) -> Bool {
        var built = builtPID.withLock { $0 }
        guard built != pid, mainWindowCovered(pid: pid) else { return false }
        let due = !backoff || playBarSearch.withLock { s in s.map { $0.pid != pid || now >= $0.next } ?? true }
        if due, let ax = MenuBarAX.application(bundleID: bundleID) {
            if playBar(ax) != nil {
                builtPID.withLock { $0 = pid }
                playBarSearch.withLock { $0 = nil }
                built = pid
            } else if backoff {
                let misses = playBarSearch.withLock { s -> Int in
                    let misses = (s?.pid == pid ? s!.misses : 0) + 1
                    s = (pid, misses, now.addingTimeInterval(playBarSearchBackoff(misses: misses)))
                    return misses
                }
                if misses == 3 {
                    logger.notice("any-listen: its play bar not found in the web tree 3 times in a row, searching less often")
                }
            }
        }
        return treeUnreachable(builtPID: built, pid: pid, covered: true)
    }

    /// 按键前当场判:够不着就记一行、调用方立刻回。调用方持 `lock`。
    private static func unreachableNow() -> Bool {
        guard let pid = PlayerProcess.pid(bundleID: bundleID), unreachable(pid: pid) else { return false }
        unreachableState.withLock { $0 = (Date(), true) }
        logger.notice("any-listen: web tree never built and its window is covered, not pressing")
        return true
    }

    /// 窗口在屏上的矩形(左上角原点)和它属于哪个进程,按从前到后排(`CGWindowListCopyWindowInfo` 的顺序)。
    public struct ScreenWindow: Equatable, Sendable {
        public var pid: pid_t
        public var bounds: CGRect
        public init(pid: pid_t, bounds: CGRect) {
            self.pid = pid
            self.bounds = bounds
        }
    }

    /// 主窗口露出来的面积不到这么多(平方点)算被盖住。
    static let uncoveredAreaMin: CGFloat = 4

    /// `pid` 的主窗口有没有被排在它前面的别家窗口盖满(几扇拼起来盖满也算;同一个进程的窗口不算);找不到它的主窗口按盖住算。
    /// 主窗口:给了 `mainBounds`(网页树里的主窗口位置)时是位置对得上的那扇,屏上没有对得上的(最小化、在别的桌面空间)按盖住算,
    /// 不退回别的窗口;没给时是它最前面那扇高过 100 点的。它的桌面歌词窗口也是它的窗口、可能排在主窗口前面,只按位置认主窗口。
    /// 纯函数,selftest 覆盖。见 02 章决策 331、333。
    public static func mainWindowCovered(pid: pid_t, windows: [ScreenWindow], mainBounds: CGRect? = nil) -> Bool {
        let mine = windows.indices.filter { windows[$0].pid == pid }
        let found: Int?
        if let main = mainBounds {
            found = mine.first { abs(windows[$0].bounds.minX - main.minX) <= 2 && abs(windows[$0].bounds.minY - main.minY) <= 2
                && abs(windows[$0].bounds.width - main.width) <= 2 && abs(windows[$0].bounds.height - main.height) <= 2 }
        } else {
            found = mine.first(where: { windows[$0].bounds.height > 100 })
        }
        guard let index = found else { return true }
        let covers = windows[..<index].filter { $0.pid != pid }.map(\.bounds)
        return uncoveredArea(of: windows[index].bounds, minus: covers) < uncoveredAreaMin
    }

    /// `rect` 减掉 `covers` 之后还剩多少面积。纯函数,selftest 覆盖。
    public static func uncoveredArea(of rect: CGRect, minus covers: [CGRect]) -> CGFloat {
        var pieces = [rect]
        for cover in covers {
            pieces = pieces.flatMap { piece -> [CGRect] in
                let hit = piece.intersection(cover)
                guard !hit.isNull, hit.width > 0, hit.height > 0 else { return [piece] }
                var rest: [CGRect] = []
                if hit.minY > piece.minY { rest.append(CGRect(x: piece.minX, y: piece.minY, width: piece.width, height: hit.minY - piece.minY)) }
                if hit.maxY < piece.maxY { rest.append(CGRect(x: piece.minX, y: hit.maxY, width: piece.width, height: piece.maxY - hit.maxY)) }
                if hit.minX > piece.minX { rest.append(CGRect(x: piece.minX, y: hit.minY, width: hit.minX - piece.minX, height: hit.height)) }
                if hit.maxX < piece.maxX { rest.append(CGRect(x: hit.maxX, y: hit.minY, width: piece.maxX - hit.maxX, height: hit.height)) }
                return rest
            }
            if pieces.isEmpty { return 0 }
        }
        return pieces.reduce(0) { $0 + $1.width * $1.height }
    }

    /// 按此刻屏上的普通窗口(第 0 层、不透明)判 `mainWindowCovered`,主窗口按网页树里的主窗口位置认。读窗口位置不要权限。
    static func mainWindowCovered(pid: pid_t) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = info.compactMap { w -> ScreenWindow? in
            guard (w[kCGWindowLayer as String] as? Int) == 0, ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
                  let owner = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return nil }
            return ScreenWindow(pid: owner, bounds: rect)
        }
        return mainWindowCovered(pid: pid, windows: windows, mainBounds: axMainWindowFrame(pid: pid))
    }

    /// 它网页树里主窗口的位置(左上角原点,同 `CGWindowListCopyWindowInfo`);读不到为 nil。
    private static func axMainWindowFrame(pid: pid_t) -> CGRect? {
        var main: AnyObject?
        guard AXUIElementCopyAttributeValue(MenuBarAX.timed(AXUIElementCreateApplication(pid)), kAXMainWindowAttribute as CFString, &main) == .success,
              let main, CFGetTypeID(main) == AXUIElementGetTypeID() else { return nil }
        let window = MenuBarAX.timed(main as! AXUIElement)
        var position: AnyObject?, size: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    /// 网页树在的时候交出 App 元素:`ready` 成立直接用;播放条在、只是 `ready` 要的那颗键这一刻没找到,也直接交出(由调用方判);
    /// 连播放条都没有才设上 `AXManualAccessibility`、等到 `ready` 或超时。树在的时候别再设:再设一次它会把树拆了重建,
    /// 又要等 2 秒多。没在跑为 nil。调用方持 `lock`。
    private static func tree(ready: (AXUIElement) -> Bool) -> AXUIElement? {
        guard let pid = PlayerProcess.pid(bundleID: bundleID), let ax = MenuBarAX.application(bundleID: bundleID) else { return nil }
        if ready(ax) || playBar(ax) != nil {
            builtPID.withLock { $0 = pid }
            return ax
        }
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let started = Date()
        var isReady = false
        while !isReady, Date().timeIntervalSince(started) < treeWait {
            Thread.sleep(forTimeInterval: 0.05)
            isReady = ready(ax)
        }
        let waited = Date().timeIntervalSince(started)
        if isReady { builtPID.withLock { $0 = pid } }
        if enabledPID != pid || !isReady {
            enabledPID = pid
            logger.notice("any-listen: AXManualAccessibility on, web tree \(isReady ? "ready" : "not ready", privacy: .public) after \(waited, format: .fixed(precision: 2))s")
        }
        return ax
    }

    /// 播放条:三颗播放控制键,和同一层(三颗键的父层,及它底下几层)里的收藏键、播放顺序键。
    private struct PlayBar {
        var transport: [AXUIElement]
        var heart: AXUIElement?
        var mode: AXUIElement?
    }

    private static func playBar(_ ax: AXUIElement) -> PlayBar? {
        for window in MenuBarAX.children(ax, attribute: kAXWindowsAttribute) {
            if let bar = findPlayBar(window, depth: 0) { return bar }
        }
        return nil
    }

    private static func findPlayBar(_ e: AXUIElement, depth: Int) -> PlayBar? {
        guard depth < 40 else { return nil }
        let children = MenuBarAX.children(e)
        let labels = children.map(label)
        if let start = transportStart(labels: labels, inList: children.map(isListItem)) {
            var bar = PlayBar(transport: Array(children[start..<(start + 3)]))
            scan(e, depth: 0) { el in
                let l = label(el)
                if bar.heart == nil, favorited(heartLabel: l) != nil { bar.heart = el }
                if bar.mode == nil, playMethod(label: l) != nil, MenuBarAX.string(el, kAXRoleAttribute) == kAXButtonRole { bar.mode = el }
            }
            return bar
        }
        for child in children {
            if let bar = findPlayBar(child, depth: depth + 1) { return bar }
        }
        return nil
    }

    /// 播放条那一层往下几层里逐个看(收藏、播放顺序键在右侧那一组里)。
    private static func scan(_ e: AXUIElement, depth: Int, _ visit: (AXUIElement) -> Void) {
        guard depth < 4 else { return }
        for child in MenuBarAX.children(e) {
            visit(child)
            scan(child, depth: depth + 1, visit)
        }
    }

    /// 弹出的五档里 `playMethod` 那一档的键(弹层挂在网页根上,类名 `popup-content`)。
    private static func popupOption(_ ax: AXUIElement, playMethod target: String) -> AXUIElement? {
        func find(_ e: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 40 else { return nil }
            // 弹层可能不止一个(音量、速度的弹层鼠标没移开过就一直挂着),每个都看。
            if classes(e).contains("popup-content") {
                return MenuBarAX.children(e).first { playMethod(label: label($0)) == target }
            }
            for child in MenuBarAX.children(e) {
                if let hit = find(child, depth: depth + 1) { return hit }
            }
            return nil
        }
        for window in MenuBarAX.children(ax, attribute: kAXWindowsAttribute) {
            if let hit = find(window, depth: 0) { return hit }
        }
        return nil
    }

    private static func label(_ e: AXUIElement) -> String {
        MenuBarAX.string(e, kAXDescriptionAttribute) ?? MenuBarAX.string(e, kAXTitleAttribute) ?? ""
    }

    private static func isListItem(_ e: AXUIElement) -> Bool { classes(e).contains("list-item") }

    private static func classes(_ e: AXUIElement) -> [String] {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(e, "AXDOMClassList" as CFString, &value)
        return (value as? [String]) ?? []
    }
}
