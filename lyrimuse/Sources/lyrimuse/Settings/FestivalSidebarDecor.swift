import SwiftUI
import LyrimuseCore

// 设置侧栏里的节日点缀:「关于」那一行的图标换成节日小图标(`FestivalAboutBadge`),侧栏底部空白处一小幅静态装饰
// (`FestivalSidebarFooter`)。节日判据和别的彩蛋共用 Core `SeasonalEasterEgg`,不在节日里两样都没有。
// 全部现画或用 SF Symbol,没有贴图资源。见 14 章决策 296、302、346。

// MARK: - 「关于」的节日图标

/// 侧栏「关于」那一行在节日里的图标:同一套圆角色块底加白色符号(`IconBadgeTile`),大小、对齐跟别的行一致。
/// 符号按 `SeasonalEasterEgg.sidebarAboutGlyph`:SF Symbols 里有的直接用,灯笼和蝙蝠现画白色剪影。
struct FestivalAboutBadge: View {
    let festival: SeasonalEasterEgg.Festival
    var size: CGFloat = 20
    var cornerRadius: CGFloat = 5

    /// 色块的下端和上端。圣诞、元旦保持「关于」原来的蓝(雪花、星星配蓝底);春节红、情人节粉、万圣节南瓜橙、愚人节紫、
    /// 中秋夜空深蓝、世界音乐日青绿。
    static func tint(_ festival: SeasonalEasterEgg.Festival) -> (base: Color, top: Color) {
        switch festival {
        case .christmas, .newYear: return (SettingsTab.about.tint, SettingsTab.about.tintTop)
        case .springFestival: return (settingsHex(0xE0332A), settingsHex(0xEE4A3E))
        case .valentine: return (settingsHex(0xEE4A7A), settingsHex(0xFA628F))
        case .halloween: return (settingsHex(0xE8670F), settingsHex(0xF57E26))
        case .aprilFools: return (settingsHex(0x8A55D6), settingsHex(0x9D6CE6))
        case .midAutumn: return (settingsHex(0x263B86), settingsHex(0x3A52A4))
        case .worldMusicDay: return (settingsHex(0x12A39C), settingsHex(0x22BAB2))
        }
    }

    var body: some View {
        let tint = Self.tint(festival)
        switch SeasonalEasterEgg.sidebarAboutGlyph(for: festival) {
        case let .symbol(name)?:
            iconBadge(name, tint: tint.base, top: tint.top, size: size, cornerRadius: cornerRadius)
        case .lantern?:
            drawnGlyph(LanternGlyph(rib: tint.base).frame(width: size * 0.46, height: size * 0.46 * LanternGlyph.aspect),
                       tint: tint)
        case .bat?:
            drawnGlyph(FestivalBatShape().fill(IconBadgeTile.glyphFill)
                .frame(width: size * 0.82, height: size * 0.82 * FestivalBatShape.aspect), tint: tint)
        case nil:
            iconBadge(SettingsTab.about.icon, tint: SettingsTab.about.tint, top: SettingsTab.about.tintTop,
                      size: size, cornerRadius: cornerRadius)
        }
    }

    /// 现画的符号放进同一套色块,阴影同 `IconBadge` 的 SF Symbol。
    private func drawnGlyph(_ glyph: some View, tint: (base: Color, top: Color)) -> some View {
        glyph
            .shadow(color: .black.opacity(0.22), radius: size * 0.02, y: size * 0.02)
            .frame(width: size, height: size)
            .background { IconBadgeTile(tint: tint.base, top: tint.top, size: size, cornerRadius: cornerRadius) }
    }
}

