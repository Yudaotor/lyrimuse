import AppKit
import LyrimuseCore
import SwiftUI

// 设置窗口的一套卡片式组件。参考 Dropover 的设置界面重做——它跟
// macOS 原生 `.formStyle(.grouped)` 的差别是结构性的,不是调调间距就能得到的:
//
// 1) 每页顶部有一个**居中的大标题 + 居中说明段落**。原生 Form 把标题交给工具栏
//    (navigationTitle),说明只能塞进 Section 的 header/footer。
// 2) 每一行是「前导图标 + 标题 + 标题下一行次要说明 + 尾部控件」四件套。原生 Form 的
//    Toggle/Picker 只有一个标签,说明得另外找地方放(尾注或"?"气泡)。
// 3) 有从属选项时,从属项在**同一张卡内**、用发丝分隔线隔开、控件右对齐,视觉上明确表达
//    "它属于上面那一项"。原生 Form 里从属项跟主项是同级并排的,看不出归属。
//
// 所以这套组件不是给 Form 套皮,而是直接用 ScrollView + VStack 手搭。原生 Form 的三个
// 好处(自动对齐控件标签、自动分组卡、自动尾注位置)在这里由 SettingsRow/SettingsCard
// 各自显式接管。
//
// 分隔线为什么要调用方自己插(CardDivider),不由 SettingsCard 自动加:SwiftUI 的
// ViewBuilder 不给遍历子视图的公开手段,想"在每两个子视图之间自动插一条线"只能用
// _VariadicView 那套下划线开头的私有 API。这个项目已经在 Package.swift 里吃过一次
// "依赖不稳定的东西就编译不过"的亏,不为省几行调用代码去碰私有 API。

// MARK: - 液态玻璃(macOS 26+)

// macOS 26 起系统提供"液态玻璃"材质(Liquid Glass):一层会折射背后内容、带镜面高光和
// 边缘光的半透明材质,并且同一个 GlassEffectContainer 里的多个玻璃元素靠近时会互相融合。
//
// 本项目部署目标是 macOS 14,所以三个入口全部用 #available 门控,旧系统原样退回改版前的
// 外观(一层 primary 低透明度叠加 + 普通按钮),不做任何降级模拟——半透明材质靠自己用
// 模糊+渐变糊出来通常比干净的纯色更糟。
//
// 实测核实过这台机器(macOS 27.0 / SDK 26.4.1 / Swift 6.3.1)上这几个 API 在
// `-target arm64-apple-macosx14.0` 下确实能通过类型检查:.glassEffect(_:in:)、
// .glassEffect(.regular.tint(_).interactive())、GlassEffectContainer、
// .buttonStyle(.glass)、.buttonStyle(.glassProminent)。

extension View {
    /// 卡片背景。玻璃材质自带形状裁剪,不需要再额外 .background/.clipShape。
    ///
    /// 玻璃之外**必须**再补一条发丝描边。拿两页的实机截图逐像素采样量过:
    /// 「播放器」页卡片填充 #FAFAFA~#FEFEFE、页面底色 #FFFEFF,**差值只有 1~5/255**,肉眼
    /// 基本看不出卡片边界;而「外观」页量出来底色 #F3F3F3、卡片 #FEFEFE(卡片比底色还亮,
    /// 方向相反)。同一份 SettingsCard 在两页长得不一样,是因为液态玻璃的可见度**完全取决于
    /// 它背后有什么**——纯白底上它几乎折射不到任何东西。描边不依赖背后内容,是"卡片边界一定
    /// 看得见、且每一页都一致"的唯一保证。
    ///
    /// 放在 sheet 里的卡片传 `inSheet: true`,画下面「sheet 里的玻璃替身」:sheet 里的玻璃一直是失焦那一档。
    /// 整块可点的卡片传 `interactive: true`:悬停 / 按下由玻璃自己给反馈(`.interactive()`),旧系统没有这一档。
    func settingsCardBackground(cornerRadius: CGFloat, inSheet: Bool = false, interactive: Bool = false) -> some View {
        modifier(SettingsCardBackground(cornerRadius: cornerRadius, inSheet: inSheet, interactive: interactive))
    }

    /// 设置侧栏搜索框的材质("像系统设置那样的液态玻璃"):macOS 26+ 用
    /// `.glassEffect`,旧系统退回 quaternary 圆角底 —— 跟上面的卡片背景同一个取舍,不在旧系统上
    /// 模拟玻璃。不用 `.interactive()`:那是按钮的悬停 / 按压回弹,输入框不需要。两档都补 0.5pt
    /// 发丝描边:侧栏本身就是半透明材质,玻璃压在材质上边界很淡,描边保证框看得见。
    /// 调用点在 Settings/SettingsSearch.swift 的 `SettingsSearchField`、歌词管理侧栏的搜索框。
    @ViewBuilder
    func settingsSearchFieldBackground(cornerRadius: CGFloat = 8) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
        } else {
            background(shape.fill(.quaternary.opacity(0.7)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }

    /// 卡片里的单行输入框(`TextField` / `SecureField`):胶囊形的底加发丝描边,跟同一行的玻璃胶囊按钮同一种形状,
    /// 比按钮的底深一档、看得出是填字的地方。挂在输入框本身上,换掉原生的描边样式(`.roundedBorder`)。
    /// 获得焦点时描边换成强调色:调用方已经给输入框挂了自己的 `.focused(...)` 时把那个值传进 `focused`;不传时由这里
    /// 自己挂一个焦点状态,别在不传 `focused` 的同时再挂 `.focused(...)`(两个焦点绑定抢同一个输入框)。
    /// 密码框(`SecureField`)同样挂这个。放在 sheet 里传 `inSheet: true`,画 sheet 里的替身(sheet 里的玻璃一直是失焦那一档)。
    /// 小号(`.controlSize(.small)`)跟小号玻璃按钮一样高。
    /// macOS 26 之前退回 quaternary 底加描边,同 `settingsSearchFieldBackground`。见 14 章决策 289。
    /// `invalid`:填的内容不能用,描边换成红的(焦点在不在里面都一样)。
    func settingsGlassTextField(inSheet: Bool = false, focused: Bool? = nil, invalid: Bool = false) -> some View {
        modifier(SettingsGlassTextField(inSheet: inSheet, focused: focused, invalid: invalid))
    }

    /// 歌词窗口播放时弹出的那组浮层的底(「⋯」菜单、你的常听、翻译与发音、输出设备、简介、操作提示)。
    /// macOS 26 起是液态玻璃 + 淡白发丝边,更早的系统退回 ultraThinMaterial + 淡白描边;两档同一层投影。
    /// 深浅跟调用点的 colorScheme 走(有封面背景时调用点强制深色)。`compact` 是操作提示那种小条:投影收一档。
    /// 见 07 章决策 155。
    @ViewBuilder
    func lyricsWindowFloatingPanelBackground(cornerRadius: CGFloat = 18, compact: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                .shadow(color: .black.opacity(compact ? 0.25 : 0.35), radius: compact ? 14 : 24, y: compact ? 6 : 10)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                .shadow(color: .black.opacity(compact ? 0.25 : 0.35), radius: compact ? 14 : 24, y: compact ? 6 : 10)
        }
    }

    /// 浮在设置页内容上面的提示条(引擎配置「应用中」那条)的底。macOS 26 起是玻璃,更早的系统退回 regularMaterial;
    /// 两档都带发丝边和一层浅投影:它压在会滚动的内容上,要跟底下的卡片分得开。
    @ViewBuilder
    func settingsFloatingBarBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.quaternary))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
    }

    /// 页面里那个唯一的强调按钮(「请作者喝杯咖啡」)。macOS 26 起用 .glassProminent,
    /// 更早的系统退回原来的 .borderedProminent —— 两者都吃 .tint。
    /// sheet 里跟 `settingsGlassButtons(inSheet: true)` 并排时传 `inSheet: true`:那边的替身画成胶囊,
    /// 常规尺寸的 .glassProminent 默认是圆角矩形,不传两颗形状对不上。
    /// 从不激活的面板、气泡里(迷你歌词窗口、菜单栏图标位置提示)传 `inInactivePanel: true`:那里 .glassProminent 恒画成失焦的灰色,
    /// 像禁用;改用 .borderedProminent 并按激活状态画,尺寸不变。见 07 章决策 249。
    func settingsProminentGlassButton(tint: Color, inSheet: Bool = false, inInactivePanel: Bool = false) -> some View {
        modifier(SettingsProminentGlassButton(tint: tint, inSheet: inSheet, inInactivePanel: inInactivePanel))
    }

    /// 行尾控件里的按钮统一套玻璃按钮样式。
    ///
    /// 它是挂在**祖先**上的:调用点自己显式写了 .buttonStyle(.link) 的按钮
    /// (「将当前配色存为新主题…」「恢复默认文字与配色」这类文字链接)不会被它盖掉——SwiftUI 里
    /// 离 Button 更近的那个 buttonStyle 胜出,这正是我们想要的:它们本来就该是链接样式。
    ///
    /// 放在 sheet 里的按钮传 `inSheet: true`,同 `settingsCardBackground`。
    func settingsGlassButtons(inSheet: Bool = false) -> some View {
        modifier(SettingsGlassButtons(inSheet: inSheet))
    }

    /// 编辑台工具栏按钮的外观,五段编辑台(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏 / 歌词窗口)共用,
    /// 各段的对齐占位也必须用它,不然占位和真按钮不同宽。macOS 26 起是玻璃胶囊(跟设置页其余按钮一套),
    /// 更早的系统退回 `.bordered`。两种都是 small:各编辑台 26pt 的工具栏行高按它定。
    @ViewBuilder
    func editorToolbarButtonStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else {
            buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    /// 编辑台工具栏的一行(或整块)单独一层玻璃容器。整页那层容器(`SettingsGlassContainer`)里的玻璃共享一次取色,
    /// 工具栏挨着预览,不隔开的话窗口激活时按钮会染上预览里封面背景、桌面照片的颜色。见 14 章决策 115。
    @ViewBuilder
    func editorToolbarGlassGroup() -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 0) { self }
        } else {
            self
        }
    }

    /// 玻璃按钮那一排里的菜单(如「⋯」)。菜单不吃 `.buttonStyle(.glass)`,也不认标签上的 padding / frame:macOS 26 起
    /// 画成无边框菜单,外面套同一种可交互玻璃,宽高跟玻璃文字按钮一致(24pt 高);更早的系统用按钮样式的菜单。
    /// 标签写成文字里嵌符号(`Text(Image(systemName:))`):单独一个 Image 时旧系统按符号本身的高度画,ellipsis 很扁。
    /// 鼠标事件被菜单自己接走,外面那层可交互玻璃收不到,悬停、按下的反馈由 `GlassMenuFeedback` 补(见 11 章决策 135)。
    ///
    /// 菜单自己的悬停说明传 `help`,别在 `Menu` 外面挂 `.help`:那样里面每一项自己的说明都会丢(见 11 章决策 217)。
    func settingsGlassMenu(help: String? = nil) -> some View {
        settingsGlassMenuShape().background {
            if let help {
                Color.clear
                    .contentShape(Rectangle())
                    .help(help)
                    .overlay { MenuButtonToolTip(text: help) }
            }
        }
    }

    @ViewBuilder
    private func settingsGlassMenuShape() -> some View {
        if #available(macOS 26.0, *) {
            menuStyle(.borderlessButton)
                .frame(width: 38, height: 24)
                .glassEffect(.regular.interactive(), in: Capsule())
                .modifier(GlassMenuFeedback())
        } else {
            menuStyle(.button)
                .fixedSize()
        }
    }

    /// 图标本身点了弹系统菜单、不加任何外观(卡片上的来源小图标这类):菜单盖在图上,标签是同尺寸的透明块,
    /// 图的大小、位置、颜色都不变,没有底、边框和下拉箭头。品牌图不能进 `Menu` 的标签:无边框菜单会压平标签、重绘颜色。
    /// 悬停换手形、说明 `label`;底下的图不单独进旁白,旁白读成菜单按钮 `label`。见 12 章决策 202。
    func settingsIconMenu<Items: View>(size: CGFloat, label: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        accessibilityHidden(true)
            .overlay {
                Menu(content: items) {
                    Color.clear.frame(width: size, height: size)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .help(label)
                .accessibilityLabel(label)
            }
    }

    /// 带文字的玻璃下拉的那层胶囊(菜单栏面板的快捷设置用):系统菜单本体外面套可交互玻璃,宽度跟着当前选项走,
    /// 不像 settingsGlassMenu 那样钉成图标按钮的 38pt。更早的系统用一层淡底胶囊。
    @ViewBuilder
    func settingsGlassMenuCapsule() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
                .modifier(GlassMenuFeedback())
        } else {
            background(Capsule().fill(Color.primary.opacity(0.08)))
        }
    }

    /// 歌词窗口里那些浮在内容之上的玻璃胶囊(音量、窗口操作)。跟卡片同一套写法(玻璃 + 一条发丝描边),
    /// 描边的理由见 settingsCardBackground:液态玻璃的可见度完全取决于背后有什么,而歌词
    /// 窗口的背景是被高斯模糊过的专辑封面,亮暗随歌变化 —— 没有描边时边界时有时无。
    func clearGlassCapsule(rim: Color) -> some View {
        modifier(ClearGlassCapsule(rim: rim))
    }
}

/// `clearGlassCapsule` 的本体,理由同 `SettingsCardBackground`:设置页歌词窗口预览里也有这种胶囊(「搜索歌词…」)。
private struct ClearGlassCapsule: ViewModifier {
    let rim: Color
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !glassDisabled {
            // 用 .clear 不是 .regular。
            //
            // Liquid Glass 有两档材质:.regular 是磨砂,给普通 UI 用,在深色背景上就是一块
            // 不透明的浅灰;.clear 才是给**浮在图像/媒体之上**的元素用的,更通透、能让背后
            // 的内容透过来 —— Apple Music 那个音量胶囊正是这种场景。用户连着
            // 两次指出"这个没透明",第一次的原因是玻璃套玻璃(见调用点注释),第二次就是
            // 这里:位置改对了,材质档还是磨砂的那一档。
            //
            // 官方guidance 说 .clear 通常需要配一层压暗来保证对比度 —— 这里的图标和滑块
            // 本来就是白色系,压暗那一层由 rim 描边和滑块自身的阴影兜住,不额外加。
            content.glassEffect(.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(rim, lineWidth: 0.5))
        } else {
            content.background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().strokeBorder(rim, lineWidth: 0.5))
        }
    }
}

/// 把一页里所有玻璃卡片包进同一个 GlassEffectContainer——同一个容器内的玻璃元素才会在
/// 靠近时互相融合、并共享一次材质采样(各自独立套 .glassEffect 只是 N 层互不相干的玻璃)。
/// 别为了省渲染把整页这一层拿掉:实测拿掉后切页时合成一帧最长 173ms、GPU 146ms,留着时都在 13ms 以内(14 章决策 112)。
struct SettingsGlassContainer<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                // 玻璃有**自己一套**出现/消失动画,跟调用方写的 `.transition(...)` 各跑各的。
                //
                // macOS 26 起,同一个容器里的玻璃元素在插入/移除时默认走
                // `GlassEffectTransition.matchedGeometry`:新出现的那块玻璃从中心放大成完整卡片
                // (Apple 专门给出 `.identity` 这个选项,本身就说明默认不是"直接出现")。而
                // `.transition` 管的只是卡片里的**内容**(文字、控件),玻璃背景是容器统一渲染的
                // 一层,`.opacity` 拦不住它。
                //
                // 表现出来就是:「歌词」「歌词显示」两页的分段选择器明明写了"切段用纯淡入淡出",
                // 换段时整块内容还是会从中间胀开一下 —— 用户连报两次。
                //
                // 关在**容器**这一层而不是逐个分段点去挂:设置窗口里"换标签页"的地方不止那两处
                // (账号页两个、Last.fm 统计页一个),而它们全都长在这个容器里;卡片随开关展开/
                // 收起的那些地方(`.settingsCard`,从顶边 0.98 缩放)也一样 —— 那一条本来就想要
                // "从这一行下面长出来",玻璃再叠一次中心形变只是干扰。
                content().glassEffectTransition(.identity)
            }
        } else {
            content()
        }
    }
}

// MARK: - sheet 里的玻璃替身

// `.glassEffect` 与 `.buttonStyle(.glass)` 的材质只认窗口级的激活外观,sheet 不会成为主窗口、拿不到它:放进
// sheet 的玻璃不管 sheet 有没有焦点都画成失焦那一档(平的浅灰、没有投影)。文字颜色和 `.glassProminent` 的
// 着色认的是 key 状态,不受影响。`settingsCardBackground` / `settingsGlassButtons` 传 `inSheet: true` 时画这里
// 的替身:纯色底,外圈一条上下发亮、两侧压暗的发丝描边,获得焦点时内侧加一圈高光,浅色下加投影,照着玻璃两档的
// 样子画;App 在前台画获得焦点那一档,退到后台画失焦那一档。按钮宽高跟 `.glass` 逐档一致,换样式不挪布局。
//
// 颜色对齐玻璃两档的实际像素,改之前按 11 章决策 57 的量法重新量:SwiftUI 半透明叠色的实际效果跟标称透明度
// 不成正比,按透明度心算会偏。

/// 替身的底色与边。
private enum SheetGlassStandIn {
    /// 卡片底色。浅色前台不透明(投影只有不透明的形状才画得出来),其余三档半透明、叠在 sheet 底色上。
    static func cardFill(dark: Bool, active: Bool) -> Color {
        if dark { return Color.white.opacity(active ? 0.112 : 0.092) }
        return active ? Color(white: 0.996) : Color.black.opacity(0.077)
    }

    /// 按钮底色。浅色前台不透明(同上);浅色后台是半透明的灰,放在白底上、卡片上都跟失焦的玻璃一样深。
    static func buttonFill(dark: Bool, active: Bool, pressed: Bool) -> Color {
        if dark { return Color.white.opacity(pressed ? 0.2 : (active ? 0.13 : 0.092)) }
        if pressed { return Color.black.opacity(0.09) }
        return active ? Color(white: 0.98) : Color(white: 0.88).opacity(0.62)
    }

    /// 输入框底色:比卡片底深一档(凹下去),前台后台一样。
    static func fieldFill(dark: Bool) -> Color {
        dark ? Color.black.opacity(0.18) : Color.black.opacity(0.045)
    }

