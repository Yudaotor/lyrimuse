import AppKit

// 坐标约定:所有图案都按原图标 1024 像素图里的坐标画(圆角矩形占 6～1018),y 朝下,叫「图案坐标」。
// Stage 把它缩到程序坞图标网格上(1024 画布里居中 824),四周多出来的留边在图案坐标里是 -114～1138。

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

final class Stage {
    static let px = 1024
    static let bodyMin: CGFloat = 6, bodyMax: CGFloat = 1018
    static let scale: CGFloat = 824 / 1012
    let c: CGContext

    init(px: Int = Stage.px) {
        c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        let k = CGFloat(px) / 1024
        c.translateBy(x: 0, y: CGFloat(px)); c.scaleBy(x: k, y: -k)
        c.translateBy(x: 100, y: 100); c.scaleBy(x: Stage.scale, y: Stage.scale)
        c.translateBy(x: -Stage.bodyMin, y: -Stage.bodyMin)
    }
    var image: CGImage { c.makeImage()! }

    func group(_ body: () -> Void) { c.saveGState(); body(); c.restoreGState() }

    /// 一整组合成一层再投影。dy、blur 用图案坐标。
    func lifted(_ color: CGColor = rgb(0x000000, 0.35), dy: CGFloat = 8, blur: CGFloat = 18, dx: CGFloat = 0, _ body: () -> Void) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: dx * Stage.scale, height: -dy * Stage.scale), blur: blur * Stage.scale, color: color)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        c.endTransparencyLayer()
        c.restoreGState()
    }
    func layer(alpha: CGFloat, _ body: () -> Void) {
        c.saveGState(); c.setAlpha(alpha); c.beginTransparencyLayer(auxiliaryInfo: nil); body(); c.endTransparencyLayer(); c.restoreGState()
    }

    func fill(_ p: CGPath, _ color: CGColor) { c.addPath(p); c.setFillColor(color); c.fillPath() }
    func gradient(_ colors: [CGColor], _ stops: [CGFloat]?) -> CGGradient {
        CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: stops)!
    }
    func fill(_ p: CGPath, _ colors: [CGColor], from a: CGPoint, to b: CGPoint, stops: [CGFloat]? = nil) {
        group { c.addPath(p); c.clip()
            c.drawLinearGradient(gradient(colors, stops), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
    }
    func radial(_ p: CGPath, _ colors: [CGColor], center: CGPoint, radius: CGFloat, stops: [CGFloat]? = nil) {
        group { c.addPath(p); c.clip()
            c.drawRadialGradient(gradient(colors, stops), startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
                                 options: [.drawsAfterEndLocation]) }
    }
    func stroke(_ p: CGPath, _ color: CGColor, _ w: CGFloat, cap: CGLineCap = .round) {
        group { c.addPath(p); c.setStrokeColor(color); c.setLineWidth(w); c.setLineCap(cap); c.setLineJoin(.round); c.strokePath() }
    }
    func clipped(_ p: CGPath, _ body: () -> Void) { group { c.addPath(p); c.clip(); body() } }

    /// 把一个配件放到图案坐标里:anchor 是配件自身框里的比例点,落在 at,绕它顺时针转 tilt 度。body 收到框的宽高。
    func place(at: CGPoint, anchor: CGPoint, width: CGFloat, aspect: CGFloat, tilt: CGFloat = 0, _ body: (CGFloat, CGFloat) -> Void) {
        group {
            c.translateBy(x: at.x, y: at.y); c.rotate(by: tilt * .pi / 180)
            c.translateBy(x: -anchor.x * width, y: -anchor.y * width * aspect)
            body(width, width * aspect)
        }
    }
}

// MARK: - 轮廓

func path(_ build: (CGMutablePath) -> Void) -> CGPath { let p = CGMutablePath(); build(p); return p }
func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat? = nil) -> CGPath {
    let ry = ry ?? rx
    return CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry), transform: nil)
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

