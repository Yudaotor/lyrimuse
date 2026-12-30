import AppKit
import SwiftUI
import LyrimuseCore

// 菜单栏面板的格子多到比屏幕可用区还高时:窗口高度由控制器截到可用区(`MenuBarPanelPlacement.frame`),内容照窗口那么高排,
// 只有网格那一块让出高度、在里面滚,横条、底栏、编辑页的「完成」照原样露着。放得下时网格不进滚动区(编辑页进,但不裁不滚)。
// 露出多高、滚到哪、什么时候自动滚的规则在 Core 的 `PanelGridViewport`。见 06 章决策 144。

/// 面板内容多高:报出去的总是理想高度(控制器按它摆窗口),窗口比它矮时照窗口的高度排,能滚的那一块自己让出来。
/// 别换回 `.fixedSize()`:那样内容不管窗口多矮都按理想高度排,底栏被截在窗口外面。
struct PanelHeightFit: Layout {
    /// 排的时候多给这么一点:窗口正好等于理想高度时,列里剩给网格的高度会差在浮点尾数上,放得下却被判成放不下。
    static let slack: CGFloat = 0.02

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        guard let offered = proposal.height, offered > 0, offered < ideal.height else { return ideal }
        return CGSize(width: ideal.width, height: offered)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height + Self.slack))
    }
}

/// 网格的滚动区。左右铺到面板边、上下各多出 `PanelGridViewport.bleed`:格子角上的「−」伸出网格外面,不多留会被裁掉一角。
/// 不显示滚动条:接着鼠标时系统用占宽度的那种,格子会被挤窄;还有没露出来的格子时底边画一道细线。
struct PanelGridScrollArea<Content: View>: View {
    /// 网格的理想高度。
    let contentHeight: CGFloat
    /// 编辑页传进来:记下露出多高、滚到哪,拖到边上时自动滚。平时那一页不用。
    var scroll: PanelGridScroll?
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 0

    private static var side: CGFloat { 10 }
    private var fullHeight: CGFloat { contentHeight + PanelGridViewport.bleed * 2 }
    private var overflows: Bool { height > 0 && fullHeight - height > 0.5 }

    var body: some View {
        ScrollView(.vertical) {
            content()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: {
                    scroll?.measured.offset = PanelGridViewport.bleed - $0
                }
                .padding(.vertical, PanelGridViewport.bleed)
                .padding(.horizontal, Self.side)
                .background { if let scroll { PanelGridScrollFinder(scroll: scroll) } }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        // 放得下时不裁:格子的投影、拖动时放大的那一下照原样画到外面。
        .scrollClipDisabled(!overflows)
        .frame(idealHeight: fullHeight, maxHeight: fullHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .onChange(of: CGSize(width: contentHeight, height: height), initial: true) { _, now in
            scroll?.measured.contentHeight = now.width
            scroll?.measured.height = now.height - PanelGridViewport.bleed * 2
        }
        .overlay(alignment: .bottom) {
            if overflows { Divider().padding(.horizontal, Self.side).allowsHitTesting(false) }
        }
        .padding(.vertical, -PanelGridViewport.bleed)
        .padding(.horizontal, -Self.side)
    }
}

/// 快捷设置、简介页卡片里夹在标题行和底部按钮之间的那一段:放得下时原样摆 `fitted`,比分到的高度还高时换成 `scrolled` 在里面滚。
/// 两份是两棵视图树,换过去时里面的 `@State` 重新开始:要留住的状态放在外面、用绑定传进来。
/// 滚动条、底边细线同 `PanelGridScrollArea`。滚动区贴着卡片底边时(下面没有按钮),卡片底部的留白写在外面:写在里面的话正文和细线
/// 会画到卡片圆角外。见 06 章决策 145。
struct PanelPageScroll<Fitted: View, Scrolled: View>: View {
    @ViewBuilder let fitted: () -> Fitted
    @ViewBuilder let scrolled: () -> Scrolled

    var body: some View {
        ViewThatFits(in: .vertical) {
            fitted()
            ScrollView(.vertical) { scrolled() }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .bottom) { Divider().padding(.horizontal, 10).allowsHitTesting(false) }
        }
    }
}

extension PanelPageScroll where Fitted == Scrolled {
    /// 滚不滚都是同一份内容。
    init(@ViewBuilder content: @escaping () -> Fitted) {
        self.init(fitted: content, scrolled: content)
    }
}

/// 编辑页那块滚动区此刻的位置,和拖着格子停在上下边时的自动滚。不发布变化:滚一下不该让整块面板重算,要用的地方现取。
@MainActor
final class PanelGridScroll {
    /// 此刻露出哪一段。滚到哪儿直接问 `NSScrollView`:SwiftUI 报的位置要等下一次更新才到,滚完马上拖的话按下时还是滚之前的,
    /// 拖到一半才跳过来,对准的坑位整个偏掉。
    var viewport: PanelGridViewport {
        var now = measured
        if let clip = scrollView?.contentView, let document = scrollView?.documentView {
            now.offset = clip.bounds.minY - document.frame.minY
        }
        return now
    }

