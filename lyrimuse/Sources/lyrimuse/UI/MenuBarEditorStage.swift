import SwiftUI
import LyrimuseCore

/// 「歌词显示 → 菜单栏」分段的编辑台("改成和悬浮歌词/灵动岛一样的
/// 风格"——照 `OverlayEditorStage`/`NotchEditorStage` 的范式改)。
///
/// 跟另外两段编辑台的**关键不同**:菜单栏歌词的预览不需要另画一套"模拟屏幕/模拟刘海"的
/// 画布——`MenuBarPreviewBar`(`SectionPreviewBars.swift`)本来就是**真实渲染**(同一份
/// `MenuBarMarqueeRenderer`/`MenuBarScrollingLabel`,不是另一份 mock),原来只是被钉在
/// 页顶的固定头部里、点不动。这里的做法是"挪位置 + 换外壳"——把它搬进可滚动内容区,外面套
/// 一圈工具栏(浮层入口 + 重置)和宽度调整条,不重新实现预览本身。
///
/// 工具栏两行,按「全部设置」抽屉的顺序排:第一行「布局」「内容」「颜色」+「重置 ▾」,第二行「字体」「行为」
/// (06 章决策 66、67、68)。分组按卡片解剖:「布局」= 这一格放在哪、多宽;「内容」= 格子里显示什么(歌词还是歌名、副行、
/// 旁边的进度图标);「颜色」= 卡拉OK 和文字颜色;「字体」= 字长什么样;「行为」= 什么状态下显示什么。
/// 预览上点主行、副行、歌词旁的图标、正中时右边那枚图标也能打开对应的浮层(`MenuBarPreviewBar`,弹的是同一份
/// `MenuBarSettingsGroup.popoverContent`)。
@MainActor
struct MenuBarEditorStage: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var popover: MenuBarSettingsGroup?
    /// 舞台宽度条拖动中节流提交(同 `MenuBarWidthRow`)。
    @State private var widthThrottle = SliderCommitThrottle()

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                toolbar
                    .overlay(alignment: .top) { probeAnchor(row1Probe) }
                toolbarRow2
                    .overlay(alignment: .top) { probeAnchor(row2Probe) }
            }
            .editorToolbarGlassGroup()
            // 宽度调整条注入给预览条、浮在预览框底部那条通道里,不在这里 overlay 在外面:壁纸底要包住它,
            // 背景 / 高度 / 圆角只能由预览条一处算(见 MenuBarPreviewBar.lane)。
            IsolatedPreview(height: MenuBarPreviewBar<EmptyView>.totalHeight(reservesWidthLane: true)) {
                MenuBarPreviewBar(reservesWidthLane: true, opensSettingsPopovers: true) {
                    stageWidthBar.padding(.bottom, 8)
                }
            }
        }
        // 本机验证:`debug/menubar-popover?open=<浮层>` 从工具栏打开那个浮层,`off=1` 收起。
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.menuBarPopoverNotification)) { note in
            guard let target = (note.object as? String).flatMap(MenuBarSettingsGroup.init(debugName:)) else {
                popover = nil
                return
            }
            openToolbarPopover(target)
        }
    }

    private func openToolbarPopover(_ target: MenuBarSettingsGroup) {
        let probe = target == .font || target == .behavior ? row2Probe : row1Probe
        popoverMaxHeight = probe.popoverHeightLimit()
        popoverMaxWidth = probe.popoverMaxWidth()
        popover = target
    }

    // MARK: - 工具栏

    /// 第一行:「布局」「内容」「颜色」三个浮层入口 + 「重置 ▾」。五颗挤在一行时每颗的摘要都被压成半截,
    /// 所以分两行。按钮宽度在一行里平分,放不下时只压摘要(`EditorToolbarButtonLabel` 里摘要
    /// `.layoutPriority(-1)`),标题不截;再加入口或把哪个标题改长,先在 499pt 窄档、英文界面下看一眼。
    private var toolbar: some View {
        HStack(spacing: 8) {
            // 「布局」入口的图标三个编辑台同一枚;`arrow.left.and.right.circle` 留给浮层里的「宽度模式」行。
            toolbarButton(
                icon: "rectangle.split.1x2",
                title: L10n.t("布局"),
                summary: layoutSummary,
                target: .layout
            )
            // 图标同悬浮歌词工具栏的「内容」。
            toolbarButton(
                icon: "checklist",
                title: L10n.t("内容"),
                summary: contentSummary,
                target: .content
            )
            toolbarButton(
                // 同悬浮歌词工具栏的「颜色」:装的都是卡拉OK 和几种文字颜色,同名同图标。
                icon: "paintpalette",
                title: L10n.t("颜色"),
                summary: colorSummary,
                target: .color
            )
            Spacer(minLength: 8)
            // 范围文案同灵动岛那颗「重置 ▾」:两边排除的都是宽度和这一形态的开关。动作标题不列范围,范围只写在说明项里。
            EditorToolbarResetMenu(form: .menuBar, scope: L10n.t("不含宽度和「菜单栏歌词」开关"))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
    }

    /// 第二行:「字体」「行为」,跟第一行逐列对齐。按钮宽度是一行之内平分出来的,末尾补一颗第一行第三颗的
    /// 隐藏副本和 `EditorToolbarResetReserve`,两颗才跟上面的「布局」「内容」同宽;空位只留在最后。
    private var toolbarRow2: some View {
        HStack(spacing: 8) {
            // 图标同悬浮歌词工具栏的「字体」:都是"这行字本身长什么样"。
            toolbarButton(
                icon: "textformat",
                title: L10n.t("字体"),
                summary: fontSummary,
                target: .font
            )
            toolbarButton(
                icon: "switch.2",
                title: L10n.t("行为"),
                summary: behaviorSummary,
                target: .behavior
            )
            toolbarGhostButton(icon: "paintpalette", title: L10n.t("颜色"), summary: colorSummary)
            Spacer(minLength: 8)
            EditorToolbarResetReserve()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
    }

    /// 「布局」按钮摘要:宽度模式;放在菜单栏正中时报「菜单栏正中」顶替(那时宽度模式管不到)。
    private var layoutSummary: String {
        MenuBarPlacementRow.centerInUse(settings)
            ? MenuBarPlacementRow.label(for: .screenCenter) : settings.menuBarLyricsWidthMode.displayName
    }

    /// 「内容」按钮摘要:显示内容;显示歌词且副行**非默认**时再追加副行那一档(「歌词 · 译文」,不显示时报「无副行」)——
    /// 默认那一档是多数人的状态,无条件报出来是恒定噪声(灵动岛「歌词行」摘要同一条规则)。不带「副行 ·」前缀:三截在默认窗宽下
    /// 就会把档名截掉。歌词旁的图标不报:它在预览上一眼就看得见。
    private var contentSummary: String {
        var parts = [MenuBarContentRow.label(for: settings.menuBarLyricsContent)]
        let choice = settings.menuBarSecondaryChoice
        if settings.menuBarLyricsContent == .lyrics,
           choice != MenuBarSecondaryChoice(secondary: AppSettings.defaultMenuBarSecondaryLine,
                                            inline: AppSettings.defaultMenuBarTranslationInline) {
            parts.append(choice == .off ? L10n.t("无副行") : choice.displayName)
        }
        return parts.joined(separator: " · ")
    }

    /// 「颜色」按钮摘要——两个候选都是**现成的**既有文案(卡拉OK开关自己的标题 / 颜色
    /// 重置按钮自己的标题),不新造描述句,理由同 `NotchEditorStage.lyricRowSummary` 那组
    /// "摘要复用现成 item 标题"的纪律。(标题随开关改名「卡拉OK效果」,宽度预算见
    /// toolbar 头注:比原「卡拉OK染色」等长,不用重量。)
    private var colorSummary: String {
        if settings.menuBarLyricsRainbow { return L10n.t("彩虹") }
        return settings.menuBarLyricsKaraoke ? L10n.t("卡拉OK效果") : L10n.t("跟随系统")
    }

    /// 「字体」按钮摘要:粗细档位显示名(跟下拉里的选项同一份文案)恒报;**只有偏离默认才追加**
    /// 字体族(跟随系统时不是用户的决定,报出来是恒定噪声,跟「布局」按钮摘要里副行那条同一个
    /// 判据)和字号(" Npt",副行开着时字号由行高推出、滑杆让位,见 `MenuBarFontSizeRow`,报出来
    /// 也是占预算)。副行本身归「内容」,在那颗按钮的摘要里报。
    private var fontSummary: String {
        var parts: [String] = []
        if !settings.menuBarLyricsFontFamily.isEmpty {
            parts.append(FontFamilyPicker.displayName(for: settings.menuBarLyricsFontFamily))
        }
        parts.append(settings.menuBarLyricsFontWeight.displayName)
        if settings.menuBarFontSizeApplies, settings.menuBarLyricsFontSize > 0 {
            parts.append(String(format: L10n.t("%@pt"), "\(Int(MenuBarMarqueeRenderer.font.pointSize))"))
        }
        return parts.joined(separator: " ")
    }

    /// 「行为」按钮摘要:几个开关里开着的那几个,全开 / 全关给一句概括(`SettingsToggleSummary`,跟另外
    /// 两段编辑台的「行为」按钮同一份归约)。
    private var behaviorSummary: String {
        SettingsToggleSummary.text([
            (title: L10n.t("悬停时显示播放控制"), isOn: settings.menuBarHoverShowsControls),
            (title: L10n.t("无歌词时显示歌名"), isOn: settings.menuBarShowsTitleWhenNoLyrics),
            (title: L10n.t("暂停时保留歌词"), isOn: settings.menuBarKeepsLyricsWhenPaused),
        ])
    }

    /// 浮层挂在按钮上往上弹(`arrowEdge: .top`),不往下压在预览上;高度封顶在按钮那一行上方的空间里,放不下时
    /// 在浮层里滚,不让系统翻下来(同另外几段编辑台,04 章决策 34、61)。
    private func toolbarButton(
        icon: String, title: String, summary: String, target: MenuBarSettingsGroup
    ) -> some View {
        Button {
            openToolbarPopover(target)
        } label: {
            EditorToolbarButtonLabel(icon: icon, title: title, summary: summary)
        }
        .editorToolbarButtonStyle()
        .popover(isPresented: popoverBinding(target), arrowEdge: .top) {
            target.popoverContent()
                .environment(\.settingsPopoverMaxHeight, popoverMaxHeight)
                .environment(\.settingsPopoverMaxWidth, popoverMaxWidth)
        }
    }

    /// 浮层高度上限 = 点开那一刻按钮那一行上沿到屏幕可用区顶的距离(见 toolbarButton)。
    @State private var popoverMaxHeight: CGFloat = SettingsPopoverMetrics.defaultMaxHeight
    /// 浮层最多多宽(`StageTopProbe.popoverMaxWidth`),给了才分列。
    @State private var popoverMaxWidth: CGFloat?
    /// 两行按钮各自上沿的测量点。「字体」「行为」在第二行,其余在第一行;挪了按钮要一起改 toolbarButton 里的取法。
    @State private var row1Probe = StageTopProbe()
    @State private var row2Probe = StageTopProbe()

    private func probeAnchor(_ probe: StageTopProbe) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(StageTopProbeView(probe: probe))
    }

    /// 第二行的对齐占位:跟 `toolbarButton` 同一份 label、同一套按钮样式,因此同宽;但不挂
    /// popover(同一份 `popover` 状态挂两处会让两个 NSPopover 抢同一个锚点)、不画、不进无障碍树。
    private func toolbarGhostButton(icon: String, title: String, summary: String) -> some View {
        Button {} label: {
            EditorToolbarButtonLabel(icon: icon, title: title, summary: summary)
        }
        .editorToolbarButtonStyle()
        .hidden()
        .accessibilityHidden(true)
    }

    private func popoverBinding(_ target: MenuBarSettingsGroup) -> Binding<Bool> {
        Binding(
            get: { popover == target },
            set: { shown in
                if shown { popover = target } else if popover == target { popover = nil }
            })
    }

    // MARK: - 宽度条

    /// 「最大宽度」——跟另外两段编辑台同一个理由单独钉一条常驻调整条,不藏进浮层:这是
    /// "调一下马上想看效果"的项。
    ///
    /// 浮在预览框那条通道里的宽度调整条。
    ///
    /// 用跟 `NotchEditorStage.widthBar` 一致的黑底胶囊样式,不用设置页原生行样式
    /// (`MenuBarWidthRow()`)——原生行样式在舞台那块近白底上跟页面里一条普通设置行
    /// 几乎无从区分,传达不出"这是预览框自己的控件"。
    ///
    /// 样式照 `NotchEditorStage.widthBar` 逐项抄:黑底胶囊 + 白色描边 + 投影、白色小号
    /// Slider、等宽读数。固定黑白**不跟深浅色模式走** —— 跟另外两条同一个理由,它压在
    /// 预览那块壁纸/材质合成出来的底上,语义色在浅色壁纸上会读不出来。
    ///
    /// **不要给这根 Slider 传 `step:`**。macOS 的 Slider 一旦有 step 就会画刻度线,
    /// 80...600 / step 10 是 52 个刻度、密到连成一条实线,看着像轨道下面平白多一条白杠
    /// (见 NotchEditorStage.widthBar 同款注释)。量化不必靠它:`setMenuBarLyricsWidth(fromSlider:)` 里
    /// 自己 round 到 10 的整数倍。
    private var stageWidthBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            Slider(value: Binding(
                get: { widthThrottle.value(or: Double(settings.menuBarLyricsWidth)) },
                set: { widthThrottle.update($0, commit: settings.setMenuBarLyricsWidth(fromSlider:)) }
            ), in: AppSettings.menuBarLyricsWidthRange,
               onEditingChanged: { widthThrottle.editingChanged($0, commit: settings.setMenuBarLyricsWidth(fromSlider:)) })
            .controlSize(.small)
            .tint(.white)
            .frame(width: 150)
            // Slider 自带键盘/VoiceOver 调节;显式给 value 是因为不给的话 VoiceOver 会把它
            // 读成百分比(同 NotchEditorStage.widthBar)。
            .accessibilityLabel(MenuBarWidthRow.title(settings))
            .accessibilityValue(widthValueText)
            StableReadout(text: widthValueText,
                          widest: String(format: L10n.t("%@pt"), "\(Int(AppSettings.menuBarLyricsWidthRange.upperBound))"))
                // 读数是滑杆的镜像,都进无障碍树会把同一个值读两遍。
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
    }

    private var widthValueText: String {
        String(format: L10n.t("%@pt"), "\(Int(widthThrottle.value(or: Double(settings.menuBarLyricsWidth))))")
    }
}

