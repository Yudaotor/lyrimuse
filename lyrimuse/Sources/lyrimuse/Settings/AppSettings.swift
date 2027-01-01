import Combine
import Foundation
import LyrimuseCore
import SwiftUI
import AppKit

// 灵动岛卡片的四种视觉风格。displayName/fill(alpha 相关的具体 ShapeStyle)定义在
// NotchLyricsView.swift(跟灵动岛卡片本身的 UI 强相关,不适合放在这个纯设置文件里),
// 这里只负责持久化用的 rawValue。
//
// coverArt("跟随封面")——背景铺当前曲目封面模糊放大+压暗,效果跟"歌词窗口"
// (LyricsWindowView.artworkBackground)一致,只是缩小到灵动岛胶囊尺寸。没有封面数据
// (还没解析出来/这首歌本来就没有封面)时退回 darkGradient 的固定渐变,不会露出空白背景,
// 具体判断逻辑在 NotchLyricsView.backgroundLayer。
//
// **这个枚举不只决定背景**:`.coverArt` 同时让**前景**(歌名/歌手/歌词/逐字染色/
// 播放键/进度条/音浪)走封面主色,其余三种风格前景恒为白。改这个枚举时记得它牵着两处渲染。
enum NotchCardStyle: String, Codable, Hashable, CaseIterable {
    case solidBlack
    case frostedGlass
    case darkGradient
    case coverArt
}

/// 灵动岛**稳态/展开**那一行里,左右两只耳朵各显示什么。displayName 定义在
/// NotchLyricsView.swift(跟卡片本身的 UI 强相关),这里只负责持久化用的 rawValue。
///
/// **只管稳态/展开那一套耳朵,管不到收起态**(没在播放且没 hover 时的 iPhone 灵动岛式
/// 极简形态:左封面、右音浪)。收起态单侧耳宽是 `NotchMetrics.collapsedEarWidth`(约 34pt),
/// 11.5pt 字号下连两个汉字都装不下,不单独给它配一套。
///
/// **音浪(EqualizerBars)不在这个列表里**,它恒定钉在右耳外缘 —— 它是播放指示灯不是内容,
/// 且在两种形态下都住右耳、收放切换时不横跳。**唯一的例外是右耳选了 `.controls`**:那时音浪
/// 让位(见 NotchLyricsView.topRow),因为播放/暂停那枚按钮的图标本身就在报播放状态(在播时
/// 画的是 ⏸),音浪摆在它旁边是同一件事说两遍。
///
/// 两个尺寸约定:
///   - **封面**(`.artwork`)按**收起态那枚**的尺寸走(`contentTopInset − 10`,约 23pt);
///     歌词行末尾那枚仍在,选它就会有两处同时出现同一张封面。
///   - **播放控制键**(`.controls`)沿用 `controlButton` 的 `primary` 两档默认值 15/18pt,
///     比展开卡里的 22pt 小一号。
enum NotchEarModule: String, Codable, Hashable, CaseIterable {
    case title
    case artist
    case album
    /// 专辑封面小图。尺寸按收起态那枚走(约 23pt),不是歌词行末尾那枚 32pt 的 —— 耳朵只有
    /// `contentTopInset` 那么高。点它跟另外两处封面一样:打开歌词窗口。
    case artwork
    /// 上一首 / 播放暂停 / 下一首。放进右耳时音浪让位,见上面那段提醒。
    case controls
    /// 已播时长。稳态下卡片里没有进度条(那个只在 hover 展开时才有),这是唯一能看时间的地方。
    case elapsed
    /// 剩余时长(带负号)。曲目时长未知时整块留白。
    case remaining
    /// 这首听了第几次(Last.fm 的「第 N 次收听」,跟设置页、歌词窗口同一个数)。没连 Last.fm、还没取回来时整块留白。
    case playCount
    /// 正在放的播放器的图标(跟菜单栏面板那枚来源角标同一个),点它切到那个播放器。
    case player
    /// 歌词 / 当前句 / 下一句(单行歌词视图 `NotchLyricsView.singleLyricLine`)。只在稳态画(`NotchCardLayout.showsEarLyrics`),
    /// 音浪贴在这只耳朵时画在外沿、歌词排在它内侧(`NotchEarEqualizer`,05 章决策 165);有一只耳朵在画当前句时,下面的歌词行和顶行歌词
    /// 不再画当前句(`NotchLyricsPlacement.presentation`)。
    /// 见 05 章决策 159。
    /// 「歌词」两耳都选时按句子序号左右轮流,只有一只耳朵选时补另一只没画的那句(`NotchEarLyricLines`)。见 05 章决策 163。
    case lyrics
    case currentLine
    case nextLine
    case none
}

/// 播放指示条(音浪/EqualizerBars)贴哪只耳朵的外缘。它**不是** NotchEarModule 的一个
/// 选项:音浪是播放指示灯不是内容,这条边界不变,这里只管"贴哪一侧、要不要贴"。
enum NotchEqualizerEar: String, Codable, Hashable, CaseIterable {
    case left
    case right
}

/// 歌词行末尾那枚封面缩略图贴左还是贴右。displayName 定义在
/// NotchLyricsView.swift(同 NotchEarModule/NotchCardStyle 那两个枚举的惯例)。
///
/// 只有左右两个方位:这枚封面贴在单行歌词的行首或行尾(`lyricRowContent` 尾端的
/// `artworkThumbnail`),不存在"上下"。
enum NotchLyricRowArtworkPosition: String, Codable, Hashable, CaseIterable {
    case left, right
}

// 菜单栏歌词那一格怎么占位。两种模式**只在这一句比设定宽度短时**才有区别 ——
// 装不下的句子两边一模一样:占满设定宽度、横向滚动。
//
// fixed:短句也占满设定宽度,右边空一块。好处是这一项的 footprint 恒定,换句时右边
// 其它 App 的图标不会被顶得左右晃。
//
// adaptive(默认,见 AppSettings.defaultMenuBarLyricsWidthMode):短句按自己的宽度占位,
// 菜单栏项跟着缩短,不占用不需要的空间 —— 代价正是上面那条:长短句来回切会伸缩(由此
// 而来的抖动已被「短命行不缩槽」压掉,见 06 章)。菜单栏图标本来就多的人更在意这个。
enum MenuBarLyricsWidthMode: String, Codable, Hashable, CaseIterable {
    case fixed
    case adaptive
}

// 「歌词旁边那枚带播放进度的图标摆哪边」—— 仿酷狗菜单栏歌词:图标可选摆在最左或最右,
// 图标上逐渐染色代表当前播放进度。
//
// 图标本身就是 `menuBarIconStyle` 当前选中的那一款:它是这个软件在菜单栏上的脸,
// 单色款又是**模板图**,染色能直接复用歌词那套互补裁剪管线、跟旁边的歌词共用同两个颜色设置。
//
// **只在显示歌词时出现**,跟"歌词收成小图标"那一态是两回事:那一态里图标本来就独占整格、
// 还带着「图标动画」的 12 套动画,再叠一层进度染色要另定一条优先级规则,而暂停时进度本来
// 就不动、染一半反而像卡住了。所以这一项的落点**只有**歌词那条渲染路径
// (MenuBarScrollingLabel),`showIcon` 那条一行不碰。
//
// 默认 `.leading`,见 AppSettings.defaultMenuBarLyricsIconPosition。
enum MenuBarLyricsIconPosition: String, Codable, Hashable, CaseIterable {
    case off
    case leading
    case trailing
}

// 菜单栏歌词显示在哪:状态栏图标那一格(系统排在右侧那一串里),还是菜单栏正中。正中那一档另开一扇窗口画
// (`MenuBarCenterLyrics`),有刘海时紧挨着刘海;开着灵动岛也照放,一块能用的屏都没有时照旧在图标那一格(06 章「菜单栏正中」)。
enum MenuBarLyricsPlacement: String, Codable, Hashable, CaseIterable {
    case statusItem
    case screenCenter
}

// 菜单栏那一格显示什么:歌词、只有歌名,还是「歌名 — 歌手」。后两档不随歌词换句,暂停、广告照旧收回图标
// (判据在 Core 的 `MenuBarSlotPolicy.displayText`)。
enum MenuBarLyricsContent: String, Codable, Hashable, CaseIterable {
    case lyrics
    /// 主行显示这一句的译文,没有译文的句子显示原文(`MenuBarLyricText.Mode.translationOnly`)。单行,不排副行。
    case translation
    case title
    case titleArtist

    /// 显示的是歌名(带不带歌手都算),不是歌词。
    var showsSongTitle: Bool { self == .title || self == .titleArtist }
}

/// 菜单栏「副行」下拉的五档:四档副行之外多一档「译文(同一行)」。存成 `menuBarSecondaryLine`(选它时是译文)和
/// `menuBarTranslationInline` 两个设置:副行那个枚举灵动岛、触控栏也在用,不为菜单栏一处加档。
enum MenuBarSecondaryChoice: String, CaseIterable, Hashable {
    case off
    case nextLine
    case translation
    case translationInline
    case romanization

    init(secondary: LyricSecondaryLine, inline: Bool) {
        switch secondary {
        case .off: self = .off
        case .nextLine: self = .nextLine
        case .translation: self = inline ? .translationInline : .translation
        case .romanization: self = .romanization
        }
    }

    var secondary: LyricSecondaryLine {
        switch self {
        case .off: return .off
        case .nextLine: return .nextLine
        case .translation, .translationInline: return .translation
        case .romanization: return .romanization
        }
    }

    var inline: Bool { self == .translationInline }

    var displayName: String {
        self == .translationInline ? L10n.t("译文（同一行）") : secondary.displayName
    }
}

// 菜单栏图标的大小:图标独占那一格、歌词旁那枚进度图标、封面方块、播放时的动画一起按 `scale` 缩放。
// 设置页图标网格、首启引导、Touch Bar 不跟。上限受菜单栏高度约束(`NSStatusBar.system.thickness` 22pt):
// 最宽的「经典」放大后 24.6 × 16.8,封面方块 19.2。
enum MenuBarIconSize: String, Codable, Hashable, CaseIterable {
    case small
    case standard
    case large

    var scale: CGFloat {
        switch self {
        case .small: return 0.85
        case .standard: return 1
        case .large: return 1.2
        }
    }

    var displayName: String {
        switch self {
        case .small: return L10n.t("小")
        case .standard: return L10n.t("标准")
        case .large: return L10n.t("大")
        }
    }
}

// 「装得下的短句靠哪边」—— 菜单栏歌词和灵动岛歌词行共用同一个类型和同一个分段控件
// (`LyricsAlignmentSegmentedControl`)。两个展示面上三个 case 的语义**逐字相同**,而这个
// 控件是手搓的(不用系统 segmented picker,理由见 `LyricsAlignmentSegmentedControl` 的
// 头注),别再复制第三份出来。两个 UserDefaults key 分别是
// `np:menuBarLyricsAlignment` / `np:notchLyricsAlignment`。
//
// 跟悬浮歌词的 `OverlayDuetAlignmentOverride` **不是**一回事,别合并:那边的非自动选项还会
// 连带关掉两侧内缩(见那个类型的头注)。这个类型只管"有空位时靠哪边",不碰任何
// 装饰;rawValue 恰好同名只是方便,不是耦合。
//
// **「自动」(`automatic`)**:按这一句的对唱声部(`SyncedLyricLine.side`,Core 的 `LyricDuet`
// 识别)决定靠哪边 —— 谁唱靠谁那边、合唱居中、**没有对唱信息时靠左**(`resolved(duetSide:)`)。
// 兜底选左不选居中(悬浮歌词的自动兜底是居中):灵动岛这一行默认就是左对齐,「自动」的意思是
// "有对唱就跟着换边,没有就靠左",而不是把所有普通歌都改成居中。**只有灵动岛提供这一档**
// (`notchOptions`);菜单栏那一格三档(`menuBarOptions`),渲染侧把 `.automatic` 当左对齐兜底
// (`MenuBarScrollingLabel` 那两个 switch)。默认值是 leading。
//
// **只在"有多余空间"时才有效果**,这不是偷懒而是定义使然 —— 两个展示面各有自己的失效
// 条件,所以设置界面里这一行的显隐判据也各写在各自的调用点:
//   - 菜单栏:那一行只在固定模式下出现。自适应的格子从整首的起步宽度起(06 章决策 34),短句在格里
//     其实有空位,但自适应下渲染一律贴左、不读这个设置(`MenuBarScrollingLabel.restingAlignment`,
//     见 06 章决策 56),藏起来的设置不生效;
//   - 两边共通:放不下的句子会横向滚动(菜单栏 `MenuBarMarquee.ScrollPacing`、灵动岛
//     `MarqueeText`),文字比容器宽,同样没有空位 —— 这一条没法靠设置项显隐规避(同一首歌
//     里长短句混着),只能在 help 文案里说明。
enum LyricsRestingAlignment: String, Codable, Hashable, CaseIterable {
    /// 按对唱声部自动(灵动岛、触控栏、歌词窗口完整尺寸提供),见上面那段。
    case automatic
    case leading
    case center
    case trailing
}

extension LyricsRestingAlignment {
    /// 灵动岛「对齐方式」给的选项:「自动」排最前(跟悬浮歌词那个控件一样,"智能的那一档"打头)。
    static var notchOptions: [LyricsRestingAlignment] { [.automatic, .leading, .center, .trailing] }
    /// 菜单栏「对齐方式」给的选项:没有「自动」—— 那一格里的一行字不跟对唱声部走(要给的话
    /// 得把 `compactLine.side` 一路传进 `MenuBarScrollingLabel.present`)。
    static var menuBarOptions: [LyricsRestingAlignment] { [.leading, .center, .trailing] }

