import CoreGraphics
import Foundation

/// 顶边中间是一颗摄像头孔(四周都有像素、孔左右的空当窄)的屏幕,跟从顶边垂下来的刘海分开对待。
///
/// 是不是岛屏只在这里判一次(`NotchIslandPlacement.resolve`),别处一律读 `NotchIslandPlacement`,不各自比宽高、不按机型。
/// 判据和取值的依据见 05 章决策 218。
public enum NotchIsland {
    /// 空当宽不到高的几倍算岛屏。刘海的宽高比在 5 以上,摄像头孔在 1.5 上下。
    public static let maximumAspect: CGFloat = 3

    /// 按系统报的空当宽高判。没有空当(宽或高为 0)的屏幕不是。
    public static func isIsland(width: CGFloat, height: CGFloat) -> Bool {
        width > 0 && height > 0 && width < height * maximumAspect
    }

    /// 正式版在岛屏上也画悬空圆角岛。改成 false 就收回到只有测试版画,正式版的岛屏从顶边垂下来。带孔的真机上还没有确认过样子,
    /// 见 05 章决策 225。
    static let floatsInStableReleases = true

    /// 这个版本在岛屏上画不画悬空圆角岛。
    public static func floatsCard(version: String) -> Bool {
        floatsInStableReleases || WhatsNew.isPrerelease(version)
    }

    /// 卡片顶边离屏幕顶边多远:菜单栏比空当高出来的那一截上下平分,卡片在菜单栏里居中。菜单栏高量不到(自动隐藏时报的是兜底值)
    /// 或差得离谱时按空当高的 1/16。取到半点,2x 屏上是整像素。
    public static func topMargin(menuBarHeight: CGFloat, cutoutHeight: CGFloat) -> CGFloat {
        let spare = menuBarHeight - cutoutHeight
        let margin = spare > 0 && spare <= cutoutHeight / 2 ? spare / 2 : cutoutHeight / 16
        return (margin * 2).rounded() / 2
    }

    /// 悬空时四个角默认的半径:跟空当一样高时是整颗胶囊,往下长高后按高度的一成、收在 20～28,且不小于空当高的一半,
    /// 所以随高度连续变、不回缩。
    public static func cornerRadius(height: CGFloat, cutoutHeight: CGFloat) -> CGFloat {
        max(0, min(height / 2, max(cutoutHeight / 2, min(28, max(20, height * 0.1)))))
    }

    /// 点在卡片空白处(按钮、歌词行、进度条自己接的不算)之后「点按撑开」这一路该是什么。触屏的一下点按没有悬停可依,靠它展开和
    /// 收起;有指针停在卡片上(`hovered`)时展开收起归悬停管,点按不改。`sinceExpanded` 是手指点的那一下离卡片展开多久
    /// (不是手指时 nil),刚展开时不收。
    public static func tapExpansion(current: Bool, hovered: Bool, sinceExpanded: TimeInterval? = nil) -> Bool {
        if hovered { return current }
        if current, let sinceExpanded, sinceExpanded < NotchTouchSession.reopenGuard { return true }
        return !current
    }

    /// 下面两项的数值都按这个空当宽量的,用户换显示缩放时跟着空当宽等比例变。
    static let measuredCutoutWidth: CGFloat = 59

    /// 岛屏上两只耳朵之间按多宽留空,收起、平时、展开都用它:系统灵动岛始终盖在卡片上面,放歌时比孔宽出一大截(最宽 148)。
    /// 59 宽的孔留 140,加上耳朵朝里各 6 的内缩,两侧内容之间空 152。不随放歌 / 暂停变,免得卡片来回跳。
    /// 取值依据见 05 章决策 220、226。
    public static func earGap(cutoutWidth: CGFloat) -> CGFloat {
        (140 * cutoutWidth / measuredCutoutWidth * 2).rounded() / 2
    }

    /// 菜单栏里的内容给顶边中间这个空当让开哪一段(横坐标)。岛屏上放歌时系统灵动岛比孔宽出一大截,所以以孔的中心居中、让 `earGap` 宽;
    /// 刘海屏就是刘海横跨的那一段。要真孔位置的(判断状态栏项在不在屏上、诊断)别用它。见 06 章决策 150。
    public static func menuBarYield(cutout: ClosedRange<CGFloat>, cutoutHeight: CGFloat) -> ClosedRange<CGFloat> {
        let width = cutout.upperBound - cutout.lowerBound
        guard isIsland(width: width, height: cutoutHeight) else { return cutout }
        let center = cutout.lowerBound + width / 2, half = max(width, earGap(cutoutWidth: width)) / 2
        return center - half...center + half
    }