/// 侧栏图标里的白色灯笼剪影:挂绳、上盖、椭圆灯身(两道竖纹用色块的颜色刻出来)、下盖、流苏。
private struct LanternGlyph: View {
    static let aspect: CGFloat = 1.45
    /// 竖纹的颜色(色块的底色)。
    let rib: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let fill = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.white, Color(white: 0.90)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h))
            ctx.fill(Path(CGRect(x: 0.45 * w, y: 0, width: 0.10 * w, height: 0.12 * h)), with: fill)
            ctx.fill(Path(roundedRect: CGRect(x: 0.26 * w, y: 0.08 * h, width: 0.48 * w, height: 0.10 * h),
                          cornerRadius: 0.03 * h), with: fill)
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0.14 * h, width: w, height: 0.62 * h)), with: fill)
            ctx.fill(Path(roundedRect: CGRect(x: 0.28 * w, y: 0.72 * h, width: 0.44 * w, height: 0.10 * h),
                          cornerRadius: 0.03 * h), with: fill)
            var tassel = Path()
            tassel.move(to: CGPoint(x: 0.42 * w, y: 0.82 * h))
            tassel.addLine(to: CGPoint(x: 0.58 * w, y: 0.82 * h))
            tassel.addLine(to: CGPoint(x: 0.64 * w, y: h))
            tassel.addLine(to: CGPoint(x: 0.36 * w, y: h))
            tassel.closeSubpath()
            ctx.fill(tassel, with: fill)
            let ribRect = CGRect(x: 0.27 * w, y: 0.15 * h, width: 0.46 * w, height: 0.60 * h)
            ctx.stroke(Path(ellipseIn: ribRect), with: .color(rib.opacity(0.4)), lineWidth: max(0.07 * w, 0.6))
        }
    }
}

// MARK: - 侧栏底部的装饰

/// 侧栏底部装饰判放不放得下要的两个位置(窗口坐标,往下为正):最后一行(「实验室」)的下沿、装饰的上沿。
/// 只有装饰视图观察它,设置窗口根视图写它不会跟着重算。
final class FestivalSidebarLayout: ObservableObject {
    @Published private(set) var lastRowBottom: CGFloat = .infinity
    @Published private(set) var footerTop: CGFloat = 0

    func update(lastRowBottom value: CGFloat) {
        if abs(lastRowBottom - value) >= 0.5 { lastRowBottom = value }
    }

    func update(footerTop value: CGFloat) {
        if abs(footerTop - value) >= 0.5 { footerTop = value }
    }

    var fits: Bool {
        SeasonalEasterEgg.sidebarDecorationFits(lastRowBottom: Double(lastRowBottom), decorationTop: Double(footerTop),
                                                gap: Double(FestivalSidebarFooter.gap))
    }

    var debugState: [String: Any] {
        ["fits": fits,
         "lastRowBottom": lastRowBottom.isFinite ? Double(lastRowBottom) : NSNull(),
         "footerTop": Double(footerTop)]
    }
}

/// 盖在侧栏列表上、贴底的一小幅节日装饰。静态,不吃点击,读屏跳过;列表滚动时它不动(挂在列表外层)。
/// 侧栏矮到最后一行跟它之间留不出 `gap` 时不画,留着这块空的框继续量位置,窗口拉高了再出来。
struct FestivalSidebarFooter: View {
    static let height: CGFloat = 46
    static let bottomInset: CGFloat = 10
    /// 最后一行的下沿到装饰上沿至少留多少。
    static let gap: CGFloat = 12