/// 「宽度 / 最大宽度」行(图标 + 滑杆 + 只读数字)——`MenuBarEditorStage.widthBar`(常驻)和
/// `MenuBarAllSettingsDrawer`(全量兜底)共用同一份,跟灵动岛"宽度调整条和抽屉里那条是
/// 同一份滑杆逻辑、只是外壳不同宿主"同一个模式。
///
/// 拖动中节流提交(`SliderCommitThrottle`):宽度每写一次,菜单栏这一面就按新宽度整首重新断句、重发歌词
/// (`LineLayoutBudgets` 订着它)。
struct MenuBarWidthRow: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var widthThrottle = SliderCommitThrottle()

    /// 滑杆的标题:固定宽度、不放菜单栏正中时它就是这一格的宽(「宽度」);自适应或放在正中时窗口跟着内容走,它是上限
    /// (「最大宽度」)。舞台宽度条的读屏名、菜单栏面板那根滑杆用同一个。
    static func title(_ settings: AppSettings) -> String {
        settings.menuBarLyricsWidthMode == .fixed && !MenuBarPlacementRow.centerInUse(settings)
            ? L10n.t("宽度") : L10n.t("最大宽度")
    }

    var body: some View {
        SettingsRow(icon: "arrow.left.and.right", title: Self.title(settings)) {
            HStack(spacing: 8) {
                // SteppedSlider 而不是原生带步长的构造器:后者会在轨道下面画一排刻度点
                // (「没有意义,不好看」),量化语义一模一样。
                SteppedSlider(value: Binding(
                    get: { widthThrottle.value(or: Double(settings.menuBarLyricsWidth)) },
                    set: { widthThrottle.update($0, commit: settings.setMenuBarLyricsWidth(fromSlider:)) }
                ), in: AppSettings.menuBarLyricsWidthRange, step: 10,
                   onEditingChanged: { widthThrottle.editingChanged($0, commit: settings.setMenuBarLyricsWidth(fromSlider:)) })
                .frame(width: 150)
                StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(widthThrottle.value(or: Double(settings.menuBarLyricsWidth))))"),
                              widest: StableReadout.points(AppSettings.menuBarLyricsWidthRange.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension MenuBarLyricsWidthMode {
    var displayName: String {
        switch self {
        case .fixed: return L10n.t("固定")
        case .adaptive: return L10n.t("自适应")
        }
    }
}

extension MenuBarLyricsIconPosition {
    /// 三个选项名直接复用灵动岛「歌词行 → 封面位置」那组现成词条(不显示/左/右)——
    /// 那也是一个"要不要显示、显示在哪一侧"的三选一,语义逐字相同,没必要另造一套说法。
    var displayName: String {
        switch self {
        case .off: return L10n.t("不显示")
        case .leading: return L10n.t("左")
        case .trailing: return L10n.t("右")
        }
    }
}

/// 「歌词旁的图标」行—— 在歌词那一格的最左或最右放一枚菜单栏图标,图标上的
/// 染色从下往上涨,表示当前这首歌的播放进度。"仿照酷狗菜单栏歌词"加的。
///
/// 控件用**系统** `.pickerStyle(.segmented)`,不是手搓那个 `LyricsAlignmentSegmentedControl`。
/// 那个手搓件存在的理由是 `NSSegmentedControl` 会按**当前选中段的文字**重新量宽度、于是
/// "选了哪个选项控件整体就多宽"(为此修过三轮,见它的头注);这里三个标签是 3/1/1 个字
/// (英文 Nothing/Left/Right),差得比「左对齐/居中/右对齐」小得多,而且它上面那一行
/// 「宽度模式」用的就是系统 segmented picker —— 同一个浮层里两行控件长得不一样反而更怪。
/// (selftest 还有一条机械闸钉住手搓对齐控件只许有两份,复制第三份本来也过不了。)
struct MenuBarLyricsIconRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            iconRow
            // 图标长什么样(哪款图标或专辑封面)在 通用 ›「菜单栏图标」设,这里只给一个跳过去的入口:
            // 那枚图标没在显示歌词时也在(菜单栏歌词关着时只剩它),设置留在一处,不在这里再放一份开关。
            SettingsSubRow(title: L10n.t("图标样式")) {
                Button {
                    SettingsSearchRouter.shared.revealEntry(titleKey: "菜单栏图标", alsoHighlighting: ["App 图标", "专辑封面"])
                } label: {
                    HStack(spacing: 3) {
                        Text(styleSummary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.link)
            }
        }
    }

    /// 用着封面时报「专辑封面」,否则报所选那款的名字(同 通用 页卡头)。
    private var styleSummary: String {
        settings.menuBarIconShowsArtwork ? L10n.t("专辑封面") : settings.menuBarIconStyle.displayName
    }

    private var iconRow: some View {
        SettingsRow(
            icon: "chart.bar.fill",
            title: L10n.t("歌词旁的图标"),
            help: L10n.t("图标自下而上填充以表示播放进度，颜色取自「颜色」组")
        ) {
            SettingsPillSegmentedControl(
                selection: $settings.menuBarLyricsIconPosition,
                options: MenuBarLyricsIconPosition.allCases,
                label: { position in
                    switch position {
                    case .off: return L10n.t("不显示")
                    case .leading: return L10n.t("左侧")
                    case .trailing: return L10n.t("右侧")
                    }
                }
            )
        }
    }
}

/// 「悬停时显示播放控制」行—— 鼠标停在菜单栏歌词上时,歌词收掉、换成上一首、播放/暂停、下一首三个键。仿酷狗菜单栏。
/// 暂停后收起成图标、格子窄到放不下三个键时不换;点三个键以外的地方照常开面板(06 章)。
///
/// 这是个**行为**开关。~09-07 它寄住在「布局」浮层里(第一行工具栏的横向预算已经用尽,
/// 不值得为一个开关新开第四个入口;当时写着"真要再来第二个行为开关,那时候一起拆一个「行为」
/// 浮层出来")—— 第二个(「无歌词时显示歌名」)09-04 就来了,按"不要这一个那一个"
/// 的要求拆出了工具栏的「行为」浮层(`MenuBarBehaviorPopover`),两项都搬了过去。
///
/// 在「重置 ▾」范围内("这部分所有配置都改为默认,除了宽度"),见
/// `MenuBarStyleDefaults`。
struct MenuBarHoverControlsTile: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsToggleTile(
            icon: "playpause.circle",
            title: L10n.t("悬停时显示播放控制"),
            help: L10n.t("指针移到歌词上时显示上一首、播放/暂停、下一首按钮"),
            isOn: $settings.menuBarHoverShowsControls)
    }
}

