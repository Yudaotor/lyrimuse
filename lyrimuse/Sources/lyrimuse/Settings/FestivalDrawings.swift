import LyrimuseCore
import SwiftUI

// 节日彩蛋共用的几样小画:设置页背景飘的、连点那一阵撒的、祝福前的小图标和侧栏底部装饰都从这里取。
// 全部现画,没有贴图资源。见 14 章决策 291、294、295、302、346。

// MARK: - 春节灯笼

/// 一盏小红灯笼:红色灯身带两道竖纹,金色上下盖,顶上一截挂绳,底下红色流苏。
/// 祝福前那盏、侧栏那盏和春节背景飘的那些是同一份画法(背景那份由 `ImageRenderer` 画成贴图)。
struct FestivalLantern: View {
    /// 高宽比。
    static let aspect: CGFloat = 1.5
    /// 挂绳的颜色和粗细(相对灯笼宽),侧栏把灯笼挂起来的那截绳子用同一个颜色。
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

// MARK: - 情人节爱心与万圣节蝙蝠

/// 一颗心的轮廓:两瓣圆顶、尖朝下,填满给的框。侧栏那几颗心、情人节背景和那一阵的贴图共用。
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

/// 情人节侧栏底部那几颗心:粉到红的渐变,左上一点高光,底下一层软阴影。全部现画。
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

// MARK: - 愚人节小丑帽

/// 一顶三尖小丑帽:左尖紫、中尖芥黄、右尖青,两边的尖先往上拱、再往外垂下来,三个尖上各坠一颗金色小铃铛,底下一道金色帽箍。
/// 愚人节侧栏底部用。
struct JesterHat: View {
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

// MARK: - 中秋满月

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

// MARK: - 世界音乐日配色

/// 世界音乐日的配色:珊瑚红、橙、金、绿、蓝、紫六色,背景飘的音符、连点那一阵、侧栏装饰共用。
enum WorldMusicPalette {
    static let rgb: [(CGFloat, CGFloat, CGFloat)] = [
        (0.95, 0.40, 0.38), (0.97, 0.58, 0.18), (0.92, 0.72, 0.12),
        (0.26, 0.70, 0.42), (0.24, 0.54, 0.92), (0.60, 0.40, 0.88),
    ]
    static var colors: [Color] { rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) } }
    static func cgColors(alpha: CGFloat) -> [CGColor] { rgb.map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: alpha) } }
}