    static func cardEdge(dark: Bool, active: Bool) -> SheetGlassEdge {
        switch (dark, active) {
        case (false, true): SheetGlassEdge(rimEnds: .black.opacity(0.06), rimSides: .black.opacity(0.28), highlight: nil)
        case (false, false): SheetGlassEdge(rimEnds: .black.opacity(0.17), rimSides: .black.opacity(0.28), highlight: nil)
        case (true, true): SheetGlassEdge(rimEnds: .clear, rimSides: .black.opacity(0.67), highlight: .white.opacity(0.29))
        case (true, false): SheetGlassEdge(rimEnds: .black.opacity(0.32), rimSides: .black.opacity(0.5), highlight: nil)
        }
    }

    static func buttonEdge(dark: Bool, active: Bool) -> SheetGlassEdge {
        switch (dark, active) {
        case (false, true): SheetGlassEdge(rimEnds: .black.opacity(0.06), rimSides: .black.opacity(0.26), highlight: .white.opacity(0.9))
        case (false, false): SheetGlassEdge(rimEnds: .black.opacity(0.18), rimSides: .black.opacity(0.27), highlight: nil)
        case (true, true): SheetGlassEdge(rimEnds: .clear, rimSides: .black.opacity(0.64), highlight: .white.opacity(0.3))
        case (true, false): SheetGlassEdge(rimEnds: .black.opacity(0.32), rimSides: .black.opacity(0.47), highlight: nil)
        }
    }
}

/// 玻璃的边:外圈一条发丝描边(上下两端一种颜色、两侧一种),获得焦点时内侧再加一圈上下亮、往两侧淡出的高光。
private struct SheetGlassEdge {
    let rimEnds: Color
    let rimSides: Color
    let highlight: Color?
}

private struct SheetGlassEdgeOverlay<S: InsettableShape>: View {
    let shape: S
    let edge: SheetGlassEdge
    /// 两端的颜色过渡到两侧的颜色走多长(占高度的比例):卡片只过渡圆角那一截,胶囊一直过渡到中线。
    let reach: CGFloat
    let highlightWidth: CGFloat

    var body: some View {
        ZStack {
            // 描边在形状外面一圈,同玻璃。
            shape.inset(by: -0.5)
                .strokeBorder(Self.endsAndSides(ends: edge.rimEnds, sides: edge.rimSides, reach: reach), lineWidth: 0.5)
            if let highlight = edge.highlight {
                shape.strokeBorder(Self.endsAndSides(ends: highlight, sides: highlight.opacity(0), reach: reach),
                                   lineWidth: highlightWidth)
            }
        }
        .allowsHitTesting(false)
    }

    private static func endsAndSides(ends: Color, sides: Color, reach: CGFloat) -> LinearGradient {
        LinearGradient(stops: [.init(color: ends, location: 0), .init(color: sides, location: reach),
                               .init(color: sides, location: 1 - reach), .init(color: ends, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

private struct SettingsGlassDisabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 关掉玻璃卡片 / 玻璃按钮,一律走 macOS 26 之前那一档。设置页的歌词窗口预览要它:那张预览是把整扇歌词窗口
    /// `scaleEffect` 缩小画进去的,玻璃里的内容不吃这层缩放和裁切,会按原尺寸画到预览框外面(07 章决策 156)。
    var settingsGlassDisabled: Bool {
        get { self[SettingsGlassDisabledKey.self] }
        set { self[SettingsGlassDisabledKey.self] = newValue }
    }
}

/// `settingsCardBackground` 的本体:要读 `settingsGlassDisabled`,所以是 ViewModifier。
private struct SettingsCardBackground: ViewModifier {
    let cornerRadius: CGFloat
    let inSheet: Bool
    let interactive: Bool
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), !glassDisabled {
            if inSheet {
                content.modifier(SheetGlassCardBackground(shape: shape))
            } else {
                content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
            }
        } else {
            content.background(shape.fill(Color.primary.opacity(0.05)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
    }
}

/// `settingsGlassTextField` 的本体:要读控件尺寸、外观和 `settingsGlassDisabled`。
private struct SettingsGlassTextField: ViewModifier {
    let inSheet: Bool
    let focused: Bool?
    let invalid: Bool
    @FocusState private var ownFocus: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    func body(content: Content) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let shape = Capsule()
        let isFocused = focused ?? ownFocus
        let field = Group {
            if focused == nil {
                content.focused($ownFocus)
            } else {
                content
            }
        }
            .textFieldStyle(.plain)
            .padding(.horizontal, small ? 9 : 11)
            .padding(.vertical, small ? 3 : 5)
            .opacity(isEnabled ? 1 : 0.55)
        let edge = shape.strokeBorder(invalid ? Color.red.opacity(0.85)
                                          : isFocused ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.1),
                                      lineWidth: invalid || isFocused ? 1.5 : 0.5)
            .allowsHitTesting(false)
        if #available(macOS 26.0, *), !glassDisabled {
            if inSheet {
                field.background(shape.fill(SheetGlassStandIn.fieldFill(dark: colorScheme == .dark))).overlay(edge)
            } else {
                field.glassEffect(.regular, in: shape).overlay(edge)
            }
        } else {
            field.background(shape.fill(.quaternary.opacity(0.7))).overlay(edge)
        }
    }
}

/// `settingsProminentGlassButton` 的本体,理由同 `SettingsCardBackground`。
private struct SettingsProminentGlassButton: ViewModifier {
    let tint: Color
    let inSheet: Bool
    let inInactivePanel: Bool
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    func body(content: Content) -> some View {
        if inInactivePanel {
            // 两样缺一不可:.glassProminent 配这个环境值是更深的灰,.borderedProminent 不配它照样是灰的。
            content.buttonStyle(.borderedProminent).tint(tint).environment(\.controlActiveState, .key)
        } else if #available(macOS 26.0, *), !glassDisabled {
            // 主按钮一律胶囊;同一排的 `settingsGlassButtons()` 也要写 `.buttonBorderShape(.capsule)`,不写是圆角方形。
            // 只在玻璃这一支换:旧系统上取消键也是系统默认样子,保持同形。
            content.buttonStyle(.glassProminent).tint(tint).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.borderedProminent).tint(tint)
        }
    }
}

/// `settingsGlassButtons` 的本体,理由同 `SettingsCardBackground`。
private struct SettingsGlassButtons: ViewModifier {
    let inSheet: Bool
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !glassDisabled {
            if inSheet {
                content.buttonStyle(SheetGlassButtonStyle())
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            content
        }
    }
}

private struct SheetGlassCardBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme
    @State private var appActive = NSApplication.shared.isActive

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content
            .background {
                shape.fill(SheetGlassStandIn.cardFill(dark: dark, active: appActive))
                    .shadow(color: .black.opacity(appActive && !dark ? 0.13 : 0), radius: 16, y: 2)
            }
            // 内侧一条细线:玻璃边缘里面那一像素的明暗。
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.065), lineWidth: 0.5)
                .allowsHitTesting(false))
            .overlay(SheetGlassEdgeOverlay(shape: shape, edge: SheetGlassStandIn.cardEdge(dark: dark, active: appActive),
                                           reach: 0.06, highlightWidth: 0.5))
            .modifier(AppActivityTracking(isActive: $appActive))
    }
}

private struct SheetGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SheetGlassButton(configuration: configuration)
    }
}

private struct SheetGlassButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var appActive = NSApplication.shared.isActive

    var body: some View {
        let dark = colorScheme == .dark
        let pressed = configuration.isPressed
        // 字号、内边距跟 `.glass` 同档:文字、图标加文字、纯图标几种标签排出来的宽高都跟它逐个相等。
        let (fontSize, horizontal, vertical): (CGFloat, CGFloat, CGFloat) = switch controlSize {
        case .mini, .small: (11, 10, 3)
        case .large, .extraLarge: (13, 14, 6)
        default: (13, 12, 4)
        }
        configuration.label
            .font(.system(size: fontSize))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .background {
                Capsule()
                    .fill(SheetGlassStandIn.buttonFill(dark: dark, active: appActive, pressed: pressed))
                    .shadow(color: .black.opacity(appActive && !dark && !pressed ? 0.035 : 0), radius: 3, y: 2)
            }
            .overlay(SheetGlassEdgeOverlay(shape: Capsule(), edge: SheetGlassStandIn.buttonEdge(dark: dark, active: appActive),
                                           reach: 0.5, highlightWidth: dark ? 1.5 : 1))
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
            .modifier(AppActivityTracking(isActive: $appActive))
    }
}

/// App 在不在前台:替身按它挑画哪一档。
private struct AppActivityTracking: ViewModifier {
    @Binding var isActive: Bool

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                isActive = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                isActive = false
            }
    }
}

// MARK: - 卡片出现/消失的动画

extension Animation {
    /// 开关切换导致某张卡整体出现/消失时用的曲线。
    ///
    /// 必须在**改状态那一处**用 withAnimation 显式包起来,不要图省事在卡片列容器上挂
    /// .animation(_:value:)——那样动的是容器自身的几何,同一个事务里任何不相干的布局变化都
    /// 会被一起动起来(这个项目在"歌词窗口"的进度条上刚踩过:封面动画挂在容器外层链上,把
    /// 首次打开时进度条的位置也一起动了,看着像进度条从顶上飘下来)。
    static var settingsCardReveal: Animation { .smooth(duration: 0.3) }
}

extension AnyTransition {
    /// 卡片出现/消失:淡入淡出 + 从顶边轻微缩放,读起来像"从这一行下面长出来"。
    static var settingsCard: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
    }
}

// MARK: - 页面容器

// 一整页设置。负责:页面背景、居中的标题/说明、卡片列的宽度与间距、滚动。
//
// 卡片列宽度钉在 maxCardColumnWidth 并居中——窗口可以拖得很宽,但一行设置拉到 1000pt
// 宽会让"标题在最左、控件在最右"两端相距太远,眼睛要来回扫。参考图里 Dropover 也是
// 让卡片列保持一个固定的舒适宽度、两侧留白。
// 内容宽度由 `SettingsPageColumnLayout` 定：常驻滚动条出现与否都不改变卡片列的位置，也绝不比可见区宽。
//
// 别换回「量宽度存进 @State 再 `.frame(width:)`」：用 `onGeometryChange` 回写，内容宽于可见区时宽度来回
// 振荡，设置窗口一打开就因 AppKit 布局循环崩溃（14 章决策 113）；用覆盖式 reduce 的偏好量，真实宽度被
// 默认值 0 冲掉，等于没量。也别把 ScrollView 包进 GeometryReader：它截断 safe area 的传播，「外观」页
// 顶上那条 `.safeAreaInset` 预览会和点击命中区错开。
private struct FixedWidthScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            SettingsPageColumnLayout {
                Color.clear
                    .containerRelativeFrame(.horizontal)
                    .frame(height: 0)
                    .accessibilityHidden(true)
                content()
            }
        }
    }
}

// 两个子视图：第一个是只用来量宽的 `containerRelativeFrame` 探针，第二个是页面内容。
//
// 接鼠标时系统「显示滚动条：自动」走常驻滚动条，它占约 17pt 布局宽度，ScrollView 提议的宽跟着变窄，
// 按提议宽排居中点会左移半个滚动条，所以容器宽只比提议宽多一条滚动条以内时按容器宽排、靠左摆，
// 右边那一条被滚动条盖住的只是卡片列 20pt 留白（14 章决策 167）。容器宽比提议宽多出更多时（容器把浮动侧栏
// 底下那块也算进来），只按提议宽排，不然整页右移、右侧被裁（`SettingsPageContentWidth`，14 章决策 192）。
// 报给 ScrollView 的宽度始终是提议宽。宽度由这一轮的提议和探针直接算出，不存状态、不回写。
// 量尺寸、摆位置一进来先给 `SettingsLayoutCounter` 加一：卡顿概况按它报卡住期间这页排了几次（14 章决策 347）。
private struct SettingsPageColumnLayout: Layout {
    private func contentWidth(visible: CGFloat?, subviews: Subviews) -> CGFloat {
        let container = subviews[0].sizeThatFits(.unspecified).width
        guard let visible, visible.isFinite else { return container }
        return SettingsPageContentWidth.resolve(
            visible: visible,
            container: container,
            scrollerWidth: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        SettingsLayoutCounter.shared.tick()
        let width = contentWidth(visible: proposal.width, subviews: subviews)
        let height = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        SettingsLayoutCounter.shared.tick()
        let width = contentWidth(visible: bounds.width, subviews: subviews)
        subviews[0].place(at: bounds.origin, proposal: .zero)
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

struct SettingsPage<Content: View>: View {
    let title: String
    var subtitle: String?
    // 只有"关于"页用得到:标题上方再压一张大图(App 图标)。做成可选参数而不是让"关于"页
    // 自己另搭一套页面容器,是为了让它跟其余几页共用同一份背景色/边距/滚动行为。
    var heroImage: NSImage?
    var heroSize: CGFloat = 88
    /// 要不要画页内那块大标题(标题 + 副标题 + 可选 hero 图)。
    ///
    /// 加:窗口标题栏本来就写着「设置 – 歌词显示」,
    /// 页内再来一遍 22pt 大标题是同一句话说两遍;而「歌词显示」那一页顶着一块接近真实尺寸的
    /// 编辑台,纵向每一分都金贵。做成开关而不是直接删掉 header —— 别的页(尤其「关于」那页要
    /// 压 App 图标)仍然靠它,而且这是页面容器的通用能力,不该为一页写死。
    var showsHeader: Bool = true
    @ViewBuilder let content: () -> Content

    // 参考图里卡片列约占窗口宽度的三分之二;这个窗口 idealWidth 是 860、侧边栏约 190,
    // 内容区约 670,取 600 留下两侧各 35pt 的呼吸空间。
    static var maxCardColumnWidth: CGFloat { 600 }

    var body: some View {
        FixedWidthScrollView {
            // spacing 传 0 而不是 14:GlassEffectContainer 的 spacing 是"多近才互相融合"的
            // 阈值,传 14 恰好等于卡片间距,相邻两张卡会**融成一整块玻璃**——间隙也被填成玻璃,
            // 这正是实测到「外观」页卡片间隙是 #F3F3F3(玻璃)而「播放器」页间隙是 #FFFEFF
            // (纯底色)的原因,两页因此长得不一样。每张卡都该是独立的一块面板,不要融合。
            SettingsGlassContainer(spacing: 0) {
                VStack(spacing: 14) {
                    if showsHeader { header }
                    content()
                }
            }
            .frame(maxWidth: Self.maxCardColumnWidth)
            // 顶部留白比底部大——标题上方需要明显的空,不然大标题会顶着工具栏
            .padding(.top, 26)
            .padding(.bottom, 28)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        // 页面底色用 .windowBackgroundColor,不用纯白的 .textBackgroundColor ——
        // 液态玻璃是"折射背后内容"的材质,铺在纯白上它几乎什么都折射不到(实测卡片与底色
        // 只差 1~5/255,见 settingsCardBackground 的注释)。换成窗口底色(浅色约 #ECECEC、
        // 深色约 #323232)之后,玻璃卡片相对底色是"抬起来、更亮"的一层,层次才立得住。节日里底色上再飘一层粒子,
        // 见 SettingsPageBackdrop。
        .background(SettingsPageBackdrop())
    }

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 6) {
            if let heroImage {
                Image(nsImage: heroImage)
                    .resizable()
                    .frame(width: heroSize, height: heroSize)
                    .padding(.bottom, 2)
            }
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // 比卡片列窄一截,让说明自然折成两三行居中排布(参考图就是这个观感),
                    // 而不是拉成贴着卡片边缘的一整行。
                    .frame(maxWidth: 380)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 6)
    }
}

// 顶部钉一条,下面才是滚动区。
//
// 这里刻意**不用** .safeAreaInset。那个修饰符是"悬浮"语义:被它修饰的 ScrollView 仍然
// 占着整块区域,内容会滑到那条悬浮层**底下**去:往下滚一段之后,第一张卡明明还看得见,
// 却既点不动、鼠标放上去连滚都滚不动(滚轮也收不到,所以不是坐标错位 —— 坐标错位只影响点击)。
//
// VStack 把固定头部和滚动区真正分成上下两块:滚动区只存在于头部下方,不存在"看得见却够不着"
// 的夹层。头部里的控件本身点不动(见 AppearanceSettingsTab.body 里那段注释),能交互的东西只放
// 滚动区。
struct SettingsPageWithStickyHeader<Header: View, Page: View>: View {
    @ViewBuilder let header: () -> Header
    @ViewBuilder let page: () -> Page

    var body: some View {
        VStack(spacing: 0) {
            header()
                .frame(maxWidth: .infinity)
                // 头部自带不透明底色。
                .background(Color(nsColor: .windowBackgroundColor))
            // 写成 VStack 的子项而不是 header 的 .overlay(alignment: .bottom):渲染结果一样,
            // 但子项这个写法把"它占一行高度"说清楚了,不用去想 overlay 会不会盖住底下那一行。
            // 分隔线统一画在这里,头部里的内容不各画一条。
            Divider()
            page()
        }
    }
}

// 跟 SettingsPage 完全同一套背景/边距/卡片列宽度/滚动,但页头由调用方自己给。
//
// "账号"那几页需要它:它们的页头是一个彩色图标徽标,而 Last.fm 那一个徽标是位图
// (见 accountIconBadge —— 它不是 SF Symbol,没法用 SettingsPage 的 title/subtitle/
// heroImage 三件套表达)。与其把 SettingsPage 的参数扩成一堆互斥的可选项,不如另开一个
// 只换页头、其余全部共用的容器。
struct SettingsPageCustomHeader<Header: View, Content: View>: View {
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        FixedWidthScrollView {
            // spacing 传 0,理由同 SettingsPage 那一处。
            SettingsGlassContainer(spacing: 0) {
                VStack(spacing: 14) {
                    header()
                        .padding(.bottom, 6)
                    content()
                }
            }
            .frame(maxWidth: SettingsPage<EmptyView>.maxCardColumnWidth)
            .padding(.top, 26)
            .padding(.bottom, 28)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        // 同 SettingsPage,理由见那一处注释。
        .background(SettingsPageBackdrop())
    }
}

// MARK: - 卡片

// 一张卡片。内部子行之间由调用方插 CardDivider() 隔开(理由见文件顶部注释)。
struct SettingsCard<Content: View>: View {
    /// 绝大多数卡用默认的 10;单独成段、背后垫了色光的卡(Last.fm「设置」段)跟足迹页的方块一样用 18。
    var cornerRadius: CGFloat = 10
    /// 放在 sheet 里的卡传 true,画 sheet 里的玻璃替身(同 `settingsCardBackground(inSheet:)`)。
    var inSheet = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .festivalPile(cornerRadius: cornerRadius, inSheet: inSheet)
        // macOS 26+ 是液态玻璃,更早的系统退回原来那层 primary 低透明度叠加(深浅外观下
        // 自动跟着前景色反转,不需要各写一套),见 settingsCardBackground。
        .settingsCardBackground(cornerRadius: cornerRadius, inSheet: inSheet)
    }
}

// 卡片内部的发丝分隔线。左侧缩进到跟标题文字对齐(不是贯穿整张卡)——参考图里分隔线
// 从标题的起始位置开始,不切到前导图标那一列。
struct CardDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, SettingsRowMetrics.textLeadingInset)
    }
}

