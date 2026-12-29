import SwiftUI
import Combine
import LyrimuseCore

/// 悬浮歌词卡片的尺寸常量。放在非泛型类型上,卡片外的代码(LineLayoutBudgets)也能引用。
enum OverlayMetrics {
    /// lyricsCard 的水平内边距。算可用宽度要减掉它。
    static let cardHorizontalPadding: CGFloat = 20
    /// lyricsCard 的上下内边距。上边比下边少:第一行的行框在字顶上方自带一截空白(ascender 高过字形),
    /// 两边给一样多时上沿看起来比下沿空。那截空白别靠压行高去省,高过汉字的字形会被裁。见 04 章决策 46。
    static let cardTopPadding: CGFloat = 4
    static let cardBottomPadding: CGFloat = 8
}

/// 悬浮歌词的窄订阅代理(同「歌词管理」LiveRowPlayback 的模式):PlaybackCoordinator 有 30+ 个
/// @Published、AppSettings 有 40+ 个,而 ObservableObject 的 objectWillChange 不分字段 —— 整对象订阅
/// 这两个单例的话,歌词窗口拖音量滑杆(soundVolume)、灵动岛/歌词窗口专属的封面与统计、设置页那几个
/// 与悬浮窗无关的宽度滑杆,每一次写入都会打醒悬浮窗整个 body。这里只转发悬浮窗真正读的
/// 字段,值类型一律 removeDuplicates。
///
/// sink 里只能用收到的参数值,不能回读源属性 —— @Published 在 willSet 时机发布,
/// 回读拿到的是上一拍的旧值。
///
/// anchor / currentLyricsOffsetMs 故意**不在**这里:它们只被 TimelineView 的每帧闭包
/// 消费,闭包按帧重跑、自己直读 PlaybackCoordinator.shared 就是最新值;订阅只会让
/// 重锚/校准这类事件多打醒一次整个 body(同 LiveRowPlayback 对 anchor 的处理)。
@MainActor
private final class OverlayPlayback: ObservableObject, PlayerCommandDimming {
    static let cardHorizontalPadding = OverlayMetrics.cardHorizontalPadding

    // ---- 来自 PlaybackCoordinator ----
    @Published private(set) var currentLine: SyncedLyricLine?
    /// 当前句在这一面的段里的下标,还没到第一句为 nil;下一句预览是它加一。换句动画按它给行编号、配对。
    @Published private(set) var lineIndex: Int?
    @Published private(set) var nextLineText: String?
    // 下一句摆哪一边,见 PlaybackCoordinator 同名属性的注释——独立于 currentLine.side。
    @Published private(set) var nextLineSide: LyricDuet.Side?
    // 下一行的罗马音/译文,见 PlaybackCoordinator 同名属性的注释——currentLine 为 nil 时
    // (前奏/间奏「•••」下方)那句其实是接下来的第一句本身,靠它们按正常行的规格展示。
    @Published private(set) var nextLineRomanization: String?
    @Published private(set) var nextLineTranslation: String?
    /// 下一行的逐词分组,只在 `currentLine` 为 nil(前奏/间奏「•••」下方)时用来把罗马音逐词标在
    /// 那句的字旁边(上方或下方按「注音位置」)。跟 `currentLine` 同一道「卡拉OK效果」闸:关着时当前行压成整行、不带分组,这里一起清。
    @Published private(set) var nextLineWordGroups: [SyncedLyricWordGroup]?
    /// 下一行的逐字,换句动画开着时在后台预先出主句那一份图用(`nextMainPrewarm`)。同一道「卡拉OK效果」闸。
    @Published private(set) var nextLineWords: [SyncedLyricWord]?
    /// 当前行的显示窗口(`LyricDisplayWindow`,跟 `PlaybackCoordinator.currentLineDwellSeconds` 同一份)。
    /// 滚动模式下没有逐字时间轴的行、以及当前行的译文 / 罗马音按它配速(`OverlayScrollingLyricRow.PacedWindow`)。
    @Published private(set) var currentLineWindow: OverlayScrollingLyricRow.PacedWindow?
    @Published private(set) var isPlayingNow = false
    /// 图层版逐字 / 配速行 / 间奏三点按墙钟自己跑动画:暂停通知先到、锚点已冻住而 isPlayingNow 还没翻时也算停着,
    /// 不然先按原速冲出去、等轮询报了暂停再跳回(同歌词窗口,07 章决策 167)。
    @Published private(set) var lyricsClockRunning = false
    /// 播放控制被拦下时的说明,没拦下是 nil(见 `PlaybackCoordinator.playbackControlsWithheldReason`)。
    @Published private(set) var controlsWithheldReason: String?
    /// 播放器自己标成不可用的指令,对应的键画灰(见 `PlaybackCoordinator.blockedCommands`)。进度条能不能拖也随它重算。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    /// 此刻有没有曲目。false = 停播/播放器没开/刚装好还没放过歌 —— 停播时
    /// `LocalPlaybackSource.clearIfWasPlaying` 会把 title/artist 连同几个"这首歌"的判定一起清空。
    /// 判据照抄灵动岛 `NotchLyricsWindowController.hasTrack`(title 或 artist 非空、或正在广告插播):
    /// 广告那一档必须算"有曲目",否则 Spotify 广告期间 title/artist 都空的话会画成品牌标记而不是「广告中」。
    /// 只订阅折算后的这一个 Bool、不订阅标题本身:换歌时标题变了但"有曲目"没变,不该打醒 body。
    @Published private(set) var hasTrack = false
    @Published private(set) var isFavorited: Bool?
    @Published private(set) var hasLyricsContent = false
    @Published private(set) var isCurrentTrackInstrumental = false
    @Published private(set) var currentTrackHasNoLyrics = false
    @Published private(set) var currentTrackUsesTranscript = false
    @Published private(set) var isAligningTranscript = false
    @Published private(set) var engineNetworkDown = false
    @Published private(set) var engineNotRunning = false
    @Published private(set) var isCurrentTrackAdBreak = false
    /// 电台口白:这一刻在放的不是歌,台里在说话。语义与 `isCurrentTrackAdBreak` 平行。
    @Published private(set) var isRadioTalkBreak = false
    @Published private(set) var currentLineFillSettled = true
    /// 间奏「•••」呼吸圆点(见 LyricsGapDotsView)的窗口边界——**不设门槛**的版本
    /// (`PlaybackCoordinator.rawGapWindow`),不是歌词窗口那份 `lyricsGapMarkers`。悬浮窗
    /// 没有"沿用上一行继续显示"这条退路,`currentLine` 一旦为 nil 就必须画点什么,门槛版
    /// (5s 前奏 / 6s 间奏起标)会把没达标的那几秒晾成静态「♪」,而没达标的短前奏/短间奏
    /// 比达标的场景常见得多。
    @Published private(set) var rawGapWindow: LyricsGapWindow?
    /// 此刻在一段**够格**的间奏里(歌词窗口会插「•••」的那种,`LyricsGapWindow.isMarked`)。
    /// 间奏里同步引擎的当前行仍停在上一句,这时视图把当前行当作没有,跟前奏一样画「•••」+
    /// 接下来那句;不够格的句间空档照旧留着上一句,不然每两句之间都闪一下圆点。
    @Published private(set) var inMarkedInterlude = false
    /// 悬浮歌词实际显示用的前景色 —— 语义同 PlaybackCoordinator.displayForegroundColor
    /// (那份保留给设置页预览等别处),这里预组合成单个去重值:三个输入(动态高亮色/
    /// "跟随封面"开关/手选前景色)任何一个变了才发一次。
    @Published private(set) var displayForegroundColor: Color = .white
    @Published private(set) var fixedTranslationColor: Color?
    var displayTranslationColor: Color { fixedTranslationColor ?? displayForegroundColor.overlayTranslation }

    /// 自定义的译文用自己的颜色和不透明度,不能再拿它当彩虹的蒙版。
    func usesRainbow(translation: Bool) -> Bool {
        rainbow && (!translation || fixedTranslationColor == nil)
    }

    /// 字换成流动彩虹(`AppSettings.overlayRainbow`)。只管歌词:图层行带 `Spec.rainbow`(字用 `LyricsOverlayView.karaokeFillInk` /
    /// `karaokeUnsungInk` 画),SwiftUI 画歌词的地方套 `LyricStrokeRainbow`(只看透明度)。上下两个显示色不变,状态文案、提示、
    /// 间奏三点照旧用它们。
    @Published private(set) var rainbow = false
    /// 卡片里整块文字的不透明度(`AppSettings.overlayTextOpacity`,已夹回范围)。不看文字颜色从哪来。
    @Published private(set) var textOpacity = OverlayTextOpacity.defaultValue
    // ---- 来自 AppSettings(只挑悬浮窗读的这一小片) ----
    @Published private(set) var lockPosition = false
    /// 「悬停时淡化」(见 AppSettings.overlayFadeOnHover)。
    @Published private(set) var fadeOnHover = false
    /// 淡到多少(`AppSettings.overlayHoverOpacity`,已夹回范围)。
    @Published private(set) var hoverOpacity = OverlayHoverFade.defaultValue
    /// 位置模式(见 AppSettings.overlayPlacementMode)。视图只关心一件事:内容块在窗口里
    /// 贴顶还是贴底(`.bottomCenter` 贴底,其余贴顶),见 body 末尾那条 `.frame(alignment:)`。
    @Published private(set) var placementMode: OverlayPlacementMode = .free
    @Published private(set) var showRomanization = true
    @Published private(set) var showTranslation = false
    @Published private(set) var showNextLinePreview = true
    /// 换句动画(见 AppSettings.overlayLineChangeAnimation)。
    @Published private(set) var lineChangeAnimation = false
    /// 下一句跟在下面还是上下交替(见 `OverlayNextLineArrangement`)。
    @Published private(set) var nextLineArrangement: OverlayNextLineArrangement = .below
    /// 整首最宽那一段,开着读音 / 译文时连那两行(`PlaybackCoordinator.overlayWidestMainRow`),「上下交替」定两行那一块的宽。
    @Published private(set) var songWidestMainRow: CGFloat?
    @Published private(set) var duetAlignmentOverride: OverlayDuetAlignmentOverride = .automatic
    /// 一行放不下时换行还是滚动(见 `OverlayLineOverflow`)。
    @Published private(set) var lineOverflow: OverlayLineOverflow = .wrap
    /// 读音 / 译文 / 下一句各自离上一行多远:设置里存着的那一组(已夹回范围)。视图读的是
    /// `LyricsOverlayView.rowSpacing`,那里先看编辑台拖动中的临时值。
    @Published private(set) var rowSpacing = OverlayRowSpacing.Values.standard
    /// 逐词读音标在字的上方还是下方(「注音位置」,所有按组标读音的展示面共用)。
    @Published private(set) var readingPosition = PerWordReadingPosition.standard
    /// 滚动模式下一行要占多高 = 字本身(`scrollTextHeight`)+ 描边那圈预留(`scrollStrokePadding`)。
    ///
    /// 滚动行必须显式定高:`MarqueeText` 的外壳是 `GeometryReader`,没有固有高度,不定高会在卡片的
    /// VStack 里跟别的行平分高度、互相重叠。
    /// 描边那圈不能漏:内容套了 `lyricsTextStroke`,四周各多出 `textStrokeInset`,
    /// 框只给字高的话描边上下沿会被裁掉。
    func scrollRowHeight(_ font: NSFont) -> CGFloat {
        scrollTextHeight(font) + scrollStrokePadding
    }

    /// 一行字本身的高度:`ascender − descender + leading`,再留 2pt 接住 g/q 的下伸部分
    /// (同 `MenuBarMarqueeRenderer.lineHeight`)。`OverlayLyricScrollView.textHeight` 必须是同一个式子。
    func scrollTextHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 2
    }

    /// 描边开着时一行上下两份预留加起来多高;关着为 0。
    var scrollStrokePadding: CGFloat {
        textStrokeInset * 2
    }

    /// 描边开着时每行四周各预留多少(这一档的 `OverlayTextStrokeWidth.inset`);关着为 0。按描边预留算的排版都读它,
    /// 跟两条描边路画出来的粗细是同一档。
    var textStrokeInset: CGFloat {
        OverlayTextStrokeWidth.inset(enabled: textStrokeEnabled, width: textStrokeWidth)
    }

    /// 图层行(滚动模式、换行模式的逐字行)的描边;关着为 nil。
    var layerStroke: LyricLayerStroke? {
        textStrokeEnabled ? LyricLayerStroke(color: NSColor(textStrokeColor), width: textStrokeWidth) : nil
    }

    @Published private(set) var mainFont: Font = .system(size: 20, weight: .bold)
    /// `mainFont` 背后那个原始磅值——`Font` 本身取不回数字,间奏点按字号比例算尺寸
    /// (跟歌词窗口的 `lyricFontSize` 同一用途)得单独接一份。
    @Published private(set) var mainFontSize: CGFloat = 20
    @Published private(set) var romanizationFont: Font = .system(size: 13, weight: .medium)
    @Published private(set) var translationFont: Font = .system(size: 14, weight: .regular)
    @Published private(set) var previewFont: Font = .system(size: 14, weight: .medium)
    @Published private(set) var previewRomanizationFont: Font = .system(size: 9, weight: .medium)
    @Published private(set) var textStrokeEnabled = false
    @Published private(set) var textStrokeColor: Color = .black.opacity(0.65)
    @Published private(set) var textStrokeWidth: OverlayTextStrokeWidth = .default
    /// 卡拉OK"未唱到"那一段实际显示用的颜色——跟 displayForegroundColor
    /// 完全对称的一对:「跟随封面」开着且这首歌已算出动态高亮色时用它,否则退回用户手选的
    /// 固定未唱色。两者是独立的颜色,不是同一个值的两种状态。
    @Published private(set) var displayKaraokeUnsungColor: Color = .white.opacity(0.35)
    @Published private(set) var backgroundIsVisible = false
    @Published private(set) var backgroundColor: Color = .clear
    /// 控制胶囊跟随歌词主题时的一套颜色(`AppSettings.overlayToolbarFollowsTheme`);关着为 nil。只在主题、封面色变了时
    /// 算一次,视图每次重画只读结果。
    @Published private(set) var toolbarPalette: OverlayToolbarPalette?
    /// 悬浮歌词背景毛玻璃,见 AppSettings.overlayBackgroundGlass。
    @Published private(set) var backgroundGlass = false
    /// 毛玻璃「浓淡」,见 AppSettings.overlayGlassIntensity / OverlayGlassIntensity。
    @Published private(set) var backgroundGlassIntensity: OverlayGlassIntensity = .regular
    /// 对唱行两侧留白的基准量(见 LyricDuetLayout)。窗宽和字号都会影响它,所以在这里
    /// 预组合成一个去重值 —— 免得视图为了算这一个数字去订阅两个高频设置。
    @Published private(set) var duetInsetUnit: CGFloat = 0
    /// 对唱舞台两侧各让出的量(见 OverlayCardGeometry.duetStageInset):窗口比
    /// 默认宽时左右声部只在正中一条带里分栏,多出来的宽度留给长句。同样由窗宽和字号预组合。
    @Published private(set) var duetStageInset: CGFloat = 0
    /// 卡片内容块拿得到的宽度 = 窗宽 − 两侧 20pt 卡片内边距。上面两个量的共同分母,
    /// 视图还要拿它跟"这一行不换行要多宽"相减,算出两侧留白能吃掉多少富余
    /// (见 `LyricsOverlayView.duetInsetScale`)。
    @Published private(set) var cardAvailableWidth: CGFloat = 0
    /// 四行字体的 AppKit 孪生,测宽用(见 `OverlayNaturalWidth`)。
    @Published private(set) var overlayNSFonts = OverlayNSFonts()
    /// 播放时间基准的指纹(锚点重发、暂停位置、歌词时间轴总偏移)和播放速率,交给图层行:
    /// 图层行只在装的那一刻读一次时间,这几样变了要靠它叫图层行重对,否则同一句里拖进度、
    /// 暂停时拖进度、调一次 200ms 的偏移(小于图层行 250ms 的重装阈值),填色都会停在旧位置直到换行。
    @Published private(set) var timingEpoch: Int = 0
    /// 这首只有一份没时间戳的纯文本(`PlaybackCoordinator.currentTrackPlainLyrics` 非空)。悬浮窗没法跟唱它,
    /// 但也不该说「暂无歌词」—— 歌词窗口那边正把它当静态文字显示着,两处说法得对得上。
    @Published private(set) var hasPlainLyrics = false
    /// 「无歌词时显示歌名」此刻要写的「歌名 — 歌手」(Core `OverlayNoLyricsTitle`),不换时 nil。
    @Published private(set) var noLyricsTitle: String?
    @Published private(set) var playbackRate: Double = 1
    private var subs: [AnyCancellable] = []
    /// 窗口摆没摆出来(`SurfaceFeedGate`):收起时换句才变的那几项(`gated`)不发,摆出来之前补发。编辑台预览不接闸,一直发。
    private let live = CurrentValueSubject<Bool, Never>(true)
    private var gateSubscription: AnyCancellable?

    /// 用到的颜色都取订阅发来的值,别在里面回读设置:`@Published` 在写入之前发,回读到的是旧值。
    private static func toolbarPalettes(_ p: PlaybackCoordinator, _ s: AppSettings) -> AnyPublisher<OverlayToolbarPalette?, Never> {
        let text = Publishers.CombineLatest4(p.$artworkAccentColor, s.$followsCoverArt, s.$foregroundColor, s.$overlayRainbow)
        let around = Publishers.CombineLatest4(s.$backgroundIsVisible, s.$backgroundColor, s.$textStrokeEnabled, s.$textStrokeColor)
        return Publishers.CombineLatest3(s.$overlayToolbarFollowsTheme, text, around)
            .map { enabled, text, around in
                OverlayToolbarPalette.resolve(enabled: enabled, theme: {
                    let (accent, followsCover, fixed, rainbow) = text
                    let (backgroundVisible, background, strokeEnabled, stroke) = around
                    return OverlayToolbarPalette.Theme(
                        text: OverlayToolbarPalette.RGB((followsCover ? accent : nil) ?? fixed), followsCover: followsCover, rainbow: rainbow,
                        background: backgroundVisible ? OverlayToolbarPalette.RGB(background) : nil, backgroundAlpha: background.srgbAlpha,
                        stroke: strokeEnabled ? OverlayToolbarPalette.RGB(stroke) : nil, strokeAlpha: stroke.srgbAlpha)
                }())
            }
            .eraseToAnyPublisher()
    }

    /// 接上真窗口的闸(视图出现时接一次)。
    func follow(_ gate: SurfaceFeedGate?) {
        guard let gate, gateSubscription == nil else { return }
        gateSubscription = gate.$isLive.sink { [live] in live.send($0) }
    }

    init() {
        let p = PlaybackCoordinator.shared
        let s = AppSettings.shared
        subs = [
            // 「卡拉OK效果」关着时把行压成整行(`SyncedLyricLine.lineLevel`):这一面的
            // 逐字填色、逐词罗马音标注都在下游按 `line.words` / `line.wordGroups` 走,压成整行之后
            // 它们自然走"这首歌没有逐字数据"那条路,渲染分支一处不用改。开关翻面也会重新发一次
            // 当前行,所以正在显示的那句当场变(不用等换行)。歌词窗口不经这里(迷你尺寸另有一颗)。
            // 这一面自己的那一份(按悬浮歌词的宽度断句,见 LocalPlaybackSource.overlayLyrics):当前句、下一句预览、
            // 当前句的显示窗口都从这里取,别混用逐行的 currentLine / nextLine*。
            Publishers.CombineLatest(p.$overlayLyrics.map(\.line), s.$overlayLyricsKaraoke)
                .map { line, karaoke in karaoke ? line : line?.lineLevel }
                .gated(by: live, assign: \.currentLine, on: self),
            p.$overlayLyrics.map(\.lineIndex).gated(by: live, assign: \.lineIndex, on: self),
            LocalPlaybackSource.shared.trackSongWidth(
                .overlayBlock,
                while: Publishers.CombineLatest3(live, s.$overlayNextLineArrangement, s.$showNextLinePreview)
                    .map { OverlayNextLineArrangement.needsSongWidth(surfaceShown: $0, arrangement: $1, showsNextLine: $2) }),
            p.$overlayWidestMainRow.removeDuplicates().sink { [weak self] in self?.songWidestMainRow = $0 },
            p.$overlayLyrics.map(\.nextText).gated(by: live, assign: \.nextLineText, on: self),
            p.$overlayLyrics.map(\.nextSide).gated(by: live, assign: \.nextLineSide, on: self),
            p.$overlayLyrics.map(\.nextRomanization).gated(by: live, assign: \.nextLineRomanization, on: self),
            p.$overlayLyrics.map(\.nextTranslation).gated(by: live, assign: \.nextLineTranslation, on: self),
            p.$overlayLyrics
                .map { lyrics -> OverlayScrollingLyricRow.PacedWindow? in
                    lyrics.lineWindow.map { .init(startMs: $0.startMs, dwellMs: $0.dwellMs) }
                }
                .gated(by: live, assign: \.currentLineWindow, on: self),
            Publishers.CombineLatest(p.$overlayLyrics.map(\.nextWordGroups), s.$overlayLyricsKaraoke)
                .map { groups, karaoke in karaoke ? groups : nil }
                .gated(by: live, assign: \.nextLineWordGroups, on: self),
            Publishers.CombineLatest(p.$overlayLyrics.map(\.nextWords), s.$overlayLyricsKaraoke)
                .map { words, karaoke in karaoke ? words : nil }
                .gated(by: live, assign: \.nextLineWords, on: self),
            p.$isPlayingNow.removeDuplicates().sink { [weak self] in self?.isPlayingNow = $0 },
            Publishers.CombineLatest(p.$isPlayingNow, p.$anchor.map { $0?.isFrozen ?? false })
                .map { playing, frozen in playing && !frozen }
                .removeDuplicates()
                .sink { [weak self] in self?.lyricsClockRunning = $0 },
            p.$playbackControlsWithheldReason.removeDuplicates().sink { [weak self] in self?.controlsWithheldReason = $0 },
            p.$blockedCommands.removeDuplicates().sink { [weak self] in self?.blockedCommands = $0 },
            // CombineLatest3 而不是三个独立 sink:三个输入要**同时**拿到才能算,独立 sink 里另两个
            // 只能回头读存储属性 —— 正是本文件头注说的 willSet 旧值坑(灵动岛那份同款写法)。
            Publishers.CombineLatest3(p.$title, p.$artist, p.$isCurrentTrackAdBreak)
                .map { title, artist, isAd in !title.isEmpty || !artist.isEmpty || isAd }
                .removeDuplicates()
                .sink { [weak self] in self?.hasTrack = $0 },
            p.$isFavorited.combineLatest(LyricsOverlayWindowController.debugFavorited).map { $1 ?? $0 }.removeDuplicates()
                .sink { [weak self] in self?.isFavorited = $0 },
            p.$hasLyricsContent.removeDuplicates().sink { [weak self] in self?.hasLyricsContent = $0 },
            p.$isCurrentTrackInstrumental.removeDuplicates().sink { [weak self] in self?.isCurrentTrackInstrumental = $0 },
            p.$currentTrackHasNoLyrics.removeDuplicates().sink { [weak self] in self?.currentTrackHasNoLyrics = $0 },
            p.$currentTrackUsesTranscript.removeDuplicates().sink { [weak self] in self?.currentTrackUsesTranscript = $0 },
            p.$isAligningTranscript.removeDuplicates().sink { [weak self] in self?.isAligningTranscript = $0 },
            p.$engineNetworkDown.removeDuplicates().sink { [weak self] in self?.engineNetworkDown = $0 },
            p.$engineNotRunning.removeDuplicates().sink { [weak self] in self?.engineNotRunning = $0 },
            p.$isCurrentTrackAdBreak.removeDuplicates().sink { [weak self] in self?.isCurrentTrackAdBreak = $0 },
            p.$isRadioTalkBreak.removeDuplicates().sink { [weak self] in self?.isRadioTalkBreak = $0 },
            p.$currentLineFillSettled.gated(by: live, assign: \.currentLineFillSettled, on: self),
            p.$rawGapWindow.gated(by: live, assign: \.rawGapWindow, on: self),
            p.$rawGapWindow.combineLatest(p.$lyricsGapMarkers)
                .map { raw, markers in raw?.isMarked(in: markers) ?? false }
                .gated(by: live, assign: \.inMarkedInterlude, on: self),
            Publishers.CombineLatest3(p.$artworkAccentColor, s.$followsCoverArt, s.$foregroundColor)
                .map { accent, follows, fg in (follows ? accent : nil) ?? fg }
                .removeDuplicates()
                .sink { [weak self] in self?.displayForegroundColor = $0 },
            Self.toolbarPalettes(p, s).removeDuplicates().sink { [weak self] in self?.toolbarPalette = $0 },
            s.$overlayTranslationColorHex.removeDuplicates()
                .sink { [weak self] in self?.fixedTranslationColor = $0.isEmpty ? nil : Color(hexWithAlpha: $0) },
            s.$overlayRainbow.removeDuplicates().sink { [weak self] in self?.rainbow = $0 },
            s.$overlayTextOpacity.map { OverlayTextOpacity.clamped($0) }.removeDuplicates()
                .sink { [weak self] in self?.textOpacity = $0 },
            s.$lockPosition.removeDuplicates().sink { [weak self] in self?.lockPosition = $0 },
            s.$overlayFadeOnHover.removeDuplicates().sink { [weak self] in self?.fadeOnHover = $0 },
            s.$overlayHoverOpacity.map { OverlayHoverFade.clamped($0) }.removeDuplicates()
                .sink { [weak self] in self?.hoverOpacity = $0 },
            s.$overlayPlacementMode.removeDuplicates().sink { [weak self] in self?.placementMode = $0 },
            // 悬浮歌词自己那份读音 / 译文(歌词窗口那份是 showRomanization / showTranslation),见 04 章决策 42。
            s.$overlayShowRomanization.removeDuplicates().sink { [weak self] in self?.showRomanization = $0 },
            s.$overlayShowTranslation.removeDuplicates().sink { [weak self] in self?.showTranslation = $0 },
            s.$showNextLinePreview.removeDuplicates().sink { [weak self] in self?.showNextLinePreview = $0 },
            s.$overlayLineChangeAnimation.removeDuplicates().sink { [weak self] in self?.lineChangeAnimation = $0 },
            s.$overlayNextLineArrangement.removeDuplicates().sink { [weak self] in self?.nextLineArrangement = $0 },
            s.$overlayDuetAlignmentOverride.removeDuplicates().sink { [weak self] in self?.duetAlignmentOverride = $0 },
            s.$overlayLineOverflow.removeDuplicates().sink { [weak self] in self?.lineOverflow = $0 },
            s.$perWordReadingPosition.removeDuplicates().sink { [weak self] in self?.readingPosition = $0 },
            Publishers.CombineLatest3(s.$overlayRomanizationSpacing, s.$overlayTranslationSpacing, s.$overlayNextLineSpacing)
                .map { OverlayRowSpacing.Values(romanization: $0, translation: $1, nextLine: $2) }
                .removeDuplicates()
                .sink { [weak self] in self?.rowSpacing = $0 },
            s.$mainFont.removeDuplicates().sink { [weak self] in self?.mainFont = $0 },
            s.$fontSize.map { CGFloat($0) }.removeDuplicates().sink { [weak self] in self?.mainFontSize = $0 },
            s.$romanizationFont.removeDuplicates().sink { [weak self] in self?.romanizationFont = $0 },
            s.$translationFont.removeDuplicates().sink { [weak self] in self?.translationFont = $0 },
            s.$previewFont.removeDuplicates().sink { [weak self] in self?.previewFont = $0 },
            s.$previewRomanizationFont.removeDuplicates().sink { [weak self] in self?.previewRomanizationFont = $0 },
            s.$textStrokeEnabled.removeDuplicates().sink { [weak self] in self?.textStrokeEnabled = $0 },
            s.$textStrokeColor.removeDuplicates().sink { [weak self] in self?.textStrokeColor = $0 },
            s.$textStrokeWidth.removeDuplicates().sink { [weak self] in self?.textStrokeWidth = $0 },
            // 跟随封面时**不能**直接给 accent 本身:已唱色(displayForegroundColor)在
            // 跟随封面时同样是这个 accent,原样传出去的话两段会是完全相同的颜色,卡拉OK的
            // 进度效果直接消失。这里补一次 dimOpacity,复现"未唱比已唱调暗"的观感,只是源头
            // 从固定 fg 换成了动态 accent。固定色(fixed,没开跟随封面时手选或迁移种下的那个)
            // 已经在存的时候就带着期望的深浅,不再额外调暗。
            Publishers.CombineLatest3(p.$artworkAccentColor, s.$karaokeUnsungFollowsCoverArt, s.$karaokeUnsungColor)
                .map { accent, follows, fixed in
                    (follows ? accent?.opacity(WordKaraokeGradient.dimOpacity) : nil) ?? fixed
                }
                .removeDuplicates()
                .sink { [weak self] in self?.displayKaraokeUnsungColor = $0 },
            s.$backgroundIsVisible.removeDuplicates().sink { [weak self] in self?.backgroundIsVisible = $0 },
            s.$backgroundColor.removeDuplicates().sink { [weak self] in self?.backgroundColor = $0 },
            s.$overlayBackgroundGlass.removeDuplicates().sink { [weak self] in self?.backgroundGlass = $0 },
            s.$overlayGlassIntensity.removeDuplicates().sink { [weak self] in self?.backgroundGlassIntensity = $0 },
            // 内缩基准:可用宽度 = 窗宽 − 两侧 20pt 内边距(见 lyricsCard 的 padding)。
            s.$overlayWidth.combineLatest(s.$fontSize)
                .map { width, font in
                    LyricDuetLayout.insets(
                        for: .leading,
                        availableWidth: CGFloat(width) - Self.cardHorizontalPadding * 2,
                        fontSize: CGFloat(font)
                    ).trailing
                }
                .removeDuplicates()
                .sink { [weak self] in self?.duetInsetUnit = $0 },
            // 对唱舞台:同一份可用宽度和字号,算舞台在卡片里居中后两侧各让出多少。
            s.$overlayWidth.combineLatest(s.$fontSize)
                .map { width, font in
                    OverlayCardGeometry.duetStageInset(
                        availableWidth: CGFloat(width) - Self.cardHorizontalPadding * 2,
                        fontSize: CGFloat(font))
                }
                .removeDuplicates()
                .sink { [weak self] in self?.duetStageInset = $0 },
            s.$overlayWidth
                .map { CGFloat($0) - Self.cardHorizontalPadding * 2 }
                .removeDuplicates()
                .sink { [weak self] in self?.cardAvailableWidth = $0 },
            s.$overlayNSFonts.removeDuplicates().sink { [weak self] in self?.overlayNSFonts = $0 },
            Publishers.CombineLatest3(p.$anchor, p.$pausedPositionMs, p.$currentLyricsOffsetMs)
                .map { anchor, paused, offset in
                    LyricsTimingEpoch.of(anchor: anchor, pausedPositionMs: paused, offsetMs: offset)
                }
                .removeDuplicates()
                .sink { [weak self] in self?.timingEpoch = $0 },
            p.$anchor.map { $0?.rate ?? 1 }.removeDuplicates().sink { [weak self] in self?.playbackRate = $0 },
            p.$currentTrackPlainLyrics.map { !$0.isEmpty }.removeDuplicates()
                .sink { [weak self] in self?.hasPlainLyrics = $0 },
            // 五个输入同时从参数拿(同 hasTrack 那条):纯音乐 / 无歌词不走防抖过的 `currentTrackLacksLyrics`,
            // 跟主行下面那两支读的是同两个值,不会先闪一下「纯音乐」再换成歌名。
            Publishers.CombineLatest4(s.$overlayShowsTitleWhenNoLyrics, p.$isCurrentTrackInstrumental,
                                      p.$currentTrackHasNoLyrics, Publishers.CombineLatest(p.$displayTitle, p.$displayArtist))
                .map { enabled, instrumental, noLyrics, track in
                    OverlayNoLyricsTitle.text(enabled: enabled, isInstrumental: instrumental, hasNoLyrics: noLyrics,
                                              title: track.0, artist: track.1)
                }
                .removeDuplicates()
                .sink { [weak self] in self?.noLyricsTitle = $0 },
        ]
    }
}