    /// SwiftUI 量到的。找不到 `NSScrollView` 时位置也用它。
    fileprivate var measured = PanelGridViewport()
    fileprivate weak var scrollView: NSScrollView?
    private var timer: Timer?
    private var pointer: CGPoint = .zero
    private var limit: CGFloat = 0
    private var onScroll: (() -> Void)?

    /// 拖着的格子到了 `pointer`(页面坐标):停在上下边就一直滚,每滚一步叫一次 `onScroll`(指针没动,对准的坑位变了);
    /// 离开边上、滚到头(`limit`,见 `autoscrollStep`)就停。松手时调 `stop()`。
    func follow(pointer: CGPoint, limit: CGFloat, onScroll: @escaping () -> Void) {
        self.pointer = pointer
        self.limit = limit
        self.onScroll = onScroll
        guard step != 0, scrollView != nil else {
            stop()
            return
        }
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        onScroll = nil
    }

    /// 把网格里 `frame` 那一块滚到露出来(刚加的格子在最下面、看不见时)。
    func reveal(_ frame: CGRect, animated: Bool) {
        guard let target = viewport.offset(revealing: frame) else { return }
        scroll(to: target, animated: animated)
    }

    private var step: CGFloat { viewport.autoscrollStep(pointer: pointer, width: PanelGridGeometry.menuBarPanel.width, limit: limit) }

    private func tick() {
        let step = step
        guard step != 0, scrollView != nil else {
            stop()
            return
        }
        scroll(to: viewport.offset + step, animated: false)
        onScroll?()
    }

    private func scroll(to offset: CGFloat, animated: Bool) {
        guard let scrollView else { return }
        let clip = scrollView.contentView
        // 按差值挪:裁剪视图的原点可能带着内容边距,不当成从 0 起。
        let origin = NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + offset - viewport.offset)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                clip.animator().setBoundsOrigin(origin)
            }
        } else {
            clip.setBoundsOrigin(origin)
        }
        scrollView.reflectScrolledClipView(clip)
    }
}

/// 找到 SwiftUI 滚动区底下那个 `NSScrollView`(macOS 14 没有别的办法按量滚)。找不到时不自动滚,滚到哪儿用 SwiftUI 量的那份。
private struct PanelGridScrollFinder: NSViewRepresentable {
    let scroll: PanelGridScroll

    func makeNSView(context: Context) -> FinderView {
        let view = FinderView()
        view.scroll = scroll
        return view
    }

    func updateNSView(_ view: FinderView, context: Context) { view.scroll = scroll }

    final class FinderView: NSView {
        weak var scroll: PanelGridScroll?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { scroll?.scrollView = enclosingScrollView }
        }
    }
}
