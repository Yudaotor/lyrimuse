import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

/// 面板翻面、摆窗口这类界面事件的 debug 级日志:不落盘,验证时边触发边 `log stream --level debug` 对,不靠截图(14 章决策 98)。
private let panelLogger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "menubar-panel")

/// 面板的**窄订阅代理**(性能审计,四个展示面里最后一个接上;完整机制见
/// OverlayPlayback 的注释):PlaybackCoordinator 32 个 @Published 面板实读约 16 个、
/// AppSettings 48 个只读 5 个,整对象订阅会让歌词窗口拖音量、设置页无关滑杆这类写入
/// 打醒整个面板 body。只转发实读字段,值类型一律 removeDuplicates。
///
/// sink 只用参数值,不回读源属性(@Published willSet 时机,回读是旧值)。
///
/// anchor 入订阅(同 NotchPlayback 的取舍:progressArea 要在 body 里按锚点存在性分
/// 播放/暂停两条分支,而锚点只在换歌/seek 时重建,低频);currentLyricsOffsetMs 仍由
/// 逐字填色的 TimelineView 闭包直读协调器。resolvedPlayerIcon/DisplayName 不是
/// @Published(计算属性),body 直读 shared 即可,不经代理。
/// 三个悬浮层开关和触控栏开关转发进来只为触发 body 重估 —— LyricsSurface.isEnabled /
/// PanelQuickTarget.isEnabled 自己读 AppSettings.shared 的存储值(body 重估发生在落库后,读到的是新值)。
@MainActor
private final class PanelPlayback: ObservableObject, PlayerCommandDimming {
    // ---- 来自 PlaybackCoordinator ----
    @Published private(set) var title = ""
    @Published private(set) var displayTitle = ""
    @Published private(set) var artist = ""
    @Published private(set) var displayArtist = ""
    @Published private(set) var displayAlbum = ""
    @Published private(set) var isPlayingNow = false
    /// 播放控制被拦下时的说明,没拦下是 nil(见 `PlaybackCoordinator.playbackControlsWithheldReason`)。
    @Published private(set) var controlsWithheldReason: String?
    /// 播放器自己标成不可用的指令,对应的键画灰(见 `PlaybackCoordinator.blockedCommands`)。进度条能不能拖也随它重算。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    /// 播放键图标用的乐观状态(点了当场翻,见 PlaybackCoordinator.userTogglePlayPause)。isPlayingNow 要等
    /// 0.5~1 秒回读才翻,容易被当成没点上而连点,媒体层假暂停那几秒还会闪成 ▶。
    @Published private(set) var isPlayingSmoothed = false
    /// 单行展示面取这一行,见 CompactLyricLead。面板那一格也是**定高单行**,跟灵动岛/
    /// 菜单栏文字同一处境,所以一起走这套。
    @Published private(set) var compactLine: SyncedLyricLine?
    /// 歌词那一行此刻该换成署名时的那份(唱完最后一句之后),见 `LyricsSyncEngine.SurfaceLyrics.isCredit`。
    @Published private(set) var lineCredit: LyricsCredit?
    @Published private(set) var hasLyricsContent = false
    @Published private(set) var isCurrentTrackInstrumental = false
    @Published private(set) var currentTrackHasNoLyrics = false
    @Published private(set) var currentTrackUsesTranscript = false
    @Published private(set) var isAligningTranscript = false
    @Published private(set) var engineNetworkDown = false
    @Published private(set) var engineNotRunning = false
    @Published private(set) var isCurrentTrackAdBreak = false
    /// 电台口白 / 台卡:这一刻在放的不是歌。语义与 isCurrentTrackAdBreak 平行。
    @Published private(set) var isRadioTalkBreak = false
    @Published private(set) var radioStationName: String?
    @Published private(set) var currentLineFillSettled = true
    /// 歌词时间轴总偏移:逐字图层行拿它当时间基准指纹,调了偏移当场按新基准重装(见 layerKaraokeLine)。
    @Published private(set) var lyricsOffsetMs = 0
    @Published private(set) var artworkImage: NSImage?
    /// 系统那张封面的**高清替代**(`PlaybackCoordinator.highResArtworkImage`),系统给的
    /// 实在太小/不像封面时才有值。
    ///
    /// 消费方必须写 `highResArtworkImage ?? artworkImage` —— 这是那个属性声明处就写明的
    /// 口径(灵动岛、歌词窗口、悬浮歌词三处都照它写)。漏订阅 `highResArtworkImage`、只订阅
    /// `artworkImage` 的消费面会显示系统原图而不是缓存里的专辑封面——系统经 MediaSession
    /// 给的封面有时是一帧偏离正方形长宽比的 MV 画面(超过 `deviceArtworkMaxAspectSkew`
    /// 的 0.15,引擎侧那道守卫因此没把它当封面收下),两者显示的会不一样。
    ///
    /// 面板**画的不是它本尊**,是它的预缩小图 `highResArtworkThumbnail`:
    /// 这张是懒解码的原图档(1400~3000px),面板 44pt 那格首帧直接画它 = 主线程整张解码再缩,
    /// 离线量过 ~30ms,而面板每次打开都是全新建树、每次都重付,是"点图标之后有个小延迟
    /// 才弹出"的一部分。缩好的小图由 PlaybackCoordinator 在图到货时后台烘一次。
    /// 这里仍然订阅本尊只是为了跟 thumbnail 同进退时不出现"图有、缩略没有"的半拍。
    @Published private(set) var highResArtworkImage: NSImage?
    @Published private(set) var highResArtworkThumbnail: NSImage?
    /// 面板该显示的那张 —— 别在视图里各写一遍 `?? `,漏一处就又是一个显示原图的消费面。
    /// 优先级:预缩小的高清图 → 高清原图(理论上不该走到,thumbnail 跟原图同一趟产出,
    /// 只有缩图失败才会) → 系统那张。
    var displayArtworkImage: NSImage? { highResArtworkThumbnail ?? highResArtworkImage ?? artworkImage }
    @Published private(set) var anchor: ProgressAnchor?
    @Published private(set) var pausedPositionMs: Int?
    /// 逐字图层行的停表判据:暂停通知先到、锚点已冻住而 isPlayingNow 还没翻时也算停着(同灵动岛 NotchPlayback)。
    var lyricsClockRunning: Bool { isPlayingNow && !(anchor?.isFrozen ?? false) }
    var playbackRate: Double { anchor?.rate ?? 1 }
    @Published private(set) var currentDurationMs: Int?
    @Published private(set) var trackLyricsOffsetMs = 0
    // ---- 来自 AppSettings(只挑面板实读的五项) ----
    @Published private(set) var classicOverlayEnabled = false
    @Published private(set) var notchOverlayEnabled = false
    @Published private(set) var showLyricsInMenuBar = false
    @Published private(set) var showLyricsInTouchBar = false
    @Published private(set) var showLiveActivity = false
    @Published private(set) var lyricsOffsetStepMs = 200
    // ---- 来自 TouchBarAvailability ----
    /// 这台 Mac 此刻有没有触控栏。第二排那一格「触控栏歌词」只在有的时候出现,模拟器开 / 关时面板开着也跟着变。
    @Published private(set) var touchBarPresent = false
    /// 「实时活动」那一格画不画(`LiveActivityController.isOffered`)。
    @Published private(set) var liveActivityOffered = false
    // ---- 网格布局和几种可添加的格子 ----
    /// 钮块网格放哪些格子、多大(面板底部「编辑」改的就是它)。
    @Published private(set) var panelLayout = MenuBarPanelLayout.default
    /// 走带那一排两侧的喜欢、随机、循环,口径同歌词窗口那几颗键:nil = 当前播放器没有这回事。
    @Published private(set) var isFavorited: Bool?
    @Published private(set) var playbackMode: MusicPlaybackController.MusicPlaybackMode?
    @Published private(set) var playbackModeOptions: MusicPlaybackController.PlaybackModeOptions = []
    /// 「显示译文」「显示读音」两格:悬浮歌词、歌词窗口有一处开着就算开(同右键菜单「快速开关」)。
    @Published private(set) var showsTranslation = false
    @Published private(set) var showsRomanization = false
    @Published private(set) var lockPosition = false
    @Published private(set) var notchSecondaryLine = LyricSecondaryLine.off
    /// 歌词窗口开着、置顶着 / 在全屏里(`LyricsWindowRemote`)。
    @Published private(set) var lyricsWindowPinned = false
    @Published private(set) var lyricsWindowFullScreen = false
    private var subs: [AnyCancellable] = []

    init() {
        let p = PlaybackCoordinator.shared
        let s = AppSettings.shared
        subs = [
            p.$title.removeDuplicates().sink { [weak self] in self?.title = $0 },
            p.$displayTitle.removeDuplicates().sink { [weak self] in self?.displayTitle = $0 },
            p.$artist.removeDuplicates().sink { [weak self] in self?.artist = $0 },
            // 两份都要:`artist` 给「有没有曲目」那道判断用(它问的是载荷里有没有东西),
            // `displayArtist` 只画在卡片上。判据见 `PlayerArtistFix.displayArtist`。
            p.$displayArtist.removeDuplicates().sink { [weak self] in self?.displayArtist = $0 },
            p.$displayAlbum.removeDuplicates().sink { [weak self] in self?.displayAlbum = $0 },
            p.$isPlayingNow.removeDuplicates().sink { [weak self] in self?.isPlayingNow = $0 },
            p.$playbackControlsWithheldReason.removeDuplicates().sink { [weak self] in self?.controlsWithheldReason = $0 },
            p.$blockedCommands.removeDuplicates().sink { [weak self] in self?.blockedCommands = $0 },
            // 面板只读 compactLine、不读 currentLine:两者每句各变一次、不同步,订后者等于每句多重绘一次整个面板。
            p.$isPlayingSmoothed.removeDuplicates().sink { [weak self] in self?.isPlayingSmoothed = $0 },
            // 面板里那一行歌词跟状态栏项是同一个展示面(菜单栏),吃同一颗「卡拉OK效果」
            // (`menuBarLyricsKaraoke`,是它唯一的闸):关着时把行
            // 压成整行(`SyncedLyricLine.lineLevel`),`lyricContent` 的判定链自然落到 `.plain`。
            // 状态栏项自己在 `MenuBarStatusItem.karaokeFillPath` 里判这颗开关,不经这里。
            Publishers.CombineLatest(p.$menuBarLyrics.map(\.isCredit), p.$currentLyricsCredit)
                .map { $0 ? $1 : nil }
                .removeDuplicates()
                .sink { [weak self] in self?.lineCredit = $0 },
            Publishers.CombineLatest(p.$menuBarLyrics.map(\.compactLine), s.$menuBarLyricsKaraoke)
                .map { line, karaoke in karaoke ? line : line?.lineLevel }
                .removeDuplicates()
                .sink { [weak self] in self?.compactLine = $0 },
            p.$hasLyricsContent.removeDuplicates().sink { [weak self] in self?.hasLyricsContent = $0 },
            p.$isCurrentTrackInstrumental.removeDuplicates().sink { [weak self] in self?.isCurrentTrackInstrumental = $0 },
            p.$currentTrackHasNoLyrics.removeDuplicates().sink { [weak self] in self?.currentTrackHasNoLyrics = $0 },
            p.$currentTrackUsesTranscript.removeDuplicates().sink { [weak self] in self?.currentTrackUsesTranscript = $0 },
            p.$isAligningTranscript.removeDuplicates().sink { [weak self] in self?.isAligningTranscript = $0 },
            p.$engineNetworkDown.removeDuplicates().sink { [weak self] in self?.engineNetworkDown = $0 },
            p.$engineNotRunning.removeDuplicates().sink { [weak self] in self?.engineNotRunning = $0 },
            p.$isCurrentTrackAdBreak.removeDuplicates().sink { [weak self] in self?.isCurrentTrackAdBreak = $0 },
            p.$isRadioTalkBreak.removeDuplicates().sink { [weak self] in self?.isRadioTalkBreak = $0 },
            p.$radioStationName.removeDuplicates().sink { [weak self] in self?.radioStationName = $0 },
            p.$currentLineFillSettled.removeDuplicates().sink { [weak self] in self?.currentLineFillSettled = $0 },
            p.$currentLyricsOffsetMs.removeDuplicates().sink { [weak self] in self?.lyricsOffsetMs = $0 },
            p.$artworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.artworkImage = $0 },
            // 这条订阅不能省:高清替代是**换歌后异步下载**的,只改
            // 读取处不加订阅的话,面板会一直停在系统原图上、等到下一次别的 @Published
            // 变化顺带刷新才换过来。按指针去重跟上面那条同款(每次到货都是新实例)。
            p.$highResArtworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.highResArtworkImage = $0 },
            p.$highResArtworkThumbnail.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.highResArtworkThumbnail = $0 },
            p.$anchor.sink { [weak self] in self?.anchor = $0 },
            p.$pausedPositionMs.removeDuplicates().sink { [weak self] in self?.pausedPositionMs = $0 },
            p.$currentDurationMs.removeDuplicates().sink { [weak self] in self?.currentDurationMs = $0 },
            p.$trackLyricsOffsetMs.removeDuplicates().sink { [weak self] in self?.trackLyricsOffsetMs = $0 },
            s.$classicOverlayEnabled.removeDuplicates().sink { [weak self] in self?.classicOverlayEnabled = $0 },
            s.$notchOverlayEnabled.removeDuplicates().sink { [weak self] in self?.notchOverlayEnabled = $0 },
            s.$showLyricsInMenuBar.removeDuplicates().sink { [weak self] in self?.showLyricsInMenuBar = $0 },
            s.$showLyricsInTouchBar.removeDuplicates().sink { [weak self] in self?.showLyricsInTouchBar = $0 },
            s.$showLiveActivity.removeDuplicates().sink { [weak self] in self?.showLiveActivity = $0 },
            LiveActivityController.shared.$isOffered.removeDuplicates()
                .sink { [weak self] in self?.liveActivityOffered = $0 },
            s.$lyricsOffsetStepMs.removeDuplicates().sink { [weak self] in self?.lyricsOffsetStepMs = $0 },
            TouchBarAvailability.shared.$isPresent.removeDuplicates()
                .sink { [weak self] in self?.touchBarPresent = $0 },
            s.$menuBarPanelLayout.removeDuplicates().sink { [weak self] in self?.panelLayout = $0 },
            p.$isFavorited.removeDuplicates().sink { [weak self] in self?.isFavorited = $0 },
            p.$playbackMode.removeDuplicates().sink { [weak self] in self?.playbackMode = $0 },
            p.$playbackModeOptions.removeDuplicates().sink { [weak self] in self?.playbackModeOptions = $0 },
            Publishers.CombineLatest(s.$overlayShowTranslation, s.$showTranslation).map { $0 || $1 }
                .removeDuplicates().sink { [weak self] in self?.showsTranslation = $0 },
            Publishers.CombineLatest(s.$overlayShowRomanization, s.$showRomanization).map { $0 || $1 }
                .removeDuplicates().sink { [weak self] in self?.showsRomanization = $0 },
            s.$lockPosition.removeDuplicates().sink { [weak self] in self?.lockPosition = $0 },
            s.$notchSecondaryLine.removeDuplicates().sink { [weak self] in self?.notchSecondaryLine = $0 },
            LyricsWindowRemote.shared.$isPinned.removeDuplicates().sink { [weak self] in self?.lyricsWindowPinned = $0 },
            LyricsWindowRemote.shared.$isFullScreen.removeDuplicates().sink { [weak self] in self?.lyricsWindowFullScreen = $0 },
        ]
    }
}

// 菜单栏左键面板(「控制中心风」):
// 一张全宽「正在播放」卡 + 2×2 大圆钮块(开关/入口,带状态副文字) + 一条细底栏。
// 右键是那棵完整 NSMenu(MenuBarStatusMenu)——所有低频功能的家,
// 面板只承载高频:看一眼在放什么、切歌/拖进度、开关两种歌词悬浮层、进歌词管理。
//
// 窗口是自建的**不激活 App 的面板**(`MenuBarPanelWindow`,同 Spotlight / 控制中心那一类),不是 NSPopover:
// 弹出就是 key window,控件按「当前窗口」的样子画,不用先点一下才亮;又不激活 App —— 激活会把用户正在用的
// App 顶到后台、把开着的歌词窗口 / 设置窗口一起带到前面,在别人的全屏空间里还可能被拉回桌面空间。
// NSPopover 的窗口是系统现建的,「不激活也能成为 key」这一位必须在建窗时就带上,事后补不上(见 06 章决策 40)。
// 代价是 transient(点外面收起)、锚定位置、跟着内容变高这三件 NSPopover 白给的事要自己做,见下面各段。
@MainActor
final class MenuBarPanelController {
    private var panel: MenuBarPanelWindow?
    /// 编辑时贴在主面板旁边的「可添加」面板,和它的宿主视图(按宿主的理想尺寸摆窗口)。
    private var gallery: MenuBarPanelWindow?
    private var galleryHost: NSView?
    /// 面板挂在谁下面:状态栏按钮,或「菜单栏正中」那一扇的内容视图。内容变高时按它重新定位(顶边不动、往下长)。
    private weak var anchorView: NSView?
    /// 不挂视图、挂在一块屏幕矩形下面(灵动岛上的键,`toggle(below:onClose:)`):每次摆位现取锚点和那块屏的可用区,
    /// 取不到(灵动岛那扇窗已经拆了)就不挪。跟 `anchorView` 只会有一个,开面板时另一个清掉。
    private var anchorRect: (() -> (rect: NSRect, visible: NSRect)?)?
    /// 这次打开的人要知道面板收了(灵动岛放开撑着的展开卡)。收起时调一次就清掉。
    private var onClose: (() -> Void)?
    /// 主面板的宿主视图:锚点窗口挪到位时按它的理想尺寸重摆。
    private weak var panelHost: NSView?
    /// 这次打开时摆过一回锚点还没上屏的位置(`MenuBarPanelPlacement.anchorIsPlaced`):收起之前锚点窗口每挪一下都重摆。
    /// 系统摆新状态栏项是先放到左端再挪过去,只认第一次到位会停在半路。
    private var followsAnchorWindow = false
    private var anchorMoveObservers: [NSObjectProtocol] = []
    /// 「点到别的 App 上」的收起路径:全局监视器只收得到**别的 App** 的事件。
    private var outsideClickMonitor: Any?
    /// 「点到本 App 别的窗口上」的收起路径(相当于 NSPopover .transient 管的那一半)。
    private var localClickMonitor: Any?
    /// 切 Space 也要收 —— 面板会出现在每个 Space 上(见 MenuBarPanelWindow 的 collectionBehavior),
    /// 不收的话切走之后它还挂在那儿。挂在 NSWorkspace 的通知中心,拆的时候也要从那边拆。
    private var spaceChangeObserver: NSObjectProtocol?
    /// 别的 App 被激活(Cmd-Tab、空闲卡上点「打开 X」把播放器带到前台)也收起。
    private var appActivationObserver: NSObjectProtocol?
    /// 面板开/关 —— 状态栏那行滚动歌词要跟着反白,跟 NSMenu 的 delegate 回调同一件事。
    var onVisibilityChange: ((Bool) -> Void)?

    /// 深链 `invisible=1` 认的场景名(`DeepLinkRouter.invisibleScenes`)。
    static let invisibleScene = "menubar-panel"
    /// 这次开着的面板是隐身开的:压在墙纸后面(`WindowActivation.hideOwned`),不当 key,点到外面、切 App、切桌面空间都不收,
    /// 状态栏这一格不反白。收法:再发一次同一条深链、`debug/restore`,或用户自己点图标(收掉隐身那扇、照常打开)。见 14 章决策 262。
    private(set) var isInvisible = false

    /// 这一下是隐身深链发起的(`menubar-panel?invisible=1` 那一小段)。
    private var invisibleRequest: Bool { WindowActivation.isInvisible(scene: Self.invisibleScene) }

    /// 隐身深链碰上用户自己开着、看得见的面板:原样不动,不把用户正看着的收走。
    var yieldsToShownPanel: Bool { panel != nil && !isInvisible && invisibleRequest }

    /// 开着时再要一次:返回 true = 这一下到此为止(收起了,或让着用户开着的那扇)。隐身那扇被不隐身的请求(用户点图标、
    /// 不带 invisible 的深链)收起后返回 false、接着照常打开:用户看不见它,这一下是要开。没开着时返回 false。
    private func closeForToggle() -> Bool {
        guard panel != nil else { return false }
        if yieldsToShownPanel { return true }
        let wasInvisible = isInvisible
        close()
        return !wasInvisible || invisibleRequest
    }

