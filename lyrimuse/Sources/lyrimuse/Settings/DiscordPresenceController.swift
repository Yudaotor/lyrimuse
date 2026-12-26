import AppKit
import Combine
import LyrimuseCore
import OSLog

private let discordLogger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "discord")

/// Discord「正在听」:把正在放的歌写进 Discord 的状态(资料卡、好友列表)。默认关。
///
/// 规则在 `LyrimuseCore.DiscordPresence`(组 activity、暂停宽限)与 `DiscordPresenceGate`(节流、去重),连接在
/// `DiscordPresenceLink`(后台队列);这里是管道:盯播放协调器和设置,算出此刻该显示什么,经节流交给连接。
/// 只在连上之后发:开关打开时、连接断了时各连一次,之后每 `retryInterval` 试连一次;Discord 刚启动的那一阵每
/// `fastConnectInterval` 连一次。装没装、开没开按 bundle id(`DiscordPresence.desktopBundleIDs`)在后台问,主线程只换上结论
/// (`probeDesktopWaiting`,12 章决策 109)。App 退出时连接随之断开,Discord 自己清掉状态。
@MainActor
final class DiscordPresenceController: ObservableObject {
    static let shared = DiscordPresenceController()

    enum Status: Equatable {
        /// 功能关着。
        case off
        /// 开着,还没连上 Discord:卡在哪一步见 `DiscordPresence.Waiting`。
        case waiting(DiscordPresence.Waiting)
        case connected(user: DiscordUser?)
        /// Discord 拒绝了连接。
        case refused
    }

    @Published private(set) var status: Status = .off {
        didSet {
            if case .waiting(.connecting) = status {
                if connectingSince == nil { connectingSince = Date() }
            } else {
                connectingSince = nil
                if connectingStalled { connectingStalled = false }
            }
        }
    }
    /// Discord 开着,却过了 `stallThreshold` 还没连上(多半没登录):设置页据此提示登录或重开 Discord。
    @Published private(set) var connectingStalled = false
    private var connectingSince: Date?

    /// 没连上时多久再试一次,也是确认连接还在的间隔。
    static let retryInterval: TimeInterval = 30
    /// 换歌后等要联网的那几档封面最多这么久再发:第一份尽量就带上封面,问得慢也不卡住。
    static let coverWait: TimeInterval = 3
    /// 中继上暂时还没有这张(引擎在播放后才传)时,隔多久再问一次中继;最多再问 `relayRechecks` 次。
    static let relayRecheckInterval: TimeInterval = 20
    static let relayRechecks = 3
    /// Discord 刚启动时要过几秒才接受连接:这一阵每隔这么久连一次,连上或过了 `fastConnectWindow` 为止。
    static let fastConnectInterval: TimeInterval = 2
    static let fastConnectWindow: TimeInterval = 60
    /// Discord 开着、过了这么久还没连上,算卡住了。
    static let stallThreshold: TimeInterval = 20
    /// 有一行写当前歌词、正在放有歌词的歌时,按这一句往后第一次会变的时刻再看一次(`nextLyricCheck`),最短隔 `lyricTick`、
    /// 最长隔 `lyricHorizon`;真发出去仍受 `DiscordPresenceGate.minInterval` 限。拖进度、重新对齐经 `$anchor` 叫刷新,
    /// 当场按新位置重排。见 12 章决策 81。
    static let lyricTick: TimeInterval = 0.5
    static let lyricHorizon: TimeInterval = 10
    /// 观感层跟真值对不上(停播宽限、乐观翻转)时隔多久再看一次、最多等多久,见 refresh。实测暂停后锚点先停,
    /// 约 1.9 秒后观感层才翻成暂停。
    static let playStateSettle: TimeInterval = 0.3
    static let playStateSettleLimit: TimeInterval = 3

    private lazy var link = DiscordPresenceLink(
        socketPaths: {
            if DiscordPresenceController.debugSocketsBlocked.withLock({ $0 }) { return [] }
            return DiscordIPC.socketPaths(in: [NSTemporaryDirectory(), ProcessInfo.processInfo.environment["TMPDIR"] ?? ""])
        },
        onStatus: { [weak self] linkStatus in
            Task { @MainActor in self?.linkStatusChanged(linkStatus) }
        },
        log: { message in discordLogger.notice("\(message, privacy: .public)") })
    private var gate = DiscordPresenceGate()
    private var observers: [AnyCancellable] = []
    /// 这一段暂停从什么时候开始;在放时为 nil。预览按它判暂停宽限期。
    private(set) var pausedSince: Date?
    /// 观感层说在放、真值或锚点却已经停了,是从什么时候起的(见 refresh)。
    private var playStateMismatchSince: Date?
    /// 最近一次从暂停变成在放的时刻,见 `DiscordPresence.resumeSettleUntil`。
    private var resumedAt: Date?
    /// 当前播放器归哪个 Discord 应用(`DiscordPresence.applicationID(forBundleID:webPlatformID:)`);连接、重连都按它。
    private var applicationID = DiscordPresence.applicationID
    /// 关掉一次加一,之前发出去的回执晚到时认得出来、不再算数。
    private var generation = 0
    /// 最近一份交给 Discord 的(`wanted`)和它实际显示的(`shown`:原样收下的、被拒后补发的精简版,或者都被拒、清掉了的 nil)。
    /// 节流判重认交出去的那份(不然被拒的那份每 4 秒重发一次),预览照实际显示的画。没连上、连接断了为 nil。
    private var delivered: (wanted: DiscordActivity?, shown: DiscordActivity?)?
    private var wakeTask: Task<Void, Never>?
    /// 当前这首的封面有到点要做的事(没问成的到点重查、中继上还没有的到点再问)时,到点叫一次刷新(`scheduleCoverWake`)。
    private var coverWakeTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var fastConnectTask: Task<Void, Never>?
    private var extras: TrackExtras?
    /// 这首的歌词按句的起止(`DiscordLyricLine.spans`),歌词、间奏、整首时长没变就不重算。
    private var lyricSpans: (key: String, spans: [DiscordLyricLine.Span])?
    /// 要联网那几档封面的查询,按这首记住,一首只跑一次(见 `PresenceCover`)。
    private var coverLookups: [String: CoverLookup] = [:]
    /// 「暂时隐藏」到这个时刻(`hide(minutes:)`);没在隐藏时为 nil。记在 `hiddenUntilKey` 里,App 重启后接着隐藏。
    /// 见 12 章决策 43。
    @Published private(set) var hiddenUntil: Date?
    private var unhideTask: Task<Void, Never>?
    static let hiddenUntilKey = "np:discordHiddenUntil"
    /// 测试期开关的租约(`ScrobbleHold`):启动时在后台读一次,之后由 `debug/scrobble-hold` 改完送进来(`scrobbleHoldChanged`)。
    /// 测试播放(租约开着、或歌手在测试曲名单里)不显示,按曲目棘轮(`testHold`),见 12 章决策 99。
    private var holdLeases: [ScrobbleHold.Lease] = []
    private var holdLeasesKnown = false
    private var testHold = ScrobbleHold.TrackGate(
        parked: ScrobbleHold.ParkedTracks(json: UserDefaults.standard.string(forKey: DiscordPresenceController.parkedTestTracksKey)))
    /// 停着的测试曲(`testHold.parked`),App 重启后接着认。
    static let parkedTestTracksKey = "np:discordParkedTestTracks"
    /// Discord 桌面版装没装、开没开,最近一次在后台问到的结论;还没问回来为 nil。
    private var desktopWaitingKnown: DiscordPresence.Waiting?
    /// 每派一次后台查询、每在主线程上直接定一次「卡在哪一步」都加一;查询回来时号变了就丢掉,不拿旧结论盖掉后来的。
    private var desktopWaitingRevision = 0
    /// `debug/discord-desktop`:后台问完之后答案换成这一档、问之前先等这么久;nil = 照真的。
    private var debugDesktop: (waiting: DiscordPresence.Waiting, delayMs: Int)?
    /// `debug/discord-desktop` 开着时为真:连接只拿到空的套接字列表,不连用户的 Discord。在连接的队列上读。
    nonisolated private static let debugSocketsBlocked = OSAllocatedUnfairLock(initialState: false)

