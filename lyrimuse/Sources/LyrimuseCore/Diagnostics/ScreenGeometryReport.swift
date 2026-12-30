import CoreGraphics
import Darwin
import Foundation

/// 屏幕几何诊断(`screen-geometry.json`):各块屏的 AppKit 读数、灵动岛按这些读数算出的刘海几何、灵动岛窗口的位置和层级、
/// 屏幕顶边附近别的进程的窗口。诊断包里带一份,`debug/screen-geometry` 写一份到调试输出目录。见 05 章决策 210。
///
/// 只放几何和系统信息:不放歌名、歌词、窗口标题。别的进程的窗口只记归属 App 名、层级、范围和在不在屏上,
/// 不读窗口标题(读它要屏幕录制权限,也可能带用户内容)。值类型和挑窗口的规则都在这里,App 只负责取数。
public struct ScreenGeometryReport: Equatable, Sendable {
    public static let fileName = "screen-geometry.json"
    public static let formatVersion = 1
    /// 屏幕顶边往下这么多点以内的别的进程窗口才记。
    public static let topBandHeight: CGFloat = 60
    /// 别的进程窗口最多记这么多扇,按层级从高到低。
    public static let maxForeignWindows = 80

    public struct Insets: Equatable, Sendable {
        public var top, left, bottom, right: CGFloat
        public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
    }

    /// 灵动岛按这块屏算出的几何(`NotchLyricsWindowController.geometry(for:)` 的三项)。
    public struct NotchGeometry: Equatable, Sendable {
        public var notchHeight, centerX, notchWidth: CGFloat
        public init(notchHeight: CGFloat, centerX: CGFloat, notchWidth: CGFloat) {
            self.notchHeight = notchHeight; self.centerX = centerX; self.notchWidth = notchWidth
        }
    }

    public struct Screen: Equatable, Sendable {
        /// `NSScreen.screens` 里的序号,0 是带菜单栏的主屏。
        public var index: Int
        public var name: String
        /// `ScreenIdentity.id(of:)`,灵动岛「显示在」记的就是它。
        public var identity: String?
        public var displayID: UInt32?
        public var isBuiltIn: Bool
        /// AppKit 坐标(左下原点)。
        public var frame: CGRect
        public var visibleFrame: CGRect
        /// `CGDisplayBounds`:左上原点,跟窗口列表的 `bounds` 同一套坐标。
        public var globalBounds: CGRect?
        /// 当前显示模式的像素宽高。
        public var pixelSize: CGSize?
        public var backingScaleFactor: CGFloat
        public var safeAreaInsets: Insets
        public var auxiliaryTopLeftArea: CGRect?
        public var auxiliaryTopRightArea: CGRect?
        /// 顶边差(`frame.maxY - visibleFrame.maxY`)换算的菜单栏高度,无刘海屏的灵动岛顶行用它。
        public var menuBarHeight: CGFloat
        /// `NSScreen.touchCapabilities` 的原始值;nil = 系统没有这个属性(macOS 27 以前)。
        public var touchCapabilities: UInt?
        public var notchGeometry: NotchGeometry
        /// `MenuBarCenterLyrics.notchRange(of:)`,菜单栏正中歌词跨过的那一段。
        public var notchRange: ClosedRange<CGFloat>?
        /// 系统自己报的孔 / 刘海位置;只有诊断包填它,心跳那条路是 nil。
        public var systemCutout: SystemScreenCutout?

        public init(index: Int, name: String, identity: String?, displayID: UInt32?, isBuiltIn: Bool, frame: CGRect,
                    visibleFrame: CGRect, globalBounds: CGRect?, pixelSize: CGSize?, backingScaleFactor: CGFloat,
                    safeAreaInsets: Insets, auxiliaryTopLeftArea: CGRect?, auxiliaryTopRightArea: CGRect?,
                    menuBarHeight: CGFloat, touchCapabilities: UInt?, notchGeometry: NotchGeometry,
                    notchRange: ClosedRange<CGFloat>?) {
            self.index = index; self.name = name; self.identity = identity; self.displayID = displayID
            self.isBuiltIn = isBuiltIn; self.frame = frame; self.visibleFrame = visibleFrame
            self.globalBounds = globalBounds; self.pixelSize = pixelSize; self.backingScaleFactor = backingScaleFactor
            self.safeAreaInsets = safeAreaInsets; self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
            self.auxiliaryTopRightArea = auxiliaryTopRightArea; self.menuBarHeight = menuBarHeight
            self.touchCapabilities = touchCapabilities; self.notchGeometry = notchGeometry; self.notchRange = notchRange
        }
    }

