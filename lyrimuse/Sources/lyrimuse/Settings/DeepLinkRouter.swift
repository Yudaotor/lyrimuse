import AppKit
import LyrimuseCore
import os

/// `lyrimuse://…` 的唯一分派处。解析在 Core(`LyrimuseDeepLink`),这里只把解析结果交给各入口;每一条都走
/// 跟界面上那颗按钮 / 那个菜单项同一个入口,不另写一套。见 14 章「深链」。
@MainActor
enum DeepLinkRouter {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "deep-link")

    static func handle(_ url: URL) {
        // 日志只记 host 和路径,不记查询参数:Last.fm 授权回跳带着 `?token=…`,导出诊断会把 App 日志一起打包。
        let logged = (url.host ?? "") + url.path
        guard let link = LyrimuseDeepLink(url: url, scheme: LyrimuseIdentity.urlScheme) else {
            // 认不出的不往 Last.fm 授权回调里落:正在等浏览器授权时,一条拼错的链接会被当成授权完成。
            logger.notice("unrecognized deep link: \(logged, privacy: .public)")
            GlobalHotkeys.flashHint(icon: "link", text: L10n.t("无法识别的链接"))
            return
        }
        logger.info("deep link: \(logged, privacy: .public)")
        // 带 `expect` 的发控制 action/* 对不上当前播放器就不发,只记一行(14 章决策 312)。
        if let refusal = link.playerControlRefusal(currentPlayerID: PlaybackCoordinator.shared.currentPlayerID) {
            logger.notice("\(refusal, privacy: .public)")
            return
        }
        // 隐身开窗跟 debug/* 同一道闸:只给本机验证用,没打开时当 background=1。
        let invisible = LyrimuseDeepLink.wantsInvisible(url) && DebugDeepLinks.isEnabled
        // 要开的那扇已经在用户屏幕上(不是隐身压下去的):隐身开不出来,也别替用户翻页、弹面板,整条不做,记一行说明原因(14 章决策 306)。
        if invisible, let scene = sceneID(for: link), WindowActivation.isShownToUser(scene) {
            logger.notice("deep link: \(logged, privacy: .public) skipped invisible open, \(scene, privacy: .public) window is on screen")
            return
        }
        let background = invisible || LyrimuseDeepLink.wantsBackground(url)
        if invisible {
            WindowActivation.beginInvisible(scenes: invisibleScenes(for: link))
        } else if background {
            WindowActivation.beginBackground()
        }
        // 菜单栏面板在这一条里当场开完、自己压下,处理完就撤掉它的隐身:别留到两秒窗口期结束,不然这期间用户点图标、
        // 不带 invisible 的深链也被当成隐身(14 章决策 262)。
        defer {
            if invisible {
                WindowActivation.hideNewWindows()
                WindowActivation.endInvisible(scene: MenuBarPanelController.invisibleScene)
            }
            if background, let scene = sceneToSurface(for: link) { WindowActivation.surface(identifier: scene) }
        }
        switch link {
        case let .settings(path, checkForUpdates):
            openSettings(path: path, checkForUpdates: checkForUpdates)
        case .lyricsManager:
            AppActions.shared.openLyricsManager?()
        case let .lyricsManagerSongVersions(key, showEvidence, compare):
            AppActions.shared.openLyricsManager?()
            AppActions.shared.requestSongVersions(key: key, showEvidence: showEvidence, compare: compare)
        case .lyricsWindow:
            AppActions.shared.openLyricsWindow?()
        case .lyricsWindowSearch:
            // 跟歌词窗口里点「搜索歌词…」一样开独立的搜索窗口,摆在歌词窗口前面。
            AppActions.shared.openLyricsWindow?()
            AppActions.shared.openLyricsQuickSearch?()
        case .lyricsSearch:
            AppActions.shared.openLyricsQuickSearch?()
        case .lyricsShare:
            AppActions.shared.presentLyricShareWindow?()
        case .whatsNew:
            AppActions.shared.openWhatsNew?()
        case let .menuBarPanel(quick):
            // quick=edit 打开就进编辑;别的认不出的 quick 当没带(只开面板)。
            MenuBarStatusItem.shared.togglePanelFromDeepLink(quick: quick.flatMap(PanelQuickTarget.init(deepLinkValue:)),
                                                             editing: quick == "edit")
        case .menuBarMenu:
            MenuBarStatusItem.shared.popUpMenuFromDeepLink()
        case .onboarding:
            AppMenuActions.rerunOnboarding()
        case let .action(action, on, stepSeconds, _):
            LyrimuseActionRunner.perform(action, on: on, stepMs: stepSeconds.map { Int(($0 * 1000).rounded()) })
        case let .copyLyric(includeTranslation):
            copyCurrentLyric(includeTranslation: includeTranslation)
        case let .setSurfaces(overlay, notch, menuBar):
            // 逐个走开关动作(跟快捷键同一份逻辑);只动带了的那几个。
            if let overlay { LyrimuseActionRunner.perform(.toggleOverlay, on: overlay) }
            if let notch { LyrimuseActionRunner.perform(.toggleNotchOverlayHotkey, on: notch) }
            if let menuBar { LyrimuseActionRunner.perform(.toggleMenuBarLyricsHotkey, on: menuBar) }
        case let .setLyricsOffset(ms):
            LyrimuseActionRunner.setLyricsOffset(ms: ms)
        case let .setPlayMode(mode, _):
            PlaybackCoordinator.shared.setPlaybackMode(mode)
        case let .nowPlayingCallback(success):
            replyNowPlaying(to: success)
        case let .debug(command):
            DebugDeepLinks.handle(command)
        case .lastfmAuthCallback:
            LastfmConnectController.shared.handleAuthCallback()
        case .confetti:
            NotchConfettiCenter.shared.request()
        }
    }

    /// `background=1` 时开完要摆到最前的那扇场景窗。歌词窗口这一下之后是迷你(切过去、开成迷你)就不摆:迷你是面板,
    /// 开 / 切时自己上屏;按场景 id 找到的是交接时关掉、SwiftUI 留着的完整那扇,摆上来就是两扇同在(07 章决策 213)。
    private static func sceneToSurface(for link: LyrimuseDeepLink) -> String? {
        guard let scene = sceneID(for: link) else { return nil }
        if scene == "lyrics-window", UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) { return nil }
        return scene
    }

    /// `invisible=1` 时要压到墙纸后面的场景:开的那扇,「歌词窗口 › 搜索」连带它先开的歌词窗口(迷你时是面板),
    /// `debug/lyrics-mini` 另开的迷你面板(不算开窗类链接:用户那扇完整窗口开着也照开)。见 14 章决策 221。
    /// 菜单栏面板不是场景窗,由面板自己认这个场景名压下(`MenuBarPanelController.isInvisible`,14 章决策 262)。
    private static func invisibleScenes(for link: LyrimuseDeepLink) -> Set<String> {
        var scenes = Set([sceneID(for: link)].compactMap { $0 })
        if case .lyricsWindowSearch = link { scenes.insert("lyrics-window") }
        if case .debug(.lyricsMiniPanel(on: true)) = link { scenes.insert("lyrics-window") }
        if case .debug(.idlePreview(.some)) = link { scenes.insert(IdlePreviewDebug.scene) }
        if opensMenuBarPanel(link) { scenes.insert(MenuBarPanelController.invisibleScene) }
        return scenes
    }

    /// 会开菜单栏面板的链接:`menubar-panel`、同快捷键的 `action/toggle-menubar-panel`、`debug/menubar-center?click=left`。
    private static func opensMenuBarPanel(_ link: LyrimuseDeepLink) -> Bool {
        switch link {
        case .menuBarPanel, .action(.toggleMenuBarPanelHotkey, _, _, _): return true
        case let .debug(.menuBarCenter(_, _, _, _, click)): return click != nil && click != "right"
        default: return false
        }
    }

    /// 开窗类链接开的是哪一扇 SwiftUI 场景窗(`background=1` 时开完摆到最前用);不开窗的是 nil。
    private static func sceneID(for link: LyrimuseDeepLink) -> String? {
        switch link {
        case .settings: return "settings"
        case .lyricsManager, .lyricsManagerSongVersions, .action(.openLyricsManagerHotkey, _, _, _): return "lyrics-manager"
        case .lyricsWindow, .action(.openLyricsWindowHotkey, _, _, _),
             .action(.toggleLyricsWindowMiniHotkey, _, _, _): return "lyrics-window"
        case .lyricsSearch, .lyricsWindowSearch, .action(.lyricsQuickSearchHotkey, _, _, _),
             .debug(.lyricsSearch): return "lyrics-quick-search"
        case .debug(.lyricPluginAdd), .debug(.lyricPluginCheckUpdate), .debug(.lyricPluginTest), .debug(.lyricPluginDelete): return "settings"
        case .lyricsShare: return "lyrics-share"
        case .whatsNew: return WhatsNewWindow.sceneID
        case .onboarding: return "onboarding"
        case .action(.openSettingsHotkey, _, _, _): return "settings"
        default: return nil
        }
    }

    /// 当前这句(纯文本,可连译文)放进剪贴板;没在放、或者这一刻不在任何一句上时说一声,不清空剪贴板。
    private static func copyCurrentLyric(includeTranslation: Bool) {
        let line = PlaybackCoordinator.shared.currentLine
        let text = (line?.plainText ?? line?.mainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            // 这首有歌词、只是还没唱到(前奏、间奏)时别说「无歌词」,听着像没匹配到。
            let hint = PlaybackCoordinator.shared.hasLyricsContent ? L10n.t("还没唱到歌词") : L10n.t("当前无歌词")
            GlobalHotkeys.flashHint(icon: "text.badge.xmark", text: hint)
            return
        }
        var copied = text
        if includeTranslation, let translation = line?.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
           !translation.isEmpty {
            copied += "\n" + translation
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlaybackCoordinator.shared.currentLyricsCredit?.appended(to: copied) ?? copied, forType: .string)
        GlobalHotkeys.flashHint(icon: "doc.on.doc", text: L10n.t("已拷贝当前歌词"))
    }

    /// x-callback-url 回传。`playing` 只在正在放时为 1;暂停时曲目各项照样带上、`playing=0`,没有曲目时各项空、`playing=0`。
    /// 没给回传地址、本机没有
    /// App 开得了它、或开它的是浏览器时什么都不做(网页、文件、脚本的地址 `LyrimuseDeepLink` 解析时已经挡在外面)。
    private static func replyNowPlaying(to success: URL?) {
        guard let success else {
            logger.notice("now-playing callback without a local x-success target")
            return
        }
        let workspace = NSWorkspace.shared
        let browsers = Set(["https://example.com", "http://example.com"].compactMap(URL.init(string:))
            .flatMap { workspace.urlsForApplications(toOpen: $0) }.map(\.standardizedFileURL))
        guard LyrimuseDeepLink.isCallbackTarget(success, handler: workspace.urlForApplication(toOpen: success),
                                                browsers: browsers) else {
            logger.notice("now-playing callback target is not opened by a local non-browser app: \(success.scheme ?? "", privacy: .public)")
            return
        }
        let p = PlaybackCoordinator.shared
        let hasTrack = !p.title.isEmpty
        let line = p.currentLine
        guard let url = LyrimuseDeepLink.callbackURL(
            success, title: p.title, artist: p.artist, album: p.album,
            lyric: (line?.plainText ?? line?.mainText ?? ""),
            player: hasTrack ? (p.resolvedPlayerDisplayName ?? "") : "",
            playing: hasTrack && p.isPlayingSmoothed) else { return }
        ExternalOpener.open(url)
    }

    /// 软件更新页另认 `?check=1`(支持回复里「点这个链接检查更新」)。带分段的先写分段键、再翻页:反过来会先画一帧
    /// 那一页上次停的分段(同设置窗口 `navigate(to:)` 的顺序)。认不出的路径只把设置窗口叫出来。
    private static func openSettings(path: String, checkForUpdates: Bool) {
        if path == "/software-update" {
            if checkForUpdates {
                SparkleUpdaterManager.shared.checkForUpdates()
            } else {
                SparkleUpdaterManager.shared.showUpdatePage()
            }
            return
        }
        if let section = SettingsDeepLink.section(in: path) {
            UserDefaults.standard.set(section.value, forKey: section.storageKey)
        }
        if let item = SettingsDeepLink(path: SettingsDeepLink.pagePath(of: path)).flatMap(SettingsSidebarItem.init(deepLink:)) {
            AppActions.shared.requestSettings(item)
        }
        AppActions.shared.openSettings?()
        if case .lyricPlugins(let target) = SettingsDeepLink(path: SettingsDeepLink.pagePath(of: path)) {
            LyricPluginStore.shared.open(target)
        }
    }
}
