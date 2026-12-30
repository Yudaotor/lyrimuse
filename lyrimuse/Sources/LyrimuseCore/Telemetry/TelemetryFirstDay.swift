import Foundation
import LyrimuseCoreBase

/// 新装机器装机当天的一份小结(`/v1/first-day`,每个安装 ID 只发一次):引导走到哪一步、走没走完,当天有没有检测到播放器、
/// 放过歌、显示过歌词、开过歌词窗口,放了几首、几首没找到歌词(分档),引导要的几项权限是给了、拒了、问过没结论还是没去开。
/// 只有步骤名、是否和分档,不带歌名、路径。
/// 只活一天的新装机器第二天不再来,活动随下一条心跳才报,这份小结是它们唯一报得上来的东西。见 14 章决策 310、358。
public struct TelemetryFirstDaySummary: Codable, Equatable, Sendable {
    public var v = Telemetry.schemaVersion
    public var installID: String
    /// 装机那天(本地自然日)。
    public var day: String
    public var appVersion: String
    /// 怎么发出来的:`TelemetryFirstDay.triggers` 之一。
    public var trigger: String
    /// 引导走到的最远一步(`TelemetryFirstDay.stepNames`);引导没开过为 nil,编码时不带这个键。
    public var onboardingStep: String?
    /// 引导走完、记成完成了(`OnboardingFlow.marksCompleted`)。
    public var onboardingCompleted: Bool
    public var playerDetected: Bool
    public var played: Bool
    public var lyricsShown: Bool
    public var lyricsWindow: Bool
    /// 引导「启用歌词引擎与权限」那一页要的权限(`TelemetryPermissionKind` 的 rawValue)→ `TelemetryFirstDay.permissionStates` 之一;
    /// 没走到那一页、或那一页没要这一项的不带。
    public var permissions: [String: String]
    /// 到冻结那一刻为止歌词落定的首数、其中没找到歌词的首数(`TelemetryFirstDay.songBuckets` 之一);没记过首数的旧记账为 nil,不带这个键。
    public var songsPlayed: String?
    public var songsNotFound: String?

    public init(installID: String, day: String, appVersion: String, trigger: String, onboardingStep: String?,
                onboardingCompleted: Bool, playerDetected: Bool, played: Bool, lyricsShown: Bool, lyricsWindow: Bool,
                permissions: [String: String], songsPlayed: String? = nil, songsNotFound: String? = nil) {
        self.installID = installID
        self.day = day
        self.appVersion = appVersion
        self.trigger = trigger
        self.onboardingStep = onboardingStep
        self.onboardingCompleted = onboardingCompleted
        self.playerDetected = playerDetected
        self.played = played
        self.lyricsShown = lyricsShown
        self.lyricsWindow = lyricsWindow
        self.permissions = permissions
        self.songsPlayed = songsPlayed
        self.songsNotFound = songsNotFound
    }

    enum CodingKeys: String, CodingKey {
        case v, installID = "install_id", day, appVersion = "app_version", trigger, onboardingStep = "onboarding_step"
        case onboardingCompleted = "onboarding_completed", playerDetected = "player_detected", played
        case lyricsShown = "lyrics_shown", lyricsWindow = "lyrics_window", permissions
        case songsPlayed = "songs_played", songsNotFound = "songs_not_found"
    }
}

/// 装机当天的记账(存 `storageKey`),到点冻结成一份小结、发出去。只在新装机器第一次启动时开始记(`begin`),只记装机那一天;
/// 遥测关掉就整份作废、之后不再发(`discard`)。调试深链开的演练份(`rehearsal`)照样记、照样冻结,但从不发出去。
/// 什么时候发(先到的为准):引导结束(走完或关掉引导窗口)后 `delayAfterOnboarding`,App 退出时,装机那天过完后的第一次检查。
public final class TelemetryFirstDay: @unchecked Sendable {
    public static let shared = TelemetryFirstDay(defaults: .standard)
    public static let storageKey = "np:telemetryFirstDay"
    public static let delayAfterOnboarding: TimeInterval = 30 * 60
    /// 发不出去的小结留几天;Worker 只收装机那天之后 30 天以内的(`FIRST_DAY_MAX_DAYS_BACK`)。
    public static let pendingMaxDays = 30