    /// Lyrimuse 自己的灵动岛窗口(主实例、各屏副本、锁屏那份)。
    public struct OwnWindow: Equatable, Sendable {
        public var windowNumber: Int
        /// AppKit 坐标(左下原点)。
        public var frame: CGRect
        /// `NSWindow.level.rawValue`。
        public var level: Int
        /// 窗口服务器报的层级(`kCGWindowLayer`);窗口列表里没有这扇时 nil。
        public var windowServerLayer: Int?
        public var isVisible: Bool
        public var isOnActiveSpace: Bool
        public var screenIdentity: String?

        public init(windowNumber: Int, frame: CGRect, level: Int, windowServerLayer: Int?, isVisible: Bool,
                    isOnActiveSpace: Bool, screenIdentity: String?) {
            self.windowNumber = windowNumber; self.frame = frame; self.level = level
            self.windowServerLayer = windowServerLayer; self.isVisible = isVisible
            self.isOnActiveSpace = isOnActiveSpace; self.screenIdentity = screenIdentity
        }
    }

    /// 窗口列表里的一扇窗,只留这几项。没有标题字段:挑窗口、写 JSON 都碰不到标题。
    public struct WindowServerEntry: Equatable, Sendable {
        public var ownerPID: Int32
        public var ownerName: String
        public var windowNumber: Int
        public var layer: Int
        /// 左上原点的全局坐标。
        public var bounds: CGRect
        public var isOnScreen: Bool

        public init(ownerPID: Int32, ownerName: String, windowNumber: Int, layer: Int, bounds: CGRect, isOnScreen: Bool) {
            self.ownerPID = ownerPID; self.ownerName = ownerName; self.windowNumber = windowNumber
            self.layer = layer; self.bounds = bounds; self.isOnScreen = isOnScreen
        }
    }

    public var generatedAt: Date
    /// `hw.model`(如 `Mac17,3`)。
    public var hardwareModel: String
    /// 系统版本号和构建号(如 `27.0.0 (26A5416b)`)。
    public var osVersion: String
    public var appVersion: String
    /// `NSStatusBar.system.thickness`。
    public var statusBarThickness: CGFloat
    /// `ScreenIdentity.notched` 那块屏的身份串:灵动岛「自动」默认上的那块。
    public var notchedScreenIdentity: String?
    /// 调试开关 `ignore-notch` 开着时,灵动岛和菜单栏正中都当作没有刘海。
    public var ignoresNotchForDebug: Bool
    /// `debug/notch-island` 正假装这台机器是摄像头孔屏:`notchGeometry`、灵动岛窗口的位置都是假的。
    public var simulatesIslandForDebug: Bool
    public var screens: [Screen]
    public var notchWindows: [OwnWindow]
    /// 窗口列表取到了没有;取不到时 `foreignWindows` 为空。
    public var windowListAvailable: Bool
    public var foreignWindows: [WindowServerEntry]

    public init(generatedAt: Date, hardwareModel: String, osVersion: String, appVersion: String, statusBarThickness: CGFloat,
                notchedScreenIdentity: String?, ignoresNotchForDebug: Bool, simulatesIslandForDebug: Bool, screens: [Screen], notchWindows: [OwnWindow],
                windowListAvailable: Bool, foreignWindows: [WindowServerEntry]) {
        self.generatedAt = generatedAt; self.hardwareModel = hardwareModel; self.osVersion = osVersion
        self.appVersion = appVersion; self.statusBarThickness = statusBarThickness
        self.notchedScreenIdentity = notchedScreenIdentity; self.ignoresNotchForDebug = ignoresNotchForDebug
        self.simulatesIslandForDebug = simulatesIslandForDebug
        self.screens = screens; self.notchWindows = notchWindows; self.windowListAvailable = windowListAvailable
        self.foreignWindows = foreignWindows
    }

    // MARK: 取数用的纯函数

