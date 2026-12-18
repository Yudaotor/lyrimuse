import LyrimuseCore
import SwiftUI

/// 关于页 App 图标上的节日配件:圣诞帽、春节小红灯笼、元旦派对帽、情人节小爱心、万圣节巫师帽、愚人节小丑帽、中秋兔耳朵(右上角一轮满月)、
/// 世界音乐日小耳机,都戴 / 挂在图标里那个白色音符上。
/// 全部 Canvas 现画,没有贴图资源;叠在图标上(overlay),位置和大小都按图标边长取比例,图标显示多大都对得上;
/// 整片盖在图标上,所以每一种都不吃点击,连点图标才点得到。
///
/// 比例按 `AppIcon.icns` 里音符的位置量:杆在边长的 0.35～0.39、杆顶在 0.17,符尾上沿从杆顶斜到 (0.55, 0.33)。换了图标要重量。
/// 见 14 章决策 291、294、295、302、346。
struct FestivalIconAccessory: View {
    let festival: SeasonalEasterEgg.Festival

    var body: some View {
        Group {
            switch festival {
            case .christmas: ChristmasHatOnIcon()
            case .springFestival: LanternOnIcon()
            case .newYear: PartyHatOnIcon()
            case .valentine: HeartOnIcon()
            case .halloween: WitchHatOnIcon()
            case .aprilFools: JesterHatOnIcon()
            case .midAutumn: RabbitEarsOnIcon()
            case .worldMusicDay: HeadphonesOnIcon()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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

// MARK: - 春节灯笼与元旦派对帽

/// 一盏小红灯笼:红色灯身带两道竖纹,金色上下盖,顶上一截挂绳,底下红色流苏。全部现画,没有贴图资源。
/// 关于页图标上那盏和春节背景飘的那些是同一份画法(背景那份由 `ImageRenderer` 画成贴图)。
struct FestivalLantern: View {
    /// 挂绳顶端(相对灯笼自身的框),挂到别处时以它为锚点。
    static let hookAnchor = UnitPoint(x: 0.5, y: 0)
    /// 高宽比。
    static let aspect: CGFloat = 1.5
    /// 挂绳的颜色和粗细(相对灯笼宽),图标上把灯笼系到音符杆的那截绳子用同一份。
    static let cordColor = Color(red: 0.80, green: 0.55, blue: 0.18)
    static let cordWidth: CGFloat = 0.06

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            let gold = Gradient(colors: [Color(red: 1.0, green: 0.84, blue: 0.42), Color(red: 0.86, green: 0.58, blue: 0.16)])
            var cord = Path()
            cord.move(to: p(0.5, 0))
            cord.addLine(to: p(0.5, 0.13))
            ctx.stroke(cord, with: .color(Self.cordColor), lineWidth: max(Self.cordWidth * w, 0.6))
            var tassel = Path()
            tassel.move(to: p(0.42, 0.80))
            tassel.addLine(to: p(0.58, 0.80))
            tassel.addLine(to: p(0.64, 1.0))
            tassel.addLine(to: p(0.36, 1.0))
            tassel.closeSubpath()
            ctx.fill(tassel, with: .linearGradient(
                Gradient(colors: [Color(red: 0.90, green: 0.22, blue: 0.18), Color(red: 0.70, green: 0.08, blue: 0.10)]),
                startPoint: p(0.5, 0.80), endPoint: p(0.5, 1.0)))
            let body = Path(ellipseIn: CGRect(x: 0.04 * w, y: 0.16 * h, width: 0.92 * w, height: 0.60 * h))
            ctx.fill(body, with: .radialGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.42, blue: 0.30), Color(red: 0.86, green: 0.16, blue: 0.14),
                                  Color(red: 0.66, green: 0.06, blue: 0.08)]),
                center: p(0.38, 0.38), startRadius: 0, endRadius: 0.62 * w))
            let rib = Color(red: 0.55, green: 0.04, blue: 0.06).opacity(0.45)
            for inset in [0.24, 0.40] as [CGFloat] {
                let r = CGRect(x: (0.04 + inset) * w, y: 0.16 * h, width: (0.92 - 2 * inset) * w, height: 0.60 * h)
                ctx.stroke(Path(ellipseIn: r), with: .color(rib), lineWidth: max(0.035 * w, 0.4))
            }
            let top = Path(roundedRect: CGRect(x: 0.28 * w, y: 0.11 * h, width: 0.44 * w, height: 0.09 * h), cornerRadius: 0.03 * h)
            ctx.fill(top, with: .linearGradient(gold, startPoint: p(0.5, 0.11), endPoint: p(0.5, 0.20)))
            let bottom = Path(roundedRect: CGRect(x: 0.30 * w, y: 0.72 * h, width: 0.40 * w, height: 0.09 * h), cornerRadius: 0.03 * h)
            ctx.fill(bottom, with: .linearGradient(gold, startPoint: p(0.5, 0.72), endPoint: p(0.5, 0.81)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 一顶小派对帽:金色圆锥、白色斜纹,顶上一颗白绒球。全部现画。
struct PartyHat: View {
    /// 帽底中心(相对帽子自身的框),跟 `body` 里帽底那条弧(纵向 0.86～0.96)同步改。
    static let baseAnchor = UnitPoint(x: 0.5, y: 0.91)
    /// 高宽比。
    static let aspect: CGFloat = 1.3

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            var cone = Path()
            cone.move(to: p(0.06, 0.88))
            cone.addLine(to: p(0.5, 0.12))
            cone.addLine(to: p(0.94, 0.88))
            cone.addQuadCurve(to: p(0.06, 0.88), control: p(0.5, 1.02))
            cone.closeSubpath()
            ctx.fill(cone, with: .linearGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.84, blue: 0.40), Color(red: 0.88, green: 0.56, blue: 0.12)]),
                startPoint: p(0.2, 0.3), endPoint: p(0.8, 0.9)))
            var stripes = ctx
            stripes.clip(to: cone)
            for y in [0.34, 0.56, 0.78] as [CGFloat] {
                var band = Path()
                band.move(to: p(0, y + 0.10))
                band.addLine(to: p(1, y - 0.10))
                stripes.stroke(band, with: .color(.white.opacity(0.85)), lineWidth: 0.07 * h)
            }
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.18), radius: 1.2, y: 0.8))
            let radius = 0.13 * w
            let ball = Path(ellipseIn: CGRect(x: 0.5 * w - radius, y: 0.12 * h - radius, width: 2 * radius, height: 2 * radius))
            raised.fill(ball, with: .radialGradient(Gradient(colors: [.white, Color(white: 0.86)]),
                                                    center: p(0.47, 0.10), startRadius: 0, endRadius: radius * 1.2))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 春节:一盏小红灯笼用一截挂绳系在音符杆左侧,垂在杆和符头之间的空当里,不压音符和歌词横条。
