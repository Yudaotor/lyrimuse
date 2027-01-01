import CoreGraphics
import LyrimuseCoreBase

/// 灵动岛渲染和布局共用一份字体测量结果。纯布局调用默认使用 13pt / 11pt 系统字体。
public struct NotchTextMetrics: Equatable, Sendable {
    public let fontSize: CGFloat
    public let mainHeight: CGFloat
    public let secondaryHeight: CGFloat

    public init(fontSize: CGFloat, mainHeight: CGFloat, secondaryHeight: CGFloat) {
        self.fontSize = fontSize
        self.mainHeight = mainHeight
        self.secondaryHeight = secondaryHeight
    }

    /// 音符的字面比汉字高，缩一档，默认小字号仍保留原先的 10pt。
    public var trackNoteSize: CGFloat { max(10, (fontSize * 0.7).rounded()) }

    public var previewScale: CGFloat {
        min(1, NotchLyricRowMetrics.secondaryFontSize(forMain: fontSize) / max(1, fontSize))
    }

    /// 展开与收起共用主行、副行的行框。字形的自然高度只用于排字，不增加行间距。
    public var lyricMainHeight: CGFloat { NotchLyricRowMetrics.mainLineHeight(fontSize: fontSize) }
    public var lyricPreviewHeight: CGFloat { NotchLyricRowMetrics.secondaryLineHeight(forMain: fontSize) }

    public static let standard = NotchTextMetrics(fontSize: NotchLyricRowMetrics.defaultMainFontSize,
                                                   mainHeight: 16, secondaryHeight: 13)
}

/// 灵动岛 hover 展开区的高度算术。
///
/// 放在 LyrimuseCore 而不跟 `NotchMetrics` 的其它常量待在一起:那个类型在 App target 里(要用 SwiftUI),
/// 而 selftest 只依赖 LyrimuseCore,这几个数值要被断言钉住。`NotchMetrics` 只转发到这里,只有一份实现。
public enum NotchExpandedMetrics {
    /// 播放控制那一段:三键 22 + 底边距 10 + 3pt 余量。
    /// `alignment: .top` 下这一段不够高会直接把最下面那排三键裁掉。
    ///
    /// 由用户开关 `notchExpandedShowsControls` 决定有没有(`height` 的 `hasControls`),跟下一句预览 / 迷你进度条那两个
    /// 曲目级数据信号不是一类:设置一变控制器就重算几何,`maxHeight` 的 `hasControlsPossible` 直接传当前设置值。
    public static let controlsBlock: CGFloat = 35
    /// 下一句歌词预览沿用副行行高，另加 4pt 间距。
    public static func lyricPreviewBlock(text: NotchTextMetrics) -> CGFloat {
        text.secondaryHeight + 4
    }
    /// 迷你进度条:槽 6+3 + 时间行 11 + 间距 4。
    public static let scrubberBlock: CGFloat = 24

