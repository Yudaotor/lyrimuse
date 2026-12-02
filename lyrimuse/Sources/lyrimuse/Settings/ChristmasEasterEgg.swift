import AppKit
import Combine
import LyrimuseCore
import QuartzCore
import SwiftUI

/// 设置窗口的圣诞彩蛋,只在圣诞季(12 月 20 日到 26 日,判据在 Core `SeasonalEasterEgg`)出现,没有用户开关:
/// - 设置各页的底色上飘一层稀疏的雪(`SettingsPageBackdrop`),在卡片和控件下面,不吃点击;
/// - 关于页的 App 图标戴一顶圣诞帽(`ChristmasHat`,矢量现画),图标下多一句祝福;
/// - 关于页连点图标 5 次(2 秒内)掉一阵雪和彩带、飘一句祝福(`ChristmasBurstOverlay`),界面上不提示有这回事。
///
/// 动效全交给 Core Animation 的粒子发射器(`CAEmitterLayer`),由渲染服务播,主线程不参与;别换成 `TimelineView` 逐帧算
/// 雪花位置,那样页面开着就每帧重排整个设置窗口(同 14 章决策 43)。系统「减弱动态效果」开着时不飘雪,连点只出祝福、不带动画;
/// 设置窗口看不见时整层摘掉。见 14 章决策 291。
@MainActor
final class SeasonalEasterEggState: ObservableObject {
    static let shared = SeasonalEasterEggState()

    /// `debug/seasonal?christmas=on|off` 强制的开 / 关,nil = 跟日期走。只在进程里,重启回到跟日期走。
    @Published var christmasOverride: Bool?
    /// `debug/seasonal?burst=1`:关于页收到后照连点凑够那样来一阵。
    let burstRequests = PassthroughSubject<Void, Never>()

    /// 这一刻开不开。设置窗口根视图每次重算时读一次:季节边界在窗口开着时跨过去,下次打开或页面重算时生效。
    var christmasActive: Bool {
        SeasonalEasterEgg.christmasActive(override: christmasOverride, date: Date())
    }

    var debugState: [String: Any] {
        ["christmasOverride": christmasOverride.map { $0 as Any } ?? NSNull(),
         "christmasSeason": SeasonalEasterEgg.isChristmasSeason(date: Date()),
         "christmasActive": christmasActive]
    }
}

private struct SettingsChristmasSeasonKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 设置窗口此刻在不在圣诞季。只有设置窗口根视图写它;别处复用页面容器读到的是 false。
    var settingsChristmasSeason: Bool {
        get { self[SettingsChristmasSeasonKey.self] }
        set { self[SettingsChristmasSeasonKey.self] = newValue }
    }
}

/// 设置页的底色。圣诞季在底色上再铺一层飘雪:挂在页面容器的 `.background` 里,所以在卡片和控件下面,也不随内容滚动。
struct SettingsPageBackdrop: View {
    @Environment(\.settingsChristmasSeason) private var christmas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.previewHostVisible) private var windowVisible

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay {
                if SeasonalEasterEgg.snowfallAnimating(active: christmas, reduceMotion: reduceMotion,
                                                       windowVisible: windowVisible) {
                    SnowfallLayer()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

// MARK: - 雪花与彩带的贴图

@MainActor
private enum FlakeArt {
    /// 贴图按 2 倍画,发射单元的 `contentsScale` 跟着设 2。
    static let scale: CGFloat = 2

    /// 一片雪:中心实、边缘柔的白色圆点,32 像素 = 16pt。颜色由发射单元的 `color` 乘上去。
    static let flake: CGImage? = draw(width: 32, height: 32) { ctx in
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85),
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.45, 1]) else { return }
        let center = CGPoint(x: 16, y: 16)
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 16, options: [])
    }

    /// 一条彩带:白色小圆角矩形,10×18 像素。
    static let ribbon: CGImage? = draw(width: 10, height: 18) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 10, height: 18), cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
    }

    private static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(ctx)
        return ctx.makeImage()
    }

    /// 雪的颜色:深色外观白色;浅色外观底色接近白,换成淡蓝灰才看得见。
    static func snowColor(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : CGColor(srgbRed: 0.56, green: 0.67, blue: 0.84, alpha: 1)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

// MARK: - 背景飘雪

/// 页面背景那层慢慢飘的雪。
private struct SnowfallLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> SnowfallNSView { SnowfallNSView() }
    func updateNSView(_ view: SnowfallNSView, context: Context) {}
}

