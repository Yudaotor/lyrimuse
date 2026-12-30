import Combine
import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "telemetry")

/// 匿名遥测的发送端。启动一分钟后查一次、之后每三小时查一次:今天还没发过心跳就发一条,有新的崩溃报告就各发一条。
/// 发什么、怎么脱敏在 Core `Telemetry`;这边只读设置、扫崩溃报告、发请求、记账。
///
/// 关着(`AppSettings.telemetryEnabled` 为假)时不发,也不记活动;关掉那一刻清空记下的活动。崩溃报告只发打开遥测
/// 之后出现的。只在 bundle id 是 `LyrimuseIdentity.bundleIdentifier` 时跑,selftest 不发;build.sh 装的开发版是同一个身份,
/// 照样发,作者自己的机器由接收端的 `excluded_installs` 排除出统计。见 14 章决策 149。
@MainActor
final class TelemetryService {
    static let shared = TelemetryService()

    enum Keys {
        static let installID = "np:telemetryInstallID"
        static let lastHeartbeatDay = "np:telemetryLastHeartbeatDay"
        /// 发过的崩溃报告(`Telemetry.reportID`),最多留 `Telemetry.sentCrashMemory` 条。
        static let sentCrashReports = "np:telemetrySentCrashReports"
        /// `yyyy-MM-dd|条数`:今天发了几条崩溃。
        static let crashesSentDay = "np:telemetryCrashesSentDay"
        /// `报告键|次数`:排在最前面的崩溃报告连着几次碰上服务器出错。
        static let crashServerFailures = "np:telemetryCrashServerFailures"
        static let crashLedger = TelemetryCrashLedger.Keys(sent: sentCrashReports, sentDay: crashesSentDay,
                                                           serverFailures: crashServerFailures)
        /// 这一次打开遥测的时刻;更早的崩溃报告不发。
        static let enabledSince = "np:telemetryEnabledSince"
        /// `TelemetryInstallOrigin` 的取值,判不出记 `unknown`;只判一次。
        static let installOrigin = "np:telemetryInstallOrigin"
        /// 设置「发送匿名使用数据」的偏好键,跟 `AppSettings.Keys.telemetryEnabled` 同一个(那边是 private),两处一起改。
        static let enabled = "np:telemetryEnabled"
    }

    static let firstCheckDelay: Duration = .seconds(60)
    static let checkInterval: TimeInterval = 3 * 3600
    /// 性能分档隔多久读一次 App 和引擎(第一次在启动后 `performanceFirstSample`)。见 14 章决策 310。
    static let performanceInterval: TimeInterval = 600
    static let performanceFirstSample: TimeInterval = 30
    /// 退出时发装机当天小结最多等多久;没发出去的留到下次启动再发。
    static let firstDayQuitTimeout: TimeInterval = 2

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var trustedSubscription: AnyCancellable?
    private var playingSubscription: AnyCancellable?
    private var firstDayTask: Task<Void, Never>?
    private var performanceTimer: DispatchSourceTimer?
    private var started = false
    private var checking = false
    private var sendingFirstDay = false

    private init() {}

    /// 看门狗起来之前调:按偏好先定下记不记活动,启动那几步卡住时记下的卡顿当场落盘(14 章决策 232)。
    static func decideRecordingAtLaunch() {
        guard Bundle.main.bundleIdentifier == LyrimuseIdentity.bundleIdentifier else { return }
        TelemetryActivity.shared.decideFromPreferences(enabledKey: Keys.enabled, lastHeartbeatDayKey: Keys.lastHeartbeatDay)
    }