    /// `quick`:打开就翻到那一格的快捷设置(lyrimuse://menubar-panel?quick=…),nil = 正常的钮块网格。
    /// `editing`:打开就进编辑布局(lyrimuse://menubar-panel?quick=edit)。
    func toggle(relativeTo anchor: NSView, quick: PanelQuickTarget? = nil, editing: Bool = false) {
        if closeForToggle() { return }
        anchorView = anchor
        anchorRect = nil
        open(quick: quick, editing: editing, anchorWindow: anchor.window)
    }

    /// 挂在 `anchor` 给的屏幕矩形下面开 / 关(灵动岛上那颗「打开菜单栏面板」),不碰状态栏按钮:图标被系统挤掉、看不见时也打得开。
    /// 开着时再调是收起,同 `toggle(relativeTo:)`。`onClose` 在这次打开的面板收起时调一次。见 05 章决策 167。
    func toggle(below anchor: @escaping () -> (rect: NSRect, visible: NSRect)?, onClose: @escaping () -> Void) {
        if closeForToggle() { return }
        anchorView = nil
        anchorRect = anchor
        self.onClose = onClose
        open(quick: nil, editing: false, anchorWindow: nil)
    }

    /// 锚点的内容变了(灵动岛卡片换了高度):按新锚点重摆,尺寸照内容。
    func reposition() {
        guard let host = panelHost else { return }
        place(size: host.fittingSize)
    }

    private func open(quick: PanelQuickTarget?, editing: Bool, anchorWindow: NSWindow?) {
        isInvisible = invisibleRequest
        OpenWindowsObserver.expect("menubar-panel")
        let window = MenuBarPanelWindow()
        window.appearance = MenuBarPanelDebugState.nsAppearance
        window.onCancel = { [weak self] in self?.close() }
        window.onKeyDown = { [weak window] event in
            guard let window else { return false }
            return PanelPlaybackKeys.handle(event, in: window)
        }
        PanelEditBridge.shared.mainWindow = window
        PanelEditBridge.shared.setGalleryVisible = { [weak self] on in self?.setGalleryVisible(on) }
        let content = MenuBarPanelRoot(
            content: MenuBarPanelView(close: { [weak self] in self?.close() }, initialQuickTarget: quick,
                                      initialEditing: editing))
        let host = FirstMouseHostingView(rootView: content)
        // 只要固有尺寸(下面 fittingSize 要用),不要 min / max:那两项会往窗口上加尺寸约束,跟 place 摆的 frame 打架。
        host.sizingOptions = [.intrinsicContentSize]
        host.onFittingSizeChange = { [weak self] size in self?.place(size: size) }
        // 先登记再装内容:内容第一次布局就会报尺寸(onFittingSizeChange),那时 panel 还是 nil 的话这次摆位会被跳过。
        panel = window
        panelHost = host
        observeAnchorWindow(anchorWindow)
        window.setContent(host)
        place(size: host.fittingSize)
        // 隐身开的不装:用户照常在别处点、切 App,装了就当场收掉。
        if !isInvisible { installDismissWatchers(for: window) }
        // 面板开着时预取简介:歌名、歌手名、专辑名只在有简介时可点,得提前知道。与 close 里的 release 成对。
        EditorialNotesStore.shared.retain()
        onVisibilityChange?(true)
        // 上屏前压下,不在原层级闪一下。
        if isInvisible { WindowActivation.hideOwned(window) }
        window.orderFrontRegardless()
        // 深链带 background=1 时不当 key:不激活的面板当了 key 照样接走键盘输入,用户在别的 App 里打的字会落进面板。
        if !WindowActivation.isBackground { window.makeKey() }
    }

    /// 面板开着、而且挂在 `view` 下面。
    func isAnchored(to view: NSView?) -> Bool {
        panel != nil && view != nil && anchorView === view
    }

    /// `debug/state` 用:面板挂在视图下面(`view`)还是屏幕矩形下面(`rect`)、锚点矩形、面板窗口的 frame。收着时 nil。
    var debugAnchor: [String: Any]? {
        guard let panel else { return nil }
        let rect = anchorScreenRect
        return ["kind": anchorRect != nil ? "rect" : "view", "invisible": isInvisible, "windowNumber": panel.windowNumber,
                "anchorRect": rect.map { [$0.minX, $0.minY, $0.width, $0.height] as Any } ?? NSNull(),
                "frame": [panel.frame.minX, panel.frame.minY, panel.frame.width, panel.frame.height]]
    }

    func close() {
        guard let window = panel else { return }
        MenuBarPanelDebugState.quickTarget = nil
        MenuBarPanelDebugState.editing = false
        // 收面板只是把窗口撤下屏,内容视图的 onDisappear 不一定当场来。
        WhatsNewCenter.shared.bannerGate.gone()
        teardownDismissWatchers()
        observeAnchorWindow(nil)
        setGalleryVisible(false)
        EditorialNotesStore.shared.release()
        // 收起即整树释放:下次 toggle 本来就是全新建(onAppear 快照语义还依赖这一点)。
        panel = nil
        anchorRect = nil
        isInvisible = false
        let closed = onClose
        onClose = nil
        window.orderOut(nil)
        WindowActivation.releaseOwned(window)
        onVisibilityChange?(false)
        closed?()
    }

    /// 顶边贴着锚点下沿、水平居中在锚点下面,钳进锚点所在屏的可用区,比可用区高时截短(`MenuBarPanelPlacement`)。
    /// 内容变高时只往下长。锚点还没摆上屏时先摆在主屏菜单栏下沿正中,锚点窗口挪到位再重摆(06 章决策 109)。
    /// 挂在屏幕矩形下面时同一套摆法,屏和可用区由给锚点的那一方定。
    private func place(size: CGSize) {
        guard let window = panel, size.width > 0, size.height > 0 else { return }
        if let anchorRect {
            guard let fixed = anchorRect() else { return }
            Self.apply(MenuBarPanelPlacement.frame(fitting: size, anchor: fixed.rect, visible: fixed.visible), to: window)
            placeGallery()
            return
        }
        guard let anchor = anchorView, let anchorWindow = anchor.window else { return }
        var buttonRect = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var visible = (anchorWindow.screen ?? NSScreen.main)?.visibleFrame ?? buttonRect
        if !MenuBarPanelPlacement.anchorIsPlaced(anchorWindow.frame, screens: NSScreen.screens.map(\.frame)),
           let screen = NSScreen.main ?? NSScreen.screens.first {
            followsAnchorWindow = true
            visible = screen.visibleFrame
            buttonRect = MenuBarPanelPlacement.fallbackAnchor(screen: screen.frame, visible: visible)
        }
        let frame = MenuBarPanelPlacement.frame(fitting: size, anchor: buttonRect, visible: visible)
        if window.frame != frame {
            panelLogger.debug("panel placed: \(Int(frame.width), privacy: .public)x\(Int(frame.height), privacy: .public)")
        }
        Self.apply(frame, to: window)
        placeGallery()
    }

    /// 改面板窗口的 frame,窗口尺寸只由这里定。内容视图(玻璃底)在 `setFrame` 之前先设成新尺寸、之后再对齐一次,两处都别删:
    /// 不先设,`setFrame` 里同步走的那次布局会由约束按玻璃底的旧尺寸再改一次窗口,往上推出可用区;不后对齐,高度差算两遍
    ///(06 章决策 52)。见 06 章决策 102。
    private static func apply(_ frame: NSRect, to window: NSWindow) {
        if let content = window.contentView, content.frame.size != frame.size {
            content.frame = NSRect(origin: .zero, size: frame.size)
        }
        if window.frame != frame { window.setFrame(frame, display: true) }
        if let content = window.contentView, content.frame.size != frame.size {
            content.frame = NSRect(origin: .zero, size: frame.size)
        }
    }

    /// 换一扇要盯的锚点窗口(nil = 不盯)。只在 `followsAnchorWindow` 时重摆:锚点一开始就在屏上时面板照旧不跟着图标挪。
    private func observeAnchorWindow(_ anchorWindow: NSWindow?) {
        anchorMoveObservers.forEach(NotificationCenter.default.removeObserver)
        anchorMoveObservers = []
        followsAnchorWindow = false
        guard let anchorWindow else { return }
        let names = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification]
        anchorMoveObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: anchorWindow, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.followsAnchorWindow, let host = self.panelHost else { return }
                    self.place(size: host.fittingSize)
                }
            }
        }
    }

    /// 进编辑时在主面板左边开一块「可添加」面板(同款玻璃窗,不当 key,键盘仍归主面板),出编辑、收面板时收掉。
    /// 见 06 章决策 89。
    private func setGalleryVisible(_ on: Bool) {
        guard on else {
            gallery?.orderOut(nil)
            if let gallery { WindowActivation.releaseOwned(gallery) }
            gallery = nil
            galleryHost = nil
            PanelEditBridge.shared.galleryWindow = nil
            return
        }
        guard gallery == nil, panel != nil else { return }
        let window = MenuBarPanelWindow(becomesKey: false)
        window.appearance = MenuBarPanelDebugState.nsAppearance
        let host = FirstMouseHostingView(rootView: MenuBarPanelRoot(
            content: MenuBarPanelView(close: { [weak self] in self?.close() }, gallery: true)))
        host.sizingOptions = [.intrinsicContentSize]
        host.onFittingSizeChange = { [weak self] _ in self?.placeGallery() }
        gallery = window
        galleryHost = host
        PanelEditBridge.shared.galleryWindow = window
        window.setContent(host)
        placeGallery()
        if isInvisible { WindowActivation.hideOwned(window) }
        window.orderFrontRegardless()
    }

    /// 贴着主面板左边、顶边对齐,中间隔 8;左边放不下就放右边。比屏幕可用区高时截短(内容贴顶)。
    private func placeGallery() {
        guard let window = gallery, let host = galleryHost, let main = panel else { return }
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let visible = (main.screen ?? NSScreen.main)?.visibleFrame ?? main.frame
        let gap: CGFloat = 8
        let width = size.width.rounded(.up)
        var x = main.frame.minX - gap - width
        if x < visible.minX + gap { x = main.frame.maxX + gap }
        let height = min(size.height.rounded(.up), visible.height - gap * 2)
        let y = max(main.frame.maxY - height, visible.minY + gap)
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        Self.apply(frame, to: window)
    }

    /// 锚点在屏幕上的矩形。
    private var anchorScreenRect: NSRect? {
        if let anchorRect { return anchorRect()?.rect }
        guard let anchor = anchorView, let anchorWindow = anchor.window else { return nil }
        return anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    }

    private func installDismissWatchers(for window: MenuBarPanelWindow) {
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                // 点状态栏按钮那一下也会先到这里(macOS 26 上状态栏的点击先当作别的进程的事件发出来),
                // 在这里收的话按钮的 toggle 紧接着又把面板打开。开关交给 toggle。
                guard let self, self.anchorScreenRect?.contains(location) != true else { return }
                self.closeFromWatcher()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self, weak window] event in
            guard let self, let window else { return event }
            let target = event.window
            // 面板自己、编辑时旁边那块「可添加」、面板里下拉菜单的菜单窗口(level ≥ popUpMenu)都不算「点到外面」。
            if target === window { return event }
            if let target, target === self.gallery { return event }
            if let level = target?.level, level >= .popUpMenu { return event }
            // 锚点也不算:它的点击走 toggle,在这里先收的话 toggle 紧接着又把面板打开。按点击位置认。
            if self.anchorScreenRect?.contains(NSEvent.mouseLocation) == true { return event }
            self.closeFromWatcher()
            return event
        }
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.closeFromWatcher() }
        }
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self, weak window] note in
            // 进程号在后台读:读它要同步等系统服务回话(05 章决策 238)。读回来时面板已经关掉重开过,就不收新的那扇。
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                let isSelf = await Task.detached(priority: .userInitiated) { app?.processIdentifier == getpid() }.value
                guard !isSelf, let self, let window, self.panel === window else { return }
                self.closeFromWatcher()
            }
        }
    }

    /// 上面几种「点到外面 / 切走了」的收起。`debug/panel-pin` 开着时不收(验证脚本拖动前得先提前台)。
    private func closeFromWatcher() {
        guard !MenuBarPanelDebugState.pinned else { return }
        close()
    }

    private func teardownDismissWatchers() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        localClickMonitor = nil
        if let spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceChangeObserver)
        }
        spaceChangeObserver = nil
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
        appActivationObserver = nil
    }
}

/// 面板窗口:不激活 App 也能成为 key 的无边框面板,底是一整块液态玻璃(macOS 26 起;更早是系统 popover 材质)+ 圆角 + 窗口阴影。
///
/// `.nonactivatingPanel` 必须在建窗时传进 styleMask(事后插入不生效)。无边框窗口默认不能成为 key,
/// 所以 canBecomeKey 要显式放开。collectionBehavior 的两位是「别的 App 全屏时也打得开」:
/// `.fullScreenAuxiliary` 给进别人全屏 Space 的许可,`.canJoinAllSpaces` 让它落在当前 Space 上,缺一不可。
private final class MenuBarPanelWindow: NSPanel {
    static let cornerRadius: CGFloat = 24
    /// Esc 收起。
    var onCancel: (() -> Void)?
    /// 按键先过一遍它(`PanelPlaybackKeys`);返回 true = 吃掉,不再往下发。
    var onKeyDown: ((NSEvent) -> Bool)?

    /// 能不能当 key。「可添加」那块不当:键盘(Esc、回车「完成」)留在主面板上。
    private let becomesKey: Bool

