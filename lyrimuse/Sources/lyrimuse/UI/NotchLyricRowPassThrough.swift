import AppKit
import LyrimuseCore
import QuartzCore

/// 灵动岛「悬停时淡化」(`AppSettings.notchFadeLyricRowOnHover`):稳态顶行以下那一截(歌词行、掉歌名条、横幅条)只显示、不接指针。
/// 指针压上来时整扇窗切成 `ignoresMouseEvents`,点击、滚动落到下层窗口,这一截整条淡下去露出底下的内容;指针离开这一截就恢复接收。
/// 见 05 章决策 121、124。
///
/// 穿透期间这扇窗收不到任何指针事件,SwiftUI 的悬停也就不来了:指针去哪由全局 / 本地监听器跟踪,再加一个低频兜底,
/// 监听器漏了事件也能及时退出。
///
/// `ignoresMouseEvents` 设过 true 之后再设回 false,AppKit 让整扇窗连透明处都接点击(没设过时透明像素的点击落到下层),
/// 没有公开接口回到没设过的样子,换前台、重新上屏也不行。所以第一次穿透结束后不再把整扇窗设回接点击,改成按指针位置
/// 显式管(`managesHitTesting`):在卡片上收点击、卡片外放过去,监听器从那以后窗口露着就装着(同经典悬浮窗),收起时卸;没穿透过的窗不装。
/// 见 05 章决策 126。
///
/// 岛屏上手指点按时指针不一定在卡片上,按指针位置管会把点按放过去:指针离开卡片 `renewDelay` 后请控制器换一扇没设过的新窗口
/// (`renewWindow`),点击重新按像素透明度分。见 05 章决策 223。
///
/// 淡化挂在 hosting view 的 layer 上(`CALayer.mask`),只在穿透期间存在。别改成 SwiftUI 里常驻的 `.mask`:灵动岛的逐字填色
/// 一直在动,常驻遮罩让整卡每帧多一次离屏合成;按条件挂又会换掉卡片的视图身份、重置里面的状态。
@MainActor
final class NotchLyricRowPassThrough {
    struct Hit {
        var region: NotchHoverHit.Region
        /// 只显示那一截的上沿(卡片局部 y);nil = 此刻整张卡都接指针。
        var bandTop: CGFloat?
        /// 卡片顶边离窗口顶边多远(悬空圆角岛的 `NotchIslandPlacement.topMargin`)。淡化遮罩从窗口顶边量,要加上它。
        var cardTop: CGFloat
    }

    private weak var window: NSWindow?
    private weak var hostView: NSView?
    /// 给一个屏幕坐标,按此刻的卡片矩形和形态判它落在哪一块。
    private let locate: (NSPoint) -> Hit?
    /// 指针离开只显示那一截时调,参数是它现在所在的那一块。
    private let onExit: (NotchHoverHit.Region) -> Void
    /// 显式管着点击时,指针在这一块上该不该换新窗口(`NotchIslandPlacement.renewsWindow`)。
    private let wantsRenewal: (NotchHoverHit.Region) -> Bool
    /// 换窗口,换了控制器会调 `replaceWindow(_:freshHitTesting:)`;此刻不能换就什么都不做,等下一次复查再排。
    private let renewWindow: () -> Void
    private var renewWork: DispatchWorkItem?
    /// 该换之后等多久才换:等淡回的动画和卡片收回的弹簧走完,指针来回擦过歌词行时也不必每次都换。
    private static let renewDelay: TimeInterval = 0.5

    private var monitors: [Any] = []
    private var fallbackTimer: Timer?
    private var maskLayer: CALayer?
    /// 顶行那一块,一直不透明。
    private var maskTop: CALayer?
    /// 只显示那一截,透明度在 1 与 `NotchPassThroughFade.opacity` 之间渐变。
    private var maskBand: CALayer?
    /// 上一次应用过的遮罩几何(宿主 bounds / 只显示那一截的上沿离窗口顶边多远)。4Hz 兜底每拍都调 `fade`,指针与卡片都没动时
    /// 几何一个数都不变 —— 这时不必再改一次遮罩、让 WindowServer 白重合成一遍整卡。
    private var appliedMaskGeometry: (bounds: CGSize, lineTop: CGFloat)?

    /// 兜底复查的间隔:指针移到本 App 别的窗口上时两个监听器都可能收不到。
    private static let fallbackInterval: TimeInterval = 0.25

