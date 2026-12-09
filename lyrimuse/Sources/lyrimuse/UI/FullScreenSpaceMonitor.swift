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
///   每 `borderlessPollInterval` 秒补查一次。窗口清单是跟 WindowServer 的同步往返,前台 App 的进程号和激活策略要向系统服务取,
///   都在后台队列上问;主线程只拿 `frontmostApplication` 这个对象。见 04 章决策 130。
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
    /// 后台正在问前台 App 和窗口清单;这期间又要查的记一笔,问完再查一次(不堆积请求)。
    private var askingWindows = false
    private var askAgain = false
    /// 最近一次后台问到的前台 App(是 Lyrimuse 自己时为 nil),只给 `debug/state` 看。
    private(set) var lastFront: BorderlessFullScreen.Frontmost?
    var isPollingBorderless: Bool { borderlessTimer != nil }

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
    /// 前台 App 的 `processIdentifier` / `activationPolicy` 在后台读:读它们要同步等系统服务回话,别挪回主线程。
    private func refreshBorderless() {
        guard !askingWindows else {
            askAgain = true
            return
        }
        let app = NSWorkspace.shared.frontmostApplication
        let displays = NSScreen.screens.compactMap(Self.display(of:))
        let injected = injectedGameLayer
        askingWindows = true
        Self.windowServerQueue.async { [weak self] in
            let front = Self.frontmost(app)
            let layers = injected == nil && front?.isRegularApp != true
                ? [:] : Self.coveringLayers(front: front, displays: displays, injected: injected)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishAsking(layers, front: front, injected: injected) }
            }
        }
    }

    /// 在后台队列上调。前台是 Lyrimuse 自己时为 nil。
    private nonisolated static func frontmost(_ app: NSRunningApplication?) -> BorderlessFullScreen.Frontmost? {
        guard let app else { return nil }
        let pid = app.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return BorderlessFullScreen.Frontmost(pid: pid, isRegularApp: app.activationPolicy == .regular)
    }

    private func finishAsking(_ layers: [String: Int], front: BorderlessFullScreen.Frontmost?, injected: Int?) {
        askingWindows = false
        lastFront = front
        syncBorderlessPolling(watching: injected != nil || front?.isRegularApp == true)
        guard !askAgain else {
            askAgain = false
            refreshBorderless()
            return
        }
        applyBorderless(layers)
    }

    private func applyBorderless(_ layers: [String: Int]) {
        if layers != borderlessLayers { borderlessLayers = layers }
        publish()
    }

    /// 前台是别的普通 App(或有注入)时每 `borderlessPollInterval` 秒补查一次;前台换了的通知里重新决定开不开。
    private func syncBorderlessPolling(watching: Bool) {
        guard watching != (borderlessTimer != nil) else { return }
        borderlessTimer?.invalidate()
        borderlessTimer = nil
        guard watching else { return }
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