    /// 小结怎么发出来的。Worker 的 FIRST_DAY_TRIGGERS 同一份,两处一起改。
    public static let afterOnboarding = "30m", atQuit = "quit", later = "later"
    public static let triggers = [afterOnboarding, atQuit, later]
    /// 权限的四档:给了;拒了(系统框点了不允许);去开过、还没给也没明确拒绝;没去开。Worker 的 FIRST_DAY_PERMISSION_STATES 同一份。
    /// 完全磁盘访问和辅助功能系统不给「拒绝」的结论,没给只会是后两档。
    public static let granted = "granted", denied = "denied", asked = "asked", skipped = "skipped"
    public static let permissionStates = [granted, denied, asked, skipped]
    /// 首数的分档,放了几首和几首没找到歌词共用。Worker 的 FIRST_DAY_SONGS 同一份,边界只加不改。
    public static let songBuckets = ["0", "1", "2-4", "5-9", "10-29", "30+"]
    /// `songBuckets` 第二档起每档的下沿。
    static let songEdges = [1, 2, 5, 10, 30]
    public static func songBucket(_ count: Int) -> String { songBuckets[songEdges.filter { count >= $0 }.count] }
    /// 引导各步的名字,按引导里的先后排(跟 `debug/onboarding-step` 的步骤名一致)。Worker 的 FIRST_DAY_STEPS 同一份。
    public static let stepNames: [(step: OnboardingStep, name: String)] = [
        (.welcome, "welcome"), (.playerChoice, "players"), (.browserPairing, "browser"), (.background, "background"),
        (.displayMode, "display"), (.notchStyle, "notch-style"), (.done, "done"),
    ]

    /// 引导那一页看到的某项权限此刻的样子(`notePermissions`)。
    public enum PermissionSeen: String, Codable, Sendable {
        case granted, denied, missing
    }

    public struct State: Codable, Equatable, Sendable {
        public var day: String
        public var rehearsal = false
        public var step: String?
        public var onboardingCompleted = false
        /// 引导第一次结束(走完或关窗)的时刻,`delayAfterOnboarding` 从这里算。
        public var onboardingEndedAt: Date?
        public var playerDetected = false
        public var played = false
        public var lyricsShown = false
        public var lyricsWindow = false
        /// 在引导里点过去开的权限(`TelemetryPermissionKind` 的 rawValue)。
        public var permissionsAsked: [String] = []
        public var permissionsSeen: [String: PermissionSeen] = [:]
        /// 装机那天活动里 `lyrics` 各档之和、`none` 那一档(`noteSongs`)。存盘里没有这两个键的旧记账读出来是 nil。
        public var songsPlayed: Int?
        public var songsNotFound: Int?
        /// 已冻结、等着发的小结。
        public var pending: TelemetryFirstDaySummary?
        /// 发出去了、被拒收了,或遥测关掉作废了:之后什么都不记、不发。
        public var done = false

        public init(day: String, rehearsal: Bool = false) {
            self.day = day
            self.rehearsal = rehearsal
            songsPlayed = 0
            songsNotFound = 0
        }

        enum CodingKeys: String, CodingKey {
            case day, rehearsal, step, onboardingCompleted, onboardingEndedAt, playerDetected, played, lyricsShown, lyricsWindow
            case permissionsAsked, permissionsSeen, songsPlayed, songsNotFound, pending, done
        }
    }

    /// 发一次之后怎么办。
    public enum Outcome: Equatable, Sendable {
        /// 收下了(2xx),或永久拒收(400、413 这类 4xx;429 除外):不再发。
        case finished
        /// 连不上、429、5xx:留着下次检查再发。
        case retry
    }

    public static func outcome(status: Int?) -> Outcome {
        guard let status else { return .retry }
        if (200..<300).contains(status) { return .finished }
        if (400..<500).contains(status), status != 429 { return .finished }
        return .retry
    }

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    /// 写盘不持 `lock`,理由同 `TelemetryActivity.writeQueue`。
    private let writeQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.telemetry-first-day-write")
    private var loaded = false
    private var cached: State?
    private var enabledFlag = true
    private let clock: @Sendable () -> Date

