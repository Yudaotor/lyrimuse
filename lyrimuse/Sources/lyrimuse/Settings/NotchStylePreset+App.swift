import Foundation
import LyrimuseCore

// 灵动岛「预设」在 App 这边的一半:跟 AppSettings 之间打包 / 套用、内置预设的名字和悬停说明、「之前的自定义」。
// 数据和判等规则在 Core `NotchStylePreset`。所有「点一下套用预设」的入口(编辑台「预设」浮层、「全部设置」抽屉、
// 菜单栏面板快捷设置、深链)都走 `applyKeepingUnsaved`。

extension NotchStylePreset {
    /// 判等用的耳朵规则,读 `NotchEarModule` 自己的两个属性;认不出的模块按不画歌词、不让位音浪。
    static let earRules = EarRules(
        earLyric: { NotchEarModule(rawValue: $0)?.earLyric },
        yieldsEqualizer: { NotchEarModule(rawValue: $0)?.yieldsEqualizer ?? false })

    /// 内置六套,名字按当前界面语言现取。必须是计算属性:`L10n.t` 存进静态常量会冻在第一次访问时的语言上。
    static var builtInPresets: [NotchStylePreset] {
        builtIns.map { preset in
            var named = preset
            named.name = builtInName(preset.id) ?? preset.id
            return named
        }
    }

    static func builtInName(_ id: String) -> String? {
        switch id {
        case BuiltInID.standard: return L10n.t("默认")
        case BuiltInID.minimal: return L10n.t("极简")
        case BuiltInID.flush: return L10n.t("贴顶")
        case BuiltInID.full: return L10n.t("完整")
        case BuiltInID.centered: return L10n.t("居中控制")
        case BuiltInID.centeredLyrics: return L10n.t("居中歌词")
        default: return nil
        }
    }

    /// 内置预设卡的悬停说明:这套长什么样,一句话。
    static func builtInHelp(_ id: String) -> String? {
        switch id {
        case BuiltInID.standard: return L10n.t("封面色卡片，左耳封面，歌词在下方")
        case BuiltInID.minimal: return L10n.t("纯黑胶囊平时不显示歌词")
        case BuiltInID.flush: return L10n.t("不往下伸，歌词在刘海两侧轮流显示")
        case BuiltInID.full: return L10n.t("两耳显示歌名和歌手，歌词带下一句")
        case BuiltInID.centered: return L10n.t("无刘海屏幕上，播放控制和歌词居中显示")
        case BuiltInID.centeredLyrics: return L10n.t("歌词显示在封面和音浪之间")
        default: return nil
        }
    }

    /// 当前设置打包成一套无名预设:判断「当前是哪套」、存为我的预设、用当前设置覆盖、记「之前的自定义」都读它。
    @MainActor
    static func current(_ s: AppSettings, name: String = "") -> NotchStylePreset {
        var p = factoryDefault
        p.id = UUID().uuidString
        p.name = name
        p.cardStyle = s.notchCardStyle.rawValue
        p.expandedCardStyle = s.notchExpandedCardStyle?.rawValue
        p.cornerRadius = s.notchCornerRadius
        p.expandedCornerRadius = s.notchExpandedCornerRadius
        p.showsProgressLine = s.notchShowsProgressLine
        p.progressLineStyle = s.notchProgressLineStyle
        p.showLyrics = s.notchShowLyrics
        p.lyricsInTopRow = s.notchLyricsInTopRow
        p.centeredControls = s.notchCenteredControls
        p.leftEar = s.notchLeftEar.rawValue
        p.rightEar = s.notchRightEar.rawValue
        p.showsEqualizer = s.notchShowsEqualizer
        p.equalizerEar = s.notchEqualizerEar.rawValue
        p.earLyricsAlignment = s.notchEarLyricsAlignment
        p.lyricsAlignment = s.notchLyricsAlignment.rawValue
        p.lyricsColor = s.notchLyricsColor
        p.lyricsKaraoke = s.notchLyricsKaraoke
        p.secondaryLine = s.notchSecondaryLine
        p.secondaryFallback = s.notchSecondaryFallback
        p.lyricRowShowsArtwork = s.notchLyricRowShowsArtwork
        p.lyricRowArtworkPosition = s.notchLyricRowArtworkPosition.rawValue
        p.fadeLyricRowOnHover = s.notchFadeLyricRowOnHover
        p.expandedShowsNextLine = s.notchExpandedShowsNextLine
        p.expandedLyricList = s.notchExpandedLyricList
        p.expandedLyricListLines = s.notchExpandedLyricListLines
        p.expandedShowsControls = s.notchExpandedShowsControls
        p.expandedShowsLyricsOffset = s.notchExpandedShowsLyricsOffset
        p.expandedShowsQuickActions = s.notchExpandedShowsQuickActions
        p.expandedShowsArtwork = s.notchExpandedShowsArtwork
        p.expandedShowsTrackTitle = s.notchExpandedShowsTrackTitle
        p.expandedShowsArtist = s.notchExpandedShowsArtist
        p.expandedShowsAlbum = s.notchExpandedShowsAlbum
        p.collapsesWhenPaused = s.notchCollapsesWhenPaused
        p.collapseLyricsWhenNoLyrics = s.notchCollapseLyricsWhenNoLyrics
        p.collapsesDuringAds = s.notchCollapsesDuringAds
        p.showsTrackDrop = s.notchShowsTrackDrop
        p.listenMilestones = s.notchListenMilestones
        return p
    }

