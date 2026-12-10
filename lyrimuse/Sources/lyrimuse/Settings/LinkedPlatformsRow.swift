import LyrimuseCore
import SwiftUI

// 设置侧栏的「关联平台」:身份区 Last.fm 下面一行,图标位是 ListenBrainz、Discord 两个叠放的圆标,指针移进这一行、或停在其中一个
// 平台页时圆标弹开、各亮一颗连接状态点。这一行没有自己的页面:点哪个圆标进哪个平台原来那一页,点别处进上次停留的那个。平台名单在
// `AccountDestination.linkedPlatforms`,状态的严重程度、行尾提示取哪一个、点别处进哪一页在 Core `LinkedPlatforms`。
// 见 14 章决策 51、53、317、318、320。

/// 「关联平台」里一个平台此刻的样子。侧栏那一行的状态点、悬停说明和行尾提示都从这一份算。
struct LinkedPlatformSnapshot: Identifiable {
    let destination: AccountDestination
    /// 跟账号页页头、实验室卡片同一套判据(`destinationStatus`)。
    let status: DestinationStatus
    /// 「@用户名」;没连上、或连着但不知道用户名时 nil。
    let account: String?

    var id: AccountDestination { destination }

    var state: LinkedPlatformState {
        switch status {
        case .error: return .actionNeeded
        case .warning, .missingCreds: return .degraded
        case .active: return .connected
        case .notConfigured, .disabled: return .notConnected
        }
    }

    /// 状态那几个字:正常是「已连接」,没连是「未连接」,出了问题说是什么问题。
    var stateText: String {
        switch status {
        case .error(let text), .warning(let text), .missingCreds(let text): return text
        case .active: return L10n.t("已连接")
        case .notConfigured, .disabled: return L10n.t("未连接")
        }
    }

    /// 悬停说明里的一句:「ListenBrainz · @用户名 · 已连接」「Discord · 未连接」。
    var summary: String { LinkedPlatforms.summary(name: destination.title, account: account, state: stateText) }

    /// 按 `AccountDestination.linkedPlatforms` 的顺序算每个平台。调用方要观察 ConfigStore、ListenBrainzSubmitStatusWatcher、
    /// ListenBrainzServicesMonitor、FeatureSettingsStore、DiscordPresenceController 和 AppSettings,结果才跟着变。
    /// `lbHints` 是 ListenBrainz 页「规则」段那几条重复记录提示:连着、别的都正常时 ListenBrainz 报橙,状态那几个字写是哪一种
    /// (`LinkedPlatforms.listenBrainzState`)。账号页页头不看它,同 Last.fm 的 Spotify 重复只进侧栏、不改页头。`lbSync` 是 Last.fm →
    /// ListenBrainz 自动同步停下来的原因,同样只在连着、别的都正常时报橙,排在重复记录提示后面(12 章决策 161)。
    @MainActor
    static func current(config: ConfigStore, lbInfo: ListenBrainzSubmitStatus.Info?, lbBacklog: Int, lbSubmitting: Bool,
                        lbHints: [ListenBrainzServices.Hint], lbSync: ListenSyncAutoProblem? = nil) -> [LinkedPlatformSnapshot] {
        AccountDestination.linkedPlatforms.map { destination in
            let status = destinationStatus(for: destination, config: config, lastfmConnect: LastfmConnectController.shared,
                                           mirrorInfo: nil, lbInfo: lbInfo, lbBacklog: lbBacklog, lbSubmitting: lbSubmitting)
            let snapshot = LinkedPlatformSnapshot(destination: destination, status: status, account: account(of: destination, config: config))
            guard destination == .listenBrainz else { return snapshot }
            if LinkedPlatforms.listenBrainzState(snapshot.state, duplicateHints: lbHints.count) != snapshot.state {
                return LinkedPlatformSnapshot(destination: destination, status: .warning(lbHints.map(\.sidebarText).joined(separator: " · ")),
                                              account: snapshot.account)
            }
            guard let lbSync, snapshot.state == .connected else { return snapshot }
            return LinkedPlatformSnapshot(destination: destination, status: .warning(lbSync.sidebarText), account: snapshot.account)
        }
    }

    @MainActor
    private static func account(of destination: AccountDestination, config: ConfigStore) -> String? {
        switch destination {
        case .listenBrainz:
            return config.isListenBrainzReadable ? "@" + config.listenbrainzUser : nil
        case .discord:
            guard AppSettings.shared.discordPresenceEnabled,
                  case .connected(let user?) = DiscordPresenceController.shared.status else { return nil }
            return "@" + user.username
        case .lastfm, .stateRelay, .bark:
            return nil
        }
    }
}

