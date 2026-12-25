import CoreGraphics

/// 判「悬停时淡化」那一刻歌词卡片摆在哪儿:左边、宽、定住的那条边(屏幕坐标)。指针没动、窗口自己挪了(换屏、换位置模式、
/// 调宽度、松手)之后,拿它比出卡片真挪了没有,挪了才重判。见 04 章决策 141。
///
/// 高度不算:换句变高变矮时定住的那条边不动。算进去的话,背景透明时指针停在字上,整窗会跟着换句忽明忽暗。
public struct OverlayFadePlacement: Equatable, Sendable {
    public var x: CGFloat
    public var width: CGFloat
    /// 贴底长的取窗口底边,别的取卡片顶边。别取窗口顶边:控制排换到卡片另一侧时窗口挪一格,卡片不动。
    public var anchorY: CGFloat

    public init(windowFrame: CGRect, controlsBelow: Bool, anchorsBottom: Bool) {
        x = windowFrame.minX
        width = windowFrame.width
        anchorY = anchorsBottom ? windowFrame.minY
            : OverlayPlacement.cardTop(windowTop: windowFrame.maxY, controlsBelow: controlsBelow)
    }

    /// 比起上次判的时候(nil = 还没判过)挪了没有。亚像素之内不算。
    public func moved(from judged: OverlayFadePlacement?) -> Bool {
        guard let judged else { return true }
        return abs(judged.x - x) >= 0.5 || abs(judged.width - width) >= 0.5 || abs(judged.anchorY - anchorY) >= 0.5
    }
}
