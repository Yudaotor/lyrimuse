import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 位置状态机(`LocalPlaybackSource.applyPosition`)碰到的外部世界:学习表存哪、偏置文件怎么读写、
/// 两个一次性真值探针、此刻的输出设备。线上用 `.live`;selftest 换成内存里的假实现,
/// 回放一串快照时不会去问真的 Spotify / 浏览器、也不会写用户的偏好和引擎读的偏置文件。
///
/// 只收位置状态机用得到的那几样。`apply` 前半段(歌词缓存、封面、广告复核)的副作用不经过这里,
/// 回放测试也不走那一段。
public struct PlaybackPositionEnvironment {
    /// 起播领先量 / 探针领先量 / 锚点滞后三张学习表存在哪。
    public var defaults: UserDefaults
    public var readPositionBias: () -> PositionBiasRecord?
    public var writePositionBias: (PositionBiasRecord) -> Void
    /// 开播晚到锚点补过的那份记录,App 重启后接着补(见 `LocalPlaybackSource.restorableLateStartLead`)。跟酷狗共用
    /// 同一份文件、按 `bundleID` 隔开:同一时刻只一家在放,文件只留当前这首(见 02 章决策 451)。
    public var readAnchorStartCorrection: () -> AnchorStartCorrectionRecord?
    public var writeAnchorStartCorrection: (AnchorStartCorrectionRecord) -> Void
    /// 此刻默认输出设备(探针领先量按它查表)。
    public var outputRoute: () -> AudioOutputRoute.Current?

    public var browserProbeTrackChanged: (_ from: String, _ to: String) -> Void
    public var browserProbeKick: (_ bundleID: String?, _ key: String, _ expectedDuration: Double) -> Void
    public var browserProbeConsume: (_ key: String, _ rate: Double, _ now: Date) -> BrowserPositionProbe.Correction?
    public var browserProbeReopenAfterResume: (_ key: String) -> Void
    /// 用户拖了进度条(`LocalPlaybackSource.seek`):探针丢掉拖动之前的读数。
    public var browserProbeSeeked: (_ at: Date) -> Void
    /// 网页版单集在放时再读一次页面位置(见 `WebEpisodeRereads`)。
    public var browserProbeReread: (_ key: String) -> Void

    public var spotifyProbeTrackChanged: (_ key: String, _ isSpotifyNative: Bool) -> Void
    public var spotifyProbeConsume: (_ key: String, _ rate: Double, _ now: Date) -> Double?
    public var spotifyProbeRequestConfirmation: (_ key: String) -> Void
    /// 最近到达的锚点是不是在暂停中发布的(见 `MediaControlClient.latestAnchorPublishedWhilePaused`)。
    public var latestAnchorPublishedWhilePaused: () -> Bool
    /// 媒体事件流报没报过这一首、这个位置、`since` 之后的锚点(见 `MediaControlClient.anchorSeenByStream`)。
    public var anchorSeenByStream: (_ trackKey: String, _ elapsed: Double, _ since: Date) -> Bool
    /// 最近一次撤会话保持结束时保持的是哪个播放器、结束在哪一刻(见 `MediaControlClient.latestGapHoldEnd`)。
    public var latestGapHoldEnd: () -> (bundleID: String, at: Date)?
    /// 洛雪配置里的播放速度和改它的时刻(见 `LXMusicPlaybackRate`);只在洛雪在放时问。位置状态机在主线程上,线上只取读快照的
    /// 后台线程记下的(`cached()`),这三项都别在这里读盘。
    public var lxMusicPlaybackRate: () -> LXMusicPlaybackRate.Setting?
    /// any-listen 配置里的播放速度和改它的时刻(`LXMusicPlaybackRate.anyListen`);只在它在放时问。
    public var anyListenPlaybackRate: () -> LXMusicPlaybackRate.Setting?
    /// any-listen 配置里的播放顺序(`AnyListenPlayerInfo.cachedSettings`);只在判它是不是单曲循环回到开头时问。
    public var anyListenPlayMode: () -> MusicPlaybackController.MusicPlaybackMode?
    /// 洛雪开放 API 推来的状态(见 `LXMusicOpenAPI`);`active` 是这一拍在不在放洛雪,线上据此保持或断开订阅。没开 / 没连上时 nil。
    public var lxMusicOpenAPI: (_ active: Bool) -> LXMusicOpenAPI.State?
    /// 桌面版 Spotify 最近一次读数时在不在这台 Mac 上出声(见 `SpotifyRemotePlayback`)。线上取读快照的后台线程记下的,别在这里现问 CoreAudio。
    public var spotifyOutputState: () -> ProcessAudioOutput.OutputState
    /// 暂停那一拍问送声进程和默认输出设备(见 `PauseOutputProbe`)。
    public var pauseOutputProbe: PauseOutputProbe

