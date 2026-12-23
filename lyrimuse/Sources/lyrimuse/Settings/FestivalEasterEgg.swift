import AppKit
import Combine
import LyrimuseCore
import LyrimuseOrnament
import QuartzCore
import SwiftUI

/// 设置窗口的节日彩蛋:圣诞(12 月 20 日到 26 日)、元旦(12 月 31 日和 1 月 1 日)、春节(农历除夕到正月初七)、
/// 情人节(2 月 14 日)、万圣节(10 月 31 日)、愚人节(4 月 1 日)、中秋(农历八月十五)、世界音乐日(6 月 21 日),
/// 判据在 Core `SeasonalEasterEgg`,没有用户开关。八个节日共用同一套骨架,只换素材:
/// - 设置各页的底色上飘一层稀疏的粒子(`SettingsPageBackdrop`):圣诞是雪,春节是小红灯笼和金色碎屑,元旦是往上飘的金色光点,
///   情人节是往上飘的粉红小爱心,万圣节是往上飞的小蝙蝠和橙色光点,愚人节是往上飘的倒立音符和问号,中秋是飘落的桂花,
///   世界音乐日是往上飘的六色正立音符;在卡片和控件下面,不吃点击;
/// - 关于页的 App 图标换成这个节日的一张(`LyrimuseFestivalAppIcon`),图标下多一句祝福(`FestivalGreeting`);
/// - 关于页连点图标 5 次(2 秒内)来一阵(`FestivalBurstOverlay`):圣诞掉雪和彩带,春节撒金红碎屑,元旦放几朵烟花,
///   情人节从下沿飘上来一阵爱心,万圣节一群蝙蝠横穿页面,愚人节撒问号和彩纸、图标原地转一圈,中秋从下沿升起一轮满月再散成金点,
///   世界音乐日从四个角同时喷出彩色音符;同时飘一句祝福,界面上不提示有这回事。约 1/50 换成金色版:全金碎屑加一张金唱片
///   从上沿转着落下(`SeasonalEasterEgg.isGoldenBurst`)。
///
/// 设置卡片边上还慢慢堆起飘落的那几样东西(`FestivalPile.swift`)。
///
/// 愚人节只开视觉玩笑:不碰歌词、播放、设置值,不弹假提示。
///
/// 动效全交给 Core Animation 的粒子发射器(`CAEmitterLayer`),由渲染服务播,主线程不参与;别换成 `TimelineView` 逐帧算
/// 粒子位置,那样页面开着就每帧重排整个设置窗口(同 14 章决策 43)。系统「减弱动态效果」开着时背景不飘,连点只出祝福、不带动画;
/// 设置窗口看不见时整层摘掉。见 14 章决策 291、294、295、302、346。
///
/// 节日里的程序坞图标和 App 里跟着换的图标在 `FestivalDockIconController`,跟这里共用判据和调试深链。
@MainActor
final class SeasonalEasterEggState: ObservableObject {
    static let shared = SeasonalEasterEggState()

    /// `debug/seasonal?festival=…`(或 `christmas=on|off`)强制的节日,nil = 跟日期走。只在进程里,重启回到跟日期走。
    @Published var override: SeasonalEasterEgg.Forced?
    /// `debug/seasonal?burst=1`:关于页收到后照连点凑够那样来一阵。值为 true(`burst=gold`)时这一阵直接是金色版。
    let burstRequests = PassthroughSubject<Bool, Never>()
    /// 关于页来过几阵、其中几阵是金色版(本进程里,`debug/state` 读)。只记数,不发布。
    var bursts = 0
    var goldenBursts = 0
    /// 侧栏底部的摆件放不放得下、画多大(`FestivalSidebarFooter`)。放在这里不放进根视图的状态:位置一变只动摆件。
    let sidebarLayout = FestivalSidebarLayout()
    /// 侧栏上此刻那件摆件,调试深链和 `debug/state` 用。
    weak var sidebarOrnament: FestivalOrnamentView?
    /// 摆件播过几次、正在播时加过几把粒子(本进程里,`debug/state` 读)。只记数,不发布。
    var ornamentPlays = 0
    var ornamentEncores = 0
    /// 背景飘落层整层重建过几次(本进程里,`debug/state` 读)。只记数,不发布:界面不跟它重画。
    var backdropRebuilds = 0

    /// 这一刻是哪个节日。设置窗口根视图每次重算时读一次:节日边界在窗口开着时跨过去,下次打开或页面重算时生效。
    var festival: SeasonalEasterEgg.Festival? {
        SeasonalEasterEgg.activeFestival(override: override, date: Date())
    }

