import Foundation

/// 设置页分段名字后面那颗小点的意思。
public enum SettingsTabMark: Equatable, Sendable {
    /// 那一段里有要用户处理的事(橙色)。
    case attention
    /// 那一段管的功能正开着(强调色)。
    case enabled

    /// 两件事同时成立时只点一颗,「要处理」优先:开着但用不了,比开着更要紧。
    public static func resolve(needsAttention: Bool, isOn: Bool) -> SettingsTabMark? {
        if needsAttention { return .attention }
        return isOn ? .enabled : nil
    }
}
