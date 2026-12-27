import AppKit
import LyrimuseCore
import os
import QuartzCore
import SwiftUI

/// 换句入场开始的 debug 级日志:不落盘,验证换句动画时边触发边 `log stream --level debug` 对时间点,不靠逐帧截图(14 章决策 98)。
private let lineChangeLogger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "overlay-line-change")

/// 换句动画开着时卡片里的两格(这一句 / 下一句)。每一格的内容放进自己的托管视图,换句时 SwiftUI 一次摆好终态;
/// 新主句从上一拍下一句的位置走上来、旧的一句原地淡出、新的下一句后半程淡入,都由这里装 Core Animation 动画,
/// 装好之后主线程不按帧参与。别改回 SwiftUI 的 `matchedGeometryEffect` / `transition`:那条每一帧都要整张卡片
/// 过一遍更新、布局、重画描边(见 04 章决策 52、54)。
///
/// 格子里各行照常上报文字矩形。命名坐标空间和偏好都不跨托管视图:`LyricsOverlayView` 在每一格根部把它们接住、
/// 清零,交给 `OverlayLineChangeReports`,这里按每一格的位置换算成舞台坐标,外层再按舞台的位置统一发出。
struct OverlayLineChangeStage: NSViewRepresentable {
    struct Slot {
        var id: String
        /// 这一格内容的横向对齐;新主句以终点那一格顶边上的这一点为中心放大。
        var alignment: HorizontalAlignment
        /// 格子里字那一块两侧的缩进(对唱留白,格子内容自己已经按它摆好)。起止点按缩进后的那一块取:左右声部、合唱的
        /// 留白各不相同,新主句的落点跟上一拍预览的落点可能横向错开,按整格取会在起步那一帧横跳(见 04 章决策 59)。
        var insets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
        var content: AnyView
        /// 这一句那一格:「注音位置」选上方时主句上面的整行读音,单独放一个托管视图,摆在主句正上方。走上来时跟主句、`tail`
        /// 同一个变换;上一拍下一句那一格没带着读音时同样从透明渐显。
        var head: AnyView? = nil
        /// 这一句那一格:主句下面的读音、译文,单独放一个托管视图。走上来时跟主句同一个变换,另外从透明渐显 ——
        /// 它起步时落在上一拍下一句的下面,常在窗口底边以外,整块实着走会先露出被裁掉的半截。
        var tail: AnyView? = nil
        /// 下一句那一格:读音、译文是不是跟着它一起显示着(前奏 / 间奏时)。这样的格子接上来,读音、译文本来就看得见,
        /// 不再渐显。
        var carriesAnnotations = false
        /// 下一句那一格:带着的读音排在那句上面(格子最顶上是读音,不是那句)。下一拍新主句走上来时按 `head` 的顶边对齐这一格的顶边。
        var annotationsAbove = false
    }

    let main: Slot
    let next: Slot
    /// 下一句那一格的顶边离上一格底边多远。
    let spacing: CGFloat
    /// 这一拍下一句那一行:显示着就是它的编号(没显示为 nil),和它字号相对主句的比例。下一拍新主句跟它同号时
    /// 从这个比例放大回 1,否则原地淡入。
    let nextRowID: String?
    let nextRowScale: CGFloat
    /// 这一句那一格走上来时起步的不透明度(`OverlayLineRise.startOpacity`),随走随到 1。
    let riseStartOpacity: Double
    let reports: OverlayLineChangeReports
    /// 舞台叫 `requestLayout` 时外层换一个值:换句时撑住的高度到点放开,要外层重算一次,SwiftUI 才会重新量尺寸。
    let layoutTick: Int
    let requestLayout: () -> Void

    func makeNSView(context: Context) -> OverlayLineChangeStageView { OverlayLineChangeStageView() }

    func updateNSView(_ view: OverlayLineChangeStageView, context: Context) {
        view.reports = reports
        view.requestLayout = requestLayout
        view.update(main: main, next: next, spacing: spacing, nextRowID: nextRowID, nextRowScale: nextRowScale,
                    riseStartOpacity: riseStartOpacity)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OverlayLineChangeStageView, context: Context) -> CGSize? {
        nsView.fittingSize(width: proposal.width)
    }

    static func dismantleNSView(_ view: OverlayLineChangeStageView, coordinator: ()) {
        view.tearDown()
    }
}

