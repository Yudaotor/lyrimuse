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
        case BuiltInID.minimal: return L10n.t("简约")
        case BuiltInID.flush: return L10n.t("贴顶")
        case BuiltInID.full: return L10n.t("完整")
        case BuiltInID.vivid: return L10n.t("视觉")
        case BuiltInID.handy: return L10n.t("实用")
        default: return nil
        }
    }

    /// 内置预设卡的悬停说明:这套长什么样,一句话。
    static func builtInHelp(_ id: String) -> String? {
        switch id {
        case BuiltInID.standard: return L10n.t("封面色卡片，左耳封面，歌词在下方")
        case BuiltInID.minimal: return L10n.t("纯黑胶囊只留一行歌词，暂停、无歌词和广告时收起")
        case BuiltInID.flush: return L10n.t("不往下伸，歌词跨过刘海")
        case BuiltInID.full: return L10n.t("两耳显示歌名和歌手，歌词带译文，展开全开")
        case BuiltInID.vivid: return L10n.t("封面色铺满，歌词居中带译文")
        case BuiltInID.handy: return L10n.t("右耳放播放控制，不展开就能切歌")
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

    /// 整套写进设置:只写跟现在不一样的项(套回同一套一个键都不写),清掉「两耳 / 不显示」的记忆(同「恢复默认」),
    /// 宽度比建议最小宽度窄才抬(`raisedWidths`,走编辑台唯一的落盘路径)。预设范围外的键一律不碰。
    /// 「歌词放在」的写入顺序同 `AppSettings.notchLyricsLocation`:进两耳先换耳朵再写三档,否则先写三档再换耳朵,
    /// 中间那一拍歌词行不会冒出来。
    @MainActor
    func apply(to s: AppSettings) {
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
        set(\.notchCollapsesWhenPaused, collapsesWhenPaused)
        set(\.notchCollapseLyricsWhenNoLyrics, collapseLyricsWhenNoLyrics)
        set(\.notchCollapsesDuringAds, collapsesDuringAds)
        set(\.notchShowsTrackDrop, showsTrackDrop)
        set(\.notchListenMilestones, listenMilestones)
        if let widths = raisedWidths(steady: s.notchContentWidth, expanded: s.notchExpandedContentWidth) {
            NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)
        }
    }

    /// 所有「点一下套用预设」的入口都走这里:当前设置跟哪套都对不上(手调过、没存)时先记一份「之前的自定义」再整套覆盖。
    @MainActor
    func applyKeepingUnsaved(to s: AppSettings) {
        NotchStylePreset.rememberUnsaved(s)
        apply(to: s)
    }

    @MainActor
    static func rememberUnsaved(_ s: AppSettings) {
        if let snapshot = snapshotToRemember(current: current(s), known: known(s), rules: earRules) {
            UnsavedNotchPresetSnapshot.save(snapshot)
        }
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

/// 套用预设之前那套手调、没存过的灵动岛设置。只留最近一份,本机草稿、不随配置导出(`ConfigPortability`);
/// 「我的预设」里显示成一张可恢复的卡,点一下套回去。
enum UnsavedNotchPresetSnapshot {
    static let key = "np:unsavedNotchPresetSnapshotJSON"

    static func load() -> NotchStylePreset? { NotchStylePreset.decodeOne(UserDefaults.standard.string(forKey: key)) }

    static func save(_ preset: NotchStylePreset) {
        guard let json = preset.encodedJSON() else { return }
        UserDefaults.standard.set(json, forKey: key)
    }

    /// 「之前的自定义」那张卡此刻要不要出、出哪一份(`NotchStylePreset.restorableSnapshot`)。
    @MainActor
    static func restorable(_ s: AppSettings) -> NotchStylePreset? {
        NotchStylePreset.restorableSnapshot(load(), current: NotchStylePreset.current(s), known: NotchStylePreset.known(s),
                                            rules: NotchStylePreset.earRules)
    }
}
