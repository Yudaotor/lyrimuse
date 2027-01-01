import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

/// 灵动岛卡片的固定尺寸。
///
/// 放在泛型视图**外面**有两个原因:泛型类型不能有 static stored property(编译器直接
/// 拒绝);而且预览那边(SectionPreviewBars)要用同样的数值算容器高度,单独一个命名空间
/// 比从视图里翻出来更直白。
enum NotchMetrics {
    // 歌词行的高度不在这里:它是用户设置合成出来的(`NotchChromeSource.lyricRowHeight`),别再加一个固定常量 ——
    // 拿它去排版的地方会在用户调过「行高」之后跟卡片对不上。
    /// 副行关着时主行往上提的量。行框竖直居中时字的上下留白差不到 1px,可整行阴影朝下
    /// (下移 1、半径 2),看上去下面更窄;提 1pt 让字连同阴影落在歌词行正中。见 05 章决策 73。
    static let singleLineOpticalLift: CGFloat = 1

    static func sizing(screenTop: CGFloat, notchWidth: CGFloat, height: Double, centered: Bool,
                       placement: NotchLyricsPlacement, left: NotchEarModule, right: NotchEarModule,
                       fontSize: CGFloat, rowHeight: CGFloat, bottomProgress: Bool) -> NotchIslandSizing {
        let location = placement.presentation(currentLineInEar: NotchEarModule.currentLineInEar(left: left, right: right))
        return NotchIslandSizing(
            screenTop: screenTop, notchWidth: notchWidth,
            wantsControls: centered && left != .controls && right != .controls,
            topRowLyrics: location == .topRow,
            earLyrics: left.earLyric != nil || right.earLyric != nil || left == .title || left == .artist || right == .title || right == .artist,
            fontSize: fontSize, belowHeight: location == .belowRow ? rowHeight : (bottomProgress ? progressLineStrip : 0),
            requestedHeight: height)
    }

    @MainActor
    static func sizing(screenTop: CGFloat, notchWidth: CGFloat, settings: AppSettings) -> NotchIslandSizing {
        sizing(screenTop: screenTop, notchWidth: notchWidth, height: settings.notchLayoutHeight,
               centered: settings.notchCenteredControls, placement: settings.notchLyricsPlacement,
               left: settings.notchLeftEar, right: settings.notchRightEar,
               fontSize: CGFloat(settings.notchFontSize), rowHeight: settings.notchEffectiveLyricRowHeight,
               bottomProgress: settings.notchShowsProgressLine && settings.notchProgressLineStyle == .bottom)
    }
    /// 收听里程碑报喜面板(`NotchMilestonePanel`)的高度:报喜时卡片 = 顶行 + 这一块。窗口高度也按它兜底。
    static let milestonePanelHeight: CGFloat = 76
    /// 报喜碎屑从卡片下沿往下落的距离;窗口在报喜卡片下面至少留出 `milestoneConfettiReach`(最远落点 + 最大一片的边长)。
    static let milestoneConfettiDrop: ClosedRange<CGFloat> = 30...85
    static var milestoneConfettiReach: CGFloat { milestoneConfettiDrop.upperBound + 6 }
    /// 换歌翻牌:关着歌词行时,卡片为掉出来的那条歌名多长的高度(`NotchTrackDropStrip`)。
    static let trackDropHeight: CGFloat = 26
    /// 进度线:关着歌词行时卡片为它多长的高度(线在这一截的底部,见 `NotchProgressLine`)。
    static let progressLineStrip: CGFloat = 4