struct LanternOnIcon: View {
    /// 挂绳系在音符杆上的那一点(相对图标边长)。
    static let tiePoint = UnitPoint(x: 0.352, y: 0.25)
    /// 灯笼挂绳顶端落在图标里的位置(相对边长)。
    static let hookPoint = UnitPoint(x: 0.25, y: 0.27)
    /// 灯笼宽(相对图标边长)。
    static let widthRatio: CGFloat = 0.13

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * FestivalLantern.aspect
            let tie = CGPoint(x: side * Self.tiePoint.x, y: side * Self.tiePoint.y)
            let hook = CGPoint(x: side * Self.hookPoint.x, y: side * Self.hookPoint.y)
            Path { path in
                path.move(to: tie)
                path.addQuadCurve(to: hook, control: CGPoint(x: (tie.x + hook.x) / 2, y: max(tie.y, hook.y) + side * 0.02))
            }
            .stroke(FestivalLantern.cordColor, lineWidth: max(FestivalLantern.cordWidth * width, 0.6))
            FestivalLantern()
                .frame(width: width, height: height)
                .position(x: hook.x, y: hook.y + height * (0.5 - FestivalLantern.hookAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 元旦:一顶派对帽戴在音符杆顶,顺着符尾上沿往右下歪,同圣诞帽的戴法。
struct PartyHatOnIcon: View {
    /// 帽底中心落在图标里的位置(相对边长)。
    static let baseCenter = UnitPoint(x: 0.405, y: 0.215)
    /// 帽宽(相对图标边长)。
    static let widthRatio: CGFloat = 0.22
    /// 绕帽底中心顺时针转的角度,接近符尾上沿的斜度。
    static let tilt: Double = 16

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * PartyHat.aspect
            PartyHat()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.tilt), anchor: PartyHat.baseAnchor)
                .position(x: side * Self.baseCenter.x,
                          y: side * Self.baseCenter.y + height * (0.5 - PartyHat.baseAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 情人节爱心与万圣节巫师帽

/// 一颗心的轮廓:两瓣圆顶、尖朝下,填满给的框。关于页那颗心、情人节背景和那一阵的贴图共用。
struct FestivalHeartShape: Shape {
    /// 高宽比。
    static let aspect: CGFloat = 0.92

    func path(in rect: CGRect) -> Path {
        // 控制点写在 20 × 18.35 的网格里(x 从 2 起、y 从 3 起),按框缩放。
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 2) / 20 * rect.width, y: rect.minY + (y - 3) / 18.35 * rect.height)
        }
        var path = Path()
        path.move(to: p(12, 21.35))
        path.addLine(to: p(10.55, 20.03))
        path.addCurve(to: p(2, 8.5), control1: p(5.4, 15.36), control2: p(2, 12.28))
        path.addCurve(to: p(7.5, 3), control1: p(2, 5.42), control2: p(4.42, 3))
        path.addCurve(to: p(12, 5.09), control1: p(9.24, 3), control2: p(10.91, 3.81))
        path.addCurve(to: p(16.5, 3), control1: p(13.09, 3.81), control2: p(14.76, 3))
        path.addCurve(to: p(22, 8.5), control1: p(19.58, 3), control2: p(22, 5.42))
        path.addCurve(to: p(13.45, 20.04), control1: p(22, 12.28), control2: p(18.6, 15.36))
        path.closeSubpath()
        return path
    }
}

/// 一只展翅蝙蝠的剪影:两只尖耳、翅膀下沿三道弧,左右对称,填满给的框。万圣节背景、那一阵的贴图和祝福前的小图标共用。
struct FestivalBatShape: Shape {
    /// 高宽比。
    static let aspect: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for mirrored in [false, true] {
            func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.minX + (mirrored ? 1 - x : x) * rect.width, y: rect.minY + y * rect.height)
            }
            path.move(to: q(0.5, 0.30))
            path.addLine(to: q(0.545, 0.08))
            path.addLine(to: q(0.565, 0.30))
            path.addQuadCurve(to: q(0.78, 0.20), control: q(0.66, 0.34))
            path.addQuadCurve(to: q(1.0, 0.22), control: q(0.90, 0.06))
            path.addQuadCurve(to: q(0.86, 0.56), control: q(0.88, 0.32))
            path.addQuadCurve(to: q(0.70, 0.60), control: q(0.78, 0.44))
            path.addQuadCurve(to: q(0.58, 0.70), control: q(0.62, 0.56))
            path.addQuadCurve(to: q(0.5, 0.92), control: q(0.54, 0.78))
            path.closeSubpath()
        }
        return path
    }
}

