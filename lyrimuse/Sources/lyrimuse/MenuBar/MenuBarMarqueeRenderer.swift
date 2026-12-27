import AppKit
import CoreText
import LyrimuseCore

// 菜单栏歌词跑马灯的渲染侧——把一行歌词画成一整条长图,交给
// MenuBarScrollingLabel 里的 CALayer 当内容,由 Core Animation 平移。
//
// 为什么要画成图片,而不是发布一个字符串让文本控件去渲染:
// 平滑滚动的最小单位必须是**像素**,而文本能表达的最小单位是**一个字**。按字取窗那版
// (前)每 0.25 秒整体平移一个字,本质上是 4fps 的动画,肉眼看就是一跳一跳;
// 而且一个窗口固定 N 个字符、字符宽度却不相等(英文 'i' 和 'm' 差一倍,中文又比拉丁宽得多),
// 每跳一次这段文字的像素宽度也在变,菜单栏项跟着伸缩,把右边其它 App 的图标一起顶得左右晃。
// 图片这条路两个问题一起解决:宽度由我们钉死,偏移可以是任意小数。
//
// 之前这里画的是**模板图**(isTemplate = true),靠系统按浅色/深色/反白
// 自动上色。改成自建 NSStatusItem 之后我们自己拿着图层,没有系统的模板处理这一层了,
// 所以颜色改由调用方显式传进来(见 MenuBarScrollingLabel.tintColor:平时 labelColor、
// 菜单打开时 selectedMenuItemTextColor,都在按钮当前的 effectiveAppearance 下解析)。
@MainActor
enum MenuBarMarqueeRenderer {
    /// **字体族**(`menuBarLyricsFontFamily`,空串 = 跟随系统菜单栏)、**粗细**
    /// (`menuBarLyricsFontWeight`)和**字号**(`menuBarLyricsFontSize`,0 = 跟随系统)都听用户的。
    /// 跟随系统时字号取 `menuBarFont(ofSize: 0)` 的 pointSize,不要写死数字,否则系统字号变了
    /// 这行歌词会跟旁边的菜单项不齐。
    ///
    /// 字体族原先(06 章)是刻意不放开的一维,理由是"跟隔壁时钟/电量等系统菜单项字体不搭";
    /// 后来放开的这一项,选自定义字体就是接受这份不一致,不做任何"提醒会不搭"的
    /// UI——那属于产品判断,不是这里该拦的事。
    ///
    /// 实测(本机 SF 13pt,字体族仍是系统默认时):六档字重的 ascender/descender 完全相同 →
    /// `lineHeight` 不随字重变,固定宽度模式下槽位几何一像素不动;中文各档同宽(只变笔画),
    /// 拉丁字随字重变宽(medium +2%、semibold +3.5%、bold +5.6%、heavy +8.6%),自适应模式下
    /// 换档那一刻槽宽变一次。默认档(系统字体 / `.regular`)与 `menuBarFont(ofSize: 0)` 逐点同宽
    /// 同高,直接返回后者,老用户零变化。换成自定义字体族后这套"六档行高不变"的实测数据不再
    /// 保证成立(不同字体族的字重梯度各不相同)——这是选了自定义字体后自然要接受的代价,跟悬浮
    /// 歌词/灵动岛换字体族时的取舍一致,不单为菜单栏另铺一套"字体族感知的行高表"。
    static var font: NSFont {
        let settings = AppSettings.shared
        return font(family: settings.menuBarLyricsFontFamily,
                    weight: settings.menuBarLyricsFontWeight, size: settings.menuBarLyricsFontSize)
    }

    /// 字号可选的合法区间(加字号)。上限由状态栏项按钮的高度推出来:`NSStatusBar.system
    /// .thickness` 恒 22pt(带刘海的机器菜单栏本身 33pt 高,按钮仍是 22),而 `lineHeight` 逐字号实测
    /// 13→18 / 14→19 / 15→20 / 16→21 / 17→23 —— 17pt 起装不下,那张撑槽宽的透明占位图会被按钮按比例
    /// 缩小、槽宽跟着失真。下限 10pt 之下在菜单栏里已经读不清。存量配置越界时夹回区间,不崩不留空白。
    static let fontSizeRange: ClosedRange<CGFloat> = 10...16

    /// 系统菜单栏此刻的字号(本机 13)。设置里 0 = 跟随它。
    static var systemPointSize: CGFloat { NSFont.menuBarFont(ofSize: 0).pointSize }

