import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// MARK: - 「风格」浮层

/// 「✦ 风格」浮层。四种卡片背景四选一,下面两行「圆角 / 展开圆角」,最后一行「进度线」。
///
/// 用**单选列表**而不是 `.pickerStyle(.menu)` 下拉,有两个具体理由:
///   ① 菜单点一次只能试一个:选中即收起,想比较四种就得开合四次。列表在浮层里点完**不关**,
///      浮层比舞台窄,四种风格可以点着看过去。这正是编辑台范式要的东西(改一项、当场看见)。
///   ② 下拉是"把一个 NSMenu 开在一个 transient NSPopover 里",两层的关闭时机得靠系统巧合
///      对齐;单选列表全在浮层自己这一层,没有这层不确定性。
/// 代价是四行比一行下拉高,纵向有的是空间。
///
/// 宽度 440 是给圆角那两行的(英文行名「Expanded Corners」+ 100pt 滑杆 + 92pt 读数菜单)。
@MainActor
struct NotchStylePopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("风格与玻璃"), width: 440) {
            NotchStyleSettingsRows()
        }
    }
}

/// 「歌词放在」四档(`AppSettings.notchLyricsLocation`):下方 / 两耳 / 中间 / 不显示。放在「歌词行」浮层与「全部设置」抽屉的
/// 「歌词行」组最上面,下面只露出选中那一档用得到的设置(`NotchLyricRowSettingsRows`)。见 05 章决策 172、174。
/// ⓘ 只说选中那一档放在哪;选「两耳」时下面一句说两耳此刻的组合。
@MainActor
struct NotchLyricsLocationRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let location = settings.notchLyricsLocation
        VStack(spacing: 0) {
            SettingsRow(
                icon: "text.alignleft",
                title: NotchBehaviorItem.showLyrics.title,
                help: location.help,
                // 四档分段压不扁:俄、法这类档名长的语言跟行名排一行时行名被挤成一字一列,放不下就挪到行名下面。
                trailingWrapsBelow: true
            ) {
                SettingsGlassTabPicker(selection: $settings.notchLyricsLocation,
                                       options: NotchLyricsLocation.allCases,
                                       label: \.displayName,
                                       compact: true)
            }
            CardDivider()
            SettingsRow(icon: "eye.slash", title: L10n.t("隐藏歌词")) {
                Toggle("", isOn: Binding(
                    get: { settings.notchLyricsLocation == .hidden },
                    set: { hidden in
                        if hidden != (settings.notchLyricsLocation == .hidden) { settings.toggleNotchLyricsHidden() }
                    }))
                .accessibilityLabel(L10n.t("隐藏歌词"))
            }
            if location == .ears, let note = NotchEarModule.earLyricsNote(left: settings.notchLeftEar, right: settings.notchRightEar) {
                SettingsNote { Text(note) }
            }
        }
    }
}

/// 「暂停时缩到最小」开关(广告时另有「广告时收起」)。关掉之后暂停时卡片不再收缩,保持稳态/展开尺寸,歌名/歌词照常显示(位置冻结在暂停那一刻)。
///
/// 跟「歌词放在」那一行放在同一张卡里(见调用点):两者都是"暂停/播放时卡片还剩多少
/// 内容"这一类设置,跟「风格」浮层里那四种背景不是一回事,值得分在一起但各自一行。
@MainActor
struct NotchCollapsesWhenPausedRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "arrow.down.right.and.arrow.up.left",
            title: L10n.t("暂停时收起")
        ) {
            SettingsSwitch(isOn: $settings.notchCollapsesWhenPaused)
        }
    }
}