    /// 展开区**此刻**该有多高 —— 按里面真正会渲染的东西算。
    ///
    /// 下一句歌词预览(没歌词就没有)、迷你进度条(没时长就没有,见 NotchScrubber 的两个分支)、播放控制三样按段累加;
    /// 默认字号下三样齐 = 35+17+24 = 76。
    ///
    /// `hasLyricPreview`/`hasScrubber` 两个入参刻意是**曲目级**信号(这首歌有没有歌词 /
    /// 有没有时长),不是"下一句此刻是不是空的"。用后者会让最后一句唱完时卡片突然矮一行、
    /// 下一首又长回来,肉眼是抽动;曲目级信号在一首歌里恒定。代价是"有歌词但此刻恰好没有
    /// 下一句"时预留的那一行是空的 —— 稳定压倒紧凑,这是有意的取舍。
    ///
    /// `hasControls`性质不一样:它是**用户设置**(播放控制键要不要显示),
    /// 不是曲目级数据信号——跟 `trackInfoHeight` 同一类,见 `controlsBlock` 声明处的注释。
    ///
    /// `trackInfoHeight`(「曲目信息头部」——展开区里可选的歌名/歌手/专辑
    /// 那一块)是第三个维度,但**性质跟前两个不一样**:前两个是曲目级数据信号,这个是
    /// **用户设置**的派生值(见 `trackInfoHeight(showsArtwork:showsTitle:showsArtist:showsAlbum:)`)。
    /// 调用方(`NotchExpandedMetrics.trackInfoHeight`)按当前设置现算好传进来,这个函数不
    /// 关心它是怎么来的,只管加不加、加多少 —— 跟 `hasLyricPreview`/`hasScrubber` 一样是
    /// "只加一次、且这次的间距已经包含在值里"的一整块,0 表示这块完全不占地方(不渲染)。
    ///
    /// 头部占用 `trackInfoHeight + trackInfoTopSpacing + trackInfoSpacing`——**两份**
    /// 间距,不是一份,而且 **两份不再同值**:
    /// 一份贴在上边(`trackInfoTopSpacing`,离 topRow;现象是"标题首行贴到上面
    /// 边了",头部紧挨在 topRow 下面、原来零间距),一份贴在下边(`trackInfoSpacing`,
    /// 离下面歌词行,加这块之前就有)。渲染那侧(`NotchLyricsView.trackInfoHeader`)只在
    /// **内容顶部**加一次 `.padding(.top: trackInfoTopSpacing)`——`.frame(alignment: .top)`
    /// 已经把内容锚在分配到的这块高度的顶部,上下各留一份间距的效果因此不需要在视图那侧
    /// 显式凑两次 padding,只要这里的高度算术把两份都算进去、视图那侧把 topRow 与内容之间
    /// 那一份实现出来即可。
    public static func height(
        hasLyricPreview: Bool, hasScrubber: Bool, hasControls: Bool = true, trackInfoHeight: CGFloat = 0,
        text: NotchTextMetrics = .standard
    ) -> CGFloat {
        var h: CGFloat = hasControls ? controlsBlock : 0
        if hasLyricPreview { h += lyricPreviewBlock(text: text) }
        if hasScrubber { h += scrubberBlock }
        if trackInfoHeight > 0 { h += trackInfoHeight + trackInfoTopSpacing + trackInfoSpacing }
        return h
    }

    // MARK: - 曲目信息头部

    /// 头部跟下面歌词之间的间距。不能小于歌词行距的两倍(`lyricListLineSpacing`):比歌词行与行之间的空隙还窄时,
    /// 灰色的专辑名看着就是歌词的第一行(05 章决策 113)。
    public static let trackInfoSpacing: CGFloat = 14

    /// 头部跟**上面** topRow 之间的间距(封面 + 歌名 / 歌手 / 专辑那一整块离刘海的距离)。
    public static let trackInfoTopSpacing: CGFloat = 12
    /// 头部里封面缩略图的边长——跟歌词行尾端那枚同一档(`NotchMetrics.artworkSide` 的
    /// 上限 32),两处都在同一张卡片里,没理由长得不一样大。
    public static let trackInfoArtworkSide: CGFloat = 32
    /// 封面旁的歌名和歌手沿用紧凑字号，独立于居中的换歌提示和歌词。
    public static let trackInfoTitleLineHeight: CGFloat = 14
    public static let trackInfoArtistLineHeight: CGFloat = 12
    public static let trackInfoAlbumLineHeight: CGFloat = 11
    /// 文字块内部,行与行之间的间距(跟耳朵/歌词那些跑马灯文字的紧凑行距是同一个尺度)。
    public static let trackInfoLineSpacing: CGFloat = 1
    /// 头部右侧那排「快捷操作」按钮(搜索歌词、显示歌词、设置、关闭)的高度。22 = 展开区播放控制三键的
    /// 命中尺寸(`NotchLyricsView.expandedContent` 里 `controlButton(hitSize: 22)`),同一张卡上
    /// 的图标键用同一档。它参与头部高度的 `max`:四个曲目信息项全关、只开快捷操作时,头部退化成
    /// 一条 22pt 高、靠右的按钮行。
    public static let trackInfoActionsHeight: CGFloat = 22
    /// 快捷操作排成两行时行与行之间的距离。
    public static let trackInfoActionRowSpacing: CGFloat = 2