// 行内各段的固定尺寸。抽出来是因为 CardDivider 的左缩进必须跟 SettingsRow 里图标列的
// 宽度严格一致,两处各写一个数字迟早会对不上。
enum SettingsRowMetrics {
    static let iconWidth: CGFloat = 20
    static let iconTextSpacing: CGFloat = 12
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 11
    /// 浮层里的行更紧凑:往上弹的浮层高度受舞台上方空间限制,行多的浮层每行省 3pt 就少滚一截。
    static let popoverVerticalPadding: CGFloat = 8
    /// SettingsRow 的尾部不超过这个高度时整块按中线对齐标题行;更高的(多行内容)只拿顶上这一截
    /// 的中线去对。28 盖得住单行控件里最高的那几种(分段选择器、玻璃按钮、带步进器的下拉框)。
    static let trailingAlignBand: CGFloat = 28
    // 图标列 + 图标与文字的间距 + 卡片左内边距 = 文字实际的左起点
    static var textLeadingInset: CGFloat { horizontalPadding + iconWidth + iconTextSpacing }
}

/// 标题是一个按空格分词的单词(`TileTitleWrap.isSingleSpacedWord`)时只排一行,放不下就缩字号:放不下的单个单词
/// SwiftUI 会从中间拆开折行。多个单词照常在词间折行,中日韩、泰文由系统按字 / 按词典折行。
struct SettingsTitleFit: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        if TileTitleWrap.isSingleSpacedWord(title) {
            // 竖向固定:只按宽度缩。不固定时副标题一折行,宽度够的标题也会被缩小
            content.lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
        } else {
            content
        }
    }
}

extension View {
    func settingsTitleFit(_ title: String) -> some View { modifier(SettingsTitleFit(title: title)) }
}

/// 设置行的纵向内边距:在浮层里(`SettingsPopoverShell` 发下来的 `settingsInPopover`)用紧凑的一档。
struct SettingsRowVerticalPadding: ViewModifier {
    @Environment(\.settingsInPopover) private var inPopover

    func body(content: Content) -> some View {
        content.padding(.vertical, inPopover ? SettingsRowMetrics.popoverVerticalPadding : SettingsRowMetrics.verticalPadding)
    }
}

private struct SettingsInPopoverKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsBoxedGroupsKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsSegmentsFollowWindowKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsOutlinedTilesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 当前是不是在 `SettingsPopoverShell` 里。行的纵向边距和 `SettingsRowGroup` 的画法按它分两种。
    var settingsInPopover: Bool {
        get { self[SettingsInPopoverKey.self] }
        set { self[SettingsInPopoverKey.self] = newValue }
    }

    /// `SettingsPillSegmentedControl` 的选中底跟着窗口退成灰色。只有设置窗口给 true;菜单栏面板、歌词窗口这类从不激活的
    /// 面板不给,那里 `controlActiveState` 一直是没激活,跟着走就永远是灰的(14 章决策 382)。
    var settingsSegmentsFollowWindow: Bool {
        get { self[SettingsSegmentsFollowWindowKey.self] }
        set { self[SettingsSegmentsFollowWindowKey.self] = newValue }
    }

    /// 小块(`SettingsToggleTile` / `SettingsControlCell`)画成极淡的底加一圈细描边,不用默认的灰底。直接铺在设置页卡片上、
    /// 一次排好几块时用(推送提醒的听歌报告卡):一块块灰底压在白色玻璃卡上发暗发闷。见 15 章决策 93。
    var settingsOutlinedTiles: Bool {
        get { self[SettingsOutlinedTilesKey.self] }
        set { self[SettingsOutlinedTilesKey.self] = newValue }
    }

    /// 卡片里也要把 `SettingsRowGroup` 画成圆角分组框(「全部设置」抽屉的各组卡,见 `SettingsGroupCard`)。浮层里恒为框,不用设它。
    var settingsBoxedGroups: Bool {
        get { self[SettingsBoxedGroupsKey.self] }
        set { self[SettingsBoxedGroupsKey.self] = newValue }
    }

    /// 宿主给浮层的高度上限(编辑台往上弹的浮层按按钮上方的空间算)。`SettingsPopoverShell` 取它和自己 `maxHeight` 里小的那个;
    /// 浮层视图套了一层 struct、宿主够不着 `maxHeight` 参数时用它往下传。
    var settingsPopoverMaxHeight: CGFloat? {
        get { self[SettingsPopoverMaxHeightKey.self] }
        set { self[SettingsPopoverMaxHeightKey.self] = newValue }
    }
}

private struct SettingsPopoverMaxHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// 宿主给浮层的最大总宽(浮层所在屏幕可用区宽减两侧余量)。只有编辑台工具栏那几个往上弹的浮层给:给了,内容一列
    /// 放不下时 `SettingsRowGroupStack` 把各组排成几列(`SettingsPopoverColumnsLayout`);不给就始终一列。
    var settingsPopoverMaxWidth: CGFloat? {
        get { self[SettingsPopoverMaxWidthKey.self] }
        set { self[SettingsPopoverMaxWidthKey.self] = newValue }
    }

    /// `SettingsPopoverShell` 发给内容的分列预算;最外层那个 `SettingsRowGroupStack` 用掉后对里面清成 nil,嵌套的组不再分列。
    var settingsPopoverColumnBudget: SettingsPopoverColumnBudget? {
        get { self[SettingsPopoverColumnBudgetKey.self] }
        set { self[SettingsPopoverColumnBudgetKey.self] = newValue }
    }
}

private struct SettingsPopoverMaxWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct SettingsPopoverColumnBudgetKey: EnvironmentKey {
    static let defaultValue: SettingsPopoverColumnBudget? = nil
}

/// 浮层内容分列的预算:一列多宽、内容区放得下多高、浮层最多多宽。见 14 章决策 248。
struct SettingsPopoverColumnBudget: Equatable {
    /// 一列的宽度,就是浮层的设计宽度(`SettingsPopoverShell.width`):每组在哪一列都跟单列时一样宽,不会折行或截断。
    var columnWidth: CGFloat
    var maxHeight: CGFloat
    var maxWidth: CGFloat

    var maxColumns: Int { PopoverColumnPlan.maxColumns(columnWidth: columnWidth, maxWidth: maxWidth) }
}

// MARK: - 一组设置行

/// 一组设置行。在浮层里(或设了 `settingsBoxedGroups` 的卡片里)画成圆角分组框、组名在框上方(同系统设置浮层的分组);
/// 其余卡片里不画框(卡片本身就是框),组名画成一行小标题。行与行之间的 `CardDivider()` 仍由行视图自己插。
///
/// 同一份行视图既进浮层也进「全部设置」抽屉,所以分组写在行视图里、画法交给宿主环境,别在两个宿主里各拼一遍。
struct SettingsRowGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsInPopover) private var inPopover
    @Environment(\.settingsBoxedGroups) private var boxedGroups

    var body: some View {
        if inPopover || boxedGroups {
            VStack(alignment: .leading, spacing: 5) {
                if let title {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
                VStack(spacing: 0) { content() }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.05)))
            }
            .padding(.horizontal, 10)
        } else {
            VStack(spacing: 0) {
                if let title {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, SettingsRowMetrics.horizontalPadding)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                }
                content()
            }
        }
    }
}

/// 一组小块排成等宽几列(开关小块 `SettingsToggleTile`、控件小块 `SettingsControlCell` 或自绘的格)。浮层高度有限:
/// 往上弹的浮层只有按钮上方那点空间,一行一个控件会撑高到要滚动。跟 `SettingsRowGroup` 同一个位置、同一种组名;
/// 小块自己带圆角底,所以不再套分组框。
struct SettingsTileGrid<Content: View>: View {
    var title: String?
    var help: String?
    /// 组名那一行右边的控件:管着整组的开关(关着时下面的格子可以一格都没有)。
    var accessory: AnyView?
    /// 设置搜索里这一组的名字,跟 `title` 不同才给(组名已经说了管什么,格子里就不再重复)。
    var searchTitle: String?
    /// 最后一行只剩一格时让它占满整行,不留空位。
    var fillsLastRow = false
    /// 浮层里的列数。卡片(「全部设置」抽屉)比浮层窄,最多排 2 列:3 列时名字截成「纯音乐/无歌词时收…」、附加按钮挤成「…」。
    var columns: Int = 2
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsInPopover) private var inPopover

    private var effectiveColumns: Int { inPopover ? columns : min(columns, 2) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let title {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let help { HelpButton(text: help) }
                    if let accessory {
                        Spacer(minLength: 8)
                        accessory
                    }
                }
                .padding(.leading, 6)
                .padding(.trailing, accessory == nil ? 0 : 10)
                .settingsSearchHighlight(title: searchTitle ?? title)
            }
            SettingsEqualColumns(columns: effectiveColumns, spacing: 6, fillsLastRow: fillsLastRow) { content() }
        }
        .padding(.horizontal, 10)
    }
}

/// 小块的圆角底:默认一层灰底;`settingsOutlinedTiles` 时极淡的底加一圈细描边。
private struct SettingsTileBackground: ViewModifier {
    @Environment(\.settingsOutlinedTiles) private var outlined

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if outlined {
            content
                .background(shape.fill(Color.primary.opacity(0.015)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        } else {
            content.background(shape.fill(Color.primary.opacity(0.05)))
        }
    }
}

/// 一个控件小块:图标 + 名字(+ ⓘ),右边是控件(下拉、取色块之类),圆角淡底。放进 `SettingsTileGrid`。
struct SettingsControlCell<Control: View>: View {
    var icon: String?
    let title: String
    var help: String?
    /// 设置搜索里的名字,跟 `title` 不同才给(同 `SettingsTileGrid.searchTitle`)。
    var searchTitle: String?
    @ViewBuilder let control: () -> Control
    /// 禁用时图标和名字变淡(同 `SettingsToggleTile`)。
    @Environment(\.isEnabled) private var isEnabled

    /// 名字跟控件排一行放得下就排一行;放不下就把控件换到名字下面、靠右,不截名字(长语言里分段控件本身就宽,
    /// 名字会被截成「Длинны…」)。见 14 章决策 172。
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                label(fits: true)
                Spacer(minLength: 6)
                control()
            }
            VStack(alignment: .leading, spacing: 4) {
                label(fits: false)
                HStack {
                    Spacer(minLength: 0)
                    control()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .modifier(SettingsTileBackground())
        .settingsSearchHighlight(title: searchTitle ?? title)
        .settingsControlName(title)
    }

    /// `fits`:排一行那一档按名字的完整宽度量(`fixedSize`),量不下才换到两行;两行那一档名字仍是单行、放不下照旧截断。
    @ViewBuilder private func label(fits: Bool) -> some View {
        HStack(spacing: 6) {
            if let icon {
                SymbolImage(name: icon, size: 12)
                    .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .environment(\.locale, Locale(identifier: "en"))
                    .accessibilityHidden(true)
                    .frame(width: 16)
            }
            Group {
                if fits {
                    Text(title).font(.system(size: 12.5)).lineLimit(1).fixedSize()
                } else {
                    Text(title).font(.system(size: 12.5)).lineLimit(1)
                }
            }
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            if let help { HelpButton(text: help) }
        }
    }
}

/// 一个开关小块:图标 + 名字(+ ⓘ)+ 可选的附加控件 + 小号开关,圆角淡底。名字最多三行:设置窗口最窄时两列小块里,
/// 长语言的标题要排三行才放得下,同一行另一格跟着留高(`SettingsEqualColumns`),见 17 章决策 64。`detail` 是名字下面
/// 一行小字(什么时候推这类状态),最多两行。
/// 附加控件(左 / 右分段、浓淡下拉、「试用」)跟名字、开关排一行放得下就排一行;放不下就换到名字下面、靠右,名字和开关
/// 仍排一行(同 `SettingsControlCell`),见 17 章决策 65。
struct SettingsToggleTile<Accessory: View>: View {
    var icon: String?
    let title: String
    var help: String?
    var detail: String?
    /// 设置搜索里的名字,跟 `title` 不同才给(同 `SettingsTileGrid.searchTitle`)。
    var searchTitle: String?
    let isOn: Binding<Bool>
    @ViewBuilder var accessory: () -> Accessory
    /// 禁用时图标、名字、小字跟开关一起变淡(`Toggle` 自己会变淡,`Text` 不会)。
    @Environment(\.isEnabled) private var isEnabled

    /// 开关放在 `ViewThatFits` 外面:没画出来的那一档里开关量出来比画出来宽 6pt(38 / 32),放在里面会把实际排得下一行的
    /// 判成放不下。第一档按名字排成一行的完整宽度量;`detail` 不参与(理想宽度记 0),小字照旧在剩下的宽里折行。
    /// 换到两行时开关对齐名字那一行(`toggleTileTitleRow`)。没有附加控件(或它此刻是空的)时两档排出来一样。
    var body: some View {
        HStack(alignment: .toggleTileTitleRow, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    iconView
                    titleStack(measuresDetail: false)
                    if let help { HelpButton(text: help) }
                    Spacer(minLength: 4)
                    // 附加控件按自身宽度画,不跟名字分压缩量。
                    accessory()
                        .fixedSize()
                        .settingsGlassButtons()
                        .buttonBorderShape(.capsule)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        iconView
                        titleStack(measuresDetail: true)
                        if let help { HelpButton(text: help) }
                        Spacer(minLength: 4)
                    }
                    .alignmentGuide(.toggleTileTitleRow) { $0[VerticalAlignment.center] }
                    accessory()
                        .fixedSize()
                        .settingsGlassButtons()
                        .buttonBorderShape(.capsule)
                }
            }
            SettingsSwitch(isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .modifier(SettingsTileBackground())
        .settingsSearchHighlight(title: searchTitle ?? title)
        .settingsControlName(title)
    }

    @ViewBuilder private var iconView: some View {
        if let icon {
            SymbolImage(name: icon, size: 12)
                .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                .environment(\.locale, Locale(identifier: "en"))
                .accessibilityHidden(true)
                .frame(width: 16)
        }
    }

    private func titleStack(measuresDetail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .settingsTitleFit(title)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(idealWidth: measuresDetail ? nil : 0)
            }
        }
    }
}

private extension VerticalAlignment {
    /// 开关小块里开关对齐的那条线:默认是整块的中线;附加控件换到第二行时改成名字那一行的中线。
    enum ToggleTileTitleRow: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }

    static let toggleTileTitleRow = VerticalAlignment(ToggleTileTitleRow.self)
}

extension SettingsToggleTile where Accessory == EmptyView {
    init(icon: String? = nil, title: String, help: String? = nil, detail: String? = nil, isOn: Binding<Bool>) {
        self.init(icon: icon, title: title, help: help, detail: detail, isOn: isOn) { EmptyView() }
    }
}

/// 语言网格(「标注读音的语言」「翻译语言包」)里的一格:圆形状态 + 语言名,两处都排 `SettingsEqualColumns(columns: 4)`。
/// 开着 / 装好了是玻璃底 + 强调色实心勾,没开 / 没装只剩细线、圆变空心(没装的空心圆里画下载箭头)。两处长一个样,只在这里改。
/// 能点的那一格外面套 `SettingsGlassHoverButtonStyle(cornerRadius: SettingsLanguageTile.cornerRadius)`。
/// `detail` 是语言名下面的一行小字(「标注读音的语言」常用五种的转写示例),给了的格子排两列。
struct SettingsLanguageTile: View {
    enum Mark: Equatable { case on, off, download, progress }

    static let cornerRadius: CGFloat = 10
    static let columns = 4

