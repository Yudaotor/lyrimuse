import AppKit
import CoreImage
import LyrimuseCore
import SwiftUI

// 悬浮歌词「长句处理 = 滚动」时带逐字填色的主行:整行画成长图交给 CALayer,滚动与逐字填色各是一条
// CAKeyframeAnimation,装好之后主线程不再参与(同菜单栏 `MenuBarScrollingLabel`)。
// 别改回 SwiftUI(`MarqueeText` + 30Hz `TimelineView` 整行重建):在悬浮窗的字号 / 行宽下那条会把
// 主线程打满、滚动一顿一顿。完整论证见 docs/features/04-desktop-overlay.md「长句处理」。
//
//     self.layer
//       └ clipLayer (masksToBounds,可视窗)                   上下比视图多出字形出框的那一截;装得下时左右多出出血
//           └ mirrorLayer                                  从右往左的行整体水平翻转,别的行恒等
//               └ contentLayer                             滚动 = 平移这一层
//                   ├ strokeLayer                           描边(已唱 / 未唱同色,不参与裁剪)
//                   ├ baseClipLayer (只露未唱区) └ baseTextLayer 基础色长图
//                   └ fillClipLayer (只露已唱区) └ fillTextLayer 强调色长图
//
// 开了彩虹(`Spec.rainbow`)时两个裁剪层里换成「蒙版宿主(mask = 那张长图)└ 横向平移的彩虹渐变」:渐变挂在宿主下面
// 平移,蒙版不跟着走,字不动、颜色流。
//
// 长图按字体的上下沿和量出来的字宽开,每一行再按实际墨迹补:上下画出的往上下加高(`OverlayRowGeometry.inkPadTop` /
// `inkPadBottom`),左右画出的加进出血(`bleed`);补出来的部分画进行间空白和视图两侧,不改行高、不挪字。
// 所以可视窗不能等于视图框,别把 `self.layer` 改回 masksToBounds,见 04 章决策 74、75。
//
// 已唱 / 未唱必须**互补裁剪**,别改成强调色那张叠在基础色上面:叠画时字形边缘的半透明像素会让
// 底下那张透出来,深底上镶一圈白边。
// 从右往左的行(`LyricTextDirection`):排版、填色、滚动都照从左往右算,长图里每个词、每段读音在自己的格子里
// 镜像着画,再由 mirrorLayer 把整行翻回来 —— 两次镜像抵消,字是正的,词序、填色、滚动方向一起变成从右往左。
// 尾部渐隐和对齐方式按视觉位置跟着镜像(见 `place`)。
// 描边必须跟换行模式(`OptionalTextStroke`)同一个算法、同一组参数(`LyricsTextStrokeMetrics`、同一档
// `OverlayTextStrokeWidth`):剪影高斯模糊 σ = 这一档的 points,再按 alphaRamp 拉成实心轮廓。别换成 AppKit 的 `.strokeWidth` ——
// 那是沿轮廓居中描的细线,粗细和形状都跟换行模式对不上。
@MainActor
struct OverlayScrollingLyricRow: NSViewRepresentable {
    /// 这一行的全部渲染输入,定义和「哪些字段换了要重画」的判据在 Core `LyricLayerRowSpec`。
    typealias Spec = LyricLayerRowSpec
    typealias TextShadow = LyricLayerRowSpec.TextShadow
    typealias PacedWindow = LyricLayerRowSpec.PacedWindow

    let spec: Spec
    /// 这一刻的播放位置(毫秒,含歌词时间轴偏移)。装动画时读一次,之后不按帧调。
    let nowMs: () -> Int
    /// 所在那一层此刻显示着没有。灵动岛的稳态 / 展开两份歌词行靠透明度轮流显示(`NotchCardLayerActive`),
    /// 窗口看不见时整卡也是 false;别的宿主恒为默认值 true。它是本视图的输入,翻回 true 时 SwiftUI 会
    /// 重新调 updateNSView,在那一层露面之前把这一句补画上。
    @Environment(\.notchCardLayerActive) private var layerActive
    /// 非 nil = 量尺寸时把文字实际占据的矩形(相对这一行的原点)写进去,给悬浮歌词的鼠标命中用(同 `WrappedKaraokeRows`)。
    var contentRectSink: WrapContentRectSink? = nil
    var sinkOwner: AnyHashable? = nil

    func makeNSView(context: Context) -> OverlayLyricScrollView { OverlayLyricScrollView() }

    /// 只为写命中矩形,尺寸照旧交给默认(返回 nil)。在这里写而不等 AppKit 那一趟 layout:悬浮窗读热区的
    /// GeometryReader 在这一行定尺寸之后才求值。
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OverlayLyricScrollView, context: Context) -> CGSize? {
        if let sink = contentRectSink, let width = WrapLayoutMath.usableWidth(proposal.width) {
            sink.rect = OverlayLyricScrollView.textRect(
                spec: spec, width: width, height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0)
            sink.owner = sinkOwner
        }
        return nil
    }

    func updateNSView(_ view: OverlayLyricScrollView, context: Context) {
        view.nowProvider = nowMs
        // 藏着的那一层不重画位图、不重装动画:换句时这两件事都等它显示出来再做。
        guard layerActive else { return }
        view.apply(spec: spec, nowMs: nowMs())
    }
}

/// 上面那套图层树的宿主。
@MainActor
final class OverlayLyricScrollView: NSView {
    private static let scrollKey = "lyrimuse.overlay-marquee"
    private static let fillKey = "lyrimuse.overlay-karaoke-fill"
    private static let basePositionKey = "lyrimuse.overlay-karaoke-base-pos"
    private static let baseBoundsKey = "lyrimuse.overlay-karaoke-base-bounds"
    /// 重装动画的漂移门(毫秒):动画在跑、且"动画此刻推到哪"与新时钟之差小于它时不打断。
    private static let resyncToleranceMs = 250

    private let clipLayer = CALayer()
    private let mirrorLayer = CALayer()
    private let contentLayer = CALayer()
    private let strokeLayer = CALayer()
    private let baseClipLayer = CALayer()
    private let baseTextLayer = CALayer()
    private let fillClipLayer = CALayer()
    private let fillTextLayer = CALayer()
    /// 彩虹:两张长图各当一个宿主的蒙版,宿主下面挂一条更宽的渐变横向循环平移(见文件头注)。
    private let baseRainbowHost = CALayer()
    private let fillRainbowHost = CALayer()
    private let baseRainbow = CAGradientLayer()
    private let fillRainbow = CAGradientLayer()
    private let rainbowDriver = RainbowGradientDriver()

