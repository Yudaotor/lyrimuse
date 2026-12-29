import CoreGraphics
import Foundation

/// 灵动岛「跟随封面」背景:封面缩小后大半径高斯模糊,边缘实心。在线性光下模糊(亮块化开后不发暗)。
///
/// 模糊之后没有细节,算在 `workWidth` 宽上,出图 `outputWidth` 宽,视图铺开时再放大。
public enum CoverBackdropBlur {
    /// σ 相对图宽的比例。
    static let sigmaRatio = 40.0 / 720
    static let workWidth = 180
    static let oversample = 4
    static let outputWidth = 360

    private static let toLinear: [Float] = (0..<256).map {
        let v = Double($0) / 255
        return Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
    }

    private static func encoded(_ v: Float) -> UInt8 {
        let x = min(1, max(0, v))
        return UInt8(((x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055) * 255).rounded())
    }

    public static func bake(_ source: CGImage) -> CGImage? {
        guard source.width > 0, source.height > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = workWidth
        let height = max(1, Int((Double(width) * Double(source.height) / Double(source.width)).rounded()))
        func context(_ w: Int, _ h: Int) -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        // 平均只能在线性光里做:按原尺寸解出来,逐点取样到 `workWidth` 的 `oversample` 倍,转成线性再每格平均。往小尺寸的
        // CGContext 里画(哪怕关掉插值)是按编码值平均,JPEG 还会直接降采样解码,细碎高对比的大封面会整张偏暗;
        // 取样的噪点会被这么大的 σ 抹掉。
        guard let full = context(source.width, source.height) else { return nil }
        full.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard let data = full.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: source.width * source.height * 4)
        let k = oversample
        // 四周按最外一圈像素往外垫够 4σ 再缩:封面带一两像素的细边框时,垫出去的是边框的颜色,不是边框跟里面平均过的。
        let sigma = sigmaRatio * Double(width), pad = Int((sigma * 4).rounded(.up))
        let paddedWidth = width + 2 * pad, paddedHeight = height + 2 * pad
        func samples(_ padded: Int, _ inner: Int, _ from: Int) -> [Int] {
            (0..<padded * k).map { i in
                let at = min(inner * k - 1, max(0, i - pad * k))
                return min(from - 1, (2 * at + 1) * from / (2 * inner * k))
            }
        }
        let columns = samples(paddedWidth, width, source.width).map { $0 * 4 }
        let rows = samples(paddedHeight, height, source.height)
        let planes = (0..<4).map { c -> [Float] in
            var plane = [Float](repeating: 0, count: paddedWidth * paddedHeight)
            let pixelRows = paddedHeight * k, pixelColumns = paddedWidth * k
            for y in 0..<pixelRows {
                let line = px + (rows[y] * source.width * 4 + c)
                let row = y / k * paddedWidth
                for x in 0..<pixelColumns {
                    let v = Int(line[columns[x]])
                    plane[row + x / k] += c == 3 ? Float(v) / 255 : toLinear[v]
                }
            }
            let scale = 1 / Float(k * k)
            let blurred = PlaneFilter.blur(plane.map { $0 * scale }, width: paddedWidth, height: paddedHeight, sigma: sigma, edge: .clamp)
            var inner: [Float] = []
            inner.reserveCapacity(width * height)
            for y in 0..<height {
                let start = (y + pad) * paddedWidth + pad
                inner += blurred[start..<start + width]
            }
            return inner
        }
        let outHeight = max(1, height * outputWidth / width)
        guard let out = context(outputWidth, outHeight), let outData = out.data else { return nil }
        let dst = outData.bindMemory(to: UInt8.self, capacity: outputWidth * outHeight * 4)
        func taps(_ count: Int, _ from: Int) -> [(Int, Int, Float)] {
            (0..<count).map { i in
                let center: Double = (Double(i) + 0.5) * Double(from) / Double(count) - 0.5
                let at: Double = min(Double(from - 1), max(0, center))
                return (Int(at), min(from - 1, Int(at) + 1), Float(at - at.rounded(.down)))
            }
        }
        let xs = taps(outputWidth, width), ys = taps(outHeight, height)
        for (c, plane) in planes.enumerated() {
            plane.withUnsafeBufferPointer { v in
                for y in 0..<outHeight {
                    let (y0, y1, fy) = ys[y]
                    for x in 0..<outputWidth {
                        let (x0, x1, fx) = xs[x]
                        let upper = y0 * width, lower = y1 * width
                        let topLeft = v[upper + x0], topRight = v[upper + x1]
                        let bottomLeft = v[lower + x0], bottomRight = v[lower + x1]
                        let top: Float = topLeft + (topRight - topLeft) * fx
                        let bottom: Float = bottomLeft + (bottomRight - bottomLeft) * fx
                        let value: Float = top + (bottom - top) * fy
                        let byte: UInt8
                        if c == 3 {
                            let scaled: Float = (value * 255).rounded()
                            byte = UInt8(min(255, max(0, scaled)))
                        } else {
                            byte = encoded(value)
                        }
                        dst[(y * outputWidth + x) * 4 + c] = byte
                    }
                }
            }
        }
        return out.makeImage()
    }
}