    /// 曲目信息头部要占多高 —— 四个开关(封面/歌名/歌手/专辑)现算,不查表。
    ///
    /// 头部封面是**自己**的一枚,跟歌词行末尾那枚(`notchLyricRowShowsArtwork`,只影响歌词行内部排列、不进这里的算术)
    /// 是两个独立开关。它固定贴文字块左边、没有位置可选,所以高度只要「封面和文字块谁更高」的 `max`。
    ///
    /// 每一项的高度只看"这个开关开没开",不看"这首歌这个字段是不是空字符串/有没有
    /// 封面数据"——跟 `height(hasLyricPreview:hasScrubber:)` 那条"曲目级信号,不是此刻
    /// 有没有内容"的纪律同源:开关是稳定的会话级配置,按它留出的高度不该因为某一首歌
    /// 恰好没有专辑名/封面就抽一下。
    ///
    /// `showsActions`:头部右侧那排快捷操作按钮。跟封面一样是**并排**的第三块,
    /// 取 `max` 不取和 —— 三行文字(14+12+11+2 = 39)本来就比它(22)高,常见配置下开关它不改高度;
    /// 只有文字项全关(或只开一两行矮的)时它才是决定高度的那一块。
    ///
    /// `actionRows`:快捷操作用了几行(`NotchQuickSlots.usedRowCount`),两行 = 22 + 2 + 22 = 46,比三行文字高,这时头部按它留。
    public static func trackInfoHeight(showsArtwork: Bool, showsTitle: Bool, showsArtist: Bool, showsAlbum: Bool,
                                       showsActions: Bool = false, actionRows: Int = 1) -> CGFloat {
        var textHeight: CGFloat = 0
        var lineCount = 0
        if showsTitle { textHeight += trackInfoTitleLineHeight; lineCount += 1 }
        if showsArtist { textHeight += trackInfoArtistLineHeight; lineCount += 1 }
        if showsAlbum { textHeight += trackInfoAlbumLineHeight; lineCount += 1 }
        if lineCount > 1 { textHeight += CGFloat(lineCount - 1) * trackInfoLineSpacing }
        let artworkHeight: CGFloat = showsArtwork ? trackInfoArtworkSide : 0
        let rows = CGFloat(max(1, actionRows))
        let actionsHeight: CGFloat = showsActions ? rows * trackInfoActionsHeight + (rows - 1) * trackInfoActionRowSpacing : 0
        return max(artworkHeight, textHeight, actionsHeight)
    }

    // MARK: - 多行歌词

    /// 「多行歌词」可选的行数(`AppSettings.notchExpandedLyricListLines`)。
    public static let lyricListLineCounts = [3, 5, 7]
    public static let defaultLyricListLineCount = 5
    public static let lyricListLineSpacing = NotchLyricRowMetrics.lineSpacing

    /// 当前句优先于提前滚动的下一句。开场给首句留位，间奏则由圆点占据这个位置。
    public static func lyricListFocus(current: Int?, scroll: Int?, gap: Int?) -> Int? {
        if let gap { return gap < 0 ? 0 : nil }
        return current ?? scroll ?? 0
    }

    /// 和收起时一样，主行与预览行之间只留一份间距。另有译文或读音时给它单独留位。
    public static func lyricListPitch(secondaryRow: Bool, text: NotchTextMetrics = .standard, preview: Bool = false) -> CGFloat {
        let line = preview ? text.lyricPreviewHeight : text.lyricMainHeight
        return line + lyricListLineSpacing + (secondaryRow ? lyricListLineSpacing + text.secondaryHeight : 0)
    }

    public static func clampedLyricListLineCount(_ count: Int) -> Int {
        lyricListLineCounts.min { abs($0 - count) < abs($1 - count) } ?? defaultLyricListLineCount
    }

    /// 中间一个正文行框，上下都是预览行框。长句折行时列表高度不变。
    public static func lyricListHeight(lineCount: Int, secondaryRow: Bool,
                                       text: NotchTextMetrics = .standard) -> CGFloat {
        let pitch = lyricListPitch(secondaryRow: secondaryRow, text: text)
        let preview = lyricListPitch(secondaryRow: secondaryRow, text: text, preview: true)
        return pitch + CGFloat(clampedLyricListLineCount(lineCount) - 1) * preview
    }