extension LinkedPlatformState {
    /// 弹开时圆标右下角那颗状态点的颜色。
    var dotColor: Color {
        switch self {
        case .notConnected: return Color(nsColor: .systemGray)
        case .connected: return .green
        case .degraded: return .orange
        case .actionNeeded: return .red
        }
    }
}

// MARK: - 侧栏那一行

/// 身份区 Last.fm 下面那一行,仿系统设置 Apple 账户下面的「家人」:图标位是 `AccountDestination.linkedPlatforms` 的圆形平台标志,
/// 叠在一起;文字「关联平台」。圆圈里只放平台标志,不放你的头像(决策 53)。点哪个圆标进哪个平台页;点圆标以外的地方进
/// `rowTarget`(上次停留的平台页,`AccountDestination.linkedPlatformTarget`)。List 里 tag 也是 `rowTarget` 那一页,停在平台页时
/// 这一行照样亮着,圆标一直弹开,当前那个平台的圆标外面多一圈选中环(`current`)。
///
/// 指针移进这一行时圆标带一点弹性地弹开,每个圆标右下角亮一颗状态点(绿 = 已连接、灰 = 未连接、红 = 要动手、橙 = 降级);指针停在
/// 某个圆标上时它放大一点、另一个淡下去(停在平台页时不淡),点下去进的就是它。系统开着「减弱动态效果」时悬停不弹开,停在平台页时
/// 照样弹开、不带动画(`LinkedPlatforms.expanded`)。悬停说明逐个写平台、账号和状态。
/// 有平台出问题时行尾挂一枚提示,样式同 Last.fm 那一行的 `LastfmIdentityAlertBadge`,几个平台都有时取最严重的
/// (`LinkedPlatforms.alertIndex`);判据同账号页页头(14 章决策 308、315)。
///
/// 圆标是叠在整行按钮上面的几颗按钮(`.overlay`),不嵌在整行按钮的 label 里;整行按钮在图标位只留一块空位。旁白把整行合成一个
/// 元素:默认动作进 `rowTarget`,另有每个平台一个「打开 …」动作(挂在 `.combine` 上,挂在 `.contain` 上 macOS 会丢)。
struct LinkedPlatformsRow: View {
    /// 正停在哪个平台页;停在别的页时 nil。
    let current: AccountDestination?
    /// 点圆标以外的地方、旁白默认动作进哪个平台页。
    let rowTarget: AccountDestination
    let open: (AccountDestination) -> Void

    init(current: AccountDestination?, rowTarget: AccountDestination, open: @escaping (AccountDestination) -> Void) {
        self.current = current
        self.rowTarget = rowTarget
        self.open = open
        _spreadForPage = State(initialValue: current != nil)
    }

    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var lbStatus = ListenBrainzSubmitStatusWatcher.shared
    @ObservedObject private var lbServices = ListenBrainzServicesMonitor.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var discord = DiscordPresenceController.shared
    @ObservedObject private var lbSync = ListenSyncService.lastfmToListenBrainz
    // 手动切语言、开关 Discord「正在听」时这一行要重画。
    @ObservedObject private var languageSettings = AppSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    /// 指针停在哪个圆标上。
    @State private var hoveredPlatform: AccountDestination?
    /// `debug/hover-note?q=` 点到了这一行(查询词在标题或悬停说明里):不看指针,当作指针停在这一行上。
    @State private var debugHovering = false
    /// `debug/hover-note?q=` 的查询词只落在一个平台那一句里时:当作指针停在那个圆标上。
    @State private var debugHoveredPlatform: AccountDestination?
    /// 停在平台页、圆标该散开:跟着 `current` 走,但在 `onChange` 里用 `withAnimation` 改。侧栏 List 把这一行设成选中的那次更新里
    /// `.animation(_:value:)` 不起作用,直接拿 `current != nil` 算散开,进平台页时会一下跳开(出平台页倒有动画)。见 14 章决策 320。
    @State private var spreadForPage: Bool

    /// 侧栏宽度按它算(SettingsSidebarWidth)。
    static var title: String { L10n.t("关联平台") }

