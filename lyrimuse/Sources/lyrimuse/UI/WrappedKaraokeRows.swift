import AppKit
import LyrimuseCore
import os
import SwiftUI

// 悬浮歌词「长句处理 = 换行」时带逐字填色的主行:按可用宽度把这一句切成几行,每一行是一条
// `OverlayLyricScrollView`(滚动模式那一套图层行,装得下所以不滚),各自按自己那几个字的时间轴
// 用 CAKeyframeAnimation 填色 —— 装好之后主线程不再按帧参与。
//
// 之前是 30Hz `TimelineView` 包整个 `WrapLayout`、每个字一个渐变 `Text`:悬浮窗里任何一个逐帧
// 子视图都会带着整窗每拍布局 + 显示列表 + 图层提交一遍。实测只开悬浮歌词、
// 播放中,换行模式 9.3%、滚动模式(已经是图层路)4.0%。新用户默认就是换行模式。
//
// 折行跟 `WrapLayout` 同一个算法(`WrapLayoutMath.rows`:贪心、字间距 0),量宽跟滚动模式的图层行
// 同一个量法(`MenuBarMarqueeRenderer.width`),所以每一行的宽度跟那一行图层里画出来的长图逐点一致。
// 行高用图层行自己的式子(字高 +2 接住下伸部分,见 `OverlayLyricScrollView.textHeight`),行间不再
// 另加 `WrapLayout` 那 2pt:两者的行距因此相等。
//
// 描边:每一行的长图四周各留一圈描边预留(`LyricLayerStroke.inset`),行与行的这圈预留**互相重叠**
// (行距只算字高),整块的外沿跟 SwiftUI 那条「整句套一次 lyricsTextStroke、四周 padding 一圈」一样。
//
// 鼠标命中:布局时把「文字实际占据的矩形」写进 `WrapContentRectSink`(同 `WrapLayout` 的约定,
// owner 用调用方给的那一行的身份),悬浮窗的「鼠标经过时避开」/ 控制排热区照旧读它。
//
// 换句时各行的长图在后台画(`OverlayRowRaster`),整句几行画好后在同一拍里一起换上(行数增减也在这一刻);
// 画好之前各行原样显示上一句。只是暂停 / 恢复 / 重锚这类不换图的变化当场处理,第一次出现时当场画。见 04 章决策 50。
struct WrappedKaraokeRows: NSViewRepresentable {
    struct Spec: Equatable {
        var lineKey: String
        var words: [SyncedLyricWord]
        /// 非 nil = 开了逐词罗马音:折行的单位是「一组」(字 + 读音一列),不会把一组拆到两行。
        var groups: [SyncedLyricWordGroup]?
        /// 同 `OverlayScrollingLyricRow.Spec.romaGap`,原样交给每一行,行距也按它算。
        var romaGap: CGFloat = 0
        /// 同 `OverlayScrollingLyricRow.Spec.readingPosition`,原样交给每一行。
        var readingPosition: PerWordReadingPosition = .standard
        var font: NSFont
        var romaFont: NSFont
        var baseColor: NSColor
        var fillColor: NSColor
        var romaBaseColor: NSColor
        var romaFillColor: NSColor
        var stroke: LyricLayerStroke?
        var rowAlignment: WrapLayoutMath.RowAlignment
        var paused: Bool
        /// 同 OverlayScrollingLyricRow.Spec 的两项,原样交给每一行。
        var timingEpoch: Int = 0
        var rate: Double = 1
        /// 同 `OverlayScrollingLyricRow.Spec.rainbow`,原样交给每一行(每行各按自己的字宽算一圈)。
        var rainbow: Bool = false
        var rainbowPaused: Bool? = nil
    }

    let spec: Spec
    let nowMs: () -> Int
    var contentRectSink: WrapContentRectSink? = nil
    var sinkOwner: AnyHashable? = nil
    /// 只在后台把这一句出好图放进 `WrappedRowImageCache`,不显示(换句动画预先画下一句,见 `LyricsOverlayView.nextMainPrewarm`)。
    var prewarmOnly = false