/// 「无歌词时显示歌名」小块。跟上面「悬停时显示播放控制」同住「行为」浮层
/// 与「全部设置」抽屉「行为」组(前两项都在「布局」里):它管的也是"这一格在什么状态下
/// 显示什么",不是样式。判据在 Core
/// (`MenuBarSlotPolicy.displayText`)。三条边界(暂停仍缩回 / 广告不显示 / 歌词一到就换)写在 06 章,help 只说做什么。
/// 进「重置 ▾」——漏过两项被用户当场看出来,见 `MenuBarStyleDefaults` 头注。
struct MenuBarTitleFallbackTile: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsToggleTile(
            icon: "music.note.list",
            title: L10n.t("无歌词时显示歌名"),
            help: L10n.t("歌曲无歌词或仍在搜索时，在歌词位置显示歌名"),
            isOn: $settings.menuBarShowsTitleWhenNoLyrics)
    }
}

/// 「暂停时保留歌词」小块,同住「行为」浮层与抽屉「行为」组。暂停时这一格停在当前这一句、不收回图标;
/// 「♪ 歌名」兜底和「显示内容」选歌名时照旧收回。判据在 Core 的 `MenuBarSlotPolicy.displayText`,边界写在 06 章。
/// 进「重置 ▾」。
struct MenuBarKeepLyricsWhenPausedTile: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsToggleTile(
            icon: "pause.circle",
            title: L10n.t("暂停时保留歌词"),
            help: L10n.t("暂停时停在当前这一句，不收起为图标"),
            isOn: $settings.menuBarKeepsLyricsWhenPaused)
    }
}

// MARK: - 恢复默认

/// 「重置」按钮的动作本体——把工具栏五个浮层(布局 / 内容 / 颜色 / 字体 / 行为)里的**每一项**恢复默认。
///
/// **只排除两样**("这里的重置需要把这部分所有配置都改为默认,除了宽度"):
///  - `menuBarLyricsWidth`(最大宽度)—— 留;它也是唯一一项常驻在舞台上、不在
///    任何浮层里的设置,排除它跟"重置四个浮层"这个范围自洽;
///  - `showLyricsInMenuBar`(总开关)—— 它不在工具栏管辖范围内(单独一张卡在编辑台下面),
///    而且一颗样式重置按钮顺手把整个功能关掉是危险且反直觉的。两个排除跟悬浮歌词/灵动岛
///    那两颗「重置」的取舍一致,菜单里那句"不含宽度和「菜单栏歌词」开关"说的就是这两样。
///
/// **新增设置项时记得同步加进来**:这个函数漏一项不会报错,表现是"点了重置有一项没变",
/// 用户很难判断是漏了还是本来就不该变。就漏过两项(歌词旁的图标、悬停显示播放
/// 控制)——它们加进「布局」浮层时没同步这里,被用户当场看出来。
/// 默认值只在 `AppSettings.defaultMenuBarXxx` 里出现一次,`AppSettings.init()` 的 fallback
/// 和这里读的是同一份常量。
@MainActor
enum MenuBarStyleDefaults {
    /// `StyleResetUndo` 撤销时放回的各项,跟下面恢复的逐项对上。
    static let resetFields: [StyleResetField] = [
        .init(\.menuBarLyricsWidthMode), .init(\.menuBarLyricsAlignment), .init(\.menuBarLyricsPlacement),
        .init(\.menuBarCenterScreen), .init(\.menuBarLyricsContent), .init(\.menuBarSecondaryLine),
        .init(\.menuBarTranslationInline), .init(\.menuBarSecondaryFallback), .init(\.menuBarLyricsIconPosition),
        .init(\.menuBarLyricsKaraoke), .init(\.menuBarLyricsTextColorHex), .init(\.menuBarLyricsFillColorHex),
        .init(\.menuBarLyricsRainbow), .init(\.menuBarLyricsFontFamily), .init(\.menuBarLyricsFontWeight),
        .init(\.menuBarLyricsFontSize), .init(\.menuBarHoverShowsControls), .init(\.menuBarShowsTitleWhenNoLyrics),
        .init(\.menuBarKeepsLyricsWhenPaused),
    ]

