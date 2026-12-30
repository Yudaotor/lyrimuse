import CoreGraphics
import Foundation
import LyrimuseCore

/// 歌词描边的计算(`LyricStrokeMask`):外沿位置、过渡宽度、字色透明度、落点取整。
func strokeMaskTests() {
    let w = 64, h = 32, edge = 32
    /// 左半边是字、右半边是空的一条直边,描完后中间那一行。
    func halfPlane(_ width: OverlayTextStrokeWidth, scale: CGFloat, opacity: Double = 1, stride: Int = 1) -> [Float] {
        var px = [UInt8](repeating: 0, count: w * h * stride)
        for y in 0..<h { for x in 0..<edge { px[(y * w + x) * stride] = 255 } }
        let mask = LyricStrokeMask.expand(px, stride: stride, width: w, height: h, sigma: width.points, scale: scale, opacity: opacity)
        return Array(mask[(h / 2 * w)..<(h / 2 * w + w)])
    }
    /// 描边伸出字边多少像素:字外各像素透明度之和。
    func reach(_ row: [Float]) -> Double { row[edge...].reduce(0) { $0 + Double($1) } }

    for scale in [CGFloat(1), 2] {
        let rows = OverlayTextStrokeWidth.allCases.map { halfPlane($0, scale: scale) }
        expectEqual(zip(rows, OverlayTextStrokeWidth.allCases).map { abs(reach($0) - 2.326 * Double($1.points * scale)) < 0.35 },
                    [true, true, true], "描边计算: \(Int(scale))x 下三档的外沿都在离字边 2.326σ 处")
        expectEqual(rows.map { row in (1...2).contains(row.filter { $0 > 0.02 && $0 < 0.98 }.count) }, [true, true, true],
                    "描边计算: \(Int(scale))x 下外沿有一像素左右的过渡,既不是硬边也不是糊的")
        expectEqual(rows.allSatisfy { $0[..<edge].allSatisfy { $0 == 1 } }, true, "描边计算: 字底下是实心的")
    }
    let solid = halfPlane(.standard, scale: 2), faint = halfPlane(.standard, scale: 2, opacity: 0.35)
    expectEqual(reach(faint) < reach(solid) - 0.5 && reach(faint) > 0 && faint[0] == 1, true,
                "描边计算: 半透明的字描边细一点,照样实心")
    expectEqual(halfPlane(.standard, scale: 2, stride: 4), solid, "描边计算: 隔几个字节取一个透明度,结果一样")

    // 正文落在哪一格由「坐标 × 比例」取整定,离屏那份必须带同一个坐标、落在同一格。
    let same = [CGFloat(0), 10, 10.25, 212.75, 212.25].allSatisfy {
        let p = LyricStrokeMask.placement($0, scale: 2)
        return p.origin == $0 && p.pixel == ($0 * 2).rounded()
    }
    expectEqual(same, true, "描边落点: 不是负的坐标原样带进离屏那份,取整方式跟屏幕上一致")
    let negative = LyricStrokeMask.placement(-3.25, scale: 2)
    expectEqual([negative.origin, negative.pixel], [0.75, 2], "描边落点: 负坐标加整数点挪正,像素里的位置不变")
}
