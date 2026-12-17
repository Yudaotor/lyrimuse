import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 换歌之后主线程多久落定,每次换歌记一行日志:没卡满 3 秒、卡顿探针不报的换歌也有数。
///
/// 换歌那一刻(主线程上)记下时刻和主线程累计 CPU,之后在自己的队列上隔 `probeGap` 往主线程投一个空任务;连着 `quietProbes` 个都在
/// `quickReply` 内被执行到、这几拍之间主线程 CPU 占比不过 `quietCPUShare`,算落定,落定时刻取这一串的第一拍。日志:
/// `track change: main thread settled after 1.2s (main thread CPU 430 ms, 702 page-ins, longest wait 830 ms, memory pressure warning)`;
/// 换歌那一刻屏幕锁着 / 熄着时括号末尾另有 `screen locked`、`display asleep`(`ScreenLockState.logText`);
/// `maxWait` 秒还没落定记 `not settled within 20s`,落定前又换了歌记 `superseded after Xs`。换页次数是进程累计的差值(`HangMemory`)。
///
/// 主线程上只有换歌那一刻读一次自己的 CPU 时间和测量期间那几个空任务;别的读数(换页、主线程 CPU、内存压力)都在自己的队列上读,
/// 只问内核。落定或超时就停,平时不投任务。只在以 Lyrimuse.app 身份运行时开。见 15 章决策 132。
public final class TrackChangeSettle: @unchecked Sendable {
    public static let shared = TrackChangeSettle()

    public static let probeGap: TimeInterval = 0.1
    public static let quickReply: TimeInterval = 0.05
    public static let quietProbes = 3
    public static let quietCPUShare = 0.25
    public static let maxWait: TimeInterval = 20

    /// 某一刻的读数:`systemUptime` 口径的秒数、主线程累计 CPU(微秒)、进程累计换页次数。
    public struct Reading: Equatable, Sendable {
        public var at: TimeInterval
        public var mainCPU: UInt64?
        public var pageins: UInt64?

        public init(at: TimeInterval, mainCPU: UInt64?, pageins: UInt64?) {
            self.at = at
            self.mainCPU = mainCPU
            self.pageins = pageins
        }
    }

    public struct Report: Equatable, Sendable {
        public enum Outcome: Equatable, Sendable { case settled, timedOut, superseded }
        public var outcome: Outcome
        public var seconds: TimeInterval
        public var mainCPUMilliseconds: Int?
        public var pageins: Int?
        /// 测量期间主线程最久多久才执行到探测任务(毫秒)。
        public var longestWaitMilliseconds: Int

        public init(outcome: Outcome, seconds: TimeInterval, mainCPUMilliseconds: Int?, pageins: Int?, longestWaitMilliseconds: Int) {
            self.outcome = outcome
            self.seconds = seconds
            self.mainCPUMilliseconds = mainCPUMilliseconds
            self.pageins = pageins
            self.longestWaitMilliseconds = longestWaitMilliseconds
        }

        /// 日志正文(不含前缀 `track change: `)。
        public func logText(pressure: String?, screen: String? = nil) -> String {
            let head: String
            switch outcome {
            case .settled: head = "main thread settled after " + String(format: "%.2f", seconds) + "s"
            case .timedOut: head = "main thread not settled within " + String(format: "%.0f", seconds) + "s"
            case .superseded: head = "superseded by the next track change after " + String(format: "%.2f", seconds) + "s"
            }
            var parts: [String] = []
            if let mainCPUMilliseconds { parts.append("main thread CPU \(mainCPUMilliseconds) ms") }
            if let pageins { parts.append("\(pageins) page-ins") }
            parts.append("longest wait \(longestWaitMilliseconds) ms")
            if let pressure { parts.append("memory pressure " + pressure) }
            if let screen { parts.append(screen) }
            return head + " (" + parts.joined(separator: ", ") + ")"
        }
    }

    /// 一次换歌的测量,纯逻辑,selftest 直接覆盖。
    public struct Tracker: Equatable, Sendable {
        public let start: Reading
        public let quickReply: TimeInterval
        public let quietProbes: Int
        public let quietCPUShare: Double
        public let maxWait: TimeInterval
        /// 眼下这一串连着很快被执行到的探测,投出时的读数。
        public private(set) var quietRun: [Reading] = []
        public private(set) var longestWait: TimeInterval = 0