    init(becomesKey: Bool = true) {
        self.becomesKey = becomesKey
        super.init(contentRect: NSRect(x: 0, y: 0, width: 336, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        // 别设 isFloatingPanel:它会把 level 改回 .floating,压不过别的 App 的浮动窗口。
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { becomesKey }

    /// 玻璃底一直按激活外观画。「可添加」那块不当 key(键盘留在主面板),不覆写的话它的玻璃是失焦那一档(平的浅灰、没有
    /// 投影),跟旁边的主面板一比像没获得焦点。玻璃只认这两个私有方法给的激活外观,公开的 isKeyWindow、controlActiveState
    /// 都改不动;同 `_cornerMask` 只是覆盖一个返回值,系统不再调它时退回失焦外观,不会出错。见 06 章决策 89。
    @objc(_hasActiveAppearance) func activeAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func activeAppearanceIgnoringKeyFocus() -> Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    /// 在分发前截:不截的话空格会先落到有焦点的按钮上。落在「声音」格上的滚动由它调音量(`PanelVolumeScrollAnchor.route`)。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        if event.type == .scrollWheel, PanelVolumeScrollAnchor.route(event, in: self) { return }
        // 失去 key 之后的第一下:网格滚动区里的视图不认 `acceptsFirstMouse`,交给系统的话那一下只用来当回 key、按不到东西也拖不动。
        if event.type == .leftMouseDown, canBecomeKey, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    /// 窗口阴影的形状。无边框窗口的阴影 AppKit 只认两处给的圆角:内容视图是带 `maskImage` 的 `NSVisualEffectView`
    /// (旧系统那档),或者窗口自己的 `_cornerMask`(私有方法,Chromium / Electron 的无边框圆角窗口同样靠它)。玻璃底
    /// 两样都没有,不给的话阴影是方的,下面两个圆角外各露出一块方角深色。只是覆盖一个返回图片的方法:系统不再调它时
    /// 退回方形阴影,不会出错。见 06 章决策 47。
    @objc(_cornerMask) func shadowCornerMask() -> NSImage {
        Self.roundedMask(radius: Self.cornerRadius)
    }

    /// 底 + 圆角,内容铺满。macOS 26 起是 `NSGlassEffectView` 常规那一档,圆角和边上的亮边由它自己画;窗口本来就透明,
    /// 玻璃折射的是背后的桌面。更早的系统是 popover 材质 + 圆角遮罩。见 06 章决策 47。
    func setContent(_ content: NSView) {
        if let glass = menuBarPanelGlassBackdrop(content: content, cornerRadius: Self.cornerRadius) {
            contentView = glass
            return
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)
        contentView = effect
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// 面板内容的外壳:按理想尺寸排(窗口多大由宿主视图报给控制器,见 FirstMouseHostingView),比屏幕可用区还高时照窗口的高度排
/// (`PanelHeightFit`);旧系统的材质底再描一圈发丝边,
/// macOS 26 起的玻璃底自带亮边,不描。
///
/// 内容贴着窗口顶边摆:内容跟窗口一时对不上高度时,宿主视图默认把它上下居中,翻面那一下整块先往上 / 往下挪半个高度差、
/// 窗口改完尺寸再弹回来,看着就是整个面板抖一下。贴顶之后多出 / 少掉的只在底部。`minHeight: 0` 不能省:不写的话这层
/// frame 不会比内容矮,照样被撑高、照样居中。见 06 章决策 45。
private struct MenuBarPanelRoot<Content: View>: View {
    let content: Content

    var body: some View {
        PanelHeightFit { content }
            .fixedSize(horizontal: true, vertical: false)
            .overlay {
                if #unavailable(macOS 26.0) {
                    RoundedRectangle(cornerRadius: MenuBarPanelWindow.cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}

/// 让面板里的 SwiftUI 控件也「第一下就算数」。面板平时就是 key window,这一层兜的是它失去 key 之后
/// (比如点开过别的窗口又点回来):NSHostingView 默认 `acceptsFirstMouse` 为 false,那一下会只用来把窗口变回 key。
///
/// 它也负责报尺寸:内容的理想尺寸(`fittingSize`)跟自己现在的尺寸对不上时,当场交给控制器摆窗口。翻出快捷设置、行内
/// 多出一行这类变化之后它一定会走一次 `layout()`。别换回 GeometryReader + PreferenceKey:内容长得比窗口高时那条回调
/// 不来,窗口停在旧高度、下面截掉(06 章决策 44)。也别推到下一拍再改窗口:中间那一帧窗口和内容对不上,面板抖一下;
/// 当场改完窗口会再走一次 layout,那时尺寸已经对上、直接返回(06 章决策 45)。
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onFittingSizeChange: ((CGSize) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 正在报尺寸(摆窗口)时同步进来的那次布局不再报,免得在一轮布局里反复改窗口。
    private var reportingFittingSize = false

    override func layout() {
        super.layout()
        guard !reportingFittingSize else { return }
        // 跟摆位同一个整点取整口径再比,不看窗口此刻在哪块屏:按窗口的缩放比取整的话,窗口换到缩放比不同的屏上,
        // 同一份内容算出来的尺寸就变了、又要摆一次。
        let fitting = fittingSize
        guard MenuBarPanelPlacement.needsReport(fitting: fitting, current: bounds.size) else { return }
        reportingFittingSize = true
        onFittingSizeChange?(fitting)
        reportingFittingSize = false
    }
}

/// 面板平时那一页的按键:空格播放 / 暂停,← → 上一首 / 下一首,↑ ↓ 歌词提前 / 延后一档(同卡片上的「+」「−」,
/// 步长同设置;按住空格、← → 不连发)。带 ⌘ ⌥ ⌃ ⇧ 的、有文字输入框在接键盘时、不在平时那一页时都不管。音量不放在 ↑ ↓ 上:系统音量键本来就有,
/// 面板里调得动音量的播放器又只有几家。见 06 章决策 91。
@MainActor
enum PanelPlaybackKeys {
    private static let space: UInt16 = 49
    private static let left: UInt16 = 123
    private static let right: UInt16 = 124
    private static let down: UInt16 = 125
    private static let up: UInt16 = 126

    /// 卡片中间那颗键和空格共用:没有曲目时接着放上次那首(只能打开的播放器退回打开),有曲目时播放 / 暂停。
    static func playPauseOrResume(idleNoTrack: Bool) {
        if idleNoTrack {
            IdlePlaybackActions.resume(player: IdlePlaybackActions.player)
        } else {
            // 乐观回声版:歌词窗封面缩放/图标点击即动(见 userTogglePlayPause)。
            MenuBarStatusItem.withMusicPermission { PlaybackCoordinator.shared.userTogglePlayPause() }
        }
    }

    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard PanelEditBridge.shared.playbackKeysEnabled, !(window.firstResponder is NSText),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        // 按住不放的自动重复:空格、← → 只认按下那一下(按住空格会来回切播放 / 暂停、按住 → 会连跳几首),吃掉不往下发;
        // ↑ ↓ 照常连着调。
        if event.isARepeat, [space, left, right].contains(event.keyCode) { return true }
        switch event.keyCode {
        case space:
            let c = PlaybackCoordinator.shared
            playPauseOrResume(idleNoTrack: c.title.isEmpty && c.artist.isEmpty && !c.isCurrentTrackAdBreak)
        case left:
            MenuBarStatusItem.withMusicPermission { MusicPlaybackController.previousTrack() }
        case right:
            MenuBarStatusItem.withMusicPermission { MusicPlaybackController.nextTrack() }
        case up:
            _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: AppSettings.shared.lyricsOffsetStepMs)
        case down:
            _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: -AppSettings.shared.lyricsOffsetStepMs)
        default:
            return false
        }
        return true
    }
}

// MARK: - 「自动化权限未开启」横条

/// 正在放的这家播放器自动化权限被拒或作废时面板顶上那一条,数据和点下去做什么跟右键菜单那一行同一份(`AutomationAlertMonitor`)。
/// 权限开了自己消失,不给 ✕。名字长的语言折成两行。见 06 章决策 147。
private struct AutomationAlertBanner: View {
    let player: PlaybackPlayer
    let open: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    /// 浅色底上系统橙的对比不到 2:1,字读着费劲,压深到 5:1。
    private var actionColor: Color { colorScheme == .dark ? .orange : Color(red: 0.57, green: 0.27, blue: 0) }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .accessibilityHidden(true)
                Text(String(format: L10n.t("%@ 的自动化权限未开启"), player.displayName))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("前往开启"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(actionColor)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.16)))
        .help(L10n.t("未授权时，播放进度可能不准确，歌词上的播放控制也无法使用"))
    }
}

// MARK: - 「已更新」横条

/// 升级后第一次打开面板时顶部那一条(`WhatsNewCenter.bannerVersion`):点它开「本次更新」卡片,点 ✕ 收起。
/// 摆满两秒、或者点过,才记下这一版出过了、下次打开面板不再出(`BannerSeenGate`)。
private struct WhatsNewBanner: View {
    let version: String
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) { label }
                .buttonStyle(.plain)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(L10n.t("关闭"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.14)))
        .onAppear { WhatsNewCenter.shared.bannerGate.appeared() }
        .onDisappear { WhatsNewCenter.shared.bannerGate.gone() }
    }

    private var label: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            // 德语两句合起来放不下一行:一起缩字,别截掉版本号、别折行。
            Text(String(format: L10n.t("已更新到 %@"), version))
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text(L10n.t("看看新功能"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 「点个 star」横条

/// 用够一阵子之后面板顶部那一行(`StarPromptCenter.showsInPanel`),尺寸同 `WhatsNewBanner`:点它开 GitHub 仓库页,点 ✕ 收起,
/// 两样都永久不再出。各语言的两句合起来要一行放得下,不缩字号(selftest whats-new 组按真实字宽量)。见 14 章决策 368。
struct StarPromptBanner: View {
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) { label }
                .buttonStyle(.plain)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(L10n.t("关闭"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.14)))
    }

    private var label: some View {
        HStack(spacing: 8) {
            GitHubStarSymbol(size: 12, weight: .semibold)
            Text(L10n.t("喜欢 Lyrimuse？点个 star"))
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(L10n.t("去 GitHub"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 「改用这种语言」横条

/// 升级后多了这个人系统语言的界面、他又手动选过别的界面语言时,面板顶部那一条(`WhatsNewCenter.languageOffer`):
/// 整条用那种语言写;「切换」改界面语言,✕ 收起,两样都不再出。见 14 章决策 180。
struct LanguageOfferBanner: View {
    let pack: String
    let handled: (_ switchTo: Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(L10n.t("Lyrimuse 现已支持简体中文", language: pack))
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { handled(true) } label: {
                Text(L10n.t("切换", language: pack))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            Button { handled(false) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(L10n.t("关闭", language: pack))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.14)))
        .environment(\.locale, Locale(identifier: UILanguage.localeIdentifier(for: pack)))
    }
}

// MARK: - 面板本体

private struct MenuBarPanelView: View {
    // 跟 MenuBarStatusMenu 文件头同一条不变量:**渲染路径只读 AppSettings/
    // PlaybackCoordinator,绝不碰两个悬浮窗控制器的 .shared**(碰了就把用户关掉的
    // 悬浮窗凭空建出来)。动作闭包里可以碰 —— 那是用户主动要求。
    // 不整对象订阅 PlaybackCoordinator/AppSettings —— 见 PanelPlayback 的注释。
    @StateObject private var playback = PanelPlayback()
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared
    let close: () -> Void
    // 长按 / 右键某个能翻面的格子之后,面板下半部分换成它自己的快捷设置;
    // nil = 正常的钮块网格。见 MenuBarPanelQuickSettings.swift。
    @State private var quickTarget: PanelQuickTarget?
    /// 点了歌名 / 歌手名 / 专辑名之后,面板下半部分换成那一类简介(`PanelEditorialPage`);nil = 没翻到简介。
    @State private var editorialKind: EditorialCard.Kind?
    @ObservedObject private var editorial = EditorialNotesStore.shared
    /// 正在放的这家自动化权限没开(见 AutomationAlertBanner):开着面板时开了权限,那一条当场消失。
    @ObservedObject private var automationAlert = AutomationAlertMonitor.shared
    /// 面板顶部「已更新到 X」(见 WhatsNewBanner):开面板那一刻取一次,这次开着期间一直在,✕ 收起。
    @State private var whatsNewVersion = WhatsNewCenter.shared.bannerVersion
    /// 面板顶部「改用这种语言」(见 LanguageOfferBanner):开面板那一刻取一次。
    @State private var languageOffer = WhatsNewCenter.shared.languageOffer
    /// 面板顶部「点个 star」(见 StarPromptBanner):开面板那一刻定一次,「已更新」「改用这种语言」有一条在就不出。
    @State private var showsStarPrompt = StarPromptCenter.shared.showsInPanel

    /// 在编辑格子布局(底栏最右那颗进、「完成」出):钮块网格和底栏换成编辑版,见 `editingSection`。
    @State private var editing: Bool
    /// 编辑时正拖着的格子(网格里的,或从「可添加」拖出来的)、它多大、指针位置(页面坐标)、按下点离格子左上角多远。
    @State private var draggingTile: MenuBarPanelLayout.Tile?
    @State private var dragSize = MenuBarPanelLayout.Size.small
    @State private var dragPointer: CGPoint = .zero
    @State private var dragGrab: CGSize = .zero
    /// 拖动开始那一刻的布局,和按指针此刻对准的坑位挤好的样子(编辑页照它画,松手写进设置;nil = 拖到网格外面,不加)。
    @State private var dragBase: MenuBarPanelLayout?
    @State private var dragPreview: MenuBarPanelLayout?
    @State private var dragCell: [Int] = []
    /// 正在拖右下角拉手换尺寸的那一格,和开始拉那一刻的布局(拉大时挤开的格子,缩回去会回原位)。
    @State private var resizingTile: MenuBarPanelLayout.Tile?
    @State private var resizeBase: MenuBarPanelLayout?
    /// 开始拉那一刻存着的布局:此刻用不了的格子按它放回原位,拉大压到它、缩回去它还在。
    @State private var resizeStored: MenuBarPanelLayout?
    /// 这一次按下不在任何拉手上(网格那一层的换尺寸手势这次不管)。
    @State private var resizeMissed = false
    /// 编辑时正左右拖着的底栏那一项,和拖了多远。
    @State private var footerDragItem: MenuBarPanelLayout.FooterItem?
    @State private var footerDragOffset: CGFloat = 0

    /// 这一份是编辑时旁边那块「可添加」面板(只画 `galleryBody`)。
    let gallery: Bool
    /// 主面板编辑页左上角在窗口里的位置(把左边拖过来的屏幕坐标换成页面坐标用)。
    @State private var editOrigin: CGPoint = .zero
    /// 编辑页那块滚动区露出多高、滚到哪。指针和 `dragPointer` 都是页面坐标,算坑位前经它换成网格坐标。
    @State private var editScroll = PanelGridScroll()

    init(close: @escaping () -> Void, initialQuickTarget: PanelQuickTarget? = nil, initialEditing: Bool = false,
         gallery: Bool = false) {
        self.close = close
        self.gallery = gallery
        _quickTarget = State(initialValue: initialQuickTarget)
        let editing = initialEditing && initialQuickTarget == nil
        _editing = State(initialValue: editing)
        guard !gallery else { return }
        MenuBarPanelDebugState.quickTarget = initialQuickTarget?.deepLinkValue
        MenuBarPanelDebugState.editing = editing
    }
    /// 停播卡「打开」键上那枚播放器图标(见 idleActionButton)。按播放器取一次,不在 body 里现查。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 封面小图按像素预先重采样要知道显示倍率(见 coverView)。
    @Environment(\.displayScale) private var displayScale
    /// Discord「正在听」的连接情况,开窗那一刻取一次快照,理由同 lastfmStatus(见 discordFooterItem)。
    @State private var discordStatus: DestinationStatus?
    /// ListenBrainz 的连接情况,开窗那一刻取一次快照,理由同 lastfmStatus(见 listenBrainzFooterItem)。
    @State private var listenBrainzStatus: DestinationStatus?
    /// Last.fm 连接情况,开窗那一刻取一次快照(见 lastfmFooterItem)。
    @State private var lastfmStatus: DestinationStatus?
    /// 有没有查到还没装的新版本,开窗那一刻取一次快照(同 lastfmStatus 的理由:面板是短命
    /// 视图,不为一个几天才变一次的值常驻订阅;见 versionFooterItem)。
    @State private var pendingUpdate: SparkleUpdaterManager.AvailableUpdate?

    @ViewBuilder var body: some View {
        if gallery { galleryBody } else { mainBody }
    }

    private var mainBody: some View {
        VStack(spacing: 9) {
            topNotice
            // 正在播放卡平时是网格里的一格(`MenuBarPanelLayout.Tile.nowPlaying`,见 06 章决策 87);翻到简介或快捷设置时
            // 网格整块换掉,卡片单独留在上面 —— 它是这张面板的身份,连它一起换掉就像换了一扇窗(网格里移除了卡片就不摆)。
            if let card = shownEditorialCard {
                standaloneNowPlayingCard
                PanelEditorialPage(card: card, back: { editorialKind = nil })
            } else if let quickTarget {
                standaloneNowPlayingCard
                PanelQuickSettings(
                    target: quickTarget,
                    action: quickAction(for: quickTarget),
                    back: { setQuickTarget(nil) },
                    close: close)
            } else if editing {
                editingSection
            } else {
                if hasVisibleTiles { scrollingKnobGrid }
                footer
            }
        }
        .padding(10)
        // 旧系统的材质底上垫一层淡光,同设置页:材质上玻璃折射不到东西,没有它卡片边界看不出来。玻璃底透得到桌面,不垫。
        .background {
            if #unavailable(macOS 26.0) { LastfmGlassGlow() }
        }
        .frame(width: 336)
        // 换歌时简介先撤掉:翻着的简介页退回钮块网格,新歌的简介到了也不自己翻出来。
        .onChange(of: shownEditorialCard == nil) { _, missing in
            if missing { editorialKind = nil }
        }
        // 快捷设置正翻在「触控栏歌词」那一格上时触控栏没了(模拟器关掉):那一格已经不在了,退回钮块网格。
        .onChange(of: playback.touchBarPresent) { _, present in
            if !present, quickTarget == .touchBar { setQuickTarget(nil) }
        }
        .onChange(of: editing) { _, on in PanelEditBridge.shared.setGalleryVisible?(on) }
        .onChange(of: playbackKeysOn) { _, on in PanelEditBridge.shared.playbackKeysEnabled = on }
        // 只在弹出这一刻取一次 —— 面板每次打开都是新建的一份视图,所以"每次开窗刷新一次"
        // 已经够了,不用为它常驻订阅 ConfigStore/LastfmConnectController/状态文件观察器
        // 三个东西(这张面板的渲染路径一直刻意只依赖 AppSettings/PlaybackCoordinator)。
        //
        // 代价说清楚:面板**开着的时候**在设置里连上/断开 Last.fm,这一项不会当场跟着变,
        // 收起再开就对了。而 destinationStatus 的判定本身跟设置页共用同一个函数,不会出现
        // 两处口径不一致。
        .onAppear {
            // 走带两侧的喜欢、随机、循环平时只在换歌、歌词窗口出现这几个时机回读(见 PlaybackCoordinator.isFavorited);
            // 开面板也读一次,用户在播放器里自己改过的才对得上。
            PlaybackCoordinator.shared.refreshExtendedControls()
            // 权限那一条同右键菜单:先按缓存摆,顺手查一次,结果变了当场跟着变。
            AutomationAlertMonitor.shared.refresh()
            pendingUpdate = SparkleUpdaterManager.shared.availableUpdate
            PanelEditBridge.shared.playbackKeysEnabled = playbackKeysOn
            // 深链 quick=edit 打开就在编辑:等控制器把主面板摆好再开旁边那块。
            if editing { DispatchQueue.main.async { PanelEditBridge.shared.setGalleryVisible?(true) } }
            lastfmStatus = destinationStatus(
                for: .lastfm,
                config: .shared,
                lastfmConnect: .shared,
                // 取观察器此刻发布的值、不订阅:这张面板活不过一次开合,读一次当下的状态正好。不直接读
                // LastfmMirrorStatus.current:主线程上不 stat 状态文件(14 章决策 194)。
                mirrorInfo: LastfmMirrorStatusWatcher.shared.info,
                lastfmBacklog: LastfmMirrorStatusWatcher.shared.scrobbleBacklog, lastfmScrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble)
            discordStatus = destinationStatus(for: .discord, config: .shared, lastfmConnect: .shared, mirrorInfo: nil)
            listenBrainzStatus = destinationStatus(for: .listenBrainz, config: .shared, lastfmConnect: .shared, mirrorInfo: nil,
                                                   lbInfo: ListenBrainzSubmitStatusWatcher.shared.info,
                                                   lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog,
                                                   lbSubmitting: FeatureSettingsStore.shared.listenBrainzSubmit)
        }
    }

    /// 顶上那一条。几条都该出时按 `MenuBarPanelNotice` 的顺序只摆一条,前面的没了后面的当场补上。
    @ViewBuilder private var topNotice: some View {
        let notice = MenuBarPanelNotice.shown { notice in
            switch notice {
            case .automation: automationAlert.alert != nil
            case .languageOffer: languageOffer != nil
            case .whatsNew: whatsNewVersion != nil
            case .starPrompt: showsStarPrompt
            }
        }
        if notice == .automation, let alert = automationAlert.alert {
            AutomationAlertBanner(player: alert.player) {
                close()
                AutomationAlertMonitor.shared.resolve()
            }
        } else if notice == .languageOffer, let pack = languageOffer {
            LanguageOfferBanner(pack: pack) { switchTo in
                WhatsNewCenter.shared.languageOfferHandled(switchTo: switchTo)
                languageOffer = nil
            }
        } else if notice == .whatsNew, let version = whatsNewVersion {
            WhatsNewBanner(version: version, open: {
                WhatsNewCenter.shared.bannerGate.handled()
                close()
                AppActions.shared.openWhatsNew?()
            }, dismiss: {
                WhatsNewCenter.shared.bannerGate.handled()
                whatsNewVersion = nil
            })
        } else if notice == .starPrompt {
            StarPromptBanner(open: {
                close()
                StarPromptCenter.shared.openRepository()
            }, dismiss: {
                StarPromptCenter.shared.dismiss()
                showsStarPrompt = false
            })
        }
    }

    /// 空格、方向键这一刻管不管用:只在平时那一页(编辑布局、快捷设置、简介页里有滑杆和拖动,不抢它们的键)。
    private var playbackKeysOn: Bool {
        !editing && quickTarget == nil && editorialKind == nil
    }

    private var shownEditorialCard: EditorialCard? {
        editorialKind.flatMap { editorial.card($0) }
    }

    /// 点歌名 / 歌手名 / 专辑名:翻到那一类简介;再点同一类 = 翻回去。
    private func toggleEditorial(_ kind: EditorialCard.Kind) {
        editorialKind = editorialKind == kind ? nil : kind
        if editorialKind != nil { setQuickTarget(nil) }
    }

    /// 歌名那一行能不能点开歌曲简介:这一行摆的确实是这首的歌名 —— 广告时是「广告中」,电台口白时是台名。
    private var titleOpensSongNotes: Bool {
        editorial.song != nil && !playback.isCurrentTrackAdBreak && !playback.isRadioTalkBreak
    }

    /// 展开 / 收起快捷设置。
    ///
    /// **不包 withAnimation**。withAnimation 开的是一个**事务**,这一帧里所有可动画的
    /// 变化都会被它接管 —— 包括「正在播放」卡里那行歌词(跑马灯的横向偏移、逐字填色的
    /// 渐变)。包了的话,收起快捷设置时整行歌词会跟着跳一下:歌词行本来跟这次展开/收起
    /// 毫无关系,却被顺带补间了一次。
    ///
    /// 而这个动画本来也没什么用:面板高度是窗口尺寸,由控制器按内容报的尺寸摆(见
    /// FirstMouseHostingView),SwiftUI 这一层补间不到它。等于是白担了副作用。
    private func setQuickTarget(_ target: PanelQuickTarget?) {
        quickTarget = target
        MenuBarPanelDebugState.quickTarget = target?.deepLinkValue
        panelLogger.debug("panel quick target: \(target?.deepLinkValue ?? "grid", privacy: .public)")
    }

    /// 某一格的主动作。快捷设置头部那颗控件跟格子本身调的必须是**同一条闭包**(三个形态和触控栏
    /// 那里是总开关,歌词窗口那里是「打开」),两处各写一遍必然走岔 —— 尤其菜单栏歌词那条"先收面板"
    /// 的绕路和歌词窗口这条"先收面板再开窗"的顺序。
    private func quickAction(for target: PanelQuickTarget) -> () -> Void {
        switch target {
        case .surface(let surface): return toggleAction(for: surface)
        case .lyricsWindow: return openLyricsWindowAction
        case .touchBar: return toggleTouchBarAction
        case .lyricsManager: return openLyricsManagerAction
        case .translation: return { LyrimuseActionRunner.perform(.toggleTranslationHotkey) }
        case .romanization: return { LyrimuseActionRunner.perform(.toggleRomanizationHotkey) }
        case .lockPosition: return { LyrimuseActionRunner.perform(.toggleLockPosition) }
        // 先收面板:没开着时要把歌词窗口开成迷你,开窗会把它带到前台(同歌词窗口那一格)。
        case .miniWindow:
            return {
                close()
                LyrimuseActionRunner.perform(.toggleLyricsWindowMiniHotkey)
            }
        // 这两格正面是一下一下的动作,背面头部没有开关。
        case .overlayFont, .lyricsOffset, .volume: return {}
        }
    }

    /// 「今日收听」那一格:先收面板,把设置窗翻到当前数据源那个账号页的「统计」那一段。
    private var openLastfmStatsAction: () -> Void {
        {
            close()
            if ListeningStatsHub.shared.currentService == .listenBrainz {
                UserDefaults.standard.set(SettingsSearchCatalog.listenBrainzSectionDefault, forKey: SettingsSearchCatalog.listenBrainzSectionKey)
                AppActions.shared.requestSettings(.account(.listenBrainz))
            } else {
                UserDefaults.standard.set(SettingsSearchCatalog.lastfmSectionDefault, forKey: SettingsSearchCatalog.lastfmSectionKey)
                AppActions.shared.requestSettings(.account(.lastfm))
            }
            AppActions.shared.openSettings?()
        }
    }

    /// 「歌词管理」那一格:先收面板再开窗,理由同 `openLyricsWindowAction`。
    private var openLyricsManagerAction: () -> Void {
        {
            close()
            AppActions.shared.openLyricsManager?()
        }
    }

    /// 「歌词窗口」那一格:先收面板再开窗。收面板不只是顺手 —— `openLyricsWindow` 会
    /// `NSApp.activate` 把那扇窗带到前台(见 NotchEditorStage 里那条注释),面板是一扇
    /// `.transient` 的 popover,本来也会被这一下顶掉,显式收干净比让它自己被撞掉可控。
    private var openLyricsWindowAction: () -> Void {
        {
            close()
            AppActions.shared.openLyricsWindow?()
        }
    }

    /// 「触控栏歌词」那一格:翻总开关,跟设置页那张开关卡、右键菜单「快速开关」那一项是同一个值。控制器订阅着它,
    /// 打开那一下当场展开触控栏(`TouchBarLyricsController.start`)。不收面板:效果在触控栏上,跟面板锚着的状态栏项无关。
    private var toggleTouchBarAction: () -> Void {
        { AppSettings.shared.showLyricsInTouchBar.toggle() }
    }

    /// 某个形态"开 / 关"这一下该做什么。抽成一份是因为格子和快捷设置头部那个开关必须是
    /// **同一种**行为 —— 尤其菜单栏歌词那条"先收面板"的绕路,两处各写一遍必然走岔。
    ///
    /// 这里只是**造闭包**、不执行,文件头那条"渲染路径绝不碰两个悬浮窗控制器 .shared"
    /// 的不变量没被破坏:闭包体要等用户真按了才跑。
    private func toggleAction(for surface: LyricsSurface) -> () -> Void {
        switch surface {
        case .overlay:
            return {
                LyricsOverlayWindowController.shared.setVisible(!AppSettings.shared.classicOverlayEnabled)
            }
        case .notch:
            return {
                NotchLyricsWindowController.shared.setVisible(!AppSettings.shared.notchOverlayEnabled)
            }
        case .menuBar:
            return {
                // 先收面板、等 popover 退场再切(实测:面板开着切,状态栏项被锚着的
                // popover 拖住不变宽,歌词却已按新宽度画出,整段文字甩到左边邻居的图标上)。
                // 收面板也顺 UX:开关的效果就发生在状态栏上,正好看得见。
                //
                // 状态栏项那边另有一道"面板开着不重建"的闸(MenuBarStatusItem 的 panelIsOpen),
                // 它管的是**别的**触发源(换句 / 歌词间隙 / 快捷设置里拖宽度),这条绕路仍然
                // 是这个开关自己的事。
                close()
                // 0.5s:popover 退场动画 ~0.3s,0.25s 时锚还没完全撤(实测关闭后项不缩回,
                // 直到面板彻底走掉才恢复),留足余量。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    AppSettings.shared.showLyricsInMenuBar.toggle()
                }
            }
        }
    }

    // MARK: 钮块网格

    /// 钮块网格,照 macOS 控制中心的摆法:一排 6 列,每格占定一块(`AppSettings.menuBarPanelLayout`),中间可以空着;
    /// 底栏最右那颗「编辑」改它(06 章决策 82、84)。没画出来的格子(没有触控栏时的「触控栏歌词」)坑位照占着、留空;
    /// 最下面整排都空就收起来。
    private var knobGrid: some View {
        let layout = playback.panelLayout
        let visible = layout.placements.filter { tileAvailable($0.tile) }
        return ZStack(alignment: .topLeading) {
            ForEach(visible, id: \.tile) { p in
                let frame = Self.grid.frame(p)
                tileView(p.tile)
                    .environment(\.panelTileSize, p.size)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: Self.grid.width, height: Self.grid.height(rows: layout.rowCount(including: tileAvailable)),
               alignment: .topLeading)
        .panelTileTitlesAligned()
    }

    /// 平时那一页的网格:放得下就原样摆,比屏幕可用区还高时进滚动区,底栏留在下面。
    private var scrollingKnobGrid: some View {
        ViewThatFits(in: .vertical) {
            knobGrid
            PanelGridScrollArea(contentHeight: Self.grid.height(rows: playback.panelLayout.rowCount(including: tileAvailable))) {
                knobGrid
            }
        }
    }

    /// 网格的几何:宽 316 对的是面板 336 减两边各 10 的内边距(`body` 里那两处),行高让大号是正方形,见 `PanelGridGeometry.menuBarPanel`。
    private static let grid = PanelGridGeometry.menuBarPanel

    /// 网格里有没有画得出来的格子(都没有时整块网格不占地方)。
    private var hasVisibleTiles: Bool {
        playback.panelLayout.placements.contains { tileAvailable($0.tile) }
    }

    /// 「触控栏歌词」只在这台 Mac 此刻有触控栏时画(真机,或 Xcode 的触控栏模拟器开着;判据同设置页「触控栏」那一段、
    /// 右键菜单「快速开关」那一项),没有时留在布局里、不画,也不进「可添加」。见 06 章决策 37。
    /// 「今日收听」只在有收听数据源时有(Last.fm、ListenBrainz 任一连着,`ListeningStatsHub.source`),都没连时同上留在布局里、
    /// 不画、不进「可添加」。编辑时这几格也拿掉(`editLayout`)。
    private func tileAvailable(_ tile: MenuBarPanelLayout.Tile) -> Bool {
        switch tile {
        case .touchBar: return playback.touchBarPresent
        case .liveActivity: return playback.liveActivityOffered
        case .todayListening: return ListeningStatsHub.shared.source != nil
        default: return true
        }
    }

    /// 每一种格子画成什么、点了做什么。网格、编辑页和「可添加」都画这一份。
    @ViewBuilder private func tileView(_ tile: MenuBarPanelLayout.Tile) -> some View {
        switch tile {
        case .nowPlaying:
            // 按网格给的档位画;编辑时整张卡不接点击(拖动、拉手归编辑那一层)。
            PanelTileSizeReader { size, editing in
                nowPlayingTile(size)
                    .allowsHitTesting(!editing)
            }
        case .overlay: surfaceTile(.overlay)
        case .notch: surfaceTile(.notch)
        case .menuBar: surfaceTile(.menuBar)
        case .lyricsWindow:
            // 不带副文字(去掉「点击打开」):钮块本来就是按钮,"点按打开"是同义反复。
            //
            // 这一格**也能翻面**:短按照旧开窗,长按 / 右键翻到它自己的快捷设置
            // (背景样式 / 渐变方向 / 动态封面)。符号和标题都从 PanelQuickTarget 取,
            // 别在这儿和背面各写一份。
            knobTile(symbol: PanelQuickTarget.lyricsWindow.symbolName,
                     title: PanelQuickTarget.lyricsWindow.panelTitle,
                     on: false, quick: .lyricsWindow,
                     action: openLyricsWindowAction)
        case .touchBar:
            // 短按 = 总开关,长按 / 右键 = 它自己的快捷设置,跟三个形态同一套。
            knobTile(symbol: PanelQuickTarget.touchBar.symbolName,
                     title: PanelQuickTarget.touchBar.panelTitle,
                     on: PanelQuickTarget.touchBar.isEnabled, quick: .touchBar,
                     action: toggleTouchBarAction)
        case .liveActivity:
            // 同设置页那张开关卡。没有可调项,所以没有背面。
            knobTile(symbol: LiveActivitySurface.symbolName, title: tile.panelTitle, on: playback.showLiveActivity) {
                AppSettings.shared.showLiveActivity.toggle()
            }
        case .lyricsManager:
            // 「歌词管理」(统计入口在设置窗口的 Last.fm 账号页),底栏不另放一条「歌词管理…」,不留双入口。
            // 短按开窗,长按 / 右键翻到背面:正在放的这首的几个动作(PanelLyricsManagerRows)。
            knobTile(symbol: PanelQuickTarget.lyricsManager.symbolName,
                     title: PanelQuickTarget.lyricsManager.panelTitle,
                     on: false, quick: .lyricsManager,
                     action: openLyricsManagerAction)
        case .translation:
            // 同右键菜单「快速开关」和快捷键:悬浮歌词、歌词窗口两份一起切,带回声(这首没有译文时画面不会变)。
            knobTile(symbol: "translate", title: tile.panelTitle, on: playback.showsTranslation, quick: .translation) {
                LyrimuseActionRunner.perform(.toggleTranslationHotkey)
            }
        case .romanization:
            knobTile(symbol: "character.phonetic", title: tile.panelTitle, on: playback.showsRomanization,
                     quick: .romanization) {
                LyrimuseActionRunner.perform(.toggleRomanizationHotkey)
            }
        case .lockPosition:
            // 只有桌面悬浮歌词有位置可锁,它关着时这一格灰着。状态读 AppSettings,不读悬浮窗控制器(渲染路径那条不变量)。
            let overlayOn = playback.classicOverlayEnabled
            let locked = overlayOn && playback.lockPosition
            knobTile(symbol: locked ? "lock.fill" : "lock.open.fill", title: tile.panelTitle, on: locked,
                     enabled: overlayOn, help: overlayOn ? nil : L10n.t("锁定位置仅对悬浮歌词有效"), quick: .lockPosition) {
                LyrimuseActionRunner.perform(.toggleLockPosition)
            }
        case .hideAllLyrics:
            // 同快捷键:收起悬浮歌词、灵动岛、菜单栏歌词,再按一下照收起前的样子恢复。亮着 = 三种都收着、还记着收起前开了哪几种。
            // 先收面板再切,理由同菜单栏歌词那一格(面板开着切菜单栏歌词,状态栏项被锚着不变宽)。
            let hidden = !playback.classicOverlayEnabled && !playback.notchOverlayEnabled && !playback.showLyricsInMenuBar
                && !(UserDefaults.standard.stringArray(forKey: LyrimuseActionRunner.hiddenSurfacesKey) ?? []).isEmpty
            knobTile(symbol: "eye.slash", title: tile.panelTitle, on: hidden) {
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    LyrimuseActionRunner.perform(.toggleAllLyricsHotkey)
                }
            }
        case .searchLyrics:
            // 给正在放的这首手动搜歌词(同快捷键):先收面板,搜索窗要到前台。
            knobTile(symbol: "magnifyingglass", title: tile.panelTitle, on: false, enabled: !playback.currentTrackUsesTranscript) {
                close()
                LyrimuseActionRunner.perform(.lyricsQuickSearchHotkey)
            }
        case .miniWindow:
            // 同快捷键:歌词窗口开着就切到另一种尺寸,没开就开成迷你。亮着 = 窗口开着、是迷你。先收面板,理由同歌词窗口那一格。
            let defaults = UserDefaults.standard
            let mini = defaults.bool(forKey: LyricsWindowSession.openKey) && defaults.bool(forKey: LyricsWindowSession.miniModeKey)
            knobTile(symbol: "pip", title: tile.panelTitle, on: mini, quick: .miniWindow) {
                close()
                LyrimuseActionRunner.perform(.toggleLyricsWindowMiniHotkey)
            }
        case .like:
            // 同卡片右上角那颗心、快捷键「喜欢/取消喜欢」:当前播放器没有「喜欢」或在放广告时灰着。
            let favorited = playback.isFavorited
            let usable = favorited != nil && !playback.isCurrentTrackAdBreak
            knobTile(symbol: favorited == true ? "heart.fill" : "heart", title: tile.panelTitle, on: usable && favorited == true,
                     enabled: usable, help: usable ? nil : L10n.t("当前播放器不支持喜欢")) {
                PlaybackCoordinator.shared.toggleFavorited()
            }
        case .openPlayer:
            // 同快捷键「切换到播放器」:把正在用的播放器带到前台,先收面板。
            knobTile(symbol: "play.rectangle", title: tile.panelTitle, on: false) {
                close()
                LyrimuseActionRunner.perform(.openPlayerHotkey)
            }
        case .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset:
            // 同快捷键:按设置里的步长提前 / 延后这一首的歌词,或一键归零,带偏移提示。卡片缩成大号时没有 ± 两颗,用得上这几格。
            let action: LyrimuseAction = tile == .lyricsAdvance ? .lyricsAdvanceHotkey
                : tile == .lyricsDelay ? .lyricsDelayHotkey : .lyricsOffsetResetHotkey
            knobTile(symbol: action.iconName, title: tile.panelTitle, on: false, quick: .lyricsOffset) {
                LyrimuseActionRunner.perform(action)
            }
        case .volume:
            // 系统输出音量,同控制中心的「声音」:对哪个播放器都管用,不用权限。小号点一下静音、长按翻到输出设备;中号、大号是
            // 一条滑杆。各档指针停在上面滚动都调音量(`PanelVolumeScrollAnchor`)。编辑时不接点击、不接滚动。
            PanelTileSizeReader { size, editing in
                PanelVolumeReader { volume in
                    Group {
                        if size == .small {
                            knobTile(symbol: volume.symbolName, title: volume.label, on: false, enabled: volume.volume != nil,
                                     help: volume.volume == nil ? L10n.t("当前输出设备不支持调节音量") : nil, quick: .volume) {
                                volume.toggleMute()
                            }
                        } else {
                            PanelVolumeSlider(model: volume, size: size, openDevices: { setQuickTarget(.volume) })
                                .allowsHitTesting(!editing)
                        }
                    }
                    .background(PanelVolumeScrollAnchor(enabled: !editing && volume.volume != nil))
                }
            }
        case .todayListening:
            PanelTileSizeReader { size, editing in
                PanelTodayListeningTile(size: size, open: openLastfmStatsAction)
                    .allowsHitTesting(!editing)
            }
        case .notchSecondaryLine:
            // 同灵动岛快捷操作里那颗「副行」:读点下去那一刻的设置往后轮一档,不是「无副行」时亮着;灵动岛歌词关着时灰着。
            // 长按翻到灵动岛那一格的背面(副行的下拉在那里)。
            let notchOn = playback.notchOverlayEnabled
            let line = playback.notchSecondaryLine
            knobTile(symbol: "character.bubble", title: tile.panelTitle, on: notchOn && line != .off, enabled: notchOn,
                     help: notchOn ? String(format: L10n.t("副行：%@"), NotchQuickAction.secondaryLineName(line))
                         : L10n.t("需先打开灵动岛歌词"),
                     quick: .surface(.notch)) {
                AppSettings.shared.notchSecondaryLine = NotchQuickAction.nextSecondaryLine(after: AppSettings.shared.notchSecondaryLine)
            }
        case .lyricsWindowPin:
            // 同歌词窗口左上角「置于最顶层」:只在这次打开期间有效,窗口开着、置顶着时亮着(迷你默认置顶)。窗口没开时先开出来
            // 再置顶;开窗会激活 App,先收面板(同歌词窗口那一格)。
            let pinned = playback.lyricsWindowPinned
            knobTile(symbol: pinned ? "pin.fill" : "pin", title: tile.panelTitle, on: pinned, quick: .lyricsWindow) {
                if !LyricsWindowRemote.shared.isOpen { close() }
                LyricsWindowRemote.shared.togglePinned()
            }
        case .lyricsWindowFullScreen:
            // 同歌词窗口左上角的全屏键。迷你没有全屏:开着迷你、或窗口没开时先按完整尺寸开出来再进全屏。全屏要把窗口带到前台,
            // 先收面板。
            let full = playback.lyricsWindowFullScreen
            knobTile(symbol: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     title: tile.panelTitle, on: full, quick: .lyricsWindow) {
                close()
                LyricsWindowRemote.shared.toggleFullScreen()
            }
        case .fontLarger, .fontSmaller:
            // 悬浮歌词主字号一档档调(同快捷键,带回声);悬浮歌词关着时灰着,同「锁定位置」。
            let larger = tile == .fontLarger
            let overlayOn = playback.classicOverlayEnabled
            knobTile(symbol: larger ? "textformat.size.larger" : "textformat.size.smaller",
                     title: tile.panelTitle, on: false,
                     enabled: overlayOn, help: overlayOn ? nil : L10n.t("字号仅对悬浮歌词有效"), quick: .overlayFont) {
                LyrimuseActionRunner.perform(larger ? .overlayFontLargerHotkey : .overlayFontSmallerHotkey)
            }
        }
    }

    /// 三个「歌词展示形态」的格子:短按 = 开 / 关,长按或右键 = 翻到它自己的快捷设置。
    private func surfaceTile(_ surface: LyricsSurface) -> some View {
        knobTile(symbol: surface.symbolName, title: surface.panelTitle,
                 on: surface.isEnabled, quick: .surface(surface),
                 action: toggleAction(for: surface))
    }

    // MARK: 正在播放卡

    // 广告插播时这张卡的三行文案。判据 isCurrentTrackAdBreak 由 LocalPlaybackSource 给
    // (字段启发式 + 同曲棘轮 + AppleScript `spotify url` 权威分类)。
    //
    // 广告插播时这张卡显示「广告中」——灵动岛(NotchLyricsView)和歌词窗口歌词区
    // (emptyStateSpec)是同一口径。
    private var displayTitle: String {
        if playback.isCurrentTrackAdBreak { return L10n.t("广告中") }
        // 电台口白 / 台卡:换成台名,跟灵动岛、歌词窗口同一口径。抓不到台卡就照旧。
        if playback.isRadioTalkBreak, let station = playback.radioStationName, !station.isEmpty {
            return station
        }
        // 没歌在放就留白,别摆占位破折号。那一横不携带任何
        // 信息:封面已经是空封面、歌手/专辑也都是空的,"没在放"这件事已经说得很清楚了,
        // 再画一横反倒像"有一首歌但名字读不出来"。
        //
        // 仍然返回一个空串、让这个 Text 留在原地,而不是整行 if 掉:它占着一行行高,
        // 文字块高度不随播放状态跳动,下面那排控制按钮才不会上下弹。
        return playback.displayTitle
    }

    /// 广告时歌手/专辑都留空,不展示广告物料的名字(跟灵动岛一致的口径)。不是多余判断:
    /// 广告有时会带全 artist/album 字段,不显式清掉就会冒出广告主的名字。
    private var displayArtist: String {
        playback.isCurrentTrackAdBreak ? "" : playback.displayArtist
    }

    private var displayAlbum: String {
        playback.isCurrentTrackAdBreak ? "" : playback.displayAlbum
    }

    /// 压根没有曲目(不是"没有封面"):没歌名、没歌手,而且不是广告插播。
    ///
    /// 用于把上半张卡整块收掉,见 nowPlayingCard 里那段注释。刻意不看 isPlayingNow ——
    /// 暂停中仍然有一首曲目,那时候封面/歌名/歌词都该照常显示。
    private var isIdleNoTrack: Bool {
        playback.title.isEmpty && playback.artist.isEmpty && !playback.isCurrentTrackAdBreak
    }

    /// 卡片上半部分:封面 + 歌名/歌手/专辑 + 右上角来源角标。
    /// 抽成独立属性只为了让上面那个 `if` 能整块开关它(没抽的话那段 55 行要整体缩进)。
    private var trackHeader: some View {
        HStack(alignment: .top, spacing: 9) {
            // 点封面 → 打开歌词窗口(跟灵动岛上两处封面同一动作);
            // 先收面板再开窗,同「歌词窗口」块的顺序。
            Button {
                close()
                AppActions.shared.openLyricsWindow?()
            } label: {
                coverView
            }
            .buttonStyle(.plain)
            .iconButtonName(L10n.t("打开歌词窗口"))
            VStack(alignment: .leading, spacing: 2) {
                // 三行各自在有简介时可点(下划线 + 提亮),点了面板下半部分翻到那一类简介。
                EditorialLinkText(text: displayTitle, available: titleOpensSongNotes,
                                  restColor: .primary, hoverColor: .primary,
                                  hint: EditorialCard.Kind.song.openHint) { toggleEditorial(.song) }
                    .modifier(TruncatedTextHelp(text: displayTitle))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                // 这一行只有歌手一个 Text,没有额外包装的空壳容器。
                //
                // 顺带清掉了只服务它的 recording 计算属性,以及只被 recording 用到的
                // features(FeatureSettingsStore)订阅 —— 留着的话这张面板会因为任何
                // 无关的功能开关变化白重渲染一次。
                EditorialLinkText(text: displayArtist, available: !displayArtist.isEmpty && editorial.artist != nil,
                                  restColor: .secondary, hoverColor: .primary,
                                  hint: EditorialCard.Kind.artist.openHint) { toggleEditorial(.artist) }
                    .modifier(TruncatedTextHelp(text: displayArtist))
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                // 专辑行。只在真有专辑名时才渲染 —— Spotify 常常
                // 不上报专辑,占一个空行会让卡片凭空高一截、看着像排版错了。
                //
                // 用 .tertiary 而不是 .secondary:标题(primary)→ 歌手(secondary)→
                // 专辑(tertiary)三级递减,跟「最近记录」列表里专辑列的处理一致。
                if !displayAlbum.isEmpty {
                    EditorialLinkText(text: displayAlbum, available: editorial.album != nil,
                                      restColor: Color(nsColor: .tertiaryLabelColor), hoverColor: .primary,
                                      hint: EditorialCard.Kind.album.openHint) { toggleEditorial(.album) }
                        .modifier(TruncatedTextHelp(text: displayAlbum))
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            // 来源角标:右上角放播放器的真实 App 图标(比文字
            // 胶囊更好认更安静),悬停给名字。放卡片内容内部而不是 .overlay ——
            // 设置页实测过卡片背景吞外挂 overlay 的坑,别再赌。
            // 加点击:点角标跳到那个播放器(网页平台翻到正在放歌的那枚标签页,
            // 原生播放器激活 App —— `openResolvedPlayer` 一条路管两种),顺手收面板
            // (跳去别的 App 了,面板留着也只会被失焦监视器收掉,不如主动收干净)。
            //
            // 喜欢放在角标下面、跟封面底边对齐:它说的是这首歌,挨着歌名歌手;走带那一排两侧留给随机、循环。
            // 两颗竖着居中对齐(两颗键宽度不同,靠右对齐时中线错开)。
            VStack(alignment: .center, spacing: 0) {
                if let icon = PlaybackCoordinator.shared.resolvedPlayerIcon {
                    Button {
                        PlaybackCoordinator.shared.openResolvedPlayer()
                        close()
                    } label: {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.glassIcon())
                    .modifier(OptionalHelp(text: PlaybackCoordinator.shared.resolvedPlayerDisplayName))
                    .accessibilityLabel(String(format: L10n.t("打开 %@"), PlaybackCoordinator.shared.resolvedPlayerDisplayName ?? ""))
                }
                Spacer(minLength: 0)
                favoriteControl
            }
            .frame(height: Self.coverSide)
    }
    }

    /// 翻到简介或快捷设置时摆在上面的那张卡:网格里有卡片才摆,按加宽那一档的大小。
    @ViewBuilder private var standaloneNowPlayingCard: some View {
        if playback.panelLayout.contains(.nowPlaying) {
            let size = Self.grid.size(.wide)
            nowPlayingCard
                .frame(width: size.width, height: size.height)
        }
    }

    /// 正在播放卡按档位的画法:加宽(6×2)是完整的卡片;大号(3×2)同控制中心的「正在播放」—— 封面、歌名歌手、三个走带键;
    /// 小号、中号只在「可添加」里出现(这一格没有这两档),跟别的格子一样是图标加名字。
    @ViewBuilder private func nowPlayingTile(_ size: MenuBarPanelLayout.Size) -> some View {
        switch size {
        case .wide:
            nowPlayingCard
        case .large:
            compactNowPlaying
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .menuBarPanelCardBackground(cornerRadius: panelTileCornerRadius)
        case .small, .medium, .bar:
            knobTile(symbol: "music.note", title: L10n.t("正在播放"), on: false, action: {})
        }
    }

    /// 大号(3×2)的正在播放:左上封面、右上播放器角标,中间歌名歌手,底下三个走带键;没有曲目时换成上次那首和「继续播放 / 打开」。
    @ViewBuilder private var compactNowPlaying: some View {
        if isIdleNoTrack {
            PanelIdleNowPlaying(wide: false, coverSide: 48, openLyricsWindow: openLyricsWindowFromCard,
                                openPlayer: openIdlePlayer, transport: { compactTransportRow }) {
                idleActionButton()
            }
        } else {
            playingCompactNowPlaying
        }
    }

    private var playingCompactNowPlaying: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Button {
                    close()
                    AppActions.shared.openLyricsWindow?()
                } label: {
                    coverView(side: 48)
                }
                .buttonStyle(.plain)
                .iconButtonName(L10n.t("打开歌词窗口"))
                Spacer(minLength: 0)
                if let icon = PlaybackCoordinator.shared.resolvedPlayerIcon {
                    Button {
                        PlaybackCoordinator.shared.openResolvedPlayer()
                        close()
                    } label: {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.glassIcon())
                    .modifier(OptionalHelp(text: PlaybackCoordinator.shared.resolvedPlayerDisplayName))
                    .accessibilityLabel(String(format: L10n.t("打开 %@"), PlaybackCoordinator.shared.resolvedPlayerDisplayName ?? ""))
                }
            }
            Spacer(minLength: 4)
            Text(displayTitle)
                .modifier(TruncatedTextHelp(text: displayTitle))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(displayArtist)
                .modifier(TruncatedTextHelp(text: displayArtist))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            compactTransportRow
        }
    }

    /// 大号那一格的三个走带键;停播卡(`PanelIdleNowPlaying`)用同一排。
    private var compactTransportRow: some View {
        HStack(spacing: 0) {
            controlButton("backward.fill", size: 12, command: .previous) {
                MenuBarStatusItem.withMusicPermission { MusicPlaybackController.previousTrack() }
            }
            Spacer(minLength: 0)
            controlButton(playback.isPlayingSmoothed ? "pause.fill" : "play.fill", size: 16, action: playPauseOrResume)
            Spacer(minLength: 0)
            controlButton("forward.fill", size: 12, command: .next) {
                MenuBarStatusItem.withMusicPermission { MusicPlaybackController.nextTrack() }
            }
        }
    }

    /// 走带中间那颗:有曲目时切播放 / 暂停;没有曲目时接着放上次那首(`IdlePlaybackActions.resume`,
    /// 只能打开的播放器在里面退回打开它)。点完不收面板:放起来之后卡片当场变成正在播放卡。
    private func playPauseOrResume() {
        PanelPlaybackKeys.playPauseOrResume(idleNoTrack: isIdleNoTrack)
    }

    /// 点卡片封面:先收面板再开歌词窗口(同「歌词窗口」格子的顺序)。
    private func openLyricsWindowFromCard() {
        close()
        AppActions.shared.openLyricsWindow?()
    }

    /// 停播卡右上角的播放器角标:打开那家并收面板,同有曲目时那枚。
    private func openIdlePlayer() {
        IdlePlaybackActions.openPlayerApp(IdlePlaybackActions.player)
        close()
    }

    /// 完整的正在播放卡(加宽 6×2 那一档,高 153.5:内边距 10、行距 4),内容在格子里上下居中。
    private var nowPlayingCard: some View {
        VStack(spacing: 4) {
            // 压根没有曲目时整张卡换成上次那首(`PanelIdleNowPlaying`):进度条没时长不渲染,三键里前两颗对空队列是静默 no-op。
            // 判据是"压根没有曲目"而不是"没有封面":播放中拿不到封面的曲目(播客/取图失败)照旧走下面这条,
            // 广告插播同理(标题是「广告中」,有东西在放)。
            if isIdleNoTrack {
                PanelIdleNowPlaying(wide: true, coverSide: Self.coverSide, openLyricsWindow: openLyricsWindowFromCard,
                                    openPlayer: openIdlePlayer, transport: { transportRow }) {
                    idleActionButton(prominent: true)
                }
            } else {
                trackHeader
                lyricLine
                // 进度条独立成 PanelProgressSection 子视图:拖动/悬停
                // 状态自持,拖一次 seek 不会整面板逐指针事件重估。
                PanelProgressSection(
                    anchor: playback.anchor,
                    pausedPositionMs: playback.pausedPositionMs,
                    durationMs: playback.currentDurationMs,
                    seekable: PlaybackCoordinator.shared.acceptsSeek,
                    showsOffsetControls: lyricDisplay.offersTimelineControls,
                    trackLyricsOffsetMs: playback.trackLyricsOffsetMs,
                    lyricsOffsetStepMs: playback.lyricsOffsetStepMs)
                transportRow
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .menuBarPanelCardBackground(cornerRadius: panelTileCornerRadius)
    }

    /// 走带那一排两侧(左随机、右循环)各占多宽。
    private static let transportSideWidth: CGFloat = 40

    /// 加宽卡的走带一排;停播卡(`PanelIdleNowPlaying`)用同一排。
    private var transportRow: some View {
        HStack(spacing: 0) {
            // 两侧定宽:当前播放器没有随机 / 循环时键藏起来,三个主键照样在正中。
            shuffleControl
                .frame(width: Self.transportSideWidth, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 28) {
                // 三个键跟状态栏悬停三键同一道「点了才校验权限」(没授权时响一声,不是静默失败)。
                controlButton("backward.fill", size: 13, command: .previous) {
                    MenuBarStatusItem.withMusicPermission { MusicPlaybackController.previousTrack() }
                }
                controlButton(playback.isPlayingSmoothed ? "pause.fill" : "play.fill", size: 18, action: playPauseOrResume)
                controlButton("forward.fill", size: 13, command: .next) {
                    MenuBarStatusItem.withMusicPermission { MusicPlaybackController.nextTrack() }
                }
            }
            Spacer(minLength: 0)
            repeatControl
                .frame(width: Self.transportSideWidth, alignment: .trailing)
        }
    }

    /// 卡片右上角标下面的喜欢,同歌词窗口那颗心、灵动岛展开区那颗:当前播放器没有「喜欢」或在放广告时不出现。
    @ViewBuilder private var favoriteControl: some View {
        if let favorited = playback.isFavorited, !playback.isCurrentTrackAdBreak {
            // 红色同悬浮歌词那颗已喜欢的心(06 章决策 132)。
            sideControl(favorited ? "heart.fill" : "heart", active: favorited, activeColor: .red,
                        label: favorited ? L10n.t("取消喜欢") : L10n.t("喜欢")) {
                PlaybackCoordinator.shared.toggleFavorited()
            }
        }
    }

    /// 走带左边的随机、右边的循环,跟歌词窗口那两颗同一套(互斥:脚本接口只有一个播放模式;权限检查在 setPlaybackMode 里)。
    /// 这个播放器此刻切不到的那一颗不出现。
    @ViewBuilder private var shuffleControl: some View {
        if let mode = playback.playbackMode, playback.playbackModeOptions.contains(.shuffle) {
            sideControl("shuffle", active: mode == .shuffle, label: L10n.t("随机播放")) {
                PlaybackCoordinator.shared.setPlaybackMode(mode == .shuffle ? .list : .shuffle)
            }
        }
    }

    /// 关 → 列表循环 → 单曲循环 → 关;没有单曲循环或列表循环的播放器两态(`nextRepeat`)。
    @ViewBuilder private var repeatControl: some View {
        if let mode = playback.playbackMode, playback.playbackModeOptions.canRepeat {
            let options = playback.playbackModeOptions
            sideControl(mode == .repeatOne ? "repeat.1" : "repeat", active: mode == .repeatOne || mode == .repeatAll,
                        label: mode == .repeatOne ? L10n.t("单曲循环") : L10n.t("循环播放")) {
                PlaybackCoordinator.shared.setPlaybackMode(
                    mode.nextRepeat(allowsRepeatOne: options.contains(.repeatOne),
                                    allowsRepeatAll: options.contains(.repeatAll)))
            }
        }
    }

    /// 喜欢、随机、循环三颗小键:点亮时字形换 `activeColor`(默认强调色),熄灭时次要色。
    private func sideControl(_ symbol: String, active: Bool, activeColor: Color = .accentColor, label: String,
                             action: @escaping () -> Void) -> some View {
        ChipButton(cornerRadius: 13, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? activeColor : Color.secondary)
                .frame(width: 28, height: 26)
        }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// 从没放过歌时的那颗键:能接着放的播放器是「继续播放」,只能打开的是那家的图标 +「打开」。加宽卡(`prominent`,大一号)和大号格共用。
    ///
    /// 文案与动作跟歌词窗口停播页、灵动岛空闲面板同一套(`IdlePlaybackActions` 决定指哪家、能不能真的继续播放)。
    /// 这一颗点下去必有可见反应(`resume` 最后兜底把播放器带到前台)。
    /// 点完不收面板:放起来之后卡片当场变成正在播放卡;走到兜底那条时失焦监视器会收掉面板。
    private func idleActionButton(prominent: Bool = false) -> some View {
        let player = IdlePlaybackActions.player
        let canResume = IdlePlaybackActions.canResume(player)
        let name = player.displayName
        let act: () -> Void = {
            if canResume {
                IdlePlaybackActions.resume(player: player)
            } else {
                IdlePlaybackActions.openPlayerApp(player)
            }
        }
        return Group {
            // 静息态就带底色(baseLevel):面板里其它 Chip 都是次要入口,不悬停看不出是键没关系;
            // 这一颗是这个状态下唯一能做的事,必须一眼认得出来。色相跟圆钮块"开"的那圈同一个
            // Color.accentColor。
            ChipButton(cornerRadius: prominent ? 15 : 8, tint: .accentColor, baseLevel: 0.16, action: act) {
                // 只能「打开」的播放器:键上是那家的图标 +「打开」,全名放进悬停提示 —— 写成
                // 「打开 网易云音乐」既点名、又把左边那句挤没。
                HStack(spacing: 5) {
                    if canResume {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    } else {
                        // 走 `InstalledAppIcon`、别在这个闭包里直接读:闭包只捕获了几个没变的值,图标读好时 ChipButton 不重算(14 章决策 223)。
                        InstalledAppIcon(bundleID: player.bundleIdentifier) { icon in
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: prominent ? 15 : 14, height: prominent ? 15 : 14)
                        } fallback: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    Text(canResume ? L10n.t("继续播放") : L10n.t("打开"))
                        .font(.system(size: prominent ? 12 : 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, prominent ? 18 : 11)
                .frame(height: prominent ? 30 : 28)
            }
            .fixedSize()
            .help(canResume ? L10n.t("继续播放") : String(format: L10n.t("打开 %@"), name))
            .accessibilityLabel(canResume ? L10n.t("继续播放") : String(format: L10n.t("打开 %@"), name))
        }
    }

    // MARK: 当前歌词(带逐字高亮)

    /// 卡片里那一行「现在唱到哪」。填色跟灵动岛/悬浮歌词/歌词窗口是**同一套**
    /// (WordKaraokeGradient + KaraokeFill),不是这里另画一份。
    ///
    /// 通栏放在封面那一行下面、进度条上面:封面右边那一列已经三行(歌名/歌手/专辑),再挤
    /// 一行会比 44pt 的封面高出一截、两边不齐;通栏还天然读成"这张卡的字幕"。
    ///
    /// **定高一行**,状态为空时也占着 —— 歌词几秒一换,不定高的话整张 popover 会跟着一句
    /// 一句地弹高弹矮,比不显示还烦。长句交给 MarqueeText 滚,不换行、不省略号;有逐字时间轴的那一档走图层行(见 layerKaraokeLine)。
    private var lyricLine: some View {
        Group {
            if let credit = playback.lineCredit {
                LyricsCreditView(credit: credit, alignment: .center).lineLimit(1)
            } else if lyricDisplay.offersSearch(usesTranscript: playback.currentTrackUsesTranscript) {
                lyricStatus(actionTitle: L10n.t("搜索歌词…")) { AppActions.shared.openLyricsQuickSearch?() }
            } else if lyricDisplay == .engineNotRunning {
                // 歌词引擎那一行(没在跑时有「启用」)在「权限与服务」。同歌词窗口空状态那颗「打开设置」。
                lyricStatus(actionTitle: L10n.t("打开设置…")) {
                    AppActions.shared.openSettings(path: SettingsDeepLink.engineServicePath)
                }
            } else if lyricDisplay == .words {
                layerKaraokeLine(playback.compactLine?.words ?? [])
            } else {
                // id 用**纯文本**:拿会变的东西当 id 会把正在进行的滚动一直打回开头(MarqueeText 头注说的就是这件事)。
                MarqueeText(id: playback.compactLine?.plainText ?? "", holdsAtStart: !playback.isPlayingNow) {
                    lyricContent
                }
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        // MarqueeText 内层是 GeometryReader,没有固有高度,必须由这里给死。
        .frame(height: 16)
    }

    /// 灰字状态后面接一颗蓝字按钮,点了先收面板:「暂无歌词」「网络连接失败」接「搜索歌词…」(悬浮歌词 ⚙ 那扇搜索小窗),
    /// 「歌词引擎未运行」接「打开设置…」。摆在跑马灯外面,滚动的内容里点不准。
    private func lyricStatus(actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            // 俄语、西语这类长的先缩字,各语言缩到八成都放得下(selftest 按译文量)。
            lyricContent.minimumScaleFactor(0.8)
            ChipButton(tint: .accentColor) {
                close()
                action()
            } label: {
                Text(actionTitle)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(height: 16)
            }
            .fixedSize()
            Spacer(minLength: 0)
        }
    }

    /// 判定链(以及那三处"必须排在谁前面"的坑)在 LyrimuseCore.LyricsLineDisplay 里,selftest 钉着;这里只负责把结果画出来。
    private var lyricDisplay: LyricsLineDisplay {
        LyricsLineDisplay.resolve(
            // 喂 compactLine:长间奏中段它是 nil,判定链自然落到 .idle —— 那一档的
            // 注释本来就写着「间奏、还没开始」,不用改判定链。
            hasWordTiming: !(playback.compactLine?.words ?? []).isEmpty,
            hasCurrentLine: playback.compactLine != nil,
            isAdBreak: playback.isCurrentTrackAdBreak,
            isRadioTalk: playback.isRadioTalkBreak,
            isInstrumental: playback.isCurrentTrackInstrumental,
            hasNoLyrics: playback.currentTrackHasNoLyrics,
            engineNotRunning: playback.engineNotRunning,
            networkDown: playback.engineNetworkDown,
            hasLyricsContent: playback.hasLyricsContent,
            isPlaying: playback.isPlayingNow
        )
    }

    @ViewBuilder private var lyricContent: some View {
        switch lyricDisplay {
        case .plain:
            // 行级 LRC(没有逐字数据)—— 整行一个颜色,不假装有进度。
            Text(LyricTextDirection.directed(playback.compactLine?.plainText ?? "")).foregroundStyle(.primary).lineLimit(1)
        case .adBreak:
            // 这一格**故意留空**:广告时卡片标题已经是「广告中」了(见 displayTitle),
            // 正下方再说一遍是同一件事说两遍。另外三个展示面没有标题行,才需要自己说。
            Text("")
        case .radioTalk:
            statusText(L10n.t("口白"))
        case .instrumental:
            statusText(L10n.t("纯音乐"))
        case .noLyrics:
            statusText(NoLyricsStatusText.text(usesTranscript: playback.currentTrackUsesTranscript, aligning: playback.isAligningTranscript))
        case .engineNotRunning:
            statusText(L10n.t("歌词引擎未运行"))
        case .networkDown:
            statusText(L10n.t("网络连接失败"))
        case .searching:
            statusText(L10n.t("搜索歌词中…"))
        case .idle, .words:
            Text("")
        }
    }

    /// 状态占位用三级灰:它不是歌词,不该跟歌名/歌手抢。
    private func statusText(_ text: String) -> some View {
        Text(text).foregroundStyle(.tertiary).lineLimit(1)
    }

    @Environment(\.colorScheme) private var colorScheme

    /// 有逐字时间轴的这一行走 AppKit 图层(`OverlayScrollingLyricRow`,灵动岛主行同一套):整行画成长图,逐字填色与跟唱滚动
    /// 各一条 CAKeyframeAnimation,装好之后主线程不再按帧参与。别换回 MarqueeText 包 30Hz `TimelineView`、每个字一个渐变
    /// `Text`:那样面板开着放歌时每拍都带着整个宿主布局一遍、`layout()` 里再量一遍整块面板(见 06 章决策 54)。
    /// 跟 SwiftUI 版对齐的:字体、已唱 = 面板的 `.primary`、未唱 = 它的 `WordKaraokeGradient.dimOpacity`、靠左、停表判据;
    /// 已唱 / 未唱的交界是硬边(灵动岛、悬浮歌词滚动模式同款)。
    private func layerKaraokeLine(_ words: [SyncedLyricWord]) -> some View {
        let fg = Self.primaryColor(dark: colorScheme == .dark)
        return OverlayScrollingLyricRow(
            spec: .init(
                lineKey: playback.compactLine?.plainText ?? "",
                words: words,
                groups: nil,
                font: .systemFont(ofSize: 11.5, weight: .medium),
                romaFont: .systemFont(ofSize: 11.5, weight: .medium),
                baseColor: fg.withAlphaComponent(fg.alphaComponent * WordKaraokeGradient.dimOpacity),
                fillColor: fg,
                romaBaseColor: fg,
                romaFillColor: fg,
                stroke: nil,
                alignment: .leading,
                paused: !playback.lyricsClockRunning || playback.currentLineFillSettled,
                timingEpoch: LyricsTimingEpoch.of(anchor: playback.anchor, pausedPositionMs: playback.pausedPositionMs,
                                                  offsetMs: playback.lyricsOffsetMs),
                rate: playback.playbackRate,
                // 播放器暂停时长句回到句首;唱完一句停表(`currentLineFillSettled`)不算(06 章决策 123)。
                restsAtLineStart: !playback.isPlayingNow),
            nowMs: Self.lyricsNowMs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: playback.compactLine?.plainText ?? ""))
    }

    /// 面板外观下的 `labelColor`(SwiftUI `.primary` 的 AppKit 值):图层画长图要一个定死的颜色,动态色在那里解析不到面板的外观。
    private static func primaryColor(dark: Bool) -> NSColor {
        var color = NSColor.labelColor
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
        }
        return color
    }

    /// 图层行读的播放位置:锚点外推 ?? 暂停冻结位置,再叠歌词时间轴偏移(另外几个逐字展示面同款)。
    private static func lyricsNowMs() -> Int {
        (PlaybackCoordinator.shared.anchor?.extrapolatedPositionMs(now: Date())
            ?? PlaybackCoordinator.shared.pausedPositionMs ?? 0)
            + PlaybackCoordinator.shared.currentLyricsOffsetMs
    }

    /// 封面边长。
    private static let coverSide: CGFloat = 52

    private var coverView: some View { coverView(side: Self.coverSide) }

    @ViewBuilder private func coverView(side: CGFloat) -> some View {
        // displayArtworkImage 而不是裸 artworkImage:高清替代优先,口径跟灵动岛/歌词窗口/
        // 悬浮歌词一致(见那个属性的注释;漏了它的表现是同一首歌两处封面不一样)。
        if playback.isCurrentTrackAdBreak {
            // 广告期间封面换成广告标识。底沿用下面"没有封面"那块同一个渐变,只把符号从 music.note 换成
            // megaphone.fill —— 跟灵动岛、歌词窗口是同一枚,同一件事全App 一种画法。
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [.blue.opacity(0.55), .purple.opacity(0.45)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: side, height: side)
                .overlay(Image(systemName: "megaphone.fill").foregroundStyle(.white.opacity(0.85)))
        } else if let image = playback.displayArtworkImage {
            // 按封面边长 × 显示倍率预先重采样成位图再贴,不在运行期缩(半调网点封面在灵动岛小图上
            // 缩成摩尔纹黑斑,这里同一张图、同一种缩法;理由与算法见 ArtworkThumbnail / ArtworkThumbnailCache)。
            let scale = max(1, displayScale)
            Group {
                if let bitmap = ArtworkThumbnailCache.bitmap(for: image, pixelSide: Int((side * scale).rounded())) {
                    Image(decorative: bitmap, scale: scale)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [.blue.opacity(0.55), .purple.opacity(0.45)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: side, height: side)
                .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.85)))
        }
    }

    /// `command`:这颗键发的是哪条指令,播放器把它标成不可用时画灰;播放 / 暂停不传。
    private func controlButton(_ symbol: String, size: CGFloat, command: PlayerCommand? = nil,
                               action: @escaping () -> Void) -> some View {
        // cornerRadius 13 = 26pt 高的胶囊,视觉上就是个圆钮;命中区 30×26,
        // 不改尺寸(改了会把卡片撑高)。
        ChipButton(cornerRadius: 13, action: action) {
            // 被拦下、不可用时把透明度给颜色本身,别写成整个视图 `.opacity`:面板内容在玻璃里按加深混合画,视图透明度只把字形
            // 压浅一个固定量,灰底上几乎还是黑的,看不出画灰(见 06 章决策 115)。
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(playback.controlsWithheldReason == nil && playback.commandOpacity(command) == 1
                                 ? AnyShapeStyle(.primary)
                                 : AnyShapeStyle(Color.primary.opacity(PlaybackCoordinator.withheldControlOpacity)))
                .frame(width: 30, height: 26)
        }
        // 播放控制被拦下时说明原因;没拦下时不弹(空串不出提示)。
        .help(playback.controlsWithheldReason ?? "")
        .accessibilityLabel(TransportControlName.text(symbol))
    }



    // MARK: 圆钮块

    /// `enabled` 为假时格子灰着、点了没反应,`help` 悬停说为什么。
    private func knobTile(symbol: String, title: String, subtitle: String? = nil, on: Bool,
                          enabled: Bool = true, help: String? = nil,
                          quick: PanelQuickTarget? = nil,
                          action: @escaping () -> Void) -> some View {
        KnobTile(symbol: symbol, title: title, subtitle: subtitle, on: on, enabled: enabled && !MenuBarPanelDebugState.forcesUnavailable, help: help,
                 action: action,
                 // 只有能长按的格子才接一个去处;没接的长按 / 右键就当普通按一下(见 KnobTile.body 的 onSecondary)。
                 openQuick: quick.map { target in { setQuickTarget(target) } })
    }

    /// 面板上那些大圆钮块。
    ///
    /// 不是 Button:有快捷设置的格子要分辨"短按 / 长按 / 右键",而 Button 的 action 认的是
    /// 松手 —— 长按到点再松手会把主动作也放一遍。主动作因此走 TileMouseRouter 那层 AppKit
    /// 事件路由,悬停/按下的视觉状态也由它给(格子上盖了一层 NSView 之后,底下 SwiftUI 的
    /// .onHover 未必还收得到)。
    private struct KnobTile: View {
        let symbol: String
        let title: String
        let subtitle: String?
        let on: Bool
        let enabled: Bool
        let help: String?
        let action: () -> Void
        /// nil = 这个格子没有快捷设置。
        let openQuick: (() -> Void)?

        @State private var hovering = false
        @State private var pressing = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.panelTileSize) private var size
        @Environment(\.panelTileEditing) private var editing
        @Environment(\.panelTileTitleHeight) private var titleHeight

        private var cornerRadius: CGFloat { panelTileCornerRadius }

        /// 用不了时圆底、图标、名字各自乘的透明度。各层自己乘,别在整个 `content` 上写 `.opacity`:名字是 `.primary`,在玻璃里按
        /// 加深混合画,视图透明度在浅色下只把它压浅一个固定量,看着还是黑的。能用时字色别带 `.opacity`,`.opacity(1)` 也会让图标
        /// 换成普通混合、比原来浅(06 章决策 116)。
        static let unavailableOpacity = 0.4
        private var layerOpacity: Double { enabled ? 1 : Self.unavailableOpacity }

        var body: some View {
            content
                // 玻璃格,同正在播放卡;悬停 / 按下在玻璃上再叠一层灰,整格跟着微微浮起 / 压下(玻璃自带的交互反馈
                // 收不到:鼠标事件都落在上面那层 TileMouseRouter 上;不激活 App 的面板里 `.interactive()` 玻璃悬停也几乎看不出变化)。
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(stateFillLevel))
                )
                .menuBarPanelCardBackground(cornerRadius: cornerRadius)
                .scaleEffect(reduceMotion ? 1 : stateScale)
                .overlay {
                    // 事件路由盖在最上面一层:整格都是热区,内容那边不用再加 contentShape。编辑布局时不盖:
                    // 拖动和角标归编辑那一层。
                    if !editing {
                        TileMouseRouter(
                            onPrimary: { if enabled { action() } },
                            onSecondary: { if let openQuick { openQuick() } else if enabled { action() } },
                            onPressingChange: { pressing = enabled && $0 },
                            onHoverChange: { hovering = enabled && $0 },
                            toolTip: toolTip)
                    }
                }
                // 跟手:进出都是 0.1 秒上下的缓出、不用弹簧(弹簧要 0.2 秒以上才稳住,还带回弹,指针到了格子还在晃);
                // 按下比悬停更快。
                .animation(.easeOut(duration: 0.1), value: hovering)
                .animation(.easeOut(duration: 0.06), value: pressing)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(title)
                // 开着的格子报「已选中」,跟画面上点亮的那枚图标一致。
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                // 点击全走盖在上面的 AppKit 视图(TileMouseRouter)的鼠标事件,VoiceOver 的「按下」到不了那里:
                // 把主动作和「长按 / 右键」那一下各挂成一个无障碍动作。
                .accessibilityAction { if enabled && !editing { action() } }
                .accessibilityActions {
                    if let openQuick {
                        Button(L10n.t("打开设置"), action: openQuick)
                    }
                }
        }

        /// 悬停提示:灰着的原因,或「长按或右键打开设置」。
        private var toolTip: String? {
            help ?? (openQuick == nil ? nil : L10n.t("长按或右键打开设置"))
        }

        /// 静止 → 悬停 → 按下三档,一档比一档实——默认的 Button + buttonStyle 什么反馈都没给,鼠标放上去看不出
        /// 这一格是可点的。玻璃格本身很浅,叠得太淡(0.05)在亮色下几乎看不出来。
        private var stateFillLevel: Double {
            if pressing { return 0.12 }
            return hovering ? 0.07 : 0
        }

        /// 悬停整格浮起一点、按下压回去一点;开了「减弱动态效果」时不缩放,只留底色变化。
        private var stateScale: CGFloat {
            if pressing { return 0.97 }
            return hovering ? 1.02 : 1
        }

        // 去掉了右上角那个悬停才出现的「⋯」。它本来是"这一格还能长按"的提示,
        // 但用户第一眼是当成一个**可点的按钮**在问它什么意思 —— 一个要靠解释才成立的暗示,
        // 本身就说明它没在做提示该做的事,反倒给格子添了噪音。
        //
        // 可发现性还剩两条:悬停时的 tooltip「长按或右键打开设置」(挂在 TileMouseRouter
        // 那层 NSView 上),以及三个形态格子共有的悬停高亮。真要再补,应该补一个说得明白的
        // 形态(比如首次使用时的一次性提示),而不是把这个符号原样放回来。

        /// 小、中:图标在上、名字在下(同这块面板原来的格子,中号只是宽);大:图标在左上、名字在左下。
        /// 格子尺寸由网格给,这里只排里面的东西。
        @ViewBuilder private var content: some View {
            switch size {
            case .small, .medium, .bar:
                let diameter = PanelTileIcon.diameter(titleHeight: titleHeight)
                VStack(spacing: 5) {
                    iconCircle(diameter, glyph: PanelTileIcon.glyph(16, diameter: diameter))
                    // 报自己排出来的高、按同一片里最高的那个留高(`panelTileTitlesAligned`),名字贴上沿。
                    titleText(size: 11, lines: 2)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: PanelTileTitleHeightPreference.self, value: proxy.size.height)
                            }
                        }
                        .frame(minHeight: titleHeight, alignment: .top)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .large, .wide:
                VStack(alignment: .leading, spacing: 0) {
                    iconCircle(44, glyph: 19)
                    Spacer(minLength: 0)
                    titleText(size: 13, lines: 2)
                        .multilineTextAlignment(.leading)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }

        /// 图标一律画拉丁字形:有些符号会按界面语言换字形(`textformat.size.larger` 在中文里是「大」,`textformat.abc` 是
        /// 「甲乙丙」),放在一排图标里读着像字不像图标。
        private func iconCircle(_ diameter: CGFloat, glyph: CGFloat) -> some View {
            SymbolImage(name: symbol, size: glyph, weight: .semibold)
                .environment(\.locale, Locale(identifier: "en"))
                .accessibilityHidden(true)
                .foregroundStyle(enabled ? AnyShapeStyle(on ? Color.white : Color.secondary)
                                 : AnyShapeStyle((on ? Color.white : Color.secondary).opacity(layerOpacity)))
                .frame(width: diameter, height: diameter)
                .background(
                    Circle().fill(on ? AnyShapeStyle(Color.accentColor)
                                     : AnyShapeStyle(Color(nsColor: .tertiarySystemFill)))
                        .opacity(layerOpacity)
                )
        }

        /// 名字。没有空格的中日文折行会拆开词,只放一行、缩字门槛放宽(见 06 章决策 79);泰文这类按词典断行的先试一行、
        /// 缩到八成还放不下才折行(见 06 章决策 97);带空格的语言按词折。
        @ViewBuilder private func titleText(size fontSize: CGFloat, lines: Int) -> some View {
            if TileTitleWrap.prefersOneLine(title) {
                ViewThatFits(in: .horizontal) {
                    titleLabel(fontSize).lineLimit(1).fixedSize()
                    titleLabel(fontSize * 0.9).lineLimit(1).fixedSize()
                    titleLabel(fontSize * 0.8).lineLimit(1).fixedSize()
                    titleLabel(fontSize).lineLimit(lines).minimumScaleFactor(0.85)
                }
            } else {
                let unbreakable = TileTitleWrap.breaksInsideWords(title)
                titleLabel(fontSize)
                    .lineLimit(unbreakable ? 1 : lines)
                    .minimumScaleFactor(unbreakable ? 0.75 : 0.85)
            }
        }

        private func titleLabel(_ fontSize: CGFloat) -> some View {
            Text(title).font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.primary.opacity(layerOpacity)))
                .multilineTextAlignment(.center)
        }
    }

    // MARK: 编辑布局

    /// 编辑页,照 macOS 控制中心的「编辑控制」:坑位都摆出来(空着的画淡格子,最下面多留一整排),每格左上「−」移除,
    /// 悬停时右下角露出弧形拉手、拖它换尺寸(压到的格子让开;右键也能直接选);拖着格子(或从旁边「可添加」那块拖一格过来)
    /// 对准哪,别的格子就当场让开、往后顺延(`MenuBarPanelLayout.placing`),松手落定;再下面是底栏几项的显隐、「恢复默认」
    /// 和「完成」。「可添加」在旁边另一扇面板里(`galleryBody`)。
    private var editingSection: some View {
        let layout = dragPreview ?? editLayout
        let rows = MenuBarPanelLayout.editingRows(shown: layout, base: dragBase ?? editLayout)
        return VStack(spacing: 9) {
            // 编辑时一直在滚动区里,放得下时也是:拖动中多出一排才变成放不下,那时再换结构的话手上的拖动会被中途丢掉。
            PanelGridScrollArea(contentHeight: Self.grid.height(rows: rows), scroll: editScroll) {
                ZStack(alignment: .topLeading) {
                    ForEach(layout.emptySlots(rows: rows).map { $0.row * MenuBarPanelLayout.columns + $0.column }, id: \.self) { key in
                        // 一个空着的单格一块(一排 6 块):小号盖住 2 块、中号 3 块,看得出格子能落在哪。
                        let frame = CGRect(x: CGFloat(key % MenuBarPanelLayout.columns) * Self.grid.columnStride,
                                           y: CGFloat(key / MenuBarPanelLayout.columns) * Self.grid.rowStride,
                                           width: Self.grid.column, height: Self.grid.rowHeight)
                        PanelEmptyCell()
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                    ForEach(layout.placements, id: \.tile) { p in
                        editableTile(p)
                    }
                }
                .frame(width: Self.grid.width, height: Self.grid.height(rows: rows), alignment: .topLeading)
                .simultaneousGesture(gridResizeGesture)
            }
            footerEditor
        }
        .background {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .global).origin
                Color.clear
                    .onAppear { editOrigin = origin }
                    .onChange(of: origin) { _, now in editOrigin = now }
            }
        }
        // 网格是这一列的第一块:没滚时页面坐标就是网格坐标,滚过之后差滚过去的那一段(`editScroll.viewport.gridPoint`)。
        .coordinateSpace(name: Self.editPageSpace)
        .overlay(alignment: .topLeading) { draggedTileCopy }
        .panelTileTitlesAligned()
        // 点「可添加」加的格子可能落在露出来那一段的下面,滚过去让人看见。等布局按新的排数排完再滚。
        .onChange(of: playback.panelLayout) { old, new in
            guard draggingTile == nil, resizingTile == nil,
                  let added = new.placements.first(where: { !old.contains($0.tile) }) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                editScroll.reveal(Self.grid.frame(added), animated: !reduceMotion)
            }
        }
        .onAppear { PanelEditBridge.shared.galleryDrag = { tile, screen in handleGalleryDrag(tile, screen) } }
        .onDisappear {
            PanelEditBridge.shared.galleryDrag = nil
            editScroll.stop()
        }
    }

    /// 编辑用的布局:此刻用不了的格子(`tileAvailable`:没有触控栏时的「触控栏歌词」、没连 Last.fm 时的「今日收听」)拿掉,
    /// 不画、不占坑位,跟平时那一页看到的一样;写回时放回原位(`updateLayout`)。
    private var editLayout: MenuBarPanelLayout {
        playback.panelLayout.splittingUnavailable(available: tileAvailable).layout
    }

    /// 旁边「可添加」那块拖着一格:屏幕坐标换成页面坐标,跟本面板里拖格子走同一套挤位;nil = 松手。
    private func handleGalleryDrag(_ tile: MenuBarPanelLayout.Tile, _ screen: CGPoint?) {
        guard let screen, let window = PanelEditBridge.shared.mainWindow else {
            endDrag()
            return
        }
        let point = CGPoint(x: screen.x - window.frame.minX - editOrigin.x, y: window.frame.maxY - screen.y - editOrigin.y)
        if draggingTile != tile {
            let size = tile.fitting(.small)
            let frame = Self.grid.size(size)
            beginDrag(tile, size: size, grab: CGSize(width: frame.width / 2, height: frame.height / 2))
        }
        moveDrag(to: point, swap: false)
    }

    /// 编辑时旁边那块「可添加」面板:按显示方式分组(`MenuBarPanelLayout.TileGroup`),点一格放进第一个放得下的空位,
    /// 也能拖进主面板的网格。见 06 章决策 89。
    private var galleryBody: some View {
        let groups = editLayout.addableGroups(available: tileAvailable)
        let footerAddable = playback.panelLayout.addableFooter.filter(footerItemAvailable)
        return VStack(alignment: .leading, spacing: 0) {
            Text(L10n.t("可添加"))
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.top, 12)
            if groups.isEmpty && footerAddable.isEmpty {
                Text(L10n.t("都已添加"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
            // 格子多了比屏幕还高:标题留在上面,分组在里面滚。内边距放在滚动区里面,伸出格子左上角的「+」才不被裁掉。
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(groups, id: \.group) { entry in
                        PanelEditCaption(title: entry.group.panelTitle)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.grid.size(.small).width), spacing: Self.grid.spacing),
                                                 count: MenuBarPanelLayout.columns / MenuBarPanelLayout.Size.small.columns),
                                  alignment: .leading, spacing: Self.grid.spacing) {
                            ForEach(entry.tiles, id: \.self) { tile in
                                addableTile(tile)
                            }
                        }
                    }
                    if !footerAddable.isEmpty {
                        PanelEditCaption(title: L10n.t("底栏"))
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.grid.size(.medium).width), spacing: Self.grid.spacing),
                                                 count: 2),
                                  alignment: .leading, spacing: 10) {
                            ForEach(footerAddable, id: \.self) { item in
                                addableFooterChip(item)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: galleryScrollMaxHeight)
        }
        .frame(width: 336, alignment: .leading)
        .overlay(alignment: .topLeading) { galleryDragCopy }
        .panelTileTitlesAligned()
        // Last.fm 那一项只在连着时能加,判据同底栏;这一份不走主面板的 onAppear,自己取一次。
        .onAppear {
            lastfmStatus = destinationStatus(for: .lastfm, config: .shared, lastfmConnect: .shared,
                                             mirrorInfo: LastfmMirrorStatusWatcher.shared.info,
                                             lastfmBacklog: LastfmMirrorStatusWatcher.shared.scrobbleBacklog, lastfmScrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble)
            discordStatus = destinationStatus(for: .discord, config: .shared, lastfmConnect: .shared, mirrorInfo: nil)
            listenBrainzStatus = destinationStatus(for: .listenBrainz, config: .shared, lastfmConnect: .shared, mirrorInfo: nil,
                                                   lbInfo: ListenBrainzSubmitStatusWatcher.shared.info,
                                                   lbBacklog: ListenBrainzSubmitStatusWatcher.shared.backlog,
                                                   lbSubmitting: FeatureSettingsStore.shared.listenBrainzSubmit)
        }
    }

    /// 「可添加」那块的分组区最高多高:主面板所在屏幕的可用高度减去标题和上下边距,再多就在里面滚。
    private var galleryScrollMaxHeight: CGFloat {
        let screen = PanelEditBridge.shared.mainWindow?.screen ?? NSScreen.main
        return max(200, (screen?.visibleFrame.height ?? 900) - 60)
    }

    /// 在「可添加」那块里拖着的那一格(到了主面板上方由主面板那份画)。
    @ViewBuilder private var galleryDragCopy: some View {
        if let tile = draggingTile {
            let dragAs = tile.fitting(.small)
            let size = Self.grid.size(dragAs)
            tileView(tile)
                .environment(\.panelTileSize, dragAs)
                .environment(\.panelTileEditing, true)
                .frame(width: size.width, height: size.height)
                .scaleEffect(reduceMotion ? 1 : 1.04)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .offset(x: dragPointer.x - size.width / 2, y: dragPointer.y - size.height / 2)
                .allowsHitTesting(false)
        }
    }

    private static let editPageSpace = "panel-edit-page"

    private func editableTile(_ p: MenuBarPanelLayout.Placement) -> some View {
        let frame = Self.grid.frame(p)
        let radius = panelTileCornerRadius
        return PanelEditableTile(
            content: tileView(p.tile)
                .environment(\.panelTileSize, p.size)
                .environment(\.panelTileEditing, true)
                .frame(width: frame.width, height: frame.height),
            cornerRadius: radius,
            resizing: resizingTile == p.tile,
            remove: { updateLayout { $0.remove(p.tile) } },
            // 拉手上只挂一个什么都不做的拖动,挡住下面这一格的挪位置拖动;换尺寸归整块网格那一层(`gridResizeGesture`)。
            resizeGesture: AnyGesture(DragGesture(minimumDistance: 1).map { _ in () }))
            // 拖着的那格在要落的位置留个淡影,跟着指针走的是上面那层 `draggedTileCopy`。
            .opacity(draggingTile == p.tile ? 0.3 : 1)
            .gesture(tileDragGesture(p))
            .actionContextMenu {
                ForEach(p.tile.sizes, id: \.self) { size in
                    Toggle(isOn: Binding(
                        get: { size == p.size },
                        set: { if $0 { updateLayout { $0.resize(p.tile, to: size) } } })) { MenuBlankIconLabel(title: size.panelName) }
                }
                Divider()
                Button(L10n.t("移除"), systemImage: "minus.circle") { updateLayout { $0.remove(p.tile) } }
            }
            .offset(x: frame.minX, y: frame.minY)
    }

    /// 拖网格里的格子:跟着指针的是一份拷贝;对准的坑位压到别的格子就让它们当场让开(同尺寸对齐的两格互换),松手落定。
    private func tileDragGesture(_ p: MenuBarPanelLayout.Placement) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.editPageSpace))
            .onChanged { value in
                guard resizingTile == nil else { return }
                if draggingTile != p.tile {
                    let frame = Self.grid.frame(p)
                    let start = editScroll.viewport.gridPoint(value.startLocation)
                    beginDrag(p.tile, size: p.size, grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY))
                }
                moveDrag(to: value.location, swap: true)
            }
            .onEnded { _ in endDrag() }
    }

    /// 从「可添加」那块拖一格进主面板的网格:按小号拖(没有小号的正在播放卡按加宽),对准哪就塞到哪、别的格子让开;
    /// 拖回网格外面松手就不加。指针换成屏幕坐标交给主面板那份(`PanelEditBridge.galleryDrag`)排。
    private func newTileDragGesture(_ tile: MenuBarPanelLayout.Tile) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                draggingTile = tile
                dragPointer = value.location
                guard let window = PanelEditBridge.shared.galleryWindow else { return }
                let screen = CGPoint(x: window.frame.minX + value.location.x, y: window.frame.maxY - value.location.y)
                PanelEditBridge.shared.galleryDrag?(tile, screen)
            }
            .onEnded { _ in
                draggingTile = nil
                PanelEditBridge.shared.galleryDrag?(tile, nil)
            }
    }

    private func beginDrag(_ tile: MenuBarPanelLayout.Tile, size: MenuBarPanelLayout.Size, grab: CGSize) {
        draggingTile = tile
        dragSize = size
        dragGrab = grab
        dragBase = editLayout
        dragCell = []
    }

    /// 指针到了 `page`(页面坐标):重排,停在滚动区上下边时接着滚,滚一步重排一次。
    private func moveDrag(to page: CGPoint, swap: Bool) {
        dragPointer = page
        updateDragPreview(swap: swap)
        let limit = Self.grid.height(rows: MenuBarPanelLayout.editingRows(shown: dragBase ?? editLayout, base: dragBase ?? editLayout))
        editScroll.follow(pointer: page, limit: limit) { updateDragPreview(swap: swap) }
    }

    /// 指针对准的坑位变了才重算一遍挤好的样子(同一格里晃不重排)。拖到网格下面去了:网格里的格子弹回原位,新格子不加。
    private func updateDragPreview(swap: Bool) {
        guard let tile = draggingTile, let base = dragBase else { return }
        // 指针出了网格左右(还在旁边「可添加」那块上)、或拖到下面去了(滚得动时是底栏上),都算在网格外面(nil)。
        let cell = Self.grid.dragCell(base: base, size: dragSize, page: dragPointer, grab: dragGrab, viewport: editScroll.viewport)
        let key = cell.map { [$0.column, $0.row] } ?? [-1]
        guard key != dragCell else { return }
        dragCell = key
        let preview = base.dragPreview(of: tile, size: dragSize, at: cell, swap: swap)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            dragPreview = preview
        }
    }

    private func endDrag() {
        editScroll.stop()
        if let preview = dragPreview, preview != editLayout {
            updateLayout { $0 = preview }
        }
        draggingTile = nil
        dragBase = nil
        dragPreview = nil
        dragCell = []
    }

    /// 拖右下角拉手换尺寸:指针拉到哪就换到最接近的那一档(`PanelGridGeometry.resizedSize`),拖的同时就换,按住不放能拉大
    /// 也能缩回;压到的格子让开、往后顺延。按开始拉那一刻的布局算:拉大挤开的格子,缩回去时回到原位。
    /// 挂在整块网格上、按按下的位置认是哪一格的拉手,别挂回拉手自己身上:格子换档时里面换了一种画法(小中号 ↔ 大号、
    /// 加宽卡片 ↔ 大号卡片),拉手上的拖动手势会被中途丢掉、连「结束」都不报,一次只能换一档。见 06 章决策 86。
    private var gridResizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.editPageSpace))
            .onChanged { value in
                if resizingTile == nil {
                    guard !resizeMissed, let hit = resizeHandleTile(at: editScroll.viewport.gridPoint(value.startLocation)) else {
                        resizeMissed = true
                        return
                    }
                    resizingTile = hit
                    resizeBase = editLayout
                    resizeStored = AppSettings.shared.menuBarPanelLayout
                }
                guard let tile = resizingTile, let base = resizeBase, let start = base.placement(of: tile) else { return }
                let target = Self.grid.resizedSize(origin: Self.grid.frame(start).origin,
                                                   pointer: editScroll.viewport.gridPoint(value.location),
                                                   allowed: tile.sizes)
                var resized = base
                resized.resize(tile, to: target)
                if resized != editLayout {
                    updateLayout(hiddenFrom: resizeStored) { $0 = resized }
                }
            }
            .onEnded { _ in
                resizingTile = nil
                resizeBase = nil
                resizeStored = nil
                resizeMissed = false
            }
    }

    /// 按在哪一格的拉手上(格子右下角 `PanelResizeCorner.side` 见方那一块,`point` 是网格坐标),没有返回 nil。
    private func resizeHandleTile(at point: CGPoint) -> MenuBarPanelLayout.Tile? {
        Self.grid.resizeHandleTile(at: point, in: editLayout, side: PanelResizeCorner.side)
    }

    /// 拖动中跟着指针走的那一格(网格里的,或从「可添加」拖出来的)。
    @ViewBuilder private var draggedTileCopy: some View {
        if let tile = draggingTile {
            let size = Self.grid.size(dragSize)
            tileView(tile)
                .environment(\.panelTileSize, dragSize)
                .environment(\.panelTileEditing, true)
                .frame(width: size.width, height: size.height)
                .scaleEffect(reduceMotion ? 1 : 1.04)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .offset(x: dragPointer.x - dragGrab.width, y: dragPointer.y - dragGrab.height)
                .allowsHitTesting(false)
        }
    }

    /// 「可添加」里的一格(小号):点一下以小号放进第一个放得下的空位(现有几排都放不下就在最下面新起一排;没有小号的正在播放卡按加宽);
    /// 也能拖进网格,对准哪就塞到哪。
    private func addableTile(_ tile: MenuBarPanelLayout.Tile) -> some View {
        tileView(tile)
            .environment(\.panelTileSize, .small)
            .environment(\.panelTileEditing, true)
            .frame(width: Self.grid.size(.small).width, height: Self.grid.size(.small).height)
            .opacity(draggingTile == tile ? 0.3 : 1)
            .contentShape(Rectangle())
            .onTapGesture { addTile(tile) }
            .gesture(newTileDragGesture(tile))
            .overlay(alignment: .topLeading) {
                PanelEditBadge(symbol: "plus", tint: .accentColor, label: L10n.t("添加")) { addTile(tile) }
                    .offset(x: -4, y: -4)
            }
            .accessibilityAction(named: L10n.t("添加")) { addTile(tile) }
    }

    private func addTile(_ tile: MenuBarPanelLayout.Tile) {
        updateLayout { $0.add(tile, size: .small) }
    }

    /// 编辑页最下面:底栏本身(每项左上「−」移除,左右拖动换顺序;从旁边「可添加」那块加),「恢复默认」「完成」。
    private var footerEditor: some View {
        VStack(spacing: 8) {
            PanelEditCaption(title: L10n.t("底栏"))
            footerEditRow
            HStack {
                // 直接写默认布局,不走 updateLayout:那会把此刻用不了的格子按原位放回去,结果不等于默认。
                Button(L10n.t("恢复默认")) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        AppSettings.shared.menuBarPanelLayout = .default
                    }
                }
                    .disabled(playback.panelLayout == .default)
                Spacer(minLength: 0)
                Button(L10n.t("完成")) { setEditing(false) }
                    .keyboardShortcut(.defaultAction)
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
    }

    /// 编辑时底栏那一排:跟平时一样按顺序摆(多于三项只画图标),每项左上「−」;按住一项左右拖,松手按落点换到那一格。
    /// 存下来的每一项都画(此刻用不了的调淡),换位按存下的全部项算(`moveFooter(_:toPositionOf:)`):底栏满不满按存下的项数算,
    /// 看不见的项也要删得掉。
    private var footerEditRow: some View {
        let items = playback.panelLayout.footer
        let slot = Self.grid.width / CGFloat(max(items.count, 1))
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                // 底栏项是 `.secondary` 字、实色品牌图,在玻璃里按普通混合画,整项 `.opacity` 照常调淡;格子名字那种 `.primary` 不行(06 章决策 116)。
                footerEditChip(item, compact: items.count > 3)
                    .opacity(footerItemAvailable(item) && !MenuBarPanelDebugState.forcesUnavailable ? 1 : 0.45)
                    .frame(width: slot)
                    .offset(x: footerDragItem == item ? footerDragOffset : 0)
                    .zIndex(footerDragItem == item ? 1 : 0)
                    .gesture(DragGesture(minimumDistance: 3)
                        .onChanged { value in
                            footerDragItem = item
                            footerDragOffset = value.translation.width
                        }
                        .onEnded { value in
                            let landed = (CGFloat(index) + 0.5) * slot + value.translation.width
                            let target = min(max(Int(landed / slot), 0), items.count - 1)
                            footerDragItem = nil
                            footerDragOffset = 0
                            guard target != index else { return }
                            updateLayout { $0.moveFooter(item, toPositionOf: items[target]) }
                        })
            }
            if items.isEmpty {
                PanelEmptyCell()
                    .frame(height: 26)
            }
        }
        .frame(width: Self.grid.width)
    }

    private func footerEditChip(_ item: MenuBarPanelLayout.FooterItem, compact: Bool) -> some View {
        HStack(spacing: 4) {
            footerIcon(item)
            if !compact {
                Text(item.panelTitle)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .help(item.panelTitle)
        .overlay(alignment: .topLeading) {
            PanelEditBadge(symbol: "minus", tint: Color(nsColor: .systemGray), label: L10n.t("移除")) {
                updateLayout { $0.removeFooter(item) }
            }
            .offset(x: -3, y: -7)
        }
    }

    /// 底栏那一项的符号;Last.fm 是品牌图。
    @ViewBuilder private func footerIcon(_ item: MenuBarPanelLayout.FooterItem) -> some View {
        if item == .lastfm {
            lastfmBadge(size: 11)
        } else if item == .discord {
            accountIconBadge(.discord, size: 11, cornerRadius: 3)
        } else if item == .listenBrainz {
            accountIconBadge(.listenBrainz, size: 11, cornerRadius: 3)
        } else {
            Image(systemName: item.panelSymbol).font(.system(size: 10.5)).accessibilityHidden(true)
        }
    }

    /// 「可添加」那块里底栏能加的一项:点一下(或「+」)加到底栏最后;底栏满了灰着。
    private func addableFooterChip(_ item: MenuBarPanelLayout.FooterItem) -> some View {
        let full = playback.panelLayout.footer.count >= MenuBarPanelLayout.maxFooterItems
        let dimmed = full || MenuBarPanelDebugState.forcesUnavailable
        return HStack(spacing: 5) {
            footerIcon(item)
            Text(item.panelTitle)
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
        .opacity(dimmed ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture { updateLayout { $0.addFooter(item) } }
        .overlay(alignment: .topLeading) {
            PanelEditBadge(symbol: "plus", tint: .accentColor, label: L10n.t("添加")) { updateLayout { $0.addFooter(item) } }
                .offset(x: -4, y: -6)
        }
        .help(full ? L10n.t("底栏已满") : item.panelTitle)
        .accessibilityAction(named: L10n.t("添加")) { updateLayout { $0.addFooter(item) } }
    }

    private func setEditing(_ on: Bool) {
        if on { setQuickTarget(nil) }
        editing = on
        editScroll.stop()
        // 视图被移走时 SwiftUI 不报拖动结束(按着拉手时按回车「完成」),拖动、换尺寸的中间状态都在这里清掉。
        draggingTile = nil
        dragBase = nil
        dragPreview = nil
        dragCell = []
        resizingTile = nil
        resizeBase = nil
        resizeStored = nil
        resizeMissed = false
        footerDragItem = nil
        footerDragOffset = 0
        MenuBarPanelDebugState.editing = on
        panelLogger.debug("panel editing: \(on, privacy: .public)")
    }

    /// 编辑时改布局:直接写设置,面板这一刻就按新布局排。挪位、加减格子带一小段动画。
    /// 改的是 `editLayout` 那一份,拿掉、放回用不了的格子走 `MenuBarPanelLayout.edited`(设置窗口「面板」组同一个入口)。
    private func updateLayout(hiddenFrom: MenuBarPanelLayout? = nil, _ change: (inout MenuBarPanelLayout) -> Void) {
        let stored = AppSettings.shared.menuBarPanelLayout
        let layout = MenuBarPanelLayout.edited(stored, hiddenFrom: hiddenFrom, available: tileAvailable, change)
        guard layout != stored else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            AppSettings.shared.menuBarPanelLayout = layout
        }
    }

    // MARK: 底栏(低频入口;完整功能在右键菜单里)
    //
    // 摆哪几项、什么顺序由用户在编辑页排(`MenuBarPanelLayout.footer`,默认「设置…」、Last.fm、版本号),最右总是「编辑」。

    /// 底栏此刻摆哪几项:按用户排的顺序;Last.fm、Discord 只在连着(或连过但出了问题)时出现;有没装的新版本时版本号那一格不在
    /// 里面也补在最后 —— 那时它是升级提示,不只是版本号。
    private var shownFooterItems: [MenuBarPanelLayout.FooterItem] {
        var items = playback.panelLayout.footer.filter(footerItemAvailable)
        if pendingUpdate != nil, !items.contains(.version) { items.append(.version) }
        return items
    }

    private var footer: some View {
        let items = shownFooterItems
        // 多于三项一格放不下名字,只画图标,名字进悬停提示。
        let compact = items.count > 3
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                if index > 0 { footerSeparator }
                footerView(item, compact: compact)
            }
            if items.isEmpty { Spacer(minLength: 0) }
            editLayoutButton
        }
    }

    @ViewBuilder private func footerView(_ item: MenuBarPanelLayout.FooterItem, compact: Bool) -> some View {
        switch item {
        case .settings:
            footerButton(item.panelSymbol, L10n.t("设置…"), compact: compact) {
                close()
                AppActions.shared.openSettings?()
            }
        case .lastfm:
            lastfmFooterItem(compact: compact)
        case .version:
            versionFooterItem(compact: compact)
        case .discord:
            discordFooterItem(compact: compact)
        case .listenBrainz:
            listenBrainzFooterItem(compact: compact)
        case .shortcuts:
            footerButton(item.panelSymbol, L10n.t("快捷键"), compact: compact) {
                close()
                AppActions.shared.requestSettings(.tab(.shortcuts))
                AppActions.shared.openSettings?()
            }
        case .website:
            // 同「关于」页那颗「官网」:按界面语言开对应的那一版。
            footerButton(item.panelSymbol, L10n.t("官网"), compact: compact) {
                close()
                ExternalOpener.open(FeedbackLinks.websiteURL(language: L10n.current))
            }
        // 下面四项同右键菜单里那几项,走同一个动作。
        case .whatsNew:
            footerButton(item.panelSymbol, L10n.t("查看本次更新…"), compact: compact) {
                close()
                AppActions.shared.openWhatsNew?()
            }
        case .feedback:
            footerButton(item.panelSymbol, L10n.t("反馈问题…"), compact: compact) {
                close()
                AppMenuActions.reportIssue()
            }
        case .about:
            footerButton(item.panelSymbol, L10n.t("关于 Lyrimuse"), compact: compact) {
                close()
                AppMenuActions.openAbout()
            }
        case .quit:
            footerButton(item.panelSymbol, L10n.t("退出 Lyrimuse"), compact: compact) {
                AppExit.request(.menuQuit)
            }
        }
    }

    /// 底栏最右那颗:进编辑布局。不在「底栏」那几项的显隐里 —— 藏了就没有地方改回来。
    private var editLayoutButton: some View {
        ChipButton(cornerRadius: 11, pressScale: 0.92, action: { setEditing(true) }) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 26)
                .padding(.vertical, 4)
        }
        .help(L10n.t("编辑面板"))
        .accessibilityLabel(L10n.t("编辑面板"))
    }

    /// 右下角那一格:平时是版本号,有未安装的新版本时是升级提示;点了都翻到设置的「软件更新」页(06 章决策 46)。
    ///
    /// 状态来自 `SparkleUpdaterManager.availableUpdate`(Sparkle 委托只记状态、不接管显示,
    /// 见那边注释),开窗时取一次快照。升级提示用强调色 + 下载图标,而不是只换文字——跟
    /// Last.fm 出错那格换橙色三角是同一个理由:颜色和图形一起说"这里有事",一格宽度放不下
    /// 更多字。「已下载」和「有新版本」分开写:自动下载开着时 Sparkle 已经把包拉完,点开是
    /// "重启安装"而不是再等一次下载,文案要对得上用户接下来看到的窗口。
    @ViewBuilder private func versionFooterItem(compact: Bool) -> some View {
        if let update = pendingUpdate {
            footerItem(compact: compact,
                // 两个 L10n.t 分开写:三目塞进 L10n.t 里,文案守卫(parity 脚本 / selftest)扫不到字面量。
                title: String(format: update.downloaded ? L10n.t("%@ 已下载，点按安装") : L10n.t("有新版本 %@"),
                              update.version),
                tint: .accentColor, help: L10n.t("打开软件更新"),
                icon: { Image(systemName: "arrow.down.circle.fill").font(.system(size: 10.5)) }
            ) {
                close()
                // 更新界面在设置窗口的「软件更新」页,跟下面版本号那格同一条路翻过去;页面上已经摆着
                // 查到的版本和「立即更新」。
                AppActions.shared.requestSettings(.softwareUpdate)
                AppActions.shared.openSettings?()
            }
        } else {
            footerItem(compact: compact,
                title: String(format: L10n.t("版本 %@"), SparkleUpdaterManager.appVersionString),
                tint: .secondary, help: L10n.t("打开软件更新"),
                icon: { Image(systemName: "info.circle").font(.system(size: 10.5)) }
            ) {
                close()
                // 一次性信箱把设置窗口直接翻到「软件更新」:那一页就是版本号、检查更新和这一版的更新内容。
                AppActions.shared.requestSettings(.softwareUpdate)
                AppActions.shared.openSettings?()
            }
        }
    }

    /// 底栏几项之间的「·」:三项都没有底色,靠它分开。
    private var footerSeparator: some View {
        Text(verbatim: "·")
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    /// 底栏这一项此刻能不能摆:Last.fm、Discord 只在连着(或连过但出了问题)时有;别的总有。「可添加」也按它列。
    private func footerItemAvailable(_ item: MenuBarPanelLayout.FooterItem) -> Bool {
        switch item {
        case .lastfm: return lastfmFooterVisible
        case .discord: return discordFooterVisible
        case .listenBrainz: return MenuBarPanelLayout.FooterItem.panelShows(listenBrainzStatus)
        default: return true
        }
    }

    /// Discord「正在听」那一项出不出现:开着而且连上了,或连的时候被拒(跟 discordFooterItem 的分支同一个判据)。
    private var discordFooterVisible: Bool {
        MenuBarPanelLayout.FooterItem.panelShows(discordStatus)
    }

    /// Discord「正在听」的连接情况,点了跳设置里的 Discord 那一页。连着画品牌图,被拒换橙色警告(原因进悬停提示),
    /// 同 Last.fm 那一项。
    @ViewBuilder private func discordFooterItem(compact: Bool) -> some View {
        let open = {
            close()
            AppActions.shared.requestSettings(.account(.discord))
            AppActions.shared.openSettings?()
        }
        switch discordStatus {
        case .active(let detail):
            footerItem(compact: compact, title: "Discord", tint: .secondary, help: detail,
                       icon: { accountIconBadge(.discord, size: 11, cornerRadius: 3) }, action: open)
        case .error(let message), .missingCreds(let message), .warning(let message):
            footerItem(compact: compact, title: "Discord", tint: .orange, help: message,
                       icon: { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)) }, action: open)
        case .notConfigured, .disabled, .none:
            EmptyView()
        }
    }

    /// ListenBrainz 的连接情况,点了跳设置里的 ListenBrainz 那一页。连着画品牌图和 @用户名;令牌被拒、待重发积压满 30 分钟时换橙色
    /// 警告(原因进悬停提示),判据跟侧栏 ListenBrainz 那一行同一个(`destinationStatus`,14 章决策 308)。同 Last.fm、Discord 那两项,
    /// 只在连着(或连着出了问题)时出现。
    @ViewBuilder private func listenBrainzFooterItem(compact: Bool) -> some View {
        let user = ConfigStore.shared.listenbrainzUser
        let title = user.isEmpty ? "ListenBrainz" : "@" + user
        let open = {
            close()
            AppActions.shared.requestSettings(.account(.listenBrainz))
            AppActions.shared.openSettings?()
        }
        switch listenBrainzStatus {
        case .active:
            footerItem(compact: compact, title: title, tint: .secondary, help: nil,
                       icon: { accountIconBadge(.listenBrainz, size: 11, cornerRadius: 3) }, action: open)
        case .error(let message), .missingCreds(let message), .warning(let message):
            footerItem(compact: compact, title: title, tint: .orange, help: message,
                       icon: { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)) }, action: open)
        case .notConfigured, .disabled, .none:
            EmptyView()
        }
    }

    /// Last.fm 那一项出不出现(跟 lastfmFooterItem 的分支同一个判据),分隔点跟着它走。
    private var lastfmFooterVisible: Bool {
        MenuBarPanelLayout.FooterItem.panelShows(lastfmStatus)
    }

    /// Last.fm 的连接情况,点了跳设置里的 Last.fm 那一页。
    ///
    /// **只在真的连上(或连过但出了问题)时才出现**:没配过的人底栏就还是两项,不拿一句
    /// "未连接"占着位置 —— 那既不是状态也不是入口,劝人连接是设置里那张卡的事。
    ///
    /// 显示账号名而不是"已连接"三个字:名字本身就说明连上了,而且能一眼看出连的是**哪个**
    /// 账号(多账号切换过的人才知道这有多重要)。回落顺序跟设置页共用 lastfmDisplayName。
    @ViewBuilder private func lastfmFooterItem(compact: Bool) -> some View {
        switch lastfmStatus {
        case .active:
            lastfmButton(tint: .secondary, help: nil, compact: compact) {
                // 必须走 lastfmBadge():那张 PNG 四角是不透明的白,不裁圆角的话深色模式下
                // 就是四个白点。
                lastfmBadge(size: 11)
            }
        case .error(let message), .missingCreds(let message), .warning(let message):
            // 出问题时换成警告图标 + 橙色,而不是只把文字染色 —— 颜色一个人扛不住"这里
            // 出事了"这件事(色弱、以及面板整体本来就是灰调)。具体哪儿出问题交给悬停提示,
            // 这一格宽度放不下一句完整的错误。
            lastfmButton(tint: .orange, help: message, compact: compact) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
            }
        // .disabled 是「功能开关」那一页专用的第四态,destinationStatus 永远不构造它
        // (见 DestinationStatus 定义处),这里只是把 switch 补全。
        case .notConfigured, .disabled, .none:
            EmptyView()
        }
    }

    private func lastfmButton<Icon: View>(tint: Color, help: String?, compact: Bool,
                                          @ViewBuilder icon: @escaping () -> Icon) -> some View {
        let name = lastfmDisplayName(config: .shared)
        return footerItem(compact: compact, title: name.isEmpty ? "Last.fm" : name, tint: tint, help: help,
                          icon: icon) {
            close()
            // 一次性信箱把设置窗口直接翻到 Last.fm 那一页。
            AppActions.shared.requestSettings(.account(.lastfm))
            AppActions.shared.openSettings?()
        }
    }

    private func footerButton(_ symbol: String, _ title: String, compact: Bool,
                              action: @escaping () -> Void) -> some View {
        footerItem(compact: compact, title: title, tint: .secondary, help: nil,
                   icon: { Image(systemName: symbol).font(.system(size: 10.5)) },
                   action: action)
    }

    /// 底栏那一排的通用样式。图标做成 @ViewBuilder 是因为 Last.fm 那一项用的是**品牌图**
    /// (Image(nsImage:))而不是 SF Symbol,不能只收一个符号名。
    /// `compact`:只画图标(底栏多于三项时),名字进悬停提示。
    private func footerItem<Icon: View>(compact: Bool = false, title: String, tint: Color, help: String?,
                                        // @escaping:图标闭包要被 ChipButton 存下来(它带
                                        // @State,是个真正的 View 而不是就地求值的函数)。
                                        @ViewBuilder icon: @escaping () -> Icon,
                                        action: @escaping () -> Void) -> some View {
        // 底栏一格很宽(约 105pt),压下去整格缩 8% 会很晃 —— pressScale 收到 0.97。悬停底是胶囊。
        ChipButton(cornerRadius: 11, pressScale: 0.97, action: action) {
            HStack(spacing: 4) {
                icon()
                if !compact {
                    Text(title)
                        .font(.system(size: 10.5))
                        // 账号名可能很长(底栏一格约 105pt),截断而不是把三项挤歪。
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .modifier(OptionalHelp(text: help ?? (compact ? title : nil)))
        .namedForAccessibility(compact ? title : nil)
    }
}

/// 面板里所有小控件共用的「悬停/按下」反馈。
///
/// 别用 `.buttonStyle(.plain)`:那个样式**什么反馈都不给**,鼠标压上去、按下去画面一动不动,
/// 手感像按在图片上。这类反馈只要有一处缺,那一处就显得"按不动",所以统一成一份。
///
/// @State 必须住在**每个按钮自己**身上(每个按钮各有各的悬停状态),所以是个独立的
/// View 而不是一个 modifier 函数。
private struct ChipButton<Label: View>: View {
    var cornerRadius: CGFloat = 7
    var pressScale: CGFloat = 0.92
    /// 底色的色相。默认 .primary = 中性灰,深浅色模式下自动反过来。
    var tint: Color = .primary
    /// 静息态就带的底色浓度。默认 0 = 只有悬停/按下才现形,次要入口(走带三键、底栏、
    /// 时间轴微调)全走这一档;主动作键给个非 0 值,不悬停也看得出是一颗键。
    var baseLevel: Double = 0
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovering = false

    var body: some View {
        Button(action: action) { label().contentShape(Rectangle()) }
            .buttonStyle(ChipStyle(cornerRadius: cornerRadius, hovering: hovering,
                                   pressScale: pressScale, tint: tint, baseLevel: baseLevel))
            // SwiftUI 的 .onHover 在这个 App 里**非活跃状态下也收得到**(灵动岛悬停展开
            // 就是靠它,而那个窗口同样从不激活 App),所以不必像圆钮块那样自己铺一层
            // activeAlways 的 NSTrackingArea。
            .onHover { hovering = $0 }
    }
}

private struct ChipStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let hovering: Bool
    let pressScale: CGFloat
    var tint: Color = .primary
    var baseLevel: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        // 默认色相是 .primary 的低透明度而不是写死的灰:深浅色模式下自动反过来,不用维护
        // 两套值。悬停/按下的增量在两种色相下是同一份,浓度差因此保持一致。
        let level: Double = baseLevel + (pressed ? 0.14 : (hovering ? 0.07 : 0))
        return configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint.opacity(level))
            )
            // 按下缩一点 —— 悬停给的是"这里可按",按下要给"按到了"。
            .scaleEffect(pressed ? pressScale : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.65),
                       value: pressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - 进度条(播放态外推 / 暂停态冻结,拖动松手才 seek —— 跟灵动岛同一套语义)

