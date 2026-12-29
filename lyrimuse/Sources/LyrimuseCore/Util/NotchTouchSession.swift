import CoreGraphics
import Foundation

/// 岛屏上手指用卡片的这一段。手指没有「移开」,点开的卡片靠最后一次触碰后的一次性定时收起;触碰留在原处的指针不算悬停,
/// 指针真的动起来才交回悬停那套规则。时刻一律是开机后的秒数,指针坐标是屏幕坐标(卡片展开时局部坐标会跟着变)。
///
/// 系统送触碰时指针跟不跟过来没有定论,两种都要认:没跟过来时按下的位置不在指针那里;跟过来时指针是一步跳到位、马上按下。
/// 鼠标事件上的 `.touch` 子类型分不清触屏和触控板,别拿它单独当依据。见 05 章决策 219。
public struct NotchTouchSession: Equatable, Sendable {
    /// 最后一次触碰之后多久收起。
    public static let closeDelay: TimeInterval = 5
    /// 刚展开这么久以内的点按不算「收起」。
    public static let reopenGuard: TimeInterval = 0.6
    /// 指针到了新位置多久以内按下,算手指把它带过来的。
    public static let settleWindow: TimeInterval = 0.6
    /// 指针一步挪这么远算跳过去,不算走过去;按下的位置离指针这么远,按的不是鼠标。
    static let jumpDistance: CGFloat = 40
    /// 指针接连走这么多步算真的在动鼠标或触控板。
    static let mouseSteps = 3
    /// 按下之后这么久没有新的触碰事件,当作抬手那一下丢了。
    static let lostFingerDelay: TimeInterval = 10

    /// 最近用卡片的是手指,之后指针没有真的动过。
    public private(set) var isActive = false
    private var fingerDown = false
    private var lastTouch: TimeInterval = 0
    private var lastPointer: CGPoint?
    private var arrivedAt: TimeInterval = 0
    private var steps = 0

    public init() {}

    /// 指针在卡片上报了一个位置。返回 true:鼠标真的动了,从这里起归悬停管。
    public mutating func pointerMoved(to point: CGPoint, at time: TimeInterval) -> Bool {
        if fingerDown {
            guard time - lastTouch >= Self.lostFingerDelay else {
                lastPointer = point
                return false
            }
            fingerDown = false
        }
        guard let last = lastPointer else {
            arrive(at: point, time: time)
            return false
        }
        let distance = hypot(point.x - last.x, point.y - last.y)
        guard distance > 0.5 else { return false }
        if distance > Self.jumpDistance {
            arrive(at: point, time: time)
        } else {
            lastPointer = point
            steps += 1
        }
        guard isActive, steps >= Self.mouseSteps else { return false }
        isActive = false
        return true
    }

    private mutating func arrive(at point: CGPoint, time: TimeInterval) {
        lastPointer = point
        arrivedAt = time
        steps = 1
    }

    /// 指针离开了卡片。手指抬起后系统把指针挪走也会走到这里,所以不结束这一段。
    public mutating func pointerLeft() {
        lastPointer = nil
        steps = 0
    }

    /// 卡片上按下了一下。`hovered` = 指针此刻停在卡片上,`direct` = 系统明说是手指。返回这一下是不是手指。
    public mutating func pressed(at point: CGPoint, pointer: CGPoint, hovered: Bool, direct: Bool, time: TimeInterval) -> Bool {
        let away = hypot(point.x - pointer.x, point.y - pointer.y) > Self.jumpDistance
        let carried = steps < Self.mouseSteps && time - arrivedAt <= Self.settleWindow
        guard isActive || direct || !hovered || away || carried else { return false }
        isActive = true
        fingerDown = true
        rest(pointer: pointer, time: time)
        return true
    }

    /// 抬手。
    public mutating func released(pointer: CGPoint, time: TimeInterval) {
        guard isActive else { return }
        fingerDown = false
        rest(pointer: pointer, time: time)
    }

    private mutating func rest(pointer: CGPoint, time: TimeInterval) {
        lastTouch = time
        lastPointer = pointer
        steps = 0
    }

    /// 窗口收走了:抬手、离开都不会再来。停在原处的指针仍然不算悬停。
    public mutating func surfaceHidden() {
        fingerDown = false
        pointerLeft()
    }

    /// 卡片换到别的几何上。从岛屏换出去时手指这一段作废,返回 false:手指点开的卡片也要收,别的屏上没有定时收它。
    /// 其余情况什么都不动,`tapExpanded` 原样返回:刘海屏、无刘海屏上鼠标点按撑开的不归手指管。
    public mutating func moved(from old: NotchIslandPlacement, to new: NotchIslandPlacement, tapExpanded: Bool) -> Bool {
        guard old.isIsland, !new.isIsland else { return tapExpanded }
        self = NotchTouchSession()
        return false
    }

    /// 定时到点该做什么。
    public enum CloseStep: Equatable, Sendable {
        /// 不归这里管:没在用手指,或者卡片不是点开的。
        case ignore
        /// 编辑、面板开着:不收,它们关掉时重新计时。
        case hold
        /// 正按着、拖着,没有结束的信号可等:再等一轮。
        case retry
        case close
    }

    /// `panelOpen` = 就地编辑、声音面板、菜单栏面板开着;`held` = 有鼠标键按着(拖文件也算)、菜单或简介浮框开着。
    public func closeStep(tapExpanded: Bool, panelOpen: Bool, held: Bool, now: TimeInterval) -> CloseStep {
        guard isActive, tapExpanded else { return .ignore }
        if panelOpen { return .hold }
        if held || (fingerDown && now - lastTouch < Self.lostFingerDelay) { return .retry }
        return .close
    }
}
