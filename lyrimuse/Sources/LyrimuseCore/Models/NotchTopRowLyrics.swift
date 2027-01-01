import CoreGraphics
import LyrimuseCoreBase

/// 灵动岛歌词的三档存法:顶行下面的歌词行 / 顶行两只耳朵之间 / 不显示。设置页上是「歌词放在」四档里除「耳朵」以外的三档
/// (`NotchLyricsLocation`,「耳朵」由左右耳模块合成、不改这三档)。
///
/// 存成两个设置:`np:notchShowLyrics`(开关)+ `np:notchLyricsInTopRow`(开着时放在哪),同「进度线」那三档的存法。
/// 开关关着时不看第二个,所以旧配置不用改写:旧值开 = 歌词行、关 = 不显示。见 05 章决策 158。
public enum NotchLyricsPlacement: String, CaseIterable, Sendable {
    case belowRow
    case topRow
    case hidden

    public init(showsLyrics: Bool, inTopRow: Bool) {
        self = showsLyrics ? (inTopRow ? .topRow : .belowRow) : .hidden
    }

    /// 存回两个设置的值。`inTopRow` 为 nil 时不改那个设置:选「不显示」保留上次放在哪,快捷操作里再打开时回到原处。
    public var storage: (showsLyrics: Bool, inTopRow: Bool?) {
        switch self {
        case .belowRow: return (true, false)
        case .topRow: return (true, true)
        case .hidden: return (false, nil)
        }
    }

    /// 实际怎么画:有一只耳朵放着当前句时(`currentLineInEar`)歌词行和顶行都不再画当前句,一律按不显示。
    /// 有刘海的屏上顶行照画,一句跨过刘海(`NotchTopRowAcrossNotch`)。见 05 章决策 159、174。
    public func presentation(currentLineInEar: Bool) -> NotchLyricsPlacement {
        currentLineInEar ? .hidden : self
    }
}

/// 一行歌词画哪一句。顶行歌词画当前句;单行歌词视图(`NotchLyricsView.singleLyricLine`)两种都能画,给定宽度由调用方定。
/// 耳朵模块「当前句」「下一句」也用它。
public enum NotchLyricLineKind: String, CaseIterable, Sendable {
    case current
    case next
}

/// 顶行歌词的几何:两只耳朵收到刚好放得下各自模块的宽度,中间扣掉刘海剩下的给当前句(没有刘海时刘海宽是 0;
/// 有刘海时刘海左右各一半,怎么排见 `NotchTopRowAcrossNotch`)。
///
/// 卡片高度不变(就是菜单栏高),宽度沿用稳态宽设置、不随句子变,不按菜单栏两侧已占的位置收窄(盖住的菜单和状态栏图标点不到);
/// 稳态宽太窄时抬到放得下 `minimumLyricWidth`。见 05 章决策 158、162、174。
public enum NotchTopRowLyrics {
    /// 中间那段至少这么宽才画,同菜单栏正中歌词的 `MenuBarCenterLayout.minimumSpan`。
    public static let minimumLyricWidth: CGFloat = MenuBarCenterLayout.minimumSpan
    /// 耳朵配了歌名 / 歌手 / 专辑时这只耳朵给这么宽:平时它们按 0 算下限、靠跑马灯兜底,顶行歌词把耳朵收到下限时会只剩音浪。
    public static let textEarWidth: CGFloat = 64
    /// 耳朵里的模块跟歌词段之间至少空这么宽,同下方歌词行封面跟歌词的间距(App `NotchMetrics.artworkLyricSpacing`)。
    /// 耳朵朝里那一侧平时只缩 `earNotchInset`(6pt,挨着的是刘海),选「中间」时挨着的是歌词,两耳朝里缩这么多。见 05 章决策 176。
    public static let earLyricGap: CGFloat = 10

    /// 中间那一句让开多宽的空当:刘海宽(没有刘海是 0);岛屏上是系统灵动岛放歌时盖住的那一段,两侧的字跟耳朵里的内容让到同一处
    /// (`earGap` 加耳朵朝里各一份内缩)。
    public static func lineGap(notchWidth: CGFloat, islandEarGap: CGFloat) -> CGFloat {
        islandEarGap > 0 ? islandEarGap + 2 * NotchEarMetrics.innerInset : notchWidth
    }

