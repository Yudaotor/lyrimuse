import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// 「外观」页里**菜单栏**那一段钉在页顶的预览。
//
// 三段预览栏共用的 `SectionPreviewMetrics` 留在这里:菜单栏那条还在用,悬浮歌词/灵动岛
// 两块编辑台也拿它的 caption 度量对齐疏密。 钉在页顶的条收不到点击事件,「能动手改」
// 的预览只能待在可滚动内容区——灵动岛/悬浮歌词的预览因此长在各自的 EditorStage 里,
// 不在这个文件。
//
// 菜单栏这一段跟桌面悬浮歌词一样要有预览:改完的效果只出现在别处,而那个别处此刻多半看不见 ——
// 菜单栏歌词只有一行字,还得等有歌在播。
//
// 刻意**不**复用悬浮歌词那条预览。那一条画的是悬浮歌词的字体/颜色/描边/宽度,而菜单栏
// **根本不读那些设置**(它就是系统菜单栏字)。拿同一条预览挂在这一段上,等于暗示那些设置
// 对它也有效 —— 那是错的。每一段的预览只反映这一段自己那几项设置。
//
// 几条教训(跟悬浮歌词那条钉条同源):高度固定不跟内容变(挂在页顶,高度一动整页就跳)、
// 只订阅要用的那一两个 @Published(别 ObservedObject 整个 PlaybackCoordinator)、自带
// 不透明底色(头部区域盖不到 ScrollView 的 background)。
//
// MARK: 全仓预览的一条共同原则 —— 不为示例句编造进度
//
// **预览只画真实数据能支撑的东西;演示效果不值得用假数据换。**没在播放(或这首歌没有逐字
// 时间轴)时,预览画的是整行的最终颜色,**不**编一份不存在的播放进度去演示逐字染色 ——
// 假数据会让预览在"没放歌"这个大多数场景里显得像在骗人,而预览存在的全部意义就是所见即所得。
// 真的在放歌、这一句确实有逐字数据时,给的是**完全真实**的数据,不是演示。
//
// (这条原来记在悬浮歌词那条钉条 `OverlayPreviewBar` 的头注里。钉条随死代码
//  一起删了 —— 悬浮歌词/灵动岛两段都改成了编辑台,它没有任何实例化点 —— 原则本身对这个文件
//  里的菜单栏预览、以及两块编辑台仍然成立,所以搬到这里。别处引用这条时指这里。)

// 三段预览栏共用的外层度量。
//
// 高度按**当前段自己的卡**算,不再三段统一取最大(改回)。统一高度是
// 为"点来点去整个框架一直在动"定的,但它的代价是矮预览的段常驻一大块留白。
// 两个诉求的调和:高度跟段走 + 换段的高度变化交给动画滑过去(见 SettingsView 挂在
// 预览 switch 上的 .animation(value: sectionRaw)),不再是硬跳。
@MainActor
enum SectionPreviewMetrics {
    static let bottomPadding: CGFloat = 10
    static let captionSpacing: CGFloat = 6
    /// caption 那一行(.font(.caption))的行高经验值。
    static let captionHeight: CGFloat = 15

    // (删掉了 `barHeight(cardHeight)` 和它的私有 `chromeHeight`:那两个是给
    //  "三条预览栏共用一个总高"这条契约用的,而另外两条钉条(OverlayPreviewBar /
    //  NotchPreviewBar)在改编辑台时就删完了,只剩菜单栏这一条;它这次又把
    //  caption 挪到舞台外面自己算高度(见 MenuBarPreviewBar.stageHeight),这两个符号从此
    //  零调用点。剩下的常量仍然是共用的 —— 三块编辑台的 caption 疏密靠它们保持一致。)
    // (又删掉了 `topPadding`(14):仿菜单栏那一条从此**贴死舞台上沿**,它上面
    //  不该有桌面(「这里菜单栏没有贴合顶部」,见 MenuBarPreviewBar.stage)。删了
    //  之后同样零调用点 —— 另外两块编辑台的舞台里,那个形态本体各有自己的摆法(悬浮歌词
    //  居中于 cardArea、灵动岛顶对齐贴刘海),从来没用过这个常量。)
}

extension MenuBarPreviewBar where Lane == EmptyView {
    /// 不需要往通道里浮东西时的构造(通道也就没有存在意义,`reservesWidthLane` 默认 false)。
    /// 目前没有调用点 —— 留着是为了让"拿这条预览去别处用"仍然是一行代码的事,不必先想清楚
    /// 泛型参数。
    init(reservesWidthLane: Bool = false) {
        self.reservesWidthLane = reservesWidthLane
        self.lane = { EmptyView() }
    }
}

/// 菜单栏那一段的预览。
///
/// 预览要跟用户真正看到的菜单栏一致,别另画一条"仿"的(圆角条 + 假图标 + 静止的文字)。
///
/// 这条预览**就是菜单栏本体那套代码**:
///   * 要不要滚、滚多快、首尾停多久 —— 走 MenuBarMarqueeRenderer.presentation,跟
///     MenuBarStatusItem 同一个函数,不可能漂;
///   * 需要滚的句子直接挂 MenuBarScrollingLabel(真窗口里那个 layer-backed NSView),
///     同一张长图、同一条 CAKeyframeAnimation,**真的会滚**;
///   * 装得下的句子用 NSFont.menuBarFont(系统菜单栏字体本体),不是 13pt 系统字。
///
/// 逐字染色:正在播放且当前句有逐字(YRC)数据时,染色跟真菜单栏一样
/// 走 MenuBarScrollingLabel 的填色图层,时钟公式也是 MenuBarStatusItem.syncKaraokeClock
/// 那一条(anchor 外推/暂停位置 + 时间轴偏移)——不是另开一套。没在播放时的示例句刻意
/// 不染:那是编不出真实时间轴的场景,跟 OverlayPreviewBar 不为示例句假装播放进度是同一个
/// 原则(见该文件头注)。
///
/// 外框是一小段仿菜单栏:.bar 材质(就是菜单栏/工具栏那层材质)、内容靠右,右边跟着
/// 几个常见的状态栏图标和真实时钟 —— 这些只是给"占多宽"一个参照物,让宽度滑杆的效果
/// 看得出来。歌词那一格占多宽跟真菜单栏上一模一样 —— 固定模式下恒等于「显示宽度」、
// 长短句来回切都不伸缩,自适应模式下短句跟着文字缩短(见 MenuBarLyricsWidthMode)。
@MainActor
struct MenuBarPreviewBar<Lane: View>: View {
    /// 在仿菜单栏那条下面**预留一条通道**给宽度调整条(跟另外两个编辑台页面一致,
    /// 调整条加在预览框里面)。默认 false —— 这个开关只为编辑台那个
    /// 宿主存在,别的地方拿这条预览去用时形状不变。
    ///
    /// 做法照 `OverlayEditorStage`:那块舞台在卡片下面留一条 `widthBarLaneHeight`(44pt)
    /// 高的通道,壁纸铺进通道里,调整条浮在上面。这里通道矮一些(28pt)——胶囊本身就比
    /// 那边的窄,而这条预览总高只有 69pt,留 44pt 会让预览条本身显得很挤。
    var reservesWidthLane = false

