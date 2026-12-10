import AppKit
import Combine
import LyrimuseCore

/// 各块屏幕此刻是不是被全屏占着,给灵动岛、悬浮歌词、迷你窗的「全屏时隐藏」和悬浮歌词、迷你窗的抬层用。两种全屏:
///
/// - 原生全屏:屏幕的当前 Space 是全屏 App(判据在 Core `FullScreenSpaces`,05 章决策 45)。只在切 Space、屏幕配置变化时
///   读一次。通知到达时系统的 Space 表偶尔还没换过来,所以每次通知之后再补读一次(`settleDelay`)。私有函数取不到数据时
///   按「没有全屏」算,也就是维持不隐藏。
/// - 无边框全屏:前台 App 有一扇窗口铺满这块屏、层级高于悬浮歌词(判据在 Core `BorderlessFullScreen`,04 章决策 118)。
///   前台 App 换了、切 Space、屏幕配置变化时当场查一次;同一个 App 在前台里进出全屏系统不发通知,前台是别的普通 App 时
///   每 `borderlessPollInterval` 秒补查一次。窗口清单是跟 WindowServer 的同步往返,在后台队列上问。
///
/// 每秒那一类补查只在**有人看结果**时跑(`setInterested`):没人关心全屏状态时停表,不白问 WindowServer。
/// 「只因全屏被藏着」的窗口也算消费者 —— 它得靠这条轮询才能在全屏退出去时被放回来。
@MainActor
final class FullScreenSpaceMonitor: ObservableObject {
    static let shared = FullScreenSpaceMonitor()

    /// 被全屏占着的屏幕标识(大写 UUID 串,或 `FullScreenSpaces.sharedSpacesIdentifier`):原生全屏的,加上无边框全屏的。
    @Published private(set) var fullScreenDisplays: Set<String> = []
    /// 被前台 App 无边框全屏盖着的屏幕标识(大写)→ 盖着它的窗口层级。先于 `fullScreenDisplays` 发布。
    @Published private(set) var borderlessLayers: [String: Int] = [:]
    /// `debug/fullscreen-game` 注入的假窗口层级:每块屏都当作被前台 App 这个层级的窗口铺满。nil = 没注入,看真实窗口。
    private(set) var injectedGameLayer: Int?

    private static let settleDelay: TimeInterval = 0.6
    static let borderlessPollInterval: TimeInterval = 2
    private static let windowServerQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.borderless-fullscreen", qos: .utility)
    /// 注入的假窗口算在这个进程名下(pid 0 是内核,不会有真窗口)。
    private static let injectedPID: Int32 = 0
    private var spaceDisplays: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    private var settleWork: DispatchWorkItem?
    private var borderlessTimer: Timer?
    /// 关心「是不是全屏」的消费者(弱引用):一个都没有时停掉 2s 补查。
    private var consumers: [ObjectIdentifier: Consumer] = [:]
    private final class Consumer {
        weak var object: AnyObject?
        init(_ object: AnyObject) { self.object = object }
    }
    /// 后台正在问窗口清单;这期间又要查的记一笔,问完再查一次(不堆积请求)。
    private var askingWindows = false
    private var askAgain = false
    /// 停表期间前台可能在同一 Space 进出无边框全屏;有消费者回来时先等一轮新结果再上屏。
    private var borderlessStale = false
    private var freshWaiters: [() -> Void] = []