/// 四种风格的单选列表。行的度量(图标列宽 / 间距 / 内边距)一律走 `SettingsRowMetrics`,
/// 跟同一张浮层里别的行对齐 —— 别在这里写字面量。
@MainActor
struct NotchStyleSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 圆角两行读写的是这一份(拖动中的值在这里,松手才写回 AppSettings,见 `NotchCornerLive`)。
    @ObservedObject private var corners = NotchCornerLive.shared
    /// 只用来按编辑台预览那套口径算这块屏上两种形态的卡片高度(`cardHeight(expanded:)`,全仓唯一那份公式),
    /// 给圆角滑杆定上限、给「默认」算读数。不碰 `NotchLyricsWindowController.shared`(理由见 NotchPreviewChrome)。
    @StateObject private var card = NotchPreviewChrome()

    @Environment(\.settingsInPopover) private var inPopover

    // 浮层按功能分组，空间不够时可以分列。
    var body: some View {
        rowGroups
        // 拖到一半、或指针还停在行上时这一页没了(浮层被关、抽屉收起):值写回去,预览也别停在摆出来的那一态上。
        .onDisappear {
            corners.endDrag()
            corners.clearHover()
        }
        // 插拔显示器时刘海高度会变,滑杆上限和读数跟着重算(同 NotchEditorStage 对自己那份 chrome 的处理)。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            card.refreshGeometry()
        }
    }

    @ViewBuilder private var rowGroups: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup { VStack(spacing: 0) { backgroundRows } }
                SettingsRowGroup { VStack(spacing: 0) { sizeRows } }
                SettingsRowGroup { VStack(spacing: 0) { cornerRows } }
                SettingsRowGroup { progressLineRow }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    backgroundRows
                    CardDivider()
                    sizeRows
                    CardDivider()
                    cornerRows
                    CardDivider()
                    progressLineRow
                }
            }
        }
    }

    @ViewBuilder private var backgroundRows: some View {
        SettingsRow(icon: "paintbrush", title: L10n.t("背景")) {
            // 玻璃下拉不用分段:英文四档(Solid Black / Frosted Glass / …)在这个浮层里放不下。
            // 顺序直接用 allCases(声明序),不另抄一份数组 —— 抄一份的话以后往枚举里加一种
            // 风格,这里不加就是"设置里选不到的合法值"。
            SettingsGlassMenuPicker(
                selection: Binding(
                    get: { settings.notchCardStyle },
                    set: { style in
                        // 相等守卫:@Published 是 willSet 语义,等值赋值照样广播 objectWillChange 打醒
                        // 所有观察 AppSettings 的界面,didSet 还会白写一次 UserDefaults。
                        guard settings.notchCardStyle != style else { return }
                        settings.notchCardStyle = style
                    }),
                options: NotchCardStyle.allCases,
                label: \.displayName,
                compact: true
            )
        }
        // 指针停在这两行上时编辑台预览摆成对应那一态,同圆角两行(NotchCornerLive.hover)。
        .onHover { inside in corners.hover(.collapsed, inside: inside) }
        CardDivider()
        SettingsRow(icon: "paintbrush.fill", title: L10n.t("展开背景")) {
            // nil = 同上(跟未展开时一样),排在四种风格前面。
            SettingsGlassMenuPicker(
                selection: Binding(
                    get: { settings.notchExpandedCardStyle },
                    set: { style in
                        guard settings.notchExpandedCardStyle != style else { return }
                        settings.notchExpandedCardStyle = style
                    }),
                options: [nil] + NotchCardStyle.allCases.map(Optional.some),
                label: { $0?.displayName ?? L10n.t("同上") },
                compact: true
            )
        }
        .onHover { inside in corners.hover(.expanded, inside: inside) }
        if settings.notchUsesGlass {
            CardDivider()
            SettingsRow(icon: "drop.halffull", title: L10n.t("玻璃样式"), trailingWrapsBelow: true) {
                LyricsGlassPicker(selection: $settings.notchGlassStyle, tuning: $settings.notchGlassTuning)
            }
            .onHover { inside in
                corners.hover(settings.notchCardStyle == .frostedGlass ? .collapsed : .expanded, inside: inside)
            }
            if #available(macOS 26.0, *) {
                LyricsGlassControls(style: settings.notchGlassStyle, tuning: $settings.notchGlassTuning)
                    .padding(.bottom, 10)
                    .onHover { inside in
                        corners.hover(settings.notchCardStyle == .frostedGlass ? .collapsed : .expanded, inside: inside)
                    }
            }
        }
    }

    private func commitHeight(_ value: Double) {
        let setting = value <= card.sizing.heightRange.lowerBound ? 0 : value
        if settings.notchLayoutHeight != setting { settings.notchLayoutHeight = setting }
    }

    @ViewBuilder private var sizeRows: some View {
        let sizing = card.sizing
        PointSlider(icon: "arrow.up.and.down", title: L10n.t("灵动岛高度"),
                    value: sizing.height, range: sizing.heightRange, commit: commitHeight)
        CardDivider()
        PointSlider(icon: "photo", title: L10n.t("封面内移"),
                    value: settings.notchArtworkInset, range: NotchEarInsets.range) { settings.notchArtworkInset = $0 }
        CardDivider()
        PointSlider(icon: "waveform", title: L10n.t("音浪内移"),
                    value: settings.notchEqualizerInset, range: NotchEarInsets.range) { settings.notchEqualizerInset = $0 }
    }

    private struct PointSlider: View {
        let icon: String
        let title: String
        let value: Double
        let range: ClosedRange<Double>
        let commit: (Double) -> Void
        @State private var throttle = SliderCommitThrottle()

        var body: some View {
            let shown = throttle.value(or: value)
            SettingsRow(icon: icon, title: title) {
                HStack(spacing: 8) {
                    SteppedSlider(value: Binding(get: { shown }, set: { throttle.update($0, commit: commit) }),
                                  in: range, step: 1,
                                  onEditingChanged: { throttle.editingChanged($0, commit: commit) })
                        .frame(width: 150)
                        .accessibilityLabel(title)
                    StableReadout(text: String(format: L10n.t("%@pt"), String(Int(shown))),
                                  widest: StableReadout.points(range.upperBound), font: nil, minWidth: 46)
                        .foregroundStyle(.secondary)
                }
            }
            .onDisappear { throttle.editingChanged(false, commit: commit) }
        }
    }

    @ViewBuilder private var cornerRows: some View {
        cornerRadiusRow(icon: "square.bottomhalf.filled", title: L10n.t("圆角"), slot: .collapsed,
                        cardHeight: card.cardHeight(expanded: false))
        CardDivider()
        cornerRadiusRow(icon: "rectangle.bottomhalf.filled", title: L10n.t("展开圆角"), slot: .expanded,
                        cardHeight: card.cardHeight(expanded: true))
    }

    private var progressLineRow: some View {
        SettingsRow(icon: "minus", title: L10n.t("进度线"), help: L10n.t("未展开时显示播放进度")) {
            SettingsGlassMenuPicker(
                selection: Binding(
                    get: {
                        NotchProgressLineChoice(shows: settings.notchShowsProgressLine,
                                                style: settings.notchProgressLineStyle)
                    },
                    set: { choice in
                        // 相等守卫,理由同上面的背景下拉。
                        if let style = choice.style, settings.notchProgressLineStyle != style {
                            settings.notchProgressLineStyle = style
                        }
                        if settings.notchShowsProgressLine != choice.shows {
                            settings.notchShowsProgressLine = choice.shows
                        }
                    }),
                options: NotchProgressLineChoice.allCases,
                label: \.displayName,
                compact: true
            )
        }
    }

    /// 一行圆角:滑杆拖动就变成固定值(读数写 pt);右边菜单选「默认」(按卡片高度算)或「跟随刘海」
    /// (机器刘海本身的底角,两态同一个值),读数写模式名、滑杆停在那个模式此刻的值上。
    ///
    /// 滑杆上限是这一态的卡片画得出的最大圆角(`NotchOutline.customRadiusRange(cardHeight:notchHeight:)`),
    /// 读数报实际画出来的值:存着的固定值超过它时(比如关掉了歌词行、卡片变矮)读数和滑杆都停在上限。
    /// 拖动中只改 `NotchCornerLive`,松手(`onEditingChanged(false)`)才写回 AppSettings;菜单选模式是一次性的,直接写。
    /// 指针停在这一行上(含按着滑杆)时编辑台预览摆成这一态,移开交还(`NotchCornerLive.hover`)。
    private func cornerRadiusRow(icon: String, title: String, slot: NotchCornerSlot, cardHeight: CGFloat) -> some View {
        let notchHeight = card.contentTopInset
        let floating = card.island.floats
        let range = NotchOutline.customRadiusRange(cardHeight: cardHeight, notchHeight: notchHeight, floating: floating)
        let stored: ReferenceWritableKeyPath<AppSettings, Double> =
            slot == .collapsed ? \.notchCornerRadius : \.notchExpandedCornerRadius
        let rule = NotchCornerRule(setting: corners.value(slot))
        let shown: Double
        let label: String
        switch rule {
        case .proportional:
            shown = Double(rule.radius(height: cardHeight, notchHeight: notchHeight, floating: floating)); label = L10n.t("默认")
        case .notch:
            shown = Double(rule.radius(height: cardHeight, notchHeight: notchHeight, floating: floating)); label = L10n.t("跟随刘海")
        case .fixed(let r):
            shown = min(Double(r), range.upperBound); label = String(format: L10n.t("%@pt"), "\(Int(shown))")
        }
        return SettingsRow(icon: icon, title: title) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { shown },
                    set: { corners.drag(slot, to: $0) }
                ), in: range, step: 1, onEditingChanged: { editing in
                    if editing { corners.beginDrag(slot) } else { corners.endDrag() }
                })
                .frame(width: 100)
                // 位置按几种读数里最宽的那个留:写死宽度时长译文会盖住滑杆,跟着当前读数走时拖动中滑杆会从指针下面挪开。
                ZStack(alignment: .trailing) {
                    ForEach([L10n.t("默认"), L10n.t("跟随刘海")], id: \.self) { text in
                        SettingsGlassPopoverMenu<Int>(title: text, items: [], itemLabel: { "\($0)" }, height: 28) { _ in }
                            .hidden()
                            .accessibilityHidden(true)
                    }
                    cornerModeMenu(label: label, rule: rule, stored: stored)
                }
                .frame(minWidth: 92, alignment: .trailing)
                // 只给最小宽的话,左边名字长时这一格又被压回 92。
                .fixedSize()
            }
        }
        .onHover { inside in corners.hover(slot, inside: inside) }
    }

    /// 圆角那颗菜单里的两种模式;固定值靠滑杆,不在菜单里。
    private enum NotchCornerMenuMode { case proportional, notch }

    /// 胶囊上写读数(固定值时是 pt 数),浮层里只有两种模式,所以不是 SettingsGlassMenuPicker。
    private func cornerModeMenu(
        label: String, rule: NotchCornerRule, stored: ReferenceWritableKeyPath<AppSettings, Double>
    ) -> some View {
        let modes: [NotchCornerMenuMode] = [.proportional, .notch]
        return SettingsGlassPopoverMenu(
            title: label,
            items: modes,
            itemLabel: { (mode: NotchCornerMenuMode) -> String in
                mode == .proportional ? L10n.t("默认") : L10n.t("跟随刘海")
            },
            isChecked: { (mode: NotchCornerMenuMode) -> Bool in
                mode == .proportional ? rule == .proportional : rule == .notch
            },
            height: 28
        ) { (mode: NotchCornerMenuMode) in
            let value: Double = mode == .proportional ? NotchOutline.defaultRadiusSetting : NotchOutline.notchRadiusSetting
            settings[keyPath: stored] = value
        }
    }
}

