import Foundation
import LyrimuseCoreBase

/// 一份 macOS 崩溃报告(`~/Library/Logs/DiagnosticReports/*.ips`)的摘要,诊断导出的「Recent Crash Reports」段用
///。
///
/// .ips 是两段 JSON 拼在一个文件里:第一行是摘要(app_name / app_version / bug_type / timestamp / bundleID …),
/// 换行之后是完整正文(procName / procPath / bundleInfo / exception / termination / faultingThread / threads /
/// usedImages …)。这里只挑排查用得上的字段,**termination 排在帧前面**:本机 7 份真实报告里 6 份是启动期 DYLD
/// 「Library missing」、1 份是 Launch Constraint Violation,故障线程一帧都没有,能说明问题的只有 termination 的
/// indicator / reasons / details。帧只在有的时候附,最多 `maxFrames` 帧。
///
/// 未捕获的 Objective-C 异常(EXC_CRASH / SIGABRT)故障线程只有 abort / terminate / AppKit 重抛这几帧,真正抛异常的
/// 位置在正文的 `lastExceptionBacktrace` 里,单独解成 `exceptionFrames`。
///
/// 解析必须宽容:.ips 的结构随 macOS 版本变;两段任一坏了就只用另一段(parseNotes 记下哪段没解出来),两段都坏
/// 返回 nil(调用方退成一行说明)。纯逻辑、不碰文件系统——目录扫描与读文件在 App 侧 DiagnosticsExporter,这里的
/// 三种样本(DYLD 缺库 / 签名约束 / 带帧的 EXC_BAD_ACCESS)由 selftest ops-diagnostics 组钉着。
public struct CrashReportSummary: Equatable {
    public struct Frame: Equatable {
        public var imageName: String?
        public var symbol: String?
        public var imageOffset: Int?
        public var sourceFile: String?
        public var sourceLine: Int?

        public init(imageName: String? = nil, symbol: String? = nil, imageOffset: Int? = nil,
                    sourceFile: String? = nil, sourceLine: Int? = nil) {
            self.imageName = imageName
            self.symbol = symbol
            self.imageOffset = imageOffset
            self.sourceFile = sourceFile
            self.sourceLine = sourceLine
        }
    }

    /// 故障线程最多附多少帧。启动期崩溃通常零帧;真正的崩溃前十几帧足够定位到哪个模块。
    public static let maxFrames = 15

