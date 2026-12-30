import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 悬浮歌词「悬停时淡化」:指针落在哪儿算悬停、淡到多少。只有桌面悬浮歌词用;迷你歌词窗是 `LyricsWindowMiniHoverFade`,
/// 灵动岛那一行有自己的一套。见 04 章决策 140。
public enum OverlayHoverFade {
    /// 「悬停时不透明度」的可调范围。上限留在一眼看得出淡了的地方;下限 0 = 文字、背景、控制排完全看不见。
    public static let range: ClosedRange<Double> = 0...0.7
    /// 滑杆每一格。
    public static let step: Double = 0.05
    public static let defaultValue: Double = 0.15
    /// 淡着的时候拖动窗口,至少显示到这么多:一扇看不见的窗口没法摆位置。
    public static let dragFloor: Double = 0.15
    /// 淡下去快、回来慢:扫过去要立刻让开,回来从容一点。
    public static let dimSeconds: Double = 0.12
    public static let restoreSeconds: Double = 0.18

    /// 存着的值夹回范围;没存过或不是有限数时按默认值。0 是有效值。
    public static func clamped(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultValue }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// 指针落在触发淡化的范围里没有。
    ///
    /// 背景看得见时范围是画出来的那张卡片(`card`),文字左右、上下的留白都算;背景完全透明时只认歌词文字(`text`)。
    /// 控制排不算:指针停在按钮上是要用按钮。
    ///
    /// 只管淡化。接不接住点击和拖动、⌘ 滚轮调字号、控制排出不出来都按歌词文字判,别拿这里的结果去喂它们:
    /// 整张卡片都接住点击的话,背景盖着的地方就点不到下层窗口了。
    ///
    /// 矩形还没上报(刚显示)时往下退:没有卡片按文字判,没有文字按整窗判。空矩形当没上报。
    public static func isHovering(
        at point: CGPoint, insideWindow: Bool, backgroundVisible: Bool, card: CGRect?, text: CGRect?, onControls: Bool
    ) -> Bool {
        guard insideWindow else { return false }
        func reported(_ rect: CGRect?) -> CGRect? { rect.flatMap { $0.isEmpty ? nil : $0 } }
        if backgroundVisible {
            if onControls { return false }
            if let card = reported(card) { return card.contains(point) }
        }
        return reported(text)?.contains(point) ?? true
    }

    /// 整窗内容此刻的不透明度,1 = 没淡。调整宽度时不淡:指针就在窗口上来回,淡掉看不清折行。
    public static func opacity(
        enabled: Bool, hovering: Bool, adjustingWidth: Bool, dragging: Bool, dimmed: Double
    ) -> Double {
        guard enabled, hovering, !adjustingWidth else { return 1 }
        let value = clamped(dimmed)
        return dragging ? max(value, dragFloor) : value
    }
}