/// 独立子视图(性能审计,同灵动岛 NotchScrubber 的拆法):拖动的 @GestureState
/// 和悬停状态在这里自持 —— 挂在面板根视图上的话,拖一次 seek 每个指针事件整面板重估。
/// 时间轴微调那三个控件也住在这里(它们就在进度条下面那行,读的也是同一批值)。
private struct PanelProgressSection: View {
    let anchor: ProgressAnchor?
    let pausedPositionMs: Int?
    let durationMs: Int?
    /// 能不能拖(`PlaybackCoordinator.acceptsSeek`)。由父视图算好传进来,广告开始、结束那一拍这里跟着重算。
    let seekable: Bool
    /// 中间那组「− 歌词 0.0s +」画不画(`LyricsLineDisplay.offersTimelineControls`)。只管画,快捷键、↑ ↓、面板格子不归它管(没有歌词时那几个入口按了本来就不起作用)。
    let showsOffsetControls: Bool
    let trackLyricsOffsetMs: Int
    let lyricsOffsetStepMs: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // 拖进度中手指所在比例;松手才真的 seek。用 @GestureState:手势被取消时自动复位。
    @GestureState private var scrubFraction: Double?
    /// 鼠标在不在进度条上 —— 悬停时把条变粗,跟灵动岛同一套反馈(见 scrubberHeight)。
    @State private var hoveringScrubber = false

