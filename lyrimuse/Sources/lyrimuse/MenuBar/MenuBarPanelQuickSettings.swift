import AppKit
import SwiftUI
import LyrimuseCore

// 菜单栏面板里「长按 / 右键某个圆钮块 → 原地展开它自己的设置」这一套(用户提议)。
// 分三块:格子的鼠标路由(TileMouseRouter)、展开后那一小片设置(PanelQuickSettings)、
// 以及能翻到背面的那几格的界面元数据(PanelQuickTarget + LyricsSurface 扩展)。
// 面板本体在 MenuBarPanel.swift。
//
// 收哪些项的判据:**这一格自己的、调了立刻看得见的**旋钮。跨形态共用的(截屏时隐藏 /
// 暂停时隐藏,两个悬浮窗共用)和一次性设完就不动的(灵动岛显示在哪块屏)都不收 —— 前者
// 在两片快捷设置里各出现一次,改一处却动两个形态,面板这么小放不下解释;后者本来就该去
// 设置窗口。够不着的一律走底下那颗「全部设置…」,它会把设置窗口直接翻到对应那一段。
//
// **别把 `AppColorPicker` / `FontFamilyPicker` 这类自带 `.popover` 的控件搬进来**(歌词窗口
// 那格的颜色和字体因此只在设置页)。这片设置住在菜单栏面板里,点到面板以外的窗口面板就收起
// (MenuBarPanelController 的局部点击监听,只放过系统菜单窗口):嵌套的子 popover 是**另一扇窗**,
// 点它就是"点在面板外面",面板会当场被收掉,子 popover 跟着一起消失 —— 表现是"点一下颜色块,
// 整个面板就没了"。下拉因此用系统菜单(`PanelGlassMenuPicker`),不用 `SettingsGlassMenuPicker`。判据仍然成立(颜色改了立刻看得见),
// 挡住的是控件形态;够不着的走底栏那颗「全部设置…」,不在行尾另写一句灰字解释。

// MARK: - 能翻到背面的那几格

/// 面板里长按 / 右键能翻出快捷设置的格子:三个展示形态各一格,外加第二排的「歌词窗口」「触控栏歌词」
/// (只在这台 Mac 此刻有触控栏时出现)和「歌词管理」。
///
/// 「歌词管理」那一格的背面不是一组外观旋钮,是正在放的这首的几个动作,行在 `PanelLyricsManagerRows`,
/// 「全部设置…」翻到「歌词 › 歌词库」而不是「歌词显示」。
///
/// **歌词窗口不是一个 `LyricsSurface`,别为了少包一层就往那个枚举里塞第四个 case。**
/// 那个枚举的契约是"三个可以同时开着、各有常驻开关的展示形态"(见它的头注):歌词窗口是
/// 一扇按需打开的真窗口,没有开关。塞进去的话 `isEnabled`、面板的 `toggleAction`、设置搜索
/// 目录的 `surface(_:)` 都要多长一个永远为假 / 永远走不到的分支,而 `appearanceSectionRawValue`
/// 那条"前三个 rawValue 是跨文件契约"的约定也会被稀释。
///
/// 反过来,「歌词显示」页「歌词窗口」那一段的分段取值是现成的(`SettingsSearchCatalog.lyricsWindowSectionValue`,
/// selftest 钉着它认不回任何形态),所以底栏那颗「全部设置…」照样翻得过去。
///
/// 触控栏同样不进 `LyricsSurface`:它有常驻开关,但设置页分段、设置搜索目录都把它单列(selftest 钉着
/// `touchBarSectionValue` 认不回任何形态),分段取值用现成的 `SettingsSearchCatalog.touchBarSectionValue`。
///
/// 后加的几格(显示译文 / 读音、悬浮歌词字号、歌词偏移、锁定位置、迷你窗口)背面放的是设置页里跟这一格直接相关的那一两项,
/// 正面照旧是随手按的动作。见 06 章决策 92。
enum PanelQuickTarget: Hashable {
    case surface(LyricsSurface)
    case lyricsWindow
    case touchBar
    case lyricsManager
    case translation
    case romanization
    /// 放大 / 缩小字号两格共用。
    case overlayFont
    /// 歌词提前 / 延后 / 归零三格共用。
    case lyricsOffset
    case lockPosition
    case miniWindow
    /// 「声音」那一格:背面是输出设备。
    case volume

    /// lyrimuse://menubar-panel?quick=… 里的取值。
    init?(deepLinkValue value: String) {
        switch value {
        case "overlay": self = .surface(.overlay)
        case "notch": self = .surface(.notch)
        case "menubar": self = .surface(.menuBar)
        case "lyrics-window": self = .lyricsWindow
        case "touchbar": self = .touchBar
        case "lyrics-manager": self = .lyricsManager
        case "translation": self = .translation
        case "romanization": self = .romanization
        case "overlay-font": self = .overlayFont
        case "lyrics-offset": self = .lyricsOffset
        case "lock-position": self = .lockPosition
        case "mini-window": self = .miniWindow
        case "volume": self = .volume
        default: return nil
        }
    }

    /// 反过来:这一格在深链里的取值(`debug/state` 报面板翻在哪一格用)。
    var deepLinkValue: String {
        switch self {
        case .surface(.overlay): return "overlay"
        case .surface(.notch): return "notch"
        case .surface(.menuBar): return "menubar"
        case .lyricsWindow: return "lyrics-window"
        case .touchBar: return "touchbar"
        case .lyricsManager: return "lyrics-manager"
        case .translation: return "translation"
        case .romanization: return "romanization"
        case .overlayFont: return "overlay-font"
        case .lyricsOffset: return "lyrics-offset"
        case .lockPosition: return "lock-position"
        case .miniWindow: return "mini-window"
        case .volume: return "volume"
        }
    }
}

@MainActor
extension PanelQuickTarget {
    /// 跟格子上那枚符号是同一个来源 —— 格子和它"翻过来的背面"用两个符号就不像同一块了。
    var symbolName: String {
        switch self {
        case .surface(let surface): return surface.symbolName
        case .lyricsWindow: return "text.quote"
        // 系统符号里没有触控栏,用自画的那枚;设置页那张开关卡、右键菜单「快速开关」里那一项也是它。
        case .touchBar: return SurfaceGlyph.touchBar.rawValue
        case .lyricsManager: return "music.note.list"
        case .translation: return "translate"
        case .romanization: return "character.phonetic"
        case .overlayFont: return "textformat.size"
        case .lyricsOffset: return "timer"
        case .lockPosition: return "lock"
        case .miniWindow: return "pip"
        case .volume: return "speaker.wave.2.fill"
        }
    }

    var panelTitle: String {
        switch self {
        case .surface(let surface): return surface.panelTitle
        case .lyricsWindow: return L10n.t("歌词窗口")
        case .touchBar: return L10n.t("触控栏歌词")
        case .lyricsManager: return L10n.t("歌词管理")
        case .translation: return L10n.t("显示译文")
        case .romanization: return L10n.t("显示读音")
        case .overlayFont: return L10n.t("字号")
        case .lyricsOffset: return L10n.t("时间轴偏移")
        case .lockPosition: return L10n.t("锁定位置")
        case .miniWindow: return L10n.t("迷你窗口")
        case .volume: return L10n.t("输出设备")
        }
    }

    /// 头部那枚图标要不要点亮(触控栏那一格的格子本身也读它)。歌词窗口没有"开着"这个常驻状态(它是一扇按需打开的窗),
    /// 恒为假 —— 跟它在钮块网格里那一格 `on: false` 同一个口径。只读 AppSettings,同 `LyricsSurface.isEnabled`。
    var isEnabled: Bool {
        switch self {
        case .surface(let surface): return surface.isEnabled
        case .lyricsWindow: return false
        case .touchBar: return AppSettings.shared.showLyricsInTouchBar
        case .lyricsManager, .overlayFont, .lyricsOffset, .volume: return false
        case .translation: return AppSettings.shared.overlayShowTranslation || AppSettings.shared.showTranslation
        case .romanization: return AppSettings.shared.overlayShowRomanization || AppSettings.shared.showRomanization
        case .lockPosition: return AppSettings.shared.classicOverlayEnabled && AppSettings.shared.lockPosition
        case .miniWindow:
            return UserDefaults.standard.bool(forKey: LyricsWindowSession.openKey)
                && UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey)
        }
    }

    /// 「歌词显示」页里对应那一段的分段取值,底栏那颗「全部设置…」拿它翻页。不在这一页的是 nil(见 `lyricsSectionValue`)。
    var appearanceSectionValue: String? {
        switch self {
        case .surface(let surface): return surface.appearanceSectionRawValue
        case .lyricsWindow, .miniWindow: return SettingsSearchCatalog.lyricsWindowSectionValue
        case .touchBar: return SettingsSearchCatalog.touchBarSectionValue
        case .overlayFont, .lockPosition: return LyricsSurface.overlay.appearanceSectionRawValue
        case .lyricsManager, .translation, .romanization, .lyricsOffset, .volume: return nil
        }
    }

    /// 底下那颗「全部设置…」:输出设备在系统里设,Lyrimuse 的设置窗口没有对应的一页,不摆。
    var hasSettingsPage: Bool { self != .volume }

    /// 「歌词」页里对应那一段的分段取值(歌词库、语言)。两个都是 nil 的(歌词偏移的步长)翻到「快捷键」页。
    var lyricsSectionValue: String? {
        switch self {
        case .lyricsManager: return SettingsSearchCatalog.lyricsManageSectionValue
        case .translation, .romanization: return SettingsSearchCatalog.lyricsLanguageSectionValue
        default: return nil
        }
    }
}