    func start() {
        guard observers.isEmpty else { return }
        let stored = UserDefaults.standard.double(forKey: Self.hiddenUntilKey)
        setHidden(until: stored > 0 ? Date(timeIntervalSince1970: stored) : nil)
        let holdURL = LyrimusePaths.configFile(ScrobbleHold.fileName)
        Task.detached(priority: .utility) { [weak self] in
            let leases = ScrobbleHold.leases(from: FileIO.read(holdURL))
            await MainActor.run {
                guard let self, !self.holdLeasesKnown else { return }
                self.scrobbleHoldChanged(leases)
            }
        }
        let playback = PlaybackCoordinator.shared
        let source = LocalPlaybackSource.shared
        let settings = AppSettings.shared
        // 暂停的时刻不防抖,宽限从真暂停那一刻算。
        observers.append(playback.$isPlayingSmoothed.removeDuplicates().sink { [weak self] playing in
            guard let self else { return }
            if playing, self.pausedSince != nil { self.resumedAt = Date() }
            self.pausedSince = playing ? nil : Date()
        })
        // 换歌时歌名、歌手、专辑先后各发一次,攒一下再算。
        let changes: [AnyPublisher<Void, Never>] = [
            signal(playback.$title), signal(playback.$artist), signal(playback.$displayArtist),
            signal(playback.$displayAlbum), signal(playback.$isPlayingSmoothed), signal(playback.$anchor),
            signal(playback.$isCurrentTrackAdBreak), signal(playback.$isRadioTalkBreak),
            signal(source.$isCurrentTrackSpokenAudio),
            signal(source.$spotifyArtworkURL), signal(source.$webPageArtworkURL), signal(source.$webPageVideoFrameURL),
            signal(source.$enrichContentVersion),
            signal(ConfigStore.shared.$stateRelayURL),
            signal(settings.$discordPresenceEnabled), signal(settings.$discordStatusDisplay),
            signal(settings.$discordListeningName),
            signal(settings.$discordKeepWhenPaused), signal(settings.$discordExcludedBundles),
            signal(settings.$discordBadge), signal(settings.$discordLine1),
            signal(settings.$discordButtonListen), signal(settings.$discordButtonGetLyrimuse),
            signal(settings.$discordCustomButtonEnabled), signal(settings.$discordCustomButtonLabel),
            signal(settings.$discordCustomButtonURL),
            signal(settings.$discordHideSongInfo), signal(settings.$discordShowProgress),
            signal(settings.$discordLine2), signal(settings.$discordLine3),
            signal(settings.$discordLabelArtistAlbum),
            signal(playback.$allLines), signal(playback.$lyricsGapMarkers),
            // Aeri 和旧版 ytm-rs 各有一个应用:装着的版本变了要换过去。通知在后台线程上发,先回主队列。
            signal(NotificationCenter.default.publisher(for: YtmRsEdition.didChange).receive(on: DispatchQueue.main)),
        ]
        // 去抖挂主队列、别挂 RunLoop.main:菜单开着时它不走,换歌后的状态要等菜单关了才更新(见 01 章决策 11)。
        observers.append(Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .filter(Self.isDiscordDesktop)
            .sink { [weak self] _ in self?.discordLaunched() })
        observers.append(workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .filter(Self.isDiscordDesktop)
            .sink { [weak self] _ in self?.discordTerminated() })
        refresh()
    }

    /// 测试期开关的租约表改了(`debug/scrobble-hold` 写完调这里):按新的租约重算一次。
    func scrobbleHoldChanged(_ leases: [ScrobbleHold.Lease]) {
        holdLeases = leases
        holdLeasesKnown = true
        if !observers.isEmpty { refresh() }
    }

    /// 放掉 `bundle` 那个播放器停着的测试曲(`debug/scrobble-hold-parked?drop=`),改了就存、重算一次。原来没记返回 false。
    @discardableResult
    func dropParkedTestTrack(bundle: String) -> Bool {
        guard testHold.dropParked(bundle: bundle) else { return false }
        UserDefaults.standard.set(testHold.parked.json, forKey: Self.parkedTestTracksKey)
        if !observers.isEmpty { refresh() }
        return true
    }

