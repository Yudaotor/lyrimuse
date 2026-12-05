import LyrimuseCoreBase

/// 耳朵里的歌词模块:「歌词」(`alternating`)/「当前句」/「下一句」。耳朵模块枚举在 App 里,这里只放判据。
public enum NotchEarLyricModule: Sendable {
    case alternating
    case current
    case next
}

/// 耳朵里的句子放得下时贴哪一侧(`AppSettings.notchEarLyricsAlignment`,左右耳共用)。放不下时照旧从句首排起。见 05 章决策 168。
public enum NotchEarLyricsAlignment: String, CaseIterable, Sendable {
    /// 靠中间:左耳靠右、右耳靠左,贴刘海那一侧,两耳连起来读。
    case inner
    /// 靠两侧:左耳靠左、右耳靠右,贴屏幕外侧。
    case outer

    public static let `default`: NotchEarLyricsAlignment = .inner

    /// 这只耳朵里的句子靠哪边。
    public func side(leftEar: Bool) -> LyricDuet.Side {
        switch self {
        case .inner: return leftEar ? .trailing : .leading
        case .outer: return leftEar ? .leading : .trailing
        }
    }
}

/// 耳朵里一句歌词怎么动。见 05 章决策 169。
public enum NotchEarLyricMotion: Equatable, Sendable {
    /// 有逐字时间轴的当前句:逐字填色,放不下时跟唱滚动(`MenuBarMarquee.followScrollPath`)。
    case follow
    /// 没有逐字时间轴的当前句:按这一句从开唱到换走的时长配速滚动(`MenuBarMarquee.pacedScrollPath`)。
    case paced(LyricDisplayWindow)
    /// 还没轮到的那句:不滚、不填色,放不下时停在句首、尾部渐隐。有逐字时间轴时按当前句同一份样式画、只是停着,
    /// 轮到它时原地开始填色,不重画。
    case waiting
}

/// 两只耳朵各画哪一句。见 05 章决策 163。
///
/// 两耳都选「歌词」时按句子序号(这一面断好的段,从 0 起)分左右:偶数句在左耳、奇数句在右耳。正在唱(或已亮出、等着唱)的那句
/// 所在的耳朵画当前句,另一只画它后面那句;换句只是两只耳朵对调「当前 / 下一句」,每句从亮出到唱完都在同一只耳朵里。
/// 只有一只耳朵选「歌词」时它补另一只没画的那句:另一只是「当前句」就画下一句,否则画当前句。
public enum NotchEarLyricLines {
    /// 两耳都选「歌词」时当前句在不在左耳。
    ///
    /// 序号先认主行显示的那句(`shownIndex`);没有(前奏、长间奏的占位)时认最近开唱的那句(`lineIndex`),这时当前句那只耳朵画
    /// 占位,另一只是接下来那句,仍落在它自己的序号那侧。整首没有歌词(两者都没有、也没有下一句)时当前句放左耳。
    public static func currentOnLeft(shownIndex: Int?, lineIndex: Int?, hasFollowingLine: Bool) -> Bool {
        let base = shownIndex ?? lineIndex ?? (hasFollowingLine ? -1 : 0)
        return base >= 0 && base % 2 == 0
    }

    /// 灵动岛那一面此刻的歌词(`LyricsSyncEngine.SurfaceLyrics`)按副行那一档取主行显示的那句:副行开着认正在唱的那段
    /// (`showsCurrentLine` 为 false 时是够格的间奏,当作没有),关着认提前亮出的那句(`compactLineIndex`),同 `displayedLine`。
    public static func currentOnLeft(_ lyrics: LyricsSyncEngine.SurfaceLyrics, secondary: LyricSecondaryLine,
                                     showsCurrentLine: Bool) -> Bool {
        let shown = secondary.showsSecondaryRow ? (showsCurrentLine ? lyrics.lineIndex : nil) : lyrics.compactLineIndex
        let following = secondary.expandedNextLine(next: lyrics.nextText, afterCompact: lyrics.compactNextText)
        return currentOnLeft(shownIndex: shown, lineIndex: lyrics.lineIndex, hasFollowingLine: following != nil)
    }

    /// 左右耳各画哪一句;不是歌词模块的那只耳朵为 nil。
    public static func resolve(left: NotchEarLyricModule?, right: NotchEarLyricModule?,
                               currentOnLeft: Bool) -> (left: NotchLyricLineKind?, right: NotchLyricLineKind?) {
        func fixed(_ module: NotchEarLyricModule?) -> NotchLyricLineKind? {
            switch module {
            case .current: return .current
            case .next: return .next
            case .alternating, nil: return nil
            }
        }
        switch (left, right) {
        case (.alternating, .alternating):
            return currentOnLeft ? (.current, .next) : (.next, .current)
        case (.alternating, let other):
            return (other == .current ? .next : .current, fixed(other))
        case (let other, .alternating):
            return (fixed(other), other == .current ? .next : .current)
        default:
            return (fixed(left), fixed(right))
        }
    }

    /// 两耳都是「歌词」:轮流画,两份常驻切换。
    public static func alternates(left: NotchEarLyricModule?, right: NotchEarLyricModule?) -> Bool {
        left == .alternating && right == .alternating
    }

    /// 耳朵里这一句怎么动;nil = 当前句没有逐字时间轴、也算不出显示窗口,交回单行歌词视图(时间配速的跑马灯)。
    public static func motion(kind: NotchLyricLineKind, hasWords: Bool, window: LyricDisplayWindow?) -> NotchEarLyricMotion? {
        switch kind {
        case .next: return .waiting
        case .current:
            if hasWords { return .follow }
            return window.map { .paced($0) }
        }
    }

    /// 主行显示的那一句(`displayedLine`)的配速窗口:副行开着时它是正在唱的那段(`lineWindow`),关着时是提前亮出的那句,
    /// 从它开唱算起(`compactLineWindow`),提前量里不滚。
    public static func pacedWindow(_ lyrics: LyricsSyncEngine.SurfaceLyrics, secondary: LyricSecondaryLine) -> LyricDisplayWindow? {
        secondary.showsSecondaryRow ? lyrics.lineWindow : lyrics.compactLineWindow
    }

    /// 耳朵里等着的那一句:接主行显示的那一句往后数(`expandedNextLine`),不跟副行去重。
    public static func followingLine(_ lyrics: LyricsSyncEngine.SurfaceLyrics, secondary: LyricSecondaryLine) -> SyncedLyricLine? {
        secondary.expandedNextLine(next: lyrics.nextLine, afterCompact: lyrics.compactNextLine)
    }

    /// 有没有一只耳朵在画当前句(两耳轮流时总有一只在画):有的话下面的歌词行、顶行歌词不再画当前句。
    public static func showsCurrentLine(left: NotchEarLyricModule?, right: NotchEarLyricModule?) -> Bool {
        let lines = resolve(left: left, right: right, currentOnLeft: true)
        return lines.left == .current || lines.right == .current
    }
}
