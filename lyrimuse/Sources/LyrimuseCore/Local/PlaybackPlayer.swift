import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// Lyrimuse 读取"本地正在播放"状态的目标 App——rawValue 跟引擎侧的 playerXxx 常量
// 逐字对应(两侧现在都由 shared/players.json 生成,不再靠人守),这是两侧通过共享 json
// 文件("player" 字段)交换的字符串。四个
// 具体 App 对应两条完全不同的读取路径(见 MediaControlClient.swift
// 的注释):Apple Music 走 AppleScript 直接问 Music.app 要;QQ 音乐/网易云音乐/酷狗音乐都没有
// AppleScript 支持(用 `sdef`/PlistBuddy 核实过,两者都压根没有 .sdef、也没开
// NSAppleScriptEnabled),共用同一条系统级 MediaRemote 路径(经内置的 media-control
// 二进制读,不需要用户单独安装任何东西),只是各自的 bundleIdentifier 不同。Spotify
// 虽然自己有完整的 AppleScript 支持(跟 QQ/网易云不一样),但它同样会把播放状态发布进
// 系统级 MediaRemote(实测坐实:`media-control get`/控制指令对 Spotify 都
// 正常工作,读到的字段形状跟 Apple Music/QQ音乐/网易云音乐完全一致),没有必要为它单独
// 写一套 AppleScript 集成、多背一份"自动化"权限依赖——归到跟 QQ/网易云同一条路径。
//
// 具体选好某一个 App 是一个用户显式选择、持久化的设置,不是运行时按"当前谁在前台/谁
// 最近更新过"自动判定——多个播放器同时开着时自动判定天然有歧义,显式选择完全绕开这个
// 问题。新增的 .auto 是这条原则的例外:它不是"不自动判定",而是主动把"系统
// 当前认定的唯一 Now Playing 来源是谁"这件事直接交给系统本身仲裁——媒体系统(macOS 的
// MediaRemote/Control Center)本来就只会有一个"当前正在播放"焦点,不是这个 App 自己在
// 猜。.auto 因此不对应任何单一固定的 bundle id(bundleIdentifier 返回空字符串,调用方
// 按"没有唯一确定的目标 App"处理,比如"打开 Lyrimuse 时唤起播放器"这类需要一个具体
// App 才有意义的联动直接跳过),真正的检测逻辑在 MediaControlClient.fetchSnapshot
// 里:问 media-control 当前是谁在报告 Now Playing,核对是不是内置播放器或信任列表里的
// 播放器;认出的播放器有自己的读法(Apple Music / Spotify / Kaset)就换那条读,拿不到
// (没权限 / 不可达)就退回 media-control 本身的读数,不会整个放弃。
//
// 枚举本体(case、bundleIdentifier、nativeLyricSource、positionTierID、
// builtin(forBundleID:))现在由 scripts/gen-players.py 从 shared/players.json 生成,
// 在同目录的 PlaybackPlayer+Generated.swift —— 接一个新播放器改那份 JSON,不改这里。
// 上面这段设计背景留在手写文件里:它讲的是"为什么这么设计",不随播放器清单变动。


extension Set where Element == PlaybackPlayer {
    /// 排除掉"自动识别"之后,集合里唯一剩下的那个具体播放器——没有具体播放器(纯 auto)
    /// 或者选了两个以上时返回 nil,交给调用方各自的兜底(idlePlayer/companion-launch/
    /// "打开 Lyrimuse 时启动 X"这类"只在能唯一确定时才动作,含糊就不猜"场景用)。
    /// LyrimuseCore(PlaybackPlayerPreference.soleExplicitPlayer)和 App target
    /// (FeatureSettingsStore.players 直接用)共用同一份逻辑,不重复各写一份。
    public var soleExplicitPlayer: PlaybackPlayer? {
        let specific = subtracting([.auto])
        return specific.count == 1 ? specific.first : nil
    }

