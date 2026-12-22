import Darwin
import Foundation
import LyrimuseCoreBase

/// 每天的性能分档:App 和歌词引擎各自当天的物理内存峰值(`phys_footprint`,跟活动监视器「内存」一栏同一个数)、
/// 平时常驻的占用(定时读数的中位数),和醒着运行每一小时用掉的 CPU 秒数(用户态 + 内核态)。只发分档,原始读数只在本机
/// (`TelemetryActivity` 的性能累计)。两个进程都用 `proc_pid_rusage` 读,同一用户的进程不要额外权限,引擎不用自己报。
/// 见 14 章决策 310、343。
public enum TelemetryPerformance {
    /// 内存峰值的分档(MB 按 1 048 576 字节算)。Worker(telemetry-worker/src/index.js 的 PERF_MEMORY)认同一份,两处一起改;
    /// 改档会让新旧数据对不上,上沿只加不改。
    public static let memoryBuckets = ["<100", "100-200", "200-400", "400-800", "800+"]
    public static let memoryEdgesMB: [UInt64] = [100, 200, 400, 800]
    /// 每醒着运行一小时的 CPU 秒数的分档。Worker 的 PERF_CPU 同一份,两处一起改。
    public static let cpuBuckets = ["<30", "30-60", "60-120", "120-240", "240-480", "480-960", "960+"]
    public static let cpuEdges: [Double] = [30, 60, 120, 240, 480, 960]
    /// 当天醒着运行不到这么久不报 CPU 分档:启动那一阵的 CPU 摊不开,开一会儿就关的一天会被判得很重。
    public static let minimumRunSeconds: TimeInterval = 600
    /// 引擎比 App 早起不超过这么久(开机登录时两个一起被拉起来)才把它启动以来的读数算进当天;更早起的只从第一次读数算起。
    public static let engineLaunchGrace: TimeInterval = 300
    /// 「平时常驻」不算进程起来这么久以内的读数:启动那一阵有个尖峰,启动后 30 秒那次定时读数常落在里面。
    public static let residentWarmup: TimeInterval = 120
    /// 当天「平时常驻」的读数不到这么多次不报(10 分钟一次,约半小时)。
    public static let minimumResidentSamples = 3
    /// 一天最多留这么多次「平时常驻」的读数(10 分钟一次,一天 144 次),多了不再记。
    public static let maximumResidentSamples = 200

    public static func memoryBucket(bytes: UInt64) -> String {
        let mb = bytes / 1_048_576
        return memoryBuckets[memoryEdgesMB.firstIndex { mb < $0 } ?? memoryEdgesMB.count]
    }

    /// 「平时常驻」的分档:读数(MB)的中位数,跟峰值同一套内存分档;不到 `minimumResidentSamples` 次为 nil。
    public static func residentBucket(samplesMB: [UInt32]) -> String? {
        guard samplesMB.count >= minimumResidentSamples else { return nil }
        let sorted = samplesMB.sorted()
        let mid = sorted.count / 2
        let median = sorted.count % 2 == 1 ? UInt64(sorted[mid]) : (UInt64(sorted[mid - 1]) + UInt64(sorted[mid])) / 2
        return memoryBucket(bytes: median * 1_048_576)
    }

    /// `runSeconds` 不到 `minimumRunSeconds` 时为 nil。
    public static func cpuBucket(cpuSeconds: Double, runSeconds: Double) -> String? {
        guard runSeconds >= minimumRunSeconds, cpuSeconds >= 0 else { return nil }
        let perHour = cpuSeconds / runSeconds * 3600
        return cpuBuckets[cpuEdges.firstIndex { perHour < $0 } ?? cpuEdges.count]
    }

    /// 一个进程此刻的读数。时间都是 `mach_absolute_time` 的刻度(睡眠时不走),换算见 `seconds(ticks:)`。
    public struct Reading: Equatable, Sendable {
        public var pid: Int32
        public var startTicks: UInt64
        public var nowTicks: UInt64
        /// 到现在为止的 CPU 时间(用户态 + 内核态)。
        public var cpuTicks: UInt64
        public var footprint: UInt64
        /// 进程启动以来的内存峰值。
        public var lifetimeMaxFootprint: UInt64

        public init(pid: Int32, startTicks: UInt64, nowTicks: UInt64, cpuTicks: UInt64, footprint: UInt64, lifetimeMaxFootprint: UInt64) {
            self.pid = pid
            self.startTicks = startTicks
            self.nowTicks = nowTicks
            self.cpuTicks = cpuTicks
            self.footprint = footprint
            self.lifetimeMaxFootprint = lifetimeMaxFootprint
        }
    }