        public init(start: Reading, quickReply: TimeInterval = TrackChangeSettle.quickReply,
                    quietProbes: Int = TrackChangeSettle.quietProbes, quietCPUShare: Double = TrackChangeSettle.quietCPUShare,
                    maxWait: TimeInterval = TrackChangeSettle.maxWait) {
            self.start = start
            self.quickReply = quickReply
            self.quietProbes = quietProbes
            self.quietCPUShare = quietCPUShare
            self.maxWait = maxWait
        }

        /// 投出时读数为 `sent` 的探测在 `answeredAt` 被执行到。落定或超时返回报告,否则 nil(接着投下一个)。
        public mutating func answered(sent: Reading, answeredAt: TimeInterval) -> Report? {
            let wait = max(0, answeredAt - sent.at)
            longestWait = max(longestWait, wait)
            if wait <= quickReply {
                quietRun.append(sent)
                if quietRun.count >= quietProbes {
                    let first = quietRun[0], last = quietRun[quietRun.count - 1]
                    let span = last.at - first.at
                    let cpu = MainThreadCPU.millisecondsBetween(first.mainCPU, last.mainCPU)
                    if cpu.map({ Double($0) / 1000 <= quietCPUShare * span }) ?? true {
                        return report(.settled, at: first)
                    }
                    quietRun.removeFirst()
                }
            } else {
                quietRun = []
            }
            if answeredAt - start.at >= maxWait {
                return report(.timedOut, at: Reading(at: answeredAt, mainCPU: sent.mainCPU, pageins: sent.pageins))
            }
            return nil
        }

        /// 还没落定就又换了歌:到 `now` 为止的读数。
        public func superseded(now: Reading) -> Report {
            report(.superseded, at: now)
        }

        private func report(_ outcome: Report.Outcome, at end: Reading) -> Report {
            Report(outcome: outcome, seconds: max(0, end.at - start.at),
                   mainCPUMilliseconds: MainThreadCPU.millisecondsBetween(start.mainCPU, end.mainCPU),
                   pageins: HangMemory.pageinsBetween(start.pageins, end.pageins),
                   longestWaitMilliseconds: Int((longestWait * 1000).rounded()))
        }
    }

    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.track-change-settle", qos: .utility)
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "main-thread")
    private let enabled: Bool
    /// 以下只在 `queue` 上读写。
    private var mainThread: mach_port_t?
    private var tracker: Tracker?
    /// 换歌那一刻屏幕锁着 / 熄着的说明。
    private var screenNote: String?
    private var generation = 0

    private init() {
        enabled = Bundle.main.bundleIdentifier == LyrimuseIdentity.bundleIdentifier
    }

    /// 换歌了。在主线程上调(换歌日志那一处)。
    public func trackChanged() {
        guard enabled, Thread.isMainThread else { return }
        let port = pthread_mach_thread_np(pthread_self())
        let at = ProcessInfo.processInfo.systemUptime
        let cpu = MainThreadCPU.readMicrosecondsOnCurrentThread()
        let screen = ScreenLockState.shared.logText
        queue.async { [self] in
            mainThread = port
            if let tracker { log(tracker.superseded(now: reading())) }
            generation &+= 1
            screenNote = screen
            tracker = Tracker(start: Reading(at: at, mainCPU: cpu, pageins: HangMemory.readPageins()))
            probe(generation)
        }
    }

    private func reading() -> Reading {
        Reading(at: ProcessInfo.processInfo.systemUptime, mainCPU: MainThreadCPU.readMicroseconds(thread: mainThread),
                pageins: HangMemory.readPageins())
    }

    private func probe(_ gen: Int) {
        guard gen == generation, tracker != nil else { return }
        let sent = reading()
        DispatchQueue.main.async { [weak self] in
            let answeredAt = ProcessInfo.processInfo.systemUptime
            self?.queue.async { self?.answered(gen, sent: sent, answeredAt: answeredAt) }
        }
    }

    private func answered(_ gen: Int, sent: Reading, answeredAt: TimeInterval) {
        guard gen == generation, var current = tracker else { return }
        if let report = current.answered(sent: sent, answeredAt: answeredAt) {
            tracker = nil
            log(report)
            return
        }
        tracker = current
        queue.asyncAfter(deadline: .now() + Self.probeGap) { [weak self] in self?.probe(gen) }
    }

    private func log(_ report: Report) {
        logger.notice("track change: \(report.logText(pressure: HangMemory.readPressure(), screen: self.screenNote), privacy: .public)")
    }
}