    /// 这个配置下,**哪几个播放器的 AppleScript 路会被走到** —— 也就是该向用户要哪几份
    /// 「自动化」权限。设置页那张卡和引导页那一步列的就是这个列表,顺序固定(`allCases`)。
    ///
    /// 两条判据合起来:
    ///   · 哪些播放器**本身**需要这份权限 —— `PlaybackPlayer.needsAutomationPermission`
    ///     (生成字段,源头是 shared/players.json:有 AppleScript 字典且本仓真在用);
    ///   · 含 `auto` 时**全部**都算 —— auto 按超集处理,在播的是哪家由系统焦点仲裁决定,
    ///     而 `adaptedSnapshot` 的分派**只看 bundle id、完全不看 features.players**,
    ///     只要在播的是 Music.app 或 Spotify 就会走它们各自那条 AppleScript 路;焦点被别的
    ///     App 抢走时还会同步退回(`snapshotAfterFocusLost`)。
    ///
    /// 这里回答的只是"该向用户要哪几份权限"。**不是**
    /// `PlaybackPlayerPreference.isExclusivelyAppleMusic` 的替代品 —— 那一条问的是更强的
    /// "该不该绕开 media-control 的焦点仲裁、把指令直接导向 Music.app"(`dispatch()` /
    /// `checkForCurrentPlayer` 用)。混用会让多选 / auto 下的播放控制武断地打给 Music.app。
    ///
    /// **别把这个列表再按"装没装这个 App"过滤进纯函数里**:那是运行期的事实
    /// (`NSWorkspace`),留在视图层(`PlayerAutomationPermissions`)。判据要能被 selftest
    /// 直接钉住,不该依赖这台机器上装了什么。
    public var playersNeedingAutomation: [PlaybackPlayer] {
        let all = PlaybackPlayer.allCases.filter(\.needsAutomationPermission)
        guard !contains(.auto) else { return all }
        return all.filter { contains($0) }
    }

    /// 上面那份列表空不空 —— 设置页那张卡、引导页那一步要不要出现。
    public var needsAnyAutomation: Bool { !playersNeedingAutomation.isEmpty }

    /// 这个配置下,引擎要读**哪几个播放器的私有容器** —— 也就是「完全磁盘访问」那一行要替
    /// 哪几家说话。设置页那张卡和引导页那一步列的就是这个列表,顺序固定(`allCases`)。
    ///
    /// 判据同 `playersNeedingAutomation`:播放器本身要不要(`needsFullDiskAccess`,源头
    /// shared/players.json,引擎侧按真实路径对账)+ 含 `auto` 时按超集全部都算。
    /// 同样**不**在这里按「装没装」过滤,那一层留在视图层。
    /// 例外:「播客」(只读文字稿,`.readsTranscripts`)是系统自带、永远算装了,文字稿又只是可选增强,含 `auto` 时不算进超集,
    /// 不然所有默认「自动识别」的用户都多一行权限、没授权的还多一条体检缺口;明确勾了它才列。授权过的机器照常读文字稿。
    public var playersNeedingFullDiskAccess: [PlaybackPlayer] {
        let all = PlaybackPlayer.allCases.filter(\.needsFullDiskAccess)
        guard !contains(.auto) else { return all.filter { $0.fullDiskAccessUse != .readsTranscripts || contains($0) } }
        return all.filter { contains($0) }
    }

    /// 这个配置下,Lyrimuse 要读**哪几个播放器的界面** —— 也就是「辅助功能」那一行要替哪几家说话。
    /// 设置页那张卡和引导页那一步列的就是这个列表,顺序固定(`allCases`)。
    ///
    /// 判据同 `playersNeedingAutomation`:播放器本身要不要(`needsAccessibilityPermission`,源头
    /// shared/players.json)+ 含 `auto` 时按超集全部都算。同样**不**在这里按「装没装」过滤。
    public var playersNeedingAccessibility: [PlaybackPlayer] {
        let all = PlaybackPlayer.allCases.filter(\.needsAccessibilityPermission)
        guard !contains(.auto) else { return all }
        return all.filter { contains($0) }
    }

    /// 在选中集合里点一下 `player` 之后的集合。选中的取消、没选中的勾上,但**不能取消到空集**:
    /// 选中集合永远至少留一个,跟 `PlaybackPlayerPreference.selected` / 引擎
    /// `resolvePlayers` 的非空保证对称。「自动识别」跟具体播放器不互斥,可以一起勾。
    public func toggling(_ player: PlaybackPlayer) -> Set<PlaybackPlayer> {
        var next = self
        if contains(player) {
            guard count > 1 else { return self }
            next.remove(player)
        } else {
            next.insert(player)
        }
        return next
    }
}

