import Foundation

/// 菜单栏图标里「App 图标」那一款占多大、位图怎么摆(见 06 章决策 131)。单位是点,带 `backing` 的是像素。
///
/// 圆角方块 `side` 见方,上下各留 `overhang`:节日图的帽子、兔耳朵探在方块上面。平时也留着,占位跟此刻是不是节日无关。
public struct MenuBarAppIconLayout: Equatable, Sendable {
    /// 「标准」大小下圆角方块的边长,跟「专辑封面」那一格一样。
    public static let standardSide: Double = 16
    public static let overhang: Double = 1.5

    /// 圆角方块的边长,取整点:小数边长在 1x、2x 屏上都对不齐像素。
    public let side: Double

    public init(scale: Double) {
        side = (Self.standardSide * scale).rounded()
    }

    public var width: Double { side }
    public var height: Double { side + 2 * Self.overhang }

    public func pixelSide(backing: Int) -> Int { Int(side) * backing }

    public func canvas(backing: Int) -> (width: Int, height: Int) {
        (pixelSide(backing: backing), Int(height) * backing)
    }

    /// 边长 `bitmapSide` 的位图放进 `canvas` 时左下角在哪(原点在画布左下)。节日图比方块四边各大整数个像素
    /// (`FestivalDockIcon.rasterLayout`),两者同心。
    public func bitmapOrigin(bitmapSide: Int, backing: Int) -> (x: Int, y: Int) {
        let margin = (bitmapSide - pixelSide(backing: backing)) / 2
        return (-margin, Int(Self.overhang * Double(backing)) - margin)
    }
}
