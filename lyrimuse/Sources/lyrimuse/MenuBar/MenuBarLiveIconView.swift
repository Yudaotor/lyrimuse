import AppKit
import QuartzCore

// 菜单栏图标的"活体"渲染层:播放时所有款式都能动(设置里有总开关
// menuBarIconAnimates),暂停/无播放/显示歌词文字时这一层整个退场,由静态模板图接管。
//
// ---- 为什么是 Core Animation,不是 Timer 换帧 ----
//
// 「均衡器」不能做成 10fps 的主线程 Timer 换帧(RunCat 的做法),观感是
// "卡卡的":正弦起伏这种**连续**运动,10fps 的台阶肉眼可见;而且主线程上还有 20Hz
// 逐字高亮在跑,Timer 间隔一被挤就一顿一顿。RunCat 的卡通跑步帧吃得消低帧率,
// 平滑形变吃不消 —— 跟 MenuBarScrollingLabel 头注里记录的滚动歌词是同一课。
// 改成动画全部交给渲染层插值:主线程只在"开播/暂停/换款/换色"时各干一次活。
//
// ---- 四种动效 ----
//
//   * 音条(equalizer):三根 CALayer 各挂一条相位错开的高度动画,双正弦,循环无缝。
//   * 声波(waveform):SF Symbol 原生的 variable-color 流动(NSImageView 符号效果,
//     系统驱动,跟 macOS 自家图标同一个质感)。
//   * 音符 / 歌词列表 / 三连音符 / 麦克风:统一的轻微摇摆(±5° 正弦),绕图标中心转。转的是裸图层
//     movingPart(模板图现染成位图),不是 imageView 的背板层:背板层的 anchorPoint 是 (0,0),
//     转起来绕左下角(见 06 章决策 7、06 章决策 56)。
//
// 颜色/高亮机制同 MenuBarScrollingLabel:自绘图层享受不到模板图的系统着色,
// labelColor / selectedMenuItemTextColor 自己解析、菜单开合时换色,换色绝不打断动画。
// 退场时动画全部摘掉 —— 别留无穷动画在隐藏图层上让渲染层空转。
@MainActor
final class MenuBarLiveIconView: NSView {
    private static let animationKey = "lyrimuse.liveicon"

    private var currentStyle: MenuBarIconStyle?
    private var currentSize = MenuBarIconSize.standard
    private var highlighted = false

    /// 自绘图层全挂在这一层下面,按「图标大小」整体缩放(`MenuBarIconSize.scale`):各款的几何常量都按
    /// 标准大小写,摆位在 `stageBounds` 里算。位图按放大后的像素灌(`setTinted`),不糊。
    /// imageView(声波、音叉)不在这里:它直接拿按大小出的符号图,符号动效要靠真的符号图。
    private let stage = CALayer()
    private var iconScale: CGFloat { currentSize.scale }

    // ---- 呈现体:一个 imageView(声波、音叉微颤)+ 自绘图层(音条、摇摆、黑胶双层…) ----
    private let imageView = NSImageView()
    private var equalizerBars: [CALayer] = []
    /// "动件"层(黑胶唱盘/光盘旋转、节拍器摆针、音符系 / 麦克风摇摆):**裸 CALayer,几何完全归这里管**。
    /// 结构动画绝不能挂在 imageView 的视图背板层上 —— AppKit 拥有那个层的几何,布局
    /// 随时改写,变换叠上去实测就是"画圈不自转"(用户连报三轮,换了三版字形
    /// 都没救,根因在机制:黑胶走裸层没事、光盘走视图层不行,对照坐实)。图层 contents
    /// 享受不到系统模板着色,颜色由 applyColor 里的 tintedContents 现染。
    private let movingPart = CALayer()
    /// "静件"层(黑胶唱臂、节拍器机身、钢琴键盘):静止参照物。
    private let staticPart = CALayer()
    /// 钢琴键的四个按压高亮(纯色圆角块,轮流点亮 —— "有人在弹")。
    private var pressKeys: [CALayer] = []
    /// 「经典」的三道歌词线:右锚点、宽度动画向左伸缩(动效 E,用户从
    /// 六版候选里选定)。装在容器里统一戴"压层缝"蒙版 —— 线伸到音符跟前被抠掉,
    /// 跟静态帧的缝一致;音符本体是 staticPart,纹丝不动。
    private let classicLinesHost = CALayer()
    private var classicLineBars: [CALayer] = []
    private let classicLinesMask = CALayer()

