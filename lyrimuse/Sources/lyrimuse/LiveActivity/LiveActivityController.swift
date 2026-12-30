import AppKit
import Combine
import LyrimuseCore
import os

/// 实时活动:把封面和当前这句歌词交给系统,显示在菜单栏(带系统灵动岛的 Mac 显示在岛里)。
///
/// 什么时候发起、更新、结束由 Core `LiveActivityPlanner` 判断,这里只备内容、执行、在它给的时刻再问一次,没有轮询。
/// ActivityKit 在另编的桥里(`Contents/Frameworks/LyrimuseLiveActivity.bundle`,主程序不链接它):开着开关、第一次要发起、
/// 或上次运行留下了一条要接管时才加载。开关关着时不订阅播放状态、不断句、没有计时器。
@MainActor
final class LiveActivityController: ObservableObject {
    static let shared = LiveActivityController()

    typealias Notice = LiveActivityDebug.Notice

    /// 这台机器、这个版本给不给用;不给用时设置分段、搜索、面板格子、菜单项都不出现。
    @Published private(set) var isOffered: Bool
    /// 发不出来的原因。`overlap` 不在这里判,由设置页按屏幕和灵动岛开关决定。
    @Published private(set) var notice: Notice?
    /// 调试用:设置页固定显示这一条。
    @Published private(set) var noticeOverride: Notice?

