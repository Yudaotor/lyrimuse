import Foundation

/// 实时活动给不给用。系统够不够新、这个版本放不放,都只在这里判。
public enum LiveActivityGate {
    /// 带系统灵动岛的新款上确认过显示没有:没确认前只有测试版提供。放开给正式版只改这一个值,条件见 20 章决策 5。
    static let confirmedOnIslandMac = false

    /// Mac 从 27.3 起才能发实时活动。
    public static func systemSupports(major: Int, minor: Int) -> Bool {
        (major, minor) >= (27, 3)
    }

    public static func isReleased(version: String) -> Bool {
        confirmedOnIslandMac || WhatsNew.isPrerelease(version)
    }
}
