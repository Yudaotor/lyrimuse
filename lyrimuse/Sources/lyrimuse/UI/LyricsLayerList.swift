import AppKit
import Combine
import LyrimuseCore
import OSLog
import QuartzCore
import SwiftUI

/// 歌词窗口的歌词列表,图层版:每一行是图层树,逐字填色、上浮、长音强调、换句错开、景深过渡都是装给 Core Animation 的动画,
/// 由渲染服务逐帧插值,主线程只在换句、换状态那一刻装一次。滚动容器是 AppKit `NSScrollView`(原生滚轮手感;进程里没有
/// 活着的 SwiftUI `ScrollView`,也就没有每帧两次渲染那回事,见 07 章决策 99)。做法、实测与排除过的方向见 07 章决策 111。
struct LyricsLayerList: NSViewRepresentable {
    struct Spec: Equatable {
        var lines: [LyricsWindowLine]
        /// 间奏「•••」,键是 `LyricsGapMarker.index`(-1 = 前奏)。
        var gapMarkers: [Int: LyricsGapMarker]
        /// 末尾「创作者：…」的名单;迷你「多行」不显示。
        var songwriters: [String]
        /// 末尾的署名(要署名的歌词才有),每段各占一行,有链接的能点;迷你「多行」也显示。
        var credit: LyricsCredit? = nil
        var style: LyricsLayerRowStyle
        /// 行与行之间的距离。只改它不重建,`apply` 当场重排(`LyricsListRelayout`)。
        var lineSpacing: CGFloat
        /// 行间距比默认多出的字号倍数,换句错开按它修正行高(`LyricsLineStagger.delayMs`)。
        var extraLineSpacingEm: CGFloat = 0
        /// 「景深」三根滑杆(完整尺寸、网页歌词);只改各行透明度和模糊,不重建。
        var depth: LyricsWindowDepth.Tuning = .standard
        /// 右边的滚动指示条;迷你「多行」不画。
        var showsScrollIndicator: Bool
        /// 指示条下端离列表底边多远。右下那排按钮放大(「控件大小」)后会伸到指示条底下,由外面按那排的上沿算。
        var indicatorBottomInset: CGFloat = 40
        /// 指示条中心离列表右缘多远,由外面按整窗宽算(`LyricsWindowScrollIndicator.rightInset`)。
        var indicatorRightInset: CGFloat = 59
        /// 歌词这一列离列表左右边的距离(同 SwiftUI 版 VStack 的 leading / trailing padding)。
        var leading: CGFloat
        var trailing: CGFloat
        var onArtwork: Bool
        /// 拖窗口边角期间关掉各行模糊(07 章决策 71)。
        var suspendsBlur: Bool
        var currentLineIndex: Int?
        var scrollLineIndex: Int?
        var overlapping: Set<Int>
        var currentGapIndex: Int?
        var fillSettled: Bool
        var isPlaying: Bool
        var surfaceVisible: Bool
        /// 时间基准的指纹(锚点、暂停位置、歌词偏移,`LyricsTimingEpoch`):一变就按新基准重装填色动画。
        var timingEpoch: Int
        var rate: Double

        var previewFocus: Int? {
            NotchExpandedMetrics.lyricListFocus(current: currentLineIndex, scroll: scrollLineIndex, gap: currentGapIndex)
        }

        /// `LyricsListRelayout` 判要不要重排时看的那几样。
        var relayoutInputs: LyricsListRelayout.Inputs {
            .init(scrollLineIndex: scrollLineIndex, currentGapIndex: currentGapIndex, lineSpacing: lineSpacing)
        }
    }

    let spec: Spec
    /// 歌词窗口的「闲置隐藏」:指示条跟着按钮组一起淡入淡出(07 章决策 129)。引用类型,不进 `Spec`。
    var chromeFade: LyricsWindowChromeFade?
    /// 此刻的播放位置(歌词时间轴毫秒,含歌词偏移)。装动画、对表时各读一次。
    let nowMs: () -> Int
    let onTapLine: (Int) -> Void
    /// 此刻点一句跳不跳得动(`PlaybackCoordinator.acceptsSeek`)。读屏来问某一行能不能按时才算。
    var canTapLines: () -> Bool = { false }
    /// 自己不接鼠标:不认悬停、点按和滚轮,鼠标事件落到底下的视图。灵动岛的多行歌词这样用:那一层里有 SwiftUI 交互视图,
    /// AppKit 视图本来就收不到鼠标,悬停和点按由宿主接住,再经 `handle` 问是哪一行、点亮哪一行;滚轮归它的触控板手势。
    var interactive = true
    /// 列表上下留白的下限(留白本身按视口比例算,见 `LyricsLayerListView.relayout`)。88 是给歌词窗口这种大视口的;
    /// 视口只有一百来 pt 的(灵动岛)传 0,不然还没有当前句时第一句落在视口下沿。
    var minimumEdgePadding: CGFloat = 88
    /// 当前句滚到视口的哪个比例、上下边渐隐多宽。默认是歌词窗口那套;视口只有几行高的(灵动岛)另给。
    var placement: LyricsLayerListPlacement = .window
    /// 底下这么高一条让给宿主盖别的东西(灵动岛的瞬态横幅):碰到它的字整行淡掉、点不到,别的行一点不动。0 = 不让。
    var bottomCover: CGFloat = 0
    /// 宿主自己接鼠标时拿它找到列表视图(`interactive` 那条)。
    var handle: LyricsLayerListHandle? = nil

    func makeNSView(context: Context) -> LyricsLayerListView { LyricsLayerListView() }

    func updateNSView(_ view: LyricsLayerListView, context: Context) {
        view.nowProvider = nowMs
        view.onTapLine = onTapLine
        view.canTapLines = canTapLines
        view.interactive = interactive
        handle?.view = view
        view.minimumEdgePadding = minimumEdgePadding
        view.placement = placement
        view.bottomCover = bottomCover
        view.bindChromeFade(chromeFade)
        view.apply(spec)
    }
}

/// 图层列表的版式:当前句锚在视口哪个比例处,上下边渐隐的范围,开场时第一句锚在哪,间奏「•••」那一排多高。
struct LyricsLayerListPlacement: Equatable {
    /// 当前行滚到视口从上往下这个比例处(行内同一比例的点对过去)。
    var activeAnchor: CGFloat
    /// 上下边渐隐(视口高度的比例):顶边 `topClear` 之上全透明、到 `topOpaque` 全显;底边 `bottomOpaque` 起变淡、
    /// `bottomClear` 之下全透明。
    var topClear: CGFloat
    var topOpaque: CGFloat
    var bottomOpaque: CGFloat
    var bottomClear: CGFloat
    /// 开场(还没有当前行、有前奏点)第一句滚到视口的这个比例处。
    var introAnchor: CGFloat = 0.52
    /// 没有前奏点的歌开场时也把第一句滚到 `introAnchor`;关着时不滚,停在原来的滚动位置。
    var anchorsIntroWithoutMarker = false
    /// 间奏「•••」那一排占的高度(点在里面竖直居中);nil = 半个字号。
    var gapRowHeight: CGFloat? = nil
    /// 视口只有几行高、有句子折行时,上下边露不全的那一行字整行淡掉(`NotchExpandedMetrics.lyricListFade`),不露半截字。
    var hidesCutLines = false

    /// 间奏「•••」那一排此刻占多高。
    func gapHeight(fontSize: CGFloat) -> CGFloat { gapRowHeight ?? fontSize * 0.5 }

    /// 歌词窗口:锚 37%(同 SwiftUI 版 `activeLineAnchor`,07 章决策 87);顶部一直全透明到胶囊下沿之后才显现、
    /// 底边被窗口直切处淡掉(同 SwiftUI 版那条 mask)。
    static let window = LyricsLayerListPlacement(activeAnchor: 0.37, topClear: 0.075, topOpaque: 0.2,
                                                 bottomOpaque: 0.9, bottomClear: 1)
}

@MainActor
final class LyricsLayerListView: NSView {
    var nowProvider: (() -> Int)?
    var onTapLine: ((Int) -> Void)?
    /// 见 `LyricsLayerList.canTapLines`。
    var canTapLines: () -> Bool = { false }
    /// 不挂窗口、交给离屏渲染画(网页歌词的副屏,19 章);传给间奏点,让它们没有窗口也装动画。
    var rendersDetached = false
    /// 见 `LyricsLayerList.minimumEdgePadding`。
    var minimumEdgePadding: CGFloat = 88
    /// 见 `LyricsLayerList.placement`。改了锚位要重新滚一次,改了渐隐要重设 mask。
    var placement: LyricsLayerListPlacement = .window {
        didSet {
            guard placement != oldValue else { return }
            applyFadeLocations()
            if let spec { relayout(spec, transition: .none) }
        }
    }
    /// 见 `LyricsLayerList.bottomCover`。只重定渐隐,不重排、不滚。
    var bottomCover: CGFloat = 0 {
        didSet {
            guard bottomCover != oldValue, let rowSpec else { return }
            fitFadeToLines(rowSpec, viewport: scrollView.contentView.bounds.height, animated: rowSpec.surfaceVisible,
                           duration: Self.coverFadeDuration)
        }
    }
    /// 跟横幅自己淡入淡出的时长一样(`NotchTransientFade.duration`)。
    private static let coverFadeDuration = NotchTransientFade.duration
    /// 见 `LyricsLayerList.interactive`。关着时 `hitTest` 返回 nil、不挂跟踪区。
    var interactive = true {
        didSet {
            guard interactive != oldValue else { return }
            if !interactive { setHovered(nil) }
            updateTrackingAreas()
        }
    }

