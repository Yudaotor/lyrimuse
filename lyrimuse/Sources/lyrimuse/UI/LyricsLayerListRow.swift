import AppKit
import LyrimuseCore
import QuartzCore

/// 图层列表里一个会填色的元素:一个逐字 token、逐词罗马音的一组读音,或长音强调逐字形错开时的一个字形。
///
///     container          上浮(position.y 加法动画)、长音强调的放大(transform)
///       ├ glow?          长音强调的辉光:正文色 + 糊开的剪影当遮罩,透明度随时间变
///       ├ fill           字形剪影当遮罩
///       │   └ gradient   已唱色 → 未唱色的软边渐变,平移 position.x = 填色
///       └ color?         彩色字形(emoji)原样画的 RGBA 图,不填色
///
/// 遮罩挂在 `fill` 上而不是 `container` 上:挂在外层会把辉光也裁成字形的样子。渐变比词宽得多(`gradientWidth`),
/// 软边从词左走到词右的整段路程里都盖得住字形(含四周的留白 `pad`)。
@MainActor
final class LyricsLayerElement {
    let container = CALayer()
    let fill = CALayer()
    let gradient = CAGradientLayer()
    let glow: CALayer?
    /// 元素框(行坐标、y 向下)。
    let frame: CGRect
    let fillStartMs: Int
    let fillDurationMs: Int
    /// nil = 不上浮(背景人声、读音、迷你「多行」、减弱动态效果)。
    let motion: LyricsLayerTiming.Motion?
    /// 放大绕着的点,元素自己的单位坐标(同 `KaraokeWordText.emphasisAnchor`)。
    let anchor: CGPoint
    private let gradientWidth: CGFloat
    /// 非当前行 / 当前行的渐变色:已唱端分别是文字颜色和当前行用的已唱色(迷你的「已唱颜色」,07 章决策 117)。
    private let restColors: [CGColor]
    private let activeColors: [CGColor]
    private var showsActiveColors = false
    /// 填色从右往左走:渐变反着排,软边中心按 1 − 进度摆。
    private let rightToLeft: Bool
    /// 剪影四周的留白(点),同 `LyricsLayerListText.Metrics.pad`。
    private let pad: CGFloat

    static let fillKey = "lyrimuse.layer-list.fill"
    static let liftKey = "lyrimuse.layer-list.lift"
    static let scaleKey = "lyrimuse.layer-list.scale"
    static let glowKey = "lyrimuse.layer-list.glow"

    init(_ plan: LyricsLayerRowPlan.Element, scale: CGFloat) {
        frame = plan.frame
        fillStartMs = plan.fillStartMs
        fillDurationMs = plan.fillDurationMs
        motion = plan.motion
        anchor = plan.anchor
        rightToLeft = plan.rightToLeft
        restColors = [plan.sung, plan.sung, plan.unsung, plan.unsung]
        activeColors = [plan.activeSung, plan.activeSung, plan.unsung, plan.unsung]
        let pad = plan.pad
        self.pad = pad
        gradientWidth = 3 * frame.width + 4 * pad
        let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull(),
                                             "opacity": NSNull(), "contents": NSNull(), "colors": NSNull()]
        container.actions = noActions
        container.anchorPoint = anchor
        container.bounds = CGRect(origin: .zero, size: frame.size)
        container.position = CGPoint(x: frame.minX + anchor.x * frame.width, y: frame.minY + anchor.y * frame.height)
        fill.actions = noActions
        fill.frame = container.bounds
        let mask = CALayer()
        mask.actions = noActions
        mask.frame = CGRect(x: -pad, y: -pad, width: frame.width + 2 * pad, height: frame.height + 2 * pad)
        mask.contents = plan.silhouette
        mask.contentsScale = scale
        fill.mask = mask
        gradient.actions = noActions
        gradient.anchorPoint = .zero
        gradient.startPoint = CGPoint(x: plan.rightToLeft ? 1 : 0, y: 0.5)
        gradient.endPoint = CGPoint(x: plan.rightToLeft ? 0 : 1, y: 0.5)
        let band = KaraokeFill.wordEdgeSoftenBand * Double(frame.width) / Double(gradientWidth)
        gradient.colors = restColors
        gradient.locations = [0, NSNumber(value: 0.5 - band), NSNumber(value: 0.5 + band), 1]
        gradient.bounds = CGRect(x: 0, y: 0, width: gradientWidth, height: frame.height + 2 * pad)
        fill.addSublayer(gradient)
        if LyricsWindowHDR.exceedsStandardRange(plan.activeSung) {
            for layer in [container, fill, gradient] { Self.allowExtendedRange(layer) }
        }
        if let glowImage = plan.glow {
            let g = CALayer()
            g.actions = noActions
            g.frame = mask.frame
            g.backgroundColor = plan.sung
            let glowMask = CALayer()
            glowMask.frame = g.bounds
            glowMask.contents = glowImage
            glowMask.contentsScale = scale
            g.mask = glowMask
            g.opacity = 0
            container.addSublayer(g)
            glow = g
        } else {
            glow = nil
        }
        container.addSublayer(fill)
        if let colorImage = plan.colorImage {
            let c = CALayer()
            c.actions = noActions
            c.frame = mask.frame
            c.contents = colorImage
            c.contentsScale = scale
            container.addSublayer(c)
        }
        if plan.hidden { container.opacity = 0 }
        setFill(center: LyricsLayerTiming.unsungCenter)
    }

    /// 颜色超过普通白时(「HDR 高亮」)这几层要声明扩展范围,不声明的话屏幕不提亮。
    private static func allowExtendedRange(_ layer: CALayer) {
        layer.wantsExtendedDynamicRangeContent = true
        if #available(macOS 26.0, *) { preferHighDynamicRange(layer) }
    }

    /// `CADynamicRange.high` 是 macOS 26 才有的弱链接常量,旧系统上它的地址是空的。读它的代码只能放在这个不内联的函数里:
    /// 内联进调用方后,release 优化会把这次读取提到 `#available` 判断之前,旧系统上一构建行就崩。见 07 章决策 192。
    @available(macOS 26.0, *)
    @inline(never)
    private static func preferHighDynamicRange(_ layer: CALayer) {
        layer.preferredDynamicRange = .high
        layer.contentsHeadroom = LyricsWindowHDR.gain
    }

    /// 软边中心在词宽里的位置 → 渐变层的 x:渐变正中那条过渡带对准中心。
    private func gradientX(center: Double) -> CGFloat {
        CGFloat(rightToLeft ? 1 - center : center) * frame.width - gradientWidth / 2
    }

    func setFill(center: Double) {
        gradient.position = CGPoint(x: gradientX(center: center), y: -pad)
    }

    /// 当前行换上 `activeColors`,其它行换回 `restColors`。
    func setActive(_ active: Bool) {
        guard active != showsActiveColors else { return }
        showsActiveColors = active
        gradient.colors = active ? activeColors : restColors
    }

    /// 画成某一刻的静态样子(停着、定格、非当前行):摘掉动画、直接落值。
    func setStatic(center: Double, pose: LyricsLayerTiming.Pose) {
        for key in [Self.fillKey] { gradient.removeAnimation(forKey: key) }
        for key in [Self.liftKey, Self.scaleKey] { container.removeAnimation(forKey: key) }
        glow?.removeAnimation(forKey: Self.glowKey)
        setFill(center: center)
        applyPose(pose)
    }

    private func applyPose(_ pose: LyricsLayerTiming.Pose) {
        container.position = CGPoint(x: frame.minX + anchor.x * frame.width,
                                     y: frame.minY + anchor.y * frame.height - CGFloat(pose.lift))
        container.transform = pose.scale == 1 ? CATransform3DIdentity
            : CATransform3DMakeScale(CGFloat(pose.scale), CGFloat(pose.scale), 1)
        glow?.opacity = Float(pose.glow)
    }

    /// 从此刻起按时间轴装动画。模型值先落到终态,动画开始前用 `.backwards` 撑住起始的样子、走完自然停在终态。
    func install(nowMs: Int, rate: Double, mediaNow: CFTimeInterval, frameRange: CAFrameRateRange) {
        let track = LyricsLayerTiming.fillTrack(startMs: fillStartMs, durationMs: fillDurationMs, nowMs: nowMs, rate: rate)
        let endPose = motion.map { $0.pose(atMs: $0.activeRangeMs.upperBound) } ?? .rest
        setStatic(center: LyricsLayerTiming.sungCenter, pose: endPose)
        if track.beginOffset + track.duration > 0 {
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = gradientX(center: LyricsLayerTiming.unsungCenter)
            a.toValue = gradientX(center: LyricsLayerTiming.sungCenter)
            a.beginTime = gradient.convertTime(mediaNow, from: nil) + track.beginOffset
            a.duration = track.duration
            a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            a.preferredFrameRateRange = frameRange
            gradient.add(a, forKey: Self.fillKey)
        }
        guard let motion, let poses = LyricsLayerTiming.poseTrack(motion, nowMs: nowMs, rate: rate) else { return }
        let begin = container.convertTime(mediaNow, from: nil) + poses.beginOffset
        let keyTimes = poses.keyTimes.map { NSNumber(value: $0) }
        let lift = CAKeyframeAnimation(keyPath: "position.y")
        lift.isAdditive = true
        lift.values = poses.poses.map { NSNumber(value: endPose.lift - $0.lift) }
        add(lift, keyTimes: keyTimes, begin: begin, duration: poses.duration, range: frameRange, to: container, key: Self.liftKey)
        guard motion.emphasis != nil else { return }
        let scale = CAKeyframeAnimation(keyPath: "transform")
        scale.values = poses.poses.map { NSValue(caTransform3D: CATransform3DMakeScale(CGFloat($0.scale), CGFloat($0.scale), 1)) }
        add(scale, keyTimes: keyTimes, begin: begin, duration: poses.duration, range: frameRange, to: container, key: Self.scaleKey)
        if let glow {
            let g = CAKeyframeAnimation(keyPath: "opacity")
            g.values = poses.poses.map { NSNumber(value: $0.glow) }
            add(g, keyTimes: keyTimes, begin: glow.convertTime(mediaNow, from: nil) + poses.beginOffset,
                duration: poses.duration, range: frameRange, to: glow, key: Self.glowKey)
        }
    }

    private func add(_ a: CAKeyframeAnimation, keyTimes: [NSNumber], begin: CFTimeInterval, duration: Double,
                     range: CAFrameRateRange, to layer: CALayer, key: String) {
        a.keyTimes = keyTimes
        a.calculationMode = .linear
        a.beginTime = begin
        a.duration = duration
        a.fillMode = .backwards
        a.preferredFrameRateRange = range
        layer.add(a, forKey: key)
    }
}

