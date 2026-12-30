import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

private let overlayLogger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "overlay")

// 文件级常量(不挂在 @MainActor 类上),避免 Timer 的 @Sendable 闭包里引用
// MainActor-isolated static let 触发并发检查警告。
// 位置存**顶边**("x,顶边y" 字符串),不存 AppKit 的左下角 origin:updateHeight 是"顶边固定、
// 向下增高"的,内容一变高 origin.y 就跟着变小;存 origin 的话,下次启动窗口按默认高度 120 重建、
// 把那个 origin.y 当左下角还原,顶边就落到(存的时候的顶边 − (存的时候的高度 − 120)),悬浮窗每次
// 重启都往下漂一截(漂多少等于上次那份内容比默认高多少),而且会累积。
//
// 顶边是这个窗口真正稳定的锚:updateHeight 固定的是它,用户拖窗口时看的也是它。存顶边之后
// 高度怎么变都不影响还原结果。
private let overlayPositionKey = "np:overlayPositionTop" // "x,顶边y" 字符串
// 旧键只读不写,给一次性迁移用(见 savedAnchor)。
private let overlayPositionLegacyOriginKey = "np:overlayPositionOrigin" // 旧:"x,左下角y"
// 存位置那一刻控制排在卡片下方(true)还是上方。跟顶边一起才定得出卡片在哪:同一个窗口顶边,
// 翻没翻对应两个差一个槽位的卡片位置。没存过时按窗口顶边推,见 savedControlsBelow。
private let overlayControlsBelowKey = "np:overlayControlsBelowCard"
// isVisible 的持久化在 AppSettings.classicOverlayEnabled(详见 setVisible(_:) 和 AppSettings.init()
// 里的迁移注释),这里没有自己的 visible key。
// "解锁「锁定位置」后长按才能拖动"的手势提示:只在解锁这一刻、且这台机器从没显示过一次时,在悬浮窗
// 本身短暂弹一条——用户真正需要它的时刻是已经解锁、站在悬浮窗前面想拖却拖不动;只提醒一次,不是每次
// 解锁都刷一遍存在感。
private let hasShownDragHintKey = "np:hasShownOverlayDragHint"
// 高度是初始/最小值,换行需要更多行时由 updateHeight 动态调整,不会比这个更矮。宽度
// 在 AppSettings.overlayWidth 里(可在设置里调,默认 488),真正装不下的长行按「长句处理」换行或滚动,
// 不单靠"更宽"兜底。
private let overlayDefaultHeight: CGFloat = 120

// 拥有悬浮窗面板 + SwiftUI 内容 + 拖拽位置持久化。位置存 UserDefaults(裸可执行文件也能
// 跨进程重启正确持久化,不需要 .app 包)。ObservableObject 让菜单栏菜单
// 直接观察 .shared 就能反映"是否显示/是否锁定位置"这两个状态,不用绕经 AppDelegate。
// OverlayChromeSource 要的属性和回调它本来就全有(见下面 isHoveringForControls 一组),写上
// conformance 只是把这层契约显式化 —— 好让**同一份** LyricsOverlayView 也能装进设置页的编辑台
// (那边用不建窗的 OverlayPreviewChrome)。同 NotchLyricsWindowController 对 NotchChromeSource 的处理。
@MainActor
final class LyricsOverlayWindowController: NSWindowController, ObservableObject, OverlayChromeSource {
    /// 见 `OverlayChromeSource.isSurfaceVisible`。默认 true:宁可多跑,不能把看得见的窗口停表。
    @Published private(set) var isSurfaceVisible = true
    /// 窗口摆没摆出来:orderFront 之前置真、orderOut 之后置假,`OverlayPlayback` 按它停发换句(`SurfaceFeedGate`)。
    private let surfaceFeed = SurfaceFeedGate()
    var feedGate: SurfaceFeedGate? { surfaceFeed }
    private var occlusionObserver: NSObjectProtocol?
    private var screenLockObserver: AnyCancellable?
    private var screenLockVeil: AnyCancellable?

    /// orderOut 之后系统不一定补发遮挡通知,显隐那一处自己也调一次。刚 orderFront 那一拍 occlusionState
    /// 可能还是「不可见」,那时先记成看不见,窗口真正上屏时系统会发遮挡变化通知,这里再翻回来。
    /// 「悬停时淡化」淡到 0 时同样算看不见:填色、滚动、彩虹停表,换句照常。
    private func refreshSurfaceVisible() {
        guard let window else { return }
        let visible = window.isVisible && window.occlusionState.contains(.visible) && fadeOpacity > 0
        if isSurfaceVisible != visible { isSurfaceVisible = visible }
    }
    static let shared = LyricsOverlayWindowController()
    /// 窗口位置存在哪几个键里(`debug/checkpoint` 记它们)。
    static let placementKeys = [overlayPositionKey, overlayPositionLegacyOriginKey, overlayControlsBelowKey]

    // 真值在 AppSettings.classicOverlayEnabled,这里只是它的镜像(菜单栏/悬浮窗本身要观察
    // 这个 @Published)。只能经 setVisible(_:) 改,那是打开/关闭的唯一入口。
    @Published private(set) var isVisible: Bool = AppSettings.shared.classicOverlayEnabled
    // 跟 isVisible 一样,真值在 AppSettings(lockPosition),这里只是镜像 —— 必须从那份
    // 持久化值起步,不能硬编码 false:AppDelegate 启动时补的那句 setLocked(settings.lockPosition)
    // 包在 `if settings.classicOverlayEnabled` 里,用户上次"锁定着、但把桌面悬浮歌词关掉"退出的话
    // 那句不执行,之后再从设置里打开悬浮歌词,控制器就带着未锁定建出来:设置页显示"已锁定"、菜单栏
    // 显示"未锁定",而 handleMouseEvent 用的就是这个镜像,窗口实际能被长按拖走。
    @Published private(set) var isPositionLocked: Bool = AppSettings.shared.lockPosition
    // "暂停/无播放时自动隐藏"这个开关本身——跟 isVisible(用户手动的显示/隐藏偏好)是
    // 两个独立维度,见 updateActualVisibility() 的组合逻辑,不能互相覆盖对方的语义。
    // 初值直接读设置(同 isVisible),不靠 AppDelegate 在同一拍补齐:任何先构造 `.shared` 的路径
    // 都会先按初值把窗口摆出来,初值不对就会闪一下。
    @Published private(set) var hideWhenNotPlaying: Bool = AppSettings.shared.hideWhenNotPlaying
    /// 「纯音乐/无歌词时隐藏」开着、这首没有歌词(`NoLyricsAutoHide.hides`),由 noLyricsObserver 写入。
    private var hiddenForNoLyrics = false
    /// 「广告时隐藏」开着、这一刻在放广告(`isCurrentTrackAdBreak`),由 adObserver 写入。
    private var hiddenForAd = false
    /// 「全屏时隐藏」开着、窗口所在屏幕的当前 Space 是全屏 App(`OverlayVisibility.fullScreenHides`),
    /// 由 applyFullScreenCover / refreshFullScreenCover 写入。
    private var coveredByFullScreen = false
    /// 「全屏时隐藏」和抬层的三个输入,存订阅收到的值:换屏时重算要用,别回读 AppSettings / 监视器(willSet 坑)。
    private var fullScreenHideEnabled = false
    private var fullScreenDisplays: Set<String> = []
    private var borderlessLayers: [String: Int] = [:]

    private var moveObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    /// "现在这个落点是借来的" —— 用户存的位置在当前显示器配置下一块屏都看不见(窗口停在
    /// 已经拔掉/已经休眠的那块外接屏上),只好临时借主屏显示。
    ///
    /// 为真期间 `scheduleSavePosition(_:)` **不写盘**:否则拔屏/息屏这一下就把用户拖出来的位置
    /// 永久改写成主屏坐标,外接屏插回来也回不去了。那块屏回来时
    /// reconcilePlacementWithScreens() 按盘上的锚点把窗口送回去、清掉这个标记;用户自己拖过
    /// 窗口也清(拖动是新的、明确的意图,见 finishArmedDrag)。
    private var isBorrowingScreen = false

    /// 一次"存位置"的来源。必须区分,因为**「锁定位置」开着时用户根本挪不动窗口**——长按拖动、
    /// 拖边改宽整套停用(`handleMouseEvent` 在锁定时只认 .mouseMoved 和点"解锁")。那种状态下收到的
    /// `didMove` 只可能来自我们自己、或者**系统**:显示器消失时 macOS 会自行把窗口搬到剩下那块屏。
    /// 把系统的这一次搬家当成用户意图存进锚点,就等于让一次息屏永久改写用户拖好的位置。
    ///
    /// `programmaticResize`(换行变高 / 宽度滑杆)不受这条限制:变高守恒锚点(x + 顶边都不动),
    /// 改宽是用户自己在设置里拖的、本来就该记住。
    private enum PositionSaveSource { case windowMoved, programmaticResize }
    private var moveDebounceTimer: Timer?
    private var isPlayingObserver: AnyCancellable?
    private var noLyricsObserver: AnyCancellable?
    private var adObserver: AnyCancellable?
    private var fullScreenObserver: AnyCancellable?
    private var windowScreenObserver: NSObjectProtocol?
    /// 切桌面后窗口不在当前桌面时重新摆出来(05 章决策 188)。单例常驻,不摘。
    private var spaceGuard: SpaceMembershipGuard?
    private var shadowObserver: AnyCancellable?
    private var appearanceObserver: AnyCancellable?
    private var placementModeObserver: AnyCancellable?
    private var showHoverControlsObserver: AnyCancellable?
    private var hoverControlsTriggerObserver: AnyCancellable?
    /// 位置模式。真值在 `AppSettings.overlayPlacementMode`,这里是订阅
    /// 来的镜像 —— 高度增长方向 / 热区换算 / 拖动闸 / 插拔屏对账每次都要读,不能每次去碰单例。
    /// 预设模式下位置由 `OverlayPlacement.presetFrame` 按**窗口所在那块屏**推导:切模式、宽度变、
    /// 屏幕或 Dock 变都重算;用户拖不动它(见 `armDragIfStillPressed`),要挪就切回「自由」。
    private var placementMode: OverlayPlacementMode = AppSettings.shared.overlayPlacementMode
    /// 视图最近一次上报的内容高度(`updateHeight` 收到的原值)。「底部居中」下内容贴着窗口底边放,
    /// 热区换算要用它算内容块离窗口顶边多远(`OverlayControlHitTest.contentTopInset`);贴顶时用不着。
    private var lastContentHeight: CGFloat = 0
    /// 控制排该不该画在卡片**下方**(而不是常规的上方)。「顶部居中」预设恒真;「自由」模式下
    /// 由 `recomputeControlsBelowCard()` 按卡片位置算——卡片上方放不下整个槽位(会伸进可见区顶边
    /// 以上,被真实菜单栏挡住,层级比这个 `.floating` 悬浮窗高,盖住的部分既看不见也点不到)时才
    /// 翻面,让卡片本身能贴到可见区顶边、控制排仍留在够得着的地方。见 `recomputeControlsBelowCard()` 头注。
    @Published private(set) var controlsBelowCard = false {
        didSet { if controlsBelowCard != oldValue { awaitFlippedLayout() } }
    }
    /// 悬停时露不露出那排播放控制按钮——真值在 `AppSettings.overlayShowHoverControls`
    /// (设置页「行为」的「悬停时显示播放控制」写它;⚙ 菜单不放这一项,见 04 章决策 60),这里是**滞后**
    /// 生效的镜像:控制排此刻正显示着(指针悬停中)的时候关掉这个开关,不会把控制排从指针底下当场
    /// 抽走,等这次悬停结束(指针移开、控制排自然收起)才把新值应用进来,下一次悬停就不再露出;
    /// 新值到达时若已经不在悬停中,照常立即生效。悬停中来的新值先记进 `pendingShowHoverControls`,由
    /// `isHoveringForControls` 的 `didSet` 在悬停结束那一刻取用。
    @Published private(set) var showHoverControls = AppSettings.shared.overlayShowHoverControls
    private var pendingShowHoverControls: Bool?
    /// 「播放控制触发区域」的镜像,改了当场生效。
    private var hoverControlsTrigger = AppSettings.shared.overlayHoverControlsTrigger

    // MARK: - 点击穿透 + 悬停热区 + 长按拖动
    //
    // 解锁状态下 window.ignoresMouseEvents 常年为 true(背景对任何单击都真穿透到下层
    // App/桌面),原生 NSView 命中测试/事件分发对这个窗口完全失效,包括 .onHover——
    // 所以悬停检测、长按判定、拖动本身,统统用鼠标监听器在"事件旁边"观察鼠标
    // 位置/按键状态自己算,不依赖窗口原生收到事件。global+local 两个监听器都装、共用
    // 同一个处理函数:鼠标在窗口外(穿透去的背景区域)时只有 global 能看到;一旦移进
    // 需要接管点击的地方(按钮、歌词文字、可拖的边)、ignoresMouseEvents 被临时收回 false,
    // 窗口就开始"本地"收到事件,这时只有 local 能看到——单独装 global 会在这个切换点彻底
    // 看不到"什么时候移出热区"。播放控制按钮胶囊的矩形由 LyricsOverlayView 通过
    // GeometryReader 汇报上来(controlsHotZoneLocal)。
    ///
    /// 判据不是"指针在窗口里",而是落在 `chromeHoverZoneLocal` 里 —— 歌词文字矩形 ∪ 控制排,
    /// 取包围盒。为什么必须把控制排也并进来(只认歌词的话按钮从此点不到)见
    /// `OverlayControlHitTest.chromeHoverZone`。这块包围盒只用于**退出**判定;还没露出来时的
    /// **进入**判定只认歌词文字矩形,见 `OverlayControlHitTest.chromeHoverHit`。
    /// 「播放控制触发区域」选「仅按钮」时进入和退出都只认控制排那一块(锁定时也是同一块),见 `controlsHoverHit`。
    @Published private(set) var isHoveringForControls: Bool = false {
        didSet {
            // 「悬停时显示播放控制」关掉这一下要**滞后**生效,见 `showHoverControls` 声明处注释——
            // 这里只认"从悬停变成没悬停"这一次跳变,把攒着的新值放进去。
            guard oldValue, !isHoveringForControls, let pending = pendingShowHoverControls else { return }
            pendingShowHoverControls = nil
            showHoverControls = pending
        }
    }
    /// 指针是否在「悬停时淡化」的触发范围里(`OverlayHoverFade.isHovering`):有背景时是整张卡片,背景透明时只有歌词文字。
    /// 只给淡化用:接不接住点击、控制排、调字号都按歌词文字另判,别拿它去喂。
    @Published private(set) var isHoveringFadeZone: Bool = false
    /// 整窗内容此刻的不透明度(跟 `LyricsOverlayView.hoverFadeOpacity` 同一个函数),1 = 没淡。管窗口阴影和停表。
    private var fadeOpacity: Double = 1
    private var fadeObserver: AnyCancellable?
    /// `AppSettings.backgroundIsVisible` 的镜像,由 shadowObserver 写入。
    private var backgroundVisible = AppSettings.shared.backgroundIsVisible
    private var shadowRestoreTimer: Timer?
    /// 上次判淡化时卡片摆在哪儿,`refreshFadeAfterMove` 比着它看窗口挪没挪。
    private var fadeJudgedPlacement: OverlayFadePlacement?
    /// 控制排换了边、视图还没按新布局上报矩形:手里的文字和卡片矩形差一格,这时别判。
    private var awaitingFlippedLayout = false
    private var flippedLayoutTimeout: DispatchWorkItem?
    private static let flippedLayoutWait: TimeInterval = 0.5
    /// 刚锁定 / 解锁的那一小段:等新按钮的矩形,同一处的连击接着接住、不派给换上来的按钮。
    private var lockSwitch = OverlayLockSwitch()
    /// 连击断了之后按指针此刻的位置重判一次,该放回穿透就放回。
    private var lockSwitchTimer: Timer?
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// 摆出来时已经该淡着:先整窗藏住,等淡入淡出走完再露(见 `holdUntilFaded`)。
    private var fadeHoldTimer: Timer?
    /// 指针是否压在**控制排本身**上(未锁定时是播放控制胶囊,锁定时是那颗解锁按钮)。
    /// 只给"要不要冻住控制排的横向落点"用 —— 见 `OverlayControlsSidePin`。判据分两截:
    /// 未锁定时用整条胶囊的热区(`controlsHotZoneLocal`,含胶囊内边距,比按钮并集大一圈,
    /// 指针在两颗按钮的缝里也算),锁定时那条热区不上报(`ControlsFramePreferenceKey`
    /// 只挂在播放控制排那一支上),退回按钮矩形本身 —— 锁定态那一格只有解锁一颗按钮,
    /// 用它自己的矩形足够。
    @Published private(set) var isHoveringControlPill: Bool = false
    /// 指针此刻压在**哪一颗**按钮上(nil = 不在任何一颗上)。只给 View 画悬停高亮用 ——
    /// 判据在 `OverlayControlHitTest.hoveredControl`(含"指针得在窗口里""锁定态只认解锁键"
    /// 两道闸,那边有 selftest)。
    ///
    /// 为什么不是 View 自己 `.onHover`:窗口常年 `ignoresMouseEvents = true`,SwiftUI 一个
    /// 鼠标事件都收不到(同这一排按钮的点击为什么要由控制器按矩形分发,见 iconButton 头注)。
    /// 值直接取自 `.mouseMoved` 分支里**本来就要算的那一次**命中测试,不额外多一次。
    @Published private(set) var hoveredControl: OverlayControlID?
    // 长按拖动是否已经"武装"(用于 View 层画一圈高亮提示"现在可以拖了")。
    @Published private(set) var isDragArmed: Bool = false
    /// 「调整宽度」模式:控制排那颗键开 / 关。开着时拖窗口左右边缘改宽度(`OverlayWidthDrag`),
    /// 背景透明时视图用虚线框出窗口边界,控制排一直露着。不持久化;锁定、窗口藏起来、
    /// 关掉「悬停时显示播放控制」都会退出(见 `setAdjustingWidth`)。
    @Published private(set) var isAdjustingWidth = false
    /// 正在拖的那一下:哪条边、按下时指针的 x、按下时的窗口 frame。
    private var widthDrag: (edge: OverlayWidthDrag.Edge, startX: CGFloat, startFrame: NSRect)?
    /// 指针停在可拖的边上时,窗口临时收回点击穿透(`ignoresMouseEvents = false`)、换成左右
    /// 箭头光标 —— 这样按下那一下直接落在窗口上,不会先漏给下层 App。离开边缘 / 拖完 /
    /// 退出模式都要还原,统一走 `releaseEdgeCapture`。
    private var edgeCaptured = false
    private var edgeCursorTimer: Timer?
    // 见 hasShownDragHintKey 处的注释——只在第一次解锁时短暂为 true,几秒后自动收回。
    @Published private(set) var showDragHint: Bool = false
    /// 通用瞬态提示(全局快捷键的操作回声)。见 flashTransientHint。
    @Published private(set) var transientHint: String?
    /// 预设模式下想拖窗口被拒:控制排槽位换成一条「🔒 已固定为「底部居中」…」胶囊(跟播放控制排
    /// 同底、等高、多一整句话),同时歌词卡左右抖一下(计数 +1,视图挂 `OverlayRejectShake`)。只在卡片
    /// 里闪一行 caption 小字(`transientHint` 那条路)太不醒目 —— 31pt 的歌词旁边一行 12pt 的字等于没有。
    @Published private(set) var placementLockNotice: String?
    @Published private(set) var placementLockShakeTick = 0
    private var placementLockNoticeTimer: Timer?

