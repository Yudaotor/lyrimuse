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
    /// 换卡片样式、歌词列表行数、胶囊两侧的内容(`LiveActivityPillSides.name`),跟设置页走同一个设置。
    case card(LiveActivityCardStyle)
    case lines(Int)
    case pill(LiveActivityPillSides)
    /// 正选着的那种胶囊一侧的字排多宽。
    case pillWidth(Int)
    /// 音浪按这个层数画,不看减弱动态效果和低电量;nil 交还。
    case wave(Int?)

    public init?(offer: String?, on: String?, act: String?, notice: String?, card: String? = nil, lines: String? = nil, pill: String? = nil,
                 pillWidth: String? = nil, wave: String? = nil) {
        guard [offer, on, act, notice, card, lines, pill, pillWidth, wave].compactMap({ $0 }).count == 1 else { return nil }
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
        } else if let card {
            guard let value = LiveActivityCardStyle(rawValue: card) else { return nil }
            self = .card(value)
        } else if let lines {
            guard let value = Int(lines), LiveActivityCardMetrics.listLineChoices.contains(value) else { return nil }
            self = .lines(value)
        } else if let pill {
            guard let value = LiveActivityPillSides(name: pill) else { return nil }
            self = .pill(value)
        } else if let pillWidth {
            guard let value = Int(pillWidth), (1...LiveActivityPillMetrics.defaultTextWidth).contains(value) else { return nil }
            self = .pillWidth(value)
        } else if let wave {
            if wave.lowercased() == "auto" {
                self = .wave(nil)
            } else {
                guard let value = Int(wave), (0...LiveActivityState.Wave.fullLayers).contains(value) else { return nil }
                self = .wave(value)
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
        case .card(let value): return ("card", value.rawValue)
        case .lines(let value): return ("lines", String(value))
        case .pill(let value): return ("pill", value.name)
        case .pillWidth(let value): return ("pill-width", String(value))
        case .wave(let value): return ("wave", value.map(String.init) ?? "auto")
        }
    }
}