/// 画一行要用的字号、字体、颜色和开关;任何一项变了整张列表重建。
struct LyricsLayerRowStyle: Equatable, @unchecked Sendable {
    var fontSize: CGFloat
    var romaFontSize: CGFloat
    var translationFontSize: CGFloat
    var fontFamily: String
    var textColor: NSColor
    var secondaryColor: NSColor
    var showRomanization: Bool
    var showTranslation: Bool
    /// 迷你「多行」:没有对唱标记的行居中;不显示背景人声和末尾创作者。
    var centered: Bool
    /// 正在唱的字要不要上浮(迷你「多行」关)。
    var wordRise: Bool
    var reduceMotion: Bool
    var duetInsetUnit: CGFloat
    var scale: CGFloat
    /// 正文的粗细,读音 / 译文按 `OverlayFontWeight.lyricsWindow*Steps` 跟着细(完整、迷你各有一颗「粗细」)。
    var weight: OverlayFontWeight = .bold
    /// 当前行唱过那一端的颜色(「已唱颜色」),nil = 跟 `textColor`。
    var fillColor: NSColor? = nil
    /// 完整尺寸「对齐方式」选了左 / 中 / 右:所有行、间奏点、末尾创作者一律按它排,不给对唱留白;nil = 自动。
    var forcedSide: LyricDuet.Side? = nil
    /// 「HDR 高亮」:当前行已唱那一端提亮到普通白以上(`LyricsWindowHDR`)。只有完整尺寸开,迷你和网页歌词恒为 false。
    var hdrHighlight = false
    /// 逐词读音标在字的上方还是下方(「注音位置」)。整行读音不受影响。
    var readingPosition: PerWordReadingPosition = .standard
    /// 完整尺寸的读音 / 译文间距(`LyricsWindowListTuning`)。只放排版那几项(`layoutOnly`):这份进重建键,景深滑杆不该触发重建。
    var layout: LyricsWindowListTuning = .standard
    /// 完整尺寸读音行、译文行各自的字体、粗细、颜色(`LyricsWindowSubLineStyle`);跟随的颜色是 `secondaryColor`,
    /// 逐词读音跟随时是正文色 × `perWordFollowOpacity`。迷你「多行」和灵动岛恒为 `.follow`。
    var subLines: LyricsWindowSubLines = .follow
    /// 只有灵动岛把当前句前后的正文缩到副行字号。
    var previewMetrics: NotchTextMetrics? = nil

    /// 不分声部的那几样(间奏点、末尾创作者)靠哪一侧。
    var listSide: LyricDuet.Side { forcedSide ?? (centered ? .center : .leading) }