    /// 收起态(没在播放)单侧耳宽(`NotchEarMetrics.collapsedEarWidth`):左耳一枚小封面、右耳音浪(iPhone 灵动岛式极简形态,
    /// 歌名 / 播放键都收进 hover 展开卡)。
    static func collapsedEarWidth(contentTopInset: CGFloat) -> CGFloat {
        NotchEarMetrics.collapsedEarWidth(contentTopInset: contentTopInset)
    }
    // 以下同样是被泛型限制赶出来的固定尺寸(理由见类型注释)。
    // minWordDurationMs/wordEdgeSoftenBand 已随 wordGradient 收编进 WordKaraokeGradient
    // ——别在这里再留一份"看着在生效"的死常量,将来改 KaraokeFill 会静默失真。
    static let artworkLyricSpacing: CGFloat = 10
    /// 歌词行右端渐隐带的宽度。
    ///
    /// 跟 artworkLyricSpacing 同为 10pt 不是巧合:渐隐带的作用就是把"硬切口紧贴封面"
    /// 这 10pt 间隙里的突变摊开成一段过渡。13pt 半粗体下约合 1.5 个拉丁字符,再宽会开始
    /// 吃掉能读的内容。完整判据(为什么只在停在开头时给)见 MarqueeMath.trailingFadeWidth。
    static let lyricEdgeFadeWidth: CGFloat = 10
    static let artworkCornerRadius: CGFloat = 5
    /// 两只耳朵朝刘海那一侧的内缩。
    ///
    /// 顶行的排布是「左耳 + 刘海宽的空当 + 右耳」严丝合缝地铺满,于是右耳的左边界正好压在物理刘海的右沿上:装不下的歌手名
    /// (跑马灯,从左起)第一个字就贴着刘海黑边;左耳同理,长歌名会一直顶到刘海左沿。这 6pt 只吃进耳朵内部,不改耳宽、不动外缘的
    /// 音浪/卡片边距,代价是跑马灯可用宽度少 6pt(更容易触发滚动,而滚动本来就是长名字的正解)。
    static let earNotchInset: CGFloat = NotchEarMetrics.innerInset
    /// 卡片左右两侧的内边距(`topRow` 末尾那句 `.padding(.horizontal:)`)。
    ///
    /// 这是单侧值。三处按它算:那两句 padding、耳宽公式 `(卡片宽 − 刘海宽 − 2×它) / 2`、以及宽度下限
    /// `NotchLyricsWindowController.contentWidth`。下限要跟着耳朵配置现算,各写一份字面量必然漂。
    static let cardHorizontalPadding: CGFloat = 10
    /// 展开态那一列内容(曲目信息头部、歌词行 / 多行歌词、进度条、控制键)的左右内边距。展开态顶行也收到这里,两只耳朵的外沿跟它们
    /// 对齐(`NotchChromeSource.topRowPadding`)。
    static let expandedContentInset: CGFloat = 16
    /// 下方歌词行(连同盖在它上面的瞬态横幅)的左右内边距:稳态那份跟顶行两耳外沿对齐(`cardHorizontalPadding`),展开那份跟
    /// 展开态那一列内容对齐(`expandedContentInset`)。两份各读各的。见 05 章决策 177。
    static func lyricRowInset(expanded: Bool) -> CGFloat { expanded ? expandedContentInset : cardHorizontalPadding }
    /// 交给 Core `NotchCardLayout` 算卡片宽高的那几项尺寸;收起耳宽随顶行高度走,其余固定。
    static func cardLayout(contentTopInset: CGFloat) -> NotchCardLayout.Metrics {
        NotchCardLayout.Metrics(
            cardPadding: cardHorizontalPadding, contentInset: expandedContentInset,
            collapsedEarWidth: collapsedEarWidth(contentTopInset: contentTopInset),
            milestonePanelHeight: milestonePanelHeight, trackDropHeight: trackDropHeight, progressLineStrip: progressLineStrip)
    }
    /// 耳朵里「可配模块」与外缘那簇音浪之间的间距(音浪贴哪只耳朵可配,两只耳朵都用得到)。同样要进宽度下限的账(见 `minEarWidth`)。
    static let earWaveSpacing: CGFloat = 5
    /// 耳朵里的歌词(歌词 / 当前句 / 下一句)跟音浪之间的间距,同「中间」那一句跟耳朵模块之间的空。哪个模块用哪个间距读
    /// `NotchEarModule.equalizerSpacing`。见 05 章决策 177。
    static let earLyricWaveSpacing: CGFloat = NotchTopRowLyrics.earLyricGap
    /// 耳朵里那枚封面的边长(收起态右耳那枚、稳态耳朵配成「封面」时那枚,同一档)。
    ///
    /// **三处必须用这一份**:两处渲染 + 一处宽度下限(`NotchEarModule.minEarContentWidth`)。
    /// 下限要是按一个"够宽的估计值"给,选了封面的耳朵就会白占几个 pt —— 而这一整轮改动
    /// 要消掉的正是这种白占。
    /// 上限 32 那一档是歌词行末尾那枚,不走这里(耳朵只有 contentTopInset 那么高,放不下 32)。
    static func earArtworkSide(contentTopInset: CGFloat) -> CGFloat {
        NotchEarMetrics.artworkSide(contentTopInset: contentTopInset)
    }
    /// 没有曲目时左耳里那枚 App 图标的边长。比封面那一档**大 4pt**:macOS 的 App 图标
    /// 位图自带约 12% 的透明外边(1024 画布里圆角方块只占 824),同一边长下它看起来比封面缩了一圈,
    /// 补 4pt 让肉眼看到的方块跟封面那枚差不多大;上限钉在顶行高减 4,矮刘海机型上不顶到边。
    /// 没有曲目时那枚不进宽度下限的账,耳朵窄时按放得下多宽收(`NotchChromeSource.idleEarIconSide`)。
    static func earAppIconSide(contentTopInset: CGFloat) -> CGFloat {
        NotchEarMetrics.appIconSide(contentTopInset: contentTopInset)
    }

    /// 广告期间左耳那枚喇叭的**字号**。SF Symbol 按字号渲染、不是按边长,所以这里
    /// 给的不是 side —— 取封面那一档边长的 0.56 倍(约 13pt),视觉重量跟它要替代的那枚 23pt
    /// 封面小图接近,又不至于在只有一个符号时显得过重。下界 11 兜住极矮刘海。
    static func earAdIconSize(contentTopInset: CGFloat) -> CGFloat {
        NotchEarMetrics.adIconSize(contentTopInset: contentTopInset)
    }
}

extension View {
    /// 灵动岛前景文字(歌名、歌词、占位 ♪ 与状态文字)统一的那层投影:卡片底色跟着封面变,浅色封面上白字靠它托住。
    func notchTextShadow() -> some View {
        shadow(color: .black.opacity(0.45), radius: 2, y: 1)
    }
}