    private init() {
        refresh()
        refreshBorderless()
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNowAndAfterSettle() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNowAndAfterSettle() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNowAndAfterSettle() }
        })
    }

    /// `debug/fullscreen-game?layer=`:当作前台 App 有一扇这个层级的窗口铺满每块屏;nil 撤掉。只给验证用。
    func injectGameWindow(layer: Int?) {
        injectedGameLayer = layer
        refreshBorderless()
    }

    /// 登记 / 注销一个消费者。窗口「全屏时隐藏」开着时它就一直算在内 —— 包括此刻正因全屏被藏着的那扇:
    /// 退出全屏得靠这条轮询把窗口放回来,不能因为「已经藏起来了」就不登记。
    func setInterested(_ consumer: AnyObject, _ interested: Bool) {
        let key = ObjectIdentifier(consumer)
        let had = hasConsumers
        if interested {
            consumers[key] = Consumer(consumer)
        } else {
            consumers[key] = nil
        }
        guard had != hasConsumers else { return }
        if hasConsumers {
            // 刚有人要看:当场查一次,别等下一拍。
            refreshBorderless()
        } else {
            if injectedGameLayer == nil { borderlessStale = true }
            syncBorderlessPolling(watching: false)
        }
    }

    /// 停表期间无边框全屏状态可能已陈旧:若新鲜返回 true(调用方可立刻上屏);否则挂起回调并在本轮查询回包后触发。
    func whenBorderlessFresh(_ action: @escaping @MainActor () -> Void) -> Bool {
        guard borderlessStale else { return true }
        freshWaiters.append(action)
        if !askingWindows { refreshBorderless() }
        return false
    }

    /// 还有活着的消费者吗。顺手清掉已释放的(消费者释放前没注销也不会让轮询一直跑)。
    private var hasConsumers: Bool {
        consumers = consumers.filter { $0.value.object != nil }
        return !consumers.isEmpty
    }

    /// `frame`(AppKit 坐标)所在那块屏(按交叠面积)上前台无边框全屏窗口的层级;没有是 nil。`layers` 传订阅收到的那份。
    static func borderlessLayer(for frame: NSRect, in layers: [String: Int]) -> Int? {
        guard !layers.isEmpty else { return nil }
        let screen = NSScreen.screens.max { a, b in
            let ia = a.frame.intersection(frame), ib = b.frame.intersection(frame)
            return ia.width * ia.height < ib.width * ib.height
        }
        guard let screen, screen.frame.intersects(frame), let id = ScreenIdentity.id(of: screen) else { return nil }
        return layers[id.uppercased()]
    }

    /// 这块屏幕此刻是否被全屏 App 占着。
    func covers(_ screen: NSScreen?) -> Bool {
        guard let screen else { return false }
        return FullScreenSpaces.covers(screenID: ScreenIdentity.id(of: screen),
                                       isMainScreen: screen == NSScreen.screens.first,
                                       fullScreenDisplays: fullScreenDisplays)
    }

    private func refreshNowAndAfterSettle() {
        refresh()
        refreshBorderless()
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.refreshBorderless()
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private func refresh() {
        let raw = Self.spaceFunctions.flatMap { mainConnection, copySpaces in
            copySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]]
        } ?? []
        spaceDisplays = FullScreenSpaces.fullScreenDisplays(in: raw)
        publish()
    }

    private func publish() {
        let next = spaceDisplays.union(borderlessLayers.keys)
        if next != fullScreenDisplays { fullScreenDisplays = next }
    }

    /// 查一次前台 App 的无边框全屏。前台是 Lyrimuse 自己或不是普通 App 时不问窗口清单,直接算没有;顺带决定要不要补查。
    private func refreshBorderless() {
        guard !askingWindows else {
            askAgain = true
            return
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication.flatMap { app in
            app.processIdentifier == own ? nil
                : BorderlessFullScreen.Frontmost(pid: app.processIdentifier, isRegularApp: app.activationPolicy == .regular)
        }
        let displays = NSScreen.screens.compactMap(Self.display(of:))
        let injected = injectedGameLayer
        syncBorderlessPolling(watching: injected != nil || front?.isRegularApp == true)
        if injected == nil, front?.isRegularApp != true {
            applyBorderless([:])
            return
        }
        askingWindows = true
        Self.windowServerQueue.async { [weak self] in
            let layers = Self.coveringLayers(front: front, displays: displays, injected: injected)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishAsking(layers) }
            }
        }
    }

    private func finishAsking(_ layers: [String: Int]) {
        askingWindows = false
        guard !askAgain else {
            askAgain = false
            refreshBorderless()
            return
        }
        applyBorderless(layers)
    }

    private func applyBorderless(_ layers: [String: Int]) {
        borderlessStale = false
        if layers != borderlessLayers { borderlessLayers = layers }
        publish()
        if !freshWaiters.isEmpty {
            let waiters = freshWaiters
            freshWaiters.removeAll()
            for waiter in waiters { waiter() }
        }
    }

    /// 前台是别的普通 App(或有注入)时每 `borderlessPollInterval` 秒补查一次;前台换了的通知里重新决定开不开。
    /// 没人关心全屏状态时不跑:窗口清单是跟 WindowServer 的同步往返,没人看结果就是白问
    ///(注入的调试假窗口例外 —— 验证要看它撤掉后的下一拍)。
    private func syncBorderlessPolling(watching: Bool) {
        let wanted = watching && (injectedGameLayer != nil || hasConsumers)
        guard wanted != (borderlessTimer != nil) else { return }
        borderlessTimer?.invalidate()
        borderlessTimer = nil
        guard wanted else { return }
        let timer = Timer(timeInterval: Self.borderlessPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshBorderless() }
        }
        timer.tolerance = Self.borderlessPollInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        borderlessTimer = timer
    }

    /// 在后台队列上调:窗口清单是跟 WindowServer 的同步往返。注入时不问,换成每块屏一扇铺满它的假窗口。
    private nonisolated static func coveringLayers(front: BorderlessFullScreen.Frontmost?,
                                                   displays: [BorderlessFullScreen.Display], injected: Int?) -> [String: Int] {
        if let injected {
            let windows = displays.map { BorderlessFullScreen.Window(pid: injectedPID, layer: injected, bounds: $0.bounds) }
            return BorderlessFullScreen.coveringLayers(
                windows: windows, frontmost: .init(pid: injectedPID, isRegularApp: true), displays: displays)
        }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return BorderlessFullScreen.coveringLayers(
            windows: BorderlessFullScreen.windows(fromWindowList: list), frontmost: front, displays: displays)
    }

    /// 屏幕在 CG 坐标里的矩形(`CGDisplayBounds`,跟窗口清单的边框同一套坐标)和刘海高度。
    private static func display(of screen: NSScreen) -> BorderlessFullScreen.Display? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let id = ScreenIdentity.id(of: screen) else { return nil }
        return BorderlessFullScreen.Display(id: id, bounds: CGDisplayBounds(CGDirectDisplayID(number.uint32Value)),
                                            topInset: screen.safeAreaInsets.top)
    }
}

// SkyLight 私有函数,运行时查找(同 BackgroundCursor):强链接的话系统哪天拿掉这两个符号,整个 App 启动时就被 dyld 拦下;
// 查不到时 refresh 按「没有全屏」算。返回值按 Copy 规则是 +1 引用,用 Unmanaged 接住再 takeRetainedValue;可能为 NULL。
extension FullScreenSpaceMonitor {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let spaceFunctions: (MainConnectionID, CopyManagedDisplaySpaces)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let main = dlsym(handle, "CGSMainConnectionID"),
              let copy = dlsym(handle, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(main, to: MainConnectionID.self), unsafeBitCast(copy, to: CopyManagedDisplaySpaces.self))
    }()
}