    /// 一只耳朵的宽度(两只恒等宽):左右耳里模块连音浪各占多宽(`leftContent` / `rightContent`,不含朝里的空)取较宽的那只,
    /// 再加 `earLyricGap`。模块贴耳朵外缘,较窄那只多出来的宽度落在歌词这一侧,所以两侧的空都不小于 `earLyricGap`。
    public static func earWidth(leftContent: CGFloat, rightContent: CGFloat) -> CGFloat {
        max(leftContent, rightContent) + earLyricGap
    }

    public struct Fit: Equatable, Sendable {
        /// 稳态卡片的宽度。
        public let cardWidth: CGFloat
        /// 中间给歌词的那段宽度。
        public let lyricWidth: CGFloat
        public init(cardWidth: CGFloat, lyricWidth: CGFloat) {
            self.cardWidth = cardWidth
            self.lyricWidth = lyricWidth
        }
    }

    /// 卡片至少多宽才放得下:两只耳朵 + 两侧内边距 + 刘海 + 最窄的歌词段(有刘海时是左右两段加起来)。
    public static func minimumCardWidth(earWidth: CGFloat, cardPadding: CGFloat, notchWidth: CGFloat) -> CGFloat {
        2 * earWidth + 2 * cardPadding + notchWidth + minimumLyricWidth
    }

    /// 稳态宽 `steadyWidth`(已过耳朵下限)抬到放得下最窄一段歌词之后的卡片宽和歌词段宽(不含刘海)。
    public static func fit(steadyWidth: CGFloat, earWidth: CGFloat, cardPadding: CGFloat, notchWidth: CGFloat,
                           iconInset: CGFloat = 0) -> Fit {
        let width = max(steadyWidth, minimumCardWidth(earWidth: earWidth, cardPadding: cardPadding, notchWidth: notchWidth))
        // 两侧对称留位，单独挪一枚图标也不移动歌词中心。窄岛先保留最小歌词宽度。
        let available = width - 2 * cardPadding - 2 * earWidth - notchWidth
        let inset = min(max(0, iconInset), max(0, floor((available - minimumLyricWidth) / 2)))
        return Fit(cardWidth: width, lyricWidth: available - 2 * inset)
    }
}

/// 有刘海的屏上顶行那一句怎么跨过刘海:刘海左边那段(宽 `left`)和右边那段(宽 `right`)当成一条被刘海截断的文字带,
/// 带宽 = 两段之和,刘海那一截不占字。行视图在带上排成一行,带上 `[0, leftEnd)` 画在左段、从 `leftEnd` 起接着画在右段
/// (右段左沿就是 `leftEnd` 那一处),从左读到右是同一句;滚动时字从右段左沿直接接到左段 `leftEnd` 那里。
///
/// 句子那一行视图(逐字填色、配速滚动、跑马灯照旧)在带上的位置由 `lineFrame` 定,保证静止时刘海边不劈开字:
///  - 没有西文词的句子(中日文等,`Glyph.latin` 一个都没有):`leftEnd` 就是左段宽。
///    - 放得下:按对齐方式摆好(靠左 = 从左段左沿起,居中 = 带的正中,靠右 = 到右段右沿止),句子跨过刘海边时整句挪一点,
///      让刘海边落在最近的词缝(空格、标点、中日文每个字之间)上,挪不过 `shiftLimit`;词缝都太远时落在最近的字缝上。
///      只在带内挪,句子不出带;带里余量不够挪时按放不下处理(慢慢滚过那几个点)。
///    - 放不下:从左起滚、滚到句尾停住,两个停住的时刻各让刘海边落在字缝上:行视图左沿往右让出 `start`、右沿往左让出 `end`
///      (各不超过 `shiftLimit`),行视图宽 = 带宽 − 两头让出的。
///  - 有西文词的句子:碰到刘海边的西文词整个挪到右段(像换行),左段末尾留一截空,`leftEnd` = 那个词的词首;句子不挪。
///    只有词比右段还宽时才在字母间断(退回上面那套字缝规则)。刘海边落在空格里、词与词之间时照原样(空格没有字形)。
///    - 放得下:靠左从左段左沿起;居中时句子连同那截空整体居中(左右外侧空得一样多);靠右时让句尾尽量贴右段右沿:
///      挑放得进右段的最长一串整词放右段、其余放左段并贴着刘海。摆不下(右段放不进挪过去的部分)按放不下处理。
///    - 放不下:开头停住时句首在左段左沿,碰到刘海边的词挪到右段;滚到句尾停住时右段从一个整词的词首开始、放得下的整词都在右段,
///      行视图宽按这两个时刻算。中间滚动时字连续经过 `leftEnd`。
///  - 从右往左的句子、找不到落得下的缝时不挪。
/// 见 05 章决策 174、175。
public enum NotchTopRowAcrossNotch {
    /// 缝两边的字是什么:没有(句首句尾)、空白、西文这类靠空格分词的字(字母、数字、它们之间的标点)、其它(中日文等)。
    public enum Glyph: Sendable {
        case none
        case space
        case latin
        case other
    }

