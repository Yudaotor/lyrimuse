import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// 本机播放器的播放控制。正常焦点保留现有脚本或 media-control 通路;失焦时只用实际回退目标的定向通路。
// Apple Music / Spotify / Kaset / VOX 用 AppleScript,QQ / 网易云只用已验证的三个 AX 菜单动作。
// 没有可用的定向通路时不发全局控制。命令工作在串行后台队列,失败反馈和完成通知回到主线程。
public enum MusicPlaybackController {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "playback-control")

    /// 控制未发出时调(主线程)。权限缺失与其它失败分别展示,不由 UI 重新猜控制路由。
    public enum WithheldReason: Equatable, Sendable {
        case unavailable
        case accessibilityPermissionRequired
    }
    public nonisolated(unsafe) static var onControlWithheld: (@MainActor @Sendable (WithheldReason) -> Void)?

    /// 普通通路回报已排入既有命令队列;菜单通路等待 AXPress 结果。失败不驱动乐观状态。
    public typealias Completion = @MainActor @Sendable (ControlRoute?) -> Void

    /// 播放 / 暂停送出之后,观感层(`PlaybackCoordinator.isPlayingSmoothed`)该显示在放还是停。按界面此刻显示的翻,不按真值翻:
    /// 快速连按两下时第二下真值还没回读。菜单通路要等按下去才回报,这期间真值已经变了(回读先到)就跟真值,不再翻一次。
    /// 纯函数,selftest 覆盖。
    public static func shownPlayingAfterPlayPause(route: ControlRoute, shown: Bool, truthAtTap: Bool, truthNow: Bool) -> Bool {
        if case .menuAccessibility = route, truthNow != truthAtTap { return truthNow }
        return !shown
    }

    /// `resumeOnly`:屏上停着、播放器可能已经自己放起来(见 `LocalPlaybackSource.endPausedSeekHold`),走 media-control 时发「播放」。
    @MainActor
    public static func playPause(resumeOnly: Bool = false, completion: Completion? = nil) {
        // 模拟播放(`PlaybackSimulation`)时停 / 放的是模拟那一份,不发给真实播放器;上一首 / 下一首 / 跳转同理不发。
        if PlaybackSimulation.togglePlaying() {
            LocalPlaybackSource.shared.simulationChanged()
            completion?(nil)
            return
        }
        dispatch(appleScript: #"tell application "Music" to playpause"#,
                 spotifyScript: #"tell application "Spotify" to playpause"#,
                 kasetScript: #"tell application "Kaset" to playpause"#,
                 voxScript: #"tell application "VOX" to playpause"#,
                 mediaControlCommand: "toggle-play-pause", sentAs: resumeOnly ? "play" : nil, completion: completion)
    }

    @MainActor
    public static func nextTrack(completion: Completion? = nil) {
        guard !PlaybackSimulation.isActive else {
            logger.notice("simulation: next-track not sent to the player")
            completion?(nil)
            return
        }
        guard !LocalPlaybackSource.shared.blockedCommands.contains(.next) else {
            // 先调再交:写进 `completion?(…)` 的括号里,没传 completion 时整句不求值,提示音和日志都没有。
            let route = withhold("next-track", reason: "the player marks it as unavailable")
            completion?(route)
            return
        }
        dispatch(appleScript: #"tell application "Music" to next track"#,
                 spotifyScript: #"tell application "Spotify" to next track"#,
                 kasetScript: #"tell application "Kaset" to next track"#,
                 voxScript: #"tell application "VOX" to next"#,
                 mediaControlCommand: "next-track", completion: completion)
    }

    @MainActor
    public static func previousTrack(completion: Completion? = nil) {
        guard !PlaybackSimulation.isActive else {
            logger.notice("simulation: previous-track not sent to the player")
            completion?(nil)
            return
        }
        guard !LocalPlaybackSource.shared.blockedCommands.contains(.previous) else {
            // 先调再交:写进 `completion?(…)` 的括号里,没传 completion 时整句不求值,提示音和日志都没有。
            let route = withhold("previous-track", reason: "the player marks it as unavailable")
            completion?(route)
            return
        }
        dispatch(appleScript: #"tell application "Music" to previous track"#,
                 spotifyScript: #"tell application "Spotify" to previous track"#,
                 kasetScript: #"tell application "Kaset" to previous track"#,
                 voxScript: #"tell application "VOX" to previous"#,
                 mediaControlCommand: "previous-track", completion: completion)
    }

    /// 「喜欢」这件事只有 Apple Music 有——QQ 音乐/网易云音乐没有 AppleScript 支持,
    /// media-control 走的系统级 MediaRemote 也只有播放控制、没有"收藏"这个概念。所以下面
    /// 这两个函数不走 dispatch 的双后端分派,只发 AppleScript;调用方负责先确认当前播放器
    /// 确实是 Apple Music、以及自动化权限已经拿到(跟上面几个动作同一个约定)。
    ///
    /// 属性名在不同 macOS 上不一样。这台 macOS 27 的 Music.app 脚本字典里已经没有
    /// `loved` 了,同一个属性(四字符码都是 `pLov`)改名成了 `favorited`;而更早的系统上
    /// 只有 `loved`。
    /// 订正(真机实测):这段注释原来断言"字典里不存在的属性会让整段编译失败、
    /// on error 轮不到执行"——那只对 `shuffle enabled` 这类**多词术语**成立;`favorited`/
    /// `loved` 这种单字标识符编译期会被当变量放行,错误留到**运行期**(-2753),`try` 接得住。
    /// 所以 extendedControlsState 的合并脚本能用 try 嵌套一趟搞定双候选;这里的两段式
    /// 调用保留给单项回读路径,行为不变。
    private static let favoritedPropertyNames = ["favorited", "loved"]

    /// 读当前曲目的"喜欢"状态。读不到(不是 Apple Music / 没权限 / 当前没有曲目 / 两个
    /// 属性名都不认)时返回 nil,调用方据此决定要不要显示这个按钮。
    ///
    /// 会阻塞到子进程结束,**不要在主线程调用**。
    public static func favoritedState() -> Bool? {
        for name in favoritedPropertyNames {
            // 喜欢之后十几秒的对账、换歌回读都从后台调,不查授权:Music 已经退了的话别把它拉起来。
            guard let out = runAppleScriptCapturing(
                musicRunningGuard + #"tell application "Music" to get \#(name) of current track"#
            ) else { continue }
            switch out.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "true": return true
            case "false": return false
            default: continue
            }
        }
        return nil
    }

    /// 设置当前曲目的"喜欢"状态。跟上面同一套属性名兜底。
    ///
    /// 返回值 = 指令有没有被接受(osascript 正常退出)。调用方**应该据此决定要不要回读**:
    /// 见 setPlaybackMode 的注释,Music.app 的 getter 会滞后于 setter,写完马上读会读到旧值。
    @discardableResult
    public static func setFavorited(_ value: Bool) -> Bool {
        for name in favoritedPropertyNames {
            if runAppleScriptCapturing(
                #"tell application "Music" to set \#(name) of current track to \#(value)"#
            ) != nil {
                return true
            }
        }
        return false
    }

    /// 把当前曲目加进资料库。Apple Music 专属(调用方约定同 setFavorited:先确认播放器
    /// 是 Apple Music、权限已拿到)。流媒体曲目唯一可行的路 = `duplicate current track
    /// to source 1`(实机验证:对正在播的订阅曲目成功入库;命令不返回新副本
    /// 的引用,这里也不需要)。个别内容类型在部分系统上要退到 library playlist(用类引用
    /// `library playlist 1`,不能用名字 "Library"——中文系统叫「资料库」),try 兜底一趟。
    /// 补充实测:来自共享播放列表源的 `shared track` 走 source 1 会报
    /// -10006,由 library playlist 1 兜底接住;曲目已在资料库时整个 duplicate 是
    /// **静默 no-op**(不报错、不产生重复条目)。所以返回 true ≠ 真的新增了 ——
    /// 要确认"点完之后确实在库",用 currentTrackIsInLibrary() 读回。
    ///
    /// 会阻塞到子进程结束,**不要在主线程调用**。
    @discardableResult
    public static func addCurrentTrackToLibrary() -> Bool {
        runAppleScriptCapturing(#"""
        tell application "Music"
            try
                duplicate current track to source 1
            on error
                duplicate current track to library playlist 1
            end try
            return "ok"
        end tell
        """#) != nil
    }

    /// 当前曲目是否已在资料库(只读)。Music 的 AppleScript 对流媒体 current track 没有
    /// "是否在库"的直连属性,按元数据在 library playlist 1 里数匹配是唯一可行路:
    /// 歌名+歌手+专辑(专辑空则退成 歌名+歌手)。专辑参与匹配是为了不把"同曲不同专辑
    /// 版本"误判成已在库 —— AM 自己把它们当两条曲目。whose 子句只认字符串变量,
    /// 不能内联 `name of t`(实测报 -1728)。
    /// nil = 查不出来(无曲目/权限被拒/超时)。Apple Music 专属;不要在主线程调用。
    public static func currentTrackIsInLibrary() -> Bool? {
        guard let out = runAppleScriptCapturing(#"""
        tell application "Music"
            set t to current track
            set tName to name of t
            set tArtist to artist of t
            set tAlbum to album of t
            if tAlbum is not "" then
                return (count of (every track of library playlist 1 whose name is tName and artist is tArtist and album is tAlbum)) > 0
            end if
            return (count of (every track of library playlist 1 whose name is tName and artist is tArtist)) > 0
        end tell
        """#) else { return nil }
        if out.contains("true") { return true }
        if out.contains("false") { return false }
        return nil
    }

    /// 把当前曲目从资料库删除。匹配口径与 currentTrackIsInLibrary() 完全同一套
    /// (歌名+歌手+专辑,专辑空才退成两字段 —— 专辑对不上时**不**退:库里另一个专辑的同名版本
    /// 是别的曲目,退过去删的就是它),删匹配的第一条 —— delete 作用在 library
    /// playlist 上就是从资料库整个移除(区别于从普通歌单移除)。没匹配时脚本报错→
    /// 返回 false。Apple Music 专属,调用方约定同上;不要在主线程调用。
    ///
    /// `expectedName`:点下去那一刻界面上的歌名。脚本跑起来时 Music 的当前曲目已经换了(切歌、
    /// 队列自动往下走)就不删 —— 不然删掉的是用户根本没选的那首。nil = 不校验。
    @discardableResult
    public static func removeCurrentTrackFromLibrary(expectedName: String? = nil) -> Bool {
        // 给了歌名却是空的(界面这一刻没有歌名)就不删:核对不了,删掉的可能不是用户选的那首。
        if let expectedName, expectedName.isEmpty { return false }
        return runAppleScriptCapturing(removeFromLibraryScript(expectedName: expectedName)) != nil
    }

    /// 「从资料库移除」的脚本。公开只为 selftest 能对它做文本断言。
    ///
    /// 删是不可恢复的(播放次数、评分、所在歌单一起没了),所以认身份要准:
    /// 1. 先按当前曲目的 **persistent ID** 在资料库里找 —— 这是资料库自己的唯一身份,不会有歧义;
    /// 2. 找不到(当前曲目是从目录页播的、不是资料库那一条)才按元数据兜底,而且收紧:专辑名为空不删;
    ///    歌名、歌手、专辑**区分大小写**逐字相同(`whose` 本身不区分大小写,在脚本里再比一遍)的必须**恰好一条**;
    ///    时长差在 1 秒以内。原来按「歌名 + 歌手(+ 专辑)」删第一条匹配,资料库里另一张专辑的同名录音会被删掉。
    public static func removeFromLibraryScript(expectedName: String?) -> String {
        #"""
        tell application "Music"
            set t to current track
            set tName to name of t
        """# + currentTrackNameGuard(expectedName) + #"""

            set tPID to persistent ID of t
            set byID to (every track of library playlist 1 whose persistent ID is tPID)
            if (count of byID) is 1 then
                delete (item 1 of byID)
                return "ok"
            end if
            set tArtist to artist of t
            set tAlbum to album of t
            if tAlbum is "" then error "no album to confirm the library entry"
            set tDur to duration of t
            set cands to (every track of library playlist 1 whose name is tName and artist is tArtist and album is tAlbum)
            set exact to {}
            considering case
                repeat with c in cands
                    if (name of c) is tName and (artist of c) is tArtist and (album of c) is tAlbum then set end of exact to (contents of c)
                end repeat
            end considering
            if (count of exact) is not 1 then error "not exactly one matching library entry"
            set m to item 1 of exact
            set d to (duration of m) - tDur
            if d > 1 or d < -1 then error "library entry duration does not match"
            delete m
            return "ok"
        end tell
        """#
    }

    /// 恢复播放(歌词窗口欢迎态「继续播放」,Apple Music)。 裸 `play` 对空队列是
    /// **静默 no-op**(实测:stopped 态发 play,state 仍 stopped——Music 停播/
    /// 重启后队列是空的,没有"上次上下文"可恢复)。三段式:①裸 play(接住"有队列只是
    /// 停了");②读回仍没在播 → 在资料库找上次播的那首(调用方从 UserDefaults 记录里给)
    /// 直接播,资料库上下文会自然续播后面的歌;③都不行返回 false,调用方兜底激活 App。
    /// 曲名/歌手是外部数据,拼进 AppleScript 前必须转义引号/反斜杠。不要在主线程调用。
    public static func resumePlayback(lastTitle: String?, lastArtist: String?) -> Bool {
        _ = runAppleScriptCapturing(#"tell application "Music" to play"#)
        if let state = runAppleScriptCapturing(#"tell application "Music" to player state as text"#),
           state.contains("playing") {
            return true
        }
        guard let title = lastTitle, !title.isEmpty else { return false }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }
        var whose = "name is \"\(esc(title))\""
        if let artist = lastArtist, !artist.isEmpty {
            whose += " and artist is \"\(esc(artist))\""
        }
        return runAppleScriptCapturing("""
        tell application "Music"
            play (first track of library playlist 1 whose \(whose))
            return "ok"
        end tell
        """) != nil
    }

    /// Spotify 的「继续播放」:它的 `play` 自带恢复上次上下文(重启后也能续),一条就够。
    /// 首次调用会触发一次对 Spotify 的自动化授权弹窗。不要在主线程调用。
    @discardableResult
    public static func resumeSpotifyPlayback() -> Bool {
        runAppleScriptCapturing(#"tell application "Spotify" to play"#) != nil
    }

    /// 「减少推荐」。UI 里的 Suggest Less 就是老的 Dislike,AppleScript 属性一直叫
    /// `disliked`(iTunes 12.5 起,实机验证可写)。Apple Music 专属,
    /// 调用方约定同上;不要在主线程调用。
    ///
    /// `expectedName`:同 `removeCurrentTrackFromLibrary`,当前曲目已经换了就不改。
    @discardableResult
    public static func setDisliked(_ value: Bool, expectedName: String? = nil) -> Bool {
        runAppleScriptCapturing(#"""
        tell application "Music"
            set t to current track
            set tName to name of t
        """# + currentTrackNameGuard(expectedName) + #"""

            set disliked of t to \#(value)
            return "ok"
        end tell
        """#) != nil
    }

    /// 接在 `set tName to name of t` 后面的一行(自带前置换行:多行字面量的最后一行不带换行符,
    /// 后半段字面量以空行开头):歌名对不上就报错,脚本到此为止、返回 nil。
    /// AppleScript 的字符串比较默认不分大小写。歌名是外部数据,拼进去之前转义引号 / 反斜杠。
    static func currentTrackNameGuard(_ expectedName: String?) -> String {
        guard let name = expectedName, !name.isEmpty else { return "" }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\n    if tName is not \"\(escaped)\" then error \"current track changed\""
    }

    /// 「减少推荐」当前值(只读,给菜单状态行回显用)。nil = 查不出来。
    /// Apple Music 专属;不要在主线程调用。
    public static func currentTrackDisliked() -> Bool? {
        guard let out = runAppleScriptCapturing(
            #"tell application "Music" to get disliked of current track"#
        ) else { return nil }
        if out.contains("true") { return true }
        if out.contains("false") { return false }
        return nil
    }

    /// 在 Music.app 里定位并选中当前曲目(reveal),顺带把 Music 带到前台 —— 「在 Music
    /// 中显示」。流媒体曲目实测可用。Apple Music 专属;不要在主线程调用。
    @discardableResult
    public static func revealCurrentTrack() -> Bool {
        runAppleScriptCapturing(#"""
        tell application "Music"
            reveal current track
            activate
        end tell
        """#) != nil
    }

    /// 「在 Spotify 中显示」的取数半步:当前曲目的 `spotify url`(`spotify:track:<id>` /
    /// `spotify:ad:…` / `spotify:local:…`)。Spotify 的脚本字典没有 AM 那样的 `reveal`(只有会从头重播的
    /// `play track`),定位靠它注册的 `spotify` URL scheme:App 侧拿这个 URI 经 `SpotifyURI.deepLink` 转成
    /// 深链交给 LaunchServices 打开,客户端跳到曲目页(见 lyrimuse/SpotifyReveal.swift)。
    /// Spotify 没在跑 / 没曲目 / 权限被拒 → nil。不要在主线程调用。
    public static func spotifyCurrentTrackURI() -> String? {
        guard let out = runAppleScriptCapturing(
            spotifyRunningGuard + #"tell application "Spotify" to return (spotify url of current track) as text"#
        ) else { return nil }
        let uri = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return uri.isEmpty ? nil : uri
    }

    /// 播放模式。Music.app 那边是**两个互相独立的属性** —— `shuffle enabled`(布尔)和
    /// `song repeat`(off/one/all)。这里把它们收成用户熟悉的一个三档循环。
    ///
    /// 所有组合都得能读出一档来:用户完全可能绕过我们、直接在 Music.app 里调那两个开关,
    /// 所以 current 是个**全函数**,优先级 单曲循环 > 随机 > 列表循环 > 列表。
    public enum MusicPlaybackMode: String, CaseIterable, Sendable {
        case list
        case shuffle
        case repeatOne
        /// 列表循环(Music.app `song repeat = all`)。补上:AM 的循环键是三态
        /// 关→全部→单曲,此前这一档被解析塌缩成 list —— 用户在 Music.app 开着整张循环,
        /// 我们的循环键却是灰的,还没法从 UI 点出这一档。
        case repeatAll

        /// 循环键点一下之后的档位:关 → 列表循环 → 单曲循环 → 关;够不到单曲循环的播放器(Spotify)列表循环之后直接回关,
        /// 没有列表循环的播放器(QQ 音乐)关之后直接到单曲循环。随机开着时点循环,也从关的下一档起(两颗键互斥)。
        ///
        /// Spotify 够不到单曲循环:它的 AppleScript 字典里只有 `repeating`(布尔),App 内部虽然有三态,脚本接口只暴露开/关。
        /// 与其让按钮点到一个落不了地的档位,不如在这个播放器上就只有两态。
        public func nextRepeat(allowsRepeatOne: Bool, allowsRepeatAll: Bool = true) -> MusicPlaybackMode {
            switch self {
            case .repeatAll: return allowsRepeatOne ? .repeatOne : .list
            case .repeatOne: return .list
            case .list, .shuffle: return allowsRepeatAll ? .repeatAll : (allowsRepeatOne ? .repeatOne : .list)
            }
        }
    }

    /// 这个播放器此刻能切到哪几档(列表一直能)。Apple Music、Kaset 三样都有;Spotify 看它自己报的能力位
    /// (`shuffling enabled` / `repeating enabled`,跟账号和播放上下文走),单曲循环一律没有 —— 脚本里 `repeating` 只是开关。
    public struct PlaybackModeOptions: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let shuffle = PlaybackModeOptions(rawValue: 1 << 0)
        public static let repeatAll = PlaybackModeOptions(rawValue: 1 << 1)
        public static let repeatOne = PlaybackModeOptions(rawValue: 1 << 2)
        public static let all: PlaybackModeOptions = [.shuffle, .repeatAll, .repeatOne]

        /// 有没有循环键:列表循环、单曲循环有一样就有。
        public var canRepeat: Bool { contains(.repeatAll) || contains(.repeatOne) }

        /// 能不能切到这一档。
        public func allows(_ mode: MusicPlaybackMode) -> Bool {
            switch mode {
            case .list: return true
            case .shuffle: return contains(.shuffle)
            case .repeatAll: return contains(.repeatAll)
            case .repeatOne: return contains(.repeatOne)
            }
        }

        /// 要切到 `target` 时实际写的那一档:够不到的档落到列表。
        public func resolving(_ target: MusicPlaybackMode) -> MusicPlaybackMode {
            allows(target) ? target : .list
        }
    }

    /// 读回来的播放模式,连同这个播放器此刻能切哪几档。
    public struct PlaybackModeState: Equatable, Sendable {
        public let mode: MusicPlaybackMode
        public let options: PlaybackModeOptions

        public init(mode: MusicPlaybackMode, options: PlaybackModeOptions) {
            self.mode = mode
            self.options = options
        }
    }

    /// 设模式时要写的那一档,连同这个播放器能切哪几档。`known` 是上次读到的能切哪几档,nil 表示上次没读到
    /// (锁屏、播放器窗口关着):这时当场 `reread` 一次再按它判,别把要的档按空集合降成列表;重读也没读到回 nil,这次不写。
    /// `known` 不为 nil 时不调 `reread`。见 02 章决策 265。
    public static func playbackModeWrite(_ target: MusicPlaybackMode, known: PlaybackModeOptions?,
                                         reread: () -> PlaybackModeState?) -> PlaybackModeState? {
        guard let options = known ?? reread()?.options else { return nil }
        return PlaybackModeState(mode: options.resolving(target), options: options)
    }

    /// 这个播放器支不支持「播放模式 / 音量」这两组扩展控制。
    ///
    /// Apple Music 和 Spotify 有可写的 AppleScript 属性,Kaset 有切换随机 / 循环、设音量的命令,VOX 有可写的循环和音量(没有随机);QQ 音乐只有模式,走它菜单栏
    /// 「播放模式」那三项(`QQMusicMenuControl`,要辅助功能权限),没有音量;Amazon Music 只有模式,按它播放条上的键、读它的日志
    /// (`AmazonMusicModeControl`);Reamp 只有随机和列表循环,按它菜单栏 Play 里的两个开关(`ReampMenuControl`);Pine Player 只有循环,
    /// 按它菜单栏「重复模式」子菜单(`PineMenuControl`);foobar2000 有随机和两种循环,按它菜单栏「Order」子菜单(`FoobarMenuControl`),
    /// 音量读写它窗口里的滑块(`FoobarVolume`);Pear Desktop 开着本机接口时有随机、循环和音量(`PearDesktopAPI`);Swinsian 的随机、
    /// 两种循环和音量都是可写的脚本属性;Plexamp 的两种循环和音量走它的本机播放器接口(`PlexampPlayerAPI`,随机没接);Audirvana 的
    /// 随机、两种循环和音量读写它主窗口播放条上的控件(`AudirvanaControls`);酷我只有模式,按它窗口播放条上那颗四档轮转的模式键
    /// (`KuwoModeControl`),音量读不出来、不接;Cog 的随机、两种循环按它菜单栏「Playlist」里的两个子菜单(`CogMenuControl`),
    /// 音量读它窗口里的滑块、按它「Control」菜单里的 Volume Up / Down 逐下调(`CogVolume`);IINA 只有两种循环,读菜单的勾、按它音乐模式
    /// 窗口里的循环键(`IINAControls`),随机读不出、音量写不进,不接;any-listen 的播放顺序读它的 config.json、按它网页播放条上的
    /// 播放顺序键写(`AnyListenControls`),音量只读(`PlaybackCoordinator` 里灰着的音量胶囊);VLC 的音量走脚本的 `audio volume`,
    /// 随机、两种循环按它菜单栏「播放」里的三项(`VLCMenuControl`,已有辅助功能权限才读得到);ytm-rs 开着遥控接口时有随机、
    /// 两种循环和音量(`YtmRsRemote`);波点的模式读它的偏好、按它播放条上的模式键(`BodianControls`),音量不接。网易云、酷狗等没有
    /// .sdef(不可脚本化),而
    /// media-control 走的系统级 MediaRemote 只有播放控制 —— 对它们只能不显示这些控件(各家实测见 07 章决策 130)。
    public static func supportsExtendedControls(_ player: PlaybackPlayer) -> Bool {
        player == .appleMusic || player == .spotify || player == .kaset || player == .qqMusic || player == .amazonMusic
            || player == .reamp || player == .lxMusic || player == .vox || player == .pinePlayer || player == .foobar2000
            || player == .pearDesktop || player == .swinsian || player == .plexamp || player == .audirvana || player == .kuwo
            || player == .cog || player == .iina || player == .anyListen || player == .vlc || player == .ytmRs || player == .bodian
    }

    /// 这个播放器的循环档位里有没有「单曲循环」。见 MusicPlaybackMode.nextRepeat。
    public static func supportsRepeatOne(_ player: PlaybackPlayer) -> Bool {
        player == .appleMusic || player == .kaset || player == .qqMusic || player == .amazonMusic || player == .vox
            || player == .pinePlayer || player == .foobar2000 || player == .pearDesktop || player == .swinsian || player == .plexamp
            || player == .audirvana || player == .kuwo || player == .cog || player == .iina || player == .anyListen || player == .vlc
            || player == .ytmRs || player == .bodian
    }

    /// 这个播放器有没有「喜欢」:Apple Music(收藏)、Kaset(YouTube Music 的赞)、QQ 音乐、网易云音乐和酷狗音乐(菜单栏「喜欢歌曲」)、
    /// Amazon Music(加进资料库)、汽水音乐(底部播放条那颗心)、洛雪音乐(「我的收藏」)、Pear Desktop(本机接口的赞)、
    /// MyGo Music(本机曲目的喜欢,插件音源读不到、不显示)、酷我音乐(「我喜欢听」)、any-listen(「我喜欢」列表,按它播放条上的收藏键写)、
    /// ytm-rs(遥控接口的赞,开着才有)、波点音乐(「我喜欢」,登录了才有,按它播放条上那颗心写)。
    public static func supportsFavorite(_ player: PlaybackPlayer) -> Bool {
        player == .appleMusic || player == .kaset || player == .qqMusic || player == .netease || player == .kugou
            || player == .amazonMusic || player == .soda || player == .lxMusic || player == .pearDesktop || player == .mygoMusic
            || player == .kuwo || player == .anyListen || player == .ytmRs || player == .bodian
    }

    /// 「喜欢」不走脚本接口、读的是别处的播放器:菜单栏那一项(`MenuTitleFavorite`,酷狗是播放条那颗心)、Amazon 的日志加资料库、
    /// 汽水的界面、MyGo 的本地库(换歌后要等这一首对上开着的文件才认得出是哪个文件)、酷我的 `cloud.db`(菜单按的是它此刻那首)、
    /// any-listen 和波点的库(按的是它们播放条上此刻那首的收藏键)。
    /// 换歌后那份状态要过一会儿才换成新那首的(网易云实测 0.16~0.27 秒),这段时间里读、写都按 `favoriteSettleSeconds` 往后推。
    /// 见 07 章决策 147。
    public static func favoriteSettlesAfterTrackChange(_ player: PlaybackPlayer) -> Bool {
        player == .qqMusic || player == .netease || player == .kugou || player == .amazonMusic || player == .soda
            || player == .mygoMusic || player == .kuwo || player == .anyListen || player == .bodian
    }

    /// 按了「喜欢」没生效(没登录等)这一首藏起心、不再按:上面那几家(波点除外:窗口被整扇盖住、弹着会员浮层时按不了,露出来就按得了),加上 Pear Desktop(登出后本机接口照报没赞、赞的请求不理)
    /// 和 ytm-rs(没登录时遥控接口的赞同样不理)。见 07 章决策 147、193。
    public static func hidesFavoriteWhenWriteIgnored(_ player: PlaybackPlayer) -> Bool {
        (favoriteSettlesAfterTrackChange(player) && player != .bodian) || player == .pearDesktop || player == .ytmRs
    }

    /// 快捷键「喜欢」等写入有了结果再提示:写入是本机接口一来一回、几毫秒就知道成没成的(Pear Desktop、ytm-rs),没成提示不支持。
    /// 其余照旧先提示,写入要等标题翻、等滞后的不拖慢提示。见 07 章决策 193。波点窗口被整扇盖住时按不了(`BodianControls.paints`),
    /// 先提示就会报错结果,等它 0.4 秒左右落库。
    public static func shortcutAwaitsFavoriteWrite(_ player: PlaybackPlayer) -> Bool {
        player == .pearDesktop || player == .ytmRs || player == .bodian
    }

    /// 换歌后多久那份状态才算换成了新那首的。
    public static let favoriteSettleSeconds: TimeInterval = 1

    /// 换歌后过多少秒各补读一次「喜欢」:头一次一定读,后面几次只在还读不到时读。波点的日志读不到时要等历史库写进这一首,
    /// 实测 0.2~5.7 秒。不用补读的播放器为空。
    public static func favoriteRereadSeconds(for player: PlaybackPlayer) -> [TimeInterval] {
        guard favoriteSettlesAfterTrackChange(player) else { return [] }
        return player == .bodian ? [favoriteSettleSeconds, 2, 3, 4, 6] : [favoriteSettleSeconds]
    }

    /// 换歌 `sinceTrackChange` 秒后要写「喜欢」,还得等多久;走脚本接口的播放器不用等。纯函数,selftest 覆盖。
    public static func favoriteWriteDelay(for player: PlaybackPlayer, sinceTrackChange: TimeInterval) -> TimeInterval {
        guard favoriteSettlesAfterTrackChange(player) else { return 0 }
        return max(0, favoriteSettleSeconds - sinceTrackChange)
    }

    /// 快捷键「喜欢」先回读再决定切不切。Lyrimuse 刚写过这一首时,读到的多半还是写之前那个值(Music.app 的 getter 实测
    /// 滞后约 9 秒),这段时间信自己写的那份,过了才认回读值。见 07 章决策 175。
    public static let favoriteReadbackLagSeconds: TimeInterval = 15

    /// 写完「喜欢」过了滞后期要不要回读对账、没生效就补写。只有 Apple Music:它的写入要好几秒才生效,期间反向再写一次会被吞掉。
    public static func reconcilesFavoriteAfterWrite(_ player: PlaybackPlayer) -> Bool {
        player == .appleMusic
    }

    /// 回读值 `readback` 要不要盖掉本地那份 `local`。`sinceLocalWrite`:Lyrimuse 上次给这一首写「喜欢」过去多少秒,没写过是 nil。
    /// 纯函数,selftest 覆盖。
    public static func adoptsFavoriteReadback(_ readback: Bool?, local: Bool?, sinceLocalWrite: TimeInterval?) -> Bool {
        guard let readback, readback != local else { return false }
        guard let sinceLocalWrite else { return true }
        return sinceLocalWrite >= favoriteReadbackLagSeconds
    }

    /// 快捷键「喜欢」回读和本地都没有这一首的状态(播放器没登录、读不到):不猜着去写,按不支持回报,界面上那颗心这时也藏着。
    /// 纯函数,selftest 覆盖。见 07 章决策 193。
    public static func shortcutFavoriteUnknown(readback: Bool?, local: Bool?) -> Bool {
        readback == nil && local == nil
    }

    /// 给这一首的写入还没落定时,界面的回读要不要跳过:那时读到的是写之前的值,会把刚点亮的心盖灭;没写成的那次写完会自己回读。
    /// 换歌后第一秒的补读正好跟推迟到那时的写入撞在一起,读别处状态的那几家都这样。纯函数,selftest 覆盖。
    /// 见 02 章决策 391、07 章决策 244。
    public static func favoriteRereadWaitsForWrite(_ player: PlaybackPlayer, writing: Bool) -> Bool {
        favoriteSettlesAfterTrackChange(player) && writing
    }

    /// 换歌后歌名先到、歌手过一会儿才补上的播放器(汽水约 0.5 秒):只补了歌手时还是同一首,换歌后这么多秒内点的「喜欢」跟着走。
    /// 别的播放器为 0。见 07 章决策 244。
    public static func favoriteLateArtistSeconds(for player: PlaybackPlayer) -> TimeInterval { player == .soda ? 2 : 0 }

    /// 曲目身份(「歌名|歌手」)从 `from` 变成 `to` 是不是只补上了歌手:歌名都是 `title`,离这个歌名换上不超过上面那几秒。
    /// 纯函数,selftest 覆盖。
    public static func isLateArtist(from: String, to: String, title: String, sinceTitleChange: TimeInterval, player: PlaybackPlayer) -> Bool {
        !title.isEmpty && from != to && from.hasPrefix(title + "|") && to.hasPrefix(title + "|")
            && sinceTitleChange < favoriteLateArtistSeconds(for: player)
    }

    /// 按播放器读当前曲目的「喜欢」状态;不支持、读不到返回 nil。会阻塞到子进程结束,不要在主线程调用。
    public static func favoritedState(for player: PlaybackPlayer) -> Bool? {
        switch player {
        case .appleMusic: return favoritedState()
        case .kaset: return kasetControls()?.liked
        case .qqMusic: return QQMusicMenuControl.readFavorited()
        case .netease: return NetEaseMenuControl.readFavorited()
        case .kugou: return KugouMenuControl.readFavorited()
        case .amazonMusic: return AmazonMusicFavoriteControl.readFavorited()
        case .soda: return SodaMusicControl.readFavorited()
        case .lxMusic: return LXMusicFavoriteControl.readFavorited()
        case .pearDesktop: return PearDesktopAPI.shared.liked()
        case .mygoMusic: return MyGoFavoriteControl.readFavorited()
        case .kuwo: return KuwoFavoriteControl.readFavorited()
        case .anyListen: return AnyListenControls.canWrite ? AnyListenPlayerInfo.readFavorited() : nil
        case .ytmRs: return YtmRsRemote.shared.liked()
        case .bodian: return BodianFavorite.readFavorited()
        default: return nil
        }
    }

    /// 按播放器设「喜欢」。Kaset 的 `like track` 是切换(赞过再按就取消,点了踩的按了变成赞),先看现在
    /// 是不是赞过再决定按不按;它没登录时不理这条命令,所以按完再读一次,不是要的样子就算没写成(调用方据此回读纠正)。
    /// `shown` 是点的时候屏上那一首的标签:这些播放器的「喜欢」都是对在放的那首按一下,已经换了就不写(`FavoriteTrackCheck`)。
    /// Apple Music 不核。
    @discardableResult
    public static func setFavorited(_ value: Bool, for player: PlaybackPlayer, shown: PlaybackStateFile.Tags? = nil) -> FavoriteWriteResult {
        switch player {
        case .appleMusic:
            return FavoriteWriteResult(landed: setFavorited(value))
        case .kaset:
            return setKasetFavorited(value, shown: shown)
        case .qqMusic:
            return QQMusicMenuControl.setFavorited(value, shown: shown)
        case .netease:
            return NetEaseMenuControl.setFavorited(value, shown: shown)
        case .kugou:
            return KugouMenuControl.setFavorited(value, shown: shown)
        case .amazonMusic:
            return AmazonMusicFavoriteControl.setFavorited(value, shown: shown)
        case .soda:
            return SodaMusicControl.setFavorited(value, shown: shown)
        case .lxMusic:
            return LXMusicFavoriteControl.setFavorited(value, shown: shown)
        case .pearDesktop:
            return PearDesktopAPI.shared.setLiked(value, shown: shown)
        case .mygoMusic:
            return MyGoFavoriteControl.setFavorited(value, shown: shown)
        case .kuwo:
            return KuwoFavoriteControl.setFavorited(value, shown: shown)
        case .anyListen:
            return AnyListenControls.setFavorited(value, shown: shown)
        case .ytmRs:
            return YtmRsRemote.shared.setLiked(value, shown: shown)
        case .bodian:
            return FavoriteWriteResult(landed: BodianControls.setFavorited(value, shown: shown))
        default:
            return .ignored
        }
    }

    /// Kaset 的写入:先读它在放哪首、是不是点的那首(`KasetPlayerInfo.isShown`),按之前在同一段脚本里再比一次 videoId。
    private static func setKasetFavorited(_ value: Bool, shown: PlaybackStateFile.Tags?) -> FavoriteWriteResult {
        guard let out = runKasetJXACapturing("        return K.getPlayerInfo();"),
              let now = KasetPlayerInfo.reading(fromJSON: Data(out.utf8)) else { return .ignored }
        guard KasetPlayerInfo.isShown(now, shown: shown, first: MediaControlClient.kasetFirstReportSnapshot()) else { return .skipped }
        let id = now.videoID.flatMap { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? $0 : nil } ?? ""
        let body = """
                const info = () => JSON.parse(K.getPlayerInfo());
                const liked = () => info().likeStatus === "liked";
                const same = () => "\(id)" === "" || (info().currentTrack || {}).videoId === "\(id)";
                if (!same()) return "other";
                if (liked() !== \(value)) K.likeTrack();
                return !same() ? "other" : liked() === \(value) ? "ok" : "no";
            """
        switch runKasetJXACapturing(body) {
        case "ok": return .landed
        case "other": return .skipped
        default: return .ignored
        }
    }

    /// Kaset 的读写走 JXA(`osascript -l JavaScript`):它的状态是 `get player info` 回的一段 JSON,AppleScript 里解析不了。
    /// `body` 是函数体,里面 `K` 就是 Kaset;没在跑时回空串,不会把它拉起来。失败(非零退出)返回 nil。会阻塞到子进程结束。
    private static func runKasetJXACapturing(_ body: String) -> String? {
        let script = """
            (() => {
                \(JXARunningApp.attach("K", player: .kaset, notRunning: "\"\""))
            \(body)
            })()
            """
        guard let r = ProcessRunner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script], timeout: appleScriptTimeout),
              r.succeeded
        else { return nil }
        return r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Kaset 此刻的喜欢 / 随机 / 循环 / 音量(`KasetPlayerInfo.controls`)。读不出来返回 nil。
    private static func kasetControls() -> KasetPlayerInfo.Controls? {
        guard let out = runKasetJXACapturing("        return K.getPlayerInfo();"), !out.isEmpty else { return nil }
        return KasetPlayerInfo.controls(fromJSON: Data(out.utf8))
    }

    /// VOX 此刻的循环档(`repeat state`:0 不循环、1 单曲、2 列表)和音量(`player volume`,实际是 0~100,字典里写的 0~1 不对)。
    /// 没在跑、读不出来返回 nil。会阻塞到子进程结束。
    private static func voxControls() -> (repeatState: Int, volume: Int?)? {
        guard let out = runAppleScriptCapturing(voxRunningGuard + #"""
            tell application "VOX" to return ((repeat state) as text) & "|" & ((player volume) as text)
            """#) else { return nil }
        let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard parts.count == 2, let repeatState = Int(parts[0]) else { return nil }
        return (repeatState, Double(parts[1].replacingOccurrences(of: ",", with: ".")).flatMap { Int(exactly: $0.rounded()) })
    }

    /// Swinsian 的随机、单曲循环、列表循环、音量一次读回。没在跑、读不出为 nil。
    private static func swinsianControls() -> (mode: MusicPlaybackMode?, volume: Int?)? {
        guard let out = runAppleScriptCapturing(swinsianRunningGuard + #"""
            tell application id "com.swinsian.Swinsian" to return ((shuffle) as text) & "|" & ((repeat single) as text) & "|" & ((repeat queue) as text) & "|" & ((sound volume) as text)
            """#) else { return nil }
        return swinsianControls(fromScriptOutput: out)
    }

    /// `shuffle|repeat single|repeat queue|sound volume` → 档位和音量。档位跟 Apple Music 同一套优先级:单曲循环 > 随机 > 列表循环 > 列表;
    /// 认不出的为 nil。音量是带小数的数(逗号地区写成逗号),四舍五入。纯函数,selftest 覆盖。
    public static func swinsianControls(fromScriptOutput out: String) -> (mode: MusicPlaybackMode?, volume: Int?)? {
        let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard parts.count == 4 else { return nil }
        let shuffle = parts[0], single = parts[1], queue = parts[2]
        var mode: MusicPlaybackMode?
        if ["true", "false"].contains(single), ["true", "false"].contains(queue),
           ["none", "track shuffle", "album shuffle"].contains(shuffle) {
            mode = single == "true" ? .repeatOne : shuffle != "none" ? .shuffle : queue == "true" ? .repeatAll : .list
        }
        let volume = Double(parts[3].replacingOccurrences(of: ",", with: ".")).flatMap { Int(exactly: $0.rounded()) }
        return (mode, volume)
    }

    /// 停播页「继续播放」:发 `play`(停住时从当前这首起放),隔一会儿读回在放才算。没在跑、没放起来为 false。阻塞约 1 秒,
    /// **不要在主线程调用**。
    public static func resumeSwinsianPlayback() -> Bool {
        guard runAppleScriptCapturing(swinsianRunningGuard + #"tell application id "com.swinsian.Swinsian" to play"#) != nil else {
            return false
        }
        Thread.sleep(forTimeInterval: 0.8)
        let state = runAppleScriptCapturing(swinsianRunningGuard + #"tell application id "com.swinsian.Swinsian" to return (player state) as text"#)
        return state?.trimmingCharacters(in: .whitespacesAndNewlines) == "playing"
    }

    /// VLC 的音量(0~100)。没在跑、读不出为 nil。
    private static func vlcVolume() -> Int? {
        guard let out = runAppleScriptCapturing(vlcGuardedScript(#"tell application id "org.videolan.vlc" to return (audio volume) as text"#)),
              let value = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return vlcVolumePercent(scriptValue: value)
    }

    /// 停播页「继续播放」:VLC 的 `play` 是播放 / 暂停切换,只在没在放时发(停住时从当前这一项起放),隔一会儿读回在放才算。
    /// 没在跑、没放起来为 false。阻塞约 1 秒,**不要在主线程调用**。
    public static func resumeVLCPlayback() -> Bool {
        guard runAppleScriptCapturing(vlcGuardedScript(vlcResumeScript)) != nil else { return false }
        Thread.sleep(forTimeInterval: 0.8)
        let state = runAppleScriptCapturing(vlcGuardedScript(#"tell application id "org.videolan.vlc" to return (playing) as text"#))
        return state?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// 停播页「继续播放」发给 VLC 的那一条:没在放才按 `play`(它是切换)。
    public static let vlcResumeScript = """
        tell application id "org.videolan.vlc"
            if not playing then play
        end tell
        """

    /// 失焦时发给 VLC 的那一条。它的 `play` 就是播放 / 暂停切换。纯函数,selftest 覆盖。
    public static func vlcControlScript(_ command: PlaybackMenuControl.Command) -> String {
        let verb = switch command {
        case .playPause: "play"
        case .nextTrack: "next"
        case .previousTrack: "previous"
        }
        return "tell application id \"org.videolan.vlc\" to " + verb
    }

    /// VLC 脚本的 `audio volume` 换成 0~100:它的 100% 是 256,放大到 100% 以上的报 100。纯函数,selftest 覆盖。
    public static func vlcVolumePercent(scriptValue: Int) -> Int {
        min(100, max(0, Int((Double(scriptValue) * 100 / 256).rounded())))
    }

    /// 0~100 换成 VLC 脚本的 `audio volume`(100% 是 256)。纯函数,selftest 覆盖。
    public static func vlcScriptVolume(percent: Int) -> Int {
        Int((Double(min(100, max(0, percent))) * 256 / 100).rounded())
    }

    /// 发给 VLC 的脚本:没在跑就返回空串,在跑才把正文交给 `run script` 编译、执行。VLC 只有老式 `.scriptSuite`、没有 sdef,
    /// 编译 `tell application id "org.videolan.vlc"` 里用到它的词时要向它要术语,没在跑就把它拉起来;正文直接写在这段脚本里时,
    /// 编译在「没在跑就返回」之前,拦不住。纯函数,selftest 覆盖。见 02 章决策 338。
    public static func vlcGuardedScript(_ body: String) -> String {
        let literal = body.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return vlcRunningGuard + "return run script \"" + literal + "\""
    }

    private static let vlcRunningGuard = #"""
        if application id "org.videolan.vlc" is not running then
            return ""
        end if

        """#

    /// 停播页「继续播放」:经 media-control 发裸 `play`。any-listen 没有脚本字典、没有本机接口,
    /// 系统这条是唯一通路;它的 mediaSession 注册了 play 处理器,实测能从暂停起放。
    ///
    /// 发完隔一会儿读回 `get` 才算数 —— 同 `resumeSwinsianPlayback` 的「读回确认」约定:它没放起来时
    /// 调用方要兜底把 App 带到前台,猜错了就是「点了没反应」。读回时一并核对 bundle id:焦点可能已经
    /// 被别家抢走,那时 `playing` 为真是别人的在放。发之前也先读一次:裸 `play` 发给系统焦点,焦点不在它身上时会把
    /// 别家暂停着的播放器放起来,这时不发、交回 false。阻塞约 1 秒,**不要在主线程调用**。
    public static func resumeAnyListenPlayback() -> Bool {
        guard let binaryPath = MediaControlClient.binaryPath() else { return false }
        return resumeAnyListen(get: {
            guard let got = ProcessRunner.run(binaryPath, ["get"], timeout: appleScriptTimeout), got.succeeded else { return nil }
            return got.stdout
        }, play: {
            ProcessRunner.run(binaryPath, ["play"], timeout: appleScriptTimeout)?.succeeded == true
        }, settle: { Thread.sleep(forTimeInterval: 0.8) })
    }

    /// `resumeAnyListenPlayback` 的步骤:`get` 读回系统焦点那份(media-control `get` 的 JSON),不是 any-listen 就不发 `play`;
    /// 发完 `settle`,再读一次,是它、在放才算。纯函数(读、发、等都由调用方给),selftest 覆盖。
    public static func resumeAnyListen(get: () -> Data?, play: () -> Bool, settle: () -> Void) -> Bool {
        func focus() -> (playing: Bool, ours: Bool)? {
            guard let data = get(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return ((object["playing"] as? Bool) == true,
                    (object["bundleIdentifier"] as? String) == PlaybackPlayer.anyListen.bundleIdentifier)
        }
        guard focus()?.ours == true else { return false }
        guard play() else { return false }
        settle()
        guard let after = focus() else { return false }
        return after.playing && after.ours
    }

    /// 失焦时发给 Swinsian 的那一条。纯函数,selftest 覆盖。
    public static func swinsianControlScript(_ command: PlaybackMenuControl.Command) -> String {
        let verb = switch command {
        case .playPause: "playpause"
        case .nextTrack: "next track"
        case .previousTrack: "previous track"
        }
        return "tell application id \"com.swinsian.Swinsian\" to " + verb
    }

    /// 切到某一档的脚本。点亮循环就关随机(跟 Apple Music 同一个互斥约定),随机按曲目打乱。纯函数,selftest 覆盖。
    public static func swinsianModeScript(for mode: MusicPlaybackMode) -> String {
        let body: String
        switch mode {
        case .list: body = "set shuffle to none\nset repeat single to false\nset repeat queue to false"
        case .shuffle: body = "set shuffle to track shuffle\nset repeat single to false"
        case .repeatAll: body = "set shuffle to none\nset repeat single to false\nset repeat queue to true"
        case .repeatOne: body = "set shuffle to none\nset repeat single to true"
        }
        return "tell application id \"com.swinsian.Swinsian\"\n" + body + "\nend tell"
    }

    private static let swinsianRunningGuard = #"""
        if application id "com.swinsian.Swinsian" is not running then
            return ""
        end if

        """#

    /// VOX 能切的档:单曲循环、列表循环。它的「随机」是把播放列表打乱一次的命令,读不出开没开,不接。
    public static let voxModeOptions: PlaybackModeOptions = [.repeatAll, .repeatOne]

    /// VOX 的 `repeat state` → 档位;认不出的值为 nil。纯函数,selftest 覆盖。
    public static func voxPlaybackMode(repeatState: Int) -> MusicPlaybackMode? {
        switch repeatState {
        case 0: return .list
        case 1: return .repeatOne
        case 2: return .repeatAll
        default: return nil
        }
    }

    /// 档位 → VOX 的 `repeat state`;随机没有对应的值,为 nil。纯函数,selftest 覆盖。
    public static func voxRepeatState(for mode: MusicPlaybackMode) -> Int? {
        switch mode {
        case .list: return 0
        case .repeatOne: return 1
        case .repeatAll: return 2
        case .shuffle: return nil
        }
    }

    /// Kaset 的随机 + 循环换成档位,跟 Apple Music 同一套优先级:单曲循环 > 随机 > 列表循环 > 列表。纯函数,selftest 覆盖。
    public static func kasetPlaybackMode(shuffling: Bool?, repeating: String?) -> MusicPlaybackMode? {
        guard let shuffling, let repeating else { return nil }
        if repeating == "one" { return .repeatOne }
        if shuffling { return .shuffle }
        if repeating == "all" { return .repeatAll }
        return .list
    }

    /// 切到某一档的 JXA 函数体。Kaset 只有「切换随机」和「循环换下一档(关 → 全部 → 单曲 → 关)」两条命令,先读现在是
    /// 什么、再按需要的次数按。语义跟 Apple Music 那一支一样:随机和循环互斥,「列表」「随机」只把单曲循环关掉,列表
    /// 循环开着就留着。按完再读一次,到了要的那一档才回 "ok"。纯函数,selftest 核对生成的脚本。
    public static func kasetPlaybackModeScript(for mode: MusicPlaybackMode) -> String {
        let shuffle = mode == .shuffle
        let repeatTarget: String
        switch mode {
        case .list, .shuffle: repeatTarget = #"info.repeating === "one" ? "off" : info.repeating"#
        case .repeatOne: repeatTarget = #""one""#
        case .repeatAll: repeatTarget = #""all""#
        }
        return """
                const read = () => JSON.parse(K.getPlayerInfo());
                let info = read();
                if (Boolean(info.shuffling) !== \(shuffle)) K.toggleShuffle();
                const target = \(repeatTarget);
                for (let i = 0; i < 3 && read().repeating !== target; i++) K.cycleRepeat();
                info = read();
                return Boolean(info.shuffling) === \(shuffle) && info.repeating === target ? "ok" : "no";
            """
    }

    /// Spotify 的脚本前面都要垫这一句。
    ///
    /// `tell application "Spotify" to …` 只要发出任何命令就会**启动** Spotify —— 一个只用
    /// Apple Music 的用户会被莫名其妙拉起一个播放器。本仓另外两处 Spotify 脚本
    /// (MediaControlClient.spotifyPlayerPosition、引擎的 spotifyPositionScript)开头
    /// 都有同样的守卫,同一个理由。读不到时返回空串,上层解析不出来自然就是 nil。
    static let spotifyRunningGuard = #"""
        if application "Spotify" is not running then
            return ""
        end if

        """#

    /// Apple Music 只读的脚本前面垫这一句,理由同 `spotifyRunningGuard`。
    private static let musicRunningGuard = #"""
        if application "Music" is not running then
            return ""
        end if

        """#

    /// Kaset 的脚本前面垫这一句,理由同 `spotifyRunningGuard`。
    private static let kasetRunningGuard = #"""
        if application "Kaset" is not running then
            return ""
        end if

        """#

    /// VOX 的脚本前面垫这一句,理由同 `spotifyRunningGuard`。
    private static let voxRunningGuard = #"""
        if application "VOX" is not running then
            return ""
        end if

        """#

    /// Spotify 的模式段脚本:`shuffling;shuffling enabled;repeating;repeating enabled` 四截。两个 `… enabled` 是"这个账号 /
    /// 播放上下文允不允许改",解析见 spotifyPlaybackState(fromModePart:)。每截各自包 try,两个能力位读不出来时默认 "true" ——
    /// 只在它**明确**说不允许时才隐藏那颗键。extendedControlsState 的合并脚本里嵌的是同一段。
    private static let spotifyModePartScript = #"""
        tell application "Spotify"
            set modePart to "nil"
            try
                set modePart to (shuffling as text)
            end try
            set gatePart to "true"
            try
                set gatePart to (shuffling enabled as text)
            end try
            set repeatPart to "nil"
            try
                set repeatPart to (repeating as text)
            end try
            set repeatGatePart to "true"
            try
                set repeatGatePart to (repeating enabled as text)
            end try
            return modePart & ";" & gatePart & ";" & repeatPart & ";" & repeatGatePart
        end tell
        """#

    /// 换歌时三项后台回读(喜欢/播放模式/音量)的合并结果。
    public struct ExtendedControlsState {
        public let favorited: Bool?
        public let mode: PlaybackModeState?
        public let volume: Int?
        public static let empty = ExtendedControlsState(favorited: nil, mode: nil, volume: nil)
    }

    /// 三项一次脚本读回来:原来换歌要起三个独立的 osascript 子进程
    /// (喜欢那项的属性候选循环最坏还要两趟)+ 三次 TCC 权限检查,合并后一趟搞定。三段
    /// 各自包 try:任何一段读不出来(无曲目/属性名不认/老版本)只是那一段为 "nil",不把
    /// 整个脚本拖垮 —— 语义与三个单项函数各自的失败路径一致。favorited 的
    /// favorited/loved 双候选也折进脚本里(外层 try 失败退内层),不再需要两趟子进程。
    ///
    /// 会阻塞到子进程结束,**不要在主线程调用**。
    public static func extendedControlsState(
        for player: PlaybackPlayer, includeFavorited: Bool
    ) -> ExtendedControlsState {
        let script: String
        switch player {
        case .appleMusic:
            script = #"""
                tell application "Music"
                    set favPart to "nil"
                    try
                        set favPart to ((favorited of current track) as text)
                    on error
                        try
                            set favPart to ((loved of current track) as text)
                        end try
                    end try
                    set modePart to "nil"
                    try
                        set modePart to (shuffle enabled as text) & ";" & (song repeat as text)
                    end try
                    set volPart to "nil"
                    try
                        set volPart to (sound volume as text)
                    end try
                    return favPart & "|" & modePart & "|" & volPart
                end tell
                """#
        case .spotify:
            // 模式段四截 `shuffling;shuffling enabled;repeating;repeating enabled`(与 spotifyModePartScript 同一段逻辑):
            // 两个能力位哪个为 false,对应那颗键就不显示,解析见 spotifyPlaybackState(fromModePart:)。
            script = spotifyRunningGuard + #"""
                tell application "Spotify"
                    set modePart to "nil"
                    try
                        set modePart to (shuffling as text)
                    end try
                    set gatePart to "true"
                    try
                        set gatePart to (shuffling enabled as text)
                    end try
                    set repeatPart to "nil"
                    try
                        set repeatPart to (repeating as text)
                    end try
                    set repeatGatePart to "true"
                    try
                        set repeatGatePart to (repeating enabled as text)
                    end try
                    set volPart to "nil"
                    try
                        set volPart to (sound volume as text)
                    end try
                    return "nil|" & modePart & ";" & gatePart & ";" & repeatPart & ";" & repeatGatePart & "|" & volPart
                end tell
                """#
        case .kaset:
            guard let c = kasetControls() else { return .empty }
            return ExtendedControlsState(favorited: includeFavorited ? c.liked : nil,
                                         mode: kasetPlaybackMode(shuffling: c.shuffling, repeating: c.repeating)
                                             .map { PlaybackModeState(mode: $0, options: .all) },
                                         volume: c.volume)
        case .qqMusic:
            return ExtendedControlsState(favorited: includeFavorited ? QQMusicMenuControl.readFavorited() : nil,
                                         mode: QQMusicMenuControl.readState(),
                                         volume: nil)
        case .amazonMusic:
            return ExtendedControlsState(favorited: includeFavorited ? AmazonMusicFavoriteControl.readFavorited() : nil,
                                         mode: AmazonMusicModeControl.readMode()
                                             .map { PlaybackModeState(mode: $0, options: AmazonMusicModeControl.options) },
                                         volume: nil)
        case .reamp:
            return ExtendedControlsState(favorited: nil,
                                         mode: ReampMenuControl.readMode()
                                             .map { PlaybackModeState(mode: $0, options: ReampMenuControl.options) },
                                         volume: ReampVolume.read())
        case .pinePlayer:
            return ExtendedControlsState(favorited: nil,
                                         mode: PineMenuControl.readMode()
                                             .map { PlaybackModeState(mode: $0, options: PineMenuControl.options) },
                                         volume: PineVolume.read())
        case .cog:
            return ExtendedControlsState(favorited: nil,
                                         mode: CogMenuControl.readMode()
                                             .map { PlaybackModeState(mode: $0, options: CogMenuControl.options) },
                                         volume: CogVolume.read())
        case .foobar2000:
            return ExtendedControlsState(favorited: nil,
                                         mode: FoobarMenuControl.readMode()
                                             .map { PlaybackModeState(mode: $0, options: FoobarMenuControl.options) },
                                         volume: FoobarVolume.read())
        case .iina:
            return ExtendedControlsState(favorited: nil,
                                         mode: IINAControls.readSettableMode().map { PlaybackModeState(mode: $0, options: IINAControls.options) },
                                         volume: nil)
        case .audirvana:
            return ExtendedControlsState(favorited: nil,
                                         mode: AudirvanaControls.readMode()
                                             .map { PlaybackModeState(mode: $0, options: AudirvanaControls.options) },
                                         volume: AudirvanaControls.readVolume())
        case .kuwo:
            return ExtendedControlsState(favorited: includeFavorited ? KuwoFavoriteControl.readFavorited() : nil,
                                         mode: KuwoModeControl.readMode().map { PlaybackModeState(mode: $0, options: KuwoModeControl.options) },
                                         volume: nil)
        case .bodian:
            return ExtendedControlsState(favorited: includeFavorited ? BodianFavorite.readFavorited() : nil,
                                         mode: BodianControls.readMode().map { PlaybackModeState(mode: $0, options: BodianControls.options) },
                                         volume: nil)
        case .vox:
            guard let c = voxControls() else { return .empty }
            return ExtendedControlsState(favorited: nil,
                                         mode: voxPlaybackMode(repeatState: c.repeatState)
                                             .map { PlaybackModeState(mode: $0, options: voxModeOptions) },
                                         volume: c.volume)
        case .plexamp:
            guard let t = PlexampPlayerAPI.shared.timeline() else { return .empty }
            return ExtendedControlsState(favorited: nil, mode: PlexampPlayerAPI.playbackMode(repeatMode: t.repeatMode)
                                            .map { PlaybackModeState(mode: $0, options: PlexampPlayerAPI.modeOptions) },
                                         volume: t.volume)
        case .swinsian:
            guard let c = swinsianControls() else { return .empty }
            return ExtendedControlsState(favorited: nil, mode: c.mode.map { PlaybackModeState(mode: $0, options: .all) },
                                         volume: c.volume)
        case .vlc:
            return ExtendedControlsState(favorited: nil,
                                         mode: VLCMenuControl.readMode().map { PlaybackModeState(mode: $0, options: VLCMenuControl.options) },
                                         volume: vlcVolume())
        case .lxMusic:
            // 音量只有用户在洛雪里打开了开放 API 才有(`LXMusicOpenAPI`);播放顺序它的接口不给改,不接。
            return ExtendedControlsState(favorited: includeFavorited ? LXMusicFavoriteControl.readFavorited() : nil,
                                         mode: nil, volume: LXMusicOpenAPI.shared.currentState().flatMap(LXMusicOpenAPI.volumePercent))
        case .anyListen:
            // 播放顺序读它的 config.json,音量只读(不经这里,见 `PlaybackCoordinator` 的音量提示),收藏读它的库。
            // 写入要按它网页上的键,没有辅助功能权限时这两颗键不显示(同别家按界面写的)。
            guard AnyListenControls.canWrite else { return .empty }
            return ExtendedControlsState(favorited: includeFavorited ? AnyListenPlayerInfo.readFavorited() : nil,
                                         mode: AnyListenPlayerInfo.currentSettings()?.mode
                                             .map { PlaybackModeState(mode: $0, options: AnyListenPlayerInfo.modeOptions) },
                                         volume: nil)
        case .pearDesktop:
            // 随机、循环、音量和赞只有用户打开了它的本机接口才有(`PearDesktopAPI`)。
            return ExtendedControlsState(favorited: includeFavorited ? PearDesktopAPI.shared.liked() : nil,
                                         mode: PearDesktopAPI.shared.playbackMode(), volume: PearDesktopAPI.shared.volume())
        case .ytmRs:
            // 随机、循环、音量和赞只有用户打开了它的遥控接口才有(`YtmRsRemote`)。
            return ExtendedControlsState(favorited: includeFavorited ? YtmRsRemote.shared.liked() : nil,
                                         mode: YtmRsRemote.shared.playbackMode(), volume: YtmRsRemote.shared.volume())
        // 其余播放器一律没有这些控件 —— 它们的 .app 里根本没有 .sdef(不可脚本化),
        // 而 media-control 走的系统级 MediaRemote 只有播放控制、没有音量和模式的概念。
        // 写成 default 而不是逐个列举,是为了让「接一个新播放器」只需要改
        // shared/players.json:新播放器默认落到这里,跟 supportsExtendedControls 的口径
        // 一致(Apple Music、Spotify、Kaset、QQ 音乐、Amazon Music)。真要给某个新播放器支持,在上面显式加一个 case。
        default:
            return .empty
        }
        guard let out = runAppleScriptCapturing(script) else { return .empty }
        let parts = out.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "|")
        guard parts.count == 3 else { return .empty } // 空串 = Spotify 没在跑,也落这里
        var favorited: Bool?
        if includeFavorited {
            // "missing value"/"nil" 等一律当读不出来 —— 与 favoritedState 的 default: continue 同口径。
            if parts[0] == "true" { favorited = true } else if parts[0] == "false" { favorited = false }
        }
        var mode: PlaybackModeState?
        switch player {
        case .appleMusic:
            // 与 playbackMode(for:) 的解析同一套优先级:单曲循环 > 随机 > 列表循环 > 列表。
            let m = parts[1].split(separator: ";")
            if m.count == 2 {
                let parsed: MusicPlaybackMode
                if m[1] == "one" {
                    parsed = .repeatOne
                } else if m[0] == "true" {
                    parsed = .shuffle
                } else if m[1] == "all" {
                    parsed = .repeatAll
                } else {
                    parsed = .list
                }
                mode = PlaybackModeState(mode: parsed, options: .all)
            }
        case .spotify:
            mode = spotifyPlaybackState(fromModePart: parts[1])
        default:
            break
        }
        return ExtendedControlsState(favorited: favorited, mode: mode, volume: Int(parts[2]))
    }

    /// Spotify 的模式段 `shuffling;shuffling enabled;repeating;repeating enabled` → 档位 + 能切哪几档。纯函数,selftest 直接覆盖。
    ///
    /// 两个 `… enabled` 是 Spotify 告诉脚本"这个账号 / 播放上下文允不允许改":为 false 时写入被接受、值却不变,
    /// Spotify 自己界面上的那颗键同样点不动(02 章决策 31)—— 对应那颗键不显示,别摆一个落不了地的开关。
    /// 能力位缺失或读不出来当允许,只在它**明确**说不时才隐藏;`repeating` 读不出来(老形态只有两截)当没有循环。
    /// 两样都切不了时返回 nil,调用方按"读不到模式"处理、整组不显示。档位优先级同 Apple Music:随机 > 列表循环 > 列表
    /// (`repeating` 只是开关,当作列表循环)。
    public static func spotifyPlaybackState(fromModePart part: String) -> PlaybackModeState? {
        let fields = part.split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func field(_ i: Int) -> String? { i < fields.count ? fields[i] : nil }
        guard let shuffling = field(0), shuffling == "true" || shuffling == "false" else { return nil }
        var options: PlaybackModeOptions = []
        if field(1) != "false" { options.insert(.shuffle) }
        let repeating = field(2)
        if repeating == "true" || repeating == "false", field(3) != "false" { options.insert(.repeatAll) }
        guard !options.isEmpty else { return nil }
        let mode: MusicPlaybackMode
        if shuffling == "true", options.contains(.shuffle) {
            mode = .shuffle
        } else if repeating == "true", options.contains(.repeatAll) {
            mode = .repeatAll
        } else {
            mode = .list
        }
        return PlaybackModeState(mode: mode, options: options)
    }

    /// 读当前播放模式,连同这个播放器此刻能切哪几档。不支持 / 没权限 / 读不出来时返回 nil,调用方据此不显示按钮。
    ///
    /// 两个属性一次脚本读回来,不发两趟 —— 每趟都是一个 osascript 子进程。
    ///
    /// 会阻塞到子进程结束,**不要在主线程调用**。
    public static func playbackMode(for player: PlaybackPlayer) -> PlaybackModeState? {
        switch player {
        case .appleMusic:
            guard let out = runAppleScriptCapturing(
                #"tell application "Music" to return (shuffle enabled as text) & "," & (song repeat as text)"#
            ) else { return nil }
            let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
            guard parts.count == 2 else { return nil }
            let mode: MusicPlaybackMode
            if parts[1] == "one" {
                mode = .repeatOne
            } else if parts[0] == "true" {
                mode = .shuffle
            } else if parts[1] == "all" {
                mode = .repeatAll
            } else {
                mode = .list
            }
            return PlaybackModeState(mode: mode, options: .all)
        case .spotify:
            // 与 extendedControlsState 的 Spotify 分支同一段模式脚本、同一个解析 —— 两条回读路径
            // 不能对同一状态给出不同答案。空串(Spotify 没在跑)第一截是 "" → nil。
            guard let out = runAppleScriptCapturing(spotifyRunningGuard + spotifyModePartScript) else { return nil }
            return spotifyPlaybackState(fromModePart: out.trimmingCharacters(in: .whitespacesAndNewlines))
        case .kaset:
            guard let c = kasetControls() else { return nil }
            return kasetPlaybackMode(shuffling: c.shuffling, repeating: c.repeating)
                .map { PlaybackModeState(mode: $0, options: .all) }
        case .qqMusic:
            return QQMusicMenuControl.readState()
        case .amazonMusic:
            return AmazonMusicModeControl.readMode().map { PlaybackModeState(mode: $0, options: AmazonMusicModeControl.options) }
        case .reamp:
            return ReampMenuControl.readMode().map { PlaybackModeState(mode: $0, options: ReampMenuControl.options) }
        case .pinePlayer:
            return PineMenuControl.readMode().map { PlaybackModeState(mode: $0, options: PineMenuControl.options) }
        case .cog:
            return CogMenuControl.readMode().map { PlaybackModeState(mode: $0, options: CogMenuControl.options) }
        case .foobar2000:
            return FoobarMenuControl.readMode().map { PlaybackModeState(mode: $0, options: FoobarMenuControl.options) }
        case .iina:
            return IINAControls.readSettableMode().map { PlaybackModeState(mode: $0, options: IINAControls.options) }
        case .vlc:
            return VLCMenuControl.readMode().map { PlaybackModeState(mode: $0, options: VLCMenuControl.options) }
        case .audirvana:
            return AudirvanaControls.readMode().map { PlaybackModeState(mode: $0, options: AudirvanaControls.options) }
        case .kuwo:
            return KuwoModeControl.readMode().map { PlaybackModeState(mode: $0, options: KuwoModeControl.options) }
        case .bodian:
            return BodianControls.readMode().map { PlaybackModeState(mode: $0, options: BodianControls.options) }
        case .vox:
            return voxControls().flatMap { voxPlaybackMode(repeatState: $0.repeatState) }
                .map { PlaybackModeState(mode: $0, options: voxModeOptions) }
        case .plexamp:
            return PlexampPlayerAPI.shared.playbackMode()
        case .swinsian:
            return swinsianControls()?.mode.map { PlaybackModeState(mode: $0, options: .all) }
        case .lxMusic: // 洛雪的播放顺序开放 API 不给读写,只接了音量和收藏。
            return nil
        case .pearDesktop:
            return PearDesktopAPI.shared.playbackMode()
        case .ytmRs:
            return YtmRsRemote.shared.playbackMode()
        case .anyListen:
            guard AnyListenControls.canWrite else { return nil }
            return AnyListenPlayerInfo.currentSettings()?.mode.map { PlaybackModeState(mode: $0, options: AnyListenPlayerInfo.modeOptions) }
        default: // 同上:没有可写 AppleScript 属性的播放器一律落这里。
            return nil
        }
    }

    /// 切到某个播放模式。
    ///
    /// 「列表播放」**不**顺手把 `song repeat` 设成 all —— 那是"列表循环",是另一回事,
    /// 用户没要求就把整个资料库改成永远循环下去是多管闲事。这里只保证"不是单曲循环、
    /// 不是随机",repeat 原来是 off 还是 all 一概保留(用户可能在 Music.app 里特意开的)。
    /// 只有从单曲循环切出来时才必须动它,否则读回来还是单曲循环。
    /// 返回值 = 指令有没有被接受。
    ///
    /// **写完不要马上回读**。实测坐实:`set shuffle enabled to true` 这段脚本
    /// 正常退出、值也确实写进去了,但另起一个进程去 `get shuffle enabled`,250ms 之后读回来
    /// 的仍是旧值(再等一会儿才变),写完就回读会把已经画出来的正确图标又覆盖回去。
    /// 既然退出码已经能回答"指令被接受了吗",成功时就不必再问 Music.app 一遍。
    @discardableResult
    public static func setPlaybackMode(_ mode: MusicPlaybackMode, for player: PlaybackPlayer) -> Bool {
        switch player {
        case .appleMusic:
            let script: String
            switch mode {
            case .list:
                script = #"""
                    tell application "Music"
                        set shuffle enabled to false
                        if song repeat is one then set song repeat to off
                    end tell
                    """#
            case .shuffle:
                script = #"""
                    tell application "Music"
                        set shuffle enabled to true
                        if song repeat is one then set song repeat to off
                    end tell
                    """#
            case .repeatOne:
                script = #"""
                    tell application "Music"
                        set shuffle enabled to false
                        set song repeat to one
                    end tell
                    """#
            case .repeatAll:
                // 列表循环(补档):跟 repeatOne 同一个互斥约定 —— 点亮循环就
                // 关掉随机。
                script = #"""
                    tell application "Music"
                        set shuffle enabled to false
                        set song repeat to all
                    end tell
                    """#
            }
            return runAppleScriptCapturing(script) != nil
        case .spotify:
            // 跟 Apple Music 分支同一个互斥约定:点亮循环就关掉随机,点亮随机不碰循环。Spotify 没有单曲循环那一档,循环键
            // 从列表循环直接回到关,所以回到列表时两样一起关 —— 用户在 Spotify 里同时开着随机和循环、在这边关随机时,循环也
            // 跟着关(这边两颗键互斥,不会同时亮)。单曲循环够不到:返回 false 让调用方回读纠正,不悄悄按别的档执行。
            let body: String
            switch mode {
            case .list: body = "set shuffling to false\nset repeating to false"
            case .shuffle: body = "set shuffling to true"
            case .repeatAll: body = "set shuffling to false\nset repeating to true"
            case .repeatOne: return false
            }
            return runAppleScriptCapturing(
                spotifyRunningGuard + "tell application \"Spotify\"\n" + body + "\nend tell"
            ) != nil
        case .kaset:
            return runKasetJXACapturing(kasetPlaybackModeScript(for: mode)) == "ok"
        case .qqMusic:
            return QQMusicMenuControl.setMode(mode)
        case .amazonMusic:
            return AmazonMusicModeControl.setMode(mode)
        case .reamp:
            return ReampMenuControl.setMode(mode)
        case .pinePlayer:
            return PineMenuControl.setMode(mode)
        case .cog:
            return CogMenuControl.setMode(mode)
        case .foobar2000:
            return FoobarMenuControl.setMode(mode)
        case .iina:
            return IINAControls.setMode(mode)
        case .vlc:
            return VLCMenuControl.setMode(mode)
        case .audirvana:
            return AudirvanaControls.setMode(mode)
        case .kuwo:
            return KuwoModeControl.setMode(mode)
        case .bodian:
            return BodianControls.setMode(mode)
        case .vox:
            guard let state = voxRepeatState(for: mode) else { return false }
            return runAppleScriptCapturing(voxRunningGuard + #"tell application "VOX" to set repeat state to "# + String(state)) != nil
        case .plexamp:
            return PlexampPlayerAPI.shared.setPlaybackMode(mode)
        case .swinsian:
            return runAppleScriptCapturing(swinsianRunningGuard + swinsianModeScript(for: mode)) != nil
        case .lxMusic: // 同 playbackMode(for:)。
            return false
        case .pearDesktop:
            return PearDesktopAPI.shared.setPlaybackMode(mode)
        case .ytmRs:
            return YtmRsRemote.shared.setPlaybackMode(mode)
        case .anyListen:
            return AnyListenControls.setMode(mode)
        default: // 同上:没有可写 AppleScript 属性的播放器一律落这里。
            return false
        }
    }

    /// 读 Music.app 自己的输出音量(0~100)。读不到返回 nil —— 跟"喜欢"同一个约定:
    /// 别的播放器没有这个概念,调用方据此不显示这个控件。
    ///
    /// 注意这是**Music.app 的音量**,不是系统音量 —— 跟 Apple Music 自己那个滑杆是同一个
    /// 东西。调它不会影响别的 App 的声音。
    ///
    /// 会阻塞到子进程结束,**不要在主线程调用**。
    public static func soundVolume(for player: PlaybackPlayer) -> Int? {
        let script: String
        switch player {
        case .appleMusic:
            script = #"tell application "Music" to get sound volume"#
        case .spotify:
            // Spotify 的 `sound volume` 也是 0~100 的整数,跟 Music.app 同一个量纲,
            // 上层的滑杆不需要换算。
            script = spotifyRunningGuard + #"tell application "Spotify" to get sound volume"#
        case .kaset:
            return kasetControls()?.volume
        case .qqMusic:
            // QQ 菜单栏只有一档一档的「音量加 / 音量减」,当前值要另读它的偏好,不接:那颗胶囊对 QQ 不出现。
            return nil
        case .amazonMusic: // 只接了随机 / 循环,音量不接。
            return nil
        case .kuwo: // 音量浮层是自绘的、辅助功能树里读不出值,偏好运行中不更新;只接模式。见 02 章决策 264。
            return nil
        case .iina: // 菜单里的「音量」读得出,能改它的菜单项和滑块只在它前台时按得动;只接循环。见 02 章决策 316。
            return nil
        case .anyListen: // 只读:读数在 `PlaybackCoordinator` 的音量提示里(灰着的胶囊),它的音量滑块按完弹层收不起来。见 02 章决策 327。
            return nil
        case .bodian: // 它自己的音量只在界面的弹层里,只接模式。见 02 章决策 388。
            return nil
        case .reamp:
            return ReampVolume.read()
        case .pinePlayer:
            return PineVolume.read()
        case .cog:
            return CogVolume.read()
        case .foobar2000:
            return FoobarVolume.read()
        case .audirvana:
            return AudirvanaControls.readVolume()
        case .vox:
            return voxControls()?.volume
        case .plexamp:
            return PlexampPlayerAPI.shared.volume()
        case .swinsian:
            return swinsianControls()?.volume
        case .vlc:
            return vlcVolume()
        case .lxMusic: // 开放 API 开着才有,没开时 nil(胶囊换成说明怎么打开)。
            return LXMusicOpenAPI.shared.currentState().flatMap(LXMusicOpenAPI.volumePercent)
        case .pearDesktop: // 本机接口开着才有,按它播放条滑块的位置(`PearDesktopAPI.sliderVolume`)。
            return PearDesktopAPI.shared.volume()
        case .ytmRs: // 遥控接口开着才有。
            return YtmRsRemote.shared.volume()
        default: // 同上:没有可写 AppleScript 属性的播放器一律落这里。
            return nil
        }
        guard let out = runAppleScriptCapturing(script) else { return nil }
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 设置 Music.app 的输出音量。超出 0~100 会被夹住 —— AppleScript 那边给越界值会报错,
    /// 报错就整条指令不生效,不如在这里夹好。
    @discardableResult
    public static func setSoundVolume(_ value: Int, for player: PlaybackPlayer) -> Bool {
        let v = min(100, max(0, value))
        switch player {
        case .appleMusic:
            return runAppleScriptCapturing(
                #"tell application "Music" to set sound volume to \#(v)"#) != nil
        case .spotify:
            return runAppleScriptCapturing(
                spotifyRunningGuard + #"tell application "Spotify" to set sound volume to \#(v)"#) != nil
        case .kaset:
            return runKasetJXACapturing("        K.setVolume(\(v));\n        return \"ok\";") == "ok"
        case .qqMusic, .amazonMusic, .kuwo, .iina, .anyListen, .bodian: // 同 soundVolume(for:):这几家不接音量。
            return false
        case .reamp:
            return ReampVolume.set(v)
        case .pinePlayer:
            return PineVolume.set(v)
        case .cog:
            return CogVolume.set(v)
        case .foobar2000:
            return FoobarVolume.set(v)
        case .audirvana:
            return AudirvanaControls.setVolume(v)
        case .vox:
            return runAppleScriptCapturing(voxRunningGuard + #"tell application "VOX" to set player volume to \#(v)"#) != nil
        case .plexamp:
            return PlexampPlayerAPI.shared.setVolume(v)
        case .swinsian:
            return runAppleScriptCapturing(swinsianRunningGuard + "tell application id \"\(PlaybackPlayer.swinsian.bundleIdentifier)\" to set sound volume to \(v)") != nil
        case .vlc:
            return runAppleScriptCapturing(vlcGuardedScript("tell application id \"org.videolan.vlc\" to set audio volume to \(vlcScriptVolume(percent: v))")) != nil
        case .lxMusic:
            return LXMusicOpenAPI.shared.setVolume(v)
        case .pearDesktop:
            return PearDesktopAPI.shared.setVolume(v)
        case .ytmRs:
            return YtmRsRemote.shared.setVolume(v)
        default: // 同上:没有可写 AppleScript 属性的播放器一律落这里。
            return false
        }
    }

    /// 跳到曲目内的某个位置(秒)。跟上面三个动作走同一套双后端分派:Apple Music 用
    /// AppleScript 的 `set player position to`,其余播放器用 media-control 的 `seek`
    /// (实测核实过内置二进制的 `--help` 里有 `seek POSITION` 这个一等命令)。
    ///
    /// 小数位固定截到 3 位:AppleScript 的 player position 和 media-control 都吃浮点秒,
    /// 但直接插值 Double 可能吐出 `2.2000000000000002` 这种科学计数/长尾表示,拼进
    /// AppleScript 源码里不保险。
    ///
    /// 负值夹到 0。上界故意**不**在这里夹——这一层不知道曲目时长(调用方才知道),多传一点
    /// 由播放器自己处理(实测两个后端都只是跳到结尾/切下一首,不会出错),在这里凭猜测夹
    /// 反而会掩盖调用方的计算错误。
    /// preferAppleScript 让调用方按"这一刻实际在播的是谁"覆盖后端选择。设置里选了
    /// "自动识别"(或者选了 Apple Music 以外的其它播放器组合)时
    /// PlaybackPlayerPreference.isExclusivelyAppleMusic 是 false,dispatch 默认会走
    /// media-control;但如果实际在播的就是 Apple Music,那么位置**读**路径走的是精确的
    /// AppleScript 播放头,写路径也该走同一条,两边保持一致。
    /// 返回这一下走的哪条路,没发出去返回 nil。
    /// `kasetWasPlaying`:这一刻在放的是 Kaset 时传它跳转前在不在放,不是 Kaset 传 nil(见 `seekRoute`)。
    /// `pausedBundleID`:这一刻暂停着的播放器,在放时传 nil。`startsPlayingAfterPausedSeek` 里的几家跳完要停回去(见 `checkAfterPausedSeek`)。
    @discardableResult
    public static func seek(toSeconds seconds: Double, preferAppleScript: Bool = false,
                            kasetWasPlaying: Bool? = nil, pausedBundleID: String? = nil) -> ControlRoute? {
        guard !PlaybackSimulation.isActive else { return nil }
        let value = seekArgument(forSeconds: seconds)
        let script = #"tell application "Music" to set player position to "# + value
        if preferAppleScript {
            runAppleScript(script, unless: seekQueue.enqueue(.appleMusicScript))
            return .appleMusicScript
        }
        // Kaset 的字典里没有跳转:焦点回退到它时这一下不发(见 dispatch 的 kasetScript);焦点就是它时定向发给它(`.kasetDirect`)。
        let route = dispatchRoute(appleScript: script, spotifyScript: #"tell application "Spotify" to set player position to "# + value,
                                  kasetScript: nil, voxScript: #"tell application "VOX" to set current time to "# + value,
                                  mediaControlCommand: "seek", mediaControlArguments: [value],
                                  kasetDirectSeek: kasetWasPlaying.map { KasetDirectSeek(seconds: seconds, wasPlaying: $0) })
        if route == .mediaControl, let pausedBundleID, startsPlayingAfterPausedSeek(bundleID: pausedBundleID) {
            commandQueue.async { checkAfterPausedSeek(bundleID: pausedBundleID, serial: commandSerial, attempt: 1) }
        }
        return route
    }

    /// 暂停中收到跳转会自己放起来的播放器。纯函数,selftest 覆盖。见 02 章决策 118、414。
    public nonisolated static func startsPlayingAfterPausedSeek(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.qqMusic.bundleIdentifier || bundleID == PlaybackPlayer.pinePlayer.bundleIdentifier
            || bundleID == PlaybackPlayer.soda.bundleIdentifier
    }

    /// 暂停中给这几家发了跳转(走 media-control,这时系统焦点就是它):每 `pausedSeekCheckInterval` 按 bundle id 问一次它那份会话,
    /// 报在放了就发一个 `pause` 停回去,最多问 `pausedSeekCheckAttempts` 次;这期间又排进来过别的控制就不再问。QQ 菜单那一项的
    /// 标题要晚将近一秒才变,不拿它判。只在 `commandQueue` 上调。见 02 章决策 118。
    private static func checkAfterPausedSeek(bundleID: String, serial: Int, attempt: Int) {
        commandQueue.asyncAfter(deadline: .now() + pausedSeekCheckInterval) {
            guard commandSerial == serial else { return }
            guard NowPlayingClientsProbe.snapshot(forBundleID: bundleID)?.playing == true else {
                if attempt < pausedSeekCheckAttempts { checkAfterPausedSeek(bundleID: bundleID, serial: serial, attempt: attempt + 1) }
                return
            }
            logger.notice("seek: \(bundleID, privacy: .public) started playing after a seek while paused, pausing it again (check \(attempt))")
            commandSerial &+= 1
            if let binaryPath = MediaControlClient.binaryPath() {
                _ = ProcessRunner.run(binaryPath, ["pause"], timeout: appleScriptTimeout)
            }
        }
    }

    /// 见 checkAfterPausedSeek。实测跳转后 QQ 那份会话 0.1~0.3 秒、Pine 约 0.1 秒就报在放。
    static let pausedSeekCheckInterval: TimeInterval = 0.25
    /// 见 checkAfterPausedSeek。
    static let pausedSeekCheckAttempts = 8

    /// 把秒数格式化成两个后端都吃、且能安全拼进 AppleScript 源码的字符串。抽成独立的纯
    /// 函数是为了能被 lyrimuse-selftest 覆盖——seek 本身要发子进程,测不了。
    ///
    /// 三件事:
    /// ① 固定 3 位小数。直接插值 Double 可能吐出 "2.2000000000000002" 这种长尾表示,
    ///    拼进 AppleScript 源码里不保险。
    /// ② locale 显式固定成 en_US_POSIX。实测核实过:`String(format)` **不带**
    ///    locale 参数时本来就不做本地化(输出 "2.200"),只有显式传一个逗号小数点的区域
    ///    (如 de_DE)才会吐 "2,200"。所以这里不是在修一个现存 bug,而是把"必须是点"这个
    ///    要求写死在代码里——这个字符串要拼进 AppleScript 源码,一旦变成逗号就是语法错误,
    ///    不该依赖"默认行为恰好正确"这种隐式前提。
    /// ③ 负值夹到 0。上界故意**不**在这里夹:这一层不知道曲目时长(调用方才知道),多传一点
    ///    由播放器自己处理(跳到结尾/切下一首,不会出错),在这里凭猜测夹反而会掩盖调用方的
    ///    计算错误。
    public static func seekArgument(forSeconds seconds: Double) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    /// 交给 media-control 的整条参数。跳转换成整数微秒:它先去掉数字开头的零再校验,`0.200` 成了 `.200`、不当数字拒收,
    /// 按秒给的话跳到第一秒以内一律发不出去。纯函数,selftest 覆盖。见 02 章决策 457。
    public nonisolated static func mediaControlCall(_ command: String, arguments: [String]) -> [String] {
        guard command == "seek", let first = arguments.first, let seconds = Double(first), seconds.isFinite else { return [command] + arguments }
        return [command, "--micros", String(Int(saturating: max(0, seconds) * 1_000_000))]
    }

    /// 播放控制发给谁。
    public enum ControlRoute: Equatable, Sendable {
        case appleMusicScript
        case spotifyScript
        case kasetScript
        case voxScript
        case mediaControl
        /// QQ / 网易云 / 酷狗 / Pine Player / Reamp / foobar2000 / MyGo Music 失焦时只按目标进程的播放菜单,汽水按它播放条上的键,
        /// IINA 按它音乐模式窗口上的键,any-listen 按它网页播放条上的键;跳转不走这条。
        case menuAccessibility(PlaybackPlayer, PlaybackMenuControl.Command)
        /// 跳转定向发给 Kaset 本体那份会话(`NowPlayingClientsProbe.sendSeek`),不发给系统当前会话。只有跳转走这条,见 `seekRoute`。
        case kasetDirect
        /// 直接发给洛雪本体:开放 API 连着走它,不行退到 `lxmusic://player/…`(`LXMusicOpenAPI.sendDirect`)。读数是开放 API
        /// 顶替来的、或焦点不在它身上而屏上这首是它的时候走这条。
        case lxMusicDirect
        /// 焦点被占、屏上这首是 Swinsian 时,播放 / 暂停、上下首发它自己的脚本;跳转不走这条(脚本只收整数秒)。
        case swinsianScript(PlaybackMenuControl.Command)
        /// 焦点被占、屏上这首是 VLC 时,播放 / 暂停、上下首发它自己的脚本;跳转不走这条(脚本只收整数秒)。
        case vlcScript(PlaybackMenuControl.Command)
        /// 焦点被占、屏上这首是 Plexamp 时,播放 / 暂停、上下首发到它的本机播放器接口(`PlexampPlayerAPI`)。
        case plexampAPI(PlaybackMenuControl.Command)
        /// 读数是 Audirvana 脚本顶替来的(它不往系统 Now Playing 报):播放 / 暂停、上下首、跳转都发它自己的脚本
        /// (`AudirvanaPlayerInfo.controlScript`)。
        case audirvanaScript
        /// 不发。焦点被别的 App 占着、屏上这首又没有 AppleScript 可发:media-control 的指令会落在占用者身上。
        /// 按 bundle id 定向发(`MRMediaRemoteSendCommandToApp`)也不行 —— 目标不接时它不报错,照样落到焦点上,
        /// 见 02 章决策 51。
        case withheld
    }

    /// 按实际回退目标决定控制通路。QQ / 网易云 / 酷狗 / 汽水 / Pine Player / Reamp / foobar2000 / MyGo Music 直查回退只允许三个已验证的 AX 动作,
    /// Swinsian、VLC 同样三个动作改发它自己的脚本,Plexamp 发到它的本机播放器接口;
    /// 其它无定向通路的命令仍不发。选择列表和前台窗口不能充当回退目标。`menuTargetMissing`:回退目标那几颗键此刻不在
    /// (IINA 只开着视频窗口、没有音乐模式窗口;any-listen 的网页树从没建好过、窗口又被盖住),跟没有通路一样不发、画灰。
    public static func controlRoute(exclusivelyAppleMusic: Bool, focusFallback: PlaybackPlayer?,
                                    focusHeldElsewhere: Bool = false, directQueryFallback: PlaybackPlayer? = nil,
                                    mediaControlCommand: String = "", menuTargetMissing: Bool = false) -> ControlRoute {
        if exclusivelyAppleMusic { return .appleMusicScript }
        switch focusFallback {
        case .appleMusic: return .appleMusicScript
        case .spotify: return .spotifyScript
        case .kaset: return .kasetScript
        case .vox: return .voxScript
        case .lxMusic where LXMusicOpenAPI.directControlCommands.contains(mediaControlCommand): return .lxMusicDirect
        case .audirvana where AudirvanaPlayerInfo.controlCommands.contains(mediaControlCommand): return .audirvanaScript
        // Serato DJ 不收任何外部控制(不进系统 Now Playing、没有脚本字典、界面自绘),发给系统会落到别家身上。
        case .seratoDJ: return .withheld
        default:
            guard focusHeldElsewhere else { return .mediaControl }
            if let player = directQueryFallback, PlaybackMenuControl.players.contains(player),
               let command = PlaybackMenuControl.Command(rawValue: mediaControlCommand) {
                return menuTargetMissing ? .withheld : .menuAccessibility(player, command)
            }
            if directQueryFallback == .lxMusic, LXMusicOpenAPI.directControlCommands.contains(mediaControlCommand) {
                return .lxMusicDirect
            }
            if directQueryFallback == .swinsian, let command = PlaybackMenuControl.Command(rawValue: mediaControlCommand) {
                return .swinsianScript(command)
            }
            if directQueryFallback == .vlc, let command = PlaybackMenuControl.Command(rawValue: mediaControlCommand) {
                return .vlcScript(command)
            }
            if directQueryFallback == .plexamp, let command = PlaybackMenuControl.Command(rawValue: mediaControlCommand) {
                return .plexampAPI(command)
            }
            return .withheld
        }
    }

    /// 跳转发给谁:`controlRoute` 判成发给系统当前会话、而这一刻在放的是 Kaset 时,定向发给 Kaset 本体。焦点落在它内嵌网页那份
    /// 会话、又在放时,发给系统当前会话的跳转不生效(见 02 章决策 94)。焦点被别的 App 占着(`.kasetScript`)不改:定向发的目标
    /// 不接时会落到焦点上。纯函数,selftest 覆盖。
    public static func seekRoute(_ route: ControlRoute, playerIsKaset: Bool) -> ControlRoute {
        route == .mediaControl && playerIsKaset ? .kasetDirect : route
    }

    /// 定向发给 Kaset 的一次跳转:目标秒数、跳转前在不在放(在放的,跳完停了要补播放)。
    struct KasetDirectSeek: Sendable {
        let seconds: Double
        let wasPlaying: Bool
    }

    /// 此刻发播放控制会不会被拦下(`ControlRoute.withheld`)。各展示面据此把上一首 / 播放暂停 / 下一首画灰、悬停时说明原因,
    /// 判据跟真发指令时是同一个(`currentBaseRoute`)。`LocalPlaybackSource` 每拍轮询收尾时读一次。
    /// 播放器选择用这一拍轮询在后台读到的那份(`lastReadSelected`),主线程上不读文件。
    public static func controlsWithheld() -> Bool {
        currentBaseRoute(mediaControlCommand: "toggle-play-pause", selected: PlaybackPlayerPreference.lastReadSelected) == .withheld
    }

    /// 每次控制与展示面可用性都从同一份焦点上下文决定;跳转仍按自己的指令判通路。
    private static func currentBaseRoute(mediaControlCommand: String,
                                         selected: Set<PlaybackPlayer> = PlaybackPlayerPreference.selected) -> ControlRoute {
        let focus = MediaControlClient.focusControlContext()
        return controlRoute(exclusivelyAppleMusic: selected == [.appleMusic],
                            focusFallback: focus.scriptTarget,
                            focusHeldElsewhere: focus.heldElsewhere,
                            directQueryFallback: focus.directQueryTarget,
                            mediaControlCommand: mediaControlCommand,
                            menuTargetMissing: menuTargetMissing(directQueryTarget: focus.directQueryTarget,
                                                                 iinaMusicWindowOpen: IINAControls.musicWindowOpen(),
                                                                 anyListenTreeUnreachable: AnyListenControls.treeUnreachableNow(),
                                                                 bodianWindowOpen: BodianControls.windowOpen()))
    }

    /// 回退目标那几颗键此刻在不在:IINA 看音乐模式窗口最近一次看到是不是关着的(见 02 章决策 317);any-listen 看网页树够不够得着
    /// (`AnyListenControls.treeUnreachable`,见 02 章决策 331);波点看窗口是不是关掉了(见 02 章决策 388)。别家都当在。纯函数,selftest 覆盖。
    public static func menuTargetMissing(directQueryTarget: PlaybackPlayer?, iinaMusicWindowOpen: Bool?,
                                         anyListenTreeUnreachable: Bool = false, bodianWindowOpen: Bool? = nil) -> Bool {
        switch directQueryTarget {
        case .iina: return iinaMusicWindowOpen == false
        case .anyListen: return anyListenTreeUnreachable
        case .bodian: return bodianWindowOpen == false
        default: return false
        }
    }

    /// `kasetScript` 为 nil = Kaset 的字典里没有这个动作:焦点回退到它时不发,理由同 `.withheld`。
    @MainActor
    private static func dispatch(appleScript: String, spotifyScript: String, kasetScript: String?, voxScript: String,
                                 mediaControlCommand: String, sentAs: String? = nil, completion: Completion?) {
        let route = dispatchRoute(appleScript: appleScript, spotifyScript: spotifyScript, kasetScript: kasetScript,
                                  voxScript: voxScript, mediaControlCommand: mediaControlCommand, sentAs: sentAs, completion: completion)
        if case .menuAccessibility? = route { return } // 菜单通路由后台 AX 结果回报,不能把入队当成功。
        completion?(route)
    }

    /// 交回排入的通路;没有通路返回 nil。菜单通路另通过 completion 回报实际 AX 结果。`sentAs`:通路照 `mediaControlCommand` 选,
    /// 走 media-control 时换成这一条发。
    private static func dispatchRoute(appleScript: String, spotifyScript: String, kasetScript: String?, voxScript: String,
                                      mediaControlCommand: String, sentAs: String? = nil, mediaControlArguments: [String] = [],
                                      kasetDirectSeek: KasetDirectSeek? = nil,
                                      completion: Completion? = nil) -> ControlRoute? {
        let base = currentBaseRoute(mediaControlCommand: mediaControlCommand)
        let route = seekRoute(base, playerIsKaset: kasetDirectSeek != nil)
        let superseded = mediaControlCommand == "seek" ? seekQueue.enqueue(route) : nil
        switch route {
        case .appleMusicScript:
            runAppleScript(appleScript, unless: superseded)
        case .spotifyScript:
            runAppleScript(spotifyRunningGuard + spotifyScript, unless: superseded)
        case .kasetScript:
            guard let kasetScript else {
                return withhold(mediaControlCommand, reason: "Kaset has no AppleScript command for it")
            }
            runAppleScript(kasetRunningGuard + kasetScript)
        case .voxScript:
            runAppleScript(voxRunningGuard + voxScript, unless: superseded)
        case .mediaControl:
            runMediaControl(sentAs ?? mediaControlCommand, arguments: mediaControlArguments, unless: superseded)
        case .kasetDirect:
            guard let kasetDirectSeek else { return nil }
            runKasetDirectSeek(kasetDirectSeek, fallbackCommand: mediaControlCommand, fallbackArguments: mediaControlArguments)
        case .menuAccessibility(let player, let command):
            dispatchMenuAccessibility(command, for: player, completion: completion)
        case .swinsianScript(let command):
            runAppleScript(swinsianRunningGuard + swinsianControlScript(command))
        case .vlcScript(let command):
            runAppleScript(vlcGuardedScript(vlcControlScript(command)))
        case .audirvanaScript:
            guard let appID = AudirvanaPlayerInfo.runningBundleID() else {
                return withhold(mediaControlCommand, reason: "Audirvana is not running")
            }
            guard let script = AudirvanaPlayerInfo.controlScript(mediaControlCommand, arguments: mediaControlArguments,
                                                                 appID: appID) else {
                return withhold(mediaControlCommand, reason: "Audirvana has no AppleScript command for it")
            }
            runAppleScript(script)
        case .plexampAPI(let command):
            commandQueue.async {
                commandSerial &+= 1
                if !PlexampPlayerAPI.shared.send(command) {
                    _ = withhold(mediaControlCommand, reason: "Plexamp: player API unreachable")
                }
            }
        case .lxMusicDirect:
            let arguments = mediaControlArguments
            commandQueue.async {
                commandSerial &+= 1
                if !LXMusicOpenAPI.shared.sendDirect(mediaControlCommand, arguments: arguments) {
                    _ = withhold(mediaControlCommand, reason: "LX Music: no direct way for it (open API off)")
                }
            }
        case .withheld:
            return withhold(mediaControlCommand, reason: "now playing focus is held by another app")
        }
        return route
    }

    /// 菜单 / 播放条通路的三个动作与已有控制共用串行队列。press 是 AX 边界,selftest 用阻塞桩验证主线程仍可服务和失败回报。
    public static func dispatchMenuAccessibility(
        _ command: PlaybackMenuControl.Command, for player: PlaybackPlayer,
        press: @escaping @Sendable (PlaybackMenuControl.Command, PlaybackPlayer) -> PlaybackMenuControl.Outcome = { PlaybackMenuControl.press($0, for: $1) },
        completion: Completion? = nil
    ) {
        commandQueue.async {
            commandSerial &+= 1
            let outcome = press(command, player)
            if outcome != .pressed {
                _ = withhold(command.rawValue, reason: "\(player.rawValue) accessibility: \(outcome)",
                             failure: outcome == .notTrusted ? .accessibilityPermissionRequired : .unavailable)
            }
            DispatchQueue.main.async { completion?(outcome == .pressed ? .menuAccessibility(player, command) : nil) }
        }
    }

    private static func withhold(_ command: String, reason: String,
                                 failure: WithheldReason = .unavailable) -> ControlRoute? {
        logger.notice("playback control withheld (\(command, privacy: .public)): \(reason, privacy: .public)")
        DispatchQueue.main.async { onControlWithheld?(failure) }
        return nil
    }

    /// 问播放器要状态的超时上限。
    ///
    /// 正常一次往返约 100ms(实测:Music 90ms / Spotify 101ms)。给到 5 秒纯粹是兜底 ——
    /// 关键在于它**远小于 AppleScript 自己 60 秒的默认超时**:Music.app 一旦无响应
    /// (大曲库、iCloud 同步时并不罕见),没有这道闸就是整条链路停一分钟,表现为悬浮
    /// 歌词莫名其妙不动了。
    static let appleScriptTimeout: TimeInterval = 5

    // 下面两个 runXxx 对调用方是**发完就不管**:指令排进一条串行队列,在那里等子进程跑完(带超时)。
    // 串行是为了顺序 —— 连按「下一首」「上一首」时各自起一个 osascript 谁先落地没保证;带超时是为了
    // Music 卡住时不越堆越多挂着的 osascript(没有超时的话每点一下多挂一个,直到 AppleScript 自己的
    // 60 秒默认超时)。调用方照旧不阻塞。
    private static let commandQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.playback-commands",
                                                    qos: .userInitiated)

    /// 排进 `commandQueue` 的播放控制的序号,只在 `commandQueue` 上读写。定向跳转之后补不补播放,靠它认「这期间又发过别的控制」。
    nonisolated(unsafe) private static var commandSerial = 0
    /// 定向发给 Kaset 的跳转发出后多久核一次它停没停(见 `runKasetDirectSeek`)。
    static let kasetSeekResumeCheckDelay: TimeInterval = 1.0

    /// 排在 `commandQueue` 里的跳转。
    private static let seekQueue = SeekQueue()

    private static func runAppleScript(_ script: String, unless superseded: (@Sendable () -> Bool)? = nil) {
        commandQueue.async {
            guard superseded?() != true else { return }
            commandSerial &+= 1
            _ = ProcessRunner.run("/usr/bin/osascript", ["-e", script], timeout: appleScriptTimeout)
        }
    }

    /// 跟 runAppleScript 的区别:这个要**等**子进程结束并取回 stdout,失败(非零退出)返回
    /// nil。上面那个是"发完就不管"的写指令,这个给需要读回值、或者需要知道这条脚本到底
    /// 有没有成功的场景用(见 favoritedState/setFavorited 的属性名兜底)。
    ///
    /// 会阻塞到子进程结束,调用方负责别在主线程上调。
    private static func runAppleScriptCapturing(_ script: String) -> String? {
        // stderr 由 ProcessRunner 丢进 nullDevice:属性名不认时 osascript 会往 stderr 打
        // 一段编译错误,那是这里预期内的兜底路径,不该污染 App 自己的日志。
        guard let r = ProcessRunner.run(
            "/usr/bin/osascript", ["-e", script], timeout: appleScriptTimeout),
            r.succeeded
        else { return nil }
        return r.stdoutText
    }

    // 二进制路径解析复用 MediaControlClient.binaryPath()(同目录,读取状态那条路径
    // 也要用这同一个二进制),不重复各写一份。
    private static func runMediaControl(_ command: String, arguments: [String] = [],
                                        unless superseded: (@Sendable () -> Bool)? = nil) {
        guard let binaryPath = MediaControlClient.binaryPath() else {
            _ = withhold(command, reason: "media-control binary not found")
            return
        }
        commandQueue.async {
            guard superseded?() != true else { return }
            commandSerial &+= 1
            // 判通路到起子进程之间浏览器或换歌撤会话的原生播放器可能刚撤了会话,这时发出去会落到别家
            // (见 `MediaControlClient.webHostSessionGone`、`nativeGapSessionGone`)。
            if MediaControlClient.webHostSessionGone() {
                _ = withhold(command, reason: "web player dropped its session")
                return
            }
            if MediaControlClient.nativeGapSessionGone() {
                _ = withhold(command, reason: "player dropped its session between tracks")
                return
            }
            // 酷狗概念版恢复时多半一帧不报,自己发出的播放 / 切换记下来当恢复时刻(见 KugouLiteNowPlaying);iPad 版认跳转帧是不是
            // 自己发的跳转(见 KugouIPadNowPlaying.seekLead)。
            KugouLiteNowPlaying.noteCommandSent(command, arguments: arguments)
            KugouIPadNowPlaying.noteCommandSent(command, arguments: arguments)
            _ = ProcessRunner.run(binaryPath, mediaControlCall(command, arguments: arguments), timeout: appleScriptTimeout)
        }
    }

    /// 定向给 Kaset 发跳转(`.kasetDirect`),发不出去退回 media-control。跳转前在放的,`kasetSeekResumeCheckDelay` 之后问一次
    /// Kaset,停了就补一个 `play`;这期间又排进来过别的控制就不补(见 02 章决策 94)。
    private static func runKasetDirectSeek(_ seek: KasetDirectSeek, fallbackCommand: String, fallbackArguments: [String]) {
        commandQueue.async {
            commandSerial &+= 1
            let serial = commandSerial
            guard NowPlayingClientsProbe.sendSeek(toBundleID: PlaybackPlayer.kaset.bundleIdentifier, seconds: seek.seconds) else {
                logger.notice("seek: direct send to Kaset failed, sending through media-control")
                if let binaryPath = MediaControlClient.binaryPath() {
                    _ = ProcessRunner.run(binaryPath, mediaControlCall(fallbackCommand, arguments: fallbackArguments), timeout: appleScriptTimeout)
                }
                return
            }
            guard seek.wasPlaying else { return }
            commandQueue.asyncAfter(deadline: .now() + kasetSeekResumeCheckDelay) {
                guard commandSerial == serial,
                      let out = runAppleScriptCapturing(kasetRunningGuard + #"tell application "Kaset" to get player info"#),
                      let reading = KasetPlayerInfo.reading(fromJSON: Data(out.utf8)),
                      KasetPlayerInfo.shouldResumeAfterSeek(wasPlaying: seek.wasPlaying, reading: reading)
                else { return }
                logger.notice("seek: Kaset paused itself after the direct seek, sending play")
                commandSerial &+= 1
                _ = ProcessRunner.run("/usr/bin/osascript", ["-e", kasetRunningGuard + #"tell application "Kaset" to play"#],
                                      timeout: appleScriptTimeout)
            }
        }
    }
}
