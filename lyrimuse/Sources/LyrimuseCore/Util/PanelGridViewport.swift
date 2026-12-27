import CoreGraphics
import Foundation

/// 菜单栏面板的格子多到一屏放不下时,网格露在外面的那一段:多高、滚到了哪儿。网格坐标(格子的坑位按它算)和页面坐标
/// (指针、跟着指针走的那一格按它算)差的就是滚过去的那一段,换算只在这里做。见 06 章决策 144。
public struct PanelGridViewport: Equatable, Sendable {
    /// 整块网格多高。
    public var contentHeight: CGFloat
    /// 露出来多高。
    public var height: CGFloat
    /// 往下滚了多少。
    public var offset: CGFloat

    /// 滚动区比网格上下各多出这么多:编辑时格子左上角的「−」伸出格子 4pt。不能再大,露进面板圆角外面会画到窗口外形以外。
    public static let bleed: CGFloat = 5
    /// 拖着格子离上下边这么近就开始自动滚。
    public static let edgeZone: CGFloat = 36
    /// 自动滚每一拍(60 分之一秒)最多挪多少。
    public static let maxStep: CGFloat = 10

    public init(contentHeight: CGFloat = 0, height: CGFloat = 0, offset: CGFloat = 0) {
        self.contentHeight = contentHeight
        self.height = height
        self.offset = offset
    }

    /// 露不全、要滚。差不到半点的是取整误差,不算。
    public var overflows: Bool { height > 0 && contentHeight - height > 0.5 }

    public var maxOffset: CGFloat { overflows ? contentHeight - height : 0 }

    /// 页面坐标换成网格坐标。
    public func gridPoint(_ page: CGPoint) -> CGPoint {
        CGPoint(x: page.x, y: page.y + offset)
    }

    /// 指针已经拖到露出来那一段的下面(底栏上):那里压着看不见的格子,不能当成对准它们。
    public func isBelow(_ page: CGPoint) -> Bool {
        overflows && page.y > height + Self.bleed
    }

    /// 拖着格子停在 `page` 时这一拍该滚多少(负 = 往上),越靠边越快;不在边上、或已经滚到头是 0。
    /// `width`:网格多宽,指针在左右外面(还在旁边「可添加」那块上)不滚。`limit`:只滚到网格开头这么高为止,传拖动开始那一刻的
    /// 网格高:拖到最下面那排会再多出一排空位,跟着往下滚就滚过了头,格子变成拖出网格、弹回原位。
    public func autoscrollStep(pointer page: CGPoint, width: CGFloat, limit: CGFloat = .infinity) -> CGFloat {
        guard overflows, page.x >= 0, page.x <= width else { return 0 }
        let maxOffset = min(self.maxOffset, max(limit - height, 0))
        func speed(_ depth: CGFloat) -> CGFloat { max(min(depth / Self.edgeZone, 1) * Self.maxStep, 1) }
        let above = Self.edgeZone - page.y
        let below = page.y - (height - Self.edgeZone)
        if above > 0, offset > 0 { return -min(speed(above), offset) }
        if below > 0, offset < maxOffset { return min(speed(below), maxOffset - offset) }
        return 0
    }

    /// 让网格里 `frame` 那一块整个露出来要滚到哪;已经露全了是 nil。
    public func offset(revealing frame: CGRect) -> CGFloat? {
        guard overflows else { return nil }
        if frame.minY < offset { return max(frame.minY, 0) }
        if frame.maxY > offset + height { return min(frame.maxY - height, maxOffset) }
        return nil
    }
}

extension PanelGridGeometry {
    /// 滚动区里拖着一格对准的坑位:指针在 `page`(页面坐标),按下点离格子左上角 `grab`。滚过去的那一段算进去再按网格认坑位;
    /// 拖到露出来那一段的下面是拖出了网格(nil)。
    public func dragCell(base: MenuBarPanelLayout, size: MenuBarPanelLayout.Size, page: CGPoint, grab: CGSize,
                         viewport: PanelGridViewport) -> (column: Int, row: Int)? {
        guard !viewport.isBelow(page) else { return nil }
        let pointer = viewport.gridPoint(page)
        return dragCell(base: base, size: size, origin: CGPoint(x: pointer.x - grab.width, y: pointer.y - grab.height),
                        pointer: pointer)
    }
}

/// 面板网格能滚时,指针落在「声音」格上的一次滚动归谁:调音量,还是接着滚网格。
///
/// 滚网格时格子从不动的指针下面经过,「声音」格一到指针下就接过去的话,滚着滚着音量就变了。所以归属在滚动开始时定,
/// 指针没挪开之前一直不变(两次滑动之间停一停也算没挪);挪开了,下一次滚动按那时指针下面是什么重新定。
public struct PanelScrollOwner: Equatable, Sendable {
    private var gridOwns: Bool?
    private var decidedAt: CGPoint?

    public init() {}

    /// 喂一个滚动事件,返回 true = 归网格,「声音」格别接。`overVolume`:此刻指针下面是不是「声音」格。
    public mutating func gridTakes(overVolume: Bool, phase: NotchScrollGesture.Phase, pointer: CGPoint) -> Bool {
        let starts = phase == .began || phase == .none
        let moved = PanelVolumeScroll.pointerMoved(from: decidedAt, to: pointer)
        if gridOwns == nil || (starts && moved) {
            gridOwns = !overVolume
            decidedAt = pointer
        }
        return gridOwns ?? false
    }
}