    var debugState: [String: Any] {
        let now = Date()
        let active = festival
        let christmasOverride: Any
        switch override {
        case let .festival(forced): christmasOverride = forced == .christmas
        case .off: christmasOverride = false
        case nil: christmasOverride = NSNull()
        }
        return ["christmasOverride": christmasOverride,
                "christmasSeason": SeasonalEasterEgg.isChristmasSeason(date: now),
                "christmasActive": active == .christmas,
                "festival": active?.rawValue ?? "none",
                "festivalOverride": SeasonalEasterEgg.Forced.queryValue(override),
                "festivalByDate": SeasonalEasterEgg.festival(on: now)?.rawValue ?? "none",
                "sidebarAboutIcon": sidebarAboutIconName(active),
                "sidebarOrnament": sidebarLayout.debugState
                    .merging(sidebarOrnament?.debugState ?? ["mounted": false]) { $1 }
                    .merging(["plays": ornamentPlays, "encores": ornamentEncores]) { $1 },
                "pile": FestivalPileKeeper.shared.debugState,
                "backdropRebuilds": backdropRebuilds,
                "bursts": bursts,
                "goldenBursts": goldenBursts,
                "dockIcon": FestivalDockIconController.shared.debugFestival,
                "dockIconSetMilliseconds": FestivalDockIconController.shared.debugSetMilliseconds,
                "inAppIcon": FestivalDockIconController.shared.debugInAppIcon,
                "notchIdleIcon": NotchOwnAppIcon.shared.debugFestival]
    }

    private func sidebarAboutIconName(_ festival: SeasonalEasterEgg.Festival?) -> String {
        switch SeasonalEasterEgg.sidebarAboutGlyph(for: festival) {
        case let .symbol(name)?: return name
        case .lantern?: return "lantern"
        case .bat?: return "bat"
        case nil: return SettingsTab.about.icon
        }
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
            // 纯装饰,祝福本身已说清是哪个节日;SF Symbols 自带按符号名的读屏标签,不藏的话旁白会先单独念一遍「雪花 / 爱心」。
            mark
                .accessibilityHidden(true)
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
        case .valentine:
            Image(systemName: "heart.fill")
                .foregroundStyle(Color(red: 0.93, green: 0.36, blue: 0.52))
        case .halloween:
            FestivalBatShape()
                .fill(Color(red: 0.55, green: 0.42, blue: 0.72))
                .frame(width: 18, height: 18 * FestivalBatShape.aspect)
        case .aprilFools:
            Image(systemName: "music.note")
                .rotationEffect(.degrees(180))
                .foregroundStyle(Color(red: 0.56, green: 0.36, blue: 0.85))
        case .midAutumn:
            Image(systemName: "moon.fill")
                .foregroundStyle(Color(red: 0.93, green: 0.70, blue: 0.22))
        case .worldMusicDay:
            Image(systemName: "music.mic")
                .foregroundStyle(Color(red: 0.07, green: 0.60, blue: 0.58))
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
        case .valentine:
            return L10n.t("情人节快乐，愿你和喜欢的歌相遇")
        case .halloween:
            return L10n.t("万圣节快乐，愿今夜有好歌相伴")
        case .aprilFools:
            return L10n.t("愚人节快乐，今天的歌词句句当真")
        case .midAutumn:
            return L10n.t("中秋快乐，愿今晚的月色配好歌")
        case .worldMusicDay:
            return L10n.t("世界音乐日快乐，愿处处都有歌声")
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

    /// 一盏小红灯笼,画成 14×21pt 的贴图;自带颜色,发射单元的 `color` 只调透明度。
    static let lantern: CGImage? = {
        let renderer = ImageRenderer(content: FestivalLantern().frame(width: 14, height: 14 * FestivalLantern.aspect))
        renderer.scale = scale
        return renderer.cgImage
    }()

    /// 一颗心(16pt 宽)/ 一只蝙蝠(22pt 宽):白色剪影,跟关于页、祝福前那颗心和那只蝙蝠同一份轮廓。颜色由发射单元的 `color` 乘上去。
    static let heart: CGImage? = silhouette(FestivalHeartShape(), width: 16, aspect: FestivalHeartShape.aspect)
    static let bat: CGImage? = silhouette(FestivalBatShape(), width: 22, aspect: FestivalBatShape.aspect)

    /// 一个问号 / 一个倒过来的八分音符(SF Symbol,约 18pt):白色,颜色由发射单元的 `color` 乘上去。
    /// 发射单元没有初始角度,倒立要画进贴图里。
    static let questionMark: CGImage? = symbol("questionmark", weight: .heavy, upsideDown: false)
    static let upsideDownNote: CGImage? = symbol("music.note", weight: .semibold, upsideDown: true)

    /// 世界音乐日的三种正立音符 ♪ ♫ ♬(约 18pt):白色,颜色由发射单元的 `color` 乘上去。跟愚人节的倒立音符拉开:正立、六色。
    static let notes: [CGImage?] = ["♪", "♫", "♬"].map { glyph in
        let renderer = ImageRenderer(content: Text(glyph).font(.system(size: 18, weight: .bold)).foregroundStyle(Color.white))
        renderer.scale = scale
        return renderer.cgImage
    }

    /// 一朵桂花:四片圆瓣的白色小花,14 像素 = 7pt。颜色由发射单元的 `color` 乘上去。
    static let osmanthus: CGImage? = draw(width: 14, height: 14) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        for (dx, dy) in [(0, 3.6), (3.6, 0), (0, -3.6), (-3.6, 0)] as [(CGFloat, CGFloat)] {
            ctx.fillEllipse(in: CGRect(x: 7 + dx - 3.4, y: 7 + dy - 3.4, width: 6.8, height: 6.8))
        }
    }