// MARK: - 恢复默认

/// 「重置」按钮(工具栏第一行右侧)的动作本体——逐字复刻悬浮歌词那边的写法
/// (`OverlayStyleDefaults.restoreTextAndColors()`):抽成独立函数而不是留在按钮闭包里,
/// 理由同源:以后要是再给这份设置开一个"全部设置"抽屉里的兜底恢复入口,两处调同一个
/// 函数才不会走出"从工具栏恢复和从抽屉恢复,恢复出来的样子不一样"这种岔子。
///
/// 范围:风格 + 左右耳 + 屏幕 + 这个
/// 形态全部的内容开关(歌词行/行为/展开态/音浪那一批布尔量,含各自的从属选择器)。
/// **不碰** `notchOverlayEnabled`(灵动岛总开关——重置一个"外观/内容默认值"的按钮，不该
/// 顺手把整个功能关掉)和 `notchContentWidth`(宽度——结构性尺寸设置,跟悬浮歌词「重置」
/// 明确排除宽度和锁定位置是同一条取舍)。
///
/// 每个字段的默认值只在 `AppSettings.defaultNotchXxx` 里出现一次、`AppSettings.init()`
/// 也读同一份——不在这里重新写一遍字面量,理由同 `defaultFollowsCoverArt` 那组:两处各自
/// 硬编码,以后改默认值容易漏掉其中一处,变成"点了重置却恢复不出真正默认值"。
@MainActor
enum NotchStyleDefaults {
    /// `StyleResetUndo` 撤销时放回的各项,跟下面恢复的逐项对上。
    static let resetFields: [StyleResetField] = [
        .init(\.notchCardStyle), .init(\.notchExpandedCardStyle), .init(\.notchCornerRadius),
        .init(\.notchGlassStyle), .init(\.notchGlassTuning), .init(\.notchInlineHeader), .init(\.notchCenteredControls),
        .init(\.notchHeight), .init(\.notchTopRowHeight), .init(\.notchArtworkInset), .init(\.notchEqualizerInset),
        .init(\.notchExpandedCornerRadius), .init(\.notchLeftEar), .init(\.notchRightEar), .init(\.notchEarsBeforeEarLyrics),
        .init(\.notchLyricsBeforeHidden), .init(\.notchEarLyricsAlignment), .init(\.notchAllScreens),
        .init(\.notchFollowsActiveScreen), .init(\.notchScreenID), .init(\.notchLyricsInTopRow), .init(\.notchShowLyrics),
        .init(\.notchCollapsesWhenPaused), .init(\.notchShowsEqualizer), .init(\.notchEqualizerFollowsAudio),
        .init(\.notchEqualizerEar), .init(\.notchExpandedShowsNextLine), .init(\.notchExpandedShowsControls),
        .init(\.notchExpandedLyricList), .init(\.notchExpandedLyricListLines), .init(\.notchExpandedShowsLyricsOffset),
        .init(\.notchExpandedShowsArtwork), .init(\.notchExpandedShowsTrackTitle), .init(\.notchExpandedShowsArtist),
        .init(\.notchExpandedShowsAlbum), .init(\.notchExpandedShowsQuickActions), .init(\.notchQuickSlots),
        .init(\.notchLyricRowShowsArtwork), .init(\.notchLyricRowArtworkPosition), .init(\.notchLyricsAlignment),
        .init(\.notchLyricsColor), .init(\.notchLyricsColorHex), .init(\.notchSecondaryLine), .init(\.notchSecondaryFallback),
        .init(\.notchLyricsKaraoke), .init(\.notchFontFamilyName), .init(\.notchFontWeight), .init(\.notchFontSize),
        .init(\.notchLyricRowHeight), .init(\.notchHideDuringScreenCapture), .init(\.notchHideWhenNotPlaying),
        .init(\.notchCollapseLyricsWhenNoLyrics), .init(\.notchCollapsesDuringAds), .init(\.notchHideInFullScreen),
        .init(\.notchShowOnLockScreen), .init(\.notchListenMilestones), .init(\.notchShowsTrackDrop), .init(\.notchGestures),
        .init(\.notchVolumeBannerForVolumeKeys), .init(\.notchFadeLyricRowOnHover), .init(\.notchShowsProgressLine),
        .init(\.notchProgressLineStyle),
    ]

