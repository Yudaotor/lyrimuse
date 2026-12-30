import CoreGraphics
import Foundation

/// 「锁定」「解锁」切换之后的一小段。那一格就地换了按钮,指针没动、连击还在继续,这里记两件事(04 章决策 151):
///  - 新按钮的矩形报来没有。没报来之前手里的矩形是另一种状态的,不拿它判指针压着哪一颗。
///  - 是不是用鼠标点的。是的话同一处的连击归这扇窗、什么也不触发:不派给换上来的按钮,也不漏到下层窗口。
public struct OverlayLockSwitch: Equatable, Sendable {
    /// 指针挪出这么远就不算连击。
    public static let clickSlop: CGFloat = 4
    /// 连击最多留这么久。系统的双击间隔可以调到好几秒,那么久点不到下层不行。
    public static let maxHold: TimeInterval = 1
    /// 新矩形最多等这么久。那一格换成提示胶囊时不会有新矩形报来。
    public static let layoutWait: TimeInterval = 0.5

    private var heldAt: CGPoint?
    private var heldUntil: TimeInterval = 0
    private var layoutDeadline: TimeInterval?

    public init() {}

    /// 鼠标点了「锁定」或「解锁」。`interval`:系统的双击间隔。
    public mutating func clicked(at point: CGPoint, now: TimeInterval, interval: TimeInterval) {
        heldAt = point
        heldUntil = now + min(interval, Self.maxHold)
    }

    /// 锁定状态变了(点按钮、菜单、快捷键都算):等新按钮的矩形。
    public mutating func switched(now: TimeInterval) { layoutDeadline = now + Self.layoutWait }

    public func layoutPending(now: TimeInterval) -> Bool { layoutDeadline.map { now < $0 } ?? false }

    /// 视图报来一批按钮矩形。返回 true:等的就是这一批,该按指针此刻的位置重判一次。
    public mutating func layoutReported(hasUnlockPill: Bool, positionLocked: Bool) -> Bool {
        guard layoutDeadline != nil, hasUnlockPill == positionLocked else { return false }
        layoutDeadline = nil
        return true
    }

    /// 还在接着连击。
    public func holdsClicks(now: TimeInterval) -> Bool { heldAt != nil && now < heldUntil }

    /// 距离放手还有多久,到点要重判一次。
    public func holdRemaining(now: TimeInterval) -> TimeInterval { holdsClicks(now: now) ? heldUntil - now : 0 }

    public mutating func pointerMoved(to point: CGPoint) {
        if let heldAt, hypot(point.x - heldAt.x, point.y - heldAt.y) > Self.clickSlop { release() }
    }

    /// 这一下按下是不是连击里的后一下:是就吞掉,并接着等下一下。
    public mutating func swallowsPress(at point: CGPoint, now: TimeInterval, interval: TimeInterval) -> Bool {
        pointerMoved(to: point)
        guard holdsClicks(now: now) else { return false }
        heldUntil = now + min(interval, Self.maxHold)
        return true
    }

    /// 不再接着连击(滚动了、窗口藏了)。
    public mutating func release() { heldAt = nil }
}
