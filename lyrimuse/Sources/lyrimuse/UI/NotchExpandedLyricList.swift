import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 灵动岛展开态的多行歌词(「多行歌词」,05 章决策 90):歌词窗口那套图层列表(`LyricsLayerList`),逐字填色、换句滚动、
/// 间奏「•••」都是装给 Core Animation 的动画,主线程只在换句那一刻装一次。换成灵动岛的字体族、粗细、强调色和对齐方式,
/// 当前句沿用收起时的主行字号，未唱句用副行字号。按主行预留每一格，换句时不用重新折行。
///
/// 点一句跳到那一句(同歌词窗口,减回歌词偏移),指针停在哪句哪句变亮;播放器不能挪进度时(`acceptsSeek`)只看不点。
/// 鼠标由这一层的 SwiftUI 接住、再按位置问列表是哪一行:卡片同一个宿主视图里有 SwiftUI 交互视图(悬停判定、按钮),
/// 里面的 AppKit 列表收不到点击和悬停,所以列表本身 `interactive: false`,滚轮照旧归触控板手势。不做景深模糊:小字号的字
/// 一模糊就糊成一片。所在那一层看不见时(没展开、窗口藏着)按 `notchCardLayerActive` 停表。
///
/// 瞬态横幅(`NotchTransientCenter`)只占最下面一行,别的行照画、不重排(`bottomCover`,05 章决策 235)。展开且显示列表时别处都接不住
/// 横幅,这一格必须接。
///
/// 订阅挂在自己的 `NotchLyricListFeed` 上:换句只失效这一块,不打醒整卡(同 `NotchPlayback` 那条纪律)。
struct NotchExpandedLyricList: View {
    let tint: Color
    /// 横幅的颜色:跟别处的横幅同一个(强调色),不跟歌词字的自定义颜色。
    let bannerTint: Color
    @StateObject private var feed: NotchLyricListFeed