    func makeNSView(context: Context) -> WrappedKaraokeRowsView { WrappedKaraokeRowsView() }

    func updateNSView(_ view: WrappedKaraokeRowsView, context: Context) {
        view.prewarmOnly = prewarmOnly
        view.contentRectSink = contentRectSink
        view.sinkOwner = sinkOwner
        view.apply(spec: spec, nowMs: nowMs)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WrappedKaraokeRowsView, context: Context) -> CGSize? {
        let geo = nsView.geometry(spec: spec, width: proposal.width.flatMap { $0.isFinite ? $0 : nil })
        if let width = WrapLayoutMath.usableWidth(proposal.width) {
            nsView.sizedWidth = width
            // 跟 `WrapLayout.placeSubviews` 同一个时机的等价物:悬浮窗读热区的那条 GeometryReader
            // 在这一行定尺寸之后才求值,这里先写好,不必等 AppKit 那一趟 layout。
            nsView.report(geo)
        }
        return geo.size
    }
}

@MainActor
final class WrappedKaraokeRowsView: NSView {
    /// 一句歌词按某个宽度折好之后的几何。纯计算,`sizeThatFits` 与 `layout` 共用。
    struct Geometry {
        /// 每一行的条目下标(条目 = 字,或开了逐词罗马音时的一组)。
        var rows: [WrapLayoutMath.Row]
        var itemWidths: [CGFloat]
        /// 每一项末尾空白的宽度(英文逐字歌词的词常带一个尾随空格)。一行的最后一项的尾随空白不算进对齐:
        /// 不然居中的行左偏半个空格,靠右的行离右边缘差一个空格。
        var trailingSpaceWidths: [CGFloat]
        /// 整句从右往左排(`LyricTextDirection`):每一行的图层行镜像过,行尾空白落在左端。
        var rightToLeft: Bool
        var inset: CGFloat
        var pitch: CGFloat
        var wrapWidth: CGFloat
        var size: CGSize

        /// 每一项的宽:一个字,或开了逐词罗马音时的一组。下一句预览拿它定断点(`WrapLayout.breakWidths`),
        /// 开唱后跟这里断在同一处,两边必须是同一个量法(04 章决策 84)。
        @MainActor
        static func itemWidths(words: [SyncedLyricWord], groups: [SyncedLyricWordGroup]?, font: NSFont,
                               romaFont: NSFont, strokeInset inset: CGFloat) -> [CGFloat] {
            // 量法同 `OverlayLyricScrollView`:混了两种方向的词按整行的方向量。
            let rightToLeft = LyricTextDirection.isRightToLeft(words.map(\.text).joined())
            guard let groups else {
                return words.map { MenuBarMarqueeRenderer.width(of: $0.text, font: font, lineRightToLeft: rightToLeft) }
            }
            // 列宽按 `OverlayRowLayout.columnWidth`;读音两侧留白、没有读音的组按一个空格占位 ——
            // 跟 `OverlayRowLayout.layOut` 逐项一致,两边量出来的行宽才对得上。
            let pad = OverlayRowLayout.romaSidePadding(strokeInset: inset)
            return groups.map { g in
                let main = g.words.reduce(CGFloat(0)) {
                    $0 + MenuBarMarqueeRenderer.width(of: $1.text, font: font, lineRightToLeft: rightToLeft)
                }
                let r = MenuBarMarqueeRenderer.width(of: g.romanization ?? " ", font: romaFont) + pad * 2
                let tail = OverlayRowLayout.trailingWhitespace(of: g.words)
                return OverlayRowLayout.columnWidth(
                    main: main, roma: r,
                    trailingSpace: tail.isEmpty ? 0 : MenuBarMarqueeRenderer.width(of: tail, font: font))
            }
        }