    static func restoreDefaults() {
        let settings = AppSettings.shared
        settings.notchCardStyle = AppSettings.defaultNotchCardStyle
        settings.notchExpandedCardStyle = AppSettings.defaultNotchExpandedCardStyle
        settings.notchGlassStyle = AppSettings.defaultNotchGlassStyle
        settings.notchGlassTuning = .init()
        settings.notchCornerRadius = AppSettings.defaultNotchCornerRadius
        settings.notchExpandedCornerRadius = AppSettings.defaultNotchExpandedCornerRadius
        settings.notchLeftEar = AppSettings.defaultNotchLeftEar
        settings.notchRightEar = AppSettings.defaultNotchRightEar
        settings.notchEarsBeforeEarLyrics = nil
        settings.notchLyricsBeforeHidden = nil
        settings.notchEarLyricsAlignment = AppSettings.defaultNotchEarLyricsAlignment
        settings.notchAllScreens = AppSettings.defaultNotchAllScreens
        settings.notchFollowsActiveScreen = AppSettings.defaultNotchFollowsActiveScreen
        settings.notchScreenID = AppSettings.defaultNotchScreenID
        settings.notchLyricsInTopRow = AppSettings.defaultNotchLyricsInTopRow
        settings.notchShowLyrics = AppSettings.defaultNotchShowLyrics
        settings.notchCollapsesWhenPaused = AppSettings.defaultNotchCollapsesWhenPaused
        settings.notchShowsEqualizer = AppSettings.defaultNotchShowsEqualizer
        settings.notchEqualizerFollowsAudio = AppSettings.defaultNotchEqualizerFollowsAudio
        settings.notchEqualizerEar = AppSettings.defaultNotchEqualizerEar
        settings.notchExpandedShowsNextLine = AppSettings.defaultNotchExpandedShowsNextLine
        settings.notchExpandedShowsControls = AppSettings.defaultNotchExpandedShowsControls
        settings.notchExpandedLyricList = AppSettings.defaultNotchExpandedLyricList
        settings.notchExpandedLyricListLines = AppSettings.defaultNotchExpandedLyricListLines
        settings.notchExpandedShowsLyricsOffset = AppSettings.defaultNotchExpandedShowsLyricsOffset
        settings.notchExpandedShowsArtwork = AppSettings.defaultNotchExpandedShowsArtwork
        settings.notchExpandedShowsTrackTitle = AppSettings.defaultNotchExpandedShowsTrackTitle
        settings.notchExpandedShowsArtist = AppSettings.defaultNotchExpandedShowsArtist
        settings.notchExpandedShowsAlbum = AppSettings.defaultNotchExpandedShowsAlbum
        settings.notchExpandedShowsQuickActions = AppSettings.defaultNotchExpandedShowsQuickActions
        settings.notchQuickSlots = .default
        settings.notchLyricRowShowsArtwork = AppSettings.defaultNotchLyricRowShowsArtwork
        settings.notchLyricRowArtworkPosition = AppSettings.defaultNotchLyricRowArtworkPosition
        settings.notchLyricsAlignment = AppSettings.defaultNotchLyricsAlignment
        settings.notchLyricsColor = AppSettings.defaultNotchLyricsColor
        settings.notchLyricsColorHex = AppSettings.defaultNotchLyricsColorHex
        settings.notchSecondaryLine = AppSettings.defaultNotchSecondaryLine
        settings.notchSecondaryFallback = AppSettings.defaultNotchSecondaryFallback
        // 「卡拉OK效果」在「歌词行」浮层里,同属内容开关。
        settings.notchLyricsKaraoke = AppSettings.defaultNotchLyricsKaraoke
        // 「字体」组三项。它们是字形、不是宽度那类结构性尺寸,按钮自报的排除范围「不含宽度和「灵动岛歌词」开关」
        // 里也没有它们 —— 进重置(重置覆盖闸也会盯着这三个 defaultNotch* 常量)。
        settings.notchFontFamilyName = AppSettings.defaultNotchFontFamilyName
        settings.notchFontWeight = AppSettings.defaultNotchFontWeight
        settings.notchFontSize = AppSettings.defaultNotchFontSize
        // 歌词行「高度」同样进重置:按钮自报的排除范围只有宽度和「灵动岛歌词」开关,它不在里面。
        settings.notchLyricRowHeight = AppSettings.defaultNotchLyricRowHeight
        settings.notchCenteredControls = AppSettings.defaultNotchCenteredControls
        settings.notchHeight = AppSettings.defaultNotchHeight
        settings.notchTopRowHeight = AppSettings.defaultNotchTopRowHeight
        settings.notchArtworkInset = NotchEarInsets.initial
        settings.notchEqualizerInset = NotchEarInsets.initial
        settings.notchInlineHeader = AppSettings.defaultNotchInlineHeader
        // 「行为」组的开关都进重置:这颗按钮叫「恢复默认风格与开关」,界面自报的排除范围只有
        // "不含宽度和「灵动岛歌词」开关"。
        settings.notchHideDuringScreenCapture = AppSettings.defaultNotchHideDuringScreenCapture
        settings.notchHideWhenNotPlaying = AppSettings.defaultNotchHideWhenNotPlaying
        settings.notchCollapseLyricsWhenNoLyrics = AppSettings.defaultNotchCollapseLyricsWhenNoLyrics
        settings.notchCollapsesDuringAds = AppSettings.defaultNotchCollapsesDuringAds
        settings.notchHideInFullScreen = AppSettings.defaultNotchHideInFullScreen
        settings.notchShowOnLockScreen = AppSettings.defaultNotchShowOnLockScreen
        settings.notchListenMilestones = AppSettings.defaultNotchListenMilestones
        settings.notchShowsTrackDrop = AppSettings.defaultNotchShowsTrackDrop
        settings.notchGestures = AppSettings.defaultNotchGestures
        settings.notchVolumeBannerForVolumeKeys = AppSettings.defaultNotchVolumeBannerForVolumeKeys
        settings.notchFadeLyricRowOnHover = AppSettings.defaultNotchFadeLyricRowOnHover
        settings.notchShowsProgressLine = AppSettings.defaultNotchShowsProgressLine
        settings.notchProgressLineStyle = AppSettings.defaultNotchProgressLineStyle
    }
}

