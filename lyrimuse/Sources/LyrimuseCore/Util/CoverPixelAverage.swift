import CoreGraphics
import Foundation

/// 把一张图的若干块矩形各平均成一个像素。封面均色和封面指纹都用它。
///
/// 在 CPU 上数像素,不用 CoreImage(理由见 `PlaneFilter`)。按图片自己的编码值平均,不做色彩管理。
public enum CoverPixelAverage {
    /// 先把图缩到长边不超过这么多像素再平均:均值几乎不变,大封面不必整张解码。
    static let maxSide = 512

    /// 每块矩形(图片像素坐标,原点在左下角)的预乘 alpha RGBA8 四个字节,跨在边上的像素按盖住的面积算。
    public static func premultipliedRGBA(of image: CGImage, in rects: [CGRect]) -> [[UInt8]]? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = scale < 1 ? .high : .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let sx = Double(width) / Double(image.width), sy = Double(height) / Double(image.height)
        return rects.map { rect in
            average(pixels, width: width, height: height,
                    x0: Double(rect.minX) * sx, x1: Double(rect.maxX) * sx,
                    y0: Double(height) - Double(rect.maxY) * sy, y1: Double(height) - Double(rect.minY) * sy)
        }
    }

    private static func average(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int,
                                x0: Double, x1: Double, y0: Double, y1: Double) -> [UInt8] {
        let columns = max(0, Int(x0.rounded(.down)))..<max(1, min(width, Int(x1.rounded(.up))))
        let rows = max(0, Int(y0.rounded(.down)))..<max(1, min(height, Int(y1.rounded(.up))))
        let weights = columns.map { max(0, min(x1, Double($0 + 1)) - max(x0, Double($0))) }
        var sum = (0.0, 0.0, 0.0, 0.0), area = 0.0
        let across = weights.reduce(0, +)
        for y in rows {
            let down = max(0, min(y1, Double(y + 1)) - max(y0, Double(y)))
            guard down > 0 else { continue }
            var line = (0.0, 0.0, 0.0, 0.0)
            var p = pixels + (y * width + columns.lowerBound) * 4
            for w in weights {
                line.0 += w * Double(p[0]); line.1 += w * Double(p[1]); line.2 += w * Double(p[2]); line.3 += w * Double(p[3])
                p += 4
            }
            sum.0 += down * line.0; sum.1 += down * line.1; sum.2 += down * line.2; sum.3 += down * line.3
            area += down * across
        }
        guard area > 0 else { return [0, 0, 0, 0] }
        return [sum.0, sum.1, sum.2, sum.3].map { UInt8(min(255, max(0, ($0 / area).rounded()))) }
    }
}
