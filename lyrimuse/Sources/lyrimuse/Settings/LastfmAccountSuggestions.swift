import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 此刻的「Last.fm 账号建议」:侧栏那一行出不出现、计数几条,建议页列哪几条。连接流程、授权状态、Spotify 连接、账号一变
/// 就重算;排序与判据在 Core `LastfmAccountSuggestion.current`。只发布这一份列表,侧栏不必为它去订阅那几个来源。
@MainActor
final class LastfmSuggestionsStore: ObservableObject {
    static let shared = LastfmSuggestionsStore()

    @Published private(set) var items: [LastfmAccountSuggestion] = []

    private var observer: AnyCancellable?

    private init() {
        // 这几个都在改之前发,延一拍再读。
        observer = Publishers.Merge4(
            LastfmMirrorStatusWatcher.shared.$info.map { _ in () },
            LastfmConnectController.shared.$state.map { _ in () },
            LastfmSpotifyLinkMonitor.shared.$hint.map { _ in () },
            ConfigStore.shared.objectWillChange.map { _ in () }
        )
        .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        var connectFailure: String?
        if case .failed(let message) = LastfmConnectController.shared.state { connectFailure = message }
        let next = LastfmAccountSuggestion.current(
            connectFailure: connectFailure,
            connected: !ConfigStore.shared.lastfmScrobbleSessionKey.isEmpty,
            authRevoked: LastfmMirrorStatusWatcher.shared.info.map { !$0.keyRejected } ?? false,
            keyRejected: LastfmMirrorStatusWatcher.shared.info?.keyRejected == true,
            spotify: LastfmSpotifyLinkMonitor.shared.hint,
            ownKeyNeedsRelogin: LastfmMirrorStatusWatcher.shared.info?.ownKeyNeedsRelogin == true,
            builtinKeyRejected: LastfmMirrorStatusWatcher.shared.info?.builtinKeyRejected == true)
        if next != items { items = next }
    }
}

/// 此刻侧栏身份区 Last.fm 那一行行尾要不要挂提示、挂哪一种。判据在 Core `LastfmAccountAlert.current`,这里只盯来源:
/// 写入状态文件、待重发队列、只读请求结论、账号与 Scrobble 开关、ListenBrainz → Last.fm 自动同步最近一轮;积压按时间算,每分钟再判一次。
/// 见 14 章决策 308、12 章决策 161。
@MainActor
final class LastfmAccountAlertStore: ObservableObject {
    static let shared = LastfmAccountAlertStore()

    @Published private(set) var alert: LastfmAccountAlert?

    private var observer: AnyCancellable?

    private init() {
        let watcher = LastfmMirrorStatusWatcher.shared
        let stats = LastfmStatsService.shared
        let sources: [AnyPublisher<Void, Never>] = [
            watcher.$info.map { _ in () }.eraseToAnyPublisher(),
            watcher.$retryQueue.map { _ in () }.eraseToAnyPublisher(),
            stats.$keyRejectedByRequest.map { _ in () }.eraseToAnyPublisher(),
            stats.$engineReadBlock.map { _ in () }.eraseToAnyPublisher(),
            FeatureSettingsStore.shared.$lastfmMirrorScrobble.map { _ in () }.eraseToAnyPublisher(),
            FeatureSettingsStore.shared.$listenSyncAutoListenBrainzToLastfmSince.map { _ in () }.eraseToAnyPublisher(),
            ListenSyncService.listenBrainzToLastfm.$autoRun.map { _ in () }.eraseToAnyPublisher(),
            ConfigStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect().map { _ in () }.eraseToAnyPublisher(),
        ]
        // 这几个都在改之前发,延一拍再读。
        observer = Publishers.MergeMany(sources)
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        refresh()
    }

    private func refresh() {
        let config = ConfigStore.shared
        let info = LastfmMirrorStatusWatcher.shared.info
        let next = LastfmAccountAlert.current(
            connected: !config.lastfmScrobbleSessionKey.isEmpty,
            authRevoked: info.map { !$0.keyRejected } ?? false,
            keyRejected: info?.keyRejected == true,
            ownKeyNeedsRelogin: info?.ownKeyNeedsRelogin == true,
            builtinKeyRejected: info?.builtinKeyRejected == true,
            scrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble,
            scrobbleBacklog: LastfmRetryQueue.backlog(LastfmMirrorStatusWatcher.shared.retryQueue,
                                                      user: lastfmDisplayName(config: config), now: Date()),
            readsBlocked: LastfmStatsService.shared.keyRejected,
            listenSync: ListenSyncService.listenBrainzToLastfm.autoState(lastfmReadsBlocked: false).problem)
        if next != alert { alert = next }
    }
}

