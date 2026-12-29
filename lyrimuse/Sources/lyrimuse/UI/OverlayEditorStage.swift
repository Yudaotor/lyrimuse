import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// 「歌词显示 → 悬浮歌词」的**编辑台**:一块接近真实窗口尺寸的大画布,悬浮歌词直接在上面
// 改。渲染的是真正的 `LyricsOverlayView`(不是简化复刻件),行为跟桌面上那扇真悬浮窗
// 逐像素一致。设置行**不在这个文件里**,在 OverlayStyleSettingsRows.swift —— 它跟内容区
// 下面那几张卡是**同一份**实现,两个宿主只负责外壳,别在这里就地写一遍行(渲染和设置行走
// 两条路径就会漂,而且漏改不会编译报错)。
//
// 设计取舍见 docs/features/04-desktop-overlay.md「编辑台改造」。
//
// 当前几何:卡片高度由真视图上报的内容高度决定(`onContentHeightChange`,跟真窗口
// `updateHeight` 同一条 `max(120, ceil(h))` 口径),舞台高度按卡片高度加宽度调整条通道
// (`widthBarLaneHeight`)推出来,与 `overlayWidth` 本身无关 —— 同一份内容在不同窗宽下
// 内容高度一致,宽度只决定换不换行。`maxCardHeight`/`totalHeight` 的具体数值和出处见
// 它们各自的注释。
//
// 舞台上只有一张壁纸,按舞台宽度铺满、不随 `overlayWidth` 变化;窗口不自带壁纸
// (`showsDesktopUnderlay: false`),拖宽度调整条时背景纹丝不动。窗口边界由常驻虚线轮廓
// 标出 —— 它是"调整条正在改的是这扇窗的宽度"唯一的视觉锚点,别删。画布上没有任何直接
// 拖拽/点击热区:宽度走调整条,其余一律走工具栏。文字命中带
// 用真视图报上来的文字实际矩形(`onLyricsTextRectChange`)—— 编辑台本身不消费这个
// 回调,但真视图仍要上报,真窗口的「鼠标经过时避开」靠它当判据,别把上报那头也删了。
//
// 锁标(lockBadge)必须保留:它是「锁定位置」这个开关在编辑台上唯一的视觉产物。

/// 编辑台渲染真 `LyricsOverlayView` 时用的 chrome:凑齐它要的那四个状态,但**不建窗口、
/// 不碰 `LyricsOverlayWindowController.shared`**。
///
/// 不建窗是硬要求,不是优化:`.shared` 是 `static let`,哪怕只是读一个属性都会执行
/// init() 建出窗口并 orderFront —— 悬浮歌词关着的用户一打开设置页,桌面上就会凭空多出
/// 一扇(不可见但已经装好全局鼠标监听器和三个观察者的)窗。灵动岛那边的 `NotchPreviewChrome`
/// 是它的对应版本。
///
/// 它演的是"一扇静止的、没人把指针放上去的窗",只有一处例外:
/// - `isHoveringForControls` 平时是 false → 播放控制排不显示;拨「播放控制跟随主题」那一下变 true,
///     露 3 秒再收(`revealControls`),不然那颗开关在预览里看不出变化。 藏住它靠的是
///     `overlayCapsuleBackground(visible:)`,别把这个参数当装饰删掉:`SettingsPage` 的
///     `GlassEffectContainer` 会让 `.opacity(0)` 在玻璃渲染里失效,光靠这条是 false 挡不住
///     胶囊被画出来。那排按钮的点击由控制器按上报矩形自己分发(窗口常年
///     `ignoresMouseEvents`,视图里压根没有 Button),搬进设置页只画得出来、点不动。
/// - `isHoveringFadeZone` 恒 false → 编辑台里不能有任何东西驱动它:真视图对它的反应是
///     整卡淡掉(「悬停时淡化」),接进来会变成"想点它、它就躲"。
///   - `isDragArmed` / `showDragHint` 恒 false → 长按拖动和那条一次性手势提示都只有真窗口
///     才有,编辑台里没有对应的手势可武装。
@MainActor
final class OverlayPreviewChrome: ObservableObject, OverlayChromeSource {
    @Published private(set) var isHoveringForControls = false
    let isHoveringFadeZone = false
    /// 恒 false —— 控制排在编辑台里露出来也只是给人看颜色,不认指针;
    /// 它只影响"要不要冻住控制排的横向落点",预览里没有可冻的东西。
    let isHoveringControlPill = false
    /// 恒 nil —— 同上:编辑台里的控制排不认指针,没有可悬停的按钮。 别为了"让预览更生动"
    /// 把 `.onHover` 接进来:那排按钮在这里只画得出来、点不动(见类型头注),高亮一颗点不动的
    /// 按钮是在骗人。
    let hoveredControl: OverlayControlID? = nil
    let isDragArmed = false
    /// 恒 false:调宽度拖的是真窗口的边,编辑台有自己的宽度调整条。
    let isAdjustingWidth = false
    let showDragHint = false
    /// 恒 nil,理由同上一条:编辑台里没有能触发它的全局快捷键,预览也不该有副作用。
    let transientHint: String? = nil
    /// 恒 nil / 恒 0:编辑台里拖不了窗口,自然也没有"拖动被拒"这回事。
    let placementLockNotice: String? = nil
    let placementLockShakeTick = 0
    /// 编辑台画布没有真实屏幕坐标,判不了"是否顶到可见区顶边"——只跟着预设走,跟真窗口
    /// `LyricsOverlayWindowController.recomputeControlsBelowCard` 的「顶部居中」分支同一个条件。
    var controlsBelowCard: Bool { AppSettings.shared.overlayPlacementMode == .topCenter }
    /// 编辑台画布没有真实悬停(见 `isHoveringForControls`),真窗口那套
    /// "悬停中先攒着、悬停结束才生效"的滞后语义在这里无从谈起——直接跟原始设置值同步就够。
    var showHoverControls: Bool { AppSettings.shared.overlayShowHoverControls }

    /// 真窗口借这一下重读「喜欢」(要起 osascript 子进程)。预览里**故意空实现** —— 同
    /// `NotchPreviewChrome.setExpanded`,理由是同一条:预览不该产生任何副作用。
    /// 拨「播放控制跟随主题」露出控制排时会调到它。
    func controlsDidBecomeVisible() {}

    /// 编辑台里的控制排只给人看颜色,按下没有动作。
    func pressControl(_ id: OverlayControlID) {}

    /// 「排版」里三项间距拖动中的临时值,从 `OverlayRowSpacingDraft` 转发过来:拖动中只有编辑台预览跟着变,
    /// 真窗口等松手提交。
    @Published private(set) var rowSpacingDraft: OverlayRowSpacing.Values?
    private var rowSpacingDraftSub: AnyCancellable?

    /// 拨一下「播放控制跟随主题」后控制排露多久。
    private static let controlsRevealDuration: Duration = .seconds(3)
    private var controlsReveal = BriefReveal()
    private var followsThemeSub: AnyCancellable?

    init() {
        // 先去重再丢掉订阅时的当前值:「恢复默认」把本来就关着的开关再写一遍不算拨动。
        followsThemeSub = AppSettings.shared.$overlayToolbarFollowsTheme
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.revealControls() }
        rowSpacingDraftSub = OverlayRowSpacingDraft.shared.$values
            .removeDuplicates()
            .sink { [weak self] in self?.rowSpacingDraft = $0 }
    }

    private func revealControls() {
        let token = controlsReveal.begin()
        applyControlsReveal()
        Task { [weak self] in
            try? await Task.sleep(for: Self.controlsRevealDuration)
            guard let self else { return }
            self.controlsReveal.expire(token)
            self.applyControlsReveal()
        }
    }

    /// 离开这一页:立即收起,回来时预览仍是平时的样子。
    func hideControls() {
        controlsReveal.cancel()
        applyControlsReveal()
    }

    private func applyControlsReveal() {
        if isHoveringForControls != controlsReveal.isShown { isHoveringForControls = controlsReveal.isShown }
    }
}

/// 编辑台里真视图量回来的内容高度和各行矩形。值没变不发。
@MainActor
final class OverlayStageMeasurements: ObservableObject {
    @Published private(set) var contentHeight: CGFloat = 0
    @Published private(set) var rowRects: [OverlayContentRow: CGRect] = [:]

    func setContentHeight(_ height: CGFloat) {
        if height != contentHeight { contentHeight = height }
    }

    func setRowRects(_ rects: [OverlayContentRow: CGRect]) {
        if rects != rowRects { rowRects = rects }
    }
}

/// 舞台上按量回来的尺寸摆的那几层,只有它订阅 `OverlayStageMeasurements`。
private struct OverlayMeasuredLayers<Content: View>: View {
    @ObservedObject var measurements: OverlayStageMeasurements
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

@MainActor
struct OverlayEditorStage: View {
    /// 显式写 init 而不是靠合成的逐成员构造器:下面 `settings` 是 `private` 存储属性,
    /// 合成出来的逐成员构造器会跟着降成 private,SettingsView 那边就构造不出来了
    /// (灵动岛编辑台 NotchEditorStage 里那条 init 注释是同一件事。)
    ///
    /// (第十步之前它还带一个 `isFadePreviewActive` 入参,由宿主的「预演」按钮驱动。按钮和
    ///  那条状态机一起删了,见文件头第十步。)
    init() {}

    @ObservedObject private var settings = AppSettings.shared

    /// 渲染真 `LyricsOverlayView` 用的 chrome —— 不建窗口,见 OverlayPreviewChrome。
    ///
    /// (第八步之前,这里是三条 `PlaybackCoordinator` 的窄订阅
    /// `line`/`accent`/`isPlayingNow`,喂给简化画布。真视图自带 `OverlayPlayback` 那份窄
    /// 订阅代理、自己去取当前行/封面主色/播放状态,这三条跟着一起删了 —— 留着就是同一份
    /// 数据被订阅两次。)
    @StateObject private var chrome = OverlayPreviewChrome()

    /// 真视图报上来的"这次渲染需要多高"(onContentHeightChange)。
    ///
    /// 这是卡高**唯一**的来源,别再退回按字号估的公式:译文/罗马音/下一句三行、
    /// WrapLayout 换行出来的第二行、常驻的播放控制排槽位,任何一样都会让估算值偏低,
    /// 而偏低的直接后果是卡片底部被裁掉一截。
    private var overlayContentHeight: CGFloat { measurements.contentHeight }

    /// 当前开着哪个浮层(nil = 都没开)。可空枚举让"同时只开一个"成为类型上的事实:两个 NSPopover
    /// 同时摆出来会互相遮挡,各自的 transient 关闭时机还会打架。
    @State private var popover: StagePopover?

    /// 浮层高度上限 = 点开那一刻按钮那一行上沿到屏幕顶的距离(见 toolbarButton)。
    @State private var popoverMaxHeight: CGFloat = SettingsPopoverMetrics.defaultMaxHeight
    /// 浮层最多多宽(`StageTopProbe.popoverMaxWidth`),给了才分列。
    @State private var popoverMaxWidth: CGFloat?
    @State private var stageTopProbe = StageTopProbe()