    let title: String
    let mark: Mark
    var detail: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        HStack(spacing: 6) {
            indicator
                .frame(width: 15, height: 15)
            VStack(alignment: .leading, spacing: 1) {
                // 英文语言名在四分之一卡宽里可能装不下:先缩一点,再不够单行 + 尾部省略号(同「歌词来源」网格)
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(mark == .on ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, detail == nil ? 0 : 6)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .background {
            if mark == .on {
                Color.clear.settingsCardBackground(cornerRadius: Self.cornerRadius)
            } else {
                shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
        }
        .contentShape(shape)
    }

    @ViewBuilder
    private var indicator: some View {
        switch mark {
        case .progress:
            ProgressView().controlSize(.mini)
        case .on, .off, .download:
            ZStack {
                Circle()
                    .fill(mark == .on ? Color.accentColor : .clear)
                    .overlay(Circle().strokeBorder(mark == .on ? .clear : Color.secondary.opacity(0.4), lineWidth: 1.5))
                if mark == .on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                } else if mark == .download {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 子视图按顺序排进等宽的 `columns` 列,一行的高度取这一行里最高的那个,每格都撑满自己那一行。
/// 不用 LazyVGrid:Lazy 容器在窗口不可见时不铺格子(同 MenuBarIconPicker 的取舍)。
struct SettingsEqualColumns: Layout {
    var columns: Int
    var spacing: CGFloat
    /// 最后一行只剩一格时让它占满整行。
    var fillsLastRow = false

    private func width(of index: Int, count: Int, total: CGFloat) -> CGFloat {
        fillsLastRow && index == count - 1 && index % columns == 0 ? total : cellWidth(total)
    }

    private func cellWidth(_ width: CGFloat) -> CGFloat {
        max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    private func rowHeights(_ subviews: Subviews, total: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: columns).map { start in
            (start..<min(start + columns, subviews.count))
                .map { subviews[$0].sizeThatFits(ProposedViewSize(width: width(of: $0, count: subviews.count, total: total), height: nil)).height }
                .max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let rows = rowHeights(subviews, total: width)
        let height = rows.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = cellWidth(bounds.width)
        let rows = rowHeights(subviews, total: bounds.width)
        var y = bounds.minY
        for (r, rowHeight) in rows.enumerated() {
            for c in 0..<columns {
                let index = r * columns + c
                guard index < subviews.count else { break }
                let x = bounds.minX + CGFloat(c) * (w + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: width(of: index, count: subviews.count, total: bounds.width),
                                                                 height: rowHeight))
            }
            y += rowHeight + spacing
        }
    }
}

/// 「全部设置」抽屉展开后的一组一张卡:粗体卡头 + 那一组的行视图(跟工具栏同名浮层是同一份),组内 `SettingsRowGroup` 画成
/// 圆角分组框。自绘的卡头不会自动挂搜索高亮(只有 SettingsRow / SettingsCardHeader 会),这里手挂。
struct SettingsGroupCard<Content: View>: View {
    let title: String
    /// 组名后面标「Beta」(`SettingsBetaBadge`)。
    var beta = false
    /// 组名那一行右边的控件:管着整组的按钮。
    var accessory: AnyView?
    @ViewBuilder let content: () -> Content

    var body: some View {
        SettingsCard(cornerRadius: 18) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if beta { SettingsBetaBadge() }
                if let accessory {
                    Spacer(minLength: 8)
                    accessory
                }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .settingsSearchHighlight(title: title)
            content()
                .padding(.bottom, 10)
                .environment(\.settingsBoxedGroups, true)
        }
    }
}

/// 名字后面的灰底小标(「Beta」「自定义」「本机 / 联网」)。
struct SettingsTagBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
            .fixedSize()
    }
}

/// 标题后面的「Beta」小标:还在打磨、表现可能会变的功能,在它的入口(设置行、分组名、编辑台按钮、浮层标题)上标一下。
struct SettingsBetaBadge: View {
    var body: some View { SettingsTagBadge(text: L10n.t("Beta")) }
}

/// 「Pro」小标:Last.fm 账号卡上标这把 API Key 的所有者已开通 Last.fm Pro。样子同「Beta」小标,换成强调色;「Pro」是品牌名,各语言不译。
struct SettingsProBadge: View {
    var body: some View {
        Text(verbatim: "Pro")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .fixedSize()
    }
}

/// 几组 `SettingsRowGroup` 摞在一起:浮层里组与组之间留 10pt,卡片里紧贴(组名那行小标题自己隔开)。
///
/// 编辑台浮层(外壳发了 `settingsPopoverColumnBudget`)里一列放不下时,按顺序把各组切成几列(`SettingsPopoverColumnsLayout`);
/// 一组整块进一列,不拆。要能分列,各组就得是这里的直接子视图,套一层 `VStack` 就只剩一块。
struct SettingsRowGroupStack<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsInPopover) private var inPopover
    @Environment(\.settingsBoxedGroups) private var boxedGroups
    @Environment(\.settingsPopoverColumnBudget) private var budget

    var body: some View {
        let spacing: CGFloat = inPopover || boxedGroups ? 10 : 0
        if let budget {
            SettingsPopoverColumns(budget: budget, spacing: spacing, content: content)
        } else {
            VStack(spacing: spacing) { content() }
        }
    }
}

/// `SettingsRowGroupStack` 在编辑台浮层里的样子:分列布局,排出来的总宽经 `SettingsPopoverContentWidthKey` 报给外壳撑开浮层。
private struct SettingsPopoverColumns<Content: View>: View {
    let budget: SettingsPopoverColumnBudget
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var laidOutWidth: CGFloat = 0

    var body: some View {
        SettingsPopoverColumnsLayout(columnWidth: budget.columnWidth, maxHeight: budget.maxHeight,
                                     maxColumns: budget.maxColumns, spacing: spacing) { content() }
            .environment(\.settingsPopoverColumnBudget, nil)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { if abs(laidOutWidth - $0) >= 0.5 { laidOutWidth = $0 } }
            .preference(key: SettingsPopoverContentWidthKey.self, value: laidOutWidth)
    }
}

/// 按顺序把各组切成几列(怎么切见 Core `PopoverColumnPlan`)。列宽恒为 `columnWidth`,不看外面给的宽:外壳按排出来的宽
/// 撑开浮层,跟着给的宽变就会来回跳。列与列之间不另留缝,各组自带左右 10pt 内边距。
struct SettingsPopoverColumnsLayout: Layout {
    var columnWidth: CGFloat
    var maxHeight: CGFloat
    var maxColumns: Int
    var spacing: CGFloat

    private func heights(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
    }

    private func plan(_ heights: [CGFloat]) -> PopoverColumnPlan {
        PopoverColumnPlan.make(heights: heights, spacing: spacing, maxHeight: maxHeight, maxColumns: maxColumns)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let plan = plan(heights(subviews))
        return CGSize(width: columnWidth * CGFloat(plan.columns.count), height: plan.tallest)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let hs = heights(subviews)
        for (column, range) in plan(hs).columns.enumerated() {
            var y = bounds.minY
            for index in range {
                subviews[index].place(at: CGPoint(x: bounds.minX + columnWidth * (CGFloat(column) + 0.5), y: y), anchor: .top,
                                      proposal: ProposedViewSize(width: columnWidth, height: hs[index]))
                y += hs[index] + spacing
            }
        }
    }
}

/// 分列后内容的实际总宽,外壳取它和设计宽度里大的那个。
struct SettingsPopoverContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - 卡片标题行

// 卡片顶上那一行标题(「配色」「文字」「菜单栏歌词」这类)。
//
// 它跟卡片里的设置行**必须**长得不一样:同样的字号/图标列/行高会让标题跟它下面的
// 设置行在视觉上完全平级,读者只能靠一条分隔线去猜谁是谁的标题。
//
// 做法是把它往"分组标签"的方向拉开(macOS 系统设置里的分组标题也是这个路子):字号压到 12、
// 字重加到 semibold、颜色降为次要色、字距拉开一点,行本身也更紧凑。
//
// **刻意不给图标**:图标列是设置行的视觉锚点,标题一旦也占那一列,两者就又对齐成平级了。
// 让标题从卡片左边缘直接起排、不参与那一列,层级一眼就分得开 —— 四个候选样式离线渲染
// 对比过(带小图标的那版图标跟下面的图标列对不齐,反而显得半吊子)。
struct SettingsCardHeader<Trailing: View>: View {
    let title: String
    // 卡标题下面那一句适用范围说明。 **零调用点**:唯一用过它的是那张「自动隐藏」
    // 卡(副标题写「只对悬浮歌词生效」/「只对灵动岛生效」),那张卡整个撤掉了、两行并进各形态的
    // 「行为」入口(见 UI/AutoHideSettingsRows.swift),作用范围由所在的分段/浮层本身交代,不再需要
    // 一句副标题。参数**保留**:它是设计系统组件的通用能力(不像 `OverlayBehaviorItem.subtitle`
    // 那次是业务枚举上一个恒为 nil 的属性,那个连宿主分支一起清了),下一张需要作用范围说明的卡
    // 直接传就是。
    var subtitle: String?
    var help: String?
    // 标题行右侧的附加操作(「歌词来源」卡的「全部测试」按钮补的)——跟
    // SettingsRow.trailing 同一个道理,不给的调用点走下面的 EmptyView 扩展,行为不变。
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.5)
                if let help { HelpButton(text: help) }
                Spacer(minLength: 0)
                trailing()
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    // 比标题再淡一档 —— 标题本身已经是次要色,两行同色会糊成一团。
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, 7)
        // 目录里以「卡」为单位登记的条目(歌词来源 / 播放器 / 风格…)命中时亮的是卡头。
        .settingsSearchHighlight(title: title)
        .settingsControlName(title)
    }
}

extension SettingsCardHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, help: String? = nil) {
        self.init(title: title, subtitle: subtitle, help: help) { EmptyView() }
    }
}

// MARK: - 收起一组行

/// 卡片里收起一组行的那一行:整行可点,展开后的行由调用方接在它下面。
struct SettingsDisclosureRow: View {
    let icon: String
    var iconTint: Color?
    let title: String
    let subtitle: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.settingsCardReveal) { isExpanded.toggle() }
        } label: {
            HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
                SymbolImage(name: icon, size: 13)
                    .foregroundStyle(iconTint ?? Color.secondary)
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .accessibilityValue(isExpanded ? L10n.t("已展开") : L10n.t("已折叠"))
    }
}

// MARK: - 主行

// 「前导图标 + 标题(+副标题) + 尾部控件」。
//
// 尾部控件跟标题**顶部对齐**而不是整行垂直居中:有副标题时,控件若居中会掉到两行文字
// 中间,跟标题错位(参考图里开关是跟标题那一行齐平的)。没有副标题时两种对齐等价。
struct SettingsRow<Trailing: View>: View {
    var icon: String?
    // 图标默认是次要灰(它只是行首的视觉锚点,不该抢标题的注意力)。只有真正在用图标本身
    // 表达状态的地方才传色:"权限已授权/已拒绝"、"后台服务运行中/未运行"这类绿勾红叉,
    // 以及歌词来源前面那个代表来源的彩色圆点。
    var iconTint: Color?
    // 用真实 App 图标代替 SF Symbol(设置页"已信任的其它播放器"列表用得到:
    // "Arc"这类第三方 App 显示它自己的图标,比一个通用的"checkmark.seal"更认得出是谁)。
    // 跟 `icon` 二选一,给了它就不再画 `icon`——顺序上优先判它,原有全部调用点都不传这个
    // 参数,行为不变。
    var iconImage: NSImage?
    let title: String
    var subtitle: String?
    // 说明文字里需要放"?"气泡这类交互元素时用它替代纯文本 subtitle。两者只用其一。
    var help: String?
    /// 副标题的颜色,默认次要灰。只在副标题本身是一条需要留意的状态时传(如备份已经很久没更新)。
    var subtitleTint: Color?
    /// 副标题下面再放的一块(进度条这类),跟副标题同一列、左对齐。
    var footer: AnyView?
    /// 标题后面标「Beta」(`SettingsBetaBadge`)。
    var beta = false
    /// 尾部控件跟标题排一行放不下(标题单行宽 + 控件宽超出行宽)时,把控件挪到标题和副标题下面、跟文字左对齐。
    /// 给定宽、压不扁的宽控件用(四档分段这类):并排硬挤会把左边的标题和副标题压成一两个字一行。
    var trailingWrapsBelow = false
    /// 配 `trailingWrapsBelow`:副标题单行宽也要跟控件排得下才并排,不然整块挪到下面。尾部是好几颗按钮、副标题是一整句时用:
    /// 只比标题宽的话,副标题被挤到折行、末行只剩一两个词。
    var subtitleKeepsLine = false
    /// 标题先排满一行,尾部控件拿剩下的宽。配会截断的尾部用(`SettingsGlassMenuPicker(truncatesTitle: true)`):
    /// 选项多长运行时才知道(屏幕名)时,标题不被压扁的下拉挤成一字一行。只给没有副标题的行用,副标题会跟标题一起先占宽。
    var titleKeepsLine = false
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Group {
            if trailingWrapsBelow {
                // 判据靠并排那一档里副标题、footer 的理想宽度是 0(只拿标题单行宽去比),别去掉那个 idealWidth。
                ViewThatFits(in: .horizontal) {
                    inlineRow(measuringTitleOnly: !subtitleKeepsLine)
                    stackedRow
                }
            } else {
                inlineRow(measuringTitleOnly: false)
            }
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .modifier(SettingsRowVerticalPadding())
        // 设置搜索命中时高亮 + 滚进视野(Settings/SettingsSearch.swift)。只读 Environment,
        // 设置窗口之外用到这个组件的地方拿到的是空集,这一句等于没有。
        .settingsSearchHighlight(title: title)
        .settingsControlName(title)
    }

    private func inlineRow(measuringTitleOnly: Bool) -> some View {
        // 图标、标题那一行、尾部控件三者的**中线**对齐(见 settingsRowTitleLine)。按顶端对齐的话,
        // 比一行字高的控件(分段选择器、开关、下拉框)会让标题看起来整体偏上。
        HStack(alignment: .settingsRowTitleLine, spacing: SettingsRowMetrics.iconTextSpacing) {
            iconColumn

            VStack(alignment: .leading, spacing: 2) {
                titleLine
                if measuringTitleOnly {
                    subtitleAndFooter
                        .frame(minWidth: 0, idealWidth: 0, alignment: .leading)
                } else {
                    subtitleAndFooter
                }
            }
            .layoutPriority(titleKeepsLine ? 2 : 0)

            Spacer(minLength: 12)

            styledTrailing
                // 高过 SettingsRowMetrics.trailingAlignBand 的尾部(多行内容)只拿顶上那一截的中线去对,
                // 不然标题会被拉到整块内容的正中间。
                .alignmentGuide(.settingsRowTitleLine) { d in
                    min(d.height, SettingsRowMetrics.trailingAlignBand) / 2
                }
                // 排在标题后、Spacer 前分宽:同在一档时 HStack 把剩下的宽对半分给它和 Spacer,下拉会白白截掉一半。
                .layoutPriority(titleKeepsLine ? 1 : 0)
        }
    }

    private var iconColumn: some View {
        // 即使这一行没有图标也占住同宽的位置——同一张卡里有的行有图标、有的没有时,
        // 标题必须仍然对齐在同一条竖线上。
        Group {
            if let iconImage {
                Image(nsImage: iconImage)
                    .resizable()
                    .frame(width: SettingsRowMetrics.iconWidth, height: SettingsRowMetrics.iconWidth)
            } else if let icon {
                // 系统符号名、自画图标的名字(`SurfaceGlyph`)都收。
                SymbolImage(name: icon, size: 13)
                    .foregroundStyle(iconTint ?? Color.secondary)
                    // 锁定成拉丁语区:SF Symbols 里 textformat / textformat.alt /
                    // textformat.size 这类"字母造型"的符号带 CJK 本地化变体,中文界面下
                    // 会被渲染成汉字「格式」——实机截图里"显示读音"那一行
                    // 的图标位就是一个「格式」二字,夹在一列线条图标中间像是漏了个标签。
                    // 图标列要的是图形而不是本地化文字,这里显式钉住拉丁变体(其余不带
                    // 变体的符号不受任何影响)。
                    .environment(\.locale, Locale(identifier: "en"))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
    }

    /// 放不下并排时:控件排在副标题下面,跟文字同一条左边线。
    private var stackedRow: some View {
        HStack(alignment: .settingsRowTitleLine, spacing: SettingsRowMetrics.iconTextSpacing) {
            iconColumn
            VStack(alignment: .leading, spacing: 2) {
                titleLine
                subtitleAndFooter
                styledTrailing
                    .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
    }

    private var titleLine: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13))
                .settingsTitleFit(title)
            if beta { SettingsBetaBadge() }
            if let help { HelpButton(text: help) }
        }
        // 对齐基准取标题这一行,不取整块文字:有副标题时控件对着标题,副标题往下排。
        .alignmentGuide(.settingsRowTitleLine) { d in d[VerticalAlignment.center] }
    }

    @ViewBuilder private var subtitleAndFooter: some View {
        if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(subtitleTint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
        if let footer { footer }
    }

    /// 标题行对齐由并排那一档自己挂:叠排时 VStack 里只许标题那一行给出 settingsRowTitleLine。
    private var styledTrailing: some View {
        trailing()
            // 控件本身自带的标签一律不显示——标题已经在左边了,再显示一遍就是同一句
            // 话并排两次(原生 Form 里 Toggle/Picker 的标签就是这么来的)。
            .labelsHidden()
            // 必须显式指定 .switch:macOS 上 Toggle 的默认样式是**复选框**,只有放在
            // Form/List 里才会自动变成右侧那个开关。这套卡片是自己用 ScrollView+VStack
            // 搭的、不在 Form 里,不写这一句所有开关都会画成 ☑ 复选框(
            // 实机截图就是这个样子),跟参考设计差得很远。
            .toggleStyle(.switch)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
    }
}

extension VerticalAlignment {
    private enum SettingsRowTitleLine: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    /// SettingsRow 里图标、标题那一行、尾部控件共用的对齐线(各自的中线)。
    static let settingsRowTitleLine = VerticalAlignment(SettingsRowTitleLine.self)
}

// 没有尾部控件的纯说明/纯标题行。
extension SettingsRow where Trailing == EmptyView {
    init(icon: String? = nil, iconTint: Color? = nil, iconImage: NSImage? = nil, title: String, subtitle: String? = nil, help: String? = nil) {
        self.init(icon: icon, iconTint: iconTint, iconImage: iconImage, title: title, subtitle: subtitle, help: help) { EmptyView() }
    }
}

// MARK: - 整行可点的入口行

/// 整行可点的一行(关于页「更新与帮助」、软件更新页「本版更新内容」):行尾「›」= 在设置里翻页,「↗」= 在设置外打开,
/// 悬停时整行淡灰。
///
/// 整行用 `onTapGesture` 而不是包一个 Button:`accessory` 里还可能有自己的按钮(反馈问题那颗邮件图标),
/// 按钮套按钮时里面那颗点不到;子视图的手势优先,点邮件图标不会连带触发整行。
struct SettingsLinkRow<Accessory: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let opensExternally: Bool
    let action: () -> Void
    @ViewBuilder var accessory: () -> Accessory
    @State private var hovering = false