    /// - Parameter size: 0 = 跟随系统字号;其余按点数,越界夹回 `fontSizeRange`。
    static func font(family: String, weight: OverlayFontWeight, size: CGFloat) -> NSFont {
        let pointSize = size > 0
            ? min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
            : systemPointSize
        return font(family: family, weight: weight, pointSize: pointSize)
    }

    /// 不夹区间的底层版本:双排(副行)那两行的 10 / 9pt 低于单行滑杆的下限 10,走不了上面那个。
    ///
    /// family 非空时走 `NSFontManager`(跟 `Font.overlayFont` 同一条"空串/装不上就落回系统字体"
    /// 哨兵规则,那边给 SwiftUI `Font`,这里画位图要的是 `NSFont`,两条路各自成立、不能共用一份
    /// 实现)。粗细走 `appKitWeight`(0…15 的 AppKit 刻度),不是下面系统字体分支用的
    /// `NSFont.Weight`(-1…1 的浮点刻度)——两套刻度不通用,混用会拿到错的字重。
    static func font(family: String, weight: OverlayFontWeight, pointSize: CGFloat) -> NSFont {
        if !family.isEmpty,
           let custom = NSFontManager.shared.font(
               withFamily: family, traits: [], weight: weight.appKitWeight, size: pointSize
           ) {
            return custom
        }
        // regular 走 menuBarFont(ofSize:) 而不是 systemFont:两者实测逐点同宽同高,但前者才是
        // "菜单栏那套字体"这个语义本身,系统将来换菜单栏字体时它跟得上。
        guard weight != .regular else { return NSFont.menuBarFont(ofSize: pointSize) }
        return NSFont.systemFont(ofSize: pointSize, weight: weight.nsWeight)
    }

    // MARK: - 双排(副行)

    /// 双排时主行的字体:10pt(`MenuBarLyricRows.mainPointSize`),字体族/粗细听用户的,字号滑杆
    /// 不生效(为什么见 MenuBarLyricRows 头注)。
    static var doubleRowMainFont: NSFont {
        let settings = AppSettings.shared
        return font(family: settings.menuBarLyricsFontFamily,
                    weight: settings.menuBarLyricsFontWeight, pointSize: MenuBarLyricRows.mainPointSize)
    }

    /// 双排时副行的字体:9pt,字体族/粗细跟主行同一档。
    static var doubleRowSecondaryFont: NSFont {
        let settings = AppSettings.shared
        return font(family: settings.menuBarLyricsFontFamily,
                    weight: settings.menuBarLyricsFontWeight, pointSize: MenuBarLyricRows.secondaryPointSize)
    }

    /// 画主行**这段文字**用的字体,单行 / 双排两种口径的唯一入口。占位符 ♪ 恒默认字重的规则(见 `font(for:)`)
    /// 双排下同样成立。`MenuBarStatusItem` 每次 refresh 算一次存进 `RowState`,测宽 / 排版 / 逐字边界都用那一份。
    static func mainFont(for text: String, twoRows: Bool) -> NSFont {
        guard twoRows else { return font(for: text) }
        return isPlaceholder(text)
            ? NSFont.menuBarFont(ofSize: MenuBarLyricRows.mainPointSize) : doubleRowMainFont
    }

    /// 双排下一行位图的点高与基线,按**同字号的系统菜单栏字体**算、不按 `font` 自己的上伸 / 下伸
    /// (为什么见 `MenuBarLyricRows.rowMetrics`)。点高 = 字面高向上取整,**不带**单行那 +2 的富余
    /// (22pt 里塞两行,富余给不起;两行的重叠 / 居中由 `MenuBarLyricRows.layout` 处理)。
    static func doubleRowMetrics(for font: NSFont) -> (height: CGFloat, baseline: CGFloat) {
        let system = NSFont.menuBarFont(ofSize: font.pointSize)
        return MenuBarLyricRows.rowMetrics(ascender: system.ascender, descender: system.descender)
    }

    static func boxHeight(for font: NSFont) -> CGFloat {
        doubleRowMetrics(for: font).height
    }

    /// 整首没歌词 / 还在搜时「♪ 歌名」那个前缀音符。`MenuBarSlotPolicy.displayText` 与这里
    /// 共用这一份,别各写一个字面量。
    ///
    /// **它跟前奏/间奏的占位不是一回事**,别合并:这个说的是"这首歌没词",那个说的是
    /// "有词、只是此刻在间奏"。前奏/间奏那一档已经是三颗呼吸圆点(`gapDotsToken`),
    /// 而「••• 歌名」读起来会变成在报间奏。
    static let placeholderGlyph = "♪"

