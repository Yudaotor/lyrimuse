import Foundation

/// 实时活动什么时候发起、更新、结束。只做判断,不碰 ActivityKit、不起计时器:App 侧每次状态变了就 `step` 一次,
/// 照返回的动作执行,再在 `wakeAt` 那一刻来问一次。
public struct LiveActivityPlanner {
    /// 停止播放(含没有曲目)这么久后结束。
    public static let pauseGrace: TimeInterval = 30
    /// 屏幕看不见这么久后结束。
    public static let hiddenGrace: TimeInterval = 10 * 60
    public static let minUpdateInterval: TimeInterval = 0.5
    /// 系统到 8 小时会自己结束一条。满 7 小时后遇到切歌就换新的,7 小时 50 分还没切歌就直接换。
    public static let renewOnTrackChangeAfter: TimeInterval = 7 * 3600
    public static let renewAfter: TimeInterval = 7 * 3600 + 50 * 60
    public static let maxFailures = 3

    public struct Input {
        /// 开关开着,这台机器和这个版本也给用。
        public var wanted: Bool
        /// 系统设置里允许 Lyrimuse 发实时活动。
        public var allowed: Bool
        public var isPlaying: Bool
        /// 锁屏、熄屏、睡眠、切到别的用户。
        public var isHidden: Bool
        /// 每块屏都在全屏 App 里,胶囊没地方显示。
        public var isCovered: Bool
        public var trackKey: String
        /// 此刻该显示的内容,没有曲目时为 nil。
        public var frame: LiveActivityFrame?
        /// 内容下一次会变的时刻。
        public var nextChangeAt: Date?

        public init(wanted: Bool = true, allowed: Bool = true, isPlaying: Bool = true, isHidden: Bool = false,
                    isCovered: Bool = false, trackKey: String = "", frame: LiveActivityFrame? = nil,
                    nextChangeAt: Date? = nil) {
            self.wanted = wanted
            self.allowed = allowed
            self.isPlaying = isPlaying
            self.isHidden = isHidden
            self.isCovered = isCovered
            self.trackKey = trackKey
            self.frame = frame
            self.nextChangeAt = nextChangeAt
        }
    }

    public enum Action: Equatable {
        case none
        case start(LiveActivityFrame)
        case update(LiveActivityFrame)
        case end
        /// 结束旧的、马上发一条新的。
        case replace(LiveActivityFrame)
    }

    /// 停着不发的原因,设置页据此给提示。
    public enum Halt: String, Equatable {
        /// 用户手动关掉了那一条。重开开关、点「重新显示」或重启 App 才恢复。
        case dismissed
        /// 连续几次都发不出来,重开开关或重启才再试。
        case failing
    }

    public private(set) var isActive = false
    public private(set) var halt: Halt?
    public private(set) var startedAt: Date?
    public private(set) var lastFrame: LiveActivityFrame?
    /// 最近一次更新是因为什么变了。
    public private(set) var lastChange = ""
    private var lastSentAt: Date?
    private var idleSince: Date?
    private var hiddenSince: Date?
    private var activeTrack: String?
    private var failures = 0
    private var failedTrack: String?

    public init() {}

    /// 这一拍用不用备内容(取词、断句、编封面)。没有在显示、也不会去发的时候不用:系统里不让发、用户关掉或连着失败停着、
    /// 这一首已经发过一次没发成、没在放、看不见。在显示着就一直要,停住、锁屏也得靠内容判。
    public func needsContent(_ input: Input) -> Bool {
        guard input.wanted, input.allowed else { return false }
        return isActive || (canStart(input) && !input.isHidden && !input.isCovered)
    }

    /// 要不要盯前台 App 进没进无边框全屏(`FullScreenSpaceMonitor` 每 2 秒补查一次)。看得见时才要:在显示着,或者只因为
    /// 每块屏都被盖着才没发(退出全屏得靠它知道)。
    public func watchesFullScreen(_ input: Input) -> Bool {
        guard input.wanted, input.allowed, !input.isHidden else { return false }
        return isActive || (canStart(input) && input.isCovered)
    }

