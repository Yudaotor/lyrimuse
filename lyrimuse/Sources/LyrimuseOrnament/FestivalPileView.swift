import AppKit
import LyrimuseCoreBase
import QuartzCore

/// 设置窗口里所有卡片的堆积共用的一份状态:堆到多厚、一只慢钟、画好的贴图、哪扇窗才许堆。
///
/// 开窗时已经有薄薄一层,每走一步长一点,长满(扫掉的也补齐)就停表,之后主线程和渲染服务都不再碰它。切页接着长,不从头来。
/// 离屏幕远的卡不画、不占位图,滚近了再画。不在节日里没有卡片来登记,这里什么都不留。
@MainActor
public final class FestivalPileKeeper: NSObject {
    public static let shared = FestivalPileKeeper()
    static let start: CGFloat = 0.3
    static let growth: CGFloat = 0.08
    /// 卡片离看得见的那一块多远以内就先画好。
    static let nearby: CGFloat = 500

    /// 走一步隔几秒。
    let interval: TimeInterval
    /// 所有卡都走了多久算关过窗,再开从薄薄一层重新长。
    private let restartAfter: TimeInterval
    /// 只在这扇窗里堆:设置窗口的浮层、sheet 继承同一份环境值,但在别的窗口里。
    public weak var host: NSWindow? { didSet { if host !== oldValue { views.forEach { $0.syncMotion() } } } }
    public private(set) var amount = start
    /// 调试深链定死的厚度,nil = 自己长。
    public private(set) var pinned: CGFloat?
    /// 慢钟走过几步、位图画过几张(本进程里,`debug/state` 读)。只记数。
    public private(set) var ticks = 0
    var bakes = 0
    /// 挂在窗口里的带子;摘下窗口时(`retire`)自己走。
    private(set) var views: [FestivalPileView] = []
    private var timer: Timer?
    private var emptiedAt: CFTimeInterval = 0
    private weak var clip: NSClipView?
    private var scrolledAt: CGFloat = 0

    public init(interval: TimeInterval = 7, restartAfter: TimeInterval = 2) {
        (self.interval, self.restartAfter) = (interval, restartAfter)
        super.init()
    }

    public var growing: Bool { timer != nil }

    // MARK: 登记

    func join(_ pile: FestivalPileView) {
        guard !views.contains(where: { $0 === pile }) else { return }
        // 切页时旧页走、新页来只隔一瞬。
        if views.isEmpty, emptiedAt > 0, CACurrentMediaTime() - emptiedAt > restartAfter { amount = pinned ?? Self.start }
        views.append(pile)
        if let clip = pile.enclosingScrollView?.contentView, clip !== self.clip { follow(clip) }
    }

    func leave(_ pile: FestivalPileView) {
        guard let i = views.firstIndex(where: { $0 === pile }) else { return }
        views.remove(at: i)
        guard views.isEmpty else { return }
        emptiedAt = CACurrentMediaTime()
        follow(nil)
        FestivalPileView.painter.async { PileStyle.cache = [] }
        stop()
    }

    private func follow(_ clip: NSClipView?) {
        NotificationCenter.default.removeObserver(self)
        self.clip = clip
        guard let clip else { return }
        scrolledAt = clip.bounds.minY
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }

    /// 滚过一段才看一遍哪些卡近了、哪些远了,不是每一帧都看。
    @objc private func scrolled() {
        guard let clip, abs(clip.bounds.minY - scrolledAt) > Self.nearby / 4 else { return }
        scrolledAt = clip.bounds.minY
        views.forEach { $0.syncMotion() }
    }

    // MARK: 慢钟

    /// 有哪张看得见的卡还没长满就起表,都满了就停。
    func wake() {
        guard pinned == nil, amount < 1 || views.contains(where: \.healing), views.contains(where: \.moving) else { return stop() }
        guard timer == nil else { return }
        // 计时器抓着自己,停表时放开。
        let t = Timer(timeInterval: interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        views.forEach { $0.syncLanding() }
    }

    private func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        views.forEach { $0.syncLanding() }
    }