    static func restoreDefaults() {
        let settings = AppSettings.shared
        // 「布局」浮层
        settings.menuBarLyricsWidthMode = AppSettings.defaultMenuBarLyricsWidthMode
        settings.menuBarLyricsAlignment = AppSettings.defaultMenuBarLyricsAlignment
        settings.menuBarLyricsPlacement = AppSettings.defaultMenuBarLyricsPlacement
        settings.menuBarCenterScreen = AppSettings.defaultMenuBarCenterScreen
        // 「内容」浮层
        settings.menuBarLyricsContent = AppSettings.defaultMenuBarLyricsContent
        settings.menuBarSecondaryLine = AppSettings.defaultMenuBarSecondaryLine
        settings.menuBarTranslationInline = AppSettings.defaultMenuBarTranslationInline
        settings.menuBarSecondaryFallback = AppSettings.defaultMenuBarSecondaryFallback
        settings.menuBarLyricsIconPosition = AppSettings.defaultMenuBarLyricsIconPosition
        // 「颜色」浮层
        settings.menuBarLyricsKaraoke = AppSettings.defaultMenuBarLyricsKaraoke
        settings.menuBarLyricsTextColorHex = AppSettings.defaultMenuBarLyricsTextColorHex
        settings.menuBarLyricsFillColorHex = AppSettings.defaultMenuBarLyricsFillColorHex
        settings.menuBarLyricsRainbow = false
        // 「字体」浮层
        settings.menuBarLyricsFontFamily = AppSettings.defaultMenuBarLyricsFontFamily
        settings.menuBarLyricsFontWeight = AppSettings.defaultMenuBarLyricsFontWeight
        settings.menuBarLyricsFontSize = AppSettings.defaultMenuBarLyricsFontSize
        // 「行为」浮层(从「布局」拆出来)
        settings.menuBarHoverShowsControls = AppSettings.defaultMenuBarHoverShowsControls
        settings.menuBarShowsTitleWhenNoLyrics = AppSettings.defaultMenuBarShowsTitleWhenNoLyrics
        settings.menuBarKeepsLyricsWhenPaused = AppSettings.defaultMenuBarKeepsLyricsWhenPaused
    }
}

// MARK: - 「布局」浮层

/// 「布局」组的行(浮层与抽屉同一份):歌词位置 →(放在正中时)屏幕 →(用不上正中时)宽度模式与对齐方式。
/// 都是"这一格放在哪、多宽"。
struct MenuBarLayoutRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.settingsInPopover) private var inPopover

    // 浮层里位置一框、屏幕和宽度模式一框,一列放不下时可以排到不同列(`SettingsRowGroupStack` 分列,14 章决策 248);抽屉里一框。
    var body: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup { MenuBarPlacementRow() }
                SettingsRowGroup { VStack(spacing: 0) { detailRows } }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    MenuBarPlacementRow()
                    CardDivider()
                    detailRows
                }
            }
        }
    }

    @ViewBuilder private var detailRows: some View {
        if settings.menuBarLyricsPlacement == .screenCenter {
            MenuBarCenterScreenRow()
            if !MenuBarPlacementRow.centerInUse(settings) { CardDivider() }
        }
        // 放在菜单栏正中时窗口宽跟着内容走、恒居中,宽度模式与对齐方式管不到;用不上正中(菜单栏不常驻)时
        // 歌词还在图标那一格,照常显示。选了正中就有屏幕那一行,不选就有这一行,所以上面那条分隔线下面总有一行。
        if !MenuBarPlacementRow.centerInUse(settings) {
            MenuBarWidthModeRow()
        }
    }
}

/// 「内容」组的行(浮层与抽屉同一份):显示内容 → 副行 → 歌词旁的图标,都是"格子里显示什么"。「副行」管排几行,
/// 也让「字号」失效,这件事由「字号」那一行自己说(`MenuBarFontSizeRow`)。
struct MenuBarContentRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.settingsInPopover) private var inPopover

    // 浮层里歌词那几行一框、图标一框,一列放不下时可以排到不同列(同 `MenuBarLayoutRows`);抽屉里一框。
    var body: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup { VStack(spacing: 0) { lineRows } }
                SettingsRowGroup { MenuBarLyricsIconRow() }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    lineRows
                    CardDivider()
                    MenuBarLyricsIconRow()
                }
            }
        }
    }

    @ViewBuilder private var lineRows: some View {
        MenuBarContentRow()
        // 显示歌名时没有歌词句,副行无从谈起。
        if settings.menuBarLyricsContent == .lyrics {
            CardDivider()
            MenuBarSecondaryLineRow()
        }
        // 两行的译文 / 读音才会整首没有;同一行译文没有译文时本来就只显示原文(06 章决策 105)。
        if settings.menuBarShowsSecondaryFallback {
            CardDivider()
            LyricSecondaryFallbackRow(secondary: settings.menuBarSecondaryLine,
                                      selection: $settings.menuBarSecondaryFallback)
        }
    }
}

/// 「显示内容」行 —— 菜单栏那一格显示歌词、歌名,还是「歌名 — 歌手」(见 MenuBarLyricsContent)。
/// 四档用下拉(同面板快捷设置那一行):四档胶囊在 470 宽的浮层里放不下英文等语言,标题会被挤没。
struct MenuBarContentRow: View {
    @ObservedObject private var settings = AppSettings.shared

    static func label(for content: MenuBarLyricsContent) -> String {
        switch content {
        case .lyrics: return L10n.t("歌词")
        case .translation: return L10n.t("译文")
        case .title: return L10n.t("歌名")
        case .titleArtist: return L10n.t("歌名和歌手")
        }
    }

    var body: some View {
        SettingsRow(
            icon: "text.quote",
            title: L10n.t("显示内容"),
            help: settings.menuBarLyricsContent == .translation
                ? L10n.t("显示每一句的译文，没有译文的句子显示原文")
                : L10n.t("歌名、歌名和歌手：不随歌词切换，暂停时仍收起为图标")
        ) {
            SettingsGlassMenuPicker(
                selection: $settings.menuBarLyricsContent,
                options: MenuBarLyricsContent.allCases,
                label: Self.label(for:),
                compact: true
            )
        }
    }
}

/// 「布局」浮层 —— 内容就是 `MenuBarLayoutRows`。宽 470 是估的、宁宽勿窄:`SettingsRow` 的尾部控件
/// `.fixedSize()` 之后容器一窄,SwiftUI 把亏空全摊给标题,标题被压没只剩一个 "?"(量法见 `MenuBarWidthModeRow` 头注)。
struct MenuBarLayoutPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("布局"), width: 470) {
            MenuBarLayoutRows()
        }
    }
}

/// 「内容」浮层 —— 内容就是 `MenuBarContentRows`。宽度同「布局」浮层。
struct MenuBarContentPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("内容"), width: 470) {
            MenuBarContentRows()
        }
    }
}