    init(window: NSWindow?, hostView: NSView?, locate: @escaping (NSPoint) -> Hit?,
         onExit: @escaping (NotchHoverHit.Region) -> Void,
         wantsRenewal: @escaping (NotchHoverHit.Region) -> Bool, renewWindow: @escaping () -> Void) {
        self.window = window
        self.hostView = hostView
        self.locate = locate
        self.onExit = onExit
        self.wantsRenewal = wantsRenewal
        self.renewWindow = renewWindow
    }

    /// 正在穿透。
    private(set) var isActive = false
    /// 穿透过一次之后按指针位置显式管点击(见头注)。
    private(set) var managesHitTesting = false
    /// 挂起着(`suspend`):不进穿透、不装监听、不对点击收放。指针停在歌词行上时,少了这一道 `end()` 和卡片尺寸变化的复查
    /// 都会当场又 `begin()`,锁屏后一直跑着兜底定时器(05 章决策 224)。
    private(set) var isSuspended = false
    /// 指针监听器此刻装着(`debug/state` 报)。
    var monitorsInstalled: Bool { !monitors.isEmpty }
    /// 兜底定时器此刻在跑(`debug/state` 报)。
    var timerRunning: Bool { fallbackTimer != nil }

    /// 换了一扇窗口(`NotchLyricsWindowController.replacePanel`):指针监听、淡化遮罩、显式管点击照旧,只换管的那扇窗。
    /// `freshHitTesting` = 新窗口从没设过 `ignoresMouseEvents`,不用再管点击,监听也卸掉。
    func replaceWindow(_ window: NSWindow, freshHitTesting: Bool) {
        self.window = window
        guard freshHitTesting else { return }
        managesHitTesting = false
        cancelRenewal()
        removeMonitors()
    }

    /// 设了就拿它代替真指针(屏幕坐标,`debug/notch-pass-through`),只管这一次穿透。
    var debugPointer: NSPoint?
    /// 设了就一直拿它代替真指针(屏幕坐标,`debug/notch-pointer`),直到 `debug/notch-pass-through?off=1` 清掉。
    var stickyPointer: NSPoint?
    /// 指针此刻是调试链接假装的。
    var simulatesPointer: Bool { debugPointer != nil || stickyPointer != nil }

    private var pointer: NSPoint { debugPointer ?? stickyPointer ?? NSEvent.mouseLocation }

