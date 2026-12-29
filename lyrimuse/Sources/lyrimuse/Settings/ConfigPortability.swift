import Foundation
import AppKit
import LyrimuseCore
import OSLog
import SystemConfiguration

// 导入路径里每一步(JSON 解析/写 config.json/写 features.json)失败都只记日志、不
// 中断后续步骤(见下面 importData 内部注释)——这样才能区分"整个没解析出来"和"部分
// 文件写失败"。日志里绝不记文件内容本身(config.json 里就是原始 token)。
private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "config-portability")

// 导入/导出配置——方便换电脑:导出打包引擎的 config.json(账号 token/密钥原文都在
// 里面)+ features.json(功能开关/歌词源排序等)+ App 自己的 UserDefaults(np: 前缀 +
// KeyboardShortcuts 库自己的 KeyboardShortcuts_ 前缀,后者是热键绑定,不归 AppSettings
// 管但同样是"这台机器的个人设置"的一部分)三部分,合并成一份 JSON。
//
// 跟 DiagnosticsExporter 刻意反着来:那个绝不能包含任何 token 原文(设计给贴进公开
// issue);这个就是要把 token 原文原样带走(设计给换新机器用),所以 UI 上要有反过来的
// 警示——"这份文件包含你的账号密钥，不要分享给别人"。
//
// clearAllConfig() 是跟 import 反着来的第三个操作——不是"换一份配置进来"而是"清空
// 回到刚装完的样子",供 SettingsView 的"清除所有配置"按钮用。
enum ConfigPortability {
    private static let configDir = LyrimusePaths.configDir

    /// 给"在访达中显示数据文件夹"用:config.json、功能开关、偏好镜像都是纯文本,拿 dotfiles / chezmoi 管机器的人
    /// 直接拷这个文件夹 —— 同类里 Karabiner-Elements 的官方"导出导入配置"整页文档就是"打开配置文件夹、把
    /// karabiner.json 拷过去"。
    static var configFolderURL: URL { configDir }
    private static let configURL = configDir.appendingPathComponent("config.json")
    private static let featuresURL = configDir.appendingPathComponent("lyrimuse-features.json")

