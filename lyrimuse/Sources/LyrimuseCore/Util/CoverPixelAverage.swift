import CoreGraphics
import CoreImage
import Foundation

/// 把一张图的一块矩形平均成一个像素(`CIAreaAverage`)。封面均色和封面指纹都用它。
///
/// Intel 上用 CoreImage 的 CPU 渲染:只出一个像素,不值得去碰显卡驱动(03 章决策 76)。经 Rosetta 转译跑的 Intel 版不行,
/// 那里 CPU 渲染出来恒是全 0,照旧用默认的。Apple Silicon 一律用默认的。
public enum CoverPixelAverage {
    public enum Renderer: Sendable {
        case system
        case software
    }

    public static func renderer(nativeArm64: Bool, translated: Bool) -> Renderer {
        nativeArm64 || translated ? .system : .software
    }

    private static let preferred: Renderer = {
        #if arch(arm64)
        return renderer(nativeArm64: true, translated: false)
        #else
        return renderer(nativeArm64: false, translated: FeedbackLinks.runsUnderRosetta)
        #endif
    }()

    // CIContext 创建不便宜(约 15 毫秒)且线程安全,进程级各复用一个,用到才建。不指定 workingColorSpace:只是把一块图塌缩成
    // 均值,不需要色彩管理带来的准确性,换来的是渲染更快。
    nonisolated(unsafe) private static let systemContext = CIContext(options: [.workingColorSpace: NSNull()])
    nonisolated(unsafe) private static let softwareContext =
        CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: true])

    /// 预乘 alpha 的 RGBA8 四个字节。CPU 渲染给出全 0(整块透明,或者渲染器在这台机器上不工作)时用默认的再算一次。
    public static func premultipliedRGBA(of image: CIImage, in rect: CGRect) -> [UInt8]? {
        let pixel = premultipliedRGBA(of: image, in: rect, renderer: preferred)
        guard preferred == .software, pixel == [0, 0, 0, 0] else { return pixel }
        return premultipliedRGBA(of: image, in: rect, renderer: .system)
    }

    public static func premultipliedRGBA(of image: CIImage, in rect: CGRect, renderer: Renderer) -> [UInt8]? {
        guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: rect), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        (renderer == .software ? softwareContext : systemContext).render(
            output, toBitmap: &bitmap, rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return bitmap
    }
}