    func start() {
        guard !started, Bundle.main.bundleIdentifier == LyrimuseIdentity.bundleIdentifier else { return }
        started = true
        if decideInstallOrigin() == .new { TelemetryFirstDay.shared.begin(day: Telemetry.day(Date())) }
        TelemetryActivity.shared.sentBefore = defaults.string(forKey: Keys.lastHeartbeatDay)
        apply(enabled: AppSettings.shared.telemetryEnabled)
        trustedSubscription = FeatureSettingsStore.shared.$trustedPlayers.sink { trusted in
            TelemetryActivity.shared.trustedBundleIDs = Set(trusted.keys)
        }
        playingSubscription = PlaybackCoordinator.shared.$isPlayingNow.removeDuplicates().filter { $0 }.sink { _ in
            TelemetryFirstDay.shared.notePlayed()
        }
        startPerformanceSampling()
        scheduleFirstDay()
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { _ in
            Task { @MainActor in await TelemetryService.shared.checkNow() }
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task {
            try? await Task.sleep(for: Self.firstCheckDelay)
            await checkNow()
        }
    }

    /// `AppSettings.telemetryEnabled` 的 didSet 调进来。
    func preferenceChanged(enabled: Bool) {
        guard started else { return }
        apply(enabled: enabled)
        if enabled { Task { await checkNow() } }
    }

    private func apply(enabled: Bool) {
        TelemetryActivity.shared.isRecording = enabled
        TelemetryFirstDay.shared.enabled = enabled
        if enabled {
            if defaults.object(forKey: Keys.enabledSince) == nil { defaults.set(Date(), forKey: Keys.enabledSince) }
        } else {
            TelemetryActivity.shared.clear()
            TelemetryFirstDay.shared.discard()
            defaults.removeObject(forKey: Keys.enabledSince)
        }
    }

    /// 读一次 App 和引擎(引擎常驻进程按进程名找,`EngineDaemonProbe`),折进当天的性能累计。在后台队列上跑,遥测关着时记账那边不记。
    private func startPerformanceSampling() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + Self.performanceFirstSample, repeating: Self.performanceInterval, leeway: .seconds(60))
        timer.setEventHandler {
            // 先在主线程上核一遍两扇窗还看不看得见,再读数。
            DispatchQueue.main.async {
                MainActor.assumeIsolated { WindowTimeObserver.reconcile() }
                DispatchQueue.global(qos: .utility).async { Self.samplePerformanceNow() }
            }
        }
        timer.resume()
        performanceTimer = timer
    }

    nonisolated private static func samplePerformanceNow() {
        let app = TelemetryPerformance.read(pid: getpid())
        let engine = EngineDaemonProbe.daemonPID().flatMap(TelemetryPerformance.read(pid:))
        TelemetryActivity.shared.notePerformance(app: app, engine: engine)
    }

    /// 退出时补一次读数,把上一次定时读数之后的 CPU、时长折进当天;只读 rusage、写盘排进记账的写盘队列(退出流程接着等它),
    /// 不联网。引擎常驻进程不在就只折 App 的。见 14 章决策 310。
    func samplePerformanceAtQuit() {
        guard started else { return }
        WindowTimeObserver.reconcile()
        Self.samplePerformanceNow()
    }

    /// 引导结束(走完或关掉引导窗口):记下,排上 `TelemetryFirstDay.delayAfterOnboarding` 后发装机当天小结。
    func onboardingEnded(completed: Bool) {
        TelemetryFirstDay.shared.noteOnboardingEnded(completed: completed)
        scheduleFirstDay()
    }

    /// 按引导结束的时刻排一次发小结(重启后接着排剩下的时间);没到引导结束、或已经冻结 / 结束的不排。
    private func scheduleFirstDay() {
        firstDayTask?.cancel()
        guard started, let at = TelemetryFirstDay.shared.scheduledAt else { return }
        let wait = max(at.timeIntervalSinceNow, 0)
        firstDayTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self.sendFirstDayIfDue()
        }
    }

    /// 到点的冻结成小结,再把等着发的那份发一次(演练份不发)。
    private func sendFirstDayIfDue() async {
        guard started, AppSettings.shared.telemetryEnabled, !sendingFirstDay else { return }
        let now = Date()
        if let trigger = TelemetryFirstDay.shared.dueTrigger(now: now) {
            _ = TelemetryFirstDay.shared.freeze(installID: installID(), appVersion: Self.appVersion, trigger: trigger)
        }
        guard let summary = TelemetryFirstDay.shared.sendable(today: Telemetry.day(now)) else { return }
        sendingFirstDay = true
        defer { sendingFirstDay = false }
        let status = await post(summary, to: Telemetry.firstDayURL, operation: "first-day")
        TelemetryFirstDay.shared.record(TelemetryFirstDay.outcome(status: status))
    }

    /// 退出时:还在记的装机当天小结按 `quit` 冻结,发一次,最多等 `firstDayQuitTimeout`;发完或超时都调 `done`。
    /// 没有要发的返回 false、不调 `done`。发不出去的留着,下次启动的检查再发。
    func sendFirstDayAtQuit(_ done: @escaping @MainActor () -> Void) -> Bool {
        guard started, AppSettings.shared.telemetryEnabled, !sendingFirstDay else { return false }
        let now = Date()
        _ = TelemetryFirstDay.shared.freeze(installID: installID(), appVersion: Self.appVersion, trigger: TelemetryFirstDay.atQuit)
        guard let summary = TelemetryFirstDay.shared.sendable(today: Telemetry.day(now)) else { return false }
        sendingFirstDay = true
        Task { @MainActor in
            let status = await post(summary, to: Telemetry.firstDayURL, operation: "first-day", timeout: Self.firstDayQuitTimeout)
            TelemetryFirstDay.shared.record(TelemetryFirstDay.outcome(status: status))
            sendingFirstDay = false
            done()
        }
        return true
    }

    /// 装机当天小结此刻的样子,给 `debug/telemetry-first-day` 用:记账原样、按此刻生成的小结(没冻结的按 `preview` 生成)、
    /// 已冻结的那份,外加本机的性能累计和当天的分档。不发、不改记账。
    func previewFirstDay() throws -> Data {
        let state = TelemetryFirstDay.shared.state
        let preview = state.map {
            TelemetryFirstDay.summary(of: $0, installID: defaults.string(forKey: Keys.installID) ?? "(no install id yet)",
                                      appVersion: Self.appVersion, trigger: "preview")
        }
        struct Preview: Encodable {
            var state: TelemetryFirstDay.State?
            var summary: TelemetryFirstDaySummary?
            var performanceTallies: [TelemetryPerformanceTally]
            var performanceReports: [String: TelemetryPerformanceDay]
        }
        let tallies = TelemetryActivity.shared.performanceTallies
        let body = Preview(state: state, summary: preview, performanceTallies: tallies,
                           performanceReports: Dictionary(uniqueKeysWithValues: tallies.compactMap { t in t.report.map { (t.day, $0) } }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(body)
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    func checkNow() async {
        guard started, AppSettings.shared.telemetryEnabled, !checking else { return }
        checking = true
        defer { checking = false }
        let env = environment()
        let installID = installID()
        let today = Telemetry.day(Date())
        if Telemetry.heartbeatDue(today: today, lastSentDay: defaults.string(forKey: Keys.lastHeartbeatDay)) {
            let activity = activityForHeartbeat(today: today)
            let hardware = await ScreenGeometryDiagnostics.telemetryHardware()
            let beat = TelemetryHeartbeat(installID: installID, day: today, env: env, features: await features(),
                                          activity: activity,
                                          origin: defaults.string(forKey: Keys.installOrigin).flatMap(TelemetryInstallOrigin.init(rawValue:)),
                                          hwModel: hardware.model, notch: hardware.notch)
            if let status = await post(beat, to: Telemetry.heartbeatURL, operation: "heartbeat"), (200..<300).contains(status) {
                defaults.set(today, forKey: Keys.lastHeartbeatDay)
                TelemetryActivity.shared.sentBefore = today
                TelemetryActivity.shared.remove(days: activity.map(\.day))
            }
        }
        await sendFirstDayIfDue()
        await sendNewCrashes(installID: installID, env: env, today: today)
    }

    /// 心跳带的之前几天的活动,并上引擎记的「自动写入歌曲文件」计数:只取上次发心跳那天、打开遥测那天以来的(见 14 章决策 319)。
    /// 只读,不改记账;发出去之后 `remove(days:)` 删的是活动里那几天,引擎文件里的照留(按日期过滤,不会重发)。
    private func activityForHeartbeat(today: String) -> [TelemetryActivityDay] {
        let since = (defaults.object(forKey: Keys.enabledSince) as? Date).map { Telemetry.day($0) }
        let notBefore = [defaults.string(forKey: Keys.lastHeartbeatDay), since].compactMap { $0 }.max()
        let engine = TelemetryLyricsWriteback.engineDays(
            from: FileIO.read(LyrimusePaths.configFile(TelemetryLyricsWriteback.engineFileName)))
        return TelemetryLyricsWriteback.merging(engine: engine, into: TelemetryActivity.shared.completedDays(before: today), today: today,
                                                notBefore: notBefore)
    }

    /// 此刻会发的那条心跳(排好版的 JSON),给 `debug/telemetry-preview` 用:不发、不改记账,遥测关着也照样生成。
    /// `includingToday` 时活动连今天也带上(按明天发的那条取)。
    func previewHeartbeat(includingToday: Bool = false) async throws -> Data {
        let today = Telemetry.day(Date())
        let cutoff = includingToday ? Telemetry.day(Date().addingTimeInterval(86_400)) : today
        let hardware = await ScreenGeometryDiagnostics.telemetryHardware()
        let beat = TelemetryHeartbeat(installID: defaults.string(forKey: Keys.installID) ?? "(no install id yet)", day: today,
                                      env: environment(), features: await features(),
                                      activity: activityForHeartbeat(today: cutoff),
                                      origin: defaults.string(forKey: Keys.installOrigin).flatMap(TelemetryInstallOrigin.init(rawValue:)),
                                      hwModel: hardware.model, notch: hardware.notch)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(beat)
    }

    private func sendNewCrashes(installID: String, env: TelemetryEnvironment, today: String) async {
        guard let since = defaults.object(forKey: Keys.enabledSince) as? Date else { return }
        var ledger = TelemetryCrashLedger.load(from: defaults, keys: Keys.crashLedger)
        guard ledger.sentCount(on: today) < Telemetry.maxCrashesPerDay else { return }
        let cutoff = max(since, Date().addingTimeInterval(-Telemetry.crashLookback))
        let alreadySent = Set(ledger.sent)
        // 发过的按文件名先跳过,不再读、不再解析。
        let scan = await Task.detached {
            DiagnosticsExporter.scanCrashReports(since: cutoff) { alreadySent.contains(Telemetry.reportID(fileName: $0)) }
        }.value
        let reports = scan.reports.sorted(by: { $0.modified < $1.modified }).map { report in
            (id: Telemetry.reportID(fileName: report.summary.fileName), report: report.summary)
        }
        let executable = DiagnosticsExporter.crashExecutableName
        await ledger.send(reports, today: today, post: { summary in
            let crash = TelemetryCrash(summary: summary, reportID: Telemetry.reportID(fileName: summary.fileName),
                                       executableName: executable, installID: installID, env: env)
            let status = await self.post(crash, to: Telemetry.crashURL, operation: "crash")
            if let status, TelemetryCrashLedger.outcome(status: status) != .accepted {
                logger.notice("telemetry: crash report got \(status, privacy: .public)")
            }
            return status
        }, save: { $0.save(to: self.defaults, keys: Keys.crashLedger) })
    }

    /// 读的是上次启动留下的版本记录,所以 `start()` 必须排在 `WhatsNewCenter.shared.start()` 前面。
    /// 返回这一次刚判出来的结论;以前判过的返回 nil(装机当天小结只给这一次判成新装的机器开)。
    @discardableResult
    private func decideInstallOrigin() -> TelemetryInstallOrigin? {
        guard defaults.string(forKey: Keys.installOrigin) == nil else { return nil }
        let origin = TelemetryInstallOrigin.infer(
            hasInstallID: !(defaults.string(forKey: Keys.installID) ?? "").isEmpty,
            lastLaunched: defaults.string(forKey: WhatsNewCenter.Keys.lastLaunchedVersion),
            hasCompletedOnboarding: AppSettings.shared.hasCompletedOnboarding,
            storedBaseline: defaults.string(forKey: WhatsNewCenter.Keys.baseline))
        defaults.set(origin?.rawValue ?? "unknown", forKey: Keys.installOrigin)
        return origin
    }

    private func installID() -> String {
        if let id = defaults.string(forKey: Keys.installID), !id.isEmpty { return id }
        let id = Telemetry.newInstallID()
        defaults.set(id, forKey: Keys.installID)
        return id
    }

    private func environment() -> TelemetryEnvironment {
        let info = Bundle.main.infoDictionary
        let language = AppSettings.shared.appLanguage
        return TelemetryEnvironment(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "0",
            build: info?["CFBundleVersion"] as? String ?? "0",
            osVersion: TelemetryEnvironment.osVersionString(ProcessInfo.processInfo.operatingSystemVersion),
            arch: TelemetryEnvironment.currentArch,
            uiLanguage: language == "system" ? UILanguage.resolve(preferredLanguages: Locale.preferredLanguages) : language,
            systemLanguage: TelemetryEnvironment.languageOnly(Locale.preferredLanguages.first ?? ""),
            systemRegion: TelemetryEnvironment.regionCode(Locale.autoupdatingCurrent.region?.identifier))
    }

    private func features() async -> TelemetryFeatures {
        let settings = AppSettings.shared
        let store = FeatureSettingsStore.shared
        let config = ConfigStore.shared
        let surfaces: [(Bool, String)] = [
            (settings.classicOverlayEnabled, "overlay"), (settings.notchOverlayEnabled, "notch"),
            (settings.showLyricsInMenuBar, "menubar"), (settings.showLyricsInTouchBar, "touchbar"),
            (settings.showLiveActivity && LiveActivityController.shared.isOffered, "live-activity"),
            (settings.webLyricsEnabled, "web-lyrics"), (settings.obsLyricsEnabled, "obs"),
            (settings.discordPresenceEnabled, "discord"), (settings.nowPlayingNotifications, "notifications"),
            (LyricsWindowSession.shouldReopenAtLaunch, "lyrics-window"),
        ]
        let accounts: [(Bool, String)] = [
            (!config.lastfmScrobbleSessionKey.isEmpty, "lastfm"), (config.isListenBrainzConfigured, "listenbrainz"),
            (AppleMusicConnection.shared.isConnected, "apple-music"), (config.stateRelayMissingHint() == nil, "relay"),
            (config.pushMissingHint() == nil, "push"),
        ]
        let settingsCompared = await TelemetrySettingSnapshot.compare(
            current: [settings.telemetrySettingSnapshot(), store.telemetrySettingSnapshot()],
            defaults: [AppSettings.telemetryDefaultSettingSnapshot(), FeatureSettingsStore.telemetryDefaultSettingSnapshot()])
        return TelemetryFeatures(
            surfaces: surfaces.filter(\.0).map(\.1),
            playersSelected: store.players.map(\.rawValue),
            lyricsSourceMode: store.lyricsSourceMode.rawValue,
            lyricsSourcesOff: LyricsSource.allCases.filter { !store.lyricsSources.contains($0) }.map(\.rawValue),
            translation: settings.showTranslation || settings.overlayShowTranslation,
            romanization: settings.showRomanization || settings.overlayShowRomanization,
            machineTranslation: store.lyricsMachineTranslation,
            accounts: accounts.filter(\.0).map(\.1),
            trustedPlayers: Array(store.trustedPlayers.keys),
            webPlatforms: settings.browserPlatformPairs.filter { !$0.value.isEmpty }.map(\.key),
            showInDock: settings.showInDock,
            launchAtLogin: settings.launchAtLoginEnabled,
            betaUpdates: settings.receiveBetaUpdates,
            installMethod: Telemetry.installMethod(caskroomExists: Telemetry.caskroomPaths.contains {
                FileManager.default.fileExists(atPath: $0)
            }),
            settingsChanged: settingsCompared.changed,
            permissionsMissing: await PlayerHealthMonitor.telemetryPermissionGaps(),
            lyricsWordFormats: store.lyricsWordFormats.map(\.rawValue),
            settingValues: settingsCompared.choices,
            update: SparkleUpdaterManager.shared.telemetryStatus())
    }

    /// 发一条,返回 HTTP 状态码;没发(关着、编码失败)或连不上为 nil。等回应的这段时间里用户关掉了遥测,这一条照样发完,
    /// 之后不再发。
    private func post<T: Encodable>(_ payload: T, to url: URL, operation: String, timeout: TimeInterval = 15) async -> Int? {
        guard AppSettings.shared.telemetryEnabled else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let body = try? encoder.encode(payload) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        request.setValue("Lyrimuse/\(version)", forHTTPHeaderField: "User-Agent")
        let host = url.host ?? ""
        let start = Date()
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            NetworkAuditLog.record(service: "telemetry", operation: operation, host: host, statusCode: status,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            return status
        } catch {
            NetworkAuditLog.record(service: "telemetry", operation: operation, host: host, statusCode: nil,
                                   durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            logger.notice("telemetry: \(operation, privacy: .public) not sent: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