    var body: some View {
        SettingsRow(icon: icon, title: title, subtitle: subtitle) {
            HStack(spacing: 10) {
                accessory()
                Image(systemName: opensExternally ? "arrow.up.right" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.05 : 0))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .keyboardPressable(action: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

extension SettingsLinkRow where Accessory == EmptyView {
    init(icon: String, title: String, subtitle: String, opensExternally: Bool, action: @escaping () -> Void) {
        self.init(icon: icon, title: title, subtitle: subtitle, opensExternally: opensExternally,
                  action: action, accessory: { EmptyView() })
    }
}

// MARK: - 卡片里的说明块

/// 挂在某一行下面的一小段说明(+可选的操作按钮)。用在"正在等待系统授权弹窗""启用失败,
/// 导出诊断信息看原因"这类**临时出现**的引导上——它们不是常驻的设置项副标题,而是某个
/// 操作之后才冒出来的一段提示,所以单独一个组件、缩进到跟标题文字同一条竖线。
struct SettingsNote<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        SettingsRawRow(insetToText: true) {
            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            // 按自己的理想高度排、不让外层压:设置页摆内容时给的是有限高度(`SettingsPageColumnLayout`),
            // 外层 VStack 会压可伸缩的子视图,文字 + 按钮这种两段以上的说明里文字被压成一行截尾。见 14 章决策 204
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 从属行

// 从属于上一行的选项,右对齐。可选地在控件左边带一个短标签("宽度""风格"这种)。
//
// 左侧不放图标、不占图标列:参考图里从属行整块贴着卡片右侧,靠"右对齐 + 上方一条分隔线"
// 表达归属,不再重复一遍图标。
struct SettingsSubRow<Trailing: View>: View {
    var title: String?
    // 子行也能带一句说明。像"标注的语言"那样光有几个选项名、不说各自会标成什么的行,
    // 就是需要这个。
    var subtitle: String?
    // 滑杆这类需要横向铺开的控件给一个宽度,纯下拉菜单不需要。
    var trailingWidth: CGFloat?
    /// 标题右边那个「?」气泡(点了/悬停展开一段说明)。跟 SettingsCardHeader 用同一个
    /// HelpButton —— 需要写一段话而不是一句副标题时用它:副标题是常显的,长文案会把整张卡
    /// 撑成一堵墙(「宽度模式」那一行就是这么从副标题改过来的)。
    var help: String?
    @ViewBuilder let trailing: () -> Trailing

    // **不用竖线表达从属关系**:分行画的话,行与行之间夹着 `CardDivider()`,连不成
    // 一条连续线,只是一截截断开的短竖条,子行越多越明显。
    //
    // 只靠缩进表达层级:标题落在**主行标题那一列**,主行那一列左边是图标、子行是空的 ——
    // 这个空位本身就是层级信号,macOS 系统设置里的子项正是这么排的。标题左对齐,跟主行
    // "标题在左、控件在右"同一套结构,眼睛才好顺着同一条左边界往下扫。
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let title, !title.isEmpty {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 13))
                            .settingsTitleFit(title)
                        if let help { HelpButton(text: help) }
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            trailing()
                // 跟主行一样统一藏掉控件自带的标签(标题已经在左边了)。所以放在这里的
                // 控件**不能**指望 Toggle/Picker 自己的 label 显示文字 —— 需要文字就自己
                // 摆一个 Text,见 SettingsView 里 romanizationToggle 那段注释。
                //
                // 另一条、跟 labelsHidden 无关但同样会把文字弄没的坑:**这一行是单行结构,
                // 左边的标题/说明和这里的控件分同一份宽度**。控件那一侧总宽超出剩余空间时,
                // SwiftUI 会把亏空按弹性摊给双方,而摊到控件这一侧之后,写死宽度的部件
                // (`.frame(width:)` 的输入框、滑杆)一分不让,整份亏空全压在**按钮**上 ——
                // 按钮被压成没有文字的空圆角矩形,看着就像"这个按钮坏了"(
                // 「我的配色主题」的内联命名行在 380pt 宽的配色浮层里真踩过,当时误判成
                // labelsHidden 吃掉了 Button 标题,离屏渲染逐个变量排除才定到挤压上)。
                // 给按钮加 `.fixedSize()` 只是把亏空转嫁给左边那句说明(它会被压成一列单字)。
                // 所以:尾部插槽只适合放**一个**控件或几个窄控件;又要一段说明、又要输入框
                // 加两颗按钮的场合,别用这一行,自己搭一个"说明一行、控件另起一行"的容器。
                .labelsHidden()
                .toggleStyle(.switch)
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
                .frame(maxWidth: trailingWidth)
        }
        // 直接取主行文字左起点 —— 标题落在主行标题那一列。
        // 删竖线时从 `textLeadingInset - 12` 改成 `textLeadingInset`:那 12
        // 是"竖线 2pt + 它后面 10pt 间距"的补偿值,竖线没了就得还回来,否则整列子行标题
        // 会**左移 12pt**、跟主行标题错开一档。删装饰件顺手把补偿值一起删,是这类改动最
        // 常见的回归。
        .padding(.leading, SettingsRowMetrics.textLeadingInset)
        .padding(.trailing, SettingsRowMetrics.horizontalPadding)
        .modifier(SettingsRowVerticalPadding())
        .settingsSearchHighlight(title: title)
        .settingsControlName(title)
    }
}

// MARK: - 卡片内的整行按钮 / 自定义内容

// 需要整行自己排版(一排按钮、来源排序列表、权限状态块这类)的场合,用它拿到跟
// SettingsRow 一致的内边距,不必每处重复写 padding 数值。
struct SettingsRawRow<Content: View>: View {
    /// 内容左沿落在 `textLeadingInset`,跟上下行的标题对齐;不给图标也一样。说明文字、输入框、单颗按钮带它;
    /// 格子、示例面板这类自带底色、按整张卡宽排的内容不带,左沿跟卡片标题对齐(长语言里格子才不被挤得截尾)。
    var insetToText = false
    /// 只在 `insetToText` 时画,放在图标列里。一张卡里别的行都有图标时给上,免得这一行像漏画了图标。
    var icon: String?
    /// 第一行里有输入框、按钮、分段这类比文字高的控件时给 true:图标对着第一行居中,不然顶端对齐会比文字高出几个点。
    /// 内容不止一行时,第一行要挂 `settingsIconLine()`(只有一行的不用,默认就是整块的中线)。
    var centersIconOnFirstLine = false
    @ViewBuilder let content: () -> Content

    /// 有图标时图标列 + 间距补足 `textLeadingInset`;没有图标时由内边距直接补足。别靠一个包着条件视图的
    /// Group 加 `.frame(width:)` 占图标列:没有图标时 Group 里没有子视图,frame 落不到任何东西上,图标列不占位,
    /// 内容会顶到行首。见 14 章决策 203。
    static func leadingPadding(insetToText: Bool, hasIcon: Bool) -> CGFloat {
        insetToText && !hasIcon ? SettingsRowMetrics.textLeadingInset : SettingsRowMetrics.horizontalPadding
    }

    var body: some View {
        HStack(alignment: centersIconOnFirstLine ? .settingsIconLine : .top, spacing: SettingsRowMetrics.iconTextSpacing) {
            if insetToText, let icon {
                SymbolImage(name: icon, size: 13)
                    .foregroundStyle(.secondary)
                    // 锁拉丁语区,理由同 SettingsRow 里那处注释(SF Symbols 的部分
                    // 符号有 CJK 变体,中文界面下会被渲染成汉字)。
                    .environment(\.locale, Locale(identifier: "en"))
                    .accessibilityHidden(true)
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                    .padding(.top, centersIconOnFirstLine ? 0 : 1)
            }
            content()
        }
        .padding(.leading, Self.leadingPadding(insetToText: insetToText, hasIcon: icon != nil))
        .padding(.trailing, SettingsRowMetrics.horizontalPadding)
        .modifier(SettingsRowVerticalPadding())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum SettingsIconLineAlignment: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
}

private extension VerticalAlignment {
    /// `SettingsRawRow` 的图标对着内容里哪条线,见 `centersIconOnFirstLine`。
    static let settingsIconLine = VerticalAlignment(SettingsIconLineAlignment.self)
}

extension View {
    /// `SettingsRawRow(centersIconOnFirstLine: true)` 里内容不止一行时,挂在第一行上:图标对着它居中。
    func settingsIconLine() -> some View {
        alignmentGuide(.settingsIconLine) { $0[VerticalAlignment.center] }
    }
}

// MARK: - 浮层外壳

/// 编辑台工具栏那几个浮层共用的外壳:一行粗体标题 + 内容,整体套 ScrollView 并限死宽高。标题下不画分隔线;
/// 内容里的行按 `settingsInPopover` 收紧纵向边距,`SettingsRowGroup` 画成圆角分组框。外壳本身不给内容加左右边距:
/// 好几个浮层的宽度是按内容量出来的(见 `width`),加了就会挤。
///
/// 高度必须有上限。设置窗口本身只有 552pt 高,浮层比窗口还高的话 macOS 会把它整体
/// 顶到屏幕上去、或者直接裁掉底部 —— 而「我的配色主题」的行数是**用户数据的函数**
/// (存几个主题就多几行),没有上限就是"存够十几个主题之后浮层底部够不着"。
/// ScrollView 在收到"高度不限"的提议时按内容自身高度返回,所以内容少的时候浮层仍然
/// 贴着内容、不会恒定撑满 460。
///
/// (从 OverlayStyleSettingsRows.swift 里那个 `private struct
///  OverlayStylePopoverShell` 提到这里并去掉 Overlay 前缀 —— 灵动岛那一段的编辑台
///  也有两个浮层,再复制一份外壳就意味着同一个窗口里两种浮层的宽度上限/高度上限/
///  标题排版会各自漂。这是设置页的通用外壳,不是悬浮歌词专属。)
struct SettingsPopoverShell<Content: View>: View {
    let title: String
    /// 标题右边那个「?」气泡。只有真的需要一段说明才给 —— 灵动岛「屏幕」浮层用它承接
    /// 改版前挂在设置行上的那句作用范围说明。
    var help: String?
    /// 标题后面标「Beta」(`SettingsBetaBadge`)。
    var beta = false
    /// 浮层宽度。默认 380 是「文字」「配色」两个浮层的既有值 —— 它们里面是滑杆和取色盘,
    /// 那点宽度是控件本身要的。
    ///
    /// **别把这个默认值当成"所有浮层的统一宽度"**。它只是那两个浮层量出来的数,不是设计
    /// 基线;每个调用点都该按自己内容的 `fittingSize` 取一个带余量的值,理由(带实测数字)
    /// 分别写在 `NotchStylePopover`、`NotchEarPopover`(都该更窄)上面。直接吃这个默认值会让内容自然宽只有 124pt(中文)/ 136pt(英文)
    /// 的浮层(如「左耳」「右耳」)被硬撑到 380,明显偏空。
    ///
    /// 按英文界面取值:英文行名最长,窄了会从单词中间折断或截尾(见 14 章决策 132)。
    var width: CGFloat = 380
    /// 高度上限,内容更高就在浮层里滚动。默认 `SettingsPopoverMetrics.defaultMaxHeight`;悬浮歌词编辑台
    /// 按舞台上方剩下的空间传更小的值,免得 NSPopover 放不下时翻到另一边盖住预览。
    var maxHeight: CGFloat = SettingsPopoverMetrics.defaultMaxHeight
    /// 内容里某一行的 `.id`:从 nil 变成这个值时把它滚到浮层中间(内容异步加载完才知道要滚到哪)。
    /// 那一行要是 `LazyVStack` 的直接子视图,藏在没画出来的子视图里面的 id 滚不过去。
    var scrollTarget: AnyHashable?
    @ViewBuilder let content: () -> Content

    /// 内容的真实(未裁剪)高度,由下面的 `GeometryReader` 实测上报。
    ///
    /// 只信这个测量值,不再信"ScrollView 收到高度不限的提议时按内容自身高度返回"
    /// 这条(旧注释里的假设)——那条只在浮层**首次弹出**时成立;弹出之后浮层内部再发生
    /// 结构性变化(比如「显示歌词」联动显隐「显示封面」那一行),ScrollView 不会把新的
    /// 内容高度重新报给 `NSHostingController`,于是 `NSPopover` 的尺寸焊死在弹出那一刻,
    /// 新增的行只能挤进原来那块地方、变成"多出一条滚动条"——对拍报的
    /// 「选完之后出滚动条，空间没变」。显式量出高度再喂给 `.frame(height:)`,每次内容
    /// 高度变化都会产生一个新的、确定的期望尺寸,`NSPopover` 才会跟着重新摆尺寸而不是
    /// 转去内部滚动。
    @State private var measuredHeight: CGFloat = 0

    /// 标题那一条的高度(实测),内容区的高度上限 = `maxHeight` 减去它。
    @State private var headerHeight: CGFloat = 0
    @Environment(\.settingsPopoverMaxHeight) private var hostMaxHeight
    @Environment(\.settingsPopoverMaxWidth) private var hostMaxWidth
    /// 内容分列后的总宽(`SettingsPopoverContentWidthKey`);没分列时是 0,浮层就是 `width`。
    @State private var contentWidth: CGFloat = 0
    /// 内容往上滚了多少(实测),判断上下还有没有没露出来的内容。
    @State private var scrollOffset: CGFloat = 0

    private static var scrollSpace: String { "SettingsPopoverShell.scroll" }
    private static var bottomID: String { "SettingsPopoverShell.bottom" }

    /// 内容比可用高度高、要滚才看得全。
    private var overflows: Bool { measuredHeight > contentMaxHeight + 1 }
    private var moreBelow: Bool { overflows && scrollOffset + contentMaxHeight < measuredHeight - 2 }
    private var moreAbove: Bool { overflows && scrollOffset > 2 }

    var body: some View {
        // 标题固定在顶上、不跟着滚:内容超高时滚的是下面的行,标题一直看得见。
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if beta { SettingsBetaBadge() }
                if let help { HelpButton(text: help) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { if abs(headerHeight - $0) >= 0.5 { headerHeight = $0 } }
            // 内容超高时要让人看得出能滚:滚动条常显、上下没露出来的那一侧渐隐、底部浮一颗「更多」(点了滚到底)。
            // 不给提示的话,浮层底边正好切在两行之间时看起来就像内容到此为止。
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        content()
                            .environment(\.settingsPopoverColumnBudget, columnBudget)
                            .padding(.bottom, 8)
                        // 「到底」的标记放在底部留白之后:放在留白之前,滚到它还差 8pt,`moreBelow` 一直为真。
                        Color.clear.frame(height: 0).id(Self.bottomID)
                    }
                    .environment(\.settingsInPopover, true)
                    // 浮层继承挂它那个视图的环境,别让里面的控件都叫外面那一行的名字。
                    .environment(\.settingsControlName, nil)
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .preference(key: PopoverContentHeightKey.self, value: proxy.size.height)
                                .preference(key: PopoverScrollOffsetKey.self,
                                            value: -proxy.frame(in: .named(Self.scrollSpace)).minY)
                        }
                    )
                }
                .coordinateSpace(name: Self.scrollSpace)
                .scrollIndicators(overflows ? .visible : .automatic)
                .mask { scrollFadeMask }
                .overlay(alignment: .bottom) {
                    if moreBelow {
                        moreButton { withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo(Self.bottomID, anchor: .bottom) } }
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: moreBelow)
                .onPreferenceChange(PopoverScrollOffsetKey.self) { if let offset = $0 { scrollOffset = offset } }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    // 等这一帧把新内容排完、浮层按新高度摆好再滚,同一帧里滚的位置会按旧高度算。
                    DispatchQueue.main.async { reader.scrollTo(target, anchor: .center) }
                }
            }
            .modifier(PopoverScrollEdgeEffectHidden())
            // measuredHeight 还没测出来之前(刚弹出的第一帧)只按上限约束,让 ScrollView 按内容自身高度走;
            // 测出来之后就交给实测值 —— 封顶是「我的配色主题」这类随用户数据变长的内容仍然需要的滚动上限,
            // 没超过时就是"多大内容给多大空间",不出现滚动条。
            .frame(height: measuredHeight > 0 ? min(measuredHeight, contentMaxHeight) : nil)
            .frame(maxHeight: contentMaxHeight)
            .onPreferenceChange(PopoverContentHeightKey.self) { measuredHeight = $0 }
        }
        .onPreferenceChange(SettingsPopoverContentWidthKey.self) { contentWidth = $0 }
        .frame(width: max(width, contentWidth))
    }

    /// 宿主给了最大宽才分列。标题还没量出来的第一帧按估的标题高算,免得先按单列弹出、下一帧再变宽。
    private var columnBudget: SettingsPopoverColumnBudget? {
        guard let hostMaxWidth else { return nil }
        let header = headerHeight > 0 ? headerHeight : SettingsPopoverMetrics.estimatedHeaderHeight
        let available = max(0, min(maxHeight, hostMaxHeight ?? maxHeight) - header) - 8
        return SettingsPopoverColumnBudget(columnWidth: width, maxHeight: available, maxWidth: hostMaxWidth)
    }

    private var contentMaxHeight: CGFloat { max(0, min(maxHeight, hostMaxHeight ?? maxHeight) - headerHeight) }

    /// 上下还有内容的那一侧渐隐(上 14pt、下 36pt),最后露出来的那一行明显是被截断的,不像内容到此为止。
    private var scrollFadeMask: some View {
        ScrollerSafeMask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: moreAbove ? 14 : 0)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: moreBelow ? 36 : 0)
            }
        }
    }

    /// 底部正中那颗「更多 ⌄」:提示下面还有,点了滚到底;滚到底就不画了。
    private func moreButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(L10n.t("更多"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Capsule())
        }
        // 底挂在按钮外面:悬停淡底画在标签后面,材质底要在它下面,不然把淡底盖住。
        .buttonStyle(SettingsGlassHoverButtonStyle())
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .padding(.bottom, 6)
    }
}

/// 浮层内容超高可以滚动时,macOS 26 会在滚动区顶边画滚动边缘效果;滚动区紧贴在标题下面,那条效果只会把标题和第一组隔开,不要它。
private struct PopoverScrollEdgeEffectHidden: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

enum SettingsPopoverMetrics {
    static let defaultMaxHeight: CGFloat = 460
    /// 标题那一条(上 12 + 13pt 粗体一行 + 下 6)的估值,只在实测出来之前用。
    static let estimatedHeaderHeight: CGFloat = 34
}

/// `SettingsPopoverShell` 里内容往上滚了多少(内容顶边在滚动区坐标里的 -minY)。默认值必须是 nil:没设这个 key 的子视图
/// 也会参与归约,默认值若是 0,就会把真实的偏移量盖掉。
private struct PopoverScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

/// `SettingsPopoverShell` 专用的内容高度上报 key。
///
/// 不复用 `LyricsOverlayView.swift` 里那份同名 private key——两边各自的调用方只有一个
/// 写入点,`max` 归约对两边都成立,没有共享它的必要,私有更不容易被无关处误用。
private struct PopoverContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 一组布尔开关归约成编辑台工具栏按钮上那句摘要:全开「全部开启」、全关「全部关闭」,部分开着只报**开了几项**
/// (「3 项开启」/「3 On」)。只有一项时报「已开启」/「未开启」:「全部开启」读着像有好几项。
///
/// 只报数量、不列标题:胶囊上留给摘要的宽度只有五六十 pt,列标题必然被截成半截,摘要必须读得完。开着的是哪几项放进
/// 悬停说明(`detail`),点开浮层看全。
///
/// 所有编辑台(悬浮歌词、灵动岛、菜单栏、歌词窗口、触控栏)的开关类摘要都走这一份:同一句摘要在两处漂开(一处报数量、
/// 另一处列标题)漏改不报错,只表现成"两个入口说法不一样"。调用点各自决定"要算哪些开关"。
///
/// 元组数组**不能**用 key path 简写(`filter(\.isOn)` 编译不过),只能写成闭包。
enum SettingsToggleSummary {
    @MainActor
    static func text(_ entries: [(title: String, isOn: Bool)]) -> String {
        let onCount = entries.filter { $0.isOn }.count
        if entries.count == 1 { return onCount == 1 ? L10n.t("已开启") : L10n.t("未开启") }
        if onCount == entries.count { return L10n.t("全部开启") }
        if onCount == 0 { return L10n.t("全部关闭") }
        return String(format: L10n.t("%@ 项开启"), "\(onCount)")
    }

