import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 歌词窗口「封面」背景:照 Apple Music 播放页背景的做法(07 章决策 186)。
///
/// AM 的做法:封面缩到 128²,三份副本(半边长 1.4 / 0.7 / 0.7,长边一半为 1)各自整圈慢转,第三份跟着第一份公转;
/// 每份逐像素压暗、按 Rec.709 亮度权重提饱和;叠好后大半径高斯模糊、反预乘、混 10% 白,最后过一张压红 / 蓝的色表。
/// 这里把模糊挪到每份副本自己身上预先烘好(两张位图),转动交给 Core Animation:底层外延铺满不露边,
/// 上层两份带软边透明、按普通 over 叠。几何、周期取 AM 的值;「先叠后模糊」变成「先模糊后叠」会让明暗跨度收窄、
/// 彩度略高,所以饱和比 AM 低一点、再补一点对比度(这两个值是对着 AM 真值在训练集上拟合的,见 07 章决策 187)。
public enum AMBackdrop {
    /// 一份封面副本。单位:视图长边的一半 = 1,y 向上,原点在视图中心。
    public struct Layer: Equatable, Sendable {
        /// 副本(正方形)半边长。
        public let halfSide: Double
        /// 副本中心相对视图中心的偏移(父层公转前)。
        public let dx: Double
        public let dy: Double
        /// 自转一整圈的秒数。
        public let period: Double
        /// 跟着哪一层一起绕视图中心公转(nil = 不公转)。
        public let parent: Int?
        /// 逐像素压暗系数。
        public let darken: Double
    }

    public static let layers: [Layer] = [
        Layer(halfSide: 1.4, dx: 0, dy: 0, period: 240, parent: nil, darken: 0.65),
        Layer(halfSide: 0.7, dx: -0.25, dy: 0.15, period: 140, parent: nil, darken: 0.6425),
        Layer(halfSide: 0.7, dx: 0.7, dy: 0.7, period: 180, parent: 0, darken: 0.635),
    ]

    /// 提饱和倍数(AM 宽窗口那一档是 2.4)。
    public static let saturation = 2.3
    /// 对比度:颜色绕 `contrastPivot` 拉开的倍数(AM 没有这一步,补「先模糊后叠」收窄的明暗跨度)。
    public static let contrast = 1.07
    public static let contrastPivot = 0.45
    /// 模糊 σ(点)。AM 按绝对点数取,不随窗口缩放。
    public static let blurSigmaPoints = 120.0
    /// 模糊之后混进的白。
    public static let whiteMix = 0.1
    /// 烘焙时按这个视图宽度(点)把 σ 换成副本内的相对尺度。
    public static let referenceWidth = 1100.0
    /// 三份周期的最小公倍数:动画起点在这一段里按曲目取,同一首歌每次一样。
    public static let cycle = 5040.0
    /// 底层位图覆盖到的半边长(比副本大一圈,外延的边转到窗口角上也不露底)。
    public static let baseHalfExtent = 1.6

    // MARK: - 颜色

    /// 一份副本的颜色变换:out = M · rgb + bias(压暗、提饱和、混白、对比度合在一起),逐行给出。
    public static func colorMatrix(darken: Double, saturation: Double = saturation,
                                   contrast k: Double = contrast) -> (rows: [[Double]], bias: Double) {
        let lw = [0.2126, 0.7152, 0.0722]
        let keep = 1 - whiteMix
        let rows = (0..<3).map { r in
            (0..<3).map { c in k * keep * darken * ((r == c ? saturation : 0) + (1 - saturation) * lw[c]) }
        }
        return (rows, k * whiteMix + (1 - k) * contrastPivot)
    }

    /// 色表校正:压以红 / 蓝为主导的高饱和色,其余几乎不动。系数是对 AM 色表采样做最小二乘拟合得到的
    /// (样本按提饱和之后真实出现的颜色加权,色立方表面那一层多采),特征是各主导通道的超出量及其交叉项;
    /// 输入输出都是 sRGB 编码值,先夹到 0...1。
    public static func lutCorrect(_ r0: Double, _ g0: Double, _ b0: Double) -> (Double, Double, Double) {
        let r = min(1, max(0, r0)), g = min(1, max(0, g0)), b = min(1, max(0, b0))
        let er = max(0, r - max(g, b)), eb = max(0, b - max(r, g)), eg = max(0, g - max(r, b))
        let my = max(0, min(r, g) - b), mm = max(0, min(r, b) - g), mc = max(0, min(g, b) - r)
        let f = [er, eb, eg, er * er, eb * eb, er * g, er * b, eb * r, eb * g, er * r, eb * b,
                 my * er, mm * er, mm * eb, mc * eb, mm, my, mc, er * (1 - r), eb * (1 - b),
                 er * er * er, eb * eb * eb, er * er * g, eb * eb * r, er * g * g, eb * r * r,
                 mm * mm, my * my, mc * mc, er * mm * mm, eb * mm * mm]
        var out = [r, g, b]
        for (i, x) in f.enumerated() where x != 0 {
            for ch in 0..<3 { out[ch] += x * lutCoefficients[i][ch] }
        }
        return (min(1, max(0, out[0])), min(1, max(0, out[1])), min(1, max(0, out[2])))
    }