/// 两格里各行上报的矩形(格子自己的坐标),按每一格在舞台里的位置换算、合并后发布。只算眼下这两格,退场中的格子不算。
/// 发布挪到下一圈运行循环:上报来自格子那份视图图的更新过程,当场发布会落进外层的更新里。
@MainActor
final class OverlayLineChangeReports: ObservableObject {
    /// 文字矩形的并集(舞台坐标),没有为 `.zero`。
    @Published private(set) var textRect: CGRect = .zero
    /// 各行的矩形(舞台坐标),设置页编辑台用。
    @Published private(set) var rowRects: [OverlayContentRow: CGRect] = [:]

    private var slotText: [String: CGRect] = [:]
    private var slotRows: [String: [OverlayContentRow: CGRect]] = [:]
    private var origins: [String: CGPoint] = [:]
    private var scheduled = false

    func setText(_ rect: CGRect, slot: String) {
        guard slotText[slot] != rect else { return }
        slotText[slot] = rect
        schedule()
    }

    func setRows(_ rows: [OverlayContentRow: CGRect], slot: String) {
        guard slotRows[slot] != rows else { return }
        slotRows[slot] = rows
        schedule()
    }

    /// 眼下两格的编号和左上角(舞台坐标)。不在这里头的格子(已退场)的上报一并丢掉。
    func setOrigins(_ current: [String: CGPoint]) {
        guard current != origins else { return }
        origins = current
        slotText = slotText.filter { current[$0.key] != nil }
        slotRows = slotRows.filter { current[$0.key] != nil }
        schedule()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.publish() }
        }
    }

    private func publish() {
        scheduled = false
        var text = CGRect.zero
        var rows: [OverlayContentRow: CGRect] = [:]
        for (slot, origin) in origins {
            if let r = slotText[slot], r.width > 0, r.height > 0 {
                let moved = r.offsetBy(dx: origin.x, dy: origin.y)
                text = text == .zero ? moved : text.union(moved)
            }
            for (row, r) in slotRows[slot] ?? [:] {
                let moved = r.offsetBy(dx: origin.x, dy: origin.y)
                rows[row] = rows[row].map { $0.union(moved) } ?? moved
            }
        }
        if text != textRect { textRect = text }
        if rows != rowRects { rowRects = rows }
    }
}

@MainActor
final class OverlayLineChangeStageView: NSView {
    /// 一格:编号、托管控制器、横向对齐。高度按宽度缓存,内容一换就清。
    @MainActor
    private final class Cell {
        let id: String
        let host: NSHostingController<AnyView>
        /// 主句上面的整行读音(只有这一句那一格、读音排在上方时有),摆在 `host` 正上方。
        private(set) var headHost: NSHostingController<AnyView>?
        /// 主句下面的读音、译文(只有这一句那一格有),摆在 `host` 正下方。
        private(set) var tailHost: NSHostingController<AnyView>?
        var alignment: HorizontalAlignment
        var insets: (leading: CGFloat, trailing: CGFloat)
        var carriesAnnotations: Bool
        private var heights: [CGFloat: CGFloat] = [:]
        private var headHeights: [CGFloat: CGFloat] = [:]
        private var tailHeights: [CGFloat: CGFloat] = [:]

        init(_ slot: OverlayLineChangeStage.Slot) {
            id = slot.id
            alignment = slot.alignment
            insets = slot.insets
            carriesAnnotations = slot.carriesAnnotations
            host = NSHostingController(rootView: Self.root(slot.content, slot.alignment))
            host.sizingOptions = []
            host.safeAreaRegions = []
            if let head = slot.head { headHost = Self.makeHost(Self.root(head, slot.alignment)) }
            if let tail = slot.tail { tailHost = Self.makeHost(Self.root(tail, slot.alignment)) }
        }

        var view: NSView { host.view }

        /// 格子 `frame`(舞台坐标)里字那一块:去掉两侧缩进。
        func contentBox(in frame: CGRect) -> CGRect {
            CGRect(x: frame.minX + insets.leading, y: frame.minY,
                   width: max(0, frame.width - insets.leading - insets.trailing), height: frame.height)
        }
        var headView: NSView? { headHost?.view }
        var tailView: NSView? { tailHost?.view }
        /// 主句上面那块读音上报矩形用的编号。
        var headID: String { id + "#head" }
        /// 读音、译文那一块上报矩形用的编号。
        var tailID: String { id + "#tail" }

        func update(_ slot: OverlayLineChangeStage.Slot) {
            alignment = slot.alignment
            insets = slot.insets
            carriesAnnotations = slot.carriesAnnotations
            host.rootView = Self.root(slot.content, slot.alignment)
            heights.removeAll()
            headHeights.removeAll()
            tailHeights.removeAll()
            Self.sync(&headHost, slot.head, slot.alignment, superview: host.view.superview)
            Self.sync(&tailHost, slot.tail, slot.alignment, superview: host.view.superview)
        }