extension LastfmAccountAlert {
    /// 悬停说明和旁白:先说是哪种问题,再说 Scrobble 怎样了。
    var message: String {
        switch self {
        case .authRevoked: return L10n.t("授权已失效，Scrobble 已暂停")
        case .keyRejected: return L10n.t("需要 Last.fm Pro，Scrobble 已暂停")
        case .relogin: return L10n.t("需重新登录，Scrobble 已暂停")
        case .builtinKeyRejected: return L10n.t("内置 API Key 未开通 Pro，Scrobble 已暂停")
        case .scrobbleBacklog(let count):
            return String(format: L10n.plural("Scrobble 发送失败，%@ 首待重发", count: count), "\(count)")
        case .listenSyncPaused(let problem): return problem.sidebarText
        case .readsNeedPro: return L10n.t("统计类功能已暂停，Scrobble 照常")
        }
    }

    /// 要用户动手的红色,只是降级的橙色。
    var tint: Color {
        switch level {
        case .actionNeeded: return .red
        case .degraded: return .orange
        }
    }
}

extension String {
    /// 「API Key」「Last.fm Pro」中间的空格换成不换行空格,折行时这几个词组不拆到两行。只给显示出来的文字用,
    /// 别用在要比对、拼请求或写进文件的字符串上。
    var keepingLastfmTermsTogether: String {
        let noBreakSpace = String(Character(Unicode.Scalar(UInt8(0xA0))))
        var text = self
        for term in ["API Key", "API key", "Last.fm Pro"] {
            text = text.replacingOccurrences(of: term, with: term.replacingOccurrences(of: " ", with: noBreakSpace))
        }
        return text
    }
}

/// 一条建议的排法(仿系统设置「Apple 账户建议」里的一行):左边彩色方块图标,中间标题和一句说明,右边按钮并排、同一种样式。
/// 按钮跟文字排一行放不下时(标题单行宽、说明至少 `detailMinWidth`,加上按钮宽超出行宽),按钮挪到说明下面、跟文字左对齐,
/// 同 `SettingsRow(trailingWrapsBelow:)`(12 章决策 165)。
struct LastfmSuggestionRowLayout<Actions: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    /// 图标画成淡橙圆底的锁(`LastfmProLockIcon`),不用 `icon` / `tint` 的实色块。
    var proLock = false
    @ViewBuilder let actions: () -> Actions

    /// 并排时说明至少留这么宽,再窄就一两个词一行。
    static var detailMinWidth: CGFloat { 220 }

    var body: some View {
        // 判据靠并排那一档里说明的理想宽度是固定的 detailMinWidth(只拿标题单行宽和它去比),别去掉那个 idealWidth。
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                badge
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    detailText
                        .frame(minWidth: 0, idealWidth: Self.detailMinWidth, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                buttons
            }
            HStack(alignment: .top, spacing: 12) {
                badge
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    detailText
                    buttons
                        .padding(.top, 6)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, SettingsRowMetrics.verticalPadding)
    }

    @ViewBuilder
    private var badge: some View {
        if proLock {
            LastfmProLockIcon()
        } else {
            iconBadge(icon, tint: tint, size: 28, cornerRadius: 7)
        }
    }

    private var titleText: some View {
        Text(title.keepingLastfmTermsTogether)
            .font(.system(size: 13))
    }

    private var detailText: some View {
        Text(detail.keepingLastfmTermsTogether)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            actions()
        }
        .fixedSize()
    }
}

/// 授权失效 / 连接失败那一条:要重新连接。
struct LastfmReconnectSuggestionRow: View {
    let title: String
    let detail: String
    var button = L10n.t("重新连接…")

    var body: some View {
        LastfmSuggestionRowLayout(icon: "exclamationmark", tint: .red, title: title, detail: detail) {
            // 切到 Last.fm 页并直接打开连接向导(向导是那一页的 sheet,见 AppActions.requestLastfmWizard);
            // 用内置 key 还是自己的 key 由那一页按 lastfmPrefersBuiltin 定。
            Button(button) {
                AppActions.shared.requestLastfmWizard()
                AppActions.shared.requestSettings(.account(.lastfm))
            }
        }
    }
}

/// 写入用的个人 key 被 Last.fm 拒了(状态文件说的)那一条:出路是订阅 Pro,不给「重新连接」,也不推荐别的服务(12 章决策 152)。只在账号建议里。
struct LastfmKeyRejectedSuggestionRow: View {
    var body: some View {
        LastfmSuggestionRowLayout(icon: "exclamationmark", tint: .red, title: L10n.t("Last.fm 拒绝了 API Key"),
                                  detail: L10n.t("你的 API Key 没有开通 Pro，Last.fm 已停止接收。订阅 Pro 后自动恢复")) {
            Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }
        }
    }
}

