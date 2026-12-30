import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// `lyrimuse://…` 链接的路由表:整条 URL 解析成一个值,App 只按这个值分派(`DeepLinkRouter`)。认不出的返回 nil,
/// App 闪一句「无法识别的链接」,不再落进 Last.fm 授权回调。见 docs/proposals/deep-links.md 与 14 章「深链」。
///
///     settings/<路径>[/<分段>]      设置窗口翻到那一页(路径表见 `SettingsDeepLink`,分段见 `SettingsDeepLink.section(in:)`)
///     settings/software-update?check=1    软件更新页并顺手检查一次
///     lyrics-manager                歌词管理
///     lyrics-manager/song-versions[?key=<写法键>][&evidence=1][&compare=<写法键>]   歌词管理 + 那一条的「同曲条目」面板(没带 key 是
///                                   详情页正显示的那条;evidence=1 打开就展开概况里的「匹配依据」;compare 打开就选中这一条、显示它跟
///                                   当前条目的对照)
///     lyrics-window                 歌词窗口
///     lyrics-window/search          歌词窗口 + 「搜索歌词…」窗口(同 lyrics-search 那扇)
///     lyrics-search                 「搜索歌词…」小窗(当前这首)
///     lyrics-share                  「分享歌词」窗口(当前这首)
///     whats-new                     「本次更新」卡片(当前版本的更新内容);测试版开它的 GitHub Release 页
///     menubar-panel[?quick=<格子>]   开 / 关菜单栏左键面板,带 quick 时翻到那一格的快捷设置,quick=edit 进编辑
///     menubar-menu                  弹出菜单栏右键菜单(同右键点状态栏图标)
///     onboarding                    欢迎引导
///     action/<名字>[?on=1|0][&step=<秒>]   执行一个动作(= 全局快捷键那一套,见 `LyrimuseAction`)
///     action/next-track?expect=vlc  对播放器发控制的几个动作(`LyrimuseAction.controlsPlayer`、play-mode)带 `expect` 时,
///                                   当前播放器不是这家就不发、记一行;别的动作带了当没带。见 `playerControlRefusal(currentPlayerID:)`
///     action/copy-lyric?translation=1    把当前这句歌词连译文放进剪贴板(不带就是动作 `copyLyricHotkey`)
///     action/surfaces?overlay=1&notch=0&menubar=1   一次设好几个展示面(只带要改的那几个)
///     action/lyrics-offset?ms=-300  这首歌的歌词时间轴直接设成某个值(±10 秒以内)
///     action/play-mode?mode=shuffle[&expect=<播放器 id>] 播放模式设成 list / shuffle / repeat-all / repeat-one(同歌词窗口那两颗键;
///                                   播放器够不到的档位落到 list)
///     x-callback-url/now-playing?x-success=…   把正在播放的信息作为参数打开 x-success(只回给本机 App)
///     lastfm-auth-callback          Last.fm 浏览器授权回跳(内部用)
///     confetti                      彩蛋:灵动岛开着时在它下沿撒一把金色碎屑,3 秒内只认一次(不对外,`easterEggHosts`)
///     debug/<命令>                  本机验证用(见 `DebugCommand`),只在本机偏好 `debug:deepLinks` 打开时才执行
///     debug/screen-geometry         各块屏的几何读数、灵动岛几何与窗口层级、屏幕顶边附近别的进程的窗口写成 JSON(只读)
///     debug/scrobble-hold?minutes=10&id=<名字>[&player=<bundle id>]   测试期开关:这段时间放的歌不记收听;不带 player 挡所有播放器、最多 10 分钟,带 player 只挡那个、最多 120(`off=1` 收掉)
///     debug/scrobble-hold-parked[?drop=<bundle id>]   各播放器停着的测试曲:写回执;带 drop 放掉那个播放器的那一首
///     debug/force-hover?style=glass-row   这一种玻璃按钮样式的淡底一律画成悬停态,不看指针(`off=1` 收掉)
///     debug/star-prompt?state=due   菜单栏面板顶部「点个 star」当作该出(`with-update` 连「已更新到 X」一起,`auto` 收掉):不写记录
///     debug/fill-sweep?state=paused  设置「歌词库」和歌词管理的自动匹配进度当作在这一步(`running` / `finished`,`auto` 收掉):
///                                   不碰引擎和状态文件
///     debug/accessibility-access?scope=partial&allowed=<bundle id,…>   当作辅助功能权限放行到这一步(`none` / `partial` / `full`,
///                                   `off=1` 收掉):只改 Lyrimuse 自己的判断,不动系统授权
///     debug/account-save?state=saved   账号类页面底部那条保存状态当作正在保存 / 失败 / 刚保存完(`off` 交还):不写配置和钥匙串
///     debug/apply-status?do=retry   同设置窗口底部保存失败提示上的「重试」(`dismiss` = 「关闭」)
///     debug/live-activity?offer=on   实时活动:假装给用 / 不给用、开关、当作手动关掉、重新显示、固定一条提示、换样式(见 `LiveActivityDebug`)
///     debug/dock-progress?on=1      Dock 图标上的播放进度:拨开关、拨「在 Dock 中显示」(都写真设置)、当作低电量模式、
///                                   把交给 Dock 的那张画成 PNG(见 `DockProgressDebug`)
///     debug/engine-restart          重启歌词引擎,同设置里的「重启歌词引擎」
///     debug/open-player             把正在放的播放器带到台前,同点来源角标(网页平台翻到正在放歌的标签页)
///     debug/push-hold?minutes=60&id=<名字>   推送暂停:这段时间引擎不推听歌报告等消息,关掉后漏的那期照常补推(`off=1` 收掉)
///     debug/volume?percent=50&expect=vlc   对当前播放器发控制的几条(favorite、seek、volume)带 `expect` 时,当前播放器不是这家就不发;
///                                   idle-resume 必须带(对的是停播页指的那家)。见 `DebugCommand.expectAllows`
///     debug/player-variants?open=kugou_music   设置「音乐 App」里这款播放器的版本浮层(`off=1` 收起),设置窗口要开在「播放器」页
///     debug/player-variant?id=com.kugou.kgyouth&on=0   拨版本浮层里一个版本的开关(写真设置,规则同点开关,拨不了不动)
///     debug/player-version?id=ru.alexfreud.ReAmp&version=2.1.0   给「播放器」页版本落后判断塞个假版本(`off=1` 清空),不碰真播放器
///     debug/player-version-popover?id=ru.alexfreud.ReAmp   打开这个版本所在格子的标记浮层(多版本的是版本浮层,`off=1` 收起),设置窗口要开在
///                                   「播放器」页;再带 `do=feedback` 把开着的浮层翻到反馈页,`do=ignore|email|github` 同点那颗按钮(写真的忽略记录,
///                                   后两个要先开 `debug/hold-opens`),`do=unignore` 撤掉忽略记录(验证收尾用)
///     debug/browser-pair?id=org.mozilla.firefox&platform=youtubeMusic   设置「网页版」里给这个平台配对浏览器(写真设置,同点「+」菜单,
///                                   一并信任);`off=1` 取消配对(信任不动),再带 `untrust=1` 连信任一起撤(验证收尾用)
///     debug/browser-popover?id=com.apple.Safari&platform=youtubeMusic   打开设置「网页版」里这个浏览器头像的气泡;不带 `platform` 打开
///                                   「其他 App」里那一格的(`off=1` 都收起),设置窗口要开在「播放器」页
///     debug/browser-selftest?id=com.apple.Safari                        同设置「网页版」里的「检测」:在当前标签页算 1+1,结果只记日志
///                                   (`browser self test`),不写「上次通过」
///     debug/reveal-tab?id=com.google.Chrome&platform=youtubeMusic       点来源角标时翻标签页、叫浏览器到前台那一步,对指定的浏览器和
///                                   平台直接做,不用在放歌、不用配对,结果只记日志(`debug reveal tab`)。会抢前台
///     debug/browser-ext-command?id=org.mozilla.firefox&host=music.youtube.com&action=ytmRead&args={"title":"x"}
///                                   让 Firefox 系浏览器的 Lyrimuse 扩展执行一条命令(`BrowserExtensionStore.run`),结果记进
///                                   `debug/state` 的 `browserExtension.lastCommand`;`args` 是 JSON 对象,可省
///     debug/position-hint           弹出首次启动那条「⌘ 拖移图标」提示(`off=1` 收起,8 秒自己收),不改「已经看过」的记录;
///                                   带 `invisible=1` 压在墙纸后面
///     debug/lyrics-mini?on=1        不动歌词窗口另开一扇迷你面板(`on=0` 收掉),验面板自己的行为;带 `invisible=1` 压在墙纸后面
///     debug/idle-preview?on=1&w=1288&h=740&appearance=dark&recent=list&artists=0   另开一扇宽窗停播页预览(`on=0` 收掉),
///                                   尺寸、深浅色、「播放记录」样式、「你的常听」空着都在这扇窗里定,不写偏好;带 `invisible=1` 压在墙纸后面;
///                                   `title=&artist=&album=&played=<Unix 秒>` 把唱片卡换成别的歌(歌词、封面照常查缓存)
///     debug/seasonal?ornament=click   设置侧栏底部的节日摆件当作被点了一下(`reduced` 按减弱动态效果点、`hover` / `leave` 指针移上去 / 移开、
///                                   `compact` / `hidden` / `auto` 强制缩小版 / 强制不画 / 交还给余高);
///                                   `pile=<0–100>|auto|shake` 设置卡片边上的堆积定死在百分之几 / 从头自己长 / 当作鼠标沿看得见的卡扫一遍;
///                                   `festival=<节日>|none|auto` 换节日,`burst=1|gold` 关于页来一阵
///     debug/update-autoinstall?simulate=locked   已下好的更新:模拟时机 / 往前拨待装时刻 / 后台检查 / 立即更新 / 取消 / 假把手装一次 /
///                                   发一条「有新版本」通知(见 `UpdateAutoInstallDebug`)
///     debug/update-source?fail=mirror   更新源:改那一档(写真偏好)/ 开关测试版(写真偏好)/ 让某个源的 appcast 或更新包取不到 /
///                                   查不到 Release 列表 / 让 appcast 一直连不上 / 当作在某个地区 / 补查间隔 / 把已装版本当成旧版(见 `UpdateSourceDebug`)
///     debug/update-notes?scroll=bottom   「软件更新」页的发版说明:滚到底 / 回到顶,或算出「更新日志」要开的地址(见 `UpdateNotesDebug`)
///
/// 开窗类的链接(settings、lyrics-manager、lyrics-window、lyrics-search、lyrics-share、whats-new、onboarding、action/open-*)可以再带
/// `background=1`:窗口摆出来,但不激活 App、不抢键盘焦点(`wantsBackground(_:)`)。窗口仍在用户屏幕上。
/// `invisible=1`:在 background 之外把开出来的窗口压到墙纸后面,用户看不见,`screencapture -l` 照样截得到(`wantsInvisible(_:)`),
/// 本机验证截图、录帧用这个(14 章决策 218)。菜单栏面板(`menubar-panel`、`action/toggle-menubar-panel`)也认 `invisible=1`(14 章决策 262)。
/// host 和路径大小写不敏感;scheme 由调用方给(正式 `lyrimuse`,Dev `lyrimuse-dev`,`LyrimuseIdentity.urlScheme`)。
/// 改名、删除任何一条都要先看对外说过没有(CHANGELOG、README、支持回复),说过的保持能用。对外开放的链接都写在
/// docs/url-scheme.md 及其简中、日、韩、西、法、德、意、葡、越、俄、乌克兰、泰、土耳其、印地语版(`docsLanguages`),加、改一条几份一起改(selftest deep-links 组对着动作、设置页和分段查)。
public enum LyrimuseDeepLink: Equatable, Sendable {
    /// 对外文档在 GitHub 上的地址,按界面语言挑一份;`language` 同 `LegalNoticeLinks.usageNoticeURL(language:)`。
    public static func referenceURL(language: String) -> URL {
        let lang = language.lowercased()
        let suffix = lang.hasPrefix("zh") ? ".zh-CN" : docsLanguages.contains(lang) ? "." + UILanguage.localeIdentifier(for: lang) : ""
        return URL(string: LegalNoticeLinks.repo + "/blob/main/docs/url-scheme" + suffix + ".md")!
    }

    /// 除英文、简中外另有一份 docs/url-scheme.<语言>.md 的界面语言;文件名里的语言码按 `UILanguage.localeIdentifier(for:)`(pt-br → pt-BR)。
    public static let docsLanguages = ["ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi"]

    case settings(path: String, checkForUpdates: Bool)
    case lyricsManager
    /// `key`:写法键(`EnrichCacheKeys.normalizedKey` 那种「歌手|歌名|专辑」);nil = 详情页正显示的那一条。`showEvidence`:
    /// 面板打开就展开概况里的「匹配依据」。`compare`:面板打开就选中这一条写法,显示它跟当前条目的对照。
    case lyricsManagerSongVersions(key: String?, showEvidence: Bool, compare: String? = nil)
    case lyricsWindow
    case lyricsWindowSearch
    case lyricsSearch
    case lyricsShare
    case whatsNew
    /// `quick` 是原样的取值(App 侧 `PanelQuickTarget(deepLinkValue:)` 认),认不出时 App 当没带。
    case menuBarPanel(quick: String?)
    case menuBarMenu
    case onboarding
    /// `on`:开关的目标状态(只有 `acceptsTargetState` 的动作收,别的动作带了也当没带);`stepSeconds`:歌词提前 /
    /// 延后的步长(只有 `acceptsStep` 的收,超出 0…`maxStepSeconds` 当没带);`expect`:播放器 id(只有 `controlsPlayer`
    /// 的收,空值当没带),见 `playerControlRefusal(currentPlayerID:)`。
    case action(LyrimuseAction, on: Bool?, stepSeconds: Double?, expect: String? = nil)
    /// 当前这句连译文;只拷原文是动作 `copyLyricHotkey`,同一个链接名。
    case copyLyricWithTranslation
    /// nil = 这一个不动。三个都是 nil 的链接认不出(返回 nil)。
    case setSurfaces(overlay: Bool?, notch: Bool?, menuBar: Bool?)
    /// 这首歌自己的那一份偏移(毫秒),在 ±`maxLyricsOffsetMs` 以内。
    case setLyricsOffset(ms: Int)
    /// `expect` 同 `action` 的。
    case setPlayMode(MusicPlaybackController.MusicPlaybackMode, expect: String? = nil)
    /// x-callback-url:`success` 不收网页、文件、脚本的地址(`isCallbackCandidate`);回传前再看本机由谁来开,
    /// 浏览器开的不回(`isCallbackTarget(_:handler:browsers:)`),网页拿不到正在听什么。
    case nowPlayingCallback(success: URL?)
    case debug(DebugCommand)
    case lastfmAuthCallback
    /// 彩蛋:灵动岛下沿撒一把金色碎屑。不写进对外文档(`easterEggHosts`),见 14 章决策 346。
    case confetti

    /// `debug/update-autoinstall` 的几种动作。
    public enum UpdateAutoInstallDebug: Equatable, Sendable {
        /// `simulate=locked|screensaver|wake|idle`:判的时候当作碰上了这种时机,别的照真值;`simulate=off` 收掉。
        case simulate(UpdateAutoInstall.Simulation?)
        /// `pending-hours=<小时>`:把待装起始时刻拨到这么多小时以前(验提醒圆点和通知)。
        case pendingHours(Double)
        /// `check=1`:在后台检查一次(自动下载开着时下好就交来接管)。
        case check
        /// `install=1`:跟「软件更新」页的「立即更新 / 立即重启」同一个入口。
        case install
        /// `cancel=1`:跟「软件更新」页的「取消」同一个入口(正在检查、正在下载时才有这颗按钮)。
        case cancel
        /// `fake-install=reply|immediate|fail|off`:手里没有待装的更新时,攥一个不会重启的假把手(`reply` / `immediate` 两种)
        /// 走一遍用把手装;`fail` 是装到一半 Sparkle 报失败。`off` 收掉假把手、交还装之前的状态和记下的安装信息。见 15 章决策 138。
        case fakeInstall(FakeInstall)
        /// `notify-available=<版本>`:当作周期检查查到了这一版、「自动下载并安装」关着,发那条「有新版本」通知并记成告诉过了
        /// (不看开关、不碰 Sparkle)。验通知什么时候撤用。版本只认字母、数字、点和连字符,最长 40 个字符。
        case notifyAvailable(version: String)
    }

    public enum FakeInstall: String, Equatable, Sendable {
        case reply, immediate, fail, off
    }

    /// `debug/force-hover` 认的样式名,对应 App 里 `SettingsGlassHoverButtonStyle` 的 `.glassRow` / `.glassListRow` / `.glassIcon`。
    public enum ForcedHoverStyle: String, CaseIterable, Equatable, Sendable {
        case glassRow = "glass-row"
        case glassListRow = "glass-list-row"
        case glassIcon = "glass-icon"
    }

    /// `debug/player-version-popover` 的 `do=`:打开浮层、翻到反馈页,或同点浮层里的那颗按钮;`unignore` 撤掉这个版本的忽略记录。
    public enum PlayerVersionPopoverAction: String, CaseIterable, Equatable, Sendable {
        case open, feedback, ignore, email, github, unignore
    }

    /// `debug/overlay-controls` 的几项,nil / false = 这次不动。
    public struct OverlayControlsDebug: Equatable, Sendable {
        public enum Favorite: String, Equatable, Sendable { case on, off, auto }
        public enum Backdrop: String, Equatable, Sendable { case light, dark, off }

        public var show: Bool?
        public var hover: OverlayControlID?
        public var adjust: Bool?
        public var favorite: Favorite?
        public var notice: Bool
        public var follow: Bool?
        public var theme: String?
        public var backdrop: Backdrop?

        public init(show: Bool? = nil, hover: OverlayControlID? = nil, adjust: Bool? = nil, favorite: Favorite? = nil,
                    notice: Bool = false, follow: Bool? = nil, theme: String? = nil, backdrop: Backdrop? = nil) {
            self.show = show
            self.hover = hover
            self.adjust = adjust
            self.favorite = favorite
            self.notice = notice
            self.follow = follow
            self.theme = theme
            self.backdrop = backdrop
        }
    }

    /// `debug/overlay-hover` 把指针当作停在哪儿(04 章决策 140)。左、右、下是卡片里文字以外的留白。
    /// `controls…` 几个都相对那排按钮(锁定时是解锁键):`gap` 两颗按钮之间,`left` / `right` 胶囊外 12pt,`edge` 胶囊外 2pt,
    /// `seam` 胶囊和卡片之间的缝。
    public enum OverlayHoverSpot: String, CaseIterable, Equatable, Sendable {
        case text, left, right, bottom, controls, outside, off
        case controlsgap, controlsleft, controlsright, controlsedge, controlsseam
    }

    /// `debug/overlay-drag` 走到哪一步(04 章决策 141)。
    public enum OverlayDragStep: String, CaseIterable, Equatable, Sendable {
        case begin, move, drop
    }

    /// `debug/star-prompt` 盖上的状态(14 章决策 368)。
    public enum StarPromptState: String, CaseIterable, Equatable, Sendable {
        case due
        case withUpdate = "with-update"
    }

    /// `debug/fill-sweep` 盖上的进度(11 章决策 207)。
    public enum FillSweepState: String, CaseIterable, Equatable, Sendable {
        /// 自动那一轮因为低电量模式停着。
        case paused
        /// 自动那一轮在跑。
        case running
        /// 自动那一轮跑完了。
        case finished
    }

    /// `debug/update-notes` 的几种动作:「软件更新」页的发版说明卡(14 章决策 328)。
    public enum UpdateNotesDebug: Equatable, Sendable {
        /// `scroll=bottom|top`:说明那一块滚到底 / 回到顶。页面要开着、卡片要在(有新版本或预览钩子)。
        case scroll(toBottom: Bool)
        /// `changelog=1[&lang=<界面语言>]`:算出卡片右上角「更新日志」会打开的地址,写进日志和 `debug/state`,不真的打开;
        /// 带 lang 按那种界面语言算(取值同 `L10n.current`),不带按当前界面语言。卡片显示的版本没有时用已装版本。
        case changelog(language: String?)
    }

    /// `debug/update-source` 的几种动作(15 章决策 167、168)。
    public enum UpdateSourceDebug: Equatable, Sendable {
        /// `set=auto|mirror|github`:改「更新源」那一档,跟设置页同一个偏好。
        case set(UpdateSource.Preference)
        /// `fail=mirror|github|both`:这些源的 appcast 换成取不到的地址;`fail=off`(空集)收掉。只在内存里。
        case fail(Set<UpdateSource.Kind>)
        /// `fail-download=mirror|github|both`:从这些源下更新包时换成取不到的地址;`off` 收掉。只在内存里。
        case failDownload(Set<UpdateSource.Kind>)
        /// `region=<两位字母>`:自动档当作系统地区是这个;`region=off` 回到系统的。只在内存里。
        case region(String?)
        /// `retry-after=<秒>`(1～86400):网络失败后的补查间隔换成这么多秒;`off` 回到 30～60 分钟。只在内存里。
        case retryAfter(TimeInterval?)
        /// `pretend-older=1|0`:把已装版本当成比 appcast 里同号的旧,验证真下载;下好一律不装,后台检查一律拦下。只在内存里。
        case pretendOlder(Bool)
        /// `pretend-background=1|0`:`pretend-older` 开着时后台检查也放行,「自动下载并安装」开着就会下好、交来接管安装;
        /// 接管的把手不装、也不按时机自己装。只在内存里。
        case pretendBackground(Bool)
        /// `beta=1|0`:开关「接收测试版更新」,跟设置页同一个偏好。
        case beta(Bool)
        /// `stall=mirror|github|both`:这些源的 appcast 换成连不上、也不回错的地址(请求一直挂到超时),验检查中途取消;
        /// `stall=off` 收掉。只在内存里。
        case stall(Set<UpdateSource.Kind>)
        /// `fail-list=1|0`:查 GitHub 的 Release 列表(测试版开着时挑 appcast 用)换成连不上的地址。只在内存里。
        case failList(Bool)
        /// `decline-takeover=1|0`:后台下好时不接管安装,Sparkle 让安装器留着等退出,下一次后台检查走计划驱动续装、
        /// 交来已下好的更新(`.reply` 把手)。只在内存里。
        case declineTakeover(Bool)

        /// `fail` / `fail-download` 的取值:`off` 空集、`both` 两个源、源名一个源;认不出为 nil。
        static func kinds(_ raw: String) -> Set<UpdateSource.Kind>? {
            switch raw.lowercased() {
            case "off": return []
            case "both": return [.mirror, .github]
            default: return UpdateSource.Kind(rawValue: raw.lowercased()).map { [$0] }
            }
        }

        static func kindsValue(_ kinds: Set<UpdateSource.Kind>) -> String {
            kinds.count > 1 ? "both" : kinds.first?.rawValue ?? "off"
        }
    }

    /// `debug/song-align` 的 `act`。
    public enum SongAlignAct: Equatable, Sendable, CaseIterable {
        case auto(Bool)
        case listen, cancel, undo, clear, download

        public static let allCases: [SongAlignAct] = [.auto(true), .auto(false), .listen, .cancel, .undo, .clear, .download]

        public init?(queryValue: String) {
            guard let act = Self.allCases.first(where: { $0.queryValue == queryValue.lowercased() }) else { return nil }
            self = act
        }

        public var queryValue: String {
            switch self {
            case .auto(let on): on ? "auto-on" : "auto-off"
            case .listen: "listen"
            case .cancel: "cancel"
            case .undo: "undo"
            case .clear: "clear"
            case .download: "download"
            }
        }
    }

    /// `debug/notch-lock-screen` 一项的取值:当作锁着 / 没锁,或交还给系统(`state=auto`、`session=real`)。
    public enum LockOverride: Equatable, Sendable {
        case locked, unlocked, system

        /// nil = 交还给系统。
        public var locked: Bool? {
            switch self {
            case .locked: true
            case .unlocked: false
            case .system: nil
            }
        }
    }

    /// `debug/idle-preview` 的取值。各项 nil = 照这扇预览窗的默认(宽 1288、高 740、跟系统深浅色、「播放记录」样式跟偏好)。
    public struct IdlePreview: Equatable, Sendable {
        public static let sizeRange = 300...4000
        public var width: Int?
        public var height: Int?
        /// "light" / "dark"。
        public var appearance: String?
        /// "albums" / "list"。
        public var recent: String?
        /// false = 「你的常听」当作没有数据。
        public var artists: Bool
        /// 唱片卡换成这首(nil = 上次那首);歌词、封面照常按歌名歌手专辑查缓存。
        public var title: String?
        public var artist: String?
        public var album: String?
        /// 上次播放时刻(Unix 秒);带了 `title` 时才用,不带就当没记过时刻。
        public var playedAt: Int?

        public init(width: Int? = nil, height: Int? = nil, appearance: String? = nil, recent: String? = nil, artists: Bool = true,
                    title: String? = nil, artist: String? = nil, album: String? = nil, playedAt: Int? = nil) {
            self.width = width
            self.height = height
            self.appearance = appearance
            self.recent = recent
            self.artists = artists
            self.title = title
            self.artist = artist
            self.album = album
            self.playedAt = playedAt
        }
    }