    /// 读一个进程(不在了、读不到为 nil)。一次系统调用,几微秒。
    public static func read(pid: Int32) -> Reading? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        return Reading(pid: pid, startTicks: info.ri_proc_start_abstime, nowTicks: mach_absolute_time(),
                       cpuTicks: info.ri_user_time &+ info.ri_system_time, footprint: info.ri_phys_footprint,
                       lifetimeMaxFootprint: info.ri_lifetime_max_phys_footprint)
    }

    /// 本进程此刻的内存占用(卡顿概况的 `app_memory` 用),读不到为 nil。
    public static func currentFootprint() -> UInt64? {
        read(pid: getpid())?.footprint
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }()

    /// `mach_absolute_time` 刻度 → 秒。Apple 芯片上一刻不是一纳秒,别直接除 1e9。
    public static func seconds(ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    public static func ticks(seconds: TimeInterval) -> UInt64 {
        UInt64(max(seconds, 0) * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer))
    }
}

/// 一个进程某一天累计的读数(只在本机)。
public struct TelemetryProcessTally: Codable, Equatable, Sendable {
    public var peakBytes: UInt64 = 0
    public var cpuSeconds: Double = 0
    public var runSeconds: Double = 0
    /// 每次读数那一刻的占用(MB),进程起来不到 `residentWarmup` 的不记。
    public var residentMB: [UInt32] = []

    public init(peakBytes: UInt64 = 0, cpuSeconds: Double = 0, runSeconds: Double = 0, residentMB: [UInt32] = []) {
        self.peakBytes = peakBytes
        self.cpuSeconds = cpuSeconds
        self.runSeconds = runSeconds
        self.residentMB = residentMB
    }

    /// 旧版本存下的累计没有 `resident`,照样读得出。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        peakBytes = try c.decodeIfPresent(UInt64.self, forKey: .peakBytes) ?? 0
        cpuSeconds = try c.decodeIfPresent(Double.self, forKey: .cpuSeconds) ?? 0
        runSeconds = try c.decodeIfPresent(Double.self, forKey: .runSeconds) ?? 0
        residentMB = try c.decodeIfPresent([UInt32].self, forKey: .residentMB) ?? []
    }

    var memoryBucket: String? { peakBytes > 0 ? TelemetryPerformance.memoryBucket(bytes: peakBytes) : nil }
    var residentBucket: String? { TelemetryPerformance.residentBucket(samplesMB: residentMB) }
    var cpuBucket: String? { TelemetryPerformance.cpuBucket(cpuSeconds: cpuSeconds, runSeconds: runSeconds) }

    enum CodingKeys: String, CodingKey {
        case peakBytes = "peak", cpuSeconds = "cpu", runSeconds = "run", residentMB = "resident"
    }
}

/// 某一天 App 与引擎的累计读数、两扇窗的可见时长(只在本机,存在 `TelemetryActivity.performanceKey`)。
public struct TelemetryPerformanceTally: Codable, Equatable, Sendable {
    public var day: String
    public var app = TelemetryProcessTally()
    public var engine = TelemetryProcessTally()
    /// `TelemetryWindowTime.Kind` → 当天可见的秒数,没露过面的不在里面。nil 是当天早些时候由不记这一项的旧版存下的:
    /// 那几小时开没开过不知道,这一天就不报。
    public var windowSeconds: [String: Double]?

    public init(day: String, app: TelemetryProcessTally = .init(), engine: TelemetryProcessTally = .init(),
                windowSeconds: [String: Double]? = nil) {
        self.day = day
        self.app = app
        self.engine = engine
        self.windowSeconds = windowSeconds
    }

    enum CodingKeys: String, CodingKey {
        case day, app, engine, windowSeconds = "windows"
    }

    mutating func add(_ seconds: [TelemetryWindowTime.Kind: Double]) {
        for (kind, value) in seconds { windowSeconds?[kind.rawValue, default: 0] += value }
    }

    private func windowBucket(_ kind: TelemetryWindowTime.Kind) -> String? {
        windowSeconds.map { TelemetryWindowTime.bucket(seconds: $0[kind.rawValue] ?? 0) }
    }

    /// 随心跳发出的那份:只有分档,哪一项还没有就不带。
    public var report: TelemetryPerformanceDay? {
        let day = TelemetryPerformanceDay(appMemory: app.memoryBucket, appCPU: app.cpuBucket,
                                          engineMemory: engine.memoryBucket, engineCPU: engine.cpuBucket,
                                          appMemoryMedian: app.residentBucket, engineMemoryMedian: engine.residentBucket,
                                          lyricsWindowTime: windowBucket(.lyrics), settingsWindowTime: windowBucket(.settings))
        return day == TelemetryPerformanceDay() ? nil : day
    }
}

/// 活动里的性能分档(`TelemetryActivityDay.performance`)。
public struct TelemetryPerformanceDay: Codable, Equatable, Sendable {
    public var appMemory: String?
    public var appCPU: String?
    public var engineMemory: String?
    public var engineCPU: String?
    /// 平时常驻(当天定时读数的中位数)的内存分档。
    public var appMemoryMedian: String?
    public var engineMemoryMedian: String?
    /// 歌词窗口、设置窗口当天对用户可见多久的分档(`TelemetryWindowTime.buckets`),没露过面是 `none`。
    public var lyricsWindowTime: String?
    public var settingsWindowTime: String?