@MainActor
extension LyricsSurface {
    /// 跟设置页「歌词显示」里同一个形态用的是同一个符号,别各挑一个。
    var symbolName: String {
        switch self {
        case .overlay: return "captions.bubble"
        // 系统符号里没有灵动岛的形状,用自画的那枚(`SurfaceGlyph`)。
        case .notch: return SurfaceGlyph.notch.rawValue
        case .menuBar: return "menubar.rectangle"
        }
    }

    var panelTitle: String {
        switch self {
        case .overlay: return L10n.t("悬浮歌词")
        // 「灵动岛歌词」而不是「灵动岛」:跟旁边两格
        // (悬浮歌词/菜单栏歌词)统一成"载体 + 歌词",三兄弟读起来才是同一层的东西;
        // 而且"灵动岛"单独出现像在说那块硬件,不像在说一个可开关的展示形态。
        // 设置页那张总开关卡用的也是这个词条,现在两处一致。
        case .notch: return L10n.t("灵动岛歌词")
        case .menuBar: return L10n.t("菜单栏歌词")
        }
    }

    /// 只读 AppSettings —— 面板渲染路径不许碰两个悬浮窗控制器的 `.shared`
    /// (见 MenuBarPanelView 头注那条不变量)。
    var isEnabled: Bool {
        switch self {
        case .overlay: return AppSettings.shared.classicOverlayEnabled
        case .notch: return AppSettings.shared.notchOverlayEnabled
        case .menuBar: return AppSettings.shared.showLyricsInMenuBar
        }
    }
}

// MARK: - 圆钮块的鼠标路由

/// 短按 = 格子的主动作,长按 / 右键 = 弹出这个功能的快捷设置。顺手把悬停也接过来。
///
/// 为什么这一层是 AppKit 而不是 SwiftUI:
///   * 长按:Button 的 action 认的是"松手",长按到点再松手会把主动作也放一遍;要压住它就得
///     另加一个 @State,而"压住了没有"取决于 SwiftUI 的手势仲裁,说不准。判定本身交给
///     LyrimuseCore.TilePressState(纯逻辑、selftest 覆盖),这里只翻译事件。
///   * 右键:SwiftUI 只给 `.contextMenu`,而那必须是一棵菜单 —— 给不出"右键直接展开"。
///   * 悬停:格子上盖了一层 NSView 之后,底下 SwiftUI 的 `.onHover` 未必还收得到(它靠
///     hosting view 的 tracking area),两种交互状态由同一个视图给出更省心。
struct TileMouseRouter: NSViewRepresentable {
    /// 长按多久算长按。0.35s:比系统双击间隔(~0.5s)短一点,手感上"按住不放"就出来了,
    /// 又不至于正常点一下都误判成长按。
    var holdSeconds: TimeInterval = 0.35
    var onPrimary: () -> Void
    var onSecondary: () -> Void
    var onPressingChange: (Bool) -> Void
    var onHoverChange: (Bool) -> Void
    /// 直接设在这层 NSView 上,不用 SwiftUI 的 `.help()` —— tooltip 是"指针底下那个 NSView"
    /// 的属性,而这一层盖住了整格,底下那个 SwiftUI 视图的 tooltip 根本轮不到出场。
    var toolTip: String?

    func makeNSView(context: Context) -> RouterView {
        let view = RouterView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: RouterView, context: Context) { apply(to: view) }

    private func apply(to view: RouterView) {
        view.holdSeconds = holdSeconds
        view.onPrimary = onPrimary
        view.onSecondary = onSecondary
        view.onPressingChange = onPressingChange
        view.onHoverChange = onHoverChange
        view.toolTip = toolTip
    }

    final class RouterView: NSView {
        var holdSeconds: TimeInterval = 0.35
        var onPrimary: (() -> Void)?
        var onSecondary: (() -> Void)?
        var onPressingChange: ((Bool) -> Void)?
        var onHoverChange: ((Bool) -> Void)?

        private var press = TilePressState()
        private var holdWork: DispatchWorkItem?
        /// 自己装的那一个悬停 tracking area。**必须**记住它、拆的时候只拆它,理由见
        /// updateTrackingAreas。
        private var hoverArea: NSTrackingArea?

        /// 菜单栏面板弹出时**不激活 App**,第一次点击必须当真事件用掉,不能被系统拿去激活窗口。
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// tooltip 的热区必须在**知道自己多大之后**重装一次。
        ///
        /// 用户连着两次报"悬停没提示",离屏跑出来的第二个原因(第一个见
        /// updateTrackingAreas):`NSView.toolTip` 的 setter 会按**当时的 bounds**装一个
        /// tracking rect,而 SwiftUI 的 NSViewRepresentable 是 `makeNSView()` 先给一个
        /// **frame 为 .zero** 的视图、真实尺寸等布局完才设 —— 于是热区被钉死成 0×0,
        /// 鼠标永远进不去。实测这个 rect **不会**自己跟上:改 frame 不刷、
        /// updateTrackingAreas 也不刷(它没带 .inVisibleRect),**只有把 toolTip 置 nil
        /// 再设回来**才会按新 bounds 重装。
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            guard let text = toolTip else { return }
            toolTip = nil
            toolTip = text
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // 只拆**自己**装的那一个,绝不 `trackingAreas.forEach(removeTrackingArea)`。
            //
            // 现象是"悬停没有 tooltip",离屏跑了一遍坐实:`NSView.toolTip` 不是
            // 一个纯属性,setter 会往这个视图上装一个 **owner = NSToolTipManager** 的
            // tracking area(实测 options=4225 = mouseEnteredAndExited|activeAlways|一个
            // 内部位)。那句"全拆"把系统这一个也拆掉了,tooltip 从此再不出现;而且**补设一次
            // toolTip 也救不回来** —— 值没变,AppKit 直接跳过,tracking area 不会重装。
            //
            // (顺带排除了另一个看着更像的怀疑:accessory App 弹面板时不激活成前台,
            // 会不会 tooltip 本来就不显示?不会 —— 系统那个 tracking area 自己带
            // activeAlways,跟这里选它同一个理由。)
            if let hoverArea { removeTrackingArea(hoverArea) }
            // .activeAlways 而不是 .activeInActiveApp:这个 App 是 accessory、从不激活成
            // 前台,后者收不到任何悬停。.inVisibleRect 让 rect 交给系统跟着尺寸走。
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            hoverArea = area
        }

        override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }

        override func mouseExited(with event: NSEvent) { onHoverChange?(false) }

        override func mouseDown(with event: NSEvent) {
            // 不调 super:默认实现把事件交给 nextResponder,那就等于没接。
            // ⌃左键当右键(同状态栏图标):没有 menu(for:) 的视图收到 control-click 走的是这里,不会转成 rightMouseDown。
            if event.modifierFlags.contains(.control) {
                holdWork?.cancel()
                dispatch(press.handle(.secondaryClick))
                return
            }
            dispatch(press.handle(.down))
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.dispatch(self.press.handle(.holdElapsed))
            }
            holdWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds, execute: work)
        }

        override func mouseDragged(with event: NSEvent) {
            let inside = isInside(event)
            // 拖出格子先把计时器掐掉:状态机那边虽然也会拒掉晚到的 holdElapsed,但让一个
            // 已经没用的定时任务继续排着没有意义。
            if !inside { holdWork?.cancel() }
            dispatch(press.handle(inside ? .dragInside : .dragOutside))
        }

        override func mouseUp(with event: NSEvent) {
            holdWork?.cancel()
            // 松手位置在格子外就当作拖出去了 —— 正常情况 mouseDragged 已经报过一次,
            // 这里是"整个拖拽过程一个 dragged 事件都没来"时的兜底。
            if !isInside(event) { dispatch(press.handle(.dragOutside)) }
            dispatch(press.handle(.up))
        }

        override func rightMouseDown(with event: NSEvent) {
            holdWork?.cancel()
            dispatch(press.handle(.secondaryClick))
        }

        /// 右键按下已经消化掉了,对应的松开也就地吃掉,不再往 nextResponder 传。
        override func rightMouseUp(with event: NSEvent) {}

        private func isInside(_ event: NSEvent) -> Bool {
            bounds.contains(convert(event.locationInWindow, from: nil))
        }

        private func dispatch(_ action: TilePressState.Action) {
            onPressingChange?(press.isPressing)
            switch action {
            case .none: break
            case .primary: onPrimary?()
            case .secondary: onSecondary?()
            }
        }
    }
}