/// 勾上一个播放器那一刻,要向哪几家发起「自动化」权限请求。设置页与引导页两个网格共用
/// (`PlayerAutomationPermissions.requestOnSelect`)。
public enum AutomationRequestPlan {
    public struct Request: Equatable {
        public let player: PlaybackPlayer
        /// 目标没在跑时允不允许后台拉起它(不拉起的话系统弹窗压根不出现)。
        public let launchIfNeeded: Bool

        public init(player: PlaybackPlayer, launchIfNeeded: Bool) {
            self.player = player
            self.launchIfNeeded = launchIfNeeded
        }
    }

    /// `launchIfNeeded` 按勾的是谁分开,别统一:
    /// - 勾**具体播放器**是"我平时用它"的明确意图,允许后台拉起;
    /// - 勾**自动识别**一次带出所有需要权限的播放器,只对已经在跑的那几家发起、且不拉起 ——
    ///   把用户没开的播放器全部后台拉起来不是他点那一下的意思。
    /// 没装的、本身不需要权限的一律不问。已有结论(授权 / 拒绝)的过滤由调用方做。
    public static func onSelect(_ player: PlaybackPlayer,
                                isInstalled: (PlaybackPlayer) -> Bool,
                                isRunning: (PlaybackPlayer) -> Bool) -> [Request] {
        if player == .auto {
            return PlaybackPlayer.allCases
                .filter { $0.needsAutomationPermission && isInstalled($0) && isRunning($0) }
                .map { Request(player: $0, launchIfNeeded: false) }
        }
        guard player.needsAutomationPermission, isInstalled(player) else { return [] }
        return [Request(player: player, launchIfNeeded: true)]
    }
}

// 独立、轻量地读一次共享 features 文件(数据目录里的 lyrimuse-features.json)里的
// "players"/"player" 字段——不能直接复用 FeatureSettingsStore(那是 lyrimuse 主 App
// target 的东西,LyrimuseCore 是被依赖的下层,不能反向依赖上层,见 Package.swift 的
// 单向依赖关系)。跟 EnrichCacheReader 是同一种模式:LyrimuseCore 自己独立读一份 App
// target 也在维护的共享 JSON 文件,只取用得到的这两个字段(JSONDecoder 对不认识的其它
// 字段直接忽略,不需要在这里镜像整个 FeatureFlagsFile 的形状)。LocalPlaybackSource
// 每次 2 秒轮询都会读一次,文件很小,不值得像 EnrichCacheReader 那样加 mtime 缓存。
public enum PlaybackPlayerPreference {
    private struct MinimalFeatureFlags: Decodable {
        // player 是遗留单选字段:FeatureSettingsStore.load() 读到会改写成 players 整份写回,
        // 在那之前读到旧文件时这里照样认。
        let player: String?
        let players: [String]?
        /// 版本浮层里关掉的版本(见 `PlayerVariants`),每次读这份文件时一起更新。
        let playerVariantsOff: [String]?

        enum CodingKeys: String, CodingKey {
            case player, players
            case playerVariantsOff = "player_variants_off"
        }
    }

    private static let featuresURL = LyrimusePaths.configFile("lyrimuse-features.json")

    /// 当前选中的播放器集合(可多选,取代原来单值的 `current`)。文件不
    /// 存在/解析失败/两个字段都缺失或认不出,一律兜底**{自动识别}**——理由跟改动前
    /// `current` 的兜底一致(从 appleMusic 改成 auto):只用 Spotify / QQ 音乐 /
    /// 网易云的人如果跳过引导里选播放器那一步,App 不该一直去问 Music.app 换来一个永远
    /// 空白的界面。
    ///
    /// 保证非空——调用方可以放心用 `selected.contains(.appleMusic)` 之类的成员判断,
    /// 不需要再处理"选中集合是空的"这种状态(那不是一个合法状态,跟引擎侧
    /// resolvePlayers 的保证对称)。
    public static var selected: Set<PlaybackPlayer> {
        let value = readSelected()
        lastRead.withLock { $0 = value }
        return value
    }

