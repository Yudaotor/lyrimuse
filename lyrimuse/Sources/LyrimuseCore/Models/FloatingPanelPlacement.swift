import CoreGraphics
import LyrimuseCoreBase

/// 窗内自绘浮层(歌词窗口的输出面板、「⋯」菜单和它点出的几块面板)的落点:先按锚点给的首选位置摆,
/// 出了窗口就往回推,外框离窗口边至少 `margin`;理想尺寸比窗口还宽时收到窗口里,行内文字自己截断。
/// 纯函数,selftest 覆盖;SwiftUI 那一层是 `LyricsWindowView` 里的 `FloatingPanelLayout`。见 07 章决策 211。
public enum FloatingPanelPlacement {
    /// 浮层外框离窗口边至少这么多。
    public static let margin: CGFloat = 8

    /// 一个方向上能给浮层的最大长度。
    public static func maxLength(container: CGFloat, margin: CGFloat = margin) -> CGFloat {
        max(0, container - 2 * margin)
    }

    /// 浮层该摆多宽:`ideal` 是问它理想尺寸报的,`needed` 是按 `ideal` 给它宽时实际占的。定了理想宽的浮层不管里面放不放得下
    /// 都报那个宽(俄语「你的常听」两排分段比 300 宽),照它摆会伸出窗外,所以取宽的那个,再按窗口收。
    public static func width(ideal: CGFloat, needed: CGFloat, container: CGFloat, margin: CGFloat = margin) -> CGFloat {
        min(max(ideal, needed), maxLength(container: container, margin: margin))
    }

    /// 一个方向上的起点:首选起点夹进 [lower + margin, upper - margin - length]。浮层比可用长度还长时贴 `lower + margin`。
    public static func origin(preferred: CGFloat, length: CGFloat, lower: CGFloat = 0, upper: CGFloat,
                              margin: CGFloat = margin) -> CGFloat {
        max(lower + margin, min(preferred, upper - margin - length))
    }

    /// 浮层的外框:`size` 是浮层量出来的尺寸(调用方已按 `maxLength` 收过宽),`preferred` 是锚点给的左上角。
    /// `bounds` 是浮层能占的范围,跟 `preferred` 同一个坐标系;歌词窗口里它比摆浮层的内容区多出顶部 safe area
    /// 那一截(标题栏那一行也是窗口里看得见的地方),所以 `minY` 可以是负的。
    public static func frame(preferred: CGPoint, size: CGSize, bounds: CGRect,
                             margin: CGFloat = margin) -> CGRect {
        CGRect(x: origin(preferred: preferred.x, length: size.width, lower: bounds.minX, upper: bounds.maxX, margin: margin),
               y: origin(preferred: preferred.y, length: size.height, lower: bounds.minY, upper: bounds.maxY, margin: margin),
               width: size.width, height: size.height)
    }
}

/// 挂在某颗按钮上的浮层(歌词窗口「…」菜单)此刻画不画、贴着哪块矩形。
///
/// 按钮在不在由调用方按自己的状态给,**别拿锚点有没有值当判据**:按钮随内容切换插入 / 移除时,SwiftUI 在同一帧里
/// 会把 preference 的新旧两个值各交一遍,最后停在哪一个不一定,`onChange` 也可能整个漏掉(07 章决策 251)。
/// 引用类型、不发布变化:在求值途中记,不触发重算。
public final class PanelButtonAnchor {
    private var last: CGRect?

    public init() {}

    /// `live` 是这一次求值拿到的锚点矩形。按钮在、锚点却没值时用最近一次拿到的;按钮不在一律不画。
    public func rect(buttonShown: Bool, live: CGRect?) -> CGRect? {
        if let live { last = live }
        return buttonShown ? (live ?? last) : nil
    }
}