    // ---- 几何(跟 MenuBarIconStyle 里对应静态帧的画法保持一致,pointSize 15) ----
    /// 音条字形:15 × (0.80, 0.90);条宽 0.22,静置高度 [0.55, 0.85, 0.40]。
    static let equalizerGlyphSize = NSSize(width: 12, height: 13.5)
    private static let barWidth: CGFloat = equalizerGlyphSize.width * 0.22
    private static let barGap: CGFloat = (equalizerGlyphSize.width - barWidth * 3) / 2
    private static let barPhases: [Double] = [0.0, 2.1, 4.2]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        imageView.imageScaling = .scaleNone
        imageView.isHidden = true
        // 摇摆是旋转,直边转斜了要抗锯齿,否则边缘一格一格的又是另一种"卡"。
        imageView.wantsLayer = true
        imageView.layer?.allowsEdgeAntialiasing = true
        addSubview(imageView)
        for _ in 0 ..< 3 {
            equalizerBars.append(Self.roundedBar(width: Self.barWidth))
        }
        stage.anchorPoint = .zero
        stage.position = .zero
        layer?.addSublayer(stage)
        equalizerBars.forEach {
            $0.isHidden = true
            stage.addSublayer($0)
        }
        for _ in 0 ..< 4 {
            let key = CALayer()
            key.cornerRadius = 1.0
            key.opacity = 0
            pressKeys.append(key)
        }
        for _ in 0 ..< 3 {
            let bar = CALayer()
            // 右锚点:宽度变化时右缘钉死、往左伸缩(经典款的线是右对齐的)。
            bar.anchorPoint = CGPoint(x: 1, y: 0.5)
            bar.cornerRadius = 0.95
            classicLineBars.append(bar)
            classicLinesHost.addSublayer(bar)
        }
        classicLinesHost.mask = classicLinesMask
        // 层序 = 加入顺序:动件在下、静件在上 —— 黑胶的唱臂要压住盘沿、节拍器的机身
        // 轮廓要压住摆针、经典款的音符要压住歌词线;按压高亮再往上。
        // contentsScale 不在这里定:位图灌进去时由 setTinted 跟 contents 一起按所在窗口的比例设
        // (此前写死 2);纯色层(pressKeys / 均衡器条)不需要它。
        for l in [movingPart, classicLinesHost, staticPart] + pressKeys {
            l.isHidden = true
            stage.addSublayer(l)
        }
        applyColor()
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 不使用") }

    private static func roundedBar(width: CGFloat) -> CALayer {
        let bar = CALayer()
        bar.anchorPoint = .zero   // position = 左下角,长高只往上、扫色只往右
        bar.cornerRadius = width / 2
        return bar
    }

    // 点击要落到底下的 NSStatusBarButton 上去弹菜单,同 MenuBarScrollingLabel。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    // MARK: - 对外

    /// 让这一款动起来。同款重复调用是空操作(refresh 会因换句/进度反复走到这里,
    /// 不能每次都把动画打回相位起点)。调用方保证只在"开关开着 × 正在播放"时才调。
    /// 返回值:已经在演这一款、什么都没动时为 false。
    @discardableResult
    func present(style: MenuBarIconStyle, size: MenuBarIconSize) -> Bool {
        let wasHidden = isHidden
        isHidden = false
        guard style != currentStyle || size != currentSize else { return wasHidden }
        teardown()
        // 经典款的蒙版平时只灌一次,换大小要按新像素重灌。
        if size != currentSize { classicLinesMask.contents = nil }
        currentStyle = style
        currentSize = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.setAffineTransform(CGAffineTransform(scaleX: iconScale, y: iconScale))
        CATransaction.commit()
        switch style {
        case .equalizer: buildEqualizer()
        case .waveform: buildWaveform()
        case .metronome: buildMetronome()
        case .pianokeys: buildPianoKeys()
        case .tuningfork: buildVibrate()
        case .disc: buildDisc()
        case .vinyl: buildVinyl()
        case .classic: buildClassicStretch()
        default: buildSway(style)
        }
        needsLayout = true
        return true
    }

    /// 退场(暂停/关开关/要显示歌词文字/换回静态渲染)。摘光动画再隐藏,理由见头注。返回值:原本就没在演时为 false。
    @discardableResult
    func clear() -> Bool {
        guard currentStyle != nil || !isHidden else { return false }
        teardown()
        currentStyle = nil
        isHidden = true
        return true
    }