/// 「行为」组的行(从「布局」拆出来;浮层与抽屉同一份):悬停时显示播放控制 / 无歌词时显示歌名。
/// 两项都是"这一格在什么状态下显示什么",不是样式 —— 跟另外两段编辑台的「行为」入口同一条判据。
struct MenuBarBehaviorRows: View {
    var body: some View {
        SettingsTileGrid(columns: 2) {
            MenuBarHoverControlsTile()
            MenuBarTitleFallbackTile()
            MenuBarKeepLyricsWhenPausedTile()
        }
    }
}

/// 工具栏「行为」浮层。
///
/// 三颗开关按两列小块排。宽 500:一格约 237pt,中文标题(8 字 + ⓘ + 开关)一行放得下;420 时一格 197pt,中文也折成两行。
struct MenuBarBehaviorPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("行为"), width: 500) {
            MenuBarBehaviorRows()
        }
    }
}

/// 「宽度模式」行——文案/help 一字不改自旧 `menuBarCard`。单独抽成一个 View 是因为浮层和
/// 「全部设置」抽屉都要渲染这一行,只留一份实现。
///
/// **两处要注意**:
///   ① 这一行(以及「颜色」那三行)在浮层/抽屉里是**顶层**设置项,不是挂在某个「主行」
///      下面的从属选项,所以用 `SettingsRow(icon:)` 不用 `SettingsSubRow`——后者标题左边
///      带一条"子项"竖线,是给真正的主从关系准备的(标题缩进到跟主行标题同一列),这里
///      没有主行可对齐,套上去就是多余的装饰。跟 `NotchBehaviorItem`/`NotchBehaviorToggleRow`
///      那套"每项一个图标、不用竖线"的既有惯例对齐,也跟「全部设置」抽屉里已经在用
///      `SettingsRow` 的「最大宽度」行取得一致。
///   ② 浮层宽度 280 是**没有离屏量过、凭感觉给的数**,而这一行的分段选择器
///      `.fixedSize()` 不肯让步——`SettingsRow`/`SettingsSubRow` 的尾部控件一旦
///      `.fixedSize()`、又赶上容器太窄,SwiftUI 会把全部宽度亏空摊给**标题**那一侧
///      (这条坑两个组件自己的文档注释都写着,「我的配色主题」内联命名行就是
///      同一个坑),表现正是对拍里"宽度模式"标题被压没、只剩一个"?"图标孤零零杵在
///      左边。离屏 `NSHostingView.fittingSize` 实测这一行(图标+标题+"?"+分段选择器)
///      需要中文 370.0pt / 英文 414.0pt,于是把浮层宽度改成 430——不能再凭感觉调,
///      这条教训之前在 05-notch.md 里给别的浮层记过一次,这次轮到自己踩。
struct MenuBarWidthModeRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "arrow.left.and.right.circle",
            title: L10n.t("宽度模式"),
            // 这行 help **只描述两种模式各自的最终效果,不给建议**(用户:
            // "这里只需要说明最终的效果是什么就好,不需要说不建议")。原文里的
            // 「自适应（不建议）」、「想稳定就用固定」以及那整段机制解释都去掉了。
            //
            // 被删掉的那段机制是实测结论、别当废话丢了,搬到这里存着:自适应下**每换一句
            // 都要重建菜单栏这一项**,而系统只在项出生那一刻给邻居排位,重建太密时邻居
            // 图标会停在旧位置(错位、闪动),左键面板也可能被挤掉。UI 上现在只保留它的
            // **可见结果**(宽度随句变、旁边图标跟着挪)——那是"效果";成因和"别用"属于
            // 判断,不进这行字。
            help: L10n.t("固定：所有歌曲使用设定的宽度\n自适应：按每首歌曲的歌词确定宽度，不超过设定宽度")
        ) {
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
        // 「对齐方式」两种宽度模式都有:自适应的格子从整首的起步宽度起、同一首里不回缩,短句在格里同样有空位
        // (`MenuBarScrollingLabel.restingAlignment`)。跟这一行一起只在不放菜单栏正中时出现(正中恒居中)。
        CardDivider()
        MenuBarAlignmentRow()
    }
}

/// 「歌词位置」行 —— 菜单栏歌词放在状态栏图标那一格,还是菜单栏正中(见 MenuBarLyricsPlacement)。
/// 选了正中时,这一刻用不上(所选的屏没有常驻菜单栏)或没有辅助功能权限(读不到两侧、让不开)就在行里说一句。
struct MenuBarPlacementRow: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permission = AccessibilityPermission.shared
    @ObservedObject private var fit = MenuBarStatusItem.shared.fitStatus

    /// 放正中这一档此刻真的在用(选了、也有能用的屏)。
    static func centerInUse(_ settings: AppSettings) -> Bool {
        settings.menuBarLyricsPlacement == .screenCenter && !MenuBarCenterLyrics.targetScreens().isEmpty
    }

    static func label(for placement: MenuBarLyricsPlacement) -> String {
        switch placement {
        case .statusItem: return L10n.t("图标旁")
        case .screenCenter: return L10n.t("菜单栏正中")
        }
    }

    /// 选了正中、但这一刻用不上的原因:所选的屏都没有常驻菜单栏(自动隐藏、关了「显示器具有单独的空间」时的副屏)。
    private var unavailableNote: String? {
        guard settings.menuBarLyricsPlacement == .screenCenter, MenuBarCenterLyrics.targetScreens().isEmpty else { return nil }
        return L10n.t("所选屏幕没有常驻的菜单栏，歌词仍显示在图标旁")
    }

    /// 选了图标旁、那一格收窄过仍被系统藏掉,此刻只留图标(06 章决策 114)。
    private var withdrawnNote: String? {
        guard settings.menuBarLyricsPlacement == .statusItem, fit.lyricsWithdrawn else { return nil }
        return L10n.t("菜单栏右侧放不下歌词")
    }

    /// 橙字下面那句怎么腾地方:状态栏项的位置只能由用户按住 ⌘ 拖(代码定不了);macOS 26 起系统设置的「菜单栏」里
    /// 还能藏掉别家的图标。只给文字,不放按钮。
    private var withdrawnHint: AnyView? {
        guard withdrawnNote != nil else { return nil }
        let hint: String
        if #available(macOS 26.0, *) {
            hint = L10n.t("按住 ⌘ 拖动可调整菜单栏图标的顺序，或在系统设置中隐藏部分图标")
        } else {
            hint = L10n.t("按住 ⌘ 拖动可调整菜单栏图标的顺序")
        }
        return AnyView(Text(hint)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true))
    }

    private var permissionNote: String {
        permission.trusted ? L10n.t("仅获授权访问部分 App，可能会盖住 App 菜单") : L10n.t("未获得「辅助功能」权限，可能会盖住 App 菜单")
    }

    private var needsPermission: Bool { Self.centerInUse(settings) && !permission.coversAllApps }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(
                icon: "menubar.rectangle",
                title: L10n.t("歌词位置"),
                subtitle: unavailableNote ?? withdrawnNote
                    ?? (needsPermission ? permissionNote : nil),
                help: L10n.t("菜单栏正中：歌词显示在菜单栏中间，避开 App 菜单、右侧图标和刘海"),
                subtitleTint: withdrawnNote != nil || (needsPermission && unavailableNote == nil) ? .orange : nil,
                footer: withdrawnHint
            ) {
                SettingsPillSegmentedControl(
                    selection: $settings.menuBarLyricsPlacement,
                    options: MenuBarLyricsPlacement.allCases,
                    label: Self.label(for:)
                )
            }
            if needsPermission && unavailableNote == nil {
                Button(permission.actionTitle) { permission.handleAction(.everything) }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                    .padding(.leading, SettingsRowMetrics.horizontalPadding + SettingsRowMetrics.iconWidth
                             + SettingsRowMetrics.iconTextSpacing)
                    .padding(.bottom, 8)
            }
        }
        .onAppear { permission.refresh() }
    }
}

