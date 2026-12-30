import Foundation

/// 菜单栏胶囊一侧放什么。rawValue 写进 UserDefaults 和交给扩展的内容,不改名。
public enum LiveActivityPillContent: String, CaseIterable, Codable, Hashable, Sendable {
    case cover
    case wave
    case lyrics
    case lyricsAndSecondary
    case titleAndArtist
    case remaining
    case elapsed
    case none

    /// 一侧排的是字,宽度由滑杆管。时间固定宽。
    public var hasText: Bool { hasLyrics || self == .titleAndArtist }
    public var hasLyrics: Bool { self == .lyrics || self == .lyricsAndSecondary }
    public var isTime: Bool { self == .remaining || self == .elapsed }
}

/// 胶囊左右两侧各放什么。只造得出有意义的组合:两侧不重样(两侧都是歌词除外,那是「加宽」,右边接着左边),
/// 不会两侧都空。跟 `LiveActivityStyle.swift` 一样由主程序、扩展和桥各编一遍,只能依赖 Foundation。
public struct LiveActivityPillSides: Hashable, Sendable {
    public enum Side: CaseIterable, Sendable { case leading, trailing }

    public let leading: LiveActivityPillContent
    public let trailing: LiveActivityPillContent

    public init?(_ leading: LiveActivityPillContent, _ trailing: LiveActivityPillContent) {
        guard !Self.clashes(leading, trailing) else { return nil }
        self.leading = leading
        self.trailing = trailing
    }

    /// 三种样式各自对应的组合。
    public init(style: LiveActivityPillStyle) {
        switch style {
        case .coverAndLyrics: (leading, trailing) = (.cover, .lyrics)
        case .lyricsAndSecondary: (leading, trailing) = (.cover, .lyricsAndSecondary)
        case .wide: (leading, trailing) = (.lyrics, .lyrics)
        }
    }

    /// 存下来的名字:样式的 rawValue,或「左-右」。读不懂的、没意义的组合都是 nil。
    public init?(name: String) {
        if let style = LiveActivityPillStyle(rawValue: name) {
            self.init(style: style)
            return
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map { LiveActivityPillContent(rawValue: String($0)) }
        guard parts.count == 2, let leading = parts[0], let trailing = parts[1] else { return nil }
        self.init(leading, trailing)
    }

    public var name: String { style?.rawValue ?? "\(leading.rawValue)-\(trailing.rawValue)" }

    /// 对应三种样式里的哪一种;nil 是自选的组合,走 `LiveActivityPillSlots.swift` 的画法。
    public var style: LiveActivityPillStyle? { LiveActivityPillStyle.allCases.first { Self(style: $0) == self } }

    /// 歌词怎么分行、按多宽拆段,照哪种样式来。没有歌词的组合照出厂那种:内容里一直带着歌词,旧扩展靠它画。
    public var textStyle: LiveActivityPillStyle { style ?? (contains(.lyricsAndSecondary) ? .lyricsAndSecondary : .coverAndLyrics) }

    public var contents: [LiveActivityPillContent] { [leading, trailing] }
    public func contains(_ content: LiveActivityPillContent) -> Bool { leading == content || trailing == content }
    public var hasText: Bool { contents.contains(where: \.hasText) }
    public var hasLyrics: Bool { contents.contains(where: \.hasLyrics) }
    public var hasTime: Bool { contents.contains(where: \.isTime) }

    public subscript(side: Side) -> LiveActivityPillContent { side == .leading ? leading : trailing }

    /// 一侧换成 `content`。跟另一侧重样时把另一侧换掉:先换成这一侧原来的,还不行就换成封面、音浪。
    public func setting(_ side: Side, to content: LiveActivityPillContent) -> LiveActivityPillSides {
        func made(_ other: LiveActivityPillContent) -> LiveActivityPillSides? {
            side == .leading ? .init(content, other) : .init(other, content)
        }
        let other = side == .leading ? trailing : leading
        return made(other) ?? made(self[side]) ?? made(.cover) ?? made(.wave) ?? self
    }

    /// 另一侧已经不显示时,这一侧不能再选不显示。
    public func canChoose(_ content: LiveActivityPillContent, on side: Side) -> Bool {
        content != .none || self[side == .leading ? .trailing : .leading] != .none
    }

    private static func clashes(_ a: LiveActivityPillContent, _ b: LiveActivityPillContent) -> Bool {
        a.hasLyrics && b.hasLyrics ? a != .lyrics || b != .lyrics : a == b
    }
}

/// 设置里一点就填好两侧的几种。
public enum LiveActivityPillPreset: String, CaseIterable, Hashable, Sendable {
    case native
    case coverAndLyrics
    case waveAndLyrics
    case lyricsAndSecondary
    case wide