    public init(defaults: UserDefaults, key: String = TelemetryFirstDay.storageKey, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.key = key
        self.clock = clock
    }

    /// 遥测开着。关着时一律不记;从开到关由 `discard()` 作废。
    public var enabled: Bool {
        get { lock.withLock { enabledFlag } }
        set { lock.withLock { enabledFlag = newValue } }
    }

    public var state: State? { lock.withLock { load() } }

    /// 新装机器第一次启动时开始记,装机那天是 `day`。已经有一份的不动;`rehearsal` 只在没有、或已有的也是演练份时开一份新的。
    public func begin(day: String, rehearsal: Bool = false) {
        lock.withLock {
            if let existing = load(), !(rehearsal && existing.rehearsal) { return }
            save(State(day: day, rehearsal: rehearsal))
        }
    }

    /// 遥测关掉:作废,之后不记、不发(重新打开也不补)。
    public func discard() {
        change(always: true) { $0.done = true; $0.pending = nil }
    }

    /// 去掉演练份(`debug/telemetry-first-day?off=1`);真的那份不动。
    public func removeRehearsal() {
        lock.withLock {
            guard load()?.rehearsal == true else { return }
            save(nil)
        }
    }

    /// 清除所有设置删完偏好键之后调:丢掉内存里那份、不写盘,之后不记、不发(14 章决策 230)。
    public func forget() {
        lock.withLock {
            cached = nil
            loaded = true
        }
    }

    public func noteStep(_ step: OnboardingStep) {
        guard let rank = Self.rank(step) else { return }
        change { state in
            if state.step.flatMap(Self.rank(name:)).map({ $0 >= rank }) == true { return }
            state.step = Self.stepNames[rank].name
        }
    }

    /// 引导结束:点了最后一页的「开始使用」(`completed` 是这次有没有记成完成),或关掉了引导窗口(`completed` 为假)。
    public func noteOnboardingEnded(completed: Bool) {
        let now = clock()
        change { state in
            if completed { state.onboardingCompleted = true }
            if state.onboardingEndedAt == nil { state.onboardingEndedAt = now }
        }
    }

    public func notePlayerDetected() { change { $0.playerDetected = true } }
    public func notePlayed() { change { $0.played = true } }
    public func noteLyricsShown() { change { $0.lyricsShown = true } }
    public func noteLyricsWindow() { change { $0.lyricsWindow = true } }

    /// `day` 那天活动里歌词各档的首数(`TelemetryActivity.noteLyricsResult` 返回的那份)。首数存在这里、不在冻结时去读活动:
    /// 第二天才冻结时,装机那天的活动已经随心跳发出、删掉了。
    public func noteSongs(day: String, lyrics: [String: Int]) {
        change { state in
            guard day == state.day else { return }
            state.songsPlayed = TelemetryLyricsResult.songCount(lyrics)
            state.songsNotFound = lyrics[TelemetryLyricsResult.none.rawValue] ?? 0
        }
    }

    public func notePermissionAsked(_ kind: TelemetryPermissionKind) {
        change { state in
            if !state.permissionsAsked.contains(kind.rawValue) { state.permissionsAsked.append(kind.rawValue) }
        }
    }

    /// 引导那一页此刻要的几项权限各是什么样;没要的不传。同一项后看到的盖掉先看到的。
    public func notePermissions(_ seen: [TelemetryPermissionKind: PermissionSeen]) {
        change { state in
            for (kind, value) in seen { state.permissionsSeen[kind.rawValue] = value }
        }
    }

    /// 此刻该不该冻结、按哪种发出:引导结束满 `delayAfterOnboarding`,或装机那天已经过去。没开始记、已冻结、已结束为 nil。
    public func dueTrigger(now: Date) -> String? {
        lock.withLock {
            guard let state = load(), !state.done, state.pending == nil else { return nil }
            if Telemetry.day(now) > state.day { return Self.later }
            if let ended = state.onboardingEndedAt, now.timeIntervalSince(ended) >= Self.delayAfterOnboarding { return Self.afterOnboarding }
            return nil
        }
    }