    /// 真视图报上来的主行 / 读音 / 译文 / 下一句矩形(画布本地坐标,`canvasSpace`)。预览上的可点区域按它划,
    /// 见 cardHotspots。
    private var contentRowRects: [OverlayContentRow: CGRect] { measurements.rowRects }
    /// 上面两样存在这里。真视图每换一句都要报一遍,这里不订阅它(所以是 `@State` 不是 `@StateObject`),只有舞台上按它们摆的
    /// 那几层重算(`OverlayMeasuredLayers`),工具栏和真视图不跟着再求一遍。见 14 章决策 405。
    @State private var measurements = OverlayStageMeasurements()
    /// 指针此刻悬在哪块可点区域上(nil = 都没悬),只用来画高亮框。
    @State private var hoveredHotspot: CardHotspot.Kind?
    /// 当前这个浮层锚在哪:工具栏(从舞台上沿往上弹),还是预览上某块可点区域(从那块右侧弹)。跟 `popover`
    /// 一起构成"哪个浮层、开在哪":同一个浮层在两处各挂着一份 `.popover`,靠它保证同时只亮一份。
    @State private var popoverAnchor: PopoverAnchor = .toolbar
    /// 从预览上点开时那块区域的矩形,锚点停在这里(见 hotspotPopoverAnchor)。
    @State private var hotspotAnchorRect: CGRect = .zero

    private enum PopoverAnchor: Equatable {
        case toolbar
        case hotspot(CardHotspot.Kind)
    }

    /// 画布那层的命名坐标空间:真视图按它报各行矩形,可点区域按它摆。
    private static let canvasSpace = "overlayEditorCanvas"

    /// 用户此刻正按着宽度调整条(Slider 的 onEditingChanged)。
    ///
    /// 用途是把背景透明时那条常驻的窗口轮廓**加强**一档(见 windowEdgeOutline)——
    /// 第五步之前它是那条轮廓出不出现的**开关**,那是个错误:轮廓要先被看见,
    /// 用户才会想到"中间这块是一扇窗",拿"先去碰控件"当前提等于要求他先发现再被提示。
    ///
    /// (第六步之前这里是**两个** Bool、左右握柄各一个:指针在两个握柄之间移动时,"进了新的"
    /// 和"离开旧的"谁先到不由我们控制,单值状态会被后到的那个"离开"清成 nil。调整条只有一个、
    /// 来源也只有 onEditingChanged 一处,那条坑在这里不复存在。预览上的可点区域(`hoveredHotspot`)各块
    /// 互不重叠,单值状态够用。)
    @State private var adjustingWidth = false

    // MARK: - 度量

    /// 舞台下半部留给宽度调整条的通道高度(胶囊约 30pt + 底距 12pt)。
    ///
    /// 卡片只在**这条通道以上**的区域里居中(见 cardArea)。第八步之前卡高恒为 120、
    /// 居中放在整块舞台里,窗下天然剩得下这根滑杆;现在卡片会长高,不显式把这条通道
    /// 留出来的话,开满三行的卡片会直接压在滑杆上。
    private static let widthBarLaneHeight: CGFloat = 44

    /// 卡片那一格的高度 —— 也就是卡高的上限。**这是这一段几何的源头**,舞台高度由它推出来。
    ///
    /// 数字是实测的(真 `LyricsOverlayView` 套编辑台示例行,读音 / 译文 / 下一句全开、换行模式,
    /// 窗宽 300 时主句和下一句各折一次,取它报上来的内容高度;见 04 章决策 106):
    ///   - 31pt:描边关 226 / 偏细 245.2 / 标准 254.8 / 偏粗 264.4,都装得下
    ///   - 36pt:描边关 262 / 偏细 281.2 / 标准 290.8 / 偏粗 300.4,开着描边就超出,超出部分被裁
    /// 描边每档给每一行上下各加 2σ 的预留,所以开满六行时偏细 → 标准 → 偏粗各多 9.6pt。
    /// 装不下的照旧溢出、由舞台的 clipShape 裁掉底边,真悬浮窗不受影响(它按内容长高,见
    /// `LyricsOverlayWindowController.updateHeight`)。36pt 全开被裁是接受的代价(04 章决策 106)。
    ///
    /// 同一份内容、同一个换行行数下,高度跟 overlayWidth 无关 —— 宽度只决定换不换行。所以这里是
    /// 常量,别改成跟着卡高或窗宽变:舞台一动,整张壁纸就跟着上下动。
    ///
    /// 调高它要先算版面账:编辑台下面那张「悬浮歌词」总开关卡在 552pt 高的设置窗口里(可视内容
    /// 519pt)底下只余 10.5pt,这个数每加 1pt,总开关卡就往下挪 1pt;超过 10.5pt 开关露不全。
    /// 卡片在这一格里垂直居中(见 inCardSlot),装得下的配置里降低它只削掉卡片上下的壁纸留白。
    private static let maxCardHeight: CGFloat = 266

    /// 卡片可用的那一格。卡片在这一格里垂直居中。
    private static var cardAreaHeight: CGFloat { maxCardHeight }

    /// 编辑台画布区的高度 = 卡片那一格 + 调整条通道。
    ///
    /// **必须是常量**,不能跟着卡高自适应 —— 换行是宽度的函数,舞台高度一旦间接依赖
    /// overlayWidth,拖宽度调整条时整张壁纸就会跟着上下动。它现在只依赖 maxCardHeight 和
    /// widthBarLaneHeight 两个常量,跟 overlayWidth 没有任何关系。
    ///
    /// 它挂在**可滚动内容区**里(不是 safeAreaInset 上的固定头部),所以不像钉条那样受
    /// "高度一变整页就跳"的约束。
    static var stageHeight: CGFloat { cardAreaHeight + widthBarLaneHeight }

    /// 编辑台里那张卡的高度 —— **由真视图自己报**,不再按字号估。
    ///
    /// 地板 120pt 是真悬浮窗的默认/最小高度(LyricsOverlayWindowController 里的
    /// `overlayDefaultHeight`,那是个文件级 private 常量,取不到,只能同步一份;改那边
    /// 记得改这里),`max(120, ceil(h))` 这条口径跟真窗口的 updateHeight 逐字一致 ——
    /// 真窗口里单行歌词上方那片富余留白本身就是所见即所得的一部分。
    ///
    /// (第八步之前这里是 `max(120, OverlayPreviewBar.rawCardHeight)`,拿钉条那条
    /// `fontSize * 1.5 + 28` 兜底。那条公式既不含常驻的播放控制排槽位,也不含译文/罗马音/
    /// 下一句/换行,真视图一进来就不够用了。)
    ///
    /// 这条公式本身从第八步起就是对的,坏的是**喂给它的数**:第十一步之前
    /// `ContentHeightPreferenceKey` 的 reduce 是覆盖式的,真实高度会被别的分支贡献的
    /// `defaultValue`(0)冲掉,`overlayContentHeight` 恒为 0 → 卡高被摁在 120pt 的地板上 →
    /// `.clipped()` 把译文和下一句整个裁掉。看到"编辑台不画译文/下一句"先量这个数,别去查
    /// `OverlayPlayback` 的那几个显隐开关(实测它们一直是对的)。来龙去脉见那个 key 的注释和
    /// docs/features/04-desktop-overlay.md「编辑台改造」第十一步。
    private var cardHeight: CGFloat {
        min(max(Self.overlayWindowDefaultHeight, ceil(overlayContentHeight)), Self.maxCardHeight)
    }

    private static let overlayWindowDefaultHeight: CGFloat = 120

    /// 编辑台的示例行 —— 没在播放(或这首歌还没解析出歌词)时画它,理由见 OverlayPreviewLine。
    ///
    /// 三条附属文字(罗马音/译文/下一句)写成**自我说明**的句子而不是伪造的拼音/外文:
    /// 它们各自的字号(主字号的 0.65x/0.7x/0.7x)和不透明度(0.6/0.75/0.4)才是这里要预览的
    /// 东西,而"这一行是什么"直接写出来比让人猜更省事。`words` 传 nil —— 没在播放就没有真实
    /// 时间轴,逐字填色无从谈起(共用画布当初也是同一个取舍);`side` 传 nil,于是对唱装饰
    /// 不出现、对齐完全交给「对齐方式」覆盖决定,跟真窗口对没有演唱者标记的普通歌走的是
    /// 同一条路径。
    private static var previewLine: OverlayPreviewLine {
        OverlayPreviewLine(
            line: SyncedLyricLine(
                romanization: L10n.t("这里是读音示例"),
                translation: L10n.t("这里是译文示例"),
                mainText: L10n.t("这里是一句歌词示例"),
                words: nil, wordGroups: nil, side: nil),
            nextLineText: L10n.t("这里是下一句歌词示例"),
            nextLineRomanization: L10n.t("这里是读音示例"),
            nextLineTranslation: L10n.t("这里是译文示例"))
    }

    /// 宽度调整条那根滑杆有多长、整条胶囊离舞台底边留多远。
    ///
    /// 舞台底部那条 widthBarLaneHeight(44pt)高的通道专门留给它,卡片再高也压不到
    /// (见 cardAreaHeight)。滑杆 168pt 是"够得着又不顶宽"的量:整条胶囊连图标带读数约
    /// 260pt,而舞台最窄也有四百多 pt。
    private static let widthBarSliderWidth: CGFloat = 168
    private static let widthBarBottomInset: CGFloat = 12

    /// 窗口比编辑台还宽时,两端各盖多宽的一条渐隐带。
    ///
    /// 它是"没显示全"唯一的**视觉**信号(窗下那颗「预览两端未画全」提示胶囊只是文字兜底,见
    /// `overflowHint`):太窄看不出来,太宽会把歌词本身也糊掉;20pt 大约是一个汉字的量级。
    private static let overflowFadeWidth: CGFloat = 20

    /// 工具栏那一条的高度。26 是 `.bordered` 小按钮的自然高度量级 —— 写死而不是让它
    /// 自己撑,是因为整块的高度必须是常量(见 body 里 `.frame(height:)` 那段注释)。
    private static let toolbarHeight: CGFloat = 26

    /// 工具栏和画布之间的呼吸。比预览栏那套 `captionSpacing`(6)宽:工具栏是**可操作**的
    /// 一条,跟画布贴太近会让人分不清按钮属于工具栏还是画布。
    private static let toolbarSpacing: CGFloat = 10

