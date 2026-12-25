import Foundation

/// 悬浮歌词的控制胶囊(播放控制排、解锁键、「位置已固定」提示)跟随歌词主题时用的一套颜色。
///
/// 胶囊背后是任意桌面,底板半透明,所以对比度按最不利的情形算:底板直接叠在纯白和纯黑上,取低的那个。
/// 真机上中间还隔着一层玻璃,只会比这好。取色规则见 04 章决策 138。
public struct OverlayToolbarPalette: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public var r, g, b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = min(1, max(0, r))
            self.g = min(1, max(0, g))
            self.b = min(1, max(0, b))
        }

        public static let white = RGB(r: 1, g: 1, b: 1)
        public static let black = RGB(r: 0, g: 0, b: 0)

        public var luminance: Double { CoverAccentMath.relativeLuminance(r: r, g: g, b: b) }
        /// 配黑字比配白字清楚。
        public var isLight: Bool { luminance > 0.179 }
        public func contrast(_ other: RGB) -> Double { CoverAccentMath.contrastRatio(luminance, other.luminance) }
        public func mixed(_ other: RGB, _ t: Double) -> RGB {
            RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
        }
    }

    /// 取色要看的那几项配色,都是此刻实际显示的颜色。
    public struct Theme: Equatable, Sendable {
        /// 正文颜色(跟随封面时是封面算出来的那个)。
        public var text: RGB
        public var followsCover: Bool
        public var rainbow: Bool
        /// 背景看不见时 nil。
        public var background: RGB?
        public var backgroundAlpha: Double
        /// 描边关着时 nil。
        public var stroke: RGB?
        public var strokeAlpha: Double

        public init(text: RGB, followsCover: Bool = false, rainbow: Bool = false,
                    background: RGB? = nil, backgroundAlpha: Double = 0, stroke: RGB? = nil, strokeAlpha: Double = 1) {
            self.text = text
            self.followsCover = followsCover
            self.rainbow = rainbow
            self.background = background
            self.backgroundAlpha = backgroundAlpha
            self.stroke = stroke
            self.strokeAlpha = strokeAlpha
        }
    }

    /// 图标对底板的最低对比度。
    public static let minContrast = 4.5
    public static let baseAlpha = 0.62
    public static let maxAlpha = 0.92
    /// 背景色淡于这个不透明度时,看见的主要是桌面,不拿它当底板色。
    public static let minBackgroundAlpha = 0.4
    /// 描边淡于这个不透明度时不算有描边,同悬浮歌词封面取色的门槛。
    public static let minStrokeAlpha = 0.5
    public static let lightPlate = RGB(r: 0.97, g: 0.97, b: 0.98)
    public static let darkPlate = RGB(r: 0.10, g: 0.10, b: 0.11)
    public static let heartRed = RGB(r: 1, g: 0.23, b: 0.19)

    public var icon: RGB
    public var plate: RGB
    public var plateAlpha: Double
    /// 点亮的「喜欢」。
    public var heart: RGB

    public var plateIsLight: Bool { plate.isLight }

    /// 开关关着返回 nil:胶囊照固定的深底白图标画。
    public static func resolve(enabled: Bool, theme: @autoclosure () -> Theme) -> OverlayToolbarPalette? {
        enabled ? resolve(theme()) : nil
    }

    public static func resolve(_ theme: Theme) -> OverlayToolbarPalette {
        var icon = theme.rainbow ? RGB.white : theme.text
        let background = theme.backgroundAlpha >= minBackgroundAlpha ? theme.background : nil
        var plate = background ?? neutralPlate(theme)
        // 有背景色时底板跟卡片差不多厚。
        var alpha = background == nil ? baseAlpha : min(maxAlpha, max(baseAlpha, theme.backgroundAlpha))

        // 先加厚底板,到顶还不够再动图标。
        while alpha < maxAlpha, worstContrast(icon, plate: plate, alpha: alpha) < minContrast {
            alpha = min(maxAlpha, alpha + 0.02)
        }
        if worstContrast(icon, plate: plate, alpha: alpha) < minContrast {
            for desktop in [RGB.white, .black] {
                icon = fitted(icon, against: desktop.mixed(plate, alpha), minContrast: minContrast)
            }
            if worstContrast(icon, plate: plate, alpha: alpha) < minContrast {
                let black = worstContrast(.black, plate: plate, alpha: alpha)
                let white = worstContrast(.white, plate: plate, alpha: alpha)
                icon = black >= white ? .black : .white
                // 中间调的背景色上黑白图标都不够清楚,把底板往反方向推到够为止。
                let away: RGB = icon == .black ? .white : .black
                while worstContrast(icon, plate: plate, alpha: alpha) < minContrast { plate = plate.mixed(away, 0.05) }
            }
        }
        return OverlayToolbarPalette(icon: icon, plate: plate, plateAlpha: alpha, heart: heart(plate: plate, alpha: alpha))
    }

    /// 底板叠在纯白、纯黑桌面上时,跟 `color` 对比较小的那个。
    public static func worstContrast(_ color: RGB, plate: RGB, alpha: Double) -> Double {
        min(color.contrast(RGB.white.mixed(plate, alpha)), color.contrast(RGB.black.mixed(plate, alpha)))
    }

    /// 背景透明时的底板。有描边就按描边的深浅选:文字色本来就是对着描边调过的,跟随封面时换歌底板也不会深浅来回跳。
    /// 跟随封面又没描边时文字一律是提亮过的,固定用深底。只有固定色、没描边才看文字自己的深浅。
    private static func neutralPlate(_ theme: Theme) -> RGB {
        if theme.rainbow { return darkPlate }
        if let stroke = theme.stroke, theme.strokeAlpha >= minStrokeAlpha { return stroke.isLight ? lightPlate : darkPlate }
        if theme.followsCover { return darkPlate }
        return theme.text.isLight ? darkPlate : lightPlate
    }

    /// 红心:浅底上往 `minContrast` 压暗,深底上往 3 提亮,压暗最多三成、提亮最多两成,再多就不像红了;底板自己偏红、
    /// 调到头还分不开时不设上限。
    private static func heart(plate: RGB, alpha: Double) -> RGB {
        let away: RGB = plate.isLight ? .black : .white
        let hardest = (plate.isLight ? RGB.black : .white).mixed(plate, alpha)
        let full = fitted(heartRed, against: hardest, minContrast: plate.isLight ? minContrast : 3)
        let capped = heartRed.mixed(away, plate.isLight ? 0.3 : 0.2)
        return full.contrast(hardest) <= capped.contrast(hardest) || capped.contrast(plate) < 3 ? full : capped
    }

    private static func fitted(_ color: RGB, against other: RGB, minContrast: Double) -> RGB {
        let c = CoverAccentMath.accentAgainstStroke(r: color.r, g: color.g, b: color.b,
                                                    strokeR: other.r, strokeG: other.g, strokeB: other.b, minContrast: minContrast)
        return RGB(r: c.r, g: c.g, b: c.b)
    }
}