    private static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "live-activity")
    /// 有一条在显示时记着它的发起时刻(秒);正常结束时删掉。启动时还在,就是上次没来得及结束。
    private static let runningKey = "liveActivity.startedAt"
    /// 上次加载桥的构建号,变了就先结束旧的扩展进程:它会接着用旧代码画新内容。
    private static let buildKey = "liveActivity.build"
    /// 调试用:假装这个版本给用(`on`)/ 不给用(`off`),跨重启保留。
    private static let offerOverrideKey = "debug.liveActivityOffer"

    private let artwork = LiveActivityArtwork()
    private var planner = LiveActivityPlanner()
    private var bridge: LiveActivityBridging?
    private var bridgeFailed = false
    private var settingObserver: AnyCancellable?
    private var observers: [AnyCancellable] = []
    private var wakeTimer: Timer?
    private var refreshScheduled = false
    private var layoutPill: LiveActivityPillSides?
    private var layoutPillWidth = LiveActivityPillMetrics.defaultTextWidth
    private var pillWidth = LiveActivityPillWidthSettler()
    /// 调试用:音浪固定按这个层数画。
    private var waveOverride: Int?
    /// 结束还没做完。桥结束时会清掉本 App 全部的活动,这期间发起的会被一起清掉,所以等它做完再看。
    private var isEnding = false
    private var isQuitting = false
    private var lastError: String?
    private var updateCount = 0
    private var startCount = 0

    private init() {
        isOffered = Self.offered()
    }

    private static func offered() -> Bool {
        switch UserDefaults.standard.string(forKey: offerOverrideKey) {
        case "on": return systemSupports && componentsPresent
        case "off": return false
        default: return systemSupports && componentsPresent && LiveActivityGate.isReleased(version: version)
        }
    }

    private static var systemSupports: Bool {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return LiveActivityGate.systemSupports(major: os.majorVersion, minor: os.minorVersion)
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let bridgeURL = Bundle.main.privateFrameworksURL?.appendingPathComponent("LyrimuseLiveActivity.bundle")
    static let extensionURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("LyricsActivity.appex")
    /// Intel 包、没有对应 SDK 时编的包里没有这两件。
    private static let componentsPresent = [bridgeURL, extensionURL].allSatisfy {
        $0.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// App 启动时调一次。
    func start() {
        guard settingObserver == nil else { return }
        // @Published 在 willSet 时发布,sink 里只用收到的值。
        settingObserver = Publishers.CombineLatest(AppSettings.shared.$showLiveActivity, $isOffered)
            .map { $0 && $1 }.removeDuplicates()
            .sink { [weak self] on in self?.setEnabled(on) }
    }

    /// 设置页「重新显示」。
    func showAgain() {
        planner.resume()
        updateNotice()
        scheduleRefresh()
    }

    /// 设置页那一段露面时调:开着开关才加载桥,看系统设置里让不让发。
    func prepareForSettings() {
        guard isEnabled else { return }
        _ = loadBridge()
        updateNotice()
    }

    func openSystemSettings() {
        // 按 App 允许实时活动的那几个开关在「菜单栏」页,不在「通知」页。
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") else { return }
        ExternalOpener.open(url)
    }

    // MARK: 开关

    private var isEnabled: Bool { !observers.isEmpty }

    private func setEnabled(_ on: Bool) {
        if on {
            guard !isEnabled else { return }
            pillWidth = .init()
            _ = settlePillWidth(now: Date())
            syncLayoutBudget(on: true)
            observe()
            adoptLeftover()
            scheduleRefresh()
        } else {
            let wasOn = isEnabled
            observers = []
            setTimer(nil)
            adoptLeftover()
            perform(planner.step(.init(wanted: false), now: Date()).action, trackKey: "")
            syncLayoutBudget(on: false)
            if wasOn { FullScreenSpaceMonitor.shared.setInterested(self, false) }
            // 启动时开关就关着、或者不给用:只有上次运行留过文件才读一次目录。
            if wasOn || LiveActivityArtwork.hasLeftovers { artwork.clear() }
            updateNotice()
        }
    }

    /// 按胶囊宽度断句。用户关掉、连着发不出来而停着时也不断。
    private func syncLayoutBudget(on: Bool) {
        let pill = on ? AppSettings.shared.liveActivityPill : nil
        guard pill != layoutPill || (pill != nil && pillWidth.width != layoutPillWidth) else { return }
        layoutPill = pill
        layoutPillWidth = pillWidth.width
        LineLayoutBudgets.setLiveActivity(pill: pill, width: pillWidth.width)
    }

    /// 此刻该用的宽度换进 `pillWidth`;还在拖的时候返回什么时候再来看。
    private func settlePillWidth(now: Date) -> Date? {
        let settings = AppSettings.shared, sides = settings.liveActivityPill
        return pillWidth.update(sides: sides, width: settings.liveActivityPillWidths[sides], now: now)
    }

    private func observe() {
        let p = PlaybackCoordinator.shared
        typealias Cell = TouchBarLyricsCell
        let playback: [AnyPublisher<Void, Never>] = [
            Cell.signal(p.$allLines), Cell.signal(p.$title), Cell.signal(p.$artist), Cell.signal(p.$displayTitle),
            Cell.signal(p.$displayArtist), Cell.signal(p.$isCurrentTrackAdBreak), Cell.signal(p.$isPlayingNow),
            Cell.signal(p.$anchor), Cell.signal(p.$pausedPositionMs), Cell.signal(p.$currentLyricsOffsetMs),
            Cell.signal(p.$currentDurationMs), Cell.signal(p.$artworkImage), Cell.signal(p.$highResArtworkImage),
        ]
        let s = AppSettings.shared
        let style: [AnyPublisher<Void, Never>] = [
            Cell.signal(s.$liveActivityCardStyle), Cell.signal(s.$liveActivityCardOptions),
            Cell.signal(s.$liveActivityCardLines), Cell.signal(s.$liveActivityPillStyle),
            Cell.signal(s.$liveActivityPillWidths), Cell.signal(s.$liveActivityPillSides),
        ]
        // 只有胶囊里放着音浪时画面才跟这两项有关,别的组合算出来的内容不变、不会多发。
        let motion: [AnyPublisher<Void, Never>] = [
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
                .map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)
                .map { _ in () }.eraseToAnyPublisher(),
        ]
        let screens = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .map { _ in () }.eraseToAnyPublisher()
        observers = [
            Publishers.MergeMany(playback + style + motion + [screens, Cell.signal(ScreenVisibility.shared.changes),
                                             Cell.signal(FullScreenSpaceMonitor.shared.$fullScreenDisplays)])
                .sink { [weak self] in self?.scheduleRefresh() },
        ]
    }

    // MARK: 判断与执行

    /// 几项播放状态常在同一拍里先后变,攒到下一拍一起看;那时回读到的也都是新值。
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    private func refresh() {
        guard isEnabled, !isEnding, !isQuitting else { return }
        let now = Date()
        let p = PlaybackCoordinator.shared
        let trackKey = p.title + "\u{1F}" + p.artist
        let hidden = ScreenVisibility.shared.isHidden
        let covered = Self.isEveryScreenCovered
        var input = LiveActivityPlanner.Input(
            wanted: true, allowed: bridge?.isEnabled ?? true, isPlaying: p.isPlayingNow, isHidden: hidden,
            isCovered: covered, trackKey: trackKey)
        let widthDue = settlePillWidth(now: now)
        syncLayoutBudget(on: planner.halt == nil)
        if planner.needsContent(input) {
            let content = currentContent(p, trackKey: trackKey, now: now, wantsArtwork: input.wantsArtwork)
            input.frame = content.frame
            input.artworkPending = artwork.isPending(for: trackKey)
            input.nextChangeAt = content.nextChangeAt
        }
        let step = planner.step(input, now: now)
        setTimer([step.wakeAt, widthDue].compactMap { $0 }.min())
        perform(step.action, trackKey: trackKey)
        FullScreenSpaceMonitor.shared.setInterested(self, planner.watchesFullScreen(input))
        updateNotice()
    }

    private func perform(_ action: LiveActivityPlanner.Action, trackKey: String) {
        switch action {
        case .none:
            break
        case .start(let frame):
            begin(frame, trackKey: trackKey)
        case .update(let frame):
            guard let bridge, let state = Self.encode(frame) else { return }
            updateCount += 1
            Self.logger.debug("update: \(self.planner.lastChange, privacy: .public) art=\(frame.state.art ?? "none", privacy: .public)")
            bridge.update(state: state, staleAt: frame.staleAt)
        case .end:
            finish {}
        case .replace(let frame):
            finish { [weak self] in
                guard let self, self.isEnabled, !self.isQuitting else { return }
                self.begin(frame, trackKey: trackKey)
            }
        }
    }

    private func begin(_ frame: LiveActivityFrame, trackKey: String) {
        guard let bridge = loadBridge(), let state = Self.encode(frame) else {
            planner.noteStartFailed(trackKey: trackKey)
            return
        }
        // 桥刚加载才知道系统设置里关着:交给下一拍按「不让发」处理,不算失败。
        guard bridge.isEnabled else {
            scheduleRefresh()
            return
        }
        lastError = withVisibleWindow { bridge.start(state: state, staleAt: frame.staleAt) }
        let now = Date()
        if let lastError {
            Self.logger.error("start failed: \(lastError, privacy: .public)")
            planner.noteStartFailed(trackKey: trackKey)
        } else {
            startCount += 1
            Self.logger.info("started")
            planner.noteStarted(frame, trackKey: trackKey, now: now)
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.runningKey)
            scheduleRefresh()
        }
    }

    private func finish(_ done: @escaping () -> Void) {
        guard let bridge else { return done() }
        isEnding = true
        bridge.end { [weak self] in
            guard let self else { return }
            Self.logger.info("ended")
            self.isEnding = false
            UserDefaults.standard.removeObject(forKey: Self.runningKey)
            done()
            self.scheduleRefresh()
        }
    }

    /// 退出前结束那一条,最多等 0.5 秒。没有在显示的返回 false、不调 `completion`。
    func endAtQuit(completion: @escaping () -> Void) -> Bool {
        isQuitting = true
        setTimer(nil)
        FullScreenSpaceMonitor.shared.setInterested(self, false)
        guard let bridge, planner.isActive || isEnding else { return false }
        var finished = false
        let finishOnce = {
            guard !finished else { return }
            finished = true
            completion()
        }
        bridge.end {
            UserDefaults.standard.removeObject(forKey: Self.runningKey)
            finishOnce()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: finishOnce)
        return true
    }

    /// 上次运行没来得及结束的那条接着用,不留两条。正在结束的那条不接:标记要等它结束完才去掉,接过来马上又没了。
    private func adoptLeftover() {
        let defaults = UserDefaults.standard
        guard !isEnding, !planner.isActive, let since = defaults.object(forKey: Self.runningKey) as? Double,
              Self.systemSupports, let bridge = loadBridge() else { return }
        if bridge.adopt() {
            Self.logger.info("adopted")
            planner.noteAdopted(startedAt: Date(timeIntervalSince1970: since))
        } else {
            defaults.removeObject(forKey: Self.runningKey)
        }
    }

    private func setTimer(_ date: Date?) {
        if let wakeTimer, let date, abs(wakeTimer.fireDate.timeIntervalSince(date)) < 0.01 { return }
        wakeTimer?.invalidate()
        wakeTimer = date.map { date in
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.wakeTimer = nil
                    self?.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    private func updateNotice() {
        var value: Notice?
        if isEnabled {
            if bridge?.isEnabled == false {
                value = .systemOff
            } else if planner.halt == .dismissed {
                value = .dismissed
            } else if let lastError, lastError.contains("visibility") {
                value = .needsWindow
            }
        }
        if notice != value { notice = value }
    }

    // MARK: 内容

    private static var isEveryScreenCovered: Bool {
        let full = FullScreenSpaceMonitor.shared.fullScreenDisplays
        guard !full.isEmpty, !NSScreen.screens.isEmpty else { return false }
        return NSScreen.screens.allSatisfy {
            FullScreenSpaces.covers(screenID: ScreenIdentity.id(of: $0), isMainScreen: $0 == NSScreen.screens.first,
                                    fullScreenDisplays: full)
        }
    }

    private static var hasExternalDisplay: Bool {
        NSScreen.screens.contains { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
                .map { CGDisplayIsBuiltin($0) == 0 } ?? false
        }
    }

    private func currentContent(_ p: PlaybackCoordinator, trackKey: String, now: Date,
                                wantsArtwork: Bool) -> (frame: LiveActivityFrame?, nextChangeAt: Date?) {
        let external = Self.hasExternalDisplay
        var source = LiveActivityFrame.Source()
        source.applyStyle(AppSettings.shared, playback: p)
        source.pillWidth = pillWidth.width
        source.waveLayers = waveLayers
        let ahead = LocalPlaybackSource.shared.liveActivityLookahead(cardLines: source.neededCardLines) {
            LiveActivityLead.leadMs(hasExternalDisplay: external, hasWordTiming: $0)
        }
        source.nextText = ahead?.nextText
        source.cardText = ahead?.card
        let running = p.lyricsClockRunning
        source.title = TrackNameDisplay.cleaned(p.displayTitle.isEmpty ? p.title : p.displayTitle)
        source.artist = TrackNameDisplay.cleaned(p.displayArtist)
        source.content = TouchBarLyricsContent.resolve(
            compactLine: ahead?.line, showsPlaceholder: ahead?.isInterlude ?? false,
            title: source.title, artist: source.artist, isAdBreak: p.isCurrentTrackAdBreak)
        source.adText = L10n.t("广告中")
        source.isRunning = running
        source.lyricsMs = p.lyricsTimelineMs(now: now)
        source.positionMs = p.anchor?.extrapolatedPositionMs(now: now) ?? p.pausedPositionMs ?? 0
        source.durationMs = p.currentDurationMs ?? 0
        source.rate = p.anchor?.rate ?? 1
        source.offsetMs = p.currentLyricsOffsetMs
        source.nextChangeInMs = ahead?.nextChangeInMs
        let image = p.highResArtworkImage ?? p.artworkImage
        if wantsArtwork || image == nil {
            artwork.prepare(image, trackKey: trackKey) { [weak self] in self?.scheduleRefresh() }
        }
        source.art = artwork.name(for: trackKey)
        let colors = artwork.colors(for: trackKey)
        source.tint = colors.card
        source.waveTint = colors.wave
        let frame = LiveActivityFrame.make(source, now: now, measure: LineLayoutBudgets.liveActivityWidth,
                                           cardMeasure: { LineLayoutBudgets.liveActivityCardWidth($0, font: $1) })
        let rate = source.rate > 0 ? source.rate : 1
        let next = running ? ahead?.nextChangeInMs.map { now.addingTimeInterval(max(Double($0) / 1000 / rate, 0.02)) } : nil
        return (frame, next)
    }

    /// 音浪叠几层:减弱动态效果时不动,低电量模式少叠两层,约少一半耗电。
    private var waveLayers: Int {
        if let waveOverride { return waveOverride }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return 0 }
        return ProcessInfo.processInfo.isLowPowerModeEnabled ? LiveActivityState.Wave.lowPowerLayers : LiveActivityState.Wave.fullLayers
    }

    private static func encode(_ frame: LiveActivityFrame) -> Data? { try? JSONEncoder().encode(frame.state) }

    // MARK: 桥

    private func loadBridge() -> LiveActivityBridging? {
        if let bridge { return bridge }
        guard !bridgeFailed, Self.systemSupports, Self.componentsPresent,
              let url = Self.bridgeURL, let bundle = Bundle(url: url) else { return nil }
        do {
            try bundle.loadAndReturnError()
        } catch {
            Self.logger.error("bridge load failed: \(error.localizedDescription, privacy: .public)")
            bridgeFailed = true
            return nil
        }
        guard let type = bundle.principalClass as? LiveActivityBridging.Type else {
            Self.logger.error("bridge principal class mismatch")
            bridgeFailed = true
            return nil
        }
        // 要在发起之前同步做完:晚一步就会把刚起来的新扩展也一起结束。
        endOutdatedExtension()
        let bridge = type.init()
        bridge.onEnablement = { [weak self] _ in
            self?.updateNotice()
            self?.scheduleRefresh()
        }
        bridge.onActivityState = { [weak self] state in
            guard let self, state == "dismissed" || state == "ended" else { return }
            Self.logger.info("ended outside: \(state, privacy: .public)")
            UserDefaults.standard.removeObject(forKey: Self.runningKey)
            self.planner.noteEndedOutside(now: Date())
            self.updateNotice()
            self.scheduleRefresh()
        }
        self.bridge = bridge
        return bridge
    }

    private func endOutdatedExtension() {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.buildKey) != build, let path = Self.extensionURL?.path else { return }
        // 没结束干净就不记构建号,下次加载桥再试。
        guard LaunchedProcesses.terminate(under: path) else {
            Self.logger.error("outdated extension still running")
            return
        }
        defaults.set(build, forKey: Self.buildKey)
    }

    /// 系统只让有窗口在显示的 App 发起。悬浮歌词、灵动岛不一定开着,所以每次都放一扇屏幕外的透明小窗,发完就关。
    /// 不给它标识:「开着哪些窗口」的记录按标识认,不该把它算进去。
    private func withVisibleWindow<T>(_ body: () -> T) -> T {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1, height: 1),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.orderFrontRegardless()
        defer { window.close() }
        return body()
    }

    // MARK: 调试

    func perform(debug act: LiveActivityDebug) {
        switch act {
        case .offer(let value):
            UserDefaults.standard.set(value.map { $0 ? "on" : "off" }, forKey: Self.offerOverrideKey)
            isOffered = Self.offered()
        case .enabled(let on): AppSettings.shared.showLiveActivity = on
        case .dismiss:
            planner.noteEndedOutside(now: Date())
            finish {}
            updateNotice()
        case .showAgain: showAgain()
        case .notice(let value): noticeOverride = value
        case .card(let value): AppSettings.shared.liveActivityCardStyle = value
        case .lines(let value): AppSettings.shared.liveActivityCardLines = value
        case .pill(let value): AppSettings.shared.liveActivityPill = value
        case .pillWidth(let value): AppSettings.shared.liveActivityPillWidths[AppSettings.shared.liveActivityPill] = value
        case .wave(let value):
            waveOverride = value
            scheduleRefresh()
        }
    }

    /// 只读:不加载桥、不碰播放状态。`active` / `updates` 只说明交给了系统,画没画出来看 `pillShown`(读不到时是 null)。
    var debugState: [String: Any] {
        let state = planner.lastFrame?.state
        let pill = planner.isActive ? LiveActivityPillProbe.read() : nil
        return ["pillShown": pill.map { !$0.isEmpty } ?? NSNull(), "pillWidths": pill?.map { Double($0.width) } ?? [],
         "offered": isOffered, "enabled": isEnabled, "active": planner.isActive, "halt": planner.halt?.rawValue ?? "",
         "notice": notice?.rawValue ?? "", "bridgeLoaded": bridge != nil, "systemAllows": bridge.map { $0.isEnabled } ?? NSNull(),
         "starts": startCount, "updates": updateCount, "lastChange": planner.lastChange, "timer": wakeTimer.map { $0.fireDate.timeIntervalSinceNow } ?? NSNull(),
         "rows": planner.lastFrame?.state.rows.map(\.text) ?? [], "art": planner.lastFrame?.state.art ?? "",
         "lastError": lastError ?? "", "rate": planner.lastFrame?.state.rate ?? 1, "layoutPill": layoutPill?.name ?? "",
         "card": state?.cardStyle.rawValue ?? "", "cardItems": state?.drawnItems(isStale: false).rawValue ?? 0,
         "pill": state.map { $0.pillSides?.name ?? $0.pillStyle.rawValue } ?? "", "waveLayers": state?.wave?.movingLayers ?? NSNull(),
         "wavePaused": state?.wave?.paused ?? false, "waveSoft": state?.wave?.soft ?? false, "waveTint": state?.wave?.tint ?? NSNull(),
         "pillTextWidth": state?.pillTextWidth ?? 0, "layoutPillWidth": layoutPillWidth,
         "bytes": state.map(LiveActivityPayload.size) ?? 0,
         "full": state?.full?.map(\.text) ?? [], "sub": state?.sub ?? "", "pillSub": state?.pillSub ?? "",
         "before": state?.before ?? [], "after": state?.after ?? [], "tint": state?.tint ?? []]
    }
}

extension LiveActivityFrame.Source {
    /// 设置里选的样式;副行按这首歌实际有没有译文 / 读音换档。
    @MainActor mutating func applyStyle(_ settings: AppSettings, playback: PlaybackCoordinator) {
        card = settings.liveActivityCardStyle
        cardOptions = settings.liveActivityCardOptions[card]
        cardOptions.secondary = playback.shownSecondaryLine(cardOptions.secondary, fallback: LiveActivityCardOptions.secondaryFallback(card))
        cardLines = settings.liveActivityCardLines
        let sides = settings.liveActivityPill
        pillSides = sides.style == nil ? sides : nil
        pill = sides.textStyle
        if pill == .lyricsAndSecondary { pillSecondary = playback.shownSecondaryLine(.translation, fallback: .nextLine) }
    }
}