    /// 整块(工具栏两行 + 画布)占的高度。
    ///
    /// **把舞台底下那行 caption 整个删了**(省 `captionSpacing` 6 +
    /// `captionHeight` 15 = 21pt),同一轮跟 `maxCardHeight` 288 → 266 一起把编辑台从 425
    /// 压到 382;版面余量见 `maxCardHeight` 那条注释,完整的高度账见 docs/features/04-desktop-overlay.md「编辑台改造」第十八步。
    /// 删得掉是因为那一行**常态是空字符串**:第六步起它只在"窗口比舞台还宽、两端确实没画全"
    /// 时写一句「预览两端未画全」,其余时候占着 21pt 什么都不显示。那句提示**搬进了舞台**
    /// (`overflowHint`,窗下那条通道的左端),不是删掉 —— 它是「超宽」两个必需信号里的一个
    /// (另一个是两端的渐隐带,见 `isOverflowing`)。
    /// **别改成"有提示时才加那 21pt"**:整块高度必须是常量(见 body 末尾那条
    /// `.frame(height:)` 的注释),而"超宽"恰恰是拖宽度调整条时会来回翻转的状态 —— 那样拖动
    /// 中整页卡片会跟着跳 21pt。搬进舞台正是为了让它出现/消失时整块高度一动不动。
    ///
    /// `* 2` 是**两行**工具栏(加第二行「行为」时改的,同 `NotchEditorStage`)。
    /// 第二行不是为了排版好看:第一行的横向预算早在加第三个入口时就量到了上限
    /// (见 `toolbar` 头上那条提醒——中文常见值 535pt / 可用 600pt,还要留给右边的「重置 ▾」),
    /// 第四颗按钮塞不进去。
    static var totalHeight: CGFloat {
        (toolbarHeight + toolbarSpacing) * 2 + stageHeight
    }

    /// 宽度的合法区间。
    ///
    /// **这里是三处的唯一真源**:「全部设置」抽屉那根滑杆、菜单栏快捷面板那根滑杆、
    /// 以及编辑台的调整条,全部 `in: OverlayEditorStage.widthRange`。不要在任何一处另写
    /// 字面量 —— 一处能产生别处够不到的值,用户下次一动另一根滑杆就会被弹回去,表现是
    /// "我调好的宽度自己变了"。
    ///
    /// 从 `420...1000` 扩到 `300...1400`(「配的 420 到 1000 的区间我感觉
    /// 不是很合理,没有覆盖最黄金的区域」)。参照这台机器的屏幕逻辑宽约 1470pt:
    /// 旧下限 420 ≈ 屏宽 29%,想要更窄的一条根本够不着;旧上限 1000 ≈ 68%,离"铺满一整屏"
    /// 也还差一截。新区间 ≈ 屏宽 20%~95%,两端都留到位。
    ///
    /// 两端必须是 `widthStep`(2) 的整数倍 —— `snap()` 先夹后量化,不是倍数会把值顶出界。
    /// 300/1400 都满足。另:超过编辑台 1:1 的可视上限(600)之后,编辑台会居中裁切并提示
    /// 「预览两端未画全」,这是预期行为,不是 bug。
    static let widthRange: ClosedRange<Double> = 300 ... 1400

    /// 宽度调整条的步长(pt)。
    ///
    /// 2pt 而不是抽屉/菜单栏那两根滑杆的 10pt:那两根是兜底通路、旁边没有实时预览,粗一点
    /// 反而好落值;编辑台这根紧挨着那扇跟着实时变宽变窄的窗,10pt 一格看得出来是在跳。2 这个
    /// 数是从删掉的拖拽握柄那边继承的(它按"单侧拖 1pt、宽度走 2pt"量化);再细到 1 只会让
    /// 真正落盘的写入翻倍,视觉上分辨不出来。
    static let widthStep: Double = 2

    /// 这扇窗现在有多宽(pt)。编辑台按它 1:1 画。
    ///
    /// 第六步之前这里叫 effectiveWidth,要在"拖动中还没落盘的临时值"和设置里的
    /// 真值之间二选一 —— 调整条是实时落盘的(见 widthBinding),不再有第二个真相。
    /// 拖动中的临时宽度(nil = 没在拖)。
    ///
    /// 这是**性能必需**,不是锦上添花。Slider 的 set 若直接写 `settings.overlayWidth`:
    /// step 是 2pt,从 300 拖到 1400 就是 550 次,每一次都要 ①`@Published` 广播一遍(整页所有
    /// 观察 AppSettings 的视图跟着重渲染)、②写一次 UserDefaults、③让真悬浮窗重新布局。而
    /// 编辑台里跑的是**真** LyricsOverlayView,每次还要重算 WrapLayout 换行、重新上报内容
    /// 高度 —— 一帧里塞这么多事,必卡。
    ///
    /// 拖动中每一格只动这个 `@State`(编辑台的窗框跟手),写回设置按 `lastWidthCommit` 节流,
    /// `onEditingChanged` 收到 false 时补最后一次。
    @State private var draggingWidth: Double?
    /// 拖动中上一次写回设置的时刻。卡片里跟宽度走的几何(对唱留白、长句拆开 / 短句合并的断句)读的是设置里的宽度,
    /// 只改 draggingWidth 的话拖动中它们一直按旧宽度算、松手才跳;按真窗口拖边改宽同一个间隔(0.15 秒)跟上。
    @State private var lastWidthCommit: CFTimeInterval = 0

    private var windowWidth: CGFloat { CGFloat(draggingWidth ?? settings.overlayWidth) }

    /// 这扇窗已经宽到被编辑台裁掉两端了吗?
    ///
    /// **编辑台按 1:1 真实 pt 画,不缩放**。而 overlayWidth 上限是 1000pt,
    /// 编辑台的可用宽度却被卡片列封死(`SettingsPage.maxCardColumnWidth` = 600,设置窗口再拖宽
    /// 这一列也不涨)—— 600pt 往上必然放不下。放不下时的取舍是**居中裁切**:
    ///   - 不缩放:缩放会让"看到的就是它在桌面上的实际大小"这个前提整个塌掉,而那正是这次
    ///     要修的问题本身;
    ///   - 裁切不需要解释:真实世界里本来就是"窗口摆在更宽的屏幕上",编辑台比窗口窄时看不到
    ///     全貌,跟用户在桌面上的经验一致;
    ///   - 不用横向滚动条:设置页整页自己还在纵向滚,里面再嵌一条横向滚动条很别扭,而且它会
    ///     诱导"滚着把内容读完"——这块画布要看的是尺寸感,不是内容。
    /// 代价是超宽时看不见窗口的左右边缘,所以必须补两个信号:两端渐隐(overflowFade)+ 窗下
    /// 那颗「预览两端未画全」提示胶囊(overflowHint)。少了它们,用户会以为"这扇窗就这么宽"。
    private static func isOverflowing(cardWidth: CGFloat, stageWidth: CGFloat) -> Bool {
        // 0.5 的余量:宽度量化到 2pt、舞台宽度是测出来的浮点数,差几个 0.0x 不该点亮渐隐带。
        cardWidth > stageWidth + 0.5
    }

    /// 舞台里**看得见**的那部分窗口有多宽。
    ///
    /// 超宽时窗口的左右边缘已经在舞台外面了,凡是要贴着窗口边缘摆的东西都得按这个宽度算 ——
    /// 现在只剩左下角那个锁标(见 lockBadge 的 clippedInset)。
    /// (第十步之前它还兜着两块命中区:SwiftUI 的 `clipShape` 只保证**画**不出去,不保证连命中
    /// 测试一起裁掉,不自己收窄的话用户点在编辑台外面的页面空白上也会弹出浮层。命中区删掉之后
    /// 这条没了作用对象,但结论对以后任何"贴着窗口边缘的可交互件"仍然成立。)
    private static func visibleCardWidth(cardWidth: CGFloat, stageWidth: CGFloat) -> CGFloat {
        min(cardWidth, stageWidth)
    }

    var body: some View {
        GeometryReader { geo in
            // 舞台宽度 = 容器给多少吃多少(卡片列上限 600pt)。两侧不给任何控件预留位置,
            // 1:1 放得下的宽度上限因此就是这一列的硬顶 600pt,常用宽度段都能按原尺寸摆下。
            let stageWidth = geo.size.width
            VStack(spacing: Self.toolbarSpacing) {
                toolbar
                    .frame(height: Self.toolbarHeight)
                    .editorToolbarGlassGroup()
                    .environment(\.editorToolbarHoldsSummaries, popover != nil)
                toolbarRow2
                    .frame(height: Self.toolbarHeight)
                    .editorToolbarGlassGroup()
                    .environment(\.editorToolbarHoldsSummaries, popover != nil)
                // 舞台底下没有 caption 那一行了(21pt,理由见 totalHeight),
                // 这里直接就是舞台本身。
                stage(stageWidth: stageWidth)
            }
            .frame(maxWidth: .infinity)
        }
        // GeometryReader 会贪心吃掉外部给的全部空间,所以高度必须在外面焊死;高度是常量,
        // 不依赖测量结果,不存在"读了尺寸又改尺寸"的布局回路。
        //
        // 卡高(cardHeight)从第八步起是**量出来的**,但整块的高度**仍然是常量** —— 舞台
        // 定高、卡片在舞台里长高变矮,外面这一层一动不动。这条不能破:编辑台挂在可滚动内容区
        // 里,它一变高,下面所有卡片都会跟着跳一下,而开关译文/罗马音这类操作恰恰会改卡高。
        .frame(height: Self.totalHeight)
        .onDisappear { chrome.hideControls() }
    }

    // MARK: - 工具栏