    /// 播放控制排刚露出来(见 OverlayChromeSource)。真窗口这一下要重读「喜欢」——理由和
    /// 时机全在 LyricsOverlayView 那个 .onChange(of: controlsVisible) 的注释里。
    func controlsDidBecomeVisible() {
        PlaybackCoordinator.shared.refreshFavorited()
    }

    /// 控制排相关的悬停态清零。四处"这套手势整个用不上了"的收尾(锁定/窗口隐藏/卸监听器/
    /// 关掉划过让开)共用同一份口径:分散写的话每加一个悬停量就得挨个改四处,漏一处就会留下一份
    /// 陈旧的值(陈旧的 `hoveredControl` 就是"控制排都藏起来了,某颗按钮底下还亮着一圈高亮")。
    /// `isHoveringFadeZone` 不并进来:那四处对它的处理本来就各不相同(setLocked 压根不碰它)。
    ///
    /// 按钮和歌词文字两处收回的点击穿透也在这里还原。
    private func clearControlsHoverState() {
        clearHoveredControls()
        lockSwitch.release()
        setControlCapture(false)
        setLyricsCapture(false)
    }

    private func clearHoveredControls() {
        if isHoveringForControls { isHoveringForControls = false }
        if isHoveringControlPill { isHoveringControlPill = false }
        if hoveredControl != nil { hoveredControl = nil }
    }

    /// `debug/overlay-controls` 当作指针停在控制排上:不动真鼠标也能截到悬停时的样子。开着时不认真鼠标(整段跳过
    /// `handleMouseEvent`,点击照常穿透),120 秒后自己收起。
    private var debugControlsTimer: Timer?

    /// `debug/overlay-hover?at=`:当作指针停在这一点(屏幕坐标),nil = 认真鼠标。走跟真鼠标同一条判定;开着时不认真鼠标,
    /// 也不真的收回点击穿透(接管状态照记,`debug/state` 看得到),用户照常点得到下层。120 秒后自己收起。
    private var debugPointer: NSPoint?
    private var debugPointerTimer: Timer?

    /// 判悬停用的指针位置。
    private var pointerLocation: NSPoint { debugPointer ?? NSEvent.mouseLocation }

    /// 窗口建出来没有。关着时要不要碰 `.shared` 看它:一读 `.shared` 就会建出窗口。
    private(set) static var isCreated = false

    /// 最近一次从监听器收到的鼠标移动:指针在哪、哪个监听器收到的。只在调试深链开着时记,`debug/state` 拿它跟指针真位置比。
    private var lastMouseMove: (location: NSPoint, local: Bool, time: CFTimeInterval)?

