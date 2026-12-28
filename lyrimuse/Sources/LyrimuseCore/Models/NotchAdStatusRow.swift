import SwiftUI

/// 灵动岛没展开时广告那一行按卡片宽度收几档,从宽到窄:先不写第几条,再不写「广告中」(左耳的喇叭已经说了),再把「还剩 0:21」
/// 收成「0:21」,最后才把「跳过广告」收成图标。剩余时间每一档都写全。见 05 章决策 233。
public enum NotchAdStatusDensity: CaseIterable, Sendable {
    case full, withoutSlot, remainingOnly, clockOnly, skipIcon

    /// 用得上的几档。拿不到剩余时间时「广告中」是唯一的状态文字,一直写着。
    public static func ladder(hasRemaining: Bool) -> [NotchAdStatusDensity] {
        hasRemaining ? allCases : [.full, .withoutSlot, .skipIcon]
    }

    public func showsTitle(hasRemaining: Bool) -> Bool { !hasRemaining || self == .full || self == .withoutSlot }
    public var showsSlot: Bool { self == .full }
    /// 剩余时间带不带「还剩」两个字。
    public var showsRemainingWord: Bool { self != .clockOnly }
    public var skipIsIcon: Bool { self == .skipIcon }
}

/// 上面那一行:状态文字靠左,「跳过广告」靠右,挑放得进的最宽一档。
public struct NotchAdStatusRow<Status: View, Skip: View>: View {
    /// 文字和「跳过广告」之间至少留多少。
    public static var gap: CGFloat { 10 }
    let hasRemaining: Bool
    let canSkip: Bool
    let status: (NotchAdStatusDensity) -> Status
    let skip: (NotchAdStatusDensity) -> Skip

    public init(hasRemaining: Bool, canSkip: Bool, @ViewBuilder status: @escaping (NotchAdStatusDensity) -> Status,
                @ViewBuilder skip: @escaping (NotchAdStatusDensity) -> Skip) {
        self.hasRemaining = hasRemaining
        self.canSkip = canSkip
        self.status = status
        self.skip = skip
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(NotchAdStatusDensity.ladder(hasRemaining: hasRemaining), id: \.self) { density in
                HStack(spacing: 0) {
                    status(density)
                    Spacer(minLength: canSkip ? Self.gap : 0)
                    if canSkip { skip(density) }
                }
            }
        }
    }
}