    /// 歌词窗口完整尺寸用:左 / 中 / 右三档所有行一律按它排,「自动」是 nil(有对唱标记的按声部,其余照宿主的兜底)。
    var forcedDuetSide: LyricDuet.Side? {
        switch self {
        case .automatic: return nil
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    /// 把「自动」按这一句的声部落成一个确定的方向;非自动原样返回。**永远返回非 automatic**,
    /// 三个消费点(主行 / 副行 / 展开态「下一句」)要的是一个确定的方向。
    /// 兜底 `.leading` 的理由见类型头注。
    func resolved(duetSide: LyricDuet.Side?) -> LyricsRestingAlignment {
        guard self == .automatic else { return self }
        switch duetSide {
        case .leading?: return .leading
        case .trailing?: return .trailing
        case .center?: return .center
        case nil: return .leading
        }
    }

    /// SwiftUI 侧的对齐值。灵动岛两处消费方(`MarqueeText.restingAlignment` 和展开态
    /// 「下一句」那一行的 `.frame(alignment:)`)都用它,**一份映射两处读** —— 同一个视觉属性
    /// 不要再按路径各写一份(对照 `OverlayStyleSettingsRows` 顶部注释)。
    ///
    /// 菜单栏不走这里:那一侧是 CALayer 手排(`MenuBarScrollingLabel` 直接算
    /// `contentLayer.position.x`),没有 SwiftUI 对齐值可用。
    var swiftUIAlignment: Alignment {
        switch self {
        // `.automatic` 不该走到这里 —— 消费点先过 `resolved(duetSide:)` 再取这个值
        // (`NotchPlayback.mainLyricAlignment` 那三个)。真走到了给左对齐,跟没有声部信息时的兜底一致。
        case .leading, .automatic: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

// UserDefaults 支撑的设置存储。
@MainActor
final class AppSettings: ObservableObject {
    // 从配置文件夹镜像恢复必须发生在 init 从 UserDefaults 读值**之前**(见 AppSettingsMirror.restoreIfPristine)。
    // 放在这里而不是只靠 AppDelegate 那一行:App 入口的属性初始化(LyrimuseApp.languageSettings)在 main() 阶段
    // 就先构造了这个单例,那时 AppDelegate 还没跑 —— 新机器上恢复只落了盘、这一轮界面仍是默认值。
    static let shared: AppSettings = {
        AppSettingsMirror.restoreIfPristine()
        return AppSettings()
    }()

    /// `debug/checkpoint` 连存没存过一起记下的键:各条调试深链会写的悬浮歌词设置(配色主题那一组整组都在)和各处开关。
    static let debugCheckpointKeys = [
        Keys.classicOverlayEnabled, Keys.overlayFadeOnHover, Keys.overlayHoverOpacity, Keys.overlayToolbarFollowsTheme,
        Keys.overlayHoverControlsTrigger,
        Keys.foregroundColorHex, Keys.karaokeUnsungColorHex, Keys.overlayTranslationColorHex, Keys.backgroundColorHex,
        Keys.overlayBackgroundGlass, Keys.overlayUsesLiquidGlass, Keys.overlayGlassStyle, Keys.overlayGlassTuning,
        Keys.overlayGlassIntensity, Keys.textStrokeEnabled, Keys.textStrokeColorHex,
        Keys.followsCoverArt, Keys.karaokeUnsungFollowsCoverArt, Keys.overlayRainbow,
        Keys.overlayWidth, Keys.overlayLineChangeAnimation, Keys.overlayNextLineScale, Keys.overlayLineOverflow,
        Keys.overlayNextLineArrangement, Keys.showNextLinePreview, Keys.overlayRomanizationSpacing,
        Keys.overlayTranslationSpacing, Keys.overlayNextLineSpacing, Keys.overlayTextOpacity, Keys.textStrokeWidth,
        Keys.overlayPlacementMode, Keys.lockPosition, Keys.overlayShowTranslation, Keys.overlayShowRomanization,
        Keys.overlayLyricsKaraoke, Keys.notchOverlayEnabled, Keys.showLyricsInMenuBar, Keys.showTranslation, Keys.showRomanization,
        Keys.japaneseReadingStyle, Keys.perWordReadingPosition,
    ]

    private enum Keys {
        /// 已废弃:全局「卡拉OK效果」拆成三个展示面各自的开关,只在 init() 里读一次做迁移
        /// (已登记进 ConfigPortability.obsoleteDefaultsKeys,init 末尾清掉)。
        static let preferWordLevelKaraoke = "np:preferWordLevelKaraoke"
        /// 悬浮歌词 / 灵动岛各自的「卡拉OK效果」;菜单栏那颗是早就有的 menuBarLyricsKaraoke。
        static let overlayLyricsKaraoke = "np:overlayLyricsKaraoke"
        static let notchLyricsKaraoke = "np:notchLyricsKaraoke"
        static let lyricsChineseVariant = "np:lyricsChineseVariant"
        static let japaneseReadingStyle = "np:japaneseReadingStyle"
        static let perWordReadingPosition = "np:perWordReadingPosition"
        static let hasSeenChineseLyrics = "np:hasSeenChineseLyrics"
        static let hasShownMenuBarPositionHint = "np:hasShownMenuBarPositionHint"
        static let showRomanization = "np:showRomanization"
        static let splitLongLyricLines = "np:splitLongLyricLines"
        /// 「文字稿跟随声音」。这台机器的偏好、不随配置搬家(授权和语言包都是每台机器各自的)。
        static let podcastTranscriptFollowsAudio = "np:podcastTranscriptFollowsAudio"
        static let lyricsAutoAlign = "np:lyricsAutoAlign"
        static let mergeShortLyricLines = "np:mergeShortLyricLines"
        static let romanizationScripts = "np:romanizationScripts"
        static let showTranslation = "np:showTranslation"
        static let overlayShowRomanization = "np:overlayShowRomanization"
        static let overlayShowTranslation = "np:overlayShowTranslation"
        static let overlayContentTogglesMigrated = "np:overlayContentTogglesMigrated"
        static let launchAtLoginEnabled = "np:launchAtLoginEnabled"
        static let silentLaunch = "np:silentLaunch"
        /// 布尔年代的旧键,只在 init() 里读一次做迁移(已登记进 ConfigPortability.obsoleteDefaultsKeys)。
        static let launchMusicOnLyrimuseOpen = "np:launchMusicOnLyrimuseOpen"
        static let launchPlayersOnLyrimuseOpen = "np:launchPlayersOnLyrimuseOpen"
        static let quitWithPlayers = "np:quitWithPlayers"
        static let engineServiceEnabled = "np:collectorServiceEnabled"
        static let showInDock = "np:showInDock"
        static let showsDockProgress = "np:showsDockProgress"
        // 换歌时弹一条系统通知(NowPlayingNotifier)。
        static let nowPlayingNotifications = "np:nowPlayingNotifications"
        // 「统计来源」:共用展示面读 Last.fm 还是 ListenBrainz(ListeningStatsHub)。
        static let listeningStatsSource = ListeningStatsSourcePreference.storageKey
        // Discord「正在听」(DiscordPresenceController)。
        static let discordPresenceEnabled = "np:discordPresenceEnabled"
        static let discordStatusDisplay = "np:discordStatusDisplay"
        static let discordListeningName = "np:discordListeningName"
        static let discordKeepWhenPaused = "np:discordKeepWhenPaused"
        static let discordExcludedBundles = "np:discordExcludedBundles"
        // 网页歌词(WebLyricsServer,19 章)。
        static let webLyricsEnabled = "np:webLyricsEnabled"
        static let webLyricsAllowLAN = "np:webLyricsAllowLAN"
        static let webLyricsAllowLANControl = "np:webLyricsAllowLANControl"
        static let webLyricsToken = "np:webLyricsToken"
        static let webLyricsPort = "np:webLyricsPort"
        // OBS 输出(WebLyricsServer.obs,19 章):跟网页歌词各管各的开关、局域网、密钥、端口。
        static let obsLyricsEnabled = "np:obsLyricsEnabled"
        static let obsLyricsAllowLAN = "np:obsLyricsAllowLAN"
        static let obsLyricsToken = "np:obsLyricsToken"
        static let obsLyricsPort = "np:obsLyricsPort"
        static let obsSongCard = "np:obsSongCard"
        static let discordBadge = "np:discordBadge"
        static let discordButtonListen = "np:discordButtonListen"
        static let discordButtonGetLyrimuse = "np:discordButtonGetLyrimuse"
        static let discordCustomButtonEnabled = "np:discordCustomButtonEnabled"
        static let discordCustomButtonLabel = "np:discordCustomButtonLabel"
        static let discordCustomButtonURL = "np:discordCustomButtonURL"
        static let discordHideSongInfo = "np:discordHideSongInfo"
        static let discordShowProgress = "np:discordShowProgress"
        static let discordLine1 = "np:discordLine1"
        static let discordLine2 = "np:discordLine2"
        static let discordLine3 = "np:discordLine3"
        static let discordLabelArtistAlbum = "np:discordLabelArtistAlbum"
        static let showNextLinePreview = "np:showNextLinePreview"
        static let overlayDuetAlignmentOverride = "np:overlayDuetAlignmentOverride"
        static let overlayLineOverflow = "np:overlayLineOverflow"
        static let overlayLineChangeAnimation = "np:overlayLineChangeAnimation"
        static let overlayNextLineArrangement = "np:overlayNextLineArrangement"
        static let overlayRomanizationSpacing = "np:overlayRomanizationSpacing"
        static let overlayTranslationSpacing = "np:overlayTranslationSpacing"
        static let overlayNextLineSpacing = "np:overlayNextLineSpacing"
        static let overlayRomanizationScale = "np:overlayRomanizationScale"
        static let overlayTranslationScale = "np:overlayTranslationScale"
        static let overlayNextLineScale = "np:overlayNextLineScale"
        static let showLyricsInMenuBar = "np:showLyricsInMenuBar"
        static let showLyricsInTouchBar = "np:showLyricsInTouchBar"
        static let showLiveActivity = "np:showLiveActivity"
        static let liveActivityCardStyle = "np:liveActivityCardStyle"
        static let liveActivityCardItems = "np:liveActivityCardItems"
        static let liveActivityCardLines = "np:liveActivityCardLines"
        static let liveActivityPillStyle = "np:liveActivityPillStyle"
        static let liveActivityPillWidths = "np:liveActivityPillWidths"
        static let liveActivityPillSides = "np:liveActivityPillSides"
        static let touchBarLyricsKaraoke = "np:touchBarLyricsKaraoke"
        /// 旧的「跟随封面」开关,只在 `touchBarLyricsColorMode` 没存过时读一次来落档。
        static let touchBarLyricsFollowsCover = "np:touchBarLyricsFollowsCover"
        static let touchBarLyricsColorMode = "np:touchBarLyricsColorMode"
        static let touchBarLyricsColorHex = "np:touchBarLyricsColorHex"
        static let touchBarLyricsDimLevel = "np:touchBarLyricsDimLevel"
        static let touchBarLyricsFontSize = "np:touchBarLyricsFontSize"
        static let touchBarShowsArtwork = "np:touchBarShowsArtwork"
        static let touchBarShowsControls = "np:touchBarShowsControls"
        static let touchBarSecondaryLine = "np:touchBarSecondaryLine"
        static let touchBarSecondaryFallback = "np:touchBarSecondaryFallback"
        static let touchBarArtworkSide = "np:touchBarArtworkSide"
        static let touchBarControlsSide = "np:touchBarControlsSide"
        static let touchBarLyricsAlignment = "np:touchBarLyricsAlignment"
        static let touchBarHidesControlStrip = "np:touchBarHidesControlStrip"
        static let touchBarExpandOnPlay = "np:touchBarExpandOnPlay"
        static let touchBarShowsMoreKey = "np:touchBarShowsMoreKey"
        static let touchBarHidesCollapseKey = "np:touchBarHidesCollapseKey"
        static let touchBarCollapseWhenPaused = "np:touchBarCollapseWhenPaused"
        static let touchBarPauseCollapseDelaySecs = "np:touchBarPauseCollapseDelaySecs"
        static let touchBarCollapseWhenNoLyrics = "np:touchBarCollapseWhenNoLyrics"
        static let touchBarCollapseWhileTyping = "np:touchBarCollapseWhileTyping"
        static let touchBarCollapseInApps = "np:touchBarCollapseInApps"
        static let menuBarLyricsMaxChars = "np:menuBarLyricsMaxChars"
        static let menuBarLyricsWidth = "np:menuBarLyricsMaxWidth"
        static let menuBarLyricsWidthMode = "np:menuBarLyricsWidthMode"
        static let menuBarLyricsAlignment = "np:menuBarLyricsAlignment"
        static let menuBarLyricsKaraoke = "np:menuBarLyricsKaraoke"
        static let menuBarLyricsTextColorHex = "np:menuBarLyricsTextColorHex"
        static let menuBarLyricsFillColorHex = "np:menuBarLyricsFillColorHex"
        static let menuBarLyricsRainbow = "np:menuBarLyricsRainbow"
        static let menuBarLyricsIconPosition = "np:menuBarLyricsIconPosition"
        static let menuBarLyricsPlacement = "np:menuBarLyricsPlacement"
        static let menuBarCenterScreen = "np:menuBarCenterScreen"
        static let menuBarLyricsFontFamily = "np:menuBarLyricsFontFamily"
        static let menuBarLyricsFontWeight = "np:menuBarLyricsFontWeight"
        static let menuBarLyricsFontSize = "np:menuBarLyricsFontSize"
        static let menuBarSecondaryLine = "np:menuBarSecondaryLine"
        static let menuBarTranslationInline = "np:menuBarTranslationInline"
        static let menuBarSecondaryFallback = "np:menuBarSecondaryFallback"
        static let menuBarHoverShowsControls = "np:menuBarHoverShowsControls"
        static let menuBarPanelLayout = "np:menuBarPanelLayout"
        static let menuBarShowsTitleWhenNoLyrics = "np:menuBarShowsTitleWhenNoLyrics"
        static let menuBarKeepsLyricsWhenPaused = "np:menuBarKeepsLyricsWhenPaused"
        static let menuBarIconStyle = "np:menuBarIconStyle"
        static let menuBarIconAnimates = "np:menuBarIconAnimates"
        static let menuBarIconShowsArtwork = "np:menuBarIconShowsArtwork"
        static let menuBarIconSize = "np:menuBarIconSize"
        static let menuBarLyricsContent = "np:menuBarLyricsContent"
        static let lyricsOffsetStepMs = "np:lyricsOffsetStepMs"
        static let manualPickLocksLyrics = "np:manualPickLocksLyrics"
        static let textStrokeEnabled = "np:textStrokeEnabled"
        static let textStrokeColorHex = "np:textStrokeColorHex"
        // 悬浮歌词描边粗细(偏细 / 标准 / 偏粗),见 `OverlayTextStrokeWidth`。
        static let textStrokeWidth = "np:textStrokeWidth"
        static let karaokeUnsungFollowsCoverArt = "np:karaokeUnsungFollowsCoverArt"
        static let karaokeUnsungColorHex = "np:karaokeUnsungColorHex"
        static let fontFamilyName = "np:fontFamilyName"
        static let fontSize = "np:fontSize"
        static let overlayFontWeight = "np:overlayFontWeight"
        static let overlayWidth = "np:overlayWidth"
        static let notchContentWidth = "np:notchContentWidth"
        // 灵动岛 hover 展开后的宽度(上限;`notchContentWidth` 是下限)。np: 前缀同上。
        static let notchExpandedContentWidth = "np:notchExpandedContentWidth"
        // 灵动岛卡片底部圆角:没展开时 / 展开时各一个。存盘值的含义见 NotchOutline.defaultRadiusSetting。
        static let notchCornerRadius = "np:notchCornerRadius"
        static let notchExpandedCornerRadius = "np:notchExpandedCornerRadius"
        static let foregroundColorHex = "np:foregroundColorHex"
        static let overlayTranslationColorHex = "np:overlayTranslationColorHex"
        static let backgroundColorHex = "np:backgroundColorHex"
        // 悬浮歌词的字换成流动彩虹(配色主题的一项,`ColorTheme.rainbow`)。
        static let overlayRainbow = "np:overlayRainbow"
        // 悬浮歌词背景毛玻璃。np: 前缀 = 随配置导出/搬家走(这是偏好,不是机器状态)。
        static let overlayBackgroundGlass = "np:overlayBackgroundGlass"
        // 毛玻璃「浓淡」档位。只在上面那颗开着时才生效,但键本身独立存——关着玻璃再打开,
        // 浓淡该停在用户上次选的档,不因为玻璃关过一次就丢。
        static let overlayGlassIntensity = "np:overlayGlassIntensity"
        static let overlayUsesLiquidGlass = "np:overlayUsesLiquidGlass"
        static let overlayGlassStyle = "np:overlayGlassStyle"
        static let overlayGlassTuning = "np:overlayGlassTuning"
        // 悬浮歌词文字的不透明度(0.2~1),见 `OverlayTextOpacity`。
        static let overlayTextOpacity = "np:overlayTextOpacity"
        // 悬浮歌词的播放控制(控制胶囊)跟随主题。
        static let overlayToolbarFollowsTheme = "np:overlayToolbarFollowsTheme"
        // "跟随封面"——桌面悬浮歌词的前景色改用当前曲目封面算出的动态高亮色,见
        // PlaybackCoordinator.displayForegroundColor。跟 foregroundColorHex 是独立的
        // 两个字段:开着这个模式时 foregroundColorHex 仍然保留、当"没有封面数据时的
        // 备用色"用,不会被覆盖/清空。
        // 作用范围**只有桌面悬浮歌词**;灵动岛的跟随封面是 `notchCardStyle` 的「跟随封面」选项,
        // 两边独立,详见 NotchCardStyle 上方那段注释。
        static let followsCoverArt = "np:followsCoverArt"
        static let lockPosition = "np:lockPosition"
        // 这两个键的**作用范围只有桌面悬浮歌词**,灵动岛那一份是下面的 notchHide* 两个。
        // 键名沿用旧名不改,取值范围写在 @Published 那两处的注释里。
        static let hideDuringScreenCapture = "np:hideDuringScreenCapture"
        static let hideWhenNotPlaying = "np:hideWhenNotPlaying"
        // 灵动岛自己那一份。 首次读取时从上面那两个旧键**继承**,见 init() —— 拆分对老用户
        // 必须是无感的。
        static let notchHideDuringScreenCapture = "np:notchHideDuringScreenCapture"
        static let notchHideWhenNotPlaying = "np:notchHideWhenNotPlaying"
        static let notchHideInFullScreen = "np:notchHideInFullScreen"
        static let notchShowOnLockScreen = "np:notchShowOnLockScreen"
        // 「纯音乐/无歌词时隐藏」,悬浮歌词和灵动岛各一份;灵动岛那份是收起歌词行,键名不跟着改(改了已开着的会丢)。
        static let hideWhenNoLyrics = "np:hideWhenNoLyrics"
        static let overlayHideInFullScreen = "np:overlayHideInFullScreen"
        static let notchCollapseLyricsWhenNoLyrics = "np:notchHideWhenNoLyrics"
        // 「广告时隐藏」(悬浮歌词)/「广告时收起」(灵动岛)。灵动岛那份第一次读取时从「暂停时收起」继承(那颗开关原来连广告一起收),见 init。
        static let hideDuringAds = "np:hideDuringAds"
        static let overlayShowsTitleWhenNoLyrics = "np:overlayShowsTitleWhenNoLyrics"
        static let notchCollapsesDuringAds = "np:notchCollapsesDuringAds"
        // 收听里程碑:灵动岛自己撑开报喜(ListenMilestoneCenter)。
        static let notchListenMilestones = "np:notchListenMilestones"
        // 换歌时显示歌名:新歌名从刘海里掉出来(NotchTrackDropStrip)。耳朵里的封面那一翻一直开,不看设置。
        static let notchShowsTrackDrop = "np:notchShowsTrackDrop"
        static let notchGestures = "np:notchGestures"
        static let notchVolumeBannerForVolumeKeys = "np:notchVolumeBannerForVolumeKeys"
        static let notchFadeLyricRowOnHover = "np:notchFadeLyricRowOnHover"
        static let notchShowsProgressLine = "np:notchShowsProgressLine"
        static let notchProgressLineStyle = "np:notchProgressLineStyle"
        static let overlayFadeOnHover = "np:overlayFadeOnHover"
        // 「悬停时淡化」淡到多少(0~0.7),见 `OverlayHoverFade`。
        static let overlayHoverOpacity = "np:overlayHoverOpacity"
        static let overlayDragNeedsLongPress = "np:overlayDragNeedsLongPress"
        // 悬浮歌词跟不跟着当前窗口换屏,见 overlayFollowsActiveScreen。
        static let overlayFollowsActiveScreen = "np:overlayFollowsActiveScreen"
        // 悬停时露不露出那排播放控制按钮。默认 true = 改动前的行为。
        static let overlayShowHoverControls = "np:overlayShowHoverControls"
        // 「播放控制触发区域」,取值见 OverlayHoverControlsTrigger。
        static let overlayHoverControlsTrigger = "np:overlayHoverControlsTrigger"
        // 悬浮歌词位置预设,取值见 OverlayPlacementMode。
        static let overlayPlacementMode = "np:overlayPlacementMode"
        // 跟 L10n.swift 里的 languageOverrideKey 必须是同一个字符串——那边只读、这里
        // 只写(负责持久化+驱动"通用"tab 的语言 Picker),两处各自独立实现,不要互相
        // import,理由见 L10n.swift 顶部注释(L10n 不依赖 @MainActor 的 AppSettings)。
        static let appLanguage = "np:appLanguage"
        // 外观:跟随系统 / 浅色 / 深色,取值见 AppAppearanceMode。
        static let appearanceMode = "np:appearanceMode"
        static let hasShownAutomationOnboarding = "np:hasShownAutomationOnboarding" // 已废弃,只在 init() 里读一次做迁移
        static let hasCompletedOnboarding = "np:hasCompletedOnboarding"
        /// 罗马音默认值改为跟界面语言走时,老用户保留四项全开的那次迁移做过没有。机器状态,不随配置导出。
        static let romanizationDefaultMigrated = "np:romanizationDefaultMigrated"
        /// 「显示译文」默认值改按界面语言判时,老用户补存只看系统的默认值那次做过没有。机器状态,不随配置导出。
        static let translationDefaultPinned = "np:translationDefaultPinned"
        /// 随配置导出:存 `romanizationScripts` 的那一版认得哪些语言(`RomanizationScripts.addingNewLanguages`)。
        static let romanizationScriptsKnown = "np:romanizationScriptsKnown"
        static let hasOfferedICloudImport = "np:hasOfferedICloudImport"
        static let overlayStyle = "np:overlayStyle" // 已废弃,只在 init() 里读一次做迁移
        static let classicOverlayEnabled = "np:classicOverlayEnabled"
        static let notchOverlayEnabled = "np:notchOverlayEnabled"
        static let notchCardStyle = "np:notchCardStyle"
        static let notchExpandedCardStyle = "np:notchExpandedCardStyle"
        static let notchGlassStyle = "np:notchGlassStyle"
        static let notchGlassTuning = "np:notchGlassTuning"
        static let notchShowLyrics = "np:notchShowLyrics"
        static let notchLyricsInTopRow = "np:notchLyricsInTopRow"
        static let motionCoverEnabled = "np:motionCoverEnabled"
        static let spotifyCanvasEnabled = "np:spotifyCanvasEnabled"
        static let lyricsWindowBackgroundMode = "np:lyricsWindowBackgroundMode"
        static let lyricsWindowBackgroundColorHex = "np:lyricsWindowBackgroundColorHex"
        static let lyricsWindowBackgroundColorEndHex = "np:lyricsWindowBackgroundColorEndHex"
        static let lyricsWindowGradientDirection = "np:lyricsWindowGradientDirection"
        static let lyricsWindowFontFamily = "np:lyricsWindowFontFamily"
        static let lyricsWindowLyricsKaraoke = "np:lyricsWindowLyricsKaraoke"
        static let lyricsWindowFontWeight = "np:lyricsWindowFontWeight"
        static let lyricsWindowKaraokeFill = "np:lyricsWindowKaraokeFill"
        static let lyricsWindowKaraokeFillColorHex = "np:lyricsWindowKaraokeFillColorHex"
        static let lyricsWindowHDRHighlight = "np:lyricsWindowHDRHighlight"
        static let lyricsWindowLyricsAlignment = "np:lyricsWindowLyricsAlignment"
        static let lyricsWindowControlScalePercent = "np:lyricsWindowControlScalePercent"
        static let lyricsWindowTitleScalePercent = "np:lyricsWindowTitleScalePercent"
        static let lyricsWindowFontScalePercent = "np:lyricsWindowFontScalePercent"
        static let lyricsWindowRomanizationSizePercent = "np:lyricsWindowRomanizationSizePercent"
        static let lyricsWindowTranslationSizePercent = "np:lyricsWindowTranslationSizePercent"
        static let lyricsWindowLineSpacingPercent = "np:lyricsWindowLineSpacingPercent"
        static let lyricsWindowRomanizationGapPercent = "np:lyricsWindowRomanizationGapPercent"
        static let lyricsWindowTranslationGapPercent = "np:lyricsWindowTranslationGapPercent"
        static let lyricsWindowUpcomingDimPercent = "np:lyricsWindowUpcomingDimPercent"
        static let lyricsWindowPastDimPercent = "np:lyricsWindowPastDimPercent"
        static let lyricsWindowBlurPercent = "np:lyricsWindowBlurPercent"
        static let lyricsWindowRomanizationFontFamily = "np:lyricsWindowRomanizationFontFamily"
        static let lyricsWindowTranslationFontFamily = "np:lyricsWindowTranslationFontFamily"
        static let lyricsWindowRomanizationFontWeight = "np:lyricsWindowRomanizationFontWeight"
        static let lyricsWindowTranslationFontWeight = "np:lyricsWindowTranslationFontWeight"
        static let lyricsWindowRomanizationColorHex = "np:lyricsWindowRomanizationColorHex"
        static let lyricsWindowTranslationColorHex = "np:lyricsWindowTranslationColorHex"
        static let lyricsWindowMiniHeaderFields = "np:lyricsWindowMiniHeaderFields"
        static let lyricsWindowMiniShowsTime = "np:lyricsWindowMiniShowsTime"
        static let lyricsWindowMiniShowsCover = "np:lyricsWindowMiniShowsCover"
        static let lyricsWindowMiniLineOverflow = "np:lyricsWindowMiniLineOverflow"
        static let lyricsWindowMiniLyricsLayout = "np:lyricsWindowMiniLyricsLayout"
        static let lyricsWindowMiniLyricsKaraoke = "np:lyricsWindowMiniLyricsKaraoke"
        static let lyricsWindowMiniFontWeight = "np:lyricsWindowMiniFontWeight"
        static let lyricsWindowMiniKaraokeFill = "np:lyricsWindowMiniKaraokeFill"
        static let lyricsWindowMiniKaraokeFillColorHex = "np:lyricsWindowMiniKaraokeFillColorHex"
        static let lyricsWindowMiniShowsControls = "np:lyricsWindowMiniShowsControls"
        static let lyricsWindowMiniShowsProgress = "np:lyricsWindowMiniShowsProgress"
        static let lyricsWindowMiniFadeOnHover = "np:lyricsWindowMiniFadeOnHover"
        static let lyricsWindowMiniFadeClickThrough = "np:lyricsWindowMiniFadeClickThrough"
        static let lyricsWindowMiniHideWhenNotPlaying = "np:lyricsWindowMiniHideWhenNotPlaying"
        static let lyricsWindowMiniHideInFullScreen = "np:lyricsWindowMiniHideInFullScreen"
        static let lyricsWindowMiniHideWhenNoLyrics = "np:lyricsWindowMiniHideWhenNoLyrics"
        static let lyricsWindowMiniHideDuringScreenCapture = "np:lyricsWindowMiniHideDuringScreenCapture"
        static let lyricsWindowMiniHideDuringAds = "np:lyricsWindowMiniHideDuringAds"
        static let lyricsWindowTextColorMode = "np:lyricsWindowTextColorMode"
        static let lyricsWindowTextColorHex = "np:lyricsWindowTextColorHex"
        static let lyricsWindowMiniTextColorMode = "np:lyricsWindowMiniTextColorMode"
        static let lyricsWindowMiniTextColorHex = "np:lyricsWindowMiniTextColorHex"
        static let lyricsWindowMiniBackgroundMode = "np:lyricsWindowMiniBackgroundMode"
        static let lyricsWindowMiniBackgroundColorHex = "np:lyricsWindowMiniBackgroundColorHex"
        static let lyricsWindowMiniBackgroundColorEndHex = "np:lyricsWindowMiniBackgroundColorEndHex"
        static let lyricsWindowMiniGradientDirection = "np:lyricsWindowMiniGradientDirection"
        static let lyricsWindowMiniFontFamily = "np:lyricsWindowMiniFontFamily"
        static let lyricsWindowGlassIntensity = "np:lyricsWindowGlassIntensity"
        static let lyricsWindowMiniGlassIntensity = "np:lyricsWindowMiniGlassIntensity"
        static let lyricsWindowMiniFontSize = "np:lyricsWindowMiniFontSize"
        static let lyricsWindowMiniHeaderWidthPercent = "np:lyricsWindowMiniHeaderWidthPercent"
        static let lyricsWindowMiniHeaderHeightPercent = "np:lyricsWindowMiniHeaderHeightPercent"
        static let notchCollapsesWhenPaused = "np:notchCollapsesWhenPaused"
        static let notchShowsEqualizer = "np:notchShowsEqualizer"
        /// 音浪「跟随音乐跳动」。这台机器的偏好、不随配置搬家(授权是每台机器各自的,见 ConfigPortability.machineLocalDefaultsKeys)。
        static let notchEqualizerFollowsAudio = "np:notchEqualizerFollowsAudio"
        static let notchEqualizerEar = "np:notchEqualizerEar"
        static let notchExpandedShowsNextLine = "np:notchExpandedShowsNextLine"
        static let notchExpandedShowsControls = "np:notchExpandedShowsControls"
        static let notchExpandedLyricList = "np:notchExpandedLyricList"
        static let notchExpandedLyricListLines = "np:notchExpandedLyricListLines"
        static let notchExpandedShowsLyricsOffset = "np:notchExpandedShowsLyricsOffset"
        static let notchExpandedShowsArtwork = "np:notchExpandedShowsArtwork"
        static let notchExpandedShowsTrackTitle = "np:notchExpandedShowsTrackTitle"
        static let notchExpandedShowsArtist = "np:notchExpandedShowsArtist"
        static let notchExpandedShowsAlbum = "np:notchExpandedShowsAlbum"
        static let notchExpandedShowsQuickActions = "np:notchExpandedShowsQuickActions"
        /// 旧的一串排法(决策 130、131),只在还没有格子时读一次、换成格子。
        static let notchQuickActionsLegacy = "np:notchQuickActions"
        static let notchQuickActionSlots = "np:notchQuickActionSlots"
        static let notchLyricRowShowsArtwork = "np:notchLyricRowShowsArtwork"
        static let notchLyricRowArtworkPosition = "np:notchLyricRowArtworkPosition"
        static let notchLyricsAlignment = "np:notchLyricsAlignment"
        static let notchLyricsColor = "np:notchLyricsColor"
        static let notchLyricsColorHex = "np:notchLyricsColorHex"
        static let notchSecondaryLine = "np:notchSecondaryLine"
        static let notchSecondaryFallback = "np:notchSecondaryFallback"
        static let notchFontFamilyName = "np:notchFontFamilyName"
        static let notchFontWeight = "np:notchFontWeight"
        static let notchFontSize = "np:notchFontSize"
        static let notchLyricRowHeight = "np:notchLyricRowHeight"
        static let notchInlineHeader = "np:notchInlineHeader"
        static let notchCenteredControls = "np:notchCenteredControls"
        static let notchHeight = "np:notchHeight"
        static let notchTopRowHeight = "np:notchTopRowHeight"
        static let notchArtworkInset = "np:notchArtworkInset"
        static let notchEqualizerInset = "np:notchEqualizerInset"
        static let notchLeftEar = "np:notchLeftEar"
        static let notchRightEar = "np:notchRightEar"
        static let notchLeftEarBeforeEarLyrics = "np:notchLeftEarBeforeEarLyrics"
        static let notchRightEarBeforeEarLyrics = "np:notchRightEarBeforeEarLyrics"
        static let notchLyricsPlacementBeforeHidden = "np:notchLyricsPlacementBeforeHidden"
        static let notchLeftEarBeforeHidden = "np:notchLeftEarBeforeHidden"
        static let notchRightEarBeforeHidden = "np:notchRightEarBeforeHidden"
        static let notchEarLyricsAlignment = "np:notchEarLyricsAlignment"
        static let notchScreenID = "np:notchScreenID"
        static let notchAllScreens = "np:notchAllScreens"
        // 灵动岛跟不跟着当前窗口换屏,见 notchFollowsActiveScreen。
        static let notchFollowsActiveScreen = "np:notchFollowsActiveScreen"
        // 历史遗留键:这两个曾是两个 WindowController 各自私有的"这种悬浮歌词要不要显示",
        // 与上面 {classic,notch}OverlayEnabled 并存过。现在真值只剩上面那两个,这两个 key 只在
        // init() 里被读一次做迁移、随后主动删除(不能留着——留着的话每次启动都会再做一次逻辑与,
        // 用户以后重新打开这个模式,下次启动又会被旧的 false 关掉)。
        static let legacyClassicOverlayVisible = "np:overlayVisible"
        static let legacyNotchOverlayVisible = "np:notchOverlayVisible"
        // 存的是 JSON 字符串,不是 Data——这个文件里所有持久化字段一直是纯 String/Bool/
        // enum 原语(见 AppearanceHelpers.swift 顶部注释:图的是 `defaults read` 能直接
        // 看懂),自定义配色主题数组是个例外,但用 JSON 编码成字符串(不是 Data blob)
        // 存,`defaults read` 好歹还能读出一段可辨认的 JSON 文本,不是不可读的乱码。
        static let customColorThemesJSON = "np:customColorThemesJSON"
        // 灵动岛「我的预设」(`NotchStylePreset` 数组),同上存 JSON 字符串。
        static let customNotchPresetsJSON = "np:customNotchPresetsJSON"
        // 上一轮内置主题的升级迁移跑过没有(见 migrateLegacyBuiltInTheme)。
        static let legacyBuiltInThemesMigrated = "np:legacyBuiltInThemesMigrated"
        // 平台 id → 已配对浏览器 bundle id 集合。同样存 JSON 字符串(不是 Data),理由见
        // customColorThemesJSON 上面那条注释;Set 编码出来是 JSON 数组,`defaults read`
        // 照样能看懂。
        static let browserPlatformPairsJSON = "np:browserPlatformPairsJSON"
        // 用户手动挑进来的浏览器 bundle id → 探测判定出的引擎族("chromium"/"safari")。
        // 同样存 JSON 字符串,理由同上。
        static let manualBrowserFamiliesJSON = "np:manualBrowserFamiliesJSON"
        // bundle id → 最近一次「检测是否已生效」通过的时刻。
        static let browserJSVerifiedAtJSON = "np:browserJSVerifiedAtJSON"
        /// 「接收测试版更新」。这台机器的偏好,不随配置搬家(见 ConfigPortability.machineLocalDefaultsKeys)。
        static let receiveBetaUpdates = "np:receiveBetaUpdates"
        static let updateSource = "np:updateSource"
        static let youTubeMusicAutoSkipAds = "np:youTubeMusicAutoSkipAds"
        /// 「发送匿名使用数据」。随配置搬家;安装 ID 等遥测记账键是机器专属的(TelemetryService.Keys)。
        static let telemetryEnabled = "np:telemetryEnabled"
    }

    // 字体/字号的默认值,跟配色四项(见下方 init())一样单独给一个有名字的默认值:
    // init() 和「恢复默认」(`OverlayStyleDefaults.restoreTextAndColors()`)都读这两个,不各自硬编码一遍数字/字符串。
    // 默认字体跟随系统 —— 空字符串就是"跟随系统"的表示法,见 fontFamilyName 那条属性和
    // FontFamilyPicker。
    static let defaultFontFamilyName = ""
    static let defaultFontSize = 31.0
    /// 悬浮歌词主字号的可调范围。设置页「文字」浮层和菜单栏面板快捷设置两根滑杆都读这一份。
    static let overlayFontSizeRange: ClosedRange<Double> = 14...64
    static let defaultOverlayLyricsKaraoke = true
    static let defaultNotchLyricsKaraoke = true
    /// 悬浮歌词字号往大(`direction` = 1)或往小(-1)走一档(2pt)后的值,夹在 `overlayFontSizeRange` 里。
    /// ⚙ 菜单「字号」那一行和放大 / 缩小字号快捷键共用。
    static func steppedOverlayFontSize(from size: Double, direction: Int) -> Double {
        min(max(size.rounded() + Double(direction * 2), overlayFontSizeRange.lowerBound), overlayFontSizeRange.upperBound)
    }
    /// 悬浮歌词主歌词行的字重档位,默认 `.semibold`(「较粗」)。其余三行由这一档推导(规则和档位差见
    /// `OverlayFontWeight`),`.semibold` 档推的是 主 8 / 罗马音 5 / 译文 4 / 下一句 5。默认值的来历见
    /// 04 章「默认值的一次整体校准」。
    static let defaultOverlayFontWeight: OverlayFontWeight = .semibold

    // 文字色「跟随封面」的默认值:init()、「恢复默认」和内置主题「默认」
    // (`ColorTheme.initialDefault`)都读它,不各自硬编码。nonisolated:`ColorTheme` 的内置预设
    // 在非隔离上下文里构造。
    nonisolated static let defaultFollowsCoverArt = true
    // 未唱色「跟随封面」的默认值,同上三处都读它。两处都跟随时不会变成同一个颜色:未唱那一半取封面色
    // 再乘 `WordKaraokeGradient.dimOpacity`(见 OverlayPlayback 的 displayKaraokeUnsungColor)。
    nonisolated static let defaultKaraokeUnsungFollowsCoverArt = true

    // 灵动岛「重置」按钮(编辑台工具栏第一行)要恢复的那一批默认值——
    // 风格 + 左右耳 + 屏幕 + 全部内容开关,不含 `notchOverlayEnabled`(总开关)和
    // `notchContentWidth`(宽度,跟悬浮歌词「重置」的既有取舍一致:结构性/尺寸设置不碰)。
    // 跟上面配色/字体那几个默认值同一个理由单独命名:init() 和重置按钮都读同一份,两处
    // 分别硬编码会有其中一处漏改、"点了重置却恢复不出真正默认值"的风险。
    //
    // 这批默认值按作者在用的配置整体校准过。改默认值改的是"这个键没存过时用什么" —— 动过的人键早已
    // 落盘、升级后一字不变;跟着变的是新装用户和存量里从没动过某一项的人。详见 05 章「默认值的一次整体校准」。
    static let defaultNotchCardStyle = NotchCardStyle.coverArt
    /// nil = 展开时跟未展开时同一种风格。
    static let defaultNotchExpandedCardStyle: NotchCardStyle? = nil
    static let defaultNotchGlassStyle = LyricsGlassStyle.default
    // 灵动岛稳态宽 / 展开宽的默认值(是两个键)。hover 展开比稳态宽本来就是这对设置存在的意义
    // (读侧的 max 只保证展开不比稳态窄,没规定必须相等);两行紧挨着写,改一个时别漏另一个。
    static let defaultNotchContentWidth: Double = 252
    static let defaultNotchExpandedContentWidth: Double = 482
    /// 「圆角 / 展开圆角」默认按卡片高度算(`NotchOutline.defaultRadiusSetting`)。
    static let defaultNotchCornerRadius: Double = NotchOutline.defaultRadiusSetting
    static let defaultNotchExpandedCornerRadius: Double = NotchOutline.defaultRadiusSetting
    static let defaultNotchAllScreens = false
    static let defaultNotchFollowsActiveScreen = false
    static let defaultNotchScreenID = ""
    /// 左右耳装什么:左耳一枚封面、右耳空着。右耳空着,音浪(`defaultNotchEqualizerEar` = right)贴着的
    /// 就是那一侧,不跟歌手名挤在一起。
    static let defaultNotchLeftEar = NotchEarModule.artwork
    /// 耳朵里的歌词默认靠中间(贴刘海那一侧),同加这一项之前的样子。
    static let defaultNotchEarLyricsAlignment = NotchEarLyricsAlignment.default
    static let defaultNotchRightEar = NotchEarModule.none
    /// 灵动岛自动隐藏开关的默认值,纳入「重置」。
    ///
    /// **截屏隐藏、暂停隐藏这两项 `init()` 的兜底刻意不读这里的常量**,别看到不一致就"顺手统一" —— 那边走的是
    /// 从悬浮歌词旧键继承的**迁移**逻辑(`legacyHideDuringCapture` 那两行),原因写在那里:
    /// 两个形态拆开之前共用一份设置,兜底写 false 会让老用户的灵动岛在某次升级后**悄悄开始
    /// 出现在截图里**,而他什么都没改过。"新装默认值"和"老配置迁移值"本来就是两件事,
    /// 这里的常量只回答前者(= 重置按钮该恢复成什么)。
    static let defaultNotchHideDuringScreenCapture = false
    static let defaultNotchHideWhenNotPlaying = false
    static let defaultNotchCollapseLyricsWhenNoLyrics = false
    static let defaultNotchCollapsesDuringAds = false
    /// 默认在全屏应用上方继续显示，仍可在「行为」里选择全屏时隐藏。
    static let defaultNotchHideInFullScreen = false
    /// 默认关:锁屏上的灵动岛谁路过都看得到在听什么。
    static let defaultNotchShowOnLockScreen = false
    /// 默认开:某首歌第 100 / 1,000…… 次、累计跨过一档时灵动岛报一次喜(连着 Last.fm 或 ListenBrainz 才有,读统计来源那一边)。
    static let defaultNotchListenMilestones = true
    /// 默认开:换歌时新歌名从刘海里掉出来停几秒。
    static let defaultNotchShowsTrackDrop = true
    /// 默认开:指针在灵动岛上时,两指左右滑切歌、上下滑调系统音量。
    static let defaultNotchGestures = true
    /// 默认开:系统音量怎么变的都弹音量横幅。
    static let defaultNotchVolumeBannerForVolumeKeys = true
    static let defaultNotchFadeLyricRowOnHover = false
    /// 默认开、沿耳朵画(卡片不为它变高)。
    static let defaultNotchShowsProgressLine = true
    static let defaultNotchProgressLineStyle: NotchProgressLineStyle = .ears
    /// 默认关:换歌时弹一条系统通知(歌名、「歌手 — 专辑」、封面),见 `NowPlayingNotifier`。
    static let defaultNowPlayingNotifications = false
    static let defaultNotchInlineHeader = true
    static let defaultNotchCenteredControls = false
    static let defaultNotchHeight = 0.0
    static let defaultNotchTopRowHeight = 0.0
    static let defaultNotchShowLyrics = true
    static let defaultNotchLyricsInTopRow = false
    /// 动态封面(Apple Music 的 motion artwork)默认**开**。
    ///
    /// 默认开的理由跟大多数装饰性开关相反,但站得住:① 它是功能;② 覆盖率只有三成
    /// 上下(抽 10 张专辑 3 张有),没有的专辑照旧铺静态图、用户完全无感,不存在"默认开就到处在动"
    /// 这回事;③ 它之上还有两道省电闸,真正在解码的时间比"开着"听起来少得多 —— **低电量模式**
    /// (`PlaybackCoordinator.refreshMotionCover`,连下载都不发)和**减弱动态效果**
    /// (`LyricsWindowView.artworkCard`,视图环境值只能在视图里判);④ 之后唯一的
    /// 消费面是歌词窗口那张按需打开的卡,窗口没开就完全不存在这回事。
    static let defaultMotionCoverEnabled = true
    /// Spotify Canvas 当背景:默认关。打开后只有 Spotify 本机缓存里有短片的歌才换,别的照旧。
    static let defaultSpotifyCanvasEnabled = false
    /// 暂停时是否收起成一条:默认不收,暂停时卡片留在原地比缩回去更容易接着看。
    static let defaultNotchCollapsesWhenPaused = false
    static let defaultNotchShowsEqualizer = true
    /// 音浪跟随真实音频:默认关,打开时才要「仅系统录音」授权。
    static let defaultNotchEqualizerFollowsAudio = false
    static let defaultNotchEqualizerEar = NotchEqualizerEar.right
    static let defaultNotchExpandedShowsNextLine = true
    static let defaultNotchExpandedShowsControls = true
    /// 默认开:展开时歌词那一格换成多行列表。
    static let defaultNotchExpandedLyricList = true
    static let defaultNotchExpandedLyricListLines = NotchExpandedMetrics.defaultLyricListLineCount
    /// 展开卡片里的歌词微调 + 歌名 + 歌手 + 专辑四项默认开,展开态默认高度因此多出这四行 —— 展开态本来就是
    /// "hover 之后看详细信息"的那一面。`defaultNotchExpandedShowsArtwork` 默认关。
    static let defaultNotchExpandedShowsLyricsOffset = true
    static let defaultNotchExpandedShowsArtwork = false
    static let defaultNotchExpandedShowsTrackTitle = true
    static let defaultNotchExpandedShowsArtist = true
    static let defaultNotchExpandedShowsAlbum = true
    static let defaultNotchExpandedShowsQuickActions = true
    /// 歌词行末尾那枚封面缩略图默认关:左耳已经有一枚封面(见 `defaultNotchLeftEar`),同一张图在一张卡上
    /// 出现两次没有意义。位置常量(`defaultNotchLyricRowArtworkPosition`)是"打开这一项时贴哪边"的起点。
    static let defaultNotchLyricRowShowsArtwork = false
    static let defaultNotchLyricRowArtworkPosition = NotchLyricRowArtworkPosition.right
    /// 歌词行的静止对齐,默认 `.automatic`(有对唱声部就按声部左右分,没有就左对齐):没有声部信息时
    /// 正好退化成 leading(见 `LyricsRestingAlignment.resolved(duetSide:)`),非对唱歌的观感跟 `.leading` 一样。
    static let defaultNotchLyricsAlignment = LyricsRestingAlignment.automatic
    static let defaultNotchLyricsColor = NotchLyricsColor.accent
    /// 空串 = 没选过,「自定义」那一档画白色(`NotchLyricsColor.customRGB(hex:)`)。
    static let defaultNotchLyricsColorHex = ""
    /// 灵动岛歌词行「副行」默认「下一句」:歌词行两行,提前看到下一句(05 章决策 201)。
    /// 只管灵动岛,菜单栏、触控栏的副行默认值各自定。
    static let defaultNotchSecondaryLine = LyricSecondaryLine.nextLine
    static let defaultNotchSecondaryFallback = LyricSecondaryFallback.nextLine
    /// 灵动岛歌词的字体三件,默认系统字体 / semibold / 13pt。字号的默认值与合法区间真源在 Core
    /// `NotchLyricRowMetrics`(行高不变量在那边有 selftest 钉着),这里只转发。
    static let defaultNotchFontFamilyName = ""
    static let defaultNotchFontWeight: OverlayFontWeight = .semibold
    static let defaultNotchFontSize = Double(NotchLyricRowMetrics.defaultMainFontSize)
    /// 灵动岛歌词行高度的默认值:刚好放得下文字(`NotchLyricRowMetrics.minimumRowHeight`,实际高度按字号和副行算,
    /// 默认字号下副行开着 39、关着 26)。
    static let defaultNotchLyricRowHeight = Double(NotchLyricRowMetrics.minimumRowHeight)

    // 菜单栏歌词「重置」按钮(编辑台工具栏)要恢复的那一批默认值——宽度模式 + 逐字染色 +
    // 文字/染色两个自定义色,不含 `menuBarLyricsWidth`(宽度,结构性尺寸设置)和
    // `showLyricsInMenuBar`(总开关),取舍跟悬浮歌词/灵动岛两个「重置」一致。单独命名是为了
    // init() 和重置按钮读同一份,不各自硬编码。
    /// 宽度模式的默认值。 改这个默认值影响两批人:新装的用户,以及**存量里从来没动过这一项的**
    /// 用户(键没存过就走 init() 的兜底)。动过的用户键早已落盘,不受影响。
    static let defaultMenuBarLyricsWidthMode = MenuBarLyricsWidthMode.adaptive
    /// 菜单栏没有「自动」那一档(见 LyricsRestingAlignment),默认靠左。
    static let defaultMenuBarLyricsAlignment = LyricsRestingAlignment.leading
    static let defaultMenuBarLyricsKaraoke = true
    /// 歌词旁那枚带播放进度的图标摆哪边。**在**「重置」范围内,见
    /// `MenuBarStyleDefaults.restoreDefaults()`。
    static let defaultMenuBarLyricsIconPosition = MenuBarLyricsIconPosition.leading
    /// 菜单栏歌词的位置。在「重置」范围内(`MenuBarStyleDefaults.restoreDefaults()`)。
    static let defaultMenuBarLyricsPlacement = MenuBarLyricsPlacement.statusItem
    /// 「菜单栏正中」放哪几块屏(`menuBarCenterScreen`)的两个固定取值;别的值是某块屏的 `ScreenIdentity`。
    static let menuBarCenterAllScreens = "all"
    static let menuBarCenterAutoScreen = "auto"
    /// 默认每块屏的菜单栏都放,跟状态栏那一格每块屏都有一份一致。在「重置」范围内。
    static let defaultMenuBarCenterScreen = menuBarCenterAllScreens
    /// 见 `menuBarHoverShowsControls`。默认关。在「重置」范围内,所以需要命名常量:
    /// `init()` 的兜底和重置按钮读同一份。
    static let defaultMenuBarHoverShowsControls = false
    /// 见 `menuBarShowsTitleWhenNoLyrics`。默认开:固定宽度模式下有词没词几何完全不变,这是主要收益。
    static let defaultMenuBarShowsTitleWhenNoLyrics = true
    /// 见 `overlayShowsTitleWhenNoLyrics`。默认关(菜单栏那颗默认开,两颗各管各的)。
    static let defaultOverlayShowsTitleWhenNoLyrics = false
    /// 见 `menuBarKeepsLyricsWhenPaused`。默认关:暂停收回图标是既有行为。在「重置」范围内。
    static let defaultMenuBarKeepsLyricsWhenPaused = false
    /// 菜单栏那一格显示歌词还是歌名。在「重置」范围内(`MenuBarStyleDefaults.restoreDefaults()`)。
    static let defaultMenuBarLyricsContent = MenuBarLyricsContent.lyrics
    /// 见 `menuBarTranslationInline`。在「重置」范围内。
    static let defaultMenuBarTranslationInline = false
    static let defaultMenuBarLyricsTextColorHex = ""
    static let defaultMenuBarLyricsFillColorHex = ""
    /// 菜单栏歌词的字体族。空串 = 跟随系统菜单栏(`FontFamilyPicker` 那套"空串 = 跟随系统"哨兵,
    /// 跟悬浮歌词 `fontFamilyName` / 灵动岛 `notchFontFamilyName` 同一条规则,别为这一面另起一套)。
    /// 在「重置」范围内。
    static let defaultMenuBarLyricsFontFamily = ""
    /// 菜单栏歌词的粗细。类型直接复用 `OverlayFontWeight`(LyrimuseCore 里那条六档阶梯):
    /// 名字带 Overlay,但跟 `LyricsRestingAlignment` 一样是跨展示面共用的纯枚举,六档、显示名、
    /// Font.Weight 映射三处都是现成的;真要统一命名时连 04 章一起改。默认 `.regular` ——
    /// `NSFont.systemFont(ofSize: 菜单栏字号, weight: .regular)` 跟 `NSFont.menuBarFont(ofSize: 0)`
    /// 逐点同宽同高。在「重置」范围内(工具栏有它自己的入口,但跟两个自定义色一样是这行字的纯样式)。
    static let defaultMenuBarLyricsFontWeight = OverlayFontWeight.regular
    /// 菜单栏歌词字号。**0 = 跟随系统菜单栏字号**,非 0 = 用户指定的点数,合法区间见
    /// `MenuBarMarqueeRenderer.fontSizeRange`(10…16:状态栏项按钮恒 22pt 高,17pt 的行高 23 就
    /// 装不下)。滑杆拖回系统字号那一格时存回 0 而不是 13,保住「跟随」语义 —— 不写死系统当前的
    /// 数字,理由同 `MenuBarMarqueeRenderer.font`。
    static let defaultMenuBarLyricsFontSize: CGFloat = 0
    /// 菜单栏歌词的副行。默认 `.nextLine`(提前看到下一句),跟灵动岛的 `defaultNotchSecondaryLine` 各管各的。
    /// 代价:开副行要把主行从 13pt 压到 10pt(项高不变,仍是 22pt)、「字号」滑杆随之让位,
    /// 见 `LyricSecondaryLine` 与 06 章「副行:双排歌词」。别改成 `.off`:没存过这个键的存量配置升级后第二行会消失,
    /// 见 06 章决策 130。
    static let defaultMenuBarSecondaryLine = LyricSecondaryLine.nextLine
    static let defaultMenuBarSecondaryFallback = LyricSecondaryFallback.nextLine

    // 「歌词显示 › 触控栏」那一段十项的默认值:`init()` 的 fallback 和 `TouchBarStyleDefaults.restoreDefaults()` 读同一组。
    // 字号的默认值在 Core(`TouchBarLyricsStyle.defaultFontSize`)。取值见 17 章决策 31、33。
    static let defaultTouchBarLyricsKaraoke = true
    static let defaultTouchBarLyricsColorMode = TouchBarLyricsColorMode.cover
    /// 空 = 还没选过,「自定义」那一档先画白色。
    static let defaultTouchBarLyricsColorHex = ""
    static let defaultTouchBarShowsArtwork = false
    static let defaultTouchBarShowsControls = false
    static let defaultTouchBarSecondaryLine = LyricSecondaryLine.nextLine
    static let defaultTouchBarSecondaryFallback = LyricSecondaryFallback.nextLine
    static let defaultTouchBarArtworkSide = TouchBarSide.leading
    static let defaultTouchBarControlsSide = TouchBarSide.leading
    static let defaultTouchBarLyricsAlignment = LyricsRestingAlignment.automatic
    static let defaultTouchBarHidesControlStrip = true
    static let defaultTouchBarExpandOnPlay = false
    static let defaultTouchBarShowsMoreKey = true
    static let defaultTouchBarHidesCollapseKey = false
    static let defaultTouchBarCollapseWhenPaused = false
    static let defaultTouchBarPauseCollapseDelaySecs = TouchBarAutoPresent.defaultPauseCollapseDelaySecs
    static let defaultTouchBarCollapseWhenNoLyrics = false
    static let defaultTouchBarCollapseWhileTyping = false
    static let defaultTouchBarCollapseInApps: Set<String> = []

    /// 存取偏好都经它。别把 `defaults` 改成能赋值的存储属性:`init` 里几百处存取跟着变慢,优化编译单这一个函数就要十几分钟
    /// (15 章决策 208)。
    private let defaultsSlot: DefaultsSlot
    private var defaults: UserDefaults { defaultsSlot.current }

    /// 悬浮歌词 / 灵动岛的「卡拉OK效果」:这一面要不要按逐字时间轴填色。关掉就把
    /// 有逐字数据的行压成整行高亮(`SyncedLyricLine.lineLevel`),没有逐字数据的歌本来就是整行。
    ///
    /// 按形态各一颗(悬浮歌词 →「文字」浮层,灵动岛 →「歌词行」浮层,菜单栏 → 既有的
    /// `menuBarLyricsKaraoke`):卡拉OK是某个面怎么画的问题,跟繁简 / 罗马音那类改歌词内容本身的
    /// 设置不是一类,所以不做成引擎层的全局开关。歌词窗口完整 / 迷你尺寸各一颗:`lyricsWindowLyricsKaraoke` /
    /// `lyricsWindowMiniLyricsKaraoke`。
    ///
    /// didSet 只写 UserDefaults;生效靠各展示面的 playback 模型订阅这个 @Published 重新压行,
    /// 见 `OverlayPlayback` / `NotchPlayback` 的 `currentLine` 订阅。
    @Published var overlayLyricsKaraoke: Bool {
        didSet { defaults.set(overlayLyricsKaraoke, forKey: Keys.overlayLyricsKaraoke) }
    }
    @Published var notchLyricsKaraoke: Bool {
        didSet { defaults.set(notchLyricsKaraoke, forKey: Keys.notchLyricsKaraoke) }
    }
    /// 这台机器上曾经出现过中文歌词。只置不清 —— 一个已经露出来的设置不该因为"这首歌
    /// 不是中文"就消失。跨启动持久化:第一次会话里听过中文歌、第二次会话直接开设置页也
    /// 要看得见。
    @Published var hasSeenChineseLyrics: Bool {
        didSet { defaults.set(hasSeenChineseLyrics, forKey: Keys.hasSeenChineseLyrics) }
    }
    /// 「⌘+拖拽可以挪动菜单栏图标」这条提示有没有展示过。跟 hasSeenChineseLyrics 同一种
    /// 一次性语义,但方向相反 —— 那个是"条件成立就一直显示",这个是"展示过一次就永远
    /// 不再显示"(见 MenuBarStatusItem.start() 里的调用点)。macOS 没有 API 能保证菜单栏图标的
    /// 位置,唯一可靠的办法就是引导用户自己拖拽。
    @Published var hasShownMenuBarPositionHint: Bool {
        didSet { defaults.set(hasShownMenuBarPositionHint, forKey: Keys.hasShownMenuBarPositionHint) }
    }

    /// 「接收测试版更新」。开了之后 Sparkle 改读版本最高的那个 Release(含预发布)自己 tag 目录下的
    /// appcast,并放行 beta channel;关着只读 Info.plist 那个 latest 地址(GitHub 的 latest 不含预发布)。
    /// 这是**这台机器**的偏好、不随配置搬家(ConfigPortability.machineLocalDefaultsKeys):测试版本来
    /// 就是「只给自己另一台机器试」。didSet 通知 SparkleUpdaterManager 立刻重算 feed 并在后台查一次,
    /// 让开关有即时反馈,不用等下一次周期检查。机制与取舍见 Core UpdateChannel 头注、15 章决策 11。
    @Published var receiveBetaUpdates: Bool {
        didSet {
            defaults.set(receiveBetaUpdates, forKey: Keys.receiveBetaUpdates)
            SparkleUpdaterManager.shared.betaChannelPreferenceChanged(enabled: receiveBetaUpdates)
        }
    }

    /// 「更新源」:检查更新读镜像还是 GitHub,自动档按系统地区挑、取不到再换另一个(Core `UpdateSource`、15 章决策 167)。
    /// didSet 让 SparkleUpdaterManager 换源后在后台查一次。
    @Published var updateSource: UpdateSource.Preference {
        didSet {
            guard updateSource != oldValue else { return }
            defaults.set(updateSource.rawValue, forKey: Keys.updateSource)
            SparkleUpdaterManager.shared.updateSourcePreferenceChanged()
        }
    }

    /// 「发送匿名使用数据」,默认开。didSet 通知 TelemetryService:关掉时清空记下的活动、不再发,打开时排一次检查。
    /// 发什么见 Core `Telemetry` 头注、14 章决策 149。
    @Published var telemetryEnabled: Bool {
        didSet {
            defaults.set(telemetryEnabled, forKey: Keys.telemetryEnabled)
            TelemetryService.shared.preferenceChanged(enabled: telemetryEnabled)
        }
    }

    /// 「自动跳过 YouTube Music 广告」,默认关。开着时 YT Music 网页广告一放出「跳过」键就替用户按一次
    /// (只按平台已经放出来的键,不可跳过的广告照常播),门槛轮询与按键在 `YouTubeMusicAdSkipCenter`,
    /// 判据在 Core `YouTubeMusicAdAutoSkip`。要「辅助功能」权限。
    @Published var youTubeMusicAutoSkipAds: Bool {
        didSet { defaults.set(youTubeMusicAutoSkipAds, forKey: Keys.youTubeMusicAutoSkipAds) }
    }

    /// 系统首选语言列表里有没有中文(系统设成英文、列表里加了中文的人照样在听中文歌)。只看系统、不看界面语言,
    /// 给繁简卡的显隐用(`ChineseVariant.settingsCardShown` 另外看界面语言);默认值和排列用 `UserLanguagePreference`。
    /// 只在启动时算一次就够了(系统语言不会在 App 运行期间变)。
    static let userReadsChinese: Bool = UserLanguagePreference.legacyReadsChinese(preferredLanguages: Locale.preferredLanguages)

    /// 「显示译文」(歌词窗口、悬浮歌词两份)没改过时的默认值:界面语言手动选了就看它是不是中文,跟随系统时
    /// 看系统首选语言列表里有没有中文。老用户升级时的处理见 init 里 `translationDefaultPinned`。
    static var showTranslationDefault: Bool {
        UserLanguagePreference.readsChinese(appLanguageOverride: L10n.languageOverride,
                                            preferredLanguages: Locale.preferredLanguages)
    }

    /// 首选的是不是简体中文(播放器图标网格的排序用,见 `PlaybackPlayer.displayOrder`):界面实际用的是不是简体包
    /// (`UserLanguagePreference.prefersSimplifiedChinese`,跟随系统时同 `L10n.current` 按首选语言列表协商)。跟「读不读中文」
    /// 不是同一件事:繁体中文(台/港/澳)用户在国内三家播放器上的使用率跟英文用户更接近,不并进简体那一档。
    /// 系统标签的简繁判据在 `UILanguage.isTraditionalChineseTag`:含 hans 一定简体,含 hant 或没写 Hans 的粤语认成繁体,
    /// 都没写才看 -TW / -HK / -MO 地区码。
    nonisolated static var userReadsSimplifiedChinese: Bool {
        UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: L10n.languageOverride,
                                                        preferredLanguages: systemLanguages)
    }
    private static let systemLanguages = Locale.preferredLanguages

    /// 老用户没碰过的「显示译文」开关补存只看系统的旧默认值(`UserLanguagePreference.pinnedLegacyDefault`)。
    private static func pinLegacyTranslationDefault(_ key: String, in defaults: UserDefaults, migrated: Bool, current: Bool) {
        guard let keep = UserLanguagePreference.pinnedLegacyDefault(
            stored: defaults.object(forKey: key) as? Bool,
            completedOnboarding: defaults.bool(forKey: Keys.hasCompletedOnboarding),
            migrated: migrated, legacy: userReadsChinese, current: current) else { return }
        defaults.set(keep, forKey: key)
    }

    /// 歌词正文显示成简体还是繁体。默认 .off:原样显示歌词源给的写法,不做任何转换。
    @Published var lyricsChineseVariant: ChineseVariant {
        didSet { defaults.set(lyricsChineseVariant.rawValue, forKey: Keys.lyricsChineseVariant) }
    }
    /// 日语读音标成罗马字还是只给汉字标平假名(`romanizationScripts` 里日语开着时才起作用)。
    @Published var japaneseReadingStyle: JapaneseReadingStyle {
        didSet { defaults.set(japaneseReadingStyle.rawValue, forKey: Keys.japaneseReadingStyle) }
    }
    /// 逐词读音标在字的上方还是下方(所有按组标读音的展示面共用;整行显示的读音不受影响)。
    /// 歌词管理预览和设置读音卡的示例按同一个键直读(`LyricsRubyLine` 的 `@AppStorage`),改键名两处一起改。
    @Published var perWordReadingPosition: PerWordReadingPosition {
        didSet { defaults.set(perWordReadingPosition.rawValue, forKey: Keys.perWordReadingPosition) }
    }
    /// 歌词窗口(完整 / 迷你共用)显不显示读音:罗马音行与逐词注音。悬浮歌词那份是 `overlayShowRomanization`,
    /// 灵动岛 / 菜单栏 / 触控栏在各自的「副行」里选。键名 `np:showRomanization` 不带歌词窗口前缀,改名等于丢掉
    /// 老用户的设置,别动。见 04 章决策 42。
    @Published var showRomanization: Bool {
        didSet { defaults.set(showRomanization, forKey: Keys.showRomanization) }
    }
    /// 插了广告的 Spotify 单集听着声音对文字稿的时间(`PodcastTranscriptAligner`)。默认 `false`。
    @Published var podcastTranscriptFollowsAudio: Bool {
        didSet { defaults.set(podcastTranscriptFollowsAudio, forKey: Keys.podcastTranscriptFollowsAudio) }
    }
    /// 歌词和歌曲的时长对不上、在放 MV 或电台时,自动听声音校准歌词(`SongLyricsAligner`)。默认 `false`。
    @Published var lyricsAutoAlign: Bool {
        didSet { defaults.set(lyricsAutoAlign, forKey: Keys.lyricsAutoAlign) }
    }
    /// 悬浮歌词 / 灵动岛 / 菜单栏按各自的宽度拆开放不下的长句(LocalPlaybackSource.splitsLongLyricLines)。
    /// 歌词窗口不受影响。
    @Published var splitLongLyricLines: Bool {
        didSet { defaults.set(splitLongLyricLines, forKey: Keys.splitLongLyricLines) }
    }
    /// 同上三面,连续几句很短的并成一句(LocalPlaybackSource.mergesShortLyricLines)。
    @Published var mergeShortLyricLines: Bool {
        didSet { defaults.set(mergeShortLyricLines, forKey: Keys.mergeShortLyricLines) }
    }

    /// 要给哪几种文字标罗马音(日文/韩文/中文各自可开关)。存 OptionSet 的 rawValue。
    ///
    /// 跟各展示面的「读音」开关是两层:那些管"画不画读音这一行"(悬浮歌词 `overlayShowRomanization`、
    /// 歌词窗口 `showRomanization`、灵动岛 / 菜单栏 / 触控栏的副行),这个决定**哪些语言**会产出读音,
    /// 所有展示面共用一份。哪一面关着读音,这里的选择对那一面不起作用,但也不会被清掉。
    @Published var romanizationScripts: RomanizationScripts {
        didSet {
            // 跟随界面语言换默认值时不落盘:没落盘 = 用户没手动改过,下次切语言或重启还按语言算。
            guard !applyingLanguageDefaultRomanization else { return }
            defaults.set(romanizationScripts.rawValue, forKey: Keys.romanizationScripts)
        }
    }
    /// 歌词窗口(完整 / 迷你共用)显不显示译文。悬浮歌词那份是 `overlayShowTranslation`;键名同 `showRomanization`
    /// 那条,别动。
    @Published var showTranslation: Bool {
        didSet { defaults.set(showTranslation, forKey: Keys.showTranslation) }
    }
    /// 悬浮歌词显不显示读音 / 译文,跟歌词窗口那份(`showRomanization` / `showTranslation`)各管各的。
    /// 默认值跟歌词窗口那份同一套(读音开、译文按读不读中文),迁移规则见 init 里 `overlayContentTogglesMigrated`
    /// 那一段。见 04 章决策 42。
    @Published var overlayShowRomanization: Bool {
        didSet { defaults.set(overlayShowRomanization, forKey: Keys.overlayShowRomanization) }
    }
    @Published var overlayShowTranslation: Bool {
        didSet { defaults.set(overlayShowTranslation, forKey: Keys.overlayShowTranslation) }
    }
    /// 静默启动:启动时不打开任何窗口,只留菜单栏图标;开机自启和手动打开都一样,已开着的歌词展示照常。
    /// 启动时开哪些窗口按 Core `LaunchWindowPlan` 判定。默认关。
    @Published var silentLaunch: Bool {
        didSet {
            defaults.set(silentLaunch, forKey: Keys.silentLaunch)
            // 打开时顺带关掉「在 Dock 中显示」,只留菜单栏图标;之后用户再把 Dock 打开不拦(14 章决策 62)。
            if silentLaunch, !oldValue { showInDock = false }
        }
    }
    @Published var launchAtLoginEnabled: Bool {
        didSet {
            defaults.set(launchAtLoginEnabled, forKey: Keys.launchAtLoginEnabled)
            guard !syncingLaunchAtLoginFromSystem else { return }
            LoginItemManager.shared.setEnabled(launchAtLoginEnabled)
        }
    }
    private var syncingLaunchAtLoginFromSystem = false

    /// 按系统「登录项」的真实状态校正开机启动开关,不注册也不注销。用户在「系统设置 › 通用 › 登录项」里
    /// 关掉或打开过 Lyrimuse 时,这里的开关要跟着说实话:只信自己记的值,勾亮着开机却不启动。
    /// 系统给不出结论(`systemSaysEnabled == nil`)时不动。
    func syncLaunchAtLoginFromSystem() {
        guard let actual = LoginItemManager.shared.systemSaysEnabled, actual != launchAtLoginEnabled else { return }
        syncingLaunchAtLoginFromSystem = true
        launchAtLoginEnabled = actual
        syncingLaunchAtLoginFromSystem = false
    }
    // 打开 Lyrimuse 时顺带唤起的播放器集合——只在 AppDelegate.applicationDidFinishLaunching
    // 里读一次(见那边的调用点),不是"实时生效"的开关,didSet 只负责持久化。默认空:
    // "自动启动另一个 App"这类有侵入性的行为,不该在用户没有主动选择的情况下发生。
    // 存 rawValue 数组(排序,写盘稳定);「自动识别」永远不在里面。见 LyrimuseCore.PlayerLinkage 头注。
    @Published var launchPlayersOnLyrimuseOpen: Set<PlaybackPlayer> {
        didSet { defaults.set(launchPlayersOnLyrimuseOpen.map(\.rawValue).sorted(), forKey: Keys.launchPlayersOnLyrimuseOpen) }
    }
    // 「跟随播放器退出」:勾选的播放器全部退出后 Lyrimuse 也退,默认空 = 关。判定与宽限
    // 在 PlayerLinkage,监听在 PlayerQuitWatcher。
    @Published var quitWithPlayers: Set<PlaybackPlayer> {
        didSet { defaults.set(quitWithPlayers.map(\.rawValue).sorted(), forKey: Keys.quitWithPlayers) }
    }
    // 引擎常驻服务的装/卸开关——跟 launchAtLoginEnabled 同样的写法，但默认值不能
    // 照抄成 true:不能在 init() 阶段就静默装一个 LaunchAgent。首次安装发生在引导走到
    // 「让它跑起来」那一页时(自动开始、页面上显示真实的安装与结果，见 OnboardingFlow.autoStartsBackgroundService)。
    @Published var engineServiceEnabled: Bool {
        didSet {
            defaults.set(engineServiceEnabled, forKey: Keys.engineServiceEnabled)
            EngineServiceManager.setEnabled(engineServiceEnabled)
        }
    }
    // 是否在 Dock 里显示图标(以及连带出现在 Cmd-Tab 里),默认 true(见下面 init() 的
    // 兜底值)。跟 launchAtLoginEnabled 同样的写法,直接在 didSet 里调用生效(而不是像
    // classicOverlayEnabled 那样只负责持久化、把"生效"这一步挪到 View 层)——
    // NSApp.setActivationPolicy 是纯 AppKit 调用,不依赖任何其它单例,不存在
    // "AppSettings.init() 时那个单例还没构造好"的循环初始化风险,可以放心直接在这里调用。
    @Published var showInDock: Bool {
        didSet {
            defaults.set(showInDock, forKey: Keys.showInDock)
            NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
            if showInDock { FestivalDockIconController.shared.dockTileAppeared() }
        }
    }
    /// 放歌时在 Dock 图标底边画播放进度(`DockProgressController`),「在 Dock 中显示」关着时不起作用。默认关。
    @Published var showsDockProgress: Bool {
        didSet { defaults.set(showsDockProgress, forKey: Keys.showsDockProgress) }
    }
    /// 换歌时弹一条系统通知(`NowPlayingNotifier`,投递时现读)。通知授权由设置页打开开关时请求。
    @Published var nowPlayingNotifications: Bool {
        didSet { defaults.set(nowPlayingNotifications, forKey: Keys.nowPlayingNotifications) }
    }
    /// 网页歌词(`WebLyricsServer`,19 章)。默认关:开着就监听一个本机端口。
    @Published var webLyricsEnabled: Bool {
        didSet { defaults.set(webLyricsEnabled, forKey: Keys.webLyricsEnabled) }
    }
    /// 别的设备能不能打开。关着时只绑 127.0.0.1。
    @Published var webLyricsAllowLAN: Bool {
        didSet { defaults.set(webLyricsAllowLAN, forKey: Keys.webLyricsAllowLAN) }
    }
    /// 别的设备能不能点副屏上的播放控制和歌词。本机打开的副屏不受它管。
    @Published var webLyricsAllowLANControl: Bool {
        didSet { defaults.set(webLyricsAllowLANControl, forKey: Keys.webLyricsAllowLANControl) }
    }
    /// 局域网链接里的密钥,第一次用到时生成,之后不变(手机上存的书签一直有效),只在点「重新生成链接」时换。本机专属,不进配置备份。
    @Published private(set) var webLyricsToken: String
    /// 本地服务的端口(`WebLyricsPort`)。
    @Published var webLyricsPort: Int {
        didSet { defaults.set(webLyricsPort, forKey: Keys.webLyricsPort) }
    }

    /// 换一把新密钥:旧的局域网链接立刻失效,连着的别的设备由 `WebLyricsServer` 断开。
    func regenerateWebLyricsToken() {
        let token = WebLyricsAccess.makeToken()
        defaults.set(token, forKey: Keys.webLyricsToken)
        webLyricsToken = token
    }
    /// OBS 输出(`WebLyricsServer.obs`):在「歌词显示 › 悬浮歌词」那张卡里开。默认关。
    @Published var obsLyricsEnabled: Bool {
        didSet { defaults.set(obsLyricsEnabled, forKey: Keys.obsLyricsEnabled) }
    }
    /// 别的电脑上的 OBS 能不能打开。关着时只绑 127.0.0.1。
    @Published var obsLyricsAllowLAN: Bool {
        didSet { defaults.set(obsLyricsAllowLAN, forKey: Keys.obsLyricsAllowLAN) }
    }
    /// OBS 页左上角的歌名卡(歌名、歌手、专辑、封面)什么时候显示,见 `WebLyricsObsPayload.SongCard`。
    @Published var obsSongCard: WebLyricsObsPayload.SongCard {
        didSet { defaults.set(obsSongCard.rawValue, forKey: Keys.obsSongCard) }
    }
    /// OBS 局域网链接里的密钥,同 `webLyricsToken` 但另一把。本机专属,不进配置备份。
    @Published private(set) var obsLyricsToken: String
    @Published var obsLyricsPort: Int {
        didSet { defaults.set(obsLyricsPort, forKey: Keys.obsLyricsPort) }
    }

    func regenerateObsLyricsToken() {
        let token = WebLyricsAccess.makeToken()
        defaults.set(token, forKey: Keys.obsLyricsToken)
        obsLyricsToken = token
    }
    /// 「统计来源」:两个账号都连着时停播页、播放记录、菜单栏「今日收听」读哪一边(`ListeningStatsHub`)。默认自动。
    @Published var listeningStatsSource: ListeningStatsSourcePreference {
        didSet { defaults.set(listeningStatsSource.rawValue, forKey: Keys.listeningStatsSource) }
    }
    /// Discord「正在听」(`DiscordPresenceController`)。默认关。
    @Published var discordPresenceEnabled: Bool {
        didSet { defaults.set(discordPresenceEnabled, forKey: Keys.discordPresenceEnabled) }
    }
    /// 好友列表里「正在听」后面写什么。
    @Published var discordStatusDisplay: DiscordPresence.StatusLine {
        didSet { defaults.set(discordStatusDisplay.rawValue, forKey: Keys.discordStatusDisplay) }
    }
    /// 资料卡「正在听 ××」里的 ××(`DiscordPresence.ListeningName`)。默认播放器。
    @Published var discordListeningName: DiscordPresence.ListeningName {
        didSet { defaults.set(discordListeningName.rawValue, forKey: Keys.discordListeningName) }
    }
    /// 暂停时保留状态(不带进度条);关着时暂停满 `DiscordPresence.pauseGrace` 就清掉。
    @Published var discordKeepWhenPaused: Bool {
        didSet { defaults.set(discordKeepWhenPaused, forKey: Keys.discordKeepWhenPaused) }
    }
    /// 不显示到 Discord 的播放器(bundle id,浏览器按宿主 App 算)。空 = 全部显示。
    @Published var discordExcludedBundles: Set<String> {
        didSet { defaults.set(discordExcludedBundles.sorted(), forKey: Keys.discordExcludedBundles) }
    }
    /// 在放时封面右下角的角标(`DiscordPresence.Badge`)。默认 Lyrimuse。
    @Published var discordBadge: DiscordPresence.Badge {
        didSet { defaults.set(discordBadge.rawValue, forKey: Keys.discordBadge) }
    }
    /// 资料卡底下的按钮(`DiscordPresence.buttons`)。「在 XX 上收听」链到这首的歌曲页,默认关;「获取 Lyrimuse」链到官网,
    /// 默认开,另外两个都开着时让位(同 Music Presence 的「Get this status」,全新安装 `show_branding` 为 true)。
    @Published var discordButtonListen: Bool {
        didSet { defaults.set(discordButtonListen, forKey: Keys.discordButtonListen) }
    }
    @Published var discordButtonGetLyrimuse: Bool {
        didSet { defaults.set(discordButtonGetLyrimuse, forKey: Keys.discordButtonGetLyrimuse) }
    }
    /// 自定义按钮:开着、文字和链接都有效时才带上。
    @Published var discordCustomButtonEnabled: Bool {
        didSet { defaults.set(discordCustomButtonEnabled, forKey: Keys.discordCustomButtonEnabled) }
    }
    @Published var discordCustomButtonLabel: String {
        didSet { defaults.set(discordCustomButtonLabel, forKey: Keys.discordCustomButtonLabel) }
    }
    @Published var discordCustomButtonURL: String {
        didSet { defaults.set(discordCustomButtonURL, forKey: Keys.discordCustomButtonURL) }
    }
    /// 资料卡上的字怎么排、哪些不显示(`DiscordPresence.Layout`)。「隐私」段:不显示是哪首歌(默认关);「显示内容」段:
    /// 歌曲信息三行各写什么(默认歌名 / 歌手 / 专辑)、歌手专辑前加说明(默认关)、显示进度条(默认开)。
    @Published var discordHideSongInfo: Bool {
        didSet { defaults.set(discordHideSongInfo, forKey: Keys.discordHideSongInfo) }
    }
    @Published var discordLine1: DiscordPresence.LineContent {
        didSet { defaults.set(discordLine1.rawValue, forKey: Keys.discordLine1) }
    }
    @Published var discordLine2: DiscordPresence.LineContent {
        didSet { defaults.set(discordLine2.rawValue, forKey: Keys.discordLine2) }
    }
    @Published var discordLine3: DiscordPresence.LineContent {
        didSet { defaults.set(discordLine3.rawValue, forKey: Keys.discordLine3) }
    }
    @Published var discordShowProgress: Bool {
        didSet { defaults.set(discordShowProgress, forKey: Keys.discordShowProgress) }
    }
    @Published var discordLabelArtistAlbum: Bool {
        didSet { defaults.set(discordLabelArtistAlbum, forKey: Keys.discordLabelArtistAlbum) }
    }
    @Published var showNextLinePreview: Bool {
        didSet { defaults.set(showNextLinePreview, forKey: Keys.showNextLinePreview) }
    }
    /// 悬浮歌词的对齐方式覆盖。只有 `LyricsOverlayView` 读它,消费方分工见
    /// `OverlayDuetAlignmentOverride` 声明处注释。
    @Published var overlayDuetAlignmentOverride: OverlayDuetAlignmentOverride {
        didSet {
            defaults.set(overlayDuetAlignmentOverride.rawValue, forKey: Keys.overlayDuetAlignmentOverride)
        }
    }
    /// 悬浮歌词一行放不下时换行还是滚动。同样只有 `LyricsOverlayView` 读它,取舍见
    /// `OverlayLineOverflow` 声明处注释。
    @Published var overlayLineOverflow: OverlayLineOverflow {
        didSet { defaults.set(overlayLineOverflow.rawValue, forKey: Keys.overlayLineOverflow) }
    }
    /// 悬浮歌词换句时,下一句从它的位置移到当前行(仿 LyricsX)。只有 `LyricsOverlayView` 读它,见 04 章决策 52。
    @Published var overlayLineChangeAnimation: Bool {
        didSet { defaults.set(overlayLineChangeAnimation, forKey: Keys.overlayLineChangeAnimation) }
    }
    /// 悬浮歌词的下一句跟在下面,还是跟当前句上下交替(见 `OverlayNextLineArrangement`)。只有 `LyricsOverlayView` 读它。
    @Published var overlayNextLineArrangement: OverlayNextLineArrangement {
        didSet { defaults.set(overlayNextLineArrangement.rawValue, forKey: Keys.overlayNextLineArrangement) }
    }
    /// 悬浮歌词卡片里读音 / 译文 / 下一句各自离上一行多远(pt)。存原值,读的地方夹回范围,见 `OverlayRowSpacing`。
    @Published var overlayRomanizationSpacing: Double {
        didSet { defaults.set(overlayRomanizationSpacing, forKey: Keys.overlayRomanizationSpacing) }
    }
    @Published var overlayTranslationSpacing: Double {
        didSet { defaults.set(overlayTranslationSpacing, forKey: Keys.overlayTranslationSpacing) }
    }
    @Published var overlayNextLineSpacing: Double {
        didSet { defaults.set(overlayNextLineSpacing, forKey: Keys.overlayNextLineSpacing) }
    }
    /// 上面三项合成一组(夹回范围)。
    var overlayRowSpacing: OverlayRowSpacing.Values {
        .init(romanization: overlayRomanizationSpacing, translation: overlayTranslationSpacing,
              nextLine: overlayNextLineSpacing)
    }
    /// 悬浮歌词读音 / 译文 / 下一句的字号占主句的比例。存原值,读的地方夹回范围,见 `OverlayRowFontScale`。
    @Published var overlayRomanizationScale: Double {
        didSet {
            defaults.set(overlayRomanizationScale, forKey: Keys.overlayRomanizationScale)
            recomputeFonts()
        }
    }
    @Published var overlayTranslationScale: Double {
        didSet {
            defaults.set(overlayTranslationScale, forKey: Keys.overlayTranslationScale)
            recomputeFonts()
        }
    }
    @Published var overlayNextLineScale: Double {
        didSet {
            defaults.set(overlayNextLineScale, forKey: Keys.overlayNextLineScale)
            recomputeFonts()
        }
    }
    /// 上面三项合成一组(夹回范围)。
    var overlayRowFontScale: OverlayRowFontScale.Values {
        .init(romanization: overlayRomanizationScale, translation: overlayTranslationScale,
              nextLine: overlayNextLineScale)
    }
    // 默认关闭:状态栏平时只是个不起眼的小图标,打开后会换成当前歌词行的文字,占用
    // 面积明显变大——不应该在谁都没主动选择的情况下就改变状态栏原有的观感。
    @Published var showLyricsInMenuBar: Bool {
        didSet { defaults.set(showLyricsInMenuBar, forKey: Keys.showLyricsInMenuBar) }
    }
    // 触控栏歌词:功能栏里那枚图标 + 轻点展开的整条歌词(TouchBarLyricsController)。默认关,跟
    // showLyricsInMenuBar 同一个道理:开了要多占功能栏一格。
    @Published var showLyricsInTouchBar: Bool {
        didSet { defaults.set(showLyricsInTouchBar, forKey: Keys.showLyricsInTouchBar) }
    }
    // 实时活动:交给系统显示在菜单栏或系统灵动岛里的那一枚(LiveActivityController)。默认关。
    @Published var showLiveActivity: Bool {
        didSet { defaults.set(showLiveActivity, forKey: Keys.showLiveActivity) }
    }
    private static func liveActivityCardLines(stored: Int?) -> Int {
        stored.flatMap { LiveActivityCardMetrics.listLineChoices.contains($0) ? $0 : nil } ?? LiveActivityCardMetrics.defaultListLines
    }
    // 实时活动点开后的卡片用哪套样式、每套开着哪些内容、歌词列表几行,和胶囊的样式、每种样式多宽。
    @Published var liveActivityCardStyle: LiveActivityCardStyle {
        didSet { defaults.set(liveActivityCardStyle.rawValue, forKey: Keys.liveActivityCardStyle) }
    }
    @Published var liveActivityCardOptions: LiveActivityCardOptionStore {
        didSet {
            if let json = liveActivityCardOptions.json {
                defaults.set(json, forKey: Keys.liveActivityCardItems)
            } else {
                defaults.removeObject(forKey: Keys.liveActivityCardItems)
            }
        }
    }
    @Published var liveActivityCardLines: Int {
        didSet { defaults.set(liveActivityCardLines, forKey: Keys.liveActivityCardLines) }
    }
    @Published var liveActivityPillStyle: LiveActivityPillStyle {
        didSet { defaults.set(liveActivityPillStyle.rawValue, forKey: Keys.liveActivityPillStyle) }
    }
    /// 自选的左右内容。nil = 用三种样式之一(`liveActivityPillStyle`),那三种一直存在老的键里。读写都走 `liveActivityPill`。
    @Published var liveActivityPillSides: LiveActivityPillSides? {
        didSet {
            if let name = liveActivityPillSides?.name {
                defaults.set(name, forKey: Keys.liveActivityPillSides)
            } else {
                defaults.removeObject(forKey: Keys.liveActivityPillSides)
            }
        }
    }
    /// 菜单栏胶囊此刻左右各放什么。
    var liveActivityPill: LiveActivityPillSides {
        get { liveActivityPillSides ?? .init(style: liveActivityPillStyle) }
        set {
            if let style = newValue.style {
                if liveActivityPillStyle != style { liveActivityPillStyle = style }
                if liveActivityPillSides != nil { liveActivityPillSides = nil }
            } else if liveActivityPillSides != newValue {
                liveActivityPillSides = newValue
            }
        }
    }
    @Published var liveActivityPillWidths: LiveActivityPillWidthStore {
        didSet {
            if let json = liveActivityPillWidths.json {
                defaults.set(json, forKey: Keys.liveActivityPillWidths)
            } else {
                defaults.removeObject(forKey: Keys.liveActivityPillWidths)
            }
        }
    }
    // 触控栏歌词那一段的外观与布局:卡拉OK效果、歌词颜色(连同自选色)、暗部亮度、字号、显示封面 / 播放控制(连同各自的位置)、对齐方式、
    // 副行、展开时隐藏功能栏(TouchBarLyricsController 订阅,改了当场生效)。字号存原值,越界由用的地方夹回 `TouchBarLyricsStyle.fontSizeRange`。
    @Published var touchBarLyricsKaraoke: Bool {
        didSet { defaults.set(touchBarLyricsKaraoke, forKey: Keys.touchBarLyricsKaraoke) }
    }
    @Published var touchBarLyricsColorMode: TouchBarLyricsColorMode {
        didSet { defaults.set(touchBarLyricsColorMode.rawValue, forKey: Keys.touchBarLyricsColorMode) }
    }
    @Published var touchBarLyricsColorHex: String {
        didSet { defaults.set(touchBarLyricsColorHex, forKey: Keys.touchBarLyricsColorHex) }
    }
    /// 存原值,越界由用的地方夹回 `TouchBarLyricsStyle.dimLevelRange`。
    @Published var touchBarLyricsDimLevel: Double {
        didSet { defaults.set(touchBarLyricsDimLevel, forKey: Keys.touchBarLyricsDimLevel) }
    }
    @Published var touchBarLyricsFontSize: Double {
        didSet { defaults.set(touchBarLyricsFontSize, forKey: Keys.touchBarLyricsFontSize) }
    }
    @Published var touchBarShowsArtwork: Bool {
        didSet { defaults.set(touchBarShowsArtwork, forKey: Keys.touchBarShowsArtwork) }
    }
    @Published var touchBarShowsControls: Bool {
        didSet { defaults.set(touchBarShowsControls, forKey: Keys.touchBarShowsControls) }
    }
    /// 触控栏歌词的副行(跟灵动岛 / 菜单栏同一个四选一,各存各的键),默认「下一句」。开着时两行的字号由触控栏的高定
    /// (`TouchBarLyricsStyle.twoRowMainFontSize` / `twoRowSecondaryFontSize`),`touchBarLyricsFontSize` 不生效。
    @Published var touchBarSecondaryLine: LyricSecondaryLine {
        didSet { defaults.set(touchBarSecondaryLine.rawValue, forKey: Keys.touchBarSecondaryLine) }
    }
    /// 副行选了译文 / 读音、这首却一句都没有时:改显示下一句(默认)或只显示歌词(收成一行,`touchBarLyricsFontSize` 生效)。
    /// 按整首判,见 Core `LyricSecondaryLine.resolved(in:fallback:)`。
    @Published var touchBarSecondaryFallback: LyricSecondaryFallback {
        didSet { defaults.set(touchBarSecondaryFallback.rawValue, forKey: Keys.touchBarSecondaryFallback) }
    }
    /// 触控栏展开态里封面、三键各自摆在歌词哪一边(Core `TouchBarSide`),默认都在左边。
    @Published var touchBarArtworkSide: TouchBarSide {
        didSet { defaults.set(touchBarArtworkSide.rawValue, forKey: Keys.touchBarArtworkSide) }
    }
    @Published var touchBarControlsSide: TouchBarSide {
        didSet { defaults.set(touchBarControlsSide.rawValue, forKey: Keys.touchBarControlsSide) }
    }
    /// 触控栏歌词装得下的短句靠哪边:同灵动岛那四档(含按对唱声部走的「自动」),默认「自动」,没有对唱信息时就是左对齐。
    @Published var touchBarLyricsAlignment: LyricsRestingAlignment {
        didSet { defaults.set(touchBarLyricsAlignment.rawValue, forKey: Keys.touchBarLyricsAlignment) }
    }
    /// 展开时隐藏功能栏:展开条占满整条触控栏,左端换成 App 自己的收起键。默认开;开着时展开期间够不着系统的亮度、音量,收起才回来。
    @Published var touchBarHidesControlStrip: Bool {
        didSet { defaults.set(touchBarHidesControlStrip, forKey: Keys.touchBarHidesControlStrip) }
    }
    /// 歌词旁边的「⋯」键:点一下换成「更多」那一页(歌词校准、喜欢、随机 / 循环、音量,`TouchBarMorePage`)。默认开。
    @Published var touchBarShowsMoreKey: Bool {
        didSet { defaults.set(touchBarShowsMoreKey, forKey: Keys.touchBarShowsMoreKey) }
    }
    /// 隐藏收起键:占满整条时歌词那一页左端不放收起键,「更多」页照旧放。默认关;要还有别的收起入口才生效
    /// (Core `TouchBarSlot.hidesCollapseKey`)。
    @Published var touchBarHidesCollapseKey: Bool {
        didSet { defaults.set(touchBarHidesCollapseKey, forKey: Keys.touchBarHidesCollapseKey) }
    }
    /// 触控栏歌词的自动展开 / 收起(「行为」那三项,默认都关),怎么判见 Core `TouchBarAutoPresent`。
    @Published var touchBarExpandOnPlay: Bool {
        didSet { defaults.set(touchBarExpandOnPlay, forKey: Keys.touchBarExpandOnPlay) }
    }
    @Published var touchBarCollapseWhenPaused: Bool {
        didSet { defaults.set(touchBarCollapseWhenPaused, forKey: Keys.touchBarCollapseWhenPaused) }
    }
    /// 「暂停时自动收起」暂停多久收起(秒),取 `TouchBarAutoPresent.pauseCollapseDelayChoices` 里的一档。
    @Published var touchBarPauseCollapseDelaySecs: Int {
        didSet { defaults.set(touchBarPauseCollapseDelaySecs, forKey: Keys.touchBarPauseCollapseDelaySecs) }
    }
    @Published var touchBarCollapseWhenNoLyrics: Bool {
        didSet { defaults.set(touchBarCollapseWhenNoLyrics, forKey: Keys.touchBarCollapseWhenNoLyrics) }
    }
    /// 触控栏歌词在键盘焦点进了输入框时收起、离开时展开回来;要「辅助功能」权限(`FocusedTextInputMonitor`)。
    @Published var touchBarCollapseWhileTyping: Bool {
        didSet { defaults.set(touchBarCollapseWhileTyping, forKey: Keys.touchBarCollapseWhileTyping) }
    }
    /// 触控栏歌词在这些 App(bundle id)到前台时收起、切走时展开回来;空 = 不用这一项,也不盯前台 App(`FrontAppMonitor`)。
    @Published var touchBarCollapseInApps: Set<String> {
        didSet { defaults.set(touchBarCollapseInApps.sorted(), forKey: Keys.touchBarCollapseInApps) }
    }
    // 状态栏歌词行超过这个字数就截断+悬停 tooltip 补全,不超过就整行显示——做成可调的
    // 上限而不是写死一个数字。
    // 已经没有读取方了,只为兼容老配置文件保留(见下面 menuBarLyricsWidth)。
    @Published var menuBarLyricsMaxChars: Int {
        didSet { defaults.set(menuBarLyricsMaxChars, forKey: Keys.menuBarLyricsMaxChars) }
    }
    // 菜单栏歌词**固定**占多宽(点)。不管句子装不装得下都占同样宽,footprint 恒定 ——
    // 短句右边会空出一块,那是这个诉求本身自带的。实现见 MenuBarStatusItem.showFixedWidth。
    //
    // 按宽度算而不是按字数:同为 10 个字,中文约 128pt、英文只有约 65pt,差了一倍,而用户想
    // 控制的从来就是"别占太宽"这件事本身。
    //
    // 持久化的 key 是 np:menuBarLyricsMaxWidth(沿用旧名);更旧的 menuBarLyricsMaxChars 还留在
    // 配置文件里,已经没有读取方。
    @Published var menuBarLyricsWidth: CGFloat {
        didSet { defaults.set(Double(menuBarLyricsWidth), forKey: Keys.menuBarLyricsWidth) }
    }
    /// 「最大宽度」的区间。读盘时也夹回来:手改 / 导入的配置越界时,状态栏那一格按原值算会撑到被系统藏掉,滑杆却显示夹过的值。
    static let menuBarLyricsWidthRange: ClosedRange<Double> = 80...600

    /// 三根「最大宽度」滑杆(面板快捷设置、编辑台、抽屉)共用的写入:量化到 10 的整数倍,值没变就不写。
    func setMenuBarLyricsWidth(fromSlider value: Double) {
        let quantized = CGFloat((value / 10).rounded() * 10)
        guard quantized != menuBarLyricsWidth else { return }
        menuBarLyricsWidth = quantized
    }
    // 上面那个宽度对**装得下的句子**意味着什么。两种模式只在"这一句比设定宽度短"时才有
    // 区别;装不下的句子两边完全一样(占满设定宽度并横向滚动)。所以这个设置真正决定的是:
    // 短句要不要把多出来的地方让出去。
    /// 固定宽度那一格里,装得下的短句靠哪边。见 LyricsRestingAlignment(含"为什么只在固定
    /// 宽度下有效果";灵动岛的 `notchLyricsAlignment` 共用那个类型)。
    @Published var menuBarLyricsAlignment: LyricsRestingAlignment {
        didSet { defaults.set(menuBarLyricsAlignment.rawValue, forKey: Keys.menuBarLyricsAlignment) }
    }
    @Published var menuBarLyricsWidthMode: MenuBarLyricsWidthMode {
        didSet { defaults.set(menuBarLyricsWidthMode.rawValue, forKey: Keys.menuBarLyricsWidthMode) }
    }
    // 菜单栏歌词逐字染色:已唱到的部分染成系统强调色,边界按逐字时间轴连续推进(实现见
    // MenuBarScrollingLabel 的填色层)。只对带逐字时间轴的歌词生效,LRC 整行歌词维持纯色 ——
    // 没有可信的字级进度就不假装有。
    @Published var menuBarLyricsKaraoke: Bool {
        didSet { defaults.set(menuBarLyricsKaraoke, forKey: Keys.menuBarLyricsKaraoke) }
    }
    // 菜单栏歌词的自定义颜色。**空串 = 跟随系统**:文字=labelColor(浅深自适应+菜单打开反白),
    // 染色=系统强调色(深色菜单栏提亮四成,见 MenuBarScrollingLabel.karaokeFillColor)。设了自定义色
    // 就**原样用**,不做任何自动提亮/反白换色;唯一例外是菜单打开的反白态,文字仍换
    // selectedMenuItemTextColor —— 选中蓝底上什么自定义色都可能看不清。
    // 只存 hex 不缓存 Color:消费方是 AppKit 位图渲染(MenuBarScrollingLabel),要的是
    // NSColor;跟 foregroundColorHex 那套"didSet 缓存 Color"服务的 SwiftUI 场景不同。
    @Published var menuBarLyricsTextColorHex: String {
        didSet { defaults.set(menuBarLyricsTextColorHex, forKey: Keys.menuBarLyricsTextColorHex) }
    }
    @Published var menuBarLyricsFillColorHex: String {
        didSet { defaults.set(menuBarLyricsFillColorHex, forKey: Keys.menuBarLyricsFillColorHex) }
    }
    /// 菜单栏歌词换成沿行流动的彩虹(`RainbowLyrics`,浅色菜单栏用压暗的那组):文字颜色、已唱颜色这时只管进度图标和间奏三点。
    /// 菜单打开反白时照旧换成选中色。见 06 章决策 76。
    @Published var menuBarLyricsRainbow: Bool {
        didSet { defaults.set(menuBarLyricsRainbow, forKey: Keys.menuBarLyricsRainbow) }
    }
    // 歌词旁边那枚带播放进度的图标摆哪边(off = 不显示)。见 MenuBarLyricsIconPosition。
    @Published var menuBarLyricsIconPosition: MenuBarLyricsIconPosition {
        didSet {
            defaults.set(menuBarLyricsIconPosition.rawValue, forKey: Keys.menuBarLyricsIconPosition)
        }
    }
    // 菜单栏歌词显示在图标旁还是菜单栏正中。见 MenuBarLyricsPlacement。
    @Published var menuBarLyricsPlacement: MenuBarLyricsPlacement {
        didSet { defaults.set(menuBarLyricsPlacement.rawValue, forKey: Keys.menuBarLyricsPlacement) }
    }
    // 「菜单栏正中」放哪几块屏:全部 / 自动 / 某块屏的 ScreenIdentity(那块没接着时按自动)。见 MenuBarCenterLyrics.targetScreens。
    @Published var menuBarCenterScreen: String {
        didSet { defaults.set(menuBarCenterScreen, forKey: Keys.menuBarCenterScreen) }
    }
    /// 菜单栏歌词的字体族,见 `defaultMenuBarLyricsFontFamily`。跟 `fontFamilyName` /
    /// `notchFontFamilyName` 同一条"空串 = 跟随系统"规则,消费方是 `MenuBarMarqueeRenderer`。
    @Published var menuBarLyricsFontFamily: String {
        didSet { defaults.set(menuBarLyricsFontFamily, forKey: Keys.menuBarLyricsFontFamily) }
    }
    /// 菜单栏歌词的粗细,见 `defaultMenuBarLyricsFontWeight`;字号不在这里 —— 见
    /// `menuBarLyricsFontSize`(MenuBarMarqueeRenderer.font)。
    @Published var menuBarLyricsFontWeight: OverlayFontWeight {
        didSet { defaults.set(menuBarLyricsFontWeight.rawValue, forKey: Keys.menuBarLyricsFontWeight) }
    }
    /// 菜单栏歌词字号,0 = 跟随系统;见 `defaultMenuBarLyricsFontSize`。
    @Published var menuBarLyricsFontSize: CGFloat {
        didSet { defaults.set(Double(menuBarLyricsFontSize), forKey: Keys.menuBarLyricsFontSize) }
    }
    /// 菜单栏歌词的副行(四选一,跟灵动岛 `notchSecondaryLine` 同一个枚举、各自的键与默认值)。
    /// 开着时主行 10pt / 副行 9pt、`menuBarLyricsFontSize` 不生效,见 `MenuBarLyricRows`。
    @Published var menuBarSecondaryLine: LyricSecondaryLine {
        didSet { defaults.set(menuBarSecondaryLine.rawValue, forKey: Keys.menuBarSecondaryLine) }
    }
    /// 副行选了译文 / 读音(两行那种)、这首却一句都没有时:改显示下一句(默认)或只显示歌词(按单行排,
    /// `menuBarLyricsFontSize` 生效)。按整首判,见 `PlaybackCoordinator.shownSecondaryLine`。
    @Published var menuBarSecondaryFallback: LyricSecondaryFallback {
        didSet { defaults.set(menuBarSecondaryFallback.rawValue, forKey: Keys.menuBarSecondaryFallback) }
    }
    /// 副行选译文时,译文接在原文后面排成一行(「副行」下拉里的「译文(同一行)」,`MenuBarSecondaryChoice`)。
    /// 副行不是译文时不起作用。
    @Published var menuBarTranslationInline: Bool {
        didSet { defaults.set(menuBarTranslationInline, forKey: Keys.menuBarTranslationInline) }
    }
    /// 「副行」下拉那一格,读写上面两个设置。
    var menuBarSecondaryChoice: MenuBarSecondaryChoice {
        get { MenuBarSecondaryChoice(secondary: menuBarSecondaryLine, inline: menuBarTranslationInline) }
        set {
            if menuBarSecondaryLine != newValue.secondary { menuBarSecondaryLine = newValue.secondary }
            if menuBarTranslationInline != newValue.inline { menuBarTranslationInline = newValue.inline }
        }
    }
    /// 菜单栏主行的排法:原文 / 只显示译文 / 原文接着译文(`MenuBarLyricText`)。
    var menuBarLyricTextMode: MenuBarLyricText.Mode {
        MenuBarLyricText.mode(translationOnly: menuBarLyricsContent == .translation,
                              secondary: menuBarSecondaryLine, inline: menuBarTranslationInline)
    }
    /// 菜单栏实际按哪种副行排版:两种译文排法都按单行。
    var menuBarLayoutSecondaryLine: LyricSecondaryLine {
        MenuBarLyricText.layoutSecondary(mode: menuBarLyricTextMode, secondary: menuBarSecondaryLine)
    }
    /// 菜单栏此刻排两行(显示歌词、副行开着、不是同一行译文)。
    var menuBarUsesTwoRows: Bool {
        menuBarLyricsContent == .lyrics && menuBarLayoutSecondaryLine.showsSecondaryRow
    }
    /// 「无译文时 / 无读音时」那一行在不在:显示歌词、副行是两行的译文 / 读音时在。
    var menuBarShowsSecondaryFallback: Bool {
        menuBarLyricsContent == .lyrics && menuBarLayoutSecondaryLine.isPerLineText
    }
    /// 「字号」用不用得上:排单行时用;两行的译文 / 读音选了只显示歌词时,整首没有那一档的歌按单行排,也用。
    /// 不用时设置页和面板快捷设置都让位成「由副行决定」。
    var menuBarFontSizeApplies: Bool {
        !menuBarUsesTwoRows || menuBarLayoutSecondaryLine.mayShowMainOnly(fallback: menuBarSecondaryFallback)
    }
    /// 鼠标停在菜单栏歌词上时,歌词收掉、换成「上一曲 / 播放暂停 / 下一曲」三个键。默认**关**:
    /// 它改的是既有手势的语义(悬停时歌词看不见了、左键那一下可能落到某个键上而不是弹面板),
    /// 跟 `showLyricsInMenuBar` 默认关同一个道理。
    /// 只负责持久化。何时接管、点击怎么分派、接管期间怎么把槽宽冻住全在
    /// `MenuBarStatusItem`(它自己订这个值);三个键排在哪、点中哪一个是纯几何,
    /// 在 LyrimuseCore 的 `MenuBarHoverControls` 里。
    @Published var menuBarHoverShowsControls: Bool {
        didSet { defaults.set(menuBarHoverShowsControls, forKey: Keys.menuBarHoverShowsControls) }
    }
    /// 菜单栏左键面板的格子和底部排法(面板底部「编辑」改的就是它)。结构和容错在 Core 的 `MenuBarPanelLayout`,
    /// 存成一串 JSON;没存过 = 默认布局。
    @Published var menuBarPanelLayout: MenuBarPanelLayout {
        didSet { defaults.set(menuBarPanelLayout.encoded(), forKey: Keys.menuBarPanelLayout) }
    }
    // 菜单栏歌词:这首歌没有歌词 / 还在搜时用「♪ 歌名」占住槽位,不缩回小图标。判据在 Core 的
    // MenuBarSlotPolicy.displayText;暂停仍缩回,广告不显示广告标题。做成开关是给"共享屏幕时
    // 不想外露歌名"留出口 —— 菜单栏没有截屏隐藏选项。
    @Published var menuBarShowsTitleWhenNoLyrics: Bool {
        didSet { defaults.set(menuBarShowsTitleWhenNoLyrics, forKey: Keys.menuBarShowsTitleWhenNoLyrics) }
    }
    /// 菜单栏歌词:暂停时这一格停在当前这一句,不收回图标,旁边的状态栏图标不跟着挪。判据在 Core 的
    /// `MenuBarSlotPolicy.displayText`;状态栏那一格和「菜单栏正中」都读它,别的展示面不读。
    @Published var menuBarKeepsLyricsWhenPaused: Bool {
        didSet { defaults.set(menuBarKeepsLyricsWhenPaused, forKey: Keys.menuBarKeepsLyricsWhenPaused) }
    }
    // 菜单栏那个图标长什么样。它只在**没在显示歌词**时出现(没在放歌、还没解析出这一句、
    // 或者菜单栏歌词整个关掉),所以它跟上面那些宽度设置是两回事,不受它们影响。
    @Published var menuBarIconStyle: MenuBarIconStyle {
        didSet { defaults.set(menuBarIconStyle.rawValue, forKey: Keys.menuBarIconStyle) }
    }
    // 播放时菜单栏图标是否律动(音条跳动/卡拉OK扫色/声波流动/其余轻微摇摆,见
    // MenuBarLiveIconView)。暂停/无播放永远静止,这个开关只管"播放时动不动"。
    @Published var menuBarIconAnimates: Bool {
        didSet { defaults.set(menuBarIconAnimates, forKey: Keys.menuBarIconAnimates) }
    }
    // 菜单栏图标换成正在放的这首的专辑封面(图标独占那一格和歌词旁那枚进度图标都换);没封面、广告期间
    // 仍是上面选的那款。见 MenuBarIconArtwork。
    @Published var menuBarIconShowsArtwork: Bool {
        didSet { defaults.set(menuBarIconShowsArtwork, forKey: Keys.menuBarIconShowsArtwork) }
    }
    // 菜单栏图标的大小。见 MenuBarIconSize。
    @Published var menuBarIconSize: MenuBarIconSize {
        didSet { defaults.set(menuBarIconSize.rawValue, forKey: Keys.menuBarIconSize) }
    }
    // 菜单栏那一格显示歌词还是「歌名 — 歌手」。见 MenuBarLyricsContent。
    @Published var menuBarLyricsContent: MenuBarLyricsContent {
        didSet { defaults.set(menuBarLyricsContent.rawValue, forKey: Keys.menuBarLyricsContent) }
    }
    // 悬浮窗背景透明,文字直接叠在桌面内容上——桌面壁纸/其它窗口文字撞色时容易糊在一起,
    // 加个描边提高辨识度。纯展示开关,LyricsOverlayView 每次渲染都直接读这个值,不需要
    // 像 lockPosition/hideDuringScreenCapture 那样额外调用某个单例的方法"生效"。
    //
    // 效果是实心描边,不是模糊阴影(见 LyricTextStroke.swift)。UserDefaults key 没有
    // 保留旧名做迁移——本机单用户的本地设置,旧值语义已经对不上新的渲染方式,不如直接
    // 改名、重新走一遍默认值。
    @Published var textStrokeEnabled: Bool {
        didSet { defaults.set(textStrokeEnabled, forKey: Keys.textStrokeEnabled) }
    }
    // #RRGGBBAA,含 alpha。默认 #000000A6(黑色、alpha≈0.65),没碰过这个设置的人从阴影切到描边后颜色不会跳变。
    // 粗细是另一项 `textStrokeWidth`。
    @Published var textStrokeColorHex: String {
        didSet {
            defaults.set(textStrokeColorHex, forKey: Keys.textStrokeColorHex)
            textStrokeColor = Color(hexWithAlpha: textStrokeColorHex, fallback: .black.opacity(0.65))
        }
    }
    /// 悬浮歌词描边粗细三档,没存过是「标准」,启动不写回。换行 / 滚动两种模式和按描边预留算的排版都读它。
    /// 不进配色主题。见 04 章决策 106。
    @Published var textStrokeWidth: OverlayTextStrokeWidth {
        didSet { defaults.set(textStrokeWidth.rawValue, forKey: Keys.textStrokeWidth) }
    }
    // 卡拉OK"已唱/未唱"两段颜色。跟"文字颜色"是完全独立的一对——已唱色 = 文字颜色,未唱色是
    // 这一对里单独的一半,不是"文字颜色调暗"那种派生关系。
    // **形状照抄 followsCoverArt/foregroundColorHex 那一对**:这里只管持久化和固定色值,
    // "跟随封面"开着时的动态值由 OverlayPlayback 现算(见该文件 karaokeUnsungColor 的
    // CombineLatest3),跟 foregroundColorHex 与 followsCoverArt 的分工完全对称。
    //
    // 已唱/未唱是两个独立的、平级的颜色,各自都能选"跟随封面"或"具体颜色"。**不要**再加一个
    // "要不要自定义未唱色"的开关卡在未唱色前面。
    //
    // 固定色值和「跟随封面」开关都是 ColorTheme 的字段(套用主题时跟文字色一起换,理由见 ColorTheme 头注)。
    @Published var karaokeUnsungFollowsCoverArt: Bool {
        didSet { defaults.set(karaokeUnsungFollowsCoverArt, forKey: Keys.karaokeUnsungFollowsCoverArt) }
    }
    // 没存过这个键时取"当前文字色在 dimOpacity 下的样子"当默认值(算法见 init() 里的
    // dimmedForegroundHex);存过之后它就是彻底独立的存储,不再跟着文字色联动。
    @Published var karaokeUnsungColorHex: String {
        didSet {
            defaults.set(karaokeUnsungColorHex, forKey: Keys.karaokeUnsungColorHex)
            karaokeUnsungColor = Color(hexWithAlpha: karaokeUnsungColorHex, fallback: .white.opacity(0.35))
        }
    }
    // 只负责持久化——不在这里连带调 LyricsOverlayWindowController.shared.setLocked(_:),
    // 那样会在 AppSettings 自己的 init() 里触发 didSet、顺带在其它单例还没构造完成时
    // 去访问它,有循环初始化风险。"生效"这一步挪到 SettingsView.swift 的 Toggle
    // Binding 里手动分两步调用。
    @Published var lockPosition: Bool {
        didSet { defaults.set(lockPosition, forKey: Keys.lockPosition) }
    }
    // sharingType 是 AppKit 官方支持的"截屏/录屏时隐藏这个窗口,但用户自己在物理屏幕上
    // 仍然看得见"的唯一机制(ScreenCaptureKit/QuickTime 录屏/视频会议共享屏幕/screencapture
    // 截图统统拿不到内容)。只负责持久化,原因跟 lockPosition 一样——"生效"这一步挪到
    // AppDelegate(启动时)和 `UI/AutoHideSettingsRows.swift` 的 `AutoHideItem.binding(for:)`
    // (运行时切换)里手动调用 LyricsOverlayWindowController.shared.setHiddenFromCapture(_:)。
    //
    // **只对桌面悬浮歌词生效**。灵动岛那一份是 `notchHideDuringScreenCapture`,
    // **别再往这个属性上接灵动岛的调用点**。
    @Published var hideDuringScreenCapture: Bool {
        didSet { defaults.set(hideDuringScreenCapture, forKey: Keys.hideDuringScreenCapture) }
    }
    // 暂停/没有任何曲目在播放时自动隐藏悬浮窗,恢复播放自动重新显示——跟 hideDuringScreenCapture
    // 一样只负责持久化,"生效"这一步挪到 AppDelegate(启动时)和 `AutoHideItem.binding(for:)`
    // (运行时切换,见 UI/AutoHideSettingsRows.swift)里手动调用 LyricsOverlayWindowController.shared.
    // setHideWhenNotPlaying(_:)。默认 false,保留"不管播不播放悬浮窗都一直显示"的原有行为。
    // 同上,**只对桌面悬浮歌词生效**;灵动岛那一份是 `notchHideWhenNotPlaying`。
    @Published var hideWhenNotPlaying: Bool {
        didSet { defaults.set(hideWhenNotPlaying, forKey: Keys.hideWhenNotPlaying) }
    }
    // 灵动岛自己的两个「自动隐藏」开关,跟上面桌面悬浮歌词那两个是**两份独立的值**。
    //
    // 按形态分栏展示之后,用户会**按形态去理解**它("我在灵动岛页面关掉的,当然只关灵动岛"),
    // 所以必须是两份值,不是同一份显示两次。
    //
    // 语义、默认值、生效方式跟上面那两个完全一致(只负责持久化,"生效"在 AppDelegate 启动时和
    // `AutoHideItem.binding(for: .notch)` 里手动调 `NotchLyricsWindowController`)。
    //
    // 两个形态的这两行共用同一份视图与文案(`UI/AutoHideSettingsRows.swift`,靠
    // `AutoHideSurface` 分流)——**共用的是视图和文案,不是值**,别因为看到一份共用组件就把
    // 两对 Binding 又合回去。
    @Published var notchHideDuringScreenCapture: Bool {
        didSet { defaults.set(notchHideDuringScreenCapture, forKey: Keys.notchHideDuringScreenCapture) }
    }
    @Published var notchHideWhenNotPlaying: Bool {
        didSet { defaults.set(notchHideWhenNotPlaying, forKey: Keys.notchHideWhenNotPlaying) }
    }
    /// 开启后，灵动岛所在屏幕有全屏应用时隐藏整张卡片。只管灵动岛，生效不经设置页调控制器，
    /// 每个灵动岛实例(含镜像副本)自己订阅这个值(`NotchLyricsWindowController` init 里那条订阅)。
    @Published var notchHideInFullScreen: Bool {
        didSet { defaults.set(notchHideInFullScreen, forKey: Keys.notchHideInFullScreen) }
    }
    /// 锁屏时把灵动岛摆到锁屏之上(`NotchLockScreenPresenter`)。
    @Published var notchShowOnLockScreen: Bool {
        didSet { defaults.set(notchShowOnLockScreen, forKey: Keys.notchShowOnLockScreen) }
    }
    /// 这首按纯音乐处理、或搜完确认没有歌词时(`NoLyricsAutoHide`):悬浮歌词整个窗口隐藏(「纯音乐/无歌词时隐藏」),
    /// 灵动岛只收起歌词行(「纯音乐/无歌词时收起歌词行」,`NotchVisibility.showsLyrics`)。
    /// 两个形态各一份值,同 `hideWhenNotPlaying` / `notchHideWhenNotPlaying`;生效不经设置页调控制器,
    /// 每个窗口实例(含灵动岛镜像副本)自己订阅。
    @Published var hideWhenNoLyrics: Bool {
        didSet { defaults.set(hideWhenNoLyrics, forKey: Keys.hideWhenNoLyrics) }
    }
    /// 悬浮歌词「全屏时隐藏」:所在屏幕的当前 Space 是全屏 App 时整扇藏起来。默认关(悬浮歌词一直盖在全屏 App 上面),
    /// 跟灵动岛、迷你窗那两颗同名开关各管各的。控制器自己订阅,不经设置页调控制器。见 04 章决策 65。
    @Published var overlayHideInFullScreen: Bool {
        didSet { defaults.set(overlayHideInFullScreen, forKey: Keys.overlayHideInFullScreen) }
    }
    @Published var notchCollapseLyricsWhenNoLyrics: Bool {
        didSet { defaults.set(notchCollapseLyricsWhenNoLyrics, forKey: Keys.notchCollapseLyricsWhenNoLyrics) }
    }
    /// 在放广告时(`PlaybackCoordinator.isCurrentTrackAdBreak`):悬浮歌词整个窗口隐藏(「广告时隐藏」),灵动岛收起成
    /// 暂停时那种窄条(「广告时收起」,`NotchLyricsWindowController.isCollapsed`),悬停照常展开。两个形态各一份值,
    /// 生效不经设置页调控制器,每个窗口实例(含灵动岛镜像副本)自己订阅。
    @Published var hideDuringAds: Bool {
        didSet { defaults.set(hideDuringAds, forKey: Keys.hideDuringAds) }
    }
    /// 悬浮歌词「无歌词时显示歌名」:这首没有能同步显示的歌词时主行写「♪ 歌名 — 歌手」,不写「纯音乐」「暂无歌词」
    /// (判据 Core `OverlayNoLyricsTitle`)。「纯音乐/无歌词时隐藏」开着时窗口整扇藏起来,这一项不起作用、设置里置灰。
    /// 跟菜单栏那颗 `menuBarShowsTitleWhenNoLyrics` 各管各的。见 04 章决策 104。
    @Published var overlayShowsTitleWhenNoLyrics: Bool {
        didSet { defaults.set(overlayShowsTitleWhenNoLyrics, forKey: Keys.overlayShowsTitleWhenNoLyrics) }
    }
    @Published var notchCollapsesDuringAds: Bool {
        didSet { defaults.set(notchCollapsesDuringAds, forKey: Keys.notchCollapsesDuringAds) }
    }
    /// 收听里程碑:某首歌第 100 / 1,000 / 10,000…… 次、或累计收听跨过一档时,灵动岛自己撑开报一次喜。
    /// 怎么判、怎么防打扰见 `ListenMilestoneCenter`;那边判的时候现读,不经设置页调控制器。
    @Published var notchListenMilestones: Bool {
        didSet { defaults.set(notchListenMilestones, forKey: Keys.notchListenMilestones) }
    }
    /// 换歌时显示歌名:新歌名从刘海里掉出来停几秒(关着歌词行时卡片多长一截,开着时盖在歌词行上),灵动岛控制器
    /// 判的时候现读。耳朵里的封面那一翻一直开,不看这一项。
    @Published var notchShowsTrackDrop: Bool {
        didSet { defaults.set(notchShowsTrackDrop, forKey: Keys.notchShowsTrackDrop) }
    }
    /// 触控板手势:指针在灵动岛卡片上时,两指左右滑切上一首 / 下一首,上下滑调系统音量(`NotchScrollGesture`)。
    /// 灵动岛窗口收到滚动事件时现读。
    @Published var notchGestures: Bool {
        didSet { defaults.set(notchGestures, forKey: Keys.notchGestures) }
    }
    /// 按音量键时提示:关着时音量横幅只在灵动岛自己调音量时弹,键盘音量键等只出系统的提示(`NotchVolumeBannerPolicy`)。
    /// `VolumeMonitor` 收到变化时现读。
    @Published var notchVolumeBannerForVolumeKeys: Bool {
        didSet { defaults.set(notchVolumeBannerForVolumeKeys, forKey: Keys.notchVolumeBannerForVolumeKeys) }
    }
    /// 悬浮淡化:指针压在灵动岛稳态的歌词行上时不展开,那一截整条淡化、点击穿透到下层窗口(`NotchLyricRowPassThrough`)。
    /// 关着时整张卡悬停展开。灵动岛控制器订阅它。
    @Published var notchFadeLyricRowOnHover: Bool {
        didSet { defaults.set(notchFadeLyricRowOnHover, forKey: Keys.notchFadeLyricRowOnHover) }
    }
    /// 进度线:没展开时卡片底边画一根细进度线(关着歌词行时卡片为它多长 `NotchMetrics.progressLineStrip`)。
    @Published var notchShowsProgressLine: Bool {
        didSet { defaults.set(notchShowsProgressLine, forKey: Keys.notchShowsProgressLine) }
    }
    /// 进度线画在底边还是沿耳朵(`NotchProgressLineStyle`),开着「进度线」时才起作用。
    @Published var notchProgressLineStyle: NotchProgressLineStyle {
        didSet { defaults.set(notchProgressLineStyle.rawValue, forKey: Keys.notchProgressLineStyle) }
    }
    // 指针划过悬浮歌词时让它淡下去,离开再恢复。**只对桌面悬浮歌词生效**(灵动岛贴在刘海
    // 上、hover 是它展开的手势,让开会互相打架)。
    //
    // 它跟「点击穿透」解的是同一个痛点的两半:穿透保证"点得到下层",这个保证"看得到下层"。
    // 开了背景卡片或把字号调大之后,悬浮窗仍会实打实盖住下面窗口的内容,而穿透对此无能为力。
    //
    // 开着它会改变鼠标监听器的生命周期:见 LyricsOverlayWindowController.syncMouseMonitors
    // ——开着它时「锁定位置」不能把监听器整个卸掉,"锁定位置 + 划过让开"恰恰是最常见的组合。
    // 只负责持久化,"生效"在 controller 那边(它直读这个开关)。默认 false。
    @Published var overlayFadeOnHover: Bool {
        didSet { defaults.set(overlayFadeOnHover, forKey: Keys.overlayFadeOnHover) }
    }
    /// 「悬停时淡化」淡到多少(「悬停时不透明度」),0 = 完全看不见。没存过是 0.15(`OverlayHoverFade.defaultValue`)。
    /// 不进 `ColorTheme`:换主题不动它。见 04 章决策 140。
    @Published var overlayHoverOpacity: Double {
        didSet { defaults.set(overlayHoverOpacity, forKey: Keys.overlayHoverOpacity) }
    }
    /// 拖动悬浮歌词前要不要先长按 0.35 秒。
    ///
    /// 关掉时只有**压在歌词文字上**才立刻武装拖动,四周空白照旧穿透 —— 精准歌词热区已经能
    /// 区分"想拖窗口"和"想点桌面",不需要再用按压时长去区分。
    ///
    /// 默认 false(按住歌词直接拖)。代价说清楚:压在字上的那一次点击会被窗口吃掉,穿不到
    /// 下层 —— 想要"点哪儿都能穿透、只有长按才拖"就打开它。
    @Published var overlayDragNeedsLongPress: Bool {
        didSet { defaults.set(overlayDragNeedsLongPress, forKey: Keys.overlayDragNeedsLongPress) }
    }
    /// 指针悬停到歌词上时,要不要露出上方那排播放控制按钮。
    ///
    /// 这排按钮**什么时候**该出来由 `OverlayControlHitTest.chromeHoverHit` 决定(带滞后的文字
    /// 矩形)。这个开关回答的是另一个问题:有人压根就不想要它出来 —— 再怎么调触发区域也解决不了。
    ///
    /// 只负责持久化,"生效"两处都是现读(View 侧经 `OverlayPlayback` 订阅这个 @Published,
    /// 控制器侧每次鼠标事件直读 `AppSettings.shared`),所以 set 里不需要那句控制器调用,
    /// 同 `overlayDragNeedsLongPress`。关掉的那一刻若控制排正显示着也会自愈:两侧判据
    /// 下一拍就算出 false,热区随之不再拦截点击。
    ///
    /// 关掉**不影响**锁定态的解锁提示 —— 判据合并在 `OverlayControlHitTest.controlsShown`,
    /// 那一支走的是互斥的 `hovering && lockPosition`。否则"锁定位置 + 关掉这个开关"的用户
    /// 在悬浮窗上就再没有解锁出路了。
    ///
    /// 默认 true。
    @Published var overlayShowHoverControls: Bool {
        didSet { defaults.set(overlayShowHoverControls, forKey: Keys.overlayShowHoverControls) }
    }
    /// 「播放控制触发区域」:指针移到歌词上就露出那排按钮,还是移到按钮那一排才露。只负责持久化,
    /// `LyricsOverlayWindowController` 订阅它。不进 `ColorTheme`。见 04 章决策 149。
    @Published var overlayHoverControlsTrigger: OverlayHoverControlsTrigger {
        didSet { defaults.set(overlayHoverControlsTrigger.rawValue, forKey: Keys.overlayHoverControlsTrigger) }
    }
    /// 悬浮歌词「所在屏幕」:false = 固定(待在拖到的那块屏,改动前的行为),true = 跟随当前窗口(有键盘焦点的窗口
    /// 换到另一块屏时跟过去)。只负责持久化,`LyricsOverlayWindowController` 订阅它自己落位。默认 false。
    @Published var overlayFollowsActiveScreen: Bool {
        didSet { defaults.set(overlayFollowsActiveScreen, forKey: Keys.overlayFollowsActiveScreen) }
    }
    /// 悬浮歌词的位置模式:自由拖动 / 顶部居中 / 底部居中(Dock 之上)。
    ///
    /// 只负责持久化,"生效"在 `LyricsOverlayWindowController` 那边 —— 它订阅这个 @Published
    /// 自己落位(跟 lockPosition 那种"设置行的 set 里顺手调控制器"不同:位置要在屏幕 / Dock
    /// 变化时反复重算,控制器本来就得持有这个值,直接订阅比让每个入口都记得调一次稳)。
    /// 视图侧 `OverlayPlayback` 也读它决定内容在窗口里贴顶还是贴底。默认 `.free`。
    @Published var overlayPlacementMode: OverlayPlacementMode {
        didSet { defaults.set(overlayPlacementMode.rawValue, forKey: Keys.overlayPlacementMode) }
    }
    /// App 普通窗口的外观,改了当场生效(`AppAppearanceMode.apply`)。启动时那一次在 AppDelegate。默认 `.system`。
    @Published var appearanceMode: AppAppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode)
            appearanceMode.apply()
        }
    }
    // "system"(跟随系统语言,默认)/"zh-hans"/"zh-hant"/"en"——手动覆盖 L10n 的语言解析。做成
    // @Published 而不是写完 UserDefaults 就完事,是为了让所有观察 AppSettings.shared 的界面
    // 在切换的一瞬间就重新渲染成新语言,不用重启 App。
    @Published var appLanguage: String {
        didSet {
            defaults.set(appLanguage, forKey: Keys.appLanguage)
            WhatsNewCenter.shared.languageChosen(appLanguage)
            followLanguageForDefaultRomanization()
            FeatureSettingsStore.shared.followReportLanguage()
        }
    }
    private var applyingLanguageDefaultRomanization = false

    /// 罗马音从没手动改过(没落盘)时,默认值跟着界面语言变(引导第一页就能切语言,而默认值
    /// 在启动时就算好了)。只改内存;播放侧那份同步改(双写,见 SettingsView 的罗马音开关)。
    private func followLanguageForDefaultRomanization() {
        guard defaults.object(forKey: Keys.romanizationScripts) == nil else { return }
        let next = RomanizationScripts.defaultScripts(chineseUI: L10n.current.hasPrefix("zh"))
        guard next != romanizationScripts else { return }
        applyingLanguageDefaultRomanization = true
        romanizationScripts = next
        applyingLanguageDefaultRomanization = false
        LocalPlaybackSource.shared.romanizationScripts = next
    }
    // 单曲歌词时间轴微调(菜单里的"歌词时间轴"/两个可选快捷键)每点一次调整多少——做成
    // 可调的步长而不是代码里的固定常量,跟 menuBarLyricsMaxChars 同样的取舍。范围
    // 50~2000ms 在 SettingsView 的 Stepper 里约束,这里不重复校验。
    @Published var lyricsOffsetStepMs: Int {
        didSet { defaults.set(lyricsOffsetStepMs, forKey: Keys.lyricsOffsetStepMs) }
    }
    // 「联网搜索候选歌词」采纳一条候选时,要不要把这首歌标成"人工修正"(manual_lyrics)
    // 永久冻结、拒绝以后所有自动升级(打分改进/该源后来给出逐字/换了更好的源)。默认 false。
    //
    // 严格两态,中间不留东西:
    //   false → 采纳只是"当下换上这份",缓存里一个约束标记都不写(saveEdit 收到
    //           `sourceChoice: ""`,把可能残留的 lyrics_source_choice 显式清掉),之后
    //           打分改进/升级重试照常调整这首歌,**也可以换成别的源**;
    //   true  → 置 manual_lyrics,引擎三条自愈路径(firstFill/rescore/retry)第一行
    //           就否决,这首歌定死在这份内容上。
    //
    // **不要**再引入"关 = 只限制在所选源内"这种中间态(记 lyrics_source_choice、自愈照跑但被
    // 约束在所选源内)。关 = 不限制源。
    //
    // 只影响"采纳候选"这一条路径("重新自动匹配"是算法自己的选择,跟这个开关无关,永远
    // 不冻结;直接编辑歌词正文的"保存修改"永远置为 true,跟这个开关也无关——那份内容
    // 删了找不回来,自动逻辑没理由觉得自己比人工更懂)。
    //
    // **翻面时会追溯处理存量**:打开 → 把"手动采纳过、且当前内容还是当初采纳那一份"的歌一并
    // 置 manual_lyrics;关掉 → 弹一次确认,问要不要把因它而锁的那批解开(不默认解,也不
    // 默认留——两种意图都讲得通,而目前没有单曲解锁入口,猜错的代价是逐首点「重新自动
    // 匹配」、连歌词内容一起被换掉)。判据见 LyrimuseCore/ManualPickLock.shouldFlip,
    // 留痕字段是 `manual_pick_sha`,批量落地在 EnrichCacheStore.applyManualPickLock。
    // 这个联动挂在 SettingsView 的 Toggle setter 上,不在下面的 didSet 里 —— 理由见
    // 那处注释(要弹框/要回执;而且 didSet 会被配置导入顺带触发)。
    @Published var manualPickLocksLyrics: Bool {
        didSet { defaults.set(manualPickLocksLyrics, forKey: Keys.manualPickLocksLyrics) }
    }
    // 首次启动的完整引导向导(欢迎/播放器/自动化权限/常驻服务/语言/显示形态/Last.fm/
    // 完成)只走一次。 只由 finish() 置位,也就是**真的走到最后一步**才算引导过 ——
    // 中途关窗等于"稍后再说",下次启动会再问一次:不能中途关窗也算数,否则第一步就关窗的
    // 用户会永久困在"服务没装、引导再也不出现"的死路上。走完之后菜单栏留有"重新运行引导…"
    // 随时可以重来。这个向导上线前的老版本只有"自动化权限"这一步单独的 NSAlert
    // (hasShownAutomationOnboarding,现已废弃),init() 里做一次性迁移:老版本已经弹过
    // 那一步的,直接视为"已经引导过"，不会突然对已经用过这个 App 的人强插一整套全新的
    // 多步向导。
    @Published var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }
    // 首次启动时"在 iCloud 里发现一份配置,要导入吗"这一问只问一次。
    //
    // 必须有这个标记,否则会死循环:导入之后要重启才生效,而 hasCompletedOnboarding 是
    // 刻意不跟着导出走的(新机器本该自己走一遍引导,见 ConfigPortability 注释),重启后
    // 它仍然是 false、iCloud 里那份配置也仍然在,于是又弹一次同样的问题。
    //
    // 跟 hasCompletedOnboarding 同类:属于"这台机器的状态",所以同样被排除在导出之外。
    @Published var hasOfferedICloudImport: Bool {
        didSet { defaults.set(hasOfferedICloudImport, forKey: Keys.hasOfferedICloudImport) }
    }
    // 桌面悬浮歌词(经典悬浮窗)、灵动岛歌词各自独立开关,互不排斥——两者对应完全独立的
    // 窗口控制器(LyricsOverlayWindowController/NotchLyricsWindowController),可以
    // 同时开、同时关、或者只开一个(旧版是互斥的单选"悬浮窗样式",迁移逻辑见下方
    // init())。只负责持久化,原因跟 lockPosition 等既有窗口相关设置一样——"生效"这
    // 一步(setVisible)放在 SettingsView.swift 的 Toggle Binding.set 里手动调用,不在
    // 这里的 didSet 里连带触发,避免在 AppSettings.init() 给这两个属性赋初值时就去访问
    // 两个窗口控制器单例、有循环初始化风险。
    @Published var classicOverlayEnabled: Bool {
        didSet { defaults.set(classicOverlayEnabled, forKey: Keys.classicOverlayEnabled) }
    }
    @Published var notchOverlayEnabled: Bool {
        didSet { defaults.set(notchOverlayEnabled, forKey: Keys.notchOverlayEnabled) }
    }
    /// 每块屏都显示一个灵动岛(默认关:绝大多数人只在眼前那块屏上看)。
    @Published var notchAllScreens: Bool {
        didSet { defaults.set(notchAllScreens, forKey: Keys.notchAllScreens) }
    }
    /// 「显示在:跟随当前窗口」:主灵动岛跟着前台 App 最前面那扇窗口换屏(默认关)。开着时不看 `notchScreenID`;
    /// 跟「全部屏幕」互斥,由「屏幕」浮层那一个下拉保证。见 05 章决策 86。
    @Published var notchFollowsActiveScreen: Bool {
        didSet { defaults.set(notchFollowsActiveScreen, forKey: Keys.notchFollowsActiveScreen) }
    }