    /// 整套写进设置:当前设置已经对得上这一套(`matches`)时预设管的键一个都不写,「同上」这类看起来一样的写法原样留着;
    /// 对不上时只写跟现在不一样的项,清掉「两耳 / 不显示」的记忆(同「恢复默认」)。两种情况宽度都按 `widthPlan` 改:
    /// 平时宽度比建议最小宽度窄才抬、比建议最大宽度宽才压,上一次被极简压窄、之后没手调过的先回到压之前的平时宽度
    /// (`NotchWidthsBeforeNarrowing`);前四套的展开宽度按预设修改。走编辑台唯一的落盘路径。预设范围外的键一律不碰。
    /// 「歌词放在」的写入顺序同 `AppSettings.notchLyricsLocation`:进两耳先换耳朵再写三档,否则先写三档再换耳朵,
    /// 中间那一拍歌词行不会冒出来。写什么由 Core `applyOutcome` 定,悬停预览(`previewLook`)按同一份结果写进副本。
    @MainActor
    func apply(to s: AppSettings) {
        commit(applyOutcome(current: NotchStylePreset.current(s), widths: UnsavedNotchPresetSnapshot.widths(s),
                            remembered: NotchWidthsBeforeNarrowing.load(), rules: NotchStylePreset.earRules), to: s)
    }

