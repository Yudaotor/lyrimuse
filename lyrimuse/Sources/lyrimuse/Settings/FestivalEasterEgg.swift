import AppKit
import Combine
import LyrimuseCore
import QuartzCore
import SwiftUI

/// 设置窗口的节日彩蛋:圣诞(12 月 20 日到 26 日)、元旦(12 月 31 日和 1 月 1 日)、春节(农历除夕到正月初七),判据在 Core
/// `SeasonalEasterEgg`,没有用户开关。三个节日共用同一套骨架,只换素材:
/// - 设置各页的底色上飘一层稀疏的粒子(`SettingsPageBackdrop`):圣诞是雪,春节是小红灯笼和金色碎屑,元旦是往上飘的金色光点;
///   在卡片和控件下面,不吃点击;
/// - 关于页的 App 图标上戴 / 挂一样配件(`FestivalIconAccessory`,矢量现画),图标下多一句祝福(`FestivalGreeting`);
/// - 关于页连点图标 5 次(2 秒内)来一阵(`FestivalBurstOverlay`):圣诞掉雪和彩带,春节撒金红碎屑,元旦放几朵烟花;
///   同时飘一句祝福,界面上不提示有这回事。
///
/// 动效全交给 Core Animation 的粒子发射器(`CAEmitterLayer`),由渲染服务播,主线程不参与;别换成 `TimelineView` 逐帧算
/// 粒子位置,那样页面开着就每帧重排整个设置窗口(同 14 章决策 43)。系统「减弱动态效果」开着时背景不飘,连点只出祝福、不带动画;
/// 设置窗口看不见时整层摘掉。见 14 章决策 291、294。
@MainActor
final class SeasonalEasterEggState: ObservableObject {
    static let shared = SeasonalEasterEggState()

    /// `debug/seasonal?festival=…`(或 `christmas=on|off`)强制的节日,nil = 跟日期走。只在进程里,重启回到跟日期走。
    @Published var override: SeasonalEasterEgg.Forced?
    /// `debug/seasonal?burst=1`:关于页收到后照连点凑够那样来一阵。
    let burstRequests = PassthroughSubject<Void, Never>()

    /// 这一刻是哪个节日。设置窗口根视图每次重算时读一次:节日边界在窗口开着时跨过去,下次打开或页面重算时生效。
    var festival: SeasonalEasterEgg.Festival? {
        SeasonalEasterEgg.activeFestival(override: override, date: Date())
    }

    var debugState: [String: Any] {
        let now = Date()
        let active = festival
        let christmasOverride: Any
        let festivalOverride: String
        switch override {
        case let .festival(forced):
            christmasOverride = forced == .christmas
            festivalOverride = forced.rawValue
        case .off:
            christmasOverride = false
            festivalOverride = "none"
        case nil:
            christmasOverride = NSNull()
            festivalOverride = "auto"
        }
        return ["christmasOverride": christmasOverride,
                "christmasSeason": SeasonalEasterEgg.isChristmasSeason(date: now),
                "christmasActive": active == .christmas,
                "festival": active?.rawValue ?? "none",
                "festivalOverride": festivalOverride,
                "festivalByDate": SeasonalEasterEgg.festival(on: now)?.rawValue ?? "none"]
    }
}

private struct SettingsFestivalKey: EnvironmentKey {
    static let defaultValue: SeasonalEasterEgg.Festival? = nil
}

extension EnvironmentValues {
    /// 设置窗口此刻是哪个节日。只有设置窗口根视图写它;别处复用页面容器读到的是 nil。
    var settingsFestival: SeasonalEasterEgg.Festival? {
        get { self[SettingsFestivalKey.self] }
        set { self[SettingsFestivalKey.self] = newValue }
    }
}