    // 音量提示没有单独的开关,随灵动岛开关走(见 AppDelegate.startObservingVolumeBannerPreference)。
    // 旧键 notchVolumeBanner / notchShowEqualizer 登记在 ConfigPortability.obsoleteDefaultsKeys 里就地清理;
    // 音浪开关是 `notchShowsEqualizer`(另一个键)。

    // 灵动岛卡片的视觉风格,默认值见 `defaultNotchCardStyle`。只负责持久化,纯展示用的设置,
    // NotchLyricsView 每次渲染直接读这个值,不需要像 classicOverlayEnabled 那样在
    // didSet 里连带调用某个单例的方法。
    @Published var notchCardStyle: NotchCardStyle {
        didSet { defaults.set(notchCardStyle.rawValue, forKey: Keys.notchCardStyle) }
    }
    /// 稳态与展开态共用，切换背景或预设时保留。
    @Published var notchGlassStyle: LyricsGlassStyle {
        didSet { defaults.set(notchGlassStyle.rawValue, forKey: Keys.notchGlassStyle) }
    }
    @Published var notchGlassTuning: LyricsGlassTuning {
        didSet { defaults.set(notchGlassTuning.stored, forKey: Keys.notchGlassTuning) }
    }
    var notchUsesGlass: Bool { notchCardStyle == .frostedGlass || notchExpandedCardStyle == .frostedGlass }
    /// 灵动岛 hover 展开时的风格;nil = 跟 `notchCardStyle` 一样(「同上」,不存键)。背景和前景取色都按展开与否取这两者之一,
    /// 见 05 章决策 123。
    @Published var notchExpandedCardStyle: NotchCardStyle? {
        didSet {
            if let style = notchExpandedCardStyle {
                defaults.set(style.rawValue, forKey: Keys.notchExpandedCardStyle)
            } else {
                defaults.removeObject(forKey: Keys.notchExpandedCardStyle)
            }
        }
    }
    /// 灵动岛要不要画歌词行。关掉之后卡片**只保留菜单栏那条高度**(顶行那一条),歌词行连同它的高度
    /// 一起不渲染 —— 于是灵动岛退化成一条贴着刘海的状态栏,不遮任何东西,给想看播放状态、又不想有
    /// 歌词挡住视线的人。hover 展开完全不受影响(那是够到播放控制和进度条的唯一入口):播放控制、进度条、
    /// 下一句歌词预览、当前播放行照常显示,跟开着这个开关时一模一样(见 NotchChromeSource.showsLyricRow 的注释)。
    ///
    /// 判据本身**必须经 `NotchChromeSource.showsLyrics`/`showsLyricRow` 走**,不许在视图里
    /// 直接读这个属性:卡片高度(NotchWindowRoot)、内容渲染(NotchLyricsView)、设置页编辑台
    /// 三处要用同一个值,而后两者拿到的是替身 chrome。三处各读各的必然漂,漂的表现是"行不见了
    /// 高度还留着"。
    @Published var notchShowLyrics: Bool {
        didSet { defaults.set(notchShowLyrics, forKey: Keys.notchShowLyrics) }
    }
    /// 「收起时显示歌词」开着时歌词放在顶行两只耳朵之间(只在没有刘海的屏上画,卡片不加高),关着放在下面的歌词行。
    /// 跟 `notchShowLyrics` 合成三档 `notchLyricsPlacement`,见 05 章决策 158。
    @Published var notchLyricsInTopRow: Bool {
        didSet { defaults.set(notchLyricsInTopRow, forKey: Keys.notchLyricsInTopRow) }
    }
    /// 「收起时显示歌词」三档。写的时候先写 `notchLyricsInTopRow`、后写 `notchShowLyrics`:订阅两者合成值的地方中间那一拍
    /// 不会读到一个没选过的档(从「不显示」切到「顶行」时先落成「不显示」+ 顶行,再打开)。
    var notchLyricsPlacement: NotchLyricsPlacement {
        get { NotchLyricsPlacement(showsLyrics: notchShowLyrics, inTopRow: notchLyricsInTopRow) }
        set {
            let storage = newValue.storage
            if let inTopRow = storage.inTopRow, inTopRow != notchLyricsInTopRow { notchLyricsInTopRow = inTopRow }
            if storage.showsLyrics != notchShowLyrics { notchShowLyrics = storage.showsLyrics }
        }
    }
    /// 「歌词放在」四档,由三档 `notchLyricsPlacement` 和左右耳合成(`NotchLyricsLocation`),不另存。见 05 章决策 172。
    /// 写的时候先写三档、再写记忆和耳朵:离开「耳朵」时中间那一拍耳朵还在画当前句,歌词行按不显示画,不会先冒出来一下。
    /// 选了档就清掉「显示 / 隐藏歌词」藏起前的记忆(藏着时再选「不显示」除外)。
    var notchLyricsLocation: NotchLyricsLocation {
        get { NotchLyricsLocation(placement: notchLyricsPlacement, left: notchLeftEar.earLyric, right: notchRightEar.earLyric) }
        set {
            if !NotchLyricsLocation.keepsHiddenMemory(from: notchLyricsLocation, to: newValue), notchLyricsBeforeHidden != nil {
                notchLyricsBeforeHidden = nil
            }
            let change = newValue.earSwitch(
                current: NotchEarPair(left: notchLeftEar, right: notchRightEar), remembered: notchEarsBeforeEarLyrics,
                lyrics: .lyrics, fallback: NotchEarPair(left: Self.defaultNotchLeftEar, right: Self.defaultNotchRightEar),
                lyric: \.earLyric)
            if let placement = newValue.placement, placement != notchLyricsPlacement { notchLyricsPlacement = placement }
            if change.remembered != notchEarsBeforeEarLyrics { notchEarsBeforeEarLyrics = change.remembered }
            if change.ears.left != notchLeftEar { notchLeftEar = change.ears.left }
            if change.ears.right != notchRightEar { notchRightEar = change.ears.right }
        }
    }
    /// 歌词那几项此刻在哪一态画得出来(`NotchLyricLookReach`):设置页「歌词行」组、工具栏摘要、面板快捷设置按它显隐,
    /// 预设判等(`NotchStylePreset.lyricLookReach`)用同一份规则。
    var notchLyricLookReach: NotchLyricLookReach {
        NotchLyricLookReach(location: notchLyricsLocation,
                            hasEarLyrics: notchLeftEar.earLyric != nil || notchRightEar.earLyric != nil,
                            expandedLyricList: notchExpandedLyricList)
    }
    /// 换一只耳朵的模块,耳朵浮层的「显示内容」和调试深链都走这里:进出「耳朵」档时顺带记住 / 清掉改之前的两耳
    /// (`NotchLyricsLocation.rememberedAfterEarEdit`);改完不是「不显示」了(藏着时选了歌词模块),「显示 / 隐藏歌词」
    /// 藏起前的记忆清掉。相等守卫不能去掉:@Published 是 willSet 语义,等值赋值照样广播,didSet 还会白写一次 UserDefaults。
    func setNotchEarModule(_ module: NotchEarModule, left: Bool) {
        let before = NotchEarPair(left: notchLeftEar, right: notchRightEar)
        var after = before
        if left { after.left = module } else { after.right = module }
        guard after != before else { return }
        let remembered = NotchLyricsLocation.rememberedAfterEarEdit(
            before: before, after: after, remembered: notchEarsBeforeEarLyrics, lyric: \.earLyric)
        if remembered != notchEarsBeforeEarLyrics { notchEarsBeforeEarLyrics = remembered }
        if notchLyricsBeforeHidden != nil,
           NotchLyricsLocation(placement: notchLyricsPlacement, left: after.left.earLyric, right: after.right.earLyric) != .hidden {
            notchLyricsBeforeHidden = nil
        }
        if left { notchLeftEar = module } else { notchRightEar = module }
    }
    /// 直接改三档(调试深链 `show-lyrics=` / `lyrics=`):跟「歌词放在」选档一样,结果不是藏着时再选「不显示」就清掉
    /// 「显示 / 隐藏歌词」藏起前的记忆。
    func setNotchLyricsPlacement(_ placement: NotchLyricsPlacement) {
        let next = NotchLyricsLocation(placement: placement, left: notchLeftEar.earLyric, right: notchRightEar.earLyric)
        if !NotchLyricsLocation.keepsHiddenMemory(from: notchLyricsLocation, to: next), notchLyricsBeforeHidden != nil {
            notchLyricsBeforeHidden = nil
        }
        if placement != notchLyricsPlacement { notchLyricsPlacement = placement }
    }
    /// 灵动岛快捷操作「显示 / 隐藏歌词」按一下:不是「不显示」就记住此刻的样子、切到「不显示」,是「不显示」就回到记住的那一档
    /// (没记住回「歌词行」),规则在 `NotchLyricsLocation.toggledHidden`。见 05 章决策 173。
    /// 写入顺序跟 `notchLyricsLocation` 同一个道理:结果是「耳朵」时先换耳朵、再写三档,否则先写三档、再换耳朵,
    /// 中间那一拍歌词行不会冒出来。
    func toggleNotchLyricsHidden() {
        let storage = NotchLyricsStorage(placement: notchLyricsPlacement, ears: NotchEarPair(left: notchLeftEar, right: notchRightEar),
                                         earsBeforeEarLyrics: notchEarsBeforeEarLyrics, beforeHidden: notchLyricsBeforeHidden)
        let next = NotchLyricsLocation.toggledHidden(
            storage, lyrics: .lyrics, fallback: NotchEarPair(left: Self.defaultNotchLeftEar, right: Self.defaultNotchRightEar),
            lyric: \.earLyric)
        if next.beforeHidden != storage.beforeHidden { notchLyricsBeforeHidden = next.beforeHidden }
        if next.earsBeforeEarLyrics != storage.earsBeforeEarLyrics { notchEarsBeforeEarLyrics = next.earsBeforeEarLyrics }
        let writeEars = {
            if next.ears.left != self.notchLeftEar { self.notchLeftEar = next.ears.left }
            if next.ears.right != self.notchRightEar { self.notchRightEar = next.ears.right }
        }
        let toEars = next.location(lyric: \.earLyric) == .ears
        if toEars { writeEars() }
        if next.placement != notchLyricsPlacement { notchLyricsPlacement = next.placement }
        if !toEars { writeEars() }
    }
    /// 「显示 / 隐藏歌词」藏起歌词之前的三档和(耳朵档时)两耳模块,再按一下照它还原。不是用户设置:不进遥测和设置页,
    /// 三档那个键在才算有记忆,两耳的键要么都有、要么都没有;在设置里选了档、左右耳浮层改出歌词、恢复默认时清掉。
    var notchLyricsBeforeHidden: NotchLyricsHiddenMemory<NotchEarModule>? {
        get {
            guard let placement = defaults.string(forKey: Keys.notchLyricsPlacementBeforeHidden).flatMap(NotchLyricsPlacement.init(rawValue:))
            else { return nil }
            let left = defaults.string(forKey: Keys.notchLeftEarBeforeHidden).flatMap(NotchEarModule.init(rawValue:))
            let right = defaults.string(forKey: Keys.notchRightEarBeforeHidden).flatMap(NotchEarModule.init(rawValue:))
            let ears = left.flatMap { left in right.map { NotchEarPair(left: left, right: $0) } }
            return NotchLyricsHiddenMemory(placement: placement, ears: ears)
        }
        set {
            if let newValue {
                defaults.set(newValue.placement.rawValue, forKey: Keys.notchLyricsPlacementBeforeHidden)
            } else {
                defaults.removeObject(forKey: Keys.notchLyricsPlacementBeforeHidden)
            }
            if let ears = newValue?.ears {
                defaults.set(ears.left.rawValue, forKey: Keys.notchLeftEarBeforeHidden)
                defaults.set(ears.right.rawValue, forKey: Keys.notchRightEarBeforeHidden)
            } else {
                defaults.removeObject(forKey: Keys.notchLeftEarBeforeHidden)
                defaults.removeObject(forKey: Keys.notchRightEarBeforeHidden)
            }
        }
    }
    /// 进「耳朵」档之前两只耳朵的模块,切回别的档时换回去(`notchLyricsLocation` 的 setter、左右耳浮层改模块时写)。
    /// 不是用户设置:不进遥测和设置页,两个键要么都有、要么都没有,恢复默认时清掉。
    var notchEarsBeforeEarLyrics: NotchEarPair<NotchEarModule>? {
        get {
            guard let left = defaults.string(forKey: Keys.notchLeftEarBeforeEarLyrics).flatMap(NotchEarModule.init(rawValue:)),
                  let right = defaults.string(forKey: Keys.notchRightEarBeforeEarLyrics).flatMap(NotchEarModule.init(rawValue:))
            else { return nil }
            return NotchEarPair(left: left, right: right)
        }
        set {
            if let newValue {
                defaults.set(newValue.left.rawValue, forKey: Keys.notchLeftEarBeforeEarLyrics)
                defaults.set(newValue.right.rawValue, forKey: Keys.notchRightEarBeforeEarLyrics)
            } else {
                defaults.removeObject(forKey: Keys.notchLeftEarBeforeEarLyrics)
                defaults.removeObject(forKey: Keys.notchRightEarBeforeEarLyrics)
            }
        }
    }
    /// 有动态封面的专辑要不要让封面动起来。
    ///
    /// **消费面只有一个:歌词窗口左栏那张封面卡**。灵动岛那枚缩略图**不叠**这一层 —— 那一格最大也就
    /// trackInfoArtworkSide 这个量级、耳朵那档只有 32pt,而 motion artwork 是给整张专辑封面设计的慢镜头,
    /// 缩到那么小只剩一片蠕动的色块。详见 `NotchLyricsView.artworkThumbnail` 上方那段。
    ///
    /// 这只是**总闸**。关着 = 一定不动;开着 ≠ 一定在动 —— 还有低电量模式
    /// (`PlaybackCoordinator.refreshMotionCover`)和「减弱动态效果」
    /// (`LyricsWindowView.artworkCard`)两道。整条链路见 `MotionCoverStore` 头注。
    @Published var motionCoverEnabled: Bool {
        didSet { defaults.set(motionCoverEnabled, forKey: Keys.motionCoverEnabled) }
    }