/// `LyricsOverlayView` 需要从"承载它的那个东西"那里知道的全部状态 —— 一组只读量加一次回调。
///
/// 抽成协议是为了让同一份视图既能装进真窗口,也能装进设置页那块编辑台(`OverlayEditorStage`),
/// 照灵动岛 `NotchChromeSource` 的先例。编辑台不另画一份简化渲染:两份渲染必然越漂越远,而设置页
/// 预览存在的全部意义就是所见即所得(见 04 章「编辑台改造记录」第八步)。
///
/// 预览侧**绝不能**拿 `LyricsOverlayWindowController.shared` 来凑这几个属性:那是个
/// `static let`,光是读一下属性就会执行 init() 建窗口并 orderFront —— 悬浮歌词关着的用户
/// 一打开设置页就会凭空多出一扇(不可见但已经装好监听器的)窗。编辑台用的是不建窗的
/// `OverlayPreviewChrome`(见 OverlayEditorStage.swift),这跟 `NotchPreviewChrome` 存在的
/// 理由是同一条。
@MainActor
protocol OverlayChromeSource: ObservableObject {
    /// 指针压在**歌词或控制排**上 —— 播放控制排(或锁定态的解锁提示)的显示条件。
    /// 从"指针在窗口上"收紧,命中区见 `OverlayControlHitTest.chromeHoverZone`。
    var isHoveringForControls: Bool { get }
    /// 指针在「悬停时淡化」的触发范围里:有背景时是整张卡片,背景透明时只有歌词文字(`OverlayHoverFade.isHovering`)。
    /// **不**含控制排:让开是为了看清歌词底下那块桌面,指针停在按钮排上时歌词不该跟着淡掉。
    var isHoveringFadeZone: Bool { get }
    /// 指针压在**控制排本身**上(播放控制胶囊,或锁定态那颗解锁按钮)。跟上面那个
    /// `isHoveringForControls` 是两件事:那个决定"要不要显示",这个决定"能不能
    /// 让它横向换边" —— 用户正瞄着按钮时把落点冻住,见 `OverlayControlsSidePin`。
    var isHoveringControlPill: Bool { get }
    /// 指针此刻压在**哪一颗**按钮上(nil = 一颗都没压着),用来画悬停高亮。判据在
    /// `OverlayControlHitTest.hoveredControl`,值由真窗口的全局鼠标监听器发布 ——
    /// 窗口常年点击穿透,`.onHover` 收不到事件(同这排按钮的点击为什么要由控制器分发)。
    var hoveredControl: OverlayControlID? { get }
    /// 长按拖动已经"武装",画一圈跟前景色同色的高亮描边。
    var isDragArmed: Bool { get }
    /// 「调整宽度」模式开着:控制排常驻、那颗键点亮,背景透明时虚线框出窗口边界。
    var isAdjustingWidth: Bool { get }
    /// 第一次解锁「锁定位置」时短暂弹一次的手势提示。
    var showDragHint: Bool { get }
    /// 通用的瞬态提示文字(全局快捷键的操作回声:"歌词偏移 +0.50s"、"已锁定位置"…)。
    /// nil = 此刻没有要显示的。跟 `showDragHint` 共用同一个显示位,同时有内容时它优先
    /// —— 它是用户**刚刚按了键**的直接回声,那条一次性手势提示可以等下次。
    var transientHint: String? { get }
    /// 预设模式(顶部 / 底部居中)下用户想拖窗口被拒时,控制排槽位里那条「🔒 已固定为…」胶囊的
    /// 文字;nil = 不显示。真窗口在 `armDragIfStillPressed` 里设、2.4 秒后清。
    var placementLockNotice: String? { get }
    /// 同一事件的抖动计数:每被拒一次 +1,视图据此让歌词卡左右抖一下(`OverlayRejectShake`)。
    var placementLockShakeTick: Int { get }
    /// 控制排该不该画在卡片**下方**(而不是常规的上方)。真窗口按「顶部居中」预设 / 自由拖动时
    /// 是否顶到可见区顶边动态算,见 `LyricsOverlayWindowController.recomputeControlsBelowCard`;
    /// 编辑台预览没有真实屏幕位置,只跟着预设走。
    var controlsBelowCard: Bool { get }
    /// 悬停时露不露出那排播放控制按钮。真窗口是 `AppSettings.overlayShowHoverControls` 的
    /// **滞后**镜像(悬停中改了先攒着,等这次悬停结束才生效,见
    /// `LyricsOverlayWindowController.showHoverControls` 声明处);编辑台预览没有真实悬停,
    /// 直接跟原始设置值同步。
    var showHoverControls: Bool { get }
    /// 播放控制排刚露出来。真窗口借这一下重读一次「喜欢」状态 —— 那要起一个 osascript
    /// 子进程,所以做成回调而不是让视图直接打 `PlaybackCoordinator`:设置页预览必须能把
    /// 这条副作用空实现掉(同 `NotchChromeSource.setExpanded` 的处理)。
    func controlsDidBecomeVisible()
    /// 读屏按下控制排里的一颗键。真窗口走跟点击同一个分发;预览外壳没有动作可做。
    func pressControl(_ id: OverlayControlID)
    /// 「排版」里三项间距拖动中的临时值(nil = 没在拖,用设置里的)。只有编辑台预览那份转发它;真窗口走默认的
    /// nil,松手提交之后才跟上 —— 拖动中不写设置、不碰真窗口,见 `OverlayRowSpacingDraft`。
    var rowSpacingDraft: OverlayRowSpacing.Values? { get }
    /// 这扇窗此刻真的看得见(打开着、没被 orderOut、occlusionState 含 `.visible`)。看不见时图层行停表、
    /// 间奏点停表,同灵动岛、歌词窗口按各自的可见性停表。
    /// 预览外壳没有自己的窗口,走默认的 true,停不停由设置窗口推下来的 `previewHostVisible` 管。
    var isSurfaceVisible: Bool { get }
    /// 真窗口摆没摆出来,`OverlayPlayback` 按它停发换句才变的那几项(`SurfaceFeedGate`)。预览外壳没有,一直发。
    var feedGate: SurfaceFeedGate? { get }
}

extension OverlayChromeSource {
    var isSurfaceVisible: Bool { true }
    var feedGate: SurfaceFeedGate? { nil }
    var rowSpacingDraft: OverlayRowSpacing.Values? { nil }
}

/// 设置页预览用的示例行 —— **真窗口恒传 nil**,排版逐像素不变。
///
/// 为什么要它:没在播放(或这首歌还没解析出歌词)时,真视图走的是 `mainLine` 的占位分支
/// (♪ /「搜索歌词中…」/「暂无歌词」),搬进设置页就是一张几乎空的卡 —— 而"改文字色/
/// 字体/描边能当场看见"正是那块预览存在的全部理由。
///
/// 带上译文/罗马音/下一句三条示例文字,是为了让那三个显隐开关在**没歌放**的时候也能当场
/// 看出效果 —— 它们各有独立的字号和不透明度,是这一页最难凭想象判断的几项。
struct OverlayPreviewLine {
    var line: SyncedLyricLine
    /// 下一句预览的文字。它在真窗口来自 `PlaybackCoordinator.nextLineText`、不在
    /// `SyncedLyricLine` 里,所以这里单独带一份。
    var nextLineText: String?
    /// 下一句的整行读音和译文。只在「交错」时画在下一句下面。
    var nextLineRomanization: String? = nil
    var nextLineTranslation: String? = nil
}

/// 控制排横向落点用的声部快照 —— 指针压在按钮上的那段时间里冻住不动。
///
/// 为什么要冻:对唱歌逐句换人唱时歌词每几秒就换一次边,控制排跟着换边,幅度就是大半个窗宽
/// (1016pt 宽的窗、默认字号下两个落点差 759pt)。用户瞄准某颗按钮的那零点几秒里正好赶上换行,
/// 按钮排会整条从指针底下抽走 —— 轻则点空(事件穿透到桌面),重则点到挪过来的另一颗按钮上,
/// 而这一排里有「关闭悬浮窗」和「锁定位置」两颗点错了要费事收拾的。
///
/// 判据用的是"指针**压在按钮排上**"(`OverlayChromeSource.isHoveringControlPill`),不是
/// "控制排显示着"(`isHoveringForControls`)—— 后者的命中区是"歌词 ∪ 控制排"的包围盒,
/// 指针只是停在歌词上、根本没在瞄按钮的时候也会一起冻住,控制排就不再跟着歌词换边。
/// 指针一离开按钮排,下一行就立刻回到"跟着歌词走"。
private enum OverlayControlsSidePin: Equatable {
    /// 没冻:跟着当前行走。
    case free
    /// 冻住:按压上按钮那一刻**当前行的原始声部**算(`nil` = 那一行没有对唱信息)。
    ///
    /// 存的是**原始**声部、不是算完的对齐方向:落点由"对齐方向"和"两侧内缩"两件事
    /// 合成,而这两件事在非自动的「对齐方式」覆盖下走的是两条不同的推导(见
    /// `OverlayDuetAlignmentOverride`)。只冻其中一半,换行时另一半照旧会变,冻了等于白冻。
    case pinned(LyricDuet.Side?)
}

/// 悬浮窗内容:主歌词,下面依次是罗马音、译文(都是可选的小字)和下一句预览。
/// 逐字填色走 AppKit 图层行(见 mainLine);换句默认是纯属性跳变,开了换句动画时
/// 由舞台交给 Core Animation(见 lineChangeRows)。
struct LyricsOverlayView<Chrome: OverlayChromeSource>: View {
    // 不直接 @ObservedObject 整个 PlaybackCoordinator/AppSettings —— 见 OverlayPlayback
    // 的注释,那两个单例上与悬浮窗无关的高频写入会打醒整个 body。
    @StateObject private var playback = OverlayPlayback()
    /// 逐字行文字实际矩形的旁路,见 WrapContentRectSink。@State 保证视图重建时是同一个实例。
    @State private var wrapContentSink = WrapContentRectSink()
    /// 下一句预览折行时(`upcomingWordRows`、换行模式的 `upcomingGroupColumns`)文字实际矩形的旁路,同上。
    @State private var upcomingContentSink = WrapContentRectSink()
    /// 滚动模式下读音、译文那两条配速图层行(`pacedLayerRow`)文字实际矩形的旁路,同上。
    @State private var romanizationRowSink = WrapContentRectSink()
    @State private var translationRowSink = WrapContentRectSink()
    // 悬停展示控制按钮/长按拖动这套手势由 WindowController 用全局鼠标监听器实现
    // (背景常年点击穿透,原生 .onHover 收不到事件),这里只读它算出来的结果
    // (isHoveringForControls/isDragArmed)展示对应视觉效果,不自己维护 @State。
    //
    // 别写成 "= LyricsOverlayWindowController.shared" 默认值:这个 View 正是在
    // LyricsOverlayWindowController 自己的 init() 里被构造出来的(装进 NSHostingView),
    // 这时候 .shared 这个 static let 的一次性初始化(dispatch_once)还没跑完,构造过程中
    // 再访问 .shared 会在同一线程递归触发同一个 dispatch_once,被系统判成非法重入而
    // SIGTRAP 崩溃(EXC_BREAKPOINT,栈顶是 _dispatch_once_wait)。所以是必填参数,由外部
    // 显式传入当时已经拿到手的 self。
    // 不加 private:另一个文件(LyricsOverlayWindowController.swift)要通过编译器合成的
    // memberwise init 传入,标 private 会让那个 init 的访问级别一并降到 private,跨文件调不到。
    // 类型是协议而不是那个具体类:设置页编辑台要渲染同一份视图,而它绝不能碰 .shared
    // (见 OverlayChromeSource 的注释)。真窗口那唯一一个构造点靠类型推导拿到
    // Chrome == LyricsOverlayWindowController。
    @ObservedObject var overlayController: Chrome
    /// 只给按钮悬停高亮用(见 `iconButton`):辅助功能开了「减弱动态效果」就不补间,但高亮
    /// **照画** —— 它回答的是"指针现在在哪颗按钮上",是功能反馈,不是装饰(同灵动岛那批
    /// `reduceMotion ? nil : .spring(...)` 的取舍)。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 换句动画舞台里各行上报的矩形(见 `OverlayLineChangeReports`)。只有发出它们的那一层观察它,这里不观察。
    @State private var lineChangeReports = OverlayLineChangeReports()
    /// 换句时舞台撑住的高度到点放开,要这里重算一次(见 `OverlayLineChangeStage.layoutTick`)。
    @State private var lineChangeLayoutTick = 0
    /// 设置页编辑台里那一份:设置窗口看不见时跟暂停一样停表(见 PreviewHostVisibility.swift)。
    /// 桌面上那扇真窗读到的恒为 true。
    @Environment(\.previewHostVisible) private var previewHostVisible

    /// 预览宿主(设置窗口)和真窗口自己的可见性取与,见 `OverlayChromeSource.isSurfaceVisible`。
    private var surfaceVisible: Bool { previewHostVisible && overlayController.isSurfaceVisible }

    // 悬浮窗高度跟着内容动态变化(见 LyricsOverlayWindowController.updateHeight)——这里
    // 汇报"这次渲染实际需要多高",不需要就什么都不做(默认空闭包,方便预览/测试构造)。
    var onContentHeightChange: (CGFloat) -> Void = { _ in }
    // 播放控制按钮胶囊的实际屏幕矩形,汇报给 WindowController 当作"点击穿透的例外热区"
    // ——只有落在这个矩形里的鼠标事件才会被窗口正常接收,其它任何地方(包括歌词文字
    // 本身)永远穿透。按钮没显示时(锁定/未悬停)报 .zero。
    var onControlsFrameChange: (CGRect) -> Void = { _ in }
    /// 胶囊里每个按钮各自的矩形(overlayContent 命名坐标空间)。窗口常年点击穿透,
    /// SwiftUI 收不到鼠标事件,点击由控制器按这些矩形自己分发 —— 见
    /// LyricsOverlayWindowController.performControlAction。
    var onControlRectsChange: ([OverlayControlID: CGRect]) -> Void = { _ in }
    /// 歌词**文字**实际占据的矩形(overlayContent 命名坐标空间,多元素并集)。
    /// 接不接住点击、控制排出不出来、背景透明时淡不淡都按它判 —— 见 LyricsTextRectPreferenceKey。
    var onLyricsTextRectChange: (CGRect) -> Void = { _ in }
    /// 歌词卡片(背景那块圆角矩形)的范围,坐标同上。有背景时「悬停时淡化」按它判。
    var onCardRectChange: (CGRect) -> Void = { _ in }
    /// 设置页编辑台的可点区域用:主行、读音 / 译文 / 下一句各自的矩形,坐标在这个命名坐标空间里(编辑台在画布那层定的)。
    /// nil = 不量,那几层测量整个不挂 —— 真窗口恒为 nil。见 04 章决策 43。
    var contentRowRectsSpace: String? = nil
    var onContentRowRectsChange: ([OverlayContentRow: CGRect]) -> Void = { _ in }
    /// 设置页预览的示例行,真窗口恒为 nil —— 见 OverlayPreviewLine。
    var previewLine: OverlayPreviewLine? = nil

    // 固定值,不是设置项——加一个圆角纯粹是给"背景颜色"这个设置配套的实现细节,免得
    // 用户一开背景色看到的是个生硬的直角矩形;两个参考的开源实现里圆角都不是用户可调项。
    private let overlayBackgroundCornerRadius: CGFloat = 16
    private let overlayCoordSpaceName = "overlayContent"
    /// 控制排横向落点的"冻结"状态,见 `OverlayControlsSidePin`。
    @State private var controlsSidePin: OverlayControlsSidePin = .free
    /// 控制排按钮的悬浮提示此刻显示的是哪一颗(nil = 不显示),以及气泡自己量出来的尺寸。
    /// 见 `controlTooltipOverlay`。
    @State private var shownControlTooltip: OverlayControlID?
    @State private var controlTooltipSize: CGSize = .zero

    // 播放控制排该不该显示:开关开着、悬停中、且没锁定位置。抽成计算属性是因为下面有三处要用
    // 同一个判断(可见性、是否接受点击、热区要不要上报),散开写容易改漏其中一处。
    //
    // 判据本体在 Core(`OverlayControlHitTest.controlsShown`,有 selftest),不要在这里
    // 就地展开:控制器侧 `handleMouseEvent` 的 `controlsShown` 要跟这里**逐字同一条** ——
    // 它决定收不收回点击穿透、点击分发到哪颗按钮。两边长歪就是"看不见却挡手"或
    // "看得见点不动"。
    /// 拖动中不显示:那时点不了,而且拖动全程控制排换在卡片下方(见 `LyricsOverlayWindowController.armDragIfStillPressed`)。
    private var controlsVisible: Bool {
        OverlayControlHitTest.controlsShown(
            hovering: overlayController.isHoveringForControls,
            positionLocked: playback.lockPosition,
            hoverControlsEnabled: overlayController.showHoverControls,
            adjustingWidth: overlayController.isAdjustingWidth) && !overlayController.isDragArmed
    }

    /// 「悬停时淡化」的当前不透明度(`OverlayHoverFade.opacity`),1 = 没淡。
    ///
    /// 淡到 0 也只动透明度、不 orderOut:orderOut 会打断 `updateActualVisibility` 那套
    /// 状态机(它同时被"暂停时隐藏""截屏时隐藏""手动开关"三方驱动),而且窗口一藏鼠标监听器就卸了,
    /// 指针移出去也恢复不回来。
    ///
    /// 控制器按同一个函数、同样几个输入算一份(`LyricsOverlayWindowController.fadeOpacity`),管窗口阴影和停表。
    private var hoverFadeOpacity: Double {
        OverlayHoverFade.opacity(
            enabled: playback.fadeOnHover, hovering: overlayController.isHoveringFadeZone,
            adjustingWidth: overlayController.isAdjustingWidth, dragging: overlayController.isDragArmed,
            dimmed: playback.hoverOpacity)
    }

    /// 这一屏实际要画的那一行。真窗口恒等于 `playback.currentLine`(`previewLine` 是 nil),
    /// 排版逐像素不变;设置页预览在没有真实行时退到示例行。
    ///
    /// 收在这**一个**计算属性里,而不是只在 `mainLine` 里挑一次:译文、罗马音、逐词
    /// 分组、对唱声部、换行缓存 key 读的都得是同一行,漏掉任何一处就会变成"示例句显示
    /// 出来了、译文却按空行算"。
    ///
    /// 够格的间奏里恒为 nil(见 `OverlayPlayback.inMarkedInterlude`)。
    private var line: SyncedLyricLine? {
        playback.inMarkedInterlude ? nil : (playback.currentLine ?? previewLine?.line)
    }

    /// 这一屏画的是不是示例行。
    private var showingPreviewLine: Bool { playback.currentLine == nil && previewLine != nil }

    /// 下一句预览的文字。示例行在场时用示例那句 —— 它不在 `line` 里,真窗口那边同样是从
    /// 协调器单取的一条(见 `OverlayPlayback.nextLineText`)。
    private var nextLineText: String? {
        showingPreviewLine ? previewLine?.nextLineText : playback.nextLineText
    }