    /// 中秋那一阵升起的满月(80pt);自带颜色。
    static let fullMoon: CGImage? = {
        let renderer = ImageRenderer(content: FestivalFullMoon().frame(width: 80, height: 80))
        renderer.scale = scale
        return renderer.cgImage
    }()

    /// 金色版那一阵落下的金唱片(64pt):金色盘面带几圈纹路和一道高光,中间深金色标签、白色小孔;自带颜色。
    static let goldRecord: CGImage? = draw(width: 128, height: 128) { ctx in
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let center = CGPoint(x: 64, y: 64)
        let disc = [CGColor(srgbRed: 1.0, green: 0.90, blue: 0.56, alpha: 1),
                    CGColor(srgbRed: 0.93, green: 0.72, blue: 0.26, alpha: 1),
                    CGColor(srgbRed: 0.72, green: 0.50, blue: 0.12, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: disc, locations: [0, 0.55, 1]) {
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x: 2, y: 2, width: 124, height: 124))
            ctx.clip()
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: 46, y: 82), startRadius: 0, endCenter: center,
                                   endRadius: 66, options: [.drawsAfterEndLocation])
            ctx.restoreGState()
        }
        ctx.setStrokeColor(CGColor(srgbRed: 0.62, green: 0.42, blue: 0.08, alpha: 0.45))
        ctx.setLineWidth(1.2)
        for radius in stride(from: 28.0, through: 58.0, by: 6.0) {
            ctx.strokeEllipse(in: CGRect(x: 64 - radius, y: 64 - radius, width: 2 * radius, height: 2 * radius))
        }
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55))
        ctx.setLineWidth(5)
        ctx.addArc(center: center, radius: 46, startAngle: .pi * 0.62, endAngle: .pi * 0.82, clockwise: false)
        ctx.strokePath()
        ctx.setFillColor(CGColor(srgbRed: 0.80, green: 0.46, blue: 0.10, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 44, y: 44, width: 40, height: 40))
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.96, blue: 0.86, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 60, y: 60, width: 8, height: 8))
    }

    private static func symbol(_ name: String, weight: Font.Weight, upsideDown: Bool) -> CGImage? {
        let renderer = ImageRenderer(content: Image(systemName: name)
            .font(.system(size: 18, weight: weight))
            .foregroundStyle(Color.white)
            .rotationEffect(.degrees(upsideDown ? 180 : 0)))
        renderer.scale = scale
        return renderer.cgImage
    }

    private static func silhouette(_ shape: some Shape, width: CGFloat, aspect: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: shape.fill(Color.white).frame(width: width, height: width * aspect))
        renderer.scale = scale
        return renderer.cgImage
    }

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

    /// 情人节的粉、红:两种外观一样,浅色底上也够深。
    static func pink(alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: 0.96, green: 0.48, blue: 0.62, alpha: alpha)
    }

    static func rose(alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: 0.88, green: 0.22, blue: 0.36, alpha: alpha)
    }

    /// 蝙蝠:深色外观淡紫灰,浅色外观深紫。
    static func bat(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 0.72, green: 0.64, blue: 0.86, alpha: 1)
            : CGColor(srgbRed: 0.30, green: 0.22, blue: 0.40, alpha: 1)
    }

    /// 愚人节的紫、青:深色外观亮一档,浅色外观压暗一档。
    static func jesterPurple(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 0.74, green: 0.58, blue: 0.98, alpha: 1)
            : CGColor(srgbRed: 0.52, green: 0.32, blue: 0.80, alpha: 1)
    }

    static func jesterTeal(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 0.36, green: 0.84, blue: 0.80, alpha: 1)
            : CGColor(srgbRed: 0.10, green: 0.54, blue: 0.54, alpha: 1)
    }

    /// 南瓜橙:深色外观亮橙;浅色外观压暗一档。
    static func pumpkin(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 1.0, green: 0.62, blue: 0.24, alpha: 1)
            : CGColor(srgbRed: 0.92, green: 0.48, blue: 0.10, alpha: 1)
    }

    /// 桂花的橙黄:深色外观亮一档,浅色外观压暗一档。
    static func osmanthus(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 1.0, green: 0.76, blue: 0.32, alpha: 1)
            : CGColor(srgbRed: 0.90, green: 0.56, blue: 0.10, alpha: 1)
    }

    /// 金色版那一阵的四档金:跟灵动岛里程碑碎屑同一组(`NotchMilestoneConfetti`)。
    static let goldenFlecks: [CGColor] = [
        CGColor(srgbRed: 0.93, green: 0.82, blue: 0.56, alpha: 1),
        CGColor(srgbRed: 1.0, green: 0.95, blue: 0.81, alpha: 1),
        CGColor(srgbRed: 0.85, green: 0.66, blue: 0.35, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.89, blue: 0.69, alpha: 1),
    ]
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
    /// 按这一档的寿命(秒)给每秒转速的上限;nil = 用 `spinRange`。
    var spinRangeForLifetime: ((Double) -> Double)?
}