/// 只读请求被拒(统计类接口要 key 的所有者订阅 Last.fm Pro)时统计、榜单两段顶部那一条:统计类功能已暂停、Scrobble 照常。
/// 内置 key 的出路是等它开通或换个人 key,个人 key 的是订阅 Pro;个人 key 被拒时内置 key 也被拒就写明两把都没开通,
/// 免得用户以为换回内置 key 就能恢复。图标是淡橙圆底的锁(`LastfmProLockIcon`),不是写入被拒那种红色实色块。见 12 章决策 110、115、168。
struct LastfmReadsNeedProRow: View {
    let builtin: Bool
    var builtinAlsoRejected = false

    /// 说明句,最近记录空着时同一句。
    static func detail(builtin: Bool, builtinAlsoRejected: Bool) -> String {
        if builtin { return L10n.t("内置 API Key 未开通 Pro，统计类功能已暂停，Scrobble 照常。开通后自动恢复，Pro 会员可改用个人 API Key") }
        return builtinAlsoRejected ? L10n.t("你的 API Key 和内置 API Key 都未开通 Pro，统计类功能已暂停，Scrobble 照常。订阅 Pro 后自动恢复")
            : L10n.t("你的 API Key 未开通 Pro，统计类功能已暂停，Scrobble 照常。订阅 Pro 后自动恢复")
    }

    var body: some View {
        LastfmSuggestionRowLayout(icon: "lock.fill", tint: .orange,
                                  title: builtin ? L10n.t("内置 API Key 未开通 Pro") : L10n.t("需要 Last.fm Pro"),
                                  detail: Self.detail(builtin: builtin, builtinAlsoRejected: builtinAlsoRejected), proLock: true) {
            if builtin {
                Button(L10n.t("使用自己的 API Key")) {
                    AppActions.shared.requestLastfmWizard(editingKeys: true)
                    AppActions.shared.requestSettings(.account(.lastfm))
                }
            } else {
                Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }
            }
        }
    }
}

/// 只读请求被拒时「足迹」段整段换成的这一句:跟统计、榜单两段说明卡同一个锁图标,没有标题和按钮(为什么、怎么办那两段的卡上有)。
/// 不提改用 ListenBrainz(12 章决策 152)。见 12 章决策 168。
struct LastfmFootprintNeedsProRow: View {
    var body: some View {
        HStack(spacing: 12) {
            LastfmProLockIcon()
            Text(L10n.t("收听足迹需要读取 Last.fm 收听记录，开通 Pro 后自动显示").keepingLastfmTermsTogether)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, SettingsRowMetrics.verticalPadding)
    }
}

/// 「需要 Last.fm Pro」一类说明的图标:淡橙圆底 + 锁。只是降级、不是报错,不用实色警示块。淡彩画法同自定义歌词来源的首字母块
/// (14 章决策 290):浅色外观底 15%、描边 28%、锁用橙色;深色外观底 34%、描边取上端色 55%、锁用白 92%;不加渐变和阴影。见 12 章决策 168。
struct LastfmProLockIcon: View {
    var size: CGFloat = 28
    @Environment(\.colorScheme) private var scheme

    static let tint = settingsHex(0xFF9100)
    static let top = settingsHex(0xFFA21F)

    var body: some View {
        let dark = scheme == .dark
        Image(systemName: "lock.fill")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(dark ? Color.white.opacity(0.92) : Self.tint)
            .frame(width: size, height: size)
            .background {
                Circle().fill(Self.tint.opacity(dark ? 0.34 : 0.15))
                    .overlay(Circle().strokeBorder(Self.top.opacity(dark ? 0.55 : 0.28), lineWidth: max(0.5, size / 40)))
            }
            .accessibilityHidden(true)
    }
}

/// 个人 key 的只读请求被拒、内置 key 能用、统计已改用内置 key 时统计、榜单两段顶部那一条。只是告知,没有要用户做的事。
struct LastfmReadsUseBuiltinRow: View {
    var body: some View {
        LastfmSuggestionRowLayout(icon: "arrow.triangle.2.circlepath", tint: .blue, title: L10n.t("统计已改用内置 API Key"),
                                  detail: L10n.t("你的 API Key 未开通 Pro，订阅后自动换回")) {
            EmptyView()
        }
    }
}

/// 写入用的内置 key 被拒那一条:Last.fm 恢复接收后自动补发;用户自己是 Pro 会员的话换自己的 key。
struct LastfmBuiltinKeyRejectedSuggestionRow: View {
    var body: some View {
        LastfmSuggestionRowLayout(icon: "exclamationmark", tint: .red, title: L10n.t("内置 API Key 未开通 Pro"),
                                  detail: L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key")) {
            Button(L10n.t("使用自己的 API Key")) {
                AppActions.shared.requestLastfmWizard(editingKeys: true)
                AppActions.shared.requestSettings(.account(.lastfm))
            }
        }
    }
}

/// 打开 Last.fm Pro 的订阅页。
@MainActor
func openLastfmPro() {
    NSWorkspace.shared.open(URL(string: "https://www.last.fm/pro")!)
}