    /// 摄像头孔本身在空当里的位置:空当从屏幕顶边量起(59×40),孔在它下面那一段(59×32,上沿离顶边 8,下沿对齐)。
    public static func hole(cutoutHeight: CGFloat) -> (top: CGFloat, height: CGFloat) {
        (cutoutHeight * 0.2, cutoutHeight * 0.8)
    }
}

/// 卡片在这块屏上按哪种屏幕摆。窗口控制器、编辑台预览按同一块屏的几何各算一份,视图从 `NotchChromeSource.island` 读。
public struct NotchIslandPlacement: Equatable, Sendable {
    /// 岛屏:空当周围都亮着,指针和手指也到得了孔的四周。
    public let isIsland: Bool
    /// 画成悬空的圆角岛:四角都圆,离开屏幕顶边 `topMargin`,把孔包在中间。
    public let floats: Bool
    /// 卡片顶边离屏幕顶边多远,不悬空时 0。
    public let topMargin: CGFloat
    /// 两只耳朵之间留空多宽(`NotchIsland.earGap`),不是岛屏时 0。
    public let earGap: CGFloat

    init(isIsland: Bool, floats: Bool = false, topMargin: CGFloat = 0, earGap: CGFloat = 0) {
        self.isIsland = isIsland
        self.floats = floats
        self.topMargin = topMargin
        self.earGap = earGap
    }

    /// 刘海屏、无刘海屏。
    public static let none = NotchIslandPlacement(isIsland: false)

    /// `floats` 传 `NotchIsland.floatsCard(version:)`,或调试时指定的值;不是岛屏时不看它。
    public static func resolve(cutoutWidth: CGFloat, cutoutHeight: CGFloat, menuBarHeight: CGFloat,
                               floats: Bool) -> NotchIslandPlacement {
        guard NotchIsland.isIsland(width: cutoutWidth, height: cutoutHeight) else { return .none }
        let gap = NotchIsland.earGap(cutoutWidth: cutoutWidth)
        guard floats else { return NotchIslandPlacement(isIsland: true, earGap: gap) }
        return NotchIslandPlacement(isIsland: true, floats: true,
                                    topMargin: NotchIsland.topMargin(menuBarHeight: menuBarHeight, cutoutHeight: cutoutHeight),
                                    earGap: gap)
    }

    /// 「悬停时淡化」穿透过之后,要不要换一扇新窗口让点击重新按像素透明度分(`NotchLyricRowPassThrough`)。只在岛屏上换:手指点按时
    /// 指针不一定在卡片上,窗口按指针位置收放点击就接不到。指针已经离开卡片,或者正在用手指(指针停在哪都不算)才换。见 05 章决策 223。
    public func renewsWindow(pointer region: NotchHoverHit.Region, touching: Bool) -> Bool {
        isIsland && (region == .outside || touching)
    }

    /// 卡片局部坐标里的一点:卡片顶边到屏幕顶边那条缝也算卡片,指针顶到屏幕边、手指点在缝上照样算在卡片上。
    public func cardPoint(_ point: CGPoint) -> CGPoint {
        point.y < 0 && point.y >= -topMargin ? CGPoint(x: point.x, y: 0) : point
    }
}

/// `debug/notch-island` 假装的那颗孔:宽高和那块屏的菜单栏高,`screenID` 为 nil 时每块屏都算。
public struct NotchIslandSimulation: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat
    public var menuBarHeight: CGFloat
    public var screenID: String?
    /// 画不画悬空圆角岛;false 看从顶边垂下来的样子。
    public var floats: Bool
    /// 把离屏幕顶边这么远的地方当作假装的那块屏的顶边,整扇窗口往下挪这么多:这台有真刘海时,卡片挪到真菜单栏下面才看得全。
    public var drop: CGFloat

    /// 假装的那颗孔在 `screenFrame` 这块屏上横跨的那一段(居中)。
    public func cutout(in screenFrame: CGRect) -> ClosedRange<CGFloat> {
        screenFrame.midX - width / 2...screenFrame.midX + width / 2
    }

    public init(width: CGFloat, height: CGFloat, menuBarHeight: CGFloat, screenID: String? = nil, floats: Bool = true,
                drop: CGFloat = 0) {
        self.width = width
        self.height = height
        self.menuBarHeight = menuBarHeight
        self.screenID = screenID
        self.floats = floats
        self.drop = drop
    }
}
