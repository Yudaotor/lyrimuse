import Foundation

/// 灵动岛「预设」:一套外观、内容和「怎么收起」的设置值。内置六套(`builtIns`)+ 用户存的「我的预设」,点一下整套套用。
///
/// 不存「当前选的是哪套」:当前设置也打包成一份(App 侧 `NotchStylePreset.current`),按此刻看得见的样子跟每套比
/// (`matches`),对不上就是「自定义」。屏幕、宽度、字体、快捷操作排法、隐私和环境类开关不进预设;宽度只带建议最小值,
/// 套用时比当前窄才抬上去(`raisedWidths`)。整套交互照悬浮歌词「主题」(04 章决策 33、34),见 05 章决策 178。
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

    /// 建议最小宽度(稳态 / 展开),只有内置预设带,不存盘、不参与判等。
    public var minSteadyWidth: Double?
    public var minExpandedWidth: Double?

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
        public static let vivid = "builtin-vivid"
        public static let handy = "builtin-handy"
        public static let all = [standard, minimal, flush, full, vivid, handy]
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
            minSteadyWidth: nil, minExpandedWidth: nil)
    }

    /// 六套内置预设,顺序即界面顺序。名字由 App 按 id 填(`L10n.t`,切语言不冻结),这里留空。
    /// 每套各把一根轴用到头:简约 = 内容最少,贴顶 = 不往下伸,完整 = 内容最多,视觉 = 封面和排版,实用 = 不展开就能操作。
    /// 建议最小宽度来自离屏量的效果图:贴顶 252 宽时中间只剩约 4 个字,完整 252 宽时两耳的歌名歌手放不下。
    public static var builtIns: [NotchStylePreset] {
        var minimal = factoryDefault
        minimal.id = BuiltInID.minimal
        minimal.cardStyle = "solidBlack"
        minimal.cornerRadius = NotchOutline.notchRadiusSetting
        minimal.showsProgressLine = false
        minimal.lyricsKaraoke = false
        minimal.secondaryLine = .off
        minimal.expandedLyricList = false
        minimal.expandedShowsLyricsOffset = false
        minimal.expandedShowsQuickActions = false
        minimal.expandedShowsAlbum = false
        minimal.collapsesWhenPaused = true
        minimal.collapseLyricsWhenNoLyrics = true
        minimal.collapsesDuringAds = true
        minimal.showsTrackDrop = false
        minimal.listenMilestones = false

        var flush = factoryDefault
        flush.id = BuiltInID.flush
        flush.cardStyle = "solidBlack"
        flush.expandedCardStyle = "coverArt"
        flush.lyricsInTopRow = true
        flush.minSteadyWidth = 480
        flush.minExpandedWidth = 560

        var full = factoryDefault
        full.id = BuiltInID.full
        full.cardStyle = "darkGradient"
        full.expandedCardStyle = "coverArt"
        full.progressLineStyle = .bottom
        full.leftEar = "title"
        full.rightEar = "artist"
        full.secondaryLine = .translation
        full.lyricRowShowsArtwork = true
        full.expandedLyricListLines = 7
        full.expandedShowsArtwork = true
        full.minSteadyWidth = 400
        full.minExpandedWidth = 560

        var vivid = factoryDefault
        vivid.id = BuiltInID.vivid
        vivid.leftEar = "none"
        vivid.lyricsAlignment = "center"
        vivid.secondaryLine = .translation
        vivid.lyricRowShowsArtwork = true
        vivid.lyricRowArtworkPosition = "left"
        vivid.expandedLyricListLines = 7
        vivid.expandedShowsLyricsOffset = false
        vivid.expandedShowsQuickActions = false
        vivid.expandedShowsArtwork = true
        vivid.expandedShowsAlbum = false

        var handy = factoryDefault
        handy.id = BuiltInID.handy
        handy.cardStyle = "frostedGlass"
        handy.progressLineStyle = .bottom
        handy.leftEar = "title"
        handy.rightEar = "controls"
        handy.fadeLyricRowOnHover = true
        handy.expandedLyricList = false
        handy.expandedShowsAlbum = false

        return [factoryDefault, minimal, flush, full, vivid, handy]
    }

    public var isBuiltIn: Bool { BuiltInID.all.contains(id) }
}

// MARK: - 判等

extension NotchStylePreset {
    /// 「歌词放在」四档,由三档和两耳模块合成。
    public func lyricsLocation(_ rules: EarRules) -> NotchLyricsLocation {
        NotchLyricsLocation(placement: NotchLyricsPlacement(showsLyrics: showLyrics, inTopRow: lyricsInTopRow),
                            left: rules.earLyric(leftEar), right: rules.earLyric(rightEar))
    }

