import Foundation

/// 菜单栏面板顶上那几条横条:同一时刻只摆一条,排前面的先出,它没了再轮到下一条。见 06 章决策 147。
public enum MenuBarPanelNotice: CaseIterable, Equatable, Sendable {
    /// 正在放的这家播放器自动化权限没开(`AutomationAlertMonitor`):喜欢、随机、循环因此用不了,先说。
    case automation
    /// 新支持了这个人的系统语言。
    case languageOffer
    case whatsNew
    case starPrompt

    /// `wants`:这一条此刻自己该不该出。
    public static func shown(_ wants: (MenuBarPanelNotice) -> Bool) -> MenuBarPanelNotice? {
        allCases.first(where: wants)
    }
}

/// 面板格子里图标圆底多大。见 06 章决策 147。
public enum PanelTileIcon {
    public static let diameter: CGFloat = 36
    /// 有名字折成两行时:36 的圆底加两行字会顶到格子上边(小、中、长条三档格高 72.25)。
    public static let compactDiameter: CGFloat = 30
    /// 名字 11pt,一行约 14、两行约 27。
    static let twoLineTitleHeight: CGFloat = 20

    /// `titleHeight` 是同一片格子里最高的那个名字的高(还没量到是 0):一片里只要有一个折行,整片一起缩,图标才对得齐。
    public static func diameter(titleHeight: CGFloat) -> CGFloat {
        titleHeight >= twoLineTitleHeight ? compactDiameter : diameter
    }

    /// 图标跟着圆底按比例缩。
    public static func glyph(_ glyph: CGFloat, diameter: CGFloat) -> CGFloat {
        diameter == Self.diameter ? glyph : (glyph * diameter / Self.diameter).rounded()
    }
}
