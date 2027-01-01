import Foundation
import LyrimuseCoreBase

/// 灵动岛「预设」:一套外观、内容和「怎么收起」的设置值。内置六套(`builtIns`)+ 用户存的「我的预设」,点一下整套套用。
///
/// 不存「当前选的是哪套」:当前设置也打包成一份(App 侧 `NotchStylePreset.current`),按此刻看得见的样子跟每套比
/// (`matches`),对不上就是「自定义」。屏幕、宽度、字体、快捷操作排法、隐私和环境类开关不进预设;宽度只带建议:平时宽度的
/// 最小 / 最大值(比最小值窄才抬、比最大值宽才压)和展开宽度定值(`appliedWidths`)。整套交互照悬浮歌词「主题」(04 章决策 33、34),
/// 见 05 章决策 178。
///
/// App 侧的枚举(背景、耳朵模块、音浪贴哪只耳、对齐方式、歌词行封面位置)在这里存原始值字符串,跟 `np:` 键里存的一样;
/// 判等要知道哪些耳朵模块画歌词、哪个让位音浪,由调用方经 `EarRules` 传进来。
public struct NotchStylePreset: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String

    public var cardStyle: String
    /// nil = 展开时跟没展开时同一种背景(「同上」)。
    public var expandedCardStyle: String?
    public var cornerRadius: Double
    public var expandedCornerRadius: Double
    public var showsProgressLine: Bool
    public var progressLineStyle: NotchProgressLineStyle

    /// 「歌词放在」存三档本身和两耳模块,不存合成的四档(`NotchLyricsLocation`)。
    public var showLyrics: Bool
    public var lyricsInTopRow: Bool
    public var centeredControls = false
    public var leftEar: String
    public var rightEar: String
    public var showsEqualizer: Bool
    public var equalizerEar: String
    public var earLyricsAlignment: NotchEarLyricsAlignment
    public var lyricsAlignment: String
    public var lyricsColor: NotchLyricsColor
    public var lyricsKaraoke: Bool
    public var secondaryLine: LyricSecondaryLine
    public var secondaryFallback: LyricSecondaryFallback
    public var lyricRowShowsArtwork: Bool
    public var lyricRowArtworkPosition: String
    public var fadeLyricRowOnHover: Bool

    public var expandedShowsNextLine: Bool
    public var expandedLyricList: Bool
    public var expandedLyricListLines: Int
    public var expandedShowsControls: Bool
    public var expandedShowsLyricsOffset: Bool
    public var expandedShowsQuickActions: Bool
    public var expandedShowsArtwork: Bool
    public var expandedShowsTrackTitle: Bool
    public var expandedShowsArtist: Bool
    public var expandedShowsAlbum: Bool

    public var collapsesWhenPaused: Bool
    public var collapseLyricsWhenNoLyrics: Bool
    public var collapsesDuringAds: Bool
    public var showsTrackDrop: Bool
    public var listenMilestones: Bool

    /// 建议宽度:平时宽度比最小值窄的抬到它、比最大值宽的压到它;展开宽度有定值时不管原来多宽都改成它。
    /// 只有内置预设带,不存盘、不参与判等。
    public var minSteadyWidth: Double?
    public var maxSteadyWidth: Double?
    public var fixedExpandedWidth: Double?

    /// 判等时要知道的两条耳朵模块规则,App 传 `NotchEarModule` 的那两个属性。
    public struct EarRules {
        public let earLyric: (String) -> NotchEarLyricModule?
        public let yieldsEqualizer: (String) -> Bool

        public init(earLyric: @escaping (String) -> NotchEarLyricModule?, yieldsEqualizer: @escaping (String) -> Bool) {
            self.earLyric = earLyric
            self.yieldsEqualizer = yieldsEqualizer
        }
    }
}

// MARK: - 内置预设

extension NotchStylePreset {
    /// 内置预设的固定 id(ForEach 身份、深链 `debug/notch-preset?apply=` 都认它)。
    public enum BuiltInID {
        public static let standard = "builtin-default"
        public static let minimal = "builtin-minimal"
        public static let flush = "builtin-flush"
        public static let full = "builtin-full"
        public static let centered = "builtin-centered"
        public static let centeredLyrics = "builtin-centered-lyrics"
        public static let all = [standard, minimal, flush, full, centered, centeredLyrics]
    }

