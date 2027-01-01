import CoreGraphics
import Foundation
import LyrimuseCoreBase

// 歌词窗口里不依赖视图的判定与公式。视图只负责把状态喂进来、把结果画出去;
// 放在 Core 是为了 selftest 能直接调(App target 里的逻辑只能扫源码文本)。

/// 歌词那一栏没有可画的歌词时,显示哪一档占位。
///
/// **顺序就是优先级,不能调换**:
/// - 没在放(曲名为空,停播时 LocalPlaybackSource 会把曲目信息一并清掉)排第一:这时候说"无歌词"
///   是答非所问,不是这首歌没词,是压根没有"这首歌"。
/// - 广告、口白、纯音乐必须排在"搜索中"前面:这几种情况下也没有歌词内容,排在后面的话会一直显示
///   「搜索歌词中…」而且永远没有下文;口白期间元数据还停在上一首,不先拦住就会接着报上一首的状态。
/// - 「暂无歌词」排在「网络连接失败」前面:前者是搜完的明确结论,比"此刻没网"更有信息量。断网
///   那一档必须有:引擎什么都查不到、全空又不写缓存,hasLyricsContent 永远是 false,不插
///   这一档就会一直停在「搜索歌词中…」。
/// - 「歌词引擎未运行」排在「网络连接失败」和「搜索中」前面、「暂无歌词」后面,只在在放、没有歌词内容时报,
///   理由同 `LyricsLineDisplay`(见 15 章决策 115)。
public enum LyricsWindowEmptyState: Equatable, Sendable {
    case notPlaying
    case adBreak
    case radioTalk
    case instrumental
    case noLyrics
    /// 词只来自字幕 / 文字稿的那一类(`LocalPlaybackSource.currentTrackUsesTranscript`)没有文字稿。
    case noTranscript
    case engineNotRunning
    case networkDown
    case searching
    case none

    public struct Inputs: Sendable {
        public var hasTitle: Bool
        public var isAdBreak: Bool
        public var isRadioTalkBreak: Bool
        public var isInstrumental: Bool
        public var hasNoLyrics: Bool
        public var usesTranscript: Bool
        public var engineNotRunning: Bool
        public var engineNetworkDown: Bool
        public var hasLyricsContent: Bool
        public var isPlaying: Bool

        public init(hasTitle: Bool, isAdBreak: Bool = false, isRadioTalkBreak: Bool = false,
                    isInstrumental: Bool = false, hasNoLyrics: Bool = false, usesTranscript: Bool = false,
                    engineNotRunning: Bool = false, engineNetworkDown: Bool = false, hasLyricsContent: Bool = false,
                    isPlaying: Bool = false) {
            self.hasTitle = hasTitle
            self.isAdBreak = isAdBreak
            self.isRadioTalkBreak = isRadioTalkBreak
            self.isInstrumental = isInstrumental
            self.hasNoLyrics = hasNoLyrics
            self.usesTranscript = usesTranscript
            self.engineNotRunning = engineNotRunning
            self.engineNetworkDown = engineNetworkDown
            self.hasLyricsContent = hasLyricsContent
            self.isPlaying = isPlaying
        }
    }

    public static func resolve(_ i: Inputs) -> LyricsWindowEmptyState {
        if !i.hasTitle { return .notPlaying }
        if i.isAdBreak { return .adBreak }
        if i.isRadioTalkBreak { return .radioTalk }
        if i.isInstrumental { return .instrumental }
        if i.hasNoLyrics { return i.usesTranscript ? .noTranscript : .noLyrics }
        if i.engineNotRunning && i.isPlaying && !i.hasLyricsContent { return .engineNotRunning }
        if i.engineNetworkDown && !i.hasLyricsContent { return .networkDown }
        if i.isPlaying && !i.hasLyricsContent { return .searching }
        return .none
    }

    /// SF Symbol 名。
    public var icon: String {
        switch self {
        case .notPlaying: return "music.note"
        case .adBreak: return "megaphone"
        case .radioTalk: return "dot.radiowaves.left.and.right"
        case .instrumental: return "waveform"
        case .noLyrics, .noTranscript: return "text.badge.xmark"
        case .engineNotRunning: return "exclamationmark.triangle"
        case .networkDown: return "wifi.slash"
        case .searching: return "magnifyingglass"
        case .none: return "text.quote"
        }
    }

    /// 这一档要不要给「搜索歌词」入口:只有确定没找到(没有 / 网络失败)时才给,还在搜、
    /// 纯音乐、广告这些给了也没意义;词只来自文字稿的那一类搜到了也不显示,不给。
    public var offersSearch: Bool {
        switch self {
        case .noLyrics, .networkDown: return true
        default: return false
        }
    }