        /// 附属托管视图跟着这一拍的内容:有就换内容(没有就新建并挂上舞台),没了就拆掉。
        private static func sync(_ accessory: inout NSHostingController<AnyView>?, _ content: AnyView?,
                                 _ alignment: HorizontalAlignment, superview: NSView?) {
            if let content {
                if let accessory {
                    accessory.rootView = root(content, alignment)
                } else {
                    let made = makeHost(root(content, alignment))
                    accessory = made
                    superview?.addSubview(made.view)
                }
            } else if let existing = accessory {
                existing.view.removeFromSuperview()
                accessory = nil
            }
        }

        func height(width: CGFloat) -> CGFloat {
            if let h = heights[width] { return h }
            let h = host.sizeThatFits(in: CGSize(width: width, height: 100_000)).height
            heights[width] = h
            return h
        }

        func headHeight(width: CGFloat) -> CGFloat { Self.measure(headHost, width: width, cache: &headHeights) }

        func tailHeight(width: CGFloat) -> CGFloat { Self.measure(tailHost, width: width, cache: &tailHeights) }

        private static func measure(_ accessory: NSHostingController<AnyView>?, width: CGFloat,
                                    cache: inout [CGFloat: CGFloat]) -> CGFloat {
            guard let accessory else { return 0 }
            if let h = cache[width] { return h }
            let h = accessory.sizeThatFits(in: CGSize(width: width, height: 100_000)).height
            cache[width] = h
            return h
        }

        private static func makeHost(_ root: AnyView) -> NSHostingController<AnyView> {
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            // 嵌套的托管视图别吃窗口的安全区:设置页编辑台里超宽的卡片伸到侧边栏底下时,会把那块当成安全区让出来,
            // 居中的字整体右移(见 04 章决策 79)。主格那个托管视图(Cell.init)同样关掉。
            host.safeAreaRegions = []
            host.view.wantsLayer = true
            return host
        }

