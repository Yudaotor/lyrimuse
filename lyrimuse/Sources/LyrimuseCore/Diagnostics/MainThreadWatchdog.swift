import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// App 主线程卡顿探针。后台队列每 `probeInterval` 秒往主线程投一个空任务:超过 `stallThreshold` 秒才被执行到,恢复时记一行卡了多久;
/// 卡满 `hangAfter` 秒还没被执行到算一次卡顿,记一行、记遥测。播放状态的保活挂在主线程上(PlaybackStatePublisher),
/// 卡满 15 秒引擎就判 App 不可用、进待机。
///
/// 调用栈用 `/usr/bin/sample` 采,卡满 `sampleAfter` 秒(早于 `hangAfter`)就起采(`StallSample`):`sample` 起来到第一次取样
/// 还要零点几到一秒多,等算成卡顿再起采,主线程常常已经恢复。这次停顿算成卡顿时采到的栈挪到 `LogFiles.mainThreadStall`
/// (原来那份改名留作往期,`MainThreadStallArchive`)、补进概况;没卡满 `hangAfter` 就恢复的丢掉。占到当天遥测概况名额的那几次(每天前
/// `TelemetryActivity.maxHangDetailsPerDay` 次)每次都采,别的按 `sampleCooldown` 秒内最多一次(`shouldSample`,14 章决策 195);
/// 提前起采另外要离上次白采满 `sampleCooldown`(`shouldSampleEarly`),没提前起采的卡满 `hangAfter` 时照旧判一次。见 14 章决策 244。
/// 锁着屏、主线程又几乎没用 CPU 的(`isThrottledIdle`)两个时刻都不采,停顿照记、照报、照打标记。见 14 章决策 338、340。
///
/// 卡满 `hangAfter` 时给遥测记一条概况(`TelemetryHang`:启动 / 唤醒后多久、开着哪些窗口、温度状态),恢复时补上卡了多久,
/// 采样完补上主线程调用栈。开着哪些窗口在主线程还能动的时候记(每次探测任务被执行到时问 `windowIdentifiers`),
/// 卡住之后再问就问不到了。
///
/// 计时用不含睡眠的系统运行时长(`systemUptime`):睡前投出去的任务醒来才被执行到,不算卡顿。
/// 只在以 Lyrimuse.app 身份运行时启动:selftest 与 `swift run` 起的进程不采样。
///
/// App 有意占住主线程的那一段(锁屏时拆掉关着的大窗口的视图树,`beginExpectedStall` / `endExpectedStall`):这段里投出的
/// 探测任务卡多久都只记一行说明,不进遥测、不采样(`isExpected`)。
///
/// 探测任务过了一拍还没被执行到时(以及卡过 `stallThreshold` 后被执行到的那一刻),看一眼主线程是不是被系统压着
/// (`MainThreadThrottle`:锁屏、优先级落到后台档)。停顿期间任何一次看到就算:日志和遥测概况照记,带上节流标记,
/// 卡住之后才锁屏的也补上(`Tracker.Event.throttled`)。见 14 章决策 202。
///
/// 同样的几个时刻读系统内存压力,概况记停顿期间最紧的一档;每次投探测时记下进程累计的换页次数,报卡顿、恢复时
/// 取差值记进概况(`HangMemory`),报卡顿和恢复时的数都扣掉 `/usr/bin/sample` 采栈造成的换页。见 14 章决策 222、231。
///
/// 投探测时同样记下主线程累计的 CPU 时间(`MainThreadCPU`,按 `start()` 记下的主线程端口读),报卡顿时取到那一刻的差值,
/// 恢复时取到主线程执行到探测那一刻的(主线程自己读,跟着回应一起交回来)。见 14 章决策 238。
/// 设置页列布局跑的次数(`SettingsLayoutCounter`)同样记起点、取差值,恢复时的读数也由主线程跟着回应交回来。见 14 章决策 347。
///
/// 读节流时顺带攒下主线程的运行状态和优先级,看门狗自己每一拍晚了多少也记着(`HangScheduling`):
/// 没有节流标记、几乎没用 CPU 的停顿靠它分「在等」「排不上」「整个进程都没轮到」。见 14 章决策 388。
///
/// 看门狗队列上读的都只问内核(线程优先级、CPU 时间、内存压力、换页次数),锁屏状态读 `ScreenLockState` 的标志位,不同步问
/// WindowServer:WindowServer 卡住时看门狗不能跟着卡。见 14 章决策 231。
///
/// 调试深链 / 启动参数故意造的停顿(`simulateStall`):这段里投出的探测照常判卡顿、记日志、采栈、记概况,概况带 `simulated`,
/// 日志行尾带 ` (simulated)`;遥测活动不计次数,接收端统计不算。停顿区间跟 `expected` 一样按探测投出时刻认。见 14 章决策 240。
///
/// 一次停顿在遥测里记成哪一条,按 `noteHang` 给的回执(`HangLedger`)补时长、补标记、补调用栈,不按「最近一次」补。
///
/// 补调用栈时同一份采样里别的线程的栈一起补(`TelemetryHang.otherThreads`,看门狗自己的两条队列除外),只留给没恢复的卡顿:
/// 主线程等锁一直不恢复时,看得到别的线程在干什么。见 14 章决策 329。
///
/// 状态(定时器、Tracker、上次采样 / 白采时刻、在采的那份、预期停顿、模拟停顿、节流读数、内存读数、卡顿回执)只在 `queue` 上读写。
public final class MainThreadWatchdog: @unchecked Sendable {
    public static let shared = MainThreadWatchdog()