extension NotchLyricsLocation {
    /// 档名按放在哪说:下方 = 灵动岛下面另起一行,两耳 = 刘海左右两侧,中间 = 菜单栏那一行正中(有刘海时跨过刘海)。
    var displayName: String {
        switch self {
        case .lyricRow: return L10n.t("下方")
        case .ears: return L10n.t("两耳")
        case .topRow: return L10n.t("中间")
        case .hidden: return L10n.t("不显示")
        }
    }

    /// 「歌词放在」那一行的 ⓘ:只说选中这一档放在哪。
    var help: String {
        switch self {
        case .lyricRow: return L10n.t("歌词在灵动岛下面另起一行，卡片变高")
        case .ears: return L10n.t("歌词放在刘海左右两侧，逐句轮流显示")
        case .topRow: return L10n.t("歌词放在菜单栏那一行正中，有刘海时跨过刘海接着显示")
        case .hidden: return L10n.t("平时不显示歌词，悬停展开时照常显示")
        }
    }
}

extension NotchProgressLineChoice {
    var displayName: String {
        switch self {
        case .off: return L10n.t("不显示")
        case .bottom: return L10n.t("底边")
        case .ears: return L10n.t("耳朵")
        }
    }
}

// MARK: - 左右耳两个浮层

/// 一只耳朵显示什么模块。左右各一个浮层,由工具栏上对应那颗按钮打开。
///
/// 用单选列表,跟「风格」「屏幕」两个浮层同一个形态:列表点完不关,可以点着一路试过去,而下拉选中即收起。每个浮层只有 6 行
/// (约 260pt,离外壳 460 的上限还远)。
///
/// 收起态那一套耳朵(左封面、右音浪)**不在这里配**,理由见 `NotchEarModule` 上方那段。
///
/// 宽度 240 是**算出来的**。列表本身仍只要 124pt(中文)/ 136pt
/// (英文):八行两到四个字的模块名,最长英文 "Remaining" 63.0pt + 行内固定 60pt(左内边距 14 +
/// 勾列 20 + 间距 12 + 右内边距 14)。**抬到 240 的是顶上那一行「音浪」开关**(`SettingsRow` +
/// `Toggle`):`SettingsRow` 固定开销 150pt(2×14 内边距 + 20 图标列 + 3×12
/// 间距 + 12 Spacer + 54 开关)+ 标题 13pt 系统字「音浪」25.8 / "Audio Wave" 70.9 = 中文 176 /
/// **英文 221**,240 给英文留 19pt。音浪开着的那一侧,开关左边还有「跟随音乐跳动」按钮(22 + 间距 8,05 章决策 147),320 放得下。**别顺手拉回 380 去跟别的浮层"对齐"** —— 那不是对齐,是空转。
@MainActor
struct NotchEarPopover: View {
    enum Side { case left, right }
    let side: Side