    private var spec: OverlayScrollingLyricRow.Spec?
    /// 长图(= contentLayer)的点宽 / 点高。描边开着时四周各含一圈 `inset`。
    private var boxWidth: CGFloat = 0
    private var boxHeight: CGFloat = 0
    /// 长图为装下出框的字形在上 / 下多开的高度(`OverlayRowGeometry.inkPadTop` / `inkPadBottom`),已含在 `boxHeight` 里。
    private var inkPadTop: CGFloat = 0
    private var inkPadBottom: CGFloat = 0
    /// 长图位图的点宽 = `boxWidth` 向上对齐到整像素。放不放得下、滚多远照旧按 `boxWidth` 算;
    /// 位图和贴它的图层都用这个宽,像素数正好等于点宽 × 比例,贴图时不被拉伸重采样。
    private var imageWidth: CGFloat = 0
    /// 长图位图按哪个倍率画的,0 = 还没画过。
    private var imageScale: CGFloat = 0
    /// 长图四周的预留 = 描边预留(开着 = 这一档的 `OverlayTextStrokeWidth.inset`,同 `OptionalTextStroke` 的
    /// padding)+ 阴影出血 `bleed`。
    private var inset: CGFloat = 0
    /// 阴影出血:长图四周多留的这一圈只为了装下阴影,**不参与排版** —— 摆位时整张图往外挪
    /// 这么多,字落在跟没有阴影时同一个位置上(SwiftUI 的 `.shadow` 也不改变布局)。
    private var bleed: CGFloat = 0
    /// 放不下时的尾部渐隐:遮罩 = 左边整块不透明 + 右端一条渐隐带 + 一块盖住渐隐带的不透明「盖子」。
    /// 盖子透明 = 渐隐带生效;滚动一起步就把盖子淡入,等于收掉渐隐(同 `MarqueeText` 的规则)。
    private let fadeMask = CALayer()
    private let fadeSolid = CALayer()
    private let fadeRamp = CAGradientLayer()
    private let fadeCover = CALayer()
    private static let fadeCoverKey = "lyrimuse.overlay-marquee-fade"
    /// 逐词起止 x(长图坐标,已含 `inset`)。量宽和画字用的是同一份坐标,填色边界跟字形不会漂。
    /// 起点必须单独存:开了逐词罗马音时列宽可能比这一组的字宽,跨组时起点 ≠ 上一个词的末端。
    private var wordStartXs: [CGFloat] = []
    private var wordEndXs: [CGFloat] = []
    /// 罗马音那一行各段的落点(列起点 + 文本)。
    private var romaPlacements: [OverlayRowLayout.RomaPlacement] = []
    /// 填色路径用的逐词表。有词组时一律用词组摊平后的这一份,保证跟 `wordEndXs` 一一对应。
    private var flatWords: [SyncedLyricWord] = []
    private var mainHeight: CGFloat = 0
    private var romaHeight: CGFloat = 0
    /// 这一行按从右往左排(`OverlayRowGeometry.rightToLeft`)。
    private var rightToLeft = false
    /// `Spec.romaGap`,没有逐词读音时为 0。
    private var romaGap: CGFloat = 0
    private var readingPath: [MenuBarMarquee.KaraokeFillPoint] = []
    private var scrollPath: [MenuBarMarquee.KaraokeFillPoint] = []
    private var installedAtMs: Int?
    /// 装动画那一刻的墙钟。漂移门靠它外推"动画此刻推到哪" —— 别直接拿装动画时的歌词位置跟
    /// 新位置比,那个差会随时间自然拉开,每过一个容差就白重装一次。
    private var installedAtTime: CFTimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipLayer.masksToBounds = true
        for l in [clipLayer, mirrorLayer, contentLayer, strokeLayer, baseClipLayer, baseTextLayer, fillClipLayer, fillTextLayer] {
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
        }
        baseClipLayer.masksToBounds = true
        fillClipLayer.masksToBounds = true
        baseClipLayer.addSublayer(baseTextLayer)
        fillClipLayer.addSublayer(fillTextLayer)
        contentLayer.addSublayer(strokeLayer)
        contentLayer.addSublayer(baseClipLayer)
        contentLayer.addSublayer(fillClipLayer)
        mirrorLayer.actions = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull()]
        mirrorLayer.addSublayer(contentLayer)
        clipLayer.addSublayer(mirrorLayer)
        layer?.addSublayer(clipLayer)
        for l in [fadeMask, fadeSolid, fadeRamp, fadeCover] {
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
        }
        fadeSolid.backgroundColor = NSColor.black.cgColor
        fadeCover.backgroundColor = NSColor.black.cgColor
        fadeRamp.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        fadeRamp.startPoint = CGPoint(x: 0, y: 0.5)
        fadeRamp.endPoint = CGPoint(x: 1, y: 0.5)
        fadeMask.addSublayer(fadeSolid)
        fadeMask.addSublayer(fadeRamp)
        fadeMask.addSublayer(fadeCover)
        for (host, gradient) in [(baseRainbowHost, baseRainbow), (fillRainbowHost, fillRainbow)] {
            for l in [host, gradient] as [CALayer] {
                l.anchorPoint = .zero
                l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
            }
            host.addSublayer(gradient)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        guard spec != nil else { return }
        place(nowMs: layoutMs, reinstall: true)
    }

    /// 位图比例跟着**这个视图所在窗口**走,不猜屏(同菜单栏 `menuBarBitmapScale`)。SwiftUI 给这个视图做几何动画时
    /// 每帧都会回调这里(倍率没变也调),倍率跟长图画的时候一样就什么都不做(见 04 章决策 53)。
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let spec, bitmapScale != imageScale else { return }
        rebuildImages(spec: spec)
        place(nowMs: layoutMs, reinstall: true)
    }

    /// 读此刻播放位置的入口,由 `updateNSView` 每次带进来。
    var nowProvider: (() -> Int)?

    /// 排版 / 换屏时重装动画用哪一刻:装过就沿用已装动画外推的那一刻(不打断正在跑的动画),
    /// **没装过就问真时钟**。首次 `apply` 时视图宽度常常还是 0、`place` 直接返回、一条都没装上,
    /// 这时候拿 `predictedMs`(没装过恒为 0)去装,等于按整首歌第 0 毫秒装填色 —— 这一句要等上
    /// 几十秒才开始染色。宿主刷新频繁时下一次 `apply` 的漂移判断会把它纠回来,刷新少的宿主
    /// (歌词窗口迷你那层挡了 Equatable)就一直错下去。
    private var layoutMs: Int {
        if installedAtMs == nil, let nowProvider { return nowProvider() }
        return predictedMs
    }

    func apply(spec next: OverlayScrollingLyricRow.Spec, nowMs: Int) {
        let imagesChanged = spec.map { !OverlayScrollingLyricRow.Spec.sameImages($0, next) } ?? true
        let timingChanged = spec?.paused != next.paused || spec?.pacedWindow != next.pacedWindow
            || spec?.timingEpoch != next.timingEpoch || spec?.rate != next.rate || spec?.still != next.still
            || spec?.rainbowPaused != next.rainbowPaused || spec?.restsAtLineStart != next.restsAtLineStart
        // 居中偏移只改摆位、不算换图,同一句显示着时换了排法也要当场挪过去。
        let placementChanged = spec?.centerShift != next.centerShift || spec?.followAnchorX != next.followAnchorX
        spec = next
        if imagesChanged { rebuildImages(spec: next) }
        // 在跑时动画不在(首次装上 / 上一轮判成不用滚)要重装;停着时本来就不装动画,不算缺。
        // 配速行装得下(路径为空)本来就没有动画,也不算缺 —— 不然每次重估都白摆一遍。
        let nothingToAnimate = next.still || (next.pacedWindow != nil && installedAtMs != nil && scrollPath.isEmpty)
        let missing = !next.paused && !nothingToAnimate
            && contentLayer.animation(forKey: Self.scrollKey) == nil
            && fillClipLayer.animation(forKey: Self.fillKey) == nil
        guard imagesChanged || timingChanged || placementChanged || missing || drifted(nowMs: nowMs) else { return }
        place(nowMs: nowMs, reinstall: true)
    }

    private func drifted(nowMs: Int) -> Bool {
        guard installedAtMs != nil else { return true }
        return abs(nowMs - predictedMs) > Self.resyncToleranceMs
    }

    /// 规格里的速率,非正数(读数异常)按 1 算。
    private var effectiveRate: Double {
        guard let rate = spec?.rate, rate > 0 else { return 1 }
        return rate
    }

    /// 已装的那条动画此刻推到哪一毫秒:在跑时线性外推墙钟,停着时就是装的那一刻。
    private var predictedMs: Int {
        guard let installed = installedAtMs else { return 0 }
        if spec?.paused == true { return installed }
        return installed + Int((CACurrentMediaTime() - installedAtTime) * 1000 * effectiveRate)
    }

    // MARK: - 长图

    private var bitmapScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 2
    }

    /// 文字在一行里实际占据的矩形(左上原点),算式见 `LyricLayerRowSpec.textRect`,这里只接上量字宽。
    static func textRect(spec: OverlayScrollingLyricRow.Spec, width: CGFloat, height: CGFloat) -> CGRect {
        let rightToLeft = spec.rightToLeft
        return spec.textRect(width: width, height: height,
                             measureMain: { MenuBarMarqueeRenderer.width(of: $0, font: spec.font, translation: spec.translation,
                                                                         lineRightToLeft: rightToLeft) },
                             measureRoma: { MenuBarMarqueeRenderer.width(of: $0, font: spec.romaFont) })
    }

    /// 一行字本身的高度。必须跟 `OverlayPlayback.scrollTextHeight` 同一个式子,否则视图框和
    /// 位图对不上、字会被裁。
    private static func textHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 2
    }

    private func rebuildImages(spec: OverlayScrollingLyricRow.Spec) {
        let geometry = Self.geometry(spec: spec, scale: bitmapScale)
        adopt(geometry, images: OverlayRowRaster.render(geometry, spec: spec))
    }

    /// 按 `spec` 排好一行长图:四周预留、行高、逐词 / 逐组落点、长图总宽、阅读路径。量宽查
    /// `MenuBarMarqueeRenderer` 的缓存,只在主线程调;画图交给 `OverlayRowRaster`。
    /// 排完量一遍墨迹(`OverlayRowRaster.inkOverflow`):左右画出预留的,出血加宽同样多重排一次;上下画出的
    /// 加进 `inkPadTop` / `inkPadBottom`。见 04 章决策 75。`ink`:同一行字、同一套样式早先量过的墨迹(换行出图缓存记着),
    /// 给了就不再量。
    static func geometry(spec: OverlayScrollingLyricRow.Spec, scale: CGFloat,
                         ink knownInk: LyricInkExtent.Overflow? = nil) -> OverlayRowGeometry {
        let first = layout(spec: spec, scale: scale, extraBleed: 0)
        let ink = knownInk ?? OverlayRowRaster.inkOverflow(first, spec: spec)
        var g = ink.side > 0 ? layout(spec: spec, scale: scale, extraBleed: ink.side) : first
        g.ink = ink
        g.inkPadTop = ink.top
        g.inkPadBottom = ink.bottom
        g.boxHeight += ink.top + ink.bottom
        return g
    }

    /// `geometry` 的排版部分。`extraBleed`:为装下左右出框的字形加宽的出血,跟阴影出血一样不参与排版。
    private static func layout(spec: OverlayScrollingLyricRow.Spec, scale: CGFloat,
                               extraBleed: CGFloat) -> OverlayRowGeometry {
        let bleed = (spec.shadow.map { ceil($0.radius * 2 + abs($0.offsetY)) } ?? 0) + extraBleed
        let inset = (spec.stroke?.inset ?? 0) + bleed
        let mainHeight = textHeight(spec.font)
        let romaHeight = spec.groups == nil ? 0 : textHeight(spec.romaFont)
        let romaGap = spec.groups == nil ? 0 : spec.romaGap
        // 高和宽都对齐到整像素(见 `imageWidth`):位图像素数跟图层点尺寸 × 比例对不上时,Core Animation
        // 按 .resize 把整张图缩放一点点贴上去,每个字都被重采样,1x 屏上整行发糊。
        let blockHeight = OverlayRowLayout.blockHeight(
            main: mainHeight, roma: spec.groups == nil ? nil : romaHeight, romaGap: romaGap)
        // 逐词 / 逐组排版:每个词的起止 x、罗马音每段的落点、长图总宽。规则在 Core 的
        // `OverlayRowLayout`(selftest 钉着),这里只把字体测宽喂进去。
        let rightToLeft = spec.rightToLeft
        let r = OverlayRowLayout.layOut(
            words: spec.words, groups: spec.groups, inset: inset,
            strokeInset: spec.stroke?.inset ?? 0,
            measureMain: { MenuBarMarqueeRenderer.width(of: $0, font: spec.font, translation: spec.translation,
                                                        lineRightToLeft: rightToLeft) },
            measureRoma: { MenuBarMarqueeRenderer.width(of: $0, font: spec.romaFont) })
        // 阅读位置按"不含预留"的坐标算、再整体平移 inset:否则开头那一截填色边界会先在左侧预留里
        // 空走一段(followReadingPath 的首点 x 恒为 0)。
        // 配速行没有阅读位置:不填色,滚动在 `place` 里按显示窗口另算。
        let readingPath = spec.pacedWindow != nil ? [] : MenuBarMarquee.followReadingPath(
            words: r.flatWords, wordEndXs: r.fillEndXs.map { $0 - inset })
            .map { MenuBarMarquee.KaraokeFillPoint(ms: $0.ms, x: $0.x + inset) }
        return OverlayRowGeometry(
            scale: scale, bleed: bleed, inset: inset,
            mainHeight: mainHeight, romaHeight: romaHeight, romaGap: romaGap,
            boxWidth: r.boxWidth, boxHeight: alignedUp(blockHeight + 2 * inset, scale: scale),
            imageWidth: alignedUp(r.boxWidth, scale: scale),
            wordStartXs: r.wordStartXs, wordEndXs: r.wordEndXs, romaPlacements: r.romaPlacements,
            flatWords: r.flatWords, readingPath: readingPath,
            rightToLeft: rightToLeft)
    }

    /// 换上排好、画好的一行。不动动画,摆位交给 `place`。
    private func adopt(_ g: OverlayRowGeometry, images: OverlayRowImages) {
        imageScale = g.scale
        bleed = g.bleed
        inset = g.inset
        mainHeight = g.mainHeight
        romaHeight = g.romaHeight
        romaGap = g.romaGap
        boxWidth = g.boxWidth
        boxHeight = g.boxHeight
        inkPadTop = g.inkPadTop
        inkPadBottom = g.inkPadBottom
        imageWidth = g.imageWidth
        wordStartXs = g.wordStartXs
        wordEndXs = g.wordEndXs
        romaPlacements = g.romaPlacements
        flatWords = g.flatWords
        readingPath = g.readingPath
        rightToLeft = g.rightToLeft
        baseTextLayer.contents = images.base
        fillTextLayer.contents = images.fill
        strokeLayer.contents = images.stroke
        for l in [strokeLayer, baseTextLayer, fillTextLayer, baseRainbowHost, fillRainbowHost] {
            l.contentsScale = g.scale
            l.position = .zero
            l.bounds = CGRect(x: 0, y: 0, width: g.imageWidth, height: g.boxHeight)
        }
        mountRainbow(spec?.rainbow == true)
    }

    /// 彩虹开着:两张长图从裁剪层里摘下来、当宿主的蒙版;关着:挂回裁剪层。
    private func mountRainbow(_ on: Bool) {
        for (clip, text, host) in [(baseClipLayer, baseTextLayer, baseRainbowHost),
                                   (fillClipLayer, fillTextLayer, fillRainbowHost)] {
            if on {
                guard host.mask !== text else { continue }
                text.removeFromSuperlayer()
                host.mask = text
                clip.addSublayer(host)
            } else {
                guard text.superlayer !== clip else { continue }
                host.mask = nil
                host.removeFromSuperlayer()
                clip.addSublayer(text)
            }
        }
    }

    /// 换上在别处(后台)画好的一行,并按 `nowMs` 重新摆位、重装动画。`geometry` 和 `images` 必须是按 `next` 排、画的。
    func install(spec next: OverlayScrollingLyricRow.Spec, geometry: OverlayRowGeometry,
                 images: OverlayRowImages, nowMs: Int) {
        spec = next
        adopt(geometry, images: images)
        place(nowMs: nowMs, reinstall: true)
    }

    /// 装着的长图就是 `next` 要的那一份(时机可以不同)。
    func showsImages(of next: OverlayScrollingLyricRow.Spec) -> Bool {
        spec.map { OverlayScrollingLyricRow.Spec.sameImages($0, next) } ?? false
    }

    private static func alignedUp(_ v: CGFloat, scale: CGFloat) -> CGFloat {
        (v * scale - 0.001).rounded(.up) / scale
    }

    /// 落到整像素上。长图在半像素上静置时,Core Animation 会在相邻两列 / 两行像素之间插值,字发糊。
    private func pixelAligned(_ v: CGFloat) -> CGFloat {
        let scale = bitmapScale
        return (v * scale).rounded() / scale
    }

    // MARK: - 摆位与动画

    private func place(nowMs: Int, reinstall: Bool) {
        guard let spec else { return }
        let viewW = bounds.width
        guard viewW > 0, boxWidth > 0 else { return }
        // 排版宽度 = 长图宽减掉两侧阴影出血。放不放得下、滚多远、静置落点都按它算;长图整体再往左
        // 挪一个 `bleed`,字就落在跟没有阴影时同一个位置(见 `bleed` 注释)。没有阴影时两者相等。
        let layoutW = boxWidth - 2 * bleed
        if spec.still {
            scrollPath = []
        } else if let window = spec.pacedWindow {
            let chars = max(1, flatWords.reduce(0) { $0 + $1.text.count })
            scrollPath = MenuBarMarquee.pacedScrollPath(
                startMs: window.startMs, dwellMs: window.dwellMs, maxOffset: layoutW - viewW,
                averageCharWidth: (boxWidth - 2 * inset) / CGFloat(chars))
        } else {
            let reading = bleed == 0 ? readingPath
                : readingPath.map { MenuBarMarquee.KaraokeFillPoint(ms: $0.ms, x: $0.x - bleed) }
            scrollPath = MenuBarMarquee.followScrollPath(reading: reading,
                                                         windowWidth: viewW, textWidth: layoutW,
                                                         anchorFraction: spec.followAnchorX.map { $0 / viewW }
                                                             ?? MenuBarMarquee.followAnchorFraction)
        }
        installedAtMs = nowMs
        installedAtTime = CACurrentMediaTime()
        // 装不下才滚;装得下时按对齐方式静置。溢出时一律从左起滚:靠右摆等于一上来就把开头几个字
        // 挂到可视窗外面(同 `MarqueeText.restingAlignment`)。先对齐再减出血(出血本身在整像素上):
        // 出血随字形出框变宽时,字落的像素跟没加宽时一样。
        let restingX = pixelAligned(layoutW <= viewW ? restingOriginX(viewWidth: viewW, layoutWidth: layoutW) : 0) - bleed
        // 静置时(暂停 / 这一句唱完、等下一句)必须摆在**此刻该在的滚动位置**,不能摆回起点:
        // 唱完那一刻 `paused` 翻 true、动画被摘掉,摆回起点就是"滚到底又跳回开头"。
        // 过了路径末尾 `karaokeFillX` 取末值(= 最大偏移),正好停在句尾。
        let offset = MenuBarMarquee.karaokeFillX(atMs: nowMs, path: scrollPath)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 可视窗上下各多让出长图加高的那一截;装得下时左右再各让出一个出血(画出字宽的字形、阴影落在那里),
        // 滚动时左右照旧按视图宽裁。mirrorLayer 挪回来,里面的坐标仍跟视图一致。
        let sideRoom = layoutW <= viewW ? bleed : 0
        clipLayer.frame = CGRect(x: -sideRoom, y: -inkPadBottom, width: viewW + 2 * sideRoom,
                                 height: bounds.height + inkPadTop + inkPadBottom)
        mirrorLayer.position = CGPoint(x: sideRoom, y: inkPadBottom)
        mirrorLayer.bounds = CGRect(x: 0, y: 0, width: viewW, height: bounds.height)
        mirrorLayer.transform = rightToLeft
            ? CATransform3DConcat(CATransform3DMakeScale(-1, 1, 1), CATransform3DMakeTranslation(viewW, 0, 0))
            : CATransform3DIdentity
        contentLayer.bounds = CGRect(x: 0, y: 0, width: imageWidth, height: boxHeight)
        contentLayer.position = CGPoint(x: restingX - pixelAligned(offset), y: restingY)
        // 配速行、静止行整行都是"已唱"那张(fillColor),不走填色边界。
        applyFill(x: spec.pacedWindow != nil || spec.still
                  ? boxWidth : MenuBarMarquee.karaokeFillX(atMs: nowMs, path: readingPath))
        CATransaction.commit()
        for (layer, key) in [(contentLayer, Self.scrollKey), (fillClipLayer, Self.fillKey),
                             (baseClipLayer, Self.basePositionKey), (baseClipLayer, Self.baseBoundsKey),
                             (fadeCover, Self.fadeCoverKey)] {
            layer.removeAnimation(forKey: key)
        }
        let running = reinstall && !spec.paused && !spec.still
        let restsAtStart = spec.paused && spec.restsAtLineStart && !spec.still && offset > 0
        if restsAtStart { easeToLineStart(from: restingX - pixelAligned(offset), to: restingX) }
        applyEdgeFade(viewWidth: viewW, layoutWidth: layoutW, offset: restsAtStart ? 0 : offset, nowMs: nowMs, running: running)
        applyRainbowFlow(period: pixelAligned(RainbowLyrics.cycleWidth(textWidth: layoutW, viewWidth: viewW)),
                         flowing: !(spec.rainbowPaused ?? spec.paused) && !spec.still)
        guard running else { return }
        installFill(nowMs: nowMs)
        installScroll(nowMs: nowMs, restingX: restingX)
    }

    /// 暂停时停在滚到半截的这一句回到句首(`Spec.restsAtLineStart`):模型值放句首,一条延后 `pausedRestDelay` 起步的
    /// 缓动盖着,延后的那一段停在原处。挂在滚动那个键上,恢复播放重装时一起摘掉。
    private func easeToLineStart(from: CGFloat, to: CGFloat) {
        let y = restingY
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.position = CGPoint(x: to, y: y)
        CATransaction.commit()
        let ease = CABasicAnimation(keyPath: "position")
        ease.fromValue = CGPoint(x: from, y: y)
        ease.toValue = CGPoint(x: to, y: y)
        ease.beginTime = contentLayer.convertTime(CACurrentMediaTime(), from: nil) + MarqueeMath.pausedRestDelay
        ease.duration = MarqueeMath.pausedRestDuration
        ease.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ease.fillMode = .backwards
        contentLayer.add(ease, forKey: Self.scrollKey)
    }

    /// 长图在视图里垂直居中的落点,对齐到整像素。按不含出框加高的高度居中、再往下挪 `inkPadBottom`:
    /// 加高不挪字,字跟同一行没加高时落在同一处。
    private var restingY: CGFloat {
        pixelAligned((bounds.height - (boxHeight - inkPadTop - inkPadBottom)) / 2) - inkPadBottom
    }

    /// 从右往左的行在翻转过的坐标里摆,左右对调,落在用户选的那一侧;居中偏移(`Spec.centerShift`)按看到的方向给,
    /// 翻转过的坐标里取反。
    private func restingOriginX(viewWidth: CGFloat, layoutWidth: CGFloat) -> CGFloat {
        switch spec?.alignment ?? .center {
        case .leading: return rightToLeft ? viewWidth - layoutWidth : 0
        case .center:
            let shift = spec?.centerShift ?? 0
            return OverlayScrollingLyricRow.Spec.centeredOriginX(viewWidth: viewWidth, layoutWidth: layoutWidth,
                                                                 shift: rightToLeft ? -shift : shift)
        case .trailing: return rightToLeft ? 0 : viewWidth - layoutWidth
        }
    }

    /// 尾部渐隐(`Spec.edgeFadeWidth`)。判据同 `MarqueeMath.trailingFadeWidth`:配了宽度、放不下、
    /// 还停在起点才有;带宽封顶在可视窗的一半。在跑且此刻还在起点时,按滚动路径算出「第一次离开
    /// 起点」的那一刻,到点把盖子淡入(0.2s,同 `MarqueeText` 起步时渐隐带跟着平滑收掉)。
    private func applyEdgeFade(viewWidth: CGFloat, layoutWidth: CGFloat, offset: CGFloat,
                               nowMs: Int, running: Bool) {
        let configured = spec?.edgeFadeWidth ?? 0
        guard configured > 0, layoutWidth > viewWidth else {
            if clipLayer.mask != nil { clipLayer.mask = nil }
            return
        }
        let band = min(configured, viewWidth / 2)
        let h = clipLayer.bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = clipLayer.bounds
        // 渐隐带在行尾那一侧:从右往左的行在左端。
        fadeSolid.frame = CGRect(x: rightToLeft ? band : 0, y: 0, width: viewWidth - band, height: h)
        fadeRamp.frame = CGRect(x: rightToLeft ? 0 : viewWidth - band, y: 0, width: band, height: h)
        fadeRamp.startPoint = CGPoint(x: rightToLeft ? 1 : 0, y: 0.5)
        fadeRamp.endPoint = CGPoint(x: rightToLeft ? 0 : 1, y: 0.5)
        fadeCover.frame = fadeRamp.frame
        let atStart = offset <= 0.5
        fadeCover.opacity = atStart ? 0 : 1
        CATransaction.commit()
        if clipLayer.mask !== fadeMask { clipLayer.mask = fadeMask }
        // 路径点之间是线性插值:真正离开起点的是「第一个非零点」的前一个点(还在 0 的最后一刻)。
        guard running, atStart,
              let firstMoving = scrollPath.firstIndex(where: { $0.x > 0.5 }) else { return }
        let leave = scrollPath[max(0, firstMoving - 1)]
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = 0
        reveal.toValue = 1
        reveal.beginTime = fadeCover.convertTime(CACurrentMediaTime(), from: nil)
            + Double(max(0, leave.ms - nowMs)) / 1000 / effectiveRate // 歌词毫秒 → 墙钟秒,同滚动动画按速率换算
        reveal.duration = 0.2
        reveal.fillMode = .both
        reveal.isRemovedOnCompletion = false
        fadeCover.add(reveal, forKey: Self.fadeCoverKey)
    }

    /// 彩虹渐变:一圈 = `period`(`RainbowLyrics.cycleWidth`),渐变铺满长图再多一圈、从左往右流(`RainbowGradientDriver`)。
    /// 两层渐变同一条动画、同一个起点,已唱和未唱的颜色对得上。
    private func applyRainbowFlow(period: CGFloat, flowing: Bool) {
        let layers = [baseRainbow, fillRainbow]
        guard spec?.rainbow == true else {
            layers.forEach { $0.removeAnimation(forKey: RainbowGradientDriver.animationKey) }
            return
        }
        rainbowDriver.apply(to: layers, period: period, width: imageWidth, height: boxHeight, flowing: flowing)
    }

    /// 互补裁剪:已唱区 [0, x] 只显示强调色那张,未唱区 [x, 末端] 只显示基础色那张。
    /// 基础色那张的裁剪层要**同时**挪 position 和 bounds.origin —— 只挪 position 的话里面的
    /// 长图会跟着一起走,字就跑了。
    private func applyFill(x: CGFloat) {
        let clamped = min(max(0, x), boxWidth)
        fillClipLayer.position = .zero
        fillClipLayer.bounds = CGRect(x: 0, y: 0, width: clamped, height: boxHeight)
        baseClipLayer.position = CGPoint(x: clamped, y: 0)
        baseClipLayer.bounds = CGRect(x: clamped, y: 0,
                                      width: max(0, boxWidth - clamped), height: boxHeight)
    }

    private func installFill(nowMs: Int) {
        guard let frames = MenuBarMarquee.karaokeFillKeyframes(path: readingPath, nowMs: nowMs, rate: effectiveRate)
        else { return }
        let widths = frames.widths.map { min(max(0, $0), boxWidth) }
        let fill = CAKeyframeAnimation(keyPath: "bounds")
        fill.values = widths.map { CGRect(x: 0, y: 0, width: $0, height: boxHeight) }
        let basePos = CAKeyframeAnimation(keyPath: "position")
        basePos.values = widths.map { CGPoint(x: $0, y: 0) }
        let baseBounds = CAKeyframeAnimation(keyPath: "bounds")
        baseBounds.values = widths.map {
            CGRect(x: $0, y: 0, width: max(0, boxWidth - $0), height: boxHeight)
        }
        // 填色、滚动这几条动画都别设 preferredFrameRateRange:设了系统按上限跑满,不设它自己降得更低。见 04 章决策 68。
        for a in [fill, basePos, baseBounds] {
            a.keyTimes = frames.keyTimes.map(NSNumber.init(value:))
            a.duration = frames.duration
            a.calculationMode = .linear
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
        }
        fillClipLayer.add(fill, forKey: Self.fillKey)
        baseClipLayer.add(basePos, forKey: Self.basePositionKey)
        baseClipLayer.add(baseBounds, forKey: Self.baseBoundsKey)
    }

    /// 滚动。跟填色是同一条 reading 路径派生、同一个 nowMs,两者天然同步。
    private func installScroll(nowMs: Int, restingX: CGFloat) {
        guard !scrollPath.isEmpty,
              let frames = MenuBarMarquee.karaokeFillKeyframes(path: scrollPath, nowMs: nowMs, rate: effectiveRate)
        else { return }
        let y = restingY
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = frames.widths.map { CGPoint(x: restingX - $0, y: y) }
        move.keyTimes = frames.keyTimes.map(NSNumber.init(value:))
        move.duration = frames.duration
        move.calculationMode = .linear
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        contentLayer.add(move, forKey: Self.scrollKey)
    }
}