    let festival: SeasonalEasterEgg.Festival
    @ObservedObject var layout: FestivalSidebarLayout

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .overlay {
                if layout.fits {
                    FestivalSidebarArt(festival: festival)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { layout.update(footerTop: $0) }
            .padding(.bottom, Self.bottomInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 每个节日一小幅:圣诞一小堆积雪和两朵雪花,元旦一串小彩旗,春节一串三盏小灯笼,情人节三颗小爱心,万圣节一个小南瓜,
/// 愚人节一顶歪戴的小丑帽,中秋一弯月和一只望月的兔子,世界音乐日一段五线谱上几个彩色音符。
private struct FestivalSidebarArt: View {
    let festival: SeasonalEasterEgg.Festival
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        switch festival {
        case .christmas: SnowDriftArt(dark: dark).frame(width: 120, height: FestivalSidebarFooter.height)
        case .newYear: BuntingArt(dark: dark).frame(width: 124, height: FestivalSidebarFooter.height)
        case .springFestival: LanternStringArt().frame(width: 120, height: FestivalSidebarFooter.height)
        case .valentine: HeartsArt().frame(width: 80, height: FestivalSidebarFooter.height)
        case .halloween: PumpkinArt().frame(width: 40, height: FestivalSidebarFooter.height)
        case .aprilFools: JesterArt().frame(width: 48, height: FestivalSidebarFooter.height)
        case .midAutumn: MoonRabbitArt(dark: dark).frame(width: 96, height: FestivalSidebarFooter.height)
        case .worldMusicDay: StaffNotesArt(dark: dark).frame(width: 112, height: FestivalSidebarFooter.height)
        }
    }
}

/// 一小堆积雪(两座连着的小雪丘),上方两朵雪花。浅色外观雪丘带一点蓝灰,不然在接近白的侧栏上看不见。
private struct SnowDriftArt: View {
    let dark: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var drift = Path()
            drift.move(to: CGPoint(x: 0.04 * w, y: h))
            drift.addQuadCurve(to: CGPoint(x: 0.38 * w, y: h - 15), control: CGPoint(x: 0.16 * w, y: h - 15))
            drift.addQuadCurve(to: CGPoint(x: 0.66 * w, y: h - 8), control: CGPoint(x: 0.55 * w, y: h - 15))
            drift.addQuadCurve(to: CGPoint(x: 0.80 * w, y: h - 10), control: CGPoint(x: 0.73 * w, y: h - 11))
            drift.addQuadCurve(to: CGPoint(x: 0.97 * w, y: h), control: CGPoint(x: 0.92 * w, y: h - 9))
            drift.closeSubpath()
            let snowTop = dark ? Color(white: 0.97) : Color(red: 0.97, green: 0.98, blue: 1.0)
            let snowBottom = dark ? Color(red: 0.74, green: 0.81, blue: 0.92) : Color(red: 0.80, green: 0.87, blue: 0.96)
            ctx.fill(drift, with: .linearGradient(Gradient(colors: [snowTop, snowBottom]),
                                                  startPoint: CGPoint(x: 0, y: h - 15), endPoint: CGPoint(x: 0, y: h)))
            if !dark {
                ctx.stroke(drift, with: .color(Color(red: 0.62, green: 0.72, blue: 0.87).opacity(0.7)), lineWidth: 0.8)
            }
            let flake = dark ? Color.white.opacity(0.85) : Color(red: 0.56, green: 0.67, blue: 0.84)
            Self.snowflake(in: &ctx, center: CGPoint(x: 0.30 * w, y: 0.30 * h), radius: 6, color: flake)
            Self.snowflake(in: &ctx, center: CGPoint(x: 0.72 * w, y: 0.18 * h), radius: 4.2, color: flake.opacity(0.8))
        }
    }

    /// 六瓣雪花:六根辐条,每根外侧三分之二处一对小斜枝。
    static func snowflake(in ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color) {
        var path = Path()
        for i in 0..<6 {
            let angle = Double(i) * .pi / 3 - .pi / 2
            func point(_ r: CGFloat, _ a: Double) -> CGPoint {
                CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
            }
            path.move(to: center)
            path.addLine(to: point(radius, angle))
            let fork = point(radius * 0.6, angle)
            for side in [-1.0, 1.0] {
                path.move(to: fork)
                path.addLine(to: CGPoint(x: fork.x + radius * 0.32 * CGFloat(cos(angle + side * .pi / 4)),
                                         y: fork.y + radius * 0.32 * CGFloat(sin(angle + side * .pi / 4))))
            }
        }
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: max(radius * 0.18, 0.8), lineCap: .round))
    }
}

