import Foundation
import MachO
import LyrimuseCoreBase

/// 一次主线程卡顿(`MainThreadWatchdog` 报「unresponsive」)的概况,跟着那一天的活动随心跳发出。
/// 只有分档、枚举值、换页次数、主线程 CPU 时间和调用栈帧(系统库符号、Lyrimuse 自己的偏移),不带歌名、路径和账号。见 14 章决策 183。
public struct TelemetryHang: Codable, Equatable, Sendable {
    /// 卡了多久:`durationBuckets` 之一;还没恢复(随后被强制退出、或这一条写进去时还卡着)是 `unrecovered`。
    public var duration: String
    /// 卡住时 App 已经醒着跑了多久(不含睡眠),`elapsedBuckets` 之一。
    public var sinceLaunch: String
    /// 离上一次系统唤醒多久;启动以来没睡过为 nil。
    public var sinceWake: String?
    /// 最近一次放歌的播放器(`Telemetry.playerTag`)。
    public var player: String?
    /// 卡住前开着的窗口(`windowTags` 里的取值)。
    public var windows: [String]
    /// 卡住时设置窗口停在哪一页(`settingsPages` 里的取值,读 `SettingsPageSnapshot`);设置窗口关着为 nil,编码时不带这个键。
    public var settingsPage: String?
    /// 系统温度状态:nominal / fair / serious / critical。
    public var thermal: String
    /// 采样到的主线程调用栈:最深的几帧,再接最深的几个 Lyrimuse 自己的帧,都按从深到浅排;没采样时为空。
    public var stack: [TelemetryCrash.Frame]
    /// 停顿期间主线程被系统压着(`MainThreadThrottle.reasons` 里的取值,排好序);没看到为 nil,编码时不带这个键。
    public var throttled: [String]?
    /// 停顿期间看到的最紧的系统内存压力档位(`HangMemory.pressureLevels`);读不到为 nil,编码时不带这个键。
    public var memoryPressure: String?
    /// 停顿期间 App 进程的换页次数(page-in):先记到报卡顿那一刻为止的,恢复时补成整段的;读不到为 nil,编码时不带这个键。
    public var pageins: Int?
    /// 停顿期间主线程用掉的 CPU 时间(毫秒,`MainThreadCPU`):先记到报卡顿那一刻为止的,恢复时补成整段的;
    /// 读不到为 nil,编码时不带这个键。
    public var mainCPUMilliseconds: Int?
    /// 报卡顿那一刻 App 进程的内存占用分档(`TelemetryPerformance.memoryBuckets`);读不到为 nil,编码时不带这个键。见 14 章决策 310。
    public var appMemory: String?
    /// 记这一条时的 App 版本(`CFBundleShortVersionString`)。心跳带的是发出时的版本,升级当天旧版记的卡顿要按这一项归版本;
    /// 取不到为 nil,编码时不带这个键,接收端退回心跳的版本。
    public var appVersion: String?
    /// 记这一条的那个进程主程序的 Mach-O UUID(`currentBinaryUUID`,格式同 `CrashReportSummary.mainImageUUID`)。跟 `appVersion`
    /// 一样是记的时候定下的,别的进程补报时不换;拿官方发版包的清单比,分得出官方构建和自编 / 分叉构建(14 章决策 255)。
    /// 读不到为 nil,编码时不带这个键。
    public var binaryUUID: String?
    /// 调试深链 / 启动参数故意造的停顿(`MainThreadWatchdog.simulateStall`)为 true:接收端照存,统计不算,
    /// 当天活动也不计进卡顿次数。真卡顿为 nil,编码时不带这个键。
    public var simulated: Bool?

    public init(duration: String = TelemetryHang.unrecovered, sinceLaunch: String, sinceWake: String?, player: String? = nil,
                windows: [String], thermal: String, stack: [TelemetryCrash.Frame] = [], throttled: [String]? = nil,
                memoryPressure: String? = nil, pageins: Int? = nil, mainCPUMilliseconds: Int? = nil, appVersion: String? = nil,
                binaryUUID: String? = nil, simulated: Bool? = nil, settingsPage: String? = nil, appMemory: String? = nil) {
        self.duration = duration
        self.sinceLaunch = sinceLaunch
        self.sinceWake = sinceWake
        self.player = player
        self.windows = windows
        self.thermal = thermal
        self.stack = stack
        self.throttled = throttled
        self.memoryPressure = memoryPressure
        self.pageins = pageins
        self.mainCPUMilliseconds = mainCPUMilliseconds
        self.appVersion = appVersion
        self.binaryUUID = binaryUUID
        self.simulated = simulated
        self.settingsPage = settingsPage
        self.appMemory = appMemory
    }