    /// 按算好的结果落盘:套用和套回「之前的自定义」都走这里。
    @MainActor
    fileprivate func commit(_ outcome: NotchPresetOutcome, to s: AppSettings) {
        // 窗口先撑宽,整组键和宽度写完再算一次灵动岛几何,别逐键重算(见 `NotchLyricsWindowController.batchingGeometry`)。
        let after = outcome.resultingWidths(current: UnsavedNotchPresetSnapshot.widths(s))
        NotchLyricsWindowController.batchingGeometry(expandedWidth: CGFloat(max(after.steady, after.expanded))) {
            if outcome.writesKeys { writeKeys(to: s) }
            NotchWidthsBeforeNarrowing.save(outcome.remember)
            if let widths = outcome.widths {
                NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)
            }
        }
    }

    /// 编辑台悬停这张卡时预览读的那份设置:`s` 的不落盘副本(`AppSettings.previewCopy`),按 `apply(to:)` 同一份结果写上
    /// 预设管的键和宽度,压窄记录不记。`s` 和偏好一个字都不碰(05 章决策 192)。
    @MainActor
    func previewLook(_ s: AppSettings) -> AppSettings? {
        let outcome = applyOutcome(current: NotchStylePreset.current(s), widths: UnsavedNotchPresetSnapshot.widths(s),
                                   remembered: NotchWidthsBeforeNarrowing.load(), rules: NotchStylePreset.earRules)
        return previewLook(s, outcome: outcome)
    }

    @MainActor
    fileprivate func previewLook(_ s: AppSettings, outcome: NotchPresetOutcome) -> AppSettings? {
        guard let copy = s.previewCopy() else { return nil }
        if outcome.writesKeys { writeKeys(to: copy) }
        let widths = outcome.resultingWidths(current: UnsavedNotchPresetSnapshot.widths(s))
        NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded, to: copy)
        return copy
    }

    @MainActor
    fileprivate func writeKeys(to s: AppSettings) {
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppSettings, T>, _ value: T) {
            if s[keyPath: keyPath] != value { s[keyPath: keyPath] = value }
        }
        if s.notchEarsBeforeEarLyrics != nil { s.notchEarsBeforeEarLyrics = nil }
        if s.notchLyricsBeforeHidden != nil { s.notchLyricsBeforeHidden = nil }
        set(\.notchCardStyle, NotchCardStyle(rawValue: cardStyle) ?? AppSettings.defaultNotchCardStyle)
        set(\.notchExpandedCardStyle, expandedCardStyle.flatMap(NotchCardStyle.init(rawValue:)))
        set(\.notchCornerRadius, cornerRadius)
        set(\.notchExpandedCornerRadius, expandedCornerRadius)
        set(\.notchShowsProgressLine, showsProgressLine)
        set(\.notchCenteredControls, centeredControls)
        set(\.notchProgressLineStyle, progressLineStyle)

        let left = NotchEarModule(rawValue: leftEar) ?? AppSettings.defaultNotchLeftEar
        let right = NotchEarModule(rawValue: rightEar) ?? AppSettings.defaultNotchRightEar
        let writePlacement = {
            set(\.notchLyricsInTopRow, lyricsInTopRow)
            set(\.notchShowLyrics, showLyrics)
        }
        let writeEars = {
            set(\.notchLeftEar, left)
            set(\.notchRightEar, right)
        }
        if NotchEarModule.currentLineInEar(left: left, right: right) {
            writeEars()
            writePlacement()
        } else {
            writePlacement()
            writeEars()
        }
        set(\.notchShowsEqualizer, showsEqualizer)
        set(\.notchEqualizerEar, NotchEqualizerEar(rawValue: equalizerEar) ?? AppSettings.defaultNotchEqualizerEar)
        set(\.notchEarLyricsAlignment, earLyricsAlignment)
        set(\.notchLyricsAlignment, LyricsRestingAlignment(rawValue: lyricsAlignment) ?? AppSettings.defaultNotchLyricsAlignment)
        set(\.notchLyricsColor, lyricsColor)
        set(\.notchLyricsKaraoke, lyricsKaraoke)
        set(\.notchSecondaryLine, secondaryLine)
        set(\.notchSecondaryFallback, secondaryFallback)
        set(\.notchLyricRowShowsArtwork, lyricRowShowsArtwork)
        set(\.notchLyricRowArtworkPosition,
            NotchLyricRowArtworkPosition(rawValue: lyricRowArtworkPosition) ?? AppSettings.defaultNotchLyricRowArtworkPosition)
        set(\.notchFadeLyricRowOnHover, fadeLyricRowOnHover)
        set(\.notchExpandedShowsNextLine, expandedShowsNextLine)
        set(\.notchExpandedLyricList, expandedLyricList)
        set(\.notchExpandedLyricListLines, NotchExpandedMetrics.clampedLyricListLineCount(expandedLyricListLines))
        set(\.notchExpandedShowsControls, expandedShowsControls)
        set(\.notchExpandedShowsLyricsOffset, expandedShowsLyricsOffset)
        set(\.notchExpandedShowsQuickActions, expandedShowsQuickActions)
        set(\.notchExpandedShowsArtwork, expandedShowsArtwork)
        set(\.notchExpandedShowsTrackTitle, expandedShowsTrackTitle)
        set(\.notchExpandedShowsArtist, expandedShowsArtist)
        set(\.notchExpandedShowsAlbum, expandedShowsAlbum)
        guard !preservesBehavior else { return }
        set(\.notchCollapsesWhenPaused, collapsesWhenPaused)
        set(\.notchCollapseLyricsWhenNoLyrics, collapseLyricsWhenNoLyrics)
        set(\.notchCollapsesDuringAds, collapsesDuringAds)
        set(\.notchShowsTrackDrop, showsTrackDrop)
        set(\.notchListenMilestones, listenMilestones)
    }

    /// 所有「点一下套用预设」的入口都走这里:当前设置跟哪套都对不上(手调过、没存)时整套覆盖之后记一份「之前的自定义」,
    /// 连同这次套用把宽度从多少改到了多少(`NotchUnsavedPresetDraft`),恢复时宽度也能回去。
    @MainActor
    func applyKeepingUnsaved(to s: AppSettings) {
        UnsavedNotchPresetSnapshot.keeping(s) { apply(to: s) }
    }

    /// 内置在前、自存在后,判「当前是哪套」按这个顺序取第一套。
    @MainActor
    static func known(_ s: AppSettings) -> [NotchStylePreset] { builtInPresets + s.customNotchPresets }

    /// 当前设置对得上的那套;都对不上是 nil(「自定义」)。
    @MainActor
    static func currentMatch(_ s: AppSettings) -> NotchStylePreset? {
        firstMatch(for: current(s), in: known(s), rules: earRules)
    }

    /// 工具栏「预设」摘要、面板下拉的标题:对得上哪套报哪套的名字,都对不上报「自定义」。
    @MainActor
    static var currentLabel: String { currentMatch(AppSettings.shared)?.name ?? L10n.t("自定义") }
}