    /// `settings` 同 `NotchPlayback`:不给读 `AppSettings.shared`,给了跟着它发的那份(编辑台预览)。
    /// `gate` 同 `NotchPlayback`:灵动岛收起时换句不再重算这张列表。
    init(tint: Color, bannerTint: Color, gate: SurfaceFeedGate? = nil, settings: AnyPublisher<AppSettings, Never>? = nil) {
        self.tint = tint
        self.bannerTint = bannerTint
        _feed = StateObject(wrappedValue: NotchLyricListFeed(gate: gate, settings: settings))
    }
    @State private var listHandle = LyricsLayerListHandle()
    @Environment(\.notchCardLayerActive) private var layerActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    /// 歌词这一列离卡片左右边的距离,同展开区别的几块的 16pt。
    private static let horizontalInset: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            LyricsLayerList(
                spec: spec(width: proxy.size.width),
                nowMs: { PlaybackCoordinator.shared.lyricsTimelineMs() },
                // 鼠标点按由上面那层接(见 `interactive`),这条只给读屏用。
                onTapLine: { seek(toLine: $0) },
                canTapLines: { PlaybackCoordinator.shared.acceptsSeek },
                interactive: false,
                minimumEdgePadding: 0,
                placement: placement(height: proxy.size.height),
                bottomCover: feed.bannerShowing ? bannerRow(height: proxy.size.height).cover : 0,
                handle: listHandle)
        }
        .overlay {
            if PlaybackCoordinator.shared.acceptsSeek || feed.credit != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): listHandle.view?.hoverLine(at: point)
                        case .ended: listHandle.view?.hoverLine(at: nil)
                        }
                    }
                    .gesture(SpatialTapGesture().onEnded { value in
                        if let url = listHandle.view?.creditLink(at: value.location) {
                            LyricsSourceLinkOpener.open(url)
                            return
                        }
                        guard let index = listHandle.view?.lineIndex(at: value.location) else { return }
                        seek(toLine: index)
                    })
                    // 这一层撤掉时(换到不能挪进度的播放器)收不到「指针离开」,自己把点亮的那句放掉。
                    .onDisappear { listHandle.view?.hoverLine(at: nil) }
                    // 只接鼠标、没有内容;各句读屏由列表自己给。
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            GeometryReader { proxy in
                let row = bannerRow(height: proxy.size.height)
                NotchTransientBannerLayer(tint: bannerTint, inset: NotchMetrics.lyricRowInset(expanded: true))
                    .frame(width: proxy.size.width, height: row.rowHeight)
                    .padding(.bottom, row.bottomInset)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private func bannerRow(height: CGFloat) -> NotchExpandedMetrics.LyricListBannerRow {
        NotchExpandedMetrics.lyricListBannerRow(height: height, secondaryRow: feed.showsSecondaryRow, text: feed.textMetrics)
    }

    private func seek(toLine index: Int) {
        let lines = feed.lines
        guard PlaybackCoordinator.shared.acceptsSeek, lines.indices.contains(index) else { return }
        PlaybackCoordinator.shared.seek(toLyricsMs: lines[index].timeMs)
    }

    /// 当前句上面正好放下整数行、渐隐只淡行距那道缝(`NotchExpandedMetrics.lyricListPlacement`)。行距按这首歌实际排出来的算:
    /// 格高按设置里的副行定,这首一句译文 / 读音都没有时每句只有一行,别按带小字的行距摆,不然边上露出半截行。
    /// 间奏「•••」那一排占一整行、开场时第一句也停在当前句那一格(有没有前奏点都一样),不用歌词窗口的半个字号和 52%,
    /// 同样是为了不露半截行。
    private func placement(height: CGFloat) -> LyricsLayerListPlacement {
        let p = NotchExpandedMetrics.lyricListPlacement(height: height, secondaryRow: feed.showsSecondaryRow, text: feed.textMetrics)
        return LyricsLayerListPlacement(activeAnchor: p.activeAnchor, topClear: p.topClear, topOpaque: p.topOpaque,
                                        bottomOpaque: p.bottomOpaque, bottomClear: p.bottomClear,
                                        introAnchor: p.activeAnchor, anchorsIntroWithoutMarker: true,
                                        gapRowHeight: p.gapRowHeight, hidesCutLines: true)
    }

    private func spec(width: CGFloat) -> LyricsLayerList.Spec {
        let fontSize = feed.textMetrics.fontSize
        let secondarySize = NotchLyricRowMetrics.secondaryFontSize(forMain: fontSize)
        let ink = NSColor(tint)
        let column = max(1, width - 2 * Self.horizontalInset)
        return .init(
            lines: feed.lines,
            gapMarkers: feed.gapMarkers,
            songwriters: [], credit: feed.credit,
            style: .init(fontSize: fontSize, romaFontSize: secondarySize, translationFontSize: secondarySize,
                         fontFamily: feed.fontFamily, textColor: ink,
                         secondaryColor: ink.withAlphaComponent(ink.alphaComponent * 0.75),
                         showRomanization: feed.secondaryLine == .romanization,
                         showTranslation: feed.secondaryLine == .translation,
                         centered: false, wordRise: false, reduceMotion: reduceMotion,
                         duetInsetUnit: LyricDuetLayout.insets(for: .leading, availableWidth: column, fontSize: fontSize).trailing,
                         scale: displayScale, weight: feed.fontWeight,
                         forcedSide: feed.alignment.forcedDuetSide,
                         readingPosition: feed.readingPosition, upcomingScale: secondarySize / fontSize),
            lineSpacing: NotchExpandedMetrics.lyricListLineSpacing,
            showsScrollIndicator: false,
            leading: Self.horizontalInset, trailing: Self.horizontalInset,
            onArtwork: true,
            suspendsBlur: true,
            currentLineIndex: feed.currentLineIndex,
            scrollLineIndex: feed.scrollLineIndex,
            overlapping: feed.overlapping,
            currentGapIndex: feed.currentGapIndex,
            fillSettled: feed.fillSettled,
            isPlaying: feed.clockRunning,
            surfaceVisible: layerActive,
            timingEpoch: feed.timingEpoch,
            rate: feed.rate)
    }
}

/// `NotchExpandedLyricList` 的窄订阅:只转发列表要的那几样,值类型一律去重。sink 只用参数值,不回读源属性(@Published
/// 在 willSet 发布,回读是旧值)。
@MainActor
private final class NotchLyricListFeed: ObservableObject {
    /// 整首的行;灵动岛「卡拉OK效果」关着时压成整行(`MiniLyricsSelection.lines`,同歌词窗口)。
    @Published private(set) var lines: [LyricsWindowLine] = []
    @Published private(set) var gapMarkers: [Int: LyricsGapMarker] = [:]
    @Published private(set) var credit: LyricsCredit?
    @Published private(set) var currentLineIndex: Int?
    @Published private(set) var scrollLineIndex: Int?
    @Published private(set) var overlapping: Set<Int> = []
    @Published private(set) var currentGapIndex: Int?
    @Published private(set) var fillSettled = true
    @Published private(set) var clockRunning = false
    @Published private(set) var timingEpoch = 0
    @Published private(set) var rate: Double = 1
    @Published private(set) var textMetrics = AppSettings.shared.notchTextMetrics
    @Published private(set) var fontFamily = AppSettings.shared.notchFontFamilyName
    @Published private(set) var fontWeight = AppSettings.shared.notchFontWeight
    @Published private(set) var secondaryLine = AppSettings.shared.notchSecondaryLine
    @Published private(set) var readingPosition = AppSettings.shared.perWordReadingPosition
    @Published private(set) var alignment = AppSettings.shared.notchLyricsAlignment
    /// 这首歌每句下面真有那行小字(`LyricSecondaryLine.showsLyricListSecondary(in:)`),摆法按它算行距。
    @Published private(set) var showsSecondaryRow = false
    /// 此刻有没有瞬态横幅。横幅的内容由 `NotchTransientBannerLayer` 自己订阅,音量连调不重算列表。
    @Published private(set) var bannerShowing = false
    /// 播放器标成不可用的指令。变了就重算能不能点句子跳转(`acceptsSeek` 自己不发布)。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    private var subs: [AnyCancellable] = []
    /// 读设置的那几条,换一份设置整组重建(同 `NotchPlayback.settingsSubs`)。
    private var settingsSubs: [AnyCancellable] = []
    private var settingsSource: AnyCancellable?
    private var gateSub: AnyCancellable?
    /// 窗口摆没摆出来,同 `NotchPlayback.live`。行和当前行的序号要一起停、一起补,只停一边会拿旧序号去对新歌的行。
    private let live = CurrentValueSubject<Bool, Never>(true)