    enum CodingKeys: String, CodingKey {
        case duration, sinceLaunch = "since_launch", sinceWake = "since_wake", player, windows, thermal, stack, throttled
        case memoryPressure = "memory_pressure", pageins, mainCPUMilliseconds = "main_cpu_ms", appVersion = "app_version"
        case binaryUUID = "binary_uuid", simulated, settingsPage = "settings_page", appMemory = "app_memory"
    }

    public static let unrecovered = "unrecovered"
    /// 本进程的 App 版本,看门狗记概况时填进 `appVersion`;不是以 App 身份跑(selftest)时为 nil。
    public static let currentAppVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    /// 本进程主程序的 Mach-O UUID(dyld 第 0 个映像的 `LC_UUID`),看门狗记概况时填进 `binaryUUID`。
    public static let currentBinaryUUID: String? = _dyld_get_image_header(0).flatMap { machOUUID(header: $0) }

    /// 已映射进内存的 64 位 Mach-O 头里的 `LC_UUID`,大写带连字符;不是 64 位头、没有这条、全 0 时为 nil。
    public static func machOUUID(header: UnsafePointer<mach_header>) -> String? {
        guard header.pointee.magic == MH_MAGIC_64 else { return nil }
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.loadUnaligned(as: load_command.self)
            if load.cmd == UInt32(LC_UUID) {
                let uuid = command.loadUnaligned(as: uuid_command.self).uuid
                return CrashReportSummary.normalizedUUID(UUID(uuid: uuid).uuidString)
            }
            guard load.cmdsize >= UInt32(MemoryLayout<load_command>.size) else { return nil }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return nil
    }
    /// Worker(telemetry-worker/src/index.js 的 HANG_DURATIONS / HANG_ELAPSED / HANG_WINDOWS / HANG_THERMAL)认的取值,两处一起改。
    public static let durationBuckets = ["5-10s", "10-30s", "30s+", unrecovered]
    public static let elapsedBuckets = ["<1m", "1-10m", "10-60m", "1-6h", "6h+"]
    public static let thermalStates = ["nominal", "fair", "serious", "critical"]
    /// 前面几个是 SwiftUI 场景 id(窗口标识里含它,设置窗口的标识里含 `Settings`);`menubar-panel` 是菜单栏面板。
    public static let windowTags = ["settings", "lyrics-manager", "lyrics-window", "lyrics-quick-search", "lyrics-share",
                                    "whats-new", "onboarding", "menubar-panel"]
    /// 设置窗口的页:深链 `settings/<路径>` 的路径,有页内分段的页另有「路径/分段」(分段取深链里的名字,不取别名)。
    /// 只报这份名单里的取值。Worker(telemetry-worker/src/index.js 的 HANG_SETTINGS_PAGES)认同一份,两处一起改;
    /// selftest 按 `SettingsDeepLink` 的路径表、分段表核对它。见 14 章决策 241。
    public static let settingsPages = [
        "lyrics", "lyrics/fetch", "lyrics/translation", "lyrics/display", "lyrics/manage",
        "player", "player/players", "player/linkage", "player/permissions",
        "appearance", "appearance/overlay", "appearance/notch", "appearance/menu-bar", "appearance/touch-bar",
        "appearance/lyrics-window",
        "shortcuts", "general", "about",
        "account/listenbrainz", "account/listenbrainz/stats", "account/listenbrainz/chart", "account/listenbrainz/footprint", "account/listenbrainz/settings", "account/relay", "account/bark",
        "account/lastfm", "account/lastfm/stats", "account/lastfm/chart", "account/lastfm/on-this-day", "account/lastfm/settings",
        "account/discord", "account/discord/display", "account/discord/buttons", "account/discord/privacy",
        "software-update", "lastfm-suggestions", "linked-platforms", "labs", "labs/lyric-plugins",
    ]

    /// 深链路径 + 那一页存的分段取值(`SettingsDeepLink.sectionTable` 里的值)→ `settingsPages` 里的取值。
    /// 分段认不出时只报到页,页认不出为 nil。
    public static func settingsPage(path: String, section: String?) -> String? {
        guard settingsPages.contains(path) else { return nil }
        guard let section, let table = SettingsDeepLink.sectionTable[path] else { return path }
        let name = table.values.keys.sorted().first { table.values[$0] == section && settingsPages.contains(path + "/" + $0) }
        return name.map { path + "/" + $0 } ?? path
    }

