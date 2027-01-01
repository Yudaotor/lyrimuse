import LyrimuseCore
import SwiftUI

// 灵动岛「预设」:编辑台工具栏第一颗「预设」浮层与「全部设置」抽屉「预设」组同一份视图(`NotchPresetSettingsRows`)。
// 内置预设画成示意卡,点一下整套套用;下面「我的预设」跟悬浮歌词「我的主题」共用 `PresetLibrarySection`。
// 判「当前是哪套」按设置值现算(`NotchStylePreset.matches`),不存选中的 id。见 05 章决策 178。

enum NotchPresetGalleryMetrics {
    /// 内置预设一行排完:浮层从舞台上沿往上弹,高度封顶在按钮那一行到屏幕顶的空间里,两行卡在设置窗口靠近
    /// 屏幕顶时第二行要滚才看得见(同悬浮歌词「主题」一行排完的理由)。
    static let columns = Array(repeating: GridItem(.flexible(minimum: 64, maximum: 160), spacing: 8, alignment: .top), count: NotchStylePreset.BuiltInID.all.count)
    static let rowSpacing: CGFloat = 10
    static let tileHeight: CGFloat = 46
    static let cornerRadius: CGFloat = 8
}

/// 一张预设卡的示意缩略图:一小段屏幕顶边(菜单栏 + 刘海 + 壁纸),上面挂着按这套的值画的灵动岛平时那一态 ——
/// 背景按风格上色、两耳按模块画小图标或短条、歌词画成一两根圆角条,宽窄按 `NotchStylePreset.thumbnailCardWidth`。
/// 只读预设值、不读正在放的歌。
///
/// `scale` 是画大一号时的倍数:线宽、字号、圆角和各块尺寸都按它乘了再画,放大的卡里音浪符号不发虚(别在外面套
/// `scaleEffect`)。`showsNotch` 关掉时不画刘海那块黑、两耳之间不留空当(没有真刘海的屏幕上灵动岛就是这样)。见 05 章决策 193。
struct NotchPresetThumbnail: View {
    let preset: NotchStylePreset
    var scale: CGFloat = 1
    var showsNotch = true
    var glassStyle: LyricsGlassStyle = AppSettings.defaultNotchGlassStyle
    var glassTuning = LyricsGlassTuning()

    private static let accent = Color(red: 1.0, green: 0.62, blue: 0.48)
    private static let menuBarHeight: CGFloat = 11
    private static let notchWidth: CGFloat = 30