    var body: some View {
        // 把这里的帮助气泡整段去掉(那两段话本来是解释"只影响播放中/
        // 展开态"+"音浪独立开关放在这里"这两件事;后者现在开关本身就在下面列表顶部,自解释,
        // 前者的信息量不足以单独留一个「?」气泡)。别再往这儿加 help 参数。
        SettingsPopoverShell(
            title: side == .left ? L10n.t("左耳") : L10n.t("右耳"),
            // 「显示内容」那一行是标题 + 下拉,240 时标题会被挤成一字一行。
            width: 320
        ) {
            NotchEarSettingsRows(side: side)
        }
    }
}

@MainActor
struct NotchEarSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var realAudio = RealAudioMeter.shared
    let side: NotchEarPopover.Side
    @Environment(\.settingsInPopover) private var inPopover

    private var current: NotchEarModule {
        side == .left ? settings.notchLeftEar : settings.notchRightEar
    }

    /// 「音浪」开关在左右耳浮层顶部各一行(工具栏没地方再加第五个入口,见 toolbar 的横向账)。
    ///
    /// 用 `SettingsRow` + `Toggle`,不跟下面 `row(_)` 共用"勾存在/消失"的视觉:这个开关是独立开关(可以跟任意模块共存,不参与那组
    /// 互斥单选),用同一套视觉、只靠一条分割线隔开容易被看成"九行单选里有一行可以跟别的同时勾"。浮层和「全部设置」抽屉都是这一行。
    /// 左右耳各有一份,但背后共享同一对全局状态(`notchShowsEqualizer` + `notchEqualizerEar`):打开这边会把 `notchEqualizerEar`
    /// 掰到这一侧、同时打开总开关(另一侧那行随之变成关);关掉只关总开关,不改哪一侧。
    /// 标题用「音浪」不写「显示音浪」:它是个开关,"显示"两个字由开关本身说,短两个字浮层也能窄 30pt(见 `NotchEarPopover` 的宽度账)。
    private var equalizerEarValue: NotchEqualizerEar { side == .left ? .left : .right }

    private var showsEqualizerHere: Bool {
        settings.notchShowsEqualizer && settings.notchEqualizerEar == equalizerEarValue
    }

    /// ⓘ 交代两侧是同一个开关:左右两张卡上下排着,不说的话会以为两边能同时开。
    /// 开关左边那颗小圆钮点开「跟随音乐跳动」浮层(`followsAudioButton`);搜「跟随音乐跳动」时点亮的是这一行。
    private var equalizerRow: some View {
        SettingsRow(icon: "waveform", title: L10n.t("音浪"), help: L10n.t("同一时间只能显示在一侧")) {
            HStack(spacing: 8) {
                followsAudioButton
                SettingsSwitch(isOn: Binding(
                    get: { showsEqualizerHere },
                    set: { on in
                        if on {
                            settings.notchEqualizerEar = equalizerEarValue
                            settings.notchShowsEqualizer = true
                        } else {
                            settings.notchShowsEqualizer = false
                        }
                    }))
            }
        }
        .settingsSearchHighlight(title: showsFollowsAudioButton ? L10n.t("跟随音乐跳动") : nil)
    }

    /// 「跟随音乐跳动」从属于音浪:只在音浪贴这一侧、系统支持进程级 tap(macOS 14.2+)时有入口,音浪关着时按钮不出现。
    private var showsFollowsAudioButton: Bool { showsEqualizerHere && RealAudioMeter.isSupported }

    /// 音浪那一行开关左边的小圆钮,点开 `NotchFollowsAudioPopover`。见 05 章决策 147。
    @ViewBuilder
    private var followsAudioButton: some View {
        if showsFollowsAudioButton {
            SettingsGlassPopoverButton(label: L10n.t("跟随音乐跳动"), tint: followsAudioTint) {
                NotchFollowsAudioPopover()
            }
        }
    }

    private var followsAudioTint: Color? {
        guard settings.notchEqualizerFollowsAudio else { return nil }
        return realAudio.likelyDenied ? .orange : .accentColor
    }

    // 一框:音浪一行开关(「跟随音乐跳动」在开关左边那颗按钮的浮层里),这一侧显示什么一行下拉(选其一;选「不显示」就空着),
    // 选了歌词模块时下面一句按两耳组合说的说明(同「歌词放在」那一句)。两只耳朵恒等宽,宽度只由编辑台调整条和「宽度」组调。
    // 耳朵里的歌词怎么对齐、两耳一起放歌词都在「歌词行」组的「歌词放在」下面(05 章决策 172),这里不再各放一行。
    // 说明写在行下、不用 ⓘ:要一眼看到,ⓘ 还会占掉行名和下拉那 166pt 里的 20pt。
    //
    // 浮层里拆成两框(音浪 / 显示内容和它的说明),一列放不下时可以排到不同列(`SettingsRowGroupStack` 分列,
    // 14 章决策 248);抽屉里仍是一框。
    var body: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup { equalizerRow }
                SettingsRowGroup { VStack(spacing: 0) { moduleRows } }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    equalizerRow
                    CardDivider()
                    moduleRows
                }
            }
        }
    }

    /// 「显示内容」下拉和它下面那句说明,同一框、不拆开。
    @ViewBuilder private var moduleRows: some View {
        SettingsRow(icon: "rectangle.lefthalf.inset.filled", title: L10n.t("显示内容")) {
            // 顺序直接用 allCases(声明序),不另抄一份数组 —— 抄一份的话以后往枚举里加一个
            // 模块,这里不加就是"设置里选不到的合法值"。
            SettingsGlassMenuPicker(
                selection: Binding(get: { current }, set: { select($0) }),
                options: NotchEarModule.allCases,
                label: \.displayName,
                compact: true
            )
        }
        if current.earLyric != nil,
           let note = NotchEarModule.earLyricsNote(left: settings.notchLeftEar, right: settings.notchRightEar) {
            SettingsNote { Text(note) }
        }
    }

    /// 下拉选中哪个就是哪个(「不显示」= `NotchEarModule.none`)。写全 `NotchEarModule.none`,别缩成 `.none`:这个枚举有个
    /// 成员就叫 `none`,而 `.none` 同时也是 `Optional` 的成员,挪进可选上下文含义会静默换成"空值"。
    /// 记忆的记与清在 `AppSettings.setNotchEarModule`(调试深链同一条路)。
    private func select(_ module: NotchEarModule) {
        settings.setNotchEarModule(module, left: side == .left)
    }
}