    /// 出厂那套(「默认」):每一项都等于 App 里对应的 `AppSettings.defaultNotch*`,selftest 扫源码核对。
    public static var factoryDefault: NotchStylePreset {
        NotchStylePreset(
            id: BuiltInID.standard, name: "",
            cardStyle: "coverArt", expandedCardStyle: nil,
            cornerRadius: NotchOutline.defaultRadiusSetting, expandedCornerRadius: NotchOutline.defaultRadiusSetting,
            showsProgressLine: true, progressLineStyle: .ears,
            showLyrics: true, lyricsInTopRow: false, leftEar: "artwork", rightEar: "none",
            showsEqualizer: true, equalizerEar: "right", earLyricsAlignment: .default,
            lyricsAlignment: "automatic", lyricsColor: .accent, lyricsKaraoke: true,
            secondaryLine: .nextLine, secondaryFallback: .nextLine,
            lyricRowShowsArtwork: false, lyricRowArtworkPosition: "right", fadeLyricRowOnHover: false,
            expandedShowsNextLine: true, expandedLyricList: true,
            expandedLyricListLines: NotchExpandedMetrics.defaultLyricListLineCount,
            expandedShowsControls: true, expandedShowsLyricsOffset: true, expandedShowsQuickActions: true,
            expandedShowsArtwork: false, expandedShowsTrackTitle: true, expandedShowsArtist: true, expandedShowsAlbum: true,
            collapsesWhenPaused: false, collapseLyricsWhenNoLyrics: false, collapsesDuringAds: false,
            showsTrackDrop: true, listenMilestones: true,
            minSteadyWidth: nil, maxSteadyWidth: nil, fixedExpandedWidth: nil)
    }

    /// 原有四套的展开宽度定值:套哪一套展开宽度都改成它,往宽往窄都调(05 章决策 196)。
    public static let builtInExpandedWidth: Double = 582

    /// 六套内置预设,顺序即界面顺序。名字由 App 按 id 填(`L10n.t`,切语言不冻结),这里留空。
    /// 极简 = 平时纯黑胶囊、不显示歌词,展开跟随封面,贴顶 = 不往下伸(歌词在两耳),完整 = 内容最多(05 章决策 180、182、187、196)。
    /// 平时宽度的建议:默认、完整不带,跟出厂一样由自己调;贴顶 252 宽时刘海两侧每只耳朵只剩约 36pt,放不下一句歌词,抬到 480;
    /// 极简压到 200(渲染时被耳朵下限顶到刚好放下封面和音浪),见 05 章决策 190。前四套的展开宽度定在 `builtInExpandedWidth`。
    public static var builtIns: [NotchStylePreset] {
        var standard = factoryDefault
        standard.fixedExpandedWidth = builtInExpandedWidth

        var minimal = standard
        minimal.id = BuiltInID.minimal
        minimal.cardStyle = "solidBlack"
        minimal.expandedCardStyle = "coverArt"
        minimal.cornerRadius = NotchOutline.notchRadiusSetting
        minimal.showsProgressLine = false
        minimal.showLyrics = false
        minimal.lyricsKaraoke = false
        minimal.secondaryLine = .off
        minimal.expandedLyricListLines = 3
        minimal.collapsesWhenPaused = true
        minimal.collapseLyricsWhenNoLyrics = true
        minimal.collapsesDuringAds = true
        minimal.maxSteadyWidth = NotchWidthBounds.storageRange.lowerBound

        var flush = standard
        flush.id = BuiltInID.flush
        flush.expandedCardStyle = "coverArt"
        flush.leftEar = "lyrics"
        flush.rightEar = "lyrics"
        flush.earLyricsAlignment = .outer
        flush.secondaryLine = .translation
        flush.lyricRowShowsArtwork = true
        flush.expandedLyricListLines = 3
        flush.expandedShowsArtwork = true
        flush.minSteadyWidth = 480

        var full = standard
        full.id = BuiltInID.full
        full.expandedCardStyle = "coverArt"
        full.progressLineStyle = .bottom
        full.leftEar = "title"
        full.rightEar = "artist"
        full.secondaryLine = .nextLine
        full.lyricRowShowsArtwork = true
        full.expandedLyricListLines = 5
        full.expandedShowsArtwork = true

        var centered = standard
        centered.id = BuiltInID.centered
        centered.centeredControls = true
        centered.cardStyle = "frostedGlass"
        centered.lyricsAlignment = "center"
        centered.minSteadyWidth = 360
        centered.expandedLyricList = false
        centered.showsProgressLine = false
        centered.fixedExpandedWidth = nil

        var centeredLyrics = centered
        centeredLyrics.id = BuiltInID.centeredLyrics
        centeredLyrics.centeredControls = false
        centeredLyrics.lyricsInTopRow = true
        centeredLyrics.expandedShowsControls = false
        centeredLyrics.expandedShowsQuickActions = false
        return [standard, minimal, flush, full, centered, centeredLyrics]
    }