        @MainActor
        init(spec: WrappedKaraokeRows.Spec, width: CGFloat?) {
            let inset = spec.stroke?.inset ?? 0
            let pitch = OverlayRowLayout.blockHeight(
                main: Self.textHeight(spec.font),
                roma: spec.groups == nil ? nil : Self.textHeight(spec.romaFont),
                romaGap: spec.romaGap)
            self.inset = inset
            self.pitch = pitch
            rightToLeft = LyricTextDirection.isRightToLeft(spec.words.map(\.text).joined())
            let widths = Self.itemWidths(words: spec.words, groups: spec.groups, font: spec.font,
                                         romaFont: spec.romaFont, strokeInset: inset)
            itemWidths = widths
            // 按组排时一组末尾是读音那一列,不扣。
            trailingSpaceWidths = spec.groups == nil
                ? spec.words.map { w in
                    let tail = String(w.text.reversed().prefix { $0.isWhitespace }.reversed())
                    return tail.isEmpty ? 0 : MenuBarMarqueeRenderer.width(of: tail, font: spec.font)
                }
                : Array(repeating: 0, count: widths.count)
            let sizes = widths.map { CGSize(width: $0, height: pitch) }
            // 按组折行时一组本来就是一个词;逐字时英文按音节切,不能在词中间断(见 WrapLayoutMath.rows)。
            let breakBefore = spec.groups == nil
                ? WrapLayoutMath.breakOpportunities(texts: spec.words.map(\.text)) : nil
            if let width {
                wrapWidth = max(1, width - 2 * inset)
                rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: wrapWidth, horizontalSpacing: 0,
                                           breakBefore: breakBefore)
                size = CGSize(width: width, height: CGFloat(rows.count) * pitch + 2 * inset)
            } else {
                // 没有宽度限制 = 在问「不折行要多宽」(`DuetStageInsetLayout` 拿它量自然宽),铺成一行如实作答。
                let natural = WrapLayoutMath.unconstrainedSize(sizes: sizes, horizontalSpacing: 0)
                wrapWidth = natural.width
                rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: .infinity, horizontalSpacing: 0)
                size = CGSize(width: natural.width + 2 * inset, height: pitch + 2 * inset)
            }
        }

        /// 同 `OverlayLyricScrollView.textHeight`:行框和位图必须同一个式子,否则字会被裁。
        static func textHeight(_ font: NSFont) -> CGFloat {
            ceil(font.ascender - font.descender + font.leading) + 2
        }

        /// 文字实际占据的矩形(本视图坐标,y 向下),给鼠标命中判定用。
        var contentRect: CGRect {
            WrapLayoutMath.contentBounds(
                rows: rows, bounds: CGRect(x: inset, y: inset, width: wrapWidth, height: size.height - 2 * inset),
                verticalSpacing: 0, rowAlignment: alignment)
        }

        var alignment: WrapLayoutMath.RowAlignment = .center
    }

    var contentRectSink: WrapContentRectSink?
    var sinkOwner: AnyHashable?
    /// 最近一次 `sizeThatFits` 收到的有限提议宽度,画的时候按它折行(见 `WrapLayoutMath.drawWidth`)。
    var sizedWidth: CGFloat?
    var prewarmOnly = false
    /// 预热模式下最近一次交给出图队列的各行规格:同一批不重复画。
    private var prewarmedSpecs: [OverlayScrollingLyricRow.Spec] = []

    private var spec: WrappedKaraokeRows.Spec?
    private var nowMs: (() -> Int)?
    /// 这一句按各个宽度折好的几何(没有宽度限制记在 -1 下),换了规格就清。一次布局里 `sizeThatFits` 要问好几回、
    /// `layout` 再排一遍,同一句同一宽度只量一次。
    private var geometryMemoSpec: WrappedKaraokeRows.Spec?
    private var geometryMemo: [CGFloat: Geometry] = [:]
    private var rowViews: [OverlayLyricScrollView] = []

    /// 一行要显示成什么:落点和规格。
    private struct RowTarget {
        var frame: CGRect
        var spec: OverlayScrollingLyricRow.Spec
    }

    /// 后台在画的那一句:各行的目标和排版。画好之前各行原样显示上一句。
    private struct PendingRows {
        var generation: Int
        var targets: [RowTarget]
        var geometries: [OverlayRowGeometry]
    }

    private var pending: PendingRows?
    private var renderGeneration = 0
    /// 最新一批的世代号,出图队列开画前看一眼:排队期间又来了更新的一批(快速换句、拖进度、拖宽度反复折行),
    /// 这批画了也会在 finishRender 被丢掉,不画。
    private let latestRender = RowRasterGeneration()
    /// 一句的几行在一个任务里依次画完,再一起回主线程。
    private static let rasterQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.wrapped-rows-raster",
                                                   qos: .userInteractive)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func apply(spec next: WrappedKaraokeRows.Spec, nowMs: @escaping () -> Int) {
        self.nowMs = nowMs
        let changed = spec != next
        spec = next
        if changed { needsLayout = true }
        // 每一行自己有漂移门与去重(`OverlayLyricScrollView.apply`),这里按原样把这一刻的时钟递下去:
        // 暂停 / 恢复 / 锚点重发都靠它重装动画。
        layoutRows(nowMs: nowMs())
    }

    override func layout() {
        super.layout()
        if let nowMs { layoutRows(nowMs: nowMs()) }
    }

    func geometry(spec: WrappedKaraokeRows.Spec, width: CGFloat?) -> Geometry {
        if geometryMemoSpec != spec || geometryMemo.count >= 8 {
            geometryMemoSpec = spec
            geometryMemo.removeAll(keepingCapacity: true)
        }
        let key = width ?? -1
        if let g = geometryMemo[key] { return g }
        let g = Geometry(spec: spec, width: width)
        geometryMemo[key] = g
        return g
    }

    func report(_ geo: Geometry) {
        guard let sink = contentRectSink else { return }
        var g = geo
        g.alignment = spec?.rowAlignment ?? .center
        sink.rect = g.contentRect
        sink.owner = sinkOwner
    }

    private func layoutRows(nowMs: Int) {
        guard let spec, bounds.width > 0 else { return }
        var geo = geometry(spec: spec, width: WrapLayoutMath.drawWidth(sized: sizedWidth, bounds: bounds.width))
        geo.alignment = spec.rowAlignment
        report(geo)

        let scale = window?.backingScaleFactor ?? 2
        let targets = geo.rows.enumerated().map { i, row in
            RowTarget(frame: rowFrame(row, index: i, geo: geo, alignment: spec.rowAlignment, scale: scale),
                      spec: rowSpec(spec, row: row, index: i, rightToLeft: geo.rightToLeft))
        }
        if prewarmOnly {
            prewarm(targets, scale: scale)
            return
        }
        // 每一行装着的都已经是要的长图:只更新落点与时机(暂停 / 恢复 / 重锚都靠这条重装动画)。
        if targets.count == rowViews.count, zip(rowViews, targets).allSatisfy({ $0.showsImages(of: $1.spec) }) {
            pending = nil
            for (view, target) in zip(rowViews, targets) {
                if view.frame != target.frame { view.frame = target.frame }
                view.nowProvider = self.nowMs
                view.apply(spec: target.spec, nowMs: nowMs)
            }
            return
        }
        // 后台在画的就是这几张长图:记下最新的落点与时机,画好时照它装。
        if let p = pending, p.targets.count == targets.count,
           zip(p.targets, targets).allSatisfy({ OverlayScrollingLyricRow.Spec.sameImages($0.spec, $1.spec) }) {
            pending?.targets = targets
            return
        }
        if DebugDeepLinks.isEnabled { WrappedRowImageCache.logLookup(targets.map(\.spec), scale: scale, fresh: rowViews.isEmpty) }
        // 缓存里有这一行的墨迹就不再量:上下交替时开唱的那一句上一拍作为下一句排过、画过(04 章决策 111)。
        let geometries = targets.map {
            OverlayLyricScrollView.geometry(spec: $0.spec, scale: scale,
                                            ink: WrappedRowImageCache.ink(for: $0.spec, scale: scale))
        }
        // 一行都还没有(刚出现):先找缓存(换句动画预先画好的下一句、上下交替时上一拍的下一句、编辑台跟真窗口显示的同一句),
        // 没有的当场画,不留一拍空白。
        if rowViews.isEmpty {
            pending = nil
            let images = zip(geometries, targets).map { g, t in
                WrappedRowImageCache.images(for: t.spec, scale: g.scale) ?? {
                    let rendered = OverlayRowRaster.render(g, spec: t.spec)
                    WrappedRowImageCache.store(rendered, geometry: g, for: t.spec)
                    return rendered
                }()
            }
            install(targets, geometries: geometries, images: images, nowMs: nowMs)
            return
        }
        renderGeneration &+= 1
        let generation = renderGeneration
        pending = PendingRows(generation: generation, targets: targets, geometries: geometries)
        let batch = RowRasterBatch(items: zip(geometries, targets).map { ($0, $1.spec) })
        // 后台任务只拿弱引用:视图在画的这段时间里被拆掉时,最后一次释放不能落在出图队列上。
        let owner = WeakRowsView(self)
        let latest = latestRender
        latest.set(generation)
        Self.rasterQueue.async {
            guard latest.isCurrent(generation) else { return }
            let result = RowRasterResult(images: batch.items.map { OverlayRowRaster.render($0.0, spec: $0.1) })
            DispatchQueue.main.async {
                MainActor.assumeIsolated { owner.view?.finishRender(generation: generation, images: result.images) }
            }
        }
    }

    /// 预热:缓存里还没有的行交给出图队列,画好只进缓存。
    private func prewarm(_ targets: [RowTarget], scale: CGFloat) {
        let specs = targets.map(\.spec)
        if specs.count == prewarmedSpecs.count,
           zip(specs, prewarmedSpecs).allSatisfy({ WrappedRowImageCache.sameImageKey($0, $1) }) { return }
        prewarmedSpecs = specs
        let missing = targets.filter { WrappedRowImageCache.images(for: $0.spec, scale: scale) == nil }
        guard !missing.isEmpty else { return }
        let geometries = missing.map { OverlayLyricScrollView.geometry(spec: $0.spec, scale: scale) }
        let batch = RowRasterBatch(items: zip(geometries, missing).map { ($0, $1.spec) })
        Self.rasterQueue.async {
            let result = RowRasterResult(images: batch.items.map { OverlayRowRaster.render($0.0, spec: $0.1) })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for (item, images) in zip(batch.items, result.images) {
                        WrappedRowImageCache.store(images, geometry: item.0, for: item.1)
                    }
                }
            }
        }
    }

    /// 后台画好了:还是最新的那一句就整句换上,否则丢掉(更新的一句已经在画)。
    private func finishRender(generation: Int, images: [OverlayRowImages]) {
        guard let p = pending, p.generation == generation, p.targets.count == images.count else { return }
        pending = nil
        // 画的这段时间里窗口换到了比例不同的屏:按新比例重排重画。
        if let scale = window?.backingScaleFactor, p.geometries.contains(where: { $0.scale != scale }) {
            if let nowMs { layoutRows(nowMs: nowMs()) }
            return
        }
        for (target, (geometry, rowImages)) in zip(p.targets, zip(p.geometries, images)) {
            WrappedRowImageCache.store(rowImages, geometry: geometry, for: target.spec)
        }
        install(p.targets, geometries: p.geometries, images: images, nowMs: nowMs?() ?? 0)
    }

    /// 按目标行数增减行视图,逐行换上长图、摆位、重装动画。
    private func install(_ targets: [RowTarget], geometries: [OverlayRowGeometry],
                         images: [OverlayRowImages], nowMs: Int) {
        while rowViews.count < targets.count {
            let v = OverlayLyricScrollView()
            addSubview(v)
            rowViews.append(v)
        }
        while rowViews.count > targets.count {
            rowViews.removeLast().removeFromSuperview()
        }
        for (i, target) in targets.enumerated() {
            let view = rowViews[i]
            if view.frame != target.frame { view.frame = target.frame }
            view.nowProvider = self.nowMs
            view.install(spec: target.spec, geometry: geometries[i], images: images[i], nowMs: nowMs)
        }
    }

    private func rowFrame(_ row: WrapLayoutMath.Row, index: Int, geo: Geometry,
                          alignment: WrapLayoutMath.RowAlignment, scale: CGFloat) -> CGRect {
        let trailing = row.indices.last.map { geo.trailingSpaceWidths[$0] } ?? 0
        let slack = max(0, geo.wrapWidth - (row.width - trailing))
        var indent: CGFloat
        switch alignment {
        case .leading: indent = 0
        case .trailing: indent = slack
        case .center: indent = slack / 2
        }
        // 从右往左的行镜像后,行尾空白在左端:行框整体左移它的宽,露出来的字跟从左往右时落在同一处。
        if geo.rightToLeft { indent -= trailing }
        // 行框落在整像素上,理由同 `OverlayLyricScrollView.pixelAligned`。
        indent = (indent * scale).rounded() / scale
        // 行框 = 这一行的长图(含四周描边预留)再宽 1pt:图层行判「装得下」用的是 `<=`,留 1pt
        // 余量免得浮点误差把它判成要滚。长图按 .leading 静置,多出来那 1pt 落在右边、是透明的。
        return CGRect(x: indent, y: CGFloat(index) * geo.pitch,
                      width: row.width + 2 * geo.inset + 1, height: geo.pitch + 2 * geo.inset)
    }

    /// 各折行的方向跟着整句(`rightToLeft` = `Geometry.rightToLeft`),量宽、镜像都跟 `itemWidths` 同一个方向。
    private func rowSpec(_ spec: WrappedKaraokeRows.Spec, row: WrapLayoutMath.Row, index: Int,
                         rightToLeft: Bool) -> OverlayScrollingLyricRow.Spec {
        let groups = spec.groups.map { all in row.indices.map { all[$0] } }
        let words = groups.map { $0.flatMap(\.words) } ?? row.indices.map { spec.words[$0] }
        return OverlayScrollingLyricRow.Spec(
            lineKey: "\(spec.lineKey)#\(index)",
            words: words,
            groups: groups,
            romaGap: spec.romaGap,
            readingPosition: spec.readingPosition,
            font: spec.font,
            romaFont: spec.romaFont,
            baseColor: spec.baseColor,
            fillColor: spec.fillColor,
            romaBaseColor: spec.romaBaseColor,
            romaFillColor: spec.romaFillColor,
            stroke: spec.stroke,
            alignment: .leading,
            paused: spec.paused,
            timingEpoch: spec.timingEpoch,
            rate: spec.rate,
            rainbow: spec.rainbow,
            rainbowPaused: spec.rainbowPaused,
            lineRightToLeft: rightToLeft)
    }
}