    /// np: 前缀里**不**带走的键。
    ///
    /// 判据是"这一项描述的是这台机器的状态,还是这个人的偏好"。偏好该跟着人走,机器状态
    /// 搬过去只会让新机器显示一件不成立的事。导出和导入两侧用的是同一个集合(见
    /// `importData`),所以往这里加一个键,连**旧版本导出的文件**里那一项也会在导入时被
    /// 挡掉,不用另做兼容。
    ///
    /// ### 引导/一次性提示:讲的是这台机器走到哪一步了
    ///
    /// - `hasCompletedOnboarding` / `hasShownAutomationOnboarding`:引导流程是不是走完了。
    ///   新机器本来就该自己走一遍——自动化权限、常驻服务都是每台机器各自要重新授权/
    ///   重新装的;带着旧机器"已完成"的标记过去,新机器反而不弹引导,用户找不到入口去
    ///   处理这两件事。
    /// - `hasOfferedICloudImport`:"这台机器已经问过要不要从 iCloud 导入"。带过去会让新
    ///   机器不再弹那一问(见 AppSettings 里同名属性的注释)。
    /// - `hasShownOverlayDragHint`:"长按才能拖动"这条手势提示放没放过。
    ///   LyricsOverlayWindowController 里的原话就是"且**这台机器**从没显示过一次时"——
    ///   它按机器计数是设计如此。
    /// - `hasShownNotchQuickActionsTip`:灵动岛展开卡「这排按钮可在设置里自定义」那条提示放没放过,同上。
    /// - `hasShownMenuBarPositionHint`:同上一条同类,"⌘+拖拽可以挪动菜单栏图标"这条
    ///   提示放没放过(见 MenuBarStatusItem.start())。带过去的后果一模一样:新机器上
    ///   这个图标的位置本来就要重新落定,却再也看不到这条本该在新机器上最有用的提示。
    ///
    /// 注意 `hasSeenChineseLyrics` 不在此列:它记的是"这个人听到过中文歌"(决定简繁那项
    /// 设置露不露出来),讲的是这个人的曲库,不是这台机器,该跟着走。
    ///
    /// ### 屏幕坐标/屏幕身份:换台机器就不成立了
    ///
    /// - `overlayPositionTop`:存的是 `"x,顶边y"` 绝对屏幕坐标。新机器显示器尺寸/排布
    ///   不同,原样还原可能把悬浮窗放到屏幕外——用户会以为"悬浮歌词开了但不显示"。
    /// - `overlayPositionOrigin`:上面那个键的旧版本,现在只读不写、供一次性迁移用,
    ///   同样是绝对坐标。
    /// - `overlayControlsBelowCard`:存位置那一刻控制排在卡片上方还是下方,跟 `overlayPositionTop`
    ///   配对才有意义,一起留在这台机器。
    /// - `notchScreenID`:灵动岛显示在哪块屏幕上,存的是屏幕身份串。这个 ID 在新机器上
    ///   一定解析不出对应屏幕(设置页为此专门有一档"已断开的屏幕"占位)。
    /// - `menuBarCenterScreen`:「菜单栏正中」放哪几块屏,可能存的是屏幕身份串,理由同上。
    ///
    /// ### 装没装 LaunchAgent:是机器状态,不是开关状态
    ///
    /// - `launchAtLoginEnabled`:它的 didSet 会去调 `LoginItemManager.setEnabled`,也就是
    ///   在**这台**机器上装/卸一个 LaunchAgent。而导入是直接写 UserDefaults、不走 didSet
    ///   (导入完就重启,而 Swift 的属性观察器在 init 里赋值时也不触发),所以带过去的结果
    ///   是:新机器上开关显示"已开启",实际上没有任何 LaunchAgent —— 界面在说谎。宁可让
    ///   用户在新机器上自己开一次。
    private static let machineLocalDefaultsKeys: Set<String> = [
        "np:hasCompletedOnboarding",
        // 灵动岛「之前的自定义」:套用预设前没存过的那套,是这台机器上的草稿,跟「我的预设」不同,不带走。
        UnsavedNotchPresetSnapshot.key,
        // 灵动岛套极简之前的宽度:跟着这台机器当前的宽度走,不带走。
        NotchWidthsBeforeNarrowing.key,
        // 对哪一版说过「不移到应用程序文件夹」:说的是这台机器上那一份放在哪。
        AppLocationPrompt.declinedVersionKey,
        // 遥测的记账(机器专属,别放进下面的 obsoleteDefaultsKeys:那张表启动时就删):安装 ID 带去新机器会让两台机器算成一台;哪天发过心跳、发过哪些崩溃报告、记下的活动都是这台机器的。
        TelemetryService.Keys.installID,
        TelemetryService.Keys.lastHeartbeatDay,
        TelemetryService.Keys.sentCrashReports,
        TelemetryService.Keys.crashesSentDay,
        TelemetryService.Keys.crashServerFailures,
        TelemetryService.Keys.enabledSince,
        TelemetryService.Keys.installOrigin,
        TelemetryActivity.storageKey,
        TelemetryActivity.performanceKey,
        TelemetryFirstDay.storageKey,
        // 更新后的提示(WhatsNewCenter):上次启动的版本、基准、面板横条出过哪一版,都是这台机器的。
        WhatsNewCenter.Keys.lastLaunchedVersion,
        WhatsNewCenter.Keys.baseline,
        WhatsNewCenter.Keys.bannerShown,
        WhatsNewCenter.Keys.knownLanguagePacks,
        WhatsNewCenter.Keys.languageOffer,
        // 「点个 star」那一行从哪天、哪些歌起算是这台机器的;处理过没有(`handled`)跟着人走,不列在这里。
        StarPromptCenter.Keys.since,
        StarPromptCenter.Keys.songs,
        "np:romanizationDefaultMigrated",
        "np:translationDefaultPinned",
        // 验证脚本切界面语言期间钉住听歌报告语言用的,脚本跑完就删。
        ReportLanguage.debugPinKey,
        "np:hasShownAutomationOnboarding",
        "np:hasOfferedICloudImport",
        "np:hasShownOverlayDragHint",
        "np:hasShownMenuBarPositionHint",
        NotchQuickActionsTip.shownKey,
        // 「这台机器上哪些 App 已经提示过新播放器」—— 跟上面几条是同一类机器状态。
        // 跟着备份搬去新机器的后果是:新机器上装了同一个播放器却永不提示,而新机器
        // 恰恰最需要提示(浏览器的 bundle id 还可能不一样)。
        "np:unknownPlayerNotices",
        // 「这台机器曾经授权过哪几个播放器的自动化权限」—— TCC 授权是每台机器各自的,
        // 带到新机器会让那边从没授权过的播放器被当成「授权作废」来提示。
        "np:automationEverAuthorized",
        // 这台机器上各播放器暂停时屏上跳了多少(诊断用,LocalPlaybackSource.pauseJumpHistory)。
        "np:pauseJumpHistory",
        // 各播放器上次运行时查到的自动化授权结论(AutomationLastStatusMemory),同上一条。
        "np:automationLastStatus",
        // 「播放器大版本比实测新」提示里,各播放器被忽略到哪个大版本(PlayerVersionIgnoreStore)。
        // 装的版本、忽略的决定都是这台机器的事,带去新机器会把那边没装的版本也当成已忽略。
        "np:playerUpdateIgnoredMajors",
        // 音浪「跟随音乐跳动」:开着就要这台机器给过「仅系统录音」授权,带去新机器会在第一次播放时突然弹框。
        "np:notchEqualizerFollowsAudio",
        // 「文字稿跟随声音」:同上一条,另要这台机器装过识别用的语言包。
        "np:podcastTranscriptFollowsAudio",
        // 「歌词自动对齐」:同上一条。听出来的那些值(`np:lyricsAutoAlignJSON`)跟着歌走,照样带。
        "np:lyricsAutoAlign",
        // 「完全磁盘访问」「辅助功能」在这台机器上授权成功过没有(PermissionGrantMemory),同上一条。
        "np:fullDiskAccessEverGranted",
        "np:accessibilityEverGranted",
        // 查到的内置 Last.fm key 开没开通 Pro(LastfmMirrorStatusWatcher.builtinProDefaultsKey):只是几小时的缓存,新机器自己再问。
        "np:lastfmBuiltinPro",
        // 镜像上读到的内置 key Pro 到期日(LastfmMirrorStatusWatcher.builtinProTermDefaultsKey):同上一条。
        "np:lastfmBuiltinProTerm",
        // 用个人 key 时已连接账号开没开通 Pro(LastfmMirrorStatusWatcher.ownProDefaultsKey):同上一条。
        "np:lastfmOwnPro",
        // 收听里程碑报过哪几档、累计数上次看到多少(ListenMilestoneCenter)—— 跟上面
        // np:unknownPlayerNotices 同一类「这台机器报过没有」。
        "np:listenMilestoneLedger",
        // 各浏览器的 Lyrimuse 扩展最近一次连上的时刻:说的是这台机器上的浏览器装没装扩展。
        BrowserExtensionBridge.lastSeenDefaultsKey,
        BrowserExtensionBridge.installHintedDefaultsKey,
        // 网页歌词局域网链接的密钥:换一台机器就该是另一把,也不该随备份、镜像、诊断带出去。
        "np:webLyricsToken",
        "np:obsLyricsToken",
        "np:overlayStyle",
        "np:overlayPositionTop",
        "np:overlayPositionOrigin",
        "np:overlayControlsBelowCard",
        "np:notchScreenID",
        "np:menuBarCenterScreen",
        // 歌词窗口的位置/尺寸与它所在的那块屏幕。判据跟上面
        // np:overlayPosition* 一字不差:存的是绝对屏幕坐标 + 一块具体显示器的 UUID,
        // 新机器的显示器尺寸/排布/UUID 全不一样,搬过去只会把窗口摆到看不见的地方。
        "np:lyricsWindowFrame",
        "np:lyricsWindowScreenID",
        // 迷你窗的位置与所在屏幕,同上。迷你**尺寸**(np:lyricsWindowMiniSize)不在这里:
        // 它只是一个大小,换台机器照样是用户想要的样子。
        "np:lyricsWindowMiniOrigin",
        "np:lyricsWindowMiniScreenID",
        // 歌词窗口退出时开着没有、是不是迷你(LyricsWindowSession):这台机器上次用到哪一步的状态,
        // 不是偏好。带去新机器等于一导入完重启就弹出一扇窗。
        "np:lyricsWindowOpen",
        "np:lyricsWindowMiniMode",
        LyricsWindowOpenRecord.invisibleOpenKey,
        // Discord「暂时隐藏」到几点(DiscordPresenceController.hiddenUntilKey):眼下这一段的状态,不是偏好。
        "np:discordHiddenUntil",
        // 这台机器各播放器停着的测试曲(ScrobbleHold.ParkedTracks,Discord 与「上次在听」各一份):播放器状态是这台机器的。
        "np:discordParkedTestTracks",
        "np:lastTrackParkedTestTracks",
        // 停播前那一集播客的封面地址,跟「上次在听」一样是这台机器此刻的状态。
        EpisodeCover.defaultsKey,
        "np:launchAtLoginEnabled",
        // launchAtLoginEnabled 的同类,补上 —— 判据(见本组注释末尾"装没装
        // LaunchAgent 是机器状态")对它一字不差地成立:它记的是"这台机器上装没装引擎
        // 的 LaunchAgent",而不是用户的偏好。带过去的话,新机器上服务其实还没装,界面却
        // 显示"已启用",用户找不到那个能把它真正装上的开关。
        "np:collectorServiceEnabled",
        // Spotify 探针钟相对耳朵的领先量,按输出设备 UID 记的一张表(LocalPlaybackSource.
        // probeLeadByDevice):设备 UID 是这台机器上的身份,搬到别的机器一个都对不上,让它重新学。
        // 同日早几小时的单值键 np:spotifyProbeLeadSecs 已迁移进表并删除,这里一并排除掉旧备份里的它。
        "np:spotifyProbeLeadByDevice",
        "np:spotifyProbeLeadSecs",
        // 「接收测试版更新」。测试版本来就是「只给自己另一台机器试」的东西,跟着备份搬去新机器等于
        // 让那台机器默认收测试版,正好把这道闸绕开;而且它开着时 Sparkle 会多查一次 GitHub Release 列表,
        // 新机器上的人未必知道自己在收什么。宁可在新机器上自己再开一次。
        "np:receiveBetaUpdates",
        // 「更新源」跟这台机器所在的网络有关,换到别的网络下的机器未必合适;新机器默认自动档按地区挑。
        "np:updateSource",
        // 「这台机器上哪个浏览器的 JS 自检通过过、在什么时候」。是这台机器上那几个浏览器的状态,不是偏好:
        // 带去新机器的话,那边从没开过 JS 开关的浏览器也会显示「上次检测已生效」。
        "np:browserJSVerifiedAtJSON",
        // 「这台机器上现在装进 launchd 的是哪个引擎二进制」(路径+大小+mtime,见
        // EngineServiceManager.installedFingerprintKey)。跟上面那条同类,而且带过去更糟:
        // 新机器上的二进制必然是另一个文件,却因为指纹"对得上"而跳过启动时那次本该做的重装,
        // 正好把这条兜底关掉。
        EngineServiceManager.installedFingerprintKey,
        // 备份文件夹的路径(见 ICloudConfigStore.customFolderKey)。同样是"这台机器上的一个
        // 路径"——新机器上那个目录多半不存在,带过去只会让备份这一块指向一个不存在的地方。
        ICloudConfigStore.customFolderKey,
    ]

