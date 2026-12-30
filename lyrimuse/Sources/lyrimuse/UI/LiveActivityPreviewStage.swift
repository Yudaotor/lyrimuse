import AppKit
import LyrimuseCore
import SwiftUI

/// 「歌词显示 › 实时活动」那一段的预览:一小片屏幕顶端,菜单栏里是实时活动平时的样子,下面是点开后的卡片。
///
/// 用的就是扩展里那几个视图(`LiveActivityPillViews.swift`、`LiveActivityCardViews.swift`),只有底和圆角是照系统的样子补的。
/// 内容是示例,不跟播放走,也不演逐字变亮(全仓预览的原则,见 `SectionPreviewBars` 头注)。只有音浪会动,而且只在看得见的时候。
/// 有岛屏时画在岛里,没有时画在菜单栏右边的图标之间,跟系统的摆法一致。
struct LiveActivityPreviewStage: View {
    private static let menuBarHeight: CGFloat = 24
    private static let islandBarHeight: CGFloat = 38
    private static let stageCornerRadius: CGFloat = 12

    @StateObject private var islandScreens = IslandScreenObserver()
    @ObservedObject private var menuBarAppearance = MenuBarAppearanceStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.previewHostVisible) private var windowVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOnScreen = true

    private var state: LiveActivityState {
        LiveActivityPreviewSample.state(settings.liveActivityCardStyle, settings: settings, pill: settings.liveActivityPill)
    }
    private var waveMoves: Bool { windowVisible && isOnScreen && !reduceMotion && LiveActivityPreviewSample.hasWaveFonts }
    private var onIslandScreen: Bool { islandScreens.hasIslandScreen }
    private var barHeight: CGFloat { onIslandScreen ? Self.islandBarHeight : Self.menuBarHeight }

    var body: some View {
        VStack(spacing: 12) {
            menuBar
                .environment(\.liveActivityWaveMoves, waveMoves)
                .environment(\.liveActivityWaveStandIn) { AnyView(LiveActivityPreviewWave(wave: $0)) }
                .modifier(OnScreenTracker(isOnScreen: $isOnScreen))
            LiveActivityPreviewCard(state: state)
        }
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                OverlayDesktopSurface()
                Color(nsColor: .windowBackgroundColor).opacity(0.16)
            }
        }
        .overlay(alignment: .bottomLeading) {
            PreviewOffBadge(isOn: settings.showLiveActivity).padding(8)
        }
        .clipShape(NotchHangingShape(bottomCornerRadius: Self.stageCornerRadius))
        .environment(\.colorScheme, menuBarAppearance.colorScheme)
        // 整块没有可点的东西。
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("预览"))
        .onAppear { LiveActivityController.shared.prepareForSettings() }
    }

    private var menuBar: some View {
        HStack(spacing: 0) {
            Image(systemName: "apple.logo").font(.system(size: 16)).padding(.leading, 12)
            Spacer(minLength: 12)
            if !onIslandScreen { LiveActivityPreviewPill(state: state, scale: LiveActivityPreviewSample.scale).padding(.trailing, 12) }
            HStack(spacing: 11) {
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Text(Date(), style: .time)
            }
            .font(Font(MenuBarMarqueeRenderer.font))
            .fixedSize()
            .padding(.trailing, 12)
        }
        .foregroundStyle(Color(nsColor: .labelColor).opacity(0.55))
        .frame(height: barHeight)
        .overlay { if onIslandScreen { island } }
    }

    /// 岛屏上摄像头孔两侧。
    private var island: some View {
        HStack(spacing: 0) {
            LiveActivityPillLeading(state: state, isStale: false)
            Color.clear.frame(width: 64)
            LiveActivityPillTrailing(state: state, isStale: false)
        }
        .frame(height: 32)
        .modifier(LiveActivityPreviewSurface(shape: Capsule(), color: .black))
        .fixedSize()
    }
}

/// 设置里画的实时活动:示例歌按此刻的设置走一遍真的那条路(`LiveActivityFrame.make`),再用扩展的那几个视图画。
@MainActor
enum LiveActivityPreviewSample {
    /// 系统在菜单栏上按这个倍数画卡片和胶囊。
    static let scale: CGFloat = 0.8
    static let cover = LyricsWindowSample.cover.cgImage(forProposedRect: nil, context: nil, hints: nil)
    private static let colors = cover.map(LiveActivityArtwork.colors) ?? .init()

    /// 音浪的字体在扩展里,主程序只登记给自己用。登记不上时音浪画静止的。
    static let hasWaveFonts = [LiveActivityWaveFont.loud, LiveActivityWaveFont.soft].allSatisfy { name in
        LiveActivityController.extensionURL.map {
            CTFontManagerRegisterFontsForURL($0.appendingPathComponent("Contents/Resources/\(name).ttf") as CFURL, .process, nil)
        } ?? false
    }