    @objc private func tick() {
        ticks += 1
        amount = min(1, amount + Self.growth)
        views.forEach { $0.grow(to: amount, heal: 0.22) }
        wake()
    }

    // MARK: 调试

    /// 调试深链 `debug/seasonal?pile=`:定死一个厚度、从头重新长、让看得见的卡从左到右扫一遍。
    public func perform(_ act: SeasonalEasterEgg.PileAct) {
        switch act {
        case let .thickness(percent):
            pinned = CGFloat(percent) / 100
            amount = CGFloat(percent) / 100
            views.forEach { $0.grow(to: amount, heal: 1) }
        case .auto:
            pinned = nil
            amount = Self.start
            views.forEach { $0.grow(to: amount, heal: 1) }
        case .shake:
            for pile in views where pile.moving {
                for k in 0..<24 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.055) { [weak pile] in
                        guard let pile else { return }
                        pile.shake(at: pile.bounds.width * (0.2 + 0.6 * CGFloat(k) / 23))
                    }
                }
            }
            return
        }
        wake()
    }

    public var debugState: [String: Any] {
        let all = views
        var bytes = 0
        for pile in all { bytes += pile.bytes }
        return ["amount": Double((amount * 100).rounded() / 100), "pinned": pinned != nil, "piles": all.count, "drawn": all.filter { $0.bytes > 0 }.count,
                "growing": growing, "falling": all.filter(\.falling).count, "ticks": ticks, "bakes": bakes, "bitmapKB": bytes / 1024,
                "faults": all.first?.style?.faults ?? 0]
    }
}

/// 一张卡边上的那条堆积:一张位图放进图层,长一步重画一张、交给 Core Animation 叠化。别改成 `TimelineView` / `Canvas` 逐帧画。
@MainActor
public final class FestivalPileView: NSView {
    /// 几张卡同时长一步时排着画,不同时占满几个核。
    nonisolated static let painter = DispatchQueue(label: "festival-pile", qos: .userInitiated)
    /// 「减弱动态效果」开着时静止的那一层多厚。
    static let stillAmount: CGFloat = 0.55

    public let festival: SeasonalEasterEgg.Festival
    private let radius: CGFloat
    private let keeper: FestivalPileKeeper
    private let pile = CALayer()
    private let seed: UInt64
    private var keep: [CGFloat] = []
    /// 画着的(或正在画的)这一张多厚。
    public private(set) var amount: CGFloat = 0
    private var drawnWidth: CGFloat = 0
    private var generation = 0
    /// 后台还有一张没画完。
    public private(set) var baking = false
    /// 不长、不落、不抖,只放一层静止的:「减弱动态效果」开着时。
    private var still = false
    /// 设置窗口看不看得见。看不见时不长、不落,画好的那张留着。
    private var visible = true
    private(set) var style: PileStyle?
    private var landing: CAEmitterLayer?
    private var shaken: (at: CFTimeInterval, x: CGFloat) = (0, -100)

    public init(festival: SeasonalEasterEgg.Festival, radius: CGFloat, keeper: FestivalPileKeeper? = nil, seed: UInt64 = .random(in: 0...UInt64.max)) {
        (self.festival, self.radius, self.keeper, self.seed) = (festival, radius, keeper ?? .shared, seed)
        super.init(frame: .zero)
        wantsLayer = true
        pile.contentsScale = PileDrawing.scale
        layer?.addSublayer(pile)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: 现在该不该画

    public var picture: CGImage? { pile.contents.map { $0 as! CGImage } }
    public var falling: Bool { landing != nil }
    var bytes: Int { picture.map { $0.bytesPerRow * $0.height } ?? 0 }
    var healing: Bool { moving && keep.contains { $0 < 1 } }
    private var hosted: Bool { window != nil && window === keeper.host }
    /// 离看得见的那一块不远。滚动区之外的一直算近。
    private var near: Bool {
        guard let clip = enclosingScrollView?.contentView else { return true }
        return clip.bounds.insetBy(dx: 0, dy: -FestivalPileKeeper.nearby).intersects(convert(bounds, to: clip))
    }
    /// 此刻在长、在落、能抖落。
    public var moving: Bool { drawnWidth > 0 && visible && !still }

    /// 「减弱动态效果」或窗口可见性变了。
    public func update(reduceMotion: Bool, windowVisible: Bool) {
        guard reduceMotion != still || windowVisible != visible else { return }
        visible = windowVisible
        if reduceMotion != still {
            still = reduceMotion
            keep = []
            if drawnWidth > 0 { bake(fade: 0.3) }
        }
        syncMotion()
        updateTrackingAreas()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return retire() }
        keeper.join(self)
        needsLayout = true
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if drawnWidth > 0 { bake(fade: 0.2) }
    }

