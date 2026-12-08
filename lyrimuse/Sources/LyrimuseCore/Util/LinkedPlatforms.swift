import CoreGraphics

/// 设置侧栏「关联平台」那一行里一个平台此刻的状态,决定弹开时圆标右下角那颗状态点的颜色、行尾提示亮不亮。
/// 按严重程度排序:`actionNeeded` 最重。见 14 章决策 317。
public enum LinkedPlatformState: Int, Comparable, Sendable, CaseIterable {
    /// 没连、没开:状态点灰,不挂提示。
    case notConnected = 0
    /// 连着、正常:状态点绿。
    case connected = 1
    /// 连着,但只是降级、会自己恢复(ListenBrainz 待重发积压满 30 分钟):状态点橙,行尾挂橙色提示。
    case degraded = 2
    /// 要用户动手(ListenBrainz 令牌被拒、Discord 拒绝连接):状态点红,行尾挂红色提示。
    case actionNeeded = 3

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// 行尾要不要挂提示。
    public var raisesAlert: Bool { self >= .degraded }

    /// `debug/state` 和测试用的名字。
    public var id: String {
        switch self {
        case .notConnected: return "not-connected"
        case .connected: return "connected"
        case .degraded: return "degraded"
        case .actionNeeded: return "action-needed"
        }
    }
}

/// 「关联平台」那一行的叠放圆标和行尾提示。平台的名单和顺序在 App 侧 `AccountDestination.linkedPlatforms`。
public enum LinkedPlatforms {
    /// 圆标直径,跟侧栏别的行的 20pt 图标一样大。
    public static let circleSize: CGFloat = 20
    /// 平时相邻两个圆标压住对方的比例(占直径)。
    public static let overlap: CGFloat = 0.3
    /// 弹开后相邻两个圆标之间的空隙。
    public static let expandedGap: CGFloat = 3

    /// 圆标之间的间距:平时是负的(互相压一点),弹开后是 `expandedGap`。
    public static func spacing(expanded: Bool) -> CGFloat {
        expanded ? expandedGap : -circleSize * overlap
    }

    /// `count` 个圆标排开的宽度。
    public static func stackWidth(count: Int, expanded: Bool) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * circleSize + CGFloat(count - 1) * spacing(expanded: expanded)
    }

    /// 图标位留的宽度:按弹开时算,弹开前后文字不挪位置。
    public static func iconSlotWidth(count: Int) -> CGFloat {
        max(circleSize, stackWidth(count: count, expanded: true))
    }

    /// 侧栏别的行(`Label`)的图标左边离行内容左边多远。
    public static let labelIconInset: CGFloat = 3
    /// 图标位右边到文字的距离。
    public static let textGap: CGFloat = 6

    /// 图标位左边离行内容左边多远:圆标在图标位里居中,平时最左边那个跟别的行的图标左对齐,弹开时往两边各散开一半
    /// (往左伸进行的留白里)。
    public static func slotLeading(count: Int) -> CGFloat {
        labelIconInset - (iconSlotWidth(count: count) - max(circleSize, stackWidth(count: count, expanded: false))) / 2
    }

    /// 文字左边离行内容左边多远。侧栏宽度按它算(`SettingsSidebarWidth`)。
    public static func textOffset(count: Int) -> CGFloat {
        slotLeading(count: count) + iconSlotWidth(count: count) + textGap
    }

    /// 行尾提示报哪一个平台(下标):挂提示的里取最严重的,一样严重取排在前面的;都不挂时 nil。
    public static func alertIndex(_ states: [LinkedPlatformState]) -> Int? {
        var best: Int?
        for (index, state) in states.enumerated() where state.raisesAlert {
            if let current = best, states[current] >= state { continue }
            best = index
        }
        return best
    }

    /// 悬停说明里一个平台那一句:「平台 · 账号 · 状态」,没有账号时省掉中间那段。
    public static func summary(name: String, account: String?, state: String) -> String {
        ([name] + [account, state].compactMap { $0?.isEmpty == false ? $0 : nil }).joined(separator: " · ")
    }
}
