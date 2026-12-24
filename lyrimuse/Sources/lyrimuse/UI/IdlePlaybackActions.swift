import AppKit
import LyrimuseCore

/// 停播(没有曲目)时「该指哪家播放器」+「继续播放 / 打开播放器」这组动作。
///
/// 从 `LyricsWindowView`(停播页 `idleWelcomeView` / `IdleStandbyView` 的回调)原样抽出来,
/// 因为灵动岛没有曲目时的 hover 展开卡(`NotchLyricsView.idleExpandedPanel`)要放同一颗「继续播放」
/// —— 两处各写一份"AM 三段式 → 兜底激活 App"必然漂(这个仓库为同类漂移付过几次账)。逻辑一个字没改,
/// 歌词窗口那三个成员现在只是转发到这里。
@MainActor
enum IdlePlaybackActions {
    /// 停播态该指哪家播放器:恰好一个具体播放器就用它;「自动识别」、或者多选后同时勾了两个以上
    /// 具体播放器(没有唯一答案,跟纯 auto 归为同一类)时,用「上次播放」那首的播放器
    /// (`PlaybackPlayerPreference.lastPlayedPlayerBundleID`,跟停播页显示的那首同一拍落盘,测试播放不算);全新用户兜底 Apple Music。
    static var player: PlaybackPlayer { resolve(PlaybackPlayerPreference.lastPlayedPlayerBundleID()) }

    /// 「切换到播放器」指哪家:在放时是正在放的这家(测试播放也算),停播后是最后认下来的那家(`np:lastPlayerBundleID`)。
    /// 判据同 `player`,只是不跟「上次播放」那首走。
    static var currentOrLastPlayer: PlaybackPlayer { resolve(UserDefaults.standard.string(forKey: "np:lastPlayerBundleID")) }

    private static func resolve(_ bundleID: String?) -> PlaybackPlayer {
        if let only = PlaybackPlayerPreference.soleExplicitPlayer { return only }
        if let bundleID, let p = PlaybackPlayer.allCases.first(where: { $0 != .auto && $0.bundleIdentifier == bundleID }) {
            return p
        }
        return .appleMusic
    }

    /// 有没有真的「继续播放」可给:AM / Spotify 有 AppleScript(AM = 三段式,Spotify 自带恢复上下文);酷狗、QQ、网易云、
    /// Pine 按它菜单里的播放 / 暂停、foobar2000 按 Play,冷启动后按也放上次那首(`resumeViaMenu`);洛雪直接发给它本体。reAMP、VOX、汽水一启动就
    /// 自己跳到前台,Kaset 冷启动后不到前台开不了播(隐藏或不激活启动时内嵌网页播放器一直停在加载,见 02 章决策 190),都不给;别的只能「打开」。
    /// 最近那份会话是 iPad 版报的(`PlayerProcess.sessionIsOtherClient`)也不给:它没有本体那份菜单,按了会把本体放起来。
    /// Pear Desktop 开着、本机接口能用时给,直接经接口开播;它冷启动时自己跳到前台,没开着时只给「打开」(02 章决策 228)。
    /// Swinsian 同理:开着时发它的脚本 `play`,冷启动会自己跳到前台,没开着只给「打开」(02 章决策 241)。
    /// 酷我同理:开着时按它菜单里的播放(`resumeViaMenu`),隐藏不激活启动它照样跳到前台,没开着只给「打开」(02 章决策 263)。
    /// Cog 同理:开着时按它菜单里的播放 / 暂停(停住时放列表里选中的那一行),没开着只给「打开」(02 章决策 275)。
    /// IINA 同理:开着时让它在后台重新打开上次关窗口时放的那个文件(`IINAControls.resume`,有续播记录的接着放),冷启动会自己跳到前台,
    /// 没开着只给「打开」;不按它的菜单(菜单项不在前台时灰着,按不了,02 章决策 316)。
    /// any-listen 同理:它没有脚本字典、没有本机接口,开着时经 media-control 发裸 `play`(`resumeAnyListenPlayback`),
    /// 没开着只给「打开」。它的 mediaSession 注册了 play 处理器,实测能从暂停起放。
    /// VLC 同理:开着时发它的脚本,没在放才按 `play`(它是切换,`resumeVLCPlayback`),没开着只给「打开」。
    /// 波点同理:开着时按播放条上的播放键;冷启动停在一首新推荐的歌上、不接上次那首,没开着只给「打开」(02 章决策 388)。
    /// Plexamp 不给:停播页只在它整个列表放完、撤掉会话时出现,这时它已清掉播放队列,接口发 play 也放不起来(02 章决策 242)。
    static func canResume(_ player: PlaybackPlayer) -> Bool {
        guard !PlayerProcess.sessionIsOtherClient(bundleID: player.bundleIdentifier) else { return false }
        return switch player {
        case .appleMusic, .spotify, .kugou, .qqMusic, .netease, .pinePlayer, .foobar2000, .lxMusic: true
        case .pearDesktop: PearDesktopAPI.shared.canControl()
        case .swinsian, .kuwo, .cog: PlayerProcess.pid(bundleID: player.bundleIdentifier) != nil
        case .iina: IINAControls.resumableFile() != nil
        case .anyListen, .vlc, .bodian: PlayerProcess.pid(bundleID: player.bundleIdentifier) != nil
        default: false
        }
    }