    private func signal<P: Publisher>(_ publisher: P) -> AnyPublisher<Void, Never> where P.Failure == Never {
        publisher.map { _ in () }.eraseToAnyPublisher()
    }

    private func refresh() {
        // 模拟播放(本机验证,`PlaybackSimulation`)期间保持原来那份,不把模拟的歌发出去。
        guard !PlaybackSimulation.isActive else { return }
        wakeTask?.cancel()
        wakeTask = nil
        let settings = AppSettings.shared
        guard settings.discordPresenceEnabled else {
            turnOff()
            return
        }
        let now = Date()
        if let hiddenUntil, now >= hiddenUntil {
            discordLogger.notice("hide ended on refresh, \(Int(now.timeIntervalSince(hiddenUntil)), privacy: .public)s late")
            setHidden(until: nil)
        }
        // 刚从暂停恢复:先等一下,这期间换了歌就不会把上一首发成在听(见 DiscordPresence.resumeSettleUntil)。
        if let until = DiscordPresence.resumeSettleUntil(resumedAt: resumedAt, now: now) {
            wake(at: until)
            return
        }
        // 观感层还说在放、播放器已经停了:暂停时锚点先变成不走、真值随后才翻,观感层再晚 0.25 秒(停播宽限);刚点了播放、
        // 乐观翻成在放也一样。这时按「在放」组卡片,发出去的是一份没有进度条的在放卡,原样保留的那 10 秒就破了
        // (12 章决策 88)。保持上一份等它们对上,最多等 playStateSettleLimit(锚点不走也可能是缓冲卡住,不能一直等)。
        let playback = PlaybackCoordinator.shared
        if playback.isPlayingSmoothed, !playback.isPlayingNow || playback.anchor?.rate == 0 {
            let since = playStateMismatchSince ?? now
            playStateMismatchSince = since
            if now.timeIntervalSince(since) < Self.playStateSettleLimit {
                wake(at: now.addingTimeInterval(Self.playStateSettle))
                return
            }
        } else {
            playStateMismatchSince = nil
        }
        // QQ、酷狗这一首是不是有声节目还没判出来:保持上一份,结论到了(或到点)再看。
        if let until = LocalPlaybackSource.shared.spokenAudioPendingUntil(now: now) {
            wake(at: until)
            return
        }
        // 隐藏着时不组曲目,也就不去查封面。
        let track = hiddenUntil == nil ? currentTrack(now: now) : nil
        if status == .off {
            enterWaiting()
            link.connectIfNeeded(clientID: applicationID)
        }
        startRetryLoop()
        if track != nil {
            scheduleCoverWake(now: now)
        } else {
            coverWakeTask?.cancel()
            coverWakeTask = nil
        }
        if track != nil, let until = coverPendingUntil(now: now) {
            wake(at: until)
            return
        }
        let intent = DiscordPresence.intent(track: track, pausedSince: pausedSince,
                                            statusLine: settings.discordStatusDisplay,
                                            listeningName: settings.discordListeningName,
                                            keepWhenPaused: settings.discordKeepWhenPaused,
                                            badge: settings.discordBadge,
                                            pausedNameFormat: L10n.t("%@（已暂停）"),
                                            layout: presenceLayout(),
                                            hiddenUntil: hiddenUntil, now: now)
        switch gate.decide(intent, now: now) {
        case .none:
            break
        case .wait(let until):
            wake(at: until)
        case .send(let activity):
            // 没连上不发:连接由开关、断线和重试那一拍负责,连上时会再算一遍。
            guard case .connected = status else { return }
            gate.didSend(activity, at: now)
            discordLogger.debug("presence \(activity == nil ? "clear" : "show", privacy: .public)")
            let sentGeneration = generation
            link.send(activity) { [weak self] delivery in
                Task { @MainActor in self?.sendFinished(delivery, wanted: activity, generation: sentGeneration) }
            }
        }
        // 歌词跟着时间走,没有别的信号会叫刷新:正在放有歌词的歌时自己排到下一次换句再看。
        if wakeTask == nil, track != nil, followsLyrics, case .connected = status {
            wake(at: now.addingTimeInterval(nextLyricCheck(now: now)))
        }
    }

    /// 离当前这句(`currentLyric` 的挑法)按歌词时间轴第一次会变还有几秒,夹在 `lyricTick`…`lyricHorizon`;倍速时按速率折成墙钟。
    private func nextLyricCheck(now: Date) -> TimeInterval {
        let playback = PlaybackCoordinator.shared
        let deltaMs = DiscordLyricLine.nextChangeMs(currentLyricSpans(), atMs: lyricCheckMs(now: now),
                                                    windowMs: Int(DiscordPresenceGate.minInterval * 1000),
                                                    horizonMs: Int(Self.lyricHorizon * 1000))
        let rate = max(playback.anchor?.rate ?? 1, 0.25)
        let seconds = Double(deltaMs ?? Int(Self.lyricHorizon * 1000)) / 1000 / rate
        return min(max(seconds, Self.lyricTick), Self.lyricHorizon)
    }

    /// 有一行写当前歌词、没选「不显示是哪首歌」(`Layout.followsLyrics`)、在放、这首有歌词。
    private var followsLyrics: Bool {
        presenceLayout().followsLyrics && PlaybackCoordinator.shared.isPlayingSmoothed && !currentLyricSpans().isEmpty
    }

    /// 资料卡上的字怎么排、哪些不显示(`DiscordPresence.Layout`),按设置组。前缀跟界面语言走。预览也用它。
    func presenceLayout() -> DiscordPresence.Layout {
        let settings = AppSettings.shared
        return DiscordPresence.Layout(
            hidesSong: settings.discordHideSongInfo,
            first: settings.discordLine1,
            second: settings.discordLine2,
            third: settings.discordLine3,
            showsProgress: settings.discordShowProgress,
            artistFormat: settings.discordLabelArtistAlbum ? L10n.t("演唱：%@") : nil,
            albumFormat: settings.discordLabelArtistAlbum ? L10n.t("专辑：%@") : nil)
    }