    /// 当前句滚到视口从上往下的哪个比例(传给图层列表,含义同它的 `activeAnchor`:行内这个比例的点对到视口这个比例处)。
    /// 让当前句上面正好放下 (行数 − 1) / 2 整行(3 行时上一句、当前句、下一句各占一行),不按歌词窗口的 37%:
    /// 视口只有几行高时 37% 会把上一句顶出去半截(05 章决策 112)。
    public static func lyricListActiveAnchor(lineCount: Int, secondaryRow: Bool,
                                             text: NotchTextMetrics = .standard) -> CGFloat {
        let height = lyricListHeight(lineCount: lineCount, secondaryRow: secondaryRow, text: text)
        return lyricListPlacement(height: height, secondaryRow: secondaryRow, text: text).activeAnchor
    }

    /// 列表上下边渐隐的宽度:行距的一半,只淡掉行与行之间那道缝,不吃进整行的字。
    public static let lyricListEdgeFade: CGFloat = lyricListLineSpacing / 2

    /// 多行歌词在这一格里的摆法(比例都按视口高度):当前句锚位,上下边渐隐的四个停靠点,间奏「•••」那一排占多高。
    public struct LyricListPlacement: Equatable, Sendable {
        public let activeAnchor: CGFloat
        public let topClear: CGFloat
        public let topOpaque: CGFloat
        public let bottomOpaque: CGFloat
        public let bottomClear: CGFloat
        /// 间奏「•••」那一排占的高度:跟一句歌词一样高(点在里面竖直居中),间奏时停在当前句那一格,上下仍是整行。
        /// 比一句矮时列表底边会露出下一句的上半截(05 章决策 149)。
        public let gapRowHeight: CGFloat
    }

    /// 这一格放得下几整行就排几行,当前句上面放 (行数 − 1) / 2 整行,渐隐只淡行距那道缝(`lyricListActiveAnchor` /
    /// `lyricListEdgeFade`)。间奏「•••」和前奏里的第一句都停在当前句那一格,所以「•••」那一排按一整行的高度排。格高按「带小字」定、这首歌却一句小字都没有时行距变小、放不满整数行:多出来的那截平分到上下、
    /// 整段透明,边上不露半截行。格高正好是整数行时跟 `lyricListActiveAnchor` 一致。
    public static func lyricListPlacement(height: CGFloat, secondaryRow: Bool,
                                          text: NotchTextMetrics = .standard) -> LyricListPlacement {
        let pitch = lyricListPitch(secondaryRow: secondaryRow, text: text)
        let rowHeight = pitch - lyricListLineSpacing
        guard height >= pitch else {
            return LyricListPlacement(activeAnchor: 0, topClear: 0, topOpaque: 0, bottomOpaque: 1, bottomClear: 1,
                                      gapRowHeight: rowHeight)
        }
        let previewPitch = lyricListPitch(secondaryRow: secondaryRow, text: text, preview: true)
        let previews = Int((height - pitch) / previewPitch + 1e-6)
        let margin = max(0, (height - pitch - CGFloat(previews) * previewPitch) / 2)
        let currentTop = margin + CGFloat(previews / 2) * previewPitch
        let opaque = min(0.5, (margin + lyricListEdgeFade) / height)
        return LyricListPlacement(activeAnchor: currentTop / (height - rowHeight),
                                  topClear: margin / height, topOpaque: opaque,
                                  bottomOpaque: 1 - opaque, bottomClear: 1 - margin / height,
                                  gapRowHeight: rowHeight)
    }

    /// 列表里的一行字(折行后的每一行各算一行)在视口里的上下沿。
    public struct LyricListTextLine: Equatable, Sendable {
        public let top: CGFloat
        public let bottom: CGFloat
        /// 是不是当前句的:它再长也不藏。
        public let isCurrent: Bool

        public init(top: CGFloat, bottom: CGFloat, isCurrent: Bool) {
            self.top = top
            self.bottom = bottom
            self.isCurrent = isCurrent
        }
    }

    /// 上下边渐隐的四个停靠点,比例按视口高度。
    public struct LyricListFade: Equatable, Sendable {
        public let topClear: CGFloat
        public let topOpaque: CGFloat
        public let bottomOpaque: CGFloat
        public let bottomClear: CGFloat

        public init(topClear: CGFloat, topOpaque: CGFloat, bottomOpaque: CGFloat, bottomClear: CGFloat) {
            self.topClear = topClear
            self.topOpaque = topOpaque
            self.bottomOpaque = bottomOpaque
            self.bottomClear = bottomClear
        }
    }

