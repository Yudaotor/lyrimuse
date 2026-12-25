import Foundation

/// `debug/dock-progress` 的参数,一次只认一项。
public enum DockProgressDebug: Equatable, Sendable {
    /// `on=1|0`:拨「在 Dock 图标上显示播放进度」(写真设置)。
    case enabled(Bool)
    /// `dock=1|0`:拨「在 Dock 中显示」(写真设置)。
    case showInDock(Bool)
    /// `low-power=on|off|auto`:当作开着 / 没开低电量模式,`auto` 交还。
    case lowPower(Bool?)
    /// `render=1`:把此刻交给 Dock 的那张画成 `dock-tile.png`,没画进度条时删掉旧的那张。
    case render

    public init?(on: String?, dock: String?, lowPower: String?, render: String?) {
        guard [on, dock, lowPower, render].compactMap({ $0 }).count == 1 else { return nil }
        if let raw = on ?? dock {
            guard raw == "1" || raw == "0" else { return nil }
            self = on != nil ? .enabled(raw == "1") : .showInDock(raw == "1")
        } else if let lowPower {
            switch lowPower.lowercased() {
            case "on": self = .lowPower(true)
            case "off": self = .lowPower(false)
            case "auto": self = .lowPower(nil)
            default: return nil
            }
        } else {
            guard render == "1" else { return nil }
            self = .render
        }
    }

    public var query: (name: String, value: String) {
        switch self {
        case .enabled(let on): return ("on", on ? "1" : "0")
        case .showInDock(let on): return ("dock", on ? "1" : "0")
        case .lowPower(let value): return ("low-power", value.map { $0 ? "on" : "off" } ?? "auto")
        case .render: return ("render", "1")
        }
    }
}