    /// 歌词窗口完整尺寸「封面」背景下,有 Spotify Canvas 的歌用它的短片当背景(`PlaybackCoordinator.refreshSpotifyCanvas`)。
    @Published var spotifyCanvasEnabled: Bool {
        didSet { defaults.set(spotifyCanvasEnabled, forKey: Keys.spotifyCanvasEnabled) }
    }

    /// 歌词窗口的背景。默认 `.artwork`。
    @Published var lyricsWindowBackgroundMode: LyricsWindowBackgroundMode {
        didSet { defaults.set(lyricsWindowBackgroundMode.rawValue, forKey: Keys.lyricsWindowBackgroundMode) }
    }
    /// #RRGGBBAA。纯色档的颜色,也是渐变档的**起点**(上端)。
    ///
    /// 跟 `foregroundColorHex` 一样 didSet 缓存成 `Color`:消费点 `artworkBackground` 在 body 里,
    /// 而这扇窗的 body 会被逐字填色的时钟带着高频求值,不该每次都重解析一遍字符串。
    @Published var lyricsWindowBackgroundColorHex: String {
        didSet {
            defaults.set(lyricsWindowBackgroundColorHex, forKey: Keys.lyricsWindowBackgroundColorHex)
            lyricsWindowBackgroundColor = Color(hexWithAlpha: lyricsWindowBackgroundColorHex,
                                                fallback: Self.defaultLyricsWindowBackgroundColorFallback)
        }
    }
    /// #RRGGBBAA。渐变档的**终点**(下端)。纯色档不读它。
    @Published var lyricsWindowBackgroundColorEndHex: String {
        didSet {
            defaults.set(lyricsWindowBackgroundColorEndHex, forKey: Keys.lyricsWindowBackgroundColorEndHex)
            lyricsWindowBackgroundColorEnd = Color(hexWithAlpha: lyricsWindowBackgroundColorEndHex,
                                                   fallback: Self.defaultLyricsWindowBackgroundColorEndFallback)
        }
    }
    /// 歌词窗口的歌词字体族。**空串 = 跟随系统**,跟 `fontFamilyName`(悬浮歌词)/
    /// `notchFontFamilyName`(灵动岛)/ `menuBarLyricsFontFamily`(菜单栏)同一条规则,别为这一面
    /// 另起一套。只作用于**歌词文字**(正文 / 译文 / 罗马音),播控、时间、曲目信息那些界面元素
    /// 照旧走系统字体 —— 跟悬浮歌词那边的取舍一致:字体是给"要读的内容"配的,不是给控件配的。
    ///
    /// 不缓存成 Font:这扇窗的字号是**跟着窗口尺寸算**的(见 LyricsWindowView.lyricFontSize),
    /// 不像悬浮歌词那样有个固定的 fontSize 可以在 didSet 里预先派生好,只能在视图里现算。
    @Published var lyricsWindowFontFamily: String {
        didSet { defaults.set(lyricsWindowFontFamily, forKey: Keys.lyricsWindowFontFamily) }
    }
    /// 完整尺寸的「卡拉OK效果」「粗细」「已唱颜色」,跟迷你那三项同名同结构、各存各的(07 章决策 161)。卡拉OK关着时完整尺寸
    /// 那份歌词压成整行高亮(`MiniLyricsSelection.lines`),生效靠歌词窗口的 `WindowPlayback.fullLines` 订阅它重新压行。
    @Published var lyricsWindowLyricsKaraoke: Bool {
        didSet { defaults.set(lyricsWindowLyricsKaraoke, forKey: Keys.lyricsWindowLyricsKaraoke) }
    }
    @Published var lyricsWindowFontWeight: OverlayFontWeight {
        didSet { defaults.set(lyricsWindowFontWeight.rawValue, forKey: Keys.lyricsWindowFontWeight) }
    }
    @Published var lyricsWindowKaraokeFill: LyricsWindowKaraokeFill {
        didSet { defaults.set(lyricsWindowKaraokeFill.rawValue, forKey: Keys.lyricsWindowKaraokeFill) }
    }
    /// 「已唱颜色 › 自定义颜色」那一色(`custom` 档才读),默认同迷你那一色。
    @Published var lyricsWindowKaraokeFillColorHex: String {
        didSet {
            defaults.set(lyricsWindowKaraokeFillColorHex, forKey: Keys.lyricsWindowKaraokeFillColorHex)
            lyricsWindowKaraokeFillColor = Color(hexWithAlpha: lyricsWindowKaraokeFillColorHex,
                                                 fallback: Self.defaultLyricsWindowMiniKaraokeFillColorFallback)
        }
    }
    private(set) var lyricsWindowKaraokeFillColor: Color = AppSettings.defaultLyricsWindowMiniKaraokeFillColorFallback
    /// 完整尺寸「HDR 高亮」:当前行已唱那一端在支持 HDR 的屏幕上提亮到普通白以上(`LyricsWindowHDR`),默认关。
    /// 开着且窗口在屏上唱着时屏幕保持提亮,更耗电。迷你尺寸没有这一项。
    @Published var lyricsWindowHDRHighlight: Bool {
        didSet { defaults.set(lyricsWindowHDRHighlight, forKey: Keys.lyricsWindowHDRHighlight) }
    }
    /// 完整尺寸歌词的对齐方式。「自动」= 有对唱标记的行按声部、其余靠左;左 / 中 / 右三档所有行一律按它排,不再按声部
    /// 分左右(`LyricsRestingAlignment.forcedDuetSide`)。迷你尺寸没有这一项。
    @Published var lyricsWindowLyricsAlignment: LyricsRestingAlignment {
        didSet { defaults.set(lyricsWindowLyricsAlignment.rawValue, forKey: Keys.lyricsWindowLyricsAlignment) }
    }
    /// 完整尺寸能点的控件(播放控制、歌名旁圆钮、右下那排按钮)多大,网页歌词跟着同一档。迷你尺寸没有这一项。
    @Published var lyricsWindowControlScalePercent: Double {
        didSet { defaults.set(lyricsWindowControlScalePercent, forKey: Keys.lyricsWindowControlScalePercent) }
    }
    /// 完整尺寸左栏歌名、「歌手 — 专辑」两行多大,网页歌词跟着同一档。迷你尺寸没有这一项(它有「顶部信息」的高度)。
    @Published var lyricsWindowTitleScalePercent: Double {
        didSet { defaults.set(lyricsWindowTitleScalePercent, forKey: Keys.lyricsWindowTitleScalePercent) }
    }
    // 完整尺寸歌词列表的排版与景深(「字体」「布局」「景深」里那九根滑杆),各存一个百分数;合起来读写走
    // `lyricsWindowListTuning`。迷你尺寸没有这几项,网页歌词跟完整尺寸同一套。见 07 章决策 216。
    @Published var lyricsWindowFontScalePercent: Double {
        didSet { defaults.set(lyricsWindowFontScalePercent, forKey: Keys.lyricsWindowFontScalePercent) }
    }
    @Published var lyricsWindowRomanizationSizePercent: Double {
        didSet { defaults.set(lyricsWindowRomanizationSizePercent, forKey: Keys.lyricsWindowRomanizationSizePercent) }
    }
    @Published var lyricsWindowTranslationSizePercent: Double {
        didSet { defaults.set(lyricsWindowTranslationSizePercent, forKey: Keys.lyricsWindowTranslationSizePercent) }
    }
    @Published var lyricsWindowLineSpacingPercent: Double {
        didSet { defaults.set(lyricsWindowLineSpacingPercent, forKey: Keys.lyricsWindowLineSpacingPercent) }
    }
    @Published var lyricsWindowRomanizationGapPercent: Double {
        didSet { defaults.set(lyricsWindowRomanizationGapPercent, forKey: Keys.lyricsWindowRomanizationGapPercent) }
    }
    @Published var lyricsWindowTranslationGapPercent: Double {
        didSet { defaults.set(lyricsWindowTranslationGapPercent, forKey: Keys.lyricsWindowTranslationGapPercent) }
    }
    @Published var lyricsWindowUpcomingDimPercent: Double {
        didSet { defaults.set(lyricsWindowUpcomingDimPercent, forKey: Keys.lyricsWindowUpcomingDimPercent) }
    }
    @Published var lyricsWindowPastDimPercent: Double {
        didSet { defaults.set(lyricsWindowPastDimPercent, forKey: Keys.lyricsWindowPastDimPercent) }
    }
    @Published var lyricsWindowBlurPercent: Double {
        didSet { defaults.set(lyricsWindowBlurPercent, forKey: Keys.lyricsWindowBlurPercent) }
    }
    /// 九项合成一份;写的时候只改变了的那几项(没变的不广播)。
    var lyricsWindowListTuning: LyricsWindowListTuning {
        get {
            LyricsWindowListTuning([
                .fontScale: lyricsWindowFontScalePercent,
                .romanizationSize: lyricsWindowRomanizationSizePercent,
                .translationSize: lyricsWindowTranslationSizePercent,
                .lineSpacing: lyricsWindowLineSpacingPercent,
                .romanizationGap: lyricsWindowRomanizationGapPercent,
                .translationGap: lyricsWindowTranslationGapPercent,
                .upcomingDim: lyricsWindowUpcomingDimPercent,
                .pastDim: lyricsWindowPastDimPercent,
                .blur: lyricsWindowBlurPercent,
            ])
        }
        set {
            if newValue[.fontScale] != lyricsWindowFontScalePercent { lyricsWindowFontScalePercent = newValue[.fontScale] }
            if newValue[.romanizationSize] != lyricsWindowRomanizationSizePercent { lyricsWindowRomanizationSizePercent = newValue[.romanizationSize] }
            if newValue[.translationSize] != lyricsWindowTranslationSizePercent { lyricsWindowTranslationSizePercent = newValue[.translationSize] }
            if newValue[.lineSpacing] != lyricsWindowLineSpacingPercent { lyricsWindowLineSpacingPercent = newValue[.lineSpacing] }
            if newValue[.romanizationGap] != lyricsWindowRomanizationGapPercent { lyricsWindowRomanizationGapPercent = newValue[.romanizationGap] }
            if newValue[.translationGap] != lyricsWindowTranslationGapPercent { lyricsWindowTranslationGapPercent = newValue[.translationGap] }
            if newValue[.upcomingDim] != lyricsWindowUpcomingDimPercent { lyricsWindowUpcomingDimPercent = newValue[.upcomingDim] }
            if newValue[.pastDim] != lyricsWindowPastDimPercent { lyricsWindowPastDimPercent = newValue[.pastDim] }
            if newValue[.blur] != lyricsWindowBlurPercent { lyricsWindowBlurPercent = newValue[.blur] }
        }
    }
    /// 九项任一变了就发出新的一份(读发布出来的值现算:@Published 是 willSet 语义,在回调里读属性拿到的还是旧值)。
    var lyricsWindowListTuningPublisher: AnyPublisher<LyricsWindowListTuning, Never> {
        Publishers.CombineLatest3(
            Publishers.CombineLatest3($lyricsWindowFontScalePercent, $lyricsWindowRomanizationSizePercent,
                                      $lyricsWindowTranslationSizePercent),
            Publishers.CombineLatest3($lyricsWindowLineSpacingPercent, $lyricsWindowRomanizationGapPercent,
                                      $lyricsWindowTranslationGapPercent),
            Publishers.CombineLatest3($lyricsWindowUpcomingDimPercent, $lyricsWindowPastDimPercent,
                                      $lyricsWindowBlurPercent))
            .map { a, b, c in
                LyricsWindowListTuning([.fontScale: a.0, .romanizationSize: a.1, .translationSize: a.2,
                                        .lineSpacing: b.0, .romanizationGap: b.1, .translationGap: b.2,
                                        .upcomingDim: c.0, .pastDim: c.1, .blur: c.2])
            }
            .eraseToAnyPublisher()
    }
    // 完整尺寸读音行、译文行各自的字体、粗细、颜色(「字体」「颜色」里那六格),空串都是跟随正文;字体另有「系统字体」那个记号
    // (`LyricsWindowSubLineStyle.systemFontFamily`),粗细存 `OverlayFontWeight` 的原始值。合起来读写走 `lyricsWindowSubLines`。
    // 迷你尺寸没有这几项,网页歌词跟完整尺寸同一套。见 07 章决策 217。
    @Published var lyricsWindowRomanizationFontFamily: String {
        didSet { defaults.set(lyricsWindowRomanizationFontFamily, forKey: Keys.lyricsWindowRomanizationFontFamily) }
    }
    @Published var lyricsWindowTranslationFontFamily: String {
        didSet { defaults.set(lyricsWindowTranslationFontFamily, forKey: Keys.lyricsWindowTranslationFontFamily) }
    }
    @Published var lyricsWindowRomanizationFontWeight: String {
        didSet { defaults.set(lyricsWindowRomanizationFontWeight, forKey: Keys.lyricsWindowRomanizationFontWeight) }
    }
    @Published var lyricsWindowTranslationFontWeight: String {
        didSet { defaults.set(lyricsWindowTranslationFontWeight, forKey: Keys.lyricsWindowTranslationFontWeight) }
    }
    @Published var lyricsWindowRomanizationColorHex: String {
        didSet { defaults.set(lyricsWindowRomanizationColorHex, forKey: Keys.lyricsWindowRomanizationColorHex) }
    }
    @Published var lyricsWindowTranslationColorHex: String {
        didSet { defaults.set(lyricsWindowTranslationColorHex, forKey: Keys.lyricsWindowTranslationColorHex) }
    }
    /// 六项合成两行;写的时候只改变了的那几项(没变的不广播)。
    var lyricsWindowSubLines: LyricsWindowSubLines {
        get {
            LyricsWindowSubLines().overriding([
                .romanizationFont: lyricsWindowRomanizationFontFamily,
                .romanizationWeight: lyricsWindowRomanizationFontWeight,
                .romanizationColor: lyricsWindowRomanizationColorHex,
                .translationFont: lyricsWindowTranslationFontFamily,
                .translationWeight: lyricsWindowTranslationFontWeight,
                .translationColor: lyricsWindowTranslationColorHex,
            ])
        }
        set {
            if newValue[.romanizationFont] != lyricsWindowRomanizationFontFamily { lyricsWindowRomanizationFontFamily = newValue[.romanizationFont] }
            if newValue[.romanizationWeight] != lyricsWindowRomanizationFontWeight { lyricsWindowRomanizationFontWeight = newValue[.romanizationWeight] }
            if newValue[.romanizationColor] != lyricsWindowRomanizationColorHex { lyricsWindowRomanizationColorHex = newValue[.romanizationColor] }
            if newValue[.translationFont] != lyricsWindowTranslationFontFamily { lyricsWindowTranslationFontFamily = newValue[.translationFont] }
            if newValue[.translationWeight] != lyricsWindowTranslationFontWeight { lyricsWindowTranslationFontWeight = newValue[.translationWeight] }
            if newValue[.translationColor] != lyricsWindowTranslationColorHex { lyricsWindowTranslationColorHex = newValue[.translationColor] }
        }
    }
    /// 六项任一变了就发出新的一份(读发布出来的值现算,理由同 `lyricsWindowListTuningPublisher`)。
    var lyricsWindowSubLinesPublisher: AnyPublisher<LyricsWindowSubLines, Never> {
        Publishers.CombineLatest(
            Publishers.CombineLatest3($lyricsWindowRomanizationFontFamily, $lyricsWindowRomanizationFontWeight,
                                      $lyricsWindowRomanizationColorHex),
            Publishers.CombineLatest3($lyricsWindowTranslationFontFamily, $lyricsWindowTranslationFontWeight,
                                      $lyricsWindowTranslationColorHex))
            .map { r, t in
                LyricsWindowSubLines().overriding([.romanizationFont: r.0, .romanizationWeight: r.1, .romanizationColor: r.2,
                                                   .translationFont: t.0, .translationWeight: t.1, .translationColor: t.2])
            }
            .eraseToAnyPublisher()
    }
    // MARK: 迷你尺寸自己那一套外观
    //
    // 跟上面完整尺寸那组**同名同结构、各存各的**。两种尺寸是两种用法:完整尺寸多半是摊开来看的,
    // 跟随封面好看;迷你常年钉在角落里当个小挂件,很多人要的是一块安静的纯色。共用一份配置就得
    // 二选一,所以分开。
    //
    // 默认值跟完整那套逐字一致 —— 第一次切到迷你时观感不变,想改再改。
    @Published var lyricsWindowMiniBackgroundMode: LyricsWindowBackgroundMode {
        didSet {
            defaults.set(lyricsWindowMiniBackgroundMode.rawValue, forKey: Keys.lyricsWindowMiniBackgroundMode)
        }
    }
    @Published var lyricsWindowMiniBackgroundColorHex: String {
        didSet {
            defaults.set(lyricsWindowMiniBackgroundColorHex, forKey: Keys.lyricsWindowMiniBackgroundColorHex)
            lyricsWindowMiniBackgroundColor = Color(
                hexWithAlpha: lyricsWindowMiniBackgroundColorHex,
                fallback: Self.defaultLyricsWindowBackgroundColorFallback)
        }
    }
    @Published var lyricsWindowMiniBackgroundColorEndHex: String {
        didSet {
            defaults.set(lyricsWindowMiniBackgroundColorEndHex, forKey: Keys.lyricsWindowMiniBackgroundColorEndHex)
            lyricsWindowMiniBackgroundColorEnd = Color(
                hexWithAlpha: lyricsWindowMiniBackgroundColorEndHex,
                fallback: Self.defaultLyricsWindowBackgroundColorEndFallback)
        }
    }
    @Published var lyricsWindowMiniGradientDirection: LyricsWindowGradientDirection {
        didSet {
            defaults.set(lyricsWindowMiniGradientDirection.rawValue, forKey: Keys.lyricsWindowMiniGradientDirection)
        }
    }
    @Published var lyricsWindowMiniFontFamily: String {
        didSet { defaults.set(lyricsWindowMiniFontFamily, forKey: Keys.lyricsWindowMiniFontFamily) }
    }
    private(set) var lyricsWindowMiniBackgroundColor: Color = .black
    private(set) var lyricsWindowMiniBackgroundColorEnd: Color = .black

