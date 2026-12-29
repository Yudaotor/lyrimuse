import Foundation
import LyrimuseCore
import MachO

private typealias D = DisplayCycleLimit
private typealias H = TelemetryHang
private typealias O = TelemetryInstallOrigin
private typealias Ticket = TelemetryActivity.HangTicket
private typealias U = TelemetryUpdateStatus

private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_793_300_000) }

private final class Server: @unchecked Sendable {
    var posted: [String] = []
    let respond: (String, Int) -> Int?
    init(_ respond: @escaping (String, Int) -> Int?) { self.respond = respond }
    func post(_ id: String) -> Int? {
        posted.append(id)
        return respond(id, posted.filter { $0 == id }.count)
    }
}

private final class Round: @unchecked Sendable {
    var ledger: TelemetryCrashLedger
    var saved: TelemetryCrashLedger?
    init(_ ledger: TelemetryCrashLedger) { self.ledger = ledger }
}

// 主线程堵着时后台写偏好不排队等它(14 章决策 175、231):偏好变更观察者走 UserDefaultsChangeRelay,
// 看门狗记下的卡顿在主线程卡住期间就能落盘,用户这时强制退出也不丢。
private final class Hits: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func hit() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// 主线程卡住时看门狗照样拿得到:主线程在这里等着(= 卡住),概况在后台线程上算;回头问主线程的话等不到。
private final class Slot: @unchecked Sendable { var page: String? }

private final class CompareBox: @unchecked Sendable { var value: (changed: [String], choices: [String: String])? }