    /// 栈里最多几帧:最深的 `leafFrames` 帧 + `ownFrames` 个说明「谁在那儿等」的帧(自家帧优先,不够时补系统帧)。接收端最多收 6 帧。
    public static let leafFrames = 3, ownFrames = 3
    public static let symbolLimit = 200

    public static func durationBucket(seconds: TimeInterval) -> String {
        seconds < 10 ? "5-10s" : seconds < 30 ? "10-30s" : "30s+"
    }

    public static func elapsedBucket(seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: return "<1m"
        case ..<600: return "1-10m"
        case ..<3600: return "10-60m"
        case ..<21_600: return "1-6h"
        default: return "6h+"
        }
    }

    public static func thermalTag(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "nominal"
        }
    }

    /// 窗口标识 → `windowTags` 里的取值;认不出的不报。
    public static func windowTag(identifier: String) -> String? {
        if identifier == "menubar-panel" { return identifier }
        return windowTags.first { $0 != "menubar-panel" && identifier.localizedCaseInsensitiveContains($0) }
    }

    public static func windowTags(identifiers: [String]) -> [String] {
        Array(Set(identifiers.compactMap(windowTag(identifier:)))).sorted()
    }

    /// 从 `/usr/bin/sample` 的输出里取主线程最重的那条调用路径:最深的 `leafFrames` 帧,再接路径上最深的 `ownFrames` 个
    /// `executable` 自己的帧(前面已经取到的不重复),都按从深到浅排。自家帧不够 `ownFrames` 个时(常见的是只剩进程入口,
    /// 主线程停在系统代码里的 `mach_msg`),空出来的名额给路径上的系统帧:先给 `nestingMarkers`(嵌套的事件循环、主队列回调、
    /// 弹菜单这类,说明为什么主队列上的探测任务等不到),再给最深的、不属于 run loop 等事件那几层(`runLoopPlumbing`)的帧。
    /// 发版包剥了符号,自家帧只有偏移(跟崩溃摘要的 `imageOffset` 同一口径,用发版符号包能还原);有符号的(本机构建)带符号。
    /// 找不到主线程时返回空。见 14 章决策 194。
    ///
    /// 最重的那条是顶层 run loop 在等事件(`isTopLevelIdle`),而不在等的样本至少占 `minStallShare` 时,改取不在等的那部分里
    /// 最重的路径:看门狗卡满 `MainThreadWatchdog.sampleAfter` 才起 `sample`,它还要零点几到一秒多才开始取样,短停顿常常采到一半
    /// 已经恢复,2 秒里多数样本是恢复后的空闲。平时空闲的主线程不在等的样本不到 1%。见 14 章决策 243。
    public static func mainThreadStack(fromSample text: String, executable: String) -> [TelemetryCrash.Frame] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let graph = lines.firstIndex(where: { $0.hasPrefix("Call graph:") }) else { return [] }
        let threads = lines[(graph + 1)...].indices.filter { lines[$0].contains("Thread_") && countColumn(lines[$0]) != nil }
        guard let header = threads.first(where: { lines[$0].contains("com.apple.main-thread") }) ?? threads.first,
              let tree = SampleTree(lines: lines, header: header) else { return [] }
        let heaviest = tree.path { tree.count[$0] }
        var path = heaviest
        if isTopLevelIdle(heaviest.compactMap { tree.frame[$0] }),
           Double(tree.busy[0]) >= minStallShare * Double(tree.count[0]) {
            path = tree.path { tree.busy[$0] }
        }
        let deepestFirst = Array(path.compactMap { tree.frame[$0] }.reversed())
        let rest = Array(deepestFirst.indices.dropFirst(leafFrames))
        var chosen = Array(rest.filter { deepestFirst[$0].image == executable }.prefix(ownFrames))
        let spare = ownFrames - chosen.count
        if spare > 0 {
            let system = rest.filter { deepestFirst[$0].image != executable && !isRunLoopPlumbing(deepestFirst[$0]) }
            var seenKinds = Set<Int>()
            let markers = system.filter { index in
                guard let kind = nestingKind(deepestFirst[index]) else { return false }
                return seenKinds.insert(kind).inserted
            }
            let others = system.filter { nestingKind(deepestFirst[$0]) == nil }
            chosen.append(contentsOf: (markers + others).prefix(spare))
        }
        return Array(deepestFirst.prefix(leafFrames)) + chosen.sorted().map { deepestFirst[$0] }
    }

    /// 最重路径是顶层空闲时,不在等的样本占到这么多才改取它们(14 章决策 243)。
    static let minStallShare = 0.05

    /// 这条路径(从浅到深)是不是主线程在顶层 run loop 里等事件:经过 run loop 等消息那一层(`__CFRunLoopServiceMachPort`),
    /// 而且没有任何嵌套循环 / 主队列回调这类线索帧(`nestingKind`)。
    public static func isTopLevelIdle(_ path: [TelemetryCrash.Frame]) -> Bool {
        path.contains { $0.symbol?.hasPrefix("__CFRunLoopServiceMachPort") == true } && !path.contains { nestingKind($0) != nil }
    }

    /// 主线程那一段调用图建成的树:下标 0 是线程那一行,其余按出现顺序。`count` 是含子节点的样本数,
    /// `busy` 是其中不是顶层空闲(`isTopLevelIdle`)的样本数。
    struct SampleTree {
        var frame: [TelemetryCrash.Frame?] = [nil]
        var count: [Int]
        var children: [[Int]] = [[]]
        var busy: [Int]

        init?(lines: [Substring], header: Int) {
            guard let column = TelemetryHang.countColumn(lines[header]), let total = TelemetryHang.sampleCount(lines[header]) else {
                return nil
            }
            count = [total]
            var parent: [Int] = [0]
            var columns: [Int] = [column]
            var i = header + 1
            while i < lines.count, let next = TelemetryHang.countColumn(lines[i]), next > column {
                while let last = columns.last, last >= next {
                    columns.removeLast()
                    parent.removeLast()
                }
                let node = count.count
                frame.append(TelemetryHang.frame(lines[i]))
                count.append(TelemetryHang.sampleCount(lines[i]) ?? 0)
                children.append([])
                children[parent.last ?? 0].append(node)
                parent.append(node)
                columns.append(next)
                i += 1
            }
            busy = Array(repeating: 0, count: count.count)
            fillBusy(0, waiting: false, nested: false)
        }

        /// `waiting` / `nested`:从线程那一行到这里(含)有没有 run loop 等消息那一层、有没有线索帧,跟 `isTopLevelIdle` 同一判据。
        private mutating func fillBusy(_ node: Int, waiting: Bool, nested: Bool) {
            let waiting = waiting || frame[node]?.symbol?.hasPrefix("__CFRunLoopServiceMachPort") == true
            let nested = nested || frame[node].map { TelemetryHang.nestingKind($0) != nil } == true
            var busyHere = waiting && !nested ? 0 : max(count[node] - children[node].reduce(0) { $0 + count[$1] }, 0)
            for child in children[node] {
                fillBusy(child, waiting: waiting, nested: nested)
                busyHere += busy[child]
            }
            busy[node] = busyHere
        }

        /// 从线程那一行往下,每层走 `weight` 最大的子节点(一样大取先列出的),走到 `weight` 都为 0 或没有子节点为止。
        /// 返回经过的节点(不含线程那一行),从浅到深。
        func path(_ weight: (Int) -> Int) -> [Int] {
            var nodes: [Int] = []
            var node = 0
            while let next = children[node].max(by: { weight($0) < weight($1) || (weight($0) == weight($1) && $0 > $1) }),
                  weight(next) > 0 {
                nodes.append(next)
                node = next
            }
            return nodes
        }
    }

    /// 主线程在等事件时每次都有的那几层(加上进程入口):空名额不给它们。
    static let runLoopPlumbing = ["mach_msg", "__CFRunLoop", "CFRunLoopRunSpecific", "_CFRunLoopRunSpecific", "RunCurrentEventLoopInMode",
                                  "ReceiveNextEventCommon", "_BlockUntilNextEventMatchingListInMode",
                                  "_DPSBlockUntilNextEventMatchingListInMode", "_DPSNextEvent",
                                  "-[NSApplication(NSEventRouting) _nextEventMatchingEventMask:",
                                  "-[NSApplication(NSEventRouting) nextEventMatchingMask:", "-[NSApplication run]",
                                  "NSApplicationMain", "start"]
    /// 说明主线程为什么停在一层嵌套里的帧,按类分组,每类只取最深的一帧:主队列回调里起的嵌套循环会把之后投到主队列的任务
    /// (含看门狗的探测)全挡住,所以「在主队列回调里」单独一类。
    static let nestingMarkers: [[String]] = [["_dispatch_main_queue", "SERVICING_THE_MAIN_DISPATCH_QUEUE"],
                                             ["runModal", "ModalSession", "_doModalLoop"],
                                             ["popUp", "Menu", "trackWithEvent"],
                                             ["sendEvent:"], ["AESend"], ["TSM", "IMK"]]

    static func isRunLoopPlumbing(_ frame: TelemetryCrash.Frame) -> Bool {
        guard let symbol = frame.symbol else { return false }
        return symbol == "start" || runLoopPlumbing.contains { $0 != "start" && symbol.hasPrefix($0) }
    }

    /// 属于 `nestingMarkers` 的第几类;Sparkle 的帧另算一类。
    static func nestingKind(_ frame: TelemetryCrash.Frame) -> Int? {
        if frame.image == "Sparkle" { return nestingMarkers.count }
        guard let symbol = frame.symbol else { return nil }
        return nestingMarkers.firstIndex { group in group.contains { symbol.contains($0) } }
    }

    /// 行里样本数开始的那一列(`+ ! : |` 和空格是缩进);不是调用图的行返回 nil。
    static func countColumn(_ line: Substring) -> Int? {
        var column = 0
        for ch in line {
            if ch == " " || ch == "+" || ch == "!" || ch == ":" || ch == "|" { column += 1; continue }
            return ch.isNumber ? column : nil
        }
        return nil
    }

    /// 调用图一行开头的样本数;不是调用图的行返回 nil。
    static func sampleCount(_ line: Substring) -> Int? {
        guard let column = countColumn(line) else { return nil }
        return Int(line.dropFirst(column).prefix { $0.isNumber })
    }

    /// `1542 -[NSApplication run]  (in AppKit) + 396  [0x186a8290c]`、
    /// `1542 ???  (in lyrimuse)  load address 0x10022c000 + 0x8f9648  [0x100b25648]`。
    static func frame(_ line: Substring) -> TelemetryCrash.Frame? {
        var start = line.startIndex
        while start < line.endIndex, !line[start].isNumber { start = line.index(after: start) }
        while start < line.endIndex, line[start].isNumber { start = line.index(after: start) }
        while start < line.endIndex, line[start] == " " { start = line.index(after: start) }
        let body = line[start...]
        guard let open = body.range(of: "  (in ") else { return nil }
        let symbol = String(body[..<open.lowerBound])
        let afterImage = body[open.upperBound...]
        guard let close = afterImage.firstIndex(of: ")") else { return nil }
        let image = String(afterImage[..<close])
        var offset: Int?
        if let load = afterImage.range(of: "load address "), let plus = afterImage[load.upperBound...].range(of: " + 0x") {
            let hex = afterImage[plus.upperBound...].prefix { $0.isHexDigit }
            offset = Int(hex, radix: 16)
        }
        let known = symbol != "???" && !symbol.isEmpty
        return TelemetryCrash.Frame(image: String(Telemetry.redactPaths(image).prefix(Telemetry.crashImageLimit)),
                                    symbol: known ? String(Telemetry.redactPaths(symbol).prefix(symbolLimit)) : nil,
                                    offset: known ? nil : offset)
    }
}

/// 认系统睡过没有:不含睡眠的运行时长(`systemUptime`)跟含睡眠的单调时钟两次之间走得不一样多,差出来的就是睡着的那段。
/// 看门狗每一拍喂一次。
public struct WakeDetector: Equatable, Sendable {
    /// 两拍之间差出这么多才算睡过(定时器本身的抖动、App Nap 推迟两边都一样,不会差出来)。
    public static let minimumSleep: TimeInterval = 10

    public private(set) var lastWakeUptime: TimeInterval?
    private var last: (uptime: TimeInterval, continuous: TimeInterval)?

    public init() {}

    public static func == (a: WakeDetector, b: WakeDetector) -> Bool {
        a.lastWakeUptime == b.lastWakeUptime && a.last?.uptime == b.last?.uptime && a.last?.continuous == b.last?.continuous
    }

    public mutating func observe(uptime: TimeInterval, continuous: TimeInterval) {
        if let last, (continuous - last.continuous) - (uptime - last.uptime) >= Self.minimumSleep {
            lastWakeUptime = uptime
        }
        last = (uptime, continuous)
    }

    /// 含睡眠的单调时钟(秒)。
    public static var continuousNow: TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}