/// 一个节日的背景飘落:几档粒子,往下落还是往上飘。
private struct DriftStyle {
    let kinds: [DriftKind]
    /// true = 从下沿之外生出、往上飘出上沿;false = 从上沿之外往下落。
    let rises: Bool

    /// 圣诞:两档雪片,每秒共约 1.5 片,直径 2～8pt。
    /// 春节:每七八秒一盏小红灯笼,加每秒约 1 粒慢慢转的金色碎屑。
    /// 元旦:两档金色光点往上飘,每秒共约 1.2 颗。
    /// 情人节:粉、红两档小爱心往上飘,每秒共约 0.5 颗,不转。
    /// 万圣节:每四五秒一只小蝙蝠往上飞,加每秒约 0.5 颗橙色光点往上飘。
    /// 愚人节:紫色倒立音符和青色问号往上飘(「颠倒」的玩笑),每秒共约 0.5 个,问号微微晃。
    /// 中秋:桂花慢慢转着飘落,每秒约 0.8 朵,加每秒约 0.25 颗淡金光点。
    /// 世界音乐日:六色正立音符(♪ ♫ ♬ 轮着)往上飘,每秒共约 0.54 个,不转。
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
        case .valentine:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.heart, birthRate: 0.36, scale: 0.55, scaleRange: 0.12, velocity: 16,
                          color: { _ in ParticleColor.pink(alpha: 0.7) }),
                DriftKind(art: ParticleArt.heart, birthRate: 0.14, scale: 0.8, scaleRange: 0.12, velocity: 22,
                          color: { _ in ParticleColor.rose(alpha: 0.65) }),
            ], rises: true)
        case .halloween:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.bat, birthRate: 0.22, scale: 0.6, scaleRange: 0.12, velocity: 20,
                          color: { ParticleColor.bat(dark: $0).copy(alpha: 0.6)! }),
                DriftKind(art: ParticleArt.glow, birthRate: 0.5, scale: 0.2, scaleRange: 0.06, velocity: 14,
                          color: { ParticleColor.pumpkin(dark: $0).copy(alpha: 0.75)! }),
            ], rises: true)
        case .aprilFools:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.upsideDownNote, birthRate: 0.3, scale: 0.7, scaleRange: 0.12, velocity: 16,
                          color: { ParticleColor.jesterPurple(dark: $0).copy(alpha: 0.6)! }),
                DriftKind(art: ParticleArt.questionMark, birthRate: 0.2, scale: 0.75, scaleRange: 0.1, velocity: 20,
                          color: { ParticleColor.jesterTeal(dark: $0).copy(alpha: 0.6)! },
                          spinRangeForLifetime: SeasonalEasterEgg.driftQuestionSpinRange(lifetime:)),
            ], rises: true)
        case .midAutumn:
            return DriftStyle(kinds: [
                DriftKind(art: ParticleArt.osmanthus, birthRate: 0.8, scale: 0.75, scaleRange: 0.2, velocity: 18,
                          color: { ParticleColor.osmanthus(dark: $0).copy(alpha: 0.8)! }, spin: 0.5, spinRange: 1.5),
                DriftKind(art: ParticleArt.glow, birthRate: 0.25, scale: 0.2, scaleRange: 0.06, velocity: 14,
                          color: { ParticleColor.gold(dark: $0).copy(alpha: 0.6)! }),
            ], rises: false)
        case .worldMusicDay:
            let colors = WorldMusicPalette.cgColors(alpha: 0.6)
            return DriftStyle(kinds: colors.indices.map { i in
                DriftKind(art: ParticleArt.notes[i % ParticleArt.notes.count], birthRate: 0.09, scale: 0.7, scaleRange: 0.12,
                          velocity: 18, color: { _ in colors[i] })
            }, rises: true)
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
/// 这两样只在挂上之前设才算数,所以外观变了、页面变得比建的时候高就整个重建,别的尺寸变化只挪发射线。变高的那次重建等高度
/// 停下来再做(`SeasonalEasterEgg.backdropSettleSeconds`),拖着窗口改大小时别每帧重建。
@MainActor
private final class FestivalDriftNSView: NSView {
    private static let velocityRange: CGFloat = 6