    static let lutCoefficients: [[Double]] = [
        [-0.22771, 0.00565, -0.02657],
        [-0.04578, 0.00048, -0.20979],
        [-0.00289, 0.00269, -0.00288],
        [-0.13404, 0.08816, 0.28593],
        [0.26152, -0.03129, -0.45514],
        [0.20817, -0.22188, 0.29190],
        [-0.04794, 0.12561, -0.16533],
        [-0.19971, 0.07769, -0.13302],
        [0.26529, -0.10607, 0.25788],
        [-0.16698, -0.01037, -0.04264],
        [-0.08173, -0.04371, -0.30464],
        [0.01501, -0.22414, -0.16324],
        [-0.24111, 0.12335, -0.62047],
        [-0.60855, 0.09365, -0.10738],
        [-0.14355, -0.09011, 0.28352],
        [0.05726, 0.00648, 0.03632],
        [-0.00973, -0.04158, 0.02144],
        [0.01037, -0.03776, -0.01498],
        [-0.06073, 0.01602, 0.01607],
        [0.03596, 0.04419, 0.09484],
        [0.24094, -0.02589, -0.15483],
        [-0.09902, 0.11643, 0.70673],
        [-0.29924, 0.07269, -0.10795],
        [0.14010, 0.18757, 0.55278],
        [0.12542, 0.16795, -0.04946],
        [-0.01369, 0.08555, 0.12032],
        [-0.06367, -0.00261, -0.03669],
        [0.03707, 0.07426, -0.03073],
        [-0.01635, 0.06452, 0.03399],
        [1.05746, -0.40696, 0.96151],
        [1.03010, -0.34521, 0.94932],
    ]

    /// `lutCorrect` 采样成的色立方(每格 RGBA 四个 Float,r 变化最快)。
    public static func colorCube(dimension n: Int) -> Data {
        var values = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let d = Double(n - 1)
                    let (cr, cg, cb) = lutCorrect(Double(r) / d, Double(g) / d, Double(b) / d)
                    let o = ((b * n + g) * n + r) * 4
                    values[o] = Float(cr); values[o + 1] = Float(cg); values[o + 2] = Float(cb)
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: - 几何与转动

    /// 第 i 份副本在时刻 t 的绕自身中心转角(弧度,y 向上坐标里正为逆时针;AM 是顺时针转,所以为负)。
    public static func spinAngle(layer i: Int, time t: Double) -> Double {
        -2 * Double.pi * t / layers[i].period
    }

    /// 第 i 份副本在时刻 t 摆在哪:中心(视图坐标,y 向上)、总转角(自转 + 父层公转)、副本半边长(点)。
    public static func placement(layer i: Int, viewSize: CGSize, time t: Double)
        -> (center: CGPoint, angle: Double, halfSide: Double) {
        let l = layers[i]
        let unit = Double(max(viewSize.width, viewSize.height)) / 2
        var dx = l.dx, dy = l.dy, angle = spinAngle(layer: i, time: t)
        if let p = l.parent {
            let a = spinAngle(layer: p, time: t)
            (dx, dy) = (dx * cos(a) - dy * sin(a), dx * sin(a) + dy * cos(a))
            angle += a
        }
        let c = CGPoint(x: Double(viewSize.width) / 2 + dx * unit, y: Double(viewSize.height) / 2 + dy * unit)
        return (c, angle, l.halfSide * unit)
    }

    /// 一整圈的离散关键帧角度(弧度),从时刻 `start` 那一档开始,`stepsPerSecond` 档每秒;首尾差一整圈,
    /// `repeatCount = .infinity` 循环时接得上。
    public static func turnAngles(period: Double, start: Double, stepsPerSecond: Double = 10) -> [Double] {
        let steps = max(2, Int((period * stepsPerSecond).rounded()))
        return (0...steps).map { k in -2 * Double.pi * (start / period + Double(k) / Double(steps)) }
    }

    /// 动画起点(秒):按曲目种子在一个完整周期里取,同一首歌每次从同一处开始。
    public static func startTime(seed: UInt64) -> Double {
        Double(seed % UInt64(cycle))
    }

    // MARK: - 烘焙

    public struct Baked {
        /// 底层:第一份副本(半边长 1.4)外延铺到 `baseHalfExtent`,不透明。
        public let base: CGImage
        /// 底层位图边长对应的半边长(单位同 `Layer`)。
        public let baseHalfExtent: Double
        /// 上层:半边长 0.7 的副本连软边,带透明;第二、三份共用。
        public let overlay: CGImage
        /// 上层位图边长对应的半边长。
        public let overlayHalfExtent: Double
        /// 底层可见区的均色(sRGB 0...1)。
        public let meanColor: (r: Double, g: Double, b: Double)
    }

    private static let cubeSide = 17
    private static let cube = colorCube(dimension: cubeSide).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }

    /// 过一遍色表(三线性插值),输入先夹到 0...1。
    static func graded(_ r: Float, _ g: Float, _ b: Float) -> (r: Float, g: Float, b: Float) {
        let n = cubeSide
        func split(_ v: Float) -> (Int, Float) {
            let x = min(1, max(0, v)) * Float(n - 1)
            let i = min(n - 2, Int(x))
            return (i, x - Float(i))
        }
        let (ri, rf) = split(r), (gi, gf) = split(g), (bi, bf) = split(b)
        return cube.withUnsafeBufferPointer { c in
            var out: (Float, Float, Float) = (0, 0, 0)
            for corner in 0..<8 {
                let (dr, dg, db) = (corner & 1, corner >> 1 & 1, corner >> 2)
                let w = (dr == 1 ? rf : 1 - rf) * (dg == 1 ? gf : 1 - gf) * (db == 1 ? bf : 1 - bf)
                let o = (((bi + db) * n + gi + dg) * n + ri + dr) * 4
                out.0 += w * c[o]; out.1 += w * c[o + 1]; out.2 += w * c[o + 2]
            }
            return out
        }
    }

    /// 四个浮点平面(RGB 预乘 alpha),正方形,逐行从上到下。
    private struct Planes {
        var side: Int
        var channels: [[Float]]
    }