    /// 这两项只切换布局，保留展开宽度、暂停和广告期间的收起规则等个人偏好。
    public var preservesBehavior: Bool { id == BuiltInID.centered || id == BuiltInID.centeredLyrics }

    public var isBuiltIn: Bool { BuiltInID.all.contains(id) }
}

// MARK: - 判等

extension NotchStylePreset {
    /// 「歌词放在」四档,由三档和两耳模块合成。
    public func lyricsLocation(_ rules: EarRules) -> NotchLyricsLocation {
        NotchLyricsLocation(placement: NotchLyricsPlacement(showsLyrics: showLyrics, inTopRow: lyricsInTopRow),
                            left: rules.earLyric(leftEar), right: rules.earLyric(rightEar))
    }

    /// 在任一态(平时或展开)看得见的样子:哪一态都看不见的项写成 nil,两套的这一份相等就算同一套。不比宽度。
    ///
    /// - 歌词那几项按 `NotchLyricLookReach` 判:卡拉OK、对齐方式总比(展开时总有列表或展开那份歌词行在画);副行、歌词颜色比
    ///   此刻分得出来的那一档;无译文时、歌词行封面只在画着某一份歌词行时比,封面位置只在封面开着时比;悬停时淡化只在下方比;
    ///   耳朵里对齐只在有耳朵放歌词类模块时比。
    /// - 展开背景「同上」跟显式写同一种算一样;进度线关着不比样式;音浪按实际画在哪只耳比(关着或贴着播放控制都算没画)。
    /// - 「展开时预览下一句」比的是它画不画出来:开关开着、没被副行「下一句」顶掉、多行歌词关着。
    /// - 多行歌词关着不比行数。
    struct VisibleSignature: Hashable {
        var cardStyle: String
        var expandedCardStyle: String
        var cornerRadius: Double
        var expandedCornerRadius: Double
        var progressLine: NotchProgressLineChoice
        var location: NotchLyricsLocation
        var centeredControls: Bool
        var leftEar: String
        var rightEar: String
        var equalizerEar: String?
        var lyricsAlignment: String
        var earLyricsAlignment: NotchEarLyricsAlignment?
        var lyricsColor: NotchLyricsColor
        var lyricsKaraoke: Bool
        var secondaryLine: LyricSecondaryLine
        var secondaryFallback: LyricSecondaryFallback?
        var lyricRowArtwork: Bool?
        var lyricRowArtworkPosition: String?
        var fadeLyricRowOnHover: Bool?
        var nextLinePreviewShown: Bool
        var lyricListLines: Int?
        var expandedFlags: [Bool]
        var behaviorFlags: [Bool]
    }

    /// 歌词那几项此刻在哪一态画得出来,判等和设置页显隐同一份。
    public func lyricLookReach(_ rules: EarRules) -> NotchLyricLookReach {
        NotchLyricLookReach(location: lyricsLocation(rules),
                            hasEarLyrics: rules.earLyric(leftEar) != nil || rules.earLyric(rightEar) != nil,
                            expandedLyricList: expandedLyricList)
    }

    func visibleSignature(_ rules: EarRules) -> VisibleSignature {
        let reach = lyricLookReach(rules)
        let location = reach.location
        let equalizerModule = equalizerEar == "left" ? leftEar : rightEar
        return VisibleSignature(
            cardStyle: cardStyle,
            expandedCardStyle: expandedCardStyle ?? cardStyle,
            cornerRadius: cornerRadius,
            expandedCornerRadius: expandedCornerRadius,
            progressLine: NotchProgressLineChoice(shows: showsProgressLine, style: progressLineStyle),
            location: location,
            centeredControls: centeredControls,
            leftEar: leftEar,
            rightEar: rightEar,
            equalizerEar: showsEqualizer && !rules.yieldsEqualizer(equalizerModule) ? equalizerEar : nil,
            lyricsAlignment: lyricsAlignment,
            earLyricsAlignment: reach.earAlignment ? earLyricsAlignment : nil,
            lyricsColor: reach.visibleLyricsColor(lyricsColor),
            lyricsKaraoke: lyricsKaraoke,
            secondaryLine: reach.visibleSecondaryLine(secondaryLine),
            secondaryFallback: reach.showsSecondaryFallback(secondaryLine) ? secondaryFallback : nil,
            lyricRowArtwork: reach.anyLyricRow ? lyricRowShowsArtwork : nil,
            lyricRowArtworkPosition: reach.anyLyricRow && lyricRowShowsArtwork ? lyricRowArtworkPosition : nil,
            fadeLyricRowOnHover: reach.steadyRow ? fadeLyricRowOnHover : nil,
            nextLinePreviewShown: !expandedLyricList
                && LyricSecondaryLine.expandedNextLinePreviewVisible(userToggle: expandedShowsNextLine, secondary: secondaryLine),
            lyricListLines: expandedLyricList ? expandedLyricListLines : nil,
            expandedFlags: [expandedLyricList, expandedShowsControls, expandedShowsLyricsOffset, expandedShowsQuickActions,
                            expandedShowsArtwork, expandedShowsTrackTitle, expandedShowsArtist, expandedShowsAlbum],
            behaviorFlags: [collapsesWhenPaused, collapseLyricsWhenNoLyrics, collapsesDuringAds, showsTrackDrop, listenMilestones])
    }

