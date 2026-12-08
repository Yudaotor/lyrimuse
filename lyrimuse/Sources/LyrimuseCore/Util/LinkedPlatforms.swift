import CoreGraphics

/// 设置侧栏「关联平台」那一行里一个平台此刻的状态,决定弹开时圆标右下角那颗状态点的颜色、行尾提示亮不亮。
/// 按严重程度排序:`actionNeeded` 最重。见 14 章决策 317。
public enum LinkedPlatformState: Int, Comparable, Sendable, CaseIterable {
    /// 没连、没开:状态点灰,不挂提示。
    case notConnected = 0
    /// 连着、正常:状态点绿。
    case connected = 1
    /// 连着,但只是降级、会自己恢复(ListenBrainz 待重发积压满 30 分钟),或者在悄悄多记(ListenBrainz 网站连着 Spotify、正从 Last.fm
    /// 导入,每首记两次):状态点橙,行尾挂橙色提示。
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

/// 「关联平台」那一行的叠放圆标、行尾提示和点了进哪一页。平台的名单和顺序在 App 侧 `AccountDestination.linkedPlatforms`。
/// 这一行没有自己的页面:点哪个圆标进哪个平台页,点别处进上次停留的那个(`rowTarget`)。见 14 章决策 317、318。
public enum LinkedPlatforms {
    /// 上次停在哪个平台页(存那一页的深链路径,如 `account/listenbrainz`)。只是这台机器上的界面状态:`settings:` 前缀不进配置导出。
    public static let lastPlatformKey = "settings:linkedPlatform"

    /// 点这一行圆标以外的地方、键盘选中这一行、深链 `settings/linked-platforms` 进哪个平台:正停在其中一个平台页时就是它,否则是上次停留的
    /// 那个,没有记录(或记的平台已不在名单里)时取名单第一个。名单为空时 nil。
    public static func rowTarget<P: Equatable>(current: P?, remembered: P?, platforms: [P]) -> P? {
        if let current, platforms.contains(current) { return current }
        if let remembered, platforms.contains(remembered) { return remembered }
        return platforms.first
    }

    /// 指针停在某个圆标上时它放大多少、别的圆标淡到多少。
    public static let hoverScale: CGFloat = 1.12
    public static let dimmedOpacity: Double = 0.45

    /// 第 `index` 个圆标此刻的缩放和不透明度:指针停在哪个圆标上(`hovered` 是它的下标),那个放大一点、其余淡一点,告诉用户点下去进的是谁;
    /// 指针不在圆标上时都原样。`selected`(正停在其中一个平台页)时别的圆标不淡:当前那个有选中环标着,另一个要一眼看清、直接点过去。
    public static func emphasis(index: Int, hovered: Int?, selected: Bool) -> (scale: CGFloat, opacity: Double) {
        guard let hovered else { return (1, 1) }
        if index == hovered { return (hoverScale, 1) }
        return (1, selected ? 1 : dimmedOpacity)
    }

    /// 圆标此刻散开没有:停在其中一个平台页(`selected`,这一行亮着)时一直散开、各亮状态点;否则指针在这一行上(`hovering`)时散开,
    /// 「减弱动态效果」开着时不因悬停散开。见 14 章决策 320。
    public static func expanded(selected: Bool, hovering: Bool, reduceMotion: Bool) -> Bool {
        selected || (hovering && !reduceMotion)
    }

    /// 停在某个平台页时,它的圆标外面那圈选中环:线宽和离圆标的缝。
    public static let selectionRingWidth: CGFloat = 1.5
    public static let selectionRingGap: CGFloat = 1.5

    /// 圆标直径,跟侧栏别的行的 20pt 图标一样大。
    public static let circleSize: CGFloat = 20
    /// 平时相邻两个圆标压住对方的比例(占直径)。
    public static let overlap: CGFloat = 0.3
    /// 弹开后相邻两个圆标之间的空隙。要容得下选中环(外沿离圆标 `selectionRingGap + selectionRingWidth`)加上相邻那个悬停放大后多出来的半径,
    /// 还留一点缝;再窄,环贴着相邻圆标、左边那个的状态点压到右边那个的环上。见 14 章决策 320。
    public static let expandedGap: CGFloat = 6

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

    /// 弹开时最左边那个圆标最多往左伸多远(伸进行的留白里):再多,它外面的选中环就碰到侧栏选中底色的左边。
    public static let maxLeftReach: CGFloat = 4.5

    /// 弹开时最左边那个圆标比平时往左挪多远:两边各散开一半,往左最多 `maxLeftReach`,其余往右。
    public static func leftReach(count: Int) -> CGFloat {
        min(maxLeftReach, (iconSlotWidth(count: count) - max(circleSize, stackWidth(count: count, expanded: false))) / 2)
    }

    /// 圆标离图标位左边多远:弹开时贴着左边,平时缩进 `leftReach`,最左边那个跟别的行的图标左对齐。
    public static func stackInset(count: Int, expanded: Bool) -> CGFloat {
        expanded ? 0 : leftReach(count: count)
    }

    /// 图标位左边离行内容左边多远:平时最左边那个圆标跟别的行的图标左对齐,弹开时往左伸 `leftReach`。
    public static func slotLeading(count: Int) -> CGFloat {
        labelIconInset - leftReach(count: count)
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

    /// ListenBrainz 那一格的状态:连着、正常时,网站上的音乐服务连接造成重复记录(`duplicateHints` 条,`ListenBrainzServices.hints`)
    /// 降成橙色;已经报红(令牌被拒)或报橙(积压)的照旧,没连的不报。见 14 章决策 321。
    public static func listenBrainzState(_ base: LinkedPlatformState, duplicateHints: Int) -> LinkedPlatformState {
        base == .connected && duplicateHints > 0 ? .degraded : base
    }

    /// 悬停说明里一个平台那一句:「平台 · 账号 · 状态」,没有账号时省掉中间那段。
    public static func summary(name: String, account: String?, state: String) -> String {
        ([name] + [account, state].compactMap { $0?.isEmpty == false ? $0 : nil }).joined(separator: " · ")
    }
}