    /// 预览上点主行、副行、歌词旁的图标、正中时右边那枚图标,打开编辑台对应的浮层(06 章决策 69)。默认 false,理由同
    /// `reservesWidthLane`:只有编辑台那个宿主有浮层可开。
    var opensSettingsPopovers = false

    /// 浮在那条通道里的东西(编辑台的宽度调整条)。
    ///
    /// 从"宿主在外面套一层 `.overlay(alignment: .bottom)`"改成由这里注入:
    /// 舞台的壁纸底一旦要包住调整条,**谁画背景、谁定高度、谁裁圆角就必须是
    /// 同一个人**;宿主在外面 overlay 的话,那一层落在"舞台 + caption"整块上,胶囊会掉到
    /// caption 下面去。插槽在这里,`stage` 自己 overlay 它,几何只有一处。
    @ViewBuilder var lane: () -> Lane

    /// 见 reservesWidthLane。
    static var widthLaneHeight: CGFloat { 28 }

    @ObservedObject private var settings = AppSettings.shared
    /// 舞台整块按**真实菜单栏**的明暗渲染(见 stage 末尾那段);菜单栏由亮转暗时要重画。
    @ObservedObject private var menuBarAppearance = MenuBarAppearanceStore.shared
    /// 歌词旁那枚用「App 图标」时,图读好、进出节日跟着换。
    @ObservedObject private var appIcon = MenuBarAppIcon.shared
    @ObservedObject private var wallpaper = DesktopWallpaperImages.shared
    /// 设置窗口自己的深浅色。舞台整块换成了菜单栏的明暗(见 `stage`),从可点区域弹的浮层要换回这一份。
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredHotspot: Hotspot?
    @State private var presentedHotspot: Hotspot?
    @State private var currentLine: SyncedLyricLine?
    /// 正在放的歌名和歌手,「显示内容」选了歌名(带不带歌手)时按 `MenuBarSlotPolicy.songTitleText` 拼出来演。
    @State private var songTitleParts: (title: String, artist: String) = ("", "")
    private var songTitleOnly: Bool { settings.menuBarLyricsContent.showsSongTitle }
    private var songTitleShown: String {
        let withArtist = settings.menuBarLyricsContent == .titleArtist
        return MenuBarSlotPolicy.songTitleText(title: songTitleParts.title,
                                               artist: withArtist ? songTitleParts.artist : "")
            ?? (withArtist ? L10n.t("歌名 — 歌手") : L10n.t("歌名"))
    }
    /// 预览演的那一句歌词。「显示内容」选了歌名时没有歌词句:染色、跟唱、副行、配速、起步宽度一律按没有歌词算,
    /// 跟本体把歌名当兜底文字那一套同一口径。
    private var line: SyncedLyricLine? { songTitleOnly ? nil : currentLine }
    // 逐字染色对表用的播放时钟快照。这几个跟 line 一样是
    // PlaybackCoordinator 的镜像,靠各自的 onReceive 保持新鲜 —— 不新开一份状态管理,
    // 只是把 MenuBarStatusItem.syncKaraokeClock 那套对表逻辑搬到宿主 body 里重算一遍。
    @State private var anchor: ProgressAnchor?
    @State private var pausedPositionMs: Int?
    @State private var lyricsOffsetMs = 0
    @State private var isPlayingNow = false
    /// 整首的起步槽宽(`PlaybackCoordinator.menuBarSongRowWidth`),跟本体喂同一份。
    @State private var songRowWidth: CGFloat?
    /// 预览摆着时登记一份「要用起步槽宽」:菜单栏歌词关着也照样预览。
    @State private var songWidthUse: AnyCancellable?

    private var fullText: String { composedText.text }

    /// 主行文字和同一行译文从第几个字起,跟本体同一个函数(`MenuBarLyricText.text`)。示例句(没在播放)不编译文:
    /// 只显示译文时演档位名「译文」,同一行时在示例句后面接「译文」,跟副行示例给档位名同一原则。
    private var composedText: (text: String, translationStart: Int?) {
        if songTitleOnly { return (songTitleShown, nil) }
        let mode = settings.menuBarLyricTextMode
        if let text = line?.plainText, !text.isEmpty {
            return MenuBarLyricText.text(plainText: text, translation: line?.translation, mode: mode)
        }
        let sample = L10n.t("这里是一句歌词示例")
        return MenuBarLyricText.text(plainText: sample, translation: mode == .original ? nil : L10n.t("译文"), mode: mode)
    }