    /// 此刻看得见的样子:看不见的项写成 nil,两套的这一份相等就算同一套。不比宽度。
    ///
    /// - 歌词不在下方:副行、无译文时、歌词行封面、悬停时淡化都不比;无译文时只在副行是译文 / 读音时比,封面位置只在封面开着时比。
    /// - 对齐方式只在下方 / 中间比,耳朵里对齐只在两耳比;不显示时不比歌词颜色和卡拉OK。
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
        var leftEar: String
        var rightEar: String
        var equalizerEar: String?
        var lyricsAlignment: String?
        var earLyricsAlignment: NotchEarLyricsAlignment?
        var lyricsColor: NotchLyricsColor?
        var lyricsKaraoke: Bool?
        var secondaryLine: LyricSecondaryLine?
        var secondaryFallback: LyricSecondaryFallback?
        var lyricRowArtwork: Bool?
        var lyricRowArtworkPosition: String?
        var fadeLyricRowOnHover: Bool?
        var nextLinePreviewShown: Bool
        var lyricListLines: Int?
        var expandedFlags: [Bool]
        var behaviorFlags: [Bool]
    }

    func visibleSignature(_ rules: EarRules) -> VisibleSignature {
        let location = lyricsLocation(rules)
        let belowRow = location == .lyricRow
        let equalizerModule = equalizerEar == "left" ? leftEar : rightEar
        return VisibleSignature(
            cardStyle: cardStyle,
            expandedCardStyle: expandedCardStyle ?? cardStyle,
            cornerRadius: cornerRadius,
            expandedCornerRadius: expandedCornerRadius,
            progressLine: NotchProgressLineChoice(shows: showsProgressLine, style: progressLineStyle),
            location: location,
            leftEar: leftEar,
            rightEar: rightEar,
            equalizerEar: showsEqualizer && !rules.yieldsEqualizer(equalizerModule) ? equalizerEar : nil,
            lyricsAlignment: location == .lyricRow || location == .topRow ? lyricsAlignment : nil,
            earLyricsAlignment: location == .ears ? earLyricsAlignment : nil,
            lyricsColor: location == .hidden ? nil : lyricsColor,
            lyricsKaraoke: location == .hidden ? nil : lyricsKaraoke,
            secondaryLine: belowRow ? secondaryLine : nil,
            secondaryFallback: belowRow && secondaryLine.isPerLineText ? secondaryFallback : nil,
            lyricRowArtwork: belowRow ? lyricRowShowsArtwork : nil,
            lyricRowArtworkPosition: belowRow && lyricRowShowsArtwork ? lyricRowArtworkPosition : nil,
            fadeLyricRowOnHover: belowRow ? fadeLyricRowOnHover : nil,
            nextLinePreviewShown: !expandedLyricList
                && LyricSecondaryLine.expandedNextLinePreviewVisible(userToggle: expandedShowsNextLine, secondary: secondaryLine),
            lyricListLines: expandedLyricList ? expandedLyricListLines : nil,
            expandedFlags: [expandedLyricList, expandedShowsControls, expandedShowsLyricsOffset, expandedShowsQuickActions,
                            expandedShowsArtwork, expandedShowsTrackTitle, expandedShowsArtist, expandedShowsAlbum],
            behaviorFlags: [collapsesWhenPaused, collapseLyricsWhenNoLyrics, collapsesDuringAds, showsTrackDrop, listenMilestones])
    }

    /// 两套此刻看起来是不是同一套(跟 id、名字、建议宽度无关)。
    public func matches(_ other: NotchStylePreset, rules: EarRules) -> Bool {
        visibleSignature(rules) == other.visibleSignature(rules)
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
}

// MARK: - 宽度只抬不压

extension NotchStylePreset {
    /// 套用这套之后的宽度:比建议最小宽度窄的抬到它,宽的不动;展开不比稳态窄(同 `NotchWidthBounds.normalized`)。
    /// 不用改时 nil。抬上去的值夹在存储区间里。
    public func raisedWidths(steady: Double, expanded: Double) -> (steady: Double, expanded: Double)? {
        let range = NotchWidthBounds.storageRange
        let nextSteady = min(range.upperBound, max(steady, minSteadyWidth ?? steady))
        let next = NotchWidthBounds.normalized(steady: nextSteady,
                                               expanded: min(range.upperBound, max(expanded, minExpandedWidth ?? expanded)))
        guard next.steady != steady || next.expanded != expanded else { return nil }
        return next
    }
}

// MARK: - 存盘

/// 「我的预设」与「之前的自定义」存成 JSON 字符串(`np:customNotchPresetsJSON` / `np:unsavedNotchPresetSnapshotJSON`)。
/// 每个字段都按缺省补:老 JSON 少了哪个字段按出厂值,认不出的取值也按出厂值,整份不会因为一个字段解不出来就丢。
/// 建议宽度不存盘。
extension NotchStylePreset: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, cardStyle, expandedCardStyle, cornerRadius, expandedCornerRadius, showsProgressLine, progressLineStyle
        case showLyrics, lyricsInTopRow, leftEar, rightEar, showsEqualizer, equalizerEar, earLyricsAlignment, lyricsAlignment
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
        minExpandedWidth = nil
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