/// 交给出图队列的一句(几行的排版和规格)。里面的 NSFont / NSColor 是不可变对象,只读不写。
private struct RowRasterBatch: @unchecked Sendable {
    var items: [(OverlayRowGeometry, OverlayScrollingLyricRow.Spec)]
}

/// 出图队列画好的几行。
private struct RowRasterResult: @unchecked Sendable {
    var images: [OverlayRowImages]
}

/// 换行模式的出图缓存:按「出图相关的字段」认,键的判据见 `LyricLayerRowSpec.sameImageKey`。连同画它用的排版一起记,
/// 别的行只拿它的墨迹出框(`ink`):排版里的阅读路径按逐字时间戳算,同一句字下一次出现时时间戳可能不同,要现排。
/// 只留最近几行:一行三张长图,宽窗下一份就上 MB。
@MainActor
enum WrappedRowImageCache {
    private static var entries: [(spec: OverlayScrollingLyricRow.Spec, images: OverlayRowImages, geometry: OverlayRowGeometry)] = []
    private static let capacity = 6

    static func images(for spec: OverlayScrollingLyricRow.Spec, scale: CGFloat) -> OverlayRowImages? {
        entries.last { $0.geometry.scale == scale && sameImageKey($0.spec, spec) }?.images
    }

    static func ink(for spec: OverlayScrollingLyricRow.Spec, scale: CGFloat) -> LyricInkExtent.Overflow? {
        entries.last { $0.geometry.scale == scale && sameImageKey($0.spec, spec) }?.geometry.ink
    }