/// NotchLyricsView 需要从"承载它的那个东西"那里知道的全部几何/状态,一共就这几项。
///
/// 抽成协议是为了让同一份视图既能装进真窗口,也能装进「外观」页的预览里。别给预览另写一份简化渲染:真的那个有左耳歌名、右耳
/// 控件、中间给物理刘海让出的空当、歌词行末尾的封面缩略图、以及 hover 才展开的第三行,两份渲染必然越漂越远。
@MainActor
protocol NotchChromeSource: ObservableObject {
    /// 收起态(暂停 / 广告且没 hover):卡片只留顶行那一条,宽度收到两只耳朵(`NotchWindowRoot.cardWidth`),歌词行不渲染。
    var isCollapsed: Bool { get }
    var isExpanded: Bool { get }
    /// 物理刘海的宽度,顶行中间要给它让出空当。无刘海屏幕是 0。
    var notchWidth: CGFloat { get }
    var centeredControls: Bool { get }
    var earInsets: NotchEarInsets { get }
    var inlineHeaderEnabled: Bool { get }
    var screenTop: CGFloat { get }
    var contentTopInset: CGFloat { get }
    /// 这块屏是刘海屏还是岛屏(`NotchIsland`)。
    var island: NotchIslandPlacement { get }
    /// 卡片稳态 / 展开态的**真实**宽(经耳朵下限与「展开 ≥ 稳态」)。歌词行按形态各自定宽、以卡片中心为锚,
    /// 换形态时在原地交叉淡入淡出而不是跟着卡片边沿平移(见 `NotchLyricsView.lyricRowSlot`)。
    /// 真窗口是控制器 recomputeGeometry 算出的那两个数;编辑台由 NotchEditorStage 用同一套公式算好推进来。
    var steadyCardWidth: CGFloat { get }
    var expandedCardWidth: CGFloat { get }
    /// 歌词行的**实际**高度(`AppSettings.notchEffectiveLyricRowHeight`:设定值夹到装得下当前字号和副行为止)。
    /// 稳态、展开两份歌词行同高;卡片高度、展开区的位置、换歌歌名条、封面小图都按它。真窗口是控制器订阅三项设置
    /// 后镜像出来的值(`NotchWindowRoot` 只观察控制器);编辑台的替身现读设置。
    var lyricRowHeight: CGFloat { get }
    var textMetrics: NotchTextMetrics { get }
    /// 展开区里那行"下一句歌词预览"会不会渲染 —— 决定要不要给它留高度。
    /// 曲目级信号(这首歌有没有歌词),不是"此刻有没有下一句",理由见
    /// NotchExpandedMetrics.height 的注释。
    var expandedShowsLyricPreview: Bool { get }
    /// 展开区里那条迷你进度条会不会渲染(= 这首歌有没有时长)。
    var expandedShowsScrubber: Bool { get }
    /// 此刻有没有一首曲目(有歌名/歌手,或者正在放广告)。
    ///
    /// 决定歌词行整行要不要渲染 —— 压根没有曲目时那一行是**全空**的(两个占位 ♪ 已经
    /// 按同一个判据留白了),留着 44pt 纯白只是白占空间。
    /// 刻意不看"在不在播":暂停中仍然有曲目,歌名/歌词/封面都该照常显示。
    var hasTrack: Bool { get }
    /// 此刻在放的是不是广告。决定展开态头部换成广告状态加快捷操作那排键(`adStatusInHeader`,`adHeaderStatus`):
    /// 歌名、歌手、专辑、封面四项一律不画(`trackInfoShowsTrackFields`),歌词那一格不留;没展开时状态文字与倒计时在歌词行上
    /// (`adStatusColumn`)。
    /// 真窗口 = 控制器镜像的 `isAdBreakNow`(它同时也是 `isCollapsed` 的第三个输入);预览同源(`PlaybackCoordinator`
    /// 的 `isCurrentTrackAdBreak`),但不替门槛轮询登记需求(`NotchLyricsView.drivesAdSkipGate`)。
    var isAdBreakNow: Bool { get }
    /// 此刻在报的收听里程碑(真窗口 = 控制器镜像 `ListenMilestoneCenter.current`;预览恒 nil)。非 nil 时卡片高度换成
    /// 报喜面板那一档(`cardHeight`),顶行以下画报喜面板(`NotchMilestonePanel`)。
    var milestone: ListenMilestone? { get }
    /// 换歌翻牌里此刻掉出来的那条歌名(真窗口 = 控制器的 `trackDrop`;预览恒 nil)。关着歌词行时卡片为它多长
    /// `NotchMetrics.trackDropHeight`(`cardHeight(expanded:)`),开着时盖在歌词行上。
    var trackDrop: NotchTrackDrop? { get }
    /// 此刻有没有瞬态横幅(真窗口 = 控制器镜像 `NotchTransientCenter.banner`;预览恒 false)。关着歌词行时卡片为它多长
    /// `NotchMetrics.trackDropHeight`(`showsBannerStrip`),开着时横幅盖在歌词行上。
    var transientBannerActive: Bool { get }
    /// 要不要画底边那根进度线(`AppSettings.notchShowsProgressLine`)。关着歌词行时卡片为它多长 `NotchMetrics.progressLineStrip`。
    var showsProgressLine: Bool { get }
    /// 进度线画在底边还是沿耳朵(`AppSettings.notchProgressLineStyle`)。沿耳朵时卡片不为它变高。
    var progressLineStyle: NotchProgressLineStyle { get }
    /// 换歌翻牌:`key`(`NotchTrackDropRules.key`)这一首揭晓了没有(真窗口 = 控制器最近一次揭晓的那首;预览恒 true)。
    /// 耳朵里的封面换歌后等它为 true 才翻,跟歌名掉下来同一拍。
    func revealsTrack(_ key: String) -> Bool
    /// 用户要不要看歌词行(`AppSettings.notchShowLyrics`)。关掉时卡片只剩顶行那一条,
    /// 退化成贴着刘海的状态栏。
    ///
    /// 走 chrome 而不是让视图直接读 AppSettings:卡片高度(NotchWindowRoot)和内容渲染
    /// (NotchLyricsView)必须用同一个值,而 NotchWindowRoot 只观察 controller、不观察
    /// AppSettings(那是性能审计定的:别让无关设置写入打醒整卡)。真窗口那一侧
    /// 由控制器订阅设置后 @Published 出来,预览那一侧现读即可。
    ///
    /// 卡片按它排歌词行;真窗口上它还叠了「纯音乐/无歌词时收起歌词行」(`NotchVisibility.showsLyrics`),
    /// 要表达"用户选了不显示"的地方读 `lyricsLocationHidden`。
    var showsLyrics: Bool { get }
    /// 「歌词放在」是「不显示」(`AppSettings.notchLyricsLocation`)。只给展开态快捷操作那颗「显示 / 隐藏歌词」键用。
    var lyricsLocationHidden: Bool { get }
    /// 顶行两只耳朵之间那段歌词的宽度(`NotchCardLayout.topRowLyricsWidth`,有刘海时是刘海左右两段之和),0 = 不在顶行画歌词:
    /// 没选「中间」、耳朵里放着当前句,或这首被「纯音乐/无歌词时收起歌词行」收掉。此刻画不画看 `showsTopRowLyrics`。
    var topRowLyricsWidth: CGFloat { get }
    /// 要不要显示播放指示条(音浪)。同上,走 chrome 不直接读 AppSettings——它同时影响
    /// 渲染(NotchLyricsView.topRow)和宽度下限(NotchLyricsWindowController.minEarWidth)。
    var showsEqualizer: Bool { get }
    /// 音浪贴哪只耳朵的外缘。同上。
    var equalizerEar: NotchEqualizerEar { get }
    /// 用户要不要看展开区那行「下一句歌词预览」(`AppSettings.notchExpandedShowsNextLine`)。
    /// 跟 `expandedShowsLyricPreview`(这首歌有没有下一句)是两回事,两者都成立才画,见
    /// `showsExpandedLyricPreview`。同上,走 chrome 不直接读 AppSettings。
    var expandedShowsNextLine: Bool { get }
    /// 用户要不要看展开区那排播放控制键(`AppSettings.notchExpandedShowsControls`)。
    /// 跟 `expandedShowsNextLine`/`expandedShowsScrubber` 不一样的是:控制键不看曲目级
    /// 数据信号(播放/暂停/上一首/下一首任何时候都能点),纯粹是一个用户开关,不需要像
    /// `showsExpandedLyricPreview` 那样跟"这首歌有没有下一句"再取一次交集——这个属性
    /// 本身就是渲染判据,不用另包一层。
    var expandedShowsControls: Bool { get }
    /// 展开区「曲目信息头部」四个独立开关(封面/歌名/歌手/专辑),同上均走 chrome 现读设置。
    /// 这枚封面(`expandedTrackInfoShowsArtwork`)**不是**歌词行末尾那枚
    /// (`lyricRowShowsArtwork`/`lyricRowArtworkPosition`,走 `NotchPlayback` 而不是这个
    /// 协议)——两枚封面是独立开关,可以同时开,见 `AppSettings.notchExpandedShowsArtwork`。
    var expandedTrackInfoShowsArtwork: Bool { get }
    var expandedTrackInfoShowsTitle: Bool { get }
    var expandedTrackInfoShowsArtist: Bool { get }
    var expandedTrackInfoShowsAlbum: Bool { get }
    /// 头部右侧那排「快捷操作」(搜索歌词 / 显示歌词 │ 设置 / 关闭)要不要画。
    /// 跟头部四项同一条链路:它参与头部高度(`max` 里的第三块),所以必须走"镜像 + 重算几何"。
    var expandedShowsQuickActions: Bool { get }
    /// 快捷操作的格子(`AppSettings.notchQuickSlots`)。用了几行参与头部高度,走"镜像 + 重算几何"。
    var quickSlots: NotchQuickSlots { get }
    /// 桌面悬浮歌词开着没有(快捷操作「悬浮歌词」键的点亮)。
    var classicOverlayOn: Bool { get }
    /// 菜单栏歌词开着没有、悬浮歌词锁着没有(快捷操作那两颗键的点亮)。
    var menuBarLyricsOn: Bool { get }
    var overlayLocked: Bool { get }
    /// 播放器音量(调不了是 nil)、卡拉OK开没开、「喜欢」能不能点、打到哪个服务、喜欢了没有(快捷操作那几颗键用,`ListeningLoveCoordinator`)。
    var soundVolume: Int? { get }
    var karaokeOn: Bool { get }
    var loveAvailable: Bool { get }
    var loveService: ListeningService? { get }
    var loved: Bool? { get }
    /// 上一次喜欢没写成(那颗键换成叹号)。
    var loveFailed: Bool { get }
    /// 展开时多行歌词那一格的高度(`AppSettings.notchExpandedLyricListHeight`),关着「多行歌词」时为 0。
    /// 决定展开区高度,走"镜像 + 重算几何"那条链路(同 `lyricRowHeight`)。
    var expandedLyricListHeight: CGFloat { get }
    /// 没有曲目时展开出来那块空闲面板左边画什么(`NotchIdleLastTrack.panelShape`):真窗口还看「发现新播放器」挂没挂着,
    /// 编辑台预览不挂那条提议。面板高度再并上右边那排键用了几行,见 `idlePanelHeight`。
    var idlePanelShape: NotchIdlePanelShape { get }
    /// 快捷操作里那颗 ✕:关掉「灵动岛歌词」总开关。真窗口走 `setVisible(false)`(跟设置页开关、菜单栏
    /// 面板同一个唯一入口),预览里是空实现 —— 预览卡整块 `allowsHitTesting(false)`,本来也点不到。
    func closeFromQuickAction()
    /// 展开态头部点歌名 / 专辑名 / 歌手名:开 / 关 / 切换简介浮框(`NotchEditorialPanel`)。预览里是空实现,理由同上。
    func toggleEditorial(_ kind: EditorialCard.Kind)
    /// 「打开菜单栏面板」(空闲面板那颗、展开卡快捷操作那颗):开 / 关菜单栏面板,开在 `button` 正下方。预览里是空实现,理由同上。
    func toggleMenuBarPanel(from button: NSView?)
    /// 快捷操作那排(有曲目时在头部、没有时在空闲卡片上)正在就地编辑、「+」列表开着没有、正拖着一格。
    /// 预览里恒为 false:编辑只在真窗口里进(见 `NotchQuickEditMarker`)。
    var quickEditing: Bool { get }
    var quickAddPanelOpen: Bool { get }
    var quickEditDragging: Bool { get }
    /// 就地编辑里点 ×、拖动松手、点「+」、拖动开始 / 结束。真窗口跟 `debug/notch-quick-edit` 同一个入口,预览里是空实现。
    func quickEditRemove(_ cell: NotchQuickEdit.Cell)
    func quickEditMove(_ from: NotchQuickEdit.Cell, to: NotchQuickEdit.Cell)
    func toggleQuickAddPanel()
    func setQuickEditDragging(_ dragging: Bool)
    /// 「+」在卡片上挪了位置(`midX`:横向中点,窗口根视图坐标):开着的「+」列表横向跟过去。预览里是空实现。
    func quickAddAnchorMoved(midX: CGFloat)
    /// 顶行音浪点开的声音面板开着没有(音浪点亮)、点音浪开 / 关它。真窗口跟 `debug/notch-sound-panel` 同一个入口;
    /// 预览里恒为 false、空实现(预览卡整块不接点击)。
    var soundPanelOpen: Bool { get }
    func toggleSoundPanel()
    /// 本对象 `objectWillChange` 的转发,`NotchLyricsView` 订阅它(视图存的是存在类型,订阅不了协议本身)。
    var chromeChanges: NotchChromeChanges { get }
    /// 真窗口摆没摆出来,`NotchPlayback` 按它停发换句才变的那几项(`SurfaceFeedGate`)。编辑台预览没有,一直发。
    var feedGate: SurfaceFeedGate? { get }
    /// 卡片按哪份设置画。真窗口恒为 `AppSettings.shared`(用默认实现);编辑台预览在悬停预设卡时换成那套的不落盘副本
    /// (`NotchPresetHoverPreview`,05 章决策 192)。
    var lookSettings: AppSettings { get }
    /// `lookSettings` 换了哪份就发哪份(订阅时先发当前那份),`NotchPlayback` / 多行歌词按它重建读设置的订阅。nil = 永远是
    /// `AppSettings.shared`(真窗口)。
    var lookSettingsChanges: AnyPublisher<AppSettings, Never>? { get }
    /// 卡片外形的两个圆角改按这两个值画、不跟 `NotchCornerLive`(悬停预设时的预览);nil = 跟 `NotchCornerLive`。
    var cornerOverride: NotchCornerOverride? { get }
}

