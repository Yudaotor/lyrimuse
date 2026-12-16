import Foundation

/// 宽窗停播页左列(上唱片卡、下统计卡)放不下时的降级阶梯。`ViewThatFits(in: .vertical)` 从头挨档试,取第一档放得下的。
///
/// 顺序:最大那档封面试整段 → 每档封面(236 → 96)只摆段落前两行(都带译文)→ 收译文 → 收「你的常听」
/// → 走势图 92 / 72 / 52 → 不画走势 → 那两行缩小一号 → 最后才收歌词。封面优先于段落长度,整段只配最大那档封面;
/// `ViewThatFits` 每次重绘要把各档都量一遍,档数别随手加。歌词排在「你的常听」和走势后面收,见 07 章决策 233。
/// 走势图的数是这一档的最低高度,窗口有富余时长到 `chartMax`。
public enum IdleCardLadder {
    public enum Quote: Hashable, Sendable {
        /// 整段原文 + 译文 +「换一句」。
        case passage
        /// 段落前两行(`Passage.shortCount`;停不住时仍是整段)+ 这几行的译文 +「换一句」。
        case lead
        /// 同 `lead`,不带译文。
        case leadOnly
        /// 段落前两行,小一号,不带译文和「换一句」;停不住时不摆。
        case short
        /// 不摆歌词。
        case hidden
    }

    public struct Fit: Hashable, Sendable {
        public let cover: Double
        public let quote: Quote
        /// 走势图最低高度;nil = 不画。
        public let chart: Double?
        public let artists: Bool
        /// 文字列放不下按钮排时,按钮排挪到整张卡底下。
        public let buttonsBelow: Bool

        public init(cover: Double, quote: Quote, chart: Double?, artists: Bool, buttonsBelow: Bool) {
            self.cover = cover
            self.quote = quote
            self.chart = chart
            self.artists = artists
            self.buttonsBelow = buttonsBelow
        }
    }

    public static let covers: [Double] = [236, 200, 180, 160, 140, 120, 96]
    /// 走势图最高长到这么高;再多的高度留在走势和「你的常听」之间。
    public static let chartMax: Double = 240
    public static let cardPadding: Double = 24
    public static let coverGap: Double = 24
    /// 文字列至少这么宽;再窄时按钮排挪到卡底下的判据是 `buttonsWidth`。
    public static let textMinWidth: Double = 210
    public static let buttonsWidth: Double = 250

    public static func ladder(width: Double) -> [Fit] {
        let room = width - cardPadding * 2 - coverGap
        let fitting = covers.filter { $0 <= room - textMinWidth }
        let sizes = fitting.isEmpty ? [covers[covers.count - 1]] : fitting
        let smallest = sizes[sizes.count - 1]
        func fit(_ c: Double, _ quote: Quote, chart: Double?, artists: Bool) -> Fit {
            Fit(cover: c, quote: quote, chart: chart, artists: artists, buttonsBelow: room - c < buttonsWidth)
        }
        var out = [fit(sizes[0], .passage, chart: 92, artists: true)]
        out += sizes.map { fit($0, .lead, chart: 92, artists: true) }
        out.append(fit(smallest, .leadOnly, chart: 92, artists: true))
        for chart in [92, 72, 52] as [Double] {
            out.append(fit(smallest, .leadOnly, chart: chart, artists: false))
        }
        out.append(fit(smallest, .leadOnly, chart: nil, artists: false))
        out.append(fit(smallest, .short, chart: nil, artists: false))
        out.append(fit(smallest, .hidden, chart: nil, artists: false))
        return out
    }
}
