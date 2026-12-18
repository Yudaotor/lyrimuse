import Foundation

/// 彩蛋链接 `lyrimuse://confetti` 放不放这一把碎屑:灵动岛在屏才放,放过之后 `minInterval` 秒内再来的不认。
/// 灵动岛不在屏时什么都不做,也不占这 3 秒(打开灵动岛后马上再来一次就能撒)。见 14 章决策 346。
public struct NotchConfettiGate: Equatable, Sendable {
    public static let minInterval: TimeInterval = 3

    private var lastFired: TimeInterval?

    public init() {}

    /// `time` 是单调时钟的秒数;`surfaceVisible`:有灵动岛实例此刻在屏(开着、没缩进刘海、没被挡)。放就返回 true。
    public mutating func accept(at time: TimeInterval, surfaceVisible: Bool) -> Bool {
        guard surfaceVisible else { return false }
        if let lastFired, time - lastFired < Self.minInterval { return false }
        lastFired = time
        return true
    }
}