    static func store(_ images: OverlayRowImages, geometry: OverlayRowGeometry, for spec: OverlayScrollingLyricRow.Spec) {
        entries.removeAll { $0.geometry.scale == geometry.scale && sameImageKey($0.spec, spec) }
        entries.append((spec, images, geometry))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    static func sameImageKey(_ a: OverlayScrollingLyricRow.Spec, _ b: OverlayScrollingLyricRow.Spec) -> Bool {
        OverlayScrollingLyricRow.Spec.sameImageKey(a, b)
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "wrapped-rows")

    /// 调试深链开着时每排一句记一行:各行命没命中;没命中的跟缓存里字最像的那一条比,哪几项不同。
    static func logLookup(_ specs: [OverlayScrollingLyricRow.Spec], scale: CGFloat, fresh: Bool) {
        let parts = specs.map { spec -> String in
            let text = spec.words.map(\.text).joined()
            if images(for: spec, scale: scale) != nil { return "hit[\(text)]" }
            let near = entries.filter { $0.geometry.scale == scale }
                .max { overlap($0.spec, spec) < overlap($1.spec, spec) }
            guard let near else { return "miss[\(text)] empty" }
            let nearText = near.spec.words.map(\.text).joined()
            return "miss[\(text)] near[\(nearText)] diff=\(differences(near.spec, spec).joined(separator: ","))"
        }
        logger.notice("lookup fresh=\(fresh, privacy: .public) cached=\(entries.count, privacy: .public) \(parts.joined(separator: " | "), privacy: .public)")
    }

    private static func overlap(_ a: OverlayScrollingLyricRow.Spec, _ b: OverlayScrollingLyricRow.Spec) -> Int {
        Set(a.words.map(\.text)).intersection(b.words.map(\.text)).count
    }

    private static func differences(_ a: OverlayScrollingLyricRow.Spec, _ b: OverlayScrollingLyricRow.Spec) -> [String] {
        var out: [String] = []
        if a.lineKey != b.lineKey { out.append("lineKey(\(a.lineKey)|\(b.lineKey))") }
        if a.words.map(\.text) != b.words.map(\.text) { out.append("words") }
        if a.groups?.map(\.romanization) != b.groups?.map(\.romanization) || (a.groups == nil) != (b.groups == nil) { out.append("groups") }
        if a.romaGap != b.romaGap { out.append("romaGap") }
        if a.readingPosition != b.readingPosition { out.append("readingPosition") }
        if a.font != b.font { out.append("font(\(a.font.fontName) \(a.font.pointSize)|\(b.font.fontName) \(b.font.pointSize))") }
        if a.romaFont != b.romaFont { out.append("romaFont") }
        if a.baseColor != b.baseColor { out.append("baseColor(\(a.baseColor)|\(b.baseColor))") }
        if a.fillColor != b.fillColor { out.append("fillColor(\(a.fillColor)|\(b.fillColor))") }
        if a.romaBaseColor != b.romaBaseColor { out.append("romaBaseColor") }
        if a.romaFillColor != b.romaFillColor { out.append("romaFillColor") }
        if a.stroke != b.stroke { out.append("stroke") }
        if a.alignment != b.alignment { out.append("alignment") }
        if a.shadow != b.shadow { out.append("shadow") }
        if a.edgeFadeWidth != b.edgeFadeWidth { out.append("edgeFadeWidth") }
        if a.translation != b.translation { out.append("translation") }
        if a.rainbow != b.rainbow { out.append("rainbow") }
        if out.isEmpty, !sameImageKey(a, b) { out.append("other") }
        return out
    }
}

/// 行视图最新一批的世代号:主线程写,出图队列读。
private final class RowRasterGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func set(_ generation: Int) {
        lock.lock()
        value = generation
        lock.unlock()
    }

    func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == generation
    }
}

/// 出图任务对行视图的弱引用,只在主线程上解引用。
private final class WeakRowsView: @unchecked Sendable {
    weak var view: WrappedKaraokeRowsView?
    init(_ view: WrappedKaraokeRowsView) { self.view = view }
}
