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

    public init(isIsland: Bool) {
        self.isIsland = isIsland
    }

    /// 刘海屏、无刘海屏。
    public static let none = NotchIslandPlacement(isIsland: false)

    public static func resolve(cutoutWidth: CGFloat, cutoutHeight: CGFloat) -> NotchIslandPlacement {
        NotchIsland.isIsland(width: cutoutWidth, height: cutoutHeight) ? NotchIslandPlacement(isIsland: true) : .none
    }
}

/// `debug/notch-island` 假装的那颗孔:宽高和那块屏的菜单栏高,`screenID` 为 nil 时每块屏都算。
public struct NotchIslandSimulation: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat
    public var menuBarHeight: CGFloat
    public var screenID: String?

    public init(width: CGFloat, height: CGFloat, menuBarHeight: CGFloat, screenID: String? = nil) {
        self.width = width
        self.height = height
        self.menuBarHeight = menuBarHeight
        self.screenID = screenID
    }
}
