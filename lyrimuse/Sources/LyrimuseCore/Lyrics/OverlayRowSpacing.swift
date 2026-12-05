import CoreGraphics
import LyrimuseCoreBase

/// 悬浮歌词卡片里主行下面几行各自离上一行多远:读音 / 译文 / 下一句各一项(「排版」浮层那三根滑杆,单位 pt)。
///
/// 每一项管的是**那一行顶上**的间距,那一行不显示时它也不占地方。前奏 / 间奏时卡片里是「•••」→ 下一句 →
/// 它的读音 → 它的译文,各行照样用各自那一项。
///
/// 读音有两种形态,一项设置管两种:整行读音是卡片里单独一行,间距就是设置值;逐词读音画在主行同一张位图里,
/// 原本紧贴主行,按设置值比默认值多出的那一截挪(`perWordReadingGap`)。默认值下两种排版都跟没有这项设置时一样。
/// 见 04 章决策 48。
public enum OverlayRowSpacing {
    /// 三项的默认值,也是卡片里各行原来的间距。
    public static let defaultValue: Double = 4
    /// 译文、下一句的可调范围。可以是负的:行框在字的上下各自带一截空白,设成 0 两行字之间看上去仍隔着不少。
    public static let range: ClosedRange<Double> = -8...20
    /// 读音的可调范围。下限比另外两项高:逐词读音再往上挪,会压到主行字底下的描边。
    public static let romanizationRange: ClosedRange<Double> = -4...20

