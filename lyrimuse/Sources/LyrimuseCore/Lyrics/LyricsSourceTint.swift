import AppKit
import LyrimuseCoreBase

/// 歌词来源名的配色:每个来源一个底色,画之前一律过 `legible`,深浅外观下、选中行里都看得清。
/// 加新来源只在 `bases` 里加一行,挑跟别家分得开的色相就行,明暗不用管(11 章决策 216)。
public enum LyricsSourceTint {
    public struct RGB: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// 往另一种颜色混 `amount`(0~1)。
        func mixed(with other: RGB, by amount: Double) -> RGB {
            RGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
                blue: blue + (other.blue - blue) * amount)
        }

        var luminance: Double { CoverAccentMath.relativeLuminance(r: red, g: green, b: blue) }
    }

    /// 系统色,深浅外观各有一份。
    public enum SystemColor: Sendable {
        case red, orange, yellow, green, mint, teal, cyan, blue, purple, pink, brown, gray

        var color: NSColor {
            switch self {
            case .red: return .systemRed
            case .orange: return .systemOrange
            case .yellow: return .systemYellow
            case .green: return .systemGreen
            case .mint: return .systemMint
            case .teal: return .systemTeal
            case .cyan: return .systemCyan
            case .blue: return .systemBlue
            case .purple: return .systemPurple
            case .pink: return .systemPink
            case .brown: return .systemBrown
            case .gray: return .systemGray
            }
        }
    }

    public enum Base: Sendable {
        case system(SystemColor)
        case hsb(hue: Double, saturation: Double, brightness: Double)

        var color: NSColor {
            switch self {
            case .system(let system): return system.color
            case .hsb(let hue, let saturation, let brightness):
                return NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            }
        }
    }

    /// 各来源的底色。先用系统色(网易云红、QQ 音乐绿、Apple Music 蓝这类贴近各自品牌),系统色用完了取空着的色相。
    /// `kkbox` 起是播放器本地歌词和导入的文件,不是歌词源。
    public static let bases: [String: Base] = [
        "netease": .system(.red),
        "qq": .system(.green),
        "kugou": .system(.cyan),
        "lrclib": .system(.purple),
        "amll": .system(.orange),
        "lyricfind": .system(.pink),
        "kuwo": .system(.brown),
        "migu": .system(.mint),
        "deezer": .system(.teal),
        "applemusic": .system(.blue),
        "soda": .hsb(hue: 0.25, saturation: 0.7, brightness: 0.72),
        "vibe": .hsb(hue: 0.88, saturation: 0.6, brightness: 0.65),
        "genie": .hsb(hue: 0.13, saturation: 0.75, brightness: 0.62),
        "petitlyrics": .hsb(hue: 0.02, saturation: 0.45, brightness: 0.9),
        "zing": .hsb(hue: 0.72, saturation: 0.45, brightness: 0.9),
        "megalobiz": .hsb(hue: 0.68, saturation: 0.65, brightness: 0.85),
        "betterlyrics": .hsb(hue: 0.95, saturation: 0.65, brightness: 0.6),
        "unison": .hsb(hue: 0.53, saturation: 0.75, brightness: 0.5),
        "kkbox": .system(.yellow),
        "spotify": .system(.gray),
        "amazon": .hsb(hue: 0.56, saturation: 0.55, brightness: 0.95),
        "localfile": .hsb(hue: 0.75, saturation: 0.25, brightness: 0.7),
        "lxmusic": .hsb(hue: 0.42, saturation: 0.55, brightness: 0.72),
        "anylisten": .hsb(hue: 0.64, saturation: 0.45, brightness: 0.62),
        "ytmrs": .hsb(hue: 0.0, saturation: 0.8, brightness: 0.48),
        "streetvoice": .hsb(hue: 0.02, saturation: 0.45, brightness: 0.98),
        "import": .hsb(hue: 0.6, saturation: 0.3, brightness: 0.62),
    ]

    /// 画来源名用的颜色,跟外观换;认不出的来源(没有来源、自定义来源)是 nil。
    public static func color(_ source: String) -> NSColor? { colors[source] }

    nonisolated(unsafe) private static let colors: [String: NSColor] = bases.reduce(into: [:]) { out, entry in
        let base = entry.value
        out[entry.key] = NSColor(name: "LyricsSource-\(entry.key)") { appearance in
            var tint = NSColor.secondaryLabelColor
            // 系统色按当前绘制外观取值,不一定是传进来的这一个。
            appearance.performAsCurrentDrawingAppearance {
                guard let rgb = base.color.usingColorSpace(.sRGB) else { return }
                let shown = legible(RGB(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent),
                                    dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
                tint = NSColor(srgbRed: shown.red, green: shown.green, blue: shown.blue, alpha: 1)
            }
            return tint
        }
    }

    /// 来源名会落在哪几种底上、各要多少对比度。`level` 是灰阶:窗口底和选中行(列表没有焦点时的灰底;有焦点时整行换白字,
    /// 不用来源色)。歌词管理的列表铺在玻璃侧栏上,那层底的深浅在这两级之间。
    public struct Ground: Sendable {
        public let level: Double
        public let minimumContrast: Double
    }

    /// 门槛是窗口底 4:1、选中行 3:1,多留 0.05 给颜色取整。
    public static func grounds(dark: Bool) -> [Ground] {
        dark ? [Ground(level: 30 / 255, minimumContrast: 4.05), Ground(level: 70 / 255, minimumContrast: 3.05)]
            : [Ground(level: 1, minimumContrast: 4.05), Ground(level: 220 / 255, minimumContrast: 3.05)]
    }

    /// 深色下往白里混、浅色下往黑里混,混到每种底上都够对比度为止;本来就够的原样返回。
    public static func legible(_ color: RGB, dark: Bool) -> RGB {
        let target = dark ? RGB(red: 1, green: 1, blue: 1) : RGB(red: 0, green: 0, blue: 0)
        for step in 0..<100 {
            let candidate = color.mixed(with: target, by: Double(step) / 100)
            if grounds(dark: dark).allSatisfy({ contrast(candidate, onGray: $0.level) >= $0.minimumContrast }) { return candidate }
        }
        return target
    }

    public static func contrast(_ color: RGB, onGray level: Double) -> Double {
        CoverAccentMath.contrastRatio(color.luminance, CoverAccentMath.relativeLuminance(r: level, g: level, b: level))
    }
}