    /// 本机验证用的命令(`lyrimuse://debug/…`)。只给开发机上的验证脚本用,发布出去的 App 默认不认(见 `DebugDeepLinks`)。
    public enum DebugCommand: Equatable, Sendable {
        /// 把一扇窗画成 PNG(App 自己画,不需要屏幕录制权限,窗口在别的桌面空间也画得出)。
        case snapshot(window: String)
        /// 把一扇窗此刻交给窗口服务器的拖窗区写成 JSON(`drag-region-<名字>.json`):标题栏哪几段按住能拖窗、哪些视图把哪块排除在外。
        case dragRegion(window: String)
        /// 把界面状态写成 JSON(开着哪些窗口、面板翻在哪一格、当前播放与第几句、各开关)。
        case state
        /// 把各块屏的几何读数、灵动岛算出的刘海几何和窗口层级、屏幕顶边附近别的进程的窗口写成 JSON
        /// (`screen-geometry.json`,`ScreenGeometryReport`),诊断包里同一份。只读,不改任何窗口。
        case screenGeometry
        /// 把此刻会发的那条遥测心跳写成 JSON(`telemetry-preview.json`),不发出去、不动记账。`today`(`today=1`)时活动里连今天
        /// 这天也带上(真发的心跳只带之前几天),看刚造的卡顿、刚记的次数怎么上报。
        case telemetryPreview(today: Bool = false)
        /// 把装机当天小结的记账、此刻生成的小结和本机的性能累计写成 JSON(`telemetry-first-day.json`),不发出去
        /// (`debug/telemetry-first-day`)。`rehearsal` 为 true(`begin=1`)时先开一份演练记账:照样记、照样到点冻结,但从不发出去,
        /// 本机已经有真的那份时不动;false(`off=1`)去掉演练份。见 14 章决策 310。
        case telemetryFirstDay(rehearsal: Bool?)
        /// 当场补一次性能读数,把两扇窗到此刻为止的可见时长折进当天(`debug/window-time`),不用等 10 分钟那一拍;结果看
        /// `debug/telemetry-first-day`、`debug/telemetry-preview?today=1`。`hidden=1` 起隐身开的验证窗口(`invisible=1`)也计时,
        /// `hidden=0` 恢复不计;不写盘,重启 App 即恢复。见 14 章决策 356。
        case windowTime(countHidden: Bool?)
        /// 让 App 当场崩一次(`debug/crash`):崩之前记下这是故意的(`SimulatedCrash`),下次启动这份崩溃报告照常走诊断导出和
        /// 遥测上报,带 `simulated`,接收端统计不算。验崩溃上报整条链(主程序 UUID 等)用。
        case crash
        /// 这首歌在「第 N 次听」里的写法族写成 JSON(`playcount-family.json`):族键、本尊和并进来的各写法
        /// (`debug/playcount-family?artist=&title=[&counts=1]`)。`counts=1` 时每种写法问一次 Last.fm `track.getinfo`,
        /// 按「第 N 次听」同一条身份去重规则求合计;只读,不写次数表、不算收听、不弹里程碑。
        case playCountFamily(artist: String, title: String, counts: Bool)
        /// 走一遍启动时「移到应用程序文件夹」那一问(`debug/app-move?source=<.app 路径>&dest=<目录>&answer=move|decline`):
        /// 判 `source`(缺省是 App 自己)在不在磁盘映像 / 临时位置、这一版说没说过「不了」,该问就问(带 `answer` 不弹窗、
        /// 直接按它走),移动搬进 `dest`(缺省是 debug 输出目录下的 `app-move-target`,不收 `/Applications`)。不重开、不退出,
        /// 结果写进 `app-move.json`。
        case appMove(source: String?, destination: String?, answer: Bool?)
        /// 不弹保存面板,把诊断包写进 debug 输出目录(`diagnostics-<时刻>.zip`),内容同「导出诊断信息」。
        case diagnostics
        /// 记下此刻的窗口与开关,`restore` 时按它恢复。
        case checkpoint
        /// 回到最近一次 `checkpoint`:关掉之后开出来的窗口,开关设回原值。`invisible=1` 开、压在墙纸后面的场景窗
        /// 没有记点也关(14 章决策 227)。
        case restore
        /// 模拟播放(`PlaybackSimulation`):不读播放器,按这首驱动界面。时长、位置以秒计(最多 `maxPlaybackSeconds`),`playing=0` 停在 `position`,
        /// `ad=1` 这一首按广告报;`artwork=<本机图片的绝对路径>` 给这一首一张封面(验跟随封面的背景、配色);
        /// `file=<本机音频文件的绝对路径>` 当成这一首正在放的本地文件(歌词管理「写入歌曲文件」认它,`NowPlayingLocalFile`),
        /// `file_player=<bundle id>` 是放它的播放器,缺省是模拟播放器自己;`volume=<0…100>` 当成能调音量的播放器,
        /// 歌词窗口的音量胶囊和输出键跟着出现;`playing-duration=<秒>` 是在放那一版的时长,`duration` 当成目录登记的
        /// (放空间音频版这类在放那一版跟目录时长不一样的,位置走到前者为止,05 章决策 194);`rate=<0.25…4>` 是倍速;
        /// `lyrics=<本机文件的绝对路径>` 自带一份歌词(LRC、YRC),不从缓存找。都不写给引擎。
        case simulate(title: String, artist: String, album: String, duration: Double?, position: Double, playing: Bool,
                      ad: Bool = false, artworkPath: String? = nil, localFile: String? = nil, localFilePlayer: String? = nil,
                      volume: Int? = nil, playingDuration: Double? = nil, rate: Double? = nil, lyricsPath: String? = nil)
        /// 模拟什么都没在放(停播页,`debug/simulate?idle=1`)。
        case simulateIdle
        /// 结束模拟,交还真实播放器(`debug/simulate?off=1`)。
        case simulateOff
        /// 翻转当前曲目的「喜欢」,跟点歌词窗口那颗心走同一条路(`debug/favorite[?expect=<播放器 id>]`)。`expect` 见 `expectAllows`。
        case toggleFavorite(expect: String? = nil)
        /// 把正在放的播放器带到台前,跟点来源角标 / 「在 XX 中显示」走同一条路(`debug/open-player`)。
        case openPlayer
        /// 停播页的「继续播放」,跟点那颗键走同一条路、对停播页此刻指的那家播放器(`debug/idle-resume?expect=<播放器 id>`)。
        /// 停播页此刻指的不是 `expect` 那家(或没带 `expect`)就不发:它指的是「上次播放」那家,测试曲不写这个键,
        /// 不核对会把用户自己暂停着的播放器放起来。
        case idleResume(expect: String?)
        /// 跳到这一首的第几秒,跟拖进度条走同一条路(`debug/seek?seconds=[&expect=<播放器 id>]`,0…`maxPlaybackSeconds`)。`expect` 见 `expectAllows`。
        case seek(seconds: Double, expect: String? = nil)
        /// 把播放器音量设成 0…100,跟拖歌词窗口的音量条走同一条路(`debug/volume?percent=[&expect=<播放器 id>]`)。`expect` 见 `expectAllows`。
        case volume(percent: Int, expect: String? = nil)
        /// 对当前播放器发控制的深链(调试的 `favorite`、`seek`、`volume`,`action/` 下 `controlsPlayer` 的几个和 `play-mode`)
        /// 带了 `expect`(`PlaybackPlayer` 的 rawValue)时,当前播放器不是这一家就不发、只记一行;没带照发。验证脚本以为当前是
        /// 被测播放器、其实已经换回用户自己的播放器时,控制不落到用户那家(14 章决策 307、312)。纯函数,selftest 覆盖。
        public static func expectAllows(_ expect: String?, currentPlayerID: String?) -> Bool {
            guard let expect else { return true }
            return expect == currentPlayerID
        }
        /// 系统音量调大 / 调小一格,跟灵动岛上滚一格滚轮走同一条路(`debug/notch-volume?step=up|down`)。
        case notchVolume(up: Bool)
        /// 设置窗口里搜这个词、打开第一条结果:翻页、切分段、展开抽屉,把那一行高亮并滚进可见区
        /// (`debug/settings-search?q=[&hold=<秒>]`)。设置窗口要先开着。
        /// `hold` = 高亮留几秒(1–60),不带是平时的时长;锁屏时画得慢,截图赶不上平时那一下。
        case settingsSearch(query: String, hold: Int? = nil)
        /// 让说明文案里含这段文字的悬停气泡当作被悬停、直接弹出,不看真实指针(`debug/hover-note?q=`);
        /// `off=1` 或没带 q 就全部收回,nil 即收回。设置窗口要先开着、翻到那一页。歌词管理和「搜索歌词…」里点不了的显示档
        /// 那句说明(`UnavailableModeNote`)也认,那扇窗要先开着、选中那首;行尾 ⓘ 小圆钮(`GlassInfoButton`)认了当作点开的。见 14 章决策 205。
        case hoverNote(query: String?)
        /// 这一种玻璃按钮样式的淡底一律画成悬停态,不看 `onHover` 和指针(`debug/force-hover?style=glass-row`);
        /// `off=1` 收回,nil 即收回。晚于它挂上的按钮也照它画,`debug/restore` 同样收回。验悬停淡底的形状用。见 14 章决策 326。
        case forceHover(style: ForcedHoverStyle?)
        /// 打开推送提醒页「推送渠道」里这个渠道的编辑弹窗,跟点那一行走同一条路(`debug/notify-channel?id=`,没带 id 是第一个)。
        /// 设置窗口要先翻到推送提醒页(`settings/account/bark`)。
        case editNotifyChannel(id: String?)
        /// 打开推送渠道列表里这个渠道的「预览」浮层并翻到这一档,跟点那一行的「预览」走同一条路
        /// (`debug/notify-preview?id=<渠道>[&kind=daily|weekly]`,没带 id 是第一个,kind 默认每日;`off=1` 收起)。设置窗口要先翻到推送提醒页。
        case notifyPreview(id: String?, kind: NotificationPreview.Kind?)
        /// 开着的渠道编辑弹窗把引擎结果文件里这一次「测一下」的结论显示出来,跟点「发送测试」等到结果走同一套
        /// (`debug/notify-test-result?id=<结果 id>`;`off=1` 清掉)。不发请求、不推送。
        case notifyTestResult(id: String?)
        /// 账号配置按内存里的样子原样保存一次,跟账号页自动保存走同一条 `ConfigStore.save()`(`debug/config-save`)。
        case saveConfig
        /// 当作前台 App 有一扇这个层级的窗口铺满每块屏(游戏的无边框全屏),悬浮歌词、迷你窗按它抬层,三处「全屏时隐藏」
        /// 按它判全屏:`debug/fullscreen-game?layer=26`,`off=1` 撤掉(nil)。不读真实窗口、不开窗,见 04 章决策 118。
        /// 带 `quiet=1` 照游戏在前台里自己进出全屏:不当场查、不自己维持补查(04 章决策 132)。
        case fullScreenGame(layer: Int?, quiet: Bool)
        /// 当作辅助功能权限放行到这一步、放行了这几个 App(`debug/accessibility-access?scope=partial&allowed=com.a,com.b`),
        /// `off=1` 撤掉(nil)。只在内存里,不动系统授权。见 14 章决策 360。
        case accessibilityAccess(AccessibilityAccess.Snapshot?)
        /// 不动用户那扇歌词窗口,另开一扇迷你面板(`debug/lyrics-mini?on=1`,`on=0` 收掉),走「直接打开迷你」同一条路
        /// (`LyricsMiniPanelHost.show`);带 `invisible=1` 压在墙纸后面。已经有迷你面板时不开、收的时候只收这条开的那扇。
        /// 收掉后「开着 / 是迷你 / 迷你位置」几个键还原成开之前的样子。见 04 章决策 132。
        case lyricsMiniPanel(on: Bool)
        /// 弹出首次启动那条「⌘ 拖移图标」提示气泡(`debug/position-hint`,`off=1` 收起),8 秒自己收。不读也不写「已经看过」的记录;
        /// 带 `invisible=1` 压在墙纸后面。见 06 章决策 139。
        case positionHint(on: Bool)
        /// 不动歌词窗口,另开一扇宽窗停播页预览(`debug/idle-preview?on=1`,`on=0` 收掉)。尺寸、深浅色、「播放记录」样式、
        /// 「你的常听」空着都只作用在这扇窗里,不写偏好;带 `invisible=1` 压在墙纸后面。nil = 收掉。
        case idlePreview(IdlePreview?)
        /// 当作有一方要读菜单栏两侧占用(`debug/menubar-occupancy?on=1|0[&front=self]`):打开就补读前台菜单、全量扫一轮状态栏图标,之后照常轮询,
        /// 读数报在 `debug/state` 的 `menuBarOccupancy`。`front=self` 当作前台 App 就是自己,不用真的激活。
        /// 只在内存里,不动设置、不出正中那几扇。
        case menuBarOccupancy(on: Bool, frontIsSelf: Bool = false)
        /// 当作屏幕刚锁上:拆掉关着、等锁屏再拆的窗口内容(`debug/release-closed-windows`,同 `ClosedWindowContent.releaseDeferred`)。
        case releaseClosedWindows
        /// 歌词管理的列表做一个动作,做完把列表此刻的样子记进日志(`debug/manager-list?op=<动作>`),验列表、量主线程停顿用;
        /// 动作原样交给 App(`LyricsManagerDebugOp`)。歌词管理要开着。`selectrows:0,1,2` 按不分组的列表行号多选,
        /// `batch:instrumental` 同多选面板「全部标为纯音乐」。
        case managerList(op: String)
        /// 歌词预览下一次跟随换句开始滑动 `delayMs` 毫秒后,往可视区正中(往下挪 `dy` 点)此刻画着的那一行的时间按钮点一下,
        /// 跟真点击同一条路;画面上是哪一行、按落点算是哪一行、跳到了哪一行写进 `preview-click.json`
        /// (`debug/preview-click[?delay=<毫秒>&dy=<点>]`,默认 150 毫秒、0 点)。预览要开着、在跟随。见 11 章决策 189。
        case previewClick(delayMs: Int, dy: Int)
        public static let defaultPreviewClickDelayMs = 150
        /// 主线程心跳(`debug/main-thread-gaps?on=1|0[&min=<毫秒>]`):每 10 毫秒一拍,两拍隔了 `min`(默认 100)毫秒以上记一行
        /// `gap <毫秒> ms after [<最近一次 manager-list 动作>]`,量一个动作让主线程停了多久。
        case mainThreadGaps(on: Bool, minMs: Int? = nil)
        /// 让主线程停 `seconds` 秒(`debug/main-thread-stall?seconds=<秒>[&throttle=locked|low_priority|none][&busy=1][&lock=1]
        /// [&unrecovered=1]`,
        /// 不超过 `maxMainThreadStallSeconds`):卡顿探针照真卡顿记日志、采栈、记概况,概况带 `simulated`
        /// (`MainThreadWatchdog.simulateStall`,不计卡顿次数、接收端统计不算);带 `throttle` 时这段停顿里看门狗的节流读数
        /// 当作是那一种(`MainThreadThrottle.Reading(simulating:)`),不锁屏就能验节流标记;`none` 当作没被压着,锁着屏也占普通的概况名额。默认睡着停(不占 CPU),
        /// `busy=1` 空转着停(占满 CPU),验概况里主线程 CPU 时间的两头;`lock=1` 等一把后台线程拿着的锁,`unrecovered=1` 停完了
        /// 概况也留成没恢复,两个一起验没恢复的卡顿带上别的线程的栈(`TelemetryHang.otherThreads`)。
        case mainThreadStall(seconds: Double, throttle: String?, busy: Bool = false, lock: Bool = false, unrecovered: Bool = false)
        /// `mainThreadStall` 最多停几秒:引擎 15 秒收不到保活就判 App 不可用。
        public static let maxMainThreadStallSeconds: Double = 12
        /// 关掉 / 接回一条来源(`debug/knockout?leg=<名字>&on=0|1`,`on=0` 关掉):验证退路撑不撑得住,见 `SourceKnockout`。
        case knockout(leg: SourceKnockout.Leg, on: Bool)
        /// 测试期开关(`debug/scrobble-hold?minutes=<分钟>&id=<名字>&player=<bundle id>`,不带 minutes 是 `defaultScrobbleHoldMinutes`;
        /// `off=1` 收掉这个 id 那一条,不带 id 全部收掉,`minutes` 记成 0):开着时测试播放不发 Last.fm / ListenBrainz、不记本地收听日志。
        /// 带 `player` 只挡那个播放器、最多 `maxScrobbleHoldMinutes` 分钟;不带 `player` 挡所有播放器、最多 `maxGlobalScrobbleHoldMinutes`
        /// 分钟(会连用户自己在听的真歌一起吞,封得短)。到点自己失效。租约表见 `ScrobbleHold`,12 章决策 98、226。
        case scrobbleHold(minutes: Int, id: String?, player: String?)
        /// 推送暂停(`debug/push-hold?minutes=<分钟>&id=<名字>`,取值、默认、`off=1` 同 `scrobbleHold`,上限 `maxScrobbleHoldMinutes`、不分播放器):
        /// 开着时引擎除「发送测试」外不推,听歌报告不记水位,关掉或到期后照常推。租约表 `ScrobbleHold.pushHoldFileName`,15 章决策 163。
        case pushHold(minutes: Int, id: String?)
        /// 停着的测试曲(`debug/scrobble-hold-parked`,12 章决策 164):不带参数只把 App 两份和引擎那份写进回执
        /// `scrobble-hold-parked.json`;`drop=<bundle id>` 放掉那个播放器停着的那一首(App 两份当场改,引擎下一拍改)。
        case scrobbleHoldParked(drop: String?)
        /// 跟引擎 scrobblehold.go 的 scrobbleHoldMax 相同,两处一起改:带了播放器(只挡那个)的测试期租约和推送暂停的上限。
        public static let maxScrobbleHoldMinutes = 120
        /// 不带播放器(挡所有)的测试期租约上限,跟引擎 scrobbleHoldGlobalMax 相同,两处一起改。
        public static let maxGlobalScrobbleHoldMinutes = 10
        public static let defaultScrobbleHoldMinutes = 30
        /// 当作这个播放器已经在出声却没报 Now Playing 满了提示的时长,发一次跟轮询同一条的提示信号
        /// (`debug/reporting-switch-hint?bundle=<bundle id>`,见 `PlayerReportingDiagnostics.reportingSwitchHintNotification`)。
        case reportingSwitchHint(bundleID: String)
        /// 菜单栏歌词放正中 / 放回图标旁(`center`)、正中放哪几块屏(`screen`:all / auto / 屏幕身份串,同设置页「显示在」),
        /// 以及当作没有刘海、直接压在屏幕正中(`ignoreNotch`,不落盘,App 重启复原):
        /// `debug/menubar-center?center=1&screen=all&ignore-notch=1`,至少带一个。刘海屏的开发机靠它验无刘海屏的摆法。
        /// `hover=1|0`、`click=left|right`:当作指针进出、在正中第一扇正中点了一下(左键 / 右键),不动真鼠标验交互;
        /// 右键弹出的菜单 3 秒后自己收。
        case menuBarCenter(center: Bool?, ignoreNotch: Bool?, screen: String? = nil, hover: Bool? = nil, click: String? = nil)
        /// 状态栏那一格(图标旁)放不下时的退路,只在内存里、不写设置(06 章决策 114):`min-width` 让歌词那一格至少这么长(pt,
        /// 0 撤掉),造出放不下的场景;`room` 当作估出来还能放这么长(0 撤掉),验收窄之后仍放不下的那一步;`reset=1` 撤掉收窄和
        /// 只留图标;`taller` 判位置时当作按钮窗口比实际高这么多(pt,上下各一半,0 撤掉),造出状态栏窗口比这块屏的菜单栏高的
        /// 双屏场景(06 章决策 118);`raise` 判位置时当作按钮窗口往上挪这么多(pt,0 撤掉),连图标那一格也判成藏掉,验只留图标
        /// 之后放回歌词那一步;`off=1` 全部撤掉。至少带一个:`debug/menubar-slot?min-width=900&room=600`。
        case menuBarSlot(minWidth: Double?, room: Double?, reset: Bool, taller: Double? = nil, raise: Double? = nil)
        /// 设置页菜单栏编辑台从工具栏打开一个浮层,跟点那颗按钮同一条路:`debug/menubar-popover?open=layout|content|color|font|behavior`,
        /// `off=1` 收起(`open` 为 nil)。认不认得浮层名由 App 判,认不出的当收起。
        case menuBarPopover(open: String?)
        /// 设置「音乐 App」格子的版本浮层:`debug/player-variants?open=<播放器 rawValue>`,`off=1` 收起(`open` 为 nil)。
        /// 认不认得播放器、它有没有版本由 App 判,认不出的当收起。
        case playerVariants(open: String?)
        /// 拨版本浮层里一个版本的开关:`debug/player-variant?id=<bundle id>&on=1|0`,两个都要带。写的是真设置,规则同点开关
        /// (`PlayerVariants.toggling`,拨不了不动)。
        case playerVariant(bundleID: String, on: Bool)
        /// 给设置「播放器」页的版本落后判断塞一个假装装好的版本:`debug/player-version?id=<bundle id>&version=<版本号>`,
        /// `off=1` 清空全部(`id` 为 nil)。只覆盖这台机器读到的版本,不碰真播放器;验「装的大版本超过实测」用。
        case playerVersionOverride(id: String?, version: String?)
        /// 版本落后标记的浮层:`debug/player-version-popover?id=<bundle id>`,`do=` 是 `PlayerVersionPopoverAction`(不带 = open),
        /// `off=1` 收起(`id` 为 nil)。这个 bundle id 有没有标记由 App 判,没有的不动。
        case playerVersionPopover(id: String?, action: PlayerVersionPopoverAction)
        /// 「网页版」里给一个平台配对浏览器:`debug/browser-pair?id=<bundle id>&platform=<平台 id>`,`off=1` 取消,
        /// 取消时再带 `untrust=1` 连信任一起撤。写的是真设置,同点「+」菜单(`BrowserPairing.trustAndPair` / `unpair`)。
        case browserPair(bundleID: String, platformID: String, on: Bool, untrust: Bool = false)
        /// 设置「网页版」里浏览器头像的气泡:`debug/browser-popover?id=<bundle id>&platform=<平台 id>`;不带 `platform` 是「其他 App」
        /// 里那一格的;`off=1` 都收起(`bundleID` 为 nil)。只开气泡,不改设置。
        case browserPopover(bundleID: String?, platformID: String? = nil)
        /// 让 Firefox 系浏览器的扩展执行一条命令:`debug/browser-ext-command?id=<bundle id>&host=<网站>&action=<命令>[&args=<JSON 对象>]`,
        /// 结果记进 `debug/state` 的 `browserExtension.lastCommand`。只读写那一页,不改设置。
        case browserExtensionCommand(bundleID: String, host: String, action: String, args: String)
        /// 试一次能不能让这个浏览器执行 JS:`debug/browser-selftest?id=<bundle id>`,结果只记日志。不会启动没在跑的浏览器。
        case browserSelfTest(bundleID: String)
        /// 对这个浏览器直接做「翻到这个平台的标签页、叫到前台」(`BrowserPositionProbe.revealPlayingTab`),翻不到不兜底。
        case revealTab(bundleID: String, platformID: String)
        /// `min-width`、`room` 认的范围。
        public static let menuBarSlotLengthRange: ClosedRange<Double> = 0...4000
        /// `debug/menubar-slot?taller=`、`raise=` 收的范围。
        public static let menuBarSlotTallerRange: ClosedRange<Double> = 0...100
        /// 菜单栏图标用不用封面(`artwork`)、那一格显示什么(`content`:lyrics / translation / title / titleArtist,同设置页
        /// 「显示内容」四档)、图标大小(`icon-size`:small / standard / large)、图标款式(`icon-style`:
        /// `MenuBarIconStyle` 的 rawValue)、悬停时显示播放控制(`hover-controls`)、副行(`secondary`:off / nextLine /
        /// translation / translationInline / romanization,同设置页「副行」五档)、对齐方式(`alignment`:leading / center /
        /// trailing)、图标动画(`icon-animates`)、暂停时保留歌词(`keep-paused`)、歌词旁的图标(`icon-position`:off / leading /
        /// trailing)、文字颜色(`text-color`:RRGGBB 或 RRGGBBAA,存成 `#RRGGBBAA`;留空 = 跟随系统)、宽度模式(`width-mode`:fixed / adaptive),跟设置页走同一个设置:
        /// `debug/menubar-display?artwork=1&content=title&icon-size=large&icon-style=vinyl&hover-controls=1&secondary=off&alignment=trailing&icon-animates=0&keep-paused=1&icon-position=off&text-color=FF6A00&width-mode=fixed`,
        /// 至少带一个。
        case menuBarDisplay(artwork: Bool?, content: String?, iconSize: String? = nil, iconStyle: String? = nil,
                            hoverControls: Bool? = nil, secondary: String? = nil, alignment: String? = nil,
                            iconAnimates: Bool? = nil, keepsLyricsWhenPaused: Bool? = nil,
                            iconPosition: String? = nil, textColorHex: String? = nil, widthMode: String? = nil)
        /// 日语读音标罗马字还是假名,跟设置页「日语读音」走同一条路(`debug/japanese-reading?style=romaji|kana`)。
        case japaneseReading(JapaneseReadingStyle)
        /// 逐词读音标在字的上方还是下方,跟设置页「注音位置」走同一条路(`debug/reading-position?position=above|below`)。
        case readingPosition(PerWordReadingPosition)
        /// 悬浮歌词的「卡拉OK效果」,跟设置页走同一个设置(`debug/overlay-karaoke?on=0|1`),`debug/restore` 还原。
        case overlayKaraoke(Bool)
        /// 歌词窗口完整尺寸的「控件大小」百分比,跟设置页走同一个设置(`debug/lyrics-window-controls?percent=130`,
        /// 100…200,`LyricsWindowControlScale.percentRange`)。带 `draft=1` 时跟拖滑杆途中一样,只给设置页预览、不写设置。
        case lyricsWindowControls(percent: Double, draft: Bool = false)
        /// 歌词窗口完整尺寸的「歌名大小」百分比,跟设置页走同一个设置(`debug/lyrics-window-title-size?percent=150`,
        /// 100…200,`LyricsWindowTitleScale.percentRange`)。带 `draft=1` 时跟拖滑杆途中一样,只给设置页预览、不写设置。
        case lyricsWindowTitleSize(percent: Double, draft: Bool = false)
        /// 歌词窗口完整尺寸的排版与景深(九根滑杆,跟设置页走同一个设置):参数名是 `LyricsWindowListTuning.Item` 的原始值,
        /// 值是百分数,至少带一项,越界、不是数的整条不认:
        /// `debug/lyrics-window-typesetting?font-scale=120&romanization-size=60&translation-size=60&line-spacing=-20&romanization-gap=10&translation-gap=10&upcoming-dim=50&past-dim=120&blur=0`。
        /// 带 `draft=1` 时跟拖滑杆途中一样,只给设置页预览、不写设置;不带时写设置并清掉草稿。
        case lyricsWindowTypesetting(values: [LyricsWindowListTuning.Item: Double], draft: Bool = false)
        /// 歌词窗口完整尺寸读音行、译文行的字体、粗细、颜色(跟设置页走同一个设置):参数名是 `LyricsWindowSubLines.Item`
        /// 的原始值,值按 `Item.storedValue(fromQuery:)` 认(`follow` 跟随正文,字体另认 `system`),至少带一项,认不出来的整条不认:
        /// `debug/lyrics-window-sublines?romanization-font=Georgia&romanization-weight=light&romanization-color=FF6A00&translation-font=system&translation-weight=follow&translation-color=follow`。
        case lyricsWindowSubLines(values: [LyricsWindowSubLines.Item: String])
        /// 歌词窗口完整尺寸的「文字颜色」档位、迷你的「歌词布局」(跟设置页走同一个设置,原始值同存盘值,至少带一项,认不出来的整条不认):
        /// `debug/lyrics-window-style?text-color=auto|light|dark|custom&mini-layout=oneLine|compact|list`。
        case lyricsWindowStyle(textColor: LyricsWindowTextColorMode?, miniLayout: LyricsWindowMiniLyricsLayout?)
        /// 歌词窗口完整尺寸的「背景」档位和纯色 / 渐变起点的颜色(跟设置页走同两个设置,至少带一项,认不出来的整条不认):
        /// `debug/lyrics-window-background?mode=artwork|solid|gradient|glass&color=FFFFFF33`(颜色 RRGGBB 或 RRGGBBAA,存成 `#RRGGBBAA`)。
        case lyricsWindowBackground(mode: LyricsWindowBackgroundMode?, color: String?)
        /// 歌词窗口半透明背景读的壁纸亮度改读这个文件(所有屏幕),后台读之前先等 `delay-ms` 毫秒(0…`maxWallpaperLumaDelayMs`,造「壁纸文件打开要等」),不落盘:
        /// `debug/wallpaper-luma?path=<绝对路径>&delay-ms=3000`,`off=1` 换回真壁纸。不改用户的桌面壁纸就能验深 / 浅壁纸下的字色。
        case wallpaperLuma(path: String?, delayMs: Int = 0)
        /// 当作指针进 / 出歌词窗口(`debug/lyrics-window-pointer?inside=1|0`):完整尺寸走「闲置隐藏」的进出,迷你走面板的悬停进出,
        /// 跟真指针进出走同一处,不挪鼠标就能验按钮组和红绿灯的显隐。
        case lyricsWindowPointer(inside: Bool)
        /// 歌词窗口右下箭头菜单里「动态封面」那一项(`debug/motion-cover`,跟点那一项同一处 `LyricsWindowMotionCover.toggle()`),
        /// `on=1|0` 直接设成开 / 关。写的是设置里「动态封面」那个总开关。
        case motionCover(on: Bool?)
        /// 歌词窗口右下箭头往上弹的小菜单开 / 收(`debug/lyrics-window-action-menu?open=1|0`),跟点箭头写同一个状态。
        case lyricsWindowActionMenu(open: Bool)
        /// 歌词窗口右栏切到「播放记录」/ 切回歌词(`debug/lyrics-window-history?open=1|0`),跟点控制条那颗钮写同一个状态。
        /// 窗口要先开着,关着时这一下没人接。
        case lyricsWindowHistory(open: Bool)
        /// 歌词窗口「⋯」菜单里的「你的常听」面板开 / 收(`debug/lyrics-window-charts?open=1|0[&kind=<种类>][&period=<时段>]`),跟点那一行
        /// 写同一个状态;`kind`(`tracks` / `albums` / `artists`)、`period`(`7day` / `1month` / `12month` / `overall`)打开时切到那一档。
        /// 窗口要先开着、「⋯」按钮露着。
        case lyricsWindowCharts(open: Bool, kind: String?, period: String?)
        /// 设置页 Last.fm / ListenBrainz 最近记录里那一行的「第 N 次收听」弹出合并明细(`debug/play-count-breakdown?uts=<秒>`,按那条收听的
        /// 时刻认行;`off=1` 收起),跟点那颗钮同一个状态。那一页要先开着。
        case playCountBreakdown(uts: Int64?)
        /// 当作指针停在歌词窗口红绿灯附近窗口坐标(左上原点)(x, y) 上(`debug/lyrics-window-traffic-hover?x=26&y=26`):按系统组悬停跟踪区
        /// 此刻的矩形判进出,进出变了才给窗口框架报一次进 / 出,不挪鼠标就能验 × − ⤢ 画不画。`off=1` 当作离开。
        case lyricsWindowTrafficHover(x: Double, y: Double)
        case lyricsWindowTrafficHoverOff
        /// 把红绿灯的组悬停跟踪区按系统默认位重挂、按钮留在原处(`debug/lyrics-window-traffic-hover?legacy=1`,重现 07 章决策 210
        /// 修之前的样子),或按按钮此刻的位置重挂(`legacy=0`)。
        case lyricsWindowTrafficHoverLegacy(Bool)
        /// 完整尺寸歌词窗口的红绿灯当作窗口是 / 不是 key 来显隐,不看真的 key 状态(`debug/lyrics-window-key?state=on|off|auto`,
        /// `auto` = 交还给它)。不提前台就能验完整尺寸红绿灯的显隐与摆位;只管红绿灯,别的按 key 走的照旧。nil = auto。
        case lyricsWindowKey(override: Bool?)
        /// 完整尺寸歌词窗口进 / 出原生全屏(`debug/lyrics-window-fullscreen?state=on|off`),跟菜单栏面板的全屏键走同一处;
        /// 已经在要的状态就不动。进全屏要先激活 App(全屏作用在 key 窗口上)。
        case lyricsWindowFullScreen(on: Bool)
        /// 设置页「歌词窗口」那一段的预览切到完整 / 迷你尺寸(`debug/lyrics-window-preview?size=full|mini`),跟点预览下面那个
        /// 切换写同一个偏好;下面的配置卡跟着换成那一套。
        case lyricsWindowPreview(mini: Bool)
        /// 歌词窗口改成给的外框尺寸(点,左上角不动,没带的那一边不变),再对窗口里的图层歌词列表补发一次拖完松手
        /// (`viewDidEndLiveResize`):`debug/lyrics-window-resize?width=900&height=640`;都不带 = 尺寸不动、只发松手。
        /// 程序改尺寸不走 live resize。各列表定格重套了几行看 `debug/state` 的 `lyricsLayerLists`(07 章决策 231)。
        case lyricsWindowResize(width: Double?, height: Double?)
        /// 触控栏「歌词颜色」那一档,跟设置页走同一个设置(`debug/touchbar-display?color=white|cover|custom|rainbow`)。
        case touchBarDisplay(color: TouchBarLyricsColorMode)
        /// 灵动岛「歌词颜色」那一档和自定义色,跟设置页走同一个设置(`debug/notch-lyrics-color?color=accent|custom|rainbow[&hex=RRGGBB]`)。
        /// `hex` 解析时补成 `#RRGGBBAA`;`hex=` 带空值 = 清回没选过(空串);nil = 不动自定义色。
        case notchLyricsColor(color: NotchLyricsColor, hex: String?)
        /// 当作键盘焦点在 / 不在输入框里,不看辅助功能读到的(`debug/touchbar-typing?state=on|off|auto`,`auto` = 交还给它)。
        /// 不动用户的焦点验「输入时收起」。nil = auto。
        case touchBarTyping(override: Bool?)
        /// 触控栏「在指定 App 中收起」把前台当作是哪个 App,不看真的前台(`debug/touchbar-front-app?bundle=<bundle id>|auto`,
        /// `auto` = 交还给它)。不动用户的前台验收起和展开;名单空时没有动作。nil = auto。
        case touchBarFrontApp(override: String?)
        /// 触控栏「在指定 App 中收起」的名单,跟设置页走同一个设置,整份换掉(`debug/touchbar-collapse-apps?bundles=<id>[,<id>…]`,
        /// `bundles=` 带空值 = 清空)。
        case touchBarCollapseApps(bundles: [String])
        /// 触控栏「暂停时自动收起」开关和暂停多久收起,跟设置页走同一个设置(`debug/touchbar-pause-collapse?delay=10|20|30|60&on=1|0`,
        /// 两项至少带一项;秒数只认 `TouchBarAutoPresent.pauseCollapseDelayChoices` 里的)。nil = 不动那一项。
        case touchBarPauseCollapse(on: Bool?, delaySecs: Int?)
        /// 触控栏「隐藏收起键」开关,跟设置页走同一个设置(`debug/touchbar-hide-collapse?on=1|0`)。
        case touchBarHideCollapseKey(on: Bool)
        /// 触控栏自动展开 / 收起当作在放 / 停了,不看播放器(`debug/touchbar-playing?state=on|off|auto`,`auto` = 交还给它)。
        /// 不碰播放器、不盖掉歌词就能造「展开着 → 暂停」验自动收起。nil = auto。
        case touchBarPlaying(override: Bool?)
        /// 实时活动(`debug/live-activity`):`offer=on|off|auto` 假装这个版本给用 / 不给用(低于 macOS 27.3 的样子)/ 交还,跨重启保留;
        /// `on=1|0` 开关;`act=dismiss|again` 当作在系统里手动关掉了 / 点「重新显示」;
        /// `notice=system-off|dismissed|needs-window|overlap|auto` 设置页固定显示这条提示 / 交还;
        /// `card=classic|list|focus`、`lines=3|5|7`、`pill=coverAndLyrics|lyricsAndSecondary|wide|<左>-<右>`(如 `cover-wave`,取值见
        /// `LiveActivityPillContent`)改设置里那几项,`pill-width=80` 改正选着的那种胶囊一侧的字宽(窄过下限按下限);
        /// `wave=0|1|2|3|auto` 音浪固定叠几层(0 = 减弱动态效果的样子,1 = 低电量模式的样子)/ 交还。一次只带一项。
        case liveActivity(LiveActivityDebug)
        /// Dock 图标上的播放进度(`debug/dock-progress`):`on=1|0` 开关、`dock=1|0`「在 Dock 中显示」、`low-power=on|off|auto`、
        /// `render=1` 把交给 Dock 的那张写成 `dock-tile.png`。一次只带一项。
        case dockProgress(DockProgressDebug)
        /// 触控栏换到「更多」页 / 回到歌词页(`debug/touchbar-more?page=more|lyrics[&items=all]`),同点「⋯」键、点返回(那一页除了返回没有别的项时不换过去,`items=all` 除外);
        /// `items=all` 时七项全放、不看播放器支持哪几项,不碰播放器验这一页放不放得下。展开条收着时只换页、不展开。
        case touchBarMorePage(open: Bool, allItems: Bool)
        /// 把「更多」页七项按给的宽离屏排一次,报系统藏掉了哪几项(`debug/touchbar-more-layout?width=621,940`,逗号分隔,
        /// 1～4 个、每个 100～2200pt),结果写进调试目录的 `touchbar-more-layout.json`。没有触控栏模拟器时验放不放得下。
        case touchBarMoreLayout(widths: [Double])
        /// 歌词管理当作被挡住 / 露出来,不看遮挡状态和桌面空间(`debug/manager-visibility?state=hidden|visible|auto`,`auto` = 交还给它)。
        /// 不切桌面、不动别的窗口就能验「看不见时停轮询、重新露出来补读」。nil = auto。
        case managerVisibility(override: Bool?)
        /// 设置窗口当作被挡住 / 露出来,不看遮挡状态和桌面空间(`debug/settings-visibility?state=hidden|visible|auto`,
        /// `auto` = 交还给它)。不提前台就能验设置页里看得见才跑的轮询(歌词库、账号页)。nil = auto。
        case settingsVisibility(override: Bool?)
        /// 设置窗口的圣诞彩蛋当作在 / 不在季节里,不看日期(`debug/seasonal?christmas=on|off|auto`,`auto` = 交还给日期)。
        /// `off` 等于哪个节日都不是。只在进程里,重启回到跟日期走。nil = auto。见 14 章决策 291。
        case seasonalChristmas(override: Bool?)
        /// 设置窗口的节日彩蛋和程序坞图标当作某个节日 / 哪个都不是,不看日期
        /// (`debug/seasonal?festival=christmas|newyear|springfestival|valentine|halloween|aprilfools|midautumn|worldmusicday|none|auto`,`auto` = 交还给日期)。
        /// 只在进程里,重启回到跟日期走。nil = auto。见 14 章决策 294。
        case seasonalFestival(override: SeasonalEasterEgg.Forced?)
        /// 关于页当作连点图标凑够了,来一阵这个节日的粒子(`debug/seasonal?burst=1`)。不在节日里不做事。
        case seasonalBurst
        /// 同上,这一阵直接是金色版(`debug/seasonal?burst=gold`),不掷那 1/50。见 14 章决策 346。
        case seasonalGoldenBurst
        /// 设置侧栏底部的节日摆件当作被点了一下 / 按减弱动态效果点了一下 / 指针移上去 / 移开 / 强制缩小版 / 强制不画 / 交还给余高
        /// (`debug/seasonal?ornament=click|reduced|hover|leave|compact|hidden|auto`)。只在进程里;侧栏上没有摆件时前四样不做事。见 14 章决策 364。
        case seasonalOrnament(SeasonalEasterEgg.OrnamentAct)
        /// 设置卡片边上的节日堆积:定死厚度 / 从头自己长 / 抖落一遍(`debug/seasonal?pile=<0–100>|auto|shake`)。只在进程里;
        /// 不在节日里没有卡可动。见 14 章决策 365。
        case seasonalPile(SeasonalEasterEgg.PileAct)
        /// 隐身开的验证窗口当作屏幕锁上 / 解锁了(`debug/screen-lock?state=locked|unlocked`),用户看得见的窗口和歌词那一拍不受影响。
        /// 不锁用户的屏幕就能验「锁屏时停表、解锁后接着走」。
        case screenLock(locked: Bool)
        /// 「文字稿跟随声音」开 / 关(`debug/transcript-follow?on=1|0`),`download=1` 等于按那一行的「下载」。状态看 `debug/state` 的 `transcriptAlign`。
        case transcriptFollow(on: Bool?, download: Bool)
        /// 等于按歌词窗口里插了广告那条提示的「打开设置」(`debug/transcript-follow?reveal=1`):设置翻到「播客文字稿」那一行。可带 `invisible=1`。
        case transcriptFollowReveal
        /// 听声音对齐歌词(`debug/song-align?act=listen|cancel|undo|clear|download|auto-on|auto-off`):等于按那颗按钮、撤回、
        /// 清除全部、下载语言包、拨「自动对齐」开关。状态看 `debug/state` 的 `songAlign`。
        case songAlign(SongAlignAct)
        /// 悬浮歌词和平时那份灵动岛当作屏幕锁上 / 解锁(`debug/lock-veil?state=locked&seconds=30|unlocked|auto`):停发换句、整窗透明,
        /// 掀开时补当前句。秒数 1~120、不带是 30,只跟 `locked` 用,到点自己交还;歌词那一拍和 `ScreenVisibility` 不动。
        case lockVeil(LockOverride, seconds: Int?)
        /// 整个 App 当作屏幕看不见(`debug/screen-hidden?state=hidden&seconds=60`,秒数 1~600、不带是 60,到点自己交还;`state=auto`
        /// 当场交还):常驻轮询停表 / 放慢、动画停、触控栏不登记。歌词那一拍、锁屏上的灵动岛、播放轮询照真实状态走。nil = 交还。
        case screenHidden(seconds: Int?)
        /// 反过来,锁着屏也当作看得见(`debug/screen-hidden?state=visible&seconds=60`,秒数和交还同上),歌词那一拍、听声音对时照常走:
        /// 屏幕锁着时验只在看得见时才跑的东西。不解锁、不点亮屏幕,画面仍然没人看得到。
        case screenVisible(seconds: Int)
        /// 灵动岛「锁屏时显示」那份当作锁屏 / 解锁了,不锁用户的屏幕(`debug/notch-lock-screen?state=locked|unlocked|auto`):
        /// 露的是一份压在墙纸后面的实例(不挪进锁屏那层),不看两个开关;解锁兜底轮询照常每 0.5 秒在后台真问一次会话。
        /// `session=locked|unlocked|real` 把交给解锁判定的那个结果换成这一档。两项至少带一项,没带的那项不动;
        /// `state=auto` 和 `debug/restore` 交还、拆掉那份实例。不改 `ScreenVisibility`、不停歌词那一拍。见 05 章决策 207。
        case notchLockScreen(state: LockOverride?, session: LockOverride?)
        /// 歌词引擎常驻进程当作在 / 不在,不看真的进程(`debug/engine-alive?state=present|absent|auto`,`auto` = 交还给它)。
        /// 宽限照算,不停用户的引擎就能验展示面的「歌词引擎未运行」。nil = auto。
        case engineAlive(override: Bool?)
        /// 重启歌词引擎(`debug/engine-restart`),跟设置里的「重启歌词引擎」同一条路(去抖、等新进程起来)。
        case engineRestart
        /// Discord「正在听」把桌面版当作没装 / 没开(`debug/discord-desktop?as=not-installed|not-running`):后台照常问 LaunchServices,
        /// 问之前先等 `delay-ms` 毫秒(0…`maxDiscordDesktopDelayMs`),答案换成这一档;期间不连 Discord 的套接字,不往用户的 Discord 发状态。
        /// `presence=1|0` 顺带开 / 关「在 Discord 上显示」(同设置页那个开关)。`off=1` 交还给真的(as 为 nil),带 `presence=0` 时先关开关再交还。
        case discordDesktop(as: DiscordPresence.Waiting?, delayMs: Int = 0, presence: Bool? = nil)
        /// 播放控制当作被拦下 / 没拦下,不看真的焦点(`debug/controls-withheld?state=on|off|auto`,`auto` = 交还给它)。
        /// 只管各展示面画不画灰、悬停说不说原因,真发指令照旧按真的焦点走。nil = auto。
        case controlsWithheld(override: Bool?)
        /// 当作在放的播放器把这几条指令标成了不可用(`debug/player-commands?blocked=next,previous,seek`,`blocked=none` = 一条都没有,
        /// `blocked=auto` = 交还给真实读数)。不看是哪个播放器、不等防抖;各处照着画灰,真发这几条时同样不发。nil = auto。
        case playerCommands(blocked: Set<PlayerCommand>?)
        /// 歌词引擎当作被「登录项与扩展 › 允许在后台」关掉 / 没关,不问系统(`debug/engine-background-item?state=disabled|enabled|auto`,
        /// `auto` = 交还给它)。不动用户的系统设置就能验设置播放器页的说明和按钮。nil = auto。
        case engineBackgroundItem(disabled: Bool?)
        /// 界面当作 Last.fm 拒绝了 API Key / 授权已失效,不看引擎的状态文件(`debug/lastfm-status?state=key-rejected|revoked|off`,
        /// `off` = 交还给它)。只改 App 内存里发布的那一份:不写状态文件、不熔断引擎、不弹系统通知。true = key 被拒,
        /// false = 授权失效,nil = off。`key=own|builtin` 说被拒的是哪把 key(没带 = 旧状态文件的样子,按用户自己的)。
        case lastfmStatus(keyRejected: Bool?, key: String? = nil)
        /// 侧栏身份区当作 Last.fm 待重发队列里有 `count` 首、最早一首 `minutes` 分钟前入队(`debug/lastfm-retry?count=12&minutes=45`,
        /// `off=1` = 交还引擎的队列文件)。只改 App 内存里那一份:不写队列文件、不碰引擎、不发请求。count 为 nil = off;
        /// count 1…`maxLastfmRetryDebugCount`,minutes 0…`maxLastfmRetryDebugMinutes`。
        case lastfmRetry(count: Int?, minutes: Int = 0)
        /// Last.fm 页「最近记录」列本机记录时(只读请求用不了)当作一条都没有 / 最新 `count` 行还在待重发
        /// (`debug/lastfm-local-recent?state=empty`、`?state=pending&count=2`,`state=auto` = 交还文件里的)。只改 App 内存里那一份:
        /// 不写记录文件和队列文件、不碰引擎。nil = auto;count 1…`LastfmLocalRecent.perUserLimit`。
        case lastfmLocalRecent(LastfmLocalRecent.Preview?)
        /// Last.fm 页待补交胶囊和清单当作本机有 `count` 次收听待补交(`debug/lastfm-backfill?state=pending&count=12`,`state=auto` = 交还
        /// 引擎空跑的结果,nil)。只改 App 内存里那一份:不写收听日志、不碰引擎;清单行照常按歌手、歌名查封面。count 1…`maxLastfmBackfillDebugCount`。
        case lastfmBackfill(count: Int?)
        /// Last.fm 页头待补交胶囊当作正在补交(5/12)/ 正在补交且在查匹配条目(4/9)(`debug/lastfm-backfill?state=running|lookup`,
        /// 同 `debug/listenbrainz-backfill` 那两档;`state=auto` 一并交还)。只改 App 内存,不跑引擎。
        case lastfmBackfillProgress(lookingUp: Bool)
        /// Last.fm 页头当作刚补交完 / 补交完一部分、有拒收、中途中断(`debug/lastfm-backfill?state=done|aborted`,同
        /// `debug/listenbrainz-backfill` 那两档;`state=auto` 一并交还)。只改 App 内存,不跑引擎。
        case lastfmBackfillResult(aborted: Bool)
        /// Last.fm 页头待补交胶囊的清单浮层开 / 关(`debug/lastfm-backfill?list=1|0`),同点胶囊;要 Last.fm 页开着、胶囊在。只改 App 内存。
        case lastfmBackfillList(Bool)
        /// ListenBrainz 页当作没连接 / 正在校验 / Token 无效 / 连不上 / 被引擎拒了 / 新 Token 校验通过 / 已存的 Token 判无效 / 已存的连不上 /
        /// 点了「更改 Token…」(`debug/listenbrainz-link?state=disconnected|checking|invalid|unreachable|rejected|validated|saved-invalid|saved-unreachable|change`,
        /// `off` = 交还,nil)。不写配置和钥匙串、不发校验请求、
        /// 不写引擎状态文件、不弹通知;`rejected` 只盖状态观察器内存里那份,`validated` 走一遍真的收尾(撤红标、收起输入框)。
        /// 除 `rejected` 外要 ListenBrainz 页开着(`settings/account/listenbrainz?invisible=1`)。见 `ListenBrainzLinkPreview`。
        case listenBrainzLink(ListenBrainzLinkPreview?)
        /// 账号类页面底部当作正在保存 / 保存失败(带「重试」的浮条)/ 刚保存完(`debug/account-save?state=saving|failed|saved`,`off` = 交还,nil)。
        /// 不写配置和钥匙串;要 Last.fm、ListenBrainz、推送提醒、网页推送之一开着。见 `AutosaveBarPreview`。
        case accountSave(AutosaveBarPreview?)
        /// 设置窗口底部那条保存失败提示上的两颗按钮(`debug/apply-status?do=retry|dismiss`):重试真的再存一次,关闭只收掉提示。
        case applyStatus(retry: Bool)
        /// 设置「翻译来源」里展开这一家的密钥那几行,当作处在这种状态
        /// (`debug/translation-service?service=microsoft|deepl|niutrans|google|llm&state=empty|saved|testing|ok|auth|quota|auth_quota|rate|language|unreachable|service|model|format|region|live`,
        /// `off=1` = 交还,nil)。带 `endpoint=http://127.0.0.1:<端口>` 时拿一把假密钥对那台假服务器真跑一次「测试」,只认回环地址;
        /// `state=live` 只展开这一家,密钥那行照钥匙串真画,「测试」把存着的密钥发到 `endpoint`。
        /// 不写配置和钥匙串;要「歌词 › 语言」那一页开着才看得见。见 `TranslationServicePreview`。
        case translationService(TranslationServicePreview?)
        /// 改设置里大模型那一级,写真设置和钥匙串,不动翻译开关:`debug/translation-llm?preset=openai`(或 `endpoint=<地址>`)换一家,
        /// 密钥跟着换成那个主机存的那一把;`model=` 改模型名;`key=` 给当前主机存一把(`key=` 留空 = 删掉这个主机的)。
        /// 至少带一项,未知的预设不收。验按主机分存密钥用,假密钥验完要清掉。见 `TranslationLLMDebugEdit`。
        case translationLLM(TranslationLLMDebugEdit)
        /// ListenBrainz 收听统计当作没有收听 / 刷新失败但留着旧数据 / 一次都没取到 / 被限速(`debug/listenbrainz-stats?state=
        /// empty|stale|failed|ratelimited`,`auto` = 交还并重新取一次,nil)。只改 App 内存,不发请求。见 `ListenBrainzStatsPreview`。
        case listenBrainzStats(ListenBrainzStatsPreview?)
        /// 共用展示面的数据源:盖上「统计来源」偏好(`source=auto|lastfm|listenbrainz`)、当作 Last.fm / ListenBrainz 连着或没连
        /// (`lastfm=1|0`、`listenbrainz=1|0`),`off` 交还那一项,`off=1` 全部交还。只带要改的那几项;只改 App 内存,不写偏好和配置。
        /// 每一项是原样的取值,nil = 这一项没带。
        case listeningSource(source: String?, lastfm: String?, listenBrainz: String?)
        /// 侧栏 ListenBrainz 那一行当作待重发队列里有 `count` 首、最早一首 `minutes` 分钟前入队(`debug/listenbrainz-retry?count=5&minutes=45`,
        /// `off=1` = 交还引擎的队列文件)。只改 App 内存。count 为 nil = off;范围同 `debug/lastfm-retry`。
        case listenBrainzRetry(count: Int?, minutes: Int = 0)
        /// ListenBrainz 页头待补交胶囊当作有 `count` 条待补 / 正在补交 / 正在补交且在读 ListenBrainz 上已有的收听 / 正在补交且在查匹配条目 /
        /// 刚补交完(`debug/listenbrainz-backfill?state=pending&count=12|running|reading|lookup|done|aborted`,`aborted` = 补交完一部分、有拒收、中途中断,
        /// `auto` = 交还,nil)。只改 App 内存,不跑引擎。
        case listenBrainzBackfill(ListenBrainzBackfillPreview?)
        /// 真跑一次补交(`debug/listenbrainz-backfill?action=run`),跟点「补交」走同一条路。只在 `debug/listenbrainz-server` 换上了
        /// 本机假服务器时才跑,引擎子命令也发往那里;没换就只记一行、不跑。
        case listenBrainzBackfillRun
        /// ListenBrainz 页头待补交胶囊的清单浮层开 / 关(`debug/listenbrainz-backfill?list=1|0`),开时空跑读一次清单,不发请求。
        case listenBrainzBackfillList(Bool)
        /// 待补交清单每行的删除按钮不用悬停也显示(`debug/pending-listen?reveal=1|0`),两页一起。只改 App 内存。
        case pendingListenReveal(Bool)
        /// 待补交清单第 `index` 行(0 起,按界面上的顺序)走删除按钮(`debug/pending-listen?page=lastfm|listenbrainz&delete=0`),
        /// ListenBrainz 那页要清单浮层读出了清单。跟点按钮同一条路:盖着 `debug/lastfm-backfill` / `debug/listenbrainz-backfill?state=pending`
        /// 时只从造出来的清单里拿掉,否则真写收听日志(从那一边的待补里拿掉)。
        case pendingListenDelete(page: PendingListenPage, index: Int)
        /// 收听历史自动重建的两次观测间隔、两次重建间隔改成几秒(`debug/listenbrainz-rebuild?confirm=<秒>&interval=<秒>`,
        /// `off=1` = 交还,两个都 nil)。只在 `debug/listenbrainz-server` 换上了本机假服务器时生效。
        case listenBrainzRebuildTiming(confirm: Int?, interval: Int?)
        /// 把收听历史 `[from, to]`(秒)这一段往回翻一遍、定账里缺的补上(`debug/listenbrainz-rebuild?from=<秒>&to=<秒>`),
        /// 跟补交完走同一条路。只在换上了本机假服务器时才跑。
        case listenBrainzRescan(from: Int64, to: Int64)
        /// ListenBrainz 账号当作在网站上连着 / 没连 Spotify(`debug/listenbrainz-services?spotify=1|0`,`auto` = 交还并重查,nil)。
        /// 只改 App 内存,不发请求。见 `ListenBrainzServicesPreview`。
        case listenBrainzServices(ListenBrainzServicesPreview?)
        /// ListenBrainz 网站 Last.fm 导入那一套当作某个状态(`debug/listenbrainz-web-import?state=…`,`auto` = 交还,nil):
        /// 下拉第三项、引导各步、导入进度、重复提示。只改 App 内存,不发请求、不拨真开关。见 `ListenBrainzWebImportPreview`。
        case listenBrainzWebImport(ListenBrainzWebImportPreview?)
        /// ListenBrainz 页「Last.fm 上更早的收听」那一条当作没隐藏、没导入过 / 隐藏过 / 导入过
        /// (`debug/listenbrainz-lastfm-history?state=fresh|dismissed|imported`,`auto` = 交还,nil)。只改 App 内存,不写偏好。
        /// 见 `ListenBrainzLastfmHistoryPreview`。
        case listenBrainzLastfmHistory(ListenBrainzLastfmHistoryPreview?)
        /// 当前这一首在 ListenBrainz 上当作已喜欢 / 没喜欢 / 上次写入失败(`debug/listenbrainz-love?state=loved|unloved|failed`,
        /// `auto` = 交还并重读,nil)。只改 App 内存;盖着时点喜欢只翻这份状态,不发请求。见 `ListenBrainzLovePreview`。
        case listenBrainzLove(ListenBrainzLovePreview?)
        /// ListenBrainz 页最近记录当前这页第 `index` 行(0 起)走右键「删除这条收听…」(`debug/listenbrainz-delete?index=2`,弹确认框);
        /// `confirm=1` 当作在确认框里点了「删除」,真发删除请求,只在 `listenbrainz-server` 换上本机假服务器时才认。
        case listenBrainzDelete(index: Int, confirm: Bool)
        /// ListenBrainz 收听历史当作正在导出 / 正在逐页读取(`progress` 0…1)/ 导出失败、改为逐页读取 / 被限速 / 同步失败 / 已同步 /
        /// 后台重建中(`debug/listenbrainz-history?state=exporting|paging&progress=0.4|exportfailed|ratelimited|failed|done|rebuilding`,
        /// `auto` = 交还,nil)。
        /// 只改 App 内存,不发请求。见 `ListenBrainzHistoryPreview`。
        case listenBrainzHistory(ListenBrainzHistoryPreview?)
        /// App 这一侧的 ListenBrainz 请求(统计、收听历史、喜欢)改发本机假服务器(`debug/listenbrainz-server?root=http://127.0.0.1:8765
        /// &user=<名字>&token=<令牌>`,`off=1` = 交还配置,root 为 nil)。只认本机回环地址;只改 App 内存,不写配置、不落盘缓存,引擎不受影响。
        /// 喜欢、导出这类写只在它上面验。
        case listenBrainzServer(root: String?, user: String = "", token: String = "")
        /// 收听同步的子命令改发本机假 Last.fm(`debug/lastfm-server?root=http://127.0.0.1:8766/2.0/&user=<名字>`,`off=1` = 交还,
        /// root 为 nil)。只认本机回环地址;只改 App 内存,写入用一套假凭据、不带真实的出去。见 12 章决策 160。
        case lastfmServer(root: String?, user: String = "")
        /// 两页「规则」段的收听同步那一行(`debug/listen-sync?dir=lfm2lb|lb2lfm&action=count|list|close|sync|confirm|cancel`,勾来源
        /// `action=select&source=<组键>&on=1|0`):重数、开关「查看…」浮层、当作点了「同步」、在确认框里点「同步」/「取消」。`sync`、
        /// `confirm` 只在 `debug/listenbrainz-server` 和 `debug/lastfm-server` 都换上本机假服务器时才真跑。下面的「自动同步」:
        /// `action=auto&on=1|0` 当作拨开关(往 Last.fm 打开时弹确认框),`action=auto-confirm|auto-cancel` 是确认框里的两个按钮,
        /// `action=auto-interval&secs=<秒>` 把间隔调短(不带 secs = 回到一小时,只在内存里),`action=auto-check` 马上看一次到没到点。
        /// 打开只在两个假服务器都换上时认,到点那一轮也只在都换上或都没换时跑。见 12 章决策 161。
        case listenSync(direction: ListenSyncDirection, action: ListenSyncDebugAction)
        /// ListenBrainz 页「规则」段「从文件导入」那一行(`debug/listen-import?file=<绝对路径>` 当作选了这个文件、马上预览,不弹选文件面板;
        /// `action=list|close|import|stop|reset` 开关「查看…」浮层、当作点「补交」/「停止」、回到没选文件)。`import` 只在
        /// `debug/listenbrainz-server` 换上本机假服务器时才真跑。见 12 章决策 171。
        case listenImport(ListenImportDebugAction)
        /// ListenBrainz 页最近记录翻到第几页,同在翻页条里输页码(`debug/listenbrainz-recent-page?page=3`,≥ 1,超出总页数按最后一页)。
        case listenBrainzRecentPage(page: Int)
        /// 改 features.json 里的一个开关(`debug/feature?key=listenbrainz_submit&value=false`):`key` 是文件里的键名,`value` 是那一项的
        /// JSON 值(`true`、`3`、`"x"`,`null` = 删掉这项、回默认)。跟在设置里拨开关走同一份文件,App 当场重读,引擎按改动时间热重读。
        /// 不认文件里没有的键、解不回开关表的值。
        case feature(key: String, value: String)
        /// 点一下喜欢:当前这一首(`debug/listening-love?toggle=current`,走 `ListeningLoveCoordinator`,打到统计来源那一边),或
        /// ListenBrainz 页最近记录第 `index` 行(`?toggle=row&index=0`,从 0 数)。跟点那颗心走同一条路,会真的发请求:验证时先用
        /// `debug/listenbrainz-server` 换成本机假服务器。nil = 当前这一首。
        case listeningLoveToggle(row: Int?)
        /// 写喜欢没成时那一声提示音压住 / 放开(`debug/failure-beep?mute=1|0`):本机验证走真的失败路径时不打扰用户。只改 App 的
        /// 调试偏好 `debug:muteFailureBeep`,`debug:deepLinks` 关着时不起作用。
        case failureBeep(muted: Bool)
        /// 收听统计详情页「榜单」「足迹」段停在哪一档,跟点卡头那几颗选择器写同几个界面状态键:
        /// `debug/stats-view?service=listenbrainz|lastfm&kind=artists|albums|tracks&period=7day|1month|12month|overall`
        /// `&span=month|year|overall&detail=hours|regions|none&expand=<歌手名>`,`service` 必带,其余至少带一项。`expand` 展开歌手榜里
        /// 叫这个名字的那一行(空值收起),跟点那一行一样去取这位歌手的歌;其余只写界面状态,不发请求。
        case statsView(service: String, kind: String?, period: String?, span: String?, detail: String?, expand: String? = nil)
        /// 界面当作内置 Last.fm key 用来登录被拒 / 能用,不看登录时记的结论(`debug/lastfm-builtin?state=rejected|ok|auto`,
        /// `auto` = 交还)。只改 App 内存里那一份。true = 被拒,false = 能用,nil = auto。
        case lastfmBuiltin(rejected: Bool?)
        /// 界面当作 Last.fm 只读请求全被拒(统计类功能要 Pro)/ 个人 key 被拒、改用内置的 / 都能用,不看引擎记的结论
        /// (`debug/lastfm-reads?state=rejected|fallback|ok|auto`,`auto` = 交还)。`key=builtin|own` 说全被拒时只读请求走的是哪一把,
        /// 没带按内置;`own` 即个人 key 和内置 key 都被拒。只改 App 内存里那一份:不写结论文件、不碰引擎,打卡照常。
        /// true = 被拒,false = 能用(`fallback` 为真 = 个人 key 被拒、改用内置的),nil = auto。
        case lastfmReads(rejected: Bool?, key: String? = nil, fallback: Bool = false)
        /// 统计服务当作没有 Last.fm 凭据(只连 ListenBrainz 的样子),不改配置、不断开账号、打卡照常
        /// (`debug/lastfm-credentials?state=none|auto`,`auto` = 交还)。只改 App 内存里那一份。true = 当作没有。
        case lastfmCredentials(hidden: Bool)
        /// 账号卡当作内置 Last.fm key 已开通 / 未开通 Pro,不看查到的结论、不去查(`debug/lastfm-builtin-pro?state=pro|free|auto`,
        /// `auto` = 交还)。只改 App 内存里那一份。true = 已开通,false = 未开通,nil = auto。`state=pro` 可再带
        /// `until=yyyy-MM-dd`(Pro 到期日,当作发布文件读到的)和 `checked-days-ago=N`(核对时间是 N 天前,默认 0),
        /// 不带 `until` 就用读到的那份;别的 state 带 `until` 不认。
        case lastfmBuiltinPro(pro: Bool?, until: String? = nil, checkedDaysAgo: Int = 0)
        /// 账号卡当作已连接账号(用个人 key 时)已开通 / 未开通 Pro,不看查到的结论、不去查(`debug/lastfm-own-pro?state=pro|free|auto`,
        /// `auto` = 交还)。只改 App 内存里那一份。true = 已开通,false = 未开通,nil = auto。
        case lastfmOwnPro(pro: Bool?)
        /// Last.fm 页「N 条收听状态未知」那一行(核对不了的隔离收听):`debug/lastfm-unverifiable?action=submit` 跟按「仍然补交」
        /// 一样真交(会往 Last.fm 写);`dry-run` 只问引擎会交哪几条(不写收听日志、不发请求,结果在 `debug/state` 的
        /// `stateFiles.lastfmMirror.unverifiableDryRun`);`refresh` 重读一次待补数;`preview-left` 把上一次补交结果当作途中读接口
        /// 恢复、剩下的留给自动核对(`leftToCheck`),只改界面内存、不跑引擎。
        case lastfmUnverifiable(action: String)
        /// 最近记录翻到第几页,同点翻页条(`debug/lastfm-recent-page?page=2`,≥ 1,超出总页数按最后一页)。设置页、停播页、
        /// 歌词窗口播放记录看的是同一个页码。
        case lastfmRecentPage(page: Int)
        /// 账号卡当作这次 session 用的是内置 key / 自己的 key(`debug/lastfm-key-source?state=builtin|own|auto`,`auto` = 交还)。
        /// 只换账号卡上标的那把,不改写入签名用的 key、不写 config.json。true = 内置,false = 自己的,nil = auto。
        case lastfmKeySource(builtin: Bool?)
        /// Last.fm 页当作没连接来画:「账号信息」卡换成欢迎内容、页头胶囊报未配置(`debug/lastfm-link?state=disconnected|auto`,
        /// `auto` = 交还)。只改 App 内存,不动配置和钥匙串、不断开账号,打卡照常。true = 当作没连接。
        case lastfmLink(disconnected: Bool)
        /// 打开「连接 Last.fm」向导,跟账号建议里「重新连接…」走同一条路(`debug/lastfm-wizard`,`keys=1` 打开时第一步展开成
        /// 填密钥那一档,同点「更改」):只摆出向导,不发授权请求、不改密钥和 session。向导是 Last.fm 设置页的 sheet,那一页
        /// 要先开着(`settings/account/lastfm?invisible=1`),没开着的话下次进那一页时弹。
        case lastfmWizard(editingKeys: Bool)
        /// 关掉连接向导,同点向导右上角的 ×(`debug/lastfm-wizard?off=1`)。
        case lastfmWizardClose
        /// 歌词管理里把这一条标成 / 取消纯音乐,跟详情页那颗开关走同一条路(交给引擎、改完重读):
        /// `debug/manager-instrumental?key=<写法键>&on=1|0`。验「改动之后的重读」用。
        case managerInstrumental(key: String, on: Bool)
        /// 给这一条开一次「用外部编辑器改歌词」,跟歌词管理「⋯」那一项走同一条路,只是不启动编辑器(`debug/external-edit?key=<写法键>`):
        /// 工作副本照常写好、每秒盯着,验证脚本改那个文件当作编辑器存盘。
        case externalEdit(key: String)
        /// 首启引导翻到这一步,跟翻页走同一条路(`debug/onboarding-step?step=welcome|players|browser|background|display|notch-style|done`)。
        /// 引导窗口要先开着(`onboarding?background=1`)。
        case onboardingStep(OnboardingStep)
        /// 悬浮歌词、灵动岛、菜单栏的彩虹开关,跟设置页走同一个设置(`debug/rainbow?overlay=0|1&notch=0|1&menubar=0|1`,
        /// 至少带一个)。
        case rainbow(overlay: Bool?, notch: Bool?, menuBar: Bool? = nil)
        /// 悬浮歌词、灵动岛、迷你歌词窗口的「截屏时隐藏」,跟设置页走同三个设置(`debug/capture-hide?overlay=0|1&notch=0|1&mini=0|1`,
        /// 至少带一个)。
        case captureHide(overlay: Bool?, notch: Bool?, mini: Bool?)
        /// 悬浮歌词「广告时隐藏」、灵动岛「广告时收起」、迷你歌词窗口「广告时隐藏」,跟设置页走同三个设置
        /// (`debug/ad-hide?overlay=0|1&notch=0|1&mini=0|1`,至少带一个)。
        case adHide(overlay: Bool?, notch: Bool?, mini: Bool?)
        /// 悬浮歌词「纯音乐/无歌词时隐藏」、灵动岛「纯音乐/无歌词时收起歌词行」、迷你歌词窗口「纯音乐/无歌词时隐藏」,跟设置页走同三个设置
        /// (`debug/no-lyrics-hide?overlay=0|1&notch=0|1&mini=0|1`,至少带一个)。
        case noLyricsHide(overlay: Bool?, notch: Bool?, mini: Bool?)
        /// 悬浮歌词、灵动岛、迷你歌词窗口的「全屏时隐藏」,跟设置页走同三个设置
        /// (`debug/fullscreen-hide?overlay=0|1&notch=0|1&mini=0|1`,至少带一个)。
        case fullScreenHide(overlay: Bool?, notch: Bool?, mini: Bool?)
        /// 已下好待装的更新(15 章决策 137),一条链接做一件事,见 `UpdateAutoInstallDebug`。
        case updateAutoInstall(UpdateAutoInstallDebug)
        /// 更新源(`debug/update-source`),一条链接做一件事,见 `UpdateSourceDebug`。
        case updateSource(UpdateSourceDebug)
        /// 「软件更新」页的发版说明卡(`debug/update-notes`),见 `UpdateNotesDebug`。
        case updateNotes(UpdateNotesDebug)
        /// 悬浮歌词、菜单栏的「无歌词时显示歌名」,跟设置页走同两个设置(`debug/no-lyrics-title?overlay=0|1&menubar=0|1`,
        /// 至少带一个)。
        case noLyricsTitle(overlay: Bool?, menuBar: Bool?)
        /// 菜单栏左键面板的布局,跟面板里「编辑」改的同一个设置(`debug/panel-layout?json=<MenuBarPanelLayout.encoded()>`,
        /// 不带 json 恢复默认)。
        case panelLayout(json: String?)
        /// 菜单栏面板点到外面、切 App、切桌面空间时不自动收起(`debug/panel-pin?on=1`,`on=0` 恢复),不落盘:
        /// 验证脚本得先把窗口提到前台才能拖动,一提前台面板就被当成点到外面收掉了。
        case panelPin(on: Bool)
        /// 菜单栏面板的画法,下次打开面板时生效、不落盘:`unavailable` 当作每个钮块格子都用不了、编辑时底栏每项都用不了、
        /// 「可添加」里底栏已满(只改画法,不改判定);`appearance` 让面板按深色 / 浅色画(`auto` 跟随系统),不切系统外观。
        /// `debug/panel-look?unavailable=1&appearance=dark`,至少带一项。验「用不了的调淡」用。
        case panelLook(unavailable: Bool?, appearance: String?)
        /// 菜单栏面板顶部「点个 star」那一行(`debug/star-prompt?state=due`):当作条件都满足、没处理过,下次打开面板就有;
        /// `state=with-update` 另外当作「已更新到 X」也该出(那一次只该有它)。只改 App 内存,盖着时点它、关它都不写记录;
        /// `state=auto` 交还(nil)。
        case starPrompt(StarPromptState?)
        /// 自动匹配的进度(`debug/fill-sweep?state=paused|running|finished`):设置「歌词库」和歌词管理按这个状态画,数是编的。
        /// 只改 App 内存;`state=auto` 交还(nil)。盖着时别点「停止」「开始」,那会真的写请求给引擎。
        case fillSweep(FillSweepState?)
        /// App 打开外部链接、文件夹(走 `ExternalOpener` 的都算)时只记下地址、不弹浏览器(`debug/hold-opens?on=1`,`on=0` 恢复),
        /// 记下的在 `state` 的 `heldOpens` 里,打开时清空;不落盘。验点了打开的是哪个地址时用,不在用户面前开浏览器。
        case holdOpens(on: Bool)
        /// 在菜单栏面板里从 (x1, y1) 按下、拖到 (x2, y2) 松开(面板窗口内的点坐标,左上角为原点),事件直接送进面板窗口,
        /// 跟手拖走同一条路:`debug/panel-drag?from=205,436&to=350,436`。验证脚本合成的系统鼠标事件进不了这扇面板。
        /// `via=x,y;x,y` 按住不放先依次拖过这几个点再到 `to`(验一次拖动里来回调);`in=gallery` 按在编辑时旁边那块
        /// 「可添加」面板上,坐标按那扇窗算。
        case panelDrag(from: CGPoint, to: CGPoint, via: [CGPoint] = [], inGallery: Bool = false)
        /// 在菜单栏面板里 (x, y) 处点一下(按下、30 毫秒后松开,坐标同 `panelDrag`):`debug/panel-click?at=60,208`。
        /// 格子的点按 / 长按按按住多久分,`panelDrag` 按住约 0.4 秒,会被认成长按。`in=gallery` 同 `panelDrag`。
        case panelClick(at: CGPoint, inGallery: Bool = false)
        /// 在名为 `window` 的窗口里 (x, y) 处点一下(窗口内的点坐标,左上角为原点;窗口名同 `snapshot`):
        /// `debug/window-click?window=lyrics-window&at=210,640`。按下、30 毫秒后松开,经窗口的事件分发(跟真实点按同一条路),
        /// 不把窗口提到前面、不激活 App。
        case windowClick(window: String, at: CGPoint)
        /// 往名为 `window` 的窗口送一次按键(窗口名同 `snapshot`):`debug/window-key?window=lyrics-search&key=down`,
        /// `cmd=1` 按住 ⌘(`key=r&cmd=1` 是 ⌘R)。`key` 认 `windowKeyNames` 和单个小写字母 a–z。按下、30 毫秒后松开,
        /// 经窗口的事件分发(跟真实按键同一条路),不把窗口提到前面、不激活 App。
        case windowKey(window: String, key: String, command: Bool)
        /// 在菜单栏面板 (x, y) 处滚动(坐标同 `panelDrag`),事件送进面板窗口、跟真实滚动同一条路:`debug/panel-scroll?at=60,208&dy=1`
        /// 是鼠标滚轮往上一格;`steps=N` 连滚 N 格;`kind=trackpad` 换成触控板两指滑(began、N 次各 `dy` pt、ended)。
        /// `dy` 为正 = 手指往上(调大)。
        case panelScroll(at: CGPoint, dy: Double, trackpad: Bool = false, steps: Int = 1)
        /// 主线程原地睡这么多毫秒(`debug/stall?ms=`,1…`maxStallMs`):造出「别的窗口把主线程占住」那一下,验动画扛不扛得住。
        case stall(ms: Int)
        /// 灵动岛摆一次报喜,跟设置页「收听里程碑」旁那颗「试用」走同一条路(`debug/milestone-preview`)。
        case milestonePreview
        /// 灵动岛「暂停时收起」「暂停时隐藏」「进度线」「所有屏幕」「显示歌词」「悬浮淡化」「按音量键时提示」「音浪跟随音乐跳动」,
        /// 跟设置页那几项走同一个设置:
        /// `debug/notch-behavior?collapse-when-paused=1&hide-when-not-playing=0&progress-line=off|bottom|ears&all-screens=1&show-lyrics=1&lyric-row-fade=1&volume-key-banner=0&real-audio=1`,
        /// 至少带一个。`real-audio=1` 跟设置页打开开关一样会去要「仅系统录音」授权。「收起时显示歌词」三档用
        /// `lyrics=belowRow|topRow|hidden`(`NotchLyricsPlacement` 的 rawValue;`show-lyrics` 只管开关)。
        /// `ignore-notch=1` 当作没有刘海、按无刘海屏的几何摆(不落盘,App 重启复原),刘海屏的开发机靠它验顶行歌词。
        /// `left-ear=` / `right-ear=` 改左右耳显示什么(`NotchEarModule` 的 rawValue,认不认得由 App 判),`width=` / `expanded-width=`
        /// 改稳态宽 / 展开宽(跟编辑台调整条同一条落盘路径,归一到「展开 ≥ 稳态」),都落盘。`ear-lyrics-align=inner|outer` 改
        /// 「耳朵里对齐」(`NotchEarLyricsAlignment`),落盘。`lyrics-at=lyricRow|ears|topRow|hidden` 改「歌词放在」四档
        /// (`NotchLyricsLocation`,跟设置页那一行同一个 setter:选 ears 记住两耳再都设成「歌词」,选回别的档换回去),落盘。
        /// `equalizer=0|1` 开关音浪、`equalizer-ear=left|right` 改音浪贴哪只耳朵(`NotchEqualizerEar` 的 rawValue,认不认得由 App 判),落盘。
        /// `lyrics-align=automatic|leading|center|trailing` 改「对齐方式」(`LyricsRestingAlignment` 的 rawValue,认不认得由 App 判),落盘。
        /// `quick-actions=0|1` 开关「展开时」的「快捷操作」(跟设置页那个开关同一个设置),落盘。
        case notchBehavior(collapseWhenPaused: Bool?, hideWhenNotPlaying: Bool?, progressLine: NotchProgressLineChoice? = nil,
                           allScreens: Bool? = nil, showLyrics: Bool? = nil, lyricRowFade: Bool? = nil,
                           volumeKeyBanner: Bool? = nil, equalizerFollowsAudio: Bool? = nil,
                           lyricsPlacement: NotchLyricsPlacement? = nil, ignoreNotch: Bool? = nil,
                           leftEar: String? = nil, rightEar: String? = nil, width: Double? = nil, expandedWidth: Double? = nil,
                           earLyricsAlignment: NotchEarLyricsAlignment? = nil, lyricsLocation: NotchLyricsLocation? = nil,
                           showsEqualizer: Bool? = nil, equalizerEar: String? = nil, lyricsAlignment: String? = nil,
                           quickActions: Bool? = nil)
        /// 灵动岛「风格」里的「背景」「展开背景」,跟设置页走同两个设置:`debug/notch-style?style=coverArt&expanded=solidBlack|same`
        /// (值是 `NotchCardStyle` 的 rawValue,`same` = 展开背景「同上」),至少带一个。认不认得这个值由 App 判。
        case notchStyle(style: String?, expanded: String?)
        /// 灵动岛展开卡快捷操作的格子,跟「展开时」浮层的编辑区走同一个设置:`debug/notch-quick-actions?layout=close,,settings|favorite`
        /// (`|` 分两行,每行逗号分隔、从**最右一格**数起,空着写空串;值是 `NotchQuickAction` 的 rawValue;`default` = 恢复默认)。
        case notchQuickActions(layout: String)
        /// 灵动岛展开卡头部的封面、歌名、歌手、专辑四项,跟「展开时」浮层走同四个设置:
        /// `debug/notch-header?artwork=1&title=1&artist=0&album=0`,至少带一个,落盘。
        case notchHeader(artwork: Bool?, title: Bool?, artist: Bool?, album: Bool?)
        /// 灵动岛空闲卡片当作从没放过歌(`never`)/ 上次那首挑不出歌词句(`no-quote`),`auto` 和 `debug/restore` 交还:
        /// `debug/notch-idle-last?state=never|no-quote|auto`。只在内存里,不碰记着的上次那首。菜单栏面板的空闲卡片读同一份,一起变。
        case notchIdleLast(state: String)
        /// 灵动岛展开卡快捷操作就地编辑,跟长按 / 右键、点 ×、「+」里点一颗、拖动走同一个入口:`debug/notch-quick-edit?enter=1`、`exit=1`、
        /// `remove=<格>`、`add=<键>[&slot=<格>]`(没给格子放进第一个空格)、`move=<格>&to=<格>`、`add-panel=1|0`(开 / 关「+」列表)、
        /// `drag-preview=1|0`(拖动中的样子:看得见的空格全画,同真拖动一样停掉离开倒数),一次只认一个。格写 `<格号>`(第一行)或 `<行>:<格号>`,格号从最右一格 0 数起;键是 `NotchQuickAction` 的 rawValue。
        case notchQuickEdit(NotchQuickEdit.Command)
        /// 灵动岛展开卡顶行音浪点开的声音面板,跟点音浪、点面板里一台设备走同一个入口:`debug/notch-sound-panel?open=1`、`close=1`、
        /// `select=<序号>`(按面板列表顺序从 0 数,点那一台切默认输出),一次只认一个。面板没开着时 `select` 不做,同真点击。
        case notchSoundPanel(NotchSoundPanel.Command)
        /// 按一下灵动岛快捷操作「显示 / 隐藏歌词」,跟那颗键同一条路(`debug/notch-toggle-lyrics`):不是「不显示」就记住此刻那一档
        /// 切到「不显示」,再按回到记住的那一档。落盘。
        case notchToggleLyrics
        /// 设置页灵动岛编辑台从工具栏打开一个浮层,跟点那颗按钮同一条路:`debug/notch-popover?open=preset|style|leftEar|rightEar|lyricRow|font|expanded|behavior`,
        /// `off=1` 收起(`open` 为 nil)。认不认得浮层名由 App 判,认不出的当收起。
        case notchPopover(open: String?)
        /// 灵动岛预设,跟「预设」浮层里点卡片同一条路:`debug/notch-preset?apply=<预设 id>`(内置 `builtin-…` 或我的预设的 id)、
        /// `save=<名字>` 把当前设置存为我的预设、`delete=<id>` 删一套我的预设、`restore=1` 套回「之前的自定义」,只认一个。落盘。
        case notchPreset(apply: String?, save: String?, delete: String?, restore: Bool)
        /// 编辑台预览画成某一套,同指针停在「预设」浮层那张卡上(不等那一下延迟):`debug/notch-preset?hover=<预设 id>`,
        /// `hover=restore` = 「之前的自定义」那张,`hover=off` 回到当前设置。不写任何设置,跟其它动作不能一起带。
        case notchPresetHover(target: String?)
        /// 当作指针进 / 出「预设」浮层的某张卡,跟卡片 `onHover` 同一个入口、同一套时机(进卡等 0.2 秒、离开立刻恢复、0.5 秒内挨张直接切):
        /// `debug/notch-preset?pointer-enter=<预设 id>` / `pointer-exit=<预设 id>`(`restore` = 「之前的自定义」那张)。不写任何设置,只认一个、不跟其它动作一起带。
        case notchPresetPointer(target: String, inside: Bool)
        /// 设置「语言」页的 Bergamot 翻译模型,一次一个动作:`debug/translation-models?expand=1|0` 展开 / 收起 Bergamot 那一行下面的模型段(`&all=1|0` 连同
        /// 「更多语言」),`download=<语言>` / `cancel=<语言>` / `remove=<语言>` 当作点那一格(删除不再问),语言是歌词的语言代码(`ja`、`zh-Hans`)。
        case translationModels(TranslationModelsDebugAction)
        /// 设置页灵动岛预览摆成哪一态,不用指针悬停:`debug/notch-preview?state=expanded|collapsed|auto`(`auto` = 交还给指针)。
        case notchPreview(state: String)
        /// 灵动岛「多行歌词」开关、行数和「副行」,跟设置页走同三个设置:
        /// `debug/notch-lyric-list?on=1&lines=3|5|7&secondary=off|nextLine|translation|romanization`,至少带一个。
        /// 行数按设置的几档夹取;副行值是 `LyricSecondaryLine` 的 rawValue,认不出的不认。
        case notchLyricList(on: Bool?, lines: Int?, secondary: LyricSecondaryLine?)
        /// 实验室「自动写入歌曲文件」和它的子开关「覆盖其他软件写入的歌词」,跟实验室页走同两个设置:
        /// `debug/labs-writeback?auto=0|1&overwrite=0|1`,至少带一个。
        case labsWriteback(auto: Bool?, overwrite: Bool?)
        /// `debug/lyric-plugins?enabled=0|1`:不做事。自定义歌词来源没有总开关(来源各自的开关就是全部):这一条照样
        /// 解析(带着它的脚本不会落到「无法识别的链接」),执行时不改任何设置,只记一行此刻有没有开着的来源。
        case lyricPlugins(enabled: Bool)
        /// 自定义歌词来源页读的状态文件换成给定的那份、引擎在不在换成给定值,造各行状态和整条提示:
        /// `debug/lyric-plugins-status?file=<状态文件路径>&engine=0|1`,至少带一个;`?off=1` 交还给真实状态。
        case lyricPluginsStatus(file: String?, engineRunning: Bool?, off: Bool)
        /// 打开添加面板并直接用给定的脚本文件,不弹系统的文件选择框:`debug/lyric-plugin-add?file=<.js 路径>`;
        /// 带 `result=<JSON 路径>` 时用那份 plugin-validate 输出,不调引擎;带 `folder=<文件夹的绝对路径>` 时面板的「文件夹」
        /// 一行已经选好这个文件夹,不弹系统的文件夹选择框。
        case lyricPluginAdd(file: String, result: String?, folder: String? = nil)
        /// 对一个装着的来源开检查更新的面板,跟来源行菜单里「检查更新」走同一条路:`debug/lyric-plugin-check-update?id=<插件 id>`;
        /// 带 `file=<.js 路径>` 时拿这个本机文件当取到的新内容、不联网。不认地址参数,没有不经面板确认就替换的写法。
        case lyricPluginCheckUpdate(id: String, file: String?)
        /// 给某个来源备好一份 plugin-test 输出并打开它的详情面板,测试结果就地展开:
        /// `debug/lyric-plugin-test?id=<插件 id>&result=<JSON 路径>`。
        case lyricPluginTest(id: String, result: String)
        /// 打开某个来源的删除确认:`debug/lyric-plugin-delete?id=<插件 id>`;带 `count=N` 时勾选框里的首数用 N,不问引擎。
        case lyricPluginDelete(id: String, count: Int?)
        /// 不弹确认,直接删掉一个装着的来源:`debug/lyric-plugin-remove?id=<插件 id>&purge=0|1`;
        /// `purge` 是确认框里「同时清除该来源获取的歌词」那个勾选,必带。
        case lyricPluginRemove(id: String, purge: Bool)
        /// 某个装着的来源自己的开关,跟来源行右边那个开关走同一个设置:`debug/lyric-plugin-switch?id=<插件 id>&on=0|1`。
        case lyricPluginSwitch(id: String, on: Bool)
        /// 某个装着的来源的「独立来源」开关,跟详情面板里那个开关走同一个设置:`debug/lyric-plugin-independent?id=<插件 id>&on=0|1`。
        case lyricPluginIndependent(id: String, on: Bool)
        /// 自定义歌词来源页的「自动检查更新」开关,跟页面上那个开关走同一个设置:`debug/lyric-plugin-auto-update?on=0|1`。
        case lyricPluginAutoUpdate(on: Bool)
        /// 让一个装着的来源现在走一遍自动检查:`debug/lyric-plugin-auto-check?id=<插件 id>`。「自动检查更新」、它自己的开关和
        /// 一天一次的闸照样要过,只是不等启动延迟、不管错开;带 `file=<.js 路径>` 时拿这个本机文件当取到的新内容、不联网。
        /// 不认地址参数;查到的结论只记下来,不开面板、不替换脚本。
        case lyricPluginAutoCheck(id: String, file: String?)
        /// 把一个装着的来源上一次动手查更新的时刻拨到 N 秒之前(造「已过一天」的状态):
        /// `debug/lyric-plugin-update-age?id=<插件 id>&seconds=<N>`,N 不小于 0。
        case lyricPluginUpdateAge(id: String, seconds: Int)
        /// 下载脚本时另外许 127.0.0.1 上不加密的地址,真机验证连本机假服务器用:`debug/lyric-plugin-loopback?on=0|1`。
        /// 只在进程里生效,App 重启就没了;不带任何地址。
        case lyricPluginLoopback(on: Bool)
        /// 自动检查更新时两个来源之间的间隔临时调成 N 秒(平时 5 分钟),真机上看几个来源轮流被查用:
        /// `debug/lyric-plugin-update-spacing?seconds=<N>`,N 在 5~3600;`?off=1` 交还。带着它时不等启动延迟。
        /// 只在进程里生效,App 重启就没了。
        case lyricPluginUpdateSpacing(seconds: Int?)
        /// 填某个装着的来源的一个设置项,跟详情面板「设置」卡里的「保存」走同一条路:
        /// `debug/lyric-plugin-setting?id=<插件 id>&name=<设置项名字>&value=<内容>`;`clear=1` 代替 `value` 是清掉这一项。
        /// 凭据项的内容照样进钥匙串。
        case lyricPluginSetting(id: String, name: String, value: String?)
        /// 给某个装着的来源选文件夹,跟详情面板「文件夹」卡里选完走同一条路,不弹系统的文件夹选择框:
        /// `debug/lyric-plugin-folder?id=<插件 id>&path=<文件夹的绝对路径>`;`clear=1` 代替 `path` 是清掉。
        case lyricPluginFolder(id: String, path: String?)
        /// 「歌词 › 来源」卡的匹配算法和「顺序优先」列表,跟卡上的分段和拖动走同两个设置:
        /// `debug/lyrics-source-order?mode=smart|priority&move=<顺序表里的名字>&to=<第几位,1 起>`。`mode` 和 `move` + `to`
        /// 至少带一样;`move` 是落盘的名字(歌词源名、`player_local`、`plugin:<插件 id>`),挪的是列表里显示着的那一行。
        case lyricsSourceOrder(mode: String?, move: String?, to: Int?)
        /// 悬浮歌词的宽度(pt,按设置的区间夹取、量化)、「换句动画」、下一句字号占主句的比例(按设置的区间夹取)、长句处理、下一句排法、
        /// 「下一句」显不显示,以及「排版」里读音 / 译文 / 下一句三项间距(pt,可以是负的,按各自的范围夹取),跟设置页走同九个设置:
        /// `debug/overlay-layout?width=1270&line-change=0|1&next-line=0.7&overflow=wrap|scroll&next-arrangement=below|alternate&show-next=0|1`
        /// `&romanization-gap=-4&translation-gap=-8&next-gap=-8`,至少带一个。`show-next` 和三项间距由 `debug/restore` 还原。
        case overlayLayout(width: Double?, lineChange: Bool?, nextLine: Double? = nil, overflow: OverlayLineOverflow? = nil,
                           nextArrangement: OverlayNextLineArrangement? = nil, showNext: Bool? = nil,
                           romanizationGap: Double? = nil, translationGap: Double? = nil, nextGap: Double? = nil)
        /// 悬浮歌词「文字不透明度」(按设置的区间夹取)、「文字颜色」从哪来、「文字描边」开关和「描边粗细」,跟设置页「颜色」走同几个设置:
        /// `debug/overlay-text?opacity=0.4&color=cover|custom|rainbow&stroke=0|1&stroke-width=thin|standard|thick`,至少带一个。
        case overlayText(opacity: Double?, color: String?, stroke: Bool? = nil, strokeWidth: OverlayTextStrokeWidth? = nil)
        /// 悬浮歌词的播放控制排,不动真鼠标截图用:
        /// `debug/overlay-controls?show=0|1&hover=<按钮>&adjust=0|1&favorite=on|off|auto&notice=1&follow=0|1&theme=<内置主题>`
        /// `&backdrop=light|dark|off`,至少带一个。
        /// `show` 当作指针停在歌词上(120 秒后自己收起,这期间不认真鼠标),`hover` 指针停在哪颗(`OverlayControlID`,自带 show=1);
        /// `adjust` 开关「调整宽度」;`favorite` 那颗心当作喜欢 / 没喜欢 / 交还,只改画面;`notice` 弹一次「位置已固定」;
        /// `backdrop` 把窗口压到墙纸后面、底色换成纯白 / 纯黑(先发它再开悬浮歌词,用户屏幕上不会闪出来),`off` 交还;
        /// `follow`、`theme`(`builtin-` 后面那截)写真设置:「播放控制跟随主题」和配色。都由 `debug/restore` 还原。
        case overlayControls(OverlayControlsDebug)
        /// 悬浮歌词的悬停:`debug/overlay-hover?at=<OverlayHoverSpot>&keep=1&fade=0|1&opacity=0.15&trigger=lyricsAndControls|controlsOnly`,
        /// `at`、`fade`、`opacity`、`trigger` 至少带一个。`at` 当作指针停在那一点(120 秒后自己收起,这期间不认真鼠标,点击照常穿透),按真鼠标同一条路判定,
        /// 结果读 `debug/state` 的 `overlay`;`off` 交还;`keep=1` 当作从上一个点直接移过来、不先清悬停态。
        /// `fade`、`opacity`(0 有效,按设置的区间夹取)、`trigger`(「播放控制触发区域」)写真设置。
        /// 都由 `debug/restore` 还原。
        case overlayHover(at: OverlayHoverSpot?, fade: Bool? = nil, opacity: Double? = nil, keep: Bool = false,
                          trigger: OverlayHoverControlsTrigger? = nil)
        /// 悬浮歌词的窗口由程序挪走、指针不动:`debug/overlay-place?mode=free|topCenter|bottomCenter&screen=next`,至少带一个。
        /// `mode` 写真设置「位置」;`screen=next` 搬到另一块屏,走「跟随当前窗口」那条路,只有一块屏时不动。都由 `debug/restore` 还原。
        case overlayPlace(mode: OverlayPlacementMode?, nextScreen: Bool = false)
        /// 悬浮歌词当作正被拖着:`debug/overlay-drag?state=begin|move|drop&dx=0&dy=-40&pointer=0|1`。先用 `debug/overlay-hover?at=`
        /// 放好指针,「自由」位置、没锁定时才拖得起来。`dx`、`dy`(点,y 朝上)是这一步把窗口挪多少,指针缺省跟着走,
        /// `pointer=0` 只挪窗口;`drop` 走真拖动松手的那段收尾。不动真鼠标。
        case overlayDrag(OverlayDragStep, dx: Double = 0, dy: Double = 0, movesPointer: Bool = true)
        /// 把标题为 `title` 的那扇 App 窗口挪到 (x, y):全局坐标、左上角原点(同 `check-windows.swift` 打印的),不激活。
        /// `debug/move-window?title=搜索歌词…&x=-200&y=-1200`:把预览会停表的窗口挪到没被盖住的屏上再录帧。
        /// 带 `w`、`h`(点,都要大于 0,可只带一个)时连大小一起改,不低于窗口的最小尺寸:验窄窗 / 宽窗排版用。
        case moveWindow(title: String, x: Double, y: Double, width: Double? = nil, height: Double? = nil)
        /// 只把标题为 `title` 的那扇 App 窗口(连同它的面板和子窗口)换成深色 / 浅色,`system` 交还给 App 的外观设置:
        /// `debug/window-appearance?title=设置&mode=dark|light|system`。截深色、浅色界面用,不改外观设置、不碰别的窗口。
        case windowAppearance(title: String, mode: String)
        /// 把标题为 `title` 的那扇 App 窗口里最大的那块竖向滚动区滚到 `to`(0 = 顶,1 = 底,中间按比例):
        /// `debug/window-scroll?title=设置&to=1`。不激活、不发滚轮事件,压在墙纸后面的隐身窗口照样滚;截首屏之下的内容用。
        case windowScroll(title: String, to: Double)
        /// 当作指针停在灵动岛卡片的这一点上(卡片局部坐标,原点左上角),走真指针那一条判区域:落在只显示的那一截就穿透、挖洞
        /// (`debug/notch-pass-through?x=200&y=50`)。不动真鼠标验穿透和洞的位置。
        case notchPassThrough(x: Double, y: Double)
        /// 一直当作指针停在灵动岛卡片的这一点上(卡片局部坐标),不只这一次穿透,直到下面那条交还(`debug/notch-pointer?x=200&y=20`)。
        /// 不动真鼠标验穿透过之后的点击收放(05 章决策 126)。
        case notchPointer(x: Double, y: Double)
        /// 往灵动岛窗口送一下左键点按,落在卡片的这一点上(卡片局部坐标):`debug/notch-tap?x=20&y=20`。在进程内走窗口自己的
        /// 命中和手势,指针不动、卡片不算被悬停,跟手指点一下是同一条路;落在按钮、歌词行、进度条上就由它们接走。这一点的点按
        /// 此刻不归灵动岛窗口(穿透着、透明处)就不送,日志写落到了哪扇窗。
        case notchTap(x: Double, y: Double)
        /// 当作这块屏顶边中间是一颗这么大的摄像头孔(pt)、菜单栏这么高,灵动岛按岛屏摆,「菜单栏正中」的歌词也按它让位;`screen` 是屏幕身份串,不带就每块屏都算。
        /// 只在内存里,`off=1` 或重启复原:`debug/notch-island?width=59&height=40&menubar=45`。孔的大小不像岛屏时照刘海屏摆。
        /// 卡片画成悬空圆角岛;带 `float=0` 看从顶边垂下来的样子(`NotchIsland.floatsCard` 为假时的画法)。
        /// 带 `drop=<点数>` 把整扇窗口往下挪这么多,当作那里是屏幕顶边:有真刘海的机器上挪到菜单栏下面才看得全。
        case notchIsland(NotchIslandSimulation?)
        /// 灵动岛真窗口临时换一套布局,只改内存、不写设置:`debug/notch-look?show=<预设 id>`,套出来的样子跟从存着的设置点那张预设卡
        /// 一样;`show=saved` 照存着的设置重读一遍,`debug/restore`、重启同样回去。可带 `lyrics=belowRow|topRow|hidden`(歌词放在哪)、
        /// `width=<平时宽度>`。预设里没有的灵动岛设置照存着的画。
        case notchLook(show: String, lyrics: NotchLyricsPlacement?, width: Double?)
        /// 结束上面两条指针模拟,交还真指针(`debug/notch-pass-through?off=1`)。
        case notchPassThroughOff
        /// 灵动岛主实例当作被挡住 / 露出来(锁屏、屏保、熄屏那样),不看遮挡状态(`debug/notch-occlusion?state=hidden|visible|auto`,
        /// `auto` = 交还给它)。不锁用户的屏幕就能验看不见、又看得见那一来一回。nil = auto。
        case notchOcclusion(visible: Bool?)
        /// 当场按切过桌面查一次「所有桌面」常驻窗口在不在当前桌面(`debug/space-recover[?force=1]`):灵动岛主实例不在就换一扇窗口,
        /// 悬浮歌词、迷你窗不在就重设一遍再摆到前面。`force=1` 当作都不在,不切桌面也能走一遍恢复那条路(05 章决策 188)。
        case spaceRecover(force: Bool)
        /// 模拟指针在灵动岛上沿一串点走,喂给卡片自己的悬停处理(进出、过刘海展开、横扫收回),每 `step` 秒一个点,
        /// 走完停在最后一点直到 `debug/notch-hover?off=1`:`debug/notch-hover?path=-150,10;-40,10;40,10;220,10&step=0.03`。
        /// 每点相对卡片顶边中点(`x` 往右为正、`y` 往下为正),按卡片此刻的宽换成卡片局部坐标,卡片展开变宽时指针在屏上不动。
        case notchHover(path: [CGPoint], stepSecs: Double)
        /// 结束上面那条模拟,当作指针离开卡片(`debug/notch-hover?off=1`)。
        case notchHoverOff
        /// 当作指针停在灵动岛快捷操作的这颗键上、弹它的悬停说明(`debug/notch-hint?key=gearshape.fill`,`key` 同
        /// `quickActionButton` 认键用的名字;就地编辑时是 `quickEdit.<格>`,「+」是 `quickEdit.add`);不带 `key` = 收起。
        case notchHint(key: String?)
        /// 把设置页「逐字歌词格式」那一行摆到换格式的某一步,不真换、不碰歌词文件:
        /// `debug/word-format-switch?state=backup|waiting|converting|finished|queued|idle&format=qrc&done=3214&total=17564`
        /// (`format` 是 `LyricsWordFormat` 的 rawValue,缺省 = 当前主格式;`done` / `total` 只在 converting / finished 时用;
        /// `remove=yrc,qrc` 摆成「删除副本…」那一趟,文案说删除哪几种)。`state=poll` 不摆,当作刚请求了换成 `format`、
        /// 照常开始读引擎的状态文件(不写 features.json,引擎不会真换),验监视器轮询用。
        case wordFormatSwitch(state: String, format: String?, done: Int?, total: Int?, removing: [String] = [])
        /// 把这几个文件交给「搜索歌词…」窗口导入,跟点「导入文件…」选完文件走同一条路(`debug/import-lyrics?path=<绝对路径>&path=…`)。
        /// 不带 `path` 时列表为空,窗口弹选文件框,同歌词管理「⋯」里的「导入歌词文件…」。
        /// 不开窗:窗口没开着时请求留 60 秒,开窗时取走(先 `lyrics-search?background=1`)。
        case importLyrics(paths: [String])
        /// 歌词管理弹「导入歌词文件夹」预览面板,读这个文件夹(`debug/import-lyrics-folder?path=<绝对路径>`)。歌词管理窗口要开着
        /// (先 `lyrics-manager?background=1`)。
        case importLyricsFolder(path: String)
        /// 歌词管理弹「导入库」面板(`debug/import-library`),歌词管理窗口要开着。
        case importLibrary
        /// 歌词管理弹「解析决策」面板,跟详情页「解析决策」那颗键同一条路(`debug/manager-decision[?key=<写法键>]`,没带 key 是
        /// 详情页正显示的那一条)。歌词管理要开着(先 `lyrics-manager?background=1`)。
        case managerDecision(key: String?)
        /// 按这条写法键开「搜索歌词…」窗口,跟歌词管理「搜索候选歌词」同一条路(`debug/lyrics-search?key=<写法键>`,可带
        /// `background=1`)。歌名、时长取歌词管理的列表,歌词管理要开着(先 `lyrics-manager?background=1`);列表还没读完时等它读完再开。
        case lyricsSearch(key: String)
        /// 「搜索歌词…」的搜索结果里拿掉这几个源给的候选,当作它们这一轮没回(`debug/lyrics-search-mute?source=qq&source=lrclib`);
        /// `stored=0` 再当作缓存里存着的那一版读不到(「当前使用」不摆它)。一直到 `debug/lyrics-search-mute?off=1`
        /// (`sources` 为空、`hidesStored` 为 false)。只改面板收到的结果和读到的那一版,不动引擎、不写设置。
        case lyricsSearchMute(sources: [String], hidesStored: Bool)
        /// 「搜索歌词…」收到的候选不到 `count` 条时拿已有的几条做变体补满(`debug/lyrics-search-pad?count=30`,
        /// 不超过 `LyricsSearchDebugPadding.maxCount`);`row-diff=0` 再关掉候选行上跟当前使用的对照,量对照组。
        /// 一直到 `debug/lyrics-search-pad?off=1`(`count` 为 0、`rowDiff` 为 true)或 `debug/restore`。见 11 章决策 193。
        case lyricsSearchPad(count: Int, rowDiff: Bool)
        /// 歌词管理详情页的「写入歌曲文件」(`debug/lyrics-writeback?step=open|confirm|cancel`):`open` 同点「⋯ → 写入歌曲文件…」
        /// (查文件、弹确认框),`confirm` / `cancel` 同点确认框的写入 / 取消。歌词管理要开着、正显示正在放的那首。
        case lyricsWriteback(step: String)
        /// 设监视文件夹(`debug/import-watch?path=<绝对路径>`),`debug/import-watch?off=1` 停止监视。
        case importWatch(path: String?)
        /// 导入一份 .ttf / .otf,跟字体选单「导入字体…」选完文件走同一条路,不弹选文件框(`debug/font-import?path=<绝对路径>`)。
        /// 三条字体深链和 `state` 的 `fonts` 节见 04 章决策 108。
        case fontImport(path: String)
        /// 删掉这一族导入字体,跟字体选单「已导入」那一行的删除键走同一条路(`debug/font-remove?family=<族名>`):
        /// 仍指向它的字体设置等重读的族名单确认它没了才退回系统字体。不是导入字体的族名只记日志。
        case fontRemove(family: String)
        /// 一处的字体设成这个族名,跟字体选单选中一行写同一个设置
        /// (`debug/font-family?surface=<fontFamilySurfaces 之一>&family=<族名>`,`family` 空或不带 = 系统字体)。
        case fontFamily(surface: String, family: String)
    }