/// 一行长图的排版结果(`OverlayLyricScrollView.geometry` 在主线程算)。画图、摆位都按它,不各自再量。
struct OverlayRowGeometry {
    var scale: CGFloat
    var bleed: CGFloat
    var inset: CGFloat
    var mainHeight: CGFloat
    var romaHeight: CGFloat
    var romaGap: CGFloat
    var boxWidth: CGFloat
    var boxHeight: CGFloat
    var imageWidth: CGFloat
    var wordStartXs: [CGFloat]
    var wordEndXs: [CGFloat]
    var romaPlacements: [OverlayRowLayout.RomaPlacement]
    var flatWords: [SyncedLyricWord]
    var readingPath: [MenuBarMarquee.KaraokeFillPoint]
    /// 整行按从右往左排:每个词、每段读音镜像着画,视图再整行翻回来(见文件头注)。
    var rightToLeft = false
    /// 字形画出按字体上下沿开的框时,长图在上 / 下多开的高度(`OverlayRowRaster.inkOverflow`),已含在 `boxHeight` 里。
    /// 左右画出的不在这里,加进了 `bleed`。
    var inkPadTop: CGFloat = 0
    var inkPadBottom: CGFloat = 0
    /// 排版时量到的墨迹出框(上面三项由它来),只跟字、字体、描边和排版有关,跟逐字时间戳无关。
    var ink: LyricInkExtent.Overflow = .none
}