    /// 句子里一处可以断开的地方:离句首多远、是不是词缝、两边是什么字。
    public struct Boundary: Equatable, Sendable {
        public let x: CGFloat
        public let isWordBreak: Bool
        public let before: Glyph
        public let after: Glyph
        /// 前一个字是空白或标点,读到这里本来就要停一下。只有岛屏那套(`islandBoundaries`)填。
        public let isPause: Bool
        public init(x: CGFloat, isWordBreak: Bool, before: Glyph = .none, after: Glyph = .none, isPause: Bool = false) {
            self.x = x
            self.isWordBreak = isWordBreak
            self.before = before
            self.after = after
            self.isPause = isPause
        }

        /// 在一个西文词中间(两边都是西文字):断在这里会把词劈开。
        public var insideWord: Bool { before == .latin && after == .latin }
    }

    /// 句子那一行视图在文字带上的位置(带坐标,刘海不计):`x`、`width` 是行视图,`leftEnd` 是左段画到哪、右段从哪接着画,
    /// `breakX` 是落在 `leftEnd` 上的那处缝离句首多远(放不下时是开头停住那一刻)。
    public struct LineFrame: Equatable, Sendable {
        public let x: CGFloat
        public let width: CGFloat
        public let breakX: CGFloat?
        public let leftEnd: CGFloat
        public init(x: CGFloat, width: CGFloat, breakX: CGFloat?, leftEnd: CGFloat) {
            self.x = x
            self.width = width
            self.breakX = breakX
            self.leftEnd = leftEnd
        }
    }

    /// 刘海左右两段各多宽:卡片以刘海为中心,两段相等。
    public static func segments(lyricWidth: CGFloat) -> (left: CGFloat, right: CGFloat) {
        (lyricWidth / 2, lyricWidth / 2)
    }

    /// 一句里每处字缝离句首多远。`words` 是行视图逐段排的那几段(逐字时间轴的词,没有就是整句一段),段与段首尾相接、
    /// 每段按 `measure` 量宽(跟图层行 `OverlayRowLayout` 同一种排法);段内每个字(字素簇)之间都算一处缝。
    /// 句首、句尾也算词缝。
    public static func boundaries(words: [String], measure: (String) -> CGFloat) -> [Boundary] {
        indexedBoundaries(words: words, measure: measure).map(\.boundary)
    }

    /// 同上,带着每处缝在第几个字前面(句尾那处 = 字数)。
    static func indexedBoundaries(words: [String], measure: (String) -> CGFloat) -> [(index: Int, boundary: Boundary)] {
        var result: [(index: Int, boundary: Boundary)] = []
        var origin: CGFloat = 0
        var index = 0
        var previous: Character?
        for word in words {
            var prefix = ""
            for ch in word {
                let x = origin + measure(prefix)
                if let previous {
                    if x > (result.last?.boundary.x ?? 0) {
                        result.append((index, Boundary(x: x, isWordBreak: isWordBreak(previous, ch),
                                                       before: glyph(previous), after: glyph(ch))))
                    }
                } else {
                    result.append((index, Boundary(x: 0, isWordBreak: true, before: .none, after: glyph(ch))))
                }
                prefix.append(ch)
                previous = ch
                index += 1
            }
            origin += measure(word)
        }
        guard let previous, origin > 0 else { return [(0, Boundary(x: 0, isWordBreak: true))] }
        if result.last?.boundary.x == origin { result.removeLast() }
        result.append((index, Boundary(x: origin, isWordBreak: true, before: glyph(previous), after: .none)))
        return result
    }