    /// 悬停说明:部分开着时列出开着的那几项,全开 / 全关时同 `text`。列表拼接走 `L10n.list`(按界面语言用
    /// `ListFormatter`,中文「、」、英文 ", " / "and"),别手写分隔符,也别用 `ListFormatter.localizedString(byJoining:)`
    /// (它按系统语言拼)。
    @MainActor
    static func detail(_ entries: [(title: String, isOn: Bool)]) -> String {
        let onTitles = entries.filter { $0.isOn }.map { $0.title }
        guard !onTitles.isEmpty, onTitles.count < entries.count else { return text(entries) }
        return L10n.list(onTitles)
    }
}

// MARK: - 比例条

/// 一条按数值分段的横向比例条(「歌词 → 管理」的歌词库统计首用)——把「总数由
/// 几个桶组成、各占多少」画成一根 6pt 高的分段条,读法同系统设置「通用 → 储存空间」那条。
///
/// 为什么不直接用一排数字:总数跟分桶是整体/部分关系,排成六个平级格子看不出比例;条上一眼
/// 就是「逐字占了九成」,数字留给图例去说精确值。
///
/// 两条几何规则,都是为了**真实数据**里那种极端分布(3,669 首里 9 首纯文本 = 0.25%):
///   - 值为 0 的段不画(不占缝隙);
///   - 非零段至少 `minSegmentWidth` 宽,不然 0.25% 在 540pt 里只有 1.3pt,视觉上等于没有。抬到
///     最小宽度多占的那点宽度从**最宽的一段**里扣回,总宽恒等于可用宽度,不会溢出也不会留尾巴。
///
/// 颜色由调用方给。这里不定"一桶一色"的规矩,但调用方该记着这一页的既定取舍:同一色相分明度
/// 承担大部分段、中性灰给"既不是好也不是坏"的桶、真正需要注意的那一桶才给一个异色 ——
/// 五个桶五种颜色就是「一片彩灯」(用户对统计数字染色否掉过的理由)。
///
/// 无障碍:条本身对 VoiceOver 隐藏 —— 各段的数值由旁边的图例逐项朗读,条上再报一遍是重复。
struct SettingsProportionBar: View {
    struct Segment: Identifiable {
        let id: String
        let value: Int
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 6
    var gap: CGFloat = 1.5
    var minSegmentWidth: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            let visible = segments.filter { $0.value > 0 }
            // 几何在 Core 的 ProportionBar.widths(selftest 钉着:总宽恒等于可用宽度、非零段不小于下限)。
            let widths = ProportionBar.widths(
                values: visible.map(\.value), available: proxy.size.width,
                gap: gap, minWidth: minSegmentWidth)
            HStack(spacing: gap) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: widths[index])
                }
            }
        }
        // GeometryReader 会把父级给的高度全占掉,必须在这里钉死高度,不然它撑满整张卡。
        .frame(height: height)
        // 轨道底色:全部为 0 时条不至于凭空消失成一段空白;有数据时被段完全盖住。
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

// MARK: - 流式换行的一排小部件

/// 一行放不下就换到下一行的横向排布(播放器候选芯片、歌词库统计的桶图例用)。
///
/// 用 `Layout` 而不是 `HStack` + `.fixedSize()`:这两处的项数和每项的宽度都由**数据和语言**
/// 决定(信任列表里几个播放器、英文标签比中文长近一倍),写死一行会在窄窗口下把末尾几项裁掉,
/// 或者把同一行里别的东西挤没。
///
/// 行内一律**从左边起排**,即便整块被外层贴到了右缘 —— 右对齐会让换行后零星几项顶到最右边
/// 单独悬空、跟上一行对不上,看着像漏了一截。
///
/// 装箱几何在 `LyrimuseCore.ChipFlowGeometry`(selftest 钉着:单项宽过 limit 仍独占一行、
/// 不丢不压缩;`limit` ≤ 0 的首帧按"不限"处理)。行间距与项间距同为 `spacing`。
/// 每项先按理想宽度量;比整行还宽的那项再按整行宽度问一次(`ChipFlowGeometry.narrowedWidth`),能收窄的
/// (`ViewThatFits`、可折行的文字)就收窄,`.fixedSize()` 的照旧报原宽。
struct SettingsFlowRow: Layout {
    var spacing: CGFloat
    /// 一行里矮的那几项竖向贴顶(默认)还是居中。
    var centersRowItems = false
    /// 向外报第一项的首行文字基线,左边的标签按基线对齐时跟第一行平齐;不报时标签会对到容器下面的文字上。
    var reportsFirstBaseline = false

    private func measure(_ subviews: Subviews, available: CGFloat?) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let width = ChipFlowGeometry.narrowedWidth(ideal: ideal.width, available: available) else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measure(subviews, available: proposal.width)
        // 提议宽度 0 是父布局在问「最窄能到多少」:按每行一枚算(报最宽那枚的宽度)。交给 rows 的话 ≤0 会被
        // 当成「不限宽」(那是给 placeSubviews 首帧没量到宽度用的),报成全部排一行的宽度,等于声明自己
        // 一点都压不窄,HStack 只好去挤旁边的标题。
        let limit: CGFloat = proposal.width.map { $0 > 0 ? $0 : 1 } ?? .greatestFiniteMagnitude
        let rows = ChipFlowGeometry.rows(widths: sizes.map(\.width), spacing: spacing, limit: limit)
        return ChipFlowGeometry.size(rows: rows, rowHeight: sizes.map(\.height).max() ?? 0, spacing: spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(subviews, available: bounds.width)
        let rowHeight = sizes.map(\.height).max() ?? 0
        var y = bounds.minY
        for row in ChipFlowGeometry.rows(widths: sizes.map(\.width), spacing: spacing, limit: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let dy = centersRowItems ? (rowHeight - sizes[index].height) / 2 : 0
                subviews[index].place(at: CGPoint(x: x, y: y + dy), anchor: .topLeading,
                                      proposal: ProposedViewSize(sizes[index]))
                x += sizes[index].width + spacing
            }
            y += rowHeight + spacing
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        let sizes = measure(subviews, available: bounds.width)
        let rowHeight = sizes.map(\.height).max() ?? 0
        if guide == .settingsFirstRowCenter { return rowHeight / 2 }
        guard reportsFirstBaseline, guide == .firstTextBaseline, let first = subviews.first else { return nil }
        let dy = centersRowItems ? (rowHeight - sizes[0].height) / 2 : 0
        return dy + first.dimensions(in: ProposedViewSize(sizes[0]))[.firstTextBaseline]
    }
}

extension VerticalAlignment {
    private enum FirstRowCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height / 2 }
    }
    /// 第一行的中线:`SettingsFlowRow` 报第一行的,别的视图就是自己的中线。`SettingsTrailingAccessoryRow` 按它对齐两边。
    static let settingsFirstRowCenter = VerticalAlignment(FirstRowCenter.self)
}

/// 左边一块内容(通常是 `SettingsFlowRow`)、右上角一个按钮:内容在扣掉按钮和 `spacing` 后的宽度里放得下就并排,
/// 按钮贴右缘、跟内容第一行同一条中线;连最窄的排法都放不下时按钮单占第一行贴右,内容挪到下一行、用整行宽度排。正好两个子视图:内容在前、按钮在后。
struct SettingsTrailingAccessoryRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private struct Arrangement {
        let beside: Bool
        let content: CGSize
        let accessory: CGSize
        /// 并排时两边各自往下挪多少,两条中线才对齐;不并排是 0。
        var contentDrop: CGFloat = 0
        var accessoryDrop: CGFloat = 0
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> Arrangement {
        let accessory = subviews[1].sizeThatFits(.unspecified)
        let room = max(width - accessory.width - spacing, 0)
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil))
        if ChipFlowGeometry.fitsBeside(content: content.width, accessory: accessory.width, spacing: spacing, available: width) {
            let contentCenter = subviews[0].dimensions(in: ProposedViewSize(width: room, height: nil))[.settingsFirstRowCenter]
            let accessoryCenter = subviews[1].dimensions(in: .unspecified)[.settingsFirstRowCenter]
            return Arrangement(beside: true, content: content, accessory: accessory,
                               contentDrop: max(0, accessoryCenter - contentCenter),
                               accessoryDrop: max(0, contentCenter - accessoryCenter))
        }
        let full = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return Arrangement(beside: false, content: full, accessory: accessory)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        guard let width = proposal.width, width.isFinite, width < .greatestFiniteMagnitude else {
            let content = subviews[0].sizeThatFits(.unspecified)
            let accessory = subviews[1].sizeThatFits(.unspecified)
            return CGSize(width: content.width + spacing + accessory.width, height: max(content.height, accessory.height))
        }
        let a = arrange(width: width, subviews)
        if a.beside {
            return CGSize(width: width, height: max(a.contentDrop + a.content.height, a.accessoryDrop + a.accessory.height))
        }
        return CGSize(width: max(width, a.content.width, a.accessory.width),
                      height: a.accessory.height + lineSpacing + a.content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let a = arrange(width: bounds.width, subviews)
        subviews[1].place(at: CGPoint(x: bounds.maxX - a.accessory.width, y: bounds.minY + a.accessoryDrop), anchor: .topLeading,
                          proposal: ProposedViewSize(a.accessory))
        let contentY = a.beside ? bounds.minY + a.contentDrop : bounds.minY + a.accessory.height + lineSpacing
        subviews[0].place(at: CGPoint(x: bounds.minX, y: contentY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: a.beside ? bounds.width - a.accessory.width - spacing : bounds.width,
                                                     height: nil))
    }
}

/// 包一段会折行的文字:多行时按行数不变的最窄宽度排(`BalancedLineWidth`),各行长短接近,末行不只剩一两个字;
/// 一行放得下时照原样排。只包一个子视图,靠左上放。见 12 章决策 174。
struct SettingsBalancedLines: Layout {
    private func balancedWidth(_ width: CGFloat?, _ text: LayoutSubview) -> CGFloat? {
        guard let width else { return nil }
        return BalancedLineWidth.width(available: width, naturalWidth: text.sizeThatFits(.unspecified).width) {
            text.sizeThatFits(ProposedViewSize(width: $0, height: nil)).height
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        guard let width = balancedWidth(proposal.width, text) else { return text.sizeThatFits(proposal) }
        return text.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let width = balancedWidth(bounds.width, text) ?? bounds.width
        text.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
    }
}

// MARK: - 不画刻度的量化滑杆

/// 滑杆拖动中的节流提交:拖的时候最多每 `interval` 秒真写一次(写设置会连带重排真窗口和编辑台,逐格写会卡,
/// 节流后效果照样跟手),松手补写最后一个值。不在拖(键盘、VoiceOver 增减)时每次都直接写,不留没提交的尾巴。
/// 用法:`@State` 一份,滑杆的值读 `value(or:)`,set 调 `update`,onEditingChanged 调 `editingChanged`。
struct SliderCommitThrottle {
    static let interval: CFTimeInterval = 0.12
    private(set) var draft: Double?
    private var editing = false
    private var lastCommit: CFTimeInterval = 0

    func value(or committed: Double) -> Double { draft ?? committed }

    mutating func update(_ value: Double, commit: (Double) -> Void) {
        guard editing else {
            commit(value)
            return
        }
        draft = value
        let now = CACurrentMediaTime()
        if now - lastCommit >= Self.interval {
            lastCommit = now
            commit(value)
        }
    }

    mutating func editingChanged(_ began: Bool, commit: (Double) -> Void) {
        editing = began
        guard !began else { return }
        if let draft { commit(draft) }
        draft = nil
        lastCommit = 0
    }
}

/// 量化到 `step` 的整数倍、但**不给底层 `Slider` 传 `step:` 入参**的滑杆。
///
/// 签名跟 SwiftUI 原生那个带 step 的构造器一模一样,调用点把类型名换掉就行,别的都不用动。
///
/// ## 为什么要有这么个东西
///
/// macOS 的 SwiftUI `Slider` 一旦拿到 `step:`,就会在轨道下面画一排刻度点,而且**没有任何
/// 开关关得掉**:没有对应的修饰符,底层也不是 NSSlider 包出来的(`OverlayEditorStage` 里
/// 记着那次 `NSHostingView` 子树 dump —— 递归下去只有 `KeyViewProxy` / `_FocusRingView`),
/// 拿不到 `numberOfTickMarks` 去清零。唯一的办法就是别传那个入参,量化改在 `Binding` 的
/// `set` 里自己做。
///
/// 用户为这排点报过两次:
///   -,悬浮歌词宽度条(300...1400、步长 2 = 550 个点密到连成一条实线,原话
///     「为什么这里灰色条下面还有一条纯白的?」)。当时是在那一处就地展开的,
///     `OverlayEditorStage.widthBar` / `NotchEditorStage.widthBar` 至今是那个写法。
///   -,设置页其余**全部**滑杆(「那些虚线点都移除掉,没有意义,不好看」)。
///     一次要改五处,才把它提成共享组件 —— 继续指望每个调用点自己记得"别传步长",
///     就是等着下一根新滑杆再把刻度点带回来(上一次就是这么复发的)。
///
/// 新写滑杆一律用这个,别回头去用原生那个带步长的构造器;真要连续无量化,才直接用
///    `Slider(value:in:)`。selftest 里有一条源码扫描守卫盯着这件事(搜「滑杆刻度」),
///    它是**纯文本扫描**:注释里别把"带步长的那个构造器"整句写全,不然会被算成一次真调用。
///
/// ## 量化语义
///
/// 逐位对齐 SwiftUI 的原生行为,**没有任何刻意偏差** —— 目的就是"外观少一排
/// 点、行为一个字不变",落值只要跟原来不一样,就是给用户凭空制造了一次"我调好的值自己变了"。
///
/// 两条具体的约束:
///   - 栅格**锚在 `range.lowerBound`**,不是锚在 0。下界不是步长整数倍时才看得出差别 ——
///     灵动岛那根的下界是这台机器的"耳朵下限"、是个任意数,锚错了所有落值整体偏移。
///   - 区间长度不是步长整数倍时,**上界够不到**,最大只到最后一个整格(263.5...1187 / 步长 10
///     拖到底是 1183.5,不是 1187)。这跟原生一致,是刻意保留的 —— 先夹后量化自然就是这个
///     结果。别照着直觉改成「夹到 upperBound、拖得到真正的最大值」:数值对拍过,
///     不是那样。
struct SteppedSlider: View {
    private let value: Binding<Double>
    private let range: ClosedRange<Double>
    private let step: Double
    /// 原样转给 `Slider`:按下 true、松手 false(VoiceOver 的一次增减也是完整的一对,见 `OverlayEditorStage.widthBinding`)。
    private let onEditingChanged: (Bool) -> Void
    /// 读屏念的名字,不在带标题的行里时才给(`SettingsSwitch` 同)。
    private let name: String?

    init(_ name: String? = nil, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.name = name
        self.value = value
        self.range = range
        self.step = step
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        // get 原样透传:存着的值不在栅格上(旧版本存的、或者别处写进来的)就照原样显示,
        // 一动才落到栅格 —— 跟原生带步长时的行为一致,不在渲染时偷偷改用户的设置。
        //
        // set 里只做量化,**不加相等守卫**:守卫是各调用点自己的事(它们的 set 里有各自的
        // 副作用要防 —— 比如 fontSize 的 didSet 会 recomputeFonts 一写五发)。这里再加一层
        // 会读一次 wrappedValue,而有的调用点的 get 是现算的(灵动岛读数走
        // `effectiveWidth`),多读一次不等价。
        Slider(value: Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = Self.snap($0, in: range, step: step) }
        ), in: range, onEditingChanged: onEditingChanged)
            .namedForAccessibility(name)
    }

    /// 夹进区间并量化到锚在下界的栅格。
    ///
    /// `step <= 0` 时只夹不量化:除零会得到 nan,一路写进 UserDefaults 就是一根再也拖不动的
    /// 滑杆(而且下次启动读回来还是 nan)。
    static func snap(_ raw: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let quantized = range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step
        return min(max(quantized, range.lowerBound), range.upperBound)
    }
}

// MARK: - 胶囊里的开关

/// 放在页头胶囊里的总开关(Discord 页「在 Discord 上显示」):小号开关 + 「?」说明,标题只给读屏用。
/// 写成带 `title:` / `help:` 的调用,对外功能清单(scripts/gen-feature-list.py)才抓得到这一项的说明。
struct SettingsChipToggle: View {
    let title: String
    let help: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            SettingsSwitch(isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            HelpButton(text: help)
        }
        .settingsControlName(title)
    }
}

// MARK: - 玻璃胶囊 tab

