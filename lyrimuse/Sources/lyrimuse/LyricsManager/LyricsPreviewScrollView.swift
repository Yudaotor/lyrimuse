import AppKit
import QuartzCore
import LyrimuseCore
import SwiftUI

/// 预览列表要滚到哪一行。`serial` 每发一次加一:同一行再滚一次也算新请求。
struct LyricsPreviewScrollRequest: Equatable {
    enum Anchor: Equatable {
        /// 这一行滚到可视区正中。
        case center
        /// 回到最顶上(还没唱到第一句时)。
        case top
        /// 视口顶边落在这一行顶边往下这么多的地方:没在跟随时换显示档,留住读到的那一行。
        case reading(offset: CGFloat)
    }

    var row: Int
    var anchor: Anchor
    var animated: Bool
    var serial: Int
}

/// 歌词管理 / 搜索候选歌词那份预览的滚动容器:AppKit `NSScrollView`,文档视图里一个托管着全部行的 `QuietHostingView`。
/// 跟随播放滚到当前句:一次落到目标位置,再给 clip view 的图层挂一条从旧位置走回来的加法动画,由渲染服务播(`slide`)。
/// 别换回 SwiftUI `ScrollView` + `scrollTo`(滚动途中会掉帧,见 11 章决策 146),也别换回 clip view 的 animator:它在主线程上
/// 逐帧推,换句那一刻主线程一忙就被吃掉前半截、一下跳过去(见 11 章决策 187)。
///
/// 滑动途中 clip view 已在目标位置、图层还在路上:点击和悬停按画面位置判(`LyricsPreviewNSScrollView.redirect`)。
///
/// 行的位置和内容总高都由内容自己上报(`lyricsPreviewRowFrame`、`LyricsPreviewContentHeightKey`);还没量到就先记着,量到了再滚。
/// 嵌套的托管视图不继承外面的 SwiftUI 环境,行里要用的环境值由调用方挂在 `content` 上。
///
/// `content` 跟上一次交进来的 `==` 时不换托管视图的根视图:换一次就是整份行重新求值、重新排版。换句这类只动一两行的刷新由
/// 内容自己订阅播放状态去重算,别把它们做进 `==` 比的字段里(见 11 章决策 196)。
///
/// 长内容(`rowPlan` 非 nil)只建视口附近的行:容器按滚动位置定建哪几行,经环境交给内容里的 `LyricsPreviewRowColumn`;各行的
/// 位置记在 `rowBox` 里,没建过的按估算占位。`rowPlan` 为 nil(普通歌曲)时整份常驻,下面这些一概不走。见 11 章决策 204。
struct LyricsPreviewScrollView<Content: View & Equatable>: NSViewRepresentable {
    var scrollRequest: LyricsPreviewScrollRequest?
    /// 顶边渐隐多高:滚上去的行在顶边淡出,不在上面那排控件底下被齐刷刷切掉。滚动条那一列不渐隐。
    var topFadeHeight: CGFloat
    /// 用户自己滚了一下(滚轮、触控板、拖滚动条);程序滚动不算。
    var onUserScroll: () -> Void
    var rowsID: LyricsPreviewRowsID
    var rowPlan: LyricsPreviewRowPlan?
    var rowBox: LyricsPreviewRowBox
    var content: Content