    /// 已经没有任何代码在读的旧键 —— 功能改名或删掉之后,值还留在 UserDefaults 里。
    ///
    /// 对本机全部 44 个 `np:` 键做了一次全仓扫描(源码里既搜 `"np:xxx"` 字面量、
    /// 又搜短名标识符),这五个在 **lyrimuse / LyrimuseCore / 引擎 / desktop-lyrics /
    /// web 全部代码里零命中**,并逐个确认过去向:
    ///
    /// - `useSystemTranslationFallback`:「没有译文时自动翻译」(原名"系统兜底翻译")这个开关还在,但早就改绑到
    ///   `features.lyricsMachineTranslation`(features.json)了,不再走 UserDefaults。
    /// - `textShadowEnabled` / `textShadowColorHex`:文字阴影这个功能整个已经不存在。
    /// - `relayBaseURL`:中继地址现在由引擎的 config.json (`state_relay_url`) 管。
    /// - `dataSourceMode`:旧版本的数据源开关,早已没有对应 UI 和读取方。
    ///
    /// **跟上面那份机器专属名单不是一回事**:那些键是活的、只是不该跨机器带;这些是死的,
    /// 留着就是垃圾 —— 会被导出进配置文件、在新机器上再被导入回去,一路传下去。
    ///
    /// 刻意**不**包含 `overlayStyle` / `hasShownAutomationOnboarding`:它们看着也像废弃字段,
    /// 但 AppSettings.init() 每次启动都还在读它们做一次性迁移,删了会让从老版本升上来的
    /// 用户丢掉迁移结果。
    static let obsoleteDefaultsKeys: Set<String> = [
        // 这两个开关整个撤掉了,两项功能改成固定开启:音量提示
        // 跟着灵动岛开关走,播放指示条常驻。留着这两个键只会被导出到新机器再导回来。
        "np:notchVolumeBanner",
        "np:notchShowEqualizer",
        // 「打开 Lyrimuse 时启动」从布尔改成逐播放器集合(np:launchPlayersOnLyrimuseOpen),
        // 旧布尔键只在 AppSettings.init() 里读一次做迁移(init 末尾才清,读在前),之后不该再随备份走。
        "np:launchMusicOnLyrimuseOpen",
        "np:dataSourceMode",
        "np:relayBaseURL",
        "np:textShadowColorHex",
        "np:textShadowEnabled",
        "np:useSystemTranslationFallback",
        // 「别的 App 全屏时隐藏」当天加、当天整个撤掉。判据在刘海屏上
        // 反复出问题——原生全屏时菜单栏被系统收起,窗口顶边落在刘海下沿而不是屏幕顶;而
        // 「伪全屏」(App 自己的全屏按钮)又一个系统通知都不发,只能靠轮询兜。收益抵不过
        // 这些复杂度。留着这个键只会被导出到新机器再导回来。
        "np:hideWhenFullscreenApp",
        // 全局「卡拉OK效果」拆成三个展示面各自的开关(np:overlayLyricsKaraoke /
        // np:notchLyricsKaraoke / 既有的 np:menuBarLyricsKaraoke),旧键只在 AppSettings.init() 里
        // 读一次做迁移(读在前、init 末尾才清)。
        "np:preferWordLevelKaraoke",
        // Discord「暂时隐藏」记下的上次时长,只给菜单栏「快速开关」里那一项用;那一项撤掉了。
        "np:discordHideMinutes",
        // 「歌词管理」列表的三列列宽:列表不再分列。
        "np:lyricsManagerColArtist",
        "np:lyricsManagerColAlbum",
        "np:lyricsManagerColSource",
        // Last.fm 页各卡的折叠状态和「足迹」的时间跨度(v1.10.0 及以前):页面改版后卡片不再折叠、跨度不再记。
        "np:lastfmOnThisDayCollapsed",
        "np:lastfmFootprintCollapsed",
        "np:lastfmHeatmapCollapsed",
        "np:lastfmHoursCollapsed",
        "np:lastfmRegionsCollapsed",
        "np:lastfmRegionsSpan",
        // 帧率浮层的隐藏开关(v1.4.0 ～ v1.8.0),浮层整个撤掉了。
        "np:debugHUD",
        // 菜单栏歌词滚动、灵动岛显示封面这两个开关(v1.3.0),开关撤掉了。
        "np:menuBarLyricsScroll",
        "np:notchShowArtwork",
        // 「标注读音的语言」的两个一次性标记:新加的语言要不要默认打开,由 np:romanizationScriptsKnown 判。
        "np:romanizationWorldMigrated",
        "np:romanizationScriptsWorldAware",
        // Last.fm 已连接页 Pro 与赞助说明卡点过「隐藏」:那张卡撤掉了,赞助入口并进统计、榜单的说明卡(12 章决策 174)。
        "np:lastfmSponsorNoteDismissed",
    ]