    /// 迷你尺寸顶部那一行显示哪几样(歌名/歌手/专辑)。只管迷你,完整尺寸的曲目信息在左栏、另一套。
    @Published var lyricsWindowMiniHeaderFields: LyricsWindowMiniHeaderFields {
        didSet {
            defaults.set(lyricsWindowMiniHeaderFields.rawValue, forKey: Keys.lyricsWindowMiniHeaderFields)
        }
    }
    /// 迷你尺寸顶部那行下面要不要再摆一行「已播 / 总长」。
    ///
    /// **单独一颗设置,不并进 `lyricsWindowMiniHeaderFields`**:那个 OptionSet 管的是"这首歌的
    /// 哪几样元数据",三样是同质的、拼在同一行里用「-」隔开;时间不是元数据、也不排在那一行里
    /// (它自己一行、更小更淡)。并进去还会让老用户升级后默认拿不到 —— 那个键他们早就有值了,
    /// 新加的位一律是 0;单开一颗键则是"没存过就按默认 true",所有人升级即可见。
    @Published var lyricsWindowMiniShowsTime: Bool {
        didSet { defaults.set(lyricsWindowMiniShowsTime, forKey: Keys.lyricsWindowMiniShowsTime) }
    }
    /// 迷你顶部信息那一组占窗口宽度的百分之几,范围与默认见 `LyricsWindowMiniHeaderWidth`。
    @Published var lyricsWindowMiniHeaderWidthPercent: Double {
        didSet { defaults.set(lyricsWindowMiniHeaderWidthPercent, forKey: Keys.lyricsWindowMiniHeaderWidthPercent) }
    }
    /// 迷你顶部信息那一组占窗口高度的百分之几(字号和封面跟着缩放),范围与默认见 `LyricsWindowMiniHeaderSize`。
    @Published var lyricsWindowMiniHeaderHeightPercent: Double {
        didSet { defaults.set(lyricsWindowMiniHeaderHeightPercent, forKey: Keys.lyricsWindowMiniHeaderHeightPercent) }
    }
    /// 迷你顶部信息那一组左边要不要摆一枚封面小图。
    ///
    /// 只有迷你有这一项 —— 完整尺寸的封面是左栏那张大的,跟进度条、播控排在一起,是另一套排版。
    @Published var lyricsWindowMiniShowsCover: Bool {
        didSet { defaults.set(lyricsWindowMiniShowsCover, forKey: Keys.lyricsWindowMiniShowsCover) }
    }
    /// 迷你窗一行放不下时换行还是滚动(同悬浮歌词那颗,取舍见 `OverlayLineOverflow`)。
    /// 完整尺寸是一整页正文,恒换行,没有这一项。
    @Published var lyricsWindowMiniLineOverflow: OverlayLineOverflow {
        didSet { defaults.set(lyricsWindowMiniLineOverflow.rawValue, forKey: Keys.lyricsWindowMiniLineOverflow) }
    }
    /// 迷你窗中间的歌词排成单行、双行还是整页列表(多行),见 `LyricsWindowMiniLyricsLayout`。
    @Published var lyricsWindowMiniLyricsLayout: LyricsWindowMiniLyricsLayout {
        didSet { defaults.set(lyricsWindowMiniLyricsLayout.rawValue, forKey: Keys.lyricsWindowMiniLyricsLayout) }
    }
    /// 迷你尺寸的「卡拉OK效果」:关掉时迷你那份歌词压成整行高亮(`MiniLyricsSelection.lines`),单行 / 双行 / 多行一样;
    /// 完整尺寸另有一颗 `lyricsWindowLyricsKaraoke`(见 07 章决策 116)。生效靠歌词窗口的 `WindowPlayback.miniLines` 订阅它重新压行。
    @Published var lyricsWindowMiniLyricsKaraoke: Bool {
        didSet { defaults.set(lyricsWindowMiniLyricsKaraoke, forKey: Keys.lyricsWindowMiniLyricsKaraoke) }
    }
    /// 迷你尺寸歌词的粗细:选的是正文那一档,读音 / 译文按 `OverlayFontWeight.lyricsWindow*Steps` 跟着细;完整尺寸另有一颗
    /// `lyricsWindowFontWeight`(见 07 章决策 117)。
    @Published var lyricsWindowMiniFontWeight: OverlayFontWeight {
        didSet { defaults.set(lyricsWindowMiniFontWeight.rawValue, forKey: Keys.lyricsWindowMiniFontWeight) }
    }
    /// 迷你尺寸逐字填色时已唱那一端的颜色,见 `LyricsWindowKaraokeFill`(07 章决策 117)。
    @Published var lyricsWindowMiniKaraokeFill: LyricsWindowKaraokeFill {
        didSet { defaults.set(lyricsWindowMiniKaraokeFill.rawValue, forKey: Keys.lyricsWindowMiniKaraokeFill) }
    }
    /// 「已唱颜色 › 自定义颜色」那一色(`custom` 档才读)。
    @Published var lyricsWindowMiniKaraokeFillColorHex: String {
        didSet {
            defaults.set(lyricsWindowMiniKaraokeFillColorHex, forKey: Keys.lyricsWindowMiniKaraokeFillColorHex)
            lyricsWindowMiniKaraokeFillColor = Color(hexWithAlpha: lyricsWindowMiniKaraokeFillColorHex,
                                                     fallback: Self.defaultLyricsWindowMiniKaraokeFillColorFallback)
        }
    }
    private(set) var lyricsWindowMiniKaraokeFillColor: Color = AppSettings.defaultLyricsWindowMiniKaraokeFillColorFallback
    static let defaultLyricsWindowMiniKaraokeFillColorHex = "#FC3C44FF"
    static let defaultLyricsWindowMiniKaraokeFillColorFallback = Color(red: 0.988, green: 0.235, blue: 0.267)
    /// 迷你窗鼠标移上去要不要浮出那条控制条(走带三键 / 音量 / 歌词时间轴)。
    ///
    /// 给一颗开关而不是"想不要就别把鼠标放上去":这扇小窗常年钉在角落,指针路过它是常事,
    /// 每次路过都弹一排按钮对"只想看歌词"的人是纯打扰。关掉之后悬停只剩窗口控件那颗胶囊。
    @Published var lyricsWindowMiniShowsControls: Bool {
        didSet { defaults.set(lyricsWindowMiniShowsControls, forKey: Keys.lyricsWindowMiniShowsControls) }
    }
    /// 迷你窗底边那条进度条平时画不画。关掉之后只在悬停浮出控制条时跟着出现(照样能拖),默认开(07 章决策 178)。
    @Published var lyricsWindowMiniShowsProgress: Bool {
        didSet { defaults.set(lyricsWindowMiniShowsProgress, forKey: Keys.lyricsWindowMiniShowsProgress) }
    }
    /// 迷你窗「悬浮淡化」:指针一进窗要不要整扇窗变透明(07 章决策 118)。默认关,同悬浮歌词那颗。
    /// 开关在设置页迷你「行为」里,「重置」恢复成关。
    @Published var lyricsWindowMiniFadeOnHover: Bool {
        didSet { defaults.set(lyricsWindowMiniFadeOnHover, forKey: Keys.lyricsWindowMiniFadeOnHover) }
    }
    /// 「悬浮淡化」的从属项「淡化时点按穿透」(07 章决策 144):淡着的时候点按落到下面的窗口,按住 ⌥ 恢复。默认关。
    @Published var lyricsWindowMiniFadeClickThrough: Bool {
        didSet { defaults.set(lyricsWindowMiniFadeClickThrough, forKey: Keys.lyricsWindowMiniFadeClickThrough) }
    }
    /// 迷你窗「暂停时隐藏」「全屏时隐藏」(07 章决策 142),默认都关。跟悬浮歌词、灵动岛那几颗同名开关各管各的。
    /// 开关在设置页迷你「行为」里,「重置」恢复成关;执行在 `LyricsMiniPanelAutoHide`。
    @Published var lyricsWindowMiniHideWhenNotPlaying: Bool {
        didSet { defaults.set(lyricsWindowMiniHideWhenNotPlaying, forKey: Keys.lyricsWindowMiniHideWhenNotPlaying) }
    }
    @Published var lyricsWindowMiniHideInFullScreen: Bool {
        didSet { defaults.set(lyricsWindowMiniHideInFullScreen, forKey: Keys.lyricsWindowMiniHideInFullScreen) }
    }
    /// 迷你窗「纯音乐/无歌词时隐藏」(07 章决策 190),默认关;判据同悬浮歌词那颗 `hideWhenNoLyrics`,开关各管各的。
    @Published var lyricsWindowMiniHideWhenNoLyrics: Bool {
        didSet { defaults.set(lyricsWindowMiniHideWhenNoLyrics, forKey: Keys.lyricsWindowMiniHideWhenNoLyrics) }
    }
    /// 迷你窗「截屏时隐藏」(面板 `sharingType = .none`,接线在 `LyricsMiniPanelHost.make`)、「广告时隐藏」(执行在
    /// `LyricsMiniPanelAutoHide`),默认都关,同悬浮歌词那两颗;开关各管各的。见 07 章决策 209。
    @Published var lyricsWindowMiniHideDuringScreenCapture: Bool {
        didSet { defaults.set(lyricsWindowMiniHideDuringScreenCapture, forKey: Keys.lyricsWindowMiniHideDuringScreenCapture) }
    }
    @Published var lyricsWindowMiniHideDuringAds: Bool {
        didSet { defaults.set(lyricsWindowMiniHideDuringAds, forKey: Keys.lyricsWindowMiniHideDuringAds) }
    }
    /// 歌词文字色怎么定(完整 / 迷你各一套,同这一族其余外观设置)。判据与边界见
    /// `LyricsWindowTextColorMode`;`.custom` 档才读下面那个 hex。
    @Published var lyricsWindowTextColorMode: LyricsWindowTextColorMode {
        didSet { defaults.set(lyricsWindowTextColorMode.rawValue, forKey: Keys.lyricsWindowTextColorMode) }
    }
    @Published var lyricsWindowTextColorHex: String {
        didSet {
            defaults.set(lyricsWindowTextColorHex, forKey: Keys.lyricsWindowTextColorHex)
            lyricsWindowTextColor = Color(hexWithAlpha: lyricsWindowTextColorHex,
                                          fallback: Self.defaultLyricsWindowTextColorFallback)
        }
    }
    @Published var lyricsWindowMiniTextColorMode: LyricsWindowTextColorMode {
        didSet {
            defaults.set(lyricsWindowMiniTextColorMode.rawValue, forKey: Keys.lyricsWindowMiniTextColorMode)
        }
    }
    @Published var lyricsWindowMiniTextColorHex: String {
        didSet {
            defaults.set(lyricsWindowMiniTextColorHex, forKey: Keys.lyricsWindowMiniTextColorHex)
            lyricsWindowMiniTextColor = Color(hexWithAlpha: lyricsWindowMiniTextColorHex,
                                              fallback: Self.defaultLyricsWindowTextColorFallback)
        }
    }
    private(set) var lyricsWindowTextColor: Color = .white
    private(set) var lyricsWindowMiniTextColor: Color = .white
    /// 迷你尺寸的歌词字号**上限**。
    ///
    /// 不是"最终字号"。迷你的字号一直是跟着窗口尺寸算的(窗口拖小时字得跟着小,否则一句话
    /// 要占三行),这颗设置给的是那个算式的上限 —— 窗口够大时按用户设定,窗口小了仍被宽高压下来
    /// (见 LyricsWindowView.miniFontSize)。默认 34 = 460pt 宽的窗口按那个算式算出来的值。
    ///
    /// 完整尺寸没有这颗上限:那边字号由视口高宽反推(lyricFontSize),给的是「字号缩放」(`lyricsWindowFontScalePercent`),
    /// 在自动算出的字号上整体乘,拖窗口时照样跟着窗口变。
    @Published var lyricsWindowMiniFontSize: Double {
        didSet { defaults.set(lyricsWindowMiniFontSize, forKey: Keys.lyricsWindowMiniFontSize) }
    }
    /// 毛玻璃浓淡。只有 `.glass` 档读它;复用悬浮歌词那套五档 Material,不另起一套档位。
    @Published var lyricsWindowGlassIntensity: OverlayGlassIntensity {
        didSet { defaults.set(lyricsWindowGlassIntensity.rawValue, forKey: Keys.lyricsWindowGlassIntensity) }
    }
    @Published var lyricsWindowMiniGlassIntensity: OverlayGlassIntensity {
        didSet {
            defaults.set(lyricsWindowMiniGlassIntensity.rawValue, forKey: Keys.lyricsWindowMiniGlassIntensity)
        }
    }
    /// 渐变方向。只有 `.gradient` 档读它。
    @Published var lyricsWindowGradientDirection: LyricsWindowGradientDirection {
        didSet { defaults.set(lyricsWindowGradientDirection.rawValue, forKey: Keys.lyricsWindowGradientDirection) }
    }
    /// 上面两个 hex 的 Color 缓存(didSet 维护,别直接写)。
    private(set) var lyricsWindowBackgroundColor: Color = .black
    private(set) var lyricsWindowBackgroundColorEnd: Color = .black
    /// 暂停时灵动岛要不要缩到最小(广告时另有一颗 `notchCollapsesDuringAds`)—— 只剩贴着刘海的一小块,两只耳朵退化成
    /// "左封面、右音浪"的 iPhone 灵动岛式极简形态。关掉之后暂停时卡片保持暂停前的稳态/
    /// 展开尺寸不收缩,跟正常播放时一样显示歌名/歌词(位置冻结在暂停那一刻)。
    ///
    /// 默认值见 `defaultNotchCollapsesWhenPaused`。
    ///
    /// 判据本身**必须经 `NotchLyricsWindowController.isCollapsed` 走**(同上面 showsLyrics
    /// 那条纪律):真窗口那一侧订阅这个设置后镜像成 `@Published`,不在计算属性里直接读
    /// AppSettings——那样设置一改,依赖 isCollapsed 的视图不会立刻收到 objectWillChange。
    @Published var notchCollapsesWhenPaused: Bool {
        didSet { defaults.set(notchCollapsesWhenPaused, forKey: Keys.notchCollapsesWhenPaused) }
    }
    /// 要不要显示播放指示条(音浪)。默认 `true`。关掉之后两只耳朵都只按各自选的模块渲染,不带音浪(见
    /// NotchLyricsView.topRow 头上那段提醒)。
    @Published var notchShowsEqualizer: Bool {
        didSet { defaults.set(notchShowsEqualizer, forKey: Keys.notchShowsEqualizer) }
    }
    /// 音浪按播放器此刻的声音跳(`RealAudioMeter`),读不到时照旧按歌词时间轴。默认 `false`。
    @Published var notchEqualizerFollowsAudio: Bool {
        didSet { defaults.set(notchEqualizerFollowsAudio, forKey: Keys.notchEqualizerFollowsAudio) }
    }
    /// 音浪贴哪只耳朵的外缘。默认 `.right`。
    @Published var notchEqualizerEar: NotchEqualizerEar {
        didSet { defaults.set(notchEqualizerEar.rawValue, forKey: Keys.notchEqualizerEar) }
    }

    // MARK: - 展开态
    //
    // hover 展开区的两类自定义:①下一句预览本身能不能关(要"这首歌有下一句"和这个开关同时成立才画,
    // 见 NotchChromeSource.showsExpandedLyricPreview);②一块可选的"曲目信息头部"(封面 + 歌名/歌手/专辑,
    // 四项独立开关),解决"两只耳朵都配成非文本模块(比如剩余时长)时,hover 展开也看不出是哪首歌"这个缺口。
    //
    // 头部的封面(`notchExpandedShowsArtwork`)跟歌词行末尾那枚(`notchLyricRowShowsArtwork` /
    // `notchLyricRowArtworkPosition`,稳态/展开都常显,不属于这个分组)是两个独立开关、可以同时开;
    // 头部那枚没有位置选项,固定贴文字块左边。