    public init(appMemory: String? = nil, appCPU: String? = nil, engineMemory: String? = nil, engineCPU: String? = nil,
                appMemoryMedian: String? = nil, engineMemoryMedian: String? = nil,
                lyricsWindowTime: String? = nil, settingsWindowTime: String? = nil) {
        self.appMemory = appMemory
        self.appCPU = appCPU
        self.engineMemory = engineMemory
        self.engineCPU = engineCPU
        self.appMemoryMedian = appMemoryMedian
        self.engineMemoryMedian = engineMemoryMedian
        self.lyricsWindowTime = lyricsWindowTime
        self.settingsWindowTime = settingsWindowTime
    }

    enum CodingKeys: String, CodingKey {
        case appMemory = "app_memory", appCPU = "app_cpu", engineMemory = "engine_memory", engineCPU = "engine_cpu"
        case appMemoryMedian = "app_memory_median", engineMemoryMedian = "engine_memory_median"
        case lyricsWindowTime = "lyrics_window_time", settingsWindowTime = "settings_window_time"
    }
}

/// 把一次次读数折成每天的累计:两次读数之间的 CPU 时间、醒着的时长加给读数那一天;内存峰值取读数那一刻的占用,
/// 进程启动以来的峰值比上次读到的高了(峰值出在这两次之间)就取那个峰值;进程起来满 `residentWarmup` 的读数另记下那一刻的
/// 占用,算「平时常驻」。只在内存里,App 重启后从头认进程。
public struct TelemetryPerformanceSampler: Equatable, Sendable {
    struct Seen: Equatable, Sendable {
        var pid: Int32
        var startTicks: UInt64
        var cpuTicks: UInt64
        var nowTicks: UInt64
        var lifetimeMax: UInt64
    }

    var app: Seen?
    var engine: Seen?

    public init() {}

    /// 折进 `tally`。App 进程第一次读到时从它启动算起;引擎第一次读到时,比 App 早起不超过 `engineLaunchGrace` 的从它启动算起,
    /// 更早起的只记这一刻的内存、CPU 和时长从下一次读数算起。pid 或启动时刻变了算新进程。
    public mutating func fold(app reading: TelemetryPerformance.Reading?, engine engineReading: TelemetryPerformance.Reading?,
                              into tally: inout TelemetryPerformanceTally) {
        let appStart = reading?.startTicks ?? app?.startTicks
        Self.fold(reading, seen: &app, into: &tally.app) { _ in true }
        Self.fold(engineReading, seen: &engine, into: &tally.engine) { start in
            guard let appStart else { return false }
            return start &+ TelemetryPerformance.ticks(seconds: TelemetryPerformance.engineLaunchGrace) >= appStart
        }
    }

    private static func fold(_ reading: TelemetryPerformance.Reading?, seen: inout Seen?, into tally: inout TelemetryProcessTally,
                             fromStart: (UInt64) -> Bool) {
        guard let reading else {
            seen = nil
            return
        }
        var cpu: UInt64 = 0, run: UInt64 = 0, peak = reading.footprint
        if let last = seen, last.pid == reading.pid, last.startTicks == reading.startTicks {
            cpu = reading.cpuTicks >= last.cpuTicks ? reading.cpuTicks - last.cpuTicks : 0
            run = reading.nowTicks >= last.nowTicks ? reading.nowTicks - last.nowTicks : 0
            if reading.lifetimeMaxFootprint > last.lifetimeMax { peak = max(peak, reading.lifetimeMaxFootprint) }
        } else if fromStart(reading.startTicks) {
            cpu = reading.cpuTicks
            run = reading.nowTicks >= reading.startTicks ? reading.nowTicks - reading.startTicks : 0
            peak = max(peak, reading.lifetimeMaxFootprint)
        }
        tally.cpuSeconds += TelemetryPerformance.seconds(ticks: cpu)
        tally.runSeconds += TelemetryPerformance.seconds(ticks: run)
        tally.peakBytes = max(tally.peakBytes, peak)
        let warmup = TelemetryPerformance.ticks(seconds: TelemetryPerformance.residentWarmup)
        if reading.nowTicks >= reading.startTicks, reading.nowTicks - reading.startTicks >= warmup,
           tally.residentMB.count < TelemetryPerformance.maximumResidentSamples {
            tally.residentMB.append(UInt32(min(reading.footprint / 1_048_576, UInt64(UInt32.max))))
        }
        seen = Seen(pid: reading.pid, startTicks: reading.startTicks, cpuTicks: reading.cpuTicks, nowTicks: reading.nowTicks,
                    lifetimeMax: reading.lifetimeMaxFootprint)
    }
}