/// 页内分段 tab 的液态玻璃版:一圈玻璃胶囊底,选中项是一颗强调色胶囊,切换时滑过去。
/// 用在页头下面单独成行的页内 tab(「歌词」「歌词显示」「Last.fm」「Discord」),这几处要长得一样;设置页卡片行里的几选一
/// 用 `compact` 那一档(Last.fm 规则卡、Discord 页、通用 › 外观)。`SettingsPillSegmentedControl` 只留给 sheet 和编辑台浮层里。
///
/// 每一项的字重固定,选中与否不改字重:改了宽度会跟着变,切换时整排 tab 左右晃。
/// 窗口不在前台时选中胶囊退成灰色,跟系统分段控件一致。
/// 自己按内容定宽(`fixedSize`):跟会撑开的 Spacer 排在同一行时,不定宽的话每一项的文字会被压成零宽、只剩选中那颗空胶囊。
struct SettingsGlassTabPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    /// 设置行尾部用的小一号(整体 28pt 高,放得进 `SettingsRowMetrics.trailingAlignBand`);页内 tab 用默认的 32pt。
    var compact = false
    /// 暂时不能选的档:变灰、点不了,位置照留。可选的档会随别的设置变时用它,别去增删 `options` ——
    /// 档数一变整排宽度跟着缩放,选中胶囊又同时在挪,两件事叠在一起看着很乱(实测)。
    var isDisabled: (T) -> Bool = { _ in false }
    /// 不能选的档悬停时说为什么(`hoverNote`,返回 nil 不说)。给了说明的档不挂 `.disabled`:禁用的控件收不到悬停,
    /// 说明弹不出来;改成点了不切档、不画悬停淡底,变灰照旧。nil = 不挂悬停说明,不能选的档照旧 `.disabled`。
    var disabledHelp: ((T) -> String?)? = nil
    /// 档名后面的小点:橙色是那一段里有要处理的事(比如权限没给),强调色是那一段管的功能正开着。
    var mark: (T) -> SettingsTabMark? = { _ in nil }
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 每一项在这排 tab 里的位置(按下标),选中胶囊照它摆。
    @State private var itemFrames: [Int: CGRect] = [:]

    var body: some View {
        let selectedIndex = options.firstIndex(of: selection)
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let selected = index == selectedIndex
                let disabled = isDisabled(option)
                let note = disabled ? disabledHelp?(option) : nil
                Button {
                    if !disabled { selection = option }
                } label: {
                    HStack(spacing: 5) {
                        Text(label(option))
                        if let mark = mark(option) {
                            SettingsTabMarkDot(mark: mark, onAccent: selected && activeState != .inactive)
                        }
                    }
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .opacity(disabled && !selected ? 0.3 : 1)
                    .padding(.horizontal, compact ? 11 : 14)
                    .frame(height: compact ? 22 : 26)
                    .contentShape(Capsule())
                }
                .buttonStyle(SettingsGlassHoverButtonStyle(showsFill: !selected && !disabled))
                .disabled(disabled && note == nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(note ?? "")
                .modifier(DisabledOptionNote(attached: disabledHelp != nil, text: note))
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: GlassTabItemFramesKey.self,
                                               value: [index: proxy.frame(in: .named(Self.space))])
                    }
                }
            }
        }
        // 选中胶囊只画一颗,摆到选中项量出来的位置:切换时它平移、宽度跟着变。别改回每项各自
        // `if selected` 画一颗再 matchedGeometryEffect —— 那样是旧的淡出、新的淡入再挪过去,两颗叠着发虚。
        .background(alignment: .topLeading) {
            if let index = selectedIndex, let frame = itemFrames[index] {
                Capsule()
                    .fill(activeState == .inactive ? Color.secondary.opacity(0.55) : Color.accentColor)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(GlassTabItemFramesKey.self) { itemFrames = $0 }
        // 动画只挂在这一排 tab 里面,不包住改 selection 的那一下:改 selection 会切换下面整页内容,
        // 切换带上动画时,页里桥接过来的 AppKit 分段控件会在过渡那一帧定型成错误尺寸、点一下才变对
        // (04 章「这个 Picker 的宽度」那条)。页面自己要切换动画的,在 selection 的 Binding 里自己包。
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: selection)
        .padding(3)
        .settingsCardBackground(cornerRadius: compact ? 14 : 16)
        .fixedSize()
        .namedGroupForAccessibility()
    }

    private static var space: String { "SettingsGlassTabPicker" }
}

/// 分段名字后面那颗小点。`onAccent`:选中那一档底下已经是强调色,「正开着」换成白点才看得见。
private struct SettingsTabMarkDot: View {
    let mark: SettingsTabMark
    let onAccent: Bool

    private var color: Color {
        switch mark {
        case .attention: return .orange
        case .enabled: return onAccent ? .white : .accentColor
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .accessibilityLabel(mark == .attention ? L10n.t("需要处理") : L10n.t("已开启"))
    }
}

/// 页头下面单独成行的页内 tab(「歌词」「歌词显示」「Last.fm」):放得下用 `SettingsGlassTabPicker` 原样,
/// 放不下换紧凑档,再放不下退成下拉。tab 自己定宽、压不扁,内容列比它窄时会把整个分栏撑出窗口
/// (侧边栏被推到窗口左边外面);西语这类档名长的语言在窗口拖窄时就会碰上。
/// 外面别再套 `.fixedSize()`:那样 ViewThatFits 拿到的是不限宽的提议,永远选第一档。
struct SettingsPageTabPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    /// 见 `SettingsGlassTabPicker.mark`。退成下拉时不画。
    var mark: (T) -> SettingsTabMark? = { _ in nil }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            SettingsGlassTabPicker(selection: $selection, options: options, label: label, mark: mark)
            SettingsGlassTabPicker(selection: $selection, options: options, label: label, compact: true, mark: mark)
            SettingsGlassMenuPicker(selection: $selection, options: options, label: label)
        }
    }
}

/// 两列小格(`SettingsControlCell`)里的几选一:放得下用小一号的 `SettingsGlassTabPicker` 原样,放不下退成下拉。分段自己定宽、
/// 压不扁,小格最窄时控件只有约 216pt 可用,档名长的语言会画到格子外面。见 14 章决策 376。
struct SettingsCellTabPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            SettingsGlassTabPicker(selection: $selection, options: options, label: label, compact: true)
            SettingsGlassMenuPicker(selection: $selection, options: options, label: label, compact: true)
        }
    }
}

/// `SettingsGlassTabPicker.disabledHelp` 的悬停说明。只在调用处给了 `disabledHelp` 时挂 `hoverNote`(按实例定、不随说明有无切换,
/// 理由同 `HoverNote`),别的胶囊 tab 不多挂悬停和弹层。
private struct DisabledOptionNote: ViewModifier {
    let attached: Bool
    let text: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if attached {
            content.hoverNote(text)
        } else {
            content
        }
    }
}

private struct GlassTabItemFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// 跟 `SettingsGlassTabPicker` 并排的玻璃胶囊下拉(Last.fm 榜单卡头的时段、条数,Discord 页的封面角标、暂停后):
/// 同高(默认 32pt,`compact` 28pt 跟紧凑的胶囊 tab 一致)、同材质,胶囊里写当前选项,点开是带勾的选项列表。
struct SettingsGlassMenuPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    var compact = false
    /// 放不下时胶囊里的字中间截断,不撑宽。配 `SettingsRow(titleKeepsLine: true)` 用。
    var truncatesTitle = false
    /// 选项再多也全部展开,只有整列比屏幕可用高度还高才滚(见 `SettingsGlassPopoverMenu.showsAllItems`)。
    var showsAllItems = false
    /// 暂时不能选的选项:变灰、点不了,位置照留。
    var isDisabled: (T) -> Bool = { _ in false }

    var body: some View {
        SettingsGlassPopoverMenu(
            title: label(selection),
            items: options,
            itemLabel: label,
            isChecked: { $0 == selection },
            isDisabled: isDisabled,
            height: compact ? 28 : 32,
            truncatesTitle: truncatesTitle,
            showsAllItems: showsAllItems
        ) { selection = $0 }
    }
}

/// 玻璃胶囊按钮,点开一个选项浮层(当前项带勾,选了就收起)。
///
/// 别换回 SwiftUI `Menu` 外面套玻璃:macOS 26 起无边框菜单不认标签上的 padding / frame,能点的只有中间那几个字,
/// 胶囊的内边距和玻璃都在菜单外面,点上去没反应(实测弹不出来)。整颗胶囊是一个 Button,点哪都行。
struct SettingsGlassPopoverMenu<Item: Hashable>: View {
    let title: String
    let items: [Item]
    let itemLabel: (Item) -> String
    var isChecked: (Item) -> Bool = { _ in false }
    var isDisabled: (Item) -> Bool = { _ in false }
    var height: CGFloat = 32
    var truncatesTitle = false
    /// 不按 `scrollThreshold` 封顶:整列放得下屏幕可用高度就全部展开,放不下才在该高度内滚。默认 false。
    var showsAllItems = false
    let onPick: (Item) -> Void
    @State private var shown = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsControlName) private var rowName

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12))
                    .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 12)
            .frame(height: height)
            .contentShape(Capsule())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: shown))
        // 在带标题的行里:名字是那一行的标题,当前选项当值念。不在行里就只念当前选项。
        .accessibilityLabel(rowName ?? title)
        .accessibilityValue(rowName == nil ? "" : title)
        .settingsCardBackground(cornerRadius: height / 2)
        .fixedSize(horizontal: !truncatesTitle, vertical: true)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            if scrolls {
                // 选项多(「推送时间」半小时一档,48 个)时浮层封顶、自己滚,打开时把当前项滚到中间。
                ScrollViewReader { reader in
                    // 宽度按最长那一项再加滚动条:滚动条设成一直显示时占着宽,不加的话最长那一项会折成两行。
                    widestRow
                        .padding(.trailing, Self.scrollerWidth)
                        .frame(height: capHeight)
                        .overlay { ScrollView { list } }
                        .onAppear {
                            guard let hit = items.first(where: isChecked) else { return }
                            reader.scrollTo(hit, anchor: .center)
                        }
                }
            } else {
                list
            }
        }
    }

    private static var scrollThreshold: Int { 14 }
    private static var scrollHeight: CGFloat { 320 }
    private static var rowHeight: CGFloat { 26 }

    private var screenCap: CGFloat { (NSScreen.main?.visibleFrame.height ?? 700) - 120 }
    private var capHeight: CGFloat { showsAllItems ? screenCap : Self.scrollHeight }
    private var scrolls: Bool {
        showsAllItems ? CGFloat(items.count) * Self.rowHeight + 10 > screenCap : items.count > Self.scrollThreshold
    }

    /// 只用来量宽,看不见。
    private var widestRow: some View {
        ZStack {
            ForEach(items, id: \.self) { item in
                GlassPopoverMenuRow(title: itemLabel(item), checked: false) {}
            }
        }
        .padding(5)
        .frame(minWidth: 140)
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
    }

    private static var scrollerWidth: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items, id: \.self) { item in
                GlassPopoverMenuRow(title: itemLabel(item), checked: isChecked(item)) {
                    shown = false
                    onPick(item)
                }
                .disabled(isDisabled(item))
            }
        }
        .padding(5)
        .frame(minWidth: 140)
    }
}

/// 输入框旁边的玻璃小胶囊,点开是候选浮层:点一项填进输入框,输入框照旧能手填(大模型的「模型」)。
/// 候选多时顶上有搜索框;`note` 是候选上面一行说明(拉取中、拉取失败的原因),`onRefresh` 给了就在底部放「刷新」。
/// 胶囊和浮层同 `SettingsGlassPopoverMenu`(玻璃档跟着 `settingsCardBackground` 走 macOS 26 门控)。
struct SettingsGlassSuggestionMenu: View {
    let items: [String]
    let selection: String
    var note: String?
    var loading = false
    let searchPrompt: String
    let emptyText: String
    let accessibilityLabel: String
    var height: CGFloat = 28
    /// 浮层打开时调一次(调用方在这里按需去拉候选)。
    var onOpen: () -> Void = {}
    var onRefresh: (() -> Void)?
    let onPick: (String) -> Void
    @State private var shown = false
    @State private var query = ""

    private static var searchThreshold: Int { 14 }
    private static var listHeight: CGFloat { 300 }

    private var filtered: [String] {
        let keyword = query.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return items }
        return items.filter { $0.localizedCaseInsensitiveContains(keyword) }
    }

    var body: some View {
        Button {
            query = ""
            shown.toggle()
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: height, height: height)
                .contentShape(Capsule())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: shown))
        .settingsCardBackground(cornerRadius: height / 2)
        .fixedSize()
        .accessibilityLabel(accessibilityLabel)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            panel.onAppear(perform: onOpen)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if items.count > Self.searchThreshold {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(searchPrompt, text: $query)
                        .namedForAccessibility(searchPrompt)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                Divider()
            }
            if loading || note != nil {
                HStack(spacing: 6) {
                    if loading { ProgressView().controlSize(.mini) }
                    if let note {
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
            }
            if filtered.count > Self.searchThreshold {
                ScrollViewReader { reader in
                    ScrollView { rows }
                        .frame(height: Self.listHeight)
                        .onAppear { reader.scrollTo(selection, anchor: .center) }
                }
            } else if !filtered.isEmpty {
                rows
            } else if !query.isEmpty {
                Text(emptyText).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            if let onRefresh {
                Divider()
                Button {
                    onRefresh()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("刷新")).font(.system(size: 12))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.glassListRow)
                .foregroundStyle(.secondary)
                .disabled(loading)
                .padding(5)
            }
        }
        .frame(width: 260)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(filtered, id: \.self) { item in
                GlassPopoverMenuRow(title: item, checked: item == selection) {
                    shown = false
                    onPick(item)
                }
            }
        }
        .padding(5)
    }
}

/// 玻璃浮层菜单里的一条:动作、破坏性动作(红字,同系统菜单的 `role: .destructive`)、分隔线,或一条不可点的说明(作用范围这类)。
/// `symbol` 是标题前的图标:同一份菜单的动作要么都给、要么都不给。
enum SettingsGlassMenuEntry {
    case action(String, symbol: String? = nil, () -> Void)
    case destructiveAction(String, symbol: String? = nil, () -> Void)
    case divider
    case note(String)
}

/// 玻璃浮层菜单的内容,`SettingsGlassActionMenu` 和编辑台工具栏的「重置」共用。动作在浮层收起之后的下一拍才执行:
/// 有的动作会弹系统的选文件面板,跟浮层的收起动画撞在同一拍会被一起带走。下一拍走 `NestedLoopLaunch.nextTurn`,
/// 别换成 `DispatchQueue.main.async`:面板的模态循环会整段嵌在那个主队列块里,开着期间主队列停摆。
struct SettingsGlassMenuEntries: View {
    let entries: [SettingsGlassMenuEntry]
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                switch entries[index] {
                case let .action(title, symbol, action):
                    GlassPopoverMenuRow(title: title, symbol: symbol, checked: false, showsCheck: false) {
                        dismiss()
                        NestedLoopLaunch.nextTurn(action)
                    }
                case let .destructiveAction(title, symbol, action):
                    GlassPopoverMenuRow(title: title, symbol: symbol, checked: false, showsCheck: false, destructive: true) {
                        dismiss()
                        NestedLoopLaunch.nextTurn(action)
                    }
                case .divider:
                    Divider().padding(.vertical, 4)
                case let .note(text):
                    Text(text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }
            }
        }
        .padding(5)
        .frame(minWidth: 140, maxWidth: 280, alignment: .leading)
    }
}

/// 玻璃胶囊(只给图标时是玻璃圆钮)点开一列动作,外观同 `SettingsGlassPopoverMenu`:那颗选的是值,这颗做的是事。
/// 卡头的卡级动作(「备份文件夹…」)、格子里的「+」用它。别换成 SwiftUI `Menu` 外面套玻璃,理由同 `SettingsGlassPopoverMenu`。
struct SettingsGlassActionMenu: View {
    var title: String?
    var systemImage: String?
    var height: CGFloat = 28
    var help: String?
    /// 放在 sheet 里传 true,胶囊底画 sheet 里的玻璃替身(同 `settingsCardBackground(inSheet:)`)。
    var inSheet = false
    let entries: [SettingsGlassMenuEntry]
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Group {
                if let title {
                    HStack(spacing: 4) {
                        if let systemImage { Image(systemName: systemImage).font(.system(size: 11)) }
                        Text(title).font(.system(size: 12))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: height)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: height * 0.5, weight: .medium))
                        .frame(width: height, height: height)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: shown))
        .settingsCardBackground(cornerRadius: height / 2, inSheet: inSheet)
        .fixedSize()
        .modifier(OptionalHelp(text: help))
        .namedForAccessibility(title ?? help)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            SettingsGlassMenuEntries(entries: entries) { shown = false }
        }
    }
}

/// 设置行尾的玻璃小圆钮(尺寸、三态同 `GlassInfoButton`),点开一个浮层放这一行的从属设置,摆在这一行的开关左边。
/// `tint` 报浮层里那项此刻的状态(开着用强调色、出了问题用橙色),nil 是次要灰:不点开也看得出里面开没开。
/// `label` 同时是悬停提示和旁白,写浮层里那项设置的名字。见 05 章决策 147。
struct SettingsGlassPopoverButton<Content: View>: View {
    var systemImage = "ellipsis"
    let label: String
    var tint: Color?
    @ViewBuilder let content: () -> Content
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: shown, pressScale: 0.9))
        .settingsCardBackground(cornerRadius: 11)
        .help(label)
        .accessibilityLabel(label)
        .popover(isPresented: $shown, arrowEdge: .bottom) { content() }
    }
}

/// 「关于」页头「去 GitHub 点个 star」那颗大按钮:玻璃胶囊外面一圈取自 App 图标的粉、紫、橙渐变描边。macOS 26 起是液态玻璃,
/// 更早的系统画半透明白底。悬停、按下在玻璃上垫一层淡底,跟 `SettingsGlassHoverButtonStyle` 同两档,按下整颗略缩。见 14 章决策 368。
struct GradientRimGlassButtonStyle: ButtonStyle {
    static let height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        GradientRimGlassButtonBody(configuration: configuration)
    }
}

private struct GradientRimGlassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsGlassDisabled) private var glassDisabled

    private static let rim = LinearGradient(
        colors: [Color(red: 0.98, green: 0.55, blue: 0.71), Color(red: 0.72, green: 0.64, blue: 0.94), Color(red: 0.98, green: 0.70, blue: 0.48)],
        startPoint: .leading, endPoint: .trailing)

    var body: some View {
        surface
            .overlay(Capsule().strokeBorder(Self.rim, lineWidth: 1.5).allowsHitTesting(false))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 4, y: 2)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }

    /// 字色取图标里的深梅紫,深色外观用近白。
    private var ink: Color {
        colorScheme == .dark ? Color(red: 0.97, green: 0.93, blue: 0.95) : Color(red: 0.23, green: 0.16, blue: 0.21)
    }

    /// 玻璃单独放一层容器垫在底下,别直接挂在标签上:跟页面共用那层容器(`SettingsGlassContainer`)时,盖在它上面的渐变描边和
    /// 标志会被玻璃压成灰的。
    @ViewBuilder private var surface: some View {
        let label = configuration.label
            .foregroundStyle(ink)
            .padding(.horizontal, 17)
            .frame(height: GradientRimGlassButtonStyle.height)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.06 : 0)))
        if #available(macOS 26.0, *), !glassDisabled {
            label.background {
                GlassEffectContainer(spacing: 0) { Color.clear.glassEffect(.regular, in: Capsule()) }
            }
        } else {
            label.background(Capsule().fill(.white.opacity(colorScheme == .dark ? 0.10 : 0.80)))
        }
    }
}

