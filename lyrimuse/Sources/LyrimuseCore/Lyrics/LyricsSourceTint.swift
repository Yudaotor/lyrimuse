import Foundation

/// 来源名配色里要随深浅外观换的那几个(别的来源用系统色,自己会换)。取色用 HSB,画的那一侧换成 `NSColor`。
public enum LyricsSourceTint {
    public struct HSB: Equatable, Sendable {
        public let hue: Double
        public let saturation: Double
        public let brightness: Double
    }

    /// Megalobiz:浅色靛青,深色换同一色相里更亮更淡的,深色底上对比过 3:1(18 章决策 90)。
    public static func megalobiz(dark: Bool) -> HSB {
        dark ? HSB(hue: 0.68, saturation: 0.48, brightness: 1.0) : HSB(hue: 0.68, saturation: 0.65, brightness: 0.85)
    }
}