    /// 最近一次 `selected` 从文件读到的值,一次都还没读过时现读。轮询每拍在后台读 `selected`,主线程上每拍都要问的地方
    /// (播放控制画不画灰)用这个,不碰磁盘:配置目录所在的卷卡住时,打开这个小文件也能等上好几秒。见 02 章决策 282。
    public static var lastReadSelected: Set<PlaybackPlayer> {
        lastRead.withLock { $0 } ?? selected
    }

    private static let lastRead = OSAllocatedUnfairLock<Set<PlaybackPlayer>?>(initialState: nil)

    /// features.json 里版本浮层关掉的版本(`player_variants_off`),缺失或解不开为空。纯函数,selftest 覆盖。
    public static func playerVariantsOff(inFeatures data: Data) -> [String] {
        (try? JSONDecoder().decode(MinimalFeatureFlags.self, from: data))?.playerVariantsOff ?? []
    }

    private static func readSelected() -> Set<PlaybackPlayer> {
        guard let data = FileIO.read(featuresURL),
              let f = FileIO.decodeJSON(MinimalFeatureFlags.self, from: data, source: featuresURL) else {
            PlayerVariants.note([])
            return [.auto]
        }
        PlayerVariants.note(f.playerVariantsOff ?? [])
        if let list = f.players, !list.isEmpty {
            let known = Set(list.compactMap(PlaybackPlayer.init(rawValue:)))
            if !known.isEmpty { return known }
        }
        if let raw = f.player, let legacy = PlaybackPlayer(rawValue: raw) {
            return [legacy]
        }
        return [.auto]
    }

    /// `selected` 恰好只包含 Apple Music、且没有勾自动识别——这是"该不该绕开
    /// media-control、直接走 AppleScript 跟 Music.app 对话"的判据(dispatch()/
    /// checkForCurrentPlayer 系列都用它),不是简单的"selected 里有没有 appleMusic"。
    /// 理由:一旦用户额外勾了别的具体播放器或自动识别,系统级 Now Playing 焦点可能落在
    /// 别的 App 上,这时应该让 media-control 的焦点仲裁生效,不能武断地把指令/权限检查
    /// 全部导向 Music.app——跟"用户只用 Apple Music 一个,值得信任地直连"是两种不同的
    /// 确定性,不能混为一谈。
    public static var isExclusivelyAppleMusic: Bool { selected == [.appleMusic] }

    /// 排除掉"自动识别"之后,`selected` 里唯一剩下的那个具体播放器——没有具体播放器
    /// (纯 auto)或者选了两个以上时返回 nil,交给调用方各自的兜底(idlePlayer/
    /// companion-launch 那类"只在能唯一确定时才动作,含糊就不猜"场景用)。委托给
    /// `Set<PlaybackPlayer>.soleExplicitPlayer`——App target(FeatureSettingsStore.players)
    /// 直接用同一个扩展,不重复这份逻辑。
    public static var soleExplicitPlayer: PlaybackPlayer? { selected.soleExplicitPlayer }

    /// 「上次播放」那首是哪家放的:`np:lastTrackPlayerBundleID`,`LocalPlaybackSource` 只跟 `np:lastTrack*` 一起写,
    /// 测试播放、广告都不写。还没写过这个键时退回 `np:lastPlayerBundleID`(最后认下来的那家,测试播放也写)。见 12 章决策 103。
    public static func lastPlayedPlayerBundleID(in defaults: UserDefaults = .standard) -> String? {
        for key in ["np:lastTrackPlayerBundleID", "np:lastPlayerBundleID"] {
            if let bid = defaults.string(forKey: key), !bid.isEmpty { return bid }
        }
        return nil
    }
}

/// 引导结束之后,菜单栏菜单要不要提示「这个播放器的自动化权限没了」。
public enum AutomationAlert {
    public enum Grant: Equatable, Sendable {
        case authorized, denied, undetermined
    }