    /// Discord 上现在挂着的那一份:连着时最近一次交给 Discord 的,被拒过的按它实际显示的(补发的精简版;都被拒、清掉了为 nil);
    /// 清空过、这条连接上还没发过、没连上为 nil。预览在暂停宽限期里画它:那段时间 Discord 上还是暂停前发出去的那份。
    var sentActivity: DiscordActivity? {
        guard case .connected = status, case .some(let sent) = gate.lastSent else { return nil }
        if let delivered, DiscordPresenceGate.sameContent(delivered.wanted, sent) { return delivered.shown }
        return sent
    }

    /// 这一份交给 Discord 时被拒过:返回它实际显示的那份(补发的精简版;都被拒、清掉了是 `.some(nil)`)。没被拒、或者最近
    /// 交出去的不是这一份时为 nil,照它本身画。预览用。
    func shownOnDiscord(insteadOf activity: DiscordActivity) -> DiscordActivity?? {
        guard case .connected = status, let delivered, delivered.shown != delivered.wanted,
              DiscordPresenceGate.sameContent(delivered.wanted, activity) else { return nil }
        return .some(delivered.shown)
    }

    /// 连接层回报这一份的结局。被拒过的记下实际显示的那份;断了的忘掉上次发的,连上后重发。
    private func sendFinished(_ delivery: DiscordPresenceLink.Delivery, wanted: DiscordActivity?,
                              generation sentGeneration: Int) {
        guard sentGeneration == generation else { return }
        switch delivery {
        case .shown(let shown):
            delivered = (wanted, shown)
            if shown != wanted {
                discordLogger.notice("presence refused, Discord shows \(shown == nil ? "nothing" : "the plain version", privacy: .public)")
            }
        case .lost:
            delivered = nil
            gate.forget()
        }
    }

    private func linkStatusChanged(_ linkStatus: DiscordPresenceLink.Status) {
        guard AppSettings.shared.discordPresenceEnabled else { return }
        let wasConnected: Bool
        if case .connected = status { wasConnected = true } else { wasConnected = false }
        switch linkStatus {
        case .connected(let user):
            fastConnectTask?.cancel()
            fastConnectTask = nil
            status = .connected(user: user)
            // 连上之后才去查要联网的那几档封面(没连上查了也用不上),这一首重算一遍。
            refresh()
        case .disconnected:
            gate.forget()
            delivered = nil
            enterWaiting()
            // 连着的时候断了(Discord 退出或重启):马上重连一次,重启的话不用等下一拍。
            if wasConnected { link.connectIfNeeded(clientID: applicationID) }
        case .rejected:
            gate.forget()
            delivered = nil
            status = .refused
        }
    }

    private func turnOff() {
        retryTask?.cancel()
        retryTask = nil
        fastConnectTask?.cancel()
        fastConnectTask = nil
        wakeTask?.cancel()
        wakeTask = nil
        coverWakeTask?.cancel()
        coverWakeTask = nil
        guard status != .off else { return }
        generation += 1
        link.disconnect(clearing: true)
        gate = DiscordPresenceGate()
        delivered = nil
        status = .off
    }