    var body: some View {
        let platforms = LinkedPlatformSnapshot.current(config: config, lbInfo: lbStatus.info, lbBacklog: lbStatus.backlog,
                                                       lbSubmitting: features.listenBrainzSubmit, lbHints: lbServices.hints,
                                                       lbSync: ListenSyncService.lastfmToListenBrainzAutoProblem)
        let alert = LinkedPlatforms.alertIndex(platforms.map(\.state)).map { platforms[$0] }
        let summary = platforms.map(\.summary).joined(separator: "\n")
        let slotWidth = LinkedPlatforms.iconSlotWidth(count: platforms.count)
        let slotLeading = LinkedPlatforms.slotLeading(count: platforms.count)
        // 不用 Label:侧栏 List 给 Label 的图标留的是固定 20pt 的一格,更宽的图标往两边溢出、压到文字上。
        Button { open(rowTarget) } label: {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: slotWidth, height: LinkedPlatforms.circleSize)
                    .padding(.leading, slotLeading)
                    .padding(.trailing, LinkedPlatforms.textGap)
                Text(Self.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let alert {
                    LinkedPlatformAlertBadge(platform: alert)
                        .padding(.leading, 6)
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            LinkedPlatformsStack(platforms: platforms,
                                 expanded: LinkedPlatforms.expanded(selected: spreadForPage, hovering: hovering || debugHovering,
                                                                    reduceMotion: reduceMotion),
                                 animated: !reduceMotion, current: current,
                                 hovered: hoveredPlatform ?? debugHoveredPlatform, open: open) { destination, inside in
                if inside {
                    hoveredPlatform = destination
                } else if hoveredPlatform == destination {
                    hoveredPlatform = nil
                }
            }
            .padding(.leading, slotLeading)
        }
        .onHover { inside in
            hovering = inside
            if !inside { hoveredPlatform = nil }
        }
        .onChange(of: current != nil) { _, selected in
            withAnimation(reduceMotion ? nil : LinkedPlatformsStack.spreadAnimation) { spreadForPage = selected }
        }
        .help(summary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(summary)
        .accessibilityAction { open(rowTarget) }
        .modifier(LinkedPlatformAccessibilityActions(platforms: AccountDestination.linkedPlatforms, open: open))
        .onAppear { applyDebugQuery(DebugDeepLinks.hoverNoteQuery, platforms: platforms, summary: summary) }
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
            applyDebugQuery(note.object as? String ?? "", platforms: platforms, summary: summary)
        }
    }

    private func applyDebugQuery(_ query: String, platforms: [LinkedPlatformSnapshot], summary: String) {
        debugHovering = !query.isEmpty && (Self.title.contains(query) || summary.contains(query))
        let hits = query.isEmpty ? [] : platforms.filter { $0.summary.contains(query) }
        debugHoveredPlatform = hits.count == 1 ? hits[0].destination : nil
    }
}

/// 旁白里「关联平台」那一行每个平台一个「打开 ListenBrainz」「打开 Discord」动作。
private struct LinkedPlatformAccessibilityActions: ViewModifier {
    let platforms: [AccountDestination]
    let open: (AccountDestination) -> Void

    func body(content: Content) -> some View {
        platforms.reduce(AnyView(content)) { view, destination in
            AnyView(view.accessibilityAction(named: Text(String(format: L10n.t("打开 %@"), destination.title))) {
                open(destination)
            })
        }
    }
}

/// 叠放的平台圆标,每个圆标是一颗按钮,点了进那个平台页。平时互相压一点(左边的压在右边上面,压住的地方留一圈缝),弹开时间距变成
/// 正的、每个圆标右下角亮状态点。宽度按弹开时留(`LinkedPlatforms.iconSlotWidth`),弹开时往两边散开(往左最多 `maxLeftReach`,
/// `stackInset`)、后面的文字不挪。
/// 指针停在某个圆标上时它放大一点、别的淡下去(`LinkedPlatforms.emphasis`,有 `current` 时不淡);`current` 那个外面多一圈选中环,
/// 行选中铺着强调色底时换成白色。叠放和弹开之间(含进出平台页)走同一个弹簧动画,`animated` 为 false 时直接切换。
struct LinkedPlatformsStack: View {
    let platforms: [LinkedPlatformSnapshot]
    let expanded: Bool
    var animated = true
    var current: AccountDestination?
    var hovered: AccountDestination?
    var open: ((AccountDestination) -> Void)?
    var onHover: ((AccountDestination, Bool) -> Void)?

    @Environment(\.backgroundProminence) private var backgroundProminence

    /// 叠放和弹开之间的弹簧:悬停、进出平台页都用它。
    static let spreadAnimation = Animation.spring(response: 0.34, dampingFraction: 0.58)

    private static let size = LinkedPlatforms.circleSize
    /// 压住处那圈缝的宽度。
    private static let ring: CGFloat = 1.5
    private static let dot: CGFloat = 7

