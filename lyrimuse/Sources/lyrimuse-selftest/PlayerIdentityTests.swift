import ApplicationServices
import LyrimuseCore
import Foundation

// 播放器身份 / 信任列表 / 播放模式 / 多选 / 健康徽标。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias API = LXMusicOpenAPI
private typealias C = MusicPlaybackController
private typealias Command = PlaybackMenuControl.Command
private typealias Controller = MusicPlaybackController
private typealias H = PlayerGapHold
private typealias L = LocalPlaybackSource
private typealias LF = LaunchFocusReturn
private typealias LX = LXMusicFavoriteControl
private typealias Landing = LocalPlaybackSource.SeekLanding
private typealias Later = LXMusicPlayLater
private typealias Line = PlayerTitleSplit.StreamDelayLine
private typealias MC = MediaControlClient
private typealias Menu = PlaybackMenuControl
private typealias Mode = MusicPlaybackController.MusicPlaybackMode
private typealias N = NetEaseMenuControl
private typealias O = PlayerOpenFile
private typealias Outcome = PlaybackMenuControl.Outcome
private typealias PH = PlayerHealth
private typealias PL = PlayerLinkage
private typealias Plan = AutomationRequestPlan
private typealias Q = QQMusicMenuControl
private typealias R = ReampMenuControl
private typealias RV = ReampVolume
private typealias Route = MusicPlaybackController.ControlRoute
private typealias Soda = SodaMusicControl
private typealias T = TrustedPlayers
private typealias TP = TrustedPlayers
private typealias Tags = LocalAudioFileTags
private typealias W = BrowserWebApp
private typealias X = KuwoModeControl
private typealias Y = YouTubeMusicWebControls

private typealias PlaybackPlayerSet = Set<PlaybackPlayer>

// 桩:按一下进一档,`drops` 里的第几下(从 1 数)被吞掉;`lag` 是按下后要读几次才看得到新档。
private final class ModeKey {
    var mode: X.Mode
    var presses = 0
    var drops: Set<Int>
    var lag: Int
    var pendingReads = 0
    var pendingMode: X.Mode?
    init(_ mode: X.Mode, drops: Set<Int> = [], lag: Int = 0) { self.mode = mode; self.drops = drops; self.lag = lag }
    func press() {
        presses += 1
        guard !drops.contains(presses) else { return }
        let next = X.cycle[(X.cycle.firstIndex(of: pendingMode ?? mode)! + 1) % X.cycle.count]
        if lag == 0 { mode = next } else { pendingMode = next; pendingReads = lag }
    }
    func read() -> X.Mode? {
        if let pending = pendingMode {
            pendingReads -= 1
            if pendingReads <= 0 { mode = pending; pendingMode = nil }
        }
        return mode
    }
}

// 桩:先读、一样不按;不一样按一下,读回变过来才算(MenuTitleFavorite.write,QQ / 网易云 / 酷狗 / 酷我共用)。
private final class Heart {
    var state: Bool?
    var presses = 0
    var reads = 0
    var pressWorks = true
    var flipsAfterReads = 0
    var pendingFlip = false
    init(_ state: Bool?) { self.state = state }
    func read() -> Bool? {
        reads += 1
        if pendingFlip {
            flipsAfterReads -= 1
            if flipsAfterReads <= 0, let s = state { state = !s; pendingFlip = false }
        }
        return state
    }
    func press() -> Bool {
        presses += 1
        guard pressWorks else { return false }
        pendingFlip = true
        return true
    }
}

/// 一处按播放器分派的地方。rawValue 是这一列的说明,报错时原样打出来:它管什么、在哪改。
private enum On: String, CaseIterable {
    case controlScript = "焦点被占时播放控制改发它自己的 AppleScript(MusicPlaybackController.controlRoute)"
    case appleScriptSnapshot = "焦点被占时经 AppleScript 读快照、播放中整份顶替系统那份(MediaControlClient 的 snapshotAfterFocusLost / adaptedSnapshot)"
    case channelFallback = "media-control 通道坏了时直接问它(MediaControlClient.channelFallbackCandidates / snapshotWhileChannelBroken)"
    case extendedControls = "播放模式与音量(MusicPlaybackController.supportsExtendedControls 及 extendedControlsState / playbackMode / setPlaybackMode / soundVolume / setSoundVolume)"
    case repeatOne = "单曲循环(MusicPlaybackController.supportsRepeatOne)"
    case favorite = "喜欢(MusicPlaybackController.supportsFavorite 及 favoritedState / setFavorited)"
    case resume = "停播页「继续播放」(App 侧 IdlePlaybackActions.canResume / resume)"
    case gaplessLead = "自然切歌、单曲循环回绕的超前量估计(LocalPlaybackSource.carriesGaplessLead)"
    case lateAnchorProbe = "晚锚点探针(LocalPlaybackSource.shouldProbeLateAnchor)"
    case learnsAnchorLag = "锚点滞后学习(LocalPlaybackSource.learnsAnchorLag)"
    case holdsAnchorLagSeed = "开播按学到的锚点滞后补的那截跟着锚点保持(LocalPlaybackSource.holdsAnchorLagSeed)"
    case seedsLagOnLoopRestart = "单曲循环回到开头按开播补学到的锚点滞后(LocalPlaybackSource.seedsAnchorLagOnLoopRestart)"
    case lagScalesWithRate = "锚点滞后按墙钟记、倍速放时乘倍速补(LocalPlaybackSource.anchorLagScalesWithRate)"
    case loopRestartAtPlayingSignal = "单曲循环回到开头从在放信号起算(LocalPlaybackSource.startsLoopRestartAtPlayingSignal)"
    case followsRepublishedAnchors = "跟随重发锚点(LocalPlaybackSource.followsRepublishedAnchors)"
    case snapsToReportedPosition = "偏差过线直接对齐读数(LocalPlaybackSource.snapsToReportedPosition)"
    case resetAnchorCorrection = "按先到的归零锚点补晚打的开播锚点(MediaControlClient.correctsFromResetAnchor)"
    case pausedAnchorStartsOnPlay = "暂停中发布的锚点改从起播时刻算(MediaControlClient.startsPausedAnchorOnPlay)"
    case stampsCaptureTime = "读数带上读到的时刻(MediaControlClient.stampsCaptureTime)"
    case arrivesWhole = "快照整份读来、不按撕裂快照处理(TornTrackHold.arrivesWhole)"
    case adSharesTrackIdentity = "广告跟正片共用一首的身份(LocalPlaybackSource.adSharesTrackIdentity)"
    case systemNeverHasArtwork = "系统会话里从来没有封面(CoverArtReplacementGate.systemNeverHasArtwork)"
    case spatialAudioOffset = "叠加空间音频版的歌词偏移(LocalPlaybackSource.spatialAudioOffsetMs)"
    case catalogMenuRows = "歌词窗口「⋯」菜单里本平台的目录入口(App 侧 LyricsMoreMenuModel.platformRows)"
}

// 写入:每一下照日志里最新的档算下一下按什么;按了没生效就重按;重按之后日志晚到、多进了一档,以最后读到的为准。
// 桩:按键立刻改 Amazon 的真实状态,日志要再读 lag 次才看得到;前 drop 下按了不生效;flipsShuffle 时不管按哪颗都只翻随机。
private final class FakeAmazon {
    var real: AmazonMusicModeControl.Settings
    var logged: AmazonMusicModeControl.Settings
    var queued: [(left: Int, state: AmazonMusicModeControl.Settings)] = []
    var drop: Int
    let lag: Int
    let flipsShuffle: Bool
    var pressed: [String] = []
    init(_ s: AmazonMusicModeControl.Settings, lag: Int = 0, drop: Int = 0, flipsShuffle: Bool = false) {
        real = s
        logged = s
        self.lag = lag
        self.drop = drop
        self.flipsShuffle = flipsShuffle
    }
    func press(_ button: String) -> Bool {
        pressed.append(button)
        if drop > 0 {
            drop -= 1
            return true
        }
        if button == "shuffle" || flipsShuffle {
            real.shuffle = !(real.shuffle ?? false)
        } else {
            let cycle = ["NONE", "ALL", "ONE"]
            real.repeatSetting = cycle[((cycle.firstIndex(of: real.repeatSetting ?? "NONE") ?? 0) + 1) % cycle.count]
        }
        queued.append((left: lag, state: real))
        return true
    }
    func read() -> AmazonMusicModeControl.Settings? {
        queued = queued.map { (left: $0.left - 1, state: $0.state) }
        while let first = queued.first, first.left < 0 {
            logged = first.state
            queued.removeFirst()
        }
        return logged
    }
}

@MainActor
func runPlayerIdentityTests() {
    pausedFocusChecks()
    // MyGo 的系统控制与失焦主菜单控制共用既有通路,固定的菜单标题不提供播放状态。
    do {
        let player = PlaybackPlayer.mygoMusic
        for (title, command) in [("播放/暂停", Menu.Command.playPause), ("Play/Pause", .playPause),
                                 ("下一首", .nextTrack), ("Next", .nextTrack), ("上一首", .previousTrack), ("Previous", .previousTrack)] {
            expectEqual(Menu.command(forMenuTitle: title, player: player), command, "MyGo 主菜单: 精确匹配 \(title)")
        }
        for title in ["Play", "Pause", "播放", "暂停", "Like/Unlike", "Shuffle", "Change Repeat Mode", "Next Playlist"] {
            expectEqual(Menu.command(forMenuTitle: title, player: player), nil, "MyGo 主菜单: 不推断其它动作 \(title)")
        }
        expectEqual(Menu.titleShowsState(player), false, "MyGo: 固定的 toggle 标题不作播放真值")
        for command in [Menu.Command.playPause, .nextTrack, .previousTrack] {
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                directQueryFallback: player, mediaControlCommand: command.rawValue), Route.mediaControl,
                "MyGo: 正常焦点不依赖 AX 权限")
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command.rawValue),
                Route.menuAccessibility(player, command), "MyGo: 失焦只按自身菜单")
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, mediaControlCommand: command.rawValue), Route.withheld,
                "MyGo: 没有实际回退目标时不猜选中的播放器")
        }
        for command in ["seek", "", "unknown"] {
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command), Route.withheld,
                "MyGo: 失焦无定向通路时不控制媒体焦点占用者")
        }
        expectEqual(MediaControlClient.directQueryPlayer(forBundleID: player.bundleIdentifier), player,
                    "MyGo: 失焦后可按 bundle ID 读取自身会话")
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: player.bundleIdentifier), true, "MyGo: 正常焦点允许跳转")
        expectEqual(player.nativeLyricSource, "localfile",
                    "MyGo: 同源歌词是正在放的本机文件旁的 .lrc 和内嵌歌词(它自己显示的那份);放插件音源时没有这一路候选,不算落选")
    }
    // ---- bundleID → 数据源档位映射 ----
    do {
        expectEqual(L.positionSourceTier(forBundleID: "com.apple.Music") == .precise, true,
                    "档位映射: Apple Music → precise")
        // Spotify 跟 Apple Music 一样走 AppleScript 整份顶替(MediaControlClient.adaptedSnapshot),
        // 读到的是播放器自己的钟 —— 这一档同时关掉整套 MediaRemote 锚点补偿(自然切歌偏置 /
        // repeat-one 回绕 / 晚锚点探针 / SpotifyPositionProbe 的位置纠正)。判错档不会报错,
        // 只会让那套补偿拿轮询噪声当"锚点超前量"估出来,变成整曲恒定偏移。
        expectEqual(L.positionSourceTier(forBundleID: "com.spotify.client") == .precise, true,
                    "档位映射: Spotify → precise(AppleScript player position)")
        expectEqual(L.positionSourceTier(forBundleID: "com.tencent.QQMusicMac") == .noisyFloored, true,
                    "档位映射: QQ 音乐 → noisyFloored")
        expectEqual(L.positionSourceTier(forBundleID: "com.netease.163music") == .noisyFloored, true,
                    "档位映射: 网易云 → noisyFloored")
        // 酷狗归 cleanExtrapolated 是实测定的:它播放期间不刷新锚点,位置全靠墙钟外推,
        // 23 秒累计偏差 +0.0011s、小数位完全连续(不是 QQ 那种整秒下取整)。归错档会给它
        // 挂上前向棘轮,而棘轮的前提对纯外推源不成立。
        expectEqual(L.positionSourceTier(forBundleID: "com.kugou.mac.Music") == .cleanExtrapolated, true,
                    "档位映射: 酷狗 → cleanExtrapolated(2026-08-21 实测:纯外推、无量化)")
        expectEqual(L.shouldRatchetForward(reported: 10, predicted: 5, tier: .cleanExtrapolated), false,
                    "档位映射: 酷狗这一档不吃前向棘轮")
        // 翻了默认档:noisyFloored 的两样东西(1.0s 大门槛 + 前向棘轮)只对**整秒
        // 量化**的源成立(棘轮前提是"报告值 ≤ 真实位置"),而实测所有走 media-control 的源都是
        // 纯外推、无量化(酷狗 23 秒累计偏差 +0.0011s;Arc 小数位完全连续)。所以量化源是少数派,
        // 显式登记它们、其余走 cleanExtrapolated。nil 也走这一档:"保守"应该是"别用前提不成立
        // 的棘轮",不是"选门槛最大的那一档"。
        expectEqual(L.positionSourceTier(forBundleID: nil) == .cleanExtrapolated, true,
                    "档位映射: 没有来源信息时归 cleanExtrapolated(不套前提不成立的棘轮)")
        expectEqual(L.positionSourceTier(forBundleID: "company.thebrowser.Browser") == .cleanExtrapolated,
                    true, "档位映射: 信任的未知 App(实测纯外推)归 cleanExtrapolated")
        expectEqual(L.shouldRatchetForward(reported: 10, predicted: 5,
                                           tier: L.positionSourceTier(forBundleID: "company.thebrowser.Browser")),
                    false, "档位映射: 未知源不吃前向棘轮")
        // 档位是整套锚点补偿的总开关 —— 走 AppleScript 的两家一条都不该触发。
        for (name, bundle) in [("Apple Music", "com.apple.Music"), ("Spotify", "com.spotify.client")] {
            let tier = L.positionSourceTier(forBundleID: bundle)
            expectEqual(tier == .precise, true, "档位映射: \(name) 归 precise")
            expectEqual(L.shouldProbeLateAnchor(reported: 10, predicted: 11, tier: tier), false,
                        "锚点补偿: \(name)(precise)不问晚锚点探针")
            expectEqual(L.shouldRatchetForward(reported: 10, predicted: 5, tier: tier), false,
                        "锚点补偿: \(name)(precise)不吃前向棘轮")
            expectEqual(L.isFrozenReport(reportedAdvance: 0, gap: 2.0, rate: 1, tier: tier), false,
                        "锚点补偿: \(name)(precise)不走冻结锚点守卫")
        }
    }

    // ---- MusicPlaybackMode: 循环键的档位轮换(nextRepeat),按播放器有哪几档循环分三套 ----
    //
    // Apple Music / Kaset / Amazon 关 → 列表循环 → 单曲循环 → 关;Spotify 的 AppleScript 字典里 `repeating` 只是布尔,够不到
    // 单曲循环,关 ↔ 列表循环;QQ 音乐没有列表循环,关 ↔ 单曲循环。轮换必须**闭合**:从哪一档起步,反复点下去都要能回到原点,
    // 否则按钮会卡在一个出不来的档位上;也永远不能落到这个播放器没有的那一档。
    do {

        // 例外是**只能离开、回不去**的过渡态,能一步走掉就够了:随机(循环键不产出它,随机开着时点循环从关的下一档起),
        // 以及这个播放器没有的那一档(用户在 Apple Music 里开着单曲循环、再切到 Spotify 播放时可能读到)。
        for (allowsOne, allowsAll) in [(true, true), (false, true), (true, false)] {
            for start in Mode.allCases {
                var cur = start
                var seen: [Mode] = []
                for _ in 0..<4 {
                    cur = cur.nextRepeat(allowsRepeatOne: allowsOne, allowsRepeatAll: allowsAll)
                    seen.append(cur)
                }
                let startIsTransient = start == .shuffle || (start == .repeatOne && !allowsOne) || (start == .repeatAll && !allowsAll)
                if !startIsTransient {
                    expectEqual(seen.contains(start), true,
                                "循环键: 单曲=\(allowsOne) 列表循环=\(allowsAll) 从 \(start.rawValue) 起步能转回原点")
                }
                expectEqual(seen.contains(.repeatOne) && !allowsOne, false,
                            "循环键: 没有单曲循环的播放器永远不会落到单曲档(列表循环=\(allowsAll),从 \(start.rawValue) 起)")
                expectEqual(seen.contains(.repeatAll) && !allowsAll, false,
                            "循环键: 没有列表循环的播放器永远不会落到列表循环(从 \(start.rawValue) 起)")
                expectEqual(seen.contains(.shuffle), false, "循环键: 循环键从不产出随机(从 \(start.rawValue) 起)")
            }
        }

        // 能力表:单曲循环按播放器;网易云、酷狗连扩展控制都没有(.app 无 .sdef)
        expectEqual(MusicPlaybackController.supportsRepeatOne(.appleMusic), true, "能力: Apple Music 有单曲循环")
        expectEqual(MusicPlaybackController.supportsRepeatOne(.spotify), false, "能力: Spotify 没有单曲循环")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.appleMusic), true, "能力: Apple Music 支持音量/模式")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.spotify), true, "能力: Spotify 支持音量/模式")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.qqMusic), true, "能力: QQ音乐支持模式(菜单栏「播放模式」)")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.netease), false, "能力: 网易云不支持")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.kugou), false, "能力: 酷狗不支持(无 .sdef)")
        expectEqual(MusicPlaybackController.supportsRepeatOne(.kugou), false, "能力: 酷狗没有单曲循环")
        expectEqual(MusicPlaybackController.supportsExtendedControls(.kaset), true, "能力: Kaset 支持音量/模式")
        expectEqual(MusicPlaybackController.supportsRepeatOne(.kaset), true, "能力: Kaset 有单曲循环")
        expectEqual(MusicPlaybackController.supportsFavorite(.appleMusic) && MusicPlaybackController.supportsFavorite(.kaset),
                    true, "能力: Apple Music、Kaset 有喜欢")
        expectEqual(MusicPlaybackController.supportsFavorite(.spotify), false, "能力: Spotify 没有喜欢")
        expectEqual(MusicPlaybackController.supportsFavorite(.netease), true,
                    "能力: 网易云有喜欢(菜单栏「喜欢歌曲」,没有播放模式和音量)")
        expectEqual(MusicPlaybackController.supportsFavorite(.kugou), true,
                    "能力: 酷狗有喜欢(按菜单栏「喜欢歌曲」,读播放条那颗心)")
        expectEqual(MusicPlaybackController.supportsFavorite(.amazonMusic), true,
                    "能力: Amazon 有喜欢(加进资料库,读本地资料库)")
        expectEqual(MusicPlaybackController.supportsFavorite(.soda), true,
                    "能力: 汽水有喜欢(底部播放条那颗心,全屏播放页读不出)")

        // 播放控制发给谁:media-control 的指令作用于系统焦点,焦点被别的 App 占着、屏上这首靠 AppleScript
        // 回退问到时,要直接发给那个播放器,否则网页视频被暂停 / 被切走。
        let route = { MusicPlaybackController.controlRoute(exclusivelyAppleMusic: $0, focusFallback: $1) }
        expectEqual(route(true, nil), Route.appleMusicScript, "控制分派: 只勾 Apple Music → AppleScript")
        expectEqual(route(false, nil), Route.mediaControl, "控制分派: 焦点正常 → media-control")
        expectEqual(route(false, .appleMusic), Route.appleMusicScript, "控制分派: 焦点被占、回退到 Apple Music → 发给 Music.app")
        expectEqual(route(false, .spotify), Route.spotifyScript, "控制分派: 焦点被占、回退到 Spotify → 发给 Spotify")
        expectEqual(route(false, .qqMusic), Route.mediaControl, "控制分派: 没有 AppleScript 的播放器 → 仍走 media-control")
        let held = { MusicPlaybackController.controlRoute(exclusivelyAppleMusic: $0, focusFallback: $1, focusHeldElsewhere: true) }
        expectEqual(held(false, nil), Route.withheld,
                    "控制分派: 焦点被占、屏上这首靠直查问到(没有 AppleScript) → 不发,发了会控到网页视频")
        expectEqual(held(false, .spotify), Route.spotifyScript, "控制分派: 焦点被占但能发 AppleScript → 照发 AppleScript")
        expectEqual(held(true, nil), Route.appleMusicScript, "控制分派: 只勾 Apple Music → 不受焦点影响")
        // 洛雪:读数是开放 API 顶上来的(焦点回退到它),或焦点被占、屏上这首是它被撤会话保持出来的,都直接发给它。
        for command in ["toggle-play-pause", "next-track", "previous-track", "seek"] {
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: .lxMusic,
                                                             mediaControlCommand: command), Route.lxMusicDirect,
                        "控制分派: 回退到洛雪 → 直接发给它(\(command))")
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                             directQueryFallback: .lxMusic, mediaControlCommand: command),
                        Route.lxMusicDirect, "控制分派: 焦点被占、屏上这首是洛雪 → 直接发给它(\(command))")
        }
        expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: .lxMusic, mediaControlCommand: "x"),
                    Route.mediaControl, "控制分派: 洛雪接不了的指令照旧")
        expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                                                         directQueryFallback: .lxMusic, mediaControlCommand: "next-track"),
                    Route.mediaControl, "控制分派: 焦点正常时洛雪照走 media-control")
        // QQ 有声节目:歌曲详情的 track_info.version 是 7(02 章决策 118)。
        func detail(_ body: String) -> Data { Data(body.utf8) }
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":0,"songinfo":{"code":0,"data":{"track_info":{"version":7,"name":"通史-000引言"}}}}"#)),
                    true, "QQ 有声节目: version 7")
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":0,"songinfo":{"code":0,"data":{"track_info":{"version":0,"name":"A.I.N.Y."}}}}"#)),
                    false, "QQ 有声节目: 歌是 version 0")
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":0,"songinfo":{"code":0,"data":{"track_info":{"version":15}}}}"#)),
                    false, "QQ 有声节目: 别的版本号(现场版之类)也是歌")
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":0,"songinfo":{"code":404}}"#)), false, "QQ 有声节目: 没有这首算不是")
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":0,"songinfo":{"code":0,"data":{}}}"#)) == nil, true,
                    "QQ 有声节目: 形状不对不下结论")
        expectEqual(QQSongInfo.isSpokenAudio(fromDetail: detail(#"{"code":500001}"#)) == nil, true, "QQ 有声节目: 风控不下结论")
        do {
            var tracker = PlaybackStateFile.Tracker()
            let tags = PlaybackStateFile.Tags(title: "通史-000引言", artist: "茂桐笙花", album: "通史")
            func encoded(_ spoken: Bool?, pending: Bool? = nil) -> String {
                let input = PlaybackStateFile.Input(player: PlaybackPlayer.qqMusic.bundleIdentifier, title: tags.title, artist: tags.artist,
                                                    album: tags.album, raw: tags, appliedFixRev: 0, playing: true, durationSecs: 261,
                                                    positionSecs: 1, spoken: spoken, spokenPending: pending)
                let content = tracker.advance(input, now: Date())
                return (content.track.flatMap { try? JSONEncoder().encode($0) }).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            expectEqual(encoded(true).contains(#""spoken":true"#), true, "播放状态: 有声节目写 spoken:true")
            expectEqual(encoded(nil).contains(#""spoken""#), false, "播放状态: 还没判出来不写这个键(引擎按「还在判」等)")
            expectEqual(encoded(nil, pending: true).contains(#""spoken_pending":true"#), true, "播放状态: Spotify 网页版没认出来时写 spoken_pending")
            expectEqual(encoded(nil).contains("spoken_pending"), false, "播放状态: 不用等时不写 spoken_pending")
        }
        // 酷狗听书:引擎读它的队列判,记进条目的 player_spoken;App 拿条目下结论(02 章决策 195)。
        expectEqual(EnrichCacheReader.spokenVerdict(playerSpoken: true, playerSongID: "780459243"), true, "酷狗有声: 条目记了有声")
        expectEqual(EnrichCacheReader.spokenVerdict(playerSpoken: true, playerSongID: nil), true, "酷狗有声: 只记了有声也算")
        expectEqual(EnrichCacheReader.spokenVerdict(playerSpoken: nil, playerSongID: "1"), false,
                    "酷狗有声: 引擎读过队列记了歌曲 id、没记有声是歌")
        expectEqual(EnrichCacheReader.spokenVerdict(playerSpoken: nil, playerSongID: nil) == nil, true, "酷狗有声: 都没有还在判")
        expectEqual(EnrichCacheReader.spokenVerdict(playerSpoken: false, playerSongID: "") == nil, true, "酷狗有声: 空 id 不算读过")
        do {
            let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            func src(_ path: String) -> String {
                (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
            }
            let reader = src("LyrimuseCore/Local/EnrichCacheReader.swift")
            let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
            expectEqual(reader.contains(#"case playerSpoken = "player_spoken""#)
                        && reader.contains("playerSongID: entry.playerSongIDs?[PlaybackPlayer.kugou.bundleIdentifier])"), true,
                        "酷狗有声: 读引擎的 player_spoken 和酷狗那一项歌曲 id")
            expectEqual(source.contains("static let spokenAudioPlayers: Set<String> = [PlaybackPlayer.qqMusic.bundleIdentifier, PlaybackPlayer.kugou.bundleIdentifier,\n")
                        && sourceHas(source, "? true : Self.spokenAudioPlayers.contains(bundleID) && spokenAudioKey == snapshot.identityKey")
                        && sourceHas(source, "guard let verdict = EnrichCacheReader.kugouSpokenVerdict(artist: artist, title: title, album: album) else { return }\n"
                                     + "applySpokenAudio(verdict, mid: \"kugou\")\nif verdict { publishPlaybackState() }"), true,
                        "酷狗有声: 结论进 Discord 那份判定、写回播放状态")
            // 酷我的说话类内容:引擎按酷我登记的专辑判、记进条目的 player_spoken;会话报了专辑的引擎不问,App 直接当歌(02 章决策 268)。
            expectEqual(sourceHas(reader, "if !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }\n"
                                  + "let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)\n"
                                  + "guard let entry = currentEntry(key) else { return nil }\n"
                                  + "return spokenVerdict(playerSpoken: entry.playerSpoken,\n"
                                  + "playerSongID: entry.playerSongIDs?[PlaybackPlayer.kuwo.bundleIdentifier])"), true,
                        "酷我有声: 报了专辑是歌,没报的读引擎的 player_spoken 和酷我那一项歌曲 id")
            expectEqual(sourceHas(source, "PlaybackPlayer.kuwo.bundleIdentifier, PlaybackPlayer.weread.bundleIdentifier,\nPlaybackPlayer.applePodcasts.bundleIdentifier, BodianPlayerInfo.bundleID]")
                        && sourceHas(source, "guard let verdict = EnrichCacheReader.kuwoSpokenVerdict(artist: artist, title: title, album: album) else { return }\n"
                                     + "applySpokenAudio(verdict, mid: \"kuwo\")\nif verdict { publishPlaybackState() }"), true,
                        "酷我有声: 结论进 Discord 那份判定、写回播放状态")
        }
        do {
            for player in [PlaybackPlayer.qqMusic, .netease] {
                for command in [Command.playPause, .nextTrack, .previousTrack] {
                    expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                        focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command.rawValue),
                        Route.menuAccessibility(player, command), "菜单控制失焦: \(player) \(command.rawValue) 只发目标菜单")
                    expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                        directQueryFallback: player, mediaControlCommand: command.rawValue),
                        Route.mediaControl, "菜单控制焦点正常: \(player) 不额外依赖辅助功能")
                    for fallback in [PlaybackPlayer.appleMusic, .spotify, .kaset] {
                        let expected: Route = fallback == .appleMusic ? .appleMusicScript : fallback == .spotify ? .spotifyScript : .kasetScript
                        expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: fallback,
                            focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command.rawValue),
                            expected, "脚本实际控制目标优先,不被菜单覆盖")
                    }
                }
                for command in ["seek", "", "unknown"] {
                    expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                        focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command),
                        Route.withheld, "失焦: \(player) \(command) 没有菜单通路,不能控到 Safari")
                }
                let title = { PlaybackMenuControl.command(forMenuTitle: $0, player: player) }
                for t in ["播放", "暂停"] {
                    expectEqual(title(t), Command.playPause, "菜单 toggle: \(player) \(t)")
                }
                let next = player == .qqMusic ? "下一首" : "下一个"
                let previous = player == .qqMusic ? "上一首" : "上一个"
                expectEqual(title(next), Command.nextTrack, "next 精确菜单项")
                expectEqual(title(previous), Command.previousTrack, "previous 精确菜单项")
                expectEqual(title("播放模式"), nil, "toggle 不做含糊前缀匹配")
                expectEqual(title(player == .qqMusic ? "下一个" : "下一首"), nil, "不同来源不混用菜单标题")
            }
            expectEqual(PlaybackMenuControl.command(forMenuTitle: "暫停", player: .qqMusic), Command.playPause, "QQ 菜单: 繁体「暫停」")
            expectEqual(PlaybackMenuControl.command(forMenuTitle: "Pause", player: .qqMusic), nil, "QQ 菜单: 没有英文界面")
            for (t, command) in [("Play", Command.playPause), ("Pause", .playPause), ("Play/Pause", .playPause),
                                 ("播放/暂停", .playPause), ("Next", .nextTrack), ("Previous", .previousTrack)] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .netease), command, "网易云菜单: \(t)(语言包里的标题)")
            }
            expectEqual(PlaybackMenuControl.isTransportMenu([.playPause, .nextTrack]), true, "菜单定位: 认出两种控制就是播放控制那个菜单")
            expectEqual(PlaybackMenuControl.isTransportMenu([.nextTrack, .nextTrack]), false,
                        "菜单定位: 只认出一种不算(英文的 Next 可能出现在别的菜单里)")
            expectEqual(PlaybackMenuControl.isTransportMenu([]), false, "菜单定位: 一项都没认出")
            let shown = { (route: Route, shown: Bool, atTap: Bool, now: Bool) in
                MusicPlaybackController.shownPlayingAfterPlayPause(route: route, shown: shown, truthAtTap: atTap, truthNow: now)
            }
            let menuRoute = Route.menuAccessibility(.qqMusic, .playPause)
            expectEqual(shown(.mediaControl, false, false, false), true, "播放键反馈: 普通通路按显示的翻")
            expectEqual(shown(.mediaControl, true, false, true), false, "播放键反馈: 普通通路不看真值(连按第二下)")
            expectEqual(shown(menuRoute, false, false, false), true, "播放键反馈: 菜单按下去、回读还没到 → 立刻翻")
            expectEqual(shown(menuRoute, true, false, false), false, "播放键反馈: 菜单连按第二下按显示的翻回去")
            expectEqual(shown(menuRoute, true, false, true), true, "播放键反馈: 菜单回报前回读已到 → 跟真值,不再翻")
            expectEqual(shown(menuRoute, false, true, false), false, "播放键反馈: 回读先到的是暂停 → 跟真值")
            expectEqual(PlaybackMenuControl.players, [.qqMusic, .netease, .kugou, .kuwo, .soda, .pinePlayer, .reamp, .foobar2000, .mygoMusic, .cog, .iina,
                                                      .anyListen, .bodian],
                        "失焦按界面控制: QQ 音乐、网易云、酷狗、酷我、Pine Player、Reamp、Cog 按菜单,汽水、波点按播放条,IINA 按音乐模式窗口上的键,any-listen 按网页播放条")
            for (t, command) in [("播放", Command.playPause), ("暂停", .playPause), ("播放/暂停", .playPause),
                                 ("下一首", .nextTrack), ("上一首", .previousTrack)] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .kuwo), command, "酷我菜单: \(t)")
            }
            for t in ["下一曲", "静音", "增加音量", "收藏/取消收藏"] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .kuwo), nil, "酷我菜单: \(t) 不认")
            }
            do {
                let kuwo = PlaybackPlayer.kuwo.bundleIdentifier
                let base = 1_794_838_168.448_114
                let raw = MediaControlMicros.timestampString(base * 1_000_000)
                func secs(_ s: String?) -> Double { s.flatMap { MediaControlMicros.date(fromTimestampString: $0)?.timeIntervalSince1970 } ?? -1 }
                expectEqual(KuwoSessionAnchor.leadSecs, 0.14, "酷我锚点: 往后挪的是实测的 0.14 秒(02 章决策 263)")
                expectEqual(KuwoSessionAnchor.lead(bundleID: kuwo, playing: true), KuwoSessionAnchor.leadSecs, "酷我锚点: 在放的往后挪")
                expectEqual(KuwoSessionAnchor.lead(bundleID: kuwo, playing: false), 0, "酷我锚点: 暂停帧报的是停声位置,不挪(暂停时速率仍是 1,只认 playing)")
                expectEqual(KuwoSessionAnchor.lead(bundleID: kuwo, playing: nil), 0, "酷我锚点: 不知道在不在放不挪")
                expectEqual(KuwoSessionAnchor.lead(bundleID: PlaybackPlayer.kkbox.bundleIdentifier, playing: true), 0, "酷我锚点: 只对酷我")
                expectEqual(abs(secs(KuwoSessionAnchor.shifted(raw, by: KuwoSessionAnchor.leadSecs)) - (base + KuwoSessionAnchor.leadSecs)) < 0.000_01, true, "酷我锚点: 时刻往后挪")
                expectEqual(KuwoSessionAnchor.shifted(raw, by: 0), raw, "酷我锚点: 不挪原样交回")
                expectEqual(KuwoSessionAnchor.shifted("not a time", by: KuwoSessionAnchor.leadSecs), "not a time", "酷我锚点: 时刻读不出原样交回")
                let now = Date(timeIntervalSince1970: base + 2)
                let probed = KuwoSessionAnchor.probedPosition(bundleID: kuwo, playing: true, elapsed: 30, anchorAt: base, rate: 1, duration: 120, now: now)
                expectEqual(abs((probed ?? -1) - (32 - KuwoSessionAnchor.leadSecs)) < 0.000_01, true, "酷我单问: 同主路扣掉这一截")
                expectEqual(KuwoSessionAnchor.probedPosition(bundleID: kuwo, playing: true, elapsed: 119.95, anchorAt: base, rate: 1, duration: 120, now: now),
                            120, "酷我单问: 不越过曲长")
                expectEqual(KuwoSessionAnchor.probedPosition(bundleID: kuwo, playing: false, elapsed: 30, anchorAt: base, rate: 1, duration: 120, now: now),
                            nil, "酷我单问: 暂停的原样交回")
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                let client = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift").path,
                                          encoding: .utf8)) ?? ""
                expectEqual(sourceHas(client, "let kuwoLead = KuwoSessionAnchor.lead(bundleID: bundleIdentifier, playing: playing)\n"
                                      + "timestamp = KuwoSessionAnchor.shifted(spotube.timestamp, by: kuwoLead)"), true,
                            "酷我锚点接线: 解码系统会话时按这一帧的播放器和在不在放挪时刻")
                expectEqual(sourceHas(client, "times.elapsedTimeNow.map { $0 + lead - kuwoLead * (plexamp.rate ?? 1) }"), true,
                            "酷我锚点接线: 外推值同扣")
                let flatClient = client.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                expectEqual(flatClient.components(separatedBy: "if target.bundleID == PlaybackPlayer.kuwo.bundleIdentifier {\n"
                                                  + "snapshot = kuwoProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1,
                            2, "酷我锚点接线: 两条单问路径问的是酷我时都扣")
                expectEqual(sourceHas(sourceBody("private static func kuwoProbedSnapshot(", in: client),
                                      "guard let position = KuwoSessionAnchor.probedPosition(\n"
                                      + "bundleID: probed.bundleIdentifier, playing: probed.playing, elapsed: probed.anchorElapsedTime,\n"
                                      + "anchorAt: anchor.timestamp, rate: probed.playbackRate, duration: probed.duration, now: now)\n"
                                      + "else { return probed }\n"
                                      + "var snapshot = probed.withPlayerClock(position, capturedAt: now)"), true,
                            "酷我锚点接线: 单问那份按它自己的播放器、在不在放和锚点推位置")
            }
            do {
                expectEqual(["顺序播放", "列表循环", "单曲循环", "随机播放", "播放/暂停", ""].map(X.mode(help:)),
                            [.list, .repeatAll, .repeatOne, .shuffle, nil, nil], "酷我模式: 模式键的 AXHelp 就是档名")
                expectEqual([X.presses(from: .repeatAll, to: .shuffle), X.presses(from: .shuffle, to: .list),
                             X.presses(from: .list, to: .repeatOne), X.presses(from: .repeatOne, to: .repeatAll),
                             X.presses(from: .repeatAll, to: .repeatOne), X.presses(from: .list, to: .list)],
                            [1, 1, 1, 1, 3, 0], "酷我模式: 列表循环 → 随机 → 顺序 → 单曲循环 → 列表循环,一下一档")
                expectEqual(X.maxPresses > X.cycle.count - 1, true, "酷我模式: 绕一圈之外留重按(快速连按会丢一下)")
                func drive(_ key: ModeKey, to target: X.Mode, polls: Int = 3) -> X.Mode {
                    X.pressUntil(target, from: key.mode, polls: polls, pollInterval: 0, read: key.read, press: key.press)
                }
                let plain = ModeKey(.repeatAll)
                expectEqual([drive(plain, to: .repeatOne).rawValue, "\(plain.presses)"], [X.Mode.repeatOne.rawValue, "3"],
                            "酷我模式写入: 列表循环到单曲循环按三下,到目标档就停")
                let slow = ModeKey(.repeatAll, lag: 2)
                expectEqual([drive(slow, to: .list).rawValue, "\(slow.presses)"], [X.Mode.list.rawValue, "2"],
                            "酷我模式写入: 档名晚两拍才变也等它变了再按下一下,不多按")
                let dropped = ModeKey(.repeatAll, drops: [2, 3])
                expectEqual([drive(dropped, to: .repeatOne).rawValue, "\(dropped.presses)"], [X.Mode.repeatOne.rawValue, "5"],
                            "酷我模式写入: 被吞掉的那下等不到变化就重按,丢两下也按得到")
                let stuck = ModeKey(.shuffle, drops: Set(1...20))
                expectEqual([drive(stuck, to: .list).rawValue, "\(stuck.presses)"], [X.Mode.shuffle.rawValue, "\(X.maxPresses)"],
                            "酷我模式写入: 一直按不动最多按 maxPresses 下,交回读到的档(不算成)")
                let already = ModeKey(.shuffle)
                expectEqual([drive(already, to: .shuffle).rawValue, "\(already.presses)"], [X.Mode.shuffle.rawValue, "0"],
                            "酷我模式写入: 已经是目标档不按")
                expectEqual(C.supportsExtendedControls(.kuwo) && C.supportsRepeatOne(.kuwo) && C.supportsFavorite(.kuwo), true,
                            "酷我能力: 四档模式,有喜欢")
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                let controller = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift").path,
                                              encoding: .utf8)) ?? ""
                expectEqual(sourceHas(sourceBody("public static func setPlaybackMode(", in: controller), "case .kuwo:\nreturn KuwoModeControl.setMode(mode)")
                                && sourceHas(sourceBody("public static func playbackMode(", in: controller),
                                             "case .kuwo:\nreturn KuwoModeControl.readMode().map { PlaybackModeState(mode: $0, options: KuwoModeControl.options) }")
                                && sourceHas(sourceBody("public static func extendedControlsState(", in: controller),
                                             "mode: KuwoModeControl.readMode().map { PlaybackModeState(mode: $0, options: KuwoModeControl.options) },\nvolume: nil)"),
                            true, "酷我契约: 模式读写都走 KuwoModeControl,音量不接")
                let control = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/KuwoModeControl.swift").path,
                                           encoding: .utf8)) ?? ""
                expectEqual(sourceHas(sourceBody("public static func setMode(", in: control),
                                      "guard let key = modeKey(), let start = mode(help: help(key)) else { return false }\n"
                                      + "return pressUntil(target, from: start, polls: Int(confirmWait / confirmPollInterval), pollInterval: confirmPollInterval,\n"
                                      + "read: { mode(help: help(key)) },\n"
                                      + "press: { _ = AXUIElementPerformAction(key, kAXPressAction as CFString) }) == target"),
                            true, "酷我契约: 按一下等档名变了再按下一下,读回到目标档才算成")
            }
            do {
                // 状态怎么从 cloud.db 读出来由引擎 kuwofavorite_test.go 钉着;这里钉 App 这一侧怎么问、怎么认回答。
                expectEqual([KuwoFavoriteControl.favorited(fromEngineOutput: Data(#"{"favorited":true}"#.utf8)),
                             KuwoFavoriteControl.favorited(fromEngineOutput: Data(#"{"favorited":false}"#.utf8)),
                             KuwoFavoriteControl.favorited(fromEngineOutput: Data("{}\n".utf8)),
                             KuwoFavoriteControl.favorited(fromEngineOutput: Data(#"{"favorited":1}"#.utf8)),
                             KuwoFavoriteControl.favorited(fromEngineOutput: Data("not json".utf8))],
                            [true, false, nil, nil, nil], "酷我喜欢: 引擎回 true / false 才认,读不到({})和认不出的为 nil")
                expectEqual([#"{"favorited":true,"removesOther":true}"#, #"{"favorited":true}"#, #"{"favorited":true,"removesOther":"x"}"#].map {
                                KuwoFavoriteControl.state(fromEngineOutput: Data($0.utf8))?.removesOther
                            }, [true, false, false], "酷我喜欢: 引擎说取消会删到别的歌才算")
                expectEqual(KuwoFavoriteControl.engineArguments(title: "至少还有你", artist: "姚贝娜"),
                            ["kuwo-favorite", "-title", "至少还有你", "-artist", "姚贝娜"], "酷我喜欢: 按系统报的歌名、歌手问引擎")
                expectEqual([KuwoFavoriteControl.favorite.commandKey, KuwoFavoriteControl.menuTitle], ["L", "收藏/取消收藏"], "酷我喜欢: 按「编辑」菜单的收藏/取消收藏,连同 ⌘L 一起认")
                expectEqual(KuwoFavoriteControl.favorite.confirmWait >= 1, true, "酷我喜欢: 按完等读回(引擎读库要几百毫秒),不是按完就算")
                func write(_ heart: Heart, _ value: Bool, polls: Int = 3) -> [String] {
                    ["\(MenuTitleFavorite.write(value, read: heart.read, press: heart.press, polls: polls, interval: 0))", "\(heart.presses)"]
                }
                expectEqual(write(Heart(true), true), ["true", "0"], "菜单喜欢写入: 已经是要的样子不按")
                let late = Heart(false)
                late.flipsAfterReads = 2
                expectEqual(write(late, true) + ["\(late.state ?? false)"], ["true", "1", "true"], "菜单喜欢写入: 按一下,读回变过来才算到")
                let never = Heart(false)
                never.flipsAfterReads = 10
                expectEqual(write(never, true), ["false", "1"], "菜单喜欢写入: 等不到读回变过来算没到,不再按")
                let greyed = Heart(false)
                greyed.pressWorks = false
                expectEqual(write(greyed, true), ["false", "1"], "菜单喜欢写入: 按不下去(灰掉)算没到")
                expectEqual(write(Heart(nil), true), ["false", "0"], "菜单喜欢写入: 读不出状态不按")
                // 点的那首已经换走:`answers` 依次是每次核对的回答,用完了照最后一个。
                func attempt(_ heart: Heart, _ value: Bool, _ answers: [Bool]) -> (FavoriteWriteResult, Int) {
                    var left = answers
                    let result = MenuTitleFavorite.attempt(value, stillSame: { left.count > 1 ? left.removeFirst() : left[0] },
                                                           read: heart.read, press: heart.press, polls: 3, interval: 0)
                    return (result, heart.presses)
                }
                func stuck() -> Heart {
                    let heart = Heart(false)
                    heart.flipsAfterReads = 10
                    return heart
                }
                let tries = [attempt(Heart(false), true, [true]), attempt(Heart(false), true, [false]), attempt(Heart(false), true, [true, false]),
                             attempt(Heart(true), true, [false]), attempt(stuck(), true, [true]), attempt(stuck(), true, [true, true, false])]
                expectEqual(tries.map(\.0), [.landed, .skipped, .skipped, .skipped, .ignored, .skipped],
                            "喜欢写入: 读之前、按之前换了歌都不按;等不到翻过来时,换了歌的不算没生效")
                expectEqual(tries.map(\.1), [1, 0, 0, 0, 1, 1], "喜欢写入: 换了歌一下都不按,没换只按一下")
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                let controller = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift").path,
                                              encoding: .utf8)) ?? ""
                let control = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/KuwoFavoriteControl.swift").path,
                                           encoding: .utf8)) ?? ""
                expectEqual([sourceHas(controller, "case .kuwo: return KuwoFavoriteControl.readFavorited()"),
                             sourceHas(controller, "case .kuwo:\nreturn KuwoFavoriteControl.setFavorited(value, shown: shown)"),
                             sourceHas(sourceBody("static func engineState() -> (favorited: Bool, removesOther: Bool)? {", in: control),
                                       "guard AccessibilityAccess.allows(bundleID), let now = MediaControlClient.currentNowPlayingIdentifiers(), now.bundleID == bundleID"),
                             sourceHas(sourceBody("static func engineState() -> (favorited: Bool, removesOther: Bool)? {", in: control),
                                       "ProcessRunner.run(LyrimusePaths.bundledEnginePath,\nengineArguments(title: now.title, artist: now.artist)"),
                             sourceHas(sourceBody("public static func extendedControlsState(", in: controller),
                                       "case .kuwo:\nreturn ExtendedControlsState(favorited: includeFavorited ? KuwoFavoriteControl.readFavorited() : nil,")],
                            [true, true, true, true, true], "酷我喜欢接线: 读写进分发、整组刷新也读喜欢;没授权辅助功能写不了就也不读;库交给引擎读")
                // 有扩展控件的播放器喜欢走整组刷新(PlaybackCoordinator.refreshExtendedControls),那一支漏读喜欢,心就被刷成 nil。
                let ext = sourceBody("public static func extendedControlsState(", in: controller)
                let dropsFavorite = PlaybackPlayer.allCases.filter {
                    MusicPlaybackController.supportsFavorite($0) && MusicPlaybackController.supportsExtendedControls($0) && $0 != .appleMusic
                }.filter { player in
                    guard let start = ext.range(of: "case .\(player):") else { return true }
                    let rest = ext[start.upperBound...]
                    let end = [rest.range(of: "\n        case ."), rest.range(of: "\n        default:")].compactMap { $0?.lowerBound }.min()
                    return !rest[..<(end ?? rest.endIndex)].contains("favorited: includeFavorited ?")
                }
                expectEqual(dropsFavorite, [], "喜欢接线: 既有喜欢又有扩展控件的播放器,extendedControlsState 那一支都读喜欢(Apple Music 走脚本另算)")
            }
            for command in [Command.playPause, .nextTrack, .previousTrack] {
                expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                    focusHeldElsewhere: true, directQueryFallback: .kugou, mediaControlCommand: command.rawValue),
                    Route.menuAccessibility(.kugou, command), "酷狗失焦: \(command.rawValue) 按它的「播放控制」菜单")
            }
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, directQueryFallback: .kugou, mediaControlCommand: "seek"),
                Route.withheld, "酷狗失焦: 跳转没有通路")
            for (t, command) in [("播放/暂停", Command.playPause), ("下一曲", .nextTrack), ("上一曲", .previousTrack)] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .kugou), command, "酷狗菜单: \(t)")
            }
            for t in ["播放", "暂停", "下一首", "上一首", "下一个", "喜欢歌曲", "音量加"] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .kugou), nil, "酷狗菜单: \(t) 不认")
            }
            // 停播页「继续播放」按完读回标题:QQ、网易云在放时是「暂停」;标题固定的不拿它判。
            for (player, t, playing) in [(PlaybackPlayer.qqMusic, "暂停", true as Bool?), (.qqMusic, "暫停", true), (.qqMusic, "播放", false),
                                         (.netease, "暂停", true), (.netease, "Pause", true), (.netease, "播放", false),
                                         (.netease, "Play", false), (.netease, "播放/暂停", nil), (.qqMusic, "播放模式", nil),
                                         (.kugou, "播放/暂停", nil), (.kugou, "暂停", nil), (.pinePlayer, "播放", nil),
                                         (.kuwo, "暂停", true), (.kuwo, "播放", false), (.kuwo, "播放/暂停", nil)] {
                expectEqual(PlaybackMenuControl.showsPlaying(menuTitle: t, player: player), playing,
                            "菜单标题看在不在放: \(player) 「\(t)」")
            }
            expectEqual(PlaybackPlayer.allCases.filter(PlaybackMenuControl.titleShowsState), [.qqMusic, .netease, .kuwo],
                        "菜单标题看在不在放: 只有 QQ、网易云、酷我的标题随状态变")
            for command in [Command.playPause, .nextTrack, .previousTrack] {
                expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                    focusHeldElsewhere: true, directQueryFallback: .reamp, mediaControlCommand: command.rawValue),
                    Route.menuAccessibility(.reamp, command), "Reamp 失焦: \(command.rawValue) 按它的 Play 菜单")
            }
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, directQueryFallback: .reamp, mediaControlCommand: "seek"),
                Route.withheld, "Reamp 失焦: 跳转没有通路")
            for (t, command) in [("Pause", Command.playPause), ("Пауза", .playPause), ("Next", .nextTrack),
                                 ("Следующий", .nextTrack), ("Previous", .previousTrack), ("Предыдущий", .previousTrack)] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .reamp), command, "Reamp 菜单: \(t)(语言包里的标题)")
            }
            for t in ["Play", "Воспроизвести", "Stop", "Shuffle", "Repeat"] {
                expectEqual(PlaybackMenuControl.command(forMenuTitle: t, player: .reamp), nil,
                            "Reamp 菜单: \(t) 不认(播放 / 暂停只按「暂停」那一项)")
            }
            for command in [Command.playPause, .nextTrack, .previousTrack] {
                expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                    focusHeldElsewhere: true, directQueryFallback: .soda, mediaControlCommand: command.rawValue),
                    Route.menuAccessibility(.soda, command), "汽水失焦: \(command.rawValue) 按它播放条上的键")
                expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                    directQueryFallback: .soda, mediaControlCommand: command.rawValue),
                    Route.mediaControl, "汽水焦点正常: 不额外依赖辅助功能")
            }
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                focusHeldElsewhere: true, directQueryFallback: .soda, mediaControlCommand: "seek"),
                Route.withheld, "汽水失焦: 跳转没有通路")
            expectEqual(PlaybackMenuControl.command(forMenuTitle: "播放", player: .soda), nil, "汽水没有菜单标题表(按播放条)")
            // 洛雪不按菜单,失焦时直接发给它本体(另测,见「控制分派」那几条);Swinsian、VLC 发它自己的脚本(SwinsianTests、VLCTests),
            // Plexamp 发到它的本机播放器接口(PlexampTests)。
            for player in PlaybackPlayer.allCases where !PlaybackMenuControl.players.contains(player) && player != .lxMusic
                && player != .swinsian && player != .plexamp && player != .vlc {
                for command in [Command.playPause, .nextTrack, .previousTrack] {
                    expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                        focusHeldElsewhere: true, directQueryFallback: player, mediaControlCommand: command.rawValue),
                        Route.withheld, "未适配来源: \(player) 不能误按菜单")
                    expectEqual(PlaybackMenuControl.command(forMenuTitle: "播放", player: player), nil, "未适配来源不匹配任何播放菜单")
                }
            }
            expectEqual(Command(rawValue: "seek"), nil, "菜单能力: 没有 seek, API 边界拒绝")
        }
        do {
            let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            func src(_ path: String) -> String {
                (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
            }
            let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
            let client = src("LyrimuseCore/Local/MediaControlClient.swift")
            let adProbe = src("LyrimuseCore/Local/YouTubeMusicAdProbe.swift")
            expectEqual(controller.contains("let focus = MediaControlClient.focusControlContext()")
                        && controller.contains("directQueryFallback: focus.directQueryTarget,")
                        && controller.contains("focusHeldElsewhere: focus.heldElsewhere,"), true,
                        "控制分派(契约): dispatch 按焦点回退目标与「焦点被占、没有 AppleScript」分派")
            expectEqual(client.contains("fallingBack: fallbackActive, targetGone: fallbackTargetGone, viaAppleScript: fallbackViaAppleScript")
                        && client.contains("let heldElsewhere = viaProbe || holdingDroppedSession")
                        && client.contains("directQueryTarget: directQueryTarget ?? droppedSessionPlayer,"), true,
                        "控制分派(接线): 查询是否成功与目标是否恢复交给同一保护判据;屏上这首是会话被撤后保持出来的,只按它自己的菜单")
            let successful = MediaControlClient.shouldWithholdFocusControls(
                fallingBack: true, targetGone: false, viaAppleScript: false)
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                                                             focusHeldElsewhere: successful), Route.withheld,
                        "失焦查询成功: QQ 控制不能落到浏览器")
            let failed = MediaControlClient.shouldWithholdFocusControls(
                fallingBack: false, targetGone: true, viaAppleScript: false)
            expectEqual(MediaControlClient.nextFocusFallbackPlayer(current: .qqMusic, acceptedBundleID: nil, fallbackSucceeded: false,
                                                                   consecutiveFailures: MediaControlClient.fallbackRetryLimit), nil,
                        "失焦查询失败: 连着问不到到上限就停止回退查询")
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                                                             focusHeldElsewhere: failed), Route.withheld,
                        "失焦成功 → 查询失败: 显示宽限期仍拒绝控制,不能把 nil 当焦点恢复")
            let recovered = MediaControlClient.shouldWithholdFocusControls(
                fallingBack: false, targetGone: false, viaAppleScript: false)
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil,
                                                             focusHeldElsewhere: recovered), Route.mediaControl,
                        "接受到可信系统快照: 才解除失败后的控制保护")
            let coordinator = src("lyrimuse/PlaybackCoordinator.swift")
            let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
            expectEqual(coordinator.contains("MusicPlaybackController.playPause(resumeOnly: resumeOnly) { [weak self] route in")
                        && coordinator.contains("guard let route, let self, LocalPlaybackSource.shared.lastResolvedBundleID == targetBundleID else { return }")
                        && coordinator.contains("isPlayingSmoothed = MusicPlaybackController.shownPlayingAfterPlayPause(")
                        && sourceHas(source, "guard let route = MusicPlaybackController.seek(toSeconds: seconds, preferAppleScript: resolvedIsAppleMusic,\n"
                                           + "                                                       kasetWasPlaying: kasetWasPlaying, pausedBundleID: pausedBundleID) else { return false }"),
                        true, "控制分派(契约): 没发出去时不乐观翻转播放状态、不挪屏上进度")
            expectEqual(client.contains("fallbackViaAppleScript = viaAppleScript")
                        && client.contains("let fallbackScriptTarget = fallbackActive && fallbackViaAppleScript ? lastAcceptedDirectQueryTarget?.player : channelFallbackPlayer"), true,
                        "控制分派(契约): 只有经 AppleScript 问到的播放器(焦点回退 / 通道坏了时直问)才改发 AppleScript")
            expectEqual(adProbe.contains("if Self.notFoundSuppresses(notedKey: notFoundKey, notedAt: notFoundAt, key: key, now: Date())")
                        && adProbe.contains("if reading == nil, notFound {"), true,
                        "NOTFOUND 免探期(契约): kickIfNeeded 查免探期、只在 NOTFOUND 时记")
        }

        // 广告期间不能拖:广告跳不了,发出去没反应,屏上先挪过去又被拉回来。
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: PlaybackPlayer.spotify.bundleIdentifier, adBreak: true), false,
                    "拖进度: 广告中不能拖(Spotify)")
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: PlaybackPlayer.kaset.bundleIdentifier, adBreak: true), false,
                    "拖进度: 广告中不能拖(Kaset)")
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: nil, adBreak: true), false, "拖进度: 广告中认不出播放器也不能拖")
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: PlaybackPlayer.kaset.bundleIdentifier, adBreak: false), true,
                    "拖进度: 不是广告照常能拖")
        // 跳转之后的读数落在哪(只记日志)。
        let landing = { LocalPlaybackSource.seekLanding(target: $0, previous: $1, reported: $2, elapsed: $3, playing: $4) }
        expectEqual(landing(100, 50, 102, 2, true), Landing.landed, "跳转核对: 在放,读数到了目标往后 2 秒 → 到位")
        expectEqual(landing(100, 50, 52.5, 2, true), Landing.notLanded, "跳转核对: 在放,读数还在原位置往后走 → 没到位")
        expectEqual(landing(100, 50, 100.4, 2, false), Landing.landed, "跳转核对: 暂停中,读数停在目标 → 到位")
        expectEqual(landing(100, 50, 50, 2, false), Landing.notLanded, "跳转核对: 暂停中,读数还在原位置 → 没到位")
        expectEqual(landing(100, 97, 101, 2, true), Landing.unclear, "跳转核对: 跳得太近分不开 → 不下结论")
        expectEqual(landing(100, 50, 200, 2, true), Landing.unclear, "跳转核对: 两边都不像 → 不下结论")
        do {
            let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            func src(_ path: String) -> String {
                (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
            }
            let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
            expectEqual(source.contains("Self.acceptsSeek(bundleID: lastSnapshot?.bundleIdentifier, adBreak: isCurrentTrackAdBreak, blocked: blockedCommands)"), true,
                        "拖进度(契约): 实例属性带上这一刻是不是广告")
            expectEqual(source.contains("        noteSeekSent(target: seconds, previous: trackPosSeconds, route: route, at: now)\n"), true,
                        "跳转核对(契约): 发出去之后记日志、排一次核对")
            for (path, label) in [("lyrimuse/UI/NotchLyricsView.swift", "灵动岛"), ("lyrimuse/MenuBar/MenuBarPanel.swift", "菜单栏面板"),
                                  ("lyrimuse/UI/LyricsWindowView.swift", "歌词窗口")] {
                let s = path.hasSuffix("/NotchLyricsView.swift") ? notchCardSource { src("lyrimuse/UI/" + $0) } : src(path)
                expectEqual(s.contains(".allowsHitTesting(seekable)") && s.contains("seekable: PlaybackCoordinator.shared.acceptsSeek"), true,
                            "拖进度(契约): \(label)的进度条子视图由父视图传入能不能拖")
            }
        }
    }

    menuControlDispatchTests()

    // ---- 信任列表:「自动识别」放开到任意 App ----
    //
    // 白名单不只挡显示,**也挡打卡**(引擎的 poller.isTracked),所以口径是"用户显式
    // 同意"而不是"一律接受"—— 一律接受等于让 YouTube/播客写进永久收听历史。这里守的是
    // 那道闸的语义:内置的永远认、信任过的认、其它一律不认。
    do {
        let trusted = ["com.foobar.mac": "Foobar2000", "com.some.player": ""]

        // 内置播放器:跟信任列表无关,永远认(空名单也认)
        for player in PlaybackPlayer.allCases where player != .auto {
            expectEqual(T.isAccepted(player.bundleIdentifier, trusted: [:]), true,
                        "信任列表: 内置播放器 \(player) 不依赖名单")
        }
        // 信任过的:认。名字是空串(反查不到 App 名)也照样认 —— 名字只影响显示/标签,不影响准入
        expectEqual(T.isAccepted("com.foobar.mac", trusted: trusted), true, "信任列表: 信任过的 App 被接受")
        expectEqual(T.isAccepted("com.some.player", trusted: trusted), true,
                    "信任列表: 名字为空(反查不到)不影响准入")
        // 没信任过的:一律不认 —— 这条就是"默认一条垃圾都进不来"
        expectEqual(T.isAccepted("com.apple.Safari", trusted: trusted), false, "信任列表: 陌生 App 默认不接受")
        expectEqual(T.isAccepted("", trusted: trusted), false, "信任列表: 空 bundle id 不接受")
        expectEqual(T.isAccepted(nil, trusted: trusted), false, "信任列表: nil 不接受")
        // .auto 自己那个空 bundle id 不能被当成"匹配上了"
        expectEqual(T.isAccepted(PlaybackPlayer.auto.bundleIdentifier, trusted: [:]), false,
                    "信任列表: 自动识别的空 bundle id 不算命中")
    }

    // ---- Safari 那道 JS 开关:读不到 ≠ 关着 ----
    //
    // Safari 里那个「允许 Apple 事件中的
    // JavaScript」确实勾着、自检也实测通过(界面绿字「现在可以被驱动了」),界面却同时橙字
    // 告警「这个开关已经被关掉了——重启后就会失效」,还把菜单路径指引整块摆出来让用户再去
    // 勾一遍(而它本来就勾着,照做无事发生)。
    //
    // 根因:`CFPreferencesCopyAppValue` 返回 nil 被判成 `.disabled`。nil 有两种成因——真的
    // 没设过、以及**读不到**(`com.apple.Safari` 是 TCC 保护域,别的 App 读它要「完全磁盘访问
    // 权限」,没有才是常态),这里分不出来,所以只能是 `.unknown`。隔壁 Chromium 分支一直就是
    // 这么做的,Safari 这边是漏了。同一台机器同一个值,终端身份(有权限)读到 1、
    // App 身份读到 nil —— 读得到读不到只取决于调用方的 TCC 身份,跟开关死活无关。
    //
    // 连带影响:`browserJSLikelyWorking` 对 `.disabled` 是一票否决,所以误判还会让整张卡
    // 永远收敛不到"已配好"、角标一直挂着。
    do {
        expectEqual(BrowserAutomationPermission.safariStatus(fromPrefValue: nil), BrowserAutomationPermission.Status.unknown,
                    "Safari 开关: 读不到(nil)必须是 unknown —— 判成 disabled 就会对着勾着的开关报「已经被关掉了」")
        expectEqual(BrowserAutomationPermission.safariStatus(fromPrefValue: true as CFPropertyList), BrowserAutomationPermission.Status.enabled,
                    "Safari 开关: 读到 true → enabled")
        expectEqual(BrowserAutomationPermission.safariStatus(fromPrefValue: false as CFPropertyList), BrowserAutomationPermission.Status.disabled,
                    "Safari 开关: 读到 false → disabled(这一档才是「确定关着」)")
        // defaults 写进去的常是 NSNumber 1/0 而不是 Bool,两种形态都要认。
        expectEqual(BrowserAutomationPermission.safariStatus(fromPrefValue: NSNumber(value: 1) as CFPropertyList), BrowserAutomationPermission.Status.enabled,
                    "Safari 开关: NSNumber 1 → enabled")
        expectEqual(BrowserAutomationPermission.safariStatus(fromPrefValue: NSNumber(value: 0) as CFPropertyList), BrowserAutomationPermission.Status.disabled,
                    "Safari 开关: NSNumber 0 → disabled")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            (try? String(contentsOfFile: sources.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let browser = code("LyrimuseCore/Local/BrowserAutomationPermission.swift")
        expectEqual(sourceHas(browser, "guard FullDiskAccessProbe.isGranted() else { return .unknown }\n return safariStatus(fromPrefValue:"),
                    true, "Safari 开关: 没有完全磁盘访问时不读 Safari 容器里的偏好(02 章决策 239)")
        let playback = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playback, "MusicPlaybackController.spotifyRunningGuard + #\"\"\"\n tell application \"Spotify\"\n set uri to (spotify url of current track) as text")
                        && playback.components(separatedBy: "tell application \"Spotify\"").count == 2,
                    true, "Spotify 广告判定: 先判在不在跑,别把退出了的 Spotify 拉起来")
        expectEqual(FullDiskAccessProbe.paths.allSatisfy { $0.hasSuffix("/com.apple.TCC/TCC.db") }, true,
                    "完全磁盘访问: 只探系统权限库,不碰别的 App 的数据")
    }

    // ---- 「这不是一首歌」守卫:信任的 App 报空歌手/空专辑就丢掉 ----
    //
    // 判据跟 Spotify 原生广告的字段启发式(adBreakByFields)同源,都看 `album == "" || artist == ""`;
    // 区别只在作用域:那个只服务 Spotify 广告,这个服务信任列表。样本全是真抓的,四份:
    //   酷狗 周杰伦/七里香、Spotify 方大同/Soulboy、Apple Music 卢广仲/100种生活 → 是歌
    //   Arc 放视频 两次:①artist/album 都空 ②artist=频道名「Dream in reality」、album 仍空
    // **album 是这四份里唯一 100% 分对的字段** —— ② 正是"只卡 artist 不够"的证据。
    do {
        let arc = "company.thebrowser.Browser"
        let trusted = [arc: "Arc"]

        // Arc 两份真实样本都该被丢掉
        expectEqual(T.notASong(bundleID: arc, artist: "", album: "", trusted: trusted), true,
                    "非歌守卫: artist/album 都空 → 丢掉(Arc 第一份样本)")
        expectEqual(T.notASong(bundleID: arc, artist: "Dream in reality", album: "", trusted: trusted), true,
                    "非歌守卫: YouTube 频道名进了 artist 但 album 空 → 仍然丢掉(这是只卡 artist 不够的证据)")
        expectEqual(T.notASong(bundleID: arc, artist: "", album: "某专辑", trusted: trusted), true,
                    "非歌守卫: 反方向(artist 空)同样丢掉")
        expectEqual(T.notASong(bundleID: arc, artist: nil, album: nil, trusted: trusted), true,
                    "非歌守卫: 字段缺失等于空")
        expectEqual(T.notASong(bundleID: arc, artist: "  ", album: "某专辑", trusted: trusted), true,
                    "非歌守卫: 纯空白按空处理")

        let streetVoice = PlaybackPlayer.streetVoiceCN.bundleIdentifier
        expectEqual(T.isAccepted(streetVoice, trusted: [:]), true, "街声内置后无需手动信任")
        expectEqual(T.notASong(bundleID: streetVoice, artist: "守夜人", album: nil, trusted: [:]),
                    false, "街声未报专辑时照常识别")
        let legacy = [streetVoice: "街声", arc: "Arc"]
        let manual = T.promotingBuiltins(trusted: legacy, players: [.spotify])
        expectEqual(manual.trusted, [arc: "Arc"], "街声升级时保留其他信任项")
        expectEqual(manual.players, [.spotify, .streetVoiceCN], "手动选择时补勾街声")
        let automatic = T.promotingBuiltins(trusted: legacy, players: [.auto])
        expectEqual(automatic.players, [.auto], "街声升级时保留自动识别")
        expectEqual(automatic.trusted, [arc: "Arc"], "自动识别时移除重复的街声信任项")

        // 三个真音乐 App 的真实样本都该放行
        for sample in [("周杰伦", "七里香"), ("方大同", "Soulboy"), ("卢广仲", "100种生活")] {
            expectEqual(T.notASong(bundleID: arc, artist: sample.0, album: sample.1, trusted: trusted), false,
                        "非歌守卫: 两个字段都齐就放行(\(sample.0) / \(sample.1))")
        }

        // 内置播放器不受这条约束 —— 它们各有既有守卫,卷进来等于偷偷改既有行为。例外是 artistArrivesLate 的
        // (KKBOX 开播那一帧没有歌手),单独测在「播放器契约」那段。
        for player in PlaybackPlayer.allCases where player != .auto && !player.artistArrivesLate {
            expectEqual(T.notASong(bundleID: player.bundleIdentifier, artist: "", album: "", trusted: trusted),
                        false, "非歌守卫: 内置播放器 \(player) 不受影响")
        }
        // 没信任过的:由准入层挡,这里返回 false —— 别掩盖真实原因
        expectEqual(T.notASong(bundleID: "com.apple.Safari", artist: "", album: "", trusted: trusted), false,
                    "非歌守卫: 没信任过的由准入层挡,不在这条守卫里报 true")

        // ---- Safari 媒体代理进程(王力宏《你不知道的事》Safari 网页播放案) ----
        // Safari 播网页音频报的是 com.apple.WebKit.GPU,信任表存的是宿主 com.apple.Safari。
        // 原来这里裸查 trusted[bundleID],对代理进程恒落空 → Safari 播非歌视频这道守卫恒不
        // 生效。
        let safariTrusted = ["com.apple.Safari": "Safari"]
        let webkitGPU = "com.apple.WebKit.GPU"
        expectEqual(T.notASong(bundleID: webkitGPU, artist: "某频道", album: "", trusted: safariTrusted), true,
                    "非歌守卫: Safari 代理进程播 album 为空的内容 → 经别名解析后守卫生效")
        expectEqual(T.notASong(bundleID: webkitGPU, artist: "王力宏", album: "十八般武藝", trusted: safariTrusted), false,
                    "非歌守卫: Safari 代理进程播字段齐全的真歌 → 放行")
        expectEqual(T.notASong(bundleID: webkitGPU, artist: "", album: "", trusted: trusted), false,
                    "非歌守卫: 宿主 Safari 不在信任表时代理进程照旧不归这条守卫管")
    }

    // ---- 播放器身份契约:rawValue / bundle id 必须跟引擎逐字对应 ----
    //
    // rawValue 是两侧通过共享 features.json 的 "player" 字段交换的字符串(Go 侧 players_generated.go 的
    // playerXxx 常量);bundle id 是核对"系统级 Now Playing 是谁在报"的唯一依据(同一个文件里的
    // xxxBundleID 常量)。这两组字符串任一侧改了名而另一侧没跟上,表现都是**静默失效**:
    // 用户在设置里选了某个播放器,引擎认不出这个值就默默兜底成"自动识别",界面一切正常、
    // 只是选择没生效 —— 所以这里把它们钉成断言,而不是靠"记得两边一起改"。
    do {
        let expected: [PlaybackPlayer: (raw: String, bundle: String)] = [
            .appleMusic: ("apple_music", "com.apple.Music"),
            .qqMusic: ("qq_music", "com.tencent.QQMusicMac"),
            .netease: ("netease_music", "com.netease.163music"),
            .kugou: ("kugou_music", "com.kugou.mac.Music"),
            .kuwo: ("kuwo_music", "com.wenyu.kwplayermac"),
            .bodian: ("bodian_music", "cn.wenyu.bodian.bodianPc"),
            .soda: ("soda_music", "com.soda.music"),
            .streetVoiceCN: ("streetvoice_cn", "streetvoice.streetvoice.streetvoicecn"),
            .kkbox: ("kkbox", "com.kkbox.electron-app"),
            .spotify: ("spotify", "com.spotify.client"),
            .amazonMusic: ("amazon_music", "com.amazon.music"),
            .kaset: ("kaset", "com.sertacozercan.Kaset"),
            .reamp: ("reamp", "ru.alexfreud.ReAmp"),
            .lxMusic: ("lx_music", "cn.toside.music.desktop"),
            .vox: ("vox", "com.coppertino.Vox"),
            .pinePlayer: ("pine_player", "com.digipine.pineplayer"),
            .foobar2000: ("foobar2000", "com.foobar2000.mac"),
            .swinsian: ("swinsian", "com.swinsian.Swinsian"),
            .plexamp: ("plexamp", "tv.plex.plexamp"),
            .pearDesktop: ("pear_desktop", "com.github.th-ch.youtube-music"),
            .weread: ("weread", "com.tencent.weread"),
            .mygoMusic: ("mygo_music", "dev.egoist.music"),
            .audirvana: ("audirvana", "com.audirvana.Audirvana-Studio"),
            .cog: ("cog", "org.cogx.cog"),
            .seratoDJ: ("serato_dj", "com.serato.seratodj"),
            .iina: ("iina", "com.colliderli.iina"),
            .anyListen: ("any_listen", "cn.toside.anylisten.desktop"),
            .vlc: ("vlc", "org.videolan.vlc"),
            .applePodcasts: ("apple_podcasts", "com.apple.podcasts"),
            .ytmRs: ("ytm_rs", "io.github.grapedjuice.ytm-rs"),
            .spotube: ("spotube", "org.spotube.spotube"),
        ]
        for (player, want) in expected {
            expectEqual(player.rawValue, want.raw, "播放器契约: \(player) 的 rawValue")
            expectEqual(player.bundleIdentifier, want.bundle, "播放器契约: \(player) 的 bundle id")
            expectEqual(PlaybackPlayer(rawValue: want.raw) == player, true,
                        "播放器契约: \(want.raw) 能解回 \(player)")
        }
        // .auto 刻意没有固定 bundle id(见 PlaybackPlayer 注释),空串让"唤起播放器"那类联动
        // 自然 no-op。
        expectEqual(PlaybackPlayer.auto.bundleIdentifier, "", "播放器契约: 自动识别没有固定 bundle id")
        // 全部 case 都得在上表里 —— 新加一个播放器就必须来这里补一行,漏了这条断言会红。
        expectEqual(PlaybackPlayer.allCases.count, expected.count + 1,
                    "播放器契约: 新增播放器要同步补进契约表(+1 是 .auto)")
        // bundle id 不能撞车:复制粘贴加播放器时最容易犯,而撞车的表现是"选了 A 却跟着 B 走"。
        let bundles = PlaybackPlayer.allCases.filter { $0 != .auto }.map(\.bundleIdentifier)
        expectEqual(Set(bundles).count, bundles.count, "播放器契约: bundle id 互不重复")

        // KKBOX 开播先发一帧只有歌名的(歌手空),约半秒后补齐:那一帧不采纳,补齐之后照常;专辑名不作要求。
        let kk = PlaybackPlayer.kkbox.bundleIdentifier
        expectEqual(TrustedPlayers.notASong(bundleID: kk, artist: "", album: "", trusted: [:]), true,
                    "KKBOX: 开播那一帧还没有歌手,不采纳")
        expectEqual(TrustedPlayers.notASong(bundleID: kk, artist: "Taylor Swift (泰勒絲)", album: "", trusted: [:]),
                    false, "KKBOX: 歌手补齐之后照常采纳,没有专辑名也认")
        expectEqual(TrustedPlayers.notASong(bundleID: PlaybackPlayer.kugou.bundleIdentifier, artist: "", album: "",
                                            trusted: [:]),
                    false, "KKBOX: 这道闸只管 artistArrivesLate 的播放器,别的内置播放器不受影响")
        expectEqual(TP.artistlessContent(bundleID: kk, artist: "", duration: 2143.19, playing: true), true,
                    "KKBOX: 播客单集(歌手空、有时长、在放)是非歌曲内容,当没在放音乐")
        expectEqual(TP.artistlessContent(bundleID: kk, artist: "", duration: 0, playing: false), false,
                    "KKBOX: 开播那一帧(时长 0、没在放)仍当还没准备好")
        expectEqual(TP.artistlessContent(bundleID: kk, artist: "", duration: 2143.19, playing: false), false,
                    "KKBOX: 歌手空又没在放,分不出是不是开播那一帧,照旧不采纳")
        expectEqual(TP.artistlessContent(bundleID: kk, artist: "Taylor Swift", duration: 200, playing: true), false,
                    "KKBOX: 有歌手的不走这条")
        expectEqual(TP.artistlessContent(bundleID: PlaybackPlayer.kugou.bundleIdentifier, artist: "", duration: 200,
                                         playing: true), false,
                    "KKBOX: 只管 artistArrivesLate 的播放器(决策 41)")
        // 网易云放 MV:系统那份歌名是 App 名「网易云音乐」、歌手空、时长是视频的,当没在放音乐。
        let neMV = PlaybackPlayer.netease.bundleIdentifier
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: "网易云音乐", artist: ""), true, "网易云 MV: App 名当歌名、歌手空")
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: " 网易云音乐 ", artist: nil), true, "网易云 MV: 两头空白、没报歌手也算")
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: "NetEaseMusic", artist: ""), true, "网易云 MV: 英文系统下的显示名也认")
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: "网易云音乐", artist: "某歌手"), false,
                    "网易云 MV: 有歌手的是一首真叫这个名字的歌")
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: "自由的你", artist: ""), false, "网易云 MV: 别的歌名不认")
        expectEqual(TP.appNameAsTitle(bundleID: neMV, title: "网易云音乐 Live", artist: ""), false, "网易云 MV: 只认整串")
        expectEqual(TP.appNameAsTitle(bundleID: PlaybackPlayer.kugou.bundleIdentifier, title: "酷狗音乐", artist: ""), false,
                    "网易云 MV: 酷狗冷启动占位不登记")
        expectEqual(TP.appNameAsTitle(bundleID: PlaybackPlayer.qqMusic.bundleIdentifier, title: "网易云音乐", artist: ""), false,
                    "网易云 MV: 只认登记的播放器")
        expectEqual(TP.appNameAsTitle(bundleID: nil, title: "网易云音乐", artist: ""), false, "网易云 MV: 没有 bundle id 不算")
        expectEqual(TP.appNameTitles.keys.allSatisfy { PlaybackPlayer.builtin(forBundleID: $0) != nil }, true,
                    "网易云 MV: 登记的都是内置播放器")
        do {
            let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            let client = (try? String(contentsOfFile: sources.appendingPathComponent(
                "LyrimuseCore/Local/MediaControlClient.swift").path, encoding: .utf8)) ?? ""
            let gate = sourceBody("private static func playerContentNotMusic(", in: client)
            expectEqual(gate.contains("|| appNameAsTitle(bundleID: bundleID, snapshot: snapshot)")
                            && sourceHas(client, "guard TrustedPlayers.appNameAsTitle(bundleID: bundleID, title: snapshot.title, artist: snapshot.artist) else {"),
                        true, "网易云 MV 契约: 跟播客走同一道「不是音乐」的闸")
        }
        // 开播那一帧当在加载,不去问别家暂停着的会话(02 章决策 106)。
        expectEqual(TP.artistNotYetReported(bundleID: kk, artist: ""), true, "KKBOX: 开播那一帧(没有歌手)当在加载")
        expectEqual(TP.artistNotYetReported(bundleID: kk, artist: "  "), true, "KKBOX: 只有空白也算没报歌手")
        expectEqual(TP.artistNotYetReported(bundleID: kk, artist: "G.E.M. 鄧紫棋"), false, "KKBOX: 报了歌手照常")
        expectEqual(TP.artistNotYetReported(bundleID: PlaybackPlayer.kugou.bundleIdentifier, artist: ""), false,
                    "KKBOX: 开播那一帧只管 artistArrivesLate 的播放器")
        expectEqual(TP.artistNotYetReported(bundleID: nil, artist: ""), false, "KKBOX: 没有 bundle id 不算")
        // 歌名还是播放器内部 id 的那一帧(Music.app 实测:歌名、专辑都是同一串 19 位数字)当在加载,哪家都算(02 章决策 148)。
        expectEqual(TP.titleIsPlaceholderID(title: "9218973009185534415", album: "9218973009185534415"), true,
                    "占位 id: 歌名、专辑都是同一串长数字")
        expectEqual(TP.titleIsPlaceholderID(title: "9218973009185534415", album: nil), true, "占位 id: 没有专辑也算")
        expectEqual(TP.titleIsPlaceholderID(title: "9218973009185534415", album: "才華換桃花"), false,
                    "占位 id: 专辑是正经名字时不认(说不定真叫这个)")
        expectEqual(TP.titleIsPlaceholderID(title: "20240501", album: "20240501"), false, "占位 id: 日期这种短数字是正经歌名")
        expectEqual(TP.titleIsPlaceholderID(title: "1999", album: nil), false, "占位 id: 年份是正经歌名")
        expectEqual(TP.titleIsPlaceholderID(title: "4:44", album: nil), false, "占位 id: 带别的字符的不认")
        expectEqual(TP.titleIsPlaceholderID(title: "１２３４５６７８９０１２", album: nil), false, "占位 id: 只认 ASCII 数字")
        expectEqual(TP.titleIsPlaceholderID(title: nil, album: nil), false, "占位 id: 没有歌名不算")
        do {
            let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            let client = (try? String(contentsOfFile: sources.appendingPathComponent(
                "LyrimuseCore/Local/MediaControlClient.swift").path, encoding: .utf8)) ?? ""
            let check = "if artistNotYetReported(bundleID: bundleID, snapshot: snapshot) { return nil }"
            let reject = "guard !trustedPlaybackRejected(bundleID: bundleID, snapshot: snapshot) else {"
            // 函数体里最后那道「不是歌 → 问别家」之前先认出开播那一帧(多选那条路前面还有一道只管信任的未知播放器的,碰不到 KKBOX)。
            func checkedFirst(in fn: String) -> Bool {
                let body = sourceBody(fn, in: client)
                guard let c = body.range(of: check), let r = body.range(of: reject, options: .backwards) else { return false }
                return c.lowerBound < r.lowerBound
            }
            expectEqual(checkedFirst(in: "private static func fetchAutoDetectedSnapshot()")
                            && checkedFirst(in: "private static func fetchMultiSelectedSnapshot("), true,
                        "KKBOX(契约): 自动识别、多选两条路都先认出开播那一帧,不走「不是歌 → 问别家」")
            expectEqual(sourceHas(client, "setSnapshotFailure(.targetLoading)\n        kasetLock.lock()\n        otherPlayerLoadingThisRound = true")
                            && sourceHas(client, "kasetLoadingThisRound = false\n        otherPlayerLoadingThisRound = false")
                            && client.contains("Self.kasetWins(over: found, kaset: kaset, otherPlayerLoading: otherLoading, alreadyPreferred: alreadyPreferred)"),
                        true, "KKBOX(契约): 开播那一帧记成在加载,每拍清零,并告诉 Kaset 那一路")
        }

        // 信任列表里的 KKBOX 升级后挪进播放器选择;勾着自动识别的只从信任列表里拿掉。
        let trustedKK = [kk: "KKBOX", "com.apple.Safari": "Safari"]
        let noAuto = TrustedPlayers.promotingBuiltins(trusted: trustedKK, players: [.qqMusic])
        expectEqual(noAuto.trusted, ["com.apple.Safari": "Safari"], "信任→内置: KKBOX 从信任列表里拿掉,别的留着")
        expectEqual(noAuto.players, [.qqMusic, .kkbox], "信任→内置: 没勾自动识别的补勾 KKBOX,不然升级后就不认了")
        let withAuto = TrustedPlayers.promotingBuiltins(trusted: trustedKK, players: [.auto, .appleMusic])
        expectEqual(withAuto.players, [.auto, .appleMusic], "信任→内置: 勾着自动识别的不用补勾")
        expectEqual(withAuto.trusted, ["com.apple.Safari": "Safari"], "信任→内置: 勾着自动识别也从信任列表里拿掉")
        let untouched = TrustedPlayers.promotingBuiltins(trusted: ["com.apple.Safari": "Safari"], players: [.spotify])
        expectEqual(untouched.trusted, ["com.apple.Safari": "Safari"], "信任→内置: 没有内置播放器就原样")
        expectEqual(untouched.players, [.spotify], "信任→内置: 没有内置播放器就原样(选择)")
        let trustedKaset = [PlaybackPlayer.kaset.bundleIdentifier: "Kaset", "com.apple.Safari": "Safari"]
        let kasetPromoted = TrustedPlayers.promotingBuiltins(trusted: trustedKaset, players: [.appleMusic])
        expectEqual(kasetPromoted.trusted, ["com.apple.Safari": "Safari"], "信任→内置: Kaset 从信任列表里拿掉")
        expectEqual(kasetPromoted.players, [.appleMusic, .kaset], "信任→内置: 没勾自动识别的补勾 Kaset")

        // Amazon Music:放播客时歌手、专辑空,时长 > 0,在放 —— 非歌曲内容;歌手不晚到,不当成开播那一帧。
        let amz = PlaybackPlayer.amazonMusic.bundleIdentifier
        expectEqual(TP.artistlessContent(bundleID: amz, artist: "", duration: 2246, playing: true), true,
                    "Amazon Music: 播客不是歌")
        expectEqual(TP.artistlessContent(bundleID: amz, artist: "Shakira & Burna Boy", duration: 223, playing: true),
                    false, "Amazon Music: 有歌手的照常")
        expectEqual(TrustedPlayers.notASong(bundleID: amz, artist: "", album: "", trusted: [:]), false,
                    "Amazon Music: 歌手不晚到,开播那一帧不拦")
        let trustedAmz = [amz: "Amazon Music"]
        let promotedAmz = TrustedPlayers.promotingBuiltins(trusted: trustedAmz, players: [.appleMusic])
        expectEqual(promotedAmz.trusted, [:], "信任→内置: Amazon Music 从信任列表里拿掉")
        expectEqual(promotedAmz.players, [.appleMusic, .amazonMusic], "信任→内置: 没勾自动识别的补勾 Amazon Music")
        // 上面三家是先进过信任列表、后来才内置的实例;规则本身对每个内置播放器都成立,下一个从信任列表升级上来的
        // 不用再记得补一条。
        for player in PlaybackPlayer.allCases where player != .auto {
            let trustedOne = [player.bundleIdentifier: "\(player)", "com.apple.Safari": "Safari"]
            let other: PlaybackPlayer = player == .qqMusic ? .netease : .qqMusic
            let promoted = TrustedPlayers.promotingBuiltins(trusted: trustedOne, players: [other])
            expectEqual(promoted.trusted, ["com.apple.Safari": "Safari"], "信任→内置: \(player) 从信任列表里拿掉,别的留着")
            expectEqual(promoted.players, [other, player], "信任→内置: 没勾自动识别的补勾 \(player)")
            let promotedWithAuto = TrustedPlayers.promotingBuiltins(trusted: trustedOne, players: [.auto])
            expectEqual(promotedWithAuto.trusted, ["com.apple.Safari": "Safari"],
                        "信任→内置: 勾着自动识别时 \(player) 也从信任列表里拿掉")
            expectEqual(promotedWithAuto.players, [.auto], "信任→内置: 勾着自动识别的不用补勾 \(player)")
        }

        // 切歌间隙保持(PlayerGapHold):KKBOX 切歌时先撤掉 Now Playing,这段时间里 Apple Music 暂停着的旧会话不算换播放器。
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let apple = PlaybackPlayer.appleMusic.bundleIdentifier
        let up: () -> Bool = { true }
        func hold(last: String? = kk, lastKey: String = "y|Song A", since: Date? = nil, new: String?, newKey: String? = "z|Old",
                  playing: Bool = false, running: @escaping () -> Bool = up, at: TimeInterval) -> Bool {
            H.shouldHold(lastBundleID: last, lastTrackKey: lastKey, lastSeenAt: last == nil ? nil : t0, holdingSince: since,
                         newBundleID: new, newTrackKey: newKey,
                         newTitle: newKey.map { String($0.split(separator: "|", omittingEmptySubsequences: false).last ?? "") },
                         newPlaying: playing, lastPlayerRunning: running, now: t0.addingTimeInterval(at))
        }
        expectEqual(hold(new: apple, at: 4), true, "切歌间隙: KKBOX 撤会话、落到暂停的 Apple Music → 保持")
        expectEqual(hold(new: nil, newKey: nil, at: 4), true, "切歌间隙: 谁都没在报 → 保持")
        expectEqual(hold(new: apple, playing: true, at: 4), false, "切歌间隙: 接手的播放器在放 → 照常切(用户真的换了)")
        expectEqual(hold(new: kk, newKey: "y|Song A", at: 4), false, "切歌间隙: 同一个播放器报同一首暂停 → 真暂停,不保持")
        expectEqual(hold(new: kk, newKey: "z|Old", at: 4), true, "切歌间隙: 同一个播放器报别的歌暂停 → 撤会话那一瞬的撕裂快照,保持")
        expectEqual(hold(new: apple, at: H.startWindow + 0.5), false, "切歌间隙: 离最后一次看到它太久才撤 → 不算切歌空档")
        // any-listen 换歌一拍报齐:同一个播放器报别的歌没在放是暂停中换了歌,照常采纳;撤会话那一段(谁都没报 / 落到别家)照旧按住。
        let al = PlaybackPlayer.anyListen.bundleIdentifier
        expectEqual(hold(last: al, new: al, newKey: "z|Next", at: 4), false, "切歌间隙: any-listen 暂停中换歌报下一首没在放 → 照常采纳")
        expectEqual(hold(last: al, since: t0.addingTimeInterval(3), new: al, newKey: "z|Next", at: 4), false,
                    "切歌间隙: any-listen 撤会话保持中报下一首没在放 → 放手")
        expectEqual(hold(last: al, new: nil, newKey: nil, at: 4), true, "切歌间隙: any-listen 撤会话、谁都没报 → 照旧保持")
        expectEqual(hold(last: al, new: apple, at: 4), true, "切歌间隙: any-listen 撤会话、落到暂停的 Apple Music → 照旧保持")
        expectEqual(hold(last: al, new: al, newKey: nil, at: 4), true, "切歌间隙: any-listen 报了没有歌名的一拍 → 照旧保持")
        // 生产里新快照的 trackKey 不会是 nil(「歌手|歌名」,歌名空着也是「|」),按调用处的传法拿真快照造。
        for blankTitle in ["", nil] as [String?] {
            let s = MediaControlSnapshot.forReplay(title: blankTitle, artist: blankTitle, duration: nil, elapsedTime: nil, playing: false,
                                                   bundleIdentifier: al, anchorElapsedTime: nil)
            expectEqual(H.shouldHold(lastBundleID: al, lastTrackKey: "y|Song A", lastSeenAt: t0, holdingSince: nil, newBundleID: al,
                                     newTrackKey: s.trackKey, newTitle: s.title, newPlaying: false, lastPlayerRunning: up,
                                     now: t0.addingTimeInterval(4)), true,
                        "切歌间隙: any-listen 报了歌名为空(\(blankTitle == nil ? "nil" : "空串"))、没在放的一拍 → 照旧保持")
        }
        let gapClient = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(gapClient, "newTitle: snapshot?.title, newPlaying: snapshot?.playing == true"),
                    true, "切歌间隙: 调用处按这一拍的歌名判有没有报歌名")
        expectEqual(H.pausedTrackChangeIsRealBundleIDs, [al], "切歌间隙: 暂停中换歌照常采纳只对 any-listen")
        expectEqual(hold(since: t0.addingTimeInterval(5), new: apple, at: 5 + 19), true, "切歌间隙: 已在保持,按保持起点算(19 秒的空档)")
        expectEqual(hold(since: t0.addingTimeInterval(5), new: apple, at: 5 + H.window + 0.5), false, "切歌间隙: 超过窗口就当它真的不放了")
        expectEqual(hold(new: apple, running: { false }, at: 4), false, "切歌间隙: 播放器已经退出 → 不等")
        expectEqual(hold(last: PlaybackPlayer.kugou.bundleIdentifier, new: apple, at: 4), false,
                    "切歌间隙: 只对实测会撤会话的播放器生效(决策 41)")
        expectEqual(hold(last: nil, new: apple, at: 0), false, "切歌间隙: 之前没有在放的就不保持")
        expectEqual(H.heldElapsed(elapsed: 200, rate: 1, duration: 208, since: 4), 204, "切歌间隙: 位置照墙钟往前走")
        expectEqual(H.heldElapsed(elapsed: 206, rate: 1, duration: 208, since: 4), 208, "切歌间隙: 不超过曲长")
        expectEqual(H.heldElapsed(elapsed: 10, rate: 0, duration: nil, since: 2), 12, "切歌间隙: 速率报 0 按 1 算(它在放)")

        // 网页播放器换歌空档(02 章决策 289):浏览器换歌时同样先撤会话,系统焦点落到暂停着的 Apple Music 上。
        let edge = "com.microsoft.edgemac", chromeApp = "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod"
        let safariGPU = "com.apple.WebKit.GPU"
        for host in [edge, "com.google.Chrome", "com.brave.Browser", "company.thebrowser.Browser", chromeApp, safariGPU,
                     "com.apple.Safari"] {
            expectEqual(H.isWebPlayerHost(host), true, "网页换歌空档: \(host) 是网页播放器的宿主")
            expectEqual(hold(last: host, new: apple, at: 4), true, "网页换歌空档: \(host) 撤会话、落到暂停的 Apple Music → 保持")
            expectEqual(hold(last: host, new: host, newKey: "z|Next", at: 4), true, "网页换歌空档: \(host) 报下一首但没在放 → 保持")
            expectEqual(hold(last: host, new: apple, playing: true, at: 4), false, "网页换歌空档: \(host) 之后别家在放 → 照常切")
        }
        for other in ["org.mozilla.firefox", "com.example.app.cinhimbnkkaeohfgghhklpknlkffjgod", PlaybackPlayer.spotify.bundleIdentifier,
                      apple, "", "com.apple.WebKit.WebContent"] {
            expectEqual(H.isWebPlayerHost(other), false, "网页换歌空档: \(other) 不是网页播放器的宿主")
        }
        expectEqual(H.isWebPlayerHost(nil), false, "网页换歌空档: 没有 bundle id 不算")
        expectEqual(hold(last: "org.mozilla.firefox", new: apple, at: 4), false, "网页换歌空档: 没有脚本接口的浏览器不在内")
        expectEqual(H.dropsSessionBetweenTracks(kk) && H.dropsSessionBetweenTracks(edge)
                    && !H.dropsSessionBetweenTracks(PlaybackPlayer.kugou.bundleIdentifier), true,
                    "网页换歌空档: 内置播放器照旧看标记,另加网页播放器的宿主")
        expectEqual(hold(last: edge, since: t0.addingTimeInterval(5), new: apple, at: 5 + H.webHostWindow - 0.5), true,
                    "网页换歌空档: 浏览器在它自己的窗口内保持")
        expectEqual(hold(last: edge, since: t0.addingTimeInterval(5), new: apple, at: 5 + H.webHostWindow + 0.5), false,
                    "网页换歌空档: 浏览器过了它自己的窗口(关了标签页)就放手")
        expectEqual(H.webHostWindow < H.window, true, "网页换歌空档: 浏览器的窗口比原生播放器短")
        expectEqual(hold(since: t0.addingTimeInterval(5), new: apple, at: 5 + H.webHostWindow + 0.5), true,
                    "网页换歌空档: 原生播放器的窗口不变")

        // 浏览器撤会话、轮询还没读到的那一截:事件流在屏上那份快照之后报会话换走了,播放控制照样拦(02 章决策 295)。
        let edgeApp = "com.microsoft.edgemac.app.cinhimbnkkaeohfgghhklpknlkffjgod"
        expectEqual(H.isWebPlayerHost(edgeApp), true, "网页撤会话未读到: Edge 网页应用是网页宿主")
        func dropUnseen(_ onScreen: String?, owner: String?, ownerAt: TimeInterval = 1, at: TimeInterval = 1.3) -> Bool {
            MC.webHostDropUnseen(onScreenBundleID: onScreen, onScreenSeenAt: t0, streamOwner: owner,
                                 streamOwnerAt: t0.addingTimeInterval(ownerAt), now: t0.addingTimeInterval(at))
        }
        for host in [edge, edgeApp, safariGPU] {
            expectEqual(dropUnseen(host, owner: apple), true, "网页撤会话未读到: \(host) 撤会话、事件流报给了暂停着的 Apple Music → 拦")
            expectEqual(dropUnseen(host, owner: nil), true, "网页撤会话未读到: \(host) 撤会话、谁都没报 → 拦")
            expectEqual(dropUnseen(host, owner: host), false, "网页撤会话未读到: \(host) 会话回到原宿主 → 不拦")
            expectEqual(dropUnseen(host, owner: apple, ownerAt: -0.5), false,
                        "网页撤会话未读到: \(host) 变化早于屏上那份快照(轮询已经读过) → 不拦")
            expectEqual(dropUnseen(host, owner: apple, at: 1 + MC.webHostDropUnseenWindow - 0.1), true,
                        "网页撤会话未读到: \(host) 3 秒以内 → 拦")
            expectEqual(dropUnseen(host, owner: apple, at: 1 + MC.webHostDropUnseenWindow + 0.1), false,
                        "网页撤会话未读到: \(host) 超过 3 秒 → 不拦")
        }
        expectEqual(dropUnseen(apple, owner: edge), false, "网页撤会话未读到: 屏上是 Apple Music 不拦")
        expectEqual(dropUnseen(apple, owner: nil), false, "网页撤会话未读到: 屏上是 Apple Music、会话没了也不拦")
        expectEqual(dropUnseen(PlaybackPlayer.kaset.bundleIdentifier, owner: apple), false, "网页撤会话未读到: 屏上是 Kaset 不拦")
        expectEqual(dropUnseen(PlaybackPlayer.kaset.bundleIdentifier, owner: safariGPU), false,
                    "网页撤会话未读到: Kaset 内嵌网页跟 Safari 报同一个媒体进程,分不出,不拦")
        expectEqual(dropUnseen("com.apple.Safari", owner: safariGPU), false, "网页撤会话未读到: 屏上记成 Safari、事件流报它的媒体进程算同一家")
        expectEqual(dropUnseen(nil, owner: apple), false, "网页撤会话未读到: 屏上没有不拦")
        expectEqual(MC.webHostDropUnseen(onScreenBundleID: edge, onScreenSeenAt: t0, streamOwner: apple, streamOwnerAt: nil,
                                         now: t0.addingTimeInterval(1)), false, "网页撤会话未读到: 事件流没报过不拦")

        // 原生播放器换歌撤会话(KKBOX、洛雪、Pear Desktop):空档保持着、系统那边不是它,或事件流已报撤会话、轮询还没读到,
        // 播放控制都不发(02 章决策 296)。
        let lx = PlaybackPlayer.lxMusic.bundleIdentifier, pear = PlaybackPlayer.pearDesktop.bundleIdentifier
        let kugou = PlaybackPlayer.kugou.bundleIdentifier
        func nativeUnseen(_ onScreen: String?, owner: String?, ownerAt: TimeInterval = 1, at: TimeInterval = 1.3) -> Bool {
            MC.nativeDropUnseen(onScreenBundleID: onScreen, onScreenSeenAt: t0, streamOwner: owner,
                                streamOwnerAt: t0.addingTimeInterval(ownerAt), now: t0.addingTimeInterval(at))
        }
        for player in [kk, lx, pear] {
            expectEqual(MC.nativeGapLandsElsewhere(heldBundleID: player, newBundleID: apple), true,
                        "原生换歌撤会话: \(player) 保持着、系统焦点落到暂停着的 Apple Music → 拦")
            expectEqual(MC.nativeGapLandsElsewhere(heldBundleID: player, newBundleID: nil), true,
                        "原生换歌撤会话: \(player) 保持着、系统谁都没报 → 拦")
            expectEqual(MC.nativeGapLandsElsewhere(heldBundleID: player, newBundleID: player), false,
                        "原生换歌撤会话: \(player) 会话回到它自己(撕裂快照) → 不拦")
            expectEqual(nativeUnseen(player, owner: apple), true, "原生换歌撤会话: \(player) 撤会话、事件流报给了暂停着的 Apple Music → 拦")
            expectEqual(nativeUnseen(player, owner: nil), true, "原生换歌撤会话: \(player) 撤会话、谁都没报 → 拦")
            expectEqual(nativeUnseen(player, owner: player), false, "原生换歌撤会话: \(player) 会话回到原播放器 → 不拦")
            expectEqual(nativeUnseen(player, owner: apple, ownerAt: -0.5), false,
                        "原生换歌撤会话: \(player) 变化早于屏上那份快照(轮询已经读过) → 不拦")
            expectEqual(nativeUnseen(player, owner: apple, at: 1 + MC.nativeDropUnseenWindow - 0.1), true,
                        "原生换歌撤会话: \(player) 上限以内 → 拦")
            expectEqual(nativeUnseen(player, owner: apple, at: 1 + MC.nativeDropUnseenWindow + 0.1), false,
                        "原生换歌撤会话: \(player) 超过上限 → 不拦")
            expectEqual(dropUnseen(player, owner: apple), false, "原生换歌撤会话: \(player) 不走网页那条判据")
        }
        expectEqual(MC.nativeDropUnseenWindow > 0 && MC.nativeDropUnseenWindow <= H.window, true,
                    "原生换歌撤会话: 未读到那一截的上限在空档保持的窗口以内")
        for other in [kugou, apple, edge, PlaybackPlayer.kaset.bundleIdentifier] {
            expectEqual(MC.nativeGapLandsElsewhere(heldBundleID: other, newBundleID: kk == other ? apple : kk), false,
                        "原生换歌撤会话: 屏上是 \(other)(没标 dropsSessionBetweenTracks)不拦")
            expectEqual(nativeUnseen(other, owner: apple == other ? kk : apple), false,
                        "原生换歌撤会话: 屏上是 \(other) 时事件流的变化不拦")
            expectEqual(nativeUnseen(other, owner: nil), false, "原生换歌撤会话: 屏上是 \(other)、会话没了也不拦")
        }
        expectEqual(MC.nativeGapLandsElsewhere(heldBundleID: nil, newBundleID: apple), false, "原生换歌撤会话: 没有保持着的不拦")
        expectEqual(nativeUnseen(nil, owner: apple), false, "原生换歌撤会话: 屏上没有不拦")
        expectEqual(MC.nativeDropUnseen(onScreenBundleID: kk, onScreenSeenAt: t0, streamOwner: apple, streamOwnerAt: nil,
                                        now: t0.addingTimeInterval(1)), false, "原生换歌撤会话: 事件流没报过不拦")

        // 会话在放时被撤(PlayerGapHold.shouldHoldWhileOutputting):网易云冷启动后一两秒内开播,启动时那次延迟的清空
        // 把在放的会话撤掉、声音照放,直到暂停或换歌才重新登记(02 章决策 96)。
        let ne = PlaybackPlayer.netease.bundleIdentifier
        func holdOut(last: String? = ne, elapsed: Double? = 6, duration: Double? = 208, new: String? = nil,
                     playing: Bool = false, outputting: Bool = true, at: TimeInterval) -> Bool {
            H.shouldHoldWhileOutputting(lastBundleID: last, lastElapsed: elapsed, lastDuration: duration,
                                        lastSeenAt: last == nil ? nil : t0, newBundleID: new, newPlaying: playing,
                                        outputting: { outputting }, now: t0.addingTimeInterval(at))
        }
        expectEqual(holdOut(at: 1), true, "会话在放时被撤: 谁都没在报、它还在出声 → 保持")
        expectEqual(holdOut(new: apple, at: 30), true, "会话在放时被撤: 落到暂停着的 Apple Music、它还在出声 → 保持")
        expectEqual(holdOut(new: apple, playing: true, at: 30), false, "会话在放时被撤: 别的播放器在放 → 照常切")
        expectEqual(holdOut(new: ne, at: 30), false, "会话在放时被撤: 它自己重新登记了(暂停 / 换歌)→ 照常采纳")
        expectEqual(holdOut(outputting: false, at: 1), false, "会话在放时被撤: 不出声了 → 不保持")
        expectEqual(holdOut(at: 208 - 6 + H.whileOutputtingEndGrace - 0.5), true, "会话在放时被撤: 推算的位置还在曲长以内 → 保持")
        expectEqual(holdOut(at: 208 - 6 + H.whileOutputtingEndGrace + 0.5), false,
                    "会话在放时被撤: 推算过了曲长还没有新会话 → 当它放完了")
        expectEqual(holdOut(duration: nil, at: H.whileOutputtingMaxHold - 1), true, "会话在放时被撤: 不知道曲长时在上限内保持")
        expectEqual(holdOut(duration: nil, at: H.whileOutputtingMaxHold + 1), false, "会话在放时被撤: 不知道曲长时过了上限不保持")
        expectEqual(holdOut(last: kk, at: 1), false, "会话在放时被撤: 只对实测会这样的播放器生效(决策 41)")
        expectEqual(holdOut(last: nil, at: 1), false, "会话在放时被撤: 之前没采纳过快照就不保持")
        var askedOutput = false
        _ = H.shouldHoldWhileOutputting(lastBundleID: ne, lastElapsed: 6, lastDuration: 208, lastSeenAt: t0, newBundleID: apple,
                                        newPlaying: true, outputting: { askedOutput = true; return true },
                                        now: t0.addingTimeInterval(1))
        expectEqual(askedOutput, false, "会话在放时被撤: 别的条件不满足时不去问出声")
        if let paused = try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(
            #"{"title":"异类","artist":"华晨宇","duration":208,"elapsedTime":6,"playing":false,"playbackRate":0,"bundleIdentifier":"com.netease.163music"}"#.utf8)) {
            let held = paused.playing(atElapsed: 9, capturedAt: t0)
            expectEqual(held.playing == true && held.playbackRate == 1 && held.elapsedTime == 9 && held.title == "异类", true,
                        "会话在放时被撤: 上一份还是暂停着登记的那份时,保持出来的当成在放")
        } else {
            expectEqual(true, false, "会话在放时被撤: 测试用快照解不出来")
        }
    }

    // ---- 标题里拼着歌手的播放器(PlayerTitleSplit,02 章决策 126) ----
    // Reamp 不报歌手和专辑:有歌手标签时标题是「歌手 - 歌名」,没有标签时是带扩展名的文件名。
    do {
        let reamp = PlaybackPlayer.reamp.bundleIdentifier
        func split(_ title: String?, artist: String? = nil, bundle: String? = PlaybackPlayer.reamp.bundleIdentifier) -> String? {
            PlayerTitleSplit.split(bundleID: bundle, title: title, artist: artist).map { "\($0.artist)|\($0.title)" }
        }
        expectEqual(split("方大同 - Orange Moon"), "方大同|Orange Moon", "拆标题: 歌手 - 歌名")
        expectEqual(split("AiNA THE END - 革命道中 - On The Way"), "AiNA THE END|革命道中 - On The Way",
                    "拆标题: 按第一个 ` - ` 拆,歌名里的留着")
        expectEqual(split("A-Lin - 删了一百遍"), "A-Lin|删了一百遍", "拆标题: 歌手名里不带空格的 - 不受影响")
        expectEqual(split("AJR - Karma.mp3"), "AJR|Karma", "拆标题: 没有标签时报的文件名先去掉扩展名")
        expectEqual(split("track08.MP3"), "|track08", "拆标题: 拆不出歌手时只去掉扩展名")
        expectEqual(split("01 - Intro.mp3"), "|Intro", "拆标题: 文件名开头的音轨号不当歌手")
        expectEqual(split("周杰伦 - 07 - 晴天.flac"), "周杰伦|晴天", "拆标题: 歌名前的音轨号去掉")
        expectEqual(split("003 - Song.mp3"), "|Song", "拆标题: 0 开头的三位也是音轨号")
        expectEqual(split("311 - Down.mp3"), "311|Down", "拆标题: 三位数的乐队名不当音轨号")
        expectEqual(split("Maybe Man"), nil, "拆标题: 只有歌名、没什么可改")
        expectEqual(split("Mr. Brightside"), nil, "拆标题: 点号后面不是音频扩展名就不去")
        expectEqual(split(" - Intro"), nil, "拆标题: 拆出来一边是空的就不拆")
        expectEqual(split("方大同 - Orange Moon", artist: "方大同"), nil, "拆标题: 已经报了歌手的不动")
        // GBK 标签被当成 Latin-1 读出来的乱码(「周杰伦 - 稻香」),先还原再拆;带重音的西文不能被误还原。
        expectEqual(split("\u{D6}\u{DC}\u{BD}\u{DC}\u{C2}\u{D7} - \u{B5}\u{BE}\u{CF}\u{E3}"), "周杰伦|稻香", "拆标题: GBK 乱码先还原")
        expectEqual(split("\u{B5}\u{BE}\u{CF}\u{E3}"), "|稻香", "拆标题: 只有歌名的乱码也还原")
        expectEqual(split("M\u{F6}tley Cr\u{FC}e - Kickstart My Heart"), "M\u{F6}tley Cr\u{FC}e|Kickstart My Heart",
                    "拆标题: 带重音的西文不当乱码")
        expectEqual(split("Beyonc\u{E9} - D\u{E9}j\u{E0} Vu"), "Beyonc\u{E9}|D\u{E9}j\u{E0} Vu", "拆标题: 词尾的重音字母不当乱码")
        expectEqual(split("Sigur R\u{F3}s - Hopp\u{ED}polla"), "Sigur R\u{F3}s|Hopp\u{ED}polla", "拆标题: 冰岛语不当乱码")
        // 网络电台流(没有时长):标题末尾那组「(台名和简介)」去掉再拆;本地文件(有时长)不动。
        let somaFM = "Marc Minot - 6 Sec to the Moon (Groove Salad: a nicely chilled plate of ambient beats and grooves. [SomaFM])"
        expectEqual(PlayerTitleSplit.split(bundleID: reamp, title: somaFM, artist: nil, isStream: true).map { "\($0.artist)|\($0.title)" },
                    "Marc Minot|6 Sec to the Moon", "拆标题: 电台流去掉末尾的台名")
        expectEqual(PlayerTitleSplit.split(bundleID: reamp, title: "A - B (Remix) (Station (HD))", artist: nil, isStream: true).map { "\($0.artist)|\($0.title)" },
                    "A|B (Remix)", "拆标题: 电台流只去最后一组括号(里面可以再套括号)")
        expectEqual(PlayerTitleSplit.split(bundleID: reamp, title: "A - B (Remix)", artist: nil).map { "\($0.artist)|\($0.title)" },
                    "A|B (Remix)", "拆标题: 本地文件的括号不动")
        PlayerTitleSplit.resetStreamDelayLine()
        let streamed = PlayerTitleSplit.applied(to: .forReplay(title: somaFM, artist: nil, duration: nil, elapsedTime: 0, playing: true,
                                                bundleIdentifier: reamp, anchorElapsedTime: 0))
        expectEqual(streamed.map { "\($0.artist ?? "")|\($0.title ?? "")" }, "Marc Minot|6 Sec to the Moon",
                    "拆标题: 快照出口按没有时长认电台流")
        expectEqual(PlayerTitleSplit.identityParts(bundleID: reamp, title: somaFM, artist: nil).map { "\($0.artist)|\($0.title)" },
                    "Marc Minot|6 Sec to the Moon", "拆标题: 封面那次独立取回(拿不到时长)换出同一份歌手和歌名")
        let placeholder = { (title: String, duration: Double?, playing: Bool) in
            PlayerTitleSplit.streamPlaceholder(bundleID: reamp, title: title, artist: nil, duration: duration, playing: playing)
        }
        expectEqual(placeholder("[connecting to host] http://ice1.somafm.com/groovesalad-128-mp3", nil, false), true,
                    "电台流: 连接那一拍不是歌")
        expectEqual(placeholder("Groove Salad: a nicely chilled plate of ambient beats and grooves. [SomaFM]", nil, false), true,
                    "电台流: 单报台名那一拍不是歌")
        expectEqual(placeholder(somaFM, nil, false), false, "电台流: 拆得出歌手的暂停着照样是歌")
        expectEqual(placeholder("Big Url: - This Is Groove Salad And As (Groove Salad: a nicely chilled plate of ambient beats and grooves. [SomaFM])",
                                nil, true), true, "电台流: 前半截提到台名的是台标广告")
        expectEqual(placeholder(somaFM, nil, true), false, "电台流: 没提台名的在放照样是歌")
        expectEqual(PlayerTitleSplit.mentionsStation("FIP Session - Song (FIP)"), false, "电台流: 台名不到 4 个字符不比")
        expectEqual(PlayerTitleSplit.mentionsStation("A - B (Remix)"), false, "电台流: 括号里不是台名时对不上")
        expectEqual(placeholder("Groove Salad", nil, true), false, "电台流: 在放的不拦")
        expectEqual(placeholder("[connecting to host] http://127.0.0.1:8765/stream", nil, true), true,
                    "电台流: 没收到第一份标题、在放时也报「[connecting to host] 网址」,照样不是歌")
        expectEqual([placeholder("Buffering 12%", nil, false), placeholder("Buffering 100%", nil, true)], [true, true],
                    "电台流: 攒缓冲那几拍(在放时也报)不是歌")
        expectEqual([PlayerTitleSplit.isBufferingTitle("Buffering 1000%"), PlayerTitleSplit.isBufferingTitle("Buffering %"),
                     PlayerTitleSplit.isBufferingTitle("Buffering 50% - Song"), PlayerTitleSplit.isBufferingTitle("buffering 50%")],
                    [false, false, false, false], "电台流: 只认整串「Buffering 1~3 位数字%」")
        expectEqual(placeholder("Buffering 50%", 200, true), false, "电台流: 有时长的本地文件叫这个名字也不拦")
        expectEqual(placeholder("track08", 60, false), false, "电台流: 有时长的本地文件不拦")
        expectEqual(PlayerTitleSplit.streamPlaceholder(bundleID: PlaybackPlayer.kkbox.bundleIdentifier, title: "x", artist: nil, duration: nil,
                                        playing: false), false, "电台流: 只认 Reamp")
        let clientSource = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(clientSource, contain: "|| PlayerTitleSplit.streamPlaceholder(bundleID: bundleID, title: snapshot.title"),
                    true, "电台流 契约: 连接那两拍走「不是音乐」那道闸(playerContentNotMusic)")
        expectEqual(PlayerTitleSplit.strippingTrailingParenthetical("(Groove Salad)"), "(Groove Salad)", "拆标题: 整串都是括号时不去")
        expectEqual([PlayerTitleSplit.shouldLookUpFile(found: nil, attempts: 0, sinceChecked: 0),
                     PlayerTitleSplit.shouldLookUpFile(found: true, attempts: 1, sinceChecked: 100),
                     PlayerTitleSplit.shouldLookUpFile(found: false, attempts: 1, sinceChecked: 1),
                     PlayerTitleSplit.shouldLookUpFile(found: false, attempts: 1, sinceChecked: 2.5),
                     PlayerTitleSplit.shouldLookUpFile(found: false, attempts: 3, sinceChecked: 5),
                     PlayerTitleSplit.shouldLookUpFile(found: false, attempts: 3, sinceChecked: 21)],
                    [true, false, false, true, false, true],
                    "找正在放的文件: 没找过就找、找到过不再找、没找到隔 2 秒再找,连着 3 次都没有就隔 20 秒再找一轮")
        // 电台流延迟线:新标题晚 streamLeadSecs 才换上去,进度从推算的出声时刻起算;连上后的第一首不给进度。
        do {
            let t0 = Date(timeIntervalSince1970: 5_000)
            func step(_ line: Line, _ raw: String, titleAt: Double, now: Double, playing: Bool = true) -> Line {
                PlayerTitleSplit.advance(line, raw: raw, artist: "A", title: raw, titleAt: t0.addingTimeInterval(titleAt),
                          playing: playing, now: t0.addingTimeInterval(now), lead: 4.6)
            }
            let first = step(Line(), "x", titleAt: 0, now: 1)
            expectEqual(first.shown?.raw == "x" && first.shown?.start == nil && first.pending == nil, true,
                        "电台延迟线: 连上后的第一首不知道起点")
            let waiting = step(first, "y", titleAt: 100, now: 101)
            expectEqual(waiting.shown?.raw == "x" && waiting.pending?.start == t0.addingTimeInterval(104.6), true,
                        "电台延迟线: 新标题先挂着,屏上还是上一首")
            let switched = step(waiting, "y", titleAt: 100, now: 104.7)
            expectEqual(switched.shown?.raw == "y" && switched.shown?.start == t0.addingTimeInterval(104.6) && switched.pending == nil,
                        true, "电台延迟线: 到点换上,起点是换标题加提前量")
            expectEqual(step(waiting, "x", titleAt: 0, now: 102).pending, nil, "电台延迟线: 标题又变回去就撤掉挂着的")
            expectEqual(step(switched, "y", titleAt: 100, now: 110, playing: false), Line(), "电台延迟线: 没在放就清空")
        }
        do {
            PlayerTitleSplit.resetStreamDelayLine()
            let t0 = Date(timeIntervalSince1970: 6_000)
            func feed(_ title: String, elapsed: Double, at t: Double) -> MediaControlSnapshot? {
                PlayerTitleSplit.applied(to: .forReplay(title: title, artist: nil, duration: nil, elapsedTime: elapsed, playing: true,
                                         bundleIdentifier: reamp, anchorElapsedTime: 0), now: t0.addingTimeInterval(t))
            }
            let a = feed("A1 - One (Station: x [S])", elapsed: 30, at: 0)
            expectEqual(a?.title == "One" && a?.elapsedTime == nil, true, "电台延迟线 出口: 第一首不给进度")
            let held = feed("B2 - Two (Station: x [S])", elapsed: 0.5, at: 10)
            expectEqual(held?.title == "One" && held?.artist == "A1" && held?.republishDueBy == t0.addingTimeInterval(12.4), true,
                        "电台延迟线 出口: 换标题后先接着报上一首,到点补查")
            let b = feed("B2 - Two (Station: x [S])", elapsed: 6.6, at: 16.1)
            expectEqual(b?.title == "Two" && b?.artist == "B2" && abs((b?.elapsedTime ?? -1) - 3.7) < 0.001, true,
                        "电台延迟线 出口: 换上之后进度从推算的出声时刻起算")
            expectEqual(PlayerTitleSplit.streamClockKnown(bundleID: reamp, duration: nil, elapsed: b?.elapsedTime), true,
                        "电台延迟线: 起点推算过的才拿缓存曲长")
            expectEqual(PlayerTitleSplit.streamClockKnown(bundleID: reamp, duration: nil, elapsed: nil), false, "电台延迟线: 起点不知道的不拿")
            PlayerTitleSplit.resetStreamDelayLine()
            expectEqual(EnrichCacheReader.albumlessDuration(durations: [193.0, 192.0]), 193,
                        "电台曲长: 空专辑查不到时用同名带专辑的条目(曲长一致)")
            expectEqual(EnrichCacheReader.albumlessDuration(durations: [193.0, 240.0]), nil,
                        "电台曲长: 几条曲长对不上(不同录音)不用")
            expectEqual(EnrichCacheReader.albumlessDuration(durations: []), nil, "电台曲长: 一条都没有为 nil")
        }
        expectEqual(PlayerTitleSplit.strippingTrailingParenthetical("Song(Live)"), "Song(Live)", "拆标题: 括号前不是空格时不去")
        expectEqual([nil, 0, -1, .infinity, 213].map { PlayerTitleSplit.isStream(duration: $0) }, [true, true, true, true, false],
                    "拆标题: 没有正数时长才算电台流")
        // Big5 标签的乱码(繁体歌名),和按 GBK 存的日文(带 GBK 扩展区的「譲」)。
        expectEqual(split("\u{A9}P\u{AA}N\u{AD}\u{DB} - \u{B4}\u{B8}\u{A4}\u{D1}"), "周杰倫|晴天", "拆标题: Big5 乱码先还原")
        expectEqual(split("\u{B1}i\u{BE}\u{C7}\u{A4}\u{CD} - \u{A7}k\u{A7}O"), "張學友|吻別", "拆标题: 后一字节是 ASCII 的 Big5 字也认")
        expectEqual(split("\u{A4}\u{FD}\u{B5}\u{E1} - \u{AC}\u{F5}\u{A8}\u{A7}"), "王菲|紅豆",
                    "拆标题: 按 GBK 也解得开(解出假名)的 Big5,常用字多的那边赢")
        expectEqual(split("\u{A4}\u{AD}\u{A4}\u{EB}\u{A4}\u{D1} - \u{AD}\u{CF}\u{B1}j"), "五月天|倔強",
                    "拆标题: 歌手、歌名连在一起判:单看「五月天」按 GBK 是成串假名(くるぱ)、两边打平,连上歌名就是 Big5")
        expectEqual(split("Jay Chou - \u{B4}\u{B8}\u{A4}\u{D1}"), "Jay Chou|晴天", "拆标题: 按 GBK 解出假名(锤ぱ)的 Big5,假名只记一半")
        expectEqual(split("\u{C1}\u{D6}\u{BF}\u{A1}\u{BD}\u{DC} - \u{BD}\u{AD}\u{C4}\u{CF}"), "林俊杰|江南",
                    "拆标题: 两边常用字一样多(按 Big5 是「輿縑豌 - 蔬鰍」)算 GBK")
        expectEqual(split("\u{BE}\u{C3}\u{CA}\u{AF}\u{D7}j - \u{A4}\u{A2}\u{A4}\u{CE}\u{CF}\u{C4}\u{A4}\u{D8}"), "久石譲|あの夏へ",
                    "拆标题: 按 GBK 存的日文(扩展区汉字 + 假名)不当 Big5")
        expectEqual(split("\u{A5}\u{C9}\u{A5}\u{E9}\u{A4}\u{A8}\u{A4}\u{E2}\u{A4}\u{F3}"), "|ドラえもん",
                    "拆标题: 按 GBK 存、全是假名的日文(成串假名记满分)")
        expectEqual(split("BAD\u{A5}\u{E2}\u{A9}`\u{A5}\u{C9}"), "|BADモード", "拆标题: 长音符「ー」也算成串假名")
        expectEqual(split("2000\u{A6}~"), "|2000年", "拆标题: 只有一个汉字的 Big5 也还原")
        expectEqual(split("Sigur R\u{F3}s - \u{DE}\u{FA}"), "Sigur R\u{F3}s|\u{DE}\u{FA}", "拆标题: 整串里有西文词就整串当西文")
        for latin in ["Bj\u{F6}rk - J\u{F3}ga", "Sigur R\u{F3}s - \u{C1}g\u{E6}tis byrjun", "M\u{E5}neskin - Zitti e buoni",
                      "V\u{E4}h\u{E4}n", "S\u{E4}\u{E4}", "R\u{F6}yksopp - Eple"] {
            expectEqual(split(latin), latin.contains(" - ") ? latin.replacingOccurrences(of: " - ", with: "|") : nil,
                        "拆标题: 西文不当 GBK / Big5 乱码(\(latin))")
        }
        expectEqual(split("方大同 - Orange Moon", bundle: PlaybackPlayer.kkbox.bundleIdentifier), nil,
                    "拆标题: 只对登记的播放器生效(决策 41)")
        let raw = MediaControlSnapshot.forReplay(title: "方大同 - Orange Moon", artist: nil, album: nil, duration: 335,
                                                 elapsedTime: 0, playing: true, bundleIdentifier: reamp, anchorElapsedTime: 0)
        let fixed = PlayerTitleSplit.applied(to: raw)
        expectEqual(fixed?.artist == "方大同" && fixed?.title == "Orange Moon" && fixed?.duration == 335, true,
                    "拆标题: 应用到快照上,别的字段不变")
        // 独立取回的封面载荷没拆,算出来的身份要跟拆过的快照一致,不然封面被当成别的歌丢掉。
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: reamp, artist: nil, title: "方大同 - Orange Moon", state: nil),
                    fixed?.identityKey, "拆标题: 封面载荷的身份跟拆过的快照一致")
        let bare = PlayerTitleSplit.applied(to: MediaControlSnapshot.forReplay(
            title: "track08.mp3", artist: nil, duration: 60, elapsedTime: 0, playing: true, bundleIdentifier: reamp,
            anchorElapsedTime: 0))
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: reamp, artist: nil, title: "track08.mp3", state: nil),
                    bare?.identityKey, "拆标题: 只去掉扩展名的也一致")

        // 正在放的文件:照 Reamp 拼标题的规则核对是不是这一首,对上了用文件里的歌手、歌名、专辑、精确时长。
        let soldOut = Tags(title: "Sold Out", artist: "Hawk Nelson", album: "Diamonds", duration: 213.133)
        func fileMatch(_ reported: String, _ duration: Double?, _ tags: Tags, file: String = "x.mp3") -> Bool {
            PlayerTitleSplit.fileMatches(reportedTitle: reported, reportedDuration: duration, tags: tags, fileName: file)
        }
        expectEqual(fileMatch("Hawk Nelson - Sold Out", 213, soldOut), true, "文件标签: 歌手 - 歌名对上")
        expectEqual(fileMatch("Hawk Nelson - Sold Out", 180, soldOut), false, "文件标签: 时长差太多不是这首(同名的另一个文件)")
        expectEqual(fileMatch("Hawk Nelson - Diamonds", 213, soldOut), false, "文件标签: 标题对不上(播放器预读的下一首)")
        let titleOnly = Tags(title: "Maybe Man", artist: "", album: "", duration: 220.1)
        expectEqual(fileMatch("Maybe Man", 220, titleOnly), true, "文件标签: 只有歌名")
        let show = Tags(title: "第三十一集", artist: "主持：伍諾韻\n \n 嘉賓：朱佩君", album: "", duration: 2207.7)
        expectEqual(fileMatch("主持：伍諾韻\n \n 嘉賓：朱佩君 - 第三十一集\n", 2207, show), true,
                    "文件标签: 标签带换行,播放器报的原样带着末尾的换行")
        expectEqual([PlayerTitleSplit.cachedFileReplaced(cachedPath: "/m/a.mp3", openAudioPaths: ["/m/a.ogg"]),
                     PlayerTitleSplit.cachedFileReplaced(cachedPath: "/m/a.mp3", openAudioPaths: ["/m/a.mp3"]),
                     PlayerTitleSplit.cachedFileReplaced(cachedPath: "/m/a.mp3", openAudioPaths: [])],
                    [true, false, false], "文件标签: 同一串标题换了文件才重找,一个都没开着时照旧")
        expectEqual([PlayerTitleSplit.readsOpenFile(bundleID: reamp, duration: 114), PlayerTitleSplit.readsOpenFile(bundleID: reamp, duration: nil),
                     PlayerTitleSplit.readsOpenFile(bundleID: reamp, duration: 0), PlayerTitleSplit.readsOpenFile(bundleID: reamp, duration: .infinity),
                     PlayerTitleSplit.readsOpenFile(bundleID: PlaybackPlayer.vox.bundleIdentifier, duration: 114),
                     PlayerTitleSplit.readsOpenFile(bundleID: nil, duration: 114)],
                    [true, false, false, false, false, false], "文件标签: 只认 Reamp,放电台流(没有正数时长)时不按开着的文件认")
        expectEqual(sourceHas(sourceBody("static func fileIdentity(bundleID: String?", in: (try? String(contentsOfFile: URL(fileURLWithPath: #filePath)
                                  .deletingLastPathComponent().deletingLastPathComponent()
                                  .appendingPathComponent("LyrimuseCore/Local/PlayerTitleSplit.swift").path, encoding: .utf8)) ?? ""),
                              "guard readsOpenFile(bundleID: bundleID, duration: duration), let title, !title.isEmpty else { return nil }"),
                    true, "文件标签: 按标题记下的文件在放电台流时不查(同名本机文件的标签和时长不套到流上)")
        let untagged = Tags(title: "", artist: "", album: "", duration: 245.3)
        expectEqual(fileMatch("AJR - Karma.mp3", 245, untagged, file: "AJR - Karma.mp3"), true, "文件标签: 没写标签按文件名对")
        expectEqual(PlayerTitleSplit.identity(from: untagged) == nil, true, "文件标签: 没写歌名的交回拆标题")
        let mojibake = Tags(title: "\u{B5}\u{BE}\u{CF}\u{E3}", artist: "\u{D6}\u{DC}\u{BD}\u{DC}\u{C2}\u{D7}", album: "",
                            duration: 223.5)
        expectEqual(fileMatch("\u{D6}\u{DC}\u{BD}\u{DC}\u{C2}\u{D7} - \u{B5}\u{BE}\u{CF}\u{E3}", 223, mojibake), true,
                    "文件标签: 老 MP3 的乱码两边一样,照样对得上")
        expectEqual(PlayerTitleSplit.identity(from: mojibake).map { "\($0.artist)|\($0.title)" }, "周杰伦|稻香", "文件标签: 换上去之前还原乱码")
        let japanese = Tags(title: "\u{A5}\u{C9}\u{A5}\u{E9}\u{A4}\u{A8}\u{A4}\u{E2}\u{A4}\u{F3}",
                            artist: "\u{CB}\u{AE}\u{CC}\u{EF}\u{A4}\u{EF}\u{A4}\u{B5}\u{A4}\u{D3}", album: "", duration: 200)
        expectEqual(PlayerTitleSplit.identity(from: japanese).map { "\($0.artist)|\($0.title)" }, "水田わさび|ドラえもん",
                    "文件标签: 几个标签一起判编码")
        let mayday = Tags(title: "\u{AD}\u{CF}\u{B1}j", artist: "\u{A4}\u{AD}\u{A4}\u{EB}\u{A4}\u{D1}", album: "", duration: 254)
        expectEqual(PlayerTitleSplit.identity(from: mayday).map { "\($0.artist)|\($0.title)" }, "五月天|倔強",
                    "文件标签: 分开判的话「五月天」按 GBK 是成串假名,连上歌名一起判才是 Big5")

        // QQ 音乐、网易云、酷狗用「打开文件」、Spotify 从「本地文件」列表放本机文件:三种报法都认得出是哪个文件(报法见 02 章决策 188、196)。
        do {
            let tagged = Tags(title: "Tag Title", artist: "Tag Artist", album: "Tag Album", duration: 90.04)
            let file = "Name Artist - Name Song.mp3"
            func open(_ artist: String, _ title: String, _ duration: Double?, _ tags: Tags?, file name: String = file) -> Bool {
                O.fileMatches(reportedArtist: artist, reportedTitle: title, reportedDuration: duration, tags: tags, fileName: name)
            }
            expectEqual(open("Tag Artist", "Tag Title", 90, tagged), true, "开着的文件: QQ 报标签里的歌手歌名")
            expectEqual(open("Tag Artist", "Tag Title", 90, tagged, file: "LyrimuseC4Test.mp3"), true,
                        "开着的文件: Spotify 报标签里的歌手歌名,文件名跟歌名无关")
            expectEqual(O.bundleIDs.contains(PlaybackPlayer.spotify.bundleIdentifier), true, "开着的文件: Spotify 放本地文件也找")
            expectEqual(O.bundleIDs.contains(PlaybackPlayer.kuwo.bundleIdentifier), true, "开着的文件: 酷我放下载的音乐也找")
            expectEqual(open("别人", "Tag Title", 90, tagged), false, "开着的文件: 歌名一样、歌手不同不是这首")
            expectEqual(open("Tag Artist", file, 90.25, tagged), true, "开着的文件: 网易云把带扩展名的文件名报成歌名")
            expectEqual(open("Name Artist", "Name Song", 90, tagged), true, "开着的文件: 酷狗按文件名拆歌手歌名")
            expectEqual(open("c4", "probe", 90, tagged, file: "c4-probe.mp3"), true, "开着的文件: 酷狗拆不带空格的「-」")
            expectEqual(open("Tag Artist", "Tag Title", 60, tagged), false, "开着的文件: 时长差太多不是这首")
            expectEqual(open("Milky Day", "Let Me", 185, tagged), false, "开着的文件: 在线放的别的歌对不上")
            expectEqual(open("", "Name Artist - Name Song", nil, nil), true, "开着的文件: 读不出标签时按文件名对")

            // GBK 标签:AudioToolbox 按 Latin-1 解,foobar2000 按 Windows-1252 解(0x81 / 0x90 / 0x9D 这类没定义的显示成「?」),
            // 字节取自真机样本(「鄧麗君測試曲」「丂亐亖測」,GBK 扩展区的首字节、尾字节落在 0x80~0x9F)。
            func latin1(_ bytes: [UInt8]) -> String { String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) })) }
            let extTitle: [UInt8] = [0xE0, 0x87, 0xFB, 0x90, 0xBE, 0xFD, 0x9C, 0x79, 0xD4, 0x87, 0xC7, 0xFA]
            let extArtist: [UInt8] = [0xE0, 0x87, 0xFB, 0x90, 0xBE, 0xFD]
            let extB: [UInt8] = [0x81, 0x40, 0x81, 0x80, 0x81, 0x81, 0x9C, 0x79]
            let gbkExt = Tags(title: latin1(extTitle), artist: latin1(extArtist), album: "", duration: 40.05)
            let gbkExtB = Tags(title: latin1(extB), artist: latin1(extArtist), album: "", duration: 40.05)
            let fooTitle = "\u{E0}\u{2021}\u{FB}?\u{BE}\u{FD}\u{153}y\u{D4}\u{2021}\u{C7}\u{FA}"
            let fooArtist = "\u{E0}\u{2021}\u{FB}?\u{BE}\u{FD}"
            expectEqual(PlayerTitleSplit.windows1252Shown(latin1(extTitle)), fooTitle,
                        "开着的文件: Latin-1 乱码换成 Windows-1252 的样子,没定义的 0x90 是「?」")
            expectEqual(PlayerTitleSplit.windows1252Shown(latin1(extB)), "?@?\u{20AC}??\u{153}y",
                        "开着的文件: 0x81 是「?」,0x80 是欧元符号")
            expectEqual(PlayerTitleSplit.windows1252Shown("Beyonc\u{E9} \u{CC}\u{BD}"), "Beyonc\u{E9} \u{CC}\u{BD}",
                        "开着的文件: 0xA0 以上两种解法一样,不动")
            expectEqual(open(fooArtist, fooTitle, 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), true,
                        "开着的文件: foobar2000 按 Windows-1252 解的 GBK 扩展区对得上 AudioToolbox 的 Latin-1")
            expectEqual(open(fooArtist, "?@?\u{20AC}??\u{153}y", 40, gbkExtB, file: "LyrimuseGBKExtB.mp3"), true,
                        "开着的文件: 歌名全是没定义的字节也对得上")
            expectEqual(open(latin1(extArtist), latin1(extTitle), 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), true,
                        "开着的文件: 播放器也按 Latin-1 解,照旧对得上")
            expectEqual(open("鄧麗君", "鄧麗君測試曲", 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), true,
                        "开着的文件: 播放器自己解出中文,标签还原乱码后对得上")
            expectEqual(PlayerTitleSplit.identity(from: gbkExt).map { "\($0.artist)|\($0.title)" }, "鄧麗君|鄧麗君測試曲",
                        "开着的文件: 对上之后用的身份是还原过的中文")
            expectEqual(open(fooArtist, "?@?\u{20AC}??\u{153}y", 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), false,
                        "开着的文件: 同一个歌手的另一首对不上")
            expectEqual(open("\u{E6}R\u{E6}\u{201A}?\u{FD}", fooTitle, 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), false,
                        "开着的文件: 歌名一样、歌手按 Windows-1252 也对不上的不是这首")
            expectEqual(open("别人", "鄧麗君測試曲", 40, gbkExt, file: "LyrimuseGBKExtA.mp3"), false,
                        "开着的文件: 还原后歌名一样、歌手不同不是这首")
            expectEqual(open(fooArtist, fooTitle, 60, gbkExt, file: "LyrimuseGBKExtA.mp3"), false,
                        "开着的文件: 乱码对上了时长差太多照样不是")
            let named = O.fileNameIdentity(reportedArtist: "", reportedTitle: "01 - 方大同 - Love Song.mp3",
                                           fileName: "01 - 方大同 - Love Song.mp3", duration: 250)
            expectEqual(named.map { "\($0.artist)|\($0.title)|\($0.duration ?? 0)" }, "方大同|Love Song|250.0",
                        "文件名身份: 去掉扩展名和音轨号,按 ` - ` 拆")
            expectEqual(O.fileNameIdentity(reportedArtist: "报的歌手", reportedTitle: "A - B.flac", fileName: "A - B.flac",
                                           duration: nil).map { "\($0.artist)|\($0.title)" }, "报的歌手|B",
                        "文件名身份: 播放器报了歌手就用它的")
            expectEqual(O.fileNameIdentity(reportedArtist: "Name Artist", reportedTitle: "Name Song", fileName: file,
                                           duration: nil) == nil, true, "文件名身份: 不是把文件名报成歌名的(酷狗)不动")

            // 真走一遍按进程号找文件:本进程开着一个没写标签的 WAV,当成网易云 / 酷狗报的那一首。
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-openfile-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            func resolved(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
            func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
            func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
            func openWAV(_ name: String) -> (url: URL, handle: FileHandle?) {
                let url = dir.appendingPathComponent(name)
                var header = Data("RIFF".utf8)
                let samples = Data(count: 16000)
                let parts: [Data] = [le32(36 + UInt32(samples.count)), Data("WAVEfmt ".utf8), le32(16), le16(1), le16(1),
                                     le32(8000), le32(16000), le16(2), le16(16), Data("data".utf8), le32(UInt32(samples.count))]
                for part in parts { header.append(part) }
                try? (header + samples).write(to: url)
                return (url, try? FileHandle(forReadingFrom: url))
            }
            let (wav, handle) = openWAV("Open Artist - Open Song.wav")
            let (spotifyWAV, spotifyHandle) = openWAV("Spot Artist - Spot Song.wav")
            defer { try? handle?.close(); try? spotifyHandle?.close() }
            let kugou = PlaybackPlayer.kugou.bundleIdentifier, netease = PlaybackPlayer.netease.bundleIdentifier
            var snap = MediaControlSnapshot.forReplay(title: "Open Song", artist: "Open Artist", duration: 1, elapsedTime: 0,
                                                      playing: true, bundleIdentifier: kugou, anchorElapsedTime: 0)
            snap.processIdentifier = Int(getpid())
            let kept = O.applied(to: snap)
            expectEqual(kept?.title == "Open Song" && kept?.artist == "Open Artist", true, "开着的文件: 没写标签的酷狗报法原样留着")
            expectEqual(resolved(O.currentFilePath(bundleID: kugou, artist: "Open Artist", title: "Open Song")), resolved(wav.path),
                        "开着的文件: 找到的路径交给播放状态(local_file)")
            var neSnap = MediaControlSnapshot.forReplay(title: "Open Artist - Open Song.wav", artist: "", duration: 1,
                                                        elapsedTime: 0, playing: true, bundleIdentifier: netease,
                                                        anchorElapsedTime: 0)
            neSnap.processIdentifier = Int(getpid())
            let fixedNE = O.applied(to: neSnap)
            expectEqual(fixedNE.map { "\($0.artist ?? "")|\($0.title ?? "")" }, "Open Artist|Open Song",
                        "开着的文件: 网易云报的文件名换成拆好的歌手歌名")
            expectEqual(PlayerArtistFix.correctedTrackKey(bundle: netease, artist: "", title: "Open Artist - Open Song.wav",
                                                          state: nil), fixedNE?.identityKey,
                        "开着的文件: 封面载荷的身份跟换过的快照一致")
            expectEqual(resolved(O.currentFilePath(bundleID: netease, artist: "Open Artist", title: "Open Song")), resolved(wav.path),
                        "开着的文件: 换过身份后照样交出路径")
            let spotify = PlaybackPlayer.spotify.bundleIdentifier
            var spotifySnap = MediaControlSnapshot.forReplay(title: "Spot Song", artist: "Spot Artist", duration: 1,
                                                             elapsedTime: 0, playing: true, bundleIdentifier: spotify,
                                                             anchorElapsedTime: 0)
            spotifySnap.processIdentifier = Int(getpid())
            _ = O.applied(to: spotifySnap)
            expectEqual(resolved(O.currentFilePath(bundleID: spotify, artist: "Spot Artist", title: "Spot Song")),
                        resolved(spotifyWAV.path), "开着的文件: Spotify 放的本地文件路径也交出")
            expectEqual(O.currentFilePath(bundleID: PlaybackPlayer.kkbox.bundleIdentifier, artist: "Open Artist",
                                          title: "Open Song") == nil, true, "开着的文件: 别家不找")

            let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("LyrimuseCore/Local")
            func text(_ name: String) -> String {
                (try? String(contentsOfFile: local.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
            }
            let client = text("MediaControlClient.swift")
            expectEqual(sourceBytes(text("PlayerOpenFile.swift"),
                                    contain: "pid: snapshot.processIdentifier ?? PlayerProcess.pid(bundleID: bundleID)"),
                        true, "开着的文件 接线: 快照没带进程号(Spotify 走脚本)时按 bundle id 找主进程")
            expectEqual(sourceBytes(client, contain: "to: PlayerOpenFile.applied(to: PlayerTitleSplit.applied(to: PinePlayerInfo.adapted(PlayerSubtitles.adapted(raw))))))")
                            && sourceBytes(client, contain: "PlayerArtistFix.applied(to: identified, state: fixState)")
                        && sourceBytes(client, contain: "?? PlayerOpenFile.playingFilePath(bundleID: bundleID, rawArtist: rawArtist, rawTitle: rawTitle)"),
                        true, "开着的文件 接线: 快照公开出口换身份、封面按此刻开着的那个文件找")
            expectEqual(sourceBytes(text("LocalPlaybackSource.swift"),
                                    contain: "?? PlayerOpenFile.currentFilePath(bundleID: bundleID, artist: snapshot.artist ?? \"\","),
                        true, "开着的文件 接线: 路径写进播放状态(local_file)")
        }
        let mixed = Tags(title: "\u{B5}\u{BE}\u{CF}\u{E3}", artist: "周杰伦", album: "", duration: 223.5)
        expectEqual(PlayerTitleSplit.identity(from: mixed).map { "\($0.artist)|\($0.title)" }, "周杰伦|稻香",
                    "文件标签: 本来就是中文的标签不参与判断、原样留着")
        let soldOutID = PlayerTitleSplit.identity(from: soldOut)
        expectEqual(soldOutID?.album == "Diamonds" && soldOutID?.duration == 213.133 && soldOutID?.artist == "Hawk Nelson", true,
                    "文件标签: 专辑和精确时长一起换上")
        // 列进程打开的文件:自己打开一个临时文件,在自己的进程里列得出来。
        let probe = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-openfiles-\(ProcessInfo.processInfo.processIdentifier).mp3")
        FileManager.default.createFile(atPath: probe.path, contents: Data([0]))
        if let handle = try? FileHandle(forReadingFrom: probe) {
            expectEqual(ProcessOpenFiles.paths(pid: getpid()).contains { $0.hasSuffix(probe.lastPathComponent) }, true,
                        "列进程打开的文件: 自己开着的临时文件列得出来")
            try? handle.close()
        } else {
            expectEqual(true, false, "列进程打开的文件: 临时文件打不开")
        }
        try? FileManager.default.removeItem(at: probe)

        // 音量:窗口里取值正好 0~100 的那根滑块(均衡器 0~63,左右声道 −100~100)。
        let eq = PineVolume.Slider(min: 0, max: 63, value: 32), balance = PineVolume.Slider(min: -100, max: 100, value: 0)
        let level = PineVolume.Slider(min: 0, max: 100, value: 50)
        expectEqual(RV.volumeIndex([eq, eq, level, balance]), 2, "Reamp 音量: 认 0~100 那根")
        expectEqual(RV.volumeIndex([eq, balance]), nil, "Reamp 音量: 只有均衡器和左右声道认不出")
        expectEqual(RV.volumeIndex([level, level]), nil, "Reamp 音量: 两根 0~100 不猜")
        expectEqual([RV.percent(49.6), RV.percent(120), RV.percent(-3)], [50, 100, 0], "Reamp 音量: 四舍五入、越界夹住")
        let controller = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(controller, contain: "case .reamp:\n            return ReampVolume.read()")
                    && sourceBytes(controller, contain: "case .reamp:\n            return ReampVolume.set(v)"),
                    true, "Reamp 音量 接线: 读写都走滑块")

        // 随机 / 循环:菜单栏 Play 里两个独立开关,收成一个档位;按完勾要过一两秒才变,刚按过的以按下去的结果为准。
        expectEqual([R.mode(.init(shuffle: false, repeating: false)), R.mode(.init(shuffle: false, repeating: true)),
                     R.mode(.init(shuffle: true, repeating: false)), R.mode(.init(shuffle: true, repeating: true))],
                    [.list, .repeatAll, .shuffle, .shuffle], "Reamp 随机循环: 两个开关 → 档位,都开算随机")
        expectEqual(R.toggles(for: .repeatAll), .init(shuffle: false, repeating: true), "Reamp 随机循环: 开循环就关随机(两颗键互斥)")
        expectEqual(R.toggles(for: .shuffle), .init(shuffle: true, repeating: false), "Reamp 随机循环: 开随机就关循环")
        expectEqual(R.toggles(for: .repeatOne) == nil && !R.options.contains(.repeatOne), true, "Reamp 随机循环: 没有单曲循环")
        let t0 = Date(timeIntervalSince1970: 1_000)
        let stale = R.Toggles(shuffle: false, repeating: false), pressed = R.Toggles(shuffle: true, repeating: false)
        expectEqual(R.effective(read: stale, pending: (pressed, t0), now: t0.addingTimeInterval(0.4)), pressed,
                    "Reamp 随机循环: 刚按过,勾还是旧的 → 以按下去的结果为准")
        expectEqual(R.effective(read: stale, pending: (pressed, t0), now: t0.addingTimeInterval(R.pendingWindow + 0.1)), stale,
                    "Reamp 随机循环: 过了那一段就信勾")

        // 同目录的封面:跟歌曲同名的图片优先,其次 cover / folder / front / album / albumart,大小写不敏感。
        let entries = ["Sold Out.mp3", "folder.JPG", "Cover.png", "notes.txt", "Sold Out.jpg", "back.jpg"]
        expectEqual(PlayerTitleSplit.folderCoverName(audioFileName: "Sold Out.mp3", directoryEntries: entries), "Sold Out.jpg",
                    "同目录封面: 跟歌曲同名的图片优先")
        expectEqual(PlayerTitleSplit.folderCoverName(audioFileName: "Other.mp3", directoryEntries: entries), "Cover.png",
                    "同目录封面: 没有同名的按 cover、folder… 的顺序")
        expectEqual(PlayerTitleSplit.folderCoverName(audioFileName: "Other.mp3", directoryEntries: ["back.jpg", "scan01.jpg", "a.mp3"]), nil,
                    "同目录封面: 认不出是封面的图片不拿")

        // 文件里没嵌封面时系统那份是空的:改用引擎按歌手 + 歌名匹配到的那张,不整首显示占位音符。
        expectEqual(CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: reamp), true, "Reamp 封面: 没封面时用匹配到的那张")
        expectEqual(CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: PlaybackPlayer.kaset.bundleIdentifier), true,
                    "Reamp 封面: 从不报封面的 Kaset 照旧")
        expectEqual(CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: PlaybackPlayer.lxMusic.bundleIdentifier), true,
                    "洛雪封面: 系统那份清空后用匹配到的那张")
        expectEqual(CoverArtReplacementGate.systemNeverHasArtwork(bundleID: PlaybackPlayer.lxMusic.bundleIdentifier), false,
                    "洛雪封面: 系统那份有图就用系统那份")
        expectEqual(CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: PlaybackPlayer.appleMusic.bundleIdentifier), false,
                    "Reamp 封面: 别的播放器没封面照旧显示占位音符(决策 41)")
        expectEqual(CoverArtReplacementGate.systemNeverHasArtwork(bundleID: reamp), false, "Reamp 封面: 文件里嵌了封面就用系统那份")
        expectEqual(CoverArtReplacementGate.reason(width: 0, height: 0, lowResThreshold: 300,
                             systemNeverHasArtwork: CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: reamp)), .playerHasNoArtwork,
                    "Reamp 封面: 系统那份是空的 → 按「播放器没有封面」找替代")
        let coordinator = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/PlaybackCoordinator.swift"), encoding: .utf8)) ?? ""
        expectEqual(coordinator.contains("systemNeverHasArtwork: CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: bundleID)"),
                    true, "Reamp 封面: 高清替代的判据接的是 missingArtworkUsesMatchedCover")
    }

    // ---- macOS 自带的「播客」:没有本机文字稿的单集整个当没在放音乐(02 章决策 349),有的当有声内容显示文字稿(02 章决策 350) ----
    do {
        let podcasts = PlaybackPlayer.applePodcasts.bundleIdentifier
        let transcriptDir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-podtx-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: transcriptDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: transcriptDir); ApplePodcastTranscripts.useDirectory(nil) }
        ApplePodcastTranscripts.useDirectory(transcriptDir)
        func snap(_ title: String, artist: String, album: String, duration: Double?, playing: Bool, bundle: String,
                  mediaType: String?) -> MediaControlSnapshot {
            var s = MediaControlSnapshot.forReplay(title: title, artist: artist, album: album, duration: duration, elapsedTime: 42.4,
                                                   playing: playing, bundleIdentifier: bundle, anchorElapsedTime: 42.4)
            s.mediaType = mediaType
            return s
        }
        let episode = snap("卖酱香饼和当老师，哪个更有前途？", artist: "FM435190", album: "2026年7月8日", duration: 1219.2, playing: true,
                           bundle: podcasts, mediaType: "MRMediaRemoteMediaTypePodcast")
        let loading = snap("正在加载…", artist: "", album: "", duration: nil, playing: false, bundle: podcasts, mediaType: nil)
        let paused = snap("28. 对话行烟烟", artist: "热可可", album: "2026年8月26日", duration: 7381.5, playing: false,
                          bundle: podcasts, mediaType: "MRMediaRemoteMediaTypePodcast")
        expectEqual([MediaControlClient.applePodcastsContent(bundleID: podcasts, snapshot: episode),
                     MediaControlClient.applePodcastsContent(bundleID: podcasts, snapshot: loading),
                     MediaControlClient.applePodcastsContent(bundleID: podcasts, snapshot: paused)], [true, true, true],
                    "播客: 单集(在放、暂停)和换单集的「正在加载…」占位都不当歌")
        let musicPodcast = snap("某期节目", artist: "某节目", album: "2026年7月8日", duration: 1800, playing: true,
                                bundle: PlaybackPlayer.appleMusic.bundleIdentifier, mediaType: "MRMediaRemoteMediaTypePodcast")
        expectEqual([MediaControlClient.applePodcastsContent(bundleID: PlaybackPlayer.appleMusic.bundleIdentifier, snapshot: musicPodcast),
                     MediaControlClient.applePodcastsContent(bundleID: PlaybackPlayer.vlc.bundleIdentifier, snapshot: episode)],
                    [false, false], "播客: 只按「播客」的 bundle id 认,别家报播客媒体类型不在这里改判")
        let client = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private static func playerContentNotMusic(", in: client),
                              "|| applePodcastsContent(bundleID: bundleID, snapshot: snapshot)"), true,
                    "播客 接线: 走「不是音乐」那道闸(主路、焦点被占单问、暂停焦点顶替都经过它)")
        expectEqual(PlaybackPlayer.applePodcasts.needsAutomationPermission || PlaybackPlayer.applePodcasts.needsAccessibilityPermission, false,
                    "播客: 不要自动化、辅助功能权限(只读系统会话)")
        expectEqual(PlaybackPlayer.applePodcasts.fullDiskAccessUse, .readsTranscripts,
                    "播客: 完全磁盘访问只用来读文字稿缓存")

        // 回复文件:版本对、找到了、正文非空才算
        func reply(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        let good: [String: Any] = ["schema": ApplePodcastTranscripts.replySchema, "episode": "1000806361556", "found": true, "source": "urlcache", "lines": 2, "dur_ms": 900_000,
                                   "lrc": "[00:02.42]President Trump spoke.\n", "yrc": "[2420,2680](2420,480,0)President"]
        expectEqual(ApplePodcastTranscripts.decodeReply(reply(good)),
                    ApplePodcastTranscripts.Transcript(episode: "1000806361556", lrc: "[00:02.42]President Trump spoke.\n",
                                                       yrc: "[2420,2680](2420,480,0)President"), "播客文字稿: 解出回复")
        var wrongSchema = good; wrongSchema["schema"] = ApplePodcastTranscripts.replySchema - 1
        var spotifyReply = good; spotifyReply["original_ms"] = 762383; spotifyReply["end_ms"] = 761750
        let lengths = ApplePodcastTranscripts.decodeReply(reply(spotifyReply))
        expectEqual([lengths?.originalDuration, lengths?.end], [762.383, 761.75], "播客文字稿: Spotify 单集带上原长和文字稿末尾")
        var notFound = good; notFound["found"] = false; notFound["reason"] = "no-full-disk-access"
        var empty = good; empty["lrc"] = ""
        expectEqual([wrongSchema, notFound, empty].map { ApplePodcastTranscripts.decodeReply(reply($0)) == nil }, [true, true, true],
                    "播客文字稿: 版本不对、没找到、正文空都不算")
        expectEqual(ApplePodcastTranscripts.decodeReply(Data("garbage".utf8)) == nil, true, "播客文字稿: 坏文件不算")

        // 请求节奏:换集就发,同一集没找到隔 rerequestInterval 再发,找到了不再发
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let gap = ApplePodcastTranscripts.rerequestInterval
        expectEqual([ApplePodcastTranscripts.shouldRequest(episode: "2", found: false, playing: true, lastRequested: "1", lastAt: t0, now: t0),
                     ApplePodcastTranscripts.shouldRequest(episode: "1", found: false, playing: true, lastRequested: "1", lastAt: t0, now: t0 + gap - 1),
                     ApplePodcastTranscripts.shouldRequest(episode: "1", found: false, playing: true, lastRequested: "1", lastAt: t0, now: t0 + gap),
                     ApplePodcastTranscripts.shouldRequest(episode: "1", found: true, playing: true, lastRequested: "1", lastAt: t0, now: t0 + gap * 10),
                     ApplePodcastTranscripts.shouldRequest(episode: "2", found: false, playing: false, lastRequested: "1", lastAt: t0, now: t0),
                     ApplePodcastTranscripts.shouldRequest(episode: "1", found: false, playing: false, lastRequested: "1", lastAt: t0, now: t0 + gap * 10)],
                    [true, false, true, false, true, false], "播客文字稿: 请求节奏,暂停着只在换集时发一次")

        // 端到端(临时目录):先发请求、没回复为 nil;回复写好后拿到文字稿、revision 加一、按单集名 + 节目名给歌词
        let requestURL = transcriptDir.appendingPathComponent(ApplePodcastTranscripts.requestFileName)
        let replyURL = transcriptDir.appendingPathComponent(ApplePodcastTranscripts.replyFileName)
        expectEqual(ApplePodcastTranscripts.transcript(episode: 1000806361556, title: "Up First", artist: "NPR", playing: true, duration: 900, now: t0) == nil, true,
                    "播客文字稿: 还没回复为 nil")
        expectEqual((try? JSONSerialization.jsonObject(with: Data(contentsOf: requestURL))) as? [String: String],
                    ["episode": "1000806361556"], "播客文字稿: 按单集商店 id 发请求")
        expectEqual(ApplePodcastTranscripts.transcript(episode: nil, title: "Up First", artist: "NPR", playing: true, duration: 900, now: t0) == nil, true,
                    "播客文字稿: 没有单集 id 不请求、为 nil")
        try? reply(good).write(to: replyURL)
        let before = ApplePodcastTranscripts.revision
        expectEqual(ApplePodcastTranscripts.transcript(episode: 1000806361556, title: "Up First", artist: "NPR", playing: true, duration: 900, now: t0)?.episode,
                    "1000806361556", "播客文字稿: 回复到了就拿到")
        expectEqual(ApplePodcastTranscripts.revision, before + 1, "播客文字稿: 放行的一集换了 revision 加一")
        _ = ApplePodcastTranscripts.transcript(episode: 1000806361556, title: "Up First", artist: "NPR", playing: true, duration: 900, now: t0 + 1)
        expectEqual(ApplePodcastTranscripts.revision, before + 1, "播客文字稿: 同一集每拍再调 revision 不变")
        let lyrics = ApplePodcastTranscripts.lyrics(bundleID: podcasts, title: "Up First", artist: "NPR")
        expectEqual([lyrics?.lyrics, lyrics?.lyricsYRC, lyrics?.lyricsSource],
                    ["[00:02.42]President Trump spoke.\n", "[2420,2680](2420,480,0)President", TelemetryLyricSource.subtitles],
                    "播客文字稿: 歌词是文字稿、来源记字幕")
        expectEqual([ApplePodcastTranscripts.lyrics(bundleID: podcasts, title: "别的单集", artist: "NPR") == nil,
                     ApplePodcastTranscripts.lyrics(bundleID: PlaybackPlayer.appleMusic.bundleIdentifier, title: "Up First",
                                                    artist: "NPR") == nil], [true, true],
                    "播客文字稿: 只给放行的那一集、只给「播客」")
        expectEqual(ApplePodcastTranscripts.transcript(episode: 42, title: "Other", artist: "NPR", playing: true, duration: 900, now: t0 + 2) == nil, true,
                    "播客文字稿: 回复是别的单集时为 nil")
        expectEqual(ApplePodcastTranscripts.isWatchingReply, false, "播客文字稿: 请求的等待窗口早过了就不盯回复")
        // 暂停着不重发;用户点了「在 Spotify 中打开」之后,暂停着也再发一次
        func requestAgainAfter(_ secs: TimeInterval) -> Bool {
            try? FileManager.default.removeItem(at: requestURL)
            _ = ApplePodcastTranscripts.transcript(episode: 42, title: "Other", artist: "NPR", playing: false, duration: 900, now: t0 + secs)
            return FileManager.default.fileExists(atPath: requestURL.path)
        }
        let pausedRequest = requestAgainAfter(gap * 5)
        ApplePodcastTranscripts.requestAgain()
        expectEqual([pausedRequest, requestAgainAfter(gap * 5 + 1), requestAgainAfter(gap * 9)], [false, true, false],
                    "播客文字稿: 暂停着不重发请求,叫它再找时发一次")

        // 回复监视(02 章决策 351):发请求后引擎写来这一集就叫一次 sink 并停盯,先写来的别的单集不叫
        let watchDir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-podtx-watch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: watchDir); ApplePodcastTranscripts.setReplySink(nil) }
        ApplePodcastTranscripts.useDirectory(watchDir)
        let fired = DispatchSemaphore(value: 0)
        ApplePodcastTranscripts.setReplySink { fired.signal() }
        expectEqual(ApplePodcastTranscripts.transcript(episode: 777, title: "Up First", artist: "NPR", playing: true, duration: 900) == nil, true,
                    "播客文字稿 监视: 还没回复为 nil")
        expectEqual(ApplePodcastTranscripts.isWatchingReply, true, "播客文字稿 监视: 发了请求就开始盯")
        let watchReply = watchDir.appendingPathComponent(ApplePodcastTranscripts.replyFileName)
        var otherEpisode = good; otherEpisode["episode"] = "42"
        try? reply(otherEpisode).write(to: watchReply, options: .atomic)
        var requested = good; requested["episode"] = "777"
        try? reply(requested).write(to: watchReply, options: .atomic)
        expectEqual(fired.wait(timeout: .now() + 5) == .success, true, "播客文字稿 监视: 写来请求的那一集就叫 sink")
        expectEqual(fired.wait(timeout: .now()) == .timedOut, true, "播客文字稿 监视: 只叫一次,别的单集不叫")
        expectEqual(ApplePodcastTranscripts.isWatchingReply, false, "播客文字稿 监视: 等到了就停盯")
        expectEqual(ApplePodcastTranscripts.transcript(episode: 777, title: "Up First", artist: "NPR", playing: true, duration: 900)?.episode, "777",
                    "播客文字稿 监视: 补的那一拍读得到")

        // 接线:有文字稿放行(当有声内容),歌词重载先取它,有声内容判定、重载比对都认「播客」
        expectEqual(sourceHas(sourceBody("public static func applePodcastsContent(", in: client),
                              "ApplePodcastTranscripts.transcript(episode: applePodcastsEpisode(bundleID: bundleID, snapshot: snapshot)"),
                    true, "播客 接线: 按会话的单集 id 查文字稿")
        let local = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual([sourceHas(local, "?? ApplePodcastTranscripts.lyrics(bundleID: snapshot.bundleIdentifier, title: snapshot.title, artist: snapshot.artist)"),
                     sourceHas(sourceBody("private func refreshPlayerSubtitles(", in: local), "ApplePodcastTranscripts.revision"),
                     sourceHas(local, "PlaybackPlayer.weread.bundleIdentifier,\nPlaybackPlayer.applePodcasts.bundleIdentifier, BodianPlayerInfo.bundleID]")], [true, true, true],
                    "播客 接线: 歌词重载取文字稿、文字稿换了重载、当有声内容")
        expectEqual(sourceHas(local, "ApplePodcastTranscripts.setReplySink { [weak self] in\n            Task { @MainActor [weak self] in self?.poll() }\n        }"),
                    true, "播客 接线: 文字稿刚写好就补一拍轮询(02 章决策 351)")
    }

    // ---- 每个播放器一张决定表 ----
    //
    // 按播放器分派的代码大多写成"点名几家、其余走 default"(特殊行为只对实测过的播放器开,02 章决策 41),
    // 接一个新播放器时哪一处没跟上,既不报错、也不影响别家,只是它悄悄走了默认那条路。这张表把那些默认摊开:
    // 每个具体播放器一行,写明它走不走 AppleScript、简介面板给哪个平台的歌曲页、位置与锚点那几项修正开不开
    // (docs/features/16 第 3、6 节)。新加播放器时总数断言先红,逼着在这里补一行、逐项表态;表里写的跟代码
    // 对不上的,下面逐列报出来,报错里写着去哪改。每一列都问真实的函数,私有的 switch 和 App 那一侧的分支读源码。
    //
    // players.json 里有字段的(权限、artistArrivesLate 这一类)不进这张表:那份 JSON 本身就是它们的决定表。
    do {
        let table: [PlaybackPlayer: (songLink: PlatformLinks.Platform?, on: Set<On>)] = [
            .appleMusic: (.appleMusic, [.controlScript, .appleScriptSnapshot, .channelFallback, .extendedControls, .repeatOne,
                                        .favorite, .resume, .learnsAnchorLag, .spatialAudioOffset]),
            .qqMusic: (.qqMusic, [.extendedControls, .repeatOne, .favorite, .resume, .learnsAnchorLag, .arrivesWhole, .catalogMenuRows,
                                  .loopRestartAtPlayingSignal]),
            .netease: (.netease, [.favorite, .resume, .learnsAnchorLag, .pausedAnchorStartsOnPlay, .catalogMenuRows,
                                  .loopRestartAtPlayingSignal]),
            .kugou: (nil, [.favorite, .resume, .lateAnchorProbe, .resetAnchorCorrection, .stampsCaptureTime, .catalogMenuRows]),
            .kuwo: (.kuwo, [.extendedControls, .repeatOne, .favorite, .resume, .lateAnchorProbe, .learnsAnchorLag, .followsRepublishedAnchors,
                            .snapsToReportedPosition, .stampsCaptureTime, .systemNeverHasArtwork, .catalogMenuRows]),
            .bodian: (.kuwo, [.extendedControls, .repeatOne, .favorite, .resume, .snapsToReportedPosition, .arrivesWhole, .catalogMenuRows]),
            .soda: (.soda, [.favorite, .lateAnchorProbe, .snapsToReportedPosition, .stampsCaptureTime, .catalogMenuRows]),
            .kkbox: (.kkbox, [.gaplessLead, .lateAnchorProbe, .learnsAnchorLag, .followsRepublishedAnchors,
                              .snapsToReportedPosition, .stampsCaptureTime, .catalogMenuRows]),
            .spotify: (.spotify, [.controlScript, .appleScriptSnapshot, .channelFallback, .extendedControls, .resume,
                                  .gaplessLead, .learnsAnchorLag, .catalogMenuRows]),
            .amazonMusic: (.amazonMusic, [.extendedControls, .repeatOne, .favorite, .learnsAnchorLag, .snapsToReportedPosition,
                                          .arrivesWhole, .catalogMenuRows]),
            .kaset: (.youtubeMusic, [.controlScript, .appleScriptSnapshot, .channelFallback, .extendedControls, .repeatOne,
                                     .favorite, .learnsAnchorLag, .arrivesWhole, .adSharesTrackIdentity,
                                     .systemNeverHasArtwork, .catalogMenuRows]),
            .reamp: (nil, [.extendedControls, .lateAnchorProbe, .arrivesWhole]),
            .lxMusic: (nil, [.extendedControls, .favorite, .resume, .lateAnchorProbe]),
            .vox: (nil, [.controlScript, .appleScriptSnapshot, .channelFallback, .extendedControls, .repeatOne,
                         .learnsAnchorLag, .arrivesWhole]),
            .pinePlayer: (nil, [.extendedControls, .repeatOne, .resume, .snapsToReportedPosition, .arrivesWhole]),
            .foobar2000: (nil, [.extendedControls, .repeatOne, .resume, .learnsAnchorLag, .arrivesWhole]),
            .streetVoiceCN: (.streetVoice, [.gaplessLead, .lateAnchorProbe, .learnsAnchorLag, .catalogMenuRows]),
            .weread: (nil, []),
            .swinsian: (nil, [.extendedControls, .repeatOne, .resume, .snapsToReportedPosition, .arrivesWhole]),
            .plexamp: (nil, [.extendedControls, .repeatOne, .gaplessLead, .learnsAnchorLag, .arrivesWhole]),
            .mygoMusic: (nil, [.favorite, .lateAnchorProbe]),
            .audirvana: (nil, [.extendedControls, .repeatOne, .arrivesWhole]),
            .cog: (nil, [.extendedControls, .repeatOne, .resume, .snapsToReportedPosition, .arrivesWhole]),
            .seratoDJ: (nil, [.arrivesWhole]),
            .iina: (nil, [.extendedControls, .repeatOne, .resume, .snapsToReportedPosition, .arrivesWhole]),
            .vlc: (nil, [.extendedControls, .repeatOne, .resume, .snapsToReportedPosition, .arrivesWhole]),
            .spotube: (nil, [.lateAnchorProbe, .snapsToReportedPosition, .arrivesWhole]),
            .applePodcasts: (nil, [.learnsAnchorLag]),
            .ytmRs: (.youtubeMusic, [.extendedControls, .repeatOne, .favorite, .lateAnchorProbe, .learnsAnchorLag,
                                     .snapsToReportedPosition, .catalogMenuRows]),
            .anyListen: (nil, [.extendedControls, .repeatOne, .favorite, .resume, .lateAnchorProbe, .learnsAnchorLag, .holdsAnchorLagSeed,
                                .seedsLagOnLoopRestart, .lagScalesWithRate, .stampsCaptureTime, .arrivesWhole]),
            .pearDesktop: (.youtubeMusic, [.extendedControls, .repeatOne, .favorite, .resume, .lateAnchorProbe, .learnsAnchorLag,
                                           .holdsAnchorLagSeed, .stampsCaptureTime, .catalogMenuRows]),
        ]
        expectEqual(PlaybackPlayer.allCases.count, table.count + 1,
                    "决定表: 新增播放器要在这里补一行,逐项决定它走哪条路(+1 是 .auto)")
        expectEqual(LocalPlaybackSource.resumeReadingNeverLeads(bundleID: PlaybackPlayer.plexamp.bundleIdentifier), true,
                    "Plexamp: 恢复那一拍原样采信(暂停锚点偏小,按它封顶会把准的恢复锚点削掉)")
        expectEqual(LocalPlaybackSource.resumeReadingNeverLeads(bundleID: PlaybackPlayer.anyListen.bundleIdentifier), true,
                    "any-listen: 恢复那一拍原样采信(暂停中跳转不发锚点,按暂停位置封顶会慢掉跳过去的那一截)")
        expectEqual(LocalPlaybackSource.pollsFastWhilePaused(bundleID: PlaybackPlayer.anyListen.bundleIdentifier, pausedFor: 5), true,
                    "any-listen: 刚暂停按播放档轮询(恢复只有事件流一条即时信号,拔掉事件流时恢复晚 4~7 秒才认出)")
        /// 表里某一列开着的那几家,按名字排好。
        func players(_ column: On) -> [String] {
            table.filter { $0.value.on.contains(column) }.keys.map { "\($0)" }.sorted()
        }

        // 能直接问的:每个播放器逐列比。
        let anyURL = URL(string: "https://example.com/song")!
        let allLinks = PlatformLinks(appleMusic: anyURL, qqSong: anyURL, qqAlbum: anyURL, qqArtist: anyURL,
                                     neteaseSong: anyURL, spotifySong: anyURL, kkboxSong: anyURL, amazonSong: anyURL,
                                     youtubeMusicSong: anyURL, sodaSong: anyURL, kuwoSong: anyURL, streetVoiceSong: anyURL)
        let spatialCue = LRCParser.SpatialAudioCue(lyricOffsetMs: 1672, stereoDurationMs: 196373)
        for (player, row) in table.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let b = player.bundleIdentifier
            let tier = L.positionSourceTier(forBundleID: b)
            let asked: [On: Bool] = [
                .controlScript: C.controlRoute(exclusivelyAppleMusic: false, focusFallback: player,
                                               focusHeldElsewhere: true) != .withheld,
                .channelFallback: MediaControlClient.channelFallbackCandidates(selected: [player]) == [player],
                .extendedControls: C.supportsExtendedControls(player),
                .repeatOne: C.supportsRepeatOne(player),
                .favorite: C.supportsFavorite(player),
                .gaplessLead: L.carriesGaplessLead(tier: tier, bundleID: b),
                .lateAnchorProbe: L.shouldProbeLateAnchor(reported: 10, predicted: 11, tier: tier, bundleID: b),
                .learnsAnchorLag: L.learnsAnchorLag(bundleID: b),
                .holdsAnchorLagSeed: L.holdsAnchorLagSeed(bundleID: b),
                .seedsLagOnLoopRestart: L.seedsAnchorLagOnLoopRestart(bundleID: b),
                .lagScalesWithRate: L.anchorLagScalesWithRate(bundleID: b),
                .loopRestartAtPlayingSignal: L.startsLoopRestartAtPlayingSignal(bundleID: b),
                .followsRepublishedAnchors: L.followsRepublishedAnchors(bundleID: b),
                .snapsToReportedPosition: L.snapsToReportedPosition(bundleID: b),
                .resetAnchorCorrection: MediaControlClient.correctsFromResetAnchor(bundleID: b),
                .pausedAnchorStartsOnPlay: MediaControlClient.startsPausedAnchorOnPlay(bundleID: b),
                .stampsCaptureTime: MediaControlClient.stampsCaptureTime(bundleID: b),
                .arrivesWhole: TornTrackHold.arrivesWhole(bundle: b),
                .adSharesTrackIdentity: L.adSharesTrackIdentity(bundleID: b),
                .systemNeverHasArtwork: CoverArtReplacementGate.systemNeverHasArtwork(bundleID: b),
                .spatialAudioOffset: L.spatialAudioOffsetMs(cue: spatialCue, bundleID: b, playingDuration: 198.698,
                                                            isMusicVideo: false) != 0,
            ]
            for column in On.allCases {
                guard let value = asked[column] else { continue }
                expectEqual(value, row.on.contains(column), "决定表(\(player)): \(column.rawValue)")
            }
            expectEqual(allLinks.songLink(forPlayerBundleID: b)?.platform, row.songLink,
                        "决定表(\(player)): 简介面板「网页」那行给哪个平台的歌曲页(PlatformLinks.songLink)")
        }

        // 私有的 switch,以及 App 那一侧的分支(自测进程编不进 App target):读源码,看点名的是不是表里那几家。
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            guard let text = try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8)
            else { return "" }
            return strippingCommentLines(text)
        }
        /// `signature` 起到与它之后第一个 `{` 配对的 `}` 为止;找不到返回空串。
        /// 一段代码里点到的播放器(`.appleMusic`、`PlaybackPlayer.appleMusic.bundleIdentifier` 都算),按名字排好。
        func named(_ text: String) -> [String] {
            PlaybackPlayer.allCases.map { "\($0)" }
                .filter { text.range(of: #"\.\#($0)\b"#, options: .regularExpression) != nil }.sorted()
        }
        /// 只看 `case` 标签里点到的:`if player != .kaset` 那种是把它排除在外,不算分派到它。
        func caseLabels(_ text: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: #"^\s*case\s+(.+?):"#, options: [.anchorsMatchLines])
            else { return [] }
            let ns = text as NSString
            return named(re.matches(in: text, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range(at: 1)) }.joined(separator: "\n"))
        }
        let client = code("LyrimuseCore/Local/MediaControlClient.swift")
        let controller = code("LyrimuseCore/Local/MusicPlaybackController.swift")
        let idle = code("lyrimuse/UI/IdlePlaybackActions.swift")
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        let switches: [(name: String, body: String, column: On)] = [
            ("snapshotAfterFocusLost",
             sourceBody("private static func snapshotAfterFocusLost() -> MediaControlSnapshot? {", in: client), .appleScriptSnapshot),
            ("adaptedSnapshot", sourceBody("private static func adaptedSnapshot(", in: client), .appleScriptSnapshot),
            ("extendedControlsState", sourceBody("public static func extendedControlsState(", in: controller), .extendedControls),
            ("playbackMode(for:)",
             sourceBody("public static func playbackMode(for player: PlaybackPlayer) -> PlaybackModeState? {", in: controller),
             .extendedControls),
            ("setPlaybackMode(_:for:)",
             sourceBody("public static func setPlaybackMode(_ mode: MusicPlaybackMode, for player: PlaybackPlayer) -> Bool {",
                  in: controller), .extendedControls),
            ("soundVolume(for:)", sourceBody("public static func soundVolume(for player: PlaybackPlayer) -> Int? {", in: controller),
             .extendedControls),
            ("setSoundVolume(_:for:)",
             sourceBody("public static func setSoundVolume(_ value: Int, for player: PlaybackPlayer) -> Bool {", in: controller),
             .extendedControls),
            ("favoritedState(for:)", sourceBody("public static func favoritedState(for player: PlaybackPlayer) -> Bool? {", in: controller),
             .favorite),
            ("setFavorited(_:for:)",
             sourceBody("public static func setFavorited(_ value: Bool, for player: PlaybackPlayer, shown: PlaybackStateFile.Tags? = nil) -> FavoriteWriteResult {", in: controller), .favorite),
            ("IdlePlaybackActions.resume", sourceBody("static func resume(player: PlaybackPlayer) {", in: idle), .resume),
        ]
        expectEqual(switches.filter { $0.body.isEmpty }.map(\.name), [],
                    "决定表(源码): 这几个函数都找得到(找不到 = 签名改了,跟着改这里的签名串)")
        for s in switches {
            expectEqual(caseLabels(s.body), players(s.column),
                        "决定表(源码): \(s.name) 的 switch 点名的就是表里「\(s.column.rawValue)」那几家")
        }
        // 换歌走的合并回读跟单读音量同口径:soundVolume(for:) 读得出音量的那几家,extendedControlsState 那一支不能写死
        // `volume: nil`,不然每次换歌刷新都把音量胶囊清掉。
        func caseBlocks(_ body: String) -> [String: String] {
            guard let re = try? NSRegularExpression(pattern: #"^\s*(?:case\s+\.(\w+)|default)\s*:"#, options: [.anchorsMatchLines])
            else { return [:] }
            let ns = body as NSString
            let hits = re.matches(in: body, range: NSRange(location: 0, length: ns.length))
            var out: [String: String] = [:]
            for (i, m) in hits.enumerated() where m.range(at: 1).location != NSNotFound {
                let name = ns.substring(with: m.range(at: 1))
                let end = i + 1 < hits.count ? hits[i + 1].range.location : ns.length
                if out[name] == nil {
                    out[name] = ns.substring(with: NSRange(location: m.range.upperBound, length: end - m.range.upperBound))
                }
            }
            return out
        }
        let volumeReads = caseBlocks(sourceBody("public static func soundVolume(for player: PlaybackPlayer) -> Int? {", in: controller))
            .filter { _, block in
                block.split(separator: "\n").map { $0.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } != ["return nil"]
            }.keys.sorted()
        let merged = caseBlocks(sourceBody("public static func extendedControlsState(", in: controller))
        expectEqual(volumeReads.contains("pinePlayer") && volumeReads.contains("reamp") && volumeReads.contains("appleMusic"), true,
                    "决定表(源码): soundVolume(for:) 读得出音量的几家解析得出来")
        expectEqual(volumeReads.filter { merged[$0] == nil || merged[$0]!.contains("volume: nil") }, [],
                    "决定表(源码): soundVolume(for:) 读得出音量的,extendedControlsState 那一支也读音量")
        // 通道坏了那条的 default 分支直接问 Spotify,case 里没有它,所以连 default 问的那一家一起算。
        let broken = sourceBody("private static func snapshotWhileChannelBroken(players: Set<PlaybackPlayer>) -> MediaControlSnapshot? {",
                          in: client)
        let defaultFetch = broken.range(of: #"default:\s*snapshot = fetch\w+Snapshot\(\)"#, options: .regularExpression)
            .map { broken[$0].lowercased() } ?? ""
        let defaultPlayer = PlaybackPlayer.allCases.map { "\($0)" }
            .filter { defaultFetch.contains("fetch\($0.lowercased())snapshot") }
        expectEqual((caseLabels(broken) + defaultPlayer).sorted(), players(.channelFallback),
                    "决定表(源码): snapshotWhileChannelBroken 的 switch(连同 default 问的那一家)就是表里「\(On.channelFallback.rawValue)」那几家")
        expectEqual(named(sourceBody("static func canResume(_ player: PlaybackPlayer) -> Bool {", in: idle)), players(.resume),
                    "决定表(源码): IdlePlaybackActions.canResume 点名的就是表里「\(On.resume.rawValue)」那几家")
        for path in ["lyrimuse/UI/LyricsWindowView.swift", "lyrimuse/UI/IdleStandbyView.swift", "lyrimuse/UI/MiniIdleStandby.swift",
                     "lyrimuse/UI/NotchLyricsView.swift", "lyrimuse/MenuBar/MenuBarPanel.swift"] {
            let text = path.hasSuffix("/NotchLyricsView.swift") ? notchCardSource { code("lyrimuse/UI/" + $0) } : code(path)
            expectEqual(text.contains("IdlePlaybackActions.canResume(") && !text.contains("player == .appleMusic || player == .spotify"),
                        true, "决定表(源码): \(path) 的「继续播放」按 IdlePlaybackActions.canResume 给,不自己点名播放器")
        }
        expectEqual(named(sourceBody("var platformRows: [PlatformRow] {", in: code("lyrimuse/UI/LyricsMoreMenuModel.swift"))),
                    players(.catalogMenuRows),
                    "决定表(源码): LyricsMoreMenuModel.platformRows 点名的就是表里「\(On.catalogMenuRows.rawValue)」那几家")
    }

    // ---- 播放器多选:Set<PlaybackPlayer>.soleExplicitPlayer ----
    //
    // 这是"排除自动识别之后,选中集合里能不能唯一确定一个具体播放器"的判据——
    // PlaybackPlayerPreference.soleExplicitPlayer(读共享文件)、SettingsView 的
    // companionCard("打开 Lyrimuse 时启动 X")、LyricsWindowView 的 idlePlayer、
    // AppDelegate 的"打开 Lyrimuse 时唤起播放器"都靠它决定"有没有一个唯一答案可以显示/
    // 动作"。只测这份不碰磁盘的纯逻辑,不测 PlaybackPlayerPreference.selected 本身
    // (那个读的是真实共享文件,写测试数据进去会干扰这台机器上真的在跑的引擎/App)。
    do {
        expectEqual(Set<PlaybackPlayer>([.auto]).soleExplicitPlayer, nil,
                    "多选.soleExplicitPlayer: 纯自动识别没有唯一具体播放器")
        expectEqual(Set<PlaybackPlayer>([.appleMusic]).soleExplicitPlayer, .appleMusic,
                    "多选.soleExplicitPlayer: 单选一个具体播放器,原样返回")
        expectEqual(Set<PlaybackPlayer>([.appleMusic, .auto]).soleExplicitPlayer, .appleMusic,
                    "多选.soleExplicitPlayer: 具体播放器+自动识别一起选,排除 auto 后仍唯一")
        expectEqual(Set<PlaybackPlayer>([.appleMusic, .qqMusic]).soleExplicitPlayer, nil,
                    "多选.soleExplicitPlayer: 选了两个具体播放器,没有唯一答案")
        expectEqual(Set<PlaybackPlayer>([.appleMusic, .qqMusic, .auto]).soleExplicitPlayer, nil,
                    "多选.soleExplicitPlayer: 两个具体播放器+auto,排除 auto 后仍不唯一")
        expectEqual(Set<PlaybackPlayer>([]).soleExplicitPlayer, nil,
                    "多选.soleExplicitPlayer: 空集不该崩、也没有唯一答案(理论不该发生,但函数要安全)")
    }

    // ---- 「自动化」权限要向哪几个播放器要----
    //
    // `Set<PlaybackPlayer>.playersNeedingAutomation` —— 设置页那张卡列哪几行、引导页那一步
    // 列哪几行、体检清单核哪几项,全靠它。两条判据合起来:哪些播放器**本身**要这份权限
    // (生成字段 `needsAutomationPermission`,源头 shared/players.json),以及含 auto 时按
    // 超集算 —— `adaptedSnapshot` 的分派**只看 bundle id、完全不看 features.players**,
    // 而 players 的默认值恰恰是 [.auto]。
    //
    // 漏掉 auto 那一条正是设置页那张卡藏过一阵子的原因:默认配置的人在引导里被问过这份权限、
    // 回设置里却找不到入口,更新/重签名导致 TCC 授权失效之后就再也没有地方能重新授权。
    do {
        expectEqual(PlaybackPlayerSet([.auto]).playersNeedingAutomation, [.appleMusic, .spotify, .kaset, .vox, .swinsian, .audirvana, .vlc],
                    "自动化权限判据: 纯 auto(默认值)按超集算,七家都要")
        expectEqual(PlaybackPlayerSet([.appleMusic]).playersNeedingAutomation, [.appleMusic],
                    "自动化权限判据: 只勾 Apple Music,只要它那一份")
        expectEqual(PlaybackPlayerSet([.spotify]).playersNeedingAutomation, [.spotify],
                    "自动化权限判据: 只勾 Spotify 也要一份 —— 它的曲目与位置同样走 AppleScript")
        expectEqual(PlaybackPlayerSet([.appleMusic, .qqMusic]).playersNeedingAutomation, [.appleMusic],
                    "自动化权限判据: 多选里只挑出真正需要的那几家,别把 QQ 音乐也列上")
        expectEqual(PlaybackPlayerSet([.appleMusic, .spotify]).playersNeedingAutomation, [.appleMusic, .spotify],
                    "自动化权限判据: 两家都勾就两行")
        expectEqual(PlaybackPlayerSet([.qqMusic, .auto]).playersNeedingAutomation, [.appleMusic, .spotify, .kaset, .vox, .swinsian, .audirvana, .vlc],
                    "自动化权限判据: 含 auto 就是超集,跟同时勾了谁无关")
        // 顺序固定(allCases),两个界面按同一个顺序排,别让卡片里的行随集合迭代顺序跳。
        expectEqual(PlaybackPlayerSet([.spotify, .appleMusic]).playersNeedingAutomation, [.appleMusic, .spotify],
                    "自动化权限判据: 顺序固定,不随 Set 的迭代顺序变")
        // 反例才是这条判据的边界:一个 AppleScript 播放器都碰不到的配置不该看到这张卡。
        expectEqual(PlaybackPlayerSet([.qqMusic]).playersNeedingAutomation, [],
                    "自动化权限判据: 只勾 QQ 音乐 —— 那条路一次都走不到,别拿无关权限烦人")
        expectEqual(PlaybackPlayerSet([.qqMusic, .netease, .kugou, .soda]).playersNeedingAutomation, [],
                    "自动化权限判据: 多选但全是没有 AppleScript 字典的,同样不显示")
        expectEqual(PlaybackPlayerSet([]).playersNeedingAutomation, [],
                    "自动化权限判据: 空集不该崩(理论不该发生,但函数要安全)")
        expectEqual(PlaybackPlayerSet([.qqMusic]).needsAnyAutomation, false, "自动化权限判据: 空列表 → 卡片不出现")
        expectEqual(PlaybackPlayerSet([.auto]).needsAnyAutomation, true, "自动化权限判据: 非空 → 卡片出现")
        // 每家该不该要这份权限,来自生成表,不是手抄 —— 新接一个有 AppleScript 字典的播放器时,
        // 改 shared/players.json 就够,两个界面自动跟上。
        expectEqual(PlaybackPlayer.allCases.filter(\.needsAutomationPermission),
                    [.appleMusic, .spotify, .kaset, .vox, .swinsian, .audirvana, .vlc],
                    "自动化权限判据: 需要权限的就这七家(改 shared/players.json 的 needsAutomationPermission)")
        expectEqual(PlaybackPlayer.auto.needsAutomationPermission, false,
                    "自动化权限判据: auto 自己不是一个 App,不对应任何权限目标")
        // 跟 isExclusivelyAppleMusic **不是**一回事 —— 混用会让多选/auto 下的播放控制
        // 武断地直接打给 Music.app,绕开 media-control 的焦点仲裁。钉一条免得后人合并。
        expectEqual(PlaybackPlayerSet([.appleMusic, .qqMusic]).needsAnyAutomation
                        != (Set<PlaybackPlayer>([.appleMusic, .qqMusic]) == [.appleMusic]),
                    true,
                    "自动化权限判据: 跟「排他只有 Apple Music」是两个判据,不能互相替代")
    }

    // ---- 「完全磁盘访问权限」该替哪几家要 ----
    //
    // `Set<PlaybackPlayer>.playersNeedingFullDiskAccess` 决定设置页那张卡、引导页那一步、体检清单
    // 那一项出不出现。每家要不要来自生成字段(shared/players.json,引擎侧
    // TestPlayersNeedFullDiskAccessMatchesClientPaths 按真实路径对账),含 auto 时按超集算。
    do {
        expectEqual(PlaybackPlayer.allCases.filter(\.needsFullDiskAccess), [.qqMusic, .netease, .kugou, .kuwo, .soda, .streetVoiceCN, .vox, .cog, .applePodcasts],
                    "完全磁盘访问判据: 客户端文件在私有容器里的就这九家(汽水、酷我是沙盒版,街声是歌曲缓存库,VOX、Cog 是播放列表库,「播客」是文字稿缓存)")
        expectEqual(PlaybackPlayerSet([.auto]).playersNeedingFullDiskAccess, [.qqMusic, .netease, .kugou, .kuwo, .soda, .streetVoiceCN, .vox, .cog],
                    "完全磁盘访问判据: 纯 auto 按超集算,「播客」(只读文字稿、系统自带)不算进超集")
        expectEqual([PlaybackPlayerSet([.auto, .applePodcasts]).playersNeedingFullDiskAccess.contains(.applePodcasts),
                     PlaybackPlayerSet([.applePodcasts]).playersNeedingFullDiskAccess == [.applePodcasts]], [true, true],
                    "完全磁盘访问判据: 明确勾了「播客」才替它要")
        expectEqual(PlaybackPlayer.allCases.compactMap(\.fullDiskAccessUse), [.readsLyricsAndQueue, .readsLyricsAndQueue, .readsLyricsAndQueue, .readsLyricsQueueFavoritesAndCovers, .readsQueue, .readsSongCache, .readsQueue, .readsQueue, .readsTranscripts],
                    "完全磁盘访问判据: QQ / 网易云 / 酷狗读歌词缓存和队列,酷我另读喜欢列表和封面,汽水、VOX、Cog 只读队列,街声只读歌曲缓存,「播客」只读文字稿,授权说明和体检提示按这个分开写")
        expectEqual(PlaybackPlayerSet([.kugou, .spotify]).playersNeedingFullDiskAccess, [.kugou],
                    "完全磁盘访问判据: 多选里只挑出要授权的那几家")
        expectEqual(PlaybackPlayerSet([.spotify, .soda, .appleMusic]).playersNeedingFullDiskAccess, [.soda],
                    "完全磁盘访问判据: Spotify / Apple Music 的文件不在私有容器里,不出现;汽水在")
        // 状态文件里的来源名(localCacheSource)要跟引擎 localCacheClientPaths 的键一致 —— 对不上的话结论永远是「还没确认」。
        expectEqual(PlaybackPlayer.allCases.filter(\.needsFullDiskAccess).map(\.localCacheSource),
                    ["qq", "netease", "kugou", "kuwo", "soda", "streetvoice_cn", "vox", "cog", "apple_podcasts"],
                    "完全磁盘访问判据: 要授权的每家都有引擎状态文件里的来源名(有自家歌词源的就是它,街声、VOX、Cog、「播客」是各自的 id)")
    }

    // `Set<PlaybackPlayer>.playersNeedingAccessibility` 决定设置页那张卡、引导页那一行、体检清单那一项
    // 出不出现。每家要不要来自生成字段(shared/players.json),含 auto 时按超集算。
    do {
        expectEqual(PlaybackPlayer.allCases.filter(\.needsAccessibilityPermission),
                    [.qqMusic, .netease, .kugou, .kuwo, .bodian, .soda, .amazonMusic, .reamp, .pinePlayer, .foobar2000, .mygoMusic, .audirvana, .cog, .iina,
                     .anyListen],
                    "辅助功能判据: 读界面的 Amazon Music / Pine Player / Cog / IINA、按菜单控制的 QQ 音乐/网易云/酷狗/酷我/Reamp、按播放条控制的汽水、波点、Audirvana 和 any-listen(改 shared/players.json 的 needsAccessibilityPermission)")
        expectEqual(PlaybackPlayer.allCases.compactMap(\.accessibilityUse),
                    [.switchesPlayMode, .controlsPlayback, .controlsPlayback, .switchesModeAndTransport, .pressesPlayBar, .controlsPlayback, .calibratesProgress, .pressesPlayMode,
                     .refinesProgress, .pressesPlayMode, .controlsTransport, .adjustsModeAndVolume, .calibratesAndPressesPlayMode, .calibratesAndPressesRepeat,
                     .pressesPlayBar],
                    "辅助功能判据: QQ 音乐是切模式、网易云/酷狗/汽水是喜欢加失焦播放、波点和 any-listen 是按播放条上的播放顺序、收藏和失焦播放键、Amazon Music 是读进度加随机循环、Reamp 只有随机循环、Pine Player 是读进度条补位置加失焦播放、Cog 是读滑块校准加随机循环和失焦播放、IINA 是读滑块校准开播位置加循环和失焦播放,授权说明和体检提示按这个分开写")
        expectEqual(PlaybackMenuControl.players.filter { !$0.needsAccessibilityPermission }, [],
                    "辅助功能判据: 失焦时按界面控制播放的每一家都要摆出辅助功能那一行(不然没授权时按播放键会跳到一页没有授权入口的设置)")
        expectEqual(PlaybackPlayerSet([.anyListen]).playersNeedingAccessibility, [.anyListen], "any-listen: 单选也显示 AX 授权入口(收藏、播放顺序、失焦播放控制要它)")
        expectEqual(PlaybackPlayer.allCases.compactMap(\.automationUse),
                    [.refinesProgress, .refinesProgress, .readsTrack, .readsTrack, .refinesProgress, .readsTrack, .controlsPlayback],
                    "自动化判据: Apple Music、Spotify、Swinsian 只让进度更准,Kaset、VOX、Audirvana 的曲目整份靠它,VLC 只管控制和音量,引导页和设置页的说明按这个分开写")
        expectEqual(PlaybackPlayerSet([.auto]).playersNeedingAccessibility, [.qqMusic, .netease, .kugou, .kuwo, .bodian, .soda, .amazonMusic, .reamp, .pinePlayer, .foobar2000, .mygoMusic, .audirvana, .cog, .iina, .anyListen],
                    "辅助功能判据: 纯 auto 按超集算")
        expectEqual(PlaybackPlayerSet([.kugou]).playersNeedingAccessibility, [.kugou], "酷狗单选也显示 AX 授权入口(喜欢键、失焦播放控制要它)")
        expectEqual(PlaybackPlayerSet([.netease]).playersNeedingAccessibility, [.netease], "网易云单选也显示 AX 授权入口")
        expectEqual(PlaybackPlayer.netease.accessibilityUse, .controlsPlayback, "网易云授权用途不承诺模式或进度")
        expectEqual(PlaybackPlayerSet([.mygoMusic]).playersNeedingAccessibility, [.mygoMusic], "MyGo: 单选显示 AX 授权入口")
        expectEqual(PlaybackPlayer.mygoMusic.accessibilityUse, .controlsTransport, "MyGo: 权限用途只承诺失焦三项控制")
        expectEqual(PlaybackPlayer.kuwo.accessibilityUse, .switchesModeAndTransport, "酷我: 权限用途是窗口上的模式键、收藏菜单加失焦三项控制(没有音量)")
        expectEqual(PlaybackPlayer.bodian.accessibilityUse, .pressesPlayBar, "波点: 权限用途是播放条上的模式键、收藏键加失焦三项控制(没有音量)")
        expectEqual(PlaybackPlayer.soda.accessibilityUse, .controlsPlayback, "汽水授权用途: 喜欢加失焦时按播放条控制播放")
        expectEqual(PlaybackPlayerSet([.amazonMusic, .spotify]).playersNeedingAccessibility, [.amazonMusic],
                    "辅助功能判据: 多选里只挑出要授权的那一家")
        expectEqual(PlaybackPlayerSet([.appleMusic, .spotify, .kkbox]).playersNeedingAccessibility, [],
                    "辅助功能判据: 没勾任何需要辅助功能的播放器时不出现")
    }

    // 说明文字里的播放器名单、开关摘要按界面语言拼(`L10n.list`):`ListFormatter.localizedString(byJoining:)` 按系统语言拼,
    // 界面是英文、系统是中文时拼成「A、B和C」。几条警告之间的分隔符同样走本地化。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        var offenders: [String] = []
        var scanned = 0
        if let walker = FileManager.default.enumerator(atPath: root.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
                scanned += 1
                guard sourceBytes(text, contain: "ListFormatter.localizedString(byJoining:") else { continue }
                let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                if code.contains(where: { sourceBytes($0, contain: "ListFormatter.localizedString(byJoining:") }) { offenders.append(rel) }
            }
        }
        expectEqual(scanned > 0 && offenders.isEmpty, true,
                    "列表拼接(契约): 不用按系统语言拼的 ListFormatter.localizedString(扫了 \(scanned) 个文件,违规: \(offenders))")
        let l10n = (try? String(contentsOfFile: root.appendingPathComponent("L10n.swift").path, encoding: .utf8)) ?? ""
        expectEqual(l10n.contains("static func list(_ items: [String]) -> String {") && l10n.contains("formatter.locale = locale"), true,
                    "列表拼接(契约): L10n.list 按界面语言拼")
        let health = (try? String(contentsOfFile: root.appendingPathComponent("Settings/PlayerHealthMonitor.swift").path,
                                  encoding: .utf8)) ?? ""
        expectEqual(health.contains("joined(separator: L10n.t(\"；\"))") && !health.contains("joined(separator: \"；\")"), true,
                    "列表拼接(契约): 健康提示里几条警告之间的分隔符走本地化")
    }

    // QQ 音乐的随机 / 循环:菜单栏「播放模式」三项按标题认档位、看勾读当前档(QQMusicMenuControl),循环键两态。
    do {
        expectEqual(Q.mode(forTitle: "顺序播放"), Mode.list, "QQ 播放模式: 顺序播放 = 列表")
        expectEqual(Q.mode(forTitle: "隨機播放"), Mode.shuffle, "QQ 播放模式: 繁体界面也认")
        expectEqual(Q.mode(forTitle: "单曲循环"), Mode.repeatOne, "QQ 播放模式: 单曲循环")
        expectEqual(Q.mode(forTitle: "列表循环"), nil, "QQ 播放模式: 没有列表循环")
        expectEqual(Q.markedMode([("随机播放", "✓"), ("单曲循环", nil), ("顺序播放", "")]), Mode.shuffle,
                    "QQ 播放模式: 打勾的那项是当前档")
        expectEqual(Q.markedMode([("随机播放", nil), ("单曲循环", nil), ("顺序播放", nil)]), nil,
                    "QQ 播放模式: 都没勾读不出来")
        expectEqual(Q.markedMode([("打开/关闭歌词", "✓"), ("随机播放", nil)]), nil,
                    "QQ 播放模式: 认不出两项就不是「播放模式」那个子菜单")
        expectEqual(Q.options(forTitles: ["单曲循环", "随机播放", "顺序播放"]), [.shuffle, .repeatOne],
                    "QQ 播放模式: 放歌单时能切随机和单曲循环,没有列表循环")
        expectEqual(Q.options(forTitles: ["單曲循環", "順序播放"]), [.repeatOne],
                    "QQ 播放模式: 放推荐电台时菜单里没有随机那一项,随机键收起")
        expectEqual(Q.markedMode([("单曲循环", nil), ("顺序播放", "✓")]), Mode.list,
                    "QQ 播放模式: 只剩两项时当前档照样读得出")
        expectEqual([Q.favorited(forTitle: "取消喜欢"), Q.favorited(forTitle: "喜歡歌曲"), Q.favorited(forTitle: "播放模式")],
                    [true, false, nil], "QQ 喜欢: 菜单写「取消喜欢」= 喜欢了,繁体也认,别的项不算")
        // 网易云同一种表示(07 章决策 146):「控制」里那一项喜欢了写「取消喜欢」,没喜欢写「喜欢歌曲」。
        expectEqual([N.favorited(forTitle: "取消喜欢"), N.favorited(forTitle: "喜欢歌曲"), N.favorited(forTitle: "Dislike"),
                     N.favorited(forTitle: "Like"), N.favorited(forTitle: "随机播放"), N.favorited(forTitle: "下一个")],
                    [true, false, true, false, nil, nil],
                    "网易云喜欢: 简体「取消喜欢」/ 英文「Dislike」= 喜欢了(取自它的语言包),别的项不算")
        expectEqual(N.favorite.commandKey, "L", "网易云喜欢: 连同快捷键 ⌘L 一起认(英文标题是常见短词)")
        expectEqual(Q.favorite.commandKey, nil, "QQ 喜欢: 只看标题")
        // 换歌后菜单标题要过一会儿才换成新那首(网易云实测 0.16~0.27 秒):靠菜单标题的播放器写「喜欢」往后推(07 章决策 147)。
        expectEqual(PlaybackPlayer.allCases.filter(C.favoriteSettlesAfterTrackChange),
                    [.qqMusic, .netease, .kugou, .kuwo, .bodian, .soda, .amazonMusic, .mygoMusic, .anyListen].filter { PlaybackPlayer.allCases.contains($0) },
                    "读别处状态的喜欢: QQ 音乐、网易云、酷狗、酷我(cloud.db)、汽水、Amazon、MyGo、波点和 any-listen(本地库)")
        expectEqual(PlaybackPlayer.allCases.filter(C.hidesFavoriteWhenWriteIgnored),
                    [.qqMusic, .netease, .kugou, .kuwo, .soda, .amazonMusic, .pearDesktop, .mygoMusic, .anyListen, .ytmRs].filter { PlaybackPlayer.allCases.contains($0) },
                    "喜欢按了没生效藏心: 读别处状态的那几家加 Pear Desktop、ytm-rs(登出后接口照报没赞、赞不理);波点窗口露出来就又按得了,不藏")
        expectEqual(Set(PlaybackPlayer.allCases.filter(C.shortcutAwaitsFavoriteWrite)), [.pearDesktop, .bodian, .ytmRs],
                    "快捷键喜欢等写入结果再提示: 本机接口几毫秒就有结果的 Pear Desktop、ytm-rs,和窗口盖住时按不了的波点")
        // 汽水底部那颗心两张图标,带 show 的是正在显示的那张:第一张 = 喜欢了(07 章决策 151)。
        expectEqual([Soda.favorited(iconClasses: [["icon", "show"], ["icon"]]), Soda.favorited(iconClasses: [["icon"], ["icon", "show"]]),
                     Soda.favorited(iconClasses: [["icon", "show"], ["icon", "show"]]), Soda.favorited(iconClasses: [["icon"]])],
                    [true, false, nil, nil], "汽水喜欢: 第一张显示 = 喜欢了,认不出的不猜")
        // 汽水播放条中间那组键没有文字,按位置认:正好三颗、带 large 的只在中间(02 章决策 125)。
        let sodaKeys: [[String]] = [["button"], ["button", "large"], ["button"]]
        expectEqual([PlaybackMenuControl.Command.previousTrack, .playPause, .nextTrack].map { Soda.transportIndex($0, buttonClasses: sodaKeys) },
                    [0, 1, 2], "汽水播放键: 上一首、播放 / 暂停(large)、下一首")
        expectEqual([Soda.transportIndex(.playPause, buttonClasses: [["button"], ["button", "large"]]),
                     Soda.transportIndex(.playPause, buttonClasses: [["button", "large"], ["button"], ["button"]]),
                     Soda.transportIndex(.nextTrack, buttonClasses: [["button"], ["button", "large"], ["button"], ["button"]]),
                     Soda.transportIndex(.nextTrack, buttonClasses: [["button"], ["button", "large"], ["other"]]),
                     Soda.transportIndex(.playPause, buttonClasses: [["button"], ["button"], ["button"]])],
                    [nil, nil, nil, nil, nil], "汽水播放键: 数目、large 位置或类名对不上就不按")
        // 酷狗那一项标题不变,状态读播放条那颗心;按总时长文字认播放条,歌单列表各行的心不算(07 章决策 148)。
        expectEqual([KugouMenuControl.favorited(forHeartDescription: "取消收藏"), KugouMenuControl.favorited(forHeartDescription: "收藏"),
                     KugouMenuControl.favorited(forHeartDescription: "收藏10w+"), KugouMenuControl.favorited(forHeartDescription: "")],
                    [true, false, nil, nil], "酷狗喜欢: 心写「取消收藏」= 喜欢了,歌单的收藏数不算")
        expectEqual([KugouMenuControl.isPlayBarDuration(" / 03:04"), KugouMenuControl.isPlayBarDuration("/ 125:00"), KugouMenuControl.isPlayBarDuration("02:48"),
                     KugouMenuControl.isPlayBarDuration("Mistletoe - Justin Bieber")],
                    [true, true, false, false], "酷狗喜欢: 播放条按「 / 总时长」那段文字认")
        expectEqual(KugouMenuControl.favorite.commandKey, "L", "酷狗喜欢: 菜单那一项连同快捷键 ⌘L 一起认")
        expectEqual(KugouMenuControl.bundleID, PlaybackPlayer.kugou.bundleIdentifier, "酷狗喜欢: 认的是酷狗那个进程")
        amazonFavoriteChecks()
        treeWalkChecks()
        expectEqual(C.favoriteWriteDelay(for: .netease, sinceTrackChange: 0.2), C.favoriteSettleSeconds - 0.2,
                    "菜单标题喜欢: 刚换歌就点,等到标题换好")
        expectEqual([C.favoriteRereadSeconds(for: .netease), C.favoriteRereadSeconds(for: .appleMusic), C.favoriteRereadSeconds(for: .bodian)],
                    [[1], [], [1, 2, 3, 4, 6]], "读别处状态的喜欢: 换歌后补读一次,波点读不到时接着补读到 6 秒")
        expectEqual([C.favoriteRereadWaitsForWrite(.bodian, writing: true), C.favoriteRereadWaitsForWrite(.bodian, writing: false),
                     C.favoriteRereadWaitsForWrite(.netease, writing: true), C.favoriteRereadWaitsForWrite(.netease, writing: false),
                     C.favoriteRereadWaitsForWrite(.appleMusic, writing: true)],
                    [true, false, true, false, false], "喜欢回读: 读别处状态的写入没落定时不读,别家照旧")
        favoriteTrackChecks()
        expectEqual(C.favoriteWriteDelay(for: .netease, sinceTrackChange: 5), 0, "菜单标题喜欢: 换歌很久了不等")
        expectEqual(C.favoriteWriteDelay(for: .appleMusic, sinceTrackChange: 0), 0, "菜单标题喜欢: 有脚本接口的不等")
        expectEqual([C.adoptsFavoriteReadback(false, local: true, sinceLocalWrite: 3),
                     C.adoptsFavoriteReadback(false, local: true, sinceLocalWrite: C.favoriteReadbackLagSeconds),
                     C.adoptsFavoriteReadback(false, local: true, sinceLocalWrite: nil),
                     C.adoptsFavoriteReadback(true, local: true, sinceLocalWrite: nil),
                     C.adoptsFavoriteReadback(nil, local: true, sinceLocalWrite: nil),
                     C.adoptsFavoriteReadback(true, local: nil, sinceLocalWrite: nil)],
                    [false, true, true, false, false, true],
                    "快捷键喜欢: 刚写过这一首时不拿回读盖本地(getter 滞后),过了滞后期、没写过才认回读")
        expectEqual([C.shortcutFavoriteUnknown(readback: nil, local: nil), C.shortcutFavoriteUnknown(readback: false, local: nil),
                     C.shortcutFavoriteUnknown(readback: nil, local: true), C.shortcutFavoriteUnknown(readback: true, local: false)],
                    [true, false, false, false],
                    "快捷键喜欢: 回读和本地都读不到这一首的状态(没登录)才按不支持回报,有一边读得到照常切")
        expectEqual([C.reconcilesFavoriteAfterWrite(.appleMusic), C.reconcilesFavoriteAfterWrite(.netease),
                     C.reconcilesFavoriteAfterWrite(.kaset)], [true, false, false],
                    "喜欢对账: 只有 Apple Music 写完过了滞后期回读补写")
        expectEqual(N.bundleID, PlaybackPlayer.netease.bundleIdentifier, "网易云喜欢: 认的是网易云那个进程")
        // 按下「喜欢」之后等标题翻过来(约 1 秒才变;不等的话连点第二下读到旧标题,判成已经是这个状态不按)。
        var titleReads = 0
        expectEqual(MenuBarAX.waitFor(true, polls: 5, interval: 0) { titleReads += 1; return titleReads >= 3 }, true,
                    "QQ 喜欢: 读到翻过来的标题就算到")
        expectEqual(titleReads, 3, "QQ 喜欢: 读到就停,剩下几次不再读")
        expectEqual(MenuBarAX.waitFor(false, polls: 4, interval: 0) { true }, false, "QQ 喜欢: 一直没翻过来算没到(调用方回读)")
        expectEqual(MenuBarAX.waitFor(true, polls: 3, interval: 0) { nil }, false, "QQ 喜欢: 读不出标题不算到")
        expectEqual(Mode.list.nextRepeat(allowsRepeatOne: true, allowsRepeatAll: false), .repeatOne,
                    "循环键: 没有列表循环时关 → 单曲循环")
        expectEqual(Mode.shuffle.nextRepeat(allowsRepeatOne: true, allowsRepeatAll: false), .repeatOne,
                    "循环键: 没有列表循环时随机开着点循环 → 单曲循环")
        expectEqual(Mode.repeatOne.nextRepeat(allowsRepeatOne: true, allowsRepeatAll: false), .list,
                    "循环键: 单曲循环 → 关")
        expectEqual(Mode.list.nextRepeat(allowsRepeatOne: false), .repeatAll, "循环键: 有列表循环的照旧先到列表循环")
        expectEqual(MusicPlaybackController.PlaybackModeOptions([.shuffle]).canRepeat, false,
                    "循环键: 只能切随机时没有循环键")
    }

    // YouTube Music 网页版的循环键、点赞、音量:读写它页面上的 repeat-mode / like-status / 音量条(YouTubeMusicWebControls)。
    do {
        expectEqual([Y.mode(fromAttribute: "NONE"), Y.mode(fromAttribute: "ALL"), Y.mode(fromAttribute: "one")],
                    [Mode.list, .repeatAll, .repeatOne], "网页版: repeat-mode 三个值对上三档(大小写不论)")
        expectEqual([Y.liked(fromStatus: "LIKE"), Y.liked(fromStatus: "DISLIKE"), Y.liked(fromStatus: "INDIFFERENT"), Y.liked(fromStatus: "")],
                    [true, false, false, nil], "网页版: 赞了才算喜欢,踩过算没赞")
        expectEqual(Y.parseRead("STATE:ALL|LIKE|37.6|0\n"), Y.State(mode: .repeatAll, liked: true, volume: 38, shuffling: false, repeatMode: "ALL"),
                    "网页版: 一次读回循环档、赞、音量条、随机")
        expectEqual([Y.parseRead("STATE:ALL|LIKE|NaN|0")?.volume, Y.parseRead("STATE:ALL|LIKE|1e300|0")?.volume], [nil, nil],
                    "网页版: 音量条报的不是数、大到装不下时当读不到,不崩")
        expectEqual(Y.parseRead("STATE:NONE|||0"), Y.State(mode: .list, liked: nil, volume: nil, shuffling: false, repeatMode: "NONE"),
                    "网页版: 读不到的那样为 nil")
        expectEqual(Y.parseRead("STATE:NONE|LIKE|40|1")?.mode, .shuffle, "网页版: shuffle-on 在就是随机")
        expectEqual(Y.parseRead("STATE:ALL|LIKE|40|1")?.mode, .shuffle, "网页版: 随机和列表循环都开着显示随机(同 Kaset)")
        expectEqual(Y.parseRead("STATE:ONE|LIKE|40|1")?.mode, .repeatOne, "网页版: 单曲循环优先")
        expectEqual(Y.parseRead("STATE:|LIKE|40|0")?.mode, nil, "网页版: 循环档读不到时不报档位")
        expectEqual(Y.parseRead("STATE:ALL|LIKE|40"), nil, "网页版: 少了随机那一段读不懂")
        expectEqual(Y.parseRead("NOTFOUND"), nil, "网页版: 没有页面读不出来")
        expectEqual(Y.parseSet("SET:ONE"), .set("ONE"), "网页版: 写过回 SET 后面的值")
        expectEqual(Y.parseSet("SKIP"), .skipped, "网页版: 只有暂停的页面时第一轮不动(模板已去掉 PAUSED: 前缀)")
        expectEqual(Y.parseSet("NOTFOUND"), .failed, "网页版: 找不到页面算没写成")
        expectEqual(Y.modeOptions, .all, "网页版: 随机(shuffle-on 能保持)、列表循环、单曲循环都有")
        expectEqual(Y.modeOptions.canRepeat, true, "网页版: 有循环键")
        let scripts = [Y.readJS(title: "t"), Y.setModeJS(.shuffle, title: "t", force: true), Y.setModeJS(.repeatAll, title: "t", force: true),
                       Y.setLikeJS(liked: true, title: "t", force: false), Y.setVolumeJS(50, title: "t", force: true)]
        expectEqual(scripts.contains { $0.contains("\"") }, false, "网页版: 注入的 JS 里没有双引号(要嵌进 AppleScript 字符串)")
        expectEqual(Y.setLikeJS(liked: true, title: "t", force: false).contains("if (true && v && v.paused) return 'PAUSED:SKIP';"), true,
                    "网页版: 第一轮暂停的页面不动")
        expectEqual(Y.setLikeJS(liked: true, title: "t", force: false).contains("var b = lk.querySelector('#button-shape-like button');"), true,
                    "网页版: 点赞只认「赞」键")
        expectEqual(Y.setLikeJS(liked: false, title: "t", force: true).contains("lk.querySelector('button')"), false,
                    "网页版: 找不到「赞」键不拿渲染器里第一个按钮兜底(排在前面的是「踩」)")
        expectEqual(Y.setVolumeJS(50, title: "t", force: true).contains("if (false && v && v.paused)"), true, "网页版: 第二轮不管暂停也动")
        expectEqual(Y.setVolumeJS(140, title: "t", force: true).contains("s.value = 100;"), true, "网页版: 音量夹在 0~100")
        expectEqual(Y.setVolumeJS(50, title: "t", force: true).contains("s.dispatchEvent(new Event('change'"), true,
                    "网页版: 改音量条要发 change 事件,播放器和它记住的音量才一起变")
        expectEqual(Y.target(reportedBundleID: "com.apple.WebKit.GPU", webPlatformID: "youtubeMusic", title: "t", isPaired: { _ in true })?.bundleID,
                    "com.apple.Safari", "网页版: Safari 报的媒体进程换成 Safari 本体")
        expectEqual(Y.target(reportedBundleID: "com.apple.Safari", webPlatformID: "spotifyWeb", title: "t", isPaired: { _ in true }) == nil, true,
                    "网页版: 浏览器里放的不是 YouTube Music 不走这里")
        expectEqual(Y.target(reportedBundleID: "com.apple.Safari", webPlatformID: "youtubeMusic", title: "t", isPaired: { _ in false }) == nil, true,
                    "网页版: 没配对 YouTube Music 的浏览器不走这里")
        let ytmApp = "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod"
        expectEqual(Y.target(reportedBundleID: ytmApp, webPlatformID: "youtubeMusic", title: "t", isPaired: { $0 == ytmApp })?.bundleID,
                    "com.google.Chrome", "网页版: 网页应用按报上来的原值判配对,脚本发给宿主浏览器")
    }

    // Amazon Music 的随机 / 循环:按它播放条上的键,读回看它自己的日志(AmazonMusicModeControl)。样例行照真机日志。
    do {
        let start = "261007:175659 MorphoBrowser : I PlayerSettings : PlayerFlow : CurrentPlayerSettings : audioQuality = STANDARD , "
            + "function = logCurrentSettings , loudnessNormalization = false , repeat = ALL , shuffle = false , tempo = "
        let toggled = "261007:175724 MorphoBrowser : I PlayerSettings : PlayerFlow : ToggleRepeatSetting : function = toggleRepeatSetting , "
            + "repeatSetting = ONE : line 214, "
        let shuffled = "261007:175812 MorphoBrowser : I PlayerSettings : PlayerFlow : ShuffleChanged : function = setShuffle , shuffle = true : line 152,"
        expectEqual(AmazonMusicModeControl.latestSettings(inLog: start), AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false), "Amazon 模式: 开播那一行记下循环和随机")
        expectEqual(AmazonMusicModeControl.latestSettings(inLog: [start, toggled].joined(separator: "\n")), AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false),
                    "Amazon 模式: 后面的切换行盖过开播那一行")
        expectEqual(AmazonMusicModeControl.latestSettings(inLog: [start, shuffled].joined(separator: "\n")).mode, .shuffle, "Amazon 模式: 随机开着读成随机")
        expectEqual(AmazonMusicModeControl.latestSettings(inLog: "no settings here").mode, nil, "Amazon 模式: 日志里没有就读不出来")
        expectEqual(AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: true).mode, .repeatOne, "Amazon 模式: 单曲循环优先于随机(同 Apple Music)")
        expectEqual(AmazonMusicModeControl.Settings(repeatSetting: "NONE", shuffle: false).mode, .list, "Amazon 模式: 都关是列表")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false), to: .repeatOne), ["repeat"], "Amazon 模式: 全部 → 单曲按一下")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false), to: .repeatAll), ["repeat", "repeat"],
                    "Amazon 模式: 单曲 → 全部要绕一圈(关 → 全部 → 单曲 → 关)")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: true), to: .list), ["shuffle", "repeat", "repeat"],
                    "Amazon 模式: 回列表关随机、循环按到关")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false), to: .shuffle), ["shuffle"],
                    "Amazon 模式: 开随机不动循环")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false), to: .shuffle), ["shuffle", "repeat"],
                    "Amazon 模式: 循环是单曲时开随机顺手关掉循环,不然还是读成单曲循环")
        expectEqual(AmazonMusicModeControl.presses(from: AmazonMusicModeControl.Settings(repeatSetting: "NONE", shuffle: true), to: .repeatAll), ["shuffle", "repeat"],
                    "Amazon 模式: 点循环关掉随机(两颗键互斥)")
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local")
        let probe = (try? String(contentsOf: local.appendingPathComponent("AmazonMusicUIProbe.swift"), encoding: .utf8)) ?? ""
        let modes = (try? String(contentsOf: local.appendingPathComponent("AmazonMusicModeControl.swift"), encoding: .utf8)) ?? ""
        expectEqual(probe.components(separatedBy: "treeLock.lock()").count - 1 >= 2
                        && modes.contains("AmazonMusicUIProbe.treeLock.lock()"), true,
                    "Amazon 模式: 读进度和切模式都持同一把锁再切 AXEnhancedUserInterface,别互相拆掉对方刚建好的树")

        let off = AmazonMusicModeControl.Settings(repeatSetting: "NONE", shuffle: false)
        var amazon = FakeAmazon(off)
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatOne, polls: 3, pollInterval: 0, read: amazon.read, press: amazon.press),
                    AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false), "Amazon 写入: 关 → 单曲按两下,每下等日志确认")
        expectEqual(amazon.pressed, ["repeat", "repeat"], "Amazon 写入: 不多按")
        // 两次写入叠在一起时后一次读到的是旧档(所以写入要排队);就算起点读旧了,也照日志里的最新档往下按,不照旧档算好的下数按完。
        amazon = FakeAmazon(AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false))
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatOne, polls: 3, pollInterval: 0, read: amazon.read, press: amazon.press)?.mode,
                    .repeatOne, "Amazon 写入: 起点读旧了也停在目标")
        expectEqual(amazon.pressed, ["repeat"], "Amazon 写入: 照最新的档只按一下(照旧档算会按两下、绕回关)")
        amazon = FakeAmazon(off, drop: 1)
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatAll, polls: 3, pollInterval: 0, read: amazon.read, press: amazon.press),
                    AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false), "Amazon 写入: 头一下没生效,等不到确认就重按")
        expectEqual(amazon.pressed.count, 2, "Amazon 写入: 重按一次")
        amazon = FakeAmazon(off, lag: 4)
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatAll, polls: 3, pollInterval: 0, read: amazon.read, press: amazon.press)?.mode,
                    .repeatOne, "Amazon 写入: 头一下其实按成了只是日志晚到,重按多进一档 —— 以最后读到的为准,跟目标对不上,调用方回读")
        amazon = FakeAmazon(off, drop: 2)
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatAll, polls: 3, pollInterval: 0, read: amazon.read, press: amazon.press) == nil,
                    true, "Amazon 写入: 重按了还是没变化算没写成")
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .shuffle, polls: 3, pollInterval: 0, read: { off }, press: { _ in false }) == nil,
                    true, "Amazon 写入: 找不到键、按不下去算没写成")
        amazon = FakeAmazon(off, flipsShuffle: true)
        expectEqual(AmazonMusicModeControl.pressUntilConfirmed(from: off, to: .repeatAll, polls: 1, pollInterval: 0, read: amazon.read, press: amazon.press) == nil,
                    true, "Amazon 写入: 怎么按都到不了目标时按满上限就停")
        expectEqual(amazon.pressed.count, AmazonMusicModeControl.maxPresses, "Amazon 写入: 最多按 maxPresses 下")

        // 读:增量读;开播那一行在多远之前都找得到(被块边界切开也找得到);只读整行;日志换了一份、变短了就重新找。
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("lyrimuse-amazon-mode-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let filler = String(repeating: "261007:175700      Browser INF : unrelated renderer chatter that pads the log\n", count: 40)
        func append(_ text: String, to url: URL) {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        }
        let log = dir.appendingPathComponent("AmazonMusic.log")
        try? Data(("[SystemInfo]\n" + start + "\n" + filler).utf8).write(to: log)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false),
                    "Amazon 读档: 开播那一行在几十块之前也找得到")
        append(toggled + "\n", to: log)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false),
                    "Amazon 读档: 接着读到新写的切换行")
        let half = shuffled.prefix(shuffled.count - 20)
        append(String(half), to: log)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: false),
                    "Amazon 读档: 没写完的半行先不读")
        append(String(shuffled.dropFirst(half.count)) + "\n", to: log)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "ONE", shuffle: true),
                    "Amazon 读档: 写完之后连同前半截一起读")
        // Amazon 重启会重建一份日志;换了文件或者变短了,之前记的位置不作数。新的那份比上次读到的位置还长(只有 inode 变了),
        // 原子替换写:新文件在旧文件还在时建出来,inode 一定不同。
        let restarted = start.replacingOccurrences(of: "repeat = ALL , shuffle = false", with: "repeat = NONE , shuffle = true")
        try? Data(("[SystemInfo]\n" + restarted + "\n" + filler + filler).utf8).write(to: log, options: .atomic)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "NONE", shuffle: true),
                    "Amazon 读档: 日志换了一份(比上次读到的位置还长),重新找开播那一行")
        if let handle = try? FileHandle(forWritingTo: log) {
            try? handle.truncate(atOffset: 0)
            try? handle.write(contentsOf: Data((start + "\n").utf8))
            try? handle.close()
        }
        expectEqual(AmazonMusicModeControl.readSettings(logPath: log.path, scanChunk: 64), AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false),
                    "Amazon 读档: 日志变短了,重新找开播那一行")
        // 开播标记正好被块边界切开:第一块从标记的第 6 个字节起读,前 5 个字节在下一块里。
        let split = dir.appendingPathComponent("split.log")
        let splitText = "[SystemInfo]\n" + start + "\n" + filler
        try? Data(splitText.utf8).write(to: split)
        let markerAt = splitText.utf8.count - (splitText.range(of: "CurrentPlayerSettings").map { splitText[$0.lowerBound...].utf8.count } ?? 0)
        let splitChunk = splitText.utf8.count - (markerAt + 5)
        // 读数对不对看不出有没有找到标记(找不到会退回从头读,结果一样),所以直接看找到的位置。
        if let handle = FileHandle(forReadingAtPath: split.path), let end = try? handle.seekToEnd() {
            expectEqual(AmazonMusicModeControl.lastSettingsLineOffset(handle, end: end, chunk: splitChunk), UInt64(markerAt),
                        "Amazon 读档: 开播标记被块边界切开也找得到,从标记那个字节读起")
            try? handle.close()
        } else {
            expectEqual("split.log 打不开", "", "Amazon 读档: 测试文件可读")
        }
        expectEqual(AmazonMusicModeControl.readSettings(logPath: split.path, scanChunk: splitChunk),
                    AmazonMusicModeControl.Settings(repeatSetting: "ALL", shuffle: false), "Amazon 读档: 标记被切开时读出来的设置")
        // 直接看位置:两个开播标记取后一个,一个都没有、文件是空的都从头读。
        let twice = splitText + start + "\n" + filler
        let lastAt = splitText.utf8.count + (start.range(of: "CurrentPlayerSettings").map { start[..<$0.lowerBound].utf8.count } ?? 0)
        let offsets = [twice, filler, ""].map { text -> UInt64? in
            let url = dir.appendingPathComponent("offset.log")
            try? Data(text.utf8).write(to: url)
            guard let handle = FileHandle(forReadingAtPath: url.path), let end = try? handle.seekToEnd() else { return nil }
            defer { try? handle.close() }
            return AmazonMusicModeControl.lastSettingsLineOffset(handle, end: end, chunk: 64)
        }
        expectEqual(offsets, [UInt64(lastAt), 0, 0], "Amazon 读档: 两个开播标记取后一个,没有标记和空日志从头读")
        let empty = dir.appendingPathComponent("empty.log")
        try? Data(("[SystemInfo]\n" + filler).utf8).write(to: empty)
        expectEqual(AmazonMusicModeControl.readSettings(logPath: empty.path, scanChunk: 64) == nil, true, "Amazon 读档: 一条设置都没有读不出来")
    }

    // ---- 播放器网格点一下(设置页与引导页共用 FeatureSettingsStore.togglePlayer)----
    do {
        print("\n== 播放器勾选切换 ==")
        let only: Set<PlaybackPlayer> = [.spotify]
        expectEqual(only.toggling(.spotify), only, "勾选切换: 最后一个不能取消(选中集合不能清空)")
        expectEqual(only.toggling(.appleMusic), [.spotify, .appleMusic], "勾选切换: 没选中的勾上")
        expectEqual(Set<PlaybackPlayer>([.spotify, .appleMusic]).toggling(.spotify), [.appleMusic],
                    "勾选切换: 不止一个时能取消")
        expectEqual(Set<PlaybackPlayer>([.qqMusic]).toggling(.auto), [.qqMusic, .auto],
                    "勾选切换: 自动识别跟具体播放器不互斥,可以一起勾")
        expectEqual(Set<PlaybackPlayer>([.auto]).toggling(.auto), [.auto],
                    "勾选切换: 只剩自动识别时同样不能取消")
    }

    // ---- 勾上播放器那一刻向谁要自动化权限(PlayerAutomationPermissions.requestOnSelect)----
    do {
        print("\n== 勾选即请求权限 ==")
        let everything: (PlaybackPlayer) -> Bool = { _ in true }
        let nothing: (PlaybackPlayer) -> Bool = { _ in false }
        expectEqual(Plan.onSelect(.spotify, isInstalled: everything, isRunning: nothing),
                    [.init(player: .spotify, launchIfNeeded: true)],
                    "勾选即请求: 勾具体播放器允许后台拉起(没在跑时不拉起就不弹窗)")
        expectEqual(Plan.onSelect(.spotify, isInstalled: nothing, isRunning: nothing), [],
                    "勾选即请求: 没装的不问")
        expectEqual(Plan.onSelect(.qqMusic, isInstalled: everything, isRunning: everything), [],
                    "勾选即请求: 本身不需要这份权限的不问")
        expectEqual(Plan.onSelect(.auto, isInstalled: everything, isRunning: nothing), [],
                    "勾选即请求: 勾自动识别时没在跑的一家都不问、也不拉起")
        expectEqual(Plan.onSelect(.auto, isInstalled: everything, isRunning: { $0 == .spotify }),
                    [.init(player: .spotify, launchIfNeeded: false)],
                    "勾选即请求: 勾自动识别只问已经在跑的那几家,且不拉起")
        expectEqual(Plan.onSelect(.auto, isInstalled: { $0 != .spotify }, isRunning: everything).map(\.player),
                    [.appleMusic, .kaset, .vox, .swinsian, .audirvana, .vlc], "勾选即请求: 勾自动识别时没装的同样不问")
        expectEqual(Plan.onSelect(.auto, isInstalled: everything, isRunning: everything).map(\.player),
                    Set<PlaybackPlayer>([.auto]).playersNeedingAutomation,
                    "勾选即请求: 都装了都在跑时,问的就是自动识别那份权限列表")
    }

    // ---- 引导结束后菜单栏提示「自动化权限未开启」(AutomationAlertMonitor)----
    do {
        print("\n== 自动化权限失效提示 ==")
        expectEqual(AutomationAlert.player(toAlert: .spotify, grant: .denied, everAuthorized: false), .spotify,
                    "权限失效提示: 在播的这家被拒 → 提示")
        expectEqual(AutomationAlert.player(toAlert: .appleMusic, grant: .undetermined, everAuthorized: true), .appleMusic,
                    "权限失效提示: 曾经授权过、现在回到未决(更新 / 重签名后作废)→ 提示")
        expectEqual(AutomationAlert.player(toAlert: .appleMusic, grant: .undetermined, everAuthorized: false), nil,
                    "权限失效提示: 从没授权过的未决不提示(还没问过,不是失效)")
        expectEqual(AutomationAlert.player(toAlert: .spotify, grant: .authorized, everAuthorized: true), nil,
                    "权限失效提示: 已授权不提示")
        expectEqual(AutomationAlert.player(toAlert: .qqMusic, grant: .denied, everAuthorized: true), nil,
                    "权限失效提示: 在播的这家本身不需要这份权限就不提示")
        expectEqual(AutomationAlert.player(toAlert: nil, grant: .denied, everAuthorized: true), nil,
                    "权限失效提示: 没在播不提示(不对没在用的播放器唠叨)")
        expectEqual(AutomationAlert.player(toAlert: .spotify, grant: nil, everAuthorized: true), nil,
                    "权限失效提示: 查询超时不提示(拿不到结论就不下结论)")
    }

    // ---- 引擎发布的可读性状态 到 一个结论 ----
    do {
        let mixed = LocalCacheAccess.State(denied: ["kugou"], readable: ["qq", "netease"])
        expectEqual(LocalCacheAccess.grant(for: ["qq", "kugou"], state: mixed), .denied, "授权结论: 有一家被拒就是被拒")
        expectEqual(LocalCacheAccess.grant(for: ["qq", "netease"], state: mixed), .granted, "授权结论: 全部读得到才算已授权")
        expectEqual(LocalCacheAccess.grant(for: ["qq", "soda"], state: mixed), .unknown, "授权结论: 有一家还没探到就是还没确认")
        expectEqual(LocalCacheAccess.grant(for: ["qq"], state: nil), .unknown, "授权结论: 没有状态文件(引擎没在跑)是还没确认")
        expectEqual(LocalCacheAccess.grant(for: [], state: mixed), .unknown, "授权结论: 空列表没东西可判")
        // 旧版引擎只写 denied,不写 readable:解得出来,readable 为空。
        let legacy = try? JSONDecoder().decode(LocalCacheAccess.State.self, from: Data(#"{"updatedAt":1,"denied":["kugou"]}"#.utf8))
        expectEqual(legacy?.readable, [], "授权结论: 旧版状态文件没有 readable 字段也能解")
        expectEqual(LocalCacheAccess.grant(for: ["kugou"], state: legacy), .denied, "授权结论: 旧版状态文件照样报得出被拒")
        expectEqual(legacy?.unprotected, [], "授权结论: 旧版状态文件没有 unprotected 字段也能解")
        let standalone = try? JSONDecoder().decode(LocalCacheAccess.State.self, from: Data(
            #"{"updatedAt":1,"denied":[],"readable":["qq"],"unprotected":["netease"]}"#.utf8))
        expectEqual(LocalCacheAccess.needsGrant("netease", state: standalone), false, "授权结论: 引擎说读的那一份在容器外,就不替它要授权")
        expectEqual(LocalCacheAccess.needsGrant("qq", state: standalone), true, "授权结论: 别的来源照旧要授权")
        expectEqual(LocalCacheAccess.needsGrant("netease", state: nil), true, "授权结论: 读不到状态时照旧要授权")
        expectEqual(LocalCacheAccess.isRevoked(.denied, everGranted: true), true, "授权失效: 授权过、现在被拒")
        expectEqual(LocalCacheAccess.isRevoked(.unknown, everGranted: true), false, "授权失效: 只是还没确认不算失效")
        expectEqual(LocalCacheAccess.isRevoked(.denied, everGranted: false), false, "授权失效: 从没授权过只算未获授权")
    }

    // ---- YouTube Music 广告判据----
    //
    // 浏览器里播 YouTube Music 此前常常不被识别:它的 album 常常是空的,撞上 TrustedPlayers.notASong
    // 那道防视频守卫。不能简单免检 album —— 实测广告的 artist 是广告主频道名、**非空**,免检
    // 之后广告会被当成歌收下(仓库里已记过 Spotify 那次"Now Streaming on Hulu." 进收听历史)。
    // 所以改成问页面本身。判据与真实样本见 YouTubeMusicAdProbe 的头注。
    do {

        // ⓪ 三条出口(`gate`)。从 MediaControlClient 那个 private static 里收出来的
        //    纯函数 —— 收出来的动机就是"其中一条被特意改过、却没有任何覆盖"。
        //    改的那条:判定为广告时**不再丢弃快照**,而是放行、交给
        //    LocalPlaybackSource.isCurrentTrackAdBreak 标成广告驱动 UI(chrome 上
        //    YT Music 的广告也像 Spotify 那样显示「广告中」)。丢弃的话 UI 拿不到任何东西,
        //    30 秒广告期间灵动岛/悬浮窗会整个塌成"未在播放"再弹回来。
        // 放行**不等于**会被记录:Swift 侧一行 scrobble 都不发,提交 listen 全在
        //    引擎(lastfm.go / lb.go),它按 App 播放状态里的 ad 标记(appReportedAd)拦。
        expectEqual(YouTubeMusicAdProbe.gate(artist: "Michael Jackson", verdict: .song), .acceptAsSong,
                    "广告闸: 判定是歌 → 放行当歌")
        expectEqual(YouTubeMusicAdProbe.gate(artist: "KAO Hong Kong", verdict: .ad), .acceptAsAd,
                    "广告闸: 判定是广告 → **放行并标成广告**(不是丢掉),UI 才能显示「广告中」")
        expectEqual(YouTubeMusicAdProbe.gate(artist: "KAO Hong Kong", verdict: nil), .reject,
                    "广告闸: 还没探到 → fail-closed 丢掉(下一轮就好)")
        // artist 为空一律拒,**不看判定** —— 真曲目必有歌手,顺带省掉一次 AppleEvent。
        // 这三条钉住"短路发生在读判定之前":哪怕判定说是歌也不放行。
        expectEqual(YouTubeMusicAdProbe.gate(artist: "", verdict: .song), .reject, "广告闸: artist 为空 → 拒,即便判定说是歌")
        expectEqual(YouTubeMusicAdProbe.gate(artist: "   ", verdict: .ad), .reject, "广告闸: artist 全空白 → 拒")
        expectEqual(YouTubeMusicAdProbe.gate(artist: nil, verdict: nil), .reject, "广告闸: artist 为 nil → 拒")
        // 展示口径与 gate **方向相反**:拿不准时 gate 宁枉勿纵(丢掉),贴标签必须宁纵勿枉。
        // 探针会真的超时(osascript 卡住 / 浏览器没给自动化权限),那一档若跟着 gate 走,
        // 就会在一首**真歌**上打「广告中」。
        expectEqual(YouTubeMusicAdProbe.showsAdBadge(verdict: .ad), true, "广告标签: 判定是广告 → 点亮「广告中」")
        expectEqual(YouTubeMusicAdProbe.showsAdBadge(verdict: .song), false, "广告标签: 判定是歌 → 不点亮")
        expectEqual(YouTubeMusicAdProbe.showsAdBadge(verdict: nil), false,
                    "广告标签: 判定**缺失**时不点亮 —— 探针超时不能让真歌被贴上「广告中」(与 gate 的 fail-closed 方向相反)")

        // ⓪-b 再探间隔按判定分档(现象是「有视频的歌识别错了,变成广告了」)。
        //    MV 的前贴片广告跟正片共用同一份 MediaSession 元数据 —— 同一个 key 下判定会先 ad 后
        //    song,"按曲目身份缓存 60 秒是安全的"这条前提对 MV 不成立(引擎日志三轮
        //    rejected 之后整整 60 秒才 now playing)。歌仍 60 秒不动;广告 5 秒一探。
        //    可读有效期(cachedReading)仍是 60 秒,窄窗里读到旧的 ad 判定而不是 nil ——
        //    nil 会让 gate fail-closed 把快照整条丢掉,广告中途 UI 塌成"未在播放"。
        expectEqual(YouTubeMusicAdProbe.refreshInterval(for: .ad), YouTubeMusicAdProbe.adRefreshInterval, "再探间隔: 判定是广告 → 按广告档")
        expectEqual(YouTubeMusicAdProbe.adRefreshInterval <= 5, true, "再探间隔: 广告档 ≤ 5 秒(广告只有 5～30 秒,前贴片一过要尽快翻回来)")
        expectEqual(YouTubeMusicAdProbe.refreshInterval(for: .song), YouTubeMusicAdProbe.songRefreshInterval, "再探间隔: 判定是歌 → 按歌档")
        expectEqual(YouTubeMusicAdProbe.refreshInterval(for: .ad) < YouTubeMusicAdProbe.refreshInterval(for: .song), true, "再探间隔: 广告档必须比歌档短")

        // ⓪-b2 **核心不变量:每一档的再探间隔都必须严格小于可读有效期**。
        //    相等就等于没有重叠窗 —— 判定过期那一拍必然同时满足「cachedReading 刚过期返回 nil」
        //    +「这一拍才开始异步重探、结果拿不到」,于是 gate fail-closed 把快照整条丢掉,
        //    三个展示面一起塌成"未在播放"。上面那段注释("窄窗里读到旧判定而不是 nil")
        //    写下时对广告档成立、对歌档**根本没有窄窗**(歌档当时就是 verdictMaxAge
        //    本身,两个 60),这条断言就是把那句话对**两档**都变成硬约束。
        //    真机日志坐实(Safari 播 YT Music,音樂頑童 - teachme,全程正常播放):
        //    snapshot failed 出现在 15:57:45 / 15:58:17 / 15:59:19 / 16:00:20 / 16:01:22 /
        //    16:02:24 —— 间隔 60.2 / 62.1 / 62.2 / 62.2 秒 = 60s 可读期 + 一个 2s 轮询拍。
        for verdict in [YouTubeMusicAdProbe.Verdict.ad, YouTubeMusicAdProbe.Verdict.song] {
            expectEqual(YouTubeMusicAdProbe.refreshInterval(for: verdict) < YouTubeMusicAdProbe.verdictMaxAge, true,
                        "再探间隔必须**严格**小于可读期,否则判定过期那一拍必然 fail-closed → UI 塌")
        }
        expectEqual(YouTubeMusicAdProbe.verdictMaxAge - YouTubeMusicAdProbe.songRefreshInterval >= 10, true,
                    "歌档重叠窗 ≥ 10 秒:一次探测往返实测 ~187ms,留够时间让它落地续期")
        //    同一天在 SpotifyWebAdProbe 上修了同构的一份(它此前直接拿 verdictMaxAge 当
        //    kickIfNeeded 的跳过条件)。它不分档 —— 网页版广告是独立的 now-playing 条目,
        //    判定翻转必然伴随 key 变化,没有 MV 前贴片那种同 key 翻转。
        expectEqual(SpotifyWebAdProbe.refreshInterval < SpotifyWebAdProbe.verdictMaxAge, true,
                    "Spotify 网页广告探针: 再探间隔同样必须严格小于可读期(同构缺陷,同日一起修)")

        // ⓪-b3 没有 YouTube Music 标签页(NOTFOUND)时,同一个 key 在免探期内不再遍历浏览器。
        expectEqual(YouTubeMusicAdProbe.isNotFound("NOTFOUND\n"), true, "NOTFOUND: 原样输出")
        expectEqual(YouTubeMusicAdProbe.isNotFound("\"NOTFOUND\""), true, "NOTFOUND: 被 AppleScript 包了一层引号")
        expectEqual(YouTubeMusicAdProbe.isNotFound("0|0|0||"), false, "NOTFOUND: 正常读数不算")
        let nfAt = Date(timeIntervalSince1970: 1_000_000)
        expectEqual(YouTubeMusicAdProbe.notFoundSuppresses(notedKey: "a\u{0}t", notedAt: nfAt, key: "a\u{0}t",
                                         now: nfAt.addingTimeInterval(YouTubeMusicAdProbe.notFoundRetryInterval - 1)), true,
                    "NOTFOUND 免探期: 期内同 key 不再探")
        expectEqual(YouTubeMusicAdProbe.notFoundSuppresses(notedKey: "a\u{0}t", notedAt: nfAt, key: "a\u{0}t",
                                         now: nfAt.addingTimeInterval(YouTubeMusicAdProbe.notFoundRetryInterval)), false,
                    "NOTFOUND 免探期: 到期重探")
        expectEqual(YouTubeMusicAdProbe.notFoundSuppresses(notedKey: "a\u{0}t", notedAt: nfAt, key: "b\u{0}t",
                                         now: nfAt.addingTimeInterval(1)), false,
                    "NOTFOUND 免探期: 换了曲目立刻探")
        expectEqual(YouTubeMusicAdProbe.notFoundRetryInterval < YouTubeMusicAdProbe.verdictMaxAge, true, "NOTFOUND 免探期比判定可读期短")

        // ⓪-c 「广告中」标志的状态机(LocalPlaybackSource.nextAdBreakState,同日从 apply() 收出来)。
        //    同曲棘轮原来只往 true 走(Spotify 广告字段会闪变),MV 前贴片放完页面判定翻成 song
        //    却回不来 —— 整首 MV 挂着「广告中」。现在页面**明确**说是歌才回落;nil 不动。
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: false, isNewTrack: true, adByFields: true, pageVerdict: .ad), true,
                    "广告状态机: 换曲那一拍按当下判定定初值(广告)")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: true, isNewTrack: true, adByFields: false, pageVerdict: nil), false,
                    "广告状态机: 换曲那一拍按当下判定定初值(歌),上一首的广告态不带过来")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: false, isNewTrack: false, adByFields: true, pageVerdict: .ad), true,
                    "广告状态机: 同曲期间判成广告 → 往 true 棘轮")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: true, isNewTrack: false, adByFields: false, pageVerdict: .song), false,
                    "广告状态机: MV 前贴片放完、页面明确说是歌 → 回落成 false(用户报的那个 bug)")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: true, isNewTrack: false, adByFields: false, pageVerdict: nil), true,
                    "广告状态机: 同曲期间判定缺失(探针超时)→ 保持,不许把已判定的广告抹掉")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: false, isNewTrack: false, adByFields: false, pageVerdict: nil), false,
                    "广告状态机: 同曲期间判定缺失 → 保持,也不许把歌变成广告")
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: true, isNewTrack: false, adByFields: false, pageVerdict: nil), true,
                    "广告状态机: Spotify(pageVerdict 恒 nil)的 AppleScript 复核置的 true 不会被抹掉")

        // ⓪-d "这条是不是广告"的字段/页面判据(LocalPlaybackSource.adBreakByFields)。
        //    真凶:Safari / Arc 同时配对了 spotifyWeb 和 youtubeMusic,原来 `isSpotify` 只看"配对过
        //    Spotify 网页版"就把原生那套"album 空即广告"套到了 YT Music 上 —— MV 常常不报专辑名,
        //    整首被标成「广告中」(王子《Why You Wanna Treat Me So Bad?》album 空 → 广告;同专辑带
        //    专辑名的《Sexy Dancer》正常)。网页版现在只认 SpotifyWebAdProbe 的正向证据。
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "Why You Wanna Treat Me So Bad?", artist: "王子",
                                      album: "", youTubeMusicVerdict: .song, spotifyWebVerdict: nil), false,
                    "广告判据: 配对了 Spotify 网页版的浏览器里播 YT Music MV(album 空、探针判歌)→ 不是广告(用户报的 bug)")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "Why You Wanna Treat Me So Bad?", artist: "王子",
                                      album: "", youTubeMusicVerdict: nil, spotifyWebVerdict: nil), false,
                    "广告判据: 浏览器播放、两个探针都没判定 → 不是广告(拿不准不贴标签)")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "Liese 全新登場", artist: "KAO Hong Kong",
                                      album: "", youTubeMusicVerdict: .ad, spotifyWebVerdict: nil), true,
                    "广告判据: YT Music 探针判广告 → 广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "广告", artist: "", album: "",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: .ad), true,
                    "广告判据: Spotify 网页版广告(artist 空 + 页面正向证据)→ 广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "广告", artist: "", album: "",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), false,
                    "广告判据: Spotify 网页版形状像广告但页面还没判定 → 不贴标签(与 MediaControlClient 那道闸同口径)")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "三年二班", artist: "周杰伦", album: "葉惠美",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: .song), false,
                    "广告判据: Spotify 网页版探针判歌 → 不是广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: true, title: "—", artist: "", album: "",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), true,
                    "广告判据: 原生 Spotify 的字段启发式原样保留(标题「—」)")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: true, title: "Now Streaming on Hulu.", artist: "Spotify", album: "",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), true,
                    "广告判据: 原生 Spotify album 空 → 广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: true, title: "—", artist: "", album: "SomeBrand",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), true,
                    "广告判据: 原生 Spotify 占位标题「—」、artist 空、album 非空 → 广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: true, title: "—", artist: "Brand", album: "Brand",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), true,
                    "广告判据: 原生 Spotify 占位标题「—」、字段齐全 → 广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: true, title: "七里香", artist: "周杰伦", album: "七里香",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), false,
                    "广告判据: 原生 Spotify 字段齐全 → 不是广告")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "某播客", artist: "某主播", album: "",
                                      youTubeMusicVerdict: nil, spotifyWebVerdict: nil), false,
                    "广告判据: 其它播放器 album 空不算广告")

        // ⓪-e 界面口径(`badgeVerdict` / `cachedBadgeVerdict`，现象是 Safari 播 YT Music 一首真歌
        //    《It's Gonna Be Lonely》整首「广告中」、歌词却正常)。换歌那两三秒页面 document.title 是裸的
        //    「YouTube Music」(18:07:19 抓到的边界样本:上一首刚结束、<video> 停在 0.0),而 YT Music 首次发布
        //    元数据常常不带 album、会被 MediaControlClient 那道闸踢一次探针 —— 弱 ad 就缓存到了下一首的 key 下,
        //    下一拍换曲按当下判定定初值。所以**贴标签**只认强信号(ad-showing / 徽章),裸标题单独命中 = 拿不准
        //    (nil);gate 那一路不变(拿不准就不采纳这一轮,下一轮自愈,引擎同款)。
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("1|1|1|")), .ad, "广告标签口径: 真广告(三条全中)→ 广告")
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("1|0|0|")), .ad, "广告标签口径: 只有 ad-showing → 强信号,广告")
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("0|1|0|")), .ad, "广告标签口径: 只有广告徽章 → 强信号,广告")
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("0|0|1|")), nil,
                    "广告标签口径: **只有裸标题** → 拿不准(nil),不点亮「广告中」(用户报的 bug:换歌边界的裸标题被缓存到下一首)")
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("0|0|0||Prince")), .song, "广告标签口径: 歌 → 歌(能解开棘轮)")
        expectEqual(YouTubeMusicAdProbe.badgeVerdict(nil), nil, "广告标签口径: 还没探到 → nil")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|1|")?.verdict, .ad, "广告闸口径: 裸标题单独命中仍是广告(gate / 引擎同款,不变)")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|1|")?.strongAd, false, "读数强弱: 裸标题单独命中 → 弱")
        expectEqual(YouTubeMusicAdProbe.parse("1|0|1|")?.strongAd, true, "读数强弱: ad-showing + 裸标题 → 强")
        expectEqual(YouTubeMusicAdProbe.parse("0|1|1|")?.strongAd, true, "读数强弱: 徽章 + 裸标题 → 强")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0|")?.strongAd, false, "读数强弱: 歌不谈强弱,恒 false")
        expectEqual(YouTubeMusicAdProbe.Reading(verdict: .song, strongAd: true, album: "").strongAd, false,
                    "读数强弱: 构造时歌 + strong 会被归一成 false,不存在\"强信号的歌\"这种状态")
        // 状态机吃的是 badge 口径:换曲那一拍读到弱 ad(→ nil)不是广告;同曲期间弱 ad 也只是「保持」。
        expectEqual(LocalPlaybackSource.nextAdBreakState(previous: false, isNewTrack: true, adByFields: false, pageVerdict: nil), false,
                    "广告状态机: 换曲那一拍只有裸标题(badge 口径 nil)→ 不是广告(用户报的 bug)")
        expectEqual(LocalPlaybackSource.adBreakByFields(isSpotifyNative: false, title: "It's Gonna Be Lonely", artist: "Prince", album: "Prince",
                                      youTubeMusicVerdict: YouTubeMusicAdProbe.badgeVerdict(YouTubeMusicAdProbe.parse("0|0|1|")), spotifyWebVerdict: nil), false,
                    "广告判据: 用户那首的原样输入 + 边界弱 ad → 不是广告")

        // ① 判定表。成对采样的真实读数:广告期间三个标志同时命中(22/22 连续样本、
        //    横跨两条不同广告),真歌期间三条全灭。
        expectEqual(YouTubeMusicAdProbe.parse("1|1|1")?.verdict, .ad, "广告判据: 真实广告样本(三条全中)判成广告")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0")?.verdict, .song, "广告判据: 真实歌曲样本(三条全灭)判成歌")
        // 任一命中就算广告 —— 误判成广告只丢这一轮(下一轮自我纠正),误判成歌是永久写进
        // Last.fm。这三条同时也是"YouTube 改了某个 class 名"时的兜底路径。
        expectEqual(YouTubeMusicAdProbe.parse("1|0|0")?.verdict, .ad, "广告判据: 只有 ad-showing 命中也算广告")
        expectEqual(YouTubeMusicAdProbe.parse("0|1|0")?.verdict, .ad, "广告判据: 只有广告徽章命中也算广告")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|1")?.verdict, .ad, "广告判据: 只有裸标题命中也算广告")
        // 形状不认识一律 nil ——**不猜**,让调用方 fail-closed。
        // `"1|0|0|0"` 从这张表里**移走**了:第四段现在是专辑名(任意文本),
        // 它是一个合法的读数(广告 + 专辑名"0"),不再是"形状不对"。见下面第四段那一组。
        for raw in ["NOTFOUND", "", "   \n", "1|0", "1|x|0", "true|false|false"] {
            expectEqual(YouTubeMusicAdProbe.parse(raw), nil, "广告判据: 形状不认识时不做推断(\(raw.debugDescription))")
        }
        // AppleScript 有时把返回值再包一层双引号。
        expectEqual(YouTubeMusicAdProbe.parse("\"1|1|1\"")?.verdict, .ad, "广告判据: 脱掉 AppleScript 多包的引号")
        expectEqual(YouTubeMusicAdProbe.parse("\"0|0|0\"\n")?.verdict, .song, "广告判据: 脱引号+换行")

        // ①-b 第四段:页面上读到的专辑名。
        //
        // 现象:「YouTube Music 播一张专辑时,第一首歌不上送专辑名」——那是
        // YT Music 自己的疏漏(队列第一首的 MediaSession 里 album 恒空,页面 byline 上却有),
        // 详见 YouTubeMusicAdProbe.albumPatch 的注释和那张四行实测表。
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||Already Gone")?.album, "Already Gone",
                    "专辑补齐: 最后一段就是页面上读到的专辑名")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||Already Gone")?.verdict, .song,
                    "专辑补齐: 带专辑名不影响前三段的判定")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||")?.album, "", "专辑补齐: 页面上没读到 → 空串,不是解析失败")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0")?.album, "", "专辑补齐: 只有三段(旧形状)也照样解得出,专辑为空")
        // 专辑名是**任意文本**,可以自带分隔符。`maxSplits: 4` 保证最后一段原样保留 ——
        // 用普通 split 的话这条会退化成"形状不对"而整条读数被丢掉(连带丢掉广告判定)。
        // 这条同时是"为什么 parse 不给 4 段旧形状留兼容分支"的证据:
        // 旧形状 `0|0|0|A|B` 切出来也是 5 段、跟新形状逐字同形,兼容分支只会把 A 当成计数。
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||A|B")?.album, "A|B", "专辑补齐: 专辑名里自带 | 时原样保留")
        expectEqual(YouTubeMusicAdProbe.parse("1|0|0||0")?.album, "0",
                    "专辑补齐: 最后一段是文本不是标志位,\"0\" 是一个合法的专辑名")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||  Already Gone  ")?.album, "Already Gone",
                    "专辑补齐: 两端空白削掉")
        expectEqual(YouTubeMusicAdProbe.parse("0|0|0||Already\nGone")?.album, "Already Gone",
                    "专辑补齐: 中间的换行压成空格(osascript 输出按行读,混进换行会很难查)")

        // 广告徽章上的「第几条 / 共几条」(第四段)。
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|1/2|")?.adSlot, .init(index: 1, total: 2), "广告计数: 1/2 解得出")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|2/2|")?.adSlot, .init(index: 2, total: 2), "广告计数: 翻页到 2/2")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0||")?.adSlot, nil, "广告计数: 徽章没有计数(只播一条 / 还没渲染)→ 没有,不编")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|abc|")?.adSlot, nil, "广告计数: 形状不对 → 当没有")
        // 计数形状不对**不能**把判定连坐掉 —— 前三段是判定(fail-closed),计数只是装饰。
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|abc|")?.verdict, .ad, "广告计数: 计数坏了,广告判定照常成立")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|abc|某专辑")?.album, "某专辑", "广告计数: 计数坏了,专辑名照常解")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|0/2|")?.adSlot, nil, "广告计数: 序号从 1 起,0 不合法")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|3/2|")?.adSlot, nil, "广告计数: 序号不能大于总数")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|1/99|")?.adSlot, nil,
                    "广告计数: 总数超上限当抓错了元素(一次插播不会连放 99 条)")
        // JS 侧那两步(先剔时间、再抓「整数+非数字+整数」)是语言无关的,这里用**归一后**的
        // 形状钉住三种真实徽章走完全程会得到什么 —— JS 归一本身在下面 probeJS 那组守卫里钉。
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|1/2|")?.adSlot?.total, 2, "广告计数(中文「赞助商广告 1/2 ·」)")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|1/2|")?.adSlot?.index, 1, "广告计数(英文 \"Ad 1 of 2\" 归一后同形)")
        expectEqual(YouTubeMusicAdProbe.parse("1|1|0|2/1|")?.adSlot, nil,
                    "广告计数: 总数在前的写法(日韩「2件中1件目」)解成 2/1 → 被挡掉,宁缺毋错")

        // ①-c 补不补、补成什么(纯函数,三条同时成立才补)。
        let song = YouTubeMusicAdProbe.Reading(verdict: .song, strongAd: false, album: "Already Gone")
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "", reading: song), "Already Gone",
                    "专辑补齐: 上游报空 + 判定是歌 + 探针有值 → 补上")
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: nil, reading: song), "Already Gone",
                    "专辑补齐: 上游是 nil 同样算空")
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "   ", reading: song), "Already Gone",
                    "专辑补齐: 上游全是空白同样算空")
        // 上游报了就一律不动 —— 探针只补缺,不做纠正。第二首起 MediaSession 自己有专辑名,
        // 那份是权威(而页面 byline 在换歌那一瞬间可能还停在上一首)。
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "The Essential Michael Jackson", reading: song), nil,
                    "专辑补齐: 上游已经有专辑名 → 一个字都不动")
        // 广告不补:广告没有专辑,而广告期间页面 byline 读到的多半是上一首歌的残留,
        // 补上去等于给广告安一个别人的专辑名。
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "", reading: YouTubeMusicAdProbe.Reading(verdict: .ad, strongAd: true, album: "Already Gone")),
                    nil, "专辑补齐: 判定是广告 → 不补(byline 上那个多半是上一首的残留)")
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "", reading: nil), nil, "专辑补齐: 还没探到 → 不补")
        expectEqual(YouTubeMusicAdProbe.albumPatch(reported: "", reading: YouTubeMusicAdProbe.Reading(verdict: .song, strongAd: false, album: "  ")), nil,
                    "专辑补齐: 探针读到的是空白 → 不补,别把专辑名写成一串空格")

        // ② JS 源码里不许出现双引号。它整段要嵌进 AppleScript 的双引号字符串,而
        //    `execute … javascript` 会把返回值里已有的双引号**真的**转义成反斜杠(不是显示
        //    转义),整段被二次转义之后拿去比 contains 会稳定判 false —— 这是
        //    BrowserPositionProbe.youtubeMusicScript 为此放弃 JSON.stringify 的同一个坑。
        expectEqual(YouTubeMusicAdProbe.probeJS.contains("\""), false,
                    "广告判据: JS 源码不含双引号(嵌进 AppleScript 会被二次转义打坏)")
        // 反斜杠同理(Spotify 侧一直钉着这条,YT 侧补上):整段嵌在 AppleScript 的
        // 双引号串里,反斜杠是那边的转义字符。这条守卫正是广告计数那个正则必须写成
        // `new RegExp('[0-9]+ */ *[0-9]+')` 而不是正则字面量的原因。
        expectEqual(YouTubeMusicAdProbe.probeJS.contains("\\"), false,
                    "广告判据: JS 源码不含反斜杠(AppleScript 的转义字符)")

        // ③ 三个信号一个都不能少 —— 少一个就是悄悄削弱了判据,而且不会有任何报错。
        // `slotEl` / `new RegExp` 是加的广告计数那一段(第四段),少了它界面上
        // 「广告中 · 1/2」的中间那截就永远不显示,而且不会有任何报错。
        for marker in ["ad-showing", "ytp-ad-badge", "YouTube Music", "NOTFOUND",
                       "slotEl", "new RegExp", "'|' + slot + '|'",
                       // 语言无关那两步缺一不可:先剔时间样式(否则「0:20」里的数字会被
                       // 当成一对),再抓「整数+非数字+整数」(否则只认得斜杠写法)。
                       "[0-9]+:[0-9]+", "([0-9]+)[^0-9]{1,12}([0-9]+)"] {
            expectEqual(YouTubeMusicAdProbe.probeJS.contains(marker), true, "广告判据: JS 里必须有 \(marker)")
        }

    }


    // ---- Spotify 网页版广告:问页面 ----
    //
    // 起因:原生 Spotify 的广告一直能显示「广告中」,而**浏览器里的** Spotify 广告会让整个
    // UI 塌 30 秒(菜单栏收回小图标、灵动岛/悬浮窗消失)。根因是它的字段形状是
    // `title="广告" artist="" album=""` —— **artist 为空**,在
    // `MediaControlClient.trustedPlaybackRejected` 里那道"歌手名为空一律丢"的短路之前就死了,
    // 页面复核根本轮不到(YT Music 广告的 artist 是广告主频道名、非空,所以走得到)。
    //
    // 判据来自现场抓的对照样本(Safari + open.spotify.com,同一张专辑连播):
    //   4 次歌曲态(三年二班 / 東風破 / 妳聽得到 / 同一種調調) → 0|0|0|0
    //   6 次广告态(跨 3 条连续广告,Uber「第 1 个,共 3 个」) → 1|1|1|1
    do {

        // ① 判定表。四个 data-testid 任一命中即广告(留冗余:Spotify 改掉其中一两个还能认)。
        expectEqual(SpotifyWebAdProbe.parse("1|1|1|1"), .ad, "Spotify 广告判据: 真实广告样本(四条全中)判成广告")
        expectEqual(SpotifyWebAdProbe.parse("0|0|0|0"), .song, "Spotify 广告判据: 真实歌曲样本(四条全灭)判成歌")
        expectEqual(SpotifyWebAdProbe.parse("1|0|0|0"), .ad, "Spotify 广告判据: 只有 ad-controls 命中也算广告")
        expectEqual(SpotifyWebAdProbe.parse("0|1|0|0"), .ad, "Spotify 广告判据: 只有广告副标题命中也算广告")
        expectEqual(SpotifyWebAdProbe.parse("0|0|1|0"), .ad, "Spotify 广告判据: 只有倒计时命中也算广告")
        expectEqual(SpotifyWebAdProbe.parse("0|0|0|1"), .ad, "Spotify 广告判据: 只有广告主链接命中也算广告")
        // 形状不认识一律 nil ——**不猜**,让调用方 fail-closed。
        for raw in ["NOTFOUND", "", "   \n", "1|0|0", "1|0|0|0|0", "1|x|0|0", "true|false|false|false"] {
            expectEqual(SpotifyWebAdProbe.parse(raw), nil,
                        "Spotify 广告判据: 形状不认识时不做推断(\(raw.debugDescription))")
        }
        expectEqual(SpotifyWebAdProbe.parse("\"1|1|1|1\""), .ad, "Spotify 广告判据: 脱掉 AppleScript 多包的引号")
        expectEqual(SpotifyWebAdProbe.parse("\"0|0|0|0\"\n"), .song, "Spotify 广告判据: 脱引号+换行")

        // ② 出口。 跟 YT Music 那个闸**少一个出口**:走到这条路上的播放本来就要被丢掉
        //    (歌手名为空),判定说"是歌"也不能让它变成一首可采纳的歌 —— 一首真歌不会没有
        //    歌手名,那多半是别的网页音频。所以这里只回答"要不要作为广告放行"。
        expectEqual(SpotifyWebAdProbe.gate(verdict: .ad), .acceptAsAd, "Spotify 广告闸: 判定是广告 → 放行并标成广告")
        expectEqual(SpotifyWebAdProbe.gate(verdict: .song), .reject, "Spotify 广告闸: 判定是歌 → 照旧丢掉")
        // fail-closed 的方向:最坏是"广告仍然让 UI 塌一下"(改动前的样子),不是"在真歌上
        // 贴广告标签"。
        expectEqual(SpotifyWebAdProbe.gate(verdict: nil), .reject,
                    "Spotify 广告闸: 还没探到 → fail-closed,维持改动前的行为")

        // ③ 值不值得去问页面。 这道门同时把 YT Music 探针的领地(artist 非空)挡在外面 ——
        //    不然配对了两个平台的浏览器每一轮要背两次 osascript 往返。
        expectEqual(SpotifyWebAdProbe.fieldShapeNeedsProbe(title: "广告", artist: ""), true,
                    "Spotify 探测门槛: 标题非空 + 歌手为空(广告的真实形状)→ 值得问")
        expectEqual(SpotifyWebAdProbe.fieldShapeNeedsProbe(title: "广告", artist: "   "), true,
                    "Spotify 探测门槛: 歌手全空白同样算空")
        expectEqual(SpotifyWebAdProbe.fieldShapeNeedsProbe(title: "某首歌", artist: "周杰倫"), false,
                    "Spotify 探测门槛: 歌手非空 → 那是 YT Music 探针的领地,不重复发 AppleEvent")
        expectEqual(SpotifyWebAdProbe.fieldShapeNeedsProbe(title: "", artist: ""), false,
                    "Spotify 探测门槛: 连标题都没有 → 没什么可确认的")
        expectEqual(SpotifyWebAdProbe.fieldShapeNeedsProbe(title: nil, artist: nil), false,
                    "Spotify 探测门槛: 全 nil → 不问")

        // ④ JS 源码里不许出现双引号(整段要嵌进 AppleScript 的双引号字符串),也不许出现
        //    反斜杠(那是 AppleScript 那边的转义字符)。同 YT Music 那条纪律。
        expectEqual(SpotifyWebAdProbe.probeJS.contains("\""), false, "Spotify 广告判据: JS 里不许有双引号")
        expectEqual(SpotifyWebAdProbe.probeJS.contains("\\"), false, "Spotify 广告判据: JS 里不许有反斜杠")
        // **绝不能用子串匹配 `[data-testid*=ad]`**:歌曲态里就有 `add-button`(含 "ad"),
        //    会稳定误判成广告。这条机械闸钉住"只用精确匹配"。
        expectEqual(SpotifyWebAdProbe.probeJS.contains("*="), false,
                    "Spotify 广告判据: 不许用 CSS 子串匹配(add-button 会把歌曲误判成广告)")
        for marker in ["now-playing-widget]", "now-playing-widget-v2]", "ad-controls", "context-item-info-ad-subtitle",
                       "ad-countdown-timer", "ad-link", "NOTFOUND"] {
            expectEqual(SpotifyWebAdProbe.probeJS.contains(marker), true, "Spotify 广告判据: JS 里要有 \(marker)")
        }

    }
    // ---- 「发现新播放器」判据(现象是「没有通知机制」)----
    //
    // 两层:shouldOffer 是**卡片和通知共用**的(判据下沉到 Core 就是为了不让两边各抄一份),
    // shouldAnnounce 在它之上加通知专属的四条。任一条松了就会变成骚扰或者「点了没反应」。
    do {
        let now = Date()
        func offer(bundle: String = "com.google.Chrome", artist: String = "华晨宇",
                   album: String = "异类", age: TimeInterval = 0, auto: Bool = true,
                   accepted: Set<String> = []) -> Bool {
            UnknownPlayerAlert.shouldOffer(bundleID: bundle, artist: artist, album: album,
                          observedAt: now.addingTimeInterval(-age), isAutoDetect: auto, now: now,
                          isAccepted: { accepted.contains($0) })
        }
        // 原案
        expectEqual(offer(), true, "发现新播放器: 用户报的原案该提议信任")
        // ① 只在「自动识别」下
        expectEqual(offer(auto: false), false, "发现新播放器: 选了具体播放器时不提议")
        // ② 陈旧观察不提议(窗口跟设置页同一个数)
        expectEqual(offer(age: 14), true, "发现新播放器: 14 秒内算新鲜")
        expectEqual(offer(age: 16), false, "发现新播放器: 超过 15 秒的观察不提议")
        expectEqual(UnknownPlayerAlert.freshWindow, 15, "发现新播放器: 陈旧窗口必须是 15 秒(跟设置页对齐)")
        // ③ 歌手名和专辑名都非空,**trim 后**判空 —— 卡片原来写裸 isEmpty 是个既有 bug
        expectEqual(offer(album: ""), false, "发现新播放器: 专辑名空(YouTube 视频形状)不提议")
        expectEqual(offer(artist: ""), false, "发现新播放器: 歌手名空不提议")
        expectEqual(offer(album: "   "), false, "发现新播放器: 专辑名只有空白也算空(trim)")
        expectEqual(offer(artist: " \t "), false, "发现新播放器: 歌手名只有空白也算空(trim)")
        // ④ 已被接受的不提议
        expectEqual(offer(accepted: ["com.google.Chrome"]), false, "发现新播放器: 已信任的不提议")
        expectEqual(offer(bundle: ""), false, "发现新播放器: 空 bundle id 不提议")
        expectEqual(offer(bundle: "  "), false, "发现新播放器: 只有空白的 bundle id 不提议")
        expectEqual(offer(age: -5), true, "发现新播放器: 时钟回拨当新鲜,宁可多提示")
        // 内置播放器一律不提议(走真实的 isAccepted,名单传空)
        for player in PlaybackPlayer.allCases where player != .auto {
            expectEqual(UnknownPlayerAlert.shouldOffer(bundleID: player.bundleIdentifier, artist: "PRINCE",
                                      album: "Dirty Mind", observedAt: now, isAutoDetect: true,
                                      now: now,
                                      isAccepted: { TrustedPlayers.isAccepted($0, trusted: [:]) }),
                        false, "发现新播放器: 内置播放器不提议(\(player.rawValue))")
        }
        // ---- Safari 的媒体代理进程----
        // 实测撞上的断层:「网页播放器」卡里配对了 Safari(配对会把 com.apple.Safari 写进
        // 信任列表),可真播起来 MediaRemote 上报的是 com.apple.WebKit.GPU,不在名单里 →
        // 整条播放不被采纳,同时"发现未知播放器"卡还跳出来要用户再信任一个看不懂的 bundle id。
        do {
            let webkit = "com.apple.WebKit.GPU"
            let safari = "com.apple.Safari"
            expectEqual(TrustedPlayers.isAccepted(webkit, trusted: [safari: "Safari"]), true,
                        "Safari 代理: 信任了 Safari,它的 WebKit 媒体进程也该被采纳")
            expectEqual(TrustedPlayers.isAccepted(webkit, trusted: [:]), false,
                        "Safari 代理: 没信任 Safari 时不能凭空放行(别名不是白名单)")
            expectEqual(TrustedPlayers.isAccepted(webkit, trusted: ["com.google.Chrome": "Chrome"]),
                        false, "Safari 代理: 信任别的浏览器不能顺带放行 WebKit 进程")
            // 别名是单向的:信任代理进程不等于信任 Safari 本身
            expectEqual(TrustedPlayers.isAccepted(safari, trusted: [webkit: ""]), false,
                        "Safari 代理: 别名单向 —— 信任了代理进程不代表 Safari 本身被信任")
            expectEqual(TrustedPlayers.mediaProxyOwner(of: webkit), safari,
                        "Safari 代理: 宿主反查")
            expectEqual(TrustedPlayers.mediaProxyOwner(of: "com.google.Chrome"), nil,
                        "Safari 代理: Chromium 系报的是自己的 bundle id,不该在这张表里")
            // **跨层不变量**:别名一旦生效,"发现未知播放器"那张卡必须同时不再提议它 ——
            // 那张卡的判据就是 !isAccepted,两者绑在一起,将来任一边单独改都会红。
            expectEqual(UnknownPlayerAlert.shouldOffer(bundleID: webkit, artist: "Musiq Soulchild",
                                      album: "Juslisen", observedAt: now, isAutoDetect: true,
                                      now: now,
                                      isAccepted: { TrustedPlayers.isAccepted($0, trusted: [safari: "Safari"]) }),
                        false, "Safari 代理: 信任 Safari 之后不该再提议信任 WebKit 进程")
            expectEqual(UnknownPlayerAlert.shouldOffer(bundleID: webkit, artist: "Musiq Soulchild",
                                      album: "Juslisen", observedAt: now, isAutoDetect: true,
                                      now: now,
                                      isAccepted: { TrustedPlayers.isAccepted($0, trusted: [:]) }),
                        true, "Safari 代理: 没信任 Safari 时仍然该提议(兜底通路不能被别名吃掉)")

            // ---- TrustedPlayers.isTrusted(播放器多选后新增)----
            // 只回答"信任"这一半(不含五个内置播放器),供"选中了具体播放器但没勾自动识别"
            // 这条路径用(MediaControlClient.fetchMultiSelectedSnapshot/artworkBundleIDMatches、
            // 以及 isAccepted 内部现在也委托给它,不重复实现)——最典型场景是「网页播放器」卡
            // 配对的浏览器,配对这个动作跟"选没选自动识别"是两件独立的事。
            expectEqual(TrustedPlayers.isTrusted("com.google.Chrome", trusted: ["com.google.Chrome": "Chrome"]),
                        true, "isTrusted: 信任列表里的 bundle id 该被认")
            expectEqual(TrustedPlayers.isTrusted("com.apple.Safari", trusted: [:]),
                        false, "isTrusted: 没信任过的 bundle id 不该被认")
            expectEqual(TrustedPlayers.isTrusted(PlaybackPlayer.qqMusic.bundleIdentifier, trusted: [:]),
                        false, "isTrusted: 只回答信任这一半,内置播放器不该被它认下来(那是 isAccepted 的职责)")
            expectEqual(TrustedPlayers.isTrusted(webkit, trusted: [safari: "Safari"]),
                        true, "isTrusted: 信任 Safari 之后,它的媒体代理进程也该经别名表被认")
            expectEqual(TrustedPlayers.isTrusted(nil, trusted: [safari: "Safari"]),
                        false, "isTrusted: nil bundle id 不该崩、也不该被认")
            expectEqual(TrustedPlayers.isTrusted("", trusted: [safari: "Safari"]),
                        false, "isTrusted: 空字符串 bundle id 不该被认")
        }

        // ---- 浏览器网页应用(Chrome / Edge / Brave 安装为 App 的 YouTube Music、Spotify)----
        // 系统报的是壳的 bundle id `<浏览器>.app.<32 位 a–p>`;登记过平台的默认就认、按宿主浏览器里的网页版对待。
        // 规则跟引擎 parseBrowserWebApp 同一套(browserwebapp_test.go 有对称的断言)。
        do {
            let ytmID = "cinhimbnkkaeohfgghhklpknlkffjgod"
            let spID = "pjibgclleladliembfgfagdaldikeohf"
            let unknownID = "abcdefghijklmnopabcdefghijklmnop"
            let parseCases: [(String, String?, String?)] = [
                ("com.google.Chrome.app.\(ytmID)", "com.google.Chrome", ytmID),
                ("com.microsoft.edgemac.app.\(ytmID)", "com.microsoft.edgemac", ytmID),
                ("com.brave.Browser.app.\(spID)", "com.brave.Browser", spID),
                ("com.google.Chrome.canary.app.\(ytmID)", "com.google.Chrome.canary", ytmID),
                ("com.google.Chrome.app.Profile-1-\(ytmID)", "com.google.Chrome", ytmID),
                ("com.google.Chrome.app.Default-\(ytmID)", "com.google.Chrome", ytmID),
                ("com.google.Chrome.app.\(unknownID)", "com.google.Chrome", unknownID),
                ("com.google.Chrome", nil, nil),
                ("com.google.Chrome.app.", nil, nil),
                ("com.google.Chrome.app.\(ytmID.dropFirst())", nil, nil),
                ("com.google.Chrome.app.x\(ytmID)", nil, nil),
                ("com.google.Chrome.app.a.b-\(ytmID)", nil, nil),
                ("com.google.Chrome.app.q\(ytmID.dropFirst())", nil, nil),
                ("com.google.Chrome.app.C\(ytmID.dropFirst())", nil, nil),
                (".app.\(ytmID)", nil, nil),
                ("com.google.Chrome..app.\(ytmID)", nil, nil),
                ("com.google.Chrome.app.\(ytmID).helper", nil, nil),
                ("com.google.Chrome.app.Profile 1-\(ytmID)", nil, nil),
                ("com.google.Chrome.application.\(ytmID)", nil, nil),
                ("com.google.Chrome.app.\(ytmID)\(ytmID)", nil, nil),
            ]
            for (id, host, appID) in parseCases {
                let s = W.parse(id)
                expectEqual(s?.hostBundleID, host, "网页应用: 拆 \(id) 的宿主")
                expectEqual(s?.appID, appID, "网页应用: 拆 \(id) 的应用 id")
            }
            expectEqual(W.parse(nil) == nil, true, "网页应用: nil 不崩")

            expectEqual(W.platformID(of: "com.google.Chrome.app.\(ytmID)"), "youtubeMusic", "网页应用: YouTube Music")
            expectEqual(W.platformID(of: "com.brave.Browser.app.Profile-3-\(spID)"), "spotifyWeb", "网页应用: Spotify")
            expectEqual(W.platformID(of: "com.google.Chrome.app.\(unknownID)"), nil, "网页应用: 没登记的应用不认平台")
            expectEqual(W.platformID(of: "com.google.Chrome"), nil, "网页应用: 浏览器本体不是网页应用")
            let platformIDs = Set(BrowserPositionProbe.supportedPlatforms.map(\.id))
            expectEqual(Set(W.platformByAppID.values).isSubset(of: platformIDs), true,
                        "网页应用: 登记表里的平台都是「网页版」卡的平台")
            expectEqual(W.platformByAppID.count, 2, "网页应用: 只登记 YouTube Music 和 Spotify")

            // 宿主:壳声明的优先,读不到用 bundle id 前半段。没装的壳问不到 Info.plist,退回前半段。
            let shortcut = W.Shortcut(hostBundleID: "com.google.Chrome", appID: ytmID)
            expectEqual(W.resolvedHost(shortcut, declaredHost: "com.google.Chrome.canary"), "com.google.Chrome.canary",
                        "网页应用: 壳的 CrBundleIdentifier 为准")
            expectEqual(W.resolvedHost(shortcut, declaredHost: nil), "com.google.Chrome", "网页应用: 读不到 Info.plist 用前半段")
            expectEqual(W.resolvedHost(shortcut, declaredHost: "  "), "com.google.Chrome", "网页应用: 空白声明当没写")
            let fakeHost = "com.example.lyrimuse-selftest-\(ProcessInfo.processInfo.processIdentifier)"
            expectEqual(W.host(of: "\(fakeHost).app.\(ytmID)"), fakeHost, "网页应用: 宿主")
            expectEqual(W.host(of: "\(fakeHost).app.\(unknownID)"), nil, "网页应用: 没登记的应用不换宿主")
            expectEqual(TrustedPlayers.mediaProxyOwner(of: "\(fakeHost).app.Profile-1-\(spID)"), fakeHost,
                        "网页应用: 代理表查不到时换成宿主浏览器")
            expectEqual(BrowserPositionProbe.probeTargetBundleID(forReported: "\(fakeHost).app.\(unknownID)"),
                        "\(fakeHost).app.\(unknownID)", "网页应用: 没登记的原样返回")

            // 默认就认,不用手动信任;没登记的网页应用照旧当未知 App。
            let pwa = "com.google.Chrome.app.\(ytmID)"
            let unknownPWA = "com.google.Chrome.app.\(unknownID)"
            expectEqual(TrustedPlayers.isTrusted(pwa, trusted: [:]), true, "网页应用: 不用手动信任")
            expectEqual(TrustedPlayers.isAccepted(pwa, trusted: [:]), true, "网页应用: 自动识别下认")
            expectEqual(TrustedPlayers.isAccepted(unknownPWA, trusted: [:]), false, "网页应用: 没登记的不认")
            expectEqual(TrustedPlayers.isAccepted(unknownPWA, trusted: ["com.google.Chrome": "Chrome"]), false,
                        "网页应用: 信任了宿主浏览器不顺带放行没登记的网页应用")
            // 「这不是一首歌」守卫照旧管它:专辑名空要复核。
            expectEqual(TrustedPlayers.notASong(bundleID: pwa, artist: "KAO Hong Kong", album: "", trusted: [:]), true,
                        "网页应用: 专辑名空照旧交给广告复核")
            expectEqual(TrustedPlayers.notASong(bundleID: pwa, artist: "周杰倫", album: "葉惠美", trusted: [:]), false,
                        "网页应用: 歌手专辑都有就是歌")
            expectEqual(UnknownPlayerAlert.shouldOffer(bundleID: pwa, artist: "周杰倫", album: "葉惠美", observedAt: now, isAutoDetect: true,
                                      now: now, isAccepted: { TrustedPlayers.isAccepted($0, trusted: [:]) }),
                        false, "网页应用: 已经认下的不弹「发现未知播放器」")
            expectEqual(MediaControlClient.focusFallbackTarget(forBundleID: pwa, trusted: [:]) == nil, true,
                        "网页应用: 焦点被占时不直接问它(按浏览器算)")

            // 设置页扫本机装了哪些:只看 `*.localized` 目录里的 .app,读壳的 Info.plist。
            let root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("lyrimuse-selftest-webapps-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
            func shim(_ folder: String, _ name: String, _ info: [String: String]) {
                let contents = root.appendingPathComponent(folder).appendingPathComponent(name).appendingPathComponent("Contents")
                _ = FileIO.createDirectory(contents)
                if let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0) {
                    _ = FileIO.write(data, to: contents.appendingPathComponent("Info.plist"))
                }
            }
            shim("Chrome Apps.localized", "YouTube Music.app",
                 ["CFBundleIdentifier": "com.google.Chrome.app.\(ytmID)", "CrBundleIdentifier": "com.google.Chrome"])
            shim("Chrome Apps.localized", "Other.app", ["CFBundleIdentifier": "com.google.Chrome.app.\(unknownID)"])
            shim("Chrome Canary Apps.localized", "Spotify.app",
                 ["CFBundleIdentifier": "com.google.Chrome.canary.app.Profile-1-\(spID)", "CrBundleIdentifier": "com.google.Chrome.canary"])
            shim("Edge Apps.localized", "Spotify.app", ["CFBundleIdentifier": "com.microsoft.edgemac.app.\(spID)"])
            shim("Loose", "YouTube Music.app", ["CFBundleIdentifier": "com.microsoft.edgemac.app.\(ytmID)"])
            let installed = W.installed(in: root)
            expectEqual(installed.map(\.bundleID), ["com.google.Chrome.app.\(ytmID)",
                                                     "com.google.Chrome.canary.app.Profile-1-\(spID)",
                                                     "com.microsoft.edgemac.app.\(spID)"],
                        "网页应用: 只认 .localized 目录里登记过的壳")
            expectEqual(installed.map(\.hostBundleID), ["com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac"],
                        "网页应用: 宿主按壳声明的算,没声明用前半段")
            expectEqual(W.hostsByPlatform(installed),
                        ["youtubeMusic": ["com.google.Chrome"], "spotifyWeb": ["com.google.Chrome.canary", "com.microsoft.edgemac"]],
                        "网页应用: 按平台归拢宿主")
            expectEqual(W.installed(in: root.appendingPathComponent("missing")).isEmpty, true, "网页应用: 目录不在不崩")
            _ = FileIO.remove(root)
        }

        // **跨层不变量**:凡是我们提议信任的,用户点下去一定真的生效 ——
        // 把判据和 TrustedPlayers.notASong 永久绑在一起,将来任何一边单独改都会红
        expectEqual(TrustedPlayers.notASong(bundleID: "com.google.Chrome", artist: "华晨宇",
                                            album: "异类",
                                            trusted: ["com.google.Chrome": ""]),
                    false, "发现新播放器: 提议信任的样本必须过得了 notASong 守卫")
        // 反向:Arc 放 YouTube 那份真实样本(artist=频道名、album 空)不该被提议
        expectEqual(offer(bundle: "company.thebrowser.Browser", artist: "Dream in reality",
                          album: ""), false, "发现新播放器: Arc YouTube 真实样本不提议")

        // ---- 第二层:通知专属 ----
        func announce(bundle: String = "com.google.Chrome", accepted: Set<String> = [],
                      hasName: Bool = true, stableFor: TimeInterval = 10, hits: Int = 5,
                      log: [String: UnknownPlayerAlert.AnnounceLog] = [:], at: Date = now) -> Bool {
            UnknownPlayerAlert.shouldAnnounce(bundleID: bundle, artist: "华晨宇", album: "异类", observedAt: at,
                             isAutoDetect: true, now: at,
                             isAccepted: { accepted.contains($0) },
                             hasDisplayName: hasName, stableFor: stableFor, stableHits: hits,
                             log: log)
        }
        expectEqual(announce(), true, "通知: 稳定 10 秒的新播放器该弹")
        // ⑤ 静音名单 —— 只影响"要不要弹",不影响"能不能信任"
        expectEqual(announce(bundle: "com.apple.podcasts"), false, "通知: 播客不弹(会被当歌打卡)")
        expectEqual(announce(bundle: "com.tencent.xinWeChat"), false, "通知: 微信不弹")
        expectEqual(UnknownPlayerAlert.mutedForAnnounce.contains("com.apple.Safari"), false,
                    "通知: Safari 不在静音名单(放网页音乐跟 Chrome 一样正当)")
        // 静音名单**不**收窄卡片那一层
        expectEqual(UnknownPlayerAlert.shouldOffer(bundleID: "com.apple.podcasts", artist: "某节目", album: "某季",
                                  observedAt: now, isAutoDetect: true, now: now,
                                  isAccepted: { _ in false }),
                    true, "通知: 静音名单里的 App 卡片照旧提议(想信任的人点得到)")
        // ⑥ 反查不到 App 名的不弹
        expectEqual(announce(hasName: false), false, "通知: 反查不到 App 名的不弹")
        // ⑦ 稳定性:时长和次数都要够
        expectEqual(announce(stableFor: 5.9), false, "通知: 稳定不足 6 秒不弹")
        expectEqual(announce(hits: 2), false, "通知: 观察不足 3 次不弹")
        expectEqual(announce(stableFor: 6, hits: 3), true, "通知: 刚好 6 秒 3 次就弹")
        expectEqual(UnknownPlayerAlert.stableWindow, 6, "通知: 稳定窗口 6 秒")
        expectEqual(UnknownPlayerAlert.stableHitsNeeded, 3, "通知: 稳定次数 3")
        // ⑧ 次数上限与冷却
        let day = UnknownPlayerAlert.announceCooldown
        expectEqual(announce(log: ["com.google.Chrome": .init(count: 1, lastAt: now)]), false,
                    "通知: 刚提醒过,冷却期内不再弹")
        expectEqual(announce(log: ["com.google.Chrome": .init(count: 1, lastAt: now - day)],
                             at: now), true, "通知: 隔了一天可以再弹")
        expectEqual(announce(log: ["com.google.Chrome": .init(count: 3, lastAt: now - day * 9)]),
                    false, "通知: 提醒满 3 次后永久停")
        expectEqual(UnknownPlayerAlert.maxAnnounces, 3, "通知: 上限 3 次(专注模式下可能一次都没看见)")
        expectEqual(announce(log: ["com.other.app": .init(count: 3, lastAt: now)]), true,
                    "通知: 别的 App 提醒满了不影响这个")
        // 已信任的一律不弹(第一层就挡住了)
        expectEqual(announce(accepted: ["com.google.Chrome"]), false, "通知: 已信任的不弹")

        // ---- 灵动岛那一层----
        //
        // 被动提示(左耳换图标 + 空闲面板变体)的判据是 qualifiesForAnnounce = ⑤⑥⑦、不看 ⑧;
        // shouldAnnounce 必须恒等于 qualifies && ⑧ —— 两者同源是"通知里的逻辑加到灵动岛"这句话的字面要求。
        func qualifies(bundle: String = "com.google.Chrome", accepted: Set<String> = [],
                       hasName: Bool = true, stableFor: TimeInterval = 10, hits: Int = 5) -> Bool {
            UnknownPlayerAlert.qualifiesForAnnounce(bundleID: bundle, artist: "华晨宇", album: "异类", observedAt: now,
                                   isAutoDetect: true, now: now, isAccepted: { accepted.contains($0) },
                                   hasDisplayName: hasName, stableFor: stableFor, stableHits: hits)
        }
        expectEqual(qualifies(), true, "灵动岛提示: 稳定 10 秒的新播放器该挂上")
        expectEqual(qualifies(bundle: "com.apple.podcasts"), false,
                    "灵动岛提示: 播客不挂(跟通知同一份静音名单,用户对播客定了「不处理」)")
        expectEqual(qualifies(hasName: false), false, "灵动岛提示: 反查不到 App 名的不挂(标题只能摆 bundle id)")
        expectEqual(qualifies(stableFor: 5.9), false, "灵动岛提示: 稳定不足 6 秒不挂(左耳图标不能为焦点抖动来回换)")
        expectEqual(qualifies(hits: 2), false, "灵动岛提示: 观察不足 3 次不挂")
        expectEqual(qualifies(accepted: ["com.google.Chrome"]), false, "灵动岛提示: 已信任的不挂")
        // 不看 ⑧:提醒满 3 次、冷却期内,被动提示照样挂着 —— 它不打扰人
        expectEqual(announce(log: ["com.google.Chrome": .init(count: 3, lastAt: now)]), false,
                    "灵动岛提示: 对照组 —— 同一状态下通知已经不弹了")
        expectEqual(qualifies(), true, "灵动岛提示: 提醒记录满了被动提示照样挂着(不受次数 / 冷却限制)")
        // 同源不变量:shouldAnnounce == qualifies && ⑧,四种组合逐一对
        for (logged, expectedAnnounce) in [(false, true), (true, false)] {
            let log: [String: UnknownPlayerAlert.AnnounceLog] = logged ? ["com.google.Chrome": .init(count: 1, lastAt: now)] : [:]
            expectEqual(announce(log: log), qualifies() && expectedAnnounce,
                        "灵动岛提示: shouldAnnounce 恒等于 qualifies && 记录允许(logged=\(logged))")
        }
        expectEqual(announce(bundle: "com.apple.podcasts") || qualifies(bundle: "com.apple.podcasts"), false,
                    "灵动岛提示: 静音名单两层一起挡")
        // 主动提醒时长:读两行字 + 挪光标点一下的余量;跟横幅那 1.4s 不是一档
        expectEqual(UnknownPlayerAlert.notchAlertDuration, 8, "灵动岛提示: 主动提醒撑开 8 秒")
        // 「正在放:歌手 - 歌名」拼法,通知正文与灵动岛第二行共用
        expectEqual(UnknownPlayerAlert.nowPlayingDescription(artist: "热可可", title: "28. 对话行烟烟"), "热可可 - 28. 对话行烟烟",
                    "正在放: 歌手 - 歌名")
        expectEqual(UnknownPlayerAlert.nowPlayingDescription(artist: "", title: "只有歌名"), "只有歌名", "正在放: 缺歌手只写歌名")
        expectEqual(UnknownPlayerAlert.nowPlayingDescription(artist: "  ", title: " "), nil, "正在放: 两段都空给 nil(调用方退回 bundle id)")
        expectEqual(UnknownPlayerAlert.nowPlayingDescription(artist: " 歌手 ", title: "歌名 "), "歌手 - 歌名", "正在放: 两端空白去掉")
    }

    // ---- 「默认展示名单」≠「支持名单」 ----
    // `knownBrowserBundleIDs` 只决定「+」菜单默认列谁;能不能驱动由 `family(forBundleID:)` 说了算。
    // 02 章决策 253。
    do {
        let arc = "company.thebrowser.Browser"
        expectEqual(BrowserAutomationPermission.family(forBundleID: arc), .chromium,
                    "浏览器适配: Arc 判成 Chromium 系")
        let expectedOrder = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", arc, "com.apple.Safari",
                             "com.vivaldi.Vivaldi", "com.ardia.browser", "com.citrolabs.ego.lite", "ai.perplexity.comet",
                             "com.naver.Whale", "at.studio.AsideBrowser"]
        expectEqual(BrowserAutomationPermission.knownBrowserBundleIDs, expectedOrder,
                    "浏览器默认名单: Chrome / Edge / Brave / Arc / Safari / Vivaldi / Ardia / ego lite / Comet / Whale / Aside,按这个顺序默认展示")
        // 新增的六个:判成 Chromium 系(驱得动、读得到网页),而且都不属于「读不到网页」那一类。
        for id in ["com.vivaldi.Vivaldi", "com.ardia.browser", "com.citrolabs.ego.lite", "ai.perplexity.comet",
                   "com.naver.Whale", "at.studio.AsideBrowser"] {
            expectEqual(BrowserAutomationPermission.family(forBundleID: id), .chromium, "浏览器适配: \(id) 判成 Chromium 系")
            expectEqual(BrowserAutomationPermission.blocksPageReading(bundleID: id), false, "浏览器适配: \(id) 读得到网页")
        }
        // Ardia 走自己那本脚本字典(标签页类 DiaT),不是通用 Chromium 的 CrTb;Vivaldi 等其余五个走通用 Chromium。
        expectEqual(AppleEventBrowser.dictionary(bundleID: "com.ardia.browser", family: .chromium).tabClass, "DiaT",
                    "浏览器适配: Ardia 用 DiaT 标签页类")
        expectEqual(AppleEventBrowser.dictionary(bundleID: "com.vivaldi.Vivaldi", family: .chromium).tabClass, "CrTb",
                    "浏览器适配: Vivaldi 用通用 Chromium 标签页类 CrTb")
        // 默认列出来的每一个都必须判得出引擎族,否则菜单里选得到、选完却驱不动。
        for id in BrowserAutomationPermission.knownBrowserBundleIDs {
            expectEqual(BrowserAutomationPermission.family(forBundleID: id) != nil, true,
                        "浏览器默认名单: \(id) 必须判得出引擎族")
        }
        // Brave 是实测登记过的 Chromium 系(脚本字典 CrSuExJa、pref key 同名、Preferences 路径两层厂商目录)。
        expectEqual(BrowserAutomationPermission.family(forBundleID: "com.brave.Browser"), .chromium,
                    "浏览器适配: Brave 判成 Chromium 系")
        // Firefox 这类没提供脚本命令的浏览器照旧判不出来 —— 反向锚点,证明上面那条不是"什么都返回 chromium"。
        expectEqual(BrowserAutomationPermission.family(forBundleID: "org.mozilla.firefox"), nil,
                    "浏览器适配: 没提供脚本命令的浏览器仍应判不出引擎族")

        // 每个内置浏览器的手动开关指引各不相同(带各自的名字 / 路径),不走 default 那条兜底。
        let settingsView = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/SettingsView.swift"), encoding: .utf8)) ?? ""
        let hintBody = sourceBody("private func browserManualEnableHint(bundleID: String) -> String {", in: settingsView)
        var hintLiterals: [String] = []
        for id in ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.apple.Safari",
                   "com.vivaldi.Vivaldi", "com.ardia.browser", "com.citrolabs.ego.lite", "ai.perplexity.comet",
                   "com.naver.Whale", "at.studio.AsideBrowser"] {
            guard let caseRange = hintBody.range(of: "case \"\(id)\":"),
                  let open = hintBody.range(of: "L10n.t(\"", range: caseRange.upperBound..<hintBody.endIndex),
                  let close = hintBody.range(of: "\")", range: open.upperBound..<hintBody.endIndex) else {
                expectEqual(false, true, "浏览器指引: \(id) 要有自己的一条 case")
                continue
            }
            hintLiterals.append(String(hintBody[open.upperBound..<close.lowerBound]))
        }
        expectEqual(Set(hintLiterals).count, hintLiterals.count, "浏览器指引: 每个内置浏览器的指引各不相同")
        expectEqual(hintLiterals.count, 11, "浏览器指引: 十一个内置浏览器各有一条指引")
    }

    // ---- 不让外部读网页的浏览器(Dia、Opera 三款) ----
    do {
        let unreadable = ["company.thebrowser.dia", "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.operasoftware.OperaAir"]
        let other = "me.yudaotor.lyrimuse.selftest-chromium"
        for id in unreadable {
            expectEqual(BrowserAutomationPermission.knownBrowserBundleIDs.contains(id), false, "读不到网页: \(id) 不在默认名单里")
            expectEqual(BrowserAutomationPermission.blocksPageReading(bundleID: id), true, "读不到网页: \(id) 是")
        }
        let savedFamilies = BrowserAutomationPermission.manuallyAddedFamilies
        let probe = BrowserPositionProbe.shared
        let savedPairs = probe.platformBrowserPairs
        defer {
            BrowserAutomationPermission.manuallyAddedFamilies = savedFamilies
            probe.platformBrowserPairs = savedPairs
            probe.trackChanged()
        }
        BrowserAutomationPermission.manuallyAddedFamilies = Dictionary(uniqueKeysWithValues: (unreadable + [other]).map { ($0, .chromium) })
        for id in BrowserAutomationPermission.knownBrowserBundleIDs + [other] {
            expectEqual(BrowserAutomationPermission.blocksPageReading(bundleID: id), false, "读不到网页: \(id) 不受影响")
            expectEqual(BrowserAutomationPermission.pageReadingFamily(forBundleID: id), BrowserAutomationPermission.family(forBundleID: id), "读不到网页: \(id) 照旧能发事件")
        }
        for id in unreadable {
            expectEqual(BrowserAutomationPermission.family(forBundleID: id), .chromium, "读不到网页: 手动选进来的 \(id) 照样判得出引擎族,播放那一侧的规则不变")
            expectEqual(BrowserAutomationPermission.pageReadingFamily(forBundleID: id), nil, "读不到网页: \(id) 一条事件都不发")
        }
        // 对照用一个没装的假浏览器:发起计数同步加,之后发现它没在跑,不会真发事件。
        for (id, attempts) in unreadable.map({ ($0, 0) }) + [(other, 1)] {
            probe.trackChanged()
            probe.platformBrowserPairs = ["youtubeMusic": [id]]
            let key = "selftest-page-reading-\(UUID().uuidString)"
            probe.kickIfNeeded(bundleIdentifier: id, key: key, expectedDuration: 240)
            expectEqual(probe.probeAttempts(forKey: key), attempts, "读不到网页: 配对后 \(id) 发起探测的次数")
        }
        let paired: (String) -> Bool = { _ in true }
        for id in unreadable {
            expectEqual(YouTubeMusicWebControls.target(reportedBundleID: id, webPlatformID: "youtubeMusic", title: "歌", isPaired: paired) == nil, true,
                        "读不到网页: \(id) 不走网页版控制")
        }
        expectEqual(YouTubeMusicWebControls.target(reportedBundleID: other, webPlatformID: "youtubeMusic", title: "歌", isPaired: paired) != nil, true,
                    "读不到网页: 别的 Chromium 系照旧走网页版控制")

        // 手动选择时收不收:名单里的不看词典;名单外的照旧看有没有那条命令。
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-sdef-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func detected(_ id: String, sdef: String?) -> BrowserAutomationPermission.Family? {
            let app = root.appendingPathComponent("\(UUID().uuidString).app"), resources = app.appendingPathComponent("Contents/Resources")
            try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            var info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            if let sdef {
                info["OSAScriptingDefinition"] = "scripting.sdef"
                try? Data(sdef.utf8).write(to: resources.appendingPathComponent("scripting.sdef"))
            }
            try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            return BrowserAutomationPermission.detectedFamily(forAppAt: app)
        }
        let command = #"<command name="execute" code="CrSuExJa"/>"#
        for id in unreadable {
            for (what, sdef) in [("命令在注释里", "<dictionary><!-- \(command) --></dictionary>"), ("词典里没有命令", "<dictionary/>"), ("没有词典", nil)] {
                expectEqual(detected(id, sdef: sdef), .chromium, "读不到网页: \(id) \(what)也照样收下")
            }
        }
        expectEqual([detected(other, sdef: "<dictionary>\(command)</dictionary>"),
                     detected(other, sdef: #"<dictionary><command name="do JavaScript" code="sfridojs"/></dictionary>"#),
                     detected(other, sdef: "<dictionary/>"), detected(other, sdef: nil)], [.chromium, .safari, nil, nil],
                    "手动选浏览器: 名单外的照旧按词典里有没有执行 JavaScript 的命令判")
    }


    // 悬浮歌词字重("加一个控制字体粗细的功能配置")。
    //
    // 这一组的**第一条是兼容性不变量,不是风格检查**:加这个设置之前,四行的字重是四个硬编码
    // 值(主 bold=9 / 罗马音 medium=6 / 译文 regular=5 / 下一句 medium=6)。现在它们由用户选的
    // 那一档推导,而 `.bold` 这一档必须逐个推回原来那四个数 —— 它锚的是"阶梯顺序和三个档位差
    // 没被人悄悄重排",破了它,停在 bold 档的用户升级后当场变样,没有任何报错、没有任何日志,
    // 只有"我的歌词怎么变细了"。
    //
    // `.bold` **不再是默认档**:`AppSettings.defaultOverlayFontWeight` 那天按用户
    // 要求改成了 `.semibold`(把他自己在用的那一版悬浮歌词配置定为默认)。上面那条不变量照旧,
    // 下面另加一组"当前默认档"的派生断言 —— 那组硬编码的 `.semibold` 由 SourceContractTests 里
    // 的「悬浮歌词默认字重闸」盯着,跟 AppSettings 漂开会当场红(selftest 只依赖 LyrimuseCore,
    // 读不到 App 层的那个常量,只能这么钉)。
    do {
        print("\n== 悬浮歌词字重阶梯 ==")
        // 前这一档同时也是默认档,`base` 这个名字是那时留下的。
        let base = OverlayFontWeight.bold
        expectEqual(base.appKitWeight, 9, "字重: bold 档就是改动前主歌词那个硬编码 bold")
        expectEqual(base.lighter(by: OverlayFontWeight.romanizationSteps).appKitWeight, 6,
                    "字重: bold 档推出的罗马音必须等于改动前的 medium(6)")
        expectEqual(base.lighter(by: OverlayFontWeight.translationSteps).appKitWeight, 5,
                    "字重: bold 档推出的译文必须等于改动前的 regular(5)")
        expectEqual(base.lighter(by: OverlayFontWeight.nextLinePreviewSteps).appKitWeight, 6,
                    "字重: bold 档推出的下一句预览必须等于改动前的 medium(6)")

        // 当前默认档(.semibold)推出来的四个权重 —— 新装 / 没动过这一项的人
        // 实际看到的就是这四个数。整条阶梯比 bold 档低一格,这是改默认值时知情接受的连带结果。
        let current = OverlayFontWeight.semibold
        expectEqual(current.appKitWeight, 8, "字重: 当前默认档是 semibold(8)")
        expectEqual(current.lighter(by: OverlayFontWeight.romanizationSteps).appKitWeight, 5,
                    "字重: 当前默认档推出的罗马音是 regular(5)")
        expectEqual(current.lighter(by: OverlayFontWeight.translationSteps).appKitWeight, 4,
                    "字重: 当前默认档推出的译文是 light(4)")
        expectEqual(current.lighter(by: OverlayFontWeight.nextLinePreviewSteps).appKitWeight, 5,
                    "字重: 当前默认档推出的下一句预览是 regular(5)")

        // 阶梯本身:allCases 的顺序就是"从细到粗"这件事,lighter(by:) 直接按下标走。
        // 顺序被重排 = 静默改掉所有推导结果,所以这里钉的是**严格递增**,不是某几个具体值。
        let ladder = OverlayFontWeight.allCases
        expectEqual(ladder.count >= 4, true, "字重: 阶梯至少要有 4 档才谈得上推导")
        var strictlyIncreasing = true
        for i in 1..<ladder.count where ladder[i].appKitWeight <= ladder[i - 1].appKitWeight {
            strictlyIncreasing = false
        }
        expectEqual(strictlyIncreasing, true, "字重: allCases 必须按 AppKit 权重严格递增")
        expectEqual(ladder.first, .light, "字重: 最细那一档是 light")
        expectEqual(ladder.last, .heavy, "字重: 最粗那一档是 heavy")

        // 夹住:细到头就停在最细那一档,不绕回去、不越界。
        expectEqual(OverlayFontWeight.light.lighter(by: 3), .light, "字重: 细到头夹在最细档")
        expectEqual(OverlayFontWeight.regular.lighter(by: 9), .light, "字重: 夹住的是下标不是权重")
        // 反方向(传负数)不在用法之内,但也必须夹住而不是越界崩。
        expectEqual(OverlayFontWeight.heavy.lighter(by: -5), .heavy, "字重: 反方向同样夹在最粗档")
        expectEqual(OverlayFontWeight.bold.lighter(by: 0), .bold, "字重: 差 0 档就是自己")

        // 推导**永远不会比主行更粗** —— 这是"译文比主歌词还显眼"那个状态压根不存在的保证,
        // 而不是靠界面去防。三个档位差全为正,任何档位下都成立。
        for weight in ladder {
            for steps in [OverlayFontWeight.romanizationSteps,
                          OverlayFontWeight.translationSteps,
                          OverlayFontWeight.nextLinePreviewSteps] {
                expectEqual(weight.lighter(by: steps).appKitWeight <= weight.appKitWeight, true,
                            "字重: 派生行不能比主行粗(\(weight.rawValue) 细 \(steps) 档)")
            }
        }

        // rawValue 是持久化形态(np:overlayFontWeight),改名等于把老用户的选择静默丢回默认。
        for weight in ladder {
            expectEqual(OverlayFontWeight(rawValue: weight.rawValue), weight,
                        "字重: rawValue 必须能原样解回来: \(weight.rawValue)")
        }
        expectEqual(OverlayFontWeight(rawValue: "ultraLight"), nil,
                    "字重: 不认识的 rawValue 返回 nil(由调用方兜底到默认档)")
    }

    // MARK: - PlayerHealth(侧栏「播放器」警告徽标的判定)
    do {
        expectEqual(PH.warnings(.init(automationMissingPlayers: [],
                                      engineServiceEnabled: true, engineRunning: true)),
                    [], "PlayerHealth: 一切正常不报")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [.appleMusic],
                                      engineServiceEnabled: true, engineRunning: true)),
                    [.automationMissing], "PlayerHealth: 有播放器权限被拒 → 报自动化")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [],
                                      engineServiceEnabled: true, engineRunning: false)),
                    [.engineNotRunning], "PlayerHealth: 服务开着却没在跑 → 报采集服务")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [],
                                      engineServiceEnabled: false, engineRunning: false)),
                    [], "PlayerHealth: 用户自己关掉服务不算故障")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [.spotify],
                                      engineServiceEnabled: true, engineRunning: false)),
                    [.engineNotRunning, .automationMissing], "PlayerHealth: 两条都中时采集服务排前面")

        let allInstalled: (PlaybackPlayer) -> Bool = { _ in true }
        let deniedAll: (PlaybackPlayer) -> Bool = { _ in true }
        expectEqual(PH.automationMissingPlayers(selection: [.auto], isInstalled: allInstalled, isMissing: { $0 == .appleMusic }),
                    [.appleMusic], "PlayerHealth: 默认的「自动识别」下 Apple Music 被拒也要报")
        expectEqual(PH.automationMissingPlayers(selection: [.spotify], isInstalled: allInstalled, isMissing: deniedAll),
                    [.spotify], "PlayerHealth: 只勾 Spotify 时它被拒要报")
        expectEqual(PH.automationMissingPlayers(selection: [.qqMusic, .netease], isInstalled: allInstalled, isMissing: deniedAll),
                    [], "PlayerHealth: 不需要自动化权限的播放器不报")
        expectEqual(PH.automationMissingPlayers(selection: [.auto], isInstalled: { $0 == .appleMusic }, isMissing: deniedAll),
                    [.appleMusic], "PlayerHealth: 没装的播放器不报(它给不出权限)")
        expectEqual(PH.automationMissingPlayers(selection: [.appleMusic], isInstalled: allInstalled, isMissing: { _ in false }),
                    [], "PlayerHealth: 没被拒不报")
        expectEqual(PH.automationIsMissing(AutomationAlert.Grant.denied, isRunning: false), true, "PlayerHealth: 自动化被拒,没在运行也报")
        expectEqual(PH.automationIsMissing(AutomationAlert.Grant.undetermined, isRunning: true), true, "PlayerHealth: 在运行却还没授权过 → 报")
        expectEqual(PH.automationIsMissing(AutomationAlert.Grant.undetermined, isRunning: false), false,
                    "PlayerHealth: 没在运行时 notDetermined 分不出没问过和授权过,不报")
        expectEqual(PH.automationIsMissing(AutomationAlert.Grant.authorized, isRunning: true), false, "PlayerHealth: 已授权不报")
        expectEqual(PH.automationIsMissing(nil, isRunning: true), false, "PlayerHealth: 查询超时不报")

        // 完全磁盘访问 / 辅助功能:只替权限卡摆出来的那几家(需要 ∩ 装了)报;完全磁盘访问只认明确被拒。
        expectEqual(PH.fullDiskAccessDeniedPlayers(visible: [.qqMusic], grant: .denied), [.qqMusic],
                    "PlayerHealth: 完全磁盘访问被拒 → 报这几家")
        expectEqual(PH.fullDiskAccessDeniedPlayers(visible: [.qqMusic], grant: .unknown), [],
                    "PlayerHealth: 完全磁盘访问还没探到不报")
        expectEqual(PH.fullDiskAccessDeniedPlayers(visible: [.qqMusic], grant: .granted), [], "PlayerHealth: 完全磁盘访问已授权不报")
        expectEqual(PH.accessibilityMissingPlayers(visible: [.amazonMusic], allows: { _ in false }), [.amazonMusic],
                    "PlayerHealth: 用着 Amazon Music、没有辅助功能权限 → 报")
        expectEqual(PH.accessibilityMissingPlayers(visible: [.amazonMusic], allows: { _ in true }), [], "PlayerHealth: 有辅助功能权限不报")
        expectEqual(PH.accessibilityMissingPlayers(visible: [], allows: { _ in false }), [],
                    "PlayerHealth: 没有要读界面的播放器,缺辅助功能也不报")
        expectEqual(PH.accessibilityMissingPlayers(visible: [.amazonMusic, .qqMusic], allows: { $0 == .qqMusic }), [.amazonMusic],
                    "PlayerHealth: 只放行了 QQ 音乐 → 只报 Amazon Music")
        expectEqual(PH.accessibilityMissingPlayers(visible: [.qqMusic], allows: { _ in false }), [.qqMusic],
                    "PlayerHealth: 用着 QQ 音乐、没有辅助功能权限 → 报(随机、循环键出不来)")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [.spotify], engineServiceEnabled: true, engineRunning: false,
                                      fullDiskAccessDeniedPlayers: [.qqMusic], accessibilityMissingPlayers: [.amazonMusic])),
                    [.engineNotRunning, .automationMissing, .fullDiskAccessDenied, .accessibilityMissing],
                    "PlayerHealth: 四条都中时按严重程度排")
        expectEqual(PH.warnings(.init(automationMissingPlayers: [], engineServiceEnabled: true, engineRunning: true,
                                      accessibilityMissingPlayers: [.amazonMusic])),
                    [.accessibilityMissing], "PlayerHealth: 只缺辅助功能时也亮徽标")
        expectEqual([PlaybackPlayer.qqMusic, .netease, .kugou, .soda].allSatisfy(\.needsFullDiskAccess)
                    && [PlaybackPlayer.amazonMusic].allSatisfy(\.needsAccessibilityPermission)
                    && !PlaybackPlayer.appleMusic.needsAccessibilityPermission, true,
                    "PlayerHealth: 哪几家要这两项权限,跟播放器目录一致")
    }

    // ---- 与播放器联动:逐播放器多选----
    //
    // 三项联动(打开 Lyrimuse 时启动 / 跟随启动 / 跟随退出)的候选、生效集、退出判定、老配置迁移全是
    // LyrimuseCore.PlayerLinkage 的纯函数;引擎侧 companionLaunchProcessNames 有同一条规则的 Go 测试。
    do {
        let explicitAll = Set(PlaybackPlayer.allCases).subtracting([.auto])
        expectEqual(PL.candidates(selectedPlayers: [.auto]), explicitAll, "联动候选: 自动识别 → 全部五个具体播放器")
        expectEqual(PL.candidates(selectedPlayers: [.qqMusic, .kugou]), [.qqMusic, .kugou], "联动候选: 多选 → 就是选中的那几个")
        expectEqual(PL.candidates(selectedPlayers: [.qqMusic, .auto]), explicitAll, "联动候选: 具体播放器 + 自动识别 → auto 是超集")
        expectEqual(PL.candidates(selectedPlayers: []), [], "联动候选: 空集合(理论到不了)→ 空,不崩")
        expectEqual(PL.listed(selectedPlayers: [.qqMusic, .auto], installed: [.appleMusic, .qqMusic, .spotify]),
                    [.qqMusic, .appleMusic, .spotify], "联动列表: 自动识别 → 选中的 + 装了的,没选也没装的不列")
        expectEqual(PL.listed(selectedPlayers: [.soda, .auto], installed: [.appleMusic]), [.soda, .appleMusic],
                    "联动列表: 选了但没装的照样列(选中集合优先)")
        expectEqual(PL.listed(selectedPlayers: [.qqMusic, .kugou], installed: [.appleMusic, .qqMusic]), [.qqMusic, .kugou],
                    "联动列表: 没选自动识别 → 就是选中的那几个,跟装没装无关")
        expectEqual(PL.listed(selectedPlayers: [.auto], installed: []), [], "联动列表: 只选自动识别、一个都没装 → 空")
        expectEqual(PL.effective([.spotify, .qqMusic], selectedPlayers: [.qqMusic]), [.qqMusic],
                    "联动生效集: 勾了但没选中的播放器不算,勾选记录保留")
        expectEqual(PL.shouldQuit(terminatedBundleID: "com.apple.Music", boundBundleIDs: ["com.apple.Music"],
                                  runningBundleIDs: ["com.spotify.client"]), true,
                    "跟随退出: 唯一绑定的播放器退了 → 退(别的没绑的播放器在跑不算)")
        expectEqual(PL.shouldQuit(terminatedBundleID: "com.spotify.client", boundBundleIDs: ["com.apple.Music"],
                                  runningBundleIDs: []), false, "跟随退出: 退的不是绑定的播放器 → 不退")
        expectEqual(PL.shouldQuit(terminatedBundleID: "com.apple.Music",
                                  boundBundleIDs: ["com.apple.Music", "com.spotify.client"],
                                  runningBundleIDs: ["com.spotify.client"]), false,
                    "跟随退出: 绑了两个只退一个 → 不退(可能只是换播放器听)")
        expectEqual(PL.shouldQuit(terminatedBundleID: "com.apple.Music", boundBundleIDs: [], runningBundleIDs: []), false,
                    "跟随退出: 没绑定任何播放器 → 永不退")
        let alive: (pid_t) -> Bool = { $0 != 404 }
        expectEqual(PlayerProcess.firstUsable([(501, false), (502, false)], excludingPID: 501, isAlive: alive), 502,
                    "找进程: 进程表里还留着刚退出的那一份 → 按 pid 剔掉")
        expectEqual(PlayerProcess.firstUsable([(501, true), (404, false)], excludingPID: nil, isAlive: alive), nil,
                    "找进程: 已结束的、内核里已经没了的都不算")
        expectEqual(PlayerProcess.firstUsable([(501, false)], excludingPID: nil, isAlive: alive), 501, "找进程: 活着的照用")
        expectEqual([PlayerProcess.isAlive(getpid()), PlayerProcess.isRunning(bundleID: "me.yudaotor.selftest.not-installed")],
                    [true, false], "找进程: 自己活着;没装的 App 不在跑")
        expectEqual(PL.quitGraceSeconds, 5, "跟随退出: 5 秒宽限,盖住播放器崩溃自动重启 / 手动重启 / 更新后重启")
        expectEqual(PL.migratedLaunchSet(legacyEnabled: true, selectedPlayers: [.qqMusic], requiresSole: true), [.qqMusic],
                    "联动迁移: 布尔年代「打开 Lyrimuse 时启动 X」true + 唯一具体播放器 → 那一个")
        expectEqual(PL.migratedLaunchSet(legacyEnabled: true, selectedPlayers: [.qqMusic, .spotify], requiresSole: true), [],
                    "联动迁移: 当年含糊(两个具体播放器)开关本来就藏着 → 迁成空")
        expectEqual(PL.migratedLaunchSet(legacyEnabled: true, selectedPlayers: [.auto], requiresSole: false), explicitAll,
                    "联动迁移: 布尔年代「跟随播放器启动」true + 自动识别 → 全部五个(引擎当年盯的范围)")
        expectEqual(PL.migratedLaunchSet(legacyEnabled: false, selectedPlayers: [.auto], requiresSole: false), [],
                    "联动迁移: 布尔 false → 空")

        // 后台拉起的播放器冷启动自己跳到前台,把前台还给拉起之前那个 App(LaunchFocusReturn)。
        func lf(launched: Bool = true, previous: Bool = false, at: TimeInterval = 10, click: TimeInterval = 30,
                key: TimeInterval = 30, returns: Int = 0, alive: Bool = true) -> LF.Verdict {
            LF.verdict(activatedIsLaunched: launched, activatedIsPrevious: previous, sinceLaunch: at,
                       sinceClick: click, sinceKey: key, returnsSoFar: returns, previousAlive: alive)
        }
        expectEqual(lf(), .returnFocus, "还前台: 拉起 10 秒后它自己成了前台、期间没点没按 → 还回去")
        expectEqual(lf(click: 0.3), .stop, "还前台: 成前台前 0.3 秒点过鼠标或按过修饰键(点程序坞、点它的窗口、⌘Tab)→ 用户自己切的,不动、不再管")
        expectEqual([lf(click: LF.clickSeconds - 0.01), lf(click: LF.clickSeconds)], [.stop, .returnFocus],
                    "还前台: 点按的界线是 clickSeconds")
        expectEqual([lf(key: 0.2), lf(key: LF.keySeconds)], [.stop, .returnFocus],
                    "还前台: 刚按过键(启动器里回车打开)→ 用户自己切的;打字间隙里被抢 → 照样还回去")
        expectEqual(LF.keySeconds < LF.clickSeconds, true, "还前台: 按键的界线比点按短,用户正打字时被抢也要还")
        expectEqual(lf(launched: false), .stop, "还前台: 用户先切到了别的 App → 不再管(拉起之前那个已不是要回去的地方)")
        expectEqual(lf(launched: false, previous: true), .keepWatching, "还前台: 回到拉起之前那个(含还回去的那一下)→ 接着盯")
        expectEqual([lf(at: LF.windowSeconds), lf(at: LF.windowSeconds + 0.01)], [.returnFocus, .stop],
                    "还前台: 只管拉起后 windowSeconds 秒之内")
        expectEqual(LF.windowSeconds >= 20, true, "还前台: 窗口盖得住酷我约 10 秒后才跳、机器忙时更晚")
        expectEqual([lf(returns: LF.maxReturns - 1), lf(returns: LF.maxReturns)], [.returnFocus, .stop],
                    "还前台: 一次拉起最多还 maxReturns 次,不跟反复抢前台的 App 拉锯")
        expectEqual(lf(alive: false), .stop, "还前台: 拉起之前那个 App 退了或被隐藏 → 不还")
        expectEqual(LF.verdict(activatedIsLaunched: false, activatedIsPrevious: false, activatedIsSelf: true, sinceLaunch: 3,
                               sinceClick: 0.2, sinceKey: 0.1, returnsSoFar: 0, previousAlive: true), .keepWatching,
                    "还前台: Lyrimuse 自己成了前台(启动时设置窗口开了又关、用户点开它的窗口)→ 不算切走,接着盯")
        // 同一批拉起的几个播放器共用一个守卫(LaunchFocusBatch):先跳的还回去之后,后跳的照样要还。
        do {
            let kuwo = PlaybackPlayer.kuwo.bundleIdentifier, swinsian = "com.swinsian.Swinsian"
            var batch = LaunchFocusBatch(players: [[kuwo], [swinsian, "com.swinsian.SwinsianBeta"]])
            func step(_ bundleID: String?, previous: Bool = false, isSelf: Bool = false, at: TimeInterval = 5) -> LF.Verdict {
                batch.verdict(activatedBundleID: bundleID, activatedIsPrevious: previous, activatedIsSelf: isSelf,
                              sinceLaunch: at, sinceClick: 30, sinceKey: 30, previousAlive: true)
            }
            expectEqual([step(kuwo), step("com.cmuxterm.app", previous: true), step("com.swinsian.SwinsianBeta", at: 8)],
                        [.returnFocus, .keepWatching, .returnFocus],
                        "还前台(同批): 酷我先跳 → 还;回到原来那个 → 接着盯;Swinsian(别的版本)再跳 → 照样还")
            expectEqual(batch.returns, [1, 1], "还前台(同批): 次数按播放器各记各的")
            for _ in 0..<(LF.maxReturns - 1) { _ = step(kuwo) }
            expectEqual(step(kuwo), .stop, "还前台(同批): 某个播放器还满 maxReturns 次还在抢 → 不再管(守卫就此结束)")
            var solo = LaunchFocusBatch(players: [[swinsian]])
            expectEqual(solo.verdict(activatedBundleID: kuwo, activatedIsPrevious: false, activatedIsSelf: false, sinceLaunch: 5,
                                     sinceClick: 30, sinceKey: 30, previousAlive: true), .stop,
                        "还前台: 不是这一批拉起的 App 成了前台 → 当用户切走,不再管")
            var home = LaunchFocusBatch(players: [[kuwo]])
            _ = home.verdict(activatedBundleID: LyrimuseIdentity.current.bundleIdentifier, activatedIsPrevious: false, activatedIsSelf: true,
                             sinceLaunch: 2, sinceClick: 0.3, sinceKey: 30, previousAlive: true)
            let selfHome = home.lastHomeIsSelf
            _ = home.verdict(activatedBundleID: "com.cmuxterm.app", activatedIsPrevious: true, activatedIsSelf: false,
                             sinceLaunch: 4, sinceClick: 30, sinceKey: 30, previousAlive: true)
            expectEqual([selfHome, home.lastHomeIsSelf], [true, false],
                        "还前台: 最近回到的是 Lyrimuse 自己时记下来(有主窗口就还给它),回到原来那个之后改回还给原来那个")
            expectEqual(LaunchFocusBatch(players: [[kuwo], [swinsian]]).allBundleIDs, [kuwo, swinsian], "还前台(同批): 合起来的 bundle id")
        }
        do {
            let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            func src(_ path: String) -> String {
                (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
            }
            let delegate = src("lyrimuse/AppDelegate.swift")
            expectEqual(sourceHas(delegate, "if !launches.isEmpty { PlayerLaunchFocusGuard.begin(launching: launches.map(\\.ids)) } for launch in launches {")
                        && sourceCount(delegate, "PlayerLaunchFocusGuard.begin(") == 1, true,
                        "还前台接线: 打开 Lyrimuse 时启动播放器,整批拉起之前只调一次、共用一个守卫")
            let automation = src("lyrimuse/Settings/MusicAutomationPermission.swift")
            expectEqual(sourceHas(sourceBody("static func ensureAppRunning(bundleID: String, guardsFocus: Bool) async", in: automation),
                                  "if guardsFocus { await PlayerLaunchFocusGuard.begin(launching: [PlayerBundleAliases.all(for: bundleID)], keepSelf: true) } do {"),
                        true, "还前台接线: 请求自动化权限前后台拉起目标 App,拉起前先记前台")
            expectEqual(sourceHas(automation, "await ensureAppRunning(bundleID: bundleID, guardsFocus: true)")
                        && sourceHas(sourceBody("static func ensureMusicAppRunning() async", in: automation),
                                     "await ensureAppRunning(bundleID: musicBundleID, guardsFocus: false)"), true,
                        "还前台接线: 请求权限那条挂守卫;前往专辑 / 歌手页拉起 Music 后自己要带到前台,不挂")
            let guardSource = src("LyrimuseCore/Local/PlayerLaunchFocusGuard.swift")
            expectEqual(sourceHas(guardSource, "target.activate(options: [])")
                        && !guardSource.contains("NSAppleScript") && !guardSource.contains("CGEvent("), true,
                        "还前台: 只用 NSRunningApplication.activate,不发按键、不用 AppleScript")
            expectEqual(sourceHas(guardSource, "if !ok, #available(macOS 14.0, *) {")
                        && sourceHas(guardSource, "ok = target.activate(from: app, options: [])"), true,
                        "还前台: 直接激活被拒时以眼下在前台的播放器为发起方再激活一次(Lyrimuse 直接激活真机回 false)")
        }

        // 「添加播放器…」——用户自己从「应用程序」里挑一个加进信任列表。每一种结果都必须
        // 能说出话来:`FeatureSettingsStore.trust` 对"已在列表"和"是内置播放器"都是静默
        // return,主动挑选时静默 = 一个点了没反应的按钮。
        let trusted = ["company.thebrowser.Browser": "Arc", "com.example.blank": ""]
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "com.example.newplayer",
                                                      trusted: trusted, selfBundleID: "me.yudaotor.lyrimuse"),
                    .addable, "主动信任: 没见过的 App → 可以加")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "company.thebrowser.Browser",
                                                      trusted: trusted, selfBundleID: "me.yudaotor.lyrimuse"),
                    .alreadyTrusted(name: "Arc"), "主动信任: 已在列表 → 带出当初存的显示名")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "com.example.blank",
                                                      trusted: trusted, selfBundleID: nil),
                    .alreadyTrusted(name: ""), "主动信任: 已在列表但当初没反查到名字 → 仍是「已在列表」,不是可以加")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "com.tencent.QQMusicMac",
                                                      trusted: trusted, selfBundleID: "me.yudaotor.lyrimuse"),
                    .builtin(.qqMusic), "主动信任: 内置播放器 → 指回「播放器」卡,别往信任列表里塞")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "com.tencent.QQMusicMac",
                                                      trusted: ["com.tencent.QQMusicMac": "QQ音乐"], selfBundleID: nil),
                    .builtin(.qqMusic),
                    "主动信任: 内置的判定排在「已在列表」前面 —— 手改过共享文件时该说的是「它是内置的」")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "me.yudaotor.lyrimuse",
                                                      trusted: trusted, selfBundleID: "me.yudaotor.lyrimuse"),
                    .itself, "主动信任: 挑中 Lyrimuse 自己 → 说清楚,别真的加进去")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "  com.example.newplayer  ",
                                                      trusted: trusted, selfBundleID: nil),
                    .addable, "主动信任: bundle id 前后空白要 trim 掉再判")
        expectEqual(TrustedPlayers.manualTrustOutcome(bundleID: "com.apple.Music",
                                                      trusted: [:], selfBundleID: ""),
                    .builtin(.appleMusic), "主动信任: selfBundleID 空串不当成「挑中了自己」")
    }

    // ---- 署名纠正文件换版的叫醒方式(契约):播放时订阅目录事件,不每秒 stat ----
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ path: String) -> String {
            (try? String(contentsOf: sourcesRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let coordinator = src("lyrimuse/PlaybackCoordinator.swift")
        let monitor = src("LyrimuseCore/Local/PlayerArtistFixMonitor.swift")
        expectEqual(sourceBytes(coordinator, contain: "? PlayerArtistFix.changes.prepend(()).eraseToAnyPublisher()")
                    && !coordinator.contains("Timer.publish(every: 1, on: .main, in: .common)"), true,
                    "署名纠正: 播放时按纠正文件换版重算,不再每秒一拍")
        expectEqual(sourceBytes(monitor, contain: "DirectoryChangeWatcher(directory: PlayerArtistFix.stateURL.deletingLastPathComponent()")
                    && sourceBytes(monitor, contain: "guard mtime != lastMTime else { return }"), true,
                    "署名纠正: 盯配置目录,修改时间变了才发")
    }

    // ---- 被歌词顶掉的署名(酷狗 3.3.2) ----
    //
    // 那一版把当前这一句歌词发布成 MediaRemote 的 artist,每唱一句换一次,曲名和时长
    // 纹丝不动。真署名由引擎从播放器自己的容器里读出来发布,App 读那条通道换回去
    // —— 两边必须换成同一个值,否则歌词缓存的 key(artist|title|album)对不上。
    do {
        let fix = PlayerArtistFix.State(bundle: "com.kugou.mac.Music", title: "爱情慢慢来", artist: "Stake", unreliable: true)

        expectEqual(PlayerArtistFix.artist(forBundle: "com.kugou.mac.Music", title: "爱情慢慢来", state: fix), "Stake",
                    "署名纠正: bundle 与曲名都对得上 → 用引擎发布的真署名")
        expectEqual(PlayerArtistFix.artist(forBundle: "com.tencent.QQMusicMac", title: "爱情慢慢来", state: fix), nil,
                    "署名纠正: 换了个播放器就不适用")
        expectEqual(PlayerArtistFix.artist(forBundle: "com.kugou.mac.Music", title: "我不难过", state: fix), nil,
                    "署名纠正: 曲名对不上不用 —— 换歌那一刻两个进程不同步是常态,别把上一首的署名按上来")
        expectEqual(PlayerArtistFix.artist(forBundle: "com.kugou.mac.Music", title: "爱情慢慢来 \u{200b}", state: fix), "Stake",
                    "署名纠正: 快照曲名带零宽字符 / 尾空格,清洗后与发布的那份(清洗过)相同 → 照样适用")
        expectEqual(PlayerArtistFix.artist(forBundle: "com.kugou.mac.Music", title: "爱情慢慢来", state: nil), nil,
                    "署名纠正: 没有发布过纠正时什么都不做")
        expectEqual(PlayerArtistFix.artist(forBundle: nil, title: "爱情慢慢来", state: fix), nil,
                    "署名纠正: 快照没有来源信息时不猜")
        expectEqual(PlayerArtistFix.artist(forBundle: "com.kugou.mac.Music", title: "爱情慢慢来",
                             state: PlayerArtistFix.State(bundle: "com.kugou.mac.Music", title: "爱情慢慢来", artist: "", unreliable: true)), nil,
                    "署名纠正: 空署名不算一条纠正")

        // MediaControlSnapshot 的 memberwise init 是 internal,这里走 JSON(它是 Decodable)。
        func snapshot(artist: String, title: String = "爱情慢慢来",
                      bundle: String = "com.kugou.mac.Music") -> MediaControlSnapshot? {
            let json = """
                {"title":"\(title)","artist":"\(artist)","bundleIdentifier":"\(bundle)","duration":195}
                """
            return try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(json.utf8))
        }

        expectEqual(PlayerArtistFix.applied(to: snapshot(artist: "被窝里面心酸"), state: fix)?.artist, "Stake",
                    "署名纠正: 快照里的歌词被换回真署名")
        expectEqual(PlayerArtistFix.applied(to: snapshot(artist: "许茹芸", title: "泪海"), state: fix)?.artist, "许茹芸",
                    "署名纠正: 曲名对不上的快照原样放行")
        expectEqual(PlayerArtistFix.applied(to: nil, state: fix) == nil, true, "署名纠正: 没有快照就没有纠正")

        // 名字副本带全附加字段:署名纠正、试听段换算、拆歌名这些出口换掉名字 / 时长后,进程号、媒体类型、等出声、
        // 广告状态都得原样留着(下游按进程号找开着的文件、按媒体类型分视频)。
        if var rich = snapshot(artist: "被窝里面心酸") {
            rich.isMusicVideo = true; rich.isWaitingToPlay = true; rich.republishDueBy = Date(timeIntervalSince1970: 7)
            rich.isAd = false; rich.adDuration = 15; rich.adElapsed = 3; rich.positionIsPrecise = true
            rich.isChangingTrack = true; rich.processIdentifier = 4242; rich.nowPlayingItemID = "item-9"; rich.mediaType = "kMRMediaRemoteNowPlayingInfoTypeVideo"
            func extras(_ s: MediaControlSnapshot?) -> String {
                guard let s else { return "nil" }
                return "\(String(describing: s.isMusicVideo))|\(String(describing: s.isWaitingToPlay))|\(String(describing: s.isChangingTrack))|"
                    + "\(String(describing: s.republishDueBy))|\(String(describing: s.isAd))|\(String(describing: s.adDuration))|"
                    + "\(String(describing: s.adElapsed))|\(String(describing: s.positionIsPrecise))|"
                    + "\(String(describing: s.processIdentifier))|\(String(describing: s.nowPlayingItemID))|\(String(describing: s.mediaType))"
            }
            let want = extras(rich)
            expectEqual(extras(PlayerArtistFix.applied(to: rich, state: fix)), want, "名字副本带全附加字段: 署名纠正")
            expectEqual(extras(rich.withTitle("x")), want, "名字副本带全附加字段: withTitle")
            expectEqual(extras(rich.withAlbum("x")), want, "名字副本带全附加字段: withAlbum")
            expectEqual(extras(rich.withDuration(200)), want, "名字副本带全附加字段: withDuration")
            expectEqual(extras(rich.withPreviewOffset(start: 30, fullDuration: 240)), want, "名字副本带全附加字段: withPreviewOffset")
            // 加附加字段时 MediaControlSnapshot.carryingExtras 要同步带上,再改这里的总数。
            expectEqual(Mirror(reflecting: rich).children.count, 23, "名字副本带全附加字段: 字段总数变了,先核 carryingExtras")
        } else {
            expectEqual(false, true, "名字副本带全附加字段: 造不出快照")
        }

        // 这条才是全部收益所在:同一首歌里歌词换了几句,曲目身份必须一动不动 —— 否则
        // 每唱一句就是一次「换歌」,歌词重查、进度重锚、收听记录里多一条。
        let keys = ["真的并不是我太过见外", "被窝里面心酸", "像个士兵原地待命", "怕你跟不上我的节奏"]
            .compactMap { PlayerArtistFix.applied(to: snapshot(artist: $0), state: fix)?.trackKey }
        expectEqual(keys.count, 4, "署名纠正: 四拍都拿到了快照")
        expectEqual(Set(keys).count, 1, "署名纠正: 歌词换了四句,曲目身份仍是同一个")
        expectEqual(keys.first, "Stake|爱情慢慢来", "署名纠正: 稳定下来的身份用的是真署名")

        // 封面是**另一次**独立的 media-control 调用，载荷里是播放器原样报的署名。那道
        // 「这份封面属于哪首歌」的核对要跟当前快照用同一把尺子，否则恒不相等——封面被
        // 无声无息地全部丢掉，歌名歌词进度全对，唯独没有图。
        // 曲目身份：**署名不可信的播放器整个把署名剔出去**。真署名由引擎单向发布、
        // 比 App 的轮询慢一截，换歌头几秒 App 只拿得到脏署名——让它参与身份，一首歌里身份
        // 会抖三四次，而封面取图的完成回调正是拿身份核对的，每次都被丢掉（实测现象：这个
        // 播放器永远没有封面，日志里一个字都没有）。
        expectEqual(PlayerArtistFix.artistIsUnreliable(bundle: "com.kugou.mac.Music", state: fix), true,
                    "署名纠正: 发布过纠正的播放器，署名按不可信处理")
        expectEqual(PlayerArtistFix.artistIsUnreliable(bundle: "com.spotify.client", state: fix), false,
                    "署名纠正: 别的播放器照旧可信")
        expectEqual(PlayerArtistFix.artistIsUnreliable(bundle: "com.kugou.mac.Music", state: nil), false,
                    "署名纠正: 没发布过纠正时不做任何假设")

        // 曲名不参与「可不可信」的判断：换歌那一刻发布的还是上一首，而这里问的是播放器。
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: "com.kugou.mac.Music", artist: "被窝里面心酸",
                                        title: "另一首歌", state: fix),
                    "|另一首歌",
                    "署名纠正: 换到纠正还没跟上的那一首，身份同样不含署名")

        let dirtyRun = ["真的并不是我太过见外", "被窝里面心酸", "Stake", "像个士兵原地待命"]
            .map { PlayerArtistFix.correctedTrackKey(bundle: "com.kugou.mac.Music", artist: $0,
                                       title: "爱情慢慢来", state: fix) }
        expectEqual(Set(dirtyRun).count, 1,
                    "署名纠正: 署名怎么抖，曲目身份纹丝不动（这正是封面丢失的根因）")
        expectEqual(dirtyRun.first, "|爱情慢慢来", "署名纠正: 身份就是「曲名」本身")

        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: "com.spotify.client", artist: "Lady Gaga",
                                        title: "爱情慢慢来", state: fix),
                    "Lady Gaga|爱情慢慢来",
                    "署名纠正: 别的播放器的曲目身份照旧带署名")
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: "com.kugou.mac.Music", artist: "许茹芸",
                                        title: "泪海", state: nil),
                    "许茹芸|泪海",
                    "署名纠正: 没发布过纠正时，身份照旧带署名")

        // ---- 界面上显示哪一个 ----
        //
        // 身份和封面收拢了之后还剩最后一段:纠正落地之前,界面上的歌手位拿到的仍然是脏署名,
        // 于是换歌头十几秒一直在跳歌词(实测依次是 `原唱：谈柒柒` `作曲：廖伟志`
        // `【版权所有 未经许可 不得翻`)。判据不看内容,只问"播放器可不可信 + 这一首的纠正到了
        // 没有",没到就空着 —— 跟广告 / 电台口白时把歌手位清空是同一个口径。
        expectEqual(PlayerArtistFix.displayArtist(bundle: "com.kugou.mac.Music", title: "爱情慢慢来",
                                    artist: "Stake", state: fix), "Stake",
                    "显示署名: 纠正已经落地 → 照常显示")
        for dirty in ["原唱：谈柒柒", "作曲：廖伟志", "【版权所有 未经许可 不得翻", "被窝里面心酸"] {
            expectEqual(PlayerArtistFix.displayArtist(bundle: "com.kugou.mac.Music", title: "另一首歌",
                                        artist: dirty, state: fix), "",
                        "显示署名: 纠正还没跟上这一首 → 空着,不把歌词/制作信息冒充成歌手: \(dirty)")
        }
        expectEqual(PlayerArtistFix.displayArtist(bundle: "com.spotify.client", title: "Shallow",
                                    artist: "Lady Gaga", state: fix), "Lady Gaga",
                    "显示署名: 别的播放器一个字都不动")
        expectEqual(PlayerArtistFix.displayArtist(bundle: "com.kugou.mac.Music", title: "泪海",
                                    artist: "许茹芸", state: nil), "许茹芸",
                    "显示署名: 没发布过纠正时不做任何假设,照常显示")
        // 反向哨兵:这条判据只能作用在显示上。曲目身份那条(correctedTrackKey)剔的是署名本身,
        // 两者判据相同、用途不同 —— 别拿 displayArtist 去拼 key,空串是另一个 key。
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: "com.kugou.mac.Music", artist: "被窝里面心酸",
                                        title: "爱情慢慢来", state: fix),
                    "|爱情慢慢来",
                    "显示署名: 身份那条不受影响(两条各管各的)")
    }

    // ---- 曲名也换:信任进来的其他播放器 ----
    // 那类播放器把当前这句歌词写进 artist、把「歌名 - 歌手」整串写进 title。引擎拆出真
    // 曲名与真署名一起发布(fixedTitle),App 要换成同一对,否则歌词缓存 key 对不上。
    do {
        let bundle = "com.example.lyricplayer"
        let rawTitle = "漫步人生路 - 邓丽君"
        let fix = PlayerArtistFix.State(bundle: bundle, title: rawTitle, artist: "邓丽君",
                          fixedTitle: "漫步人生路", unreliable: true)
        func snapshot(artist: String, title: String) -> MediaControlSnapshot? {
            let json = """
                {"title":"\(title)","artist":"\(artist)","bundleIdentifier":"\(bundle)","duration":212}
                """
            return try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(json.utf8))
        }

        let applied = PlayerArtistFix.applied(to: snapshot(artist: "在你身边路虽远未疲倦", title: rawTitle), state: fix)
        expectEqual(applied?.artist, "邓丽君", "曲名纠正: 署名换成拆出来的真署名")
        expectEqual(applied?.title, "漫步人生路", "曲名纠正: 曲名换成拆出来的真曲名")
        expectEqual(PlayerArtistFix.applied(to: snapshot(artist: "伴你漫步一段又一段", title: "另一首 - 别人"), state: fix)?.title,
                    "另一首 - 别人", "曲名纠正: 曲名对不上的快照原样放行")

        // 换过的快照再拿去问(界面 displayArtist 就是这么问的)也得认:只认原样曲名的话,纠正
        // 落地之后歌手位反而一直空着。
        expectEqual(PlayerArtistFix.displayArtist(bundle: bundle, title: "漫步人生路", artist: "邓丽君", state: fix), "邓丽君",
                    "曲名纠正: 拿换过的曲名问显示署名,照常显示")
        expectEqual(PlayerArtistFix.applied(to: applied, state: fix)?.title, "漫步人生路",
                    "曲名纠正: 已经换过的快照再套一次不会再变")

        // 身份:换过曲名的快照、纠正还没落地的快照、封面那次独立取回的原始载荷,必须是同一个。
        let keys = [
            PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: "邓丽君", title: "漫步人生路", state: fix),
            PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: "作曲: 中岛美雪", title: rawTitle, state: fix),
            PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: "伴你漫步一段又一段", title: rawTitle, state: fix),
        ]
        expectEqual(Set(keys).count, 1, "曲名纠正: 换没换曲名,曲目身份都是同一个(纠正落地那一刻不抖)")
        expectEqual(keys.first, "|\(rawTitle)", "曲名纠正: 身份折回播放器原样报的曲名")

        // 没有 fixedTitle 的纠正(酷狗那类)不动曲名。
        let artistOnly = PlayerArtistFix.State(bundle: bundle, title: rawTitle, artist: "邓丽君", unreliable: true)
        expectEqual(PlayerArtistFix.applied(to: snapshot(artist: "歌词", title: rawTitle), state: artistOnly)?.title, rawTitle,
                    "曲名纠正: 没发布 fixedTitle 时曲名不动")
        expectEqual(PlayerArtistFix.title(forBundle: bundle, title: rawTitle, state: artistOnly), nil,
                    "曲名纠正: 没发布 fixedTitle 时不给曲名")

        // 旧文件没有 fixedTitle 键,照旧解得出来。
        let legacy = try? JSONDecoder().decode(
            PlayerArtistFix.State.self, from: Data(#"{"bundle":"b","title":"t","artist":"a","unreliable":true}"#.utf8))
        expectEqual(legacy?.fixedTitle, "", "曲名纠正: 没有 fixedTitle 键的旧文件解成空串")
        expectEqual(legacy?.stableField, "", "曲名纠正: 没有 stableField 键的旧文件解成空串(按曲名比)")
    }

    // ---- 歌词在 title 里:按原样的 artist 当范围 ----
    // 反过来的那类播放器:title 每唱一句换一次,「歌名 - 歌手」塞在 artist 里。拿 title 比只对得上
    // 一拍,所以适用范围改按原样的 artist;曲目身份剔掉曲名、留原样的 artist。
    do {
        let bundle = "com.example.lyricplayer"
        let rawArtist = "邓丽君 - 漫步人生路"
        let fix = PlayerArtistFix.State(bundle: bundle, artist: "邓丽君", fixedTitle: "漫步人生路",
                          stableField: "artist", rawArtist: rawArtist, unreliable: true)
        func snapshot(artist: String, title: String) -> MediaControlSnapshot? {
            let json = """
                {"title":"\(title)","artist":"\(artist)","bundleIdentifier":"\(bundle)","duration":212}
                """
            return try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(json.utf8))
        }

        let lines = ["作曲: 中岛美雪", "在你身边路虽远未疲倦", "伴你漫步一段又一段"]
        let applied = lines.compactMap { PlayerArtistFix.applied(to: snapshot(artist: rawArtist, title: $0), state: fix) }
        expectEqual(applied.count, 3, "歌词在 title 里: 三拍都拿到了快照")
        expectEqual(Set(applied.map { "\($0.artist ?? "")|\($0.title ?? "")" }), ["邓丽君|漫步人生路"],
                    "歌词在 title 里: 每一拍都换成同一对真身份")
        expectEqual(PlayerArtistFix.applied(to: snapshot(artist: "别人 - 别的歌", title: "歌词"), state: fix)?.title, "歌词",
                    "歌词在 title 里: 原样 artist 对不上的快照原样放行")
        expectEqual(PlayerArtistFix.displayArtist(bundle: bundle, title: "漫步人生路", artist: "邓丽君", state: fix), "邓丽君",
                    "歌词在 title 里: 拿换过的快照问显示署名,照常显示")

        let keys = lines.map { PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: rawArtist, title: $0, state: fix) }
            + [PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: "邓丽君", title: "漫步人生路", state: fix)]
        expectEqual(Set(keys).count, 1, "歌词在 title 里: 歌词怎么换、换没换过,曲目身份都是同一个")
        expectEqual(keys.first, "\(rawArtist)|", "歌词在 title 里: 身份剔掉曲名、留原样的 artist")
        // 换歌那一拍,文件里还是上一首:身份照样不含曲名,不会一句一个身份。
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: bundle, artist: "陈慧琳 - 记事本", title: "第一句歌词", state: fix),
                    "陈慧琳 - 记事本|", "歌词在 title 里: 纠正还没跟上的那一首,身份同样不含曲名")
    }

    // ---- 上一个实例留下的 media-control stream 子进程 ----
    do {
        let marker = "/Applications/Lyrimuse.app/Contents/Resources/media-control/"
        let adapter = "/usr/bin/perl \(marker)bin/../lib/media-control/mediaremote-adapter.pl \(marker)bin/../Frameworks/MediaRemoteAdapter.framework \(marker)bin/../lib/media-control/MediaRemoteAdapterTestClient"
        let ps = [
            "52232     1 \(adapter) stream",
            "10770 10730 \(adapter) stream",
            "  401     1 \(adapter) get",
            "  402     1 /usr/bin/perl /Other.app/Contents/Resources/media-control/bin/../lib/media-control/mediaremote-adapter.pl x stream",
        ].joined(separator: "\n")
        expectEqual(MediaControlStreamWatcher.orphanedStreamPIDs(psOutput: ps, bundleMarker: marker), [52232],
                    "孤儿 stream: 只认父进程是 1、本 App 包、参数是 stream 的那个")
    }
}

/// `treeWalkChecks` 用的界面树节点。
private final class WalkNode {
    let id: Int
    let tag: Int
    var children: [WalkNode] = []
    init(_ id: Int, tag: Int = 0) { self.id = id; self.tag = tag }
}

/// 在别的 App 的界面树里找节点(`TreeWalk`):不随树深吃线程栈、绕圈的树停得下来,先后顺序和「在容器里才算」跟递归写法一样。
/// 见 07 章决策 243。
private func treeWalkChecks() {
    /// 在 256K 的小栈上跑,跑完才返回。
    func onSmallStack(_ body: @escaping () -> Int?) -> Int? {
        nonisolated(unsafe) var out: Int?
        nonisolated(unsafe) let work = body
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { out = work(); done.signal() }
        thread.stackSize = 256 * 1024
        thread.start()
        done.wait()
        return out
    }
    // 两万层的链:递归写法在这么小的栈上会爆。链按数组留着、最后逐个拆开,不然释放时自己就是两万层递归。
    let chain = (0..<20_000).map { WalkNode($0) }
    for i in 1..<chain.count { chain[i - 1].children = [chain[i]] }
    defer { chain.forEach { $0.children = [] } }
    let deep = onSmallStack {
        TreeWalk.first(in: [chain[0]], limit: 100_000, maxDepth: .max, children: { $0.children }) { n, _ in (true, n.id == 19_999) }?.id
    }
    expectEqual(deep, 19_999, "界面树查找: 两万层的树在小栈线程上找得到、不爆栈")

    // 子节点里有自己(屏幕锁着时 App 元素就是这样)和绕回上一层的:按深度、按总数都停得下来,别的分支照样找得到。
    let app = WalkNode(0), loop = WalkNode(1), target = WalkNode(2)
    app.children = [app, target]
    loop.children = [loop]
    defer { app.children = []; loop.children = [] }
    var visited = 0
    let stopped = onSmallStack {
        TreeWalk.first(in: [loop], limit: 1_000_000, children: { $0.children }) { _, _ in visited += 1; return (true, false) }?.id
    }
    expectEqual([stopped, visited], [nil, TreeWalk.maxDepth], "界面树查找: 绕回自己的树看到深度上限就停")
    expectEqual(TreeWalk.first(in: [app], limit: 1_000, children: { $0.children }) { n, _ in (true, n.id == 2) }?.id, 2,
                "界面树查找: 绕回自己的那一支走到头,旁边那一支照样看")
    visited = 0
    _ = TreeWalk.first(in: [app, app], limit: 37, children: { $0.children }) { _, _ in visited += 1; return (true, false) }
    expectEqual(visited, 37, "界面树查找: 所有起点合计最多看 limit 个")

    // 跟递归写法逐个目标比:找到的是同一个节点。
    func recursive(_ roots: [WalkNode], inside: Bool, container: Int?, tag: Int) -> Int? {
        func walk(_ n: WalkNode, _ inside: Bool) -> Int? {
            let now = inside || n.tag == container
            if now, n.tag == tag { return n.id }
            for child in n.children { if let hit = walk(child, now) { return hit } }
            return nil
        }
        for root in roots { if let hit = walk(root, inside) { return hit } }
        return nil
    }
    var next = 0
    func grow(_ depth: Int) -> WalkNode {
        next += 1
        let node = WalkNode(next, tag: (next * 7919) % 23)
        if depth > 0 { node.children = (0..<(1 + next % 4)).map { _ in grow(depth - 1) } }
        return node
    }
    let roots = [grow(5), grow(3), grow(4)]
    var differ: [String] = [], hits = 0
    for container in [nil, 3, 11, 19] as [Int?] {
        for tag in 0..<24 {
            let want = recursive(roots, inside: container == nil, container: container, tag: tag)
            let got = TreeWalk.first(in: roots, inside: container == nil, limit: 100_000, children: { $0.children }) { n, inside in
                let now = inside || n.tag == container
                return (now, now && n.tag == tag)
            }?.id
            if want != nil { hits += 1 }
            if want != got { differ.append("\(container ?? -1)/\(tag)") }
        }
    }
    expectEqual(differ, [], "界面树查找: 先后顺序和「在容器里才算」跟递归写法找到同一个")
    expectEqual(hits > 40, true, "界面树查找: 上面那组对比里大半是找得到的")

    let mine = AXUIElementCreateApplication(getpid()), again = AXUIElementCreateApplication(getpid()), other = AXUIElementCreateSystemWide()
    expectEqual([TreeWalk.dropping(mine, from: [again, other, again]).count, TreeWalk.dropping(mine, from: [other]).count,
                 TreeWalk.dropping(mine, from: []).count], [1, 1, 0], "界面树查找: 子节点里去掉它自己")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
    func src(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    expectEqual([sourceHas(src("AmazonMusicFavoriteControl.swift"), "TreeWalk.first(in: MenuBarAX.children(ax, attribute: kAXWindowsAttribute), inside: within == nil, limit:"),
                 sourceHas(src("AmazonMusicModeControl.swift"), "TreeWalk.first(in: MenuBarAX.children(root, attribute: kAXWindowsAttribute), limit:"),
                 sourceHas(src("MenuTitleFavorite.swift"), "return TreeWalk.dropping(e, from: (value as? [AXUIElement]) ?? [])"),
                 sourceHas(src("SodaMusicControl.swift"), "guard depth < 40 else { return [] }"),
                 sourceHas(src("AmazonMusicUIProbe.swift"), "where !CFEqual(k, e) { walk(k, depth + 1")],
                Array(repeating: true, count: 5), "界面树查找 接线: Amazon 两处走显式栈,取子节点时去掉自己,递归的都限深度")
}

/// Amazon 的「喜欢」:只读 LevelDB(表 + 写前日志,取最新版、删除标记生效、坏文件不崩)、资料库记录里认 ASIN、找界面元素的类名判据。
/// 见 07 章决策 150。
private func amazonFavoriteChecks() {
    func varint(_ v: Int) -> [UInt8] {
        var out: [UInt8] = []
        var x = UInt64(v)
        while x >= 0x80 { out.append(UInt8(x & 0x7f) | 0x80); x >>= 7 }
        return out + [UInt8(x)]
    }
    func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xff) } }
    func internalKey(_ user: String, seq: UInt64, deleted: Bool = false) -> [UInt8] {
        Array(user.utf8) + le(seq << 8 | (deleted ? 0 : 1), 8)
    }
    /// 一个不压缩的块:每条都不共享前缀,restart 数组只有一项。
    func block(_ entries: [([UInt8], [UInt8])]) -> [UInt8] {
        var b: [UInt8] = []
        for (k, v) in entries { b += varint(0) + varint(k.count) + varint(v.count) + k + v }
        return b + le(0, 4) + le(1, 4)
    }
    /// 一个数据块 + 索引块 + 尾部的最小 SSTable;块后面跟压缩类型 0 和 4 字节 CRC(读的时候不校验)。
    func table(_ entries: [([UInt8], [UInt8])]) -> [UInt8] {
        let data = block(entries)
        var file = data + [0] + le(0, 4)
        let handle = varint(0) + varint(data.count)
        let index = block([(entries.last!.0, handle)])
        let indexOffset = file.count
        file += index + [0] + le(0, 4)
        var footer = varint(0) + varint(0) + varint(indexOffset) + varint(index.count)
        footer += [UInt8](repeating: 0, count: 40 - footer.count)
        return file + footer + le(0xdb47_7524_8b80_fb57, 8)
    }
    /// 一条 FULL 记录的写前日志,里面一个 WriteBatch。
    func log(seq: UInt64, _ ops: [(String, [UInt8]?)]) -> [UInt8] {
        var batch = le(seq, 8) + le(UInt64(ops.count), 4)
        for (k, v) in ops {
            batch += [v == nil ? 0 : 1] + varint(k.utf8.count) + Array(k.utf8)
            if let v { batch += varint(v.count) + v }
        }
        return le(0, 4) + le(UInt64(batch.count), 2) + [1] + batch
    }
    func record(asin: String, album: String) -> [UInt8] {
        func field(_ name: String, _ value: String) -> [UInt8] {
            le(UInt64(name.utf8.count), 8) + Array(name.utf8) + [0, 0, 0, 0] + le(UInt64(value.utf8.count), 8) + Array(value.utf8)
        }
        return Array("serialization::archive".utf8) + field("albumAsin", album) + field("artistName", "Jay Chou")
            + field("asin", asin) + field("assetType", "AUDIO")
    }

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lyrimuse-selftest-leveldb-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let a = record(asin: "B0AAAAAAA1", album: "B0ALBUMXX1"), b = record(asin: "B0BBBBBBB2", album: "B0AAAAAAA1")
    FileManager.default.createFile(atPath: dir + "/000005.ldb", contents: Data(table([
        (internalKey("album.1", seq: 3), [1]),
        (internalKey("track.ML-a", seq: 5), a),
        (internalKey("track.ML-b", seq: 6), b),
    ])))
    // 写前日志里更新的版本:删掉 a,加上 c;另放一个截断的坏文件和一个乱码的表,读不出就跳过。
    let c = record(asin: "B0CCCCCCC3", album: "B0ALBUMXX3"), followed = record(asin: "B0DDDDDDD4", album: "B0ALBUMXX4")
    FileManager.default.createFile(atPath: dir + "/000009.log",
                                   contents: Data(log(seq: 10, [("track.ML-a", nil), ("track.ML-c", c),
                                                                 ("track.ML-subscription/B0DDDDDDD4", followed),
                                                                 ("track.ML-subscription/B0CCCCCCC3", c)])))
    FileManager.default.createFile(atPath: dir + "/000010.log", contents: Data(Array(log(seq: 20, [("track.ML-b", nil)]).prefix(15))))
    FileManager.default.createFile(atPath: dir + "/000007.ldb", contents: Data((0..<300).map { UInt8(($0 * 37) & 0xff) }))
    let live = LevelDBReader.scan(directory: dir) { $0.starts(with: Array("track.".utf8)) }
    expectEqual(Set(live.keys.map { String(decoding: $0, as: UTF8.self) }), ["track.ML-b", "track.ML-c", "track.ML-subscription/B0DDDDDDD4", "track.ML-subscription/B0CCCCCCC3"],
                "LevelDB: 表里的旧版被日志里的删除盖掉、日志新加的读得到、别的前缀不算、坏文件跳过")
    expectEqual(live[Array("track.ML-c".utf8)], c, "LevelDB: 取到的是整条值")

    // Snappy:字面量 + 重叠拷贝("ab" 再从 2 字节前拷 4 个 = "ababab")。
    expectEqual(LevelDBReader.snappyDecode([6, 1 << 2, 97, 98, (4 - 4) << 2 | 1, 2]).map { String(decoding: $0, as: UTF8.self) },
                "ababab", "Snappy: 字面量加重叠拷贝")
    expectEqual(LevelDBReader.snappyDecode([6, 1 << 2, 97, 98]), nil, "Snappy: 解出来比声明的短就是坏块")
    expectEqual(LevelDBReader.snappyDecode([2, 0 << 2 | 1, 9]), nil, "Snappy: 拷贝的源超出已解出的部分")

    expectEqual(AmazonMusicFavoriteControl.trackASIN(inRecord: b), "B0BBBBBBB2", "Amazon 资料库: 认的是 asin 字段,不是 albumAsin")
    expectEqual(AmazonMusicFavoriteControl.trackASIN(inRecord: Array("serialization::archive".utf8)), nil, "Amazon 资料库: 没有 asin 字段")
    expectEqual(AmazonMusicFavoriteControl.libraryContains(asin: "B0CCCCCCC3", path: dir), true, "Amazon 资料库: 日志里新加的那首在库里")
    expectEqual(AmazonMusicFavoriteControl.libraryContains(asin: "B0AAAAAAA1", path: dir), false,
                "Amazon 资料库: 删掉的那首不在,别的记录的 albumAsin 恰好是它也不算")
    expectEqual(AmazonMusicFavoriteControl.libraryContains(asin: "B0DDDDDDD4", path: dir), false,
                "Amazon 资料库: 只在关注的歌单里出现过的那首(ML-subscription/)不算在库")
    expectEqual(AmazonMusicFavoriteControl.libraryContains(asin: "B0CCCCCCC3", path: dir + "/missing"), nil, "Amazon 资料库: 目录不在读不出")
    expectEqual([AmazonMusicFavoriteControl.isPlayBarArt(["artWrapper", "album", "small"]), AmazonMusicFavoriteControl.isPlayBarArt(["artWrapper", "album", "large"])],
                [true, false], "Amazon 界面: 播放条封面是 small,正在播放页里的大封面不算")
    expectEqual([AmazonMusicFavoriteControl.isDialogConfirm(["btn", "dialogButton", "large", "solid"]), AmazonMusicFavoriteControl.isDialogConfirm(["btn", "dialogButton", "outline"])],
                [true, false], "Amazon 界面: 确认框只按实心那颗(另一颗是取消)")
    expectEqual(AmazonMusicFavoriteControl.isNowPlayingRoot(["x3", "childViewShowing", "nowPlayingShowing", "hasTrackLoaded"]), true,
                "Amazon 界面: 正在播放页开着时根上带 nowPlayingShowing")

    // 洛雪「搜索并播放」链接:data 是整段 JSON 的 URL 编码,解回来字段齐全;& = + 都编码掉。
    func lxPayload(_ url: URL?) -> [String: Any]? {
        guard let url, url.scheme == "lxmusic", url.host == "music", url.path == "/searchPlay",
              let q = url.query, q.hasPrefix("data="), !q.dropFirst(5).contains("&"),
              let json = String(q.dropFirst(5)).removingPercentEncoding,
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        return obj
    }
    let lxPlay = lxPayload(LXMusicLinks.searchPlayURL(
        LXMusicLinks.Track(title: "Me & You = +1", artist: "方大同", album: "危险世界", durationSecs: 259.08), playLater: false))
    expectEqual(lxPlay?["name"] as? String, "Me & You = +1", "洛雪播放链接: 歌名里的 & = + 原样带过去")
    expectEqual(lxPlay?["singer"] as? String, "方大同", "洛雪播放链接: 歌手")
    expectEqual(lxPlay?["albumName"] as? String, "危险世界", "洛雪播放链接: 专辑")
    expectEqual(lxPlay?["interval"] as? String, "04:19", "洛雪播放链接: 时长写成 mm:ss")
    expectEqual(lxPlay?["playLater"] as? Bool, false, "洛雪播放链接: 立刻播放")
    let lxLater = lxPayload(LXMusicLinks.searchPlayURL(LXMusicLinks.Track(title: "晴天", artist: ""), playLater: true))
    expectEqual(lxLater?["playLater"] as? Bool, true, "洛雪播放链接: 稍后播放")
    expectEqual(lxLater?["singer"] == nil && lxLater?["albumName"] == nil && lxLater?["interval"] == nil, true,
                "洛雪播放链接: 没有的字段不带")
    expectEqual(LXMusicLinks.searchPlayURL(LXMusicLinks.Track(title: "  ", artist: "周杰伦"), playLater: false), nil,
                "洛雪播放链接: 没有歌名不给")
    // 洛雪搜索链接(歌手、专辑行)。
    func lxSearchPayload(_ url: URL?) -> [String: Any]? {
        guard let url, url.scheme == "lxmusic", url.host == "music", url.path == "/search",
              let q = url.query, q.hasPrefix("data="), !q.dropFirst(5).contains("&"),
              let json = String(q.dropFirst(5)).removingPercentEncoding,
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        return obj
    }
    expectEqual(lxSearchPayload(LXMusicLinks.searchURL(keywords: " 危险世界 方大同 "))?["keywords"] as? String, "危险世界 方大同",
                "洛雪搜索链接: 搜的字去首尾空白")
    expectEqual(lxSearchPayload(LXMusicLinks.searchURL(keywords: "A&B=+"))?["keywords"] as? String, "A&B=+", "洛雪搜索链接: & = + 原样带过去")
    expectEqual((lxSearchPayload(LXMusicLinks.searchURL(keywords: String(repeating: "字", count: 200)))?["keywords"] as? String)?.count,
                LXMusicLinks.searchMaxLength, "洛雪搜索链接: 截到它校验的上限")
    expectEqual(LXMusicLinks.searchURL(keywords: "  "), nil, "洛雪搜索链接: 空的不给")
    // 「稍后播放」记录:样例跟引擎各读一遍;加、划掉、过期、上限。
    let laterSample = Later.decode(FileIO.read(URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/testdata/lx-play-later.json")))
    expectEqual(laterSample.map(\.title), ["至少还有你", "夜空中最亮的星", "特别的人"], "稍后播放样例: 按先后解出三首")
    expectEqual(laterSample.dropFirst().first?.album == "世界" && laterSample.first?.addedAtMs == 1_792_041_200_000, true,
                "稍后播放样例: 专辑与加入时刻(毫秒)")
    let laterNow = Date(timeIntervalSince1970: 1_792_070_000)
    let added = Later.adding(LXMusicLinks.Track(title: " 晴天 ", artist: "周杰伦", album: "叶惠美"), to: laterSample, now: laterNow)
    expectEqual(added.map(\.title), ["夜空中最亮的星", "特别的人", "晴天"], "稍后播放: 接在末尾,顺手清掉超过 6 小时的")
    expectEqual(added.last?.addedAtMs == 1_792_070_000_000 && added.last?.album == "叶惠美", true, "稍后播放: 记下加入时刻和专辑")
    expectEqual(Later.adding(LXMusicLinks.Track(title: "特别的人", artist: "方大同"), to: added, now: laterNow).map(\.title),
                ["夜空中最亮的星", "晴天", "特别的人"], "稍后播放: 同一首再加挪到末尾,不重复")
    expectEqual(Later.adding(LXMusicLinks.Track(title: "x", artist: " "), to: added, now: laterNow).count, 3, "稍后播放: 没歌手不记")
    expectEqual(Later.removing(title: "特别的人", artist: "方大同 ", from: added, now: laterNow).map(\.title), ["夜空中最亮的星", "晴天"],
                "稍后播放: 洛雪放到了就划掉(去空白、不分大小写)")
    var many: [Later.Entry] = []
    for i in 0..<40 { many = Later.adding(LXMusicLinks.Track(title: "t\(i)", artist: "a"), to: many, now: laterNow) }
    expectEqual(many.count == Later.maxCount && many.first?.title == "t10", true, "稍后播放: 最多记 30 首,丢最早的")
    expectEqual(Later.decode(Later.encode(added)) == added, true, "稍后播放: 写出去读得回来")
    expectEqual(Later.encode(added).map { String(decoding: $0, as: UTF8.self).contains(#""added_at_ms""#) }, true,
                "稍后播放: 键名跟引擎一致")
    expectEqual(Later.decode(Data(#"{"schema":2,"tracks":[]}"#.utf8)).isEmpty, true, "稍后播放: 认不出的版本当没有")
    expectEqual(Later.maxAge, 6 * 3600, "稍后播放: 6 小时,跟引擎 lxMusicPlayLaterTTL 一致")

    // 洛雪开放 API:配置、推送解析、位置外推、认这一首、音量换算、封面换 https。
    let cfg = API.config(in: Data(#"{"setting":{"openAPI.enable":true,"openAPI.port":"23331","openAPI.bindLan":true}}"#.utf8))
    expectEqual(cfg, API.Config(enabled: true, port: 23331, bindLan: true), "洛雪开放 API: 读开关、端口(字符串也认)、局域网")
    expectEqual(API.config(in: Data(#"{"setting":{}}"#.utf8)), API.Config(enabled: false, port: 23330, bindLan: false),
                "洛雪开放 API: 没这几项时按默认(关着、23330)")
    let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    var st = API.State()
    for (event, data) in [("status", #""playing""#), ("name", #""特别的人""#), ("singer", #""方大同""#), ("progress", "28.13"),
                          ("playbackRate", "1"), ("collect", "true"), ("volume", "20"), ("picUrl", #""http://img1.kwcdn.kuwo.cn/a.jpg""#)] {
        st = API.applying(event: event, data: data, to: st, at: t0)
    }
    expectEqual(st.advancing, false, "洛雪开放 API: 头一份进度还不知道在不在走")
    expectEqual(API.position(st, now: t0.addingTimeInterval(0.5)), 28.13, "洛雪开放 API: 进度没走时不外推(恢复后等出声)")
    st = API.applying(event: "progress", data: "28.38", to: st, at: t0.addingTimeInterval(0.25))
    expectEqual(st.advancing, true, "洛雪开放 API: 进度走了")
    expectEqual(API.position(st, now: t0.addingTimeInterval(0.75)).map { abs($0 - 28.88) < 0.001 }, true, "洛雪开放 API: 在走时按速度外推")
    expectEqual(API.position(st, now: t0.addingTimeInterval(9)).map { abs($0 - 29.38) < 0.001 }, true,
                "洛雪开放 API: 最多外推 1 秒(再久没推多半卡住了)")
    func pushed(_ s: API.State, _ progress: String, after secs: Double, status: String? = nil) -> API.State {
        var next = status.map { var b = s; b.status = $0; return b } ?? s
        next = API.applying(event: "progress", data: progress, to: next, at: s.progressAt!.addingTimeInterval(secs))
        return next
    }
    expectEqual(API.progressJumped(from: st, to: pushed(st, "28.646", after: 0.266)), false, "洛雪开放 API: 照常走的下一份不补查")
    expectEqual(API.progressJumped(from: st, to: pushed(st, "28.47", after: 0.53)), true,
                "洛雪开放 API: 恢复后走了一点又停下等设备,落后外推 0.44 秒,马上补查")
    expectEqual(API.progressJumped(from: st, to: pushed(st, "95", after: 0.266)), true, "洛雪开放 API: 拖了进度条,马上补查")
    var held = st
    held.status = "paused"
    expectEqual(API.progressJumped(from: held, to: pushed(held, "28.4", after: 5)), false, "洛雪开放 API: 暂停中进度没动不补查")
    expectEqual(API.progressJumped(from: held, to: pushed(held, "60", after: 5)), true, "洛雪开放 API: 暂停中拖了进度条,马上补查")
    var waiting = held
    waiting.status = "playing"
    waiting.advancing = false
    expectEqual(API.progressJumped(from: waiting, to: pushed(waiting, "28.404", after: 0.14)), false,
                "洛雪开放 API: 等出声时进度蹭一点不算跳(由 advancing 变化补查)")
    var other = pushed(st, "3", after: 0.266)
    other.name = "演员"
    expectEqual(API.progressJumped(from: st, to: other), false, "洛雪开放 API: 换了歌不算跳")
    // 配置文件里的输出设备、音量、静音(开放 API 之外的那一级)。
    let devCfg = API.config(in: Data(#"{"setting":{"player.mediaDeviceId":"9f1c","player.volume":0.8,"player.isMute":false}}"#.utf8))
    expectEqual(devCfg?.mediaDeviceID, "9f1c", "洛雪配置: 输出设备")
    expectEqual(API.outputsToDefaultDevice(devCfg), false, "洛雪配置: 选了别的输出设备,不走默认设备")
    expectEqual(API.outputsToDefaultDevice(API.config(in: Data(#"{"setting":{"player.mediaDeviceId":"default"}}"#.utf8))), true,
                "洛雪配置: default 跟系统走")
    expectEqual(API.outputsToDefaultDevice(API.config(in: Data(#"{"setting":{}}"#.utf8))), true, "洛雪配置: 没这一项按跟系统走")
    expectEqual(API.outputsToDefaultDevice(nil), true, "洛雪配置: 读不到配置按跟系统走")
    expectEqual(API.configVolumePercent(devCfg), 80, "洛雪配置: 音量 0.8 是 80")
    expectEqual(API.configVolumePercent(API.config(in: Data(#"{"setting":{"player.volume":0.8,"player.isMute":true}}"#.utf8))), 0,
                "洛雪配置: 静音算 0")
    expectEqual(API.configVolumePercent(API.config(in: Data(#"{"setting":{"player.volume":3}}"#.utf8))), 100, "洛雪配置: 越界夹住")
    expectEqual(API.configVolumePercent(API.config(in: Data(#"{"setting":{}}"#.utf8))), nil, "洛雪配置: 没有音量这一项为 nil")
    // 系统不报洛雪时用推来的状态合成的读数。
    var full = st
    for (event, data) in [("albumName", #""未来""#), ("duration", "262.4")] {
        full = API.applying(event: event, data: data, to: full, at: t0.addingTimeInterval(0.25))
    }
    let synth = API.nowPlayingSnapshot(full, now: t0.addingTimeInterval(0.75))
    expectEqual(synth?.bundleIdentifier, PlaybackPlayer.lxMusic.bundleIdentifier, "洛雪合成读数: 记在洛雪名下")
    expectEqual(synth?.isMusicApp, true, "洛雪合成读数: 标成音乐播放器的读数(LocalPlaybackSource 只收这种)")
    expectEqual(synth?.title == "特别的人" && synth?.artist == "方大同" && synth?.album == "未来" && synth?.duration == 262.4, true,
                "洛雪合成读数: 歌名、歌手、专辑、时长取推来的")
    expectEqual(synth?.playing == true && synth?.positionIsPrecise == true && synth?.elapsedTime.map { abs($0 - 28.88) < 0.001 } == true,
                true, "洛雪合成读数: 在放、进度在走,位置外推到此刻并标精确")
    var waitingFull = full
    waitingFull.advancing = false
    let waitingSynth = API.nowPlayingSnapshot(waitingFull, now: t0.addingTimeInterval(0.75))
    expectEqual(waitingSynth?.playing == false && waitingSynth?.isWaitingToPlay == true, true, "洛雪合成读数: 报在放而进度没走,等着出声")
    var pausedFull = full
    pausedFull.status = "paused"
    expectEqual(API.nowPlayingSnapshot(pausedFull, now: t0.addingTimeInterval(5))?.playing, false, "洛雪合成读数: 暂停")
    for status in ["error", "stoped"] {
        var s = full
        s.status = status
        expectEqual(API.nowPlayingSnapshot(s, now: t0) == nil, true, "洛雪合成读数: \(status) 不报")
    }
    var nameless = full
    nameless.name = " "
    expectEqual(API.nowPlayingSnapshot(nameless, now: t0) == nil, true, "洛雪合成读数: 没有歌名不报")
    // 播放控制直接发给洛雪:开放 API 优先,再退到 lxmusic://player/…
    func link(_ action: String) -> API.DirectControl { .link(URL(string: "lxmusic://player/" + action)!) }
    expectEqual(API.directControl("toggle-play-pause", arguments: [], apiConnected: true, playing: true),
                [.api(path: "/pause", query: nil), link("togglePlay")], "洛雪直接控制: 在放时切换 = 开放 API 暂停,不成再走链接")
    expectEqual(API.directControl("toggle-play-pause", arguments: [], apiConnected: true, playing: false),
                [.api(path: "/play", query: nil), link("togglePlay")], "洛雪直接控制: 暂停时切换 = 开放 API 播放")
    expectEqual(API.directControl("toggle-play-pause", arguments: [], apiConnected: true, playing: nil), [link("togglePlay")],
                "洛雪直接控制: 说不上在不在放时只走链接")
    expectEqual(API.directControl("next-track", arguments: [], apiConnected: false, playing: nil), [link("skipNext")],
                "洛雪直接控制: 没开开放 API 走链接")
    expectEqual(API.directControl("previous-track", arguments: [], apiConnected: true, playing: true),
                [.api(path: "/skip-prev", query: nil), link("skipPrev")], "洛雪直接控制: 上一首")
    expectEqual(API.directControl("seek", arguments: ["61.500"], apiConnected: true, playing: true),
                [.api(path: "/seek", query: "offset=61.500")], "洛雪直接控制: 跳转只有开放 API")
    expectEqual(API.directControl("seek", arguments: ["61.500"], apiConnected: false, playing: true), [],
                "洛雪直接控制: 没开开放 API 跳不了")
    expectEqual(API.directControl("volume", arguments: [], apiConnected: true, playing: true), [], "洛雪直接控制: 认不出的指令不发")
    expectEqual(API.directControlCommands, Set(["toggle-play-pause", "play", "pause", "next-track", "previous-track", "seek"]),
                "洛雪直接控制: 能直接发的指令")
    expectEqual(API.describes(st, title: "特别的人", artist: "方大同"), true, "洛雪开放 API: 认得出这一首")
    expectEqual(API.describes(st, title: "特别的人", artist: "林俊杰"), false, "洛雪开放 API: 歌手对不上不认")
    expectEqual(API.volumePercent(st), 20, "洛雪开放 API: 音量推的就是 0~100")
    var quiet = st
    quiet.volume = 1
    expectEqual(API.volumePercent(quiet), 1, "洛雪开放 API: 音量 1 是 1%,不是满格")
    expectEqual(st.collect, true, "洛雪开放 API: 收藏")
    let renamed = API.applying(event: "name", data: #""演员""#, to: st, at: t0.addingTimeInterval(1))
    expectEqual(renamed.progress == nil && !renamed.advancing, true, "洛雪开放 API: 换歌时清掉上一首的进度")
    expectEqual(API.httpsCover("http://img1.kwcdn.kuwo.cn/a.jpg")?.absoluteString, "https://img1.kuwo.cn/a.jpg",
                "洛雪开放 API: kwcdn 换成认 https 的主机(同引擎 lxMusicHTTPSCover)")
    expectEqual(API.httpsCover("http://p2.music.126.net/x.jpg")?.absoluteString, "https://p2.music.126.net/x.jpg", "洛雪开放 API: 网易云图床换 https")
    expectEqual(API.httpsCover("data:image/png;base64,AAAA"), nil, "洛雪开放 API: data 地址不给")
    expectEqual(API.httpsCover("http://example.com/a.jpg"), nil, "洛雪开放 API: 没核过的图床不给")
    expectEqual(API.httpsCover(" /data/oss/resource/00/5t/1k/a.webp ")?.absoluteString,
                "https://d.musicapp.migu.cn/data/oss/resource/00/5t/1k/a.webp", "洛雪开放 API: 咪咕不带主机的地址补上主机")
    expectEqual(API.httpsCover("/other/a.jpg"), nil, "洛雪开放 API: 别的不带主机的地址不给")
    // 歌词对时自检:配对、正负号、不同字不配、离太远不配。
    var check = LXMusicLyricCheck(track: "特别的人")
    expectEqual(check.noteTheirs("爱一个人或许要慷慨", at: t0), false, "对时自检: 洛雪先换句,先记着")
    expectEqual(check.noteOurs("爱一个人 或许要慷慨。", at: t0.addingTimeInterval(0.2)), true, "对时自检: 去掉空格标点后配上")
    check.noteOurs("若只想要被爱", at: t0.addingTimeInterval(3))
    check.noteTheirs("若只想要被爱", at: t0.addingTimeInterval(3.1))
    check.noteTheirs("最后没有了对白", at: t0.addingTimeInterval(6))
    check.noteOurs("最后没有了对白", at: t0.addingTimeInterval(20))
    check.noteOurs("Totally different", at: t0.addingTimeInterval(21))
    expectEqual(check.deltas.map { ($0 * 1000).rounded() / 1000 }, [0.2, -0.1], "对时自检: 我们晚为正、早为负;离太远、字对不上不算")
    expectEqual(check.summary().map { abs($0.median - 0.05) < 0.001 && $0.count == 2 }, true, "对时自检: 中位数")

    // 洛雪的「我的收藏」:本地库里 listId 为 love 的那份,按歌名和歌手逐字对。
    let lxDB = NSTemporaryDirectory() + "lyrimuse-selftest-lx-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).db"
    defer { try? FileManager.default.removeItem(atPath: lxDB) }
    let create = Process()
    create.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    create.arguments = [lxDB, """
        CREATE TABLE my_list_music_info (id TEXT, listId TEXT, name TEXT, singer TEXT, source TEXT, interval TEXT, meta TEXT);
        INSERT INTO my_list_music_info VALUES ('kw_1','love','特别的人','方大同','kw','04:19','{}');
        INSERT INTO my_list_music_info VALUES ('kw_2','temp','晴天','周杰伦','kw','04:29','{}');
        INSERT INTO my_list_music_info VALUES ('kw_3','love','It''s You','A''s','kw','03:00','{}');
        """]
    if (try? create.run()) != nil {
        create.waitUntilExit()
        expectEqual(LX.isCollected(title: "特别的人", artist: "方大同", databasePath: lxDB), true, "洛雪收藏: 收藏列表里有")
        expectEqual(LX.isCollected(title: "晴天", artist: "周杰伦", databasePath: lxDB), false, "洛雪收藏: 只在别的列表里不算")
        expectEqual(LX.isCollected(title: "特别的人", artist: "林俊杰", databasePath: lxDB), false, "洛雪收藏: 歌手对不上不算")
        expectEqual(LX.isCollected(title: "It's You", artist: "A's", databasePath: lxDB), true, "洛雪收藏: 名字里的单引号转义")
    }
    expectEqual(LX.isCollected(title: "特别的人", artist: "方大同", databasePath: lxDB + ".missing"), nil, "洛雪收藏: 库不在读不出")

    // 洛雪的歌来自哪个平台看它本地库里的曲目 id 前缀,简介面板给那家的歌曲页。
    expectEqual([PlatformLinks.lxMusicPlatform(songID: "tx_003cSLOO35W3yP"), PlatformLinks.lxMusicPlatform(songID: "wy_28403111"),
                 PlatformLinks.lxMusicPlatform(songID: "kw_4100778"), PlatformLinks.lxMusicPlatform(songID: nil)],
                [.qqMusic, .netease, .kuwo, nil], "洛雪平台: tx_ 是 QQ、wy_ 是网易云、kw_ 是酷我")
    expectEqual(PlatformLinks.lxMusicPlatform(songID: "kg_abc"), nil, "洛雪平台: 酷狗、咪咕等没有能直接拼的歌曲页")
    expectEqual(PlatformLinks.kuwoSongURL(lxSongID: "kw_4100778"), URL(string: "https://www.kuwo.cn/play_detail/4100778"),
                "酷我歌曲页: kw_ 后面的数字拼进 play_detail")
    expectEqual(["kw_", "kw_12a", "tx_4100778", "kw_" + String(repeating: "9", count: 21)].map { PlatformLinks.kuwoSongURL(lxSongID: $0) },
                [nil, nil, nil, nil], "酷我歌曲页: 空的、带字母的、别家前缀、过长的不拼")
    let qqPage = URL(string: "https://y.qq.com/n/ryqq/songDetail/003cSLOO35W3yP")!
    let nePage = URL(string: "https://music.163.com/song?id=28403111")!
    func lxLinks(_ platform: PlatformLinks.Platform?) -> PlatformLinks {
        PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nePage, lxMusicPlatform: platform)
    }
    let lxBundle = PlaybackPlayer.lxMusic.bundleIdentifier
    expectEqual(lxLinks(.qqMusic).songLink(forPlayerBundleID: lxBundle)?.url, qqPage, "洛雪歌曲页: 来自 QQ 给 QQ 那页")
    expectEqual(lxLinks(.netease).songLink(forPlayerBundleID: lxBundle)?.url, nePage, "洛雪歌曲页: 来自网易云给网易云那页")
    expectEqual(lxLinks(nil).songLink(forPlayerBundleID: lxBundle) == nil, true, "洛雪歌曲页: 来自酷狗等别的平台不拿别家顶上")
    let kwPage = URL(string: "https://www.kuwo.cn/play_detail/4100778")!
    let kwLinks = PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nePage,
                                lxMusicPlatform: .kuwo, kuwoSong: kwPage)
    expectEqual(kwLinks.songLink(forPlayerBundleID: lxBundle)?.url, kwPage, "洛雪歌曲页: 来自酷我给酷我那页")
    expectEqual(kwLinks.songWebLink(forPlayerBundleID: lxBundle), kwPage, "洛雪歌曲页: 给 App 外面(Discord)的也是酷我那页")
    expectEqual(kwLinks.songLink(forPlayerBundleID: PlaybackPlayer.qqMusic.bundleIdentifier)?.url, qqPage, "酷我那页只给洛雪,别的播放器照旧")
    let kwBundle = PlaybackPlayer.kuwo.bundleIdentifier
    expectEqual(PlatformLinks.kuwoSongURL(kuwoSongID: "6680"), URL(string: "https://www.kuwo.cn/play_detail/6680"), "酷我歌曲页: 曲目 id 拼进 play_detail")
    expectEqual(["", "12a", "MUSIC_6680", String(repeating: "9", count: 21)].map { PlatformLinks.kuwoSongURL(kuwoSongID: $0) } + [PlatformLinks.kuwoSongURL(kuwoSongID: nil)],
                [nil, nil, nil, nil, nil], "酷我歌曲页: 空的、带字母的、带前缀的、过长的不拼")
    expectEqual(PlatformLinks.kuwoSongURL("https://www.kuwo.cn/play_detail/4049098"), URL(string: "https://www.kuwo.cn/play_detail/4049098"),
                "酷我歌曲页: 引擎存的 kuwo_url 原样给出")
    expectEqual(["", "https://www.kuwo.cn/play_detail/", "http://www.kuwo.cn/play_detail/6680", "https://www.kuwo.cn/play_detail/6680?x=1",
                 "https://kuwo.cn/play_detail/6680", "https://www.kuwo.cn/play_detail/" + String(repeating: "9", count: 21)].map { PlatformLinks.kuwoSongURL($0) },
                [nil, nil, nil, nil, nil, nil], "酷我歌曲页: 引擎存的不是 play_detail/<数字> 形状的不给")
    expectEqual(kwLinks.songLink(forPlayerBundleID: kwBundle)?.platform, .kuwo, "酷我在放给酷我那页")
    expectEqual(kwLinks.songWebLink(forPlayerBundleID: kwBundle), kwPage, "酷我歌曲页: 给 App 外面(Discord)的也是它")
    expectEqual(PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nePage)
                    .songLink(forPlayerBundleID: kwBundle) == nil, true, "酷我没找到歌曲页不拿 QQ / 网易云顶上")

    let kgRaw = "https://www.kugou.com/mixsong/j2sek95.html"
    expectEqual(PlatformLinks.kugouSongURL(kgRaw), URL(string: kgRaw), "酷狗歌曲页: 引擎存的网页歌曲页原样给出")
    expectEqual(["http://www.kugou.com/mixsong/j2sek95.html", "https://www.kugou.com/mixsong/J2SEK95.html",
                 "https://www.kugou.com/mixsong/j2.html", "https://www.kugou.com/mixsong/../x/abcd.html",
                 "https://www.kugou.com/song/j2sek95.html", ""].map { PlatformLinks.kugouSongURL($0) },
                [nil, nil, nil, nil, nil, nil], "酷狗歌曲页: 不是 https、大写、太短、带路径、别的页、空的不认")
    let kgLinks = PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nil,
                                kugouSong: URL(string: kgRaw))
    let kgBundle = PlaybackPlayer.kugou.bundleIdentifier
    expectEqual(kgLinks.songLink(forPlayerBundleID: kgBundle)?.platform, .kugou, "酷狗在放给酷狗那页")
    expectEqual(kgLinks.songWebLink(forPlayerBundleID: kgBundle), URL(string: kgRaw), "酷狗歌曲页: 给 App 外面(Discord)的也是它")
    expectEqual(PlatformLinks(appleMusic: nil, qqSong: nil, qqAlbum: nil, qqArtist: nil, neteaseSong: nil, kugouSong: URL(string: kgRaw)).isEmpty,
                false, "只有酷狗歌曲页也不算空")
    expectEqual(PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nil)
                    .songLink(forPlayerBundleID: kgBundle) == nil, true, "酷狗没找到歌曲页不拿 QQ 顶上")

    let svRaw = "https://www.streetvoice.cn/kjtien/songs/605328/"
    expectEqual([svRaw, "https://www.streetvoice.cn/white_field_zs0/songs/776742/", "https://www.streetvoice.cn/a.b-c/songs/1/"]
                    .map { PlatformLinks.streetVoiceSongURL($0)?.absoluteString },
                [svRaw, "https://www.streetvoice.cn/white_field_zs0/songs/776742/", "https://www.streetvoice.cn/a.b-c/songs/1/"],
                "街声歌曲页: 引擎存的 streetvoice_url 原样给出")
    expectEqual(["", "https://streetvoice.cn/kjtien/songs/605328/", "http://www.streetvoice.cn/kjtien/songs/605328/",
                 "https://www.streetvoice.cn/kjtien/songs/605328", "https://www.streetvoice.cn/songs/605328/",
                 "https://www.streetvoice.cn/kjtien/songs/12a/", "https://www.streetvoice.cn/.x/songs/1/",
                 "https://www.streetvoice.cn/a%2Fb/songs/1/", "https://www.streetvoice.cn/kjtien/albums/605328/",
                 "https://www.streetvoice.cn/kjtien/songs/605328/?x=1", "https://www.streetvoice.cn/kjtien/songs/" + String(repeating: "9", count: 21) + "/",
                 "https://www.streetvoice.cn/" + String(repeating: "a", count: 65) + "/songs/1/"].map { PlatformLinks.streetVoiceSongURL($0) },
                Array(repeating: nil, count: 12), "街声歌曲页: 不带 www、http、少结尾斜杠、缺用户名、id 带字母、点开头、带转义、别的页、带参数、过长的不给")
    let svLinks = PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nil,
                                streetVoiceSong: URL(string: svRaw))
    let svBundle = PlaybackPlayer.streetVoiceCN.bundleIdentifier
    expectEqual(svLinks.songLink(forPlayerBundleID: svBundle)?.platform, .streetVoice, "街声在放给街声那页")
    expectEqual(svLinks.songWebLink(forPlayerBundleID: svBundle), URL(string: svRaw), "街声歌曲页: 给 App 外面(Discord)的也是它")
    expectEqual(PlatformLinks(appleMusic: nil, qqSong: nil, qqAlbum: nil, qqArtist: nil, neteaseSong: nil, streetVoiceSong: URL(string: svRaw)).isEmpty,
                false, "只有街声歌曲页也不算空")
    expectEqual(PlatformLinks(appleMusic: nil, qqSong: qqPage, qqAlbum: nil, qqArtist: nil, neteaseSong: nil)
                    .songLink(forPlayerBundleID: svBundle) == nil, true, "街声没找到歌曲页不拿 QQ 顶上")
    expectEqual(svLinks.songLink(forPlayerBundleID: PlaybackPlayer.qqMusic.bundleIdentifier)?.url, qqPage, "街声那页只给街声,别的播放器照旧")
}

/// 用闸门让 AX 桩停在后台,由主线程的一次事件放行。验证响应与失败契约,不按耗时阈值判断、不操作真实播放器。
@MainActor
private func menuControlDispatchTests() {
    for player in [PlaybackPlayer.qqMusic, .netease, .soda, .mygoMusic] {
        let original = Controller.onControlWithheld
        var reasons: [Controller.WithheldReason] = []
        Controller.onControlWithheld = { reasons.append($0) }
        defer { Controller.onControlWithheld = original }

        func drain(until finished: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !finished(), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        var mainServed = false
        var servedBeforeCompletion = false
        var completed = false
        var successfulCompletions = 0
        Controller.dispatchMenuAccessibility(.playPause, for: player, press: { _, _ in
            started.signal()
            if Thread.isMainThread { return .pressed } // 调用方阻塞的回归直接变成断言失败,不把测试卡住。
            _ = release.wait(timeout: .now() + 2)
            return .menuUnavailable
        }, completion: { route in
            servedBeforeCompletion = mainServed
            if route != nil { successfulCompletions += 1 }
            completed = true
        })
        expectEqual(started.wait(timeout: .now() + 2) == .success, true, "\(player) 菜单控制: 后台开始 AX 工作")
        DispatchQueue.main.async {
            mainServed = true
            release.signal()
        }
        drain { completed }
        release.signal()
        expectEqual(completed && servedBeforeCompletion, true, "\(player) 菜单控制: AX 等待期间主线程能服务事件")
        expectEqual(successfulCompletions, 0, "\(player) 菜单控制: 菜单失败不能回报成功通路")
        expectEqual(reasons, [.unavailable], "\(player) 菜单控制: 菜单失败只回报一次,不静默成功")

        let cases: [(Command, Outcome, Controller.WithheldReason?)] = [
            (.nextTrack, .notTrusted, .accessibilityPermissionRequired),
            (.previousTrack, .playerNotRunning, .unavailable),
            (.playPause, .pressFailed(code: -25204), .unavailable),
            (.nextTrack, .pressed, nil),
        ]
        for (command, outcome, reason) in cases {
            reasons = []
            completed = false
            var sentResult: Controller.ControlRoute?
            var callbackOnMain = false
            let presses = DispatchSemaphore(value: 0)
            Controller.dispatchMenuAccessibility(command, for: player, press: { actualCommand, actualPlayer in
                if actualCommand == command && actualPlayer == player { presses.signal() }
                return outcome
            }, completion: { route in
                sentResult = route
                callbackOnMain = Thread.isMainThread
                if route != nil { successfulCompletions += 1 }
                completed = true
            })
            drain { completed }
            expectEqual(completed && callbackOnMain, true, "\(player) 菜单控制: \(outcome) 完成回调在主线程")
            expectEqual(sentResult, outcome == .pressed ? .menuAccessibility(player, command) : nil, "\(player) 菜单控制: \(outcome) 只有 AXPress 成功才回报送出")
            expectEqual(reasons, reason.map { [$0] } ?? [], "\(player) 菜单控制: \(outcome) 的失败分类由控制层决定")
            expectEqual(presses.wait(timeout: .now()) == .success && presses.wait(timeout: .now()) == .timedOut,
                        true, "\(player) 菜单控制: \(outcome) 只尝试一次动作")
        }
        expectEqual(successfulCompletions, 1, "\(player) 菜单控制: 只有成功命令回报一次完成通路")
    }
    // ---- 播放器控制与读数的几处硬约束(16 章模块审计) ----
    do {
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local")
        func read(_ name: String) -> String {
            (try? String(contentsOf: local.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let menuBar = read("MenuTitleFavorite.swift")
        expectEqual(sourceBytes(menuBar, contain: "return TreeWalk.dropping(e, from: (value as? [AXUIElement]) ?? []).map { timed($0, timeout: timeout) }")
                    && sourceBytes(menuBar, contain: "return timed(value as! AXUIElement)")
                    && sourceBytes(menuBar, contain: "press: { MenuBarAX.press(found.element) },")
                    && sourceBytes(menuBar, contain: "guard press() else { return .ignored }"), true,
                    "播放器控制(契约): 菜单栏取到的每个元素都设超时,按「喜欢」之前看它灰没灰")
        let reampSource = read("ReampMenuControl.swift")
        expectEqual(sourceBytes(read("QQMusicMenuControl.swift"), contain: "return MenuBarAX.press(item.element)")
                    && sourceBytes(reampSource, contain: "MenuBarAX.press(items.shuffle) { applied.shuffle = target.shuffle }")
                    && sourceBytes(reampSource, contain: "if applied != current { pending.withLock { $0 = (applied, now) } }"), true,
                    "播放器控制(契约): QQ、Reamp 的模式按之前看灰没灰,Reamp 只把真按下去的记成刚按过")
        expectEqual(sourceBytes(read("PlaybackMenuControl.swift"), contain: "guard let pid = PlayerProcess.pid(bundleID: player.bundleIdentifier)")
                    && sourceBytes(read("AmazonMusicFavoriteControl.swift"), contain: "guard let pid = PlayerProcess.pid(bundleID: bundleID)")
                    && sourceBytes(read("AmazonMusicModeControl.swift"), contain: "let pid = PlayerProcess.pid(bundleID: bundleID)")
                    && sourceBytes(menuBar, contain: "let pid = PlayerProcess.pid(bundleID: bundleID)"), true,
                    "播放器控制(契约): 后台线程上按 bundle id 找进程都走 PlayerProcess(NSRunningApplication 偶尔返回空)")
        let amazonFavorite = read("AmazonMusicFavoriteControl.swift")
        expectEqual(sourceBytes(amazonFavorite, contain: "guard let button, stillSame(), AXUIElementPerformAction(button")
                    && sourceBytes(amazonFavorite, contain: "guard stillSame() else { return false }")
                    && sourceBytes(amazonFavorite, contain: "currentTrackASIN() == asin && FavoriteTrackCheck.stillPlaying(shown, player: .amazonMusic)"), true,
                    "播放器控制(契约): Amazon 加减资料库按下去之前核对还是同一首")
        expectEqual(sourceBytes(read("AmazonMusicUIProbe.swift"), contain: "if emptyRebuilds >= emptyRebuildLimit, samples.isEmpty { break }"), true,
                    "播放器读数(契约): Amazon 界面里读不到时间时不一直开关重建网页树")
        let controller = read("MusicPlaybackController.swift")
        expectEqual(sourceBytes(controller, contain: "musicRunningGuard + #\"tell application \"Music\" to get")
                    && sourceBytes(controller, contain: "_ = withhold(command, reason: \"media-control binary not found\")"), true,
                    "播放器控制(契约): 读「喜欢」不把退了的 Music 拉起来,找不到 media-control 时回报控制不可用")
        expectEqual(sourceBytes(read("LXMusicFavoriteControl.swift"), contain: "[\"-init\", \"/dev/null\", \"-batch\""), true,
                    "播放器读数(契约): 洛雪收藏查询不读 ~/.sqliterc")
        expectEqual(sourceBytes(read("MediaControlStreamWatcher.swift"), contain: "guard !stopped, process != nil else { return }"), true,
                    "播放器读数(契约): media-control 流退出之后才轮到的数据块不要")
        let ownDir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().path + "/"
        expectEqual(PlayerProcess.pids(executableUnder: ownDir).contains(getpid()), true, "按可执行文件路径找得到进程(找自己)")
        let macOS = "/Applications/Serato DJ Lite.app/Contents/MacOS/"
        expectEqual([PlayerProcess.isAppExecutable(macOS + "Serato DJ Lite", mainExecutable: macOS + "Serato DJ Lite", macOSDirectory: macOS),
                     PlayerProcess.isAppExecutable(macOS + "crashpad_handler", mainExecutable: macOS + "Serato DJ Lite", macOSDirectory: macOS),
                     PlayerProcess.isAppExecutable(macOS + "crashpad_handler", mainExecutable: nil, macOSDirectory: macOS),
                     PlayerProcess.isAppExecutable("/Applications/Other.app/Contents/MacOS/x", mainExecutable: nil, macOSDirectory: macOS)],
                    [true, false, true, false],
                    "按主程序认 App 进程: 知道主程序时同目录的 crashpad_handler 不算,不知道时退回整个目录")
        reampAppFileNames()
        expectEqual(sourceBytes(read("PlayerProcess.swift"), contain: "if let pid = appPIDs(bundleURL: url, in: table).first(where: { $0 != gone })"), true,
                    "播放器进程(契约): 按内核进程表兜底时只认主程序")
        expectEqual(sourceBytes(read("PlayerProcess.swift"), contain: "in isAppExecutable(installedPath(path), mainExecutable: main,"), true,
                    "播放器进程(契约): 进程路径先换回装着的那份再比主程序")
        iPadAppPaths()
        expectEqual(PlayerProcess.pid(bundleID: "me.yudaotor.lyrimuse.no-such-player"), nil, "没装的 bundle id 找不到进程")
    }
}

/// Reamp 1.x 装出来是 reAMP.app、2.x 是 Reamp.app:两种文件名都按 bundle id 和主程序认得出在跑的那份,只差大小写的路径也算。
private func reampAppFileNames() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-reamp-\(getpid())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let id = PlaybackPlayer.reamp.bundleIdentifier
    let info = ["CFBundleExecutable": "Reamp", "CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
    let apps = [("1", "reAMP.app"), ("2", "Reamp.app")].map { version, file -> (id: String?, executable: String, url: URL) in
        let url = folder.appendingPathComponent(version).appendingPathComponent(file)
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try? FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try? Data().write(to: macOS.appendingPathComponent("Reamp"))
        try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return (Bundle(url: url)?.bundleIdentifier, macOS.appendingPathComponent("Reamp").resolvingSymlinksInPath().path, url)
    }
    expectEqual(apps.map(\.id), [id, id], "Reamp 文件名: reAMP.app、Reamp.app 都是同一个 bundle id")
    let table = PlayerProcess.ProcessTable { [(pid_t(501), "/usr/bin/other"), (pid_t(502), apps[0].executable), (pid_t(503), apps[1].executable)] }
    expectEqual(apps.map { PlayerProcess.appPIDs(bundleURL: $0.url, in: table) }, [[502], [503]], "Reamp 文件名: 两种文件名的进程各认各的")
    let old = "/Applications/reAMP.app/Contents/MacOS/", new = "/Applications/Reamp.app/Contents/MacOS/"
    expectEqual([PlayerProcess.isAppExecutable(new + "Reamp", mainExecutable: old + "Reamp", macOSDirectory: old),
                 PlayerProcess.isAppExecutable(old + "Reamp", mainExecutable: new + "Reamp", macOSDirectory: new),
                 PlayerProcess.isAppExecutable(new + "Reamp", mainExecutable: nil, macOSDirectory: old),
                 PlayerProcess.isAppExecutable(new + "Reamp2", mainExecutable: old + "Reamp", macOSDirectory: old)],
                [true, true, true, false], "Reamp 文件名: 登记的和磁盘上的只差大小写也认,别的程序不认")
}

/// iPad 版(iOS App 跑在 Mac 上)跑起来时进程在只读挂载点下面,路径形状照 iPad 版 foobar2000 在跑时读到的写。
private func iPadAppPaths() {
    let folders = "/private/var/folders/7t/2fdb1x2x7s1d05b7ff5tg1kr0000gp/"
    let point = folders + "X/3EE2DC97-CD71-57A9-B333-EFEF222E993D", source = "/Applications/foobar2000 2.app/Wrapper"
    let running = point + "/d/Wrapper/foobar2000.app/foobar2000", installed = source + "/foobar2000.app/foobar2000"
    func path(_ raw: String, _ source: String, _ point: String) -> String { PlayerProcess.installedPath(raw) { _ in (source, point) } }
    expectEqual([path(running, source, point), path(folders + "T/AppTranslocation/U/d/Foo.app/Contents/MacOS/Foo", "/Users/a/Downloads/Foo.app", folders + "T/AppTranslocation/U"),
                 path(point + "/d/Other/x", source, point), PlayerProcess.installedPath("/bin/ls"), PlayerProcess.installedPath(folders + "没有这个文件")],
                [installed, "/Users/a/Downloads/Foo.app/Contents/MacOS/Foo", point + "/d/Other/x", "/bin/ls", folders + "没有这个文件"],
                "进程路径: 挂载点下面的换回装着的那份,别的原样")

    // 三种包:Mac App、iPad 版外层、在跑时系统给的里层。
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("lyri-ipad-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: base) }
    let mac = base.appendingPathComponent("Bar.app"), ipad = base.appendingPathComponent("Foo.app"), bare = base.appendingPathComponent("Bare.app")
    let inner = ipad.appendingPathComponent("Wrapper/Payload.app")
    for dir in [mac.appendingPathComponent("Contents"), inner, bare] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    for dir in [mac.appendingPathComponent("Contents"), inner] { try? Data().write(to: dir.appendingPathComponent("Info.plist")) }
    let innerPlist = inner.appendingPathComponent("Info.plist").resolvingSymlinksInPath().path
    expectEqual([mac, ipad, inner, bare].map { PlayerProcess.infoPlistURL(ofAppAt: $0)?.resolvingSymlinksInPath().path },
                [mac.appendingPathComponent("Contents/Info.plist").resolvingSymlinksInPath().path, innerPlist, innerPlist, nil],
                "App 包的 Info.plist: Mac App、iPad 版外层、在跑时给的里层都找得到")
}

/// 写「喜欢」之前核对点的是不是在放的这首(07 章决策 244)。
private func favoriteTrackChecks() {
    let tags = { (title: String, artist: String) in PlaybackStateFile.Tags(title: title, artist: artist, album: "") }
    func same(_ shown: PlaybackStateFile.Tags?, _ title: String?, _ artist: String?, _ player: PlaybackPlayer = .qqMusic) -> Bool {
        FavoriteTrackCheck.matches(shown: shown, title: title, artist: artist, player: player)
    }
    expectEqual([same(tags("晴天", "周杰伦"), "晴天", "周杰伦"), same(tags("晴天", "周杰伦"), "七里香", "周杰伦"),
                 same(tags("晴天", "周杰伦"), "晴天", "刘瑞琦"), same(tags("晴天", "周杰伦"), nil, nil),
                 same(tags("Tek It", "Cafuné"), "tek it", "C\u{200B}afuné")], [true, false, false, false, true],
                "喜欢核对: 歌名歌手都对上才是同一首,大小写和零宽空格不影响")
    expectEqual([same(nil, "晴天", "周杰伦"), same(tags("", ""), "晴天", "周杰伦"), same(tags("晴天", ""), "晴天", "周杰伦"),
                 same(tags("晴天", "周杰伦"), "晴天", "")], [true, true, true, true], "喜欢核对: 不知道点的是哪首不核,歌手有一边空只比歌名")
    expectEqual(PlaybackPlayer.allCases.filter { same(tags("晴天", "周杰伦"), "晴天", "上一首的歌手", $0) },
                [.kugou, .soda].filter { PlaybackPlayer.allCases.contains($0) }.sorted { a, b in
                    PlaybackPlayer.allCases.firstIndex(of: a)! < PlaybackPlayer.allCases.firstIndex(of: b)!
                }, "喜欢核对: 只有汽水(歌手晚到)和酷狗(歌手位放歌词)只比歌名")

    // 汽水换歌先换歌名、约 0.5 秒后才补上歌手:这一下还是同一首。
    func late(_ from: String, _ to: String, _ title: String, _ since: TimeInterval, _ player: PlaybackPlayer = .soda) -> Bool {
        MusicPlaybackController.isLateArtist(from: from, to: to, title: title, sinceTitleChange: since, player: player)
    }
    expectEqual([late("晴天|旧歌手", "晴天|周杰伦", "晴天", 0.5), late("晴天|", "晴天|周杰伦", "晴天", 0.5), late("七里香|周杰伦", "晴天|周杰伦", "晴天", 0.5),
                 late("晴天|旧歌手", "晴天|周杰伦", "晴天", 5), late("晴天|旧歌手", "晴天|周杰伦", "晴天", 0.5, .qqMusic), late("|", "|周杰伦", "", 0.5)],
                [true, true, false, false, false, false], "喜欢: 汽水只补上歌手的算同一首,换了歌名、隔久了、别家都不算")

    // Kaset 屏上写的是最先报的那份,放着放着会换成网页上的写法。
    func reading(_ title: String, _ id: String?) -> KasetPlayerInfo.Reading {
        KasetPlayerInfo.Reading(title: title, artist: "周杰伦", videoID: id, duration: 200, position: 1, isPlaying: true, isPaused: false,
                                playerDuration: 200, trackDuration: 200, artworkURL: nil)
    }
    let first = KasetPlayerInfo.FirstReport(videoID: "aaaaaaaaaaa", title: "晴天", artist: "周杰伦")
    func shown(_ now: KasetPlayerInfo.Reading, _ title: String, _ first: KasetPlayerInfo.FirstReport?) -> Bool {
        KasetPlayerInfo.isShown(now, shown: tags(title, "周杰伦"), first: first)
    }
    expectEqual([shown(reading("Sunny Day (Official Video)", "aaaaaaaaaaa"), "晴天", first), shown(reading("晴天", "bbbbbbbbbbb"), "晴天", first),
                 shown(reading("七里香", "bbbbbbbbbbb"), "晴天", nil), shown(reading("晴天", "bbbbbbbbbbb"), "晴天", nil),
                 KasetPlayerInfo.isShown(reading("七里香", nil), shown: nil, first: nil)], [true, false, false, true, true],
                "喜欢核对: Kaset 按 videoId 认,没有最先那份时按歌名")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func src(_ name: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
    let local = "LyrimuseCore/Local/"
    let dispatch = sourceBody("public static func setFavorited(_ value: Bool, for player: PlaybackPlayer, shown: PlaybackStateFile.Tags? = nil) -> FavoriteWriteResult {",
                              in: src(local + "MusicPlaybackController.swift"))
    expectEqual(dispatch.components(separatedBy: "\n").filter { $0.contains("(value") && !$0.contains("shown: shown") }.map { $0.trimmingCharacters(in: .whitespaces) },
                ["return FavoriteWriteResult(landed: setFavorited(value))"], "喜欢接线: 除了 Apple Music,每家写入都带着点的是哪首")
    let checked: [(String, String)] = [
        ("QQMusicMenuControl", "favorite.set(value) { FavoriteTrackCheck.stillPlaying(shown, player: .qqMusic) }"),
        ("NetEaseMenuControl", "favorite.set(value) { FavoriteTrackCheck.stillPlaying(shown, player: .netease) }"),
        ("KugouMenuControl", "favorite.set(value) { FavoriteTrackCheck.stillPlaying(shown, player: .kugou) }"),
        ("KuwoFavoriteControl", "favorite.set(value) { FavoriteTrackCheck.stillPlaying(shown, player: .kuwo) }"),
        ("KuwoFavoriteControl", "let state = engineState(), state.favorited, state.removesOther {"),
        ("SodaMusicControl", "MenuTitleFavorite.attempt(value, stillSame: { FavoriteTrackCheck.stillPlaying(shown, player: .soda) }, read: {"),
        ("AnyListenControls", "MenuTitleFavorite.attempt(value, stillSame: { FavoriteTrackCheck.stillPlaying(shown, player: .anyListen) }, read:"),
        ("MyGoFavoriteControl", "guard stillSame() else { return .skipped }\nguard pressMenuItem() == .pressed else { return .ignored }"),
        ("LXMusicFavoriteControl", "guard stillPlaying(shown) else { return .skipped }\nguard send(value) else { return .ignored }"),
        ("PearDesktopAPI", "guard stillSame() else { return .skipped }\nif current == value { return .landed }"),
        ("YtmRsRemote", "guard stillSame(frame) else { return .skipped }"),
        ("MyGoFavoriteControl", "func stillSame() -> Bool { FavoriteTrackCheck.stillPlaying(shown, player: .mygoMusic) }"),
        ("LXMusicFavoriteControl", "return FavoriteTrackCheck.matches(shown: shown, title: api.name, artist: api.singer, player: .lxMusic)\n}\nreturn FavoriteTrackCheck.stillPlaying(shown, player: .lxMusic)"),
        ("PearDesktopAPI", "return Self.describes(song, title: shown.title, artist: shown.artist, duration: nil)\n}\nguard let current = liked()"),
        ("YtmRsRemote", "func stillSame(_ frame: Frame) -> Bool {\nFavoriteTrackCheck.matches(shown: shown, title: frame.title, artist: frame.artist, player: .ytmRs)\n}"),
        ("FavoriteTrackCheck", "guard let now = NowPlayingClientsProbe.snapshot(forBundleID: bundleID), now.title?.isEmpty == false else { continue }"),
    ]
    expectEqual(checked.filter { !sourceHas(src(local + $0.0 + ".swift"), $0.1) }.map(\.0), [], "喜欢接线: 各家按之前都当场核一次点的是不是在放的这首")
}