    /// 编辑台顶上第一行:三个「长什么样」的浮层入口 + 重置菜单。
    ///
    /// 三颗按钮放左边、「重置 ▾」推到右边:重置是一次性的破坏性动作,跟高频入口隔开一段距离,
    /// 少一点误点(设计稿也是把它从卡片里收进这个菜单的 ——"不适合摆在画布上被误点")。
    ///
    /// 工具栏按钮是各浮层的主入口。预览上那两块可点区域(`cardHotspots`:主行 → 「文字」,读音 / 译文 / 下一句
    /// → 「内容」)只是快捷方式:关着的那一行在预览里根本不存在,要打开它还得走这里。
    ///
    /// 分组:「主题」(内置主题 / 我的主题,「跟随封面」也在这里,见 `OverlayThemeSettingsRows` 头注)、
    /// 「字体」(字体 / 粗细 / 字号)、「颜色」(卡拉OK / 描边 / 毛玻璃三个开关 + 文字、未唱、描边、背景几种颜色)。
    /// 原来是「主题 / 文字 / 背景」,「文字」八行在往上弹的浮层里放不下,跟「背景」一起重分成后两组,按钮数不变。
    /// **顺序跟「全部设置」抽屉的渲染顺序逐字一致** —— 抽屉的职责是工具栏浮层的全量兜底通路,
    /// 两个宿主分组或顺序不一样,用户按记忆去另一边找就会落空。
    ///
    /// 横向够不够(别凭感觉重排):这一条的可用宽度就是卡片列宽 —— 窗口按 idealWidth 860 打开时 600pt(卡片列上限),
    /// 拖到 minWidth 760 时约 530pt。摘要的内容按"600pt 下中文读得完"来定(见 `EditorToolbarButtonLabel` 头注:字体不报
    /// 默认字体名、开关类只报数量、排版只报对齐);用户自选的长字体名、长主题名、英文和更窄的窗口仍会把摘要压短,
    /// 摘要那截的 `.layoutPriority(-1)` 保证先压它、标题始终完整,悬停给整句。
    ///
    /// **这一行是三颗,不是四颗**:右边还有「重置 ▾」,第四颗会把摘要压成「…」甚至挤掉标题。「排版」跟着「行为」
    /// 在第二行,见 `toolbarRow2`。
    ///
    /// 三颗按内容分宽(`EditorToolbarContentWidthRow`),摘要短的那颗不陪长的被截;这一组的布局优先级高于中间的空白,
    /// 先拿到「重置 ▾」以外的全部宽度。见 04 章决策 80。
    private var toolbar: some View {
        HStack(spacing: 8) {
            EditorToolbarContentWidthRow(spacing: 8) {
                // 图标沿用原「配色」那颗的 `circle.lefthalf.filled`:拆分之后"选配色主题"这件事
                // 归它,视觉上接得住用户对旧按钮的记忆。
                toolbarButton(
                    icon: "circle.lefthalf.filled",
                    title: L10n.t("主题"),
                    summary: OverlayStyleSummary.theme,
                    target: .theme
                )
                toolbarButton(
                    icon: "textformat",
                    title: L10n.t("字体"),
                    summary: OverlayStyleSummary.text,
                    target: .type
                )
                toolbarButton(
                    icon: "paintpalette",
                    title: L10n.t("颜色"),
                    summary: OverlayStyleSummary.color,
                    target: .color
                )
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            // 作用范围那句跟抽屉里那份(`OverlayAllSettingsDrawer.resetRow` 头注)**两个入口必须一字不差**。
            EditorToolbarResetMenu(form: .overlay, scope: L10n.t("仅恢复主题、字体、颜色和悬停时不透明度"))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
    }

    /// 工具栏第二行:「内容」「排版」「行为」「位置」「OBS」。
    ///
    /// 「你帮我和灵动岛设置页一样处理,放到上面的小按钮里面,点了出现下拉框」——
    /// 在此之前这三项(锁定位置 / 长按拖动 / 悬停时淡化)加上并进来的两行自动隐藏是编辑台
    /// **下面**一张常驻卡(`OverlayBehaviorBar`,已删除)。灵动岛那边同一批东西早就是工具栏
    /// 浮层,两个形态的同一类设置摆在两种形态里,是用户读到的不一致。
    ///
    /// 为什么另起一行、而不是当第一行的第四颗:第一行的横向预算是量过的上限(见 `toolbar`
    /// 头上那条提醒:中文常见值 535pt、可用 600pt,右边还有「重置 ▾」),再加一颗必然把摘要压成
    /// 「…」甚至挤掉标题。灵动岛那边也是同一个理由拆的两行(`NotchEditorStage.toolbarRow2`)。
    ///
    /// **又多了一颗**:「配色」拆成「主题」+「背景」之后第一行变四颗、按那笔
    /// 横向账必然超,于是把「排版」也挪下来。两颗仍然远低于第一行量到的三颗 535pt,不用重量。
    ///
    /// 这一行**不再是纯"设一次就不动"的项**了:「内容」「排版」在编辑台上
    /// 是看得见的。分行的依据从"看不看得见"退成了**横向预算**,如实记在这里 —— 别照着
    /// 「第二行 = 看不见的项」这个已经不成立的印象去重排。真要恢复那条语义,得先解决第一行
    /// 装不下四颗的问题(比如把摘要限宽从 140 收窄再离屏重量一遍),那是另一次改动。
    private var toolbarRow2: some View {
        EditorToolbarContentWidthRow(spacing: 8) {
            // 「内容」:主行下面画哪几行(读音 / 译文 / 下一句),见 OverlayContentSettingsRows。
            toolbarButton(
                icon: "checklist",
                title: L10n.t("内容"),
                summary: OverlayStyleSummary.content,
                detail: OverlayStyleSummary.contentDetail,
                target: .content
            )
            // 「排版」:摆哪边、放不下怎么办,是版面不是字形(判据写在 OverlayLayoutSettingsRows 上面)。
            // 图标 `text.justify` 就是设计稿里那个「≣」。
            toolbarButton(
                icon: "text.justify",
                title: L10n.t("排版"),
                summary: OverlayStyleSummary.layout,
                target: .layout
            )
            toolbarButton(
                icon: "switch.2",
                title: L10n.t("行为"),
                summary: SettingsToggleSummary.text(behaviorEntries),
                detail: SettingsToggleSummary.detail(behaviorEntries),
                target: .behavior
            )
            // 「位置」(自由 / 顶部居中 / 底部居中)。摘要就是当前模式名 —— 跟「排版」报「自动」是同一种"报当前取值"的摘要,
            // 不是开关摘要。
            toolbarButton(
                icon: "dock.rectangle",
                title: L10n.t("位置"),
                summary: OverlayPlacementSegmentedControl.label(for: settings.overlayPlacementMode),
                target: .placement
            )
            // 「OBS」:把悬浮歌词作为浏览器源输出给 OBS(19 章)。摘要报开没开。
            toolbarButton(
                icon: "video",
                title: L10n.t("OBS"),
                summary: settings.obsLyricsEnabled ? L10n.t("已开启") : L10n.t("未开启"),
                target: .obs
            )
            // 不放跟第一行「重置 ▾」等宽的隐藏占位:这一行五颗、第一行三颗,本来就对不成列,那块占位只会把摘要压成「…」。
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
    }

    /// 「行为」按钮摘要要数的那些开关。**跨两个枚举**:`OverlayBehaviorItem`(锁定位置 / 长按拖动 /
    /// 悬停时淡化 / 悬停时显示播放控制 / 全屏时隐藏)+ `AutoHideItem` 各项(截屏隐藏 / 暂停隐藏 / 无歌词隐藏 / 广告隐藏)。
    /// 项数跟着 `allCases` 走,这里不写死。
    ///
    /// **两个来源必须都算,而且要跟 `OverlayBehaviorSettingsRows`(「行为」浮层和抽屉「行为」组都调它)
    /// 的内容一致**:少算自动隐藏那几项不会编译报错,
    /// 只会让这颗按钮在它们开着时照旧显示「全部关闭」—— 一个会撒谎的派生值。灵动岛那边
    /// (`NotchEditorStage.behaviorEntries`)是同一个形状。
    ///
    /// 这里读的是 `binding(...).wrappedValue` 的 **get** 分支,而 `AutoHideItem` 的 get
    /// 必须是纯 AppSettings 读、一个 `.shared` 都不许有 —— 这句摘要在悬浮歌词**关着**的时候
    /// 照样求值(设置项刻意不跟总开关联动),碰一下控制器就会把整扇窗建出来。详见
    /// `AutoHideSettingsRows.swift` 里 `binding(for:)` 上那段。
    ///
    /// 「位置」三选一不算进来:它有自己的入口和摘要。
    private var behaviorEntries: [(title: String, isOn: Bool)] {
        OverlayBehaviorItem.allCases.filter { !$0.isAutoHide }.map { (title: $0.title, isOn: $0.binding.wrappedValue) }
            + AutoHideItem.allCases.map {
                (title: $0.title(for: .desktopOverlay), isOn: $0.binding(for: .desktopOverlay).wrappedValue)
            }
            + OverlayBehaviorItem.allCases.filter(\.isAutoHide).map { (title: $0.title, isOn: $0.binding.wrappedValue) }
    }

    /// 工具栏按钮。浮层挂在**这颗按钮**上、往上弹(`arrowEdge: .top`):箭头指着点的那颗,浮层盖住的是上面的工具栏和
    /// 页面标题,不碰预览(04 章决策 34、61)。别改成往下弹:按钮就在舞台正上方,往下弹正好压在预览上。
    ///
    /// NSPopover 在首选方向放不下时会自己翻到对面,所以高度必须封顶在"按钮那一行上沿到屏幕可用区顶"这段距离里:
    /// `StageTopProbe` 量的是舞台上沿,减去这一行到舞台上沿的距离(`rowOffsetAboveStage`)。内容更高就在浮层里滚动,
    /// 而不是让系统翻下来盖住预览。
    private func toolbarButton(
        icon: String, title: String, summary: String, detail: String? = nil, target: StagePopover
    ) -> some View {
        // 浮层开着时摘要量宽停住(`EditorToolbarHeldSummary`),拖「文字不透明度」这类改摘要的控件时这一行不重排、浮层不挪,
        // 按钮上的字照常换。
        EditorToolbarHeldSummary(summary: summary) { measured in
            Button {
                popoverMaxHeight = stageTopProbe.popoverHeightLimit(rowOffset: Self.rowOffsetAboveStage(target))
                popoverMaxWidth = stageTopProbe.popoverMaxWidth()
                popoverAnchor = .toolbar
                popover = target
            } label: {
                // 两行都按内容分宽,标签报文字本身的宽(`EditorToolbarContentWidthRow`)。
                EditorToolbarButtonLabel(icon: icon, title: title, summary: summary, detail: detail, fitsContent: true)
                    .measuring(measured)
            }
            .editorToolbarButtonStyle()
            .popover(isPresented: popoverBinding(target), arrowEdge: .top) {
                SettingsPopoverShell(title: target.title, width: target.width, maxHeight: popoverMaxHeight) {
                    popoverRows(for: target)
                }
                .environment(\.settingsPopoverMaxWidth, popoverMaxWidth)
            }
        }
    }

    /// 按钮所在那一行的上沿比舞台上沿高多少:第一行(主题 / 字形 / 颜色)隔着两行,其余在第二行。
    /// 跟 `toolbar` / `toolbarRow2` 里按钮的分行一致,挪了按钮要一起改。
    private static func rowOffsetAboveStage(_ target: StagePopover) -> CGFloat {
        switch target {
        case .theme, .type, .color: return (toolbarHeight + toolbarSpacing) * 2
        case .content, .layout, .behavior, .placement, .obs: return toolbarHeight + toolbarSpacing
        }
    }

    // MARK: - 浮层

    /// 舞台上沿的测量点,给浮层算高度上限(见 `toolbarButton`)。
    private var stageTopProbeAnchor: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(StageTopProbeView(probe: stageTopProbe))
    }

    private enum StagePopover: Hashable, CaseIterable {
        case theme
        case type
        case color
        case content
        case layout
        case behavior
        case placement
        case obs

        var title: String {
            switch self {
            case .theme: return L10n.t("主题")
            case .type: return L10n.t("字体")
            case .color: return L10n.t("颜色")
            case .content: return L10n.t("内容")
            case .layout: return L10n.t("排版")
            case .behavior: return L10n.t("行为")
            case .placement: return L10n.t("位置")
            case .obs: return L10n.t("OBS")
            }
        }

        /// 各浮层按自己内容的自然宽度取值。「主题」720:7 张预览卡排成一行,浮层更矮,更容易放进舞台上方;
        /// 「排版」600:对齐方式那组分段选择器加上不折行的标题,间距三格要放下英文「Romanization Spacing」;「字体」600:副行三格同「排版」的间距三格;
        /// 「内容」600:开关三格下面是大小三格,同「字体」的副行;「颜色」「行为」见下;「位置」420。
        var width: CGFloat {
            switch self {
            case .theme: return 720
            case .type: return 600
            // 「颜色」三组都是两列,一格要放下名字 + 「跟随封面」下拉 + 取色块(英文「Unsung Color」「Transparent」最长)。
            case .color: return 620
            case .layout: return 600
            case .content: return 600
            case .placement: return 420
            // 「OBS」浏览器源地址那一行要放下地址和「预览」「拷贝」两颗按钮。
            case .obs: return 460
            // 「行为」三列开关小块,名字两行内排下。各语言里最难排的是日语「悬停时显示播放控制」(ポインタを合わせたときに再生コントロールを表示),
            // 它 + 开关要两行排下;改宽度或改这几格的译文时按各语言重新量。
            case .behavior: return 800
            }
        }
    }

    /// 工具栏那一份 `.popover` 的开关:目标对、**而且**锚点是工具栏才亮 —— 同一个浮层从预览上点开时挂在
    /// `hotspotPopoverAnchor` 那一份上,这里必须保持关着,否则两份 NSPopover 会同时弹。
    private func popoverBinding(_ target: StagePopover) -> Binding<Bool> {
        Binding(
            get: { popover == target && popoverAnchor == .toolbar },
            // 只在关的是"自己"那一份时才清空:popover 已经切到别的目标时,旧那份收到的
            // isPresented=false 不该把新开的这个也一起关掉。
            set: { shown in
                if shown {
                    popoverAnchor = .toolbar
                    popover = target
                } else if popover == target, popoverAnchor == .toolbar {
                    popover = nil
                }
            })
    }

    @ViewBuilder
    private func popoverRows(for target: StagePopover) -> some View {
        switch target {
        case .theme: OverlayThemeSettingsRows()
        case .type: OverlayTypeSettingsRows()
        case .color: OverlayColorSettingsRows()
        case .content: OverlayContentSettingsRows(showsRowSizes: true)
        case .layout: OverlayLayoutSettingsRows()
        case .behavior: OverlayBehaviorSettingsRows()
        case .placement: OverlayPlacementSettingsRows()
        case .obs: OverlayObsSettingsRows()
        }
    }

    // MARK: - 画布区

    private func stage(stageWidth: CGFloat) -> some View {
        let cardWidth = windowWidth
        let visibleWidth = Self.visibleCardWidth(cardWidth: cardWidth, stageWidth: stageWidth)
        // 在闭包外面建好:量回来的值变了时下面几层重算,拿到的还是同一份值,真视图不用再求一遍 body。
        let live = liveView
        return ZStack {
            stageBackground
            desktopSurround(stageWidth: stageWidth)
            OverlayMeasuredLayers(measurements: measurements) {
                inCardSlot { canvas(live, visibleWidth: visibleWidth) }
                inCardSlot { windowEdgeOutline(cardWidth: cardWidth) }
                // 渐隐带压在卡片**和轮廓**上:它要糊掉的是"被裁掉的那条边",轮廓那两条横线在
                // 超宽时也一路顶到舞台边,不一起溶掉的话它们会在渐隐带里显得格外硬,反倒像
                // "窗口到这儿就完了"。
                if Self.isOverflowing(cardWidth: cardWidth, stageWidth: stageWidth) {
                    inCardSlot { overflowFade }
                }
            }
            // 调整条摆在最上面:它是**控件**不是内容,任何时候都不该被渐隐带糊掉(渐隐带只盖
            // 卡片那么高、落在 cardArea 里,跟窗下这条通道不重叠,这里是把层序写成显式约束)。
            // 先 padding 再 frame:反过来的话那 12pt 会加在"撑满舞台"的那一层外面,把整块顶高。
            widthBar
                .padding(.bottom, Self.widthBarBottomInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        // 宽度用**测出来的实际值**,不用 maxWidth: .infinity —— 后者遇到一个比它还宽的固定尺寸
        // 子视图(超宽的卡片)会被撑到子视图的尺寸,那样"裁切"就无从谈起了。高度是常量。
        .frame(width: stageWidth, height: Self.stageHeight)
        // 「预览两端未画全」跟调整条**同一条通道、同一个底距**,靠舞台右端摆,左端留给「未开启」。必须挂在这一层(舞台尺寸)
        // 的 overlay 上,不能放进上面的 ZStack:卡片超宽时 ZStack 被撑得比舞台还宽、再居中放进舞台,
        // 它的边落在舞台外面,贴着它摆的胶囊会被下面的圆角裁掉半截。
        // 两者横向不重叠:调整条那条胶囊总宽约 257pt(10×2 内边距 + 图标 10 + 8 + 滑杆 168
        // + 8 + 读数按「1400pt」留宽,各语言 39~43)居中摆,这颗提示胶囊最宽是英文「Preview clipped」约 105pt;舞台最窄
        // 约 499pt —— 胶囊离舞台边 120.5、提示占到约 117,只剩 3pt。提示文案加长、或要往这条通道里
        // 再塞第三样东西,先按这笔账重算一遍。
        .overlay(alignment: .bottomTrailing) {
            if Self.isOverflowing(cardWidth: cardWidth, stageWidth: stageWidth) {
                overflowHint
                    .padding(.trailing, Self.widthBarBottomInset)
                    .padding(.bottom, Self.widthBarBottomInset)
            }
        }
        .overlay(alignment: .bottomLeading) {
            PreviewOffBadge(isOn: settings.classicOverlayEnabled).padding(Self.widthBarBottomInset)
        }
        // 超出编辑台的部分在这里裁掉。裁在**舞台**的圆角上而不是给卡片自己套一层裁切:卡片没
        // 超宽时这一层什么也不做,超宽时切出来的边正好贴着编辑台的边框,像是"窗口伸出去了"。
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // 舞台自己那条发丝描边挪到裁切**之后**(第五步):壁纸现在铺满整块舞台,
        // 压在底板上会把它整个盖住,而这条边是舞台跟设置页之间唯一的分界。透明度也从 0.07
        // 提到 0.12 —— 它现在描在一张照片上,0.07 那一档在壁纸上基本看不见。
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .overlay(alignment: .top) { stageTopProbeAnchor }
    }

    /// 把一块**跟卡片同高**的内容摆进"窗口那一格":在舞台上半部(去掉底部那条调整条通道)
    /// 垂直居中。卡片、常驻虚线轮廓、超宽渐隐带三者必须走同一个摆放函数 —— 它们描述的是
    /// 同一扇窗,任何一个单独居中都会跟另外两个错位。
    ///
    /// 为什么不干脆让 ZStack 居中(第八步之前就是那样):那时卡高恒为 120,窗下天然剩得下
    /// 调整条;现在卡片会随译文/罗马音/下一句/换行长高,整块舞台居中的话它会直接压在滑杆上。
    private func inCardSlot<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content()
            .frame(height: Self.cardAreaHeight)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    /// 编辑台的底板。读得到桌面壁纸时它整个被 desktopSurround 盖住;读不到时
    /// desktopSurround 退回棋盘格(半透明的灰格子),这块底板就是那些格子底下的地。
    ///
    /// 刻意**不**用 settingsCardBackground 那套液态玻璃:玻璃的可见度完全取决于背后有
    /// 什么(见 SettingsDesignSystem 里那条提醒),而这块底板上压着的是真实桌面壁纸 ——
    /// 玻璃只会让"哪里是壁纸、哪里是设置页"这条边界更糊。一层低透明度的中性填充就够,
    /// 而且深浅色模式下都成立。
    private var stageBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.primary.opacity(0.05))
    }

    // MARK: - 舞台那张桌面

    /// 铺满整个舞台的桌面壁纸 —— **舞台是一小片桌面**,悬浮歌词窗口 1:1 摆在它上面
    /// (横向居中,纵向居中于"去掉底部调整条通道"之后那一格,见 inCardSlot)。
    ///
    /// 第五步。「我意思是不应该可以拖动的是里面这部分吗外面这个框为
    /// 什么要去拖动他」——截图里那块贴满壁纸的矩形被读成「外面这个框」,歌词被读成「里面这
    /// 部分」。根因不是握柄贴错了地方(第四步起它就贴在窗口边上),而是**那块壁纸的宽度恰好
    /// 就等于窗口宽度**:窗外没有桌面、窗口自己又没有可见边界,那扇窗就只能被读成「一张带图
    /// 的背景板」。桌面铺到舞台两端之后,窗口窄于舞台时两侧自然露出桌面,「里面这部分」才有得
    /// 指。(窗下露出来的那片桌面还兼着宽度调整条 widthBar 的落脚处。)
    ///
    /// **这是整块舞台唯一的一张壁纸**(第七步)。它按**舞台宽度**和舞台高度画,
    /// 跟 overlayWidth 没有半点关系 —— 拖宽度调整条时它一个像素都不动,这正是第七步要修的
    /// 东西(「背景永远不要变」)。窗口那块**不画**壁纸,相当于在这张图上开了个洞,
    /// 让它透上来(第七步靠给共用画布传 showsDesktopUnderlay: false 实现;第八步换成真视图
    /// 之后天然如此 —— 真视图本来就只画属于窗口自己的东西)。读不到壁纸时
    /// 它退回棋盘格、同样铺满舞台 —— 窗内窗外走的是同一份实现(OverlayDesktopSurface),
    /// 不会出现两种画法(第五步这里是「什么都不画、露出底板」,因为当时还没有那份共用实现)。
    ///
    /// **窗外那圈高斯虚化已经删掉了,别再加回来。** 第五到第七步之间它是必须的:那时舞台
    /// 上有两张壁纸,窗内那张是拿**窗口这个又宽又扁的矩形**做 scaledToFill 的,整张图被横向
    /// 压进窗口宽度里,跟这里按舞台宽度裁的那张缩放比差着一成多;清晰地拼在一起会在窗口边缘
    /// 看到**同一张壁纸出现两次**(窗外那两条带子里挤着一份压扁的全图),像渲染坏了 —— 虚化
    /// 是用来藏这道接缝的(顺带白得一条跟壁纸内容无关的边界信号)。第七步只剩一张图,接缝
    /// 不存在了,虚化就只剩副作用。为此还删掉了专门用来把虚化烘成位图的 OverlayStageDesktop
    /// (高斯半径 10pt、按位图/点比例换算成像素、CoreImage 整个进程只算一次那一套)——
    /// 它存在的唯一理由就是这圈虚化。窗口边界现在靠背景色圆角块(背景可见时)和那圈常驻虚线
    /// 轮廓(windowEdgeOutline,背景透明时)来分,那两样本来就是干这个的。
    ///
    /// 薄纱那一层**保留,但语义变了**:它现在**均匀**盖住整块舞台、窗内窗外一视同仁,只负责
    /// 把这一小片桌面压得别在设置页里太抢眼,不再承担任何「哪里是窗口」的表达。均匀是硬要求
    /// —— 任何「只压窗外」的遮罩都会随窗口宽度变形,那就又变回「改宽度把背景也改了」。用
    /// windowBackgroundColor 而不是固定黑色:深色模式压暗、浅色模式压淡,两边都朝设置页那个
    /// 方向收,整块卡不会在某一个外观下显得脏。
    private func desktopSurround(stageWidth: CGFloat) -> some View {
        OverlayDesktopSurface()
            .frame(width: stageWidth, height: Self.stageHeight)
            .clipped()
            .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.16))
            // 窗外的桌面**不是窗口的一部分**,点它什么也不该发生。显式关掉命中测试,把这条
            // 写进代码而不是靠「反正它没挂手势」—— 第十步删掉画布命中区之后整块舞台已经没有
            // 任何可点的东西,这一句就只剩"把意图写清楚"这一个作用了。
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// 舞台正中那扇窗 —— **真窗口那份 LyricsOverlayView 本体**(第八步)。
    ///
    /// 译文、罗马音(整行的和逐词标注的)、下一句预览、WrapLayout 自动换行、对唱两侧内缩、
    /// 逐字卡拉OK填色、描边、「对齐方式」覆盖、字体/字号/配色 —— 一律由真视图
    /// 自己画,这边一行渲染代码都没有,也就没有第二份会漂的实现。它自己读
    /// PlaybackCoordinator/AppSettings(见 OverlayPlayback),不需要这边喂任何数据。
    ///
    /// 宽度必须**恰好等于** settings.overlayWidth(1:1,不缩放):真视图算对唱两侧内缩用的
    /// 是 `overlayWidth − 40`(OverlayPlayback.duetInsetUnit / duetStageInset),给个别的宽度就自相矛盾了。
    ///
    /// 高度用真视图报上来的内容高度(见 cardHeight)。它内部最后一句是
    /// `.frame(minHeight: 0, maxHeight: .infinity, alignment: .top)`,内容永远贴着这个框的顶边 —— 跟真窗口
    /// 一致(那条 alignment 的来龙去脉见 LyricsOverlayView.body 末尾)。
    ///
    /// **窗口不画壁纸**:真视图本来就只画属于窗口自己的东西(背景色圆角块/文字/描边),
    /// 背景透明时透出来的就是舞台那张按舞台宽度铺的壁纸 —— 第七步「窗口在壁纸上开洞」这条
    /// 现在是天然成立的,不再需要给共用画布传 showsDesktopUnderlay: false 去关。
    private func canvas(_ live: LyricsOverlayView<OverlayPreviewChrome>, visibleWidth: CGFloat) -> some View {
        let cardWidth = windowWidth
        return live
            .frame(width: cardWidth, height: cardHeight, alignment: .top)
            .coordinateSpace(name: Self.canvasSpace)
            // 裁到窗口自己的边界上。常态下这一层什么也不做(卡高就是量出来的内容高度),它兜的
            // 是 maxCardHeight 夹住的那种极端组合(第九步把上限抬到实测的最坏情况之后,只剩
            // "两次以上换行"这一档才够得着):不裁的话溢出的文字会画到窗外那片桌面上、甚至压到
            // 窗下那条调整条。真窗口也是裁在窗口边界上的(NSHostingView 铺满 contentView),
            // 所以这更贴近真实,不是权宜。
            .clipped()
            // 背景开着时真窗口有系统窗口投影和边线(`hasShadow` 跟着背景走,见 LyricsOverlayWindowController),预览照
            // `SystemWindowChrome` 模拟。系统按窗口内容的 alpha 画,所以外形是背景那块圆角卡片(真视图报的 `.card`),
            // 不是整个窗口:按钮槽位那一截透明,没有投影。见 04 章决策 103。
            .overlay(alignment: .topLeading) {
                if let card = contentRowRects[.card] {
                    Color.clear
                        .frame(width: card.width, height: card.height)
                        .systemWindowChrome(.borderless,
                                            shape: RoundedRectangle(cornerRadius: Self.windowCornerRadius, style: .continuous),
                                            opacity: windowChromeOpacity)
                        .offset(x: card.minX, y: card.minY)
                        .allowsHitTesting(false)
                }
            }
            // 真窗口按系统深浅画(LyricsOverlayWindowController 的 appearanceObserver),预览连同上面那层投影跟它一致。
            .followsSystemAppearance()
            // 预览上的可点区域(主行 → 「文字」,读音 / 译文 / 下一句 → 「内容」),见 cardHotspots。
            .overlay(alignment: .topLeading) { hotspotLayer(visibleWidth: visibleWidth) }
            // 「锁定位置」在编辑台上**唯一**能被看见的产物,所以贴在卡片上、跟着卡片一起
            // 被裁(见 lockBadge 的 clippedInset)—— 它演的就是"这张卡现在长什么样"。
            .overlay(alignment: .bottomLeading) {
                lockBadge(clippedInset: (cardWidth - visibleWidth) / 2)
            }
            // 锁标那条 .transition(.opacity) 要有动画事务才跑得起来 —— 开关在行为栏上,
            // 那边没有 withAnimation(它是个普通开关,不是"整张卡出现/消失"),所以在这里
            // 就近给一条只认 lockPosition 的动画。挂 value: 而不是裸 .animation():
            // 裸的那种会把画布里所有变化都动画化,包括逐字填色每一帧。
            .animation(.easeOut(duration: 0.15), value: settings.lockPosition)
    }

    private var liveView: LyricsOverlayView<OverlayPreviewChrome> {
        LyricsOverlayView(
            overlayController: chrome,
            onContentHeightChange: { [measurements] in measurements.setContentHeight($0) },
            contentRowRectsSpace: Self.canvasSpace,
            onContentRowRectsChange: { [measurements] in measurements.setRowRects($0) },
            previewLine: Self.previewLine)
    }

    // MARK: - 预览上的可点区域

    /// 预览上的一块可点区域。同一个浮层只算一块:读音 / 译文 / 下一句三行都开「内容」,合成主行下面一整块。
    /// 横向铺满卡片露在舞台里的那一截(超宽时两端在舞台外,点不到),纵向是那几行的上下沿 —— 真视图报的,
    /// 换行、滚动、对唱都量得到。关着的那一行在预览里不存在,要打开它走工具栏「内容」。见 04 章决策 43。
    private struct CardHotspot: Identifiable {
        enum Kind: Hashable { case mainLine, content, readingAbove }
        let kind: Kind
        let rect: CGRect
        let target: StagePopover
        var id: Kind { kind }
    }

    /// 行与行之间的 VStack 间距是 4pt,每块上下各往外扩一半刚好接上、不重叠。
    private static let hotspotRowOutset: CGFloat = 2

    private func cardHotspots(visibleWidth: CGFloat) -> [CardHotspot] {
        let minX = (windowWidth - visibleWidth) / 2
        func band(_ rows: [OverlayContentRow]) -> CGRect? {
            let rects = rows.compactMap { contentRowRects[$0] }.filter { $0.height >= 1 }
            guard let first = rects.first else { return nil }
            let union = rects.dropFirst().reduce(first) { $0.union($1) }
            let top = max(0, union.minY - Self.hotspotRowOutset)
            let bottom = min(cardHeight, union.maxY + Self.hotspotRowOutset)
            guard bottom > top else { return nil }
            return CGRect(x: minX, y: top, width: visibleWidth, height: bottom - top)
        }
        var spots: [CardHotspot] = []
        if let rect = band([.main]) { spots.append(CardHotspot(kind: .mainLine, rect: rect, target: .type)) }
        // 整行读音排在正文上方时单独成一块:跟下面几行并成一块会把正文那块整个盖住。
        let readingAbove = contentRowRects[.romanization].flatMap { roma in
            contentRowRects[.main].map { roma.maxY <= $0.minY } } ?? false
        if readingAbove, let rect = band([.romanization]) {
            spots.append(CardHotspot(kind: .readingAbove, rect: rect, target: .content))
        }
        if let rect = band(readingAbove ? [.translation, .nextLine] : [.romanization, .translation, .nextLine]) {
            spots.append(CardHotspot(kind: .content, rect: rect, target: .content))
        }
        return spots
    }

    private func hotspotLayer(visibleWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(cardHotspots(visibleWidth: visibleWidth)) { spot in
                hotspotView(spot)
                    .frame(width: spot.rect.width, height: spot.rect.height)
                    .offset(x: spot.rect.minX, y: spot.rect.minY)
            }
            hotspotPopoverAnchor
        }
        .frame(width: windowWidth, height: cardHeight, alignment: .topLeading)
    }

