import CoreGraphics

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
    public static func fit(steadyWidth: CGFloat, earWidth: CGFloat, cardPadding: CGFloat, notchWidth: CGFloat) -> Fit {
        let width = max(steadyWidth, minimumCardWidth(earWidth: earWidth, cardPadding: cardPadding, notchWidth: notchWidth))
        return Fit(cardWidth: width, lyricWidth: width - 2 * cardPadding - 2 * earWidth - notchWidth)
    }
}

/// 有刘海的屏上顶行那一句怎么跨过刘海:刘海左边那段(宽 `left`)和右边那段(宽 `right`)当成一条被刘海截断的文字带,
/// 带宽 = 两段之和,刘海那一截不占字。一句按带排成一行,带上 `[0, left)` 画在左段、`[left, 带宽)` 接着画在右段,
/// 从左读到右是同一句;滚动时字从右段左沿直接接到左段右沿。
///
/// 句子那一行视图(逐字填色、配速滚动、跑马灯照旧)在带上的位置由 `lineFrame` 定,保证几个静止时刻刘海边落在字缝上:
///  - 放得下:按对齐方式摆好(靠左 = 从左段左沿起,居中 = 带的正中,靠右 = 到右段右沿止),句子跨过刘海边时整句挪一点,
///    让刘海边落在最近的词缝(空格、标点、中日文每个字之间)上,挪不过 `shiftLimit`;词缝都太远时落在最近的字缝上。
///    只在带内挪,句子不出带;带里余量不够挪时按放不下处理(慢慢滚过那几个点)。
///  - 放不下:从左起滚、滚到句尾停住,两个停住的时刻各让刘海边落在字缝上:行视图左沿往右让出 `start`、右沿往左让出 `end`
///    (各不超过 `shiftLimit`),行视图宽 = 带宽 − 两头让出的。
///  - 从右往左的句子、找不到落得下的缝时不挪。
/// 见 05 章决策 174。
public enum NotchTopRowAcrossNotch {
    /// 句子里一处可以断开的地方:离句首多远、是不是词缝。
    public struct Boundary: Equatable, Sendable {
        public let x: CGFloat
        public let isWordBreak: Bool
        public init(x: CGFloat, isWordBreak: Bool) {
            self.x = x
            self.isWordBreak = isWordBreak
        }
    }

    /// 句子那一行视图在文字带上的位置(带坐标,刘海不计),`breakX` 是落在刘海边上的那处缝离句首多远(放不下时是开头停住那一刻)。
    public struct LineFrame: Equatable, Sendable {
        public let x: CGFloat
        public let width: CGFloat
        public let breakX: CGFloat?
        public init(x: CGFloat, width: CGFloat, breakX: CGFloat?) {
            self.x = x
            self.width = width
            self.breakX = breakX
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
        var result = [Boundary(x: 0, isWordBreak: true)]
        var origin: CGFloat = 0
        var previous: Character?
        for word in words {
            var prefix = ""
            for ch in word {
                if let previous {
                    let x = origin + measure(prefix)
                    if x > (result.last?.x ?? 0) { result.append(Boundary(x: x, isWordBreak: isWordBreak(previous, ch))) }
                }
                prefix.append(ch)
                previous = ch
            }
            origin += measure(word)
        }
        if origin > 0 {
            if result.last?.x == origin { result.removeLast() }
            result.append(Boundary(x: origin, isWordBreak: true))
        }
        return result
    }

    /// `a` 和 `b` 之间是不是词缝:挨着空白或标点,或者有一边是中日文(汉字、假名、全角符号,这些字之间本来就能断)。
    public static func isWordBreak(_ a: Character, _ b: Character) -> Bool {
        func loose(_ c: Character) -> Bool {
            c.isWhitespace || c.isPunctuation || c.unicodeScalars.contains { cjk($0) }
        }
        return loose(a) || loose(b)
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
        let whole = LineFrame(x: 0, width: bandWidth, breakX: nil)
        guard bandWidth > 0, textWidth > 0, !rightToLeft, !boundaries.isEmpty else { return whole }
        if textWidth <= bandWidth {
            let origin: CGFloat
            switch alignment {
            case .leading: origin = 0
            case .center: origin = (bandWidth - textWidth) / 2
            case .trailing: origin = bandWidth - textWidth
            }
            guard origin < split, origin + textWidth > split else { return whole }
            let lower = -origin, upper = bandWidth - textWidth - origin
            if let pick = nearest(boundaries, limit: shiftLimit, shift: { split - origin - $0.x },
                                  allowed: { $0 >= lower - 0.001 && $0 <= upper + 0.001 }) {
                return LineFrame(x: split - origin - pick.x, width: bandWidth, breakX: pick.x)
            }
        }
        let start = nearest(boundaries, limit: shiftLimit, shift: { split - $0.x }, allowed: { $0 >= 0 })
        let end = nearest(boundaries, limit: shiftLimit, shift: { bandWidth - textWidth + $0.x - split }, allowed: { $0 >= 0 })
        let lead = start.map { split - $0.x } ?? 0
        let trail = end.map { bandWidth - textWidth + $0.x - split } ?? 0
        let width = bandWidth - lead - trail
        guard width < textWidth else { return whole }
        return LineFrame(x: lead, width: width, breakX: start?.x)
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