/// 「耳朵里对齐」:耳朵里的句子放得下时靠中间(贴刘海)还是靠两侧(贴屏幕外侧),左右耳共用。有耳朵放歌词类模块时
/// (含只放「下一句」的那只,`NotchLyricLookReach.earAlignment`)出现在「歌词行」组里(浮层与抽屉同一份),左右耳浮层不再各放一行。
/// 见 05 章决策 168、172。
@MainActor
struct NotchEarLyricsAlignmentRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(icon: "text.aligncenter", title: L10n.t("耳朵里对齐")) {
            SettingsGlassTabPicker(selection: $settings.notchEarLyricsAlignment,
                                   options: NotchEarLyricsAlignment.allCases,
                                   label: \.displayName,
                                   compact: true)
        }
    }
}

/// 灵动岛音浪那一行按钮点开的浮层:「跟随音乐跳动」开关和说明,疑似没授权时下面一行橙字提示 +「打开系统设置」。
/// 打开开关的那一下系统弹「仅系统录音」授权框(`RealAudioMeter` 订阅这个开关去要)。宽度同左右耳浮层。
@MainActor
struct NotchFollowsAudioPopover: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var realAudio = RealAudioMeter.shared

    var body: some View {
        SettingsPopoverShell(title: L10n.t("音浪"), width: 320) {
            SettingsRowGroup {
                VStack(spacing: 0) { rows }
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        SettingsRow(icon: "speaker.wave.2", title: L10n.t("跟随音乐跳动"),
                    subtitle: L10n.t("按播放器正在播放的声音跳动，需允许 Lyrimuse 录制系统音频；只读取音量，不保存声音")) {
            SettingsSwitch(isOn: $settings.notchEqualizerFollowsAudio)
        }
        if settings.notchEqualizerFollowsAudio && realAudio.likelyDenied {
            CardDivider()
            // 提示和按钮上下排:浮层只有 320 宽,并排时英文按钮会截尾、提示折成五行。图标列放警告图标,跟触控栏「输入时收起」没授权那一行同一种写法。
            SettingsRawRow(insetToText: true, icon: "exclamationmark.triangle") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("未读到声音，请在系统设置中允许 Lyrimuse 录制系统音频"))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.t("打开系统设置")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            ExternalOpener.open(url)
                        }
                    }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }
}

// MARK: - 「屏幕」浮层