    /// 前奏/间奏占位的**记号串**。它不会被画出来 —— `MenuBarScrollingLabel` 认出这个串就
    /// 改画三颗 CALayer 圆点(跟另外三个展示面同一条 `GapDotsCurve`),文字层留空。
    ///
    /// 做成一个在文字流里流通的串、而不是给 `present()` 多加一个布尔:槽宽策略、占位判据、
    /// 去重比较、字体选择这一整套都是按"这一格里是哪段文字"写的,换成布尔要在五六处各判一次。
    static let gapDotsToken = "\u{2022}\u{2022}\u{2022}"

    /// 三颗点的直径与间距(点)。比例跟悬浮歌词/歌词窗口那边一致(0.32 / 0.30 倍字号),
    /// 菜单栏字号本来就小,再按灵动岛那样补偿会把三颗点顶到行高外面。
    static func gapDotsMetrics(fontSize: CGFloat) -> (dot: CGFloat, spacing: CGFloat) {
        (dot: (fontSize * 0.32).rounded(), spacing: (fontSize * 0.30).rounded())
    }

    /// 三颗点整体占多宽。要留出呼吸鼓到最大(`GapDotsCurve` 上限)时两端多出来的那半圈,
    /// 否则鼓起来的第一颗/最后一颗会被这一格的 `masksToBounds` 削掉一边。
    static func gapDotsWidth(fontSize: CGFloat) -> CGFloat {
        let m = gapDotsMetrics(fontSize: fontSize)
        let peak = GapDotsCurve.breatheMin + GapDotsCurve.breatheSpan
        let count = CGFloat(GapDotsCurve.dotCount)
        return (count * m.dot + (count - 1) * m.spacing + m.dot * (peak - 1)).rounded(.up)
    }

    /// 画**这段文字**用的字体。占位符 ♪ 恒用系统默认字重(字号仍跟设置走,行高才对得上):实测 U+266A 在
    /// medium / semibold 下会落到另一款回退字体,宽度从 6.5pt 跳到 12pt、字形也变(bold / heavy 又回到
    /// 7.1pt)—— 一个占位记号不该随用户的粗细设置换脸,而且它一变宽在自适应模式下就是一次槽位重建。
    static func font(for text: String) -> NSFont {
        let lineFont = font
        return isPlaceholder(text) ? NSFont.menuBarFont(ofSize: lineFont.pointSize) : lineFont
    }

    /// 这段文字是不是占位记号(音符兜底前缀之外的两种占位:间奏三点、以及单独一个音符)。
    /// 字体/槽宽/配速几处都要认它,判据只此一份。
    static func isPlaceholder(_ text: String) -> Bool {
        text == placeholderGlyph || text == gapDotsToken
    }

    /// 菜单栏这一格此刻最宽多少:「最大宽度」,同一行接着译文时原文、译文各算一份(`MenuBarLyricText.slotMaxWidth`)。
    /// 状态栏那一格、菜单栏正中、设置页预览都读它,别直接读 `menuBarLyricsWidth` 排版。
    static func lyricsMaxWidth(_ settings: AppSettings) -> CGFloat {
        MenuBarLyricText.slotMaxWidth(
            maxWidth: settings.menuBarLyricsWidth,
            separatorWidth: width(of: MenuBarLyricText.inlineSeparator, font: font),
            mode: settings.menuBarLyricTextMode,
            upperBound: CGFloat(AppSettings.menuBarLyricsWidthRange.upperBound))
    }

    /// 这段文字画出来有多宽(点)。取窗宽度和滚动距离都靠它算。
    static func width(of text: String) -> CGFloat {
        // 三颗点不是文字,量字形宽度会得到「•••」那三个字符的宽度,跟真正画出来的圆点对不上。
        if text == gapDotsToken { return gapDotsWidth(fontSize: font.pointSize) }
        return width(of: text, font: font(for: text))
    }