/// 情人节图标上那颗心:粉到红的渐变,左上一点高光,底下一层软阴影。全部现画。
struct FestivalHeart: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let heart = FestivalHeartShape().path(in: CGRect(origin: .zero, size: size))
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.18), radius: 1.2, y: 0.8))
            raised.fill(heart, with: .linearGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.50, blue: 0.60), Color(red: 0.86, green: 0.14, blue: 0.30)]),
                startPoint: CGPoint(x: 0.25 * w, y: 0.1 * h), endPoint: CGPoint(x: 0.7 * w, y: 0.95 * h)))
            let glint = Path(ellipseIn: CGRect(x: 0.17 * w, y: 0.14 * h, width: 0.20 * w, height: 0.14 * h))
            ctx.fill(glint, with: .color(.white.opacity(0.55)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 一顶小巫师帽:深紫色尖帽身、帽尖往右后弯,宽帽檐,帽身底部一道橙色帽带和金色小扣。全部现画。
struct WitchHat: View {
    /// 帽檐的中心(相对帽子自身的框),跟 `body` 里帽檐那个椭圆(纵向 0.74～0.96)同步改。
    static let brimAnchor = UnitPoint(x: 0.5, y: 0.85)
    /// 高宽比。
    static let aspect: CGFloat = 0.95

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            let purple = Gradient(colors: [Color(red: 0.46, green: 0.30, blue: 0.64), Color(red: 0.20, green: 0.11, blue: 0.32)])
            var cone = Path()
            cone.move(to: p(0.22, 0.84))
            cone.addCurve(to: p(0.50, 0.24), control1: p(0.28, 0.58), control2: p(0.40, 0.36))
            cone.addCurve(to: p(0.88, 0.10), control1: p(0.60, 0.12), control2: p(0.76, 0.04))
            cone.addCurve(to: p(0.64, 0.30), control1: p(0.76, 0.14), control2: p(0.68, 0.20))
            cone.addCurve(to: p(0.78, 0.84), control1: p(0.62, 0.48), control2: p(0.70, 0.66))
            cone.closeSubpath()
            ctx.fill(cone, with: .linearGradient(purple, startPoint: p(0.3, 0.2), endPoint: p(0.7, 0.85)))
            var banded = ctx
            banded.clip(to: cone)
            banded.fill(Path(CGRect(x: 0, y: 0.66 * h, width: w, height: 0.11 * h)),
                        with: .color(Color(red: 0.98, green: 0.56, blue: 0.16)))
            let buckle = CGRect(x: 0.44 * w, y: 0.655 * h, width: 0.13 * w, height: 0.13 * h)
            banded.stroke(Path(roundedRect: buckle, cornerRadius: 0.02 * h),
                          with: .color(Color(red: 1.0, green: 0.86, blue: 0.42)), lineWidth: max(0.035 * w, 0.5))
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.2), radius: 1.5, y: 1))
            let brim = Path(ellipseIn: CGRect(x: 0, y: 0.74 * h, width: w, height: 0.22 * h))
            raised.fill(brim, with: .linearGradient(purple, startPoint: p(0.5, 0.74), endPoint: p(0.5, 0.96)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 情人节:一颗小爱心贴在音符杆顶,心尖压住杆顶、往左歪一点,不碰符尾和歌词横条。
struct HeartOnIcon: View {
    /// 爱心中心落在图标里的位置(相对边长)。
    static let center = UnitPoint(x: 0.372, y: 0.125)
    /// 爱心宽(相对图标边长)。
    static let widthRatio: CGFloat = 0.14
    /// 绕中心转的角度,负数往左歪。
    static let tilt: Double = -10

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            FestivalHeart()
                .frame(width: width, height: width * FestivalHeartShape.aspect)
                .rotationEffect(.degrees(Self.tilt))
                .position(x: side * Self.center.x, y: side * Self.center.y)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 万圣节:一顶巫师帽戴在音符杆顶,帽檐盖住杆顶、顺着符尾上沿往右下歪,同圣诞帽的戴法。
struct WitchHatOnIcon: View {
    /// 帽檐中心落在图标里的位置(相对边长)。
    static let brimCenter = UnitPoint(x: 0.425, y: 0.225)
    /// 帽宽(相对图标边长)。
    static let widthRatio: CGFloat = 0.34
    /// 绕帽檐中心顺时针转的角度,接近符尾上沿的斜度。
    static let tilt: Double = 16

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * WitchHat.aspect
            WitchHat()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.tilt), anchor: WitchHat.brimAnchor)
                .position(x: side * Self.brimCenter.x,
                          y: side * Self.brimCenter.y + height * (0.5 - WitchHat.brimAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 愚人节小丑帽

/// 一顶三尖小丑帽:左尖紫、中尖芥黄、右尖青,两边的尖先往上拱、再往外垂下来,三个尖上各坠一颗金色小铃铛,底下一道金色帽箍。
/// 全部现画。关于页图标上那顶和侧栏底部那幅是同一份画法。
struct JesterHat: View {
    /// 帽箍的中心(相对帽子自身的框),跟 `body` 里帽箍那个圆角矩形(纵向 0.74～0.87)同步改。
    static let bandAnchor = UnitPoint(x: 0.5, y: 0.805)
    /// 高宽比。
    static let aspect: CGFloat = 0.85

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            func shade(_ light: Color, _ deep: Color, from: CGPoint, to: CGPoint) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [light, deep]), startPoint: from, endPoint: to)
            }
            var middle = Path()
            middle.move(to: p(0.36, 0.76))
            middle.addCurve(to: p(0.50, 0.08), control1: p(0.40, 0.44), control2: p(0.46, 0.20))
            middle.addCurve(to: p(0.64, 0.76), control1: p(0.54, 0.20), control2: p(0.60, 0.44))
            middle.closeSubpath()
            ctx.fill(middle, with: shade(Color(red: 1.0, green: 0.84, blue: 0.40), Color(red: 0.90, green: 0.62, blue: 0.14),
                                         from: p(0.5, 0.08), to: p(0.5, 0.74)))
            // 两边的尖左右镜像:外沿从帽箍往上拱、再往外垂到尖,内沿从尖往里收回帽箍。尖要比拱顶靠外得多,
            // 不然外沿上去下来贴在一起,画出来是一根细刺。
            for mirrored in [false, true] {
                func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(mirrored ? 1 - x : x, y) }
                var flap = Path()
                flap.move(to: q(0.22, 0.76))
                flap.addQuadCurve(to: q(0.08, 0.50), control: q(0.24, 0.0))
                flap.addQuadCurve(to: q(0.52, 0.76), control: q(0.30, 0.50))
                flap.closeSubpath()
                let colors = mirrored
                    ? (Color(red: 0.36, green: 0.84, blue: 0.80), Color(red: 0.08, green: 0.52, blue: 0.52))
                    : (Color(red: 0.70, green: 0.50, blue: 0.96), Color(red: 0.42, green: 0.22, blue: 0.70))
                ctx.fill(flap, with: shade(colors.0, colors.1, from: q(0.15, 0.1), to: q(0.40, 0.74)))
            }
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.18), radius: 1.2, y: 0.8))
            let gold = Gradient(colors: [Color(red: 1.0, green: 0.88, blue: 0.50), Color(red: 0.84, green: 0.58, blue: 0.16)])
            let band = Path(roundedRect: CGRect(x: 0.16 * w, y: 0.74 * h, width: 0.68 * w, height: 0.13 * h), cornerRadius: 0.065 * h)
            raised.fill(band, with: .linearGradient(gold, startPoint: p(0.5, 0.74), endPoint: p(0.5, 0.87)))
            // 铃铛整颗落在框里(尖离边至少一个半径),Canvas 会裁掉框外的部分。
            let radius = 0.065 * w
            for tip in [p(0.08, 0.50), p(0.50, 0.08), p(0.92, 0.50)] {
                let bell = Path(ellipseIn: CGRect(x: tip.x - radius, y: tip.y - radius, width: 2 * radius, height: 2 * radius))
                raised.fill(bell, with: .radialGradient(gold, center: CGPoint(x: tip.x - radius * 0.3, y: tip.y - radius * 0.3),
                                                        startRadius: 0, endRadius: radius * 1.3))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 愚人节:一顶小丑帽戴在音符杆顶,帽箍盖住杆顶、顺着符尾上沿往右下歪,同圣诞帽的戴法。
struct JesterHatOnIcon: View {
    /// 帽箍中心落在图标里的位置(相对边长)。
    static let bandCenter = UnitPoint(x: 0.415, y: 0.225)
    /// 帽宽(相对图标边长)。
    static let widthRatio: CGFloat = 0.33
    /// 绕帽箍中心顺时针转的角度,接近符尾上沿的斜度。
    static let tilt: Double = 16

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * JesterHat.aspect
            JesterHat()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.tilt), anchor: JesterHat.bandAnchor)
                .position(x: side * Self.bandCenter.x,
                          y: side * Self.bandCenter.y + height * (0.5 - JesterHat.bandAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 中秋兔耳朵与满月

/// 一轮满月:淡金色圆盘,左上亮、右下暗,三处浅浅的月海,外面一圈柔光。全部现画。
struct FestivalFullMoon: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            var glowing = ctx
            glowing.addFilter(.shadow(color: Color(red: 1.0, green: 0.86, blue: 0.48).opacity(0.75), radius: 0.12 * w))
            let disc = Path(ellipseIn: CGRect(x: 0.08 * w, y: 0.08 * h, width: 0.84 * w, height: 0.84 * h))
            glowing.fill(disc, with: .radialGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.97, blue: 0.84), Color(red: 1.0, green: 0.88, blue: 0.56),
                                  Color(red: 0.95, green: 0.74, blue: 0.34)]),
                center: p(0.38, 0.36), startRadius: 0, endRadius: 0.62 * w))
            let sea = Color(red: 0.86, green: 0.64, blue: 0.30).opacity(0.28)
            for (x, y, d) in [(0.52, 0.30, 0.16), (0.30, 0.54, 0.12), (0.58, 0.60, 0.20)] as [(CGFloat, CGFloat, CGFloat)] {
                ctx.fill(Path(ellipseIn: CGRect(x: x * w, y: y * h, width: d * w, height: d * 0.85 * h)), with: .color(sea))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 一对兔耳朵:白色长耳,里侧一道粉色,两只往外各歪一点。底边是耳根(相对自身的框,纵向 0.95)。
struct RabbitEars: View {
    /// 耳根中点(相对自身的框),戴到别处时以它为锚点。
    static let baseAnchor = UnitPoint(x: 0.5, y: 0.95)
    /// 高宽比。
    static let aspect: CGFloat = 1.25

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.16), radius: 1.2, y: 0.8))
            for (cx, tilt) in [(0.32, -16.0), (0.68, 14.0)] as [(CGFloat, Double)] {
                let base = CGPoint(x: cx * w, y: 0.95 * h)
                let turn = CGAffineTransform(translationX: base.x, y: base.y)
                    .rotated(by: CGFloat(tilt * .pi / 180))
                    .translatedBy(x: -base.x, y: -base.y)
                let outer = Path(ellipseIn: CGRect(x: (cx - 0.17) * w, y: 0.02 * h, width: 0.34 * w, height: 1.0 * h))
                    .applying(turn)
                let inner = Path(ellipseIn: CGRect(x: (cx - 0.08) * w, y: 0.16 * h, width: 0.16 * w, height: 0.70 * h))
                    .applying(turn)
                raised.fill(outer, with: .linearGradient(Gradient(colors: [.white, Color(white: 0.92)]),
                                                         startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h)))
                ctx.fill(inner, with: .linearGradient(
                    Gradient(colors: [Color(red: 1.0, green: 0.74, blue: 0.80), Color(red: 0.96, green: 0.58, blue: 0.68)]),
                    startPoint: CGPoint(x: 0, y: 0.16 * h), endPoint: CGPoint(x: 0, y: 0.86 * h)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 中秋:音符杆顶长出一对兔耳朵(耳根压住杆顶),图标右上角空白处挂一轮满月(在黄色歌词横条上面,不压它)。
struct RabbitEarsOnIcon: View {
    /// 耳根中点落在图标里的位置(相对边长)与耳朵宽(相对边长)、往右歪的角度。
    static let earBase = UnitPoint(x: 0.372, y: 0.19)
    static let earWidthRatio: CGFloat = 0.15
    static let earTilt: Double = 8
    /// 满月中心与直径(相对边长)。
    static let moonCenter = UnitPoint(x: 0.72, y: 0.20)
    static let moonDiameterRatio: CGFloat = 0.19

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let moon = side * Self.moonDiameterRatio
            FestivalFullMoon()
                .frame(width: moon, height: moon)
                .position(x: side * Self.moonCenter.x, y: side * Self.moonCenter.y)
            let width = side * Self.earWidthRatio
            let height = width * RabbitEars.aspect
            RabbitEars()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.earTilt), anchor: RabbitEars.baseAnchor)
                .position(x: side * Self.earBase.x, y: side * Self.earBase.y + height * (0.5 - RabbitEars.baseAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 世界音乐日小耳机

/// 世界音乐日的配色:珊瑚红、橙、金、绿、蓝、紫六色,背景飘的音符、连点那一阵、侧栏装饰共用。
enum WorldMusicPalette {
    static let rgb: [(CGFloat, CGFloat, CGFloat)] = [
        (0.95, 0.40, 0.38), (0.97, 0.58, 0.18), (0.92, 0.72, 0.12),
        (0.26, 0.70, 0.42), (0.24, 0.54, 0.92), (0.60, 0.40, 0.88),
    ]
    static var colors: [Color] { rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) } }
    static func cgColors(alpha: CGFloat) -> [CGColor] { rgb.map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: alpha) } }
}

