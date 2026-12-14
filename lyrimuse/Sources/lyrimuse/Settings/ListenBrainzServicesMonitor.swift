import AppKit
import Combine
import Foundation
import LyrimuseCore
import OSLog
import SwiftUI
import UserNotifications

/// 盯 ListenBrainz 账号在 ListenBrainz 网站上连了哪些音乐服务(`GET /1/user/<名字>/services`,带令牌;判据在 Core
/// `ListenBrainzServices`),得出 ListenBrainz 页「规则」段「提交收听的播放器」下面该提示哪几条(`hints`):连着 Spotify、这边也交
/// Spotify 上放的歌,或者连着 Last.fm 导入、这边也往 Last.fm 交,每首都是两条。
///
/// 查的节奏照 `LastfmSpotifyLinkMonitor`:启动 1 分钟后查第一次,之后每小时看一眼,距上次查成超过一天才发请求
/// (`LastfmSpotifyLink.checkDue`);打开 ListenBrainz 页「规则」段时距上次超过一小时也查一次;点了去 ListenBrainz 网站的按钮之后
/// 10 分钟内每次回到 App 都重查(`recheckWhenBack`)。查不成保留上一次的结论。
///
/// 按账号记着上次查到时连没连 Spotify(`spotifySeenKey`):这次没了、这边又排除了 Spotify,就是哪边都不记,提示一行,刚查成时弹一次
/// 系统通知(同 `LastfmSpotifyLinkMonitor` 的过期通知,每次断开只弹一次)。见 12 章决策 129、137。
///
/// 连着 Last.fm 导入、或在走网站导入引导时,每次查成 services 顺带查一次网站导入进度(`GET /1/latest-import`,公开、不带令牌);
/// 引导走着时每 5 分钟就查,不等一天。见 12 章决策 180。
@MainActor
final class ListenBrainzServicesMonitor: ObservableObject {
    static let shared = ListenBrainzServicesMonitor()

    private static let firstCheckDelay: Duration = .seconds(60)
    private static let tickInterval: TimeInterval = 3600
    private static let dailyMaxAge: TimeInterval = 86_400
    private static let settingsMaxAge: TimeInterval = 3600
    private static let recheckWindow: TimeInterval = 600
    private static let guideInterval: TimeInterval = 300
    /// 通知的 category / 线程 / identifier。点通知时 `UnknownPlayerNotifier` 的 delegate 按它分流到 ListenBrainz 页「规则」段。
    nonisolated static let categoryID = "listenbrainz-spotify-link"
    /// 上次查到连着 Spotify 的那个账号(小写用户名)。查到别的账号没连时清掉。
    static let spotifySeenKey = "np:listenBrainzSpotifySeenUser"
    /// 「哪边都不记」的通知为哪个账号弹过;又查到连着 Spotify 时清掉,下次断开再弹。
    private static let announcedKey = "np:listenBrainzSpotifyDropAnnounced"

    struct Check: Equatable {
        let user: String
        let services: Set<String>
        let at: Date
    }

    /// 最近一次查成的结果。
    @Published private(set) var lastCheck: Check?
    /// 当前账号网站从 Last.fm 导入的进度;没连着 Last.fm 又没在引导、还没查成时为 nil。
    @Published private(set) var latestImport: ListenBrainzServices.LatestImport?
    private var latestImportUser: String?
    /// 此刻该提示的几条;不用提示时为空。查询结果、勾选、播放器选择、Last.fm 连接与开关、账号任一变化都重算。
    @Published private(set) var hints: [ListenBrainzServices.Hint] = []
    /// `debug/listenbrainz-services` 盖着的服务列表;nil = 照查到的。
    @Published private(set) var debugPreview: ListenBrainzServicesPreview?
    /// 盖着调试状态时当作上次见过 Spotify:盖过「连着」之后再盖「没连」就是断开。只在内存里。
    private var debugSpotifySeen = false

    private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz")
    private var timer: Timer?
    private var guideTimer: Timer?
    private var inflight = false
    private var settingsObserver: AnyCancellable?
    private var activationObserver: AnyCancellable?
    private var recheckUntil: Date?

