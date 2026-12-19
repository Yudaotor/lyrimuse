import CoreGraphics

/// 歌词窗口完整尺寸(和照它画的网页歌词)左栏歌名、「歌手 — 专辑」两行放大到百分之几(设置里「歌名大小」那根滑杆)。
/// 只放大这两行的字和行框;歌词、封面、按钮不跟(那些各有「字号缩放」「控件大小」)。见 07 章决策 242。
public enum LyricsWindowTitleScale {
    public static let percentRange: ClosedRange<Double> = 100...200
    public static let percentStep: Double = 5
    public static let defaultPercent: Double = 100

    /// 百分比换成倍数。先夹进范围:存坏的值、别的版本写进来的越界值都按边界算。
    public static func factor(percent: Double) -> CGFloat {
        guard percent.isFinite else { return 1 }
        return CGFloat(min(max(percent, percentRange.lowerBound), percentRange.upperBound) / 100)
    }

    /// 那两行的尺寸。歌词窗口 `trackInfoTexts` 和网页歌词 `WebLyricsPlayerPane.layoutTitleRow` 共用这一份,两边不各写一遍。
    public struct Metrics: Equatable, Sendable {
        public let titleFontSize: CGFloat
        public let subtitleFontSize: CGFloat
        /// 每行跑马灯的定高框。跑马灯按框裁,框跟着字号一起放大,别只放大字。
        public let lineHeight: CGFloat
        /// 两行框之间的间距(负数,两个框叠一点)。
        public let lineSpacing: CGFloat

        /// 第二行框的上缘离第一行框上缘多远。
        public var subtitleTop: CGFloat { lineHeight + lineSpacing }
        /// 两行一共多高。
        public var height: CGFloat { lineHeight * 2 + lineSpacing }

        public init(factor: CGFloat = 1) {
            let f = max(1, factor)
            titleFontSize = 17 * f
            subtitleFontSize = 15.5 * f
            lineHeight = 22 * f
            lineSpacing = -3 * f
        }
    }
}