    /// 要提示的那一家;不提示就是 nil。只在**这一刻实际在播**的正是需要这份权限的播放器、
    /// 而它没有授权时提示:
    /// - 被拒(点过「不允许」,或在系统设置里关了);
    /// - 未决、但这台机器曾经授权过它 —— App 更新或重签名后系统里的授权跟新身份对不上。
    /// 从没授权过的未决不提示:那是还没问过,不是失效。`grant` 为 nil(这次查询超时)也不提示。
    public static func player(toAlert playing: PlaybackPlayer?, grant: Grant?,
                              everAuthorized: Bool) -> PlaybackPlayer? {
        guard let playing, playing.needsAutomationPermission, let grant else { return nil }
        switch grant {
        case .authorized: return nil
        case .denied: return playing
        case .undetermined: return everAuthorized ? playing : nil
        }
    }
}

extension PlaybackPlayer {
    /// 「辅助功能」权限替这个播放器做什么。授权说明、体检提示、引导页按它分开写:校准进度或操作菜单。
    public enum AccessibilityUse: Sendable {
        /// 读界面上的播放时间校准进度(Amazon Music,`AmazonMusicUIProbe`);点随机 / 循环键时还会按它播放条上的键
        /// (`AmazonMusicModeControl`)。
        case calibratesProgress
        /// QQ 读取、点按模式与喜欢菜单(`QQMusicMenuControl`),失焦时也按播放控制菜单(`PlaybackMenuControl`)。
        case switchesPlayMode
        /// 网易云读、按菜单栏里的「喜欢歌曲」(`NetEaseMenuControl`),酷狗按同名菜单项、读播放条那颗心(`KugouMenuControl`),
        /// 两家失焦时都按播放控制菜单(`PlaybackMenuControl`);汽水读、按底部播放条上那颗心,失焦时按同一条播放条上的三颗
        /// 播放键(`SodaMusicControl`)。都没有模式键。
        case controlsPlayback
        /// MyGo Music 只按主菜单的播放 / 暂停、上一首、下一首,不读取喜欢或模式状态。
        case controlsTransport
        /// 读、按菜单栏 Play 里的随机 / 循环(reAMP `ReampMenuControl`),读写音量滑块(`ReampVolume`),失焦时按同一个菜单里的
        /// 暂停、上一首、下一首(`PlaybackMenuControl`)。foobar2000 同样:菜单「Order」(`FoobarMenuControl`)、音量滑块
        /// (`FoobarVolume`)、失焦时按 Playback 菜单。
        case pressesPlayMode
        /// 读界面进度条把整秒的位置补准(Pine Player `PinePlayhead`),读播放列表给预解析(`PinePlaylist`),按菜单切循环(`PineMenuControl`),
        /// 读写音量滑块(`PineVolume`),失焦时按播放控制菜单(`PlaybackMenuControl`)。
        case refinesProgress
        /// 读窗口里的 Position 滑块校准开播、恢复那一拍的位置并量变速(Cog `CogPlayhead`),按菜单「Playlist」切随机 / 循环
        /// (`CogMenuControl`),读音量滑块、按菜单 Volume Up / Down 逐下调音量(`CogVolume`),失焦时按「Control」菜单里的播放 / 暂停、上一首、下一首(`PlaybackMenuControl`)。
        case calibratesAndPressesPlayMode
        /// 读窗口里的进度滑块校准开播、改速那一拍的位置(IINA `IINAPlayhead`),读菜单里循环的勾、按音乐模式窗口里的循环键,
        /// 失焦时按同一扇窗口里的播放 / 暂停、上一首、下一首(`IINAControls`);没有随机、音量。
        case calibratesAndPressesRepeat
        /// 读、按主窗口播放条上的随机 / 循环键,读写音量滑块(Audirvana `AudirvanaControls`);播放控制走它的脚本,不要这项权限。
        case adjustsModeAndVolume
        /// 读、按窗口播放条上那颗模式键(酷我 `KuwoModeControl`),按「编辑」菜单里的收藏 / 取消收藏(`KuwoFavoriteControl`),
        /// 失焦时按「播放控制」菜单里的播放 / 暂停、上一首、下一首(`PlaybackMenuControl`)。没有音量。
        case switchesModeAndTransport
        /// 按它网页播放条上的键(any-listen `AnyListenControls`):播放顺序键、收藏键,失焦时的播放 / 暂停、上一首、下一首。
        /// 播放顺序、喜欢的状态读它的 config.json 和库,不读界面;没有音量写入。
        case pressesWebPlayBar
        /// 按窗口播放条上的键(波点音乐 `BodianControls`):播放模式键,失焦时的播放 / 暂停、上一首、下一首。当前模式读它的偏好;
        /// 没有喜欢、音量。
        case pressesModeAndTransport
    }