    /// 正在「继续播放」的播放器。冷启动要等几秒,这期间再点一次不另起一轮:两轮各按一次播放 / 暂停会停在暂停。
    private static var resuming: Set<PlaybackPlayer> = []

    /// 「继续播放」:AM 走三段式(裸 play → 上次那首 → 都不行),Spotify 自带恢复;任何失败都兜底把
    /// 播放器 App 带到前台 —— 点了必须有可见反应(实测"点了没反应":裸 play 对空队列
    /// 静默 no-op)。
    static func resume(player: PlaybackPlayer) {
        guard !resuming.contains(player) else { return }
        resuming.insert(player)
        let lastTitle = UserDefaults.standard.string(forKey: "np:lastTrackTitle")
        let lastArtist = UserDefaults.standard.string(forKey: "np:lastTrackArtist")
        Task.detached(priority: .userInitiated) {
            var ok = false
            switch player {
            case .appleMusic:
                if await MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: true) {
                    ok = MusicPlaybackController.resumePlayback(
                        lastTitle: lastTitle, lastArtist: lastArtist)
                }
            case .spotify:
                ok = MusicPlaybackController.resumeSpotifyPlayback()
            case .kugou, .qqMusic, .netease, .pinePlayer, .foobar2000, .kuwo, .cog:
                ok = await resumeViaMenu(player)
            case .lxMusic:
                ok = LXMusicOpenAPI.shared.sendDirect("play", arguments: [])
            case .pearDesktop:
                ok = PearDesktopAPI.shared.play()
            case .swinsian:
                ok = MusicPlaybackController.resumeSwinsianPlayback()
            case .iina:
                ok = await IINAControls.resume()
            case .anyListen:
                ok = MusicPlaybackController.resumeAnyListenPlayback()
            case .vlc:
                ok = MusicPlaybackController.resumeVLCPlayback()
            case .bodian:
                ok = BodianControls.press(.playPause) == .pressed
            default:
                ok = false
            }
            await MainActor.run {
                resuming.remove(player)
                if !ok { openPlayerApp(player) }
            }
        }
    }

    /// 没开着就后台启动(不激活、隐藏窗口),等菜单出现再按播放 / 暂停。冷启动到菜单出现:Pine 约 2 秒、QQ 约 4 秒、酷狗约
    /// 6 秒、网易云约 12 秒,最多等 25 秒。停播页说明它这时没在放,按一下就是开播。标题随状态变的(QQ、网易云、酷我)按完读回标题确认
    /// 放起来了:网易云菜单刚出现时按了常不接,隔 2 秒还没放就再按,最多按 4 次。
    nonisolated static func resumeViaMenu(_ player: PlaybackPlayer) async -> Bool {
        guard await launchHiddenIfNeeded(player) else { return false }
        let deadline = Date().addingTimeInterval(25)
        var presses = 0
        func playing() -> Bool? {
            PlaybackMenuControl.playPauseTitle(for: player).flatMap { PlaybackMenuControl.showsPlaying(menuTitle: $0, player: player) }
        }
        while true {
            if presses > 0 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                switch playing() {
                case false?: guard presses < 4, Date() < deadline else { return false }
                default: return true
                }
            }
            let outcome = PlaybackMenuControl.pressStart(for: player)
            if outcome == .pressed {
                // foobar2000 列表是空的时候按了 Play 也还停着:隔一会儿 Stop 还打勾就算没放起来,交给调用方打开它。
                if PlaybackMenuControl.isStopped(for: player) != nil {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return PlaybackMenuControl.isStopped(for: player) == false
                }
                guard PlaybackMenuControl.titleShowsState(player) else { return true }
                presses += 1
                continue
            }
            guard outcome == .playerNotRunning || outcome == .menuUnavailable, Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// 没开着就后台启动(不激活、隐藏窗口)。开着、启动成了为 true。
    nonisolated static func launchHiddenIfNeeded(_ player: PlaybackPlayer) async -> Bool {
        guard PlayerProcess.pid(bundleID: player.bundleIdentifier) == nil else { return true }
        guard let url = PlayerBundleAliases.applicationURL(forBundleID: player.bundleIdentifier, includingOtherClients: false, launching: true) else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        if player == .pinePlayer { configuration.arguments = PineMenuControl.hiddenLaunchArguments }
        return (try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) != nil
    }

    /// 最近那份会话是 iPad 版报的就开它。
    static func openPlayerApp(_ player: PlaybackPlayer) {
        let id = PlayerProcess.otherClient(reporting: MediaControlClient.reportingClient(forBundleID: player.bundleIdentifier))
            ?? player.bundleIdentifier
        guard let url = PlayerBundleAliases.applicationURL(forBundleID: id, launching: true) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
