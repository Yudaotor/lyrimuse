import CoreGraphics
import Foundation
import LyrimuseCore

/// 心跳带的机型和内建屏刘海几何(`TelemetryNotch`),由 `runTelemetryTests` 末尾接着跑。见 14 章决策 332。
func telemetryNotchChecks() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func sourceText(_ path: String) -> String {
        (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    }
    func screen(builtIn: Bool = true, top: CGFloat = 32, left: CGRect? = CGRect(x: 0, y: 924, width: 645.5, height: 32),
                right: CGRect? = CGRect(x: 824.5, y: 924, width: 645.5, height: 32), touch: UInt? = 0,
                origin: CGPoint = .zero) -> ScreenGeometryReport.Screen {
        ScreenGeometryReport.Screen(index: 0, name: "Built-in", identity: "id", displayID: 1, isBuiltIn: builtIn,
                 frame: CGRect(x: origin.x, y: 0, width: 1470, height: 956), visibleFrame: CGRect(x: origin.x, y: 0, width: 1470, height: 924),
                 globalBounds: CGRect(x: origin.x, y: origin.y, width: 1470, height: 956), pixelSize: nil, backingScaleFactor: 2,
                 safeAreaInsets: .init(top: top, left: 0, bottom: 0, right: 0), auxiliaryTopLeftArea: left, auxiliaryTopRightArea: right,
                 menuBarHeight: 33, touchCapabilities: touch,
                 notchGeometry: .init(notchHeight: top, centerX: 735, notchWidth: top > 0 ? 179 : 0), notchRange: nil)
    }
    // 窗口列表的原始字典,带标题(kCGWindowName),验它不会跑进输出。
    func info(pid: Int32, owner: String, layer: Int, _ rect: CGRect, title: String = "", onScreen: Bool = true) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowOwnerName as String: owner,
         kCGWindowNumber as String: NSNumber(value: Int(pid) * 10), kCGWindowLayer as String: NSNumber(value: layer),
         kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowName as String: title,
         kCGWindowIsOnscreen as String: NSNumber(value: onScreen)]
    }
    let paths: [Int32: String] = [
        1: "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer",
        2: "/System/Library/CoreServices/ControlStrip.app/Contents/MacOS/ControlStrip",
        3: "/Applications/SecretApp.app/Contents/MacOS/SecretApp",
        4: "/System/Library/CoreServices/IslandUI.app/Contents/MacOS/IslandUI",
        5: "/System/Volumes/Data/Applications/DataVolApp.app/Contents/MacOS/DataVolApp",
        9: "/Applications/Lyrimuse.app/Contents/MacOS/lyrimuse",
    ]
    let list: [[String: Any]] = [
        info(pid: 1, owner: "Window Server", layer: 24, CGRect(x: 0, y: 0, width: 1470, height: 33)),
        info(pid: 1, owner: "Window Server", layer: 2_147_483_646, CGRect(x: 0, y: 0, width: 1470, height: 956)),
        info(pid: 2, owner: "功能栏", layer: 1000, CGRect(x: 718.4, y: 0, width: 56.4, height: 30), onScreen: false),
        info(pid: 2, owner: "功能栏", layer: 1000, CGRect(x: 718.4, y: 0, width: 56.4, height: 30), onScreen: false),
        info(pid: 3, owner: "SecretApp", layer: 102, CGRect(x: 600, y: 5, width: 300, height: 400), title: "秘密标题 Bank Statement"),
        info(pid: 3, owner: "SecretApp", layer: 0, CGRect(x: 600, y: 0, width: 300, height: 400), title: "普通层标题"),
        info(pid: 4, owner: "IslandUI", layer: 1500, CGRect(x: 700, y: 6, width: 70, height: 26)),
        info(pid: 5, owner: "DataVolApp", layer: 25, CGRect(x: 650, y: 0, width: 40, height: 20)),
        info(pid: 3, owner: "SecretApp", layer: 103, CGRect(x: 10, y: 0, width: 40, height: 20), title: "离刘海远"),
        info(pid: 9, owner: "Lyrimuse", layer: 1000, CGRect(x: 420, y: 0, width: 630, height: 249)),
    ]
    let entries = ScreenGeometryReport.entries(fromWindowList: list)

    do {
        print("\n== 遥测:机型与刘海几何 ==")
        let notch = TelemetryNotch.make(screen: screen(), entries: entries, ownPID: 9, executablePath: { paths[$0] })
        expectEqual(notch.map { [$0.safeTop, $0.auxLeft, $0.auxRight, $0.touch ?? -1, $0.width, $0.height] }, [32, 646, 646, 0, 179, 32],
                    "刘海: 安全区顶部、左右辅助区宽、触屏能力原始值、算出的刘海宽高,取整到点(645.5 → 646)")
        expectEqual(notch?.windows, [
            .init(layer: 1500, width: 70, height: 26, top: 6, onScreen: true, process: TelemetryNotch.appleOther),
            .init(layer: 1000, width: 56, height: 30, top: 0, onScreen: false, process: "ControlStrip"),
            .init(layer: 102, width: 300, height: 400, top: 5, onScreen: true, process: nil),
            .init(layer: 25, width: 40, height: 20, top: 0, onScreen: true, process: nil),
            .init(layer: 24, width: 1470, height: 33, top: 0, onScreen: true, process: "WindowServer"),
        ], "刘海: 只记附近高于普通层的别的进程窗口,盖满整屏的、普通层、离得远的、自己的不记;同样的去重;按层级从高到低;名单里的报名字,系统卷上名单外的记 apple-other,数据卷和第三方不报名字")
        let data = (try? JSONEncoder().encode(notch)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        expectEqual(["秘密标题", "Bank Statement", "普通层标题", "SecretApp", "DataVolApp", "IslandUI", "功能栏", "/Applications", "/System"]
                        .filter(text.contains), [],
                    "刘海: 编码结果里查不到窗口标题、名单外的进程名、本地化的归属名和路径")
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        expectEqual(obj?.keys.sorted(), ["aux_left", "aux_right", "height", "safe_top", "touch", "width", "windows"], "刘海: 键名")
        expectEqual(((obj?["windows"] as? [[String: Any]])?.first?.keys.sorted()), ["h", "layer", "on", "process", "w", "y"],
                    "刘海: 窗口的键名(报了名字时带 process)")
        expectEqual(((obj?["windows"] as? [[String: Any]])?[2].keys.sorted()), ["h", "layer", "on", "w", "y"], "刘海: 名单外的窗口不带 process")

        var oldSystem = TelemetryNotch.make(screen: screen(touch: nil), entries: [], ownPID: 9, executablePath: { paths[$0] })
        expectEqual(oldSystem.map { $0.touch == nil && $0.windows.isEmpty }, true, "刘海: 系统没有 touchCapabilities 时不带 touch")
        oldSystem?.windows = []
        expectEqual(((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(oldSystem))) as? [String: Any])?.keys.contains("touch"), false,
                    "刘海: 不带 touch 时 JSON 里没有这个键")
        expectEqual([TelemetryNotch.make(screen: screen(top: 0), entries: entries, ownPID: 9, executablePath: { paths[$0] }) == nil,
                     TelemetryNotch.make(screen: screen(builtIn: false), entries: entries, ownPID: 9, executablePath: { paths[$0] }) == nil,
                     TelemetryNotch.make(screen: screen(left: nil), entries: entries, ownPID: 9, executablePath: { paths[$0] }) == nil],
                    [true, true, true], "刘海: 没有刘海、不是内建屏、缺辅助区时不报")
        let shifted = TelemetryNotch.make(screen: screen(origin: CGPoint(x: -1470, y: 200)),
                                          entries: ScreenGeometryReport.entries(fromWindowList: [info(pid: 4, owner: "IslandUI", layer: 1500,
                                                                                   CGRect(x: -770, y: 206, width: 70, height: 26))]),
                                          ownPID: 9, executablePath: { paths[$0] })
        expectEqual(shifted?.windows.map { [$0.top, $0.width] }, [[6, 70]], "刘海: 内建屏不是主屏(全局坐标有偏移)时按这块屏的范围算附近和上沿")
        var asked: [Int32] = []
        _ = TelemetryNotch.make(screen: screen(), entries: entries, ownPID: 9, executablePath: { asked.append($0); return paths[$0] })
        expectEqual(asked, [1, 1, 2, 2, 3, 4, 5], "刘海: 只对挑中的和盖满整屏的窗口查进程路径(普通层的、离得远的、自己的不查)")
        let crowd = (0..<20).map { info(pid: 3, owner: "x", layer: 100 + $0, CGRect(x: 700, y: 0, width: 10 + CGFloat($0), height: 10)) }
        expectEqual(TelemetryNotch.make(screen: screen(), entries: ScreenGeometryReport.entries(fromWindowList: crowd), ownPID: 9,
                                        executablePath: { _ in nil })?.windows.map(\.layer),
                    Array((112..<120).reversed()), "刘海: 最多报 \(TelemetryNotch.maxWindows) 扇,留层级最高的")

        // 系统灵动岛:MenuBarAgent 一扇盖满整屏的窗。
        let islandPaths = paths.merging([6: "/System/Library/CoreServices/MenuBarAgent.app/Contents/MacOS/MenuBarAgent",
                                         7: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"]) { $1 }
        let full = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let covering = [info(pid: 1, owner: "Window Server", layer: 2_147_483_646, full), info(pid: 3, owner: "SecretApp", layer: 1000, full),
                        info(pid: 7, owner: "程序坞", layer: 20, full), info(pid: 6, owner: "菜单栏", layer: 26, full),
                        info(pid: 6, owner: "菜单栏", layer: 0, full), info(pid: 6, owner: "菜单栏", layer: 25, CGRect(x: 700, y: 0, width: 40, height: 33))]
        func windows(_ list: [[String: Any]]) -> [TelemetryNotch.Window]? {
            TelemetryNotch.make(screen: screen(), entries: ScreenGeometryReport.entries(fromWindowList: list), ownPID: 9,
                                executablePath: { islandPaths[$0] })?.windows
        }
        let islandWindow = TelemetryNotch.Window(layer: 26, width: 1470, height: 956, top: 0, onScreen: true, process: "MenuBarAgent")
        expectEqual(windows(covering), [islandWindow, .init(layer: 25, width: 40, height: 33, top: 0, onScreen: true, process: "MenuBarAgent")],
                    "刘海: 盖满整屏的只放行 MenuBarAgent 那扇(系统灵动岛在里面),窗口服务器、程序坞、第三方的照旧不算")
        expectEqual(windows(crowd + covering).map { [$0.count, $0.first?.layer ?? 0, $0.last == islandWindow ? 1 : 0] }, [8, 119, 1],
                    "刘海: 附近的高层窗口超过 \(TelemetryNotch.maxWindows) 扇时,系统灵动岛那扇也留着")
        expectEqual(((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(islandWindow))) as? [String: Any])?.keys.sorted(),
                    ["h", "layer", "on", "process", "w", "y"], "刘海: 系统灵动岛那扇的字段跟别的窗口一样")

        expectEqual([TelemetryNotch.hardwareModel("Mac17,3"), TelemetryNotch.hardwareModel("MacBookPro18,3"), TelemetryNotch.hardwareModel(""),
                     TelemetryNotch.hardwareModel(nil), TelemetryNotch.hardwareModel("Mac 17,3"), TelemetryNotch.hardwareModel(String(repeating: "M", count: 33))],
                    ["Mac17,3", "MacBookPro18,3", nil, nil, nil, nil], "机型: 合格的原样报,空的、带空格的、超长的不报")
        expectEqual(TelemetryNotch.hardwareModel(ScreenGeometryReport.sysctlString("hw.model")) != nil, true, "机型: 本机读得到 hw.model 且格式合格")
        expectEqual([TelemetryNotch.processTag(executablePath: "/usr/libexec/foo"), TelemetryNotch.processTag(executablePath: "/usr/local/bin/foo"),
                     TelemetryNotch.processTag(executablePath: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"),
                     TelemetryNotch.processTag(executablePath: "/Applications/Dock.app/Contents/MacOS/Dock"),
                     TelemetryNotch.processTag(executablePath: nil)],
                    [TelemetryNotch.appleOther, nil, "Dock", "Dock", nil],
                    "进程名: 名单按可执行文件名认;/usr/local 不算系统卷")
        expectEqual(TelemetryNotch.executablePath(of: ProcessInfo.processInfo.processIdentifier)?.hasSuffix("lyrimuse-selftest"), true,
                    "进程名: proc_pidpath 读得到本进程的可执行文件")

        let env = TelemetryEnvironment(appVersion: "1", build: "1", osVersion: "27.0", arch: "arm64", uiLanguage: "en", systemLanguage: "en")
        let features = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesEnabled: 1,
                                         translation: false, romanization: false, machineTranslation: false, accounts: [],
                                         trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false)
        func keys(_ beat: TelemetryHeartbeat) -> [String] {
            ((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(beat))) as? [String: Any])?.keys.sorted() ?? []
        }
        let plain = TelemetryHeartbeat(installID: "i", day: "2026-12-15", env: env, features: features, activity: [])
        let notched = TelemetryHeartbeat(installID: "i", day: "2026-12-15", env: env, features: features, activity: [],
                                         hwModel: "Mac17,3", notch: notch)
        let flat = TelemetryHeartbeat(installID: "i", day: "2026-12-15", env: env, features: features, activity: [], hwModel: "Mac16,1")
        expectEqual([keys(plain), Set(keys(notched)).subtracting(keys(plain)).sorted(), Set(keys(flat)).subtracting(keys(plain)).sorted()],
                    [["activity", "day", "env", "features", "install_id", "v"], ["hw_model", "notch"], ["hw_model"]],
                    "心跳: 有刘海时带 hw_model 和 notch,无刘海只带 hw_model,都取不到时两个键都不带;env 不变(崩溃不带机型)")

        let worker = sourceText("../../telemetry-worker/src/index.js")
        func workerList(_ name: String) -> [String] {
            guard let line = worker.split(separator: "\n").first(where: { $0.hasPrefix("const \(name) = [") }) else { return [] }
            let text = String(line)
            let re = try? NSRegularExpression(pattern: #""([^"]+)""#)
            return (re?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
                .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
        }
        expectEqual(workerList("NOTCH_PROCESSES"), TelemetryNotch.processNames + [TelemetryNotch.appleOther],
                    "Worker: 刘海窗口的进程名单跟 Core TelemetryNotch.processNames 逐字一致(加 apple-other)")
        expectEqual(worker.contains("const HW_MODEL_RE = /\(TelemetryNotch.hardwareModelPattern)/;")
                        && worker.contains("const MAX_NOTCH_WINDOWS = \(TelemetryNotch.maxWindows);"),
                    true, "Worker: 机型格式、刘海窗口条数上限跟 Core 一致")
        expectEqual(["hw_model", "safe_top", "aux_left", "aux_right", "touch", "windows", "layer", "process"].filter { !worker.contains($0) }, [],
                    "Worker: 认得 hw_model 和 notch 里的每个键")
        expectEqual(sourceHas(worker, "system_language, country, features, system_region, hw_model, notch)")
                        && sourceText("../../telemetry-worker/schema.sql").contains("hw_model"),
                    true, "Worker: 机型和刘海入库,schema 有这两列")
    }
}
