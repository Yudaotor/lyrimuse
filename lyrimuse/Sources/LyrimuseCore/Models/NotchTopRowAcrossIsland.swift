import CoreGraphics
import LyrimuseCoreBase

/// 岛屏上「中间」那一句怎么跨过系统灵动岛。文字带、两份裁切、`LineFrame` 的意思同刘海屏(`NotchTopRowAcrossNotch`),不同的几处:
///  - 空当按系统灵动岛放歌时的宽度(`NotchTopRowLyrics.lineGap`),不是孔宽;
///  - 对齐方式没指定左右时整句居中:在离句子正中最近的字缝(优先空格、标点)断开,两半各贴着空当;
///  - 一侧就放得下的短句不拆,整句放在先读的那一侧、靠着空当(留 `restingInset`);
///  - 从右往左的句子照样挪到字缝上,先右后左;
///  - 泰文、老挝文的前置 / 后置元音跟着辅音,收尾标点跟着前一个字,夹在句子里的反方向几个词连成一段,都不在里面断。
/// 刘海屏的结果不许跟着变,所以这些规则单独放这里。见 05 章决策 227。
extension NotchTopRowAcrossNotch {
    /// 岛屏上的字缝:`boundaries(words:measure:)` 去掉不许断的那几处。离句首多远按读的方向量(从右往左的句子从右端量起)。
    public static func islandBoundaries(words: [String], rightToLeft: Bool, measure: (String) -> CGFloat) -> [Boundary] {
        var glued: Set<Int> = []
        var pauses: Set<Int> = []
        var index = 0
        var previous: Character?
        for word in words {
            let chars = Array(word)
            let against = chars.map { runsAgainst($0, rightToLeft: rightToLeft) }
            for (i, ch) in chars.enumerated() {
                if let previous {
                    if isGlued(previous, ch) { glued.insert(index) }
                    if previous.isWhitespace || previous.isPunctuation { pauses.insert(index) }
                }
                // 前后都有反方向的字、中间没有顺方向的字:这一段画出来的先后跟量宽的先后是反的,只能整段放一侧。
                if i > 0, insideRun(against, at: i) { glued.insert(index) }
                previous = ch
                index += 1
            }
        }
        var result: [Boundary] = []
        for b in indexedBoundaries(words: words, measure: measure) where !glued.contains(b.index) {
            result.append(Boundary(x: b.boundary.x, isWordBreak: b.boundary.isWordBreak, before: b.boundary.before,
                                   after: b.boundary.after, isPause: pauses.contains(b.index)))
        }
        return result
    }

    /// 岛屏上这一句的行视图在带上的位置,坐标按读的方向(从右往左的句子 0 在带的右端,`leftEnd` 是先读的那一段画到哪)。
    /// 换成看到的左右由 `sides` 做。`alignment` 是看到的左中右。
    public static func islandFrame(bandWidth: CGFloat, textWidth: CGFloat, boundaries: [Boundary], alignment: LyricDuet.Side,
                                   rightToLeft: Bool, shiftLimit: CGFloat) -> LineFrame {
        let split = bandWidth / 2, side = rightToLeft ? alignment.mirrored : alignment
        guard bandWidth > 0, textWidth > 0, !boundaries.isEmpty else {
            return LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
        }
        if side == .center, textWidth <= bandWidth {
            let natural = (bandWidth - textWidth) / 2
            if textWidth <= split {
                let inset = min(restingInset, split - textWidth)
                return LineFrame(x: split - inset - textWidth - natural, width: bandWidth, breakX: nil, leftEnd: split)
            }
            if let cut = balancedBreak(textWidth: textWidth, limit: split, boundaries: boundaries) {
                return LineFrame(x: split - cut - natural, width: bandWidth, breakX: cut, leftEnd: split)
            }
        }
        return lineFrame(bandWidth: bandWidth, split: split, textWidth: textWidth, boundaries: boundaries, alignment: side,
                         rightToLeft: false, shiftLimit: shiftLimit)
    }

    /// 整句放得下时从哪儿断:两半都不超过 `limit`、不劈词的缝里离正中最近的;空格、标点后面的缝离正中不超过句宽的
    /// `pauseReach` 时优先。没有合适的返回 nil。
    static func balancedBreak(textWidth: CGFloat, limit: CGFloat, boundaries: [Boundary]) -> CGFloat? {
        let usable = boundaries.filter {
            $0.before != .none && $0.after != .none && $0.after != .space && !$0.insideWord
                && $0.x <= limit + 0.001 && textWidth - $0.x <= limit + 0.001
        }
        func off(_ b: Boundary) -> CGFloat { abs(b.x - textWidth / 2) }
        let pause = usable.filter { $0.isPause && off($0) <= textWidth * pauseReach }.min { off($0) < off($1) }
        return (pause ?? usable.min { off($0) < off($1) })?.x
    }