    /// 烘两张位图,边长 `storeSide` 像素。颜色运算在 sRGB 编码值上做(跟 AM 一样);模糊前不截断,超出 0...1 的值留到色表才夹。
    public static func bake(_ source: CGImage, storeSide: Int = 240) -> Baked? {
        let n = 128
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let art = data.bindMemory(to: UInt8.self, capacity: n * n * 4)
        let sigmaUnits = blurSigmaPoints / (referenceWidth / 2)

        // 封面四周各垫 `pad` 像素:`extended` 时垫边缘像素,否则垫透明。
        func colored(_ darken: Double, pad: Int, extended: Bool) -> Planes {
            let m = colorMatrix(darken: darken)
            let rows = m.rows.map { $0.map { Float($0 / 255) } }, bias = Float(m.bias)
            let side = n + 2 * pad
            var out = Planes(side: side, channels: Array(repeating: [Float](repeating: 0, count: side * side), count: 4))
            for y in 0..<side {
                for x in 0..<side {
                    let sx = min(n - 1, max(0, x - pad)), sy = min(n - 1, max(0, y - pad))
                    guard extended || (sx == x - pad && sy == y - pad) else { continue }
                    let p = art + (sy * n + sx) * 4, o = y * side + x
                    let (r, g, b) = (Float(p[0]), Float(p[1]), Float(p[2]))
                    for c in 0..<3 { out.channels[c][o] = rows[c][0] * r + rows[c][1] * g + rows[c][2] * b + bias }
                    out.channels[3][o] = 1
                }
            }
            return out
        }
        // 模糊完按反预乘的颜色过色表,再乘回 alpha。
        func blurredAndGraded(_ planes: Planes, sigma: Double, edge: PlaneFilter.Edge) -> Planes {
            var out = planes
            out.channels = planes.channels.map {
                PlaneFilter.blur($0, width: planes.side, height: planes.side, sigma: sigma, edge: edge)
            }
            for i in 0..<out.side * out.side {
                let a = out.channels[3][i]
                guard a > 0 else { continue }
                let c = graded(out.channels[0][i] / a, out.channels[1][i] / a, out.channels[2][i] / a)
                out.channels[0][i] = c.r * a; out.channels[1][i] = c.g * a; out.channels[2][i] = c.b * a
            }
            return out
        }
        // 取中心见方 2h 像素那块,双线性放到 storeSide。
        func render(_ planes: Planes, halfExtentPixels h: Double) -> CGImage? {
            guard let ctx = CGContext(data: nil, width: storeSide, height: storeSide, bitsPerComponent: 8, bytesPerRow: storeSide * 4,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = ctx.data else { return nil }
            let px = data.bindMemory(to: UInt8.self, capacity: storeSide * storeSide * 4)
            let side = planes.side, step = 2 * h / Double(storeSide), start = Double(side) / 2 - h
            let taps = (0..<storeSide).map { i -> (Int, Int, Float) in
                let at = min(Double(side - 1), max(0, start + (Double(i) + 0.5) * step - 0.5))
                let lo = Int(at)
                return (lo, min(side - 1, lo + 1), Float(at - Double(lo)))
            }
            for (c, plane) in planes.channels.enumerated() {
                plane.withUnsafeBufferPointer { v in
                    for y in 0..<storeSide {
                        let (y0, y1, fy) = taps[y]
                        for x in 0..<storeSide {
                            let (x0, x1, fx) = taps[x]
                            let top = v[y0 * side + x0] * (1 - fx) + v[y0 * side + x1] * fx
                            let bottom = v[y1 * side + x0] * (1 - fx) + v[y1 * side + x1] * fx
                            px[(y * storeSide + x) * 4 + c] = UInt8(min(255, max(0, ((top * (1 - fy) + bottom * fy) * 255).rounded())))
                        }
                    }
                }
            }
            return ctx.makeImage()
        }

        // 底层:像素 / 单位 = 128 / (2 × 1.4)。外延后模糊,不透明。
        let l0 = layers[0]
        let px0 = Double(n) / (2 * l0.halfSide)
        let base0 = blurredAndGraded(colored(l0.darken, pad: Int((baseHalfExtent * px0).rounded(.up)) - n / 2 + 1, extended: true),
                                     sigma: sigmaUnits * px0, edge: .clamp)
        guard let base = render(base0, halfExtentPixels: baseHalfExtent * px0) else { return nil }

        // 上层:放在透明底上模糊出软边。
        let l1 = layers[1]
        let px1 = Double(n) / (2 * l1.halfSide)
        let overlayHalfExtent = l1.halfSide + 3 * sigmaUnits
        let over1 = blurredAndGraded(colored(l1.darken, pad: Int((overlayHalfExtent * px1).rounded(.up)) - n / 2 + 1, extended: false),
                                     sigma: sigmaUnits * px1, edge: .zero)
        guard let overlay = render(over1, halfExtentPixels: overlayHalfExtent * px1) else { return nil }

        // 均色取底层中间那块(宽窗口能看到的范围大致是半宽 1、半高 0.6)。
        let mid = base0.side / 2
        let columns = mid - Int(px0.rounded())..<mid + Int(px0.rounded()), rows = mid - Int((0.6 * px0).rounded())..<mid + Int((0.6 * px0).rounded())
        let mean = base0.channels.prefix(3).map { plane -> Double in
            var sum = 0.0
            for y in rows { for x in columns { sum += Double(plane[y * base0.side + x]) } }
            return (sum / Double(rows.count * columns.count) * 255).rounded() / 255
        }
        return Baked(base: base, baseHalfExtent: baseHalfExtent, overlay: overlay,
                     overlayHalfExtent: overlayHalfExtent, meanColor: (mean[0], mean[1], mean[2]))
    }

    /// 时刻 t 的一帧画进 `ctx`(y 向上,`size` 为点尺寸;歌词窗口的图层树按同样的几何摆)。
    public static func drawFrame(_ baked: Baked, in ctx: CGContext, size: CGSize, time t: Double) {
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: baked.meanColor.r, green: baked.meanColor.g, blue: baked.meanColor.b, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        let unit = Double(max(size.width, size.height)) / 2
        for i in layers.indices {
            let p = placement(layer: i, viewSize: size, time: t)
            let image = i == 0 ? baked.base : baked.overlay
            let half = (i == 0 ? baked.baseHalfExtent : baked.overlayHalfExtent) * unit
            ctx.saveGState()
            ctx.translateBy(x: p.center.x, y: p.center.y)
            ctx.rotate(by: CGFloat(p.angle))
            ctx.draw(image, in: CGRect(x: -half, y: -half, width: 2 * half, height: 2 * half))
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}