// MARK: - 展开后的快捷设置

/// 长按 / 右键某个圆钮块之后,顶掉钮块网格出现在「正在播放」卡下面的这一小片设置。
///
/// 视觉上刻意跟圆钮块同一套(同样的圆角、同样的 quaternarySystemFill 底):它是那个格子
/// "翻过来的背面",不是另开一扇窗。
struct PanelQuickSettings: View {
    let target: PanelQuickTarget
    /// 头部那颗控件**直接复用格子自己的动作闭包** —— 同一件事在两处必须一模一样,尤其
    /// 菜单栏歌词那一个(它要先收面板再切,理由见 MenuBarPanelView.toggleAction)。
    /// 三个形态和触控栏那里它是总开关,歌词窗口和歌词管理那里是一颗「打开」——那两格本来就是"按一下开一扇窗"。
    let action: () -> Void
    let back: () -> Void
    let close: () -> Void

    @ObservedObject private var settings = AppSettings.shared
    /// 译文语言在引擎那份配置里(同设置页「译文语言」)。
    @ObservedObject private var features = FeatureSettingsStore.shared
    /// 输出设备列表和当前那台(「声音」那一格的背面,同灵动岛、歌词窗口的输出面板)。
    @ObservedObject private var outputs = AudioOutputMonitor.shared
    /// 歌词窗口此刻开没开(`LyricsWindowSession.openKey`):开着时那颗键写「显示」,按下去是切到它。
    @AppStorage(LyricsWindowSession.openKey) private var lyricsWindowOpen = false
    /// 字号 / 宽度 / 高度滑杆拖动中节流提交(`SliderCommitThrottle`,同设置页那几根):每写一次都要整对象广播、写盘,
    /// 宽度和字号还会让悬浮窗重放 frame 动画、灵动岛重排几何、各展示面按新宽度整首重新断句。
    @State private var overlayFontSizeThrottle = SliderCommitThrottle()
    @State private var overlayWidthThrottle = SliderCommitThrottle()
    @State private var notchFontSizeThrottle = SliderCommitThrottle()
    @State private var notchRowHeightThrottle = SliderCommitThrottle()
    @State private var notchExpandedWidthThrottle = SliderCommitThrottle()
    @State private var menuBarWidthThrottle = SliderCommitThrottle()
    @State private var menuBarFontSizeThrottle = SliderCommitThrottle()
    @State private var miniFontSizeThrottle = SliderCommitThrottle()
    @State private var fullFontScaleThrottle = SliderCommitThrottle()
    @State private var lyricsManagerPending = PanelLyricsManagerRows.Pending()

    var body: some View {
        VStack(spacing: 0) {
            header
            PanelPageScroll { content }
                .padding(.bottom, 9)
            if target.hasSettingsPage { footer }
        }
        // 玻璃卡,同正在播放卡和钮块。
        .menuBarPanelCardBackground(cornerRadius: 18)
    }