    /// 声波款改用图层逐帧换图(`waveformFrames`),不用系统符号动效:符号动效不吃上层图层的蒙版,歌词旁那枚
    /// 要按进度裁成两半(`MenuBarScrollingLabel` 的两份活体图标)。只剩图标那一态不裁,照旧用符号动效。搭台前设好。
    var waveformInLayer = false

    /// 指定颜色,不跟 labelColor / 菜单反白走(歌词旁那枚叠进度的图标用:未唱色、已唱色各一份,
    /// 反白由 `MenuBarScrollingLabel` 换色时一并给)。nil = 默认配色。换色不碰动画。
    var tintOverride: NSColor? {
        didSet {
            guard tintOverride != oldValue else { return }
            applyColor()
        }
    }

    /// 系统强调色换了:跟随强调色的 `tintOverride` 是动态色 `controlAccentColor`,对象和描述都不变,
    /// 设值判重和位图缓存键都认不出,这里清掉缓存、按新颜色重染(见 06 章决策 107)。
    func systemColorsDidChange() {
        tintCache.removeAll()
        applyColor()
    }

    /// 菜单开合换色,不碰动画。
    func setHighlighted(_ on: Bool) {
        guard on != highlighted else { return }
        highlighted = on
        applyColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    /// 上一次给图层灌位图时用的比例(0 = 还没灌过);换屏后跟 menuBarBitmapScale 对不上就重灌。
    private var lastBitmapScale: CGFloat = 0

    /// 染好的位图,按「哪张图稿 × 比例 × 外观 × 高亮」记住。外观回调会被状态项的多份副本重绘连着触发
    /// (见 MenuBarScrollingLabel 外观回调那段),每次都重画一遍 1~2 张位图、换掉图层内容是白干;
    /// 命中时连图稿都不用画。键空间很小(几张图稿 × 两种外观 × 两档高亮),满了整张清掉。
    private var tintCache: [String: CGImage] = [:]

    /// contents 与 contentsScale 必须是同一个比例,所以永远一起设(见 NSView.menuBarBitmapScale)。
    /// 挂在 `stage` 下的图层被整体放大 `iconScale` 倍,位图按放大后的像素灌。
    private func setTinted(_ target: CALayer, key: String, _ artwork: () -> NSImage) {
        let image = tintedImage(key: key, artwork)
        target.contentsScale = menuBarBitmapScale * iconScale
        // 同一张就不换:换 contents 会让状态项副本再重绘一轮,又把外观回调叫回来。
        if (target.contents as CFTypeRef?) !== image { target.contents = image }
    }

    /// 按当前颜色染好的一张(带缓存,键同 `setTinted`)。
    private func tintedImage(key: String, _ artwork: () -> NSImage) -> CGImage? {
        let base = menuBarBitmapScale
        let scale = base * iconScale
        let cacheKey = "\(key)|\(scale)|\(effectiveAppearance.name.rawValue)|\(highlighted)|\(tintOverride?.description ?? "-")"
        let image: CGImage?
        if let hit = tintCache[cacheKey] {
            image = hit
        } else {
            image = tintedContents(artwork(), scale: scale)
            if tintCache.count > 32 { tintCache.removeAll() }
            tintCache[cacheKey] = image
        }
        lastBitmapScale = base
        return image
    }

    // 状态项在不同 DPI 的显示器之间迁移 / 首次挂进窗口:比例变了就把当前款的位图按新比例重灌。
    // 经典款的蒙版平时只灌一次(见 buildClassicStretch),这里要一并重灌。动画不动。
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        retintIfScaleChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        retintIfScaleChanged()
    }

    private func retintIfScaleChanged() {
        guard currentStyle != nil, lastBitmapScale != 0, lastBitmapScale != menuBarBitmapScale else { return }
        if currentStyle == .classic {
            setTinted(classicLinesMask, key: "classicLinesMaskArtwork") { MenuBarIconStyle.classicLinesMaskArtwork() }
        }
        applyColor()
    }

    // MARK: - 搭台

