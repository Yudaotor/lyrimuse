import CoreGraphics
import Foundation
import LyrimuseCore

private typealias Cutout = SystemScreenCutout

// 屏幕几何诊断 `screen-geometry.json`(Core `ScreenGeometryReport`,05 章决策 210):字段齐全、挑哪些别的进程窗口、
// 不带窗口标题和用户内容;App 侧取数只读、两个出口都接上。由 runOpsDiagnosticsTests 调用。
private typealias R = ScreenGeometryReport

func screenGeometryReportChecks() {
    print("\n== 屏幕几何诊断 ==")
    let ownPID: Int32 = 4242
    let secretTitle = "私密聊天窗口标题"
    func info(pid: Int32, owner: String, number: Int, layer: Int, _ rect: CGRect, onScreen: Bool = true) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowOwnerName as String: owner,
         kCGWindowNumber as String: NSNumber(value: number), kCGWindowLayer as String: NSNumber(value: layer),
         kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary,
         kCGWindowIsOnscreen as String: NSNumber(value: onScreen), kCGWindowName as String: secretTitle,
         kCGWindowAlpha as String: NSNumber(value: 1.0)]
    }
    let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let external = CGRect(x: 1512, y: -300, width: 2560, height: 1440)
    let list: [[String: Any]] = [
        info(pid: 100, owner: "SystemUIServer", number: 1, layer: 25, CGRect(x: 700, y: 4, width: 112, height: 30)),
        info(pid: 101, owner: "Safari", number: 2, layer: 0, CGRect(x: 0, y: 33, width: 1512, height: 900)),
        info(pid: 102, owner: "Widgetish", number: 3, layer: 0, CGRect(x: 10, y: 34, width: 200, height: 20)),
        info(pid: 108, owner: "Wallpaper", number: 10, layer: -2147483624, CGRect(x: 0, y: 0, width: 1512, height: 982)),
        info(pid: 106, owner: "MenuBarAgent", number: 8, layer: 24, CGRect(x: 0, y: 0, width: 1512, height: 33), onScreen: false),
        info(pid: 107, owner: "WindowManager", number: 9, layer: 17, CGRect(x: 0, y: 0, width: 0, height: 0)),
        info(pid: 103, owner: "Dock", number: 4, layer: 20, CGRect(x: 0, y: 900, width: 1512, height: 82)),
        info(pid: ownPID, owner: "Lyrimuse", number: 77, layer: 1000, CGRect(x: 600, y: 0, width: 312, height: 120)),
        info(pid: 104, owner: "Control Center", number: 5, layer: 1500, CGRect(x: 1600, y: -300, width: 400, height: 500)),
        info(pid: 105, owner: "Window Server", number: 6, layer: 2147483630, CGRect(x: 0, y: 0, width: 1512, height: 982)),
        [kCGWindowOwnerName as String: "NoBounds", kCGWindowLayer as String: NSNumber(value: 3)],
    ]
    let entries = R.entries(fromWindowList: list)
    let bands = R.topBands(of: [builtIn, external])

    do {
        expectEqual(entries.count, list.count - 1, "窗口列表: 缺范围的那项跳过")
        expectEqual(bands, [CGRect(x: 0, y: 0, width: 1512, height: 60), CGRect(x: 1512, y: -300, width: 2560, height: 60)],
                    "窗口列表: 每块屏顶边往下 60pt 一条,全局坐标")
        let picked = R.foreignWindows(entries, ownPID: ownPID, bands: bands)
        expectEqual(picked.map(\.ownerName), ["Window Server", "Control Center", "SystemUIServer", "MenuBarAgent"],
                    "窗口列表: 记顶边那一条里的别的进程窗口,层级高的在前;不记自己、普通层、负层级(墙纸)、面积为零的、离顶边远的")
        expectEqual(picked.last?.isOnScreen, false, "窗口列表: 不在屏上的也记,带 onScreen")
        expectEqual(R.ownLayers(entries, ownPID: ownPID), [77: 1000], "窗口列表: 自己那几扇按窗口编号查出层级")
        let many = (0 ..< 200).map {
            R.WindowServerEntry(ownerPID: 1, ownerName: "x", windowNumber: $0, layer: 30, bounds: CGRect(x: 0, y: 0, width: 5, height: 5),
                                isOnScreen: true)
        }
        expectEqual(R.foreignWindows(many, ownPID: ownPID, bands: bands).count, R.maxForeignWindows, "窗口列表: 有上限")
    }

    do {
        let notched = R.Screen(
            index: 0, name: "Built-in Retina Display", identity: "UUID-A", displayID: 1, isBuiltIn: true,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
            globalBounds: builtIn, pixelSize: CGSize(width: 3024, height: 1964), backingScaleFactor: 2,
            safeAreaInsets: .init(top: 32, left: 0, bottom: 0, right: 0),
            auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 666, height: 32),
            auxiliaryTopRightArea: CGRect(x: 846, y: 950, width: 666, height: 32),
            menuBarHeight: 33, touchCapabilities: 1,
            notchGeometry: .init(notchHeight: 32, centerX: 756, notchWidth: 180), notchRange: 666 ... 846)
        let plain = R.Screen(
            index: 1, name: "LS27", identity: nil, displayID: nil, isBuiltIn: false, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415), globalBounds: nil, pixelSize: nil, backingScaleFactor: 1,
            safeAreaInsets: .init(top: 0, left: 0, bottom: 0, right: 0), auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
            menuBarHeight: 25, touchCapabilities: nil, notchGeometry: .init(notchHeight: 25, centerX: 2792, notchWidth: 0), notchRange: nil)
        let report = R(
            generatedAt: Date(timeIntervalSince1970: 1_765_000_000), hardwareModel: "Mac17,3", osVersion: "Version 27.0 (Build 26A1)",
            appVersion: "1.9.0 (1)", statusBarThickness: 24, notchedScreenIdentity: "UUID-A", ignoresNotchForDebug: false,
            simulatesIslandForDebug: true,
            screens: [notched, plain],
            notchWindows: [.init(windowNumber: 77, frame: CGRect(x: 600, y: 862, width: 312, height: 120), level: 1000,
                                 windowServerLayer: 1000, isVisible: true, isOnActiveSpace: true, screenIdentity: "UUID-A")],
            windowListAvailable: true, foreignWindows: R.foreignWindows(entries, ownPID: ownPID, bands: bands))
        let object = report.jsonObject()
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        expectEqual(data.isEmpty, false, "JSON: 能序列化(没有 CGFloat、Optional 这类 JSONSerialization 不认的值)")
        expectEqual(Set(object.keys), ["formatVersion", "generatedAt", "hardwareModel", "osVersion", "appVersion", "statusBarThickness",
                                       "notchedScreenIdentity", "ignoresNotchForDebug", "simulatesIslandForDebug", "screens", "notchWindows",
                                       "windowListAvailable", "topBandHeight", "foreignWindows"], "JSON: 顶层字段齐全")
        expectEqual([object["ignoresNotchForDebug"] as? Bool, object["simulatesIslandForDebug"] as? Bool], [false, true],
                    "JSON: 假装岛屏时带标记,跟「当作没有刘海」分开记")
        let screens = object["screens"] as? [[String: Any]] ?? []
        expectEqual(screens.map { Set($0.keys) }, Array(repeating: Set([
            "index", "name", "identity", "displayID", "isBuiltIn", "frame", "visibleFrame", "globalBounds", "pixelSize",
            "backingScaleFactor", "safeAreaInsets", "auxiliaryTopLeftArea", "auxiliaryTopRightArea", "menuBarHeight",
            "touchCapabilities", "notchGeometry", "notchRange", "systemCutout"]), count: 2), "JSON: 每块屏的字段齐全,缺的写 null 不省略")
        expectEqual(screens.first?["touchCapabilities"] as? NSDictionary, ["raw": 1, "multiTouch": true] as NSDictionary,
                    "JSON: 触屏能力带原始值和多点触控")
        expectEqual([screens.last?["touchCapabilities"] is NSNull, screens.last?["notchRange"] is NSNull,
                     screens.last?["auxiliaryTopLeftArea"] is NSNull], [true, true, true], "JSON: 旧系统、无刘海屏的那几项写 null")
        expectEqual(screens.first?["notchGeometry"] as? NSDictionary,
                    ["notchHeight": 32.0, "centerX": 756.0, "notchWidth": 180.0] as NSDictionary, "JSON: 灵动岛几何三项")
        expectEqual(Set((object["notchWindows"] as? [[String: Any]])?.first.map { Array($0.keys) } ?? []),
                    ["windowNumber", "frame", "level", "windowServerLayer", "isVisible", "isOnActiveSpace", "screenIdentity"],
                    "JSON: 灵动岛窗口带位置、AppKit 层级和窗口服务器层级")
        let foreign = object["foreignWindows"] as? [[String: Any]] ?? []
        expectEqual(foreign.map { Set($0.keys) }.allSatisfy { $0 == ["owner", "layer", "bounds", "onScreen"] } && !foreign.isEmpty, true,
                    "JSON: 别的进程窗口只有归属、层级、范围、在不在屏上")
        expectEqual([text.contains(secretTitle), text.contains("kCGWindowName"), text.contains("Safari"), text.contains("Widgetish")],
                    [false, false, false, false],
                    "JSON: 不带窗口标题,不带普通层的 App 窗口")
    }

    systemCutoutChecks()

    // ---- App 侧取数(契约) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let collector = source("lyrimuse/Settings/ScreenGeometryDiagnostics.swift")
        let core = source("LyrimuseCore/Diagnostics/ScreenGeometryReport.swift")
        expectEqual([collector.isEmpty, core.isEmpty], [false, false], "屏幕几何(契约): 读得到源码")
        expectEqual([collector.contains("kCGWindowName"), core.contains("kCGWindowName"), collector.contains("PlaybackCoordinator"),
                     collector.contains(".shared"), collector.contains("setFrame"), collector.contains("orderFront")],
                    [false, false, false, false, false, false],
                    "屏幕几何(契约): 不读窗口标题、不读播放内容、不碰灵动岛单例(一碰就建窗口)、不动窗口")
        expectEqual([sourceHas(collector, "NotchLyricsWindowController.geometry(for: screen)"),
                     sourceHas(collector, "MenuBarCenterLyrics.notchRange(of: screen)"),
                     sourceHas(collector, "ScreenIdentity.id(of: screen)"),
                     sourceHas(collector, #"screen.responds(to: NSSelectorFromString("touchCapabilities"))"#)],
                    [true, true, true, true], "屏幕几何(契约): 几何用灵动岛和菜单栏正中同一套函数算;触屏能力按名字取")
        expectEqual([sourceHas(collector, "simulatesIslandForDebug: NotchLyricsWindowController.simulatedIsland != nil,"),
                     sourceHas(sourceBody("static func telemetryHardware()", in: collector),
                               "guard NotchLyricsWindowController.simulatedIsland == nil, !NotchLyricsWindowController.ignoresNotchForDebug,")],
                    [true, true], "屏幕几何(契约): 假装别的屏时诊断包带标记、心跳不带刘海几何")
        let guarded = sourceBody("private static func privateValue(", in: collector)
        expectEqual([sourceHas(guarded, "guard screen.responds(to: selector), let method = class_getInstanceMethod("),
                     sourceHas(guarded, "String(cString: returned).hasPrefix(encoding) else {"),
                     collector.components(separatedBy: "value(forKey:").count == 3,
                     sourceBody("static func telemetryHardware()", in: collector).contains("systemCutout"),
                     source("LyrimuseCore/Diagnostics/TelemetryNotch+Screen.swift").contains("systemCutout"),
                     source("lyrimuse/UI/NotchLyricsWindowController.swift").contains("systemCutout")],
                    [true, true, true, false, false, false],
                    "屏幕几何(契约): 没公开的孔位属性认过有没有、类型对不对才读,只有诊断包读,心跳和灵动岛摆位都不用")
        let exporter = source("lyrimuse/Settings/DiagnosticsExporter.swift")
        let debug = source("lyrimuse/Settings/DebugDeepLinks.swift")
        expectEqual([sourceHas(exporter, "let screenGeometry = await ScreenGeometryDiagnostics.jsonText()"),
                     sourceHas(exporter, "files.append((ScreenGeometryReport.fileName, screenGeometry))"),
                     sourceHas(debug, "case .screenGeometry: writeScreenGeometry()"),
                     sourceHas(debug, "writeJSON(await ScreenGeometryDiagnostics.report().jsonObject(), name: ScreenGeometryReport.fileName)")],
                    [true, true, true, true], "屏幕几何(契约): 诊断包和 debug/screen-geometry 写同一份")
    }
}