    /// 平时完全透明;指针悬上去(或从它点开的浮层开着时)描一圈白色虚线细框 + 极淡的白底,指针换手形,点一下打开
    /// 那块的浮层。线型跟 windowEdgeOutline 同一套(4-3 虚线、1pt、白色加一层黑投影):它压在用户真实的桌面壁纸上,
    /// 语义色在浅壁纸上读不出来。内缩 2pt 让上下两块的框不贴在一起,命中区仍是整块。
    /// 不碰预览 chrome 的 isHoveringFadeZone:那会让整卡淡掉,指针一移上去要点的东西就躲开了。
    private func hotspotView(_ spot: CardHotspot) -> some View {
        let active = hoveredHotspot == spot.kind || (popover != nil && popoverAnchor == .hotspot(spot.kind))
        return RoundedRectangle(cornerRadius: 6)
            .fill(Color.white.opacity(active ? 0.08 : 0))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.white.opacity(active ? 0.85 : 0),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .shadow(color: .black.opacity(active ? 0.55 : 0), radius: 1)
            .padding(Self.hotspotRowOutset)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    hoveredHotspot = spot.kind
                    NSCursor.pointingHand.push()
                } else {
                    if hoveredHotspot == spot.kind { hoveredHotspot = nil }
                    NSCursor.pop()
                }
            }
            // 指针还停在上面时这块被拿掉(附属行全关了、设置窗关了),离开事件不会来:在这里把手形光标弹掉。
            .onDisappear {
                if hoveredHotspot == spot.kind {
                    hoveredHotspot = nil
                    NSCursor.pop()
                }
            }
            .onTapGesture { openPopover(for: spot) }
            .animation(.easeOut(duration: 0.12), value: active)
            .accessibilityElement()
            .accessibilityLabel(String(format: L10n.t("打开「%@」设置"), spot.target.title))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { openPopover(for: spot) }
    }

    private func openPopover(for spot: CardHotspot) {
        hotspotAnchorRect = spot.rect
        popoverAnchor = .hotspot(spot.kind)
        popover = spot.target
    }

    /// 从预览上点开的浮层真正挂着的透明锚点:常驻,停在点开那一刻那块区域的位置(`hotspotAnchorRect`,浮层开着时
    /// 行变了也不跟着跳),浮层从它右侧弹出,不压在卡片上,改一项当场看得见。用 padding 定位不用 offset:NSPopover
    /// 认的是布局 frame。常驻而不是按需插入:`.popover(isPresented:)` 挂在刚插进树、开关已是 true 的视图上有时不弹
    /// (同灵动岛编辑台 `hotspotPopoverAnchor`)。
    private var hotspotPopoverAnchor: some View {
        Color.clear
            .frame(width: hotspotAnchorRect.width, height: hotspotAnchorRect.height)
            .popover(isPresented: hotspotPopoverBinding, arrowEdge: .trailing) {
                if let popover {
                    SettingsPopoverShell(title: popover.title, width: popover.width) {
                        popoverRows(for: popover)
                    }
                }
            }
            .padding(.leading, hotspotAnchorRect.minX)
            .padding(.top, hotspotAnchorRect.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 预览上那一份 `.popover` 的开关:从任一块可点区域点开的都走它。
    private var hotspotPopoverBinding: Binding<Bool> {
        Binding(
            get: {
                if case .hotspot = popoverAnchor { return popover != nil }
                return false
            },
            set: { shown in
                if !shown, case .hotspot = popoverAnchor { popover = nil }
            })
    }

    // MARK: - 锁标

    /// 「锁定位置」打开时,画布左下角的一个小标。
    ///
    /// 它是这个开关在编辑台上**唯一**的视觉产物 —— 编辑台画的虽然是真视图本身,但点击穿透、
    /// 长按拖动这些都长在窗口控制器上(不在视图里),预览没有,唯一还能表达的就是"这张卡被
    /// 钉住了"这个事实本身。
    /// **它本身在第十步保留了**:行为栏那一格底下原本有一句「锁上后编辑台左下角会出现锁标」
    /// 介绍它,那句按删了,但锁标是这个开关在编辑台上唯一的真实反馈 —— 删掉解释不等于
    /// 删掉被解释的东西。
    ///
    /// 固定黑底白字、**不跟深浅色模式走**,理由同 widthBar:它浮在卡片上,而卡片底下垫的
    /// 是用户真实的桌面壁纸,那块底色是什么样完全不受 App 控制,用语义色会在浅壁纸上直接
    /// 读不出来。
    ///
    /// 不接事件、不进无障碍树:它是行为栏那颗开关的镜像,不是第二个入口 —— 都暴露出来
    /// VoiceOver 会把同一件事读两遍(同 widthBar 那个读数)。
    @ViewBuilder
    private func lockBadge(clippedInset: CGFloat) -> some View {
        if settings.lockPosition {
            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                Text(L10n.t("位置已锁定"))
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .foregroundStyle(.white)
            .padding(6)
            // 窗口超宽被裁时,它原本贴着的那个左下角已经在舞台外面了 —— 往里让开被裁掉的
            // 那一半,免得"锁定位置唯一的视觉产物"在宽窗口下凭空消失(窗口没超宽时这个值
            // 是 0,排版逐像素不变)。
            .padding(.leading, clippedInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    // MARK: - 超宽与透明背景的两块补偿

    /// 窗口比编辑台还宽时,两端各一条渐隐带。
    ///
    /// 渐隐到**页面底色**而不是舞台那层半透明填充:它要表达的是"内容从这里溶进页面、后面还有
    /// 一截",一条硬边会被读成"窗口就这么宽",那正是裁切这个方案最需要防的误解。
    ///
    /// 只盖卡片那么高、不盖满整个舞台:舞台上下留白处并没有内容被裁掉,在那儿也铺一层
    /// 页面底色只会让编辑台的边框显得脏。(摆放交给 inCardSlot,跟卡片和轮廓走同一格。)
    private var overflowFade: some View {
        HStack(spacing: 0) {
            fadeEdge(leading: true)
            Spacer(minLength: 0)
            fadeEdge(leading: false)
        }
        .frame(height: cardHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func fadeEdge(leading: Bool) -> some View {
        let page = Color(nsColor: .windowBackgroundColor)
        let colors = leading ? [page, page.opacity(0)] : [page.opacity(0), page]
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(width: Self.overflowFadeWidth)
    }

    /// 背景透明时,悬浮歌词窗口那条**常驻**的边界。
    ///
    /// "常驻"是核心,不是可调的观感。只在握柄活跃(悬停/拖动)
    /// 时才描这条线,那等于"要先发现才能被提示":用户压根没意识到中间那块是一扇窗,自然不会
    /// 把指针移到它边上去,提示于是永远不出现——两轮反馈说的都是同一件事,原因就在这儿。
    /// 窗外铺上桌面之后这条边更不能省:背景透明时窗口本身只是"壁纸上一块看不出边的区域",
    /// 没有它,"窗口有这么宽"就仍然无从读起。
    ///
    /// 只在 `!backgroundIsVisible` 时画:背景块画着的时候那个圆角块自己就是边界(真窗口也没
    /// 有边框),再叠一圈虚线纯属噪音。
    ///
    /// 配色照抄 lockBadge / widthBar 那条老规矩:**固定白色 + 黑色投影,不跟深浅色
    /// 模式走**。它压在用户真实的桌面壁纸上,那块底色什么样完全不受 App 控制,语义色
    /// (primary/secondary)在浅壁纸上会直接读不出来;投影负责在亮壁纸上给白线兜一圈暗轮廓,
    /// 深浅壁纸上都成立。静止态压到 0.5 是"克制"的那一半——它是常驻的,画满就成了一个假边框,
    /// 而真窗口并没有边;调整条一被按住提到 0.95(由 Slider 的 onEditingChanged 上报),
    /// "我正在改的是这扇窗的宽度"才立得住。
    ///
    /// 这圈轮廓是那句话**唯一**的视觉锚点。
    /// 别把它当可有可无的装饰顺手删掉。
    ///
    /// 圆角是 `windowCornerRadius`。
    ///
    /// 宽度按**卡片真实宽度**画,不是 visibleWidth:窗口超宽时左右两条边本来就在舞台外面,
    /// 让它们被舞台的 clipShape 裁掉、只剩上下两条横线,说的正好是"窗口有这么高、两端还没完",
    /// 跟渐隐带和那颗「预览两端未画全」提示胶囊是一套话。按 visibleWidth 画会在舞台内沿描出一个
    /// **闭合**的框,那是在撒谎——它会被读成"这扇窗就这么宽"。
    private func windowEdgeOutline(cardWidth: CGFloat) -> some View {
        let strong = adjustingWidth
        return RoundedRectangle(cornerRadius: Self.windowCornerRadius, style: .continuous)
            .strokeBorder(
                Color.white.opacity(strong ? 0.95 : 0.5),
                style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .shadow(color: .black.opacity(0.55), radius: 1)
            .frame(width: cardWidth, height: cardHeight)
            // 用透明度而不是 if 分支:轮廓始终在视图树里,切「背景颜色」时才淡入淡出得起来。
            .opacity(settings.backgroundIsVisible ? 0 : 1)
            // 加强/减弱用 0.12s。
            .animation(.easeOut(duration: 0.12), value: strong)
            .animation(.easeOut(duration: 0.15), value: settings.backgroundIsVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// 悬浮窗背景那块的圆角(LyricsOverlayView.overlayBackgroundCornerRadius,那是个 private 常量,取不到,
    /// 只能同步一份;改那边记得改这里)。
    private static let windowCornerRadius: CGFloat = 16

    /// 系统按窗口内容的 alpha 算投影和边线:背景关着时真窗口干脆关掉投影;半透明的背景色按它的不透明度调淡,
    /// 毛玻璃的材质按不透明算。
    private var windowChromeOpacity: Double {
        guard settings.backgroundIsVisible else { return 0 }
        if settings.overlayBackgroundGlass { return 1 }
        return Double(NSColor(hexStringWithAlpha: settings.backgroundColorHex)?.alphaComponent ?? 0)
    }

    // MARK: - 宽度调整条

    /// 舞台内部、悬浮歌词窗口正下方那条宽度调整条(第六步,替掉左右两个拖拽握柄)。
    ///
    /// 摆在**舞台里面**而不是舞台底下(第六步当时舞台下面还有一行 caption,删了),
    /// 是因为它得跟它改的那扇窗待在同一块画面里:窗口两侧现在露着桌面(desktopSurround),
    /// 调整条压在窗外那片桌面上、正对窗口下沿,"这根条改的是上面这扇窗的宽度"不用另写一句话
    /// 解释。同一条通道的左端还并排摆着那颗「预览两端未画全」提示胶囊
    /// (`overflowHint`,横向余量那笔账见 stage 里那段注释)。
    ///
    /// 配色**固定黑底白字 + 投影,不跟深浅色模式走** —— 同 lockBadge /
    /// windowEdgeOutline 那条老规矩:它底下垫的是用户真实的桌面壁纸,那块底色什么样完全不受
    /// App 控制,语义色(primary/secondary)在浅壁纸上会直接读不出来。三层各司其职:半透明黑
    /// 胶囊把滑杆和读数从任意壁纸里托出来;白色发丝描边负责在**深**壁纸上给胶囊自己留一圈边界
    /// (只有黑胶囊、没有描边的话,深壁纸上它会糊成一团);投影负责在**亮**壁纸上兜一圈暗轮廓。
    /// 滑杆的 `.tint(.white)` 同理 —— 默认强调色跟着系统主题走,压在壁纸上深浅不定。
    private var widthBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            // **不要**给这根 Slider 传 `step:`(「为什么这里灰色条下面还有
            // 一条纯白的?」)。macOS 的 Slider 一旦有 step 就会画刻度线,而这里
            // range 是 300...1400、step 是 2 —— 550 个刻度密到连成一条实线,看着像轨道下面
            // 平白多了一条白杠。量化本来就不必靠它:`widthBinding` 的 set 一律走 `snap()`
            // (先夹进 widthRange 再量化到 widthStep),值该是什么还是什么。
            Slider(
                value: widthBinding,
                in: Self.widthRange,
                // 只用来把背景透明时那圈常驻的窗口轮廓加强一档(见 windowEdgeOutline)。
                onEditingChanged: { editing in
                    adjustingWidth = editing
                    // 松手:把拖动中攒下的那个值提交出去,然后交还给 settings 当真源。
                    if !editing, let pending = draggingWidth {
                        commitWidth(pending)
                        draggingWidth = nil
                    }
                }
            )
            .controlSize(.small)
            .tint(.white)
            .frame(width: Self.widthBarSliderWidth)
            // Slider 自带键盘/VoiceOver 调节(左右箭头一次一个 step),所以这里只补中文标签和
            // 一个**带单位**的值 —— 不显式给 value 的话 VoiceOver 会把它读成百分比。
            .accessibilityLabel(L10n.t("悬浮歌词宽度"))
            .accessibilityValue(widthValueText)
            StableReadout(text: widthValueText,
                          widest: String(format: L10n.t("%@pt"), "\(Int(Self.widthRange.upperBound))"))
                // 读数是滑杆的镜像、不是第二个可读元素:都进无障碍树的话 VoiceOver 会把同一个
                // 值读两遍(同 lockBadge 那条)。
                .accessibilityHidden(true)
        }
        // 外壳跟「预览两端未画全」那颗提示胶囊共用一份(见 overlayStagePillChrome):两者并排在
        // 窗下同一条通道里,长得不一样就会像两个来路不同的东西。
        .overlayStagePillChrome()
    }

    /// "640pt"这种带单位的读数。滑杆旁边显示的和 VoiceOver 读的是同一个字符串。
    ///
    /// 这个数字在整块编辑台上**只出现这一处**:舞台底下那行 caption 第六步起就不再带宽度
    /// (那一行整个删了)—— 同一个数字摆两处,一调两边一起跳,读者会以为那是
    /// 两件事。
    ///
    /// 读的是 `draggingWidth ?? settings.overlayWidth`,不是裸的 `settings.overlayWidth`
    /// (修)。落盘推迟到松手之后(见 draggingWidth),而窗口宽度走的是同一个
    /// `??` —— 只有这个读数读裸设置值的话,拖动全程它**冻在上一次提交的数字上**不动,而
    /// 窗口就在旁边跟着变宽,看着像读数坏了。这是第六步加 draggingWidth 那次漏掉的一处。
    private var widthValueText: String {
        String(format: L10n.t("%@pt"), "\(Int(draggingWidth ?? settings.overlayWidth))")
    }

    // MARK: - 宽度落点

    /// 调整条读写的那个绑定,也是编辑台里**唯一**的宽度写入路径。
    ///
    /// (第六步之前是两条:拖动过程只改一个 @State、`.onEnded` 才落盘,外加握柄上那个
    /// accessibilityAdjustableAction 直接落盘。握柄删掉之后两条一起没了 —— Slider 自带键盘/
    /// VoiceOver 调节,不用再手写一条可调节动作。)
    ///
    /// 三条约束一条都不能少,前两条都是本仓真踩过的:
    ///   ① **相等守卫**。Slider 拖动中按鼠标事件频率反复调 set,值经 step 量化后大量重复;而
    ///      `@Published` 是 willSet 语义,**等值赋值照样广播 objectWillChange**,把所有观察
    ///      AppSettings 的界面(整页设置 + 菜单栏快捷面板 + 真悬浮窗)全打醒,`overlayWidth`
    ///      的 didSet 还会白写一次 UserDefaults。
    ///   ② **`if settings.classicOverlayEnabled` 守卫**。`LyricsOverlayWindowController.shared`
    ///      是 `static let`,**光是读一下**就会执行 init() 把窗口建出来 —— 悬浮歌词关着的用户
    ///      只要碰一下这根滑杆,就会凭空多出一扇(不可见但已经装好监听器和观察者的)窗。跳过
    ///      这一句不会让控制器里的镜像变陈旧:真值始终在 AppSettings。
    /// 订正:这里原来还写着"窗口真被打开时 setVisible 会按持久化值再应用
    ///      一次几何" —— **那是假的**,`setVisible(_:)` 当时只应用两个隐藏偏好和 lockPosition,
    ///      从不碰宽度。于是"关着改宽度 → 再打开"会按旧宽度冒出来(关这一下本身就走
    ///      `.shared.setVisible(false)`,实例已经在了)。已经在那边补上 `setWidth(持久化值)`,
    ///      这条守卫的正确性挂在那一句上,别把它当清理删掉。
    ///   ③ **clamp 与量化只走 snap**,不在这里另写一份字面量区间(见 widthRange 那条跨三处的契约)。
    ///
    /// 提交只有 `onEditingChanged(false)` 这**一条**出口,而这够用 —— 别为"键盘 / VoiceOver
    /// 调节会不会漏掉这条出口"再加一条兜底写入路径(离屏实测排除过):
    ///   - 这版 macOS 的 SwiftUI `Slider` **不是 NSSlider 包出来的** —— dump `NSHostingView`
    ///     子树只有 `KeyViewProxy` / `_FocusRingView`,递归找不到任何 `NSSlider`。所以"editing
    ///     边沿只由 AppKit 的鼠标 tracking 产生"这个前提在这里根本不成立,edge 是 SwiftUI 自己发的。
    ///   - 对它发 `AXIncrement` / `AXDecrement`(VoiceOver 上下调节走的就是这两个 action)实测
    ///     每一次都是完整的 `EDITING(true) → set → EDITING(false)`,`commitWidth` 照常执行、
    ///     `draggingWidth` 照常清回 nil。四个独立探针(裸 Slider / 照抄这套 binding 的复刻件)结论一致。
    /// 多加一条写入路径,比它想防的那个并不存在的问题更贵。
    /// (顺带一条实测订正:AX 的一次增减走的是**区间的 10%**,不是 `widthStep` —— 值仍然过 `snap()`
    ///  夹取量化并正常提交,只是别把上面那句"一次一个 step"当准确描述。)
    private var widthBinding: Binding<Double> {
        Binding(
            get: { draggingWidth ?? settings.overlayWidth },
            // 拖动中改本地 @State,理由见 draggingWidth 的注释;写回设置、通知真窗口按 0.15 秒节流
            // (见 lastWidthCommit),onEditingChanged 收到 false 那一下补最后一次(commitWidth)。
            set: { newValue in
                let value = Self.snap(newValue)
                draggingWidth = value
                let now = CACurrentMediaTime()
                if now - lastWidthCommit >= 0.15 {
                    lastWidthCommit = now
                    commitWidth(value)
                }
            })
    }

    /// 松手时一次性提交。三条规则一条没变(它们跟"什么时候提交"无关,是"提交时必须做什么"):
    ///   ① **相等守卫** —— `@Published` 是 willSet 语义,等值赋值照样广播 objectWillChange,
    ///      `didSet` 还会多写一次 UserDefaults;
    ///   ② **`if settings.classicOverlayEnabled` 守卫** —— `LyricsOverlayWindowController.shared`
    ///      是 `static let`,光是读一下就会 init() 把窗口建出来,悬浮歌词关着的用户会凭空多一扇窗;
    /// 守卫跳过通知之后,**必须**有人在"窗口重新打开"那一刻把新值应用上 —— 那是
    ///      `LyricsOverlayWindowController.setVisible(_:)` visible 分支里那句 `setWidth(持久化值)`
    ///      (补,在此之前这条路是真漏的)。
    ///   ③ 值一律走 `snap()` 夹进 `widthRange` 并量化。
    private func commitWidth(_ raw: Double) {
        let next = Self.snap(raw)
        guard next != settings.overlayWidth else { return }
        settings.overlayWidth = next
        if settings.classicOverlayEnabled {
            LyricsOverlayWindowController.shared.setWidth(CGFloat(next))
        }
    }

    /// 调试深链(`debug/overlay-layout?width=`)写宽度也走这一道,跟调整条落盘的值同一个口径。
    static func snappedWidth(_ raw: Double) -> Double { snap(raw) }

    /// 夹进合法区间并量化到 widthStep。
    ///
    /// **clamp 和量化只有这一处**,别在调用点再抄一遍字面量区间 —— 区间是跨三个文件的契约
    /// (见 widthRange),抄第二份就等着它们哪天不一样。
    ///
    /// 落盘的值因此可能不是 10 的整数倍,抽屉/菜单栏那两根 10pt 的滑杆照样显示得出来:step
    /// 只约束滑杆自己产生的值,不约束模型。
    ///
    /// 先夹后量化的顺序是安全的:区间两端 300/1400 都是 widthStep 的整数倍,量化不会把值顶出界。
    private static func snap(_ raw: Double) -> Double {
        let clamped = min(max(raw, widthRange.lowerBound), widthRange.upperBound)
        return (clamped / widthStep).rounded() * widthStep
    }

    // MARK: - 超宽提示

    /// 「预览两端未画全」——窗口比舞台还宽、左右两端确实没画全时,窗下那条通道左端出现的一颗胶囊。
    ///
    /// 它跟两端的渐隐带**互为解释**:只有渐隐、没有这句话,用户会读成"边上暗一点是设计如此";
    /// 只有这句话、没有渐隐,又指不出被裁的是哪儿。两个信号一个都不能少(见 isOverflowing)。
    ///
    /// 这一格长在舞台里、压在真实桌面壁纸上(高度账见 totalHeight / maxCardHeight), 不能用
    /// `.secondary` 灰字 —— 灰字在浅色壁纸上直接看不见。跟调整条那条胶囊共用同一副外壳
    /// (`overlayStagePillChrome`,白字 + 黑底 + 发丝描边 + 投影),自带底色而不是躲开壁纸。
    ///
    /// **不带宽度数字**:数字只长在调整条旁边
    /// 那一处,同一个数字在一屏里跳两下会被读成两件事。
    /// (第四步之前这行小字还写着「实际大小」/「已缩放至 X%」,连同"缩放"这个概念一起删了;
    ///  第六步又删掉了「拖窗口两侧改宽度」那半句 —— 握柄没了,那句话是错的。)
    private var overflowHint: some View {
        Text(L10n.t("预览两端未画全"))
            .font(.system(size: 11, weight: .medium))
            .overlayStagePillChrome()
    }
}

/// 预览左下角的「未开启」:这种显示方式关着时预览照样能看、能调,靠它分清开没开。
/// 只是下面那颗总开关的镜像,不接事件、不进无障碍树。
struct PreviewOffBadge: View {
    let isOn: Bool
    /// 不带胶囊底、小一号:触控栏那块预览只有一窄条深色键盘面可放。
    var plain = false

    var body: some View {
        if !isOn {
            let text = Text(L10n.t("未开启"))
                .font(.system(size: plain ? 10 : 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
            Group {
                if plain {
                    text.foregroundStyle(.white.opacity(0.85))
                } else {
                    text.overlayStagePillChrome()
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// 舞台上那些**浮在真实桌面壁纸之上**的小件共用的外壳:宽度调整条那条胶囊(`widthBar`)和
/// 「预览两端未画全」那颗提示胶囊(`overflowHint`)。
///
/// 抽出来是因为两者**并排在窗下同一条通道里、同一个底距**:差一档不透明度或者圆角,看着就
/// 像两个来路不同的东西。白字 + 黑底 0.7 + 白色 0.18 发丝描边 + 投影这一套跟壁纸内容无关,
/// 深浅外观、亮暗壁纸下都读得清 —— 这正是它们不能用 `.secondary` 这类语义色的原因。
extension View {
    func overlayStagePillChrome() -> some View {
        foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
    }
}

/// 量"舞台上沿到屏幕可用区顶"还剩多高,给浮层封顶用。点开时现量(窗口可能被拖到任何位置)。
@MainActor
final class StageTopProbe {
    weak var view: NSView?

    /// 浮层外框(箭头 + 边距)与菜单栏之间再留的余量。别往小调:浮层最终顶边一贴到系统允许的上边界,NSPopover 就改成
    /// 顶边钉住往下展开(看起来从上面落下来),还会在顶上露出一截底色(14 章决策 82)。
    private static let chromeAllowance: CGFloat = 72
    /// 太矮的浮层没法用;真到这一步说明窗口顶到了屏幕最上面,只能让系统翻下来。
    private static let minimumHeight: CGFloat = 160

    /// `rowOffset`:浮层挂的那一行比舞台上沿高多少,上方可用空间相应少这么多。
    func popoverHeightLimit(rowOffset: CGFloat = 0) -> CGFloat {
        let fallback = SettingsPopoverMetrics.defaultMaxHeight
        guard let view, let window = view.window, let screen = window.screen ?? NSScreen.main else { return fallback }
        let rectInScreen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let space = screen.visibleFrame.maxY - rectInScreen.maxY - rowOffset - Self.chromeAllowance
        return max(Self.minimumHeight, min(fallback, space))
    }

    /// 浮层最多多宽:所在屏幕可用区宽减两侧余量。内容分列(`SettingsRowGroupStack`)按它定最多几列,NSPopover 自己会横向挪进屏幕,
    /// 宽度不超过这个就不会出屏(14 章决策 248)。
    func popoverMaxWidth() -> CGFloat? {
        guard let view, let window = view.window, let screen = window.screen ?? NSScreen.main else { return nil }
        return screen.visibleFrame.width - 2 * Self.screenMargin
    }

    private static let screenMargin: CGFloat = 16
}

/// 挂在舞台上沿的测量点(悬浮歌词、灵动岛两个编辑台共用)。
struct StageTopProbeView: NSViewRepresentable {
    let probe: StageTopProbe

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        probe.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        probe.view = nsView
    }
}