    /// 存着的值夹回范围;不是有限数时按默认值。
    public static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return defaultValue }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// 逐词读音跟主行之间多出来的距离(可以是负的):读音那一项比默认值多多少。整行读音那一行顶上的间距
    /// 正好也挪这么多,两种形态跟着同一个设置走同样的量。
    public static func perWordReadingGap(_ romanizationSpacing: Double) -> CGFloat {
        CGFloat(clamped(romanizationSpacing, to: romanizationRange) - defaultValue)
    }

    /// 紧挨在带逐词读音的那一块下面的一行(译文)顶上的间距。`readings`:那一块的读音标在哪儿,上面不是这种块时传 nil;
    /// 上面是整行读音那一行时传 `.below`(整行读音恒在字下方,那一行本身就是读音带)。
    /// 读音标在字下方时,那一块的底边就是读音带:读音字小,底下的空白远比主行字底下少,负的间距会把这一行压到读音上,
    /// 所以夹到不小于 0。读音在字上方、上面不是读音时原样。见 04 章决策 120、123。
    public static func spacing(_ value: Double, belowReadings readings: PerWordReadingPosition?) -> Double {
        readings == .below ? max(value, 0) : value
    }

    /// 「下一句」那一行顶上的间距(换句动画时是两格之间,上下交替时是下面那一格顶上)。紧挨着的两边有一边是读音带或「•••」时
    /// 负值夹到 0,其余原样:`belowIntroDots` 上面是前奏 / 间奏的圆点;`belowReadings` 上面是读音带(标在字下方的逐词读音那一块,
    /// 或整行读音那一行);`readingsOnTop` 这一行自己顶上是逐词读音(标在字上方)。这几种边上都没有字那样的空白,负的间距直接压上去。
    /// 见 04 章决策 123。
    public static func spacing(nextLine value: Double, belowIntroDots: Bool, belowReadings: Bool, readingsOnTop: Bool) -> Double {
        belowIntroDots || belowReadings || readingsOnTop ? max(value, 0) : value
    }

    /// 换句动画两格之间的间距(舞台的 `spacing`)。下一格里「下一句」那一行没画(关着、最后一句)时这一项没有自己那一行:
    /// 前奏 / 间奏时下一格顶上是接下来那句的读音或译文、直接接在「•••」下面,平时下一格是空的、负值把卡片底边提进上一格的字里,
    /// 都夹到 0;画着时同 `spacing(nextLine:…)` 已算好的值。见 04 章决策 123。
    public static func spacing(lineChangeStage value: Double, nextLineDrawn: Bool) -> Double {
        nextLineDrawn ? value : max(value, 0)
    }

    /// 紧接在前奏 / 间奏「•••」下面的一行(「下一句」那一行没画出来时,接下来那句的整行读音或译文)顶上的间距。
    /// 圆点那一行的行框只比圆点高一点,底下没有字那样的空白,负的间距会把这一行的字压到圆点上,所以夹到不小于 0。
    /// 见 04 章决策 122。
    public static func spacing(belowIntroDots value: Double) -> Double {
        max(value, 0)
    }

    /// 上下交替(04 章决策 98)一格里画的那一句:带不带逐词读音,真画了没有整行读音那一行、译文那一行(替另一格占的位不算)。
    public struct AlternateSlotLine: Equatable, Sendable {
        public var perWordReadings: Bool
        public var readingRow: Bool
        public var translationRow: Bool

        public init(perWordReadings: Bool, readingRow: Bool, translationRow: Bool) {
            self.perWordReadings = perWordReadings
            self.readingRow = readingRow
            self.translationRow = translationRow
        }
    }

    /// 上下交替两格里随读音带夹的几处间距:当前句那一格、下一句那一格各自译文那一行(真行或占位行)顶上,
    /// 和两格之间(当前句在上时是下一句那一格顶上,在下时是当前句那一格顶上)。
    public struct AlternateSlotSpacing: Equatable, Sendable {
        public let currentTranslation: Double
        public let nextTranslation: Double
        public let gapBelowCurrent: Double
        public let gapBelowNext: Double

        public init(currentTranslation: Double, nextTranslation: Double, gapBelowCurrent: Double, gapBelowNext: Double) {
            self.currentTranslation = currentTranslation
            self.nextTranslation = nextTranslation
            self.gapBelowCurrent = gapBelowCurrent
            self.gapBelowNext = gapBelowNext
        }
    }

    /// 上下交替两格的间距。两格都留出这一对句子里任一句带的整行读音行 / 译文行,没带的那一格画同高的占位行(04 章决策 100),
    /// 所以这里只看这一行位上画不画东西,不看哪一格是真行、哪一格是占位行:行结构一样的两格一样高,换句时另一格不上下挪。
    /// 读音行(真行或占位)下面的译文、上面那一格最后是读音行或标在字下方的逐词读音(两格都没有译文行)、下面那一格顶上是
    /// 标在字上方的逐词读音时,负值夹到 0;占位行是空白,夹到 0 只是比设定多留一点空。见 04 章决策 123、124。
    public static func alternateSlots(current: AlternateSlotLine, next: AlternateSlotLine,
                                      values: Values, readingPosition: PerWordReadingPosition) -> AlternateSlotSpacing {
        let reservesReadingRow = current.readingRow || next.readingRow
        let reservesTranslationRow = current.translationRow || next.translationRow
        func translation(_ slot: AlternateSlotLine) -> Double {
            spacing(values.translation, belowReadings: reservesReadingRow ? .below : slot.perWordReadings ? readingPosition : nil)
        }
        func gap(upper: AlternateSlotLine, lower: AlternateSlotLine) -> Double {
            let upperEndsWithReadings = !reservesTranslationRow
                && (reservesReadingRow || (upper.perWordReadings && readingPosition == .below))
            return spacing(nextLine: values.nextLine, belowIntroDots: false, belowReadings: upperEndsWithReadings,
                           readingsOnTop: lower.perWordReadings && readingPosition == .above)
        }
        return AlternateSlotSpacing(currentTranslation: translation(current), nextTranslation: translation(next),
                                    gapBelowCurrent: gap(upper: current, lower: next),
                                    gapBelowNext: gap(upper: next, lower: current))
    }

    /// 三项里的哪一项。
    public enum Item: Hashable, Sendable {
        case romanization, translation, nextLine

        /// 这一项的可调范围。
        public var range: ClosedRange<Double> {
            self == .romanization ? OverlayRowSpacing.romanizationRange : OverlayRowSpacing.range
        }
    }

    /// 三项一组,每一项都已夹回自己的范围。
    public struct Values: Equatable, Sendable {
        public private(set) var romanization: Double
        public private(set) var translation: Double
        public private(set) var nextLine: Double

        public init(romanization: Double, translation: Double, nextLine: Double) {
            self.romanization = OverlayRowSpacing.clamped(romanization, to: Item.romanization.range)
            self.translation = OverlayRowSpacing.clamped(translation, to: Item.translation.range)
            self.nextLine = OverlayRowSpacing.clamped(nextLine, to: Item.nextLine.range)
        }

        /// 三项都是默认值。
        public static let standard = Values(
            romanization: OverlayRowSpacing.defaultValue, translation: OverlayRowSpacing.defaultValue,
            nextLine: OverlayRowSpacing.defaultValue)

        /// 按项取值 / 改值;改进来的值同样夹回那一项的范围。
        public subscript(item: Item) -> Double {
            get {
                switch item {
                case .romanization: return romanization
                case .translation: return translation
                case .nextLine: return nextLine
                }
            }
            set {
                let value = OverlayRowSpacing.clamped(newValue, to: item.range)
                switch item {
                case .romanization: romanization = value
                case .translation: translation = value
                case .nextLine: nextLine = value
                }
            }
        }

        /// 逐词读音跟主行之间多出来的距离,见 `OverlayRowSpacing.perWordReadingGap`。
        public var perWordReadingGap: CGFloat { OverlayRowSpacing.perWordReadingGap(romanization) }
    }
}