/// 一行的三张长图。
struct OverlayRowImages {
    var base: CGImage?
    var fill: CGImage?
    var stroke: CGImage?
}

/// 把排好的一行画成基础色、强调色、描边三张长图。只读 `geometry` 和 `spec`,不碰任何视图状态,哪个线程都能调
/// (悬浮歌词换句时在后台画,见 `WrappedKaraokeRowsView`)。
enum OverlayRowRaster {
    /// 位图一律按 sRGB 画、按 sRGB 标记 —— 跟 SwiftUI 那条路同一套色彩管理,两种模式同一个
    /// 颜色值在屏幕上才是同一个颜色(用 DeviceRGB 的话宽色域屏上会偏色)。
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// 描边模糊用的 CoreImage 上下文。头一次建要问 GPU 设备,可能等好几秒:开着描边时由 `prewarmStrokeContext()` 先在后台建好,
    /// 别让第一句带描边的歌词(换行模式第一次出现、单行模式换句都在主线程上画)去建它。见 04 章决策 112。
    static let ciContext = CIContext(options: [.cacheIntermediates: false])
    private static let prewarmQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.stroke-context", qos: .utility)

    /// 开着描边时调(启动时、打开描边时)。上下文只建一次,建好之后再调什么都不做。
    static func prewarmStrokeContext() {
        prewarmQueue.async { _ = ciContext }
    }