    static var scrollAnimationDuration: TimeInterval { 0.45 }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LyricsPreviewNSScrollView {
        let coordinator = context.coordinator
        let scrollView = LyricsPreviewNSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.topFadeHeight = topFadeHeight
        let document = LyricsPreviewDocumentView()
        scrollView.documentView = document
        let host = QuietHostingView<AnyView>(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        // 嵌套的托管视图别吃窗口的安全区,理由同 OverlayLineChangeStage(04 章决策 79)。
        host.safeAreaRegions = []
        document.addSubview(host)
        coordinator.scrollView = scrollView
        coordinator.document = document
        coordinator.host = host
        coordinator.rowBox = rowBox
        coordinator.watchClip(scrollView.contentView)
        scrollView.shownOffset = { [weak coordinator] in coordinator?.shownOffset() }
        scrollView.onUserScroll = { [weak coordinator] in
            coordinator?.cancelAnimation()
            coordinator?.settle = nil
            coordinator?.onUserScroll()
        }
        scrollView.onLayout = { [weak coordinator] in coordinator?.viewportChanged() }
        return scrollView
    }

    func updateNSView(_ scrollView: LyricsPreviewNSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onUserScroll = onUserScroll
        scrollView.topFadeHeight = topFadeHeight
        if coordinator.shownContent != content {
            coordinator.shownContent = content
            coordinator.contentStale = true
        }
        let keepsPlace = coordinator.adopt(rowPlan, id: rowsID)
        if rowPlan == nil { coordinator.showContent() }
        coordinator.syncing = true
        coordinator.relayout()
        if keepsPlace { coordinator.holdAnchor() }
        if let request = scrollRequest, request.serial != coordinator.handledSerial {
            coordinator.handledSerial = request.serial
            coordinator.pending = request
            coordinator.settle = request.animated ? nil : request
            coordinator.applyPending()
        }
        coordinator.syncing = false
        coordinator.buildRows()
    }

    static func dismantleNSView(_ scrollView: LyricsPreviewNSScrollView, coordinator: Coordinator) {
        scrollView.onUserScroll = nil
        scrollView.onLayout = nil
        scrollView.shownOffset = { nil }
        coordinator.stopWatchingClip()
    }

    @MainActor
    final class Coordinator {
        weak var scrollView: LyricsPreviewNSScrollView?
        weak var document: LyricsPreviewDocumentView?
        var host: QuietHostingView<AnyView>?
        /// 交进来的最新那份内容;`contentStale` = 还没换进托管视图。
        var shownContent: Content?
        var contentStale = false
        var onUserScroll: () -> Void = {}
        var handledSerial: Int?
        var pending: LyricsPreviewScrollRequest?
        /// 最近一次不带动画的定位(换显示档、换歌):它跟新内容同一轮到,当时用的还是旧行的位置;新行的位置送到时按它再对一次。
        /// 用户自己滚、或来了带动画的定位(换句)就作废。
        var settle: LyricsPreviewScrollRequest?
        private var rowFrames: [Int: CGRect] = [:]
        private var rowsID: LyricsPreviewRowsID?
        /// 内容在当前宽度下排出来的总高(内容自己报的);还没报到时 nil。
        private var contentHeight: CGFloat?
        private var laidOutWidth: CGFloat = -1
        private var laidOutHeight: CGFloat = -1

        // 长内容(`plan` 非 nil)才用的几样。
        var rowBox = LyricsPreviewRowBox()
        private var plan: LyricsPreviewRowPlan?
        /// 各行重估了几次:布局带着它,行没变、只是重估时也重新量一遍。
        private var rowGeneration = 0
        private var retryScheduled = false
        /// 视口顶上那一行:上面的行量到真高、宽度变了时按它把滚动位置挪回来。
        private var anchor: LyricsPreviewRowStack.Anchor?
        /// 正在按 `anchor` 挪、或文档在变长变短:这时的滚动不改 `anchor`。
        private var holdingAnchor = false
        /// 正在按定位请求滚(或停住滑动)。不是这两种的滚动都算有人在翻:键盘、读屏、选字拖到边上的自动滚动不经过 `onUserScroll`。
        private var placing = false
        private var lastScroll: CGFloat = 0
        /// 正在一起处理新内容和定位请求,处理完统一补建,途中的滚动不各建一次。
        var syncing = false
        private var clipObserver: NSObjectProtocol?

        /// 把 `shownContent` 换进托管视图。纵向按理想高度排,总高由内容自己报上来(不在这里量整份内容,见 11 章决策 187);不固定的话
        /// VStack 每一行都要按弹性试排(见 11 章决策 172)。文档视图比内容高时(新高度还没报到)内容贴顶,行的位置跟画出来的一致。
        func showContent() {
            guard contentStale, let content = shownContent else { return }
            contentStale = false
            host?.rootView = AnyView(
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .coordinateSpace(name: LyricsPreviewRowFrameKey.space)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: LyricsPreviewContentHeightKey.self, value: proxy.size.height)
                    })
                    .onPreferenceChange(LyricsPreviewRowFrameKey.self) { [weak self] frames in
                        self?.rowFramesChanged(frames)
                    }
                    .onPreferenceChange(LyricsPreviewContentHeightKey.self) { [weak self] height in
                        self?.contentHeightChanged(height)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.lyricsPreviewBuiltRows, plan == nil ? nil : LyricsPreviewBuiltRows(
                        rows: rowBox.stack?.built ?? [], box: rowBox, generation: rowGeneration)))
        }

        func rowFramesChanged(_ frames: [Int: CGRect]) {
            rowFrames = frames
            rowsMeasured()
            if pending == nil, let settle { pending = settle }
            applyPending()
        }

        // MARK: 长内容

        /// 换了内容(歌、显示档、对照):长内容按新的行从头估,`id` 没变时留着量到的高度。返回要不要留住读到的那一行
        /// (`LyricsPreviewRowsID.keepsPlace`);跟随时随后到的定位请求照样滚到当前句。
        func adopt(_ new: LyricsPreviewRowPlan?, id: LyricsPreviewRowsID) -> Bool {
            guard id != rowsID else { return false }
            let keepsPlace = id.keepsPlace(from: rowsID)
            rowsID = id
            if new == nil, plan == nil {
                if keepsPlace, let place = readingPlace() { settle = place }
                return false
            }
            plan = new
            rowBox.stack = nil
            if !keepsPlace { anchor = nil }
            laidOutWidth = -1
            return keepsPlace
        }

        /// 普通歌曲此刻视口顶边压着的那一行。停在最顶上时 nil。
        private func readingPlace() -> LyricsPreviewScrollRequest? {
            guard let y = scrollView?.contentView.bounds.origin.y, y > 0,
                  let row = rowFrames.filter({ $0.value.maxY > y }).min(by: { $0.key < $1.key }) else { return nil }
            return LyricsPreviewScrollRequest(row: row.key, anchor: .reading(offset: y - row.value.minY), animated: false,
                                              serial: handledSerial ?? 0)
        }

        /// 建视口附近的行、拆掉滚远了的;要滚去的那一处还没量到时先把那附近建出来(`applyPending` 等着它)。
        private func fillRows() {
            guard rowBox.stack != nil, let clip = scrollView?.contentView else { return }
            let viewport = clip.bounds.height
            guard viewport > 0 else { return }
            if anchor == nil { anchor = rowBox.stack?.anchor(at: clip.bounds.origin.y) }
            var scrolls = [clip.bounds.origin.y]
            if let pending, pending.anchor == .center, let target = rowBox.stack?.scroll(centering: pending.row, viewport: viewport) {
                scrolls.append(clamped(target, clip))
            }
            if rowBox.stack?.show(scrolls: scrolls, viewport: viewport, trims: true) == true { contentStale = true }
        }

        /// 补建并换进托管视图。普通歌曲什么都不做。
        func buildRows() {
            guard rowBox.stack != nil else { return }
            fillRows()
            showContent()
            guard pending != nil, !retryScheduled else { return }
            // 新行的位置跟上一份内容一模一样时 preference 不报,等着的定位在下一轮补做。
            retryScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.retryScheduled = false
                self?.applyPending()
            }
        }

        /// 可视区大小变了。
        func viewportChanged() {
            relayout()
            holdAnchor()
            buildRows()
        }

        /// 建出来的行量到了真高(`LyricsPreviewRowsLayout` 记的):内容总高跟着变,视口顶上那一行留在原处。
        private func rowsMeasured() {
            guard rowBox.stack != nil else { return }
            relayout()
            holdAnchor()
        }

        func holdAnchor() {
            guard let anchor, let y = rowBox.stack?.y(of: anchor), let scrollView else { return }
            let clip = scrollView.contentView
            // 先比没收过的:没挪的时候原样留着,拉过头回弹中的滚动位置不碰。
            guard abs(y - clip.bounds.origin.y) >= 0.5 else { return }
            let target = clamped(y.rounded(), clip)
            guard target != clip.bounds.origin.y else { return }
            holdingAnchor = true
            clip.scroll(to: NSPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(clip)
            holdingAnchor = false
        }

        private func clamped(_ y: CGFloat, _ clip: NSClipView) -> CGFloat {
            min(max(0, y), max(0, (scrollView?.documentView?.frame.height ?? 0) - clip.bounds.height))
        }

        func watchClip(_ clip: NSClipView) {
            clip.postsBoundsChangedNotifications = true
            clipObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.clipMoved() }
            }
        }

        func stopWatchingClip() {
            if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
            clipObserver = nil
        }

        private func clipMoved() {
            guard let stack = rowBox.stack, let clip = scrollView?.contentView else { return }
            let scroll = clip.bounds.origin.y
            if !holdingAnchor {
                anchor = stack.anchor(at: scroll)
                // 长内容滚一下就有新行报位置,不作废的话马上又被拉回最近那次定位。
                if !placing, !syncing, scroll != lastScroll { settle = nil }
            }
            lastScroll = scroll
            if !syncing { buildRows() }
        }

        /// 行的高度变了(换显示模式、换歌、换宽度),文档视图跟着长短,再按新位置对一次。
        func contentHeightChanged(_ height: CGFloat) {
            contentHeight = height
            relayout()
            rowsMeasured()
            if pending == nil, let settle { pending = settle }
            applyPending()
        }

        /// 文档视图跟可视区一样宽,高度是内容报上来的总高。宽度一变内容按新宽度重排、报来新高度,再走一次这里。
        /// 滚动容器每轮布局都来调,只比尺寸、不量内容。
        func relayout() {
            guard let scrollView, let document, let host else { return }
            let width = Self.documentWidth(scrollView)
            guard width > 0 else { return }
            if let plan, width != laidOutWidth { restack(plan, width: width) }
            let height = ceil(rowBox.stack?.contentHeight ?? contentHeight ?? scrollView.contentSize.height)
            guard width != laidOutWidth || height != laidOutHeight else { return }
            laidOutWidth = width
            laidOutHeight = height
            let size = CGSize(width: width, height: max(height, 1))
            holdingAnchor = true
            defer { holdingAnchor = false }
            if document.frame.size != size { document.setFrameSize(size) }
            if host.frame != document.bounds { host.frame = document.bounds }
        }

        /// 长内容按新宽度重估各行,建着的行随后按新宽度重新量。
        private func restack(_ plan: LyricsPreviewRowPlan, width: CGFloat) {
            rowBox.width = max(0, width - 2 * plan.horizontalInset)
            let estimates = plan.estimates(rowBox.width)
            if rowBox.stack == nil {
                rowBox.stack = LyricsPreviewRowStack(estimates: estimates, spacing: plan.spacing, top: plan.topInset,
                                                     bottom: plan.bottomInset)
            } else {
                rowBox.stack?.replaceEstimates(estimates)
            }
            rowGeneration += 1
            contentStale = true
        }

        /// 按「竖滚动条一直占着位置」的宽度排:传统滚动条出没会改 `contentSize.width`,按它排的话内容高度跟着变,
        /// 又决定滚动条出不出来。悬浮滚动条不占宽度,两种算法一样。
        static func documentWidth(_ scrollView: NSScrollView) -> CGFloat {
            guard scrollView.hasVerticalScroller, scrollView.scrollerStyle == .legacy else { return scrollView.contentSize.width }
            return NSScrollView.contentSize(forFrameSize: scrollView.frame.size, horizontalScrollerClass: nil,
                                            verticalScrollerClass: NSScroller.self, borderType: scrollView.borderType,
                                            controlSize: .regular, scrollerStyle: .legacy).width
        }

        func applyPending() {
            guard let request = pending, let scrollView else { return }
            placing = true
            defer { placing = false }
            let clip = scrollView.contentView
            let target: CGFloat
            switch request.anchor {
            case .top:
                target = 0
            case .reading(let offset):
                guard let frame = rowFrames[request.row] else { return }
                target = frame.minY + offset
            case .center:
                if let stack = rowBox.stack {
                    // 落点那一屏都量过才滚:只有这一行量过的话,周围的行换上真高又把它挤偏。
                    guard let y = stack.scroll(centering: request.row, viewport: clip.bounds.height),
                          stack.isMeasured(from: clamped(y, clip), viewport: clip.bounds.height) else { return }
                    target = y
                } else {
                    guard let frame = rowFrames[request.row] else { return }
                    target = frame.midY - clip.bounds.height / 2
                }
            }
            pending = nil
            let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
            let origin = NSPoint(x: 0, y: min(max(0, target.rounded()), maxY))
            guard origin != clip.bounds.origin else { return }
            let animated = request.animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            // 从此刻画在屏上的位置起滑:上一段还没走完时接着走,不先跳回它的终点。
            let shown = animated ? shownOriginY(clip) : clip.bounds.origin.y
            cancelAnimation()
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            if animated { slide(clip, by: slideDistance(shown - origin.y, clip)) }
            if DebugDeepLinks.isEnabled, animated, let probe = LyricsPreviewClickProbe.take() {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(probe.delayMs)) { [weak self] in
                    self?.probeClick(dy: probe.dy)
                }
            }
        }

        /// 画面位置减落点位置(文档坐标,向下为正):滑动还在走时非 nil。
        func shownOffset() -> CGFloat? {
            guard let scrollView, let layer = scrollView.contentView.layer,
                  layer.animation(forKey: Self.slideKey) != nil else { return nil }
            let clip = scrollView.contentView
            let offset = shownOriginY(clip) - clip.bounds.origin.y
            return abs(offset) < 0.5 ? nil : offset
        }

        /// `debug/preview-click`:往可视区正中(加 `dy`)此刻画着的那一行的时间按钮点一下,跟真点击同一条路
        /// (`NSApp.sendEvent` 按下、30 毫秒后松开),记下画面上是哪一行、按落点算是哪一行、命中了谁、跳到了哪一行。
        private func probeClick(dy: CGFloat) {
            guard let scrollView, let window = scrollView.window, let host, var top = window.contentView else { return }
            while let parent = top.superview { top = parent }
            let clip = scrollView.contentView
            let target = clip.bounds.origin.y
            let shown = shownOriginY(clip)
            let probeY = clip.bounds.height / 2 + dy
            // 行间空白算上面那一行。
            func row(at y: CGFloat) -> Int? { rowFrames.filter { $0.value.minY <= y }.max { $0.value.minY < $1.value.minY }?.key }
            guard let drawnRow = row(at: shown + probeY), let frame = rowFrames[drawnRow] else {
                LyricsPreviewClickProbe.finish(["error": "no row at probe point"])
                return
            }
            // 时间按钮在行首那一栏、靠右排(`LyricsCompareLayout.timeWidth`),点在字上;纵向点在第一行字的中间。
            let drawnY = frame.minY + 10
            let docPoint = NSPoint(x: frame.minX + LyricsCompareLayout.timeWidth - 20, y: drawnY - shown + target)
            let windowPoint = host.convert(docPoint, to: nil)
            let modelRow = row(at: docPoint.y)
            let hit = top.hitTest(windowPoint)
            let report: [String: Any] = [
                "sliding": abs(shown - target) >= 0.5, "shownY": shown, "targetY": target,
                "drawnRow": drawnRow, "modelRow": modelRow.map { $0 as Any } ?? NSNull(),
                "hitView": hit.map { String(describing: type(of: $0)) } ?? "nil",
            ]
            LyricsPreviewClickProbe.seekedRow = nil
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            }
            // 经 `NSApp.sendEvent` 送,跟真点击一样先过本地事件监听(`redirect`)再交给窗口;直接调视图的 `mouseDown`,
            // SwiftUI 按钮不响应。
            Task { @MainActor in
                NSApp.preventWindowOrdering()
                if let e = event(.leftMouseDown) { NSApp.sendEvent(e) }
                try? await Task.sleep(nanoseconds: 30_000_000)
                if let e = event(.leftMouseUp) { NSApp.sendEvent(e) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                let seeked: Any = LyricsPreviewClickProbe.seekedRow.map { $0 as Any } ?? NSNull()
                LyricsPreviewClickProbe.finish(report.merging(["seekedRow": seeked]) { $1 })
            }
        }

        /// clip view 的图层此刻画在屏上的滚动位置(滑动动画走到哪了);图层的 bounds 原点就是 clip view 的 bounds 原点。
        private func shownOriginY(_ clip: NSClipView) -> CGFloat {
            clip.layer?.presentation()?.bounds.origin.y ?? clip.bounds.origin.y
        }

        /// 长内容只有落点上下 `buildMargin` 屏里有行:更远的跳转从那么远处滑进来,不经过没建的地方。
        private func slideDistance(_ distance: CGFloat, _ clip: NSClipView) -> CGFloat {
            guard rowBox.stack != nil else { return distance }
            let limit = clip.bounds.height * LyricsLayerRowWindow.buildMargin
            return min(max(distance, -limit), limit)
        }

        /// 已经落到目标位置的 clip view 挂一条加法动画:从差 `delta` 的地方走回 0,时长和曲线不变。起步时刻是这一轮提交那一刻,
        /// 之后主线程再卡也不影响,渲染服务逐帧插值。
        private func slide(_ clip: NSClipView, by delta: CGFloat) {
            guard let layer = clip.layer, abs(delta) > 0.5 else { return }
            let animation = CABasicAnimation(keyPath: "bounds.origin.y")
            animation.isAdditive = true
            animation.fromValue = delta
            animation.toValue = 0
            animation.duration = LyricsPreviewScrollView.scrollAnimationDuration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
            animation.fillMode = .backwards
            layer.add(animation, forKey: Self.slideKey)
        }

        private static var slideKey: String { "lyricsPreviewSlide" }

        /// 停掉正在走的程序滚动:用户一动手就以他为准,别跟动画抢。停在此刻画在屏上的位置,不跳到终点。
        func cancelAnimation() {
            guard let scrollView, let layer = scrollView.contentView.layer,
                  layer.animation(forKey: Self.slideKey) != nil else { return }
            let clip = scrollView.contentView
            let shown = shownOriginY(clip)
            let wasPlacing = placing
            placing = true
            defer { placing = wasPlacing }
            layer.removeAnimation(forKey: Self.slideKey)
            clip.scroll(to: NSPoint(x: 0, y: shown.rounded()))
            scrollView.reflectScrolledClipView(clip)
        }
    }
}