    @ViewBuilder var body: some View {
        // 分母是在放那一版的时长,不是锚点自带的目录时长(`ProgressAnchor.shownDurationMs`,05 章决策 186)。
        let playingDurationMs = durationMs
        if let anchor, let total = ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: playingDurationMs),
           anchor.isFrozen {
            // 暂停通知先到、锚点冻住:位置不会动,不挂每 0.5 秒一拍的重画。
            let current = scrubFraction.map { Int($0 * Double(total)) }
                ?? anchor.shownPositionMs(now: Date(), playingDurationMs: playingDurationMs)
            progressBar(currentMs: current, durationMs: total)
        } else if let anchor, let total = ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: playingDurationMs) {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let current = scrubFraction.map { Int($0 * Double(total)) }
                    ?? anchor.shownPositionMs(now: context.date, playingDurationMs: playingDurationMs)
                progressBar(currentMs: current, durationMs: total)
            }
        } else if let paused = pausedPositionMs,
                  let duration = durationMs, duration > 0 {
            let current = scrubFraction.map { Int($0 * Double(duration)) } ?? paused
            progressBar(currentMs: current, durationMs: duration)
        }
    }

    private func progressBar(currentMs: Int, durationMs: Int) -> some View {
        let fraction = min(max(Double(currentMs) / Double(durationMs), 0), 1)
        return VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(nsColor: .tertiarySystemFill))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(4, geo.size.width * fraction))
                }
                // 变粗只发生在**外层那个恒高的槽**里(下面 .frame(height: 14)),垂直居中、
                // 布局上一分不多占——高度若直接参与布局,悬停那 2pt 会把时间行和三个播放键
                // 整块往下推一下。
                .frame(height: scrubberHeight)
                .frame(maxHeight: .infinity)
                // reduceMotion 下仍然变粗 —— 那是功能反馈(告诉你这条能拖),不是装饰,
                // 只是不补间。跟灵动岛用同一条弹簧参数。
                .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.7),
                           value: scrubberHeight)
                .contentShape(Rectangle())
                .onHover { hoveringScrubber = $0 }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($scrubFraction) { value, state, _ in
                            // state 只有**这次手势第一帧**才是 nil(@GestureState 的初始值),
                            // 拿它当"刚按下"的边沿信号给一次触觉;放 onChanged 里会每帧都震。
                            // 跟灵动岛的进度条同一个做法。
                            if state == nil {
                                NSHapticFeedbackManager.defaultPerformer.perform(
                                    .alignment, performanceTime: .now)
                            }
                            state = min(max(value.location.x / geo.size.width, 0), 1)
                        }
                        .onEnded { value in
                            let f = min(max(value.location.x / geo.size.width, 0), 1)
                            PlaybackCoordinator.shared.seek(toMs: Int(f * Double(durationMs)))
                        }
                )
                // 播放器不吃外部跳转指令(Amazon Music)、或者在放广告时只显示、不能拖,见 `PlaybackCoordinator.acceptsSeek`。
                .allowsHitTesting(seekable)
            }
            .frame(height: 14)
            .overlay {
                PlaybackProgressAccessibility(durationMs: durationMs, seekable: seekable) { currentMs }
                    .allowsHitTesting(false)
            }
            HStack {
                Text(Self.mmss(currentMs))
                Spacer()
                // 不画时照样占着原来那么大:这一行的行高是它撑起来的,拿掉卡片会变矮。
                if showsOffsetControls { offsetControls } else { offsetControls.hidden() }
                Spacer()
                Text("-" + Self.mmss(max(0, durationMs - currentMs)))
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 歌词时间轴微调(从右键菜单搬进来,用户点的 A)

    /// 歌词早了/晚了半秒时就地校准。右键菜单里还有一个子菜单入口。
    ///
    /// 搬进来的理由是**连点**:这是全 App 最典型的"边听边调" —— 对不上时往往要连点两三下
    /// 才贴合,而 NSMenu 点一下就整个关掉,调三次要开三次菜单、每次还要再进一层子菜单。
    /// 面板不会因为点了按钮而关,可以连着点到满意为止。
    ///
    /// 位置在进度条下面那一行的正中间:那一行只有左右两个时间数字、中间一大片空着,
    /// 是白捡的位置(整张卡片一点没变高);而且那一行的主题本来就是"时间",歌词时间轴是
    /// 时间的一种,摆这儿不突兀。
    private var offsetControls: some View {
        HStack(spacing: 3) {
            // 左减右加 —— 跟中间那个带符号的数字对齐:点右边数字变大,点左边变小。
            // 「正的步长 = 提前」这条口径不在这里定义,跟菜单里的偏移行(`MenuStepperRowView.lyricsOffset`)、
            // 设置页那个 Stepper(▲ = 提前)是同一条。
            //
            // 左右分工按这一行的参照系来定:这一行左右夹着 1:02 / -5:28 两个播放时间,
            // 读者的参照系是播放器——右 = 往前 = 赶快一点。
            //
            // 用 ± 而不是圆箭头或 Apple 的「快退/快进 15 秒」符号(gobackward/goforward):那些在这个位置
            // 容易被读成"调播放进度",± 没有方向隐喻,只说"把这个数字调大/调小"。
            offsetButton("minus", help: nudgeHelp(L10n.t("延后"))) {
                _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: -lyricsOffsetStepMs)
            }
            // 中间这一格必须带「歌词」这个**词**:这一整行左右夹着两个播放时间,两颗按钮夹一个图标在这个
            // 语境里怎么看都像"快退/快进",容易误读成调播放进度,得有个词把它跟播放进度切开。
            //
            // 定宽 64pt:实测最宽的形态是英文两位数负值 "Lyrics -12.5s" = 60.9pt(9.5pt
            // 等宽数字)。不定宽的话两颗按钮会随数值长短左右跳。
            // 调过就换强调色:这首被单独调过,一眼看得出来。
            // 「歌词」这个词在有的语言里长(印地语、越南语),放不下时缩字,别截掉后面的数值。
            Text(offsetText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(trackLyricsOffsetMs != 0 ? AnyShapeStyle(Color.accentColor)
                                                          : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                .frame(width: 64)
                // 只有真调过才让它变成「归零」按钮 —— 已经是 0 时点了什么都不会发生,
                // 那种按钮比没有更糟(跟右键菜单里「重置」按需出现同一个道理)。
                .modifier(TapToReset(enabled: trackLyricsOffsetMs != 0) {
                    PlaybackCoordinator.shared.resetLyricsOffset()
                })
            offsetButton("plus", help: nudgeHelp(L10n.t("提前"))) {
                _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: lyricsOffsetStepMs)
            }
        }
    }

    /// 「歌词 +0.5s」/「歌词 0.0s」。
    ///
    /// 值是**这首歌**那一部分(trackLyricsOffsetMs),不含设置里的全局基准 —— 跟右键菜单
    /// 标题同一个理由:显示总和的话,点了「归零」却只回到全局基准,数字跟操作对不上。
    /// 符号走现成的 AppSettings.signedSeconds(它就是给"双向调整"这类地方准备的),免得
    /// 步长设成 0.15s 时这里和别处四舍五入出不同的数。
    private var offsetText: String {
        "\(L10n.t("歌词")) \(AppSettings.signedSeconds(ms: trackLyricsOffsetMs))s"
    }

    private func nudgeHelp(_ verb: String) -> String {
        "\(verb) \(AppSettings.stepSeconds(ms: lyricsOffsetStepMs))"
    }

    private func offsetButton(_ symbol: String, help: String,
                              action: @escaping () -> Void) -> some View {
        // 16×14,悬停底是小圆(圆角 7)。
        // 尺寸保持原样:这一行的行高就是被这 14pt 撑起来的,动了会连带改卡片高度。
        ChipButton(cornerRadius: 7, pressScale: 0.88, action: action) {
            Image(systemName: symbol)
                // semibold 而不是 medium:± 很细,minus 更是只有一根
                // 横杠,再轻就读成一条分隔线而不是按钮了。
                .font(.system(size: 10, weight: .semibold))
                // 比两边的时间数字略实一点:它们是读数,这两个是能按的。
                .foregroundStyle(Color.primary.opacity(0.7))
                .frame(width: 16, height: 14)
        }
        .iconButtonName(help)
    }

    /// 「够条件时才变成可点的归零按钮」。写成 modifier 是因为 SwiftUI 里 if/else 两个分支
    /// 会被当成**两个不同身份**的视图,数值跨过 0 的那一下会整块重建、文字闪一下;
    /// 这样只换手势、视图身份不变。
    private struct TapToReset: ViewModifier {
        let enabled: Bool
        let action: () -> Void
        @State private var hovering = false

        func body(content: Content) -> some View {
            content
                // 能归零时悬停垫一层淡底,深浅同 SettingsGlassHoverButtonStyle。
                .background(Capsule().fill(Color.primary.opacity(enabled && hovering ? 0.06 : 0)))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .contentShape(Rectangle())
                .onTapGesture { if enabled { action() } }
                .modifier(OptionalHelp(text: enabled ? L10n.t("点按归零") : nil))
                .keyboardPressable(enabled, action: action)
                .accessibilityAddTraits(enabled ? .isButton : [])
                .accessibilityAction { if enabled { action() } }
        }
    }

    /// 静止 4pt → 悬停 6pt → 拖动中 7pt。槽高恒为 14pt(见调用点),所以这三档都不动布局。
    private var scrubberHeight: CGFloat {
        if scrubFraction != nil { return 7 }
        return hoveringScrubber ? 6 : 4
    }

    private static func mmss(_ ms: Int) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