enum Shape {
    /// 原图标的外轮廓(超椭圆),inset 往里收。
    static let exponent: CGFloat = 5
    /// 沿外轮廓的一圈环带(两条轮廓之间),配合奇偶填充用;直接描边会在接头处留小圆点。
    static func ring(_ outer: CGFloat, _ inner: CGFloat) -> CGPath { path { $0.addPath(body(inset: outer)); $0.addPath(body(inset: inner)) } }
    static func body(inset: CGFloat = 0) -> CGPath {
        let r = (Stage.bodyMax - Stage.bodyMin) / 2 - inset
        return path { p in
            let n = 720
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n) * 2 * .pi
                // 按极角等分取点;按参数方程取点在四条边中点附近太稀,会有折角。
                let k = r / pow(pow(abs(cos(t)), exponent) + pow(abs(sin(t)), exponent), 1 / exponent)
                let q = pt(512 + k * cos(t), 512 + k * sin(t))
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
            p.closeSubpath()
        }
    }

    static let headCenter = pt(275, 706.5)
    /// 符头是一个往右上斜的椭圆,右下比左上略鼓一点(叠第二个小椭圆)。
    static let head = tilted(0, 0, 1).union(tilted(2, 5, 0.985))
    private static func tilted(_ dx: CGFloat, _ dy: CGFloat, _ k: CGFloat) -> CGPath {
        path { $0.addEllipse(in: CGRect(x: -137.7 * k, y: -122.4 * k, width: 275.4 * k, height: 244.8 * k),
                             transform: CGAffineTransform(translationX: headCenter.x + dx, y: headCenter.y + dy).rotated(by: -38 * .pi / 180)) }
    }
    /// 音符的杆加符尾(不含符头)。
    static let stem = path { p in
        p.move(to: pt(353, 706))
        p.addLine(to: pt(353, 196))
        p.addCurve(to: pt(381, 175), control1: pt(353, 180), control2: pt(364, 171))
        p.addCurve(to: pt(506, 232), control1: pt(420, 184), control2: pt(466, 206))
        p.addCurve(to: pt(569.5, 352), control1: pt(546, 258), control2: pt(569.5, 304))
        p.addCurve(to: pt(548, 430), control1: pt(569.5, 382), control2: pt(562, 406))
        p.addCurve(to: pt(526, 430), control1: pt(543, 440), control2: pt(532, 440))
        p.addCurve(to: pt(407, 360), control1: pt(498, 386), control2: pt(458, 361))
        p.addLine(to: pt(407, 706))
        p.closeSubpath()
    }
    static let note = stem.union(head)
    /// 歌词横条,从上到下。
    static let bars: [CGRect] = [CGRect(x: 603, y: 417, width: 293, height: 61), CGRect(x: 484, y: 540, width: 396, height: 63),
                                 CGRect(x: 484, y: 664, width: 395, height: 62)]
    static func bar(_ i: Int) -> CGPath { let r = bars[i]; return rounded(r.minX, r.minY, r.width, r.height, r.height / 2) }

    static func heart(_ r: CGRect) -> CGPath {
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(r.minX + (x - 2) / 20 * r.width, r.minY + (y - 3) / 18.35 * r.height) }
        return path { p in
            p.move(to: q(12, 21.35)); p.addLine(to: q(10.55, 20.03))
            p.addCurve(to: q(2, 8.5), control1: q(5.4, 15.36), control2: q(2, 12.28))
            p.addCurve(to: q(7.5, 3), control1: q(2, 5.42), control2: q(4.42, 3))
            p.addCurve(to: q(12, 5.09), control1: q(9.24, 3), control2: q(10.91, 3.81))
            p.addCurve(to: q(16.5, 3), control1: q(13.09, 3.81), control2: q(14.76, 3))
            p.addCurve(to: q(22, 8.5), control1: q(19.58, 3), control2: q(22, 5.42))
            p.addCurve(to: q(13.45, 20.04), control1: q(22, 12.28), control2: q(18.6, 15.36))
            p.closeSubpath()
        }
    }
    static func bat(_ r: CGRect) -> CGPath {
        path { p in
            for m in [false, true] {
                func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(r.minX + (m ? 1 - x : x) * r.width, r.minY + y * r.height) }
                p.move(to: q(0.5, 0.30)); p.addLine(to: q(0.545, 0.08)); p.addLine(to: q(0.565, 0.30))
                p.addQuadCurve(to: q(0.78, 0.20), control: q(0.66, 0.34)); p.addQuadCurve(to: q(1.0, 0.22), control: q(0.90, 0.06))
                p.addQuadCurve(to: q(0.86, 0.56), control: q(0.88, 0.32)); p.addQuadCurve(to: q(0.70, 0.60), control: q(0.78, 0.44))
                p.addQuadCurve(to: q(0.58, 0.70), control: q(0.62, 0.56)); p.addQuadCurve(to: q(0.5, 0.92), control: q(0.54, 0.78))
                p.closeSubpath()
            }
        }
    }
}
