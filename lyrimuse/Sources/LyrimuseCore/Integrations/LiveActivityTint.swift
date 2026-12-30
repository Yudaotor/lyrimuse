import Foundation
import LyrimuseCoreBase

/// 实时活动从封面取的颜色:卡片「封面配色」的两个底色(封面左上半、右下半各取一个平均色,压暗到白字看得清),和胶囊里音浪的亮色。
public enum LiveActivityTint {
    /// 白字压在上面至少要有的对比度。副行、时间是半透明的白,所以比正文通常要的 4.5 高。
    static let minimumContrast = 7.0

    /// `pixels`:一行接一行的 RGBX(每像素 4 字节)。大小对不上时 nil。
    public static func colors(pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> [Int]? {
        guard width > 0, height > 0, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * (height - 1) + width * 4 else { return nil }
        var sums = [[Double]](repeating: [0, 0, 0, 0], count: 2)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let k = y * bytesPerRow + x * 4
                let half = x * height + y * width < width * height ? 0 : 1
                for c in 0..<3 { sums[half][c] += Double(pixels[k + c]) }
                sums[half][3] += 1
            }
        }
        return sums.map { s in
            let n = max(s[3], 1) * 255
            return dark(red: s[0] / n, green: s[1] / n, blue: s[2] / n)
        }
    }

    /// 音浪的颜色:封面上最抢眼的那一族颜色,提亮到深底上看得清。黑白、灰的封面没有可取的,返回 nil 画白的。`pixels` 同 `colors`。
    public static func accent(pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> Int? {
        guard width > 0, height > 0, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * (height - 1) + width * 4 else { return nil }
        // 色相分十二族,按鲜艳程度累加,取最重的一族求平均。
        var bins = [[Double]](repeating: [0, 0, 0, 0], count: 12)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let k = y * bytesPerRow + x * 4
                let rgb = (0..<3).map { Double(pixels[k + $0]) / 255 }
                let high = max(rgb[0], rgb[1], rgb[2]), low = min(rgb[0], rgb[1], rgb[2]), chroma = high - low
                guard chroma > 0.08 else { continue }
                let sector = high == rgb[0] ? (rgb[1] - rgb[2]) / chroma : high == rgb[1] ? 2 + (rgb[2] - rgb[0]) / chroma : 4 + (rgb[0] - rgb[1]) / chroma
                let bin = Int((sector * 2 + 12.5).rounded(.down)) % 12, weight = chroma * chroma
                for c in 0..<3 { bins[bin][c] += rgb[c] * weight }
                bins[bin][3] += weight
            }
        }
        let samples = Double(((width + 1) / 2) * ((height + 1) / 2))
        guard let best = bins.max(by: { $0[3] < $1[3] }), best[3] / samples > 0.002 else { return nil }
        let color = CoverAccentMath.brightenedAccent(r: best[0] / best[3], g: best[1] / best[3], b: best[2] / best[3], floor: 0.9)
        let bright = CoverAccentMath.accentForDarkBackdrop(r: color.r, g: color.g, b: color.b, lumaFloor: 0.6)
        return [bright.r, bright.g, bright.b].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }

    /// 同一个色相压暗、饱和度收进一个范围;本来就没什么颜色的保持灰。
    static func dark(red: Double, green: Double, blue: Double) -> Int {
        let high = max(red, green, blue), low = min(red, green, blue)
        let saturation = high > 0 ? (high - low) / high : 0
        let wanted = saturation < 0.12 ? saturation : min(max(saturation * 1.25, 0.25), 0.65)
        var value = min(max(high, 0.14), 0.42)
        // 去掉灰的部分再按想要的饱和度重配,色相不变。
        let hue = [red, green, blue].map { high > low ? ($0 - low) / (high - low) : 1 }
        func channels(_ v: Double) -> [Double] { hue.map { v * (1 - wanted * (1 - $0)) } }
        while value > 0.08, contrastWithWhite(channels(value)) < minimumContrast { value -= 0.02 }
        return channels(value).reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
    }

    static func contrastWithWhite(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05)
    }
}