    /// 不要这项权限的播放器为 nil(`needsAccessibilityPermission`,源头 shared/players.json)。
    public var accessibilityUse: AccessibilityUse? {
        guard needsAccessibilityPermission else { return nil }
        switch self {
        case .qqMusic: return .switchesPlayMode
        case .netease, .kugou, .soda: return .controlsPlayback
        case .mygoMusic: return .controlsTransport
        case .kuwo: return .switchesModeAndTransport
        case .amazonMusic: return .calibratesProgress
        case .reamp, .foobar2000: return .pressesPlayMode
        case .pinePlayer: return .refinesProgress
        case .cog: return .calibratesAndPressesPlayMode
        case .iina: return .calibratesAndPressesRepeat
        case .audirvana: return .adjustsModeAndVolume
        case .anyListen: return .pressesWebPlayBar
        case .bodian: return .pressesModeAndTransport
        default: return nil
        }
    }

    /// 「完全磁盘访问」替这个播放器做什么。授权说明、体检提示、引导页按它分开写。
    public enum FullDiskAccessUse: Sendable {
        /// 读它私有容器里的歌词缓存(QQ 音乐、网易云音乐是曲库里的曲目 id)和播放队列(QQ 音乐、网易云音乐、酷狗音乐)。
        case readsLyricsAndQueue
        /// 歌词缓存、播放队列之外还读喜欢列表和本机封面(酷我音乐,见 02 章决策 267、269)。
        case readsLyricsQueueFavoritesAndCovers
        /// 只读播放队列,给预解析用(汽水音乐、VOX)。
        case readsQueue
        /// 读单集的本机文字稿(「播客」,见 `ApplePodcastTranscripts`)。
        case readsTranscripts
        /// 读它的歌曲缓存,补系统会话没报的歌曲时长和歌曲页、读上传者登的歌词(街声)。
        case readsSongCache
    }

    /// 不要这项权限的播放器为 nil(`needsFullDiskAccess`,源头 shared/players.json)。
    public var fullDiskAccessUse: FullDiskAccessUse? {
        guard needsFullDiskAccess else { return nil }
        switch self {
        case .soda, .vox, .cog: return .readsQueue
        case .kuwo: return .readsLyricsQueueFavoritesAndCovers
        case .applePodcasts: return .readsTranscripts
        case .streetVoiceCN: return .readsSongCache
        default: return .readsLyricsAndQueue
        }
    }

    /// 引擎本机数据访问状态里这家的来源名(`localcacheprobe.go` `localCacheClientPaths` 的键):有自家歌词源的就是歌词源的名字,
    /// 没有自家歌词源的用各自的 id(`vox`、`cog`、`apple_podcasts`、`streetvoice_cn`)。波点音乐的歌词按酷我的认,读的却是它自己的目录,也用各自的 id。
    public var localCacheSource: String? {
        self == .vox || self == .cog || self == .applePodcasts || self == .streetVoiceCN || self == .bodian ? rawValue : nativeLyricSource
    }

    /// 「自动化」权限替这个播放器做什么。引导页、设置页那张卡的说明按它分开写。
    public enum AutomationUse: Sendable {
        /// 脚本接口给更准的位置和播放控制;没授权时退回系统那份,曲目照样认得出(Apple Music、Spotify)。
        case refinesProgress
        /// 曲目与位置整份靠脚本接口:系统那份播放中歌名歌手为空、换歌后常停在上一首,没授权时连在放哪首都认不准(Kaset);
        /// 系统那份播放中不报位置,没授权时歌词跟不上(VOX)。
        case readsTrack
        /// 只管控制:失焦时的播放控制、音量、停播页继续播放走它的脚本;没授权时曲目和位置照样认得出(VLC)。
        case controlsPlayback
    }

    /// 不要这项权限的播放器为 nil(`needsAutomationPermission`,源头 shared/players.json)。
    public var automationUse: AutomationUse? {
        guard needsAutomationPermission else { return nil }
        if self == .vlc { return .controlsPlayback }
        return self == .kaset || self == .vox || self == .audirvana ? .readsTrack : .refinesProgress
    }
}