    /// 引导结束满 `delayAfterOnboarding` 的时刻;还没结束、已冻结、已结束为 nil。
    public var scheduledAt: Date? {
        lock.withLock {
            guard let state = load(), !state.done, state.pending == nil, let ended = state.onboardingEndedAt else { return nil }
            return ended.addingTimeInterval(Self.delayAfterOnboarding)
        }
    }

    /// 冻结成小结(之后再有的事不改它)。已经冻结过的原样返回;没开始记、已结束、关着遥测为 nil。
    public func freeze(installID: String, appVersion: String, trigger: String) -> TelemetryFirstDaySummary? {
        lock.withLock {
            guard enabledFlag, var state = load(), !state.done else { return nil }
            if let pending = state.pending { return pending }
            let summary = Self.summary(of: state, installID: installID, appVersion: appVersion, trigger: trigger)
            state.pending = summary
            save(state)
            return summary
        }
    }

    /// 等着发的那份:已冻结、没结束、不是演练份、装机那天还在 `pendingMaxDays` 以内。过期的当场作废。
    public func sendable(today: String) -> TelemetryFirstDaySummary? {
        lock.withLock {
            guard enabledFlag, var state = load(), !state.done, !state.rehearsal, let pending = state.pending else { return nil }
            guard let installed = Self.date(state.day), let now = Self.date(today),
                  now.timeIntervalSince(installed) <= Double(Self.pendingMaxDays) * 86_400 else {
                state.done = true
                state.pending = nil
                save(state)
                return nil
            }
            return pending
        }
    }

    /// 发完一次:`finished` 就结束,之后不再记、不再发。
    public func record(_ outcome: Outcome) {
        guard outcome == .finished else { return }
        change(always: true) { $0.done = true; $0.pending = nil }
    }

    /// 等写盘都落地(测试读磁盘前用)。
    public func waitForPendingWrites() {
        writeQueue.sync {}
    }

    /// 按记下的事生成小结。权限:看到给了是 `granted`;看到拒了是 `denied`;在引导里去开过、还没给是 `asked`;其余 `skipped`。
    public static func summary(of state: State, installID: String, appVersion: String, trigger: String) -> TelemetryFirstDaySummary {
        var permissions: [String: String] = [:]
        for kind in Set(state.permissionsSeen.keys).union(state.permissionsAsked) {
            switch state.permissionsSeen[kind] {
            case .granted: permissions[kind] = granted
            case .denied: permissions[kind] = denied
            case .missing, nil: permissions[kind] = state.permissionsAsked.contains(kind) ? asked : skipped
            }
        }
        return TelemetryFirstDaySummary(installID: installID, day: state.day, appVersion: appVersion, trigger: trigger,
                                        onboardingStep: state.step, onboardingCompleted: state.onboardingCompleted,
                                        playerDetected: state.playerDetected, played: state.played, lyricsShown: state.lyricsShown,
                                        lyricsWindow: state.lyricsWindow, permissions: permissions,
                                        songsPlayed: state.songsPlayed.map(songBucket), songsNotFound: state.songsNotFound.map(songBucket))
    }

    static func rank(_ step: OnboardingStep) -> Int? { stepNames.firstIndex { $0.step == step } }
    static func rank(name: String) -> Int? { stepNames.firstIndex { $0.name == name } }

    private static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// 还在记的那份改一笔(自己拿锁):没开始、已结束的不改;不带 `always` 时已冻结、关着遥测、不在装机那天的也不改。没变不写盘。
    private func change(always: Bool = false, _ body: (inout State) -> Void) {
        lock.withLock {
            guard var state = load(), !state.done else { return }
            if !always {
                guard enabledFlag, state.pending == nil, Telemetry.day(clock()) == state.day else { return }
            }
            let before = state
            body(&state)
            if state != before { save(state) }
        }
    }

    // 以下在锁里调。

    private func load() -> State? {
        if !loaded {
            cached = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) }
            loaded = true
        }
        return cached
    }

    private func save(_ state: State?) {
        cached = state
        loaded = true
        let data = state.flatMap { try? JSONEncoder().encode($0) }
        let defaults = self.defaults, key = self.key
        writeQueue.async {
            if let data {
                defaults.set(data, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}