    /// 背景人声的字号(正文的倍数)和整行透明度,同 SwiftUI 版 `LyricsLineRow`。
    static let backgroundScale: CGFloat = 0.61
    static let backgroundOpacity: Float = 0.6
    /// 行内各块(正文、背景人声、读音、译文)之间的间距,同 SwiftUI 版 VStack 的 spacing。读音、译文顶上那一段
    /// 按「读音间距」「译文间距」算(`LyricsWindowListTuning`,默认时就是这个数,译文再多 0.12 倍字号)。
    static let blockSpacing: CGFloat = LyricsWindowListTuning.blockSpacing
    /// 逐字折行后各行之间的行距,同 SwiftUI 版 `WrapLayout` 的 verticalSpacing。
    static let wrapRowSpacing: CGFloat = 2

    var rises: Bool { wordRise && !reduceMotion }

    /// 上浮高度,收到整数个设备像素(同 `KaraokeWordText.riseAmplitude`)。
    var riseAmplitude: Double {
        let s = max(1, Double(scale))
        return (Double(fontSize) * KaraokeLift.amplitudeEm * s).rounded() / s
    }

    @MainActor
    func font(_ size: CGFloat, _ weight: OverlayFontWeight) -> NSFont {
        NSFont.overlayFont(familyName: fontFamily, size: size, weight: weight)
    }
}

/// 建表要用的字体、颜色和文案,在主线程按这扇窗此刻的外观解析成定值(颜色里有跟着外观变的),交给后台排版画字。
struct LyricsLayerRowInk: @unchecked Sendable {
    let main: NSFont
    let background: NSFont
    let roma: NSFont
    let translation: NSFont
    let footerNames: NSFont
    let text: CGColor
    /// 整行读音、译文的颜色。
    let romanization: CGColor
    let translationColor: CGColor
    /// 逐词读音指定的颜色;nil = 正文色 × `LyricsWindowSubLineStyle.perWordFollowOpacity`。
    let perWordRomanization: CGColor?
    /// 当前行逐字填色的已唱色:迷你的「已唱颜色」,没设时就是 `text`。
    let activeText: CGColor
    /// 末尾创作者行的标签(「创作者：」)和名单分隔号,按界面语言取。
    let footerLabel: String
    let footerSeparator: String

    @MainActor
    init(style: LyricsLayerRowStyle, appearance: NSAppearance) {
        main = style.font(style.fontSize, style.weight)
        background = style.font(style.fontSize * LyricsLayerRowStyle.backgroundScale, style.weight)
        let romaStyle = style.subLines.romanization, translationStyle = style.subLines.translation
        roma = NSFont.overlayFont(familyName: romaStyle.resolvedFontFamily(main: style.fontFamily), size: style.romaFontSize,
                                  weight: romaStyle.resolvedWeight(main: style.weight, line: .romanization))
        translation = NSFont.overlayFont(familyName: translationStyle.resolvedFontFamily(main: style.fontFamily),
                                         size: style.translationFontSize,
                                         weight: translationStyle.resolvedWeight(main: style.weight, line: .translation))
        footerNames = style.font(style.fontSize, .regular)
        let active = style.fillColor ?? style.textColor
        var text = style.textColor.cgColor, secondary = style.secondaryColor.cgColor, activeText = active.cgColor
        appearance.performAsCurrentDrawingAppearance {
            text = style.textColor.cgColor
            secondary = style.secondaryColor.cgColor
            activeText = active.cgColor
        }
        self.text = text
        romanization = romaStyle.fixedColor?.nsColor.cgColor ?? secondary
        translationColor = translationStyle.fixedColor?.nsColor.cgColor ?? secondary
        perWordRomanization = romaStyle.fixedColor?.nsColor.cgColor
        self.activeText = style.hdrHighlight ? LyricsWindowHDR.boosted(activeText) : activeText
        footerLabel = L10n.t("创作者：")
        footerSeparator = L10n.t("、")
    }
}

/// 一行排好版、画好图的样子:哪个线程都能算(整首歌在后台一起算,画字是建表最贵的一步),主线程照着它建图层
/// (`LyricsLayerRow.init`)。
struct LyricsLayerRowPlan: @unchecked Sendable {
    enum Kind: Equatable, Sendable {
        case line(Int)
        case footer
        case credit
    }

    struct Element {
        var frame: CGRect
        var silhouette: CGImage?
        var glow: CGImage?
        var sung: CGColor
        var unsung: CGColor
        /// 当前行用的已唱色(迷你的「已唱颜色」);没设时跟 `sung` 一样。
        var activeSung: CGColor
        var fillStartMs: Int
        var fillDurationMs: Int
        var motion: LyricsLayerTiming.Motion?
        var anchor: CGPoint
        /// 逐词读音里没有读音的那一组:占位、不显示。
        var hidden: Bool
        /// 从右往左的词:填色从词的右端往左走(见 `LyricTextDirection`)。
        var rightToLeft = false
        /// `silhouette` 四周比 `frame` 多出的留白(点)。
        var pad: CGFloat = LyricsLayerListText.pad
        /// 彩色字形(emoji)原样画的 RGBA 图,框同剪影;这时剪影里不含它们。遮罩画不出颜色,
        /// 不分开画的话 emoji 成了一块单色剪影(同整句段落 `Picture.tint` 为 nil 的那条路)。
        var colorImage: CGImage?
    }

    /// 整段画成一张图的(没有逐字时间轴的正文、整行读音、译文、创作者行),框含四周裁到墨迹外的留白。
    struct Picture {
        var frame: CGRect
        var image: CGImage
        /// 非 nil:`image` 是单通道遮罩,图层涂这个颜色;nil:`image` 自带颜色(含彩色字形的那几段)。
        var tint: CGColor?
    }

    var kind: Kind
    var size: CGSize
    /// 正文的逐字元素(含逐词读音、长音强调的字形)。
    var elements: [Element]
    /// 背景人声的逐字元素,整组挂在一个半透明的容器里。
    var background: [Element]
    var pictures: [Picture]
    var textFrame: CGRect
    var accessibilityText: String
    /// 点这一行打开的网页(末尾的署名)。
    var link: URL? = nil
    /// 这一项里每一行字(折行后各算一行,含读音、译文)的上下沿,从上往下。只量不画的那一份也有。
    var textLines: [ClosedRange<CGFloat>] = []
    /// 正文按对齐边缩放，另起一行的译文和读音保持原字号。
    var preview: (anchor: CGPoint, pictures: Range<Int>)?

    /// 行内坐标。只预排两种高度，换句无需重新量字、换行或者生成逐字遮罩。
    struct Layout {
        var height: CGFloat
        var lines: [ClosedRange<CGFloat>]
        var lift: CGFloat = 0
    }