    public var fileName: String
    public var processName: String?
    public var processPath: String?
    /// 崩溃进程的进程号(正文的 `pid`),对上 App 自己留的说明(`WindowFrameLimit`)用。
    public var pid: Int?
    /// 崩溃进程的启动时刻(正文的 `procLaunch`),跟进程号一起认出是哪个进程(`CrashOpenWindows`)。
    public var processLaunched: Date?
    public var bundleIdentifier: String?
    public var version: String?
    public var buildVersion: String?
    public var bugType: String?
    public var timestamp: String?
    public var osVersion: String?
    public var exceptionType: String?
    public var exceptionSignal: String?
    public var terminationNamespace: String?
    public var terminationIndicator: String?
    public var terminationReasons: [String] = []
    public var terminationDetails: [String] = []
    public var faultingThreadIndex: Int?
    public var frames: [Frame] = []
    public var totalFrames = 0
    /// 故障线程里排在 `maxFrames` 之后的本进程帧,规则同 `exceptionLaterOwnFrames`。系统框架自己的断言
    /// (EXC_BREAKPOINT 落在 AppKit 里)前十几帧全是系统帧,自家帧都在这里。
    public var laterOwnFrames: [Frame] = []
    /// 故障线程栈底入口那一串本进程帧(`dyld start` 上面的 `main` / `App.main()`)从第几帧起,没有为 nil。
    /// 每个主线程栈都有它们,看不出是谁的代码,补自家帧时不算(`laterOwnFrames` 已经排除,遥测从 `frames` 里补时按它排除)。
    public var entryFrameStart: Int?
    /// `lastExceptionBacktrace`:抛出未捕获异常时的调用栈,去掉开头抛异常的公共入口(`__exceptionPreprocess`、
    /// `objc_exception_throw`),最多 `maxFrames` 帧。没有异常的崩溃为空。
    public var exceptionFrames: [Frame] = []
    public var totalExceptionFrames = 0
    /// 异常调用栈里排在 `maxFrames` 之后的本进程帧(镜像名等于进程名),从抛异常处往外数最近的 `maxLaterOwnFrames` 个,
    /// 不含栈底入口那一串(`exceptionEntryFrameStart`)。布局回调这类异常前面几十帧全是系统框架,自家帧都在这里;
    /// 遥测拿它补进上报的那几帧(`TelemetryCrash`)。
    public var exceptionLaterOwnFrames: [Frame] = []
    /// 异常调用栈栈底入口那一串本进程帧从第几帧起(下标按 `exceptionFrames` 算),没有为 nil。
    public var exceptionEntryFrameStart: Int?
    public static let maxLaterOwnFrames = 4
    /// 崩溃进程主程序的 Mach-O UUID,大写带连字符(同 `dwarfdump --uuid`)。取摘要行的 `slice_uuid`;没有时取正文
    /// `usedImages` 里路径等于 `procPath`、名字等于进程名的那一项,再不行取第一项没名字也没路径的(签名约束杀掉的报告
    /// 主程序那一项两样都不带)。签名约束、缺库这类启动即被杀的报告也有:内核已经把主程序映射进来。拿它比官方发版包的
    /// 清单,分得出官方构建和同 bundle id 的自编 / 分叉构建,见 14 章决策 250。
    public var mainImageUUID: String?
    /// 调试深链 `debug/crash` 故意造的崩溃(`SimulatedCrash.attach`),遥测照发、接收端统计不算。
    public var simulated = false
    /// 崩溃时开着的窗口种类(`CrashOpenWindows.attach`):一扇没开是空数组,没有对得上的记录为 nil。
    public var openWindows: [String]?
    /// 崩溃时设置窗口停在哪一页;设置窗口关着、没有记录为 nil。
    public var settingsPage: String?
    /// 哪一段没解出来("header unreadable" / "body unreadable"),写进报告让读的人知道信息不全。
    public var parseNotes: [String] = []

    public init(fileName: String) {
        self.fileName = fileName
    }

    // MARK: - 解析

    public static func parse(fileName: String, data: Data) -> CrashReportSummary? {
        guard !data.isEmpty else { return nil }
        // 第一行 = 摘要;之后 = 正文。
        var header: [String: Any]?
        var body: [String: Any]?
        if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            header = parseObject(Data(data[data.startIndex..<newline]))
            body = parseObject(Data(data[data.index(after: newline)...]))
            if header == nil && body == nil {
                // 也许整份就是一个(多行的)JSON 对象,没有摘要行——结构变了也不至于全丢。
                body = parseObject(data)
            }
        } else if let single = parseObject(data) {
            // 只有一行:看它长得像正文(有 procName / threads / termination)还是像摘要。
            if looksLikeBody(single) { body = single } else { header = single }
        }
        guard header != nil || body != nil else { return nil }

        var summary = CrashReportSummary(fileName: fileName)
        if header == nil { summary.parseNotes.append("header unreadable") }
        if body == nil { summary.parseNotes.append("body unreadable") }