    /// 两套此刻看起来是不是同一套(跟 id、名字、建议宽度无关)。
    public func matches(_ other: NotchStylePreset, rules: EarRules) -> Bool {
        var lhs = visibleSignature(rules)
        let rhs = other.visibleSignature(rules)
        if preservesBehavior || other.preservesBehavior { lhs.behaviorFlags = rhs.behaviorFlags }
        return lhs == rhs
    }

    /// 当前设置对得上的第一套(内置在前、自存在后);都对不上是 nil,界面上叫「自定义」。
    public static func firstMatch(for current: NotchStylePreset, in presets: [NotchStylePreset],
                                  rules: EarRules) -> NotchStylePreset? {
        presets.first { $0.matches(current, rules: rules) }
    }

    /// 套用之前要不要先把当前设置记成「之前的自定义」:跟哪一套都对不上时才记。
    public static func snapshotToRemember(current: NotchStylePreset, known: [NotchStylePreset],
                                          rules: EarRules) -> NotchStylePreset? {
        firstMatch(for: current, in: known, rules: rules) == nil ? current : nil
    }

    /// 「之前的自定义」那张卡要不要出:当前设置本身就是没存过的那套时不出(「自定义」卡已经是它),
    /// 记下的那份后来对得上某一套了(存过了、或跟内置一样)也不出。
    public static func restorableSnapshot(_ snapshot: NotchStylePreset?, current: NotchStylePreset,
                                          known: [NotchStylePreset], rules: EarRules) -> NotchStylePreset? {
        guard firstMatch(for: current, in: known, rules: rules) != nil, let snapshot,
              firstMatch(for: snapshot, in: known, rules: rules) == nil else { return nil }
        return snapshot
    }

    /// 首启引导「选择灵动岛样式」那一步的「之前的自定义」卡。
    public struct PreviousCustomCard: Equatable, Sendable {
        public let preset: NotchStylePreset
        /// 这张卡就是当前设置(描选中框,点了不用做什么)。
        public let isCurrent: Bool
    }

    /// 那张卡要不要出、画哪一套:当前设置跟哪一套都对不上时就是当前设置;否则是可恢复的那份(`restorableSnapshot`);
    /// 都没有不出。全新安装(出厂即「默认」、没有草稿)不出。
    public static func previousCustomCard(snapshot: NotchStylePreset?, current: NotchStylePreset,
                                          known: [NotchStylePreset], rules: EarRules) -> PreviousCustomCard? {
        if firstMatch(for: current, in: known, rules: rules) == nil {
            return PreviousCustomCard(preset: current, isCurrent: true)
        }
        return restorableSnapshot(snapshot, current: current, known: known, rules: rules)
            .map { PreviousCustomCard(preset: $0, isCurrent: false) }
    }
}

// MARK: - 套用时的宽度

extension NotchStylePreset {
    /// 套用这套之后的宽度:平时宽度比建议最小宽度窄的抬到它、比建议最大宽度宽的压到它,夹在中间的不动;展开宽度有定值
    /// (`fixedExpandedWidth`)时改成它,没有时不动;展开不比稳态窄(同 `NotchWidthBounds.normalized`,平时比定值宽时展开跟平时一样宽)。
    /// 不用改时 nil。结果夹在存储区间上界以内。
    public func appliedWidths(steady: Double, expanded: Double) -> (steady: Double, expanded: Double)? {
        let range = NotchWidthBounds.storageRange
        func fit(_ value: Double, low: Double?, high: Double?) -> Double {
            let raised = max(value, low ?? value)
            return min(range.upperBound, min(raised, high ?? raised))
        }
        let next = NotchWidthBounds.normalized(steady: fit(steady, low: minSteadyWidth, high: maxSteadyWidth),
                                               expanded: fit(fixedExpandedWidth ?? expanded, low: nil, high: nil))
        guard next.steady != steady || next.expanded != expanded else { return nil }
        return next
    }

