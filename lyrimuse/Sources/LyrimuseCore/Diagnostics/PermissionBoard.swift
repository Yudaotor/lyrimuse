import Foundation

/// 播放器页「权限与服务」把所选播放器要的几项权限分到哪一处:要用户处理的单独一张卡,已授权的、
/// 没在运行判断不了的各收成一行。
///
/// 纯判定,读权限的那层在 App 侧(`PlayerAutomationPermissions` / `FullDiskAccessPermission` / `AccessibilityPermission`)。
public enum PermissionBoard {
    public enum Item: Hashable, Sendable {
        case automation(PlaybackPlayer)
        case fullDiskAccess
        case accessibility

        public var isAutomation: Bool {
            if case .automation = self { return true }
            return false
        }
    }

    public enum Group: Equatable, Sendable {
        /// 被拒、在运行却没授权,或系统对话框正等着用户点。
        case attention
        case granted
        /// 播放器没在运行、也没有记下的结论:系统给不出真实状态,不能算「要处理」。
        case idle
        /// 引擎还没探到(完全磁盘访问):直接摆着,不收起也不算「要处理」。
        case unconfirmed
    }

    /// `grant` 是界面上显示的结论(含没在运行时记下的那份),nil = 这次启动还没查过。
    /// 没查过的按「判断不了」算:查询是异步的,先归进「要处理」会让那张卡在进页时闪一下。
    public static func automationGroup(grant: AutomationAlert.Grant?, notRunning: Bool, awaitingUser: Bool) -> Group {
        if awaitingUser { return .attention }
        switch grant {
        case .authorized: return .granted
        case .denied: return .attention
        case .undetermined: return notRunning ? .idle : .attention
        case nil: return .idle
        }
    }

    /// `restarting`:用户点过「重启后台服务」、还没等到新结论,引导要留在原处。
    public static func fullDiskAccessGroup(grant: LocalCacheAccess.Grant, restarting: Bool) -> Group {
        if restarting { return .attention }
        switch grant {
        case .granted: return .granted
        case .denied: return .attention
        case .unknown: return .unconfirmed
        }
    }

    /// 几家共用一项权限的那一行,副标题写什么:后果只有一段就写它;各家用途不同、拼起来有好几段时只写状态,全文在「?」里。
    public static func subtitle(status: String, reasons: [String]) -> String {
        reasons.count == 1 ? reasons[0] : status
    }

    /// 那一行下面的步骤里,要不要用「上面这些播放器」代替再列一遍名字。副标题里有名字才行:只有一段后果时后果里点了名,授权了但
    /// 放行得不够时状态里列着;一个都没放行、后果又不止一段时副标题只有「未获授权」,名字要留在步骤里。只缺一家时直接写它的名字。
    /// 见 14 章决策 396。
    public static func stepsPointAtListAbove(missing: Int, trusted: Bool, reasons: Int) -> Bool {
        missing > 1 && (trusted || reasons == 1)
    }

    public struct Layout: Equatable, Sendable {
        public private(set) var attention: [Item] = []
        public private(set) var granted: [Item] = []
        public private(set) var idle: [Item] = []
        public private(set) var unconfirmed: [Item] = []

        /// 各组里保持传入的先后。
        public init(_ items: [(item: Item, group: Group)]) {
            for (item, group) in items {
                switch group {
                case .attention: attention.append(item)
                case .granted: granted.append(item)
                case .idle: idle.append(item)
                case .unconfirmed: unconfirmed.append(item)
                }
            }
        }

        /// 只有一项时直接摆那一行:收成「已授权 1 项」占的地方一样大,还多点一下。
        public static func collapses(_ items: [Item]) -> Bool { items.count > 1 }

        /// 设置搜索里「自动化权限」的锚点挂在哪一家上:按界面从上到下的第一家。
        public var automationAnchor: Item? {
            (attention + granted + unconfirmed + idle).first(where: \.isAutomation)
        }

        /// 搜索点名了这几项权限时,收起的哪几组要展开。
        public func groupsToReveal(where matches: (Item) -> Bool) -> (granted: Bool, idle: Bool) {
            (Self.collapses(granted) && granted.contains(where: matches),
             Self.collapses(idle) && idle.contains(where: matches))
        }
    }
}