    /// 当前账号此刻连着的服务;盖着调试状态时取那一份。没连 ListenBrainz、还没查成过时为 nil。
    var services: Set<String>? {
        if let debugPreview { return debugPreview.services }
        if let web = ListenBrainzWebImportStore.shared.debugPreview { return web.inputs.services }
        guard let check = lastCheck, check.user == ListenBrainzStatsService.shared.endpoint?.user else { return nil }
        return check.services
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue(maxAge: Self.dailyMaxAge) }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let g = Timer(timeInterval: Self.guideInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard ListenBrainzWebImportStore.shared.guiding else { return }
                self?.checkIfDue(maxAge: Self.guideInterval - 30)
            }
        }
        g.tolerance = 30
        RunLoop.main.add(g, forMode: .common)
        guideTimer = g
        Task { [weak self] in
            try? await Task.sleep(for: Self.firstCheckDelay)
            self?.checkIfDue(maxAge: Self.dailyMaxAge)
        }
        // objectWillChange 在改之前发,延一拍再读。
        settingsObserver = FeatureSettingsStore.shared.objectWillChange
            .merge(with: ConfigStore.shared.objectWillChange)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in self?.refreshHints() } }
        activationObserver = NotificationCenter.default
            .publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.appBecameActive() } }
    }

    /// 去 ListenBrainz 网站管理连接的按钮点下去时调。
    func recheckWhenBack() {
        recheckUntil = Date().addingTimeInterval(Self.recheckWindow)
    }

    /// 打开 ListenBrainz 页「规则」段时调。
    func refreshIfStale() {
        checkIfDue(maxAge: Self.settingsMaxAge)
    }

    /// `debug/listenbrainz-services?spotify=1|0|auto`:盖上 / 交还(交还时重查一次)。不发请求、不写盘。
    func setDebugPreview(_ preview: ListenBrainzServicesPreview?) {
        debugPreview = preview
        if preview == .linked { debugSpotifySeen = true }
        if preview == nil {
            debugSpotifySeen = false
            checkIfDue(maxAge: 0)
        }
        refreshHints()
    }

    /// `debug/listenbrainz-web-import` 盖上 / 交还时调:提示跟着盖的服务和提交开关重算。
    func webImportPreviewChanged() {
        refreshHints()
    }

    private func appBecameActive() {
        if ListenBrainzWebImportStore.shared.guiding {
            checkIfDue(maxAge: 0)
            return
        }
        guard let until = recheckUntil else { return }
        guard Date() < until else {
            recheckUntil = nil
            return
        }
        checkIfDue(maxAge: 0)
    }

    private func checkIfDue(maxAge: TimeInterval) {
        defer { refreshHints() }
        // 要带令牌:只连了读统计的用户名、没有令牌时查不了。
        guard debugPreview == nil, ListenBrainzWebImportStore.shared.debugPreview == nil,
              let ep = ListenBrainzStatsService.shared.endpoint, !ep.token.isEmpty else { return }
        let previous = lastCheck?.user == ep.user ? lastCheck : nil
        guard !inflight,
              LastfmSpotifyLink.checkDue(lastChecked: previous?.at, now: Date(), maxAge: maxAge, wouldAnnounce: false)
        else { return }
        inflight = true
        let limiter = ListenBrainzStatsService.shared.limiter
        Task { [weak self] in
            var request = ListenBrainzServices.url(root: ep.root, user: ep.user).map { URLRequest(url: $0) }
            request?.timeoutInterval = 15
            request?.setValue("Token " + ep.token, forHTTPHeaderField: "Authorization")
            let result = await ListenBrainzStatsService.send(request, operation: "services", limiter: limiter)
            guard let self else { return }
            self.inflight = false
            guard case .success(let r) = result, (200..<300).contains(r.status), let services = ListenBrainzServices.parse(r.data),
                  ListenBrainzStatsService.shared.endpoint?.user == ep.user else { return }
            if previous?.services != services {
                self.log.notice("listenbrainz services checked: \(services.sorted().joined(separator: ","), privacy: .public)")
            }
            self.lastCheck = Check(user: ep.user, services: services, at: Date())
            self.rememberSpotify(services, user: ep.user)
            self.refreshHints(announce: true)
            if services.contains(ListenBrainzServices.lastfm) || ListenBrainzWebImportStore.shared.guiding {
                self.fetchLatestImport(root: ep.root, user: ep.user)
            } else if self.latestImport != nil {
                self.latestImport = nil
            }
        }
    }

    /// 网站导入进度;查不成保留上一次的(同一账号)。
    private func fetchLatestImport(root: String, user: String) {
        let limiter = ListenBrainzStatsService.shared.limiter
        Task { [weak self] in
            var request = ListenBrainzServices.latestImportURL(root: root, user: user).map { URLRequest(url: $0) }
            request?.timeoutInterval = 15
            let result = await ListenBrainzStatsService.send(request, operation: "latest-import", limiter: limiter)
            guard let self, ListenBrainzStatsService.shared.endpoint?.user == user else { return }
            if self.latestImportUser != user {
                self.latestImport = nil
                self.latestImportUser = user
            }
            guard case .success(let r) = result, (200..<300).contains(r.status),
                  let status = ListenBrainzServices.parseLatestImport(r.data) else { return }
            if status != self.latestImport { self.latestImport = status }
        }
    }

    /// 这个账号此刻连着 Spotify 就记下;没连时只清掉别的账号留下的记号,自己的留着(断开之后要靠它认出来)。
    private func rememberSpotify(_ services: Set<String>, user: String) {
        let defaults = UserDefaults.standard
        let name = user.lowercased()
        if services.contains(ListenBrainzServices.spotify) {
            defaults.set(name, forKey: Self.spotifySeenKey)
            defaults.removeObject(forKey: Self.announcedKey)
        } else if let seen = defaults.string(forKey: Self.spotifySeenKey), seen != name {
            defaults.removeObject(forKey: Self.spotifySeenKey)
        }
    }

    /// 当前账号上次查到时连着 Spotify。
    private var spotifySeenBefore: Bool {
        if debugPreview != nil { return debugSpotifySeen }
        if ListenBrainzWebImportStore.shared.debugPreview != nil { return false }
        guard let user = ListenBrainzStatsService.shared.endpoint?.user, !user.isEmpty else { return false }
        return UserDefaults.standard.string(forKey: Self.spotifySeenKey) == user.lowercased()
    }

    private func refreshHints(announce: Bool = false) {
        let features = FeatureSettingsStore.shared
        let spotifyListed = LastfmSpotifyLinkMonitor.spotifyListed()
        let web = ListenBrainzWebImportStore.shared.debugPreview?.inputs
        let next = ListenBrainzServices.hints(
            services: services,
            spotifyListed: spotifyListed,
            spotifyExcluded: features.listenBrainzExcludedBundles.contains(PlaybackPlayer.spotify.bundleIdentifier),
            lastfmScrobbling: web != nil || (!ConfigStore.shared.lastfmScrobbleSessionKey.isEmpty && features.lastfmMirrorScrobble),
            spotifySeenBefore: spotifySeenBefore,
            listenBrainzSubmitting: web?.submitting ?? features.listenBrainzSubmit)
        if next != hints { hints = next }
        syncNotification(announce: announce)
    }

    /// 通知跟着当前结论走:不成立了(又连上、取消了排除)就撤掉;成立、这个账号还没弹过、而且是刚查成的结论(`announce`)才弹。
    /// 还没查成过、盖着调试状态时不动。
    private func syncNotification(announce: Bool) {
        guard debugPreview == nil, ListenBrainzWebImportStore.shared.debugPreview == nil, let user = lastCheck?.user,
              services != nil else { return }
        guard hints.contains(.spotifyDroppedWhileExcluded) else {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.categoryID])
            return
        }
        let name = user.lowercased()
        guard announce, UserDefaults.standard.string(forKey: Self.announcedKey) != name else { return }
        UserDefaults.standard.set(name, forKey: Self.announcedKey)
        Task { await deliver() }
    }

    private func deliver() async {
        guard await UnknownPlayerNotifier.shared.ensureAuthorized() else { return }
        let content = UNMutableNotificationContent()
        content.title = "ListenBrainz"
        content.body = ListenBrainzServices.Hint.spotifyDroppedWhileExcluded.headline + "\n" + L10n.t("点按此处前往设置查看")
        content.categoryIdentifier = Self.categoryID
        content.threadIdentifier = Self.categoryID
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.categoryID, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            log.notice("announced listenbrainz spotify import dropped while excluded")
        } catch {
            log.error("listenbrainz spotify announce failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension ListenBrainzServices.Hint {
    /// 提示那一行的标题。
    var headline: String {
        switch self {
        case .spotifyTwice: return L10n.t("Spotify 上播放的歌曲会在 ListenBrainz 记录两次")
        case .lastfmImportTwice: return L10n.t("ListenBrainz 正从 Last.fm 导入，每首歌曲会记录两次")
        case .spotifyDroppedWhileExcluded: return L10n.t("Spotify 上播放的歌曲未记录到 ListenBrainz")
        }
    }

    /// 侧栏「关联平台」悬停说明里 ListenBrainz 的状态那几个字。
    var sidebarText: String {
        switch self {
        case .spotifyTwice: return L10n.t("Spotify 收听记录两次")
        case .lastfmImportTwice: return L10n.t("Last.fm 导入造成重复记录")
        case .spotifyDroppedWhileExcluded: return L10n.t("Spotify 收听未记录")
        }
    }

    /// 标题下面那一句:怎么处理。
    var detail: String {
        switch self {
        case .spotifyTwice: return L10n.t("ListenBrainz 已连接 Spotify 并自动导入其收听，可在此排除 Spotify")
        case .lastfmImportTwice: return L10n.t("可在 ListenBrainz 网站断开 Last.fm 导入，或关闭 Scrobble 到 Last.fm")
        case .spotifyDroppedWhileExcluded: return L10n.t("ListenBrainz 已不再导入 Spotify，而这里排除了 Spotify")
        }
    }
}

/// ListenBrainz 页「规则」段「提交收听的播放器」下面那一条提示,按钮点了才改,不替用户改勾选。样子同 Last.fm 账号建议那一行。
/// Spotify 那一条两颗按钮,留哪一边:这边排除 Spotify(之后只由 ListenBrainz 自己导入),或去网站停掉导入(之后只由这边提交),
/// 同 Last.fm 那条 `LastfmSpotifySuggestionRow`。
struct ListenBrainzServicesHintRow: View {
    let hint: ListenBrainzServices.Hint
    @ObservedObject private var webImport = ListenBrainzWebImportStore.shared

    var body: some View {
        LastfmSuggestionRowLayout(icon: "square.on.square", tint: .orange, title: hint.headline, detail: detail) {
            switch hint {
            case .spotifyTwice:
                Button(L10n.t("排除 Spotify")) {
                    let spotify = PlaybackPlayer.spotify.bundleIdentifier
                    Task { await FeatureSettingsStore.shared.updateListenBrainzExclusion(submitted: [], excluded: [spotify]) }
                }
                .help(L10n.t("在「提交收听的播放器」中取消勾选 Spotify；Spotify 的收听仍由 ListenBrainz 自行导入"))
                Button(L10n.t("仅由 Lyrimuse 提交…")) { openMusicServices() }
                    .help(L10n.t("打开 ListenBrainz 网站，在 Spotify 一栏选择 Disable 并保存；之后仅提交这台 Mac 上播放的 Spotify"))
            case .lastfmImportTwice:
                Button(L10n.t("暂停提交到 ListenBrainz")) { ListenBrainzWebImportStore.shared.setSubmitting(false) }
                    .help(L10n.t("收听仅记录在本机，可随时补交"))
                Button(L10n.t("前往 ListenBrainz…")) { openMusicServices() }
            case .spotifyDroppedWhileExcluded:
                Button(L10n.t("在 Lyrimuse 中提交 Spotify")) {
                    let spotify = PlaybackPlayer.spotify.bundleIdentifier
                    Task { await FeatureSettingsStore.shared.updateListenBrainzExclusion(submitted: [spotify], excluded: []) }
                }
                Button(L10n.t("前往 ListenBrainz…")) { openMusicServices() }
            }
        }
    }

    /// Last.fm 导入那一条在说明下面加一行导入进度(查到了才有)。
    private var detail: String {
        guard hint == .lastfmImportTwice, let status = webImport.latestImport else { return hint.detail }
        return hint.detail + "\n" + ListenBrainzWebImport.progress(status).text
    }

    /// ListenBrainz 网站上管音乐服务连接的那一页。在那边改完回到这里时重查一次,提示跟着变。
    private func openMusicServices() {
        ListenBrainzServicesMonitor.shared.recheckWhenBack()
        NSWorkspace.shared.open(ListenBrainzLinks.musicServicesPage)
    }
}