    func layouts(_ metrics: NotchTextMetrics) -> (full: Layout, compact: Layout) {
        let natural = Layout(height: size.height, lines: textLines)
        guard let preview else { return (natural, natural) }
        let frame = textFrame
        let anchor = preview.anchor.y
        // 单行与收起时对齐。折行和逐词注音保留实际所需的额外高度。
        let extra = max(0, frame.height - metrics.mainHeight)
        func layout(slot: CGFloat, scale: CGFloat) -> Layout {
            let body = slot + ceil(extra * scale)
            let height = size.height - frame.height + body
            let lift = (anchor - frame.minY) * (1 - scale) + (frame.height * scale - body) / 2
            func project(_ y: CGFloat) -> CGFloat {
                let point = (frame.minY...frame.maxY).contains(y) ? anchor + (y - anchor) * scale : y
                return min(height, max(0, point - lift))
            }
            let lines = textLines.map { project($0.lowerBound)...project($0.upperBound) }
            return Layout(height: height, lines: lines, lift: lift)
        }
        return (layout(slot: metrics.lyricMainHeight, scale: 1),
                layout(slot: metrics.lyricPreviewHeight, scale: metrics.previewScale))
    }
}

/// 列表里的一项:一句歌词、末尾的创作者行。间奏「•••」不是这个类型(它是 `GapDotsNSView`,见 `LyricsLayerListView`)。
@MainActor
final class LyricsLayerRow {
    typealias Kind = LyricsLayerRowPlan.Kind

    let kind: Kind
    /// 整行容器(文档坐标、y 向下):景深(透明度 + 模糊)、换句错开都挂在它身上。
    let layer = CALayer()
    let previewLayer: CALayer?
    let size: CGSize
    /// 正文的逐字元素(含逐词罗马音、长音强调的字形)和背景人声的逐字元素。没有逐字时间轴的行为空。
    let elements: [LyricsLayerElement]
    /// 正文那几行字实际占的框(行坐标),鼠标悬停 / 点按只认整行宽,这个只给无障碍用。
    let textFrame: CGRect
    let accessibilityText: String
    /// 整段画成图的那几块字合起来占的框(行坐标),署名行按它判点没点中。
    let inkFrame: CGRect
    var isCredit: Bool { kind == .credit }

    init(_ plan: LyricsLayerRowPlan, scale: CGFloat) {
        kind = plan.kind
        size = plan.size
        textFrame = plan.textFrame
        accessibilityText = plan.accessibilityText
        inkFrame = plan.pictures.reduce(CGRect.null) { $0.union($1.frame) }
        layer.anchorPoint = .zero
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "filters": NSNull(),
                         "sublayers": NSNull(), "transform": NSNull()]
        layer.masksToBounds = false
        if let preview = plan.preview {
            let group = CALayer()
            group.bounds = layer.bounds
            group.anchorPoint = CGPoint(x: preview.anchor.x / size.width, y: preview.anchor.y / size.height)
            group.position = preview.anchor
            group.actions = ["transform": NSNull()]
            layer.addSublayer(group)
            previewLayer = group
        } else {
            previewLayer = nil
        }
        for (index, p) in plan.pictures.enumerated() {
            let l = CALayer()
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "backgroundColor": NSNull()]
            l.frame = p.frame
            if let tint = p.tint {
                let mask = CALayer()
                mask.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
                mask.frame = l.bounds
                mask.contents = p.image
                mask.contentsScale = scale
                l.backgroundColor = tint
                l.mask = mask
            } else {
                l.contents = p.image
                l.contentsScale = scale
            }
            let parent = plan.preview?.pictures.contains(index) == true ? previewLayer : nil
            (parent ?? layer).addSublayer(l)
        }
        let main = plan.elements.map { LyricsLayerElement($0, scale: scale) }
        let background = plan.background.map { LyricsLayerElement($0, scale: scale) }
        if !background.isEmpty {
            let holder = CALayer()
            holder.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
            holder.anchorPoint = .zero
            holder.position = .zero
            holder.opacity = LyricsLayerRowStyle.backgroundOpacity
            for e in background { holder.addSublayer(e.container) }
            layer.addSublayer(holder)
        }
        for e in main { (previewLayer ?? layer).addSublayer(e.container) }
        elements = main + background
    }

    // MARK: - 逐字状态

    /// 非当前行:整行定格全填色;唱过的行字停在上浮的高度(`pose.raised`,07 章决策 83)。这里读到的入参
    /// 必须全在 `LyricsLayerRestPose` 里:列表按它判这一行要不要重套,多读一样别的,那一样变了不会重套。
    func showRest(_ pose: LyricsLayerRestPose) {
        let lifted = LyricsLayerTiming.Pose(lift: pose.lift, scale: 1, glow: 0)
        for e in elements {
            e.setActive(false)
            e.setStatic(center: LyricsLayerTiming.sungCenter, pose: pose.raised && e.motion != nil ? lifted : .rest)
        }
    }

    /// 当前行停着(暂停、窗口看不见):画成 `atMs` 那一刻的样子。
    func showFrozen(atMs ms: Int) {
        for e in elements {
            e.setActive(true)
            e.setStatic(center: LyricsLayerTiming.fillCenter(startMs: e.fillStartMs, durationMs: e.fillDurationMs, atMs: ms),
                        pose: e.motion?.pose(atMs: Double(ms)) ?? .rest)
        }
    }

    /// 当前行整行已定格(所有词填满、浮到顶):直接画终态,不依赖任何时间基准(07 章「定格即钉死」)。
    func showSettled(style: LyricsLayerRowStyle) {
        let lifted = LyricsLayerTiming.Pose(lift: style.riseAmplitude, scale: 1, glow: 0)
        for e in elements {
            e.setActive(true)
            e.setStatic(center: LyricsLayerTiming.sungCenter, pose: e.motion != nil ? lifted : .rest)
        }
    }

    /// 当前行在播:从此刻起按时间轴装动画。
    func play(nowMs: Int, rate: Double, mediaNow: CFTimeInterval, frameRange: CAFrameRateRange) {
        for e in elements {
            e.setActive(true)
            e.install(nowMs: nowMs, rate: rate, mediaNow: mediaNow, frameRange: frameRange)
        }
    }
}

// MARK: - 排版与画字

