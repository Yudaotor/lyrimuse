import Accelerate
import Foundation

/// 在 CPU 上给一张浮点平面(每像素一个数,逐行从上到下)做高斯模糊。
///
/// 封面背景、歌词描边这些小图的模糊都用它,不用 CoreImage:建 `CIContext` 会把显卡驱动和几十 MB 图形内存带进进程,
/// 头一次建还可能等 GPU 好几秒(03 章决策 77)。
public enum PlaneFilter {
    public enum Edge: Sendable {
        /// 边缘像素向外延伸。
        case clamp
        /// 图外按 0 算。
        case zero
    }

    /// 归一化的高斯核:每一格取高斯在这个像素宽度上的积分,不是像素中心的取样。σ 只有一像素上下时两者差几个百分点,
    /// 描边按透明度 1% 的等值线定外沿,取样的核会让描边细一圈。半径取 4σ,σ 不到 2 像素时取 3σ。
    public static func gaussianKernel(sigma: Double) -> [Float] {
        let radius = max(1, Int((sigma * (sigma < 2 ? 3 : 4)).rounded(.up)))
        func below(_ x: Double) -> Double { 0.5 * erfc(-x / (sigma * 2.0.squareRoot())) }
        let raw = (-radius...radius).map { below(Double($0) + 0.5) - below(Double($0) - 0.5) }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }

    public static func blur(_ plane: [Float], width: Int, height: Int, sigma: Double, edge: Edge) -> [Float] {
        guard sigma > 0, width > 0, height > 0, plane.count == width * height else { return plane }
        let kernel = gaussianKernel(sigma: sigma)
        var source = plane
        var out = [Float](repeating: 0, count: plane.count)
        let rowBytes = width * MemoryLayout<Float>.stride
        let error = source.withUnsafeMutableBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                var from = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
                var to = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
                return vImageSepConvolve_PlanarF(
                    &from, &to, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count), 0, 0,
                    vImage_Flags(edge == .clamp ? kvImageEdgeExtend : kvImageBackgroundColorFill))
            }
        }
        return error == kvImageNoError ? out : plane
    }
}
