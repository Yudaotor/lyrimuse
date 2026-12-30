import AppKit

/// 「显示简介」面板标签那一列的宽:按此刻真要显示的标签里最长的定,歌词窗口和网页歌词共用。见 07 章决策 260。
///
/// 上限之外的标签在词间折行;上限留得比各语言标签里最长的单个词宽,不会从词中间断开。
public enum InfoPanelLabelColumn {
    public static let fontSize: CGFloat = 12
    public static let minWidth: CGFloat = 52
    public static let maxWidth: CGFloat = 120
    /// 标签列和值之间的空。
    public static let spacing: CGFloat = 10

    public static func width(labels: [String]) -> CGFloat {
        let longest = labels.map(naturalWidth).max() ?? 0
        // 多留 1:SwiftUI 按像素取整后的行宽可能比量出来的略大,差一点就会折行。
        return min(maxWidth, max(minWidth, ceil(longest) + 1))
    }

    public static func naturalWidth(_ label: String) -> CGFloat {
        NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: fontSize)]).size().width
    }
}
