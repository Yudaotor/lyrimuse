import AppKit
import LyrimuseCoreBase

/// 灵动岛展开卡上那枚自绘说明气泡(App 侧 `QuickActionTooltipOverlay`)的文字怎么折行、折完多高。画气泡和给它留高度(空闲卡片
/// 就地编辑时按钮行下面那一条)读同一份,不能各量各的。见 05 章决策 214。
public enum NotchHintBubble {
    public static let fontSize: CGFloat = 11
    public static let horizontalPadding: CGFloat = 7
    public static let verticalPadding: CGFloat = 3
    /// 气泡跟它说明的那颗键(那排键)之间的距离。
    public static let gap: CGFloat = 5
    /// 最多折几行,窗口高度按它留。
    public static let maxLines = 4
    /// 一行字的高度、折行后每行的高度(系统字体 11pt medium 实测)。
    private static let singleLineHeight: CGFloat = 14
    private static let wrappedLineHeight: CGFloat = 13

    public static var font: NSFont { .systemFont(ofSize: fontSize, weight: .medium) }

    /// 气泡最宽 `maxWidth`(含左右内边距)时文字分成哪几行。放得下一行时原样一行。断好的行直接画,不再交给 SwiftUI 折:
    /// 两边折法差一个词,留的高度就跟画出来的对不上。
    public static func lines(_ text: String, maxWidth: CGFloat) -> [String] {
        let limit = maxWidth - 2 * horizontalPadding
        guard limit > 0, textWidth(text) > limit else { return [text] }
        let source = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var result: [String] = []
        var start = 0
        while start < source.length, result.count < maxLines {
            let count = result.count == maxLines - 1
                ? source.length - start : max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(limit)))
            result.append(source.substring(with: NSRange(location: start, length: count)).trimmingCharacters(in: .whitespaces))
            start += count
        }
        return result
    }

    public static func height(lineCount: Int) -> CGFloat {
        (lineCount > 1 ? CGFloat(lineCount) * wrappedLineHeight : singleLineHeight) + 2 * verticalPadding
    }

    /// 往上弹的气泡为躲刘海最多往下让多少:一行字、两行键的第一行正好用满,只压到格子上沿。再多会盖住键的图标,折成两行的名字
    /// 让到这里为止。
    public static let maxNotchShift: CGFloat = 10

    /// 往上弹的气泡上沿落在哪(`top` 是照常摆的位置):里面的字会伸到刘海下面时,往下让到字刚好在刘海下沿以下,别的不动。
    /// 字横着碰不到刘海的、上沿本来就够低的都保持原位。`notch` 是刘海左右两边(同一坐标),没有真刘海传 nil。见 05 章决策 216。
    public static func topClearingNotch(_ top: CGFloat, left: CGFloat, width: CGFloat, notch: ClosedRange<CGFloat>?,
                                        notchBottom: CGFloat) -> CGFloat {
        guard let notch, left + horizontalPadding < notch.upperBound,
              left + width - horizontalPadding > notch.lowerBound else { return top }
        return max(top, min(notchBottom - verticalPadding, top + maxNotchShift))
    }

    /// 量出实际大小之前用来摆位置的大小。
    public static func estimatedSize(_ lines: [String]) -> CGSize {
        CGSize(width: (lines.map(textWidth).max() ?? 0) + 2 * horizontalPadding, height: height(lineCount: lines.count))
    }

    private static func textWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }
}