    /// `keep`:不先清掉悬停态,当作指针从上一个点直接移过来(要验「已经露着」时怎么判用它)。
    func setDebugPointer(_ spot: LyrimuseDeepLink.OverlayHoverSpot?, keep: Bool = false) {
        guard spot != nil || debugPointer != nil else { return }
        if debugDragging { finishArmedDrag() }
        debugPointerTimer?.invalidate()
        debugPointerTimer = nil
        debugPointer = nil
        if !keep { clearControlsHoverState() }
        guard let spot, let window, let point = debugPoint(spot, in: baseFrame(of: window)) else {
            if spot != nil { overlayLogger.notice("[overlay] debug pointer: that spot has no reported rect") }
            handleMouseEvent(type: .mouseMoved)
            return
        }
        debugPointer = point
        handleMouseEvent(type: .mouseMoved)
        debugPointerTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.setDebugPointer(nil) }
        }
    }

    private func debugPoint(_ spot: LyrimuseDeepLink.OverlayHoverSpot, in frame: NSRect) -> NSPoint? {
        func onScreen(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: frame.minX + x, y: frame.minY + y) }
        switch spot {
        case .text: return lyricsHotZoneLocal.map { onScreen($0.midX, $0.midY) }
        case .left:
            guard let card = cardZoneLocal, let text = lyricsHotZoneLocal else { return nil }
            return onScreen((card.minX + text.minX) / 2, text.midY)
        case .right:
            guard let card = cardZoneLocal, let text = lyricsHotZoneLocal else { return nil }
            return onScreen((card.maxX + text.maxX) / 2, text.midY)
        case .bottom: return cardZoneLocal.map { onScreen($0.midX, $0.minY + 2) }
        case .controls:
            guard let zone = controlsHotZoneLocal ?? controlRectsLocal[.unlockPill] else { return nil }
            return onScreen(zone.midX, zone.midY)
        case .controlsgap:
            let row = controlRectsLocal.values.sorted { $0.minX < $1.minX }
            guard let (a, b) = zip(row, row.dropFirst()).first(where: { $1.minX - $0.maxX >= 1 }) else { return nil }
            return onScreen((a.maxX + b.minX) / 2, a.midY)
        case .controlsleft, .controlsright:
            guard let zone = controlsHotZoneLocal ?? lockedRowLocal else { return nil }
            return onScreen(spot == .controlsleft ? zone.minX - 12 : zone.maxX + 12, zone.midY)
        case .controlsedge:
            guard let zone = controlsHotZoneLocal ?? lockedRowLocal else { return nil }
            return onScreen(zone.minX - 2, zone.midY)
        case .controlsseam:
            guard let zone = controlsHotZoneLocal ?? controlRectsLocal[.unlockPill], let card = cardZoneLocal else { return nil }
            return onScreen(zone.midX, zone.midY > card.midY ? (zone.minY + card.maxY) / 2 : (zone.maxY + card.minY) / 2)
        case .outside: return NSPoint(x: frame.minX - 40, y: frame.midY)
        case .off: return nil
        }
    }

    /// `debug/overlay-place`:换位置模式(写真设置),或把窗口搬到另一块屏上,走「跟随当前窗口」那条路。指针不动。
    func debugPlace(mode: OverlayPlacementMode?, nextScreen: Bool) {
        if let mode { AppSettings.shared.overlayPlacementMode = mode }
        guard nextScreen, let window else { return }
        let screens = NSScreen.screens
        let here = OverlayPlacement.hostVisibleFrame(of: baseFrame(of: window), screens: Self.allScreenAreas())
        guard screens.count > 1, let index = screens.firstIndex(where: { $0.visibleFrame == here }) else {
            overlayLogger.notice("[overlay] debug place: no other screen to move to")
            return
        }
        moveToActiveScreen(screens[(index + 1) % screens.count], force: false)
    }

    /// `debug/overlay-drag` 拖着没有。跟真拖动走同一套进入和收尾,只是窗口由这里挪、不交给系统。
    private var debugDragging = false

    func debugDrag(_ step: LyrimuseDeepLink.OverlayDragStep, dx: CGFloat, dy: CGFloat, movesPointer: Bool) {
        guard let window else { return }
        if step == .begin {
            guard debugPointer != nil, window.isVisible, !isPositionLocked, !placementMode.isPreset, !isDragArmed else {
                overlayLogger.notice("[overlay] debug drag: needs overlay-hover, an unlocked window and free placement")
                return
            }
            debugDragging = true
            enterDrag(window)
        }
        guard debugDragging else { return }
        if dx != 0 || dy != 0 {
            window.setFrameOrigin(NSPoint(x: window.frame.minX + dx, y: window.frame.minY + dy))
            if movesPointer, let at = debugPointer { debugPointer = NSPoint(x: at.x + dx, y: at.y + dy) }
        }
        if step == .drop { finishArmedDrag() }
    }

    /// `debug/restore` 把存着的位置放回去之后调:作废还没落盘的位置,窗口回到那个位置。
    func returnToSavedPlacement() {
        guard let window else { return }
        settleFrameAnimation(window)
        moveDebounceTimer?.invalidate()
        moveDebounceTimer = nil
        guard let home = Self.homeFrame(size: window.frame.size) else { return }
        controlsBelowCard = Self.savedControlsBelow(windowFrame: home)
        window.setFrameOrigin(home.origin)
        // 这一下挪动又排了一次落盘;存着的就是要的位置,原来没存过的也不该写出来。
        moveDebounceTimer?.invalidate()
        moveDebounceTimer = nil
        if followsActiveScreen { activeScreen.follow(force: true) }
    }

    /// `debug/overlay-controls?favorite=`:控制排那颗心当作喜欢 / 没喜欢,nil 交还。只改画面,不读不写播放器。读它不会建出窗口。
    static let debugFavorited = CurrentValueSubject<Bool?, Never>(nil)

    func setDebugControls(_ on: Bool, hover: OverlayControlID? = nil) {
        guard on || debugControlsTimer != nil else { return }
        debugControlsTimer?.invalidate()
        debugControlsTimer = nil
        clearControlsHoverState()
        guard on else { return }
        isHoveringForControls = true
        hoveredControl = hover
        debugControlsTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.setDebugControls(false) }
        }
    }

    /// `debug/overlay-controls?backdrop=`:窗口压到墙纸后面、底色换成这个颜色,按窗口截图时背后就是它;nil = 照常。
    static var debugBackdrop: NSColor?

    func applyDebugBackdrop() {
        guard let window else { return }
        window.backgroundColor = Self.debugBackdrop ?? .clear
        if Self.debugBackdrop != nil { window.level = WindowActivation.invisibleLevel } else { refreshFullScreenCover() }
    }

    /// `debug/overlay-controls?notice=1`:弹一次拖动被拒的那条提示。
    func showDebugPlacementNotice() { rejectDragForPreset() }

    /// 指针停在一颗看得见的按钮上时,这扇窗临时收回点击穿透(同边缘的 `captureEdge`)。
    ///
    /// 窗口常年 `ignoresMouseEvents = true`,按钮点击靠全局监听器自己分发 —— 而全局监听器看得到的事件,
    /// 系统已经派给了下层 App:点播放 / 关闭 / ⚙ 时下层窗口同时挨了这一下(被激活、点中链接或按钮;
    /// 「按住歌词立即拖」开着时还会收到半截手势)。收回穿透之后这次点击只到我们自己的窗口,由本地监听器
    /// 照旧分发(控件不是 SwiftUI Button,不会触发两遍)。代价只在按钮那几块矩形上:指针停在按钮上时
    /// 滚轮的第一格到不了下层(见 `yieldPointerCaptureToScroll`),其余地方照旧穿透。
    private var controlCaptured = false

    private func setControlCapture(_ on: Bool) {
        guard on != controlCaptured, let window else { return }
        controlCaptured = on
        if on {
            window.acceptsMouseMovedEvents = true
            if !isDragArmed, debugPointer == nil { window.ignoresMouseEvents = false }
        } else {
            restorePassthroughIfIdle()
        }
    }

    /// 「长按拖动」关着时歌词文字就是拖动把手:指针停在字上,这扇窗同样临时收回点击穿透。穿透着的话,
    /// 按下那一刻系统已经把这一下派给了下层窗口,之后整段拖动和松手下层也都收得到。代价是单击文字不再
    /// 穿透到下层(见 04 章决策 44)。
    private var lyricsCaptured = false

    private func setLyricsCapture(_ on: Bool) {
        guard on != lyricsCaptured, let window else { return }
        lyricsCaptured = on
        if on {
            window.acceptsMouseMovedEvents = true
            if !isDragArmed, debugPointer == nil { window.ignoresMouseEvents = false }
        } else {
            restorePassthroughIfIdle()
        }
    }

    /// 按在歌词文字上、还没拖出 `OverlayClickReplay.dragStartDistance` 的这一下左键,以及按在歌词文字上的右键。
    /// 拖出这么远才武装开拖;没拖就松手算单击,被这扇窗接住的那一下补发给下层(`replayClickBelow`)。
    private struct PendingPress {
        let location: NSPoint
        let modifiers: NSEvent.ModifierFlags
        let clickCount: Int
        /// 这一下落在了这扇窗上(本地监听器收到的)。穿透着按下的那一下下层已经收到了,不补发。
        let swallowed: Bool
    }
    private var pendingLyricsPress: PendingPress?
    private var pendingRightPress: PendingPress?
    /// 补发出去、还没回到监听器的那一下。期间不接住歌词文字:接住的话补发的按下又会落回这扇窗。
    private var clickReplayInFlight = false
    private var clickReplayTimeout: Timer?

    /// 收回穿透期间滚轮会落到这扇窗(`LyricsOverlayWindow.onScrollWheel`):还原穿透,同一手势后面的滚动
    /// 直接到下层;指针再移动时照常重新接住。
    private func yieldPointerCaptureToScroll() {
        lockSwitch.release()
        setControlCapture(false)
        setLyricsCapture(false)
        // 「调整宽度」时停在可拖的边上同理,不然停在边上每一格都被吞、下层滚不动;正拖着边改宽时不放。
        if widthDrag == nil { releaseEdgeCapture() }
    }

    /// 指针停在歌词文字上、按着 ⌘ 时这扇窗收回点击穿透,⌘ + 滚轮 / 触控板双指上下滑调字号(04 章决策 62)。锁定、
    /// 「拖动前先长按」开着时照样接:穿透着的话滚轮直接派给下层 App,这边只看得到、拦不住,下层会跟着滚。
    /// 接住之后只要 ⌘ 没松、指针没出窗口就一直接着:字号一变文字矩形跟着变,指针可能落到字外,下一格不能漏下去。
    /// 代价:按着 ⌘ 时点在歌词文字上的那一下到不了下层。
    private var fontZoomCaptured = false
    private var fontZoom = OverlayFontZoom()
    /// 指针停在歌词文字上(或正接着)时轮询 ⌘:按下 ⌘、鼠标不动时收不到任何鼠标事件,监听键盘又要辅助功能权限。
    private var fontZoomModifierPoll: Timer?
    private var fontZoomPollInterval: TimeInterval = 0
    /// 轮询看到的指针位置和它上一次移动的时刻(`systemUptime`),决定轮询间隔(`OverlayFontZoom.modifierPollInterval`)。
    private var fontZoomPointer: (location: NSPoint, movedAt: TimeInterval)?

    private func setFontZoomCapture(_ on: Bool) {
        guard on != fontZoomCaptured, let window else { return }
        fontZoomCaptured = on
        fontZoom.reset()
        if on {
            window.acceptsMouseMovedEvents = true
            if !isDragArmed { window.ignoresMouseEvents = false }
        } else {
            restorePassthroughIfIdle()
        }
    }

    /// 按此刻的 ⌘ 和指针位置决定接不接;指针在歌词文字上或正接着时开着轮询,别的时候停掉。
    private func refreshFontZoomCapture() {
        guard let window, window.isVisible, !isQuickMenuOpen else {
            stopFontZoom()
            return
        }
        let loc = NSEvent.mouseLocation
        let onLyrics = lyricsHotZoneLocal?.contains(hitPoint(loc, in: window)) ?? false
        let commandHeld = NSEvent.modifierFlags.contains(OverlayFontZoom.modifier)
        setFontZoomCapture(commandHeld && (fontZoomCaptured ? window.frame.contains(loc) : onLyrics))
        let polling = onLyrics || fontZoomCaptured
        let now = ProcessInfo.processInfo.systemUptime
        if fontZoomPointer?.location != loc { fontZoomPointer = (loc, now) }
        let interval = OverlayFontZoom.modifierPollInterval(pointerStillFor: now - (fontZoomPointer?.movedAt ?? now),
                                                            engaged: commandHeld || fontZoomCaptured)
        if polling, fontZoomModifierPoll == nil || fontZoomPollInterval != interval {
            fontZoomModifierPoll?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFontZoomCapture() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fontZoomModifierPoll = timer
            fontZoomPollInterval = interval
        } else if !polling {
            fontZoomModifierPoll?.invalidate()
            fontZoomModifierPoll = nil
        }
    }

    private func stopFontZoom() {
        fontZoomModifierPoll?.invalidate()
        fontZoomModifierPoll = nil
        setFontZoomCapture(false)
    }

    /// 落到这扇窗的滚轮:按着 ⌘、指针在歌词文字上(或正接着调字号)就调字号,不然让开。
    private func handleScrollWheel(_ event: NSEvent) {
        guard event.modifierFlags.contains(OverlayFontZoom.modifier), fontZoomCaptured || isPointerOnLyricsText() else {
            yieldPointerCaptureToScroll()
            return
        }
        setFontZoomCapture(true)
        if event.phase == .began { fontZoom.reset() }
        let deltaY = OverlayFontZoom.deviceDeltaY(event.scrollingDeltaY, invertedFromDevice: event.isDirectionInvertedFromDevice)
        stepFontSize(fontZoom.steps(scrollDeltaY: deltaY, precise: event.hasPreciseScrollingDeltas,
                                    momentum: event.momentumPhase != []))
    }

    private func isPointerOnLyricsText() -> Bool {
        guard let window, let zone = lyricsHotZoneLocal else { return false }
        return zone.contains(hitPoint(NSEvent.mouseLocation, in: window))
    }

    /// 字号走 `steps` 档,跟 ⚙ 菜单「字号」、放大 / 缩小快捷键同一个步长和范围;到了上下限照样回声当前值。
    private func stepFontSize(_ steps: Int) {
        guard steps != 0 else { return }
        let settings = AppSettings.shared
        var next = settings.fontSize
        for _ in 0..<abs(steps) {
            next = AppSettings.steppedOverlayFontSize(from: next, direction: steps > 0 ? 1 : -1)
        }
        if next != settings.fontSize { settings.fontSize = next }
        flashTransientHint(String(format: L10n.t("字号 %@pt"), "\(Int(next))"))
    }

    /// 边缘、按钮、歌词文字、调字号四处都没在接管、也没在拖时,还原点击穿透。
    private func restorePassthroughIfIdle() {
        guard !edgeCaptured, !controlCaptured, !lyricsCaptured, !fontZoomCaptured, !isDragArmed else { return }
        window?.ignoresMouseEvents = true
    }

    /// 拖完或拖动作废:指针还停在按钮、歌词文字或可拖的边上,或正按着 ⌘ 调字号,就接着接住,不然还原穿透。
    private func restorePointerCaptureAfterDrag() {
        window?.ignoresMouseEvents = debugPointer != nil || !(edgeCaptured || controlCaptured || lyricsCaptured || fontZoomCaptured)
    }

    /// 被这扇窗接住、没拖起来的那一下单击原样补发给下层窗口(见 04 章决策 55):先放掉歌词文字的接管、还原点击
    /// 穿透,下一圈运行循环再往系统事件流里发一次按下 + 松开,系统按穿透之后的命中测试派给下层。发鼠标事件要辅助
    /// 功能权限,没授权时这一下照旧被接住。补发的松开回到监听器(或等满 `landingTimeout`)之前不再接住歌词文字。
    private func replayClickBelow(_ press: PendingPress, button: CGMouseButton, upAt up: NSPoint) {
        guard press.swallowed else { return }
        guard AccessibilityAccess.canPostEvents else {
            overlayLogger.notice("[overlay] click on the lyrics kept: accessibility not granted, cannot pass it through")
            return
        }
        clickReplayInFlight = true
        setLyricsCapture(false)
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        DispatchQueue.main.async {
            let events = OverlayClickReplay.events(
                button: button,
                down: OverlayClickReplay.eventLocation(fromScreen: press.location, primaryScreenHeight: primaryHeight),
                up: OverlayClickReplay.eventLocation(fromScreen: up, primaryScreenHeight: primaryHeight),
                clickCount: press.clickCount, flags: OverlayClickReplay.eventFlags(press.modifiers),
                source: CGEventSource(stateID: .hidSystemState))
            for event in events { event.post(tap: .cghidEventTap) }
        }
        clickReplayTimeout?.invalidate()
        let timer = Timer(timeInterval: OverlayClickReplay.landingTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clickReplayLanded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clickReplayTimeout = timer
    }

    /// 补发的松开回到了监听器(或者等满了):恢复接住歌词文字,按指针此刻的位置重判一次。
    private func clickReplayLanded() {
        clickReplayTimeout?.invalidate()
        clickReplayTimeout = nil
        guard clickReplayInFlight else { return }
        clickReplayInFlight = false
        handleMouseEvent(type: .mouseMoved)
    }

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var longPressTimer: Timer?
    private var dragHintDismissTimer: Timer?
    private var transientHintDismissTimer: Timer?
    // 按下时的鼠标屏幕坐标,只用来算"武装前挪动是否超过容差"——武装之后的拖动本身
    // 交给 performDrag 原生处理,不需要再自己算位移增量。
    private var pressStartLocation: NSPoint?
    // 播放控制按钮胶囊的矩形,由 LyricsOverlayView 汇报;nil = 这一轮没有上报(锁定中,或槽位
    // 换成了「已固定」胶囊)。
    // 这三个存的都是**窗口本地坐标**(左下原点),不是屏幕坐标 —— 窗口一移动屏幕坐标
    // 就过期了,而 SwiftUI 布局没变、PreferenceKey 不会重发,于是按钮和热区当场失效。
    // 判定时把鼠标点转成窗口本地再比。
    private var controlsHotZoneLocal: CGRect?
    /// 锁定时没画出来的那一整排会占的位置,只给「仅按钮」档判露不露(`controlsOnlyZone`)。别并进 `chromeHoverZone`、
    /// 也别拿它当按钮:默认档不认它,那一条的空白处点击要穿透。
    private var lockedRowLocal: CGRect?
    /// 歌词文字矩形(窗口本地):接管点击和拖动、调字号、控制排的进入判据,背景透明时也是淡化的判据(见 updateLyricsHotZone)。
    private var lyricsHotZoneLocal: CGRect?
    /// 歌词卡片矩形(窗口本地),有背景时「悬停时淡化」的判据。别的判定不用它。
    private var cardZoneLocal: CGRect?
    /// 控制排该不该露出来的命中区域(窗口本地)= 上面两份热区 + 各按钮矩形的包围盒,
    /// 见 `OverlayControlHitTest.chromeHoverZone`。nil = 这一轮谁都没上报位置,退回整窗判定。
    private var chromeHoverZoneLocal: CGRect?

    // 上面三个 Local 是**换算结果**(已经用某次的窗口高度做过 y 轴翻转)。这三个是换算前的
    // **原始 SwiftUI 坐标**(左上原点,还没翻转)。控制排在 SwiftUI 坐标系里的位置跟窗口高度无关,
    // updateHeight 把窗口从默认 120pt 撑到实际内容需要的高度(比如两行歌词要 138pt)之后,只要
    // 按钮本身的 SwiftUI 坐标没变,.onPreferenceChange 就不会再触发,换算结果会停在旧高度上。
    // 所以换算前的原始坐标另外存一份:窗口高度真正变化时(updateHeight 触发 resize 那一刻)
    // 主动用**当前**高度把这三份原始坐标重新换算一遍(recomputeHitRegions)。
    private var controlRectsRaw: [OverlayControlID: CGRect] = [:]
    private var controlsHotZoneRaw: CGRect?
    private var lockedRowRaw: CGRect?
    private var lyricsHotZoneRaw: CGRect?
    private var cardZoneRaw: CGRect?

    private let longPressThresholdSecs: TimeInterval = 0.35
    /// 系统接手拖窗口之后(performDrag 当场返回、窗口由系统跟着鼠标挪)每帧查一次左键松没松,松了才收尾。
    private var dragReleasePoll: Timer?
    /// 开拖前换了布局时,等这么久再交给系统拖窗口:够新布局画出来、挪过的窗口位置落到系统那边(一两帧)。
    private let dragStartRenderDelay: TimeInterval = 0.05
    /// 换好布局、等着开始拖的那一小会儿;`cancelPendingPress` 会作废它。
    private var dragStartTimer: Timer?
    /// 系统拖窗口期间,左键还按着时最后看到的窗口位置。松手以它为准:松手之后系统还会接着挪窗口
    /// (见 `dragReleaseAnchor`),认出松手那一刻窗口可能已经被挪走了几帧。
    private var dragFrameWhilePressed: NSRect?
    /// 松手护位(见 `OverlayPlacement.ReleaseAnchor`)。自己挪窗口的入口(再拖一次、拖宽度、设宽度、换位置模式、
    /// 屏幕变了)先清掉它,不然会被当成系统挪动挪回去。
    private var dragReleaseAnchor: OverlayPlacement.ReleaseAnchor?
    // 按下之后到长按计时器触发之前,鼠标移动超过这个距离就当成"这是想让点击/拖拽
    // 穿透到下层 App 的普通手势",取消长按判定,不武装拖动。
    private let dragMoveTolerance: CGFloat = 4
    /// 预设模式下"明确在拖"的判据:按在歌词上、并且拖出这么远,才给「已固定」那条反馈。
    /// 比上面那 4pt 大得多 —— 4pt 是"手抖也算动"的取消容差,这里要的是"人在拉"。
    private let presetDragIntentDistance: CGFloat = 12
    /// 这一次按住有没有已经给过反馈。同一次按住只给一次,松手清零(cancelPendingPress)。
    private var presetDragRejectedThisPress = false

    /// 「所在屏幕:跟随当前窗口」。真值在 `AppSettings.overlayFollowsActiveScreen`,这里是订阅来的镜像。开着时不借屏、
    /// 不送回锚点那块屏,换屏只看焦点屏(`activeScreen`,前台 App 最前面那扇窗口所在那块屏换了、稳定一会儿才搬)。
    /// 见 04 章决策 63。
    private var followsActiveScreen = false
    /// 不算「全屏时隐藏」的话窗口该不该摆着(`updateActualVisibility` 写入)。跟随焦点屏只在它为真时盯着:手动关掉、
    /// 暂停时隐藏、无歌词隐藏时不用每秒列一遍全部窗口;只因全屏藏着时照盯,焦点换到别的屏就搬过去、在那块屏上摆出来。
    private var shownApartFromFullScreen = false
    private var followsActiveScreenObserver: AnyCancellable?
    private let activeScreen = ActiveScreenFollower()

    convenience init() {
        let size = NSSize(width: AppSettings.shared.overlayWidth, height: overlayDefaultHeight)
        let placement = Self.restoredPlacement(size: size)
        // 预设模式:锚点只用来决定"在哪块屏上",落点本身按预设重算(见 presetOrigin)。
        let origin = Self.presetOrigin(
            mode: AppSettings.shared.overlayPlacementMode, restored: placement.origin, size: size
        ) ?? placement.origin
        let panel = LyricsOverlayWindow(contentRect: NSRect(origin: origin, size: size))
        // 「截屏 / 录屏时隐藏」同理从窗口建出来那一刻就按设置来。
        panel.sharingType = AppSettings.shared.hideDuringScreenCapture ? .none : .readWrite
        self.init(window: panel)
        Self.isCreated = true
        // 存的位置在当前显示器配置下一块屏都看不见(外接屏拔了/睡了)时,上面那个落点是临时
        // 借主屏摆的 —— 标记成"借来的",这次运行不许把它写回磁盘,那块屏回来自己回去。
        isBorrowingScreen = placement.wasRescued
        controlsBelowCard = Self.savedControlsBelow(windowFrame: panel.frame)
        recomputeControlsBelowCard()

        // 拖动由鼠标监听器自己判定(见 handleMouseEvent),不用原生"点背景就拖";
        // 点击穿透常年开启,只有指针停在按钮、歌词文字、可拖的边上时才临时收回。
        panel.isMovableByWindowBackground = false
        panel.ignoresMouseEvents = true
        panel.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) }

        let hosting = NSHostingView(rootView: LyricsOverlayView(
            overlayController: self,
            onContentHeightChange: { [weak self] height in
                self?.updateHeight(height)
            },
            onControlsFrameChange: { [weak self] rect in
                self?.updateControlsHotZone(rect)
            },
            onLockedControlsRowChange: { [weak self] rect in
                self?.updateLockedRow(rect)
            },
            onControlRectsChange: { [weak self] rects in
                self?.updateControlRects(rects)
            },
            onLyricsTextRectChange: { [weak self] rect in
                self?.updateLyricsHotZone(rect)
            },
            onCardRectChange: { [weak self] rect in
                self?.updateCardZone(rect)
            }
        ))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        // 尺寸完全由这边的显式通道驱动(GeometryReader 报高度 → updateHeight →
        // setFrameAnimated,hosting 用 autoresizingMask 铺满 contentView),macOS 13+
        // NSHostingView 默认 .standardBounds 的那套 intrinsic 尺寸测量/失效传播没有任何
        // 消费者 —— 每次换行/开关译文都白做几档 sizeThatFits,显式声明掐掉整条路径。
        hosting.sizingOptions = []
        panel.contentView = hosting

        // 真的看不看得见:被整扇盖住、锁屏、熄屏、在别的桌面时 occlusionState 不含 .visible。
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSurfaceVisible() }
        }
        // 解锁后系统不一定补发「又看得见了」那条遮挡通知,屏幕锁上 / 解锁时按当下重读一次(11 章决策 188)。
        // 锁着时指针挪了这边收不到,悬停留下的样子也按当下重判。
        screenLockObserver = WindowSurfaceState.screenChanges.sink { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshSurfaceVisible()
                self?.rejudgeHover()
            }
        }

        screenLockVeil = ScreenLockVeil.shared.cover(surfaceFeed) { [weak self] in self?.window }

        // 鼠标监听器不在这里装死 —— 生命周期跟着"窗口实际可见"走,见 syncMouseMonitors:
        // global monitor 会把全系统的指针移动/拖拽事件经 mach IPC 逐个送进本进程,窗口
        // 隐藏(orderOut)时这套手势整个用不上,不该继续为每次移动付唤醒钱。
        // 首次装/卸由下面订阅 isPlayingSmoothed 触发的 updateActualVisibility 顺带完成。

        // 窗口阴影跟着"背景卡片"走:默认无背景模式下内容只有细字形(阴影视觉上不可见,
        // 却要 WindowServer 在每次高度动画帧按 alpha 轮廓重算);开了背景色时阴影是卡片
        // 的真实投影,不能一刀切关掉 —— 跟 NotchLyricsWindow 直接 hasShadow=false 的取舍
        // 不同,这边的背景是用户可开关的。sink 订阅时立即回放当前值,初始状态也走这里。
        // 淡着的时候不留阴影(见 refreshShadow)。背景有没有也决定「悬停时淡化」的范围,指针停着不动时变了要当场重判。
        shadowObserver = AppSettings.shared.$backgroundIsVisible.removeDuplicates().sink { [weak self] visible in
            guard let self else { return }
            let changed = backgroundVisible != visible
            backgroundVisible = visible
            refreshShadow(restoring: false)
            if changed { refreshFadeHover() }
        }
        fadeObserver = AppSettings.shared.$overlayFadeOnHover
            .combineLatest(AppSettings.shared.$overlayHoverOpacity)
            .combineLatest($isHoveringFadeZone, $isAdjustingWidth, $isDragArmed)
            .map { setting, hovering, adjusting, dragging in
                OverlayHoverFade.opacity(enabled: setting.0, hovering: hovering, adjustingWidth: adjusting,
                                         dragging: dragging, dimmed: setting.1)
            }
            .removeDuplicates()
            .sink { [weak self] opacity in
                guard let self else { return }
                let restoring = fadeOpacity < 1
                fadeOpacity = opacity
                refreshShadow(restoring: restoring)
                refreshSurfaceVisible()
            }

        // 毛玻璃底压在桌面上,深浅跟系统走,不跟 设置 › 通用 › 外观(见 AppAppearanceMode 头注)。
        appearanceObserver = SystemAppearanceStore.shared.surfaceAppearancePublisher().sink { [weak self] appearance in
            self?.window?.appearance = appearance
        }

        // 位置模式。初始值上面建窗口时已经用过(presetOrigin),这里只接**之后的**
        // 变化:用户在设置里切模式 → 当场按新预设落位。sink 里只用收到的参数值(willSet 时机,
        // 回读 AppSettings 拿到的是旧值 —— 本文件 isPlayingObserver 那段注释里的坑)。
        placementModeObserver = AppSettings.shared.$overlayPlacementMode
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] mode in
                self?.applyPlacementMode(mode)
            }

        // 「悬停时显示播放控制」——sink 里只用收到的参数值(同上一条理由)。滞后生效的判断
        // (悬停中就先攒着,等 isHoveringForControls 的 didSet 在悬停结束时取用)见
        // `showHoverControls` 声明处注释。
        showHoverControlsObserver = AppSettings.shared.$overlayShowHoverControls
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newValue in
                guard let self else { return }
                // 控制排没了就没有退出「调整宽度」的键,当场退出,不等悬停结束。
                if !newValue { self.setAdjustingWidth(false) }
                if self.isHoveringForControls {
                    self.pendingShowHoverControls = newValue
                } else {
                    self.pendingShowHoverControls = nil
                    self.showHoverControls = newValue
                }
            }

        // 先换镜像再重判:控制排正露着的,按新的一档看还该不该露。
        hoverControlsTriggerObserver = AppSettings.shared.$overlayHoverControlsTrigger
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newValue in
                guard let self else { return }
                self.hoverControlsTrigger = newValue
                self.rejudgeHover()
            }

        // 「显示在」。初值这里接上(当场跟一次焦点屏),之后的切换同样走这条。拖着窗口时不搬。
        activeScreen.canMove = { [weak self] in self.map { !$0.isDragArmed } ?? false }
        activeScreen.onFollow = { [weak self] screen, force in self?.moveToActiveScreen(screen, force: force) }
        followsActiveScreenObserver = AppSettings.shared.$overlayFollowsActiveScreen
            .removeDuplicates()
            .sink { [weak self] on in
                self?.setFollowsActiveScreen(on)
            }

        // 显示器配置变了(拔插外接屏、改分辨率、改排列、外接屏睡醒)之后对一次账:该救的救、
        // 该送回去的送回去,好端端在屏上的一概不动。详见 reconcilePlacementWithScreens()。
        //
        // 启动落位(restoredPlacement)只在 convenience init 里跑一次,App 跑着的时候拔掉外接
        // 屏,窗口就停在一个不存在的坐标上,用户看不见、也没有任何自我纠正机制 —— 这个观察者
        // 就是为它准备的。
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcilePlacementWithScreens()
                self?.syncActiveScreenTracking()
            }
        }

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            // queue: .main 已经保证这个闭包在主线程被调用,同样不需要 Task 跳转
            // (理由跟 installMouseMonitors 那处一致)。另外拖动中窗口每挪一帧
            // 都会触发这个通知,而拖动结束时 finishArmedDrag 已经显式存过一次
            // 最终位置——正在拖动("武装"中)时这里的重复调度
            // 只是白白每帧都 invalidate+新建一个 Timer,跳过它减轻拖动路径上的负担。
            //
            // 程序性 resize 动画(setFrameAnimated:换行变高/宽度滑杆)同样每动画帧发
            // 一次 didMove,同样只是白白重建 Timer —— 动画的目标 frame 本来就是这边自己
            // 算的,不需要经通知回存;最终落点由 setFrameAnimated 的完成回调统一存一次。
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isDragArmed {
                    if NSEvent.pressedMouseButtons & 1 != 0 {
                        self.dragFrameWhilePressed = panel.frame
                    } else if self.dragReleasePoll != nil {
                        // 左键已经松了、轮询还没认出来:这一帧是系统在挪,当场收尾、挪回松手的位置。
                        self.finishArmedDrag()
                        return
                    }
                }
                if let anchor = self.dragReleaseAnchor {
                    if anchor.expired(at: CACurrentMediaTime()) {
                        self.dragReleaseAnchor = nil
                    } else if let origin = anchor.restoredOrigin(for: panel.frame) {
                        panel.setFrameOrigin(origin)
                        return
                    }
                }
                // 拖动中、程序性 resize 动画里不翻面(判据自己会跳过,见 recomputeControlsBelowCard);
                // 别的挪动(屏幕参数变了、系统搬窗口)要当场重判,不受下面那条"跳过重复调度"的门槛限制。
                self.recomputeControlsBelowCard()
                guard !self.isDragArmed, self.animatingTargetFrame == nil else { return }
                self.refreshFadeAfterMove()
                self.scheduleSavePosition(.windowMoved)
            }
        }

        // 订阅播放状态(PlaybackCoordinator 统一了 relay/local 两个数据源,不用关心当前
        // 到底是哪个源在跑)——不管 hideWhenNotPlaying 这个开关有没有打开都订阅,开关本身
        // 只影响 updateActualVisibility() 里的判断,订阅这一步保持常开更简单,不用在开关
        // 切换时动态订阅/取消订阅。
        //
        // 关键坑:sink 闭包里必须用这里收到的 isPlaying 参数,不能在闭包里另外去读
        // PlaybackCoordinator.shared.isPlayingNow 这个存储属性——@Published 的 willSet
        // 会在真正把新值写进存储属性*之前*就把新值发布出去,这个时间点上闭包里直接读存储
        // 属性拿到的是*上一次*的旧值。改成从存储属性读会导致每次暂停/恢复播放都要再等
        // 一次轮询周期(本地模式 2 秒、relay 模式最长 60 秒)才纠正过来,悬浮窗不会立即
        // 响应。
        isPlayingObserver = PlaybackCoordinator.shared.$isPlayingSmoothed.sink { [weak self] isPlaying in
            self?.updateActualVisibility(isPlayingNow: isPlaying)
        }
        // 「纯音乐/无歌词时隐藏」:开关和「这首有没有歌词」都从 sink 参数拿(同上那个 willSet 坑)。
        noLyricsObserver = AppSettings.shared.$hideWhenNoLyrics
            .combineLatest(PlaybackCoordinator.shared.$currentTrackLacksLyrics)
            .map { NoLyricsAutoHide.hides(enabled: $0, lacksLyrics: $1) }
            .removeDuplicates()
            .sink { [weak self] hide in
                guard let self else { return }
                hiddenForNoLyrics = hide
                updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)
            }
        // 「广告时隐藏」:开关和「这一刻是不是广告」同样从 sink 参数拿。
        adObserver = AppSettings.shared.$hideDuringAds
            .combineLatest(PlaybackCoordinator.shared.$isCurrentTrackAdBreak)
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { [weak self] hide in
                guard let self else { return }
                hiddenForAd = hide
                updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)
            }
        // 「全屏时隐藏」和无边框全屏抬层:开关、全屏表、无边框全屏层级三个输入同时从参数拿(同一个 willSet 坑);
        // 窗口换了屏另外重算一次。
        fullScreenObserver = AppSettings.shared.$overlayHideInFullScreen
            .combineLatest(FullScreenSpaceMonitor.shared.$fullScreenDisplays, FullScreenSpaceMonitor.shared.$borderlessLayers)
            .sink { [weak self] enabled, displays, layers in
                self?.applyFullScreenCover(enabled: enabled, displays: displays, layers: layers)
            }
        if let window {
            windowScreenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFullScreenCover() }
            }
            spaceGuard = SpaceMembershipGuard(window: window, name: "overlay",
                                              hidesInFullScreen: { AppSettings.shared.overlayHideInFullScreen })
        }
    }

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let windowScreenObserver { NotificationCenter.default.removeObserver(windowScreenObserver) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
    }

    // 打开/关闭"桌面悬浮歌词"的**唯一**入口——设置页那个 Toggle、菜单栏"显示桌面悬浮歌词"、
    // 全局快捷键三处都必须走这里。
    //
    // 真值写回 AppSettings.classicOverlayEnabled(由它的 didSet 负责持久化),这里不另存一份:
    // 两份各自持久化就是同一件事有两个真值,后果见 AppSettings.init() 里那段迁移注释。真值必须
    // 落在 AppSettings 那一侧:AppDelegate/MenuBarMenu/GlobalHotkeys 都需要在**不构造这个
    // 控制器**的前提下判断"这个模式开没开"(见 NotchLyricsWindowController 顶部那条不变量)。
    //
    // 打开时把已经配置好的偏好(两个隐藏偏好、锁定位置、宽度)一并应用上:三个入口都走这里,
    // 哪个入口打开都不会停在 init() 时的旧值上。
    func setVisible(_ visible: Bool) {
        isVisible = visible
        AppSettings.shared.classicOverlayEnabled = visible
        if visible {
            setHiddenFromCapture(AppSettings.shared.hideDuringScreenCapture)
            setHideWhenNotPlaying(AppSettings.shared.hideWhenNotPlaying)
            setLocked(AppSettings.shared.lockPosition)
            // 宽度:编辑台/抽屉/菜单栏面板三个宽度入口都带 `if settings.classicOverlayEnabled` 守卫
            // (那条守卫必须留 —— `.shared` 是 `static let`,读一下就把窗口 init 出来),关着时改的宽度
            // 没人应用到窗口几何上:关这个动作本身就走 `.shared.setVisible(false)`,实例已经在了,不在这里
            // 补的话再打开就按旧宽度冒出来。判等再调,宽度没变时一次 setFrame 都不发。
            let wanted = CGFloat(AppSettings.shared.overlayWidth)
            if let window, baseFrame(of: window).width != wanted { setWidth(wanted) }
        }
        updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)
    }

    // 暂停/没有任何曲目在播放时,可选让悬浮窗自动隐藏(不是用户手动关掉,窗口重新开始
    // 播放时会自动恢复显示,不需要用户自己再手动打开)。跟 isVisible 完全独立:用户手动
    // 隐藏时(isVisible=false)不管这个开关状态如何都保持隐藏;用户没手动隐藏时,这个开关
    // 打开且当前没在播放才会被自动隐藏。
    func setHideWhenNotPlaying(_ hide: Bool) {
        hideWhenNotPlaying = hide
        updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)
    }

    private func applyFullScreenCover(enabled: Bool, displays: Set<String>, layers: [String: Int]) {
        fullScreenHideEnabled = enabled
        fullScreenDisplays = displays
        borderlessLayers = layers
        refreshFullScreenCover()
    }

    /// 「全屏时隐藏」:窗口所在屏幕被全屏占着(原生全屏 Space,或前台 App 的无边框全屏)时整扇藏起来,切回桌面再摆出来。
    /// 按 frame 跟各块屏的交叠面积找屏:藏着(orderOut)的窗口 `screen` 不可靠(同迷你窗,07 章决策 142)。
    /// 没开「全屏时隐藏」时,所在屏被无边框全屏盖着就抬到那扇窗口上面一层,盖着的走了回到 `.floating`(04 章决策 118)。
    private func refreshFullScreenCover() {
        if let window {
            let layer = FullScreenSpaceMonitor.borderlessLayer(for: window.frame, in: borderlessLayers)
            let level = BorderlessFullScreen.raisedLevel(base: NSWindow.Level.floating.rawValue, coveringLayer: layer,
                                                         hideInFullScreen: fullScreenHideEnabled)
            if Self.debugBackdrop == nil, window.level.rawValue != level { window.level = NSWindow.Level(rawValue: level) }
        }
        var covered = false
        if fullScreenHideEnabled, let frame = window?.frame {
            let screen = NSScreen.screens.max { a, b in
                let ia = a.frame.intersection(frame), ib = b.frame.intersection(frame)
                return ia.width * ia.height < ib.width * ib.height
            }
            covered = FullScreenSpaces.covers(screenID: screen.flatMap(ScreenIdentity.id(of:)),
                                              isMainScreen: screen != nil && screen == NSScreen.screens.first,
                                              fullScreenDisplays: fullScreenDisplays)
        }
        let hide = OverlayVisibility.fullScreenHides(enabled: fullScreenHideEnabled, coveredByFullScreenApp: covered)
        guard hide != coveredByFullScreen else { return }
        coveredByFullScreen = hide
        updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)
    }

    // 实际是否显示 = 用户手动偏好(isVisible) AND 没因无歌词隐藏 AND 没因全屏隐藏 AND (没开暂停时隐藏 OR 当前正在播放)
    //(`OverlayVisibility.shouldShow`)。
    // 不直接改 isVisible 本身——isVisible 就是纯粹的"用户手动想不想看见"这一件事,菜单栏
    // "显示悬浮歌词"复选框读的也是这个值;暂停时被自动隐藏不应该让那个复选框跟着变成
    // 未勾选状态,不然看起来像是被谁悄悄关掉了。
    //
    // isPlayingNow 强制要求调用方显式传入,不提供"不传就自己读 PlaybackCoordinator.shared.
    // isPlayingNow"的默认值——见 init() 里订阅播放状态那段注释,从 @Published 的 sink
    // 闭包调用这个函数时,读存储属性会拿到滞后一拍的旧值,必须用 sink 收到的参数;
    // setVisible/setHideWhenNotPlaying 这两个非 sink 触发的调用点没有这个问题,显式传入
    // 当前值即可(如果做成默认参数,默认值表达式在 Swift 6 严格并发模式下是 nonisolated
    // 上下文,访问 @MainActor 单例会报错,所以强制显式传参而不是偷懒用默认值)。
    private func updateActualVisibility(isPlayingNow: Bool) {
        let shouldShow = OverlayVisibility.shouldShow(isVisible: isVisible, hiddenForNoLyrics: hiddenForNoLyrics,
                                                      coveredByFullScreen: coveredByFullScreen,
                                                      hideWhenNotPlaying: hideWhenNotPlaying, isPlaying: isPlayingNow,
                                                      hiddenForAd: hiddenForAd)
        shownApartFromFullScreen = OverlayVisibility.shouldShow(isVisible: isVisible, hiddenForNoLyrics: hiddenForNoLyrics,
                                                                coveredByFullScreen: false,
                                                                hideWhenNotPlaying: hideWhenNotPlaying, isPlaying: isPlayingNow,
                                                                hiddenForAd: hiddenForAd)
        if shouldShow, Self.debugBackdrop != nil { applyDebugBackdrop() }
        if shouldShow { holdUntilFaded() } else { endFadeHold() }
        // 先补发当前句再上屏,同一拍里 SwiftUI 看到的就是新的那一句;收起之后停发。
        if shouldShow {
            surfaceFeed.set(true)
            window?.orderFront(nil)
        } else {
            window?.orderOut(nil)
            surfaceFeed.set(false)
        }
        syncActiveScreenTracking()
        // 全屏状态有人看才值得每 2s 问一次 WindowServer:摆着,或只因全屏藏着(后者要靠轮询放回来)。
        FullScreenSpaceMonitor.shared.setInterested(self, isVisible && (shouldShow || coveredByFullScreen))
        refreshSurfaceVisible()
        // 兜底:万一上屏之后系统没发遮挡变化通知,这里过一小会儿再核一次,别让填色停在「看不见」。
        if shouldShow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshSurfaceVisible() }
        }
        syncMouseMonitors()
    }

    // 锁定位置:停用长按拖动、拖边改宽和悬停控制排(悬停时只露出"解锁"提示)。解锁时背景照样常年
    // 点击穿透(不用 isMovableByWindowBackground,拖动由 handleMouseEvent 自己判定),只有指针停在
    // 按钮、歌词文字、可拖的边上(或按着 ⌘ 调字号)时才临时收回 ignoresMouseEvents,见该方法的
    // .mouseMoved 分支。
    func setLocked(_ locked: Bool) {
        if locked != isPositionLocked { lockSwitch.switched(now: uptime) }
        isPositionLocked = locked
        window?.isMovableByWindowBackground = false
        lyricsCaptured = false
        fontZoomCaptured = false
        // 点按钮切过来的接着接点击,免得连击的后一下漏到下层;别处切的放回穿透。压着新按钮的,矩形报来时重判会再接住。
        controlCaptured = lockSwitch.holdsClicks(now: uptime)
        if controlCaptured { window?.acceptsMouseMovedEvents = true }
        window?.ignoresMouseEvents = !controlCaptured || debugPointer != nil
        if locked {
            // 锁定这一刻可能正悬停/正长按/正拖到一半,全部清零,不留任何残留状态。
            cancelPendingPress()
            setAdjustingWidth(false)
            clearHoveredControls()
        } else {
            maybeShowDragHintOnFirstUnlock()
        }
        syncMouseMonitors()
    }

    // 见 hasShownDragHintKey 处的注释——这台机器第一次解锁时,在悬浮窗本身短暂弹一条
    // "长按可拖动"提示,4 秒后自动收回,且只弹这一次(用 UserDefaults 记一个已展示过
    // 的标记,不是每次解锁都刷)。
    private func maybeShowDragHintOnFirstUnlock() {
        // 预设模式下本来就拖不动,「长按即可拖动位置」是句假话;标记也不设,等他真在自由
        // 模式下第一次解锁时再教这一次。
        guard !placementMode.isPreset else { return }
        guard !UserDefaults.standard.bool(forKey: hasShownDragHintKey) else { return }
        UserDefaults.standard.set(true, forKey: hasShownDragHintKey)
        dragHintDismissTimer?.invalidate()
        showDragHint = true
        dragHintDismissTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showDragHint = false }
        }
    }

    /// 在悬浮窗上闪一条瞬态提示(全局快捷键的操作回声):只开桌面悬浮歌词的用户按「歌词提前/延后」
    /// 「锁定位置」这些键,靠它看反馈;偏移那两个键尤其需要看见累计值(连按几下根本数不清调到了多少)。
    /// 借「第一次解锁」那条手势提示的显示位(歌词下面,不占固定空间),不另开窗口。
    ///
    /// 停留 1.6 秒:比那条一次性手势提示的 4 秒短得多。手势提示是"教学",要够时间读完;
    /// 这个是"回声",连按调偏移时它必须能跟上按键节奏,停太久会糊成一片。
    func flashTransientHint(_ text: String) {
        transientHintDismissTimer?.invalidate()
        transientHint = text
        transientHintDismissTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.transientHint = nil }
        }
    }

    // sharingType = .none 让这个窗口对截图/录屏/视频会议共享屏幕统统读不到内容——跟
    // isVisible/orderOut 不是一回事,orderOut 连用户自己都看不见了,这里要的是"用户自己
    // 仍然看得见,只是截不到"。默认 .readWrite(跟窗口原本行为完全一致,不设置这个开关的
    // 人截图/录屏观感不变)。
    func setHiddenFromCapture(_ hidden: Bool) {
        window?.sharingType = hidden ? .none : .readWrite
    }

    /// 重算 `controlsBelowCard`。跟窗口高度无关——翻不翻面只是换了卡片/控制排谁在"上面"那个
    /// 槽位(见 `LyricsOverlayView.body` 头注第 3 条),窗口整体高度不变;所以这里只看
    /// `window.frame`,不用等 `updateHeight` 参与。
    ///
    /// 「自由」模式下按**卡片**位置判(`OverlayPlacement.controlsBelowCard`):卡片上方放不下整个槽位就翻到
    /// 下方。翻面时窗口反向挪一个槽位,卡片停在原处。拖动中不判(拖动全程控制排在卡片下方,松手时
    /// `armDragIfStillPressed` 再判一次);程序性 resize 动画中也不判(卡片顶边不动)。一块屏都不沾时不动
    /// (没有可信的边界可判)。
    private func recomputeControlsBelowCard() {
        guard let window else { return }
        switch placementMode {
        case .topCenter:
            controlsBelowCard = true
        case .bottomCenter:
            controlsBelowCard = false
        case .free:
            guard !isDragArmed, animatingTargetFrame == nil,
                  let visible = Self.hostVisibleFrame(of: window.frame) else { return }
            let cardTop = OverlayPlacement.cardTop(windowTop: window.frame.maxY, controlsBelow: controlsBelowCard)
            let below = OverlayPlacement.controlsBelowCard(cardTop: cardTop, visibleTop: visible.maxY)
            setControlsBelowCard(below, keepingCardIn: window)
        }
    }

    /// 把控制排换到卡片上方或下方,窗口反向挪一个槽位,卡片停在原处。
    private func setControlsBelowCard(_ below: Bool, keepingCardIn window: NSWindow) {
        guard below != controlsBelowCard else { return }
        let frame = window.frame
        let cardTop = OverlayPlacement.cardTop(windowTop: frame.maxY, controlsBelow: controlsBelowCard)
        // 换布局和挪窗口等下一次窗口刷新一起上屏,中间不露出卡片跳一格的那一帧。
        window.disableScreenUpdatesUntilFlush()
        controlsBelowCard = below
        let top = OverlayPlacement.windowTop(cardTop: cardTop, controlsBelow: below)
        window.setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
    }

    /// 盘上存的翻面状态。没存过(旧版本留下的位置)时按窗口顶边有没有碰到可见区顶边推 —— 跟旧版本
    /// 摆出来的一样,而且对同一个卡片位置跟 `OverlayPlacement.controlsBelowCard` 结论相同,升级后位置不变。
    private static func savedControlsBelow(windowFrame: NSRect) -> Bool {
        if let saved = UserDefaults.standard.object(forKey: overlayControlsBelowKey) as? Bool { return saved }
        guard let visible = hostVisibleFrame(of: windowFrame) else { return false }
        return windowFrame.maxY >= visible.maxY - 0.5
    }

    /// 把当前位置连同翻面状态写盘;值没变就不写(CFPreferences 的一次写路径不便宜)。
    private func persistPosition(_ frame: NSRect) {
        // 「底部居中」守的是底边,顶边跟着内容高度变:按默认高度从底边折算一个顶边存,不然每次换行变高都写一笔。
        // 预设模式下锚点只用来认在哪块屏,切回「自由」时窗口按默认高度落在原来的底边上。
        let top = placementMode.anchorsBottom ? frame.minY + overlayDefaultHeight : frame.maxY
        let value = "\(frame.origin.x),\(top)"
        if UserDefaults.standard.string(forKey: overlayPositionKey) != value {
            UserDefaults.standard.set(value, forKey: overlayPositionKey)
        }
        if UserDefaults.standard.object(forKey: overlayControlsBelowKey) as? Bool != controlsBelowCard {
            UserDefaults.standard.set(controlsBelowCard, forKey: overlayControlsBelowKey)
        }
    }

    // 长歌词换行到第二行(或罗马音/译文/下一句预览同时都开着)时,内容比默认高度(120pt)
    // 需要更多空间——LyricsOverlayView 通过 GeometryReader 把实际渲染高度报上来,这里
    // 调整窗口高度去匹配,顶边固定、向下增高(用户拖到的位置是窗口顶部这块区域,不能让
    // 已经放好的位置跳动),下限钉在 overlayDefaultHeight,不会比默认更矮。不持久化
    // 这个高度——跟位置不是一回事,每次内容变化重新算,窗口重启后从默认高度开始正常
    // 动态调整。
    //
    // 「底部居中」是唯一的例外:底边固定、向上增高 —— 贴着 Dock 的窗口照旧向下长
    // 会撞上下面那条"底边不许越过可见区底边"的夹取、一点都长不了,译文一出来直接被裁掉。
    // 几何本体在 OverlayPlacement.grownFrame(两个方向都有 selftest)。
    private func updateHeight(_ contentHeight: CGFloat) {
        guard let window else { return }
        let contentChanged = abs(contentHeight - lastContentHeight) >= 0.5
        lastContentHeight = contentHeight
        // 系统正在拖窗口(武装中):这时的高度动画以按下那一刻的位置为起止,会把窗口钉回原处、松手后卡片不在指针下。
        // 先不改高,松手时 finishArmedDrag 按最后的内容高补一次。
        if isDragArmed { return }
        let current = baseFrame(of: window)
        // 增高的同时,不能让另一侧的边超出当前屏幕可见区域:罗马音+译文+下一句预览都开着、又遇上
        // 长歌词多行换行时,只保证"不小于默认高度"的话可能把窗口下半部分撑到 Dock 后面甚至屏幕外。
        // 跟 restoredPlacement() 里"存的位置在一块屏上都看不见就救回来"是同一个思路,这里对称地夹
        // 一下高度上限——最多只长到"锚边到屏幕可见区域另一侧"这么高,同时仍然保证不低于默认高度
        // (用户内容真的需要更多空间时优先满足默认下限,不能反过来让默认高度本身失效)。
        // 依据的是**窗口自己落在**的那块屏,不是 NSScreen.main(那是"有键盘焦点的屏",跟这个
        // 窗口在哪儿无关;window.screen 又会在刚 orderOut 过等时刻拿不到值)。一块屏都不沾时
        // 干脆不夹 —— 没有可信的边界可用,硬按主屏算只会把副屏上的窗口往主屏方向推。
        let newFrame = OverlayPlacement.grownFrame(
            current: current, contentHeight: contentHeight, minHeight: overlayDefaultHeight,
            anchorsBottom: placementMode.anchorsBottom, visibleFrame: Self.hostVisibleFrame(of: current))
        guard abs(newFrame.height - current.height) >= 0.5 else { // 避免亚像素抖动反复触发
            // 贴底时热区换算依赖内容高(内容块离窗口顶边 = 窗高 − 内容高):窗高没变、内容高变了
            // (比如单行歌词在 120pt 地板之下的 70→90),按钮的真实位置也跟着挪了,得重算一次。
            if contentChanged, placementMode.anchorsBottom { recomputeHitRegions() }
            return
        }
        setFrameAnimated(window, to: newFrame)
        // 窗口高度真的变了——按钮/热区的原始 SwiftUI 坐标很可能没变(顶边对齐、跟高度无关),
        // 不能干等 SwiftUI 那边偶然再报一次坐标才刷新换算结果,见 controlRectsRaw 声明处注释。
        // setFrameAnimated 已经把 animatingTargetFrame 设成了 newFrame,这里 baseFrame(of:)
        // 读到的就是这个新高度,不是动画中间帧。
        recomputeHitRegions()
    }

    // 不用 setFrame(_:display:animate:):它是**同步阻塞**的,自己跑一个动画循环,函数返回时
    // 动画已经播完,期间主线程什么都干不了。而调用方都在热路径上——updateHeight 每次歌词渲染高度
    // 变化(长句换行、罗马音/译文/下一句预览开合)都会调,setWidth 在设置里拖宽度滑块时连续调——
    // 每调一次就卡住主线程一整档动画时长(NSWindow 按尺寸变化量算,约 0.1~0.2s),逐字高亮会在窗口
    // 变高那一瞬间僵住、宽度滑块拖起来发黏。所以走 animator() 代理:Core Animation 异步执行,不占
    // 主线程;duration 取 animationResizeTime(同 animate: true 的时长算法)。
    //
    // 这次动画的目标 frame。动画是异步的,途中读 window.frame 拿到的是**中间帧**,而
    // updateHeight/setWidth 都是"以当前 frame 为基准算新 frame",于是连续调用(宽度滑块
    // step 10 一路拖过去、歌词渲染高度连续变化)会以中间帧为基准层层累积。
    //
    // updateHeight 恰好不受影响:它守恒的是锚边(顶边,「底部居中」下是底边),那条边在自己这段
    // 动画的首尾是同一个值。setWidth 会受影响:它算的中心点一旦撞上下面那层"夹回屏幕可见区域"
    // 的钳制就不再守恒(newX + width/2 != centerX),再以中间帧为基准重算一次,窗口就会漂到
    // 一个跟时序有关的位置上。统一以"上一次的目标 frame"为基准,两处都稳。
    private var animatingTargetFrame: NSRect?
    /// 第几次 setFrameAnimated。完成回调凭它认「自己是不是最后那次」:拖边改宽会把 animatingTargetFrame
    /// 改成当前这一帧(applyWidthDrag),按 frame 判等的话旧动画的回调永远对不上、缓存一直不清。
    private var frameAnimationSerial = 0

    // 算新 frame 的基准:有动画在飞就用它的目标,否则用窗口真实 frame —— 用户可能自己把
    // 窗口拖走过(performDrag),那种情况必须以真实位置为准,所以动画一结束就把缓存放掉。
    private func baseFrame(of window: NSWindow) -> NSRect {
        animatingTargetFrame ?? window.frame
    }

    /// 高度动画在飞时当场落到目标(0 时长的动画把它覆盖掉),之后读到的 window.frame 就是最终尺寸。
    /// 换屏对账、跟随焦点屏这类程序性挪窗口之前调:直接 setFrameOrigin 会被还在飞的动画拽回原处,
    /// 它的完成回调还会把原处存盘。
    private func settleFrameAnimation(_ window: NSWindow) {
        guard let target = animatingTargetFrame else { return }
        animatingTargetFrame = nil
        frameAnimationSerial += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().setFrame(target, display: true)
        }
    }

    private func setFrameAnimated(_ window: NSWindow, to frame: NSRect) {
        animatingTargetFrame = frame
        frameAnimationSerial += 1
        let serial = frameAnimationSerial
        NSAnimationContext.runAnimationGroup({ context in
            // 拖边改宽期间折行会变、高度跟着变:这时的高度动画会跟下一帧直接设的宽度抢同一个
            // frame,直接到位。
            context.duration = widthDrag == nil ? window.animationResizeTime(frame) : 0
            window.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // 只有"最后那次动画"结束时才清:动画途中又来一次调用会覆盖
                // animatingTargetFrame,那时旧动画的完成回调不该把新目标清掉。
                guard let self, self.frameAnimationSerial == serial else { return }
                self.animatingTargetFrame = nil
                // didMove 观察者对程序性动画整段豁免(见 init() 那条 guard),最终落点在
                // 这里统一存一次 —— setWidth 是保持中心伸缩的,x 会真的变,不存的话重启
                // 就会还原到调宽前的位置。scheduleSavePosition 落盘前会跟现值比较,高度
                // 动画(x/顶边都不变)不会产生多余的写。
                self.scheduleSavePosition(.programmaticResize)
                self.refreshFadeAfterMove()
            }
        })
    }

    // 设置里的宽度滑块调用——保持窗口中心点不变(左右对称伸缩),而不是像 updateHeight
    // 那样固定顶边只往下长:宽度是用户主动在设置里调的偏好变化,不是内容溢出触发的被动
    // 适应,固定左边界的话,拖到屏幕右侧的窗口调宽后容易被推出屏幕外。
    func setWidth(_ width: CGFloat) {
        guard let window else { return }
        dragReleaseAnchor = nil
        let current = baseFrame(of: window)
        let centerX = current.origin.x + current.width / 2
        // 按中心点算出的新左右边界同样要夹回屏幕可见区域:宽度调到接近上限、窗口又偏向屏幕一侧时,
        // 新边界可能超出屏幕,跟上面 updateHeight 是同一类"极端设置下窗口跑出可见区域"的问题。
        // 同 updateHeight:按窗口自己所在那块屏夹,不沾任何屏就不夹。夹取本身复用
        // OverlayPlacement.clamped —— 它处理了"窗口比屏还宽时先 max 再 min 会把窗口推出右
        // 边界"那个顺序问题。
        let wanted = NSRect(x: centerX - width / 2, y: current.origin.y, width: width, height: current.height)
        let newX = Self.hostVisibleFrame(of: wanted)
            .map { OverlayPlacement.clamped(frame: wanted, into: $0).x } ?? wanted.origin.x
        let newFrame = NSRect(x: newX, y: current.origin.y, width: width, height: current.height)
        setFrameAnimated(window, to: newFrame)
    }

    /// 「悬停时淡化」开关切换后调一次。
    func setFadeOnHover(_ enabled: Bool) {
        syncMouseMonitors()
        // 关掉的一刻指针可能正停在窗口上。留着 true 不会让它一直淡着(视图层同时读开关),
        // 但会让下次开启时凭一个陈旧的悬停态直接淡下去 —— 清掉更干净。
        if !enabled { clearControlsHoverState() }
        if !enabled, isHoveringFadeZone { isHoveringFadeZone = false }
    }

    /// 窗口阴影:有背景卡片、而且没在淡化时才有。阴影是 WindowServer 照内容轮廓画的,不跟着内容的透明度走,
    /// 淡到 0 时留着它就是一圈看得见的边。`restoring`:刚从淡化恢复,等淡入走完再开,轮廓才按完整的卡片算。
    private func refreshShadow(restoring: Bool) {
        shadowRestoreTimer?.invalidate()
        shadowRestoreTimer = nil
        let wanted = backgroundVisible && fadeOpacity >= 1
        guard wanted, restoring else {
            window?.hasShadow = wanted
            return
        }
        shadowRestoreTimer = Timer.scheduledTimer(withTimeInterval: OverlayHoverFade.restoreSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshShadow(restoring: false) }
        }
    }

    /// 按指针此刻的位置重判「悬停时淡化」。鼠标移动时判,背景有无变了、有背景时卡片大小变了、窗口挪了也判。
    private func refreshFadeHover() {
        guard let window, window.isVisible, !isQuickMenuOpen, debugControlsTimer == nil else { return }
        fadeJudgedPlacement = fadePlacement(of: window)
        let hovering = pointerInFadeZone(of: window)
        if isHoveringFadeZone != hovering { isHoveringFadeZone = hovering }
    }

    /// 窗口落定之后调:不是指针动了,是窗口自己挪了(换屏、换位置模式、调宽度、松手)就按新位置重判。拖动和动画途中不判,
    /// 各自收尾时会再调一次;控制排刚换边的,等视图按新布局上报完再判(`layoutReported`)。
    private func refreshFadeAfterMove() {
        guard let window, !isDragArmed, widthDrag == nil, animatingTargetFrame == nil, !awaitingFlippedLayout,
              fadePlacement(of: window).moved(from: fadeJudgedPlacement) else { return }
        refreshFadeHover()
    }

    private func fadePlacement(of window: NSWindow) -> OverlayFadePlacement {
        .init(windowFrame: baseFrame(of: window), controlsBelow: controlsBelowCard, anchorsBottom: placementMode.anchorsBottom)
    }

    /// 监听器收不到指针移动的那段时间(锁屏)过去之后调:淡着、控制排露着、接着点击的,按指针此刻的位置当作动了一下重判。
    /// 什么都没悬停时只在有背景时判淡化,背景透明照旧等指针动了再判(见 installMouseMonitors)。
    private func rejudgeHover() {
        guard debugControlsTimer == nil, let window, window.isVisible, !isDragArmed else { return }
        if isHoveringFadeZone || isHoveringForControls || controlCaptured || lyricsCaptured {
            handleMouseEvent(type: .mouseMoved)
        } else if backgroundVisible {
            refreshFadeHover()
        }
    }

    /// 控制排换了边:等视图按新布局报来矩形(`layoutReported`)。换过去又换回来、窗口藏着时矩形不变,视图不会再报,
    /// 所以最多等 `flippedLayoutWait` 秒,到点按手上的矩形判。
    private func awaitFlippedLayout() {
        awaitingFlippedLayout = true
        flippedLayoutTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, awaitingFlippedLayout else { return }
            overlayLogger.debug("overlay layout not reported after the controls switched sides")
            layoutReported()
        }
        flippedLayoutTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flippedLayoutWait, execute: work)
    }

    /// 视图按新布局报来了矩形。文字和卡片分两次报,排到这一轮都报完再判。
    private func layoutReported() {
        guard awaitingFlippedLayout else { return }
        awaitingFlippedLayout = false
        flippedLayoutTimeout?.cancel()
        flippedLayoutTimeout = nil
        DispatchQueue.main.async { [weak self] in
            self?.refreshFadeAfterMove()
            // 「仅按钮」档等布局时维持原样(`controlsHoverHit` 的 layoutPending),露着的到这里再判。没露着的等指针动了再说。
            guard let self, hoverControlsTrigger == .controlsOnly, isHoveringForControls else { return }
            rejudgeHover()
        }
    }

    /// 上屏之前调:摆出来时指针已经在卡片里的话,内容会先按不淡的样子露一下、再淡下去,所以先整窗藏住,等淡完再露。
    /// 背景透明时摆出来不判淡化(见 installMouseMonitors),不用藏。
    private func holdUntilFaded() {
        guard let window, !window.isVisible, backgroundVisible, AppSettings.shared.overlayFadeOnHover,
              pointerInFadeZone(of: window) else { return }
        window.alphaValue = 0
        fadeHoldTimer?.invalidate()
        fadeHoldTimer = Timer.scheduledTimer(withTimeInterval: OverlayHoverFade.dimSeconds + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endFadeHold() }
        }
    }

    private func endFadeHold() {
        guard fadeHoldTimer != nil else { return }
        fadeHoldTimer?.invalidate()
        fadeHoldTimer = nil
        if !ScreenLockVeil.shared.isVeiled { window?.alphaValue = 1 }
    }

    /// 指针此刻在不在淡化的范围里。
    ///
    /// 用 `baseFrame` 换算指针:卡片矩形是按窗口的目标高度换算的,高度动画途中拿 `window.frame` 会差一截。
    private func pointerInFadeZone(of window: NSWindow) -> Bool {
        let loc = pointerLocation
        let frame = baseFrame(of: window)
        let point = CGPoint(x: loc.x - frame.minX, y: loc.y - frame.minY)
        let onControls = (controlsHotZoneLocal?.contains(point) ?? false)
            || OverlayControlHitTest.control(at: point, in: controlRectsLocal) != nil
        return OverlayHoverFade.isHovering(
            at: point, insideWindow: frame.contains(loc), backgroundVisible: backgroundVisible,
            card: cardZoneLocal, text: lyricsHotZoneLocal, onControls: onControls)
    }

    /// 监听器只在窗口实际在屏时装着,隐藏(orderOut)时卸掉。
    ///
    /// **不能只在 init 装一次、deinit 卸载**:这是个 @MainActor 单例,deinit 永不执行,
    /// 那样会导致本次运行只要开过一次悬浮歌词,global monitor 就永远挂着——WindowServer 会把
    /// 全系统**每一次**指针移动/拖拽经 mach IPC 送进本进程、在主线程调度回调,handleMouseEvent
    /// 开头的 guard 只省了回调体内的计算,IPC+唤醒这笔钱在 guard 之前就已经花掉。
    /// 调用点:updateActualVisibility(orderFront/orderOut 之后)、setLocked、setFadeOnHover。
    ///
    /// 锁定时不卸:锁定态 hover 要露出"解锁"提示(见 LyricsOverlayView.unlockPill),卸了的话
    /// handleMouseEvent 不会被调用,isHoveringForControls 永远不更新,解锁提示永远不出现。
    private func syncMouseMonitors() {
        let needed = window?.isVisible ?? false
        if needed {
            installMouseMonitors()
        } else {
            removeMouseMonitors()
        }
    }

    private func removeMouseMonitors() {
        guard globalMouseMonitor != nil || localMouseMonitor != nil else { return }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        // 卸载这一刻可能正悬停/长按到一半 —— 跟 setLocked 的清理口径一致,不留残留状态。
        // 系统正在拖的话(左键没松),cancelPendingPress 会停掉等松手的轮询、把控制排按规则放回去。
        cancelPendingPress()
        setAdjustingWidth(false)
        clearControlsHoverState()
        // 藏起来之后收不到鼠标移动,留着 true 的话再摆出来会淡着(淡到 0 时就是看不见),直到指针动一下。
        if isHoveringFadeZone { isHoveringFadeZone = false }
        stopFontZoom()
    }

    private func installMouseMonitors() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                           .rightMouseDown, .rightMouseUp]
        // AppKit 保证这两个监听器的回调固定在安装时所在的线程上调用(这里是主线程)——
        // 用 MainActor.assumeIsolated 就地同步处理,不经过 Task { @MainActor in ... } 的异步跳转:
        // .leftMouseDragged 在拖动时是逐帧高频事件,每个都单开一个 Task 会被 Main Actor 的任务队列
        // 按自己的调度节奏批处理/延后执行,跟真实鼠标位置对不上,拖动就有卡顿感。
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let info = MouseEventInfo(event)
            MainActor.assumeIsolated { self?.receiveMouseEvent(info, local: false) }
        }
        // 本地监听器必须原样把 event 返回,否则这次事件就被整个吞掉,App 自己的窗口都收不到——
        // 这里只是"旁听"一下鼠标位置,不是要拦截。
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let info = MouseEventInfo(event)
            MainActor.assumeIsolated { self?.receiveMouseEvent(info, local: true) }
            return event
        }
        // 摆出来时指针可能已经停在卡片上。背景透明时照旧等指针动了再判。
        if let window { fadeJudgedPlacement = fadePlacement(of: window) }
        if backgroundVisible { refreshFadeHover() }
    }

    /// 监听器收到一个事件时先抄下的几样(进主线程处理之前)。
    private struct MouseEventInfo {
        let type: NSEvent.EventType
        let clickCount: Int
        let modifiers: NSEvent.ModifierFlags
        /// 自己补发出去的那一下(`replayClickBelow`)。
        let replayed: Bool

        init(_ event: NSEvent) {
            type = event.type
            let isPress = [NSEvent.EventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(event.type)
            clickCount = isPress ? event.clickCount : 0
            modifiers = event.modifierFlags
            replayed = OverlayClickReplay.isReplayed(event.cgEvent)
        }
    }

    /// `local`:事件落在了这个 App 自己的窗口上(本地监听器),否则是派给别的 App 的(全局监听器)。
    private func receiveMouseEvent(_ info: MouseEventInfo, local: Bool) {
        if info.type == .mouseMoved, DebugDeepLinks.isEnabled {
            lastMouseMove = (NSEvent.mouseLocation, local, CACurrentMediaTime())
        }
        if debugPointer != nil { return }
        if info.replayed {
            // 自己补发的那一下不是用户的操作,不进手势处理;松开回来了就算补发完。
            if info.type == .leftMouseUp || info.type == .rightMouseUp { clickReplayLanded() }
            return
        }
        handleMouseEvent(type: info.type, local: local, clickCount: info.clickCount, modifiers: info.modifiers)
    }

    /// 指针这一点上悬浮窗被别的窗口盖着吗(判据见 `OverlayControlHitTest.isCovered`)。只在按下时查一次。
    private func isCovered(_ window: NSWindow) -> Bool {
        let hit = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard hit > 0, hit != window.windowNumber else { return false }
        let above = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(window.windowNumber))
            as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? Int }
        return OverlayControlHitTest.isCovered(hitWindow: hit, ownWindow: window.windowNumber, windowsAbove: Set(above))
    }

    /// 胶囊里每个按钮的窗口本地矩形(换算见 recomputeHitRegions)。空 = 这一轮没有按钮上报。
    private var controlRectsLocal: [OverlayControlID: CGRect] = [:]

    /// ⚙ 按钮弹出的快捷设置菜单。常驻一份而不是每次点击现造——跟
    /// MenuBarStatusMenu/DockMenuController 同一个理由:菜单控制器本身很轻,常驻一份省得
    /// 每次点击都重新接线 target/action。菜单**内容**仍然每次弹出前重建(见
    /// OverlayQuickSettingsMenu 的 NSMenuDelegate),不是内容也常驻。
    private let overlayQuickSettingsMenu = OverlayQuickSettingsMenu()

    /// ⚙ 快捷设置菜单开着。菜单盖在悬浮窗上面,而悬停判定只看坐标、不知道上面有菜单:不拦的话
    /// 指针在菜单上移动会反复翻转控制排显隐 / 按钮高亮,每次都让悬浮窗重渲染一遍、跟菜单抢主线程。
    /// 菜单关掉后下一次 mouseMoved 就把悬停状态刷回真实值。
    private var isQuickMenuOpen = false

    /// 鼠标点了某个按钮。
    private func clickControl(_ id: OverlayControlID, at loc: NSPoint) {
        if id == .lock || id == .unlockPill {
            lockSwitch.clicked(at: loc, now: uptime, interval: NSEvent.doubleClickInterval)
            scheduleLockSwitchEnd()
        }
        performControlAction(id)
    }

    private func scheduleLockSwitchEnd() {
        lockSwitchTimer?.invalidate()
        lockSwitchTimer = Timer.scheduledTimer(withTimeInterval: lockSwitch.holdRemaining(now: uptime), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockSwitchTimer = nil
                self?.lockSwitch.release()
                self?.rejudgeHover()
            }
        }
    }

    /// 执行某个按钮的动作。
    ///
    /// 这几个动作全都不依赖 View 的闭包上下文(播放控制是 MusicPlaybackController 的全局
    /// static、喜欢在 PlaybackCoordinator.shared、锁定/可见性在 AppSettings.shared /
    /// self,展开歌词窗口/跳转设置在 AppActions.shared),所以点击由控制器分发,
    /// 不需要把 action 闭包穿过 PreferenceKey。
    private func performControlAction(_ id: OverlayControlID) {
        switch id {
        case .previous: withMusicPermission { MusicPlaybackController.previousTrack() }
        // 乐观回声版:歌词窗封面缩放/图标点击即动(见 userTogglePlayPause)。
        case .playPause: withMusicPermission { PlaybackCoordinator.shared.userTogglePlayPause() }
        case .next: withMusicPermission { MusicPlaybackController.nextTrack() }
        // 不套权限守卫:权限检查和乐观更新都在 toggleFavorited() 里一起做了,再套一层会变成
        // 查两遍权限。
        case .favorite: PlaybackCoordinator.shared.toggleFavorited()
        // 锁定位置跟自动化播放控制完全不搭边,同样不套守卫。
        case .lock:
            AppSettings.shared.lockPosition = true
            setLocked(true)
        // 锁定态 hover 出的"解锁"提示,点了就是 lock 的反操作。
        case .unlockPill:
            AppSettings.shared.lockPosition = false
            setLocked(false)
        // 展开到「歌词窗口」——跟 Dock 菜单/菜单栏/全局快捷键同一个入口,不新开一条路径。
        case .expandToLyricsWindow:
            AppActions.shared.openLyricsWindow?()
        // 弹出快捷设置菜单——真正的 NSMenu,不受这扇窗口 ignoresMouseEvents 的影响,见
        // OverlayQuickSettingsMenu 声明处注释。
        //
        // 推迟到下一轮主 runloop 再弹:点击是全局监听器收到的(窗口常年点击穿透),同步弹的话菜单
        // 整个跟踪循环会嵌在那次 HIToolbox 事件派发里跑,菜单里移动指针的事件送达变得不均匀、不跟手。
        // popUp 是同步的,返回即菜单已关;期间 isQuickMenuOpen 让 handleMouseEvent 整段跳过。
        //
        // 推迟用 .common 的一次性定时器,不用 DispatchQueue.main.async:菜单跟踪循环要是嵌在一个主队列任务里,菜单开着的
        // 整段时间主队列都轮不到别的任务 —— 当前句换字号后回主线程换图、换句时排到主队列的更新,都要等菜单关了才走,
        // 歌词停在这一句不动(见 04 章决策 60)。
        case .settingsMenu:
            let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isQuickMenuOpen = true
                    self.overlayQuickSettingsMenu.popUp()
                    self.isQuickMenuOpen = false
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        // 关闭"桌面悬浮歌词"——唯一入口是 setVisible(_:)(见该方法声明处注释:设置页/
        // 菜单栏/全局快捷键三处都必须走这里),这里同样不能绕开它自己再切一份状态。
        case .closeOverlay:
            setVisible(false)
        case .adjustWidth:
            setAdjustingWidth(!isAdjustingWidth)
        }
    }

    func pressControl(_ id: OverlayControlID) { performControlAction(id) }

    /// 播放控制三个动作共用的"点了才校验权限"守卫:没问过就顺手弹一次系统授权对话框,已经拒绝过就
    /// NSSound.beep() 给一个"没有生效"的听觉反馈。必须用 checkForCurrentPlayerSafely(异步版),
    /// 同步版的坑见该方法定义处的注释。
    private func withMusicPermission(_ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            guard await MusicAutomationPermission.checkForCurrentPlayerSafely(askIfNeeded: true) else {
                NSSound.beep()
                return
            }
            action()
        }
    }

    /// 各按钮的 SwiftUI 内容坐标矩形(零矩形不收),换算在 recomputeHitRegions。
    private func updateControlRects(_ rects: [OverlayControlID: CGRect]) {
        controlRectsRaw = rects.filter { $0.value != .zero }
        recomputeHitRegions()
        guard lockSwitch.layoutReported(hasUnlockPill: controlRectsRaw[.unlockPill] != nil, positionLocked: isPositionLocked)
        else { return }
        // 胶囊那块分开报,排到这一轮都报完再判。
        DispatchQueue.main.async { [weak self] in self?.rejudgeHover() }
    }



    /// `debug/state` 的 `overlay` 一项:窗口 frame、歌词文字命中区和卡片范围(窗口本地、左下原点;nil = 还没上报、退回整窗),
    /// 「悬停时淡化」此刻淡到多少,歌词文字接没接住点击,
    /// 「跟随当前窗口」的盯屏状态(`ActiveScreenFollower.debugState`)。
    var debugState: [String: Any] {
        let frame = window.map { [$0.frame.origin.x, $0.frame.origin.y, $0.frame.width, $0.frame.height] }
        func numbers(_ rect: CGRect?) -> Any {
            rect.map { [$0.origin.x, $0.origin.y, $0.width, $0.height] as Any } ?? NSNull()
        }
        return ["frame": frame.map { $0 as Any } ?? NSNull(), "visible": window?.isVisible ?? false,
                "lyricsHotZone": numbers(lyricsHotZoneLocal), "cardZone": numbers(cardZoneLocal),
                "backgroundVisible": backgroundVisible, "hoveringFadeZone": isHoveringFadeZone, "fadeOpacity": fadeOpacity,
                "hasShadow": window?.hasShadow ?? false, "surfaceVisible": isSurfaceVisible,
                "lyricsCaptured": lyricsCaptured, "clicksPassThrough": window?.ignoresMouseEvents ?? true,
                "controlsShown": isHoveringForControls, "hoverControlsTrigger": hoverControlsTrigger.rawValue,
                "showHoverControls": showHoverControls, "controlsBelowCard": controlsBelowCard, "positionLocked": isPositionLocked,
                "controlsPill": numbers(controlsHotZoneLocal), "unlockPill": numbers(controlRectsLocal[.unlockPill]),
                "hoveredControl": hoveredControl.map { $0.rawValue as Any } ?? NSNull(), "controlCaptured": controlCaptured,
                "lockedRow": numbers(lockedRowLocal), "holdsClicks": lockSwitch.holdsClicks(now: uptime),
                "awaitingFlippedLayout": awaitingFlippedLayout, "debugPointer": debugPointer != nil,
                "dragging": isDragArmed, "alpha": window?.alphaValue ?? 1, "feedLive": surfaceFeed.isLive, "pointer": debugPointerState,
                "followsActiveScreen": followsActiveScreen, "activeScreen": activeScreen.debugState]
    }

    /// 指针真位置、它底下是不是这个 App 的窗口、监听器最近一次看到它在哪(差得多就是漏收了移动)。
    private var debugPointerState: [String: Any] {
        let at = NSEvent.mouseLocation
        let under = NSWindow.windowNumber(at: at, belowWindowWithWindowNumber: 0)
        var state: [String: Any] = ["at": [at.x, at.y], "overOwnWindow": NSApp.windows.contains { $0.windowNumber == under },
                                    "appActive": NSApp.isActive]
        if let last = lastMouseMove {
            state["lastSeenAt"] = [last.location.x, last.location.y]
            state["lastSeenBy"] = last.local ? "local" : "global"
            state["lastSeenAgo"] = CACurrentMediaTime() - last.time
        }
        return state
    }

    /// 歌词文字那块矩形(SwiftUI 内容坐标),换算在 recomputeHitRegions。
    ///
    /// 接管点击、背景透明时的淡化都不能用窗口 frame 判:窗口比文字大得多 —— 上下有卡片内边距和播放控制
    /// 槽位、左右是 WrapLayout 撑满留下的空白,指针在歌词附近(上下左右的空白处)就会触发。
    private func updateLyricsHotZone(_ rect: CGRect) {
        lyricsHotZoneRaw = rect == .zero ? nil : rect
        recomputeHitRegions()
        layoutReported()
    }

    /// 歌词卡片的矩形(SwiftUI 内容坐标),换算在 recomputeHitRegions。
    private func updateCardZone(_ rect: CGRect) {
        cardZoneRaw = rect.isEmpty ? nil : rect
        recomputeHitRegions()
        layoutReported()
    }

    private func updateControlsHotZone(_ rect: CGRect) {
        controlsHotZoneRaw = rect == .zero ? nil : rect
        recomputeHitRegions()
    }

    private func updateLockedRow(_ rect: CGRect) {
        lockedRowRaw = rect == .zero ? nil : rect
        recomputeHitRegions()
    }

    // 三份 Raw 坐标 → 三份 Local 坐标的统一换算入口:LyricsOverlayView 汇报的是 SwiftUI 内容坐标
    // (GeometryReader 在 overlayContent 命名坐标空间里量出来的矩形,左上角原点、y 向下,单位跟窗口
    // 点数一致),换成 AppKit 的窗口本地坐标(左下角原点、y 向上),handleMouseEvent 把指针位置转成
    // 窗口本地再比。除了三个 onXxxChange 回调各自的"SwiftUI 报了新坐标"触发之外,updateHeight 每次
    // 真正改变窗口高度后也会调这里(见 controlRectsRaw 声明处的注释)。
    private func recomputeHitRegions() {
        guard let window else {
            if !controlRectsLocal.isEmpty { controlRectsLocal = [:] }
            controlsHotZoneLocal = nil
            lockedRowLocal = nil
            lyricsHotZoneLocal = nil
            cardZoneLocal = nil
            chromeHoverZoneLocal = nil
            return
        }
        // windowHeight 不能直接读 window.frame.height:窗口 resize 走的是 animator() 异步动画,途中读到的
        // 是中间帧。这里跟 updateHeight 撞在同一次 SwiftUI 更新里时(内容变高的同时按钮行也跟着挪位置,
        // 比如换行数变化、译文/罗马音/对唱开合),读到的是动画开始前的**旧**高度,而坐标已经是**新**内容的,
        // 拼出来的命中矩形 y 方向整体偏移"新旧高度之差";没有任何机制会在动画结束后补一次(没有 didResize
        // 观察者,didMove 又对程序性动画整段豁免),会一直错到下一次无关的内容变化重新上报为止。
        // baseFrame(of:) 在动画途中返回的是**目标**高度,跟这次换算用的坐标同属一代。
        let windowHeight = baseFrame(of: window).height
        // 内容块贴顶时是 0;「底部居中」下内容贴底,内容块顶边离窗口顶边 = 窗高 − 内容高
        // (见 OverlayControlHitTest.contentTopInset)。lastContentHeight 还没收到过(0)时贴底
        // 算出来会偏,但那一拍紧接着就是 updateHeight 送高度进来、再调一次这里。
        let inset = OverlayControlHitTest.contentTopInset(
            anchorsBottom: placementMode.anchorsBottom, windowHeight: windowHeight, contentHeight: lastContentHeight)
        var out: [OverlayControlID: CGRect] = [:]
        for (id, rect) in controlRectsRaw {
            out[id] = OverlayControlHitTest.windowLocalRect(
                swiftUI: rect, windowHeight: windowHeight, contentTopInset: inset)
        }
        controlRectsLocal = out
        controlsHotZoneLocal = controlsHotZoneRaw.map {
            OverlayControlHitTest.windowLocalRect(swiftUI: $0, windowHeight: windowHeight, contentTopInset: inset)
        }
        lockedRowLocal = lockedRowRaw.map {
            OverlayControlHitTest.windowLocalRect(swiftUI: $0, windowHeight: windowHeight, contentTopInset: inset)
        }
        lyricsHotZoneLocal = lyricsHotZoneRaw.map {
            OverlayControlHitTest.windowLocalRect(swiftUI: $0, windowHeight: windowHeight, contentTopInset: inset)
        }
        cardZoneLocal = cardZoneRaw.map {
            OverlayControlHitTest.windowLocalRect(swiftUI: $0, windowHeight: windowHeight, contentTopInset: inset)
        }
        // 控制排的显示判据。在这里合成、而不是每次 .mouseMoved 现算:三份输入
        // 全在这个函数里换算完,鼠标移动一秒几十上百次,没必要每次重走一遍字典。
        chromeHoverZoneLocal = OverlayControlHitTest.chromeHoverZone(
            lyrics: lyricsHotZoneLocal, controlsPill: controlsHotZoneLocal, controlRects: controlRectsLocal)
        // 有背景时卡片变高变矮要当场重判:指针没动,可能已经在卡片外面(或刚被它盖住)。背景透明时不重判:每一句
        // 宽度都不同,指针停在字上不动时整窗会跟着换句忽明忽暗。
        if backgroundVisible { refreshFadeHover() }
    }




    /// 指针(屏幕坐标)换成跟各块矩形同一套的窗口本地坐标。比矩形一律用它,别直接用 `convertPoint(fromScreen:)`:
    /// 高度动画途中会差一截。只有比窗口边缘(`OverlayWidthDrag.edge`)时用没补过的。
    private func hitPoint(_ loc: NSPoint, in window: NSWindow) -> CGPoint {
        OverlayControlHitTest.pointMatchingRects(
            window.convertPoint(fromScreen: loc), windowHeight: window.frame.height,
            rectsHeight: baseFrame(of: window).height, anchorsBottom: placementMode.anchorsBottom)
    }

    private func handleMouseEvent(type: NSEvent.EventType, local: Bool = false, clickCount: Int = 1,
                                  modifiers: NSEvent.ModifierFlags = []) {
        guard let window, !isQuickMenuOpen else { return }
        if debugControlsTimer != nil { return }
        // 按下时这一点被别的窗口盖着(别的 App 的菜单、Spotlight…):点的是上面那扇,不分发按钮、不起长按。
        if type == .leftMouseDown || type == .rightMouseDown, window.isVisible, isCovered(window) { return }
        // 点「锁定」「解锁」那一下之后的连击:吞掉,不派给就地换上来的按钮。
        if type == .leftMouseDown, window.isVisible,
           lockSwitch.swallowsPress(at: pointerLocation, now: uptime, interval: NSEvent.doubleClickInterval) {
            scheduleLockSwitchEnd()
            return
        }
        // 锁定位置 = 停用整套手势(悬停控制排 + 长按拖动)。两个例外都不受这条限制:
        // ① .mouseMoved——悬停态(锁定态的"解锁"提示、「悬停时淡化」)靠它维护,跟"能不能
        //    拖动窗口"无关;控制排不会因此露出来(下面 controlsShown 的判据带着 positionLocked)。
        // ② .leftMouseDown 命中"解锁"提示(见 LyricsOverlayView.unlockPill)。**再加一道 `showHoverControls`
        //    闸**——那颗图标是否画出来由 `unlockPillShown` 同一条判据决定(见
        //    LyricsOverlayView.unlockPillVisible),这里的点击分发必须跟它一致,否则「悬停
        //    控制条」关掉后图标虽然不画了,点那块区域却仍会悄悄解锁,是经典的"看不见却挡手"。
        //    开关关掉时这条路径不再是唯一解锁出路——菜单栏面板/菜单/全局热键都能直接解锁,
        //    不会把用户困住,理由见 `unlockPillShown` 声明处。命中判定要用 controlRectsLocal +
        //    窗口本地坐标,跟下面 .leftMouseDown 分支同一套换算。
        if isPositionLocked {
            if type == .leftMouseDown, isHoveringForControls, window.isVisible,
               showHoverControls,
               OverlayControlHitTest.control(
                   at: hitPoint(NSEvent.mouseLocation, in: window), in: controlRectsLocal
               ) == .unlockPill {
                clickControl(.unlockPill, at: NSEvent.mouseLocation)
            }
            guard type == .mouseMoved else { return }
        }
        // 窗口当前不在屏幕上时直接不处理。监听器的生命周期虽然已经跟着"窗口实际可见"
        // 装/卸(见 syncMouseMonitors),这道 guard 仍然要留:装/卸发生在 orderOut/orderFront
        // 的那一拍,而事件可能已经在派发队列里排着 —— 没有它的话,下面 .leftMouseDown 分支
        // 判断"点在窗口里吗"用的是 frame.contains(loc),隐藏窗口的 frame 还停在原处,用户
        // 在桌面上那块区域按过 longPressThresholdSecs(0.35s)就能把拖动"武装"起来,
        // armDragIfStillPressed 把 ignoresMouseEvents 收回 false 并对一个看不见的窗口发起
        // performDrag,那次点击被悄悄吞掉。
        // 顺便把可能残留的长按判定/悬停态清干净(可能正好在按着的时候被隐藏);已经
        // 武装的情况不碰,交给 performDrag 自己的收尾逻辑。
        guard window.isVisible else {
            if !isDragArmed {
                cancelPendingPress()
                clearControlsHoverState()
                if isHoveringFadeZone { isHoveringFadeZone = false }
            }
            stopFontZoom()
            return
        }
        let loc = pointerLocation
        let frame = window.frame
        // 鼠标点转成窗口本地坐标 —— 三个热区都以本地坐标存着(见它们的声明处:存屏幕坐标
        // 会在窗口移动后过期)。窗口本地坐标跟 AppKit 一致:左下原点、y 向上。
        let localPoint = hitPoint(loc, in: window)
        let edgePoint = window.convertPoint(fromScreen: loc)
        // 热区矩形是**无条件**上报的(见 LyricsOverlayView 里那段注释:.zero 只表示"这一轮没有人报告
        // 位置"),所以"按钮到底显示着没有"这一层判断放在这里。槽位是常驻的,不加这层的话没显示时
        // 那块区域也会挡住点击穿透 —— 变成"看不见却挡手"。
        // 判据本体在 Core,跟 `LyricsOverlayView.controlsVisible` **共用同一个函数** ——
        // 那边管 opacity / allowsHitTesting,这边管点击穿透与按钮分发,两边长歪就是
        // "看不见却挡手"或"看得见点不动"。
        let controlsShown = OverlayControlHitTest.controlsShown(
            hovering: isHoveringForControls,
            positionLocked: AppSettings.shared.lockPosition,
            hoverControlsEnabled: showHoverControls,
            adjustingWidth: isAdjustingWidth)
        let insideHotZone = controlsShown && (controlsHotZoneLocal?.contains(localPoint) ?? false)

        switch type {
        case .mouseMoved:
            let insideWindow = frame.contains(loc)
            // 控制排的显示判据:窗口内 **且** 过了那道**滞后**闸 —— 还没露出来时只认歌词文字
            // 矩形,已经露出来了才放宽到"歌词 ∪ 控制排"的包围盒(见
            // OverlayControlHitTest.chromeHoverHit;只用包围盒的话,槽位常驻、
            // 矩形无条件上报,包围盒恒被那排按钮撑宽,短歌词下几乎等于没收紧)。
            // 区域还没合成出来时退回整窗判定 —— 同下面 insideLyrics 的兜底,宁可宽一点,也别让
            // 按钮整个叫不出来。「仅按钮」档不退:位置没上报就不露。
            //
            // 按钮悬停高亮和接不接点击也在这一次里判,三样用的是同一份矩形、同一个点。
            lockSwitch.pointerMoved(to: loc)
            let controls = OverlayControlHitTest.controlsState(
                at: localPoint, insideWindow: insideWindow,
                layout: .init(lyrics: lyricsHotZoneLocal, controlsPill: controlsHotZoneLocal, lockedRow: lockedRowLocal,
                              controlRects: controlRectsLocal, chrome: chromeHoverZoneLocal),
                trigger: hoverControlsTrigger, positionLocked: isPositionLocked,
                hoverControlsEnabled: showHoverControls, adjustingWidth: isAdjustingWidth,
                alreadyShowing: isHoveringForControls, sidePending: awaitingFlippedLayout,
                lockSwitch: lockSwitch, now: uptime)
            if isHoveringForControls != controls.showing {
                isHoveringForControls = controls.showing
            }
            // 指针压没压在控制排本身上 —— 只用来冻住它的横向落点(见 OverlayControlsSidePin),
            // 跟"要不要显示"(上面那行 controls.showing)、"要不要拦截点击"(下面 insideHotZone)都
            // 是独立的三件事,不要合并。锁定态没有胶囊热区,退回按钮矩形,见声明处注释。
            let hit = OverlayControlHitTest.control(at: localPoint, in: controlRectsLocal)
            let onControlPill = insideWindow
                && ((controlsHotZoneLocal?.contains(localPoint) ?? false) || hit != nil)
            if isHoveringControlPill != onControlPill {
                isHoveringControlPill = onControlPill
            }
            // 按钮悬停高亮。可见性的几道闸在 Core 那边,见 hoveredControl 声明处。
            // 只在**真的变了**时候赋值:这是 @Published,每次鼠标移动都写一遍会让整个
            // 悬浮窗按鼠标移动的频率重算 body(移动事件一秒几十上百个)。
            if hoveredControl != controls.hovered {
                hoveredControl = controls.hovered
            }
            // 悬停高亮的那一颗就是「看得见、点得到」的按钮,压在它上面才接管点击;刚点过锁定 / 解锁、连击还没断的也接着。
            setControlCapture(controls.takesClicks)
            // 歌词命中是**独立**的一套:窗口内 + 压在文字矩形上才算。热区还没上报上来
            // (刚显示、或者这一轮没有任何文字)时退回窗口判定,别让功能整个失灵。
            // 只喂给接管点击;「悬停时淡化」有背景时认整张卡片,在 refreshFadeHover 里另判,两边别合成一个量。
            let insideLyrics = insideWindow
                && (lyricsHotZoneLocal.map { $0.contains(localPoint) } ?? true)
            refreshFadeHover()
            // 判据跟下面 .leftMouseDown 立刻武装那条一致:热区还没上报上来时按下退回长按,也就不接。
            setLyricsCapture(insideLyrics && lyricsHotZoneLocal != nil && !isPositionLocked
                             && !placementMode.isPreset && !AppSettings.shared.overlayDragNeedsLongPress
                             && !clickReplayInFlight)
            // 锁定、长按模式也接(见 fontZoomCaptured)。
            refreshFontZoomCapture()
            if isAdjustingWidth, widthDrag == nil {
                let onEdge = hit == nil
                    && OverlayWidthDrag.edge(at: edgePoint, windowSize: frame.size) != nil
                if onEdge { captureEdge(window) } else { releaseEdgeCapture() }
            }
            // 穿透只在指针停在看得见的按钮(setControlCapture)、歌词文字(setLyricsCapture)、调整宽度时
            // 可拖的边(captureEdge)上,以及拖动武装期间收回,别处恒穿透。ignoresMouseEvents 是整窗 ×
            // 所有事件的一个布尔量,点击要它 false、滚轮要它 true:收回的地方滚轮靠
            // yieldPointerCaptureToScroll 让开。胶囊上的点击由下面 .leftMouseDown 分支按各按钮矩形分发。

        case .leftMouseDown:
            // 别在这里留逐次点击的常驻日志:一天两千多行、能占 App 侧落盘量一半。要看点击几何就临时加,
            // 跑 log stream 看。
            // 胶囊上的点击由我们自己分发:窗口常年点击穿透,SwiftUI 收不到任何事件。
            // 必须排在下面那条 guard 之前 —— 那条会因为 insideHotZone 直接 return。
            if controlsShown, let id = OverlayControlHitTest.control(at: localPoint, in: controlRectsLocal) {
                clickControl(id, at: loc)
                return
            }
            if isAdjustingWidth, let edge = OverlayWidthDrag.edge(at: edgePoint, windowSize: frame.size) {
                cancelPendingPress()
                dragReleaseAnchor = nil
                widthDrag = (edge, loc.x, baseFrame(of: window))
                captureEdge(window)
                return
            }
            guard frame.contains(loc), !insideHotZone else { return }
            // 预设模式(顶部 / 底部居中):不武装也不起长按计时,只记下按在**歌词文字**上的这一下,
            // 等 .leftMouseDragged 看它有没有真的拖出 presetDragIntentDistance —— 拖了才给「已固定」
            // 反馈。别在这里(长按拖动关着时)直接给反馈,那会变成「一点击就触发」;单击本该
            // 原样穿透到桌面,什么都不说。按在四周透明区域的按下不记(拖桌面图标路过窗口不该抖)。
            if placementMode.isPreset {
                if let zone = lyricsHotZoneLocal, zone.contains(localPoint) {
                    pressStartLocation = loc
                    presetDragRejectedThisPress = false
                }
                return
            }
            pressStartLocation = loc
            longPressTimer?.invalidate()
            // 「长按拖动」关掉时:压在**歌词文字**上拖出一小段就武装,压在四周空白上什么都不做
            // (那次点击照旧穿透到桌面)。靠歌词热区(lyricsHotZoneLocal)区分"想拖窗口"和"想点桌面",
            // 不用时长:窗口常年点击穿透,"按下就拖"要是覆盖整窗,整个窗口区域都会吃掉点击。
            // 热区还没上报上来时(刚显示/这一轮没有文字)退回长按,别让"按下就拖"覆盖整窗。
            // 按下时还分不出单击和拖动:拖出 OverlayClickReplay.dragStartDistance 才武装(.leftMouseDragged),
            // 不到就松手算单击、补发给下层(.leftMouseUp)。按下就武装的话,单击也会描一圈边、换布局、被吞掉。
            if !AppSettings.shared.overlayDragNeedsLongPress,
               let zone = lyricsHotZoneLocal, zone.contains(localPoint)
            {
                pendingLyricsPress = PendingPress(location: loc, modifiers: modifiers, clickCount: clickCount,
                                                  swallowed: local)
                return
            }
            let timer = Timer(timeInterval: longPressThresholdSecs, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.armDragIfStillPressed() }
            }
            RunLoop.main.add(timer, forMode: .common)
            longPressTimer = timer

        case .leftMouseDragged:
            if let drag = widthDrag {
                applyWidthDrag(drag, mouseX: loc.x, window: window)
                return
            }
            // 武装之后整段拖动都交给系统(performDrag),直到左键松开都算武装——这里只需要
            // 在"还没武装"这段时间处理"移动太多就取消长按判定"。
            guard !isDragArmed, let start = pressStartLocation else { return }
            let moved = hypot(loc.x - start.x, loc.y - start.y)
            if placementMode.isPreset {
                // 按在歌词上、拉出一段距离 = 明确在拖窗口 → 给一次「已固定」反馈(胶囊 + 抖动);
                // 这次按住之后再怎么拖都不重复,松手才复位。事件本身照旧穿透到下层。
                if !presetDragRejectedThisPress, moved > presetDragIntentDistance {
                    presetDragRejectedThisPress = true
                    rejectDragForPreset()
                }
                return
            }
            if pendingLyricsPress != nil {
                if OverlayClickReplay.isDrag(from: start, to: loc) {
                    pendingLyricsPress = nil
                    armDragIfStillPressed()
                }
                return
            }
            if moved > dragMoveTolerance {
                // 计时器还没到点,鼠标就已经挪动超过容差——这是想穿透到下层的普通拖拽
                // 手势(比如在桌面拖框选),不是想拖悬浮窗,取消长按判定。
                cancelPendingPress()
            }

        case .leftMouseUp:
            if widthDrag != nil {
                widthDrag = nil
                commitDraggedWidth(baseFrame(of: window).width)
                if OverlayWidthDrag.edge(at: edgePoint, windowSize: window.frame.size) == nil {
                    releaseEdgeCapture()
                }
                refreshFadeAfterMove()
                return
            }
            // 已经武装的情况下,松手的收尾由 startArmedDrag 盯着左键做(系统拖窗口时这个
            // mouseUp 不一定送到这里);这里只需要处理"还没到长按阈值就松手"这种提前取消的情况,
            // 以及按在歌词上没拖起来的单击。
            guard !isDragArmed else { return }
            let press = pendingLyricsPress
            cancelPendingPress()
            if let press { replayClickBelow(press, button: .left, upAt: loc) }

        case .rightMouseDown:
            // 歌词文字接管着点击时右键也落在这扇窗上(这扇窗没有右键菜单):记下,松开时补发给下层。
            let onLyrics = lyricsHotZoneLocal?.contains(localPoint) ?? false
            let onControl = OverlayControlHitTest.control(at: localPoint, in: controlRectsLocal) != nil
            pendingRightPress = local && onLyrics && !onControl
                ? PendingPress(location: loc, modifiers: modifiers, clickCount: clickCount, swallowed: true) : nil

        case .rightMouseUp:
            guard let press = pendingRightPress else { return }
            pendingRightPress = nil
            replayClickBelow(press, button: .right, upAt: loc)

        default:
            break
        }
    }

    // 长按阈值一到(或按住歌词拖出一小段)、鼠标仍按着,就把整段拖动移交给 AppKit 原生的窗口拖动
    // 机制(NSWindow.performDrag(with:)),不自己逐帧算 delta 调 setFrameOrigin。
    //
    // 原因:窗口在长按判定期间 ignoresMouseEvents 一直是 true(真穿透),物理按下
    // 那一刻的原始 mouseDown 因此从没被这个窗口收到过——那个真实事件已经被派发去了
    // 下层 App/桌面,没法"追认"回来。自己在监听器里手动追踪 dragged 事件、算 delta、
    // 调 setFrameOrigin,每一帧都要走一遍"WindowServer 派发事件→我们的监听器观察到→
    // 应用进程再发指令挪窗口"的来回,这条链路天然比原生拖动多好几层调度,拖起来有卡顿感,
    // 不是靠省掉个把 Task 调度就能追平的。
    //
    // 做法:武装这一刻先把 ignoresMouseEvents 收回 false(AppKit 对每个后续事件
    // 独立做命中测试,不是只在最初 mouseDown 时判一次——收回之后,只要物理左键还按着,
    // WindowServer 从下一次事件派发起就会把这次手势剩余的 dragged/up 事件判给这个
    // 窗口),再拿一个就地合成、时间戳为当下的 mouseDown 事件喂给 performDrag,把
    // 剩下的拖动过程完全交给 WindowServer 原生处理(跟"点背景直接拖"同一套机制,跟手不卡顿)。
    // performDrag 不一定等到松手才返回:系统接手拖窗口时它当场返回,松手要自己盯着左键等
    // (见 startArmedDrag)。
    private func armDragIfStillPressed() {
        // NSEvent.pressedMouseButtons 的 bit 0 对应左键——计时器触发这一刻鼠标左键
        // 必须还按着,否则说明 mouseUp 抢在计时器前面到了,不武装拖动。
        guard let window, pressStartLocation != nil, NSEvent.pressedMouseButtons & 1 != 0 else {
            cancelPendingPress()
            return
        }
        // 预设模式(顶部/底部居中)下位置由几何推导,不接拖动。正常情况下到不了这里 —— .leftMouseDown
        // 在预设模式下既不起长按计时也不立刻武装(反馈改由 .leftMouseDragged 按位移给,见那两处);
        // 这一道只是防御:万一模式在按住的半途切成预设,计时器到点也别把窗口拖走。
        if placementMode.isPreset {
            cancelPendingPress()
            return
        }
        // 换布局要挪窗口:等新布局画出来、窗口位置落到系统那边再开拖。马上开拖的话,系统按挪之前的
        // 位置算抓取点,一拖卡片就错开一格。
        if enterDrag(window) {
            let timer = Timer(timeInterval: dragStartRenderDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dragStartTimer = nil
                    self?.startArmedDrag()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            dragStartTimer = timer
            return
        }
        startArmedDrag()
    }

    /// 进入拖动状态,返回控制排这一下换没换边。拖动全程控制排放在卡片下方,卡片就是窗口顶边:系统拖窗口时把窗口顶边挡在
    /// 菜单栏底边,卡片正好贴到菜单栏,离菜单栏多远都跟手。换过去时窗口下挪一格、卡片不动;松手再按落点判。
    @discardableResult
    private func enterDrag(_ window: NSWindow) -> Bool {
        isDragArmed = true
        dragReleaseAnchor = nil
        if debugPointer == nil { window.ignoresMouseEvents = false }
        guard placementMode == .free, !controlsBelowCard else { return false }
        setControlsBelowCard(true, keepingCardIn: window)
        return true
    }

    /// 把这次按住交给系统拖窗口。系统接手之后 performDrag 当场返回、窗口由系统跟着鼠标挪,拖动还没完:
    /// 武装状态一直留到左键松开(期间不翻面、不存位置),松开才按落点放控制排、存位置(`finishArmedDrag`)。
    private func startArmedDrag() {
        guard let window else { return }
        // 等新布局画出来的那一小会儿里松了手或被取消:不拖,控制排按规则放回去。
        guard isDragArmed, NSEvent.pressedMouseButtons & 1 != 0 else {
            restorePointerCaptureAfterDrag()
            isDragArmed = false
            recomputeControlsBelowCard()
            cancelPendingPress()
            return
        }
        guard let syntheticDown = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: window.mouseLocationOutsideOfEventStream,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else {
            restorePointerCaptureAfterDrag()
            isDragArmed = false
            recomputeControlsBelowCard()
            cancelPendingPress()
            return
        }

        // 拖出一段才开拖时(按住歌词拖出 dragStartDistance、等新布局那一小会儿),指针已经走在前面:先把窗口挪过
        // 这一段,系统接手时按下的那一点照旧压在指针底下,不然整段拖动卡片都落后这一截。
        if let start = pressStartLocation {
            let now = NSEvent.mouseLocation
            if abs(now.x - start.x) >= 0.5 || abs(now.y - start.y) >= 0.5 {
                let frame = window.frame
                window.setFrameOrigin(NSPoint(x: frame.minX + now.x - start.x, y: frame.minY + now.y - start.y))
            }
        }
        dragFrameWhilePressed = window.frame
        window.performDrag(with: syntheticDown)
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finishArmedDrag()
            return
        }
        // 松手后窗口不再动时靠它认出松手;松手后系统接着挪窗口的话,didMove 观察者先认出来。
        let poll = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self?.finishArmedDrag()
            }
        }
        RunLoop.main.add(poll, forMode: .common)
        dragReleasePoll = poll
    }

    /// 拖动结束:按此刻的接管状态还原点击穿透,按落点放控制排,存这一次的最终落点。
    private func finishArmedDrag() {
        dragReleasePoll?.invalidate()
        dragReleasePoll = nil
        guard let window else {
            cancelPendingPress()
            return
        }
        restorePointerCaptureAfterDrag()
        // 实测把窗口拖到了哪儿,那就是新的锚点 —— 哪怕这次是在借来的屏上拖的,也从此
        // 以它为准(清掉标记,下面这次写盘才生效)。
        isBorrowingScreen = false
        isDragArmed = false
        // 落点以左键还按着时最后看到的位置为准,松手之后系统挪的那几帧不算。
        let released = OverlayPlacement.ReleaseAnchor(frame: dragFrameWhilePressed ?? window.frame, now: CACurrentMediaTime())
        dragFrameWhilePressed = nil
        if let origin = released.restoredOrigin(for: window.frame) { window.setFrameOrigin(origin) }
        // 拖动中没有翻面,卡片停在松手的地方:先按落点判一次(要翻就连窗口一起挪,卡片不动)。
        recomputeControlsBelowCard()
        dragReleaseAnchor = OverlayPlacement.ReleaseAnchor(frame: window.frame, now: CACurrentMediaTime())
        // 拖动中的中间位置不存(武装期间 didMove 观察者跳过 scheduleSavePosition),只存这一次最终落点。
        persistPosition(window.frame)
        cancelPendingPress()
        // 拖动中跳过的高度变化(见 updateHeight)。
        updateHeight(lastContentHeight)
        refreshFadeAfterMove()
    }

    /// 预设模式下拖动被拒的反馈:槽位胶囊 + 抖动,2.4 秒后收回(比 flashTransientHint 的 1.6 秒长——
    /// 这句话带模式名和去处,要读完)。触发点是 .leftMouseDragged 里"按在歌词上且拖出
    /// presetDragIntentDistance"(不是按下、不是长按到点);再按住再拖一次:文字续期、再抖一次。
    private func rejectDragForPreset() {
        let label = OverlayPlacementSegmentedControl.label(for: placementMode)
        placementLockNotice = String(format: L10n.t("位置已固定为「%@」，可在 ⚙ 菜单中更改"), label)
        placementLockShakeTick += 1
        placementLockNoticeTimer?.invalidate()
        placementLockNoticeTimer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.placementLockNotice = nil }
        }
    }

    /// 「调整宽度」模式开 / 关的唯一入口。锁定时开不了;关掉时把边缘捕获和拖到一半的状态都还原。
    func setAdjustingWidth(_ on: Bool) {
        let next = on && !isPositionLocked && (window?.isVisible ?? false)
        if !next {
            if widthDrag != nil, let window { commitDraggedWidth(baseFrame(of: window).width) }
            widthDrag = nil
            releaseEdgeCapture()
        }
        if isAdjustingWidth != next { isAdjustingWidth = next }
    }

    private func captureEdge(_ window: NSWindow) {
        if !edgeCaptured {
            edgeCaptured = true
            // 收回穿透之后指针事件由窗口自己收,本地监听器要靠它才看得到移动、判断何时离开边缘。
            window.acceptsMouseMovedEvents = true
            window.ignoresMouseEvents = false
            // App 在后台,不开这个 `NSCursor.set()` 不生效,见 `BackgroundCursor`。
            BackgroundCursor.setEnabled(true, for: ObjectIdentifier(self))
            // 前台 App 重绘时会把光标换回它自己的(真机上是终端的 I 形),指针停着不动也会被改掉;
            // 压在边上的这段时间定时重设。
            let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated { NSCursor.resizeLeftRight.set() }
            }
            RunLoop.main.add(timer, forMode: .common)
            edgeCursorTimer = timer
        }
        NSCursor.resizeLeftRight.set()
    }

    private func releaseEdgeCapture() {
        guard edgeCaptured else { return }
        edgeCaptured = false
        edgeCursorTimer?.invalidate()
        edgeCursorTimer = nil
        restorePassthroughIfIdle()
        NSCursor.arrow.set()
        BackgroundCursor.setEnabled(false, for: ObjectIdentifier(self))
    }

    /// 拖动中每一帧:按 `OverlayWidthDrag.resizedFrame` 算新 frame,高度 / y 沿用此刻的窗口(拖的
    /// 过程中折行变了,高度会跟着变),直接设上去(不走动画),宽度同步写回设置 —— 编辑台、抽屉、
    /// 菜单栏面板那几根宽度滑杆读的都是它。预设位置下对称伸缩,中心不动。
    private func applyWidthDrag(
        _ drag: (edge: OverlayWidthDrag.Edge, startX: CGFloat, startFrame: NSRect),
        mouseX: CGFloat, window: NSWindow
    ) {
        let range = CGFloat(OverlayEditorStage.widthRange.lowerBound)...CGFloat(OverlayEditorStage.widthRange.upperBound)
        var next = OverlayWidthDrag.resizedFrame(
            start: drag.startFrame, edge: drag.edge, deltaX: mouseX - drag.startX,
            symmetric: placementMode.isPreset, widthRange: range,
            visibleFrame: Self.hostVisibleFrame(of: drag.startFrame))
        let current = baseFrame(of: window)
        next.origin.y = current.origin.y
        next.size.height = current.height
        guard next != window.frame else { return }
        // 高度动画在飞时它的目标 frame 还是旧宽度:同步改成这一帧,不然下一次换行的 updateHeight 按旧宽度
        // 算,窗口宽度会弹回去一下。
        if animatingTargetFrame != nil { animatingTargetFrame = next }
        window.setFrame(next, display: true)
        NSCursor.resizeLeftRight.set()
        // 宽度写回设置按节流来,松手时再补最后一次(commitDraggedWidth):每帧都写的话,每帧一次全局发布、
        // 一次 UserDefaults 写入,外加所有订阅方(这扇窗自己三条、开着的设置页编辑台)跟着重算。
        // 设置页那根宽度滑杆同样是「拖动中只改本地、松手才落盘」。
        let now = CACurrentMediaTime()
        if now - lastWidthCommitTime >= Self.widthCommitInterval {
            lastWidthCommitTime = now
            commitDraggedWidth(next.width)
        }
        recomputeHitRegions()
    }

    /// 拖宽度期间写回设置的最小间隔(秒)。卡片里跟宽度走的几何(对唱留白等)按这个频率跟上。
    private static let widthCommitInterval: CFTimeInterval = 0.15
    private var lastWidthCommitTime: CFTimeInterval = 0

    private func commitDraggedWidth(_ width: CGFloat) {
        let value = Double(width)
        if AppSettings.shared.overlayWidth != value { AppSettings.shared.overlayWidth = value }
    }

    private func cancelPendingPress() {
        longPressTimer?.invalidate()
        longPressTimer = nil
        pressStartLocation = nil
        pendingLyricsPress = nil
        pendingRightPress = nil
        isDragArmed = false
        presetDragRejectedThisPress = false
        // 布局已经为这次拖动换过、还没开始拖,或者系统还在拖(左键没松)时被叫到(锁定、隐藏):
        // 作废这次拖动,按此刻的接管状态还原点击穿透,控制排按规则放回去。
        if let pending = dragStartTimer {
            pending.invalidate()
            dragStartTimer = nil
            restorePointerCaptureAfterDrag()
            recomputeControlsBelowCard()
        }
        if debugDragging {
            debugDragging = false
            recomputeControlsBelowCard()
        }
        if let poll = dragReleasePoll {
            poll.invalidate()
            dragReleasePoll = nil
            restorePointerCaptureAfterDrag()
            recomputeControlsBelowCard()
        }
    }

    // 屏幕配置变化后对一次账。判断/夹取的几何都在 OverlayPlacement(LyrimuseCore)里,
    // selftest 覆盖 ——"拔掉/插回"这个瞬间没法在单测外复现,纯函数是唯一能覆盖它的手段。
    //
    // 两个方向,顺序要紧:
    // ① 盘上那个锚点现在**看得见**,而窗口不在那儿 → 送回去。两种情形合并成一支:
    //    · 正在借屏显示(外接屏插回来/睡醒了);
    //    · 「锁定位置」开着 —— 那时位置由锚点唯一决定,窗口偏离了只可能是系统在显示器消失
    //      时替我们搬的家(用户挪不动,见 PositionSaveSource),搬回来。
    // ② 当前位置看不见了(那块屏刚被拔掉)→ 借主屏显示,但**不写盘**(见 isBorrowingScreen)。
    //
    // 不做的事:未锁定、也没在借屏,而窗口好端端待在某块屏上时,一律不动它 —— 不"归位"、
    // 不跟焦点跑(「所在屏幕:跟随当前窗口」那一支除外)、不按主屏重排。这类自动搬家一累积,
    // 悬浮窗就会在主屏和副屏之间来回跳。
    private func reconcilePlacementWithScreens() {
        guard let window else { return }
        dragReleaseAnchor = nil
        settleFrameAnimation(window)
        let screens = Self.allScreenAreas()
        // 改分辨率、切菜单栏自动隐藏、Dock 换边时窗口不一定挪,但它离菜单栏还有多远变了:控制排该放卡片上方
        // 还是下方要重判,不然可能被菜单栏盖住。(窗口真挪了的话 didMove 那边还会再判一次,判等所以无妨。)
        recomputeControlsBelowCard()

        // 跟随当前窗口:没有"借屏"和"送回锚点那块屏",屏幕变了就在焦点屏上重新落位。
        if followsActiveScreen {
            isBorrowingScreen = false
            activeScreen.follow(force: true)
            return
        }

        // 预设模式:位置由几何推导,对账 = 在该在的那块屏上按预设重算。Dock 改大小 /
        // 换边 / 开关自动隐藏也走这条通知(visibleFrame 变了),所以"Dock 之上"能跟着 Dock 走。
        if placementMode.isPreset {
            reconcilePresetPlacement(window: window, screens: screens)
            return
        }

        if let home = Self.homeFrame(size: window.frame.size),
           OverlayPlacement.isSufficientlyVisible(frame: home, screens: screens) {
            // 锁定态的纠正判据故意收得很紧:**只有"窗口现在待的屏跟锚点那块屏不是同一块"**
            // 才搬。同屏内几个 pt 的偏差(别处的动画/钳制留下的)一律不管 —— 要防的是
            // 跨屏搬家,为了对齐锚点去发一次无谓的位移只会制造新的跳动。
            let movedToAnotherScreen =
                OverlayPlacement.hostVisibleFrame(of: window.frame, screens: screens)
                    != OverlayPlacement.hostVisibleFrame(of: home, screens: screens)
            if isBorrowingScreen || (isPositionLocked && movedToAnotherScreen) {
                isBorrowingScreen = false
                // 锚点的顶边要配上存它时的翻面状态,卡片才回到原来的位置。
                controlsBelowCard = Self.savedControlsBelow(windowFrame: home)
                window.setFrameOrigin(home.origin)
                return
            }
        }

        // 有锚点、但锚点那块屏一块都看不见了,而窗口此刻好端端在另一块屏上 —— 那是系统在显示器消失时替我们
        // 搬的家(预设模式那边同一条判断)。标记借屏:这次搬家触发的 didMove、之后换行的程序性 resize 都不写盘,
        // 锚点继续指着那块不在的屏,它回来时上面 ① 那一支把窗口送回去。已经排着的那次落盘也作废。
        if Self.savedAnchor() != nil, Self.homeFrame(size: window.frame.size)
            .map({ !OverlayPlacement.isSufficientlyVisible(frame: $0, screens: screens) }) ?? true {
            isBorrowingScreen = true
            moveDebounceTimer?.invalidate()
            moveDebounceTimer = nil
        }
        guard let target = OverlayPlacement.repositionIfOffscreen(frame: window.frame, screens: screens) else {
            return
        }
        isBorrowingScreen = true
        window.setFrameOrigin(target)
        // 这个落点故意不落盘(scheduleSavePosition 在借屏期间直接返回):磁盘上留着的仍是用户
        // 自己拖出来的那个锚点,那块屏回来时上面 ① 那一支照它把窗口送回去。
    }

    // MARK: - 位置预设(OverlayPlacementMode)
    //
    // 三个入口,几何全在 OverlayPlacement.presetFrame(selftest 覆盖),这里只回答"在哪块屏上算":
    //   · 启动(presetOrigin):锚点还原出的落点在哪块屏,就在那块屏上按预设算 —— 锚点在预设模式下
    //     只承担"记住在哪块屏"这一件事(位置本身每次重算);没锚点 / 锚点那块屏不在 → 主屏。
    //   · 切模式(applyPlacementMode):窗口此刻在哪块屏,就在那块屏上算;切回「自由」什么都不动
    //     (锚点一直跟着写,当前位置就是锚点),只是从此按顶边长、内容贴顶。
    //   · 屏幕参数变化(reconcilePresetPlacement):沿用自由模式那套"借屏"语义 —— 锚点那块屏回来了
    //     就回去;窗口被系统搬到别的屏(锚点那块屏没了)就在现在这块屏上算但**不写盘**,免得一次
    //     拔屏把"在外接屏上"这条记忆永久改写成内置屏(04 章「多屏」一节的不变量在预设模式下同样成立)。
    //
    // 两条边界(刻意不做):不提供"选哪块屏"(要换屏:切回「自由」拖过去再切回预设);预设模式下
    // 宽度调整条照旧保持中心伸缩,预设的中心就是屏幕中心,天然对齐。

    /// 启动落位。`restored` 是按锚点还原(或救援)出来的左下角,只用来判断"在哪块屏"。
    private static func presetOrigin(mode: OverlayPlacementMode, restored: NSPoint, size: NSSize) -> NSPoint? {
        guard mode.isPreset else { return nil }
        let screens = allScreenAreas()
        let frame = NSRect(origin: restored, size: size)
        guard let host = OverlayPlacement.hostVisibleFrame(of: frame, screens: screens) ?? screens.first?.visibleFrame else {
            return nil
        }
        return OverlayPlacement.presetFrame(mode: mode, size: size, visibleFrame: host)?.origin
    }

    /// 用户在设置里切了模式。
    private func applyPlacementMode(_ mode: OverlayPlacementMode) {
        guard mode != placementMode else { return }
        placementMode = mode
        dragReleaseAnchor = nil
        recomputeControlsBelowCard()
        guard let window else { return }
        // 贴顶 / 贴底换了,内容块在窗口里的位置就换了;上报的内容坐标不会因此重发,得主动重算
        // (同 updateHeight 那条理由)。切成自由或顶部居中时 inset 归 0,重算一次同样对。
        recomputeHitRegions()
        guard mode.isPreset else { return }
        let current = baseFrame(of: window)
        let screens = Self.allScreenAreas()
        guard let host = OverlayPlacement.hostVisibleFrame(of: current, screens: screens) ?? screens.first?.visibleFrame,
              let target = OverlayPlacement.presetFrame(mode: mode, size: current.size, visibleFrame: host)
        else { return }
        if target != current { setFrameAnimated(window, to: target) }
    }

    /// 屏幕 / Dock 参数变了,预设模式下的对账。
    private func reconcilePresetPlacement(window: NSWindow, screens: [OverlayPlacement.ScreenArea]) {
        settleFrameAnimation(window)
        let current = baseFrame(of: window)
        let anchorHost = Self.homeFrame(size: current.size)
            .flatMap { OverlayPlacement.hostVisibleFrame(of: $0, screens: screens) }
        let currentHost = OverlayPlacement.hostVisibleFrame(of: current, screens: screens)
        let host: CGRect
        if isBorrowingScreen, let anchorHost {
            // 锚点那块屏回来了(外接屏插回 / 睡醒)→ 回去。
            host = anchorHost
            isBorrowingScreen = false
        } else if let currentHost {
            host = currentHost
            // 有锚点、但锚点那块屏一块都看不见了 —— 窗口是被系统搬到现在这块屏的,不是用户的意思:
            // 标记借屏,这次(以及之后在这块屏上的)落点都不写盘,锚点继续指着那块不在的屏。
            if Self.savedAnchor() != nil, anchorHost == nil { isBorrowingScreen = true }
        } else if let primary = screens.first {
            host = primary.visibleFrame
            isBorrowingScreen = true
        } else {
            return
        }
        guard let target = OverlayPlacement.presetFrame(mode: placementMode, size: current.size, visibleFrame: host)
        else { return }
        // 亚像素之内不动 —— 会白白触发一次 didMove → 位置持久化。
        if abs(target.minX - current.minX) < 0.5, abs(target.minY - current.minY) < 0.5 { return }
        window.setFrameOrigin(target.origin)
    }

    // MARK: - 所在屏幕:跟随当前窗口

    private func setFollowsActiveScreen(_ on: Bool) {
        followsActiveScreen = on
        activeScreen.reset()
        // 跟随模式下锚点就是窗口此刻在哪儿,借屏那套不再适用。
        if on { isBorrowingScreen = false }
        syncActiveScreenTracking()
    }

    /// 跟随开着、窗口该摆着(不算全屏时隐藏)时才盯焦点屏;开始盯的这一刻当场跟一次。每秒一次的兜底只在多屏时开,
    /// 屏幕数变了在屏幕参数通知里重判(`ActiveScreenFollower.update`,04 章决策 67)。
    private func syncActiveScreenTracking() {
        let wanted = followsActiveScreen && shownApartFromFullScreen
        activeScreen.update(wanted: wanted)
    }

    /// 把窗口落到焦点屏上:预设模式按预设在那块屏上重算,自由模式按屏内相对位置搬过去
    /// (`OverlayPlacement.relocated`)。`force`:窗口已经在焦点屏上也重新对一次(屏幕参数变了、刚打开开关)。
    private func moveToActiveScreen(_ active: NSScreen, force: Bool) {
        guard let window else { return }
        settleFrameAnimation(window)
        let target = active.visibleFrame
        let current = baseFrame(of: window)
        let screens = Self.allScreenAreas()
        let host = OverlayPlacement.hostVisibleFrame(of: current, screens: screens)
        let frame: CGRect
        if placementMode.isPreset {
            guard let preset = OverlayPlacement.presetFrame(mode: placementMode, size: current.size, visibleFrame: target)
            else { return }
            frame = preset
        } else if let host, host != target {
            frame = OverlayPlacement.relocated(frame: current, from: host, to: target)
        } else if host == nil {
            frame = OverlayPlacement.relocated(frame: current, from: screens.first?.visibleFrame ?? target, to: target)
        } else if force, let origin = OverlayPlacement.repositionIfOffscreen(frame: current, screens: screens) {
            frame = NSRect(origin: origin, size: current.size)
        } else {
            return
        }
        // 亚像素之内不动 —— 会白白触发一次 didMove → 位置持久化。
        if abs(frame.minX - current.minX) < 0.5, abs(frame.minY - current.minY) < 0.5 { return }
        dragReleaseAnchor = nil
        window.setFrameOrigin(frame.origin)
        recomputeControlsBelowCard()
        // 藏着(orderOut)的窗口换了屏不一定收到 didChangeScreen:因全屏藏着时搬到了别的屏,这里当场重判,不然一直藏着。
        refreshFullScreenCover()
    }

    private func scheduleSavePosition(_ source: PositionSaveSource) {
        // 借屏落位不是用户的意图,不许改写盘上的锚点(见 isBorrowingScreen)。程序性 resize
        // 动画的完成回调也走这条路,所以这层守卫必须放在最外面。
        guard !isBorrowingScreen else { return }
        // 锁定着还被挪了 = 不是用户挪的(见 PositionSaveSource)。不采纳为新锚点。
        if source == .windowMoved, isPositionLocked { return }
        moveDebounceTimer?.invalidate()
        let t = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            // 排队这 0.3 秒里可能刚进了借屏(显示器没了、系统搬了窗口):到点再核一次。
            guard let self, !self.isBorrowingScreen, let frame = self.window?.frame else { return }
            // 值没变就别写 —— 高度动画结束后 x/顶边恰恰都是不变量,不然每次换行都会落一笔跟盘上
            // 完全相同的字符串。
            self.persistPosition(frame)
        }
        RunLoop.main.add(t, forMode: .common)
        moveDebounceTimer = t
    }

    // 主屏排在第一个:窗口无处可去时的落脚点(见 OverlayPlacement 里的约定)。主屏取 `NSScreen.screens.first`
    // (带菜单栏的那块),不取 `NSScreen.main` —— 后者是键盘焦点所在的屏,救援落点会跟着焦点跑。
    private static func allScreenAreas() -> [OverlayPlacement.ScreenArea] {
        NSScreen.screens.map { OverlayPlacement.ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    // 这个 frame **自己落在**的那块屏的可见区域(相交面积最大的那块);一块都不沾时 nil。
    private static func hostVisibleFrame(of frame: NSRect) -> NSRect? {
        OverlayPlacement.hostVisibleFrame(of: frame, screens: allScreenAreas())
    }

    /// 盘上存着的锚点("x,顶边")。新键没有时读一次旧键(左下角 origin)做迁移。
    ///
    /// 迁移换算成"顶边"用的是 overlayDefaultHeight 而不是当次的窗口高度:读旧键的时机(convenience init)
    /// 窗口高度恰好就等于 overlayDefaultHeight,换算出的顶边正好等于旧版本这次启动会摆出的位置,
    /// 迁移这一步视觉上无感。
    private static func savedAnchor() -> (x: Double, top: Double)? {
        func parsePair(_ key: String) -> (x: Double, y: Double)? {
            guard let saved = UserDefaults.standard.string(forKey: key) else { return nil }
            let parts = saved.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return (parts[0], parts[1])
        }
        if let p = parsePair(overlayPositionKey) { return (p.x, p.y) } // 新键:第二个分量就是顶边
        if let p = parsePair(overlayPositionLegacyOriginKey) {
            return (p.x, p.y + Double(overlayDefaultHeight)) // 旧键:左下角 → 换算成顶边
        }
        return nil
    }

    /// 盘上锚点 + 当前窗口尺寸 = 窗口"应该在"的那个 frame(顶边对齐锚点)。没存过锚点时 nil。
    private static func homeFrame(size: NSSize) -> NSRect? {
        guard let anchor = savedAnchor() else { return nil }
        return NSRect(x: anchor.x, y: anchor.top - Double(size.height),
                      width: size.width, height: size.height)
    }

    /// 启动时把窗口摆在哪儿:位置在**任何**一块屏上看得见就原样保留;一块都看不见(窗口停在已经
    /// 拔掉的外接屏上)才夹回主屏,并且由调用方把这次落点标记成"借来的"、不写回磁盘。
    ///
    /// 别把存下来的位置无条件夹进 NSScreen.main.visibleFrame:停在外接屏上的锚点会被整个拽回内置屏,
    /// 用户拖回外接屏,下次启动再被拽走一次。
    private static func restoredPlacement(size: NSSize) -> OverlayPlacement.RestoredPlacement {
        let screens = allScreenAreas()
        guard let frame = homeFrame(size: size) else {
            let screenFrame = screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            return .init(
                origin: NSPoint(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height - 40),
                wasRescued: false
            )
        }
        return OverlayPlacement.restored(frame: frame, screens: screens)
    }
}