extension LyricsLayerRowPlan {
    /// 一句歌词排成一行。`width` 是这一列的宽(对唱留白在里面扣)。`silhouettes` 为 nil 时只量高度、不画字:
    /// 返回的 `size` 跟画的那一份一样,元素和图都是空的(长内容先量后画,`LyricsLayerListView.startBuild`)。
    static func line(index: Int, line: SyncedLyricLine, width: CGFloat, style: LyricsLayerRowStyle,
                     ink: LyricsLayerRowInk, silhouettes: LyricsLayerListText.Silhouettes?) -> LyricsLayerRowPlan {
        let draws = silhouettes != nil
        let side = style.forcedSide ?? line.side ?? (style.centered ? .center : .leading)
        let insets = duetInsets(style.forcedSide == nil ? line.side : nil, unit: style.duetInsetUnit)
        let blockX = insets.leading
        let blockW = max(1, width - insets.leading - insets.trailing)
        var elements: [Element] = []
        var background: [Element] = []
        var pictures: [Picture] = []
        var y: CGFloat = 0
        var textLines: [ClosedRange<CGFloat>] = []
        /// 一段字从 `y` 起占的几行:段高按这个字体的行高分。
        func addLines(height: CGFloat, font: NSFont) {
            let count = max(1, Int((height / max(1, font.ascender - font.descender + font.leading)).rounded()))
            let each = height / CGFloat(count)
            textLines += (0..<count).map { y + CGFloat($0) * each ... y + CGFloat($0 + 1) * each }
        }
        var textFrame = CGRect.zero
        let perWordRoma = style.showRomanization && line.wordGroups?.isEmpty == false && line.words != nil
        // 整行读音跟「注音位置」:上方时顺序是读音、正文、背景人声的读音、背景人声、译文,下方时读音排在正文(和背景人声)下面。
        let readingsAbove = style.readingPosition == .above
        let romaPara = style.showRomanization && !perWordRoma
            ? line.romanization.flatMap { $0.isEmpty ? nil : paragraph($0, font: ink.roma, color: ink.romanization, translation: false,
                                                                       width: blockW, side: side, scale: style.scale, draws: draws) }
            : nil
        if readingsAbove, let para = romaPara {
            pictures += placed(para, x: blockX, y: y)
            addLines(height: para.text.height, font: ink.roma)
            y += para.text.height + (style.previewMetrics == nil ? style.layout.romanizationGap(style.fontSize) : NotchLyricRowMetrics.lineSpacing)
        }
        let mainStart = pictures.count
        if let words = line.words, !words.isEmpty {
            let block = wordBlock(words: words, groups: perWordRoma ? line.wordGroups : nil, font: ink.main,
                                  romaFont: ink.roma, romaColor: ink.perWordRomanization, color: ink.text, activeColor: ink.activeText,
                                  rises: style.rises,
                                  origin: CGPoint(x: blockX, y: y), width: blockW, side: side, style: style,
                                  silhouettes: silhouettes)
            elements += block.elements
            textFrame = CGRect(x: blockX, y: y, width: blockW, height: block.height)
            textLines += block.lines
            y += block.height
        } else if let para = paragraph(line.plainText ?? line.mainText ?? "", font: ink.main, color: ink.text,
                                       translation: false, width: blockW, side: side, scale: style.scale, draws: draws) {
            pictures += placed(para, x: blockX, y: y)
            textFrame = CGRect(x: blockX, y: y, width: blockW, height: para.text.height)
            addLines(height: para.text.height, font: ink.main)
            y += para.text.height
        }
        let mainPictures = mainStart..<pictures.count
        let backgroundShown = style.wordRise ? SyncedLyricLine.backgroundDisplayWords(line.backgroundWords) : nil
        // 背景人声的读音跟背景人声一样淡(同 SwiftUI 版 `LyricsLineRow`),排在背景人声上面或主句读音下面。
        let backgroundRomaPara = style.showRomanization && backgroundShown != nil
            ? line.backgroundRomanization.flatMap {
                $0.isEmpty ? nil : paragraph($0, font: ink.roma,
                                             color: ink.romanization.copy(alpha: ink.romanization.alpha
                                                                          * CGFloat(LyricsLayerRowStyle.backgroundOpacity))
                                                 ?? ink.romanization,
                                             translation: false, width: blockW, side: side, scale: style.scale, draws: draws)
            }
            : nil
        if readingsAbove, let para = backgroundRomaPara {
            y += LyricsLayerRowStyle.blockSpacing
            pictures += placed(para, x: blockX, y: y)
            addLines(height: para.text.height, font: ink.roma)
            y += para.text.height
        }
        if let bg = backgroundShown, line.words == nil {
            // 整行形态(「卡拉OK效果」关着):背景人声整句静态画,同正文那一行;淡的那一层直接压进颜色。
            y += LyricsLayerRowStyle.blockSpacing
            let faded = ink.text.copy(alpha: ink.text.alpha * CGFloat(LyricsLayerRowStyle.backgroundOpacity)) ?? ink.text
            if let para = paragraph(bg.map(\.text).joined(), font: ink.background, color: faded, translation: false,
                                    width: blockW, side: side, scale: style.scale, draws: draws) {
                pictures += placed(para, x: blockX, y: y)
                addLines(height: para.text.height, font: ink.background)
                y += para.text.height
            }
        } else if let bg = backgroundShown {
            y += LyricsLayerRowStyle.blockSpacing
            let block = wordBlock(words: bg, groups: nil, font: ink.background, romaFont: ink.roma, romaColor: nil, color: ink.text,
                                  activeColor: ink.text, rises: false, origin: CGPoint(x: blockX, y: y), width: blockW, side: side, style: style,
                                  silhouettes: silhouettes)
            background = block.elements
            textLines += block.lines
            y += block.height
        }
        if !readingsAbove, let para = romaPara {
            if style.previewMetrics == nil { y += style.layout.romanizationGap(style.fontSize) }
            else { y += NotchLyricRowMetrics.lineSpacing }
            pictures += placed(para, x: blockX, y: y)
            addLines(height: para.text.height, font: ink.roma)
            y += para.text.height
        }
        if !readingsAbove, let para = backgroundRomaPara {
            y += LyricsLayerRowStyle.blockSpacing
            pictures += placed(para, x: blockX, y: y)
            addLines(height: para.text.height, font: ink.roma)
            y += para.text.height
        }
        if style.showTranslation, let tr = line.translation, !tr.isEmpty,
           let para = paragraph(tr, font: ink.translation, color: ink.translationColor, translation: true, width: blockW,
                                side: side, scale: style.scale, draws: draws) {
            if style.previewMetrics == nil { y += style.layout.translationGap(style.fontSize) }
            else { y += NotchLyricRowMetrics.lineSpacing }
            pictures += placed(para, x: blockX, y: y)
            addLines(height: para.text.height, font: ink.translation)
            y += para.text.height
        }
        var plan = LyricsLayerRowPlan(kind: .line(index), size: CGSize(width: width, height: max(1, y)), elements: elements,
                                      background: background, pictures: pictures, textFrame: textFrame,
                                      accessibilityText: accessibilityText(line), textLines: textLines)
        if style.previewMetrics != nil, !textFrame.isEmpty {
            let x = switch side {
            case .leading: textFrame.minX
            case .center: textFrame.midX
            case .trailing: textFrame.maxX
            }
            let anchorY = textFrame.minY > 0 ? textFrame.minY : (textFrame.maxY < y ? textFrame.maxY : textFrame.midY)
            plan.preview = (CGPoint(x: x, y: anchorY), mainPictures)
        }
        return plan
    }

    /// 读屏念的那一行字。
    static func accessibilityText(_ line: SyncedLyricLine) -> String { line.plainText ?? line.mainText ?? "" }