    /// 一行字被边切掉不到这么多不算露不全:行框上下本来就有这点空,字形碰不到。
    static let lyricListClipTolerance: CGFloat = 2

    /// 有句子折行时按每句一行算的摆法对不齐,边上会露出半行字:把渐隐挪到露不全的那一行外面,那一行整行看不见。
    /// 当前句不藏;没有露不全的、或者一整行都放不下时原样返回 `base`。
    public static func lyricListFade(_ base: LyricListFade, height: CGFloat, lines: [LyricListTextLine]) -> LyricListFade {
        guard height > 0 else { return base }
        let seen = lines.filter { $0.bottom > lyricListClipTolerance && $0.top < height - lyricListClipTolerance }
        let cutTop = seen.filter { !$0.isCurrent && $0.top < -lyricListClipTolerance }.map(\.bottom).max()
        let cutBottom = seen.filter { !$0.isCurrent && $0.bottom > height + lyricListClipTolerance }.map(\.top).min()
        guard cutTop != nil || cutBottom != nil,
              seen.contains(where: { $0.top >= (cutTop ?? -.infinity) && $0.bottom <= (cutBottom ?? .infinity) }) else { return base }
        var fade = base
        if let y = cutTop, y / height > base.topClear {
            // 紧挨着的下一行从 `next` 起:渐隐只占两行之间那道缝,不吃进它的字。
            let next = seen.map(\.top).filter { $0 >= y }.min() ?? y + lyricListEdgeFade
            fade = LyricListFade(topClear: y / height, topOpaque: min(1, max(y + 1, min(next, y + lyricListEdgeFade)) / height),
                                 bottomOpaque: fade.bottomOpaque, bottomClear: fade.bottomClear)
        }
        if let y = cutBottom, y / height < base.bottomClear {
            let previous = seen.map(\.bottom).filter { $0 <= y }.max() ?? y - lyricListEdgeFade
            fade = LyricListFade(topClear: fade.topClear, topOpaque: fade.topOpaque,
                                 bottomOpaque: max(0, min(y - 1, max(previous, y - lyricListEdgeFade)) / height),
                                 bottomClear: y / height)
        }
        return fade
    }

    /// 瞬态横幅在多行歌词里占的那一条:最下面一整句(连同它的译文 / 读音),别的行照画。`rowHeight` 是横幅自己那一行的高,
    /// `bottomInset` 是它离列表底边多远,跟最下面那句歌词离底边一样;`cover` 是从底边往上盖住多高。
    public struct LyricListBannerRow: Equatable, Sendable {
        public let rowHeight: CGFloat
        public let bottomInset: CGFloat
        public var cover: CGFloat { rowHeight + bottomInset }
    }

    /// 读音逐字标在字下面时一句实际占的高(系统字体实测),与单独成行的译文不同。横幅按矮的占,不然会多藏上面一句;
    /// 译文那种高的靠 `lyricListFade(_:height:lines:cover:)` 整行藏干净。
    static let lyricListRubyRowHeight: CGFloat = 29

    /// `secondaryRow` 是这首歌实际有没有小字,同 `lyricListPlacement`。见 05 章决策 235。
    public static func lyricListBannerRow(height: CGFloat, secondaryRow: Bool,
                                          text: NotchTextMetrics = .standard) -> LyricListBannerRow {
        let pitch = lyricListPitch(secondaryRow: secondaryRow, text: text)
        guard height >= pitch else { return LyricListBannerRow(rowHeight: max(0, height), bottomInset: 0) }
        let placement = lyricListPlacement(height: height, secondaryRow: secondaryRow, text: text)
        let preview = lyricListPitch(secondaryRow: secondaryRow, text: text, preview: true)
        let rowHeight = min(max(16, preview - lyricListLineSpacing), lyricListRubyRowHeight)
        return LyricListBannerRow(rowHeight: rowHeight,
                                  bottomInset: placement.topClear * height + min(lyricListLineSpacing, preview - rowHeight))
    }