    /// 这一档要不要给「打开设置」入口:引擎没在跑时翻到设置的播放器页,歌词引擎那一行有「启用」。
    public var offersEngineSettings: Bool { self == .engineNotRunning }
}

/// 歌词字号。
public enum LyricsWindowTypography {
    /// 整页列表(完整布局 / 迷你「多行」)的正文字号。系数从 Apple Music 歌词页整窗截图量出:
    /// 0.0598×视口高、0.0564×栏宽,取小的那个 —— 窗口偏矮时高度锚接管(保住"一屏约 7 行"),
    /// 偏窄时宽度锚接管(别让长句疯狂折行)。下限 22。
    ///
    /// 栏宽 / 视口高还没量到(≤0)时按 460 / 640 算。`cap` 是迷你档那根「字号」上限,完整布局传 nil;
    /// 完整布局的「字号缩放」在这个结果上整体乘(`LyricsWindowListTuning.fontSize(auto:)`),下限跟着乘。
    public static func listFontSize(columnWidth: CGFloat, viewportHeight: CGFloat,
                                    cap: CGFloat? = nil) -> CGFloat {
        let w = columnWidth > 0 ? columnWidth : 460
        let h = viewportHeight > 0 ? viewportHeight : 640
        let size = max(22, min(h * 0.0598, w * 0.0564))
        guard let cap else { return size }
        return min(size, cap)
    }

    /// 迷你「单行 / 双行」那套的正文字号:跟着窗口长,但比列表比例大得多(只排一行半)。
    /// `cap` 是用户设的上限,不是定值;窗口被拖小时仍由宽高压下来。下限 12 保证认得出字。
    public static func miniFontSize(_ size: CGSize, cap: CGFloat) -> CGFloat {
        max(12, min(cap, size.height * 0.17, size.width * 0.075))
    }
}

/// 歌词窗口右缘那根滚动指示条的横向位置,图层版和 SwiftUI 版列表共用。
public enum LyricsWindowScrollIndicator {
    /// 中心离窗口右缘多远:宽窗口 59,窄窗口收进歌词右边距。按**整窗**宽算,别拿歌词那一栏的宽代进来(07 章决策 254)。
    public static func rightInset(windowWidth: CGFloat) -> CGFloat { min(59, max(0, windowWidth) * 0.04) }

    /// 歌词右边距。恒大于指示条中心离右缘加半个滑块(6),指示条不压字。
    public static func lyricsTrailing(windowWidth: CGFloat) -> CGFloat { max(32, windowWidth * 0.06) }
}

/// 长简介(歌曲、歌手、专辑)那块定高滚动区:底边淡出多高、右边那根滚动条画在哪(07 章决策 263)。
public enum EditorialNotesScroll {
    /// 底边淡出多高,约一行半。正文末尾留同样高的空,滚到底时最后一行是清楚的。
    public static let fade: CGFloat = 28

    /// 滚动条离滚动区顶多远、多长;正文放得下、不用滚时为 nil。`content` 含末尾那段空,`offset` 是滚过去多少(回弹时会出界,夹住)。
    public static func thumb(viewport: CGFloat, content: CGFloat, offset: CGFloat) -> (y: CGFloat, height: CGFloat)? {
        guard viewport > 0, content > viewport + 1 else { return nil }
        let height = min(viewport, max(24, viewport * viewport / content))
        let progress = min(1, max(0, offset / (content - viewport)))
        return ((viewport - height) * progress, height)
    }
}

/// 歌词窗口上下边缘那段渐隐:顶上先全透明(右上玻璃胶囊占着那一截),再爬到全显;底边淡出。位置按视口高的比例。
public enum LyricsWindowEdgeFade {
    public static let topClear: CGFloat = 0.075
    public static let topSolid: CGFloat = 0.2
    public static let bottomSolid: CGFloat = 0.9

    /// 离视口顶 `y` 处的不透明度(0…1)。
    public static func opacity(y: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        guard viewportHeight > 0 else { return 1 }
        let f = y / viewportHeight
        if f <= topClear { return 0 }
        if f < topSolid { return (f - topClear) / (topSolid - topClear) }
        if f <= bottomSolid { return 1 }
        return max(0, (1 - f) / (1 - bottomSolid))
    }

