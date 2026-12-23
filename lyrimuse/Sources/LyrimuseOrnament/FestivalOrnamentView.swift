import AppKit
import LyrimuseCoreBase

/// 摆件的宿主:位图放后台画、画好了挂上来,把指针和点击交给 `FestivalOrnament`,播完按时收尾。
/// 换节日、换深浅外观、换档、窗口看不见、从窗口上摘下来,正在播的都当场收干净。
public final class FestivalOrnamentView: NSView {
    private static let paintQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.festival-ornament", qos: .userInitiated)

    /// 点了一下之后调,告诉这一下算什么。
    public var onClick: (FestivalOrnament.Click) -> Void = { _ in }
    /// 画好挂上来的那件,还没画好、收掉之后是 nil。
    public private(set) var ornament: FestivalOrnament?
    private var festival: SeasonalEasterEgg.Festival?
    private var fit = SeasonalEasterEgg.SidebarOrnamentFit.full
    private var windowVisible = true
    private var reduceMotion = false
    /// 正在后台画哪一件;画完对不上(期间又换了)就扔掉。
    private var painting: (festival: SeasonalEasterEgg.Festival, dark: Bool)?
    private var ending: DispatchWorkItem?
    /// 最近一次画位图(后台)、搭图层(主线程)各花了多少毫秒,`debug/state` 读。
    private var paintMilliseconds = 0.0
    private var mountMilliseconds = 0.0

    public override var isFlipped: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func update(festival: SeasonalEasterEgg.Festival, fit: SeasonalEasterEgg.SidebarOrnamentFit, windowVisible: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if fit != self.fit || !windowVisible { settle() }
        self.windowVisible = windowVisible
        if fit != self.fit {
            self.fit = fit
            needsLayout = true
        }
        self.festival = festival
        repaint()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaint()
    }

    /// 要的那件跟手上这件(或正在画的那件)不是同一张就在后台画一张。旧的先留着,换节日时先收掉。
    private func repaint() {
        guard let festival else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let ornament, ornament.art.festival != festival { remove() }
        if let painting, painting == (festival, dark) { return }
        painting = nil
        if let ornament, ornament.art.dark == dark { return }
        painting = (festival, dark)
        Self.paintQueue.async { [weak self] in
            let began = CACurrentMediaTime()
            let art = FestivalOrnament.paint(festival, dark: dark)
            let spent = (CACurrentMediaTime() - began) * 1000
            DispatchQueue.main.async {
                guard let self, let painting = self.painting, painting == (festival, dark) else { return }
                self.painting = nil
                self.paintMilliseconds = spent
                self.mount(art)
            }
        }
    }

    private func mount(_ art: FestivalOrnament.Art) {
        let began = CACurrentMediaTime()
        remove()
        let made = FestivalOrnament(art)
        made.root.anchorPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(made.root)
        ornament = made
        place()
        updateTrackingAreas()
        mountMilliseconds = (CACurrentMediaTime() - began) * 1000
    }

    private func remove() {
        settle()
        ornament?.root.removeFromSuperlayer()
        ornament = nil
    }

    /// 从侧栏上摘下来:图层和位图都放掉。
    public func clear() {
        painting = nil
        festival = nil
        remove()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return settle() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
    }

    public override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard let root = ornament?.root else { return }
        let scale = CGFloat(fit.scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        root.position = CGPoint(x: bounds.midX, y: bounds.maxY)
        CATransaction.commit()
    }

    // MARK: 指针

    /// 接点击和悬停的范围:只圈着摆件本身。
    public var hotspotRect: NSRect {
        guard ornament != nil else { return .zero }
        let scale = CGFloat(fit.scale), hot = FestivalOrnament.hotspot, size = FestivalOrnament.size
        return NSRect(x: bounds.midX + (hot.minX - size.width / 2) * scale, y: bounds.maxY + (hot.minY - size.height) * scale,
                      width: hot.width * scale, height: hot.height * scale).intersection(bounds)
    }

    /// 摆件以外一律不认,点击和滚动照常落到下面的侧栏列表。
    /// 不改 `acceptsFirstMouse`:窗口不在前台时第一下只把窗口带到前面,跟侧栏里别的行一样。
    public override func hitTest(_ point: NSPoint) -> NSView? {
        hotspotRect.contains(convert(point, from: superview)) ? self : nil
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard !hotspotRect.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: hotspotRect, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    public override func mouseEntered(with event: NSEvent) { ornament?.pointer(inside: true, reduced: reduceMotion) }
    public override func mouseExited(with event: NSEvent) { ornament?.pointer(inside: false, reduced: reduceMotion) }
    /// 窗口不再是 key 时指针区域跟着停用,不会再收到移出。
    @objc private func windowResignedKey() { ornament?.pointer(inside: false, reduced: reduceMotion) }
    public override func mouseDown(with event: NSEvent) { click(reduced: reduceMotion) }

    private func click(reduced: Bool) {
        guard windowVisible, let ornament else { return }
        let click = ornament.click(reduced: reduced)
        onClick(click)
        guard click != .ignored else { return }
        ending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.ornament?.finish(reduced: self.reduceMotion)
        }
        ending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, ornament.endsAt - CACurrentMediaTime()) + 0.3, execute: work)
    }

    /// 当场回到静止:正在播的停掉,粒子和动画收干净。
    private func settle() {
        ending?.cancel()
        ending = nil
        ornament?.reset()
    }

    // MARK: 调试

    public func perform(_ act: SeasonalEasterEgg.OrnamentAct) {
        switch act {
        case .click: click(reduced: reduceMotion)
        case .reduced: click(reduced: true)
        case .hover: ornament?.pointer(inside: true, reduced: reduceMotion)
        case .leave: ornament?.pointer(inside: false, reduced: reduceMotion)
        case .compact, .hidden, .auto: break
        }
    }

    public var debugState: [String: Any] {
        guard let ornament else { return ["mounted": false] }
        let hot = convert(hotspotRect, to: nil), census = ornament.census
        return ["mounted": true, "festival": ornament.art.festival.rawValue, "dark": ornament.art.dark, "playing": ornament.playing,
                "layers": census.layers, "animations": census.animations, "bitmapKB": ornament.art.bytes / 1024,
                "faults": ornament.art.faults, "paintMilliseconds": paintMilliseconds, "mountMilliseconds": mountMilliseconds,
                "hotspotInWindow": [hot.minX, hot.minY, hot.width, hot.height].map(Double.init)]
    }
}