    /// 底下 `cover` 那么高让给横幅时的渐隐:碰到那一条的每一行字整行看不见(折行的长句只藏碰到的那几行),当前句也一样。
    /// 上边不动。`cover` 是 0 时原样返回 `base`。
    public static func lyricListFade(_ base: LyricListFade, height: CGFloat, lines: [LyricListTextLine],
                                     cover: CGFloat) -> LyricListFade {
        guard cover > 0, height > 0 else { return base }
        let top = max(0, height - cover)
        let hidden = lines.filter { $0.bottom > top + lyricListClipTolerance && $0.top < height }.map(\.top).min()
        let edge = min(top, max(0, hidden ?? top))
        guard edge / height < base.bottomClear else { return base }
        let previous = lines.map(\.bottom).filter { $0 <= edge }.max() ?? edge - lyricListEdgeFade
        let opaque = max(0, min(edge - 1, max(previous, edge - lyricListEdgeFade)) / height)
        return LyricListFade(topClear: min(base.topClear, opaque), topOpaque: min(base.topOpaque, opaque),
                             bottomOpaque: opaque, bottomClear: edge / height)
    }

    // MARK: - 没有曲目时的空闲面板

    /// 空闲面板离卡片**底边**的间距。它是展开态最下面(也是唯一)的一块,跟播放控制三键那块的
    /// 10pt 底边距(`controlsBlock` 里那份)取同一档。
    public static let idlePanelBottomSpacing: CGFloat = 10

    /// 没有曲目时 hover 展开只长出这一块,版式照有曲目时的头部:左边文字、右边一排 22pt 快捷键,上面留
    /// `trackInfoTopSpacing`、下面留 `idlePanelBottomSpacing`。三种内容三档高度:
    ///   - 没有上次那首(从没放过歌)或挂着「发现新播放器」:两行字(「未在播放」+ 提示),按歌名 / 歌手两档行高;
    ///   - 有上次那首:左边加一枚头部那么大的封面,文字是歌名 +「上次播放 · 歌手」;
    ///   - 再挑得出一句歌词:第三行放那一句,字号和行高同歌手那一行。
    ///
    /// 右边那排键跟展开卡头部用同一份格子,`actionRows` 是它此刻用了几行(编辑时两行,`NotchQuickEdit.shownRowCount`),
    /// 两行(46)比三行字都高,这时按它留。`hintHeight` 是就地编辑时按钮行下面那条说明气泡的高度,没在编辑是 0。
    ///
    /// 窗口高度(真窗口、编辑台舞台)按 `idlePanelMaxHeight` 留,各档都放得进;就地编辑只在真窗口里进,另按 `quickEditMaxHeight` 留。
    public static func idlePanelHeight(showsLastTrack: Bool, showsQuote: Bool, actionRows: Int = 1, hintHeight: CGFloat = 0) -> CGFloat {
        let controls = trackInfoHeight(showsArtwork: showsLastTrack, showsTitle: false, showsArtist: false,
                                       showsAlbum: false, showsActions: true, actionRows: actionRows)
        let quoteLine = showsLastTrack && showsQuote ? trackInfoLineSpacing + trackInfoArtistLineHeight : 0
        let content = max(controls, trackInfoTitleLineHeight + trackInfoLineSpacing + trackInfoArtistLineHeight + quoteLine)
        return content + trackInfoTopSpacing + idlePanelBottomSpacing + quickEditHintStrip(hintHeight)
    }

    /// 就地编辑时按钮行下面给那句说明留的一条(气泡加它跟按钮行的间距),整段编辑期间都留着;`hintHeight` 为 0 时不留。
    /// 见 05 章决策 214。
    public static func quickEditHintStrip(_ hintHeight: CGFloat) -> CGFloat {
        hintHeight > 0 ? hintHeight + 6 : 0
    }

    /// 放歌时就地编辑,顶行以下至少要多高才放得下按钮行和它下面那句说明。平时说明盖在歌词上,展开区内容很少(控制键、进度条、
    /// 下一句都没有)又折成好几行时才会超过卡片原来的高度。
    public static func quickEditMinHeight(trackInfoHeight: CGFloat, hintHeight: CGFloat) -> CGFloat {
        guard hintHeight > 0, trackInfoHeight > 0 else { return 0 }
        return trackInfoTopSpacing + trackInfoHeight + quickEditHintStrip(hintHeight) + idlePanelBottomSpacing
    }

