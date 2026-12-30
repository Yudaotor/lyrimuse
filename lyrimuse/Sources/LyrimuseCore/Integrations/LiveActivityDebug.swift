import Foundation

/// `debug/live-activity` 的参数,一次只认一项。
public enum LiveActivityDebug: Equatable, Sendable {
    /// 设置页的提示行,同时最多显示一条。
    public enum Notice: String, CaseIterable, Sendable {
        /// 系统设置里不让 Lyrimuse 发实时活动。
        case systemOff = "system-off"
        /// 用户手动关掉了那一条。
        case dismissed
        /// 系统不肯发:没有看得见的窗口。
        case needsWindow = "needs-window"
        /// 岛屏上灵动岛也开着。
        case overlap

        /// 开着却显示不出来、要用户动手才行。手动关掉的那一条是用户自己要的,重叠只是说明,都不算。
        public var needsAction: Bool { self == .systemOff || self == .needsWindow }
    }

    /// 假装这台机器和版本给用 / 不给用;nil 交还。
    case offer(Bool?)
    case enabled(Bool)
    case dismiss
    case showAgain
    /// 设置页固定显示这条提示;nil 交还。
    case notice(Notice?)

    public init?(offer: String?, on: String?, act: String?, notice: String?) {
        guard [offer, on, act, notice].compactMap({ $0 }).count == 1 else { return nil }
        if let offer {
            switch offer.lowercased() {
            case "on": self = .offer(true)
            case "off": self = .offer(false)
            case "auto": self = .offer(nil)
            default: return nil
            }
        } else if let on {
            guard on == "1" || on == "0" else { return nil }
            self = .enabled(on == "1")
        } else if let act {
            switch act.lowercased() {
            case "dismiss": self = .dismiss
            case "again": self = .showAgain
            default: return nil
            }
        } else {
            let raw = notice?.lowercased() ?? ""
            if raw == "auto" {
                self = .notice(nil)
            } else {
                guard let value = Notice(rawValue: raw) else { return nil }
                self = .notice(value)
            }
        }
    }

    public var query: (name: String, value: String) {
        switch self {
        case .offer(let value): return ("offer", value.map { $0 ? "on" : "off" } ?? "auto")
        case .enabled(let on): return ("on", on ? "1" : "0")
        case .dismiss: return ("act", "dismiss")
        case .showAgain: return ("act", "again")
        case .notice(let value): return ("notice", value?.rawValue ?? "auto")
        }
    }
}