func runTelemetryTests() {
    do {
        print("\n== 遥测:日期、心跳判据、写法 ==")
        // 北京时间刚过零点、UTC 还是前一天:按本地日期算。
        let justAfterMidnight = Date(timeIntervalSince1970: 1_793_377_800)
        expectEqual(Telemetry.day(justAfterMidnight, timeZone: TimeZone(identifier: "Asia/Shanghai")!), "2026-10-31",
                    "日期: 按本地自然日")
        expectEqual(Telemetry.day(justAfterMidnight, timeZone: TimeZone(identifier: "UTC")!), "2026-10-30", "日期: 跟着时区走")
        expectEqual(Telemetry.heartbeatDue(today: "2026-10-31", lastSentDay: nil), true, "心跳: 从没发过要发")
        expectEqual(Telemetry.heartbeatDue(today: "2026-10-31", lastSentDay: "2026-10-30"), true, "心跳: 新的一天要发")
        expectEqual(Telemetry.heartbeatDue(today: "2026-10-31", lastSentDay: "2026-10-31"), false, "心跳: 今天发过不再发")
        expectEqual(Telemetry.heartbeatDue(today: "2026-10-30", lastSentDay: "2026-10-31"), false,
                    "心跳: 系统日期往回调过不发(补发会拿半截活动盖掉服务器上那天已收的)")

        expectEqual(Telemetry.playerTag(forBundleID: PlaybackPlayer.appleMusic.bundleIdentifier),
                    PlaybackPlayer.appleMusic.rawValue, "播放器: 内置的用目录 id")
        expectEqual(Telemetry.playerTag(forBundleID: "com.example.SomethingElse"), "other", "播放器: 别的 App 一律 other")
        expectEqual(Telemetry.playerTag(forBundleID: nil), nil, "播放器: 没有 bundle id 不记")
        expectEqual(Telemetry.playerTag(forBundleID: "io.mpv", trusted: ["io.mpv"]), "io.mpv",
                    "播放器: 信任的第三方 App 记 bundle id")
        expectEqual(Telemetry.playerTag(forBundleID: "io.mpv", trusted: []), "other", "播放器: 没信任的记 other")
        expectEqual(Telemetry.playerTag(forBundleID: PlaybackPlayer.appleMusic.bundleIdentifier,
                                        trusted: [PlaybackPlayer.appleMusic.bundleIdentifier]),
                    PlaybackPlayer.appleMusic.rawValue, "播放器: 内置的照旧用目录 id")
        expectEqual(Telemetry.playerTag(forBundleID: "weird id/with space", trusted: ["weird id/with space"]), "other",
                    "播放器: 不像 bundle id 的写法不发")
        let webKit = MediaControlClient.safariMediaProcessBundleID, safari = "com.apple.Safari"
        let kaset = PlaybackPlayer.kaset.bundleIdentifier
        expectEqual([Telemetry.playerTag(forBundleID: webKit, trusted: [safari]), Telemetry.playerTag(forBundleID: safari, trusted: [safari]),
                     Telemetry.playerTag(forBundleID: webKit, trusted: []), Telemetry.playerTag(forBundleID: webKit, trusted: ["com.google.Chrome"])],
                    [safari, safari, "other", "other"], "播放器: Safari 放网页音频时报的是它的媒体进程,记成 Safari;没信任 Safari 的记 other")
        expectEqual([Telemetry.playerTag(forBundleID: MediaControlClient.reportingPlayerBundleID(webKit, owner: kaset), trusted: [safari]),
                     Telemetry.playerTag(forBundleID: MediaControlClient.reportingPlayerBundleID(webKit, owner: kaset), trusted: []),
                     Telemetry.playerTag(forBundleID: MediaControlClient.reportingPlayerBundleID(webKit, owner: safari), trusted: [safari])],
                    [PlaybackPlayer.kaset.rawValue, PlaybackPlayer.kaset.rawValue, safari],
                    "播放器: Kaset 内嵌网页那份同样经媒体进程上报,信任了 Safari 也记 Kaset")
        let webApp = "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod"
        expectEqual([Telemetry.playerTag(forBundleID: webApp, trusted: ["com.google.Chrome"]), Telemetry.playerTag(forBundleID: webApp, trusted: []),
                     Telemetry.playerTag(forBundleID: "com.google.Chrome.app.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", trusted: ["com.google.Chrome"])],
                    ["com.google.Chrome", "other", "other"], "播放器: 登记过平台的浏览器网页应用记宿主浏览器,没信任宿主、没登记的记 other")
        func features(trusted: [String]) -> TelemetryFeatures {
            TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                              translation: false, romanization: false, machineTranslation: false, accounts: [],
                              trustedPlayers: trusted, webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false)
        }
        expectEqual(features(trusted: ["com.b", "/Users/x/a.app", "com.a"]).trustedPlayers, ["com.a", "com.b"],
                    "信任列表: 只发 bundle id、排好序")
        let many = (0..<50).map { String(format: "com.app%02d", $0) }
        expectEqual(features(trusted: many.shuffled() + ["bad id"]).trustedPlayers, Array(many.prefix(TelemetryFeatures.maxTrustedPlayers)),
                    "信任列表: 先过滤排序再截,每次发的是同一批")

        expectEqual(TelemetryEnvironment.languageOnly("zh-Hans-CN"), "zh-Hans", "语言: 去掉地区、留文字")
        expectEqual(TelemetryEnvironment.languageOnly("en-US"), "en", "语言: 去掉地区")
        expectEqual(TelemetryEnvironment.languageOnly("ja"), "ja", "语言: 没地区原样")
        expectEqual(TelemetryEnvironment.regionCode("CN"), "CN", "地区: 两字母原样")
        expectEqual(TelemetryEnvironment.regionCode("tw"), "TW", "地区: 转大写")
        expectEqual([TelemetryEnvironment.regionCode("001"), TelemetryEnvironment.regionCode("419"),
                     TelemetryEnvironment.regionCode(""), TelemetryEnvironment.regionCode(nil),
                     TelemetryEnvironment.regionCode("USA")], [nil, nil, nil, nil, nil], "地区: 数字区域码和非两字母不发")
        expectEqual(TelemetryEnvironment.osVersionString(OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)),
                    "26.1", "系统版本: 补丁号为 0 不写")
        expectEqual(TelemetryEnvironment.osVersionString(OperatingSystemVersion(majorVersion: 15, minorVersion: 6, patchVersion: 1)),
                    "15.6.1", "系统版本: 带补丁号")

        expectEqual(Telemetry.redactPaths("Library missing: /Users/alice/Library/Frameworks/X.framework/X (no such file)"),
                    "Library missing: <path> (no such file)", "脱敏: 绝对路径换掉")
        expectEqual(Telemetry.redactPaths("Referenced from: '~/Applications/Lyrimuse.app/Contents/MacOS/lyrimuse'"),
                    "Referenced from: '<path>'", "脱敏: ~ 开头的路径换掉")
        expectEqual(Telemetry.redactPaths("EXC_BAD_ACCESS / KERN_INVALID_ADDRESS at 0x0"),
                    "EXC_BAD_ACCESS / KERN_INVALID_ADDRESS at 0x0", "脱敏: 孤立的斜杠不动")
        expectEqual(Telemetry.redactPaths("Namespace SIGNAL, Code 11 Segmentation fault: 11"),
                    "Namespace SIGNAL, Code 11 Segmentation fault: 11", "脱敏: 没路径原样")
        expectEqual(Telemetry.redactPaths("swift/Array.swift"), "swift/Array.swift", "脱敏: 相对路径不当成绝对路径")
        expectEqual(Telemetry.redactPaths("Library not loaded: /Applications/Lyrimuse 2.app/Contents/MacOS/lyrimuse"),
                    "Library not loaded: <path>", "脱敏: 路径里带空格也整段换掉")
        expectEqual(Telemetry.redactPaths("Referenced from: '/Users/alice/My Apps/Lyrimuse.app/Contents/MacOS/lyrimuse'"),
                    "Referenced from: '<path>'", "脱敏: 引号里的路径整段换掉")
        expectEqual(Telemetry.redactPaths("tried: '/Users/a b/x.dylib' (no such file), \"/usr/lib/y.dylib\" (not found)"),
                    "tried: '<path>' (no such file), \"<path>\" (not found)", "脱敏: 一行几个带引号的路径各换各的")
        expectEqual([Telemetry.crashDay("2026-10-31 12:00:00.00 +0800"), Telemetry.crashDay(nil), Telemetry.crashDay("garbage")],
                    ["2026-10-31", nil, nil], "崩溃时间: 只留日期")
    }

    do {
        print("\n== 遥测:崩溃摘要 ==")
        var summary = CrashReportSummary(fileName: "lyrimuse-2026-10-31-120000.ips")
        summary.processName = "lyrimuse"
        summary.processPath = "/Users/alice/Applications/Lyrimuse.app/Contents/MacOS/lyrimuse"
        summary.version = "1.9.0"
        summary.osVersion = "macOS 26.1 (25B78)"
        summary.timestamp = "2026-10-31 12:00:00.00 +0800"
        summary.exceptionType = "EXC_BAD_ACCESS"
        summary.exceptionSignal = "SIGSEGV"
        summary.terminationIndicator = "Library missing"
        summary.terminationReasons = ["Library not loaded: /Users/alice/x.dylib", "a", "b", "c"]
        summary.frames = (0..<20).map { (i: Int) in
            CrashReportSummary.Frame(imageName: "lyrimuse", symbol: "f\(i)", imageOffset: i,
                                     sourceFile: "/Users/alice/src/Foo.swift", sourceLine: 10)
        }
        let env = TelemetryEnvironment(appVersion: "1.9.0", build: "1.9.0.1000", osVersion: "26.1", arch: "arm64",
                                       uiLanguage: "zh-hans", systemLanguage: "zh-Hans")
        let id = Telemetry.reportID(fileName: summary.fileName)
        expectEqual(id.count, 16, "去重键: 16 位十六进制")
        expectEqual(id == Telemetry.reportID(fileName: summary.fileName), true, "去重键: 同一文件名同一个键")
        let crash = TelemetryCrash(summary: summary, reportID: id, executableName: "lyrimuse", installID: "i", env: env)
        expectEqual(crash.process, "app", "进程: App 本体")
        expectEqual(crash.occurredAt, "2026-10-31", "崩溃负载: 时间只发到哪一天,不带时分秒和时区")
        expectEqual(crash.terminationReasons, ["Library not loaded: <path>", "a", "b"], "终止原因: 脱敏、最多三条")
        expectEqual(crash.frames.count, Telemetry.maxCrashFrames, "帧: 截到上限")
        expectEqual(crash.frames.first, TelemetryCrash.Frame(image: "lyrimuse", symbol: "f0", offset: 0), "帧: 只带镜像、符号、偏移")
        expectEqual(crash.exceptionFrames, [], "异常调用栈: 报告里没有就是空")
        var thrown = summary
        thrown.exceptionFrames = (0..<20).map { (i: Int) in
            CrashReportSummary.Frame(imageName: "/Users/alice/x/AppKit", symbol: "e\(i)", imageOffset: i,
                                     sourceFile: "/Users/alice/src/Bar.swift", sourceLine: 3)
        }
        let withException = TelemetryCrash(summary: thrown, reportID: id, executableName: "lyrimuse", installID: "i", env: env)
        expectEqual(withException.exceptionFrames.count, Telemetry.maxCrashFrames, "异常调用栈: 截到上限")
        expectEqual(withException.exceptionFrames.first, TelemetryCrash.Frame(image: "<path>", symbol: "e0", offset: 0),
                    "异常调用栈: 镜像脱敏,不带源码文件")
        var deep = thrown
        deep.exceptionLaterOwnFrames = [CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 777),
                                        CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 888)]
        let deepCrash = TelemetryCrash(summary: deep, reportID: id, executableName: "lyrimuse", installID: "i", env: env)
        expectEqual(deepCrash.exceptionFrames.map { $0.symbol ?? "lyrimuse+\($0.offset ?? -1)" },
                    (0..<10).map { "e\($0)" } + ["lyrimuse+777", "lyrimuse+888"],
                    "异常调用栈: 前面全是系统帧时,末尾换成后面最近的自家帧,总数不变")
        var ownInHead = deep
        ownInHead.exceptionFrames[3] = CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 5)
        expectEqual(TelemetryCrash(summary: ownInHead, reportID: id, executableName: "lyrimuse", installID: "i", env: env).exceptionFrames
                        .map(\.offset), Array(ownInHead.exceptionFrames.prefix(Telemetry.maxCrashFrames)).map(\.imageOffset),
                    "异常调用栈: 前面已经有自家帧就照原样截")
        var appKitAssert = summary
        appKitAssert.frames = (0..<15).map { CrashReportSummary.Frame(imageName: "AppKit", symbol: nil, imageOffset: 100 + $0) }
        appKitAssert.laterOwnFrames = [CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 901)]
        expectEqual(TelemetryCrash(summary: appKitAssert, reportID: id, executableName: "lyrimuse", installID: "i", env: env).frames
                        .map { "\($0.image ?? "")+\($0.offset ?? -1)" },
                    (0..<11).map { "AppKit+\(100 + $0)" } + ["lyrimuse+901"],
                    "故障线程: 前 12 帧全是系统帧时,末尾换成后面最近的自家帧,总数不变")
        var entryInTail = appKitAssert
        entryInTail.laterOwnFrames = []
        entryInTail.frames[13] = CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 913)
        entryInTail.frames[14] = CrashReportSummary.Frame(imageName: "dyld", symbol: "start", imageOffset: 914)
        entryInTail.entryFrameStart = 13
        expectEqual(TelemetryCrash(summary: entryInTail, reportID: id, executableName: "lyrimuse", installID: "i", env: env).frames
                        .map(\.offset), (0..<12).map { 100 + $0 },
                    "故障线程: 第 12 帧之后只有入口那一串自家帧时照原样截")
        entryInTail.frames[12] = CrashReportSummary.Frame(imageName: "lyrimuse", symbol: nil, imageOffset: 912)
        entryInTail.entryFrameStart = 12
        expectEqual(TelemetryCrash(summary: entryInTail, reportID: id, executableName: "lyrimuse", installID: "i", env: env).frames
                        .map(\.offset), (0..<12).map { 100 + $0 },
                    "故障线程: 入口那一串从第 12 帧起时一帧都不补")
        entryInTail.entryFrameStart = 13
        expectEqual(TelemetryCrash(summary: entryInTail, reportID: id, executableName: "lyrimuse", installID: "i", env: env).frames
                        .map(\.offset), (0..<11).map { 100 + $0 } + [912],
                    "故障线程: 第 12～14 帧里入口之前的自家帧照样补")
        let exceptionJSON = (try? JSONEncoder().encode(withException)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(exceptionJSON.contains("\"exception_frames\""), true, "异常调用栈: 键名 exception_frames")
        expectEqual(exceptionJSON.contains("alice") || exceptionJSON.contains("Bar.swift"), false, "异常调用栈: 不带路径、源码文件")
        var huge = summary
        huge.terminationReasons = [String(repeating: "x", count: 5000)]
        huge.frames = [CrashReportSummary.Frame(imageName: "lyrimuse", symbol: String(repeating: "S", count: 5000), imageOffset: 1)]
        let clipped = TelemetryCrash(summary: huge, reportID: id, executableName: "lyrimuse", installID: "i", env: env)
        expectEqual(clipped.terminationReasons.first?.count, Telemetry.crashReasonLimit, "崩溃负载: 终止原因截到上限")
        expectEqual(clipped.frames.first?.symbol?.count, Telemetry.crashSymbolLimit, "崩溃负载: 符号截到上限")
        let json = (try? JSONEncoder().encode(crash)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(json.contains("/Users") || json.contains("alice") || json.contains("Foo.swift"), false,
                    "崩溃负载: 不带路径、用户名、源码文件")
        expectEqual(json.contains(summary.fileName), false, "崩溃负载: 不带报告文件名")
        expectEqual(crash.binaryUUID == nil && crash.simulated == nil && !json.contains("binary_uuid") && !json.contains("simulated"), true,
                    "崩溃负载: 报告里没有主程序 UUID、不是故意造的崩溃时不带这两个键")
        var stamped = summary
        stamped.mainImageUUID = "E2E85D72-A0CA-3B0D-B4B5-4DD629A00248"
        stamped.simulated = true
        let stampedJSON = (try? JSONEncoder().encode(TelemetryCrash(summary: stamped, reportID: id, executableName: "lyrimuse",
                                                                    installID: "i", env: env)))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(stampedJSON.contains("\"binary_uuid\":\"E2E85D72-A0CA-3B0D-B4B5-4DD629A00248\"") && stampedJSON.contains("\"simulated\":true"),
                    true, "崩溃负载: 带主程序 UUID(binary_uuid),故意造的带 simulated")
        var engine = summary
        engine.processName = "lyrimuse-engine"
        expectEqual(TelemetryCrash(summary: engine, reportID: id, executableName: "lyrimuse", installID: "i", env: env).process,
                    "engine", "进程: 引擎")
    }

    do {
        print("\n== 遥测:崩溃时开着的窗口(14 章决策 353) ==")
        expectEqual(Set(CrashOpenWindows.kinds).count, CrashOpenWindows.kinds.count, "窗口种类: 名单不重复")
        func kind(_ identifier: String?, _ className: String, sheet: Bool = false, titled: Bool = false) -> String? {
            CrashOpenWindows.kind(identifier: identifier, className: className, isSheet: sheet, isTitled: titled)
        }
        expectEqual([kind("com_apple_SwiftUI_Settings_window", "SwiftUI.AppKitWindow", titled: true),
                     kind("lyrics-window-1", "SwiftUI.AppKitWindow", titled: true),
                     kind(nil, "lyrimuse.LyricsMiniPanel", titled: true),
                     kind(nil, "_TtC8lyrimuseP33_0123456789ABCDEF0123456789ABCDEF18MenuBarPanelWindow"),
                     kind(nil, "lyrimuse.LyricsOverlayWindow"), kind(nil, "lyrimuse.NotchLyricsWindow"),
                     kind(nil, "lyrimuse.ScreenClampedPanel"), kind("menubar-center-lyrics", "NSPanel"),
                     kind("apple-music-login", "NSWindow", titled: true), kind(nil, "_NSPopoverWindow"),
                     kind("lyrics-manager", "SwiftUI.SheetPresentationWindow", sheet: true, titled: true),
                     kind("歌名", "NSWindow", titled: true)],
                    ["settings", "lyrics-window", "lyrics-mini", "menubar-panel", "overlay", "notch", "notch-panel", "menubar-lyrics",
                     "apple-music-login", "popover", "sheet", "other"], "窗口种类: 按标识、类名、是不是表单认,认不出但有标题栏的报 other")
        expectEqual([kind(nil, "NSStatusBarWindow"), kind(nil, "NSToolTipPanel"), kind("某首歌", "NSPanel")], [nil, nil, nil],
                    "窗口种类: 状态栏图标、提示条这类系统小窗不报")
        expectEqual(CrashOpenWindows.known(["settings", "某首歌.mp3", "notch", "settings"]), ["notch", "settings"], "窗口种类: 只留名单里的,去重排序")

        let notes = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-open-windows-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: notes) }
        func noteOnDisk(_ pid: Int) -> CrashOpenWindows.Note? { FileIO.decodeJSON(CrashOpenWindows.Note.self, from: CrashOpenWindows.noteURL(pid: pid, in: notes)) }
        let launched: TimeInterval = 1_766_335_282.73
        let now = Date(timeIntervalSince1970: launched + 100)
        let recorder = OpenWindowsRecorder()
        recorder.expect("overlay", now: now)
        expectEqual(recorder.flushedWriteCount(), 0, "记录: 没定目录之前不写盘")
        recorder.start(directory: notes, pid: 4242, processStarted: launched)
        recorder.setOpen(["overlay"], now: now)
        _ = recorder.flushedWriteCount()
        expectEqual(noteOnDisk(4242), CrashOpenWindows.Note(started: launched, windows: ["overlay"], settingsPage: nil), "记录: 开着的窗口写进本进程的文件")
        recorder.expect("settings", now: now)
        recorder.setSettingsPage("appearance/notch")
        _ = recorder.flushedWriteCount()
        expectEqual(noteOnDisk(4242), CrashOpenWindows.Note(started: launched, windows: ["overlay", "settings"], settingsPage: "appearance/notch"),
                    "记录: 开窗之前就记上,连同设置页")
        recorder.setOpen(["overlay"], now: now.addingTimeInterval(1))
        _ = recorder.flushedWriteCount()
        expectEqual(noteOnDisk(4242)?.windows, ["overlay", "settings"], "记录: 马上要开的窗口还没看到时先留着")
        let before = recorder.flushedWriteCount()
        for _ in 0..<50 { recorder.setOpen(["settings", "overlay"], now: now.addingTimeInterval(2)) }
        recorder.setSettingsPage("appearance/notch")
        expectEqual(recorder.flushedWriteCount(), before, "记录: 没变就不写盘")
        recorder.setOpen(["overlay"], now: now.addingTimeInterval(3))
        _ = recorder.flushedWriteCount()
        expectEqual(noteOnDisk(4242), CrashOpenWindows.Note(started: launched, windows: ["overlay"], settingsPage: nil), "记录: 关窗后移除,设置页一起去掉")
        recorder.expect("lyrics-share", now: now)
        recorder.setOpen(["overlay"], now: now.addingTimeInterval(OpenWindowsRecorder.expectationLifetime + 1))
        _ = recorder.flushedWriteCount()
        expectEqual(noteOnDisk(4242)?.windows, ["overlay"], "记录: 说要开却一直没开出来的,过了时限去掉")
        recorder.expect("settings", now: now)
        _ = recorder.flushedWriteCount()

        func report(pid: Int, launch: String?) -> CrashReportSummary {
            var body: [String: Any] = ["procName": "lyrimuse", "pid": pid, "exception": ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"]]
            body["procLaunch"] = launch
            let data = Data("{\"app_name\":\"lyrimuse\",\"bug_type\":\"309\"}\n".utf8) + ((try? JSONSerialization.data(withJSONObject: body)) ?? Data())
            return CrashReportSummary.parse(fileName: "lyrimuse-a.ips", data: data) ?? CrashReportSummary(fileName: "unparsed")
        }
        func attached(pid: Int, launch: String?) -> CrashReportSummary {
            var summary = report(pid: pid, launch: launch)
            CrashOpenWindows.attach(to: &summary, in: notes)
            return summary
        }
        func payload(_ summary: CrashReportSummary) -> [String: Any] {
            let crash = TelemetryCrash(summary: summary, reportID: "r", executableName: "lyrimuse", installID: "i",
                                       env: TelemetryEnvironment(appVersion: "1", build: "1", osVersion: "26.1", arch: "arm64",
                                                                 uiLanguage: "en", systemLanguage: "en"))
            return ((try? JSONEncoder().encode(crash)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        }
        expectEqual(report(pid: 1, launch: "2025-12-22 00:41:22.7275 +0800").processLaunched?.timeIntervalSince1970, 1_766_335_282,
                    "崩溃报告: 读出进程启动时刻")
        let crashed = attached(pid: 4242, launch: "2025-12-22 00:41:22.7275 +0800")
        expectEqual([crashed.openWindows, crashed.settingsPage.map { [$0] }], [["overlay", "settings"], ["appearance/notch"]],
                    "崩溃报告: 同一进程留的记录补进去")
        let sent = payload(crashed)
        expectEqual([sent["open_windows"] as? [String], (sent["settings_page"] as? String).map { [$0] }],
                    [["overlay", "settings"], ["appearance/notch"]], "崩溃负载: 键名 open_windows、settings_page")
        expectEqual(crashed.renderLines().contains("  open windows: overlay, settings (settings page appearance/notch)"), true,
                    "诊断导出: 列出开着的窗口")

        // 下次启动是另一个进程,写的是另一份文件;补进报告的仍是崩掉那个进程留的。
        let next = OpenWindowsRecorder()
        next.start(directory: notes, pid: 5151, processStarted: launched + 900)
        next.setOpen(["whats-new"], now: now)
        _ = next.flushedWriteCount()
        expectEqual(attached(pid: 4242, launch: "2025-12-22 00:41:22.7275 +0800").openWindows, ["overlay", "settings"],
                    "崩溃报告: 带的是崩掉那次的窗口,不是这次启动的")
        // 进程号被这次启动复用:记录已经是这次的,启动时刻对不上,不带。
        let reused = OpenWindowsRecorder()
        reused.start(directory: notes, pid: 4242, processStarted: launched + 900)
        _ = reused.flushedWriteCount()
        let bare = [attached(pid: 4242, launch: "2025-12-22 00:41:22.7275 +0800"), attached(pid: 4243, launch: "2025-12-22 00:41:22.7275 +0800"),
                    attached(pid: 5151, launch: nil), attached(pid: 5151, launch: "看不懂")]
        expectEqual(bare.map { $0.openWindows == nil && $0.settingsPage == nil }, [true, true, true, true],
                    "崩溃报告: 启动时刻对不上、没有记录、报告没写启动时刻时不带")
        expectEqual(bare.map { payload($0)["open_windows"] == nil && payload($0)["settings_page"] == nil && payload($0)["process"] != nil },
                    [true, true, true, true], "崩溃负载: 没有记录时不带这两个键")
        CrashOpenWindows.write(CrashOpenWindows.Note(started: launched, windows: [], settingsPage: "about"), pid: 6, in: notes)
        CrashOpenWindows.write(CrashOpenWindows.Note(started: launched, windows: ["settings", "某首歌"], settingsPage: "/Users/me"), pid: 7, in: notes)
        let none = attached(pid: 6, launch: "2025-12-22 00:41:22.7 +0800"), odd = attached(pid: 7, launch: "2025-12-22 00:41:22 +0800")
        expectEqual([none.openWindows, none.settingsPage.map { [$0] }, odd.openWindows, odd.settingsPage.map { [$0] }],
                    [[], nil, ["settings"], nil], "崩溃报告: 一扇没开是空数组,名单外的取值不带")
        let later = Date().addingTimeInterval(WindowFrameLimit.noteMaxAge + 60)
        CrashOpenWindows.write(CrashOpenWindows.Note(started: launched, windows: [], settingsPage: nil), pid: 66, in: notes)
        WindowFrameLimit.pruneNotes(in: notes, now: later, pid: 6)
        expectEqual((try? FileManager.default.contentsOfDirectory(atPath: notes.path)), ["6.windows.txt"], "记录: 本进程自己的那份过期也不删")
        WindowFrameLimit.pruneNotes(in: notes, now: later)
        expectEqual((try? FileManager.default.contentsOfDirectory(atPath: notes.path))?.count, 0, "记录: 过期的跟别的崩溃说明一起删")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let observer = sourceText("lyrimuse/Settings/OpenWindowsObserver.swift")
        let delegate = sourceText("lyrimuse/AppDelegate.swift")
        let willLaunch = sourceBody("func applicationWillFinishLaunching(_ notification: Notification)", in: delegate)
        expectEqual([sourceHas(willLaunch, "OpenWindowsObserver.start(notesDirectory: LogFiles.crashNotes)"),
                     sourceHas(sourceBody("MainThreadWatchdog.shared.setWindowProvider {", in: delegate), "OpenWindowsObserver.refresh()"),
                     sourceHas(sourceBody("static func start(notesDirectory: URL)", in: observer),
                               "SettingsPageSnapshot.shared.setOnChange { OpenWindowsRecorder.shared.setSettingsPage($0) }"),
                     sourceHas(sourceBody("static func openScene(_ identifier: String, open: () -> Void)", in: sourceText("lyrimuse/Settings/WindowActivation.swift")),
                               "OpenWindowsObserver.expect(identifier)\nprepareOpen(identifier)"),
                     sourceHas(sourceBody("static func presentSettings(fallback: () -> Void)", in: sourceText("lyrimuse/MenuBar/MenuBarSceneActions.swift")),
                               "OpenWindowsObserver.expect(\"settings\")")],
                    [true, true, true, true, true], "接线: 启动时开始记、看门狗兜底、换设置页跟着记、场景窗和设置窗开窗之前先记")
        expectEqual(["title", "frame", "screen"].filter { observer.contains("window.\($0)") }, [], "接线: 不读窗口标题、尺寸、屏幕")
    }

    do {
        print("\n== 遥测:每日活动记账 ==")
        // 用本进程自己的偏好域、带 pid 的键:另开 suite 会在 ~/Library/Preferences 留下一个文件。
        let key = "selftest.telemetryActivity.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let activity = TelemetryActivity(defaults: .standard, key: key)
        let day1 = Date(timeIntervalSince1970: 1_793_300_000)
        let day2 = day1.addingTimeInterval(86_400)
        let music = PlaybackPlayer.appleMusic.bundleIdentifier
        activity.notePlayer(bundleID: music, now: day1)
        activity.noteHang(now: day1)
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "关着时什么都不记")
        activity.isRecording = true
        activity.notePlayer(bundleID: music, now: day1)
        activity.notePlayer(bundleID: "com.example.Other", now: day1)
        activity.trustedBundleIDs = ["io.mpv"]
        activity.notePlayer(bundleID: "io.mpv", now: day1)
        activity.notePlayer(bundleID: music, now: day1)
        activity.noteHang(now: day1)
        activity.noteHang(now: day1)
        activity.notePlayer(bundleID: music, now: day2)
        let d1 = Telemetry.day(day1), d2 = Telemetry.day(day2)
        expectEqual(activity.completedDays(before: d2),
                    [TelemetryActivityDay(day: d1, playersPlayed: [PlaybackPlayer.appleMusic.rawValue, "other", "io.mpv"].sorted(), hangs: 2)],
                    "记账: 当天放过的播放器去重、卡顿计数")
        expectEqual(activity.completedDays(before: d1), [], "记账: 今天的不算完成")
        activity.remove(days: [d1])
        expectEqual(activity.completedDays(before: "9999-12-31").map(\.day), [d2], "记账: 发过的那天删掉")
        for i in 2..<7 { activity.noteHang(now: day1.addingTimeInterval(Double(i) * 86_400)) }
        expectEqual(activity.completedDays(before: "9999-12-31").count, TelemetryActivity.maxStoredDays, "记账: 最多留几天")
        activity.clear()
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "记账: 关掉遥测时清空")
        activity.trustedBundleIDs = ["com.apple.Safari"]
        activity.notePlayer(bundleID: MediaControlClient.safariMediaProcessBundleID, now: day1)
        activity.noteLyricsOffset(track: "s", bundleID: MediaControlClient.safariMediaProcessBundleID, songMs: 0, radio: false, userChanged: false,
                                  baseMs: 0, playerBase: false, now: day1)
        activity.noteHang(TelemetryHang(sinceLaunch: "<1m", sinceWake: nil, windows: [], thermal: "nominal"), now: day1)
        let safariDay = activity.completedDays(before: d2).first
        expectEqual([safariDay?.playersPlayed, safariDay.map { Array($0.lyricsOffsets.keys) }, safariDay?.hangDetails.map { $0.player ?? "-" }],
                    [["com.apple.Safari"], ["com.apple.Safari"], ["com.apple.Safari"]], "记账: Safari 放歌时播放器、偏移、卡顿带的播放器都记 Safari")
        activity.clear()
        activity.trustedBundleIDs = ["io.mpv"]

        activity.isRecording = false
        activity.noteAction(.shareCard, now: day1)
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "动作: 关着时不记")
        activity.isRecording = true
        activity.noteAction(.offsetAdjusted, now: day1)
        activity.noteAction(.offsetAdjusted, now: day1)
        activity.noteAction(.lyricsWindow, now: day1)
        expectEqual(activity.completedDays(before: d2).first?.actions, ["offset_adjusted": 2, "lyrics_window": 1],
                    "动作: 按天各自计次,没做过的不写")
        activity.clear()
        let old = #"[{"day":"2026-10-30","players_played":["apple_music"],"hangs":1}]"#
        expectEqual((try? JSONDecoder().decode([TelemetryActivityDay].self, from: Data(old.utf8)))?.first,
                    TelemetryActivityDay(day: "2026-10-30", playersPlayed: ["apple_music"], hangs: 1),
                    "动作: 旧版本存下的活动(没有 actions)照样读得出")

        activity.isRecording = false
        activity.noteLyricsResult(track: "a", result: .word, source: "qq", language: .zh, now: day1)
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "歌词结果: 关着时不记")
        activity.isRecording = true
        activity.noteLyricsResult(track: "a", result: .line, source: "netease", language: .zh, now: day1)
        activity.noteLyricsResult(track: "a", result: .line, source: "netease", language: .zh, now: day1)
        activity.noteLyricsResult(track: "b", result: .none, source: "kugou", language: nil, now: day1)
        activity.noteLyricsResult(track: "c", result: .word, source: "qq", language: .en, now: day1)
        var got = activity.completedDays(before: d2).first
        expectEqual(got?.lyrics, ["line": 1, "none": 1, "word": 1], "歌词结果: 同一首一天只算一次")
        expectEqual(got?.languages, ["zh": 1, "en": 1], "歌词结果: 没歌词的歌不记语言")
        expectEqual(got?.lyricSources, ["netease:line": 1, "qq:word": 1], "歌词来源: 按源和档计首数,没找到的不记源")
        activity.noteLyricsResult(track: "a", result: .word, source: "netease", language: .yue, now: day1)
        activity.noteLyricsResult(track: "b", result: .line, source: "kugou", language: .ja, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyrics, ["word": 2, "line": 1], "歌词结果: 结果变了挪到新的一档,不多算一首")
        expectEqual(got?.languages, ["yue": 1, "en": 1, "ja": 1], "歌词结果: 语言跟着挪")
        expectEqual(got?.lyricSources, ["netease:word": 1, "qq:word": 1, "kugou:line": 1], "歌词来源: 档变了跟着挪")
        activity.noteLyricsResult(track: "a", result: .word, source: "applemusic", language: .yue, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyrics, ["word": 2, "line": 1], "歌词来源: 只换了一份来源,档的首数不变")
        expectEqual(got?.lyricSources, ["applemusic:word": 1, "qq:word": 1, "kugou:line": 1], "歌词来源: 换了来源挪到新的源")
        activity.noteLyricsResult(track: "c", result: .instrumental, source: "qq", language: nil, now: day1)
        activity.noteLyricsResult(track: "d", result: .plain, source: "lrclib", language: .en, now: day1)
        activity.noteLyricsResult(track: "e", result: .line, source: "", language: .zh, now: day1)
        activity.noteLyricsResult(track: "f", result: .line, source: "musixmatch", language: .en, now: day1)
        activity.noteLyricsResult(track: "g", result: .line, source: TelemetryLyricSource.subtitles, language: .zh, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyricSources, ["applemusic:word": 1, "kugou:line": 1, "lrclib:plain": 1, "unknown:line": 1, "other:line": 1,
                                        "subtitles:line": 1],
                    "歌词来源: 纯音乐不记源、纯文本记一档、没记来源的记 unknown、认不出的记 other")
        expectEqual(got.map { $0.lyricSources.values.reduce(0, +) },
                    got.map { day in ["word", "line", "plain"].compactMap { day.lyrics[$0] }.reduce(0, +) },
                    "歌词来源: 各键之和等于逐字、逐行、纯文本三档之和")
        activity.noteLyricsResult(track: "a", result: .word, source: "netease", language: .yue, now: day2)
        expectEqual(activity.completedDays(before: "9999-12-31").last?.lyrics, ["word": 1], "歌词结果: 换天重新算")
        expectEqual(activity.completedDays(before: "9999-12-31").last?.lyricSources, ["netease:word": 1], "歌词来源: 换天重新算")
        activity.clear()
        activity.noteLyricsResult(track: "a", result: .word, source: "netease", language: .yue, now: day2)
        expectEqual(activity.completedDays(before: "9999-12-31").first?.lyrics, ["word": 1], "歌词结果: 清空后重新记")
        activity.clear()
        expectEqual([TelemetryLyricSource.tag(nil), TelemetryLyricSource.tag(""), TelemetryLyricSource.tag("qq"),
                     TelemetryLyricSource.tag("QQ")], ["unknown", "unknown", "qq", "other"], "歌词来源: 来源归一")
        expectEqual(TelemetryLyricsResult.allCases.map { TelemetryLyricSource.key(source: "qq", result: $0) },
                    ["qq:word", "qq:line", "qq:plain", nil, nil], "歌词来源: 纯音乐、没找到不出键")
        let local = TelemetryLyricSource.local, net = TelemetryLyricSource.net
        activity.noteLyricsResult(track: "a", result: .word, source: "kugou", origin: local, language: .zh, now: day1)
        activity.noteLyricsResult(track: "b", result: .word, source: "kugou", origin: net, language: .zh, now: day1)
        activity.noteLyricsResult(track: "c", result: .line, source: "qq", origin: nil, language: .zh, now: day1)
        activity.noteLyricsResult(track: "d", result: .line, source: "qq", origin: "cache", language: .zh, now: day1)
        activity.noteLyricsResult(track: "e", result: .none, source: "qq", origin: net, language: nil, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyricSources, ["kugou:word": 2, "kugou:word:local": 1, "kugou:word:net": 1, "qq:line": 2],
                    "歌词来源: 本机 / 联网另记一笔,不知道从哪来的、没找到的不记")
        activity.noteLyricsResult(track: "a", result: .word, source: "kugou", origin: net, language: .zh, now: day1)
        activity.noteLyricsResult(track: "b", result: .line, source: "kugou", origin: nil, language: .zh, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyricSources, ["kugou:word": 1, "kugou:word:net": 1, "kugou:line": 1, "qq:line": 2],
                    "歌词来源: 来处或档变了,本机 / 联网那一笔跟着挪,不多算")
        expectEqual(got.map { day in TelemetryLyricSource.tags.flatMap { s in TelemetryLyricSource.results.map { r in
                        (day.lyricSources["\(s):\(r.rawValue):local"] ?? 0) + (day.lyricSources["\(s):\(r.rawValue):net"] ?? 0)
                            <= (day.lyricSources["\(s):\(r.rawValue)"] ?? 0) } }.allSatisfy { $0 } }, true,
                    "歌词来源: 本机加联网不超过这一档的首数")
        activity.clear()

        // 没找到的原因:从引擎条目的原文一路走到活动里的计数,三种各一首,外加判不出的老条目。
        func miss(_ json: String) -> TelemetryLyricsMiss? {
            guard let entry = try? JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8)) else { return nil }
            return MainActor.assumeIsolated {
                EnrichCacheReader.makeLyrics(entry, lyrics: "", tr: "", roma: "", yrc: "", plain: "", bg: "").missReason
            }
        }
        let noReply = miss(#"{"ts":1,"netease_url":"https://music.163.com/song?id=1","lyrics_decision":{"sources_reached":false}}"#)
        let listed = miss(#"{"ts":1,"netease_url":"https://music.163.com/song?id=1","lyrics_decision":{"sources_reached":true,"sources_responded":["netease"]}}"#)
        let notFound = miss(#"{"ts":1,"qq_music_url":"https://y.qq.com/n/ryqq/search?w=a","lyrics_decision":{"sources_reached":true}}"#)
        let unknown = miss(#"{"ts":1,"lyrics_decision":{"sources_skipped":["qq"]}}"#)
        expectEqual([noReply, listed, notFound, unknown], [.noReply, .listed, .notFound, nil],
                    "没找到的原因: 没有源应答排在收录前面;各源都答了没有这首算没找到、不算没应答;老判决说不清就不猜")
        expectEqual([miss(#"{"ts":1,"lyrics_decision":{"sources_responded":["soda"]}}"#), miss(#"{"ts":1,"lyrics_decision":{"sources_responded":[]}}"#),
                     miss(#"{"ts":1}"#), miss(#"{"ts":1,"lyrics":"[00:01.00]a","lyrics_decision":{"sources_reached":true}}"#)], [.notFound, nil, nil, nil],
                    "没找到的原因: 老判决里有源给过候选就是应答过;没有判决、有歌词的没有原因")
        for (track, reason) in [("a", noReply), ("b", listed), ("c", notFound), ("d", unknown)] {
            activity.noteLyricsResult(track: track, result: .none, source: nil, miss: reason, language: nil, now: day1)
        }
        activity.noteLyricsResult(track: "e", result: .word, source: "qq", miss: .notFound, language: .zh, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyrics, ["none": 4, "none:no_reply": 1, "none:listed": 1, "none:not_found": 1, "word": 1],
                    "没找到的原因: 另记一笔,none 照旧是全部没找到的首数,判不出的只记 none,有歌词的不记")
        expectEqual(got.map { TelemetryLyricsResult.songCount($0.lyrics) }, 5, "没找到的原因: 算放了几首时不重复加")
        activity.noteLyricsResult(track: "a", result: .none, source: nil, miss: .notFound, language: nil, now: day1)
        activity.noteLyricsResult(track: "c", result: .line, source: "qq", language: .zh, now: day1)
        got = activity.completedDays(before: d2).first
        expectEqual(got?.lyrics, ["none": 3, "none:listed": 1, "none:not_found": 1, "word": 1, "line": 1],
                    "没找到的原因: 原因变了、后来找到了,那一笔跟着挪")
        activity.clear()
        expectEqual([TelemetryLyricSource.originKey(source: "kugou", result: .word, origin: local),
                     TelemetryLyricSource.originKey(source: nil, result: .line, origin: net),
                     TelemetryLyricSource.originKey(source: "qq", result: .instrumental, origin: local),
                     TelemetryLyricSource.originKey(source: "qq", result: .word, origin: "")],
                    ["kugou:word:local", "unknown:line:net", nil, nil], "歌词来源: 本机 / 联网键的写法,纯音乐和不知道的不出键")

        // 歌词时间轴偏移:按播放器、每首按最后的值记一笔,手调和沿用分开,基准每个播放器一份。
        let O = TelemetryLyricsOffset.self
        expectEqual([0, 299, -300, 999, 1000, -2999, 3000, 12_000].map { O.magnitude(ms: $0) },
                    ["lt0.3", "lt0.3", "0.3-1", "0.3-1", "1-3", "1-3", "gt3", "gt3"], "偏移: 幅度分档的边界")
        expectEqual([O.key(kind: "manual", ms: 0), O.key(kind: "manual", ms: 200), O.key(kind: "auto", ms: -1500)],
                    [nil, "manual:earlier:lt0.3", "auto:later:1-3"], "偏移: 正数是歌词提前(earlier),0 不出键")
        expectEqual([O.songKey(firstMs: 0, currentMs: 600, touched: true, radio: false),
                     O.songKey(firstMs: 600, currentMs: 600, touched: true, radio: false),
                     O.songKey(firstMs: 600, currentMs: 600, touched: false, radio: false),
                     O.songKey(firstMs: 600, currentMs: 0, touched: true, radio: false),
                     O.songKey(firstMs: 0, currentMs: -400, touched: false, radio: true)],
                    ["manual:earlier:0.3-1", "auto:earlier:0.3-1", "auto:earlier:0.3-1", nil, "radio:later:0.3-1"],
                    "偏移: 手调后跟当天第一次见到的一样按沿用记,调回 0 不记,电台单独一类")
        expectEqual(O.keys.count, 1 + O.kinds.count * O.directions.count * O.magnitudes.count, "偏移: 键名单 = songs + 类 × 方向 × 幅度")
        let kugou = PlaybackPlayer.kugou.bundleIdentifier
        func noteOffset(_ track: String, _ ms: Int, user: Bool = false, base: Int = 0, playerBase: Bool = false, radio: Bool = false,
                        bundleID: String? = kugou, at: Date = day1) {
            activity.noteLyricsOffset(track: track, bundleID: bundleID, songMs: ms, radio: radio, userChanged: user, baseMs: base,
                                      playerBase: playerBase, now: at)
        }
        activity.isRecording = false
        noteOffset("a", 200, user: true)
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "偏移: 关着时不记")
        activity.isRecording = true
        noteOffset("a", 0)
        noteOffset("a", 0)
        noteOffset("b", 400)
        expectEqual(activity.completedDays(before: d2).first?.lyricsOffsets, ["kugou_music": ["songs": 2, "auto:earlier:0.3-1": 1]],
                    "偏移: 每首第一次见到算一首,沿用之前存下的值记 auto,0 不记")
        for _ in 0..<5 { noteOffset("a", 200, user: true) }
        noteOffset("a", 1200, user: true)
        noteOffset("b", 600, user: true)
        noteOffset("b", 400, user: true)
        expectEqual(activity.completedDays(before: d2).first?.lyricsOffsets,
                    ["kugou_music": ["songs": 2, "manual:earlier:1-3": 1, "auto:earlier:0.3-1": 1]],
                    "偏移: 同一首反复调只按最后的值算一笔;调完又回到原值的按沿用算")
        noteOffset("a", 0, user: true)
        noteOffset("c", -1500, user: true)
        noteOffset("c", 300)
        expectEqual(activity.completedDays(before: d2).first?.lyricsOffsets,
                    ["kugou_music": ["songs": 3, "auto:earlier:0.3-1": 1, "manual:earlier:0.3-1": 1]],
                    "偏移: 调回 0 撤掉;手调过的歌后来值又变了(换了歌词)照样按最后的值记手调")
        noteOffset("d", 0, base: -800, playerBase: true)
        noteOffset("e", 0, base: -1200, playerBase: true)
        noteOffset("f", 0, base: 500, bundleID: PlaybackPlayer.spotify.bundleIdentifier)
        noteOffset("g", 0, radio: true, bundleID: music)
        noteOffset("g", 3500, user: true, radio: true, bundleID: music)
        var offsets = activity.completedDays(before: d2).first?.lyricsOffsets
        expectEqual(offsets?["kugou_music"], ["songs": 5, "auto:earlier:0.3-1": 1, "manual:earlier:0.3-1": 1, "player_base:later:1-3": 1],
                    "偏移: 基准每个播放器只留最后那一档,单独设的记 player_base")
        expectEqual([offsets?["spotify"], offsets?["apple_music"]],
                    [["songs": 1, "global_base:earlier:0.3-1": 1], ["songs": 1, "radio:earlier:gt3": 1]],
                    "偏移: 跟随「全部播放器」的记 global_base;电台那一层单独一类")
        noteOffset("h", 0, bundleID: "com.example.Unknown")
        noteOffset("i", 0, bundleID: "io.mpv")
        noteOffset("j", 0, bundleID: nil)
        offsets = activity.completedDays(before: d2).first?.lyricsOffsets
        expectEqual([offsets?["other"], offsets?["io.mpv"]], [["songs": 1], ["songs": 1]], "偏移: 播放器标签同 players_played,没有身份的不记")
        for (i, id) in ["com.a.one", "com.a.two", "com.a.three"].enumerated() {
            activity.trustedBundleIDs = ["io.mpv", id]
            noteOffset("k\(i)", 0, bundleID: id)
        }
        expectEqual(activity.completedDays(before: d2).first?.lyricsOffsets.count, O.maxPlayers, "偏移: 每天最多记几个播放器")
        activity.trustedBundleIDs = ["io.mpv"]
        noteOffset("a", 0, at: day2)
        expectEqual(activity.completedDays(before: "9999-12-31").last?.lyricsOffsets, ["kugou_music": ["songs": 1]], "偏移: 换天重新算")
        let offsetJSON = (try? JSONEncoder().encode(activity.completedDays(before: "9999-12-31").last)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(offsetJSON.contains(#""lyrics_offsets":{"kugou_music":{"songs":1}}"#), true, "偏移: 负载键名 lyrics_offsets")
        activity.clear()
        noteOffset("a", 400, at: day2)
        expectEqual(activity.completedDays(before: "9999-12-31").first?.lyricsOffsets, ["kugou_music": ["songs": 1, "auto:earlier:0.3-1": 1]],
                    "偏移: 清空后内存里的记录一起清,同一首重新算")
        activity.clear()

        // 歌词写回:手动的 App 记,自动的引擎记在状态文件里、发心跳时并进来。
        let W = TelemetryLyricsWriteback.self
        expectEqual(W.keys.count, W.outcomes.count + W.reasonOutcomes.count * W.reasons.count, "写回: 键名单 = 结论 + (跳过 / 失败) × 原因")
        expectEqual([W.key("skipped", reason: "cloud_location"), W.key("failed", reason: "made_up"), W.key("failed", reason: nil)],
                    ["skipped:cloud_location", "failed:unknown", "failed:unknown"], "写回: 名单外的原因记 unknown")
        expectEqual([W.manualKeys(path: "/a.mp3", probeError: "not_writable"), W.manualKeys(path: "/a.mp3", writeError: "audio_mismatch"),
                     W.manualKeys(path: "/a.mp3"), W.manualKeys(path: "/a.mp3", replacedForeign: true, plainText: true)],
                    [["skipped:not_writable"], ["failed:audio_mismatch"], ["written"], ["overwritten", "plain_text"]],
                    "写回: 手动时点了之后查文件没过记跳过、写的时候失败记失败、换掉别的软件写的记覆盖,Apple Music 另记只写文字")
        expectEqual([W.manualKeys(path: "/a.M4P", probeError: "unsupported_format"), W.manualKeys(path: "/a.flac", probeError: "unsupported_tag"),
                     W.manualKeys(path: "/a.flac", writeError: "unsupported_tag"), W.manualKeys(path: "/歌.秘密", probeError: "unsupported_format"),
                     W.manualKeys(path: "/没有后缀", probeError: "unsupported_format"), W.manualKeys(path: "/a.movpkg/", probeError: "unsupported_format")],
                    [["skipped:unsupported_format", "skipped:unsupported_format:m4p"], ["skipped:unsupported_tag", "skipped:unsupported_tag:flac"],
                     ["failed:unsupported_tag", "failed:unsupported_tag:flac"], ["skipped:unsupported_format", "skipped:unsupported_format:other"],
                     ["skipped:unsupported_format", "skipped:unsupported_format:none"], ["skipped:unsupported_format", "skipped:unsupported_format:movpkg"]],
                    "写回: 格式不支持、标签写不了另记一笔后缀,名单外记 other、没有后缀记 none")
        let linkDir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-wb-format-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: linkDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: linkDir.appendingPathComponent("real.m4p").path, contents: Data())
        try? FileManager.default.createSymbolicLink(at: linkDir.appendingPathComponent("alias.mp3"),
                                                    withDestinationURL: linkDir.appendingPathComponent("real.m4p"))
        expectEqual(W.manualKeys(path: linkDir.appendingPathComponent("alias.mp3").path, probeError: "unsupported_format").last,
                    "skipped:unsupported_format:m4p", "写回: 软链接按它指向的文件的后缀记")
        try? FileManager.default.removeItem(at: linkDir)
        expectEqual([Set(W.formats).count == W.formats.count, LyricsWriteback.supportedExtensions.isSubset(of: W.formats),
                     PlayerTitleSplit.audioExtensions.isSubset(of: W.formats), VLCPlayerInfo.videoExtensions.isSubset(of: W.formats),
                     VLCPlayerInfo.mp4FamilyExtensions.isSubset(of: W.formats), PinePlayerInfo.videoExtensions.isSubset(of: W.formats),
                     ReampStreamSession.otherMediaExtensions.isSubset(of: W.formats)],
                    Array(repeating: true, count: 7), "写回: 后缀名单不重复,盖住写回支持的和各播放器认文件时用的扩展名")
        activity.isRecording = false
        activity.noteManualWriteback(W.manualKeys(path: "/a.mp3"), now: day1)
        expectEqual(activity.completedDays(before: "9999-12-31"), [], "写回: 关着时不记")
        activity.isRecording = true
        activity.noteManualWriteback(W.manualKeys(path: "/a.mp3"), now: day1)
        activity.noteManualWriteback(W.manualKeys(path: "/a.mp3", replacedForeign: true, plainText: true), now: day1)
        activity.noteManualWriteback(W.manualKeys(path: "/a.mp3", writeError: "io"), now: day1)
        activity.noteManualWriteback(W.manualKeys(path: "/a.wav", probeError: "unsupported_tag"), now: day1)
        activity.noteManualWriteback(["made_up", "skipped:unsupported_format:made_up"], now: day1)
        activity.noteManualWriteback(W.manualKeys(path: "/a.mp3"), now: day2)
        let wbDays = activity.completedDays(before: "9999-12-31")
        expectEqual(wbDays.map(\.writeback), [["manual": ["written": 1, "overwritten": 1, "plain_text": 1, "failed:io": 1,
                                                           "skipped:unsupported_tag": 1, "skipped:unsupported_tag:wav": 1]],
                                               ["manual": ["written": 1]]], "写回: 手动的按天记进 manual,名单外的键不记")
        let wbJSON = (try? JSONEncoder().encode(wbDays.last)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(wbJSON.contains(#""writeback":{"manual":{"written":1}}"#), true, "写回: 负载键名 writeback")
        activity.clear()
        let sampleURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../shared/testdata/lyrics-writeback-stats/sample.json")
        let sample = W.engineDays(from: try? Data(contentsOf: sampleURL))
        expectEqual(sample, ["2026-12-07": ["written": 1, "plain_text": 1, "skipped:foreign": 1], "2026-12-08": ["failed:io": 1, "skipped:unsupported_format": 1, "skipped:unsupported_format:m4p": 1]],
                    "写回: 读得出引擎状态文件的样例(引擎 TestAutoWritebackStatsFileShape 写出同一份)")
        let messy = #"{"days":{"2026-12-05":{"written":2,"bogus":3,"failed:io":-1,"skipped:foreign":"1","skipped:unsupported_format:secret":1},"12-05":{"written":1},"2026-12-06":{}}}"#
        expectEqual([W.engineDays(from: Data(messy.utf8)), W.engineDays(from: Data("not json".utf8)), W.engineDays(from: nil)],
                    [["2026-12-05": ["written": 2]], [:], [:]], "写回: 引擎文件里名单外的键、非正整数、不像日期的天丢掉,坏文件为空")
        let engineCounts = ["2026-12-04": ["written": 4], "2026-12-05": ["written": 5], "2026-12-06": ["skipped:foreign": 6],
                            "2026-12-07": ["failed:io": 7], "2026-12-08": ["written": 8]]
        let merged = W.merging(engine: engineCounts, into: [TelemetryActivityDay(day: "2026-12-06", hangs: 1),
                                                             TelemetryActivityDay(day: "2026-12-07", writeback: ["manual": ["written": 1]])],
                               today: "2026-12-08", notBefore: "2026-12-05")
        expectEqual(merged.map(\.day), ["2026-12-05", "2026-12-06", "2026-12-07"],
                    "写回: 并进今天之前、不早于上次发心跳 / 打开遥测那天的,另加的天跟活动一起最多留 3 天")
        expectEqual(merged.map(\.writeback), [["auto": ["written": 5]], ["auto": ["skipped:foreign": 6]],
                                               ["manual": ["written": 1], "auto": ["failed:io": 7]]],
                    "写回: 有活动的那天填进 auto、手动的那份不动,没有活动的那天另加一天只带这一项")
        expectEqual(merged[1].hangs, 1, "写回: 并进来不动那天别的活动")
        expectEqual(W.merging(engine: engineCounts, into: [], today: "2026-12-08", notBefore: nil).map(\.day),
                    ["2026-12-05", "2026-12-06", "2026-12-07"], "写回: 没发过心跳时取今天之前最近 3 天")
        let oldDay = #"[{"day":"2026-11-15","lyrics":{"word":1},"languages":{"zh":1}}]"#
        expectEqual((try? JSONDecoder().decode([TelemetryActivityDay].self, from: Data(oldDay.utf8)))?.first?.lyricSources, [:],
                    "歌词来源: 旧版本存下的活动(没有 lyric_sources)照样读得出")
        expectEqual(LyricsKind.allCases.map { TelemetryLyricsResult($0).rawValue },
                    ["word", "line", "plain", "instrumental", "none"], "歌词结果: 跟 LyricsKind 一一对应")

        activity.isRecording = true
        activity.noteHang(now: day1)
        activity.waitForPendingWrites()
        expectEqual(TelemetryActivity(defaults: .standard, key: key).completedDays(before: "9999-12-31").map(\.hangs), [1],
                    "写盘: 写盘在后台队列,落地后新实例读得回")
        activity.clear()
        // 旧进程记下的卡顿由升级后的新进程补报:版本、主程序 UUID 是记的那一刻定下的,补报时原样带上,不换成发心跳那个进程的。
        let recordedUUID = "E2E85D72-A0CA-3B0D-B4B5-4DD629A00248"
        activity.noteHang(TelemetryHang(sinceLaunch: "<1m", sinceWake: nil, windows: [], thermal: "nominal",
                                        appVersion: "1.13.0", binaryUUID: recordedUUID), now: day1)
        activity.waitForPendingWrites()
        let replayed = TelemetryActivity(defaults: .standard, key: key).completedDays(before: "9999-12-31")
        let replayHeartbeat = TelemetryHeartbeat(installID: "i", day: Telemetry.day(day2),
                                                 env: TelemetryEnvironment(appVersion: "1.15.0", build: "1.15.0.1", osVersion: "27.0",
                                                                           arch: "arm64", uiLanguage: "zh-Hans", systemLanguage: "zh-Hans"),
                                                 features: TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart",
                                                                             lyricsSourcesOff: [], translation: false, romanization: false,
                                                                             machineTranslation: false, accounts: [], trustedPlayers: [],
                                                                             webPlatforms: [], showInDock: false, launchAtLogin: false,
                                                                             betaUpdates: false),
                                                 activity: replayed)
        let replayJSON = (try? JSONEncoder().encode(replayHeartbeat)).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let replayDetail = ((replayJSON?["activity"] as? [[String: Any]])?.first?["hang_details"] as? [[String: Any]])?.first
        expectEqual([replayDetail?["app_version"] as? String, replayDetail?["binary_uuid"] as? String,
                     (replayJSON?["env"] as? [String: Any])?["app_version"] as? String],
                    ["1.13.0", recordedUUID, "1.15.0"],
                    "补报: 新进程发的心跳里,卡顿概况带记卡顿时的版本和主程序 UUID,不是发心跳时的")
        activity.clear()
        activity.waitForPendingWrites()
        expectEqual(UserDefaults.standard.data(forKey: key) == nil, true, "写盘: 清空也落到磁盘")
        let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Telemetry/TelemetryActivity.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceCount(src, "defaults.set(") == 1 && sourceCount(src, "defaults.removeObject(") == 1
                    && sourceHas(sourceBody("private func enqueueWrite(", in: src), "writeQueue.async {")
                    && sourceHas(sourceBody("private func store(", in: src), "enqueueWrite(")
                    && sourceHas(sourceBody("private func storeTallies(", in: src), "enqueueWrite("), true,
                    "写盘: 只在 writeQueue 里写 UserDefaults,不持锁写(持锁写会跟主线程互相等死)")
    }

    do {
        print("\n== 遥测:系统日期往前 / 往回调、计数封顶、清除所有设置 ==")
        let clock = Clock()
        let base = clock.now
        func at(_ offset: Int) -> Date { base.addingTimeInterval(Double(offset) * 86_400) }
        func day(_ offset: Int) -> String { Telemetry.day(at(offset)) }
        let key = "selftest.telemetryActivityClock.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let activity = TelemetryActivity(defaults: .standard, key: key, clock: { clock.now })
        func days() -> [String] { activity.completedDays(before: "9999-12-31").map(\.day) }
        activity.isRecording = true
        activity.noteHang(now: at(0))
        activity.noteHang(now: at(1))
        activity.noteHang(now: at(3))
        expectEqual(days(), [day(0), day(1)], "往前调: 明天的照记(换时区),晚一天以上的不记")
        clock.now = at(5)
        activity.noteHang(now: at(5))
        expectEqual(days(), [day(0), day(1), day(5)], "往前调: 系统日期就在那天时照记")
        clock.now = base
        activity.noteAction(.shareCard, now: at(0))
        expectEqual(days(), [day(0), day(1)], "往前调: 日期改回来后,比今天晚一天以上的那天丢掉,不一直占名额")

        activity.clear()
        activity.sentBefore = day(1)
        activity.noteHang(now: at(0))
        activity.noteAction(.shareCard, now: at(0))
        activity.noteLyricsResult(track: "a", result: .word, source: "qq", language: .zh, now: at(0))
        activity.noteLayoutLimit(window: nil, windowClass: "NSWindow", pass: "layout", now: at(0))
        expectEqual(days(), [], "往回调: 早于上次发心跳那天的日子不再记(已随心跳发出)")
        activity.noteHang(now: at(1))
        expectEqual(days(), [day(1)], "往回调: 发心跳那天本身照记(那条心跳只带它之前的日子)")
        activity.sentBefore = nil
        activity.noteHang(now: at(0))
        activity.sentBefore = day(1)
        expectEqual(activity.completedDays(before: day(2)).map(\.day), [day(1)], "往回调: 存着的更早日子不再随心跳发出")
        activity.noteHang(now: at(1))
        activity.waitForPendingWrites()
        expectEqual(TelemetryActivity(defaults: .standard, key: key).completedDays(before: "9999-12-31").map(\.day), [day(1)],
                    "往回调: 存着的更早日子下一次写盘时丢掉")
        activity.sentBefore = nil
        activity.clear()

        let cap = TelemetryActivity.maxCount
        let capKey = "selftest.telemetryActivityCap.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: capKey) }
        let sourceKey = TelemetryLyricSource.key(source: "qq", result: .word) ?? ""
        let full = TelemetryActivityDay(day: day(0), hangs: cap, throttledHangs: cap,
                                        actions: [TelemetryAction.shareCard.rawValue: cap],
                                        lyrics: [TelemetryLyricsResult.word.rawValue: cap],
                                        languages: [TelemetrySongLanguage.zh.rawValue: cap], lyricSources: [sourceKey: cap],
                                        layoutLimits: [TelemetryLayoutLimit(window: nil, windowClass: "NSWindow", pass: "layout", count: cap)])
        UserDefaults.standard.set(try? JSONEncoder().encode([full]), forKey: capKey)
        let capped = TelemetryActivity(defaults: .standard, key: capKey, clock: { base })
        capped.isRecording = true
        capped.noteHang(TelemetryHang(sinceLaunch: "0-1m", sinceWake: nil, windows: [], thermal: "nominal", throttled: ["locked"]),
                        now: base)
        capped.noteAction(.shareCard, now: base)
        capped.noteLyricsResult(track: "a", result: .word, source: "qq", language: .zh, now: base)
        capped.noteLayoutLimit(window: nil, windowClass: "NSWindow", pass: "layout", now: base)
        let got = capped.completedDays(before: "9999-12-31").first
        expectEqual([got?.hangs, got?.throttledHangs, got?.actions[TelemetryAction.shareCard.rawValue],
                     got?.lyrics[TelemetryLyricsResult.word.rawValue], got?.languages[TelemetrySongLanguage.zh.rawValue],
                     got?.lyricSources[sourceKey], got?.layoutLimits.first?.count],
                    Array(repeating: cap, count: 7), "封顶: 每天各项计数到 Worker 收的上限为止,超了 Worker 判这一项不合法")
        capped.clear()
        capped.waitForPendingWrites()

        let resetKey = "selftest.telemetryActivityReset.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: resetKey) }
        let reset = TelemetryActivity(defaults: .standard, key: resetKey)
        reset.isRecording = true
        reset.noteHang(now: base)
        reset.noteLayoutLimit(window: nil, windowClass: "NSWindow", pass: "layout", now: base)
        reset.noteLayoutLimit(window: nil, windowClass: "NSWindow", pass: "layout", now: base)
        // 清除所有设置的顺序:停记 → 删偏好键 → clear();删键之后、重启之前的记账不落下。
        reset.isRecording = false
        UserDefaults.standard.removeObject(forKey: resetKey)
        reset.noteHang(now: base)
        reset.clear()
        reset.noteAction(.shareCard, now: base)
        reset.waitForPendingWrites()
        expectEqual(UserDefaults.standard.data(forKey: resetKey) == nil && reset.completedDays(before: "9999-12-31").isEmpty
                    && TelemetryActivity(defaults: .standard, key: resetKey).completedDays(before: "9999-12-31").isEmpty, true,
                    "清除所有设置: 停记、删键、清空之后,排着的延后写盘和之后的记账都不把清除前的活动写回")
    }

    do {
        print("\n== 遥测:崩溃报告的发送记账 ==")
        let statuses: [Int?] = [200, 204, 400, 413, 401, 403, 404, 408, 422, 429, 500, 502, 503, 504, nil]
        expectEqual(statuses.map { TelemetryCrashLedger.outcome(status: $0) },
                    [.accepted, .accepted, .rejected, .rejected, .later, .later, .later, .later, .later, .later,
                     .serverError, .serverError, .later, .serverError, .later],
                    "崩溃: 只有 Worker 回的 400(负载不合格)/ 413(过大)算这一份不合格;网关的 4xx、限流、连不上下次再发")
        let today = "2026-11-19"
        func round(_ ledger: TelemetryCrashLedger, _ ids: [String], _ server: Server, on day: String = "2026-11-19") -> (ledger: TelemetryCrashLedger, saved: TelemetryCrashLedger?) {
            let box = Round(ledger)
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await box.ledger.send(ids.map { (id: $0, report: $0) }, today: day,
                                      post: { server.post($0) }, save: { box.saved = $0 })
                done.signal()
            }
            done.wait()
            return (box.ledger, box.saved)
        }

        let broken = Server { id, _ in id == "a" ? 500 : 200 }
        var r = round(TelemetryCrashLedger(), ["a", "b", "c"], broken)
        expectEqual([broken.posted, r.ledger.sent] as [[String]], [["a"], []], "崩溃: 服务器出错停下,不发后面的")
        expectEqual([r.ledger.failingID == "a", r.ledger.failures == 1, r.saved == r.ledger], [true, true, true],
                    "崩溃: 服务器出错记一次,当场存下")
        r = round(r.ledger, ["a", "b", "c"], broken)
        expectEqual([broken.posted == ["a", "a"], r.ledger.failures == 2, r.ledger.sent.isEmpty], [true, true, true],
                    "崩溃: 连着第二次还挡着")
        r = round(r.ledger, ["a", "b", "c"], broken)
        expectEqual(broken.posted, ["a", "a", "a", "b", "c"], "崩溃: 同一份连着 3 次服务器出错就跳过,接着发后面的")
        expectEqual([r.ledger.sent == ["a", "b", "c"], r.ledger.failingID == nil, r.ledger.sentCount(on: today) == 2,
                     r.saved == r.ledger], [true, true, true, true], "崩溃: 跳过的记为发过、不算当天条数")

        for status in [nil, 429, 503, 401, 403, 404, 408] as [Int?] {
            let flaky = Server { _, _ in status }
            let start = TelemetryCrashLedger(failingID: "a", failures: 2)
            let out = round(start, ["a", "b"], flaky)
            expectEqual([flaky.posted == ["a"], out.ledger == start, out.saved == nil], [true, true, true],
                        "崩溃: \(status.map(String.init) ?? "连不上") 停下等下次,不记为发过、不算服务器出错")
        }
        let rejects = Server { id, _ in id == "a" ? 400 : (id == "b" ? 413 : 200) }
        r = round(TelemetryCrashLedger(failingID: "a", failures: 2), ["a", "b", "c"], rejects)
        expectEqual([rejects.posted == ["a", "b", "c"], r.ledger.sent == ["a", "b", "c"], r.ledger.sentCount(on: today) == 1,
                     r.ledger.failingID == nil], [true, true, true, true], "崩溃: 400 / 413 记为发过、接着发下一份,不算当天条数")
        let other = Server { _, _ in 500 }
        r = round(TelemetryCrashLedger(failingID: "x", failures: 2), ["a"], other)
        expectEqual([r.ledger.failingID == "a", r.ledger.failures == 1, r.ledger.sent.isEmpty], [true, true, true],
                    "崩溃: 排在最前面的换了一份,从头计次")

        let ok = Server { _, _ in 200 }
        let ids = (0..<(Telemetry.maxCrashesPerDay + 2)).map { "r\($0)" }
        r = round(TelemetryCrashLedger(sentDay: today, sentOnDay: Telemetry.maxCrashesPerDay - 1), ids, ok)
        expectEqual([ok.posted == ["r0"], r.ledger.sentCount(on: today) == Telemetry.maxCrashesPerDay], [true, true],
                    "崩溃: 每天最多发 maxCrashesPerDay 条")
        let nextDay = Server { _, _ in 200 }
        r = round(r.ledger, Array(ids.dropFirst()), nextDay, on: "2026-11-20")
        expectEqual([nextDay.posted.count == Telemetry.maxCrashesPerDay, r.ledger.sentCount(on: "2026-11-20") == Telemetry.maxCrashesPerDay],
                    [true, true], "崩溃: 换天重新计条数")
        let skip = Server { _, _ in 200 }
        _ = round(TelemetryCrashLedger(sent: ["a"]), ["a", "b"], skip)
        expectEqual(skip.posted, ["b"], "崩溃: 发过的不再发")

        let keys = TelemetryCrashLedger.Keys(sent: "selftest.crashSent.\(getpid())", sentDay: "selftest.crashDay.\(getpid())",
                          serverFailures: "selftest.crashFailures.\(getpid())")
        defer { [keys.sent, keys.sentDay, keys.serverFailures].forEach { UserDefaults.standard.removeObject(forKey: $0) } }
        let stored = TelemetryCrashLedger(sent: ["a", "b"], sentDay: today, sentOnDay: 2, failingID: "c", failures: 2)
        stored.save(to: .standard, keys: keys)
        expectEqual(TelemetryCrashLedger.load(from: .standard, keys: keys), stored, "崩溃: 记账存进偏好、读得回")
        TelemetryCrashLedger(sent: ["a"], sentDay: today, sentOnDay: 1).save(to: .standard, keys: keys)
        expectEqual([UserDefaults.standard.string(forKey: keys.serverFailures) == nil,
                     UserDefaults.standard.string(forKey: keys.sentDay) == "\(today)|1"], [true, true],
                    "崩溃: 不再挡着时删掉计次键;当天条数沿用旧版的「日期|条数」写法")
        var many = TelemetryCrashLedger()
        for i in 0..<(Telemetry.sentCrashMemory + 5) { many = round(many, ["m\(i)"], Server { _, _ in 400 }).ledger }
        expectEqual([many.sent.count == Telemetry.sentCrashMemory, many.sent.last == "m\(Telemetry.sentCrashMemory + 4)"], [true, true],
                    "崩溃: 发过的最多记 sentCrashMemory 条")
    }

    do {
        print("\n== 遥测:卡顿概况 ==")
        expectEqual([5.2, 9.9, 10, 29.9, 30, 400].map { H.durationBucket(seconds: $0) },
                    ["5-10s", "5-10s", "10-30s", "10-30s", "30s+", "30s+"], "分档: 卡了多久")
        expectEqual([0, 59, 60, 599, 600, 3599, 3600, 21_599, 21_600].map { H.elapsedBucket(seconds: $0) },
                    ["<1m", "<1m", "1-10m", "1-10m", "10-60m", "10-60m", "1-6h", "1-6h", "6h+"], "分档: 启动 / 唤醒后多久")
        expectEqual(Set(([5, 15, 60] as [TimeInterval]).map { H.durationBucket(seconds: $0) } + [H.unrecovered]), Set(H.durationBuckets),
                    "分档: 时长取值都在名单里")
        expectEqual([ProcessInfo.ThermalState.nominal, .fair, .serious, .critical].map(H.thermalTag), H.thermalStates, "温度状态")
        expectEqual(H.windowTags(identifiers: ["com_apple_SwiftUI_Settings_window", "lyrics-manager-AppWindow-1", "lyrics-window-AppWindow-1",
                                               "lyrics-window-AppWindow-2", "menubar-center-lyrics", "menubar-panel", ""]),
                    ["lyrics-manager", "lyrics-window", "menubar-panel", "settings"], "窗口: 按场景 id 认、去重排序,认不出的不报")
        expectEqual(H.windowTag(identifier: "x-menubar-panel-y"), nil, "窗口: 菜单栏面板只认 App 给的那个标签")

        let sample = """
        Analysis of sampling lyrimuse (pid 123) every 1 millisecond
        Call graph:
            1542 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 1542 start  (in dyld) + 6688  [0x18204be88]
            +   1542 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]
            +     1542 -[NSApplication run]  (in AppKit) + 396  [0x186a8290c]
            +       1500 ???  (in lyrimuse)  load address 0x10022c000 + 0x1a2b  [0x10022da2b]
            +       ! 1500 ???  (in lyrimuse)  load address 0x10022c000 + 0x3c4d  [0x10022fc4d]
            +       !   1500 closure #1 in Foo.bar()  (in lyrimuse) + 24  [0x100230000]
            +       !     1500 _pthread_mutex_firstfit_lock_wait  (in libsystem_pthread.dylib) + 84  [0x1823aa3c0]
            +       !       1500 __psynch_mutexwait  (in libsystem_kernel.dylib) + 8  [0x18236c5e8]
            +       !       12 __psynch_cvwait  (in libsystem_kernel.dylib) + 8  [0x18236d000]
            +       42 ???  (in lyrimuse)  load address 0x10022c000 + 0x5e6f  [0x100231e6f]
            +         42 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x182365c34]
            1542 Thread_2   DispatchQueue_9: lyrimuse.playback.artwork  (serial)
            + 1542 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
        """
        let stack = H.mainThreadStack(fromSample: sample, executable: "lyrimuse")
        expectEqual(stack.map { $0.symbol ?? "+\($0.offset ?? -1)" },
                    ["__psynch_mutexwait", "_pthread_mutex_firstfit_lock_wait", "closure #1 in Foo.bar()", "+15437", "+6699", "+9410120"],
                    "采样: 走最重的那条路径,最深三帧接最深的三个自家帧,自家帧没符号时报偏移")
        expectEqual(stack.map(\.image), ["libsystem_kernel.dylib", "libsystem_pthread.dylib", "lyrimuse", "lyrimuse", "lyrimuse", "lyrimuse"],
                    "采样: 镜像名")
        expectEqual(H.mainThreadStack(fromSample: "no call graph here", executable: "lyrimuse"), [], "采样: 认不出格式时返回空")
        let nested = """
        Call graph:
            2000 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 2000 start  (in dyld) + 6688  [0x18204be88]
            +   2000 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]
            +     2000 NSApplicationMain  (in AppKit) + 880  [0x186a5a000]
            +       2000 -[NSApplication run]  (in AppKit) + 396  [0x186a8290c]
            +         2000 -[NSApplication(NSEventRouting) nextEventMatchingMask:untilDate:inMode:dequeue:]  (in AppKit) + 292  [0x18730726c]
            +           2000 _DPSNextEvent  (in AppKit) + 588  [0x187300000]
            +             2000 __CFRunLoopRun  (in CoreFoundation) + 1820  [0x1824e0000]
            +               2000 __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__  (in CoreFoundation) + 16  [0x1824e1000]
            +                 2000 _dispatch_main_queue_callback_4CF  (in libdispatch.dylib) + 44  [0x1821e0000]
            +                   2000 ???  (in SwiftUI)  load address 0x1c0000000 + 0x123456  [0x1c0123456]
            +                     2000 -[NSMenu popUpMenuPositioningItem:atLocation:inView:appearance:]  (in AppKit) + 700  [0x186b00000]
            +                       2000 _NSMenuTrackingLoop  (in AppKit) + 120  [0x186b10000]
            +                         2000 _DPSNextEvent  (in AppKit) + 588  [0x187300000]
            +                           2000 __CFRunLoopRun  (in CoreFoundation) + 1820  [0x1824e0000]
            +                             2000 __CFRunLoopServiceMachPort  (in CoreFoundation) + 160  [0x1824e2000]
            +                               2000 mach_msg  (in libsystem_kernel.dylib) + 24  [0x182366000]
            +                                 2000 mach_msg_overwrite  (in libsystem_kernel.dylib) + 484  [0x182366100]
            +                                   2000 mach_msg2_internal  (in libsystem_kernel.dylib) + 76  [0x182366200]
            +                                     2000 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x182365c34]
        """
        expectEqual(H.mainThreadStack(fromSample: nested, executable: "lyrimuse").map { $0.symbol ?? "\($0.image ?? "")+\($0.offset ?? -1)" },
                    ["mach_msg2_trap", "mach_msg2_internal", "mach_msg_overwrite",
                     "_NSMenuTrackingLoop", "_dispatch_main_queue_callback_4CF", "lyrimuse+9410120"],
                    "采样: 自家帧只剩入口时,空名额给嵌套循环的线索帧(每类最深一帧:弹菜单、在主队列回调里),run loop 等事件那几层不占名额")
        let idle = nested.split(separator: "\n").filter { line in
            !["SERVICING", "_dispatch_main", "SwiftUI", "NSMenu", "_NSMenuTracking"].contains { line.contains($0) }
        }.joined(separator: "\n")
        expectEqual(H.mainThreadStack(fromSample: idle, executable: "lyrimuse").map { $0.symbol ?? "\($0.image ?? "")+\($0.offset ?? -1)" },
                    ["mach_msg2_trap", "mach_msg2_internal", "mach_msg_overwrite", "lyrimuse+9410120"],
                    "采样: 主线程就是在等事件时只剩入口,不硬凑系统帧")
        let viaQueue = nested.replacingOccurrences(of: "-[NSMenu popUpMenuPositioningItem:atLocation:inView:appearance:]", with: "-[NSAlert runModal]")
            .replacingOccurrences(of: "_NSMenuTrackingLoop", with: "-[NSApplication _doModalLoop:peek:]")
        expectEqual(H.mainThreadStack(fromSample: viaQueue, executable: "lyrimuse").dropFirst(3).compactMap(\.symbol),
                    ["-[NSApplication _doModalLoop:peek:]", "_dispatch_main_queue_callback_4CF"],
                    "采样: 弹窗的模态循环同样算线索帧,同一类只占一个名额")
        // 除入口外没有自家帧、主线程真在算(显示周期里 ColorSync 建转换表):空名额给界面框架帧,离入口最近一帧 + 最深一帧。
        let drawing = """
        Call graph:
            2000 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 2000 start  (in dyld) + 6688  [0x18204be88]
            +   2000 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]
            +     2000 NSApplicationMain  (in AppKit) + 880  [0x186a5a000]
            +       2000 -[NSApplication run]  (in AppKit) + 396  [0x186a8290c]
            +         2000 -[NSApplication(NSEventRouting) nextEventMatchingMask:untilDate:inMode:dequeue:]  (in AppKit) + 292  [0x18730726c]
            +           2000 _DPSNextEvent  (in AppKit) + 588  [0x187300000]
            +             2000 __CFRunLoopRun  (in CoreFoundation) + 1820  [0x1824e0000]
            +               2000 __CFRunLoopDoObservers  (in CoreFoundation) + 552  [0x1824e3000]
            +                 2000 __CFRUNLOOP_IS_CALLING_OUT_TO_AN_OBSERVER_CALLBACK_FUNCTION__  (in CoreFoundation) + 36  [0x1824e4000]
            +                   2000 CA::Transaction::observer_callback(__CFRunLoopObserver*, unsigned long, void*)  (in QuartzCore) + 120  [0x18a000000]
            +                     2000 CA::Transaction::commit()  (in QuartzCore) + 640  [0x18a001000]
            +                       2000 -[NSView(NSInternal) _recursive:displayRectIgnoringOpacity:inContext:stopAtLayerBackedViews:]  (in AppKit) + 1100  [0x186c00000]
            +                         2000 -[NSImageView drawRect:]  (in AppKit) + 96  [0x186c10000]
            +                           2000 CGContextDrawImage  (in CoreGraphics) + 400  [0x183000000]
            +                             2000 ConversionManager::AddInvMatrixConv(CMMProfileInfoContainer&)  (in ColorSync) + 200  [0x185000000]
            +                               2000 CMMRGBCurves::MakeInvertedTRC(unsigned int)  (in ColorSync) + 80  [0x185001000]
            +                                 2000 CMMParaCurveTag::MakeInvertedTRC(unsigned int)  (in ColorSync) + 60  [0x185002000]
            +                                   2000 CMMParaCurveTag::MakeLut(unsigned int)  (in ColorSync) + 300  [0x185003000]
            +                                     2000 pow  (in libsystem_m.dylib) + 120  [0x182600000]
        """
        expectEqual(H.mainThreadStack(fromSample: drawing, executable: "lyrimuse").map { $0.symbol ?? "\($0.image ?? "")+\($0.offset ?? -1)" },
                    ["pow", "CMMParaCurveTag::MakeLut(unsigned int)", "CMMParaCurveTag::MakeInvertedTRC(unsigned int)",
                     "-[NSImageView drawRect:]", "CA::Transaction::observer_callback(__CFRunLoopObserver*, unsigned long, void*)",
                     "lyrimuse+9410120"],
                    "采样: 除入口外没有自家帧时,空名额给界面框架帧(离入口最近的一帧 + 最深的一帧),不给紧挨栈顶的系统帧")
        let drawingOwn = drawing.replacingOccurrences(
            of: "-[NSView(NSInternal) _recursive:displayRectIgnoringOpacity:inContext:stopAtLayerBackedViews:]  (in AppKit) + 1100  [0x186c00000]",
            with: "???  (in lyrimuse)  load address 0x10022c000 + 0x1a2b  [0x10022da2b]")
        expectEqual(H.mainThreadStack(fromSample: drawingOwn, executable: "lyrimuse").dropFirst(3).map { $0.symbol ?? "\($0.image ?? "")+\($0.offset ?? -1)" },
                    ["CMMRGBCurves::MakeInvertedTRC(unsigned int)", "lyrimuse+6699", "lyrimuse+9410120"],
                    "采样: 入口外还有自家帧时照旧,空名额给最深的系统帧")
        let noMain = sample.replacingOccurrences(of: "com.apple.main-thread", with: "x")
        expectEqual(H.mainThreadStack(fromSample: noMain, executable: "lyrimuse").first?.symbol, "__psynch_mutexwait",
                    "采样: 没标主线程时取第一个线程")
        // 真实 sample 输出的形状(主线程在主队列回调里睡着,采到约四分之一时恢复):最重的是恢复后在顶层 run loop 里等事件。
        let recovered = """
        Call graph:
            1722 Thread_25237828   DispatchQueue_1: com.apple.main-thread  (serial)
            + 1722 start  (in dyld) + 6688  [0x188c6be88]
            +   1722 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]
            +     1722 -[NSApplication run]  (in AppKit) + 396  [0x18d6a290c]
            +       1722 -[NSApplication(NSEventRouting) nextEventMatchingMask:untilDate:inMode:dequeue:]  (in AppKit) + 292  [0x18df2726c]
            +         1722 _DPSNextEvent  (in AppKit) + 580  [0x18d6af4fc]
            +           1722 _CFRunLoopRunSpecificWithOptions  (in CoreFoundation) + 536  [0x1891db644]
            +             1284 __CFRunLoopRun  (in CoreFoundation) + 1172  [0x189101220]
            +             ! 1284 __CFRunLoopServiceMachPort  (in CoreFoundation) + 160  [0x1891029d8]
            +             !   1284 mach_msg  (in libsystem_kernel.dylib) + 24  [0x188ffcfac]
            +             !     1284 mach_msg_overwrite  (in libsystem_kernel.dylib) + 480  [0x189005a28]
            +             !       1284 mach_msg2_internal  (in libsystem_kernel.dylib) + 76  [0x18900f8e0]
            +             !         1284 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x188ffcc20]
            +             437 __CFRunLoopRun  (in CoreFoundation) + 1980  [0x189101548]
            +             ! 437 __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__  (in CoreFoundation) + 16  [0x18913f868]
            +             !   437 _dispatch_main_queue_callback_4CF  (in libdispatch.dylib) + 44  [0x188e8fa44]
            +             !     437 _dispatch_client_callout  (in libdispatch.dylib) + 16  [0x188e9a59c]
            +             !       437 ???  (in lyrimuse)  load address 0x10022c000 + 0x1a2b  [0x10022da2b]
            +             !         437 ???  (in lyrimuse)  load address 0x10022c000 + 0x3c4d  [0x10022fc4d]
            +             !           437 usleep  (in libsystem_c.dylib) + 68  [0x188ed6fe0]
            +             !             437 nanosleep  (in libsystem_c.dylib) + 220  [0x188ed70c8]
            +             !               437 __semwait_signal  (in libsystem_kernel.dylib) + 8  [0x189000308]
            +             1 __CFRunLoopRun  (in CoreFoundation) + 2572  [0x189101798]
            +               1 __kdebug_trace64  (in libsystem_kernel.dylib) + 8  [0x188fff914]
            1722 Thread_25237837
            + 1722 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18903cce0]
        """
        let frameName = { (f: TelemetryCrash.Frame) in f.symbol ?? "\(f.image ?? "")+\(f.offset ?? -1)" }
        expectEqual(H.mainThreadStack(fromSample: recovered, executable: "lyrimuse").map(frameName),
                    ["__semwait_signal", "nanosleep", "usleep", "lyrimuse+15437", "lyrimuse+6699", "lyrimuse+9410120"],
                    "采样: 最重的是恢复后的顶层空闲、另有 25% 样本卡在别处时取卡住的那条(采样起得晚,停顿采到一半已经恢复)")
        let barelyBusy = recovered.replacingOccurrences(of: " 1284 ", with: " 1669 ").replacingOccurrences(of: " 437 ", with: " 52 ")
        expectEqual(H.mainThreadStack(fromSample: barelyBusy, executable: "lyrimuse").map(frameName),
                    ["mach_msg2_trap", "mach_msg2_internal", "mach_msg_overwrite", "lyrimuse+9410120"],
                    "采样: 不在等的样本只占 3%(平时空闲时零星的活)时照旧报顶层空闲,不拿零星的活顶替")
        let inModal = recovered.replacingOccurrences(of: "usleep  (in libsystem_c.dylib)", with: "-[NSApplication runModalForWindow:]  (in AppKit)")
            .replacingOccurrences(of: "nanosleep  (in libsystem_c.dylib)", with: "__CFRunLoopServiceMachPort  (in CoreFoundation)")
            .replacingOccurrences(of: "__semwait_signal  (in libsystem_kernel.dylib)", with: "mach_msg2_trap  (in libsystem_kernel.dylib)")
        expectEqual(H.mainThreadStack(fromSample: inModal, executable: "lyrimuse").map(frameName),
                    ["mach_msg2_trap", "__CFRunLoopServiceMachPort", "-[NSApplication runModalForWindow:]",
                     "lyrimuse+15437", "lyrimuse+6699", "lyrimuse+9410120"],
                    "采样: 卡住的那段是模态循环在等事件时同样取它(嵌套循环里等不算顶层空闲)")
        let busiestNotIdle = """
        Call graph:
            2000 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 2000 start  (in dyld) + 6688  [0x18204be88]
            +   2000 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]
            +     2000 _CFRunLoopRunSpecificWithOptions  (in CoreFoundation) + 536  [0x1891db644]
            +       1200 __CFRunLoopRun  (in CoreFoundation) + 1172  [0x189101220]
            +       ! 650 __CFRUNLOOP_IS_CALLING_OUT_TO_A_TIMER_CALLBACK_FUNCTION__  (in CoreFoundation) + 32  [0x18913f000]
            +       ! : 650 ???  (in lyrimuse)  load address 0x10022c000 + 0x1a2b  [0x10022da2b]
            +       ! :   650 __open  (in libsystem_kernel.dylib) + 8  [0x189000100]
            +       ! 550 __CFRunLoopServiceMachPort  (in CoreFoundation) + 160  [0x1891029d8]
            +       !   550 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x188ffcc20]
            +       800 __CFRunLoopRun  (in CoreFoundation) + 1980  [0x189101548]
            +         800 ???  (in lyrimuse)  load address 0x10022c000 + 0x3c4d  [0x10022fc4d]
            +           800 __semwait_signal  (in libsystem_kernel.dylib) + 8  [0x189000308]
        """
        expectEqual(H.mainThreadStack(fromSample: busiestNotIdle, executable: "lyrimuse").first?.symbol, "__open",
                    "采样: 最重的那条本来就不是顶层空闲时照旧按样本数走,不改按「不在等」的样本数挑")
        expectEqual(H.isTopLevelIdle([TelemetryCrash.Frame(image: "CoreFoundation", symbol: "__CFRunLoopServiceMachPort", offset: nil),
                                      TelemetryCrash.Frame(image: "AppKit", symbol: "-[NSApplication _doModalLoop:peek:]", offset: nil)]),
                    false, "采样: 在模态循环里等事件不算顶层空闲")

        // 别的线程(14 章决策 329):同一份采样里取主线程以外的;闲着的、看门狗自己的队列、主线程按队列拆出的别段不要,
        // 碰视图层级锁的排最前,其次界面框架、自家代码;同样的栈只留一条,最多 maxOtherThreads 条。
        let threadsSample = """
        Call graph:
            1000 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 1000 start  (in dyld) + 6688  [0x18204be88]
            +   1000 ???  (in lyrimuse)  load address 0x10022c000 + 0x100  [0x10022c100]
            +     1000 -[NSViewHierarchyLock _lockForWriting:handler:]  (in AppKit) + 300  [0x186a00000]
            +       1000 __psynch_mutexwait  (in libsystem_kernel.dylib) + 8  [0x18236c5e8]
            1000 Thread_2: com.apple.NSEventThread
            + 1000 thread_start  (in libsystem_pthread.dylib) + 8  [0x18239eb8c]
            +   1000 _NSEventThread  (in AppKit) + 140  [0x186b00000]
            +     1000 CFRunLoopRunSpecific  (in CoreFoundation) + 572  [0x1824e0000]
            +       1000 __CFRunLoopRun  (in CoreFoundation) + 1820  [0x1824e1000]
            +         1000 __CFRunLoopServiceMachPort  (in CoreFoundation) + 160  [0x1824e2000]
            +           1000 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x182365c34]
            1000 Thread_3   DispatchQueue_700: me.yudaotor.lyrimuse.automation-permission  (concurrent)
            + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   1000 ???  (in lyrimuse)  load address 0x10022c000 + 0x200  [0x10022c200]
            +     1000 semaphore_wait_trap  (in libsystem_kernel.dylib) + 8  [0x182360000]
            1000 Thread_4
            + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   1000 _pthread_wqthread  (in libsystem_pthread.dylib) + 368  [0x18239f000]
            +     1000 __workq_kernreturn  (in libsystem_kernel.dylib) + 8  [0x182361000]
            1000 Thread_5   DispatchQueue_271: me.yudaotor.lyrimuse.main-thread-sample  (serial)
            + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   1000 read  (in libsystem_kernel.dylib) + 8  [0x182362000]
            500 Thread_6: render pool /Users/me
            + 500 thread_start  (in libsystem_pthread.dylib) + 8  [0x18239eb8c]
            +   500 ???  (in lyrimuse)  load address 0x10022c000 + 0x300  [0x10022c300]
            +     500 -[NSViewHierarchyLock lockForReading]  (in AppKit) + 60  [0x186a00100]
            +       500 __psynch_cvwait  (in libsystem_kernel.dylib) + 8  [0x18236d000]
            1000 Thread_7   DispatchQueue_9: com.apple.SwiftUI.AsyncRenderer  (serial)
            + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   1000 _dispatch_worker_thread2  (in libdispatch.dylib) + 180  [0x1821e1000]
            +     1000 ???  (in SwiftUI)  load address 0x1c0000000 + 0x10  [0x1c0000010]
            +       1000 ???  (in SwiftUI)  load address 0x1c0000000 + 0x20  [0x1c0000020]
            +         1000 ???  (in SwiftUICore)  load address 0x1d0000000 + 0x30  [0x1d0000030]
            +           1000 ???  (in AttributeGraph)  load address 0x1e0000000 + 0x40  [0x1e0000040]
            +             1000 ???  (in QuartzCore)  load address 0x1f0000000 + 0x50  [0x1f0000050]
            +               1000 ???  (in QuartzCore)  load address 0x1f0000000 + 0x60  [0x1f0000060]
            +                 1000 ???  (in CoreFoundation)  load address 0x182400000 + 0x70  [0x182400070]
            +                   1000 __ulock_wait  (in libsystem_kernel.dylib) + 8  [0x182363000]
            1000 Thread_8   DispatchQueue_10: lyrimuse.playback.poll  (serial)
            + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   1000 ???  (in lyrimuse)  load address 0x10022c000 + 0x200  [0x10022c200]
            +     1000 semaphore_wait_trap  (in libsystem_kernel.dylib) + 8  [0x182360000]
            200 Thread_9   DispatchQueue_11: com.apple.root.utility-qos  (concurrent)
            + 200 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18239eb80]
            +   200 -[NSConcreteFileHandle readDataOfLength:]  (in Foundation) + 376  [0x18dbbe170]
            +     200 read  (in libsystem_kernel.dylib) + 8  [0x182362000]
            100 Thread_10: com.apple.CFSocket.private
            + 100 thread_start  (in libsystem_pthread.dylib) + 8  [0x18239eb8c]
            +   100 select$DARWIN_EXTSN  (in libsystem_kernel.dylib) + 8  [0x182364000]
            20 Thread_1   DispatchQueue_5: lyrimuse.other  (serial)
            + 20 ???  (in lyrimuse)  load address 0x10022c000 + 0x400  [0x10022c400]
        """
        let others = H.otherThreads(fromSample: threadsSample, executable: "lyrimuse",
                                    excludingQueues: ["me.yudaotor.lyrimuse.main-thread-sample"])
        expectEqual(others.map(\.name), [nil, "com.apple.SwiftUI.AsyncRenderer", "me.yudaotor.lyrimuse.automation-permission",
                                         "com.apple.root.utility-qos"],
                    "别的线程: 拿视图层级锁的排最前,其次界面框架、自家代码,再按样本数;闲着的、采样队列、同栈的、主线程别段不要,最多 4 条")
        expectEqual(others.map(\.share), [50, 100, 100, 20], "别的线程: 样本占比按主线程的样本数算")
        expectEqual(others.first?.stack.map { $0.symbol ?? "+\($0.offset ?? -1)" },
                    ["__psynch_cvwait", "-[NSViewHierarchyLock lockForReading]", "+768", "thread_start"],
                    "别的线程: 栈的取法同主线程(最深三帧接自家帧,不够时补系统帧)")
        expectEqual(others.allSatisfy { $0.stack.count <= 6 } && others[1].stack.count == 6 && others.count == H.maxOtherThreads, true,
                    "别的线程: 条数、每条的帧数有上限")
        expectEqual(H.otherThreads(fromSample: threadsSample, executable: "lyrimuse").map(\.name).contains("me.yudaotor.lyrimuse.main-thread-sample"),
                    true, "别的线程: 不给要排除的队列时照取")
        expectEqual(H.otherThreads(fromSample: "no call graph here", executable: "lyrimuse"), [], "别的线程: 认不出格式时返回空")
        // 用 Thread 起的线程栈里有 `__NSThread__start__` 一帧,名字里带 `Thread_`:不能当成又一条线程的开头(真机出过一条拆成两条)。
        let nsThreadSample = """
        Call graph:
            10 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 10 __psynch_mutexwait  (in libsystem_kernel.dylib) + 8  [0x18236c5e8]
            10 Thread_2: me.yudaotor.lyrimuse.debug-stall-lock-holder
            + 10 thread_start  (in libsystem_pthread.dylib) + 8  [0x18239eb8c]
            +   10 __NSThread__start__  (in Foundation) + 732  [0x18dbc8c68]
            +     10 ???  (in lyrimuse)  load address 0x10022c000 + 0x100  [0x10022c100]
            +       10 __semwait_signal  (in libsystem_kernel.dylib) + 8  [0x18c3d0308]
        """
        let nsThread = H.otherThreads(fromSample: nsThreadSample, executable: "lyrimuse")
        expectEqual(nsThread.map { [$0.name ?? "-"] + $0.stack.map { $0.symbol ?? "+\($0.offset ?? -1)" } },
                    [["me.yudaotor.lyrimuse.debug-stall-lock-holder", "__semwait_signal", "+256", "__NSThread__start__", "thread_start"]],
                    "别的线程: 栈里的 __NSThread__start__ 不算线程头,这条线程只出一条、栈是全的")
        expectEqual(["    1704 Thread_30019318   DispatchQueue_1: com.apple.main-thread  (serial)", "    10 Thread_2",
                     "    +   10 __NSThread__start__  (in Foundation) + 732  [0x18dbc8c68]", "    + 10 Thread_9", "    10 Thread_x",
                     "    2 Thread_<multiple>   DispatchQueue_63: ls-notificationxpcq  (serial)"]
                        .map { H.isThreadHeader(Substring($0)) },
                    [true, true, false, false, false, true], "别的线程: 线程头只认行首空格 + 样本数 + Thread_<号>(或几条合成一行的 <multiple>)")
        expectEqual(["com.apple.NSEventThread", "lyrimuse.playback.poll", "", "render pool", "/Users/me", "歌词", String(repeating: "a", count: 81)]
                        .map(H.isReportableThreadName), [true, true, false, false, false, false, false],
                    "别的线程: 名字只报字母数字和 . _ -、不超过 80 个字符的")

        var wake = WakeDetector()
        wake.observe(uptime: 100, continuous: 1000)
        wake.observe(uptime: 102, continuous: 1002.5)
        expectEqual(wake.lastWakeUptime, nil, "唤醒: 两边走得一样多不算睡过")
        wake.observe(uptime: 104, continuous: 1004.5 + WakeDetector.minimumSleep)
        expectEqual(wake.lastWakeUptime, 104, "唤醒: 含睡眠的时钟多走出一截,记这一刻为唤醒")

        let key = "selftest.telemetryHang.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let activity = TelemetryActivity(defaults: .standard, key: key)
        let day1 = Date(timeIntervalSince1970: 1_793_300_000)
        let d2 = Telemetry.day(day1.addingTimeInterval(86_400))
        let base = H(sinceLaunch: "1-10m", sinceWake: nil, windows: ["settings"], thermal: "nominal")
        func frame(_ offset: Int) -> [TelemetryCrash.Frame] { [TelemetryCrash.Frame(image: "lyrimuse", symbol: nil, offset: offset)] }
        func finish(_ on: TelemetryActivity, _ hang: Ticket?, _ seconds: TimeInterval) {
            if let hang { on.finishHang(hang, seconds: seconds) }
        }
        func attachStack(_ on: TelemetryActivity, _ hang: Ticket?, _ offset: Int) {
            if let hang { on.attachHangStack(frame(offset), to: hang) }
        }
        expectEqual(activity.noteHang(base, now: day1), nil, "记账: 关着时不记、没有回执(看门狗按冷却决定采不采)")
        expectEqual(activity.completedDays(before: d2), [], "记账: 关着时不记概况")
        activity.isRecording = true
        activity.notePlayer(bundleID: PlaybackPlayer.spotify.bundleIdentifier, now: day1)
        let first = activity.noteHang(base, now: day1)
        expectEqual(first?.detailed, true, "记账: 当天第一次占到概况名额")
        var details = activity.completedDays(before: d2).first?.hangDetails ?? []
        expectEqual(details.map(\.duration), [H.unrecovered], "记账: 刚卡住记成没恢复")
        expectEqual(details.first?.player, PlaybackPlayer.spotify.rawValue, "记账: 播放器填最近放歌的那个")
        attachStack(activity, first, 42)
        attachStack(activity, first, 7)
        finish(activity, first, 12)
        details = activity.completedDays(before: d2).first?.hangDetails ?? []
        expectEqual(details.first?.duration, "10-30s", "记账: 恢复后补上时长")
        expectEqual(details.first?.stack.map(\.offset), [42], "记账: 调用栈只补第一份")
        // 真跑一次 /usr/bin/sample:一条线程拿着锁等采样结束、另一条等这把锁,两条都取得到,栈有自家帧。
        // 锁拿到采样结束才放,不按固定时长睡:机器负载高时 sample 要好几秒才挂上来,睡够时长两条线程早已退出。
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/sample") {
            let lock = NSLock()
            let held = DispatchSemaphore(value: 0), sampled = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            let holder = Thread {
                lock.lock()
                held.signal()
                sampled.wait()
                lock.unlock()
                done.signal()
            }
            holder.name = "selftest.lock-holder"
            holder.start()
            held.wait()
            let waiter = Thread {
                lock.lock()
                lock.unlock()
                done.signal()
            }
            waiter.name = "selftest.lock-waiter"
            waiter.start()
            let sampleFile = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-sample-\(getpid()).txt")
            let ran = ProcessRunner.run("/usr/bin/sample", [String(getpid()), "1", "-file", sampleFile.path], timeout: 90)
            sampled.signal()
            done.wait()
            done.wait()
            let text = (try? String(contentsOf: sampleFile, encoding: .utf8)) ?? ""
            unlink(sampleFile.path)
            let executable = Bundle.main.executableURL?.lastPathComponent ?? "lyrimuse-selftest"
            let live = H.otherThreads(fromSample: text, executable: executable, limit: 64)
            let mine = live.filter { $0.name?.hasPrefix("selftest.lock-") == true }
            expectEqual(ran?.succeeded == true && Set(mine.compactMap(\.name)) == ["selftest.lock-holder", "selftest.lock-waiter"], true,
                        "别的线程(真采样): 拿着锁的和等锁的线程都取得到(sample 状态 \(ran?.status ?? -1),输出 \(text.utf8.count) 字节,取到 \(live.map { $0.name ?? "-" }))")
            expectEqual(mine.allSatisfy { thread in thread.stack.contains { $0.image == executable } && thread.stack.count <= 6 }
                            && H.otherThreads(fromSample: text, executable: executable).count <= H.maxOtherThreads,
                        true, "别的线程(真采样): 栈里有自家帧,条数、帧数不超上限")
        }

        // 别的线程的栈只留给没恢复的卡顿:先恢复后补栈、先补栈后恢复都不留。
        let threadKey = "selftest.telemetryHangThreads.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: threadKey) }
        let threadActivity = TelemetryActivity(defaults: .standard, key: threadKey)
        threadActivity.isRecording = true
        let otherStacks = [H.OtherThread(name: "com.apple.NSEventThread", share: 100, stack: frame(9))]
        let stuckHang = threadActivity.noteHang(base, now: day1)
        let recoveredFirst = threadActivity.noteHang(base, now: day1)
        let recoveredLater = threadActivity.noteHang(base, now: day1)
        if let stuckHang { threadActivity.attachHangStack(frame(1), otherThreads: otherStacks, to: stuckHang) }
        if let recoveredFirst {
            threadActivity.finishHang(recoveredFirst, seconds: 7)
            threadActivity.attachHangStack(frame(2), otherThreads: otherStacks, to: recoveredFirst)
        }
        if let recoveredLater {
            threadActivity.attachHangStack(frame(3), otherThreads: otherStacks, to: recoveredLater)
            threadActivity.finishHang(recoveredLater, seconds: 7)
        }
        let threadDetails = threadActivity.completedDays(before: d2).first?.hangDetails ?? []
        expectEqual(threadDetails.map { $0.otherThreads?.first?.name }, ["com.apple.NSEventThread", nil, nil],
                    "记账: 别的线程的栈只留给没恢复的卡顿")
        expectEqual(threadDetails.map { $0.stack.first?.offset }, [1, 2, 3], "记账: 主线程的栈照补")
        let more = (0..<5).map { _ in activity.noteHang(base, now: day1) }
        expectEqual(more.map { $0?.detailed }, [true, true, false, false, false], "记账: 名额只有每天前 3 次,之后不占")
        let got = activity.completedDays(before: d2).first
        expectEqual(got?.hangs, 6, "记账: 次数照记")
        expectEqual(got?.hangDetails.count, TelemetryActivity.maxHangDetailsPerDay, "记账: 概况每天最多记几条")
        finish(activity, more.last ?? nil, 40)
        expectEqual(activity.completedDays(before: d2).first?.hangDetails.last?.duration, H.unrecovered,
                    "记账: 超出名额的那次恢复了不改前一条")
        let bare = activity.noteHang(nil, now: day1)
        expectEqual(bare?.detailed, false, "记账: 不带概况的不占名额")
        finish(activity, bare, 40)
        expectEqual(activity.completedDays(before: d2).first?.hangDetails.map(\.duration), ["10-30s", H.unrecovered, H.unrecovered],
                    "记账: 不带概况的那次之后不补到旧的一条")
        activity.clear()
        activity.waitForPendingWrites()

        // 连着两次卡顿(14 章决策 231):采栈在报卡顿之后好几秒才跑完,这期间又卡了一次;栈、时长按回执补到各自那一条。
        let pairKey = "selftest.telemetryHangPair.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: pairKey) }
        let pair = TelemetryActivity(defaults: .standard, key: pairKey)
        pair.isRecording = true
        let hangA = pair.noteHang(base, now: day1), hangB = pair.noteHang(base, now: day1)
        attachStack(pair, hangB, 2)
        attachStack(pair, hangA, 1)
        finish(pair, hangA, 7)
        finish(pair, hangB, 40)
        let pairDetails = pair.completedDays(before: d2).first?.hangDetails ?? []
        expectEqual(pairDetails.map { $0.stack.first?.offset }, [1, 2], "回执: 先卡的那次的栈晚到,补回它自己那一条,不占后一次的")
        expectEqual(pairDetails.map(\.duration), ["5-10s", "30s+"], "回执: 时长各补各的")
        pair.clear()

        // 看门狗这边的回执(14 章决策 231):遥测关着时卡的那次没有回执,之后恢复、被压着都不补到上一次卡顿那条上。
        pair.isRecording = true
        var ledger = HangLedger(activity: pair)
        _ = ledger.stalled(base, now: day1)
        ledger.recovered(seconds: 12, memoryPressure: nil, pageins: nil)
        pair.isRecording = false
        expectEqual(ledger.stalled(base, now: day1), nil, "回执: 遥测关着时卡住,不记、没有回执")
        pair.isRecording = true
        ledger.throttled([MainThreadThrottle.locked])
        ledger.recovered(seconds: 40, memoryPressure: HangMemory.critical, pageins: 9)
        let ledgerDay = pair.completedDays(before: d2).first
        expectEqual([ledgerDay?.hangDetails.map(\.duration), ledgerDay?.hangDetails.map { $0.throttled?.joined() ?? "-" }],
                    [["10-30s"], ["-"]], "回执: 关着时那次的恢复、节流标记不补到上一次卡顿")
        expectEqual(ledgerDay?.throttledHangs, 0, "回执: 关着时那次不补进被压着的次数")
        pair.clear()
        pair.waitForPendingWrites()

        // 遥测开关还没定(App 启动、TelemetryService 读设置之前,14 章决策 231):卡顿记进内存不写盘,定下来开着就写、关着就丢。
        let undecidedKey = "selftest.telemetryHangUndecided.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: undecidedKey) }
        let early = TelemetryActivity(defaults: .standard, key: undecidedKey, recording: .undecided)
        early.notePlayer(bundleID: PlaybackPlayer.spotify.bundleIdentifier, now: day1)
        early.noteAction(.shareCard, now: day1)
        let earlyHang = early.noteHang(base, now: day1)
        attachStack(early, earlyHang, 5)
        finish(early, earlyHang, 12)
        _ = early.noteHang(nil, now: day1)
        early.waitForPendingWrites()
        expectEqual([earlyHang?.detailed, early.isRecording, early.queuedWrites == 0, UserDefaults.standard.data(forKey: undecidedKey) == nil],
                    [true, false, true, true], "还没定开关: 卡顿照记、占名额(看门狗照样采栈),不写盘")
        early.isRecording = true
        early.waitForPendingWrites()
        let earlyStored = UserDefaults.standard.data(forKey: undecidedKey)
            .flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }?.first
        expectEqual(earlyStored.map { [String($0.hangs), $0.hangDetails.first?.duration, $0.hangDetails.first?.stack.first.map { "\($0.offset ?? -1)" }] },
                    ["2", "10-30s", "5"], "还没定开关: 定下来开着时,这期间的卡顿连时长、栈一起写盘")
        expectEqual(earlyStored.map { [$0.playersPlayed.isEmpty, $0.actions.isEmpty] }, [true, true],
                    "还没定开关: 这期间别的记账(放歌、动作)不记")
        early.clear()
        early.waitForPendingWrites()
        let dropped = TelemetryActivity(defaults: .standard, key: undecidedKey, recording: .undecided)
        let droppedHang = dropped.noteHang(base, now: day1)
        dropped.isRecording = false
        dropped.isRecording = true
        finish(dropped, droppedHang, 12)
        dropped.waitForPendingWrites()
        expectEqual([dropped.completedDays(before: d2).isEmpty, UserDefaults.standard.data(forKey: undecidedKey) == nil], [true, true],
                    "还没定开关: 定下来关着时丢掉这期间的卡顿,之后再打开也不补回来")

        // 看门狗起来之前按偏好先定开关(14 章决策 232):之后的卡顿当场排进写盘队列,不在内存里等 TelemetryService。
        // 记账在后台队列上写偏好,内存偏好没有锁,这里用标准域加带 pid 的键。
        let prefs = UserDefaults.standard
        let enabledKey = "selftest.telemetryDecide.enabled.\(getpid())", sentKey = "selftest.telemetryDecide.sent.\(getpid())"
        let decideKey = "selftest.telemetryDecide.activity.\(getpid())"
        defer { [enabledKey, sentKey, decideKey].forEach(prefs.removeObject(forKey:)) }
        let decided = TelemetryActivity(defaults: prefs, key: decideKey, recording: .undecided)
        decided.decideFromPreferences(enabledKey: enabledKey, lastHeartbeatDayKey: sentKey)
        let decidedHang = decided.noteHang(base, now: day1)
        expectEqual([decided.isRecording, decidedHang?.detailed, decided.queuedWrites == 1], [true, true, true],
                    "按偏好定开关: 开关没存过按开,定下来之后的卡顿当场排写盘")
        decided.waitForPendingWrites()
        expectEqual(prefs.data(forKey: decideKey).flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }?
                        .first.map { [$0.day, String($0.hangs), String($0.hangDetails.count)] },
                    [Telemetry.day(day1), "1", "1"], "按偏好定开关: 卡顿连概况落盘")
        prefs.removeObject(forKey: decideKey)
        let heldFirst = TelemetryActivity(defaults: prefs, key: decideKey, recording: .undecided)
        _ = heldFirst.noteHang(base, now: day1)
        prefs.set(Telemetry.day(day1), forKey: sentKey)
        heldFirst.decideFromPreferences(enabledKey: enabledKey, lastHeartbeatDayKey: sentKey)
        heldFirst.waitForPendingWrites()
        expectEqual([heldFirst.sentBefore, prefs.data(forKey: decideKey) == nil ? "无" : "有"], [Telemetry.day(day1), "有"],
                    "按偏好定开关: 上次发心跳那天同步给 sentBefore,定之前记在内存里的卡顿一起写盘")
        prefs.removeObject(forKey: decideKey)
        prefs.set(false, forKey: enabledKey)
        let declined = TelemetryActivity(defaults: prefs, key: decideKey, recording: .undecided)
        _ = declined.noteHang(base, now: day1)
        declined.decideFromPreferences(enabledKey: enabledKey, lastHeartbeatDayKey: sentKey)
        let declinedHang = declined.noteHang(base, now: day1)
        declined.waitForPendingWrites()
        expectEqual([declined.isRecording, declinedHang == nil, prefs.data(forKey: decideKey) == nil], [false, true, true],
                    "按偏好定开关: 存着关,之前和之后的卡顿都不记")
        prefs.removeObject(forKey: enabledKey)
        let already = TelemetryActivity(defaults: prefs, key: decideKey, recording: .undecided)
        already.isRecording = false
        already.decideFromPreferences(enabledKey: enabledKey, lastHeartbeatDayKey: sentKey)
        expectEqual([already.isRecording, already.sentBefore == nil], [false, true], "按偏好定开关: 已经定过的不改")

        let relayKey = "selftest.telemetryHangRelay.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: relayKey) }
        let hits = Hits()
        let relay = UserDefaultsChangeRelay.observe(.standard) { hits.hit() }
        let busy = TelemetryActivity(defaults: .standard, key: relayKey)
        busy.isRecording = true
        _ = busy.noteHang(base, now: day1)
        let landed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            busy.waitForPendingWrites()
            landed.signal()
        }
        // 主线程在这里等着,不跑主队列:观察者要是排进主队列同步等,写盘就落不了地。
        let landedWhileMainBusy = landed.wait(timeout: .now() + 5) == .success
        let drainUntil = Date().addingTimeInterval(5)
        while !landedWhileMainBusy, landed.wait(timeout: .now()) != .success, Date() < drainUntil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let relayUntil = Date().addingTimeInterval(5)
        while hits.value == 0, Date() < relayUntil { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        NotificationCenter.default.removeObserver(relay)
        let busyStored = UserDefaults.standard.data(forKey: relayKey)
            .flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }?.first?.hangs
        expectEqual([landedWhileMainBusy, busyStored == 1, hits.value > 0], [true, true, true],
                    "写盘: 主线程堵着时卡顿记账照样落盘,偏好变更的回调等主线程空下来再跑")
        busy.clear()
        busy.waitForPendingWrites()
        let encoded = try? JSONEncoder().encode(TelemetryActivityDay(day: "2026-11-09", hangs: 1, hangDetails: [base]))
        expectEqual(encoded.flatMap { try? JSONDecoder().decode(TelemetryActivityDay.self, from: $0) }?.hangDetails, [base],
                    "记账: 概况能存能读")
        let stored = TelemetryActivityDay(day: "2026-11-09", hangs: 3, throttledHangs: 2,
                                          hangDetails: [H(sinceLaunch: "1-6h", sinceWake: nil, windows: [], thermal: "nominal", throttled: [MainThreadThrottle.locked])])
        expectEqual((try? JSONEncoder().encode(stored)).flatMap { try? JSONDecoder().decode(TelemetryActivityDay.self, from: $0) }, stored,
                    "记账: 被压着的次数和标记能存能读")
        let old = #"{"day":"2026-10-30","players_played":[],"hangs":2}"#
        let oldDay = try? JSONDecoder().decode(TelemetryActivityDay.self, from: Data(old.utf8))
        expectEqual([oldDay?.hangDetails.count, oldDay?.throttledHangs], [0, 0], "记账: 旧版本存下的活动没有概况、没有被压着的次数")
        let oldHang = #"{"duration":"5-10s","since_launch":"<1m","windows":[],"thermal":"nominal","stack":[]}"#
        expectEqual((try? JSONDecoder().decode(H.self, from: Data(oldHang.utf8))).map { $0.throttled == nil && $0.simulated == nil }, true,
                    "记账: 旧版本存下的概况没有节流标记、不算模拟的")
        expectEqual((try? JSONDecoder().decode(H.self, from: Data(oldHang.utf8)))
                        .map { [$0.memoryPressure, $0.pageins.map(String.init), $0.mainCPUMilliseconds.map(String.init)] },
                    [nil, nil, nil], "记账: 旧版本存下的概况没有内存压力、换页次数和主线程 CPU 时间")

        // 卡顿期间的内存情况(14 章决策 222):报卡顿时记到那一刻为止的,恢复时换成整段的;内存压力取紧的。
        let memoryKey = "selftest.telemetryHangMemory.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: memoryKey) }
        let memoryActivity = TelemetryActivity(defaults: .standard, key: memoryKey)
        memoryActivity.isRecording = true
        var tight = base
        tight.memoryPressure = HangMemory.critical
        tight.pageins = 40
        if let hang = memoryActivity.noteHang(tight, now: day1) {
            memoryActivity.finishHang(hang, seconds: 12, memoryPressure: HangMemory.warning, pageins: 900)
        }
        var memoryHang = memoryActivity.completedDays(before: d2).first?.hangDetails.first
        expectEqual([memoryHang?.memoryPressure, memoryHang?.pageins.map(String.init), memoryHang?.duration],
                    [HangMemory.critical, "900", "10-30s"], "内存记账: 恢复时换页次数换成整段的,内存压力不降档,时长照补")
        memoryActivity.clear()
        var loose = base
        loose.memoryPressure = HangMemory.normal
        loose.pageins = 3
        if let hang = memoryActivity.noteHang(loose, now: day1) {
            memoryActivity.finishHang(hang, seconds: 6, memoryPressure: HangMemory.warning)
        }
        memoryHang = memoryActivity.completedDays(before: d2).first?.hangDetails.first
        expectEqual([memoryHang?.memoryPressure, memoryHang?.pageins.map(String.init)], [HangMemory.warning, "3"],
                    "内存记账: 停顿后半段才紧起来的升档;恢复时读不到换页次数就留着报卡顿时的")
        memoryActivity.clear()
        // 主线程 CPU 时间(14 章决策 238):报卡顿时记到那一刻为止的,恢复时换成整段的;恢复时读不到就留着。
        var cpuHang = base
        cpuHang.mainCPUMilliseconds = 4_900
        if let hang = memoryActivity.noteHang(cpuHang, now: day1) {
            memoryActivity.finishHang(hang, seconds: 8, mainCPUMilliseconds: 7_800)
        }
        let cpuWhole = memoryActivity.completedDays(before: d2).first?.hangDetails.first?.mainCPUMilliseconds
        memoryActivity.clear()
        if let hang = memoryActivity.noteHang(cpuHang, now: day1) {
            memoryActivity.finishHang(hang, seconds: 8, memoryPressure: nil, pageins: 3, mainCPUMilliseconds: nil)
        }
        let cpuKept = memoryActivity.completedDays(before: d2).first?.hangDetails.first?.mainCPUMilliseconds
        expectEqual([cpuWhole, cpuKept], [7_800, 4_900], "CPU 记账: 恢复时换成整段停顿的主线程 CPU 时间,读不到时留着报卡顿时的")
        var cpuLedger = HangLedger(activity: memoryActivity)
        memoryActivity.clear()
        _ = cpuLedger.stalled(cpuHang, now: day1)
        cpuLedger.recovered(seconds: 8, memoryPressure: nil, pageins: nil, mainCPUMilliseconds: 12)
        expectEqual(memoryActivity.completedDays(before: d2).first?.hangDetails.first?.mainCPUMilliseconds, 12,
                    "CPU 记账: 看门狗的回执把恢复时的 CPU 时间补到那一条")
        // 主线程运行状态(14 章决策 388):报卡顿时记到那一刻为止的,恢复时换成整段的。
        memoryActivity.clear()
        var atReport = HangScheduling(), wholeStall = HangScheduling()
        atReport.observe(runState: .running, priority: 31)
        wholeStall.observe(runState: .waiting, priority: 20)
        wholeStall.noteTick(due: 4, now: 6)
        var schedulingHang = base
        schedulingHang.note(atReport)
        var schedulingLedger = HangLedger(activity: memoryActivity)
        _ = schedulingLedger.stalled(schedulingHang, now: day1)
        schedulingLedger.recovered(seconds: 8, memoryPressure: nil, pageins: nil, scheduling: wholeStall)
        let schedulingDone = memoryActivity.completedDays(before: d2).first?.hangDetails.first
        expectEqual([schedulingDone?.mainThreadState, schedulingDone?.mainThreadPriority.map(String.init), schedulingDone?.watchdogLateMilliseconds.map(String.init)],
                    ["waiting", "20", "2000"], "主线程状态记账: 恢复时换成整段停顿的")
        // 设置页列布局次数(14 章决策 347):报卡顿时记到那一刻为止的,恢复时换成整段的;恢复时没有就留着。
        memoryActivity.clear()
        var layoutHang = base
        layoutHang.settingsLayouts = 2
        var layoutLedger = HangLedger(activity: memoryActivity)
        _ = layoutLedger.stalled(layoutHang, now: day1)
        layoutLedger.recovered(seconds: 8, memoryPressure: nil, pageins: nil, settingsLayouts: 4_000)
        let layoutsWhole = memoryActivity.completedDays(before: d2).first?.hangDetails.first?.settingsLayouts
        memoryActivity.clear()
        _ = layoutLedger.stalled(layoutHang, now: day1)
        layoutLedger.recovered(seconds: 8, memoryPressure: nil, pageins: nil, settingsLayouts: nil)
        let layoutsKept = memoryActivity.completedDays(before: d2).first?.hangDetails.first?.settingsLayouts
        expectEqual([layoutsWhole, layoutsKept], [4_000, 2], "布局记账: 恢复时换成整段停顿的设置页布局次数,没有时留着报卡顿时的")
        // 调试造的停顿(14 章决策 240):概况照记、带 simulated,不计进卡顿次数和被压着的次数(后补节流标记也不计)。
        memoryActivity.clear()
        var simulatedHang = base
        simulatedHang.simulated = true
        simulatedHang.throttled = [MainThreadThrottle.locked]
        _ = memoryActivity.noteHang(base, now: day1)
        var simLedger = HangLedger(activity: memoryActivity)
        let simTicket = simLedger.stalled(simulatedHang, now: day1)
        simLedger.throttled([MainThreadThrottle.locked, MainThreadThrottle.lowPriority])
        simLedger.recovered(seconds: 7, memoryPressure: nil, pageins: nil, mainCPUMilliseconds: 6)
        var lateSimulated = base
        lateSimulated.simulated = true
        var lateLedger = HangLedger(activity: memoryActivity)
        _ = lateLedger.stalled(lateSimulated, now: day1)
        lateLedger.throttled([MainThreadThrottle.locked])
        let simDay = memoryActivity.completedDays(before: d2).first
        expectEqual([simTicket?.detailed == true, simDay?.hangs == 1, simDay?.throttledHangs == 0,
                     simDay?.hangDetails.map { $0.simulated == true } == [false, true, true],
                     simDay?.hangDetails.dropFirst().first?.duration == "5-10s"],
                    [true, true, true, true, true],
                    "模拟卡顿: 概况照记(带 simulated、照补时长),卡顿次数只算真卡顿,被压着的次数不算模拟的(含后补的)")
        tight.mainCPUMilliseconds = 6_100
        tight.simulated = true
        let memoryRoundTrip = TelemetryActivityDay(day: "2026-11-18", hangs: 1, hangDetails: [tight])
        expectEqual((try? JSONEncoder().encode(memoryRoundTrip)).flatMap { try? JSONDecoder().decode(TelemetryActivityDay.self, from: $0) },
                    memoryRoundTrip, "内存记账: 内存压力、换页次数、主线程 CPU 时间和模拟标记能存能读")
        memoryActivity.clear()
        memoryActivity.waitForPendingWrites()

        // 被系统压着的卡顿(14 章决策 202):次数照记、另记一份;概况另占名额,不挤掉没被压着的。
        let throttleKey = "selftest.telemetryHangThrottle.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: throttleKey) }
        let throttling = TelemetryActivity(defaults: .standard, key: throttleKey)
        let slotsOff = [throttling.hasHangDetailSlot(throttled: false, now: day1), throttling.hasHangDetailSlot(throttled: true, now: day1)]
        throttling.isRecording = true
        let slotsEmpty = [throttling.hasHangDetailSlot(throttled: false, now: day1), throttling.hasHangDetailSlot(throttled: true, now: day1)]
        let lockedHang = H(sinceLaunch: "1-6h", sinceWake: nil, windows: [], thermal: "nominal", throttled: [MainThreadThrottle.locked])
        expectEqual([throttling.noteHang(lockedHang, now: day1)?.detailed, throttling.noteHang(lockedHang, now: day1)?.detailed], [true, false],
                    "节流记账: 被压着的每天另有名额")
        let unthrottled = (0..<4).map { _ in throttling.noteHang(base, now: day1) }
        expectEqual(unthrottled.map { $0?.detailed }, [true, true, true, false], "节流记账: 被压着的不占没被压着的名额")
        // 看门狗起采前问的名额(14 章决策 244):跟 noteHang 占名额同一个判法,不记账。
        expectEqual([slotsOff, slotsEmpty, [throttling.hasHangDetailSlot(throttled: false, now: day1),
                                            throttling.hasHangDetailSlot(throttled: true, now: day1),
                                            throttling.hasHangDetailSlot(throttled: false, now: day1.addingTimeInterval(86_400))]],
                    [[false, false], [true, true], [false, false, true]],
                    "节流记账: 起采前问名额,遥测关着没有,两类各自满了没有,换一天又有")
        var throttledDay = throttling.completedDays(before: d2).first
        expectEqual([throttledDay?.hangs, throttledDay?.throttledHangs], [6, 2], "节流记账: 次数照记,被压着的另记")
        expectEqual(throttledDay?.hangDetails.map { $0.throttled != nil }, [true, false, false, false], "节流记账: 概况各占各的名额")
        func mark(_ hang: Ticket?, _ reasons: [String]) {
            if let hang { throttling.markHangThrottled(reasons, for: hang) }
        }
        mark(unthrottled.last ?? nil, [MainThreadThrottle.locked])
        throttledDay = throttling.completedDays(before: d2).first
        expectEqual([throttledDay?.throttledHangs, throttledDay?.hangDetails.filter { $0.throttled != nil }.count], [3, 1],
                    "节流记账: 没占到名额的那次后来被压着,只补次数")
        // 名额占满之后只加次数的(锁屏一夜被压着的那一串)不每次当场写盘,攒着延后写(14 章决策 231)。
        let writesBeforeCountOnly = throttling.queuedWrites
        for _ in 0..<20 { _ = throttling.noteHang(lockedHang, now: day1) }
        expectEqual([throttling.queuedWrites - writesBeforeCountOnly, throttling.completedDays(before: d2).first?.hangs], [0, 26],
                    "节流记账: 名额占满后只加次数的不当场写盘,内存里次数照加")
        throttling.waitForPendingWrites()
        expectEqual(UserDefaults.standard.data(forKey: throttleKey)
                        .flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }?.first?.hangs, 26,
                    "节流记账: 攒着的次数延后一起落盘")
        throttling.clear()
        throttling.noteHang(nil, now: day1)
        let lateThrottled = throttling.noteHang(base, now: day1)
        mark(lateThrottled, [MainThreadThrottle.locked])
        mark(lateThrottled, [MainThreadThrottle.locked, MainThreadThrottle.lowPriority])
        finish(throttling, lateThrottled, 20)
        throttledDay = throttling.completedDays(before: d2).first
        expectEqual(throttledDay?.throttledHangs, 1, "节流记账: 卡住之后才被压着,补进次数只补一次")
        expectEqual(throttledDay?.hangDetails.first?.throttled, [MainThreadThrottle.locked, MainThreadThrottle.lowPriority],
                    "节流记账: 概况补上标记(并起来的全部)")
        expectEqual(throttledDay?.hangDetails.first?.duration, "10-30s", "节流记账: 补过标记之后恢复照样补时长")
        mark(throttling.noteHang(nil, now: day1), [MainThreadThrottle.locked])
        expectEqual(throttling.completedDays(before: d2).first?.throttledHangs, 2, "节流记账: 不带概况的那次后补次数,不碰旧的一条")
        let beforeClear = throttling.noteHang(nil, now: day1)
        throttling.clear()
        mark(beforeClear, [MainThreadThrottle.locked])
        expectEqual(throttling.completedDays(before: d2), [], "节流记账: 清空之后不凭空补出一天")
        _ = throttling.noteHang(lockedHang, now: day1)
        mark(throttling.noteHang(base, now: day1), [MainThreadThrottle.locked])
        expectEqual((0..<3).map { _ in throttling.noteHang(base, now: day1)?.detailed }, [true, true, false],
                    "节流记账: 后补成被压着的那条仍占着名额,两类合计不超过上限之和")
        expectEqual(throttling.completedDays(before: d2).first?.hangDetails.count,
                    TelemetryActivity.maxHangDetailsPerDay + TelemetryActivity.maxThrottledHangDetailsPerDay, "节流记账: 概况每天最多 3 + 1 条")
        throttling.clear()
        throttling.waitForPendingWrites()
    }

    do {
        print("\n== 遥测:卡顿概况里的设置页 ==")
        // 名单 = 深链的每一页 + 有分段的页的每个分段(取跟存的值同名的那个链接名,别名不算)。`linked-platforms` 不是一页:
        // 它进上次停留的平台页,报的是那一页(14 章决策 318)。
        let pagePaths = SettingsDeepLink.tabNames + SettingsDeepLink.Account.allCases.map { "account/" + $0.rawValue }
            + ["software-update", "lastfm-suggestions", "labs", SettingsDeepLink.lyricPluginsPath]
        expectEqual(H.settingsPages.contains(SettingsDeepLink.linkedPlatformsPath), false, "设置页: 「关联平台」没有自己的页面,不在名单里")
        func linkName(_ value: String) -> String {
            value.reduce(into: "") { out, ch in out += ch.isUppercase ? "-" + ch.lowercased() : String(ch) }
        }
        var derived = pagePaths
        for (page, entry) in SettingsDeepLink.sectionTable.sorted(by: { $0.key < $1.key }) {
            for value in Set(entry.values.values).sorted() {
                expectEqual(entry.values[linkName(value)], value, "设置页: \(page) 的分段 \(value) 有同名的链接名")
                derived.append(page + "/" + linkName(value))
            }
        }
        expectEqual(H.settingsPages.sorted(), derived.sorted(), "设置页: 名单 = 深链的每一页 + 每个分段(深链加了页或分段,这份名单和 Worker 要跟着加)")
        expectEqual(Set(H.settingsPages).count, H.settingsPages.count, "设置页: 名单不重复")
        expectEqual(pagePaths.filter { SettingsDeepLink(path: $0) == nil }, [], "设置页: 每一页都是认得出的深链路径")
        expectEqual([H.settingsPage(path: "account/lastfm", section: "stats"), H.settingsPage(path: "appearance", section: "menuBar"),
                     H.settingsPage(path: "appearance", section: "overlay"), H.settingsPage(path: "appearance", section: "lyricsWindow"),
                     H.settingsPage(path: "lyrics", section: "fetch"), H.settingsPage(path: "account/lastfm", section: "onThisDay")],
                    ["account/lastfm/stats", "appearance/menu-bar", "appearance/overlay", "appearance/lyrics-window", "lyrics/fetch",
                     "account/lastfm/on-this-day"], "设置页: 分段取值换成深链里的正名,不取别名")
        expectEqual([H.settingsPage(path: "lyrics", section: "bogus"), H.settingsPage(path: "general", section: nil),
                     H.settingsPage(path: "general", section: "x"), H.settingsPage(path: "account/bark", section: nil),
                     H.settingsPage(path: "nope", section: nil), H.settingsPage(path: "/Users/me", section: "stats")],
                    ["lyrics", "general", "general", "account/bark", nil, nil], "设置页: 分段认不出只报到页,页认不出不报")
        let unmapped = SettingsDeepLink.sectionTable.flatMap { page, entry in
            entry.values.values.filter { value in
                H.settingsPage(path: page, section: value).map { !$0.hasPrefix(page + "/") || !H.settingsPages.contains($0) } ?? true
            }.map { page + ":" + $0 }
        }
        expectEqual(unmapped, [], "设置页: 每个分段取值都报得出名单里的「页/分段」")

        let snapshot = SettingsPageSnapshot()
        snapshot.set("account/lastfm/stats")
        let kept = snapshot.current
        snapshot.set("/Users/me/Music")
        let unknown = snapshot.current
        snapshot.set("lyrics/display")
        let changed = snapshot.current
        snapshot.set(nil)
        expectEqual([kept, unknown, changed, snapshot.current], ["account/lastfm/stats", nil, "lyrics/display", nil],
                    "设置页快照: 换页时写进去、读得回来,名单外的记成空,关窗清空")

        let slot = Slot()
        let dog = MainThreadWatchdog(probeInterval: 60, stallThreshold: 60, sampleAfter: 60, hangAfter: 60, onEvent: { _ in })
        SettingsPageSnapshot.shared.set("account/lastfm/stats")
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            slot.page = dog.currentHangContext().settingsPage
            done.signal()
        }
        // 交到就返回;上限只在概况真去问主线程(主线程正卡在这里)时才等得满。
        let answered = done.wait(timeout: .now() + 2) == .success
        expectEqual([Thread.isMainThread, answered], [true, true], "设置页: 主线程卡住时,看门狗不问主线程就算得出概况")
        expectEqual(answered ? slot.page : nil, "account/lastfm/stats", "设置页: 概况带上快照里的设置页")
        if answered {
            SettingsPageSnapshot.shared.set(nil)
            expectEqual(dog.currentHangContext().settingsPage, nil, "设置页: 设置窗口关着时概况不带")
        }
        expectEqual([MainThreadWatchdog.settingsPageLogNote("account/lastfm/stats"), MainThreadWatchdog.settingsPageLogNote(nil)],
                    [" (settings page account/lastfm/stats)", ""], "设置页: 日志行尾带页名,窗口关着时不带")
        expectEqual([MainThreadWatchdog.settingsPageLogNote("appearance/notch", layouts: 1),
                     MainThreadWatchdog.settingsPageLogNote("appearance/notch", layouts: 1_204),
                     MainThreadWatchdog.settingsPageLogNote(nil, layouts: 3), MainThreadWatchdog.settingsPageLogNote(nil, layouts: nil)],
                    [" (settings page appearance/notch, 1 layout)", " (settings page appearance/notch, 1204 layouts)", " (settings 3 layouts)", ""],
                    "设置页布局: 日志行尾带页名和布局次数,都没有时不带")

        // 设置页列布局次数(14 章决策 347):投探测时记起点,报卡顿 / 恢复时取差值;窗口关着又没排过不报,开着时 0 也报。
        expectEqual([H.settingsLayouts(from: 10, to: 12, settingsOpen: true), H.settingsLayouts(from: 10, to: 10, settingsOpen: true),
                     H.settingsLayouts(from: 10, to: 10, settingsOpen: false), H.settingsLayouts(from: 10, to: 13, settingsOpen: false),
                     H.settingsLayouts(from: nil, to: 13, settingsOpen: true), H.settingsLayouts(from: 10, to: nil, settingsOpen: true),
                     H.settingsLayouts(from: 10, to: 9, settingsOpen: true),
                     H.settingsLayouts(from: 0, to: UInt64(H.maxSettingsLayouts) * 3, settingsOpen: true)],
                    [2, 0, nil, 3, nil, nil, nil, H.maxSettingsLayouts],
                    "设置页布局: 取差值,窗口关着且没排过时不报,读不到或倒退不报,封顶")
        let counter = SettingsLayoutCounter()
        let counterStart = counter.count
        DispatchQueue.concurrentPerform(iterations: 4) { _ in for _ in 0..<250 { counter.tick() } }
        expectEqual([counterStart, counter.count], [0, 1_000], "设置页布局: 计数器多线程加也不丢")
        let oldHang = #"{"duration":"5-10s","since_launch":"<1m","windows":["settings"],"thermal":"nominal","stack":[]}"#
        expectEqual((try? JSONDecoder().decode(H.self, from: Data(oldHang.utf8))).map { $0.settingsPage == nil }, true,
                    "设置页: 旧版本存下的概况没有设置页")
        var withPage = H(sinceLaunch: "<1m", sinceWake: nil, windows: ["settings"], thermal: "nominal")
        withPage.settingsPage = "account/lastfm/stats"
        expectEqual((try? JSONEncoder().encode(withPage)).flatMap { try? JSONDecoder().decode(H.self, from: $0) }, withPage,
                    "设置页: 概况能存能读")
        withPage.settingsLayouts = 37
        let layoutJSON = (try? JSONEncoder().encode(withPage)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual([layoutJSON?["settings_layouts"] as? Int, (try? JSONDecoder().decode(H.self, from: Data(oldHang.utf8)))?.settingsLayouts],
                    [37, nil], "设置页布局: 概况编码成 settings_layouts,旧版本存下的没有")
        // 主线程运行状态、优先级、看门狗晚醒(14 章决策 388)。
        var scheduling = HangScheduling()
        scheduling.observe(runState: .running, priority: 31)
        scheduling.noteTick(due: 10, now: 10.25)
        withPage.note(scheduling)
        let schedulingJSON = (try? JSONEncoder().encode(withPage)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual([schedulingJSON?["main_thread_state"] as? String, (schedulingJSON?["main_thread_priority"] as? Int).map(String.init),
                     (schedulingJSON?["watchdog_late_ms"] as? Int).map(String.init)], ["running", "31", "250"], "主线程状态: 三项编码成概况的三个键")
        withPage.note(HangScheduling())
        let oldDecoded = try? JSONDecoder().decode(H.self, from: Data(oldHang.utf8))
        expectEqual([withPage.mainThreadState, oldDecoded?.mainThreadState, oldDecoded?.mainThreadPriority.map(String.init),
                     oldDecoded?.watchdogLateMilliseconds.map(String.init)], ["running", nil, nil, nil], "主线程状态: 没读到的不改已记下的,旧版本存下的没有")
    }

    do {
        print("\n== 遥测:歌曲语言 ==")
        expectEqual([TelemetrySongLanguage(script: .chinese, text: ""), TelemetrySongLanguage(script: .cantonese, text: ""), TelemetrySongLanguage(script: .japanese, text: ""),
                     TelemetrySongLanguage(script: .korean, text: ""), TelemetrySongLanguage(script: .russian, text: ""), TelemetrySongLanguage(script: .thai, text: "")],
                    [.zh, .yue, .ja, .ko, .ru, .th], "语言: 按整首文字种类分档")
        expectEqual(TelemetrySongLanguage(script: .unsupportedCyrillic, text: ""), .other, "语言: 认不出的西里尔字母算其他")
        expectEqual(TelemetrySongLanguage(script: .other, text: "I walk alone through the city lights tonight\nAnd I never want to go home again"), .en,
                    "语言: 拉丁字母的英语歌")
        expectEqual(TelemetrySongLanguage(script: .other, text: "Je ne regrette rien, ni le bien qu'on m'a fait\nNi le mal, tout ça m'est bien égal"), .fr,
                    "语言: 拉丁字母的法语歌")
        expectEqual(TelemetrySongLanguage(script: .other, text: "Despacito, quiero respirar tu cuello despacito\nDeja que te diga cosas al oído"), .es,
                    "语言: 拉丁字母的西班牙语歌")
        expectEqual(TelemetrySongLanguage(script: .other, text: "Nakupenda sana mpenzi wangu, siku zote nitakuwa nawe\nUsiku na mchana moyo wangu ni wako"), .other,
                    "语言: 系统不认识的语言没把握,算其他")
        expectEqual(TelemetrySongLanguage(script: .other, text: "Kimi no na wa nan desu ka\nSora ni kagayaku hoshi no you ni\nZutto soba ni ite hoshii"), .other,
                    "语言: 日语罗马字不算成印尼语")
        expectEqual(TelemetrySongLanguage(script: .arabic, text: ""), .ar, "语言: 阿拉伯字母只记文字种类")
        expectEqual(Set(TelemetrySongLanguage.recognized.values).isSubset(of: Set(TelemetrySongLanguage.allCases)), true,
                    "语言: 系统认的语言都在档里")
        let engine = LyricsSyncEngine()
        expectEqual(engine.telemetryLanguage, nil, "语言: 没歌词时不判")
        _ = engine.load(lyrics: "[00:00.00]作词 : Someone\n[00:01.00]作曲 : Someone\n[00:10.00]I walk alone through the city lights tonight\n[00:15.00]And I never want to go home again\n[00:20.00]Hold me close until the morning comes",
                        lyricsTr: "", lyricsRoma: "", lyricsYRC: "")
        expectEqual(engine.telemetryLanguage, .en, "语言: 英文歌开头的中文署名行不算")
        _ = engine.load(lyrics: "[00:10.00]海阔天空在勇敢以后\n[00:15.00]要拿执着将命运的锁打破", lyricsTr: "", lyricsRoma: "", lyricsYRC: "",
                        songIsCantonese: true)
        expectEqual(engine.telemetryLanguage, .yue, "语言: 粤语按引擎真值")
    }

    do {
        print("\n== 遥测:安装渠道、改过的设置、缺的权限 ==")
        expectEqual(Telemetry.installMethod(caskroomExists: true), "homebrew", "安装渠道: Caskroom 里有就是 Homebrew")
        expectEqual(Telemetry.installMethod(caskroomExists: false), "direct", "安装渠道: 其余记 direct")
        expectEqual(Telemetry.caskroomPaths.allSatisfy { $0.hasSuffix("/Caskroom/lyrimuse") }, true, "安装渠道: 两个 Homebrew 位置")
        let set1: Set<String> = ["b", "a", "c"], set2: Set<String> = ["c", "a", "b"]
        expectEqual(Telemetry.settingFingerprint(set1), Telemetry.settingFingerprint(set2), "设置比较: 集合按元素排序,顺序不影响")
        expectEqual(Telemetry.settingFingerprint(["y": 2, "x": 1]), Telemetry.settingFingerprint(["x": 1, "y": 2]),
                    "设置比较: 字典按键排序")
        expectEqual(Telemetry.settingFingerprint(Optional<Int>.none), "nil", "设置比较: 空的可选值")
        expectEqual(Telemetry.settingFingerprint(Optional(3)), "3", "设置比较: 可选值拆开")
        expectEqual(Telemetry.settingFingerprint(1.5), "1.5", "设置比较: 普通值原样")
        expectEqual(Telemetry.changedSettings(current: ["a": "1", "b": "2", "c": "3"], defaults: ["a": "1", "b": "9", "d": "4"]),
                    ["b"], "改过的设置: 只发跟默认不一样的,两边都有的才比")
        let appNow = TelemetrySettingSnapshot([("lyricsChineseVariant", "simplified"), ("count", 2), ("shared", "app"),
                                               ("lyricsChineseVariant", "traditional")])
        let storeNow = TelemetrySettingSnapshot([("networkProxy", "manual"), ("shared", "store"), ("lyricsChineseVariant", "off"),
                                                 ("digestTemplate", "free text")])
        let appDefault = TelemetrySettingSnapshot([("lyricsChineseVariant", "off"), ("count", 2), ("shared", "app")])
        let storeDefault = TelemetrySettingSnapshot([("networkProxy", "auto"), ("shared", "other"), ("digestTemplate", "free text")])
        expectEqual(appNow.fingerprints(), ["lyricsChineseVariant": "simplified", "count": "2", "shared": "app"],
                    "设置快照: 同名的取排前面的")
        expectEqual(storeNow.choices(), ["networkProxy": "manual", "lyricsChineseVariant": "off"], "设置快照: 取值只留名单里的")
        let compareBox = CompareBox(), compareDone = DispatchSemaphore(value: 0)
        Task.detached {
            compareBox.value = await TelemetrySettingSnapshot.compare(current: [appNow, storeNow], defaults: [appDefault, storeDefault])
            compareDone.signal()
        }
        // 主线程在这里堵着等:compare 要是排进主线程,就等不到结果。
        let comparedWhileMainBusy = compareDone.wait(timeout: .now() + 5) == .success
        expectEqual([Thread.isMainThread, comparedWhileMainBusy], [true, true],
                    "设置快照: 主线程堵着时照样比得完,写指纹、认取值不排进主线程(14 章决策 298)")
        expectEqual(compareBox.value?.changed, ["lyricsChineseVariant", "networkProxy"],
                    "设置快照: 几份并成一份再比,同名的取排前面那份(App 的)")
        expectEqual(compareBox.value?.choices, ["lyricsChineseVariant": "simplified", "networkProxy": "manual"],
                    "设置快照: 当前取值同样排前面那份算数")
        let many = Dictionary(uniqueKeysWithValues: (0..<300).map { (String(format: "k%03d", $0), "1") })
        let manyDefaults = many.mapValues { _ in "0" }
        expectEqual(Telemetry.changedSettings(current: many, defaults: manyDefaults),
                    Array(many.keys.sorted().prefix(Telemetry.maxChangedSettings)), "改过的设置: 排好序再截上限")
        expectEqual(Telemetry.permissionTag(.automation, .appleMusic), "automation.apple_music", "缺的权限: 种类.播放器")
        expectEqual(Telemetry.permissionTag(.fullDisk, .qqMusic), "full-disk." + PlaybackPlayer.qqMusic.rawValue, "缺的权限: 完全磁盘访问")
        func features(off: [String]) -> String {
            let value = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: off,
                                          translation: false, romanization: false, machineTranslation: false, accounts: [],
                                          trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false)
            let json = (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return json.range(of: #""lyrics_sources_off":\[[^\]]*\]"#, options: .regularExpression).map { String(json[$0]) } ?? ""
        }
        let f = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                                  translation: false, romanization: false, machineTranslation: false, accounts: [],
                                  trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false,
                                  installMethod: "direct",
                                  settingsChanged: ["zeta", "alpha"], permissionsMissing: ["b.x", "a.x"])
        expectEqual(f.settingsChanged, ["alpha", "zeta"], "改过的设置: 排好序")
        expectEqual(f.permissionsMissing, ["a.x", "b.x"], "缺的权限: 排好序")
        let fJSON = (try? JSONEncoder().encode(f)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(features(off: ["unison", "netease", "plugin:abc", "bogus"]), #""lyrics_sources_off":["netease","unison"]"#,
                    "负载: 关掉的歌词源只报内置的固定名字")
        expectEqual([features(off: []), fJSON.contains("lyrics_sources_enabled") ? "旧字段" : ""], [#""lyrics_sources_off":[]"#, ""],
                    "负载: 一个没关报空数组,不再发个数")
        expectEqual(fJSON.contains(#""install_method":"direct""#),
                    true, "负载: 安装渠道")
        let formats = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                                        translation: false, romanization: false, machineTranslation: false, accounts: [],
                                        trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false,
                                        lyricsWordFormats: ["ttml", "enhanced-lrc", "bogus", "ttml", "yrc"])
        expectEqual(formats.lyricsWordFormats, ["ttml", "enhanced-lrc", "yrc"], "逐字歌词格式: 保持设置里的顺序(第一个是主格式),去掉认不得的和重复的")
        expectEqual(LyricsWordFormat.allCases.map(\.rawValue).allSatisfy {
            TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                              translation: false, romanization: false, machineTranslation: false, accounts: [],
                              trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false,
                              lyricsWordFormats: [$0]).lyricsWordFormats == [$0]
        }, true, "逐字歌词格式: 每种格式都发得出去")
        let formatsJSON = (try? JSONEncoder().encode(formats)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(formatsJSON.contains(#""lyrics_word_formats":["ttml","enhanced-lrc","yrc"]"#), true, "负载: 逐字歌词格式")

        // 「顺序优先」的顺序表:新版本的源补在末尾、落在「播放器自带歌词」后面的,不算改过。
        let own = TelemetryLyricsOrder.playerLocal
        let sources = ["kugou", "netease", "qq", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda", "vibe", "genie",
                       "petitlyrics", "zing", "megalobiz", "betterlyrics", "unison"]
        let order = sources + [own]
        func untouched(_ value: [String]) -> Bool { TelemetryLyricsOrder.comparable(value, defaultOrder: order) == order }
        func ownAfter(_ last: String) -> [String] {
            let at = sources.firstIndex(of: last)! + 1
            return Array(sources[..<at]) + [own] + sources[at...]
        }
        expectEqual([order, ownAfter("megalobiz"), ownAfter("betterlyrics"), ownAfter("petitlyrics"), ownAfter("genie")].map(untouched),
                    [true, true, true, true, true], "歌词源顺序: 从哪一版升上来的,没动过的都当成没改")
        var swapped = ownAfter("megalobiz"); swapped.swapAt(0, 1)
        var swappedTail = ownAfter("megalobiz"); swappedTail.swapAt(swappedTail.count - 1, swappedTail.count - 2)
        expectEqual([swapped, swappedTail, ownAfter("vibe"), ["unison"] + sources.dropLast() + [own], [own] + sources].map(untouched),
                    [false, false, false, false, false], "歌词源顺序: 换过前后、把播放器自带歌词拖到一直就有的源前面,都算改过")
        expectEqual(TelemetryLyricsOrder.comparable(swapped, defaultOrder: order), swapped, "歌词源顺序: 改过的原样拿去比")
        // 以后加的源插在默认顺序中间也认得:老用户那份照样只是补在末尾。
        let later = Array(sources[..<3]) + ["newsource"] + sources[3...] + [own]
        expectEqual(TelemetryLyricsOrder.comparable(sources + [own, "newsource"], defaultOrder: later), later, "歌词源顺序: 新源在默认顺序里排在中间")
    }

    do {
        print("\n== 遥测:窗口布局轮数超限 ==")
        // AppKit 原话(本机 macOS 27.0 复现里异常预处理器抓到的,窗口描述那行原样)。
        let real = "The window has been marked as needing another Update Constraints in Window pass, but it has already had more Update Constraints in Window passes than there are views in the window. \n<NSWindow: 0x77cad54280> 0x28856 (165974) {{200, 200}, {200, 132}} en"
        expectEqual(D.parse(reason: real), D.Event(pass: "update-constraints", windowClass: "NSWindow", windowNumber: 165974),
                    "超限: 认出 pass、窗口类名、窗口编号")
        let layout = "The window has been marked as needing another Layout pass, but it has already had 3 Layout passes. \n<SwiftUI.AppKitWindow: 0x1> 0x9 (9) {{0, 0}, {1, 1}} en"
        expectEqual(D.parse(reason: layout), D.Event(pass: "layout", windowClass: "SwiftUI.AppKitWindow", windowNumber: 9), "超限: 固定轮数那种写法、布局 pass")
        expectEqual(D.parse(reason: "The window has been marked as needing another Display pass, but … \n<lyri muse/../x\u{1F600}: 0x1>")?.windowClass,
                    "lyrimuse..x", "超限: 类名只留字母数字和 _ . $")
        expectEqual(D.parse(reason: "The window has been marked as needing another Foo pass, x")?.pass, "other", "超限: 认不出的 pass 归 other")
        expectEqual(D.parse(reason: "The window has been marked as needing another Foo pass, x")?.windowClass, "unknown", "超限: 没有窗口描述时类名 unknown")
        expectEqual(D.parse(reason: "*** -[__NSArrayM objectAtIndex:]: index 3 beyond bounds"), nil, "超限: 别的异常不认")
        expectEqual(Set(D.passes), ["update-constraints", "layout", "display", "other"], "超限: pass 取值名单")

        let key = "np:selftest.layout-limit.\(getpid())"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let activity = TelemetryActivity(defaults: .standard, key: key)
        let day1 = Date(timeIntervalSince1970: 1_793_300_000)
        let d2 = Telemetry.day(day1.addingTimeInterval(86_400))
        activity.noteLayoutLimit(window: "onboarding", windowClass: "SwiftUI.AppKitWindow", pass: "layout", now: day1)
        expectEqual(activity.completedDays(before: d2), [], "超限记账: 遥测关着不记")
        activity.isRecording = true
        for _ in 0..<3 { activity.noteLayoutLimit(window: "onboarding", windowClass: "SwiftUI.AppKitWindow", pass: "layout", now: day1) }
        activity.noteLayoutLimit(window: nil, windowClass: "NSPanel", pass: "update-constraints", now: day1)
        for i in 0..<10 { activity.noteLayoutLimit(window: nil, windowClass: "C\(i)", pass: "layout", now: day1) }
        let limits = activity.completedDays(before: d2).first?.layoutLimits ?? []
        expectEqual(limits.first, TelemetryLayoutLimit(window: "onboarding", windowClass: "SwiftUI.AppKitWindow", pass: "layout", count: 3),
                    "超限记账: 同一种只加次数")
        expectEqual(limits.count, TelemetryActivity.maxLayoutLimitsPerDay, "超限记账: 每天最多记几种")
        let writesBefore = activity.queuedWrites
        for _ in 0..<500 { activity.noteLayoutLimit(window: "onboarding", windowClass: "SwiftUI.AppKitWindow", pass: "layout", now: day1) }
        expectEqual(activity.queuedWrites - writesBefore, 0, "超限记账: 振荡时同一种只加次数,不每次写盘(攒着延后写)")
        expectEqual(activity.completedDays(before: d2).first?.layoutLimits.first?.count, 503, "超限记账: 延后写之前读到的次数也是新的")
        activity.waitForPendingWrites()
        let stored = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }
        expectEqual(stored?.first?.layoutLimits.first?.count, 503, "超限记账: 延后的那次写盘带上攒下的次数")
        for _ in 0..<7 { activity.noteLayoutLimit(window: "onboarding", windowClass: "SwiftUI.AppKitWindow", pass: "layout", now: day1) }
        let pendingBeforeFlush = activity.hasPendingWrites
        let flushed = DispatchSemaphore(value: 0)
        let flushQueue = DispatchQueue(label: "selftest.telemetry-flush")
        activity.flushPendingWrites(timeout: 2, notifying: flushQueue) { flushed.signal() }
        let flushedInTime = flushed.wait(timeout: .now() + 2) == .success
        let afterFlush = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) }
        expectEqual([pendingBeforeFlush, flushedInTime, activity.hasPendingWrites], [true, true, false],
                    "超限记账: 退出用的 flushPendingWrites 把攒着的延后写当场写掉,写完回调、不留没落盘的")
        expectEqual(afterFlush?.first?.layoutLimits.first?.count, 510, "超限记账: 退出前写掉的那次带上攒下的次数")
        // 当天记满几种之后新的一种、次数封顶之后,数据不变就不写盘,也不排延后写(14 章决策 231)。
        let writesWhenFull = activity.queuedWrites
        for _ in 0..<500 { activity.noteLayoutLimit(window: nil, windowClass: "Unlisted", pass: "display", now: day1) }
        expectEqual([activity.queuedWrites - writesWhenFull, activity.hasPendingWrites ? 1 : 0], [0, 0],
                    "超限记账: 记满几种之后新的一种每帧都来,不写盘")
        for _ in 0..<10_000 { activity.noteLayoutLimit(window: nil, windowClass: "NSPanel", pass: "update-constraints", now: day1) }
        activity.waitForPendingWrites()
        let writesWhenCapped = activity.queuedWrites
        for _ in 0..<200 { activity.noteLayoutLimit(window: nil, windowClass: "NSPanel", pass: "update-constraints", now: day1) }
        expectEqual([activity.queuedWrites - writesWhenCapped, activity.hasPendingWrites ? 1 : 0,
                     activity.completedDays(before: d2).first?.layoutLimits.first { $0.windowClass == "NSPanel" }?.count],
                    [0, 0, 10_000], "超限记账: 次数封顶之后不再写盘")
        let json = (try? JSONEncoder().encode(limits.first)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(json.contains("\"class\":\"SwiftUI.AppKitWindow\"") && json.contains("\"window\":\"onboarding\""), true, "超限记账: 键名 class / window")
        let old = #"{"day":"2026-11-01","players_played":[],"hangs":0}"#
        expectEqual((try? JSONDecoder().decode(TelemetryActivityDay.self, from: Data(old.utf8)))?.layoutLimits, [],
                    "超限记账: 旧版本存下的活动没有这一项也读得出")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func text(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        expectEqual(sourceHas(sourceBody("public static func install()", in: text("LyrimuseCore/Diagnostics/SwallowedExceptionGuard.swift")),
                              "DisplayCycleLimit.noteThrown(reason: exception.reason)"), true, "超限(契约): 异常预处理器把主线程异常交给它认")
        expectEqual(sourceHas(sourceBody("func applicationWillFinishLaunching(_ notification: Notification)", in: text("lyrimuse/AppDelegate.swift")),
                              "DisplayCycleLimit.onLimitReached = { event in"), true, "超限(契约): App 启动时接上记账")
        let terminate = sourceBody("func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {",
                                   in: text("lyrimuse/AppDelegate.swift"))
        expectEqual(sourceHas(terminate, "guard saveConfig || TelemetryActivity.shared.hasPendingWrites || sendingFirstDay || endingLiveActivity else { return .terminateNow }")
                    && sourceHas(terminate, "TelemetryActivity.shared.flushPendingWrites(timeout: 1) {")
                    && !terminate.contains("waitForPendingWrites"), true,
                    "超限(契约): 退出前把遥测攒着的写盘写掉,主线程只异步等、最多 1 秒(同步等会跟写盘互相等死)")
    }

    do {
        print("\n== 遥测:全默认设置用的内存偏好 ==")
        // 同一串读写分别对真的偏好(标准域、带 pid 的键)和内存偏好做一遍,按类型取回来的值要一样。
        let real = UserDefaults.standard
        let prefsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        func k(_ name: String) -> String { "selftest.inMemory.\(getpid()).\(name)" }
        let written = ["b", "i", "d", "s", "numStr", "arr", "mixed", "data", "dict", "over", "rm", "nil"].map(k)
        defer { written.forEach(real.removeObject(forKey:)) }
        let memory = InMemoryUserDefaults.make()!
        for d in [real, memory] {
            d.register(defaults: [k("reg"): 7, k("over"): "registered"])
            d.set(true, forKey: k("b")); d.set(5, forKey: k("i")); d.set(2.5, forKey: k("d"))
            d.set("hello", forKey: k("s")); d.set("12", forKey: k("numStr")); d.set(["x", "y"], forKey: k("arr")); d.set(["x", 1] as [Any], forKey: k("mixed"))
            d.set(Data([1, 2]), forKey: k("data")); d.set(["k": "v"], forKey: k("dict")); d.set("mine", forKey: k("over"))
            d.set("gone", forKey: k("rm")); d.removeObject(forKey: k("rm")); d.set(nil, forKey: k("nil"))
        }
        for d in [real, memory] {
            let tag = d === memory ? "内存" : "真域"
            expectEqual(d.bool(forKey: k("b")), true, "内存偏好(\(tag)): bool")
            expectEqual(d.object(forKey: k("i")) as? Double, 5, "内存偏好(\(tag)): 存整数按 Double 取得到")
            expectEqual(d.object(forKey: k("b")) as? Bool, true, "内存偏好(\(tag)): object as? Bool")
            expectEqual(d.integer(forKey: k("d")), 2, "内存偏好(\(tag)): integer 截断")
            expectEqual(d.string(forKey: k("s")), "hello", "内存偏好(\(tag)): string")
            expectEqual(d.integer(forKey: k("numStr")), 12, "内存偏好(\(tag)): 数字字符串按整数取")
            expectEqual(d.string(forKey: k("i")), "5", "内存偏好(\(tag)): 数按字符串取")
            expectEqual(d.stringArray(forKey: k("arr")), ["x", "y"], "内存偏好(\(tag)): stringArray")
            expectEqual(d.stringArray(forKey: k("mixed")) == nil, true, "内存偏好(\(tag)): 混了别的类型的数组不算字符串数组")
            expectEqual(d.array(forKey: k("mixed"))?.count, 2, "内存偏好(\(tag)): array")
            expectEqual(d.data(forKey: k("data")), Data([1, 2]), "内存偏好(\(tag)): data")
            expectEqual(d.dictionary(forKey: k("dict")) as? [String: String], ["k": "v"], "内存偏好(\(tag)): dictionary")
            expectEqual(d.integer(forKey: k("reg")), 7, "内存偏好(\(tag)): 注册域的值")
            expectEqual(d.string(forKey: k("over")), "mine", "内存偏好(\(tag)): 写过的值压过注册域")
            expectEqual(d.object(forKey: k("rm")) == nil && d.object(forKey: k("nil")) == nil, true, "内存偏好(\(tag)): 删掉 / 写 nil")
            expectEqual(d.bool(forKey: k("missing")) || d.integer(forKey: k("missing")) != 0 || d.string(forKey: k("missing")) != nil, false,
                        "内存偏好(\(tag)): 没有的键取默认零值")
        }
        let leaked = ((try? FileManager.default.contentsOfDirectory(atPath: prefsDir.path)) ?? [])
            .filter { $0.hasPrefix(LyrimuseIdentity.bundleIdentifier + ".in-memory-") }
        expectEqual(leaked, [], "内存偏好: 不建偏好文件")
        memory.set("only here", forKey: k("private"))
        expectEqual(real.object(forKey: k("private")) == nil, true, "内存偏好: 不碰标准域")
    }

    do {
        print("\n== 遥测:负载键名(跟 Worker 对得上)==")
        let env = TelemetryEnvironment(appVersion: "1", build: "1", osVersion: "26.1", arch: "arm64",
                                       uiLanguage: "en", systemLanguage: "en")
        let features = TelemetryFeatures(surfaces: ["notch", "overlay"], playersSelected: ["auto"], lyricsSourceMode: "smart",
                                         lyricsSourcesOff: ["vibe", "genie", "plugin:x", "vibe"], translation: true, romanization: false,
                                         machineTranslation: false, accounts: [], trustedPlayers: ["io.mpv"],
                                         webPlatforms: ["youtube-music"], showInDock: true, launchAtLogin: true,
                                         betaUpdates: false, installMethod: "homebrew",
                                         settingsChanged: ["notchGestures"], permissionsMissing: ["automation.apple_music"],
                                         lyricsWordFormats: ["ttml"], settingValues: ["menuBarIconStyle": "vinyl"],
                                         update: TelemetryUpdateStatus(autoCheck: true, autoDownload: false, pending: "1-3d",
                                                                       lastCheck: "available", location: "applications", uptime: "<1h"))
        let beat = TelemetryHeartbeat(installID: "i", day: "2026-10-31", env: env, features: features,
                                      activity: [TelemetryActivityDay(day: "2026-10-30")])
        func keys(_ value: some Encodable) -> [String] {
            guard let data = try? JSONEncoder().encode(value),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return obj.keys.sorted()
        }
        let beatKeys = keys(beat)
        expectEqual(beatKeys, ["activity", "day", "env", "features", "install_id", "v"], "心跳: 顶层键(判不出新装还是升级时不带 origin)")
        var withOrigin = beat
        withOrigin.origin = .existing
        expectEqual(keys(withOrigin), ["activity", "day", "env", "features", "install_id", "origin", "v"], "心跳: 判得出时带 origin")
        expectEqual(String(data: (try? JSONEncoder().encode(withOrigin)) ?? Data(), encoding: .utf8)?.contains(#""origin":"existing""#),
                    true, "心跳: origin 的取值")
        expectEqual(keys(env), ["app_version", "arch", "build", "os_version", "system_language", "ui_language"], "心跳: 取不到地区时 env 不带")
        var regional = env
        regional.systemRegion = "CN"
        expectEqual(keys(regional), ["app_version", "arch", "build", "os_version", "system_language", "system_region", "ui_language"],
                    "心跳: env 键")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let worker = (try? String(contentsOfFile: root.appendingPathComponent("../../telemetry-worker/src/index.js").path,
                                  encoding: .utf8)) ?? ""
        let hang = TelemetryHang(sinceLaunch: "<1m", sinceWake: "<1m", player: "spotify", windows: [], thermal: "fair")
        expectEqual(keys(hang), ["duration", "player", "since_launch", "since_wake", "stack", "thermal", "windows"], "卡顿概况: 键名")
        var throttledHang = hang
        throttledHang.throttled = [MainThreadThrottle.locked]
        expectEqual(keys(throttledHang).contains("throttled") && keys(TelemetryActivityDay(day: "2026-10-30")).contains("throttled_hangs"),
                    true, "卡顿概况: 被压着的带 throttled,每天的活动带 throttled_hangs")
        throttledHang.memoryPressure = HangMemory.warning
        throttledHang.pageins = 0
        throttledHang.mainCPUMilliseconds = 0
        expectEqual(Set(keys(throttledHang)).subtracting(keys(hang)).sorted(), ["main_cpu_ms", "memory_pressure", "pageins", "throttled"],
                    "卡顿概况: 读到内存情况和主线程 CPU 时间时带 memory_pressure、pageins、main_cpu_ms(0 也带),读不到时不带")
        var versionedHang = hang
        versionedHang.appVersion = "1.14.0"
        expectEqual(Set(keys(versionedHang)).subtracting(keys(hang)).sorted(), ["app_version"],
                    "卡顿概况: 带记卡顿时的版本 app_version,取不到时不带")
        var uuidHang = hang
        uuidHang.binaryUUID = "028DD9AD-3CB8-39B3-A9E1-ECDF809B6916"
        expectEqual(Set(keys(uuidHang)).subtracting(keys(hang)).sorted(), ["binary_uuid"],
                    "卡顿概况: 带记卡顿那个进程的主程序 UUID binary_uuid,读不到时不带")
        expectEqual(TelemetryHang.currentBinaryUUID.map { CrashReportSummary.normalizedUUID($0) == $0 } ?? false, true,
                    "卡顿概况: 读得到本进程主程序的 UUID(大写带连字符)")
        // 手拼的 64 位 Mach-O 头:一条别的加载命令,再一条 LC_UUID。
        func machO(magic: UInt32 = MH_MAGIC_64, uuid: [UInt8]) -> [UInt8] {
            func le(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
            let other = le(UInt32(LC_SOURCE_VERSION)) + le(16) + [UInt8](repeating: 0, count: 8)
            let uuidCommand = le(UInt32(LC_UUID)) + le(24) + uuid
            return le(magic) + le(0) + le(0) + le(0) + le(2) + le(UInt32(other.count + uuidCommand.count)) + le(0) + le(0)
                + other + uuidCommand
        }
        func parsed(_ bytes: [UInt8]) -> String? {
            bytes.withUnsafeBytes { TelemetryHang.machOUUID(header: $0.baseAddress!.assumingMemoryBound(to: mach_header.self)) }
        }
        let uuidBytes: [UInt8] = [0x02, 0x8D, 0xD9, 0xAD, 0x3C, 0xB8, 0x39, 0xB3, 0xA9, 0xE1, 0xEC, 0xDF, 0x80, 0x9B, 0x69, 0x16]
        expectEqual([parsed(machO(uuid: uuidBytes)), parsed(machO(uuid: [UInt8](repeating: 0, count: 16))),
                     parsed(machO(magic: MH_MAGIC, uuid: uuidBytes))],
                    ["028DD9AD-3CB8-39B3-A9E1-ECDF809B6916", nil, nil],
                    "主程序 UUID: 跳过别的加载命令取 LC_UUID;全 0、不是 64 位头的不认")
        var simulatedKeyHang = hang
        simulatedKeyHang.simulated = true
        expectEqual(Set(keys(simulatedKeyHang)).subtracting(keys(hang)).sorted(), ["simulated"],
                    "卡顿概况: 调试造的停顿带 simulated,真卡顿不带")
        var pagedHang = hang
        pagedHang.settingsPage = "lyrics/display"
        expectEqual(Set(keys(pagedHang)).subtracting(keys(hang)).sorted(), ["settings_page"],
                    "卡顿概况: 设置窗口开着时带 settings_page,关着不带")
        var threadedHang = hang
        let otherThread = TelemetryHang.OtherThread(name: "com.apple.NSEventThread", share: 50, stack: [])
        threadedHang.otherThreads = [otherThread]
        expectEqual(Set(keys(threadedHang)).subtracting(keys(hang)).sorted(), ["other_threads"],
                    "卡顿概况: 没恢复时带别的线程的栈 other_threads,没有时不带")
        var lockedHang = hang
        lockedHang.sinceUnlock = TelemetryHang.elapsedBuckets[0]
        lockedHang.displayAsleep = true
        expectEqual(Set(keys(lockedHang)).subtracting(keys(hang)).sorted(), ["display_asleep", "since_unlock"],
                    "卡顿概况: 解锁过带 since_unlock、屏幕熄着带 display_asleep,别的时候不带")
        expectEqual(sourceHas(worker, "since_unlock: oneOf(h.since_unlock, HANG_ELAPSED),")
                        && sourceHas(worker, "display_asleep: h.display_asleep === true ? 1 : null,"), true,
                    "Worker: 解锁后多久按分档收,熄屏只认 true")
        expectEqual(keys(otherThread), ["name", "share", "stack"], "卡顿概况: 别的线程的键名")
        expectEqual(worker.contains("const MAX_HANG_THREADS = \(TelemetryHang.maxOtherThreads);")
                        && worker.contains("const HANG_THREAD_NAME_RE = /^[A-Za-z0-9._-]{1,\(TelemetryHang.threadNameLimit)}$/;")
                        && sourceHas(worker, "other_threads: duration === \"\(TelemetryHang.unrecovered)\" ? cleanThreads(h.other_threads) : null,")
                        && sourceHas(worker, "h.binary_uuid, h.app_memory, h.other_threads && JSON.stringify(h.other_threads),\nh.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));")
                        && sourceHas(worker, "app_memory, other_threads,\nsince_unlock, display_asleep, settings_layouts, main_thread_state, main_thread_priority, watchdog_late_ms FROM hang_events WHERE day >= ?1 AND simulated IS NOT 1"),
                    true, "Worker: 别的线程的条数上限、名字规则跟 Core 一致,只收没恢复的卡顿带的,入库、统计读得到")
        expectEqual(sourceHas(worker, "settings_page: oneOf(h.settings_page, HANG_SETTINGS_PAGES),")
                        && sourceHas(worker, "h.main_cpu_ms, h.simulated, h.settings_page, h.binary_uuid, h.app_memory, h.other_threads && JSON.stringify(h.other_threads),\nh.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));")
                        && sourceHas(worker, "settings_page: countBy(parsed, (h) => settingsPageBucket(h)),"),
                    true, "Worker: 设置页按名单收、入库,统计带分布")
        expectEqual(sourceHas(worker, "simulated: h.simulated === true ? 1 : null,")
                        && sourceHas(worker, "FROM hang_events WHERE day >= ?1 AND simulated IS NOT 1")
                        && sourceHas(worker, "h.memory_pressure, h.pageins, h.main_cpu_ms, h.simulated, h.settings_page, h.binary_uuid, h.app_memory, h.other_threads && JSON.stringify(h.other_threads),\nh.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));")
                        && sourceHas(worker, "hangs + simulatedDetails));"),
                    true, "Worker: 模拟的卡顿概况照存(simulated = 1),统计读概况时跳过")
        expectEqual(sourceHas(worker, "binary_uuid: machoUUID(body.binary_uuid), simulated: body.simulated === true ? 1 : null,")
                        && sourceHas(worker, "exception_frames, binary_uuid, open_windows, settings_page FROM crashes WHERE day >= ?1 AND simulated IS NOT 1"),
                    true, "Worker: 崩溃收主程序 UUID;故意造的崩溃照存(simulated = 1),统计跳过")
        expectEqual(sourceHas(worker, "app_version: str(h.app_version, 32),") && sourceHas(worker, "h.app_version ?? e.app_version"), true,
                    "Worker: 卡顿概况的版本先取概况自己带的,旧版 App 不带时退回心跳的")
        expectEqual(sourceHas(worker, "binary_uuid: machoUUID(h.binary_uuid),")
                        && sourceHas(worker, "main_cpu_ms, settings_page, binary_uuid, app_memory, other_threads,\nsince_unlock, display_asleep, settings_layouts, main_thread_state, main_thread_priority, watchdog_late_ms FROM hang_events WHERE day >= ?1 AND simulated IS NOT 1")
                        && sourceHas(sourceBody("function hangSummary(parsed, withCatalog = false) {", in: worker), "...binaryUUIDCounts(list),"),
                    true, "Worker: 卡顿概况收主程序 UUID,卡在哪的表按类列出 UUID 各几次(行为单测在 telemetry-worker/test/hangs.test.mjs)")
        expectEqual(sourceHas(worker, "return quotaIPKey(request.headers.get(\"cf-connecting-ip\"));")
                    && sourceHas(worker, "env.INGEST_LIMITER.limit({ key: clientIP(request) })")
                    && !worker.contains("limit({ key: ip })"), true,
                    "Worker: 入口限流和按 IP 的硬限额都按 quotaIPKey 计(IPv6 取前缀),行为单测在 telemetry-worker/test")
        let fields = keys(regional) + keys(features) + keys(features.update!) + keys(TelemetryActivityDay(day: "2026-10-30")) + keys(throttledHang) + keys(pagedHang) + keys(threadedHang) + keys(lockedHang) + keys(otherThread)
            + ["install_id", "origin", "report_id", "exception_type", "termination_indicator", "frames", "exception_frames", "binary_uuid", "open_windows", "settings_page"]
            + TelemetryAction.allCases.map(\.rawValue)
        expectEqual(["install_method", "settings_changed", "permissions_missing", "lyrics_word_formats", "setting_values", "update"]
                        .allSatisfy(keys(features).contains),
                    true, "心跳: 功能快照带安装渠道、改过的设置、缺的权限、逐字歌词格式、多选一设置的取值、软件更新的现状")
        expectEqual(keys(features.update!), ["auto_check", "auto_download", "download_source", "last_check", "location", "pending", "source", "source_setting", "uptime"],
                    "心跳: 软件更新现状的键名")
        let missing = fields.filter { !worker.contains($0) }
        expectEqual(missing, [], "Worker: 认得 App 发的每个字段")
        // 卡顿概况的取值 Worker 按白名单收,名单跟 Core 不一致的那一档会被静默丢掉。
        func workerList(_ name: String) -> [String] {
            guard let line = worker.split(separator: "\n").first(where: { $0.hasPrefix("const \(name) = [") }) else { return [] }
            let text = String(line)
            let re = try? NSRegularExpression(pattern: #""([^"]+)""#)
            return (re?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
                .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }.sorted()
        }
        expectEqual([workerList("HANG_DURATIONS"), workerList("HANG_ELAPSED"), workerList("HANG_THERMAL"), workerList("HANG_WINDOWS")],
                    [TelemetryHang.durationBuckets.sorted(), TelemetryHang.elapsedBuckets.sorted(), TelemetryHang.thermalStates.sorted(),
                     TelemetryHang.windowTags.sorted()], "Worker: 卡顿概况的取值名单跟 Core 一致")
        expectEqual(workerList("HANG_THROTTLE"), MainThreadThrottle.reasons.sorted(), "Worker: 节流标记的取值名单跟 Core 一致")
        expectEqual(workerList("HANG_SETTINGS_PAGES"), TelemetryHang.settingsPages.sorted(),
                    "Worker: 设置页的取值名单跟 Core TelemetryHang.settingsPages 一致(加了页两处一起改)")
        expectEqual(workerList("CRASH_WINDOWS"), CrashOpenWindows.kinds.sorted(),
                    "Worker: 崩溃时开着的窗口的取值名单跟 Core CrashOpenWindows.kinds 一致(加了种类两处一起改)")
        expectEqual(sourceHas(worker, "const HANG_MEMORY_PRESSURE = [" + HangMemory.pressureLevels.map { "\"\($0)\"" }.joined(separator: ", ") + "];")
                        && worker.contains("const MAX_HANG_PAGEINS = \(HangMemory.maxPageins);"),
                    true, "Worker: 内存压力档位(从松到紧)、换页次数上限跟 Core 一致")
        expectEqual(worker.contains("const MAX_HANG_MAIN_CPU_MS = \(MainThreadCPU.maxMilliseconds);")
                        && sourceHas(worker, "main_cpu_ms: int(h.main_cpu_ms, 0, MAX_HANG_MAIN_CPU_MS),")
                        && sourceHas(worker, "h.memory_pressure, h.pageins, h.main_cpu_ms, h.simulated, h.settings_page, h.binary_uuid, h.app_memory, h.other_threads && JSON.stringify(h.other_threads),\nh.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));"),
                    true, "Worker: 主线程 CPU 时间按毫秒收 0~上限的整数(上限跟 Core 一致),入库")
        expectEqual(worker.contains("const MAX_HANG_SETTINGS_LAYOUTS = \(TelemetryHang.maxSettingsLayouts);")
                        && sourceHas(worker, "settings_layouts: int(h.settings_layouts, 0, MAX_HANG_SETTINGS_LAYOUTS),")
                        && sourceHas(worker, "h.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));")
                        && sourceHas(worker, "settings_layouts: countBy(parsed, (h) => settingsLayoutsBucket(h)),"),
                    true, "Worker: 设置页布局次数按 0~上限的整数收(上限跟 Core 一致),入库,统计带分布")
        expectEqual(workerList("HANG_THREAD_STATES") == HangScheduling.RunState.allCases.map(\.rawValue).sorted()
                        && worker.contains("const MAX_HANG_THREAD_PRIORITY = \(HangScheduling.maxPriority);")
                        && worker.contains("const MAX_HANG_WATCHDOG_LATE_MS = \(HangScheduling.maxLateMilliseconds);")
                        && sourceHas(worker, "main_thread_state: oneOf(h.main_thread_state, HANG_THREAD_STATES),")
                        && sourceHas(worker, "main_thread_priority: int(h.main_thread_priority, 0, MAX_HANG_THREAD_PRIORITY),")
                        && sourceHas(worker, "watchdog_late_ms: int(h.watchdog_late_ms, 0, MAX_HANG_WATCHDOG_LATE_MS),"),
                    true, "Worker: 主线程运行状态的名单、优先级和看门狗晚醒的上限跟 Core 一致,按名单和范围收")
        expectEqual(worker.contains("const MAX_HANG_DETAILS_PER_DAY = \(TelemetryActivity.maxHangDetailsPerDay);")
                        && worker.contains("const MAX_THROTTLED_HANG_DETAILS_PER_DAY = \(TelemetryActivity.maxThrottledHangDetailsPerDay);"),
                    true, "Worker: 卡顿概况每天的条数上限(两类)跟 Core 一致")
        expectEqual(workerList("LAYOUT_PASSES"), DisplayCycleLimit.passes.sorted(), "Worker: 布局超限的 pass 名单跟 Core 一致")
        expectEqual(worker.contains("const MAX_LAYOUT_LIMITS_PER_DAY = \(TelemetryActivity.maxLayoutLimitsPerDay);"), true,
                    "Worker: 布局超限每天的条数上限跟 Core 一致")
        expectEqual(workerList("LYRICS_WORD_FORMATS"), LyricsWordFormat.allCases.map(\.rawValue).sorted(),
                    "Worker: 逐字歌词格式的取值名单跟 Core LyricsWordFormat 一致")
        func offsetList(_ name: String, _ values: [String]) -> String {
            "const \(name) = [" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "];"
        }
        expectEqual([offsetList("OFFSET_KINDS", TelemetryLyricsOffset.kinds), offsetList("OFFSET_DIRECTIONS", TelemetryLyricsOffset.directions),
                     offsetList("OFFSET_MAGNITUDES", TelemetryLyricsOffset.magnitudes),
                     "const MAX_OFFSET_PLAYERS = \(TelemetryLyricsOffset.maxPlayers);"].filter { !worker.contains($0) }, [],
                    "Worker: 歌词偏移的类、方向、幅度名单和每天的播放器上限跟 Core TelemetryLyricsOffset 逐字一致(含顺序)")
        let playback = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path,
                                    encoding: .utf8)) ?? ""
        expectEqual([sourceHas(sourceBody("public func nudgeLyricsOffset(by deltaMs: Int) -> Int {", in: playback), "applyOffsets(userChanged: true)"),
                     sourceHas(sourceBody("public func resetLyricsOffset() {", in: playback), "applyOffsets(userChanged: true)"),
                     sourceHas(sourceBody("public func refreshOffsetFromStore() {", in: playback), "applyOffsets(userChanged: true)"),
                     sourceHas(sourceBody("private func applyOffsets(userChanged: Bool = false, atRawMs rawMs: Int? = nil) {", in: playback),
                               "noteOffsetTelemetry(songMs: radioKey.isEmpty ? track : track + radio, radio: !radioKey.isEmpty, userChanged: userChanged)")],
                    [true, true, true, true], "接线: 调偏移、归零、歌词管理改值算手调,偏移每次重算都交给遥测")
        func wbList(_ name: String, _ values: [String]) -> String {
            "const \(name) = [" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "];"
        }
        expectEqual([wbList("WRITEBACK_MODES", TelemetryLyricsWriteback.modes), wbList("WRITEBACK_OUTCOMES", TelemetryLyricsWriteback.outcomes),
                     wbList("WRITEBACK_REASON_OUTCOMES", TelemetryLyricsWriteback.reasonOutcomes),
                     wbList("WRITEBACK_REASONS", TelemetryLyricsWriteback.reasons),
                     wbList("WRITEBACK_FORMAT_REASONS", TelemetryLyricsWriteback.formatReasons),
                     wbList("WRITEBACK_FORMATS", TelemetryLyricsWriteback.formats)].filter { !worker.contains($0) }, [],
                    "Worker: 歌词写回的方式、结论、原因、后缀名单跟 Core TelemetryLyricsWriteback 逐字一致(含顺序)")
        let wbStatsGo = (try? String(contentsOfFile: root.appendingPathComponent("../../lyrimuse-engine/lyricswritebackstats.go").path,
                                     encoding: .utf8)) ?? ""
        let wbAutoGo = (try? String(contentsOfFile: root.appendingPathComponent("../../lyrimuse-engine/lyricsautowriteback.go").path,
                                    encoding: .utf8)) ?? ""
        expectEqual([sourceHas(wbStatsGo, "clientName+\"-lyrics-writeback-stats.json\""),
                     TelemetryLyricsWriteback.engineFileName == "lyrimuse-lyrics-writeback-stats.json",
                     sourceHas(wbStatsGo, "wbReasonForeign   = \"foreign\""), sourceHas(wbStatsGo, "wbReasonUpToDate  = \"up_to_date\""),
                     sourceHas(wbStatsGo, "wbStatWritten     = \"written\""), sourceHas(wbStatsGo, "wbStatOverwritten = \"overwritten\""),
                     sourceHas(wbStatsGo, "wbStatPlainText   = \"plain_text\""), sourceHas(wbStatsGo, "wbStatSkipped     = \"skipped\""),
                     sourceHas(wbStatsGo, "wbStatFailed      = \"failed\""), sourceHas(wbAutoGo, "noteAutoWritebackStat(")],
                    Array(repeating: true, count: 10), "引擎: 自动写入的状态文件名和结论、原因的写法跟 Core TelemetryLyricsWriteback 一致")
        let wbGoFormats = wbStatsGo.components(separatedBy: "var lyricsWritebackStatFormats = []string{").dropFirst().first?
            .components(separatedBy: "}").first ?? ""
        expectEqual(wbGoFormats.components(separatedBy: "\"").enumerated().compactMap { $0.offset % 2 == 1 ? $0.element : nil },
                    TelemetryLyricsWriteback.formats, "引擎: 按后缀分的名单跟 Core TelemetryLyricsWriteback.formats 逐字一致(含顺序)")
        expectEqual(sourceHas(wbStatsGo, "lyricsWritebackStatFormatReasons = []string{wbErrUnsupportedFormat, wbErrUnsupportedTag}"), true,
                    "引擎: 按后缀分的两种原因跟 Core TelemetryLyricsWriteback.formatReasons 一致")
        let wbController = (try? String(contentsOfFile: root.appendingPathComponent("lyrimuse/LyricsManager/LyricsWritebackController.swift").path,
                                        encoding: .utf8)) ?? ""
        let telemetryService = (try? String(contentsOfFile: root.appendingPathComponent("lyrimuse/Settings/TelemetryService.swift").path,
                                            encoding: .utf8)) ?? ""
        expectEqual([sourceHas(sourceBody("func begin(key: String, file: NowPlayingLocalFile?) async {", in: wbController),
                               "manualKeys( path: file.path, probeError:"),
                     sourceHas(sourceBody("func confirm(_ confirmed: Plan? = nil) async {", in: wbController),
                               "manualKeys( path: plan.path, writeError:"),
                     sourceHas(sourceBody("func confirm(_ confirmed: Plan? = nil) async {", in: wbController), "replacedForeign: result.replacedForeign"),
                     sourceHas(sourceBody("func checkNow() async {", in: telemetryService), "activityForHeartbeat(today: today)"),
                     sourceHas(sourceBody("func previewHeartbeat(includingToday: Bool = false) async throws -> Data {", in: telemetryService),
                               "activityForHeartbeat(today: cutoff)")],
                    [true, true, true, true, true], "接线: 手动写入的三种结论记进遥测,心跳和预览都并上引擎记的自动写入")
        // 统计端按「改过默认值的设置项里有没有 appLanguage」分界面语言跟随系统还是手动选(14 章决策 177):
        // 属性改名、或挪进不比较的名单,统计端会静默把所有人算成跟随系统。
        let settingsTelemetry = (try? String(contentsOfFile: root.appendingPathComponent("lyrimuse/Settings/AppSettings+Telemetry.swift").path,
                                             encoding: .utf8)) ?? ""
        expectEqual(sourceHas(worker, #"(r.features.settings_changed || []).includes("appLanguage") ? "manual" : "system""#)
                        && sourceHas(settingsTelemetry, #"("appLanguage", appLanguage),"#)
                        && !settingsTelemetry.contains(#""appLanguage", ""#) && !settingsTelemetry.contains(#""appLanguage"]"#), true,
                    "Worker: 界面语言来源认的 appLanguage 在设置比较清单里")
        // Worker 的两个白名单正则要放过 App 真实会发的每个取值(只比键名测不出取值被丢)。
        func workerRegex(_ name: String) -> NSRegularExpression? {
            guard let line = worker.split(separator: "\n").first(where: { $0.hasPrefix("const \(name) = /") }),
                  let open = line.firstIndex(of: "/"), let close = line.lastIndex(of: "/"), open < close else { return nil }
            return try? NSRegularExpression(pattern: String(line[line.index(after: open)..<close]))
        }
        func passes(_ re: NSRegularExpression?, _ value: String) -> Bool {
            re?.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }
        let tagRE = workerRegex("TAG_RE"), idRE = workerRegex("ID_RE")
        expectEqual(tagRE != nil && idRE != nil, true, "Worker: 读得到 TAG_RE、ID_RE")
        let tagValues = PlaybackPlayer.allCases.map(\.rawValue) + BrowserPositionProbe.supportedPlatforms.map(\.id)
            + ["arm64", "x86_64", "smart", "priority", "web-lyrics", "apple-music"]
        expectEqual(tagValues.filter { !passes(tagRE, $0) }, [], "Worker: TAG_RE 放过播放器 id、网页平台 id、芯片、匹配算法")
        let idValues = PlaybackPlayer.allCases.map(\.rawValue) + ["com.apple.Safari", "company.thebrowser.Browser", "other"]
        expectEqual(idValues.filter { !passes(idRE, $0) }, [], "Worker: ID_RE 放过内置播放器 id 和 bundle id")
        expectEqual(passes(idRE, "bad id/x") || passes(tagRE, "<script>"), false, "Worker: 不像标识的写法照样挡掉")
        let permissionTags = TelemetryPermissionKind.allCases.flatMap { kind in PlaybackPlayer.allCases.map { Telemetry.permissionTag(kind, $0) } }
        expectEqual(permissionTags.filter { !passes(tagRE, $0) }, [], "Worker: TAG_RE 放过缺的权限的写法")
        expectEqual(["notchVolumeBannerForVolumeKeys", "lyricsWindowMiniHeaderWidthPercent"].filter { !passes(idRE, $0) }, [],
                    "Worker: ID_RE 放过设置项的属性名")
        expectEqual(TelemetryAction.allCases.filter { !worker.contains("\"\($0.rawValue)\"") }, [], "Worker: ACTIONS 列着 App 的每个动作")
        expectEqual(sourceHas(worker, "const LYRICS_RESULTS = [" + TelemetryLyricsResult.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: LYRICS_RESULTS 跟 App 的歌词结果一致")
        expectEqual(sourceHas(worker, "const LYRICS_MISSES = [" + TelemetryLyricsMiss.allCases.map { "\"\($0.key)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: LYRICS_MISSES 跟 Core TelemetryLyricsMiss 的键逐字一致")
        expectEqual(sourceHas(worker, "const BUILTIN_LYRIC_SOURCES = [" + TelemetryLyricSource.builtin.map { "\"\($0)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: BUILTIN_LYRIC_SOURCES 跟 Core TelemetryLyricSource.builtin 逐字一致")
        expectEqual(sourceHas(worker, "const LYRIC_SOURCES = [" + TelemetryLyricSource.tags.map { "\"\($0)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: LYRIC_SOURCES 跟 Core TelemetryLyricSource.tags 逐字一致")
        expectEqual(sourceHas(worker, "const LYRIC_SOURCE_RESULTS = [" + TelemetryLyricSource.results.map { "\"\($0.rawValue)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: LYRIC_SOURCE_RESULTS 跟 Core 计得到来源的几档一致")
        expectEqual(Set(TelemetryLyricSource.tags).count == TelemetryLyricSource.tags.count
                        && ["unknown", "other", TelemetryLyricSource.subtitles].allSatisfy(TelemetryLyricSource.tags.contains), true,
                    "歌词来源: 名单不重复,带 unknown / other / subtitles")
        // 引擎会写进条目 lyrics_source 的值:十六个歌词源(登记表里的联网源,冻结在 lyricsourceexpect_test.go 的 lyricSourceNames)
        // 和各本机来源常量(`const …LyricsSource = "…"`)。
        // 漏了的会在遥测里全记成 other。
        let engineDir = root.appendingPathComponent("../../lyrimuse-engine")
        let expectGo = (try? String(contentsOf: engineDir.appendingPathComponent("lyricsourceexpect_test.go"), encoding: .utf8)) ?? ""
        var engineSources: [String] = []
        if let start = expectGo.range(of: "var lyricSourceNames = []string{"), let end = expectGo[start.upperBound...].range(of: "}") {
            engineSources = expectGo[start.upperBound..<end.lowerBound].split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        expectEqual(engineSources.sorted(), TelemetryLyricSource.builtin.sorted(),
                    "歌词来源: Core TelemetryLyricSource.builtin 跟引擎的联网歌词源是同一批(加源两边都要改,关掉的源靠它上报)")
        let localConstRE = try? NSRegularExpression(pattern: #"^const \w*LyricsSource = "([a-z0-9]+)"$"#, options: .anchorsMatchLines)
        let goFiles = ((try? FileManager.default.contentsOfDirectory(atPath: engineDir.path)) ?? [])
            .filter { $0.hasSuffix(".go") && !$0.hasSuffix("_test.go") }
        for name in goFiles {
            let text = (try? String(contentsOf: engineDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
            guard sourceBytes(text, contain: "LyricsSource = \"") else { continue }
            engineSources += (localConstRE?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
                .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
        }
        expectEqual(engineSources.count >= 21, true, "歌词来源: 读到了引擎的源名单和本机来源常量(守卫自身没跑空)")
        expectEqual(engineSources.filter { !TelemetryLyricSource.tags.contains($0) }, [],
                    "歌词来源: 引擎会写的每个来源都在 TelemetryLyricSource.tags 里")
        let enrichGo = (try? String(contentsOf: engineDir.appendingPathComponent("enrich.go"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(enrichGo, "const (\n\tlyricsOriginLocal = \"\(TelemetryLyricSource.local)\"\n\tlyricsOriginNet   = \"\(TelemetryLyricSource.net)\"\n)")
                        && TelemetryLyricSource.origins == [TelemetryLyricSource.local, TelemetryLyricSource.net], true,
                    "歌词来源: 本机 / 联网两个取值跟引擎 lyricsOriginLocal / lyricsOriginNet 逐字一致")
        expectEqual(sourceHas(worker, "const SONG_LANGUAGES = [" + TelemetrySongLanguage.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ") + "];"),
                    true, "Worker: SONG_LANGUAGES 跟 App 的语言一致")
        expectEqual(sourceHas(worker, #"const origin = body.origin === "new" || body.origin === "existing" ? body.origin : null;"#), true,
                    "Worker: origin 只收 new / existing")
    }

    do {
        print("\n== 遥测:新装还是升级上来的 ==")
        func infer(_ id: Bool, _ last: String?, _ onboarded: Bool, _ baseline: String?) -> O? {
            O.infer(hasInstallID: id, lastLaunched: last, hasCompletedOnboarding: onboarded, storedBaseline: baseline)
        }
        expectEqual(infer(false, nil, false, nil), .new, "新装: 第一次启动,没走过引导、没记过版本")
        expectEqual(infer(false, nil, true, nil), .existing, "升级: 从记版本之前的旧版直接升上来")
        expectEqual(infer(false, "1.12.0", false, "1.12.0"), .existing, "升级: 记过版本(遥测关着、没有安装 ID)")
        expectEqual(infer(true, "1.12.0", true, WhatsNew.legacyBaseline), .existing, "倒推: 基准是旧版基准 = 老用户")
        expectEqual(infer(true, "1.12.0", true, "1.12.0"), .new, "倒推: 基准等于上次启动的版本 = 从那一版装起")
        expectEqual(infer(true, "1.12.1", true, "1.12.0"), nil, "倒推: 中间升级过,判不出")
        expectEqual(infer(true, "1.12.0", true, nil), nil, "倒推: 没有基准,判不出")
    }

    do {
        print("\n== 遥测:接线 ==")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        expectEqual(sourceHas(sourceText("lyrimuse/AppDelegate.swift"), "TelemetryService.shared.start()"), true,
                    "接线: 启动时开始")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                              "if trackChanged || bundleID != lastAppliedBundleID { TelemetryActivity.shared.notePlayer(bundleID: bundleID) TelemetryFirstDay.shared.notePlayerDetected() }"),
                    true, "接线: 换歌、换播放器都记一笔(连着几天用同一个播放器也每天记到)")
        let playbackText = sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playbackText, "origin: playerVersion?.origin ?? found?.lyricsOrigin, plainSource: found?.plainLyricsSource,")
                        && sourceHas(playbackText, "let shownOrigin = result == .plain ? nil : origin")
                        && sourceHas(playbackText, "source: shown, origin: shownOrigin,")
                        && sourceHas(sourceText("LyrimuseCore/Local/PlayerSubtitles.swift"), "lyricsOrigin: TelemetryLyricSource.local,"),
                    true, "接线: 本机 / 联网取显示的那份(换用播放器自家那份时取那份的),纯文本档不分,听书字幕算本机")
        let watchdog = sourceText("LyrimuseCore/Diagnostics/MainThreadWatchdog.swift")
        let handleBody = sourceBody("private func handle(", in: watchdog)
        expectEqual(sourceHas(handleBody, "let context = hangContext(at: now, throttle: throttle, probeSentAt: probeSentAt)")
                        && sourceHas(handleBody, "let hang = hangs.stalled(context)")
                        && sourceHas(handleBody, "hangs.recovered(seconds: seconds, memoryPressure: memory.pressure, pageins: pageins, mainCPUMilliseconds: mainCPU, settingsLayouts: settingsLayouts, scheduling: scheduling)")
                        && sourceHas(sourceBody("case .recovered(let seconds, let throttle):", in: handleBody), "if tracker.reportedStill {")
                        && sourceHas(handleBody, "hangs.throttled(throttle.sorted())")
                        && sourceHas(watchdog, "private var hangs = HangLedger(activity: .shared)"),
                    true, "接线: 主线程卡住记一笔概况(带节流标记),恢复时补时长(没卡满的不补),卡住之后才被压着的补标记,都按回执补")
        // 调试造的停顿(14 章决策 240):概况按探测投出时刻认模拟的,日志带说明;深链和启动参数都走 simulateStall。
        let debugLinks = sourceText("lyrimuse/Settings/DebugDeepLinks.swift")
        expectEqual(sourceHas(sourceBody("private func hangContext(", in: watchdog), "simulated: isSimulated(probeSentAt: probeSentAt) ? true : nil,")
                        && sourceHas(handleBody, "+ Self.simulatedLogNote(context.simulated == true)")
                        && sourceHas(handleBody, "+ Self.simulatedLogNote(isSimulated(probeSentAt: probeSentAt))")
                        && sourceHas(debugLinks, "MainThreadWatchdog.shared.simulateStall(seconds: seconds, busy: busy,")
                        && sourceHas(sourceBody("static func runIfRequested(", in: debugLinks), "MainThreadWatchdog.shared.simulateStall(seconds: seconds)")
                        && !debugLinks.contains("Thread.sleep(forTimeInterval: seconds)"),
                    true, "接线: 调试造的停顿走 simulateStall,概况带 simulated、日志带说明")
        let tickBody = sourceBody("private func tick()", in: watchdog)
        let answerBody = sourceBody("private func takeAnswer()", in: watchdog)
        let takeAnswerAt = tickBody.range(of: "takeAnswer()")
        let throttleAt = tickBody.range(of: "if sentAt != nil { observeStall(at: now, probeSentAt: sentAt) }")
        let checkAt = tickBody.range(of: "tracker.check(now: now)")
        let checkSampleAt = tickBody.range(of: "tracker.checkSample(now: now)")
        expectEqual(throttleAt != nil && checkAt != nil && throttleAt!.lowerBound < checkAt!.lowerBound
                        && checkSampleAt != nil && throttleAt!.lowerBound < checkSampleAt!.lowerBound
                        && checkSampleAt!.lowerBound < checkAt!.lowerBound
                        && sourceHas(answerBody, "if answeredAt - sentAt >= tracker.stallThreshold { observeStall(at: answeredAt, probeSentAt: sentAt, answered: true) }"),
                    true, "接线: 探测过了一拍还没被执行到时先读节流状态再判卡顿,卡过阈值后被执行到时再读一次")
        expectEqual(takeAnswerAt != nil && takeAnswerAt!.lowerBound < checkAt!.lowerBound
                        && sourceHas(tickBody, "answer.put(ProbeAnswerBox.Answer(sentAt: now, answeredAt: answeredAt, mainCPU: mainCPU, settingsLayouts: settingsLayouts, windows: windows))"),
                    true, "接线: 主线程执行到探测先记下,定时器那一拍判卡顿前先处理它(差一点卡满 5 秒的不报成卡顿)")
        // 看门狗队列上不同步问 WindowServer(14 章决策 231):锁屏读通知维护的标志位。
        let throttleSource = sourceText("LyrimuseCore/Diagnostics/MainThreadThrottle.swift")
        expectEqual(sourceHas(sourceBody("public static func read(thread: mach_port_t?) -> Reading", in: throttleSource),
                              "ScreenLockState.shared.isLocked")
                        && !sourceBody("public static func read(thread: mach_port_t?) -> Reading", in: throttleSource).contains("screenIsLocked()")
                        && !sourceBody("private func observeStall(", in: watchdog).contains("screenIsLocked")
                        && sourceHas(sourceBody("public func start()", in: watchdog), "ScreenLockState.shared.start()"),
                    true, "接线: 看门狗读节流不碰 CGSessionCopyCurrentDictionary,锁屏状态由通知维护、看门狗启动时开始听")
        expectEqual(sourceHas(sourceBody("private func hangContext(", in: watchdog), "throttled: throttle.isEmpty ? nil : throttle.sorted()"),
                    true, "接线: 卡顿概况带上停顿期间看到的节流标记")
        // 锁屏之后的线索:解锁多久、屏幕熄没熄都读标志位,不问 WindowServer。
        expectEqual(sourceHas(sourceBody("private func hangContext(", in: watchdog),
                              "sinceUnlock: ScreenLockState.shared.lastUnlockUptime.map { TelemetryHang.elapsedBucket(seconds: now - $0) },\ndisplayAsleep: ScreenLockState.shared.isDisplayAsleep ? true : nil)")
                        && sourceHas(sourceText("lyrimuse/AppDelegate.swift"), "ScreenLockState.shared.noteDisplay(asleep: screensAreAsleep)"),
                    true, "接线: 卡顿概况带上离解锁多久、屏幕是不是熄着")
        // 被压着又没用 CPU 的停顿不采栈:起采和报卡顿两个时刻都判,报卡顿本身不受影响。
        let sampleCase = handleBody.components(separatedBy: "case .sample(let seconds, let throttle):").last?
            .components(separatedBy: "case .stillStalled(").first ?? ""
        let stalledCase = handleBody.components(separatedBy: "case .stillStalled(let seconds, let throttle):").last ?? ""
        expectEqual(sourceHas(sampleCase, "guard !Self.isThrottledIdle(throttle: throttle, mainCPUMilliseconds: mainCPU),")
                        && sourceHas(stalledCase, "let hang = hangs.stalled(context)")
                        && sourceHas(stalledCase, "let late = early == nil && !idle\n&& Self.shouldSample("),
                    true, "接线: 被系统压着又几乎没用 CPU 时不起采,卡顿照报照记")
        // 卡顿期间的内存情况(14 章决策 222):投探测时记下换页累计,停顿期间读内存压力的时机跟节流读数相同。
        let probeAt = tickBody.range(of: "guard tracker.shouldProbe(now: now) else { return }")
        let baselineAt = tickBody.range(of: "memory = HangMemory.Stall(pageinsAtStart: HangMemory.readPageins())")
        expectEqual(probeAt != nil && baselineAt != nil && probeAt!.upperBound <= baselineAt!.lowerBound
                        && sourceHas(sourceBody("private func observeStall(", in: watchdog), "memory.observe(pressure: HangMemory.readPressure())")
                        && sourceHas(sourceBody("private func hangContext(", in: watchdog),
                                     "memoryPressure: memory.pressure, pageins: memory.pageinsAtReport(now: HangMemory.readPageins()),")
                        && sourceHas(sourceBody("private func hangContext(", in: watchdog),
                                     "appVersion: TelemetryHang.currentAppVersion,\nbinaryUUID: TelemetryHang.currentBinaryUUID,")
                        && sourceHas(sourceBody("case .recovered(let seconds, let throttle):", in: handleBody),
                                     "let pageins = memory.pageinsExcludingSample(now: HangMemory.readPageins())"),
                    true, "接线: 每次投探测记下换页累计,停顿期间读内存压力,报卡顿和恢复时各取一次换页差值(恢复时扣掉采栈的)记进概况,带上记卡顿时的版本")
        // 主线程 CPU 时间(14 章决策 238):投探测时按主线程端口记起点,报卡顿时取到那一刻的差值,恢复时取主线程执行到探测时自己读的。
        let cpuBaselineAt = tickBody.range(of: "mainCPUAtStart = MainThreadCPU.readMicroseconds(thread: mainThread)")
        expectEqual(probeAt != nil && cpuBaselineAt != nil && probeAt!.upperBound <= cpuBaselineAt!.lowerBound
                        && sourceHas(sourceBody("public func start()", in: watchdog), "pthread_mach_thread_np(pthread_self())")
                        && sourceHas(tickBody, "let mainCPU = MainThreadCPU.readMicrosecondsOnCurrentThread()")
                        && sourceHas(answerBody, "handle(event, at: answeredAt, probeSentAt: sentAt, mainCPUNow: answered.mainCPU, settingsLayoutsNow: answered.settingsLayouts)")
                        && sourceHas(sourceBody("case .recovered(let seconds, let throttle):", in: handleBody),
                                     "let mainCPU = MainThreadCPU.millisecondsBetween(mainCPUAtStart, mainCPUNow)")
                        && sourceHas(sourceBody("private func hangContext(", in: watchdog),
                                     "mainCPUMilliseconds: MainThreadCPU.millisecondsBetween(mainCPUAtStart, MainThreadCPU.readMicroseconds(thread: mainThread)),"),
                    true, "接线: 投探测时记下主线程累计 CPU 时间,报卡顿、恢复时各取一次差值记进概况")
        let sampleBody = sourceBody("private func startSample(probeSentAt: TimeInterval?, at now: TimeInterval) -> StallSample", in: watchdog)
        let beforeSampleAt = sampleBody.range(of: "let pageinsBefore = HangMemory.readPageins()")
        let runSampleAt = sampleBody.range(of: #"ProcessRunner.run("/usr/bin/sample""#)
        let afterSampleAt = sampleBody.range(of: "let samplePageins = HangMemory.pageinsBetween(pageinsBefore, HangMemory.readPageins())")
        expectEqual(beforeSampleAt != nil && runSampleAt != nil && afterSampleAt != nil
                        && beforeSampleAt!.lowerBound < runSampleAt!.lowerBound && runSampleAt!.lowerBound < afterSampleAt!.lowerBound
                        && sourceHas(sampleBody, "memory.sampleStarted(pageinsNow: HangMemory.readPageins())")
                        && sourceHas(sourceBody("private func sampleFinished(", in: watchdog), "memory.sampleFinished(pageins: pageins)"),
                    true, "接线: 采栈前后在采样队列上各读一次换页累计,回报给这次停顿")
        let performBody = sourceBody("private static func perform(_ action: StallSample.Action, logger: Logger)", in: watchdog)
        expectEqual(sourceHas(performBody,
                              "let others = TelemetryHang.otherThreads(fromSample: text, executable: executable, excludingQueues: [queueLabel, sampleQueueLabel, sampleStderrQueueLabel])")
                        && sourceHas(watchdog, "ProcessRunner.run(\"/usr/bin/sample\", args, timeout: 30, captureStderr: true, stderrQueue: stderrQueue)")
                        && sourceHas(performBody, "TelemetryActivity.shared.attachHangStack(TelemetryHang.mainThreadStack(fromSample: text, executable: executable), otherThreads: others, to: hang)")
                        && sourceHas(handleBody, "settle(early, early.keep(hang))")
                        && sourceHas(handleBody, "settle(job, job.keep(hang))")
                        && sourceHas(sourceBody("private func tick()", in: watchdog), "wake.observe(uptime: now, continuous: WakeDetector.continuousNow)")
                        && sourceHas(answerBody, "if let windows = answered.windows { lastWindows = windows }"),
                    true, "接线: 采样按报卡顿时的回执补调用栈、每拍认唤醒、主线程还能动时记下开着的窗口")
        // 卡满 sampleAfter 就起采(14 章决策 244):起采不等下一拍、写临时文件,算成卡顿才挪过去,没满 hangAfter 就恢复的丢掉。
        let fireBody = sourceBody("private func sampleCheckFired(probeSentAt: TimeInterval)", in: watchdog)
        let discardBody = sourceBody("private func discardSample(probeSentAt: TimeInterval?, seconds: TimeInterval, at now: TimeInterval)", in: watchdog)
        let discardFirst = handleBody.range(of: "if case .sampleDiscarded(let seconds) = event {")
        let expectedFirst = handleBody.range(of: "if Self.isExpected(probeSentAt: probeSentAt, expected")
        expectEqual(sourceHas(tickBody, "queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.sampleCheckFired(probeSentAt: sentAt) }")
                        && sourceHas(fireBody, "takeAnswer()\n        guard tracker.pendingSince == probeSentAt else { return }")
                        && sourceHas(fireBody, "if let event = tracker.checkSample(now: now) { handle(event, at: now, probeSentAt: probeSentAt) }")
                        && sourceHas(answerBody, "if let event = tracker.takeDiscardedSample() { handle(event, at: answeredAt, probeSentAt: sentAt) }")
                        && discardFirst != nil && expectedFirst != nil && discardFirst!.lowerBound < expectedFirst!.lowerBound
                        && sourceHas(discardBody, "settle(job, job.discard())")
                        && sourceHas(tickBody, "if let job = sampleJob { settle(job, job.discard()) }")
                        && sourceHas(sampleBody, "guard job.begin() else { return }")
                        && sourceHas(sampleBody, #"String(Self.sampleSeconds), "-file", Self.pendingSamplePath]"#)
                        && !sampleBody.contains(#""-mayDie""#)
                        && sourceHas(performBody, "guard rename(pending, path) == 0 else {")
                        && sourceHas(performBody, "case .drop:\n            unlink(pending)"),
                    true, "接线: 卡满 sampleAfter 另排一次起采检查;采样写临时文件(不带 -mayDie),算成卡顿挪过去补栈,没满 hangAfter 就恢复的(含后来才认出的预期停顿)丢掉")

        expectEqual(sourceHas(sourceText("lyrimuse/AppDelegate.swift"), "MainThreadWatchdog.shared.setWindowProvider {"), true,
                    "接线: App 给看门狗窗口提供者")
        // 设置页(14 章决策 241):设置窗口根视图求值时写快照、关窗清空,看门狗报卡顿时读快照,日志带页名。
        let settingsView = sourceText("lyrimuse/SettingsView.swift")
        let settingsRoot = settingsView.range(of: "struct SettingsView: View {").map { String(settingsView[$0.lowerBound...]) } ?? ""
        let rootBody = sourceBody("var body: some View {", in: settingsRoot)
        let pathBody = sourceBody("var deepLinkPath: String {", in: settingsView)
        let literalRE = try? NSRegularExpression(pattern: #""([^"]+)""#)
        let pathLiterals = (literalRE?.matches(in: pathBody, range: NSRange(pathBody.startIndex..., in: pathBody)) ?? [])
            .compactMap { Range($0.range(at: 1), in: pathBody).map { String(pathBody[$0]) } }.filter { $0 != "account/" }
        expectEqual(sourceHas(rootBody, "let _ = SettingsPageSnapshot.shared.set(telemetryPage)")
                        && sourceHas(sourceBody(".onDisappear {", in: rootBody), "SettingsPageSnapshot.shared.set(nil)")
                        && sourceHas(sourceBody("private var telemetryPage: String? {", in: settingsRoot),
                                     "TelemetryHang.settingsPage(path: location.panel.deepLinkPath, section: location.section)"),
                    true, "接线: 设置窗口根视图求值时把当前页写进快照,关窗清空")
        expectEqual(sourceHas(pathBody, "case .tab(let tab): return tab.rawValue") && pathLiterals.count == 3
                        && pathLiterals.allSatisfy(TelemetryHang.settingsPages.contains)
                        && SettingsDeepLink.Account.allCases.allSatisfy { sourceHas(pathBody, "SettingsDeepLink.Account.\($0.rawValue).rawValue") },
                    true, "接线: 侧栏目的地换成深链路径,每个都在设置页名单里")
        expectEqual(sourceHas(sourceBody("private func hangContext(", in: watchdog), "settingsPage: SettingsPageSnapshot.shared.current, appMemory:")
                        && sourceHas(handleBody, "+ Self.settingsPageLogNote(context.settingsPage, layouts: context.settingsLayouts)"),
                    true, "接线: 报卡顿时从快照读设置页(不问主线程),unresponsive 那行日志带页名")
        // 设置页列布局次数(14 章决策 347):两个布局入口都计数;投探测时记起点,报卡顿在看门狗队列上读、恢复时用主线程交回的读数。
        let columnLayout = sourceBody("private struct SettingsPageColumnLayout: Layout {", in: sourceText("lyrimuse/Settings/SettingsDesignSystem.swift"))
        let watchdogTick = sourceBody("private func tick()", in: watchdog)
        expectEqual([sourceHas(sourceBody("func sizeThatFits(", in: columnLayout), "SettingsLayoutCounter.shared.tick()"),
                     sourceHas(sourceBody("func placeSubviews(", in: columnLayout), "SettingsLayoutCounter.shared.tick()"),
                     sourceHas(watchdogTick, "settingsLayoutsAtStart = SettingsLayoutCounter.shared.count"),
                     sourceHas(watchdogTick, "let settingsLayouts = SettingsLayoutCounter.shared.count"),
                     sourceHas(sourceBody("private func hangContext(", in: watchdog),
                               "from: settingsLayoutsAtStart, to: SettingsLayoutCounter.shared.count,"),
                     sourceHas(sourceBody("case .recovered(let seconds, let throttle):", in: handleBody),
                               "TelemetryHang.settingsLayouts(from: settingsLayoutsAtStart, to: settingsLayoutsNow,")],
                    [true, true, true, true, true, true], "接线: 设置页列布局两个入口计数,看门狗记起点、报卡顿和恢复时取差值")
        // 主线程运行状态(14 章决策 388):停顿期间每次读节流时攒着,主线程已经执行到探测之后读的不算;看门狗每一拍先记自己晚了多少。
        let observeBody = sourceBody("private func observeStall(", in: watchdog)
        let lateAt = watchdogTick.range(of: "if tracker.pendingSince != nil { scheduling.noteTick(due: nextTickDue, now: now) }")
        let answerAt = watchdogTick.range(of: "takeAnswer()")
        expectEqual([sourceHas(observeBody, "if !answered { scheduling.observe(runState: actual.runState, priority: reading.priority ?? actual.priority) }"),
                     lateAt != nil && answerAt != nil && lateAt!.lowerBound < answerAt!.lowerBound,
                     sourceHas(watchdogTick, "scheduling = HangScheduling()\nhangs.reset()"),
                     sourceHas(sourceBody("private func hangContext(", in: watchdog), "context.note(scheduling)"),
                     sourceCount(handleBody, "scheduling.logNote") == 2],
                    [true, true, true, true, true], "接线: 主线程运行状态和看门狗晚醒每次探测从头攒,报卡顿、恢复时进概况和日志")
        // 偏好变更的观察者不能让后台线程写偏好时同步等主线程(14 章决策 175、231):全仓只有 UserDefaultsChangeRelay 直接登记。
        var directObservers: [String] = []
        if let files = FileManager.default.enumerator(atPath: root.path) {
            for case let rel as String in files where rel.hasSuffix(".swift") && !rel.hasPrefix("lyrimuse-selftest/")
                && rel != "LyrimuseCore/Util/UserDefaultsChangeRelay.swift" {
                let text = sourceText(rel)
                guard sourceBytes(text, contain: "UserDefaults.didChangeNotification") else { continue }
                if text.split(separator: "\n").contains(where: { line in
                    !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && sourceBytes(line, contain: "UserDefaults.didChangeNotification")
                }) { directObservers.append(rel) }
            }
        }
        expectEqual(directObservers, [], "接线: 没有绕过 UserDefaultsChangeRelay 直接听偏好变更通知的")
        expectEqual(sourceHas(sourceBody("static func startObserving()", in: sourceText("lyrimuse/Settings/AppSettingsMirror.swift")),
                              "UserDefaultsChangeRelay.observe(.standard) {")
                        && sourceHas(sourceText("LyrimuseCore/Util/UserDefaultsChangeRelay.swift"),
                                     "addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil)"), true,
                    "接线: 设置镜像听偏好变更走 UserDefaultsChangeRelay(回调登记在发通知的线程上)")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Telemetry/TelemetryActivity.swift"),
                              "public static let shared = TelemetryActivity(defaults: .standard, recording: .undecided)"), true,
                    "接线: App 的记账启动时开关未定,看门狗先报的卡顿等 TelemetryService 定下来再写")
        expectEqual(sourceHas(sourceText("lyrimuse/SettingsView.swift"), "SettingsSwitch(isOn: $settings.telemetryEnabled)"), true,
                    "接线: 设置页开关")
        expectEqual(sourceHas(sourceText("lyrimuse/OnboardingView.swift"), "isOn: $settings.telemetryEnabled"), true,
                    "接线: 引导欢迎页开关")
        let settings = sourceText("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(settings, "telemetryEnabled = (defaults.object(forKey: Keys.telemetryEnabled) as? Bool) ?? true"),
                    true, "接线: 默认开")
        expectEqual(sourceHas(settings, "TelemetryService.shared.preferenceChanged(enabled: telemetryEnabled)"), true,
                    "接线: 改开关通知发送端")
        let service = sourceText("lyrimuse/Settings/TelemetryService.swift")
        expectEqual(sourceHas(sourceBody("private func apply(enabled: Bool)", in: service), "TelemetryActivity.shared.clear()"),
                    true, "接线: 关掉时清空活动")
        expectEqual(sourceHas(sourceBody("private func post<T: Encodable>", in: service),
                              "guard AppSettings.shared.telemetryEnabled else { return nil }"), true, "接线: 关着不发")
        let crashes = sourceBody("private func sendNewCrashes(", in: service)
        expectEqual(sourceHas(crashes, "var ledger = TelemetryCrashLedger.load(from: defaults, keys: Keys.crashLedger)")
                    && sourceHas(crashes, "await ledger.send(reports, today: today, post: { summary in")
                    && sourceHas(crashes, "}, save: { $0.save(to: self.defaults, keys: Keys.crashLedger) })"), true,
                    "接线: 崩溃报告按记账发(只有负载不合格才记为发过,同一份连着服务器出错几次就跳过),每份有了结果就存")
        expectEqual(sourceHas(sourceBody("func start()", in: service), "TelemetryActivity.shared.sentBefore = defaults.string(forKey: Keys.lastHeartbeatDay)")
                    && sourceHas(sourceBody("func checkNow() async", in: service),
                                 "defaults.set(today, forKey: Keys.lastHeartbeatDay)\nTelemetryActivity.shared.sentBefore = today"), true,
                    "接线: 上次发心跳那天同步给活动记账,更早的日子不再记")
        expectEqual(sourceHas(crashes, "DiagnosticsExporter.scanCrashReports(since: cutoff) { alreadySent.contains(Telemetry.reportID(fileName: $0)) }"),
                    true, "接线: 发过的崩溃报告按文件名先跳过,不再读")
        expectEqual(sourceHas(service, "TelemetryActivity.shared.trustedBundleIDs = Set(trusted.keys)"), true,
                    "接线: 信任列表变了同步给活动记账")
        expectEqual(sourceHas(sourceBody("private func features() async -> TelemetryFeatures", in: service),
                              "lyricsWordFormats: store.lyricsWordFormats.map(\\.rawValue)"), true,
                    "接线: 功能快照的逐字歌词格式取设置里的原顺序")
        expectEqual(sourceHas(service, "lyricsSourcesOff: LyricsSource.allCases.filter { !store.lyricsSources.contains($0) }.map(\\.rawValue)"), true,
                    "接线: 关掉的歌词源取内置源里没开着的那几个")
        let portability = sourceText("lyrimuse/Settings/ConfigPortability.swift")
        func section(_ start: String, _ end: String) -> Substring {
            guard let a = portability.range(of: start), let b = portability.range(of: end, range: a.upperBound..<portability.endIndex)
            else { return "" }
            return portability[a.upperBound..<b.lowerBound]
        }
        let machineLocal = section("private static let machineLocalDefaultsKeys", "\n    ]")
        let obsolete = section("static let obsoleteDefaultsKeys", "\n    ]")
        expectEqual(sourceHas(machineLocal, "TelemetryService.Keys.installID,") && sourceHas(machineLocal, "TelemetryActivity.storageKey,")
                    && sourceHas(machineLocal, "TelemetryService.Keys.lastHeartbeatDay,"), true,
                    "接线: 安装 ID 等记账键是机器专属的,不随配置搬家")
        expectEqual(obsolete.contains("Telemetry"), false, "接线: 遥测的键不在过时键表里(那张表启动时就删)")
        expectEqual(sourceHas(machineLocal, "TelemetryService.Keys.installOrigin,"), true, "接线: 新装还是升级的判定是机器专属的")
        expectEqual(sourceHas(machineLocal, "TelemetryService.Keys.crashServerFailures,"), true, "接线: 崩溃报告的出错计次是机器专属的")
        let clearAll = sourceBody("static func clearAllConfig() async -> Bool", in: portability)
        let stopAt = clearAll.range(of: "TelemetryActivity.shared.isRecording = false")?.lowerBound
        let loopAt = clearAll.range(of: "for key in UserDefaults.standard.dictionaryRepresentation().keys {")?.lowerBound
        let wipeAt = clearAll.range(of: "TelemetryActivity.shared.clear()")?.lowerBound
        expectEqual(stopAt != nil && loopAt != nil && wipeAt != nil && stopAt! < loopAt! && loopAt! < wipeAt!, true,
                    "接线: 清除所有设置先停记遥测活动、删完偏好键再清空内存里那份")
        let delegate = sourceText("lyrimuse/AppDelegate.swift")
        if let a = delegate.range(of: "TelemetryService.shared.start()"), let b = delegate.range(of: "WhatsNewCenter.shared.start()") {
            expectEqual(a.lowerBound < b.lowerBound, true, "接线: 遥测先于更新提示启动(判定读的是上次启动留下的版本记录)")
        } else {
            expectEqual(false, true, "接线: 找得到遥测和更新提示的启动调用")
        }
        expectEqual(sourceHas(sourceBody("func start()", in: service), "decideInstallOrigin()"), true, "接线: 启动时判新装还是升级")
        let decideAt = delegate.range(of: "TelemetryService.decideRecordingAtLaunch()")?.lowerBound
        let watchdogAt = delegate.range(of: "MainThreadWatchdog.shared.start()")?.lowerBound
        let launchStallAt = delegate.range(of: "DebugLaunchStall.runIfRequested()")?.lowerBound
        let serviceAt = delegate.range(of: "TelemetryService.shared.start()")?.lowerBound
        expectEqual(decideAt != nil && watchdogAt != nil && launchStallAt != nil && serviceAt != nil
                    && decideAt! < watchdogAt! && watchdogAt! < launchStallAt! && launchStallAt! < serviceAt!, true,
                    "接线: 看门狗起来之前按偏好定遥测开关;调试用的启动停顿在看门狗之后、遥测服务之前")
        expectEqual(sourceHas(sourceBody("static func decideRecordingAtLaunch()", in: service),
                              "TelemetryActivity.shared.decideFromPreferences(enabledKey: Keys.enabled, lastHeartbeatDayKey: Keys.lastHeartbeatDay)")
                    && sourceHas(service, "static let enabled = \"np:telemetryEnabled\"")
                    && sourceHas(settings, "static let telemetryEnabled = \"np:telemetryEnabled\""), true,
                    "接线: 启动时提前定开关读的是设置「发送匿名使用数据」同一个偏好键")

        let features = sourceBody("private func features() async -> TelemetryFeatures", in: service)
        expectEqual(["Telemetry.caskroomPaths", "PlayerHealthMonitor.telemetryPermissionGaps()",
                     "let settingsCompared = await TelemetrySettingSnapshot.compare(",
                     "current: [settings.telemetrySettingSnapshot(), store.telemetrySettingSnapshot()],",
                     "defaults: [AppSettings.telemetryDefaultSettingSnapshot(), FeatureSettingsStore.telemetryDefaultSettingSnapshot()])",
                     "settingsChanged: settingsCompared.changed,",
                     "LyricsWindowSession.shouldReopenAtLaunch, \"lyrics-window\""].filter { !sourceHas(features, $0) }, [],
                    "接线: 功能快照取安装渠道、改过的设置(两份设置并在一起比,App 的在前)、缺的权限、歌词窗口开着没有")
        let settingsCompare = sourceBody("public static func compare(current: [TelemetrySettingSnapshot]",
                                         in: sourceText("LyrimuseCore/Telemetry/Telemetry.swift"))
        expectEqual(sourceHas(settingsCompare, "await Task.detached(priority: .utility) {")
                        && sourceHas(settingsCompare, "$0.fingerprints()") && sourceHas(settingsCompare, "$0.choices()")
                        && ["settingFingerprint", "fingerprints()", "choices()", "TelemetrySettingChoices.choice"]
                            .allSatisfy { !sourceHas(features, $0) }, true,
                    "接线: 设置写指纹、认取值在后台线程上做,主线程只取值(运行时查协议遵从按类型扫全表,14 章决策 298)")
        let defaultsBody = sourceBody("static func telemetryDefaultSettingSnapshot()", in: sourceText("lyrimuse/Settings/AppSettings+Telemetry.swift"))
        expectEqual(sourceHas(defaultsBody, "InMemoryUserDefaults.make()") && !sourceHas(defaultsBody, "UserDefaults(suiteName:"), true,
                    "接线: 全默认设置用内存偏好造,不在主线程上跟 cfprefsd 建域 / 清域")
        let offsets = sourceText("LyrimuseCore/Lyrics/LyricsOffsetStore.swift")
        expectEqual(["public func nudgeRadio(by", "public func nudge(by", "public func reset(forKey", "public func setOffset(_ ms"]
            .filter { !sourceHas(sourceBody($0, in: offsets), "TelemetryActivity.shared.noteAction(.offsetAdjusted)") }, [],
                    "接线: 手动调偏移的四个入口各记一次(自动搬运偏移的不记)")
        expectEqual(sourceHas(sourceBody("private func apply(_ c: LyricsSearchService.Candidate) async", in: sourceText("lyrimuse/LyricsManager/LyricsSearchSheet.swift")),
                              "TelemetryActivity.shared.noteAction(.lyricsPicked)"), true, "接线: 手动采用候选、存成功才记")
        let share = sourceText("lyrimuse/UI/LyricShareWindow.swift")
        expectEqual(sourceHas(sourceBody("@MainActor private func copy(", in: share), "if copied { TelemetryActivity.shared.noteAction(.shareCard) }")
                    && sourceHas(sourceBody("@MainActor private func save(", in: share), "TelemetryActivity.shared.noteAction(.shareCard)"),
                    true, "接线: 分享卡拷贝、保存成功各记一次")
        let writeback = sourceBody("func confirm(_ confirmed: Plan? = nil) async", in: sourceText("lyrimuse/LyricsManager/LyricsWritebackController.swift"))
        let writebackFailAt = writeback.range(of: "failure = Self.failureText(result)")?.lowerBound
        let writebackNoteAt = writeback.range(of: "TelemetryActivity.shared.noteAction(.lyricsWriteback)")?.lowerBound
        expectEqual(writebackFailAt != nil && writebackNoteAt != nil && writebackFailAt! < writebackNoteAt!, true,
                    "接线: 手动写入歌曲文件写成功才记(失败返回之后)")
        let source = sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(sourceBody("private func reloadCurrentLyrics()", in: source), "noteLyricsTelemetry(trackKey: reloadSnapshot.trackKey")
                    && sourceHas(sourceBody("private func noteLyricsTelemetry(", in: source), "!isCurrentTrackAdBreak")
                    && sourceHas(sourceBody("private func noteLyricsTelemetry(", in: source), "hasContent || instrumental || noLyrics"),
                    true, "接线: 歌词落定时记歌词结果,广告和还在搜的不记")
        expectEqual(sourceHas(sourceBody("private func reloadCurrentLyrics()", in: source),
                              "source: playerVersion?.source ?? found?.lyricsSource, origin: playerVersion?.origin ?? found?.lyricsOrigin, plainSource: found?.plainLyricsSource")
                    && sourceHas(sourceBody("private func noteLyricsTelemetry(", in: source), "let shown = result == .plain ? plainSource : source"),
                    true, "接线: 来源取显示的那份(播放器自家那份优先),纯文本档取纯文本的来源")
        expectEqual(sourceHas(sourceBody("private func reloadCurrentLyrics()", in: source), "miss: found?.missReason)")
                        && sourceHas(sourceBody("private func noteLyricsTelemetry(", in: source), "miss: miss, language: language, now: now)"), true,
                    "接线: 没找到的原因取条目里那份,一路交到记账")
        let lyricsNote = sourceBody("private func noteLyricsTelemetry(", in: source)
        expectEqual(sourceHas(lyricsNote, "Self.telemetryQueue.async {\nlet language: TelemetrySongLanguage?\nif result == .plain {")
                    && sourceHas(lyricsNote, "let script = Romanizer.songScript(of: plain)\nlanguage = TelemetrySongLanguage(")
                    && sourceHas(lyricsNote, "language = sample.map { TelemetrySongLanguage(script: $0.script, text: $0.text) }")
                    && !sourceHas(lyricsNote, "language = syncEngine.telemetryLanguage"), true,
                    "接线: 歌词语言在后台队列上判,主线程只取样本(系统认语言每次现装模型)")
        let window = sourceText("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(sourceBody("static func markOpen()", in: window), "guard LyricsWindowOpenRecord.markOpen(.standard, invisibly: invisibly) else { return }")
                    && sourceHas(sourceBody("static func markOpen()", in: window), "TelemetryActivity.shared.noteAction(.lyricsWindow)"),
                    true, "接线: 歌词窗口从没开变成开着才记一次")
        expectEqual(window.contains("UserDefaults.standard.set(true, forKey: LyricsWindowSession.openKey)"), false,
                    "接线: 记「窗口开着」都走 markOpen")
        // 每个 @Published 设置要么拿去比、要么写明不比,新加的设置不会悄悄漏掉。
        func captures(_ pattern: String, in text: some StringProtocol) -> Set<String> {
            let text = String(text)
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return Set(re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            })
        }
        let published = captures(#"@Published (?:private\(set\) )?var ([A-Za-z0-9_]+)"#, in: settings)
        let snapshotSource = sourceText("lyrimuse/Settings/AppSettings+Telemetry.swift")
        let compared = captures(#"\("([A-Za-z0-9_]+)", \1\)"#, in: snapshotSource)
        let excludedBody = snapshotSource.range(of: "static let telemetryExcludedSettings").map { snapshotSource[$0.upperBound...] } ?? ""
        let excluded = captures(#""([A-Za-z0-9_]+)""#, in: excludedBody.prefix(while: { $0 != "\n" }))
        expectEqual(published.count > 200, true, "设置快照: 读得到 AppSettings 的属性")
        expectEqual(published.subtracting(compared).subtracting(excluded).sorted(), [],
                    "设置快照: 每个设置要么拿去比、要么写明不比")
        expectEqual(compared.intersection(excluded).sorted(), [], "设置快照: 同一项不会既比又不比")
        expectEqual(compared.subtracting(published).sorted(), [], "设置快照: 比的都是真实存在的设置")
        expectEqual(sourceHas(settings, "init(defaults: UserDefaults = .standard) {\n        defaultsSlot = DefaultsSlot(defaults)"), true,
                    "设置快照: 全默认的那一份用临时域构造,平时照旧用系统的")
        // 引擎读的那份功能设置同样:每个 @Published 要么拿去比、要么写明不比,跟 AppSettings 的不重名。
        let featureStore = sourceText("lyrimuse/Settings/FeatureSettingsStore.swift")
        expectEqual(sourceHas(featureStore, "public static let playerLocalRawValue = \"\(TelemetryLyricsOrder.playerLocal)\""), true,
                    "接线: 顺序表里「播放器自带歌词」的写法跟设置里一致")
        let featurePublished = captures(#"@Published (?:public )?(?:private\(set\) )?var ([A-Za-z0-9_]+)"#, in: featureStore)
        let featureSnapshot = sourceText("lyrimuse/Settings/FeatureSettingsStore+Telemetry.swift")
        let featureCompared = captures(#"\("([A-Za-z0-9_]+)", (?:\1|effective[A-Za-z]+)\)"#, in: featureSnapshot)
        let featureEntryCount = captures(#"\("([A-Za-z0-9_]+)", "#, in: sourceBody("private func telemetrySettingEntries()", in: featureSnapshot)).count
        let featureExcludedBody = featureSnapshot.range(of: "static let telemetryExcludedSettings").map { featureSnapshot[$0.upperBound...] } ?? ""
        let featureExcluded = captures(#""([A-Za-z0-9_]+)""#, in: featureExcludedBody.prefix(while: { $0 != "\n" }))
        expectEqual(featurePublished.count >= 40 && featurePublished.contains("lyricsAutoWriteback"), true,
                    "功能设置快照: 读得到 FeatureSettingsStore 的属性(含 public / private(set) 的写法)")
        expectEqual(featurePublished.subtracting(featureCompared).subtracting(featureExcluded).sorted(), [],
                    "功能设置快照: FeatureSettingsStore 每个设置要么拿去比、要么写明不比")
        expectEqual(featureCompared.intersection(featureExcluded).sorted(), [], "功能设置快照: 同一项不会既比又不比")
        // 翻译来源列表按三个旧设置名报派生值,这三个名字没有同名属性。
        expectEqual(featureCompared.subtracting(featurePublished).sorted(),
                    ["lyricsBergamotTranslation", "lyricsTranslationOnDeviceOnly", "lyricsTranslationService"], "功能设置快照: 比的都是真实存在的设置")
        expectEqual(featureEntryCount, featureCompared.count, "功能设置快照: 比较清单每一项都是「属性名, 同名属性或按档位算出的有效值」")
        expectEqual(featureCompared.intersection(published).sorted(), [], "功能设置快照: 跟 AppSettings 的属性不重名(并进同一份名单)")
        let featureFreshBranch = sourceBody("if Self.isFreshInstall {", in: featureStore)
        let featureDefaults = sourceBody("static func telemetryDefaultSettingSnapshot()", in: featureSnapshot)
        expectEqual(sourceHas(featureFreshBranch, "lastfmMatchMode = .smart") && sourceHas(featureFreshBranch, "lyricsWordFormats = [.ttml]")
                        && sourceHas(featureDefaults, "let pristine = FeatureSettingsStore(unloaded: ())")
                        && sourceHas(featureDefaults, "pristine.lastfmMatchMode = .smart")
                        && sourceHas(featureDefaults, "pristine.lyricsWordFormats = [.ttml]"), true,
                    "功能设置快照: 全默认的那一份不读盘,按全新装机的两处默认抬档(跟 load() 一致)")
        expectEqual(sourceHas(sourceBody("init(unloaded: Void)", in: featureStore), "load()"), false,
                    "功能设置快照: 全默认的那一份不读盘、不写盘")
    }

    do {
        print("\n== 遥测:多选一设置的取值(setting_values)==")
        let inherit = TelemetrySettingChoices.inherit
        expectEqual([TelemetrySettingChoices.choice(OverlayFontWeight.bold), TelemetrySettingChoices.choice(Optional(OverlayFontWeight.light)),
                     TelemetrySettingChoices.choice(OverlayFontWeight?.none), TelemetrySettingChoices.choice(""),
                     TelemetrySettingChoices.choice("bold"), TelemetrySettingChoices.choice(true), TelemetrySettingChoices.choice(5)],
                    ["bold", "light", inherit, inherit, "bold", "true", "5"],
                    "取值写法: 枚举取 rawValue,可选值为 nil、空串记 inherit,开关和整数写成字符串")
        expectEqual([TelemetrySettingChoices.choice(0.5), TelemetrySettingChoices.choice(Set(["a"])),
                     TelemetrySettingChoices.choice(RomanizationScripts.japanese), TelemetrySettingChoices.choice(["k": "v"])],
                    [nil, nil, nil, nil], "取值写法: 小数、集合、选项集、字典不报")
        expectEqual(TelemetrySettingChoices.reported(["menuBarIconStyle": "vinyl", "menuBarIconSize": "huge", "fontFamilyName": "PingFang SC",
                                                      "unknownSetting": "x", "notchExpandedCardStyle": inherit]),
                    ["menuBarIconStyle": "vinyl", "notchExpandedCardStyle": inherit],
                    "只留名单里的设置、名单里的取值(字体名这类自由文本、名单外的取值和设置都丢掉)")
        let allowedSettings = TelemetrySettingChoices.values.map(\.setting)
        expectEqual(Set(allowedSettings).count == allowedSettings.count && allowedSettings.count <= TelemetrySettingChoices.maxSettings
                        && TelemetrySettingChoices.values.allSatisfy { !$0.values.isEmpty && Set($0.values).count == $0.values.count },
                    true, "名单: 设置不重复、不超过上限,每个设置的取值不空不重复")
        let features = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                                         translation: false, romanization: false, machineTranslation: false, accounts: [],
                                         trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false,
                                         settingValues: ["menuBarIconStyle": "vinyl", "fontFamilyName": "PingFang SC"])
        let encoded = String(data: (try? JSONEncoder().encode(features)) ?? Data(), encoding: .utf8) ?? ""
        expectEqual(features.settingValues, ["menuBarIconStyle": "vinyl"], "功能快照: 构造时就按名单筛")
        expectEqual(encoded.contains(#""setting_values":{"menuBarIconStyle":"vinyl"}"#), true, "功能快照: 编码成 setting_values")
        let bare = TelemetryFeatures(surfaces: [], playersSelected: [], lyricsSourceMode: "smart", lyricsSourcesOff: [],
                                     translation: false, romanization: false, machineTranslation: false, accounts: [],
                                     trustedPlayers: [], webPlatforms: [], showInDock: false, launchAtLogin: false, betaUpdates: false)
        expectEqual(String(data: (try? JSONEncoder().encode(bare)) ?? Data(), encoding: .utf8)?.contains("setting_values"), false,
                    "功能快照: 没给取值时不带这个键")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let worker = sourceText("../../telemetry-worker/src/index.js")
        let workerList = "const SETTING_CHOICES = { " + TelemetrySettingChoices.values.map { entry in
            entry.setting + ": [" + entry.values.map { "\"\($0)\"" }.joined(separator: ", ") + "],"
        }.joined(separator: " ") + " };"
        expectEqual(sourceHas(worker, workerList), true, "Worker: SETTING_CHOICES 跟 Core TelemetrySettingChoices.values 逐字一致(含顺序)")
        expectEqual(worker.contains("const MAX_SETTING_CHOICES = \(TelemetrySettingChoices.maxSettings);")
                        && sourceHas(worker, "...(f.setting_values === undefined ? {} : packSettingValues(settingChoices(f.setting_values))),")
                        && sourceHas(worker, "setting_values: settingValueStats(rows),"),
                    true, "Worker: 上限跟 Core 一致,按名单收(旧版不发时不带),统计带分布")

        // 名单要覆盖设置里全部枚举类设置,取值跟各枚举的 rawValue 一致:App 的枚举 selftest 拿不到类型,按源码读。
        let settings = sourceText("lyrimuse/Settings/AppSettings.swift")
        let snapshot = sourceText("lyrimuse/Settings/AppSettings+Telemetry.swift")
        func orderedCaptures(_ pattern: String, in text: String, group: Int = 1) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: group), in: text).map { String(text[$0]) }
            }
        }
        let featureStore = sourceText("lyrimuse/Settings/FeatureSettingsStore.swift")
        let featureSnapshot = sourceText("lyrimuse/Settings/FeatureSettingsStore+Telemetry.swift")
        var types: [String: String] = [:]
        let declRE = #"@Published (?:public )?(?:private\(set\) )?var ([A-Za-z0-9_]+): ([^={\n]+?)\s*[={]"#
        for text in [settings, featureStore] {
            for (name, type) in zip(orderedCaptures(declRE, in: text), orderedCaptures(declRE, in: text, group: 2)) { types[name] = type }
        }
        let appCompared = orderedCaptures(#"\("([A-Za-z0-9_]+)", \1\)"#, in: snapshot)
        let featureCompared = orderedCaptures(#"\("([A-Za-z0-9_]+)", (?:\1|effective[A-Za-z]+)\)"#, in: featureSnapshot)
        let compared = appCompared + featureCompared
        func unreportedSettings(_ text: String) -> Set<String> {
            let line = text.components(separatedBy: "\n").first { $0.contains("static let telemetryUnreportedChoiceSettings") } ?? ""
            return Set(orderedCaptures(#""([A-Za-z0-9_]+)""#, in: line))
        }
        let unreported = unreportedSettings(snapshot).union(unreportedSettings(featureSnapshot))
        var enumBodies: [String: String] = [:]
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let base = root.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: base.appendingPathComponent(rel).path, encoding: .utf8),
                      sourceBytes(text, contain: ": String") else { continue }
                for name in orderedCaptures(#"\benum ([A-Za-z0-9_]+): String\b"#, in: text) where enumBodies[name] == nil {
                    enumBodies[name] = sourceBody("enum \(name): String", in: text)
                }
            }
        }
        func enumCases(_ body: String) -> [(name: String, raw: String)] {
            var depth = 0
            var out: [(name: String, raw: String)] = []
            for line in body.components(separatedBy: "\n") {
                let code = (line.components(separatedBy: "//").first ?? "").trimmingCharacters(in: .whitespaces)
                if depth == 1, code.hasPrefix("case ") {
                    for item in code.dropFirst(5).split(separator: ",") {
                        let pieces = item.components(separatedBy: "=")
                        let name = pieces[0].trimmingCharacters(in: CharacterSet(charactersIn: " `"))
                        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
                        out.append((name, pieces.count == 2 ? pieces[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"")) : name))
                    }
                }
                depth += code.filter { $0 == "{" }.count - code.filter { $0 == "}" }.count
            }
            return out
        }
        func enumRawValues(_ body: String) -> [String] { enumCases(body).map(\.raw) }
        func enumName(_ type: String) -> String {
            String(type.trimmingCharacters(in: CharacterSet(charactersIn: "?")).split(separator: ".").last ?? "")
        }
        expectEqual([enumRawValues(enumBodies["OverlayFontWeight"] ?? ""), enumRawValues(enumBodies["LyricSecondaryLine"] ?? ""),
                     enumRawValues(enumBodies["OverlayDuetAlignmentOverride"] ?? "")],
                    [OverlayFontWeight.allCases.map(\.rawValue), LyricSecondaryLine.allCases.map(\.rawValue),
                     OverlayDuetAlignmentOverride.allCases.map(\.rawValue)],
                    "名单守卫: 按源码读出的枚举取值跟 Core 枚举的 allCases 一致(读法本身没读错)")
        let enumSettings = compared.filter { enumBodies[enumName(types[$0] ?? "")] != nil }
        expectEqual(enumSettings.count >= 55, true, "名单守卫: 读到了设置里的枚举类设置(\(enumSettings.count) 个,守卫自身没跑空)")
        let featureEnumSettings = featureCompared.filter { enumBodies[enumName(types[$0] ?? "")] != nil }
        expectEqual(["lastfmMatchMode", "lastfmScrobblePoint", "lyricsSourceMode", "lyricsTranslationLanguage", "networkProxy"]
                        .filter { !featureEnumSettings.contains($0) }, [],
                    "名单守卫: 读到了功能设置里的枚举类设置(public 的写法也认得)")
        expectEqual(enumSettings.filter { !allowedSettings.contains($0) && !unreported.contains($0) }, [],
                    "名单: 设置里每个枚举类设置要么登记取值,要么写进 telemetryUnreportedChoiceSettings")
        expectEqual(allowedSettings, compared.filter(allowedSettings.contains), "名单: 设置都在比较清单里,按它的顺序排")
        // 名单里不是枚举的几项单独写明取值,别的类型(字体名、颜色这类自由文本)进名单会在这里红。
        let digestSources = [inherit, "lastfm", "listenbrainz"]
        let special: [String: [String]] = [
            "menuBarIconShowsArtwork": ["false", "true"],
            "lyricsSweepGapSecs": ["1", "2", "3", "5", "10"],
            "lyricsTranslationService": ["off"] + TranslationService.keyRequiredCases.map(\.rawValue) + [TranslationService.llm.rawValue],
            "weeklyDigestSource": digestSources, "dailyDigestSource": digestSources,
            "monthlyDigestSource": digestSources, "yearlyDigestSource": digestSources,
            "notchExpandedLyricListLines": NotchExpandedMetrics.lyricListLineCounts.map(String.init),
            "notchContentWidth": TelemetryNotchBands.labels(setting: "notchContentWidth"),
            "notchExpandedContentWidth": TelemetryNotchBands.labels(setting: "notchExpandedContentWidth"),
            "notchFontSize": TelemetryNotchBands.labels(setting: "notchFontSize"),
            "lyricsWindowRomanizationFontWeight": [inherit] + OverlayFontWeight.allCases.map(\.rawValue),
            "lyricsWindowTranslationFontWeight": [inherit] + OverlayFontWeight.allCases.map(\.rawValue),
        ]
        let mismatched = TelemetrySettingChoices.values.filter { entry in
            let type = types[entry.setting] ?? ""
            if let body = enumBodies[enumName(type)], special[entry.setting] == nil {
                return entry.values != (type.hasSuffix("?") ? [inherit] : []) + enumRawValues(body)
            }
            return entry.values != special[entry.setting]
        }.map(\.setting)
        expectEqual(mismatched, [], "名单: 每个设置的取值跟它的枚举 allCases(可选值前加 inherit)或写明的取值逐字一致")
        expectEqual(TelemetrySettingChoices.values.first { $0.setting == "menuBarIconStyle" }?.values.count, 13,
                    "名单: 菜单栏图标 13 种样式(12 款单色加「App 图标」)都在")

        // 接收端入库只存跟底表不一样的取值(telemetry-worker/src/setting-base.js,14 章决策 357)。最新一号底表要跟 App 的默认值一致:
        // App 的设置类 selftest 拿不到,默认值按源码读(属性初值、init 里的兜底值,常量追到枚举的 rawValue)。
        let baseSource = sourceText("../../telemetry-worker/src/setting-base.js")
        let baseTables = baseSource.range(of: "const BASE_1 = {").flatMap { from in
            baseSource.range(of: "\n// ", range: from.upperBound..<baseSource.endIndex).map { String(baseSource[from.upperBound..<$0.lowerBound]) }
        } ?? ""
        var baseDefaults: [String: String] = [:]
        let basePair = #"([A-Za-z0-9]+): "([^"]*)""#
        for (setting, value) in zip(orderedCaptures(basePair, in: baseTables), orderedCaptures(basePair, in: baseTables, group: 2)) {
            baseDefaults[setting] = value
        }
        let settingsCode = settings.replacingOccurrences(of: "`", with: "")
        let featureCode = featureStore.replacingOccurrences(of: "`", with: "")
        func constant(_ name: String, in text: String) -> String? {
            orderedCaptures("static let \(name)(?:: [A-Za-z0-9_.?]+)? = ([^\\n]+?) *(?://.*)?\\n", in: text).first
        }
        func defaultValue(_ expression: String, _ body: String, depth: Int = 0) -> String? {
            guard depth < 6 else { return nil }
            if expression == "\"\"" || expression == "nil" { return inherit }
            if ["true", "false"].contains(expression) || Int(expression) != nil { return expression }
            let parts = expression.components(separatedBy: ".")
            guard parts.count == 2 else { return nil }
            let owner = parts[0], name = parts[1]
            if owner == "Self" || owner == "FeatureSettingsStore" {
                return (constant(name, in: settingsCode) ?? constant(name, in: featureCode)).flatMap { defaultValue($0, body, depth: depth + 1) }
            }
            if let hit = enumCases(body).first(where: { $0.name == name }) { return hit.raw }
            return constant(name, in: body).flatMap { defaultValue($0, body, depth: depth + 1) }
        }
        /// 分档的几项:出厂值落在哪一档。
        func defaultBand(_ setting: String, _ constantName: String) -> String {
            constant(constantName, in: settingsCode).flatMap(Double.init).flatMap { TelemetryNotchBands.label(setting: setting, value: $0) } ?? ""
        }
        // 兜底写在 Core 函数里的,直接问 Core;翻译服务是从来源列表算出来的,全新的一份一家都没开。
        let coreDefaults = ["perWordReadingPosition": PerWordReadingPosition.stored(nil).rawValue,
                            "notchExpandedLyricListLines": String(NotchExpandedMetrics.defaultLyricListLineCount),
                            "notchContentWidth": defaultBand("notchContentWidth", "defaultNotchContentWidth"),
                            "notchExpandedContentWidth": defaultBand("notchExpandedContentWidth", "defaultNotchExpandedContentWidth"),
                            "notchFontSize": sourceHas(settings, "static let defaultNotchFontSize = Double(NotchLyricRowMetrics.defaultMainFontSize)")
                                ? TelemetryNotchBands.label(setting: "notchFontSize", value: Double(NotchLyricRowMetrics.defaultMainFontSize)) ?? "" : "",
                            "lyricsTranslationService": sourceHas(featureSnapshot, "?.id ?? \"off\"") ? "off" : ""]
        let sourceDefaults = allowedSettings.map { setting -> String in
            if let value = coreDefaults[setting] { return value }
            let body = (enumBodies[enumName(types[setting] ?? "")] ?? "").replacingOccurrences(of: "`", with: "")
            let statement = orderedCaptures("\\n {8}\(setting) = ((?:[^\\n]|\\n {9,})*)", in: settingsCode).first
            let expression = statement.map { orderedCaptures(#"(?:\?\?|fallback:) ([^\s,)]+)"#, in: $0).last ?? "" }
                ?? orderedCaptures("pristine\\.\(setting) = ([^\\s]+)", in: featureSnapshot).first
                ?? orderedCaptures("@Published public var \(setting)(?:: [A-Za-z0-9_.?]+)? = ([^\\s]+)", in: featureCode).first ?? ""
            return defaultValue(expression, body) ?? "(读不出:\(expression))"
        }
        expectEqual(zip(allowedSettings, sourceDefaults).filter { baseDefaults[$0] != $1 }.map { "\($0) 源码 \($1) 底表 \(baseDefaults[$0] ?? "没有")" }, [],
                    "Worker: 最新一号底表跟 App 的默认值一致(改了默认值、加了多选一设置要在 SETTING_BASES 末尾加一号,别改旧的)")
        expectEqual(Set(baseDefaults.keys), Set(allowedSettings), "Worker: 底表里的设置就是名单里的设置")

        expectEqual(sourceHas(featureStore, "public static let lyricsSweepGapChoices = [1, 2, 3, 5, 10]")
                        && sourceHas(sourceText("lyrimuse/AccountLinkingTab.swift"), "case \"lastfm\": if lastfmOK { return \"lastfm\" }\ncase \"listenbrainz\": if lbOK { return \"listenbrainz\" }"),
                    true, "名单: 扫描间隔的可选档、听歌报告数据来源的两种取值跟写明的一致")
        let service = sourceText("lyrimuse/Settings/TelemetryService.swift")
        expectEqual(sourceHas(sourceBody("private func features() async -> TelemetryFeatures", in: service),
                              "settingValues: settingsCompared.choices,")
                        && sourceHas(sourceBody("func telemetrySettingSnapshot() -> TelemetrySettingSnapshot", in: featureSnapshot),
                                     "TelemetrySettingSnapshot(telemetrySettingEntries())")
                        && sourceHas(sourceBody("func previewHeartbeat(includingToday: Bool = false) async throws -> Data", in: service),
                                     "features: await features(),")
                        && sourceHas(sourceBody("func telemetrySettingSnapshot() -> TelemetrySettingSnapshot", in: snapshot),
                                     "TelemetrySettingSnapshot(telemetrySettingEntries())")
                        && sourceHas(sourceBody("public func choices() -> [String: String]", in: sourceText("LyrimuseCore/Telemetry/Telemetry.swift")),
                                     "TelemetrySettingChoices.reported(current)"),
                    true, "接线: 心跳和本机预览(debug/telemetry-preview)都带当前取值,发出前按名单筛")
    }
    do {
        print("\n== 遥测:软件更新的现状(update)==")
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        func pending(_ version: String?, _ hours: Double?, current: String = "1.15.0") -> String {
            U.pendingBucket(pendingVersion: version, currentVersion: current,
                            pendingSince: hours.map { now.addingTimeInterval(-$0 * 3600) }, now: now)
        }
        expectEqual([pending(nil, 5), pending("1.16.0", nil), pending("1.15.0", 50), pending("1.14.0", 50)],
                    ["none", "none", "none", "none"], "待装: 没有待装、没记时刻、就是这一版或更旧的都算 none")
        expectEqual([pending("1.16.0", 0), pending("1.16.0", 23.9), pending("1.16.0", 24), pending("1.16.0", 71.9), pending("1.16.0", 72),
                     pending("1.16.0", 7 * 24), pending("1.16.0", 30 * 24), pending("1.16.0", -5)],
                    ["<1d", "<1d", "1-3d", "1-3d", "3-7d", "7-30d", "30d+", "<1d"], "待装: 按天分档,时刻在将来(改过系统时间)算刚开始")
        expectEqual([pending("1.16.0-beta.1", 30), pending("custom", 30, current: "1.15.0"), pending("1.15.0-beta.2", 30)],
                    ["1-3d", "1-3d", "none"], "待装: 比现在新的测试版算;版本号认不出时不同就算;比正式版旧的测试版不算")

        let domain = "SUSparkleErrorDomain", reasonKey = "SPUNoUpdateFoundReason"
        func result(_ error: NSError?, appcastLoaded: Bool = true, found: Bool = false) -> String? {
            U.checkResult(error: error, sparkleDomain: domain, noUpdateReasonKey: reasonKey, appcastLoaded: appcastLoaded, found: found)
        }
        func sparkle(_ code: Int, _ info: [String: Any] = [:]) -> NSError { NSError(domain: domain, code: code, userInfo: info) }
        let urlError = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        expectEqual([result(nil, found: true), result(sparkle(1001)), result(sparkle(1001, [reasonKey: NSNumber(value: 1)])),
                     result(sparkle(1001, [reasonKey: NSNumber(value: 3)]))],
                    ["available", "up_to_date", "up_to_date", "os_too_old"], "检查结果: 没出错 = 有新版;没有新版看原因,系统太旧单列")
        expectEqual([result(sparkle(1002)), result(sparkle(1000)), result(sparkle(1000, [NSUnderlyingErrorKey: urlError]))],
                    ["error_appcast", "error_appcast", "error_appcast"],
                    "检查结果: 取不下 appcast、拿到的不是 appcast 都算取 appcast 失败,不看下层错误")
        expectEqual([result(sparkle(2001)), result(sparkle(2001, [NSUnderlyingErrorKey: urlError])), result(urlError),
                     result(sparkle(3000, [NSUnderlyingErrorKey: urlError]))],
                    ["error_download", "error_download", "error_network", "error_network"],
                    "检查结果: 下载失败单列;别的环节下层是网络错误的算网络")
        expectEqual([result(sparkle(2001, [NSUnderlyingErrorKey: urlError]), appcastLoaded: false), result(sparkle(2001), appcastLoaded: false),
                     result(sparkle(1001), appcastLoaded: false), result(sparkle(3001), appcastLoaded: false)],
                    ["error_appcast", "error_appcast", "up_to_date", "error_signature"],
                    "检查结果: 这一轮还没读到 appcast 时的 2001 是取 appcast 连不上(Sparkle 2.9 跟下载包失败同一个码),别的码不受影响")
        expectEqual([result(sparkle(3001)), result(sparkle(3002)), result(sparkle(1)), result(sparkle(2))],
                    ["error_signature", "error_signature", "error_signature", "error_signature"], "检查结果: 签名、校验算签名")
        expectEqual([result(sparkle(1003)), result(sparkle(1004)), result(sparkle(4005)), result(sparkle(4012)), result(sparkle(4007))],
                    ["error_install", "error_install", "error_install", "error_install", "error_install"],
                    "检查结果: 从磁盘映像运行、续装拿不到更新项(1004,只在接着装上一轮留下的更新时出现)、4000 段算安装")
        expectEqual([result(sparkle(3000)), result(sparkle(5000)), result(NSError(domain: "Other", code: 9))],
                    ["error_other", "error_other", "error_other"], "检查结果: 其余算其他")
        expectEqual([result(nil), result(nil, appcastLoaded: false), result(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))],
                    [nil, nil, nil], "检查结果: 没报过找到新版、error 又是 nil 的一轮是用户取消了检查(Sparkle 2.10.1 取消时 error 是 nil),不记")
        expectEqual([result(nil, found: true), result(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError), found: true)],
                    ["available", nil], "检查结果: 找到新版后用户取消下载(error 照样是 nil)算有新版")
        expectEqual([U.lastCheck(recorded: nil, everChecked: false), U.lastCheck(recorded: nil, everChecked: true),
                     U.lastCheck(recorded: "error_network", everChecked: true), U.lastCheck(recorded: "garbage", everChecked: true)],
                    ["never", "unknown", "error_network", "unknown"], "检查结果: 没查过 never,查过没记下 unknown,记下的不认识也算 unknown")
        func lastAvailable(_ found: String?, current: String) -> String {
            U.lastCheck(recorded: "available", everChecked: true, availableVersion: found, currentVersion: current)
        }
        expectEqual([lastAvailable("1.16.0", current: "1.15.0"), lastAvailable("1.15.0", current: "1.15.0"),
                     lastAvailable("1.15.0", current: "1.16.0"), lastAvailable("1.16.0-beta.1", current: "1.15.0"),
                     lastAvailable("1.15.0-beta.2", current: "1.15.0"), lastAvailable("custom", current: "1.15.0"),
                     lastAvailable(nil, current: "1.15.0")],
                    ["available", "unknown", "unknown", "available", "unknown", "available", "available"],
                    "检查结果: 记下的新版已经装上(不比现在新)算 unknown;认不出的版本号只认字面相同;没记版本照旧")
        expectEqual(U.lastCheck(recorded: "up_to_date", everChecked: true, availableVersion: "1.15.0", currentVersion: "1.15.0"),
                    "up_to_date", "检查结果: 只有 available 看记下的版本")

        let home = "/Users/someone"
        expectEqual([U.location(bundlePath: "/Applications/Lyrimuse.app", homeDirectory: home),
                     U.location(bundlePath: "/Users/someone/Applications/Lyrimuse.app", homeDirectory: home + "/"),
                     U.location(bundlePath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Lyrimuse.app", homeDirectory: home),
                     U.location(bundlePath: "/Volumes/Lyrimuse/Lyrimuse.app", homeDirectory: home),
                     U.location(bundlePath: "/Users/someone/Downloads/Lyrimuse.app", homeDirectory: home),
                     U.location(bundlePath: "/Users/other/Applications/Lyrimuse.app", homeDirectory: home)],
                    ["applications", "user_applications", "translocated", "volume", "other", "other"], "位置: 只报类别")
        let uptimes: [TimeInterval] = [59 * 60, 3600, 23.9 * 3600, 24 * 3600, 72 * 3600, 7 * 86_400, 30 * 86_400]
        expectEqual(uptimes.map { U.uptimeBucket(seconds: $0) },
                    ["<1h", "1-24h", "1-24h", "1-3d", "3-7d", "7-30d", "30d+"], "运行时长: 分档")
        let odd = U(autoCheck: true, autoDownload: true, pending: "2d", lastCheck: "SUError", location: "/Users/x", uptime: "5h",
                    source: "r2", sourceSetting: "china", downloadSource: "github_retry")
        expectEqual([odd.pending, odd.lastCheck, odd.location, odd.uptime, odd.source, odd.sourceSetting, odd.downloadSource],
                    ["none", "unknown", "other", "<1h", "none", "auto", "none"], "现状: 名单外的取值发不出去")
        let downloaded = U(autoCheck: true, autoDownload: true, pending: "none", lastCheck: "up_to_date", location: "applications",
                           uptime: "<1h", downloadSource: "github_fallback")
        let encoded = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(downloaded))) as? [String: Any]
        expectEqual([encoded?["download_source"] as? String, U(autoCheck: true, autoDownload: true, pending: "none", lastCheck: "up_to_date",
                                                               location: "applications", uptime: "<1h").downloadSource],
                    ["github_fallback", "none"], "现状: 上次下载用的源按 download_source 发,没下过是 none")
        expectEqual([U.sources, U.sourceSettings],
                    [["none", "mirror", "github", "mirror_fallback", "github_fallback"], ["auto", "mirror", "github"]],
                    "现状: 读的源(换过源的带 _fallback)与更新源三档")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let worker = sourceText("../../telemetry-worker/src/index.js")
        func jsList(_ name: String, _ values: [String]) -> String {
            "const \(name) = [" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "];"
        }
        expectEqual([jsList("UPDATE_PENDING", U.pendingBuckets), jsList("UPDATE_LAST_CHECK", U.lastCheckResults),
                     jsList("UPDATE_LOCATIONS", U.locations), jsList("UPDATE_UPTIME", U.uptimeBuckets),
                     jsList("UPDATE_SOURCES", U.sources), jsList("UPDATE_SOURCE_SETTINGS", U.sourceSettings)].filter { !worker.contains($0) }, [],
                    "Worker: 软件更新现状的六份名单跟 Core 逐字一致(含顺序)")
        expectEqual(sourceHas(worker, "update: cleanUpdate(f.update),") && sourceHas(worker, "update_status: updateStatusStats(rows),")
                        && sourceHas(worker, "download_source: oneOf(u.download_source, UPDATE_SOURCES),"),
                    true, "Worker: 按名单收 update(旧版不发时不带),统计带 update_status(行为单测在 telemetry-worker/test/update-status.test.mjs)")
        let service = sourceText("lyrimuse/Settings/TelemetryService.swift")
        let updater = sourceText("lyrimuse/Settings/SparkleUpdaterManager.swift")
        expectEqual(sourceHas(sourceBody("private func features() async -> TelemetryFeatures", in: service),
                              "update: SparkleUpdaterManager.shared.telemetryStatus())")
                        && sourceHas(updater, "let result = sourceState.checkResult(error: error, sparkleDomain: SUSparkleErrorDomain, noUpdateReasonKey: SPUNoUpdateFoundReasonKey) recordCheckResult(result) retryPlan.afterCycle(result: result)")
                        && sourceHas(updater, "downloadSource: defaults.string(forKey: UpdateKeys.lastDownloadSource) ?? TelemetryUpdateStatus.noSource)")
                        && sourceHas(updater, "emit(.cycleFinished(error: error.map { $0 as NSError }))")
                        && sourceHas(sourceBody("private func handle(_ event: UpdaterDelegateBridge.Event)", in: updater),
                                  "sourceState.found = true recordCheckResult(TelemetryUpdateStatus.available, version: version)"),
                    true, "接线: 心跳带软件更新现状(含上次下载用的源);一轮检查结束按 Sparkle 的错误记结果、据结果排补查,查到新版(已下好被攥着、这一轮不结束)时先记有新版")
        let record = sourceBody("private func recordCheckResult(_ result: String?, version: String? = nil)", in: updater)
        expectEqual(sourceHas(sourceBody("func telemetryStatus(now: Date = Date()) -> TelemetryUpdateStatus", in: updater),
                              "availableVersion: defaults.string(forKey: UpdateKeys.lastCheckAvailableVersion), currentVersion: Self.appVersionString")
                        && sourceHas(record, "if result != TelemetryUpdateStatus.available { defaults.removeObject(forKey: UpdateKeys.lastCheckAvailableVersion)")
                        && sourceHas(record, "} else if let version { defaults.set(version, forKey: UpdateKeys.lastCheckAvailableVersion)"),
                    true, "接线: 记「有新版」时带上查到的版本、别的结果清掉;心跳拿它跟现在的版本比,装上之后不再报有新版")
    }
    telemetryFirstDayChecks()
    telemetryNotchChecks()
    telemetryNotchUsageChecks()
}