    private func canStart(_ input: Input) -> Bool {
        input.isPlaying && halt == nil && failedTrack != input.trackKey
    }

    public mutating func step(_ input: Input, now: Date) -> (action: Action, wakeAt: Date?) {
        guard input.wanted, input.allowed else {
            if !input.wanted { resume() }
            return (endIfActive(), nil)
        }
        let playing = input.isPlaying && input.frame != nil
        idleSince = playing ? nil : (idleSince ?? now)
        hiddenSince = input.isHidden ? (hiddenSince ?? now) : nil
        if let idleSince, now >= idleSince.addingTimeInterval(Self.pauseGrace) { return (endIfActive(), nil) }
        if let hiddenSince, now >= hiddenSince.addingTimeInterval(Self.hiddenGrace) { return (endIfActive(), nil) }

        guard isActive else {
            guard playing, canStart(input), !input.isHidden, !input.isCovered,
                  let frame = input.frame else { return (.none, nil) }
            return (.start(frame), input.nextChangeAt)
        }
        let deadlines = [idleSince?.addingTimeInterval(Self.pauseGrace), hiddenSince?.addingTimeInterval(Self.hiddenGrace)]
            .compactMap { $0 }
        if input.isHidden || input.isCovered { return (.none, deadlines.min()) }

        let age = startedAt.map { now.timeIntervalSince($0) } ?? 0
        let changedTrack = activeTrack != nil && activeTrack != input.trackKey
        if playing, let frame = input.frame,
           age >= Self.renewAfter || (age >= Self.renewOnTrackChangeAfter && changedTrack) {
            return (.replace(frame), input.nextChangeAt)
        }
        var wakes = deadlines
        if playing {
            if let next = input.nextChangeAt { wakes.append(next) }
            if let startedAt { wakes.append(startedAt.addingTimeInterval(Self.renewAfter)) }
        }
        guard let frame = input.frame ?? lastFrame?.frozen(at: idleSince ?? now) else { return (.none, wakes.min()) }
        let change = lastFrame.map { $0.change(to: frame) ?? (now >= $0.staleAt && playing ? "stale" : nil) } ?? "adopted"
        guard let change else {
            activeTrack = input.trackKey
            return (.none, wakes.min())
        }
        if let lastSentAt, now < lastSentAt.addingTimeInterval(Self.minUpdateInterval) {
            return (.none, (wakes + [lastSentAt.addingTimeInterval(Self.minUpdateInterval)]).min())
        }
        lastChange = change
        lastFrame = frame
        lastSentAt = now
        activeTrack = input.trackKey
        return (.update(frame), wakes.min())
    }

    /// 发起(或换新)成功。
    public mutating func noteStarted(_ frame: LiveActivityFrame, trackKey: String, now: Date) {
        isActive = true
        startedAt = now
        lastFrame = frame
        lastSentAt = now
        activeTrack = trackKey
        failures = 0
        failedTrack = nil
    }

    /// 发起失败。同一首不重试,连着 `maxFailures` 次就停。
    public mutating func noteStartFailed(trackKey: String) {
        clearActive()
        failures += 1
        failedTrack = trackKey
        if failures >= Self.maxFailures { halt = .failing }
    }

    /// 接管了上次运行留下的一条。
    public mutating func noteAdopted(startedAt: Date) {
        isActive = true
        self.startedAt = startedAt
        lastFrame = nil
        lastSentAt = nil
    }

    /// 不是自己结束的:快到系统时限的算到点,其余算用户手动关的。
    public mutating func noteEndedOutside(now: Date) {
        guard isActive else { return }
        let age = startedAt.map { now.timeIntervalSince($0) } ?? 0
        clearActive()
        if age < Self.renewAfter { halt = .dismissed }
    }

    /// 「重新显示」、重开开关:忘掉手动关闭和失败记录。
    public mutating func resume() {
        halt = nil
        failures = 0
        failedTrack = nil
    }

    private mutating func endIfActive() -> Action {
        guard isActive else { return .none }
        clearActive()
        return .end
    }

    private mutating func clearActive() {
        isActive = false
        startedAt = nil
        lastFrame = nil
        lastSentAt = nil
        activeTrack = nil
    }
}