    /// 改了名的键:旧键 → 新键。启动时旧值搬到新键(新键已有值时以新键为准)、删掉旧键。
    /// ListenBrainz 页的界面状态原先用 `settings:`(不导出),跟 Last.fm 页对齐改成 `np:`。见 12 章决策 137。
    static let renamedDefaultsKeys: [String: String] = [
        "settings:listenBrainzSection": SettingsSearchCatalog.listenBrainzSectionKey,
        "settings:listenBrainzChartCollapsed": ListeningChartCardKeys.listenBrainz.collapsed,
        "settings:listenBrainzChartKind": ListeningChartCardKeys.listenBrainz.kind,
        "settings:listenBrainzChartPeriod": ListeningChartCardKeys.listenBrainz.period,
        "settings:listenBrainzChartRows": ListeningChartCardKeys.listenBrainz.rows,
        "settings:listenBrainzHoursSpan": ListeningFootprintKeys.listenBrainz.span,
        "settings:listenBrainzFootprintDetail": ListeningFootprintKeys.listenBrainz.detail,
    ]

    /// 按 `renamedDefaultsKeys` 搬一次。启动时调,幂等。
    static func migrateRenamedDefaults(_ defaults: UserDefaults = .standard) {
        for (old, new) in renamedDefaultsKeys {
            guard let value = defaults.object(forKey: old) else { continue }
            if defaults.object(forKey: new) == nil { defaults.set(value, forKey: new) }
            defaults.removeObject(forKey: old)
            logger.notice("migrated renamed default key \(old, privacy: .public)")
        }
    }