    /// 带建议最大平时宽度、套用时可能压窄平时宽度的预设(内置里只有极简)。
    public var narrowsWidths: Bool { maxSteadyWidth != nil }

    /// 套用这套时宽度改成多少、压窄前的平时宽度怎么记(App 侧落盘在 `NotchWidthsBeforeNarrowing`)。记录只管平时宽度:
    /// - 起点:记着的那份压成的平时宽度还等于当前平时宽度(当前就是那次压出来的值)就取它压之前的那份,否则取当前宽度;
    ///   展开宽度一律从当前值算,记录里展开那半边不读;
    /// - 宽度:起点按 `appliedWidths` 抬、压或改成定值,跟当前一样时 nil(不写);
    /// - 记录:这套把起点的平时宽度压窄了就记「起点 → 压后」,否则 nil(清掉)。
    /// 于是 完整 → 极简 → 完整 平时宽度回到套极简之前的值;中间手调过平时宽度,记着的那份对不上当前,就不再用。
    /// 见 05 章决策 191、196。
    public func widthPlan(current: NotchUnsavedPresetDraft.Widths, remembered: NotchNarrowedWidths?)
        -> (widths: NotchUnsavedPresetDraft.Widths?, remember: NotchNarrowedWidths?) {
        let origin = remembered.flatMap { $0.narrowed.steady == current.steady ? $0.before : nil } ?? current
        let base = NotchUnsavedPresetDraft.Widths(steady: origin.steady, expanded: current.expanded)
        let next = appliedWidths(steady: base.steady, expanded: base.expanded)
            .map { NotchUnsavedPresetDraft.Widths(steady: $0.steady, expanded: $0.expanded) } ?? base
        let remember = narrowsWidths && next.steady != base.steady ? NotchNarrowedWidths(before: origin, narrowed: next) : nil
        return (next == current ? nil : next, remember)
    }

    /// 点这一套之后会怎样:预设管的键写不写(当前已经对得上这套时一个都不写)、宽度按 `widthPlan` 改成多少、压窄前的宽度记什么。
    /// App 的套用(`apply(to:)`)和编辑台悬停预览按同一份结果做,预览画出来的就是点下去的样子(05 章决策 192)。
    public func applyOutcome(current: NotchStylePreset, widths: NotchUnsavedPresetDraft.Widths,
                             remembered: NotchNarrowedWidths?, rules: EarRules) -> NotchPresetOutcome {
        let plan = widthPlan(current: widths, remembered: remembered)
        return NotchPresetOutcome(writesKeys: !matches(current, rules: rules), widths: plan.widths, remember: plan.remember)
    }

    /// 示意卡里出厂宽度那张灵动岛画多宽(pt)。
    public static let thumbnailFactoryCardWidth: Double = 78

    /// 示意卡(App `NotchPresetThumbnail`)里灵动岛画多宽:按「从出厂宽度套用这套之后的稳态宽」跟出厂稳态宽的比例缩放
    /// `thumbnailFactoryCardWidth`,夹在 `minCard`(刘海加两耳最少那点图标)和格宽减 8 之间。
    /// 默认、完整跟出厂一样宽,极简更窄,贴顶更宽;我的预设不带建议宽度,画成出厂那么宽。
    public func thumbnailCardWidth(tileWidth: Double, minCard: Double, factorySteady: Double, factoryExpanded: Double) -> Double {
        let steady = appliedWidths(steady: factorySteady, expanded: factoryExpanded)?.steady ?? factorySteady
        return min(tileWidth - 8, max(minCard, Self.thumbnailFactoryCardWidth * steady / factorySteady))
    }
}

// MARK: - 点下去会怎样

/// 套用一套预设(或套回「之前的自定义」)的结果,见 `NotchStylePreset.applyOutcome`。
public struct NotchPresetOutcome: Equatable, Sendable {
    /// 预设管的键要不要整套写。
    public var writesKeys: Bool
    /// 宽度改成多少;nil = 不动。
    public var widths: NotchUnsavedPresetDraft.Widths?
    /// 压窄前的宽度记什么(真套用落盘,悬停预览不记)。
    public var remember: NotchNarrowedWidths?

    public init(writesKeys: Bool, widths: NotchUnsavedPresetDraft.Widths?, remember: NotchNarrowedWidths?) {
        self.writesKeys = writesKeys
        self.widths = widths
        self.remember = remember
    }

    /// 套完之后的宽度:改了取改成的值,没改取当前值,再按「展开 ≥ 稳态」归一(同 App 唯一的落盘路径 `commitWidths`)。
    public func resultingWidths(current: NotchUnsavedPresetDraft.Widths) -> NotchUnsavedPresetDraft.Widths {
        let next = widths ?? current
        let normalized = NotchWidthBounds.normalized(steady: next.steady, expanded: next.expanded)
        return NotchUnsavedPresetDraft.Widths(steady: normalized.steady, expanded: normalized.expanded)
    }
}