/// 雪从视图上沿之外的一条线上生出,往下落出下沿。线形发射器的经度从线的法向起算,0 就是朝下;别按 xy 平面的角度写成 -π/2,
/// 那样雪是横着飘的。
///
/// 量:每秒约 1.5 片,落完一屏三十多秒,同屏五六十片,直径 2～8pt。
///
/// 发射器等排出真实尺寸、挂进窗口之后才建:每片活多久按页面高度算,起始时间往前拨一整轮再挂上去,打开页面时雪已经铺满。
/// 这两样只在挂上之前设才算数,所以页面高度或外观变了就整个重建,宽度变了只挪发射线。
@MainActor
private final class SnowfallNSView: NSView {
    private struct Flake {
        let birthRate: Float
        let scale: CGFloat
        let velocity: CGFloat
        let alpha: CGFloat
    }

    private static let flakes = [
        Flake(birthRate: 1.2, scale: 0.22, velocity: 18, alpha: 0.7),
        Flake(birthRate: 0.35, scale: 0.42, velocity: 26, alpha: 0.8),
    ]
    private static let velocityRange: CGFloat = 6

    private var emitter: CAEmitterLayer?
    private var builtHeight: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard window != nil, bounds.width > 0, bounds.height > 0, let host = layer else { return }
        guard let emitter, abs(bounds.height - builtHeight) < 1 else {
            rebuild(in: host)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(emitter)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        emitter?.removeFromSuperlayer()
        emitter = nil
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else {
            needsLayout = true
            return
        }
        emitter?.removeFromSuperlayer()
        emitter = nil
    }

    private func place(_ emitter: CAEmitterLayer) {
        emitter.frame = bounds
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.height + 10)
        emitter.emitterSize = CGSize(width: bounds.width + 40, height: 1)
    }

    private func rebuild(in host: CALayer) {
        emitter?.removeFromSuperlayer()
        let color = FlakeArt.snowColor(dark: FlakeArt.isDark(effectiveAppearance))
        let fresh = CAEmitterLayer()
        fresh.emitterShape = .line
        fresh.emitterMode = .outline
        var longest: Float = 0
        fresh.emitterCells = Self.flakes.map { flake in
            let cell = CAEmitterCell()
            cell.contents = FlakeArt.flake
            cell.contentsScale = FlakeArt.scale
            cell.birthRate = flake.birthRate
            cell.scale = flake.scale
            cell.scaleRange = 0.08
            cell.velocity = flake.velocity
            cell.velocityRange = Self.velocityRange
            cell.emissionLongitude = 0
            cell.emissionRange = 0.25
            cell.alphaRange = 0.2
            cell.color = color.copy(alpha: flake.alpha)
            // 活到落出下沿为止:按最慢的那一档算,再多留一点。
            cell.lifetime = Float((bounds.height + 30) / max(flake.velocity - Self.velocityRange, 1)) + 2
            longest = max(longest, cell.lifetime)
            return cell
        }
        place(fresh)
        fresh.beginTime = host.convertTime(CACurrentMediaTime(), from: nil) - Double(longest)
        host.addSublayer(fresh)
        emitter = fresh
        builtHeight = bounds.height
    }
}

// MARK: - 圣诞帽