    /// 2 秒:探针从启动跑到退出,一拍就是后台、主线程各醒一次。卡满 `hangAfter` 最晚隔一拍报出(第 6 秒),
    /// 仍早于引擎判过期的 15 秒(ops-diagnostics 组守着)。见 15 章决策 63。
    public static let probeInterval: TimeInterval = 2
    public static let stallThreshold: TimeInterval = 3
    /// 卡满这么久起采调用栈。不按定时器的拍子:探测过了一拍还没被执行到时另排一次,到点就起采。
    public static let sampleAfter: TimeInterval = 3
    /// 卡满这么久才算一次卡顿(报 `unresponsive`、记遥测),跟统计口径绑着,别跟 `sampleAfter` 合成一个。
    public static let hangAfter: TimeInterval = 5
    public static let sampleCooldown: TimeInterval = 30 * 60
    public static let sampleSeconds = 2
    /// 锁屏时的停顿里主线程用掉的 CPU 不超过这么多毫秒,算没在算、不采栈(`isThrottledIdle`)。
    public static let throttledIdleCPUMilliseconds = 50

    /// 判卡顿的纯逻辑,selftest 直接覆盖。时刻都是 `systemUptime` 口径的秒数。
    public struct Tracker: Equatable, Sendable {
        public enum Event: Equatable, Sendable {
            /// 探测任务等了 `seconds` 秒(满 `sampleAfter`)还没被执行到,该起采调用栈了(一次停顿只报一次,早于 `stillStalled`)。
            case sample(seconds: TimeInterval, throttle: Set<String> = [])
            /// 报过 `sample` 的这次停顿没卡满 `hangAfter` 就恢复了(一共 `seconds` 秒),不算卡顿,采到的栈不要。
            case sampleDiscarded(seconds: TimeInterval)
            /// 探测任务等了 `seconds` 秒(满 `hangAfter`)还没被主线程执行到(一次卡顿只报一次)。`throttle` 是到这时为止看到的节流原因。
            case stillStalled(seconds: TimeInterval, throttle: Set<String> = [])
            /// 卡过 `stallThreshold` 之后被执行到,一共等了 `seconds` 秒。`throttle` 是这次停顿里看到过的节流原因。
            case recovered(seconds: TimeInterval, throttle: Set<String> = [])
            /// 报过 `stillStalled`、还没恢复的这次停顿又看到了新的节流原因;带的是并起来的全部。
            case throttled(Set<String>)
        }

        public let stallThreshold: TimeInterval
        public let sampleAfter: TimeInterval
        public let hangAfter: TimeInterval
        public private(set) var pendingSince: TimeInterval?
        public private(set) var reportedStill = false
        /// 这次停顿报过 `sample`。
        public private(set) var sampling = false
        /// 在等的这次探测期间看到过的节流原因(`MainThreadThrottle.reasons` 里的取值)。
        public private(set) var throttle: Set<String> = []
        /// 恢复时起采了、却没报过 `stillStalled`:`takeDiscardedSample` 交出一次。
        private var discarded: TimeInterval?

        public init(stallThreshold: TimeInterval = MainThreadWatchdog.stallThreshold,
                    sampleAfter: TimeInterval = MainThreadWatchdog.sampleAfter,
                    hangAfter: TimeInterval = MainThreadWatchdog.hangAfter) {
            self.stallThreshold = stallThreshold
            self.sampleAfter = sampleAfter
            self.hangAfter = hangAfter
        }

        /// 该不该投一个新的探测任务:上一个还没被执行到就不投。投的话记下投出的时刻。
        public mutating func shouldProbe(now: TimeInterval) -> Bool {
            guard pendingSince == nil else { return false }
            pendingSince = now
            reportedStill = false
            sampling = false
            discarded = nil
            throttle = []
            return true
        }

        /// 主线程在 `now` 执行到了探测任务。
        public mutating func answered(now: TimeInterval) -> Event? {
            guard let since = pendingSince else { return nil }
            pendingSince = nil
            let waited = now - since
            if sampling && !reportedStill { discarded = waited }
            return waited >= stallThreshold ? .recovered(seconds: waited, throttle: throttle) : nil
        }

        /// `answered` 之后调:这次停顿起采了、没卡满 `hangAfter` 就恢复,交出 `sampleDiscarded`(只交一次)。
        public mutating func takeDiscardedSample() -> Event? {
            defer { discarded = nil }
            return discarded.map { .sampleDiscarded(seconds: $0) }
        }

        /// 定时器那一拍、或起采的那一次另排的检查:探测任务还没被执行到,而且等满了 `sampleAfter`。
        public mutating func checkSample(now: TimeInterval) -> Event? {
            guard let since = pendingSince, !sampling else { return nil }
            let waited = now - since
            guard waited >= sampleAfter else { return nil }
            sampling = true
            return .sample(seconds: waited, throttle: throttle)
        }

        /// 还没起采时,离等满 `sampleAfter` 还有几秒(没有在等的探测、或已经起采为 nil)。
        public func untilSample(now: TimeInterval) -> TimeInterval? {
            guard let since = pendingSince, !sampling else { return nil }
            return max(0, since + sampleAfter - now)
        }

        /// 定时器每次触发时看一眼:探测任务还没被执行到,而且等满了 `hangAfter`。
        public mutating func check(now: TimeInterval) -> Event? {
            guard let since = pendingSince, !reportedStill else { return nil }
            let waited = now - since
            guard waited >= hangAfter else { return nil }
            reportedStill = true
            return .stillStalled(seconds: waited, throttle: throttle)
        }

        /// 探测任务还没被执行到时看到的节流原因,并进这一次停顿。已经报过 `stillStalled`、又多出新原因时返回 `.throttled`。
        public mutating func observe(throttle reasons: Set<String>) -> Event? {
            guard pendingSince != nil, !reasons.isSubset(of: throttle) else { return nil }
            throttle.formUnion(reasons)
            return reportedStill ? .throttled(throttle) : nil
        }
    }