    init(gate: SurfaceFeedGate?, settings: AnyPublisher<AppSettings, Never>?) {
        if let gate { gateSub = gate.$isLive.sink { [live] in live.send($0) } }
        let p = PlaybackCoordinator.shared
        subs = [
            // index 按理不重复,重复了留第一个(同歌词窗口)。
            p.$lyricsGapMarkers.removeDuplicates()
                .map { markers in Dictionary(markers.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a }) }
                .gated(by: live, assign: \.gapMarkers, on: self),
            p.$currentLineIndex.gated(by: live, assign: \.currentLineIndex, on: self),
            p.$scrollLineIndex.gated(by: live, assign: \.scrollLineIndex, on: self),
            p.$overlappingLineIndices.map(Set.init).gated(by: live, assign: \.overlapping, on: self),
            p.$currentLyricsCredit.removeDuplicates().sink { [weak self] in self?.credit = $0 },
            p.$currentGapIndex.gated(by: live, assign: \.currentGapIndex, on: self),
            p.$currentLineFillSettled.gated(by: live, assign: \.fillSettled, on: self),
            Publishers.CombineLatest(p.$isPlayingNow, p.$anchor)
                .map { playing, anchor in playing && !(anchor?.isFrozen ?? false) }
                .gated(by: live, assign: \.clockRunning, on: self),
            Publishers.CombineLatest3(p.$anchor, p.$pausedPositionMs, p.$currentLyricsOffsetMs)
                .map { LyricsTimingEpoch.of(anchor: $0, pausedPositionMs: $1, offsetMs: $2) }
                .gated(by: live, assign: \.timingEpoch, on: self),
            p.$anchor.map { $0?.rate ?? 1 }.removeDuplicates().sink { [weak self] in self?.rate = $0 },
            p.$blockedCommands.removeDuplicates().sink { [weak self] in self?.blockedCommands = $0 },
            NotchTransientCenter.shared.$banner.map { $0 != nil }.removeDuplicates().sink { [weak self] in self?.bannerShowing = $0 },
        ]
        if let settings {
            settingsSource = settings.sink { [weak self] in self?.bindSettings($0) }
        } else {
            bindSettings(AppSettings.shared)
        }
    }

    private func bindSettings(_ s: AppSettings) {
        let p = PlaybackCoordinator.shared
        settingsSubs = [
            Publishers.CombineLatest(p.$allLines.removeDuplicates(), s.$notchLyricsKaraoke.removeDuplicates())
                .map { MiniLyricsSelection.lines($0, karaoke: $1) }
                .gated(by: live, assign: \.lines, on: self),
            s.$notchTextMetrics.removeDuplicates().sink { [weak self] in self?.textMetrics = $0 },
            s.$notchFontFamilyName.removeDuplicates().sink { [weak self] in self?.fontFamily = $0 },
            s.$notchFontWeight.removeDuplicates().sink { [weak self] in self?.fontWeight = $0 },
            s.$notchSecondaryLine.removeDuplicates().sink { [weak self] in self?.secondaryLine = $0 },
            s.$perWordReadingPosition.removeDuplicates().sink { [weak self] in self?.readingPosition = $0 },
            s.$notchLyricsAlignment.removeDuplicates().sink { [weak self] in self?.alignment = $0 },
            // 跟 `lines` 同一份来源(压成整行之后),小字在不在跟列表真正排出来的一致。
            Publishers.CombineLatest3(p.$allLines, s.$notchLyricsKaraoke, s.$notchSecondaryLine)
                .map { all, karaoke, secondary in
                    secondary.showsLyricListSecondary(in: MiniLyricsSelection.lines(all, karaoke: karaoke).lazy.map(\.line))
                }
                .removeDuplicates()
                .sink { [weak self] in self?.showsSecondaryRow = $0 },
        ]
    }
}
