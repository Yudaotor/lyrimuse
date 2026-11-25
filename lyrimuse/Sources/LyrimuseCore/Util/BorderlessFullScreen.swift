import CoreGraphics
import Foundation

/// 前台 App 自己铺满整块屏的「无边框全屏」窗口(游戏常用:不进原生全屏 Space,把窗口层级抬到菜单栏之上),纯逻辑部分。
///
/// 输入是 `CGWindowListCopyWindowInfo` 的快照、前台 App、各块屏(全程 CG 坐标:原点在主屏左上角、y 往下,屏幕矩形用
/// `CGDisplayBounds`,别混进 `NSScreen.frame`);输出每块屏上盖着它的那扇窗口的层级。悬浮歌词、置顶的迷你窗据此抬到
/// 它上面一层,三处「全屏时隐藏」把这块屏当全屏。取快照、刷新时机在 App 侧 `FullScreenSpaceMonitor`。见 04 章决策 118。
public enum BorderlessFullScreen {
    public struct Window: Equatable, Sendable {
        public var pid: Int32
        public var layer: Int
        public var bounds: CGRect
        public var alpha: Double

        public init(pid: Int32, layer: Int, bounds: CGRect, alpha: Double = 1) {
            self.pid = pid
            self.layer = layer
            self.bounds = bounds
            self.alpha = alpha
        }
    }

    public struct Display: Equatable, Sendable {
        /// 屏幕身份串(`CGDisplayCreateUUIDFromDisplayID`),结果里统一转成大写,跟 `FullScreenSpaces` 同一套键。
        public var id: String
        /// `CGDisplayBounds`。
        public var bounds: CGRect
        /// 刘海高度(`NSScreen.safeAreaInsets.top`),没有刘海是 0。
        public var topInset: CGFloat

        public init(id: String, bounds: CGRect, topInset: CGFloat = 0) {
            self.id = id
            self.bounds = bounds
            self.topInset = topInset
        }
    }

    public struct Frontmost: Equatable, Sendable {
        public var pid: Int32
        /// 激活策略是 `.regular`(显示在 Dock 里)。截图工具、菜单栏小工具这类 accessory App 选区时也会铺一层满屏窗口,
        /// 不能当成全屏。
        public var isRegularApp: Bool

        public init(pid: Int32, isRegularApp: Bool) {
            self.pid = pid
            self.isRegularApp = isRegularApp
        }
    }

    /// 悬浮歌词、置顶迷你窗平时的层级(`NSWindow.Level.floating`)。只认比它高的窗口。
    public static let floatingLevel = 3
    /// 抬层上限:灵动岛在 `.screenSaver`(1000),再高就盖住灵动岛。层级在这里及以上的窗口(屏幕保护程序、独占显示器的
    /// shielding 窗口)不处理:抬了也压不过,也不当全屏。
    public static let maximumRaisedLevel = 999
    /// 四条边的容差(pt)。差一整点就不算铺满:刘海下沿和菜单栏下沿只差 1pt,放宽到 1 会把停在菜单栏下面的窗口也算进来。
    public static let edgeTolerance: CGFloat = 0.5

    /// 每块被前台 App 无边框全屏盖住的屏 → 盖着它的窗口里最高的层级(键是大写的屏幕身份串)。前台不是普通 App、没有这样的窗口时为空。
    public static func coveringLayers(windows: [Window], frontmost: Frontmost?, displays: [Display]) -> [String: Int] {
        guard let frontmost, frontmost.isRegularApp else { return [:] }
        var result: [String: Int] = [:]
        for window in windows where window.pid == frontmost.pid && window.alpha > 0
            && window.layer > floatingLevel && window.layer < maximumRaisedLevel {
            for display in displays where covers(window.bounds, display: display) {
                let key = display.id.uppercased()
                result[key] = max(result[key] ?? window.layer, window.layer)
            }
        }
        return result
    }

    /// 窗口是否铺满这块屏:左右、底边都到屏幕边上,顶边到屏幕顶边(含菜单栏那一条);刘海屏上从刘海下沿开始也算。
    public static func covers(_ bounds: CGRect, display: Display) -> Bool {
        let screen = display.bounds
        guard bounds.width > 0, bounds.height > 0, screen.width > 0, screen.height > 0 else { return false }
        return bounds.minX <= screen.minX + edgeTolerance
            && bounds.maxX >= screen.maxX - edgeTolerance
            && bounds.maxY >= screen.maxY - edgeTolerance
            && bounds.minY <= screen.minY + max(0, display.topInset) + edgeTolerance
    }

    /// 窗口该在的层级。`base` 是它平时的层级(悬浮歌词 3、置顶迷你窗 3、不置顶迷你窗 0);`coveringLayer` 是它所在那块屏上
    /// 前台无边框全屏窗口的层级,nil = 没有。开着「全屏时隐藏」(`hideInFullScreen`)时窗口会被藏起来,不抬;
    /// 平时就不浮在别的窗口上面的(`base` 低于 `floatingLevel`)也不抬。
    public static func raisedLevel(base: Int, coveringLayer: Int?, hideInFullScreen: Bool) -> Int {
        guard !hideInFullScreen, base >= floatingLevel, let layer = coveringLayer,
              layer >= base, layer < maximumRaisedLevel else { return base }
        return layer + 1
    }

    /// 把 `CGWindowListCopyWindowInfo` 的每一项转成 `Window`;缺主人、缺边框的项跳过,没写透明度的按不透明算。
    public static func windows(fromWindowList list: [[String: Any]]) -> [Window] {
        list.compactMap { info in
            guard let pid = (info["kCGWindowOwnerPID"] as? NSNumber)?.int32Value,
                  let bounds = rect(info["kCGWindowBounds"]) else { return nil }
            let layer = (info["kCGWindowLayer"] as? NSNumber)?.intValue ?? 0
            let alpha = (info["kCGWindowAlpha"] as? NSNumber)?.doubleValue ?? 1
            return Window(pid: pid, layer: layer, bounds: bounds, alpha: alpha)
        }
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let dict = value as? [String: Any],
              let x = (dict["X"] as? NSNumber)?.doubleValue, let y = (dict["Y"] as? NSNumber)?.doubleValue,
              let width = (dict["Width"] as? NSNumber)?.doubleValue, let height = (dict["Height"] as? NSNumber)?.doubleValue
        else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
