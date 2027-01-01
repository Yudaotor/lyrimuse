/// 透明度作用于整个背景。标准玻璃还能单独调节原生材质的混合量和压暗层。
public struct LyricsGlassTuning: Equatable, Hashable, Sendable {
    public static let blurRange: ClosedRange<Double> = 0...100
    public static let dimRange: ClosedRange<Double> = 0...70
    public static let transparencyRange: ClosedRange<Double> = 0...100

    public let blur: Double
    public let dim: Double
    public let transparency: Double
    public var liveRefresh: Bool

    public init(blur: Double = 100, dim: Double = 0, transparency: Double = 0, liveRefresh: Bool = true) {
        self.blur = blur.isFinite ? min(max(blur.rounded(), 0), Self.blurRange.upperBound) : 100
        self.dim = dim.isFinite ? min(max(dim.rounded(), 0), Self.dimRange.upperBound) : 0
        self.transparency = transparency.isFinite ? min(max(transparency.rounded(), 0), Self.transparencyRange.upperBound) : 0
        self.liveRefresh = liveRefresh
    }

    public init(stored: [String: Double]?) {
        self.init(blur: stored?["blur"] ?? 100, dim: stored?["dim"] ?? 0,
                  transparency: stored?["transparency"] ?? 0, liveRefresh: stored?["liveRefresh"] != 0)
    }

    public func adjusting(blur: Double? = nil, dim: Double? = nil, transparency: Double? = nil) -> Self {
        Self(blur: blur ?? self.blur, dim: dim ?? self.dim, transparency: transparency ?? self.transparency,
             liveRefresh: liveRefresh)
    }

    public var opacity: Double { (100 - transparency) / 100 }

    public var stored: [String: Double] {
        ["blur": blur, "dim": dim, "transparency": transparency, "liveRefresh": liveRefresh ? 1 : 0]
    }
}