/// 设置页的底色。节日里在底色上再铺一层飘落的粒子:挂在页面容器的 `.background` 里,所以在卡片和控件下面,也不随内容滚动。
struct SettingsPageBackdrop: View {
    @Environment(\.settingsFestival) private var festival
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.previewHostVisible) private var windowVisible

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay {
                if SeasonalEasterEgg.backdropAnimating(active: festival != nil, reduceMotion: reduceMotion,
                                                       windowVisible: windowVisible), let festival {
                    FestivalDriftLayer(festival: festival)
                        .id(festival)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// 关于页 tagline 下面那一句节日祝福,前面一个小图标。
struct FestivalGreeting: View {
    let festival: SeasonalEasterEgg.Festival

    var body: some View {
        HStack(spacing: 5) {
            mark
            Text(text)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch festival {
        case .christmas:
            Image(systemName: "snowflake")
                .foregroundStyle(Color(red: 0.45, green: 0.64, blue: 0.90))
        case .springFestival:
            FestivalLantern()
                .frame(width: 9, height: 9 * FestivalLantern.aspect)
        case .newYear:
            Image(systemName: "sparkles")
                .foregroundStyle(Color(red: 0.92, green: 0.66, blue: 0.18))
        }
    }

    private var text: String {
        switch festival {
        case .christmas:
            return L10n.t("圣诞快乐，愿你的冬天有好歌相伴")
        case .springFestival:
            return L10n.t("新春快乐，愿新的一年好歌不断")
        case .newYear:
            return SeasonalEasterEgg.isNewYearsEve(date: Date())
                ? L10n.t("愿你在好歌里迎来新的一年")
                : L10n.t("新年快乐，愿这一年有好歌相伴")
        }
    }
}

// MARK: - 粒子贴图与颜色

@MainActor
private enum ParticleArt {
    /// 贴图按 2 倍画,发射单元的 `contentsScale` 跟着设 2。
    static let scale: CGFloat = 2

    /// 一片雪 / 一颗光点:中心实、边缘柔的白色圆点,32 像素 = 16pt。颜色由发射单元的 `color` 乘上去。
    static let glow: CGImage? = draw(width: 32, height: 32) { ctx in
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85),
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.45, 1]) else { return }
        let center = CGPoint(x: 16, y: 16)
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 16, options: [])
    }

    /// 一条彩带 / 一粒碎屑:白色小圆角矩形,10×18 像素。
    static let ribbon: CGImage? = draw(width: 10, height: 18) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 10, height: 18), cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
    }

    /// 一盏小红灯笼:跟关于页图标上那盏同一份画法,画成 14×21pt 的贴图;自带颜色,发射单元的 `color` 只调透明度。
    static let lantern: CGImage? = {
        let renderer = ImageRenderer(content: FestivalLantern().frame(width: 14, height: 14 * FestivalLantern.aspect))
        renderer.scale = scale
        return renderer.cgImage
    }()

    private static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(ctx)
        return ctx.makeImage()
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// 粒子的颜色,按深浅外观取。
private enum ParticleColor {
    /// 雪的颜色:深色外观白色;浅色外观底色接近白,换成淡蓝灰才看得见。
    static func snow(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : CGColor(srgbRed: 0.56, green: 0.67, blue: 0.84, alpha: 1)
    }

    /// 金色:深色外观亮金;浅色外观压暗一档,不然在接近白的底色上看不见。
    static func gold(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 1.0, green: 0.84, blue: 0.45, alpha: 1)
            : CGColor(srgbRed: 0.86, green: 0.62, blue: 0.16, alpha: 1)
    }

    static func white(alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }
}

// MARK: - 背景飘落

/// 背景飘落的一档粒子。
private struct DriftKind {
    let art: CGImage?
    let birthRate: Float
    let scale: CGFloat
    let scaleRange: CGFloat
    let velocity: CGFloat
    /// 颜色(含透明度),按深浅外观取。
    let color: (_ dark: Bool) -> CGColor
    var spin: CGFloat = 0
    var spinRange: CGFloat = 0
}