    /// 末尾「创作者：甲、乙」:标签加粗、名单常规字重,字号和颜色跟正文一样(07 章「列表末尾的创作者」)。
    static func footer(names: [String], width: CGFloat, style: LyricsLayerRowStyle, ink: LyricsLayerRowInk) -> LyricsLayerRowPlan? {
        guard !names.isEmpty else { return nil }
        let list = names.joined(separator: ink.footerSeparator)
        let color = NSColor(cgColor: ink.text) ?? .white
        let text = NSMutableAttributedString(
            string: ink.footerLabel,
            attributes: LyricTypesetting.attributes([.font: ink.main, .foregroundColor: color], for: list, translation: false))
        text.append(NSAttributedString(
            string: list,
            attributes: LyricTypesetting.attributes([.font: ink.footerNames, .foregroundColor: color], for: list, translation: false)))
        let masked = !LyricsLayerListText.hasColorGlyphs(text)
        guard let para = LyricsLayerListText.paragraph(text, width: width, alignment: textAlignment(style.listSide),
                                                       mask: masked, scale: style.scale)
        else { return nil }
        return LyricsLayerRowPlan(kind: .footer, size: CGSize(width: width, height: para.height), elements: [], background: [],
                                  pictures: placed((para, masked ? ink.text : nil), x: 0, y: 0),
                                  textFrame: CGRect(x: 0, y: 0, width: width, height: para.height),
                                  accessibilityText: ink.footerLabel + list)
    }