// MARK: - 压窄前的宽度

/// 套用会压窄平时宽度的预设之前的宽度和压成的宽度(`NotchStylePreset.widthPlan`),本机记一份。只读平时宽度那半边,
/// 展开那半边照旧存着,老记录照样解得出。
public struct NotchNarrowedWidths: Codable, Equatable, Sendable {
    public var before: NotchUnsavedPresetDraft.Widths
    public var narrowed: NotchUnsavedPresetDraft.Widths

    public init(before: NotchUnsavedPresetDraft.Widths, narrowed: NotchUnsavedPresetDraft.Widths) {
        self.before = before
        self.narrowed = narrowed
    }

    public static func decode(_ json: String?) -> NotchNarrowedWidths? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NotchNarrowedWidths.self, from: data)
    }

    public func encodedJSON() -> String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

// MARK: - 存盘

/// 「我的预设」与「之前的自定义」存成 JSON 字符串(`np:customNotchPresetsJSON` / `np:unsavedNotchPresetSnapshotJSON`)。
/// 每个字段都按缺省补:老 JSON 少了哪个字段按出厂值,认不出的取值也按出厂值,整份不会因为一个字段解不出来就丢。
/// 建议宽度不存盘。
extension NotchStylePreset: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, cardStyle, expandedCardStyle, cornerRadius, expandedCornerRadius, showsProgressLine, progressLineStyle
        case showLyrics, lyricsInTopRow, centeredControls, leftEar, rightEar, showsEqualizer, equalizerEar, earLyricsAlignment, lyricsAlignment
        case lyricsColor, lyricsKaraoke, secondaryLine, secondaryFallback, lyricRowShowsArtwork, lyricRowArtworkPosition
        case fadeLyricRowOnHover, expandedShowsNextLine, expandedLyricList, expandedLyricListLines, expandedShowsControls
        case expandedShowsLyricsOffset, expandedShowsQuickActions, expandedShowsArtwork, expandedShowsTrackTitle
        case expandedShowsArtist, expandedShowsAlbum, collapsesWhenPaused, collapseLyricsWhenNoLyrics, collapsesDuringAds
        case showsTrackDrop, listenMilestones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.factoryDefault
        func bool(_ key: CodingKeys, _ fallback: Bool) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? fallback }
        func string(_ key: CodingKeys, _ fallback: String) -> String {
            (try? c.decodeIfPresent(String.self, forKey: key)) ?? fallback
        }
        func double(_ key: CodingKeys, _ fallback: Double) -> Double {
            (try? c.decodeIfPresent(Double.self, forKey: key)) ?? fallback
        }
        func raw<T: RawRepresentable>(_ key: CodingKeys, _ fallback: T) -> T where T.RawValue == String {
            (try? c.decodeIfPresent(String.self, forKey: key)).flatMap(T.init(rawValue:)) ?? fallback
        }
        id = string(.id, UUID().uuidString)
        name = string(.name, "")
        cardStyle = string(.cardStyle, d.cardStyle)
        expandedCardStyle = try? c.decodeIfPresent(String.self, forKey: .expandedCardStyle)
        cornerRadius = double(.cornerRadius, d.cornerRadius)
        expandedCornerRadius = double(.expandedCornerRadius, d.expandedCornerRadius)
        showsProgressLine = bool(.showsProgressLine, d.showsProgressLine)
        progressLineStyle = raw(.progressLineStyle, d.progressLineStyle)
        showLyrics = bool(.showLyrics, d.showLyrics)
        lyricsInTopRow = bool(.lyricsInTopRow, d.lyricsInTopRow)
        centeredControls = bool(.centeredControls, d.centeredControls)
        leftEar = string(.leftEar, d.leftEar)
        rightEar = string(.rightEar, d.rightEar)
        showsEqualizer = bool(.showsEqualizer, d.showsEqualizer)
        equalizerEar = string(.equalizerEar, d.equalizerEar)
        earLyricsAlignment = raw(.earLyricsAlignment, d.earLyricsAlignment)
        lyricsAlignment = string(.lyricsAlignment, d.lyricsAlignment)
        lyricsColor = raw(.lyricsColor, d.lyricsColor)
        lyricsKaraoke = bool(.lyricsKaraoke, d.lyricsKaraoke)
        secondaryLine = raw(.secondaryLine, d.secondaryLine)
        secondaryFallback = raw(.secondaryFallback, d.secondaryFallback)
        lyricRowShowsArtwork = bool(.lyricRowShowsArtwork, d.lyricRowShowsArtwork)
        lyricRowArtworkPosition = string(.lyricRowArtworkPosition, d.lyricRowArtworkPosition)
        fadeLyricRowOnHover = bool(.fadeLyricRowOnHover, d.fadeLyricRowOnHover)
        expandedShowsNextLine = bool(.expandedShowsNextLine, d.expandedShowsNextLine)
        expandedLyricList = bool(.expandedLyricList, d.expandedLyricList)
        expandedLyricListLines = NotchExpandedMetrics.clampedLyricListLineCount(
            (try? c.decodeIfPresent(Int.self, forKey: .expandedLyricListLines)) ?? d.expandedLyricListLines)
        expandedShowsControls = bool(.expandedShowsControls, d.expandedShowsControls)
        expandedShowsLyricsOffset = bool(.expandedShowsLyricsOffset, d.expandedShowsLyricsOffset)
        expandedShowsQuickActions = bool(.expandedShowsQuickActions, d.expandedShowsQuickActions)
        expandedShowsArtwork = bool(.expandedShowsArtwork, d.expandedShowsArtwork)
        expandedShowsTrackTitle = bool(.expandedShowsTrackTitle, d.expandedShowsTrackTitle)
        expandedShowsArtist = bool(.expandedShowsArtist, d.expandedShowsArtist)
        expandedShowsAlbum = bool(.expandedShowsAlbum, d.expandedShowsAlbum)
        collapsesWhenPaused = bool(.collapsesWhenPaused, d.collapsesWhenPaused)
        collapseLyricsWhenNoLyrics = bool(.collapseLyricsWhenNoLyrics, d.collapseLyricsWhenNoLyrics)
        collapsesDuringAds = bool(.collapsesDuringAds, d.collapsesDuringAds)
        showsTrackDrop = bool(.showsTrackDrop, d.showsTrackDrop)
        listenMilestones = bool(.listenMilestones, d.listenMilestones)
        minSteadyWidth = nil
        maxSteadyWidth = nil
        fixedExpandedWidth = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(cardStyle, forKey: .cardStyle)
        try c.encode(expandedCardStyle, forKey: .expandedCardStyle)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(expandedCornerRadius, forKey: .expandedCornerRadius)
        try c.encode(showsProgressLine, forKey: .showsProgressLine)
        try c.encode(progressLineStyle.rawValue, forKey: .progressLineStyle)
        try c.encode(showLyrics, forKey: .showLyrics)
        try c.encode(lyricsInTopRow, forKey: .lyricsInTopRow)
        try c.encode(centeredControls, forKey: .centeredControls)
        try c.encode(leftEar, forKey: .leftEar)
        try c.encode(rightEar, forKey: .rightEar)
        try c.encode(showsEqualizer, forKey: .showsEqualizer)
        try c.encode(equalizerEar, forKey: .equalizerEar)
        try c.encode(earLyricsAlignment.rawValue, forKey: .earLyricsAlignment)
        try c.encode(lyricsAlignment, forKey: .lyricsAlignment)
        try c.encode(lyricsColor.rawValue, forKey: .lyricsColor)
        try c.encode(lyricsKaraoke, forKey: .lyricsKaraoke)
        try c.encode(secondaryLine.rawValue, forKey: .secondaryLine)
        try c.encode(secondaryFallback.rawValue, forKey: .secondaryFallback)
        try c.encode(lyricRowShowsArtwork, forKey: .lyricRowShowsArtwork)
        try c.encode(lyricRowArtworkPosition, forKey: .lyricRowArtworkPosition)
        try c.encode(fadeLyricRowOnHover, forKey: .fadeLyricRowOnHover)
        try c.encode(expandedShowsNextLine, forKey: .expandedShowsNextLine)
        try c.encode(expandedLyricList, forKey: .expandedLyricList)
        try c.encode(expandedLyricListLines, forKey: .expandedLyricListLines)
        try c.encode(expandedShowsControls, forKey: .expandedShowsControls)
        try c.encode(expandedShowsLyricsOffset, forKey: .expandedShowsLyricsOffset)
        try c.encode(expandedShowsQuickActions, forKey: .expandedShowsQuickActions)
        try c.encode(expandedShowsArtwork, forKey: .expandedShowsArtwork)
        try c.encode(expandedShowsTrackTitle, forKey: .expandedShowsTrackTitle)
        try c.encode(expandedShowsArtist, forKey: .expandedShowsArtist)
        try c.encode(expandedShowsAlbum, forKey: .expandedShowsAlbum)
        try c.encode(collapsesWhenPaused, forKey: .collapsesWhenPaused)
        try c.encode(collapseLyricsWhenNoLyrics, forKey: .collapseLyricsWhenNoLyrics)
        try c.encode(collapsesDuringAds, forKey: .collapsesDuringAds)
        try c.encode(showsTrackDrop, forKey: .showsTrackDrop)
        try c.encode(listenMilestones, forKey: .listenMilestones)
    }

    /// 「我的预设」数组的 JSON 字符串;解不出来是空数组。
    public static func decodeList(_ json: String?) -> [NotchStylePreset] {
        guard let data = json?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([NotchStylePreset].self, from: data)) ?? []
    }

    public static func encodeList(_ presets: [NotchStylePreset]) -> String {
        (try? JSONEncoder().encode(presets)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public static func decodeOne(_ json: String?) -> NotchStylePreset? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NotchStylePreset.self, from: data)
    }

    public func encodedJSON() -> String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