    /// 下一句歌词预览开关。默认 `true`。
    @Published var notchExpandedShowsNextLine: Bool {
        didSet { defaults.set(notchExpandedShowsNextLine, forKey: Keys.notchExpandedShowsNextLine) }
    }
    /// 展开区那一排播放控制键(上一首/播放暂停/下一首)开关。默认 `true`。
    ///
    /// 关掉之后不是唯一的死胡同:`NotchEarModule` 本来就有「播放控制」这个选项(耳朵模块
    /// 八选一之一),想要一个不用 hover 就能点的入口,配一只耳朵成「播放控制」即可——两条
    /// 路一直并存,这个开关只是让"展开区里还要不要重复画一遍"变成用户能自己关的选择。
    @Published var notchExpandedShowsControls: Bool {
        didSet { defaults.set(notchExpandedShowsControls, forKey: Keys.notchExpandedShowsControls) }
    }
    /// 「多行歌词」:展开时歌词那一格(当前句 + 下一句预览)换成一段多行列表,行数见 `notchExpandedLyricListLines`。
    /// 决定展开区高度,走 `NotchChromeSource.expandedLyricListHeight` 那条镜像 + 重算几何的链路。
    @Published var notchExpandedLyricList: Bool {
        didSet { defaults.set(notchExpandedLyricList, forKey: Keys.notchExpandedLyricList) }
    }
    /// 「多行歌词」的行数,只取 `NotchExpandedMetrics.lyricListLineCounts` 里的几档(读的时候夹回)。
    @Published var notchExpandedLyricListLines: Int {
        didSet { defaults.set(notchExpandedLyricListLines, forKey: Keys.notchExpandedLyricListLines) }
    }
    /// 展开区进度条下面那行时间数字中间要不要显示"歌词时间轴微调"——跟菜单栏面板里那颗「− 歌词±0.5s +」
    /// 是同一份功能(`PlaybackCoordinator.nudgeLyricsOffset`/`resetLyricsOffset`),只是多了一个灵动岛入口。
    /// 默认值见 `defaultNotchExpandedShowsLyricsOffset`。
    ///
    /// 这个开关**只影响渲染,不影响高度**——按钮塞进的是时间行中间本来就空着的位置
    /// (`NotchScrubber` 的时间行左右两个时间数字之间),
    /// 按钮尺寸被刻意收窄到跟这一行本来的高度齐平,不会把行撑高,所以跟 `notchExpandedShowsNextLine`/
    /// `notchExpandedShowsControls` 那批不一样,**不需要**过 `NotchChromeSource`/
    /// `NotchExpandedMetrics` 那整套几何链路——走 `NotchPlayback` 现读即可(跟
    /// `notchLyricRowShowsArtwork` 同一个模式,理由见那个属性上面的注释)。
    @Published var notchExpandedShowsLyricsOffset: Bool {
        didSet { defaults.set(notchExpandedShowsLyricsOffset, forKey: Keys.notchExpandedShowsLyricsOffset) }
    }
    /// 曲目信息头部:封面缩略图,固定贴文字块左边。默认值见 `defaultNotchExpandedShowsArtwork`。
    @Published var notchExpandedShowsArtwork: Bool {
        didSet { defaults.set(notchExpandedShowsArtwork, forKey: Keys.notchExpandedShowsArtwork) }
    }
    /// 曲目信息头部:歌名。默认值见 `defaultNotchExpandedShowsTrackTitle`。
    @Published var notchExpandedShowsTrackTitle: Bool {
        didSet { defaults.set(notchExpandedShowsTrackTitle, forKey: Keys.notchExpandedShowsTrackTitle) }
    }
    /// 曲目信息头部:歌手。默认值见 `defaultNotchExpandedShowsArtist`。
    @Published var notchExpandedShowsArtist: Bool {
        didSet { defaults.set(notchExpandedShowsArtist, forKey: Keys.notchExpandedShowsArtist) }
    }
    /// 曲目信息头部:专辑。默认值见 `defaultNotchExpandedShowsAlbum`。
    @Published var notchExpandedShowsAlbum: Bool {
        didSet { defaults.set(notchExpandedShowsAlbum, forKey: Keys.notchExpandedShowsAlbum) }
    }
    /// 曲目信息头部右侧那排「快捷操作」画不画;哪一格放什么在 `notchQuickSlots`。默认 `true`:它跟头部四项一样是**并排**的一块,
    /// 常见配置下不改卡片高度(见 `NotchExpandedMetrics.trackInfoActionsHeight`)。走跟头部四项相同的
    /// "镜像 + 重算几何"链路:四项全关、只开它时头部就是它撑起来的 22pt。
    @Published var notchExpandedShowsQuickActions: Bool {
        didSet { defaults.set(notchExpandedShowsQuickActions, forKey: Keys.notchExpandedShowsQuickActions) }
    }

    /// 快捷操作的格子(设置「展开时」浮层里拖进拖出)。读回经 `NotchQuickSlots.fromStored`:没有格子时把旧的一串排法换成格子,
    /// 都没有是默认。第二行有东西时头部至少 46pt 高。
    @Published var notchQuickSlots: NotchQuickSlots {
        didSet { defaults.set(notchQuickSlots.stored, forKey: Keys.notchQuickActionSlots) }
    }

    /// 歌词行(`NotchLyricsView.lyricRowContent`)末尾那枚封面缩略图要不要显示。默认值见
    /// `defaultNotchLyricRowShowsArtwork`。稳态/展开两种形态都受这个开关影响(它本来就是稳态歌词行的
    /// 一部分,不是 hover 才出现的内容)。
    @Published var notchLyricRowShowsArtwork: Bool {
        didSet { defaults.set(notchLyricRowShowsArtwork, forKey: Keys.notchLyricRowShowsArtwork) }
    }
    /// 这枚封面贴歌词行的左边(歌词前面)还是右边(歌词后面)。默认 `.right`。
    @Published var notchLyricRowArtworkPosition: NotchLyricRowArtworkPosition {
        didSet { defaults.set(notchLyricRowArtworkPosition.rawValue, forKey: Keys.notchLyricRowArtworkPosition) }
    }
    /// 装得下的短句在歌词行里靠哪边。跟菜单栏共用 `LyricsRestingAlignment`,取值范围与失效条件见那个类型。
    ///
    /// 消费方是 `NotchLyricsView.lyricRowContent` 传给 `MarqueeText.restingAlignment` 的
    /// 那个参数(以及展开态的「下一句」预览,见那两处注释)——所以它**只影响渲染、不影响
    /// 几何**,不需要过 `NotchChromeSource`/`NotchExpandedMetrics` 那套高度链路,走
    /// `NotchPlayback` 现读即可(同 `notchLyricRowShowsArtwork` 那批的取舍)。
    @Published var notchLyricsAlignment: LyricsRestingAlignment {
        didSet { defaults.set(notchLyricsAlignment.rawValue, forKey: Keys.notchLyricsAlignment) }
    }
    /// 灵动岛歌词行的颜色:跟着强调色、自定义色,或沿歌词流动的彩虹(主行、副行、展开态「下一句」;自定义还管展开时的多行歌词列表,
    /// 05 章决策 120、153)。只影响渲染,走 `NotchPlayback` 现读,同 `notchLyricsAlignment`。
    @Published var notchLyricsColor: NotchLyricsColor {
        didSet { defaults.set(notchLyricsColor.rawValue, forKey: Keys.notchLyricsColor) }
    }
    /// 「自定义」那一档的颜色(`#RRGGBBAA`,不透明度不用)。
    @Published var notchLyricsColorHex: String {
        didSet { defaults.set(notchLyricsColorHex, forKey: Keys.notchLyricsColorHex) }
    }
    /// 灵动岛歌词行的「副行」:主行下面那 11pt 显示什么,四选一(不显示 / 下一句 / 译文 / 罗马音)。
    /// 文字走 `NotchPlayback` 现读,跟 `notchLyricsAlignment` 一样;几何上它决定歌词行要不要装下两行
    /// (`notchEffectiveLyricRowHeight`),另外选「下一句」时展开区那行「下一句歌词预览」被顶掉,
    /// 那条由控制器订阅两个 @Published 合成,判据在 Core `LyricSecondaryLine.expandedNextLinePreviewVisible`。
    @Published var notchSecondaryLine: LyricSecondaryLine {
        didSet { defaults.set(notchSecondaryLine.rawValue, forKey: Keys.notchSecondaryLine) }
    }
    /// 副行选了译文 / 读音、这首却一句都没有时:改显示下一句(默认)或只显示歌词。按整首判
    /// (`PlaybackCoordinator.shownSecondaryLine`);歌词行高度、展开区留不留「下一句」那一行仍按 `notchSecondaryLine` 定。
    @Published var notchSecondaryFallback: LyricSecondaryFallback {
        didSet { defaults.set(notchSecondaryFallback.rawValue, forKey: Keys.notchSecondaryFallback) }
    }
    /// 灵动岛歌词的字体族 / 粗细 / 字号(设置页灵动岛工具栏第二行「字体」浮层与抽屉「字体」组)。
    /// 文字本身走 `NotchPlayback` 现读,跟 `notchLyricsAlignment` 一样;字号上限由 `NotchLyricRowMetrics.mainFontSizeRange`
    /// 倒推、保证副行开着时两行塞得进行高上限。字号另外决定歌词行高度的下限(`notchEffectiveLyricRowHeight`),
    /// 那一半是几何,走 `NotchChromeSource.lyricRowHeight`。
    ///
    /// 只管**歌词文字**(主行、副行、展开区「下一句」预览、广告态那一格):耳朵里的歌名 / 歌手模块、曲目信息头部、
    /// 时间和按键是卡片本身的界面,不跟着走 —— 悬浮歌词和菜单栏的字体设置也只管歌词,三个面同一条边界。
    ///
    /// 字号只调**主行**;副行和展开预览固定 11pt(`NotchLyricRowMetrics.secondaryFontSize`)、粗细比主行细一档
    /// (`OverlayFontWeight.notchSecondarySteps`),理由见 Core 那两个常量的注释。三个派生 `Font` 在
    /// `recomputeNotchFonts()` 里算好,渲染路径只读(同悬浮歌词那四个派生字体的取舍)。
    @Published var notchFontFamilyName: String {
        didSet {
            defaults.set(notchFontFamilyName, forKey: Keys.notchFontFamilyName)
            recomputeNotchFonts()
        }
    }
    @Published var notchFontWeight: OverlayFontWeight {
        didSet {
            defaults.set(notchFontWeight.rawValue, forKey: Keys.notchFontWeight)
            recomputeNotchFonts()
        }
    }
    /// 主行字号(pt)。合法区间 `NotchLyricRowMetrics.mainFontSizeRange`,越界值在派生字体和行高两处都夹回,
    /// 这里存原值不改写 —— 跟别的持久化字段一样,读到什么存什么,由消费方兜底。
    @Published var notchFontSize: Double {
        didSet {
            defaults.set(notchFontSize, forKey: Keys.notchFontSize)
            recomputeNotchFonts()
        }
    }
    /// 灵动岛歌词行的高度(pt),上限 `NotchLyricRowMetrics.rowHeight`,默认刚好放得下文字(`defaultNotchLyricRowHeight`)。
    /// 这里存用户设的原值,实际画多高看 `notchEffectiveLyricRowHeight`;滑杆写回走 `setNotchLyricRowHeight(fromSlider:)`。
    /// 它改的是几何(卡片、窗口、展开区的位置),所以不走 `NotchPlayback`
    /// 现读,走 `NotchChromeSource.lyricRowHeight`:真窗口由控制器订阅这一项和字号、副行三项后重算,编辑台的替身现读。
    @Published var notchLyricRowHeight: Double {
        didSet { defaults.set(notchLyricRowHeight, forKey: Keys.notchLyricRowHeight) }
    }
    @Published var notchCenteredControls: Bool {
        didSet { defaults.set(notchCenteredControls, forKey: Keys.notchCenteredControls) }
    }

    /// 常态总高度。0 表示随当前屏幕、字号和歌词行自动收紧。
    @Published var notchHeight: Double {
        didSet { defaults.set(notchHeight, forKey: Keys.notchHeight) }
    }

    /// 单行布局单独记住高度，切换时不用重新调节。
    @Published var notchTopRowHeight: Double {
        didSet { defaults.set(notchTopRowHeight, forKey: Keys.notchTopRowHeight) }
    }
    /// 展开时将曲目信息和快捷操作合并到顶行。只改展开布局，切换预设时保留。
    @Published var notchInlineHeader: Bool {
        didSet { defaults.set(notchInlineHeader, forKey: Keys.notchInlineHeader) }
    }
    @Published var notchArtworkInset: Double {
        didSet { defaults.set(notchArtworkInset, forKey: Keys.notchArtworkInset) }
    }
    @Published var notchEqualizerInset: Double {
        didSet { defaults.set(notchEqualizerInset, forKey: Keys.notchEqualizerInset) }
    }
    var notchEarInsets: NotchEarInsets {
        NotchEarInsets(artwork: notchArtworkInset, equalizer: notchEqualizerInset)
    }

    var notchLayoutHeight: Double {
        get { notchLyricsLocation == .topRow ? notchTopRowHeight : notchHeight }
        set {
            if notchLyricsLocation == .topRow { notchTopRowHeight = newValue }
            else { notchHeight = newValue }
        }
    }

    /// 展开时多行歌词那一格的高度,关着「多行歌词」时为 0。列表跟着「副行」带译文 / 读音时每行高一截。
    static func notchExpandedLyricListHeight(enabled: Bool, lines: Int, secondary: LyricSecondaryLine, text: NotchTextMetrics) -> CGFloat {
        enabled ? NotchExpandedMetrics.lyricListHeight(lineCount: lines, secondaryRow: secondary.showsLyricListSecondary,
                                                       text: text) : 0
    }
    var notchExpandedLyricListHeight: CGFloat {
        Self.notchExpandedLyricListHeight(enabled: notchExpandedLyricList, lines: notchExpandedLyricListLines,
                                          secondary: notchSecondaryLine, text: notchTextMetrics)
    }
    /// 歌词行实际画多高:设定值夹到装得下当前字号和副行为止(`NotchLyricRowMetrics.effectiveRowHeight`)。
    var notchEffectiveLyricRowHeight: CGFloat {
        NotchLyricRowMetrics.effectiveRowHeight(
            setting: CGFloat(notchLyricRowHeight), fontSize: CGFloat(notchFontSize),
            twoLines: notchSecondaryLine.showsSecondaryRow)
    }
    /// 「高度」滑杆的可调区间:下界 = 装得下当前字号和副行的最小高度,上界 = 默认值。设置页「歌词行」组和菜单栏
    /// 快捷设置那两根读这一份;滑杆的显示值用 `notchEffectiveLyricRowHeight`,设定值低于下界时也按实际高度停在下界。
    var notchLyricRowHeightRange: ClosedRange<Double> {
        let lower = NotchLyricRowMetrics.contentMinimumRowHeight(
            fontSize: CGFloat(notchFontSize), twoLines: notchSecondaryLine.showsSecondaryRow)
        return Double(lower)...Double(NotchLyricRowMetrics.rowHeight)
    }
    /// 「高度」滑杆的写回,两根滑杆都走这里:拖到下界存成「刚好放得下」(`NotchLyricRowMetrics.storedRowHeight`),
    /// 之后开关副行、改字号高度仍跟着最小值走;带相等守卫,拖动中大量等值赋值不白广播、不白重算窗口几何。
    func setNotchLyricRowHeight(fromSlider value: Double) {
        let stored = Double(NotchLyricRowMetrics.storedRowHeight(
            fromSlider: CGFloat(value), fontSize: CGFloat(notchFontSize), twoLines: notchSecondaryLine.showsSecondaryRow))
        if stored != notchLyricRowHeight { notchLyricRowHeight = stored }
    }

    // 稳态/展开那一行左右两只耳朵各显示什么(见 NotchEarModule),默认值见 `defaultNotchLeftEar` /
    // `defaultNotchRightEar`。跟 notchCardStyle 同一个模式:纯持久化,NotchLyricsView 每次渲染直接读,
    // 不需要连带调窗口控制器"生效"——它们只改这一行画什么,不改任何几何。
    @Published var notchLeftEar: NotchEarModule {
        didSet { defaults.set(notchLeftEar.rawValue, forKey: Keys.notchLeftEar) }
    }
    @Published var notchRightEar: NotchEarModule {
        didSet { defaults.set(notchRightEar.rawValue, forKey: Keys.notchRightEar) }
    }
    /// 耳朵里的歌词放得下时靠中间还是靠两侧,左右耳共用。只影响渲染,`NotchPlayback` 现读。
    @Published var notchEarLyricsAlignment: NotchEarLyricsAlignment {
        didSet { defaults.set(notchEarLyricsAlignment.rawValue, forKey: Keys.notchEarLyricsAlignment) }
    }
    // 灵动岛贴在哪块屏幕上——存的是显示器 UUID(见 ScreenIdentity),空字符串 = 自动
    // (挑有刘海的那块)。跟 lockPosition/notchContentWidth 同一个模式:这里只负责持久化,
    // 不碰 NSWindow,由 SettingsView 的 Binding.set 显式调用窗口控制器让它立刻生效。
    @Published var notchScreenID: String {
        didSet { defaults.set(notchScreenID, forKey: Keys.notchScreenID) }
    }
    // 字体族名——空字符串表示"跟随系统",不用额外 enum/Optional 表达"未设置"。
    @Published var fontFamilyName: String {
        didSet {
            defaults.set(fontFamilyName, forKey: Keys.fontFamilyName)
            recomputeFonts()
        }
    }
    // 主歌词行字号(pt)。罗马音/译文/下一句预览三行的字号从这个值按比例换算(0.65x/0.7x)。
    @Published var fontSize: Double {
        didSet {
            defaults.set(fontSize, forKey: Keys.fontSize)
            recomputeFonts()
        }
    }
    // 主歌词行字重。跟字号同一个模式:
    // 这里选的是**主歌词行**那一档,罗马音/译文/下一句三行按固定的档位差推导(见
    // `OverlayFontWeight` 里那三个 `*Steps` 常量)。
    //
    // **只归悬浮歌词**。歌词窗口刻意不复用这一整套主题(见 LyricsWindowView 顶部注释:
    // foregroundColor / textStrokeEnabled / fontFamilyName / fontSize / overlayWidth 都不吃),
    // 灵动岛和菜单栏各有自己的一套。别因为名字里没有 overlay 就以为它是全局的 —— 所以这个
    // 键名带了 `overlay` 前缀,跟旁边两个没带前缀的历史遗留键(fontFamilyName / fontSize,
    // 它们同样只归悬浮歌词)不一样,新键不重复那个含糊。
    @Published var overlayFontWeight: OverlayFontWeight {
        didSet {
            defaults.set(overlayFontWeight.rawValue, forKey: Keys.overlayFontWeight)
            recomputeFonts()
        }
    }
    // 悬浮窗宽度(pt)。字号已经能调到 36pt,宽度却一直写死 640——字号调大后长歌词行
    // 很快就得换行,这里加个滑块让宽度也能跟着字号/个人喜好调。只在 didSet 里通知
    // WindowController 实时应用,不在这个 model 层直接碰 NSWindow(跟 lockPosition 等
    // 既有窗口相关设置同一个模式,由 SettingsView 里的 Binding.set 显式调用)。
    @Published var overlayWidth: Double {
        didSet { defaults.set(overlayWidth, forKey: Keys.overlayWidth) }
    }
    // 灵动岛歌词的固定宽度(pt):只在 didSet 里持久化,不在这个 model 层碰 NSWindow;每个灵动岛实例自己订阅它
    // (`NotchLyricsWindowController` init)。灵动岛宽度不跟着歌词内容变化,保持固定。
    @Published var notchContentWidth: Double {
        didSet { defaults.set(notchContentWidth, forKey: Keys.notchContentWidth) }
    }
    // 灵动岛 hover 展开后卡片撑到的宽度(pt)。跟 `notchContentWidth` 是一对:那个是
    // 稳态(下限),这个是展开态(上限),不变量「展开 ≥ 稳态」由 `NotchWidthBounds` 在读写两侧
    // 兜住 —— 这里**不**在 didSet 里互相夹(@Published 的 willSet 时机回读另一个值是旧值,夹出来
    // 的结果不可信;而且两个值一起写时先后顺序会互相打架)。同一个模式:只持久化,
    // 每个灵动岛实例自己订阅。
    @Published var notchExpandedContentWidth: Double {
        didSet { defaults.set(notchExpandedContentWidth, forKey: Keys.notchExpandedContentWidth) }
    }
    // 灵动岛卡片底部圆角(pt):`notchCornerRadius` 管所有没展开的状态,`notchExpandedCornerRadius` 管
    // hover 展开。存盘值:默认 / 跟随刘海 / 固定 pt,见 NotchOutline.defaultRadiusSetting;怎么画、两态怎么过渡见 NotchCornerProfile。
    @Published var notchCornerRadius: Double {
        didSet { defaults.set(notchCornerRadius, forKey: Keys.notchCornerRadius) }
    }
    @Published var notchExpandedCornerRadius: Double {
        didSet { defaults.set(notchExpandedCornerRadius, forKey: Keys.notchExpandedCornerRadius) }
    }
    // #RRGGBBAA。默认值统一取 ColorTheme.defaultTheme,不在这里硬编码(也别在这里复述它是哪一套,
    // 以 ColorTheme.defaultTheme 的注释为准)。
    @Published var foregroundColorHex: String {
        didSet {
            defaults.set(foregroundColorHex, forKey: Keys.foregroundColorHex)
            foregroundColor = Color(hexWithAlpha: foregroundColorHex, fallback: .white)
        }
    }

    /// 悬浮歌词自己的译文色。空串跟随正文,指定颜色自带不透明度。
    @Published var overlayTranslationColorHex: String {
        didSet { defaults.set(overlayTranslationColorHex, forKey: Keys.overlayTranslationColorHex) }
    }
    // #RRGGBBAA。默认 alpha=0(全透明),保留"没有背景、文字直接浮在桌面上"的原有观感——
    // 没主动去设置面板改过的人,悬浮窗外观应该跟改动前逐像素一致。
    @Published var backgroundColorHex: String {
        didSet {
            defaults.set(backgroundColorHex, forKey: Keys.backgroundColorHex)
            backgroundColor = Color(hexWithAlpha: backgroundColorHex, fallback: .clear)
            backgroundIsVisible = Self.backgroundVisible(hex: backgroundColorHex, glass: overlayBackgroundGlass)
        }
    }
    /// 悬浮歌词的字换成沿行流动的彩虹(`RainbowLyrics`):已唱全亮、未唱打 `RainbowLyrics.unsungOpacity` 的折,
    /// 文字色和未唱色(含跟随封面)这时只是备用。配色主题的一项(`ColorTheme.rainbow`),OBS 网页跟着它。见 04 章决策 78。
    @Published var overlayRainbow: Bool {
        didSet { defaults.set(overlayRainbow, forKey: Keys.overlayRainbow) }
    }
    // 保留旧的玻璃开关，卡片阴影、点击区域和编辑台边界都依赖它。
    @Published var overlayBackgroundGlass: Bool {
        didSet {
            defaults.set(overlayBackgroundGlass, forKey: Keys.overlayBackgroundGlass)
            backgroundIsVisible = Self.backgroundVisible(hex: backgroundColorHex, glass: overlayBackgroundGlass)
        }
    }
    // 原有的着色毛玻璃和原生液态玻璃各自记住上次的档位。
    @Published var overlayUsesLiquidGlass: Bool {
        didSet { defaults.set(overlayUsesLiquidGlass, forKey: Keys.overlayUsesLiquidGlass) }
    }
    @Published var overlayGlassStyle: LyricsGlassStyle {
        didSet { defaults.set(overlayGlassStyle.rawValue, forKey: Keys.overlayGlassStyle) }
    }
    @Published var overlayGlassTuning: LyricsGlassTuning {
        didSet { defaults.set(overlayGlassTuning.stored, forKey: Keys.overlayGlassTuning) }
    }
    var overlayBackgroundStyle: OverlayBackgroundStyle {
        get {
            guard overlayBackgroundGlass else { return .color }
            return overlayUsesLiquidGlass ? .liquidGlass : .frostedGlass
        }
        set {
            let style = OverlayBackgroundStyle.available.contains(newValue) ? newValue : .frostedGlass
            guard style != overlayBackgroundStyle else { return }
            if style != .color { overlayUsesLiquidGlass = style == .liquidGlass }
            let glass = style != .color
            if overlayBackgroundGlass != glass { overlayBackgroundGlass = glass }
        }
    }
    @Published var overlayGlassIntensity: OverlayGlassIntensity {
        didSet { defaults.set(overlayGlassIntensity.rawValue, forKey: Keys.overlayGlassIntensity) }
    }
    /// 悬浮歌词文字整块的不透明度,跟文字颜色从哪来无关,跟自定义颜色自带的透明度相乘。读的时候已夹回范围,
    /// 没存过是 1(`OverlayTextOpacity.defaultValue`)。见 04 章决策 99。
    @Published var overlayTextOpacity: Double {
        didSet { defaults.set(overlayTextOpacity, forKey: Keys.overlayTextOpacity) }
    }
    /// 悬浮歌词的播放控制(控制排、解锁键、「位置已固定」提示)用歌词的背景色和文字颜色(`OverlayToolbarPalette`),
    /// 默认关。不进 `ColorTheme`:换主题不会把它关掉。见 04 章决策 138。
    @Published var overlayToolbarFollowsTheme: Bool {
        didSet { defaults.set(overlayToolbarFollowsTheme, forKey: Keys.overlayToolbarFollowsTheme) }
    }
    /// 「自定义」档那颗调色盘没被改过时的起点。取白色 = 这扇窗一直以来的正文色,从它开始调
    /// 比从一个随机颜色开始更接近用户心里的"现在这样,我微调一下"。
    static let defaultLyricsWindowTextColorHex = "#FFFFFFFF"
    static let defaultLyricsWindowTextColorFallback = Color.white
    /// 迷你字号上限的默认值 / 可调区间。区间两头都有实测依据:14 以下在 460pt 宽里已经小到
    /// 不如去看菜单栏那一行;48 以上一句中文就顶到两行、把下一行和译文挤出窗外。
    static let defaultLyricsWindowMiniFontSize: Double = 34
    static let lyricsWindowMiniFontSizeRange: ClosedRange<Double> = 14...48

    /// 读盘时把数值夹进滑杆的范围。
    static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// 自定义背景的默认配色:深蓝灰到近黑的竖向渐变。
    ///
    /// 默认档位是「跟随封面」,所以这两个值只在用户**主动切到**纯色/渐变那一刻才第一次被看到 ——
    /// 给一个能直接用的深色,而不是纯黑或透明:切过去看到一片全黑会让人以为设置坏了,而透明
    /// 又会撞上"白字配浅底"(这扇窗的文字默认是白的,见 LyricsWindowBackgroundLuma)。
    static let defaultLyricsWindowBackgroundColorHex = "#2B2D42FF"
    static let defaultLyricsWindowBackgroundColorEndHex = "#12131AFF"
    static let defaultLyricsWindowBackgroundColorFallback = Color(red: 0.169, green: 0.176, blue: 0.259)
    static let defaultLyricsWindowBackgroundColorEndFallback = Color(red: 0.071, green: 0.075, blue: 0.102)

