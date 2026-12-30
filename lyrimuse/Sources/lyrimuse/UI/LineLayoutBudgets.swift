import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 把单行展示面(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏)的宽度预算报给 LocalPlaybackSource(按宽度重新断句,见 08 章
/// 决策 25):每个面上会出现的每一行(主行、译文、罗马音、下一句)各多宽、用什么字体量。悬浮歌词和菜单栏的宽度、字体都在
/// 设置里,这里订阅了报;灵动岛歌词列的宽度跟刘海、耳朵模块、封面有关,由那个视图自己量了报(LineLayoutWidthReporter);
/// 触控栏歌词那一格的宽由系统按功能栏此刻占多宽来分,由 TouchBarLyricsController 量了报(`setTouchBarWidth`)。
///
/// 这里的宽度和量法必须跟各面判「装不装得下」的那一处一致:悬浮歌词 / 灵动岛的图层行按词相加再加描边预留
/// (OverlayRowLayout),菜单栏按整串量(MenuBarMarqueeRenderer.presentation)。那边改了,这里同步改。
@MainActor
final class LineLayoutBudgets {
    static let shared = LineLayoutBudgets()
    private var subs: [AnyCancellable] = []
    private let notchWidth = CurrentValueSubject<CGFloat, Never>(0)
    private let touchBarWidth = CurrentValueSubject<CGFloat, Never>(0)

    /// 量出来的宽度再让出这么多,吸收 SwiftUI 排版取整。
    private static let safety: CGFloat = 1

    private init() {}

    func start() {
        guard subs.isEmpty else { return }
        let s = AppSettings.shared
        let p = PlaybackCoordinator.shared
        // 闭包里只用参数,别回头读 AppSettings:@Published 在 willSet 时发布,那一刻存储属性还是旧值。
        // 菜单栏、灵动岛、触控栏的副行都按这首实际用的那一档报(`PlaybackCoordinator.shownSecondaryLine`,各面本体同一条规则):
        // 整首没有译文 / 读音时换成下一句或只排主行,断句宽度跟画出来的字号、行数对得上。
        // 两种译文排法(只显示译文 / 同一行)都按单行字号断句,同 `AppSettings.menuBarLayoutSecondaryLine`。
        let menuBarLayout: AnyPublisher<LyricSecondaryLine, Never> =
            Publishers.CombineLatest3(s.$menuBarSecondaryLine, s.$menuBarLyricsContent, s.$menuBarTranslationInline)
                .map { secondary, content, inline in
                    let mode = MenuBarLyricText.mode(translationOnly: content == .translation,
                                                     secondary: secondary, inline: inline)
                    return MenuBarLyricText.layoutSecondary(mode: mode, secondary: secondary)
                }
                .eraseToAnyPublisher()
        let menuBarKind = p.shownSecondaryLinePublisher(setting: menuBarLayout, fallback: s.$menuBarSecondaryFallback)
        let notchKind = p.shownSecondaryLinePublisher(setting: s.$notchSecondaryLine, fallback: s.$notchSecondaryFallback)
        let touchBarKind = p.shownSecondaryLinePublisher(setting: s.$touchBarSecondaryLine, fallback: s.$touchBarSecondaryFallback)
        subs = [
            p.trackMenuBarSlotWidth(while: s.$showLyricsInMenuBar.combineLatest(MenuBarCenterLyrics.inUse).map { $0 && !$1 }),
            Publishers.CombineLatest3(s.$overlayWidth, s.$overlayNSFonts,
                                      s.$textStrokeEnabled.combineLatest(s.$textStrokeWidth)
                                          .map { OverlayTextStrokeWidth.inset(enabled: $0, width: $1) }.removeDuplicates())
                .combineLatest(Publishers.CombineLatest3(s.$overlayShowTranslation, s.$overlayShowRomanization,
                                                         s.$showNextLinePreview))
                .sink { a, b in
                    let (width, fonts, strokeInset) = a
                    let (translation, romanization, preview) = b
                    Self.reportOverlay(width: CGFloat(width), fonts: fonts, strokeInset: strokeInset, translation: translation,
                                       romanization: romanization, preview: preview)
                },
            Publishers.CombineLatest4(s.$menuBarLyricsWidth, s.$menuBarLyricsFontFamily,
                                      s.$menuBarLyricsFontWeight, s.$menuBarLyricsFontSize)
                .combineLatest(menuBarKind)
                .sink { values, kind in
                    let (width, family, weight, size) = values
                    Self.reportMenuBar(width: width, family: family, weight: weight, size: size, secondary: kind)
                },
            Publishers.CombineLatest4(notchWidth.removeDuplicates(), s.$notchMainNSFont, s.$notchSecondaryNSFont, notchKind)
                .sink { width, main, secondary, kind in
                    Self.reportNotch(width: width, main: main, secondary: secondary, kind: kind)
                },
            // 整首没有译文 / 读音、选了「只显示歌词」时主行按单行的字号断句。
            Publishers.CombineLatest3(touchBarWidth.removeDuplicates(), s.$touchBarLyricsFontSize, touchBarKind)
                .removeDuplicates { $0 == $1 }
                .sink { width, size, kind in
                    Self.reportTouchBar(width: width, fontSize: size, kind: kind)
                },
        ]
    }

    /// 触控栏歌词那一格此刻的宽(TouchBarLyricsController 报上来);0 = 没启用,不按这一格断句。
    func setTouchBarWidth(_ width: CGFloat) {
        touchBarWidth.send((width * 2).rounded() / 2)
    }

    /// 灵动岛歌词列此刻的宽度(LineLayoutWidthReporter 报上来)。
    func setNotchWidth(_ width: CGFloat) {
        notchWidth.send((width * 2).rounded() / 2)
    }

    /// `translation`:量的是译文行(排字语言按译文判,见 `LyricTypesetting`)。
    private static func measurer(_ font: NSFont, translation: Bool = false) -> (String) -> CGFloat {
        { OverlayNaturalWidth.width($0, font: font, translation: translation) }
    }

    private static func fontKey(_ font: NSFont) -> [AnyHashable] { [font.fontName, font.pointSize] }

    /// 悬浮歌词:每一行的宽 = 窗宽 − 卡片两侧内边距 − 描边两侧预留,对唱行也一样。下一句换人唱时用主行字号
    /// (nextLinePreviewFont),所以按主行和预览两种字号里宽的那个量。
    private static func reportOverlay(width: CGFloat, fonts: OverlayNSFonts, strokeInset: CGFloat,
                                      translation: Bool, romanization: Bool, preview: Bool) {
        let rowWidth = width - OverlayMetrics.cardHorizontalPadding * 2 - strokeInset * 2 - safety
        let main = measurer(fonts.main)
        let previewMeasure = measurer(fonts.preview)
        let key: [AnyHashable] = [LyricsSurface.overlay, (rowWidth * 2).rounded(), fontKey(fonts.main),
                                  fontKey(fonts.preview), fontKey(fonts.translation), fontKey(fonts.romanization),
                                  strokeInset, translation, romanization, preview]
        report(.overlay, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: rowWidth, measure: main),
            preview: preview ? .init(maxWidth: rowWidth, measure: { max(main($0), previewMeasure($0)) }) : nil,
            translation: translation ? .init(maxWidth: rowWidth, measure: measurer(fonts.translation, translation: true)) : nil,
            romanization: romanization ? .init(maxWidth: rowWidth, measure: measurer(fonts.romanization)) : nil,
            wordRomanization: romanization
                ? .init(measure: measurer(fonts.romanization),
                        sidePadding: OverlayRowLayout.romaSidePadding(strokeInset: strokeInset))
                : nil))
    }

    /// 菜单栏:一行的宽就是「最大宽度」(进度图标另占,不在里面);单排 / 双排主行字号不同,双排的副行用副行字号。
    /// 判据同 MenuBarMarqueeRenderer.presentation:整串宽超过窗宽半个点才滚。
    private static func reportMenuBar(width: CGFloat, family: String, weight: OverlayFontWeight, size: CGFloat,
                                      secondary: LyricSecondaryLine) {
        let twoRows = secondary.showsSecondaryRow
        let mainFont = twoRows
            ? MenuBarMarqueeRenderer.font(family: family, weight: weight, pointSize: MenuBarLyricRows.mainPointSize)
            : MenuBarMarqueeRenderer.font(family: family, weight: weight, size: size)
        let secondaryFont = MenuBarMarqueeRenderer.font(family: family, weight: weight,
                                                        pointSize: MenuBarLyricRows.secondaryPointSize)
        let main: (String) -> CGFloat = { MenuBarMarqueeRenderer.width(of: $0, font: mainFont) }
        let second = LineLayoutBudget.Row(
            maxWidth: width, measure: { MenuBarMarqueeRenderer.width(of: $0, font: secondaryFont) })
        let secondTranslation = LineLayoutBudget.Row(
            maxWidth: width, measure: { MenuBarMarqueeRenderer.width(of: $0, font: secondaryFont, translation: true) })
        let key: [AnyHashable] = [LyricsSurface.menuBar, (width * 2).rounded(), fontKey(mainFont),
                                  fontKey(secondaryFont), secondary.rawValue]
        report(.menuBar, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: width, measure: main),
            preview: secondary == .nextLine ? second : nil,
            translation: secondary == .translation ? secondTranslation : nil,
            romanization: secondary == .romanization ? second : nil))
    }

    /// 灵动岛:主行和副行都占歌词列的整宽。
    private static func reportNotch(width: CGFloat, main: NSFont, secondary: NSFont, kind: LyricSecondaryLine) {
        guard width > 0 else { return }
        let rowWidth = width - safety
        let second = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary))
        let secondTranslation = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary, translation: true))
        let key: [AnyHashable] = [LyricsSurface.notch, (rowWidth * 2).rounded(), fontKey(main),
                                  fontKey(secondary), kind.rawValue]
        report(.notch, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: rowWidth, measure: measurer(main)),
            preview: kind == .nextLine ? second : nil,
            translation: kind == .translation ? secondTranslation : nil,
            romanization: kind == .romanization ? second : nil))
    }

    /// 触控栏:主行和副行都占歌词那一格的整宽。那一格是悬浮歌词的图层行、没有描边,量法同悬浮歌词;字体听「字号」,
    /// 副行开着时是两行那两种(`TouchBarLyricsCell.mainFont` / `secondaryFont`)。「短句合并」按放得下就并(那一格很宽,
    /// 见 `LineLayoutBudget.MergeRule.whenFits`)。宽是 0 时撤掉预算,回到一句一行。
    private static func reportTouchBar(width: CGFloat, fontSize: Double, kind: LyricSecondaryLine) {
        guard width > 0 else {
            LocalPlaybackSource.shared.setLineLayoutBudget(nil, for: .touchBar)
            return
        }
        let rowWidth = width - safety
        let main = TouchBarLyricsCell.mainFont(fontSize: fontSize, secondary: kind)
        let secondary = TouchBarLyricsCell.secondaryFont
        let second = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary))
        let secondTranslation = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary, translation: true))
        let key: [AnyHashable] = [LineBreakSurface.touchBar, (rowWidth * 2).rounded(), fontKey(main),
                                  fontKey(secondary), kind.rawValue, LineLayoutBudget.MergeRule.whenFits]
        report(.touchBar, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: rowWidth, measure: measurer(main)),
            preview: kind == .nextLine ? second : nil,
            translation: kind == .translation ? secondTranslation : nil,
            romanization: kind == .romanization ? second : nil,
            mergeRule: .whenFits))
    }

    /// 实时活动胶囊里的字:字体是定死的(`LiveActivityPillViews.swift`),开着才按它断句。`pill` 为 nil 是没开,`width` 是一侧的字排多宽。
    static func setLiveActivity(pill: LiveActivityPillSides?, width: Int) {
        LocalPlaybackSource.shared.setLineLayoutBudget(pill.map { liveActivity(pill: $0, width: width) }, for: .liveActivity)
    }

    static func liveActivity(pill sides: LiveActivityPillSides, width: Int) -> LineLayoutBudget {
        let pill = sides.textStyle, width = sides.hasLyrics ? width : LiveActivityPillMetrics.defaultTextWidth
        return LiveActivityText.budget(key: [LineBreakSurface.liveActivity, pill, width] as [AnyHashable], pill: pill, rowWidth: CGFloat(width),
                                secondaryMeasure: liveActivitySecondaryWidth, measure: liveActivityWidth)
    }

    static func liveActivityWidth(_ text: String) -> CGFloat {
        OverlayNaturalWidth.width(text, font: liveActivityFont)
    }

    private static let liveActivityFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    /// 「歌词和副行」胶囊的第二行。
    static func liveActivitySecondaryWidth(_ text: String) -> CGFloat {
        OverlayNaturalWidth.width(text, font: liveActivitySecondaryFont)
    }

    private static let liveActivitySecondaryFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)

    /// 实时活动卡片上的字(`LiveActivityCardViews.swift` 用同样的字体画)。
    static func liveActivityCardWidth(_ text: String, font: LiveActivityCardFont) -> CGFloat {
        OverlayNaturalWidth.width(text, font: .systemFont(ofSize: CGFloat(font.size), weight: font.isBold ? .bold : .medium))
    }

    private static func report(_ surface: LineBreakSurface, _ budget: LineLayoutBudget) {
        guard budget.main.maxWidth > 0 else { return }
        LocalPlaybackSource.shared.setLineLayoutBudget(budget, for: surface)
    }
}

/// 挂在灵动岛歌词列的背景里:量到的宽度变了就报给按宽度断句。
struct LineLayoutWidthReporter: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { LineLayoutBudgets.shared.setNotchWidth(proxy.size.width) }
                .onChange(of: proxy.size.width) { _, width in LineLayoutBudgets.shared.setNotchWidth(width) }
        }
    }
}