// MARK: - 之前的自定义

/// 「之前的自定义」本机草稿(`np:unsavedNotchPresetSnapshotJSON`):那套设置,外加记下它的那次套用把宽度从多少改到了多少(抬或压)。
/// 宽度不进预设本身,跟预设的字段写在同一个 JSON 对象里;没改过宽度、或老草稿没有这两项时,恢复不碰宽度。
public struct NotchUnsavedPresetDraft: Equatable, Sendable {
    public struct Widths: Codable, Equatable, Sendable {
        public var steady: Double
        public var expanded: Double

        public init(steady: Double, expanded: Double) {
            self.steady = steady
            self.expanded = expanded
        }
    }

    public var preset: NotchStylePreset
    /// 套用前的宽度;那次套用没改宽度时 nil。
    public var widthsBefore: Widths?
    /// 那次套用改成的宽度(抬上去或压下来,JSON 键名沿用 `widthsRaised`);没改时 nil。
    public var widthsRaised: Widths?

    public init(preset: NotchStylePreset, widthsBefore: Widths? = nil, widthsRaised: Widths? = nil) {
        self.preset = preset
        self.widthsBefore = widthsBefore
        self.widthsRaised = widthsRaised
    }

    /// 套用之后记一份:宽度前后没变就不记宽度。
    public static func remembering(_ preset: NotchStylePreset, widthsBefore: Widths, widthsAfter: Widths) -> NotchUnsavedPresetDraft {
        widthsBefore == widthsAfter
            ? NotchUnsavedPresetDraft(preset: preset)
            : NotchUnsavedPresetDraft(preset: preset, widthsBefore: widthsBefore, widthsRaised: widthsAfter)
    }