/// `debug/preview-click` 的一次性请求和结果:下一次跟随滑动开始 `delayMs` 毫秒后点一下(`probeClick`),结果写进
/// `preview-click.json`。只在调试深链开着时用。
@MainActor
enum LyricsPreviewClickProbe {
    struct Request {
        var delayMs: Int
        var dy: CGFloat
    }

    private static var pending: Request?
    /// 预览的时间按钮最近一次跳到第几行(`LyricsManagerPreviewList` 报)。
    static var seekedRow: Int?

    static func arm(delayMs: Int, dy: CGFloat) {
        pending = Request(delayMs: delayMs, dy: dy)
    }

    static func take() -> Request? {
        defer { pending = nil }
        return pending
    }

    static func finish(_ report: [String: Any]) {
        DebugDeepLinks.writeJSON(report, name: "preview-click.json")
    }
}

/// 预览内容的总高,文档视图按它定高。
struct LyricsPreviewContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 嵌在别的 SwiftUI 窗口里的托管视图:自己刷新时不往父视图报约束失效。NSHostingView 每次刷新都置 `needsUpdateConstraints`,
/// 父类那份标志一置就沿父视图一路报到窗口根的 SwiftUI 宿主,整扇窗跟着重排、重算最小尺寸(逐字染色每帧一次就是整窗每帧重排)。
/// 只给 `sizingOptions = []`、尺寸由外面定的宿主用。见 11 章决策 187。
/// 自己那一趟约束更新不能省:NSHostingView 在那一趟里推进隐式动画,省掉的话换值照样刷新、动画却停在起点(换句的颜色、
/// 逐字染色那一层的退场淡出都停住)。所以待更新只记在这里、getter 照报,自己 layout 时先跑完这一子树的约束更新;
/// 别置父类那份标志,也别直接调 `updateConstraints()`(不推进动画)。见 11 章决策 199。
class QuietHostingView<Content: View>: NSHostingView<Content> {
    private var updatePending = false