    public init(
        defaults: UserDefaults,
        readPositionBias: @escaping () -> PositionBiasRecord?,
        writePositionBias: @escaping (PositionBiasRecord) -> Void,
        readAnchorStartCorrection: @escaping () -> AnchorStartCorrectionRecord? = { nil },
        writeAnchorStartCorrection: @escaping (AnchorStartCorrectionRecord) -> Void = { _ in },
        outputRoute: @escaping () -> AudioOutputRoute.Current?,
        browserProbeTrackChanged: @escaping (String, String) -> Void,
        browserProbeKick: @escaping (String?, String, Double) -> Void,
        browserProbeConsume: @escaping (String, Double, Date) -> BrowserPositionProbe.Correction?,
        browserProbeReopenAfterResume: @escaping (String) -> Void,
        spotifyProbeTrackChanged: @escaping (String, Bool) -> Void,
        spotifyProbeConsume: @escaping (String, Double, Date) -> Double?,
        spotifyProbeRequestConfirmation: @escaping (String) -> Void,
        latestAnchorPublishedWhilePaused: @escaping () -> Bool,
        anchorSeenByStream: @escaping (String, Double, Date) -> Bool = { _, _, _ in true },
        browserProbeSeeked: @escaping (Date) -> Void = { _ in },
        browserProbeReread: @escaping (String) -> Void = { _ in },
        lxMusicPlaybackRate: @escaping () -> LXMusicPlaybackRate.Setting? = { nil },
        anyListenPlaybackRate: @escaping () -> LXMusicPlaybackRate.Setting? = { nil },
        anyListenPlayMode: @escaping () -> MusicPlaybackController.MusicPlaybackMode? = { nil },
        lxMusicOpenAPI: @escaping (Bool) -> LXMusicOpenAPI.State? = { _ in nil },
        latestGapHoldEnd: @escaping () -> (bundleID: String, at: Date)? = { nil },
        spotifyOutputState: @escaping () -> ProcessAudioOutput.OutputState = { .unavailable },
        pauseOutputProbe: PauseOutputProbe = .idle
    ) {
        self.spotifyOutputState = spotifyOutputState
        self.latestGapHoldEnd = latestGapHoldEnd
        self.lxMusicOpenAPI = lxMusicOpenAPI
        self.pauseOutputProbe = pauseOutputProbe
        self.browserProbeSeeked = browserProbeSeeked
        self.browserProbeReread = browserProbeReread
        self.lxMusicPlaybackRate = lxMusicPlaybackRate
        self.anyListenPlaybackRate = anyListenPlaybackRate
        self.anyListenPlayMode = anyListenPlayMode
        self.defaults = defaults
        self.readPositionBias = readPositionBias
        self.writePositionBias = writePositionBias
        self.readAnchorStartCorrection = readAnchorStartCorrection
        self.writeAnchorStartCorrection = writeAnchorStartCorrection
        self.outputRoute = outputRoute
        self.browserProbeTrackChanged = browserProbeTrackChanged
        self.browserProbeKick = browserProbeKick
        self.browserProbeConsume = browserProbeConsume
        self.browserProbeReopenAfterResume = browserProbeReopenAfterResume
        self.spotifyProbeTrackChanged = spotifyProbeTrackChanged
        self.spotifyProbeConsume = spotifyProbeConsume
        self.spotifyProbeRequestConfirmation = spotifyProbeRequestConfirmation
        self.latestAnchorPublishedWhilePaused = latestAnchorPublishedWhilePaused
        self.anchorSeenByStream = anchorSeenByStream
    }

    public static var live: PlaybackPositionEnvironment {
        PlaybackPositionEnvironment(
            defaults: .standard,
            readPositionBias: { PositionBiasFile.read() },
            writePositionBias: { PositionBiasFile.writeInBackground($0) },
            readAnchorStartCorrection: { AnchorStartCorrectionFile.read() },
            writeAnchorStartCorrection: { AnchorStartCorrectionFile.writeInBackground($0) },
            outputRoute: { AudioOutputRoute.current() },
            browserProbeTrackChanged: { BrowserPositionProbe.shared.trackChanged(from: $0, to: $1) },
            browserProbeKick: { BrowserPositionProbe.shared.kickIfNeeded(bundleIdentifier: $0, key: $1, expectedDuration: $2) },
            browserProbeConsume: { BrowserPositionProbe.shared.consumeCorrection(forKey: $0, rate: $1, now: $2) },
            browserProbeReopenAfterResume: { BrowserPositionProbe.shared.reopenAfterResume(key: $0) },
            spotifyProbeTrackChanged: { SpotifyPositionProbe.shared.trackChanged(to: $0, isSpotifyNative: $1) },
            spotifyProbeConsume: { SpotifyPositionProbe.shared.consumeCorrection(forKey: $0, rate: $1, now: $2) },
            spotifyProbeRequestConfirmation: { SpotifyPositionProbe.shared.requestConfirmation(forKey: $0) },
            latestAnchorPublishedWhilePaused: { MediaControlClient.latestAnchorPublishedWhilePaused() },
            anchorSeenByStream: { MediaControlClient.anchorSeenByStream(trackKey: $0, elapsed: $1, since: $2) },
            browserProbeSeeked: { BrowserPositionProbe.shared.discardReadings(before: $0) },
            browserProbeReread: { BrowserPositionProbe.shared.reread(key: $0) },
            lxMusicPlaybackRate: { LXMusicPlaybackRate.shared.cached() },
            anyListenPlaybackRate: { LXMusicPlaybackRate.anyListen.cached() },
            anyListenPlayMode: { AnyListenPlayerInfo.cachedSettings()?.mode },
            lxMusicOpenAPI: { active in
                LXMusicOpenAPI.shared.keepAlive(active: active)
                return active ? LXMusicOpenAPI.shared.currentState() : nil
            },
            latestGapHoldEnd: { MediaControlClient.latestGapHoldEnd() },
            spotifyOutputState: { MediaControlClient.latestSpotifyOutput(now: Date()) },
            pauseOutputProbe: .live)
    }
}