    /// 标题行和「全部设置…」之间的那一段,比屏幕还高时在里面滚。
    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 各行装进一个圆角分组框(同设置页弹窗里的分组)。行与行之间留 1pt 缝,透出底下的卡片,读起来就是分隔线:
            // 行视图里有条件行,没法在两行之间自动插分隔线。
            if case .lyricsManager = target {
                PanelLyricsManagerRows(close: close, pending: $lyricsManagerPending)
            } else {
                VStack(spacing: 1) { rows }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            displayedOnGroup
            footnote
        }
        .padding(.horizontal, 10)
    }

    // MARK: 头部(返回 + 身份 + 这个形态的总开关)

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
            }
            .settingsGlassButtons()
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .iconButtonName(L10n.t("返回"))
            // 拉丁字形,理由同格子上那枚(`KnobTile.iconCircle`):`textformat.size` 在中文界面里画成「大小」两个字。
            SymbolImage(name: target.symbolName, size: 12, weight: .semibold)
                .environment(\.locale, Locale(identifier: "en"))
                .accessibilityHidden(true)
                .foregroundStyle(target.isEnabled ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(target.panelTitle).font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            headerControl
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
    }

    /// 头部右边那一颗。三个形态和触控栏是总开关;歌词窗口没有"开不开"可配(它是一扇按需打开的真窗口,
    /// 见 `AppearanceSettingsTab` 第四段的注释),换成一颗「打开」—— 这块设置调的全是那扇窗里
    /// 看得见的东西,"先把它开着"正该摆在最上面。
    @ViewBuilder private var headerControl: some View {
        switch target {
        case .surface, .touchBar:
            // 开关的真值只从 AppSettings 读,set 一律转给 action() —— 那条闭包里才有资格
            // 碰窗口控制器。
            SettingsSwitch(target.panelTitle, isOn: Binding(get: { target.isEnabled }, set: { _ in action() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        case .lyricsWindow:
            Button(action: action) {
                Text(lyricsWindowOpen ? L10n.t("显示") : L10n.t("打开")).font(.system(size: 11))
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .help(L10n.t("打开歌词窗口"))
        case .lyricsManager:
            Button(action: action) {
                Text(L10n.t("打开")).font(.system(size: 11))
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .help(L10n.t("打开歌词管理"))
        // 后加的几格:正面是开关的,头部这颗就是同一个开关(set 一律转给 action(),同上);字号、歌词偏移正面是一下一下的
        // 动作,没有开关可摆。
        case .translation, .romanization, .lockPosition, .miniWindow:
            SettingsSwitch(target.panelTitle, isOn: Binding(get: { target.isEnabled }, set: { _ in action() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        case .overlayFont, .lyricsOffset, .volume:
            EmptyView()
        }
    }

    /// 「显示译文」「显示读音」两格:上面几行说的是出哪些内容,这两行说的是在哪儿看得到,单独一组。
    @ViewBuilder private var displayedOnGroup: some View {
        switch target {
        case .translation:
            displayedOn(overlay: $settings.overlayShowTranslation, lyricsWindow: $settings.showTranslation)
        case .romanization:
            displayedOn(overlay: $settings.overlayShowRomanization, lyricsWindow: $settings.showRomanization)
        default:
            EmptyView()
        }
    }

    private func displayedOn(overlay: Binding<Bool>, lyricsWindow: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelQuickCaption(text: L10n.t("显示在"))
            VStack(spacing: 1) {
                toggleRow(L10n.t("悬浮歌词"), isOn: overlay)
                toggleRow(L10n.t("歌词窗口"), isOn: lyricsWindow)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: 各形态自己的旋钮

    @ViewBuilder private var rows: some View {
        switch target {
        case .surface(.overlay):
            // 「主题」排第一,同设置页那一段:整块画廊放不下,用下拉(`PanelThemeMenu`)。各格补了哪几行见 06 章决策 100。
            row(L10n.t("主题")) { PanelThemeMenu() }
            // 写入走节流 + 相等守卫(commitOverlayFontSize / commitOverlayWidth)。
            sliderRow(L10n.t("字号"), value: Binding(
                get: { overlayFontSizeThrottle.value(or: settings.fontSize) },
                set: { overlayFontSizeThrottle.update($0, commit: commitOverlayFontSize) }
            ), range: AppSettings.overlayFontSizeRange,
               onEditingChanged: { overlayFontSizeThrottle.editingChanged($0, commit: commitOverlayFontSize) })
            sliderRow(L10n.t("宽度"), value: Binding(
                get: { overlayWidthThrottle.value(or: settings.overlayWidth) },
                set: { overlayWidthThrottle.update($0, commit: commitOverlayWidth) }
            ), range: OverlayEditorStage.widthRange, step: 10,
               onEditingChanged: { overlayWidthThrottle.editingChanged($0, commit: commitOverlayWidth) })
            // 「对齐方式」摆在宽度之后、锁定位置之前:它跟字号/宽度同属
            // "看一眼再决定"的排版旋钮,而锁定位置是窗口行为,归到最后。
            alignmentRow(selection: $settings.overlayDuetAlignmentOverride,
                         options: Array(OverlayDuetAlignmentOverride.allCases),
                         label: OverlayAlignmentSegmentedControl.label(for:))
            // 同设置页「内容 › 下一句」那一格,同一个属性。
            toggleRow(L10n.t("下一句"), isOn: $settings.showNextLinePreview)
            toggleRow(L10n.t("锁定位置"),
                      help: L10n.t("解锁后点按将穿透到桌面；拖动方式见设置中的「长按拖动」"),
                      isOn: Binding(
                        get: { settings.lockPosition },
                        set: { newValue in
                            settings.lockPosition = newValue
                            if settings.classicOverlayEnabled {
                                LyricsOverlayWindowController.shared.setLocked(newValue)
                            }
                        }))
        case .surface(.notch):
            // 「预设」排第一,同悬浮歌词那一格的「主题」:整块卡片放不下,用下拉(`PanelNotchPresetMenu`)。见 05 章决策 178。
            row(L10n.t("预设")) { PanelNotchPresetMenu() }
            row(L10n.t("风格")) {
                PanelGlassMenuPicker(selection: $settings.notchCardStyle,
                                     options: NotchCardStyle.allCases, label: { $0.displayName })
            }
            notchWidthRow
            // 「歌词放在」四档(下方 / 两耳 / 中间 / 不显示),跟设置页「歌词行」组最上面那一行同一个合成设置
            // (`AppSettings.notchLyricsLocation`,选「耳朵」两耳都换成「歌词」、选回别的档两耳换回原来的模块)。绑定直接写
            // AppSettings 就够:`NotchLyricsWindowController` 自己订阅着三档和左右耳,值一变卡片就重排。
            //
            // 对齐方式、副行、无译文时的显隐判据同设置页(`NotchLyricLookReach`):展开时总有歌词在画,对齐方式和副行每一档都给;
            // 耳朵里的对齐是排版项、配一次不再动,不进面板(05 章决策 168)。字号、高度不进预设,仍按平时那一态:不显示时不给字号,
            // 高度只属于下面的歌词行。位置紧挨上面的风格 / 宽度之后:那两项说的是整张卡,这几行是歌词自己的事。
            row(L10n.t("歌词放在")) {
                PanelGlassMenuPicker(selection: $settings.notchLyricsLocation,
                                     options: NotchLyricsLocation.allCases, label: { $0.displayName })
            }
            let location = settings.notchLyricsLocation
            let reach = settings.notchLyricLookReach
            alignmentRow(selection: $settings.notchLyricsAlignment,
                         options: LyricsRestingAlignment.notchOptions,
                         label: LyricsAlignmentSegmentedControl.label(for:))
            // 「副行」「字号」补。两样都是这块面板建好**之后**才加进
            // 设置页的(副行 09-06、字号 09-09),当时没回补到这里 —— 不是判过不该收:两者都
            // 正好是头注那条判据说的"这个形态自己的、调了立刻看得见的旋钮"(切到「译文」当场
            // 多一行字、字号拖一格主行当场变大)。
            secondaryLineRow(selection: $settings.notchSecondaryLine)
            // 同设置页:选了译文 / 读音、画着某一份歌词行时才有「无译文时 / 无读音时」(05 章决策 148)。
            if reach.showsSecondaryFallback(settings.notchSecondaryLine) {
                secondaryFallbackRow(secondary: settings.notchSecondaryLine, selection: $settings.notchSecondaryFallback)
            }
            if location != .hidden {
                // 灵动岛的字号跟「副行」**互不影响**,不要照搬菜单栏那边的「由副行决定」:
                // 副行与展开预览固定 11pt、不随主行字号变,这正是 Core `NotchLyricRowMetrics`
                // 刻意的取舍(那边注释:"不跟着放大是为了让主行的字号范围不依赖副行开没开")。
                sliderRow(L10n.t("字号"), value: Binding(
                    get: { notchFontSizeThrottle.value(or: settings.notchFontSize) },
                    set: { notchFontSizeThrottle.update($0, commit: commitNotchFontSize) }
                ), range: Self.notchFontSizeRange,
                   onEditingChanged: { notchFontSizeThrottle.editingChanged($0, commit: commitNotchFontSize) })
                // 歌词行「高度」,设置页「歌词行」组那根的第二个入口:区间(下界跟着字号和副行现算)和显示值(实际画出来的
                // 高度)都读 AppSettings 那一份,排在字号后面 —— 字号一变,它的下界当场跟着变,挨着看得出因果。
                if reach.steadyRow {
                    sliderRow(L10n.t("高度"), value: Binding(
                        get: { notchRowHeightThrottle.value(or: Double(settings.notchEffectiveLyricRowHeight)) },
                        set: { notchRowHeightThrottle.update($0, commit: settings.setNotchLyricRowHeight(fromSlider:)) }
                    ), range: settings.notchLyricRowHeightRange,
                       onEditingChanged: {
                           notchRowHeightThrottle.editingChanged($0, commit: settings.setNotchLyricRowHeight(fromSlider:))
                       })
                }
            }
        case .surface(.menuBar):
            row(L10n.t("显示内容")) {
                // 下拉,不用设置页那排胶囊:四档胶囊按字宽排英文也要约 260pt,296pt 宽的面板减去标题只剩约 195pt。
                PanelGlassMenuPicker(selection: $settings.menuBarLyricsContent,
                                     options: MenuBarLyricsContent.allCases, label: MenuBarContentRow.label(for:))
            }
            row(L10n.t("歌词位置")) {
                SettingsPillSegmentedControl(
                    selection: $settings.menuBarLyricsPlacement,
                    options: MenuBarLyricsPlacement.allCases,
                    label: MenuBarPlacementRow.label(for:)
                )
            }
            // 放在菜单栏正中时宽度模式与对齐方式管不到(窗口宽跟着内容走、恒居中),判据同设置页那一组(`MenuBarLayoutRows`);
            // 宽度滑杆两种位置都管,标题按宽度模式和位置叫「宽度」或「最大宽度」(`MenuBarWidthRow.title`)。
            let centerInUse = MenuBarPlacementRow.centerInUse(settings)
            if !centerInUse {
                row(L10n.t("宽度模式")) {
                    SettingsPillSegmentedControl(
                        selection: $settings.menuBarLyricsWidthMode,
                        options: MenuBarLyricsWidthMode.allCases,
                        label: { mode in
                            switch mode {
                            case .fixed: return L10n.t("固定")
                            case .adaptive: return L10n.t("自适应")
                            }
                        }
                    )
                }
            }
            sliderRow(MenuBarWidthRow.title(settings), value: Binding(
                get: { menuBarWidthThrottle.value(or: Double(settings.menuBarLyricsWidth)) },
                set: { menuBarWidthThrottle.update($0, commit: settings.setMenuBarLyricsWidth(fromSlider:)) }
            ), range: AppSettings.menuBarLyricsWidthRange, step: 10,
               onEditingChanged: {
                   menuBarWidthThrottle.editingChanged($0, commit: settings.setMenuBarLyricsWidth(fromSlider:))
               })
            // 两种宽度模式都有,放在菜单栏正中时藏(恒居中),判据跟设置页那一行同(`MenuBarWidthModeRow`)。
            if !centerInUse {
                alignmentRow(selection: $settings.menuBarLyricsAlignment,
                             options: LyricsRestingAlignment.menuBarOptions,
                             label: LyricsAlignmentSegmentedControl.label(for:))
            }
            // 「副行」「字号」补,同灵动岛那两行 —— 都是这块面板建好之后才加进设置页的
            // (副行 09-06、字号 09-03),漏回补。顺序跟设置页一致:「副行」属「布局」组(排几行是版面),
            // 「字号」属「字体」组,排在它下面正好让下面那句「由副行决定」的原因就在上一行。
            // 显示歌名时没有歌词句、没有副行,判据同设置页 `MenuBarContentRows`(原因在最上面「显示内容」那行)。
            if settings.menuBarLyricsContent == .lyrics {
                row(L10n.t("副行")) {
                    PanelGlassMenuPicker(selection: $settings.menuBarSecondaryChoice,
                                         options: MenuBarSecondaryChoice.allCases, label: { $0.displayName })
                }
            }
            // 同设置页:两行的译文 / 读音才有「无译文时 / 无读音时」(06 章决策 105)。
            if settings.menuBarShowsSecondaryFallback {
                secondaryFallbackRow(secondary: settings.menuBarSecondaryLine, selection: $settings.menuBarSecondaryFallback)
            }
            menuBarFontSizeRow
        case .touchBar:
            // 跟设置页「布局」卡同序(显示封面 → 显示播放控制 → 对齐方式 → 副行),「字号」在「外观」卡、排在最后,
            // 让「由副行决定」的原因就在上一行(同菜单栏那格)。收哪几项见 06 章决策 37。
            toggleRow(L10n.t("显示封面"), isOn: $settings.touchBarShowsArtwork)
            toggleRow(L10n.t("显示播放控制"), isOn: $settings.touchBarShowsControls)
            alignmentRow(selection: $settings.touchBarLyricsAlignment,
                         options: LyricsRestingAlignment.notchOptions,
                         label: LyricsAlignmentSegmentedControl.label(for:))
            secondaryLineRow(selection: $settings.touchBarSecondaryLine)
            // 同设置页:选了译文 / 读音才有「无译文时 / 无读音时」(17 章决策 58)。
            if settings.touchBarSecondaryLine.isPerLineText {
                secondaryFallbackRow(secondary: settings.touchBarSecondaryLine, selection: $settings.touchBarSecondaryFallback)
            }
            touchBarFontSizeRow
        case .lyricsWindow:
            // 「背景」两行跟设置页那一段同序、同判据:方向只在渐变档出现(纯色没有方向可言),
            // 跟菜单栏「对齐方式」是同一条规矩 —— **藏一个旋钮的前提是把"为什么"摆在它上面**,
            // 这里"为什么"就是正上方那一行「样式」。
            row(L10n.t("样式")) {
                PanelGlassMenuPicker(
                    selection: $settings.lyricsWindowBackgroundMode,
                    options: [.artwork, .solid, .gradient],
                    label: { mode in
                        switch mode {
                        case .artwork: L10n.t("跟随封面")
                        case .solid: L10n.t("纯色")
                        case .gradient: L10n.t("渐变")
                        case .glass: L10n.t("毛玻璃")
                        }
                    })
            }
            if settings.lyricsWindowBackgroundMode == .gradient {
                row(L10n.t("方向")) {
                    PanelGlassMenuPicker(
                        selection: $settings.lyricsWindowGradientDirection,
                        options: [.vertical, .horizontal],
                        label: { $0 == .vertical ? L10n.t("从上到下") : L10n.t("从左到右") })
                }
            }
            // 动态封面**当场生效**:PlaybackCoordinator 订阅着这个值、拨一下就重算一次
            // (见那边 `settings.$motionCoverEnabled` 那条 sink),不用等下一首。说明文字跟设置页
            // 那一行同一句词条。
            toggleRow(L10n.t("动态封面"),
                      help: L10n.t("仅部分专辑提供；低电量或「减弱动态效果」时自动暂停"),
                      isOn: $settings.motionCoverEnabled)
            // 同设置页「布局 › 对齐方式」(完整尺寸)。
            alignmentRow(selection: $settings.lyricsWindowLyricsAlignment,
                         options: LyricsRestingAlignment.notchOptions,
                         label: LyricsAlignmentSegmentedControl.label(for:),
                         help: L10n.t("「自动」按对唱声部对齐，合唱居中，无对唱信息时靠左"))
            // 同设置页「字体 › 字号缩放」(完整尺寸,在随窗口算出的字号上整体乘),跟「迷你窗口」那一格的字号对称。
            // 这一块没有预览,拖动中节流写设置(同迷你字号那根)。
            sliderRow(L10n.t("字号缩放"), value: Binding(
                get: { fullFontScaleThrottle.value(or: settings.lyricsWindowFontScalePercent) },
                set: { fullFontScaleThrottle.update($0, commit: commitFullFontScale) }
            ), range: LyricsWindowListTuning.Item.fontScale.range, step: LyricsWindowListTuning.Item.fontScale.step,
               readout: LyricsWindowListTuning.Item.fontScale.percentText,
               onEditingChanged: { fullFontScaleThrottle.editingChanged($0, commit: commitFullFontScale) })
        case .lyricsManager:
            // 行在 PanelLyricsManagerRows(带自己的小标题和分组框),body 里单独摆。
            EmptyView()
        case .translation:
            // 同设置页「歌词 › 语言 › 译文语言」(引擎那份配置,改完存盘)。悬浮歌词、歌词窗口各自那一份开关在 `displayedOnGroup`。
            row(L10n.t("译文语言")) {
                PanelGlassMenuPicker(
                    selection: Binding(
                        get: { features.lyricsTranslationLanguage },
                        set: { features.lyricsTranslationLanguage = $0; Task { await features.save() } }
                    ),
                    options: LyricsTranslationLanguage.allCases,
                    label: \.displayName)
            }
            // 同设置页那一行(引擎那份配置,改完存盘),排在译文语言下面同设置页。
            toggleRow(L10n.t("无译文时自动翻译"),
                      help: features.translationReach.summary,
                      isOn: Binding(
                        get: { features.lyricsMachineTranslation },
                        set: { features.lyricsMachineTranslation = $0; Task { await features.save() } }
                      ))
        case .romanization:
            // 常用五种语言(同设置页那五格),写法同设置页:AppSettings 存盘,LocalPlaybackSource 让这一首当场重新加载。
            // 其余语言在「全部设置…」里。
            ForEach(Self.commonReadings, id: \.option.rawValue) { reading in
                toggleRow(reading.title, help: reading.help, isOn: Binding(
                    get: { settings.romanizationScripts.contains(reading.option) },
                    set: { on in
                        var next = settings.romanizationScripts
                        if on { next.insert(reading.option) } else { next.remove(reading.option) }
                        settings.romanizationScripts = next
                        LocalPlaybackSource.shared.romanizationScripts = next
                    }))
                // 「日语读音」紧跟日语那一行,日语勾着才出现,同设置页那一行(写法也同:存盘 + 当场重新加载这一首)。
                if reading.option == .japanese, settings.romanizationScripts.contains(.japanese) {
                    japaneseReadingRow
                }
            }
        case .overlayFont:
            // 同悬浮歌词那一格背面的「字号」,一根滑杆直接拖到想要的大小。
            sliderRow(L10n.t("字号"), value: Binding(
                get: { overlayFontSizeThrottle.value(or: settings.fontSize) },
                set: { overlayFontSizeThrottle.update($0, commit: commitOverlayFontSize) }
            ), range: AppSettings.overlayFontSizeRange,
               onEditingChanged: { overlayFontSizeThrottle.editingChanged($0, commit: commitOverlayFontSize) })
        case .lyricsOffset:
            // 步长同设置「快捷键 › 歌词时间轴 › 步长」(快捷键、卡片上的 ± 和面板 ↑ ↓ 都按它走);下面一行把这一首调回 0。
            row(L10n.t("步长")) {
                HStack(spacing: 6) {
                    Text(String(format: L10n.t("%@ 秒"), AppSettings.formattedSeconds(ms: settings.lyricsOffsetStepMs)))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Stepper("", value: Binding(
                        get: { Double(settings.lyricsOffsetStepMs) / 1000 },
                        set: { settings.lyricsOffsetStepMs = Int(($0 * 1000).rounded()) }
                    ), in: 0.05...2.0, step: 0.05)
                    .namedForAccessibility()
                    .labelsHidden()
                    .controlSize(.mini)
                }
            }
            row(L10n.t("歌词偏移归零")) {
                PanelOffsetResetButton()
            }
        case .lockPosition:
            // 悬浮歌词的摆法(同设置页「位置」:控制器订阅着这个值自己落位,直接写设置就行),自由摆放时再给「长按拖动」。
            row(L10n.t("位置")) {
                PanelGlassMenuPicker(selection: $settings.overlayPlacementMode,
                                     options: OverlayPlacementMode.allCases,
                                     label: OverlayPlacementSegmentedControl.label(for:))
            }
            if settings.overlayPlacementMode == .free {
                toggleRow(L10n.t("长按拖动"), isOn: $settings.overlayDragNeedsLongPress)
            }
        case .miniWindow:
            // 迷你窗口顶部显示哪几样,同设置页歌词窗口那一段迷你那几格。
            toggleRow(L10n.t("封面"), isOn: $settings.lyricsWindowMiniShowsCover)
            toggleRow(L10n.t("时间"), isOn: $settings.lyricsWindowMiniShowsTime)
            toggleRow(L10n.t("进度条"), help: L10n.t("关闭后，仅在悬停显示播放控制时出现"),
                      isOn: $settings.lyricsWindowMiniShowsProgress)
            // 同设置页迷你那一段「字体 › 字号」(上限,窗口小了文字跟着缩),同一个属性、同一个区间。
            sliderRow(L10n.t("字号"), value: Binding(
                get: { miniFontSizeThrottle.value(or: settings.lyricsWindowMiniFontSize) },
                set: { miniFontSizeThrottle.update($0, commit: commitMiniFontSize) }
            ), range: AppSettings.lyricsWindowMiniFontSizeRange,
               help: L10n.t("此为上限：窗口足够大时使用此字号，窗口缩小时文字随之缩小，以免超出窗口"),
               onEditingChanged: { miniFontSizeThrottle.editingChanged($0, commit: commitMiniFontSize) })
        case .volume:
            // 点哪台切到哪台,当前那台打勾;同灵动岛、歌词窗口的输出面板(`AudioOutputMonitor.select`)。
            ForEach(outputs.devices, id: \.id) { device in
                let current = outputs.defaultID == device.id
                Button { outputs.select(device.id) } label: {
                    row(device.name) {
                        Image(systemName: current ? "checkmark" : device.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(current ? Color.accentColor : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }

    /// 「显示读音」那一格背面列的常用五种,同设置页「标注读音的语言」那五格。
    private struct Reading {
        let title: String
        let option: RomanizationScripts
        let help: String
    }

    private static var commonReadings: [Reading] {
        [
            Reading(title: L10n.t("日语"), option: .japanese, help: L10n.t("罗马字，如 こんにちは → konnichiwa")),
            Reading(title: L10n.t("韩语"), option: .korean, help: L10n.t("罗马字，如 안녕하세요 → annyeonghaseyo")),
            Reading(title: L10n.t("普通话"), option: .chinese, help: L10n.t("拼音，如 你好 → nǐ hǎo")),
            Reading(title: L10n.t("粤语"), option: .cantonese, help: L10n.t("粤拼（Jyutping），如 你好 → nei5 hou2")),
            Reading(title: L10n.t("闽南语"), option: .hokkien, help: L10n.t("台罗（Tâi-lô），如 阮 → guán")),
        ]
    }

    /// 分组框下面那句说明,只有菜单栏那格有。
    @ViewBuilder private var footnote: some View {
        if case .surface(.menuBar) = target {
            // **这一整段四行**(宽度模式 / 最大宽度 / 副行 / 字号)改的都是菜单栏那一项占多宽,
            // 而这张面板正锚在那一项上 —— 面板开着期间状态栏项不许重建(见 MenuBarStatusItem.present
            // 里的 panelIsOpen 分支),所以拖的时候菜单栏上不会当场变。明说一句,别让人以为拖了没反应。
            Text(L10n.t("收起面板后生效"))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .padding(.leading, 4)
        }
    }

    // MARK: 滑杆区间

    /// 灵动岛主行字号的可调区间。真源在 Core(`NotchLyricRowMetrics.mainFontSizeRange`,11…17,
    /// 上限是"最大字号下两行 + 间距仍塞得进行高上限 44pt"倒推出来的),跟设置页「字体」组那根读同一份,
    /// 别在这里写字面量。提成计算属性是因为 Swift 的区间运算符必须跟左操作数同一行,行内写下来超长。
    private static var notchFontSizeRange: ClosedRange<Double> {
        Double(NotchLyricRowMetrics.mainFontSizeRange.lowerBound)
            ... Double(NotchLyricRowMetrics.mainFontSizeRange.upperBound)
    }

    /// 菜单栏歌词字号的可调区间(10…16,上限由状态栏项 22pt 高推出)。同上,真源在
    /// `MenuBarMarqueeRenderer.fontSizeRange`。
    private static var menuBarFontSizeRange: ClosedRange<Double> {
        Double(MenuBarMarqueeRenderer.fontSizeRange.lowerBound)
            ... Double(MenuBarMarqueeRenderer.fontSizeRange.upperBound)
    }

    // MARK: 行组件(比设置页那套 SettingsRow 紧得多 —— 这里总宽只有 296pt)

    private func row<Control: View>(_ title: String, help: String? = nil,
                                   @ViewBuilder control: () -> Control) -> some View {
        PanelQuickRow(title, help: help, control: control)
    }

    // 「值没变就不写」(SteppedSlider 把守卫留给调用点):拖动中量化后多半是同一个值,字号每写一次重建一轮字体,
    // 宽度每写一次重启窗口的 frame 动画,还都整对象广播一次 AppSettings。
    private func commitOverlayFontSize(_ value: Double) {
        guard value != settings.fontSize else { return }
        settings.fontSize = value
    }

    private func commitOverlayWidth(_ value: Double) {
        guard value != settings.overlayWidth else { return }
        settings.overlayWidth = value
        // 关着的时候不碰控制器:没必要为一个看不见的窗口把它建出来(窗口本身不存在时 setWidth 也只是空转)。
        // 重新打开时 setVisible 会按持久化值把几何一并应用上。
        if settings.classicOverlayEnabled {
            LyricsOverlayWindowController.shared.setWidth(value)
        }
    }

    private func commitNotchFontSize(_ value: Double) {
        guard value != settings.notchFontSize else { return }
        settings.notchFontSize = value
    }

    private func commitFullFontScale(_ value: Double) {
        guard value != settings.lyricsWindowFontScalePercent else { return }
        settings.lyricsWindowFontScalePercent = value
    }

    private func commitMiniFontSize(_ value: Double) {
        guard value != settings.lyricsWindowMiniFontSize else { return }
        settings.lyricsWindowMiniFontSize = value
    }

    /// 「日语读音」:罗马字 / 假名两档,说明随选中那档(同设置页那一行的副标题)。写法同设置页:存盘,再让本地播放源当场按新写法重载这一首。
    /// 用下拉不用分段:英文、俄文的标题加两档分段排不下一行,会换到标题下面多占一行高。
    private var japaneseReadingRow: some View {
        row(L10n.t("日语读音"),
            help: settings.japaneseReadingStyle == .kana ? L10n.t("只给汉字标注平假名") : L10n.t("整句标注罗马字")) {
            PanelGlassMenuPicker(
                selection: Binding(
                    get: { settings.japaneseReadingStyle },
                    set: { newValue in
                        settings.japaneseReadingStyle = newValue
                        LocalPlaybackSource.shared.japaneseReading = newValue
                    }
                ),
                options: JapaneseReadingStyle.allCases,
                label: { style in
                    switch style {
                    case .romaji: return L10n.t("罗马字")
                    case .kana: return L10n.t("假名")
                    }
                }
            )
        }
    }

    /// 这块面板里几根单滑杆的读数一律按四位数留宽(宽度那根最多四位):各行滑杆是同一个宽、读数又是同一个宽,
    /// 滑杆左端才逐行对齐;按各自的最大值留宽的话,两位数那根会比四位数那根往右错一截。
    private static var readoutWidest: String { String(format: L10n.t("%@pt"), "0000") }

    /// displayValue:读数要显示的不是设定值本身时给它(灵动岛宽度用 —— 真实宽度还要过一道
    /// "两只耳朵放得下按钮"的下限,报设定值会跟编辑台里那根条上的数字对不上,见
    /// `NotchEditorStage.effectiveWidth`)。不给就报设定值,其余两根滑杆行为一字未变。
    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double = 1,
                           displayValue: ((Double) -> Double)? = nil,
                           readout: ((Double) -> String)? = nil,
                           help: String? = nil,
                           onEditingChanged: @escaping (Bool) -> Void = { _ in }) -> some View {
        row(title, help: help) {
            HStack(spacing: 6) {
                // SteppedSlider 而不是原生带步长的构造器:后者会在轨道下面画一排刻度点
                // (「没有意义,不好看」)。这一根尤其明显 —— 面板总宽
                // 只有 296pt、滑杆 128pt,宽度那两根的刻度密到直接连成一条实线。
                SteppedSlider(value: value, in: range, step: step, onEditingChanged: onEditingChanged)
                    .controlSize(.mini)
                    .frame(width: 128)
                StableReadout(text: readout?(value.wrappedValue)
                                  ?? String(format: L10n.t("%@pt"), "\(Int(displayValue?(value.wrappedValue) ?? value.wrappedValue))"),
                              widest: Self.readoutWidest, font: .system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func toggleRow(_ title: String, help: String? = nil,
                           isOn: Binding<Bool>) -> some View {
        row(title, help: help) {
            SettingsSwitch(isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }

    /// 灵动岛「宽度」—— **一行双滑块**:左边那只是稳态宽(没 hover 时多宽),右边那只是展开宽。
    ///
    /// ~09-14 之间这里是**两根单滑块**(「宽度」+「展开宽度」各占一行)。合并的由头是
    /// 这块面板同日补进「副行」「字号」之后灵动岛那格要到 7 行、比上面的「正在播放」卡还高;但
    /// 合并本身是**对的**而不只是省地方 —— 用户当初提这个功能时说的就是"设置一个上限和一个下限",
    /// 编辑台那根早已是 `RangeSlider`,只有这块面板一直拆着两根,同一件事在两个
    /// 入口长成两副样子。合完之后形态一致,读数也跟编辑台同一个口径(两者相等时只报一个数)。
    ///
    /// 两只滑块**共用** `usableWidthRangeOnCurrentScreen`,不再碰
    /// `usableExpandedWidthRangeOnCurrentScreen`(那个是给单滑块入口用的,下界 = 稳态真实宽)——
    /// "展开不许比稳态窄"改由 `RangeSlider` 内部的 `NotchWidthRangeDrag` 管,跟编辑台同一条路。
    ///
    /// 落盘仍走 `NotchEditorStage.commitWidths`(三个写入口唯一的落盘路径),且跟合并前一样
    /// **拖动中就落**:编辑台推迟到松手是因为它要在拖动期间切预览 chrome 的展开态,这块面板
    /// 没有预览、不需要那套本地 @State。

    private var notchWidthRow: some View {
        row(L10n.t("宽度")) {
            HStack(spacing: 6) {
                RangeSlider(
                    lower: settings.notchContentWidth,
                    upper: settings.notchExpandedContentWidth,
                    range: NotchEditorStage.usableWidthRangeOnCurrentScreen,
                    // step 仍然是 10:这根是兜底通路、旁边没有实时预览,粗一点反而好落值
                    // (编辑台那根是 2)。
                    step: 10, tint: .accentColor,
                    lowerLabel: L10n.t("灵动岛宽度"), upperLabel: L10n.t("灵动岛展开宽度"),
                    valueText: { String(format: L10n.t("%@pt"), "\(Int($0))") },
                    onChange: { steady, expanded in
                        NotchEditorStage.commitWidths(steady: steady, expanded: expanded)
                    },
                    onEditingChanged: { _ in })
                    // 高度不能省:`RangeSlider` 内部是 GeometryReader + `.frame(maxHeight: .infinity)`,
                    // 不钉高度它会把这一行撑到父容器那么高。16pt 跟旁边几根 `.controlSize(.mini)`
                    // 的 `SteppedSlider` 一边高。
                    .frame(width: 128, height: 16)
                StableReadout(text: notchWidthValueText,
                              widest: String(format: L10n.t("%@–%@pt"), "\(Int(NotchWidthBounds.storageRange.upperBound))",
                                             "\(Int(NotchWidthBounds.storageRange.upperBound))"),
                              font: .system(size: 10), minWidth: 62)
                    .foregroundStyle(.tertiary)
                    // 读数是两只滑块的镜像、不是第三个可读元素:它们各自带着 accessibilityValue,
                    // 都进无障碍树 VoiceOver 会把同一个值读两遍(同编辑台那根)。
                    .accessibilityHidden(true)
            }
        }
    }

    /// 双滑块那一行的读数:口径跟编辑台 `widthValueText` 一致 —— 报的是**真实**宽度(过了
    /// "两只耳朵放得下"那道下限,所以跟设定值可能不等),两者相等(展开不加宽)时只报一个数。
    private var notchWidthValueText: String {
        let steady = Int(NotchEditorStage.effectiveWidth(baseWidth: settings.notchContentWidth))
        let expanded = Int(NotchEditorStage.effectiveExpandedWidth(
            steadyBase: settings.notchContentWidth,
            expandedBase: settings.notchExpandedContentWidth))
        if expanded == steady {
            return String(format: L10n.t("%@pt"), "\(steady)")
        }
        return String(format: L10n.t("%@–%@pt"), "\(steady)", "\(expanded)")
    }

    /// 「副行」行。灵动岛与菜单栏共用同一个四选一枚举(`LyricSecondaryLine`)和
    /// 同一套显示名,只是各存各的键 —— 所以只传 Binding,不像 `alignmentRow` 那样泛型化。
    /// 控件同「风格」「对齐方式」用 `.menu` 下拉,三条理由见 `alignmentRow` 头注(296pt 放不下
    /// 四档分段、分段控件按选中项重量宽度、这个文件已有的宽选项行就是 `.menu`)。
    private func secondaryLineRow(selection: Binding<LyricSecondaryLine>) -> some View {
        row(L10n.t("副行")) {
            PanelGlassMenuPicker(selection: selection, options: LyricSecondaryLine.allCases,
                                 label: { $0.displayName })
        }
    }

    /// 「无译文时 / 无读音时」:灵动岛、菜单栏、触控栏三格各绑各的设置,标题跟着副行那一档走。
    private func secondaryFallbackRow(secondary: LyricSecondaryLine,
                                      selection: Binding<LyricSecondaryFallback>) -> some View {
        row(LyricSecondaryFallback.rowTitle(for: secondary)) {
            PanelGlassMenuPicker(selection: selection, options: LyricSecondaryFallback.allCases,
                                 label: { $0.displayName })
        }
    }

    /// 拖回系统字号那一格存 0;相等守卫,同一个值不再广播。拖动中由 `menuBarFontSizeThrottle` 节流调用。
    private func commitMenuBarFontSize(_ newValue: Double) {
        let range = MenuBarMarqueeRenderer.fontSizeRange
        let quantized = min(max(CGFloat(newValue.rounded()), range.lowerBound), range.upperBound)
        let stored: CGFloat = quantized == MenuBarMarqueeRenderer.systemPointSize ? 0 : quantized
        guard stored != settings.menuBarLyricsFontSize else { return }
        settings.menuBarLyricsFontSize = stored
    }

    /// 菜单栏「字号」行。三件事跟设置页那行(`MenuBarFontSizeRow`)一字不差,别在
    /// 这里简化:
    ///   ① 读的是**生效字号**(`MenuBarMarqueeRenderer.font.pointSize`)而不是存储值 —— 存 0 表示
    ///      "跟随系统",直接把 0 喂给滑杆滑块会跑到最左边;
    ///   ② 拖回系统字号那一格时**存 0** 而不是那个数字,这样没有单独的「跟随系统」按钮也保住语义;
    ///   ③ 拖动中经 `menuBarFontSizeThrottle` 节流再写,写之前还有相等守卫:量化后的等值赋值照样广播
    ///      objectWillChange,而菜单栏那边订阅着这个值、每次都会 refresh()。
    ///
    /// 副行开着时两行字号由行高推出(10 / 9pt)、滑杆翻了也没效果 —— 跟设置页一样**行留着、把滑杆
    /// 换成一句灰字「由副行决定」**,不整行隐藏(那会变成"字号去哪了")。原因就在它正上方一行,
    /// 符合这块面板"停用/隐藏一个旋钮的前提是把为什么摆在它上面"那条(见菜单栏「对齐方式」处)。
    @ViewBuilder private var menuBarFontSizeRow: some View {
        row(L10n.t("字号")) {
            if !settings.menuBarFontSizeApplies {
                Text(L10n.t("由副行决定"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 6) {
                    SteppedSlider(value: Binding(
                        get: { menuBarFontSizeThrottle.value(or: Double(MenuBarMarqueeRenderer.font.pointSize)) },
                        set: { menuBarFontSizeThrottle.update($0, commit: commitMenuBarFontSize) }
                    ), in: Self.menuBarFontSizeRange, step: 1,
                       onEditingChanged: { menuBarFontSizeThrottle.editingChanged($0, commit: commitMenuBarFontSize) })
                        .controlSize(.mini)
                        .frame(width: 128)
                    StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(menuBarFontSizeThrottle.value(or: Double(MenuBarMarqueeRenderer.font.pointSize))))"),
                                  widest: Self.readoutWidest, font: .system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    /// 触控栏「字号」行。副行开着时两行的字号由触控栏的高定(见 `TouchBarLyricsStyle`),滑杆让位成一句灰字
    /// 「由副行决定」;「无译文时 / 无读音时」选了只显示歌词时照常显示滑杆(`TouchBarLyricsStyle.fontSizeApplies`)。
    /// 跟设置页那一行同进同出(同 `menuBarFontSizeRow`)。存的是原值,读的时候夹回区间。
    @ViewBuilder private var touchBarFontSizeRow: some View {
        if !TouchBarLyricsStyle.fontSizeApplies(secondary: settings.touchBarSecondaryLine,
                                                fallback: settings.touchBarSecondaryFallback) {
            row(L10n.t("字号")) {
                Text(L10n.t("由副行决定"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        } else {
            sliderRow(L10n.t("字号"), value: Binding(
                get: { TouchBarLyricsStyle.clampedFontSize(settings.touchBarLyricsFontSize) },
                set: { newValue in
                    // 相等守卫同设置页那根:拖动中每个鼠标事件都写一次,量化后大量等值赋值照样广播。
                    guard newValue != settings.touchBarLyricsFontSize else { return }
                    settings.touchBarLyricsFontSize = newValue
                }
            ), range: TouchBarLyricsStyle.fontSizeRange)
        }
    }

    /// 「对齐方式」行。三个形态和触控栏各一行,枚举不同(悬浮歌词是四档的
    /// `OverlayDuetAlignmentOverride`,灵动岛/菜单栏/触控栏共用 `LyricsRestingAlignment`——
    /// 它也有了「自动」,但菜单栏不提供,所以选项列表由调用方**显式**传(`notchOptions` /
    /// `menuBarOptions`),不再在这里 `allCases`),所以泛型化 + 标签用闭包传 —— 标签本身**一定要用
    /// 各自设置页那份 `label(for:)`**,不在这里另写:控件里叫「左对齐」而这儿叫「左」就是同一个值的
    /// 两种叫法(悬浮歌词那边为这件事专门把 label 提成了 static func)。
    ///
    /// 标题直接复用既有词条「对齐方式」,不新造 —— 跟设置页一字不差,也省一条要翻译的串。
    ///
    /// 用 `.pickerStyle(.menu)` 下拉,**不用分段控件**,三个理由:
    ///   ① 这块面板总宽只有 296pt。四档标签(自动/居中/左对齐/右对齐)按设置页那份手搓控件的
    ///      每档 56pt 下限算就要 220pt 以上,加标题和行内边距直接超;
    ///   ② macOS 把 SwiftUI 的分段 Picker 桥接成 `NSSegmentedControl`,而它**按当前选中段的
    ///      文字重新量宽度** —— 选哪个控件就多宽(设置页为这件事修了三轮才改成手搓,见
    ///      `LyricsAlignmentSegmentedControl` 头注)。在一块定宽面板里那是会把整行挤变形的;
    ///   ③ 这个文件里已有的宽选项行(灵动岛「风格」)用的就是 `.menu`,同一套语言。
    private func alignmentRow<Value: Hashable>(
        selection: Binding<Value>, options: [Value], label: @escaping (Value) -> String, help: String? = nil
    ) -> some View {
        row(L10n.t("对齐方式"), help: help) {
            PanelGlassMenuPicker(selection: selection, options: options, label: label)
        }
    }

    // MARK: 底栏

    private var footer: some View {
        Button {
            close()
            // 一次性信箱把设置窗口翻到「歌词显示」页(见 AppActions.pendingSettingsSelection),
            // 再顺手把那一页停在这一格自己的分段上 —— 那边是 @AppStorage,直接写
            // UserDefaults 就行,窗口已经开着也会立刻跟着翻。
            if let section = target.appearanceSectionValue {
                UserDefaults.standard.set(section, forKey: LyricsSurface.appearanceSectionStorageKey)
                AppActions.shared.requestSettings(.tab(.appearance))
            } else if let section = target.lyricsSectionValue {
                UserDefaults.standard.set(section, forKey: SettingsSearchCatalog.lyricsSectionKey)
                AppActions.shared.requestSettings(.tab(.lyrics))
            } else {
                AppActions.shared.requestSettings(.tab(.shortcuts))
            }
            AppActions.shared.openSettings?()
        } label: {
            Label(L10n.t("全部设置…"), systemImage: "gearshape")
                .font(.system(size: 11))
        }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .padding(.bottom, 10)
    }
}

/// 快捷设置里的一行:标题在左、控件在右,32pt 高、淡底。分组框由调用方套(行与行之间留 1pt 缝当分隔线)。
/// 比设置页那套 SettingsRow 紧得多 —— 这里总宽只有 296pt。控件不让位,标题差一点放不下时先缩字(到 90%)再截断。
/// 别改成折两行:分组框第一行的标题折行后整行发白(离屏渲染实测)。
struct PanelQuickRow<Control: View>: View {
    let title: String
    var help: String?
    /// 这一行此刻用不了,名字跟着变淡(控件自己 `.disabled`)。
    var dimmed: Bool
    let control: Control

    init(_ title: String, help: String? = nil, dimmed: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.help = help
        self.dimmed = dimmed
        self.control = control()
    }

    /// 标题跟控件排一行放得下就排一行(标题至多缩到 90%);放不下就把控件换到标题下面、靠右,不截标题
    /// (长语言里分段控件本身就宽,标题会被截成「Режим…」)。见 14 章决策 172。
    var body: some View {
        ViewThatFits(in: .horizontal) {
            inline(titleSize: 11.5)
            inline(titleSize: 11.5 * 0.9)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(titleStyle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                HStack {
                    Spacer(minLength: 0)
                    control
                }
            }
            .padding(.vertical, 6)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .background(Color.primary.opacity(0.05))
        .modifier(OptionalHelp(text: help))
        .settingsControlName(title)
    }

    /// 变淡写在字色里、不写成视图的 `.opacity`,深浅跟用不了的格子同一档:玻璃里 `.primary` 字压不淡(06 章决策 116)。
    private var titleStyle: AnyShapeStyle {
        dimmed ? AnyShapeStyle(Color.primary.opacity(0.4)) : AnyShapeStyle(.primary)
    }

    private func inline(titleSize: CGFloat) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: titleSize))
                .foregroundStyle(titleStyle)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 6)
            control
        }
    }
}

/// 分组框上面那行小标题。
struct PanelQuickCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 「歌词偏移归零」那颗「重置」:这首没调过时灰着。自己订阅偏移,调一下不带着整片快捷设置重算。
private struct PanelOffsetResetButton: View {
    @State private var offsetMs = PlaybackCoordinator.shared.trackLyricsOffsetMs

    var body: some View {
        Button(L10n.t("重置")) { PlaybackCoordinator.shared.resetLyricsOffset() }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
            .disabled(offsetMs == 0)
            .onReceive(PlaybackCoordinator.shared.$trackLyricsOffsetMs.removeDuplicates()) { offsetMs = $0 }
    }
}

/// 面板里的下拉:弹的是系统菜单(菜单窗口不算「点到面板外面」,见 MenuBarPanelController 的局部点击监听),
/// 外面套一层玻璃胶囊,同设置页的玻璃按钮。别换成 `SettingsGlassMenuPicker`:那颗弹的是 popover,另一扇窗,
/// 点它面板就收起了(同文件头注那条)。
private struct PanelGlassMenuPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(label(selection)).font(.system(size: 11))
        }
        .modifier(PanelMenuCapsule())
        .namedValueForAccessibility(label(selection))
    }
}

/// 面板下拉的外形:无边框菜单 + 玻璃胶囊。
private struct PanelMenuCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 22)
            .settingsGlassMenuCapsule()
    }
}

/// 悬浮歌词「主题」的下拉:内置几套,再是自存的,跟设置页那块画廊、⚙ 菜单的主题子菜单同一份列表。
/// 当前配色对得上哪套就勾哪套,标题同工具栏摘要(`currentThemeLabel`,都对不上写「自定义」);选了走 `applyKeepingUnsaved`
/// (手调没存的那套留着能恢复)。系统菜单而不是画廊:296pt 放不下预览卡,理由同 `PanelGlassMenuPicker`。
/// 条目只用 `PanelGlassMenuPicker` 那种纯文字 Picker:SwiftUI `Menu` 里放 `Toggle` 条目或 `Image(nsImage:)` 图标,
/// 实测整份菜单画不出条目,见 04 章决策 21。
private struct PanelThemeMenu: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let themes = ColorTheme.builtInPresets + settings.customColorThemes
        let current = ColorTheme.current(settings)
        let selected = themes.first { $0.hasSameColors(as: current) }?.id
        PanelGlassMenuPicker(
            selection: Binding(get: { selected },
                               set: { id in themes.first(where: { $0.id == id })?.applyKeepingUnsaved(to: settings) }),
            options: themes.map { Optional($0.id) },
            label: { id in themes.first(where: { $0.id == id })?.name ?? OverlayThemeSettingsRows.currentThemeLabel })
    }
}

/// 灵动岛「预设」的下拉:内置四套,再是我的预设,跟设置页「预设」浮层同一份列表。当前设置对得上哪套就勾哪套,标题同工具栏摘要
/// (`NotchStylePreset.currentLabel`,都对不上写「自定义」);选了走 `applyKeepingUnsaved`(手调没存的那套留着能恢复)。
/// 条目只用纯文字 Picker,理由同 `PanelThemeMenu`。
private struct PanelNotchPresetMenu: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let presets = NotchStylePreset.known(settings)
        let selected = NotchStylePreset.currentMatch(settings)?.id
        PanelGlassMenuPicker(
            selection: Binding(get: { selected },
                               set: { id in presets.first(where: { $0.id == id })?.applyKeepingUnsaved(to: settings) }),
            options: presets.map { Optional($0.id) },
            label: { id in presets.first(where: { $0.id == id })?.name ?? NotchStylePreset.currentLabel })
    }
}

/// 一行文字真被截断时,悬停用系统提示显示全文;放得下时不出现。挂在 `.font` / `.lineLimit(1)` 里面:量整句宽度的那一份
/// 要跟着用同一个字体。提示直接挂在文字上,垫在背景里的指针碰不到、盖在上面的会挡住点击。
struct TruncatedTextHelp: ViewModifier {
    let text: String
    @State private var shownWidth: CGFloat = 0
    @State private var fullWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shownWidth = $0 }
            .background(alignment: .leading) {
                Text(verbatim: text)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullWidth = $0 }
            }
            .modifier(OptionalHelp(text: fullWidth > shownWidth + 0.5 ? text : nil))
    }
}

/// 只有真给了说明才挂 tooltip —— `.help("")` 会留一条空 tooltip。
struct OptionalHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.help(text)
        } else {
            content
        }
    }
}