    private let clip = FlippedView()
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private let rowsLayer = CALayer()
    private let fadeMask = CAGradientLayer()
    private let track = CALayer()
    private let thumb = CALayer()

    private var spec: LyricsLayerList.Spec?
    /// 下标同 `spec.lines`。长内容只建视口附近的(`rowWindow`),没建的是 nil;高度每一行都量好了。
    private var rows: [LyricsLayerRow?] = []
    private var rowHeights: [CGFloat] = []
    /// 灵动岛上下文行的紧凑排版。rowY / rowHeights 仍是点按、裁切和读屏使用的实际行框。
    private var rowLayouts: [(full: LyricsLayerRowPlan.Layout, compact: LyricsLayerRowPlan.Layout)] = []
    private var layerY: [CGFloat] = []
    /// 每一行里各行字的上下沿(行坐标,`LyricsLayerRowPlan.textLines`)。
    private var rowTextLines: [[ClosedRange<CGFloat>]] = []
    private var rowWindow = LyricsLayerRowWindow(rows: 0)
    /// 建成眼下这张表用的输入,滚到哪、换到哪一句时照着它补建别的行。跟 `builtKey` 分开:外观变了、新的一张还在画时
    /// `builtKey` 已经清掉,旧的这张照样能滚。
    private var rowSource: (key: BuildKey, ink: LyricsLayerRowInk)?
    /// 最后一次套到眼下这张表上的状态。换了歌、新的一张还在后台时 `spec` 的行号对不上旧表,滚动补建只能照这一份。
    private var rowSpec: LyricsLayerList.Spec?
    /// 换句、跳转的位移动画走完之前不按滚动位置拆行:从旧位置走过来的那几行还看得见。
    private var holdsRowsUntil: CFTimeInterval = 0
    /// 歌词后面的行:创作者、署名,各自可有可无。`url` 不为空的能点。
    private var footers: [(row: LyricsLayerRow, url: URL?)] = []
    /// 每一行(下标同 `spec.lines`)、末尾那几行此刻的 y(文档坐标)。
    private var rowY: [CGFloat] = []
    private var footerY: [CGFloat] = []
    private var gapView: (index: Int, view: GapDotsNSView)?
    private var gapY: CGFloat = 0
    private var contentHeight: CGFloat = 0
    /// 上一次排版用的输入:内容、宽度、字号这些一变就整张重建。
    private var builtKey: BuildKey?
    private(set) var hoveredLine: Int?
    private var pressedLine: Int?
    private var pressedFooter: Int?
    private var showsLinkCursor = false
    private var pressPoint: NSPoint = .zero
    /// 当前行(们)装动画那一刻的(歌词位置, 媒体时间),对表用:动画此刻推到哪 vs 播放时钟。
    private var installed: (lines: Set<Int>, atMs: Int, media: CFTimeInterval, epoch: Int, rate: Double)?
    /// 上一笔换句落定时的滚动量,判用户有没有自己滚开(同 07 章决策 109)。
    private var landedScroll: CGFloat?
    /// 景深此刻的目标,换了才装过渡。
    private var depthTargets: [Int: (opacity: Float, blur: CGFloat, scale: CGFloat, hovered: Bool)] = [:]
    private var footerDepth: (opacity: Float, blur: CGFloat)?
    private var pendingRepositionWhileHidden = false
    /// 此刻按时间轴走的行,和其余各行上一次定格成的样子(只重套变了的行)。
    private var activeRows = Set<Int>()
    private var restLedger = LyricsLayerRestLedger()
    /// 定格重套了几行:最近一次 `updateKaraoke` 那一笔、累计(`debug/state` 的 `lyricsLayerLists`)。
    private(set) var lastRestRepaints = 0
    private(set) var totalRestRepaints = 0
    /// 滚动后重判悬停的次数、其中问了 WindowServer 的次数(`debug/state` 的 `lyricsLayerLists`)。
    private(set) var hoverRechecks = 0
    private(set) var hoverWindowQueries = 0
    var rowCount: Int { rows.count }
    /// 此刻建着图层的行数(`debug/state` 的 `lyricsLayerLists`)。
    var builtRowCount: Int { rowWindow.built.count }
    /// 上一次排版时那一排「•••」是哪一段间奏:同一段才跟着别的行一起挪,新出现的只淡入。
    private var laidOutGap: Int?
    private var lastRebuild: CFTimeInterval = 0
    /// 正在后台排版画字的那一张:它的输入和作废标记。新的一张一开画,旧的就作废,画完也不装。
    private var building: (key: BuildKey, ticket: BuildTicket)?
    /// 各行是不是按眼下这份歌词建的(歌词换了、新的一张还在后台画时为假):为假时不动各行、不认悬停和点按。
    private var rowsCurrent = false
    /// 字形剪影,跟着这张表走。每次建表一代,装好之后只留这一代用到的:前几首歌、拖窗口时中间那几档字号画的都不留。
    private let silhouettes = GenerationCache<LyricsLayerListText.SilhouetteKey, CGImage?>()
    private var deferredApply: DispatchWorkItem?
    /// 换句位移动画的键序号:几笔叠着走,每一笔一个键,不互相顶掉。
    private var shiftSerial = 0
    private var trackingArea: NSTrackingArea?
    private weak var boundChromeFade: LyricsWindowChromeFade?
    private var chromeFadeObserver: AnyCancellable?

    private struct BuildKey: Equatable, @unchecked Sendable {
        var lines: [LyricsWindowLine]
        var songwriters: [String]
        var credit: LyricsCredit?
        /// 末尾那行的「创作者：」和分隔号按建表时的界面语言画进位图:切语言要重建。
        var language: String
        var style: LyricsLayerRowStyle
        var columnWidth: CGFloat
    }