    /// App 有意占住主线程的一段:`from` 起、到 `until`(还没结束是 nil)。时刻是 `systemUptime` 口径的秒数。
    public struct ExpectedStall: Equatable, Sendable {
        public var from: TimeInterval
        public var until: TimeInterval?
        public var reason: String

        public init(from: TimeInterval, until: TimeInterval? = nil, reason: String) {
            self.from = from
            self.until = until
            self.reason = reason
        }
    }

    /// 在 `probeSentAt` 投出的探测任务是不是撞上了预期停顿:投出时刻落在这一段里(开始前一拍投出、开始后才被卡住的也算)。
    public static func isExpected(probeSentAt: TimeInterval?, _ stall: ExpectedStall?,
                                  probeInterval: TimeInterval = probeInterval) -> Bool {
        guard let sent = probeSentAt, let stall else { return false }
        return sent >= stall.from - probeInterval && stall.until.map { sent <= $0 } ?? true
    }

    static let queueLabel = "me.yudaotor.lyrimuse.main-thread-watchdog"
    static let sampleQueueLabel = "me.yudaotor.lyrimuse.main-thread-sample"
    /// 采栈时读 `sample` 的 stderr 的队列;同上两条一起不算进卡顿的别的线程。
    static let sampleStderrQueueLabel = "me.yudaotor.lyrimuse.main-thread-sample-stderr"
    private let queue = DispatchQueue(label: MainThreadWatchdog.queueLabel, qos: .utility)
    private let sampleQueue = DispatchQueue(label: MainThreadWatchdog.sampleQueueLabel, qos: .utility)
    private let sampleStderrQueue = DispatchQueue(label: MainThreadWatchdog.sampleStderrQueueLabel, qos: .utility)
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "main-thread")
    private let enabled: Bool
    private let interval: TimeInterval
    /// 单测把事件交给它:不记日志、不采样。nil = 正常记日志。
    private let onEvent: (@Sendable (Tracker.Event) -> Void)?
    private var timer: DispatchSourceTimer?
    private var tracker: Tracker
    /// 最近一次算进卡顿的采样(起采时刻)。
    private var lastSampleAt: TimeInterval?
    /// 最近一次白采:提前起采、没卡满 `hangAfter` 就恢复、丢掉的那次(模拟停顿的不算)。
    private var lastDiscardedAt: TimeInterval?
    /// 这次停顿起采的那份;投新探测时还没判的当丢掉。
    private var sampleJob: StallSample?
    /// 已经为哪一次探测另排了起采检查(投出时刻)。
    private var sampleCheckFor: TimeInterval?
    private var startedAt: TimeInterval?
    private var wake = WakeDetector()
    /// 最近一次探测任务被执行到时开着的窗口(标识)。
    private var lastWindows: [String] = []
    private var expected: ExpectedStall?
    private var windowProvider: (@MainActor @Sendable () -> [String])?
    /// 主线程的 mach 端口,`start()` 时记下;读节流状态和主线程 CPU 时间用。
    private var mainThread: mach_port_t?
    private let readThrottle: @Sendable (mach_port_t?) -> MainThreadThrottle.Reading
    /// 调试造的停顿(`simulateStall`)的区间,结束后留着:停顿期间投出的那个探测之后才被执行到,还要靠它认出来。
    private var simulated: ExpectedStall?
    /// 调试造的停顿带的节流读数,非 nil 时代替真实读数。
    private var simulatedThrottle: MainThreadThrottle.Reading?
    /// 调试造的停顿恢复时不补时长,概况留成没恢复(当作卡着时被强制退出)。跟 `simulated` 一起留到下一次造停顿。
    private var simulatedStaysUnrecovered = false
    /// 最近一次节流读数,日志里带主线程优先级用。
    private var lastThrottleReading: MainThreadThrottle.Reading?
    /// 在等的这次探测期间的内存读数:投出时的换页累计、看到过的最紧的内存压力、采栈造成的换页。
    private var memory = HangMemory.Stall()
    /// `memory` 是哪一次探测的(投出时刻);采栈跑完回报换页时按它对上。
    private var memorySentAt: TimeInterval?
    /// 在等的这次探测投出时主线程累计的 CPU 时间(微秒),读不到为 nil。
    private var mainCPUAtStart: UInt64?
    private var settingsLayoutsAtStart: UInt64?
    /// 在等的这次探测期间攒下的主线程运行状态、优先级,和看门狗自己晚了多少。
    private var scheduling = HangScheduling()
    /// 下一拍本该什么时候走(`systemUptime` 口径);还没走过第一拍时按开表那一刻算。
    private var nextTickDue: TimeInterval?
    private var hangs = HangLedger(activity: .shared)
    private let answer = ProbeAnswerBox()

    private init() {
        enabled = Bundle.main.bundleIdentifier == LyrimuseIdentity.bundleIdentifier
        interval = Self.probeInterval
        onEvent = nil
        tracker = Tracker()
        readThrottle = { MainThreadThrottle.read(thread: $0) }
    }

    /// 单测用:探测间隔与阈值自己定,节流读数由 `throttle` 给,事件交给 `onEvent`(不记日志、不采样),不看运行身份。
    public init(probeInterval: TimeInterval, stallThreshold: TimeInterval, sampleAfter: TimeInterval, hangAfter: TimeInterval,
                throttle: @escaping @Sendable () -> MainThreadThrottle.Reading = { .init(screenLocked: false, priority: nil) },
                onEvent: @escaping @Sendable (Tracker.Event) -> Void) {
        enabled = true
        interval = probeInterval
        self.onEvent = onEvent
        tracker = Tracker(stallThreshold: stallThreshold, sampleAfter: sampleAfter, hangAfter: hangAfter)
        readThrottle = { _ in throttle() }
    }

    /// App 给的「此刻开着哪些窗口」(窗口标识,`TelemetryHang.windowTag` 认),在主线程上调。
    public func setWindowProvider(_ provider: @escaping @MainActor @Sendable () -> [String]) {
        queue.async { [self] in windowProvider = provider }
    }

    /// 在主线程上调。
    public func start() {
        guard enabled else { return }
        if onEvent == nil { ScreenLockState.shared.start() }
        let main = Thread.isMainThread ? pthread_mach_thread_np(pthread_self()) : nil
        queue.async { [self] in
            if let main { mainThread = main }
            guard timer == nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            startedAt = now
            nextTickDue = now + interval
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + interval, repeating: interval,
                            leeway: .milliseconds(max(Int(interval * 200), 1)))
            source.setEventHandler { [weak self] in self?.tick() }
            source.resume()
            timer = source
        }
    }

    /// 接下来主线程要有意占住一段(在主线程上、动手之前调)。跟 `endExpectedStall` 成对。
    public func beginExpectedStall(_ reason: String) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in expected = ExpectedStall(from: now, reason: reason) }
    }

    /// 那一段结束了(在主线程上调)。区间留着:卡住期间投出的那个探测任务这之后才被执行到,还要靠它认出来。
    public func endExpectedStall() {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in expected?.until = now }
    }

    /// 调试用(在主线程上调):让主线程停 `seconds` 秒,`lock` 时等一把由后台线程拿着的锁(`waitOnHeldLock`),`busy` 时空转占满
    /// CPU,否则睡着;这段里的节流读数当作 `throttle`(nil = 照实读)。这段里投出的探测报的卡顿标成模拟的;`unrecovered` 时恢复了也
    /// 不补时长,概况留成没恢复。停完、返回之前收起区间和节流读数。
    public func simulateStall(seconds: TimeInterval, busy: Bool = false, throttle: MainThreadThrottle.Reading? = nil,
                              lock: Bool = false, unrecovered: Bool = false) {
        let from = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            simulated = ExpectedStall(from: from, reason: "simulated")
            simulatedThrottle = throttle
            simulatedStaysUnrecovered = unrecovered
        }
        if lock {
            Self.waitOnHeldLock(until: from + seconds)
        } else if busy {
            Self.spin(until: from + seconds)
        } else {
            Thread.sleep(forTimeInterval: seconds)
        }
        let until = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            simulated?.until = until
            simulatedThrottle = nil
        }
    }

    /// 在 `sentAt` 投出的探测报的卡顿算不算模拟的(单测读)。
    public func isSimulatedProbe(sentAt: TimeInterval) -> Bool {
        queue.sync { isSimulated(probeSentAt: sentAt) }
    }

    private func isSimulated(probeSentAt: TimeInterval?) -> Bool {
        Self.isExpected(probeSentAt: probeSentAt, simulated, probeInterval: interval)
    }

    /// 调试用的锁:起一条后台线程(`lockHolderThreadName`)拿着锁睡到 `until` 再放开,调用方一直等这把锁。
    static func waitOnHeldLock(until: TimeInterval) {
        let lock = NSLock()
        let held = DispatchSemaphore(value: 0)
        let holder = Thread {
            lock.lock()
            held.signal()
            Thread.sleep(forTimeInterval: max(0, until - ProcessInfo.processInfo.systemUptime))
            lock.unlock()
        }
        holder.name = lockHolderThreadName
        holder.start()
        held.wait()
        lock.lock()
        lock.unlock()
    }

    static let lockHolderThreadName = "me.yudaotor.lyrimuse.debug-stall-lock-holder"

    private static func spin(until: TimeInterval) {
        var counter: UInt64 = 0
        while ProcessInfo.processInfo.systemUptime < until { counter &+= 1 }
        _ = counter
    }

    /// 停掉探测(单测收尾用)。
    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        wake.observe(uptime: now, continuous: WakeDetector.continuousNow)
        if tracker.pendingSince != nil { scheduling.noteTick(due: nextTickDue, now: now) }
        nextTickDue = now + interval
        // 主线程已经执行到、回应块还没排到这条队列的那次先算掉:不然 4.9 秒执行到的,这一拍会照报一次卡满 5 秒。
        takeAnswer()
        let sentAt = tracker.pendingSince
        if sentAt != nil { observeStall(at: now, probeSentAt: sentAt) }
        if let event = tracker.checkSample(now: now) { handle(event, at: now, probeSentAt: sentAt) }
        if let event = tracker.check(now: now) { handle(event, at: now, probeSentAt: sentAt) }
        // 起采不等下一拍:探测过了一拍还没被执行到,就在它等满 `sampleAfter` 的那一刻另查一次。只在停顿里排,平时不多醒。
        if let sentAt, sampleCheckFor != sentAt, let wait = tracker.untilSample(now: now) {
            sampleCheckFor = sentAt
            queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.sampleCheckFired(probeSentAt: sentAt) }
        }
        guard tracker.shouldProbe(now: now) else { return }
        if let job = sampleJob { settle(job, job.discard()) }
        sampleJob = nil
        memory = HangMemory.Stall(pageinsAtStart: HangMemory.readPageins())
        memorySentAt = now
        mainCPUAtStart = MainThreadCPU.readMicroseconds(thread: mainThread)
        settingsLayoutsAtStart = SettingsLayoutCounter.shared.count
        scheduling = HangScheduling()
        hangs.reset()
        let provider = windowProvider
        let answer = answer
        DispatchQueue.main.async { [weak self] in
            let answeredAt = ProcessInfo.processInfo.systemUptime
            let mainCPU = MainThreadCPU.readMicrosecondsOnCurrentThread()
            let settingsLayouts = SettingsLayoutCounter.shared.count
            let windows = provider.map { provider in MainActor.assumeIsolated { provider() } }
            answer.put(ProbeAnswerBox.Answer(sentAt: now, answeredAt: answeredAt, mainCPU: mainCPU, settingsLayouts: settingsLayouts,
                                             windows: windows))
            self?.queue.async { self?.takeAnswer() }
        }
    }

    /// 处理主线程对探测任务的回应(定时器那一拍和回应块谁先到谁处理,另一个取到空)。
    private func takeAnswer() {
        guard let answered = answer.take() else { return }
        if let windows = answered.windows { lastWindows = windows }
        let sentAt = tracker.pendingSince
        guard let sentAt, sentAt == answered.sentAt else { return }
        let answeredAt = answered.answeredAt
        if answeredAt - sentAt >= tracker.stallThreshold { observeStall(at: answeredAt, probeSentAt: sentAt, answered: true) }
        if let event = tracker.answered(now: answeredAt) {
            handle(event, at: answeredAt, probeSentAt: sentAt, mainCPUNow: answered.mainCPU,
                   settingsLayoutsNow: answered.settingsLayouts)
        }
        if let event = tracker.takeDiscardedSample() { handle(event, at: answeredAt, probeSentAt: sentAt) }
    }

    /// 为在 `probeSentAt` 投出的探测另排的起采检查到点了:还在等它、还没起采,就起采。
    private func sampleCheckFired(probeSentAt: TimeInterval) {
        takeAnswer()
        guard tracker.pendingSince == probeSentAt else { return }
        let now = ProcessInfo.processInfo.systemUptime
        observeStall(at: now, probeSentAt: probeSentAt)
        if let event = tracker.checkSample(now: now) { handle(event, at: now, probeSentAt: probeSentAt) }
    }

    /// 读一次节流状态和内存压力,并进在等的那次探测。`answered`:主线程已经执行到探测了,这时读到的运行状态不算停顿里的。
    private func observeStall(at now: TimeInterval, probeSentAt: TimeInterval?, answered: Bool = false) {
        memory.observe(pressure: HangMemory.readPressure())
        let actual = readThrottle(mainThread)
        let reading = simulatedThrottle ?? actual
        if !answered { scheduling.observe(runState: actual.runState, priority: reading.priority ?? actual.priority) }
        lastThrottleReading = reading
        if let event = tracker.observe(throttle: reading.reasons) { handle(event, at: now, probeSentAt: probeSentAt) }
    }

    private func throttleNote(_ throttle: Set<String>) -> String {
        MainThreadThrottle.logNote(throttle, priority: lastThrottleReading?.priority)
    }

    /// `mainCPUNow` / `settingsLayoutsNow`:恢复时主线程执行到探测那一刻自己读的累计 CPU 时间、设置页列布局次数。
    private func handle(_ event: Tracker.Event, at now: TimeInterval, probeSentAt: TimeInterval?, mainCPUNow: UInt64? = nil,
                        settingsLayoutsNow: UInt64? = nil) {
        if let onEvent {
            onEvent(event)
            return
        }
        // 丢掉白采的那份排在认预期停顿之前:起采之后才开始的预期停顿也得把它收掉。
        if case .sampleDiscarded(let seconds) = event {
            discardSample(probeSentAt: probeSentAt, seconds: seconds, at: now)
            return
        }
        if Self.isExpected(probeSentAt: probeSentAt, expected, probeInterval: interval) {
            if case .recovered(let seconds, _) = event {
                let reason = expected?.reason ?? ""
                logger.notice("main thread: busy for \(String(format: "%.1f", seconds), privacy: .public)s on purpose (\(reason, privacy: .public)), not reported")
            }
            return
        }
        switch event {
        case .recovered(let seconds, let throttle):
            let pageins = memory.pageinsExcludingSample(now: HangMemory.readPageins())
            let mainCPU = MainThreadCPU.millisecondsBetween(mainCPUAtStart, mainCPUNow)
            let page = SettingsPageSnapshot.shared.current
            let settingsLayouts = TelemetryHang.settingsLayouts(from: settingsLayoutsAtStart, to: settingsLayoutsNow,
                                                                settingsOpen: page != nil)
            let memoryNote = HangMemory.logNote(pressure: memory.pressure, pageins: pageins) + MainThreadCPU.logNote(milliseconds: mainCPU)
                + scheduling.logNote
                + Self.settingsPageLogNote(page, layouts: settingsLayouts) + Self.simulatedLogNote(isSimulated(probeSentAt: probeSentAt))
            logger.notice("main thread: stalled for \(String(format: "%.1f", seconds), privacy: .public)s\(self.throttleNote(throttle), privacy: .public)\(memoryNote, privacy: .public)")
            // 报过 unresponsive 的那次才补时长;没卡满 sampleAfter 的不算一次卡顿。
            if tracker.reportedStill {
                if simulatedStaysUnrecovered && isSimulated(probeSentAt: probeSentAt) {
                    logger.notice("main thread: simulated stall left as unrecovered in telemetry")
                } else {
                    hangs.recovered(seconds: seconds, memoryPressure: memory.pressure, pageins: pageins, mainCPUMilliseconds: mainCPU,
                                    settingsLayouts: settingsLayouts, scheduling: scheduling)
                }
            }
        case .sample(let seconds, let throttle):
            let slot = hangs.activity.hasHangDetailSlot(throttled: !throttle.isEmpty)
            let mainCPU = MainThreadCPU.millisecondsBetween(mainCPUAtStart, MainThreadCPU.readMicroseconds(thread: mainThread))
            guard !Self.isThrottledIdle(throttle: throttle, mainCPUMilliseconds: mainCPU),
                  Self.shouldSampleEarly(wouldTakeDetailSlot: slot, lastSampleAt: lastSampleAt,
                                         lastDiscardedAt: lastDiscardedAt, now: now) else { return }
            logger.notice("main thread: unresponsive for \(Int(seconds), privacy: .public)s, sampling its stack before it counts as a hang\(self.throttleNote(throttle), privacy: .public)\(Self.simulatedLogNote(self.isSimulated(probeSentAt: probeSentAt)), privacy: .public)")
            sampleJob = startSample(probeSentAt: probeSentAt, at: now)
        case .stillStalled(let seconds, let throttle):
            let context = hangContext(at: now, throttle: throttle, probeSentAt: probeSentAt)
            let hang = hangs.stalled(context)
            let early = sampleJob.flatMap { $0.probeSentAt == probeSentAt ? $0 : nil }
            let idle = Self.isThrottledIdle(throttle: throttle, mainCPUMilliseconds: context.mainCPUMilliseconds)
            let late = early == nil && !idle
                && Self.shouldSample(tookDetailSlot: hang?.detailed == true, lastSampleAt: lastSampleAt, now: now)
            let sampleNote = early.map { ", stack sampling started at \(Int($0.startedAt - (probeSentAt ?? $0.startedAt)))s" }
                ?? (late ? ", sampling its stack" : idle ? ", stack not sampled: throttled and idle" : "")
            let memoryNote = HangMemory.logNote(pressure: context.memoryPressure, pageins: context.pageins)
                + MainThreadCPU.logNote(milliseconds: context.mainCPUMilliseconds) + scheduling.logNote + Self.settingsPageLogNote(context.settingsPage, layouts: context.settingsLayouts)
                + Self.simulatedLogNote(context.simulated == true)
            logger.error("main thread: unresponsive for \(Int(seconds), privacy: .public)s\(sampleNote, privacy: .public)\(self.throttleNote(throttle), privacy: .public)\(memoryNote, privacy: .public)")
            if let early {
                lastSampleAt = early.startedAt
                settle(early, early.keep(hang))
            } else if late {
                lastSampleAt = now
                let job = startSample(probeSentAt: probeSentAt, at: now)
                sampleJob = job
                settle(job, job.keep(hang))
            }
        case .sampleDiscarded:
            break
        case .throttled(let throttle):
            logger.notice("main thread: still stalled\(self.throttleNote(throttle), privacy: .public)")
            hangs.throttled(throttle.sorted())
        }
    }

    /// 要不要采这一次:占到了当天的遥测概况名额就采(不采那条概况就没有栈),否则离上次采样满 `sampleCooldown` 才采。
    public static func shouldSample(tookDetailSlot: Bool, lastSampleAt: TimeInterval?, now: TimeInterval) -> Bool {
        tookDetailSlot || lastSampleAt.map { now - $0 >= sampleCooldown } ?? true
    }

    /// 卡满 `sampleAfter` 时要不要起采:跟 `shouldSample` 同一条规则(`wouldTakeDetailSlot` 是此刻问的,真记卡顿时可能变),
    /// 另外离上次白采也要满 `sampleCooldown`:3～5 秒的短停顿接连来时不每次都拉起 `sample`。这里不采的,卡满 `hangAfter` 时照
    /// `shouldSample` 再判一次。
    public static func shouldSampleEarly(wouldTakeDetailSlot: Bool, lastSampleAt: TimeInterval?, lastDiscardedAt: TimeInterval?,
                                         now: TimeInterval) -> Bool {
        shouldSample(tookDetailSlot: wouldTakeDetailSlot, lastSampleAt: lastSampleAt, now: now)
            && lastDiscardedAt.map { now - $0 >= sampleCooldown } ?? true
    }

    /// 锁着屏、到这一刻主线程又几乎没用 CPU:它没在算什么,采到的只会是空等的栈。只带 `low_priority` 的不算:解锁不解除它,
    /// 主线程堵在同步调用里(等 CoreAudio、等别的进程回话)时 CPU 同样几乎为零,那份栈正是要的。读不到 CPU 时间的不算。
    /// 见 14 章决策 338、340。
    public static func isThrottledIdle(throttle: Set<String>, mainCPUMilliseconds: Int?) -> Bool {
        throttle.contains(MainThreadThrottle.locked) && mainCPUMilliseconds.map { $0 <= throttledIdleCPUMilliseconds } ?? false
    }

    /// 日志行尾的设置页说明:页名、这段里设置页列布局跑了几次(设置窗口关着、布局也没跑时为空)。
    public static func settingsPageLogNote(_ page: String?, layouts: Int? = nil) -> String {
        let passes = layouts.map { "\($0) layout\($0 == 1 ? "" : "s")" }
        switch (page, passes) {
        case let (page?, passes?): return " (settings page \(page), \(passes))"
        case let (page?, nil): return " (settings page \(page))"
        case let (nil, passes?): return " (settings \(passes))"
        case (nil, nil): return ""
        }
    }

    /// 日志行尾的模拟停顿说明。
    public static func simulatedLogNote(_ simulated: Bool) -> String {
        simulated ? " (simulated)" : ""
    }

    /// 卡住这一刻的概况(时长先记成没恢复,恢复时再补)。
    private func hangContext(at now: TimeInterval, throttle: Set<String>, probeSentAt: TimeInterval?) -> TelemetryHang {
        var context = TelemetryHang(sinceLaunch: TelemetryHang.elapsedBucket(seconds: now - (startedAt ?? now)),
                      sinceWake: wake.lastWakeUptime.map { TelemetryHang.elapsedBucket(seconds: now - $0) },
                      windows: TelemetryHang.windowTags(identifiers: lastWindows),
                      thermal: TelemetryHang.thermalTag(ProcessInfo.processInfo.thermalState),
                      throttled: throttle.isEmpty ? nil : throttle.sorted(),
                      memoryPressure: memory.pressure, pageins: memory.pageinsAtReport(now: HangMemory.readPageins()),
                      mainCPUMilliseconds: MainThreadCPU.millisecondsBetween(mainCPUAtStart, MainThreadCPU.readMicroseconds(thread: mainThread)),
                      appVersion: TelemetryHang.currentAppVersion,
                      binaryUUID: TelemetryHang.currentBinaryUUID,
                      simulated: isSimulated(probeSentAt: probeSentAt) ? true : nil,
                      settingsPage: SettingsPageSnapshot.shared.current,
                      appMemory: TelemetryPerformance.currentFootprint().map(TelemetryPerformance.memoryBucket(bytes:)),
                      sinceUnlock: ScreenLockState.shared.lastUnlockUptime.map { TelemetryHang.elapsedBucket(seconds: now - $0) },
                      displayAsleep: ScreenLockState.shared.isDisplayAsleep ? true : nil)
        context.settingsLayouts = TelemetryHang.settingsLayouts(
            from: settingsLayoutsAtStart, to: SettingsLayoutCounter.shared.count,
            settingsOpen: context.settingsPage != nil || context.windows.contains("settings"))
        context.note(scheduling)
        return context
    }

    /// 此刻报卡顿的话概况是什么样(单测读):在看门狗队列上算,跟真报卡顿同一条路。
    public func currentHangContext() -> TelemetryHang {
        queue.sync { hangContext(at: ProcessInfo.processInfo.systemUptime, throttle: [], probeSentAt: nil) }
    }

    /// 起采一次主线程调用栈,写进临时文件(`pendingSamplePath`);这次停顿算成卡顿(`StallSample.keep`)才挪到
    /// `LogFiles.mainThreadStall`、按回执补栈,没卡满 `hangAfter` 就恢复的删掉(`discard`)。采样队列是串行的:判丢掉时还没
    /// 轮到的不跑;正在跑的不杀(`sample` 采样时会挂起本进程的线程,半路杀掉不保证放开),跑完删掉临时文件。
    /// 采栈前后各读一次换页累计,回报给这次停顿,恢复时从整段里扣掉(`HangMemory.Stall.pageinsExcludingSample`)。
    /// 不带 `-mayDie`:它让 `sample` 先读完全部符号再取样,这个进程要多等约 4 秒才开始取样,卡住的那段就采不到了;
    /// 代价是采样中途进程退出时那份没有符号(这时 App 也补不了栈)。见 14 章决策 244。
    private func startSample(probeSentAt: TimeInterval?, at now: TimeInterval) -> StallSample {
        let job = StallSample(probeSentAt: probeSentAt, startedAt: now)
        let args = [String(getpid()), String(Self.sampleSeconds), "-file", Self.pendingSamplePath]
        let logger = logger
        let sentAt = memorySentAt
        memory.sampleStarted(pageinsNow: HangMemory.readPageins())
        let stderrQueue = sampleStderrQueue
        sampleQueue.async { [weak self] in
            guard job.begin() else { return }
            let pageinsBefore = HangMemory.readPageins()
            let result = ProcessRunner.run("/usr/bin/sample", args, timeout: 30, captureStderr: true, stderrQueue: stderrQueue)
            let samplePageins = HangMemory.pageinsBetween(pageinsBefore, HangMemory.readPageins())
            self?.queue.async { self?.sampleFinished(probeSentAt: sentAt, pageins: samplePageins) }
            if result?.succeeded != true {
                logger.error("main thread: could not sample the stall, status=\(result?.status ?? -1, privacy: .public) timed_out=\(result?.timedOut ?? false, privacy: .public)")
            }
            Self.perform(job.finish(succeeded: result?.succeeded == true), logger: logger)
        }
        return job
    }

    /// 提前起采的那份没卡满 `hangAfter` 就恢复了:丢掉。
    private func discardSample(probeSentAt: TimeInterval?, seconds: TimeInterval, at now: TimeInterval) {
        guard let job = sampleJob, job.probeSentAt == probeSentAt else { return }
        sampleJob = nil
        let simulated = isSimulated(probeSentAt: probeSentAt)
        if !simulated { lastDiscardedAt = job.startedAt }
        logger.notice("main thread: recovered after \(String(format: "%.1f", seconds), privacy: .public)s, short of a hang; dropping its stack sample\(Self.simulatedLogNote(simulated), privacy: .public)")
        settle(job, job.discard())
    }

    /// 在看门狗队列上判了留下 / 丢掉:采样已经跑完的,收尾排到采样队列上做(跟下一次采样同一条串行队列,不会撞临时文件)。
    private func settle(_ job: StallSample, _ action: StallSample.Action) {
        guard action != .wait else { return }
        let logger = logger
        sampleQueue.async { Self.perform(action, logger: logger) }
    }

    /// `sample` 先写的临时文件,跟 `LogFiles.mainThreadStall` 同目录(挪过去是同卷改名)。
    static var pendingSamplePath: String { LogFiles.mainThreadStall.path + ".sampling" }

    /// 在采样队列上做收尾:留下的挪到 `LogFiles.mainThreadStall`(原来那份先改名留作往期)、按回执补栈;丢掉的删临时文件。
    private static func perform(_ action: StallSample.Action, logger: Logger) {
        let pending = pendingSamplePath
        switch action {
        case .wait:
            return
        case .drop:
            unlink(pending)
        case .commit(let hang):
            let path = LogFiles.mainThreadStall.path
            MainThreadStallArchive.archiveLatest(directory: LogFiles.mainThreadStall.deletingLastPathComponent(),
                                                 latestName: LogFiles.mainThreadStall.lastPathComponent)
            guard rename(pending, path) == 0 else {
                logger.error("main thread: could not keep the stall sample, errno=\(errno, privacy: .public)")
                unlink(pending)
                return
            }
            logger.notice("main thread: stall sample written to \(LogFiles.mainThreadStall.lastPathComponent, privacy: .public)")
            let executable = Bundle.main.executableURL?.lastPathComponent ?? "lyrimuse"
            if let hang, let text = try? String(contentsOfFile: path, encoding: .utf8) {
                let others = TelemetryHang.otherThreads(fromSample: text, executable: executable, excludingQueues: [queueLabel, sampleQueueLabel, sampleStderrQueueLabel])
                TelemetryActivity.shared.attachHangStack(TelemetryHang.mainThreadStack(fromSample: text, executable: executable),
                                                         otherThreads: others, to: hang)
            }
        }
    }

    /// 采栈跑完了:还是同一次停顿的话,记下采栈期间的换页。
    private func sampleFinished(probeSentAt: TimeInterval?, pageins: Int?) {
        guard probeSentAt != nil, probeSentAt == memorySentAt else { return }
        memory.sampleFinished(pageins: pageins)
    }
}