/// 一串小彩旗:一根微微下垂的细绳上挂七面三角小旗(金、珊瑚红、天蓝轮着),下方两颗小星星。
private struct BuntingArt: View {
    let dark: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let start = CGPoint(x: 0.04 * w, y: 9)
            let end = CGPoint(x: 0.96 * w, y: 9)
            let control = CGPoint(x: 0.5 * w, y: 25)
            func along(_ t: CGFloat) -> CGPoint {
                let u = 1 - t
                return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                               y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
            }
            var cord = Path()
            cord.move(to: start)
            cord.addQuadCurve(to: end, control: control)
            ctx.stroke(cord, with: .color(Color(white: dark ? 0.70 : 0.55).opacity(0.8)), lineWidth: 0.8)
            let gold = dark ? Color(red: 1.0, green: 0.80, blue: 0.36) : Color(red: 0.90, green: 0.64, blue: 0.16)
            let colors = [gold, Color(red: 0.95, green: 0.44, blue: 0.42), Color(red: 0.36, green: 0.62, blue: 0.94)]
            let flags = 7
            for i in 0..<flags {
                let t = (CGFloat(i) + 0.5) / CGFloat(flags)
                let left = along(t - 0.042)
                let right = along(t + 0.042)
                let mid = along(t)
                var flag = Path()
                flag.move(to: left)
                flag.addLine(to: right)
                flag.addLine(to: CGPoint(x: mid.x, y: mid.y + 11))
                flag.closeSubpath()
                ctx.fill(flag, with: .color(colors[i % colors.count]))
            }
            Self.star(in: &ctx, center: CGPoint(x: 0.20 * w, y: 34), radius: 3.2, color: gold)
            Self.star(in: &ctx, center: CGPoint(x: 0.82 * w, y: 37), radius: 4, color: gold)
        }
    }

    /// 四角小星星(同 `sparkles` 里那种):四个尖、腰收得很细。
    static func star(in ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color) {
        var path = Path()
        for i in 0..<8 {
            let angle = Double(i) * .pi / 4 - .pi / 2
            let r = i.isMultiple(of: 2) ? radius : radius * 0.32
            let point = CGPoint(x: center.x + r * CGFloat(cos(angle)), y: center.y + r * CGFloat(sin(angle)))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        ctx.fill(path, with: .color(color))
    }
}

/// 一串三盏小红灯笼:一根金色挂绳微微下垂,三盏挂在绳上,中间那盏大一点。灯笼跟关于页图标上那盏同一份画法。
private struct LanternStringArt: View {
    private static let start = CGPoint(x: 6, y: 5)
    private static let end = CGPoint(x: 114, y: 5)
    private static let control = CGPoint(x: 60, y: 19)
    /// 每盏挂在绳上的位置(0～1)和宽。
    private static let lanterns: [(t: CGFloat, width: CGFloat)] = [(0.22, 13), (0.5, 16), (0.78, 13)]

    private static func along(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                       y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var cord = Path()
                cord.move(to: Self.start)
                cord.addQuadCurve(to: Self.end, control: Self.control)
                ctx.stroke(cord, with: .color(FestivalLantern.cordColor), lineWidth: 0.9)
            }
            ForEach(Self.lanterns.indices, id: \.self) { i in
                let lantern = Self.lanterns[i]
                let hook = Self.along(lantern.t)
                let height = lantern.width * FestivalLantern.aspect
                FestivalLantern()
                    .frame(width: lantern.width, height: height)
                    .position(x: hook.x, y: hook.y + height / 2)
            }
        }
    }
}

/// 三颗小爱心,大小不一、各歪一点。跟关于页图标上那颗同一份画法。
private struct HeartsArt: View {
    /// 中心(相对这幅的框)、宽、歪的角度。
    private static let hearts: [(x: CGFloat, y: CGFloat, width: CGFloat, tilt: Double)] = [
        (0.36, 0.58, 17, -12), (0.62, 0.36, 12, 10), (0.74, 0.70, 9, -4),
    ]

    var body: some View {
        GeometryReader { geo in
            ForEach(Self.hearts.indices, id: \.self) { i in
                let heart = Self.hearts[i]
                FestivalHeart()
                    .frame(width: heart.width, height: heart.width * FestivalHeartShape.aspect)
                    .rotationEffect(.degrees(heart.tilt))
                    .position(x: heart.x * geo.size.width, y: heart.y * geo.size.height)
            }
        }
    }
}

