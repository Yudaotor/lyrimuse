import Foundation

/// 歌词预览逐字染色那一层还归不归它画。外层(整份预览)标出当前句,逐字染色那一层在自己的宿主里按自己的时钟逐帧画;
/// 外层的过渡没走完时,换走了的那一层还留在树里、照样画,唱满的一句一直是实色。这里记外层最近一次标的是哪一句、
/// 什么时候换的:不是当前句的那一层只在换句后的淡出时间里画,过了就不画。见 11 章决策 199。
public struct KaraokeLayerLease: Equatable {
    /// 换走之后还画多久:盖住退场淡出(预览换句过渡 0.35 秒)再留一点余量。
    public static let fadeOutGrace: TimeInterval = 0.6

    public private(set) var current: Int?
    private var changedAt: TimeInterval?

    public init() {}

    /// 外层标出当前句(nil = 没有当前句)。同一句再标不算换。
    public mutating func note(_ key: Int?, now: TimeInterval) {
        guard key != current else { return }
        current = key
        changedAt = now
    }

    /// `key` 那一层此刻该不该画。还没标过就画。
    public func allowsDrawing(_ key: Int, now: TimeInterval) -> Bool {
        if key == current { return true }
        guard let changedAt else { return true }
        return now - changedAt < Self.fadeOutGrace
    }
}