/// 一次停顿起采的那份调用栈:起采、算成卡顿(留下,带回执)、没卡满 `hangAfter` 就恢复(丢掉)、采完,后三件先后不定。
/// 采样队列和看门狗队列都会碰,状态在锁里(`State`)。
final class StallSample: @unchecked Sendable {
    typealias Action = MainThreadWatchdog.SampleState.Action
    let probeSentAt: TimeInterval?
    let startedAt: TimeInterval
    private let lock = NSLock()
    private var state = MainThreadWatchdog.SampleState()

    init(probeSentAt: TimeInterval?, startedAt: TimeInterval) {
        self.probeSentAt = probeSentAt
        self.startedAt = startedAt
    }

    func begin() -> Bool { lock.withLock { state.begin() } }
    func finish(succeeded: Bool) -> Action { lock.withLock { state.finish(succeeded: succeeded) } }
    func keep(_ hang: TelemetryActivity.HangTicket?) -> Action { lock.withLock { state.keep(hang) } }
    func discard() -> Action { lock.withLock { state.discard() } }
}

extension MainThreadWatchdog {
    /// `StallSample` 的纯状态,selftest 直接覆盖。每个方法返回此刻该做的收尾:采完且判过了才有,整个过程只给一次。
    public struct SampleState: Equatable, Sendable {
        public enum Verdict: Equatable, Sendable { case keep(TelemetryActivity.HangTicket?), discard }
        public enum Action: Equatable, Sendable {
            /// 还差采完或判定,先不动。
            case wait
            /// 留下:挪到正式的采样文件,有回执就补栈。
            case commit(TelemetryActivity.HangTicket?)
            /// 删掉临时文件(判了丢掉,或者没采成)。
            case drop
        }

