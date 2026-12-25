import CoreGraphics
import Foundation

/// 心跳带的机型和内建屏刘海几何(`hw_model`、`notch`),用来看灵动岛在各机型刘海附近会不会跟系统窗口相撞。见 14 章决策 332。
///
/// 只放取整到点的尺寸、触屏能力和刘海附近高于普通层的窗口(层级、尺寸、离屏幕顶边多远)。窗口的归属进程只报 `processNames`
/// 名单里的苹果自带进程,名单外装在系统卷上的记 `appleOther`,别的不报名字;不读窗口标题(`WindowServerEntry` 没有标题字段)。
/// 从屏幕几何报告取数的 `make` 在 Diagnostics/TelemetryNotch+Screen.swift(`ScreenGeometryReport` 在上一层)。
public struct TelemetryNotch: Codable, Equatable, Sendable {
    /// 刘海附近一扇高于普通层的别的进程窗口。
    public struct Window: Codable, Equatable, Sendable {
        public var layer: Int
        public var width: Int
        public var height: Int
        /// 上沿离这块屏顶边多少点。
        public var top: Int
        public var onScreen: Bool
        /// `processNames` 里的名字或 `appleOther`;名单外的第三方进程不带这个键。
        public var process: String?

        public init(layer: Int, width: Int, height: Int, top: Int, onScreen: Bool, process: String?) {
            self.layer = layer; self.width = width; self.height = height; self.top = top
            self.onScreen = onScreen; self.process = process
        }

        enum CodingKeys: String, CodingKey {
            case layer, width = "w", height = "h", top = "y", onScreen = "on", process
        }
    }

    /// `safeAreaInsets.top`。
    public var safeTop: Int
    /// 刘海左右两块辅助区(`auxiliaryTopLeftArea` / `auxiliaryTopRightArea`)的宽。
    public var auxLeft: Int
    public var auxRight: Int
    /// `NSScreen.touchCapabilities` 的原始值;系统没有这个属性(macOS 27 以前)时不带。
    public var touch: Int?
    /// 灵动岛按这块屏算出的刘海宽高(`NotchLyricsWindowController.geometry(for:)`)。
    public var width: Int
    public var height: Int
    public var windows: [Window]

    public init(safeTop: Int, auxLeft: Int, auxRight: Int, touch: Int?, width: Int, height: Int, windows: [Window]) {
        self.safeTop = safeTop; self.auxLeft = auxLeft; self.auxRight = auxRight; self.touch = touch
        self.width = width; self.height = height; self.windows = windows
    }

    enum CodingKeys: String, CodingKey {
        case safeTop = "safe_top", auxLeft = "aux_left", auxRight = "aux_right", touch, width, height, windows
    }

    /// 窗口最多报这么多扇。Worker 的 `MAX_NOTCH_WINDOWS` 跟它一致。
    public static let maxWindows = 8
    /// 刘海左右各往外多看这么多点。
    public static let sideMargin: CGFloat = 64
    /// 名单外、但可执行文件在系统卷上的进程记成这个。
    public static let appleOther = "apple-other"
    /// 报名字的苹果自带进程(可执行文件名)。Worker 的 `NOTCH_PROCESSES` 跟它逐字一致。
    public static let processNames: [String] = [
        "WindowServer", "loginwindow", "Dock", "SystemUIServer", "ControlCenter", "ControlStrip", "NotificationCenter",
        "Spotlight", "WindowManager", "MenuBarAgent", "TextInputMenuAgent", "TextInputSwitcher", "NowPlayingTouchUI",
        "Finder", "Siri", "Siri AI", "screencaptureui", "CoreServicesUIAgent", "UserNotificationCenter",
        "universalAccessAuthWarn", "AirPlayUIAgent", "WallpaperAgent",
    ]
    /// 系统灵动岛画在这个进程一扇盖满整屏的窗里,整屏的窗只报它的。
    public static let systemIslandProcess = "MenuBarAgent"
    /// 机型标识的格式(`Mac17,3`、`MacBookPro18,3`);Worker 的 `HW_MODEL_RE` 跟它一致。
    public static let hardwareModelPattern = "^[A-Za-z][A-Za-z0-9,._-]{0,31}$"

    /// 合格的机型标识原样返回,别的 nil。
    public static func hardwareModel(_ raw: String?) -> String? {
        guard let raw, raw.range(of: hardwareModelPattern, options: .regularExpression) != nil else { return nil }
        return raw
    }

    /// 进程的可执行文件路径换成要报的名字:名单里的报文件名,系统卷(`/System/`,不含数据卷)和 `/usr/bin`、`/usr/sbin`、
    /// `/usr/libexec` 下的记 `appleOther`,别的 nil。
    public static func processTag(executablePath: String?) -> String? {
        guard let path = executablePath, !path.isEmpty else { return nil }
        let name = (path as NSString).lastPathComponent
        if processNames.contains(name) { return name }
        let systemPrefixes = ["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/"]
        if systemPrefixes.contains(where: path.hasPrefix), !path.hasPrefix("/System/Volumes/Data/") { return appleOther }
        return nil
    }

    /// 取整到点;非有限值记 0。
    public static func points(_ value: CGFloat) -> Int {
        guard value.isFinite else { return 0 }
        return Int(max(min(value.rounded(), 1_000_000), -1_000_000))
    }
}
