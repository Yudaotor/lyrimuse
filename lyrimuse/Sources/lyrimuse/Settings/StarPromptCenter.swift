import Combine
import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "star-prompt")

/// 「去 GitHub 点 star」三处入口(菜单栏面板顶部一行、「本次更新」窗口底部一行、「关于」页的大按钮)共用的状态。判据在 Core
/// `StarPrompt`。只有面板那一行看条件:点过任何一处、或关掉那一行,它就永久不再出现;另外两处一直在。
///
/// 开始时间和歌的摘要是这台机器的;处理过没有跟着人走,导出配置、换电脑时一起带走。见 14 章决策 368。
@MainActor
final class StarPromptCenter {
    static let shared = StarPromptCenter()

    enum Keys {
        static let since = "np:starPromptSince"
        /// 显示过歌词的歌(`StarPrompt.songID`),满 `StarPrompt.minimumSongs` 首就不再记。
        static let songs = "np:starPromptSongs"
        static let handled = "np:starPromptHandled"
    }

    /// `debug/star-prompt?state=due|with-update`:当作条件都满足、没处理过。盖着时点击和关闭只撤掉它,不写 `handled`。
    private(set) var debugForced = false

    /// 歌词落定后多久才算这首显示过:换歌、连着跳歌时一闪而过的不算。
    private static let shownDelay: TimeInterval = 3

    private let defaults = UserDefaults.standard
    private var started = false
    private var songSubscription: AnyCancellable?

    private init() {}

    private var record: StarPrompt.Record? {
        guard let since = defaults.object(forKey: Keys.since) as? Date else { return nil }
        return StarPrompt.Record(since: since, songs: defaults.stringArray(forKey: Keys.songs) ?? [])
    }

    private var handled: Bool { defaults.bool(forKey: Keys.handled) }

    /// 必须在 `WhatsNewCenter.start()` 改写上次启动的版本之前调:靠它认老用户。
    func start() {
        guard !started else { return }
        started = true
        guard !handled else { return }
        if record != nil {
            watchSongs()
            return
        }
        let existing = defaults.string(forKey: WhatsNewCenter.Keys.lastLaunchedVersion) != nil
            || AppSettings.shared.hasCompletedOnboarding
        guard existing else {
            save(StarPrompt.initialRecord(isExistingUser: false, knownSince: [], played: [], now: Date()))
            watchSongs()
            return
        }
        // 遥测从哪天开始记(关掉遥测会清空),只当本机日期读,不发任何东西。
        let telemetrySince = defaults.object(forKey: TelemetryService.Keys.enabledSince) as? Date
        Task {
            let record = await Task.detached(priority: .utility) { Self.recordFromLocalData(telemetrySince: telemetrySince) }.value
            save(record)
            logger.notice("star prompt seeded since=\(record.since, privacy: .public) songs=\(record.songs.count, privacy: .public)")
            watchSongs()
        }
    }

    /// 老用户的记录:数据目录的创建时间、遥测开始的那天、放过的歌里最早一条,取最早的;歌数按歌词缓存里放过的算。
    nonisolated private static func recordFromLocalData(telemetrySince: Date?) -> StarPrompt.Record {
        let directory = try? LyrimusePaths.configDir.resourceValues(forKeys: [.creationDateKey]).creationDate
        let indexURL = LyrimusePaths.configFile(EnrichCacheReader.indexFileName)
        let index = FileManager.default.fileExists(atPath: indexURL.path) ? FileIO.read(indexURL) : nil
        let played: (songs: [String], earliest: Date?) = index.map(StarPrompt.played(index:)) ?? ([], nil)
        return StarPrompt.initialRecord(isExistingUser: true,
                                        knownSince: [directory, telemetrySince, played.earliest].compactMap { $0 },
                                        played: played.songs, now: Date())
    }

    private func save(_ record: StarPrompt.Record) {
        defaults.set(record.since, forKey: Keys.since)
        defaults.set(record.songs, forKey: Keys.songs)
    }

    /// 歌词换了内容就等一会儿,还显示着就把这首记上;记满就不再听。
    private func watchSongs() {
        guard (record?.songs.count ?? 0) < StarPrompt.minimumSongs else { return }
        let playback = PlaybackCoordinator.shared
        songSubscription = playback.$allLines.map { _ in () }
            .merge(with: playback.$currentTrackPlainLyrics.map { _ in () })
            .debounce(for: .seconds(Self.shownDelay), scheduler: RunLoop.main)
            .sink { [weak self] in self?.noteCurrentSong() }
    }

    private func noteCurrentSong() {
        let p = PlaybackCoordinator.shared
        guard !handled, p.hasLyricsContent || !p.currentTrackPlainLyrics.isEmpty, !p.title.isEmpty,
              !p.isCurrentTrackAdBreak, !p.currentTrackUsesTranscript, PlaybackSimulation.current == nil,
              !ScrobbleHold.isTestTrack(artist: p.artist, title: p.title), let record else { return }
        let key = EnrichCacheKeys.normalizedKey(artist: p.artist, title: p.title, album: p.album)
        guard let songs = StarPrompt.adding(StarPrompt.songID(key: key), to: record.songs) else { return }
        defaults.set(songs, forKey: Keys.songs)
        if songs.count >= StarPrompt.minimumSongs { songSubscription = nil }
    }

    /// 面板打开那一刻顶部该不该摆这一行。引导没走完、或引导窗口正开着(重新运行引导)都不出。
    var showsInPanel: Bool {
        let whatsNew = WhatsNewCenter.shared
        let otherBanner = whatsNew.bannerVersion != nil || whatsNew.languageOffer != nil
        if debugForced { return !otherBanner }
        return StarPrompt.shows(record: record, handled: handled,
                                onboarding: !AppSettings.shared.hasCompletedOnboarding || WindowActivation.isShownToUser("onboarding"),
                                otherBanner: otherBanner, now: Date())
    }

    /// 三处「去 GitHub」都走这里:打开仓库页,面板那一行不再出。
    func openRepository() {
        settle()
        ExternalOpener.open(FeedbackLinks.repositoryURL)
    }

    /// 关掉面板那一行。
    func dismiss() { settle() }

    private func settle() {
        if debugForced {
            setDebug(nil)
            return
        }
        guard !handled else { return }
        defaults.set(true, forKey: Keys.handled)
        songSubscription = nil
    }

    func setDebug(_ state: LyrimuseDeepLink.StarPromptState?) {
        debugForced = state != nil
        WhatsNewCenter.shared.setDebugBanner(state == .withUpdate)
    }

    /// `debug/state` 的 `starPrompt`。
    var debugState: [String: Any] {
        let record = record
        return ["since": record.map { ISO8601DateFormatter().string(from: $0.since) as Any } ?? NSNull(),
                "songs": record?.songs.count ?? 0, "handled": handled, "due": StarPrompt.isDue(record, now: Date()),
                "forced": debugForced, "showsInPanel": showsInPanel]
    }
}