    /// 副行档位(双排),跟本体 `MenuBarStatusItem.refresh` 同一份:两种译文排法都按单行,正在放的歌整首没有译文 / 读音时
    /// 按「无译文时 / 无读音时」换档(`PlaybackCoordinator.shownSecondaryLine`;没在放歌时没有词,原样演示例)。
    private var secondaryKind: LyricSecondaryLine {
        PlaybackCoordinator.shared.shownSecondaryLine(settings.menuBarLayoutSecondaryLine,
                                                      fallback: settings.menuBarSecondaryFallback)
    }
    private var twoRows: Bool { secondaryKind.showsSecondaryRow && !songTitleOnly }
    /// 副行排在主行上面:副行是读音、「注音位置」选上方。本体由 `MenuBarScrollingLabel.Plan.secondaryOnTop`
    /// 现读同一个设置,这里只用来把两块可点区域跟着换上下。
    private var readingOnTop: Bool {
        twoRows && secondaryKind.readingSitsAboveMain(settings.perWordReadingPosition)
    }
    /// 主行字体:双排 10pt / 单行跟设置 —— 跟本体同一个入口(`mainFont(for:twoRows:)`),测宽、排版、
    /// 逐字边界三处都用它。
    private var mainFont: NSFont { MenuBarMarqueeRenderer.mainFont(for: fullText, twoRows: twoRows) }
    /// 副行文字:在播放时按 Core 的取值规则取真实译文 / 罗马音 / 下一句;示例句(没在播放)给档位名
    /// (「译文」「罗马音」「下一句」)—— 跟本文件头注「不为示例句编造进度」同一原则,不编一句假译文。
    private var secondaryText: String? {
        guard twoRows else { return nil }
        if let line, let text = line.plainText, !text.isEmpty {
            return secondaryKind.secondaryText(currentLine: line,
                                               nextLineText: PlaybackCoordinator.shared.nextLineText)
        }
        return secondaryKind.displayName
    }
    /// 自适应模式下装得下的句子那一格的宽,跟本体 refresh 的 `.text` 分支同一串算式:双排取两行里宽的那个、
    /// 上限「最大宽度」(单行就是主行宽),再从整首的起步宽度起(`MenuBarSlotPolicy.songSlotWidth`,06 章决策 34)。
    /// 起步宽度只在演正在放的这一句时套:示例句不属于哪首歌。本体那道同一首歌内小幅回缩不缩槽的地板
    /// (`MenuBarSlotFloor`,跟着状态项一份的状态)这里不套,地板撑着的那几句预览比真机窄。
    private func adaptiveWindowWidth(for visible: String) -> CGFloat {
        let mainW = MenuBarMarqueeRenderer.width(of: visible, font: mainFont)
        // 副行是译文时按译文量(排字语言不同,宽度不同),跟本体同一个参数。
        let secondaryW = twoRows ? (secondaryText.map {
            MenuBarMarqueeRenderer.width(of: $0, font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,
                                         translation: secondaryKind == .translation)
        } ?? 0) : 0
        // 跟本体同一个函数(副行是「下一句」时不撑宽),别再各写一份。
        let naturalW = MenuBarSlotPolicy.naturalWidth(
            mainWidth: mainW, secondaryWidth: secondaryW, twoRows: twoRows,
            secondaryKind: secondaryKind, maxWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings))
        return MenuBarSlotPolicy.songSlotWidth(
            naturalWidth: naturalW,
            songRowWidth: (line?.plainText ?? "").isEmpty || settings.menuBarLyricTextMode != .original ? nil : songRowWidth,
            maxWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings))
    }
    /// Representable 的 frame 高:双排要给满按钮那 22pt(两行在里面按 MenuBarLyricRows.layout 落位),
    /// 单行照旧一行行高。
    private var rowsHeight: CGFloat {
        twoRows ? MenuBarLyricRows.buttonHeight : MenuBarMarqueeRenderer.lineHeight
    }

    /// 当前句的逐字填色路径。跟 MenuBarStatusItem.karaokeFillPath 同一份判定:
    /// 只在真的在播放、这句确实有逐字(YRC)数据、且没跟标签文本代际错位时才染。
    ///
    /// 没在播放时的示例句("这里是一句歌词示例")**刻意不**编一份假时间轴去演示染色 ——
    /// 见本文件头注「不为示例句编造进度」那一段(全仓预览共用的原则)。真的在放歌且这句
    /// 有逐字数据时,这里给的是**完全真实**的数据,不是演示。
    private var karaokeFillPath: [MenuBarMarquee.KaraokeFillPoint]? {
        guard settings.menuBarLyricsKaraoke,
              let line, let words = line.words, !words.isEmpty, let plain = line.plainText,
              composedText.translationStart == nil
                  ? plain == fullText : fullText.hasPrefix(plain + MenuBarLyricText.inlineSeparator) else { return nil }
        let path = MenuBarMarquee.karaokeFillPath(
            words: words, wordEndXs: MenuBarMarqueeRenderer.wordEndXs(for: words, font: mainFont))
        return path.isEmpty ? nil : path
    }

    /// 跟唱滚动的阅读位置路径。跟 `MenuBarStatusItem.followReadingPath` 同一份
    /// 判定:有逐字数据、没跟标签文本代际错位;**不看**卡拉OK开关(不染色也要跟着唱到的位置
    /// 滚)。示例句同样不编 —— 没在放歌时它是 nil,预览按时间配速滚,跟真机一致。
    private var followReadingPath: [MenuBarMarquee.KaraokeFillPoint]? {
        guard let line, let words = line.words, !words.isEmpty,
              line.plainText == fullText else { return nil }
        let path = MenuBarMarquee.followReadingPath(
            words: words, wordEndXs: MenuBarMarqueeRenderer.wordEndXs(for: words, font: mainFont))
        return path.isEmpty ? nil : path
    }

    /// 位置公式跟 MenuBarStatusItem.syncKaraokeClock 完全同一条:anchor 外推 ??
    /// 暂停位置,再加歌词时间轴偏移校准。
    private var karaokePositionMs: Int? {
        let raw = anchor?.extrapolatedPositionMs(now: Date()) ?? pausedPositionMs
        return raw.map { $0 + lyricsOffsetMs }
    }

    /// 歌词旁那枚带播放进度的图标(nil = 关着)。判定跟本体
    /// `MenuBarStatusItem.lyricsIconBadge` 逐字相同:同一个开关、同一款图标(含「封面当图标」)。
    private var previewIconBadge: MenuBarScrollingLabel.IconBadge? {
        MenuBarScrollingLabel.IconBadge.current(position: settings.menuBarLyricsIconPosition)
    }

    /// 图标额外占多宽(关着是 0)。跟真菜单栏算槽宽用的是同一个函数。
    private var reservedIconWidth: CGFloat {
        MenuBarProgressIcon.reservedWidth(for: previewIconBadge)
    }

    /// 进度图标的对表位置。 跟上面 `karaokePositionMs` 差的正是 `lyricsOffsetMs`:那个
    /// 偏移挪的是歌词、不是歌 —— 跟 `MenuBarStatusItem.syncProgressClock` 同一条纪律,
    /// 两边都别顺手"统一"成一个。
    private var progressPositionMs: Int? {
        anchor?.extrapolatedPositionMs(now: Date()) ?? pausedPositionMs
    }

    /// 曲长。优先取在放那一版的(现读 coordinator,`ProgressAnchor.shownDurationMs`),没有时退回锚点里那份 ——
    /// 跟上面 `dwellSeconds` 同一个理由在 body 求值时读,不为它另开一条 @State 镜像
    /// (锚点每 ~2s 重发一次会带着 body 重算,晚一步也补得上)。
    ///
    /// 都没有 → nil → 整枚图标只画基础色。**没在放歌时的示例句因此不会演假进度**,跟
    /// 上面 karaokeFillPath 那条"不为示例句编造进度"是同一个原则。
    private var progressDurationMs: Int? {
        ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: PlaybackCoordinator.shared.currentDurationMs)
    }

    /// 歌词那一格本身有多宽(**不含**旁边那枚进度图标)。虚线边界按它画。
    private func lyricsSlotWidth(_ p: MenuBarMarqueeRenderer.Presentation) -> CGFloat {
        switch p {
        case .text(let visible): return adaptiveWindowWidth(for: visible)
        case .fixed(_, let windowWidth, _): return windowWidth
        }
    }

    /// 歌词此刻放在菜单栏正中(选了、也有能用的屏),跟本体同一个判据。
    private var centerInUse: Bool { MenuBarPlacementRow.centerInUse(settings) }

    private var presentation: MenuBarMarqueeRenderer.Presentation {
        // 放在正中时跟本体 `presentCenter` 同一套:格宽跟着内容走、不超过「最大宽度」,按固定宽度排版(装不下就滚)。
        // 本体还会被两侧的菜单和图标夹窄,预览条里没有那些,不夹。
        if centerInUse {
            let mainW = MenuBarMarqueeRenderer.width(of: fullText, font: mainFont)
            let secondaryW = twoRows ? (secondaryText.map {
                MenuBarMarqueeRenderer.width(of: $0, font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,
                                             translation: secondaryKind == .translation)
            } ?? 0) : 0
            let centerW = MenuBarSlotPolicy.centerWidth(
                mainWidth: mainW, secondaryWidth: secondaryW, twoRows: twoRows,
                fitsHoverControls: settings.menuBarHoverShowsControls,
                maxWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings))
            return MenuBarMarqueeRenderer.presentation(
                for: fullText, windowWidth: centerW,
                dwellSeconds: line == nil ? nil : PlaybackCoordinator.shared.currentLineDwellSeconds,
                leadInSeconds: 0, widthMode: .fixed, font: mainFont)
        }
        return MenuBarMarqueeRenderer.presentation(
            for: fullText, windowWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings),
            // 演的是示例句(没在播放)时没有"这句会显示多久"可言,给 nil 走固定速度。
            //
            // 这个值是在 **body 求值时**现读的,不是在上面那个 onReceive 里存下来的。
            // $currentLine 是 @Published,回调跑在 willSet 时机 —— 那一刻
            // currentLineIndex/allLines 还可能是旧值(这个项目已经为这个时机踩过两次坑)。
            // 而 body 求值发生在状态落定之后,读到的必然是同一句歌词对应的那份数据。
            dwellSeconds: line == nil ? nil : PlaybackCoordinator.shared.currentLineDwellSeconds,
            // 预览镜像的是 currentLine(**正在唱**的那一句),不是菜单栏本体用的 compactLine
            // (它会提前亮出下一句)—— 所以这里的句子按定义总是已经开唱了,提前量恒为 0。
            leadInSeconds: 0,
            widthMode: settings.menuBarLyricsWidthMode,
            font: mainFont)
    }

    private static func willScroll(_ p: MenuBarMarqueeRenderer.Presentation) -> Bool {
        if case .fixed(_, _, let pacing) = p { return pacing != nil }
        return false
    }

    /// 预览下面那行说明。 它在**舞台外面**(壁纸底之下、卡片背景上),
    /// 跟 `OverlayEditorStage` / `NotchEditorStage` 那两块编辑台的 caption 同一个排法
    /// (`VStack(spacing: captionSpacing) { stage; caption }`)。之前它夹在壁纸条和通道
    /// 之间、靠一个 `Spacer` 顶着,壁纸一扩展下来这行灰字就会压在壁纸上读不清 —— 挪出去
    /// 同时解决了这件事,不需要给它另配一套白字加投影的配色。
    ///
    /// 不写宽度和模式:虚线边界直接把那一格画出来了
    /// (见 slotEdgeOutline —— 固定宽度时右边空一块、自适应时贴着文字收紧,模式也在里面),
    /// 具体数值在编辑台「最大宽度」那条滑杆右侧,写在这里是同一件事的第三遍重复。
    ///
    /// **留着的是滚动那一句** —— 它是这行字唯一说得出、而画面说不出的事:那一格的宽度看得见,
    /// "这句放不下、会横向滚动"看不见。别把"会滚动"说成"已截断",超宽时到底是滚还是截由
    /// 宽度决定,说反了正是让人觉得这个功能"怪怪的"的原因之一。
    ///
    /// presentation 由调用方(body)求值一次传进来 —— 它看着像存量属性,实际每次访问都做
    /// 一趟 NSString 测宽(性能审计,原来 body 一轮里被求值 2-3 次)。
    private func previewCaption(_ p: MenuBarMarqueeRenderer.Presentation) -> String {
        Self.willScroll(p) ? L10n.t("预览 · 本句会横向滚动") : L10n.t("预览")
    }

    /// 仿菜单栏那一条的高度。真菜单栏内容区约 22pt,这里取整到 24 留一点呼吸。
    static var cardHeight: CGFloat { 24 }

    /// 舞台(壁纸那一块)的高度。
    ///
    /// 拆开写是因为壁纸底、通道、圆角裁切都要用它。现在是 24 + 10 + 28 = **62**
    /// (仿菜单栏条 + 条与通道之间的呼吸 + 宽度调整条那条通道),加舞台外面那 6 + 15 的
    /// caption 一共 83。
    ///
    /// **从 76 降到 62**:删掉的是原来垫在仿菜单栏条**上面**的 14pt
    /// (`SectionPreviewMetrics.topPadding`)—— 「这里菜单栏没有贴合顶部」,理由和
    /// 那 14pt 为什么不该存在见 `stage`。这一页因此整体上移 14pt。
    /// (改版前那条"总高必须凑成 97,一动下面所有卡片就跟着跳"的说法只对了一半:要守的是
    ///  **高度是个常量、不随内容变**(caption 一行/两行、歌词滚不滚都不许改它),不是"必须
    ///  等于 97"这个具体数字 —— 那个数只是当年三条钉条共用总高留下的遗产,而另外两条钉条
    ///  就删完了。改这个常量只会让页面重排**一次**,不会抖。)
    private var stageHeight: CGFloat { Self.stageHeight(reservesWidthLane: reservesWidthLane) }

    private static func stageHeight(reservesWidthLane: Bool) -> CGFloat {
        cardHeight + SectionPreviewMetrics.bottomPadding + (reservesWidthLane ? widthLaneHeight : 0)
    }

    /// 舞台加底下那行说明的高度,编辑台按它给 `IsolatedPreview` 定高。
    static func totalHeight(reservesWidthLane: Bool) -> CGFloat {
        stageHeight(reservesWidthLane: reservesWidthLane) + SectionPreviewMetrics.captionSpacing + SectionPreviewMetrics.captionHeight
    }

    var body: some View {
        // presentation 一轮 body 只求值一次(caption 和歌词格共用),见 previewCaption 注释。
        let p = presentation
        return VStack(spacing: SectionPreviewMetrics.captionSpacing) {
            stage(p)
            // 别把"会滚动"说成"已截断" —— 超宽时到底是滚还是截,由宽度决定,说反了正是
            // 让人觉得这个功能"怪怪的"的原因之一。
            Text(previewCaption(p))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                // 钉住行高:caption 常态是一行,但"预览"和"预览 · 本句会横向滚动"来回切时
                // 不该让整块高度抖一下(同 stageHeight 上面那条不变量)。
                .frame(height: SectionPreviewMetrics.captionHeight)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .onReceive(PlaybackCoordinator.shared.$currentLine.removeDuplicates()) { currentLine = $0 }
        .onReceive(PlaybackCoordinator.shared.$displayTitle.combineLatest(PlaybackCoordinator.shared.$displayArtist)) {
            songTitleParts = ($0, $1)
        }
        // 逐字染色对表通道,跟 MenuBarStatusItem.syncKaraokeClock 订阅的是同四个源
        // (锚点/暂停位置/时间轴偏移/播放态),搬到这里重算是因为预览没有自己的
        // MenuBarStatusItem 实例可以复用那份订阅。
        .onReceive(PlaybackCoordinator.shared.$anchor) { anchor = $0 }
        .onReceive(PlaybackCoordinator.shared.$pausedPositionMs) { pausedPositionMs = $0 }
        .onReceive(PlaybackCoordinator.shared.$currentLyricsOffsetMs) { lyricsOffsetMs = $0 }
        .onReceive(PlaybackCoordinator.shared.$isPlayingNow) { isPlayingNow = $0 }
        .onReceive(PlaybackCoordinator.shared.$menuBarSongRowWidth) { songRowWidth = $0 }
        .onAppear { songWidthUse = PlaybackCoordinator.shared.trackMenuBarSlotWidth(while: Just(true)) }
        .onDisappear { songWidthUse = nil }
    }

    /// 舞台:一小片**屏幕顶端**——壁纸铺满整块,仿菜单栏那一条贴在它的上边缘,底下那条
    /// 通道里浮着宽度调整条。
    ///
    /// 从"只有仿菜单栏那一条有壁纸底、caption 和胶囊掉在卡片白底上"改成这样
    /// (「这里帮我把预览背景部分扩展到这下面,把下面的滑条包在里面,和灵动岛和
    /// 悬浮歌词设置一样」)。改完之后三块编辑台的舞台是同一个模型:一片桌面 + 贴在上面的
    /// 那个形态本体 + 舞台内的宽度调整条,caption 一律在舞台外面。
    ///
    /// 壁纸只画**一张**、由这一层负责,`menuBarStrip` 自己那份已经删掉了。两份各按各的
    /// 高度做 `scaledToFill` 缩放比必然对不上,同一张壁纸会在菜单栏条的下边缘露出一道接缝
    /// (悬浮歌词编辑台第七步为这件事付过一次代价,见 OverlayDesktopSurface 头注)。
    private func stage(_ p: MenuBarMarqueeRenderer.Presentation) -> some View {
        menuBarStrip(p)
            // 顶对齐、**上面不留任何边距**:菜单栏就在屏幕最上面,它上面不可能有桌面;
            // 下面剩下的才是桌面。
            //
            // 删掉了这里原有的 `.padding(.top, SectionPreviewMetrics.topPadding)`
            // (14pt)。「这里菜单栏没有贴合顶部」。那 14pt 是把壁纸
            // 从"只垫菜单栏那一条"扩展成"铺满整块舞台"时留下的:在那之前条子上方是卡片白底,
            // 14pt 只是块留白;壁纸铺满之后同样的 14pt 变成了**从菜单栏上方透出来的桌面**,
            // 于是仿菜单栏条看着像一张浮在桌面上的卡片 —— 而它演的恰恰是"贴死屏幕上沿"的
            // 那一条。别再加回来:任何"给条子上面留点呼吸"的改动都会把这个语义再破一次。
            .frame(height: stageHeight, alignment: .top)
            .frame(maxWidth: .infinity)
            .background(alignment: .top) { desktopSurface }
            .overlay(alignment: .bottom) { lane() }
            .overlay(alignment: .bottomLeading) {
                PreviewOffBadge(isOn: settings.showLyricsInMenuBar).padding(8)
            }
            // 顶直角、底圆角 —— 同一个理由的第二次应用:8pt 的顶圆角会把"贴死上沿"那一条的
            // 两个直角削圆,"这是屏幕最上面那一条"就说不出口了(灵动岛那块舞台为同一件事
            // 用的就是这个形状,见 docs/features/05-notch.md「舞台顶直角」那条)。
            // 形状直接复用灵动岛卡片那个 `NotchHangingShape`:名字带 Notch,画的其实是通用的
            // "顶直角 + 底圆角",与其再抄一份同样的 path 数学不如共用(它在
            // `NotchLyricsView.swift`,改那边记得两处一起看)。
            .clipShape(NotchHangingShape(bottomCornerRadius: 8))
            // 整块舞台按**真实菜单栏**的明暗渲染,不跟设置窗口走。
            //
            // 歌词颜色「跟随系统」= `labelColor` 这个动态色,在浅色的设置窗口里解析
            // 成黑、在深色菜单栏上是白,预览就会变成"菜单栏上白字、预览里黑字"。歌词那一层
            // 的 appearance 在 `MenuBarScrollingLabel.Representable` 里单独钉了,但**只钉它
            // 不够** —— 底下那层 `.ultraThinMaterial` 和 wifi/电池/时钟那几个参照物还跟着
            // 设置窗口走,结果会是"浅色的仿菜单栏条上压着白字",比原来还难读。整块一起换档,
            // 三样东西才是同一个菜单栏。
            .environment(\.colorScheme, menuBarAppearance.colorScheme)
    }

    /// 铺满舞台的那片桌面:屏幕**右上角**那一块,按屏幕上的真实比例(`DesktopWallpaperTopBand`)。
    ///
    /// 舞台演的是菜单栏右端(状态栏项、时钟),所以整屏宽的那一条靠右对齐、一点对一点,不缩放;
    /// 舞台顶边就是屏幕顶边,仿菜单栏条底下透出来的正是真菜单栏那一段后面的壁纸。
    /// 读不到壁纸时退回一块中性深色,不用 `OverlayDesktopSurface` 的棋盘格:菜单栏底下压的是桌面、不是透明。
    ///
    /// 16% 的薄纱只压仿菜单栏条下面那片桌面,条子本身留真实颜色(macOS 26 起真菜单栏全透明,见 `menuBarStrip`)。
    /// 薄纱横向始终铺满整宽:随宽度模式 / 宽度变形的遮罩会变成「改宽度把背景也改了」。见 06 章决策 77。
    private var desktopSurface: some View {
        ZStack(alignment: .top) {
            if case let .some(.some(band)) = wallpaper.topBand {
                GeometryReader { geo in
                    let w = max(band.size.width, geo.size.width)
                    Image(nsImage: band)
                        .resizable()
                        .frame(width: w, height: band.size.height * w / band.size.width)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
                        .clipped()
                }
            } else if wallpaper.topBand != nil {
                Color(nsColor: .textColor).opacity(0.14)
            }
            // 把这一小片屏幕压得别在设置页里太抢眼,同灵动岛那块舞台。
            VStack(spacing: 0) {
                if Self.stripShowsBareWallpaper { Color.clear.frame(height: Self.cardHeight) }
                Color(nsColor: .windowBackgroundColor).opacity(0.16)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { wallpaper.loadTopBand() }
    }

    /// macOS 26 起真菜单栏默认全透明、直接透出壁纸:仿菜单栏条不铺材质、也不压薄纱。更早的系统真菜单栏
    /// 自带一层半透明底,照旧铺 `.ultraThinMaterial`。
    private static var stripShowsBareWallpaper: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// 一小段仿菜单栏。**左端一枚苹果标**,歌词格和右边那几个参照物靠右 —— 跟真菜单栏上
    /// 状态栏项的位置一致(第三方状态栏项本来就都在右边)。结构跟灵动岛编辑台那条
    /// `NotchEditorStage.menuBarStrip` 到此同构。
    private func menuBarStrip(_ p: MenuBarMarqueeRenderer.Presentation) -> some View {
        HStack(spacing: 0) {
            // 最左边那颗苹果("在这个位置加一个经典的苹果图标,和系统的
            // 一样")。它跟右边那几个的职责**不是一回事**:右簇是"占多宽"的参照物,这一枚不参与
            // 任何度量,只负责让这一条一眼被认成菜单栏 —— 所以理由单独写在这儿,别并进下面
            // 右簇那句。灵动岛编辑台那条仿菜单栏就有这一枚了,这次是补齐菜单栏
            // 这一条。
            //
            // **必须自带 `.font` 和 `.foregroundStyle`**:这一条的那两个修饰符挂在下面
            // **内层右簇的 HStack** 上,外层这一层什么都没挂(跟灵动岛那条挂在外层不一样)。
            // 不自带的话它会继承设置页默认的 body 字体和全不透明 primary 色 —— 不报错,只是
            // 明显比右边那几个更大更黑。
            //
            // 字号 16 **不跟 `MenuBarMarqueeRenderer.font` 走**,这是这一条里唯一一处刻意
            // 脱钩,锚的是**真菜单栏实测墨迹**而不是字体:抓这台机器真菜单栏量到
            // 那颗苹果的墨迹是 12.50 × 15.50pt,而 `apple.logo` 配 `.system(size: 16)` 在这条
            // 24pt 的仿条里量出来也是 12.50 × 15.50pt(端到端复核:真开窗 + `screencapture -l`,
            // 因为 `.ultraThinMaterial` 必须由 window server 合成、离屏抓不到)。跟着
            // menuBarFont(恒 13pt)画只有 10.25 × 12.62;`Text("\u{F8FF}")` 更小,只有
            // 8.00 × 10.00 —— 比系统矮 35%、窄 36%,一眼就是小一号的苹果("真菜单栏是用
            // U+F8FF 拿到这个图形的"这个想当然的前提实测不成立,两者是同一套图形、不同 metric
            // 缩放)。**别顺手把它改回 `Font(MenuBarMarqueeRenderer.font)` 去"统一"。**
            //
            // 明度跟右簇同取 0.55,不是真菜单栏那样的全不透明:真菜单栏里苹果和状态项本来
            // 就是同一个 labelColor,这条预览既然把右簇压到 0.55,苹果单独画满会变成整条最重的
            // 东西、而右边 wifi/电池还是淡的,反而露馅(两档都实拍比过)。
            //
            // 垂直不用给偏移:16pt 的符号盒(15×18)在 24pt 条里居中后墨迹中心 12.13,时钟文字
            // 墨迹中心 12.375,差 0.25pt —— 比系统自己那条(差 0.50pt)还准。
            // 12 是跟右簇 `.padding(.trailing, 12)` 对称来的。
            Image(systemName: "apple.logo")
                .font(.system(size: 16))
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.55))
                .padding(.leading, 12)
                // 这一条里给辅助技术的只有可点区域(和通道里的宽度条),画出来的东西各自藏掉。
                .accessibilityHidden(true)
            // 这个 Spacer 别删:它把歌词格顶到右边,那是对真机的还原(第三方状态栏项都在
            // 右边)。它原来还兼任这一条的左边距,现在左边距由上面那枚苹果自己的 padding 提供,
            // 这里的 12 剩下的作用是"苹果和歌词格之间至少留这么多"。
            Spacer(minLength: 12)
            // 放在菜单栏正中时歌词格挪到整条中间(下面的 overlay),这里只留状态栏那一格剩下的图标。
            if centerInUse {
                Group {
                    if let source = MenuBarIconArtwork.currentSource(), let cover = MenuBarIconArtwork.iconImage(
                        source: source, style: settings.menuBarIconStyle, size: settings.menuBarIconSize) {
                        Image(nsImage: cover)
                    } else {
                        MenuBarIconStyleImage(style: settings.menuBarIconStyle, size: settings.menuBarIconSize)
                            .foregroundStyle(Color(nsColor: .labelColor).opacity(0.55))
                    }
                }
                .accessibilityHidden(true)
                .overlay { hotspot(.statusIcon) }
            } else {
                outlinedLyricsSlot(p)
            }
            // 右边这几个只是参照物,让"歌词占了菜单栏多宽"看得出来。用真实时钟而不是
            // 写死一个时间 —— 假数据会让人下意识觉得这块预览"不是真的"。
            HStack(spacing: 11) {
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Text(Date(), style: .time)
            }
            .font(Font(MenuBarMarqueeRenderer.font))
            .foregroundStyle(Color(nsColor: .labelColor).opacity(0.55))
            .accessibilityHidden(true)
            .padding(.leading, 14)
            .padding(.trailing, 12)
        }
        .frame(height: Self.cardHeight)
        .frame(maxWidth: .infinity)
        .overlay {
            if centerInUse { outlinedLyricsSlot(p) }
        }
        // 壁纸**不在这一层**:它由 `desktopSurface` 铺满整块舞台(两份各按各的高度缩放,菜单栏条的下边缘会露出
        // 一道接缝,见 `stage` 头注)。这一条只按系统决定要不要压材质(`stripShowsBareWallpaper`):
        // macOS 26 起不压,透出的就是真菜单栏那一段的颜色;更早的系统压 `.ultraThinMaterial`,别换成 `.bar`
        // —— `.bar` 在浅色外观下几乎不透明,会把壁纸糊成一块灰。
        .background { if !Self.stripShowsBareWallpaper { Rectangle().fill(.ultraThinMaterial) } }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    /// 歌词格连同它那圈虚线边界与上限标记。
    private func outlinedLyricsSlot(_ p: MenuBarMarqueeRenderer.Presentation) -> some View {
        lyricsSlot(p)
            // 歌词格里是 AppKit 视图,不关掉它自己的点按,盖在上面的可点区域收不到点击。
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay { slotHotspots }
            // 左右各加 3pt 让虚线离文字有点呼吸空间(不加的话虚线会贴着文字,观感不好)——
            // 虚线因此比 windowWidth 本身宽了 6pt,跟"这一格
            // 恒等于真实宽度"这条不变量有一点点出入,但这一圈线本来就是给人看的示意
            // (真实数值在编辑台「最大宽度」滑杆那边,见 previewCaption 的注释),几个点的
            // 松量换来不贴脸的观感,划得来。
            .padding(.horizontal, 3)
            // 虚线只框**歌词那一格**,不含旁边那枚进度图标。这一圈的
            // 职责是回答"这一格有多宽"=用户设的「最大宽度」(见 slotEdgeOutline 头注),
            // 把图标一起框进去,这个数就对不上滑杆上的读数了。做法:按歌词自身的宽度画、
            // 贴在图标的**对侧**;没开图标时它就等于整块宽度,跟改动前逐点相同。
            .overlay(alignment: previewIconBadge?.position == .leading ? .trailing : .leading) {
                slotEdgeOutline
                    .frame(width: lyricsSlotWidth(p) + 6)
                    // 上限标记从这一格的左缘往外画(菜单栏项由右往左长),见 widthHeadroomMarker。
                    .overlay(alignment: .leading) {
                        widthHeadroomMarker(slotWidth: lyricsSlotWidth(p))
                    }
            }
    }

    /// 预览上能点的几块,各开编辑台的哪个浮层(06 章决策 69)。主行开「字体」,副行和歌词旁的图标开「内容」(副行、
    /// 图标的开关都在那里),同悬浮歌词编辑台主行开「文字」、读音 / 译文这些行开「内容」;正中时右边那枚图标开「布局」
    /// (歌词放在图标旁还是正中)。「颜色」「行为」没有对应的一块,从工具栏进。
    private enum Hotspot: Hashable {
        case mainLine, secondaryLine, icon, statusIcon

        var group: MenuBarSettingsGroup {
            switch self {
            case .mainLine: return .font
            case .secondaryLine, .icon: return .content
            case .statusIcon: return .layout
            }
        }
    }

    /// 旁白读的那一句。单行时主行那一块就是整格歌词,只读「打开「字体」设置」;其余带上这一块的名字。
    private func hotspotLabel(_ spot: Hotspot) -> String {
        let open = String(format: L10n.t("打开「%@」设置"), spot.group.title)
        let region: String?
        switch spot {
        case .mainLine: region = twoRows ? L10n.t("主行") : nil
        case .secondaryLine: region = L10n.t("副行")
        case .icon: region = L10n.t("歌词旁的图标")
        case .statusIcon: region = L10n.t("菜单栏图标")
        }
        return region.map { "\($0) · \(open)" } ?? open
    }

    /// 歌词格上的可点区域:主行、副行(双排时上下各占一半,读音在上时两块跟着换上下)、歌词旁的图标
    /// (靠哪边就占哪一段,宽同 `reservedIconWidth`)。
    private var slotHotspots: some View {
        let iconOnLeading = previewIconBadge?.position == .leading
        return HStack(spacing: 0) {
            if reservedIconWidth > 0, iconOnLeading { hotspot(.icon).frame(width: reservedIconWidth) }
            VStack(spacing: 0) {
                if readingOnTop { hotspot(.secondaryLine) }
                hotspot(.mainLine)
                if twoRows, !readingOnTop { hotspot(.secondaryLine) }
            }
            if reservedIconWidth > 0, !iconOnLeading { hotspot(.icon).frame(width: reservedIconWidth) }
        }
    }

    /// 一块可点区域:平时透明,悬停或浮层开着时描一圈白色虚线细框 + 极淡的白底,指针换成手形;点一下在这一块下面弹出
    /// 对应的浮层,不压在仿菜单栏这一条上。线型、透明度同触控栏预览的可点区域(`TouchBarPreviewStage.hotspot`),白色
    /// 不跟深浅色走,理由同 `slotEdgeOutline`。框往外多画 2pt,点按范围不扩:双排两行上下紧挨着,扩了会互相盖住。
    @ViewBuilder
    private func hotspot(_ spot: Hotspot) -> some View {
        if opensSettingsPopovers {
            let lit = hoveredHotspot == spot || presentedHotspot == spot
            Color.clear
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(lit ? 0.07 : 0))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.white.opacity(lit ? 0.7 : 0),
                                              style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .shadow(color: .black.opacity(lit ? 0.55 : 0), radius: 1)
                        .padding(-2)
                }
                .onHover { inside in
                    if inside {
                        hoveredHotspot = spot
                        NSCursor.pointingHand.push()
                    } else {
                        if hoveredHotspot == spot { hoveredHotspot = nil }
                        NSCursor.pop()
                    }
                }
                // 指针还停在上面时这块被拿掉(关掉副行 / 图标、改了歌词位置),离开事件不会来:在这里把手形指针弹掉。
                .onDisappear {
                    if hoveredHotspot == spot {
                        hoveredHotspot = nil
                        NSCursor.pop()
                    }
                }
                .onTapGesture { presentedHotspot = spot }
                .animation(.easeOut(duration: 0.12), value: lit)
                .popover(isPresented: Binding(
                    get: { presentedHotspot == spot },
                    set: { shown in if !shown, presentedHotspot == spot { presentedHotspot = nil } }),
                         arrowEdge: .bottom) {
                    // 浮层随挂它的视图继承环境:舞台换成了菜单栏的明暗,不换回窗口那一份,字和底会是同一档、读不清。
                    spot.group.popoverContent()
                        .environment(\.colorScheme, colorScheme)
                }
                .accessibilityElement()
                .accessibilityLabel(hotspotLabel(spot))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { presentedHotspot = spot }
        }
    }

    /// 歌词那一格的虚线边界("跟悬浮歌词一样把清晰的边界用虚线画出来")。
    ///
    /// 套在 `lyricsSlot` 上,所以**不用自己算宽度** —— 那一格的 frame 本来就恒等于
    /// 「最大宽度」(`.fixed` 分支)或文字自然宽度(`.text` 分支),虚线贴着它画出来的就是
    /// 真实边界。顺带把两种宽度模式的差别也画出来了:固定宽度时虚线框右边空出一块,
    /// 自适应时虚线贴着文字收紧 —— 这正是原来 caption 里那句话在说的事(见 previewCaption)。
    ///
    /// 配色照 `OverlayEditorStage.windowEdgeOutline` 那条老规矩:**固定白色 + 黑色投影,
    /// 不跟深浅色模式走**。理由在这里同样成立 —— 这一格压在 `DesktopWallpaperSample` 那张
    /// 真实壁纸上(再压一层 `.ultraThinMaterial`),底色什么样完全不受 App 控制,语义色
    /// (primary/secondary)在浅壁纸上会直接读不出来;投影负责在亮壁纸上给白线兜一圈暗轮廓。
    ///
    /// 透明度取 0.6 而不是悬浮歌词那条的 0.5:那一圈是常驻在**用户真实桌面**上的,画满了
    /// 会变成一个"假窗口边框"(真窗口并没有边),所以刻意克制;这一圈在**预览**里、而且是
    /// 它接替了 caption 去回答"这一格有多宽",读不清就等于什么都没说。
    ///
    /// 没有悬浮歌词那条"拖动宽度时提亮到 0.95"的联动:那需要把「最大宽度」滑杆的
    /// onEditingChanged 一路传到这里,而滑杆现在住在 `MenuBarEditorStage`(另一个文件、
    /// 另一个所有者)。真需要再补,属于加法。
    private var slotEdgeOutline: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .shadow(color: .black.opacity(0.55), radius: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// 自适应模式下「最大宽度」那条上限,画在歌词格左缘之外。
    ///
    /// 「这个页面的宽度调整在自适应模式下预览里面其实看不出来效果啊」。判据确实
    /// 如此 —— 自适应下这一格的宽度是 `min(最大宽度, 句宽)`(见 `adaptiveWindowWidth`),
    /// 所以**只有这一句比设定值还宽时,拖滑杆才会改变画面**。实测预览那句示例主行 137.6pt、
    /// 副行 127.2pt,临界点约 138pt,而滑杆区间是 80…600 —— **138 以上那 77% 的行程,预览里
    /// 一个像素都不动**;中文示例句「这里是一句歌词示例」才 98.4pt,死区 84%。
    ///
    /// 补的就是这一段:把上限本身画出来。虚线框仍然只回答"这一句现在占多宽",这条线回答
    /// "还能长到哪儿、再长就开始滚",两者之间那块淡底是余量。**整条滑杆因此全程都有反馈**。
    ///
    /// 往**左**画:菜单栏状态项是从右往左长的(`lyricsSlot` 前面那个 Spacer 把这一格顶到右边
    /// 就是在还原这件事),余量只可能在左侧。
    ///
    /// 顶到上限时什么都不画。那一刻走的是 `.fixed` 分支、这一格恒等于最大宽度,余量为 0,
    /// 再画一条就是两条重叠的线。固定宽度模式同理,而且那一档本来就没有"上限"这个概念可言 ——
    /// 判据里显式挡一道,不靠 `headroom > 1` 顺带挡住。
    ///
    /// 上限比预览条还宽时(600pt 的极端值撞上窄设置窗),这条线会被卡片的 `clipShape` 裁掉。
    /// 没有为它做"贴边显示":那等于在"你设的宽度比整条菜单栏还宽"这个取值上撒谎,裁掉才是
    /// 实话。真实歌词句在 100~320pt 之间,常用区间里它一直看得见。
    ///
    /// 配色跟 `slotEdgeOutline` 同一条老规矩(固定白色 + 黑投影,不跟深浅色模式走,理由见那边)。
    /// 线比虚线框淡一档、而且是实线:它不是另一个框的边,读者不该把两者看成同一种东西。
    /// 起点跟着虚线框的左缘走,所以它跟框一样带着那 3pt 呼吸松量 —— 两条线的口径一致。
    @ViewBuilder
    private func widthHeadroomMarker(slotWidth: CGFloat) -> some View {
        let headroom = MenuBarMarqueeRenderer.lyricsMaxWidth(settings) - slotWidth
        if settings.menuBarLyricsWidthMode == .adaptive, !centerInUse, headroom > 1 {
            ZStack(alignment: .leading) {
                // 余量区:淡到只够读出"这里还能长",不跟虚线框抢注意力。
                Rectangle().fill(Color.white.opacity(0.10))
                Rectangle().fill(Color.white.opacity(0.45)).frame(width: 1)
            }
            .frame(width: headroom)
            .offset(x: -headroom)
            .shadow(color: .black.opacity(0.55), radius: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// 歌词那一格。宽度恒等于设置里的「显示宽度」,跟真状态栏项一致(那边靠一张固定尺寸的
    /// 透明占位图把 footprint 跟内容脱钩,见 MenuBarStatusItem.showFixedWidth)。
    ///
    /// 短句右边空出一块是**正常的**,真菜单栏上就是这样 —— 那正是固定宽度换来的稳定:
    /// 长短句来回切,这一项和右边的图标都不会动。
    ///
    /// (这一段反复过两次:先是两条分支都钉成上限宽 → 那时语义还是"上限",
    /// 于是预览空一大片而真机不空,是真偏差;改成按文字自然宽度之后语义对上了,但用户
    /// 随即指出真机上那种伸缩本身就难看,于是把设置改成固定宽度,两边又都钉死了。)
    @ViewBuilder
    private func lyricsSlot(_ presentation: MenuBarMarqueeRenderer.Presentation) -> some View {
        switch presentation {
        case .text(let visible):
            // 自适应模式下装得下的句子(以及宽度设成 0 的退化路径)。真机上这两种都是
            // 交给按钮自己画文字,宽度跟着文字走 —— 这里的 fixedSize() 就是那个行为。
            //
            // 跟真机同一条岔路(见 MenuBarStatusItem.refresh 的 .text 分支):这句
            // 真有逐字数据要染时,button.title 画不出叠色,改走跟 .fixed 一样的图层渲染,
            // 窗口宽就取文字自身宽 —— footprint 跟 Text(visible).fixedSize() 逐像素一致。
            // visible != fullText 只发生在宽度设成 0 的截断退化路径,那里不染(跟真机一致)。
            // 判据多了一个 `previewIconBadge != nil`,跟真机同步:一枚要按
            // 进度半染色的图标同样塞不进按钮自绘那条路,所以开着图标时装得下的句子也改走
            // 图层渲染(见 MenuBarStatusItem.refresh 的 .text 分支)。
            // 判据再多一个 `twoRows`,同样跟真机同步:button.title 只能画一行。格子比文字宽时也走图层
            // (button.title 恒居中,自适应一律贴左)。判据跟真机是同一个函数。
            let w = adaptiveWindowWidth(for: visible)
            if visible == fullText, MenuBarSlotPolicy.adaptiveDrawsWithLayers(
                hasFillPath: karaokeFillPath != nil, hasIcon: previewIconBadge != nil, twoRows: twoRows,
                windowWidth: w, textWidth: MenuBarMarqueeRenderer.width(of: visible, font: mainFont),
                inlineTranslation: composedText.translationStart != nil,
                rainbow: AppSettings.shared.menuBarLyricsRainbow) {
                MenuBarScrollingLabel.Representable(
                    text: visible, windowWidth: w, pacing: nil, fillPath: karaokeFillPath,
                    followPath: followReadingPath, karaokePositionMs: karaokePositionMs,
                    karaokeRate: anchor?.rate ?? 0, karaokePlaying: isPlayingNow,
                    icon: previewIconBadge, progressPositionMs: progressPositionMs,
                    progressDurationMs: progressDurationMs,
                    secondaryText: secondaryText, secondaryKind: secondaryKind,
                    inlineTranslationStart: composedText.translationStart)
                    .frame(width: w + reservedIconWidth, height: rowsHeight)
            } else {
                // 跟本体 showStaticText 同一套:字重按这段文字取、颜色走「文字颜色」设置(空 = 系统文字色)。
                Text(visible)
                    .font(Font(MenuBarMarqueeRenderer.font(for: visible)))
                    .foregroundStyle(Color(nsColor: MenuBarScrollingLabel.textColor(
                        hex: settings.menuBarLyricsTextColorHex, highlighted: false)))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: MenuBarMarqueeRenderer.lineHeight)
            }
        case .fixed(let text, let windowWidth, let pacing):
            MenuBarScrollingLabel.Representable(
                text: text, windowWidth: windowWidth, pacing: pacing,
                fillPath: karaokeFillPath, followPath: followReadingPath,
                karaokePositionMs: karaokePositionMs,
                karaokeRate: anchor?.rate ?? 0, karaokePlaying: isPlayingNow,
                icon: previewIconBadge, progressPositionMs: progressPositionMs,
                progressDurationMs: progressDurationMs,
                secondaryText: secondaryText, secondaryKind: secondaryKind,
                inlineTranslationStart: composedText.translationStart,
                alignmentOverride: centerInUse ? .center : nil)
                .frame(width: windowWidth + reservedIconWidth, height: rowsHeight)
        }
    }
}