    private func teardown() {
        imageView.removeAllSymbolEffects()
        imageView.layer?.removeAnimation(forKey: Self.animationKey)
        imageView.image = nil
        imageView.isHidden = true
        for bar in equalizerBars + [movingPart, staticPart, classicLinesHost] + pressKeys + classicLineBars {
            bar.removeAnimation(forKey: Self.animationKey)
            bar.isHidden = true
        }
        // 摆针款会改动件的 anchorPoint,退场时归位,别让下一款(绕中心转的盘)继承歪轴。
        movingPart.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    }

    private func buildEqualizer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in equalizerBars.enumerated() {
            bar.isHidden = false
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth,
                                height: Self.equalizerGlyphSize.height * 0.5)
            bar.add(Self.sampledAnimation(keyPath: "bounds.size.height", duration: 1.2) { t in
                // 双正弦打破机械感;下限 0.20 保住圆头(低于条宽的一半就画不圆了)。
                let a = 2 * Double.pi * t
                let raw = 0.55 + 0.30 * sin(a + Self.barPhases[i]) + 0.12 * sin(2 * a + Self.barPhases[i] * 1.7)
                return Self.equalizerGlyphSize.height * CGFloat(min(0.97, max(0.20, raw)))
            }, forKey: Self.animationKey)
        }
        CATransaction.commit()
    }

    private func buildWaveform() {
        if waveformInLayer {
            movingPart.isHidden = false
            movingPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.cachedImage(for: .waveform).size)
            applyColor()
            return
        }
        imageView.isHidden = false
        imageView.image = MenuBarIconStyle.cachedImage(for: .waveform, size: currentSize)
        applyColor()
        if !animationsPaused { addWaveformEffect() }
    }

    /// SF 原生的 variable-color 流动。 必须显式给 repeat 选项:variableColor 同时
    /// 是 Discrete/Indefinite 两种效果,addSymbolEffect 默认按"播一轮就停"处理 ——
    /// 实测:不带选项时流动一轮之后就冻住了。它不走图层动画,冻图层时间停不住它,暂停时单独摘、恢复时再加。
    private func addWaveformEffect() {
        if #available(macOS 15.0, *) {
            imageView.addSymbolEffect(.variableColor.iterative, options: .repeat(.continuous))
        } else {
            imageView.addSymbolEffect(.variableColor.iterative, options: .repeating)
        }
    }

    /// 看不见、或者系统开了「减弱动态效果」时把律动冻住,停在当前这一帧(图标本身照常显示)。
    private var animationsPaused = false

    func setAnimationsPaused(_ paused: Bool) {
        guard paused != animationsPaused else { return }
        animationsPaused = paused
        if paused {
            layer?.pauseMenuBarAnimations()
            if currentStyle == .waveform, !waveformInLayer { imageView.removeAllSymbolEffects() }
        } else {
            layer?.resumeMenuBarAnimations()
            if currentStyle == .waveform, !waveformInLayer { addWaveformEffect() }
        }
    }

    /// 图层版声波的一轮:各声条依次点亮、其余压暗,同系统 `.variableColor.iterative`。每帧停多久。
    private static let waveformFrameSeconds: CFTimeInterval = 0.15
    /// 所有图层版声波共用的相位起点:换色重装时不打回起点,两份活体图标(未唱 / 已唱)也对得上。
    private static let waveformEpoch = CACurrentMediaTime()

    /// 按当前颜色染好每一帧,装成一条离散的 contents 动画。起点钉在 `waveformEpoch`,什么时候装都在同一相位。
    private func installWaveformFrames() {
        let frames = Self.waveformFrames().enumerated().compactMap { i, image in
            tintedImage(key: "waveform-frame-\(i)") { image }
        }
        guard let first = frames.first else { return }
        movingPart.contentsScale = menuBarBitmapScale * iconScale
        movingPart.contents = first
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.calculationMode = .discrete
        animation.duration = Self.waveformFrameSeconds * Double(frames.count)
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.beginTime = movingPart.convertTime(Self.waveformEpoch, from: nil)
        movingPart.add(MenuBarAnimation.capped(animation, fps: MenuBarAnimation.decorativeFPS), forKey: Self.animationKey)
    }

    private static var cachedWaveformFrames: [NSImage]?

    /// 没亮的声条抬到的不透明度。符号自己压暗的那一档太暗,歌词旁那枚按进度染成两色时暗条上看不出分界(06 章决策 104)。
    static let waveformUnlitAlpha: CGFloat = 0.55

    /// 声波每一帧的模板图:第 k 帧只有第 k 根声条是实的,其余是全暗那档、抬到 `waveformUnlitAlpha`。
    /// 用 variableValue 出累积点亮的几档,相邻两档的 alpha 差就是第 k 根;跟全暗那档拼起来。
    /// 按 4 倍像素出图,染色时再按实际比例缩,不糊。
    static func waveformFrames() -> [NSImage] {
        if let cachedWaveformFrames { return cachedWaveformFrames }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        func render(_ value: Double) -> NSBitmapImageRep? {
            guard let image = NSImage(systemSymbolName: "waveform", variableValue: value, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return nil }
            let w = Int(image.size.width * 4), h = Int(image.size.height * 4)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32)
            else { return nil }
            rep.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }
        // 0 是全暗;往上逐档多点亮一根。档位取 1/20 一格扫出来、去掉跟上一档一样的。
        var steps: [NSBitmapImageRep] = []
        var lastData: Data?
        for i in 0 ... 20 {
            guard let rep = render(Double(i) / 20), let data = rep.tiffRepresentation else { continue }
            if data != lastData { steps.append(rep) }
            lastData = data
        }
        guard steps.count >= 2, let dim = steps.first?.bitmapData else { return [] }
        let byteCount = steps[0].bytesPerRow * steps[0].pixelsHigh
        var dimPeak: UInt8 = 0
        var j = 3
        while j < byteCount {
            dimPeak = max(dimPeak, dim[j])
            j += 4
        }
        // 全暗那档按同一倍数整体放大(预乘 RGBA 四个分量一起乘),最实的像素落在 waveformUnlitAlpha。
        let unlitGain = dimPeak > 0 ? max(1, waveformUnlitAlpha * 255 / CGFloat(dimPeak)) : 1
        var frames: [NSImage] = []
        for k in 1 ..< steps.count {
            guard let lit = steps[k].bitmapData, let below = steps[k - 1].bitmapData,
                  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: steps[0].pixelsWide,
                                             pixelsHigh: steps[0].pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: steps[0].bytesPerRow, bitsPerPixel: 32),
                  let out = rep.bitmapData else { continue }
            rep.size = steps[0].size
            // 逐像素:这一档比上一档亮出来的(第 k 根)取这一档,其余取放大过的全暗那档。RGBA 四字节一组,比 alpha。
            var i = 0
            while i < byteCount {
                if Int(lit[i + 3]) > Int(below[i + 3]) + 8 {
                    out[i] = lit[i]; out[i + 1] = lit[i + 1]; out[i + 2] = lit[i + 2]; out[i + 3] = lit[i + 3]
                } else {
                    for c in 0 ..< 4 { out[i + c] = UInt8(min(255, (CGFloat(dim[i + c]) * unlitGain).rounded())) }
                }
                i += 4
            }
            let image = NSImage(size: rep.size)
            image.addRepresentation(rep)
            image.isTemplate = true
            frames.append(image)
        }
        cachedWaveformFrames = frames
        return frames
    }

    /// 摇摆的几款:音符、歌词列表、三连音符、麦克风(`present` 里落到 default 的那几款)。
    static func swings(_ style: MenuBarIconStyle) -> Bool {
        switch style {
        case .note, .noteList, .quarternotes, .mic: return true
        default: return false
        }
    }

    private func buildSway(_ style: MenuBarIconStyle) {
        // 裸图层、anchorPoint 在中心(teardown 归过位),旋转中心就是图标中心。
        // 别挂到 imageView.layer 上:那是视图背板层,anchorPoint 是 (0,0)、几何归 AppKit,转起来绕左下角。
        movingPart.isHidden = false
        movingPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.cachedImage(for: style).size)
        applyColor()
        // 轻微摇摆:±5° 正弦。这些是"物件"型图标,能做的运动只有律动本身,幅度收着点,
        // 常驻视野里大动作三天就烦了。
        movingPart.add(
            Self.sampledAnimation(keyPath: "transform.rotation.z", duration: 1.6) { t in
                CGFloat(sin(2 * Double.pi * t) * 0.09)
            }, forKey: Self.animationKey)
    }

    /// 节拍器 v2:机身(静件)纹丝不动,只有摆针(动件)绕支点摆 —— "正常运作中"。
    /// v1 整图摇摆被不对。anchorPoint 设在针图里的支点位置,
    /// 摆动就是一条绕支点的旋转动画;teardown 时 anchor 会归位。
    private func buildMetronome() {
        staticPart.isHidden = false
        movingPart.isHidden = false
        staticPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.metronomeCanvas)
        let needleSize = MenuBarIconStyle.metronomeNeedleSize
        let pivot = MenuBarIconStyle.metronomeNeedlePivotInImage
        movingPart.bounds = CGRect(origin: .zero, size: needleSize)
        movingPart.anchorPoint = CGPoint(x: pivot.x / needleSize.width,
                                         y: pivot.y / needleSize.height)
        applyColor()
        movingPart.add(Self.sampledAnimation(keyPath: "transform.rotation.z", duration: 1.1) { t in
            CGFloat(sin(2 * Double.pi * t) * 0.30)   // ±17°,一次全摆 1.1s
        }, forKey: Self.animationKey)
    }

    /// 钢琴键 v2:键盘(静件)不动,四个白键的按压高亮轮流点亮 —— "有人在弹"。
    /// v1 整图摇摆被不对。顺序 1-3-2-4,比顺序扫过更像旋律。
    private func buildPianoKeys() {
        staticPart.isHidden = false
        staticPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.pianoCanvas)
        applyColor()
        let order: [Int] = [0, 2, 1, 3]
        let period = 1.8
        for (slot, keyIndex) in order.enumerated() {
            let key = pressKeys[keyIndex]
            key.isHidden = false
            key.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.pianoPressRects[keyIndex].size)
            // 每键在自己的时隙里快起慢落:0→1(按下)保持一拍→0(抬起)。
            let s0 = Double(slot) * 0.25
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = [0, 0, 1, 1, 0, 0]
            animation.keyTimes = [0, NSNumber(value: s0), NSNumber(value: s0 + 0.04),
                                  NSNumber(value: s0 + 0.16), NSNumber(value: s0 + 0.23), 1]
            animation.duration = period
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            MenuBarAnimation.capped(animation, fps: MenuBarAnimation.decorativeFPS)
            key.add(animation, forKey: Self.animationKey)
        }
    }

    /// 音叉:高频微颤(±0.6pt 横向,0.18s 一个来回)—— 它在振动,不是在摇。
    private func buildVibrate() {
        imageView.isHidden = false
        imageView.image = MenuBarIconStyle.cachedImage(for: .tuningfork, size: currentSize)
        applyColor()
        let amplitude = 0.6 * iconScale
        imageView.layer?.add(
            Self.sampledAnimation(keyPath: "transform.translation.x", duration: 0.18) { t in
                CGFloat(sin(2 * Double.pi * t)) * amplitude
            }, forKey: Self.animationKey)
    }

    /// 光盘:裸层 + 匀速转(机制理由见 spinDisc 声明:视图背板层转不出干净的自转)。
    private func buildDisc() {
        movingPart.isHidden = false
        movingPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.cachedImage(for: .disc).size)
        applyColor()
        movingPart.add(Self.spinAnimation(secondsPerTurn: 4.0), forKey: Self.animationKey)
    }

    /// 黑胶:唱盘层转、唱臂层静止 —— 一整张图转的话唱臂跟着转,而唱臂正是让旋转"可见"
    /// 的静止参照物。唱盘图是方形画布、圆心即中心,绕层中心转天然不晃;旋转的可见性
    /// 靠盘面那颗偏心标记点。
    private func buildVinyl() {
        movingPart.isHidden = false
        staticPart.isHidden = false
        movingPart.bounds = CGRect(x: 0, y: 0, width: MenuBarIconStyle.vinylDiscSide,
                                   height: MenuBarIconStyle.vinylDiscSide)
        staticPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.vinylCanvas)
        applyColor()
        movingPart.add(Self.spinAnimation(secondsPerTurn: 3.2), forKey: Self.animationKey)
    }

    /// 「经典」动效 E:音符不动,三道线保持右对齐、向左伸缩、相位错开(伸缩到 72%)。
    private func buildClassicStretch() {
        staticPart.isHidden = false
        staticPart.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.classicCanvas)
        classicLinesHost.isHidden = false
        classicLinesHost.bounds = CGRect(origin: .zero, size: MenuBarIconStyle.classicCanvas)
        if classicLinesMask.contents == nil {
            // 蒙版只看 alpha、与外观无关,首次搭台时灌一次就够。
            classicLinesMask.frame = classicLinesHost.bounds
            setTinted(classicLinesMask, key: "classicLinesMaskArtwork") { MenuBarIconStyle.classicLinesMaskArtwork() }
        }
        applyColor()
        for (i, bar) in classicLineBars.enumerated() {
            let line = MenuBarIconStyle.classicLines[i]
            bar.isHidden = false
            bar.bounds = CGRect(x: 0, y: 0, width: line.w, height: MenuBarIconStyle.classicLineHeight)
            // 右锚点:position 是右缘中心,三道线共用同一条右缘。
            bar.position = CGPoint(x: MenuBarIconStyle.classicLineRightEdge, y: line.y)
            let phase = Double(i) * 1.03
            bar.add(Self.sampledAnimation(keyPath: "bounds.size.width", duration: 1.4) { t in
                line.w * CGFloat(0.86 + 0.14 * sin(2 * Double.pi * t + phase))
            }, forKey: Self.animationKey)
        }
    }

    private static func spinAnimation(secondsPerTurn: TimeInterval) -> CABasicAnimation {
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        // 顺时针(唱片/光盘的转向),层坐标里是负角;-2π 与 0 同相,循环无缝。
        spin.toValue = -2 * Double.pi
        spin.duration = secondsPerTurn
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        return MenuBarAnimation.capped(spin, fps: MenuBarAnimation.decorativeFPS)
    }

    /// 一条按曲线密集采样(48 点/轮)的无缝循环动画 —— 渲染层在采样点之间继续插值,
    /// 肉眼上就是连续曲线。
    private static func sampledAnimation(
        keyPath: String, duration: TimeInterval, curve: (Double) -> CGFloat
    ) -> CAKeyframeAnimation {
        let samples = 48
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        // f % samples:首尾同值,循环无缝。
        animation.values = (0 ... samples).map { curve(Double($0 % samples) / Double(samples)) }
        animation.keyTimes = (0 ... samples).map { NSNumber(value: Double($0) / Double(samples)) }
        animation.calculationMode = .linear
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return MenuBarAnimation.capped(animation, fps: MenuBarAnimation.decorativeFPS)
    }

    // MARK: - 摆位 / 颜色

    /// 把 `size` 大小的图稿居中摆进 `stage`,返回左下角(stage 坐标)。取整在放大后的点上做,
    /// 左下角落在真实的整点上(同静态帧的摆法)。
    private func centeredOrigin(_ size: CGSize) -> CGPoint {
        let s = iconScale
        return CGPoint(x: ((bounds.width - size.width * s) / 2).rounded() / s,
                       y: ((bounds.height - size.height * s) / 2).rounded() / s)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.bounds = CGRect(x: 0, y: 0, width: bounds.width / iconScale, height: bounds.height / iconScale)
        switch currentStyle {
        case .equalizer:
            let o = centeredOrigin(Self.equalizerGlyphSize)
            for (i, bar) in equalizerBars.enumerated() {
                // 只摆位置,高度归动画管。
                bar.position = CGPoint(x: o.x + CGFloat(i) * (Self.barWidth + Self.barGap), y: o.y)
            }
        case .vinyl:
            let canvas = MenuBarIconStyle.vinylCanvas
            let o = centeredOrigin(canvas)
            // 两层的 anchor 都是默认的中心:唱臂盖满整个画布,唱盘钉在它的圆心位。
            staticPart.position = CGPoint(x: o.x + canvas.width / 2, y: o.y + canvas.height / 2)
            movingPart.position = CGPoint(x: o.x + MenuBarIconStyle.vinylDiscCenter.x,
                                          y: o.y + MenuBarIconStyle.vinylDiscCenter.y)
        case .disc:
            movingPart.position = CGPoint(x: stage.bounds.width / 2, y: stage.bounds.height / 2)
        case .metronome:
            let canvas = MenuBarIconStyle.metronomeCanvas
            let o = centeredOrigin(canvas)
            staticPart.position = CGPoint(x: o.x + canvas.width / 2, y: o.y + canvas.height / 2)
            // 动件的 anchor 已设在支点上,position 直接钉到支点的画布坐标。
            movingPart.position = CGPoint(x: o.x + MenuBarIconStyle.metronomePivot.x,
                                          y: o.y + MenuBarIconStyle.metronomePivot.y)
        case .pianokeys:
            let canvas = MenuBarIconStyle.pianoCanvas
            let o = centeredOrigin(canvas)
            staticPart.position = CGPoint(x: o.x + canvas.width / 2, y: o.y + canvas.height / 2)
            for (i, rect) in MenuBarIconStyle.pianoPressRects.enumerated() {
                pressKeys[i].position = CGPoint(x: o.x + rect.midX, y: o.y + rect.midY)
            }
        case .classic:
            let canvas = MenuBarIconStyle.classicCanvas
            let o = centeredOrigin(canvas)
            let center = CGPoint(x: o.x + canvas.width / 2, y: o.y + canvas.height / 2)
            staticPart.position = center
            classicLinesHost.position = center
        case .waveform where waveformInLayer:
            // 图层版声波同摇摆那几款:anchor 在中心,position 就是图标中心。
            let size = movingPart.bounds.size
            let o = centeredOrigin(size)
            movingPart.position = CGPoint(x: o.x + size.width / 2, y: o.y + size.height / 2)
        case let style? where Self.swings(style):
            // anchor 在中心,position 就是图标中心。
            let size = movingPart.bounds.size
            let o = centeredOrigin(size)
            movingPart.position = CGPoint(x: o.x + size.width / 2, y: o.y + size.height / 2)
        default:
            if let image = imageView.image {
                imageView.frame = NSRect(
                    x: ((bounds.width - image.size.width) / 2).rounded(),
                    y: ((bounds.height - image.size.height) / 2).rounded(),
                    width: image.size.width, height: image.size.height)
            }
        }
        CATransaction.commit()
    }

    private var tintColor: NSColor {
        tintOverride ?? (highlighted ? .selectedMenuItemTextColor : .labelColor)
    }

    private func applyColor() {
        // 动态颜色要按当前 appearance 解析,理由见 MenuBarScrollingLabel.rebuildImage。
        var solid = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            solid = self.tintColor.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        equalizerBars.forEach { $0.backgroundColor = solid }
        // 图层 contents 吃不到模板着色,现染。只在对应款在场时做 —— 染一次是一趟
        // 位图渲染,别让其它款换色也白付这个钱。
        switch currentStyle {
        case .vinyl:
            setTinted(movingPart, key: "vinylDiscArtwork") { MenuBarIconStyle.vinylDiscArtwork() }
            setTinted(staticPart, key: "vinylArmArtwork") { MenuBarIconStyle.vinylArmArtwork() }
        case .disc:
            setTinted(movingPart, key: "discArtwork") { MenuBarIconStyle.discArtwork() }
        case .metronome:
            setTinted(movingPart, key: "metronomeNeedleArtwork") { MenuBarIconStyle.metronomeNeedleArtwork() }
            setTinted(staticPart, key: "metronomeBodyArtwork") { MenuBarIconStyle.metronomeBodyArtwork() }
        case .pianokeys:
            setTinted(staticPart, key: "pianoKeysArtwork") { MenuBarIconStyle.pianoKeysArtwork() }
            pressKeys.forEach { $0.backgroundColor = solid }
        case .classic:
            setTinted(staticPart, key: "classicNoteArtwork") { MenuBarIconStyle.classicNoteArtwork() }
            classicLineBars.forEach { $0.backgroundColor = solid }
        case let style? where Self.swings(style):
            setTinted(movingPart, key: "sway-\(style.rawValue)") { MenuBarIconStyle.cachedImage(for: style) }
        case .waveform where waveformInLayer:
            installWaveformFrames()
        default:
            break
        }
        CATransaction.commit()
        imageView.contentTintColor = tintColor
    }

    /// 把模板图按当前 tint 染成位图,给自绘图层当 contents。比例由调用方(setTinted)按所在窗口给,
    /// 跟图层的 contentsScale 同一个值 —— 之前这里写死 2x。
    private func tintedContents(_ image: NSImage, scale: CGFloat) -> CGImage? {
        let w = Int(image.size.width * scale), h = Int(image.size.height * scale)
        guard w > 0, h > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // 在 rep 的绘制上下文里,动态颜色按**视图当前** appearance 解析。
        effectiveAppearance.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(origin: .zero, size: image.size))
            self.tintColor.set()
            // `.sourceIn` 只借原图的形状。别用 `.sourceAtop`:labelColor 本身半透明,黑色的原图会透出来。
            NSRect(origin: .zero, size: image.size).fill(using: .sourceIn)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