    private let style: DriftStyle
    private var emitter: CAEmitterLayer?
    private var builtHeight: CGFloat = 0
    private var pendingRebuild: DispatchWorkItem?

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
        guard let emitter else {
            rebuild(in: host)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(emitter)
        CATransaction.commit()
        if SeasonalEasterEgg.backdropNeedsRebuild(builtHeight: Double(builtHeight), height: Double(bounds.height)) {
            scheduleRebuild()
        }
    }

    /// 页面比建的时候高了:等高度停下来再重建一次,期间每次变化都往后推。
    private func scheduleRebuild() {
        pendingRebuild?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRebuild = nil
            guard self.window != nil, let host = self.layer,
                  SeasonalEasterEgg.backdropNeedsRebuild(builtHeight: Double(self.builtHeight), height: Double(self.bounds.height))
            else { return }
            self.rebuild(in: host)
        }
        pendingRebuild = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SeasonalEasterEgg.backdropSettleSeconds, execute: work)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        pendingRebuild?.cancel()
        pendingRebuild = nil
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
        pendingRebuild?.cancel()
        pendingRebuild = nil
        emitter?.removeFromSuperlayer()
        emitter = nil
    }

    private func place(_ emitter: CAEmitterLayer) {
        emitter.frame = bounds
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: style.rises ? -10 : bounds.height + 10)
        emitter.emitterSize = CGSize(width: bounds.width + 40, height: 1)
    }

    private func rebuild(in host: CALayer) {
        pendingRebuild?.cancel()
        pendingRebuild = nil
        SeasonalEasterEggState.shared.backdropRebuilds += 1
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
            // 活到飘出对面那条边为止:按这一档最慢的速度算,再多留一点。
            let lifetime = SeasonalEasterEgg.driftLifetime(pageHeight: Double(bounds.height), velocity: Double(kind.velocity),
                                                           velocityRange: Double(Self.velocityRange))
            cell.lifetime = Float(lifetime)
            cell.spin = kind.spin
            cell.spinRange = kind.spinRangeForLifetime.map { CGFloat($0(lifetime)) } ?? kind.spinRange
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
/// `golden` 跟 `trigger` 同时改:这一阵是不是金色版。换节日时外面用 `.id(festival)` 整个换一个。
struct FestivalBurstOverlay: View {
    let festival: SeasonalEasterEgg.Festival
    let trigger: Int
    var golden = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var greetingShown = false
    /// 祝福收起的失效令牌:几秒内又来一阵时,上一阵的计时到点不把这一阵的祝福提前收掉。
    @State private var greetingToken = 0

    static let greetingSeconds: UInt64 = 3

    var body: some View {
        ZStack {
            if SeasonalEasterEgg.burstStyle(reduceMotion: reduceMotion) == .particles {
                FestivalBurstLayer(festival: festival, trigger: trigger, golden: golden)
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
    let golden: Bool

    func makeNSView(context: Context) -> FestivalBurstNSView { FestivalBurstNSView(festival: festival, trigger: trigger) }

    func updateNSView(_ view: FestivalBurstNSView, context: Context) {
        view.fireIfNeeded(trigger, golden: golden)
    }
}

/// 一阵:圣诞和春节从上沿之外撒 1 秒(圣诞是雪片加红绿金粉四色彩带,春节是红、金两色碎屑加金色圆点),边掉边转,
/// 最慢的一颗落出下沿后整层摘掉;情人节反过来,从下沿之外往上飘 1 秒粉红爱心;元旦在页面上半截先后炸开四朵烟花,
/// 每朵向四周散开、往下坠、渐隐,三四秒后摘掉;万圣节一群蝙蝠从左沿之外飞进来,略往上斜着横穿页面,从右沿飞出去后摘掉;
/// 愚人节从上沿之外撒 1 秒紫、青、芥黄、珊瑚四色彩纸加同色问号,图标原地转一圈在关于页那一侧做(`burstSpinsIcon`);
/// 中秋一轮满月从下沿之外升到页面中间偏上,停一下后散成一圈金点和几朵桂花,月亮同时放大淡出;世界音乐日四个角同时往页面中间
/// 喷六色音符(经度同蝙蝠那样按 xy 平面算,y 朝上)。金色版不分节日:从上沿之外撒 1 秒全金碎屑,同时一张金唱片从上沿之外
/// 转着落出下沿。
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
    private static let jesterConfetti: [CGColor] = [
        CGColor(srgbRed: 0.60, green: 0.38, blue: 0.90, alpha: 1),
        CGColor(srgbRed: 0.14, green: 0.68, blue: 0.66, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.74, blue: 0.22, alpha: 1),
        CGColor(srgbRed: 0.96, green: 0.42, blue: 0.40, alpha: 1),
    ]
    private static let valentineHearts: [CGColor] = [
        ParticleColor.pink(alpha: 0.95),
        ParticleColor.rose(alpha: 0.95),
        CGColor(srgbRed: 1.0, green: 0.72, blue: 0.80, alpha: 0.95),
    ]
    /// 万圣节那一群蝙蝠:喷多久、每秒几只、飞多快(pt/秒)。
    private static let flockSeconds: Double = 0.9
    private static let flockBirthRate: Float = 14
    private static let flockVelocity: CGFloat = 230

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
    /// 中秋满月:直径(pt)、升起要几秒、停在页面高度的哪里(相对高,从下往上)、停几秒、散开几秒。
    private static let moonDiameter: CGFloat = 80
    private static let moonRiseSeconds: Double = 1.5
    private static let moonRestHeight: CGFloat = 0.62
    private static let moonHoldSeconds: Double = 0.35
    private static let moonFadeSeconds: Double = 0.6
    /// 世界音乐日四角:喷多久、每个角每种颜色每秒几个、每个音符活多久。
    private static let jamSeconds: Double = 0.8
    private static let jamBirthRate: Float = 3
    private static let jamLifetime: Float = 2.6
    /// 金唱片:直径(pt)、从上沿外落到下沿外要几秒、这期间转几圈。
    private static let recordDiameter: CGFloat = 64
    private static let recordFallSeconds: Double = 2.6
    private static let recordTurns: Double = 2.5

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

    func fireIfNeeded(_ trigger: Int, golden: Bool) {
        guard trigger != firedTrigger, let layer else { return }
        firedTrigger = trigger
        if golden {
            rain(in: layer, rises: false, golden: true)
            dropRecord(in: layer)
            return
        }
        switch festival {
        case .christmas, .springFestival, .aprilFools: rain(in: layer, rises: false)
        case .valentine: rain(in: layer, rises: true)
        case .newYear: fireworks(in: layer)
        case .halloween: batFlock(in: layer)
        case .midAutumn: moonRise(in: layer)
        case .worldMusicDay: cornerJam(in: layer)
        }
    }

    private func rainCells(dark: Bool, golden: Bool) -> [CAEmitterCell] {
        let ribbon = ParticleArt.ribbon
        func pieces(_ colors: [CGColor], birthRate: Float, scale: CGFloat, art: CGImage?,
                    spin: CGFloat = 3, spinRange: CGFloat = 6) -> [CAEmitterCell] {
            colors.map { color in
                let cell = CAEmitterCell()
                cell.contents = art
                cell.contentsScale = ParticleArt.scale
                cell.birthRate = birthRate
                cell.scale = scale
                cell.scaleRange = scale / 3
                cell.color = color
                cell.spin = spin
                cell.spinRange = spinRange
                return cell
            }
        }
        let dots = CAEmitterCell()
        dots.contents = ParticleArt.glow
        dots.contentsScale = ParticleArt.scale
        if golden {
            dots.birthRate = 24
            dots.scale = 0.26
            dots.scaleRange = 0.1
            dots.color = ParticleColor.gold(dark: dark).copy(alpha: 0.95)
            return [dots] + pieces(ParticleColor.goldenFlecks, birthRate: 9, scale: 0.75, art: ribbon)
        }
        switch festival {
        case .springFestival:
            dots.birthRate = 20
            dots.scale = 0.22
            dots.scaleRange = 0.1
            dots.color = ParticleColor.gold(dark: dark).copy(alpha: 0.95)
            return [dots] + pieces(Self.springFlecks, birthRate: 10, scale: 0.6, art: ribbon)
        case .valentine:
            dots.birthRate = 12
            dots.scale = 0.2
            dots.scaleRange = 0.08
            dots.color = ParticleColor.pink(alpha: 0.8)
            return [dots] + pieces(Self.valentineHearts, birthRate: 8, scale: 0.8, art: ParticleArt.heart, spin: 0,
                                   spinRange: CGFloat(SeasonalEasterEgg.burstHeartSpinRange))
        case .aprilFools:
            dots.birthRate = 10
            dots.scale = 0.22
            dots.scaleRange = 0.08
            dots.color = ParticleColor.gold(dark: dark).copy(alpha: 0.9)
            return [dots] + pieces(Self.jesterConfetti, birthRate: 6, scale: 0.8, art: ribbon)
                + pieces(Self.jesterConfetti, birthRate: 3, scale: 0.85, art: ParticleArt.questionMark, spin: 1.5, spinRange: 4)
        default:
            dots.birthRate = 45
            dots.scale = 0.34
            dots.scaleRange = 0.14
            dots.color = ParticleColor.snow(dark: dark).copy(alpha: 0.9)
            dots.alphaRange = 0.15
            return [dots] + pieces(Self.christmasRibbons, birthRate: 7, scale: 0.9, art: ribbon)
        }
    }

    /// `rises` = 从下沿之外往上飘(情人节),否则从上沿之外往下撒;`golden` = 金色版的全金碎屑。
    private func rain(in layer: CALayer, rises: Bool, golden: Bool = false) {
        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .line
        emitter.emitterMode = .outline
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: rises ? -12 : bounds.height + 12)
        emitter.emitterSize = CGSize(width: bounds.width, height: 1)
        let cells = rainCells(dark: ParticleArt.isDark(effectiveAppearance), golden: golden)
        for cell in cells {
            cell.lifetime = Self.lifetime
            cell.velocity = rises ? 120 : 150
            cell.velocityRange = rises ? 40 : 60
            cell.yAcceleration = rises ? 20 : -70
            cell.emissionLongitude = rises ? .pi : 0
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

    /// 蝙蝠从页面左沿之外、纵向中间偏上的一段里飞出,经度 0 朝右(矩形发射器的经度按 xy 平面算,跟线形发射器不同),
    /// 带一点往上的加速度,飞出右沿后整层摘掉。
    private func batFlock(in layer: CALayer) {
        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .surface
        emitter.emitterPosition = CGPoint(x: -24, y: bounds.height * 0.6)
        emitter.emitterSize = CGSize(width: 1, height: bounds.height * 0.35)
        let bat = CAEmitterCell()
        bat.contents = ParticleArt.bat
        bat.contentsScale = ParticleArt.scale
        bat.birthRate = Self.flockBirthRate
        bat.velocity = Self.flockVelocity
        bat.velocityRange = 50
        bat.emissionLongitude = 0
        bat.emissionRange = 0.2
        bat.yAcceleration = 18
        bat.scale = 0.9
        bat.scaleRange = 0.3
        bat.color = ParticleColor.bat(dark: ParticleArt.isDark(effectiveAppearance)).copy(alpha: 0.9)
        let lifetime = Float((bounds.width + 60) / (Self.flockVelocity - 50)) + 0.5
        bat.lifetime = lifetime
        emitter.emitterCells = [bat]
        emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.addSublayer(emitter)
        Task { @MainActor [weak emitter] in
            try? await Task.sleep(nanoseconds: UInt64(Self.flockSeconds * 1_000_000_000))
            emitter?.birthRate = 0
            try? await Task.sleep(nanoseconds: UInt64(Double(lifetime) * 1_000_000_000))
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

    /// 中秋:满月从下沿之外升起,停一下,再放大淡出、同时从月心散开一圈金点和几朵桂花。
    private func moonRise(in layer: CALayer) {
        let moon = CALayer()
        moon.contents = ParticleArt.fullMoon
        moon.contentsScale = ParticleArt.scale
        moon.bounds = CGRect(x: 0, y: 0, width: Self.moonDiameter, height: Self.moonDiameter)
        let start = CGPoint(x: bounds.midX, y: -Self.moonDiameter)
        let rest = CGPoint(x: bounds.midX, y: bounds.height * Self.moonRestHeight)
        moon.position = rest
        let rise = CABasicAnimation(keyPath: "position")
        rise.fromValue = NSValue(point: start)
        rise.toValue = NSValue(point: rest)
        rise.duration = Self.moonRiseSeconds
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        moon.add(rise, forKey: "rise")
        layer.addSublayer(moon)
        Task { @MainActor [weak self, weak layer, weak moon] in
            try? await Task.sleep(nanoseconds: UInt64((Self.moonRiseSeconds + Self.moonHoldSeconds) * 1_000_000_000))
            guard let self, let layer, let moon else { return }
            let fade = CAAnimationGroup()
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.toValue = 1.5
            let vanish = CABasicAnimation(keyPath: "opacity")
            vanish.toValue = 0
            fade.animations = [grow, vanish]
            fade.duration = Self.moonFadeSeconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            moon.opacity = 0
            moon.add(fade, forKey: "fade")
            let emitter = CAEmitterLayer()
            emitter.frame = self.bounds
            emitter.emitterShape = .circle
            emitter.emitterMode = .outline
            emitter.emitterPosition = rest
            emitter.emitterSize = CGSize(width: Self.moonDiameter * 0.8, height: Self.moonDiameter * 0.8)
            let dark = ParticleArt.isDark(self.effectiveAppearance)
            let spark = CAEmitterCell()
            spark.contents = ParticleArt.glow
            spark.contentsScale = ParticleArt.scale
            spark.birthRate = 700
            spark.lifetime = 2.2
            spark.lifetimeRange = 0.4
            spark.velocity = 80
            spark.velocityRange = 30
            spark.emissionRange = 2 * .pi
            spark.yAcceleration = -30
            spark.scale = 0.24
            spark.scaleRange = 0.08
            spark.scaleSpeed = -0.05
            spark.alphaSpeed = -0.4
            spark.color = ParticleColor.gold(dark: dark)
            let petal = CAEmitterCell()
            petal.contents = ParticleArt.osmanthus
            petal.contentsScale = ParticleArt.scale
            petal.birthRate = 160
            petal.lifetime = 2.6
            petal.velocity = 60
            petal.velocityRange = 25
            petal.emissionRange = 2 * .pi
            petal.yAcceleration = -40
            petal.scale = 0.9
            petal.scaleRange = 0.2
            petal.spin = 1.5
            petal.spinRange = 3
            petal.alphaSpeed = -0.3
            petal.color = ParticleColor.osmanthus(dark: dark)
            emitter.emitterCells = [spark, petal]
            emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.addSublayer(emitter)
            try? await Task.sleep(nanoseconds: UInt64(Self.shellSparkSeconds * 1_000_000_000))
            emitter.birthRate = 0
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            emitter.removeFromSuperlayer()
            moon.removeFromSuperlayer()
        }
    }

    /// 世界音乐日:四个角同时往页面中间喷六色音符,喷 0.8 秒,带一点往下的加速度,活满后整层摘掉。
    private func cornerJam(in layer: CALayer) {
        let w = bounds.width
        let h = bounds.height
        let corners: [(CGPoint, CGFloat)] = [
            (CGPoint(x: 0, y: 0), .pi / 4),
            (CGPoint(x: w, y: 0), .pi * 3 / 4),
            (CGPoint(x: 0, y: h), -.pi / 4),
            (CGPoint(x: w, y: h), -.pi * 3 / 4),
        ]
        let colors = WorldMusicPalette.cgColors(alpha: 0.95)
        let reach = hypot(w, h) / 2
        var emitters: [CAEmitterLayer] = []
        for (corner, longitude) in corners {
            let emitter = CAEmitterLayer()
            emitter.frame = bounds
            emitter.emitterShape = .point
            emitter.emitterPosition = corner
            emitter.emitterCells = colors.indices.map { i in
                let note = CAEmitterCell()
                note.contents = ParticleArt.notes[i % ParticleArt.notes.count]
                note.contentsScale = ParticleArt.scale
                note.birthRate = Self.jamBirthRate
                note.lifetime = Self.jamLifetime
                note.velocity = reach / CGFloat(Self.jamLifetime) * 1.4
                note.velocityRange = 50
                note.emissionLongitude = longitude
                note.emissionRange = 0.5
                note.yAcceleration = -30
                note.scale = 1.0
                note.scaleRange = 0.25
                note.spinRange = 1.2
                note.alphaSpeed = -0.25
                note.color = colors[i]
                return note
            }
            emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.addSublayer(emitter)
            emitters.append(emitter)
        }
        Task { @MainActor [emitters] in
            try? await Task.sleep(nanoseconds: UInt64(Self.jamSeconds * 1_000_000_000))
            for emitter in emitters { emitter.birthRate = 0 }
            try? await Task.sleep(nanoseconds: UInt64(Double(Self.jamLifetime) * 1_000_000_000))
            for emitter in emitters { emitter.removeFromSuperlayer() }
        }
    }

    /// 金色版:一张金唱片从上沿之外、页面中间偏左一点落下,边落边顺时针转,落出下沿后摘掉。
    private func dropRecord(in layer: CALayer) {
        let record = CALayer()
        record.contents = ParticleArt.goldRecord
        record.contentsScale = ParticleArt.scale
        record.bounds = CGRect(x: 0, y: 0, width: Self.recordDiameter, height: Self.recordDiameter)
        let x = bounds.width * 0.42
        let end = CGPoint(x: x, y: -Self.recordDiameter)
        record.position = end
        let fall = CABasicAnimation(keyPath: "position")
        fall.fromValue = NSValue(point: CGPoint(x: x, y: bounds.height + Self.recordDiameter))
        fall.toValue = NSValue(point: end)
        fall.timingFunction = CAMediaTimingFunction(name: .easeIn)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi * Self.recordTurns
        let group = CAAnimationGroup()
        group.animations = [fall, spin]
        group.duration = Self.recordFallSeconds
        record.add(group, forKey: "drop")
        layer.addSublayer(record)
        Task { @MainActor [weak record] in
            try? await Task.sleep(nanoseconds: UInt64((Self.recordFallSeconds + 0.2) * 1_000_000_000))
            record?.removeFromSuperlayer()
        }
    }
}