/// Last.fm 跟 Spotify 的连接让 Spotify 重复记或漏记时的那一条建议,按钮点了才改,不替用户改勾选。Last.fm 账号页的「建议」
/// 分组和「Last.fm 账号建议」页共用;判据在 `LastfmSpotifyLinkMonitor.hint`。
struct LastfmSpotifySuggestionRow: View {
    let hint: LastfmSpotifyLink.PlayersRowHint

    var body: some View {
        LastfmSuggestionRowLayout(icon: "music.note", tint: .green, title: hint.headline, detail: detail) {
            switch hint {
            case .doubleScrobble:
                // 留哪一边:这边取消勾选(之后只由 Last.fm 记,其它设备上听的也算),或者去 Last.fm 断开(之后只记这台 Mac)。
                Button(L10n.t("仅由 Last.fm 记录")) {
                    let spotify = PlaybackPlayer.spotify.bundleIdentifier
                    Task { await FeatureSettingsStore.shared.updateLastfmExclusion(scrobbled: [], excluded: [spotify]) }
                }
                .help(L10n.t("在「Scrobble 的播放器」中取消勾选 Spotify；在手机等其他设备上收听的 Spotify 仍会照常记录"))
                Button(L10n.t("仅由 Lyrimuse 记录…")) { openLastfmApplications() }
                    .help(L10n.t("打开 Last.fm 网站，在「Spotify Scrobbling」一栏点按 Disconnect；之后仅记录这台 Mac 上播放的 Spotify"))
            case .expiredWhileExcluded:
                Button(L10n.t("前往 Last.fm 重新连接…")) { openLastfmApplications() }
                    .help(L10n.t("打开 Last.fm 网站，在「Spotify Scrobbling」一栏点按 Connect"))
            }
        }
    }

    private var detail: String {
        switch hint {
        case .doubleScrobble:
            return L10n.t("Last.fm 已直接连接 Spotify，Lyrimuse 也在记录，保留其中一方即可")
        case .expiredWhileExcluded(let at):
            return String(format: L10n.t("Last.fm 与 Spotify 的连接已于 %@ 过期，Lyrimuse 中也未勾选 Spotify"),
                          at.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale)))
        }
    }

    /// Last.fm 网站上管 Spotify 连接的那一页。在那边改完回到这里时重查一次,提示跟着变,不等每天那一次。
    private func openLastfmApplications() {
        LastfmSpotifyLinkMonitor.shared.recheckWhenBack()
        NSWorkspace.shared.open(URL(string: "https://www.last.fm/settings/applications")!)
    }
}

/// 「Last.fm 账号建议」页:侧栏那一行(仿系统设置「Apple 账户建议」)点进来的页面,每条建议一行,要紧的在前。处理完侧栏那一行
/// 就消失,这一页还停着的话显示一句没有建议。
struct LastfmSuggestionsPage: View {
    @ObservedObject private var suggestions = LastfmSuggestionsStore.shared

    var body: some View {
        // 窗口副标题已经写着「Last.fm 账号建议」,页内不再画大标题(同「软件更新」页)。
        SettingsPage(title: L10n.t("Last.fm 账号建议"), showsHeader: false) {
            SettingsCard(cornerRadius: 18) {
                if suggestions.items.isEmpty {
                    Text(L10n.t("暂无待处理的建议"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                } else {
                    ForEach(Array(suggestions.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { CardDivider() }
                        row(item)
                    }
                }
            }
            // 同「软件更新」页的玻璃卡片:背后要有光才看得出玻璃。
            .background { LastfmGlassGlow() }
        }
        // 语言切换时整页重建,同「软件更新」页。
        .id(L10n.current)
    }

    @ViewBuilder
    private func row(_ item: LastfmAccountSuggestion) -> some View {
        switch item {
        case .connectFailed(let message):
            LastfmReconnectSuggestionRow(title: L10n.t("无法连接 Last.fm"), detail: message)
        case .authRevoked:
            LastfmReconnectSuggestionRow(title: L10n.t("授权已失效，Scrobble 已暂停"),
                                         detail: L10n.t("授权可能已在 Last.fm 网站上被撤销，重新连接即可恢复"))
        case .keyRejected:
            LastfmKeyRejectedSuggestionRow()
        case .relogin:
            LastfmReconnectSuggestionRow(title: L10n.t("需重新登录"),
                                         detail: L10n.t("Last.fm 已拒绝你的 API Key。重新登录后将改用内置 API Key，未发送的记录会自动补发"),
                                         button: L10n.t("重新登录"))
        case .builtinKeyRejected:
            LastfmBuiltinKeyRejectedSuggestionRow()
        case .spotify(let hint):
            LastfmSpotifySuggestionRow(hint: hint)
        }
    }
}