/// 系统自己报的孔位(`SystemScreenCutout`):有、没有、异常值。
private func systemCutoutChecks() {
    let size = CGSize(width: 1512, height: 982)
    func bezel(_ inner: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(origin: .zero, size: size), cornerWidth: 12, cornerHeight: 12)
        for rect in inner { path.addRoundedRect(in: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2) }
        path.move(to: CGPoint(x: 1, y: 918))
        return path
    }
    let hole = CGRect(x: 726.5, y: 942, width: 59, height: 32)
    func json(_ cutout: Cutout) -> NSDictionary { cutout.json() as NSDictionary }
    let island = Cutout(screenSize: size, bezelPath: .value(bezel([hole])), centerHUDHardwareFrame: .value(hole),
                        notchFrame: .value(CGRect(x: 726.5, y: 942, width: 59, height: 40)), restingMenuBarHeight: .value(45))
    let holeJSON: [String: Any] = ["x": 726.5, "y": 942.0, "width": 59.0, "height": 32.0]
    expectEqual(json(island), [
        "bezelHoles": [holeJSON.merging(["top": 8.0]) { $1 }], "centerHUDHardwareFrame": holeJSON,
        "notchFrame": ["x": 726.5, "y": 942.0, "width": 59.0, "height": 40.0], "restingMenuBarHeight": 45.0,
    ] as NSDictionary, "系统孔位: 都读得到时原样写,孔另带离顶边多远")
    let nothing = Cutout(screenSize: size, bezelPath: .absent(Cutout.missing), centerHUDHardwareFrame: .absent(Cutout.missing),
                         notchFrame: .absent(Cutout.wrongType), restingMenuBarHeight: .absent(Cutout.missing))
    expectEqual(json(nothing), ["bezelHoles": "没有(系统没有这个属性)", "centerHUDHardwareFrame": "没有(系统没有这个属性)",
                                "notchFrame": "没有(类型不对)", "restingMenuBarHeight": "没有(系统没有这个属性)"] as NSDictionary,
                "系统孔位: 读不到的写没有和原因")
    let notched = Cutout(screenSize: size, bezelPath: .value(bezel([])), centerHUDHardwareFrame: .value(.zero),
                         notchFrame: .value(.zero), restingMenuBarHeight: .value(0))
    expectEqual(json(notched), ["bezelHoles": "没有(边框路径里没有单独的孔)", "centerHUDHardwareFrame": "没有(系统报的是空)",
                                "notchFrame": "没有(系统报的是空)", "restingMenuBarHeight": "没有(数值不合理 0.0)"] as NSDictionary,
                "系统孔位: 刘海屏的边框里没有孔,空框写没有")
    let bad: [CGRect] = [CGRect(x: CGFloat.nan, y: 0, width: 59, height: 32), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 32),
                         CGRect(x: 0, y: 0, width: 59, height: 900), CGRect(x: 0, y: 0, width: 5000, height: 32),
                         CGRect(x: 1e9, y: 0, width: 59, height: 32)]
    expectEqual(bad.map { rect -> Bool in
        if case .absent(let reason) = Cutout.checked(.value(rect), screenSize: size) { return reason.hasPrefix("数值不合理") }
        return false
    }, bad.map { _ in true }, "系统孔位: 非有限值、比屏幕还大、离谱的坐标都写没有")
    expectEqual(Cutout.holes(in: bezel([CGRect(x: 0, y: 0, width: 800, height: 30), CGRect(x: 1600, y: 942, width: 59, height: 32)]),
                             screenSize: size), [], "系统孔位: 太宽的、在屏幕外的子路径不当孔")
    let odd = Cutout(screenSize: size, bezelPath: .value(CGMutablePath()), centerHUDHardwareFrame: .value(bad[0]), notchFrame: .value(bad[1]),
                     restingMenuBarHeight: .value(.nan))
    expectEqual(JSONSerialization.isValidJSONObject(odd.json()), true, "系统孔位: 异常值也排得出 JSON")
}