    var body: some View {
        // 按钮排在**歌词卡片上方**,而且**槽位常驻**(不显示时只是透明+不接受点击),两点缺一
        // 不可,原因分别是:
        //
        // 1) 放上方是用户明确要的。但如果照旧写成 `if controlsVisible { ... }`
        //    再放在歌词前面,按钮一出现就会把下面的歌词整个往下推 —— 那正是刚修掉的"悬停时
        //    歌词跳动"的反向版本(见下面 .frame(maxHeight:alignment:.top) 那段注释)。槽位常驻
        //    之后内容高度恒定,歌词的位置跟悬不悬停完全无关。
        // 2) 按钮排放在卡片**外面**而不是塞进卡片里:它自己已经是一个独立的深色胶囊
        //    (见 playbackControls 的 .background(.black.opacity(0.55), in: Capsule())),不需要
        //    借歌词卡片的背景。放外面还有个实际好处 —— 常驻槽位那块空白落在卡片之外,
        //    "深色卡片/浅色卡片"这类有可见背景的主题不会在卡片顶部多出一条空带。
        //
        // 3) **例外:槽位放到卡片下方**——「顶部居中」预设恒如此;「自由」模式下卡片上方放不下
        //    整个槽位(会伸进可见区顶边以上、被真实菜单栏挡住,层级比这扇 `.floating` 悬浮窗高,
        //    盖住的部分既看不见也点不到)时也放下面,让卡片能贴到可见区顶边、槽位仍留在够得着的
        //    地方。判据在 `LyricsOverlayWindowController.controlsBelowCard`。
        //    「底部居中」保持上方不动(守底边,贴 Dock,上面本来就有富余空间)。锁定态解锁
        //    提示跟着同一个槽位走。
        VStack(spacing: 0) {
            if !controlsSlotBelow { controlsSlot }
            lyricsCard
            if controlsSlotBelow { controlsSlot }
        }
        .coordinateSpace(name: overlayCoordSpaceName)
        .modifier(controlTooltipOverlay)
        // 纯测量用,不影响视觉——把这次渲染真正需要的高度(按钮槽位+歌词卡片)报给窗口控制器
        // 去调整窗口高度,长歌词换行到第二行时窗口跟着变高、不被裁掉。
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ContentHeightPreferenceKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(ContentHeightPreferenceKey.self) { onContentHeightChange($0) }
        .onPreferenceChange(ControlsFramePreferenceKey.self) { onControlsFrameChange($0) }
        .onPreferenceChange(ControlRectsPreferenceKey.self) { onControlRectsChange($0) }
        .onPreferenceChange(LyricsTextRectPreferenceKey.self) { onLyricsTextRectChange($0) }
        .onPreferenceChange(OverlayCardRectPreferenceKey.self) { onCardRectChange($0) }
        .onPreferenceChange(ContentRowRectsPreferenceKey.self) { onContentRowRectsChange($0) }
        .animation(.easeOut(duration: 0.16), value: controlsVisible)
        .animation(.easeOut(duration: 0.3), value: overlayController.showDragHint)
        .animation(.easeOut(duration: 0.2), value: overlayController.transientHint)
        .animation(.easeOut(duration: 0.2), value: overlayController.placementLockNotice)
        // 「悬停时淡化」。挂在**测量之后** —— opacity 不改布局,所以放哪一层都不影响上面
        // 那三条 preference 报出去的高度/热区;放这里只是让它和上面两条动画归在一起看得清。
        // 淡出比淡入慢一点(0.18 vs 0.12):指针扫过去要立刻让开才有用,回来时慢一点更从容。
        .opacity(hoverFadeOpacity)
        .animation(.easeOut(duration: hoverFadeOpacity < 1 ? OverlayHoverFade.dimSeconds : OverlayHoverFade.restoreSeconds),
                   value: hoverFadeOpacity)
        // 控制排每次露出来时重读一次"喜欢"状态。这条状态不跟着 2 秒轮询走(每次读要起一个
        // osascript 子进程,为一个几乎不变的布尔值那么干不值当),换歌时刷一次之外,就靠这里
        // ——正好覆盖"用户刚在 Music.app 里自己点了心、回头来看悬浮窗"这种情况。
        //
        // 走 chrome 的回调而不是直接打 PlaybackCoordinator:设置页编辑台渲染的是同一份视图,
        // 那边必须能把这条副作用空实现掉(见 OverlayChromeSource.controlsDidBecomeVisible)。
        .onChange(of: controlsVisible) { _, visible in
            if visible { overlayController.controlsDidBecomeVisible() }
        }
        .onAppear { playback.follow(overlayController.feedGate) }
        // 指针压上按钮排的那一刻把横向落点冻住,离开立刻解冻 —— 理由(以及为什么判据是
        // "压在按钮排上"而不是"控制排显示着")见 OverlayControlsSidePin。
        .onChange(of: overlayController.isHoveringControlPill) { _, onPill in
            controlsSidePin = onPill ? .pinned(line?.side) : .free
        }
        // 第二道闸:指针离开整扇窗时控制排本来就藏起来了,不该再留着一份陈旧快照。控制器
        // 在"窗口隐藏/锁定/卸掉监听器"几处也会顺手清掉 isHoveringControlPill,但那是四个
        // 分散的赋值点,漏一个就会冻死;这里只认"整窗悬停"这一个总闸,漏不掉。
        .onChange(of: overlayController.isHoveringForControls) { _, hovering in
            if !hovering { controlsSidePin = .free }
        }
        // 内容必须**贴着窗口的锚边**放(贴顶;「底部居中」下贴底),不能让它在窗口里居中。
        //
        // 这一行之前的修饰符只约束了宽度,高度就是内容的固有高度;而窗口高度有 120pt 的
        // 地板(updateHeight 里的 max(overlayDefaultHeight, …)),单行歌词的内容比它矮不少。
        // NSHostingView 比内容高的时候,SwiftUI 默认把内容**垂直居中**放 —— 于是内容高度一变,
        // 整块内容(连同歌词文字)就会在窗口里上下移动半个差值。
        //
        // 用独立的 SwiftUI 沙盒逐像素量过(同样的修饰符链 + 固定 120pt 宿主):
        //   居中:静止时内容顶边距窗口顶 30.0pt,内容变高后 17.0pt —— 上移 13pt
        //   贴顶:两种状态都是 0.0pt —— 纹丝不动
        //
        // 贴哪一边跟窗口从哪一边长是同一件事(LyricsOverlayWindowController.updateHeight):守顶边
        // 向下长就贴顶,「底部居中」守底边向上长就贴底 —— 这样锚边那一侧的文字永远不动,只有
        // 新增的行往另一侧展开。贴顶时热区换算 `windowHeight - rect.maxY` 隐含"内容块顶边 ==
        // 窗口顶边";贴底时内容块顶边在窗口顶边下方 (窗高 − 内容高),换算多扣这一截
        // (`OverlayControlHitTest.contentTopInset`),两种对齐下按钮命中区都对得上。
        //
        // 必须加在所有 background/测量修饰符**之后**:加在前面的话,那个测内容高度的
        // GeometryReader 量到的会变成整个窗口高度,updateHeight 就再也收不到真实内容高度了。
        //
        // `minHeight: 0` 不能省:内容变高的那一拍窗口还没长(高度要经 preference → updateHeight
        // 绕一圈,晚几帧),只写 maxHeight 的 frame 会取内容高度、比宿主高,NSHostingView 又把
        // 它垂直居中,整块歌词上跳半个差值、等窗口长好再落回来。钉住 minHeight 后 frame 恒等于
        // 宿主高度,多出来的内容照 alignment 从锚边那一侧往外溢(先被裁掉几帧),锚边的字不动。
        .frame(minHeight: 0, maxHeight: .infinity, alignment: playback.placementMode.anchorsBottom ? .bottom : .top)
        // 「调整宽度」模式下左右两条可拖的边从上到下垫一层几乎看不见的底:WindowServer 按像素 alpha
        // 判指针落在哪扇窗,全透明的地方(卡片外、控制排槽位两侧)即使收回了点击穿透也会漏给下层
        // App,光标和按下都归它。宽度跟 `OverlayWidthDrag.edgeBand` 一致;overlay 不参与布局。
        .overlay {
            if overlayController.isAdjustingWidth {
                HStack(spacing: 0) {
                    Color.black.opacity(0.001).frame(width: OverlayWidthDrag.edgeBand)
                    Spacer(minLength: 0)
                    Color.black.opacity(0.001).frame(width: OverlayWidthDrag.edgeBand)
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// 控制排槽位放在歌词卡片**下方**还是上方,判据见 `OverlayChromeSource.controlsBelowCard`
    /// 与 body 头注第 3 条。
    private var controlsSlotBelow: Bool { overlayController.controlsBelowCard }

    /// 卡片底边距。背景透明、控制排在卡片下方时为 0:看不见卡片边,这截只是歌词和控制排之间的空白;
    /// 控制排在上方时卡片底边就是窗口底边,留着它,字的阴影不被窗口裁掉。见 04 章决策 57。
    private var cardBottomPadding: CGFloat {
        controlsSlotBelow && !playback.backgroundIsVisible ? 0 : OverlayMetrics.cardBottomPadding
    }

    /// 播放控制排 / 锁定态解锁提示 / 位置已固定提示 三者共用的那一个槽位。常驻、透明度切换,
    /// 三个状态**等高**(胶囊 22pt + 离卡片 4pt + 离窗口边 4pt),切来切去歌词不跳。
    private var controlsSlot: some View {
        // 锁定态下这个槽位换成"解锁"提示,不叠在歌词上面——跟播放控制排共用同一个槽位、同一套"常驻+
        // 透明度切换"处理,理由跟下面播放控制排的注释一致:槽位常驻才能保证歌词位置
        // 不随悬不悬停跳动。
        Group {
            // 预设模式下想拖窗口被拒:这个槽位临时换成一条醒目的"🔒 已固定"胶囊;同时卡片
            // 整体左右抖一下(见 lyricsCard 上的 OverlayRejectShake)。优先级最高:此刻用户的手正在窗口上。
            if let notice = overlayController.placementLockNotice {
                placementLockPill(notice)
            } else if playback.lockPosition {
                previewGlassGroup(unlockPill)
                    .opacity(unlockPillVisible ? 1 : 0)
                    .accessibilityHidden(!overlayController.showHoverControls)
                    .allowsHitTesting(unlockPillVisible)
                    .animation(.easeOut(duration: 0.16), value: unlockPillVisible)
            } else {
                // 透明度 0 的内容读屏看不到,而读屏没有悬停:写明不藏,没悬停时也按得到。关了「悬停时显示播放控制」的照样藏。
                previewGlassGroup(playbackControls)
                    .opacity(controlsVisible ? 1 : 0)
                    .accessibilityHidden(!overlayController.showHoverControls)
                    // 不显示时不接受点击 —— 槽位虽然常驻,但那时它必须对鼠标完全透明,否则会
                    // 在歌词上方挖出一块"看不见却挡手"的区域。
                    .allowsHitTesting(controlsVisible)
                    // 把这排按钮的真实位置汇报上去,当作点击穿透的例外热区(见
                    // WindowController.updateControlsHotZone)。
                    //
                    // 这里永远报真实矩形,不写成"没显示时报 .zero"来兼表可见性:.zero 只有一个含义 ——
                    // "这一轮没有任何人报告位置"(树里没设过这个 key 的分支贡献的就是它,见
                    // ControlsFramePreferenceKey),可见性判断在控制器侧(见 handleMouseEvent 里的 controlsShown)。
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: ControlsFramePreferenceKey.self,
                                value: proxy.frame(in: .named(overlayCoordSpaceName))
                            )
                        }
                    )
            }
        }
        // 跟窗口边留一点呼吸空间——这个槽位若紧贴 VStack 顶端、跟窗口内容区顶边零距离,
        // 锁定态下"🔒 解锁"这颗孤立的小胶囊尤其明显。这两个 padding 必须挂在
        // Group 上(三个分支的外面),不能只加给 unlockPill 自己——playbackControls
        // 不加的话三个状态就不一样高,锁定/解锁切换时内容会整体挪动。
        // 槽位在卡片下方时两条边对调:离窗口边的那 4pt 在下、离卡片的那 4pt 在上。
        .padding(controlsSlotBelow ? .bottom : .top, 4)
        .padding(controlsSlotBelow ? .top : .bottom, 4)
        // 整格高度钉在 OverlayPlacement.controlsSlotHeight:「自由」模式翻面时窗口按这个数反向挪,卡片才不动。
        .frame(height: OverlayPlacement.controlsSlotHeight)
        // 设置页预览里这排键按不动,不给读屏。
        .accessibilityHidden(previewLine != nil)
        // 横向跟着歌词块走 —— 这一格若只吃外层 `VStack(spacing: 0)` 默认的 `.center` 对齐,
        // 而歌词卡片自己是 `.frame(maxWidth:.infinity, alignment: duetFrameAlignment)`,
        // 对唱歌把歌词甩到右半边时,按钮排还会钉在整扇窗正中,差出大半个窗宽。普通歌看
        // 不出来纯属巧合:`duetSide` 兜底就是 `.center`,两边算出来正好同一个位置。
        //
        // 留白 = 卡片内缩 + 卡片水平内边距(`OverlayCardGeometry.controlsInsets`,跟卡片
        // 共用 core 里同一份几何),再按同一个方向靠边 —— 按钮排的近侧边缘因此跟歌词块
        // 的近侧边缘严格重合,不是靠肉眼凑。合唱/普通歌两侧对称,按钮排居中。
        //
        // 故意**不加动画**:歌词换行默认是纯属性跳变(见 LyricsOverlayView 的注释),按钮排跟着一起
        // 硬切才对得上;而且动画途中 `ControlRectsPreferenceKey` 会逐帧上报中间位置,
        // 控制器按矩形分发的点击会落在"飞到一半"的按钮上。
        //
        // 只在背景透明时跟:有背景(纯色 / 毛玻璃)时卡片本身就是一块看得见的底,按钮排
        // 在整扇窗正中,见 `controlsFollowLyrics`。
        .padding(.leading, controlsInsets.leading)
        .padding(.trailing, controlsInsets.trailing)
        .frame(maxWidth: .infinity, alignment: controlsFrameAlignment)
    }

    /// 对唱歌词的左右分栏(见 LyricDuet)——这是**对齐方向**用的值,已经套过设置页的
    /// 「对齐方式」覆盖(见 OverlayDuetAlignmentOverride):自动模式下按真实声部
    /// (nil = 没有演唱者标记的普通歌,兜底居中);非自动模式下**每一行**(不管有没有
    /// 真实声部信息)都固定成用户选的那个方向。
    ///
    /// 不要把这个值传进 duetInsets —— 那里要的是"对唱留白按哪个声部算",跟"往哪边对齐"是两件事,
    /// 非自动模式下留白必须归零(见 `OverlayDuetAlignmentOverride.effectiveDecorationSide`)。
    private var duetSide: LyricDuet.Side {
        if let alternate = alternatePlacement { return alternate.currentSide }
        return alignmentOverride.effectiveAlignmentSide(realSide: line?.side)
    }

    /// 实际按哪种「对齐方式」排:交错开着时「自动」当「居中」(见 `OverlayNextLineArrangement.effectiveAlignment`)。
    /// 视图里跟声部有关的对齐、留白、下一句字号一律读这个,别直接读 `playback.duetAlignmentOverride`。
    private var alignmentOverride: OverlayDuetAlignmentOverride {
        OverlayNextLineArrangement.effectiveAlignment(
            playback.duetAlignmentOverride, arrangement: playback.nextLineArrangement,
            showsNextLine: playback.showNextLinePreview)
    }

    /// 上下交替这一刻怎么摆(04 章决策 89);nil = 下一句照常跟在下面。设置页示例行按第一句摆(当前句在上)。
    private var alternatePlacement: OverlayNextLineArrangement.AlternatePlacement? {
        OverlayNextLineArrangement.alternatePlacement(
            arrangement: playback.nextLineArrangement, showsNextLine: playback.showNextLinePreview,
            lineIndex: showingPreviewLine ? 0 : playback.lineIndex,
            hasLine: line != nil, hasNextLine: nextLineText != nil)
    }

    /// 上下交替时两行那一块的宽:整首主行最宽那一段加描边预留,一首歌里不变,换句时正在唱的那一行不跟着挪;
    /// 不比眼下这两句窄(逐词读音按组排时比只量文字宽)。还不知道整首多宽时撑满卡片。
    private var alternateBlockWidth: CGFloat {
        guard let widest = playback.songWidestMainRow, widest > 0 else { return .infinity }
        let strokeInset = playback.textStrokeInset
        return max(widest + strokeInset * 2, cardNaturalWidth)
    }

    /// 那一块放哪:「对齐方式」选了左 / 右就贴那一边,自动和居中放正中。
    private var alternateBlockAlignment: Alignment {
        switch alignmentOverride {
        case .leading: return .leading
        case .trailing: return .trailing
        case .automatic, .center: return .center
        }
    }

    /// 下一句预览摆哪一边——**独立于当前行的 duetSide 算**,不能假定下一句跟当前句是
    /// 同一位演唱者。对唱歌交替演唱时(比如逐句男/女/男/女切换的歌),下一句几乎每次都
    /// 换边;固定继承 duetSide 的话,视觉上会永远像是当前这位接着唱下一句。
    /// 同样套过对齐方式覆盖,理由跟 duetSide 一致。
    private var nextLineDuetSide: LyricDuet.Side {
        if let alternate = alternatePlacement { return alternate.nextSide }
        return alignmentOverride.effectiveAlignmentSide(realSide: playback.nextLineSide)
    }

    /// 控制排(播放控制胶囊 / 锁定态的解锁按钮)算横向落点时用的**原始**声部。
    ///
    /// 平时就是当前行自己的 `line?.side` —— 于是按钮排跟歌词块贴同一条边(若不跟,
    /// 对唱歌里按钮排会钉在整扇窗正中,不在对应歌词上方)。指针压上按钮排的
    /// 那段时间里换成压上去那一刻的快照,理由见 `OverlayControlsSidePin`。
    private var controlsRealSide: LyricDuet.Side? {
        if case .pinned(let side) = controlsSidePin { return side }
        return line?.side
    }

    /// 控制排该贴哪一边 —— 跟卡片 `duetFrameAlignment` 同一条推导,只是输入换成
    /// `controlsRealSide`(可能是冻住的那一份)。
    private var controlsFrameAlignment: Alignment {
        guard controlsFollowLyrics else { return .center }
        return frameAlignment(for: alignmentOverride.effectiveAlignmentSide(realSide: controlsRealSide))
    }

    /// 控制排横向跟不跟歌词块走。背景透明时跟(看得见的只有字,按钮排要落在字的上方);
    /// 背景可见时不跟,固定在窗口正中、两侧不留白。`controlsFrameAlignment` 与
    /// `controlsInsets` 两处都读它,别只改一处。
    private var controlsFollowLyrics: Bool { !playback.backgroundIsVisible }

    /// 这张卡里最宽的那一行**不换行的话要多宽**。
    ///
    /// 直接量文字,不经过布局(见 `OverlayNaturalWidth` 头注:在自定义 `Layout` 里对整棵
    /// 卡片子树发无约束试探,会让主歌词行真的按"不换行"摆出来、冲出卡片被窗口裁掉)。
    /// 四行都要量:留白是加在整块上的,只顾主行的话译文/下一句会替它提前折行。
    private var cardNaturalWidth: CGFloat {
        let fonts = playback.overlayNSFonts
        let strokeInset = playback.textStrokeInset
        var widest: CGFloat = 0
        // 主行跟断句判「放不放得下」同一个量法(`LyricsSegmenter.mainWidth`:逐词相加与整串取大,逐词读音按组量,
        // 组两侧的留白跟排版同一个式子)。
        widest = max(widest, LyricsSegmenter.mainWidth(
            words: line?.words, groups: usesPerWordRomanization ? line?.wordGroups : nil,
            text: line?.plainText ?? "", measure: { OverlayNaturalWidth.width($0, font: fonts.main) },
            wordRomanization: .init(measure: { OverlayNaturalWidth.width($0, font: fonts.romanization) },
                                    sidePadding: OverlayRowLayout.romaSidePadding(strokeInset: strokeInset))))
        // 整行的罗马音也参与取最大;逐词标注时读音已经算进上面的主行宽,这里再按整行量一遍只会更宽、不会更窄。
        widest = max(widest, OverlayNaturalWidth.width(
            romanizationRowText ?? (usesPerWordRomanization ? line?.romanization : nil)
                ?? (line == nil && upcomingWordGroups != nil ? playback.nextLineRomanization : nil),
            font: fonts.romanization))
        widest = max(widest, OverlayNaturalWidth.width(translationRowText, font: fonts.translation, translation: true))
        widest = max(widest, OverlayNaturalWidth.width(alternateNextRomanization, font: fonts.romanization))
        widest = max(widest, OverlayNaturalWidth.width(alternateNextTranslation, font: fonts.translation, translation: true))
        if playback.showNextLinePreview, let next = nextLineText {
            // 下一句预览换人唱时会放大到主字号(见 nextLinePreviewFont),量宽要跟着换;逐词标读音时按组量,量法同主行。
            let font = nextLinePreviewNSFont, readingFont = nextLineReadingNSFont
            let groups = upcomingWordGroups
            widest = max(widest, LyricsSegmenter.mainWidth(
                words: playback.nextLineWords, groups: groups, text: next,
                measure: { OverlayNaturalWidth.width($0, font: font) },
                wordRomanization: .init(measure: { OverlayNaturalWidth.width($0, font: readingFont) },
                                        sidePadding: OverlayRowLayout.romaSidePadding(strokeInset: strokeInset))))
        }
        guard widest > 0 else { return 0 }
        // 每一行四周都留着描边那圈(开着时各 `playback.textStrokeInset`),排版要占这么宽:漏算的话留白正好把这一截
        // 吃掉,贴满一行的句子末尾一个字折到下一行。
        return widest + strokeInset * 2
    }

    /// 两侧留白**这一行实际用上了多少**,0…1。判据与取舍见
    /// `OverlayCardGeometry.elasticInsetScale`。
    private var duetInsetScale: CGFloat {
        OverlayCardGeometry.elasticInsetScale(
            totalInset: duetInsets.leading + duetInsets.trailing,
            availableWidth: playback.cardAvailableWidth,
            naturalContentWidth: cardNaturalWidth)
    }

    /// 控制排两侧该留多少白 —— 卡片内缩 + 卡片水平内边距,算法在 core 里跟卡片共用同一份
    /// (见 `OverlayCardGeometry`)。加总之后按钮排的近侧边缘跟歌词块的近侧边缘严格重合。
    ///
    /// 留白让开时按钮排要跟着让开同样多(`scale`),否则长句把歌词块推到卡片边缘、按钮排
    /// 还钉在没缩放的缩进上,不在歌词上方。
    private var controlsInsets: (leading: CGFloat, trailing: CGFloat) {
        guard controlsFollowLyrics else { return (0, 0) }
        return OverlayCardGeometry.controlsInsets(
            for: alignmentOverride.effectiveDecorationSide(realSide: controlsRealSide),
            unit: playback.duetInsetUnit,
            stageInset: playback.duetStageInset,
            scale: duetInsetScale,
            cardHorizontalPadding: OverlayPlayback.cardHorizontalPadding)
    }

    /// 下一句预览用的字号——只有**下一句换了个人唱**(`nextLineSide` 有值且跟当前行的
    /// side 不一样)才用跟当前行同尺寸的 `mainFont`,不缩小;其它情况(非对唱歌、对唱歌
    /// 还没到第一个声部标记的前奏、以及对唱歌里同一位连唱两句)都照旧用更小的
    /// `previewFont`,跟普通歌排版逐像素不变。「对齐方式」覆盖生效时同样退回小字号——
    /// 这项字号放大专为"提前预告即将到来的位置+字号双重跳变"设计,覆盖生效时位置已经
    /// 锁死不会跳,这个理由不再成立。
    ///
    /// 对唱歌逐句换人唱时,下一句预览从"更小的字号"跳到"当前行的
    /// 正常字号"这个变化,跟位置的变化(见 nextLineInsetsDelta)叠在一起格外抖——普通歌
    /// 因为位置没变,这个字号跳变本来就不明显,不需要放大。
    ///
    /// 判据**不能**只看 `nextLineSide != nil`,必须跟当前行的 side 比较:同一位演唱者连唱两句时
    /// 下一句 side 跟当前行相同、不会真的跳,该跟普通歌一样用小字号预览。只有下一句真的换了人唱、
    /// 即将发生位置+字号的双重跳变时才值得用大字号提前"预告"。
    /// nextLineInsetsDelta 不需要这条判据——两句 side 相同时 duetInsets(next) 跟
    /// duetInsets(current) 天然算出同一份值,delta 本来就是 0。
    private var nextLinePreviewFont: Font {
        // 前奏/间奏「•••」下方没有当前行陪衬——这句其实是接下来的第一句本身,不是伴随
        // 当前行的预告小字,跟下面对唱换人那条理由(提前预告位置跳变)不是一回事,不受
        // duetAlignmentOverride 影响,始终用 mainFont。
        guard line != nil else { return playback.mainFont }
        // 上下交替:两句一样大,开唱时只换颜色。
        if alternatePlacement != nil { return playback.mainFont }
        guard alignmentOverride == .automatic,
              let nextSide = playback.nextLineSide, nextSide != line?.side
        else {
            return playback.previewFont
        }
        return playback.mainFont
    }

    /// `nextLinePreviewFont` 的 AppKit 孪生:量宽、定指示条的高和位置都用它,跟 `nextLinePreviewFont` 逐条一致。
    private var nextLinePreviewNSFont: NSFont {
        nextLinePreviewFont == playback.mainFont ? playback.overlayNSFonts.main : playback.overlayNSFonts.preview
    }

    /// 下一句逐词列里读音的字体:下一句按主句字号显示时就是读音那一份,否则按下一句的比例缩小,
    /// 字和读音同一个比例,开唱那一刻整块放大回主句的样子。
    private var nextLineReadingFont: Font {
        nextLinePreviewFont == playback.mainFont ? playback.romanizationFont : playback.previewRomanizationFont
    }

    /// `nextLineReadingFont` 的 AppKit 孪生。
    private var nextLineReadingNSFont: NSFont {
        nextLinePreviewFont == playback.mainFont
            ? playback.overlayNSFonts.romanization : playback.overlayNSFonts.previewRomanization
    }

    private func horizontalAlignment(for side: LyricDuet.Side) -> HorizontalAlignment {
        switch side {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    private func textAlignment(for side: LyricDuet.Side) -> TextAlignment {
        switch side {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    private func frameAlignment(for side: LyricDuet.Side) -> Alignment {
        switch side {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    private var duetAlignment: HorizontalAlignment { horizontalAlignment(for: duetSide) }

    private var duetTextAlignment: TextAlignment { textAlignment(for: duetSide) }

    /// 给 `.frame(maxWidth:alignment:)` 用的二维对齐。
    ///
    /// 为什么需要它:VStack 的宽度 = 最宽子视图的宽度,而行级(无逐字)歌词那一支是裸
    /// `Text`,宽度就是文字自己的宽度 —— 外层 `.frame(maxWidth: .infinity)` 不写
    /// alignment 时默认居中,于是整块内容被摆回正中,VStack 里的 duetAlignment 根本
    /// 没有发挥余地,leading/trailing/center 三种 side 渲染出来一模一样。
    /// 逐字那一支不写也对得齐,只是因为它恒声明占满被提议的整宽。
    private var duetFrameAlignment: Alignment { frameAlignment(for: duetSide) }

    /// 把这个视图的 frame 报进歌词文字矩形的并集(见 LyricsTextRectPreferenceKey)。
    private func reportingTextRect<V: View>(_ v: V) -> some View {
        v.background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LyricsTextRectPreferenceKey.self,
                    value: proxy.frame(in: .named(overlayCoordSpaceName)))
            })
    }

    /// 撑满整宽的一行(滚动模式的配速图层行)报进歌词文字矩形的并集:sink 的 owner 对得上这一行时按它收紧到文字
    /// 实际范围,对不上按整 frame(同 reportingMainLineRect)。
    private func reportingSinkRect<V: View>(_ v: V, sink: WrapContentRectSink, owner: AnyHashable) -> some View {
        v.background(
            GeometryReader { proxy in
                let f = proxy.frame(in: .named(overlayCoordSpaceName))
                let local = sink.owner == owner ? sink.rect : .zero
                let rect = local == .zero
                    ? f
                    : CGRect(x: f.minX + local.minX, y: f.minY + local.minY,
                             width: local.width, height: local.height)
                return Color.clear.preference(key: LyricsTextRectPreferenceKey.self, value: rect)
            })
    }

    /// 主歌词那一支单独走:逐字行是 WrapLayout,它**撑满整宽**,直接拿 frame 会把左右两片
    /// 空白也算成歌词。用布局阶段写进 sink 的"文字实际矩形"(相对 WrapLayout 原点)去修正;
    /// 别的那几支(行级歌词、间奏的 ♪、「暂无歌词」这些状态文案)是裸 Text、frame 本身就是
    /// 文字范围,按整 frame 走。
    ///
    /// 判"该不该用 sink"要认 **owner**,不能只判 `.zero`:那几支
    /// 压根不经过 WrapLayout,没人写 sink,而一首逐字歌只要排过一行 sink 就再也不是 `.zero`
    /// —— 于是间奏的 ♪ 会顶着上一句歌词的宽高上报,命中区往右糊出一大片。见 WrapContentRectSink。
    private func reportingMainLineRect<V: View>(_ v: V) -> some View {
        v.background(
            GeometryReader { proxy in
                let f = proxy.frame(in: .named(overlayCoordSpaceName))
                let local = wrapContentSink.owner == overlayLineLayoutKey ? wrapContentSink.rect : .zero
                let rect = local == .zero
                    ? f
                    : CGRect(x: f.minX + local.minX, y: f.minY + local.minY,
                             width: local.width, height: local.height)
                return Color.clear.preference(key: LyricsTextRectPreferenceKey.self, value: rect)
            })
    }

    /// 按给定声部算两侧留白:下一句预览要按它自己的声部单独算一份 insets,不能沿用当前行那份
    /// (见调用点 nextLineInsetsDelta 的注释)。
    ///
    /// 只有真的有声部信息才留白:side 为 nil 时(普通歌、对唱歌第一个标记之前的前奏,
    /// 以及「对齐方式」覆盖生效时——见下)两边都是 0。注意调用方**不能**传已经把 nil
    /// 兜底成 .center 的 duetSide/nextLineDuetSide,那样每一首普通歌都会凭空缩进两边——
    /// 必须传经过 `OverlayDuetAlignmentOverride.effectiveDecorationSide` 处理过的值
    /// (自动模式下就是原始的 `currentLine?.side` / `nextLineSide`,非自动模式下强制
    /// 为 nil)。
    /// 映射本身在 core 的 `OverlayCardGeometry`:卡片上方那排控制按钮要贴的是同一条边,
    /// 两处必须一致,见该类型声明处的注释。这里把 `duetInsetUnit` 和 `duetStageInset` 喂进去;
    /// 后者让窗口比默认宽时左右声部的近侧也缩进,把两栏收进卡片正中一条固定宽度的带里
    /// (见 OverlayCardGeometry 顶部「对唱舞台」)。下一句预览的 `nextLineInsetsDelta` 和
    /// 控制排的 `controlsInsets` 都从这里派生,自然一起跟着走。
    private func duetInsets(for side: LyricDuet.Side?) -> (leading: CGFloat, trailing: CGFloat) {
        OverlayCardGeometry.cardInsets(for: side, unit: playback.duetInsetUnit,
                                       stageInset: playback.duetStageInset)
    }

    private var duetInsets: (leading: CGFloat, trailing: CGFloat) {
        duetInsets(for: alignmentOverride.effectiveDecorationSide(realSide: line?.side))
    }

    /// 这一行两侧实际留的白(乘过 `duetInsetScale`)。
    private var duetPadding: (leading: CGFloat, trailing: CGFloat) {
        (duetInsets.leading * duetInsetScale, duetInsets.trailing * duetInsetScale)
    }

    /// 操作回声 / 拖动提示两侧补的留白。换句动画开着时卡片外面那份不加、改由舞台每一格各自带上,这两行不在舞台里,
    /// 自己补;关着时卡片外面已经加了,这里是 0。
    private var hintDuetPadding: (leading: CGFloat, trailing: CGFloat) {
        animatesLineChange ? duetPadding : (0, 0)
    }

    /// 下一句预览要额外补偿的内边距——让它按**自己真正会用到的**位置摆,不是"当前行
    /// 缩进之后、在剩下的空间里尽量靠边"。
    ///
    /// `lyricsCard` 整块的 `.padding(duetInsets...)` 是按**当前行**的声部算的,下一句预览虽然自己有
    /// `.frame(alignment: frameAlignment(for: nextLineDuetSide))` 决定往哪边靠,但它是
    /// 嵌在这个已经按当前行缩进过的卡片**内部**——当下一句换了个人唱(声部跟当前行不
    /// 一样)时,预览只是"在当前行的缩进基础上尽量靠左/右",不是它真正激活时(那时缩进
    /// 会按它自己的声部重新算)会落在的位置,切换瞬间就会跳一下。
    ///
    /// 所以算出"下一句真正应该有的 insets"与"当前行已经加在外层卡片上的 insets"之差,
    /// 叠加在预览这一行自己身上——外层贡献 `duetInsets(currentSide)`,这里再补
    /// `nextInsets − currentInsets`,两者相加就等于预览独立按 `nextInsets` 摆放,跟它变成
    /// 当前行时会用到的 insets 完全一致,切换时不跳。
    private var nextLineInsetsDelta: (leading: CGFloat, trailing: CGFloat) {
        let override = alignmentOverride
        let current = duetInsets(for: override.effectiveDecorationSide(realSide: line?.side))
        let next = duetInsets(for: override.effectiveDecorationSide(realSide: playback.nextLineSide))
        // 外层卡片加的是**乘过** `duetInsetScale` 的当前行留白(见 lyricsCard 那两行 padding),差值也得按同一个
        // 系数算:只减没乘系数的当前行留白,长句把系数压到 1 以下时预览会整体偏出 (1 − 系数) × 当前行留白,
        // 被窗口裁掉一截、换句时再跳一下。
        let scale = duetInsetScale
        return ((next.leading - current.leading) * scale, (next.trailing - current.trailing) * scale)
    }

    /// 图层版的主歌词行。宽度吃满卡片(滚动窗就是它),高度用跟 SwiftUI 那条同一个公式。
    private func layerScrollingKaraokeRow(words: [SyncedLyricWord]) -> some View {
        OverlayScrollingLyricRow(
            spec: .init(
                lineKey: line?.plainText ?? "",
                words: words,
                // 开了逐词罗马音才按词组排(一组一列,读音在字的上方或下方,见 OverlayRowLayout);否则只画一行字。
                // layerWrappedKaraokeRows 是同一条判据。
                groups: usesPerWordRomanization ? line?.wordGroups : nil,
                romaGap: perWordReadingGap,
                readingPosition: playback.readingPosition,
                font: playback.overlayNSFonts.main,
                romaFont: playback.overlayNSFonts.romanization,
                baseColor: karaokeUnsungInk,
                fillColor: karaokeFillInk,
                // 罗马音那一行的两色跟 SwiftUI 那边的 romaPalette 逐字一致:已唱是前景色打
                // 0.75 折,未唱跟主行同一个未唱色(**不**跟着打折 —— 那条折扣只对"同一色调暗"
                // 那套派生关系才有意义)。
                romaBaseColor: karaokeUnsungInk,
                romaFillColor: karaokeFillInk.withAlphaComponent(karaokeFillInk.alphaComponent * 0.75),
                stroke: playback.layerStroke,
                alignment: duetSide,
                // 跟 SwiftUI 那条逐字染色的 TimelineView 同一条 paused 判据。
                paused: !playback.lyricsClockRunning || playback.currentLineFillSettled || !surfaceVisible,
                timingEpoch: playback.timingEpoch,
                rate: playback.playbackRate,
                rainbow: playback.rainbow,
                rainbowPaused: !rainbowFlowing),
            nowMs: Self.lyricsNowMs,
            contentRectSink: wrapContentSink,
            sinkOwner: overlayLineLayoutKey)
        .frame(maxWidth: .infinity)
        .frame(height: mainScrollRowHeight)
    }

    /// 换行模式的主歌词行:按可用宽度折成几行、每行一条图层行(`WrappedKaraokeRows`)。颜色、罗马音配色、
    /// 描边、停表判据跟 `layerScrollingKaraokeRow` 逐项一致;对齐按声部(`duetRowAlignment`,同
    /// `WrapLayout` 的 rowAlignment);文字矩形同样写进 `wrapContentSink`(owner = `overlayLineLayoutKey`),
    /// 鼠标命中走同一条路。
    private func layerWrappedKaraokeRows(words: [SyncedLyricWord]) -> some View {
        WrappedKaraokeRows(
            spec: wrappedKaraokeSpec(lineKey: line?.plainText ?? "", words: words,
                                     groups: usesPerWordRomanization ? line?.wordGroups : nil,
                                     rowAlignment: duetRowAlignment),
            nowMs: Self.lyricsNowMs,
            contentRectSink: wrapContentSink,
            sinkOwner: overlayLineLayoutKey)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: line?.plainText ?? ""))
        .background { nextMainPrewarm }
    }

    private func wrappedKaraokeSpec(lineKey: String, words: [SyncedLyricWord], groups: [SyncedLyricWordGroup]?,
                                    rowAlignment: WrapLayout.RowAlignment) -> WrappedKaraokeRows.Spec {
        .init(
            lineKey: lineKey,
            words: words,
            groups: groups,
            romaGap: perWordReadingGap,
            readingPosition: playback.readingPosition,
            font: playback.overlayNSFonts.main,
            romaFont: playback.overlayNSFonts.romanization,
            baseColor: karaokeUnsungInk,
            fillColor: karaokeFillInk,
            romaBaseColor: karaokeUnsungInk,
            romaFillColor: karaokeFillInk.withAlphaComponent(karaokeFillInk.alphaComponent * 0.75),
            stroke: playback.layerStroke,
            rowAlignment: rowAlignment,
            paused: !playback.lyricsClockRunning || playback.currentLineFillSettled || !surfaceVisible,
            timingEpoch: playback.timingEpoch,
            rate: playback.playbackRate,
            rainbow: playback.rainbow,
            rainbowPaused: !rainbowFlowing)
    }

    /// 换句动画开着时,按主句的样式、同样的宽度把下一句在后台先画好(看不见、不占位、不上报),图进
    /// `WrappedKaraokeRowsView` 的出图缓存。换句那一刻新主句换了一个托管视图、里面一行图都还没有,命中缓存就
    /// 直接装上,不在主线程当场画(04 章决策 72)。下一句跟这一句声部不同、留白不同时宽度对不上,照旧当场画。
    @ViewBuilder private var nextMainPrewarm: some View {
        if animatesLineChange, let words = playback.nextLineWords, !words.isEmpty, let key = playback.nextLineText {
            WrappedKaraokeRows(
                spec: wrappedKaraokeSpec(lineKey: key, words: words,
                                         groups: usesPerWordRomanization ? playback.nextLineWordGroups : nil,
                                         rowAlignment: nextLineRowAlignment),
                nowMs: Self.lyricsNowMs,
                prewarmOnly: true)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// 图层行读的播放位置:跟逐字染色那条 TimelineView 逐字节一份 —— 锚点外推 ?? 暂停冻结位置,
    /// 再叠歌词时间轴偏移(`PlaybackCoordinator.lyricsTimelineMs`,触控栏读的也是它)。
    private static func lyricsNowMs() -> Int {
        PlaybackCoordinator.shared.lyricsTimelineMs()
    }

    /// 这一帧各行怎么排(显示什么、动不动、怎么动)。判据全在 Core 的 `OverlayRowPlan`,这里只喂输入;
    /// 下面各行的分支照着它的 `Motion` 走,别在视图里另写条件。
    private var rowPlan: OverlayRowPlan.Plan {
        OverlayRowPlan.resolve(.init(
            overflow: playback.lineOverflow,
            hasLine: line != nil,
            lineHasWords: line?.words != nil,
            lineHasWordGroups: line?.wordGroups?.isEmpty == false,
            lineRomanization: line?.romanization,
            lineTranslation: line?.translation,
            isPreviewLine: showingPreviewLine,
            hasTimingWindow: playback.currentLineWindow != nil,
            showRomanization: playback.showRomanization,
            showTranslation: playback.showTranslation,
            showNextLinePreview: playback.showNextLinePreview,
            nextText: nextLineText,
            nextRomanization: playback.nextLineRomanization,
            nextTranslation: playback.nextLineTranslation,
            // 示例行在场时下一句是示例那句,真实歌曲的分组配不上它。
            nextHasWordGroups: !showingPreviewLine && playback.nextLineWordGroups?.isEmpty == false,
            readingPosition: playback.readingPosition))
    }

    /// `.paced` 那几行的显示窗口。只在 `rowPlan` 判成 `.paced` 时取用(那时它必不为 nil)。
    private var pacedWindow: OverlayScrollingLyricRow.PacedWindow? { playback.currentLineWindow }

    /// 不滚的那一行。`lineLimit(1)` 不配 `fixedSize`:要让容器把宽度压下来,才会出「…」。
    ///
    /// 放不下、要截断时先撑满整行再描边:描边剪影那份副本按描边画布的宽度重排,而截断后的
    /// Text 实际宽度比拿到的提议窄一点,副本在这个宽度上截断的位置不同,轮廓对不上字、在字旁边
    /// 留下一块块描边色。撑满之后正文和副本拿到同一个宽度。放得下时照旧按自然宽度,对齐交给外层。
    private func stillUpcomingText(_ text: String, font: Font, color: Color, translation: Bool = false) -> some View {
        let base = Text(LyricTextDirection.directed(text))
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .lyricTypesetting(text, translation: translation)
        return ViewThatFits(in: .horizontal) {
            lyricStroke(base, translation: translation)
            lyricStroke(base.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading), translation: translation)
        }
    }

    /// SwiftUI 画歌词的那几条路(整行主行、读音、译文、下一句)套描边;选了彩虹时字当蒙版、颜色换成流动彩虹
    /// (`LyricStrokeRainbow`)。状态文案、提示不走这里,彩虹时照旧白字。
    private func lyricStroke<V: View>(_ text: V, translation: Bool = false) -> some View {
        text.modifier(LyricStrokeRainbow(rainbow: playback.usesRainbow(translation: translation), flowing: rainbowFlowing,
                                         strokeEnabled: playback.textStrokeEnabled, strokeWidth: playback.textStrokeWidth,
                                         strokeColor: playback.textStrokeColor))
    }

    /// 彩虹流不流:时钟在走、悬浮窗看得见时流。不跟逐字填色那条「唱完一句就停表」走,两句之间照样流。
    private var rainbowFlowing: Bool { playback.lyricsClockRunning && surfaceVisible }

    /// 逐字图层行的已唱 / 未唱色:彩虹时字只当蒙版,白色和白色打 `RainbowLyrics.unsungOpacity` 的折(主题自己的未唱色
    /// 可能不透明,不能拿来当深浅);否则就是两个显示色。
    private var karaokeFillInk: NSColor { playback.rainbow ? .white : NSColor(playback.displayForegroundColor) }
    private var karaokeUnsungInk: NSColor {
        playback.rainbow ? NSColor.white.withAlphaComponent(CGFloat(RainbowLyrics.unsungOpacity))
            : NSColor(playback.displayKaraokeUnsungColor)
    }

    /// 按显示时长配速的图层行。不填色(整行一个颜色),描边、对齐、停走跟跟唱那条同一套。
    private func pacedLayerRow(
        key: String, text: String, font: NSFont, color: Color,
        alignment: LyricDuet.Side, height: CGFloat, window: OverlayScrollingLyricRow.PacedWindow,
        translation: Bool = false, sink: WrapContentRectSink? = nil, sinkOwner: AnyHashable? = nil
    ) -> some View {
        let ns = NSColor(color)
        return OverlayScrollingLyricRow(
            spec: .init(
                lineKey: key,
                words: [SyncedLyricWord(text: text, startMs: 0, durationMs: 0)],
                groups: nil,
                font: font,
                romaFont: playback.overlayNSFonts.romanization,
                baseColor: ns, fillColor: ns, romaBaseColor: ns, romaFillColor: ns,
                stroke: playback.layerStroke,
                alignment: alignment,
                paused: !playback.lyricsClockRunning || !surfaceVisible,
                pacedWindow: window,
                timingEpoch: playback.timingEpoch,
                rate: playback.playbackRate,
                translation: translation,
                rainbow: playback.usesRainbow(translation: translation)),
            nowMs: Self.lyricsNowMs,
            contentRectSink: sink,
            sinkOwner: sinkOwner)
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    /// 主行在滚动模式下占多高。开了**逐词罗马音**时这一行是「字 + 它的读音」上下两行
    /// (图层行按 `OverlayRowLayout.layOut` 排),高度要把读音那一行和读音间距一起算进去,否则读音会被裁掉。
    private var mainScrollRowHeight: CGFloat {
        let main = playback.scrollTextHeight(playback.overlayNSFonts.main)
        let roma = usesPerWordRomanization ? playback.scrollTextHeight(playback.overlayNSFonts.romanization) : nil
        // 描边包的是字 + 读音那一整块,预留只加一份。
        return OverlayRowLayout.blockHeight(main: main, roma: roma, romaGap: perWordReadingGap)
            + playback.scrollStrokePadding
    }

    /// 滚动模式下**没溢出**的短句靠哪边 —— 跟换行模式下 VStack 的对齐同一个来源,
    /// 两种模式切来切去短句不该跳位置。溢出的句子一律从左起滚(见 `MarqueeText.restingAlignment`)。
    private var marqueeRestingAlignment: Alignment {
        Alignment(horizontal: duetAlignment, vertical: .center)
    }

    private var duetRowAlignment: WrapLayout.RowAlignment {
        switch duetSide {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    private var lyricsCard: some View {
        // 对唱行的两侧留白 —— 让左右真的读成两栏,而不是只靠字的落点(见 LyricDuetLayout)。
        // 没有对唱信息的行(普通歌的每一行)insets 恒为 0,排版逐像素不变。
        //
        // 留白乘 `duetInsetScale`:它只占"这一行本来就用不到"的那部分宽度,一行装不下就整份
        // 让开,别让留白逼出提前折行(见 OverlayCardGeometry.elasticInsetScale)。
        //
        // 换句动画开着时这份留白不加在卡片外面,由舞台每一格各自带上(`lineChangeRows`):加在外面的话换人唱时舞台跟着横移,
        // 正在淡出的旧句被带着横跳(见 04 章决策 59)。
        lyricsCardContent
            .padding(.leading, animatesLineChange ? 0 : duetPadding.leading)
            .padding(.trailing, animatesLineChange ? 0 : duetPadding.trailing)
            .padding(.horizontal, OverlayPlayback.cardHorizontalPadding)
            .padding(.top, OverlayMetrics.cardTopPadding)
            .padding(.bottom, cardBottomPadding)
            .frame(maxWidth: .infinity, alignment: duetFrameAlignment)
            .background(overlayBackground)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: OverlayCardRectPreferenceKey.self,
                                           value: proxy.frame(in: .named(overlayCoordSpaceName)))
                }
            }
            // 整张卡片的范围,同 `reportsContentRow`;写在这里不经那个泛型扩展(套在 body 这条链上会让不透明返回类型自指)。
            .background {
                if let space = contentRowRectsSpace {
                    GeometryReader { proxy in
                        Color.clear.preference(key: ContentRowRectsPreferenceKey.self,
                                               value: [.card: proxy.frame(in: .named(space))])
                    }
                }
            }
            // 长按拖动"武装"后的视觉提示——一圈高亮描边,松手/取消立刻淡出。
            .overlay {
                OverlayGuideFrame(cornerRadius: overlayBackgroundCornerRadius, dashed: false)
                    .opacity(overlayController.isDragArmed ? 1 : 0)
            }
            // 「调整宽度」模式:左右两边各一个把手,告诉人从这里拖(卡片撑满整宽,它的左右边就是窗口的左右边);背景透明时
            // 再用虚线框出边界,背景看得见时卡片自己就是边界,不画虚线。
            .overlay {
                if overlayController.isAdjustingWidth {
                    if !playback.backgroundIsVisible {
                        OverlayGuideFrame(cornerRadius: overlayBackgroundCornerRadius, dashed: true)
                    }
                    OverlayWidthHandles()
                }
            }
            // 预设模式下想拖被拒:整张卡左右抖三下(照 macOS 密码框输错那一下的语义),
            // 配合槽位里那条「已固定」胶囊。tick 每次 +1,GeometryEffect 里 sin 走整数个周期、
            // 静止位精确归零。「减弱动态效果」开着时不抖(胶囊照样给)。纯位移、不改布局,
            // 热区/高度上报不受影响。
            .modifier(OverlayRejectShake(
                travel: reduceMotion ? 0 : CGFloat(overlayController.placementLockShakeTick)))
            .animation(reduceMotion ? nil : .linear(duration: 0.45),
                       value: overlayController.placementLockShakeTick)
            // 对唱歌词按演唱者分左右。不带标记的歌 duetSide 恒为 .center;「对齐方式」覆盖
            // 生效时 duetSide 固定成用户选的方向,不带标记的普通歌也跟着一起改对齐。
            .multilineTextAlignment(duetTextAlignment)
    }

    /// 罗马音那一行的文字,没有就是 nil(这一行整个不出现)。
    ///
    /// 抽成计算属性而不是写在 body 的 `if let` 里:`overlayCardLayoutKey` 要拿同一份判据
    /// 当内容身份,两处各写一遍迟早会漂 —— 漂了的表现是换了行还用上一行的留白试探结果。
    ///
    /// 有逐词标注(`usesPerWordRomanization`)时读音已经标在每个词旁边(上方或下方按「注音位置」),这一整行不再重复。
    /// `line` 为 nil(前奏/间奏「•••」下方没有当前行陪衬)时退到 `nextLineRomanization`——
    /// 那句其实就是接下来的第一句本身,该按正常行的规格展示。
    /// 上下交替时只是当前句自己的:「•••」那一格不带,下一句的在它自己那一格(`alternateNextRomanization`)。
    private var romanizationRowText: String? {
        alternatePlacement == nil || line != nil ? rowPlan.romanization?.text : nil
    }

    /// 整行读音那一行排在它那一句上面(「注音位置」选上方,`OverlayRowPlan.Plan.romanizationAbove`):读音、原文、译文。
    private var romanizationRowAbove: Bool { romanizationRowText != nil && rowPlan.romanizationAbove }

    /// 整行读音那一行排在它那一句下面,译文或下一句直接接在这条读音带下面。
    private var romanizationRowBelow: Bool { romanizationRowText != nil && !rowPlan.romanizationAbove }

    /// 上下交替两格的读音行(真行或占位行)排在各自那一句上面。两格同一个顺序,行结构一样、换句时另一格不挪。
    private var alternateReadingRowsAbove: Bool { playback.readingPosition == .above }

    /// 译文那一行的文字,没有就是 nil。`line` 为 nil 时的退路、上下交替时只给当前句,同 `romanizationRowText`。
    private var translationRowText: String? {
        alternatePlacement == nil || line != nil ? rowPlan.translation?.text : nil
    }

    /// 上下交替时下一句的整行读音,跟「注音位置」画在下一句下面或上面;下一句逐词标了读音就不要这一行(04 章决策 98)。
    private var alternateNextRomanization: String? {
        guard alternatePlacement != nil, playback.showRomanization, nextLineText != nil,
              !rowPlan.nextPerWordRomanization else { return nil }
        return showingPreviewLine ? previewLine?.nextLineRomanization : playback.nextLineRomanization
    }

    /// 上下交替时下一句的译文,画在下一句下面(04 章决策 98)。
    private var alternateNextTranslation: String? {
        guard alternatePlacement != nil, playback.showTranslation, nextLineText != nil else { return nil }
        return showingPreviewLine ? previewLine?.nextLineTranslation : playback.nextLineTranslation
    }

    /// 上下交替时两格都留出读音 / 译文那一行:这两句里有一句带,没带的那一格空着占一行的高,
    /// 唱着的那一句不被另一格挤得上下挪。
    private var alternateReservesRomanization: Bool {
        alternatePlacement != nil && (romanizationRowText != nil || alternateNextRomanization != nil)
    }
    private var alternateReservesTranslation: Bool {
        alternatePlacement != nil && (translationRowText != nil || alternateNextTranslation != nil)
    }

    /// 上下交替时当前句那一格:当前句、它的读音和译文,顺序同不交替时(读音行跟「注音位置」排在当前句上面或下面)。
    /// 前奏 / 间奏时是「•••」,撑到一行歌词的高:换成歌词时另一行不跟着上下挪。
    private var alternateMainSlot: some View {
        VStack(alignment: duetAlignment, spacing: 0) {
            if alternateReadingRowsAbove { alternateMainReadingRow }
            ZStack(alignment: Alignment(horizontal: duetAlignment, vertical: .center)) {
                if line == nil { alternateRowPlaceholder(text: alternateMainRowIsText(words: playback.nextLineWords)) }
                reportingMainLineRect(mainLine)
            }
            .reportsContentRow(.main, in: contentRowRectsSpace)
            .padding(.top, alternateReadingRowsAbove && alternateReservesRomanization ? CGFloat(rowSpacing.romanization) : 0)
            if !alternateReadingRowsAbove {
                alternateMainReadingRow.padding(.top, CGFloat(rowSpacing.romanization))
            }
            if translationRowText != nil {
                translationRow.reportsContentRow(.translation, in: contentRowRectsSpace)
                    .padding(.top, CGFloat(alternateSpacing.currentTranslation))
            } else if alternateReservesTranslation {
                alternateSecondaryPlaceholder(translation: true)
                    .padding(.top, CGFloat(alternateSpacing.currentTranslation))
            }
        }
    }

    /// 上下交替时当前句那一格的读音行:当前句的整行读音,没有时替另一格占一行的位。
    @ViewBuilder private var alternateMainReadingRow: some View {
        if romanizationRowText != nil {
            romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)
        } else if alternateReservesRomanization {
            alternateSecondaryPlaceholder(translation: false)
        }
    }

    /// 上下交替时下一句那一格:下一句、它的读音和译文。最后一句没有下一句时空着、占一行歌词的高,当前句不挪、窗口不变矮。
    @ViewBuilder private var alternateNextSlot: some View {
        VStack(alignment: horizontalAlignment(for: nextLineDuetSide), spacing: 0) {
            if alternateReadingRowsAbove { alternateNextReadingRow }
            Group {
                if nextLineText != nil {
                    nextLinePreviewRow.reportsContentRow(.nextLine, in: contentRowRectsSpace)
                } else {
                    alternateRowPlaceholder(text: alternateMainRowIsText(words: line?.words)).frame(maxWidth: .infinity)
                }
            }
            .padding(.top, alternateReadingRowsAbove && alternateReservesRomanization ? CGFloat(rowSpacing.romanization) : 0)
            if !alternateReadingRowsAbove {
                alternateNextReadingRow.padding(.top, CGFloat(rowSpacing.romanization))
            }
            if let tr = alternateNextTranslation {
                alternateNextSecondaryRow(tr, translation: true)
                    .padding(.top, CGFloat(alternateSpacing.nextTranslation))
            } else if alternateReservesTranslation {
                alternateSecondaryPlaceholder(translation: true)
                    .padding(.top, CGFloat(alternateSpacing.nextTranslation))
            }
        }
    }

    /// 上下交替时下一句那一格的读音行:下一句的整行读音,没有时替另一格占一行的位。
    @ViewBuilder private var alternateNextReadingRow: some View {
        if let roma = alternateNextRomanization {
            alternateNextSecondaryRow(roma, translation: false)
        } else if alternateReservesRomanization {
            alternateSecondaryPlaceholder(translation: false)
        }
    }

    /// 上下交替时下一句的整行读音 / 译文,字号和颜色同当前句那两行。滚动模式用开唱后那一行同一种图层行(静止):
    /// 开唱时换成配速图层行,字不挪(同下一句那一行,见 04 章决策 97);换行模式跟当前句那两行同一种折行的字。
    @ViewBuilder private func alternateNextSecondaryRow(_ text: String, translation: Bool) -> some View {
        let color = translation ? playback.displayTranslationColor : playback.displayForegroundColor.opacity(0.6)
        if playback.lineOverflow == .scroll {
            let ns = NSColor(color)
            OverlayScrollingLyricRow(
                spec: .init(
                    lineKey: text,
                    words: [SyncedLyricWord(text: text, startMs: 0, durationMs: 0)],
                    groups: nil,
                    font: translation ? playback.overlayNSFonts.translation : playback.overlayNSFonts.romanization,
                    romaFont: playback.overlayNSFonts.romanization,
                    baseColor: ns, fillColor: ns, romaBaseColor: ns, romaFillColor: ns,
                    stroke: playback.layerStroke,
                    alignment: nextLineDuetSide,
                    paused: true,
                    translation: translation,
                    still: true,
                    rainbow: playback.usesRainbow(translation: translation)),
                nowMs: Self.lyricsNowMs)
            .frame(maxWidth: .infinity)
            .frame(height: alternateSecondaryRowHeight(translation: translation))
        } else {
            lyricStroke(Text(LyricTextDirection.directed(text))
                .font(translation ? playback.translationFont : playback.romanizationFont)
                .foregroundStyle(color)
                .lyricTypesetting(text, translation: translation)
                .overlayLineFit(playback.lineOverflow), translation: translation)
                .frame(maxWidth: .infinity, alignment: frameAlignment(for: nextLineDuetSide))
                .multilineTextAlignment(textAlignment(for: nextLineDuetSide))
        }
    }

    /// 上下交替时空着的格子占的高,跟那里平时画的东西一样高,换句时另一格不上下挪(04 章决策 100):画的是图层行的(滚动模式、
    /// 带逐字的主行)按图层行的行高式子;换行模式下画 SwiftUI 的字的(读音 / 译文、没有逐字的主行)用同字体、同描边的隐藏字,
    /// SwiftUI 一行字比图层行的式子矮 2～3pt。隐藏字只有一个字宽:下一格整行空着、读音 / 译文行空着时,调用处要再横向撑满,
    /// 不然两格的块宽缩回唱着那句自己的宽、被摆到正中(主格「•••」那一处不撑,它报的是主行的点按区域)。
    @ViewBuilder private func alternatePlaceholder(font: Font, nsFont: NSFont, text: Bool) -> some View {
        if text {
            lyricStroke(Text(verbatim: "X").font(font)).hidden()
        } else {
            Color.clear.frame(height: playback.scrollRowHeight(nsFont))
        }
    }

    /// 上下交替时一行整行读音 / 译文图层行的高。
    private func alternateSecondaryRowHeight(translation: Bool) -> CGFloat {
        playback.scrollRowHeight(translation ? playback.overlayNSFonts.translation : playback.overlayNSFonts.romanization)
    }

    /// 主行 / 下一句那一格画成 SwiftUI 的字:换行模式、这一句没有逐字(带逐字的走图层行)。
    private func alternateMainRowIsText(words: [SyncedLyricWord]?) -> Bool {
        playback.lineOverflow != .scroll && (words?.isEmpty ?? true)
    }

    /// 上下交替时一行歌词(主字号、单行)空着时的占位。
    private func alternateRowPlaceholder(text: Bool) -> some View {
        alternatePlaceholder(font: playback.mainFont, nsFont: playback.overlayNSFonts.main, text: text)
    }

    /// 上下交替时一行整行读音 / 译文空着时的占位,横向撑满(见 `alternatePlaceholder`)。
    private func alternateSecondaryPlaceholder(translation: Bool) -> some View {
        alternatePlaceholder(font: translation ? playback.translationFont : playback.romanizationFont,
                             nsFont: translation ? playback.overlayNSFonts.translation : playback.overlayNSFonts.romanization,
                             text: playback.lineOverflow != .scroll)
            .frame(maxWidth: .infinity)
    }

    /// 卡片内容:歌词各行在上,操作回声 / 拖动提示在下。
    ///
    /// 文字不透明度只套在歌词各行那一块上、背景之外:先合成一层再淡,描边剪影不从半透明的字底下透出来。
    /// 回声和拖动提示排在被淡的那一块外面,不透明度调低时照样看得清(04 章决策 99)。
    private var lyricsCardContent: some View {
        VStack(alignment: duetAlignment, spacing: 0) {
            lyricsRows
                .compositingGroup()
                .opacity(playback.textOpacity)
            hintRow
        }
        // 对唱歌词按演唱者分左右。不带标记的歌 duetSide 恒为 .center;「对齐方式」覆盖
        // 生效时 duetSide 固定成用户选的方向,不带标记的普通歌也跟着一起改对齐。
        .multilineTextAlignment(duetTextAlignment)
    }

    private var lyricsRows: some View {
        // 行与行之间的间距由各行自己的 `.padding(.top:)` 给(读音 / 译文 / 下一句各一项,见 OverlayRowSpacing),
        // VStack 自己不加,不然两份叠在一起。
        VStack(alignment: duetAlignment, spacing: 0) {
            if animatesLineChange {
                lineChangeRows
            } else if let alternate = alternatePlacement {
                // 上下交替:当前句和下一句按当前句的奇偶轮流占上下两行,中间隔「下一句间距」。两行收在
                // `alternateBlockWidth` 宽的一块里、上一行贴块左、下一行贴块右,块放在卡片正中(见 04 章决策 91)。
                VStack(alignment: duetAlignment, spacing: 0) {
                    if alternate.currentOnTop {
                        alternateMainSlot
                        alternateNextSlot.padding(.top, CGFloat(alternateSpacing.gapBelowCurrent))
                    } else {
                        alternateNextSlot
                        alternateMainSlot.padding(.top, CGFloat(alternateSpacing.gapBelowNext))
                    }
                }
                .frame(maxWidth: alternateBlockWidth)
                .frame(maxWidth: .infinity, alignment: alternateBlockAlignment)
            } else {
                // 一句的几行:原文 → 整行读音 → 译文,「注音位置」选上方时整行读音排在原文上面(读音 → 原文 → 译文),
                // 跟歌词窗口同一个顺序;逐词读音已经标在每个词旁边时没有整行读音这一行。下一句预览排在最后。
                // 前奏 / 间奏(line 为 nil)时读音、译文是「•••」下方接下来那句的,那句由下一句那一行画、俨然是这段时间的正文,
                // 读音、译文跟着它排(在它后面,或读音在它上面),不然读到的是译文在前、原文在后。
                if romanizationRowAbove && line != nil {
                    romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)
                }
                reportingMainLineRect(mainLine)
                    .reportsContentRow(.main, in: contentRowRectsSpace)
                    .padding(.top, romanizationRowAbove && line != nil ? CGFloat(rowSpacing.romanization) : 0)
                if line == nil {
                    upcomingPlainRows
                } else {
                    singingPlainRows
                }
            }
        }
    }

    /// 普通排法前奏 / 间奏时「•••」下面那几行:接下来那句和它的读音、译文(读音跟「注音位置」排在那句上面或下面)。
    /// 包成 `AnyView`:按读音位置分支后直接写进 `lyricsRows`(或作 `some View` 属性)时 Swift 6.4 推不出 `body` 的不透明类型。
    private var upcomingPlainRows: AnyView {
        AnyView(VStack(alignment: duetAlignment, spacing: 0) {
        if romanizationRowAbove {
            upcomingLineAnnotation(romanizationRow).reportsContentRow(.romanization, in: contentRowRectsSpace)
                .padding(.top, upcomingRomanizationSpacing)
        }
        nextLinePreviewRow.reportsContentRow(.nextLine, in: contentRowRectsSpace)
            .padding(.top, romanizationRowAbove ? CGFloat(rowSpacing.romanization) : nextLineSpacing)
        if !romanizationRowAbove {
            upcomingLineAnnotation(romanizationRow).reportsContentRow(.romanization, in: contentRowRectsSpace)
                .padding(.top, upcomingRomanizationSpacing)
        }
        upcomingLineAnnotation(translationRow).reportsContentRow(.translation, in: contentRowRectsSpace)
            .padding(.top, upcomingTranslationSpacing)
        })
    }

    /// 普通排法唱着时原文下面那几行:排在下方的整行读音、译文、下一句预览。理由同 `upcomingPlainRows`。
    private var singingPlainRows: AnyView {
        AnyView(VStack(alignment: duetAlignment, spacing: 0) {
        if !romanizationRowAbove {
            romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)
                .padding(.top, CGFloat(rowSpacing.romanization))
        }
        translationRow.reportsContentRow(.translation, in: contentRowRectsSpace)
            .padding(.top, translationSpacing(afterReadings: translationFollowsLineReadings,
                                              afterRomanizationRow: romanizationRowBelow))
        nextLinePreviewRow.reportsContentRow(.nextLine, in: contentRowRectsSpace)
            .padding(.top, nextLineSpacing)
        })
    }