/// 把承载方的 `objectWillChange` 原样转发出来:承载方发一次,这里同步发一次,视图失效的时机跟直接订阅承载方一样。
/// 由承载方自己持有(`lazy var chromeChanges = NotchChromeChanges(self)`),只弱引用回去的订阅不成环。
@MainActor
final class NotchChromeChanges: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private var subscription: AnyCancellable?

    init<Source: ObservableObject>(_ source: Source) where Source.ObjectWillChangePublisher == ObservableObjectPublisher {
        subscription = source.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

extension NotchChromeSource {
    var feedGate: SurfaceFeedGate? { nil }
    var lookSettings: AppSettings { AppSettings.shared }
    var lookSettingsChanges: AnyPublisher<AppSettings, Never>? { nil }
    var cornerOverride: NotchCornerOverride? { nil }

    /// 把承载方此刻的状态填进 Core 的 `NotchCardLayout`:卡片宽高和各块画不画的公式都在那里(selftest 按数值断言),
    /// 下面这些属性只是转发。真窗口和编辑台读的是同一份。
    var showsBottomControls: Bool { expandedShowsControls && !centeredControls }

    func topRowIconInset(left: NotchEarModule, right: NotchEarModule) -> CGFloat {
        let waveModule = equalizerEar == .left ? left : right
        return max(left == .artwork || right == .artwork ? earInsets.artwork : 0,
                   showsEqualizer && !waveModule.yieldsEqualizer ? earInsets.equalizer : 0)
    }

    var inlineActions: [NotchQuickAction] {
        expandedShowsQuickActions ? quickSlots.inlineActions(centeredControls: centeredControls) : []
    }

    var usesInlineHeader: Bool {
        guard inlineHeaderEnabled, notchWidth == 0, hasTrack, !isAdBreakNow, !quickEditing,
              lookSettings.notchLeftEar == .artwork, lookSettings.notchRightEar == .none,
              !showsEqualizer || equalizerEar == .right else { return false }
        return NotchIslandSizing.fitsInlineHeader(
            width: expandedCardWidth, height: contentTopInset, centered: centeredControls,
            padding: NotchMetrics.expandedContentInset, artworkInset: earInsets.artwork,
            waveWidth: showsEqualizer ? EqualizerBars.width + earInsets.equalizer + NotchMetrics.earWaveSpacing : 0,
            actionsWidth: CGFloat(inlineActions.count) * CGFloat(NotchQuickAction.cellWidth + NotchQuickAction.cellSpacing))
    }

    var cardLayout: NotchCardLayout {
        NotchCardLayout(
            metrics: NotchMetrics.cardLayout(contentTopInset: contentTopInset), isCollapsed: isCollapsed, isExpanded: isExpanded, notchWidth: notchWidth,
            contentTopInset: contentTopInset, steadyCardWidth: steadyCardWidth, expandedCardWidth: expandedCardWidth,
            lyricRowHeight: lyricRowHeight, expandedLyricListHeight: expandedLyricListHeight, hasTrack: hasTrack,
            isAdBreak: isAdBreakNow, hasMilestone: milestone != nil, hasTrackDrop: trackDrop != nil,
            transientBannerActive: transientBannerActive, showsProgressLine: showsProgressLine,
            progressLineStyle: progressLineStyle, showsLyrics: showsLyrics,
            trackHasLyricPreview: expandedShowsLyricPreview, trackHasScrubber: expandedShowsScrubber,
            expandedShowsNextLine: expandedShowsNextLine, expandedShowsControls: showsBottomControls,
            trackInfoShowsArtwork: expandedTrackInfoShowsArtwork, trackInfoShowsTitle: expandedTrackInfoShowsTitle,
            trackInfoShowsArtist: expandedTrackInfoShowsArtist, trackInfoShowsAlbum: expandedTrackInfoShowsAlbum,
            expandedShowsQuickActions: expandedShowsQuickActions,
            expandedQuickActionRows: NotchQuickEdit.shownRowCount(quickSlots, visibleSlots: expandedQuickVisibleSlots, editing: quickEditing),
            textMetrics: textMetrics, inlineHeader: usesInlineHeader, idlePanelHeight: idlePanelHeight,
            topRowLyricsWidth: topRowLyricsWidth, centeredControls: centeredControls, quickEditHintHeight: quickEditHintHeight, islandEarGap: island.earGap)
    }

    /// 展开卡头部快捷操作一行看得见几格:按展开卡的真实宽度、封面和文字开着没有算(按设置算、不看广告态:广告期间文字项
    /// 不画,按那时的宽度算会多出几格,格子位置跟着跳)。画格子和留头部高度都读它,两处不能各算一份。
    var expandedQuickVisibleSlots: Int {
        NotchQuickAction.slotsThatFit(capacity: NotchQuickAction.capacity(
            contentWidth: Double(expandedCardWidth - 2 * NotchMetrics.expandedContentInset),
            showsArtwork: expandedTrackInfoShowsArtwork,
            showsText: expandedTrackInfoShowsTitle || expandedTrackInfoShowsArtist || expandedTrackInfoShowsAlbum,
            artworkSide: Double(NotchExpandedMetrics.trackInfoArtworkSide)))
    }

    /// 空闲卡片那排键按哪份格子画(关着「快捷操作」时是固定那排,`NotchQuickIdle.slots`)。
    var idleQuickSlots: NotchQuickSlots {
        NotchQuickIdle.slots(quickSlots, showsQuickActions: expandedShowsQuickActions)
    }

    /// 空闲卡片那排一行看得见几格:按展开卡的真实宽度、有没有上次那首(封面)算,扣掉格子左边另画的几颗键。
    var idleQuickVisibleSlots: Int { idleQuickLayout.visibleSlots }

    /// 空闲卡片那排格子左边另画的几颗(`NotchQuickIdle.layout`,放在画不出的格子里的也算没放)。
    var idleQuickLead: [NotchQuickAction] { idleQuickLayout.lead }

    private var idleQuickLayout: (lead: [NotchQuickAction], visibleSlots: Int) {
        NotchQuickIdle.layout(contentWidth: Double(expandedCardWidth - 2 * NotchMetrics.expandedContentInset),
                              showsLastTrack: idlePanelShape.showsLastTrack, slots: idleQuickSlots)
    }

    /// 此刻画着的那排看得见几格:有曲目时是头部那排,没有时是空闲卡片那排。就地编辑的放、移、对调和「+」列表都按它认格子。
    var quickVisibleSlots: Int { hasTrack ? expandedQuickVisibleSlots : idleQuickVisibleSlots }

    /// 就地编辑时按钮行下面那句说明折完多高(按展开卡内容区的宽),没在编辑是 0。整段编辑期间都按它留,说明收掉以后不缩。
    var quickEditHintHeight: CGFloat {
        guard quickEditing else { return 0 }
        return NotchQuickEditHint.height(contentWidth: expandedCardWidth - 2 * NotchMetrics.expandedContentInset)
    }

    /// 正在就地编辑,而且那句说明一行放不下。
    var quickEditHintWraps: Bool { quickEditHintHeight > NotchHintBubble.height(lineCount: 1) }

    /// 空闲面板此刻的高度:左边那几档并上右边那排键用了几行(编辑时两行)和按钮行下面那句说明。卡片高度(`cardLayout`)和面板的框读同一个值。
    var idlePanelHeight: CGFloat {
        idlePanelShape.height(actionRows: NotchQuickEdit.shownRowCount(idleQuickSlots, visibleSlots: idleQuickVisibleSlots,
                                                                       editing: quickEditing && !hasTrack),
                              hintHeight: hasTrack ? 0 : quickEditHintHeight)
    }

    var showsLyricRow: Bool { cardLayout.showsLyricRow }
    var showsTopRowLyrics: Bool { cardLayout.showsTopRowLyrics }
    var showsEarLyrics: Bool { cardLayout.showsEarLyrics }
    var showsBannerStrip: Bool { cardLayout.showsBannerStrip }
    var showsBottomProgressLine: Bool { cardLayout.showsBottomProgressLine }
    var showsEarProgressLine: Bool { cardLayout.showsEarProgressLine }
    var showsExpandedLyricPreview: Bool { cardLayout.showsExpandedLyricPreview }
    var showsExpandedLyricList: Bool { cardLayout.showsExpandedLyricList }
    var trackInfoShowsTrackFields: Bool { cardLayout.trackInfoShowsTrackFields }
    var showsExpandedTrackInfo: Bool { cardLayout.showsExpandedTrackInfo }
    var adStatusInHeader: Bool { cardLayout.adStatusInHeader }
    var expandedLyricCellHeight: CGFloat { cardLayout.expandedLyricCellHeight }
    var expandedTrackInfoHeight: CGFloat { cardLayout.expandedTrackInfoHeight }
    var expandedTrackInfoHeaderHeight: CGFloat { cardLayout.expandedTrackInfoHeaderHeight }
    var expandedExtraHeightMax: CGFloat { cardLayout.expandedExtraHeightMax }
    var topRowPadding: CGFloat { cardLayout.topRowPadding }
    /// 「中间」那一句左右两段之间的空当:刘海,岛屏上是给系统灵动岛留的空。
    var topRowLineGap: CGFloat { NotchTopRowLyrics.lineGap(notchWidth: notchWidth, islandEarGap: island.earGap) }
    /// 顶行中间看不见的那一段多宽:刘海,岛屏上是给系统灵动岛留的空。往上弹的提示气泡按它躲。
    var coveredTopWidth: CGFloat { max(notchWidth, island.earGap) }
    /// 两只耳朵朝里那一侧的内缩:画着「中间」那一句时让出 `NotchTopRowLyrics.earLyricGap`(跟 `topRowEarWidth` 算耳宽时同一份),
    /// 别的时候 `earNotchInset`。
    var earInnerInset: CGFloat {
        showsTopRowLyrics ? NotchTopRowLyrics.earLyricGap : NotchMetrics.earNotchInset
    }
    /// 耳朵里封面、没有曲目时那枚图标的边长。按稳态那只耳朵收(岛屏按收起那只,不往系统灵动岛那段溢出):收起、展开、
    /// 动画途中同一个大小,不重新光栅化。
    var earArtworkSide: CGFloat { fittedToSteadyEar(NotchMetrics.earArtworkSide(contentTopInset: contentTopInset)) }
    var idleEarIconSide: CGFloat { fittedToSteadyEar(NotchMetrics.earAppIconSide(contentTopInset: contentTopInset)) }
    private func fittedToSteadyEar(_ side: CGFloat) -> CGFloat {
        if island.isIsland {
            return min(side, NotchMetrics.collapsedEarWidth(contentTopInset: contentTopInset) - NotchMetrics.earNotchInset)
        }
        let padding = NotchMetrics.cardHorizontalPadding
        return NotchEarMetrics.fittedSide(side, earWidth: cardLayout.steadySpan.left - padding, cardPadding: padding,
                                          contentTopInset: contentTopInset)
    }
    /// 广告喇叭的字号。带「可跳过」提示时比耳朵里别的内容都宽,按此刻这一态的耳宽收。
    func adEarIconSize(hint: Bool) -> CGFloat {
        let size = NotchMetrics.earAdIconSize(contentTopInset: contentTopInset)
        let widthPerSide = hint ? NotchEarAdIconGlyphs.hintWidthPerSide : NotchEarAdIconGlyphs.widthPerSide
        if island.isIsland {
            return NotchEarMetrics.islandSide(size, widthPerSide: widthPerSide, cardWidth: cardWidth, earGap: island.earGap,
                                              cardPadding: topRowPadding)
        }
        return NotchEarMetrics.fittedSide(size, widthPerSide: widthPerSide,
                                          earWidth: earWidth(cardWidth: cardWidth), cardPadding: topRowPadding,
                                          contentTopInset: contentTopInset)
    }
    func earWidth(cardWidth: CGFloat) -> CGFloat { cardLayout.earWidth(cardWidth: cardWidth) }
    func earWidths(cardWidth: CGFloat, offset: CGFloat) -> (left: CGFloat, right: CGFloat) {
        cardLayout.earWidths(cardWidth: cardWidth, offset: offset)
    }
    var cardOffset: CGFloat { cardLayout.cardOffset }
    var cardWidth: CGFloat { cardLayout.cardWidth }
    var cardHeight: CGFloat { cardLayout.cardHeight }
    var showsCardEdge: Bool { cardLayout.showsCardEdge }
    func cardHeight(expanded: Bool) -> CGFloat { cardLayout.cardHeight(expanded: expanded) }

    /// 卡片此刻是否顶在**宽度下限**上:稳态真实宽已经贴着宽度滑杆能拖到的下界(`NotchLyricsWindowController.usableWidthRange`,
    /// 量化取整已经算在里面)。音浪独占耳朵时只有这个状态居中于可视耳朵段,其余一律贴外缘(`NotchWidthBounds.soloEqualizerInset`)。
    /// 真窗口和编辑台按各自的刘海宽、顶行高现算;0.5 只是浮点余量。
    var isCardAtMinimumWidth: Bool {
        steadyCardWidth <= NotchLyricsWindowController.usableWidthRange(
            notchWidth: notchWidth, contentTopInset: contentTopInset, settings: lookSettings).lowerBound + 0.5
    }

    /// 某一只耳朵此刻是否顶在自己的宽度下限上:两只耳朵恒等宽,同 `isCardAtMinimumWidth`。音浪独占耳朵时按它决定居中还是贴外缘。
    func isEarAtMinimumWidth(_ side: NotchEqualizerEar) -> Bool { isCardAtMinimumWidth }

    /// 「歌词放在」是「中间」,这首被「纯音乐 / 无歌词时收起歌词行」收掉也算。这时宽度下限为那一句抬过
    /// (`NotchLyricsWindowController.contentWidth`),顶着它不说明耳朵窄,音浪独占耳朵时不按它居中(05 章决策 185)。
    /// 跟 `isCardAtMinimumWidth` 抬下限读同一份设置。
    var placesLyricsInTopRow: Bool {
        let settings = lookSettings
        return settings.notchLyricsPlacement.presentation(currentLineInEar: NotchEarModule.currentLineInEar(
            left: settings.notchLeftEar, right: settings.notchRightEar)) == .topRow
    }

    /// 卡片外形要的几何(两个圆角设置另由 `NotchCornerLive` 给)。卡片自裁、纯色底、出场裁剪、编辑台虚线框四处都传这一个。
    var cardOutline: NotchCardOutline {
        NotchCardOutline(notchHeight: contentTopInset, collapsedHeight: cardHeight(expanded: false),
                         expandedHeight: cardHeight(expanded: true), isExpanded: isExpanded,
                         notchOffset: cardOffset, cornerOverride: cornerOverride, floating: island.floats)
    }
}

private struct NotchCardOffsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

/// 把卡片横移 `offset`(卡片中心比刘海中心往右偏多少),同时把这一帧的偏移写进环境(`notchCardOffset`):宽度和偏移走同一条
/// 弹簧,顶行左右耳宽和刘海里那枚胶囊按动画中的偏移排,刘海空当一直对着真刘海。偏移恒为 0(两耳等宽)时什么都不变。
/// 真窗口(`NotchWindowRoot`)和编辑台(`NotchEditorStage.card`)都挂它。见 05 章决策 160。
struct NotchCardOffsetEffect: ViewModifier, Animatable {
    var offset: CGFloat

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.notchCardOffset, offset)
            .offset(x: offset)
    }
}

extension EnvironmentValues {

    /// 卡片此刻(动画中)的中心比刘海中心往右偏多少,`NotchCardOffsetEffect` 写入。默认 0。
    var notchCardOffset: CGFloat {
        get { self[NotchCardOffsetKey.self] }
        set { self[NotchCardOffsetKey.self] = newValue }
    }
}