    private func wake(at date: Date) {
        let delay = max(0, date.timeIntervalSinceNow) + 0.05
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func startRetryLoop() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.retryInterval))
                guard !Task.isCancelled else { return }
                self?.retryTick()
            }
        }
    }

    private func retryTick() {
        link.check()
        link.connectIfNeeded(clientID: applicationID)
        // 装上、打开、退出 Discord 不一定都有通知(从别处直接运行的副本就没有),每一拍顺手对一下。
        if case .waiting = status { probeDesktopWaiting() }
        markStalledIfDue()
        refresh()
    }

    // MARK: - 暂时隐藏

    /// 从现在起 `minutes` 分钟内 Discord 上不显示,到点自己恢复。
    func hide(minutes: Int) {
        discordLogger.notice("hide for \(minutes, privacy: .public) min")
        setHidden(until: Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60)))
        refresh()
    }

    /// 提前恢复显示。
    func unhide() {
        guard hiddenUntil != nil else { return }
        setHidden(until: nil)
        refresh()
    }

    /// 改隐藏到几点、记下来,到点那一拍恢复。已经过了的当没在隐藏。
    private func setHidden(until: Date?) {
        unhideTask?.cancel()
        unhideTask = nil
        guard let until, until > Date() else {
            if hiddenUntil != nil { hiddenUntil = nil }
            UserDefaults.standard.removeObject(forKey: Self.hiddenUntilKey)
            return
        }
        hiddenUntil = until
        UserDefaults.standard.set(until.timeIntervalSince1970, forKey: Self.hiddenUntilKey)
        unhideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)), tolerance: .seconds(1))
            guard !Task.isCancelled else { return }
            discordLogger.notice("hide ended")
            self?.unhide()
        }
    }

    /// 「几点恢复」:跟界面语言走的时刻(22:13、10:13 PM)。
    static func restoreTimeText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))
    }

    /// 隐藏时长的写法(15 分钟、1 小时),跟界面语言走。
    static func hideDurationText(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(L10n.locale))
    }

    // MARK: - Discord 桌面版

    /// 「打开 Discord」:打开装了的那个 Discord 桌面版,之后那一阵勤快点连。
    func openDiscord() {
        guard let url = desktopAppURL() else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { discordLogger.error("open Discord failed: \(error.localizedDescription, privacy: .public)") }
        }
        startFastConnect()
    }

    /// 「重新连接」:Discord 开着却一直连不上时,马上再连一轮,卡住的提示先收起来。
    func reconnectNow() {
        guard case .waiting(.connecting) = status else { return }
        connectingSince = Date()
        connectingStalled = false
        link.connectIfNeeded(clientID: applicationID)
        startFastConnect()
    }

    private func discordLaunched() {
        guard AppSettings.shared.discordPresenceEnabled else { return }
        desktopWaitingRevision += 1
        desktopWaitingKnown = .connecting
        if case .waiting = status { status = .waiting(.connecting) }
        startFastConnect()
    }

    /// Discord 退出了:马上确认连接还在不在(断了会经 `linkStatusChanged` 报上来),没连着的直接改成「没打开」。
    private func discordTerminated() {
        guard AppSettings.shared.discordPresenceEnabled else { return }
        fastConnectTask?.cancel()
        fastConnectTask = nil
        link.check()
        if case .waiting = status { probeDesktopWaiting() }
    }

    private func startFastConnect() {
        fastConnectTask?.cancel()
        fastConnectTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(Self.fastConnectWindow)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(for: .seconds(Self.fastConnectInterval))
                guard !Task.isCancelled, let self, AppSettings.shared.discordPresenceEnabled else { return }
                if case .connected = self.status { return }
                self.link.connectIfNeeded(clientID: self.applicationID)
                self.markStalledIfDue()
            }
        }
    }

    private func markStalledIfDue() {
        guard !connectingStalled, let since = connectingSince,
              Date().timeIntervalSince(since) >= Self.stallThreshold else { return }
        connectingStalled = true
    }

    private func desktopAppURL() -> URL? {
        DiscordPresence.desktopBundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// 变成「没连上」:先按上一次问到的结论显示(还没问过当作没打开),再去后台问一次。
    private func enterWaiting() {
        status = .waiting(desktopWaitingKnown ?? .notRunning)
        probeDesktopWaiting()
    }

    /// 在后台问 Discord 桌面版装没装、开没开。别在主线程上问:LaunchServices 按 bundle id 找 App 会在主线程上等
    /// 30 秒以上,这一问每 `retryInterval` 一次、Discord 没开期间一直在问。
    private func probeDesktopWaiting() {
        desktopWaitingRevision += 1
        let revision = desktopWaitingRevision
        let debug = debugDesktop
        Task.detached(priority: .utility) { [weak self] in
            if let debug, debug.delayMs > 0 { try? await Task.sleep(nanoseconds: UInt64(debug.delayMs) * 1_000_000) }
            let waiting = Self.desktopWaiting()
            let answer = debug?.waiting ?? waiting
            await MainActor.run { self?.desktopWaitingProbed(answer, revision: revision) }
        }
    }

    /// `debug/discord-desktop`:换上 / 撤掉桌面版的假答案。换上时先断开(连着的话清掉 Discord 上的状态),撤掉时按真的再问一次、再连。
    func setDebugDesktop(_ waiting: DiscordPresence.Waiting?, delayMs: Int) {
        debugDesktop = waiting.map { ($0, delayMs) }
        Self.debugSocketsBlocked.withLock { $0 = waiting != nil }
        discordLogger.notice("debug desktop as=\(waiting.map { String(describing: $0) } ?? "off", privacy: .public) delayMs=\(delayMs, privacy: .public)")
        guard AppSettings.shared.discordPresenceEnabled else { return }
        if waiting != nil, case .connected = status {
            link.disconnect(clearing: true)
            return
        }
        if case .waiting = status { probeDesktopWaiting() }
        if waiting == nil { link.connectIfNeeded(clientID: applicationID) }
    }

    /// `debug/state` 的 `discord`:连接状态、最近一次问到的桌面版结论和代次、调试覆盖。
    var debugState: [String: Any] {
        let statusText: String
        switch status {
        case .off: statusText = "off"
        case .waiting(let waiting): statusText = "waiting:\(waiting)"
        case .connected: statusText = "connected"
        case .refused: statusText = "refused"
        }
        return ["status": statusText,
                "stalled": connectingStalled,
                "known": desktopWaitingKnown.map { String(describing: $0) as Any } ?? NSNull(),
                "revision": desktopWaitingRevision,
                "debug": debugDesktop.map { ["as": String(describing: $0.waiting), "delayMs": $0.delayMs] as [String: Any] as Any } ?? NSNull()]
    }

    /// 后台问回来:期间没有更新的结论才记下;还在「没连上」时换上。
    private func desktopWaitingProbed(_ waiting: DiscordPresence.Waiting, revision: Int) {
        guard revision == desktopWaitingRevision else { return }
        desktopWaitingKnown = waiting
        guard case .waiting(let shown) = status, shown != waiting else { return }
        status = .waiting(waiting)
    }

    nonisolated private static func desktopWaiting() -> DiscordPresence.Waiting {
        let table = PlayerProcess.ProcessTable()
        let running = DiscordPresence.desktopBundleIDs.contains { PlayerProcess.isRunning(bundleID: $0, table: table) }
        let installed = running
            || DiscordPresence.desktopBundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        return DiscordPresence.waiting(installed: installed, running: running)
    }

    /// 每个 App 起停都过一遍:bundle id 从通知自带的字段读(`WorkspaceAppNote`),不读 `NSRunningApplication` 的属性。
    nonisolated private static func isDiscordDesktop(_ notification: Notification) -> Bool {
        WorkspaceAppNote.bundleID(notification).map(DiscordPresence.desktopBundleIDs.contains) ?? false
    }

    // MARK: - 此刻的曲目

    private func currentTrack(now: Date) -> DiscordPresence.Track? {
        guard let track = makeTrack(now: now, lookingUp: true) else { return nil }
        applicationID = track.applicationID
        return track
    }

    /// Discord 页预览用:此刻会发的那一首。不发起封面查询,也不改连接用的应用。
    func previewTrack(now: Date) -> DiscordPresence.Track? {
        makeTrack(now: now, lookingUp: false)
    }

    private func makeTrack(now: Date, lookingUp: Bool) -> DiscordPresence.Track? {
        let playback = PlaybackCoordinator.shared
        // QQ 音乐、酷狗、酷我、波点的有声节目不显示成在听歌(见 LocalPlaybackSource.isCurrentTrackSpokenAudio)。
        guard !playback.title.isEmpty, !playback.isCurrentTrackAdBreak, !playback.isRadioTalkBreak,
              !LocalPlaybackSource.shared.isCurrentTrackSpokenAudio else { return nil }
        // 测试播放不显示,判定跟引擎挡打卡、中继的同一套(12 章决策 98、99)。
        let reported = LocalPlaybackSource.shared.lastResolvedBundleID
        let wasHeld = testHold.heldTrack
        let parkedBefore = testHold.parked
        let held = testHold.isHeld(track: "\(playback.title)\u{1F}\(playback.artist)\u{1F}\(playback.album)", bundle: reported ?? "",
                                   artist: playback.artist, title: playback.title, playing: playback.isPlayingNow,
                                   leases: holdLeases, now: now)
        if testHold.parked != parkedBefore {
            UserDefaults.standard.set(testHold.parked.json, forKey: Self.parkedTestTracksKey)
        }
        if held {
            if wasHeld != testHold.heldTrack {
                discordLogger.notice("presence held for test: \(playback.artist, privacy: .public) - \(playback.title, privacy: .public)")
            }
            return nil
        }
        let host = BrowserPositionProbe.probeTargetBundleID(forReported: reported)
        // 名单里可能是宿主,也可能是报上来的那个(直接信任过媒体进程、网页应用时芯片用的就是它),同引擎的 bundleInExclusion。
        let excluded = AppSettings.shared.discordExcludedBundles
        if let host, excluded.contains(host) || reported.map(excluded.contains) == true { return nil }
        let extras = trackExtras(reportedBundleID: reported)
        let anchor = playback.anchor
        let applicationID = DiscordPresence.applicationID(forBundleID: reported, webPlatformID: playback.resolvedWebPlatformID)
        let player = playerName(host: host)
        return DiscordPresence.Track(
            title: playback.title, artist: playback.displayArtist, album: playback.displayAlbum,
            playerName: player,
            coverURL: coverURL(for: extras, now: now, lookingUp: lookingUp), songURL: extras.songURL,
            // Apple Music 的歌手页缓存里没有,用按曲目 ID 查封面时顺带拿到的那个。
            artistURL: extras.artistURL ?? coverLookups[extras.coverKey]?.hit?.artistPage,
            positionMs: anchor.flatMap { $0.rate > 0 ? $0.extrapolatedPositionMs(now: now) : nil },
            durationMs: ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: playback.currentDurationMs),
            applicationID: applicationID,
            lyric: currentLyric(now: now),
            buttons: presenceButtons(songURL: extras.songURL, applicationID: applicationID, playerName: player))
    }

    // MARK: - 歌词与按钮

    /// 此刻要显示的那句:有一行写当前歌词、在放时,从歌词时间轴上的此刻起挑 `DiscordPresenceGate.minInterval` 这一段里
    /// 唱得最久的那句(`DiscordLyricLine.pick`)。间奏里、唱完了、没歌词为 nil。
    private func currentLyric(now: Date) -> String? {
        let playback = PlaybackCoordinator.shared
        guard presenceLayout().followsLyrics, playback.isPlayingSmoothed else { return nil }
        let spans = currentLyricSpans()
        guard !spans.isEmpty else { return nil }
        return DiscordLyricLine.pick(spans, atMs: lyricCheckMs(now: now),
                                     windowMs: Int(DiscordPresenceGate.minInterval * 1000))
    }

    /// 挑句子用的歌词时间轴时刻。离整首结束不到一个发送间隔时停在那一刻:之后歌词那一行再变也来不及让人看到,
    /// 却会占掉下一首的发送名额,下一首晚几秒才上 Discord(12 章决策 88)。
    private func lyricCheckMs(now: Date) -> Int {
        let playback = PlaybackCoordinator.shared
        let at = playback.lyricsTimelineMs(now: now)
        guard let duration = playback.currentDurationMs else { return at }
        return min(at, duration - Int(DiscordPresenceGate.minInterval * 1000))
    }

    private func currentLyricSpans() -> [DiscordLyricLine.Span] {
        let playback = PlaybackCoordinator.shared
        // 要署名的歌词不送:资料卡是公开的,又放不下带链接的署名(14 章决策 366)。
        guard playback.currentLyricsCredit?.isShown != true else { return [] }
        let lines = playback.allLines
        let gaps = playback.lyricsGapMarkers
        // 拆成几段、写明类型:一整个数组字面量连着几个 `??`,CI 的编译器会在限时内推不出类型而报错。
        let lastGap: String = gaps.last.map { "\($0.index):\($0.startMs)" } ?? ""
        let duration: String = playback.currentDurationMs.map { String($0) } ?? ""
        let parts: [String] = [lines.first?.id ?? "", lines.last?.id ?? "", String(lines.count), String(gaps.count), lastGap, duration]
        let key = parts.joined(separator: "|")
        if let lyricSpans, lyricSpans.key == key { return lyricSpans.spans }
        var gapStarts: [Int: Int] = [:]
        for gap in gaps where gap.index >= 0 { gapStarts[gap.index] = gap.startMs }
        let spans = DiscordLyricLine.spans(starts: lines.map(\.timeMs), texts: lines.map { $0.line.plainText ?? "" },
                                           gapStarts: gapStarts, trackDurationMs: playback.currentDurationMs,
                                           lastSungEndMs: lines.last?.line.words?.last.map { $0.startMs + $0.durationMs })
        lyricSpans = (key, spans)
        return spans
    }

    /// 资料卡底下的按钮(`DiscordPresence.buttons`)。「在 XX 上收听」写的名字跟「正在听」后面那个一样(`playerName`,
    /// Kaset 已经写成 YouTube Music);没有时用那个播放器应用的注册名,归 Lyrimuse 那个应用的不出这个按钮。预览的示例那份也用它。
    func presenceButtons(songURL: URL?, applicationID: String, playerName: String?) -> [DiscordActivity.Button]? {
        let settings = AppSettings.shared
        let application = DiscordPresence.application(forApplicationID: applicationID)
        let service = playerName ?? (application == .lyrimuse ? nil : application.registeredName)
        return DiscordPresence.buttons(
            custom: settings.discordCustomButtonEnabled
                ? (settings.discordCustomButtonLabel, settings.discordCustomButtonURL) : nil,
            listen: settings.discordButtonListen && service != nil,
            listenLabel: String(format: L10n.t("在 %@ 上收听"), service ?? ""),
            songURL: songURL,
            getLyrimuse: settings.discordButtonGetLyrimuse,
            getLyrimuseLabel: L10n.t("获取 Lyrimuse"))
    }

    /// 「正在听」后面的名字(`DiscordPresence.listeningName`):认得出的播放器、网页平台用界面上那个名字,信任列表里的 App
    /// 用存下的名字。
    private func playerName(host: String?) -> String? {
        let displayName: String? = {
            if let name = PlaybackCoordinator.shared.resolvedPlayerDisplayName { return name }
            guard let host else { return nil }
            if let stored = FeatureSettingsStore.shared.trustedPlayers[host], !stored.isEmpty { return stored }
            return FeatureSettingsStore.appDisplayName(forBundleID: host)
        }()
        return DiscordPresence.listeningName(bundleID: host, displayName: displayName)
    }

    // MARK: - 封面

    /// 这首的链接和不用联网的那几档封面(见 `PresenceCover` 的分档)。按这首的身份、缓存版本、播放器给的地址记一份,
    /// 别每次刷新都查缓存。
    private struct TrackExtras {
        let key: String
        let songURL: URL?
        let artistURL: URL?
        /// 第 1 档:当前播放器自己给的封面地址。
        let ownCover: URL?
        /// 第 4 档:设备封面在网上的同一张图、同一首在别的播放器记下的、缓存里认专辑的封面。
        let localCover: URL?
        /// 要联网的那几档;第 1 档有了、或者没有一样能查时为 nil。
        let coverRequest: PresenceCover.Request?
        /// 第 6 档:放的是视频(Kaset、YouTube Music 网页版)、没有专辑图时这支视频的截图;第 1 档有了为 nil。
        let videoFrame: URL?
        /// 这首在 `coverLookups` 里的键。
        let coverKey: String
    }

    private func trackExtras(reportedBundleID: String?) -> TrackExtras {
        let source = LocalPlaybackSource.shared
        let webPlatform = PlaybackCoordinator.shared.resolvedWebPlatformID
        let kasetCover = source.kasetArtworkURL
        let kasetVideo = source.kasetVideoID
        let videoFrame = source.kasetVideoFrameURL ?? source.webPageVideoFrameURL
        let appleTrackID = source.appleCatalogTrackID
        let relayBase = ConfigStore.shared.stateRelayURL
        // 洛雪开放 API 开着时推来的封面地址(没进列表的歌也有),换成 Discord 认的 https;占位专辑名下的不给(见 ownCoverURL)。
        let lxCover = reportedBundleID == PlaybackPlayer.lxMusic.bundleIdentifier
            ? LXMusicOpenAPI.shared.currentState()
                .flatMap { LXMusicOpenAPI.describes($0, title: source.title, artist: source.artist) ? LXMusicOpenAPI.ownCoverURL($0) : nil }
            : nil
        let key = [reportedBundleID ?? "", webPlatform ?? "", source.artist, source.title, source.album,
                   source.enrichContentVersion?.description ?? "",
                   source.spotifyArtworkURL?.absoluteString ?? "", kasetCover?.absoluteString ?? "", kasetVideo ?? "",
                   source.webPageArtworkURL?.absoluteString ?? "", videoFrame?.absoluteString ?? "",
                   appleTrackID.map { String($0) } ?? "", relayBase, lxCover?.absoluteString ?? ""]
            .joined(separator: "\n")
        if let extras, extras.key == key { return extras }
        let links = EnrichCacheReader.platformLinks(artist: source.artist, title: source.title, album: source.album)
        let song = links?.songWebLink(forPlayerBundleID: reportedBundleID, webPlatformID: webPlatform)
            ?? kasetVideo.flatMap { PlatformLinks.youtubeMusicWatchURL("https://music.youtube.com/watch?v=" + $0) }
        let playerCovers = EnrichCacheReader.playerCoverURLs(artist: source.artist, title: source.title, album: source.album)
        let own = source.spotifyArtworkURL ?? kasetCover ?? source.webPageArtworkURL ?? lxCover
            ?? reportedBundleID.flatMap { playerCovers[$0] }
        // 缓存里的 cover_url 常是设备直送、存在本机的文件:不是 https 的不直接用,只拿来换中继上的地址;自定义歌词来源交的不用。
        let cached = EnrichCacheReader.albumMatchedCoverURL(artist: source.artist, title: source.title, album: source.album)
        let otherPlayer = playerCovers.filter { $0.key != reportedBundleID }.sorted { $0.key < $1.key }.first?.value
        // 设备封面在网上的同一张图排最前:引擎核对过它跟缓存里这张设备封面是同一张图,没配中继也用得上。
        let publicCopy = EnrichCacheReader.publicCoverURL(artist: source.artist, title: source.title, album: source.album)
        let local = publicCopy ?? otherPlayer ?? PresenceCover.cachedCover(cached)
        var request: PresenceCover.Request?
        if own == nil {
            let region = Locale.current.region?.identifier
            let albumRef = EnrichCacheReader.appleAlbumRef(artist: source.artist, title: source.title, album: source.album)
            let displayArtist = PlaybackCoordinator.shared.displayArtist
            let candidate = PresenceCover.Request(
                relayURL: RelayArtwork.publicURL(relayBase: relayBase, coverURL: cached),
                appleTrackID: appleTrackID, trackStorefronts: PresenceCover.trackStorefronts(region: region),
                albumRef: albumRef,
                albumStorefronts: AlbumEditorialNotes.storefronts(region: region, linkStorefront: albumRef?.storefront),
                artist: displayArtist.isEmpty ? source.artist : displayArtist, title: source.title, album: source.album,
                searchStorefront: region?.lowercased() ?? "us", wantsFallback: local == nil)
            request = candidate.isEmpty ? nil : candidate
        }
        let fresh = TrackExtras(
            key: key, songURL: song,
            artistURL: links?.artistWebLink(forPlayerBundleID: reportedBundleID, webPlatformID: webPlatform),
            ownCover: own, localCover: local, coverRequest: request, videoFrame: own == nil ? videoFrame : nil,
            coverKey: [reportedBundleID ?? "", source.artist, source.title, source.album].joined(separator: "\n"))
        extras = fresh
        return fresh
    }

    /// 这首用哪张封面。要联网的那几档只在连上 Discord 之后发起,查到了或者问成了却没有,这一首就不再查;没问成的
    /// (iTunes 冷却中、超时、限流)到 `CoverLookup.retryAt` 再查一轮;中继上暂时还没有的过一会儿再问。
    /// `lookingUp` 为 false 时只用已经查到的。
    private func coverURL(for extras: TrackExtras, now: Date, lookingUp: Bool) -> URL? {
        if lookingUp, extras.ownCover == nil, let request = extras.coverRequest, case .connected = status {
            if let lookup = coverLookups[extras.coverKey] {
                if lookup.finished, lookup.hit == nil, let retryAt = lookup.retryAt, now >= retryAt {
                    startCoverLookup(key: extras.coverKey, request: request, attempt: lookup.attempt + 1)
                } else {
                    recheckRelayIfDue(lookup, relay: request.relayURL, now: now)
                }
            } else {
                startCoverLookup(key: extras.coverKey, request: request, attempt: 0)
            }
        }
        return PresenceCover.pick(own: extras.ownCover, hit: coverLookups[extras.coverKey]?.hit, local: extras.localCover,
                                  videoFrame: extras.videoFrame)
    }

    /// 这首的封面第一轮还在查、没超过 `coverWait`:到这个时刻之前先不发。补查的那几轮不等:这一首早就发过了。
    private func coverPendingUntil(now: Date) -> Date? {
        guard let extras, extras.ownCover == nil, let lookup = coverLookups[extras.coverKey], !lookup.finished,
              lookup.attempt == 0 else {
            return nil
        }
        let until = lookup.startedAt.addingTimeInterval(Self.coverWait)
        return until > now ? until : nil
    }

    /// 当前这首的封面有到点要做的事 —— 没问成的那一轮到点重查(`CoverLookup.retryAt`)、中继上还没有的到点再问
    /// (`relayRecheckAt`)—— 时,到点叫一次刷新,不靠 30 秒那一拍顺带(那样要晚到最多 30 秒)。只看还没到点的:到了点的
    /// 这一拍 `coverURL` 已经办了。没连上、这首自己给了封面、没有要联网的那几档时不叫。
    private func scheduleCoverWake(now: Date) {
        coverWakeTask?.cancel()
        coverWakeTask = nil
        guard case .connected = status, let extras, extras.ownCover == nil, let request = extras.coverRequest,
              let lookup = coverLookups[extras.coverKey], lookup.finished else { return }
        var due: [Date] = []
        if lookup.hit == nil, let retryAt = lookup.retryAt { due.append(retryAt) }
        if request.relayURL != nil, lookup.hit?.tier != .relay, !lookup.relayChecking, lookup.relayChecksLeft > 0,
           let recheck = lookup.relayRecheckAt {
            due.append(recheck)
        }
        guard let at = due.filter({ $0 > now }).min() else { return }
        coverWakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow) + 0.05))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// `attempt`:这一首第几轮查(第一轮是 0)。补查那一轮整条换掉上一轮的记录。
    private func startCoverLookup(key: String, request: PresenceCover.Request, attempt: Int) {
        if coverLookups.count >= 300 {
            coverLookups = coverLookups.filter { !$0.value.finished }
        }
        let lookup = CoverLookup(relayURL: request.relayURL, attempt: attempt)
        coverLookups[key] = lookup
        Task { [weak self] in
            let result = await PresenceCover.lookUp(request)
            lookup.finished = true
            if lookup.hit == nil { lookup.hit = result.hit }
            if result.relayMissing { lookup.relayRecheckAt = Date().addingTimeInterval(Self.relayRecheckInterval) }
            if result.unreached, lookup.hit == nil {
                lookup.retryAt = PresenceCover.retryAt(attempt: attempt, now: Date(),
                                                       cooldownEnds: ITunesSearchGate.shared.cooldownEnds())
            }
            let outcome = result.hit.map { "\($0.tier)" } ?? (result.unreached ? "unreached" : "none")
            discordLogger.debug("cover lookup #\(attempt, privacy: .public) \(outcome, privacy: .public)")
            self?.refresh()
        }
    }

    /// 中继上的本机封面晚到(缓存里的设备封面是这一轮查完之后才落下的),或者上次问时中继上还没有这张:再问一次中继。
    private func recheckRelayIfDue(_ lookup: CoverLookup, relay: URL?, now: Date) {
        guard lookup.finished, !lookup.relayChecking, lookup.hit?.tier != .relay, let relay else { return }
        if lookup.relayURL != relay {
            lookup.relayURL = relay
            lookup.relayChecksLeft = Self.relayRechecks
            lookup.relayRecheckAt = now
        }
        guard let due = lookup.relayRecheckAt, now >= due, lookup.relayChecksLeft > 0 else { return }
        lookup.relayChecksLeft -= 1
        lookup.relayChecking = true
        Task { [weak self] in
            let found = await RelayArtwork.exists(relay)
            lookup.relayChecking = false
            if found == true {
                lookup.hit = PresenceCover.Hit(url: relay, tier: .relay, artistPage: lookup.hit?.artistPage)
                lookup.relayRecheckAt = nil
                self?.refresh()
            } else if found == false {
                lookup.relayRecheckAt = Date().addingTimeInterval(Self.relayRecheckInterval)
                // 到点再问一次:刷新那一拍按它安排唤醒(`scheduleCoverWake`)。
                self?.refresh()
            } else {
                lookup.relayRecheckAt = nil
            }
        }
    }

    /// 一首歌那几档要联网的封面查到哪了。
    @MainActor
    private final class CoverLookup {
        let startedAt = Date()
        var finished = false
        var hit: PresenceCover.Hit?
        /// 问过的中继地址;缓存里的设备封面晚到时会变。
        var relayURL: URL?
        /// 中继上还没有这张时,到这个时刻再问;还能再问几次。
        var relayRecheckAt: Date?
        var relayChecksLeft = DiscordPresenceController.relayRechecks
        var relayChecking = false
        /// 这一首第几轮查(第一轮是 0)。
        let attempt: Int
        /// 这一轮没问成(不是那边没有)时,到这个时刻再查一轮(`PresenceCover.retryAt`)。
        var retryAt: Date?

        init(relayURL: URL?, attempt: Int) {
            self.relayURL = relayURL
            self.attempt = attempt
        }
    }
}