/// 一个小南瓜:三瓣橙色灯身带深一点的瓣缝,弯弯的绿褐色瓜蒂和一小卷藤,底下一点影子。
private struct PumpkinArt: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let bodyTop = h - 26
            let bodyHeight: CGFloat = 23
            let shadow = Path(ellipseIn: CGRect(x: 0.12 * w, y: h - 4, width: 0.76 * w, height: 4))
            ctx.fill(shadow, with: .color(.black.opacity(0.12)))
            let deep = Color(red: 0.86, green: 0.38, blue: 0.06)
            let bright = Color(red: 1.0, green: 0.64, blue: 0.20)
            func lobe(_ x: CGFloat, _ width: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x * w, y: bodyTop, width: width * w, height: bodyHeight))
            }
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [bright, deep]), startPoint: CGPoint(x: 0, y: bodyTop), endPoint: CGPoint(x: 0, y: bodyTop + bodyHeight))
            ctx.fill(lobe(0.02, 0.58), with: shading)
            ctx.fill(lobe(0.40, 0.58), with: shading)
            ctx.fill(lobe(0.22, 0.56), with: shading)
            let seam = Color(red: 0.72, green: 0.30, blue: 0.04).opacity(0.75)
            for x in [0.36, 0.64] as [CGFloat] {
                var line = Path()
                line.move(to: CGPoint(x: x * w, y: bodyTop + 3))
                line.addQuadCurve(to: CGPoint(x: x * w, y: bodyTop + bodyHeight - 3),
                                  control: CGPoint(x: (x < 0.5 ? x - 0.06 : x + 0.06) * w, y: bodyTop + bodyHeight / 2))
                ctx.stroke(line, with: .color(seam), lineWidth: 0.9)
            }
            let highlight = Path(ellipseIn: CGRect(x: 0.30 * w, y: bodyTop + 4, width: 0.12 * w, height: 5))
            ctx.fill(highlight, with: .color(.white.opacity(0.35)))
            var stem = Path()
            stem.move(to: CGPoint(x: 0.46 * w, y: bodyTop + 3))
            stem.addQuadCurve(to: CGPoint(x: 0.52 * w, y: bodyTop - 6), control: CGPoint(x: 0.45 * w, y: bodyTop - 3))
            stem.addLine(to: CGPoint(x: 0.60 * w, y: bodyTop - 5))
            stem.addQuadCurve(to: CGPoint(x: 0.56 * w, y: bodyTop + 3), control: CGPoint(x: 0.55 * w, y: bodyTop - 1))
            stem.closeSubpath()
            ctx.fill(stem, with: .color(Color(red: 0.40, green: 0.46, blue: 0.20)))
            var vine = Path()
            vine.move(to: CGPoint(x: 0.56 * w, y: bodyTop - 1))
            vine.addQuadCurve(to: CGPoint(x: 0.74 * w, y: bodyTop - 4), control: CGPoint(x: 0.64 * w, y: bodyTop + 2))
            vine.addQuadCurve(to: CGPoint(x: 0.70 * w, y: bodyTop - 8), control: CGPoint(x: 0.80 * w, y: bodyTop - 8))
            ctx.stroke(vine, with: .color(Color(red: 0.44, green: 0.56, blue: 0.22)), lineWidth: 0.9)
        }
    }
}

/// 一顶往左歪一点的小丑帽,贴着底边。跟关于页图标上那顶同一份画法。
private struct JesterArt: View {
    var body: some View {
        JesterHat()
            .frame(width: 40, height: 40 * JesterHat.aspect)
            .rotationEffect(.degrees(-8))
            .frame(maxHeight: .infinity, alignment: .bottom)
    }
}

