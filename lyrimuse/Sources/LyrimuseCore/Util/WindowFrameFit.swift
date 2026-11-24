import CoreGraphics
import Foundation

/// 把存下来的窗口 frame 摆回屏幕时的几何。歌词窗口完整尺寸和迷你尺寸共用这一份 ——
/// 两处各写一遍的话迟早只改一边。
public enum WindowFrameFit {
    /// 夹进给定范围(恢复位置时传 `reachableFrame`):先把尺寸压到放得下,再把原点推进来。存的时候屏幕
    /// 分辨率 / 缩放可能跟现在不同,不夹的话窗口会有一部分挂在屏幕外。
    public static func clamp(_ frame: CGRect, into visible: CGRect) -> CGRect {
        var f = frame
        f.size.width = min(f.width, visible.width)
        f.size.height = min(f.height, visible.height)
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        return f
    }

    /// 存下来的窗口位置摆回去时能待的范围:整块屏扣掉菜单栏那条(顶边取 `visibleFrame` 的顶边),Dock 那条算在内。
    /// 别拿 `visibleFrame` 当这个范围:它扣掉的是 Dock 所在那一整条(底边时是整个屏宽),窗口放在 Dock 旁边、
    /// 底边低于 Dock 顶边是能拖出来的正常摆法,按它夹会在每次恢复时把窗口推上去(04 章决策 117)。
    public static func reachableFrame(screen: CGRect, visible: CGRect) -> CGRect {
        CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: max(0, visible.maxY - screen.minY))
    }

    /// 迷你窗该用的尺寸:用户拖过的尺寸(宽高都 > 0 才算)优先,否则默认;不小于下限;有屏幕时
    /// 不大于可见区。
    ///
    /// `retiredDefaults`:以前版本的默认尺寸。挪动迷你窗也会把当时的尺寸存下来,所以存的值等于某个旧默认,
    /// 多半只是挪过窗、从没拖过大小,按没存过处理,换成现在的默认。
    public static func miniSize(saved: CGSize?, defaultSize: CGSize, minimum: CGSize,
                                visible: CGSize?, retiredDefaults: [CGSize] = []) -> CGSize {
        var size = defaultSize
        if let saved, saved.width > 0, saved.height > 0, !retiredDefaults.contains(saved) { size = saved }
        size.width = max(size.width, minimum.width)
        size.height = max(size.height, minimum.height)
        if let visible {
            size.width = min(size.width, visible.width)
            size.height = min(size.height, visible.height)
        }
        return size
    }
}