        public private(set) var verdict: Verdict?
        public private(set) var started = false
        public private(set) var finished = false
        private var succeeded = false
        private var acted = false

        public init() {}

        /// 采样队列轮到它时调:已经判了丢掉就不跑(返回假)。
        public mutating func begin() -> Bool {
            guard verdict != .discard else {
                acted = true
                return false
            }
            started = true
            return true
        }

        public mutating func finish(succeeded: Bool) -> Action {
            finished = true
            self.succeeded = succeeded
            return act()
        }

        /// 算成卡顿了。先判的作数,判过丢掉的不再留下。
        public mutating func keep(_ hang: TelemetryActivity.HangTicket?) -> Action {
            guard verdict == nil else { return .wait }
            verdict = .keep(hang)
            return act()
        }

        /// 没卡满 `hangAfter` 就恢复了。已经判了留下的不改。
        public mutating func discard() -> Action {
            guard verdict == nil else { return .wait }
            verdict = .discard
            return act()
        }

        private mutating func act() -> Action {
            guard finished, !acted, let verdict else { return .wait }
            acted = true
            guard succeeded, case .keep(let hang) = verdict else { return .drop }
            return .commit(hang)
        }
    }
}

/// 看门狗这边一次停顿的遥测记账:报卡顿时 `noteHang` 给的回执,恢复时补时长、后来看到被压着补标记,都按它补。
/// 遥测关着时回执为 nil,这次停顿什么都不补,不会补到上一次卡顿那一条上。只在看门狗队列上用。
public struct HangLedger {
    public let activity: TelemetryActivity
    public private(set) var current: TelemetryActivity.HangTicket?