    /// `a` 和 `b` 之间是不是词缝:挨着空白或标点,或者有一边是中日文(汉字、假名、全角符号,这些字之间本来就能断)。
    public static func isWordBreak(_ a: Character, _ b: Character) -> Bool {
        func loose(_ c: Character) -> Bool {
            c.isWhitespace || c.isPunctuation || c.unicodeScalars.contains { cjk($0) }
        }
        return loose(a) || loose(b)
    }

    /// 一个字算哪一类(`Glyph`):中日文、全角符号算 `other`,空白算 `space`,其余(字母、数字、半角标点,也包括靠空格分词的韩文)
    /// 算 `latin`。
    public static func glyph(_ c: Character) -> Glyph {
        if c.isWhitespace { return .space }
        return c.unicodeScalars.contains { cjk($0) } ? .other : .latin
    }

    private static func cjk(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x2E80...0x2FFF, 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF,
             0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    /// 句子那一行视图在带上的位置,规则见类型头注。`bandWidth` = 左段 + 右段,`split` = 左段宽(刘海边在带上的位置),
    /// `textWidth` 是整句排出来多宽,`boundaries` 按 `boundaries(words:measure:)` 给。
    public static func lineFrame(bandWidth: CGFloat, split: CGFloat, textWidth: CGFloat, boundaries: [Boundary],
                                 alignment: LyricDuet.Side, rightToLeft: Bool, shiftLimit: CGFloat) -> LineFrame {
        let whole = LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
        guard bandWidth > 0, textWidth > 0, !rightToLeft, !boundaries.isEmpty else { return whole }
        if boundaries.contains(where: { $0.before == .latin || $0.after == .latin }) {
            return wordFrame(bandWidth: bandWidth, split: split, textWidth: textWidth, boundaries: boundaries,
                             alignment: alignment, shiftLimit: shiftLimit)
        }
        return gapFrame(bandWidth: bandWidth, split: split, textWidth: textWidth, boundaries: boundaries,
                        alignment: alignment, shiftLimit: shiftLimit)
    }

    /// 一段不拆的占位(间奏三点、♪):只有首尾两道缝,碰到刘海边就整段挪到刘海一侧,挪得不过它自己的宽。
    public static func unbreakableFrame(bandWidth: CGFloat, split: CGFloat, width: CGFloat,
                                        alignment: LyricDuet.Side) -> LineFrame {
        lineFrame(bandWidth: bandWidth, split: split, textWidth: width,
                  boundaries: [Boundary(x: 0, isWordBreak: true), Boundary(x: width, isWordBreak: true)],
                  alignment: alignment, rightToLeft: false, shiftLimit: width)
    }

    private static func alignedOrigin(_ bandWidth: CGFloat, _ textWidth: CGFloat, _ alignment: LyricDuet.Side) -> CGFloat {
        switch alignment {
        case .leading: return 0
        case .center: return (bandWidth - textWidth) / 2
        case .trailing: return bandWidth - textWidth
        }
    }

    /// 没有西文词的句子:刘海边落在字缝上,`leftEnd` = 左段宽。
    private static func gapFrame(bandWidth: CGFloat, split: CGFloat, textWidth: CGFloat, boundaries: [Boundary],
                                 alignment: LyricDuet.Side, shiftLimit: CGFloat) -> LineFrame {
        let whole = LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
        if textWidth <= bandWidth {
            let origin = alignedOrigin(bandWidth, textWidth, alignment)
            guard origin < split, origin + textWidth > split else { return whole }
            let lower = -origin, upper = bandWidth - textWidth - origin
            if let pick = nearest(boundaries, limit: shiftLimit, shift: { split - origin - $0.x },
                                  allowed: { $0 >= lower - 0.001 && $0 <= upper + 0.001 }) {
                return LineFrame(x: split - origin - pick.x, width: bandWidth, breakX: pick.x, leftEnd: split)
            }
        }
        let start = nearest(boundaries, limit: shiftLimit, shift: { split - $0.x }, allowed: { $0 >= 0 })
        let end = nearest(boundaries, limit: shiftLimit, shift: { bandWidth - textWidth + $0.x - split }, allowed: { $0 >= 0 })
        let lead = start.map { split - $0.x } ?? 0
        let trail = end.map { bandWidth - textWidth + $0.x - split } ?? 0
        let width = bandWidth - lead - trail
        guard width < textWidth else { return whole }
        return LineFrame(x: lead, width: width, breakX: start?.x, leftEnd: split)
    }

    /// 刘海边落在句子的哪一格:缝上 / 空白里(都劈不开字)、一个放得进右段的西文词里(给出词首词尾)、别的(中日文字、比右段还宽的词)。
    private enum Cell {
        case clear
        case word(start: CGFloat, end: CGFloat)
        case other
    }

    private static func cell(at pos: CGFloat, in boundaries: [Boundary], rightWidth: CGFloat) -> Cell {
        guard let below = boundaries.lastIndex(where: { $0.x <= pos + 0.001 }) else { return .other }
        if abs(boundaries[below].x - pos) <= 0.001, !boundaries[below].insideWord { return .clear }
        guard below + 1 < boundaries.count else { return .clear }
        switch boundaries[below].after {
        case .space, .none: return .clear
        case .other: return .other
        case .latin:
            var first = below
            while first > 0, boundaries[first].insideWord { first -= 1 }
            var last = below + 1
            while last < boundaries.count - 1, boundaries[last].insideWord { last += 1 }
            let start = boundaries[first].x, end = boundaries[last].x
            return end - start <= rightWidth ? .word(start: start, end: end) : .other
        }
    }

    /// 有西文词的句子:碰到刘海边的词整个挪到右段,规则见类型头注。
    private static func wordFrame(bandWidth: CGFloat, split: CGFloat, textWidth: CGFloat, boundaries: [Boundary],
                                  alignment: LyricDuet.Side, shiftLimit: CGFloat) -> LineFrame {
        let right = bandWidth - split
        if textWidth <= bandWidth {
            let natural = alignedOrigin(bandWidth, textWidth, alignment)
            guard natural < split, natural + textWidth > split else {
                return LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
            }
            var candidates: [CGFloat] = []
            switch alignment {
            case .leading:
                candidates = [0]
            case .center:
                if case .word(let start, _) = cell(at: split - natural, in: boundaries, rightWidth: right) {
                    candidates.append(bandWidth - textWidth - split + start)
                }
                candidates += [natural, 0]
            case .trailing:
                if let start = boundaries.first(where: { $0.x >= textWidth - right - 0.001 && !$0.insideWord && $0.after != .space }) {
                    candidates.append(split - start.x)
                }
                candidates += [natural, 0]
            }
            for origin in candidates where origin >= -0.001 {
                let view = origin - natural
                switch cell(at: split - origin, in: boundaries, rightWidth: right) {
                case .clear where origin + textWidth <= bandWidth + 0.001:
                    return LineFrame(x: view, width: bandWidth, breakX: split - origin, leftEnd: split)
                case .word(let start, _) where textWidth - start <= right + 0.001 && origin + start <= split + 0.001:
                    return LineFrame(x: view, width: bandWidth, breakX: start, leftEnd: origin + start)
                default:
                    continue
                }
            }
        }
        let startCell = cell(at: split, in: boundaries, rightWidth: right)
        let leftEnd: CGFloat
        switch startCell {
        case .clear: leftEnd = split
        case .word(let start, _): leftEnd = start
        case .other:
            return gapFrame(bandWidth: bandWidth, split: split, textWidth: textWidth, boundaries: boundaries,
                            alignment: alignment, shiftLimit: shiftLimit)
        }
        let reach = boundaries.filter { $0.x >= textWidth - right - 0.001 && $0.x > leftEnd + 0.001 }
        guard let tail = reach.first(where: { !$0.insideWord && $0.after != .space && $0.x < textWidth - 0.001 }) ?? reach.first else {
            return LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
        }
        let width = leftEnd + textWidth - tail.x
        guard width < textWidth else { return LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split) }
        return LineFrame(x: 0, width: width, breakX: leftEnd, leftEnd: leftEnd)
    }

    /// 挪动量不超过 `limit`、`allowed` 认可的缝里挑一处:先挑词缝里挪得最少的,没有再挑字缝里挪得最少的。
    private static func nearest(_ boundaries: [Boundary], limit: CGFloat, shift: (Boundary) -> CGFloat,
                                allowed: (CGFloat) -> Bool) -> Boundary? {
        let usable = boundaries.filter { b in
            let d = shift(b)
            return abs(d) <= limit && allowed(d)
        }
        func best(_ list: [Boundary]) -> Boundary? { list.min { abs(shift($0)) < abs(shift($1)) } }
        return best(usable.filter(\.isWordBreak)) ?? best(usable)
    }
}