/// 「🖥 屏幕」浮层。跟「风格」同一个形态(单选列表),理由见 NotchStylePopover。
///
/// 「显示在」那一行(屏幕),放在「行为」浮层和抽屉「行为」组最上面(`NotchBehaviorSettingsRows`)。
///
/// 「所有屏幕」从一个独立的 Toggle 并进了这个选择:它跟"选哪一块屏"
/// 本来就是同一个问题的几个互斥答案 —— 拆成"下拉 + 一个会把下拉整个禁用掉的开关"是把一个
/// 选择硬掰成两个控件,还得额外写一句"开启后上面的指定屏幕不再起作用"来解释它们的关系。
/// 现在是一行「显示在」+ 下拉(浮层往上弹、高度有限,单选列表会撑高),那条并法原样保留。
/// 下拉里有 `NSScreen.localizedName`,运行时才知道多长:这一行标题先排满一行(`titleKeepsLine`),
/// 放不下的名字在胶囊里中间截断。
@MainActor
struct NotchScreenSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    var onScreenChange: () -> Void
    /// 画成开关小块那样的一格(「行为」浮层的三列网格里排第一格),不是一整行。浮层高度封顶在舞台上方的空间里,
    /// 单独占一行会让网格多出一行、要滚才看得全。
    var asTile = false

    /// 下拉/列表里的选项来源。用 @State 快照而不是每次 body 现读 NSScreen.screens:
    /// 插拔显示器时 SwiftUI 不会因为一个全局数组变了就重算 body,得靠下面那条
    /// didChangeScreenParameters 通知显式刷新。
    @State private var availableScreens: [NSScreen] = NSScreen.screens

    /// 「所有屏幕」「跟随当前窗口」在这个列表里的哨兵 tag。屏幕的真实 tag 是 ScreenIdentity 给的 UUID 串,
    /// 不可能撞上这两个值;空串已经被「自动」占了。
    private static let allScreensTag = "__all_screens__"
    private static let followActiveTag = "__follow_active_window__"

    /// 下拉里的各项:自动、跟随当前窗口、全部屏幕、接着的每块屏。存着的那块屏现在没接着时补一项「已断开的屏幕」 ——
    /// 少了它,没有任何一项是选中的,看起来像设置丢了,而实际上偏好还在、屏幕插回来就会恢复。
    private var screenOptions: [(tag: String, name: String)] {
        var options: [(tag: String, name: String)] = [
            ("", L10n.t("自动")), (Self.followActiveTag, L10n.t("跟随当前窗口")), (Self.allScreensTag, L10n.t("全部屏幕")),
        ]
        for screen in availableScreens {
            if let id = ScreenIdentity.id(of: screen) { options.append((id, screen.localizedName)) }
        }
        if !settings.notchAllScreens, !settings.notchFollowsActiveScreen, !settings.notchScreenID.isEmpty,
           ScreenIdentity.screen(withID: settings.notchScreenID) == nil {
            options.append((settings.notchScreenID, L10n.t("已断开的屏幕")))
        }
        return options
    }

    /// 当前选中的是哪一项。三个设置项还是各存各的(notchAllScreens 有自己的订阅方 NotchMirrorManager,
    /// notchFollowsActiveScreen 由主灵动岛订阅),这里只是把它们合成一个选择呈现出来。
    private var selection: String {
        if settings.notchAllScreens { return Self.allScreensTag }
        if settings.notchFollowsActiveScreen { return Self.followActiveTag }
        return settings.notchScreenID
    }

    // 一行「显示在 [下拉]」,说明在这一行的 ⓘ 里(浮层和抽屉两个宿主都看得到)。别做成没有行名、居中铺开的下拉:
    // 放进抽屉那张宽卡里就是一个孤零零浮在中间的框,看不出在选什么。
    var body: some View {
        Group {
            if asTile {
                SettingsControlCell(icon: "display", title: L10n.t("显示在"),
                                    help: L10n.t("「自动」优先带刘海的屏幕；指定的屏幕断开时暂按「自动」显示")) { picker }
                    // 搜索目录里这一项按「屏幕」登记。
                    .settingsSearchHighlight(title: L10n.t("屏幕"))
            } else {
                SettingsRowGroup {
                    SettingsRow(
                        icon: "display",
                        title: L10n.t("显示在"),
                        help: L10n.t("「自动」优先带刘海的屏幕；指定的屏幕断开时暂按「自动」显示"),
                        titleKeepsLine: true
                    ) { picker }
                    .settingsSearchHighlight(title: L10n.t("屏幕"))
                }
            }
        }
        // 设置页开着的时候插拔显示器,列表里的选项要跟着变。
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            availableScreens = NSScreen.screens
        }
    }

    private var picker: some View {
        let options = screenOptions
        return SettingsGlassMenuPicker(
            selection: Binding(get: { selection }, set: { apply($0) }),
            options: options.map(\.tag),
            label: { tag in options.first { $0.tag == tag }?.name ?? "" },
            compact: true,
            truncatesTitle: true
        )
    }

    /// 只写设置:主灵动岛自己订阅 `notchScreenID`(`NotchLyricsWindowController` init),这里不碰它的 `.shared`。
    private func apply(_ tag: String) {
        let allScreens = (tag == Self.allScreensTag)
        let follows = (tag == Self.followActiveTag)
        var changed = false
        if settings.notchAllScreens != allScreens {
            settings.notchAllScreens = allScreens
            changed = true
        }
        if settings.notchFollowsActiveScreen != follows {
            settings.notchFollowsActiveScreen = follows
            changed = true
        }
        // 选具体屏幕 / 自动时顺手把另两项关掉(上面两句已经做了),否则选了没反应。选跟随时留着原来指定的屏,换回来还在。
        if !allScreens, !follows, settings.notchScreenID != tag {
            settings.notchScreenID = tag
            changed = true
        }
        guard changed else { return }
        onScreenChange()
    }
}