    public init(activity: TelemetryActivity) {
        self.activity = activity
    }

    /// 报卡顿;返回的回执给采栈用(栈补到这一次)。
    public mutating func stalled(_ context: TelemetryHang, now: Date = Date()) -> TelemetryActivity.HangTicket? {
        current = activity.noteHang(context, now: now)
        return current
    }

    public mutating func recovered(seconds: TimeInterval, memoryPressure: String?, pageins: Int?, mainCPUMilliseconds: Int? = nil,
                                   settingsLayouts: Int? = nil, scheduling: HangScheduling = .init()) {
        if let current {
            activity.finishHang(current, seconds: seconds, memoryPressure: memoryPressure, pageins: pageins,
                                mainCPUMilliseconds: mainCPUMilliseconds, settingsLayouts: settingsLayouts, scheduling: scheduling)
        }
        current = nil
    }

    public func throttled(_ reasons: [String]) {
        if let current { activity.markHangThrottled(reasons, for: current) }
    }

    /// 投新的探测时调:上一次停顿的回执不再补。
    public mutating func reset() {
        current = nil
    }
}

/// 主线程执行到探测任务的那一刻:主线程写,看门狗队列取(定时器那一拍和回应块谁先到谁取)。
private final class ProbeAnswerBox: @unchecked Sendable {
    struct Answer {
        let sentAt: TimeInterval
        let answeredAt: TimeInterval
        /// 主线程执行到探测时自己读的累计 CPU 时间(微秒)。
        let mainCPU: UInt64?
        /// 主线程执行到探测时读的设置页列布局累计次数。
        let settingsLayouts: UInt64?
        let windows: [String]?
    }

    private let lock = NSLock()
    private var answer: Answer?

    func put(_ answer: Answer) {
        lock.withLock { self.answer = answer }
    }

    func take() -> Answer? {
        lock.withLock {
            defer { answer = nil }
            return answer
        }
    }
}