    func begin() {
        guard !isActive, !isSuspended, let window else { return }
        isActive = true
        cancelRenewal()
        window.ignoresMouseEvents = true
        installMonitors()
        let timer = Timer(timeInterval: Self.fallbackInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
        NotchLyricsWindowController.hoverLog.notice("pass-through begin")
        track()
    }

    /// 卡片尺寸或形态变了(展开、广告开始、换行高)时复查一次:指针没动也可能已经不在只显示那一截上了,
    /// 显式管点击时卡片的范围也跟着变。挂起时什么都不做。
    func refresh() {
        guard !isSuspended else { return }
        if managesHitTesting, window?.isVisible == true { installMonitors() }
        track()
    }

    func end() {
        guard isActive else { return }
        isActive = false
        // 模拟的那一点只管这一次穿透:留着的话下次真指针进来还按它判,退不出去。
        debugPointer = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        // 别设回 false:那样整扇窗连透明处都接点击(见头注)。从这里起按指针位置管。
        managesHitTesting = true
        syncHitTesting()
        unfade()
        NotchLyricsWindowController.hoverLog.notice("pass-through end")
    }

    /// 窗口收起(隐藏)或看不见(锁屏、屏保、熄屏)时调:退出穿透、卸监听,不然指针在哪动都唤醒 App。显式管点击照旧
    /// (回不去,见头注),重新上屏、重新看得见时宿主调 `resume()` 把监听装回来,两处都要调(05 章决策 185)。
    func suspend() {
        isSuspended = true
        end()
        cancelRenewal()
        removeMonitors()
    }

    /// 重新上屏、又看得见了:解除挂起,按此刻的指针位置对一次。没挂起时等于 `refresh()`。
    func resume() {
        isSuspended = false
        refresh()
    }

    /// 窗口收掉时调:退出穿透、卸监听。
    func stop() {
        isSuspended = true
        end()
        cancelRenewal()
        removeMonitors()
        managesHitTesting = false
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func cancelRenewal() {
        renewWork?.cancel()
        renewWork = nil
    }

    /// 该换就排一次换窗口(已经排着不重排),不该换就撤掉排着的。到点时再判一次。
    private func scheduleRenewal(region: NotchHoverHit.Region) {
        guard wantsRenewal(region) else {
            cancelRenewal()
            return
        }
        guard renewWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renewWork = nil
                guard self.managesHitTesting, !self.isActive, self.window?.isVisible == true,
                      let hit = self.locate(self.pointer), self.wantsRenewal(hit.region) else { return }
                self.renewWindow()
            }
        }
        renewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.renewDelay, execute: work)
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.track() }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// 不在穿透时:指针在卡片接指针的那块上收点击,在卡片外(透明区)放过去;落到只显示那一截就转去穿透
    /// (窗口放过点击时 SwiftUI 收不到悬停,只能在这里认)。
    private func syncHitTesting() {
        guard managesHitTesting, !isActive, !isSuspended, let window else { return }
        guard window.isVisible, let hit = locate(pointer) else {
            window.ignoresMouseEvents = true
            return
        }
        if hit.region == .passThrough, hit.bandTop != nil {
            begin()
            return
        }
        let ignores = hit.region == .outside
        if window.ignoresMouseEvents != ignores { window.ignoresMouseEvents = ignores }
        scheduleRenewal(region: hit.region)
    }

    private func track() {
        guard isActive else {
            syncHitTesting()
            return
        }
        guard window?.isVisible ?? false, let hit = locate(pointer) else {
            end()
            onExit(.outside)
            return
        }
        guard hit.region == .passThrough, let bandTop = hit.bandTop else {
            end()
            onExit(hit.region)
            return
        }
        fade(bandTop: bandTop, cardTop: hit.cardTop)
    }

    // MARK: - 淡化

    private func fade(bandTop: CGFloat, cardTop: CGFloat) {
        guard let hostView, let layer = hostView.layer else { return }
        let opening = maskLayer == nil
        if opening { installMask(on: layer) }
        // 几何和状态都没变、遮罩也已经淡到位:跳过。正在淡回(刚离开又压回来)时 `maskBand.opacity`
        // 模型值已经是 1,这里自然落不过判等,照旧接着淡下去。
        let geometry = (bounds: layer.bounds.size, lineTop: cardTop + bandTop)
        if !opening, let applied = appliedMaskGeometry, applied == geometry,
           abs((maskBand?.opacity ?? 0) - NotchPassThroughFade.opacity) < 0.001 {
            return
        }
        appliedMaskGeometry = geometry
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = layer.bounds
        maskLayer?.frame = bounds
        let split = NotchPassThroughFade.split(size: bounds.size, lineTop: geometry.lineTop, flipped: hostView.isFlipped)
        maskTop?.frame = split.top
        maskBand?.frame = split.band
        CATransaction.commit()
        // 正在淡回(刚离开又压回来)时模型值已经是 1,接着从当前样子淡下去。
        if opening || maskBand?.opacity != NotchPassThroughFade.opacity { animateBand(to: NotchPassThroughFade.opacity) }
    }

    private func installMask(on layer: CALayer) {
        let container = CALayer()
        let top = CALayer()
        top.backgroundColor = NSColor.black.cgColor
        let band = CALayer()
        band.backgroundColor = NSColor.black.cgColor
        container.addSublayer(top)
        container.addSublayer(band)
        layer.mask = container
        maskLayer = container
        maskTop = top
        maskBand = band
    }

    private func animateBand(to opacity: Float, completion: (() -> Void)? = nil) {
        guard let band = maskBand else { completion?(); return }
        CATransaction.begin()
        // 只走下面这条显式动画:独立 layer 改模型值会自带一条 0.25 秒的隐式动画,叠在一起淡完会先跳回一截再落下去。
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = band.presentation()?.opacity ?? band.opacity
        animation.toValue = opacity
        animation.duration = NotchPassThroughFade.duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        band.opacity = opacity
        band.add(animation, forKey: "fade")
        CATransaction.commit()
    }

    /// 淡回不透明之后才摘遮罩:直接摘掉会一下子跳回来。淡回途中又穿透了就接着用这一份。
    private func unfade() {
        guard let container = maskLayer else { return }
        animateBand(to: 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isActive, self.maskLayer === container else { return }
                self.hostView?.layer?.mask = nil
                self.maskLayer = nil
                self.maskTop = nil
                self.maskBand = nil
                self.appliedMaskGeometry = nil
            }
        }
    }
}
