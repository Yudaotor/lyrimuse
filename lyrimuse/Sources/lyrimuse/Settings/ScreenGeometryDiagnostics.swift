import AppKit
import LyrimuseCore

/// 取 `ScreenGeometryReport` 要的读数:各块屏的 AppKit 几何、灵动岛按同一套函数算出的刘海几何、灵动岛窗口、窗口列表。
/// 诊断包(`DiagnosticsExporter`)和 `debug/screen-geometry` 共用。只读:不建窗口(不碰灵动岛控制器的单例,一引用就建窗)、
/// 不改任何窗口。窗口列表只取归属、层级、范围,不要屏幕录制权限。见 05 章决策 210。
@MainActor
enum ScreenGeometryDiagnostics {
    static func report() async -> ScreenGeometryReport {
        let screens = NSScreen.screens.enumerated().map { index, screen in
            var described = describe(screen, index: index)
            described.systemCutout = systemCutout(of: screen)
            return described
        }
        let notchWindows = NSApp.windows.compactMap { $0 as? NotchLyricsWindow }
        let bands = ScreenGeometryReport.topBands(of: screens.compactMap(\.globalBounds))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let entries: [ScreenGeometryReport.WindowServerEntry]? = await Task.detached(priority: .userInitiated) {
            guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return nil }
            return ScreenGeometryReport.entries(fromWindowList: list)
        }.value
        let ownLayers = ScreenGeometryReport.ownLayers(entries ?? [], ownPID: ownPID)
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "unknown") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        return ScreenGeometryReport(
            generatedAt: Date(),
            hardwareModel: ScreenGeometryReport.sysctlString("hw.model") ?? "unknown",
            osVersion: osVersion(),
            appVersion: version,
            statusBarThickness: NSStatusBar.system.thickness,
            notchedScreenIdentity: ScreenIdentity.notched.flatMap(ScreenIdentity.id(of:)),
            ignoresNotchForDebug: NotchLyricsWindowController.ignoresNotchForDebug,
            simulatesIslandForDebug: NotchLyricsWindowController.simulatedIsland != nil,
            screens: screens,
            notchWindows: notchWindows.map { window in
                ScreenGeometryReport.OwnWindow(
                    windowNumber: window.windowNumber, frame: window.frame, level: window.level.rawValue,
                    windowServerLayer: ownLayers[window.windowNumber], isVisible: window.isVisible,
                    isOnActiveSpace: window.isOnActiveSpace, screenIdentity: window.screen.flatMap(ScreenIdentity.id(of:)))
            },
            windowListAvailable: entries != nil,
            foreignWindows: ScreenGeometryReport.foreignWindows(entries ?? [], ownPID: ownPID, bands: bands))
    }

    /// 心跳带的机型和内建屏刘海几何(`TelemetryNotch`)。内建屏没有刘海(或合盖只剩外接屏)时 notch 为 nil,不取窗口列表。
    /// 调试开关正假装成别的屏(`debug/notch-island`、`ignore-notch`)时也是 nil:那时算出的刘海宽高是假的。
    /// 窗口列表和进程路径在后台取。见 14 章决策 332。
    static func telemetryHardware() async -> (model: String?, notch: TelemetryNotch?) {
        let model = TelemetryNotch.hardwareModel(ScreenGeometryReport.sysctlString("hw.model"))
        guard NotchLyricsWindowController.simulatedIsland == nil, !NotchLyricsWindowController.ignoresNotchForDebug,
              let index = NSScreen.screens.firstIndex(where: { ScreenIdentity.isBuiltIn($0) && $0.safeAreaInsets.top > 0 }) else {
            return (model, nil)
        }
        let screen = describe(NSScreen.screens[index], index: index)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let notch = await Task.detached(priority: .utility) { () -> TelemetryNotch? in
            let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
            return TelemetryNotch.make(screen: screen, entries: ScreenGeometryReport.entries(fromWindowList: list), ownPID: ownPID,
                                       executablePath: TelemetryNotch.executablePath(of:))
        }.value
        return (model, notch)
    }

    /// 整份报告排成 JSON 文本(键排序、缩进);排不出来时是一行说明。
    static func jsonText() async -> String {
        let object = await report().jsonObject()
        guard let data = try? SafeSerialization.jsonDataThrowing(object, options: [.prettyPrinted, .sortedKeys]) else {
            return "(could not serialize the screen geometry report)"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(ScreenGeometryReport.sysctlString("kern.osversion") ?? "?"))"
    }

    static func describe(_ screen: NSScreen, index: Int) -> ScreenGeometryReport.Screen {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let mode = displayID.flatMap { CGDisplayCopyDisplayMode($0) }
        let insets = screen.safeAreaInsets
        let geometry = NotchLyricsWindowController.geometry(for: screen)
        return ScreenGeometryReport.Screen(
            index: index, name: screen.localizedName, identity: ScreenIdentity.id(of: screen), displayID: displayID,
            isBuiltIn: ScreenIdentity.isBuiltIn(screen), frame: screen.frame, visibleFrame: screen.visibleFrame,
            globalBounds: displayID.map { CGDisplayBounds($0) },
            pixelSize: mode.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) },
            backingScaleFactor: screen.backingScaleFactor,
            safeAreaInsets: .init(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right),
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea, auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            menuBarHeight: NotchLyricsWindowController.menuBarHeight(of: screen),
            touchCapabilities: touchCapabilities(of: screen),
            notchGeometry: .init(notchHeight: geometry.notchHeight, centerX: geometry.centerX, notchWidth: geometry.notchWidth),
            notchRange: MenuBarCenterLyrics.notchRange(of: screen))
    }

    /// 系统自己报的孔 / 刘海位置(`SystemScreenCutout`)。都是没公开的属性,先认有没有、返回类型对不对,再取值。
    private static func systemCutout(of screen: NSScreen) -> SystemScreenCutout {
        let bezel: SystemScreenCutout.Reading<CGPath> = switch privateValue("bezelPath", of: screen, returning: "@") {
        case .value(let boxed): (boxed.object as? NSBezierPath).map { .value($0.cgPath) } ?? .absent(SystemScreenCutout.wrongType)
        case .absent(let reason): .absent(reason)
        }
        return SystemScreenCutout(screenSize: screen.frame.size, bezelPath: bezel,
                                  centerHUDHardwareFrame: privateRect("_centerHUDHardwareFrame", of: screen),
                                  notchFrame: privateRect("_notchFrame", of: screen),
                                  restingMenuBarHeight: privateNumber("_restingMenuBarHeight", of: screen))
    }

    private struct Boxed: Equatable, @unchecked Sendable {
        let object: NSObject?
    }

    /// `encoding` 是返回类型的 ObjC 编码开头。类型对不上就不取:拿错类型去调,取回来的是乱的。
    private static func privateValue(_ name: String, of screen: NSScreen, returning encoding: String) -> SystemScreenCutout.Reading<Boxed> {
        let selector = NSSelectorFromString(name)
        guard screen.responds(to: selector), let method = class_getInstanceMethod(type(of: screen), selector) else {
            return .absent(SystemScreenCutout.missing)
        }
        let returned = method_copyReturnType(method)
        defer { free(returned) }
        guard method_getNumberOfArguments(method) == 2, String(cString: returned).hasPrefix(encoding) else {
            return .absent(SystemScreenCutout.wrongType)
        }
        return .value(Boxed(object: screen.value(forKey: name) as? NSObject))
    }

    private static func privateRect(_ name: String, of screen: NSScreen) -> SystemScreenCutout.Reading<CGRect> {
        switch privateValue(name, of: screen, returning: "{CGRect=") {
        case .value(let boxed): (boxed.object as? NSValue).map { .value($0.rectValue) } ?? .absent(SystemScreenCutout.wrongType)
        case .absent(let reason): .absent(reason)
        }
    }

    private static func privateNumber(_ name: String, of screen: NSScreen) -> SystemScreenCutout.Reading<CGFloat> {
        switch privateValue(name, of: screen, returning: "d") {
        case .value(let boxed): (boxed.object as? NSNumber).map { .value(CGFloat($0.doubleValue)) } ?? .absent(SystemScreenCutout.wrongType)
        case .absent(let reason): .absent(reason)
        }
    }

    /// `NSScreen.touchCapabilities`(macOS 27.0 起)。按名字取:CI 用的 SDK 里还没有这个符号,直接写编不过;
    /// 系统没有这个属性时 nil。
    private static func touchCapabilities(of screen: NSScreen) -> UInt? {
        guard screen.responds(to: NSSelectorFromString("touchCapabilities")) else { return nil }
        return (screen.value(forKey: "touchCapabilities") as? NSNumber)?.uintValue
    }
}
