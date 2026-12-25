import CoreGraphics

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

    /// 悬空圆角岛在带孔真机上确认过没有:没确认前只有测试版画,正式版的岛屏照旧从顶边垂下来。放开给正式版只改这一个值,
    /// 条件见 05 章决策 218。
    static let floatingCardConfirmed = false

    /// 这个版本在岛屏上画不画悬空圆角岛。
    public static func floatsCard(version: String) -> Bool {
        floatingCardConfirmed || WhatsNew.isPrerelease(version)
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
    /// 收起;有指针停在卡片上(`hovered`)时展开收起归悬停管,点按不改。
    public static func tapExpansion(current: Bool, hovered: Bool) -> Bool {
        hovered ? current : !current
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

    init(isIsland: Bool, floats: Bool = false, topMargin: CGFloat = 0) {
        self.isIsland = isIsland
        self.floats = floats
        self.topMargin = topMargin
    }

    /// 刘海屏、无刘海屏。
    public static let none = NotchIslandPlacement(isIsland: false)

    /// `floats` 传 `NotchIsland.floatsCard(version:)`,或调试时指定的值;不是岛屏时不看它。
    public static func resolve(cutoutWidth: CGFloat, cutoutHeight: CGFloat, menuBarHeight: CGFloat,
                               floats: Bool) -> NotchIslandPlacement {
        guard NotchIsland.isIsland(width: cutoutWidth, height: cutoutHeight) else { return .none }
        guard floats else { return NotchIslandPlacement(isIsland: true) }
        return NotchIslandPlacement(isIsland: true, floats: true,
                                    topMargin: NotchIsland.topMargin(menuBarHeight: menuBarHeight, cutoutHeight: cutoutHeight))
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
    /// 画不画悬空圆角岛;false 看正式版在岛屏上的样子。
    public var floats: Bool

    public init(width: CGFloat, height: CGFloat, menuBarHeight: CGFloat, screenID: String? = nil, floats: Bool = true) {
        self.width = width
        self.height = height
        self.menuBarHeight = menuBarHeight
        self.screenID = screenID
        self.floats = floats
    }
}