/// 一个节日的背景飘落:几档粒子,往下落还是往上飘。
private struct DriftStyle {
    let kinds: [DriftKind]
    /// true = 从下沿之外生出、往上飘出上沿;false = 从上沿之外往下落。
    let rises: Bool

    /// 圣诞:两档雪片,每秒共约 1.5 片,直径 2～8pt。
    /// 春节:每七八秒一盏小红灯笼,加每秒约 1 粒慢慢转的金色碎屑。
    /// 元旦:两档金色光点往上飘,每秒共约 1.2 颗。
    @MainActor
    static func of(_ festival: SeasonalEasterEgg.Festival) -> DriftStyle {
        switch festival {
        case .christmas:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.glow, birthRate: 1.2, scale: 0.22, scaleRange: 0.08, velocity: 18,
                          color: { ParticleColor.snow(dark: $0).copy(alpha: 0.7)! }),
                DriftKind(art: ParticleArt.glow, birthRate: 0.35, scale: 0.42, scaleRange: 0.08, velocity: 26,
                          color: { ParticleColor.snow(dark: $0).copy(alpha: 0.8)! }),
            ], rises: false)
        case .springFestival:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.lantern, birthRate: 0.13, scale: 0.8, scaleRange: 0.15, velocity: 16,
                          color: { _ in ParticleColor.white(alpha: 0.85) }),
                DriftKind(art: ParticleArt.ribbon, birthRate: 1.0, scale: 0.36, scaleRange: 0.1, velocity: 22,
                          color: { ParticleColor.gold(dark: $0).copy(alpha: 0.8)! }, spin: 0.8, spinRange: 2),
            ], rises: false)
        case .newYear:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.glow, birthRate: 0.9, scale: 0.2, scaleRange: 0.08, velocity: 16,
                          color: { ParticleColor.gold(dark: $0).copy(alpha: 0.75)! }),
                DriftKind(art: ParticleArt.glow, birthRate: 0.3, scale: 0.36, scaleRange: 0.08, velocity: 22,
                          color: { ParticleColor.gold(dark: $0).copy(alpha: 0.85)! }),
            ], rises: true)
        }
    }
}

/// 页面背景那层慢慢飘的粒子。换节日时外面用 `.id(festival)` 整个换一个。
private struct FestivalDriftLayer: NSViewRepresentable {
    let festival: SeasonalEasterEgg.Festival

    func makeNSView(context: Context) -> FestivalDriftNSView { FestivalDriftNSView(style: .of(festival)) }
    func updateNSView(_ view: FestivalDriftNSView, context: Context) {}
}

/// 粒子从视图上沿(往上飘的从下沿)之外的一条线上生出,飘出对面那条边。线形发射器的经度从线的法向起算,0 就是朝下、π 朝上;
/// 别按 xy 平面的角度写成 -π/2,那样粒子是横着飘的。
///
/// 发射器等排出真实尺寸、挂进窗口之后才建:每颗活多久按页面高度算,起始时间往前拨一整轮再挂上去,打开页面时已经铺满。
/// 这两样只在挂上之前设才算数,所以页面高度或外观变了就整个重建,宽度变了只挪发射线。
@MainActor
private final class FestivalDriftNSView: NSView {
    private static let velocityRange: CGFloat = 6

    private let style: DriftStyle
    private var emitter: CAEmitterLayer?
    private var builtHeight: CGFloat = 0

