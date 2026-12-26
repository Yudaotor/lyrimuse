import Foundation

/// 实时活动给不给用。系统够不够新、这个版本放不放,都只在这里判。
public enum LiveActivityGate {
    /// 正式版也提供。改成 false 就收回到只有测试版提供。带系统灵动岛的机型上还没有确认过显示,见 20 章决策 10。
    static let offeredInStableReleases = true

    /// Mac 从 27.3 起才能发实时活动。
    public static func systemSupports(major: Int, minor: Int) -> Bool {
        (major, minor) >= (27, 3)
    }

    public static func isReleased(version: String) -> Bool {
        offeredInStableReleases || WhatsNew.isPrerelease(version)
    }
}
