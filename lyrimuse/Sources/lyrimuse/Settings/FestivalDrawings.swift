import LyrimuseCore
import SwiftUI

// 节日彩蛋共用的几样小画:设置页背景飘的、连点那一阵撒的、祝福前的小图标都从这里取。
// 全部现画,没有贴图资源。见 14 章决策 291、294、295、302、346。

// MARK: - 春节灯笼

/// 一盏小红灯笼:红色灯身带两道竖纹,金色上下盖,顶上一截挂绳,底下红色流苏。
/// 祝福前那盏和春节背景飘的那些是同一份画法(背景那份由 `ImageRenderer` 画成贴图)。
struct FestivalLantern: View {
    /// 高宽比。
    static let aspect: CGFloat = 1.5

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            let gold = Gradient(colors: [Color(red: 1.0, green: 0.84, blue: 0.42), Color(red: 0.86, green: 0.58, blue: 0.16)])
            var cord = Path()
            cord.move(to: p(0.5, 0))
            cord.addLine(to: p(0.5, 0.13))
            ctx.stroke(cord, with: .color(Color(red: 0.80, green: 0.55, blue: 0.18)), lineWidth: max(0.06 * w, 0.6))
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

/// 一颗心的轮廓:两瓣圆顶、尖朝下,填满给的框。情人节背景和那一阵的贴图共用。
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

/// 世界音乐日的配色:珊瑚红、橙、金、绿、蓝、紫六色,背景飘的音符和连点那一阵共用。
enum WorldMusicPalette {
    static let rgb: [(CGFloat, CGFloat, CGFloat)] = [
        (0.95, 0.40, 0.38), (0.97, 0.58, 0.18), (0.92, 0.72, 0.12),
        (0.26, 0.70, 0.42), (0.24, 0.54, 0.92), (0.60, 0.40, 0.88),
    ]
    static func cgColors(alpha: CGFloat) -> [CGColor] { rgb.map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: alpha) } }
}