/// 「显示在」行 —— 「菜单栏正中」放哪几块屏:全部屏幕 / 自动 / 指定某块屏(选项排法同灵动岛的
/// `NotchScreenSettingsRows`)。只在选了「菜单栏正中」时出现:图标旁那一格由系统在每块屏的菜单栏上各放一份,管不了。
struct MenuBarCenterScreenRow: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 选项来源的快照:插拔显示器时 SwiftUI 不会因为全局数组变了就重算 body,靠下面那条通知刷新。
    @State private var availableScreens: [NSScreen] = NSScreen.screens

    /// 全部屏幕、自动、接着的每块屏;存着的那块屏现在没接着时补一项「已断开的屏幕」,不然没有一项是选中的。
    private var options: [(tag: String, name: String)] {
        var out: [(tag: String, name: String)] = [
            (AppSettings.menuBarCenterAllScreens, L10n.t("全部屏幕")),
            (AppSettings.menuBarCenterAutoScreen, L10n.t("自动")),
        ]
        for screen in availableScreens {
            if let id = ScreenIdentity.id(of: screen) { out.append((id, screen.localizedName)) }
        }
        let current = settings.menuBarCenterScreen
        if !out.contains(where: { $0.tag == current }) {
            out.append((current, L10n.t("已断开的屏幕")))
        }
        return out
    }

    var body: some View {
        SettingsRow(
            icon: "display",
            title: L10n.t("显示在"),
            help: L10n.t("「全部屏幕」在每块屏幕的菜单栏上各显示一份；「自动」优先主屏幕；指定的屏幕断开时按「自动」显示")
        ) {
            let options = options
            SettingsGlassMenuPicker(
                selection: $settings.menuBarCenterScreen,
                options: options.map(\.tag),
                label: { tag in options.first { $0.tag == tag }?.name ?? "" },
                compact: true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            availableScreens = NSScreen.screens
        }
    }
}

/// 「对齐模式」行 —— 固定宽度那一格里,装得下的短句靠哪边。
struct MenuBarAlignmentRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "text.alignleft",
            // 用「对齐方式」而不是「对齐模式」:悬浮歌词那个同名设置就叫「对齐方式」
            // (OverlayStyleSettingsRows),统一措辞正是为了"和软件其他地方对齐"。
            // 顺带复用已有词条(含 Left/Center/Right 三个选项名)。
            title: L10n.t("对齐方式"),
            help: L10n.t("仅作用于能完整显示的句子")
        ) {
            // 跟灵动岛「对齐方式」共用同一个控件(搬到 UI/
            // LyricsAlignmentSegmentedControl.swift,原来长在这个文件里)。
            LyricsAlignmentSegmentedControl(selection: $settings.menuBarLyricsAlignment,
                                            options: LyricsRestingAlignment.menuBarOptions)
        }
    }
}

// MARK: - 「颜色」浮层

/// 「颜色」浮层:只放三行颜色。「粗细」先放在这里头一行、几分钟后按
/// 挪成工具栏第三个入口(`MenuBarFontPopover`),这里不再混进非颜色的项。
struct MenuBarColorPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("颜色"), width: 360) {
            MenuBarColorRows()
        }
    }
}

/// 「字体」组的行(浮层与抽屉同一份):「字体」(字体族)+「粗细」+「字号」,跟灵动岛
/// `NotchFontSettingsRows` 同一个三件套、同一个顺序。「副行」曾放在这一组第三行(它让字号失效,
/// 当时想让因果同屏),搬去「布局」—— 它首先是"排几行"的版面问题;因果同屏改由「字号」那一行
/// 自己交代(副行开着时尾部写「由副行决定」)。
///
/// 字体族这一行**可选自定义字体**,不再只跟随系统菜单栏(06 章里"字体族继续跟随系统菜单栏"
/// 那条已不成立;代价是跟隔壁时钟/电量等系统菜单项的字体不一定搭,选了就是接受这份不一致)。
/// 控件直接复用 `FontFamilyPicker`(跟悬浮歌词「字体」浮层、灵动岛「字体」浮层同一个组件、
/// 同一条"空串 = 跟随系统"规则),渲染侧的接线在 `MenuBarMarqueeRenderer`(见其头注)。
struct MenuBarFontRows: View {
    @Environment(\.settingsInPopover) private var inPopover

    // 浮层里字号单独一框,一列放不下时可以排到别的列(`SettingsRowGroupStack` 分列,14 章决策 248);抽屉里一框。
    var body: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup {
                    VStack(spacing: 0) {
                        MenuBarFontFamilyRow()
                        CardDivider()
                        MenuBarFontWeightRow()
                    }
                }
                SettingsRowGroup { MenuBarFontSizeRow() }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    MenuBarFontFamilyRow()
                    CardDivider()
                    MenuBarFontWeightRow()
                    CardDivider()
                    MenuBarFontSizeRow()
                }
            }
        }
    }
}

/// 「字体」行(字体族):跟悬浮歌词/灵动岛那两行完全一致的控件与语义,只是各存各的键
/// (`menuBarLyricsFontFamily`)。标题同样叫「字体」——这个词在这里指"字体族"这一件具体的事,
/// 跟外层浮层/抽屉分组标题也叫「字体」(指"字体这一整组样式")不是同一层级的重名,灵动岛那边
/// (`NotchFontSettingsRows`)已经是这个先例。
struct MenuBarFontFamilyRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(icon: "character", title: L10n.t("字体")) {
            FontFamilyPicker(selection: $settings.menuBarLyricsFontFamily)
        }
    }
}

/// 「字体」浮层:内容就是 `MenuBarFontRows`。
/// 宽度用 `SettingsPopoverShell` 的默认 380 —— 那正是悬浮歌词「字体」浮层(同样装着字号滑杆
/// 150 + 读数 46 那一行)量出来的值;字号这一行英文标题 Font Size 加滑杆比「颜色」的三行都宽,
/// 330 不够。真要收窄先按 `MenuBarWidthModeRow` 头注那条方法论量一次。
struct MenuBarFontPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("字体")) {
            MenuBarFontRows()
        }
    }
}

/// 「副行」行(用户在五档 HTML 对比里选 B 方案:主 10pt / 副 9pt)—— 主歌词下面
/// 再放一行,内容四选一(不显示 / 下一句 / 译文 / 罗马音),跟灵动岛「歌词行 → 副行」同一个枚举、同一套
/// 显示名(`LyricSecondaryLine.displayName`)、同一个控件形态(`Picker(.menu)`),只是各存各的键,默认不显示。
///
/// 放在「字体」浮层(它让字号失效,想让因果同屏);搬到「布局」—— 它首先是
/// "排几行"的版面问题,悬浮歌词的「双行显示」在「排版」、灵动岛的「副行」在「歌词行」,三个面取齐;
/// 字号那边的因果由 `MenuBarFontSizeRow` 自己交代(副行开着时尾部写「由副行决定」)。
/// 进「重置 ▾」(`MenuBarStyleDefaults`)。
struct MenuBarSecondaryLineRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "text.append",
            title: L10n.t("副行"),
            help: settings.menuBarSecondaryChoice == .translationInline
                ? L10n.t("译文接在原文后面，排成一行，「字号」照常生效")
                : L10n.t("在歌词下方增加一行；开启后两行字号固定，「字号」不生效")
        ) {
            SettingsGlassMenuPicker(
                selection: $settings.menuBarSecondaryChoice,
                options: MenuBarSecondaryChoice.allCases,
                label: \.displayName,
                compact: true
            )
            .fixedSize()
        }
    }
}