    var body: some View {
        let spacing = LinkedPlatforms.spacing(expanded: expanded)
        let hoveredIndex = hovered.flatMap { target in platforms.firstIndex { $0.destination == target } }
        HStack(spacing: spacing) {
            ForEach(Array(platforms.enumerated()), id: \.element.id) { index, platform in
                let emphasis = LinkedPlatforms.emphasis(index: index, hovered: hoveredIndex, selected: current != nil)
                // 选中环挂在放大之外:跟着放大会伸出侧栏选中底色的左边。
                Button { open?(platform.destination) } label: {
                    circle(platform, index: index, spacing: spacing)
                        .scaleEffect(emphasis.scale)
                        .overlay {
                            if platform.destination == current {
                                Circle()
                                    .strokeBorder(backgroundProminence == .increased ? Color.white : Color.accentColor,
                                                  lineWidth: LinkedPlatforms.selectionRingWidth)
                                    .padding(-(LinkedPlatforms.selectionRingGap + LinkedPlatforms.selectionRingWidth))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(emphasis.opacity)
                .onHover { onHover?(platform.destination, $0) }
                .help(platform.summary)
                .zIndex(Double(platforms.count - index))
            }
        }
        .padding(.leading, LinkedPlatforms.stackInset(count: platforms.count, expanded: expanded))
        .frame(width: LinkedPlatforms.iconSlotWidth(count: platforms.count), height: Self.size, alignment: .leading)
        .animation(animated ? Self.spreadAnimation : nil, value: expanded)
        .animation(animated ? .easeOut(duration: 0.12) : nil, value: hoveredIndex)
        .accessibilityHidden(true)
    }

    private func circle(_ platform: LinkedPlatformSnapshot, index: Int, spacing: CGFloat) -> some View {
        LinkedPlatformBadge(destination: platform.destination, size: Self.size)
            .mask { cutout(left: index > 0 ? Self.size + spacing : nil) }
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(platform.state.dotColor)
                    .frame(width: Self.dot, height: Self.dot)
                    .offset(x: 1, y: 1)
                    .scaleEffect(expanded ? 1 : 0.2)
                    .opacity(expanded ? 1 : 0)
            }
    }

    /// 遮罩:整块留下,挖掉左边那个圆标(外扩一圈缝)和弹开时状态点外面那一圈。`left` 是左边那个圆标的圆心往左多远,最左边那个为 nil。
    /// 挖洞而不是描一圈底色:侧栏是半透明材质,选中时又是强调色,描哪种颜色都对不上。
    private func cutout(left: CGFloat?) -> some View {
        let size = Self.size, ring = Self.ring, dot = Self.dot
        return Rectangle()
            .overlay {
                ZStack {
                    if let left {
                        Circle()
                            .frame(width: size + ring * 2, height: size + ring * 2)
                            .offset(x: -left)
                    }
                    Circle()
                        .frame(width: dot + ring * 2, height: dot + ring * 2)
                        .offset(x: (size - dot) / 2 + 1, y: (size - dot) / 2 + 1)
                        .scaleEffect(expanded ? 1 : 0.01, anchor: .bottomTrailing)
                }
                .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

/// 一个平台的圆形标志。ListenBrainz 的品牌图是透明底的六边形,垫一块白底再缩进去一点,看起来跟 Discord 一样是一枚圆;白底在浅色
/// 侧栏上描一圈很淡的边。
struct LinkedPlatformBadge: View {
    let destination: AccountDestination
    let size: CGFloat

    var body: some View {
        Group {
            if destination == .listenBrainz {
                ZStack {
                    Circle().fill(.white)
                    accountIconBadge(destination, size: size * 0.78, cornerRadius: 0)
                    Circle().strokeBorder(.black.opacity(0.1), lineWidth: 0.5)
                }
            } else {
                accountIconBadge(destination, size: size, cornerRadius: 0)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// 「关联平台」那一行行尾的提示:跟 `LastfmIdentityAlertBadge` 一样的圆和白色感叹号,红 = 要动手、橙 = 降级。悬停说明和旁白说是哪个平台、
/// 什么问题。
struct LinkedPlatformAlertBadge: View {
    let platform: LinkedPlatformSnapshot

    var body: some View {
        let message = LinkedPlatforms.summary(name: platform.destination.title, account: nil, state: platform.stateText)
        Image(systemName: "exclamationmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: SidebarCountBadge.diameter, height: SidebarCountBadge.diameter)
            .background(Circle().fill(platform.state.dotColor))
            .help(message)
            .accessibilityLabel(message)
    }
}