    @ViewBuilder
    private var hintRow: some View {
        // 第一次解锁「锁定位置」时短暂弹一次的手势提示,4 秒后自动消失,只弹一次
        // (见 LyricsOverlayWindowController.hasShownDragHintKey 处的注释)。排在歌词下面,
        // 只在有内容时出现,不额外占用固定空间。
        // 同一个位置还兼做全局快捷键的操作回声(见 transientHint):只开桌面悬浮歌词的用户按
        // 「歌词提前/延后」也要看得到累计值。
        if let hint = overlayController.transientHint {
            Text(hint)
                .font(.caption)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.8))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
                .padding(.top, 4)
                .padding(.leading, hintDuetPadding.leading)
                .padding(.trailing, hintDuetPadding.trailing)
                .transition(.opacity)
        } else if overlayController.showDragHint {
            Text(AppSettings.shared.overlayDragNeedsLongPress
                    ? L10n.t("长按即可拖动位置")
                    : L10n.t("按住歌词即可拖动位置"))
                .font(.caption)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.8))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
                .padding(.top, 4)
                .padding(.leading, hintDuetPadding.leading)
                .padding(.trailing, hintDuetPadding.trailing)
                .transition(.opacity)
        }
    }

    /// 换句动画开着时卡片里的两格(样子见 04 章决策 52,做法见 04 章决策 54)。读音、译文跟着自己那一句走:第一格是这一句
    /// (主句,下面一块读音 → 译文;前奏 / 间奏时是「•••」),第二格是下一句(前奏 / 间奏时是接下来那句,连同它的读音、译文)。
    /// 两格各在舞台的一个托管视图里,换句的位移、放大、淡入淡出由舞台交给 Core Animation;两格之间的距离也由舞台给,
    /// 格子的顶边就是字的顶边。对唱留白由每一格自己带(`duetPadding`,下一句那一行再按自己的声部补差),舞台本身撑满
    /// 卡片、换人唱时不横移;`insets` 报给舞台的是格子里字那一块的实际缩进,新主句按它从预览那里起步。
    private var lineChangeRows: some View {
        let pad = duetPadding
        let nextDelta = nextLineInsetsDelta
        return OverlayLineChangeStage(
            main: .init(id: mainSlotID, alignment: duetFrameAlignment.horizontal, insets: pad,
                        content: AnyView(lineChangeSlot(mainSlotID, alignment: duetFrameAlignment, insets: pad) {
                            reportingMainLineRect(mainLine)
                                .reportsContentRow(.main, in: contentRowRectsSpace)
                        }),
                        head: line == nil || !romanizationRowAbove ? nil
                            : AnyView(lineChangeSlot(mainSlotID + "#head", alignment: duetFrameAlignment, insets: pad) {
                                romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)
                                    .padding(.bottom, CGFloat(rowSpacing.romanization))
                            }),
                        tail: line == nil ? nil : AnyView(lineChangeSlot(mainSlotID + "#tail", alignment: duetFrameAlignment,
                                                                         insets: pad) {
                            VStack(alignment: duetAlignment, spacing: 0) {
                                if !romanizationRowAbove {
                                    romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)
                                        .padding(.top, CGFloat(rowSpacing.romanization))
                                }
                                translationRow.reportsContentRow(.translation, in: contentRowRectsSpace)
                                    .padding(.top, translationSpacing(afterReadings: translationFollowsLineReadings,
                                                                      afterRomanizationRow: romanizationRowBelow))
                            }
                        })),
            next: .init(id: nextSlotID, alignment: frameAlignment(for: nextLineDuetSide).horizontal,
                        insets: (pad.leading + nextDelta.leading, pad.trailing + nextDelta.trailing),
                        content: AnyView(lineChangeSlot(nextSlotID, alignment: frameAlignment(for: nextLineDuetSide),
                                                        insets: pad) {
                            VStack(alignment: duetAlignment, spacing: 0) {
                                // 读音排在上方时它是这一格最顶上那一行,顶上的距离由两格之间的间距给。
                                if line == nil && romanizationRowAbove {
                                    upcomingLineAnnotation(romanizationRow)
                                        .reportsContentRow(.romanization, in: contentRowRectsSpace)
                                }
                                nextLinePreviewRow.reportsContentRow(.nextLine, in: contentRowRectsSpace)
                                    .padding(.top, line == nil && romanizationRowAbove ? CGFloat(rowSpacing.romanization) : 0)
                                if line == nil {
                                    if !romanizationRowAbove {
                                        upcomingLineAnnotation(romanizationRow)
                                            .reportsContentRow(.romanization, in: contentRowRectsSpace)
                                            .padding(.top, upcomingRomanizationSpacing)
                                    }
                                    upcomingLineAnnotation(translationRow).reportsContentRow(.translation, in: contentRowRectsSpace)
                                        .padding(.top, upcomingTranslationSpacing)
                                }
                            }
                        }),
                        carriesAnnotations: line == nil,
                        annotationsAbove: line == nil && romanizationRowAbove),
            spacing: lineChangeStageSpacing,
            nextRowID: nextRowNow.id,
            nextRowScale: nextRowNow.scale,
            riseStartOpacity: OverlayLineRise.startOpacity(
                strokeEnabled: playback.textStrokeEnabled,
                mainUsesUnsungColor: line?.words != nil,
                unsungAlpha: Double(NSColor(playback.displayKaraokeUnsungColor).usingColorSpace(.sRGB)?.alphaComponent ?? 1)),
            reports: lineChangeReports,
            layoutTick: lineChangeLayoutTick,
            requestLayout: { lineChangeLayoutTick &+= 1 })
        .background(OverlayLineChangeReportEmitter(reports: lineChangeReports, coordinateSpace: overlayCoordSpaceName,
                                                   rowSpace: contentRowRectsSpace))
    }

    /// 舞台里的一格,见 `OverlayLineChangeSlotRoot`。内容先撑满整宽、按对齐摆好、两侧留出对唱留白,坐标空间定义在这一层上,
    /// 量出来的矩形才是相对格子左上角的(定义在内容自己身上会少算它在格子里的横向偏移)。
    private func lineChangeSlot<Content: View>(_ slot: String, alignment: Alignment,
                                               insets: (leading: CGFloat, trailing: CGFloat),
                                               @ViewBuilder _ content: () -> Content) -> some View {
        OverlayLineChangeSlotRoot(slot: slot, coordinateSpace: overlayCoordSpaceName, rowSpace: contentRowRectsSpace,
                                  reports: lineChangeReports,
                                  content: content().frame(maxWidth: .infinity, alignment: alignment)
                                      .padding(.leading, insets.leading).padding(.trailing, insets.trailing))
    }

    // MARK: - 换句动画(见 04 章决策 52)

    /// 设置开着、系统没开「减弱动态效果」。
    /// 上下交替开着时不做:下一句不往上挪(见 `OverlayNextLineArrangement`)。按设置判、不按这一刻摆不摆交替,
    /// 不然状态文案退回照常排的那几刻会在舞台和普通卡片之间来回换。
    private var animatesLineChange: Bool {
        playback.lineChangeAnimation && !reduceMotion
            && !(playback.showNextLinePreview && playback.nextLineArrangement == .alternate)
    }

    /// 主句那一格的编号:唱着的那句按它在这一面的下标编,「•••」和各种状态文案另起一套,跟句子编号不撞。
    private var mainSlotID: String {
        line == nil ? "gap\(playback.lineIndex ?? -1)" : "line\(playback.lineIndex ?? -1)"
    }

    /// 下一句预览那一格的编号:当前句下标加一。换句之后新主句的编号正好等于上一拍下一句的编号,两者按它配对。
    private var nextSlotID: String { "line\((playback.lineIndex ?? -1) + 1)" }

    /// 这一拍下一句那一行:有没有显示、编号,以及字号相对主句的比例(新主句从这个比例放大回 1)。
    private var nextRowNow: OverlayLineChangeNextRow {
        let shown = playback.showNextLinePreview && nextLineText != nil
        let main = playback.overlayNSFonts.main.pointSize
        return OverlayLineChangeNextRow(id: shown ? nextSlotID : nil,
                                        scale: main > 0 ? nextLinePreviewNSFont.pointSize / main : 1)
    }

    /// 罗马音那一行——抽成独立视图是为了在 `lyricsCardContent` 里按 `line == nil` 换序
    /// (见那边的头注),不然三行只能写死同一个先后顺序。
    @ViewBuilder private var romanizationRow: some View {
        if let roma = romanizationRowText, rowPlan.romanization?.motion == .paced, let window = pacedWindow {
            reportingSinkRect(
                pacedLayerRow(key: roma, text: roma, font: playback.overlayNSFonts.romanization,
                              color: playback.displayForegroundColor.opacity(0.6), alignment: duetSide,
                              height: playback.scrollRowHeight(playback.overlayNSFonts.romanization),
                              window: window, sink: romanizationRowSink, sinkOwner: AnyHashable(roma)),
                sink: romanizationRowSink, owner: AnyHashable(roma))
        } else if let roma = romanizationRowText, rowPlan.romanization?.motion == .still {
            reportingTextRect(stillUpcomingText(roma, font: playback.romanizationFont,
                                                color: playback.displayForegroundColor.opacity(0.6)))
        } else if let roma = romanizationRowText {
            reportingTextRect(
                lyricStroke(Text(roma)
                    .font(playback.romanizationFont)
                    .foregroundStyle(playback.displayForegroundColor.opacity(0.6))
                    .overlayLineFit(playback.lineOverflow)) // 换行模式如实撑高,不被裁掉
                    .overlayScroll(playback.lineOverflow == .scroll, id: roma, alignment: marqueeRestingAlignment,
                                   height: playback.scrollRowHeight(playback.overlayNSFonts.romanization)))
        }
    }

    /// 译文这一行。配速滚动、静止和换行都跟上下交替时的下一句用同一份译文色。
    @ViewBuilder private var translationRow: some View {
        if let tr = translationRowText, rowPlan.translation?.motion == .paced, let window = pacedWindow {
            reportingSinkRect(
                pacedLayerRow(key: tr, text: tr, font: playback.overlayNSFonts.translation,
                              color: playback.displayTranslationColor, alignment: duetSide,
                              height: playback.scrollRowHeight(playback.overlayNSFonts.translation),
                              window: window, translation: true, sink: translationRowSink, sinkOwner: AnyHashable(tr)),
                sink: translationRowSink, owner: AnyHashable(tr))
        } else if let tr = translationRowText, rowPlan.translation?.motion == .still {
            reportingTextRect(stillUpcomingText(tr, font: playback.translationFont,
                                                color: playback.displayTranslationColor,
                                                translation: true))
        } else if let tr = translationRowText {
            reportingTextRect(
                lyricStroke(Text(LyricTextDirection.directed(tr))
                    .font(playback.translationFont)
                    .foregroundStyle(playback.displayTranslationColor)
                    .lyricTypesetting(tr, translation: true)
                    .overlayLineFit(playback.lineOverflow), translation: true)
                    .overlayScroll(playback.lineOverflow == .scroll, id: tr, alignment: marqueeRestingAlignment,
                                   height: playback.scrollRowHeight(playback.overlayNSFonts.translation)))
        }
    }

    /// 前奏 / 间奏「•••」下方那句的整行读音、译文:按那一句自己的声部对齐、带它自己的对唱留白(同 `nextLinePreviewRow`),
    /// 跟它开唱后落在同一处;「下一句」关着、那一句没画出来时也一样。别按当前句(「•••」)的声部摆:对唱歌里会落到
    /// 正中或卡片边上,开唱那一刻横跳(见 04 章决策 121)。
    private func upcomingLineAnnotation<Row: View>(_ row: Row) -> some View {
        row.frame(maxWidth: .infinity, alignment: frameAlignment(for: nextLineDuetSide))
            .multilineTextAlignment(textAlignment(for: nextLineDuetSide))
            .padding(.leading, nextLineInsetsDelta.leading)
            .padding(.trailing, nextLineInsetsDelta.trailing)
    }

    /// 下一句预览那一行,同上——抽出来只为了换序,内容/样式一个字没变。
    @ViewBuilder private var nextLinePreviewRow: some View {
        if playback.showNextLinePreview, let next = nextLineText {
            // 分栏按**下一句自己的** side 算,不继承外层 VStack 的 duetAlignment
            // (那个绑的是当前行)——.frame/.multilineTextAlignment 挂在
            // reportingTextRect(...) 的返回值上、而不是塞进它的参数里,是为了不
            // 打乱量出来的文字矩形(它要量的是文字本身的紧凑边界,不是撑满整行之后的边界,
            // 见 reportingNextLineRect)。
            reportingNextLineRect(nextLinePreviewContent(next), next: next)
                .frame(maxWidth: .infinity, alignment: frameAlignment(for: nextLineDuetSide))
                .multilineTextAlignment(textAlignment(for: nextLineDuetSide))
                // 补偿到"下一句自己真正的" insets,理由见 nextLineInsetsDelta 的注释——
                // 不这样做的话,下一句只是在当前行的缩进基础上尽量靠边,换演唱者时轮到它
                // 变成当前行的那一刻,缩进会重新按它自己的声部算,位置就会跳一下。
                .padding(.leading, nextLineInsetsDelta.leading)
                .padding(.trailing, nextLineInsetsDelta.trailing)
        }
    }

    /// 下一句的逐字(开唱后主行按它折行),只在换行模式下给预览定断点用。设置页示例行在场时、从右往左的文字恒为 nil。
    private var upcomingWords: [SyncedLyricWord]? {
        guard !showingPreviewLine, let words = playback.nextLineWords, !words.isEmpty,
              !LyricTextDirection.isRightToLeft(words.map(\.text).joined()) else { return nil }
        return words
    }

    /// 下一句预览的断点按开唱后的主行定:主字号、同一个可用宽度、同一个折行函数,画的时候用预览字号(04 章决策 84)。
    /// 只有整行文字(没有逐字)时主行是系统折行,预览的折行宽度按这一句预览字号与主字号的宽度比收窄。
    private var nextLineBreakWidthRatio: CGFloat {
        guard let next = nextLineText, nextLinePreviewNSFont != playback.overlayNSFonts.main,
              let main = nextLineMainNaturalWidth, main > 0 else { return 1 }
        return min(1, OverlayNaturalWidth.width(next, font: nextLinePreviewNSFont) / main)
    }

    /// 下一句按主字号不折行多宽(不含描边预留)。
    private var nextLineMainNaturalWidth: CGFloat? {
        nextLineText.map { OverlayNaturalWidth.width($0, font: playback.overlayNSFonts.main) }
    }

    /// 描边开着时每行四周的预留(`OptionalTextStroke` 的 padding);关着为 0。
    private var strokeInset: CGFloat { playback.textStrokeInset }

    static func droppingTrailingWhitespace(_ text: String) -> String {
        String(text.reversed().drop { $0.isWhitespace }.reversed())
    }

    /// 下一句逐词列这一组的列宽:同图层行的列宽式子,字体换成预览那两份。
    private func upcomingColumnWidth(_ group: SyncedLyricWordGroup) -> CGFloat {
        WrappedKaraokeRowsView.Geometry.itemWidths(
            words: group.words, groups: [group], font: nextLinePreviewNSFont, romaFont: nextLineReadingNSFont,
            strokeInset: playback.textStrokeInset).first ?? 0
    }

    /// 开唱后主行那一句每一项的宽(字或一组),下一句预览按它断行。
    private func upcomingBreakWidths(words: [SyncedLyricWord], groups: [SyncedLyricWordGroup]?) -> [CGFloat] {
        WrappedKaraokeRowsView.Geometry.itemWidths(
            words: words, groups: groups, font: playback.overlayNSFonts.main,
            romaFont: playback.overlayNSFonts.romanization,
            strokeInset: playback.textStrokeInset)
    }

    /// 下一句能不能把罗马音逐词标在字旁边(前奏 / 间奏「•••」下方那句和唱着时的下一句预览都一样)—— 判据同
    /// `usesPerWordRomanization`,数据取自下一行。设置页示例行在场时恒为 nil。
    private var upcomingWordGroups: [SyncedLyricWordGroup]? {
        guard rowPlan.nextPerWordRomanization, let groups = playback.nextLineWordGroups, !groups.isEmpty
        else { return nil }
        return groups
    }

    /// 上下交替时下一句的图层规格:跟当前句同一份(`wrappedKaraokeSpec`),按下一句自己的对齐,停表(还没开唱,不用逐帧画)。
    private func alternateNextSpec(_ next: String, words: [SyncedLyricWord]) -> WrappedKaraokeRows.Spec {
        var spec = wrappedKaraokeSpec(lineKey: next, words: words, groups: upcomingWordGroups, rowAlignment: nextLineRowAlignment)
        spec.paused = true
        return spec
    }

    /// 上下交替、滚动模式时的下一句:开唱后那一行同一种图层行(有逐字是跟唱行,没有是整行配速行),静止、整行未唱色。
    /// 行高、描边预留、对齐跟开唱后一样,开唱时字不挪(同换行模式那条,见 04 章决策 92、97)。
    private func alternateNextScrollRow(_ next: String) -> some View {
        let words = upcomingWords
        let groups = words == nil ? nil : upcomingWordGroups
        let fonts = playback.overlayNSFonts
        let ink = karaokeUnsungInk
        let roma = groups == nil ? nil : playback.scrollTextHeight(fonts.romanization)
        return OverlayScrollingLyricRow(
            spec: .init(
                lineKey: next,
                words: words ?? [SyncedLyricWord(text: next, startMs: 0, durationMs: 0)],
                groups: groups,
                romaGap: perWordReadingGap,
                readingPosition: playback.readingPosition,
                font: fonts.main,
                romaFont: fonts.romanization,
                baseColor: ink, fillColor: ink, romaBaseColor: ink, romaFillColor: ink,
                stroke: playback.layerStroke,
                alignment: nextLineDuetSide,
                paused: true,
                still: true,
                rainbow: playback.rainbow),
            nowMs: Self.lyricsNowMs,
            contentRectSink: upcomingContentSink,
            sinkOwner: words.map { upcomingWordRowsKey($0) } ?? upcomingGroupColumnsKey(next))
        .frame(maxWidth: .infinity)
        .frame(height: OverlayRowLayout.blockHeight(main: playback.scrollTextHeight(fonts.main), roma: roma,
                                                     romaGap: perWordReadingGap) + playback.scrollStrokePadding)
    }

    /// 下一句预览的内容。有逐词分组时按「一组一列,读音在字的上方或下方(「注音位置」)」排,跟这句变成当前行之后的
    /// 图层行(`OverlayRowLayout.layOut`)同一种版式,开唱那一刻只换颜色、不挪位置;整行罗马音那一行随之让位。
    @ViewBuilder
    private func nextLinePreviewContent(_ next: String) -> some View {
        // 上下交替时下一句用「没唱到」的颜色:开唱那一刻只是从这个颜色开始填。
        let color = alternatePlacement != nil
            ? playback.displayKaraokeUnsungColor
            : playback.displayForegroundColor.opacity(OverlayLineRise.previewOpacity)
        let still = rowPlan.next?.motion == .still
        if alternatePlacement != nil, !still, let words = upcomingWords {
            // 上下交替:下一句就是开唱后那一行的图层原样画成没唱到的颜色,行高、描边预留、字的位置跟当前句同一套,
            // 开唱时不挪(SwiftUI 的字不占描边那圈,图层行占,换过去会往下沉一圈描边,见 04 章决策 92)。
            WrappedKaraokeRows(spec: alternateNextSpec(next, words: words), nowMs: Self.lyricsNowMs,
                               contentRectSink: upcomingContentSink, sinkOwner: upcomingWordRowsKey(words))
        } else if alternatePlacement != nil, still {
            alternateNextScrollRow(next)
        } else if still, let groups = upcomingWordGroups {
            // 逐词列放不下时从开头显示、右边裁掉(列没法打「…」);放得下时交给外层按声部对齐。
            // `minWidth: 0` 不能省:否则 frame 取列的整宽、被外层居中,变成两头都裁。
            ViewThatFits(in: .horizontal) {
                upcomingGroupColumns(groups, key: next, color: color)
                upcomingGroupColumns(groups, key: next, color: color)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
            }
            .modifier(LyricStrokeRainbow(rainbow: playback.rainbow, flowing: rainbowFlowing,
                                         strokeEnabled: playback.textStrokeEnabled, strokeWidth: playback.textStrokeWidth,
                                         strokeColor: playback.textStrokeColor))
        } else if still {
            stillUpcomingText(next, font: nextLinePreviewFont, color: color)
        } else if let groups = upcomingWordGroups {
            lyricStroke(upcomingGroupColumns(groups, key: next, color: color))
        } else if let words = upcomingWords {
            lyricStroke(upcomingWordRows(words, color: color))
        } else {
            // 收窄套在描边外面:描边在画布里把内容再排一遍,收窄套在里面的话那一遍又乘一次比例,描边跟字折得不一样、错位。
            ScaledWidthProposal(ratio: nextLineBreakWidthRatio, inset: strokeInset,
                                unscaledWidth: nextLineMainNaturalWidth.map { $0 + strokeInset * 2 }) {
                lyricStroke(Text(LyricTextDirection.directed(next))
                    .font(nextLinePreviewFont)
                    .foregroundStyle(color)
                    .lyricTypesetting(next)
                    .overlayLineFit(playback.lineOverflow))
            }
        }
    }

    /// 换行模式下带逐字的下一句:一个字一项,断点按开唱后主行(`WrappedKaraokeRows`)的字宽和断行规则定,
    /// 预览断成几行、断在哪个词,开唱后就是那样。
    private func upcomingWordRows(_ words: [SyncedLyricWord], color: Color) -> some View {
        let text = words.map(\.text).joined()
        return WrapLayout(rowAlignment: nextLineRowAlignment,
                          contentKey: upcomingWordRowsKey(words),
                          contentRectSink: upcomingContentSink,
                          breakBefore: WrapLayoutMath.breakOpportunities(texts: words.map(\.text)),
                          trailingSpaceWidths: words.map { w in
                              let tail = String(w.text.reversed().prefix { $0.isWhitespace }.reversed())
                              return tail.isEmpty ? 0 : MenuBarMarqueeRenderer.width(of: tail, font: nextLinePreviewNSFont)
                          },
                          breakWidths: upcomingBreakWidths(words: words, groups: nil),
                          alignsTextBaselines: true) {
            // 每个字的宽按 AppKit 量(同主行):`Text` 自己报的尺寸不算字尾的空格,英文词会粘成一串。
            // 字尾的空格不进 `Text`、只占宽度:这一行带着按声部的文字对齐,挂在末尾的空格会把字往右顶一格。
            ForEach(Array(words.enumerated()), id: \.offset) { _, w in
                Text(Self.droppingTrailingWhitespace(w.text))
                    .font(nextLinePreviewFont)
                    .foregroundStyle(color)
                    .lyricTypesetting(text)
                    .fixedSize()
                    .frame(width: MenuBarMarqueeRenderer.width(of: w.text, font: nextLinePreviewNSFont), alignment: .leading)
            }
        }
    }

    /// 逐词列本体。换行模式走 WrapLayout(长句折行,同当前行);滚动模式排成一整条(不滚,见
    /// `OverlayRowPlan.Motion.still`)。
    /// 没有读音的组也占住读音那一行的高度(透明空格),跟图层行按一个空格占位是同一条规则
    /// (`OverlayRowLayout.layOut`):开唱那一刻各列高度、位置都不变。
    @ViewBuilder
    private func upcomingGroupColumns(_ groups: [SyncedLyricWordGroup], key: String, color: Color) -> some View {
        let above = playback.readingPosition == .above
        let cell = upcomingReadingCell
        let columns = ForEach(groups) { g in
            // 字跟读音之间按读音间距挪,跟图层行同一个差值(`OverlayRowSpacing.perWordReadingGap`);读音在上在下
            // 跟图层行同一个设置(`PerWordReadingPosition`)。读音那一格、间距(读音在下时连同字那一格)按图层行等比缩小
            // (`upcomingReadingCell`)。
            VStack(alignment: .leading, spacing: cell.gap) {
                if above {
                    upcomingGroupReading(g, color: color)
                        .padding(.bottom, cell.bottomInset)
                        .frame(height: cell.height, alignment: .bottom)
                }
                // 组末尾的空格不进 `Text`(同 `upcomingWordRows`),由列宽占住。
                UpcomingGroupText(text: Self.droppingTrailingWhitespace(g.words.map(\.text).joined()),
                                  typesetting: g.words.map(\.text).joined(), font: nextLinePreviewFont, color: color,
                                  cellHeight: cell.mainHeight)
                if !above {
                    upcomingGroupReading(g, color: color)
                        .padding(.bottom, cell.bottomInset)
                        .frame(height: cell.height, alignment: .bottom)
                }
            }
            .fixedSize()
            // 列宽按图层行的式子用预览字号算(`Geometry.itemWidths`):`Text` 自己报的尺寸不算组末尾的空格,
            // 相邻两组会贴在一起。
            .frame(width: upcomingColumnWidth(g), alignment: .leading)
        }
        if playback.lineOverflow == .scroll {
            HStack(alignment: .top, spacing: 0) { columns }
                .fixedSize()
        } else {
            // 断点按开唱后主行的列宽定(`upcomingBreakWidths`),预览断在哪一组,开唱后就断在哪一组。
            WrapLayout(rowAlignment: nextLineRowAlignment,
                       contentKey: upcomingGroupColumnsKey(key),
                       contentRectSink: upcomingContentSink,
                       breakWidths: upcomingBreakWidths(words: groups.flatMap(\.words), groups: groups)) {
                columns
            }
        }
    }

    /// 下一句逐词列里读音那一格、字那一格和两格之间:按开唱后图层行的字格、读音格和读音间距、下一句的比例缩小
    /// (`OverlayRowLayout.upcomingReadingCell`)。换句动画把预览那一块按同一比例放大成主句、按块顶对齐,字和读音落在同一个位置。
    private var upcomingReadingCell: OverlayRowLayout.UpcomingReadingCell {
        OverlayRowLayout.upcomingReadingCell(
            position: playback.readingPosition,
            mainHeight: playback.scrollTextHeight(playback.overlayNSFonts.main),
            readingHeight: playback.scrollTextHeight(playback.overlayNSFonts.romanization),
            gap: rowSpacing.perWordReadingGap, scale: nextRowNow.scale)
    }

    /// 逐词列里的读音那一格。列宽规则跟图层行同一套(`OverlayRowLayout.columnWidth`:读音两侧留白,组末尾的空白让在
    /// 读音后面),开唱那一刻列宽不变。
    private func upcomingGroupReading(_ g: SyncedLyricWordGroup, color: Color) -> some View {
        let tail = OverlayRowLayout.trailingWhitespace(of: g.words)
        return Text(g.romanization ?? " ")
            .font(nextLineReadingFont)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, OverlayRowLayout.romaSidePadding(
                strokeInset: playback.textStrokeInset))
            .padding(.trailing, tail.isEmpty ? 0 : OverlayNaturalWidth.width(tail, font: nextLinePreviewNSFont))
            .opacity(g.romanization == nil ? 0 : 1)
    }

    /// 下一句两条折行支的内容身份,兼作 `upcomingContentSink` 的 owner(读的一方按它认「这块矩形是不是这一句的」)。
    private func upcomingWordRowsKey(_ words: [SyncedLyricWord]) -> AnyHashable {
        AnyHashable(UpcomingBreakKey(
            line: OverlayLineKey(text: words.map(\.text).joined(), roma: false, mainFont: nextLinePreviewFont,
                                 romaFont: nextLinePreviewFont, romaGap: 0, overflow: playback.lineOverflow),
            breakFont: playback.mainFont, breakRomaFont: playback.romanizationFont,
            strokeInset: playback.textStrokeInset))
    }

    private func upcomingGroupColumnsKey(_ key: String) -> AnyHashable {
        AnyHashable(UpcomingBreakKey(
            line: OverlayLineKey(
                text: key, roma: true, mainFont: nextLinePreviewFont, romaFont: nextLineReadingFont,
                romaGap: rowSpacing.perWordReadingGap, overflow: playback.lineOverflow),
            breakFont: playback.mainFont, breakRomaFont: playback.romanizationFont,
            strokeInset: playback.textStrokeInset))
    }

    /// 下一句预览报进歌词文字矩形的并集。折行的那两支是 WrapLayout,撑满整宽,直接拿 frame 会把左右两片空白也算成
    /// 歌词、指针在空白处就触发「悬浮淡化」;owner 对得上这一句时按 `upcomingContentSink` 收紧(同 reportingMainLineRect),
    /// 别的几支(整行文字、滚动模式的逐词列)frame 就是文字范围。
    private func reportingNextLineRect<V: View>(_ v: V, next: String) -> some View {
        v.background(
            GeometryReader { proxy in
                let f = proxy.frame(in: .named(overlayCoordSpaceName))
                let owner = upcomingContentSink.owner
                let owned = owner != nil
                    && (owner == upcomingGroupColumnsKey(next) || upcomingWords.map { owner == upcomingWordRowsKey($0) } == true)
                let local = owned ? upcomingContentSink.rect : .zero
                let rect = local == .zero
                    ? f
                    : CGRect(x: f.minX + local.minX, y: f.minY + local.minY,
                             width: local.width, height: local.height)
                return Color.clear.preference(key: LyricsTextRectPreferenceKey.self, value: rect)
            })
    }

    private var nextLineRowAlignment: WrapLayout.RowAlignment {
        switch nextLineDuetSide {
        case .leading: return .leading
        case .trailing: return .trailing
        case .center: return .center
        }
    }

    /// 设置页预览里给这块胶囊单独一层玻璃容器,外面那句 `.opacity` 的淡入淡出才看得见:页面那层容器跳过它和玻璃之间的
    /// 透明度,又把玻璃进出设成 `.identity`(见 `SettingsGlassContainer`),不隔开就是一帧切换。真窗口没有外层容器,原样返回。
    @ViewBuilder
    private func previewGlassGroup(_ pill: some View) -> some View {
        if previewLine == nil { pill } else { pill.editorToolbarGlassGroup() }
    }

    /// 锁定态 hover 时是否露出"解锁"提示。判据本体在 Core(`OverlayControlHitTest
    /// .unlockPillShown`,有 selftest),跟 `controlsVisible` 一样不要在这里就地展开——
    /// 控制器侧 `handleMouseEvent`/`hoveredControl` 要用**同一条**,长歪就是"看不见却挡手"
    /// 或"看得见点不动"。「悬停时显示播放控制」关掉时(`showHoverControls`),
    /// 锁定态也不露出这颗图标——解锁还有菜单栏面板/菜单/全局热键三条路,不会把用户
    /// 困住,理由见 `unlockPillShown` 声明处。
    private var unlockPillVisible: Bool {
        OverlayControlHitTest.unlockPillShown(
            hovering: overlayController.isHoveringForControls,
            positionLocked: playback.lockPosition,
            hoverControlsEnabled: overlayController.showHoverControls)
    }

    /// 锁定态 hover 时露出的解锁提示——跟播放控制排共用同一个槽位(body 里 VStack 的
    /// controlsSlot),不叠在歌词上面。
    ///
    /// 纯图标、不带「解锁」文字,直接用 `iconButton(.unlockPill, "lock.fill", primary: true)`:
    /// 跟 `playbackControls` 里其它按钮同一个构造函数,自带同一套 22pt/19pt 尺寸表、同一条
    /// `ControlRectsPreferenceKey` 矩形上报,外层的 `.padding(.horizontal, 2)` 也跟 `playbackControls`
    /// 的胶囊内边距一致。别手写 HStack+Text 另拼一套尺寸/padding 去凑"跟 playbackControls 一样大":
    /// 数字调得再准也是两套独立拼出来的样式,两个状态之间观感对不齐。
    /// 图标用 `lock.fill`(锁着的锁),跟未锁定时 `iconButton(.lock, "lock.open.fill")`
    /// (开着的锁)对称:开锁图标 = 点了会锁上,锁着图标 = 点了会解锁。这一排其它图标
    /// (展开/设置/关闭)也都是纯图标无文字。
    private var unlockPill: some View {
        iconButton(.unlockPill, "lock.fill", primary: true)
            .padding(.horizontal, 2)
            // 玻璃跟着可见性一起关 —— 理由见 overlayCapsuleBackground 的注释(不关的话,
            // 设置页编辑台里这块胶囊会穿过外面的 .opacity(0) 显出来)。
            .overlayCapsuleBackground(visible: unlockPillVisible, palette: playback.toolbarPalette)
            // 离卡片的 4pt 不写在这里,在 controlsSlot 上:槽位放到卡片下方时它要翻面。
            .transition(.opacity)
    }

    /// 控制胶囊里图标、文字、分隔线和高亮圆的颜色:跟随歌词主题时取正文色那一套,关着是白的。
    private var toolbarInk: Color { playback.toolbarPalette?.iconColor ?? .white }

    private var playbackControls: some View {
        // 这排挨着歌词,越小越不挡视线,间距取 5。
        HStack(spacing: 5) {
            Group {
                iconButton(.previous, "backward.fill").opacity(playback.commandOpacity(.previous))
                iconButton(.playPause, playback.isPlayingNow ? "pause.fill" : "play.fill", primary: true)
                iconButton(.next, "forward.fill").opacity(playback.commandOpacity(.next))
            }
            .opacity(playback.controlsWithheldReason == nil ? 1 : PlaybackCoordinator.withheldControlOpacity)
            // 「喜欢」:哪些播放器有见 MusicPlaybackController.supportsFavorite;playback.isFavorited 为 nil
            // (这个播放器没有这回事 / 没拿到权限)时整个按钮不出现,而不是显示一颗永远点不亮的心。跟前面
            // 三个播放按钮同属"对当前这首歌的操作",放在同一组里、竖线之前。
            //
            // 不走控制器的 withMusicPermission:那个包装是为播放控制准备的(先查权限、被拒就 NSSound.beep()),
            // 而这里的权限检查和乐观更新都在 PlaybackCoordinator.toggleFavorited() 里一起做了,再套一层会
            // 变成查两遍权限。
            if let favorited = playback.isFavorited {
                // 不挂 .help():窗口常年点击穿透,SwiftUI 连 hover 都收不到,系统 tooltip 永远不会弹;
                // 提示气泡见 controlTooltipOverlay。
                iconButton(.favorite, favorited ? "heart.fill" : "heart", tint: favorited ? playback.toolbarPalette?.heartColor ?? overlayHeartRed : nil)
            }
            // 用一条竖线跟前面的播放按钮分组,提示这是不同类别的操作——这一组是"窗口级"
            // 操作(展开/调整宽度/设置/锁定/关闭),不是"对当前这首歌"的操作。点了锁定之后
            // playback.lockPosition 变 true,这一整排控制按钮(包括它自己)会立刻消失
            // (见 controlsVisible),换成同一个槽位里的"解锁"提示(见 unlockPill)。
            Rectangle()
                .fill(toolbarInk.opacity(0.18))
                .frame(width: 1, height: 12)
            // 按"点完这排还在不在"排:锁定是这一排里唯一会让整排立刻消失的按钮(点完
            // lockPosition 变 true,controlsVisible 的条件不再成立,整条胶囊换成 unlockPill),
            // 放在紧挨关闭键的位置,两个"用完这排就没了"的操作凑在一起;展开(开新窗)、
            // 调整宽度、设置(弹菜单)点完这排都还在,留在前面。
            iconButton(.expandToLyricsWindow, "arrow.up.left.and.arrow.down.right")
            // 点亮 = 「调整宽度」模式开着,再点一下退出。
            iconButton(.adjustWidth, "arrow.left.and.right.square", active: overlayController.isAdjustingWidth)
            iconButton(.settingsMenu, "gearshape.fill")
            iconButton(.lock, "lock.open.fill")
            iconButton(.closeOverlay, "xmark")
        }
        // 胶囊贴着按钮:上下不留边,高度就是播放键的 22pt;左右留 2pt,两端半圆不压到首尾按钮的高亮圆。见 04 章决策 56。
        .padding(.horizontal, 2)
        // 玻璃必须跟着 controlsVisible 一起关,光靠外面那句 .opacity(controlsVisible ? 1 : 0)
        // 藏不住它 —— 见 overlayCapsuleBackground 的注释。
        .overlayCapsuleBackground(visible: controlsVisible, palette: playback.toolbarPalette)
        // 隔开按钮胶囊和歌词卡片的那 4pt 不写在这里,在 controlsSlot 上:槽位在「顶部居中」下
        // 会翻到卡片下方,那 4pt 要按上下翻面。
    }

    /// 悬停在哪颗按钮上、且那颗按钮此刻看得见 —— 提示气泡的候选。按钮高亮用的 `hoveredControl`
    /// 只管指针压在哪个矩形上,矩形是常驻上报的,控制排藏着时也可能命中,这里再过一道可见性。
    private var controlTooltipCandidate: OverlayControlID? {
        guard let id = overlayController.hoveredControl else { return nil }
        return (id == .unlockPill ? unlockPillVisible : controlsVisible) ? id : nil
    }

    private func controlTooltipText(_ id: OverlayControlID) -> String {
        controlWithheldReason(id) ?? controlName(id)
    }

    /// 播放控制被拦下时那三颗键的原因,别的键没有。
    private func controlWithheldReason(_ id: OverlayControlID) -> String? {
        switch id {
        case .previous, .playPause, .next: return playback.controlsWithheldReason
        default: return nil
        }
    }

    /// 一颗键的名字,提示气泡和读屏共用。
    private func controlName(_ id: OverlayControlID) -> String {
        switch id {
        case .previous: return L10n.t("上一首")
        case .playPause: return L10n.t("播放/暂停")
        case .next: return L10n.t("下一首")
        case .favorite: return playback.isFavorited == true ? L10n.t("取消喜欢") : L10n.t("喜欢")
        case .expandToLyricsWindow: return L10n.t("打开歌词窗口")
        case .adjustWidth: return overlayController.isAdjustingWidth ? L10n.t("完成调整宽度") : L10n.t("调整宽度")
        case .settingsMenu: return L10n.t("设置")
        case .lock: return L10n.t("锁定位置")
        case .closeOverlay: return L10n.t("关闭悬浮歌词")
        case .unlockPill: return L10n.t("解锁位置")
        }
    }

    /// 控制排按钮的悬浮提示。**不能靠 `.help`**:窗口常年点击穿透,SwiftUI 连 hover 都收不到,系统
    /// tooltip 永远不会弹(同灵动岛快捷操作那排,见 `QuickActionTooltipOverlay`,样式与手感照它)。
    /// 悬停判据用控制器发布的 `hoveredControl`;位置取按钮上报的矩形(`ControlRectsPreferenceKey`,
    /// 与根视图同一个命名坐标空间),对准按钮中心、夹在窗口内,弹在离卡片近的那一侧(槽位在上就往下
    /// 弹、盖在歌词上)。首次悬停等 150ms 再弹(同 App 里系统 tooltip 的延迟),已经弹着时换键立即换字。
    private var controlTooltipOverlay: ControlTooltipOverlay {
        ControlTooltipOverlay(
            candidate: controlTooltipCandidate,
            text: controlTooltipCandidate.map(controlTooltipText),
            shown: $shownControlTooltip,
            size: $controlTooltipSize,
            below: !controlsSlotBelow,
            reduceMotion: reduceMotion)
    }

    /// 预设模式下拒绝拖动时占据控制排槽位的那条胶囊。
    ///
    /// 跟 `playbackControls` / `unlockPill` **等高**(内容钉 22pt = 播放键的高度),三个状态
    /// 在同一个槽位里切换歌词不跳。字用 12pt 半粗,字色和底都跟这排按钮同一套,但比
    /// 图标按钮多一整句话,是这个槽位里最"重"的一个状态;它本来就该抢眼。
    private func placementLockPill(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(toolbarInk)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .overlayCapsuleBackground(visible: true, palette: playback.toolbarPalette)
        .transition(.opacity)
        .accessibilityLabel(text)
    }

    /// 胶囊里的一个图标。**刻意不是 Button** —— 悬浮窗常年 ignoresMouseEvents=true,
    /// SwiftUI 一个鼠标事件都收不到,挂 Button 只会留下永不触发的死代码。点击由
    /// LyricsOverlayWindowController 按下面上报的矩形自己分发。
    ///
    /// hover 高亮不走 `.onHover`(那条路走不通),而是控制器拿它本来就在算的那次命中测试告诉
    /// 视图哪颗被压着(`Chrome.hoveredControl`),视图只负责画:指针挪到哪颗,哪颗底下浮起一圈
    /// 跟图标同色的淡圆、图标同时轻微放大,离开就收回去。
    ///
    /// **上报矩形的那层 `.background(GeometryReader…)` 必须留在最外面,悬停的变形只准
    /// 发生在它里面**。那个矩形就是控制器分发点击用的判据:一旦让它跟着 hover 一起放大,
    /// 指针停在按钮边缘时就会变成"变大→仍然命中→保持变大"和"缩回→不再命中→缩回"来回抖
    /// 的自激反馈,而且按钮的可点区域会随指针位置伸缩。所以放大只加在 `Image` 上、高亮圆
    /// 只当背景画,`.frame` 那一层的尺寸**逐像素不变**(19/22pt),外层量到的矩形不随悬停变。
    ///
    /// 按下那一下没有反馈:点击是在 `.leftMouseDown` 就派发掉的,而 `.settingsMenu`
    /// 会当场弹出一个跑自己事件循环的 NSMenu —— "按下变暗、松手复原"在那条路上很容易卡成
    /// 一个永远按着的按钮。要补得做成不依赖 mouseUp 的定时闪一下。
    ///
    /// `tint`:这一颗自己的颜色,nil = 跟整排一样。颜色只能从这里传进来,别在调用处外面再套 `.foregroundStyle`:
    /// 图标自己写了颜色,外层的盖不过它。
    private func iconButton(_ id: OverlayControlID, _ systemName: String,
                            primary: Bool = false, active: Bool = false, tint: Color? = nil) -> some View {
        let hovered = overlayController.hoveredControl == id
        return Image(systemName: systemName)
            // 按钮排露出来就挡着桌面,尽量小是这一排的前提。19/22pt 的点击矩形对鼠标操作
            // (这排按钮从不用于触摸)仍然够点,再小就不好点准。
            .font(.system(size: primary ? 12 : 10.5, weight: .semibold))
            .foregroundStyle(tint ?? toolbarInk)
            // 图标自己放大一点点。1.16 是"看得出来但不跳"的量:这排图标只有 10.5/12pt,
            // 再大就会撞到 5pt 的按钮间距上,显得两颗黏在一起。
            .scaleEffect(hovered ? 1.16 : 1)
            .frame(width: primary ? 22 : 19, height: primary ? 22 : 19)
            // 高亮圆:从 0.55 倍"长"出来,而不是原地淡入 —— 原地淡入在这个尺寸上几乎看不出
            // 是个动效,"从指针底下浮起来"才有被按钮迎上来的手感。透明度 0.18 是照着胶囊
            // 自己那层玻璃定的:再高就盖过图标,再低在浅色壁纸上看不见。
            .background {
                Circle()
                    .fill(toolbarInk.opacity(active ? 0.3 : (hovered ? 0.18 : 0)))
                    .scaleEffect(hovered || active ? 1 : 0.55)
            }
            // 弹一下再停(response 0.24 / damping 0.72),跟灵动岛那几处按压反馈同一手感;
            // reduceMotion 下不补间,但高亮照画(见 reduceMotion 声明处)。
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72),
                       value: hovered)
            // 这一层必须是最外面的(见 iconButton 的注释):它量的是点击判据,不能跟着悬停动。
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ControlRectsPreferenceKey.self,
                        value: [id: proxy.frame(in: .named(overlayCoordSpaceName))])
                }
            )
            // 画的是图标、点击由控制器按矩形分发,读屏看不出是按钮:名字、按钮特征和按下都要自己给(04 章决策 147)。
            .accessibilityElement()
            .accessibilityLabel(controlName(id))
            .accessibilityHint(controlWithheldReason(id) ?? "")
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { overlayController.pressControl(id) }
    }

    // "没在播放"要不要隐藏,完全交给 hideWhenNotPlaying 那个开关(见
    // LyricsOverlayWindowController)决定——这里不重复处理,否则两条路径同时生效会分不清
    // 究竟是谁在起作用,看起来像开关失灵。
    @ViewBuilder
    private var overlayBackground: some View {
        if playback.backgroundGlass {
            // 毛玻璃:系统材质垫底,用户的背景色叠在上面当着色——背景色全透明
            // 就是纯玻璃,alpha 越高越接近下面那档纯色卡片。材质默认档 .regular 而不是
            // .thick(灵动岛那档):悬浮歌词压在壁纸/别的窗口上,厚材质几乎把底下盖成
            // 一块灰板,失去"透出壁纸"的意义;默认也不是 .ultraThin,浅色壁纸上白字会不够清楚。
            // Material 全部五档都能选(见 OverlayGlassIntensity),上面说的是没碰过这项设置时的默认档。
            // 材质在这扇 isOpaque=false、backgroundColor=.clear 的 NSPanel 里能直接渲染,
            // NotchLyricsWindow 用 .thickMaterial 是同一条路。系统「减少透明度」开着时材质
            // 自动退成近乎不透明的底色,不用特判。
            ZStack {
                RoundedRectangle(cornerRadius: overlayBackgroundCornerRadius, style: .continuous)
                    .fill(playback.backgroundGlassIntensity.material)
                RoundedRectangle(cornerRadius: overlayBackgroundCornerRadius, style: .continuous)
                    .fill(playback.backgroundColor)
            }
        } else if playback.backgroundIsVisible {
            RoundedRectangle(cornerRadius: overlayBackgroundCornerRadius, style: .continuous)
                .fill(playback.backgroundColor)
        } else {
            // 未开启背景色(默认状态)时垫一层近乎透明的底:纯透明区域接不到拖拽手势(WindowServer
            // 按像素 alpha 判指针落在哪扇窗),给个极淡的背景让长按拖动在整块区域都能生效。
            Color.black.opacity(0.001)
        }
    }

    @ViewBuilder
    private var mainLine: some View {
        if let words = line?.words, rowPlan.main == .follow {
            // 滚动模式下带逐字填色的主行走 AppKit 图层路,不走下面那条 SwiftUI 的。
            // 理由(30Hz 重建 × 每帧平移 = 主线程被打满)见 OverlayScrollingLyricRow 头注。
            layerScrollingKaraokeRow(words: words)
        } else if let words = line?.words {
            // 换行模式同样走图层:按宽度切成几行,每行一条图层行各自填色(见 WrappedKaraokeRows 头注)。
            // 别退回 30Hz TimelineView 包整个 WrapLayout、每个字一个渐变 Text 的写法:悬浮窗每拍
            // 整窗布局 + 提交一遍,实测 CPU 9.3%,滚动模式的图层路 4.0%(见 04 章决策 30)。
            layerWrappedKaraokeRows(words: words)
        } else if let text = line?.mainText, rowPlan.main == .paced, let window = pacedWindow {
            // 没有逐字时间轴:按这一句显示多久配速,开头停一会儿、句末前滚完,暂停就停。
            pacedLayerRow(key: text, text: text, font: playback.overlayNSFonts.main,
                          color: playback.displayForegroundColor, alignment: duetSide,
                          height: playback.scrollRowHeight(playback.overlayNSFonts.main), window: window,
                          sink: wrapContentSink, sinkOwner: overlayLineLayoutKey)
        } else if let text = line?.mainText {
            lyricStroke(Text(LyricTextDirection.directed(text))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor)
                .lyricTypesetting(text)
                .overlayLineFit(playback.lineOverflow))
                // 整行歌词(没有逐字时间轴)没有跟唱路径可走,退回时间配速的「首停到匀速到尾停」。
                .overlayScroll(playback.lineOverflow == .scroll, id: text, alignment: marqueeRestingAlignment,
                               height: playback.scrollRowHeight(playback.overlayNSFonts.main))
        } else if !playback.hasTrack {
            // 没有任何曲目时,画品牌标记「♪ Lyrimuse」而不是复用曲内间奏那个 30% 不透明度
            // 的单个「♪」标记(那是给"这里有歌词、只是此刻没词"准备的轻标记,拿来当整个
            // App 的首屏等于一片空白):音符走 SF Symbol 拼进 Text(跟着主行
            // 字体尺寸缩放、基线对齐,不用另调间距),字体/前景色/描边全部沿用歌词本身的设置,
            // 所以用户在设置里调的外观在没放歌时也能当场看见。0.7 的不透明度介于歌词正文(1.0)
            // 与状态文案(0.5)之间:要的是"看得见它在",不是跟歌词抢眼。品牌名用 `Text(verbatim:)`
            // ——不是文案、不走本地化(灵动岛刘海胶囊同款);不用字符串插值 `"\(Image) Lyrimuse"`,
            // 那会被当成 LocalizedStringKey 白查一次表。
            //
            // 排在几条状态文案**前面**而不是并列在「♪」旁边:停播时 `clearIfWasPlaying` 已经把
            // 广告/纯音乐/无歌词/hasLyricsContent 一起清掉、isPlayingNow 也是 false,理论上那几条
            // 都不会命中,唯独 `engineNetworkDown` 是引擎的全局健康位、跟有没有曲目无关
            // —— 没有曲目就没有要搜的东西,断网这时候对用户没有信息量,不该把首屏变成一句
            // 「网络连接失败」。有曲目之后的状态机(广告/纯音乐/无歌词/断网/搜索中/间奏 ♪)一个字不变;
            // 设置页编辑台永远带示例行(`previewLine`),走不到这里。
            (Text(Image(systemName: "music.note")) + Text(verbatim: " Lyrimuse"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.7))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.isCurrentTrackAdBreak {
            // 补上——Spotify 广告插播,同样要排在"还在搜索中"分支前面:广告
            // 的标题/歌手永远不会被写进歌词缓存(见 lyrimuse-engine/enrich.go
            // trackEnrichment 的对应守卫),hasLyricsContent 永远拿不到内容,不排在
            // 前面的话会在整段广告期间一直显示"搜索歌词中…",见
            // PlaybackCoordinator.isCurrentTrackAdBreak 定义处的注释。
            Text(L10n.t("广告中"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.isRadioTalkBreak {
            // 电台口白:这首歌放完了、台里在说话。排在"还在搜索中"之前的理由跟上面
            // 那条广告分支一样 —— 口白期间元数据还停在上一首,不拦就一直显示「搜索歌词中…」。
            Text(L10n.t("口白"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if let name = playback.noLyricsTitle {
            // 「无歌词时显示歌名」:顶替下面「纯音乐」「暂无歌词」两支,排在广告、口白后面(那两段的歌名不是这首歌),
            // 不动「搜索歌词中…」及之前的顺序(04 章决策 104)。音符同品牌标记走 SF Symbol;0.7 同品牌标记,
            // 长句处理同整行歌词那一支。
            (Text(Image(systemName: "music.note")) + Text(verbatim: " " + name))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.7))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
                .overlayLineFit(playback.lineOverflow)
                .overlayScroll(playback.lineOverflow == .scroll, id: name, alignment: marqueeRestingAlignment,
                               height: playback.scrollRowHeight(playback.overlayNSFonts.main))
        } else if playback.isCurrentTrackInstrumental {
            // 补上——联网查过了、明确是纯音乐,跟下面"还在搜索中"/"真的没搜到"
            // 两种含糊状态不一样,是有明确依据的结论,必须排在"还在搜索中"这个分支前面:
            // 不然这个分支会先命中、一直显示"搜索歌词中…",纯音乐的歌只要还在播放就永远
            // 到不了这里,见 PlaybackCoordinator.isCurrentTrackInstrumental 定义处的注释。
            Text(L10n.t("纯音乐"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.currentTrackHasNoLyrics {
            // 搜完了、确实一句都没有。必须排在下面那个"搜索歌词中…"分支前面,否则这首歌
            // 只要还在播,那句"搜索中"就会一直挂着(见 PlaybackCoordinator.currentTrackHasNoLyrics)。
            Text(NoLyricsStatusText.text(hasPlainLyrics: playback.hasPlainLyrics, usesTranscript: playback.currentTrackUsesTranscript, aligning: playback.isAligningTranscript))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.engineNotRunning && playback.isPlayingNow && !playback.hasLyricsContent {
            // 引擎常驻进程一直不在,没人去搜。顺序与判据同 LyricsLineDisplay:排在「暂无歌词」后、「网络连接失败」和
            // 「搜索歌词中…」前(见 15 章决策 115)。
            Text(L10n.t("歌词引擎未运行"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.engineNetworkDown && !playback.hasLyricsContent {
            // 补上——必须排在下面"搜索歌词中…"**前面**,否则永远到不了这里。
            //
            // 断网时引擎查不到任何东西,而"全空不写缓存"的守卫(见引擎的
            // enrich.go)让 hasLyricsContent 永远是 false,于是界面一直显示"搜索歌词中…"
            // —— 那句话在断网状态下永远不会有下文,是彻头彻尾的误导。
            //
            // 排在 currentTrackHasNoLyrics **后面**:那是"查过了,这首歌确实没有",是个
            // 明确结论;而"现在没网"只说明此刻查不了。两个同时成立时前者更有信息量。
            Text(L10n.t("网络连接失败"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if playback.isPlayingNow && !playback.hasLyricsContent {
            // 换到一首还没解析过的新歌,引擎后台搜索通常要几秒——这段空窗期跟"这首
            // 歌确实没有歌词/正在间奏"共用同一个 currentLine==nil,但含义完全不同,不能
            // 都糊成一个♪符号,容易让人以为"这首歌就是没词",见 PlaybackCoordinator.hasLyricsContent
            // 注释。
            Text(L10n.t("搜索歌词中…"))
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.5))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        } else if let window = playback.rawGapWindow {
            // 前奏/间奏,跟歌词窗口同一份「•••」呼吸圆点(LyricsGapDotsView)——**不设门槛**
            // (rawGapWindow,见其头注):悬浮窗没有"沿用上一行"这条退路,哪怕这段静默不到
            // 5s/6s、够不着歌词窗口 gapMarkers() 的标准,这里也要画,不然就是短前奏/短间奏
            // (比长间奏常见得多)时兜底状态机漏判、退回旧的静态「♪」。
            //
            // 描边走 `outline`(圈跟着点的明暗走),别套 lyricsTextStroke:那层按 alpha 阈值抠静态剪影,暗的那颗会描得
            // 跟亮的一样重。
            LyricsGapDotsView(
                startMs: window.startMs, endMs: window.endMs,
                dotSize: playback.mainFontSize * 0.32, spacing: playback.mainFontSize * 0.3,
                color: playback.displayForegroundColor,
                isPlaying: playback.lyricsClockRunning, isVisible: surfaceVisible,
                reduceMotion: reduceMotion, timingEpoch: playback.timingEpoch, rate: playback.playbackRate,
                outline: playback.textStrokeEnabled
                    ? .init(color: NSColor(playback.textStrokeColor), width: playback.textStrokeWidth.inset) : nil
            ) { date in
                (PlaybackCoordinator.shared.anchor?.extrapolatedPositionMs(now: date)
                    ?? PlaybackCoordinator.shared.pausedPositionMs ?? window.startMs)
                    + PlaybackCoordinator.shared.currentLyricsOffsetMs
            }
            .frame(height: playback.mainFontSize * 0.5)
            // 文字行的字顶离行框上沿约 ascender − capHeight,圆点行没有这一截;补上,卡片上沿到第一行的距离
            // 才跟有字时一致(卡片上内边距按文字行定,见 OverlayMetrics.cardTopPadding)。
            .padding(.top, max(0, playback.overlayNSFonts.main.ascender - playback.overlayNSFonts.main.capHeight))
        } else {
            // 兜底:数据层理论上「currentLine==nil 且以上分支都不命中」必然落在
            // rawGapWindow 的覆盖范围内(前奏 index==-1 到最后一句之前的整段时间轴,
            // 不受 GapRule 门槛限制),这里留着只是防真出现口径不一致时不要开天窗
            // ——例如换歌那一拍 rawGapWindow 还没跟上新曲目的极短窗口。
            Text("♪")
                .font(playback.mainFont)
                .foregroundStyle(playback.displayForegroundColor.opacity(0.3))
                .lyricsTextStroke(playback.textStrokeEnabled, width: playback.textStrokeWidth, color: playback.textStrokeColor)
        }
    }

    // 软边渐变算法本体抽到 WordKaraokeGradient(悬浮歌词/歌词窗口共用,见该文件顶部
    // 注释),这里只负责取实际生效的前景色(playback.displayForegroundColor)、算出这个字的当前进度,两者
    // 传给共享算法。
    /// 这一行能不能把罗马音标到每个词底下。要同时满足:用户开了罗马音、这一行确实分出了
    /// 词组——日文靠分词器、中文/粤语靠字数与音节数一一对应,拼不出来
    /// (比如中文/粤语行字数跟音节数对不上)时 wordGroups 为 nil,退回整行罗马音。
    private var usesPerWordRomanization: Bool { rowPlan.perWordRomanization }

    /// 读音 / 译文 / 下一句各自离上一行多远:编辑台拖动中的临时值优先(只有预览那份有,见
    /// `OverlayChromeSource.rowSpacingDraft`),否则用设置里的。
    private var rowSpacing: OverlayRowSpacing.Values { overlayController.rowSpacingDraft ?? playback.rowSpacing }

    /// 逐词读音跟主行之间多出来的距离;这一行没有逐词读音时为 0,改读音间距不白白重画图层行。
    private var perWordReadingGap: CGFloat { usesPerWordRomanization ? rowSpacing.perWordReadingGap : 0 }

    /// 译文那一行顶上的间距。`afterReadings`:紧挨在它上面的是带逐词读音的那一块;读音标在字下方时负值夹到 0
    /// (`OverlayRowSpacing.spacing(_:belowReadings:)`)。`afterRomanizationRow`:紧挨在上面的是整行读音那一行(排在原文下面),同样夹。
    private func translationSpacing(afterReadings: Bool, afterRomanizationRow: Bool = false) -> CGFloat {
        CGFloat(OverlayRowSpacing.spacing(rowSpacing.translation,
                                          belowReadings: afterRomanizationRow ? .below
                                              : afterReadings ? playback.readingPosition : nil))
    }

    /// 「下一句」那一行顶上的间距(不上下交替时):紧跟「•••」、紧跟读音带,或它自己顶上是逐词读音时负值夹到 0
    /// (`OverlayRowSpacing.spacing(nextLine:…)`,见 04 章决策 123)。
    private var nextLineSpacing: CGFloat {
        CGFloat(OverlayRowSpacing.spacing(nextLine: rowSpacing.nextLine, belowIntroDots: line == nil,
                                          belowReadings: nextLineFollowsLineReadings, readingsOnTop: nextLineReadingsOnTop))
    }

    /// 唱着的时候下一句直接接在当前句的读音带下面:没有译文那一行,上面是排在原文下面的整行读音那一行或标在字下方的逐词读音那一块。
    private var nextLineFollowsLineReadings: Bool {
        line != nil && translationRowText == nil
            && (romanizationRowBelow || (usesPerWordRomanization && playback.readingPosition == .below))
    }

    /// 下一句那一行顶上是逐词读音:那一句分得出词组、读音标在字上方。
    private var nextLineReadingsOnTop: Bool {
        upcomingWordGroups != nil && playback.readingPosition == .above
    }

    /// 上下交替时两格译文那一行(真行或占位行)顶上、两格之间的间距,按这一对句子算,不看哪一格是真行、哪一格是占位行
    /// (`OverlayRowSpacing.alternateSlots`)。前奏 / 间奏时「•••」撑在一行歌词高的占位里,不算紧跟圆点。
    private var alternateSpacing: OverlayRowSpacing.AlternateSlotSpacing {
        OverlayRowSpacing.alternateSlots(
            current: .init(perWordReadings: line != nil && usesPerWordRomanization,
                           readingRow: romanizationRowText != nil, translationRow: translationRowText != nil),
            next: .init(perWordReadings: nextLineText != nil && upcomingWordGroups != nil,
                        readingRow: alternateNextRomanization != nil, translationRow: alternateNextTranslation != nil),
            values: rowSpacing, readingPosition: playback.readingPosition)
    }

    /// 换句动画两格之间的间距:下一格里画着「下一句」时同 `nextLineSpacing`,没画时负值夹到 0
    /// (`OverlayRowSpacing.spacing(lineChangeStage:nextLineDrawn:)`)。
    private var lineChangeStageSpacing: CGFloat {
        CGFloat(OverlayRowSpacing.spacing(lineChangeStage: Double(nextLineSpacing), nextLineDrawn: nextRowNow.id != nil))
    }

    /// 当前句那一块带逐词读音,它的译文直接接在下面:中间没有整行读音那一行(不交替时;上下交替走 `alternateSpacing`)。
    private var translationFollowsLineReadings: Bool {
        line != nil && usesPerWordRomanization && romanizationRowText == nil
    }

    /// 前奏 / 间奏时接下来那句带逐词读音,它的译文直接接在下面,中间同样没有读音行。
    private var translationFollowsNextReadings: Bool {
        playback.showNextLinePreview && nextLineText != nil && upcomingWordGroups != nil && romanizationRowText == nil
    }

    /// 前奏 / 间奏「•••」下方那句的整行读音顶上的间距。读音只在「下一句」画着时出现(`OverlayRowPlan`):排在下一句下面时是
    /// 读音那一项;排在上面时它直接接在圆点下面,用「下一句」那一项、负值夹到 0(同 `nextLineSpacing`)。
    private var upcomingRomanizationSpacing: CGFloat {
        romanizationRowAbove ? nextLineSpacing : CGFloat(rowSpacing.romanization)
    }

    /// 前奏 / 间奏「•••」下方那句的译文顶上的间距,同 `translationSpacing`:它上面是下一句,或排在下一句下面的读音那一行。
    private var upcomingTranslationSpacing: CGFloat {
        translationSpacing(afterReadings: translationFollowsNextReadings, afterRomanizationRow: romanizationRowBelow)
    }

    /// 逐字主行的内容身份:当作 `wrapContentSink` 的 owner(见 WrapContentRectSink —— 读热区的一方
    /// 认它判断「这块矩形是不是这一行的」)。必须含**完整**字体身份(family/size/weight 都在 mainFont/
    /// romanizationFont 里)和罗马音开关 —— 这些一变折行就变、之前量出的矩形就作废。填色 / 描边不影响
    /// 排版,刻意不进 key。
    private var overlayLineLayoutKey: AnyHashable {
        AnyHashable(OverlayLineKey(
            text: line?.plainText,
            roma: usesPerWordRomanization,
            mainFont: playback.mainFont,
            romaFont: playback.romanizationFont,
            romaGap: perWordReadingGap,
            overflow: playback.lineOverflow))
    }

    private struct OverlayLineKey: Hashable {
        let text: String?
        let roma: Bool
        let mainFont: Font
        let romaFont: Font
        /// 逐词读音的间距改行高,也算排版身份(`WrapLayout` 按这个 key 缓存子视图尺寸)。
        let romaGap: CGFloat
        /// 长句处理(滚动 / 换行)决定走哪一支:有的支写 sink、有的不写,不带它的话换了模式还读得到上一种模式写的矩形。
        let overflow: OverlayLineOverflow
    }

    /// 下一句预览的排版身份:除了画出来的字,定断点用的主行字体和描边(量列宽时的读音留白)变了也要重排。
    private struct UpcomingBreakKey: Hashable {
        let line: OverlayLineKey
        let breakFont: Font
        let breakRomaFont: Font
        let strokeInset: CGFloat
    }
}

/// 拖动、调宽时框出整张卡片的那圈线:白线带暗边。颜色不跟歌词走 —— 底下是任意桌面壁纸,只有一深一浅叠在一起才在哪种壁纸上
/// 都看得清(编辑台的 `windowEdgeOutline` 同一个道理)。画在卡片边界以内:卡片撑满整扇窗,画到外面会被窗口裁掉。
private struct OverlayGuideFrame: View {
    let cornerRadius: CGFloat
    let dashed: Bool

    private static let line: CGFloat = 1.5
    /// 暗边每侧露出多少。
    static let edge: CGFloat = 1
    static let shade = Color.black.opacity(0.55)

    var body: some View {
        let inset = Self.line / 2 + Self.edge
        let frame = RoundedRectangle(cornerRadius: cornerRadius - inset, style: .continuous).inset(by: inset)
        ZStack {
            // 暗的那条每段两头也各长出 `edge`,把白的一段整个包住。
            frame.stroke(Self.shade, style: StrokeStyle(lineWidth: Self.line + 2 * Self.edge,
                                                        dash: dashed ? [6 + 2 * Self.edge, 4 - 2 * Self.edge] : [],
                                                        dashPhase: Self.edge))
            frame.stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: Self.line, dash: dashed ? [6, 4] : []))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 「调整宽度」时左右两边中间的小把手。只是记号:整条边(`OverlayWidthDrag.edgeBand`)都能拖,把手落在这条带子里。
private struct OverlayWidthHandles: View {
    var body: some View {
        HStack(spacing: 0) {
            handle
            Spacer(minLength: 0)
            handle
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var handle: some View {
        Capsule()
            .fill(Color.white)
            .frame(width: 4, height: 30)
            .padding(OverlayGuideFrame.edge)
            .background(Capsule().fill(OverlayGuideFrame.shade))
    }
}

// 悬浮窗背景透明、文字直接叠在桌面内容上,颜色/内容对不上时容易糊在一起——加一圈描边
// 提高辨识度,是字幕类悬浮显示的常见做法。
//
// 描边参考 katagaki/DJDX(View Modifiers/TextStroke.swift)的做法:content 先
// .blur(radius:) 让字形轮廓往外"胀"开一圈,Canvas 里用 .addFilter(.colorMatrix)
// 把这层模糊的 alpha 通道拉成实心、外沿只留一像素过渡(见 `LyricsTextStrokeMetrics.alphaRamp`),拿这个剪影当 mask 盖一层纯色矩形垫在原始文字
// (不模糊、保留自己的渐变/颜色)下面当描边。这个技术只需要文字的"形状"(alpha 通道),
// 不关心文字本身画的是纯色还是渐变,所以能像阴影一样整体套在 mainLine 外面一次搞定,
// 不需要对每个字分别处理;开销是固定的"整体渲染一遍 + 一次模糊 + 一次透明度拉伸",不随描边
// 粗细变化。备选的"N 个方向各偏移一份内容再叠加"写法更简单,但每多一个方向就多渲染一份
// 完整内容,用在这里(mainLine 是 60fps 逐字填色的热路径)会造成 N 倍重复开销,故未采用。
// maskSource(性能审计落地):剪影 mask 的自定义静态源,nil = 直接用 content
// 本身。静态文本(罗马音/译文/占位符/整行高亮)的 content 本来就不逐帧变,自身当 symbol
// 没有任何浪费;但逐字填色路径的 content 里活跃词的渐变每 tick 都在变 —— content 值一变
// Canvas symbol 就失效,整行位图被二次合成并重跑高斯模糊 + 透明度拉伸,而 mask 只
// 消费 alpha 剪影,剪影在一行存续期内根本不变。那条路径改传一份同排版的纯色副本,
// 描边层就只随换行/字体/宽度变化重建。
/// 歌词描边的外沿参数。换行模式(`OptionalTextStroke`,SwiftUI)和滚动模式
/// (`OverlayScrollingLyricRow`,位图)两条渲染路都读这一份 —— 两边算法相同(剪影模糊后
/// 按透明度拉成实心轮廓),粗细都取 `OverlayTextStrokeWidth` 的同一档,否则两种模式的描边粗细不一样。
enum LyricsTextStrokeMetrics {
    /// 描边外沿 = 模糊剪影透明度 1% 的等值线,在直边上离字边 2.326σ。
    private static let edgeSigmas = 2.326

    /// 模糊剪影的透明度在 `lo...hi` 之间线性拉到 0...1,低于 lo 全透、高于 hi 实心。`width` 是这一档的 σ(点)。
    /// 区间按直边算:以外沿等值线为中心、横跨一个设备像素,所以描边粗细不随比例变,
    /// 外沿有一像素的过渡。别改回单一硬阈值:外沿二值化,1x 屏上是一格一格的锯齿。
    static func alphaRamp(width: CGFloat, scale: CGFloat) -> (lo: Double, hi: Double) {
        let half = Double(0.5 / (width * max(scale, 1)))
        func tail(_ x: Double) -> Double { 0.5 * erfc(x / 2.0.squareRoot()) }
        return (tail(edgeSigmas + half), tail(edgeSigmas - half))
    }
}

private struct OptionalTextStroke<MaskSource: View>: ViewModifier {
    let enabled: Bool
    let color: Color
    let maskSource: MaskSource?
    /// 剪影模糊半径 σ(点),取 `OverlayTextStrokeWidth.points`,跟图层那条同一档。
    private let width: CGFloat
    private let symbolID = "np-lyrics-stroke"
    @Environment(\.displayScale) private var displayScale

    init(enabled: Bool, width: OverlayTextStrokeWidth, color: Color, maskSource: MaskSource?) {
        self.enabled = enabled
        self.width = width.points
        self.color = color
        self.maskSource = maskSource
    }

    func body(content: Content) -> some View {
        if enabled {
            content
                // 模糊会让内容的可见范围往外"胀"出原本的 frame,这里预留出对应的空间,
                // 不然 Canvas 会把胀出来的部分裁掉,描边看起来缺一圈。描边通常只有一两个
                // 点粗,这圈额外留白很小,不会明显改变歌词行之间的间距。
                .padding(width * 2)
                .background(
                    Rectangle()
                        .foregroundStyle(color)
                        .mask {
                            // 浮点画布:外沿那段透明度只有百分之几,8 位存储只剩几级,过渡又成台阶。
                            Canvas(colorMode: .linear) { context, size in
                                context.addFilter(.colorMatrix(Self.alphaRampMatrix(width: width, scale: displayScale)))
                                context.drawLayer { ctx in
                                    if let resolved = context.resolveSymbol(id: symbolID) {
                                        ctx.draw(resolved, at: CGPoint(x: size.width / 2, y: size.height / 2))
                                    }
                                }
                            } symbols: {
                                // 这里的 .padding 必须跟上面 content 那道**一模一样**。
                                //
                                // Canvas 把剪影按居中绘制,只有"剪影与 content 在 canvas 里
                                // 占据同一块矩形"时才逐点对齐。content 是 `.padding(width*2)`
                                // 之后才被 background 包住的,所以 canvas 的尺寸 = 正文 + 这圈
                                // padding;而 symbols 拿到的提议宽度是 canvas 的**整宽**。
                                //
                                // 对普通 Text 无所谓 —— 它按自然宽度收缩,剪影比 canvas 窄一圈
                                // padding,居中绘制正好补回来。但逐字行是 WrapLayout,它**撑满
                                // 被提议的宽度**:content 撑满的是 padding 内的宽度、剪影撑满的
                                // 是 canvas 整宽,两者相差正好一圈 padding。
                                //
                                // 居中对齐时(非对唱歌)两边各差一半、正好抵消,看不出来;一旦
                                // 按 leading/trailing 靠边(对唱歌的左右声部),文字就分别贴在
                                // 各自矩形的边上 —— 偏移 width*2,比描边本身还宽,
                                // 于是整圈描边甩到一侧。
                                symbolSource(content: content)
                                    .padding(width * 2)
                                    .tag(symbolID)
                                    .blur(radius: width)
                            }
                        }
                )
        } else {
            content
        }
    }

    /// 只看 alpha 的 mask:透明度按 `LyricsTextStrokeMetrics.alphaRamp` 线性拉伸。
    private static func alphaRampMatrix(width: CGFloat, scale: CGFloat) -> ColorMatrix {
        let ramp = LyricsTextStrokeMetrics.alphaRamp(width: width, scale: scale)
        let k = 1 / (ramp.hi - ramp.lo)
        var m = ColorMatrix()
        m.a4 = Float(k)
        m.a5 = Float(-ramp.lo * k)
        return m
    }

    // 剪影源:有静态副本用副本,没有就用 content 本身。副本跟 content 同排版同字体,
    // 自然尺寸一致,Canvas 居中绘制后跟被描边的内容逐点对齐。
    @ViewBuilder
    private func symbolSource(content: Content) -> some View {
        if let maskSource {
            maskSource
        } else {
            content
        }
    }
}

/// 歌词文字的描边,外加彩虹:开着彩虹时内容只当蒙版(`rainbowFill`),描边的剪影另拿一份内容本身画
/// (剪影画不出彩虹底下那块 AppKit 视图)。没开彩虹时就是 `lyricsTextStroke`。
struct LyricStrokeRainbow: ViewModifier {
    let rainbow: Bool
    let flowing: Bool
    let strokeEnabled: Bool
    let strokeWidth: OverlayTextStrokeWidth
    let strokeColor: Color

    func body(content: Content) -> some View {
        if rainbow {
            content
                .rainbowFill(true, flowing: flowing)
                .lyricsTextStroke(strokeEnabled, width: strokeWidth, color: strokeColor) { content }
        } else {
            content.lyricsTextStroke(strokeEnabled, width: strokeWidth, color: strokeColor)
        }
    }
}

// internal(而不是 private):设置页顶部的实时预览要用同一个描边实现渲染同一段歌词 ——
// 预览和真窗口各写一份描边最终一定会漂,而描边是这一页最难凭想象判断效果的一项。
extension View {
    func lyricsTextStroke(_ enabled: Bool, width: OverlayTextStrokeWidth, color: Color) -> some View {
        modifier(OptionalTextStroke<EmptyView>(enabled: enabled, width: width, color: color, maskSource: nil))
    }

    /// 带静态剪影源的版本,给逐字填色这类 content 逐帧变化的热路径用 —— 见
    /// OptionalTextStroke 顶部 maskSource 的注释。
    func lyricsTextStroke<M: View>(
        _ enabled: Bool, width: OverlayTextStrokeWidth, color: Color, @ViewBuilder maskSource: () -> M
    ) -> some View {
        modifier(OptionalTextStroke(enabled: enabled, width: width, color: color, maskSource: maskSource()))
    }

    /// 悬浮窗控制胶囊的材质(液态玻璃 + 纯色兜底):
    /// 有液态玻璃的系统(macOS 26+)用 `.glassEffect`,没有就退回纯色深底胶囊——跟
    /// SettingsDesignSystem.swift 的 `settingsCardBackground` 同一个取舍(`#available`
    /// 门控,旧系统不模拟液态玻璃)。`playbackControls`/`unlockPill`
    /// 共用这一份实现——视觉上是"同一片材质"在两种内容之间切换,不能各自写一份、观感对不上。
    ///
    /// 两个分支都补一条发丝描边,理由跟 `settingsCardBackground` 那条一致、而且更必要:
    /// 液态玻璃的可见度完全取决于它背后有什么,而这个胶囊背后是**任意桌面壁纸**(比设置页
    /// 卡片背后固定的系统窗口背景变化更大得多),描边是"胶囊边界一定看得见"的唯一保证。
    ///
    /// 颜色:`palette` 为 nil 时图标是白的,而这扇窗常年叠在任意桌面内容之上,所以玻璃上面另叠一层半透明黑
    /// (`overlayCapsuleShade`)、玻璃本身固定用深色那一档,亮壁纸上白图标才读得清;跟随歌词主题时叠的那层和玻璃的深浅
    /// 换成 `palette` 的。别改回 `Glass.tint(...)`:
    /// 悬浮窗永远不是激活外观,系统在失焦那一档里不画 tint,浅色桌面上会变成浅灰底配白图标(见 04 章决策 137)。
    /// 不用 `.interactive()`——这扇
    /// 窗口常年 `ignoresMouseEvents`,SwiftUI 收不到真实的指针/点击事件,interactive
    /// 玻璃的悬停/按压响应永远不会触发,加了只是死代码。
    ///
    /// `visible` 不是"要不要好看"的开关,是**正确性**要求:
    /// 玻璃这一层**必须跟着可见性一起关掉**,不能只靠调用方在外面套 `.opacity(0)` 把它藏起来。
    /// `GlassEffectContainer` 会把它内部**所有**带 `.glassEffect` 的子树收拢进容器自己那一趟
    /// 玻璃渲染里(容器存在的意义就是让多块玻璃共享采样、靠近时互相融合),而容器和玻璃视图
    /// **之间**那一层 `.opacity` 在这趟渲染里不生效 —— 连玻璃托着的内容(这排图标)一起原样
    /// 画出来。真悬浮窗没有容器;而设置页的编辑台渲染的是同一份视图,`SettingsPage` 又把整页内容
    /// 包在 `SettingsGlassContainer` 里(见 SettingsDesignSystem),只靠 `.opacity(0)` 的话预览里会
    /// 凭空多出一排点不动的播放控制按钮。复现与证据见 04 章「编辑台改造记录」第九步。
    ///
    /// 只有**玻璃那一档**需要这个参数。纯色兜底那一档(旧系统)不进任何玻璃容器,外面
    /// 那句 `.opacity(0)` 本来就藏得住它。
    ///
    /// (`glassEffect(_:in:isEnabled:)` 这台机器的 SDK 上没有,只能用分支;代价是切换那一下
    /// 玻璃层换了视图身份 —— 落在 body 那条 `.animation(_:value: controlsVisible)` 的事务里,
    /// SwiftUI 给它默认的淡入淡出,跟图标那半边同一档时长,观感上仍是一起淡进淡出。)
    @ViewBuilder
    func overlayCapsuleBackground(visible: Bool = true, palette: OverlayToolbarPalette? = nil) -> some View {
        let shape = Capsule()
        if #available(macOS 26.0, *) {
            if visible {
                background(palette?.plateColor ?? overlayCapsuleShade, in: shape)
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.strokeBorder((palette?.edgeColor ?? .white).opacity(0.12), lineWidth: 0.5))
                    .environment(\.colorScheme, palette?.plateIsLight == true ? .light : .dark)
            } else {
                // 不套玻璃 = 不被玻璃容器收走,外面那句 .opacity(0) 才藏得住这块胶囊。
                // 玻璃和描边都不参与布局,省掉它们不改变槽位尺寸,歌词位置照旧不跳。
                self
            }
        } else {
            background(palette?.plateColor ?? .black.opacity(0.55), in: shape)
                .overlay(shape.strokeBorder((palette?.edgeColor ?? .white).opacity(0.1), lineWidth: 1))
        }
    }
}

/// 控制胶囊玻璃上叠的那层黑:纯白桌面上白图标对底板的对比度约 6(不叠是 1.3)。
private let overlayCapsuleShade = Color.black.opacity(0.45)

private extension OverlayToolbarPalette {
    var iconColor: Color { icon.color }
    var heartColor: Color { heart.color }
    var plateColor: Color { plate.color.opacity(plateAlpha) }
    var edgeColor: Color { plateIsLight ? .black : .white }
}

private extension OverlayToolbarPalette.RGB {
    init(_ color: Color) {
        let c = NSColor(color).sRGBOrWhite
        self.init(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

private extension Color {
    var srgbAlpha: Double { Double(NSColor(self).sRGBOrWhite.alphaComponent) }
}
/// 点亮的「喜欢」。写死色值,不用 `Color.red`:系统红在玻璃上会跟着背后的亮度变,浅色桌面上发粉。
private let overlayHeartRed = Color(.sRGB, red: 1, green: 0.3, blue: 0.26)

/// 歌词**文字**实际占据的矩形(悬浮窗坐标空间),多行/多元素取并集。
///
/// 接不接住点击、控制排出不出来、背景透明时「悬停时淡化」都按它判:不能拿整个窗口矩形当判据,窗口比文字大得多
/// —— 上下有卡片内边距和播放控制槽位、左右是 WrapLayout 撑满留下的空白,指针在歌词附近就会触发。
///
/// reduce 必须**合并**、且跳过零矩形:树里没设过这个 key 的分支(测高度那些 Color.clear)
/// 会贡献 .zero,覆盖式写法会把真实矩形冲掉 —— 同 ControlRectsPreferenceKey 那个坑。
private struct LyricsTextRectPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        guard next != .zero, next.width > 0, next.height > 0 else { return }
        value = value == .zero ? next : value.union(next)
    }
}

/// 歌词卡片(背景那块圆角矩形)的范围。reduce 跳过零矩形,理由同 LyricsTextRectPreferenceKey。
private struct OverlayCardRectPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

/// 悬浮歌词卡片里的几行。设置页编辑台按它划可点区域(`OverlayEditorStage.cardHotspots`)。
/// `card` 是整张歌词卡片(背景那块圆角),编辑台照它画系统窗口投影和边线。
enum OverlayContentRow: Hashable {
    case main, romanization, translation, nextLine, card
}

// MARK: - 换句动画的几个件

/// 下一句逐词列里一组的字。`cellHeight` 不是 nil 时字那一格定高、字贴格顶(读音标在字下方时,见
/// `OverlayRowLayout.upcomingReadingCell`)。单独成一个视图:这串修饰直接写进 `upcomingGroupColumns` 时,
/// Swift 6.4 推不出 `LyricsOverlayView.body` 的不透明类型(报「defines the opaque type in terms of itself」)。
private struct UpcomingGroupText: View {
    let text: String
    let typesetting: String
    let font: Font
    let color: Color
    let cellHeight: CGFloat?

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lyricTypesetting(typesetting)
            .frame(height: cellHeight, alignment: .top)
    }
}

/// 某一拍下一句那一行:编号(没显示为 nil)和字号相对主句的比例。
private struct OverlayLineChangeNextRow: Equatable {
    var id: String?
    var scale: CGFloat
}

/// 换句动画舞台里一格的根。各行量文字矩形用的命名坐标空间在这里重新定义(不跨托管视图);量到的矩形在这里接住、
/// 清零(偏好会冒到外层,坐标却是格子自己的),交给 `OverlayLineChangeReports` 换算。
private struct OverlayLineChangeSlotRoot<Content: View>: View {
    let slot: String
    let coordinateSpace: String
    let rowSpace: String?
    let reports: OverlayLineChangeReports
    let content: Content

    var body: some View {
        content
            .coordinateSpace(name: coordinateSpace)
            .modifier(OptionalCoordinateSpace(name: rowSpace))
            .onPreferenceChange(LyricsTextRectPreferenceKey.self) { [reports, slot] rect in
                MainActor.assumeIsolated { reports.setText(rect, slot: slot) }
            }
            .onPreferenceChange(ContentRowRectsPreferenceKey.self) { [reports, slot] rows in
                MainActor.assumeIsolated { reports.setRows(rows, slot: slot) }
            }
            .transformPreference(LyricsTextRectPreferenceKey.self) { $0 = .zero }
            .transformPreference(ContentRowRectsPreferenceKey.self) { $0 = [:] }
    }
}

/// 把舞台里各行的矩形按舞台在外层的位置换算后发出,跟卡片里别的行合在一起(见 `OverlayLineChangeReports`)。
private struct OverlayLineChangeReportEmitter: View {
    @ObservedObject var reports: OverlayLineChangeReports
    let coordinateSpace: String
    let rowSpace: String?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(coordinateSpace)).origin
            let text = reports.textRect
            let rowOrigin = rowSpace.map { proxy.frame(in: .named($0)).origin }
            Color.clear
                .preference(key: LyricsTextRectPreferenceKey.self,
                            value: text == .zero ? .zero : text.offsetBy(dx: origin.x, dy: origin.y))
                .preference(key: ContentRowRectsPreferenceKey.self,
                            value: rowOrigin.map { o in reports.rowRects.mapValues { $0.offsetBy(dx: o.x, dy: o.y) } } ?? [:])
        }
    }
}

/// 名字非 nil 时定义这个命名坐标空间,nil 时原样返回。
private struct OptionalCoordinateSpace: ViewModifier {
    let name: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let name {
            content.coordinateSpace(name: name)
        } else {
            content
        }
    }
}

/// 各行矩形的表。reduce 必须合并、不能覆盖:别的分支贡献的默认值(空表)会把已经量到的冲掉,
/// 同下面 ContentHeightPreferenceKey 那条。
private struct ContentRowRectsPreferenceKey: PreferenceKey {
    static let defaultValue: [OverlayContentRow: CGRect] = [:]
    static func reduce(value: inout [OverlayContentRow: CGRect], nextValue: () -> [OverlayContentRow: CGRect]) {
        value.merge(nextValue()) { $0.union($1) }
    }
}

private extension View {
    /// 把这一行的矩形报到 `space` 那个命名坐标空间里;`space` 为 nil 时原样返回、什么都不挂。
    @ViewBuilder
    func reportsContentRow(_ row: OverlayContentRow, in space: String?) -> some View {
        if let space {
            background(GeometryReader { proxy in
                Color.clear.preference(key: ContentRowRectsPreferenceKey.self,
                                       value: [row: proxy.frame(in: .named(space))])
            })
        } else {
            self
        }
    }
}

/// 这次渲染需要多高(按钮槽位 + 歌词卡片)。真窗口拿它调窗高(updateHeight),编辑台拿它
/// 定卡高(OverlayEditorStage.cardHeight)。
///
/// reduce 必须取**最大值**,不能无脑 `value = nextValue()` —— 跟
/// `ControlsFramePreferenceKey` / `ControlRectsPreferenceKey` 是同一个坑:
/// 全树只有一处真的设过这个 key(body 里那个测高度的 `GeometryReader`),**其余每一个分支都在
/// 贡献 `defaultValue`(0)**;覆盖式写法的结果取决于"谁排在最后",一旦 0 排在后面,真实
/// 高度就被冲掉,消费方收到的恒为 0(`GeometryReader` 量到 206.2,`onPreferenceChange` 收到 0.0)。
/// 编辑台的后果最刺眼:卡高被 `max(120, ceil(0))` 摁在 120pt 的地板上,`.clipped()` 把译文
/// 和下一句预览整个裁掉,看起来就像"编辑台不画译文"。探针进程里 onPreferenceChange 恒收到 0
/// 也是这个原因,别当成精简启动路径带来的环境噪声。
///
/// 取 max 而不是"跳过零值再覆盖":本 key 只有一个写入方,`max` 与"那唯一一次写入的值"恒等
/// (其余分支都是 0),内容变矮时也照样报得下去(每一趟布局都从 defaultValue 重新归约,
/// 不会记住上一趟的旧值)。
private struct ContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 每个按钮各自的矩形。
///
/// reduce 必须**合并**、而且**跳过零矩形**,不能无脑 value = nextValue():
/// 树里没设过这个 key 的分支(外层测高度的 background 里那个 Color.clear)会贡献
/// defaultValue,覆盖式写法会把真实矩形冲掉 —— 同 ControlsFramePreferenceKey。
private struct ControlRectsPreferenceKey: PreferenceKey {
    static let defaultValue: [OverlayControlID: CGRect] = [:]
    static func reduce(value: inout [OverlayControlID: CGRect],
                       nextValue: () -> [OverlayControlID: CGRect]) {
        for (id, rect) in nextValue() where rect != .zero { value[id] = rect }
    }
}

private struct ControlsFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    // 保留最后一个**非零**报告,而不是无脑 value = nextValue()。树里没设过这个 key 的分支
    // (比如外层测高度的 background 里那个 Color.clear)会贡献 defaultValue(.zero),覆盖式
    // 写法下它排在后面就会把真正报上来的矩形冲掉。
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// WrapLayout 排完之后文字**真正占据**的那块矩形,相对它自己 bounds 的原点。
///
/// 为什么要它、为什么是引用类型:「鼠标划过歌词才让开」需要知道文字的真实范围,而
/// WrapLayout 的布局尺寸是**撑满整宽**的(对唱左右对齐要靠这个)。Layout 协议里没法写
/// PreferenceKey,而给逐字行的每个字挂 GeometryReader 会把几何依赖拖进 60fps 填色热路径
/// (同类的坑见 07 章决策 0)。所以走一个纯引用的旁路:布局阶段写进来,AppKit 侧的鼠标事件
/// 处理直接读 —— 不经过 SwiftUI 的渲染循环,零重建成本。
final class WrapContentRectSink {
    /// 相对 WrapLayout bounds 原点的矩形。`.zero` = 还没排过 / 没有内容。
    var rect: CGRect = .zero
    /// 这块矩形是**哪一行**排出来的(WrapLayout 的 `contentKey`)。
    ///
    /// 没有它就会读到**上一行的残值**:间奏时主行换成
    /// `Text("♪")`(以及行级歌词、「暂无歌词」这些状态文案),**整条分支压根不经过 WrapLayout**
    /// —— 没人写 sink,而 `reportingMainLineRect` 照读不误,于是上报出"♪ 的位置 + 上一句歌词
    /// 的宽高"那么一块矩形,往右糊出一大片。`.zero` 守卫拦不住:一首逐字歌只要排过一行,
    /// sink 就再也回不到 `.zero` 了。
    ///
    /// 读取方比对 owner 而不是各自再判一次"这一行走不走 WrapLayout":那种写法要在两处保持
    /// 同步,分支结构一改就会悄悄长歪 —— 让 sink 自己带身份,读取方问的是"这块矩形是不是
    /// 我这一行的",一处判据,不会漂。
    var owner: AnyHashable?
}

/// 自动换行布局(SwiftUI Layout 协议)。逐字歌词一个字一个 Text 排成一排,HStack(spacing: 0)
/// 从不换行,宽度不够时会把每个子 Text 压缩到自己装不下、表现成省略号;这个布局一行装不下
/// 下一个字就另起一行,每一行按 `rowAlignment` 整体对齐。刻意不处理"单个字本身就比一整行
/// 还宽"这种极端情况——真实歌词数据里几乎不会出现,出现了也就是这一"行"单独超宽,不做防御性拆分。
/// 纯几何计算、不依赖这个文件里的其它状态,歌词窗口、歌词管理也复用它。
struct WrapLayout: Layout {
    // 换行/对齐的几何计算全在 WrapLayoutMath(LyrimuseCore)里,selftest 够得到;这里只剩
    // Layout 协议的壳:量尺寸、缓存、把算好的坐标交给 SwiftUI 去 place。
    typealias RowAlignment = WrapLayoutMath.RowAlignment

    var horizontalSpacing: CGFloat = 0
    var verticalSpacing: CGFloat = 2
    var rowAlignment: RowAlignment = .center
    /// 内容身份 key:调用方把**一切影响子视图固有尺寸**的输入
    /// (行文本身份 + 完整字体身份 family/size/weight + 罗马音开关)拼成一个 Hashable
    /// 传进来 —— key 和子视图数量都没变,updateCache 就跳过整行重新测宽。nil = 关闭守卫、
    /// 每回合全量重测,冷调用点不必传。
    /// 漏掉一个影响尺寸的输入 = 拿陈旧尺寸错误换行,宁可多进 key 也别少。
    var contentKey: AnyHashable? = nil
    /// 可选:把"文字实际占据的矩形"写到这里,给鼠标命中判定用(见 WrapContentRectSink)。
    /// 不传就完全不参与,布局行为逐位不变。
    var contentRectSink: WrapContentRectSink? = nil
    /// 每个子视图前面能不能断行(见 `WrapLayoutMath.rows` 的 breakBefore)。nil = 处处能断。
    /// 由文本决定,文本已经在 contentKey 里,所以不另进缓存 key。
    var breakBefore: [Bool]? = nil
    /// 每个子视图末尾空白的宽,行内对齐时扣掉每行最后一项的那一截(见 `WrapLayoutMath.placements` 的 trailingSpaces)。
    var trailingSpaceWidths: [CGFloat]? = nil
    /// 非 nil = 在哪儿换行按这组宽度定,不按子视图自己的尺寸(下一句预览按开唱后主行的字宽断,
    /// 见 `WrapLayoutMath.rows(sizes:breakWidths:…)`)。影响它的输入(主行字体等)调用方要放进 contentKey。
    var breakWidths: [CGFloat]? = nil
    /// 同一折行的子视图按首行文字基线对齐(`WrapLayoutMath.placements` 的 ascents),不按各自的高竖直居中。
    /// 只给一个字一个 `Text` 的歌词行开:没有文字的子视图(按钮、色块)基线落在底边,开了会错位。
    var alignsTextBaselines = false

    // 量一次子视图尺寸就存住,别每次调用都重量一遍。
    //
    // 逐字填色由 TimelineView 按渲染帧频驱动(60~120Hz)时,如果每次 sizeThatFits/placeSubviews
    // 都 `subviews.map { $0.sizeThatFits(.unspecified) }` 把整行每个字重新测一遍,SwiftUI 一个布局
    // 回合里本来就会多次询问尺寸,再乘以帧率,就是一秒几千次文字排版(sample 里主线程 90%+ 在
    // NSHostingView.layout,栈顶就是这个 Layout 的 sizeThatFits)。
    //
    // SwiftUI 在子视图值更新(逐 tick 的渐变变化)时同样回调 updateCache,只在"子视图集合真的变了"
    // 时重建缓存挡不住,所以加 contentKey 守卫:key/数量都没变就直接复用,rows(换行分组)也一起缓存。
    struct Cache {
        var sizes: [CGSize]
        /// 各子视图顶到首行文字基线的距离;`alignsTextBaselines` 关着时为 nil。
        var ascents: [CGFloat]?
        var contentKey: AnyHashable?
        var subviewCount: Int
        // rows 缓存:随 sizes 重测**必须**同步失效(sizes 新 rows 旧会摆放越界/重叠),
        // key 是 (maxWidth, horizontalSpacing)——placeSubviews 的 bounds.width 偶尔不等于
        // 最后一次提案宽度,miss 了重算就是,安全。
        var rows: [WrapLayoutMath.Row]?
        var rowsWidth: CGFloat = .nan
        var rowsSpacing: CGFloat = .nan
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) }, ascents: measuredAscents(subviews),
              contentKey: contentKey, subviewCount: subviews.count)
    }

    private func measuredAscents(_ subviews: Subviews) -> [CGFloat]? {
        guard alignsTextBaselines else { return nil }
        return subviews.map { $0.dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline] }
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if let key = contentKey, key == cache.contentKey, subviews.count == cache.subviewCount {
            return // 内容身份没变:字体/文本都没变,尺寸和 rows 缓存照用
        }
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        cache.ascents = measuredAscents(subviews)
        cache.contentKey = contentKey
        cache.subviewCount = subviews.count
        cache.rows = nil
        cache.rowsWidth = .nan
        cache.rowsSpacing = .nan
    }

    private func cachedRows(_ cache: inout Cache, maxWidth: CGFloat) -> [WrapLayoutMath.Row] {
        if let rows = cache.rows, cache.rowsWidth == maxWidth, cache.rowsSpacing == horizontalSpacing {
            return rows
        }
        var rows = breakWidths.map {
            WrapLayoutMath.rows(sizes: cache.sizes, breakWidths: $0, maxWidth: maxWidth,
                                horizontalSpacing: horizontalSpacing, breakBefore: breakBefore)
        } ?? WrapLayoutMath.rows(
            sizes: cache.sizes, maxWidth: maxWidth, horizontalSpacing: horizontalSpacing,
            breakBefore: breakBefore)
        if let ascents = cache.ascents { rows = WrapLayoutMath.baselineRows(rows, sizes: cache.sizes, ascents: ascents) }
        cache.rows = rows
        cache.rowsWidth = maxWidth
        cache.rowsSpacing = horizontalSpacing
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let maxWidth = proposal.width, maxWidth.isFinite else {
            // 没有宽度限制 = 在问"你不换行的话要多宽"。铺成一行如实作答 ——
            // `DuetStageInsetLayout` 正是拿这一支量自然宽、决定两侧留白让多少
            // (有限提案那一支恒等于提案宽,量不出内容自己有多宽)。
            return WrapLayoutMath.unconstrainedSize(
                sizes: cache.sizes, horizontalSpacing: horizontalSpacing)
        }
        return WrapLayoutMath.totalSize(
            rows: cachedRows(&cache, maxWidth: maxWidth),
            maxWidth: maxWidth, verticalSpacing: verticalSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let rows = cachedRows(&cache, maxWidth: bounds.width)
        if let sink = contentRectSink {
            // 记的是**相对 bounds 原点**的矩形:bounds 的绝对位置取决于父容器,而调用方
            // (LyricsOverlayView)另有一条 GeometryReader 报 WrapLayout 自己在悬浮窗坐标
            // 空间里的位置,两者在控制器侧相加。
            let local = WrapLayoutMath.contentBounds(
                rows: rows, bounds: CGRect(origin: .zero, size: bounds.size),
                verticalSpacing: verticalSpacing, rowAlignment: rowAlignment)
            sink.rect = local
            // 跟矩形一起写,缺一不可 —— 只更新 rect 会让 owner 停在上一行,等于没有守卫。
            sink.owner = contentKey
        }
        for p in WrapLayoutMath.placements(
            rows: rows,
            sizes: cache.sizes, bounds: bounds,
            horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing,
            rowAlignment: rowAlignment, trailingSpaces: trailingSpaceWidths, ascents: cache.ascents)
        {
            subviews[p.index].place(
                at: p.origin, anchor: .topLeading, proposal: ProposedViewSize(p.size))
        }
    }
}

/// 把宽度提案按比例收窄再交给唯一的子视图,报子视图自己的尺寸。下一句预览只有整行文字时用:
/// 小字号在收窄后的宽度里折行,断点跟开唱后主字号在整宽里折的一致(04 章决策 84)。
/// 收多少看 `OverlayCardGeometry.previewBreakWidth`(主字号放得下就不收,描边预留不跟着缩)。
struct ScaledWidthProposal: Layout {
    var ratio: CGFloat
    var inset: CGFloat = 0
    var unscaledWidth: CGFloat? = nil

    private func narrowed(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let width = proposal.width, width.isFinite else { return proposal }
        return ProposedViewSize(width: OverlayCardGeometry.previewBreakWidth(
            width: width, ratio: ratio, inset: inset, unscaledWidth: unscaledWidth), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(narrowed(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: narrowed(proposal))
    }
}

/// 「拒绝」抖动:水平位移 = amplitude · sin(2π · cycles · travel)。`travel` 每次 +1
/// (整数),sin 在整数处恰为 0,所以静止位精确归零、不会累积出半像素偏移;动画过程中走完
/// `cycles` 个完整周期。纯 GeometryEffect 位移,不参与布局 —— 上报给控制器的热区矩形和内容高度
/// 都不受影响(它们量的是布局,不是投影)。
private struct OverlayRejectShake: GeometryEffect {
    var travel: CGFloat
    var amplitude: CGFloat = 7
    var cycles: CGFloat = 3

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let x = amplitude * sin(travel * .pi * 2 * cycles)
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

// MARK: - 「长句处理」的两个排版件

extension View {
    /// 一行放不下时这一行怎么量自己:
    /// - 换行:`fixedSize(horizontal: false, vertical: true)` —— 横向接受外部提案(于是会折行)、
    ///   纵向如实撑高不被裁。
    /// - 滚动:钉成一行、两轴都按自然尺寸报 —— 跑马灯靠这个自然宽度判断有没有溢出,
    ///   让外部提案把它压窄的话它会永远"装得下"、一格都不滚。
    @ViewBuilder
    func overlayLineFit(_ overflow: OverlayLineOverflow) -> some View {
        switch overflow {
        case .wrap: fixedSize(horizontal: false, vertical: true)
        case .scroll: lineLimit(1).fixedSize()
        }
    }

    /// 「长句处理 = 滚动」时把这一行套进跑马灯;换行模式原样返回、一个修饰符都不多套(默认档的
    /// 排版必须逐像素不变)。
    /// `height` 必须给(取 `OverlayPlayback.scrollRowHeight`):`MarqueeText` 外壳没有固有高度。
    @ViewBuilder
    func overlayScroll(_ on: Bool, id: AnyHashable, alignment: Alignment,
                       height: CGFloat) -> some View {
        if on {
            // loops: false —— 歌词行滚到底就停在句尾,等换句(id 变)才归零。
            MarqueeText(id: id, restingAlignment: alignment, loops: false) { self }
                .frame(height: height)
        } else {
            self
        }
    }
}

/// 悬浮歌词控制排按钮的悬浮提示气泡,见 `LyricsOverlayView.controlTooltipOverlay`。
private struct ControlTooltipOverlay: ViewModifier {
    let candidate: OverlayControlID?
    let text: String?
    @Binding var shown: OverlayControlID?
    @Binding var size: CGSize
    /// true = 弹在按钮下方(控制排在卡片上方时)。
    let below: Bool
    let reduceMotion: Bool

    private static let initialDelayMs = 150
    private static let gap: CGFloat = 5
    /// 还没量到时的估算高度(11pt 字 + 上下各 3pt)。
    private static let fallbackHeight: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(ControlRectsPreferenceKey.self) { rects in
                GeometryReader { proxy in
                    if let shown, shown == candidate, let text, let rect = rects[shown] {
                        let half = size.width / 2
                        let height = size.height > 0 ? size.height : Self.fallbackHeight
                        Text(text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.78)))
                            .fixedSize()
                            .background(GeometryReader { g in
                                Color.clear.preference(key: ControlTooltipSizeKey.self, value: g.size)
                            })
                            .position(
                                x: min(max(rect.midX, half), max(half, proxy.size.width - half)),
                                y: below ? rect.maxY + Self.gap + height / 2 : rect.minY - Self.gap - height / 2)
                    }
                }
                .onPreferenceChange(ControlTooltipSizeKey.self) { size = $0 }
                .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: shown)
            .task(id: candidate) {
                guard let candidate else {
                    shown = nil
                    return
                }
                if shown == nil {
                    try? await Task.sleep(for: .milliseconds(Self.initialDelayMs))
                    if Task.isCancelled { return }
                }
                shown = candidate
            }
    }
}

/// 提示气泡量出来的尺寸,只给 `ControlTooltipOverlay` 夹边用。
private struct ControlTooltipSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}