    override public func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pile.frame = bounds
        CATransaction.commit()
        syncMotion()
        guard drawnWidth > 0, drawnWidth != bounds.width else { return }
        // 拖着窗口改宽度时先跟着拉伸,停下来再按新宽度画一次。
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        perform(#selector(resized), with: nil, afterDelay: SeasonalEasterEgg.backdropSettleSeconds)
    }

    @objc private func resized() {
        guard drawnWidth > 0 else { return }
        drawnWidth = 0
        syncMotion()
    }

    /// 摘下来:位图、发射器、跟踪区都放掉。
    public func retire() {
        keeper.leave(self)
        clear()
    }

    private func clear() {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        generation += 1
        baking = false
        drawnWidth = 0
        pile.removeAllAnimations()
        pile.contents = nil
        syncLanding()
        updateTrackingAreas()
    }

    /// 近了的画上,远了的放掉;慢钟该走就走。
    func syncMotion() {
        guard hosted, near, bounds.width > 40 else {
            if drawnWidth > 0 { clear() }
            return
        }
        if drawnWidth == 0 {
            // 头一次、改过宽度、或者滚回来。
            drawnWidth = bounds.width
            bake(fade: pile.contents == nil ? 0.5 : 0.2)
            updateTrackingAreas()
        } else if moving, amount != keeper.amount {
            bake(fade: 0.5)
        }
        syncLanding()
        keeper.wake()
    }

    // MARK: 画