        private static func root(_ content: AnyView, _ alignment: HorizontalAlignment) -> AnyView {
            AnyView(content.frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top)))
        }
    }

    /// 换句那一拍排好版之后要装的进场动画。
    private enum Entry {
        /// 从上一拍下一句那一格里字那一块(`from`,舞台坐标)按它的字号比例、跟预览一样的亮度起步,走上来、放大到位、变实。只有这一份:
        /// 旧的下一句当场收掉,别加回跟它叠着交叉淡化,路上看得出两份在替换(见 04 章决策 52)。`annotationsFade`:主句上下的读音、
        /// 译文从透明渐显(上一拍下一句那一格没带着它们时)。`fromLeadsWithHead`:`from` 的顶边是读音、不是那句,按 `head` 的顶边对齐。
        case rise(from: CGRect, scale: CGFloat, annotationsFade: Bool, fromLeadsWithHead: Bool)
        /// 原地淡入(跳句、拖进度、换歌、没开下一句)。
        case fade
    }

    var reports: OverlayLineChangeReports?
    var requestLayout: (() -> Void)?

    private var main: Cell?
    private var next: Cell?
    private var spacing: CGFloat = 0
    private var lastNextRow: (id: String?, scale: CGFloat, carriesAnnotations: Bool, annotationsAbove: Bool) = (nil, 1, false, false)
    private var riseStartOpacity: Double = 1
    private var pendingEntry: Entry?
    private var pendingLateIn = false
    /// 正在淡出、淡完就拆的旧格子。
    private var retiring: [NSView] = []
    /// 换句前的高度:比换句后高时撑住到新主句走完,不然窗口先变矮、走上来的那一句起步时被下沿裁掉。
    private var heldHeight: CGFloat?
    private var holdGeneration = 0
    private var lastWidth: CGFloat = 0

    private static let riseCurve = CAMediaTimingFunction(
        controlPoints: OverlayLineRise.curve.x1, OverlayLineRise.curve.y1, OverlayLineRise.curve.x2, OverlayLineRise.curve.y2)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// 不接鼠标:悬浮窗的命中全由控制器按上报的矩形自己判。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(main m: OverlayLineChangeStage.Slot, next n: OverlayLineChangeStage.Slot, spacing: CGFloat,
                nextRowID: String?, nextRowScale: CGFloat, riseStartOpacity: Double) {
        let firstUpdate = main == nil
        // 整窗透明着时(锁屏盖住、等淡化)直接换成新的一句:走动画的话,窗口露出来时旧句还在淡出。
        let animates = (window?.alphaValue ?? 1) > 0
        self.riseStartOpacity = riseStartOpacity
        let heightBefore = lastWidth > 0 && !firstUpdate ? contentHeight(width: lastWidth) : nil
        self.spacing = spacing
        if let cell = main, cell.id == m.id {
            cell.update(m)
        } else {
            if let old = main, !animates {
                for view in [old.view, old.headView, old.tailView].compactMap({ $0 }) { view.removeFromSuperview() }
            } else if let old = main {
                if lastNextRow.id == m.id, let oldNext = next, oldNext.id == m.id {
                    pendingEntry = .rise(from: oldNext.contentBox(in: oldNext.view.frame), scale: lastNextRow.scale,
                                         annotationsFade: !lastNextRow.carriesAnnotations,
                                         fromLeadsWithHead: lastNextRow.carriesAnnotations && lastNextRow.annotationsAbove)
                } else {
                    pendingEntry = .fade
                }
                retire(old)
                if let heightBefore { hold(heightBefore) }
            }
            main = install(m)
        }
        if let cell = next, cell.id == n.id {
            cell.update(n)
        } else {
            // 旧的下一句当场收掉,新的等走上来的那一句到位、后半程才淡入。
            next?.view.removeFromSuperview()
            next = install(n)
            pendingLateIn = !firstUpdate && animates
        }
        lastNextRow = (nextRowID, nextRowScale, n.carriesAnnotations, n.annotationsAbove)
        needsLayout = true
    }

    func fittingSize(width proposed: CGFloat?) -> CGSize? {
        let width: CGFloat
        if let proposed, proposed.isFinite {
            width = proposed
        } else if lastWidth > 0 {
            width = lastWidth
        } else {
            return nil
        }
        return CGSize(width: width, height: max(contentHeight(width: width), heldHeight ?? 0))
    }

    func tearDown() {
        holdGeneration += 1
        for view in retiring { view.removeFromSuperview() }
        retiring.removeAll()
        main?.view.removeFromSuperview()
        main?.headView?.removeFromSuperview()
        main?.tailView?.removeFromSuperview()
        next?.view.removeFromSuperview()
        main = nil
        next = nil
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        lastWidth = width
        let headHeight = main?.headHeight(width: width) ?? 0
        let mainHeight = main?.height(width: width) ?? 0
        let tailHeight = main?.tailHeight(width: width) ?? 0
        let nextHeight = next?.height(width: width) ?? 0
        let column = OverlayLineRise.stageColumn(head: headHeight, main: mainHeight, tail: tailHeight, spacing: spacing,
                                                 next: nextHeight)
        let headFrame = CGRect(x: 0, y: column.headY, width: width, height: headHeight)
        let mainFrame = CGRect(x: 0, y: column.mainY, width: width, height: mainHeight)
        let tailFrame = CGRect(x: 0, y: column.tailY, width: width, height: tailHeight)
        let nextFrame = CGRect(x: 0, y: column.nextY, width: width, height: nextHeight)
        if let head = main?.headView, head.frame != headFrame { head.frame = headFrame }
        if let main, main.view.frame != mainFrame { main.view.frame = mainFrame }
        if let tail = main?.tailView, tail.frame != tailFrame { tail.frame = tailFrame }
        if let next, next.view.frame != nextFrame { next.view.frame = nextFrame }
        var origins: [String: CGPoint] = [:]
        if let main {
            origins[main.id] = mainFrame.origin
            if main.headView != nil { origins[main.headID] = headFrame.origin }
            if main.tailView != nil { origins[main.tailID] = tailFrame.origin }
        }
        if let next { origins[next.id] = nextFrame.origin }
        reports?.setOrigins(origins)
        installEntry(headFrame: headFrame, mainFrame: mainFrame)
    }

    private func contentHeight(width: CGFloat) -> CGFloat {
        OverlayLineRise.stageColumn(head: main?.headHeight(width: width) ?? 0, main: main?.height(width: width) ?? 0,
                                    tail: main?.tailHeight(width: width) ?? 0, spacing: spacing,
                                    next: next?.height(width: width) ?? 0).height
    }

    private func install(_ slot: OverlayLineChangeStage.Slot) -> Cell {
        let cell = Cell(slot)
        cell.view.wantsLayer = true
        addSubview(cell.view)
        if let head = cell.headView { addSubview(head) }
        if let tail = cell.tailView { addSubview(tail) }
        return cell
    }

    /// 旧的一句(连同上下的读音、译文)原地淡完再拆。
    private func retire(_ cell: Cell) {
        retire(view: cell.view)
        if let head = cell.headView { retire(view: head) }
        if let tail = cell.tailView { retire(view: tail) }
    }

    private func retire(view: NSView) {
        view.alphaValue = 0
        view.layer?.add(Self.fade(from: 1, to: 0, duration: OverlayLineRise.fadeOutDuration,
                                  curve: CAMediaTimingFunction(name: .easeOut)), forKey: "lineFadeOut")
        retiring.append(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + OverlayLineRise.fadeOutDuration) { [weak self, weak view] in
            MainActor.assumeIsolated {
                guard let view else { return }
                view.removeFromSuperview()
                self?.retiring.removeAll { $0 === view }
            }
        }
    }

    /// 撑住换句前的高度,新主句走完之后放开,再请外层重算一次。
    private func hold(_ height: CGFloat) {
        heldHeight = max(heldHeight ?? 0, height)
        holdGeneration += 1
        let generation = holdGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + OverlayLineRise.duration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.holdGeneration == generation, self.heldHeight != nil else { return }
                self.heldHeight = nil
                self.invalidateIntrinsicContentSize()
                self.requestLayout?()
            }
        }
    }

    private func installEntry(headFrame: CGRect, mainFrame: CGRect) {
        if let entry = pendingEntry, let main, let layer = main.view.layer {
            pendingEntry = nil
            lineChangeLogger.debug("overlay line change entry started")
            // 格子图层挂在舞台自己的图层下(刚加进来的格子这一刻可能还没挂上),舞台图层跟舞台视图一样上下翻转时,
            // 舞台视图坐标就是格子 `position` 所在的坐标系。没翻转时坐标对不上,退回原地淡入,别按错的起点走。
            let flipped = self.layer?.isGeometryFlipped == true
            let annotationLayers = [main.headView?.layer, main.tailView?.layer].compactMap { $0 }
            switch entry {
            case .rise(let from, let scale, let annotationsFade, let fromLeadsWithHead) where flipped:
                // 主句和上下的读音、译文是同一个变换:以终点那一块顶边上按对齐取的一点为中心缩放、整体挪到上一拍下一句
                // 那一块上同一个对齐点。横向也要挪:对唱换声部时两头的留白不同,只挪纵向的话起步那一帧横跳。
                // 上一拍那一块顶上是读音时,终点那一块从 `head` 的顶边算,读音对读音、那句对那句。
                let fraction = Self.anchorFraction(main.alignment)
                let alignsHead = OverlayLineRise.riseAlignsHead(fromLeadsWithHead: fromLeadsWithHead, hasHead: main.headView != nil)
                let box = main.contentBox(in: alignsHead ? headFrame : mainFrame)
                let anchor = CGPoint(x: box.minX + box.width * fraction, y: box.minY)
                let offset = CGVector(dx: from.minX + from.width * fraction - anchor.x, dy: from.minY - box.minY)
                if riseStartOpacity < 1 {
                    layer.add(Self.fade(from: Float(riseStartOpacity), to: 1, duration: OverlayLineRise.duration,
                                        curve: Self.riseCurve), forKey: "lineBrighten")
                }
                for target in [layer] + annotationLayers {
                    let start = OverlayLineRise.startTransform(scale: scale, anchor: anchor, position: target.position,
                                                               offset: offset)
                    let rise = CABasicAnimation(keyPath: "transform")
                    rise.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(start))
                    rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                    rise.duration = OverlayLineRise.duration
                    rise.timingFunction = Self.riseCurve
                    target.add(rise, forKey: "lineRise")
                }
                if annotationsFade {
                    for target in annotationLayers {
                        target.add(Self.fade(from: 0, to: 1, duration: OverlayLineRise.duration, curve: Self.riseCurve),
                                   forKey: "lineTailFadeIn")
                    }
                }
            case .rise, .fade:
                for target in [layer] + annotationLayers {
                    target.add(Self.fade(from: 0, to: 1, duration: OverlayLineRise.duration, curve: Self.riseCurve),
                               forKey: "lineFadeIn")
                }
            }
        }
        if pendingLateIn, let next, let layer = next.view.layer {
            pendingLateIn = false
            let lateIn = Self.fade(from: 0, to: 1, duration: OverlayLineRise.lateInDuration,
                                   curve: CAMediaTimingFunction(name: .easeOut))
            lateIn.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + OverlayLineRise.lateInDelay
            lateIn.fillMode = .backwards
            layer.add(lateIn, forKey: "lineLateIn")
        }
    }

    private static func anchorFraction(_ alignment: HorizontalAlignment) -> CGFloat {
        switch alignment {
        case .leading: return 0
        case .trailing: return 1
        default: return 0.5
        }
    }

    private static func fade(from: Float, to: Float, duration: Double, curve: CAMediaTimingFunction) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = curve
        return fade
    }
}