    static let pauseReach: CGFloat = 0.2
    /// 不拆的短句离空当至少这么远(放得下时):间奏三点呼吸时会放大一圈,贴着边会被裁掉、在另一侧露出来。
    static let restingInset: CGFloat = 4
    /// 有西文这类靠空格分词的字时,先读的那一段挨着空当的边再收这么多:下一个词的笔画会越过词首一点(天城文的横线)。
    static let inkGuard: CGFloat = 1

    /// 两份行视图在空当左右两段里怎么摆:`leftShift` / `rightShift` 是行视图左沿离那一段左沿多远,`leftTrim` / `rightTrim`
    /// 是那一段挨着空当的边再往里收多少(挪走整词空出来的那截)。
    public struct Sides: Equatable, Sendable {
        public let leftShift: CGFloat
        public let rightShift: CGFloat
        public let leftTrim: CGFloat
        public let rightTrim: CGFloat
    }

    /// `frame` 按读的方向给,这里换成看到的左右。`segment` 是一段多宽。`spaced` = 句子里有靠空格分词的字(`inkGuard`)。
    public static func sides(_ frame: LineFrame, segment: CGFloat, rightToLeft: Bool, spaced: Bool) -> Sides {
        let hole = max(0, segment - frame.leftEnd) + (spaced && frame.breakX != nil ? inkGuard : 0)
        guard rightToLeft else {
            return Sides(leftShift: frame.x, rightShift: frame.x - frame.leftEnd, leftTrim: hole, rightTrim: 0)
        }
        let x = 2 * segment - frame.x - frame.width
        return Sides(leftShift: x + frame.leftEnd - segment, rightShift: x - segment, leftTrim: 0, rightTrim: hole)
    }

    /// 跟唱滚动时正在唱的位置停在行视图里多远(读的方向):比默认的比例处再靠前,留出一个字,让正在唱的那个字整个在先读的那一段,
    /// 不被空当拆成两半。
    public static func followAnchor(_ frame: LineFrame, glyphWidth: CGFloat) -> CGFloat {
        max(0, min(frame.width * MenuBarMarquee.followAnchorFraction, frame.leftEnd - frame.x - glyphWidth))
    }

    /// 两个字之间不许断:泰文、老挝文的前置元音后面,后置元音、收尾标点、句末小字和接不上前一个字的组合符号前面,开头标点后面。
    static func isGlued(_ a: Character, _ b: Character) -> Bool {
        guard let last = a.unicodeScalars.last?.value, let first = b.unicodeScalars.first else { return false }
        switch last {
        case 0x0E40...0x0E44, 0x0EC0...0x0EC4: return true
        default: break
        }
        switch first.value {
        case 0x0E30, 0x0E32, 0x0E33, 0x0E45, 0x0E46, 0x0EB0, 0x0EB2, 0x0EB3, 0x0EC6: return true
        default: break
        }
        switch first.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: break
        }
        return opening.contains(a) || closing.contains(b)
    }

    private static let opening: Set<Character> = ["「", "『", "（", "《", "〈", "【", "〔", "“", "‘", "［", "｛"]
    private static let closing: Set<Character> = [
        "」", "』", "）", "》", "〉", "】", "〕", "”", "’", "］", "｝", "，", "。", "、", "！", "？", "；", "：", "…", "～", "ー",
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ"
    ]

    /// 这个字的方向跟整句相反(从右往左的句子里数字也从左往右排)。没有方向的返回 nil。
    private static func runsAgainst(_ c: Character, rightToLeft: Bool) -> Bool? {
        for s in c.unicodeScalars {
            if LyricTextDirection.isStrongRightToLeft(s) { return !rightToLeft }
            if s.properties.isAlphabetic || s.properties.isIdeographic || s.properties.numericType != nil { return rightToLeft }
        }
        return nil
    }

    /// 第 `i` 个字跟前一个字之间,往两边找到的头一个有方向的字都跟整句相反。
    private static func insideRun(_ against: [Bool?], at i: Int) -> Bool {
        let before = against[..<i].last { $0 != nil } ?? nil, after = against[i...].first { $0 != nil } ?? nil
        return before == true && after == true
    }
}

extension LyricDuet.Side {
    /// 左右对调。
    var mirrored: LyricDuet.Side {
        switch self {
        case .leading: return .trailing
        case .center: return .center
        case .trailing: return .leading
        }
    }
}
