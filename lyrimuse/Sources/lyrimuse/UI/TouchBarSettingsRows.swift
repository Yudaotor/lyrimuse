import LyrimuseCore
import SwiftUI

// 「歌词显示 › 触控栏」那一段的编辑台:预览上面两行工具栏(内容 / 颜色 + 「重置 ▾」,布局 / 行为,四个浮层),预览下面是总开关卡和
// 默认折叠的「全部设置」抽屉。浮层和抽屉装配同一份行视图(`TouchBarContentRows` / `TouchBarColorRows` / `TouchBarLayoutRows` /
// `TouchBarBehaviorRows`),四组的顺序和标题两边一致。组名、图标跟另外几个形态同一套:「颜色」管卡拉OK和文字颜色,对齐方式归「布局」。预览上点歌词那一格、封面、三键这些也能打开对应的浮层(`TouchBarPreviewStage`,弹的是同一份
// `TouchBarSettingsGroup.popoverContent`),工具栏照歌词窗口那一段摆在预览上面。

/// 工具栏的四个入口,也是抽屉里四组的顺序。
enum TouchBarSettingsGroup: CaseIterable {
    case content
    case color
    case layout
    case behavior

    var title: String {
        switch self {
        case .content: return L10n.t("内容")
        case .color: return L10n.t("颜色")
        case .layout: return L10n.t("布局")
        case .behavior: return L10n.t("行为")
        }
    }

    var icon: String {
        switch self {
        case .content: return "checklist"
        case .color: return "paintpalette"
        case .layout: return "rectangle.split.1x2"
        case .behavior: return "switch.2"
        }
    }
}

extension TouchBarSettingsGroup {
    /// 这一组的浮层:工具栏那颗按钮和预览上对应的那块可点区域(`TouchBarPreviewStage`)弹的是同一份。
    /// 浮层宽度按内容估、宁宽勿窄(`SettingsPopoverShell.width` 那条)。没离屏量过,要收紧先量。
    @MainActor @ViewBuilder
    func popoverContent() -> some View {
        switch self {
        case .content: SettingsPopoverShell(title: title, width: 520) { TouchBarContentRows() }
        case .color: SettingsPopoverShell(title: title, width: 520) { TouchBarColorRows() }
        // 「布局」对齐方式一行(四档胶囊分段)、四个开关两列小块、封面和三键的左 / 右下拉挂在小块里;「行为」三个开关两列。
        // 别排成一行三格:要 780 宽,浮层伸出设置窗口外。
        case .layout: SettingsPopoverShell(title: title, width: 680) { TouchBarLayoutRows() }
        case .behavior: SettingsPopoverShell(title: title, width: 580) { TouchBarBehaviorRows() }
        }
    }
}

// MARK: - 四组行视图