    /// `sysctlbyname` 的字符串值(`hw.model` 这类);取不到 nil。
    public static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    /// 把 `CGWindowListCopyWindowInfo` 的一项项字典换成 `WindowServerEntry`。只读归属进程、编号、层级、范围、在不在屏上,
    /// 缺范围或层级的那项跳过。
    public static func entries(fromWindowList list: [[String: Any]]) -> [WindowServerEntry] {
        list.compactMap { info in
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            return WindowServerEntry(
                ownerPID: (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0,
                ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                windowNumber: (info[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0,
                layer: layer, bounds: bounds,
                isOnScreen: (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false)
        }
    }

    /// 各块屏顶边往下 `height` 点的那一条(全局坐标,左上原点)。
    public static func topBands(of globalBounds: [CGRect], height: CGFloat = topBandHeight) -> [CGRect] {
        globalBounds.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: min(height, $0.height)) }
    }

    /// 要记的别的进程窗口:层级高于普通层(layer 0)、面积不为零、跟某块屏的顶边那一条相交。普通层和负层级(墙纸、桌面图标,铺满整屏)不记:各 App 的普通窗口和
    /// 每个 App 自己那条菜单栏窗口都在这一层,跟灵动岛无关,记了只会把用户开着哪些 App 写进诊断包。按层级从高到低、同层按上沿排,
    /// 最多 `maxForeignWindows` 扇。
    public static func foreignWindows(_ entries: [WindowServerEntry], ownPID: Int32, bands: [CGRect]) -> [WindowServerEntry] {
        let picked = entries.filter { entry in
            guard entry.ownerPID != ownPID, entry.layer > 0, entry.bounds.width > 0, entry.bounds.height > 0 else { return false }
            return bands.contains { entry.bounds.intersects($0) }
        }
        let sorted = picked.sorted {
            if $0.layer != $1.layer { return $0.layer > $1.layer }
            if $0.bounds.minY != $1.bounds.minY { return $0.bounds.minY < $1.bounds.minY }
            return $0.bounds.minX < $1.bounds.minX
        }
        return Array(sorted.prefix(maxForeignWindows))
    }

    /// 自己那几扇窗在窗口服务器里的层级,按窗口编号查。
    public static func ownLayers(_ entries: [WindowServerEntry], ownPID: Int32) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for entry in entries where entry.ownerPID == ownPID { out[entry.windowNumber] = entry.layer }
        return out
    }

    // MARK: JSON

    public func jsonObject() -> [String: Any] {
        [
            "formatVersion": Self.formatVersion,
            "generatedAt": ISO8601DateFormatter().string(from: generatedAt),
            "hardwareModel": hardwareModel,
            "osVersion": osVersion,
            "appVersion": appVersion,
            "statusBarThickness": Double(statusBarThickness),
            "notchedScreenIdentity": Self.orNull(notchedScreenIdentity),
            "ignoresNotchForDebug": ignoresNotchForDebug,
            "simulatesIslandForDebug": simulatesIslandForDebug,
            "screens": screens.map(Self.json),
            "notchWindows": notchWindows.map(Self.json),
            "windowListAvailable": windowListAvailable,
            "topBandHeight": Double(Self.topBandHeight),
            "foreignWindows": foreignWindows.map(Self.json),
        ]
    }

    static func orNull<T>(_ value: T?) -> Any {
        guard let value else { return NSNull() }
        return value
    }

    static func json(_ rect: CGRect?) -> Any {
        guard let rect else { return NSNull() }
        return ["x": Double(rect.minX), "y": Double(rect.minY), "width": Double(rect.width), "height": Double(rect.height)]
    }

    static func json(_ screen: Screen) -> [String: Any] {
        [
            "index": screen.index,
            "name": screen.name,
            "identity": orNull(screen.identity),
            "displayID": orNull(screen.displayID.map { Int($0) }),
            "isBuiltIn": screen.isBuiltIn,
            "frame": json(screen.frame),
            "visibleFrame": json(screen.visibleFrame),
            "globalBounds": json(screen.globalBounds),
            "pixelSize": orNull(screen.pixelSize.map { ["width": Double($0.width), "height": Double($0.height)] }),
            "backingScaleFactor": Double(screen.backingScaleFactor),
            "safeAreaInsets": ["top": Double(screen.safeAreaInsets.top), "left": Double(screen.safeAreaInsets.left),
                               "bottom": Double(screen.safeAreaInsets.bottom), "right": Double(screen.safeAreaInsets.right)],
            "auxiliaryTopLeftArea": json(screen.auxiliaryTopLeftArea),
            "auxiliaryTopRightArea": json(screen.auxiliaryTopRightArea),
            "menuBarHeight": Double(screen.menuBarHeight),
            "touchCapabilities": orNull(screen.touchCapabilities.map { ["raw": Int($0), "multiTouch": $0 & 1 != 0] as [String: Any] }),
            "notchGeometry": ["notchHeight": Double(screen.notchGeometry.notchHeight),
                              "centerX": Double(screen.notchGeometry.centerX),
                              "notchWidth": Double(screen.notchGeometry.notchWidth)],
            "notchRange": orNull(screen.notchRange.map { ["lower": Double($0.lowerBound), "upper": Double($0.upperBound)] }),
            "systemCutout": orNull(screen.systemCutout?.json()),
        ]
    }

    static func json(_ window: OwnWindow) -> [String: Any] {
        [
            "windowNumber": window.windowNumber,
            "frame": json(window.frame),
            "level": window.level,
            "windowServerLayer": orNull(window.windowServerLayer),
            "isVisible": window.isVisible,
            "isOnActiveSpace": window.isOnActiveSpace,
            "screenIdentity": orNull(window.screenIdentity),
        ]
    }

    static func json(_ entry: WindowServerEntry) -> [String: Any] {
        ["owner": entry.ownerName, "layer": entry.layer, "bounds": json(entry.bounds), "onScreen": entry.isOnScreen]
    }
}