    /// 带上排字语言量(`LyricTypesetting`,跟画字同一口径)。`translation`:这段是译文。
    /// 量过的按「文字 + 字体 + 标的语言」记住:悬浮歌词、灵动岛、菜单栏、歌词窗口都拿它量,换句那一刻同一批字会被
    /// 反复量好几遍(折行时一次布局里 `sizeThatFits` 要问好几回)。键里放标的语言而不是 `translation`:同一段字
    /// 换了日文歌 / 繁体设置会换字形,宽度跟着变。
    /// `lineRightToLeft`:逐词量时这个词所在的整行是不是从右往左,跟画这个词时传的一样(见 `wordAttributes`)。
    static func width(of text: String, font: NSFont, translation: Bool = false, lineRightToLeft: Bool = false) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let key = WidthKey(text: text, font: font, language: LyricTypesetting.language(for: text, translation: translation),
                           rightToLeftBase: LyricTextDirection.wordNeedsRightToLeftBase(text, lineRightToLeft: lineRightToLeft))
        if let cached = widthMemo[key] { return cached }
        let width = measure(text, font: font, translation: translation, lineRightToLeft: lineRightToLeft)
        if widthMemo.count >= widthMemoLimit { widthMemo.removeAll(keepingCapacity: true) }
        widthMemo[key] = width
        return width
    }

    /// 量宽本身(不查不记 `widthMemo`),哪个线程都能调:歌词窗口的图层列表在后台排整首歌时用它。
    /// 从右往左的字,行尾空白不算进排版宽度:单独量上补回来,逐词排时词与词之间的空格才不丢。
    nonisolated static func measure(_ text: String, font: NSFont, translation: Bool = false,
                                    lineRightToLeft: Bool = false) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attrs = wordAttributes([.font: font], for: text, translation: translation, lineRightToLeft: lineRightToLeft)
        let width = (text as NSString).size(withAttributes: attrs).width
        let body = LyricTextDirection.trimmingTrailingWhitespace(text)
        guard body.count < text.count,
              LyricTextDirection.isRightToLeft(text)
                || LyricTextDirection.wordNeedsRightToLeftBase(text, lineRightToLeft: lineRightToLeft)
        else { return width }
        // 尾空格单独量时不带段落方向:只有空白的一段定成从右往左,量出来是 0。
        let trailing = String(text.dropFirst(body.count))
        let plain = LyricTypesetting.attributes([.font: font], for: text, translation: translation)
        return width + (trailing as NSString).size(withAttributes: plain).width
    }

    /// 逐词单独画、单独量一个词用的属性:排字语言(`LyricTypesetting`);整行从右往左、词里两种方向的字母都有时
    /// 再显式定成从右往左的段落方向(`LyricTextDirection.wordNeedsRightToLeftBase`,04 章决策 115)。量和画必须用同一份。
    nonisolated static func wordAttributes(_ base: [NSAttributedString.Key: Any], for text: String, translation: Bool,
                                           lineRightToLeft: Bool) -> [NSAttributedString.Key: Any] {
        var attributes = LyricTypesetting.attributes(base, for: text, translation: translation)
        if LyricTextDirection.wordNeedsRightToLeftBase(text, lineRightToLeft: lineRightToLeft) {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = .rightToLeft
            attributes[.paragraphStyle] = style
        }
        return attributes
    }

    private struct WidthKey: Hashable {
        let text: String
        let font: NSFont
        let language: String?
        let rightToLeftBase: Bool
    }

    /// 上限按几首歌的字量估;满了整张清掉重来,清空只是多量几次。
    private static let widthMemoLimit = 4096
    private static var widthMemo: [WidthKey: CGFloat] = [:]

    /// 一行文字的高度(含上下各 1pt 的富余,避免 'g'/'q' 的下伸部分被裁掉一丝)。
    static var lineHeight: CGFloat {
        let f = font
        return ceil(f.ascender - f.descender) + 2
    }

    /// 逐字染色用:第 i 个词画完时的累计宽度(点)。
    /// 必须按**前缀整段**测宽,不能各词单测再累加 —— 词边界处的 kerning/连字会让
    /// "部分之和"跟整句渲染对不上,填色边界就会逐词漂移。prepare() 画的是 words 拼接后的
    /// plainText(引擎侧保证 plainText = words.map(\.text).joined()),同一份字符串、
    /// 同一个字体,这里量出来的前缀宽度天然落在长图的同一坐标系上。
    /// - Parameter font: 长图实际用的字体(双排时是 `doubleRowMainFont`);nil = 单行那套 `font`。
    static func wordEndXs(for words: [SyncedLyricWord], font: NSFont? = nil) -> [CGFloat] {
        // 显式用整句的字体量前缀,不走 font(for:):某个前缀恰好等于占位符 ♪ 时不能换成默认字重,
        // 否则这一个词的填色边界会跟长图对不上。
        let lineFont = font ?? Self.font
        let plain = words.map(\.text).joined()
        if LyricTextDirection.isRightToLeft(plain) {
            return rightToLeftWordEndXs(words, plain: plain, font: lineFont)
        }
        var prefix = ""
        return words.map { w in
            prefix += w.text
            return width(of: prefix, font: lineFont)
        }
    }

    /// 从右往左的句子:长图镜像着画、填色从右端往左走,第 i 个词唱完时边界 = 整句的宽 − 前 i 个词里最靠左的字形左沿。
    /// 字形的 x 取整句排好的那条 CoreText 行(同 `prepare` 的属性和段落方向)。别按逻辑前缀量宽:夹着拉丁词时
    /// 双向排字把它们摆到别处,前缀宽跟屏上的位置对不上,亮起来的是错的词(见 06 章决策 112)。
    /// 夹在中间的一串拉丁词从左往右排,唱到其中第一个词时边界就盖过整串。
    static func rightToLeftWordEndXs(_ words: [SyncedLyricWord], plain: String, font: NSFont) -> [CGFloat] {
        let attributes = drawingAttributes([.font: font], for: plain, translation: false)
        let string = NSAttributedString(string: plain, attributes: attributes)
        let textWidth = ceil(string.size().width)
        var ends: [Int] = []
        var offset = 0
        for w in words {
            offset += (w.text as NSString).length
            ends.append(offset)
        }
        var minX = [CGFloat](repeating: .infinity, count: words.count)
        let line = CTLineCreateWithAttributedString(string)
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var indices = [CFIndex](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for k in 0..<count {
                guard let w = ends.firstIndex(where: { indices[k] < $0 }) else { continue }
                minX[w] = min(minX[w], positions[k].x)
            }
        }
        var leftmost = textWidth
        return minX.map { x in
            if x.isFinite { leftmost = min(leftmost, max(0, x)) }
            return textWidth - leftmost
        }
    }

    /// 画长图用的属性:排字语言(`LyricTypesetting`),带从右往左字母的句子再显式定段落方向(`LyricTextDirection`),
    /// 不交给 CoreText 按第一个字母猜:以拉丁词开头的阿拉伯文句子按从右往左排,以阿拉伯词开头、拉丁字母占多数的按从左往右排,
    /// 跟镜像、填色同一个方向。
    nonisolated static func drawingAttributes(_ base: [NSAttributedString.Key: Any], for text: String,
                                              translation: Bool) -> [NSAttributedString.Key: Any] {
        var attributes = LyricTypesetting.attributes(base, for: text, translation: translation)
        let rightToLeft = LyricTextDirection.isRightToLeft(text)
        if rightToLeft || LyricTextDirection.startsRightToLeft(text) {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
            attributes[.paragraphStyle] = style
        }
        return attributes
    }

    /// 把文字按**宽度**截断,超出部分换成省略号。装得下的句子不走这里,只有极端情况
    /// (宽度小到连滚都没意义)才用得上。
    ///
    /// 按宽度而不是按字数逐字试,是因为字符宽度差得很远(同为 10 个字,中文 128pt、
    /// 英文 65pt),按字数截出来的实际长度完全不受控。
    static func truncate(_ text: String, toWidth limit: CGFloat) -> String {
        guard limit > 0 else { return "" }
        guard width(of: text) > limit else { return text }
        let ellipsis = "…"
        let ellipsisWidth = width(of: ellipsis)
        // 按前缀长度二分,每个探针整段测一次宽(kerning/连字与最终显示完全一致)—— 别改回
        // 逐字符累加、每次全量重测前缀,那是 O(n²) 文本排版(性能审计;此函数目前只在
        // windowWidth<=0 的退化路径被调、上面第一行 guard 就挡掉了,这是防御性收口:将来
        // 谁把它用在正常宽度上,一句长歌词就不再是几毫秒级主线程排版)。
        let chars = Array(text)
        var lo = 0                // 已知装得下的前缀长度
        var hi = chars.count      // 已知装不下的前缀长度(全文已被上面 guard 判定装不下)
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if width(of: String(chars[0..<mid])) + ellipsisWidth > limit {
                hi = mid
            } else {
                lo = mid
            }
        }
        // 一个字都放不下时也要给点东西,别返回空串(菜单栏上会变成一块什么都没有的空白)。
        return lo == 0 ? ellipsis : String(chars[0..<lo]) + ellipsis
    }

    // MARK: - 这一句到底怎么显示

    /// 一行歌词在菜单栏上的两种形态。
    ///
    /// 这个判定**必须**只有一份:菜单栏本体(MenuBarStatusItem)和设置页里那条预览
    /// (MenuBarPreviewBar)都走它——两份独立实现必然会漂,唯一的解法是共用同一个函数。
    enum Presentation: Equatable {
        /// 让按钮自己画这段文字 —— 这一项的宽度跟着文字走。两种来源:
        ///  * 自适应模式下这一句装得下(正常路径);
        ///  * 宽度被设成 0 或更小,画不出格子的退化路径(那时文字是截断过的)。
        case text(String)
        /// 交给图层画,这一格的宽度**恒等于**用户设的显示宽度。
        /// pacing == nil 表示这一句装得下,静止显示、不滚。
        case fixed(text: String, windowWidth: CGFloat, pacing: MenuBarMarquee.ScrollPacing?)
    }

    /// - Parameter dwellSeconds: 这一句会显示多久(到下一句为止)。给了就按它配速 ——
    ///   让长句子在换句之前滚完,而不是永远按固定速度爬(见 MenuBarMarquee.pacing)。
    ///   nil 就退回固定速度。
    /// - Parameter leadInSeconds: 这一句**出现之后、开唱之前**那段还没染色的提前量
    ///   (`PlaybackCoordinator.compactLeadInSeconds`)。传下去让滚动在开唱之后才起步,
    ///   见 MenuBarMarquee.pacing 约束 4。
    /// **故意不给默认值**:三个调用方(菜单栏本体、几何推迟期的过渡渲染、设置页预览)
    ///   都得自己交代"这一句到底开唱了没有",漏掉一个就又是"还没染色却已经在滚"。
    /// - Parameter widthMode: 装得下的句子占多宽,见 MenuBarLyricsWidthMode。
    ///
    /// 这个设置先从"最多占多宽"改成"固定占多宽"(原来装得下的句子按自己的
    /// 宽度占位,长短句来回切时菜单栏项一直伸缩,右边其它 App 的图标跟着左右晃 —— 用户
    /// 反馈"动来动去,观感不太好"),当天又把它改成**可选**:有人更在意"别占用不需要的
    /// 空间",那正是被固定宽度换掉的东西。
    ///
    /// 两种模式的分岔**只在这一句装得下时**。装不下的路径两边完全一样:占满设定宽度、
    /// 横向滚动 —— 那时候本来就没有"要不要缩短"可言。
    /// - Parameter font: 主行实际用的字体(双排时是 10pt 那套,由调用方经 `mainFont(for:twoRows:)` 算好传入);
    ///   nil = 单行那套 `font(for:)`。测宽必须跟排版同一个字体,否则"装得下"会判成"要滚"或反过来。
    static func presentation(
        for text: String, windowWidth: CGFloat, dwellSeconds: Double?,
        leadInSeconds: Double, widthMode: MenuBarLyricsWidthMode, font: NSFont? = nil
    ) -> Presentation {
        guard windowWidth > 0 else { return .text(truncate(text, toWidth: windowWidth)) }
        let fullWidth = width(of: text, font: font ?? Self.font(for: text))
        // 差不到半个点就别滚了(滚也看不出来)。这一句装得下,占多宽由模式决定。
        guard fullWidth > windowWidth + 0.5 else {
            switch widthMode {
            case .adaptive:
                // 按钮自己画,这一项跟着文字缩短。不用截断 —— 已经装得下了。
                return .text(text)
            case .fixed:
                return .fixed(text: text, windowWidth: windowWidth, pacing: nil)
            }
        }
        // 速度按这一句的平均字宽换算,这样中文歌和英文歌"每秒滚过几个字"是一致的。
        let averageCharWidth = fullWidth / CGFloat(max(1, text.count))
        return .fixed(
            text: text,
            windowWidth: windowWidth,
            pacing: MenuBarMarquee.pacing(
                maxOffset: fullWidth - windowWidth,
                averageCharWidth: averageCharWidth,
                dwellSeconds: dwellSeconds,
                leadInSeconds: leadInSeconds))
    }

    /// 一句歌词排好版的整条长图。**一句只画一次**,之后每一帧都是 Core Animation 在
    /// 渲染层平移这一张图,主线程完全不参与。
    ///
    /// 之前这里还有一个 frame(_:offset)(从长图上按偏移裁一个窗口出来)和
    /// 一个 image(text:width:offset:)(每帧重排整段文本)。两个都随 MenuBarExtra 一起
    /// 删掉了:现在没有任何一方需要"某一帧长什么样"这个概念 —— 那正是逐帧驱动才需要的东西。
    struct PreparedLine {
        /// 把这一句画进图层的上下文(`MenuBarDrawnLayer.painter`)。颜色已按排版那一刻的外观解析成定值。
        let paint: MenuBarPainting
        /// 排版时按的像素/点比例。图层的 contentsScale 要用它,不能猜。
        let scale: CGFloat
        /// 整条长图的点宽 = 这句话画出来有多宽。
        let textWidth: CGFloat
        let pointHeight: CGFloat
        /// `pointHeight` 里为装下出框墨迹在上 / 下补的那一截(点,整点;双排恒 0)。没补时的框在按钮里居中,
        /// 补的这两截让框往上下伸,基线不动(`MenuBarScrollingLabel.contentGeometry`)。
        var inkPadTop: CGFloat = 0
        var inkPadBottom: CGFloat = 0
        let text: String
        /// 画这张图时用的颜色。菜单打开/系统换浅深色时要拿它比对、决定要不要重画。
        let color: NSColor
    }

    /// - Parameter color: 文字颜色。调用方负责在正确的 appearance 下解析动态颜色
    ///   (见 MenuBarScrollingLabel.rebuildImage)。
    /// - Parameter scale: 栅格化比例 = 图层最终所在窗口的 backingScaleFactor(调用方传
    ///   `menuBarBitmapScale`,不在这里猜屏)。返回值的 `scale` 原样带回给图层的
    ///   contentsScale 用。
    /// - Parameter font: 用哪个字体画;nil = 单行那套 `font(for:)`。
    /// - Parameter exactBox: 双排用 —— 位图高与基线按 `doubleRowMetrics(for:)`,不留单行那上下各 1pt 的富余。
    ///   false = 单行老口径,逐像素不变。
    /// - Parameter translation: 这段是译文(排字语言按译文判,见 `LyricTypesetting`)。
    /// - Parameter dimmedFrom: 从这个 UTF-16 位置起到末尾画淡(`MenuBarLyricText.inlineTranslationOpacity`):主行接着译文时
    ///   那段译文。宽度不变,只改颜色。
    static func prepare(text: String, color: NSColor, scale: CGFloat,
                        font: NSFont? = nil, exactBox: Bool = false, translation: Bool = false,
                        dimmedFrom: Int? = nil) -> PreparedLine? {
        guard !text.isEmpty else { return nil }
        let lineFont = font ?? Self.font(for: text)
        let rowMetrics = exactBox ? doubleRowMetrics(for: lineFont) : nil
        let attributes = drawingAttributes([.font: lineFont, .foregroundColor: color], for: text, translation: translation)
        let isGapDots = text == gapDotsToken
        // 单行:框高 = 字体上下沿 + 上下各 1pt,叠字、下加字出框的部分补进来(不超过状态栏按钮的高),见 06 章决策 113。
        let plainBox = ceil(lineFont.ascender - lineFont.descender) + 2
        let pads = rowMetrics == nil && !isGapDots
            ? LyricInkExtent.menuBarPads(for: NSAttributedString(string: text, attributes: attributes),
                                         fontDescender: lineFont.descender, box: plainBox, cap: NSStatusBar.system.thickness)
            : (top: CGFloat(0), bottom: CGFloat(0))
        let box = rowMetrics?.height ?? plainBox + pads.top + pads.bottom
        // 前奏/间奏那三颗点**不走文字这条路**:这里只出一张**空白**位图占住正确的尺寸,
        // 圆点由 `MenuBarScrollingLabel` 用 CALayer 画在同一块地方 —— 每颗要单独改不透明度、
        // 整组还要缩放呼吸,烘进位图就全动不了了。尺寸照常产出,是为了让下游(几何、静止落位、
        // 去重、位图缓存)一行都不用为这一档另开分支。
        let textWidth = isGapDots
            ? gapDotsWidth(fontSize: lineFont.pointSize)
            : ceil((text as NSString).size(withAttributes: attributes).width)
        // 不留尾部空白:图层平移 + 上层 masksToBounds 裁剪,平移量永远不超过
        // textWidth - windowWidth,右边不会露出图外,不需要额外留白兜底。
        guard Int(textWidth * scale) > 0, Int(box * scale) > 0 else { return nil }
        // 动态色(labelColor 等)在这里按调用方套好的外观解析成定值:图层真正调 draw(in:) 的时候
        // 已经不在那层 performAsCurrentDrawingAppearance 里了。
        var drawAttributes = attributes
        let resolved = NSColor(cgColor: color.cgColor) ?? color
        drawAttributes[.foregroundColor] = resolved
        let drawn = NSMutableAttributedString(string: text, attributes: drawAttributes)
        let length = (text as NSString).length
        if let dimmedFrom, dimmedFrom > 0, dimmedFrom < length {
            drawn.addAttribute(.foregroundColor,
                               value: resolved.withAlphaComponent(resolved.alphaComponent
                                                                  * MenuBarLyricText.inlineTranslationOpacity),
                               range: NSRange(location: dimmedFrom, length: length - dimmedFrom))
        }
        let paint = MenuBarPainting { ctx in
            guard !isGapDots else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            // flipped: false → 原点在左下、y 向上。
            if let rowMetrics {
                // 双排:不带 usesLineFragmentOrigin 时 rect 的原点就是基线,文字按系统字体的基线落位。
                drawn.draw(with: NSRect(x: 0, y: rowMetrics.baseline, width: textWidth, height: box), options: [])
            } else {
                // 单行:draw(at:) 收的是文本框左下角,y 给 1 就是"底部留 1pt 内边距"(再加上为下加字补的那一截)。
                drawn.draw(at: NSPoint(x: 0, y: 1 + pads.bottom))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return PreparedLine(paint: paint, scale: scale, textWidth: textWidth,
                            pointHeight: box, inkPadTop: pads.top, inkPadBottom: pads.bottom, text: text, color: color)
    }
}

/// 一份画法。按引用判同:缓存里取出的是同一个对象,图层据此跳过重画。
final class MenuBarPainting {
    let draw: (CGContext) -> Void
    init(_ draw: @escaping (CGContext) -> Void) { self.draw = draw }
}

/// 菜单栏里画文字 / 图标的图层:内容在 `draw(in:)` 里现画,不塞现成的 CGImage。
///
/// 外接屏的菜单栏上显示的是 AppKit 给每块屏做的复制品(replicant)。现画的内容会按那块屏
/// 自己的比例重画一遍;塞进 `contents` 的位图只能原样搬过去 —— 状态项的窗口挂在 2x 屏上时,
/// 1x 屏上看到的就是 2x 位图硬缩一半,整行发软。别改回 `contents = CGImage`。
final class MenuBarDrawnLayer: CALayer {
    /// nil = 不画、立刻清掉旧内容。交回同一个对象(`bitmapCache` 命中、外观回调连发)不重画。
    var painter: MenuBarPainting? {
        didSet {
            guard painter !== oldValue else { return }
            if painter == nil { contents = nil } else { setNeedsDisplay() }
        }
    }

    override init() {
        super.init()
        // 重画出来的新内容不淡入:换色 / 换句都是硬切,跟原来直接换 contents 一样。
        actions = ["contents": NSNull()]
    }

    /// 左右镜像着画(从右往左的句子,配合 `MenuBarScrollingLabel` 的镜像层把字翻回正向)。
    var mirrored = false {
        didSet { if mirrored != oldValue, painter != nil { setNeedsDisplay() } }
    }

    override init(layer: Any) {
        super.init(layer: layer)
        painter = (layer as? MenuBarDrawnLayer)?.painter
        mirrored = (layer as? MenuBarDrawnLayer)?.mirrored ?? false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(in ctx: CGContext) {
        if contentsAreFlipped() {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        if mirrored {
            ctx.translateBy(x: bounds.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        painter?.draw(ctx)
    }
}

extension NSView {
    /// 自绘位图该按哪个比例栅格化:**这个视图所在窗口**的 backingScaleFactor。
    ///
    /// 此前三处各取各的:长图和进度图标拿 `NSScreen.main`(有键盘焦点的窗口所在屏),活体图标
    /// 写死 2。状态栏按钮真正被画在哪块屏它们都不知道 —— 混接不同 DPI 的显示器时,在外接 1x 屏
    /// 上干活(key 窗口在那边)、MacBook 自己菜单栏上的歌词就是 1x 位图拉到 2x,发虚;反过来
    /// 2x 位图落到 1x 屏只是白费一倍像素。单屏 Retina 下两种取法结果一样,看不出差别。
    ///
    /// 还没挂进窗口时退到主屏(菜单栏默认在的那块,不是"有焦点的那块"),再退到 2。位图与图层
    /// contentsScale 必须用同一个值;比例变化(状态项在显示器之间迁移、首次挂进窗口)由
    /// viewDidChangeBackingProperties / viewDidMoveToWindow 接住只换 contents 重排,不碰动画
    /// (MenuBarScrollingLabel / MenuBarLiveIconView)。contracts 组「菜单栏自绘位图的栅格化比例」
    /// 守着 MenuBar 目录下不再出现 NSScreen.main 猜屏和写死的 contentsScale。
    var menuBarBitmapScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 2
    }
}