    /// 整页静态文字(纯文本歌词)上下留白:滚到最顶时第一句、滚到最底时最后一句都落在全显的那一段里(07 章决策 194)。
    public static func plainTextInsets(viewportHeight: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let h = max(0, viewportHeight)
        return (max(40, h * topSolid + 4), max(60, h * (1 - bottomSolid) + 12))
    }
}

/// 右下角那几颗键选中时垫的圆底:有封面背景是白圆配深字,没有封面(深浅外观都是纯色底)是强调色圆配白字(07 章决策 256)。
public enum LyricsWindowActivePill: Equatable, Sendable {
    case whiteDisc
    case accentDisc

    public static func resolve(onArtwork: Bool) -> LyricsWindowActivePill { onArtwork ? .whiteDisc : .accentDisc }
}

/// 自绘列表给读屏元素报的焦点框。
public enum LyricsAccessibilityFrame {
    /// 从上往下量的一块换成 `accessibilityFrameInParentSpace` 要的坐标:它按左下原点算,不看父视图翻没翻转(07 章决策 257)。
    public static func inParentSpace(topDown rect: CGRect, parentHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: parentHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// 歌词窗口里「调歌词快慢」那一格(迷你控制条)和「…」菜单里的「歌词时间轴」此刻放什么。
///
/// 断网时这扇窗给搜索入口、不留时间轴;菜单栏面板和灵动岛断网时照旧留着,所以先后在这里定,
/// 别改 `LyricsLineDisplay.offersTimelineControls`(07 章决策 255)。
public enum LyricsWindowTimelineSlot: Equatable, Sendable {
    case timeline
    case search
    case none

    public static func resolve(_ display: LyricsLineDisplay, usesTranscript: Bool) -> LyricsWindowTimelineSlot {
        if display.offersSearch(usesTranscript: usesTranscript) { return .search }
        if display == .networkDown || !display.offersTimelineControls { return .none }
        return .timeline
    }
}

/// 歌词列表每行的景深(远近靠透明度 + 模糊区分,不靠字号)。
public enum LyricsWindowDepth {
    /// 距离封顶:再远的行都按这一档画。
    public static let maxDistance = 4

    /// 换句会提前滚动，字号等真正开唱才切换。间奏下标是上一句，前奏下标是 -1。
    public static func isUpcoming(index: Int, current: Int?, gap: Int?, overlapping: Set<Int>) -> Bool {
        index > (gap ?? current ?? -1) && !overlapping.contains(index)
    }

    /// 第 `index` 行离"当前"几行,带方向:负 = 在上面(唱过的),正 = 在下面(还没唱到),0 = 当前行,
    /// 封顶 ±`maxDistance`。锚点用**滚动锚**(空档里提前指向下一句),没有锚点返回 nil。
    /// 间奏进行中"当前"是那排「•••」,它排在锚点那一行后面:锚点那一行算上面第 1 行,下一句算下面第 1 行。
    public static func distance(index: Int, anchorIndex: Int?, inGap: Bool) -> Int? {
        guard let anchorIndex else { return nil }
        let d = inGap && index <= anchorIndex ? index - anchorIndex - 1 : index - anchorIndex
        return min(max(d, -maxDistance), maxDistance)
    }

    /// 「景深」三根滑杆:未唱 / 已唱变暗的强度、模糊强度,都是倍数,1 = 原样(07 章决策 216)。
    public struct Tuning: Equatable, Sendable {
        public var upcomingDim: Double
        public var pastDim: Double
        public var blur: Double

        public init(upcomingDim: Double = 1, pastDim: Double = 1, blur: Double = 1) {
            self.upcomingDim = upcomingDim
            self.pastDim = pastDim
            self.blur = blur
        }

        public static let standard = Tuning()
    }

    /// 不透明度:当前行 1;下面(没唱到的)比上面(唱过的)亮,按 Apple Music 同窗口截图拟合
    /// (07 章决策 90)。没有锚点 0.45。
    ///
    /// 变暗强度 k 作用在「比全亮暗了多少」上:1 − (1 − 原值) × k,随距离渐变的形状不变,夹在 0…1;k = 1 原样返回。
    /// 还没唱到第一句时整页都是没唱到的行,按未唱那一项。
    public static func opacity(distance: Int?, tuning: Tuning = .standard) -> Double {
        let base: Double
        let k: Double
        if let d = distance {
            if d == 0 { return 1 }
            let rows = min(abs(d), maxDistance)
            base = (d > 0 ? upcomingOpacity : pastOpacity)[rows - 1]
            k = d > 0 ? tuning.upcomingDim : tuning.pastDim
        } else {
            base = 0.45
            k = tuning.upcomingDim
        }
        guard k != 1 else { return base }
        return min(1, max(0, 1 - (1 - base) * k))
    }

    /// 下面 / 上面第 1…4 行的不透明度。
    private static let upcomingOpacity: [Double] = [0.56, 0.54, 0.44, 0.34]
    private static let pastOpacity: [Double] = [0.36, 0.31, 0.26, 0.22]

    /// 模糊半径:每远一行加 0.019 × 字号,下面第 1 行 0.042 × 字号、上面第 1 行 0.055 × 字号;
    /// 当前行不糊,没有锚点按 0.03 × 字号。整体乘模糊强度,0 = 不糊(图层版这时摘掉滤镜)。
    public static func blurRadius(distance: Int?, fontSize: CGFloat, tuning: Tuning = .standard) -> CGFloat {
        let radius: CGFloat
        if let d = distance {
            if d == 0 { return 0 }
            let rows = CGFloat(min(abs(d), maxDistance))
            radius = fontSize * ((d > 0 ? 0.023 : 0.036) + 0.019 * rows)
        } else {
            radius = fontSize * 0.03
        }
        return tuning.blur == 1 ? radius : radius * CGFloat(max(0, tuning.blur))
    }
}

/// 「切换迷你/完整尺寸」那个全局快捷键要切成哪种形态:窗口开着就换成另一种,没开就直接开成迷你(07 章决策 117)。
public enum LyricsWindowMiniToggle {
    public static func targetIsMini(windowOpen: Bool, isMini: Bool) -> Bool {
        windowOpen ? !isMini : true
    }
}

/// 迷你「单行 / 双行」那套显示哪几句。
public enum MiniLyricsSelection {
    /// 歌词窗口画的那份行。「卡拉OK效果」(迷你 `np:lyricsWindowMiniLyricsKaraoke`、完整 `np:lyricsWindowLyricsKaraoke`)关着时
    /// 每行压成整行(去掉逐字和逐词读音,背景人声留着),id、时间、译文、读音不变;开着原样返回(见 07 章决策 116)。
    public static func lines(_ lines: [LyricsWindowLine], karaoke: Bool) -> [LyricsWindowLine] {
        karaoke ? lines : lines.map { LyricsWindowLine(id: $0.id, timeMs: $0.timeMs, line: lineLevelKeepingBackground($0.line)) }
    }

    /// 压成整行,但背景人声留着:歌词窗口完整尺寸照样显示它,整行形态下整句静态画(07 章决策 163)。
    /// `lineLevel` 本身不带背景人声,别的展示面不画它。
    public static func lineLevelKeepingBackground(_ line: SyncedLyricLine) -> SyncedLyricLine {
        let flat = line.lineLevel
        guard let background = line.backgroundWords, flat.backgroundWords == nil else { return flat }
        return SyncedLyricLine(romanization: flat.romanization, translation: flat.translation, mainText: flat.mainText,
                               words: nil, wordGroups: nil, side: flat.side, plainText: flat.plainText,
                               backgroundWords: background, backgroundRomanization: line.backgroundRomanization)
    }

    /// 当前行:引擎给的下标有效才有。
    public static func currentIndex(currentLineIndex: Int?, lineCount: Int) -> Int? {
        guard let i = currentLineIndex, i >= 0, i < lineCount else { return nil }
        return i
    }

    /// 下一行:当前行的下一句;还没唱到第一句(当前行为 nil)时把第一句当预告。
    public static func nextIndex(currentLineIndex: Int?, lineCount: Int) -> Int? {
        guard let i = currentLineIndex else { return lineCount > 0 ? 0 : nil }
        let j = i + 1
        return j >= 0 && j < lineCount ? j : nil
    }

    /// 这一刻要不要画下一句。「单行」从不画:那一格空着的时候由接下来那一句占住(`slot`),
    /// 间奏 / 前奏里那一格是三颗点。「多行」走到这里说明退回了两行那套(没有同步歌词 / 电台口白),照两行画。
    public static func showsNextLine(layout: LyricsWindowMiniLyricsLayout) -> Bool {
        layout != .oneLine
    }

    /// 当前那一格画的那一句。`upcoming` = 还没开唱的那一句提前占住这一格:照当前行的尺寸画、
    /// 还没开始唱,到点直接开始填色,尺寸不变(07 章决策 126)。
    public struct Slot: Equatable {
        public let index: Int
        public let upcoming: Bool

        public init(index: Int, upcoming: Bool) {
            self.index = index
            self.upcoming = upcoming
        }
    }

    /// 当前那一格此刻画哪一句(单行 / 双行同一份);三颗点亮着时那一格是点,返回 nil。`gapMarkerIndices` 是
    /// 歌词窗口那份间奏点的下标(`LyricsGapMarker.index`,-1 = 前奏)。
    ///
    /// 有当前句就画当前句;两种时候画接下来那一句(`upcoming`):
    /// - 还没唱到第一句:短到不配三颗点的前奏,以及长前奏三颗点熄灭后到开唱那 `GapRule.leadMs`;
    /// - 间奏点熄灭后到下一句开唱那 `leadMs`:`scrollLineIndex` 已经领先一句,引擎的当前行却还停在上一句,
    ///   不顶上的话唱完的上一句会再亮一次。
    /// 没有间奏点的短间隙不算:那时 `scrollLineIndex` 也会领先(逐字歌词唱完即滚),上一句照旧留到下一句开唱。
    public static func slot(currentLineIndex: Int?, scrollLineIndex: Int?, lineCount: Int,
                            inGap: Bool, gapMarkerIndices: [Int]) -> Slot? {
        guard !inGap, lineCount > 0 else { return nil }
        guard let current = currentLineIndex else { return Slot(index: 0, upcoming: true) }
        guard current >= 0, current < lineCount else { return nil }
        if scrollLineIndex == current + 1, current + 1 < lineCount, gapMarkerIndices.contains(current) {
            return Slot(index: current + 1, upcoming: true)
        }
        return Slot(index: current, upcoming: false)
    }

    /// 「双行」下面那一句:当前那一格那一句的再下一句;那一格是三颗点时,是点后面要唱的那一句。
    public static func nextIndex(after slot: Slot?, currentLineIndex: Int?, lineCount: Int) -> Int? {
        guard let slot else { return nextIndex(currentLineIndex: currentLineIndex, lineCount: lineCount) }
        let next = slot.index + 1
        return next < lineCount ? next : nil
    }

    /// 这一行下面挂不挂罗马音 / 译文。当前句挂;下一句只在没有当前句陪着时挂 —— 前奏 / 间奏里那一格是三颗点,
    /// 下一句是这一刻唯一的一句歌词,同悬浮歌词「•••」下方那句。有当前句时下一句只是预告,不挂。
    public static func showsSubLines(isCurrentRow: Bool, hasCurrentLine: Bool) -> Bool {
        isCurrentRow || !hasCurrentLine
    }
}

/// Apple Music 式 vibrancy 的亮度档:次级文字用背景色相的亮化低饱和版,亮度按元素档位给,
/// 再保证跟背景的亮度差。
public enum AMVibrancy {
    /// - Parameters:
    ///   - brightness: 这类元素的基础亮度档(从暗封面反解出来的)。
    ///   - backgroundBrightness / backgroundSaturation: 烘焙背景的平均色(HSB)。
    ///   - minContrast: 跟背景的最小亮度差;nil = 不做对比度保护(控件类)。
    ///
    /// 方向是**提亮**:背景亮起来时把文字推到背景亮度 + minContrast(封顶 0.97)。唯一压暗分支是
    /// 背景又亮又淡(亮度 > 0.75 且饱和 < 0.5,近白封面),淡奶油提不出对比,退成背景亮度 − 0.32
    /// (不低于 0.22)的深色。
    public static func brightness(base brightness: Double, backgroundBrightness bgV: Double,
                                  backgroundSaturation bgS: Double, minContrast: Double?) -> Double {
        guard let minC = minContrast, bgV > 0, brightness - bgV < minC else { return brightness }
        if bgV <= 0.75 || bgS >= 0.5 {
            return min(0.97, max(bgV + minC, brightness))
        }
        return max(0.22, bgV - 0.32)
    }
}

/// 「设置 › 歌词窗口 › 打开」要的形态:预览停在迷你就开迷你窗,停在完整就开完整窗口。
///
/// 只认刚发出的请求:那次没开成(比如启动太早、打开窗口的入口还没就位),之后从菜单栏、快捷键
/// 打开时不该突然切成迷你。
public struct LyricsWindowFormRequest: Equatable, Sendable {
    public static let lifetime: TimeInterval = 3

    public let mini: Bool
    public let issuedAt: Date

    public init(mini: Bool, issuedAt: Date) {
        self.mini = mini
        self.issuedAt = issuedAt
    }

    /// 还算不算数。时钟往回拨过(now 早于发出时刻)也不算。
    public func isFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(issuedAt)
        return age >= 0 && age <= Self.lifetime
    }
}