    override var needsUpdateConstraints: Bool {
        get { updatePending || super.needsUpdateConstraints }
        set {
            if newValue {
                updatePending = true
                needsLayout = true
            } else {
                updatePending = false
                super.needsUpdateConstraints = false
            }
        }
    }

    override func layout() {
        if updatePending { updateConstraintsForSubtreeIfNeeded() }
        updatePending = false
        super.layout()
    }
}

/// 预览里每一行在内容里的位置(按行号),滚到当前句用。
struct LyricsPreviewRowFrameKey: PreferenceKey {
    static let space = "lyricsPreviewContent"
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// 把这一行在预览内容里的位置报给 `LyricsPreviewScrollView`。
    func lyricsPreviewRowFrame(_ index: Int) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: LyricsPreviewRowFrameKey.self,
                                   value: [index: proxy.frame(in: .named(LyricsPreviewRowFrameKey.space))])
        })
    }
}

final class LyricsPreviewDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// 认得出用户自己滚动的 `NSScrollView`;顶边渐隐是一层图层蒙版,滚动条那一列不蒙。
final class LyricsPreviewNSScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?
    var onLayout: (() -> Void)?
    /// 画面位置减落点位置(文档坐标,向下为正),换句滑动还在走时非 nil(`Coordinator.shownOffset`)。
    var shownOffset: () -> CGFloat? = { nil }
    private var eventMonitor: Any?
    /// 这一次按下时的滑动量:按住到松开都按它挪,松手那一刻滑没滑完都跟按下时对得上同一处。
    private var pressOffset: CGFloat?
    var topFadeHeight: CGFloat = 0 {
        didSet { if topFadeHeight != oldValue { needsLayout = true } }
    }

    private let fadeMask = CALayer()
    private let fadeGradient = CAGradientLayer()
    private let fadeBody = CALayer()
    private let scrollerColumn = CALayer()
    private var liveScrollObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        fadeGradient.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        fadeGradient.startPoint = CGPoint(x: 0.5, y: 0)
        fadeGradient.endPoint = CGPoint(x: 0.5, y: 1)
        fadeBody.backgroundColor = NSColor.black.cgColor
        scrollerColumn.backgroundColor = NSColor.black.cgColor
        for layer in [fadeGradient, fadeBody, scrollerColumn] { fadeMask.addSublayer(layer) }
        // 拖滚动条也算用户在滚。
        liveScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: self, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onUserScroll?() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let liveScrollObserver { NotificationCenter.default.removeObserver(liveScrollObserver) }
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        } else if window != nil, eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.redirectedEvents) { [weak self] event in
                guard let self else { return event }
                return event.type == .keyDown ? self.leaveOnTab(event) : self.redirect(event)
            }
        }
    }

    private static let redirectedEvents: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
        .otherMouseDown, .otherMouseDragged, .otherMouseUp, .mouseMoved, .keyDown,
    ]

    /// 点选过歌词文字之后焦点停在那块可选文字上,它自己没有下一站、Tab 又不往外冒,一按就卡住:从整块预览的外面接着走。
    /// 整块预览本身不进 Tab 顺序(`.focusable(false)`),理由见 11 章决策 222。
    private func leaveOnTab(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard event.keyCode == 48, modifiers.isEmpty, event.window === window, let window,
              let focused = window.firstResponder as? NSView, focused.isDescendant(of: self),
              focused.nextValidKeyView == nil else { return event }
        if event.modifierFlags.contains(.shift) {
            window.selectKeyView(preceding: self)
        } else {
            window.selectKeyView(following: self)
        }
        return window.firstResponder === focused ? event : nil
    }

    /// 换句滑动那 0.45 秒里 clip view 已在目标位置、图层还在从旧位置滑过来,点击和悬停按落点判会落到相邻那句。落在可视区里的
    /// 鼠标事件在本地事件监听里(窗口分发之前)改写成画面上那一点,滑动本身不动。别改成在 `hitTest` 或视图的 `mouseDown` 里挪点:
    /// SwiftUI 按窗口正在分发的那个事件取位置,挪了不生效;也别在 `mouseDown` 里先停住滑动:分发途中滚动会让这次按下作废。
    /// 见 11 章决策 189。
    private func redirect(_ event: NSEvent) -> NSEvent {
        guard event.window === window, let document = documentView else { return event }
        let offset: CGFloat?
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            pressOffset = contains(event) ? shownOffset() : nil
            offset = pressOffset
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            offset = pressOffset
            pressOffset = nil
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            offset = pressOffset
        default:
            offset = contains(event) ? shownOffset() : nil
        }
        guard let offset else { return event }
        return Self.shifted(event, by: offset, in: document) ?? event
    }

    private func contains(_ event: NSEvent) -> Bool {
        contentView.bounds.contains(contentView.convert(event.locationInWindow, from: nil))
    }

    /// 同一个事件挪到画面上那一点:文档坐标里纵向加 `offset`。
    static func shifted(_ event: NSEvent, by offset: CGFloat, in view: NSView) -> NSEvent? {
        var point = view.convert(event.locationInWindow, from: nil)
        point.y += view.isFlipped ? offset : -offset
        return NSEvent.mouseEvent(with: event.type, location: view.convert(point, to: nil), modifierFlags: event.modifierFlags,
                                  timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                  eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
    }

    override func scrollWheel(with event: NSEvent) {
        // 只认用户手上在滚的那几下:触控板松手后的惯性(momentumPhase 非空)不算,老式滚轮 phase 为空也算。
        if event.momentumPhase.isEmpty, event.phase.isEmpty || event.phase.contains(.began) || event.phase.contains(.changed) {
            onUserScroll?()
        }
        super.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        updateFadeMask()
        onLayout?()
    }

    private func updateFadeMask() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = layer.bounds
        let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle)
        let contentWidth = max(0, bounds.width - scrollerWidth)
        let fade = min(topFadeHeight, bounds.height)
        fadeMask.frame = bounds
        // 图层坐标按视图是否翻转走;这个视图不翻转,顶边在 maxY。
        let flipped = layer.contentsAreFlipped()
        fadeGradient.frame = CGRect(x: 0, y: flipped ? 0 : bounds.height - fade, width: contentWidth, height: fade)
        fadeGradient.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fadeGradient.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        fadeBody.frame = CGRect(x: 0, y: flipped ? fade : 0, width: contentWidth, height: bounds.height - fade)
        scrollerColumn.frame = CGRect(x: contentWidth, y: 0, width: bounds.width - contentWidth, height: bounds.height)
        if layer.mask !== fadeMask { layer.mask = fadeMask }
        CATransaction.commit()
    }
}