    /// `debug/font-family` 认的几处字体设置:悬浮歌词、灵动岛、菜单栏、歌词窗口完整尺寸、迷你尺寸。App 侧 `DebugDeepLinks.setFontFamily` 逐个对应,两处同步改。
    public static let fontFamilySurfaces = ["overlay", "notch", "menubar", "window", "mini"]

    /// `debug/window-key` 除单个小写字母外认的键名。
    public static let windowKeyNames = ["up", "down", "left", "right", "return", "escape", "tab", "space"]

    /// `debug/window-key` 的 `key` 认不认:`windowKeyNames` 里的,或者单个 a–z。
    public static func isWindowKey(_ key: String) -> Bool {
        if windowKeyNames.contains(key) { return true }
        guard key.count == 1, let c = key.unicodeScalars.first else { return false }
        return ("a"..."z").contains(c)
    }

    /// `debug/stall` 的上限(毫秒)。再长就是把 App 卡死了。
    public static let maxStallMs = 2_000
    /// `debug/wallpaper-luma` 的 `delay-ms` 上限。
    public static let maxWallpaperLumaDelayMs = 60_000
    /// `debug/discord-desktop` 的 `delay-ms` 上限。
    public static let maxDiscordDesktopDelayMs = 10_000
    /// `debug/lastfm-retry` 的条数、入队分钟数上限(引擎队列本身最多 1000 条;Last.fm 只收 13 天内的时间戳)。
    public static let maxLastfmRetryDebugCount = 1000
    public static let maxLastfmBackfillDebugCount = 1000
    /// `debug/listening-source` 的 `source` 取值(`off` = 交还)。
    public static let listeningSourceValues: Set<String> = ["auto", "lastfm", "listenbrainz", "off"]
    /// `debug/listening-source` 的 `lastfm`、`listenbrainz` 取值(`off` = 交还)。
    public static let listeningAccountValues: Set<String> = ["1", "0", "off"]