/// 「内容」组:副行 →(选了译文 / 读音时)无译文时 / 无读音时 → 字号。字号紧跟在副行下面:副行开着时两行的字号由
/// 触控栏的高定(14 / 11pt,见 `TouchBarLyricsStyle`),滑杆拨了也没效果,行留着、尾部换成一句灰字「由副行决定」
/// (同菜单栏「字号」那一行);「无译文时 / 无读音时」选了只显示歌词时,没有那一档的歌收成一行、用得上字号,滑杆照常显示
/// (`TouchBarLyricsStyle.fontSizeApplies`)。
struct TouchBarContentRows: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 拖动中节流写设置,同别的字号滑杆。
    @State private var fontSizeThrottle = SliderCommitThrottle()

    var body: some View {
        SettingsRowGroup {
            VStack(spacing: 0) {
                // 四选一同灵动岛 / 菜单栏的「副行」(同一个枚举、同一套显示名),各存各的键,默认「下一句」。
                // 说明同菜单栏「副行」那一句;两行的字号、主行不提前换句、副行放不下时怎么滚写在 17 章。
                SettingsRow(icon: "text.append", title: L10n.t("副行"),
                            help: L10n.t("在歌词下方增加一行；开启后两行字号固定，「字号」不生效")) {
                    SettingsGlassMenuPicker(
                        selection: $settings.touchBarSecondaryLine,
                        options: LyricSecondaryLine.allCases,
                        label: \.displayName,
                        compact: true
                    )
                    .fixedSize()
                }
                // 只有译文 / 读音会整首没有;这首一句都没有时换成下一句,或收成一行(17 章决策 58)。
                if settings.touchBarSecondaryLine.isPerLineText {
                    CardDivider()
                    LyricSecondaryFallbackRow(secondary: settings.touchBarSecondaryLine,
                                              selection: $settings.touchBarSecondaryFallback)
                }
                CardDivider()
                SettingsRow(icon: "textformat.size", title: L10n.t("字号")) {
                    if !TouchBarLyricsStyle.fontSizeApplies(secondary: settings.touchBarSecondaryLine,
                                                            fallback: settings.touchBarSecondaryFallback) {
                        Text(L10n.t("由副行决定"))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            SteppedSlider(value: Binding(
                                get: { fontSizeThrottle.value(or: TouchBarLyricsStyle.clampedFontSize(settings.touchBarLyricsFontSize)) },
                                set: { fontSizeThrottle.update($0, commit: commitFontSize) }
                            ), in: TouchBarLyricsStyle.fontSizeRange, step: 1,
                               onEditingChanged: { fontSizeThrottle.editingChanged($0, commit: commitFontSize) })
                            .frame(width: 150)
                            StableReadout(text: String(format: L10n.t("%@pt"),
                                                       "\(Int(fontSizeThrottle.value(or: TouchBarLyricsStyle.clampedFontSize(settings.touchBarLyricsFontSize))))"),
                                          widest: StableReadout.points(TouchBarLyricsStyle.fontSizeRange.upperBound), font: nil, minWidth: 46)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// 相等守卫:同一个值不再广播。
    private func commitFontSize(_ v: Double) {
        guard v != settings.touchBarLyricsFontSize else { return }
        settings.touchBarLyricsFontSize = v
    }
}

/// 「颜色」组:卡拉OK效果、文字颜色(白色 / 跟随封面 / 自定义 / 彩虹,自定义时挂色块;四档跟标题排不下一行时换到标题下面,17 章决策 57)、暗部亮度。底色恒黑,自选色照原色画,
/// 没唱到的部分和副行仍有亮度下限(17 章决策 30、51)。系统开了「减弱动态效果」时卡拉OK效果那一行多一句副标题,
/// 说明这时不逐字填色(17 章决策 43)。
struct TouchBarColorRows: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 拖动中节流写设置,同别的滑杆。
    @State private var dimThrottle = SliderCommitThrottle()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsRowGroup {
            VStack(spacing: 0) {
                SettingsRow(
                    icon: "sparkles",
                    title: L10n.t("卡拉OK效果"),
                    subtitle: reduceMotion ? L10n.t("系统已开启「减弱动态效果」，触控栏歌词不滚动、不逐字高亮") : nil,
                    help: L10n.t("逐字歌词随演唱逐字高亮；无逐字数据的歌曲整行高亮")
                ) {
                    SettingsSwitch(isOn: $settings.touchBarLyricsKaraoke)
                }
                CardDivider()
                SettingsRow(icon: "paintpalette", title: L10n.t("文字颜色"),
                            subtitle: settings.touchBarLyricsColorMode == .cover
                                ? L10n.t("歌词使用封面主色；无法获取时为白色") : nil,
                            trailingWrapsBelow: true) {
                    HStack(spacing: 8) {
                        SettingsGlassTabPicker(
                            selection: $settings.touchBarLyricsColorMode,
                            options: TouchBarLyricsColorMode.allCases,
                            label: \.displayName,
                            compact: true
                        )
                        .fixedSize()
                        if settings.touchBarLyricsColorMode == .custom {
                            AppColorPicker(selection: Binding(
                                get: {
                                    Color(nsColor: TouchBarLyricsCell.lyricColor(
                                        mode: .custom, coverAccent: nil, customHex: settings.touchBarLyricsColorHex))
                                },
                                set: { settings.touchBarLyricsColorHex = $0.hexStringWithAlpha }
                            ), supportsOpacity: false)
                        }
                    }
                }
                CardDivider()
                SettingsRow(icon: "sun.max", title: L10n.t("暗部亮度"),
                            subtitle: L10n.t("未唱部分与副行的亮度")) {
                    HStack(spacing: 8) {
                        SteppedSlider(value: Binding(
                            get: { dimThrottle.value(or: TouchBarLyricsStyle.clampedDimLevel(settings.touchBarLyricsDimLevel)) },
                            set: { dimThrottle.update($0, commit: commitDimLevel) }
                        ), in: TouchBarLyricsStyle.dimLevelRange, step: 0.05,
                           onEditingChanged: { dimThrottle.editingChanged($0, commit: commitDimLevel) })
                        .frame(width: 150)
                        StableReadout(text: "\(Int((dimThrottle.value(or: TouchBarLyricsStyle.clampedDimLevel(settings.touchBarLyricsDimLevel)) * 100).rounded()))%",
                                      widest: StableReadout.percent(TouchBarLyricsStyle.dimLevelRange.upperBound * 100), font: nil, minWidth: 46)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// 相等守卫:同一个值不再广播。
    private func commitDimLevel(_ v: Double) {
        guard v != settings.touchBarLyricsDimLevel else { return }
        settings.touchBarLyricsDimLevel = v
    }
}

/// 「布局」组:对齐方式,封面、播放控制各自显不显示、摆在歌词哪一边(`TouchBarSide`,两项各管各的,开着那一块才挂左 / 右下拉),
/// 「⋯」键,展开时隐藏功能栏(开着时多一块「隐藏收起键」),以及去系统设置里调功能栏的入口。
struct TouchBarLayoutRows: View {
    @ObservedObject private var settings = AppSettings.shared

    // 对齐方式单独一框(四档分段太宽,放不进小块),去系统设置那一行跟在它后面单独一框(排在最末时浮层分两列的位置要滚才看得到),
    // 再是几个开关两列小块(封面、三键开着时左 / 右下拉挂在那一块上)。说明都收进 ⓘ:往上弹的浮层只有按钮上方约 200pt,一行一个开关加副标题放不下。
    var body: some View {
        SettingsRowGroupStack {
            SettingsRowGroup {
                // 同灵动岛「对齐方式」那四档(含按对唱声部走的「自动」),说明文案也是同一条。
                SettingsRow(icon: "text.alignleft", title: L10n.t("对齐方式"),
                            help: L10n.t("仅作用于能完整显示的句子；「自动」按对唱声部对齐，合唱居中，无对唱信息时靠左")) {
                    LyricsAlignmentSegmentedControl(selection: $settings.touchBarLyricsAlignment,
                                                    options: LyricsRestingAlignment.notchOptions)
                }
            }
            SettingsRowGroup {
                // 右边那排是系统的功能栏,放哪些按钮由用户在系统设置里调,App 没有接口改。链接带 `TouchBarSettings` 锚点,
                // 直接弹出「触控栏设置…」那一层;不认这个锚点的系统停在「键盘」页,ⓘ 里写着往哪点。见 17 章决策 37。
                SettingsRow(icon: "keyboard", title: L10n.t("系统功能栏"),
                            help: L10n.t("触控栏右侧的亮度、音量等系统按键，可在「系统设置 › 键盘 › 触控栏设置…」中增减或调整顺序")) {
                    Button(L10n.t("打开系统设置")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?TouchBarSettings") {
                            ExternalOpener.open(url)
                        }
                    }
                    .buttonBorderShape(.capsule)
                }
            }
            SettingsTileGrid {
                SettingsToggleTile(icon: "photo", title: L10n.t("显示封面"), isOn: $settings.touchBarShowsArtwork) {
                    if settings.touchBarShowsArtwork {
                        TouchBarSidePicker(selection: $settings.touchBarArtworkSide)
                            .help(L10n.t("封面位置"))
                            .settingsSearchHighlight(title: L10n.t("封面位置"))
                    }
                }
                SettingsToggleTile(icon: "playpause.fill", title: L10n.t("显示播放控制"),
                                   help: L10n.t("上一首、播放/暂停、下一首和设置按钮"),
                                   isOn: $settings.touchBarShowsControls) {
                    if settings.touchBarShowsControls {
                        TouchBarSidePicker(selection: $settings.touchBarControlsSide)
                            .help(L10n.t("播放控制位置"))
                            .settingsSearchHighlight(title: L10n.t("播放控制位置"))
                    }
                }
                // 最右端那颗「⋯」键,点一下换成「更多」那一页(17 章决策 47)。
                SettingsToggleTile(icon: "ellipsis.circle", title: L10n.t("显示「更多」按钮"),
                                   help: L10n.t("点按后切换到播放进度、歌词校准、喜欢、随机/循环和音量；当前播放器不支持的项不显示"),
                                   isOn: $settings.touchBarShowsMoreKey)
                // 占满整条触控栏要连系统的功能栏一起收起,展开期间够不着亮度、音量;默认开(`AppSettings.defaultTouchBarHidesControlStrip`)。
                SettingsToggleTile(icon: "arrow.left.and.right", title: L10n.t("展开时隐藏功能栏"),
                                   help: L10n.t("歌词占满整条触控栏；需要调节亮度、音量等时，请先收起歌词"),
                                   isOn: $settings.touchBarHidesControlStrip)
                // 不隐藏功能栏时左端是系统的 ✕,藏不掉,这一块不显示(17 章决策 67)。
                if settings.touchBarHidesControlStrip {
                    TouchBarHideCollapseKeyTile()
                }
            }
        }
        .animation(.default, value: settings.touchBarShowsArtwork)
        .animation(.default, value: settings.touchBarShowsControls)
        .animation(.default, value: settings.touchBarHidesControlStrip)
    }
}

/// 「隐藏收起键」那一块:歌词那一页左端不放收起键。没有别的收起入口(「⋯」键关着、也没录「展开/收起触控栏歌词」快捷键)时
/// 置灰、小字写缺什么,判据同本体(`TouchBarSlot.hasOtherCollapseRoute`)。
private struct TouchBarHideCollapseKeyTile: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var hotkeyRecorded = TouchBarCollapseHotkey.isRecorded

    var body: some View {
        let usable = TouchBarSlot.hasOtherCollapseRoute(showsMoreKey: settings.touchBarShowsMoreKey,
                                                         hotkeyRecorded: hotkeyRecorded)
        SettingsToggleTile(icon: "xmark.circle", title: L10n.t("隐藏收起键"),
                           help: L10n.t("歌词左端不显示收起键，可在「更多」页左端或用快捷键收起"),
                           detail: usable ? nil : L10n.t("需先显示「更多」按钮或设置展开/收起快捷键"),
                           isOn: $settings.touchBarHidesCollapseKey)
            .disabled(!usable)
            .onReceive(NotificationCenter.default.publisher(for: TouchBarCollapseHotkey.changeNotification)) { _ in
                hotkeyRecorded = TouchBarCollapseHotkey.isRecorded
            }
    }
}

/// 「行为」组:自动展开 / 收起的四个开关(默认都关)。只在情况变的那一刻动一次,手动展开、收起之后保持原样;
/// 怎么判见 Core `TouchBarAutoPresent`(17 章决策 45、59)。「暂停时自动收起」开着时网格下面多一行选暂停多久后收起(见 17 章决策 63)。
/// 「输入时收起」要「辅助功能」权限,开着又没授权时再下面一行提示。最下面是「在指定 App 中收起」的名单(17 章决策 71)。
struct TouchBarBehaviorRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var accessibility = AccessibilityPermission.shared

    // 开关两列小块;下面的整行跟小块对齐,不贴着浮层边。等多久的下拉别挂进「暂停时自动收起」那一块:半宽小块再塞一颗下拉,
    // 英、越、俄等语言的标题在浮层(580)和窄设置窗的抽屉里被挤到截断或词中折行。
    var body: some View {
        SettingsRowGroupStack {
            SettingsTileGrid {
                SettingsToggleTile(icon: "play.circle", title: L10n.t("开始播放时自动展开"),
                                   help: L10n.t("从暂停恢复播放时展开歌词；播放中切歌不展开，手动收起后保持收起"),
                                   isOn: $settings.touchBarExpandOnPlay)
                SettingsToggleTile(icon: "pause.circle", title: L10n.t("暂停时自动收起"),
                                   help: L10n.t("暂停满所选时长后收起为功能栏图标，恢复播放时自动展开"),
                                   isOn: $settings.touchBarCollapseWhenPaused)
                SettingsToggleTile(icon: "text.badge.xmark", title: L10n.t("纯音乐/无歌词时收起"),
                                   help: L10n.t("确认无歌词后才收起，找到歌词后自动展开；搜索期间照常显示"),
                                   isOn: $settings.touchBarCollapseWhenNoLyrics)
                SettingsToggleTile(icon: "keyboard", title: L10n.t("输入时收起"),
                                   help: L10n.t("光标在输入框里时收起，露出输入法候选和输入建议，离开输入框后展开；需要「辅助功能」权限"),
                                   isOn: $settings.touchBarCollapseWhileTyping)
            }
            if settings.touchBarCollapseWhenPaused {
                SettingsRowGroup {
                    SettingsRow(icon: "timer", title: L10n.t("暂停多久后收起")) {
                        TouchBarPauseCollapseDelayPicker(selection: $settings.touchBarPauseCollapseDelaySecs)
                    }
                }
            }
            if settings.touchBarCollapseWhileTyping && !accessibility.coversAllApps {
                SettingsRowGroup {
                    SettingsRawRow(insetToText: true, icon: "exclamationmark.triangle") {
                        HStack(spacing: 6) {
                            Text(accessibility.trusted ? L10n.t("仅获授权访问部分 App，在其他 App 中输入时无法收起")
                                                       : L10n.t("尚未获得「辅助功能」权限，输入时收起无法生效"))
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(accessibility.steps(.everything))
                            Spacer(minLength: 4)
                            Button(accessibility.actionTitle) { accessibility.handleAction(.everything) }
                                .controlSize(.small)
                                .settingsGlassButtons()
                                .buttonBorderShape(.capsule)
                        }
                    }
                }
                .onAppear { accessibility.refresh() }
            }
            TouchBarCollapseAppsRows()
        }
        .animation(.default, value: settings.touchBarCollapseWhenPaused)
    }
}

/// 「在指定 App 中收起」:标题行尾部「添加…」弹系统的选择框(可多选),选了的 App 在下面排成小块、按名字排序,点「×」移除。
/// 没装的 App 名字查不到,写 bundle id,照样能移除。
struct TouchBarCollapseAppsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var pickError: String?

    var body: some View {
        SettingsRowGroup {
            VStack(spacing: 0) {
                SettingsRow(icon: "macwindow", title: L10n.t("在指定 App 中收起"),
                            help: L10n.t("切换到这些 App 时收起，露出 App 自己的触控栏，切走后展开")) {
                    Button(L10n.t("添加…")) { chooseApps() }
                        .controlSize(.small)
                        .settingsGlassButtons()
                        .buttonBorderShape(.capsule)
                }
                if !settings.touchBarCollapseInApps.isEmpty {
                    SettingsRawRow(insetToText: true) {
                        SettingsFlowRow(spacing: 6) {
                            ForEach(apps, id: \.bundleID) { app in
                                TouchBarCollapseAppChip(bundleID: app.bundleID, name: app.name) {
                                    settings.touchBarCollapseInApps.remove(app.bundleID)
                                }
                            }
                        }
                    }
                }
                if let pickError {
                    SettingsRawRow(insetToText: true) {
                        Text(pickError)
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var apps: [(bundleID: String, name: String)] {
        settings.touchBarCollapseInApps
            .map { (bundleID: $0, name: FeatureSettingsStore.appDisplayName(forBundleID: $0) ?? $0) }
            .sorted { ($0.name.localizedLowercase, $0.bundleID) < ($1.name.localizedLowercase, $1.bundleID) }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择要收起触控栏歌词的 App，可多选")
        guard panel.runModal() == .OK else { return }
        let bundleIDs = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        pickError = bundleIDs.count < panel.urls.count ? L10n.t("无法读取该应用的标识，请选择其他应用") : nil
        settings.touchBarCollapseInApps.formUnion(bundleIDs)
    }
}

/// 名单里的一个 App:图标、名字、「×」。名字太长时中间省略,悬停看 bundle id。
private struct TouchBarCollapseAppChip: View {
    let bundleID: String
    let name: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            InstalledAppIcon(bundleID: bundleID) { Image(nsImage: $0).resizable() } fallback: {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
            .frame(width: 16, height: 16)
            Text(name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 200)
                .fixedSize()
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(L10n.t("移除")) \(name)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .help(bundleID)
    }
}

/// 「暂停时自动收起」等多久:`TouchBarAutoPresent.pauseCollapseDelayChoices` 那几档,用下拉。
struct TouchBarPauseCollapseDelayPicker: View {
    @Binding var selection: Int

    var body: some View {
        SettingsGlassMenuPicker(
            selection: $selection,
            options: TouchBarAutoPresent.pauseCollapseDelayChoices,
            label: Self.label,
            compact: true
        )
        .fixedSize()
    }

    /// 一档的显示:不满一分钟的写秒,整分钟的写分钟。
    static func label(_ secs: Int) -> String {
        secs % 60 == 0 ? String(format: L10n.t("%@ 分钟"), "\(secs / 60)") : String(format: L10n.t("%@ 秒"), "\(secs)")
    }
}

/// 「布局」组里封面、三键的位置控件:摆在歌词左边还是右边(`TouchBarSide`),挂在对应那一块开关上。跟别处从属行里的二选一一样用下拉菜单
/// (同歌词窗口背景的「方向」)。
struct TouchBarSidePicker: View {
    @Binding var selection: TouchBarSide

    var body: some View {
        // 只有左右两档,玻璃分段一眼看全。
        SettingsGlassTabPicker(
            selection: $selection,
            options: TouchBarSide.allCases,
            label: \.displayName,
            compact: true
        )
        .fixedSize()
    }
}

// MARK: - 恢复默认

/// 「重置 ▾」和抽屉里「恢复默认」共用的动作:四组二十一项回到默认值,总开关不动。默认值跟 `AppSettings.init()` 的
/// fallback 读同一组常量(`AppSettings.defaultTouchBarXxx`,字号是 Core 的 `TouchBarLyricsStyle.defaultFontSize`)。
@MainActor
enum TouchBarStyleDefaults {
    /// 两个入口的作用范围说明,必须一字不差。
    static var scope: String { L10n.t("不含「触控栏歌词」开关") }

    /// `StyleResetUndo` 撤销时放回的各项,跟下面恢复的逐项对上。
    static let resetFields: [StyleResetField] = [
        .init(\.touchBarSecondaryLine), .init(\.touchBarSecondaryFallback), .init(\.touchBarLyricsFontSize),
        .init(\.touchBarLyricsKaraoke), .init(\.touchBarLyricsColorMode), .init(\.touchBarLyricsColorHex),
        .init(\.touchBarLyricsDimLevel), .init(\.touchBarLyricsAlignment), .init(\.touchBarShowsArtwork),
        .init(\.touchBarArtworkSide), .init(\.touchBarShowsControls), .init(\.touchBarControlsSide),
        .init(\.touchBarHidesControlStrip), .init(\.touchBarShowsMoreKey), .init(\.touchBarHidesCollapseKey),
        .init(\.touchBarExpandOnPlay), .init(\.touchBarCollapseWhenPaused), .init(\.touchBarPauseCollapseDelaySecs),
        .init(\.touchBarCollapseWhenNoLyrics), .init(\.touchBarCollapseWhileTyping),
        .init(\.touchBarCollapseInApps),
    ]

    static func restoreDefaults() {
        let settings = AppSettings.shared
        // 「内容」
        settings.touchBarSecondaryLine = AppSettings.defaultTouchBarSecondaryLine
        settings.touchBarSecondaryFallback = AppSettings.defaultTouchBarSecondaryFallback
        settings.touchBarLyricsFontSize = TouchBarLyricsStyle.defaultFontSize
        // 「颜色」
        settings.touchBarLyricsKaraoke = AppSettings.defaultTouchBarLyricsKaraoke
        settings.touchBarLyricsColorMode = AppSettings.defaultTouchBarLyricsColorMode
        settings.touchBarLyricsColorHex = AppSettings.defaultTouchBarLyricsColorHex
        settings.touchBarLyricsDimLevel = TouchBarLyricsStyle.defaultDimLevel
        // 「布局」
        settings.touchBarLyricsAlignment = AppSettings.defaultTouchBarLyricsAlignment
        settings.touchBarShowsArtwork = AppSettings.defaultTouchBarShowsArtwork
        settings.touchBarArtworkSide = AppSettings.defaultTouchBarArtworkSide
        settings.touchBarShowsControls = AppSettings.defaultTouchBarShowsControls
        settings.touchBarControlsSide = AppSettings.defaultTouchBarControlsSide
        settings.touchBarHidesControlStrip = AppSettings.defaultTouchBarHidesControlStrip
        settings.touchBarShowsMoreKey = AppSettings.defaultTouchBarShowsMoreKey
        settings.touchBarHidesCollapseKey = AppSettings.defaultTouchBarHidesCollapseKey
        // 「行为」
        settings.touchBarExpandOnPlay = AppSettings.defaultTouchBarExpandOnPlay
        settings.touchBarCollapseWhenPaused = AppSettings.defaultTouchBarCollapseWhenPaused
        settings.touchBarPauseCollapseDelaySecs = AppSettings.defaultTouchBarPauseCollapseDelaySecs
        settings.touchBarCollapseWhenNoLyrics = AppSettings.defaultTouchBarCollapseWhenNoLyrics
        settings.touchBarCollapseWhileTyping = AppSettings.defaultTouchBarCollapseWhileTyping
        settings.touchBarCollapseInApps = AppSettings.defaultTouchBarCollapseInApps
    }
}

// MARK: - 工具栏

/// 预览上面那排工具栏:胶囊按钮(图标 · 标题 · 当前值摘要)点开是浮层。按抽屉的顺序排成两行两颗:第一行「内容」「颜色」
/// +「重置 ▾」,第二行「布局」「行为」+ 等宽占位 `EditorToolbarResetReserve`,两行逐列对齐。四颗挤一行时摘要只剩一两个字
/// (17 章决策 53)。
struct TouchBarEditorToolbar: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var popover: TouchBarSettingsGroup?
    /// 浮层高度上限 = 点开那一刻按钮那一行上沿到屏幕顶的距离(见 toolbarButton)。
    @State private var popoverMaxHeight: CGFloat = SettingsPopoverMetrics.defaultMaxHeight
    /// 浮层最多多宽(`StageTopProbe.popoverMaxWidth`),给了才分列。
    @State private var popoverMaxWidth: CGFloat?
    @State private var row1Probe = StageTopProbe()
    @State private var row2Probe = StageTopProbe()

    /// 第二行那两颗;挪了按钮要一起改 toolbarButton 里测量点的取法。
    private static let secondRow: [TouchBarSettingsGroup] = [.layout, .behavior]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                toolbarButton(.content)
                toolbarButton(.color)
                Spacer(minLength: 8)
                EditorToolbarResetMenu(form: .touchBar, scope: TouchBarStyleDefaults.scope)
            }
            .overlay(alignment: .top) { probeAnchor(row1Probe) }
            HStack(spacing: 8) {
                ForEach(Self.secondRow, id: \.self) { group in
                    toolbarButton(group)
                }
                Spacer(minLength: 8)
                EditorToolbarResetReserve()
            }
            .overlay(alignment: .top) { probeAnchor(row2Probe) }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
        .editorToolbarGlassGroup()
    }

    /// 按钮那一行上沿的测量点(同悬浮歌词、灵动岛编辑台的 `StageTopProbe`)。
    private func probeAnchor(_ probe: StageTopProbe) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(StageTopProbeView(probe: probe))
    }

    /// 浮层挂在按钮上往上弹(`arrowEdge: .top`),不往下压在预览上;高度封顶在按钮那一行上方的空间里,放不下时在浮层里滚,
    /// 不让系统翻下来(同悬浮歌词、灵动岛编辑台,04 章决策 34、61)。
    private func toolbarButton(_ group: TouchBarSettingsGroup) -> some View {
        Button {
            let probe = Self.secondRow.contains(group) ? row2Probe : row1Probe
            popoverMaxHeight = probe.popoverHeightLimit()
            popoverMaxWidth = probe.popoverMaxWidth()
            popover = group
        } label: {
            EditorToolbarButtonLabel(icon: group.icon, title: group.title, summary: summary(for: group))
        }
        .editorToolbarButtonStyle()
        .popover(isPresented: Binding(
            get: { popover == group },
            set: { shown in
                if shown { popover = group } else if popover == group { popover = nil }
            }), arrowEdge: .top) {
            group.popoverContent()
                .environment(\.settingsPopoverMaxHeight, popoverMaxHeight)
                .environment(\.settingsPopoverMaxWidth, popoverMaxWidth)
        }
    }

    /// 摘要只说偏离默认值的那部分(同灵动岛「歌词行」那颗按钮),拼接用 `ListFormatter`。
    private func summary(for group: TouchBarSettingsGroup) -> String {
        switch group {
        case .content:
            // 副行开着时报副行(两行的字号由触控栏的高定),关着时报字号。
            if settings.touchBarSecondaryLine.showsSecondaryRow {
                return "\(L10n.t("副行")) · \(settings.touchBarSecondaryLine.displayName)"
            }
            return String(format: L10n.t("%@pt"), "\(Int(TouchBarLyricsStyle.clampedFontSize(settings.touchBarLyricsFontSize)))")
        case .color:
            // 卡拉OK效果开着才报;颜色一直报;暗部亮度非默认才报。
            var parts: [String] = []
            if settings.touchBarLyricsKaraoke { parts.append(L10n.t("卡拉OK效果")) }
            parts.append(settings.touchBarLyricsColorMode == .custom
                         ? L10n.t("自定义颜色") : settings.touchBarLyricsColorMode.displayName)
            let dim = TouchBarLyricsStyle.clampedDimLevel(settings.touchBarLyricsDimLevel)
            if abs(dim - TouchBarLyricsStyle.defaultDimLevel) > 0.001 {
                parts.append(String(format: L10n.t("暗部 %@"), "\(Int((dim * 100).rounded()))%"))
            }
            return L10n.list(parts)
        case .layout:
            // 对齐方式非默认才报;封面、三键这几样只列显示着的,摆在右边(非默认)时带上位置。
            var parts: [String] = []
            if settings.touchBarLyricsAlignment != AppSettings.defaultTouchBarLyricsAlignment {
                parts.append(LyricsAlignmentSegmentedControl.summary(for: settings.touchBarLyricsAlignment))
            }
            if settings.touchBarShowsArtwork {
                parts.append(sided(L10n.t("封面"), settings.touchBarArtworkSide, default: AppSettings.defaultTouchBarArtworkSide))
            }
            if settings.touchBarShowsControls {
                parts.append(sided(L10n.t("播放控制"), settings.touchBarControlsSide, default: AppSettings.defaultTouchBarControlsSide))
            }
            if settings.touchBarShowsMoreKey { parts.append(L10n.t("更多")) }
            if settings.touchBarHidesControlStrip { parts.append(L10n.t("隐藏功能栏")) }
            if settings.touchBarHidesControlStrip && settings.touchBarHidesCollapseKey { parts.append(L10n.t("隐藏收起键")) }
            guard !parts.isEmpty else { return L10n.t("全部关闭") }
            return L10n.list(parts)
        case .behavior:
            return SettingsToggleSummary.text([
                (title: L10n.t("自动展开"), isOn: settings.touchBarExpandOnPlay),
                (title: L10n.t("暂停收起"), isOn: settings.touchBarCollapseWhenPaused),
                (title: L10n.t("无歌词收起"), isOn: settings.touchBarCollapseWhenNoLyrics),
                (title: L10n.t("输入收起"), isOn: settings.touchBarCollapseWhileTyping),
                (title: L10n.t("在指定 App 中收起"), isOn: !settings.touchBarCollapseInApps.isEmpty),
            ])
        }
    }

    private func sided(_ name: String, _ side: TouchBarSide, default defaultSide: TouchBarSide) -> String {
        side == defaultSide ? name : "\(name) · \(side.displayName)"
    }
}

// MARK: - 「全部设置」抽屉

/// 触控栏那一段的「全部设置」抽屉:键盘 / VoiceOver 的全量兜底通路。四组的顺序和标题跟工具栏一致,行视图跟浮层同一份,
/// 最后一行「恢复默认」跟「重置 ▾」同一个动作、同一句作用范围。
///
/// 设置搜索点名了这一段里总开关以外的行就展开:触控栏不是 `LyricsSurface`,用不上 `settingsSearchPendingDrawer`,
/// 同 `LyricsWindowAllSettingsDrawer` 走行高亮;总开关在抽屉外面那张卡上,只点名它时不展开。
struct TouchBarAllSettingsDrawer: View {
    /// 用 @State 不用 @AppStorage,每次打开设置窗口都是折叠的(同另外几个抽屉)。
    @State private var isExpanded = false
    @Environment(\.settingsSearchHighlightedTitles) private var highlightedTitles

    // 展开后一组一张卡(同悬浮歌词、灵动岛抽屉,14 章决策 83、84),最后「恢复默认」单独一张卡。
    var body: some View {
        VStack(spacing: 14) {
            SettingsCard(cornerRadius: 18) {
                disclosureHeader
            }
            if isExpanded {
                SettingsGroupCard(title: TouchBarSettingsGroup.content.title) { TouchBarContentRows() }
                SettingsGroupCard(title: TouchBarSettingsGroup.color.title) { TouchBarColorRows() }
                SettingsGroupCard(title: TouchBarSettingsGroup.layout.title) { TouchBarLayoutRows() }
                SettingsGroupCard(title: TouchBarSettingsGroup.behavior.title) { TouchBarBehaviorRows() }
                SettingsCard(cornerRadius: 18) {
                    SettingsRow(icon: "arrow.uturn.backward", title: L10n.t("恢复默认"),
                                subtitle: TouchBarStyleDefaults.scope) {
                        StyleResetRowButton(form: .touchBar)
                    }
                }
            }
        }
        .onAppear { expandForSearchIfNeeded() }
        .onChange(of: highlightedTitles) { _, _ in expandForSearchIfNeeded() }
    }

    private func expandForSearchIfNeeded() {
        let toggleTitle = L10n.t(SettingsSearchCatalog.touchBarToggleTitleKey)
        guard !isExpanded, !highlightedTitles.subtracting([toggleTitle]).isEmpty else { return }
        withAnimation(.settingsCardReveal) { isExpanded = true }
    }

    /// 折叠/展开那一行,逐字照 `MenuBarAllSettingsDrawer.disclosureHeader`。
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
                    AllSettingsGroupNames(TouchBarSettingsGroup.allCases.map(\.title))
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