    /// 就地编辑时顶行以下最高要多高:两行键、说明折满 `NotchHintBubble.maxLines` 行。窗口高度把它算进去。
    public static var quickEditMaxHeight: CGFloat {
        let hint = NotchHintBubble.height(lineCount: NotchHintBubble.maxLines)
        let rows = trackInfoHeight(showsArtwork: true, showsTitle: true, showsArtist: true, showsAlbum: true,
                                   showsActions: true, actionRows: quickActionMaxRows)
        return max(idlePanelHeight(showsLastTrack: true, showsQuote: true, actionRows: quickActionMaxRows, hintHeight: hint),
                   quickEditMinHeight(trackInfoHeight: rows, hintHeight: hint))
    }

    /// 快捷操作格子最多几行,同 `NotchQuickSlots.rowCount`(上一层,这里引用不到),两处要一起改。
    public static let quickActionMaxRows = 2

    /// 空闲面板最高那一档(上次那首 + 一句歌词 + 两行键)。
    public static var idlePanelMaxHeight: CGFloat {
        idlePanelHeight(showsLastTrack: true, showsQuote: true, actionRows: quickActionMaxRows)
    }

    /// 展开区的**最大**高度,给定当前设置。窗口恒按这个尺寸开(卡片在里面自己变大变小),
    /// 设置页那条预览的容器也按它定高 —— 两处都不能跟着曲目内容变,否则窗口/整页会被
    /// 顶一下。
    ///
    /// 默认参数下返回 76(预览 13 + 间距 4 + 进度条槽 6+3 + 时间行 11 + 间距 4 + 三键 22 + 底边距 10 + 余量 3)。
    ///
    /// 曲目级数据(`hasScrubber`:有没有时长)每首歌都可能不一样、却不会主动触发重算窗口,只能按"有"钉死,否则换到内容更多的歌时
    /// 卡片会被窗口边界硬裁。用户设置维度一变控制器就重算几何,直接传当前值:
    ///   - `hasLyricPreviewPossible`(= `notchExpandedShowsNextLine` 开关且没被副行顶掉):关掉之后窗口省下
    ///     `lyricPreviewBlock` 这一行。
    ///   - `hasControlsPossible`(= `notchExpandedShowsControls` 这个开关):
    ///     同 `hasLyricPreviewPossible` 一个道理——设置驱动、设置一变就会重算,直接传
    ///     当前设置值即可,不用按"恒有"钉死。
    ///   - `trackInfoHeight`:同样是设置驱动、设置一变就会重算,直接把当前配置算出来的
    ///     值原样加进去即可,不需要"最坏情况"这层保护——这块内容本来就不随曲目变。
    public static func maxHeight(
        hasLyricPreviewPossible: Bool = true, hasControlsPossible: Bool = true, trackInfoHeight: CGFloat = 0,
        text: NotchTextMetrics = .standard
    ) -> CGFloat {
        height(hasLyricPreview: hasLyricPreviewPossible, hasScrubber: true,
               hasControls: hasControlsPossible, trackInfoHeight: trackInfoHeight, text: text)
    }
}

/// 空闲面板左边画什么,决定它留哪一档高度(`NotchExpandedMetrics.idlePanelHeight`)。真窗口和编辑台预览各存一份,
/// 右边那排键用了几行由承载方按格子另算、在 `height(actionRows:)` 里并进来。
public struct NotchIdlePanelShape: Equatable, Sendable {
    /// 有停播前最后那首(封面 + 歌名 +「上次播放 · 歌手」)。
    public var showsLastTrack: Bool
    /// 那首里挑得出一句歌词(第三行)。
    public var showsQuote: Bool
    /// 挂着「发现新播放器」提议:面板换成提议,按两行字那档留,不画格子。
    public var promptShowing: Bool

    public init(showsLastTrack: Bool, showsQuote: Bool, promptShowing: Bool) {
        self.showsLastTrack = showsLastTrack && !promptShowing
        self.showsQuote = self.showsLastTrack && showsQuote
        self.promptShowing = promptShowing
    }

    public static let empty = NotchIdlePanelShape(showsLastTrack: false, showsQuote: false, promptShowing: false)

    public func height(actionRows: Int, hintHeight: CGFloat = 0) -> CGFloat {
        NotchExpandedMetrics.idlePanelHeight(showsLastTrack: showsLastTrack, showsQuote: showsQuote,
                                             actionRows: promptShowing ? 1 : actionRows, hintHeight: promptShowing ? 0 : hintHeight)
    }
}