/// 「字号」行。滑杆显示的是**生效字号**(跟随系统时就是
/// 系统那格,本机 13),范围 `MenuBarMarqueeRenderer.fontSizeRange`(10…16,上限由状态栏项 22pt 高
/// 推出,见那边注释)。拖回系统字号那一格时**存 0**(跟随)而不是那个数字,这样没有单独的「跟随系统」
/// 按钮也保住了语义,浮层宽度也不用为多一颗按钮重量。
///
/// 用 `SteppedSlider` 而不是原生带 step 的 Slider,理由同悬浮歌词「字号」行:后者会在轨道下画一排
/// 刻度点。相等守卫同样不能省:拖动中每个鼠标事件都会调 set,量化后大量等值赋值照样广播
/// objectWillChange,菜单栏那边订阅着这个值、每次都会 refresh()。
struct MenuBarFontSizeRow: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 拖动中节流写设置,同别的字号滑杆(每写一次菜单栏歌词整条重排、设置页跟着重算)。
    @State private var throttle = SliderCommitThrottle()

    var body: some View {
        SettingsRow(
            icon: "textformat.size",
            title: L10n.t("字号"),
            help: L10n.t("默认跟随系统菜单栏字号")
        ) {
            // 副行开着时两行字号由行高推出(10 / 9pt,见 MenuBarLyricRows),滑杆翻了也没效果 —— ~07
            // 之间这一行是整行隐藏的;「副行」搬去「布局」浮层之后,这里再藏整行就成了"字号去哪了",
            // 改成行留着、尾部换一句灰字「由副行决定」指向原因(跟悬浮歌词「文字颜色」在跟随封面时的做法
            // 同款)。这是**值**的位置,不是可点的控件。
            if !settings.menuBarFontSizeApplies {
                Text(L10n.t("由副行决定"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    SteppedSlider(value: Binding(
                        get: { throttle.value(or: Double(MenuBarMarqueeRenderer.font.pointSize)) },
                        set: { throttle.update($0, commit: commitFontSize) }
                    ), in: Double(MenuBarMarqueeRenderer.fontSizeRange.lowerBound)...Double(MenuBarMarqueeRenderer.fontSizeRange.upperBound), step: 1,
                       onEditingChanged: { throttle.editingChanged($0, commit: commitFontSize) })
                        .frame(width: 150)
                    StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(throttle.value(or: Double(MenuBarMarqueeRenderer.font.pointSize))))"),
                                  widest: StableReadout.points(Double(MenuBarMarqueeRenderer.fontSizeRange.upperBound)), font: nil, minWidth: 46)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// 系统字号存 0(跟系统走);相等守卫,同一个值不再广播。
    private func commitFontSize(_ newValue: Double) {
        let range = MenuBarMarqueeRenderer.fontSizeRange
        let quantized = min(max(CGFloat(newValue.rounded()), range.lowerBound), range.upperBound)
        let stored: CGFloat = quantized == MenuBarMarqueeRenderer.systemPointSize ? 0 : quantized
        guard stored != settings.menuBarLyricsFontSize else { return }
        settings.menuBarLyricsFontSize = stored
    }
}

/// 「粗细」行:菜单栏歌词的字重。字体族 / 字号继续跟系统菜单栏 —— 06 章「字体跟随
/// 系统」那条决策只放开了粗细这一维(行高不变、中文不变宽,数据见 MenuBarMarqueeRenderer.font)。
///
/// 控件跟悬浮歌词那行(OverlayStyleSettingsRows「粗细」)完全一致:同一个六档枚举、同一套显示名、
/// 同样用下拉而不是分段 —— 六个中文标签分段放不下,而且两处形态一致比"菜单栏这边手搭分段"
/// 重要。标题复用「粗细」词条(不叫「字重」,理由见那边的注释)。`.fixedSize()` 同样不能省
/// (已知坑第 15 条:SettingsRow 的 HStack 均分剩余宽度,下拉会被压到截掉最长选项)。
struct MenuBarFontWeightRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        // 不带说明:「常规」就是系统菜单栏的默认字重,下拉里看得出来;中文只加粗不加宽这类排版细节在 06 章。
        SettingsRow(icon: "bold", title: L10n.t("粗细")) {
            SettingsGlassMenuPicker(
                selection: $settings.menuBarLyricsFontWeight,
                options: OverlayFontWeight.allCases,
                label: \.displayName,
                compact: true
            )
            .fixedSize()
        }
    }
}

/// 「颜色」组(浮层与抽屉共用同一份):卡拉OK效果、彩虹两行开关,下面「文字颜色 / 未唱颜色」+「已唱颜色」(条件显示),
/// 同一块行组、分隔线隔开,跟别的组一个样子。
///
/// 颜色两行用 `SettingsRow(icon:)` 不用 `SettingsSubRow`:它们是顶层设置项,不该带"子项"竖线(见 `MenuBarWidthModeRow`
/// 上面那条)。最宽一行离屏量过中文 288.0pt / 英文 308.0pt,框在浮层里两侧各缩 10pt,浮层宽 360。
struct MenuBarColorRows: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 两个色块画的是**菜单栏上**那个颜色,菜单栏由亮转暗时要跟着重画。
    @ObservedObject private var menuBarAppearance = MenuBarAppearanceStore.shared
    @Environment(\.settingsInPopover) private var inPopover

    // 浮层里两个开关一框、颜色几行一框,一列放不下时可以排到不同列(`SettingsRowGroupStack` 分列,14 章决策 248);抽屉里一框。
    var body: some View {
        Group {
            if inPopover {
                SettingsRowGroupStack {
                    SettingsRowGroup { VStack(spacing: 0) { toggleRows } }
                    if showsColorRows {
                        SettingsRowGroup { VStack(spacing: 0) { colorRows } }
                    }
                }
            } else {
                SettingsRowGroup {
                    VStack(spacing: 0) {
                        toggleRows
                        if showsColorRows {
                            CardDivider()
                            colorRows
                        }
                    }
                }
            }
        }
        .animation(.default, value: settings.menuBarLyricsRainbow)
    }

    // 彩虹时文字颜色、已唱颜色只管进度图标(和间奏三点),没开图标就藏起来。
    private var showsColorRows: Bool { !settings.menuBarLyricsRainbow || settings.menuBarLyricsIconPosition != .off }

    @ViewBuilder private var toggleRows: some View {
        SettingsRow(
            // 本仓面向用户的术语统一是**卡拉OK效果**:各展示面各一颗同名、同图标、同类说明的开关,别在某一面另起名字。
            //
            // 这颗就是菜单栏那一份,也是菜单栏(状态栏项 + 面板里那行歌词)逐字填色**唯一**的闸:
            // 引擎侧不再有决定"要不要用逐字数据"的全局开关,染不染色全在各展示面自己。
            icon: "sparkles",
            title: L10n.t("卡拉OK效果"),
            help: L10n.t("随演唱进度为已唱部分着色，仅在歌曲有逐字时间轴时生效")
        ) {
            SettingsSwitch(isOn: $settings.menuBarLyricsKaraoke)
        }
        CardDivider()
        SettingsRow(
            icon: "rainbow",
            title: L10n.t("彩虹"),
            help: L10n.t("歌词换成从左往右流动的彩虹，浅色菜单栏上自动压暗；打开菜单反白期间恢复系统颜色")
        ) {
            SettingsSwitch(isOn: $settings.menuBarLyricsRainbow)
        }
    }

    @ViewBuilder
    private var colorRows: some View {
        SettingsRow(
            // 图标跟着标题换,同悬浮歌词、歌词窗口那几行:文字颜色 `paintpalette`、未唱 `circle.lefthalf.filled`、
            // 已唱 `paintbrush.pointed`。
            icon: settings.menuBarLyricsKaraoke ? "circle.lefthalf.filled" : "paintpalette",
            // 标题跟着上面那个开关走,因为这一行管的范围**真的会变**:染色关着时它就是
            // 整条歌词的颜色(叫「未唱颜色」会莫名其妙——什么都不会被"唱到"),开着时
            // 它只管未唱到那半截。
            //
            // 两个都是既有说法:关态复用「文字颜色」(跟悬浮歌词那行同一个键,
            // OverlayStyleSettingsRows),开态用下面那行的对称说法。 正因为共用,
            // **别去改「文字颜色」那个键的值** —— 那会连带把悬浮歌词那一行也改掉。
            title: settings.menuBarLyricsKaraoke
                ? L10n.t("未唱颜色") : L10n.t("文字颜色"),
            help: L10n.t("未演唱部分的文字颜色。默认跟随系统：自动适配浅色 / 深色菜单栏，打开菜单时自动反白")
        ) {
            HStack(spacing: 8) {
                if !settings.menuBarLyricsTextColorHex.isEmpty {
                    Button(L10n.t("跟随系统")) { settings.menuBarLyricsTextColorHex = "" }
                }
                // 色块必须画**菜单栏上那个颜色**,不是设置窗口里解析出来的那个——
                // `labelColor` 是动态色,在浅色的设置窗口里求值就是黑,而菜单栏上
                // 实际显示的可能是白字。所以取值走
                // `MenuBarScrollingLabel.textColor`(跟真正渲染同一份口径)再
                // `resolved(in: 菜单栏的 appearance)` 定型。详见 MenuBarAppearanceStore。
                AppColorPicker(selection: Binding(
                    get: {
                        Color(nsColor: MenuBarScrollingLabel
                            .textColor(hex: settings.menuBarLyricsTextColorHex,
                                       highlighted: false)
                            .resolved(in: menuBarAppearance.appearance))
                    },
                    set: { settings.menuBarLyricsTextColorHex = $0.hexStringWithAlpha }
                ), supportsOpacity: false)
            }
        }
        // 显示条件加了后半句:这个色**还**是歌词旁那枚进度图标上"涨上来"
        // 那一截的颜色。只看卡拉OK染色开关的话,"染色关掉 + 图标开着"的用户会看不到这一行,
        // 却又确实被它影响 —— 一个在起作用、却在设置里找不到的颜色。
        if settings.menuBarLyricsKaraoke || settings.menuBarLyricsIconPosition != .off {
            CardDivider()
            SettingsRow(
                icon: "paintbrush.pointed",
                // 「染色颜色」→「已唱颜色」:原来那个词组自己打结("染色"已经含"色"),
                // 而且没说清染的是哪一半。它的 help 一直写着"已唱到部分的颜色" —— 标题
                // 直接用 help 里那句话,跟上面「未唱颜色」成对。
                title: L10n.t("已唱颜色"),
                help: L10n.t("已演唱部分的颜色，也用于歌词旁进度图标的已播放部分。默认跟随系统强调色（深色菜单栏下自动提亮）；自定义后按原色显示，不再自动提亮")
            ) {
                HStack(spacing: 8) {
                    if !settings.menuBarLyricsFillColorHex.isEmpty {
                        Button(L10n.t("跟随系统")) { settings.menuBarLyricsFillColorHex = "" }
                    }
                    // 同上一行:走渲染那份口径 + 按菜单栏的明暗定型。这一个还多一层
                    // ——「跟随系统」时深色菜单栏上要向白提亮四成,不这么取的话色块画的是
                    // 未提亮的原始强调色,跟菜单栏上看到的差一截。
                    AppColorPicker(selection: Binding(
                        get: {
                            Color(nsColor: MenuBarScrollingLabel
                                .fillColor(hex: settings.menuBarLyricsFillColorHex,
                                           darkMenuBar: menuBarAppearance.isDark)
                                .resolved(in: menuBarAppearance.appearance))
                        },
                        set: { settings.menuBarLyricsFillColorHex = $0.hexStringWithAlpha }
                    ), supportsOpacity: false)
                }
            }
        }
    }
}