    /// 按 1 倍时的尺寸乘上 `scale`。
    private func u(_ value: CGFloat) -> CGFloat { value * scale }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let location = preset.lyricsLocation(NotchStylePreset.earRules)
            let cardWidth = CGFloat(preset.thumbnailCardWidth(
                tileWidth: Double(width / scale), minCard: Double(Self.notchWidth + 32),
                factorySteady: AppSettings.defaultNotchContentWidth, factoryExpanded: AppSettings.defaultNotchExpandedContentWidth)) * scale
            ZStack(alignment: .top) {
                backdrop
                Rectangle().fill(Color.white.opacity(0.55)).frame(height: u(Self.menuBarHeight))
                    .frame(maxHeight: .infinity, alignment: .top)
                card(width: cardWidth, location: location)
            }
        }
    }

    private var backdrop: some View {
        LinearGradient(colors: [Color(red: 0.96, green: 0.80, blue: 0.62), Color(red: 0.52, green: 0.42, blue: 0.52)],
                       startPoint: .top, endPoint: .bottom)
    }

    private var rowHeight: CGFloat { u(preset.secondaryLine == .off ? 12 : 18) }

    private func card(width: CGFloat, location: NotchLyricsLocation) -> some View {
        let below = location == .lyricRow
        let height = u(Self.menuBarHeight) + (below ? rowHeight : 0)
            + (preset.showsProgressLine && preset.progressLineStyle == .bottom && !below ? u(3) : 0)
        let radius = u(preset.cornerRadius == NotchOutline.notchRadiusSetting ? 3 : 6)
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
        return ZStack(alignment: .top) {
            if preset.cardStyle == "frostedGlass" {
                LyricsPanelGlass(shape: shape, style: glassStyle, tuning: glassTuning, radius: radius, extendsAboveCard: true)
                    .clipShape(shape)
            } else {
                shape.fill(cardFill)
            }
            VStack(spacing: 0) {
                topRow(width: width, location: location)
                    .frame(height: u(Self.menuBarHeight))
                if below { lyricRow.frame(height: rowHeight) }
            }
            .padding(.horizontal, u(5))
            if preset.showsProgressLine { progressLine(width: width, height: height) }
            if showsNotch {
                RoundedRectangle(cornerRadius: u(2.5), style: .continuous).fill(Color.black)
                    .frame(width: u(Self.notchWidth), height: u(Self.menuBarHeight))
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
    }

    private var cardFill: AnyShapeStyle {
        switch preset.cardStyle {
        case "solidBlack": return AnyShapeStyle(Color.black)
        case "darkGradient":
            return AnyShapeStyle(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
        default:
            return AnyShapeStyle(LinearGradient(colors: [Color(red: 0.55, green: 0.24, blue: 0.30), Color(red: 0.24, green: 0.13, blue: 0.24)],
                                                startPoint: .leading, endPoint: .trailing))
        }
    }

    /// 刘海两侧:左耳、右耳,歌词放「中间」时一根条从刘海左边接到右边。
    private func topRow(width: CGFloat, location: NotchLyricsLocation) -> some View {
        HStack(spacing: u(3)) {
            ear(preset.leftEar, side: "left")
            if location == .topRow && showsNotch { lyricBar(fill: 0.5).frame(maxWidth: .infinity) } else { Spacer(minLength: 0) }
            if location == .topRow && !showsNotch {
                lyricBar(fill: 0.55).frame(width: u(26))
            } else if preset.centeredControls && !showsNotch {
                HStack(spacing: u(2)) {
                    ForEach(["backward.fill", "pause.fill", "forward.fill", "heart"], id: \.self) { symbol in
                        Image(systemName: symbol)
                    }
                }
                .font(.system(size: u(4.5), weight: .semibold))
                .foregroundStyle(.white)
            } else {
                Color.clear.frame(width: showsNotch ? u(Self.notchWidth - 4) : 0)
            }
            if location == .topRow && showsNotch { lyricBar(fill: 0).frame(maxWidth: .infinity) } else { Spacer(minLength: 0) }
            ear(preset.rightEar, side: "right")
        }
    }

    @ViewBuilder
    private func ear(_ module: String, side: String) -> some View {
        let wave = preset.showsEqualizer && preset.equalizerEar == side && module != "controls"
        HStack(spacing: u(2)) {
            if wave, side == "right" { moduleGlyph(module) }
            if wave {
                Image(systemName: "waveform").font(.system(size: u(6), weight: .bold)).foregroundStyle(Self.accent)
            }
            if !wave || side == "left" { moduleGlyph(module) }
        }
    }

    @ViewBuilder
    private func moduleGlyph(_ module: String) -> some View {
        switch module {
        case "none":
            EmptyView()
        case "artwork":
            RoundedRectangle(cornerRadius: u(1.5)).fill(LinearGradient(
                colors: ThemeSwatch.coverHintColors.map { Color(nsColor: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: u(7), height: u(7))
        case "controls":
            Image(systemName: "playpause.fill").font(.system(size: u(6))).foregroundStyle(.white.opacity(0.9))
        case "lyrics", "currentLine", "nextLine":
            Capsule().fill(Self.accent.opacity(0.9)).frame(width: u(12), height: u(2.5))
        case "title":
            Capsule().fill(Color.white.opacity(0.9)).frame(width: u(11), height: u(2.5))
        default:
            Capsule().fill(Color.white.opacity(0.55)).frame(width: u(8), height: u(2.5))
        }
    }

    /// 下方歌词行:一根主条(卡拉OK 开着时前半截染强调色),副行开着时下面再一根淡的;封面开着时在一侧画一枚。
    private var lyricRow: some View {
        let alignment: HorizontalAlignment = preset.lyricsAlignment == "center" ? .center
            : preset.lyricsAlignment == "trailing" ? .trailing : .leading
        return HStack(spacing: u(3)) {
            if preset.lyricRowShowsArtwork, preset.lyricRowArtworkPosition == "left" { rowArtwork }
            VStack(alignment: alignment, spacing: u(2.5)) {
                lyricBar(fill: preset.lyricsKaraoke ? 0.55 : 1).frame(width: u(30))
                if preset.secondaryLine != .off {
                    Capsule().fill(Color.white.opacity(0.35)).frame(width: u(22), height: u(2))
                }
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
            if preset.lyricRowShowsArtwork, preset.lyricRowArtworkPosition != "left" { rowArtwork }
        }
    }

    private var rowArtwork: some View {
        RoundedRectangle(cornerRadius: u(1.5)).fill(LinearGradient(
            colors: ThemeSwatch.coverHintColors.map { Color(nsColor: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: u(9), height: u(9))
    }

    /// 一根歌词条:前 `fill` 染强调色(已唱),其余白色。
    private func lyricBar(fill: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.85))
                Capsule().fill(Self.accent).frame(width: geo.size.width * fill)
            }
        }
        .frame(height: u(3))
    }

    @ViewBuilder
    private func progressLine(width: CGFloat, height: CGFloat) -> some View {
        if preset.progressLineStyle == .bottom {
            Rectangle().fill(Self.accent).frame(width: width * 0.4, height: u(1.2))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        } else {
            HStack {
                Rectangle().fill(Self.accent).frame(width: u(1.2), height: height * 0.6)
                Spacer()
                Rectangle().fill(Self.accent).frame(width: u(1.2), height: height * 0.6)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

/// 一张预设卡:上面示意缩略图,下面名字。当前对得上的那张描强调色边框、名字加粗。`badge` 叠在缩略图右上角
/// (「自定义」那张标「点一下能存」);`help` 不给就用名字。
///
/// `previewID` 给了的卡,指针停上去时编辑台的预览画成这一套(`NotchPresetHoverPreview`);「自定义」那张就是当前设置,不给。
/// 点任何一张都先做它的事、再清掉悬停预览(05 章决策 192)。
struct NotchPresetCard: View {
    let preset: NotchStylePreset
    let glassStyle: LyricsGlassStyle
    let glassTuning: LyricsGlassTuning
    let isCurrent: Bool
    var badge: String?
    var help: String?
    var previewID: String?
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button {
            action()
            NotchPresetHoverPreview.shared.clear()
        } label: {
            VStack(spacing: 5) {
                NotchPresetThumbnail(preset: preset, showsNotch: !preset.centeredControls && !preset.lyricsInTopRow,
                                     glassStyle: glassStyle, glassTuning: glassTuning)
                    .frame(maxWidth: .infinity)
                    .frame(height: NotchPresetGalleryMetrics.tileHeight)
                    .clipShape(RoundedRectangle(cornerRadius: NotchPresetGalleryMetrics.cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: NotchPresetGalleryMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: isCurrent ? 2 : 0.5)
                    )
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            Image(systemName: badge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.accentColor))
                                .padding(4)
                        }
                    }
                Text(preset.name)
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            isHovering = inside
            if let previewID { NotchPresetHoverPreview.shared.hover(previewID, inside: inside) }
        }
        // 指针还停在卡上时卡片没了(删掉、浮层收起):照离开算,不让预览停在这一套上。
        .onDisappear {
            if isHovering, let previewID { NotchPresetHoverPreview.shared.hover(previewID, inside: false) }
        }
        .help(help ?? preset.name)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var borderColor: Color {
        if isCurrent { return .accentColor }
        return Color.primary.opacity(isHovering ? 0.35 : 0.12)
    }
}

/// 「预设」那一组:内置预设 + 「我的预设」。浮层和抽屉同一份。
@MainActor
struct NotchPresetSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.settingsInPopover) private var inPopover

    var body: some View {
        let rules = NotchStylePreset.earRules
        let current = NotchStylePreset.current(settings)
        let isUnsaved = NotchStylePreset.firstMatch(for: current, in: NotchStylePreset.known(settings), rules: rules) == nil
        let restorable = UnsavedNotchPresetSnapshot.restorable(settings)
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: NotchPresetGalleryMetrics.columns, spacing: NotchPresetGalleryMetrics.rowSpacing) {
                ForEach(NotchStylePreset.builtInPresets) { preset in
                    NotchPresetCard(preset: preset, glassStyle: settings.notchGlassStyle, glassTuning: settings.notchGlassTuning,
                                    isCurrent: preset.matches(current, rules: rules),
                                    help: NotchStylePreset.builtInHelp(preset.id), previewID: preset.id) {
                        preset.applyKeepingUnsaved(to: settings)
                    }
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, 12)
            // 浮层里没存过预设、也没有待存 / 可恢复的那套时整段不画:只剩一句提示,往上弹的浮层放不下。抽屉里照旧显示。
            if !(inPopover && !isUnsaved && restorable == nil && settings.customNotchPresets.isEmpty) {
                CardDivider()
                PresetLibrarySection(
                    texts: PresetLibraryTexts(
                        title: L10n.t("我的预设"),
                        unsavedHelp: L10n.t("当前设置尚未保存，点按保存为预设"),
                        restorableHelp: L10n.t("应用预设前手动调整的设置，点按即可恢复"),
                        namingPlaceholder: L10n.t("为当前设置命名"),
                        renamingPlaceholder: L10n.t("预设名称"),
                        overwrite: L10n.t("用当前设置覆盖"),
                        emptyHint: L10n.t("调整设置后，此处将出现「自定义」，点按即可保存为预设"),
                        contextHint: L10n.t("右键点按预设可重命名、用当前设置覆盖或删除")),
                    columns: NotchPresetGalleryMetrics.columns, rowSpacing: NotchPresetGalleryMetrics.rowSpacing,
                    saved: $settings.customNotchPresets,
                    isUnsaved: isUnsaved, restorable: restorable,
                    snapshot: { name in NotchStylePreset.current(settings, name: name) },
                    isCurrent: { $0.matches(current, rules: rules) },
                    apply: { preset in preset.applyKeepingUnsaved(to: settings) },
                    restore: { _ in UnsavedNotchPresetSnapshot.restore(settings) }
                ) { preset, isCurrent, badge, help, action in
                    NotchPresetCard(preset: preset, glassStyle: settings.notchGlassStyle, glassTuning: settings.notchGlassTuning,
                                    isCurrent: isCurrent, badge: badge, help: help,
                                    previewID: Self.previewID(preset, restorable: restorable, saved: settings.customNotchPresets),
                                    action: action)
                }
            }
        }
        // 浮层收起、抽屉合上:悬停预览跟着清掉。
        .onDisappear { NotchPresetHoverPreview.shared.clear() }
    }

    /// 「我的预设」那段里一张卡悬停时预览哪套:「之前的自定义」、自存的各用各的,「自定义」那张就是当前设置、不预览。
    private static func previewID(_ preset: NotchStylePreset, restorable: NotchStylePreset?, saved: [NotchStylePreset]) -> String? {
        if preset.id == restorable?.id { return NotchPresetHoverPreview.restoreID }
        return saved.contains { $0.id == preset.id } ? preset.id : nil
    }
}

/// 工具栏第一行「预设」入口的浮层。四张卡一行,浮层宽 520。
struct NotchPresetPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("预设"), width: 520) {
            NotchPresetSettingsRows()
        }
    }
}
