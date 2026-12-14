import CoreGraphics
import Foundation

/// 窗口改帧前的兜底夹取:宽高不超过所在屏幕、不是非有限值或负数,原点不是非有限值或离谱的大数。
/// 0 照常放行:面板先按 `contentRect: .zero` 建、摆位时再设尺寸是正常用法。
///
/// 起因是崩溃 C12:macOS 27.2.1 上灵动岛窗口的宽度被 SwiftUI 宿主的窗口尺寸桥一趟趟按约 1.5 倍放大,
/// 到 20 多亿时撞上 AppKit `_reallySetFrame:` 的帧范围断言(帧必须落在 INT_MIN…INT_MAX 内)直接中止。
/// 尺寸由控制器算好的窗口没有合法理由比所在屏幕还大,所以改帧入口一律先过这里:正常值原样放行,
/// 异常值夹住并让调用方留一条诊断。见 05 章决策 208、15 章决策 130。
///
/// 放在 LyrimuseCore:纯算术,selftest 直接断言超大、无穷、NaN、负值和正常值。
public enum WindowFrameClamp {
    public struct Result: Equatable {
        public let frame: CGRect
        /// 有任何一项被改过(宽、高或原点)。
        public let clamped: Bool

        public init(frame: CGRect, clamped: Bool) {
            self.frame = frame
            self.clamped = clamped
        }
    }

    /// 一块屏都没有(无头、拔掉显示器的那一瞬)时的尺寸上限:比现有最大的显示器还大,离 AppKit 的上限很远。
    public static let fallbackLimit = CGSize(width: 16_384, height: 16_384)
    /// 原点绝对值超过它就当成坏值。多屏排布的坐标远到不了这里。
    public static let originLimit: CGFloat = 1_000_000

    /// 夹取要设的帧。
    /// - Parameters:
    ///   - target: 要设的帧。
    ///   - current: 窗口当前的帧;要设的值是坏值(非有限、负数)时先拿它顶上(它也坏就用屏幕尺寸 / 屏幕原点)。
    ///   - screens: 各屏的 `frame`。尺寸上限取目标原点所在那块屏,原点不在任何屏上就取各屏里最大的宽和高。
    public static func clamp(_ target: CGRect, current: CGRect, screens: [CGRect]) -> Result {
        let limit = sizeLimit(for: target.origin, screens: screens)
        let fallbackOrigin = screens.first?.origin ?? .zero
        let width = side(target.size.width, current: current.size.width, limit: limit.width)
        let height = side(target.size.height, current: current.size.height, limit: limit.height)
        let x = coordinate(target.origin.x, current: current.origin.x, fallback: fallbackOrigin.x)
        let y = coordinate(target.origin.y, current: current.origin.y, fallback: fallbackOrigin.y)
        let frame = CGRect(x: x, y: y, width: width, height: height)
        let unchanged = frame.origin.x == target.origin.x && frame.origin.y == target.origin.y
            && frame.size.width == target.size.width && frame.size.height == target.size.height
        return Result(frame: unchanged ? target : frame, clamped: !unchanged)
    }

    /// 只夹尺寸(`setContentSize` 那一路):原点照当前帧。
    public static func clamp(size: CGSize, current: CGRect, screens: [CGRect]) -> (size: CGSize, clamped: Bool) {
        let result = clamp(CGRect(origin: current.origin, size: size), current: current, screens: screens)
        let sizeChanged = result.frame.size.width != size.width || result.frame.size.height != size.height
        return (sizeChanged ? result.frame.size : size, sizeChanged)
    }

    static func sizeLimit(for origin: CGPoint, screens: [CGRect]) -> CGSize {
        if origin.x.isFinite, origin.y.isFinite,
           let host = screens.first(where: { contains($0, origin) }) {
            return host.size
        }
        let widest = screens.map(\.width).filter { $0.isFinite && $0 > 0 }.max()
        let tallest = screens.map(\.height).filter { $0.isFinite && $0 > 0 }.max()
        return CGSize(width: widest ?? fallbackLimit.width, height: tallest ?? fallbackLimit.height)
    }

    /// 屏幕 frame 的右边、上边也算在内:灵动岛窗口贴屏幕顶,原点 y 加高度正好等于屏幕 maxY。
    private static func contains(_ screen: CGRect, _ point: CGPoint) -> Bool {
        point.x >= screen.minX && point.x <= screen.maxX && point.y >= screen.minY && point.y <= screen.maxY
    }

    private static func side(_ value: CGFloat, current: CGFloat, limit: CGFloat) -> CGFloat {
        func usable(_ v: CGFloat) -> Bool { v.isFinite && v >= 0 }
        let candidate = usable(value) ? value : (usable(current) ? current : limit)
        return min(candidate, limit)
    }

    private static func coordinate(_ value: CGFloat, current: CGFloat, fallback: CGFloat) -> CGFloat {
        func usable(_ v: CGFloat) -> Bool { v.isFinite && abs(v) <= originLimit }
        if usable(value) { return value }
        return usable(current) ? current : fallback
    }
}