    static func render(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec) -> OverlayRowImages {
        OverlayRowImages(
            base: drawText(g, spec: spec, main: spec.baseColor, roma: spec.romaBaseColor),
            fill: drawText(g, spec: spec, main: spec.fillColor, roma: spec.romaFillColor),
            stroke: spec.stroke.flatMap { drawStroke(g, spec: spec, stroke: $0) })
    }

    /// 一张空白长图的绘制上下文(sRGB、预乘 alpha、已按 scale 缩放到点坐标)。
    private static func makeContext(_ g: OverlayRowGeometry) -> CGContext? {
        let pxW = Int((g.imageWidth * g.scale).rounded(.up))
        let pxH = Int((g.boxHeight * g.scale).rounded(.up))
        guard pxW > 0, pxH > 0,
              let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                                  bytesPerRow: pxW * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: g.scale, y: g.scale)
        return ctx
    }

    /// 整行字(不含描边)。
    /// `withShadow`:两张字图带上 `spec.shadow`;描边的剪影不带(否则阴影也会被阈值成描边)。
    private static func drawText(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec,
                                 main: NSColor, roma: NSColor, withShadow: Bool = true) -> CGImage? {
        guard let ctx = makeContext(g) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        // 整块往里让出一圈 inset,底下再垫出框加高的那一截。
        let (mainY, romaY) = origins(g, spec: spec, base: g.inset + g.inkPadBottom)
        var mainAttrs: [NSAttributedString.Key: Any] = [.font: spec.font, .foregroundColor: main]
        var romaAttrs: [NSAttributedString.Key: Any] = [.font: spec.romaFont, .foregroundColor: roma]
        if withShadow, let s = spec.shadow {
            // 位图坐标 y 向上,SwiftUI 的 offsetY 正值是往下,这里取反。阴影按每一笔的 alpha 投 ——
            // 跟 SwiftUI 那边 `.compositingGroup().shadow` 一样,半透明的未唱字投出来的阴影也跟着淡。
            let shadow = NSShadow()
            shadow.shadowColor = s.color
            shadow.shadowBlurRadius = s.radius
            shadow.shadowOffset = NSSize(width: 0, height: -s.offsetY)
            mainAttrs[.shadow] = shadow
            romaAttrs[.shadow] = shadow
        }
        drawWords(g, spec: spec, mainAttrs: mainAttrs, romaAttrs: romaAttrs, mainY: mainY, romaY: romaY, in: ctx)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 主行、读音各自的绘制原点 y(flipped: false,原点在左下、y 向上;`base` 是这一块的底边)。读音在主行上方还是下方
    /// 按 `spec.readingPosition`(同 SwiftUI 那边 VStack 的顺序),中间隔 `romaGap`,块高两档一样;各自在自己那一格里底部留 1pt。
    /// 出图和量墨迹都按它算。
    static func origins(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec,
                        base: CGFloat) -> (main: CGFloat, roma: CGFloat) {
        let block = g.mainHeight + g.romaGap + g.romaHeight
        let top = spec.readingPosition.offsets(mainHeight: g.mainHeight, readingHeight: g.romaHeight, gap: g.romaGap)
        return (base + block - top.main - g.mainHeight + 1, base + block - top.reading - g.romaHeight + 1)
    }

    /// 逐词画主行、逐段画读音。出图(`drawText`)和量墨迹(`inkOverflow`)共用,两边画法必须一致。
    private static func drawWords(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec,
                                  mainAttrs: [NSAttributedString.Key: Any], romaAttrs: [NSAttributedString.Key: Any],
                                  mainY: CGFloat, romaY: CGFloat, in ctx: CGContext) {
        // 排字语言逐词判、混了两种方向的词定段落方向,跟上面量宽度同一口径(`MenuBarMarqueeRenderer.wordAttributes`)。
        for (i, w) in g.flatWords.enumerated() where i < g.wordStartXs.count {
            let attrs = MenuBarMarqueeRenderer.wordAttributes(mainAttrs, for: w.text, translation: spec.translation,
                                                              lineRightToLeft: g.rightToLeft)
            draw(w.text, at: NSPoint(x: g.wordStartXs[i], y: mainY), attrs: attrs, in: ctx, mirrored: g.rightToLeft)
        }
        for r in g.romaPlacements {
            draw(r.text, at: NSPoint(x: r.x, y: romaY), attrs: romaAttrs, in: ctx, mirrored: g.rightToLeft)
        }
    }

    /// 字形画出长图预留多少:按 `drawText` 的画法在四周各多留一个字号的只有透明度的位图里画一遍,扫出墨迹的
    /// 上下左右边界,换算成要补的点数(`LyricInkExtent.overflow`)。每一行都量:出不出框跟用户选的字体有关
    /// (冬青黑体的拉丁字母下伸、Georgia 的越南文声调),按文字判断不了。别改成拿 CoreText 的字形边界估:天城文、
    /// 藏文这类回退字体在 `NSString.draw` 里的基线跟 CTLine 算的对不上。`g` 是还没补的排版。
    static func inkOverflow(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec) -> LyricInkExtent.Overflow {
        let margin = ceil(max(spec.font.pointSize, spec.romaFont.pointSize))
        let pxW = Int(((g.imageWidth + 2 * margin) * g.scale).rounded(.up))
        let pxH = Int(((g.boxHeight + 2 * margin) * g.scale).rounded(.up))
        guard !g.flatWords.isEmpty, pxW > 0, pxH > 0,
              let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = ctx.data
        else { return .none }
        ctx.scaleBy(x: g.scale, y: g.scale)
        ctx.translateBy(x: margin, y: margin)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let (mainY, romaY) = origins(g, spec: spec, base: g.inset)
        drawWords(g, spec: spec,
                  mainAttrs: [.font: spec.font, .foregroundColor: NSColor.black],
                  romaAttrs: [.font: spec.romaFont, .foregroundColor: NSColor.black],
                  mainY: mainY, romaY: romaY, in: ctx)
        NSGraphicsContext.restoreGraphicsState()
        // 内存里第 0 行是位图最上面一行。透明度过 48/255 才算墨迹:更淡的抗锯齿毛边裁掉了也看不出来,
        // 算进去的话大半行都要为一个像素的毛边改排版。
        let px = data.bindMemory(to: UInt8.self, capacity: pxW * pxH)
        var top = pxH, bottom = -1, left = pxW, right = -1
        for row in 0..<pxH {
            let start = row * pxW
            var first = -1, last = -1
            for col in 0..<pxW where px[start + col] > 48 {
                if first < 0 { first = col }
                last = col
            }
            guard first >= 0 else { continue }
            top = min(top, row)
            bottom = row
            left = min(left, first)
            right = max(right, last)
        }
        guard bottom >= 0 else { return .none }
        return LyricInkExtent.overflow(
            inkLeft: CGFloat(left) / g.scale - margin, inkRight: CGFloat(right + 1) / g.scale - margin,
            inkBottom: CGFloat(pxH - 1 - bottom) / g.scale - margin, inkTop: CGFloat(pxH - top) / g.scale - margin,
            boxWidth: g.boxWidth, boxHeight: g.boxHeight, inset: g.inset, scale: g.scale)
    }

    /// 画一段字。`mirrored`:在字本身(不含尾空格)占的那一格里水平镜像着画(从右往左的行,见文件头注),
    /// 尾空格留在格子右边,整行翻回来后落在字的左边、也就是读的方向上字的后面。
    private static func draw(_ text: String, at point: NSPoint,
                             attrs: [NSAttributedString.Key: Any], in ctx: CGContext, mirrored: Bool) {
        guard mirrored else {
            (text as NSString).draw(at: point, withAttributes: attrs)
            return
        }
        let width = (LyricTextDirection.trimmingTrailingWhitespace(text) as NSString).size(withAttributes: attrs).width
        ctx.saveGState()
        ctx.translateBy(x: point.x + width, y: 0)
        ctx.scaleBy(x: -1, y: 1)
        (text as NSString).draw(at: NSPoint(x: 0, y: point.y), withAttributes: attrs)
        ctx.restoreGState()
    }

    /// 描边:剪影高斯模糊 σ = 这一档的 points,透明度按 `LyricsTextStrokeMetrics.alphaRamp` 拉成实心轮廓、
    /// 再乘描边色 —— 跟 `OptionalTextStroke`(Canvas `.colorMatrix` + `.blur(radius:)`)同一个算法、
    /// 同一组参数。模糊结果裁回长图范围,对应那边 Canvas 裁在"内容 + inset"之内。
    private static func drawStroke(_ g: OverlayRowGeometry, spec: OverlayScrollingLyricRow.Spec,
                                   stroke: LyricLayerStroke) -> CGImage? {
        let scale = g.scale
        let width = stroke.width.points
        guard let silhouette = drawText(g, spec: spec, main: .black, roma: .black, withShadow: false),
              let rgb = stroke.color.usingColorSpace(.sRGB) else { return nil }
        let source = CIImage(cgImage: silhouette)
        // 拉伸在 CoreImage 的浮点中间结果上做:外沿那段透明度只有百分之几,先落成 8 位就只剩几级。
        let ramp = LyricsTextStrokeMetrics.alphaRamp(width: width, scale: scale)
        let k = CGFloat(1 / (ramp.hi - ramp.lo))
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        let mask = source.clampedToExtent()
            .applyingGaussianBlur(sigma: width * scale)
            .cropped(to: source.extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": zero, "inputGVector": zero, "inputBVector": zero,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: -CGFloat(ramp.lo) * k),
            ])
            .applyingFilter("CIColorClamp")
        guard let soft = ciContext.createCGImage(mask, from: source.extent, format: .RGBA8,
                                                 colorSpace: colorSpace),
              let ctx = CGContext(data: nil, width: soft.width, height: soft.height, bitsPerComponent: 8,
                                  bytesPerRow: soft.width * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data
        else { return nil }
        ctx.draw(soft, in: CGRect(x: 0, y: 0, width: soft.width, height: soft.height))
        // 预乘 alpha:每个分量 = 描边色(已预乘)× mask。
        let alpha = rgb.alphaComponent
        let fill = [rgb.redComponent * alpha, rgb.greenComponent * alpha, rgb.blueComponent * alpha, alpha]
            .map { Float(min(max($0, 0), 1)) }
        let count = soft.width * soft.height * 4
        let px = data.bindMemory(to: UInt8.self, capacity: count)
        for i in stride(from: 0, to: count, by: 4) {
            let m = Float(px[i + 3])
            for c in 0..<4 { px[i + c] = UInt8((fill[c] * m).rounded()) }
        }
        return ctx.makeImage()
    }
}