    /// 末尾的署名:「Lyrics from Unison」「Submitted by 提交者」各一行,字号约为正文的四成五,带链接的画下划线、整行字都能点。
    static func credit(_ credit: LyricsCredit, width: CGFloat, style: LyricsLayerRowStyle, ink: LyricsLayerRowInk) -> [LyricsLayerRowPlan] {
        credit.rows.compactMap { row in
            let font = NSFontManager.shared.convert(ink.footerNames, toSize: max(11, style.fontSize * 0.45))
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: ink.text) ?? .white]
            if row.url != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            let text = NSAttributedString(string: row.text, attributes: attributes)
            let masked = !LyricsLayerListText.hasColorGlyphs(text)
            guard let para = LyricsLayerListText.paragraph(text, width: width, alignment: textAlignment(style.listSide),
                                                           mask: masked, scale: style.scale)
            else { return nil }
            return LyricsLayerRowPlan(kind: .credit, size: CGSize(width: width, height: para.height), elements: [], background: [],
                                      pictures: placed((para, masked ? ink.text : nil), x: 0, y: 0),
                                      textFrame: CGRect(x: 0, y: 0, width: width, height: para.height),
                                      accessibilityText: row.text, link: row.url)
        }
    }

    /// 这几行用到的位图一共多少字节(同一张图只算一次),给建表的调试日志用。
    static func bitmapBytes(_ plans: [LyricsLayerRowPlan]) -> Int {
        var seen = Set<ObjectIdentifier>()
        var total = 0
        func add(_ image: CGImage?) {
            guard let image, seen.insert(ObjectIdentifier(image)).inserted else { return }
            total += image.bytesPerRow * image.height
        }
        for plan in plans {
            for e in plan.elements + plan.background {
                add(e.silhouette)
                add(e.glow)
                add(e.colorImage)
            }
            for p in plan.pictures { add(p.image) }
        }
        return total
    }

    private static func duetInsets(_ side: LyricDuet.Side?, unit: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        guard let side else { return (0, 0) }
        switch side {
        case .leading: return (0, unit)
        case .trailing: return (unit, 0)
        case .center: return (unit, unit)
        }
    }

    private static func rowAlignment(_ side: LyricDuet.Side) -> WrapLayoutMath.RowAlignment {
        switch side {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    private static func textAlignment(_ side: LyricDuet.Side) -> NSTextAlignment {
        switch side {
        case .leading: return .left
        case .trailing: return .right
        case .center: return .center
        }
    }

    /// 一种颜色的一段字:画成遮罩、`tint` 是那个颜色;含彩色字形时画成 RGBA、`tint` 为 nil。
    private static func paragraph(_ text: String, font: NSFont, color: CGColor, translation: Bool, width: CGFloat,
                                  side: LyricDuet.Side, scale: CGFloat, draws: Bool) -> (text: LyricsLayerListText.Paragraph, tint: CGColor?)? {
        guard !text.isEmpty else { return nil }
        let attrs = LyricTypesetting.attributes([.font: font, .foregroundColor: NSColor(cgColor: color) ?? .white],
                                                for: text, translation: translation)
        let string = NSAttributedString(string: text, attributes: attrs)
        let masked = !draws || !LyricsLayerListText.hasColorGlyphs(string)
        guard let para = LyricsLayerListText.paragraph(string, width: width, alignment: textAlignment(side), mask: masked,
                                                       scale: scale, draws: draws) else { return nil }
        return (para, masked ? color : nil)
    }

    /// 文字框左上角放在 (x, y) 时这段字的图;整段是空白时没有图。
    private static func placed(_ p: (text: LyricsLayerListText.Paragraph, tint: CGColor?), x: CGFloat, y: CGFloat) -> [Picture] {
        guard let image = p.text.image else { return [] }
        return [Picture(frame: p.text.frame.offsetBy(dx: x, dy: y), image: image, tint: p.tint)]
    }

    /// 逐字的那一块(正文或背景人声):按宽度折行(`WrapLayoutMath`,同 SwiftUI 版 `WrapLayout`)、每个 token 一个元素。
    /// 开了逐词罗马音时折行单位是一组(字 + 读音一列),列宽取字和读音里更宽的那个;读音在字的上方还是下方按
    /// `style.readingPosition`,列高两档一样。读音标在上方时跟着这一组一起上浮,跟字的间距不变(10 章决策 78)。
    /// `silhouettes` 为 nil 时只量高度,元素为空。
    private static func wordBlock(words: [SyncedLyricWord], groups: [SyncedLyricWordGroup]?, font: NSFont, romaFont: NSFont,
                                  romaColor fixedRomaColor: CGColor?, color: CGColor, activeColor: CGColor, rises: Bool, origin: CGPoint, width: CGFloat,
                                  side: LyricDuet.Side, style: LyricsLayerRowStyle,
                                  silhouettes: LyricsLayerListText.Silhouettes?)
        -> (elements: [Element], height: CGFloat, lines: [ClosedRange<CGFloat>]) {
        let dim = CGFloat(WordKaraokeGradient.windowDimOpacity)
        // 逐词读音离正文多远:按「读音间距」比默认多出的那一截挪(默认 0,紧贴正文)。
        let romaOffset = groups?.isEmpty == false ? style.layout.perWordRomanizationOffset(style.fontSize) : 0
        let unsung = color.copy(alpha: color.alpha * dim) ?? color
        let romaColor = fixedRomaColor
            ?? color.copy(alpha: color.alpha * CGFloat(LyricsWindowSubLineStyle.perWordFollowOpacity)) ?? color
        let romaUnsung = romaColor.copy(alpha: romaColor.alpha * dim) ?? romaColor
        let spans: [LyricsWordEmphasis.Span?] = rises && groups == nil
            ? LyricsWordEmphasis.spans(for: words) : Array(repeating: nil, count: words.count)
        let slots = LyricsWordEmphasis.glyphSlots(for: words, spans: spans)
        let rightToLeft = LyricTextDirection.isRightToLeft(words.map(\.text).joined())
        let wordMetrics = words.map { LyricsLayerListText.metrics($0.text, font: font, lineRightToLeft: rightToLeft) }
        let anchors = emphasisAnchors(words: words, spans: spans, metrics: wordMetrics)
        // 每个折行单位:一组(带读音)或一个 token
        let groupAscent = wordMetrics.map(\.ascent).max() ?? 0
        struct Unit { var tokens: [Int]; var roma: (text: String, metrics: LyricsLayerListText.Metrics, startMs: Int, durationMs: Int, visible: Bool)?; var size: CGSize; var mainHeight: CGFloat }
        var units: [Unit] = []
        var readingBand: CGFloat = 0
        if let groups, !groups.isEmpty {
            var cursor = 0
            for g in groups {
                let ids = Array(cursor..<min(words.count, cursor + g.words.count))
                cursor += g.words.count
                let mainW = ids.reduce(CGFloat(0)) { $0 + wordMetrics[$1].width }
                let mainH = ids.map { wordMetrics[$0].height }.max() ?? 0
                let text = g.romanization ?? " "
                let rm = LyricsLayerListText.metrics(text, font: romaFont)
                let tail = OverlayRowLayout.trailingWhitespace(of: g.words)
                let columnW = OverlayRowLayout.columnWidth(
                    main: mainW, roma: rm.width + 4,
                    trailingSpace: tail.isEmpty ? 0 : MenuBarMarqueeRenderer.measure(tail, font: font))
                units.append(Unit(tokens: ids,
                                  roma: (text, rm, g.startMs, max(1, g.endMs - g.startMs), g.romanization != nil),
                                  size: CGSize(width: columnW, height: mainH + romaOffset + rm.height), mainHeight: mainH))
            }
            // 各列等高:字那一格取整句最高的。组末尾的空格落在拉丁字体上,这一组的行框比纯谚文的组高;各列高矮不一的话,
            // 折行按行高把每列居中,读音就跟着一高一低,对不成一条线。字那一格放得下整句最高的上沿加最深的下沿,
            // 各字的基线对齐到 `groupAscent`。
            let groupBelow = wordMetrics.map { $0.height - $0.ascent }.max() ?? 0
            let mainTallest = max(units.map(\.mainHeight).max() ?? 0, groupAscent + groupBelow)
            let romaTallest = units.map { $0.size.height - $0.mainHeight }.max() ?? 0
            readingBand = romaTallest - romaOffset
            for k in units.indices {
                units[k].mainHeight = mainTallest
                units[k].size.height = mainTallest + romaTallest
            }
        } else {
            units = words.indices.map { i in
                Unit(tokens: [i], roma: nil, size: CGSize(width: wordMetrics[i].width, height: wordMetrics[i].height),
                     mainHeight: wordMetrics[i].height)
            }
        }
        let breakBefore = groups?.isEmpty == false ? nil : WrapLayoutMath.breakOpportunities(texts: words.map(\.text))
        let sizes = units.map(\.size)
        // 逐字排时同一折行各词按基线对齐(带读音时各列已等高、各字对齐到 `groupAscent`)。
        let ascents: [CGFloat]? = groups?.isEmpty == false ? nil : words.indices.map { wordMetrics[$0].ascent }
        var rows = WrapLayoutMath.rows(sizes: sizes, maxWidth: width, horizontalSpacing: 0, breakBefore: breakBefore)
        if let ascents { rows = WrapLayoutMath.baselineRows(rows, sizes: sizes, ascents: ascents) }
        let height = WrapLayoutMath.totalSize(rows: rows, maxWidth: width, verticalSpacing: LyricsLayerRowStyle.wrapRowSpacing).height
        var lineTop = origin.y
        let lines = rows.map { row -> ClosedRange<CGFloat> in
            defer { lineTop += row.height + LyricsLayerRowStyle.wrapRowSpacing }
            return lineTop...(lineTop + row.height)
        }
        guard let silhouettes else { return ([], height, lines) }
        let placements = WrapLayoutMath.placements(rows: rows, sizes: sizes,
                                                   bounds: CGRect(x: origin.x, y: origin.y, width: width, height: .greatestFiniteMagnitude),
                                                   horizontalSpacing: 0, verticalSpacing: LyricsLayerRowStyle.wrapRowSpacing,
                                                   rowAlignment: rowAlignment(side), ascents: ascents)
        // 从右往左的行:每一折行里的词在这一行占的范围内左右镜像,行的对齐不变、行内词序反过来。按折行分组,
        // 不按 y 分组(`WrapLayoutMath.RowMirror`)。
        let mirror = rightToLeft ? WrapLayoutMath.RowMirror(rows: rows, placements: placements) : nil
        // 一行最后那个词的尾空格镜像后落在这一行的左端,整行再往左挪掉它,行沿跟从左往右时一样齐。
        func trailingSpace(row: Int) -> CGFloat {
            guard groups?.isEmpty != false, let i = mirror?.lastItem(row: row), i < words.count else { return 0 }
            let tail = String(words[i].text.dropFirst(LyricTextDirection.trimmingTrailingWhitespace(words[i].text).count))
            return tail.isEmpty ? 0 : MenuBarMarqueeRenderer.measure(tail, font: font)
        }
        func mirrored(_ f: CGRect, row: Int) -> CGRect {
            guard let mirror else { return f }
            return CGRect(x: mirror.mirroredMinX(f.minX, width: f.width, row: row, shift: trailingSpace(row: row)), y: f.minY,
                          width: f.width, height: f.height)
        }
        var elements: [Element] = []
        for p in placements {
            let unit = units[p.index]
            let row = mirror?.rowOf[p.index] ?? 0
            // 这一单位里字的基线离单位顶多远:逐字时是这个词自己的上沿(折行已按基线摆好),带读音时是整句最高的上沿。
            let unitAscent = groups?.isEmpty == false ? groupAscent : wordMetrics[unit.tokens[0]].ascent
            // 字那一格、读音各自离单位顶多远;没有读音的单位字格就在顶上。
            let column = unit.roma.map {
                style.readingPosition.offsets(mainHeight: unit.mainHeight, readingHeight: $0.metrics.height, gap: romaOffset,
                                              readingBand: readingBand)
            } ?? (main: 0, reading: 0)
            var x = p.origin.x
            for i in unit.tokens {
                let m = wordMetrics[i]
                // 从右往左的行,元素只盖字本身(不含尾空格)、排在这一格左段,镜像后尾空格落在字的左边。
                var word = words[i]
                var inkMetrics = m
                if rightToLeft {
                    let body = LyricTextDirection.trimmingTrailingWhitespace(word.text)
                    if !body.isEmpty, body.count < word.text.count {
                        word = SyncedLyricWord(text: body, startMs: word.startMs, durationMs: word.durationMs)
                        inkMetrics = LyricsLayerListText.metrics(body, font: font, lineRightToLeft: rightToLeft)
                    }
                }
                let frame = mirrored(CGRect(x: x, y: p.origin.y + column.main + unitAscent - inkMetrics.ascent,
                                            width: inkMetrics.width, height: inkMetrics.height),
                                     row: row)
                elements += tokenElements(word, metrics: inkMetrics, frame: frame, font: font, sung: color, unsung: unsung,
                                          activeSung: activeColor, rises: rises, emphasis: spans[i], slot: slots[i], anchor: anchors[i], style: style,
                                          lineRightToLeft: rightToLeft, silhouettes: silhouettes).map { e in
                    var e = e
                    e.rightToLeft = rightToLeft
                    if rightToLeft { e.anchor.x = 1 - e.anchor.x }
                    return e
                }
                x += m.width
            }
            if let roma = unit.roma {
                let unitFrame = mirrored(CGRect(x: p.origin.x, y: p.origin.y, width: unit.size.width, height: unit.size.height),
                                         row: row)
                let frame = CGRect(x: unitFrame.minX + 2, y: p.origin.y + column.reading,
                                   width: roma.metrics.width, height: roma.metrics.height)
                let rideAlong = rises && style.readingPosition == .above
                elements.append(Element(
                    frame: frame,
                    silhouette: LyricsLayerListText.silhouette(roma.text, font: romaFont, translation: false,
                                                               metrics: roma.metrics, scale: style.scale, in: silhouettes),
                    glow: nil, sung: romaColor, unsung: romaUnsung, activeSung: romaColor,
                    fillStartMs: roma.startMs, fillDurationMs: roma.durationMs,
                    motion: rideAlong ? LyricsLayerTiming.Motion(riseStartMs: Double(roma.startMs), amplitude: style.riseAmplitude) : nil,
                    anchor: CGPoint(x: 0.5, y: 0.5), hidden: !roma.visible, pad: roma.metrics.pad))
            }
        }
        return (elements, height, lines)
    }

    /// 一个 token 的元素:平常一个;长音强调逐字形错开时每个可见字形一个,每个字形画一份只显示自己那个字形的剪影,
    /// 位置照整段排好的原样(同 `SingleGlyphRenderer`)。
    private static func tokenElements(_ word: SyncedLyricWord, metrics m: LyricsLayerListText.Metrics, frame: CGRect,
                                      font: NSFont, sung: CGColor, unsung: CGColor, activeSung: CGColor, rises: Bool,
                                      emphasis: LyricsWordEmphasis.Span?, slot: LyricsWordEmphasis.GlyphSlot?,
                                      anchor: CGPoint, style: LyricsLayerRowStyle, lineRightToLeft: Bool,
                                      silhouettes: LyricsLayerListText.Silhouettes) -> [Element] {
        let amplitude = style.riseAmplitude
        let colored = LyricsLayerListText.hasColorGlyphs(word.text, font: font, translation: false)
        let part: LyricsLayerListText.Part = colored ? .plain : .all
        func colorImage(glyph: Int?) -> CGImage? {
            guard colored else { return nil }
            return LyricsLayerListText.silhouette(word.text, font: font, translation: false, metrics: m, glyph: glyph,
                                                  part: .color, scale: style.scale, lineRightToLeft: lineRightToLeft,
                                                  in: silhouettes)
        }
        if rises, let emphasis, let slot {
            let count = LyricsWordEmphasis.glyphCount(word.text)
            if count > 0 {
                let glowRadius = style.fontSize * 0.12
                return (0..<count).map { k in
                    let index = slot.offset + k
                    let window = LyricsWordEmphasis.glyphWindow(for: emphasis, glyph: index, of: slot.count)
                    let silhouette = LyricsLayerListText.silhouette(word.text, font: font, translation: false, metrics: m,
                                                                    glyph: k, part: part, scale: style.scale,
                                                                    lineRightToLeft: lineRightToLeft, in: silhouettes)
                    return Element(
                        frame: frame, silhouette: silhouette,
                        glow: silhouette.flatMap { LyricsLayerListText.glow($0, radius: glowRadius, scale: style.scale) },
                        sung: sung, unsung: unsung, activeSung: activeSung,
                        fillStartMs: word.startMs, fillDurationMs: word.durationMs,
                        motion: LyricsLayerTiming.Motion(riseStartMs: window.startMs, amplitude: amplitude,
                                                         emphasis: emphasis, glyph: (index, slot.count)),
                        anchor: anchor, hidden: false, pad: m.pad, colorImage: colorImage(glyph: k))
                }
            }
        }
        return [Element(
            frame: frame,
            silhouette: LyricsLayerListText.silhouette(word.text, font: font, translation: false, metrics: m, part: part,
                                                       scale: style.scale, lineRightToLeft: lineRightToLeft, in: silhouettes),
            glow: nil, sung: sung, unsung: unsung, activeSung: activeSung,
            fillStartMs: word.startMs, fillDurationMs: word.durationMs,
            motion: rises ? LyricsLayerTiming.Motion(riseStartMs: Double(word.startMs), amplitude: amplitude) : nil,
            anchor: anchor, hidden: false, pad: m.pad, colorImage: colorImage(glyph: nil))]
    }

    /// 长音强调绕着放大的点:同一个词的几个 token 都绕整词中心(同 `KaraokeLineText.emphasisAnchors`)。
    private static func emphasisAnchors(words: [SyncedLyricWord], spans: [LyricsWordEmphasis.Span?],
                                        metrics: [LyricsLayerListText.Metrics]) -> [CGPoint] {
        var out = [CGPoint](repeating: CGPoint(x: 0.5, y: 0.5), count: words.count)
        guard spans.contains(where: { $0 != nil }) else { return out }
        var i = 0
        while i < words.count {
            guard let span = spans[i] else { i += 1; continue }
            var end = i + 1
            while end < words.count, spans[end] == span { end += 1 }
            let widths = (i..<end).map { Double(metrics[$0].width) }
            for (k, x) in LyricsWordEmphasis.scaleAnchorXs(widths: widths).enumerated() {
                out[i + k] = CGPoint(x: x, y: 0.5)
            }
            i = end
        }
        return out
    }
}