        if let header {
            summary.processName = header["app_name"] as? String
            summary.version = header["app_version"] as? String
            summary.buildVersion = header["build_version"] as? String
            summary.bugType = stringish(header["bug_type"])
            summary.timestamp = header["timestamp"] as? String
            summary.osVersion = header["os_version"] as? String
            summary.bundleIdentifier = header["bundleID"] as? String
            summary.mainImageUUID = normalizedUUID(header["slice_uuid"])
        }
        if let body {
            summary.processName = (body["procName"] as? String) ?? summary.processName
            summary.processPath = body["procPath"] as? String
            summary.pid = intish(body["pid"])
            summary.processLaunched = (body["procLaunch"] as? String).flatMap(reportDate)
            if let info = body["bundleInfo"] as? [String: Any] {
                summary.bundleIdentifier = (info["CFBundleIdentifier"] as? String) ?? summary.bundleIdentifier
                summary.version = (info["CFBundleShortVersionString"] as? String) ?? summary.version
                summary.buildVersion = (info["CFBundleVersion"] as? String) ?? summary.buildVersion
            }
            if summary.bugType == nil { summary.bugType = stringish(body["bug_type"]) }
            if summary.timestamp == nil { summary.timestamp = body["captureTime"] as? String }
            if summary.osVersion == nil, let os = body["osVersion"] as? [String: Any] {
                let parts = [os["train"] as? String, (os["build"] as? String).map { "(\($0))" }].compactMap { $0 }
                if !parts.isEmpty { summary.osVersion = parts.joined(separator: " ") }
            }
            if let exception = body["exception"] as? [String: Any] {
                summary.exceptionType = exception["type"] as? String
                summary.exceptionSignal = exception["signal"] as? String
            }
            if let termination = body["termination"] as? [String: Any] {
                summary.terminationNamespace = termination["namespace"] as? String
                summary.terminationIndicator = termination["indicator"] as? String
                summary.terminationReasons = stringList(termination["reasons"])
                summary.terminationDetails = stringList(termination["details"])
            }
            let faulting = intish(body["faultingThread"])
            summary.faultingThreadIndex = faulting
            let images = (body["usedImages"] as? [[String: Any]]) ?? []
            if summary.mainImageUUID == nil {
                summary.mainImageUUID = mainImage(in: images, path: summary.processPath, name: summary.processName)
                    .flatMap { normalizedUUID($0["uuid"]) }
            }
            if let threads = body["threads"] as? [[String: Any]], let index = faulting,
               index >= 0, index < threads.count,
               let rawFrames = threads[index]["frames"] as? [[String: Any]] {
                let parsed = rawFrames.map { frame($0, images: images) }
                summary.totalFrames = parsed.count
                summary.frames = Array(parsed.prefix(maxFrames))
                summary.entryFrameStart = entryRunStart(parsed, process: summary.processName)
                summary.laterOwnFrames = laterOwnFrames(parsed, process: summary.processName, entryStart: summary.entryFrameStart)
            }
            if let rawFrames = body["lastExceptionBacktrace"] as? [[String: Any]] {
                let thrown = exceptionThrowSite(rawFrames).map { frame($0, images: images) }
                summary.totalExceptionFrames = thrown.count
                summary.exceptionFrames = Array(thrown.prefix(maxFrames))
                summary.exceptionEntryFrameStart = entryRunStart(thrown, process: summary.processName)
                summary.exceptionLaterOwnFrames = laterOwnFrames(thrown, process: summary.processName,
                                                                 entryStart: summary.exceptionEntryFrameStart)
            }
        }
        return summary
    }

    /// 栈底入口那一串本进程帧的起点:栈底是 `dyld` 的帧时,紧挨着它往上连续的本进程帧。栈底不是 `dyld`
    /// (后台线程从 `thread_start` / `start_wqthread` 起)就没有入口这一串。
    static func entryRunStart(_ frames: [Frame], process: String?) -> Int? {
        guard let process else { return nil }
        var end = frames.count
        while end > 0, frames[end - 1].imageName == "dyld" { end -= 1 }
        guard end < frames.count else { return nil }
        var start = end
        while start > 0, frames[start - 1].imageName == process { start -= 1 }
        return start < end ? start : nil
    }

    /// 第 `maxFrames` 帧之后、入口那一串之前的本进程帧,从栈顶往下最近的 `maxLaterOwnFrames` 个。
    static func laterOwnFrames(_ frames: [Frame], process: String?, entryStart: Int?) -> [Frame] {
        guard let process else { return [] }
        let end = entryStart ?? frames.count
        guard end > maxFrames else { return [] }
        return Array(frames[maxFrames..<end].lazy.filter { $0.imageName == process }.prefix(maxLaterOwnFrames))
    }

    static func mainImage(in images: [[String: Any]], path: String?, name: String?) -> [String: Any]? {
        if let path, let hit = images.first(where: { ($0["path"] as? String) == path }) { return hit }
        if let name, !name.isEmpty, let hit = images.first(where: { ($0["name"] as? String) == name }) { return hit }
        guard let first = images.first, ((first["name"] as? String) ?? "").isEmpty, first["path"] == nil else { return nil }
        return first
    }

    /// 8-4-4-4-12 位十六进制、不全是 0 的才算,统一成大写;别的返回 nil。
    public static func normalizedUUID(_ value: Any?) -> String? {
        guard let text = (value as? String)?.uppercased(), UUID(uuidString: text) != nil,
              text != "00000000-0000-0000-0000-000000000000" else { return nil }
        return text
    }

    /// 异常调用栈开头抛异常的公共入口,每份都一样,不带信息。
    static let exceptionThrowSymbols: Set<String> = ["__exceptionPreprocess", "objc_exception_throw"]

    /// 从抛异常处起的帧:开头几帧里有 `objc_exception_throw` 就从它下一帧起(装了异常预处理器时
    /// `__exceptionPreprocess` 和它之间夹着预处理器自己的帧,`SwallowedExceptionGuard`),否则跳过开头的公共入口。
    static func exceptionThrowSite(_ frames: [[String: Any]]) -> ArraySlice<[String: Any]> {
        if let i = frames.prefix(8).firstIndex(where: { ($0["symbol"] as? String) == "objc_exception_throw" }) {
            return frames[(i + 1)...]
        }
        return frames.drop { exceptionThrowSymbols.contains(($0["symbol"] as? String) ?? "") }
    }

    private static func frame(_ raw: [String: Any], images: [[String: Any]]) -> Frame {
        var frame = Frame()
        if let imageIndex = intish(raw["imageIndex"]), imageIndex >= 0, imageIndex < images.count {
            frame.imageName = images[imageIndex]["name"] as? String
        }
        frame.symbol = raw["symbol"] as? String
        frame.imageOffset = intish(raw["imageOffset"])
        frame.sourceFile = raw["sourceFile"] as? String
        frame.sourceLine = intish(raw["sourceLine"])
        return frame
    }

    /// 正文里的时刻,形如「年-月-日 时:分:秒.小数 +0800」;小数位数不定,只取到秒。
    static func reportDate(_ text: String) -> Date? {
        let parts = text.split(separator: " ")
        guard parts.count == 3, let clock = parts[1].split(separator: ".").first else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter.date(from: "\(parts[0]) \(clock) \(parts[2])")
    }

    private static func looksLikeBody(_ object: [String: Any]) -> Bool {
        object["procName"] != nil || object["threads"] != nil || object["termination"] != nil
    }

    private static func parseObject(_ data: Data) -> [String: Any]? {
        guard data.contains(where: { $0 > 0x20 }) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func stringish(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intish(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func stringList(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { stringish($0) } }
        if let single = stringish(value) { return [single] }
        return []
    }

    // MARK: - 归属与挑选

    /// 是不是本 App 家族(App 本体或它包里的引擎)的报告。
    ///
    /// 文件名前缀只能粗筛(别的 App 也可能有叫 collector 的进程),这里按正文再确认:进程名是 App 可执行名或
    /// 引擎的名字(`LyrimuseIdentity.engineProcessNames`,新旧两个);正文带 bundle id 的(App 本体)必须等于传入的 bundle id;
    /// 正文带 procPath 的,路径必须落在「<显示名>.app/Contents/」里(macOS 会把家目录里的路径改写成
    /// `/Users/USER/*/…`,包名那一段仍然在)。
    public func belongsToApp(executableName: String, bundleIdentifier: String, appDisplayName: String) -> Bool {
        guard let name = processName?.lowercased(),
              name == executableName.lowercased() || LyrimuseIdentity.engineProcessNames.contains(name) else { return false }
        if let id = self.bundleIdentifier, id != bundleIdentifier { return false }
        if let path = processPath, !path.contains("/\(appDisplayName).app/Contents/") { return false }
        return true
    }

    /// 每个进程各取最近 N 份:引擎走 KeepAlive 崩溃循环时会刷出一串报告,总共取 N 会把 App 那一份挤掉。
    /// 同一进程内按时间戳倒序(同格式字符串,字典序即时间序;没有时间戳退到文件名,它也带时间);进程按名字排,
    /// 结果稳定。
    public static func select(_ reports: [CrashReportSummary], perProcessLimit: Int) -> [CrashReportSummary] {
        var byProcess: [String: [CrashReportSummary]] = [:]
        for report in reports {
            byProcess[report.processName?.lowercased() ?? "?", default: []].append(report)
        }
        var out: [CrashReportSummary] = []
        for key in byProcess.keys.sorted() {
            let sorted = byProcess[key]!.sorted { ($0.timestamp ?? $0.fileName) > ($1.timestamp ?? $1.fileName) }
            out.append(contentsOf: sorted.prefix(max(0, perProcessLimit)))
        }
        return out
    }

    // MARK: - 渲染

    /// 报告里的文本行。第一行是文件名,后面缩进两格;帧再缩进两格。
    public func renderLines() -> [String] {
        var out: [String] = []
        out.append("- \(fileName)")
        var head: [String] = []
        if let timestamp { head.append("time: \(timestamp)") }
        var process = processName ?? "?"
        if let version {
            process += " \(version)"
            if let buildVersion, buildVersion != version { process += " (\(buildVersion))" }
        }
        head.append("process: \(process)")
        if let bugType { head.append("bug_type: \(bugType)") }
        if let osVersion { head.append("os: \(osVersion)") }
        out.append("  " + head.joined(separator: " · "))
        if let processPath { out.append("  path: \(processPath)") }
        if let bundleIdentifier { out.append("  bundle: \(bundleIdentifier)") }
        if let mainImageUUID { out.append("  uuid: \(mainImageUUID)") }
        if simulated { out.append("  simulated: \(SimulatedCrash.noteLine)") }
        if let openWindows {
            out.append("  open windows: " + (openWindows.isEmpty ? "none" : openWindows.joined(separator: ", "))
                + (settingsPage.map { " (settings page \($0))" } ?? ""))
        }
        if exceptionType != nil || exceptionSignal != nil {
            out.append("  exception: " + [exceptionType, exceptionSignal].compactMap { $0 }.joined(separator: " · "))
        }
        if terminationNamespace != nil || terminationIndicator != nil {
            out.append("  termination: " + [terminationNamespace, terminationIndicator].compactMap { $0 }.joined(separator: " · "))
        }
        for reason in terminationReasons { out.append("  reason: \(reason)") }
        for detail in terminationDetails { out.append("  detail: \(detail)") }
        func appendFrames(_ list: [Frame]) {
            for (position, frame) in list.enumerated() {
                var line = String(format: "    %2d  ", position) + (frame.imageName ?? "?")
                if let symbol = frame.symbol { line += "  \(symbol)" }
                if let offset = frame.imageOffset { line += " + \(offset)" }
                if let file = frame.sourceFile {
                    line += "  (\(file)" + (frame.sourceLine.map { ":\($0)" } ?? "") + ")"
                }
                out.append(line)
            }
        }
        if !exceptionFrames.isEmpty {
            out.append("  last exception backtrace: showing \(exceptionFrames.count) of \(totalExceptionFrames) frames")
            appendFrames(exceptionFrames)
        }
        if let index = faultingThreadIndex {
            if frames.isEmpty {
                out.append("  faulting thread \(index): no frames recorded")
            } else {
                out.append("  faulting thread \(index): showing \(frames.count) of \(totalFrames) frames")
                appendFrames(frames)
            }
        }
        if !parseNotes.isEmpty { out.append("  note: " + parseNotes.joined(separator: "; ")) }
        return out
    }
}