/// 一副小耳机:深灰头梁,两只珊瑚红耳罩,耳罩里侧一道深色耳垫。头梁最高处在自身框的纵向 0.2 上下。
struct Headphones: View {
    /// 头梁最高处(相对自身的框),戴到别处时以它为锚点。
    static let bandTopAnchor = UnitPoint(x: 0.5, y: 0.2)
    /// 高宽比。
    static let aspect: CGFloat = 0.62

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            var raised = ctx
            raised.addFilter(.shadow(color: .black.opacity(0.2), radius: 1.2, y: 0.8))
            var band = Path()
            band.move(to: p(0.14, 0.72))
            band.addCurve(to: p(0.86, 0.72), control1: p(0.08, -0.06), control2: p(0.92, -0.06))
            raised.stroke(band, with: .color(Color(red: 0.24, green: 0.24, blue: 0.30)),
                          style: StrokeStyle(lineWidth: 0.075 * w, lineCap: .round))
            ctx.stroke(band, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 0.02 * w, lineCap: .round))
            let shell = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.52, blue: 0.48), Color(red: 0.86, green: 0.28, blue: 0.30)]),
                startPoint: p(0.5, 0.5), endPoint: p(0.5, 1.0))
            for (x, padX) in [(0.03, 0.17), (0.77, 0.75)] as [(CGFloat, CGFloat)] {
                let cup = Path(roundedRect: CGRect(x: x * w, y: 0.52 * h, width: 0.20 * w, height: 0.46 * h), cornerRadius: 0.08 * w)
                raised.fill(cup, with: shell)
                let pad = Path(roundedRect: CGRect(x: padX * w, y: 0.58 * h, width: 0.08 * w, height: 0.34 * h), cornerRadius: 0.04 * w)
                ctx.fill(pad, with: .color(Color(red: 0.22, green: 0.20, blue: 0.26)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 世界音乐日:音符戴一副小耳机,头梁搭在杆顶上,左耳罩落在杆左边的空白处,右耳罩压在符尾上。
struct HeadphonesOnIcon: View {
    /// 头梁最高处落在图标里的位置(相对边长)、耳机宽(相对边长)、往右歪的角度(顺着符尾)。
    static let bandTop = UnitPoint(x: 0.38, y: 0.155)
    static let widthRatio: CGFloat = 0.30
    static let tilt: Double = 8

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let width = side * Self.widthRatio
            let height = width * Headphones.aspect
            Headphones()
                .frame(width: width, height: height)
                .rotationEffect(.degrees(Self.tilt), anchor: Headphones.bandTopAnchor)
                .position(x: side * Self.bandTop.x, y: side * Self.bandTop.y + height * (0.5 - Headphones.bandTopAnchor.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