/// 套用预设、恢复默认之前那套手调、没存过的灵动岛设置。只留最近一份,本机草稿、不随配置导出(`ConfigPortability`);
/// 「我的预设」里显示成一张可恢复的卡,点一下套回去(`restore`)。
enum UnsavedNotchPresetSnapshot {
    static let key = "np:unsavedNotchPresetSnapshotJSON"

    static func loadDraft() -> NotchUnsavedPresetDraft? {
        NotchUnsavedPresetDraft.decode(UserDefaults.standard.string(forKey: key))
    }

    static func load() -> NotchStylePreset? { loadDraft()?.preset }

    static func save(_ draft: NotchUnsavedPresetDraft) {
        guard let json = draft.encodedJSON() else { return }
        UserDefaults.standard.set(json, forKey: key)
    }

    @MainActor
    static func widths(_ s: AppSettings) -> NotchUnsavedPresetDraft.Widths {
        .init(steady: s.notchContentWidth, expanded: s.notchExpandedContentWidth)
    }

    /// `body` 整套覆盖灵动岛设置(套用预设、恢复默认):覆盖之前跟哪套都对不上的那份记成「之前的自定义」。
    @MainActor
    static func keeping(_ s: AppSettings, _ body: () -> Void) {
        let unsaved = NotchStylePreset.snapshotToRemember(current: NotchStylePreset.current(s), known: NotchStylePreset.known(s),
                                                          rules: NotchStylePreset.earRules)
        let widthsBefore = widths(s)
        body()
        if let unsaved { save(.remembering(unsaved, widthsBefore: widthsBefore, widthsAfter: widths(s))) }
    }

    /// 套回「之前的自定义」:整套写回;记下它的那次套用改过宽度、而当前宽度还是改成的值时,宽度也写回套用前的。
    /// 宽度只听草稿的:当没有压窄记录那样套用(记录随之清掉),不另回到压窄前的宽度。结果由 Core `restoreOutcome` 算,
    /// 悬停预览按同一份结果写进副本。
    @MainActor
    static func restore(_ s: AppSettings) {
        guard let draft = loadDraft() else { return }
        draft.preset.commit(draft.restoreOutcome(current: NotchStylePreset.current(s), widths: widths(s),
                                                 rules: NotchStylePreset.earRules), to: s)
    }

    /// 悬停「之前的自定义」那张卡时预览读的那份设置,同 `NotchStylePreset.previewLook`;没有可恢复的那套时 nil。
    @MainActor
    static func previewLook(_ s: AppSettings) -> AppSettings? {
        guard restorable(s) != nil, let draft = loadDraft() else { return nil }
        let outcome = draft.restoreOutcome(current: NotchStylePreset.current(s), widths: widths(s), rules: NotchStylePreset.earRules)
        return draft.preset.previewLook(s, outcome: outcome)
    }

    /// 引导「选择灵动岛样式」那一步的「之前的自定义」卡(`NotchStylePreset.previousCustomCard`)。
    @MainActor
    static func onboardingCard(_ s: AppSettings) -> NotchStylePreset.PreviousCustomCard? {
        NotchStylePreset.previousCustomCard(snapshot: load(), current: NotchStylePreset.current(s), known: NotchStylePreset.known(s),
                                            rules: NotchStylePreset.earRules)
    }