    /// 后台画好,回主线程换图。画的时候又有新的一张,旧的作废。
    private func bake(fade: CFTimeInterval) {
        generation += 1
        baking = true
        let token = generation, count = PileDrawing.columns(drawnWidth), width = drawnWidth, radius = radius, seed = seed, festival = festival
        if keep.count != count { keep = [CGFloat](repeating: 1, count: count) }
        amount = still ? Self.stillAmount : keeper.amount
        let amount = amount, keep = keep, dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        Self.painter.async { [weak self] in
            let style = PileStyle.shared(festival, dark: dark)
            let image = PileDrawing(style: style, radius: radius, width: width, seed: seed, amount: amount, keep: keep).image()
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.style = style
                self.baking = false
                self.show(image, fade: fade)
            }
        }
    }

    private func show(_ image: CGImage?, fade: CFTimeInterval) {
        keeper.bakes += 1
        // 从上一张定稿的图起叠,别取 presentation():上一次还没叠完时它给的是更早那张,画面会先弹回去。
        let swap = CABasicAnimation(keyPath: pile.contents == nil ? "opacity" : "contents")
        swap.fromValue = pile.contents ?? 0
        swap.duration = fade
        swap.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pile.contents = image
        CATransaction.commit()
        pile.add(swap, forKey: "grow")
        syncLanding()
    }

    /// 走一步:没堆满的继续堆,扫掉的补回来一些。
    func grow(to next: CGFloat, heal: CGFloat) {
        guard moving, healing || next != amount else { return }
        keep = keep.map { min(1, $0 + heal) }
        bake(fade: min(2.2, keeper.interval * 0.9))
    }

    // MARK: 落、抖

    /// 还在长的时候贴着边落几片:从隔壁卡片的边后面出来,到这条边正好没了,看着像落住了。堆满就摘掉。
    func syncLanding() {
        guard moving, keeper.growing, let style else {
            landing?.removeFromSuperlayer()
            landing = nil
            return
        }
        guard landing == nil else { return }
        let speed: CGFloat = 11, e = CAEmitterLayer(), cells = cells(style, rate: 0.55 * Float(bounds.width / 600))
        for c in cells {
            c.velocity = speed
            c.emissionLongitude = style.hangs ? .pi : 0
            c.lifetime = Float((PileDrawing.reach - 4) / speed)
            c.alphaSpeed = 1.6
            c.color = CGColor(gray: 1, alpha: 0.05)
        }
        emit(e, cells, at: CGPoint(x: bounds.midX, y: style.hangs ? 1 : bounds.height - 1), width: bounds.width - radius * 2)
        landing = e
    }

    /// 这个节日的几样东西各一个发射单元,每秒合起来 `rate` 个。
    @inline(never)
    private func cells(_ style: PileStyle, rate: Float) -> [CAEmitterCell] {
        var total: Float = 0
        for kind in style.kinds { total += Float(kind.share) }
        return style.kinds.map { kind in
            let c = CAEmitterCell()
            c.contents = kind.aloft
            c.scale = kind.size.width / CGFloat(kind.aloft.width)
            c.scaleRange = c.scale * 0.25
            c.birthRate = rate * Float(kind.share) / total
            return c
        }
    }

    /// 从一条横线上往外撒。
    private func emit(_ e: CAEmitterLayer, _ cells: [CAEmitterCell], at position: CGPoint, width: CGFloat) {
        e.emitterShape = .line
        e.emitterMode = .outline
        // 默认种子都一样,每张卡会在同一个位置落同一片。
        e.seed = .random(in: 1...UInt32.max)
        e.emitterPosition = position
        e.emitterSize = CGSize(width: width, height: 1)
        e.emitterCells = cells
        layer?.addSublayer(e)
    }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard moving else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override public func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override public func mouseMoved(with event: NSEvent) { shake(at: convert(event.locationInWindow, from: nil).x) }

    /// 鼠标扫过:这一小段掉下来,留个缺口,之后几步慢慢补上。
    public func shake(at x: CGFloat) {
        let now = CACurrentMediaTime()
        guard moving, now - shaken.at > 0.05, abs(x - shaken.x) > 7 || now - shaken.at > 1 else { return }
        shaken = (now, x)
        var lost: CGFloat = 0
        for i in keep.indices {
            let d = (CGFloat(i) * PileDrawing.column - x) / 21, left = keep[i] * (1 - 0.92 * exp(-d * d))
            lost += keep[i] - left
            keep[i] = left
        }
        guard lost > 1.5 else { return }
        bake(fade: 0.16)
        spill(at: x, share: Float(min(1, lost / 12) * amount))
        keeper.wake()
    }

    private func spill(at x: CGFloat, share: Float) {
        guard let style, let host = layer else { return }
        let snowing = style.heap.isEmpty, e = CAEmitterLayer(), cells = cells(style, rate: Float(snowing ? 110 : min(110, 5 * style.heap[1])) * share)
        for c in cells {
            c.lifetime = 0.9
            c.lifetimeRange = 0.3
            c.velocity = 26
            c.velocityRange = 24
            c.emissionRange = 1.5
            c.yAcceleration = -170
            c.alphaSpeed = -1.1
            c.spinRange = snowing ? 0 : 3
        }
        e.beginTime = host.convertTime(CACurrentMediaTime(), from: nil)
        emit(e, cells, at: CGPoint(x: x, y: style.hangs ? bounds.height - PileDrawing.lip - 3 : PileDrawing.lip + 3), width: 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { e.birthRate = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { e.removeFromSuperlayer() }
    }
}