    /// 导出/导入都要跳过的键 = 机器专属的 + 已经死掉的。
    private static let excludedDefaultsKeys: Set<String> =
        machineLocalDefaultsKeys.union(obsoleteDefaultsKeys)

    /// 把死键从本机 UserDefaults 里删掉。启动时调一次,幂等。
    ///
    /// 光在导出时跳过它们还不够 —— 那只是不再往外传,本机这份仍然留着,`defaults read`
    /// 里也一直看得见。既然确认没有任何读取方,就地删干净。
    static func pruneObsoleteDefaults() {
        let defaults = UserDefaults.standard
        for key in obsoleteDefaultsKeys where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
            logger.notice("pruned obsolete default key \(key, privacy: .public)")
        }
    }

    /// 「共享」设置里的电脑名称(备份元数据里的「来自哪台 Mac」)。不用 `Host.current().localizedName`:它在部分
    /// 网络环境下会做名称解析、阻塞好几秒,而这里在点「导出 / 存到 iCloud」的那一下(主线程)就会被调到。
    nonisolated static var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ""
    }

    /// 最近一次 `importData` 里没写成的那几份(`config.json` / `features.json`)。`importData` 返回 true 只代表
    /// 「这是一份能读的备份」,不代表每一份都写进去了 —— 调用方据此说清楚哪部分没写成,别照常报成功再重启。
    nonisolated(unsafe) static var lastImportFailures: [String] = []
    /// 最近一次 `buildExportData` 读不出钥匙串、包里没带账号凭据。调用方据此提示,别让人以为备份是完整的。
    nonisolated(unsafe) static var lastExportOmittedCredentials = false

    static func suggestedFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Lyrimuse-Config-\(formatter.string(from: Date())).json"
    }

    /// 导出包的格式版本。
    ///
    /// 之前这个数字是个**死字段**:只在 buildExportData 里写出去,importData
    /// 从头到尾没读过(全仓 grep 只有一处命中)。现在导入时至少会看它一眼 —— 不是为了做
    /// 版本迁移(格式一直是向后兼容的:未知字段本来就会被忽略,缺失字段各有默认值),而是
    /// 为了让"从新版本的机器导过来、有些设置没跟过来"这类问题在日志里留下痕迹,而不是
    /// 让人对着一份看不出差别的 JSON 猜。真要 break 格式那天,钩子在这儿。
    static let exportFormatVersion = 1

    /// 该跟着这个人走的那批 App 偏好 —— 也就是"全部 np:/KeyboardShortcuts_ 键,减去机器
    /// 专属的和已经死掉的"。
    ///
    /// 抽成一处是因为它现在有三个消费者:导出包的 appSettings 段、`AppSettingsMirror`
    /// 写进配置文件夹的那份镜像、以及导入时用同一份排除表做过滤。三处各写一遍循环,迟早
    /// 会有一处漏掉排除表 —— 而漏掉的后果是把屏幕坐标之类的机器状态搬到别的机器上。
    static func exportableAppSettings() -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() {
            guard key.hasPrefix("np:") || key.hasPrefix("KeyboardShortcuts_") else { continue }
            guard !excludedDefaultsKeys.contains(key) else { continue }
            // 存成日期、二进制数据这类 JSON 放不下的值整份导出就会失败,跳过这一个键。
            guard SafeSerialization.isJSONValue(value) else {
                logger.notice("exportableAppSettings: skipped non-JSON value for \(key, privacy: .public)")
                continue
            }
            out[key] = value
        }
        return out
    }

    /// 把一份 appSettings 落进 UserDefaults,同样过一遍排除表。
    ///
    /// 排除表在**写入侧也要过**,不能只在导出时过:一份旧版本导出的包(那时排除表还没这一
    /// 项)里可能带着现在不该导入的键,这里挡住,不用为每次扩表另做一套兼容。
    static func applyAppSettings(_ appSettings: [String: Any]) -> Int {
        var applied = 0
        for (key, value) in appSettings {
            guard !excludedDefaultsKeys.contains(key) else { continue }
            // 包里的 null(或夹着 null 的数组 / 字典)写进 UserDefaults 会抛 Objective-C 异常,跳过这一个键。
            guard SafeSerialization.isPropertyListValue(value) else {
                logger.notice("applyAppSettings: skipped non-property-list value for \(key, privacy: .public)")
                continue
            }
            UserDefaults.standard.set(value, forKey: key)
            applied += 1
        }
        // 导出那一版还不认得的语言,配置里的值没有它们:并进去(默认开),不然导入一份旧配置就把它们全关了。
        // 键名同 AppSettings.Keys。
        if let raw = appSettings["np:romanizationScripts"] as? Int {
            let value = RomanizationScripts.addingNewLanguages(
                storedRaw: raw, knownRaw: appSettings["np:romanizationScriptsKnown"] as? Int)
            UserDefaults.standard.set(value.rawValue, forKey: "np:romanizationScripts")
        }
        return applied
    }

    static func buildExportData() -> Data? {
        lastExportOmittedCredentials = false
        var bundle: [String: Any] = [
            "version": exportFormatVersion,
            ConfigExportMetadata.exportedAtKey: ConfigExportMetadata.exportedAtString(Date()),
            // 从哪台机器导出的。iCloud 文件夹里会攒着好几份配置,只有时间戳的话分不清
            // 是哪台机器写的 —— 导入前的那句确认里要能说清楚"这份来自谁"。
            // 只是台机器名,不是敏感信息。
            ConfigExportMetadata.deviceNameKey: computerName,
        ]

        if let configData = FileIO.read(configURL),
           let configObj = try? JSONSerialization.jsonObject(with: configData) {
            // 凭据在钥匙串的保险箱里,叠回去再导出:这份包就是要带着 token 原文换机器。
            if let fileObj = configObj as? [String: Any] {
                let vault = CredentialVaultStore.shared.load()
                lastExportOmittedCredentials = vault == nil
                // 翻译服务的密钥不随包走(包是明文、会自动写进 iCloud),换机器后重新填。
                bundle["config"] = CredentialVault.strippingKeychainOnly(CredentialVault.overlay(fileObj, vault: vault ?? [:]))
            } else {
                bundle["config"] = configObj
            }
        } else {
            // 不一定是错误——采集器可能还没跑过、config.json 本来就不存在,只是留个痕迹
            // 方便"导出的文件里怎么少了 config 这部分"这类问题的排查。
            logger.notice("buildExportData: no config.json found/parseable at \(configURL.path, privacy: .public)")
        }
        if let featuresData = FileIO.read(featuresURL),
           let featuresObj = try? JSONSerialization.jsonObject(with: featuresData) {
            // 本机的系统语言是机器状态,不随包走(SystemLanguage)。
            bundle["features"] = SystemLanguage.strippingForExport(featuresObj)
        } else {
            logger.notice("buildExportData: no features.json found/parseable at \(featuresURL.path, privacy: .public)")
        }

        bundle["appSettings"] = exportableAppSettings()

        return SafeSerialization.jsonData(bundle, options: [.prettyPrinted, .sortedKeys])
    }

    // 导入不做任何"活的"reload——config.json/features.json 各自的 Store 都有 load()
    // 能立刻刷新内存态,但真正读 config.json 的是引擎那个独立进程,不会因为
    // Swift 侧调用 load() 就跟着重读;AppSettings 每个属性各自 didSet 里都会触发真实
    // 副作用(装/卸 LaunchAgent、注册热键……),导入时一次性把二十几个属性全部重新赋值
    // 会级联触发一整串这些副作用,风险和复杂度都远高于收益。改成写完盘之后统一提示重启
    // 整个 App——等价于一次全新的 AppSettings.init(),每个副作用只在启动时按正常顺序
    // 触发一次,行为跟"刚装完/换了台新机器"完全一致,不用为导入这一件事单独维护一套
    // "热重载"逻辑。
    //
    // 补:上面那句"统一提示重启整个 App"只对 **App 自己**成立,漏了
    // 引擎 —— 它是独立的 launchd 进程,重启 App 完全不碰它,而它的配置是**启动时读
    // 进内存的那一份**(main.go 里没有任何文件监听)。所以在一台已经装过引擎的
    // Mac 上导入(= 第二台机器保持同步、或本机从 iCloud 恢复),盘上和界面都换成新配置了,
    // 后台却还在拿旧凭据 scrobble、往旧地址推状态,直到用户碰巧改了别的设置、或者重启机器。
    //
    // 为什么一直没被发现:全新 Mac 上引擎还没装,而 hasCompletedOnboarding 又被
    // 刻意排除在导入之外(见 excludedDefaultsKeys),引导会在导入之后把服务装上 —— 主路径
    // 恰好绕开了这个洞。
    //
    // 修在这里而不是三个调用点各加一句:调用点有三个(设置页导入、iCloud 启动询问、以后
    // 可能的第四个),忘一个就是同一个 bug 再来一次。
    @discardableResult
    static func importData(_ data: Data) async -> Bool {
        // 这一次导入里哪几份没写成(见 lastImportFailures)。
        lastImportFailures = []
        guard let bundle = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            logger.error("importData: top-level JSON parse failed — not a valid export file")
            return false
        }
        guard ImportPolicy.isConfigBundle(bundle) else {
            logger.error("importData: no config / features / appSettings section — not a Lyrimuse export file")
            return false
        }

        // 见 exportFormatVersion 的注释:只记录、不拒绝。格式向后兼容,更高版本的包里多出来
        // 的字段这一版认不出、会被忽略,但已知字段照样能用 —— 直接拒掉反而让"新机器导给
        // 旧机器"这条真实路径彻底走不通。
        let bundleVersion = bundle["version"] as? Int ?? 0
        if bundleVersion > exportFormatVersion {
            logger.warning("importData: bundle format v\(bundleVersion) is newer than this build's v\(exportFormatVersion) — fields this version doesn't know will be ignored")
        } else if bundleVersion == 0 {
            logger.notice("importData: bundle has no usable 'version' field")
        }

        do {
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        } catch {
            logger.error("importData: createDirectory(\(configDir.path, privacy: .public)) failed — \(String(describing: error), privacy: .public)")
        }

        if let configObj = bundle["config"] as? [String: Any] {
            let sanitized = sanitizeImportedConfig(configObj)
            if let configData = SafeSerialization.jsonData(sanitized, options: [.prettyPrinted]) {
                do {
                    // 含全部账号凭据 —— 走 writeSecurely 收紧到 0600,见那边的注释。
                    try configData.writeSecurely(to: configURL)
                    // 导入的这份就是全部账号:本机钥匙串里的旧凭据清掉,否则包里没有的账号会被叠回来、照旧连着。
                    // 清不掉(钥匙串锁着)时包里有值的照样生效(文件优先),只报这一部分没成。
                    do {
                        try CredentialVaultStore.shared.clearAccountCredentials(keepingKeychainOnly: true)
                    } catch {
                        logger.error("importData: clearing keychain credentials failed — \(String(describing: error), privacy: .public)")
                        lastImportFailures.append(L10n.t("钥匙串"))
                    }
                    // 内存里的账号字段换成刚导入的这份,并清掉「有没保存的改动」:导入之后紧接着重启,
                    // 退出时的兜底保存(`applicationShouldTerminate`,只在 isDirty 时写)会把内存里的
                    // 旧值整份盖回 config.json。load 同时把刚写进文件的凭据挪进钥匙串。
                    await MainActor.run { ConfigStore.shared.load() }
                } catch {
                    logger.error("importData: writing config.json failed — \(String(describing: error), privacy: .public)")
                    lastImportFailures.append("config.json")
                }
            } else {
                logger.error("importData: re-serializing 'config' from the import bundle failed")
            }
        } else {
            logger.notice("importData: import bundle has no usable 'config' section")
        }
        if let importedFeatures = bundle["features"] as? [String: Any] {
            // 系统语言换成本机的再写盘:引擎看到文件变了就热重读,读到别的机器的语言会按它清机翻。
            var featuresObj = SystemLanguage.localizingForImport(importedFeatures, local: SystemLanguage.current())
            // 旧版本导出的包里,指在旧数据目录 ~/.config/lyrimuse 里的歌词文件夹换成数据目录里同一个位置:原样建出来
            // 会把旧目录建回去,下次启动又被当成残留合并(14 章决策 136)。
            if var dict = featuresObj as? [String: Any], let dir = dict["lyrics_dir"] as? String, !dir.isEmpty {
                dict["lyrics_dir"] = StorageLayout.mappingLegacyPath(dir, roots: LyrimusePaths.storageRoots, dataDir: configDir)
                featuresObj = dict
            }
            // 歌词文件夹是绝对路径,换了机器常常不在(别的用户名、没接的外接盘):这里建不出来就退回默认位置,
            // 不然紧接着的歌词恢复逐个写失败,引擎也切到一个建不出的目录。
            if var dict = featuresObj as? [String: Any], let dir = dict["lyrics_dir"] as? String, !dir.isEmpty,
               !FileIO.createDirectory(URL(fileURLWithPath: dir)) {
                logger.notice("importData: lyrics_dir from the bundle is not usable here, using the default location")
                dict["lyrics_dir"] = nil
                featuresObj = dict
            }
            if let featuresData = SafeSerialization.jsonData(featuresObj, options: [.prettyPrinted]) {
                do {
                    try featuresData.write(to: featuresURL, options: .atomic)
                    // 内存里的功能设置也换成刚导入的这份,理由同上面 ConfigStore.load():不换的话①紧接着的
                    // 歌词恢复(LyricsBackupStore.restore)按导入前的 lyrics_dir 铺文件;②退出时的兜底保存把旧值盖回去。
                    await MainActor.run { FeatureSettingsStore.shared.load() }
                } catch {
                    logger.error("importData: writing features.json failed — \(String(describing: error), privacy: .public)")
                    lastImportFailures.append("features.json")
                }
            } else {
                logger.error("importData: re-serializing 'features' from the import bundle failed")
            }
        } else {
            logger.notice("importData: import bundle has no usable 'features' section")
        }
        if let appSettings = bundle["appSettings"] as? [String: Any] {
            let applied = applyAppSettings(appSettings)
            logger.notice("importData: applied \(applied) of \(appSettings.count) appSettings keys")
            // 顺手把配置文件夹里那份镜像也刷成刚导入的内容。不刷的话它会一直是覆盖前的
            // 旧值,直到用户下次改动某个设置 —— 中间这段时间里"把配置文件夹拷去别的机器"
            // 带走的是旧偏好,而用户以为自己刚导入的就是全部。
            AppSettingsMirror.write()
        } else {
            logger.notice("importData: import bundle has no 'appSettings' section")
        }

        // 不重启引擎:config.json / features.json 它都按 mtime 自己热重读(lyrics_dir 也在运行中切换),
        // 见 docs/features/14 章「改设置不再重启引擎」。
        return true
    }

    /// 导入前对 `config` 段做的最小净化,规则和理由见 `ImportPolicy`。
    ///
    /// 只在这一处做,不在 ConfigStore 里做:那边处理的是用户自己在界面上敲进去的值,拦下来只会让人莫名其妙
    /// "我填的地址怎么没保存上";这里处理的是外来文件,尤其在备份文件夹可以指向共享目录之后。两者信任级别不同。
    private static func sanitizeImportedConfig(_ configObj: Any) -> Any {
        let (config, droppedRelay) = ImportPolicy.sanitizedConfig(configObj)
        if droppedRelay {
            logger.warning("importData: dropped state_relay_url with an unacceptable scheme (and its token)")
        }
        return config
    }

    /// "清除所有配置":回到刚装完时的样子。跟上面 import/export 用同一套文件 + UserDefaults 盘点逻辑,但不复用
    /// excludedDefaultsKeys:那个集合是"换机器场景下不该带走"的字段(引导状态/废弃字段),这里要连它们一起清掉 ——
    /// hasCompletedOnboarding 清空后下次启动会重新走一遍引导,这正是"最原始配置"该有的样子。
    ///
    /// App 自己的状态清完交给调用方紧接着的 restartApp() 复位,原因同 importData。常驻服务必须在这里显式停掉:
    /// 清空 engineServiceEnabled 不会触发它的 didSet(无默认值的声明在 init 里首次赋值不触发 didSet),LaunchAgent
    /// 不会顺带卸载;而引擎是 KeepAlive=true 的 launchd 进程,配置在启动时读进内存,删掉 config.json 它照样拿着刚被
    /// 清除的 Last.fm session key 继续 scrobble,直到机器重启。用 setEnabledAndWait 而不是 setEnabled:后者是
    /// operationQueue.async 的 fire-and-forget,调用方下一句就是 restartApp() → NSApp.terminate,卸载多半来不及跑完。
    ///
    /// 钥匙串里的账号凭据最先清,清不掉(钥匙串锁着、超时)就什么都不动、返回 false:先删了文件再清不掉保险箱,
    /// 重启后账号会从保险箱叠回来。删文件失败只记日志,照样往下清。
    static func clearAllConfig() async -> Bool {
        // Apple Music 令牌不算设置,留着。
        do {
            try CredentialVaultStore.shared.clearAccountCredentials()
        } catch {
            logger.error("clearAllConfig: clearing keychain credentials failed, nothing cleared — \(String(describing: error), privacy: .public)")
            return false
        }
        // 先停住功能开关和偏好镜像的写盘,再删文件:删完到重启之前,内存里的旧值一写就把刚清掉的整份写回来
        // (文件不在时 FeatureSettingsStore.load 会把内存值整份写回,退出时还会补写一次镜像)。
        await MainActor.run {
            FeatureSettingsStore.shared.suspendWritesForReset()
            AppSettingsMirror.writesSuspended = true
        }
        // 遥测活动、装机当天小结同理:先停记,删完偏好键再清内存里那份(14 章决策 230)。
        TelemetryActivity.shared.isRecording = false
        TelemetryFirstDay.shared.enabled = false
        var ok = true
        if FileManager.default.fileExists(atPath: configURL.path) {
            do { try FileManager.default.removeItem(at: configURL) }
            catch {
                logger.error("clearAllConfig: removing config.json failed — \(String(describing: error), privacy: .public)")
                ok = false
            }
        }
        if FileManager.default.fileExists(atPath: featuresURL.path) {
            do { try FileManager.default.removeItem(at: featuresURL) }
            catch {
                logger.error("clearAllConfig: removing features.json failed — \(String(describing: error), privacy: .public)")
                ok = false
            }
        }
        // 账号设置在内存里那份也换成刚删完的样子(空、且没有待存的改动)。不重载的话,账号页 1.2 秒防抖里还没存的
        // 改动会让 isDirty 为真,紧接着重启时的退出兜底(applicationShouldTerminate)把内存里整份旧凭据
        // 写回 config.json,「清除所有设置」等于白点。
        await MainActor.run {
            ConfigStore.shared.load()
        }
        var clearedCount = 0
        for key in UserDefaults.standard.dictionaryRepresentation().keys {
            guard key.hasPrefix("np:") || key.hasPrefix("KeyboardShortcuts_") else { continue }
            UserDefaults.standard.removeObject(forKey: key)
            clearedCount += 1
        }
        TelemetryActivity.shared.clear()
        TelemetryFirstDay.shared.forget()
        // 镜像也要删。留着它下次启动就会被 restoreIfPristine 原样恢复回来 —— 用户点的
        // 那个"恢复到刚装完时的样子"等于白点。
        AppSettingsMirror.remove()
        // 「已校准」名单跟着一起清。上面那轮把三个偏移键(全局/按播放器/
        // 单曲)都清了,而这份名单是**独立文件**、不在 np: 前缀里 —— 不一起清就会留下一份
        // 孤儿名单:引擎继续拒绝给这些歌自动升级歌词,而它保护的校正值早已不存在,
        // 用户在界面上完全看不到原因。它跟校正值是成对的东西(LyricsOffsetStore
        // .clearAllTrackOffsets 也是这么配对的)。
        await LyricsPinStore.shared.removeAll()
        logger.notice("clearAllConfig: cleared \(clearedCount) UserDefaults keys, filesRemovedOK=\(ok)")

        // 卸 LaunchAgent 并停掉进程。放在清 UserDefaults **之后**:uninstall 只做 launchctl
        // 操作,不回写偏好,顺序上不会把刚清掉的键又写回来。
        let state = await EngineServiceManager.setEnabledAndWait(false)
        logger.notice("clearAllConfig: engine service stopped — stillRunning=\(state.isRunning)")
        return true
    }

    @MainActor
    static func restartApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
        // 经 AppExit 登记原因再终止,见 AppExit 头注。
        AppExit.request(.restartAfterConfigChange)
    }
}
