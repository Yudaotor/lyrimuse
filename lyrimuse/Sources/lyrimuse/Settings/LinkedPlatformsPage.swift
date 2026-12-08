import LyrimuseCore
import SwiftUI

// 设置侧栏的「关联平台」:身份区 Last.fm 下面一行,图标位是 ListenBrainz、Discord 两个叠放的圆标,指针移进这一行时圆标弹开、
// 各亮一颗连接状态点;点进来是一页总览,每个平台一张卡片,再点进它原来那一页。平台名单在 `AccountDestination.linkedPlatforms`,
// 状态的严重程度和行尾提示取哪一个在 Core `LinkedPlatforms`。见 14 章决策 51、53、317。

/// 「关联平台」里一个平台此刻的样子。侧栏那一行的状态点、悬停说明、行尾提示和总览页的卡片都从这一份算。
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

    /// 总览页卡片行尾的状态:连着时只写「已连接」(账号已写在名字下面),别的照账号页页头。
    var cardStatus: DestinationStatus {
        if case .active = status { return .active(L10n.t("已连接")) }
        return status
    }

    /// 按 `AccountDestination.linkedPlatforms` 的顺序算每个平台。调用方要观察 ConfigStore、ListenBrainzSubmitStatusWatcher、
    /// DiscordPresenceController 和 AppSettings,结果才跟着变。
    @MainActor
    static func current(config: ConfigStore, lbInfo: ListenBrainzSubmitStatus.Info?, lbBacklog: Int) -> [LinkedPlatformSnapshot] {
        AccountDestination.linkedPlatforms.map { destination in
            let status = destinationStatus(for: destination, config: config, lastfmConnect: LastfmConnectController.shared,
                                           mirrorInfo: nil, lbInfo: lbInfo, lbBacklog: lbBacklog)
            return LinkedPlatformSnapshot(destination: destination, status: status, account: account(of: destination, config: config))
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
/// 叠在一起;文字「关联平台」。圆圈里只放平台标志,不放你的头像(决策 53)。List 里 tag 为 `.linkedPlatforms`,点了进总览页;停在
/// 各平台页时这一行照样亮着(`SettingsView.sidebarSelection`)。
///
/// 指针移进这一行时圆标带一点弹性地弹开,每个圆标右下角亮一颗状态点(绿 = 已连接、灰 = 未连接、红 = 要动手、橙 = 降级);系统开着
/// 「减弱动态效果」时不弹开。悬停说明逐个写平台、账号和状态。有平台出问题时行尾挂一枚提示,样式同 Last.fm 那一行的
/// `LastfmIdentityAlertBadge`,几个平台都有时取最严重的(`LinkedPlatforms.alertIndex`);判据同账号页页头(14 章决策 308、315)。
struct LinkedPlatformsRow: View {
    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var lbStatus = ListenBrainzSubmitStatusWatcher.shared
    @ObservedObject private var discord = DiscordPresenceController.shared
    // 手动切语言、开关 Discord「正在听」时这一行要重画。
    @ObservedObject private var languageSettings = AppSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    /// `debug/hover-note?q=` 点到了这一行(查询词在标题或悬停说明里):不看指针,当作指针停在这一行上。
    @State private var debugHovering = false

    /// 侧栏宽度按它算(SettingsSidebarWidth)。
    static var title: String { L10n.t("关联平台") }

    var body: some View {
        let platforms = LinkedPlatformSnapshot.current(config: config, lbInfo: lbStatus.info, lbBacklog: lbStatus.backlog)
        let alert = LinkedPlatforms.alertIndex(platforms.map(\.state)).map { platforms[$0] }
        let summary = platforms.map(\.summary).joined(separator: "\n")
        // 不用 Label:侧栏 List 给 Label 的图标留的是固定 20pt 的一格,更宽的图标往两边溢出、压到文字上。
        HStack(spacing: 0) {
            LinkedPlatformsStack(platforms: platforms, expanded: !reduceMotion && (hovering || debugHovering),
                                 animated: !reduceMotion)
                .padding(.leading, LinkedPlatforms.slotLeading(count: platforms.count))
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
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(summary)
        .accessibilityElement(children: .combine)
        .accessibilityValue(summary)
        .onAppear { debugHovering = Self.matchesDebugQuery(DebugDeepLinks.hoverNoteQuery, summary: summary) }
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
            debugHovering = Self.matchesDebugQuery(note.object as? String ?? "", summary: summary)
        }
    }

    private static func matchesDebugQuery(_ query: String, summary: String) -> Bool {
        !query.isEmpty && (title.contains(query) || summary.contains(query))
    }
}

/// 叠放的平台圆标。平时互相压一点(左边的压在右边上面,压住的地方留一圈缝),弹开时间距变成正的、每个圆标右下角亮状态点。
/// 宽度按弹开时留(`LinkedPlatforms.iconSlotWidth`),圆标在里面居中,弹开时往两边散开、后面的文字不挪。
struct LinkedPlatformsStack: View {
    let platforms: [LinkedPlatformSnapshot]
    let expanded: Bool
    var animated = true

    private static let size = LinkedPlatforms.circleSize
    /// 压住处那圈缝的宽度。
    private static let ring: CGFloat = 1.5
    private static let dot: CGFloat = 7

    var body: some View {
        let spacing = LinkedPlatforms.spacing(expanded: expanded)
        HStack(spacing: spacing) {
            ForEach(Array(platforms.enumerated()), id: \.element.id) { index, platform in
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
                    .zIndex(Double(platforms.count - index))
            }
        }
        .frame(width: LinkedPlatforms.iconSlotWidth(count: platforms.count), height: Self.size)
        .animation(animated ? .spring(response: 0.34, dampingFraction: 0.58) : nil, value: expanded)
        .accessibilityHidden(true)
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

// MARK: - 总览页

/// 「关联平台」总览页:每个平台一行,图标、名字、账号(没连上写「未连接」)、状态和「›」,点了进那个平台原来的那一页。
/// 行和分隔线跟实验室总览页同一套(`LabsEntryRow`、`LabsEntryDivider`)。
struct LinkedPlatformsPage: View {
    let open: (AccountDestination) -> Void

    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var lbStatus = ListenBrainzSubmitStatusWatcher.shared
    @ObservedObject private var discord = DiscordPresenceController.shared
    @ObservedObject private var appSettings = AppSettings.shared

    var body: some View {
        let platforms = LinkedPlatformSnapshot.current(config: config, lbInfo: lbStatus.info, lbBacklog: lbStatus.backlog)
        SettingsPage(title: LinkedPlatformsRow.title) {
            SettingsCard {
                ForEach(Array(platforms.enumerated()), id: \.element.id) { index, platform in
                    if index > 0 { LabsEntryDivider() }
                    LabsEntryRow(title: platform.destination.title, intro: platform.account ?? platform.stateText,
                                 action: { open(platform.destination) }) {
                        LinkedPlatformBadge(destination: platform.destination, size: LabsEntryDivider.iconSize)
                    } status: {
                        platform.cardStatus.label
                    }
                }
            }
            .background { LastfmGlassGlow() }
        }
        // 语言切换时整页重建,同实验室总览页。
        .id(L10n.current)
    }
}