/// 关于页 App 图标上的圣诞帽:红色帽身、尖儿往右耷拉,白色帽檐和绒球。全部现画,没有贴图资源。
struct ChristmasHat: View {
    /// 帽檐的中心(相对帽子自身的框),跟 `body` 里画帽檐的那个矩形(纵向 0.70～0.92)同步改。
    static let brimAnchor = UnitPoint(x: 0.5, y: 0.81)

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            var cone = Path()
            cone.move(to: p(0.12, 0.80))
            cone.addCurve(to: p(0.50, 0.06), control1: p(0.13, 0.42), control2: p(0.28, 0.08))
            cone.addCurve(to: p(0.88, 0.50), control1: p(0.72, 0.04), control2: p(0.88, 0.24))
            cone.addCurve(to: p(0.66, 0.30), control1: p(0.82, 0.40), control2: p(0.74, 0.30))
            cone.addCurve(to: p(0.88, 0.80), control1: p(0.70, 0.46), control2: p(0.82, 0.64))
            cone.closeSubpath()
            ctx.fill(cone, with: .linearGradient(
                Gradient(colors: [Color(red: 0.95, green: 0.30, blue: 0.32), Color(red: 0.74, green: 0.11, blue: 0.16)]),
                startPoint: p(0.3, 0.1), endPoint: p(0.6, 0.8)))
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.18), radius: 1.5, y: 1))
            let brim = Path(roundedRect: CGRect(x: 0.04 * w, y: 0.70 * h, width: 0.92 * w, height: 0.22 * h),
                            cornerRadius: 0.11 * h)
            raised.fill(brim, with: .linearGradient(Gradient(colors: [.white, Color(white: 0.88)]),
                                                    startPoint: p(0.5, 0.70), endPoint: p(0.5, 0.92)))
            let radius = 0.10 * w
            let ball = Path(ellipseIn: CGRect(x: 0.88 * w - radius, y: 0.54 * h - radius, width: 2 * radius, height: 2 * radius))
            raised.fill(ball, with: .radialGradient(Gradient(colors: [.white, Color(white: 0.86)]),
                                                    center: p(0.86, 0.50), startRadius: 0, endRadius: radius * 1.2))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 把圣诞帽戴在 App 图标里白色音符的顶上:帽檐盖住杆顶,顺着符尾上沿的斜边往右下歪,符尾尖从帽檐下面露出来。
/// 叠在图标上(overlay),位置和大小都按图标边长取比例,图标显示多大都对得上。
///
/// 比例按 `AppIcon.icns` 里音符的位置量:杆在边长的 0.35～0.39、杆顶在 0.17,符尾上沿从杆顶斜到 (0.55, 0.33)。换了图标要重量。
struct ChristmasHatOnIcon: View {
    /// 帽檐中心落在图标里的位置(相对边长)。
    static let brimCenter = UnitPoint(x: 0.42, y: 0.215)
    /// 帽宽(相对图标边长)与高宽比。
    static let widthRatio: CGFloat = 0.33
    static let aspect: CGFloat = 0.93
    /// 绕帽檐中心顺时针转的角度,接近符尾上沿的斜度。
    static let tilt: Double = 16

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * Self.aspect
            ChristmasHat()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.tilt), anchor: ChristmasHat.brimAnchor)
                .position(x: side * Self.brimCenter.x,
                          y: side * Self.brimCenter.y + height * (0.5 - ChristmasHat.brimAnchor.y))
        }
        // 这一层整片盖在图标上,不吃点击,连点图标才点得到。
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 连点图标的那一阵

/// 关于页整页上的一层:`trigger` 每变一次来一阵。平时是空的,不吃点击。
struct ChristmasBurstOverlay: View {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var greetingShown = false
    /// 祝福收起的失效令牌:几秒内又来一阵时,上一阵的计时到点不把这一阵的祝福提前收掉。
    @State private var greetingToken = 0

    static let greetingSeconds: UInt64 = 3