    /// 动画的帧率:按所在屏幕支持的最高刷新率跑满(渲染服务对长时程慢动画会自己降档,别靠默认值),下限钉 60。
    /// 每次建动画时现取,窗口换到别的屏之后新起的动画跟着换(07 章决策 170)。
    private var frameRange: CAFrameRateRange {
        let top = Float(FrameCadence.animationCeiling(displayMaximum: window?.screen?.maximumFramesPerSecond ?? 0))
        return CAFrameRateRange(minimum: Float(FrameCadence.animationFloor), maximum: top, preferred: top)
    }
    /// 重装填色动画的漂移门:动画此刻推到的位置跟播放时钟差过它才重装(同悬浮歌词 `resyncToleranceMs`)。
    private static let resyncToleranceMs = 250
    private static let staggerKey = "lyrimuse.layer-list.shift"
    private static let fadeKey = "lyrimuse.layer-list.edge-fade"
    /// 整张重建一次各花了多久(debug 级,`log stream --level debug` 才看得到)。
    private static let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lyrics-layer-list")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clip.wantsLayer = true
        clip.autoresizingMask = [.width, .height]
        addSubview(clip)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.autoresizingMask = [.width, .height]
        scrollView.wantsLayer = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        document.wantsLayer = true
        document.layerUsesCoreImageFilters = true
        scrollView.documentView = document
        clip.addSubview(scrollView)
        rowsLayer.anchorPoint = .zero
        rowsLayer.actions = ["position": NSNull(), "bounds": NSNull(), "sublayers": NSNull()]
        document.layer?.addSublayer(rowsLayer)
        document.onMouse = { [weak self] event, kind in self?.handleMouse(event, kind) }
        // 上下边缘渐隐,范围在 `placement`。
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.clear.cgColor]
        applyFadeLocations()
        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        fadeMask.actions = ["position": NSNull(), "bounds": NSNull(), "locations": NSNull()]
        clip.layer?.mask = fadeMask
        for l in [track, thumb] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
            l.cornerRadius = 3
            layer?.addSublayer(l)
        }
        thumb.cornerRadius = 6
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }

    private func applyFadeLocations() {
        let p = placement
        setFade(.init(topClear: p.topClear, topOpaque: p.topOpaque, bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear),
                animated: false)
    }

    private func setFade(_ f: NotchExpandedMetrics.LyricListFade, animated: Bool,
                         duration: CFTimeInterval = LyricsDepthMotion.lineResponse) {
        let next = [0, f.topClear, f.topOpaque, f.bottomOpaque, f.bottomClear].map { NSNumber(value: Double($0)) }
        guard next != fadeMask.locations else { return }
        let from = fadeMask.presentation()?.locations ?? fadeMask.locations
        fadeMask.locations = next
        fadeMask.removeAnimation(forKey: Self.fadeKey)
        guard animated, let from else { return }
        let move = CABasicAnimation(keyPath: "locations")
        move.fromValue = from
        move.duration = duration
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fadeMask.add(move, forKey: Self.fadeKey)
    }

    /// 滚到位之后按各行字此刻的位置定上下边渐隐(`placement.hidesCutLines`),跟这一次换句一起过渡;底下让出来的那一条
    /// (`bottomCover`)接在后面算。
    private func fitFadeToLines(_ s: LyricsLayerList.Spec, viewport: CGFloat, animated: Bool,
                                duration: CFTimeInterval = LyricsDepthMotion.lineResponse) {
        guard placement.hidesCutLines, viewport > 0, rowTextLines.count == rowY.count else { return }
        let p = placement, scroll = scrollY
        var current = s.overlapping
        if let i = s.scrollLineIndex ?? s.currentLineIndex { current.insert(i) }
        let lines = rowY.indices.flatMap { i in
            rowTextLines[i].map { NotchExpandedMetrics.LyricListTextLine(
                top: rowY[i] + $0.lowerBound - scroll, bottom: rowY[i] + $0.upperBound - scroll, isCurrent: current.contains(i)) }
        }
        let fitted = NotchExpandedMetrics.lyricListFade(
            .init(topClear: p.topClear, topOpaque: p.topOpaque, bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear),
            height: viewport, lines: lines)
        setFade(NotchExpandedMetrics.lyricListFade(fitted, height: viewport, lines: lines, cover: bottomCover),
                animated: animated, duration: duration)
    }

    override func layout() {
        super.layout()
        clip.frame = bounds
        scrollView.frame = clip.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = clip.bounds
        CATransaction.commit()
        // 宿主随时会叫 layout,尺寸真变了才重排(折行、锚位都跟着尺寸走)
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        if let spec { apply(spec, force: true) }
    }

    private var laidOutSize: CGSize = .zero

    /// SwiftUI 给这个视图做几何动画时每帧都会回调这里(倍率没变也调):倍率跟在画 / 建好的那一份一样就什么都不做
    /// (见 04 章决策 53)。
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let scale = window?.backingScaleFactor,
              scale != (building?.key.style.scale ?? builtKey?.style.scale) else { return }
        discardBuilds()
        if let spec { apply(spec, force: true) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        discardBuilds()
        if let spec { apply(spec, force: true) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        trackingArea = nil
        guard interactive else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - 状态

    func apply(_ next: LyricsLayerList.Spec, force: Bool = false) {
        // 换走又换回眼下这张的输入时,跟这张表上一次套上的那份比:中间那几拍没动过表,跟它们比会以为位置没变。
        let returning = !rowsCurrent && builtKey?.lines == next.lines
        let previous = returning ? rowSpec : spec
        let force = force || (returning && rowSpec == nil)
        spec = next
        let width = max(1, bounds.width - next.leading - next.trailing)
        guard bounds.width > 0, bounds.height > 0 else { return }
        var style = next.style
        style.scale = window?.backingScaleFactor ?? style.scale
        let songwriters = next.style.centered ? [] : next.songwriters
        let key = BuildKey(lines: next.lines, songwriters: songwriters, credit: next.credit,
                           language: songwriters.isEmpty ? "" : L10n.current, style: style, columnWidth: width)
        if key == builtKey {
            // 新的一张还没画完就换回了眼下这张的输入(切歌又切回来、窗口拖回原来的宽):后台那张不装,不然它盖上来再重画一遍。
            building?.ticket.cancel()
            building = nil
        } else if building?.key != key {
            // 拖窗口边角期间折行跟着宽度变,但别每一帧都整张重建:隔一小段才重建一次,松手那一刻再按最终宽度建一次
            let wait = Self.liveResizeRebuildInterval - (CACurrentMediaTime() - lastRebuild)
            if inLiveResize, builtKey != nil, wait > 0 {
                scheduleDeferredApply(after: wait)
            } else {
                startBuild(key)
            }
        }
        // 歌词换了、新的一张还在后台画:旧的那张原样留着(装上的动画照走),新的下标对不上它,先不动
        rowsCurrent = builtKey?.lines == next.lines
        guard rowsCurrent else { return }
        rowSpec = next
        let gapChanged = previous?.currentGapIndex != next.currentGapIndex
        let change = LyricsListRelayout.between(previous: previous?.relayoutInputs, next: next.relayoutInputs)
        if gapChanged || force {
            syncGapView(next)
        }
        if force {
            pendingRepositionWhileHidden = false
            relayout(next, transition: .none)
        } else if change == .geometry {
            relayout(next, transition: .none)
        } else if change == .anchor || (next.style.previewMetrics != nil && next.currentLineIndex != previous?.currentLineIndex) {
            if !next.surfaceVisible {
                pendingRepositionWhileHidden = true
                relayout(next, transition: .none)
            } else {
                // 这一拍已经滚回当前行,看不见期间记下的那笔算还掉了,不然之后再切回来会把手动翻看的位置拽回去。
                pendingRepositionWhileHidden = false
                relayout(next, transition: transitionStyle(previous: previous, next: next, gapChanged: gapChanged), from: previous)
            }
        } else if previous?.surfaceVisible == false, next.surfaceVisible, pendingRepositionWhileHidden {
            pendingRepositionWhileHidden = false
            relayout(next, transition: .none)
        }
        if let g = gapView?.view, let marker = next.gapMarkers[gapView?.index ?? .min] {
            g.apply(gapConfig(marker, next))
        }
        fillRows(next, areas: [.init(tops: rowY, scroll: scrollY)], trims: false)
        updateDepth(next, previous: previous, animated: next.surfaceVisible)
        updateKaraoke(next, previous: previous, force: force)
        updateIndicator(animated: false)
    }

    private static let liveResizeRebuildInterval: CFTimeInterval = 0.15

    private func scheduleDeferredApply(after seconds: Double) {
        guard deferredApply == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredApply = nil
            if let spec = self.spec { self.apply(spec, force: true) }
        }
        deferredApply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if let spec { apply(spec, force: true) }
    }

    private enum Transition {
        case none
        /// 换句:各行从上往下依次晚一点归位(`LyricsLineStagger`,07 章决策 94)。
        case stagger
        /// 进出间奏、跳得远、用户滚开过:整页一起走 0.45 秒的那条曲线。
        case page
    }

    private func transitionStyle(previous: LyricsLayerList.Spec?, next: LyricsLayerList.Spec, gapChanged: Bool) -> Transition {
        guard !next.style.reduceMotion else { return .page }
        // 小行与大行在同一条曲线上交换高度，错开起步会让相邻两行短暂挤在一起。
        if gapChanged || next.style.previewMetrics != nil { return .page }
        guard let old = previous?.scrollLineIndex, let new = next.scrollLineIndex else { return .page }
        if abs(new - old) > LyricsLineStagger.maxStaggerJumpRows { return .page }
        let viewport = scrollView.contentView.bounds.height
        if let landed = landedScroll, abs(scrollY - landed) > viewport * CGFloat(LyricsLineStagger.maxStaggerDriftFraction) {
            return .page
        }
        return .stagger
    }

    // MARK: - 建表与排版

    /// 整张重建。排版、量字、画剪影(建表最贵的部分)在后台按行并行算,画好之后回主线程一次换上(`install`),
    /// 主线程只建图层。颜色(`.primary` 这类会跟着外观变的)先在主线程按这扇窗此刻的外观解析成定值;外观一变整张重建
    /// (见 viewDidChangeEffectiveAppearance)。长内容(`LyricsLayerRowWindow`)后台只量每一行多高,字等滚到附近才画(`fillRows`)。
    private func startBuild(_ key: BuildKey) {
        building?.ticket.cancel()
        let ticket = BuildTicket()
        building = (key, ticket)
        lastRebuild = CACurrentMediaTime()
        let started = lastRebuild
        let ink = LyricsLayerRowInk(style: key.style, appearance: effectiveAppearance)
        let pass = LyricsLayerListText.Silhouettes(cache: silhouettes, generation: silhouettes.nextGeneration())
        let partial = LyricsLayerRowWindow.isPartial(rows: key.lines.count)
        DispatchQueue.global(qos: .userInitiated).async {
            let lines = key.lines
            var plans = [LyricsLayerRowPlan?](repeating: nil, count: lines.count)
            plans.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: lines.count) { i in
                    guard !ticket.isCancelled else { return }
                    out[i] = LyricsLayerRowPlan.line(index: i, line: lines[i].line, width: key.columnWidth,
                                                     style: key.style, ink: ink, silhouettes: partial ? nil : pass)
                }
            }
            var footers: [LyricsLayerRowPlan] = []
            if !lines.isEmpty, !ticket.isCancelled {
                footers += [LyricsLayerRowPlan.footer(names: key.songwriters, width: key.columnWidth, style: key.style, ink: ink)]
                    .compactMap { $0 }
                footers += key.credit.map {
                    LyricsLayerRowPlan.credit($0, width: key.columnWidth, style: key.style, ink: ink)
                } ?? []
            }
            let planMs = (CACurrentMediaTime() - started) * 1000
            DispatchQueue.main.async { [weak self] in
                guard let self, !ticket.isCancelled, self.building?.ticket === ticket else { return }
                let installStart = CACurrentMediaTime()
                self.building = nil
                let built = plans.compactMap { $0 }
                self.install(built, footers: footers, key: key, ink: ink)
                self.silhouettes.keep(generation: pass.generation)
                if let spec = self.spec { self.apply(spec, force: true) }
                let elements = self.rows.reduce(0) { $0 + ($1?.elements.count ?? 0) }
                let installMs = (CACurrentMediaTime() - installStart) * 1000
                let bitmapMB = Double(LyricsLayerRowPlan.bitmapBytes(built + footers)) / 1_048_576
                Self.log.debug("rebuilt \(self.rows.count, privacy: .public) rows (\(self.builtRowCount, privacy: .public) with layers), \(elements, privacy: .public) elements, bitmaps \(bitmapMB, format: .fixed(precision: 1), privacy: .public) MB: plan \(planMs, format: .fixed(precision: 1), privacy: .public) ms in background, install \(installMs, format: .fixed(precision: 1), privacy: .public) ms")
            }
        }
    }

    private func install(_ plans: [LyricsLayerRowPlan], footers footerPlans: [LyricsLayerRowPlan], key: BuildKey, ink: LyricsLayerRowInk) {
        builtKey = key
        rowSource = (key, ink)
        accessibilityRows = nil
        rowSpec = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for r in rows { r?.layer.removeFromSuperlayer() }
        for f in footers { f.row.layer.removeFromSuperlayer() }
        rowWindow = LyricsLayerRowWindow(rows: plans.count)
        rowLayouts = key.style.previewMetrics.map { metrics in plans.map { $0.layouts(metrics) } } ?? []
        rowHeights = plans.map(\.size.height)
        rowTextLines = plans.map(\.textLines)
        rows = plans.map { rowWindow.isPartial ? nil : LyricsLayerRow($0, scale: key.style.scale) }
        footers = footerPlans.map { (LyricsLayerRow($0, scale: key.style.scale), $0.link) }
        footerY = []
        pressedFooter = nil
        for case let r? in rows { rowsLayer.addSublayer(r.layer) }
        for f in footers { rowsLayer.addSublayer(f.row.layer) }
        CATransaction.commit()
        depthTargets = [:]
        footerDepth = nil
        installed = nil
        hoveredLine = nil
        landedScroll = nil
        activeRows = []
        restLedger = LyricsLayerRestLedger()
    }

    /// 长内容(`LyricsLayerRowWindow`)补建 `areas` 附近还没建的行、拆掉滚远了的;普通歌曲整首都建着,什么都不做。
    /// 在主线程当场画(几行并行),同一笔提交里就看得到,滚得再快也不留白。新建的行景深直接落到 `depth`(nil = `s`)
    /// 那一刻的样子,之后由调用方照常过渡。
    private func fillRows(_ s: LyricsLayerList.Spec, areas: [LyricsLayerRowWindow.Area], trims: Bool, depth: LyricsLayerList.Spec? = nil) {
        guard rowWindow.isPartial, rowY.count == rows.count, let source = rowSource else { return }
        var pinned = activeRows.union(s.overlapping)
        if let anchor = s.scrollLineIndex ?? s.currentLineIndex { pinned.insert(anchor) }
        let change = rowWindow.update(areas: areas, heights: rowHeights, viewport: scrollView.contentView.bounds.height,
                                      pinned: pinned, trims: trims)
        guard !change.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in change.drop {
            rows[i]?.layer.removeFromSuperlayer()
            rows[i] = nil
            depthTargets[i] = nil
            restLedger.forget(i)
        }
        for (i, plan) in zip(change.build, drawPlans(change.build, source: source)) {
            let r = LyricsLayerRow(plan, scale: source.key.style.scale)
            rows[i] = r
            r.layer.position = CGPoint(x: s.leading, y: layerY[i])
            rowsLayer.insertSublayer(r.layer, at: UInt32(rowWindow.built.firstIndex(of: i) ?? 0))
        }
        for i in change.build { applyDepth(i, depth ?? s, animated: false) }
        showRest(s, built: change.build, active: [])
        CATransaction.commit()
    }

    /// 补建的行的排版和位图。剪影缓存只留最近几次补建用到的:同一段里重复的词不重画,滚过去的不攒着。
    private func drawPlans(_ indices: [Int], source: (key: BuildKey, ink: LyricsLayerRowInk)) -> [LyricsLayerRowPlan] {
        guard !indices.isEmpty else { return [] }
        let pass = LyricsLayerListText.Silhouettes(cache: silhouettes, generation: silhouettes.nextGeneration())
        let (key, ink) = source
        var plans = [LyricsLayerRowPlan?](repeating: nil, count: indices.count)
        plans.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: indices.count) { k in
                let i = indices[k]
                out[k] = LyricsLayerRowPlan.line(index: i, line: key.lines[i].line, width: key.columnWidth, style: key.style,
                                                 ink: ink, silhouettes: pass)
            }
        }
        silhouettes.keep(generation: pass.generation - Self.silhouetteFills)
        return plans.compactMap { $0 }
    }

    private static let silhouetteFills = 8

    /// 外观、比例变了:建好的和正在画的都不算数,下一次 apply 整张重画(画好之前旧的那张原样留着)。
    private func discardBuilds() {
        builtKey = nil
        building?.ticket.cancel()
        building = nil
    }

    private var scrollY: CGFloat { scrollView.contentView.bounds.origin.y }

    /// 排版(各行的 y、内容总高)+ 滚到当前行。`transition` 非 `.none` 时:先记下每一行此刻在屏幕上的位置,一次落到新位置,
    /// 再给每一行挂一条从旧位置走回来的加法动画 —— 换句错开、进出间奏、整页滚动都是这一套,只是起步延迟和曲线不同;
    /// 几笔叠在一起时各自走完(加法动画相加),不会互相打断。`previous`:这一笔之前的状态,跳到远处新建的行从它的景深过渡过来。
    private func relayout(_ s: LyricsLayerList.Spec, transition: Transition, from previous: LyricsLayerList.Spec? = nil) {
        let viewport = scrollView.contentView.bounds.height
        let oldScroll = scrollY
        let oldRowY = rowY
        let oldLayerY = layerY
        let oldFooterY = footerY
        let oldGapY = gapY
        let previousGap = laidOutGap
        laidOutGap = gapView?.index
        let fontSize = s.style.fontSize
        // 顶 / 底留白按视口比例(同 SwiftUI 版 VStack 的 padding):offset 0 就是开场版式,最后一句也能锚到 41%。
        var y = max(minimumEdgePadding, viewport * 0.395)
        var placed = false
        func next(_ h: CGFloat) -> CGFloat {
            if placed { y += s.lineSpacing }
            placed = true
            let top = y
            y += h
            return top
        }
        let gapHeight = placement.gapHeight(fontSize: fontSize)
        let activeGap = gapView?.index
        if activeGap == -1 {
            // 前奏的圆点在首句上方，只占一格小字的位置。
            let inset = s.style.previewMetrics.map { ($0.lyricMainHeight - $0.lyricPreviewHeight) / 2 } ?? 0
            gapY = next(gapHeight) + inset
        }
        // 前奏、提前滚动时给即将开唱的锚位留出大行框，真正开唱才放大字。间奏由圆点占据大行框。
        let focus = s.previewFocus
        rowY = rowHeights.indices.map { i in
            if !rowLayouts.isEmpty {
                let layout = i == focus ? rowLayouts[i].full : rowLayouts[i].compact
                rowHeights[i] = layout.height
                rowTextLines[i] = layout.lines
            }
            let top = next(rowHeights[i])
            if activeGap == i { gapY = next(gapHeight) }
            return top
        }
        layerY = rowLayouts.isEmpty ? rowY : rowY.indices.map { i in
            rowY[i] - (i == focus ? rowLayouts[i].full.lift : rowLayouts[i].compact.lift)
        }
        // 署名那几行挨在一起,行距按字号的四分之一,不用歌词的行距。
        footerY = footers.indices.map { i in
            guard i > 0, footers[i].row.isCredit, footers[i - 1].row.isCredit else { return next(footers[i].row.size.height) }
            y += fontSize * 0.25
            let top = y
            y += footers[i].row.size.height
            return top
        }
        contentHeight = y + max(minimumEdgePadding, viewport * 0.55)
        let target = targetScroll(s, viewport: viewport)
        // 滑块此刻画在哪(滚动一落位它就被同步到新位置,得在那之前记下)
        let thumbFrom = thumb.presentation()?.position.y ?? thumb.position.y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        document.frame = CGRect(x: 0, y: 0, width: scrollView.contentView.bounds.width, height: max(contentHeight, viewport))
        rowsLayer.frame = document.bounds
        var areas = [LyricsLayerRowWindow.Area(tops: rowY, scroll: target ?? oldScroll)]
        if transition != .none {
            areas.append(.init(tops: oldRowY, scroll: oldScroll))
            holdsRowsUntil = CACurrentMediaTime() + Self.rowHoldSeconds
        }
        fillRows(s, areas: areas, trims: true, depth: previous)
        for i in rowWindow.built { rows[i]?.layer.position = CGPoint(x: s.leading, y: layerY[i]) }
        for (f, y) in zip(footers, footerY) { f.row.layer.position = CGPoint(x: s.leading, y: y) }
        if let g = gapView?.view { g.frame = gapFrame(s) }
        if let target { scrollTo(target) }
        CATransaction.commit()
        fitFadeToLines(s, viewport: viewport, animated: transition != .none)
        guard transition != .none, !oldRowY.isEmpty else {
            if transition == .none { landedScroll = target }
            return
        }
        let newScroll = scrollY
        let range = frameRange
        // 只给屏幕上看得见(换之前或换之后在视口附近)的项挂动画,远处的直接落位。起步时刻留给提交那一刻(beginTime 为 0):
        // 装完动画之后主线程这一轮更新再卡多久,起步都不会一下跳过一截;各行的错开延迟放在组动画里面算。
        func animate(_ layer: CALayer, oldScreen: CGFloat, newScreen: CGFloat, height: CGFloat) {
            let delta = oldScreen - newScreen
            guard abs(delta) > 0.5 else { return }
            let near: (CGFloat) -> Bool = { $0 + height > -viewport && $0 < 2 * viewport }
            guard near(oldScreen) || near(newScreen) else { return }
            let spring = CASpringAnimation(keyPath: "position.y")
            spring.isAdditive = true
            spring.fromValue = delta
            spring.toValue = 0
            spring.mass = 1
            var delay = 0.0
            switch transition {
            case .stagger:
                let omega = 2 * Double.pi / LyricsLineStagger.springResponse
                spring.stiffness = omega * omega
                spring.damping = 2 * LyricsLineStagger.springDampingRatio * omega
                delay = LyricsLineStagger.delayMs(distanceFromTop: Double(oldScreen), fontSize: Double(fontSize),
                                                  extraSpacingEm: Double(s.extraLineSpacingEm)) / 1000
            case .page, .none:
                // 同 `.smooth(duration: 0.45)`:临界阻尼,响应 0.45 秒(`LyricsDepthMotion.line` 同一条)
                let omega = 2 * Double.pi / LyricsDepthMotion.lineResponse
                spring.stiffness = omega * omega
                spring.damping = 2 * omega
            }
            spring.duration = spring.settlingDuration
            spring.beginTime = delay
            spring.fillMode = .backwards
            let group = CAAnimationGroup()
            group.animations = [spring]
            group.duration = delay + spring.duration
            group.preferredFrameRateRange = range
            layer.add(group, forKey: Self.staggerKey + ".\(shiftSerial)")
            shiftSerial &+= 1
        }
        for i in rowWindow.built where i < oldRowY.count {
            guard let r = rows[i] else { continue }
            animate(r.layer, oldScreen: oldLayerY[i] - oldScroll, newScreen: layerY[i] - newScroll, height: rowHeights[i])
        }
        for (i, f) in footers.enumerated() where i < oldFooterY.count {
            animate(f.row.layer, oldScreen: oldFooterY[i] - oldScroll, newScreen: footerY[i] - newScroll, height: f.row.size.height)
        }
        if let g = gapView?.view, let gl = g.layer, gapView?.index == previousGap {
            animate(gl, oldScreen: oldGapY - oldScroll, newScreen: gapY - newScroll, height: gapHeight)
        }
        animateThumb(from: thumbFrom)
        // 定下这一笔的落点:下一次换句前拿它判用户有没有自己滚开。
        landedScroll = newScroll
    }

    /// 位移动画最长走多久(错开延迟加弹簧收尾)再多留一点。
    private static let rowHoldSeconds: CFTimeInterval = 2

    /// 当前行(滚动锚)对到视口的锚位,对不上内容范围时钳住。没有滚动锚、有前奏点时滚第一句到 `placement.introAnchor`(开场版式)。
    private func targetScroll(_ s: LyricsLayerList.Spec, viewport: CGFloat) -> CGFloat? {
        let maxScroll = max(0, contentHeight - viewport)
        func aligned(_ top: CGFloat, _ height: CGFloat, _ anchor: CGFloat) -> CGFloat {
            min(maxScroll, max(0, top + anchor * height - anchor * viewport))
        }
        if let g = gapView?.index, g >= 0 {
            return aligned(gapY, placement.gapHeight(fontSize: s.style.fontSize), placement.activeAnchor)
        }
        let target = s.style.previewMetrics == nil ? s.scrollLineIndex ?? s.currentLineIndex : s.previewFocus
        if let i = target, rowY.indices.contains(i) {
            return aligned(rowY[i], rowHeights[i], placement.activeAnchor)
        }
        if !rowY.isEmpty, s.gapMarkers[-1] != nil || placement.anchorsIntroWithoutMarker {
            return aligned(rowY[0], rowHeights[0], placement.introAnchor)
        }
        return nil
    }

    private func scrollTo(_ y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - 间奏「•••」

    private func gapConfig(_ marker: LyricsGapMarker, _ s: LyricsLayerList.Spec) -> GapDotsNSView.Config {
        .init(startMs: marker.startMs, endMs: marker.endMs, dotSize: s.style.fontSize * 0.32,
              spacing: s.style.fontSize * 0.23, color: s.style.textColor,
              running: s.isPlaying && s.surfaceVisible, rate: s.rate,
              reduceMotion: s.style.reduceMotion, timingEpoch: s.timingEpoch,
              shadow: nil, style: .window,
              anchor: s.style.listSide)
    }

    private func gapFrame(_ s: LyricsLayerList.Spec) -> CGRect {
        let dot = s.style.fontSize * 0.32, spacing = s.style.fontSize * 0.23
        let w = CGFloat(GapDotsCurve.dotCount) * dot + CGFloat(GapDotsCurve.dotCount - 1) * spacing
        let column = max(1, bounds.width - s.leading - s.trailing)
        let x: CGFloat
        switch s.style.listSide {
        case .leading: x = s.leading
        case .center: x = s.leading + (column - w) / 2
        case .trailing: x = s.leading + column - w
        }
        return CGRect(x: x, y: gapY + (placement.gapHeight(fontSize: s.style.fontSize) - dot) / 2, width: w, height: dot)
    }

    /// 间奏开始时在原位展开一排点(只淡入,Apple 出现时没有放大那一下),结束时缩小淡出(同 SwiftUI 版 gapDotsRow 的过渡)。
    private func syncGapView(_ s: LyricsLayerList.Spec) {
        let want = s.currentGapIndex.flatMap { g in s.gapMarkers[g].map { (g, $0) } }
        if let current = gapView, current.index == want?.0 { return }
        if let old = gapView?.view {
            gapView = nil
            fadeOut(old, side: s.style.listSide)
        }
        guard let (index, marker) = want else { return }
        let v = GapDotsNSView()
        v.rendersDetached = rendersDetached
        v.positionProvider = { [weak self] _ in
            self?.nowProvider?() ?? marker.startMs
        }
        document.addSubview(v)
        gapView = (index, v)
        v.apply(gapConfig(marker, s))
        if let l = v.layer, !s.style.reduceMotion {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.toValue = 1
            a.duration = 0.45
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(a, forKey: "lyrimuse.layer-list.gap-in")
        }
    }

    private func fadeOut(_ v: GapDotsNSView, side: LyricDuet.Side) {
        guard let l = v.layer, spec?.style.reduceMotion == false else {
            v.removeFromSuperview()
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { v.removeFromSuperview() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let shrink = CABasicAnimation(keyPath: "transform")
        let scale = CATransform3DMakeScale(0.4, 0.4, 1)
        let ax: CGFloat
        switch side {
        case .leading: ax = 0
        case .center: ax = v.bounds.width / 2
        case .trailing: ax = v.bounds.width
        }
        let ay = v.bounds.height / 2
        shrink.toValue = NSValue(caTransform3D: CATransform3DConcat(CATransform3DConcat(
            CATransform3DMakeTranslation(-ax, -ay, 0), scale), CATransform3DMakeTranslation(ax, ay, 0)))
        for a in [fade, shrink] {
            a.duration = 0.45
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(a, forKey: "lyrimuse.layer-list.gap-out.\(a.keyPath ?? "")")
        }
        CATransaction.commit()
    }

    // MARK: - 景深

    /// 各行的透明度 / 模糊:按离滚动锚几行(`LyricsWindowDepth`),悬停那一行恢复清晰。换句沿 `.smooth(duration: 0.45)` 那条弹簧
    /// 过去、当前行的透明度瞬时到位;悬停 0.16 秒 easeOut(同 SwiftUI 版 RowDepth,07 章决策 106)。
    private func updateDepth(_ s: LyricsLayerList.Spec, previous: LyricsLayerList.Spec?, animated: Bool) {
        let anchor = s.scrollLineIndex ?? s.currentLineIndex
        let inGap = s.currentGapIndex != nil
        for i in rowWindow.built { applyDepth(i, s, animated: animated) }
        if !footers.isEmpty {
            let d = LyricsWindowDepth.distance(index: rows.count, anchorIndex: anchor, inGap: inGap)
            let opacity = Float(LyricsWindowDepth.opacity(distance: d, tuning: s.depth))
            let blur = (s.style.reduceMotion || s.suspendsBlur) ? 0
                : LyricsWindowDepth.blurRadius(distance: d, fontSize: s.style.fontSize, tuning: s.depth)
            if footerDepth?.opacity != opacity || footerDepth?.blur != blur {
                let curve: DepthCurve = !animated || footerDepth == nil ? .instant : .line
                footerDepth = (opacity, blur)
                for f in footers {
                    // 署名要读得清、点得到:不跟着远处的行糊掉。
                    setDepth(f.row.layer, opacity: f.row.isCredit ? max(opacity, 0.6) : opacity, blur: f.row.isCredit ? 0 : blur,
                             opacityCurve: curve, blurCurve: curve)
                }
            }
        }
        updateDetachedRowVisibility()
    }

    private func applyDepth(_ i: Int, _ s: LyricsLayerList.Spec, animated: Bool) {
        guard let r = rows[i] else { return }
        let hovered = hoveredLine == i
        let d: Int? = s.overlapping.contains(i) ? 0
            : LyricsWindowDepth.distance(index: i, anchorIndex: s.scrollLineIndex ?? s.currentLineIndex, inGap: s.currentGapIndex != nil)
        let opacity = hovered ? 1 : Float(LyricsWindowDepth.opacity(distance: d, tuning: s.depth))
        let blur = (s.style.reduceMotion || hovered || s.suspendsBlur) ? 0
            : LyricsWindowDepth.blurRadius(distance: d, fontSize: s.style.fontSize, tuning: s.depth)
        // 离屏渲染时每个逐字遮罩都是一趟单独的绘制,画在 App 主线程上:不在唱的行内容不变,缓存成位图,
        // 每帧只重画当前行。挂在窗口上时由 WindowServer 合成,不缓存。见 19 章决策 3。
        if rendersDetached {
            r.layer.shouldRasterize = d != 0
            r.layer.rasterizationScale = s.style.scale
        }
        let old = depthTargets[i]
        let current = s.currentGapIndex == nil && i == s.currentLineIndex
        let scale: CGFloat = current ? 1 : s.style.previewMetrics?.previewScale ?? 1
        if let text = r.previewLayer, old?.scale != scale {
            depthTargets[i]?.scale = scale
            let from = text.presentation()?.transform.m11 ?? text.transform.m11
            text.transform = CATransform3DMakeScale(scale, scale, 1)
            let key = "transform.scale"
            text.removeAnimation(forKey: Self.depthAnimationKey + key)
            if animated, old != nil, !s.style.reduceMotion {
                add(depthAnimation(key, from: Double(from), to: Double(scale), curve: .line), to: text)
            }
        }
        guard old?.opacity != opacity || old?.blur != blur else {
            depthTargets[i]?.hovered = hovered
            return
        }
        depthTargets[i] = (opacity, blur, scale, hovered)
        let curve: DepthCurve = !animated || old == nil ? .instant : (old?.hovered != hovered ? .hover : .line)
        // 换句时当前行的透明度瞬时到位(跟着爬会跟填色相乘出先暗一拍的凹陷),模糊照样「对焦」
        let opacityCurve: DepthCurve = curve == .line && d == 0 ? .instant : curve
        setDepth(r.layer, opacity: opacity, blur: blur, opacityCurve: opacityCurve, blurCurve: curve)
    }

    /// 整首的行都在树里(长内容是视口附近那些),离屏渲染每帧要把每一行(连同景深模糊)走一遍:离当前视口一屏以外的行藏起来,
    /// 换句滚动的那一屏余量照样画得到。挂在窗口上时不藏。
    private func updateDetachedRowVisibility() {
        guard rendersDetached else { return }
        let viewport = bounds.height
        for i in rowWindow.built {
            let top = rowY.indices.contains(i) ? rowY[i] : 0
            rows[i]?.layer.isHidden = top + rowHeights[i] < scrollY - viewport || top > scrollY + 2 * viewport
        }
    }

    /// 不挂窗口时手指拖动歌词(网页歌词副屏):跟滚轮一样直接挪滚动位置,下一次换句照常滚回当前行。
    func scroll(by dy: CGFloat) {
        let maxY = max(0, document.frame.height - scrollView.contentView.bounds.height)
        scrollTo(min(max(scrollY + dy, 0), maxY))
        updateDetachedRowVisibility()
    }

    /// 不挂窗口时滚动指示条跟副屏的「闲置隐藏」走(挂在窗口上时用 `bindChromeFade`)。
    func setIndicatorVisible(_ visible: Bool) {
        fadeIndicator(visible: visible)
    }

    private enum DepthCurve { case instant, line, hover }

    private func setDepth(_ layer: CALayer, opacity: Float, blur: CGFloat, opacityCurve: DepthCurve, blurCurve: DepthCurve) {
        let presented = layer.presentation()
        let fromOpacity = presented?.opacity ?? layer.opacity
        let fromBlur = (presented?.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat)
            ?? (layer.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat) ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if blur > 0 || fromBlur > 0 {
            if layer.filters == nil {
                layer.filters = [LyricsLayerBlur.make()]
            }
            layer.setValue(blur, forKeyPath: "filters.blur.inputRadius")
        }
        layer.opacity = opacity
        CATransaction.commit()
        add(depthAnimation("opacity", from: Double(fromOpacity), to: Double(opacity), curve: opacityCurve), to: layer)
        let blurAnimation = layer.filters == nil ? nil
            : depthAnimation("filters.blur.inputRadius", from: Double(fromBlur), to: Double(blur), curve: blurCurve)
        guard blur == 0 else { return add(blurAnimation, to: layer) }
        guard let blurAnimation else {
            layer.filters = nil
            return
        }
        // 对焦到 0 收尾后摘掉滤镜:半径 0 的滤镜挂着,这一层每帧照样走一趟离屏。收尾前又换了新的模糊动画就不摘。
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer] in
            guard let layer, layer.animation(forKey: Self.depthAnimationKey + "filters.blur.inputRadius") == nil,
                  (layer.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat ?? 0) == 0 else { return }
            layer.filters = nil
        }
        add(blurAnimation, to: layer)
        CATransaction.commit()
    }

    private func depthAnimation(_ key: String, from: Double, to: Double, curve: DepthCurve) -> CAAnimation? {
        guard from != to else { return nil }
        switch curve {
        case .instant:
            return nil
        case .line:
            let a = CASpringAnimation(keyPath: key)
            let omega = 2 * Double.pi / LyricsDepthMotion.lineResponse
            a.mass = 1
            a.stiffness = omega * omega
            a.damping = 2 * omega
            a.fromValue = from
            a.toValue = to
            a.duration = a.settlingDuration
            a.preferredFrameRateRange = frameRange
            return a
        case .hover:
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = to
            a.duration = LyricsDepthMotion.hoverDuration
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            a.preferredFrameRateRange = frameRange
            return a
        }
    }

    private static let depthAnimationKey = "lyrimuse.layer-list.depth."

    private func add(_ a: CAAnimation?, to layer: CALayer) {
        guard let a, let key = (a as? CAPropertyAnimation)?.keyPath else { return }
        layer.add(a, forKey: Self.depthAnimationKey + key)
    }

    // MARK: - 逐字

    /// 当前行(滚动锚那一句,和跟它重叠着还在唱的行)按时间轴走;其余行定格全填色,唱过的字停在上浮的高度。
    /// 整行定格只认正在染色的那一句(`currentLineIndex`):滚动锚提前到下一句的空档里,下一句清晰但还没开始染色。
    /// 定格按各行上一次的样子比,`force` 也不整张重套:只管当前行重装动画(07 章决策 231)。
    private func updateKaraoke(_ s: LyricsLayerList.Spec, previous: LyricsLayerList.Spec?, force: Bool) {
        let anchor = s.scrollLineIndex ?? s.currentLineIndex
        var active = Set<Int>()
        if s.currentGapIndex == nil {
            if let anchor, rows.indices.contains(anchor) { active.insert(anchor) }
            for i in s.overlapping where rows.indices.contains(i) { active.insert(i) }
        }
        lastRestRepaints = showRest(s, built: rowWindow.built, active: active)
        let running = s.isPlaying && s.surfaceVisible
        let nowMs = nowProvider?() ?? 0
        let media = CACurrentMediaTime()
        let timingChanged = force || previous?.isPlaying != s.isPlaying || previous?.surfaceVisible != s.surfaceVisible
            || previous?.fillSettled != s.fillSettled || previous?.timingEpoch != s.timingEpoch || previous?.rate != s.rate
            || previous?.currentLineIndex != s.currentLineIndex
        let drifted: Bool = {
            guard running, let inst = installed else { return true }
            let predicted = inst.atMs + Int((media - inst.media) * 1000 * inst.rate)
            return abs(predicted - nowMs) > Self.resyncToleranceMs
        }()
        let changedRows = active.subtracting(activeRows)
        activeRows = active
        guard timingChanged || drifted || !changedRows.isEmpty else { return }
        var playing = false
        for i in active {
            let settled = s.fillSettled && i == s.currentLineIndex
            if settled {
                rows[i]?.showSettled(style: s.style)
            } else if !running {
                rows[i]?.showFrozen(atMs: nowMs)
            } else if timingChanged || drifted || changedRows.contains(i) {
                rows[i]?.play(nowMs: nowMs, rate: s.rate, mediaNow: media, frameRange: frameRange)
                playing = true
            } else {
                playing = true
            }
        }
        installed = playing ? (active, nowMs, media, s.timingEpoch, s.rate) : nil
    }

    /// `built` 里不在 `active` 的行定格,只套样子跟上一次不同的;返回套了几行。
    @discardableResult
    private func showRest(_ s: LyricsLayerList.Spec, built: [Int], active: Set<Int>) -> Int {
        let lift = s.style.riseAmplitude
        let repaints = restLedger.repaints(rows: rows.count, built: built, active: active) {
            LyricsLayerRestPose(raised: sung($0, s), lift: lift)
        }
        for (i, pose) in repaints { rows[i]?.showRest(pose) }
        totalRestRepaints += repaints.count
        return repaints.count
    }

    /// 这一行已经唱过(或正在唱):不是当前行时字停在上浮的高度(07 章决策 83)。
    private func sung(_ index: Int, _ s: LyricsLayerList.Spec) -> Bool {
        s.style.rises && (s.currentLineIndex.map { index <= $0 } ?? false)
    }

    // MARK: - 滚动指示条

    @objc private func boundsChanged() {
        if let rowSpec {
            fillRows(rowSpec, areas: [.init(tops: rowY, scroll: scrollY)], trims: CACurrentMediaTime() > holdsRowsUntil)
        }
        updateIndicator(animated: false)
        guard let window else { return }
        hoverRechecks += 1
        let under = line(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
        setHovered(LyricsScrollHover.line(under: under) {
            hoverWindowQueries += 1
            return NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        })
    }

    /// 自绘指示条(暗轨道 6pt + 滑块 12pt、常显,中心距右缘 `spec.indicatorRightInset`,同 SwiftUI 版 `LyricsScrollIndicator`)。不在渐隐遮罩里。
    private func updateIndicator(animated: Bool) {
        let viewH = bounds.height
        let topInset: CGFloat = 90, bottomInset = spec?.indicatorBottomInset ?? 40
        let trackH = viewH - topInset - bottomInset
        let content = contentHeight
        let visible = (spec?.showsScrollIndicator ?? false) && content > viewH + 4 && trackH > 80
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.isHidden = !visible
        thumb.isHidden = !visible
        guard visible else {
            CATransaction.commit()
            return
        }
        let onArtwork = spec?.onArtwork ?? true
        let ink = onArtwork ? NSColor.white : NSColor.labelColor
        track.backgroundColor = ink.withAlphaComponent(onArtwork ? 0.08 : 0.10).cgColor
        thumb.backgroundColor = ink.withAlphaComponent(onArtwork ? 0.30 : 0.35).cgColor
        let centerX = bounds.width - (spec?.indicatorRightInset ?? 59)
        track.frame = CGRect(x: centerX - 3, y: topInset, width: 6, height: trackH)
        let thumbH = min(trackH, max(40, trackH * viewH / content))
        let maxScroll = content - viewH
        let f = maxScroll > 0 ? min(1, max(0, scrollY / maxScroll)) : 0
        thumb.bounds = CGRect(x: 0, y: 0, width: 12, height: thumbH)
        thumb.position = CGPoint(x: centerX, y: topInset + (trackH - thumbH) * f + thumbH / 2)
        CATransaction.commit()
    }

    /// 指示条跟着歌词窗口的「闲置隐藏」淡入淡出(07 章决策 129)。动的是两层的 `opacity`,`isHidden` 仍归 `updateIndicator`。
    func bindChromeFade(_ fade: LyricsWindowChromeFade?) {
        guard fade !== boundChromeFade else { return }
        boundChromeFade = fade
        chromeFadeObserver = fade?.$visible.removeDuplicates().sink { [weak self] visible in
            self?.fadeIndicator(visible: visible)
        }
        if fade == nil { fadeIndicator(visible: true) }
    }

    private func fadeIndicator(visible: Bool) {
        let target: Float = visible ? 1 : 0
        for layer in [track, thumb] {
            let from = layer.presentation()?.opacity ?? layer.opacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = target
            CATransaction.commit()
            guard from != target else { continue }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = target
            a.duration = visible ? LyricsWindowChromeIdle.fadeInSeconds : LyricsWindowChromeIdle.fadeOutSeconds
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(a, forKey: "lyrimuse.layer-list.indicator-fade")
        }
    }

    /// 换句那一下滑块沿各行景深那条弹簧补间过去(同 SwiftUI 版指示条换句时的补间),用户自己滚时直接跟手。
    private func animateThumb(from: CGFloat) {
        updateIndicator(animated: false)
        let to = thumb.position.y
        guard abs(from - to) > 0.5 else { return }
        let a = CASpringAnimation(keyPath: "position.y")
        let omega = 2 * Double.pi / LyricsDepthMotion.lineResponse
        a.mass = 1
        a.stiffness = omega * omega
        a.damping = 2 * omega
        a.fromValue = from
        a.toValue = to
        a.duration = a.settlingDuration
        a.preferredFrameRateRange = frameRange
        thumb.add(a, forKey: "lyrimuse.layer-list.thumb")
    }

    // MARK: - 悬停与点按

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(nil)
        setLinkCursor(false)
    }

    /// 不挂窗口时按位置判点中哪一行(网页歌词副屏的点按,19 章),坐标是列表自己的。
    func lineIndex(at point: NSPoint) -> Int? {
        line(at: point)
    }

    /// 行的命中区是整行宽的一块不动的矩形(按排版位置算,不跟着错开的位移走,07 章决策 98)。
    private func line(at point: NSPoint) -> Int? {
        guard rowsCurrent, let s = spec, bounds.contains(point), !isCovered(point) else { return nil }
        let doc = document.convert(point, from: self)
        guard doc.x >= s.leading, doc.x <= bounds.width - s.trailing else { return nil }
        return LyricsLayerRowWindow.row(at: doc.y, tops: rowY, heights: rowHeights)
    }

    /// 点在让出来的那一条上(`bottomCover`):那里的字看不见,不认。
    private func isCovered(_ point: NSPoint) -> Bool { bottomCover > 0 && point.y >= bounds.height - bottomCover }

    /// 点中的是哪一行署名的链接(按字所在的范围,不是整行宽);不在链接上为 nil。坐标是列表自己的。
    func creditLink(at point: NSPoint) -> URL? {
        footerIndex(at: point).flatMap { footers[$0].url }
    }

    private func footerIndex(at point: NSPoint) -> Int? {
        guard rowsCurrent, bounds.contains(point), !isCovered(point) else { return nil }
        let doc = document.convert(point, from: self)
        return footers.indices.first { footers[$0].url != nil && footerHitFrame($0).contains(doc) }
    }

    /// 一行署名在文档坐标里的命中区。
    private func footerHitFrame(_ i: Int) -> NSRect {
        footers[i].row.inkFrame.offsetBy(dx: spec?.leading ?? 0, dy: footerY[i]).insetBy(dx: -4, dy: -2)
    }

    /// 此刻露在列表里的署名链接,坐标是列表自己的(网页歌词把位置发给网页,由那边自己开)。
    func visibleCreditLinks() -> [(rect: NSRect, url: URL)] {
        guard rowsCurrent, !footers.isEmpty else { return [] }
        return footers.indices.compactMap { i in
            guard let url = footers[i].url else { return nil }
            let rect = convert(footerHitFrame(i), from: document).intersection(bounds)
            return rect.isEmpty ? nil : (rect, url)
        }
    }

    private func setLinkCursor(_ on: Bool) {
        guard on != showsLinkCursor else { return }
        showsLinkCursor = on
        (on ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    /// 宿主接住悬停时按位置点亮那一行,nil = 指针离开。坐标是列表自己的(左上原点)。
    func hoverLine(at point: NSPoint?) {
        setHovered(point.flatMap { line(at: $0) })
    }

    private func updateHover(at point: NSPoint) {
        setHovered(line(at: point))
        setLinkCursor(footerIndex(at: point) != nil)
    }

    private func setHovered(_ i: Int?) {
        guard i != hoveredLine, let s = spec else { return }
        hoveredLine = i
        updateDepth(s, previous: s, animated: true)
    }

    private func handleMouse(_ event: NSEvent, _ kind: FlippedView.MouseKind) {
        let point = convert(event.locationInWindow, from: nil)
        switch kind {
        case .down:
            pressedLine = line(at: point)
            pressedFooter = footerIndex(at: point)
            pressPoint = point
        case .up:
            defer { (pressedLine, pressedFooter) = (nil, nil) }
            if let f = pressedFooter, footerIndex(at: point) == f, let url = footers[f].url {
                LyricsSourceLinkOpener.open(url)
                return
            }
            guard let i = pressedLine, line(at: point) == i,
                  hypot(point.x - pressPoint.x, point.y - pressPoint.y) < 6 else { return }
            onTapLine?(i)
        }
    }

    // MARK: - 无障碍

    override func isAccessibilityElement() -> Bool { false }

    /// 文档坐标里的一块换成读屏元素的焦点框。`accessibilityFrameInParentSpace` 一律按左下原点算,不看这个视图 isFlipped。
    private func accessibilityFrame(document rect: CGRect) -> CGRect {
        LyricsAccessibilityFrame.inParentSpace(topDown: convert(rect, from: document), parentHeight: bounds.height)
    }

    /// 读屏拿到的歌词行和署名。元素由列表自己留着:辅助功能只弱引用它们,每问一次现造一份的话,读屏还没读就已经释放了
    /// (07 章决策 266)。换歌重建,见 `install`。
    private var accessibilityRows: [LyricsLayerAccessibilityElement]?

    override func accessibilityChildren() -> [Any]? {
        if let accessibilityRows { return accessibilityRows }
        // 每一行都给,不管图层建没建:读屏照样能从头读到尾。
        let lines = rowSource?.key.lines ?? []
        let rows = lines.indices.map { i in
            accessibilityRow(.line(i), label: LyricsLayerRowPlan.accessibilityText(lines[i].line), url: nil)
        } + footers.indices.compactMap { i in
            footers[i].row.isCredit
                ? accessibilityRow(.footer(i), label: footers[i].row.accessibilityText, url: footers[i].url) : nil
        }
        accessibilityRows = rows
        return rows
    }

    private func accessibilityRow(_ row: LyricsLayerAccessibilityElement.Row, label: String, url: URL?) -> LyricsLayerAccessibilityElement {
        let e = LyricsLayerAccessibilityElement(row: row, list: self)
        e.setAccessibilityRole(url == nil ? .staticText : .link)
        e.setAccessibilityLabel(label)
        e.setAccessibilityParent(self)
        return e
    }

    /// 读屏按下这一行做什么,跟鼠标点它同一个动作;nil = 按不动(播放器不能跳、在放广告,没有链接的署名),读屏也不报它能按。
    fileprivate func accessibilityPress(_ row: LyricsLayerAccessibilityElement.Row) -> (() -> Void)? {
        switch row {
        case .line(let i):
            guard let onTapLine, canTapLines() else { return nil }
            return { onTapLine(i) }
        case .footer(let i):
            guard footers.indices.contains(i), let url = footers[i].url else { return nil }
            return { LyricsSourceLinkOpener.open(url) }
        }
    }

    /// 这一行此刻的焦点框(`accessibilityFrameInParentSpace` 的坐标)。排版还没落下来时为 nil。
    fileprivate func accessibilityFrame(of row: LyricsLayerAccessibilityElement.Row) -> CGRect? {
        let leading = spec?.leading ?? 0
        switch row {
        case .line(let i):
            guard rowY.indices.contains(i), rowHeights.indices.contains(i) else { return nil }
            return accessibilityFrame(document: CGRect(x: leading, y: rowY[i], width: rowSource?.key.columnWidth ?? 0, height: rowHeights[i]))
        case .footer(let i):
            guard footers.indices.contains(i), footerY.indices.contains(i) else { return nil }
            let size = footers[i].row.size
            return accessibilityFrame(document: CGRect(x: leading, y: footerY[i], width: size.width, height: size.height))
        }
    }
}

/// 一行歌词或署名的读屏元素。框和能不能按每次现问列表:读屏拿着同一个元素读,列表在底下照样换句、滚动,
/// 播放器换了、广告开始结束也跟着变。
private final class LyricsLayerAccessibilityElement: NSAccessibilityElement {
    enum Row {
        case line(Int)
        case footer(Int)
    }

    private let row: Row
    private weak var list: LyricsLayerListView?

    init(row: Row, list: LyricsLayerListView) {
        self.row = row
        self.list = list
        super.init()
    }

    override func accessibilityFrame() -> NSRect {
        let frame = MainActor.assumeIsolated { list?.accessibilityFrame(of: row) }
        guard let frame else { return .zero }
        setAccessibilityFrameInParentSpace(frame)
        return super.accessibilityFrame()
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        guard selector == #selector(accessibilityPerformPress) else { return super.isAccessibilitySelectorAllowed(selector) }
        return MainActor.assumeIsolated { list?.accessibilityPress(row) != nil }
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
            guard let press = list?.accessibilityPress(row) else { return false }
            press()
            return true
        }
    }
}

/// 各行景深的高斯模糊,名字是 "blur"(键路径 `filters.blur.inputRadius`)。用 Core Animation 自己的 gaussianBlur 滤镜
/// (渲染服务原生实现);取不到时退回 `CIGaussianBlur`,同样的半径在渲染服务里要过 Core Image,帧率掉一半(07 章决策 111)。
enum LyricsLayerBlur {
    static func make() -> Any {
        // 私有类:先问它认不认这个类方法,系统拿掉它时走回退,不发出 unrecognized selector(抛 Objective-C 异常)。
        let selector = NSSelectorFromString("filterWithType:")
        if let type = NSClassFromString("CAFilter") as? NSObject.Type,
           type.responds(to: selector),
           let f = type.perform(selector, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject {
            f.setValue("blur", forKey: "name")
            f.setValue(0, forKey: "inputRadius")
            return f
        }
        return coreImage()
    }

    private static func coreImage() -> CIFilter {
        let f = CIFilter(name: "CIGaussianBlur")!
        f.name = "blur"
        f.setValue(0, forKey: kCIInputRadiusKey)
        return f
    }
}

/// 文档视图与裁剪容器:y 向下;鼠标按下 / 抬起交回列表判点哪一行。
@MainActor
final class FlippedView: NSView {
    enum MouseKind { case down, up }
    var onMouse: ((NSEvent, MouseKind) -> Void)?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// 迷你面板不激活 App,第一下点击不认就永远点不动(同 `LyricsMiniHostingView`);完整那扇照旧先点一下激活。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { window is LyricsMiniPanel }
    override func mouseDown(with event: NSEvent) {
        if let onMouse { onMouse(event, .down) } else { super.mouseDown(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if let onMouse { onMouse(event, .up) } else { super.mouseUp(with: event) }
    }
}

/// 宿主自己接鼠标时拿到列表视图的那根线(`LyricsLayerList.handle`)。
@MainActor
final class LyricsLayerListHandle {
    fileprivate(set) weak var view: LyricsLayerListView?
}

/// 一次后台建表的作废标记:主线程置位,后台每画一行前看一眼。
private final class BuildTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