/// 左边一弯金色的月牙,右边一只坐着抬头望月的兔子剪影,两颗小星星。浅色外观兔子换成蓝灰,不然在接近白的侧栏上看不见。
private struct MoonRabbitArt: View {
    let dark: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let gold = dark ? Color(red: 1.0, green: 0.84, blue: 0.45) : Color(red: 0.90, green: 0.64, blue: 0.16)
            let moon = CGRect(x: 0.10 * w, y: 4, width: 24, height: 24)
            ctx.drawLayer { layer in
                layer.fill(Path(ellipseIn: moon), with: .color(gold))
                layer.blendMode = .destinationOut
                layer.fill(Path(ellipseIn: moon.offsetBy(dx: 8, dy: -4)), with: .color(.black))
            }
            BuntingArt.star(in: &ctx, center: CGPoint(x: 0.50 * w, y: 9), radius: 3, color: gold.opacity(0.85))
            BuntingArt.star(in: &ctx, center: CGPoint(x: 0.40 * w, y: 26), radius: 2.2, color: gold.opacity(0.7))
            let rabbit = FestivalRabbitShape().path(in: CGRect(x: 0.60 * w, y: h - 30, width: 30, height: 30))
            let fur = dark ? Color(white: 0.93) : Color(red: 0.55, green: 0.59, blue: 0.74)
            ctx.fill(rabbit, with: .color(fur))
        }
    }
}

/// 坐着的兔子剪影,朝左上抬头:身子、头、两只竖起的长耳、一小团尾巴。各块并在一起按非零规则填满。
struct FestivalRabbitShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func r(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x * w, y: rect.minY + y * h, width: width * w, height: height * h)
        }
        func ear(_ frame: CGRect, tilt: CGFloat) -> Path {
            let base = CGPoint(x: frame.midX, y: frame.maxY)
            let turn = CGAffineTransform(translationX: base.x, y: base.y).rotated(by: tilt).translatedBy(x: -base.x, y: -base.y)
            return Path(ellipseIn: frame).applying(turn)
        }
        var path = Path()
        path.addEllipse(in: r(0.30, 0.48, 0.62, 0.52))
        path.addEllipse(in: r(0.10, 0.30, 0.38, 0.34))
        path.addPath(ear(r(0.16, 0.0, 0.12, 0.40), tilt: -0.35))
        path.addPath(ear(r(0.28, 0.02, 0.12, 0.38), tilt: -0.05))
        path.addEllipse(in: r(0.86, 0.70, 0.14, 0.14))
        path.addEllipse(in: r(0.22, 0.86, 0.30, 0.14))
        return path
    }
}

/// 一段微微起伏的三线谱,上面高低错落六个彩色音符(♪ ♫ ♬ 轮着,六色同世界音乐日的配色)。
private struct StaffNotesArt: View {
    let dark: Bool
    /// 每个音符的横向位置(相对宽)和相对谱线中线的高低(pt,往上为负)。
    private static let notes: [(x: CGFloat, dy: CGFloat)] = [(0.10, 2), (0.26, -6), (0.42, -1), (0.58, -9), (0.74, -3), (0.90, -7)]
    private static let glyphs = ["♪", "♫", "♬"]

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let mid: CGFloat = 30
            func wave(_ x: CGFloat) -> CGFloat { 2.5 * sin(x / w * 2 * .pi) }
            let line = Color(white: dark ? 0.72 : 0.55).opacity(0.55)
            for offset in [-5, 0, 5] as [CGFloat] {
                var staff = Path()
                staff.move(to: CGPoint(x: 0, y: mid + offset + wave(0)))
                for step in 1...24 {
                    let x = w * CGFloat(step) / 24
                    staff.addLine(to: CGPoint(x: x, y: mid + offset + wave(x)))
                }
                ctx.stroke(staff, with: .color(line), lineWidth: 0.7)
            }
            let colors = WorldMusicPalette.colors
            for (i, note) in Self.notes.enumerated() {
                let x = note.x * w
                let glyph = Text(Self.glyphs[i % Self.glyphs.count])
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(colors[i % colors.count])
                ctx.draw(glyph, at: CGPoint(x: x, y: mid - 6 + note.dy + wave(x)), anchor: .center)
            }
        }
    }
}
