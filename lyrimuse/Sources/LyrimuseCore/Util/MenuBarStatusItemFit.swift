import CoreGraphics

/// 状态栏那一格此刻在不在菜单栏上,被系统藏掉时歌词那一格收窄到多宽、还是只留图标。见 06 章决策 114。
///
/// 系统放不下一项时不报任何事件,按钮窗口照样存在、`occlusionState`、`isVisible` 照样报可见:要么被挪到屏幕外(落在主屏
/// 下沿外 `(0, -33)`、`screen` 为 nil),要么摆在菜单栏那一行却压在刘海后面。由 MenuBarAgent 排菜单栏的系统上还有第三种:
/// 窗口和辅助功能报的位置都在菜单栏上,画面上却没有它,系统在可见的那一串左边摆一颗「显示隐藏菜单栏项目」按钮,
/// 藏掉的项右缘对齐到这颗按钮的右缘、压在它底下。所以看窗口的 frame,读得到那颗按钮时再跟它比。
public enum MenuBarStatusItemFit {
    public enum Placement: String, Sendable {
        /// 窗口还没排好(高 0,冷启动头几秒),不下结论。
        case pending
        case onMenuBar
        /// 不在任何一块屏的菜单栏那一行里。
        case offScreen
        /// 在菜单栏那一行,内容压到了刘海。
        case underNotch
        /// 在菜单栏那一行,内容左缘在「显示隐藏菜单栏项目」按钮右缘的左边。
        case overflowed

        public var isHidden: Bool { self == .offScreen || self == .underNotch || self == .overflowed }
    }

    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// 刘海横跨的那一段(全局横坐标),没有刘海时 nil。
        public var notch: ClosedRange<CGFloat>?

        public init(frame: CGRect, notch: ClosedRange<CGFloat>?) {
            self.frame = frame
            self.notch = notch
        }
    }

    public enum Fallback: Equatable, Sendable {
        /// 整格(含歌词旁图标和余量)收窄到这个长度再建一次。
        case narrow(CGFloat)
        /// 不再显示歌词,只留图标。
        case iconOnly
    }

    /// 歌词格最窄多宽,跟「最大宽度」滑杆的下限相同。
    public static let minimumLyricsWidth: CGFloat = 80

    /// 状态栏项内容左缘离界线(「显示隐藏菜单栏项目」按钮右缘、刘海右沿、App 菜单右缘)至少留的距离。按钮右缘 864.5 时,
    /// 内容从 880 起放得下、从 875 起被藏掉。
    public static let edgeGap: CGFloat = 16
    /// 由 MenuBarAgent 排菜单栏的系统上,刘海右沿到「显示隐藏菜单栏项目」按钮右缘的距离(刘海 645.5～824.5,按钮 847～864.5):
    /// 有项被藏掉时这颗按钮占着这一截。
    public static let overflowButtonReserve: CGFloat = 40

    /// 按钮窗口此刻落在哪。`length` 是状态栏项的长度(内容宽),窗口比它宽出系统留的两侧边距,判刘海只看内容那一段。
    /// `overflowButton`:「显示隐藏菜单栏项目」按钮的 frame(AppKit 坐标),没有这颗按钮或读不到时 nil;
    /// 不在同一块屏的菜单栏那一行上时不看它。
    public static func placement(window: CGRect, length: CGFloat, screens: [Screen], overflowButton: CGRect? = nil) -> Placement {
        guard window.height > 0, window.width > 0 else { return .pending }
        guard let screen = screens.first(where: { isOnMenuBarRow(window, of: $0.frame) }) else { return .offScreen }
        let content = contentRect(window: window, length: length)
        if let notch = screen.notch, content.minX < notch.upperBound, content.maxX > notch.lowerBound {
            return .underNotch
        }
        if let button = overflowButton, isOnMenuBarRow(button, of: screen.frame), content.minX < button.maxX {
            return .overflowed
        }
        return .onMenuBar
    }

    /// 窗口里真正画内容的那一段:窗口两侧多出来的边距平分。
    public static func contentRect(window: CGRect, length: CGFloat) -> CGRect {
        let inset = max(0, (window.width - length) / 2)
        return window.insetBy(dx: inset, dy: 0)
    }

    /// 顶边离这块屏的上沿不到 4pt、左右都在屏里,就是在它的菜单栏那一行上(状态栏窗口顶边贴着上沿,
    /// 「显示隐藏菜单栏项目」按钮比上沿低 1pt)。
    static func isOnMenuBarRow(_ rect: CGRect, of screen: CGRect) -> Bool {
        abs(rect.maxY - screen.maxY) <= 4 && rect.minX >= screen.minX - 1 && rect.maxX <= screen.maxX + 1
    }

    /// 被藏掉之后整格最多还能多长:上一次在菜单栏上时内容的右缘(这一格往左长,右缘不动),减去左边的界线和 `edgeGap`。
    /// 界线:上一次在菜单栏上时左边那颗「显示隐藏菜单栏项目」按钮的右缘(`overflowButtonMaxX`);没有就是刘海右沿,
    /// 没有刘海是前台 App 菜单的右缘(`menusMaxX`,读不到按屏幕左缘),由 MenuBarAgent 排菜单栏时
    /// (`reservesOverflowButton`)再让出那颗按钮要占的 `overflowButtonReserve`。
    /// 上一次的位置不在任何一块屏的菜单栏上时 nil。只按自己是最左那一项估,左边还有别家的项时估大了,收窄之后仍放不下就只留图标。
    public static func fittingLength(lastPlacedContent: CGRect, screens: [Screen], menusMaxX: CGFloat?,
                                     overflowButtonMaxX: CGFloat? = nil, reservesOverflowButton: Bool = false) -> CGFloat? {
        guard let screen = screens.first(where: { isOnMenuBarRow(lastPlacedContent, of: $0.frame) }) else { return nil }
        let base = screen.notch?.upperBound ?? menusMaxX ?? screen.frame.minX
        let limit = overflowButtonMaxX ?? base + (reservesOverflowButton ? overflowButtonReserve : 0)
        return (lastPlacedContent.maxX - limit - edgeGap).rounded(.down)
    }

    /// 歌词那一格被藏掉之后怎么退:还没收窄过、估得出的长度够放 `minimumLength` 又比现在短,就收窄一次;否则只留图标。
    /// `minimumLength` 是歌词格 `minimumLyricsWidth` 加上歌词旁图标和余量的整格长度。
    public static func fallback(hiddenLength: CGFloat, fittingLength: CGFloat?, narrowedBefore: Bool,
                                minimumLength: CGFloat) -> Fallback {
        guard !narrowedBefore, let fittingLength, fittingLength >= minimumLength, fittingLength < hiddenLength else {
            return .iconOnly
        }
        return .narrow(fittingLength)
    }

    /// 歌词那一格最终的长度:不短于调试撑宽(`debug/menubar-slot?min-width=`,0 = 不撑),不长于收窄后的上限。
    public static func slotLength(_ natural: CGFloat, debugMinimum: CGFloat, cap: CGFloat?) -> CGFloat {
        let widened = max(natural, debugMinimum)
        guard let cap else { return widened }
        return min(widened, cap)
    }

    /// 收窄后歌词格(不含歌词旁图标和余量)最多多宽,用来夹「最大宽度」:装不下的句子在收窄的格里滚。
    public static func lyricsWidth(maxWidth: CGFloat, cap: CGFloat?, reserved: CGFloat) -> CGFloat {
        guard let cap else { return maxWidth }
        return min(maxWidth, max(cap - reserved, minimumLyricsWidth))
    }
}