// MARK: - 「全部设置」抽屉

/// 菜单栏歌词的「全部设置」抽屉。分组、顺序、标题跟工具栏五个入口一一对应(布局 → 内容 → 颜色 → 字体 → 最大宽度 → 行为
/// → 恢复默认;每一组调的是浮层背后同一份 `MenuBarXxxRows`),照着工具栏的记忆到抽屉里也找得到。「最大宽度」不属于
/// 任何一组(舞台上那条常驻调整条的兜底副本,跟灵动岛 / 悬浮歌词抽屉里的宽度滑杆同一个摆法)。「面板」是左键面板格子的
/// 排法(`MenuBarPanelLayoutRows`),工具栏没有对应入口,只在面板自己的编辑模式和这里改。
/// 默认折叠,理由同另外两个抽屉:键盘/VoiceOver 全量兜底通路,不是新配置项的收纳盒。
struct MenuBarAllSettingsDrawer: View {
    @State private var isExpanded = false
    /// 设置搜索命中了这个抽屉里的行时的"该展开了"信号(理由与写法同 `OverlayAllSettingsDrawer`)。
    @Environment(\.settingsSearchPendingDrawer) private var pendingSearchDrawer

    // 展开后一组一张卡(同另外几段的抽屉,14 章决策 83)。
    var body: some View {
        VStack(spacing: 14) {
            SettingsCard(cornerRadius: 18) {
                disclosureHeader
            }
            if isExpanded {
                SettingsGroupCard(title: L10n.t("布局")) { MenuBarLayoutRows() }
                SettingsGroupCard(title: L10n.t("内容")) { MenuBarContentRows() }
                SettingsGroupCard(title: L10n.t("颜色")) { MenuBarColorRows() }
                SettingsGroupCard(title: L10n.t("字体")) { MenuBarFontRows() }
                SettingsGroupCard(title: L10n.t("宽度")) {
                    SettingsRowGroup { MenuBarWidthRow() }
                }
                SettingsGroupCard(title: L10n.t("行为")) { MenuBarBehaviorRows() }
                SettingsGroupCard(title: L10n.t("面板")) { MenuBarPanelLayoutRows() }
                resetRow
            }
        }
        .onAppear { expandForSearchIfNeeded() }
        .onChange(of: pendingSearchDrawer) { _, _ in expandForSearchIfNeeded() }
    }

    private func expandForSearchIfNeeded() {
        guard pendingSearchDrawer == .menuBar else { return }
        if !isExpanded {
            withAnimation(.settingsCardReveal) { isExpanded = true }
        }
        SettingsSearchRouter.shared.consumeDrawer(.menuBar)
    }

    /// 「恢复默认」——抽屉里的兜底入口。
    ///
    /// 动作本体跟工具栏那颗「重置 ▾」是**同一个函数**(`MenuBarStyleDefaults.restoreDefaults()`)。
    /// 补这一行的理由、以及"两个入口的标题/副标题必须一字不差"这条,见灵动岛那份
    /// `NotchAllSettingsDrawer.resetRow`(SettingsView.swift)与悬浮歌词那份
    /// `OverlayAllSettingsDrawer.resetRow` —— 抽屉是键盘 / VoiceOver 的全量兜底通路,
    /// 工具栏那颗是 SwiftUI `Menu`,不能只有它。
    /// 抽屉展开后单独一张卡,挂在各组卡最后。
    private var resetRow: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(
                icon: "arrow.uturn.backward",
                title: L10n.t("恢复默认"),
                subtitle: L10n.t("不含宽度和「菜单栏歌词」开关")
            ) {
                StyleResetRowButton(form: .menuBar)
            }
        }
    }

    private var disclosureHeader: some View {
        Button {
            withAnimation(.settingsCardReveal) { isExpanded.toggle() }
        } label: {
            HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                Text(L10n.t("全部设置"))
                    .font(.system(size: 13))
                Spacer(minLength: 12)
                if !isExpanded {
                    AllSettingsGroupNames([L10n.t("布局"), L10n.t("内容"), L10n.t("颜色"), L10n.t("字体"), L10n.t("宽度"), L10n.t("行为"),
                                           L10n.t("面板")])
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .accessibilityLabel(L10n.t("全部设置"))
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
        .accessibilityValue(isExpanded ? L10n.t("已展开") : L10n.t("已折叠"))
    }
}

/// 编辑台的五个浮层。工具栏的按钮和预览上的可点区域(`MenuBarPreviewBar`)弹的是同一份 `popoverContent()`。
enum MenuBarSettingsGroup: Equatable {
    case layout
    case content
    case color
    case font
    case behavior

    /// `debug/menubar-popover?open=` 认的名字。
    init?(debugName: String) {
        switch debugName.lowercased() {
        case "layout": self = .layout
        case "content": self = .content
        case "color": self = .color
        case "font": self = .font
        case "behavior": self = .behavior
        default: return nil
        }
    }

    /// 跟工具栏按钮的标题同一份文案。
    var title: String {
        switch self {
        case .layout: return L10n.t("布局")
        case .content: return L10n.t("内容")
        case .color: return L10n.t("颜色")
        case .font: return L10n.t("字体")
        case .behavior: return L10n.t("行为")
        }
    }

    @MainActor @ViewBuilder
    func popoverContent() -> some View {
        switch self {
        case .layout: MenuBarLayoutPopover()
        case .content: MenuBarContentPopover()
        case .color: MenuBarColorPopover()
        case .font: MenuBarFontPopover()
        case .behavior: MenuBarBehaviorPopover()
        }
    }
}