    /// 恢复时写回的宽度:当前宽度仍是那次改成的值才写回套用前的;之后手调过宽度(或别的预设又改过)就不动。
    public func widthsToRestore(current: Widths) -> Widths? {
        guard let widthsBefore, let widthsRaised, widthsRaised == current else { return nil }
        return widthsBefore
    }

    /// 套回这份草稿会怎样:先当没有压窄记录、按草稿那套套用,宽度再按 `widthsToRestore` 回到套用前(App
    /// `UnsavedNotchPresetSnapshot.restore` 和悬停预览「之前的自定义」那张卡都按它做)。
    public func restoreOutcome(current: NotchStylePreset, widths: Widths, rules: NotchStylePreset.EarRules) -> NotchPresetOutcome {
        var outcome = preset.applyOutcome(current: current, widths: widths, remembered: nil, rules: rules)
        if let back = widthsToRestore(current: widths) { outcome.widths = back }
        return outcome
    }
}

extension NotchUnsavedPresetDraft: Codable {
    private enum WidthKeys: String, CodingKey {
        case widthsBefore, widthsRaised
    }

    public init(from decoder: Decoder) throws {
        preset = try NotchStylePreset(from: decoder)
        let c = try decoder.container(keyedBy: WidthKeys.self)
        widthsBefore = try? c.decodeIfPresent(Widths.self, forKey: .widthsBefore)
        widthsRaised = try? c.decodeIfPresent(Widths.self, forKey: .widthsRaised)
        if widthsBefore == nil || widthsRaised == nil {
            widthsBefore = nil
            widthsRaised = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try preset.encode(to: encoder)
        var c = encoder.container(keyedBy: WidthKeys.self)
        try c.encodeIfPresent(widthsBefore, forKey: .widthsBefore)
        try c.encodeIfPresent(widthsRaised, forKey: .widthsRaised)
    }

    public static func decode(_ json: String?) -> NotchUnsavedPresetDraft? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NotchUnsavedPresetDraft.self, from: data)
    }

    public func encodedJSON() -> String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