    init(style: DriftStyle) {
        self.style = style
        super.init(frame: .zero)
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
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: style.rises ? -10 : bounds.height + 10)
        emitter.emitterSize = CGSize(width: bounds.width + 40, height: 1)
    }

    private func rebuild(in host: CALayer) {
        emitter?.removeFromSuperlayer()
        let dark = ParticleArt.isDark(effectiveAppearance)
        let fresh = CAEmitterLayer()
        fresh.emitterShape = .line
        fresh.emitterMode = .outline
        var longest: Float = 0
        fresh.emitterCells = style.kinds.map { kind in
            let cell = CAEmitterCell()
            cell.contents = kind.art
            cell.contentsScale = ParticleArt.scale
            cell.birthRate = kind.birthRate
            cell.scale = kind.scale
            cell.scaleRange = kind.scaleRange
            cell.velocity = kind.velocity
            cell.velocityRange = Self.velocityRange
            cell.emissionLongitude = style.rises ? .pi : 0
            cell.emissionRange = 0.25
            cell.alphaRange = 0.2
            cell.color = kind.color(dark)
            cell.spin = kind.spin
            cell.spinRange = kind.spinRange
            // 活到飘出对面那条边为止:按最慢的那一档算,再多留一点。
            cell.lifetime = Float((bounds.height + 30) / max(kind.velocity - Self.velocityRange, 1)) + 2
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

// MARK: - 连点图标的那一阵

/// 关于页整页上的一层:`trigger` 每变一次来一阵这个节日的粒子,同时浮出一句祝福。平时是空的,不吃点击。
/// 换节日时外面用 `.id(festival)` 整个换一个。
struct FestivalBurstOverlay: View {
    let festival: SeasonalEasterEgg.Festival
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var greetingShown = false
    /// 祝福收起的失效令牌:几秒内又来一阵时,上一阵的计时到点不把这一阵的祝福提前收掉。
    @State private var greetingToken = 0

    static let greetingSeconds: UInt64 = 3

    var body: some View {
        ZStack {
            if SeasonalEasterEgg.burstStyle(reduceMotion: reduceMotion) == .particles {
                FestivalBurstLayer(festival: festival, trigger: trigger)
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

private struct FestivalBurstLayer: NSViewRepresentable {
    let festival: SeasonalEasterEgg.Festival
    let trigger: Int

    func makeNSView(context: Context) -> FestivalBurstNSView { FestivalBurstNSView(festival: festival, trigger: trigger) }

    func updateNSView(_ view: FestivalBurstNSView, context: Context) {
        view.fireIfNeeded(trigger)
    }
}

/// 一阵:圣诞和春节从上沿之外撒 1 秒(圣诞是雪片加红绿金粉四色彩带,春节是红、金两色碎屑加金色圆点),边掉边转,
/// 最慢的一颗落出下沿后整层摘掉;元旦在页面上半截先后炸开四朵烟花,每朵向四周散开、往下坠、渐隐,三四秒后摘掉。
@MainActor
private final class FestivalBurstNSView: NSView {
    private static let emitSeconds: Double = 1
    private static let lifetime: Float = 6
    private static let christmasRibbons: [CGColor] = [
        CGColor(srgbRed: 0.86, green: 0.20, blue: 0.24, alpha: 1),
        CGColor(srgbRed: 0.20, green: 0.62, blue: 0.38, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.76, blue: 0.30, alpha: 1),
        CGColor(srgbRed: 0.98, green: 0.60, blue: 0.74, alpha: 1),
    ]
    private static let springFlecks: [CGColor] = [
        CGColor(srgbRed: 0.86, green: 0.16, blue: 0.18, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.76, blue: 0.30, alpha: 1),
        CGColor(srgbRed: 0.90, green: 0.58, blue: 0.14, alpha: 1),
    ]

    /// 元旦的一朵烟花:在页面里的位置(相对宽高,y 从下往上)、比第一朵晚几秒、颜色。
    private struct Shell {
        let x: CGFloat
        let y: CGFloat
        let delay: Double
        let color: CGColor
    }

    private static let shells: [Shell] = [
        Shell(x: 0.28, y: 0.72, delay: 0, color: CGColor(srgbRed: 1.0, green: 0.80, blue: 0.36, alpha: 1)),
        Shell(x: 0.70, y: 0.78, delay: 0.45, color: CGColor(srgbRed: 1.0, green: 0.55, blue: 0.62, alpha: 1)),
        Shell(x: 0.50, y: 0.60, delay: 0.9, color: CGColor(srgbRed: 0.55, green: 0.75, blue: 1.0, alpha: 1)),
        Shell(x: 0.80, y: 0.56, delay: 1.35, color: CGColor(srgbRed: 1.0, green: 0.88, blue: 0.62, alpha: 1)),
    ]
    /// 一朵烟花喷多久、每颗火花活多久。
    private static let shellSparkSeconds: Double = 0.08
    private static let sparkLifetime: Float = 1.6

    private let festival: SeasonalEasterEgg.Festival
    private var firedTrigger: Int

    init(festival: SeasonalEasterEgg.Festival, trigger: Int) {
        self.festival = festival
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
        switch festival {
        case .christmas, .springFestival: rain(in: layer)
        case .newYear: fireworks(in: layer)
        }
    }

    private func rainCells(dark: Bool) -> [CAEmitterCell] {
        func pieces(_ colors: [CGColor], birthRate: Float, scale: CGFloat) -> [CAEmitterCell] {
            colors.map { color in
                let cell = CAEmitterCell()
                cell.contents = ParticleArt.ribbon
                cell.contentsScale = ParticleArt.scale
                cell.birthRate = birthRate
                cell.scale = scale
                cell.scaleRange = scale / 3
                cell.color = color
                cell.spin = 3
                cell.spinRange = 6
                return cell
            }
        }
        let dots = CAEmitterCell()
        dots.contents = ParticleArt.glow
        dots.contentsScale = ParticleArt.scale
        switch festival {
        case .springFestival:
            dots.birthRate = 20
            dots.scale = 0.22
            dots.scaleRange = 0.1
            dots.color = ParticleColor.gold(dark: dark).copy(alpha: 0.95)
            return [dots] + pieces(Self.springFlecks, birthRate: 10, scale: 0.6)
        default:
            dots.birthRate = 45
            dots.scale = 0.34
            dots.scaleRange = 0.14
            dots.color = ParticleColor.snow(dark: dark).copy(alpha: 0.9)
            dots.alphaRange = 0.15
            return [dots] + pieces(Self.christmasRibbons, birthRate: 7, scale: 0.9)
        }
    }

    private func rain(in layer: CALayer) {
        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .line
        emitter.emitterMode = .outline
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.height + 12)
        emitter.emitterSize = CGSize(width: bounds.width, height: 1)
        let cells = rainCells(dark: ParticleArt.isDark(effectiveAppearance))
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

    private func fireworks(in layer: CALayer) {
        for shell in Self.shells {
            Task { @MainActor [weak self, weak layer] in
                try? await Task.sleep(nanoseconds: UInt64(shell.delay * 1_000_000_000))
                guard let self, let layer else { return }
                let emitter = CAEmitterLayer()
                emitter.frame = self.bounds
                emitter.emitterShape = .point
                emitter.emitterPosition = CGPoint(x: self.bounds.width * shell.x, y: self.bounds.height * shell.y)
                let spark = CAEmitterCell()
                spark.contents = ParticleArt.glow
                spark.contentsScale = ParticleArt.scale
                spark.birthRate = 500
                spark.lifetime = Self.sparkLifetime
                spark.lifetimeRange = 0.3
                spark.velocity = 95
                spark.velocityRange = 25
                spark.emissionRange = 2 * .pi
                spark.yAcceleration = -45
                spark.scale = 0.2
                spark.scaleRange = 0.06
                spark.scaleSpeed = -0.06
                spark.alphaSpeed = -0.6
                spark.color = shell.color
                emitter.emitterCells = [spark]
                emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
                layer.addSublayer(emitter)
                try? await Task.sleep(nanoseconds: UInt64(Self.shellSparkSeconds * 1_000_000_000))
                emitter.birthRate = 0
                try? await Task.sleep(nanoseconds: UInt64(Double(Self.sparkLifetime + 0.4) * 1_000_000_000))
                emitter.removeFromSuperlayer()
            }
        }
    }
}