    var body: some View {
        ZStack {
            if SeasonalEasterEgg.burstStyle(reduceMotion: reduceMotion) == .particles {
                ChristmasBurstLayer(trigger: trigger)
            }
            if greetingShown {
                Text(L10n.t("愿每一首歌都有歌词相伴"))
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .settingsCardBackground(cornerRadius: .greatestFiniteMagnitude)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 14)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { showGreeting() }
    }

    private func showGreeting() {
        greetingToken &+= 1
        let token = greetingToken
        if reduceMotion {
            greetingShown = true
        } else {
            withAnimation(.easeOut(duration: 0.35)) { greetingShown = true }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.greetingSeconds * 1_000_000_000)
            guard greetingToken == token else { return }
            if reduceMotion {
                greetingShown = false
            } else {
                withAnimation(.easeIn(duration: 0.5)) { greetingShown = false }
            }
        }
    }
}

private struct ChristmasBurstLayer: NSViewRepresentable {
    let trigger: Int

    func makeNSView(context: Context) -> ChristmasBurstNSView { ChristmasBurstNSView(trigger: trigger) }

    func updateNSView(_ view: ChristmasBurstNSView, context: Context) {
        view.fireIfNeeded(trigger)
    }
}

/// 一阵:从上沿之外撒 1 秒,雪片和四色彩带一起往下掉,彩带边掉边转;最慢的一片落出下沿后整层摘掉。
@MainActor
private final class ChristmasBurstNSView: NSView {
    private static let emitSeconds: Double = 1
    private static let lifetime: Float = 6
    private static let ribbonColors: [CGColor] = [
        CGColor(srgbRed: 0.86, green: 0.20, blue: 0.24, alpha: 1),
        CGColor(srgbRed: 0.20, green: 0.62, blue: 0.38, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.76, blue: 0.30, alpha: 1),
        CGColor(srgbRed: 0.98, green: 0.60, blue: 0.74, alpha: 1),
    ]

    private var firedTrigger: Int

    init(trigger: Int) {
        firedTrigger = trigger
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func fireIfNeeded(_ trigger: Int) {
        guard trigger != firedTrigger, let layer else { return }
        firedTrigger = trigger
        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .line
        emitter.emitterMode = .outline
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.height + 12)
        emitter.emitterSize = CGSize(width: bounds.width, height: 1)
        let snow = CAEmitterCell()
        snow.contents = FlakeArt.flake
        snow.contentsScale = FlakeArt.scale
        snow.birthRate = 45
        snow.scale = 0.34
        snow.scaleRange = 0.14
        snow.color = FlakeArt.snowColor(dark: FlakeArt.isDark(effectiveAppearance)).copy(alpha: 0.9)
        snow.alphaRange = 0.15
        var cells = [snow]
        for color in Self.ribbonColors {
            let ribbon = CAEmitterCell()
            ribbon.contents = FlakeArt.ribbon
            ribbon.contentsScale = FlakeArt.scale
            ribbon.birthRate = 7
            ribbon.scale = 0.9
            ribbon.scaleRange = 0.3
            ribbon.color = color
            ribbon.spin = 3
            ribbon.spinRange = 6
            cells.append(ribbon)
        }
        for cell in cells {
            cell.lifetime = Self.lifetime
            cell.velocity = 150
            cell.velocityRange = 60
            cell.yAcceleration = -70
            cell.emissionLongitude = 0
            cell.emissionRange = 0.45
        }
        emitter.emitterCells = cells
        emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.addSublayer(emitter)
        Task { @MainActor [weak emitter] in
            try? await Task.sleep(nanoseconds: UInt64(Self.emitSeconds * 1_000_000_000))
            emitter?.birthRate = 0
            try? await Task.sleep(nanoseconds: UInt64(Double(Self.lifetime) * 1_000_000_000))
            emitter?.removeFromSuperlayer()
        }
    }
}