    static func state(_ card: LiveActivityCardStyle, settings: AppSettings, pill: LiveActivityPillSides = .init(style: .coverAndLyrics)) -> LiveActivityState {
        let sample = LyricsWindowSample()
        let texts = sample.lines.compactMap(\.line.plainText)
        let current = sample.lines[SampleTrack.currentIndex].line
        var source = LiveActivityFrame.Source()
        source.title = sample.title
        source.artist = sample.artist
        source.content = .lyric(pillLine(current, pill: pill, width: settings.liveActivityPillWidths[pill]))
        source.lyricsMs = SampleTrack.positionMs
        source.positionMs = SampleTrack.positionMs
        source.durationMs = SampleTrack.durationMs
        source.card = card
        source.cardOptions = settings.liveActivityCardOptions[card]
        source.cardLines = settings.liveActivityCardLines
        source.pill = pill.textStyle
        source.pillSides = pill.style == nil ? pill : nil
        source.pillWidth = settings.liveActivityPillWidths[pill]
        source.waveTint = colors.wave
        source.pillSecondary = .translation
        // 七行时示例歌的后几句不够,从头接着排。
        let after = Array(texts.dropFirst(SampleTrack.currentIndex + 1))
        source.cardText = .init(line: current, before: Array(texts.prefix(SampleTrack.currentIndex)), after: after + texts)
        source.nextText = after.first
        source.tint = colors.card
        let frame = LiveActivityFrame.make(source, now: Date(), measure: LineLayoutBudgets.liveActivityWidth,
                                           cardMeasure: { LineLayoutBudgets.liveActivityCardWidth($0, font: $1) })
        guard var state = frame?.state else { return LiveActivityState(title: sample.title) }
        // 只留字:变亮靠拉高的系统进度条遮出来,在再缩放一层的窗口里拉不高,字上会露出一道线。
        for k in state.rows.indices { (state.rows[k].start, state.rows[k].end, state.rows[k].progress) = (nil, nil, nil) }
        state.full = state.full?.map { .init(text: $0.text, rtl: $0.rtl) }
        state.wave?.paused = nil
        return state
    }

    /// 真播放时引擎按胶囊能放的宽度先把长句拆段,示例歌没过引擎,取头一段。
    private static func pillLine(_ line: SyncedLyricLine, pill: LiveActivityPillSides, width: Int) -> SyncedLyricLine {
        let budget = LineLayoutBudgets.liveActivity(pill: pill, width: width)
        guard let text = line.plainText else { return line }
        let head = LiveActivityText.firstSegment(text, row: budget.main)
        let translation = line.translation.map { whole in budget.translation.map { LiveActivityText.firstSegment(whole, row: $0) } ?? whole }
        guard head != text || translation != line.translation else { return line }
        return SyncedLyricLine(romanization: line.romanization, translation: translation, mainText: head, words: nil, wordGroups: nil, side: nil)
    }
}

/// 普通菜单栏里的胶囊,`scale` 是相对扩展里的尺寸。
struct LiveActivityPreviewPill: View {
    let state: LiveActivityState
    let scale: CGFloat

    var body: some View {
        ScaledToSize(scale: scale) {
            HStack(spacing: 0) {
                LiveActivityPillLeading(state: state, isStale: false)
                LiveActivityPillTrailing(state: state, isStale: false)
            }
            .padding(.horizontal, 5)
            .frame(height: 28)
            .modifier(LiveActivityPreviewSurface(shape: Capsule(), color: Color(white: 0.08)))
        }
    }
}

/// 滚出画面时记下来。macOS 15 以前当作一直看得见。
private struct OnScreenTracker: ViewModifier {
    @Binding var isOnScreen: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { isOnScreen = $0 }
        } else {
            content
        }
    }
}

/// 一张示例卡片,`scale` 是相对扩展里的尺寸。
struct LiveActivityPreviewCard: View {
    let state: LiveActivityState
    var scale = LiveActivityPreviewSample.scale

    var body: some View {
        ScaledToSize(scale: scale) {
            LiveActivityCard(state: state, isStale: false)
                .frame(width: LiveActivityCardMetrics.contentWidth + 2 * LiveActivityCardMetrics.padding)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(LiveActivityPreviewSurface(shape: RoundedRectangle(cornerRadius: 30, style: .continuous), color: Color(white: 0.08)))
        }
    }
}

/// 系统给卡片和胶囊垫的那层深底,上面一律白字。
private struct LiveActivityPreviewSurface<S: Shape>: ViewModifier {
    let shape: S
    let color: Color

    func body(content: Content) -> some View {
        content
            .foregroundStyle(.white)
            .controlSize(.small)
            .background(color)
            .clipShape(shape)
            .environment(\.colorScheme, .dark)
            .environment(\.liveActivityCoverImage, LiveActivityPreviewSample.cover)
    }
}

/// 按原尺寸排版、再整体缩放,占的地方也跟着缩放。
private struct ScaledToSize<Content: View>: View {
    let scale: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScaledLayout(scale: scale) { content().fixedSize().scaleEffect(scale, anchor: .topLeading) }
    }
}

private struct ScaledLayout: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
    }
}