    /// 「之前的自定义」那张卡此刻要不要出、出哪一份(`NotchStylePreset.restorableSnapshot`)。
    @MainActor
    static func restorable(_ s: AppSettings) -> NotchStylePreset? {
        NotchStylePreset.restorableSnapshot(load(), current: NotchStylePreset.current(s), known: NotchStylePreset.known(s),
                                            rules: NotchStylePreset.earRules)
    }
}

/// `debug/notch-look`:灵动岛真窗口临时换一套布局,只改 `AppSettings.shared` 的内存值,偏好一个键都不写,重启就回到存着的。
/// 换之前先按存着的设置造一份副本、在副本上套预设,再把灵动岛的设置抄过来,所以换几次都从存着的那套算起。见 05 章决策 228。
@MainActor
enum NotchLookTryout {
    /// 照存着的设置。
    static let saved = "saved"
    /// 此刻临时摆着哪套;nil = 没换过,或已经回到存着的。
    private(set) static var shown: String?

    /// 认不出的预设 id 不动,返回 false。
    @discardableResult
    static func show(_ target: String, lyrics: NotchLyricsPlacement?, width: Double?) -> Bool {
        let settings = AppSettings.shared
        guard let stored = settings.previewCopy() else { return false }
        var look = stored
        if target != saved {
            guard let preset = NotchStylePreset.known(stored).first(where: { $0.id == target }),
                  let applied = preset.previewLook(stored) else { return false }
            look = applied
        }
        if let lyrics { look.setNotchLyricsPlacement(lyrics) }
        if let width { NotchEditorStage.commitWidths(steady: width, to: look) }
        adopt(look, into: settings)
        shown = target == saved && lyrics == nil && width == nil ? nil : target
        return true
    }

    /// 灵动岛的设置照 `look` 写进 `s`,一项不漏;只有总开关 `notchOverlayEnabled` 不动,开关灵动岛要走开关动作那条路。
    private static func adopt(_ look: AppSettings, into s: AppSettings) {
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppSettings, T>) {
            if s[keyPath: keyPath] != look[keyPath: keyPath] { s[keyPath: keyPath] = look[keyPath: keyPath] }
        }
        let widest = max(look.notchContentWidth, look.notchExpandedContentWidth)
        NotchLyricsWindowController.batchingGeometry(expandedWidth: CGFloat(widest)) {
            s.withoutSaving {
                NotchStylePreset.current(look).writeKeys(to: s)
                NotchEditorStage.commitWidths(steady: look.notchContentWidth, expanded: look.notchExpandedContentWidth, to: s)
                set(\.notchQuickSlots)
                set(\.notchGlassStyle)
                set(\.notchGlassTuning)
                set(\.notchHeight)
                set(\.notchTopRowHeight)
                set(\.notchInlineHeader)
                set(\.notchArtworkInset)
                set(\.notchEqualizerInset)
                set(\.notchLyricsColorHex)
                set(\.notchFontFamilyName)
                set(\.notchFontWeight)
                set(\.notchFontSize)
                set(\.notchLyricRowHeight)
                set(\.notchEqualizerFollowsAudio)
                set(\.notchGestures)
                set(\.notchVolumeBannerForVolumeKeys)
                set(\.notchHideDuringScreenCapture)
                set(\.notchHideWhenNotPlaying)
                set(\.notchHideInFullScreen)
                set(\.notchShowOnLockScreen)
                set(\.notchScreenID)
                set(\.notchFollowsActiveScreen)
                set(\.notchAllScreens)
            }
        }
    }
}

/// 套用极简这类会压窄平时宽度的预设之前的宽度(`NotchNarrowedWidths`):之后套不压窄的预设时平时宽度先回到它
/// (`NotchStylePreset.widthPlan`)。
/// 只留一份,本机记账、不随配置导出(`ConfigPortability`);只在套用时写,用不上了就删。
enum NotchWidthsBeforeNarrowing {
    static let key = "np:notchWidthsBeforeNarrowingJSON"

    static func load() -> NotchNarrowedWidths? {
        NotchNarrowedWidths.decode(UserDefaults.standard.string(forKey: key))
    }

    static func save(_ record: NotchNarrowedWidths?) {
        guard let json = record?.encodedJSON() else {
            if UserDefaults.standard.object(forKey: key) != nil { UserDefaults.standard.removeObject(forKey: key) }
            return
        }
        if UserDefaults.standard.string(forKey: key) != json { UserDefaults.standard.set(json, forKey: key) }
    }
}