/// 玻璃件里自己画的按钮(玻璃下拉 / 动作菜单 / 字体选择的胶囊、胶囊分段里没选中的档、胶囊里的 − / + 和 ⓘ 小圆钮)的
/// 悬停 / 按下 / 弹层开着三态:在玻璃上面垫一层淡底,悬停淡、弹层开着实一点、按下最实,形状同按钮的 `contentShape`
/// 那颗胶囊(方形标签就是圆)。别改成给玻璃加 `.interactive()`:胶囊里有好几颗按钮时整块一起亮,分不出是哪颗,
/// 弹层开着那一态它也给不了。`pressScale` 只给小圆钮用,胶囊整颗缩的话里面的字跟着缩,玻璃底不缩,会错开。见 14 章决策 105。
struct SettingsGlassHoverButtonStyle: ButtonStyle {
    /// 这颗按钮点开的弹层正开着。
    var isOpen = false
    /// false = 不画淡底(胶囊分段里选中的那一档,底下已经有强调色胶囊)。
    var showsFill = true
    var pressScale: CGFloat = 1
    /// 淡底的圆角,跟按钮外面那层玻璃一致;nil = 胶囊。
    var cornerRadius: CGFloat?
    /// 淡底比按钮标签往外扩多少(负数往里收),不改布局。小图标、文字按钮的标签贴着字形,不扩的话淡底只有字那么大。
    var fillInset: CGFloat = 0
    /// 下面几个具名样式的名字,`debug/force-hover?style=` 按它挑出要画成悬停态的按钮;nil = 不认这条深链。
    var debugStyle: LyrimuseDeepLink.ForcedHoverStyle?

    func makeBody(configuration: Configuration) -> some View {
        SettingsGlassHoverButtonBody(configuration: configuration, isOpen: isOpen, showsFill: showsFill,
                                     pressScale: pressScale, cornerRadius: cornerRadius, fillInset: fillInset,
                                     debugStyle: debugStyle)
    }
}

extension ButtonStyle where Self == SettingsGlassHoverButtonStyle {
    /// 没有底的小图标 / 文字按钮(行尾的 ⓘ、拷贝、移除、刷新这类):淡底往外扩一圈,按下略缩。
    static func glassIcon(isOpen: Bool = false) -> SettingsGlassHoverButtonStyle {
        SettingsGlassHoverButtonStyle(isOpen: isOpen, pressScale: 0.9, fillInset: 4, debugStyle: .glassIcon)
    }

    /// 整行可点、标签自带行内边距的(「全部设置」抽屉头、卡片里的折叠标题):圆角淡底往里收一点,不碰卡片边。
    /// 上下边距必须写在 Button 的标签里:写在 Button 外面时淡底按字高再收 8pt,只剩一条扁横条(selftest contracts-settings「glassRow 标签边距」守着,14 章决策 325)。
    static var glassRow: SettingsGlassHoverButtonStyle {
        SettingsGlassHoverButtonStyle(cornerRadius: 8, fillInset: -4, debugStyle: .glassRow)
    }

    /// 弹层 / 列表里一行一个选项的(字体列表、单选表、记录行):圆角淡底贴着行。
    static var glassListRow: SettingsGlassHoverButtonStyle {
        SettingsGlassHoverButtonStyle(cornerRadius: 6, debugStyle: .glassListRow)
    }
}

private struct SettingsGlassHoverButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isOpen: Bool
    let showsFill: Bool
    let pressScale: CGFloat
    let cornerRadius: CGFloat?
    let fillInset: CGFloat
    let debugStyle: LyrimuseDeepLink.ForcedHoverStyle?
    @State private var hovering = false
    /// `debug/force-hover` 点到了这个样式:不看指针,淡底按悬停画。
    @State private var debugForced = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            // 圆角给得比边长一半还大时按胶囊画,nil 正好走这条。
            .background(RoundedRectangle(cornerRadius: cornerRadius ?? .greatestFiniteMagnitude, style: .continuous)
                .fill(Color.primary.opacity(fillLevel))
                .padding(-fillInset))
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressScale : 1)
            .onHover { hovering = $0 }
            .onAppear { debugForced = matchesForcedHover() }
            .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.forceHoverNotification)) { _ in
                debugForced = matchesForcedHover()
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.12), value: debugForced)
            .animation(.easeOut(duration: 0.12), value: isOpen)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }

    private func matchesForcedHover() -> Bool {
        debugStyle != nil && DebugDeepLinks.forcedHoverStyle == debugStyle
    }

    private var fillLevel: Double {
        guard showsFill, isEnabled else { return 0 }
        if configuration.isPressed { return 0.13 }
        if isOpen { return 0.09 }
        return hovering || debugForced ? 0.06 : 0
    }
}

/// `SettingsGlassPopoverMenu` 浮层里的一行:左边勾、悬停时整行强调色,跟系统菜单的手感一致。动作菜单那一列不留勾的位置。
private struct GlassPopoverMenuRow: View {
    let title: String
    var symbol: String?
    let checked: Bool
    var showsCheck = true
    /// 红字;悬停时底换成红色、字仍是白的。
    var destructive = false
    let action: () -> Void
    @State private var isOver = false
    @Environment(\.isEnabled) private var isEnabled

    private var hovered: Bool { isOver && isEnabled }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showsCheck {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(checked ? 1 : 0)
                }
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12)).frame(width: 16)
                        .accessibilityHidden(true)
                }
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovered ? Color.white : destructive ? Color.red : Color.primary)
            .opacity(isEnabled ? 1 : 0.35)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(hovered ? (destructive ? Color.red : Color.accentColor) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isOver = $0 }
    }
}

// MARK: - 自定义分段控件

/// 胶囊分段选择器:选中项强调色底、白字,设置页上窗口不在前台时退成灰底(同 `SettingsGlassTabPicker`;浮层、sheet、别的窗口里
/// 恒为强调色)。纯 SwiftUI 手搭,每项给 `minWidth`,整体宽度只由自己定 —— 系统分段控件会随
/// 选中项改变整体宽度(见 04 章「对齐方式」那条决策),在浮层里选中态还是灰底,跟这个不是一套。
/// `fillsWidth` 时各项均分整行;否则按理想宽度落位(`.fixedSize`)。不固定的话放进 `SettingsRow` 尾部时,那一行的标题列、
/// Spacer 和它三者均分剩余宽度,它会被压到 minWidth 下限,英文标签被截成「Automa…」;固定之后亏空转给标题(换行还读得出来)。
struct SettingsPillSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    var minWidth: CGFloat = 52
    var fillsWidth = false
    /// 暂时不能选的档:变灰、点不了,位置照留(理由同 `SettingsGlassTabPicker.isDisabled`)。
    var isDisabled: (T) -> Bool = { _ in false }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.settingsSegmentsFollowWindow) private var followsWindow
    @Environment(\.settingsInPopover) private var inPopover

    private var dimmed: Bool { followsWindow && !inPopover && activeState == .inactive }

    var body: some View {
        let fade: Animation? = reduceMotion ? nil : .easeOut(duration: 0.15)
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                let disabled = isDisabled(option)
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(minWidth: minWidth, maxWidth: fillsWidth ? .infinity : nil)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(SettingsGlassHoverButtonStyle(showsFill: !isSelected))
                // 换档的淡入淡出只套在字色和选中底的透明度上(`.animation(_:body:)`),别改回整排挂 `.animation(_:value:)`:
                // 同一次换档里控件被挤到新位置时(上面的预览变高变矮),那几颗按钮会带着动画滑过去,底下的灰轨道却当场
                // 就位(07 章决策 206)。
                .animation(fade) {
                    $0.foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : disabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                }
                .background {
                    Capsule().fill(dimmed ? Color.secondary.opacity(0.55) : Color.accentColor)
                        .animation(fade) { $0.opacity(isSelected ? 1 : 0) }
                }
                .disabled(disabled)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .namedGroupForAccessibility()
    }
}

// MARK: - 首启引导的整窗玻璃

extension View {
    /// 首启引导整扇窗的底,挂在引导页根视图上,伸进标题栏那一截(玻璃从窗顶铺到窗底)。
    ///
    /// macOS 26+ 是一整块液态玻璃(`NSGlassEffectView` 常规那一档),窗口同时改成透明:窗口不透明时玻璃只折射得到
    /// 窗口里面,出来一块实心灰;透明之后折射的是背后的桌面。窗口透明走两道 —— SwiftUI 的
    /// `.containerBackground(.clear, for: .window)`,加上玻璃视图进窗口时自己设 `isOpaque` / `backgroundColor`。
    /// 旧系统退回磨砂材质。见 14 章决策 54。
    @ViewBuilder
    func onboardingWindowBackground() -> some View {
        if #available(macOS 26.0, *) {
            background { OnboardingWindowBackground().ignoresSafeArea() }
                .containerBackground(.clear, for: .window)
        } else {
            background { OnboardingWindowBackground().ignoresSafeArea() }
        }
    }

    /// 首启引导里的卡片。macOS 26+ 是浮在整窗玻璃上的一块透明玻璃(`.clear`,更通透、边缘带高光;整窗那块是
    /// 常规那一档,两档叠着卡片才浮得起来),外加一条白色发丝亮边 —— 背后发白时玻璃边界很淡,理由同
    /// `settingsCardBackground`。`tint` 给收尾页的状态条着色。旧系统退回调用方给的淡底和描边。
    func onboardingCardBackground(cornerRadius: CGFloat, tint: Color? = nil,
                                  fallbackFill: Color, fallbackStroke: Color) -> some View {
        modifier(OnboardingCardBackground(cornerRadius: cornerRadius, tint: tint,
                                          fallbackFill: fallbackFill, fallbackStroke: fallbackStroke))
    }

    /// 首启引导开场里灵动岛的底:内容(放大模糊的封面)裁成灵动岛的形状,macOS 26+ 叠一层带色调的常规液态玻璃,
    /// 折射窗口里它背后的开场底色和光晕;旧系统退回磨砂材质。见 14 章决策 109。
    @ViewBuilder
    func onboardingIslandGlass<S: Shape>(in shape: S, tint: Color) -> some View {
        if #available(macOS 26.0, *) {
            clipShape(shape).glassEffect(.regular.tint(tint), in: shape)
        } else {
            background(.ultraThinMaterial).clipShape(shape)
        }
    }
}

private struct OnboardingCardBackground: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let fallbackFill: Color
    let fallbackStroke: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            let glass = Glass.card(reduceTransparency: reduceTransparency, contrast: contrast)
            content.glassEffect(tint.map { glass.tint($0.opacity(0.2)) } ?? glass, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.3), lineWidth: 0.5))
        } else {
            content.background(shape.fill(fallbackFill))
                .overlay(shape.strokeBorder(fallbackStroke))
        }
    }
}

@available(macOS 26.0, *)
private extension Glass {
    /// 浮在常规玻璃底上的卡片用哪一档。系统开着「降低透明度」或「增强对比度」时不能用 `.clear`:系统把它画成不透明的深灰,
    /// 卡片上的字是按外观取的黑字,看不清;`.regular` 在两种外观下都画成跟外观一致的底。见 06 章决策 149。
    static func card(reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Glass {
        reduceTransparency || contrast == .increased ? .regular : .clear
    }
}

// MARK: - 菜单栏面板的玻璃

/// 菜单栏面板窗口的整块玻璃底:macOS 26+ 返回包着 `content` 的 `NSGlassEffectView`(常规那一档,圆角和边上的亮边由它
/// 自己画;窗口本来就透明,折射的是背后的桌面),更早的系统返回 nil,调用方自己垫材质。见 06 章决策 47。
@MainActor
func menuBarPanelGlassBackdrop(content: NSView, cornerRadius: CGFloat) -> NSView? {
    guard #available(macOS 26.0, *) else { return nil }
    let glass = ShadowRefreshingGlassView()
    glass.style = .regular
    glass.cornerRadius = cornerRadius
    content.autoresizingMask = [.width, .height]
    glass.contentView = content
    return glass
}

/// 无边框窗口的阴影算一次就留着。玻璃底进窗口、窗口跟着内容改尺寸之后都要让它重算,阴影才跟得上新尺寸。阴影的圆角
/// 形状不是这里给的,是窗口的 `_cornerMask`(见 `MenuBarPanelWindow`)。
@available(macOS 26.0, *)
private final class ShadowRefreshingGlassView: NSGlassEffectView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshWindowShadow()
    }

    override func layout() {
        super.layout()
        refreshWindowShadow()
    }

    /// 推到下一拍:这一拍里玻璃还没按新尺寸画好。
    private func refreshWindowShadow() {
        DispatchQueue.main.async { [weak self] in self?.window?.invalidateShadow() }
    }
}

extension View {
    /// 菜单栏面板里的卡片(正在播放卡、钮块、快捷设置卡)。macOS 26 起是浮在整块玻璃底上的透明那一档玻璃(`.clear`)+
    /// 一圈发丝边,同首启引导的卡片:底是常规那一档,两档叠着卡片才浮得起来。发丝边深色外观是白色亮边;浅色外观是淡黑边,
    /// 背后发白时玻璃和卡片都近乎纯白,白边看不见。更早的系统和关了玻璃的地方同设置页卡片。见 06 章决策 47、49。
    func menuBarPanelCardBackground(cornerRadius: CGFloat) -> some View {
        modifier(MenuBarPanelCardBackground(cornerRadius: cornerRadius))
    }
}

private struct MenuBarPanelCardBackground: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.settingsGlassDisabled) private var glassDisabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), !glassDisabled {
            content.glassEffect(.card(reduceTransparency: reduceTransparency, contrast: contrast), in: shape)
                .overlay(shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.3) : Color.black.opacity(0.08),
                                            lineWidth: 0.5))
        } else {
            content.settingsCardBackground(cornerRadius: cornerRadius)
        }
    }
}

/// `onboardingWindowBackground()` 垫的那块底。两档都在进窗口时把标题设回可见:scene 挂 `.hiddenTitleBar`(标题栏
/// 透明 + 内容铺满,玻璃才能通到窗顶)会顺带把标题藏掉,而标题要跟着界面语言走(`.navigationTitle`)。别改成自己设
/// `titlebarAppearsTransparent` / `fullSizeContentView`:SwiftUI 管着 scene 的窗口样式,手设的会被它盖回去,标题栏
/// 留下一条底色带和分隔线。
///
/// 旧系统那档是 `.behindWindow` 的 `NSVisualEffectView`(`.sidebar`),`state = .active`:默认跟随窗口激活态、
/// 失焦时退成不透明的灰底,而引导里系统授权对话框一弹这扇窗就失焦。厚薄只换材质或玻璃档位,别调这一层的
/// `alphaValue`:降透明度不会让模糊变弱,只是把没模糊过的桌面原样混进来,像脏玻璃。别换成 SwiftUI 的 `Material`:
/// 那是窗口内部混合,窗口底下是纯色时等于没模糊。
struct OnboardingWindowBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = TransparentWindowGlass()
            glass.style = .regular
            return glass
        }
        let frosted = TitleRevealingEffectView()
        frosted.material = .sidebar
        frosted.blendingMode = .behindWindow
        frosted.state = .active
        return frosted
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    @available(macOS 26.0, *)
    private final class TransparentWindowGlass: NSGlassEffectView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .visible
            window.isOpaque = false
            window.backgroundColor = .clear
            window.invalidateShadow()
        }
    }

    private final class TitleRevealingEffectView: NSVisualEffectView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .visible
        }
    }
}

/// 把悬停说明设到系统菜单按钮(`NSPopUpButton`)自己身上。挂在 `Menu` 上的 `.help` 会清掉各项的说明,挂在标签上的不显示,
/// 垫在底下的 `.help` 又只在按钮以外露出来的那一圈起作用。自己不画东西、不接鼠标,摆在菜单底下、跟它一样大。
private struct MenuButtonToolTip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> Finder { Finder() }

    func updateNSView(_ view: Finder, context: Context) {
        view.text = text
        view.applySoon()
    }

    final class Finder: NSView {
        var text = ""
        /// 热区按设的那一刻按钮多大定,尺寸变了要重设。
        private var appliedSize = NSSize.zero

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applySoon()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            applySoon()
        }

        /// 等这一轮布局排完,按钮有了位置和大小再找。
        func applySoon() { DispatchQueue.main.async { [weak self] in self?.apply() } }

        private func apply() {
            guard window != nil, let button = menuButton() else { return }
            if button.toolTip == text, button.bounds.size == appliedSize { return }
            appliedSize = button.bounds.size
            button.toolTip = nil
            button.toolTip = text
        }

        /// 往上一层层找,第一个跟自己叠着的菜单按钮。
        private func menuButton() -> NSPopUpButton? {
            var node = superview
            while let current = node {
                if let hit = Self.buttons(in: current).first(where: { convert($0.bounds, from: $0).intersects(bounds) }) { return hit }
                node = current.superview
            }
            return nil
        }

        private static func buttons(in view: NSView) -> [NSPopUpButton] {
            view.subviews.flatMap { ($0 as? NSPopUpButton).map { [$0] } ?? buttons(in: $0) }
        }
    }
}

/// 玻璃菜单的悬停 / 展开反馈:指针停在上面时压一层淡色,菜单展开期间加深(深浅同 `SettingsGlassHoverButtonStyle`);
/// 菜单收起时一起清掉(展开期间指针移走,onHover 收不到离开)。按指针此刻在不在上面认是不是自己的菜单展开了,别的菜单不算。
private struct GlassMenuFeedback: ViewModifier {
    @State private var hovering = false
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .overlay {
                Capsule()
                    .fill(Color.primary.opacity(open ? 0.09 : hovering ? 0.06 : 0))
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.12), value: open)
            .onHover { hovering = $0 }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                if hovering { open = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                open = false
                hovering = false
            }
    }
}

/// 整行可点、行里又夹着开关或按钮(不能整行包成 Button)的行:悬停时垫一层圆角淡底,深浅同 `SettingsGlassHoverButtonStyle`。
private struct SettingsHoverRowHighlight: ViewModifier {
    let cornerRadius: CGFloat
    let inset: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                .padding(inset))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    /// 见 `SettingsHoverRowHighlight`。`inset` 往里收,不碰卡片边。
    func settingsHoverRow(cornerRadius: CGFloat = 8, inset: CGFloat = 4) -> some View {
        modifier(SettingsHoverRowHighlight(cornerRadius: cornerRadius, inset: inset))
    }
}