    public var sides: LiveActivityPillSides {
        switch self {
        case .native: return .init(.cover, .wave)!
        case .coverAndLyrics: return .init(style: .coverAndLyrics)
        case .waveAndLyrics: return .init(.wave, .lyrics)!
        case .lyricsAndSecondary: return .init(style: .lyricsAndSecondary)
        case .wide: return .init(style: .wide)
        }
    }
}

extension LiveActivityPillMetrics {
    /// 歌名和歌手比一句歌词短,默认窄一些。
    static let titleTextWidth = 88

    public static func defaultTextWidth(_ sides: LiveActivityPillSides) -> Int {
        sides.hasText && !sides.hasLyrics ? titleTextWidth : defaultTextWidth
    }

    public static func minTextWidth(_ sides: LiveActivityPillSides) -> Int { minTextWidth(sides.textStyle) }

    public static func clamped(_ width: Int, sides: LiveActivityPillSides) -> Int { clamped(width, style: sides.textStyle) }

    /// 音浪几根条、条宽、缝宽、高。条宽和缝宽在字体里按字号的比例写死(`LiveActivity/make-wave-fonts.py`),两处一起改。
    public static let waveBars = 6
    public static let waveBarWidth = 1.875
    public static let waveGap = 1.25
    public static let waveHeight = 16.0
    public static var waveWidth: Double { Double(waveBars) * waveBarWidth + Double(waveBars - 1) * waveGap }
    public static let coverSide = 22.0

    /// 时间排多宽:按这首歌最长会到几位数定,放着放着不会变宽。`duration` 是秒。
    public static func timeWidth(duration: Double) -> Double {
        duration >= 3600 ? 56 : duration >= 600 ? 44 : 38
    }

    /// 自选组合里一侧的内容两边各留多宽,外侧要让开胶囊的圆头。
    public static func insets(_ content: LiveActivityPillContent, _ side: LiveActivityPillSides.Side) -> (leading: Double, trailing: Double) {
        let isLeading = side == .leading
        switch content {
        case .none: return (0, 0)
        case .cover: return isLeading ? (6, 0) : (2, 5)
        case .wave: return isLeading ? (9, 3) : (4, 7)
        case .lyrics, .lyricsAndSecondary, .titleAndArtist: return isLeading ? (9, 3) : (4, 8)
        case .remaining, .elapsed: return isLeading ? (9, 2) : (2, 8)
        }
    }

    /// 系统把整枚画在菜单栏上时占多宽,同 `barWidth(_:style:)`。
    public static func barWidth(_ textWidth: Int, sides: LiveActivityPillSides) -> Int {
        if let style = sides.style { return barWidth(textWidth, style: style) }
        let widths = LiveActivityPillSides.Side.allCases.map { side -> Double in
            let content = sides[side], inset = insets(content, side)
            let inner: Double
            switch content {
            case .none: inner = 0
            case .cover: inner = coverSide
            case .wave: inner = waveWidth
            case .lyrics, .lyricsAndSecondary, .titleAndArtist: inner = Double(textWidth)
            case .remaining, .elapsed: inner = timeWidth(duration: 0)
            }
            return inner + inset.leading + inset.trailing
        }
        return Int((widths.reduce(0, +) * 0.8 + 15.3).rounded())
    }
}