    /// 「背景可见」= 背景色 alpha > 0.02 **或**毛玻璃开着。三处联动都读它:窗口阴影
    /// (LyricsOverlayWindowController)、拖拽捕获层(LyricsOverlayView.overlayBackground)、
    /// 编辑台的虚线边界(OverlayEditorStage)。玻璃是一块实打实的卡片,阴影和边界的语义跟纯色一致。
    static func backgroundVisible(hex: String, glass: Bool) -> Bool {
        glass || (NSColor(hexStringWithAlpha: hex)?.alphaComponent ?? 0) > 0.02
    }
    /// karaokeUnsungColorHex 首次没有存过时的默认值:把 `foregroundHex` 的 alpha 乘上
    /// `WordKaraokeGradient.dimOpacity`,RGB 不变 —— 数值上就是"文字颜色在 dimOpacity 下的样子",
    /// 不管用户的文字颜色实际是什么。
    /// 纯颜色换算、不碰任何状态,所以 nonisolated:`ColorTheme` 的解码和内置预设都在非隔离上下文里调它。
    nonisolated static func dimmedForegroundHex(_ foregroundHex: String) -> String {
        guard let rgb = NSColor(hexStringWithAlpha: foregroundHex)?.usingColorSpace(.sRGB) else {
            return "#FFFFFF59"
        }
        return NSColor(
            srgbRed: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent,
            alpha: rgb.alphaComponent * WordKaraokeGradient.dimOpacity
        ).hexStringWithAlpha
    }
    // 见 Keys.followsCoverArt 注释。纯持久化,不在这里连带计算任何缓存值——实际生效
    // 靠 PlaybackCoordinator.displayForegroundColor 读取这个开关+按曲目算出的动态色,
    // 跟 foregroundColorHex/backgroundColorHex 那种"存 hex→didSet 里转 Color 缓存"的
    // 模式不一样,因为这个开关本身不是一个颜色值。
    @Published var followsCoverArt: Bool {
        didSet { defaults.set(followsCoverArt, forKey: Keys.followsCoverArt) }
    }
    // 用户在"外观"设置里"把当前配色存为新主题"存下的自定义配色主题列表(ColorTheme.swift)——
    // 跟内置预设(ColorTheme.builtInPresets,不持久化、每次都是同一份字面量)分开存放,
    // 这里只放用户自己存的那些。JSON 编码成字符串持久化的理由见 Keys.customColorThemesJSON
    // 注释。
    @Published var customColorThemes: [ColorTheme] {
        didSet {
            let json = (try? JSONEncoder().encode(customColorThemes)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            defaults.set(json, forKey: Keys.customColorThemesJSON)
        }
    }
    /// 灵动岛「我的预设」(`NotchStylePreset`,内置那几套不存盘)。读盘时缺字段按出厂值补(`NotchStylePreset.decodeList`)。
    @Published var customNotchPresets: [NotchStylePreset] {
        didSet { defaults.set(NotchStylePreset.encodeList(customNotchPresets), forKey: Keys.customNotchPresetsJSON) }
    }
    // 设置页「网页版」卡片:哪个网页音乐平台(BrowserPositionProbe.supportedPlatforms 的 id)配对了哪些
    // 浏览器(FeatureSettingsStore.trustedPlayers 的 bundle id)。只是 AppSettings 这边的持久化——真正让探针
    // 生效要靠写配对的地方双写进 BrowserPositionProbe.shared.platformBrowserPairs(见 BrowserPairing,跟
    // romanizationScripts 同一个模式),这个属性本身不会被 LyrimuseCore 直接读到。
    @Published var browserPlatformPairs: [String: Set<String>] {
        didSet {
            let json = (try? JSONEncoder().encode(browserPlatformPairs)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            defaults.set(json, forKey: Keys.browserPlatformPairsJSON)
        }
    }

    // 用户自己从「应用程序」里挑进来的浏览器。bundle id → 引擎族的 rawValue。
    //
    // 存的是**判定结果**而不是"用户加过这个 App":引擎族是靠读那个 App 的脚本定义现场判出来的
    // (BrowserAutomationPermission.detectedFamily),把结论存下来,免得每次启动都去磁盘上
    // 重读一遍别人的 bundle。App 被卸载/换成别的版本时最坏是多留一条无效记录 —— 而
    // `isInstalled` 这道门会让它不出现在任何候选里,不会有实际影响。
    //
    // 跟 browserPlatformPairs 同一个模式:这边只管持久化,运行期要靠调用点双写进
    // BrowserAutomationPermission.manuallyAddedFamilies(启动时在 AppDelegate 灌一次)。
    @Published var manualBrowserFamilies: [String: String] {
        didSet {
            let json = (try? JSONEncoder().encode(manualBrowserFamilies)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            defaults.set(json, forKey: Keys.manualBrowserFamiliesJSON)
        }
    }

    // 浏览器那道 JS 开关最近一次**被实测证明可用**的时刻(bundle id → 时间)。
    //
    // 存这个是因为那道开关的状态**根本读不出来** —— Chromium 系存在浏览器 profile 的
    // `Preferences` 里,别的 App 读那个目录要「完全磁盘访问权限」。不存的话设置页只能永远显示
    // 「无法确认状态」,用户手动开完没有任何反馈,每次重开设置又回到原点。
    //
    // 它记的是**"某时刻实测通过"这个事实**,不是"现在一定还开着" —— 用户后来把开关
    // 关掉我们无从得知。所以 UI 上一律带着"上次检测"的口径说,并且永远保留重新检测的入口,
    // 不许写成"已开启"这种断言当下的说法。
    @Published var browserJSVerifiedAt: [String: Date] {
        didSet {
            let json = (try? JSONEncoder().encode(browserJSVerifiedAt)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            defaults.set(json, forKey: Keys.browserJSVerifiedAtJSON)
        }
    }

    // 缓存值——LyricsOverlayView.body 随 poller.currentLine 每 50ms 重跑一次(逐字填色
    // 需要),不应该每次渲染都重新解析 hex 字符串/重新查 NSFontManager(会在换行瞬间跟
    // 换行动画的重新挂载撞在同一帧、造成卡顿感)。只在真正的输入(字体/字号/颜色四个
    // 字段)变化时的 didSet 里重算一次,渲染路径只读这些已经算好的值。
    @Published private(set) var foregroundColor: Color = .white
    @Published private(set) var backgroundColor: Color = .clear
    @Published private(set) var backgroundIsVisible: Bool = false
    @Published private(set) var textStrokeColor: Color = .black.opacity(0.65)
    @Published private(set) var karaokeUnsungColor: Color = .white.opacity(0.35)
    @Published private(set) var mainFont: Font = .system(size: 20, weight: .bold)
    @Published private(set) var romanizationFont: Font = .system(size: 13, weight: .medium)
    @Published private(set) var translationFont: Font = .system(size: 14, weight: .regular)
    @Published private(set) var previewFont: Font = .system(size: 14, weight: .medium)
    /// 下一句逐词读音:读音字号再乘下一句的比例,下一句连同读音是它开唱后的等比缩小版(04 章决策 83)。
    @Published private(set) var previewRomanizationFont: Font = .system(size: 9, weight: .medium)
    /// 上面几份字体的 AppKit 孪生。悬浮窗要知道"这一行不换行得多宽"才能决定对唱两侧留白让多少
    /// (见 `OverlayCardGeometry.elasticInsetScale`),而测宽只能用 `NSFont`。必须跟对应的
    /// `Font` 在**同一次** `recomputeFonts()` 里由同一组入参派生 —— 各算各的迟早会漂,而漂了不会
    /// 报错,只会让留白让多让少差一点(同 `notchMainNSFont` 那条)。
    @Published private(set) var overlayNSFonts = OverlayNSFonts()
    // 灵动岛歌词的三个派生字体,同上只在输入变化时重算、渲染路径只读:主行 / 主行同字号细一档
    // (广告态倒计时那截,跟「广告中」并排、刻意比它轻)/ 副行与展开区「下一句」预览(固定 11pt、细一档)。
    // 初值 = 加设置前 NotchLyricsView 里那三处硬编码,init() 末尾 recomputeNotchFonts() 立刻覆盖。
    @Published private(set) var notchMainFont: Font = .system(size: 13, weight: .semibold)
    @Published private(set) var notchMainDetailFont: Font = .system(size: 13, weight: .medium)
    @Published private(set) var notchSecondaryFont: Font = .system(size: 11, weight: .medium)
    /// 主行那份字体的 AppKit 孪生。灵动岛歌词行的跟唱滚动要知道每个词画出来多宽,而测宽只能用
    /// `NSFont`。必须跟 `notchMainFont` 在**同一次** `recomputeNotchFonts()` 里由同一组入参派生 ——
    /// 各算各的迟早会漂,而漂了不会报错,只会让滚动偏移逐词错位。
    @Published private(set) var notchTextMetrics = NotchTextMetrics.standard
    @Published private(set) var notchMainNSFont: NSFont = .systemFont(ofSize: 13, weight: .semibold)
    /// 副行那份字体的 AppKit 孪生,按宽度断句量副行宽用。同上,跟 `notchSecondaryFont` 同一次派生。
    @Published private(set) var notchSecondaryNSFont: NSFont = .systemFont(ofSize: 11, weight: .medium)

    // 四行的字重从**用户选的那一档**推导(档位差见 `OverlayFontWeight`,那边有 selftest 钉着阶梯)。
    // 副行三行的字号 = 主句字号 × `overlayRowFontScale` 那一项。
    private func recomputeFonts() {
        let weight = overlayFontWeight
        let size = CGFloat(fontSize)
        let scale = overlayRowFontScale
        mainFont = .overlayFont(
            familyName: fontFamilyName, size: size, weight: weight)
        romanizationFont = .overlayFont(
            familyName: fontFamilyName, size: size * scale.romanization,
            weight: weight.lighter(by: OverlayFontWeight.romanizationSteps))
        translationFont = .overlayFont(
            familyName: fontFamilyName, size: size * scale.translation,
            weight: weight.lighter(by: OverlayFontWeight.translationSteps))
        previewFont = .overlayFont(
            familyName: fontFamilyName, size: size * scale.nextLine,
            weight: weight.lighter(by: OverlayFontWeight.nextLinePreviewSteps))
        previewRomanizationFont = .overlayFont(
            familyName: fontFamilyName, size: size * scale.nextLine * scale.romanization,
            weight: weight.lighter(by: OverlayFontWeight.romanizationSteps))
        // AppKit 孪生:同一组入参、同一次派生,别在别处另算一遍。
        overlayNSFonts = OverlayNSFonts(
            main: .overlayFont(familyName: fontFamilyName, size: size, weight: weight),
            romanization: .overlayFont(
                familyName: fontFamilyName, size: size * scale.romanization,
                weight: weight.lighter(by: OverlayFontWeight.romanizationSteps)),
            translation: .overlayFont(
                familyName: fontFamilyName, size: size * scale.translation,
                weight: weight.lighter(by: OverlayFontWeight.translationSteps)),
            preview: .overlayFont(
                familyName: fontFamilyName, size: size * scale.nextLine,
                weight: weight.lighter(by: OverlayFontWeight.nextLinePreviewSteps)),
            previewRomanization: .overlayFont(
                familyName: fontFamilyName, size: size * scale.nextLine * scale.romanization,
                weight: weight.lighter(by: OverlayFontWeight.romanizationSteps)))
    }

    /// 灵动岛那三个派生字体。字体族空串 = 系统字体、族名没装时回落系统字体,都由 `Font.overlayFont`
    /// 兜底;字号夹回 Core 的合法区间。默认三件推出来的正好是加设置前的三处硬编码(13 semibold / 13 medium /
    /// 11 medium),selftest 钉着粗细那一档的推导。
    private func recomputeNotchFonts() {
        let family = notchFontFamilyName
        let size = NotchLyricRowMetrics.clampedMainFontSize(CGFloat(notchFontSize))
        let weight = notchFontWeight
        let lighter = weight.lighter(by: OverlayFontWeight.notchSecondarySteps)
        notchMainFont = .overlayFont(familyName: family, size: size, weight: weight)
        notchMainNSFont = .overlayFont(familyName: family, size: size, weight: weight)
        notchMainDetailFont = .overlayFont(familyName: family, size: size, weight: lighter)
        let secondarySize = NotchLyricRowMetrics.secondaryFontSize(forMain: size)
        notchSecondaryFont = .overlayFont(
            familyName: family, size: secondarySize, weight: lighter)
        notchSecondaryNSFont = .overlayFont(
            familyName: family, size: secondarySize, weight: lighter)
        // 整句用 TextKit，逐字用 Core Text 并向上取整。24pt 楷体分别要 33 和 34pt，
        // 每行少算 1pt 就可能让五行歌词最上面一句被当作残行隐藏。
        let layout = NSLayoutManager()
        func lineHeight(_ font: NSFont) -> CGFloat {
            max(layout.defaultLineHeight(for: font), ceil(font.ascender - font.descender + font.leading))
        }
        notchTextMetrics = NotchTextMetrics(fontSize: size,
                                            mainHeight: lineHeight(notchMainNSFont),
                                            secondaryHeight: lineHeight(notchSecondaryNSFont))
    }

    /// `defaults` 只有两处传别的:遥测造「全默认的那一份」(`telemetryDefaultSettingSnapshot`),编辑台悬停预设造预览副本
    /// (`previewCopy`)。传别的时只读写它,不碰 `UserDefaults.standard`。
    init(defaults: UserDefaults = .standard) {
        defaultsSlot = DefaultsSlot(defaults)
        // 播放器别名换成本体的,排在读 Discord 排除名单之前;歌词偏移那份 `LyricsOffsetStore` 在这之后才读。
        if defaults === UserDefaults.standard {
            PlayerAliasMigration.migrateDefaults(defaults, dataDir: LyrimusePaths.configDir)
        }
        // 一次性迁移:全局「卡拉OK效果」拆成三个展示面各自的开关。老用户如果把全局那颗
        // **关了**,三个面当时实际都是整行高亮 —— 拆完必须三边都还是关,兜底写 true 的话他的歌词会在
        // 某次升级后悄悄变回逐字填色、而他什么都没改过。旧键 init 末尾由 pruneObsoleteDefaults 清掉,
        // 所以迁出来的值要**立刻落盘**(init 里的赋值不触发 didSet),不然下次启动读到 nil 又回默认。
        // (局部变量而不是回读 self.xxx:init 里所有存储属性赋完之前不准碰 self,同下面
        //  legacyHideDuringCapture 那段的写法。)
        let legacyKaraoke = defaults.object(forKey: Keys.preferWordLevelKaraoke) as? Bool
        let overlayKaraoke = (defaults.object(forKey: Keys.overlayLyricsKaraoke) as? Bool) ?? legacyKaraoke ?? Self.defaultOverlayLyricsKaraoke
        let notchKaraoke = (defaults.object(forKey: Keys.notchLyricsKaraoke) as? Bool) ?? legacyKaraoke ?? Self.defaultNotchLyricsKaraoke
        overlayLyricsKaraoke = overlayKaraoke
        notchLyricsKaraoke = notchKaraoke
        if legacyKaraoke != nil {
            defaults.set(overlayKaraoke, forKey: Keys.overlayLyricsKaraoke)
            defaults.set(notchKaraoke, forKey: Keys.notchLyricsKaraoke)
        }
        japaneseReadingStyle = defaults.string(forKey: Keys.japaneseReadingStyle)
            .flatMap(JapaneseReadingStyle.init(rawValue:)) ?? .romaji
        perWordReadingPosition = PerWordReadingPosition.stored(defaults.string(forKey: Keys.perWordReadingPosition))
        lyricsChineseVariant = defaults.string(forKey: Keys.lyricsChineseVariant)
            .flatMap(ChineseVariant.init(rawValue:)) ?? .off
        hasSeenChineseLyrics = defaults.bool(forKey: Keys.hasSeenChineseLyrics)
        hasShownMenuBarPositionHint = defaults.bool(forKey: Keys.hasShownMenuBarPositionHint)
        showRomanization = (defaults.object(forKey: Keys.showRomanization) as? Bool) ?? true
        podcastTranscriptFollowsAudio = (defaults.object(forKey: Keys.podcastTranscriptFollowsAudio) as? Bool) ?? false
        lyricsAutoAlign = (defaults.object(forKey: Keys.lyricsAutoAlign) as? Bool) ?? false
        splitLongLyricLines = (defaults.object(forKey: Keys.splitLongLyricLines) as? Bool) ?? false
        mergeShortLyricLines = (defaults.object(forKey: Keys.mergeShortLyricLines) as? Bool) ?? false
        // 没存过时按界面语言取默认值,以 `RomanizationScripts.defaultScripts(chineseUI:)` 为准,
        // 别在注释或文案里另抄一份具体开了哪几项。L10n.current 直接读 np:appLanguage 那个键,
        // 不依赖 self.appLanguage(它在下面才赋值)。
        // 升级上来、从没手动改过的老用户保留原来的四项全开(判据见 upgradeDefaultToPersist),只判一次。
        let romanizationMigrated = defaults.bool(forKey: Keys.romanizationDefaultMigrated)
        if let keep = RomanizationScripts.upgradeDefaultToPersist(
            storedRaw: defaults.object(forKey: Keys.romanizationScripts) as? Int,
            completedOnboarding: defaults.bool(forKey: Keys.hasCompletedOnboarding),
            migrated: romanizationMigrated) {
            defaults.set(keep.rawValue, forKey: Keys.romanizationScripts)
        }
        if !romanizationMigrated { defaults.set(true, forKey: Keys.romanizationDefaultMigrated) }
        if let stored = defaults.object(forKey: Keys.romanizationScripts) as? Int {
            let merged = RomanizationScripts.addingNewLanguages(
                storedRaw: stored, knownRaw: defaults.object(forKey: Keys.romanizationScriptsKnown) as? Int)
            if merged.rawValue != stored { defaults.set(merged.rawValue, forKey: Keys.romanizationScripts) }
        }
        defaults.set(RomanizationScripts.known.rawValue, forKey: Keys.romanizationScriptsKnown)
        romanizationScripts = (defaults.object(forKey: Keys.romanizationScripts) as? Int)
            .map(RomanizationScripts.init(rawValue:))
            ?? RomanizationScripts.defaultScripts(chineseUI: L10n.current.hasPrefix("zh"))
        // 默认值见 `showTranslationDefault`,只管从没碰过这个开关的人。L10n.languageOverride 直接读 np:appLanguage
        // (不经过 self.appLanguage,那个要到下面几行才被赋值)。走完过引导的老用户第一次带这条逻辑启动时,
        // 没存过、且只看系统算出的默认值跟它不同的那份,补存只看系统的值,升级后照旧(14 章决策 344)。
        let translationDefault = Self.showTranslationDefault
        let translationDefaultPinned = defaults.bool(forKey: Keys.translationDefaultPinned)
        Self.pinLegacyTranslationDefault(Keys.showTranslation, in: defaults, migrated: translationDefaultPinned,
                                         current: translationDefault)
        showTranslation = (defaults.object(forKey: Keys.showTranslation) as? Bool) ?? translationDefault
        // 悬浮歌词那份读音 / 译文:第一次跑到这里时,歌词窗口那份存过值的照抄一次、打上标记,之后两份各管各的。
        // 别写成"没存过就读歌词窗口那份":没碰过悬浮歌词开关的人改了歌词窗口,下次启动悬浮歌词也会跟着变。
        if !defaults.bool(forKey: Keys.overlayContentTogglesMigrated) {
            for (window, overlay) in [(Keys.showRomanization, Keys.overlayShowRomanization),
                                      (Keys.showTranslation, Keys.overlayShowTranslation)]
            where defaults.object(forKey: overlay) == nil {
                if let stored = defaults.object(forKey: window) as? Bool { defaults.set(stored, forKey: overlay) }
            }
            defaults.set(true, forKey: Keys.overlayContentTogglesMigrated)
        }
        overlayShowRomanization = (defaults.object(forKey: Keys.overlayShowRomanization) as? Bool) ?? true
        // 悬浮歌词那份放在上面的照抄之后补存:先补存会挡掉照抄,用户在歌词窗口改过的值就抄不过来。
        Self.pinLegacyTranslationDefault(Keys.overlayShowTranslation, in: defaults, migrated: translationDefaultPinned,
                                         current: translationDefault)
        if !translationDefaultPinned { defaults.set(true, forKey: Keys.translationDefaultPinned) }
        overlayShowTranslation = (defaults.object(forKey: Keys.overlayShowTranslation) as? Bool) ?? translationDefault
        // 默认开。 只改这个兜底值是**不够**的:init() 里的赋值不触发 didSet,而真正去
        // 注册登录项的是 didSet 里那句 LoginItemManager.setEnabled —— 光改这里会变成
        // "开关显示开着、系统里其实没注册"的假象。补的那一步在
        // AppDelegate.applicationDidFinishLaunching 里,两处必须一起看。
        launchAtLoginEnabled = (defaults.object(forKey: Keys.launchAtLoginEnabled) as? Bool) ?? true
        silentLaunch = (defaults.object(forKey: Keys.silentLaunch) as? Bool) ?? false
        receiveBetaUpdates = (defaults.object(forKey: Keys.receiveBetaUpdates) as? Bool) ?? false
        updateSource = defaults.string(forKey: Keys.updateSource).flatMap(UpdateSource.Preference.init(rawValue:)) ?? .auto
        youTubeMusicAutoSkipAds = (defaults.object(forKey: Keys.youTubeMusicAutoSkipAds) as? Bool) ?? false
        telemetryEnabled = (defaults.object(forKey: Keys.telemetryEnabled) as? Bool) ?? true
        if let raw = defaults.array(forKey: Keys.launchPlayersOnLyrimuseOpen) as? [String] {
            launchPlayersOnLyrimuseOpen = Set(raw.compactMap(PlaybackPlayer.init(rawValue:)))
        } else {
            // 布尔年代的一次性迁移:「打开 Lyrimuse 时启动 X」当年只在唯一具体播放器时才显示,true 就迁成
            // 那一个;含糊(纯 auto / 两个以上)当年开关本来就藏着,迁成空。选中集合从共享文件读一次。
            let legacy = (defaults.object(forKey: Keys.launchMusicOnLyrimuseOpen) as? Bool) ?? false
            let migrated = PlayerLinkage.migratedLaunchSet(
                legacyEnabled: legacy, selectedPlayers: PlaybackPlayerPreference.selected, requiresSole: true)
            launchPlayersOnLyrimuseOpen = migrated
            // 迁移结果当场落盘:init 里的首次赋值不触发 didSet,而旧布尔键在 init 末尾就被 pruneObsoleteDefaults
            // 清掉 —— 不写的话第二次启动既没有新键也没有旧键,这个功能静默变成关。
            defaults.set(migrated.map(\.rawValue).sorted(), forKey: Keys.launchPlayersOnLyrimuseOpen)
        }
        quitWithPlayers = Set(((defaults.array(forKey: Keys.quitWithPlayers) as? [String]) ?? [])
            .compactMap(PlaybackPlayer.init(rawValue:)))
        engineServiceEnabled = (defaults.object(forKey: Keys.engineServiceEnabled) as? Bool) ?? false
        showInDock = (defaults.object(forKey: Keys.showInDock) as? Bool) ?? true
        showsDockProgress = (defaults.object(forKey: Keys.showsDockProgress) as? Bool) ?? false
        nowPlayingNotifications = (defaults.object(forKey: Keys.nowPlayingNotifications) as? Bool)
            ?? Self.defaultNowPlayingNotifications
        webLyricsEnabled = (defaults.object(forKey: Keys.webLyricsEnabled) as? Bool) ?? false
        webLyricsAllowLAN = (defaults.object(forKey: Keys.webLyricsAllowLAN) as? Bool) ?? false
        webLyricsAllowLANControl = (defaults.object(forKey: Keys.webLyricsAllowLANControl) as? Bool) ?? false
        webLyricsPort = WebLyricsPort.clamped((defaults.object(forKey: Keys.webLyricsPort) as? Int) ?? WebLyricsPort.standard)
        // 拆开之前 OBS 跟着网页歌词的总开关走:没存过时取那个开关,升级上来的用法不变。
        let storedObs = defaults.object(forKey: Keys.obsLyricsEnabled) as? Bool
        let obsEnabled = storedObs ?? (defaults.object(forKey: Keys.webLyricsEnabled) as? Bool) ?? false
        obsLyricsEnabled = obsEnabled
        // 继承来的值当场落盘(init 里的赋值不触发 didSet):不落的话之后只关网页歌词,下次启动 OBS 也跟着关了。
        if storedObs == nil { defaults.set(obsEnabled, forKey: Keys.obsLyricsEnabled) }
        obsLyricsAllowLAN = (defaults.object(forKey: Keys.obsLyricsAllowLAN) as? Bool) ?? false
        obsSongCard = defaults.string(forKey: Keys.obsSongCard).flatMap(WebLyricsObsPayload.SongCard.init(rawValue:)) ?? .off
        obsLyricsPort = WebLyricsPort.clamped((defaults.object(forKey: Keys.obsLyricsPort) as? Int) ?? WebLyricsPort.obsStandard,
                                              fallback: WebLyricsPort.obsStandard)
        if let token = defaults.string(forKey: Keys.obsLyricsToken), !token.isEmpty {
            obsLyricsToken = token
        } else {
            let token = WebLyricsAccess.makeToken()
            defaults.set(token, forKey: Keys.obsLyricsToken)
            obsLyricsToken = token
        }
        if let token = defaults.string(forKey: Keys.webLyricsToken), !token.isEmpty {
            webLyricsToken = token
        } else {
            let token = WebLyricsAccess.makeToken()
            defaults.set(token, forKey: Keys.webLyricsToken)
            webLyricsToken = token
        }
        listeningStatsSource = defaults.string(forKey: Keys.listeningStatsSource)
            .flatMap(ListeningStatsSourcePreference.init(rawValue:)) ?? .defaultValue
        discordPresenceEnabled = (defaults.object(forKey: Keys.discordPresenceEnabled) as? Bool) ?? false
        discordStatusDisplay = defaults.string(forKey: Keys.discordStatusDisplay)
            .flatMap(DiscordPresence.StatusLine.init(rawValue:)) ?? .title
        discordListeningName = defaults.string(forKey: Keys.discordListeningName)
            .flatMap(DiscordPresence.ListeningName.init(rawValue:)) ?? .player
        discordKeepWhenPaused = (defaults.object(forKey: Keys.discordKeepWhenPaused) as? Bool) ?? false
        discordExcludedBundles = Set((defaults.array(forKey: Keys.discordExcludedBundles) as? [String]) ?? [])
        discordBadge = defaults.string(forKey: Keys.discordBadge).flatMap(DiscordPresence.Badge.init(rawValue:)) ?? .lyrimuse
        discordButtonListen = (defaults.object(forKey: Keys.discordButtonListen) as? Bool) ?? false
        discordButtonGetLyrimuse = (defaults.object(forKey: Keys.discordButtonGetLyrimuse) as? Bool) ?? true
        discordCustomButtonEnabled = (defaults.object(forKey: Keys.discordCustomButtonEnabled) as? Bool) ?? false
        discordCustomButtonLabel = defaults.string(forKey: Keys.discordCustomButtonLabel) ?? ""
        discordCustomButtonURL = defaults.string(forKey: Keys.discordCustomButtonURL) ?? ""
        discordHideSongInfo = (defaults.object(forKey: Keys.discordHideSongInfo) as? Bool) ?? false
        discordLine1 = defaults.string(forKey: Keys.discordLine1).flatMap(DiscordPresence.LineContent.init(rawValue:)) ?? .title
        discordLine2 = defaults.string(forKey: Keys.discordLine2).flatMap(DiscordPresence.LineContent.init(rawValue:)) ?? .artist
        discordLine3 = defaults.string(forKey: Keys.discordLine3).flatMap(DiscordPresence.LineContent.init(rawValue:)) ?? .album
        discordShowProgress = (defaults.object(forKey: Keys.discordShowProgress) as? Bool) ?? true
        discordLabelArtistAlbum = (defaults.object(forKey: Keys.discordLabelArtistAlbum) as? Bool) ?? false
        // 默认开。多显示一句下文对跟读几乎总是有用的,而这一项本身不占额外窗口高度。
        showNextLinePreview = (defaults.object(forKey: Keys.showNextLinePreview) as? Bool) ?? true
        overlayDuetAlignmentOverride = defaults.string(forKey: Keys.overlayDuetAlignmentOverride)
            .flatMap(OverlayDuetAlignmentOverride.init(rawValue:)) ?? .automatic
        // 默认 .wrap:换行是这个窗口一直以来的行为,滚动是另一档可选项 —— 升级上来的人
        // 排版必须逐像素不变。
        overlayLineOverflow = defaults.string(forKey: Keys.overlayLineOverflow)
            .flatMap(OverlayLineOverflow.init(rawValue:)) ?? .wrap
        // 默认关:换句一直是直接换掉,升级上来的人看到的不变。
        overlayLineChangeAnimation = (defaults.object(forKey: Keys.overlayLineChangeAnimation) as? Bool) ?? false
        overlayNextLineArrangement = defaults.string(forKey: Keys.overlayNextLineArrangement)
            .flatMap(OverlayNextLineArrangement.init(rawValue:)) ?? .below
        overlayRomanizationSpacing = (defaults.object(forKey: Keys.overlayRomanizationSpacing) as? Double)
            ?? OverlayRowSpacing.defaultValue
        overlayTranslationSpacing = (defaults.object(forKey: Keys.overlayTranslationSpacing) as? Double)
            ?? OverlayRowSpacing.defaultValue
        overlayNextLineSpacing = (defaults.object(forKey: Keys.overlayNextLineSpacing) as? Double)
            ?? OverlayRowSpacing.defaultValue
        overlayRomanizationScale = (defaults.object(forKey: Keys.overlayRomanizationScale) as? Double)
            ?? OverlayRowFontScale.Item.romanization.defaultValue
        overlayTranslationScale = (defaults.object(forKey: Keys.overlayTranslationScale) as? Double)
            ?? OverlayRowFontScale.Item.translation.defaultValue
        overlayNextLineScale = (defaults.object(forKey: Keys.overlayNextLineScale) as? Double)
            ?? OverlayRowFontScale.Item.nextLine.defaultValue
        showLyricsInMenuBar = (defaults.object(forKey: Keys.showLyricsInMenuBar) as? Bool) ?? false
        showLyricsInTouchBar = (defaults.object(forKey: Keys.showLyricsInTouchBar) as? Bool) ?? false
        showLiveActivity = (defaults.object(forKey: Keys.showLiveActivity) as? Bool) ?? false
        liveActivityCardStyle = defaults.string(forKey: Keys.liveActivityCardStyle).flatMap(LiveActivityCardStyle.init(rawValue:)) ?? .classic
        liveActivityCardOptions = LiveActivityCardOptionStore(json: defaults.string(forKey: Keys.liveActivityCardItems))
        liveActivityCardLines = Self.liveActivityCardLines(stored: defaults.object(forKey: Keys.liveActivityCardLines) as? Int)
        liveActivityPillStyle = defaults.string(forKey: Keys.liveActivityPillStyle).flatMap(LiveActivityPillStyle.init(rawValue:)) ?? .coverAndLyrics
        liveActivityPillSides = defaults.string(forKey: Keys.liveActivityPillSides).flatMap(LiveActivityPillSides.init(name:))
            .flatMap { $0.style == nil ? $0 : nil }
        liveActivityPillWidths = LiveActivityPillWidthStore(json: defaults.string(forKey: Keys.liveActivityPillWidths))
        touchBarLyricsKaraoke = (defaults.object(forKey: Keys.touchBarLyricsKaraoke) as? Bool) ?? Self.defaultTouchBarLyricsKaraoke
        touchBarLyricsColorMode = TouchBarLyricsColorMode.resolved(
            stored: defaults.string(forKey: Keys.touchBarLyricsColorMode),
            legacyFollowsCover: defaults.object(forKey: Keys.touchBarLyricsFollowsCover) as? Bool,
            fallback: Self.defaultTouchBarLyricsColorMode)
        touchBarLyricsColorHex = defaults.string(forKey: Keys.touchBarLyricsColorHex) ?? Self.defaultTouchBarLyricsColorHex
        touchBarLyricsDimLevel = (defaults.object(forKey: Keys.touchBarLyricsDimLevel) as? Double)
            ?? TouchBarLyricsStyle.defaultDimLevel
        touchBarLyricsFontSize = (defaults.object(forKey: Keys.touchBarLyricsFontSize) as? Double)
            ?? TouchBarLyricsStyle.defaultFontSize
        touchBarShowsArtwork = (defaults.object(forKey: Keys.touchBarShowsArtwork) as? Bool) ?? Self.defaultTouchBarShowsArtwork
        touchBarShowsControls = (defaults.object(forKey: Keys.touchBarShowsControls) as? Bool) ?? Self.defaultTouchBarShowsControls
        touchBarSecondaryLine = defaults.string(forKey: Keys.touchBarSecondaryLine)
            .flatMap(LyricSecondaryLine.init(rawValue:)) ?? Self.defaultTouchBarSecondaryLine
        touchBarSecondaryFallback = defaults.string(forKey: Keys.touchBarSecondaryFallback)
            .flatMap(LyricSecondaryFallback.init(rawValue:)) ?? Self.defaultTouchBarSecondaryFallback
        touchBarArtworkSide = defaults.string(forKey: Keys.touchBarArtworkSide)
            .flatMap(TouchBarSide.init(rawValue:)) ?? Self.defaultTouchBarArtworkSide
        touchBarControlsSide = defaults.string(forKey: Keys.touchBarControlsSide)
            .flatMap(TouchBarSide.init(rawValue:)) ?? Self.defaultTouchBarControlsSide
        touchBarLyricsAlignment = defaults.string(forKey: Keys.touchBarLyricsAlignment)
            .flatMap(LyricsRestingAlignment.init(rawValue:)) ?? Self.defaultTouchBarLyricsAlignment
        touchBarHidesControlStrip = (defaults.object(forKey: Keys.touchBarHidesControlStrip) as? Bool)
            ?? Self.defaultTouchBarHidesControlStrip
        touchBarShowsMoreKey = (defaults.object(forKey: Keys.touchBarShowsMoreKey) as? Bool)
            ?? Self.defaultTouchBarShowsMoreKey
        touchBarHidesCollapseKey = (defaults.object(forKey: Keys.touchBarHidesCollapseKey) as? Bool)
            ?? Self.defaultTouchBarHidesCollapseKey
        touchBarExpandOnPlay = (defaults.object(forKey: Keys.touchBarExpandOnPlay) as? Bool)
            ?? Self.defaultTouchBarExpandOnPlay
        touchBarCollapseWhenPaused = (defaults.object(forKey: Keys.touchBarCollapseWhenPaused) as? Bool)
            ?? Self.defaultTouchBarCollapseWhenPaused
        touchBarPauseCollapseDelaySecs = TouchBarAutoPresent.normalizedPauseCollapseDelaySecs(
            defaults.object(forKey: Keys.touchBarPauseCollapseDelaySecs) as? Int)
        touchBarCollapseWhenNoLyrics = (defaults.object(forKey: Keys.touchBarCollapseWhenNoLyrics) as? Bool)
            ?? Self.defaultTouchBarCollapseWhenNoLyrics
        touchBarCollapseWhileTyping = (defaults.object(forKey: Keys.touchBarCollapseWhileTyping) as? Bool)
            ?? Self.defaultTouchBarCollapseWhileTyping
        touchBarCollapseInApps = (defaults.array(forKey: Keys.touchBarCollapseInApps) as? [String]).map(Set.init)
            ?? Self.defaultTouchBarCollapseInApps
        menuBarLyricsMaxChars = (defaults.object(forKey: Keys.menuBarLyricsMaxChars) as? Int) ?? 60
        // 默认 250pt:大约中文 19 个字、英文 37 个字,菜单栏上占一小条,不至于把右边
        // 其它 App 的图标挤走。从 200 改上来 —— 用户把自己在用的这一版菜单栏
        // 配置定为默认,他的滑杆停在 250。这一项**不在「重置」范围内**(宽度是他点名要留的
        // 结构性设置),所以这个数字只对新装 / 没存过这个键的配置生效。
        menuBarLyricsWidth = CGFloat(Self.clamped(
            (defaults.object(forKey: Keys.menuBarLyricsWidth) as? Double) ?? 250, to: Self.menuBarLyricsWidthRange))
        // 默认见 Self.defaultMenuBarLyricsWidthMode:
        // 重置按钮和这里的兜底读同一份常量,不各自硬编码。
        menuBarLyricsWidthMode = defaults.string(forKey: Keys.menuBarLyricsWidthMode)
            .flatMap(MenuBarLyricsWidthMode.init(rawValue:)) ?? Self.defaultMenuBarLyricsWidthMode
        // 只认菜单栏那三档:读到「自动」(灵动岛才有)时面板下拉、设置页分段一个都勾不上。
        menuBarLyricsAlignment = defaults.string(forKey: Keys.menuBarLyricsAlignment)
            .flatMap(LyricsRestingAlignment.init(rawValue:))
            .flatMap { LyricsRestingAlignment.menuBarOptions.contains($0) ? $0 : nil }
            ?? Self.defaultMenuBarLyricsAlignment
        // 默认开:这是把"当前唱到哪"带进菜单栏的增量信息,且只在有逐字数据时出现;
        // 菜单栏歌词本身默认关着,不存在"谁都没选就改变观感"的问题。
        menuBarLyricsKaraoke = (defaults.object(forKey: Keys.menuBarLyricsKaraoke) as? Bool) ?? Self.defaultMenuBarLyricsKaraoke
        // 同上面那段迁移:旧全局开关关着时菜单栏实际也没染过色(它是两层与的关系),拆完照旧不染。
        if legacyKaraoke == false {
            menuBarLyricsKaraoke = false
            defaults.set(false, forKey: Keys.menuBarLyricsKaraoke)
        }
        menuBarLyricsTextColorHex = defaults.string(forKey: Keys.menuBarLyricsTextColorHex) ?? Self.defaultMenuBarLyricsTextColorHex
        menuBarLyricsFillColorHex = defaults.string(forKey: Keys.menuBarLyricsFillColorHex) ?? Self.defaultMenuBarLyricsFillColorHex
        menuBarLyricsRainbow = (defaults.object(forKey: Keys.menuBarLyricsRainbow) as? Bool) ?? false
        menuBarLyricsIconPosition = defaults.string(forKey: Keys.menuBarLyricsIconPosition)
            .flatMap(MenuBarLyricsIconPosition.init(rawValue:)) ?? Self.defaultMenuBarLyricsIconPosition
        menuBarLyricsPlacement = defaults.string(forKey: Keys.menuBarLyricsPlacement)
            .flatMap(MenuBarLyricsPlacement.init(rawValue:)) ?? Self.defaultMenuBarLyricsPlacement
        menuBarCenterScreen = defaults.string(forKey: Keys.menuBarCenterScreen) ?? Self.defaultMenuBarCenterScreen
        menuBarLyricsFontFamily = defaults.string(forKey: Keys.menuBarLyricsFontFamily) ?? Self.defaultMenuBarLyricsFontFamily
        menuBarLyricsFontWeight = defaults.string(forKey: Keys.menuBarLyricsFontWeight)
            .flatMap(OverlayFontWeight.init(rawValue:)) ?? Self.defaultMenuBarLyricsFontWeight
        menuBarLyricsFontSize = CGFloat(
            (defaults.object(forKey: Keys.menuBarLyricsFontSize) as? Double) ?? Double(Self.defaultMenuBarLyricsFontSize))
        menuBarSecondaryLine = defaults.string(forKey: Keys.menuBarSecondaryLine)
            .flatMap(LyricSecondaryLine.init(rawValue:)) ?? Self.defaultMenuBarSecondaryLine
        menuBarTranslationInline = (defaults.object(forKey: Keys.menuBarTranslationInline) as? Bool)
            ?? Self.defaultMenuBarTranslationInline
        menuBarSecondaryFallback = defaults.string(forKey: Keys.menuBarSecondaryFallback)
            .flatMap(LyricSecondaryFallback.init(rawValue:)) ?? Self.defaultMenuBarSecondaryFallback
        // 默认关,理由见属性上那段注释(改的是既有手势的语义)。
        menuBarHoverShowsControls = (defaults.object(forKey: Keys.menuBarHoverShowsControls) as? Bool)
            ?? Self.defaultMenuBarHoverShowsControls
        menuBarPanelLayout = MenuBarPanelLayout.decode(defaults.string(forKey: Keys.menuBarPanelLayout))
        menuBarShowsTitleWhenNoLyrics = (defaults.object(forKey: Keys.menuBarShowsTitleWhenNoLyrics) as? Bool)
            ?? Self.defaultMenuBarShowsTitleWhenNoLyrics
        menuBarKeepsLyricsWhenPaused = (defaults.object(forKey: Keys.menuBarKeepsLyricsWhenPaused) as? Bool)
            ?? Self.defaultMenuBarKeepsLyricsWhenPaused
        menuBarIconStyle = defaults.string(forKey: Keys.menuBarIconStyle)
            .flatMap(MenuBarIconStyle.init(rawValue:)) ?? .default
        menuBarIconAnimates = (defaults.object(forKey: Keys.menuBarIconAnimates) as? Bool) ?? true
        menuBarIconShowsArtwork = (defaults.object(forKey: Keys.menuBarIconShowsArtwork) as? Bool) ?? false
        menuBarIconSize = defaults.string(forKey: Keys.menuBarIconSize)
            .flatMap(MenuBarIconSize.init(rawValue:)) ?? .standard
        menuBarLyricsContent = defaults.string(forKey: Keys.menuBarLyricsContent)
            .flatMap(MenuBarLyricsContent.init(rawValue:)) ?? Self.defaultMenuBarLyricsContent
        // 夹进设置页 Stepper 的区间(0.05~2 秒):导入 / 手改成 0 或负数时,提前 / 延后快捷键会没反应或反过来。
        lyricsOffsetStepMs = min(max((defaults.object(forKey: Keys.lyricsOffsetStepMs) as? Int) ?? 200, 50), 2000)
        manualPickLocksLyrics = (defaults.object(forKey: Keys.manualPickLocksLyrics) as? Bool) ?? false
        textStrokeEnabled = (defaults.object(forKey: Keys.textStrokeEnabled) as? Bool) ?? ColorTheme.defaultTheme.textStrokeEnabled
        overlayBackgroundGlass = (defaults.object(forKey: Keys.overlayBackgroundGlass) as? Bool) ?? false
        overlayRainbow = (defaults.object(forKey: Keys.overlayRainbow) as? Bool) ?? false
        overlayUsesLiquidGlass = OverlayBackgroundStyle.available.contains(.liquidGlass) && defaults.bool(forKey: Keys.overlayUsesLiquidGlass)
        overlayGlassStyle = defaults.string(forKey: Keys.overlayGlassStyle)
            .flatMap(LyricsGlassStyle.init(rawValue:)) ?? .default
        overlayGlassTuning = LyricsGlassTuning(stored: defaults.dictionary(forKey: Keys.overlayGlassTuning) as? [String: Double])
        overlayGlassIntensity = defaults.string(forKey: Keys.overlayGlassIntensity)
            .flatMap(OverlayGlassIntensity.init(rawValue:)) ?? .default
        overlayTextOpacity = OverlayTextOpacity.clamped(defaults.object(forKey: Keys.overlayTextOpacity) as? Double)
        overlayToolbarFollowsTheme = (defaults.object(forKey: Keys.overlayToolbarFollowsTheme) as? Bool) ?? false
        textStrokeColorHex = defaults.string(forKey: Keys.textStrokeColorHex) ?? ColorTheme.defaultTheme.textStrokeColorHex
        textStrokeWidth = defaults.string(forKey: Keys.textStrokeWidth).flatMap(OverlayTextStrokeWidth.init(rawValue:)) ?? .default
        lockPosition = (defaults.object(forKey: Keys.lockPosition) as? Bool) ?? false
        overlayFadeOnHover = (defaults.object(forKey: Keys.overlayFadeOnHover) as? Bool) ?? false
        overlayHoverOpacity = OverlayHoverFade.clamped(defaults.object(forKey: Keys.overlayHoverOpacity) as? Double)
        overlayDragNeedsLongPress =
            (defaults.object(forKey: Keys.overlayDragNeedsLongPress) as? Bool) ?? false
        overlayShowHoverControls =
            (defaults.object(forKey: Keys.overlayShowHoverControls) as? Bool) ?? true
        overlayHoverControlsTrigger = .stored(defaults.string(forKey: Keys.overlayHoverControlsTrigger))
        overlayFollowsActiveScreen = defaults.bool(forKey: Keys.overlayFollowsActiveScreen)
        // 默认自由拖动:这是改动前唯一的行为,老用户的窗口不能因为升级自己跑去居中。
        overlayPlacementMode = defaults.string(forKey: Keys.overlayPlacementMode)
            .flatMap(OverlayPlacementMode.init(rawValue:)) ?? .free
        // 灵动岛那两个的**兜底不是 false,而是悬浮歌词那一份的值**(拆分时的
        // 迁移)。拆之前两个形态共用一份,老用户如果配的是"截屏时隐藏",拆完必须两边都还
        // 隐藏 —— 兜底写 false 的话,他的灵动岛会在某次升级后**悄悄开始出现在截图里**,而他
        // 什么都没改过。这类"静默放宽一条隐私设置"的迁移事故没有补救机会:截出去的图收不回来。
        //
        // 用局部变量而不是直接读 `self.hideDuringScreenCapture`:类的 init 在所有存储
        // 属性都赋值完之前不准碰 self,那样写编译不过("used before being initialized")。
        let legacyHideDuringCapture = (defaults.object(forKey: Keys.hideDuringScreenCapture) as? Bool) ?? false
        let legacyHideWhenNotPlaying = (defaults.object(forKey: Keys.hideWhenNotPlaying) as? Bool) ?? false
        hideDuringScreenCapture = legacyHideDuringCapture
        hideWhenNotPlaying = legacyHideWhenNotPlaying
        notchHideDuringScreenCapture =
            (defaults.object(forKey: Keys.notchHideDuringScreenCapture) as? Bool) ?? legacyHideDuringCapture
        notchHideWhenNotPlaying =
            (defaults.object(forKey: Keys.notchHideWhenNotPlaying) as? Bool) ?? legacyHideWhenNotPlaying
        // 继承来的值当场落盘:init 里的首次赋值不触发 didSet,不写的话灵动岛这份永远没存过,每次启动都
        // 重新跟着悬浮歌词那份走 —— 用户之后只关掉悬浮歌词的「截屏时隐藏」,重启后灵动岛也跟着不再隐藏。
        if defaults.object(forKey: Keys.notchHideDuringScreenCapture) == nil {
            defaults.set(legacyHideDuringCapture, forKey: Keys.notchHideDuringScreenCapture)
        }
        if defaults.object(forKey: Keys.notchHideWhenNotPlaying) == nil {
            defaults.set(legacyHideWhenNotPlaying, forKey: Keys.notchHideWhenNotPlaying)
        }
        notchHideInFullScreen = (defaults.object(forKey: Keys.notchHideInFullScreen) as? Bool)
            ?? Self.defaultNotchHideInFullScreen
        notchShowOnLockScreen = (defaults.object(forKey: Keys.notchShowOnLockScreen) as? Bool)
            ?? Self.defaultNotchShowOnLockScreen
        hideWhenNoLyrics = (defaults.object(forKey: Keys.hideWhenNoLyrics) as? Bool) ?? false
        overlayHideInFullScreen = (defaults.object(forKey: Keys.overlayHideInFullScreen) as? Bool) ?? false
        notchCollapseLyricsWhenNoLyrics = (defaults.object(forKey: Keys.notchCollapseLyricsWhenNoLyrics) as? Bool)
            ?? Self.defaultNotchCollapseLyricsWhenNoLyrics
        notchListenMilestones = (defaults.object(forKey: Keys.notchListenMilestones) as? Bool)
            ?? Self.defaultNotchListenMilestones
        notchShowsTrackDrop = (defaults.object(forKey: Keys.notchShowsTrackDrop) as? Bool)
            ?? Self.defaultNotchShowsTrackDrop
        notchGestures = (defaults.object(forKey: Keys.notchGestures) as? Bool) ?? Self.defaultNotchGestures
        notchVolumeBannerForVolumeKeys = (defaults.object(forKey: Keys.notchVolumeBannerForVolumeKeys) as? Bool)
            ?? Self.defaultNotchVolumeBannerForVolumeKeys
        notchFadeLyricRowOnHover = (defaults.object(forKey: Keys.notchFadeLyricRowOnHover) as? Bool)
            ?? Self.defaultNotchFadeLyricRowOnHover
        notchShowsProgressLine = (defaults.object(forKey: Keys.notchShowsProgressLine) as? Bool)
            ?? Self.defaultNotchShowsProgressLine
        notchProgressLineStyle = defaults.string(forKey: Keys.notchProgressLineStyle)
            .flatMap(NotchProgressLineStyle.init(rawValue:)) ?? Self.defaultNotchProgressLineStyle
        // 只认「跟随系统」和有语言包的几种,别的(手改 / 导入的)按跟随系统:不然语言下拉一个都勾不上。
        appLanguage = defaults.string(forKey: Keys.appLanguage)
            .flatMap { $0 == "system" || UILanguage.packs.contains($0) ? $0 : nil } ?? "system"
        appearanceMode = defaults.string(forKey: Keys.appearanceMode)
            .flatMap(AppAppearanceMode.init(rawValue:)) ?? .system
        hasCompletedOnboarding = (defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool)
            ?? (defaults.object(forKey: Keys.hasShownAutomationOnboarding) as? Bool) ?? false
        hasOfferedICloudImport =
            (defaults.object(forKey: Keys.hasOfferedICloudImport) as? Bool) ?? false
        // 一次性迁移:互斥的"悬浮窗样式"拆成两个独立开关之前,只可能同时生效一个——
        // 用旧值原样映射过来,保留用户当下已经在看的那个,不强行帮用户多打开另一个
        // (想同时开两个,拆开之后自己在设置里再手动开)。旧 key 只读不删,留着无害。
        //
        // 两个开关先算进局部变量、最后才一次性赋给属性:下面第二段迁移需要读到"算到目前为止
        // 是什么值",而在 init() 里所有存储属性都赋值完成之前读 self 的属性是编译错误
        // ('self' used in property access before all stored properties are initialized)。
        var classicOn: Bool
        var notchOn: Bool
        if let legacyStyle = defaults.string(forKey: Keys.overlayStyle) {
            classicOn = (defaults.object(forKey: Keys.classicOverlayEnabled) as? Bool) ?? (legacyStyle != "notch")
            notchOn = (defaults.object(forKey: Keys.notchOverlayEnabled) as? Bool) ?? (legacyStyle == "notch")
        } else {
            classicOn = (defaults.object(forKey: Keys.classicOverlayEnabled) as? Bool) ?? true
            notchOn = (defaults.object(forKey: Keys.notchOverlayEnabled) as? Bool) ?? false
        }
        // 一次性迁移:把"菜单栏那份可见性"折进上面这两个开关,然后删掉旧 key。
        // 合并之前同一件事有两个真值——用户从菜单栏关掉某种悬浮歌词,只写了旧的 visible 那一
        // 份,设置页那个 Toggle 读的却是 {classic,notch}OverlayEnabled,于是设置页显示"开"、
        // 窗口实际是隐藏的;而且那个 Toggle 的 set 一旦被触发,就会把用户刚隐藏掉的窗口重新
        // 弄出来。取两者的逻辑与:旧的 visible 一侧是用户最后一次手动显示/隐藏的意图,只要它
        // 明确是 false 就以它为准,绝不把用户已经隐藏的窗口重新打开。
        //
        // 这里显式 defaults.set/removeObject 而不是指望属性的 didSet——didSet 在 init() 里给
        // 属性赋值时不会触发(跟本文件 showInDock 那处注释同一个 Swift 语义),不写就丢。
        if let legacyVisible = defaults.object(forKey: Keys.legacyClassicOverlayVisible) as? Bool {
            if !legacyVisible { classicOn = false }
            defaults.set(classicOn, forKey: Keys.classicOverlayEnabled)
            defaults.removeObject(forKey: Keys.legacyClassicOverlayVisible)
        }
        if let legacyVisible = defaults.object(forKey: Keys.legacyNotchOverlayVisible) as? Bool {
            if !legacyVisible { notchOn = false }
            defaults.set(notchOn, forKey: Keys.notchOverlayEnabled)
            defaults.removeObject(forKey: Keys.legacyNotchOverlayVisible)
        }
        classicOverlayEnabled = classicOn
        notchOverlayEnabled = notchOn
        notchCardStyle = defaults.string(forKey: Keys.notchCardStyle)
            .flatMap(NotchCardStyle.init(rawValue:)) ?? Self.defaultNotchCardStyle
        notchExpandedCardStyle = defaults.string(forKey: Keys.notchExpandedCardStyle)
            .flatMap(NotchCardStyle.init(rawValue:)) ?? Self.defaultNotchExpandedCardStyle
        notchGlassStyle = defaults.string(forKey: Keys.notchGlassStyle)
            .flatMap(LyricsGlassStyle.init(rawValue:)) ?? Self.defaultNotchGlassStyle
        notchGlassTuning = LyricsGlassTuning(stored: defaults.dictionary(forKey: Keys.notchGlassTuning) as? [String: Double])
        notchShowLyrics = (defaults.object(forKey: Keys.notchShowLyrics) as? Bool) ?? Self.defaultNotchShowLyrics
        notchLyricsInTopRow = (defaults.object(forKey: Keys.notchLyricsInTopRow) as? Bool) ?? Self.defaultNotchLyricsInTopRow
        motionCoverEnabled = (defaults.object(forKey: Keys.motionCoverEnabled) as? Bool) ?? Self.defaultMotionCoverEnabled
        spotifyCanvasEnabled = (defaults.object(forKey: Keys.spotifyCanvasEnabled) as? Bool) ?? Self.defaultSpotifyCanvasEnabled
        lyricsWindowBackgroundMode = defaults.string(forKey: Keys.lyricsWindowBackgroundMode)
            .flatMap(LyricsWindowBackgroundMode.init(rawValue:)) ?? .artwork
        lyricsWindowBackgroundColorHex = defaults.string(forKey: Keys.lyricsWindowBackgroundColorHex)
            ?? Self.defaultLyricsWindowBackgroundColorHex
        lyricsWindowBackgroundColorEndHex = defaults.string(forKey: Keys.lyricsWindowBackgroundColorEndHex)
            ?? Self.defaultLyricsWindowBackgroundColorEndHex
        lyricsWindowGradientDirection = defaults.string(forKey: Keys.lyricsWindowGradientDirection)
            .flatMap(LyricsWindowGradientDirection.init(rawValue:)) ?? .vertical
        lyricsWindowFontFamily = defaults.string(forKey: Keys.lyricsWindowFontFamily) ?? ""
        // 没存过时:卡拉 OK 开、加粗、跟随文字颜色、自动对齐。
        lyricsWindowLyricsKaraoke = (defaults.object(forKey: Keys.lyricsWindowLyricsKaraoke) as? Bool) ?? true
        lyricsWindowFontWeight = defaults.string(forKey: Keys.lyricsWindowFontWeight)
            .flatMap(OverlayFontWeight.init(rawValue:)) ?? .bold
        lyricsWindowKaraokeFill = defaults.string(forKey: Keys.lyricsWindowKaraokeFill)
            .flatMap(LyricsWindowKaraokeFill.init(rawValue:)) ?? .text
        let fullFillHex = defaults.string(forKey: Keys.lyricsWindowKaraokeFillColorHex)
            ?? Self.defaultLyricsWindowMiniKaraokeFillColorHex
        lyricsWindowKaraokeFillColorHex = fullFillHex
        lyricsWindowKaraokeFillColor = Color(hexWithAlpha: fullFillHex,
                                             fallback: Self.defaultLyricsWindowMiniKaraokeFillColorFallback)
        lyricsWindowLyricsAlignment = defaults.string(forKey: Keys.lyricsWindowLyricsAlignment)
            .flatMap(LyricsRestingAlignment.init(rawValue:)) ?? .automatic
        lyricsWindowControlScalePercent = Self.clamped(
            (defaults.object(forKey: Keys.lyricsWindowControlScalePercent) as? Double)
                ?? LyricsWindowControlScale.defaultPercent,
            to: LyricsWindowControlScale.percentRange)
        lyricsWindowTitleScalePercent = Self.clamped(
            (defaults.object(forKey: Keys.lyricsWindowTitleScalePercent) as? Double)
                ?? LyricsWindowTitleScale.defaultPercent,
            to: LyricsWindowTitleScale.percentRange)
        lyricsWindowFontScalePercent = LyricsWindowListTuning.Item.fontScale.clamped(
            (defaults.object(forKey: Keys.lyricsWindowFontScalePercent) as? Double) ?? LyricsWindowListTuning.Item.fontScale.defaultPercent)
        lyricsWindowRomanizationSizePercent = LyricsWindowListTuning.Item.romanizationSize.clamped(
            (defaults.object(forKey: Keys.lyricsWindowRomanizationSizePercent) as? Double) ?? LyricsWindowListTuning.Item.romanizationSize.defaultPercent)
        lyricsWindowTranslationSizePercent = LyricsWindowListTuning.Item.translationSize.clamped(
            (defaults.object(forKey: Keys.lyricsWindowTranslationSizePercent) as? Double) ?? LyricsWindowListTuning.Item.translationSize.defaultPercent)
        lyricsWindowLineSpacingPercent = LyricsWindowListTuning.Item.lineSpacing.clamped(
            (defaults.object(forKey: Keys.lyricsWindowLineSpacingPercent) as? Double) ?? LyricsWindowListTuning.Item.lineSpacing.defaultPercent)
        lyricsWindowRomanizationGapPercent = LyricsWindowListTuning.Item.romanizationGap.clamped(
            (defaults.object(forKey: Keys.lyricsWindowRomanizationGapPercent) as? Double) ?? LyricsWindowListTuning.Item.romanizationGap.defaultPercent)
        lyricsWindowTranslationGapPercent = LyricsWindowListTuning.Item.translationGap.clamped(
            (defaults.object(forKey: Keys.lyricsWindowTranslationGapPercent) as? Double) ?? LyricsWindowListTuning.Item.translationGap.defaultPercent)
        lyricsWindowUpcomingDimPercent = LyricsWindowListTuning.Item.upcomingDim.clamped(
            (defaults.object(forKey: Keys.lyricsWindowUpcomingDimPercent) as? Double) ?? LyricsWindowListTuning.Item.upcomingDim.defaultPercent)
        lyricsWindowPastDimPercent = LyricsWindowListTuning.Item.pastDim.clamped(
            (defaults.object(forKey: Keys.lyricsWindowPastDimPercent) as? Double) ?? LyricsWindowListTuning.Item.pastDim.defaultPercent)
        lyricsWindowBlurPercent = LyricsWindowListTuning.Item.blur.clamped(
            (defaults.object(forKey: Keys.lyricsWindowBlurPercent) as? Double) ?? LyricsWindowListTuning.Item.blur.defaultPercent)
        lyricsWindowRomanizationFontFamily = defaults.string(forKey: Keys.lyricsWindowRomanizationFontFamily) ?? ""
        lyricsWindowTranslationFontFamily = defaults.string(forKey: Keys.lyricsWindowTranslationFontFamily) ?? ""
        lyricsWindowRomanizationFontWeight = defaults.string(forKey: Keys.lyricsWindowRomanizationFontWeight) ?? ""
        lyricsWindowTranslationFontWeight = defaults.string(forKey: Keys.lyricsWindowTranslationFontWeight) ?? ""
        lyricsWindowRomanizationColorHex = defaults.string(forKey: Keys.lyricsWindowRomanizationColorHex) ?? ""
        lyricsWindowTranslationColorHex = defaults.string(forKey: Keys.lyricsWindowTranslationColorHex) ?? ""
        lyricsWindowHDRHighlight = (defaults.object(forKey: Keys.lyricsWindowHDRHighlight) as? Bool) ?? false
        // 没存过(全新安装 / 老用户升级)才落默认档。不能用 `integer(forKey:)` 直接取 ——
        // 它对"没存过"和"存了 0(一样都不显示)"返回同一个 0,后者是合法选择,会被悄悄改回默认。
        lyricsWindowMiniHeaderFields = (defaults.object(forKey: Keys.lyricsWindowMiniHeaderFields) as? Int)
            .map(LyricsWindowMiniHeaderFields.init(rawValue:)) ?? .default
        // 同上那条"没存过才落默认"的写法:`bool(forKey:)` 对没存过也返回 false,会让默认变成关。
        lyricsWindowMiniShowsTime = (defaults.object(forKey: Keys.lyricsWindowMiniShowsTime) as? Bool) ?? true
        // 这三项读盘夹回滑杆的范围(同悬浮歌词字号):手改过、导入的越界值会让读数跟实际生效的对不上。
        lyricsWindowMiniHeaderWidthPercent = Self.clamped(
            (defaults.object(forKey: Keys.lyricsWindowMiniHeaderWidthPercent) as? Double)
                ?? LyricsWindowMiniHeaderWidth.defaultPercent,
            to: LyricsWindowMiniHeaderWidth.percentRange)
        lyricsWindowMiniHeaderHeightPercent = Self.clamped(
            (defaults.object(forKey: Keys.lyricsWindowMiniHeaderHeightPercent) as? Double)
                ?? LyricsWindowMiniHeaderSize.defaultPercent,
            to: LyricsWindowMiniHeaderSize.percentRange)
        lyricsWindowMiniShowsCover =
            (defaults.object(forKey: Keys.lyricsWindowMiniShowsCover) as? Bool) ?? true
        // 默认 .wrap:换行是迷你窗一直以来的排法,升级上来的人排版不变。
        lyricsWindowMiniLineOverflow = defaults.string(forKey: Keys.lyricsWindowMiniLineOverflow)
            .flatMap(OverlayLineOverflow.init(rawValue:)) ?? .wrap
        // 默认 .twoLines(存盘值 compact):两行是迷你窗一直以来的样子,升级上来的人不变。
        lyricsWindowMiniLyricsLayout = defaults.string(forKey: Keys.lyricsWindowMiniLyricsLayout)
            .flatMap(LyricsWindowMiniLyricsLayout.init(rawValue:)) ?? .twoLines
        // 默认开:迷你的歌词本来就逐字填色,升级上来的人不变。
        lyricsWindowMiniLyricsKaraoke = (defaults.object(forKey: Keys.lyricsWindowMiniLyricsKaraoke) as? Bool) ?? true
        // 默认加粗、跟随文字颜色:迷你的歌词一直是这样画的,升级上来的人不变。
        lyricsWindowMiniFontWeight = defaults.string(forKey: Keys.lyricsWindowMiniFontWeight)
            .flatMap(OverlayFontWeight.init(rawValue:)) ?? .bold
        lyricsWindowMiniKaraokeFill = defaults.string(forKey: Keys.lyricsWindowMiniKaraokeFill)
            .flatMap(LyricsWindowKaraokeFill.init(rawValue:)) ?? .text
        let miniFillHex = defaults.string(forKey: Keys.lyricsWindowMiniKaraokeFillColorHex)
            ?? Self.defaultLyricsWindowMiniKaraokeFillColorHex
        lyricsWindowMiniKaraokeFillColorHex = miniFillHex
        lyricsWindowMiniKaraokeFillColor = Color(hexWithAlpha: miniFillHex,
                                                 fallback: Self.defaultLyricsWindowMiniKaraokeFillColorFallback)
        lyricsWindowMiniShowsControls =
            (defaults.object(forKey: Keys.lyricsWindowMiniShowsControls) as? Bool) ?? true
        lyricsWindowMiniShowsProgress =
            (defaults.object(forKey: Keys.lyricsWindowMiniShowsProgress) as? Bool) ?? true
        lyricsWindowMiniFadeOnHover = (defaults.object(forKey: Keys.lyricsWindowMiniFadeOnHover) as? Bool) ?? false
        lyricsWindowMiniFadeClickThrough =
            (defaults.object(forKey: Keys.lyricsWindowMiniFadeClickThrough) as? Bool) ?? false
        lyricsWindowMiniHideWhenNotPlaying =
            (defaults.object(forKey: Keys.lyricsWindowMiniHideWhenNotPlaying) as? Bool) ?? false
        lyricsWindowMiniHideInFullScreen =
            (defaults.object(forKey: Keys.lyricsWindowMiniHideInFullScreen) as? Bool) ?? false
        lyricsWindowMiniHideWhenNoLyrics =
            (defaults.object(forKey: Keys.lyricsWindowMiniHideWhenNoLyrics) as? Bool) ?? false
        lyricsWindowMiniHideDuringScreenCapture =
            (defaults.object(forKey: Keys.lyricsWindowMiniHideDuringScreenCapture) as? Bool) ?? false
        lyricsWindowMiniHideDuringAds =
            (defaults.object(forKey: Keys.lyricsWindowMiniHideDuringAds) as? Bool) ?? false
        lyricsWindowTextColorMode = defaults.string(forKey: Keys.lyricsWindowTextColorMode)
            .flatMap(LyricsWindowTextColorMode.init(rawValue:)) ?? .auto
        lyricsWindowTextColorHex = defaults.string(forKey: Keys.lyricsWindowTextColorHex)
            ?? Self.defaultLyricsWindowTextColorHex
        lyricsWindowMiniTextColorMode = defaults.string(forKey: Keys.lyricsWindowMiniTextColorMode)
            .flatMap(LyricsWindowTextColorMode.init(rawValue:)) ?? .auto
        lyricsWindowMiniTextColorHex = defaults.string(forKey: Keys.lyricsWindowMiniTextColorHex)
            ?? Self.defaultLyricsWindowTextColorHex
        lyricsWindowMiniBackgroundMode = defaults.string(forKey: Keys.lyricsWindowMiniBackgroundMode)
            .flatMap(LyricsWindowBackgroundMode.init(rawValue:)) ?? .artwork
        lyricsWindowMiniBackgroundColorHex = defaults.string(forKey: Keys.lyricsWindowMiniBackgroundColorHex)
            ?? Self.defaultLyricsWindowBackgroundColorHex
        lyricsWindowMiniBackgroundColorEndHex = defaults.string(forKey: Keys.lyricsWindowMiniBackgroundColorEndHex)
            ?? Self.defaultLyricsWindowBackgroundColorEndHex
        lyricsWindowMiniGradientDirection = defaults.string(forKey: Keys.lyricsWindowMiniGradientDirection)
            .flatMap(LyricsWindowGradientDirection.init(rawValue:)) ?? .vertical
        lyricsWindowMiniFontFamily = defaults.string(forKey: Keys.lyricsWindowMiniFontFamily) ?? ""
        lyricsWindowGlassIntensity = defaults.string(forKey: Keys.lyricsWindowGlassIntensity)
            .flatMap(OverlayGlassIntensity.init(rawValue:)) ?? .default
        lyricsWindowMiniGlassIntensity = defaults.string(forKey: Keys.lyricsWindowMiniGlassIntensity)
            .flatMap(OverlayGlassIntensity.init(rawValue:)) ?? .default
        lyricsWindowMiniFontSize = Self.clamped(
            (defaults.object(forKey: Keys.lyricsWindowMiniFontSize) as? Double) ?? Self.defaultLyricsWindowMiniFontSize,
            to: Self.lyricsWindowMiniFontSizeRange)
        let collapsesWhenPaused = (defaults.object(forKey: Keys.notchCollapsesWhenPaused) as? Bool)
            ?? Self.defaultNotchCollapsesWhenPaused
        notchCollapsesWhenPaused = collapsesWhenPaused
        hideDuringAds = (defaults.object(forKey: Keys.hideDuringAds) as? Bool) ?? false
        overlayShowsTitleWhenNoLyrics = (defaults.object(forKey: Keys.overlayShowsTitleWhenNoLyrics) as? Bool)
            ?? Self.defaultOverlayShowsTitleWhenNoLyrics
        // 「暂停时收起」原来连广告一起收:没存过这一颗时照它的值,开着它的人广告时照旧收起。写回去,之后各管各的。
        if let stored = defaults.object(forKey: Keys.notchCollapsesDuringAds) as? Bool {
            notchCollapsesDuringAds = stored
        } else {
            notchCollapsesDuringAds = collapsesWhenPaused
            defaults.set(collapsesWhenPaused, forKey: Keys.notchCollapsesDuringAds)
        }
        notchShowsEqualizer = (defaults.object(forKey: Keys.notchShowsEqualizer) as? Bool) ?? Self.defaultNotchShowsEqualizer
        notchEqualizerFollowsAudio = (defaults.object(forKey: Keys.notchEqualizerFollowsAudio) as? Bool)
            ?? Self.defaultNotchEqualizerFollowsAudio
        notchEqualizerEar = defaults.string(forKey: Keys.notchEqualizerEar)
            .flatMap(NotchEqualizerEar.init(rawValue:)) ?? Self.defaultNotchEqualizerEar
        notchExpandedShowsNextLine = (defaults.object(forKey: Keys.notchExpandedShowsNextLine) as? Bool)
            ?? Self.defaultNotchExpandedShowsNextLine
        notchExpandedShowsControls = (defaults.object(forKey: Keys.notchExpandedShowsControls) as? Bool)
            ?? Self.defaultNotchExpandedShowsControls
        notchExpandedLyricList = (defaults.object(forKey: Keys.notchExpandedLyricList) as? Bool)
            ?? Self.defaultNotchExpandedLyricList
        notchExpandedLyricListLines = NotchExpandedMetrics.clampedLyricListLineCount(
            (defaults.object(forKey: Keys.notchExpandedLyricListLines) as? Int) ?? Self.defaultNotchExpandedLyricListLines)
        notchExpandedShowsLyricsOffset = (defaults.object(forKey: Keys.notchExpandedShowsLyricsOffset) as? Bool)
            ?? Self.defaultNotchExpandedShowsLyricsOffset
        notchExpandedShowsArtwork = (defaults.object(forKey: Keys.notchExpandedShowsArtwork) as? Bool)
            ?? Self.defaultNotchExpandedShowsArtwork
        notchExpandedShowsTrackTitle = (defaults.object(forKey: Keys.notchExpandedShowsTrackTitle) as? Bool)
            ?? Self.defaultNotchExpandedShowsTrackTitle
        notchExpandedShowsArtist = (defaults.object(forKey: Keys.notchExpandedShowsArtist) as? Bool)
            ?? Self.defaultNotchExpandedShowsArtist
        notchExpandedShowsAlbum = (defaults.object(forKey: Keys.notchExpandedShowsAlbum) as? Bool)
            ?? Self.defaultNotchExpandedShowsAlbum
        notchExpandedShowsQuickActions = (defaults.object(forKey: Keys.notchExpandedShowsQuickActions) as? Bool)
            ?? Self.defaultNotchExpandedShowsQuickActions
        notchQuickSlots = NotchQuickSlots.fromStored(defaults.array(forKey: Keys.notchQuickActionSlots) as? [[String]],
                                                     legacy: defaults.stringArray(forKey: Keys.notchQuickActionsLegacy))
        notchLyricRowShowsArtwork = (defaults.object(forKey: Keys.notchLyricRowShowsArtwork) as? Bool)
            ?? Self.defaultNotchLyricRowShowsArtwork
        notchLyricRowArtworkPosition = defaults.string(forKey: Keys.notchLyricRowArtworkPosition)
            .flatMap(NotchLyricRowArtworkPosition.init(rawValue:)) ?? Self.defaultNotchLyricRowArtworkPosition
        notchLyricsAlignment = defaults.string(forKey: Keys.notchLyricsAlignment)
            .flatMap(LyricsRestingAlignment.init(rawValue:)) ?? Self.defaultNotchLyricsAlignment
        notchLyricsColor = NotchLyricsColor.resolved(stored: defaults.string(forKey: Keys.notchLyricsColor),
                                                     fallback: Self.defaultNotchLyricsColor)
        notchLyricsColorHex = defaults.string(forKey: Keys.notchLyricsColorHex) ?? Self.defaultNotchLyricsColorHex
        notchSecondaryLine = defaults.string(forKey: Keys.notchSecondaryLine)
            .flatMap(LyricSecondaryLine.init(rawValue:)) ?? Self.defaultNotchSecondaryLine
        notchSecondaryFallback = defaults.string(forKey: Keys.notchSecondaryFallback)
            .flatMap(LyricSecondaryFallback.init(rawValue:)) ?? Self.defaultNotchSecondaryFallback
        // 字体三件:没存过一律落到默认常量;粗细的 rawValue 被手改坏时同样走兜底,不让一个坏字符串
        // 把灵动岛歌词变成随机档(同 overlayFontWeight 那条)。
        notchFontFamilyName = defaults.string(forKey: Keys.notchFontFamilyName) ?? Self.defaultNotchFontFamilyName
        notchFontWeight = defaults.string(forKey: Keys.notchFontWeight)
            .flatMap(OverlayFontWeight.init(rawValue:)) ?? Self.defaultNotchFontWeight
        notchFontSize = (defaults.object(forKey: Keys.notchFontSize) as? Double) ?? Self.defaultNotchFontSize
        notchInlineHeader = (defaults.object(forKey: Keys.notchInlineHeader) as? Bool) ?? Self.defaultNotchInlineHeader
        notchArtworkInset = NotchEarInsets.clamped((defaults.object(forKey: Keys.notchArtworkInset) as? Double) ?? NotchEarInsets.initial)
        notchEqualizerInset = NotchEarInsets.clamped((defaults.object(forKey: Keys.notchEqualizerInset) as? Double) ?? NotchEarInsets.initial)
        notchCenteredControls = (defaults.object(forKey: Keys.notchCenteredControls) as? Bool) ?? Self.defaultNotchCenteredControls
        notchTopRowHeight = (defaults.object(forKey: Keys.notchTopRowHeight) as? Double) ?? Self.defaultNotchTopRowHeight
        notchHeight = (defaults.object(forKey: Keys.notchHeight) as? Double) ?? Self.defaultNotchHeight
        notchLyricRowHeight = (defaults.object(forKey: Keys.notchLyricRowHeight) as? Double) ?? Self.defaultNotchLyricRowHeight
        notchLeftEar = defaults.string(forKey: Keys.notchLeftEar)
            .flatMap(NotchEarModule.init(rawValue:)) ?? Self.defaultNotchLeftEar
        notchRightEar = defaults.string(forKey: Keys.notchRightEar)
            .flatMap(NotchEarModule.init(rawValue:)) ?? Self.defaultNotchRightEar
        notchEarLyricsAlignment = defaults.string(forKey: Keys.notchEarLyricsAlignment)
            .flatMap(NotchEarLyricsAlignment.init(rawValue:)) ?? Self.defaultNotchEarLyricsAlignment
        notchAllScreens = (defaults.object(forKey: Keys.notchAllScreens) as? Bool) ?? Self.defaultNotchAllScreens
        notchFollowsActiveScreen = (defaults.object(forKey: Keys.notchFollowsActiveScreen) as? Bool)
            ?? Self.defaultNotchFollowsActiveScreen
        notchScreenID = defaults.string(forKey: Keys.notchScreenID) ?? Self.defaultNotchScreenID
        fontFamilyName = defaults.string(forKey: Keys.fontFamilyName) ?? Self.defaultFontFamilyName
        // 手改过、旧版写下的越界值夹回滑杆的范围,不然窗口按它画、滑杆却顶在头上。
        let storedFontSize = (defaults.object(forKey: Keys.fontSize) as? Double) ?? Self.defaultFontSize
        fontSize = min(max(storedFontSize, Self.overlayFontSizeRange.lowerBound), Self.overlayFontSizeRange.upperBound)
        // 没存过(老用户 / 全新安装)一律落到 Self.defaultOverlayFontWeight。rawValue 被手改坏时也走这条兜底,
        // 不让一个坏字符串把悬浮歌词的字重变成随机档。
        overlayFontWeight = defaults.string(forKey: Keys.overlayFontWeight)
            .flatMap(OverlayFontWeight.init(rawValue:)) ?? Self.defaultOverlayFontWeight
        // 默认 488pt(从 640 改下来 —— 用户把自己在用的这一版悬浮歌词配置定为默认,
        // 他的宽度调整条停在 488)。 宽度**不在**「恢复默认」的范围里(跟锁定位置一起排除,
        // 见 OverlayStyleDefaults.restoreTextAndColors 的头注),所以这个数字只对新装 / 没存过
        // 这个键的配置生效。合法区间的唯一真源是 OverlayEditorStage.widthRange(300…1400)。
        let storedWidth = (defaults.object(forKey: Keys.overlayWidth) as? Double) ?? 488
        overlayWidth = min(max(storedWidth, OverlayEditorStage.widthRange.lowerBound), OverlayEditorStage.widthRange.upperBound)
        // 手改过、导入的越界值夹回滑杆的范围(同悬浮歌词宽度),不然窗口按它画、滑杆顶在头上。
        let notchRange = NotchWidthBounds.storageRange
        let storedNotchWidth = (defaults.object(forKey: Keys.notchContentWidth) as? Double) ?? Self.defaultNotchContentWidth
        notchContentWidth = min(max(storedNotchWidth, notchRange.lowerBound), notchRange.upperBound)
        // 没存过就落到 Self.defaultNotchExpandedContentWidth(前这里读的是稳态那个
        // 常量,两个键共用一份;拆开的理由见那两个常量上方的注释)。 无论如何**不读用户当前的
        // 稳态值**:那样老用户的展开宽会被钉在升级那一刻的稳态值上,以后调稳态就得再调一遍这个。
        let storedNotchExpanded = (defaults.object(forKey: Keys.notchExpandedContentWidth) as? Double) ?? Self.defaultNotchExpandedContentWidth
        notchExpandedContentWidth = min(max(storedNotchExpanded, notchRange.lowerBound), notchRange.upperBound)
        // 左右耳恒等宽,宽度只看 `notchContentWidth`。旧版存下的 np:notchEarWidthsLinked / np:notchLeftEarWidth /
        // np:notchRightEarWidth 不读也不删,见 05 章决策 171。
        notchCornerRadius = (defaults.object(forKey: Keys.notchCornerRadius) as? Double) ?? Self.defaultNotchCornerRadius
        notchExpandedCornerRadius = (defaults.object(forKey: Keys.notchExpandedCornerRadius) as? Double) ?? Self.defaultNotchExpandedCornerRadius
        foregroundColorHex = defaults.string(forKey: Keys.foregroundColorHex) ?? ColorTheme.defaultTheme.foregroundColorHex
        overlayTranslationColorHex = ColorTheme.translationHex(defaults.string(forKey: Keys.overlayTranslationColorHex))
        backgroundColorHex = defaults.string(forKey: Keys.backgroundColorHex) ?? ColorTheme.defaultTheme.backgroundColorHex
        followsCoverArt = (defaults.object(forKey: Keys.followsCoverArt) as? Bool) ?? Self.defaultFollowsCoverArt
        // 没存过时:全新安装取默认值;升级上来的老用户(存过未唱色 = 启动过)沿用当时的缺省 false,
        // 否则他们的未唱色会在升级后突然改成封面色。
        let storedUnsungFollows = defaults.object(forKey: Keys.karaokeUnsungFollowsCoverArt) as? Bool
        let unsungFollows = storedUnsungFollows
            ?? (defaults.string(forKey: Keys.karaokeUnsungColorHex) == nil ? Self.defaultKaraokeUnsungFollowsCoverArt : false)
        karaokeUnsungFollowsCoverArt = unsungFollows
        // 推出来的值当场落盘:判据看的是未唱色存没存过,之后哪一处写了未唱色,下次启动就推成另一个值。
        if storedUnsungFollows == nil { defaults.set(unsungFollows, forKey: Keys.karaokeUnsungFollowsCoverArt) }
        // 这里还不能读 foregroundColorHex 算真正的默认值——Swift 的类初始化规则是"所有
        // 存储属性都赋过值之前不能读 self 的任何属性",哪怕那个属性在**这同一个 init() 里**
        // 已经在上面赋过值了。真正的派生挪到 init() 末尾(那时所有属性都已就绪,`recomputeFonts()`
        // 等其它派生值也是在那里算的)——这里先存一下"到底存没存过",用一个占位值顶着。
        let storedKaraokeUnsungColorHex = defaults.string(forKey: Keys.karaokeUnsungColorHex)
        karaokeUnsungColorHex = storedKaraokeUnsungColorHex ?? "#FFFFFF59"
        if let json = defaults.string(forKey: Keys.customColorThemesJSON),
           let data = json.data(using: .utf8),
           let themes = try? JSONDecoder().decode([ColorTheme].self, from: data) {
            customColorThemes = themes
        } else {
            customColorThemes = []
        }
        customNotchPresets = NotchStylePreset.decodeList(defaults.string(forKey: Keys.customNotchPresetsJSON))
        if let json = defaults.string(forKey: Keys.browserPlatformPairsJSON),
           let data = json.data(using: .utf8),
           let pairs = try? JSONDecoder().decode([String: Set<String>].self, from: data) {
            browserPlatformPairs = pairs
        } else {
            browserPlatformPairs = [:]
        }
        if let json = defaults.string(forKey: Keys.manualBrowserFamiliesJSON),
           let data = json.data(using: .utf8),
           let families = try? JSONDecoder().decode([String: String].self, from: data) {
            manualBrowserFamilies = families
        } else {
            manualBrowserFamilies = [:]
        }
        if let json = defaults.string(forKey: Keys.browserJSVerifiedAtJSON),
           let data = json.data(using: .utf8),
           let map = try? JSONDecoder().decode([String: Date].self, from: data) {
            browserJSVerifiedAt = map
        } else {
            browserJSVerifiedAt = [:]
        }
        // didSet 对属性在自己 init() 里的这次赋值不会触发(Swift 语义:属性观察者不响应
        // "首次赋初值"这一步),不能赌它会连带把上面 7 个缓存值填对——显式调一次,幂等、
        // 无副作用。
        recomputeFonts()
        recomputeNotchFonts()
        foregroundColor = Color(hexWithAlpha: foregroundColorHex, fallback: .white)
        backgroundColor = Color(hexWithAlpha: backgroundColorHex, fallback: .clear)
        backgroundIsVisible = Self.backgroundVisible(hex: backgroundColorHex, glass: overlayBackgroundGlass)
        textStrokeColor = Color(hexWithAlpha: textStrokeColorHex, fallback: .black.opacity(0.65))
        lyricsWindowBackgroundColor = Color(hexWithAlpha: lyricsWindowBackgroundColorHex,
                                            fallback: Self.defaultLyricsWindowBackgroundColorFallback)
        lyricsWindowBackgroundColorEnd = Color(hexWithAlpha: lyricsWindowBackgroundColorEndHex,
                                               fallback: Self.defaultLyricsWindowBackgroundColorEndFallback)
        lyricsWindowMiniBackgroundColor = Color(hexWithAlpha: lyricsWindowMiniBackgroundColorHex,
                                                fallback: Self.defaultLyricsWindowBackgroundColorFallback)
        lyricsWindowMiniBackgroundColorEnd = Color(hexWithAlpha: lyricsWindowMiniBackgroundColorEndHex,
                                                   fallback: Self.defaultLyricsWindowBackgroundColorEndFallback)
        lyricsWindowTextColor = Color(hexWithAlpha: lyricsWindowTextColorHex,
                                      fallback: Self.defaultLyricsWindowTextColorFallback)
        lyricsWindowMiniTextColor = Color(hexWithAlpha: lyricsWindowMiniTextColorHex,
                                          fallback: Self.defaultLyricsWindowTextColorFallback)
        // 没存过这个键(全新装这个字段 / 老用户升级)才在这里补上真正的默认值——现在所有
        // 属性都已经赋过值,读 foregroundColorHex 是安全的(上面 storedKaraokeUnsungColorHex
        // 那条注释解释了为什么不能在加载阶段就读)。这一次赋值是 init() 里的第二次赋值,
        // didSet 会正常触发,顺带把下面这行要设的 karaokeUnsungColor 设好——但为了这里的
        // 意图一目了然,仍然显式再设一遍,不依赖 didSet 的副作用。
        // 文字色还是默认那一套时,未唱色取「默认」主题里的值,全新安装的样子才等于那一套主题;
        // 老用户改过文字色的,仍按他的文字色淡化。
        if storedKaraokeUnsungColorHex == nil {
            let defaultTheme = ColorTheme.defaultTheme
            karaokeUnsungColorHex = foregroundColorHex == defaultTheme.foregroundColorHex
                ? defaultTheme.karaokeUnsungColorHex
                : AppSettings.dimmedForegroundHex(foregroundColorHex)
        }
        karaokeUnsungColor = Color(hexWithAlpha: karaokeUnsungColorHex, fallback: .white.opacity(0.35))
        // 顺手把功能改名/删除之后遗留下来的死键清掉(名单和理由见
        // ConfigPortability.obsoleteDefaultsKeys)。放在最后:上面那些读取全部完成之后再动
        // UserDefaults,不会影响本次启动读到的任何值。
        if defaults === UserDefaults.standard { ConfigPortability.migrateRenamedDefaults() }
        if defaults === UserDefaults.standard { ConfigPortability.pruneObsoleteDefaults() }
        // 老版本启动过必然存过未唱色(那时 init 末尾那次赋值会落盘),拿它区分"升级"和"全新安装"。
        migrateLegacyBuiltInTheme(hadPriorLaunch: storedKaraokeUnsungColorHex != nil)
    }

    /// 一份不落盘的副本:照这份设置此刻的偏好起步(`InMemoryUserDefaults.copying`),之后写它只改内存。编辑台悬停预设时
    /// 预览读它(`NotchPresetHoverPreview`,05 章决策 192)。
    func previewCopy() -> AppSettings? {
        InMemoryUserDefaults.copying(defaults).map { AppSettings(defaults: $0) }
    }

    /// `body` 里对这份设置的改动只改内存、不落盘(`NotchLookTryout`)。`body` 只能同步改属性。
    func withoutSaving(_ body: () -> Void) {
        defaultsSlot.withoutSaving(body)
    }

    /// 内置主题换过一轮(04 章决策 34),旧的六套不再出现在列表里。升级后第一次启动时,如果当前配色
    /// 正好是旧的某一套,就用原名存进「我的配色主题」,用户换走之后还能换回来。只跑一次;全新安装不跑
    /// (新装的默认配色跟旧「黑字描边」四个字段相同,跑了会平白多出一套);当前配色已经是某套新预设或
    /// 某个自存主题、或已有同名自存主题时不存。存的是用户此刻看到的完整配色(含未唱色与跟随封面),
    /// 不是旧预设的四个字段。
    private func migrateLegacyBuiltInTheme(hadPriorLaunch: Bool) {
        guard !defaults.bool(forKey: Keys.legacyBuiltInThemesMigrated) else { return }
        defaults.set(true, forKey: Keys.legacyBuiltInThemesMigrated)
        guard hadPriorLaunch else { return }
        let legacy = ColorTheme.legacyBuiltInPresets.first {
            $0.matchesLegacyFields(
                foregroundHex: foregroundColorHex, backgroundHex: backgroundColorHex,
                strokeEnabled: textStrokeEnabled, strokeHex: textStrokeColorHex)
        }
        guard let legacy else { return }
        let current = ColorTheme.current(self)
        let known = ColorTheme.builtInPresets + customColorThemes
        guard !known.contains(where: { $0.hasSameColors(as: current) || $0.name == legacy.name }) else { return }
        customColorThemes.append(ColorTheme.current(self, name: legacy.name))
        // 显式落盘:这个方法从 init 里调,别依赖 didSet 在这里一定会触发。
        let json = (try? JSONEncoder().encode(customColorThemes)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        defaults.set(json, forKey: Keys.customColorThemesJSON)
    }

    // 把 lyricsOffsetStepMs(毫秒)格式成"0.2"/"0.05"/"1.0"这种干净的秒数文案——
    // %.2f 统一先出两位小数,再把没意义的尾随 0 收掉,但至少留一位小数(不退化成"1"这种
    // 看着像别的数字类型的裸整数)。设置面板的 Stepper 标题、菜单里的"提前/延后 X 秒"
    // 共用这一份格式化,两处数字风格保持一致。
    static func formattedSeconds(ms: Int) -> String {
        var text = String(format: "%.2f", Double(ms) / 1000)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text += "0" }
        return text
    }

    /// 「提前 / 延后」那两颗键的提示里的步长("0.2s"),单位写法跟它们旁边的读数一致。
    static func stepSeconds(ms: Int) -> String { formattedSeconds(ms: ms) + "s" }

    /// 带符号的秒数文案("+0.5" / "-0.2" / "0.0")。给"这个值是提前还是延后"这类双向
    /// 调整的地方用 —— formattedSeconds 只管把数字格式干净,正负号由调用方决定要不要带。
    static func signedSeconds(ms: Int) -> String {
        guard ms != 0 else { return formattedSeconds(ms: 0) }
        return (ms > 0 ? "+" : "-") + formattedSeconds(ms: abs(ms))
    }
}