    /// `debug/feature` 的 `key`:features.json 的键名只由小写字母、数字、下划线组成。
    public static func isFeatureFileKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5f }
    }

    /// `debug/listenbrainz-server` 的 `root` 只认本机回环地址(http / https,127.0.0.1、localhost、[::1])。
    public static func isLoopbackRoot(_ root: String) -> Bool {
        guard let url = URL(string: root), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }
    public static let maxLastfmRetryDebugMinutes = 13 * 24 * 60

    /// 带 `expect` 的发控制 `action/*`(`LyrimuseAction.controlsPlayer` 的几个、`play-mode`):当前播放器(`currentPlayerID`,
    /// `PlaybackPlayer` 的 rawValue,不是内置播放器为 nil)不是那一家时返回要记的那一行,App 记下它、这条不执行;放行(对上了、
    /// 没带 `expect`、不是发控制的链接)时 nil;只在带了 `expect` 时才读 `currentPlayerID`。判法同 `DebugCommand.expectAllows`
    /// (14 章决策 312)。
    public func playerControlRefusal(currentPlayerID: @autoclosure () -> String?) -> String? {
        let name: String
        let expect: String?
        switch self {
        case let .action(action, _, _, actionExpect):
            name = action.linkName
            expect = actionExpect
        case let .setPlayMode(_, modeExpect):
            name = "play-mode"
            expect = modeExpect
        default:
            return nil
        }
        guard let expect else { return nil }
        let current = currentPlayerID()
        guard !DebugCommand.expectAllows(expect, currentPlayerID: current) else { return nil }
        return "action \(name) refused: the current player is \(current ?? "none"), expect=\(expect)"
    }

    /// 彩蛋链接的 host:不写进 docs/url-scheme*.md,对外文档的守卫跳过它们。
    public static let easterEggHosts: Set<String> = ["confetti"]

    /// `action/` 下不对应快捷键的那几个名字(跟 `LyrimuseAction.linkName` 不能重名,selftest 核对)。
    public static let extraActionNames = ["surfaces", "lyrics-offset", "play-mode"]
    /// `action/play-mode?mode=` 的取值。
    public static let playModeNames: [String: MusicPlaybackController.MusicPlaybackMode] = [
        "list": .list, "shuffle": .shuffle, "repeat-all": .repeatAll, "repeat-one": .repeatOne,
    ]
    /// 歌词时间轴绝对值的上限(毫秒)。再大就不是校准了,链接里写错一位数会把整首歌词错开很远。
    public static let maxLyricsOffsetMs = 10_000
    /// 深链里的播放位置、时长最多多少秒(一天)。
    public static let maxPlaybackSeconds: Double = 86_400

    public init?(url: URL, scheme: String) {
        guard url.scheme?.lowercased() == scheme.lowercased(), let host = url.host?.lowercased() else { return nil }
        let path = url.path.lowercased()
        let trimmedPath = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name.lowercased() == name }?.value }
        switch (host, trimmedPath) {
        case ("settings", _):
            let check = value("check").flatMap(Self.parseBool) ?? false
            self = .settings(path: trimmedPath, checkForUpdates: check)
        case ("lyrics-manager", ""), ("lyrics-manager", "/"):
            self = .lyricsManager
        case ("lyrics-manager", "/song-versions"):
            self = .lyricsManagerSongVersions(key: value("key").flatMap { $0.isEmpty ? nil : $0 },
                                              showEvidence: value("evidence").flatMap(Self.parseBool) ?? false,
                                              compare: value("compare").flatMap { $0.isEmpty ? nil : $0 })
        case ("lyrics-window", ""), ("lyrics-window", "/"):
            self = .lyricsWindow
        case ("lyrics-window", "/search"):
            self = .lyricsWindowSearch
        case ("lyrics-search", ""), ("lyrics-search", "/"):
            self = .lyricsSearch
        case ("lyrics-share", ""), ("lyrics-share", "/"):
            self = .lyricsShare
        case ("whats-new", ""), ("whats-new", "/"):
            self = .whatsNew
        case ("menubar-panel", ""), ("menubar-panel", "/"):
            self = .menuBarPanel(quick: value("quick")?.lowercased())
        case ("menubar-menu", ""), ("menubar-menu", "/"):
            self = .menuBarMenu
        case ("onboarding", ""), ("onboarding", "/"):
            self = .onboarding
        case ("action", "/copy-lyric") where value("translation").flatMap(Self.parseBool) == true:
            self = .copyLyricWithTranslation
        case ("action", "/surfaces"):
            let overlay = value("overlay").flatMap(Self.parseBool)
            let notch = value("notch").flatMap(Self.parseBool)
            let menuBar = value("menubar").flatMap(Self.parseBool)
            guard overlay != nil || notch != nil || menuBar != nil else { return nil }
            self = .setSurfaces(overlay: overlay, notch: notch, menuBar: menuBar)
        case ("action", "/lyrics-offset"):
            guard let ms = value("ms").flatMap(Int.init), abs(ms) <= Self.maxLyricsOffsetMs else { return nil }
            self = .setLyricsOffset(ms: ms)
        case ("action", "/play-mode"):
            guard let mode = value("mode").flatMap({ Self.playModeNames[$0.lowercased()] }) else { return nil }
            self = .setPlayMode(mode, expect: value("expect").flatMap { $0.isEmpty ? nil : $0 })
        case ("x-callback-url", "/now-playing"):
            self = .nowPlayingCallback(success: value("x-success").flatMap(URL.init(string:)).flatMap {
                Self.isCallbackCandidate($0) ? $0 : nil
            })
        case ("action", _):
            let name = trimmedPath.hasPrefix("/") ? String(trimmedPath.dropFirst()) : trimmedPath
            guard !name.contains("/"), let action = LyrimuseAction(linkName: name) else { return nil }
            let on = action.acceptsTargetState ? value("on").flatMap(Self.parseBool) : nil
            let step = action.acceptsStep
                ? value("step").flatMap(Double.init).flatMap { $0 > 0 && $0 <= LyrimuseAction.maxStepSeconds ? $0 : nil }
                : nil
            let expect = action.controlsPlayer ? value("expect").flatMap { $0.isEmpty ? nil : $0 } : nil
            self = .action(action, on: on, stepSeconds: step, expect: expect)
        case ("debug", "/snapshot"):
            guard let window = value("window"), !window.isEmpty else { return nil }
            self = .debug(.snapshot(window: window.lowercased()))
        case ("debug", "/drag-region"):
            guard let window = value("window"), !window.isEmpty else { return nil }
            self = .debug(.dragRegion(window: window.lowercased()))
        case ("debug", "/state"):
            self = .debug(.state)
        case ("debug", "/screen-geometry"):
            self = .debug(.screenGeometry)
        case ("debug", "/telemetry-preview"):
            var today = false
            if let raw = value("today") {
                guard let parsed = Self.parseBool(raw) else { return nil }
                today = parsed
            }
            self = .debug(.telemetryPreview(today: today))
        case ("debug", "/telemetry-first-day"):
            let begin = value("begin").flatMap(Self.parseBool) == true
            let off = value("off").flatMap(Self.parseBool) == true
            self = .debug(.telemetryFirstDay(rehearsal: begin ? true : off ? false : nil))
        case ("debug", "/window-time"):
            var hidden: Bool?
            if let raw = value("hidden") {
                guard let parsed = Self.parseBool(raw) else { return nil }
                hidden = parsed
            }
            self = .debug(.windowTime(countHidden: hidden))
        case ("debug", "/crash"):
            self = .debug(.crash)
        case ("debug", "/playcount-family"):
            guard let artist = value("artist"), !artist.isEmpty, let title = value("title"), !title.isEmpty else { return nil }
            self = .debug(.playCountFamily(artist: artist, title: title, counts: value("counts").flatMap(Self.parseBool) ?? false))
        case ("debug", "/app-move"):
            let answer: Bool?
            switch value("answer")?.lowercased() {
            case nil: answer = nil
            case "move": answer = true
            case "decline": answer = false
            default: return nil
            }
            self = .debug(.appMove(source: value("source").flatMap { $0.isEmpty ? nil : $0 },
                                   destination: value("dest").flatMap { $0.isEmpty ? nil : $0 }, answer: answer))
        case ("debug", "/diagnostics"):
            self = .debug(.diagnostics)
        case ("debug", "/checkpoint"):
            self = .debug(.checkpoint)
        case ("debug", "/restore"):
            self = .debug(.restore)
        case ("debug", "/simulate"):
            func seconds(_ name: String) -> Double? {
                value(name).flatMap(Double.init).flatMap { (0...Self.maxPlaybackSeconds).contains($0) ? $0 : nil }
            }
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.simulateOff)
            } else if value("idle").flatMap(Self.parseBool) == true {
                self = .debug(.simulateIdle)
            } else {
                guard let title = value("title"), !title.isEmpty else { return nil }
                self = .debug(.simulate(
                    title: title, artist: value("artist") ?? "", album: value("album") ?? "",
                    duration: seconds("duration").flatMap { $0 > 0 ? $0 : nil }, position: seconds("position") ?? 0,
                    playing: value("playing").flatMap(Self.parseBool) ?? true, ad: value("ad").flatMap(Self.parseBool) ?? false,
                    artworkPath: value("artwork").flatMap { $0.hasPrefix("/") ? $0 : nil },
                    localFile: value("file").flatMap { $0.hasPrefix("/") ? $0 : nil },
                    localFilePlayer: value("file_player").flatMap { $0.isEmpty ? nil : $0 },
                    volume: value("volume").flatMap(Int.init).flatMap { (0...100).contains($0) ? $0 : nil },
                    playingDuration: seconds("playing-duration").flatMap { $0 > 0 ? $0 : nil },
                    rate: seconds("rate").flatMap { (0.25...4).contains($0) ? $0 : nil },
                    lyricsPath: value("lyrics").flatMap { $0.hasPrefix("/") ? $0 : nil }))
            }
        case ("debug", "/open-player"):
            self = .debug(.openPlayer)
        case ("debug", "/favorite"):
            self = .debug(.toggleFavorite(expect: value("expect").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/idle-resume"):
            self = .debug(.idleResume(expect: value("expect").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/seek"):
            guard let seconds = value("seconds").flatMap(Double.init), (0...Self.maxPlaybackSeconds).contains(seconds) else { return nil }
            self = .debug(.seek(seconds: seconds, expect: value("expect").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/volume"):
            guard let percent = value("percent").flatMap(Int.init), (0...100).contains(percent) else { return nil }
            self = .debug(.volume(percent: percent, expect: value("expect").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/notch-volume"):
            switch value("step")?.lowercased() {
            case "up": self = .debug(.notchVolume(up: true))
            case "down": self = .debug(.notchVolume(up: false))
            default: return nil
            }
        case ("debug", "/config-save"):
            self = .debug(.saveConfig)
        case ("debug", "/fullscreen-game"):
            let quiet = value("quiet").flatMap(Self.parseBool) ?? false
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.fullScreenGame(layer: nil, quiet: quiet))
            } else {
                guard let layer = value("layer").flatMap(Int.init), (0...Int(Int32.max)).contains(layer) else { return nil }
                self = .debug(.fullScreenGame(layer: layer, quiet: quiet))
            }
        case ("debug", "/accessibility-access"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.accessibilityAccess(nil))
            } else {
                guard let scope = value("scope").flatMap({ AccessibilityAccess.Scope(rawValue: $0.lowercased()) }) else { return nil }
                let allowed = scope == .partial ? AccessibilityAccess.identifiers(value("allowed") ?? "") : []
                self = .debug(.accessibilityAccess(.init(scope: scope, allowed: allowed)))
            }
        case ("debug", "/lyrics-mini"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricsMiniPanel(on: on))
        case ("debug", "/position-hint"):
            self = .debug(.positionHint(on: value("off").flatMap(Self.parseBool) != true))
        case ("debug", "/idle-preview"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            func size(_ name: String) -> Int?? {
                guard let raw = value(name) else { return .some(nil) }
                guard let n = Int(raw), IdlePreview.sizeRange.contains(n) else { return nil }
                return .some(n)
            }
            guard let width = size("w"), let height = size("h") else { return nil }
            let appearance = value("appearance")
            if let appearance, !["light", "dark"].contains(appearance) { return nil }
            let recent = value("recent")
            if let recent, !["albums", "list"].contains(recent) { return nil }
            var artists = true
            if let raw = value("artists") {
                guard let b = Self.parseBool(raw) else { return nil }
                artists = b
            }
            let title = value("title").flatMap { $0.isEmpty ? nil : $0 }
            if title == nil, value("artist") != nil || value("album") != nil || value("played") != nil { return nil }
            var playedAt: Int?
            if let raw = value("played") {
                guard let n = Int(raw), n > 0 else { return nil }
                playedAt = n
            }
            self = .debug(.idlePreview(on ? IdlePreview(width: width, height: height, appearance: appearance, recent: recent,
                                                        artists: artists, title: title, artist: value("artist"),
                                                        album: value("album"), playedAt: playedAt) : nil))
        case ("debug", "/menubar-occupancy"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            let front = value("front")
            guard front == nil || (on && front == "self") else { return nil }
            self = .debug(.menuBarOccupancy(on: on, frontIsSelf: front != nil))
        case ("debug", "/release-closed-windows"):
            self = .debug(.releaseClosedWindows)
        case ("debug", "/manager-list"):
            guard let op = value("op"), !op.isEmpty else { return nil }
            self = .debug(.managerList(op: op))
        case ("debug", "/preview-click"):
            let delay = value("delay").map { Int($0) } ?? DebugCommand.defaultPreviewClickDelayMs
            let dy = value("dy").map { Int($0) } ?? 0
            guard let delay, (0...2_000).contains(delay), let dy else { return nil }
            self = .debug(.previewClick(delayMs: delay, dy: dy))
        case ("debug", "/main-thread-gaps"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.mainThreadGaps(on: on, minMs: value("min").flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }))
        case ("debug", "/main-thread-stall"):
            guard let seconds = value("seconds").flatMap(Double.init), seconds > 0,
                  seconds <= DebugCommand.maxMainThreadStallSeconds else { return nil }
            let throttle = value("throttle")
            if let throttle, !MainThreadThrottle.simulatable.contains(throttle) { return nil }
            var flags: [Bool] = []
            for name in ["busy", "lock", "unrecovered"] {
                guard let raw = value(name) else { flags.append(false); continue }
                guard let parsed = Self.parseBool(raw) else { return nil }
                flags.append(parsed)
            }
            self = .debug(.mainThreadStall(seconds: seconds, throttle: throttle, busy: flags[0], lock: flags[1], unrecovered: flags[2]))
        case ("debug", "/panel-layout"):
            self = .debug(.panelLayout(json: value("json").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/panel-drag"):
            guard let from = Self.panelPoint(Substring(value("from") ?? "")),
                  let to = Self.panelPoint(Substring(value("to") ?? "")) else { return nil }
            let viaText = (value("via") ?? "").split(separator: ";")
            let via = viaText.compactMap(Self.panelPoint)
            guard via.count == viaText.count else { return nil }
            self = .debug(.panelDrag(from: from, to: to, via: via, inGallery: value("in") == "gallery"))
        case ("debug", "/panel-click"):
            guard let at = Self.panelPoint(Substring(value("at") ?? "")) else { return nil }
            self = .debug(.panelClick(at: at, inGallery: value("in") == "gallery"))
        case ("debug", "/window-key"):
            guard let window = value("window"), !window.isEmpty, let key = value("key"), Self.isWindowKey(key) else { return nil }
            self = .debug(.windowKey(window: window, key: key, command: value("cmd").flatMap(Self.parseBool) ?? false))
        case ("debug", "/window-click"):
            guard let window = value("window"), !window.isEmpty,
                  let at = Self.panelPoint(Substring(value("at") ?? "")) else { return nil }
            self = .debug(.windowClick(window: window, at: at))
        case ("debug", "/panel-scroll"):
            guard let at = Self.panelPoint(Substring(value("at") ?? "")),
                  let dy = value("dy").flatMap(Double.init), dy.isFinite, dy != 0, abs(dy) <= Self.maxPanelScrollDelta
            else { return nil }
            let kind = value("kind")
            guard kind == nil || kind == "wheel" || kind == "trackpad" else { return nil }
            let steps = value("steps").map { Int($0) ?? 0 } ?? 1
            guard (1...Self.maxPanelScrollSteps).contains(steps) else { return nil }
            self = .debug(.panelScroll(at: at, dy: dy, trackpad: kind == "trackpad", steps: steps))
        case ("debug", "/panel-pin"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.panelPin(on: on))
        case ("debug", "/panel-look"):
            let unavailable = value("unavailable").flatMap(Self.parseBool)
            let appearance = value("appearance")?.lowercased()
            if let appearance, !["dark", "light", "auto"].contains(appearance) { return nil }
            guard unavailable != nil || appearance != nil else { return nil }
            self = .debug(.panelLook(unavailable: unavailable, appearance: appearance))
        case ("debug", "/star-prompt"):
            guard let raw = value("state")?.lowercased() else { return nil }
            let state = StarPromptState(rawValue: raw)
            guard state != nil || raw == "auto" else { return nil }
            self = .debug(.starPrompt(state))
        case ("debug", "/fill-sweep"):
            guard let raw = value("state")?.lowercased() else { return nil }
            let state = FillSweepState(rawValue: raw)
            guard state != nil || raw == "auto" else { return nil }
            self = .debug(.fillSweep(state))
        case ("debug", "/hold-opens"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.holdOpens(on: on))
        case ("debug", "/stall"):
            guard let ms = value("ms").flatMap(Int.init), (1...Self.maxStallMs).contains(ms) else { return nil }
            self = .debug(.stall(ms: ms))
        case ("debug", "/milestone-preview"):
            self = .debug(.milestonePreview)
        case ("debug", "/import-library"):
            self = .debug(.importLibrary)
        case ("debug", "/manager-decision"):
            self = .debug(.managerDecision(key: value("key").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/lyrics-search"):
            guard let key = value("key"), !key.isEmpty else { return nil }
            self = .debug(.lyricsSearch(key: key))
        case ("debug", "/lyrics-writeback"):
            guard let step = value("step"), ["open", "confirm", "cancel"].contains(step) else { return nil }
            self = .debug(.lyricsWriteback(step: step))
        case ("debug", "/import-watch"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.importWatch(path: nil))
            } else {
                guard let path = value("path"), path.hasPrefix("/") else { return nil }
                self = .debug(.importWatch(path: path))
            }
        case ("debug", "/font-import"):
            guard let path = value("path"), path.hasPrefix("/") else { return nil }
            self = .debug(.fontImport(path: path))
        case ("debug", "/font-remove"):
            guard let family = value("family"), !family.isEmpty else { return nil }
            self = .debug(.fontRemove(family: family))
        case ("debug", "/font-family"):
            guard let surface = value("surface")?.lowercased(), Self.fontFamilySurfaces.contains(surface) else { return nil }
            self = .debug(.fontFamily(surface: surface, family: value("family") ?? ""))
        case ("debug", "/import-lyrics-folder"):
            guard let path = value("path"), path.hasPrefix("/") else { return nil }
            self = .debug(.importLyricsFolder(path: path))
        case ("debug", "/lyrics-search-mute"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lyricsSearchMute(sources: [], hidesStored: false))
                break
            }
            let sources = query.filter { $0.name.lowercased() == "source" }.compactMap(\.value).filter { !$0.isEmpty }
            let hidesStored = value("stored").flatMap(Self.parseBool) == false
            guard !sources.isEmpty || hidesStored else { return nil }
            self = .debug(.lyricsSearchMute(sources: sources, hidesStored: hidesStored))
        case ("debug", "/lyrics-search-pad"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lyricsSearchPad(count: 0, rowDiff: true))
                break
            }
            guard let count = value("count").flatMap({ Int($0) }), count > 0, count <= LyricsSearchDebugPadding.maxCount
            else { return nil }
            self = .debug(.lyricsSearchPad(count: count, rowDiff: value("row-diff").flatMap(Self.parseBool) ?? true))
        case ("debug", "/import-lyrics"):
            let given = query.filter { $0.name.lowercased() == "path" }
            let paths = given.compactMap(\.value).filter { $0.hasPrefix("/") }
            guard !paths.isEmpty || given.isEmpty else { return nil }
            self = .debug(.importLyrics(paths: paths))
        case ("debug", "/settings-search"):
            guard let query = value("q")?.trimmingCharacters(in: .whitespaces), !query.isEmpty else { return nil }
            if let raw = value("hold") {
                guard let hold = Int(raw), (1...60).contains(hold) else { return nil }
                self = .debug(.settingsSearch(query: query, hold: hold))
            } else {
                self = .debug(.settingsSearch(query: query))
            }
        case ("debug", "/hover-note"):
            let text = value("q")?.trimmingCharacters(in: .whitespaces) ?? ""
            let off = value("off").flatMap(Self.parseBool) ?? false
            self = .debug(.hoverNote(query: off || text.isEmpty ? nil : text))
        case ("debug", "/force-hover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.forceHover(style: nil))
            } else {
                guard let style = value("style").flatMap({ ForcedHoverStyle(rawValue: $0.lowercased()) }) else { return nil }
                self = .debug(.forceHover(style: style))
            }
        case ("debug", "/notify-channel"):
            self = .debug(.editNotifyChannel(id: value("id").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/notify-preview"):
            if value("off").flatMap(Self.parseBool) ?? false {
                self = .debug(.notifyPreview(id: nil, kind: nil))
            } else {
                let kind = value("kind").map { NotificationPreview.Kind(rawValue: $0.lowercased()) }
                guard let picked = kind ?? .daily else { return nil }
                self = .debug(.notifyPreview(id: value("id") ?? "", kind: picked))
            }
        case ("debug", "/notify-test-result"):
            if value("off").flatMap(Self.parseBool) ?? false {
                self = .debug(.notifyTestResult(id: nil))
            } else {
                guard let id = value("id"), !id.isEmpty else { return nil }
                self = .debug(.notifyTestResult(id: id))
            }
        case ("debug", "/scrobble-hold"):
            let id = value("id").flatMap { $0.isEmpty ? nil : $0 }
            let player = value("player").flatMap { $0.isEmpty ? nil : $0 }
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.scrobbleHold(minutes: 0, id: id, player: player))
            } else {
                // 挡所有播放器(没带 player)的上限收得短;带了 player 的只挡那个、照旧封顶两小时。
                let cap = player == nil ? DebugCommand.maxGlobalScrobbleHoldMinutes : DebugCommand.maxScrobbleHoldMinutes
                let minutes = value("minutes").map { Int($0) } ?? min(DebugCommand.defaultScrobbleHoldMinutes, cap)
                guard let minutes, (1...cap).contains(minutes) else { return nil }
                self = .debug(.scrobbleHold(minutes: minutes, id: id, player: player))
            }
        case ("debug", "/push-hold"):
            let id = value("id").flatMap { $0.isEmpty ? nil : $0 }
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.pushHold(minutes: 0, id: id))
            } else {
                let minutes = value("minutes").map { Int($0) } ?? DebugCommand.defaultScrobbleHoldMinutes
                guard let minutes, (1...DebugCommand.maxScrobbleHoldMinutes).contains(minutes) else { return nil }
                self = .debug(.pushHold(minutes: minutes, id: id))
            }
        case ("debug", "/scrobble-hold-parked"):
            self = .debug(.scrobbleHoldParked(drop: value("drop").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/reporting-switch-hint"):
            guard let bundleID = value("bundle"), !bundleID.isEmpty else { return nil }
            self = .debug(.reportingSwitchHint(bundleID: bundleID))
        case ("debug", "/knockout"):
            guard let leg = value("leg").flatMap({ SourceKnockout.Leg(rawValue: $0.lowercased()) }),
                  let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.knockout(leg: leg, on: on))
        case ("debug", "/menubar-center"):
            let center = value("center").flatMap(Self.parseBool)
            let ignoreNotch = value("ignore-notch").flatMap(Self.parseBool)
            let screen = value("screen").flatMap { $0.isEmpty ? nil : $0 }
            let hover = value("hover").flatMap(Self.parseBool)
            let click = value("click").map { $0.lowercased() }
            if let click, click != "left", click != "right" { return nil }
            guard center != nil || ignoreNotch != nil || screen != nil || hover != nil || click != nil else { return nil }
            self = .debug(.menuBarCenter(center: center, ignoreNotch: ignoreNotch, screen: screen, hover: hover, click: click))
        case ("debug", "/menubar-popover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.menuBarPopover(open: nil))
            } else {
                guard let open = value("open"), !open.isEmpty else { return nil }
                self = .debug(.menuBarPopover(open: open))
            }
        case ("debug", "/player-variants"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.playerVariants(open: nil))
            } else {
                guard let open = value("open"), !open.isEmpty else { return nil }
                self = .debug(.playerVariants(open: open))
            }
        case ("debug", "/player-variant"):
            guard let id = value("id"), !id.isEmpty, let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.playerVariant(bundleID: id, on: on))
        case ("debug", "/player-version"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.playerVersionOverride(id: nil, version: nil))
            } else {
                guard let id = value("id"), !id.isEmpty, let version = value("version"), !version.isEmpty else { return nil }
                self = .debug(.playerVersionOverride(id: id, version: version))
            }
        case ("debug", "/player-version-popover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.playerVersionPopover(id: nil, action: .open))
            } else {
                guard let id = value("id"), !id.isEmpty else { return nil }
                guard let action = PlayerVersionPopoverAction(rawValue: value("do") ?? "open") else { return nil }
                self = .debug(.playerVersionPopover(id: id, action: action))
            }
        case ("debug", "/browser-ext-command"):
            guard let id = value("id"), !id.isEmpty, let host = value("host"), !host.isEmpty,
                  let action = value("action"), !action.isEmpty else { return nil }
            self = .debug(.browserExtensionCommand(bundleID: id, host: host, action: action, args: value("args") ?? ""))
        case ("debug", "/browser-selftest"):
            guard let id = value("id"), !id.isEmpty else { return nil }
            self = .debug(.browserSelfTest(bundleID: id))
        case ("debug", "/reveal-tab"):
            guard let id = value("id"), !id.isEmpty, let platform = value("platform"), !platform.isEmpty else { return nil }
            self = .debug(.revealTab(bundleID: id, platformID: platform))
        case ("debug", "/browser-popover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.browserPopover(bundleID: nil))
            } else {
                guard let id = value("id"), !id.isEmpty else { return nil }
                self = .debug(.browserPopover(bundleID: id, platformID: value("platform").flatMap { $0.isEmpty ? nil : $0 }))
            }
        case ("debug", "/browser-pair"):
            guard let id = value("id"), !id.isEmpty, let platform = value("platform"), !platform.isEmpty else { return nil }
            let on = value("off").flatMap(Self.parseBool) != true
            self = .debug(.browserPair(bundleID: id, platformID: platform, on: on,
                                       untrust: !on && value("untrust").flatMap(Self.parseBool) == true))
        case ("debug", "/menubar-slot"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.menuBarSlot(minWidth: 0, room: 0, reset: true, taller: 0, raise: 0))
                return
            }
            var lengths: [String: Double] = [:]
            for name in ["min-width", "room", "taller", "raise"] {
                guard let raw = value(name) else { continue }
                let range = name == "taller" || name == "raise" ? DebugCommand.menuBarSlotTallerRange : DebugCommand.menuBarSlotLengthRange
                guard let v = Double(raw), range.contains(v) else { return nil }
                lengths[name] = v
            }
            let reset = value("reset").flatMap(Self.parseBool) ?? false
            guard !lengths.isEmpty || reset else { return nil }
            self = .debug(.menuBarSlot(minWidth: lengths["min-width"], room: lengths["room"], reset: reset,
                                       taller: lengths["taller"], raise: lengths["raise"]))
        case ("debug", "/menubar-display"):
            let artwork = value("artwork").flatMap(Self.parseBool)
            let content = value("content").flatMap { $0.isEmpty ? nil : $0 }
            let iconSize = value("icon-size").flatMap { $0.isEmpty ? nil : $0 }
            let iconStyle = value("icon-style").flatMap { $0.isEmpty ? nil : $0 }
            let hoverControls = value("hover-controls").flatMap(Self.parseBool)
            let secondary = value("secondary").flatMap { $0.isEmpty ? nil : $0 }
            let alignment = value("alignment").flatMap { $0.isEmpty ? nil : $0 }
            let iconAnimates = value("icon-animates").flatMap(Self.parseBool)
            let keepPaused = value("keep-paused").flatMap(Self.parseBool)
            let iconPosition = value("icon-position").flatMap { $0.isEmpty ? nil : $0 }
            let widthMode = value("width-mode").flatMap { $0.isEmpty ? nil : $0 }
            var textColorHex: String?
            if let raw = value("text-color"), raw.isEmpty {
                textColorHex = ""
            } else if let raw = value("text-color") {
                var digits = raw.uppercased()
                if digits.hasPrefix("#") { digits.removeFirst() }
                if digits.count == 6 { digits += "FF" }
                guard digits.count == 8, UInt32(digits, radix: 16) != nil else { return nil }
                textColorHex = "#" + digits
            }
            guard artwork != nil || content != nil || iconSize != nil || iconStyle != nil || hoverControls != nil
                    || secondary != nil || alignment != nil || iconAnimates != nil || keepPaused != nil
                    || iconPosition != nil || textColorHex != nil || widthMode != nil else { return nil }
            self = .debug(.menuBarDisplay(artwork: artwork, content: content, iconSize: iconSize, iconStyle: iconStyle,
                                          hoverControls: hoverControls, secondary: secondary, alignment: alignment,
                                          iconAnimates: iconAnimates, keepsLyricsWhenPaused: keepPaused,
                                          iconPosition: iconPosition, textColorHex: textColorHex, widthMode: widthMode))
        case ("debug", "/notch-behavior"):
            let collapse = value("collapse-when-paused").flatMap(Self.parseBool)
            let hide = value("hide-when-not-playing").flatMap(Self.parseBool)
            let progressLine = value("progress-line").flatMap { NotchProgressLineChoice(rawValue: $0.lowercased()) }
            let allScreens = value("all-screens").flatMap(Self.parseBool)
            let showLyrics = value("show-lyrics").flatMap(Self.parseBool)
            let lyricRowFade = value("lyric-row-fade").flatMap(Self.parseBool)
            let volumeKeyBanner = value("volume-key-banner").flatMap(Self.parseBool)
            let realAudio = value("real-audio").flatMap(Self.parseBool)
            let placement = value("lyrics").flatMap(NotchLyricsPlacement.init(rawValue:))
            let ignoreNotch = value("ignore-notch").flatMap(Self.parseBool)
            let leftEar = value("left-ear").flatMap { $0.isEmpty ? nil : $0 }
            let rightEar = value("right-ear").flatMap { $0.isEmpty ? nil : $0 }
            let width = value("width").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let expandedWidth = value("expanded-width").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let earLyricsAlignment = value("ear-lyrics-align").flatMap { NotchEarLyricsAlignment(rawValue: $0.lowercased()) }
            let lyricsLocation = value("lyrics-at").flatMap(NotchLyricsLocation.init(rawValue:))
            let showsEqualizer = value("equalizer").flatMap(Self.parseBool)
            let equalizerEar = value("equalizer-ear").flatMap { $0.isEmpty ? nil : $0 }
            let lyricsAlignment = value("lyrics-align").flatMap { $0.isEmpty ? nil : $0 }
            let quickActions = value("quick-actions").flatMap(Self.parseBool)
            guard collapse != nil || hide != nil || progressLine != nil || allScreens != nil || showLyrics != nil
                    || lyricRowFade != nil || volumeKeyBanner != nil || realAudio != nil || placement != nil
                    || ignoreNotch != nil || leftEar != nil || rightEar != nil || width != nil || expandedWidth != nil
                    || earLyricsAlignment != nil || lyricsLocation != nil || showsEqualizer != nil || equalizerEar != nil
                    || lyricsAlignment != nil || quickActions != nil
            else { return nil }
            self = .debug(.notchBehavior(collapseWhenPaused: collapse, hideWhenNotPlaying: hide, progressLine: progressLine,
                                         allScreens: allScreens, showLyrics: showLyrics, lyricRowFade: lyricRowFade,
                                         volumeKeyBanner: volumeKeyBanner, equalizerFollowsAudio: realAudio,
                                         lyricsPlacement: placement, ignoreNotch: ignoreNotch,
                                         leftEar: leftEar, rightEar: rightEar, width: width, expandedWidth: expandedWidth,
                                         earLyricsAlignment: earLyricsAlignment, lyricsLocation: lyricsLocation,
                                         showsEqualizer: showsEqualizer, equalizerEar: equalizerEar,
                                         lyricsAlignment: lyricsAlignment, quickActions: quickActions))
        case ("debug", "/move-window"):
            guard let title = value("title"), !title.isEmpty,
                  let x = value("x").flatMap(Double.init), let y = value("y").flatMap(Double.init),
                  x.isFinite, y.isFinite else { return nil }
            func length(_ name: String) -> Double? {
                value(name).flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            }
            self = .debug(.moveWindow(title: title, x: x, y: y, width: length("w"), height: length("h")))
        case ("debug", "/window-appearance"):
            guard let title = value("title"), !title.isEmpty,
                  let mode = value("mode"), ["dark", "light", "system"].contains(mode) else { return nil }
            self = .debug(.windowAppearance(title: title, mode: mode))
        case ("debug", "/window-scroll"):
            guard let title = value("title"), !title.isEmpty,
                  let to = value("to").flatMap(Double.init), (0...1).contains(to) else { return nil }
            self = .debug(.windowScroll(title: title, to: to))
        case ("debug", "/overlay-layout"):
            let width = value("width").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let lineChange = value("line-change").flatMap(Self.parseBool)
            let nextLine = value("next-line").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let overflow = value("overflow").flatMap(OverlayLineOverflow.init(rawValue:))
            let arrangement = value("next-arrangement").flatMap(OverlayNextLineArrangement.init(rawValue:))
            let showNext = value("show-next").flatMap(Self.parseBool)
            func gap(_ name: String) -> Double? { value(name).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
            let romanizationGap = gap("romanization-gap"), translationGap = gap("translation-gap"), nextGap = gap("next-gap")
            guard width != nil || lineChange != nil || nextLine != nil || overflow != nil || arrangement != nil || showNext != nil
                    || romanizationGap != nil || translationGap != nil || nextGap != nil
            else { return nil }
            self = .debug(.overlayLayout(width: width, lineChange: lineChange, nextLine: nextLine, overflow: overflow,
                                         nextArrangement: arrangement, showNext: showNext, romanizationGap: romanizationGap,
                                         translationGap: translationGap, nextGap: nextGap))
        case ("debug", "/overlay-text"):
            let opacity = value("opacity").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let color = value("color")?.lowercased()
            if let color, !["cover", "custom", "rainbow"].contains(color) { return nil }
            let stroke = value("stroke").flatMap(Self.parseBool)
            let strokeWidthValue = value("stroke-width")
            let strokeWidth = strokeWidthValue.flatMap { OverlayTextStrokeWidth(rawValue: $0.lowercased()) }
            if strokeWidthValue != nil, strokeWidth == nil { return nil }
            guard opacity != nil || color != nil || stroke != nil || strokeWidth != nil else { return nil }
            self = .debug(.overlayText(opacity: opacity, color: color, stroke: stroke, strokeWidth: strokeWidth))
        case ("debug", "/overlay-controls"):
            let hover = value("hover").flatMap(OverlayControlID.init(rawValue:))
            let favorite = value("favorite").flatMap { OverlayControlsDebug.Favorite(rawValue: $0.lowercased()) }
            if value("hover") != nil, hover == nil { return nil }
            if value("favorite") != nil, favorite == nil { return nil }
            let backdrop = value("backdrop").flatMap { OverlayControlsDebug.Backdrop(rawValue: $0.lowercased()) }
            if value("backdrop") != nil, backdrop == nil { return nil }
            let options = OverlayControlsDebug(
                show: value("show").flatMap(Self.parseBool), hover: hover, adjust: value("adjust").flatMap(Self.parseBool),
                favorite: favorite, notice: value("notice").flatMap(Self.parseBool) ?? false,
                follow: value("follow").flatMap(Self.parseBool), theme: value("theme").flatMap { $0.isEmpty ? nil : $0.lowercased() },
                backdrop: backdrop)
            guard options != OverlayControlsDebug() else { return nil }
            self = .debug(.overlayControls(options))
        case ("debug", "/overlay-hover"):
            let spot = value("at").flatMap { OverlayHoverSpot(rawValue: $0.lowercased()) }
            if value("at") != nil, spot == nil { return nil }
            let fade = value("fade").flatMap(Self.parseBool)
            let opacity = value("opacity").flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let trigger = value("trigger").flatMap { raw in
                OverlayHoverControlsTrigger.allCases.first { $0.rawValue.lowercased() == raw.lowercased() } }
            if value("trigger") != nil, trigger == nil { return nil }
            guard spot != nil || fade != nil || opacity != nil || trigger != nil else { return nil }
            self = .debug(.overlayHover(at: spot, fade: fade, opacity: opacity,
                                        keep: value("keep").flatMap(Self.parseBool) ?? false, trigger: trigger))
        case ("debug", "/overlay-place"):
            let mode = value("mode").flatMap { raw in OverlayPlacementMode.allCases.first { $0.rawValue.lowercased() == raw.lowercased() } }
            if value("mode") != nil, mode == nil { return nil }
            let nextScreen = value("screen")?.lowercased() == "next"
            if value("screen") != nil, !nextScreen { return nil }
            guard mode != nil || nextScreen else { return nil }
            self = .debug(.overlayPlace(mode: mode, nextScreen: nextScreen))
        case ("debug", "/overlay-drag"):
            guard let step = value("state").flatMap({ OverlayDragStep(rawValue: $0.lowercased()) }) else { return nil }
            func offset(_ name: String) -> Double? {
                guard let raw = value(name) else { return 0 }
                return Double(raw).flatMap { $0.isFinite ? $0 : nil }
            }
            guard let dx = offset("dx"), let dy = offset("dy") else { return nil }
            self = .debug(.overlayDrag(step, dx: dx, dy: dy, movesPointer: value("pointer").flatMap(Self.parseBool) ?? true))
        case ("debug", "/notch-style"):
            let style = value("style").flatMap { $0.isEmpty ? nil : $0 }
            let expanded = value("expanded").flatMap { $0.isEmpty ? nil : $0 }
            guard style != nil || expanded != nil else { return nil }
            self = .debug(.notchStyle(style: style, expanded: expanded))
        case ("debug", "/notch-quick-actions"):
            guard let layout = value("layout") else { return nil }
            self = .debug(.notchQuickActions(layout: layout))
        case ("debug", "/notch-header"):
            let (artwork, title) = (value("artwork").flatMap(Self.parseBool), value("title").flatMap(Self.parseBool))
            let (artist, album) = (value("artist").flatMap(Self.parseBool), value("album").flatMap(Self.parseBool))
            guard artwork != nil || title != nil || artist != nil || album != nil else { return nil }
            self = .debug(.notchHeader(artwork: artwork, title: title, artist: artist, album: album))
        case ("debug", "/notch-idle-last"):
            guard let state = value("state")?.lowercased(), ["never", "no-quote", "auto"].contains(state) else { return nil }
            self = .debug(.notchIdleLast(state: state))
        case ("debug", "/notch-quick-edit"):
            guard let command = NotchQuickEdit.Command(query: value) else { return nil }
            self = .debug(.notchQuickEdit(command))
        case ("debug", "/notch-sound-panel"):
            guard let command = NotchSoundPanel.Command(query: value) else { return nil }
            self = .debug(.notchSoundPanel(command))
        case ("debug", "/notch-toggle-lyrics"):
            self = .debug(.notchToggleLyrics)
        case ("debug", "/notch-popover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.notchPopover(open: nil))
            } else {
                guard let open = value("open"), !open.isEmpty else { return nil }
                self = .debug(.notchPopover(open: open))
            }
        case ("debug", "/notch-preset") where value("pointer-enter") != nil || value("pointer-exit") != nil:
            let enter = value("pointer-enter"), exit = value("pointer-exit")
            guard (enter == nil) != (exit == nil), let target = enter ?? exit, !target.isEmpty,
                  value("hover") == nil, value("apply") == nil, value("save") == nil, value("delete") == nil, value("restore") == nil else { return nil }
            self = .debug(.notchPresetPointer(target: target, inside: enter != nil))
        case ("debug", "/notch-preset") where value("hover") != nil:
            guard let hover = value("hover"), !hover.isEmpty,
                  value("apply") == nil, value("save") == nil, value("delete") == nil, value("restore") == nil else { return nil }
            self = .debug(.notchPresetHover(target: hover == "off" ? nil : hover))
        case ("debug", "/notch-preset"):
            let apply = value("apply").flatMap { $0.isEmpty ? nil : $0 }
            let save = value("save").flatMap { $0.isEmpty ? nil : $0 }
            let delete = value("delete").flatMap { $0.isEmpty ? nil : $0 }
            let restore = value("restore").flatMap(Self.parseBool) ?? false
            guard [apply != nil, save != nil, delete != nil, restore].filter({ $0 }).count == 1 else { return nil }
            self = .debug(.notchPreset(apply: apply, save: save, delete: delete, restore: restore))
        case ("debug", "/labs-writeback"):
            let auto = value("auto").flatMap(Self.parseBool)
            let overwrite = value("overwrite").flatMap(Self.parseBool)
            guard auto != nil || overwrite != nil else { return nil }
            self = .debug(.labsWriteback(auto: auto, overwrite: overwrite))
        case ("debug", "/lyric-plugins"):
            guard let enabled = value("enabled").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPlugins(enabled: enabled))
        case ("debug", "/lyric-plugins-status"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lyricPluginsStatus(file: nil, engineRunning: nil, off: true))
                return
            }
            let file = value("file").flatMap { $0.isEmpty ? nil : $0 }
            let engine = value("engine").flatMap(Self.parseBool)
            guard file != nil || engine != nil else { return nil }
            self = .debug(.lyricPluginsStatus(file: file, engineRunning: engine, off: false))
        case ("debug", "/lyric-plugin-add"):
            guard let file = value("file"), !file.isEmpty else { return nil }
            self = .debug(.lyricPluginAdd(file: file, result: value("result").flatMap { $0.isEmpty ? nil : $0 },
                                          folder: value("folder").flatMap { $0.hasPrefix("/") ? $0 : nil }))
        case ("debug", "/lyric-plugin-check-update"):
            guard let id = value("id"), LyricPluginSource.isValidID(id) else { return nil }
            self = .debug(.lyricPluginCheckUpdate(id: id, file: value("file").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/lyric-plugin-test"):
            guard let id = value("id"), LyricPluginSource.isValidID(id), let result = value("result"), !result.isEmpty else { return nil }
            self = .debug(.lyricPluginTest(id: id, result: result))
        case ("debug", "/lyric-plugin-delete"):
            guard let id = value("id"), LyricPluginSource.isValidID(id) else { return nil }
            let rawCount = value("count")
            let count = rawCount.flatMap(Int.init)
            if rawCount != nil && (count ?? -1) < 0 { return nil }
            self = .debug(.lyricPluginDelete(id: id, count: count))
        case ("debug", "/lyric-plugin-remove"):
            guard let id = value("id"), LyricPluginSource.isValidID(id),
                  let purge = value("purge").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPluginRemove(id: id, purge: purge))
        case ("debug", "/lyric-plugin-switch"):
            guard let id = value("id"), LyricPluginSource.isValidID(id),
                  let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPluginSwitch(id: id, on: on))
        case ("debug", "/lyric-plugin-independent"):
            guard let id = value("id"), LyricPluginSource.isValidID(id),
                  let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPluginIndependent(id: id, on: on))
        case ("debug", "/lyric-plugin-auto-update"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPluginAutoUpdate(on: on))
        case ("debug", "/lyric-plugin-auto-check"):
            guard let id = value("id"), LyricPluginSource.isValidID(id) else { return nil }
            self = .debug(.lyricPluginAutoCheck(id: id, file: value("file").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/lyric-plugin-update-age"):
            guard let id = value("id"), LyricPluginSource.isValidID(id), let seconds = value("seconds").flatMap(Int.init), seconds >= 0 else { return nil }
            self = .debug(.lyricPluginUpdateAge(id: id, seconds: seconds))
        case ("debug", "/lyric-plugin-loopback"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricPluginLoopback(on: on))
        case ("debug", "/lyric-plugin-update-spacing"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lyricPluginUpdateSpacing(seconds: nil))
                return
            }
            guard let seconds = value("seconds").flatMap(Int.init), LyricPluginUpdateSchedule.debugSpacingRange.contains(seconds) else { return nil }
            self = .debug(.lyricPluginUpdateSpacing(seconds: seconds))
        case ("debug", "/lyric-plugin-setting"):
            guard let id = value("id"), LyricPluginSource.isValidID(id), let name = value("name"), !name.isEmpty else { return nil }
            let clear = value("clear").flatMap(Self.parseBool) == true
            let text = value("value").flatMap { $0.isEmpty ? nil : $0 }
            guard clear != (text != nil) else { return nil }
            self = .debug(.lyricPluginSetting(id: id, name: name, value: text))
        case ("debug", "/lyric-plugin-folder"):
            guard let id = value("id"), LyricPluginSource.isValidID(id) else { return nil }
            let clear = value("clear").flatMap(Self.parseBool) == true
            let path = value("path").flatMap { $0.hasPrefix("/") ? $0 : nil }
            guard clear != (path != nil) else { return nil }
            self = .debug(.lyricPluginFolder(id: id, path: path))
        case ("debug", "/lyrics-source-order"):
            let mode = value("mode").flatMap { $0.isEmpty ? nil : $0 }
            if let mode, mode != "smart", mode != "priority" { return nil }
            let move = value("move").flatMap { $0.isEmpty ? nil : $0 }
            let to = value("to").flatMap(Int.init)
            guard (move == nil) == (to == nil), mode != nil || move != nil, (to ?? 1) >= 1 else { return nil }
            self = .debug(.lyricsSourceOrder(mode: mode, move: move, to: to))
        case ("debug", "/translation-models"):
            let expand = value("expand").flatMap(Self.parseBool), all = value("all").flatMap(Self.parseBool)
            let codes = ["download", "cancel", "remove"].compactMap { name in
                value(name).flatMap { $0.range(of: "^[A-Za-z]{2,3}(-[A-Za-z]{2,4})?$", options: .regularExpression) == nil ? nil : (name, $0) }
            }
            switch (expand, codes.first, codes.count) {
            case let (expand?, nil, 0): self = .debug(.translationModels(.expand(expand, all: all)))
            case let (nil, (name, code)?, 1) where all == nil:
                self = .debug(.translationModels(name == "download" ? .download(code) : name == "cancel" ? .cancel(code) : .remove(code)))
            default: return nil
            }
        case ("debug", "/notch-preview"):
            guard let state = value("state"), ["expanded", "collapsed", "auto"].contains(state) else { return nil }
            self = .debug(.notchPreview(state: state))
        case ("debug", "/notch-lyric-list"):
            let on = value("on").flatMap(Self.parseBool)
            let lines = value("lines").flatMap(Int.init)
            let rawSecondary = value("secondary")
            let secondary = rawSecondary.flatMap(LyricSecondaryLine.init(rawValue:))
            if rawSecondary != nil, secondary == nil { return nil }
            guard on != nil || lines != nil || secondary != nil else { return nil }
            self = .debug(.notchLyricList(on: on, lines: lines, secondary: secondary))
        case ("debug", "/word-format-switch"):
            guard let state = value("state"), !state.isEmpty else { return nil }
            let nonNegative = { (s: String?) in s.flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil } }
            self = .debug(.wordFormatSwitch(state: state, format: value("format").flatMap { $0.isEmpty ? nil : $0 },
                                            done: nonNegative(value("done")), total: nonNegative(value("total")),
                                            removing: (value("remove") ?? "").split(separator: ",").map(String.init)))
        case ("debug", "/notch-island"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.notchIsland(nil))
                break
            }
            let size = { (name: String) in value(name).flatMap(Double.init).flatMap { $0 > 0 && $0 <= 400 ? CGFloat($0) : nil } }
            guard let width = size("width"), let height = size("height"), let menuBar = size("menubar") else { return nil }
            self = .debug(.notchIsland(NotchIslandSimulation(
                width: width, height: height, menuBarHeight: menuBar, screenID: value("screen").flatMap { $0.isEmpty ? nil : $0 },
                floats: value("float").flatMap(Self.parseBool) ?? true, drop: size("drop") ?? 0)))
        case ("debug", "/notch-look"):
            guard let show = value("show"), !show.isEmpty else { return nil }
            let lyrics = value("lyrics").flatMap(NotchLyricsPlacement.init(rawValue:))
            let width = value("width").flatMap(Double.init).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            if value("lyrics") != nil, lyrics == nil { return nil }
            if value("width") != nil, width == nil { return nil }
            self = .debug(.notchLook(show: show, lyrics: lyrics, width: width))
        case ("debug", "/notch-pass-through"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.notchPassThroughOff)
                break
            }
            guard let x = value("x").flatMap(Double.init), let y = value("y").flatMap(Double.init),
                  x.isFinite, y.isFinite else { return nil }
            self = .debug(.notchPassThrough(x: x, y: y))
        case ("debug", "/notch-occlusion"):
            switch value("state")?.lowercased() {
            case "visible": self = .debug(.notchOcclusion(visible: true))
            case "hidden": self = .debug(.notchOcclusion(visible: false))
            case "auto": self = .debug(.notchOcclusion(visible: nil))
            default: return nil
            }
        case ("debug", "/space-recover"):
            guard let raw = value("force") else {
                self = .debug(.spaceRecover(force: false))
                break
            }
            guard let force = Self.parseBool(raw) else { return nil }
            self = .debug(.spaceRecover(force: force))
        case ("debug", "/notch-pointer"):
            guard let x = value("x").flatMap(Double.init), let y = value("y").flatMap(Double.init),
                  x.isFinite, y.isFinite else { return nil }
            self = .debug(.notchPointer(x: x, y: y))
        case ("debug", "/notch-tap"):
            guard let x = value("x").flatMap(Double.init), let y = value("y").flatMap(Double.init),
                  x.isFinite, y.isFinite else { return nil }
            self = .debug(.notchTap(x: x, y: y))
        case ("debug", "/notch-hover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.notchHoverOff)
                break
            }
            guard let path = value("path").flatMap(Self.parseHoverPath) else { return nil }
            let step = value("step").map { Double($0) } ?? Self.notchHoverDefaultStepSecs
            guard let step, Self.notchHoverStepRange.contains(step) else { return nil }
            self = .debug(.notchHover(path: path, stepSecs: step))
        case ("debug", "/notch-hint"):
            self = .debug(.notchHint(key: value("key").flatMap { $0.isEmpty ? nil : $0 }))
        case ("debug", "/japanese-reading"):
            guard let style = value("style").flatMap({ JapaneseReadingStyle(rawValue: $0.lowercased()) }) else { return nil }
            self = .debug(.japaneseReading(style))
        case ("debug", "/reading-position"):
            guard let position = value("position").flatMap({ PerWordReadingPosition(rawValue: $0.lowercased()) }) else { return nil }
            self = .debug(.readingPosition(position))
        case ("debug", "/overlay-karaoke"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.overlayKaraoke(on))
        case ("debug", "/lyrics-window-controls"):
            guard let percent = value("percent").flatMap(Double.init),
                  LyricsWindowControlScale.percentRange.contains(percent) else { return nil }
            self = .debug(.lyricsWindowControls(percent: percent, draft: value("draft").flatMap(Self.parseBool) ?? false))
        case ("debug", "/lyrics-window-title-size"):
            guard let percent = value("percent").flatMap(Double.init),
                  LyricsWindowTitleScale.percentRange.contains(percent) else { return nil }
            self = .debug(.lyricsWindowTitleSize(percent: percent, draft: value("draft").flatMap(Self.parseBool) ?? false))
        case ("debug", "/lyrics-window-typesetting"):
            var values: [LyricsWindowListTuning.Item: Double] = [:]
            for item in LyricsWindowListTuning.Item.allCases {
                guard let text = value(item.rawValue) else { continue }
                guard let v = Double(text), item.range.contains(v) else { return nil }
                values[item] = v
            }
            guard !values.isEmpty else { return nil }
            self = .debug(.lyricsWindowTypesetting(values: values, draft: value("draft").flatMap(Self.parseBool) ?? false))
        case ("debug", "/lyrics-window-sublines"):
            var values: [LyricsWindowSubLines.Item: String] = [:]
            for item in LyricsWindowSubLines.Item.allCases {
                guard let text = value(item.rawValue) else { continue }
                guard let stored = item.storedValue(fromQuery: text) else { return nil }
                values[item] = stored
            }
            guard !values.isEmpty else { return nil }
            self = .debug(.lyricsWindowSubLines(values: values))
        case ("debug", "/lyrics-window-style"):
            let textColor = value("text-color")
            let miniLayout = value("mini-layout")
            guard textColor != nil || miniLayout != nil else { return nil }
            let mode = textColor.flatMap(LyricsWindowTextColorMode.init(rawValue:))
            let layout = miniLayout.flatMap(LyricsWindowMiniLyricsLayout.init(rawValue:))
            guard (textColor == nil) == (mode == nil), (miniLayout == nil) == (layout == nil) else { return nil }
            self = .debug(.lyricsWindowStyle(textColor: mode, miniLayout: layout))
        case ("debug", "/lyrics-window-background"):
            let modeText = value("mode")
            let colorText = value("color")
            guard modeText != nil || colorText != nil else { return nil }
            let mode = modeText.flatMap(LyricsWindowBackgroundMode.init(rawValue:))
            let color = colorText.flatMap { LyricsWindowSubLines.Item.romanizationColor.storedValue(fromQuery: $0) }
            guard (modeText == nil) == (mode == nil), (colorText == nil) == (color == nil), color?.isEmpty != true else { return nil }
            self = .debug(.lyricsWindowBackground(mode: mode, color: color))
        case ("debug", "/wallpaper-luma"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.wallpaperLuma(path: nil))
            } else {
                guard let path = value("path"), path.hasPrefix("/") else { return nil }
                let delayMs = value("delay-ms").map { Int($0) } ?? 0
                guard let delayMs, (0...Self.maxWallpaperLumaDelayMs).contains(delayMs) else { return nil }
                self = .debug(.wallpaperLuma(path: path, delayMs: delayMs))
            }
        case ("debug", "/lyrics-window-pointer"):
            guard let inside = value("inside").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricsWindowPointer(inside: inside))
        case ("debug", "/motion-cover"):
            let text = value("on")
            let on = text.flatMap(Self.parseBool)
            guard (text == nil) == (on == nil) else { return nil }
            self = .debug(.motionCover(on: on))
        case ("debug", "/lyrics-window-action-menu"):
            guard let open = value("open").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricsWindowActionMenu(open: open))
        case ("debug", "/lyrics-window-history"):
            guard let open = value("open").flatMap(Self.parseBool) else { return nil }
            self = .debug(.lyricsWindowHistory(open: open))
        case ("debug", "/lyrics-window-charts"):
            let kind = value("kind"), period = value("period")
            guard let open = value("open").flatMap(Self.parseBool),
                  kind.map(Self.chartKinds.contains) ?? true, period.map(Self.chartPeriods.contains) ?? true
            else { return nil }
            self = .debug(.lyricsWindowCharts(open: open, kind: kind, period: period))
        case ("debug", "/play-count-breakdown"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.playCountBreakdown(uts: nil))
                break
            }
            guard let uts = value("uts").flatMap({ Int64($0) }), uts > 0 else { return nil }
            self = .debug(.playCountBreakdown(uts: uts))
        case ("debug", "/lyrics-window-traffic-hover"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lyricsWindowTrafficHoverOff)
                break
            }
            if let legacy = value("legacy").flatMap(Self.parseBool) {
                self = .debug(.lyricsWindowTrafficHoverLegacy(legacy))
                break
            }
            guard let x = value("x").flatMap(Double.init), let y = value("y").flatMap(Double.init),
                  x.isFinite, y.isFinite else { return nil }
            self = .debug(.lyricsWindowTrafficHover(x: x, y: y))
        case ("debug", "/lyrics-window-key"):
            switch value("state")?.lowercased() {
            case "on": self = .debug(.lyricsWindowKey(override: true))
            case "off": self = .debug(.lyricsWindowKey(override: false))
            case "auto": self = .debug(.lyricsWindowKey(override: nil))
            default: return nil
            }
        case ("debug", "/lyrics-window-fullscreen"):
            switch value("state")?.lowercased() {
            case "on": self = .debug(.lyricsWindowFullScreen(on: true))
            case "off": self = .debug(.lyricsWindowFullScreen(on: false))
            default: return nil
            }
        case ("debug", "/lyrics-window-preview"):
            switch value("size")?.lowercased() {
            case "full": self = .debug(.lyricsWindowPreview(mini: false))
            case "mini": self = .debug(.lyricsWindowPreview(mini: true))
            default: return nil
            }
        case ("debug", "/lyrics-window-resize"):
            var size: [Double?] = []
            for name in ["width", "height"] {
                guard let raw = value(name) else {
                    size.append(nil)
                    continue
                }
                guard let v = Double(raw), v.isFinite, v > 0 else { return nil }
                size.append(v)
            }
            self = .debug(.lyricsWindowResize(width: size[0], height: size[1]))
        case ("debug", "/rainbow"):
            let overlay = value("overlay").flatMap(Self.parseBool)
            let notch = value("notch").flatMap(Self.parseBool)
            let menuBar = value("menubar").flatMap(Self.parseBool)
            guard overlay != nil || notch != nil || menuBar != nil else { return nil }
            self = .debug(.rainbow(overlay: overlay, notch: notch, menuBar: menuBar))
        case ("debug", "/capture-hide"), ("debug", "/ad-hide"), ("debug", "/no-lyrics-hide"), ("debug", "/fullscreen-hide"):
            let overlay = value("overlay").flatMap(Self.parseBool)
            let notch = value("notch").flatMap(Self.parseBool)
            let mini = value("mini").flatMap(Self.parseBool)
            guard overlay != nil || notch != nil || mini != nil else { return nil }
            switch path {
            case "/capture-hide": self = .debug(.captureHide(overlay: overlay, notch: notch, mini: mini))
            case "/ad-hide": self = .debug(.adHide(overlay: overlay, notch: notch, mini: mini))
            case "/fullscreen-hide": self = .debug(.fullScreenHide(overlay: overlay, notch: notch, mini: mini))
            default: self = .debug(.noLyricsHide(overlay: overlay, notch: notch, mini: mini))
            }
        case ("debug", "/update-autoinstall"):
            if let raw = value("simulate")?.lowercased() {
                if raw == "off" {
                    self = .debug(.updateAutoInstall(.simulate(nil)))
                } else {
                    guard let simulation = UpdateAutoInstall.Simulation(rawValue: raw) else { return nil }
                    self = .debug(.updateAutoInstall(.simulate(simulation)))
                }
            } else if let raw = value("pending-hours") {
                guard let hours = Double(raw), hours.isFinite, (0...24 * 365).contains(hours) else { return nil }
                self = .debug(.updateAutoInstall(.pendingHours(hours)))
            } else if value("check").flatMap(Self.parseBool) == true {
                self = .debug(.updateAutoInstall(.check))
            } else if value("install").flatMap(Self.parseBool) == true {
                self = .debug(.updateAutoInstall(.install))
            } else if value("cancel").flatMap(Self.parseBool) == true {
                self = .debug(.updateAutoInstall(.cancel))
            } else if let raw = value("fake-install") {
                guard let fake = FakeInstall(rawValue: raw.lowercased()) else { return nil }
                self = .debug(.updateAutoInstall(.fakeInstall(fake)))
            } else if let raw = value("notify-available") {
                guard (1...40).contains(raw.count),
                      raw.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-") })
                else { return nil }
                self = .debug(.updateAutoInstall(.notifyAvailable(version: raw)))
            } else {
                return nil
            }
        case ("debug", "/update-notes"):
            if let raw = value("scroll")?.lowercased() {
                guard raw == "bottom" || raw == "top" else { return nil }
                self = .debug(.updateNotes(.scroll(toBottom: raw == "bottom")))
            } else if value("changelog").flatMap(Self.parseBool) == true {
                let language = value("lang")?.trimmingCharacters(in: .whitespaces) ?? ""
                self = .debug(.updateNotes(.changelog(language: language.isEmpty ? nil : language)))
            } else {
                return nil
            }
        case ("debug", "/update-source"):
            if let raw = value("set") {
                guard let preference = UpdateSource.Preference(rawValue: raw.lowercased()) else { return nil }
                self = .debug(.updateSource(.set(preference)))
            } else if let raw = value("fail") {
                guard let kinds = UpdateSourceDebug.kinds(raw) else { return nil }
                self = .debug(.updateSource(.fail(kinds)))
            } else if let raw = value("fail-download") {
                guard let kinds = UpdateSourceDebug.kinds(raw) else { return nil }
                self = .debug(.updateSource(.failDownload(kinds)))
            } else if let raw = value("retry-after") {
                if raw.lowercased() == "off" {
                    self = .debug(.updateSource(.retryAfter(nil)))
                } else {
                    guard let seconds = Int(raw), (1...86_400).contains(seconds) else { return nil }
                    self = .debug(.updateSource(.retryAfter(TimeInterval(seconds))))
                }
            } else if let raw = value("pretend-older") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.updateSource(.pretendOlder(on)))
            } else if let raw = value("pretend-background") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.updateSource(.pretendBackground(on)))
            } else if let raw = value("beta") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.updateSource(.beta(on)))
            } else if let raw = value("stall") {
                guard let kinds = UpdateSourceDebug.kinds(raw) else { return nil }
                self = .debug(.updateSource(.stall(kinds)))
            } else if let raw = value("fail-list") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.updateSource(.failList(on)))
            } else if let raw = value("decline-takeover") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.updateSource(.declineTakeover(on)))
            } else if let raw = value("region") {
                if raw.lowercased() == "off" {
                    self = .debug(.updateSource(.region(nil)))
                } else {
                    guard raw.count == 2, raw.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }) else { return nil }
                    self = .debug(.updateSource(.region(raw.uppercased())))
                }
            } else {
                return nil
            }
        case ("debug", "/no-lyrics-title"):
            let overlay = value("overlay").flatMap(Self.parseBool)
            let menuBar = value("menubar").flatMap(Self.parseBool)
            guard overlay != nil || menuBar != nil else { return nil }
            self = .debug(.noLyricsTitle(overlay: overlay, menuBar: menuBar))
        case ("debug", "/touchbar-typing"):
            switch value("state")?.lowercased() {
            case "on": self = .debug(.touchBarTyping(override: true))
            case "off": self = .debug(.touchBarTyping(override: false))
            case "auto": self = .debug(.touchBarTyping(override: nil))
            default: return nil
            }
        case ("debug", "/touchbar-front-app"):
            guard let raw = value("bundle"), !raw.isEmpty else { return nil }
            self = .debug(.touchBarFrontApp(override: raw.lowercased() == "auto" ? nil : raw))
        case ("debug", "/touchbar-collapse-apps"):
            guard let raw = value("bundles") else { return nil }
            let bundles = raw.isEmpty ? [] : raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard !bundles.contains(where: \.isEmpty) else { return nil }
            self = .debug(.touchBarCollapseApps(bundles: bundles))
        case ("debug", "/touchbar-pause-collapse"):
            let on = value("on").flatMap(Self.parseBool)
            var delaySecs: Int?
            if let raw = value("delay") {
                guard let secs = Int(raw), TouchBarAutoPresent.pauseCollapseDelayChoices.contains(secs) else { return nil }
                delaySecs = secs
            }
            guard on != nil || delaySecs != nil else { return nil }
            self = .debug(.touchBarPauseCollapse(on: on, delaySecs: delaySecs))
        case ("debug", "/touchbar-hide-collapse"):
            guard let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.touchBarHideCollapseKey(on: on))
        case ("debug", "/live-activity"):
            guard let act = LiveActivityDebug(offer: value("offer"), on: value("on"), act: value("act"), notice: value("notice"),
                                              card: value("card"), lines: value("lines"), pill: value("pill"), pillWidth: value("pill-width"),
                                              wave: value("wave"))
            else { return nil }
            self = .debug(.liveActivity(act))
        case ("debug", "/dock-progress"):
            guard let act = DockProgressDebug(on: value("on"), dock: value("dock"), lowPower: value("low-power"), render: value("render"))
            else { return nil }
            self = .debug(.dockProgress(act))
        case ("debug", "/touchbar-playing"):
            switch value("state")?.lowercased() {
            case "on": self = .debug(.touchBarPlaying(override: true))
            case "off": self = .debug(.touchBarPlaying(override: false))
            case "auto": self = .debug(.touchBarPlaying(override: nil))
            default: return nil
            }
        case ("debug", "/touchbar-more"):
            let open: Bool
            switch value("page")?.lowercased() {
            case "more": open = true
            case "lyrics": open = false
            default: return nil
            }
            let allItems: Bool
            switch value("items")?.lowercased() {
            case nil, "auto": allItems = false
            case "all": allItems = true
            default: return nil
            }
            self = .debug(.touchBarMorePage(open: open, allItems: open && allItems))
        case ("debug", "/touchbar-more-layout"):
            let widths = (value("width") ?? "").split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard (1...4).contains(widths.count),
                  widths.allSatisfy({ $0.map { (100...2200).contains($0) } ?? false }) else { return nil }
            self = .debug(.touchBarMoreLayout(widths: widths.compactMap { $0 }))
        case ("debug", "/manager-instrumental"):
            guard let key = value("key"), !key.isEmpty, let on = value("on").flatMap(Self.parseBool) else { return nil }
            self = .debug(.managerInstrumental(key: key, on: on))
        case ("debug", "/external-edit"):
            guard let key = value("key"), !key.isEmpty else { return nil }
            self = .debug(.externalEdit(key: key))
        case ("debug", "/onboarding-step"):
            guard let step = value("step").flatMap({ Self.onboardingStepNames[$0.lowercased()] }) else { return nil }
            self = .debug(.onboardingStep(step))
        case ("debug", "/manager-visibility"):
            switch value("state")?.lowercased() {
            case "visible": self = .debug(.managerVisibility(override: true))
            case "hidden": self = .debug(.managerVisibility(override: false))
            case "auto": self = .debug(.managerVisibility(override: nil))
            default: return nil
            }
        case ("debug", "/screen-lock"):
            switch value("state")?.lowercased() {
            case "locked": self = .debug(.screenLock(locked: true))
            case "unlocked": self = .debug(.screenLock(locked: false))
            default: return nil
            }
        case ("debug", "/transcript-follow"):
            if value("reveal").flatMap(Self.parseBool) == true { self = .debug(.transcriptFollowReveal); return }
            let on = value("on").flatMap(Self.parseBool), download = value("download").flatMap(Self.parseBool) ?? false
            guard on != nil || download else { return nil }
            self = .debug(.transcriptFollow(on: on, download: download))
        case ("debug", "/song-align"):
            guard let act = value("act").flatMap(SongAlignAct.init(queryValue:)) else { return nil }
            self = .debug(.songAlign(act))
        case ("debug", "/lock-veil"):
            let seconds = value("seconds").map(Int.init)
            if let seconds, seconds.map({ (1...120).contains($0) }) != true { return nil }
            switch value("state")?.lowercased() {
            case "locked": self = .debug(.lockVeil(.locked, seconds: seconds ?? nil))
            case "unlocked" where seconds == nil: self = .debug(.lockVeil(.unlocked, seconds: nil))
            case "auto" where seconds == nil: self = .debug(.lockVeil(.system, seconds: nil))
            default: return nil
            }
        case ("debug", "/screen-hidden"):
            switch value("state")?.lowercased() {
            case let state? where state == "hidden" || state == "visible":
                let seconds = value("seconds").map { Int($0) ?? 0 } ?? 60
                guard (1...600).contains(seconds) else { return nil }
                self = .debug(state == "hidden" ? .screenHidden(seconds: seconds) : .screenVisible(seconds: seconds))
            case "auto" where value("seconds") == nil: self = .debug(.screenHidden(seconds: nil))
            default: return nil
            }
        case ("debug", "/notch-lock-screen"):
            let states: [String: LockOverride] = ["locked": .locked, "unlocked": .unlocked, "auto": .system]
            let sessions: [String: LockOverride] = ["locked": .locked, "unlocked": .unlocked, "real": .system]
            let state = value("state").map { states[$0.lowercased()] }
            let session = value("session").map { sessions[$0.lowercased()] }
            // 带了却认不出的不认,两项都没带也不认。
            guard state != .some(nil), session != .some(nil), state != nil || session != nil else { return nil }
            self = .debug(.notchLockScreen(state: state ?? nil, session: session ?? nil))
        case ("debug", "/engine-alive"):
            switch value("state")?.lowercased() {
            case "present": self = .debug(.engineAlive(override: true))
            case "absent": self = .debug(.engineAlive(override: false))
            case "auto": self = .debug(.engineAlive(override: nil))
            default: return nil
            }
        case ("debug", "/engine-restart"): self = .debug(.engineRestart)
        case ("debug", "/discord-desktop"):
            let presenceText = value("presence")
            let presence = presenceText.flatMap(Self.parseBool)
            guard (presenceText == nil) == (presence == nil) else { return nil }
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.discordDesktop(as: nil, presence: presence))
            } else {
                let waiting: DiscordPresence.Waiting
                switch value("as")?.lowercased() {
                case "not-installed": waiting = .notInstalled
                case "not-running": waiting = .notRunning
                default: return nil
                }
                let delayMs = value("delay-ms").map { Int($0) } ?? 0
                guard let delayMs, (0...Self.maxDiscordDesktopDelayMs).contains(delayMs) else { return nil }
                self = .debug(.discordDesktop(as: waiting, delayMs: delayMs, presence: presence))
            }
        case ("debug", "/controls-withheld"):
            switch value("state")?.lowercased() {
            case "on": self = .debug(.controlsWithheld(override: true))
            case "off": self = .debug(.controlsWithheld(override: false))
            case "auto": self = .debug(.controlsWithheld(override: nil))
            default: return nil
            }
        case ("debug", "/player-commands"):
            switch value("blocked")?.lowercased() {
            case "auto": self = .debug(.playerCommands(blocked: nil))
            case "none": self = .debug(.playerCommands(blocked: []))
            case let list?:
                let names = list.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                let commands = names.compactMap(PlayerCommand.init(name:))
                guard commands.count == names.count else { return nil }
                self = .debug(.playerCommands(blocked: Set(commands)))
            default: return nil
            }
        case ("debug", "/engine-background-item"):
            switch value("state")?.lowercased() {
            case "disabled": self = .debug(.engineBackgroundItem(disabled: true))
            case "enabled": self = .debug(.engineBackgroundItem(disabled: false))
            case "auto": self = .debug(.engineBackgroundItem(disabled: nil))
            default: return nil
            }
        case ("debug", "/lastfm-status"):
            let key = value("key")?.lowercased()
            guard key == nil || key == "own" || key == "builtin" else { return nil }
            switch value("state")?.lowercased() {
            case "key-rejected": self = .debug(.lastfmStatus(keyRejected: true, key: key))
            case "revoked": self = .debug(.lastfmStatus(keyRejected: false))
            case "off": self = .debug(.lastfmStatus(keyRejected: nil))
            default: return nil
            }
        case ("debug", "/lastfm-retry"):
            if value("off") == "1" {
                self = .debug(.lastfmRetry(count: nil))
            } else {
                guard let count = value("count").flatMap(Int.init), (1...Self.maxLastfmRetryDebugCount).contains(count),
                      let minutes = value("minutes").flatMap(Int.init), (0...Self.maxLastfmRetryDebugMinutes).contains(minutes)
                else { return nil }
                self = .debug(.lastfmRetry(count: count, minutes: minutes))
            }
        case ("debug", "/lastfm-local-recent"):
            switch value("state")?.lowercased() {
            case "empty": self = .debug(.lastfmLocalRecent(.empty))
            case "pending":
                guard let count = value("count").flatMap(Int.init), (1...LastfmLocalRecent.perUserLimit).contains(count) else { return nil }
                self = .debug(.lastfmLocalRecent(.pending(count)))
            case "auto": self = .debug(.lastfmLocalRecent(nil))
            default: return nil
            }
        case ("debug", "/lastfm-backfill"):
            if let raw = value("list") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.lastfmBackfillList(on))
                break
            }
            switch value("state")?.lowercased() {
            case "pending":
                guard let count = value("count").flatMap(Int.init), (1...Self.maxLastfmBackfillDebugCount).contains(count) else { return nil }
                self = .debug(.lastfmBackfill(count: count))
            case "auto": self = .debug(.lastfmBackfill(count: nil))
            case "running": self = .debug(.lastfmBackfillProgress(lookingUp: false))
            case "lookup": self = .debug(.lastfmBackfillProgress(lookingUp: true))
            case "done": self = .debug(.lastfmBackfillResult(aborted: false))
            case "aborted": self = .debug(.lastfmBackfillResult(aborted: true))
            default: return nil
            }
        case ("debug", "/listenbrainz-link"):
            guard let state = value("state")?.lowercased() else { return nil }
            if state == "off" {
                self = .debug(.listenBrainzLink(nil))
            } else if let preview = ListenBrainzLinkPreview(rawValue: state) {
                self = .debug(.listenBrainzLink(preview))
            } else {
                return nil
            }
        case ("debug", "/account-save"):
            guard let state = value("state")?.lowercased() else { return nil }
            if state == "off" {
                self = .debug(.accountSave(nil))
            } else if let preview = AutosaveBarPreview(rawValue: state) {
                self = .debug(.accountSave(preview))
            } else {
                return nil
            }
        case ("debug", "/apply-status"):
            switch value("do")?.lowercased() {
            case "retry": self = .debug(.applyStatus(retry: true))
            case "dismiss": self = .debug(.applyStatus(retry: false))
            default: return nil
            }
        case ("debug", "/translation-service"):
            if value("off") == "1" {
                self = .debug(.translationService(nil))
                return
            }
            guard let service = value("service").flatMap(TranslationService.init(rawValue:)) else { return nil }
            let endpoint = value("endpoint")
            if let endpoint, !TranslationServicePreview.isLoopbackEndpoint(endpoint) { return nil }
            var state = TranslationServicePreview.State.saved
            if let raw = value("state") {
                guard let parsed = TranslationServicePreview.State(rawValue: raw) else { return nil }
                state = parsed
            }
            self = .debug(.translationService(TranslationServicePreview(service: service, state: state, endpoint: endpoint)))
        case ("debug", "/translation-llm"):
            var edit = TranslationLLMDebugEdit(endpoint: value("endpoint"), model: value("model"), key: value("key"))
            if let id = value("preset") {
                guard edit.endpoint == nil, let preset = TranslationLLM.presets.first(where: { $0.id == id }) else { return nil }
                edit.endpoint = preset.endpoint
            }
            guard edit.endpoint != nil || edit.model != nil || edit.key != nil else { return nil }
            self = .debug(.translationLLM(edit))
        case ("debug", "/listenbrainz-stats"):
            guard let state = value("state")?.lowercased() else { return nil }
            if state == "auto" {
                self = .debug(.listenBrainzStats(nil))
            } else if let preview = ListenBrainzStatsPreview(rawValue: state) {
                self = .debug(.listenBrainzStats(preview))
            } else {
                return nil
            }
        case ("debug", "/listening-source"):
            if value("off") == "1" {
                self = .debug(.listeningSource(source: "off", lastfm: "off", listenBrainz: "off"))
            } else {
                let source = value("source")?.lowercased()
                let lastfm = value("lastfm")?.lowercased()
                let listenBrainz = value("listenbrainz")?.lowercased()
                guard source != nil || lastfm != nil || listenBrainz != nil,
                      source.map({ Self.listeningSourceValues.contains($0) }) ?? true,
                      lastfm.map({ Self.listeningAccountValues.contains($0) }) ?? true,
                      listenBrainz.map({ Self.listeningAccountValues.contains($0) }) ?? true
                else { return nil }
                self = .debug(.listeningSource(source: source, lastfm: lastfm, listenBrainz: listenBrainz))
            }
        case ("debug", "/listenbrainz-retry"):
            if value("off") == "1" {
                self = .debug(.listenBrainzRetry(count: nil))
            } else {
                guard let count = value("count").flatMap(Int.init), (1...Self.maxLastfmRetryDebugCount).contains(count),
                      let minutes = value("minutes").flatMap(Int.init), (0...Self.maxLastfmRetryDebugMinutes).contains(minutes)
                else { return nil }
                self = .debug(.listenBrainzRetry(count: count, minutes: minutes))
            }
        case ("debug", "/listenbrainz-backfill"):
            if value("action")?.lowercased() == "run" {
                self = .debug(.listenBrainzBackfillRun)
                break
            }
            if let raw = value("list") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.listenBrainzBackfillList(on))
                break
            }
            switch value("state")?.lowercased() {
            case "auto": self = .debug(.listenBrainzBackfill(nil))
            case "running": self = .debug(.listenBrainzBackfill(.running))
            case "reading": self = .debug(.listenBrainzBackfill(.reading))
            case "lookup": self = .debug(.listenBrainzBackfill(.lookingUp))
            case "done": self = .debug(.listenBrainzBackfill(.done))
            case "aborted": self = .debug(.listenBrainzBackfill(.aborted))
            case "pending":
                guard let count = value("count").flatMap(Int.init), (0...ListenBrainzBackfillPreview.maxCount).contains(count) else { return nil }
                self = .debug(.listenBrainzBackfill(.pending(count: count)))
            default: return nil
            }
        case ("debug", "/listenbrainz-rebuild"):
            if let raw = value("off") {
                guard Self.parseBool(raw) == true else { return nil }
                self = .debug(.listenBrainzRebuildTiming(confirm: nil, interval: nil))
                break
            }
            if let from = value("from").flatMap(Int64.init), let to = value("to").flatMap(Int64.init) {
                guard from > 0, to >= from else { return nil }
                self = .debug(.listenBrainzRescan(from: from, to: to))
                break
            }
            guard let confirm = value("confirm").flatMap(Int.init), let interval = value("interval").flatMap(Int.init),
                  (0...172_800).contains(confirm), (0...172_800).contains(interval) else { return nil }
            self = .debug(.listenBrainzRebuildTiming(confirm: confirm, interval: interval))
        case ("debug", "/listenbrainz-lastfm-history"):
            guard let raw = value("state")?.lowercased() else { return nil }
            if raw == "auto" {
                self = .debug(.listenBrainzLastfmHistory(nil))
            } else if let preview = ListenBrainzLastfmHistoryPreview(rawValue: raw) {
                self = .debug(.listenBrainzLastfmHistory(preview))
            } else {
                return nil
            }
        case ("debug", "/listenbrainz-web-import"):
            guard let raw = value("state")?.lowercased() else { return nil }
            if raw == "auto" {
                self = .debug(.listenBrainzWebImport(nil))
            } else if let preview = ListenBrainzWebImportPreview(rawValue: raw) {
                self = .debug(.listenBrainzWebImport(preview))
            } else {
                return nil
            }
        case ("debug", "/listenbrainz-services"):
            guard let raw = value("spotify")?.lowercased() else { return nil }
            if raw == "auto" {
                self = .debug(.listenBrainzServices(nil))
            } else if let preview = ListenBrainzServicesPreview(rawValue: raw) {
                self = .debug(.listenBrainzServices(preview))
            } else {
                return nil
            }
        case ("debug", "/pending-listen"):
            if let raw = value("reveal") {
                guard let on = Self.parseBool(raw) else { return nil }
                self = .debug(.pendingListenReveal(on))
                break
            }
            guard let page = value("page").flatMap({ PendingListenPage(rawValue: $0.lowercased()) }),
                  let index = value("delete").flatMap({ Int($0) }), index >= 0 else { return nil }
            self = .debug(.pendingListenDelete(page: page, index: index))
        case ("debug", "/listenbrainz-delete"):
            guard let index = value("index").flatMap({ Int($0) }), index >= 0 else { return nil }
            self = .debug(.listenBrainzDelete(index: index, confirm: value("confirm").flatMap(Self.parseBool) ?? false))
        case ("debug", "/listenbrainz-love"):
            guard let state = value("state")?.lowercased() else { return nil }
            if state == "auto" {
                self = .debug(.listenBrainzLove(nil))
            } else if let preview = ListenBrainzLovePreview(rawValue: state) {
                self = .debug(.listenBrainzLove(preview))
            } else {
                return nil
            }
        case ("debug", "/listenbrainz-history"):
            guard let state = value("state")?.lowercased() else { return nil }
            if state == "auto" {
                self = .debug(.listenBrainzHistory(nil))
            } else if let s = ListenBrainzHistoryPreview.State(rawValue: state) {
                var progress = 0.4
                if let raw = value("progress") {
                    guard let p = Double(raw), (0...1).contains(p) else { return nil }
                    progress = p
                }
                self = .debug(.listenBrainzHistory(ListenBrainzHistoryPreview(state: s, progress: progress)))
            } else {
                return nil
            }
        case ("debug", "/stats-view"):
            guard let service = value("service")?.lowercased(), ["lastfm", "listenbrainz"].contains(service) else { return nil }
            let kind = value("kind"), period = value("period"), span = value("span"), detail = value("detail"), expand = value("expand")
            guard kind != nil || period != nil || span != nil || detail != nil || expand != nil,
                  kind.map({ ["artists", "albums", "tracks"].contains($0) }) ?? true,
                  period.map({ ["7day", "1month", "12month", "overall"].contains($0) }) ?? true,
                  span.map({ ["month", "year", "overall"].contains($0) }) ?? true,
                  detail.map({ ["hours", "regions", "none"].contains($0) }) ?? true
            else { return nil }
            self = .debug(.statsView(service: service, kind: kind, period: period, span: span, detail: detail, expand: expand))
        case ("debug", "/failure-beep"):
            switch value("mute") {
            case "1": self = .debug(.failureBeep(muted: true))
            case "0": self = .debug(.failureBeep(muted: false))
            default: return nil
            }
        case ("debug", "/listening-love"):
            switch value("toggle")?.lowercased() {
            case "current": self = .debug(.listeningLoveToggle(row: nil))
            case "row":
                guard let index = value("index").flatMap(Int.init), (0..<100).contains(index) else { return nil }
                self = .debug(.listeningLoveToggle(row: index))
            default: return nil
            }
        case ("debug", "/listenbrainz-recent-page"):
            guard let page = value("page").flatMap({ Int($0) }), page >= 1 else { return nil }
            self = .debug(.listenBrainzRecentPage(page: page))
        case ("debug", "/feature"):
            guard let key = value("key"), Self.isFeatureFileKey(key), let raw = value("value"), !raw.isEmpty else { return nil }
            self = .debug(.feature(key: key, value: raw))
        case ("debug", "/lastfm-server"):
            if value("off") == "1" {
                self = .debug(.lastfmServer(root: nil))
            } else {
                guard let root = value("root"), Self.isLoopbackRoot(root),
                      let user = value("user")?.trimmingCharacters(in: .whitespaces), !user.isEmpty else { return nil }
                self = .debug(.lastfmServer(root: root, user: user))
            }
        case ("debug", "/listen-sync"):
            guard let dir = value("dir").flatMap(ListenSyncDirection.init(rawValue:)) else { return nil }
            let action: ListenSyncDebugAction
            switch value("action")?.lowercased() {
            case "count": action = .count
            case "list": action = .list(true)
            case "close": action = .list(false)
            case "sync": action = .sync
            case "confirm": action = .confirm(true)
            case "cancel": action = .confirm(false)
            case "select":
                guard let source = value("source"), !source.isEmpty, let on = value("on").flatMap(Self.parseBool) else { return nil }
                action = .select(source: source, on: on)
            case "auto":
                guard let on = value("on").flatMap(Self.parseBool) else { return nil }
                action = .auto(on)
            case "auto-confirm": action = .confirmAuto(true)
            case "auto-cancel": action = .confirmAuto(false)
            case "auto-interval":
                if let raw = value("secs") {
                    guard let secs = Int(raw), secs > 0 else { return nil }
                    action = .autoInterval(secs)
                } else {
                    action = .autoInterval(nil)
                }
            case "auto-check": action = .autoCheck
            default: return nil
            }
            self = .debug(.listenSync(direction: dir, action: action))
        case ("debug", "/listen-import"):
            if let path = value("file") {
                guard path.hasPrefix("/") else { return nil }
                self = .debug(.listenImport(.open(path: path)))
                return
            }
            switch value("action")?.lowercased() {
            case "list": self = .debug(.listenImport(.list(true)))
            case "close": self = .debug(.listenImport(.list(false)))
            case "import": self = .debug(.listenImport(.start))
            case "stop": self = .debug(.listenImport(.stop))
            case "reset": self = .debug(.listenImport(.reset))
            default: return nil
            }
        case ("debug", "/listenbrainz-server"):
            if value("off") == "1" {
                self = .debug(.listenBrainzServer(root: nil))
            } else {
                guard let root = value("root"), Self.isLoopbackRoot(root),
                      let user = value("user")?.trimmingCharacters(in: .whitespaces), !user.isEmpty,
                      let token = value("token"), !token.isEmpty else { return nil }
                self = .debug(.listenBrainzServer(root: root, user: user, token: token))
            }
        case ("debug", "/lastfm-builtin"):
            switch value("state")?.lowercased() {
            case "rejected": self = .debug(.lastfmBuiltin(rejected: true))
            case "ok": self = .debug(.lastfmBuiltin(rejected: false))
            case "auto": self = .debug(.lastfmBuiltin(rejected: nil))
            default: return nil
            }
        case ("debug", "/lastfm-reads"):
            let key = value("key")?.lowercased()
            guard key == nil || key == "own" || key == "builtin" else { return nil }
            switch value("state")?.lowercased() {
            case "rejected": self = .debug(.lastfmReads(rejected: true, key: key))
            case "fallback": self = .debug(.lastfmReads(rejected: false, fallback: true))
            case "ok": self = .debug(.lastfmReads(rejected: false))
            case "auto": self = .debug(.lastfmReads(rejected: nil))
            default: return nil
            }
        case ("debug", "/lastfm-credentials"):
            switch value("state")?.lowercased() {
            case "none": self = .debug(.lastfmCredentials(hidden: true))
            case "auto": self = .debug(.lastfmCredentials(hidden: false))
            default: return nil
            }
        case ("debug", "/lastfm-builtin-pro"):
            let until = value("until")
            let ago = value("checked-days-ago")
            if let until, LastfmBuiltinProTerm.ymd(until) == nil { return nil }
            if until == nil, ago != nil { return nil }
            let days: Int
            if let ago {
                guard let n = Int(ago), (0...3650).contains(n) else { return nil }
                days = n
            } else {
                days = 0
            }
            switch value("state")?.lowercased() {
            case "pro": self = .debug(.lastfmBuiltinPro(pro: true, until: until, checkedDaysAgo: days))
            case "free" where until == nil: self = .debug(.lastfmBuiltinPro(pro: false))
            case "auto" where until == nil: self = .debug(.lastfmBuiltinPro(pro: nil))
            default: return nil
            }
        case ("debug", "/lastfm-unverifiable"):
            guard let action = value("action")?.lowercased(), ["submit", "dry-run", "refresh", "preview-left"].contains(action) else { return nil }
            self = .debug(.lastfmUnverifiable(action: action))
        case ("debug", "/lastfm-own-pro"):
            switch value("state")?.lowercased() {
            case "pro": self = .debug(.lastfmOwnPro(pro: true))
            case "free": self = .debug(.lastfmOwnPro(pro: false))
            case "auto": self = .debug(.lastfmOwnPro(pro: nil))
            default: return nil
            }
        case ("debug", "/lastfm-recent-page"):
            guard let page = value("page").flatMap({ Int($0) }), page >= 1 else { return nil }
            self = .debug(.lastfmRecentPage(page: page))
        case ("debug", "/lastfm-key-source"):
            switch value("state")?.lowercased() {
            case "builtin": self = .debug(.lastfmKeySource(builtin: true))
            case "own": self = .debug(.lastfmKeySource(builtin: false))
            case "auto": self = .debug(.lastfmKeySource(builtin: nil))
            default: return nil
            }
        case ("debug", "/lastfm-link"):
            switch value("state")?.lowercased() {
            case "disconnected": self = .debug(.lastfmLink(disconnected: true))
            case "auto": self = .debug(.lastfmLink(disconnected: false))
            default: return nil
            }
        case ("debug", "/lastfm-wizard"):
            if value("off").flatMap(Self.parseBool) == true {
                self = .debug(.lastfmWizardClose)
            } else {
                self = .debug(.lastfmWizard(editingKeys: value("keys").flatMap(Self.parseBool) ?? false))
            }
        case ("debug", "/settings-visibility"):
            switch value("state")?.lowercased() {
            case "visible": self = .debug(.settingsVisibility(override: true))
            case "hidden": self = .debug(.settingsVisibility(override: false))
            case "auto": self = .debug(.settingsVisibility(override: nil))
            default: return nil
            }
        case ("debug", "/seasonal"):
            if value("burst")?.lowercased() == "gold" {
                self = .debug(.seasonalGoldenBurst)
                return
            }
            if value("burst").flatMap(Self.parseBool) == true {
                self = .debug(.seasonalBurst)
                return
            }
            if let ornament = value("ornament")?.lowercased() {
                guard let act = SeasonalEasterEgg.OrnamentAct(rawValue: ornament) else { return nil }
                self = .debug(.seasonalOrnament(act))
                return
            }
            if let pile = value("pile")?.lowercased() {
                guard let act = SeasonalEasterEgg.PileAct(query: pile) else { return nil }
                self = .debug(.seasonalPile(act))
                return
            }
            if let festival = value("festival")?.lowercased() {
                switch festival {
                case "none": self = .debug(.seasonalFestival(override: .off))
                case "auto": self = .debug(.seasonalFestival(override: nil))
                default:
                    guard let known = SeasonalEasterEgg.Festival(rawValue: festival) else { return nil }
                    self = .debug(.seasonalFestival(override: .festival(known)))
                }
                return
            }
            switch value("christmas")?.lowercased() {
            case "on", "1": self = .debug(.seasonalChristmas(override: true))
            case "off", "0": self = .debug(.seasonalChristmas(override: false))
            case "auto": self = .debug(.seasonalChristmas(override: nil))
            default: return nil
            }
        case ("debug", "/touchbar-display"):
            guard let color = value("color").flatMap({ TouchBarLyricsColorMode(rawValue: $0.lowercased()) }) else { return nil }
            self = .debug(.touchBarDisplay(color: color))
        case ("debug", "/notch-lyrics-color"):
            guard let color = value("color").flatMap({ NotchLyricsColor(rawValue: $0.lowercased()) }) else { return nil }
            var hex: String?
            if let raw = value("hex"), raw.isEmpty {
                hex = ""
            } else if let raw = value("hex") {
                var digits = raw.uppercased()
                if digits.hasPrefix("#") { digits.removeFirst() }
                if digits.count == 6 { digits += "FF" }
                guard digits.count == 8, UInt32(digits, radix: 16) != nil else { return nil }
                hex = "#" + digits
            }
            self = .debug(.notchLyricsColor(color: color, hex: hex))
        case ("lastfm-auth-callback", _):
            self = .lastfmAuthCallback
        case ("confetti", ""), ("confetti", "/"):
            self = .confetti
        default:
            return nil
        }
    }

    /// 反向生成链接(「复制链接」、文档清单用),跟 `init(url:scheme:)` 互逆,selftest 逐条往返核对。
    public func url(scheme: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        switch self {
        case let .settings(path, check):
            components.host = "settings"
            components.path = path
            if check { components.queryItems = [URLQueryItem(name: "check", value: "1")] }
        case .lyricsManager:
            components.host = "lyrics-manager"
        case let .lyricsManagerSongVersions(key, showEvidence, compare):
            components.host = "lyrics-manager"
            components.path = "/song-versions"
            var items: [URLQueryItem] = []
            if let key { items.append(URLQueryItem(name: "key", value: key)) }
            if showEvidence { items.append(URLQueryItem(name: "evidence", value: "1")) }
            if let compare { items.append(URLQueryItem(name: "compare", value: compare)) }
            if !items.isEmpty { components.queryItems = items }
        case .lyricsWindow:
            components.host = "lyrics-window"
        case .lyricsWindowSearch:
            components.host = "lyrics-window"
            components.path = "/search"
        case .lyricsSearch:
            components.host = "lyrics-search"
        case .lyricsShare:
            components.host = "lyrics-share"
        case .whatsNew:
            components.host = "whats-new"
        case let .menuBarPanel(quick):
            components.host = "menubar-panel"
            if let quick { components.queryItems = [URLQueryItem(name: "quick", value: quick)] }
        case .menuBarMenu:
            components.host = "menubar-menu"
        case .onboarding:
            components.host = "onboarding"
        case let .action(action, on, step, expect):
            components.host = "action"
            components.path = "/" + action.linkName
            var items: [URLQueryItem] = []
            if let on { items.append(URLQueryItem(name: "on", value: on ? "1" : "0")) }
            if let step { items.append(URLQueryItem(name: "step", value: String(step))) }
            if let expect { items.append(URLQueryItem(name: "expect", value: expect)) }
            if !items.isEmpty { components.queryItems = items }
        case .copyLyricWithTranslation:
            components.host = "action"
            components.path = "/copy-lyric"
            components.queryItems = [URLQueryItem(name: "translation", value: "1")]
        case let .setSurfaces(overlay, notch, menuBar):
            components.host = "action"
            components.path = "/surfaces"
            components.queryItems = [("overlay", overlay), ("notch", notch), ("menubar", menuBar)].compactMap { name, on in
                on.map { URLQueryItem(name: name, value: $0 ? "1" : "0") }
            }
        case let .setLyricsOffset(ms):
            components.host = "action"
            components.path = "/lyrics-offset"
            components.queryItems = [URLQueryItem(name: "ms", value: String(ms))]
        case let .setPlayMode(mode, expect):
            components.host = "action"
            components.path = "/play-mode"
            components.queryItems = [URLQueryItem(name: "mode", value: Self.playModeNames.first { $0.value == mode }?.key)]
                + (expect.map { [URLQueryItem(name: "expect", value: $0)] } ?? [])
        case let .nowPlayingCallback(success):
            components.host = "x-callback-url"
            components.path = "/now-playing"
            if let success { components.queryItems = [URLQueryItem(name: "x-success", value: success.absoluteString)] }
        case let .debug(command):
            components.host = "debug"
            switch command {
            case let .snapshot(window):
                components.path = "/snapshot"
                components.queryItems = [URLQueryItem(name: "window", value: window)]
            case let .dragRegion(window):
                components.path = "/drag-region"
                components.queryItems = [URLQueryItem(name: "window", value: window)]
            case .state: components.path = "/state"
            case .screenGeometry: components.path = "/screen-geometry"
            case let .telemetryPreview(today):
                components.path = "/telemetry-preview"
                if today { components.queryItems = [URLQueryItem(name: "today", value: "1")] }
            case let .telemetryFirstDay(rehearsal):
                components.path = "/telemetry-first-day"
                if let rehearsal { components.queryItems = [URLQueryItem(name: rehearsal ? "begin" : "off", value: "1")] }
            case let .windowTime(hidden):
                components.path = "/window-time"
                if let hidden { components.queryItems = [URLQueryItem(name: "hidden", value: hidden ? "1" : "0")] }
            case .crash: components.path = "/crash"
            case let .playCountFamily(artist, title, counts):
                components.path = "/playcount-family"
                components.queryItems = [URLQueryItem(name: "artist", value: artist), URLQueryItem(name: "title", value: title)]
                    + (counts ? [URLQueryItem(name: "counts", value: "1")] : [])
            case let .appMove(source, destination, answer):
                components.path = "/app-move"
                var items: [URLQueryItem] = []
                if let source { items.append(URLQueryItem(name: "source", value: source)) }
                if let destination { items.append(URLQueryItem(name: "dest", value: destination)) }
                if let answer { items.append(URLQueryItem(name: "answer", value: answer ? "move" : "decline")) }
                components.queryItems = items.isEmpty ? nil : items
            case .diagnostics: components.path = "/diagnostics"
            case .checkpoint: components.path = "/checkpoint"
            case .restore: components.path = "/restore"
            case let .simulate(title, artist, album, duration, position, playing, ad, artworkPath, localFile, localFilePlayer, volume,
                               playingDuration, rate, lyricsPath):
                components.path = "/simulate"
                var items = [
                    URLQueryItem(name: "title", value: title), URLQueryItem(name: "artist", value: artist),
                    URLQueryItem(name: "album", value: album),
                ]
                if let duration { items.append(URLQueryItem(name: "duration", value: String(duration))) }
                items.append(URLQueryItem(name: "position", value: String(position)))
                items.append(URLQueryItem(name: "playing", value: playing ? "1" : "0"))
                if ad { items.append(URLQueryItem(name: "ad", value: "1")) }
                if let artworkPath { items.append(URLQueryItem(name: "artwork", value: artworkPath)) }
                if let localFile { items.append(URLQueryItem(name: "file", value: localFile)) }
                if let localFilePlayer { items.append(URLQueryItem(name: "file_player", value: localFilePlayer)) }
                if let volume { items.append(URLQueryItem(name: "volume", value: String(volume))) }
                if let playingDuration { items.append(URLQueryItem(name: "playing-duration", value: String(playingDuration))) }
                if let rate { items.append(URLQueryItem(name: "rate", value: String(rate))) }
                if let lyricsPath { items.append(URLQueryItem(name: "lyrics", value: lyricsPath)) }
                components.queryItems = items
            case .simulateIdle:
                components.path = "/simulate"
                components.queryItems = [URLQueryItem(name: "idle", value: "1")]
            case .simulateOff:
                components.path = "/simulate"
                components.queryItems = [URLQueryItem(name: "off", value: "1")]
            case .openPlayer:
                components.path = "/open-player"
            case let .toggleFavorite(expect):
                components.path = "/favorite"
                if let expect { components.queryItems = [URLQueryItem(name: "expect", value: expect)] }
            case let .idleResume(expect):
                components.path = "/idle-resume"
                if let expect { components.queryItems = [URLQueryItem(name: "expect", value: expect)] }
            case let .seek(seconds, expect):
                components.path = "/seek"
                components.queryItems = [URLQueryItem(name: "seconds", value: String(seconds))]
                    + (expect.map { [URLQueryItem(name: "expect", value: $0)] } ?? [])
            case let .volume(percent, expect):
                components.path = "/volume"
                components.queryItems = [URLQueryItem(name: "percent", value: String(percent))]
                    + (expect.map { [URLQueryItem(name: "expect", value: $0)] } ?? [])
            case let .notchVolume(up):
                components.path = "/notch-volume"
                components.queryItems = [URLQueryItem(name: "step", value: up ? "up" : "down")]
            case let .settingsSearch(query, hold):
                components.path = "/settings-search"
                components.queryItems = [URLQueryItem(name: "q", value: query)] + (hold.map { [URLQueryItem(name: "hold", value: String($0))] } ?? [])
            case let .hoverNote(query):
                components.path = "/hover-note"
                components.queryItems = [query.map { URLQueryItem(name: "q", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case let .forceHover(style):
                components.path = "/force-hover"
                components.queryItems = [style.map { URLQueryItem(name: "style", value: $0.rawValue) } ?? URLQueryItem(name: "off", value: "1")]
            case let .scrobbleHold(minutes, id, player):
                components.path = "/scrobble-hold"
                components.queryItems = [minutes > 0 ? URLQueryItem(name: "minutes", value: String(minutes)) : URLQueryItem(name: "off", value: "1")]
                if let id { components.queryItems?.append(URLQueryItem(name: "id", value: id)) }
                if let player { components.queryItems?.append(URLQueryItem(name: "player", value: player)) }
            case let .pushHold(minutes, id):
                components.path = "/push-hold"
                components.queryItems = [minutes > 0 ? URLQueryItem(name: "minutes", value: String(minutes)) : URLQueryItem(name: "off", value: "1")]
                if let id { components.queryItems?.append(URLQueryItem(name: "id", value: id)) }
            case let .scrobbleHoldParked(drop):
                components.path = "/scrobble-hold-parked"
                if let drop { components.queryItems = [URLQueryItem(name: "drop", value: drop)] }
            case let .editNotifyChannel(id):
                components.path = "/notify-channel"
                if let id { components.queryItems = [URLQueryItem(name: "id", value: id)] }
            case let .notifyPreview(id, kind):
                components.path = "/notify-preview"
                if let kind {
                    components.queryItems = [URLQueryItem(name: "id", value: id ?? ""), URLQueryItem(name: "kind", value: kind.rawValue)]
                } else {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
            case let .notifyTestResult(id):
                components.path = "/notify-test-result"
                components.queryItems = [id.map { URLQueryItem(name: "id", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case .saveConfig: components.path = "/config-save"
            case let .fullScreenGame(layer, quiet):
                components.path = "/fullscreen-game"
                components.queryItems = [layer.map { URLQueryItem(name: "layer", value: String($0)) } ?? URLQueryItem(name: "off", value: "1")]
                    + (quiet ? [URLQueryItem(name: "quiet", value: "1")] : [])
            case let .accessibilityAccess(snapshot):
                components.path = "/accessibility-access"
                components.queryItems = snapshot.map { snapshot in
                    [URLQueryItem(name: "scope", value: snapshot.scope.rawValue)]
                        + (snapshot.allowed.isEmpty ? []
                            : [URLQueryItem(name: "allowed", value: snapshot.allowed.sorted().joined(separator: ","))])
                } ?? [URLQueryItem(name: "off", value: "1")]
            case let .lyricsMiniPanel(on):
                components.path = "/lyrics-mini"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .positionHint(on):
                components.path = "/position-hint"
                if !on { components.queryItems = [URLQueryItem(name: "off", value: "1")] }
            case let .idlePreview(preview):
                components.path = "/idle-preview"
                guard let preview else {
                    components.queryItems = [URLQueryItem(name: "on", value: "0")]
                    break
                }
                var items = [URLQueryItem(name: "on", value: "1")]
                if let w = preview.width { items.append(URLQueryItem(name: "w", value: String(w))) }
                if let h = preview.height { items.append(URLQueryItem(name: "h", value: String(h))) }
                if let a = preview.appearance { items.append(URLQueryItem(name: "appearance", value: a)) }
                if let r = preview.recent { items.append(URLQueryItem(name: "recent", value: r)) }
                if !preview.artists { items.append(URLQueryItem(name: "artists", value: "0")) }
                if let t = preview.title {
                    items.append(URLQueryItem(name: "title", value: t))
                    if let a = preview.artist { items.append(URLQueryItem(name: "artist", value: a)) }
                    if let al = preview.album { items.append(URLQueryItem(name: "album", value: al)) }
                    if let at = preview.playedAt { items.append(URLQueryItem(name: "played", value: String(at))) }
                }
                components.queryItems = items
            case let .menuBarOccupancy(on, frontIsSelf):
                components.path = "/menubar-occupancy"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
                    + (frontIsSelf ? [URLQueryItem(name: "front", value: "self")] : [])
            case .releaseClosedWindows: components.path = "/release-closed-windows"
            case let .managerList(op):
                components.path = "/manager-list"
                components.queryItems = [URLQueryItem(name: "op", value: op)]
            case let .previewClick(delayMs, dy):
                components.path = "/preview-click"
                components.queryItems = [URLQueryItem(name: "delay", value: String(delayMs)), URLQueryItem(name: "dy", value: String(dy))]
            case let .mainThreadGaps(on, minMs):
                components.path = "/main-thread-gaps"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
                if let minMs { components.queryItems?.append(URLQueryItem(name: "min", value: String(minMs))) }
            case let .mainThreadStall(seconds, throttle, busy, lock, unrecovered):
                components.path = "/main-thread-stall"
                components.queryItems = [URLQueryItem(name: "seconds", value: String(seconds))]
                if let throttle { components.queryItems?.append(URLQueryItem(name: "throttle", value: throttle)) }
                if busy { components.queryItems?.append(URLQueryItem(name: "busy", value: "1")) }
                if lock { components.queryItems?.append(URLQueryItem(name: "lock", value: "1")) }
                if unrecovered { components.queryItems?.append(URLQueryItem(name: "unrecovered", value: "1")) }
            case let .panelLayout(json):
                components.path = "/panel-layout"
                if let json { components.queryItems = [URLQueryItem(name: "json", value: json)] }
            case let .panelDrag(from, to, via, inGallery):
                components.path = "/panel-drag"
                func text(_ p: CGPoint) -> String { "\(p.x),\(p.y)" }
                components.queryItems = [URLQueryItem(name: "from", value: text(from)), URLQueryItem(name: "to", value: text(to))]
                if !via.isEmpty { components.queryItems?.append(URLQueryItem(name: "via", value: via.map(text).joined(separator: ";"))) }
                if inGallery { components.queryItems?.append(URLQueryItem(name: "in", value: "gallery")) }
            case let .panelClick(at, inGallery):
                components.path = "/panel-click"
                components.queryItems = [URLQueryItem(name: "at", value: "\(at.x),\(at.y)")]
                if inGallery { components.queryItems?.append(URLQueryItem(name: "in", value: "gallery")) }
            case let .windowClick(window, at):
                components.path = "/window-click"
                components.queryItems = [URLQueryItem(name: "window", value: window), URLQueryItem(name: "at", value: "\(at.x),\(at.y)")]
            case let .windowKey(window, key, command):
                components.path = "/window-key"
                components.queryItems = [URLQueryItem(name: "window", value: window), URLQueryItem(name: "key", value: key)]
                if command { components.queryItems?.append(URLQueryItem(name: "cmd", value: "1")) }
            case let .panelScroll(at, dy, trackpad, steps):
                components.path = "/panel-scroll"
                components.queryItems = [URLQueryItem(name: "at", value: "\(at.x),\(at.y)"), URLQueryItem(name: "dy", value: "\(dy)")]
                if trackpad { components.queryItems?.append(URLQueryItem(name: "kind", value: "trackpad")) }
                if steps != 1 { components.queryItems?.append(URLQueryItem(name: "steps", value: String(steps))) }
            case let .panelPin(on):
                components.path = "/panel-pin"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .panelLook(unavailable, appearance):
                components.path = "/panel-look"
                var items: [URLQueryItem] = []
                if let unavailable { items.append(URLQueryItem(name: "unavailable", value: unavailable ? "1" : "0")) }
                if let appearance { items.append(URLQueryItem(name: "appearance", value: appearance)) }
                components.queryItems = items
            case let .starPrompt(state):
                components.path = "/star-prompt"
                components.queryItems = [URLQueryItem(name: "state", value: state?.rawValue ?? "auto")]
            case let .fillSweep(state):
                components.path = "/fill-sweep"
                components.queryItems = [URLQueryItem(name: "state", value: state?.rawValue ?? "auto")]
            case let .holdOpens(on):
                components.path = "/hold-opens"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .stall(ms):
                components.path = "/stall"
                components.queryItems = [URLQueryItem(name: "ms", value: String(ms))]
            case .milestonePreview: components.path = "/milestone-preview"
            case let .importLyrics(paths):
                components.path = "/import-lyrics"
                components.queryItems = paths.isEmpty ? nil : paths.map { URLQueryItem(name: "path", value: $0) }
            case let .importLyricsFolder(path):
                components.path = "/import-lyrics-folder"
                components.queryItems = [URLQueryItem(name: "path", value: path)]
            case .importLibrary: components.path = "/import-library"
            case let .managerDecision(key):
                components.path = "/manager-decision"
                components.queryItems = key.map { [URLQueryItem(name: "key", value: $0)] }
            case let .lyricsSearch(key):
                components.path = "/lyrics-search"
                components.queryItems = [URLQueryItem(name: "key", value: key)]
            case let .lyricsSearchMute(sources, hidesStored):
                components.path = "/lyrics-search-mute"
                var items = sources.map { URLQueryItem(name: "source", value: $0) }
                if hidesStored { items.append(URLQueryItem(name: "stored", value: "0")) }
                components.queryItems = items.isEmpty ? [URLQueryItem(name: "off", value: "1")] : items
            case let .lyricsSearchPad(count, rowDiff):
                components.path = "/lyrics-search-pad"
                components.queryItems = count == 0 ? [URLQueryItem(name: "off", value: "1")]
                    : [URLQueryItem(name: "count", value: String(count))] + (rowDiff ? [] : [URLQueryItem(name: "row-diff", value: "0")])
            case let .lyricsWriteback(step):
                components.path = "/lyrics-writeback"
                components.queryItems = [URLQueryItem(name: "step", value: step)]
            case let .importWatch(path):
                components.path = "/import-watch"
                components.queryItems = [path.map { URLQueryItem(name: "path", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case let .fontImport(path):
                components.path = "/font-import"
                components.queryItems = [URLQueryItem(name: "path", value: path)]
            case let .fontRemove(family):
                components.path = "/font-remove"
                components.queryItems = [URLQueryItem(name: "family", value: family)]
            case let .fontFamily(surface, family):
                components.path = "/font-family"
                components.queryItems = [URLQueryItem(name: "surface", value: surface), URLQueryItem(name: "family", value: family)]
            case let .reportingSwitchHint(bundleID):
                components.path = "/reporting-switch-hint"
                components.queryItems = [URLQueryItem(name: "bundle", value: bundleID)]
            case let .knockout(leg, on):
                components.path = "/knockout"
                components.queryItems = [URLQueryItem(name: "leg", value: leg.rawValue), URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .menuBarCenter(center, ignoreNotch, screen, hover, click):
                components.path = "/menubar-center"
                // 逐项 append:同一个表达式里 `+` 串起五个 `map ?? []`,CI 的编译器类型检查超时。
                var items: [URLQueryItem] = []
                if let center { items.append(URLQueryItem(name: "center", value: center ? "1" : "0")) }
                if let ignoreNotch { items.append(URLQueryItem(name: "ignore-notch", value: ignoreNotch ? "1" : "0")) }
                if let screen { items.append(URLQueryItem(name: "screen", value: screen)) }
                if let hover { items.append(URLQueryItem(name: "hover", value: hover ? "1" : "0")) }
                if let click { items.append(URLQueryItem(name: "click", value: click)) }
                components.queryItems = items
            case let .menuBarPopover(open):
                components.path = "/menubar-popover"
                components.queryItems = [open.map { URLQueryItem(name: "open", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case let .playerVariants(open):
                components.path = "/player-variants"
                components.queryItems = [open.map { URLQueryItem(name: "open", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case let .playerVariant(bundleID, on):
                components.path = "/player-variant"
                components.queryItems = [URLQueryItem(name: "id", value: bundleID), URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .playerVersionOverride(id, version):
                components.path = "/player-version"
                components.queryItems = id.map { [URLQueryItem(name: "id", value: $0), URLQueryItem(name: "version", value: version ?? "")] }
                    ?? [URLQueryItem(name: "off", value: "1")]
            case let .playerVersionPopover(id, action):
                components.path = "/player-version-popover"
                components.queryItems = id.map { id in
                    [URLQueryItem(name: "id", value: id)] + (action == .open ? [] : [URLQueryItem(name: "do", value: action.rawValue)])
                } ?? [URLQueryItem(name: "off", value: "1")]
            case let .browserExtensionCommand(bundleID, host, action, args):
                components.path = "/browser-ext-command"
                components.queryItems = [URLQueryItem(name: "id", value: bundleID), URLQueryItem(name: "host", value: host),
                                         URLQueryItem(name: "action", value: action)]
                    + (args.isEmpty ? [] : [URLQueryItem(name: "args", value: args)])
            case let .browserSelfTest(bundleID):
                components.path = "/browser-selftest"
                components.queryItems = [URLQueryItem(name: "id", value: bundleID)]
            case let .revealTab(bundleID, platformID):
                components.path = "/reveal-tab"
                components.queryItems = [URLQueryItem(name: "id", value: bundleID), URLQueryItem(name: "platform", value: platformID)]
            case let .browserPopover(bundleID, platformID):
                components.path = "/browser-popover"
                components.queryItems = bundleID.map { [URLQueryItem(name: "id", value: $0)] } ?? [URLQueryItem(name: "off", value: "1")]
                if bundleID != nil, let platformID { components.queryItems?.append(URLQueryItem(name: "platform", value: platformID)) }
            case let .browserPair(bundleID, platformID, on, untrust):
                components.path = "/browser-pair"
                components.queryItems = [URLQueryItem(name: "id", value: bundleID), URLQueryItem(name: "platform", value: platformID)]
                    + (on ? [] : [URLQueryItem(name: "off", value: "1")])
                    + (!on && untrust ? [URLQueryItem(name: "untrust", value: "1")] : [])
            case let .menuBarSlot(minWidth, room, reset, taller, raise):
                components.path = "/menubar-slot"
                func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
                var items: [URLQueryItem] = []
                if let minWidth { items.append(URLQueryItem(name: "min-width", value: number(minWidth))) }
                if let room { items.append(URLQueryItem(name: "room", value: number(room))) }
                if reset { items.append(URLQueryItem(name: "reset", value: "1")) }
                if let taller { items.append(URLQueryItem(name: "taller", value: number(taller))) }
                if let raise { items.append(URLQueryItem(name: "raise", value: number(raise))) }
                components.queryItems = items
            case let .menuBarDisplay(artwork, content, iconSize, iconStyle, hoverControls, secondary, alignment, iconAnimates,
                                     keepPaused, iconPosition, textColorHex, widthMode):
                components.path = "/menubar-display"
                var items: [URLQueryItem] = []
                if let artwork { items.append(URLQueryItem(name: "artwork", value: artwork ? "1" : "0")) }
                if let content { items.append(URLQueryItem(name: "content", value: content)) }
                if let iconSize { items.append(URLQueryItem(name: "icon-size", value: iconSize)) }
                if let iconStyle { items.append(URLQueryItem(name: "icon-style", value: iconStyle)) }
                if let hoverControls { items.append(URLQueryItem(name: "hover-controls", value: hoverControls ? "1" : "0")) }
                if let secondary { items.append(URLQueryItem(name: "secondary", value: secondary)) }
                if let alignment { items.append(URLQueryItem(name: "alignment", value: alignment)) }
                if let iconAnimates { items.append(URLQueryItem(name: "icon-animates", value: iconAnimates ? "1" : "0")) }
                if let keepPaused { items.append(URLQueryItem(name: "keep-paused", value: keepPaused ? "1" : "0")) }
                if let iconPosition { items.append(URLQueryItem(name: "icon-position", value: iconPosition)) }
                if let textColorHex { items.append(URLQueryItem(name: "text-color", value: String(textColorHex.drop { $0 == "#" }))) }
                if let widthMode { items.append(URLQueryItem(name: "width-mode", value: widthMode)) }
                components.queryItems = items
            case let .notchBehavior(collapse, hide, progressLine, allScreens, showLyrics, lyricRowFade, volumeKeyBanner, realAudio,
                                    placement, ignoreNotch, leftEar, rightEar, width, expandedWidth, earLyricsAlignment,
                                    lyricsLocation, showsEqualizer, equalizerEar, lyricsAlignment, quickActions):
                components.path = "/notch-behavior"
                var items: [URLQueryItem] = []
                if let collapse { items.append(URLQueryItem(name: "collapse-when-paused", value: collapse ? "1" : "0")) }
                if let hide { items.append(URLQueryItem(name: "hide-when-not-playing", value: hide ? "1" : "0")) }
                if let progressLine { items.append(URLQueryItem(name: "progress-line", value: progressLine.rawValue)) }
                if let allScreens { items.append(URLQueryItem(name: "all-screens", value: allScreens ? "1" : "0")) }
                if let showLyrics { items.append(URLQueryItem(name: "show-lyrics", value: showLyrics ? "1" : "0")) }
                if let lyricRowFade { items.append(URLQueryItem(name: "lyric-row-fade", value: lyricRowFade ? "1" : "0")) }
                if let volumeKeyBanner {
                    items.append(URLQueryItem(name: "volume-key-banner", value: volumeKeyBanner ? "1" : "0"))
                }
                if let realAudio { items.append(URLQueryItem(name: "real-audio", value: realAudio ? "1" : "0")) }
                if let placement { items.append(URLQueryItem(name: "lyrics", value: placement.rawValue)) }
                if let ignoreNotch { items.append(URLQueryItem(name: "ignore-notch", value: ignoreNotch ? "1" : "0")) }
                if let leftEar { items.append(URLQueryItem(name: "left-ear", value: leftEar)) }
                if let rightEar { items.append(URLQueryItem(name: "right-ear", value: rightEar)) }
                if let width { items.append(URLQueryItem(name: "width", value: String(width))) }
                if let expandedWidth { items.append(URLQueryItem(name: "expanded-width", value: String(expandedWidth))) }
                if let earLyricsAlignment { items.append(URLQueryItem(name: "ear-lyrics-align", value: earLyricsAlignment.rawValue)) }
                if let lyricsLocation { items.append(URLQueryItem(name: "lyrics-at", value: lyricsLocation.rawValue)) }
                if let showsEqualizer { items.append(URLQueryItem(name: "equalizer", value: showsEqualizer ? "1" : "0")) }
                if let equalizerEar { items.append(URLQueryItem(name: "equalizer-ear", value: equalizerEar)) }
                if let lyricsAlignment { items.append(URLQueryItem(name: "lyrics-align", value: lyricsAlignment)) }
                if let quickActions { items.append(URLQueryItem(name: "quick-actions", value: quickActions ? "1" : "0")) }
                components.queryItems = items
            case let .moveWindow(title, x, y, width, height):
                components.path = "/move-window"
                components.queryItems = [URLQueryItem(name: "title", value: title),
                                         URLQueryItem(name: "x", value: String(x)), URLQueryItem(name: "y", value: String(y))]
                    + [width.map { URLQueryItem(name: "w", value: String($0)) },
                       height.map { URLQueryItem(name: "h", value: String($0)) }].compactMap { $0 }
            case let .windowAppearance(title, mode):
                components.path = "/window-appearance"
                components.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "mode", value: mode)]
            case let .windowScroll(title, to):
                components.path = "/window-scroll"
                components.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "to", value: String(to))]
            case let .overlayLayout(width, lineChange, nextLine, overflow, arrangement, showNext, romanizationGap, translationGap, nextGap):
                components.path = "/overlay-layout"
                var items: [URLQueryItem] = []
                if let width { items.append(URLQueryItem(name: "width", value: String(width))) }
                if let lineChange { items.append(URLQueryItem(name: "line-change", value: lineChange ? "1" : "0")) }
                if let nextLine { items.append(URLQueryItem(name: "next-line", value: String(nextLine))) }
                if let overflow { items.append(URLQueryItem(name: "overflow", value: overflow.rawValue)) }
                if let arrangement { items.append(URLQueryItem(name: "next-arrangement", value: arrangement.rawValue)) }
                if let showNext { items.append(URLQueryItem(name: "show-next", value: showNext ? "1" : "0")) }
                if let romanizationGap { items.append(URLQueryItem(name: "romanization-gap", value: String(romanizationGap))) }
                if let translationGap { items.append(URLQueryItem(name: "translation-gap", value: String(translationGap))) }
                if let nextGap { items.append(URLQueryItem(name: "next-gap", value: String(nextGap))) }
                components.queryItems = items
            case let .overlayText(opacity, color, stroke, strokeWidth):
                components.path = "/overlay-text"
                var items: [URLQueryItem] = []
                if let opacity { items.append(URLQueryItem(name: "opacity", value: String(opacity))) }
                if let color { items.append(URLQueryItem(name: "color", value: color)) }
                if let stroke { items.append(URLQueryItem(name: "stroke", value: stroke ? "1" : "0")) }
                if let strokeWidth { items.append(URLQueryItem(name: "stroke-width", value: strokeWidth.rawValue)) }
                components.queryItems = items
            case let .overlayControls(options):
                components.path = "/overlay-controls"
                var items: [URLQueryItem] = []
                if let show = options.show { items.append(URLQueryItem(name: "show", value: show ? "1" : "0")) }
                if let hover = options.hover { items.append(URLQueryItem(name: "hover", value: hover.rawValue)) }
                if let adjust = options.adjust { items.append(URLQueryItem(name: "adjust", value: adjust ? "1" : "0")) }
                if let favorite = options.favorite { items.append(URLQueryItem(name: "favorite", value: favorite.rawValue)) }
                if options.notice { items.append(URLQueryItem(name: "notice", value: "1")) }
                if let follow = options.follow { items.append(URLQueryItem(name: "follow", value: follow ? "1" : "0")) }
                if let theme = options.theme { items.append(URLQueryItem(name: "theme", value: theme)) }
                if let backdrop = options.backdrop { items.append(URLQueryItem(name: "backdrop", value: backdrop.rawValue)) }
                components.queryItems = items
            case let .overlayHover(spot, fade, opacity, keep, trigger):
                components.path = "/overlay-hover"
                components.queryItems = [spot.map { URLQueryItem(name: "at", value: $0.rawValue) },
                                         fade.map { URLQueryItem(name: "fade", value: $0 ? "1" : "0") },
                                         opacity.map { URLQueryItem(name: "opacity", value: String($0)) },
                                         keep ? URLQueryItem(name: "keep", value: "1") : nil,
                                         trigger.map { URLQueryItem(name: "trigger", value: $0.rawValue) }].compactMap { $0 }
            case let .overlayPlace(mode, nextScreen):
                components.path = "/overlay-place"
                components.queryItems = [mode.map { URLQueryItem(name: "mode", value: $0.rawValue) },
                                         nextScreen ? URLQueryItem(name: "screen", value: "next") : nil].compactMap { $0 }
            case let .overlayDrag(step, dx, dy, movesPointer):
                components.path = "/overlay-drag"
                components.queryItems = [URLQueryItem(name: "state", value: step.rawValue),
                                         dx == 0 ? nil : URLQueryItem(name: "dx", value: String(dx)),
                                         dy == 0 ? nil : URLQueryItem(name: "dy", value: String(dy)),
                                         movesPointer ? nil : URLQueryItem(name: "pointer", value: "0")].compactMap { $0 }
            case let .notchStyle(style, expanded):
                components.path = "/notch-style"
                components.queryItems = (style.map { [URLQueryItem(name: "style", value: $0)] } ?? [])
                    + (expanded.map { [URLQueryItem(name: "expanded", value: $0)] } ?? [])
            case let .notchQuickActions(layout):
                components.path = "/notch-quick-actions"
                components.queryItems = [URLQueryItem(name: "layout", value: layout)]
            case let .notchHeader(artwork, title, artist, album):
                components.path = "/notch-header"
                components.queryItems = [("artwork", artwork), ("title", title), ("artist", artist), ("album", album)]
                    .compactMap { name, on in on.map { URLQueryItem(name: name, value: $0 ? "1" : "0") } }
            case let .notchIdleLast(state):
                components.path = "/notch-idle-last"
                components.queryItems = [URLQueryItem(name: "state", value: state)]
            case let .notchQuickEdit(command):
                components.path = "/notch-quick-edit"
                components.queryItems = command.queryItems
            case let .notchSoundPanel(command):
                components.path = "/notch-sound-panel"
                components.queryItems = command.queryItems
            case .notchToggleLyrics: components.path = "/notch-toggle-lyrics"
            case let .notchPopover(open):
                components.path = "/notch-popover"
                components.queryItems = [open.map { URLQueryItem(name: "open", value: $0) } ?? URLQueryItem(name: "off", value: "1")]
            case let .notchPreset(apply, save, delete, restore):
                components.path = "/notch-preset"
                var items: [URLQueryItem] = []
                if let apply { items.append(URLQueryItem(name: "apply", value: apply)) }
                if let save { items.append(URLQueryItem(name: "save", value: save)) }
                if let delete { items.append(URLQueryItem(name: "delete", value: delete)) }
                if restore { items.append(URLQueryItem(name: "restore", value: "1")) }
                components.queryItems = items
            case let .notchPresetHover(target):
                components.path = "/notch-preset"
                components.queryItems = [URLQueryItem(name: "hover", value: target ?? "off")]
            case let .notchPresetPointer(target, inside):
                components.path = "/notch-preset"
                components.queryItems = [URLQueryItem(name: inside ? "pointer-enter" : "pointer-exit", value: target)]
            case let .labsWriteback(auto, overwrite):
                components.path = "/labs-writeback"
                components.queryItems = (auto.map { [URLQueryItem(name: "auto", value: $0 ? "1" : "0")] } ?? [])
                    + (overwrite.map { [URLQueryItem(name: "overwrite", value: $0 ? "1" : "0")] } ?? [])
            case let .lyricPlugins(enabled):
                components.path = "/lyric-plugins"
                components.queryItems = [URLQueryItem(name: "enabled", value: enabled ? "1" : "0")]
            case let .lyricPluginsStatus(file, engineRunning, off):
                components.path = "/lyric-plugins-status"
                components.queryItems = off ? [URLQueryItem(name: "off", value: "1")]
                    : (file.map { [URLQueryItem(name: "file", value: $0)] } ?? [])
                        + (engineRunning.map { [URLQueryItem(name: "engine", value: $0 ? "1" : "0")] } ?? [])
            case let .lyricPluginAdd(file, result, folder):
                components.path = "/lyric-plugin-add"
                components.queryItems = [URLQueryItem(name: "file", value: file)]
                    + (result.map { [URLQueryItem(name: "result", value: $0)] } ?? [])
                    + (folder.map { [URLQueryItem(name: "folder", value: $0)] } ?? [])
            case let .lyricPluginCheckUpdate(id, file):
                components.path = "/lyric-plugin-check-update"
                components.queryItems = [URLQueryItem(name: "id", value: id)]
                    + (file.map { [URLQueryItem(name: "file", value: $0)] } ?? [])
            case let .lyricPluginTest(id, result):
                components.path = "/lyric-plugin-test"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "result", value: result)]
            case let .lyricPluginDelete(id, count):
                components.path = "/lyric-plugin-delete"
                components.queryItems = [URLQueryItem(name: "id", value: id)]
                    + (count.map { [URLQueryItem(name: "count", value: String($0))] } ?? [])
            case let .lyricPluginRemove(id, purge):
                components.path = "/lyric-plugin-remove"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "purge", value: purge ? "1" : "0")]
            case let .lyricPluginSwitch(id, on):
                components.path = "/lyric-plugin-switch"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .lyricPluginIndependent(id, on):
                components.path = "/lyric-plugin-independent"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .lyricPluginAutoUpdate(on):
                components.path = "/lyric-plugin-auto-update"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .lyricPluginAutoCheck(id, file):
                components.path = "/lyric-plugin-auto-check"
                components.queryItems = [URLQueryItem(name: "id", value: id)]
                    + (file.map { [URLQueryItem(name: "file", value: $0)] } ?? [])
            case let .lyricPluginUpdateAge(id, seconds):
                components.path = "/lyric-plugin-update-age"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "seconds", value: String(seconds))]
            case let .lyricPluginLoopback(on):
                components.path = "/lyric-plugin-loopback"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .lyricPluginUpdateSpacing(seconds):
                components.path = "/lyric-plugin-update-spacing"
                components.queryItems = [seconds.map { URLQueryItem(name: "seconds", value: String($0)) } ?? URLQueryItem(name: "off", value: "1")]
            case let .lyricPluginFolder(id, path):
                components.path = "/lyric-plugin-folder"
                components.queryItems = [URLQueryItem(name: "id", value: id),
                                         path.map { URLQueryItem(name: "path", value: $0) } ?? URLQueryItem(name: "clear", value: "1")]
            case let .lyricPluginSetting(id, name, value):
                components.path = "/lyric-plugin-setting"
                components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "name", value: name),
                                         value.map { URLQueryItem(name: "value", value: $0) } ?? URLQueryItem(name: "clear", value: "1")]
            case let .lyricsSourceOrder(mode, move, to):
                components.path = "/lyrics-source-order"
                var items: [URLQueryItem] = []
                if let mode { items.append(URLQueryItem(name: "mode", value: mode)) }
                if let move { items.append(URLQueryItem(name: "move", value: move)) }
                if let to { items.append(URLQueryItem(name: "to", value: String(to))) }
                components.queryItems = items
            case let .translationModels(action):
                components.path = "/translation-models"
                switch action {
                case let .expand(on, all):
                    components.queryItems = [URLQueryItem(name: "expand", value: on ? "1" : "0")]
                        + (all.map { [URLQueryItem(name: "all", value: $0 ? "1" : "0")] } ?? [])
                case let .download(code): components.queryItems = [URLQueryItem(name: "download", value: code)]
                case let .cancel(code): components.queryItems = [URLQueryItem(name: "cancel", value: code)]
                case let .remove(code): components.queryItems = [URLQueryItem(name: "remove", value: code)]
                }
            case let .notchPreview(state):
                components.path = "/notch-preview"
                components.queryItems = [URLQueryItem(name: "state", value: state)]
            case let .notchLyricList(on, lines, secondary):
                components.path = "/notch-lyric-list"
                var items: [URLQueryItem] = []
                if let on { items.append(URLQueryItem(name: "on", value: on ? "1" : "0")) }
                if let lines { items.append(URLQueryItem(name: "lines", value: String(lines))) }
                if let secondary { items.append(URLQueryItem(name: "secondary", value: secondary.rawValue)) }
                components.queryItems = items
            case let .notchIsland(simulation):
                components.path = "/notch-island"
                if let simulation {
                    var items = [URLQueryItem(name: "width", value: String(Double(simulation.width))),
                                 URLQueryItem(name: "height", value: String(Double(simulation.height))),
                                 URLQueryItem(name: "menubar", value: String(Double(simulation.menuBarHeight)))]
                    if !simulation.floats { items.append(URLQueryItem(name: "float", value: "0")) }
                    if simulation.drop > 0 { items.append(URLQueryItem(name: "drop", value: String(Double(simulation.drop)))) }
                    if let screenID = simulation.screenID { items.append(URLQueryItem(name: "screen", value: screenID)) }
                    components.queryItems = items
                } else {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
            case let .notchLook(show, lyrics, width):
                components.path = "/notch-look"
                var items = [URLQueryItem(name: "show", value: show)]
                if let lyrics { items.append(URLQueryItem(name: "lyrics", value: lyrics.rawValue)) }
                if let width { items.append(URLQueryItem(name: "width", value: String(width))) }
                components.queryItems = items
            case let .notchPassThrough(x, y):
                components.path = "/notch-pass-through"
                components.queryItems = [URLQueryItem(name: "x", value: String(x)), URLQueryItem(name: "y", value: String(y))]
            case let .notchTap(x, y):
                components.path = "/notch-tap"
                components.queryItems = [URLQueryItem(name: "x", value: String(x)), URLQueryItem(name: "y", value: String(y))]
            case let .notchPointer(x, y):
                components.path = "/notch-pointer"
                components.queryItems = [URLQueryItem(name: "x", value: String(x)), URLQueryItem(name: "y", value: String(y))]
            case .notchPassThroughOff:
                components.path = "/notch-pass-through"
                components.queryItems = [URLQueryItem(name: "off", value: "1")]
            case let .notchOcclusion(visible):
                components.path = "/notch-occlusion"
                components.queryItems = [URLQueryItem(name: "state", value: visible.map { $0 ? "visible" : "hidden" } ?? "auto")]
            case let .spaceRecover(force):
                components.path = "/space-recover"
                if force { components.queryItems = [URLQueryItem(name: "force", value: "1")] }
            case let .notchHover(path, stepSecs):
                components.path = "/notch-hover"
                components.queryItems = [
                    URLQueryItem(name: "path", value: path.map { "\(String(Double($0.x))),\(String(Double($0.y)))" }.joined(separator: ";")),
                    URLQueryItem(name: "step", value: String(stepSecs)),
                ]
            case .notchHoverOff:
                components.path = "/notch-hover"
                components.queryItems = [URLQueryItem(name: "off", value: "1")]
            case let .notchHint(key):
                components.path = "/notch-hint"
                components.queryItems = key.map { [URLQueryItem(name: "key", value: $0)] }
            case let .wordFormatSwitch(state, format, done, total, removing):
                components.path = "/word-format-switch"
                var items = [URLQueryItem(name: "state", value: state)]
                if let format { items.append(URLQueryItem(name: "format", value: format)) }
                if let done { items.append(URLQueryItem(name: "done", value: String(done))) }
                if let total { items.append(URLQueryItem(name: "total", value: String(total))) }
                if !removing.isEmpty { items.append(URLQueryItem(name: "remove", value: removing.joined(separator: ","))) }
                components.queryItems = items
            case let .japaneseReading(style):
                components.path = "/japanese-reading"
                components.queryItems = [URLQueryItem(name: "style", value: style.rawValue)]
            case let .readingPosition(position):
                components.path = "/reading-position"
                components.queryItems = [URLQueryItem(name: "position", value: position.rawValue)]
            case let .overlayKaraoke(on):
                components.path = "/overlay-karaoke"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .lyricsWindowControls(percent, draft):
                components.path = "/lyrics-window-controls"
                let text = percent == percent.rounded() ? String(Int(percent)) : String(percent)
                components.queryItems = [URLQueryItem(name: "percent", value: text)]
                if draft { components.queryItems?.append(URLQueryItem(name: "draft", value: "1")) }
            case let .lyricsWindowTitleSize(percent, draft):
                components.path = "/lyrics-window-title-size"
                let text = percent == percent.rounded() ? String(Int(percent)) : String(percent)
                components.queryItems = [URLQueryItem(name: "percent", value: text)]
                if draft { components.queryItems?.append(URLQueryItem(name: "draft", value: "1")) }
            case let .lyricsWindowTypesetting(values, draft):
                components.path = "/lyrics-window-typesetting"
                components.queryItems = LyricsWindowListTuning.Item.allCases.compactMap { item in
                    values[item].map { v in
                        URLQueryItem(name: item.rawValue, value: v == v.rounded() ? String(Int(v)) : String(v))
                    }
                }
                if draft { components.queryItems?.append(URLQueryItem(name: "draft", value: "1")) }
            case let .lyricsWindowStyle(textColor, miniLayout):
                components.path = "/lyrics-window-style"
                components.queryItems = [textColor.map { URLQueryItem(name: "text-color", value: $0.rawValue) },
                                         miniLayout.map { URLQueryItem(name: "mini-layout", value: $0.rawValue) }].compactMap { $0 }
            case let .lyricsWindowBackground(mode, color):
                components.path = "/lyrics-window-background"
                components.queryItems = [mode.map { URLQueryItem(name: "mode", value: $0.rawValue) },
                                         color.map { URLQueryItem(name: "color", value: String($0.dropFirst())) }].compactMap { $0 }
            case let .wallpaperLuma(path, delayMs):
                components.path = "/wallpaper-luma"
                if let path {
                    components.queryItems = [URLQueryItem(name: "path", value: path)]
                    if delayMs > 0 { components.queryItems?.append(URLQueryItem(name: "delay-ms", value: String(delayMs))) }
                } else {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
            case let .lyricsWindowSubLines(values):
                components.path = "/lyrics-window-sublines"
                components.queryItems = LyricsWindowSubLines.Item.allCases.compactMap { item in
                    values[item].map { URLQueryItem(name: item.rawValue, value: item.queryValue(stored: $0)) }
                }
            case let .lyricsWindowPointer(inside):
                components.path = "/lyrics-window-pointer"
                components.queryItems = [URLQueryItem(name: "inside", value: inside ? "1" : "0")]
            case let .motionCover(on):
                components.path = "/motion-cover"
                if let on { components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")] }
            case let .lyricsWindowActionMenu(open):
                components.path = "/lyrics-window-action-menu"
                components.queryItems = [URLQueryItem(name: "open", value: open ? "1" : "0")]
            case let .lyricsWindowHistory(open):
                components.path = "/lyrics-window-history"
                components.queryItems = [URLQueryItem(name: "open", value: open ? "1" : "0")]
            case let .lyricsWindowCharts(open, kind, period):
                components.path = "/lyrics-window-charts"
                var items = [URLQueryItem(name: "open", value: open ? "1" : "0")]
                if let kind { items.append(URLQueryItem(name: "kind", value: kind)) }
                if let period { items.append(URLQueryItem(name: "period", value: period)) }
                components.queryItems = items
            case let .playCountBreakdown(uts):
                components.path = "/play-count-breakdown"
                components.queryItems = [uts.map { URLQueryItem(name: "uts", value: String($0)) } ?? URLQueryItem(name: "off", value: "1")]
            case let .lyricsWindowTrafficHover(x, y):
                components.path = "/lyrics-window-traffic-hover"
                components.queryItems = [URLQueryItem(name: "x", value: String(x)), URLQueryItem(name: "y", value: String(y))]
            case .lyricsWindowTrafficHoverOff:
                components.path = "/lyrics-window-traffic-hover"
                components.queryItems = [URLQueryItem(name: "off", value: "1")]
            case let .lyricsWindowTrafficHoverLegacy(on):
                components.path = "/lyrics-window-traffic-hover"
                components.queryItems = [URLQueryItem(name: "legacy", value: on ? "1" : "0")]
            case let .lyricsWindowKey(override):
                components.path = "/lyrics-window-key"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "on" : "off" } ?? "auto")]
            case let .lyricsWindowFullScreen(on):
                components.path = "/lyrics-window-fullscreen"
                components.queryItems = [URLQueryItem(name: "state", value: on ? "on" : "off")]
            case let .lyricsWindowPreview(mini):
                components.path = "/lyrics-window-preview"
                components.queryItems = [URLQueryItem(name: "size", value: mini ? "mini" : "full")]
            case let .lyricsWindowResize(width, height):
                components.path = "/lyrics-window-resize"
                let items = [("width", width), ("height", height)].compactMap { name, v in
                    v.map { URLQueryItem(name: name, value: String($0)) }
                }
                components.queryItems = items.isEmpty ? nil : items
            case let .rainbow(overlay, notch, menuBar):
                components.path = "/rainbow"
                var items: [URLQueryItem] = []
                if let overlay { items.append(URLQueryItem(name: "overlay", value: overlay ? "1" : "0")) }
                if let notch { items.append(URLQueryItem(name: "notch", value: notch ? "1" : "0")) }
                if let menuBar { items.append(URLQueryItem(name: "menubar", value: menuBar ? "1" : "0")) }
                components.queryItems = items
            case let .captureHide(overlay, notch, mini), let .adHide(overlay, notch, mini), let .noLyricsHide(overlay, notch, mini),
                 let .fullScreenHide(overlay, notch, mini):
                switch command {
                case .captureHide: components.path = "/capture-hide"
                case .adHide: components.path = "/ad-hide"
                case .fullScreenHide: components.path = "/fullscreen-hide"
                default: components.path = "/no-lyrics-hide"
                }
                var items: [URLQueryItem] = []
                if let overlay { items.append(URLQueryItem(name: "overlay", value: overlay ? "1" : "0")) }
                if let notch { items.append(URLQueryItem(name: "notch", value: notch ? "1" : "0")) }
                if let mini { items.append(URLQueryItem(name: "mini", value: mini ? "1" : "0")) }
                components.queryItems = items
            case let .updateAutoInstall(action):
                components.path = "/update-autoinstall"
                switch action {
                case let .simulate(simulation):
                    components.queryItems = [URLQueryItem(name: "simulate", value: simulation?.rawValue ?? "off")]
                case let .pendingHours(hours):
                    components.queryItems = [URLQueryItem(name: "pending-hours", value: String(hours))]
                case .check: components.queryItems = [URLQueryItem(name: "check", value: "1")]
                case .install: components.queryItems = [URLQueryItem(name: "install", value: "1")]
                case .cancel: components.queryItems = [URLQueryItem(name: "cancel", value: "1")]
                case let .fakeInstall(fake): components.queryItems = [URLQueryItem(name: "fake-install", value: fake.rawValue)]
                case let .notifyAvailable(version): components.queryItems = [URLQueryItem(name: "notify-available", value: version)]
                }
            case let .updateNotes(action):
                components.path = "/update-notes"
                switch action {
                case let .scroll(toBottom):
                    components.queryItems = [URLQueryItem(name: "scroll", value: toBottom ? "bottom" : "top")]
                case let .changelog(language):
                    components.queryItems = [URLQueryItem(name: "changelog", value: "1")]
                        + (language.map { [URLQueryItem(name: "lang", value: $0)] } ?? [])
                }
            case let .updateSource(action):
                components.path = "/update-source"
                switch action {
                case let .set(preference): components.queryItems = [URLQueryItem(name: "set", value: preference.rawValue)]
                case let .fail(kinds): components.queryItems = [URLQueryItem(name: "fail", value: UpdateSourceDebug.kindsValue(kinds))]
                case let .failDownload(kinds):
                    components.queryItems = [URLQueryItem(name: "fail-download", value: UpdateSourceDebug.kindsValue(kinds))]
                case let .region(code): components.queryItems = [URLQueryItem(name: "region", value: code ?? "off")]
                case let .retryAfter(seconds):
                    components.queryItems = [URLQueryItem(name: "retry-after", value: seconds.map { String(Int($0)) } ?? "off")]
                case let .pretendOlder(on): components.queryItems = [URLQueryItem(name: "pretend-older", value: on ? "1" : "0")]
                case let .pretendBackground(on):
                    components.queryItems = [URLQueryItem(name: "pretend-background", value: on ? "1" : "0")]
                case let .beta(on): components.queryItems = [URLQueryItem(name: "beta", value: on ? "1" : "0")]
                case let .stall(kinds): components.queryItems = [URLQueryItem(name: "stall", value: UpdateSourceDebug.kindsValue(kinds))]
                case let .failList(on): components.queryItems = [URLQueryItem(name: "fail-list", value: on ? "1" : "0")]
                case let .declineTakeover(on):
                    components.queryItems = [URLQueryItem(name: "decline-takeover", value: on ? "1" : "0")]
                }
            case let .noLyricsTitle(overlay, menuBar):
                components.path = "/no-lyrics-title"
                var items: [URLQueryItem] = []
                if let overlay { items.append(URLQueryItem(name: "overlay", value: overlay ? "1" : "0")) }
                if let menuBar { items.append(URLQueryItem(name: "menubar", value: menuBar ? "1" : "0")) }
                components.queryItems = items
            case let .touchBarDisplay(color):
                components.path = "/touchbar-display"
                components.queryItems = [URLQueryItem(name: "color", value: color.rawValue)]
            case let .notchLyricsColor(color, hex):
                components.path = "/notch-lyrics-color"
                var items = [URLQueryItem(name: "color", value: color.rawValue)]
                if let hex { items.append(URLQueryItem(name: "hex", value: String(hex.dropFirst()))) }
                components.queryItems = items
            case let .touchBarTyping(override):
                components.path = "/touchbar-typing"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "on" : "off" } ?? "auto")]
            case let .touchBarFrontApp(override):
                components.path = "/touchbar-front-app"
                components.queryItems = [URLQueryItem(name: "bundle", value: override ?? "auto")]
            case let .touchBarCollapseApps(bundles):
                components.path = "/touchbar-collapse-apps"
                components.queryItems = [URLQueryItem(name: "bundles", value: bundles.joined(separator: ","))]
            case let .touchBarPauseCollapse(on, delaySecs):
                components.path = "/touchbar-pause-collapse"
                var items: [URLQueryItem] = []
                if let delaySecs { items.append(URLQueryItem(name: "delay", value: String(delaySecs))) }
                if let on { items.append(URLQueryItem(name: "on", value: on ? "1" : "0")) }
                components.queryItems = items
            case let .touchBarHideCollapseKey(on):
                components.path = "/touchbar-hide-collapse"
                components.queryItems = [URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .liveActivity(act):
                components.path = "/live-activity"
                components.queryItems = [URLQueryItem(name: act.query.name, value: act.query.value)]
            case let .dockProgress(act):
                components.path = "/dock-progress"
                components.queryItems = [URLQueryItem(name: act.query.name, value: act.query.value)]
            case let .touchBarPlaying(override):
                components.path = "/touchbar-playing"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "on" : "off" } ?? "auto")]
            case let .touchBarMorePage(open, allItems):
                components.path = "/touchbar-more"
                components.queryItems = [URLQueryItem(name: "page", value: open ? "more" : "lyrics")]
                    + (allItems ? [URLQueryItem(name: "items", value: "all")] : [])
            case let .touchBarMoreLayout(widths):
                components.path = "/touchbar-more-layout"
                components.queryItems = [URLQueryItem(name: "width", value: widths.map { String(format: "%g", $0) }
                    .joined(separator: ","))]
            case let .managerInstrumental(key, on):
                components.path = "/manager-instrumental"
                components.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "on", value: on ? "1" : "0")]
            case let .externalEdit(key):
                components.path = "/external-edit"
                components.queryItems = [URLQueryItem(name: "key", value: key)]
            case let .managerVisibility(override):
                components.path = "/manager-visibility"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "visible" : "hidden" } ?? "auto")]
            case let .settingsVisibility(override):
                components.path = "/settings-visibility"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "visible" : "hidden" } ?? "auto")]
            case let .seasonalChristmas(override):
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "christmas", value: override.map { $0 ? "on" : "off" } ?? "auto")]
            case let .seasonalFestival(override):
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "festival", value: SeasonalEasterEgg.Forced.queryValue(override))]
            case .seasonalBurst:
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "burst", value: "1")]
            case .seasonalGoldenBurst:
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "burst", value: "gold")]
            case let .seasonalOrnament(act):
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "ornament", value: act.rawValue)]
            case let .seasonalPile(act):
                components.path = "/seasonal"
                components.queryItems = [URLQueryItem(name: "pile", value: act.queryValue)]
            case let .screenLock(locked):
                components.path = "/screen-lock"
                components.queryItems = [URLQueryItem(name: "state", value: locked ? "locked" : "unlocked")]
            case let .transcriptFollow(on, download):
                components.path = "/transcript-follow"
                components.queryItems = (on.map { [URLQueryItem(name: "on", value: $0 ? "1" : "0")] } ?? [])
                    + (download ? [URLQueryItem(name: "download", value: "1")] : [])
            case let .songAlign(act):
                components.path = "/song-align"
                components.queryItems = [URLQueryItem(name: "act", value: act.queryValue)]
            case .transcriptFollowReveal:
                components.path = "/transcript-follow"
                components.queryItems = [URLQueryItem(name: "reveal", value: "1")]
            case let .lockVeil(state, seconds):
                components.path = "/lock-veil"
                components.queryItems = [URLQueryItem(name: "state", value: state == .locked ? "locked" : state == .unlocked ? "unlocked" : "auto")]
                    + (seconds.map { [URLQueryItem(name: "seconds", value: String($0))] } ?? [])
            case let .screenHidden(seconds):
                components.path = "/screen-hidden"
                components.queryItems = [URLQueryItem(name: "state", value: seconds == nil ? "auto" : "hidden")]
                if let seconds { components.queryItems?.append(URLQueryItem(name: "seconds", value: String(seconds))) }
            case let .screenVisible(seconds):
                components.path = "/screen-hidden"
                components.queryItems = [URLQueryItem(name: "state", value: "visible"), URLQueryItem(name: "seconds", value: String(seconds))]
            case let .notchLockScreen(state, session):
                components.path = "/notch-lock-screen"
                func item(_ name: String, _ value: LockOverride?, system: String) -> [URLQueryItem] {
                    value.map { [URLQueryItem(name: name, value: $0.locked.map { $0 ? "locked" : "unlocked" } ?? system)] } ?? []
                }
                components.queryItems = item("state", state, system: "auto") + item("session", session, system: "real")
            case .engineRestart:
                components.path = "/engine-restart"
            case let .engineAlive(override):
                components.path = "/engine-alive"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "present" : "absent" } ?? "auto")]
            case let .discordDesktop(waiting, delayMs, presence):
                components.path = "/discord-desktop"
                switch waiting {
                case .notInstalled?: components.queryItems = [URLQueryItem(name: "as", value: "not-installed")]
                case .notRunning?: components.queryItems = [URLQueryItem(name: "as", value: "not-running")]
                case .connecting?, nil: components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
                if waiting != nil, delayMs > 0 { components.queryItems?.append(URLQueryItem(name: "delay-ms", value: String(delayMs))) }
                if let presence { components.queryItems?.append(URLQueryItem(name: "presence", value: presence ? "1" : "0")) }
            case let .controlsWithheld(override):
                components.path = "/controls-withheld"
                components.queryItems = [URLQueryItem(name: "state", value: override.map { $0 ? "on" : "off" } ?? "auto")]
            case let .playerCommands(blocked):
                components.path = "/player-commands"
                let list = blocked.map { $0.isEmpty ? "none" : $0.map(\.name).sorted().joined(separator: ",") } ?? "auto"
                components.queryItems = [URLQueryItem(name: "blocked", value: list)]
            case let .engineBackgroundItem(disabled):
                components.path = "/engine-background-item"
                components.queryItems = [URLQueryItem(name: "state", value: disabled.map { $0 ? "disabled" : "enabled" } ?? "auto")]
            case let .lastfmStatus(keyRejected, key):
                components.path = "/lastfm-status"
                components.queryItems = [URLQueryItem(name: "state", value: keyRejected.map { $0 ? "key-rejected" : "revoked" } ?? "off")]
                if keyRejected == true, let key { components.queryItems?.append(URLQueryItem(name: "key", value: key)) }
            case let .lastfmRetry(count, minutes):
                components.path = "/lastfm-retry"
                components.queryItems = count.map {
                    [URLQueryItem(name: "count", value: String($0)), URLQueryItem(name: "minutes", value: String(minutes))]
                } ?? [URLQueryItem(name: "off", value: "1")]
            case let .lastfmLocalRecent(preview):
                components.path = "/lastfm-local-recent"
                switch preview {
                case .empty: components.queryItems = [URLQueryItem(name: "state", value: "empty")]
                case .pending(let n):
                    components.queryItems = [URLQueryItem(name: "state", value: "pending"), URLQueryItem(name: "count", value: String(n))]
                case nil: components.queryItems = [URLQueryItem(name: "state", value: "auto")]
                }
            case let .lastfmBackfill(count):
                components.path = "/lastfm-backfill"
                components.queryItems = count.map {
                    [URLQueryItem(name: "state", value: "pending"), URLQueryItem(name: "count", value: String($0))]
                } ?? [URLQueryItem(name: "state", value: "auto")]
            case let .lastfmBackfillProgress(lookingUp):
                components.path = "/lastfm-backfill"
                components.queryItems = [URLQueryItem(name: "state", value: lookingUp ? "lookup" : "running")]
            case let .lastfmBackfillResult(aborted):
                components.path = "/lastfm-backfill"
                components.queryItems = [URLQueryItem(name: "state", value: aborted ? "aborted" : "done")]
            case let .lastfmBackfillList(on):
                components.path = "/lastfm-backfill"
                components.queryItems = [URLQueryItem(name: "list", value: on ? "1" : "0")]
            case let .listenBrainzLink(preview):
                components.path = "/listenbrainz-link"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "off")]
            case let .accountSave(preview):
                components.path = "/account-save"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "off")]
            case let .applyStatus(retry):
                components.path = "/apply-status"
                components.queryItems = [URLQueryItem(name: "do", value: retry ? "retry" : "dismiss")]
            case let .translationService(preview):
                components.path = "/translation-service"
                if let preview {
                    components.queryItems = [URLQueryItem(name: "service", value: preview.service.rawValue),
                                             URLQueryItem(name: "state", value: preview.state.rawValue)]
                        + (preview.endpoint.map { [URLQueryItem(name: "endpoint", value: $0)] } ?? [])
                } else {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
            case let .translationLLM(edit):
                components.path = "/translation-llm"
                components.queryItems = [("endpoint", edit.endpoint), ("model", edit.model), ("key", edit.key)]
                    .compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
            case let .listenBrainzStats(preview):
                components.path = "/listenbrainz-stats"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "auto")]
            case let .listeningSource(source, lastfm, listenBrainz):
                components.path = "/listening-source"
                if source == "off", lastfm == "off", listenBrainz == "off" {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                } else {
                    components.queryItems = [("source", source), ("lastfm", lastfm), ("listenbrainz", listenBrainz)]
                        .compactMap { name, v in v.map { URLQueryItem(name: name, value: $0) } }
                }
            case let .listenBrainzRetry(count, minutes):
                components.path = "/listenbrainz-retry"
                components.queryItems = count.map {
                    [URLQueryItem(name: "count", value: String($0)), URLQueryItem(name: "minutes", value: String(minutes))]
                } ?? [URLQueryItem(name: "off", value: "1")]
            case let .listenBrainzBackfill(preview):
                components.path = "/listenbrainz-backfill"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.state ?? "auto")]
                if case let .pending(count) = preview {
                    components.queryItems?.append(URLQueryItem(name: "count", value: String(count)))
                }
            case .listenBrainzBackfillRun:
                components.path = "/listenbrainz-backfill"
                components.queryItems = [URLQueryItem(name: "action", value: "run")]
            case let .listenBrainzBackfillList(on):
                components.path = "/listenbrainz-backfill"
                components.queryItems = [URLQueryItem(name: "list", value: on ? "1" : "0")]
            case let .listenBrainzRebuildTiming(confirm, interval):
                components.path = "/listenbrainz-rebuild"
                if let confirm, let interval {
                    components.queryItems = [URLQueryItem(name: "confirm", value: String(confirm)),
                                             URLQueryItem(name: "interval", value: String(interval))]
                } else {
                    components.queryItems = [URLQueryItem(name: "off", value: "1")]
                }
            case let .listenBrainzRescan(from, to):
                components.path = "/listenbrainz-rebuild"
                components.queryItems = [URLQueryItem(name: "from", value: String(from)), URLQueryItem(name: "to", value: String(to))]
            case let .listenBrainzLastfmHistory(preview):
                components.path = "/listenbrainz-lastfm-history"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "auto")]
            case let .listenBrainzServices(preview):
                components.path = "/listenbrainz-services"
                components.queryItems = [URLQueryItem(name: "spotify", value: preview?.rawValue ?? "auto")]
            case let .listenBrainzWebImport(preview):
                components.path = "/listenbrainz-web-import"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "auto")]
            case let .listenBrainzLove(preview):
                components.path = "/listenbrainz-love"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.rawValue ?? "auto")]
            case let .pendingListenReveal(on):
                components.path = "/pending-listen"
                components.queryItems = [URLQueryItem(name: "reveal", value: on ? "1" : "0")]
            case let .pendingListenDelete(page, index):
                components.path = "/pending-listen"
                components.queryItems = [URLQueryItem(name: "page", value: page.rawValue), URLQueryItem(name: "delete", value: String(index))]
            case let .listenBrainzDelete(index, confirm):
                components.path = "/listenbrainz-delete"
                components.queryItems = [URLQueryItem(name: "index", value: String(index))]
                    + (confirm ? [URLQueryItem(name: "confirm", value: "1")] : [])
            case let .listenBrainzHistory(preview):
                components.path = "/listenbrainz-history"
                components.queryItems = [URLQueryItem(name: "state", value: preview?.state.rawValue ?? "auto")]
                if let preview, preview.state == .paging {
                    components.queryItems?.append(URLQueryItem(name: "progress", value: String(preview.progress)))
                }
            case let .statsView(service, kind, period, span, detail, expand):
                components.path = "/stats-view"
                components.queryItems = [("service", service), ("kind", kind), ("period", period), ("span", span), ("detail", detail),
                                         ("expand", expand)]
                    .compactMap { name, v in v.map { URLQueryItem(name: name, value: $0) } }
            case let .failureBeep(muted):
                components.path = "/failure-beep"
                components.queryItems = [URLQueryItem(name: "mute", value: muted ? "1" : "0")]
            case let .listeningLoveToggle(row):
                components.path = "/listening-love"
                components.queryItems = row.map { [URLQueryItem(name: "toggle", value: "row"), URLQueryItem(name: "index", value: String($0))] }
                    ?? [URLQueryItem(name: "toggle", value: "current")]
            case let .listenBrainzRecentPage(page):
                components.path = "/listenbrainz-recent-page"
                components.queryItems = [URLQueryItem(name: "page", value: String(page))]
            case let .feature(key, value):
                components.path = "/feature"
                components.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "value", value: value)]
            case let .lastfmServer(root, user):
                components.path = "/lastfm-server"
                components.queryItems = root.map { [URLQueryItem(name: "root", value: $0), URLQueryItem(name: "user", value: user)] }
                    ?? [URLQueryItem(name: "off", value: "1")]
            case let .listenSync(direction, action):
                components.path = "/listen-sync"
                var items = [URLQueryItem(name: "dir", value: direction.rawValue)]
                switch action {
                case .count: items.append(URLQueryItem(name: "action", value: "count"))
                case let .list(on): items.append(URLQueryItem(name: "action", value: on ? "list" : "close"))
                case .sync: items.append(URLQueryItem(name: "action", value: "sync"))
                case let .confirm(on): items.append(URLQueryItem(name: "action", value: on ? "confirm" : "cancel"))
                case let .select(source, on):
                    items += [URLQueryItem(name: "action", value: "select"), URLQueryItem(name: "source", value: source),
                              URLQueryItem(name: "on", value: on ? "1" : "0")]
                case let .auto(on):
                    items += [URLQueryItem(name: "action", value: "auto"), URLQueryItem(name: "on", value: on ? "1" : "0")]
                case let .confirmAuto(on): items.append(URLQueryItem(name: "action", value: on ? "auto-confirm" : "auto-cancel"))
                case let .autoInterval(secs):
                    items.append(URLQueryItem(name: "action", value: "auto-interval"))
                    if let secs { items.append(URLQueryItem(name: "secs", value: String(secs))) }
                case .autoCheck: items.append(URLQueryItem(name: "action", value: "auto-check"))
                }
                components.queryItems = items
            case let .listenImport(action):
                components.path = "/listen-import"
                switch action {
                case let .open(path): components.queryItems = [URLQueryItem(name: "file", value: path)]
                case let .list(on): components.queryItems = [URLQueryItem(name: "action", value: on ? "list" : "close")]
                case .start: components.queryItems = [URLQueryItem(name: "action", value: "import")]
                case .stop: components.queryItems = [URLQueryItem(name: "action", value: "stop")]
                case .reset: components.queryItems = [URLQueryItem(name: "action", value: "reset")]
                }
            case let .listenBrainzServer(root, user, token):
                components.path = "/listenbrainz-server"
                components.queryItems = root.map {
                    [URLQueryItem(name: "root", value: $0), URLQueryItem(name: "user", value: user), URLQueryItem(name: "token", value: token)]
                } ?? [URLQueryItem(name: "off", value: "1")]
            case let .lastfmBuiltin(rejected):
                components.path = "/lastfm-builtin"
                components.queryItems = [URLQueryItem(name: "state", value: rejected.map { $0 ? "rejected" : "ok" } ?? "auto")]
            case let .lastfmReads(rejected, key, fallback):
                components.path = "/lastfm-reads"
                let state = rejected == false && fallback ? "fallback" : rejected.map { $0 ? "rejected" : "ok" } ?? "auto"
                components.queryItems = [URLQueryItem(name: "state", value: state)]
                if rejected == true, let key { components.queryItems?.append(URLQueryItem(name: "key", value: key)) }
            case let .lastfmCredentials(hidden):
                components.path = "/lastfm-credentials"
                components.queryItems = [URLQueryItem(name: "state", value: hidden ? "none" : "auto")]
            case let .lastfmBuiltinPro(pro, until, checkedDaysAgo):
                components.path = "/lastfm-builtin-pro"
                components.queryItems = [URLQueryItem(name: "state", value: pro.map { $0 ? "pro" : "free" } ?? "auto")]
                if pro == true, let until {
                    components.queryItems?.append(URLQueryItem(name: "until", value: until))
                    if checkedDaysAgo != 0 {
                        components.queryItems?.append(URLQueryItem(name: "checked-days-ago", value: String(checkedDaysAgo)))
                    }
                }
            case let .lastfmOwnPro(pro):
                components.path = "/lastfm-own-pro"
                components.queryItems = [URLQueryItem(name: "state", value: pro.map { $0 ? "pro" : "free" } ?? "auto")]
            case let .lastfmUnverifiable(action):
                components.path = "/lastfm-unverifiable"
                components.queryItems = [URLQueryItem(name: "action", value: action)]
            case let .lastfmRecentPage(page):
                components.path = "/lastfm-recent-page"
                components.queryItems = [URLQueryItem(name: "page", value: String(page))]
            case let .lastfmKeySource(builtin):
                components.path = "/lastfm-key-source"
                components.queryItems = [URLQueryItem(name: "state", value: builtin.map { $0 ? "builtin" : "own" } ?? "auto")]
            case let .lastfmLink(disconnected):
                components.path = "/lastfm-link"
                components.queryItems = [URLQueryItem(name: "state", value: disconnected ? "disconnected" : "auto")]
            case let .lastfmWizard(editingKeys):
                components.path = "/lastfm-wizard"
                if editingKeys { components.queryItems = [URLQueryItem(name: "keys", value: "1")] }
            case .lastfmWizardClose:
                components.path = "/lastfm-wizard"
                components.queryItems = [URLQueryItem(name: "off", value: "1")]
            case let .onboardingStep(step):
                components.path = "/onboarding-step"
                components.queryItems = [URLQueryItem(name: "step", value: Self.onboardingStepNames.first { $0.value == step }?.key)]
            }
        case .lastfmAuthCallback:
            components.host = "lastfm-auth-callback"
        case .confetti:
            components.host = "confetti"
        }
        return components.url
    }

    /// 链接带了 `background=1`(认法同 `on=`):开窗时不激活 App,窗口摆到最前但不抢键盘焦点。只对开窗类有意义,
    /// 别的链接带了也不影响什么。
    public static func wantsBackground(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name.lowercased() == "background" }?.value.flatMap(parseBool) ?? false
    }

    /// 链接带了 `invisible=1`(认法同 `on=`):隐身开窗,含 `background=1` 的全部效果,另把开出来的窗口压到墙纸后面。
    /// 只对开窗类有意义,别的链接带了当后台开窗。
    public static func wantsInvisible(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name.lowercased() == "invisible" }?.value.flatMap(parseBool) ?? false
    }

    /// x-callback 的回传地址先按 scheme 挡掉网页、文件、脚本这几类(解析时用):任何网页都能拉起 `lyrimuse://`,回传给
    /// 网页,网页就能读到用户正在听什么。过了这一步还要看本机由谁来开(`isCallbackTarget(_:handler:browsers:)`)。
    public static func isCallbackCandidate(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !nonCallbackSchemes.contains(scheme)
    }

    /// 回传前的最后一道:这个地址本机得有 App 来开(`handler`),而且那个 App 不是浏览器(`browsers` = 能开 http / https
    /// 的那些 App)。浏览器自己的私有 scheme(`x-safari-https` 之类)会被它转成网页打开,按开它的 App 判,不按名单判:
    /// 用户装的自动化工具不用一个个登记。
    public static func isCallbackTarget(_ url: URL, handler: URL?, browsers: Set<URL>) -> Bool {
        guard isCallbackCandidate(url), let handler else { return false }
        return !browsers.contains(handler.standardizedFileURL)
    }

    /// 回传地址不收的 scheme:网页、文件、脚本,和 `lyrimuse` 自己(回传给自己会再触发一次)。
    static let nonCallbackSchemes: Set<String> = [
        "http", "https", "file", "ftp", "javascript", "data", "about", "blob", "lyrimuse",
    ]

    /// 回传时附在 `x-success` 后面的参数(歌名 / 歌手 / 专辑 / 当前这句 / 播放器 / 在不在放)。保留 `x-success` 自带的参数。
    public static func callbackURL(_ base: URL, title: String, artist: String, album: String, lyric: String,
                                   player: String, playing: Bool) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "title", value: title), URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "album", value: album), URLQueryItem(name: "lyric", value: lyric),
            URLQueryItem(name: "player", value: player), URLQueryItem(name: "playing", value: playing ? "1" : "0"),
        ]
        return components.url
    }

    static let notchHoverDefaultStepSecs = 0.03
    static let notchHoverStepRange = 0.005...1.0
    static let notchHoverMaxPoints = 400

    /// `debug/notch-hover` 的 `path`:`x,y;x,y;…`,至少一点、至多 `notchHoverMaxPoints` 点,有一点不是有限数就整条不认。
    static func parseHoverPath(_ raw: String) -> [CGPoint]? {
        let pairs = raw.split(separator: ";", omittingEmptySubsequences: true)
        guard !pairs.isEmpty, pairs.count <= notchHoverMaxPoints else { return nil }
        var points: [CGPoint] = []
        for pair in pairs {
            let parts = pair.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(parts[1].trimmingCharacters(in: .whitespaces)), x.isFinite, y.isFinite else { return nil }
            points.append(CGPoint(x: x, y: y))
        }
        return points
    }

    /// `debug/onboarding-step` 的步骤名。
    public static let onboardingStepNames: [String: OnboardingStep] = [
        "welcome": .welcome, "players": .playerChoice, "browser": .browserPairing,
        "background": .background, "display": .displayMode, "notch-style": .notchStyle, "done": .done,
    ]

    /// `debug/lyrics-window-charts` 认的种类、时段,同 App 的 `ListeningChartKind` / `ListeningChartPeriod` 的 rawValue。
    static let chartKinds: Set<String> = ["tracks", "albums", "artists"]
    static let chartPeriods: Set<String> = ["7day", "1month", "12month", "overall"]

    /// `on=` 认 1 / 0、true / false、on / off(大小写不敏感),别的当没带。
    static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "1", "true", "on", "yes": return true
        case "0", "false", "off", "no": return false
        default: return nil
        }
    }
}

extension LyrimuseDeepLink {
    /// `debug/panel-scroll` 一步的位移上限(行或 pt)和连滚的步数上限。
    static let maxPanelScrollDelta: Double = 200
    static let maxPanelScrollSteps = 60

    /// 面板调试深链里的一个点:`x,y`(面板窗口内的点坐标)。
    static func panelPoint(_ text: Substring) -> CGPoint? {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
    }
}
