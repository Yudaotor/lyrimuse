import Foundation
@testable import LyrimuseCore
import os

// ---- 位置状态机回放 ----
// 把一串快照(外加暂停 / 恢复通知)按时间喂给一个独立的 LocalPlaybackSource,断言屏上位置、
// 暂停残差、偏置与学习表。外部依赖全换成内存里的假实现(PlaybackPositionEnvironment):
// 学习表写进一个每个场景各一份的内存偏好,偏置文件只记在数组里,两个探针的读数由场景给。
// 场景里的数字取自 02 章记录的真机样本。

@MainActor
final class ReplayRig {
    let defaults: UserDefaults
    var biasWrites: [PositionBiasRecord] = []
    /// 开播晚到锚点补量的持久化(跟酷狗共用的那份文件):重启后把上一个 rig 的 store 搬过来模拟文件还在。
    var anchorCorrectionStore: AnchorStartCorrectionRecord?
    var anchorCorrectionWrites: [AnchorStartCorrectionRecord] = []
    /// 网页探针下一次交出的读数:从 `readyAt` 起可消费一次,值按消费时刻算。
    var browserCorrection: (key: String, readyAt: Date, isPrecise: Bool, value: (Date) -> Double)?
    var browserReopened: [String] = []
    /// 网页版单集:丢掉旧读数、约好的重读到点,各在什么时刻。
    var browserSeeked: [Date] = []
    var browserRereads = 0
    /// 网页探针收到的「换歌」通知(新 key),见 BrowserPositionProbe.trackChanged。
    var browserTrackChanges: [String] = []
    /// 最近到达的锚点是不是在暂停中发布的(线上由 stream watcher 记,见 MediaControlClient.latestAnchorPublishedWhilePaused)。
    var anchorPublishedWhilePaused = false
    var route: AudioOutputRoute.Current?
    /// 桌面版 Spotify 在不在本机出声(线上由 MediaControlClient 读快照时记,见 latestSpotifyOutput)。
    var spotifyOutput: ProcessAudioOutput.OutputState = .outputting
    /// 洛雪配置里的播放速度(线上读 `config_v2.json`,见 LXMusicPlaybackRate)。
    var lxRate: LXMusicPlaybackRate.Setting?
    /// any-listen 配置里的播放速度(线上读它的 config.json)。
    var anyListenRate: LXMusicPlaybackRate.Setting?
    /// 洛雪开放 API 推来的状态(线上由 LXMusicOpenAPI 订阅攒出来)。
    var lxAPI: LXMusicOpenAPI.State?
    /// any-listen 配置里的播放顺序(线上读它的 config.json)。
    var anyListenMode: MusicPlaybackController.MusicPlaybackMode?
    /// 最近一次撤会话保持结束(线上由 MediaControlClient 记,见 latestGapHoldEnd)。
    var gapHoldEnd: (bundleID: String, at: Date)?
    /// 事件流报没报过这份锚点(线上由 stream watcher 记,见 MediaControlClient.anchorSeenByStream)。
    var anchorSeenByStream = true
    private(set) var source: LocalPlaybackSource!

    /// `scenario` 只是写给读测试的人看的场景名。
    init(_ scenario: String, route: AudioOutputRoute.Current? = nil) {
        self.route = route
        defaults = InMemoryUserDefaults.make()!
        let env = PlaybackPositionEnvironment(
            defaults: defaults,
            readPositionBias: { nil },
            writePositionBias: { [unowned self] in self.biasWrites.append($0) },
            readAnchorStartCorrection: { [unowned self] in self.anchorCorrectionStore },
            writeAnchorStartCorrection: { [unowned self] in self.anchorCorrectionStore = $0; self.anchorCorrectionWrites.append($0) },
            outputRoute: { [unowned self] in self.route },
            browserProbeTrackChanged: { [unowned self] _, to in self.browserTrackChanges.append(to) },
            browserProbeKick: { _, _, _ in },
            browserProbeConsume: { [unowned self] key, _, now in
                guard let c = self.browserCorrection, c.key == key, now >= c.readyAt else { return nil }
                self.browserCorrection = nil
                return BrowserPositionProbe.Correction(seconds: c.value(now), isPrecise: c.isPrecise)
            },
            browserProbeReopenAfterResume: { [unowned self] in self.browserReopened.append($0) },
            spotifyProbeTrackChanged: { _, _ in },
            spotifyProbeConsume: { _, _, _ in nil },
            spotifyProbeRequestConfirmation: { _ in },
            latestAnchorPublishedWhilePaused: { [unowned self] in self.anchorPublishedWhilePaused },
            anchorSeenByStream: { [unowned self] _, _, _ in self.anchorSeenByStream },
            browserProbeSeeked: { [unowned self] in self.browserSeeked.append($0) },
            browserProbeReread: { [unowned self] _ in self.browserRereads += 1 },
            lxMusicPlaybackRate: { [unowned self] in self.lxRate },
            anyListenPlaybackRate: { [unowned self] in self.anyListenRate },
            anyListenPlayMode: { [unowned self] in self.anyListenMode },
            lxMusicOpenAPI: { [unowned self] active in active ? self.lxAPI : nil },
            latestGapHoldEnd: { [unowned self] in self.gapHoldEnd },
            spotifyOutputState: { [unowned self] in self.spotifyOutput })
        source = LocalPlaybackSource.makeForPositionReplay(environment: env)
    }

    func tick(_ snapshot: MediaControlSnapshot, at now: Date, isAdBreak: Bool = false) {
        source.replayPosition(snapshot, now: now, isAdBreak: isAdBreak)
    }

    func shown(at now: Date) -> Double? { source.replayPositionMs(at: now).map { Double($0) / 1000 } }

    var startLeadTable: [String: Double] {
        defaults.dictionary(forKey: "np:spotifyStartLeadByKind") as? [String: Double] ?? [:]
    }
}

private let replayT0 = Date(timeIntervalSince1970: 1_790_300_000)
private func at(_ s: Double) -> Date { replayT0.addingTimeInterval(s) }
/// 位置断言统一用毫秒取整后的差,容差 `tol` 秒。
private func near(_ actual: Double?, _ expected: Double, _ tol: Double = 0.02) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) <= tol
}

private let spotifyID = PlaybackPlayer.spotify.bundleIdentifier

/// Spotify AppleScript 那份读数:读的是它自己的钟,没有锚点信息。
private func spotify(_ title: String, artist: String = "陶喆", raw: Double, duration: Double, playing: Bool = true,
                     capturedAt: Date? = nil) -> MediaControlSnapshot {
    .forReplay(title: title, artist: artist, album: "黑色柳丁", duration: duration, elapsedTime: raw,
               playing: playing, playbackRate: playing ? 1 : 0, bundleIdentifier: spotifyID, anchorElapsedTime: nil,
               capturedAt: capturedAt)
}

private typealias PlexampStart = PlexampStartCalibration

private let safariMediaID = "com.apple.WebKit.GPU"

/// media-control 那份读数:`elapsed` 是按锚点外推到读数那一刻的值,`anchor` 是原始锚点 elapsed。
private func mediaControl(_ bundle: String, _ title: String, anchor: Double, elapsed: Double, duration: Double,
                          playing: Bool = true, capturedAt: Date? = nil) -> MediaControlSnapshot {
    .forReplay(title: title, artist: "Fujii Kaze", album: "Prema", duration: duration, elapsedTime: elapsed,
               playing: playing, playbackRate: playing ? 1 : 0, bundleIdentifier: bundle, anchorElapsedTime: anchor,
               capturedAt: capturedAt)
}

/// 网页版单集变速、拖动:按会话的新锚点重锚、丢掉旧读数,过一会儿再读页面;同样的读数当歌放时照旧。
@MainActor
private func replayWebEpisodeRateChange() {
    func snap(_ title: String, anchor: Double, elapsed: Double, rate: Double) -> MediaControlSnapshot {
        .forReplay(title: title, artist: "测试节目", album: nil, duration: 3600, elapsedTime: elapsed, playing: true,
                   playbackRate: rate, bundleIdentifier: safariMediaID, anchorElapsedTime: anchor)
    }
    /// 原速从 100 秒放起,8.0 秒时改 1.5 倍,9.6 秒那一拍才看到;之后每 2 秒一拍。
    func play(_ rig: ReplayRig, _ title: String) {
        for t in stride(from: 0.0, through: 6, by: 2) { rig.tick(snap(title, anchor: 100, elapsed: 100 + t, rate: 1), at: at(t)) }
        rig.tick(snap(title, anchor: 108, elapsed: 108 + 1.6 * 1.5, rate: 1.5), at: at(9.6))
    }
    SpotifyEpisodes.reset()
    defer { SpotifyEpisodes.reset() }
    SpotifyEpisodes.noteWeb(id: "ep", title: "测试单集", show: "测试节目", bundleID: safariMediaID, publisher: "发布者",
                            originalDuration: 3600, sessionDuration: 3600)
    do {
        let rig = ReplayRig("web-episode-rate")
        play(rig, "测试单集")
        expectEqual(near(rig.shown(at: at(9.6)), 110.4), true, "网页单集变速: 那一拍按会话的新锚点重锚")
        expectEqual(near(rig.shown(at: at(11.6)), 113.4), true, "网页单集变速: 之后按新倍速走")
        expectEqual(rig.browserSeeked, [at(0), at(9.6)], "网页单集变速: 新锚点之前读到的页面位置作废")
        let before = rig.browserRereads
        for t in stride(from: 11.6, through: 29.6, by: 2) {
            rig.tick(snap("测试单集", anchor: 108, elapsed: 108 + (t - 8) * 1.5, rate: 1.5), at: at(t))
        }
        expectEqual(rig.browserRereads - before, 2, "网页单集变速: 之后再读两次页面")
        // 页面说声音其实晚了 0.8 秒:按页面走,不被会话读数拉回去。
        rig.browserCorrection = (key: snap("测试单集", anchor: 0, elapsed: 0, rate: 1).identityKey, readyAt: at(31), isPrecise: true,
                                 value: { 108 + ($0.timeIntervalSince(replayT0) - 8) * 1.5 - 0.8 })
        for t in stride(from: 31.6, through: 47.6, by: 2) {
            rig.tick(snap("测试单集", anchor: 108, elapsed: 108 + (t - 8) * 1.5, rate: 1.5), at: at(t))
        }
        expectEqual(near(rig.shown(at: at(47.6)), 108 + 39.6 * 1.5 - 0.8), true, "网页单集变速: 页面读数留得住")
        rig.tick(snap("测试单集", anchor: 1000, elapsed: 1000.5, rate: 1.5), at: at(49.6))
        expectEqual(near(rig.shown(at: at(49.6)), 1000.5), true, "网页单集拖动: 跟到新位置")
        expectEqual(rig.browserSeeked.last, at(49.6), "网页单集拖动: 拖动前的页面读数作废")
    }
    do {
        let rig = ReplayRig("web-song-rate")
        play(rig, "测试歌")
        for t in stride(from: 11.6, through: 29.6, by: 2) {
            rig.tick(snap("测试歌", anchor: 108, elapsed: 108 + (t - 8) * 1.5, rate: 1.5), at: at(t))
        }
        expectEqual([rig.browserSeeked.count, rig.browserRereads], [0, 0], "网页版的歌: 不重读页面")
    }
}

@MainActor
func runPositionReplayTests() {
    do {
        let rig = ReplayRig("streetvoice-cn")
        let id = PlaybackPlayer.streetVoiceCN.bundleIdentifier
        rig.tick(mediaControl(id, "A", anchor: 0, elapsed: 12, duration: 0), at: at(0))
        expectEqual(near(rig.shown(at: at(2)), 14), true, "街声没报总时长时歌词仍随播放推进")
        expectEqual(ProgressAnchor.shownDurationMs(anchor: rig.source.anchor, playingDurationMs: nil), nil,
                    "街声不虚构总时长")
        rig.tick(mediaControl(id, "A", anchor: 14, elapsed: 14, duration: 0, playing: false), at: at(2))
        expectEqual(near(rig.shown(at: at(4)), 14), true, "街声暂停时停止推进")
        rig.tick(mediaControl(id, "A", anchor: 14, elapsed: 14, duration: 0), at: at(4))
        expectEqual(near(rig.shown(at: at(5)), 15), true, "街声恢复播放后继续推进")
        rig.tick(mediaControl(id, "A", anchor: 60, elapsed: 60, duration: 0), at: at(5))
        expectEqual(near(rig.shown(at: at(6)), 61), true, "街声跟随新的播放位置")
        rig.tick(mediaControl(id, "B", anchor: 0, elapsed: 0, duration: 0), at: at(6))
        expectEqual(near(rig.shown(at: at(7)), 1.35), true, "街声换歌时从新位置计时,没见到带旧进度的那一帧就按补发扣 0.35 秒")
        rig.tick(.forReplay(title: "C", artist: "守夜人", duration: nil, elapsedTime: 8, playing: true,
                            bundleIdentifier: id, anchorElapsedTime: 8), at: at(8))
        expectEqual(near(rig.shown(at: at(9)), 9), true, "街声未报专辑和时长也能推进")
        rig.tick(mediaControl(id, "D", anchor: 10, elapsed: 10, duration: 180), at: at(10))
        expectEqual(ProgressAnchor.shownDurationMs(anchor: rig.source.anchor, playingDurationMs: nil), 180000,
                    "街声有总时长时使用正常进度条")
        rig.tick(mediaControl(safariMediaID, "E", anchor: 0, elapsed: 8, duration: 0), at: at(12))
        expectEqual(rig.shown(at: at(13)), nil, "其他播放器仍等待有效时长")
    }

    replaySpotubeWithoutDuration()
    replayPlexampStartCalibrated()
    replaySpotifyManualStart()
    replayPearHeldAnchorLag()
    replayAnyListenSeedDroppedAtPause()
    replayAnchorLagSeedOnlyAtStart()
    replayMissedStartSignals()
    replayAnyListenLoopRestartSeeded()
    replayAnyListenResumeThenLoopRestart()
    replayAnyListenColdStartZeroRate()
    replayAnyListenLagScalesWithRate()
    replayLoopRestartStartsAtPlayingSignal()
    replaySpotifyStaleFirstReadingAfterLaunch()
    replayTrackChangeWithoutPositionDropsPreviousTrack()
    replaySpotifyAfterAd()
    replaySpotifySameTrackJump()
    replaySpotifyStartLeadMigration()
    replaySpotifyLateResume()
    replaySafariResumeStall()
    replayWebEpisodeRateChange()
    replaySafariFloorReadingIgnored()
    replaySafariPreciseReadingOverNaturalBias()
    replayMyGoGaplessLeadOff()
    replayCaptureLag()
    replayUnlistedAnchorLag()
    replaySodaStartOnce()
    replayUnlistedAnchorLagSampleAge()
    replayUnlistedStartReanchorNotLearned()
    replayBrowserProbeReopensOnEveryTrackChange()
    replayQQEarlyStartAnchor()
    replayQQEarlyStartGates()
    replayQQTrackEndZeroHold()
    replayQQPauseHoldsShown()
    replayQQTickAnchor()
    replayQQSameStartAnchorNotEarly()
    replayQQFlooredSeek()
    replayQQResumeAudioLag()
    replayReampResumeAnchorDistrusted()
    replayReampRestartFromTop()
    replayQQStartFromPaused()
    replayQQResumeToOtherTrack()
    replayQQLateZeroAnchor()
    replayNeteaseLateStartAnchor()
    replayNeteaseLateStartRestore()
    replayKugouLateStartAnchor()
    replayLXMusicLateStartLeadHolds()
    replayLXMusicColdResume()
    replayFoobarColdResume()
    replayLXMusicColdResumeStale()
    replayLXMusicRateChange()
    replayLXMusicOpenAPIClock()
    replayKKBOXFollowsRepublishedAnchor()
    replayKKBOXPauseHoldsUntilPauseAnchor()
    replayKKBOXStallHolds()
    replayWebStallHoldsAndResumes()
    replayKasetFollowsWebClock()
    replayKasetResumeTakesReading()
    replayPausedHelperWithResidualRate()
    replayAmazonFocusFallbackKeepsLogClock()
    replayOwnSeekFrameAligns()
    replayOwnSeekFrameOthersUnchanged()
    replayQQOwnSeekStartDelay()
    replayQQPausedSeekStaysAtTarget()
    replayPausedSeekHoldOtherPlayers()
    replayOwnSeekThenTrackChange()
    replayTrackChangeLandsWhilePaused()
    replaySpotifyOwnSeekResyncKeepsLead()
    replaySpotifyPauseTail()
    replaySpotifyRemotePlayback()
    replayQQUnseenPauseWhileFocusLost()
    replayStreetVoiceClock()
}

/// QQ 在别家占着焦点时暂停(qqA2,录到的真实序列,时刻相对这一段开播锚点 25 @ ts):单问每 0.5 秒一次,
/// 暂停发生在 +12.321(菜单按下),+12.08 那拍还在放、+12.58 那拍读到暂停,读数是旧锚点 25;交回焦点(+17.11)后事件流补来的
/// 暂停帧仍是 25 @ ts,系统按交回时刻外推成 42.075。修前停在 25、交回后跳到 42.075;修后停在中点 +12.33 的外推值,交回不动。
/// 网易云同样序列照旧(反例)。见 02 章决策 363。
@MainActor
private func replayQQUnseenPauseWhileFocusLost() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, fixed) in [(qqID, true), (PlaybackPlayer.netease.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-unseen-pause-\(fixed)")
        let s0 = 1000.0
        var t = 6.734
        while t < 12.3 {
            rig.tick(frameAt(bundle, "嘿", el: 25, ts: s0, t: s0 + t, duration: 240), at: at(s0 + t))
            t += 0.5
        }
        // 最后一拍在放是 +12.234;+12.734 读到暂停,读数是旧锚点。
        rig.tick(mediaControl(bundle, "嘿", anchor: 25, elapsed: 25, duration: 240, playing: false), at: at(s0 + 12.734))
        let atPause = rig.shown(at: at(s0 + 12.8))
        rig.tick(mediaControl(bundle, "嘿", anchor: 25, elapsed: 42.075, duration: 240, playing: false), at: at(s0 + 17.3))
        let handedBack = rig.shown(at: at(s0 + 17.3))
        if fixed {
            expectEqual(near(atPause, 25 + 12.484, 0.01), true, "回放·QQ 占焦点时暂停: 停在上一拍在放与这一拍之间的中点(\(fmt(atPause)))")
            expectEqual(near(handedBack, 25 + 12.484, 0.01), true, "回放·QQ 占焦点时暂停: 交回焦点补来的旧暂停帧不外推(\(fmt(handedBack)))")
        } else {
            expectEqual(near(atPause, 25, 0.01) && near(handedBack, 42.075, 0.01), true,
                        "回放·网易云 同样序列(反例): 照旧按读数停(\(fmt(atPause)) → \(fmt(handedBack)))")
        }
    }
}

/// Plexamp 5.0.2 点播另一首(咔哒文件对出声录到的):先来一份没位置的,0.53 秒后那份报 0.25,出声其实已经走到 0.512,之后不再重发。
/// 从会话原样的 JSON、它的 bundle id 起走到屏上位置:校准到了马上对齐,差在伺服门槛以下的也对齐;之后跳转照新锚点;进程号认不出的
/// (校准不起)照旧慢 0.262。见 02 章决策 458。
@MainActor
private func replayPlexampStartCalibrated() {
    let measurement = PlexampStart.measurement
    defer { PlexampStart.measurement = measurement; PlexampStart.onCalibrated = nil; PlexampStart.setWatched(false) }
    /// `away`:换歌时没人看,放到 17 秒才有人看;`resumed`:这中间暂停、恢复过。
    func run(_ name: String, pid: Int?, heard: Double, elapsed: Double, away: Bool = false, resumed: Bool = false) -> [Double?] {
        PlexampStart.setWatched(!away)
        let rig = ReplayRig("plexamp-\(name)")
        // 校准只认刚发生的开播,时刻用此刻。
        let zero = Date().timeIntervalSince1970
        let gate = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let measured = OSAllocatedUnfairLock(initialState: 0)
        PlexampStart.measurement = { late, _ in
            measured.withLock { $0 += 1 }
            gate.wait()
            return late == away ? zero : nil
        }
        PlexampStart.onCalibrated = { done.signal() }
        func tick(_ title: String, _ el: Double?, _ ts: Double, _ t: Double) {
            var payload: [String: Any] = ["bundleIdentifier": PlaybackPlayer.plexamp.bundleIdentifier, "title": title + name, "artist": "Lyrimuse测试",
                                          "album": "校准", "playing": true, "playbackRate": 1, "durationMicros": 46_000_000,
                                          "timestampEpochMicros": Int64((zero + ts) * 1_000_000)]
            if let pid { payload["processIdentifier"] = pid }
            if let el {
                payload["elapsedTimeMicros"] = Int64(el * 1_000_000)
                payload["elapsedTimeNowMicros"] = Int64((el + t - ts) * 1_000_000)
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let snapshot = MediaControlClient.rawSnapshot(fromPayload: data, now: Date(timeIntervalSince1970: zero + t))?.0 else { return }
            rig.tick(snapshot, at: Date(timeIntervalSince1970: zero + t))
        }
        func off(_ t: Double, from start: Double = 0) -> Double? { rig.shown(at: Date(timeIntervalSince1970: zero + t)).map { $0 - (t - start) } }
        tick("上一首", 9.8, -20, -10)
        tick("这一首", nil, -0.018, 0.25)
        tick("这一首", elapsed, heard, heard + 0.27)
        tick("这一首", elapsed, heard, 1.6)
        let before = off(1.7)
        gate.signal()
        if away {
            tick("这一首", elapsed, heard, 5)
            // 暂停 10 秒再恢复:之后从头算的第 0 秒晚了 10 秒,照原来那个改就错了。
            if resumed { tick("这一首", 6, 16, 16.1) }
            let still = off(17, from: resumed ? 10 : 0), quiet = measured.withLock { $0 } == 0
            PlexampStart.setWatched(true)
            _ = done.wait(timeout: .now() + (resumed ? 0.05 : 2))
            if resumed { tick("这一首", 6, 16, 18) } else { tick("这一首", elapsed, heard, 18) }
            return [before, still, off(18.1, from: resumed ? 10 : 0), quiet ? 1 : 0, Double(measured.withLock { $0 })]
        }
        _ = done.wait(timeout: .now() + (pid == nil ? 0.05 : 2))
        tick("这一首", elapsed, heard, 2.1)
        let after = off(2.2)
        tick("这一首", elapsed, heard, 4.1)
        let steady = off(4.2)
        // 跳到 20 秒:新锚点本来就准,不再挪。
        tick("这一首", 20, 8, 8.25)
        return [before, after, steady, off(8.5, from: -12)]
    }
    func text(_ v: [Double?]) -> String { v.map { $0.map { String(format: "%+.3f", $0) } ?? "nil" }.joined(separator: " ") }
    let stale = run("旧进度", pid: Int(getpid()), heard: 0.512, elapsed: 0.25)
    expectEqual([near(stale[0], -0.262), near(stale[1], 0), near(stale[2], 0), near(stale[3], 0)], [true, true, true, true],
                "回放·Plexamp 新起一首: 开播锚点带着旧进度,校准到了当场对齐,跳转照新锚点(\(text(stale)))")
    let slight = run("差一点", pid: Int(getpid()), heard: 0.512, elapsed: 0.42)
    // 差 0.092,伺服不动,校准之前还停在头一份从 0 起算的钟上。
    expectEqual([near(slight[0], 0.018), near(slight[1], 0, 0.005), near(slight[2], 0, 0.005)], [true, true, true],
                "回放·Plexamp 新起一首: 差在伺服门槛以下也对齐(\(text(slight)))")
    // 冷启动缓冲:「进度 0」比出声早 0.6 秒,校准前快 0.6。
    let early = run("缓冲", pid: Int(getpid()), heard: -0.6, elapsed: 0)
    expectEqual([near(early[1], 0), near(early[2], 0), near(early[3], 0)], [true, true, true],
                "回放·Plexamp 新起一首: 锚点比出声早的也对齐(\(text(early)))")
    let away = run("没人看", pid: Int(getpid()), heard: 0.512, elapsed: 0.25, away: true)
    expectEqual([near(away[1], -0.262), away[3] == 1, near(away[2], 0, 0.005), away[4] == 1], [true, true, true, true],
                "回放·Plexamp 新起一首: 没人看时不量,有人看了、还在放这首,量一次当场对齐(\(text(away)))")
    let resumed = run("没人看又暂停过", pid: Int(getpid()), heard: 0.512, elapsed: 0.25, away: true, resumed: true)
    expectEqual([near(resumed[1], 0), near(resumed[2], 0), resumed[4] == 0], [true, true, true],
                "回放·Plexamp 新起一首: 没人看时暂停、恢复过,照恢复那份走,不再量(\(text(resumed)))")
    let unknown = run("认不出进程", pid: nil, heard: 0.512, elapsed: 0.25)
    expectEqual([near(unknown[1], -0.262), near(unknown[3], 0)], [true, true],
                "回放·Plexamp 新起一首(反例): 没起校准的照会话那份走(\(text(unknown)))")
}

/// 一帧 media-control 读数:锚点 `el` 打在 `ts`,读到时已外推到 `t`。
private func frameAt(_ bundle: String, _ title: String, el: Double, ts: Double, t: Double, duration: Double,
                     playing: Bool = true) -> MediaControlSnapshot {
    mediaControl(bundle, title, anchor: el, elapsed: playing ? el + (t - ts) : el, duration: duration, playing: playing)
}

/// Spotube 5.x 从专辑页点播整首不报时长,会话位置照样准:歌词按它走,进度条没有总长;6.x 照旧等有时长的那一拍。
/// 自然连播那份位置是 −0.045(录到的),自己跳转后头一两拍还会读到跳转前的旧位置。
@MainActor
private func replaySpotubeWithoutDuration() {
    let id = PlaybackPlayer.spotube.bundleIdentifier
    let before = MediaControlClient.reportingClient(forBundleID: id)
    defer { MediaControlClient.noteReportingClient(before ?? id, forBundleID: id) }
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "nil" }
    func frame(_ title: String, _ el: Double, _ ts: Double, _ t: Double, duration: Double = 0, playing: Bool = true) -> MediaControlSnapshot {
        frameAt(id, title, el: el, ts: ts, t: t, duration: duration, playing: playing)
    }
    MediaControlClient.noteReportingClient(id, forBundleID: id)
    do {
        let rig = ReplayRig("spotube6-nodur")
        for t in [0.1, 2] { rig.tick(frame("甲", 0, 0, t), at: at(t)) }
        expectEqual(fmt(rig.shown(at: at(3))), "nil", "回放·Spotube 6.x 没有时长: 照旧等有时长的那一拍")
    }
    MediaControlClient.noteReportingClient(SpotubePlayerInfo.legacyBundleID, forBundleID: id)
    let rig = ReplayRig("spotube5-nodur")
    var shown: [String] = []
    func note(_ t: Double) { shown.append(fmt(rig.shown(at: at(t)))) }
    for t in [0.4, 2] { rig.tick(frame("甲", 0.344, 0, t), at: at(t)) }
    note(3)
    expectEqual(ProgressAnchor.shownDurationMs(anchor: rig.source.anchor, playingDurationMs: nil), nil, "回放·Spotube 5.x 没有时长: 不虚构总时长")
    rig.source.replaySentSeek(toSeconds: 60, at: at(4))
    note(4)
    rig.tick(frame("甲", 0.344, 0, 4.1), at: at(4.1)); note(4.1)
    for t in [4.4, 6] { rig.tick(frame("甲", 60, 4.2, t), at: at(t)) }
    note(8)
    rig.tick(frame("甲", 65.8, 10, 10.1, playing: false), at: at(10.1)); note(14)
    rig.source.replaySentSeek(toSeconds: 20, at: at(14))
    rig.tick(frame("甲", 65.8, 10, 14.2, playing: false), at: at(14.2)); note(14.5)
    rig.tick(frame("甲", 20, 14.3, 15, playing: false), at: at(15)); note(17)
    rig.tick(frame("甲", 20, 20, 20.1), at: at(20.1)); note(21)
    expectEqual(shown, ["3.3", "60.0", "60.1", "63.8", "65.8", "20.0", "20.0", "21.0"],
                "回放·Spotube 5.x 没有时长: 开播、放歌中跳转、暂停、暂停中跳转、恢复都按会话的位置走(\(shown))")
    shown = []
    rig.tick(frame("乙", -0.045, 30, 30.01), at: at(30.01)); note(30.01); note(31)
    rig.tick(frame("乙", 0.064, 57, 57.1), at: at(57.1)); note(58)
    rig.tick(frame("乙", 0.064, 57, 59, duration: 27), at: at(59)); note(60)
    expectEqual(shown, ["0.0", "1.0", "1.1", "3.1"], "回放·Spotube 5.x 没有时长: 连播那份负数从 0 走起、单曲循环回到开头、时长晚到接着走(\(shown))")
    expectEqual(ProgressAnchor.shownDurationMs(anchor: rig.source.anchor, playingDurationMs: nil), 27000, "回放·Spotube 5.x: 时长到了就有总长")
    rig.tick(frame("丙", 0, 70, 70.1), at: at(70.1))
    for t in [70.7, 71] { rig.tick(frame("丙", 0, 70.6, t), at: at(t)) }
    let again = fmt(rig.shown(at: at(72)))
    expectEqual(again, "1.4", "回放·Spotube 5.x 没有时长: 刚开播又从头放,按新的那份起算,不过街声的钟")
}

private struct OwnSeekFrameReplayCase { let name, bundle: String; let pre: (el: Double, ts: Double, t: Double); let target, frameTs, arrive, pauseEl, pauseTs, lead: Double
                                        let aligns: Bool }

/// Lyrimuse 自己发的跳转:读到跳转帧对齐一次(录到的真实序列,时刻相对跳转发出那一刻 S)。
/// 跳转帧之后到暂停前一直没有新锚点,每 2 秒的轮询读回同一帧;对照真值是暂停帧(焦点在它身上,暂停帧就是真声)。
///  - 酷狗 Mac 版 kgmB1:10 @ S+0.240(S+0.314 到),暂停帧 25.312 @ S+15.697;修前 25.738。跳转帧超前真声 0.145,扣 0.13。
///  - 网易云 neB2:180 @ S+0.221(S+0.229 到),暂停帧 196.342 @ S+16.623;修前屏上 196.625;
///  - 汽水 sodaB1:130 @ S+0.248(S+0.258 到),暂停帧 142.591 @ S+12.840;修前 142.845。
/// 见 02 章决策 364。
@MainActor
private func replayOwnSeekFrameAligns() {
    let cases = [
        OwnSeekFrameReplayCase(name: "酷狗 Mac 版", bundle: PlaybackPlayer.kugou.bundleIdentifier, pre: (71.132, -8.627, -2.808), target: 10,
             frameTs: 0.240, arrive: 0.314, pauseEl: 25.312, pauseTs: 15.697, lead: 0.145 - LocalPlaybackSource.kugouMacOwnSeekLeadSecs,
             aligns: true),
        OwnSeekFrameReplayCase(name: "网易云", bundle: PlaybackPlayer.netease.bundleIdentifier, pre: (55.785, -10.344, -3.156), target: 180,
             frameTs: 0.221, arrive: 0.229, pauseEl: 196.342, pauseTs: 16.623, lead: 0.061, aligns: true),
        OwnSeekFrameReplayCase(name: "汽水", bundle: PlaybackPlayer.soda.bundleIdentifier, pre: (98.484, -10.146, -2.727), target: 130,
             frameTs: 0.248, arrive: 0.258, pauseEl: 142.591, pauseTs: 12.840, lead: 0.001, aligns: true),
    ]
    for c in cases {
        let rig = ReplayRig("own-seek-\(c.bundle)")
        let s0 = 1000.0
        rig.tick(frameAt(c.bundle, "跳转", el: c.pre.el, ts: s0 + c.pre.ts, t: s0 + c.pre.t, duration: 300), at: at(s0 + c.pre.t))
        rig.tick(frameAt(c.bundle, "跳转", el: c.pre.el, ts: s0 + c.pre.ts, t: s0 - 1, duration: 300), at: at(s0 - 1))
        rig.source.replaySentSeek(toSeconds: c.target, at: at(s0))
        var t = s0 + c.arrive
        while t < s0 + c.pauseTs {
            rig.tick(frameAt(c.bundle, "跳转", el: c.target, ts: s0 + c.frameTs, t: t, duration: 300), at: at(t))
            t += 2
        }
        let shown = rig.shown(at: at(s0 + c.pauseTs))
        let want = c.aligns ? c.pauseEl + c.lead : c.target + c.pauseTs
        expectEqual(near(shown, want, 0.02), true,
                    "回放·\(c.name) 自己跳转: \(c.aligns ? "读到跳转帧对齐" : "不在名单里,照旧按发出那一刻外推"),暂停那一刻屏上 \(shown.map { String(format: "%.3f", $0) } ?? "nil")(真值 \(c.pauseEl))")
    }
}

/// 反例:同样的序列,不在名单里的(Reamp)、跳转帧对不上目标的(播放器里同时又拖到别处)照旧不挪;跳转帧超过 12 秒才到的也不认。
@MainActor
private func replayOwnSeekFrameOthersUnchanged() {
    let s0 = 1000.0
    func run(_ name: String, bundle: String, frameEl: Double, arrive: Double) -> Double? {
        let rig = ReplayRig("own-seek-other-\(name)")
        rig.tick(frameAt(bundle, "跳转", el: 55.785, ts: s0 - 10.344, t: s0 - 3.156, duration: 300), at: at(s0 - 3.156))
        rig.tick(frameAt(bundle, "跳转", el: 55.785, ts: s0 - 10.344, t: s0 - 1, duration: 300), at: at(s0 - 1))
        rig.source.replaySentSeek(toSeconds: 180, at: at(s0))
        rig.tick(frameAt(bundle, "跳转", el: frameEl, ts: s0 + arrive - 0.008, t: s0 + arrive, duration: 300), at: at(s0 + arrive))
        return rig.shown(at: at(s0 + arrive))
    }
    let kugouMac = PlaybackPlayer.kugou.bundleIdentifier
    let reamp = run("reamp", bundle: PlaybackPlayer.reamp.bundleIdentifier, frameEl: 180, arrive: 0.229)
    expectEqual(near(reamp, 180.229, 0.005), true,
                "回放·Reamp 自己跳转(反例): 不在名单里,跳转帧不对齐,屏上仍从发出那一刻按目标外推(\(reamp.map { String(format: "%.3f", $0) } ?? "nil"))")
    // 酷狗 Mac 版认作跳转帧要扣 0.13,扣没扣看得出来;不认时照原来的分支走(差 0.9 秒走伺服、差 12 秒当拖动采信读数)。
    let elsewhere = run("elsewhere", bundle: kugouMac, frameEl: 180.9, arrive: 0.229)
    expectEqual(near(elsewhere, 180.229, 0.005), true,
                "回放·酷狗 Mac 版 跳转帧对不上目标(反例): 不当跳转帧、不扣 0.13(\(elsewhere.map { String(format: "%.3f", $0) } ?? "nil"))")
    let late = run("late", bundle: kugouMac, frameEl: 180, arrive: 12.5)
    expectEqual(near(late, 180.008, 0.005), true,
                "回放·酷狗 Mac 版 跳转帧 12 秒后才到(反例): 过了窗口不认,当拖动采信读数、不扣 0.13(\(late.map { String(format: "%.3f", $0) } ?? "nil"))")
}

private struct QQOwnSeekReplayRun { let name: String; let target, frameEl, frameTs, arrive: Double; let later: (el: Double, ts: Double)? }

/// QQ 自己跳转(qqB1～3 真机,静音抽头电平包络互相关定真值):发出后声音 0.40～0.46 秒在目标(带小数)上响起;
/// 跳转帧进度是目标下取整、时间戳离发出 0.20～0.69 秒不等,之后的整秒锚点跟正常播放一样(qqB2 那份 39 对真声只差 +0.07)。
/// 正常恢复(对照)屏上比参照快 0.09～0.15,跳转轮要跟它一样才算对齐:屏上 = 目标 + (t − 发出) − 0.33。
/// 修前按发出那一刻起算,整段快 0.33;别按跳转帧时间戳 + 取整差整段对齐,那样会慢 0.2～0.7。
/// 见 02 章决策 364。
@MainActor
private func replayQQOwnSeekStartDelay() {
    let runs = [QQOwnSeekReplayRun(name: "qqB1", target: 31.4, frameEl: 31, frameTs: 0.687, arrive: 0.695, later: nil),
                QQOwnSeekReplayRun(name: "qqB2", target: 36.7, frameEl: 36, frameTs: 0.676, arrive: 0.685, later: (39, 2.627)),
                QQOwnSeekReplayRun(name: "qqB3", target: 42.3, frameEl: 42, frameTs: 0.202, arrive: 0.215, later: nil)]
    let delay = LocalPlaybackSource.qqOwnSeekStartDelaySecs
    expectEqual(delay, 0.33, "QQ 自己跳转: 起播延迟 0.33")
    for r in runs {
        let rig = ReplayRig("qq-own-seek-\(r.name)")
        let s0 = 1000.0
        func q(_ el: Double, _ ts: Double, _ t: Double) {
            rig.tick(frameAt(qqID, "抓住我", el: el, ts: s0 + ts, t: s0 + t, duration: 240), at: at(s0 + t))
        }
        q(80, -5, -3)
        q(80, -5, -1)
        rig.source.replaySentSeek(toSeconds: r.target, at: at(s0))
        let atSend = rig.shown(at: at(s0))
        expectEqual(near(atSend, r.target - delay, 0.005) && abs(rig.source.replayTrackPosSeconds - (r.target - delay)) < 0.005, true,
                    "回放·QQ 自己跳转 \(r.name): 发出那一刻锚点和解算位置都按目标 − 0.33 重锚(屏上 \(atSend.map { String(format: "%.3f", $0) } ?? "nil") 解算 \(String(format: "%.3f", rig.source.replayTrackPosSeconds)))")
        var worst = 0.0
        for t in [r.arrive, r.arrive + 2, r.arrive + 4, r.arrive + 6, r.arrive + 8, r.arrive + 10] {
            if let later = r.later, t >= later.ts { q(later.el, later.ts, t) } else { q(r.frameEl, r.frameTs, t) }
            let want = r.target + t - delay
            worst = max(worst, abs((rig.shown(at: at(s0 + t)) ?? -99) - want))
        }
        expectEqual(worst <= 0.03, true,
                    "回放·QQ 自己跳转 \(r.name): 跳转帧、之后的整秒锚点都不把屏上拽走,整段 = 目标 + t − 0.33(最大差 \(String(format: "%.3f", worst)))")
    }
    // 反例:暂停中发的跳转不扣(声音要等恢复才出,恢复那一拍按读数另算),屏上和解算位置都停在目标上。
    do {
        let rig = ReplayRig("qq-own-seek-paused")
        let s0 = 1000.0
        rig.tick(frameAt(qqID, "抓住我", el: 80, ts: s0 - 5, t: s0 - 3, duration: 240), at: at(s0 - 3))
        rig.tick(frameAt(qqID, "抓住我", el: 82, ts: s0 - 1, t: s0 - 1, duration: 240, playing: false), at: at(s0 - 1))
        rig.source.replaySentSeek(toSeconds: 31.4, at: at(s0))
        let shownPaused = rig.shown(at: at(s0 + 1))
        expectEqual(near(shownPaused, 31.4, 0.005) && abs(rig.source.replayTrackPosSeconds - 31.4) < 0.005, true,
                    "回放·QQ 暂停中自己跳转(反例): 不扣起播延迟,停在 31.4(屏上 \(shownPaused.map { String(format: "%.3f", $0) } ?? "nil") 解算 \(String(format: "%.3f", rig.source.replayTrackPosSeconds)))")
    }
}

/// QQ 暂停中自己跳转(真机,《天生一对》):目标 88.727,0.27 秒后它自己放起来、报 88 秒,0.35 秒停回去、报 88 秒。
/// 屏上要一直停在 88.727 上;按读数走会停在 88.55,落到上一句。
@MainActor
private func replayQQPausedSeekStaysAtTarget() {
    let s0 = 1000.0, target = 88.727
    func q(_ rig: ReplayRig, _ el: Double, _ ts: Double, _ t: Double, playing: Bool) {
        rig.tick(frameAt(qqID, "天生一对", el: el, ts: s0 + ts, t: s0 + t, duration: 240, playing: playing), at: at(s0 + t))
    }
    func paused(_ name: String) -> ReplayRig {
        let rig = ReplayRig(name)
        q(rig, 87, -7, -5, playing: true)
        rig.source.replayPlayerStateEvent(at: at(s0 - 3), freeze: true)
        q(rig, 87, -7, -2.9, playing: false)
        return rig
    }
    let rig = paused("qq-paused-seek")
    rig.source.replaySentSeek(toSeconds: target, at: at(s0))
    q(rig, 88, 0.1, 0.375, playing: true)
    let whileStarted = rig.source.replayPositionMs(at: at(s0 + 0.9))
    q(rig, 88, 0.1, 1.0, playing: false)
    q(rig, 88, 0.6, 3.0, playing: false)
    expectEqual([whileStarted, rig.source.replayPositionMs(at: at(s0 + 9))], [88_727, 88_727],
                "回放·QQ 暂停中自己跳转: 它自己放起来、停回去,屏上都停在目标上")
    let stays = paused("qq-paused-seek-stays")
    stays.source.replaySentSeek(toSeconds: target, at: at(s0))
    q(stays, 88, 0.1, 0.375, playing: true)
    let hold = LocalPlaybackSource.pausedSeekHoldSecs
    q(stays, 88, 0.1, hold + 0.1, playing: true)
    expectEqual((stays.source.replayPositionMs(at: at(s0 + hold + 1.1)) ?? 0) > 91_000, true,
                "回放·QQ 暂停中自己跳转(反例): 没停回去,过了 \(hold) 秒照在放走")
    // 用户在那一截里用媒体键恢复:读数被挡住,到点要再读一轮,每次跳转只排一次;停着的读数、没跳过的不排。
    let resumed = paused("qq-paused-seek-resumed")
    let playingFrame = frameAt(qqID, "天生一对", el: 88, ts: s0 + 1, t: s0 + 1.2, duration: 240, playing: true)
    let pausedFrame = frameAt(qqID, "天生一对", el: 88, ts: s0 + 1, t: s0 + 1.1, duration: 240, playing: false)
    let beforeSeek = resumed.source.pausedSeekRecheckDelay(playingFrame, now: at(s0 - 1))
    resumed.source.replaySentSeek(toSeconds: target, at: at(s0))
    let delays = [beforeSeek, resumed.source.pausedSeekRecheckDelay(pausedFrame, now: at(s0 + 1.1)),
                  resumed.source.pausedSeekRecheckDelay(playingFrame, now: at(s0 + 1.2)),
                  resumed.source.pausedSeekRecheckDelay(playingFrame, now: at(s0 + 1.4))]
    expectEqual([delays[0] == nil, delays[1] == nil, delays[2].map { 1.2 + $0 > hold && 1.2 + $0 < hold + 0.2 } ?? false, delays[3] == nil],
                [true, true, true, true], "回放·QQ 暂停中自己跳转: 挡掉在放的读数时到点再读一轮,每次跳转一次")
    resumed.source.replaySentSeek(toSeconds: target + 10, at: at(s0 + 5))
    expectEqual(resumed.source.pausedSeekRecheckDelay(playingFrame, now: at(s0 + 5.3)) != nil, true,
                "回放·QQ 暂停中自己跳转: 再跳一次再排一次")
    let pressed = paused("qq-paused-seek-play")
    pressed.source.replaySentSeek(toSeconds: target, at: at(s0))
    expectEqual([pressed.source.endPausedSeekHold(now: at(s0 + 0.3)), pressed.source.endPausedSeekHold(now: at(s0 + 0.31))], [true, false],
                "回放·QQ 暂停中自己跳转: 那一截里按播放要发「播放」,再按一次照常切换")
    q(pressed, 88, 0.1, 0.375, playing: true)
    expectEqual((pressed.source.replayPositionMs(at: at(s0 + 1.375)) ?? 0) > 89_000, true, "回放·QQ 暂停中自己跳转(反例): 用户自己按了播放就照在放走")
    let late = paused("qq-paused-seek-late")
    late.source.replaySentSeek(toSeconds: target, at: at(s0))
    expectEqual(late.source.endPausedSeekHold(now: at(s0 + hold + 0.1)), false, "回放·QQ 暂停中自己跳转(反例): 过了那一截按播放照常切换")
}

/// 别的暂停中跳转会自己放起来的播放器(Pine Player、汽水音乐):放起来那一截照停在目标上,停回去后不动;没停回去的到点照在放走;
/// 不在名单里的(Cog)在放就是在放。
@MainActor
private func replayPausedSeekHoldOtherPlayers() {
    for (player, holds) in [(PlaybackPlayer.pinePlayer, true), (.soda, true), (.cog, false)] {
        let rig = ReplayRig("paused-seek-\(player.rawValue)"), id = player.bundleIdentifier
        func frame(_ el: Double, _ t: Double, playing: Bool) {
            rig.tick(mediaControl(id, "甲", anchor: el, elapsed: el, duration: 240, playing: playing), at: at(t))
        }
        for t in [0.0, 2] { frame(43, t, playing: false) }
        rig.source.replaySentSeek(toSeconds: 70.7, at: at(3))
        frame(70.7, 3.4, playing: true)
        let whileStarted = near(rig.shown(at: at(4.4)), 70.7, 0.01)
        frame(70.7, 4.5, playing: false)
        expectEqual([whileStarted, near(rig.shown(at: at(9)), 70.7, 0.01)], [holds, true],
                    "回放·暂停中自己跳转(\(player.rawValue)): 自己放起来那一截\(holds ? "照停在目标上" : "照在放走"),停下后在目标上")
    }
}

/// 自己跳转之后马上换歌:新歌开头的读数离上一首的旧位置更近,不能当成上一首跳转前的旧读数丢掉。
@MainActor
private func replayOwnSeekThenTrackChange() {
    func frame(_ rig: ReplayRig, _ title: String, _ el: Double, _ t: Double, playing: Bool) {
        rig.tick(mediaControl(PlaybackPlayer.netease.bundleIdentifier, title, anchor: el, elapsed: el, duration: 240, playing: playing), at: at(t))
    }
    let stopped = ReplayRig("own-seek-next-track-paused")
    for t in [0.0, 2] { frame(stopped, "甲", 50, t, playing: false) }
    stopped.source.replaySentSeek(toSeconds: 200, at: at(3))
    frame(stopped, "甲", 50, 3.2, playing: false)
    expectEqual(near(stopped.shown(at: at(3.2)), 200), true, "回放·自己跳转: 同一首里更像跳转前的读数照旧不收")
    frame(stopped, "乙", 0, 3.7, playing: false)
    expectEqual(near(stopped.shown(at: at(3.7)), 0), true, "回放·自己跳转后换歌(暂停中): 新歌停在自己的开头,不停在上一首的跳转目标上")
    let running = ReplayRig("own-seek-next-track-playing")
    for t in [0.0, 2] { frame(running, "甲", 50 + t, t, playing: true) }
    running.source.replaySentSeek(toSeconds: 200, at: at(3))
    frame(running, "乙", 0, 3.4, playing: true)
    frame(running, "乙", 20, 3.9, playing: true)
    expectEqual(near(running.shown(at: at(3.9)), 20, 0.1), true, "回放·自己跳转后换歌(在放): 新歌里又拖了一下照收")
}

/// 按「下一首」时新歌的歌名落在没在放的那一帧:停在新歌自己的开头,不停在上一首的位置;随后放起来从开头走。见 02 章决策 413。
@MainActor
private func replayTrackChangeLandsWhilePaused() {
    for (name, bundle, frozen) in [("qq", PlaybackPlayer.qqMusic.bundleIdentifier, false), ("qq-event", PlaybackPlayer.qqMusic.bundleIdentifier, true),
                                   ("netease", PlaybackPlayer.netease.bundleIdentifier, true)] {
        let rig = ReplayRig("next-track-lands-paused-\(name)")
        for t in stride(from: 0.0, through: 10, by: 2) {
            rig.tick(mediaControl(bundle, "甲", anchor: 80, elapsed: 80 + t, duration: 281), at: at(t))
        }
        if frozen { rig.source.replayPlayerStateEvent(at: at(10.4), freeze: true) }
        rig.tick(mediaControl(bundle, "乙", anchor: 0, elapsed: 0, duration: 271, playing: false), at: at(10.5))
        let landed = rig.shown(at: at(10.5))
        expectEqual(near(landed, 0, 0.05), true,
                    "回放·换歌落在没在放的一帧(\(name)): 停在新歌的开头(\(landed.map { String(format: "%.3f", $0) } ?? "nil"))")
        for (t, el) in [(10.9, 0.3), (12.0, 1.4), (13.0, 2.4)] {
            rig.tick(mediaControl(bundle, "乙", anchor: 0, elapsed: el, duration: 271), at: at(t))
        }
        let later = rig.shown(at: at(13))
        expectEqual((later ?? 99) < 3.5, true,
                    "回放·换歌落在没在放的一帧(\(name)): 放起来从新歌开头走(\(later.map { String(format: "%.3f", $0) } ?? "nil"))")
    }
}

/// Spotify 自己跳转(00:01:25 那一轮):发出后约 0.45 秒钟退回(raw 150.171 对 predicted 150.451),修前按 resync 清偏置、
/// 屏上 = 自己的钟,暂停时快 0.19;修后 ownSeek 档的偏置留着。暂停后学进 ownSeek 档,不碰 seek 档。见 02 章决策 364。
@MainActor
private func replaySpotifyOwnSeekResyncKeepsLead() {
    let rig = ReplayRig("spotify-own-seek")
    let lead = LocalPlaybackSource.spotifyStartLeadPrior(.ownSeek)
    expectEqual(lead, 0.2, "Spotify 自己跳转: 冷启动先验 0.2")
    rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 120.12, duration: 427), at: at(0))
    rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 122.12, duration: 427), at: at(2))
    rig.source.replaySentSeek(toSeconds: 150, at: at(2))
    expectEqual(near(rig.source.replayReportedBiasSecs, lead, 0.001), true, "回放·Spotify 自己跳转: 发出即按 ownSeek 档扣")
    rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 150.171, duration: 427), at: at(2.451))
    expectEqual(near(rig.source.replayReportedBiasSecs, lead, 0.001), true, "回放·Spotify 自己跳转: 钟退回那一拍偏置留着")
    expectEqual(near(rig.shown(at: at(2.451)), 150.171 - lead), true,
                "回放·Spotify 自己跳转: 屏上 = 自己的钟 − ownSeek 档(\(rig.shown(at: at(2.451)).map { String(format: "%.3f", $0) } ?? "nil"))")
    for t in stride(from: 4.451, through: 18.451, by: 2) {
        rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 150.171 + (t - 2.451), duration: 427), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(18.451)), 150.171 + 16 - lead), true, "回放·Spotify 自己跳转: 之后一直扣着")
    rig.source.replayPlayerStateEvent(at: at(19.0), freeze: true)
    rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 166.72 - lead + 0.1, duration: 427, playing: false), at: at(19.1))
    rig.source.replayResumeSignal(at: at(30))
    rig.tick(spotify("Untitled", artist: "D'Angelo", raw: 166.72 - lead + 0.1 + 0.6, duration: 427), at: at(30.3))
    expectEqual(rig.startLeadTable[SpotifyStartKindKey.ownSeek] != nil && rig.startLeadTable[SpotifyStartKindKey.seek] == nil, true,
                "回放·Spotify 自己跳转: 暂停样本学进 ownSeek 档,不碰 Spotify 里拖动那一档(\(rig.startLeadTable))")
    // 反例:不是自己跳转之后的钟退回(在 Spotify 里拖动那一档)照旧清偏置。
    expectEqual([LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .ownSeek, sinceSeek: 0.45),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .ownSeek, sinceSeek: 3.0),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .ownSeek, sinceSeek: 3.2),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .ownSeek, sinceSeek: nil),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .seek, sinceSeek: 0.45),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: .fresh, sinceSeek: 0.45),
                 LocalPlaybackSource.resyncKeepsOwnSeekBias(startKind: nil, sinceSeek: 0.45)],
                [true, true, false, false, false, false, false],
                "Spotify 钟退回: 只有自己跳转后 3 秒内、ownSeek 档那次留偏置")
}

/// Spotify 的冻结值比声音停下的地方早约 0.27 秒。模型照真声实测(02 章决策 381):停声在暂停命令后 0.264 秒,恢复从停声处接着放,
/// 自己的钟恢复后领先真声 0.035、跳转后落后 0.08。内建输出时在放、暂停、恢复都贴着真声;蓝牙照冻结值那套钟。
@MainActor
private func replaySpotifyPauseTail() {
    let builtIn = AudioOutputRoute.Current(uid: "BuiltInSpeakerDevice", name: "", transport: .builtIn)
    let bluetooth = AudioOutputRoute.Current(uid: "90-62:output", name: "", transport: .bluetooth)
    let tail = LocalPlaybackSource.spotifyPauseTailSecs
    func humble(_ raw: Double, playing: Bool = true) -> MediaControlSnapshot {
        spotify("HUMBLE.", artist: "Kendrick Lamar", raw: raw, duration: 177, playing: playing)
    }
    func text(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    /// 放到 10 秒暂停、20 秒恢复、30 秒 Lyrimuse 自己跳到 62.6、40 秒再暂停,各时刻屏上位置减真声。
    func errors(_ rig: ReplayRig) -> [String: Double] {
        var out: [String: Double] = [:]
        func note(_ name: String, _ t: Double, _ sound: Double) { out[name] = (rig.shown(at: at(t)) ?? -99) - sound }
        for t in stride(from: 0.0, through: 8, by: 2) { rig.tick(humble(t + 0.1), at: at(t)) }
        rig.source.replayPlayerStateEvent(at: at(10.264), freeze: true)
        rig.tick(humble(10.1, playing: false), at: at(10.3))
        rig.tick(humble(10.1, playing: false), at: at(12.3))
        note("暂停", 12.3, 10.364)
        rig.source.replayResumeSignal(at: at(20))
        rig.tick(humble(10.364 + 0.36 + 0.035), at: at(20.36))
        for t in stride(from: 22.36, through: 28.36, by: 2) { rig.tick(humble(10.364 + (t - 20) + 0.035), at: at(t)) }
        note("恢复后", 28.36, 10.364 + 8.36)
        rig.source.replaySentSeek(toSeconds: 62.6, at: at(30))
        for t in [30.45, 32.45, 34.45, 36.45, 38.45] { rig.tick(humble(62.6 + (t - 30.396)), at: at(t)) }
        note("自己跳转后", 38.45, 62.6 + (38.45 - 30.396) + 0.08)
        rig.source.replayPlayerStateEvent(at: at(40.264), freeze: true)
        rig.tick(humble(62.6 + 9.604, playing: false), at: at(40.3))
        rig.source.replayResumeSignal(at: at(50))
        rig.tick(humble(62.6 + 9.604 + 0.264 + 0.36 + 0.035), at: at(50.36))
        return out
    }
    let speaker = ReplayRig("spotify-tail-builtin", route: builtIn)
    let onSpeaker = errors(speaker)
    expectEqual(onSpeaker.values.allSatisfy { abs($0) <= 0.11 }, true,
                "回放·Spotify 内建输出: 暂停、恢复后、自己跳转后都贴着真声(\(onSpeaker.mapValues { text($0) }))")
    expectEqual(near(speaker.startLeadTable[SpotifyStartKindKey.ownSeek], 0.23, 0.02), true,
                "回放·Spotify 内建输出: 暂停样本照旧按冻结值那套钟学进共用的表(\(speaker.startLeadTable))")

    let earbuds = ReplayRig("spotify-tail-bluetooth", route: bluetooth)
    let onEarbuds = errors(earbuds)
    expectEqual(onEarbuds.values.allSatisfy { $0 <= -0.2 && $0 >= -0.32 }, true,
                "回放·Spotify 蓝牙输出: 照旧停在冻结值、恢复后从冻结值接着走(\(onEarbuds.mapValues { text($0) }))")
    expectEqual(near(earbuds.startLeadTable[SpotifyStartKindKey.ownSeek], speaker.startLeadTable[SpotifyStartKindKey.ownSeek] ?? -1, 0.02), true,
                "回放·Spotify 蓝牙输出: 同一次暂停学到的值跟内建输出一样(\(earbuds.startLeadTable))")

    // 暂停中拖到别处:恢复时声音从新位置起放,没有淡出那一截。
    let dragged = ReplayRig("spotify-tail-paused-seek", route: builtIn)
    dragged.tick(humble(5.1), at: at(0))
    dragged.tick(humble(7.1), at: at(2))
    dragged.source.replayPlayerStateEvent(at: at(3), freeze: true)
    dragged.tick(humble(7.84, playing: false), at: at(3.1))
    expectEqual(near(dragged.shown(at: at(3.1)), 7.84 + tail, 0.002), true, "回放·Spotify 内建输出: 暂停停在声音停下的地方")
    dragged.tick(humble(90, playing: false), at: at(5))
    expectEqual(near(dragged.shown(at: at(5)), 90, 0.002), true, "回放·Spotify 内建输出: 暂停中拖过,停在新读数上不补")

    // 放着时换输出:当场换口径,之后几拍不当成钟对齐、不来回跳。
    let switched = ReplayRig("spotify-tail-route-change", route: builtIn)
    for t in stride(from: 0.0, through: 8, by: 2) { switched.tick(humble(t + 0.1), at: at(t)) }
    let before = switched.shown(at: at(9)) ?? -1
    switched.source.replayOutputRoute(bluetooth)
    expectEqual(near(switched.shown(at: at(9)), before - tail, 0.002), true, "回放·Spotify 换到蓝牙: 当场退回冻结值那套钟")
    for t in stride(from: 10.0, through: 14, by: 2) { switched.tick(humble(t + 0.1), at: at(t)) }
    expectEqual(near(switched.shown(at: at(15)), before + 6 - tail, 0.005), true, "回放·Spotify 换到蓝牙: 之后接着走,偏置没被清掉")
    switched.source.replayOutputRoute(builtIn)
    expectEqual(near(switched.shown(at: at(15)), before + 6, 0.005), true, "回放·Spotify 换回内建: 位置回到原来那套")
    switched.source.replayPlayerStateEvent(at: at(16), freeze: true)
    switched.tick(humble(15.84, playing: false), at: at(16.1))
    switched.source.replayOutputRoute(bluetooth)
    expectEqual(near(switched.shown(at: at(17)), 15.84, 0.002), true, "回放·Spotify 停着时换到蓝牙: 退回冻结值")

    // 反例:别的播放器在内建输出上照旧停在冻结值。
    let other = ReplayRig("spotify-tail-other-player", route: builtIn)
    func music(_ raw: Double, playing: Bool = true) -> MediaControlSnapshot {
        .forReplay(title: "HUMBLE.", artist: "Kendrick Lamar", duration: 177, elapsedTime: raw, playing: playing,
                   bundleIdentifier: PlaybackPlayer.appleMusic.bundleIdentifier, anchorElapsedTime: nil)
    }
    other.tick(music(5), at: at(0))
    other.tick(music(7), at: at(2))
    other.source.replayPlayerStateEvent(at: at(3), freeze: true)
    other.tick(music(7.9, playing: false), at: at(3.1))
    expectEqual(near(other.shown(at: at(3.1)), 7.9, 0.002), true, "回放·Apple Music 内建输出: 停在它报的冻结值")
    expectEqual([LocalPlaybackSource.spotifyPauseTail(transport: .builtIn, rate: 1), LocalPlaybackSource.spotifyPauseTail(transport: .builtIn, rate: 1.5),
                 LocalPlaybackSource.spotifyPauseTail(transport: .bluetooth, rate: 1), LocalPlaybackSource.spotifyPauseTail(transport: .airPlay, rate: 1),
                 LocalPlaybackSource.spotifyPauseTail(transport: .usb, rate: 1), LocalPlaybackSource.spotifyPauseTail(transport: .display, rate: 1),
                 LocalPlaybackSource.spotifyPauseTail(transport: nil, rate: 1)],
                [tail, 0, 0, 0, 0, 0, 0], "Spotify 淡出量: 只在内建输出、原速时补")
}

/// 桌面版 Spotify 遥控别的设备:只对本机声音成立的几样修正都停掉,一回到本机出声就恢复。
@MainActor
private func replaySpotifyRemotePlayback() {
    func song(_ raw: Double, title: String = "FEAR.", playing: Bool = true) -> MediaControlSnapshot {
        spotify(title, artist: "Kendrick Lamar", raw: raw, duration: 460, playing: playing)
    }
    let builtIn = AudioOutputRoute.Current(uid: "BuiltInSpeakerDevice", name: "", transport: .builtIn)
    func text(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let rig = ReplayRig("spotify-remote", route: builtIn)
    rig.defaults.set(["fresh": 0.5, "gapless": 0.5, "seek": 0.5, "ownSeek": 0.5], forKey: "np:spotifyStartLeadByKind")
    rig.defaults.set(4, forKey: "np:spotifyStartLeadSchema")
    let table = rig.startLeadTable
    // 本机先放着:开播领先量照扣。
    for t in stride(from: 0.0, through: 6, by: 2) { rig.tick(song(t + 0.1), at: at(t)) }
    expectEqual((rig.shown(at: at(6)) ?? 99) < 6.0, true, "回放·Spotify 本机出声: 开播领先量照扣(\(text(rig.shown(at: at(6)))))")
    // 转到别的设备上放。
    rig.spotifyOutput = .silent
    for t in stride(from: 8.0, through: 14, by: 2) { rig.tick(song(t + 0.1), at: at(t)) }
    expectEqual(near(rig.shown(at: at(15)), 15.1, 0.005), true, "回放·Spotify 遥控: 偏置清掉、照读数走(\(text(rig.shown(at: at(15)))))")
    rig.source.replayPlayerStateEvent(at: at(16), freeze: true)
    rig.tick(song(15.8, playing: false), at: at(16.3))
    expectEqual(near(rig.shown(at: at(17)), 15.8, 0.002), true, "回放·Spotify 遥控: 暂停不补本机淡出量(\(text(rig.shown(at: at(17)))))")
    rig.source.replayResumeSignal(at: at(20))
    rig.tick(song(16.6), at: at(20.4))
    expectEqual(near(rig.shown(at: at(20.4)), 16.6, 0.005), true, "回放·Spotify 遥控: 恢复播放头一拍就照读数走(\(text(rig.shown(at: at(20.4)))))")
    rig.tick(song(18.2), at: at(22))
    expectEqual(near(rig.shown(at: at(22)), 18.2, 0.005), true, "回放·Spotify 遥控: 恢复播放不把差值折成偏置(\(text(rig.shown(at: at(22)))))")
    rig.tick(song(0.4, title: "GOD."), at: at(30))
    expectEqual(near(rig.shown(at: at(30)), 0.4, 0.005), true, "回放·Spotify 遥控: 换歌不扣开播领先量(\(text(rig.shown(at: at(30)))))")
    // 换歌后放一阵再暂停:本机出声时这就是一条开播领先量样本。
    for t in stride(from: 32.0, through: 38, by: 2) { rig.tick(song(t - 29.6, title: "GOD."), at: at(t)) }
    rig.source.replayPlayerStateEvent(at: at(40), freeze: true)
    rig.tick(song(10.1, title: "GOD.", playing: false), at: at(40.1))
    rig.tick(song(10.1, title: "GOD.", playing: false), at: at(42))
    rig.source.replayResumeSignal(at: at(44))
    rig.tick(song(10.5, title: "GOD."), at: at(44.4))
    expectEqual(rig.startLeadTable, table, "回放·Spotify 遥控: 暂停样本不学进领先量表")
    // 切回本机:换歌起照旧扣。
    rig.spotifyOutput = .outputting
    rig.tick(song(12.1, title: "GOD."), at: at(46))
    rig.tick(song(0.1, title: "DUCKWORTH."), at: at(50))
    expectEqual((rig.shown(at: at(54)) ?? 99) < 4.0, true, "回放·Spotify 切回本机: 开播领先量恢复(\(text(rig.shown(at: at(54)))))")

    // 判据本身。每拍 (秒, 位置, 出声状态),返回走完是不是在遥控。
    func remote(_ beats: [(Double, Double, ProcessAudioOutput.OutputState)]) -> Bool {
        var d = SpotifyRemotePlayback()
        for (t, raw, out) in beats { _ = d.update(key: "k", raw: raw, playing: true, output: out, now: at(t)) }
        return d.isRemote
    }
    expectEqual([remote([(0, 0, .silent), (1, 1, .silent), (2, 2, .silent)]),
                 remote([(0, 0, .silent), (1, 1, .silent), (2, 2, .silent), (3, 3, .silent), (4, 4, .silent)]),
                 remote([(0, 0, .noAudioObject), (2, 2, .noAudioObject), (4, 4, .noAudioObject)]),
                 remote([(0, 0, .unavailable), (2, 2, .unavailable), (4, 4, .unavailable), (6, 6, .unavailable)]),
                 remote([(0, 0, .silent), (2, 0, .silent), (4, 0, .silent), (6, 0, .silent)]),
                 remote([(0, 0, .silent), (1, 1, .silent), (2, 2, .outputting), (3, 3, .silent), (4, 4, .silent)]),
                 remote([(0, 0, .silent), (2, 2, .silent), (4, 4, .silent), (5, 5, .outputting)])],
                [false, true, true, false, false, false, false],
                "Spotify 遥控判据: 位置在走、连着 3 秒没出声才算;读不到、缓冲不动、一出声都不算")
}

private enum SpotifyStartKindKey {
    static let ownSeek = LocalPlaybackSource.SpotifyStartKind.ownSeek.rawValue
    static let seek = LocalPlaybackSource.SpotifyStartKind.seek.rawValue
}

/// Amazon Music 焦点被别的 App 占走(浏览器里开视频)时,回退按 bundle id 单问到的那份换成日志时钟(`withPlayerClock`),
/// 屏上接着走;单问那份原样(没有进度)交下去的话,62 秒那拍起屏上从 0 重新走。真值 = 开播后的秒数。
@MainActor
private func replayAmazonFocusFallbackKeepsLogClock() {
    let rig = ReplayRig("amazon-focus-fallback")
    let amazonID = PlaybackPlayer.amazonMusic.bundleIdentifier
    func clocked(_ t: Double) -> MediaControlSnapshot {
        .forReplay(title: "夜曲", artist: "周杰伦", duration: 226, elapsedTime: t, playing: true,
                   bundleIdentifier: amazonID, anchorElapsedTime: t, capturedAt: at(t))
    }
    for t in stride(from: 2.0, through: 60, by: 2) { rig.tick(clocked(t), at: at(t)) }
    let probed = MediaControlSnapshot.forReplay(
        title: "夜曲", artist: "周杰伦", duration: 226, elapsedTime: nil, playing: true,
        bundleIdentifier: amazonID, anchorElapsedTime: nil)
    for t in stride(from: 62.0, through: 76, by: 2) { rig.tick(probed.withPlayerClock(t, capturedAt: at(t)), at: at(t)) }
    expectEqual(near(rig.shown(at: at(77)), 77, 0.1), true,
                "回放·Amazon 焦点回退: 日志时钟那份接着走(\(rig.shown(at: at(77)).map { String(format: "%.3f", $0) } ?? "nil"))")
    for t in stride(from: 78.0, through: 90, by: 2) { rig.tick(clocked(t), at: at(t)) }
    expectEqual(near(rig.shown(at: at(91)), 91, 0.1), true, "回放·Amazon 焦点回退: 焦点回来后无缝接上")
}

/// Kaset 的读数不会超前声音,恢复那一拍原样采信:换歌后先报加载(停在 0),走起来的第一拍已经是 2.67 秒;
/// 曲中暂停在 41.67,恢复时读数已经是 44.5(比冻结值多出 2 秒以上)。别的播放器这两拍都会被削到冻结值 + 2 秒。
@MainActor
private func replayKasetResumeTakesReading() {
    let rig = ReplayRig("kaset-resume")
    func kaset(_ title: String, _ elapsed: Double, playing: Bool, _ t: Double) -> MediaControlSnapshot {
        .forReplay(title: title, artist: "周杰倫", duration: 212.6, elapsedTime: elapsed, playing: playing,
                   playbackRate: playing ? 1 : 0, bundleIdentifier: kasetID, anchorElapsedTime: nil, capturedAt: at(t))
    }
    func shown(_ t: Double) -> String { rig.shown(at: at(t)).map { String(format: "%.3f", $0) } ?? "nil" }
    rig.tick(kaset("甲", 190, playing: true, 0), at: at(0))
    rig.tick(kaset("乙", 0, playing: false, 2), at: at(2))
    rig.tick(kaset("乙", 2.67, playing: true, 5), at: at(5))
    expectEqual(near(rig.shown(at: at(5)), 2.67), true, "回放·Kaset 开播: 走起来的第一拍原样采信(\(shown(5)))")
    rig.tick(kaset("乙", 41.67, playing: true, 44), at: at(44))
    rig.tick(kaset("乙", 41.67, playing: false, 46), at: at(46))
    rig.tick(kaset("乙", 44.5, playing: true, 52), at: at(52))
    expectEqual(near(rig.shown(at: at(52)), 44.5), true, "回放·Kaset 恢复: 恢复那一拍原样采信(\(shown(52)))")
}

private let kasetID = PlaybackPlayer.kaset.bundleIdentifier

/// Kaset:头两拍只有它自己的读数(比真值晚 0.165 秒);之后在走的拍位置来自内嵌网页那份会话的播放时钟(精确),第一拍
/// 就对齐真值;中间夹一拍那份时钟用不上、退回 Kaset 自己的读数(晚 0.4 秒),屏上不被拽回去;网页时钟比屏上晚不到
/// 0.1 秒时不重锚;某一拍 Kaset 的读数记早了、屏上跟着快了 0.25 秒,下一拍网页时钟把它拉回真值(前向棘轮只往前追,
/// 往回拉只有精确真值那条通道做得到)。真值 = 开播后的秒数。
@MainActor
private func replayKasetFollowsWebClock() {
    let rig = ReplayRig("kaset-web-clock")
    func kaset(_ elapsed: Double, precise: Bool, _ t: Double) -> MediaControlSnapshot {
        .forReplay(title: "太陽之子", artist: "周杰伦", duration: 418.14, elapsedTime: elapsed, playing: true,
                   bundleIdentifier: kasetID, anchorElapsedTime: nil, capturedAt: at(t), positionIsPrecise: precise ? true : nil)
    }
    func shown(_ t: Double) -> String { rig.shown(at: at(t)).map { String(format: "%.3f", $0) } ?? "nil" }
    rig.tick(kaset(1 - 0.165, precise: false, 1), at: at(1))
    rig.tick(kaset(3 - 0.165, precise: false, 3), at: at(3))
    expectEqual(near(rig.shown(at: at(3)), 2.835), true, "回放·Kaset: 只有它自己的读数时晚 0.165 秒(\(shown(3)))")
    rig.tick(kaset(5, precise: true, 5), at: at(5))
    expectEqual(near(rig.shown(at: at(5)), 5), true, "回放·Kaset: 换成网页时钟第一拍就对齐真值(\(shown(5)))")
    rig.tick(kaset(7, precise: true, 7), at: at(7))
    rig.tick(kaset(9 - 0.4, precise: false, 9), at: at(9))
    expectEqual(near(rig.shown(at: at(9.5)), 9.5), true, "回放·Kaset: 夹一拍退回它自己的读数(晚 0.4 秒)不被拽回去(\(shown(9.5)))")
    rig.tick(kaset(11 - 0.05, precise: true, 11), at: at(11))
    expectEqual(near(rig.shown(at: at(11)), 11), true, "回放·Kaset: 网页时钟只晚 0.05 秒不重锚(\(shown(11)))")
    rig.tick(kaset(13, precise: true, 13), at: at(13))
    expectEqual(near(rig.shown(at: at(13)), 13), true, "回放·Kaset: 之后照旧跟着网页时钟(\(shown(13)))")
    rig.tick(kaset(15 + 0.25, precise: false, 15), at: at(15))
    expectEqual(near(rig.shown(at: at(15)), 15.25), true, "回放·Kaset: 某一拍它自己的读数记早了,棘轮跟上去、屏上快 0.25 秒(\(shown(15)))")
    rig.tick(kaset(17, precise: true, 17), at: at(17))
    expectEqual(near(rig.shown(at: at(17)), 17), true, "回放·Kaset: 网页时钟把屏上拉回真值(\(shown(17)))")
}

private let qqID = PlaybackPlayer.qqMusic.bundleIdentifier

/// QQ 开播锚点比出声早 0.48 秒(真机《Silver Lining》:`0@T0`,1.48 秒后补 `1.000` 那个锚点,真起点 = 补的那个 − 1):
/// 补的锚点一到就对齐,之后整首按它走;开播那条一首只对齐一次,之后曲中的整秒锚点按决策 118 照常纠。网易云同一串读数照旧(对照)。
@MainActor
private func replayQQEarlyStartAnchor() {
    for (bundle, corrects) in [(qqID, true), (PlaybackPlayer.netease.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-early-start-\(corrects)")
        func shown(_ t: Double) -> String { rig.shown(at: at(t)).map { String(format: "%.3f", $0) } ?? "nil" }
        rig.tick(mediaControl(bundle, "Silver Lining", anchor: 0, elapsed: 0.4, duration: 233), at: at(0.4))
        for t in stride(from: 1.6, through: 20, by: 2) {
            rig.tick(mediaControl(bundle, "Silver Lining", anchor: 1, elapsed: 1 + (t - 1.48), duration: 233), at: at(t))
        }
        if corrects {
            expectEqual(near(rig.shown(at: at(20)), 19.52), true, "回放·QQ 开播早打: 补的锚点一到就对齐(\(shown(20)))")
            for t in stride(from: 21.6, through: 26, by: 2) {
                rig.tick(mediaControl(bundle, "Silver Lining", anchor: 20, elapsed: 20 + (t - 20.88), duration: 233), at: at(t))
            }
            expectEqual(near(rig.shown(at: at(26)), 25.12, 0.02), true, "回放·QQ 开播早打: 之后曲中的整秒锚点照常纠(\(shown(26)))")
        } else {
            expectEqual(near(rig.shown(at: at(20)), 20), true, "回放·网易云: 同一串读数照旧按开播锚点走(\(shown(20)))")
        }
    }
}

/// QQ 开播早打那条只管「从开播锚点一路外推下来」的歌:中途接手(App 重启时歌已经放到 50 秒)的不动;
/// 起点准时、整秒跳变那一刻少报一秒(落后整 1 秒)的锚点也不采信。
@MainActor
private func replayQQEarlyStartGates() {
    let midway = ReplayRig("qq-early-start-midway")
    midway.tick(mediaControl(qqID, "哎呀 爱呀", anchor: 50, elapsed: 50, duration: 192), at: at(0))
    midway.tick(mediaControl(qqID, "哎呀 爱呀", anchor: 51, elapsed: 51.6, duration: 192), at: at(2))
    expectEqual(near(midway.shown(at: at(2)), 52), true,
                "回放·QQ 中途接手: 落后 0.4 不对齐(\(midway.shown(at: at(2)).map { String(format: "%.3f", $0) } ?? "nil"))")

    let oneLess = ReplayRig("qq-early-start-one-less")
    oneLess.tick(mediaControl(qqID, "醉", anchor: 0, elapsed: 0.3, duration: 266), at: at(0.3))
    oneLess.tick(mediaControl(qqID, "醉", anchor: 0, elapsed: 2, duration: 266), at: at(2))
    oneLess.tick(mediaControl(qqID, "醉", anchor: 8, elapsed: 8, duration: 266), at: at(9))
    expectEqual(near(oneLess.shown(at: at(9)), 9), true,
                "回放·QQ 少报一秒: 落后整 1 秒的锚点不采信(\(oneLess.shown(at: at(9)).map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// QQ 自然放完:旧歌名下先发 `elapsed=0`,约 0.5 秒后才换歌名。这段按住旧歌的位置(停在曲长),不写成「同一首从头放」;
/// 1.5 秒后还是这一首才当成重播。网易云同一串读数照旧当场跳回开头(对照)。见 02 章决策 118。
@MainActor
private func replayQQTrackEndZeroHold() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, holds) in [(qqID, true), (PlaybackPlayer.netease.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-end-zero-\(holds)")
        for t in stride(from: 0.0, through: 6, by: 2) {
            rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 220, elapsed: 220 + t, duration: 226), at: at(t))
        }
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 0, elapsed: 0.05, duration: 226), at: at(6.3))
        if holds {
            expectEqual(near(rig.shown(at: at(6.3)), 226, 0.05), true, "回放·QQ 曲尾归零: 换歌名之前停在曲尾(\(fmt(rig.shown(at: at(6.3)))))")
            rig.tick(mediaControl(bundle, "再见以前先说再见", anchor: 0, elapsed: 0.05, duration: 272), at: at(6.8))
            expectEqual(near(rig.shown(at: at(7.8)), 1.05, 0.05), true, "回放·QQ 曲尾归零: 换了歌名照常从开头走(\(fmt(rig.shown(at: at(7.8)))))")
        } else {
            expectEqual(near(rig.shown(at: at(6.3)), 0.05, 0.05), true, "回放·网易云: 照旧跳回开头(\(fmt(rig.shown(at: at(6.3)))))")
        }
    }
    let loop = ReplayRig("qq-end-zero-loop")
    for t in stride(from: 0.0, through: 6, by: 2) {
        loop.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 220, elapsed: 220 + t, duration: 226), at: at(t))
    }
    loop.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 0, elapsed: 0.05, duration: 226), at: at(6.3))
    loop.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 0, elapsed: 0.85, duration: 226), at: at(7.1))
    loop.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 0, elapsed: 1.65, duration: 226), at: at(7.9))
    expectEqual(near(loop.shown(at: at(7.9)), 1.65, 0.05), true, "回放·QQ 真重播: 1.5 秒后还是这一首就从开头走(\(fmt(loop.shown(at: at(7.9)))))")
}

/// QQ 暂停:暂停事件冻住外推,快照里还是之前的锚点(没重发)→ 停在屏上位置;之后补发的下取整值不换,暂停中拖到别处的换。
/// 酷狗照旧按快照冻结值(对照)。见 02 章决策 118。
@MainActor
private func replayQQPauseHoldsShown() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, holds) in [(qqID, true), (PlaybackPlayer.kugou.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-pause-hold-\(holds)")
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 109, elapsed: 109, duration: 226), at: at(0))
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 109, elapsed: 110, duration: 226), at: at(1))
        rig.source.replayPlayerStateEvent(at: at(1.3), freeze: true)
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 109, elapsed: 109, duration: 226, playing: false), at: at(1.4))
        let paused = rig.source.pausedPositionMs.map { Double($0) / 1000 }
        if holds {
            expectEqual(near(paused, 110.3, 0.03), true, "回放·QQ 暂停: 不退回旧锚点 109,停在屏上 110.3(\(fmt(paused)))")
            rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 110, elapsed: 110, duration: 226, playing: false), at: at(1.6))
            let floored = rig.source.pausedPositionMs.map { Double($0) / 1000 }
            expectEqual(near(floored, 110.3, 0.03), true, "回放·QQ 暂停: 补发的下取整值 110 不换(\(fmt(floored)))")
            rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 150, elapsed: 150, duration: 226, playing: false), at: at(5))
            let moved = rig.source.pausedPositionMs.map { Double($0) / 1000 }
            expectEqual(near(moved, 150, 0.03), true, "回放·QQ 暂停: 暂停中拖到 150 照换(\(fmt(moved)))")
        } else {
            expectEqual(near(paused, 109, 0.03), true, "回放·酷狗 暂停: 照旧按快照冻结值(\(fmt(paused)))")
        }
    }
}

/// QQ 同一首放完又重播:起点按 0 锚点、实际超前 0.36;之后 QQ 在整秒跳变那一刻重发的锚点(少报一秒的 8@9.36、准的 11@11.36)
/// 一到就对齐,两种都折成超前 0.36。重播后 2.5 秒之内的锚点不看。网易云不动(对照)。见 02 章决策 118。
@MainActor
private func replayQQTickAnchor() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, corrects) in [(qqID, true), (PlaybackPlayer.netease.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-tick-anchor-\(corrects)")
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 0, elapsed: 0.02, duration: 226), at: at(0.02))
        for t in stride(from: 2.0, through: 8, by: 2) {
            rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 0, elapsed: t, duration: 226), at: at(t))
        }
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 8, elapsed: 8.04, duration: 226), at: at(9.4))
        let shown = rig.shown(at: at(9.4))
        if corrects {
            expectEqual(near(shown, 9.04, 0.02), true, "回放·QQ 整秒锚点: 少报一秒的锚点也折成超前 0.36 对齐(\(fmt(shown)))")
            rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 11, elapsed: 11.2, duration: 226), at: at(11.56))
            expectEqual(near(rig.shown(at: at(11.56)), 11.2, 0.03), true, "回放·QQ 整秒锚点: 对齐之后下一个准锚点不再动(\(fmt(rig.shown(at: at(11.56)))))")
        } else {
            expectEqual(near(shown, 9.4, 0.02), true, "回放·网易云: 不按整秒锚点纠(\(fmt(shown)))")
        }
    }
    let early = ReplayRig("qq-tick-anchor-settle")
    early.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 50, elapsed: 50, duration: 226), at: at(0))
    early.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 51, elapsed: 51.64, duration: 226), at: at(2))
    expectEqual(near(early.shown(at: at(2)), 52, 0.02), true, "回放·QQ 整秒锚点: 接手后 2.5 秒之内的锚点不看(\(fmt(early.shown(at: at(2)))))")
}

/// 开播锚点没换,读数只是口径变了一点(落后 0.158),决策 115 那条不该采信:要 QQ 发了值不小于 1 的新锚点才看。
@MainActor
private func replayQQSameStartAnchorNotEarly() {
    let rig = ReplayRig("qq-same-start-anchor")
    rig.tick(mediaControl(qqID, "KID AGAIN", anchor: 0, elapsed: 0.3, duration: 200), at: at(0.3))
    for t in stride(from: 2.0, through: 12, by: 2) {
        rig.tick(mediaControl(qqID, "KID AGAIN", anchor: 0, elapsed: t, duration: 200), at: at(t))
    }
    rig.tick(mediaControl(qqID, "KID AGAIN", anchor: 0, elapsed: 13.842, duration: 200), at: at(14))
    expectEqual(near(rig.shown(at: at(14)), 14, 0.02), true,
                "回放·QQ 同一个开播锚点: 读数口径变了不当成打早(\(rig.shown(at: at(14)).map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 在 QQ 里拖动:报的锚点是下取整的(拖到 89.9 报 89),按中点补半秒。网易云不补(对照)。见 02 章决策 118。
@MainActor
private func replayQQFlooredSeek() {
    for (bundle, adds) in [(qqID, true), (PlaybackPlayer.netease.bundleIdentifier, false)] {
        let rig = ReplayRig("qq-floored-seek-\(adds)")
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 40, elapsed: 40, duration: 226), at: at(0))
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 40, elapsed: 42, duration: 226), at: at(2))
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 89, elapsed: 89, duration: 226), at: at(4))
        expectEqual(near(rig.shown(at: at(4)), adds ? 89.5 : 89, 0.02), true,
                    "回放·\(adds ? "QQ" : "网易云") 拖动: \(adds ? "下取整的锚点补半秒" : "不补")(\(rig.shown(at: at(4)).map { String(format: "%.3f", $0) } ?? "nil"))")
    }
}

/// QQ 恢复:报在放之后约 0.12 秒才出声,起点按「冻结值 + 恢复信号至今 − 0.12」。酷狗照旧(对照)。见 02 章决策 118。
@MainActor
private func replayQQResumeAudioLag() {
    for (bundle, lag) in [(qqID, 0.12), (PlaybackPlayer.kugou.bundleIdentifier, 0.0)] {
        let rig = ReplayRig("qq-resume-lag-\(lag)")
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 30, elapsed: 30, duration: 226), at: at(0))
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 30, elapsed: 32, duration: 226), at: at(2))
        rig.source.replayPlayerStateEvent(at: at(3), freeze: true)
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 30, elapsed: 33, duration: 226, playing: false), at: at(3.1))
        rig.source.replayResumeSignal(at: at(10))
        rig.tick(mediaControl(bundle, "A.I.N.Y.", anchor: 30, elapsed: 40.3, duration: 226), at: at(10.3))
        expectEqual(near(rig.shown(at: at(10.3)), 33.3 - lag, 0.02), true,
                    "回放·\(lag > 0 ? "QQ" : "酷狗") 恢复: 起点扣 \(lag) 秒出声延迟(\(rig.shown(at: at(10.3)).map { String(format: "%.3f", $0) } ?? "nil"))")
    }
}

/// Reamp 恢复:先报进度 0,约 0.6 秒后补报一份比真声慢 0.5 秒的锚点。屏上按暂停位置接着走,不被伺服拽到那份锚点上
/// (伺服 1 秒一拍时第 5 拍就会跟过去);之后拖动换了锚点照常采信。见 02 章决策 126。
@MainActor
private func replayReampResumeAnchorDistrusted() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let reamp = PlaybackPlayer.reamp.bundleIdentifier
    let rig = ReplayRig("reamp-resume-anchor")
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 20, elapsed: 20, duration: 150), at: at(0))
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 20, elapsed: 28, duration: 150), at: at(8))
    rig.source.replayPlayerStateEvent(at: at(8.9), freeze: true)
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 28.9, elapsed: 28.9, duration: 150, playing: false), at: at(9))
    rig.source.replayResumeSignal(at: at(10))
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.27, duration: 150), at: at(10.27))
    guard let seeded = rig.shown(at: at(10.27)) else {
        expectEqual(false, true, "回放·Reamp 恢复: 恢复那一拍屏上没有位置")
        return
    }
    expectEqual(seeded > 28.9 && seeded < 29.2, true, "回放·Reamp 恢复: 先报 0 时按暂停位置接着走(\(fmt(seeded)))")
    for t in stride(from: 10.6, through: 20.6, by: 1) {
        rig.tick(mediaControl(reamp, "Click C.wav", anchor: 29.0, elapsed: 29.0 + (t - 10.6), duration: 150), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(20.6)), seeded + 10.33, 0.02), true,
                "回放·Reamp 恢复: 补报的那份慢 0.5 秒的锚点 10 秒内不拿来伺服(\(fmt(rig.shown(at: at(20.6)))),想要 \(fmt(seeded + 10.33)))")
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 60, elapsed: 60, duration: 150), at: at(21))
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 60, elapsed: 61, duration: 150), at: at(22))
    expectEqual(near(rig.shown(at: at(22)), 61, 0.02), true, "回放·Reamp 恢复后拖动: 新锚点照常采信(\(fmt(rig.shown(at: at(22)))))")
}

/// Reamp 暂停在 20 秒时重新打开同一个文件(从头放):先报 0,之后不再补。按住 1.2 秒就放开,屏上回到开头;
/// 按 QQ 那 1.5 秒的话 1.3 秒那拍还停在 21 秒附近。见 02 章决策 126。
@MainActor
private func replayReampRestartFromTop() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let reamp = PlaybackPlayer.reamp.bundleIdentifier
    let rig = ReplayRig("reamp-restart-top")
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 10, duration: 150), at: at(0))
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 18, duration: 150), at: at(8))
    rig.source.replayPlayerStateEvent(at: at(10), freeze: true)
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 20, elapsed: 20, duration: 150, playing: false), at: at(10.1))
    rig.source.replayResumeSignal(at: at(12))
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.1, duration: 150), at: at(12.1))
    expectEqual((rig.shown(at: at(12.1)) ?? 0) > 19, true, "回放·Reamp 从头重开: 先报 0 那一拍照旧按住(\(fmt(rig.shown(at: at(12.1)))))")
    rig.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 1.4, duration: 150), at: at(13.4))
    expectEqual(near(rig.shown(at: at(13.4)), 1.4, 0.05), true,
                "回放·Reamp 从头重开: 1.3 秒后没补锚点就回到开头(\(fmt(rig.shown(at: at(13.4)))))")

    // 读得到进度条时:按住那一拍读到它归 0,下一拍就回到开头,不等到点。
    let bar = ReplayRig("reamp-restart-bar")
    bar.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 10, duration: 150), at: at(0))
    bar.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 18, duration: 150), at: at(8))
    bar.source.replayPlayerStateEvent(at: at(10), freeze: true)
    bar.tick(mediaControl(reamp, "Click C.wav", anchor: 20, elapsed: 20, duration: 150, playing: false), at: at(10.1))
    bar.source.replayResumeSignal(at: at(12))
    bar.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.1, duration: 150), at: at(12.1))
    bar.source.replayRestartBar(0)
    bar.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.25, duration: 150), at: at(12.25))
    expectEqual(near(bar.shown(at: at(12.25)), 0.25, 0.05), true,
                "回放·Reamp 从头重开: 进度条归 0 就当场放开(\(fmt(bar.shown(at: at(12.25)))))")

    // 先补一份暂停时的锚点「在放」(当成恢复),0.5 秒后才报晚了 0.49 秒的开头锚点:按恢复信号至今算,不跟那份晚的。
    let late = ReplayRig("reamp-restart-late-zero")
    late.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 10, duration: 150), at: at(0))
    late.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 12, duration: 150), at: at(2))
    late.source.replayPlayerStateEvent(at: at(2), freeze: true)
    late.tick(mediaControl(reamp, "Click C.wav", anchor: 12, elapsed: 12, duration: 150, playing: false), at: at(2.1))
    late.source.replayResumeSignal(at: at(14.67))
    late.tick(mediaControl(reamp, "Click C.wav", anchor: 12, elapsed: 12.2, duration: 150), at: at(14.88))
    late.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.268, duration: 150), at: at(15.377))
    expectEqual(near(late.shown(at: at(15.377)), 0.707, 0.02), true,
                "回放·Reamp 从头重开: 晚到的开头锚点按恢复信号至今算(\(fmt(late.shown(at: at(15.377)))))")
    // 同一种重开,读得到进度条:恢复那一拍之后就按恢复信号至今走,不等那份晚到的开头锚点。
    let early = ReplayRig("reamp-restart-bar-early")
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 10, duration: 150), at: at(0))
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 10, elapsed: 12, duration: 150), at: at(2))
    early.source.replayPlayerStateEvent(at: at(2), freeze: true)
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 12, elapsed: 12, duration: 150, playing: false), at: at(2.1))
    early.source.replayResumeSignal(at: at(14.67))
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 12, elapsed: 12.2, duration: 150), at: at(14.88))
    early.source.replayRestartBar(0)
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 12, elapsed: 12.3, duration: 150), at: at(14.95))
    expectEqual(near(early.shown(at: at(14.95)), 0.28, 0.02), true,
                "回放·Reamp 从头重开: 进度条归 0,旧锚点还在时按恢复信号至今走(\(fmt(early.shown(at: at(14.95)))))")
    early.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.268, duration: 150), at: at(15.377))
    expectEqual(near(early.shown(at: at(15.377)), 0.707, 0.02), true,
                "回放·Reamp 从头重开: 之后晚到的开头锚点不拽它(\(fmt(early.shown(at: at(15.377)))))")

    for t in stride(from: 16.4, through: 26.4, by: 1) {
        late.tick(mediaControl(reamp, "Click C.wav", anchor: 0, elapsed: 0.268 + (t - 15.377), duration: 150), at: at(t))
    }
    expectEqual(near(late.shown(at: at(26.4)), 0.707 + 11.023, 0.02), true,
                "回放·Reamp 从头重开: 之后不被那份晚的锚点拽回去(\(fmt(late.shown(at: at(26.4)))))")
}

/// QQ 在暂停态开播一首:暂停态发 `0`、开播后 1.2 秒补 `1.000`(真起点比开播信号晚 0.22 秒)。补的锚点一到就按决策 115 对齐,
/// 不再整首快 0.2 秒。见 02 章决策 120。
@MainActor
private func replayQQStartFromPaused() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let rig = ReplayRig("qq-start-from-paused")
    rig.tick(mediaControl(qqID, "孤勇者", anchor: 0, elapsed: 0, duration: 256, playing: false), at: at(0))
    rig.source.replayResumeSignal(at: at(0.6))
    rig.tick(mediaControl(qqID, "孤勇者", anchor: 0, elapsed: 0.1, duration: 256), at: at(0.7))
    rig.tick(mediaControl(qqID, "孤勇者", anchor: 1, elapsed: 1.0, duration: 256), at: at(1.82))
    expectEqual(near(rig.shown(at: at(1.82)), 1.0, 0.03), true, "回放·QQ 暂停态开播: 补的 1.000 锚点一到就对齐(\(fmt(rig.shown(at: at(1.82)))))")
}

/// QQ 暂停在《再见以前先说再见》7.27 秒时开播另一首:先报这一首在放、读数掉回 0.224,0.6 秒后才换歌名。界面接着按暂停位置走,
/// 不先跳回这一首开头;到点还是这一首(暂停中拖回开头)才采信读数。见 02 章决策 120。
@MainActor
private func replayQQResumeToOtherTrack() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for switchesTrack in [true, false] {
        let rig = ReplayRig("qq-resume-other-\(switchesTrack)")
        rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 5, elapsed: 5, duration: 272), at: at(0))
        rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 5, elapsed: 7, duration: 272), at: at(2))
        rig.source.replayPlayerStateEvent(at: at(2.27), freeze: true)
        rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 5, elapsed: 7.27, duration: 272, playing: false), at: at(2.3))
        rig.source.replayResumeSignal(at: at(10))
        rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 0, elapsed: 0.224, duration: 272), at: at(10.06))
        expectEqual(near(rig.shown(at: at(10.06)), 7.27, 0.05), true, "回放·QQ 恢复掉回开头: 不先跳回这一首开头(\(fmt(rig.shown(at: at(10.06)))))")
        rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 0, elapsed: 0.4, duration: 272), at: at(10.24))
        expectEqual(near(rig.shown(at: at(10.24)), 7.45, 0.05), true, "回放·QQ 恢复掉回开头: 换歌名之前再来一拍也接着按住(\(fmt(rig.shown(at: at(10.24)))))")
        if switchesTrack {
            rig.tick(mediaControl(qqID, "A.I.N.Y.", anchor: 0, elapsed: 0.05, duration: 226), at: at(10.6))
            // 在放信号比新歌的 0 锚点早 0.6 秒到,也是「先报在放、再发 0」那种开播:起点往前补 0.12(qqLateZeroAnchorLead)。
            expectEqual(near(rig.shown(at: at(11.6)), 1.17, 0.05), true, "回放·QQ 恢复掉回开头: 换了歌名照常从开头走(\(fmt(rig.shown(at: at(11.6)))))")
        } else {
            rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 0, elapsed: 0.8, duration: 272), at: at(10.6))
            rig.tick(mediaControl(qqID, "再见以前先说再见", anchor: 0, elapsed: 1.9, duration: 272), at: at(11.7))
            expectEqual(near(rig.shown(at: at(11.7)), 1.9, 0.05), true, "回放·QQ 恢复掉回开头: 到点还是这一首就采信读数(\(fmt(rig.shown(at: at(11.7)))))")
        }
    }
}

/// QQ「先报在放、再发 0」:在放信号 10.30 到,0 锚点 10.65 才发(晚 0.35 秒)→ 起点往前补 0.12;只晚 0.05 秒的不补。
/// 带新歌名和 0 锚点的那一行同样带 `playing:true`(10.65 又来一次在放信号),不能拿它当这段在放的起点。
/// 汽水同一串读数不补(对照)。见 02 章决策 120。
@MainActor
private func replayQQLateZeroAnchor() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, signalAt, expected) in [(qqID, 10.30, 0.17), (qqID, 10.60, 0.05), (PlaybackPlayer.soda.bundleIdentifier, 10.30, 0.05)] {
        let rig = ReplayRig("qq-late-zero-\(bundle)-\(signalAt)")
        rig.tick(mediaControl(bundle, "Mmm", anchor: 0, elapsed: 0, duration: 200), at: at(0))
        rig.tick(mediaControl(bundle, "Mmm", anchor: 0, elapsed: 10, duration: 200), at: at(10))
        rig.source.replayPlayerStateEvent(at: at(signalAt - 0.01), freeze: true)
        rig.source.replayResumeSignal(at: at(signalAt))
        rig.source.replayResumeSignal(at: at(10.65))
        rig.tick(mediaControl(bundle, "孤勇者", anchor: 0, elapsed: 0.05, duration: 256), at: at(10.7))
        expectEqual(near(rig.shown(at: at(10.7)), expected, 0.02), true,
                    "回放·晚到的 0 锚点(\(bundle == qqID ? "QQ" : "汽水"),信号 \(signalAt)): 起点 \(expected)(\(fmt(rig.shown(at: at(10.7)))))")
    }
}

/// 网易云按「下一个」开播:43.95 报在放(紧跟着上一首的暂停信号),44.375 才发新歌的 `0` 锚点,带歌名的那一行也带
/// `playing:true`。真起点是报在放那一刻:起点补上晚到的 0.42。汽水同一串读数不补(对照)。见 02 章决策 121。
@MainActor
private func replayNeteaseLateStartAnchor() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    for (bundle, lead) in [(PlaybackPlayer.netease.bundleIdentifier, 0.425), (PlaybackPlayer.soda.bundleIdentifier, 0.0)] {
        let rig = ReplayRig("netease-late-start-\(lead)")
        rig.tick(mediaControl(bundle, "u got me", anchor: 40, elapsed: 40, duration: 212), at: at(30))
        rig.tick(mediaControl(bundle, "u got me", anchor: 40, elapsed: 52, duration: 212), at: at(42))
        rig.source.replayPlayerStateEvent(at: at(43.79), freeze: true)
        rig.source.replayResumeSignal(at: at(43.95))
        rig.source.replayResumeSignal(at: at(44.375))
        rig.tick(mediaControl(bundle, "Pretty Eyes", anchor: 0, elapsed: 0.025, duration: 209), at: at(44.4))
        expectEqual(near(rig.shown(at: at(44.4)), 0.025 + lead, 0.02), true,
                    "回放·\(lead > 0 ? "网易云" : "汽水") 开播锚点晚到: 起点补 \(lead)(\(fmt(rig.shown(at: at(44.4)))))")
    }
}

/// 开播晚到的补量跨重启:当场补过的量连同锚点身份落盘(跟酷狗共用那份文件,靠 bundleID 隔开),App 重启后在放信号到达
/// 时刻没了、当场算 0,读回上一个进程记的那份接着补。同一份锚点只写一次;锚点位置变了不补;名单外的播放器(洛雪在
/// lateStartAnchorPlayers、不在 restoresLateStartLead)当场照补、一律不落盘。见 02 章决策 451。
@MainActor
private func replayNeteaseLateStartRestore() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let neID = PlaybackPlayer.netease.bundleIdentifier
    let anchorKey = MediaControlClient.anchorKey(artist: "Fujii Kaze", title: "Pretty Eyes", elapsedTime: 0, timestamp: nil)

    // 换歌开播、锚点晚到 0.425(同 replayNeteaseLateStartAnchor):当场补上,并把这份锚点身份与量落盘。
    func playNeteaseLateStart(_ rig: ReplayRig) {
        rig.tick(mediaControl(neID, "u got me", anchor: 40, elapsed: 40, duration: 212), at: at(30))
        rig.tick(mediaControl(neID, "u got me", anchor: 40, elapsed: 52, duration: 212), at: at(42))
        rig.source.replayPlayerStateEvent(at: at(43.79), freeze: true)
        rig.source.replayResumeSignal(at: at(43.95))
        rig.source.replayResumeSignal(at: at(44.375))
        rig.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 0.025, duration: 209), at: at(44.4))
    }

    let first = ReplayRig("netease-late-start-persist")
    playNeteaseLateStart(first)
    expectEqual(first.anchorCorrectionWrites.count, 1, "回放·网易云重启接回: 当场补过落盘一条(\(first.anchorCorrectionWrites.count))")
    if let rec = first.anchorCorrectionWrites.first {
        expectEqual(rec.bundleID, neID, "回放·网易云重启接回: 落盘记的是网易云")
        expectEqual(rec.anchorKey, anchorKey, "回放·网易云重启接回: 锚点身份是歌手|歌名|原始锚点位置|-(\(rec.anchorKey))")
        expectEqual(near(rec.correctionSecs, 0.425, 0.02), true, "回放·网易云重启接回: 落盘的量是补过的 0.425(\(fmt(rec.correctionSecs)))")
    }

    // 只写一次:同一首继续走几拍,不再落盘。
    for t in stride(from: 46.4, through: 54.4, by: 2) {
        first.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: t - 44.375, duration: 209), at: at(t))
    }
    expectEqual(first.anchorCorrectionWrites.count, 1, "回放·网易云重启接回: 同一份锚点只写一次(\(first.anchorCorrectionWrites.count))")

    // 重启:新进程第一拍,在放信号到达时刻没了(没有 replayResumeSignal),当场算 0;文件里那份接着补。
    // 重启后头一拍读数常比锚点外推晚 0.1~0.5 秒(这里晚 0.5),下一拍才追平;歌已放到 ~56 秒,起点补回 0.425。
    let relaunch = ReplayRig("netease-late-start-relaunch")
    relaunch.anchorCorrectionStore = first.anchorCorrectionStore
    relaunch.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 55.125, duration: 209), at: at(100))
    expectEqual(near(relaunch.shown(at: at(100)), 55.55, 0.03), true,
                "回放·网易云重启接回: 重启第一拍读数晚 0.5 秒、读回 0.425 接着补(\(fmt(relaunch.shown(at: at(100)))))")
    expectEqual(relaunch.anchorCorrectionWrites.isEmpty, true, "回放·网易云重启接回: 读回不是当场补、不再落盘")

    // 第二拍读数追平锚点外推(头一拍晚、下一拍对齐):补量已折进偏置,这一跳不把它拉回,逐拍保持 +0.425。
    // 修前只加进位置、没折进偏置,追平这一拍就把补量拉回(晚 0.5 秒时整个丢光、掉回 raw);这条能被变异打红。
    relaunch.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 57.625, duration: 209), at: at(102))
    expectEqual(near(relaunch.shown(at: at(102)), 58.05, 0.03), true,
                "回放·网易云重启接回: 第二拍追平锚点,补量折进偏置不掉回(\(fmt(relaunch.shown(at: at(102)))))")
    relaunch.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 59.625, duration: 209), at: at(104))
    expectEqual(near(relaunch.shown(at: at(104)), 60.05, 0.03), true,
                "回放·网易云重启接回: 对齐后再几拍仍保持补量(\(fmt(relaunch.shown(at: at(104)))))")

    // 补上后跳转到新位置(原始锚点位置从 0 变 30)→ held 偏置作废,回到 raw。跟洛雪 / plexamp 折进偏置后同一套释放。
    relaunch.tick(mediaControl(neID, "Pretty Eyes", anchor: 30, elapsed: 30, duration: 209), at: at(110))
    expectEqual(near(relaunch.shown(at: at(110)), 30, 0.05), true,
                "回放·网易云重启接回: 补上后跳转换了锚点,held 偏置作废回 raw(\(fmt(relaunch.shown(at: at(110)))))")

    // 补上后暂停→恢复:恢复那份锚点身份变了(原始锚点位置不再是 0),held 偏置作废,按恢复读数走。
    let pr = ReplayRig("netease-late-start-restore-then-pause")
    pr.anchorCorrectionStore = first.anchorCorrectionStore
    pr.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 55.625, duration: 209), at: at(100))
    expectEqual(near(pr.shown(at: at(100)), 56.05, 0.03), true, "回放·网易云重启接回: 暂停前读回补上(\(fmt(pr.shown(at: at(100)))))")
    pr.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 57.625, duration: 209, playing: false), at: at(102))
    pr.tick(mediaControl(neID, "Pretty Eyes", anchor: 57.625, elapsed: 57.625, duration: 209), at: at(110))
    expectEqual(near(pr.shown(at: at(110)), 57.625, 0.08), true,
                "回放·网易云重启接回: 暂停恢复后锚点换了,held 偏置作废按读数走(\(fmt(pr.shown(at: at(110)))))")

    // 当场补的那一支(live)逐拍不折进偏置:换歌开播补上后,同一锚点第二拍回到 raw(跟修前一致,只有读回那支才 held)。
    let live = ReplayRig("netease-late-start-live-not-held")
    playNeteaseLateStart(live)
    live.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 10, duration: 209), at: at(54))
    expectEqual(near(live.shown(at: at(54)), 10, 0.05), true,
                "回放·网易云重启接回: 当场补那支第二拍不 held、回到 raw(\(fmt(live.shown(at: at(54)))))")

    // 锚点对不上不补:重启后原始锚点位置变了(暂停 / 拖动重发过),文件那份用不上。
    let moved = ReplayRig("netease-late-start-moved")
    moved.anchorCorrectionStore = first.anchorCorrectionStore
    moved.tick(mediaControl(neID, "Pretty Eyes", anchor: 12, elapsed: 50, duration: 209), at: at(100))
    expectEqual(near(moved.shown(at: at(100)), 50, 0.05), true,
                "回放·网易云重启接回: 锚点位置变了不补(\(fmt(moved.shown(at: at(100)))))")

    /// 重启后头一拍看到的位置,`played` 是这一次开播走了多久。
    func shownAfterRelaunch(_ rig: ReplayRig, title: String = "Pretty Eyes", played: Double, at t: Double) -> Double? {
        let next = ReplayRig("netease-late-start-again")
        next.anchorCorrectionStore = rig.anchorCorrectionStore
        next.tick(mediaControl(neID, title, anchor: 0, elapsed: played, duration: 209), at: at(t))
        return next.shown(at: at(t))
    }
    func other(_ rig: ReplayRig, from: Double) {
        for t in [from, from + 10] { rig.tick(mediaControl(neID, "u got me", anchor: 40, elapsed: 40 + t - from, duration: 212), at: at(t)) }
    }
    /// 又点了一遍这首,锚点比在放信号晚 `late` 秒(0 = 准点,一起到)。
    func again(_ rig: ReplayRig, at start: Double, late: Double) {
        rig.source.replayPlayerStateEvent(at: at(start - 0.16), freeze: true)
        rig.source.replayResumeSignal(at: at(start))
        rig.tick(mediaControl(neID, "Pretty Eyes", anchor: 0, elapsed: 0.025, duration: 209), at: at(start + late + 0.025))
    }
    // 上一次晚到的记录还在盘上,同一首后来又从头放(Lyrimuse 没开着、没机会改记录):身份一样,时刻对不上,不补。
    let replayed = shownAfterRelaunch(first, played: 20, at: 400)
    expectEqual(near(replayed, 20, 0.05), true, "回放·网易云重启接回: 同一首又从头放过,不套上一次的补量(\(fmt(replayed)))")

    // 准点开播作废旧记录:晚到一次 → 放别的 → 同一首准点开播。
    let onTime = ReplayRig("netease-late-start-then-on-time")
    playNeteaseLateStart(onTime)
    other(onTime, from: 60)
    again(onTime, at: 80, late: 0)
    expectEqual([onTime.anchorCorrectionWrites.count == 2, onTime.anchorCorrectionStore?.correctionSecs == 0], [true, true],
                "回放·网易云重启接回: 准点开播作废同一首的旧记录(\(onTime.anchorCorrectionWrites.map(\.correctionSecs)))")
    let afterOnTime = shownAfterRelaunch(onTime, played: 20, at: 100)
    expectEqual(near(afterOnTime, 20, 0.05), true, "回放·网易云重启接回: 准点开播之后重启不补(\(fmt(afterOnTime)))")

    // 同一首又晚到一次、晚的量不一样:重写,重启后按新的补。
    let changed = ReplayRig("netease-late-start-changed")
    playNeteaseLateStart(changed)
    other(changed, from: 60)
    again(changed, at: 80, late: 0.6)
    let afterChanged = shownAfterRelaunch(changed, played: 20, at: 100.6)
    expectEqual([changed.anchorCorrectionWrites.count == 2, near(changed.anchorCorrectionStore?.correctionSecs, 0.6), near(afterChanged, 20.6, 0.03)], [true, true, true],
                "回放·网易云重启接回: 同一首再晚到一次按新的量(\(fmt(changed.anchorCorrectionStore?.correctionSecs)),重启后 \(fmt(afterChanged)))")

    // 单曲循环回到开头也补过,重启后一样接得上;同一个进程里上一次开播的记录被它换掉。
    let loop = ReplayRig("netease-late-start-loop")
    for t in stride(from: 0.0, through: 19, by: 1) { loop.tick(mediaControl(neID, "SC LoopM", anchor: 0, elapsed: t, duration: 20.066), at: at(t)) }
    loop.source.replayPlayerStateEvent(at: at(19.55), freeze: true)
    loop.tick(mediaControl(neID, "SC LoopM", anchor: 20.024, elapsed: 20.024, duration: 20.066, playing: false), at: at(19.6))
    loop.source.replayResumeSignal(at: at(20.0))
    loop.tick(mediaControl(neID, "SC LoopM", anchor: 20.024, elapsed: 20.29, duration: 20.066), at: at(20.26))
    loop.tick(mediaControl(neID, "SC LoopM", anchor: 0, elapsed: 0.01, duration: 20.066), at: at(20.4))
    let afterLoop = shownAfterRelaunch(loop, title: "SC LoopM", played: 10, at: 30.39)
    expectEqual([near(loop.anchorCorrectionStore?.correctionSecs, 0.39), near(afterLoop, 10.39, 0.03)], [true, true],
                "回放·网易云重启接回: 单曲循环补的那截也记下(\(fmt(loop.anchorCorrectionStore?.correctionSecs)),重启后 \(fmt(afterLoop)))")

    let environment = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/PlaybackPositionEnvironment.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(environment, "writeAnchorStartCorrection: { AnchorStartCorrectionFile.writeInBackground($0) },"), true,
                "回放·网易云重启接回: 线上在后台写盘,不占主线程")

    // 名单外:洛雪在 lateStartAnchorPlayers、当场照补,但不在 restoresLateStartLead,一律不落盘。
    let lx = ReplayRig("lx-late-start-no-persist")
    let lxID = PlaybackPlayer.lxMusic.bundleIdentifier
    lx.tick(mediaControl(lxID, "u got me", anchor: 40, elapsed: 40, duration: 212), at: at(30))
    lx.tick(mediaControl(lxID, "u got me", anchor: 40, elapsed: 52, duration: 212), at: at(42))
    lx.source.replayPlayerStateEvent(at: at(43.79), freeze: true)
    lx.source.replayResumeSignal(at: at(43.95))
    lx.tick(mediaControl(lxID, "Pretty Eyes", anchor: 0, elapsed: 0.025, duration: 209), at: at(44.5))
    expectEqual(lx.anchorCorrectionWrites.isEmpty, true,
                "回放·网易云重启接回: 名单外(洛雪当场补、不落盘)不写(\(lx.anchorCorrectionWrites.count))")
}

/// 酷狗拖出试听片段的结尾、跳到下一首的试听片段(从 54.86 放起):10.959 停、11.047 报在放、声音同时响起,
/// 11.483 才发新歌的锚点(位置 54.86)。起点补上晚到的 0.44。见 02 章决策 123。
@MainActor
private func replayKugouLateStartAnchor() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let rig = ReplayRig("kugou-late-start")
    let kugou = PlaybackPlayer.kugou.bundleIdentifier
    rig.tick(mediaControl(kugou, "One Call Away", anchor: 0, elapsed: 0, duration: 194), at: at(0))
    rig.tick(mediaControl(kugou, "One Call Away", anchor: 0, elapsed: 8, duration: 194), at: at(8))
    rig.source.replayPlayerStateEvent(at: at(10.959), freeze: true)
    rig.source.replayResumeSignal(at: at(11.047))
    rig.source.replayResumeSignal(at: at(11.488))
    rig.tick(mediaControl(kugou, "Boys", anchor: 54.86, elapsed: 54.865, duration: 163), at: at(11.49))
    expectEqual(near(rig.shown(at: at(11.49)), 54.865 + 0.443, 0.02), true,
                "回放·酷狗 开播锚点晚到: 起点补 0.44(\(fmt(rig.shown(at: at(11.49)))))")
}

/// 洛雪手动下一首:43.95 报在放、声音同时响起,44.475 才发新歌的 0 锚点。起点补上晚到的 0.525,之后每 2 秒一拍、锚点不再变:
/// 补上的这一截 20 秒后还在,伺服不拿锚点外推把它拉回去(不折进偏置时第 5 拍就拉回去了)。见 02 章决策 129。
@MainActor
private func replayLXMusicLateStartLeadHolds() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let rig = ReplayRig("lx-late-start-holds")
    rig.tick(mediaControl(lx, "特别的人", anchor: 40, elapsed: 40, duration: 259), at: at(30))
    rig.tick(mediaControl(lx, "特别的人", anchor: 40, elapsed: 52, duration: 259), at: at(42))
    rig.source.replayPlayerStateEvent(at: at(43.79), freeze: true)
    rig.source.replayResumeSignal(at: at(43.95))
    rig.tick(mediaControl(lx, "离开我的依赖", anchor: 0, elapsed: 0.025, duration: 263), at: at(44.5))
    expectEqual(near(rig.shown(at: at(44.5)), 0.55, 0.02), true, "回放·洛雪 开播锚点晚到: 起点补 0.525(\(fmt(rig.shown(at: at(44.5)))))")
    for t in stride(from: 46.5, through: 64.5, by: 2) {
        rig.tick(mediaControl(lx, "离开我的依赖", anchor: 0, elapsed: t - 44.475, duration: 263), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(64.5)), 20.55, 0.02), true,
                "回放·洛雪 开播锚点晚到: 补上的那一截 20 秒后还在(\(fmt(rig.shown(at: at(64.5)))),想要 20.550)")
    // 暂停:系统按晚到的锚点外推出 20.525,真停在 21.05;恢复的锚点是真停住的位置。补的那一截随暂停作废,恢复后照真值走。
    rig.source.replayPlayerStateEvent(at: at(65), freeze: true)
    rig.tick(mediaControl(lx, "离开我的依赖", anchor: 20.525, elapsed: 20.525, duration: 263, playing: false), at: at(65.1))
    expectEqual(near(rig.shown(at: at(65.1)), 21.05, 0.02), true, "回放·洛雪 暂停: 按屏上位置停住(\(fmt(rig.shown(at: at(65.1)))))")
    rig.source.replayResumeSignal(at: at(70))
    for t in stride(from: 70.3, through: 90.3, by: 2) {
        rig.tick(mediaControl(lx, "离开我的依赖", anchor: 21.05, elapsed: 21.05 + t - 70, duration: 263), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(90.3)), 41.35, 0.02), true,
                "回放·洛雪 暂停后恢复: 补的那一截随暂停作废,20 秒后照真值走(\(fmt(rig.shown(at: at(90.3)))),想要 41.350)")
    rig.tick(mediaControl(lx, "离开我的依赖", anchor: 100, elapsed: 100, duration: 263), at: at(92))
    expectEqual(near(rig.shown(at: at(92)), 100, 0.02), true, "回放·洛雪 拖动: 跟新锚点(\(fmt(rig.shown(at: at(92)))))")
}

/// 洛雪停了一分半再放、蓝牙耳机闲着:100 报在放,锚点是它停住的真进度 28.9(暂停时系统外推出的是 28.95),101.0 设备才转起来、
/// 这时才出声。设备转起来之前停在暂停位置,转起来之后从锚点起算,20 秒后还对得上;设备在转时照旧(对照)。见 02 章决策 129。
@MainActor
private func replayLXMusicColdResume() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    for coldDevice in [true, false] {
        let rig = ReplayRig("lx-cold-resume-\(coldDevice)")
        rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 20, duration: 259), at: at(0))
        rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 28, duration: 259), at: at(8))
        rig.source.replayPlayerStateEvent(at: at(8.9), freeze: true)
        rig.tick(mediaControl(lx, "特别的人", anchor: 28.95, elapsed: 28.95, duration: 259, playing: false), at: at(9))
        rig.source.replayResumeSignal(at: at(100))
        if coldDevice { rig.source.replayLXMusicColdStartSignal(at: at(100)) }
        rig.tick(mediaControl(lx, "特别的人", anchor: 28.9, elapsed: 29.2, duration: 259), at: at(100.3))
        guard coldDevice else {
            expectEqual(near(rig.shown(at: at(100.3)), 29.2, 0.02), true,
                        "回放·洛雪 恢复(设备在转): 照旧按恢复信号至今走(\(fmt(rig.shown(at: at(100.3)))))")
            continue
        }
        expectEqual(near(rig.shown(at: at(100.3)), 28.9, 0.02), true,
                    "回放·洛雪 冷恢复: 设备转起来之前停在暂停位置(\(fmt(rig.shown(at: at(100.3)))))")
        rig.source.replayLXMusicAudioStarted(at: at(101.0))
        rig.tick(mediaControl(lx, "特别的人", anchor: 28.9, elapsed: 29.95, duration: 259), at: at(101.05))
        expectEqual(near(rig.shown(at: at(101.05)), 28.95, 0.02), true,
                    "回放·洛雪 冷恢复: 设备转起来后从锚点起算(\(fmt(rig.shown(at: at(101.05)))))")
        for t in stride(from: 103.0, through: 121.0, by: 2) {
            rig.tick(mediaControl(lx, "特别的人", anchor: 28.9, elapsed: 28.9 + t - 100.3, duration: 259), at: at(t))
        }
        expectEqual(near(rig.shown(at: at(121)), 48.9, 0.02), true,
                    "回放·洛雪 冷恢复: 20 秒后还对得上,伺服不拉回锚点外推(\(fmt(rig.shown(at: at(121)))),想要 48.900)")
        // 再停一次、马上恢复(设备在转):系统按恢复锚点外推出 50.6,真停在 49.9;冷恢复折进的偏置随暂停作废。
        rig.source.replayPlayerStateEvent(at: at(122), freeze: true)
        rig.tick(mediaControl(lx, "特别的人", anchor: 50.6, elapsed: 50.6, duration: 259, playing: false), at: at(122.1))
        rig.source.replayResumeSignal(at: at(130))
        for t in stride(from: 130.3, through: 150.3, by: 2) {
            rig.tick(mediaControl(lx, "特别的人", anchor: 49.9, elapsed: 49.9 + t - 130, duration: 259), at: at(t))
        }
        expectEqual(near(rig.shown(at: at(150.3)), 70.2, 0.02), true,
                    "回放·洛雪 冷恢复后再暂停、恢复: 偏置随暂停作废(\(fmt(rig.shown(at: at(150.3)))),想要 70.200)")
    }
}

/// foobar2000 停了十几秒再按恢复、默认输出设备闲着(按实测的一次):100.0 按下,100.08 报在放、锚点 17.0,100.47 设备才转起来,
/// 100.56 出声。设备转起来之前停在暂停位置,转起来之后从锚点起算,20 秒后照转起来的时刻走(比出声早 0.09 秒),
/// 不跟系统按锚点外推的那份(早 0.48 秒)。见 `waitsForOutputDeviceOnColdStart`。
@MainActor
private func replayFoobarColdResume() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let fb = PlaybackPlayer.foobar2000.bundleIdentifier
    let rig = ReplayRig("foobar-cold-resume")
    for t in stride(from: 0.0, through: 6.0, by: 2) {
        rig.tick(mediaControl(fb, "稻香", anchor: 10, elapsed: 10 + t, duration: 223), at: at(t))
    }
    rig.source.replayPlayerStateEvent(at: at(6.95), freeze: true)
    rig.tick(mediaControl(fb, "稻香", anchor: 16.95, elapsed: 16.95, duration: 223, playing: false), at: at(7))
    rig.source.replayResumeSignal(at: at(100))
    rig.source.replayLXMusicColdStartSignal(at: at(100))
    rig.tick(mediaControl(fb, "稻香", anchor: 17.0, elapsed: 17.02, duration: 223), at: at(100.1))
    expectEqual(near(rig.shown(at: at(100.1)), 16.95, 0.02), true,
                "回放·foobar2000 冷恢复: 设备转起来之前停在暂停位置(\(fmt(rig.shown(at: at(100.1)))))")
    rig.source.replayLXMusicAudioStarted(at: at(100.47))
    rig.tick(mediaControl(fb, "稻香", anchor: 17.0, elapsed: 17.42, duration: 223), at: at(100.5))
    expectEqual(near(rig.shown(at: at(100.5)), 17.03, 0.02), true,
                "回放·foobar2000 冷恢复: 设备转起来后从锚点起算(\(fmt(rig.shown(at: at(100.5)))))")
    for t in stride(from: 102.5, through: 120.5, by: 2) {
        rig.tick(mediaControl(fb, "稻香", anchor: 17.0, elapsed: 17.0 + t - 100.08, duration: 223), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(120.5)), 37.03, 0.03), true,
                "回放·foobar2000 冷恢复: 20 秒后照设备转起来的时刻走,不回到锚点外推(\(fmt(rig.shown(at: at(120.5)))),想要 37.030)")
}

/// 洛雪冷恢复记下了,设备 101.0 转起来,新锚点却跟在放信号那一刻的一样(用不上);半分钟后拖到 60 秒:跟新锚点走,
/// 不按 101.0 那个转起来的时刻再补 30 秒。
@MainActor
private func replayLXMusicColdResumeStale() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let rig = ReplayRig("lx-cold-resume-stale")
    rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 20, duration: 259), at: at(0))
    rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 28, duration: 259), at: at(8))
    rig.source.replayPlayerStateEvent(at: at(8.9), freeze: true)
    rig.tick(mediaControl(lx, "特别的人", anchor: 28.95, elapsed: 28.95, duration: 259, playing: false), at: at(9))
    rig.source.replayResumeSignal(at: at(100))
    rig.source.replayLXMusicColdStartSignal(at: at(100))
    rig.tick(mediaControl(lx, "特别的人", anchor: 28.95, elapsed: 29.25, duration: 259), at: at(100.3))
    rig.source.replayLXMusicAudioStarted(at: at(101.0))
    for t in stride(from: 101.05, through: 131.05, by: 2) {
        rig.tick(mediaControl(lx, "特别的人", anchor: 28.95, elapsed: 28.95 + t - 100.3, duration: 259), at: at(t))
    }
    rig.tick(mediaControl(lx, "特别的人", anchor: 60, elapsed: 60, duration: 259), at: at(131.5))
    rig.tick(mediaControl(lx, "特别的人", anchor: 60, elapsed: 62, duration: 259), at: at(133.5))
    expectEqual(near(rig.shown(at: at(133.5)), 62, 0.1), true,
                "回放·洛雪 冷恢复没用上、半分钟后拖动: 跟新锚点走,不按很久以前的转起来时刻补(\(fmt(rig.shown(at: at(133.5)))),想要 62.000)")
}

/// 洛雪 10.5 秒时从 1 倍改成 1.25 倍:系统那份速度和锚点不变(20 秒处、1 倍),配置 0.3 秒后写盘。下一拍从改的那一刻起按 1.25 倍走,
/// 20 秒后还对得上;之后暂停、恢复,它按 1.25 倍重报,照真值走。见 02 章决策 130。
@MainActor
private func replayLXMusicRateChange() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let rig = ReplayRig("lx-rate-change")
    rig.lxRate = LXMusicPlaybackRate.Setting(rate: 1, changedAt: at(-600))
    for t in stride(from: 0.0, through: 10.0, by: 2) {
        rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 20 + t, duration: 259), at: at(t))
    }
    rig.lxRate = LXMusicPlaybackRate.Setting(rate: 1.25, changedAt: at(10.5))
    rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 32, duration: 259), at: at(12))
    expectEqual(near(rig.shown(at: at(12)), 32.375, 0.02), true, "回放·洛雪 中途改 1.25 倍: 下一拍从改的那一刻起按新速度(\(fmt(rig.shown(at: at(12)))))")
    for t in stride(from: 14.0, through: 30.0, by: 2) {
        rig.tick(mediaControl(lx, "特别的人", anchor: 20, elapsed: 20 + t, duration: 259), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(30)), 54.875, 0.02), true,
                "回放·洛雪 中途改 1.25 倍: 20 秒后还对得上(\(fmt(rig.shown(at: at(30)))),想要 54.875)")
    rig.source.replayPlayerStateEvent(at: at(31), freeze: true)
    rig.tick(mediaControl(lx, "特别的人", anchor: 56.125, elapsed: 56.125, duration: 259, playing: false), at: at(31.1))
    rig.source.replayResumeSignal(at: at(40))
    for t in stride(from: 40.3, through: 50.3, by: 2) {
        rig.tick(.forReplay(title: "特别的人", artist: "Fujii Kaze", album: "Prema", duration: 259, elapsedTime: 56.125 + (t - 40) * 1.25,
                            playing: true, playbackRate: 1.25, bundleIdentifier: lx, anchorElapsedTime: 56.125), at: at(t))
    }
    // 容差 0.1:恢复那一拍的前跳上界按秒算、不乘速度(resumeSeedSeconds),1.25 倍时少走 0.3 × 0.25 = 0.075。
    expectEqual(near(rig.shown(at: at(50.3)), 56.125 + 10.3 * 1.25, 0.1), true,
                "回放·洛雪 改速度后暂停、恢复: 它按新速度重报,照真值走(\(fmt(rig.shown(at: at(50.3)))))")
}

/// 洛雪开了开放 API:系统那份锚点慢 0.5 秒(晚到的开播锚点),它推的进度是准的 —— 屏上照它推的走,不再补晚到锚点那一截;
/// 停了一分半再放、声音还没走起来那段进度停着,屏上等着,走起来后接上。见 02 章决策 131。
@MainActor
private func replayLXMusicOpenAPIClock() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let rig = ReplayRig("lx-open-api")
    func api(_ progress: Double, at t: Double, advancing: Bool = true, status: String = "playing") -> LXMusicOpenAPI.State {
        var s = LXMusicOpenAPI.State()
        s.status = status; s.name = "离开我的依赖"; s.singer = "Fujii Kaze"; s.progress = progress; s.progressAt = at(t)
        s.advancing = advancing; s.playbackRate = 1
        return s
    }
    rig.source.replayResumeSignal(at: at(43.95))
    for t in stride(from: 44.5, through: 60.5, by: 2) {
        rig.lxAPI = api(t - 43.95 - 0.1, at: t - 0.1)
        rig.tick(mediaControl(lx, "离开我的依赖", anchor: 0, elapsed: t - 44.475, duration: 263), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(60.5)), 16.55, 0.03), true,
                "回放·洛雪 开放 API: 照它推的进度走,不跟慢 0.5 秒的系统锚点(\(fmt(rig.shown(at: at(60.5)))),想要 16.550)")
    rig.source.replayPlayerStateEvent(at: at(61), freeze: true)
    rig.lxAPI = api(17.05, at: 61, advancing: false, status: "paused")
    rig.tick(mediaControl(lx, "离开我的依赖", anchor: 16.5, elapsed: 16.5, duration: 263, playing: false), at: at(61.1))
    rig.source.replayResumeSignal(at: at(150))
    rig.lxAPI = api(17.05, at: 150.2, advancing: false)
    rig.tick(mediaControl(lx, "离开我的依赖", anchor: 17.05, elapsed: 17.35, duration: 263), at: at(150.3))
    expectEqual(near(rig.shown(at: at(150.3)), 17.05, 0.02), true,
                "回放·洛雪 开放 API: 恢复后声音没走起来,停在那份进度(\(fmt(rig.shown(at: at(150.3)))))")
    for t in stride(from: 151.3, through: 171.3, by: 2) {
        rig.lxAPI = api(17.05 + (t - 0.1 - 151.0), at: t - 0.1)
        rig.tick(mediaControl(lx, "离开我的依赖", anchor: 17.05, elapsed: 17.05 + t - 150.2, duration: 263), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(171.3)), 37.35, 0.03), true,
                "回放·洛雪 开放 API: 声音 151.0 走起来后照它推的走(\(fmt(rig.shown(at: at(171.3)))),想要 37.350)")
}

private let kkboxID = PlaybackPlayer.kkbox.bundleIdentifier

/// KKBOX 开播第一个锚点晚 0.18s(真实位置 = 读数 + 0.18),之后每秒重发的锚点都准:几拍之内对齐读数,
/// 而不是按 cleanExtrapolated 那档 0.4s 的门槛整首慢 0.18s。读数盖了读到的时刻(capturedAt)。
@MainActor
private func replayKKBOXFollowsRepublishedAnchor() {
    let rig = ReplayRig("kkbox-follow")
    rig.tick(mediaControl(kkboxID, "屬於我們的故事", anchor: 0.19, elapsed: 0.19, duration: 280, capturedAt: at(0)), at: at(0))
    for t in stride(from: 2.0, through: 12.0, by: 2) {
        let truth = 0.37 + t
        rig.tick(mediaControl(kkboxID, "屬於我們的故事", anchor: truth - 0.3, elapsed: truth, duration: 280, capturedAt: at(t)), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(12)), 12.37, 0.01), true,
                "回放·KKBOX: 开播锚点晚 0.18s,几拍之内对齐每秒重发的准锚点(\(rig.shown(at: at(12)).map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// KKBOX 暂停:暂停事件先到、冻住外推;这一拍快照里还是播放时最后那个锚点(旧一秒),真正的暂停锚点 0.2s 后才到。
/// 屏上先停在事件冻住的位置,锚点换了再换 —— 不先往回跳半秒多再跳回来。酷狗照旧按快照冻结值(对照)。
@MainActor
private func replayKKBOXPauseHoldsUntilPauseAnchor() {
    for (bundle, holds) in [(kkboxID, true), (PlaybackPlayer.kugou.bundleIdentifier, false)] {
        let rig = ReplayRig("pause-hold-\(holds)")
        for t in stride(from: 0.0, through: 20.0, by: 2) {
            rig.tick(mediaControl(bundle, "甲乙丙丁", anchor: 60 + t, elapsed: 60 + t, duration: 280, capturedAt: at(t)), at: at(t))
        }
        rig.source.replayPlayerStateEvent(at: at(21.0), freeze: true)
        rig.anchorPublishedWhilePaused = false
        rig.tick(mediaControl(bundle, "甲乙丙丁", anchor: 80.3, elapsed: 80.3, duration: 280, playing: false, capturedAt: at(21.05)), at: at(21.05))
        let held = rig.source.pausedPositionMs.map { Double($0) / 1000 }
        if holds {
            expectEqual(near(held, 81.0, 0.02), true,
                        "回放·KKBOX 暂停: 快照还是旧锚点时停在事件冻住的位置(\(held.map { String(format: "%.3f", $0) } ?? "nil"))")
        } else {
            expectEqual(near(held, 80.3, 0.001), true, "回放·酷狗暂停: 照旧按快照冻结值(对照)")
        }
        rig.anchorPublishedWhilePaused = true
        rig.tick(mediaControl(bundle, "甲乙丙丁", anchor: 80.85, elapsed: 80.85, duration: 280, playing: false, capturedAt: at(23)), at: at(23))
        let settled = rig.source.pausedPositionMs.map { Double($0) / 1000 }
        expectEqual(near(settled, 80.85, 0.001), true, "回放·暂停锚点到了换成它(\(bundle))")
    }
}

/// KKBOX 卡在加载:每秒重发的锚点断了,`MediaControlClient.republishHold` 交「停住」快照(没在走、位置停在锚点 + 1.5s、
/// `isWaitingToPlay`)。屏上停在那里,不再往前跑;下一份锚点到了从它接着走,往回只退一小段。
/// 数字取自真机《自由的你》:4.700 那份之后 7.44s 才到 5.141。
@MainActor
private func replayKKBOXStallHolds() {
    let rig = ReplayRig("kkbox-stall")
    for i in 0...4 {
        let t = Double(i) * 1.06
        rig.tick(mediaControl(kkboxID, "自由的你", anchor: 0.46 + t, elapsed: 0.46 + t, duration: 297, capturedAt: at(t)), at: at(t))
    }
    var held = mediaControl(kkboxID, "自由的你", anchor: 4.70, elapsed: 6.20, duration: 297, playing: false, capturedAt: at(5.79))
    held.isWaitingToPlay = true
    rig.tick(held, at: at(5.79))
    let during = rig.shown(at: at(9.0))
    expectEqual(near(during, 6.20, 0.01), true,
                "回放·KKBOX 卡在加载: 屏上停在锚点 + 1.5s、不往前跑(\(during.map { String(format: "%.3f", $0) } ?? "nil"))")
    rig.tick(held, at: at(7.79))
    rig.tick(mediaControl(kkboxID, "自由的你", anchor: 5.141, elapsed: 5.141, duration: 297, capturedAt: at(11.68)), at: at(11.68))
    let resumed = rig.shown(at: at(12.68))
    expectEqual(near(resumed, 6.141, 0.05), true,
                "回放·KKBOX 卡在加载: 下一份锚点到了从它接着走(\(resumed.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 网页播放器缓冲卡住(Chrome 里的 YouTube Music,真机数据):页面 currentTime 停在 59.920,快照层交「停住」快照(见
/// `MediaControlClient.webStallPosition`);卡住时暂停、再按播放都停在原处;缓冲好了浏览器按同一个 elapsed 重打锚点,从那里接着走。
@MainActor
private func replayWebStallHoldsAndResumes() {
    let rig = ReplayRig("web-stall")
    let chrome = "com.google.Chrome"
    let title = "Bohemian Rhapsody"
    let stalled = 59.920242
    for t in stride(from: 50.0, through: 58.0, by: 2) {
        rig.tick(mediaControl(chrome, title, anchor: 0, elapsed: t, duration: 359.461), at: at(t))
    }
    expectEqual(near(rig.shown(at: at(59)), 59), true, "回放·网页卡住: 卡住之前照常外推")
    func stall(playing: Bool) -> MediaControlSnapshot {
        var s = mediaControl(chrome, title, anchor: stalled, elapsed: stalled, duration: 359.461, playing: false)
        if playing { s.isWaitingToPlay = true }
        return s
    }
    rig.tick(stall(playing: true), at: at(60.2))
    expectEqual(near(rig.shown(at: at(60.2)), stalled, 0.001), true, "回放·网页卡住: 停在页面卡住的位置")
    rig.tick(stall(playing: true), at: at(62.2))
    expectEqual(near(rig.shown(at: at(90)), stalled, 0.001), true,
                "回放·网页卡住: 卡多久都停在原处(\(rig.shown(at: at(90)).map { String(format: "%.3f", $0) } ?? "nil"))")
    rig.tick(stall(playing: false), at: at(100))
    expectEqual(near(rig.shown(at: at(105)), stalled, 0.001), true, "回放·网页卡住: 卡住时暂停,暂停位置 = 卡住的位置")
    rig.tick(stall(playing: true), at: at(115))
    expectEqual(near(rig.shown(at: at(125)), stalled, 0.001), true, "回放·网页卡住: 卡着按播放仍停住")
    rig.tick(mediaControl(chrome, title, anchor: stalled, elapsed: stalled + 0.2, duration: 359.461), at: at(130.2))
    rig.tick(mediaControl(chrome, title, anchor: stalled, elapsed: stalled + 2.2, duration: 359.461), at: at(132.2))
    let resumed = rig.shown(at: at(134.2))
    expectEqual(near(resumed, stalled + 4.2, 0.05), true,
                "回放·网页卡住: 缓冲好了从卡住的位置接着走(\(resumed.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 页面内换歌(YouTube Music 在同一个标签页里切到下一首):新曲头一拍常常还没有时长。
/// 这一拍也要通知探针换歌,否则 A → B → A 切回来时探针还记着「A 已经探过」,一次都不探。
@MainActor
private func replayBrowserProbeReopensOnEveryTrackChange() {
    let rig = ReplayRig("browser-probe-reopen")
    rig.tick(mediaControl(safariMediaID, "My Universe", anchor: 0, elapsed: 40, duration: 282.181), at: at(0))
    rig.tick(.forReplay(title: "Dynamite", artist: "Fujii Kaze", album: "Prema", duration: nil, elapsedTime: 0,
                        playing: true, bundleIdentifier: safariMediaID, anchorElapsedTime: 0), at: at(2))
    rig.tick(.forReplay(title: "My Universe", artist: "Fujii Kaze", album: "Prema", duration: nil, elapsedTime: 0,
                        playing: false, bundleIdentifier: safariMediaID, anchorElapsedTime: 0), at: at(4))
    rig.tick(mediaControl(safariMediaID, "My Universe", anchor: 0, elapsed: 2, duration: 282.181), at: at(6))
    expectEqual(rig.browserTrackChanges, ["Fujii Kaze|My Universe", "Fujii Kaze|Dynamite", "Fujii Kaze|My Universe"],
                "回放·网页探针: 没有时长 / 没在播的换歌那一拍也重开额度")
}

/// 手动点播:上一首放到一半时点了另一首 → fresh 档。真实领先 0.271,
/// 手动点播按 fresh 先验扣;暂停事件那一刻屏上位置比冻结值多出的量,就是这一段的领先量还差多少,恢复播放后学进 fresh。
@MainActor
private func replaySpotifyManualStart() {
    let rig = ReplayRig("spotify-manual")
    rig.tick(spotify("還是會寂寞", raw: 90, duration: 272), at: at(0))
    rig.tick(spotify("還是會寂寞", raw: 92, duration: 272), at: at(2))
    let prior = LocalPlaybackSource.spotifyStartLeadPrior(.fresh)
    let trueLead = 0.061
    func raw(_ t: Double) -> Double { t - 3 + 0.076 }
    for t in stride(from: 3.0, through: 19.0, by: 2) {
        rig.tick(spotify("蝴蝶", raw: raw(t), duration: 283.2), at: at(t))
    }
    expectEqual(near(rig.source.replayReportedBiasSecs, prior, 0.001), true, "回放·Spotify 手动点播: 按 fresh 先验扣")
    expectEqual(near(rig.shown(at: at(19)), raw(19) - prior), true, "回放·Spotify 手动点播: 屏上 = 自己的钟 − 先验")
    // 暂停:通知先到(冻住外推),0.3s 后读到 Spotify 发布的冻结值。
    rig.source.replayPlayerStateEvent(at: at(19.5), freeze: true)
    let frozen = raw(19.5) - trueLead
    rig.tick(spotify("蝴蝶", raw: frozen, duration: 283.2, playing: false), at: at(19.8))
    expectEqual(near(rig.shown(at: at(19.8)), frozen, 0.001), true, "回放·Spotify 手动点播: 暂停后屏上 = 冻结值")
    expectEqual(rig.source.replayReportedBiasSecs, 0, "回放·Spotify 手动点播: 暂停作废偏置")
    expectEqual(rig.startLeadTable["fresh"], nil, "回放·Spotify 手动点播: 暂停那一拍只挂起样本、还没学")
    let jumps = rig.source.pauseJumpHistory.deltasByBundleID["com.spotify.client"] ?? []
    expectEqual(jumps.count == 1 && near(jumps[0], prior - trueLead, 0.002), true,
                "回放·Spotify 手动点播: 暂停那一拍的跳变量记进诊断记录(\(jumps))")
    let npValues = rig.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("np:") }
    expectEqual(JSONSerialization.isValidJSONObject(npValues), true,
                "回放·Spotify 手动点播: 写进偏好的 np: 键都能写成 JSON(AppSettingsMirror 整份写 JSON,Data 会让 App 退出)")
    rig.tick(spotify("蝴蝶", raw: frozen + 1, duration: 283.2), at: at(22))
    let learned = rig.startLeadTable["fresh"]
    expectEqual(near(learned, prior * 0.5 + trueLead * 0.5, 0.002), true,
                "回放·Spotify 手动点播: 暂停反推的 0.061 按头几个样本的 α=0.5 学进 fresh(\(learned.map { String(format: "%.4f", $0) } ?? "nil"))")
    expectEqual(rig.startLeadTable["afterAd"], nil, "回放·Spotify 手动点播: 不碰 afterAd")
}

/// App 在歌放到一半时启动:主线程还在忙,第一份读数读到 3.7s 后才处理。不拿它起锚,等下一拍新读数按「首次观察」处理
/// (fresh 先验);拿它起锚的话下一拍领先 3.7s,被当成拖动按 seek 档扣。见 02 章决策 221。
@MainActor
private func replaySpotifyStaleFirstReadingAfterLaunch() {
    let rig = ReplayRig("spotify-stale-first")
    rig.tick(spotify("180度", raw: 106.454, duration: 259, capturedAt: at(-3.7)), at: at(0))
    expectEqual(rig.shown(at: at(0)) == nil, true, "回放·Spotify 启动时旧读数: 读到 3.7s 后才处理的那拍不起锚")
    rig.tick(spotify("180度", raw: 110.160, duration: 259, capturedAt: at(0.3)), at: at(0.33))
    expectEqual(near(rig.source.replayReportedBiasSecs, LocalPlaybackSource.spotifyStartLeadPrior(.fresh), 0.001), true,
                "回放·Spotify 启动时旧读数: 下一拍按首次观察给 fresh、不当拖动(\(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    rig.tick(spotify("180度", raw: 112.16, duration: 259, capturedAt: at(2.33)), at: at(2.33))
    expectEqual(near(rig.shown(at: at(2.33)), 112.16 - LocalPlaybackSource.spotifyStartLeadPrior(.fresh), 0.05), true,
                "回放·Spotify 启动时旧读数: 之后照常跟着钟走")
}

/// 换了歌、这一拍位置算不了(没有时长 / Spotify 读数过期)时,上一首的总时长、冻结位置跟锚点一起拿掉,总时长换成这一首的。
/// 对照组没有这一拍:之后有了时长的那几拍,两组屏上位置、偏置逐拍相同,拿掉的只是展示状态,不碰位置判定。见 02 章决策 306。
@MainActor
private func replayTrackChangeWithoutPositionDropsPreviousTrack() {
    let soda = PlaybackPlayer.soda.bundleIdentifier
    var dropPreviousTrackRows: [Bool: [Double?]] = [:]
    for withGap in [true, false] {
        let rig = ReplayRig("drop-previous-no-duration-\(withGap)")
        for t in stride(from: 0.0, through: 20, by: 2) {
            rig.tick(mediaControl(soda, "My Anata", anchor: 0, elapsed: 0.3 + t, duration: 104), at: at(t))
        }
        rig.tick(mediaControl(soda, "My Anata", anchor: 21.3, elapsed: 21.3, duration: 104, playing: false), at: at(21))
        expectEqual(rig.source.pausedPositionMs != nil && rig.source.currentDurationMs == 104_000, true,
                    "回放·换歌缺时长: 上一首暂停着,冻结位置和总时长都在")
        if withGap {
            rig.tick(.forReplay(title: "情话", artist: "Fujii Kaze", album: "Prema", duration: nil, elapsedTime: 0.2,
                                playing: true, playbackRate: 1, bundleIdentifier: soda, anchorElapsedTime: 0), at: at(24))
            expectEqual([rig.source.currentDurationMs, rig.source.pausedPositionMs, rig.shown(at: at(24)).map { Int($0 * 1000) }],
                        [nil, nil, nil], "回放·换歌缺时长: 上一首的总时长、冻结位置、锚点都拿掉(展开卡不为它留进度条那 24pt)")
        }
        rig.tick(mediaControl(soda, "情话", anchor: 0, elapsed: 2.2, duration: 200), at: at(26))
        expectEqual(rig.source.currentDurationMs, 200_000, "回放·换歌缺时长: 有了时长照常发布这一首的")
        rig.tick(mediaControl(soda, "情话", anchor: 0, elapsed: 4.2, duration: 200), at: at(28))
        let row = [rig.shown(at: at(26)), rig.shown(at: at(28)), rig.shown(at: at(30)), rig.source.replayReportedBiasSecs]
        dropPreviousTrackRows[withGap] = row
    }
    expectEqual(dropPreviousTrackRows[true]?.map { $0.map { ($0 * 1000).rounded() } },
                dropPreviousTrackRows[false]?.map { $0.map { ($0 * 1000).rounded() } },
                "回放·换歌缺时长: 有没有缺时长那一拍,之后的屏上位置和偏置逐拍相同")

    for withStale in [true, false] {
        let rig = ReplayRig("drop-previous-spotify-stale-\(withStale)")
        for t in stride(from: 0.0, through: 20, by: 2) {
            rig.tick(spotify("180度", raw: 100 + t, duration: 259, capturedAt: at(t)), at: at(t))
        }
        if withStale {
            rig.tick(spotify("黑色柳丁", raw: 0.4, duration: 223, capturedAt: at(18.3)), at: at(22))
            expectEqual(rig.source.currentDurationMs == 223_000 && rig.shown(at: at(22)) == nil, true,
                        "回放·Spotify 换歌读数过期: 锚点拿掉,总时长当场换成这一首的,不留上一首的 259 秒")
        }
        rig.tick(spotify("黑色柳丁", raw: 2.4, duration: 223, capturedAt: at(24)), at: at(24))
        rig.tick(spotify("黑色柳丁", raw: 4.4, duration: 223, capturedAt: at(26)), at: at(26))
        dropPreviousTrackRows[withStale] = [rig.shown(at: at(24)), rig.shown(at: at(26)), rig.source.replayReportedBiasSecs]
    }
    expectEqual(dropPreviousTrackRows[true]?.map { $0.map { ($0 * 1000).rounded() } },
                dropPreviousTrackRows[false]?.map { $0.map { ($0 * 1000).rounded() } },
                "回放·Spotify 换歌读数过期: 有没有过期那一拍,之后的屏上位置和偏置逐拍相同")
}

/// 广告放完接着放:广告报 29.99s、29.09s 就结束。上一首是广告时归 afterAd,暂停反推的真实领先 0.496
/// 学进 afterAd;对照组上一首不是广告,新曲的钟差 0.92s、在预载容差以内,归 gapless、学进 gapless。
/// 两组都不碰 fresh。
@MainActor
private func replaySpotifyAfterAd() {
    for previousWasAd in [true, false] {
        let rig = ReplayRig("spotify-after-ad-\(previousWasAd)")
        let ad = "広告ナシで音楽を聴こう。"
        rig.tick(spotify(ad, artist: "Spotify", raw: 27.0, duration: 29.99), at: at(0), isAdBreak: previousWasAd)
        rig.tick(spotify(ad, artist: "Spotify", raw: 29.0, duration: 29.99), at: at(2), isAdBreak: previousWasAd)
        func raw(_ t: Double) -> Double { t - 2.6 + 0.527 }
        for t in stride(from: 2.6, through: 18.6, by: 2) {
            rig.tick(spotify("還是會寂寞", artist: "陳綺貞", raw: raw(t), duration: 272.29), at: at(t))
        }
        let label = previousWasAd ? "广告之后" : "对照(上一首不是广告)"
        let prior = LocalPlaybackSource.spotifyStartLeadPrior(previousWasAd ? .afterAd : .gapless)
        expectEqual(near(rig.source.replayReportedBiasSecs, prior, 0.001), true,
                    "回放·Spotify \(label): 按先验扣(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
        rig.source.replayPlayerStateEvent(at: at(19), freeze: true)
        let frozen = raw(19) - 0.496
        rig.tick(spotify("還是會寂寞", artist: "陳綺貞", raw: frozen, duration: 272.29, playing: false), at: at(19.3))
        expectEqual(rig.startLeadTable.isEmpty, true, "回放·Spotify \(label): 暂停那一拍只挂起样本、还没学")
        rig.tick(spotify("還是會寂寞", artist: "陳綺貞", raw: frozen + 1, duration: 272.29), at: at(22))
        let table = rig.startLeadTable
        let learnedKind = previousWasAd ? "afterAd" : "gapless"
        let otherKind = previousWasAd ? "gapless" : "afterAd"
        expectEqual(near(table[learnedKind], prior * 0.5 + 0.496 * 0.5, 0.002), true,
                    "回放·Spotify \(label): 暂停反推的 0.496 学进 \(learnedKind)(\(table[learnedKind].map { String(format: "%.4f", $0) } ?? "nil"))")
        expectEqual(table[otherKind], nil, "回放·Spotify \(label): 不碰 \(otherKind)")
        expectEqual(table["fresh"], nil, "回放·Spotify \(label): fresh 不被这个样本污染")
    }
}

/// 同一首里读数跳回开头:3s 内收到过「Playing、位置 0」通知 → 重新起播(fresh 先验);
/// 没有通知的大跳 → 拖动(seek 先验)。
@MainActor
private func replaySpotifySameTrackJump() {
    let rig = ReplayRig("spotify-jump")
    rig.tick(spotify("蝴蝶", raw: 60, duration: 283.2), at: at(0))
    rig.tick(spotify("蝴蝶", raw: 62, duration: 283.2), at: at(2))
    rig.source.replaySpotifyPlayingFromStartNotice(at: at(3.0))
    rig.tick(spotify("蝴蝶", raw: 0.25, duration: 283.2), at: at(3.3))
    let freshPrior = LocalPlaybackSource.spotifyStartLeadPrior(.fresh), seekPrior = LocalPlaybackSource.spotifyStartLeadPrior(.seek)
    expectEqual(near(rig.source.replayReportedBiasSecs, freshPrior, 0.001), true,
                "回放·Spotify 同曲重新起播: 按 fresh 先验扣(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    rig.tick(spotify("蝴蝶", raw: 2.25, duration: 283.2), at: at(5.3))
    rig.tick(spotify("蝴蝶", raw: 90.5, duration: 283.2), at: at(10))
    expectEqual(near(rig.source.replayReportedBiasSecs, seekPrior, 0.001), true,
                "回放·Spotify 同曲拖动: 按 seek 先验扣(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    expectEqual(near(rig.shown(at: at(10)), 90.5 - seekPrior), true, "回放·Spotify 同曲拖动: 屏上 = 自己的钟 − seek 先验")
}

/// 恢复播放看到晚了:暂停在 8.043,恢复信号先到,5.6s 后轮询才看到在播(media-control 卡满超时那一种)。
/// 按恢复信号的年龄播种、量出恢复领先,下一拍不当成拖动。
@MainActor
private func replaySpotifyLateResume() {
    let rig = ReplayRig("spotify-late-resume")
    rig.tick(spotify("APT.", artist: "ROSÉ", raw: 4.0, duration: 169.9), at: at(0))
    rig.tick(spotify("APT.", artist: "ROSÉ", raw: 6.0, duration: 169.9), at: at(2))
    rig.source.replayPlayerStateEvent(at: at(4.0), freeze: true)
    rig.tick(spotify("APT.", artist: "ROSÉ", raw: 8.043, duration: 169.9, playing: false), at: at(4.3))
    rig.source.replayResumeSignal(at: at(20))
    let lead = 0.349
    func raw(_ t: Double) -> Double { 8.043 + (t - 20) + lead }
    rig.tick(spotify("APT.", artist: "ROSÉ", raw: raw(25.597), duration: 169.9), at: at(25.597))
    expectEqual(near(rig.shown(at: at(25.597)), 13.640, 0.01), true,
                "回放·Spotify 恢复看到晚了: 按恢复信号的年龄播种(实际 \(rig.shown(at: at(25.597)).map { String(format: "%.3f", $0) } ?? "nil"))")
    expectEqual(near(rig.source.replayReportedBiasSecs, lead, 0.01), true,
                "回放·Spotify 恢复看到晚了: 量出恢复领先 0.349(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    rig.tick(spotify("APT.", artist: "ROSÉ", raw: raw(25.959), duration: 169.9), at: at(25.959))
    expectEqual(near(rig.source.replayReportedBiasSecs, lead, 0.01), true, "回放·Spotify 恢复看到晚了: 下一拍不当成拖动、偏置不变")
    expectEqual(near(rig.shown(at: at(25.959)), raw(25.959) - lead), true, "回放·Spotify 恢复看到晚了: 屏上 = 自己的钟 − 恢复领先")

    // 对照:没收到恢复信号、只有暂停那一刻的旧信号(轮询自己发现的恢复),照旧最多往前补 2 秒、不量恢复领先。
    let control = ReplayRig("spotify-late-resume-control")
    control.tick(spotify("APT.", artist: "ROSÉ", raw: 4.0, duration: 169.9), at: at(0))
    control.tick(spotify("APT.", artist: "ROSÉ", raw: 6.0, duration: 169.9), at: at(2))
    control.source.replayPlayerStateEvent(at: at(4.0), freeze: true)
    control.tick(spotify("APT.", artist: "ROSÉ", raw: 8.043, duration: 169.9, playing: false), at: at(4.3))
    control.tick(spotify("APT.", artist: "ROSÉ", raw: raw(25.597), duration: 169.9), at: at(25.597))
    expectEqual(near(control.shown(at: at(25.597)), 8.043 + LocalPlaybackSource.resumeMaxForwardCapSecs, 0.01), true,
                "回放·Spotify 恢复看到晚了(对照): 没有恢复信号照旧封顶 2 秒")
    expectEqual(control.source.replayReportedBiasSecs, 0, "回放·Spotify 恢复看到晚了(对照): 没有恢复信号不量恢复领先")
}

/// 旧版本学的表:fresh 混着别的起播方式的样本,读表那一刻作废、退回先验,它的样本数一起清掉;别的档按版本 4 平移、样本数保留。
@MainActor
private func replaySpotifyStartLeadMigration() {
    let rig = ReplayRig("spotify-migration")
    rig.defaults.set(["fresh": 0.598, "gapless": 0.705, "seek": 0.466], forKey: "np:spotifyStartLeadByKind")
    rig.defaults.set(["fresh": 5, "gapless": 2, "seek": 2], forKey: "np:spotifyStartLeadSamplesByKind")
    rig.defaults.set(2, forKey: "np:spotifyStartLeadSchema")
    rig.tick(spotify("蝴蝶", raw: 0.076, duration: 283.2), at: at(0))
    expectEqual(near(rig.source.replayReportedBiasSecs, LocalPlaybackSource.spotifyStartLeadPrior(.fresh), 0.001), true,
                "回放·起播领先表迁移: 旧 fresh 0.598 作废,按先验扣")
    expectEqual(rig.defaults.object(forKey: "np:spotifyStartLeadSchema") as? Int, LocalPlaybackSource.spotifyStartLeadSchema,
                "回放·起播领先表迁移: 版本号写回")
    let migrated = rig.startLeadTable
    expectEqual(migrated.keys.sorted(), ["gapless", "seek"], "回放·起播领先表迁移: 只删 fresh")
    expectEqual(near(migrated["gapless"], 0.435, 0.0005) && near(migrated["seek"], 0.196, 0.0005), true,
                "回放·起播领先表迁移: 别的档减 0.27(\(migrated))")
    expectEqual(rig.defaults.dictionary(forKey: "np:spotifyStartLeadSamplesByKind") as? [String: Int], ["gapless": 2, "seek": 2],
                "回放·起播领先表迁移: fresh 的样本数一起清掉")
}

/// Safari 恢复播放卡顿:恢复锚点按按下播放那一刻打、页面的钟晚 0.27s 才走。
/// 精确读数量出来折进偏置 → 屏上对齐页面的钟;Safari 下一次重发锚点(真值)时偏置作废;暂停残差归零。
@MainActor
private func replaySafariResumeStall() {
    let rig = ReplayRig("safari-resume-stall")
    let title = "Okay, Goodbye"
    for t in [0.0, 2, 4] {
        rig.tick(mediaControl(safariMediaID, title, anchor: 200, elapsed: 200 + t, duration: 231, capturedAt: at(t)), at: at(t))
    }
    rig.source.replayPlayerStateEvent(at: at(5), freeze: true)
    rig.tick(mediaControl(safariMediaID, title, anchor: 205, elapsed: 205, duration: 231, playing: false, capturedAt: at(5.3)), at: at(5.3))
    expectEqual(near(rig.shown(at: at(5.3)), 205, 0.001), true, "回放·Safari 恢复卡顿: 暂停位置 = Safari 冻结值")
    // 恢复:锚点 205 @ 20.0,页面的钟 20.27 才开始走。
    let stall = 0.27
    func page(_ t: Double) -> Double { 205 + (t - 20 - stall) }
    func stream(_ t: Double) -> Double { 205 + (t - 20) }
    rig.source.replayPlayerStateEvent(at: at(20), freeze: false)
    let resumed = mediaControl(safariMediaID, title, anchor: 205, elapsed: stream(20.33), duration: 231, capturedAt: at(20.33))
    rig.tick(resumed, at: at(20.33))
    expectEqual(rig.browserReopened, [resumed.identityKey], "回放·Safari 恢复卡顿: 恢复那一拍重开探测额度")
    rig.browserCorrection = (resumed.identityKey, at(22.5), true, { page($0.timeIntervalSince(replayT0)) })
    for t in [22.33, 24.33] {
        rig.tick(mediaControl(safariMediaID, title, anchor: 205, elapsed: stream(t), duration: 231, capturedAt: at(t)), at: at(t))
    }
    expectEqual(near(rig.source.replayReportedBiasSecs, stall, 0.005), true,
                "回放·Safari 恢复卡顿: 精确读数量出锚点领先 0.27 折进偏置(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    expectEqual(near(rig.shown(at: at(24.33)), page(24.33)), true, "回放·Safari 恢复卡顿: 重锚到页面的钟")
    expectEqual(rig.biasWrites.isEmpty, true, "回放·Safari 恢复卡顿: 网页的偏置不落盘(只有 Spotify 的会在重启后接回)")
    rig.tick(mediaControl(safariMediaID, title, anchor: 205, elapsed: stream(26.33), duration: 231, capturedAt: at(26.33)), at: at(26.33))
    expectEqual(near(rig.shown(at: at(26.33)), page(26.33)), true, "回放·Safari 恢复卡顿: 下一拍流读数扣偏置后不被伺服拽回")
    // Safari 因时长微调重发锚点(真值):偏置作废,屏上仍在页面的钟上。
    rig.tick(mediaControl(safariMediaID, title, anchor: page(40), elapsed: page(40), duration: 230.91, capturedAt: at(40)), at: at(40))
    expectEqual(rig.source.replayReportedBiasSecs, 0, "回放·Safari 恢复卡顿: Safari 重发锚点即作废偏置")
    expectEqual(near(rig.shown(at: at(40)), page(40)), true, "回放·Safari 恢复卡顿: 重发之后仍对齐")
    rig.source.replayPlayerStateEvent(at: at(45), freeze: true)
    let shownAtPause = rig.shown(at: at(45))
    rig.tick(mediaControl(safariMediaID, title, anchor: page(45), elapsed: page(45), duration: 230.91, playing: false, capturedAt: at(45.3)), at: at(45.3))
    expectEqual(shownAtPause.map { near(page(45), $0, 0.02) }, true,
                "回放·Safari 恢复卡顿: 暂停残差归零(屏上 \(shownAtPause.map { String(format: "%.3f", $0) } ?? "nil") 对冻结值 \(String(format: "%.3f", page(45))))")
}

/// 整秒读数在 Safari 上不用:后台标签页的文字晚 2~3s,本来要被拉回 1.45s。Chrome 照旧采信。
@MainActor
private func replaySafariFloorReadingIgnored() {
    for bundle in [safariMediaID, "com.google.Chrome"] {
        let rig = ReplayRig("floor-\(bundle)")
        let first = mediaControl(bundle, "Boston", anchor: 100, elapsed: 100, duration: 170.86, capturedAt: at(0))
        rig.tick(first, at: at(0))
        rig.browserCorrection = (first.identityKey, at(1), false, { 100 + $0.timeIntervalSince(replayT0) - 1.45 })
        rig.tick(mediaControl(bundle, "Boston", anchor: 100, elapsed: 102, duration: 170.86, capturedAt: at(2)), at: at(2))
        if bundle == safariMediaID {
            expectEqual(near(rig.shown(at: at(2)), 102), true, "回放·整秒读数: Safari 忽略,屏上仍是 Safari 的钟")
        } else {
            expectEqual(near(rig.shown(at: at(2)), 100.55), true, "回放·整秒读数: Chrome 采信(锚点会冻住,仍要靠它)")
        }
    }
}

/// 读数时刻补偿:App 启动那一拍主线程晚处理 0.87s,Safari 的读数按读到的时刻补到处理那一刻。
@MainActor
private func replayCaptureLag() {
    let rig = ReplayRig("capture-lag")
    rig.tick(mediaControl(safariMediaID, "Miree", anchor: 120.431, elapsed: 160.0, duration: 242.61, capturedAt: at(-0.87)), at: at(0))
    expectEqual(near(rig.shown(at: at(0)), 160.87), true, "回放·读数时刻: 补上 0.87s 处理延迟")
    let late = ReplayRig("capture-lag-stale")
    late.tick(mediaControl(safariMediaID, "Miree", anchor: 120.431, elapsed: 160.0, duration: 242.61, capturedAt: at(-3)), at: at(0))
    expectEqual(near(late.shown(at: at(0)), 160.0), true, "回放·读数时刻: 超过 2s 当读数不可信,不补")
}

/// 没登记的播放器(走默认档),滞后学习的几条回放拿它当代表。
private let unlistedPlayerID = "com.example.unlisted-player"

/// 走滞后学习的播放器:开播锚点晚打、整首恒定落后;播放器曲中重发一次真值锚点时学到滞后量(第一份直接采信),
/// 下一首开播直接预置(滞后 0.43)。
@MainActor
private func replayUnlistedAnchorLag() {
    let rig = ReplayRig("unlisted-lag")
    let player = unlistedPlayerID
    let lag = 0.43
    for t in stride(from: 0.0, through: 98, by: 2) {
        rig.tick(mediaControl(player, "My Anata", anchor: 0, elapsed: 0.3 + t, duration: 104), at: at(t))
    }
    rig.tick(mediaControl(player, "My Anata", anchor: 100.3 + lag, elapsed: 100.3 + lag, duration: 104), at: at(100))
    let table = rig.defaults.string(forKey: "np:anchorLagByPlayer")
        .flatMap { $0.data(using: .utf8) }
        .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    expectEqual(near(table[player], lag, 0.01), true,
                "回放·没登记的播放器锚点滞后: 曲中重发的真值锚点学到 0.43(\(table[player].map { String(format: "%.3f", $0) } ?? "nil"))")
    rig.tick(mediaControl(player, "情话", anchor: 0, elapsed: 0.2, duration: 200), at: at(104.2))
    expectEqual(near(rig.shown(at: at(104.2)), 0.2 + lag, 0.01), true, "回放·没登记的播放器锚点滞后: 下一首开播预置 +0.43")
}

/// 汽水换歌连播:真机那三份(只换歌名的、0.534 秒后开播那份、再重报一份),锚点在解码时已挪回真起点。
/// 以前学到 0.43 的和没学过的走出来一样,不再补第二遍,也不按旧歌剩下的时长扣;曲中准锚点来了也不学。
@MainActor
private func replaySodaStartOnce() {
    let soda = PlaybackPlayer.soda.bundleIdentifier
    SodaSessionAnchor.restart(store: .init(read: { nil }, write: { _ in }))
    defer { SodaSessionAnchor.restart(store: .file) }
    let base = Date().timeIntervalSince1970.rounded()
    /// 系统会话这一份挪过之后、推到 `now`(相对 base 的秒数)的快照。
    func read(_ title: String, _ artist: String, _ duration: Double, _ elapsed: Double, _ stamp: Double, now: Double) -> MediaControlSnapshot? {
        let s = SodaSessionAnchor.filled(
            bundleID: soda, title: title, artist: artist, album: artist, playing: true, elapsed: elapsed,
            timestamp: MediaControlMicros.timestampString((base + stamp) * 1_000_000), rate: 1, duration: duration, now: Date(timeIntervalSince1970: base + now))
        guard let anchor = s.elapsed, let at = MediaControlClient.parseTimestamp(s.timestamp) else { return nil }
        return .forReplay(title: title, artist: artist, album: artist, duration: duration, elapsedTime: anchor + base + now - at.timeIntervalSince1970,
                          playing: true, playbackRate: 1, bundleIdentifier: soda, anchorElapsedTime: anchor,
                          capturedAt: Date(timeIntervalSince1970: base + now))
    }
    func run(_ learned: Double?) -> (shown: [Double], bias: Double, table: Double?, late: [Double]) {
        SodaSessionAnchor.restart(store: .init(read: { nil }, write: { _ in }))
        let rig = ReplayRig("soda-start-\(learned.map { "\($0)" } ?? "none")")
        if let learned { rig.defaults.set("{\"\(soda)\":\(learned)}", forKey: "np:anchorLagByPlayer") }
        func tick(_ s: MediaControlSnapshot?, _ now: Double) {
            guard let s else { return expectEqual(false, true, "回放·汽水开播: 每一份都有位置和时刻") }
            rig.tick(s, at: Date(timeIntervalSince1970: base + now))
        }
        for now in stride(from: -100.0, through: -2, by: 2) { tick(read("旧歌", "甲", 100, 0, -100, now: now), now) }
        tick(read("新歌", "甲", 100, 0, 0, now: 0.05), 0.05)
        tick(read("新歌", "乙", 180, 0, 0.534, now: 0.56), 0.56)
        var shown: [Double] = [], late: [Double] = []
        for now in stride(from: 1.4, through: 31.4, by: 2) {
            tick(read("新歌", "乙", 180, 0, 1.2, now: now), now)
            shown.append((rig.shown(at: Date(timeIntervalSince1970: base + now)) ?? -1) - now)
        }
        let bias = rig.source.replayReportedBiasSecs
        tick(read("新歌", "乙", 180, 34, 33.5, now: 33.6), 33.6)
        // 刚跳到曲尾就按下一首:位置 0 的第一份离跳转那份 0.6 秒(压后才发),第二份晚 0.57 秒才定得下起点。
        tick(read("新歌", "乙", 180, 176.8, 40, now: 40.1), 40.1)
        tick(read("第三首", "丙", 200, 0, 40.6, now: 40.65), 40.65)
        for now in stride(from: 41.4, through: 61.4, by: 2) {
            tick(read("第三首", "丙", 200, 0, 41.17, now: now), now)
            late.append((rig.shown(at: Date(timeIntervalSince1970: base + now)) ?? -1) - now + 41.17)
        }
        return (shown, bias, learnedLagTable(rig)[soda], late)
    }
    let want = SodaSessionAnchor.startLagSecs - 0.534
    for learned in [nil, 0.43] as [Double?] {
        let out = run(learned)
        let worst = out.shown.map { abs($0 - want) }.max() ?? 9
        expectEqual([worst < 0.02, out.bias == 0, out.table == learned], [true, true, true],
                    "回放·汽水开播(\(learned.map { "学过 \($0)" } ?? "没学过")): 从头到尾按挪好的起点走、偏置为 0、滞后表不动(最多差 \(String(format: "%.3f", worst)))")
        let off = out.late.map { abs($0 - SodaSessionAnchor.heldBackPairLagSecs - 0.57) }.max() ?? 9
        expectEqual(off < 0.02, true, "回放·汽水曲尾换歌: 第二份定下的起点当拍到屏上(最多差 \(String(format: "%.3f", off)))")
    }
}

/// Pear Desktop:开播锚点比真声晚约 0.4 秒、不估自然切歌超前量。开播按学到的滞后补上之后,这一截要一直保持到锚点换掉,
/// 伺服不能拿原始锚点把它拉回去;曲中重发的准锚点跟补过的位置比,学到的是真残差(真机见 02 章决策 235)。
@MainActor
private func replayPearHeldAnchorLag() {
    let pear = PlaybackPlayer.pearDesktop.bundleIdentifier
    func run(_ name: String, learned: Double) -> (shown: [Double: Double?], table: Double?) {
        let rig = ReplayRig(name)
        rig.defaults.set("{\"\(pear)\":\(learned)}", forKey: "np:anchorLagByPlayer")
        var shown: [Double: Double?] = [:]
        for t in stride(from: 0.0, through: 46, by: 1) {
            rig.tick(mediaControl(pear, "September", anchor: 0, elapsed: 0.27 + t, duration: 215), at: at(t))
            if [0, 6, 12, 20, 46].contains(t) { shown[t] = rig.shown(at: at(t)) }
        }
        rig.tick(mediaControl(pear, "September", anchor: 48.67, elapsed: 48.67, duration: 215), at: at(48))
        return (shown, learnedLagTable(rig)[pear])
    }
    // 补的这一截超过伺服门槛时,不保持就会被一步步拉回原始锚点(真机:补 1.5 秒,约每 6 秒拉回 0.49)。
    let held = run("pear-lag-held", learned: 0.9)
    for t in [0.0, 6, 12, 20, 46] {
        let v = held.shown[t] ?? nil
        expectEqual(near(v, 0.27 + t + 0.9, 0.02), true,
                    "回放·Pear 锚点滞后: 开播补的 0.9 秒在 \(Int(t)) 秒时仍在(\(v.map { String(format: "%.3f", $0) } ?? "nil"))")
    }
    let settled = run("pear-lag-settled", learned: 0.4)
    expectEqual(near(settled.table, 0.4, 0.02), true,
                "回放·Pear 锚点滞后: 曲中重发的准锚点量到的残差约 0,学到的值不涨(\(settled.table.map { String(format: "%.3f", $0) } ?? "nil"))")
    let capped = run("pear-lag-capped", learned: 1.5)
    expectEqual((capped.table ?? 1.5) < 1.2, true,
                "回放·Pear 锚点滞后: 学偏到 1.5 的,曲中重发的准锚点把它往下拉(\(capped.table.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// any-listen:开播锚点比真声晚约 0.45 秒,开播按学到的滞后补上;暂停那一份报的是真实停住的位置,补的那一截不能带进停住的位置,
/// 暂停中跳到别处、再恢复时也不能带进新锚点(真机:不保持时停住处多 0.41、跳到 20 秒恢复后整段超前 0.32,见 02 章决策 323)。
@MainActor
private func replayAnyListenSeedDroppedAtPause() {
    let rig = ReplayRig("anylisten-seed-pause")
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    rig.defaults.set("{\"\(al)\":0.43}", forKey: "np:anchorLagByPlayer")
    for t in stride(from: 0.0, through: 14, by: 1) {
        rig.tick(mediaControl(al, "AL Click D", anchor: 0, elapsed: t, duration: 30), at: at(t))
    }
    let seeded = rig.shown(at: at(10))
    expectEqual(near(seeded, 10.43, 0.02), true,
                "回放·any-listen 锚点滞后: 开播补的 0.43 秒在 10 秒时仍在(\(seeded.map { String(format: "%.3f", $0) } ?? "nil"))")
    for t in stride(from: 15.0, through: 18, by: 1) {
        rig.tick(mediaControl(al, "AL Click D", anchor: 14.45, elapsed: 14.45, duration: 30, playing: false), at: at(t))
    }
    let paused = rig.shown(at: at(18))
    expectEqual(near(paused, 14.45, 0.02), true,
                "回放·any-listen 锚点滞后: 暂停停在它报的真实位置,不带补的那截(\(paused.map { String(format: "%.3f", $0) } ?? "nil"))")
    // 停着时在 Lyrimuse 里跳到 20 秒:它收下了但不重发锚点,快照照旧是停下时那份。
    rig.source.replaySentSeek(toSeconds: 20, at: at(18.2))
    for t in [18.4, 20, 22, 24, 30] {
        rig.tick(mediaControl(al, "AL Click D", anchor: 14.45, elapsed: 14.45, duration: 30, playing: false), at: at(t))
        let held = rig.shown(at: at(t))
        expectEqual(near(held, 20, 0.02), true,
                    "回放·any-listen 暂停中跳转: 隔 \(t - 18.2) 秒仍停在目标上(\(held.map { String(format: "%.3f", $0) } ?? "nil"))")
    }
    for t in stride(from: 31.0, through: 38, by: 1) {
        rig.tick(mediaControl(al, "AL Click D", anchor: 20, elapsed: 20 + (t - 31), duration: 30), at: at(t))
    }
    let resumed = rig.shown(at: at(38))
    expectEqual(near(resumed, 27, 0.05), true,
                "回放·any-listen 锚点滞后: 暂停中跳到 20 秒再恢复,跟新锚点走、不带补的那截(\(resumed.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 学到的锚点滞后只补开播写的 0 秒锚点:Lyrimuse 中途启动时头一次看到的那份如果是暂停恢复、拖动写的(位置不在开头),它是准的,
/// 不补。any-listen 没学过时按 0.46 补开播那份。别的播放器照旧都补。见 02 章决策 464。
@MainActor
private func replayAnchorLagSeedOnlyAtStart() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let al = PlaybackPlayer.anyListen.bundleIdentifier, pear = PlaybackPlayer.pearDesktop.bundleIdentifier
    /// 中途启动后头几拍:锚点位置 `anchor`,启动时已走了 30 秒。
    func launch(_ bundle: String, anchor: Double, learned: Double?) -> Double? {
        let rig = ReplayRig("lag-seed-\(bundle)-\(anchor)")
        if let learned { rig.defaults.set("{\"\(bundle)\":\(learned)}", forKey: "np:anchorLagByPlayer") }
        for t in stride(from: 0.0, through: 8, by: 2) {
            rig.tick(mediaControl(bundle, "AL Click E", anchor: anchor, elapsed: anchor + 30 + t, duration: 200), at: at(t))
        }
        return rig.shown(at: at(8))
    }
    for bundle in [al, pear] {
        let resumed = launch(bundle, anchor: 40.2, learned: 0.46), started = launch(bundle, anchor: 0, learned: 0.46)
        expectEqual(near(resumed, 78.2, 0.02), true, "回放·锚点滞后(\(bundle)): 启动时是恢复写的锚点,不补(\(fmt(resumed)))")
        expectEqual(near(started, 38.46, 0.02), true, "回放·锚点滞后(\(bundle)): 启动时还是开播那份,照补(\(fmt(started)))")
    }
    let fresh = launch(al, anchor: 0, learned: nil), freshResumed = launch(al, anchor: 40.2, learned: nil), freshPear = launch(pear, anchor: 0, learned: nil)
    expectEqual(near(fresh, 38.46, 0.02), true, "回放·锚点滞后: any-listen 没学过,开播那份先按 0.46 补(\(fmt(fresh)))")
    expectEqual(near(freshResumed, 78.2, 0.02), true, "回放·锚点滞后: any-listen 没学过,恢复写的锚点不补(\(fmt(freshResumed)))")
    expectEqual(near(freshPear, 38, 0.02), true, "回放·锚点滞后: 别的播放器没学过不补(\(fmt(freshPear)))")
    // 没学过时先补了 0.46、暂停帧量出还差 0.04:学进去的是 0.50,不是从 0 起的 0.04。
    let rig = ReplayRig("lag-prior-learns")
    for t in stride(from: 0.0, through: 14, by: 1) {
        rig.tick(mediaControl(al, "AL Click F", anchor: 0, elapsed: t, duration: 200), at: at(t))
    }
    rig.source.replayPlayerStateEvent(at: at(14.5), freeze: true)
    rig.tick(mediaControl(al, "AL Click F", anchor: 15, elapsed: 15, duration: 200, playing: false, capturedAt: at(14.5)), at: at(14.6))
    let table = rig.defaults.string(forKey: "np:anchorLagByPlayer") ?? ""
    expectEqual(near(fmtLag(table, al), 0.5, 0.03), true, "回放·锚点滞后: 头一次学是在 0.46 上接着学(\(table))")
    // 启动时看到的是 0.5 秒处恢复写的那份:没补过,后面暂停帧差出来的不是开播滞后,不学。
    let nearStart = ReplayRig("lag-resumed-near-start")
    nearStart.defaults.set("{\"\(al)\":0.46}", forKey: "np:anchorLagByPlayer")
    for t in stride(from: 0.0, through: 14, by: 1) {
        nearStart.tick(mediaControl(al, "AL Click G", anchor: 0.5, elapsed: 0.8 + t, duration: 200), at: at(t))
    }
    nearStart.source.replayPlayerStateEvent(at: at(14.5), freeze: true)
    nearStart.tick(mediaControl(al, "AL Click G", anchor: 15.6, elapsed: 15.6, duration: 200, playing: false, capturedAt: at(14.5)), at: at(14.6))
    let kept = nearStart.defaults.string(forKey: "np:anchorLagByPlayer") ?? ""
    expectEqual(near(fmtLag(kept, al), 0.46, 0.001), true, "回放·锚点滞后: 从 0.5 秒处恢复的锚点不当开播样本学(\(kept))")
}

/// `np:anchorLagByPlayer` 里某一家的值。
private func fmtLag(_ table: String, _ bundle: String) -> Double? {
    (try? JSONSerialization.jsonObject(with: Data(table.utf8)) as? [String: Double])?[bundle]
}

/// 事件流漏了换歌那几行(没有在放信号、也没报过新锚点),只剩轮询读到晚到的 0 秒锚点:网易云按平时晚多少补,之后几拍保持住。
/// 事件流正常、App 刚启动、别的播放器都不补。洛雪反过来:事件流报过锚点、又一直在放没停过的才补。见 02 章决策 464。
@MainActor
private func replayMissedStartSignals() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let ne = PlaybackPlayer.netease.bundleIdentifier, lx = PlaybackPlayer.lxMusic.bundleIdentifier
    func play(_ bundle: String, seen: Bool = false, signalAt: Double? = nil, relaunch: Bool = false,
              late: Double = 0) -> Double? {
        let rig = ReplayRig("missed-start-\(bundle)-\(seen)")
        rig.anchorSeenByStream = seen
        if !relaunch {
            for t in stride(from: 0.0, through: 12, by: 2) {
                rig.tick(mediaControl(bundle, "u got me", anchor: 40, elapsed: 40 + t, duration: 212), at: at(t))
            }
        }
        if let signalAt { rig.source.replayResumeSignal(at: at(signalAt)) }
        for t in stride(from: 14.0, through: 40, by: 2) {
            rig.tick(mediaControl(bundle, "Pretty Eyes", anchor: 0, elapsed: t - 13 - (t == 14 ? late : 0), duration: 209), at: at(t))
        }
        return rig.shown(at: at(40))
    }
    let neLead = LocalPlaybackSource.neteaseMissedSignalLeadSecs, lxLead = LocalPlaybackSource.lxMusicSteadySwitchLeadSecs
    expectEqual(near(play(ne), 27 + neLead, 0.02), true, "回放·漏了开播信号: 网易云补 \(neLead)、26 秒后还在(\(fmt(play(ne))))")
    let jitter = play(ne, late: 0.5)
    expectEqual(near(jitter, 27 + neLead, 0.05), true, "回放·漏了开播信号: 头一拍读数晚 0.5 秒、下一拍追平,补的那截不掉(\(fmt(jitter)))")
    expectEqual(near(play(ne, seen: true), 27, 0.02), true, "回放·漏了开播信号: 事件流报过这份锚点,不补(\(fmt(play(ne, seen: true))))")
    expectEqual(near(play(lx, seen: true), 27 + lxLead, 0.02), true, "回放·洛雪直接换歌: 补 \(lxLead)、26 秒后还在(\(fmt(play(lx, seen: true))))")
    expectEqual(near(play(lx), 27, 0.02), true, "回放·洛雪直接换歌: 事件流没报过锚点,分不出缓冲过没有,不补(\(fmt(play(lx))))")
    expectEqual(near(play(lx, seen: true, signalAt: 13), 27, 0.02), true, "回放·洛雪直接换歌: 缓冲完出声时才报在放,不补")
    expectEqual(near(play(lx, seen: true, relaunch: true), 27, 0.02), true, "回放·洛雪直接换歌: App 刚启动不补")
    expectEqual(near(play(ne, relaunch: true), 27, 0.02), true, "回放·漏了开播信号: App 刚启动说明不了漏没漏,不补(\(fmt(play(ne, relaunch: true))))")
    expectEqual(near(play(PlaybackPlayer.kkbox.bundleIdentifier), 27, 0.02), true, "回放·漏了开播信号: 别的播放器不补")
}

/// any-listen 单曲循环:放到曲尾撤会话约 0.5 秒,再从 0 秒报起,这份锚点跟换歌开播那份一样晚。回到开头这一拍按开播补学到的
/// 滞后并保持;曲中拖回 0 秒的不补,播放顺序不是单曲循环时曲尾拖回 0 秒的不补,Pear(补的那截也保持、但没测过回绕)不补
/// (真机修前整圈慢 0.49 秒,见 02 章决策 326)。
@MainActor
private func replayAnyListenLoopRestartSeeded() {
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    func run(_ name: String, bundle: String, wrapAt: Double,
             mode: MusicPlaybackController.MusicPlaybackMode? = .repeatOne) -> (wrapped: Double?, later: Double?) {
        let rig = ReplayRig(name)
        rig.anyListenMode = mode
        rig.defaults.set("{\"\(bundle)\":0.43}", forKey: "np:anchorLagByPlayer")
        for t in stride(from: 0.0, through: wrapAt - 1, by: 1) {
            rig.tick(mediaControl(bundle, "AL Click A", anchor: 0, elapsed: t, duration: 60), at: at(t))
        }
        let restart = wrapAt + 0.5
        for t in stride(from: restart, through: restart + 12, by: 1) {
            rig.tick(mediaControl(bundle, "AL Click A", anchor: 0, elapsed: t - restart, duration: 60), at: at(t))
        }
        return (rig.shown(at: at(restart)), rig.shown(at: at(restart + 12)))
    }
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let loop = run("anylisten-loop-restart", bundle: al, wrapAt: 60)
    expectEqual(near(loop.wrapped, 0.43, 0.02), true, "回放·any-listen 单曲循环: 回到开头那一拍补上 0.43(\(fmt(loop.wrapped)))")
    expectEqual(near(loop.later, 12.43, 0.02), true, "回放·any-listen 单曲循环: 补的那截一整圈都在(\(fmt(loop.later)))")
    let drag = run("anylisten-drag-to-start", bundle: al, wrapAt: 30)
    expectEqual(near(drag.later, 12, 0.02), true, "回放·any-listen 曲中拖回 0 秒: 拖动的锚点是准的,不补(\(fmt(drag.later)))")
    let tailDrag = run("anylisten-tail-drag-to-start", bundle: al, wrapAt: 60, mode: .repeatAll)
    expectEqual(near(tailDrag.later, 12, 0.02), true,
                "回放·any-listen 列表循环时曲尾拖回 0 秒: 不是单曲循环回绕,不补(\(fmt(tailDrag.later)))")
    let unknown = run("anylisten-loop-unknown-mode", bundle: al, wrapAt: 60, mode: nil)
    expectEqual(near(unknown.later, 12.43, 0.02), true, "回放·any-listen 读不到播放顺序: 照旧按回绕补(\(fmt(unknown.later)))")
    let pear = run("pear-loop-restart", bundle: PlaybackPlayer.pearDesktop.bundleIdentifier, wrapAt: 60)
    expectEqual(near(pear.later, 12, 0.02), true, "回放·Pear 回到开头: 只对实测过的 any-listen 补(\(fmt(pear.later)))")
}

/// any-listen 冷启动续播:配置 1.57 倍速,系统会话报在放、0 倍速、锚点 0.26 秒,读数按 1 倍速外推,整圈不重报(配置是启动前写的)。按配置的速度走,
/// 不按 1 倍速;配置是 1 倍速时照旧(真机修前第一圈回绕前屏上才 38.9 秒,见 02 章决策 332)。
@MainActor
private func replayAnyListenColdStartZeroRate() {
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    func run(_ name: String, configRate: Double) -> Double? {
        let rig = ReplayRig(name)
        rig.anyListenMode = .repeatOne
        rig.anyListenRate = LXMusicPlaybackRate.Setting(rate: configRate, changedAt: at(-30))
        for t in stride(from: 0.0, through: 20, by: 0.5) {
            rig.tick(.forReplay(title: "AL Click A", artist: "Fujii Kaze", album: "Prema", duration: 60, elapsedTime: 0.26 + t,
                                playing: true, playbackRate: 0, bundleIdentifier: al, anchorElapsedTime: 0.26), at: at(t))
        }
        return rig.shown(at: at(20))
    }
    let fast = run("anylisten-cold-zero-rate", configRate: 1.57)
    expectEqual(near(fast, 0.26 + 20 * 1.57, 0.05), true,
                "回放·any-listen 冷启动报 0 倍速、配置 1.57: 按 1.57 走(\(fmt(fast)),按 1 倍速是 \(fmt(0.26 + 20)))")
    let one = run("anylisten-cold-zero-rate-1x", configRate: 1)
    expectEqual(near(one, 0.26 + 20, 0.05), true, "回放·any-listen 冷启动报 0 倍速、配置 1 倍: 照旧按 1 倍走(\(fmt(one)))")
}

/// any-listen 1.57 倍速单曲循环暂停后恢复、很快放到曲尾、没撤会话就回开头:那份 0 秒锚点有时准(停在 59.24 恢复、先跳曲尾 59.45 再回开头
/// 那两次晚 0.05~0.06 秒,墙钟)、有时跟自然回绕一样晚(停在 59.62 恢复那次晚 0.47 秒),学到的滞后对哪边都不准。这一次按越界量补:
/// 声音按恢复时的位置和倍速放到曲尾就回开头,锚点晚多少补多少;真机修前照学到的补,准的那两次整圈超前 0.61 / 0.64 秒(文件时间)。
/// 回开头之前撤过会话的跟自然回绕一样晚,照学到的补(按越界量补那一版真机三次超前 0.29~0.50 秒),见 02 章决策 332。
@MainActor
private func replayAnyListenResumeThenLoopRestart() {
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    let rate = 1.57
    func snap(_ elapsed: Double, anchor: Double, playing: Bool = true) -> MediaControlSnapshot {
        .forReplay(title: "AL Click A", artist: "Fujii Kaze", album: "Prema", duration: 60, elapsedTime: elapsed,
                   playing: playing, playbackRate: playing ? rate : 0, bundleIdentifier: al, anchorElapsedTime: anchor)
    }
    /// 停在 pausedAt,40 秒时恢复、读数报 resumedAt;声音放到曲尾就回开头,0 秒锚点再晚 lateBy 秒(墙钟)到。返回回开头 10 秒后屏上与真值之差。
    func run(_ name: String, pausedAt: Double, resumedAt: Double, lateBy: Double, sessionDrop: Bool = false) -> Double? {
        let rig = ReplayRig(name)
        rig.anyListenMode = .repeatOne
        rig.defaults.set("{\"\(al)\":0.46}", forKey: "np:anchorLagByPlayer")
        for t in stride(from: 0.0, through: 16, by: 1) { rig.tick(snap(t * rate, anchor: 0), at: at(t)) }
        for t in stride(from: 17.0, through: 30, by: 1) { rig.tick(snap(pausedAt, anchor: pausedAt, playing: false), at: at(t)) }
        rig.source.replayResumeSignal(at: at(40))
        rig.tick(snap(resumedAt, anchor: resumedAt), at: at(40))
        let audioRestart = 40 + (60 - resumedAt) / rate
        var t = 40.25
        while t < audioRestart + lateBy { rig.tick(snap(resumedAt + (t - 40) * rate, anchor: resumedAt), at: at(t)); t += 0.25 }
        let anchorAt = audioRestart + lateBy
        if sessionDrop { rig.gapHoldEnd = (al, at(anchorAt)) }
        for tt in stride(from: anchorAt + 0.01, through: anchorAt + 10, by: 0.5) { rig.tick(snap((tt - anchorAt) * rate, anchor: 0), at: at(tt)) }
        let truth = (anchorAt + 10 - audioRestart) * rate
        return rig.shown(at: at(anchorAt + 10)).map { $0 - truth }
    }
    func fmt(_ v: Double?) -> String { v.map { String(format: "%+.3f", $0) } ?? "nil" }
    let accurate = run("anylisten-resume-restart-accurate", pausedAt: 59.241, resumedAt: 59.229, lateBy: 0.06)
    expectEqual(accurate.map { abs($0) <= 0.03 } ?? false, true,
                "回放·any-listen 1.57 倍速停在曲尾恢复、回开头锚点只晚 0.06 秒: 按越界量补,不照学到的 0.72 补(差 \(fmt(accurate)))")
    let late = run("anylisten-resume-restart-late", pausedAt: 59.622, resumedAt: 59.547, lateBy: 0.47)
    expectEqual(late.map { abs($0) <= 0.03 } ?? false, true,
                "回放·any-listen 1.57 倍速停在曲尾恢复、回开头锚点晚 0.47 秒: 按越界量补满(差 \(fmt(late)))")
    let jumped = run("anylisten-resume-jump-restart", pausedAt: 25.944, resumedAt: 59.454, lateBy: 0.05)
    expectEqual(jumped.map { abs($0) <= 0.03 } ?? false, true,
                "回放·any-listen 1.57 倍速恢复时从 25.9 跳到曲尾再回开头: 按越界量补,不照学到的补(差 \(fmt(jumped)))")
    let dropped = run("anylisten-resume-restart-dropped", pausedAt: 59.482, resumedAt: 59.482, lateBy: 0.3, sessionDrop: true)
    expectEqual(dropped.map { abs($0 - (0.46 - 0.3) * rate) <= 0.03 } ?? false, true,
                "回放·any-listen 1.57 倍速停在曲尾恢复、回开头之前撤过会话: 按自然回绕照学到的 0.46 补(这里真滞后故意给 0.3,差应为 +0.251,\(fmt(dropped)))")
}

/// 网易云、QQ 单曲循环回到开头:网易云先报暂停(带曲尾那份位置)再报在放,0 秒锚点晚到约 0.39 秒;QQ 撤一下在放再报在放,
/// 回到开头那份锚点或是晚约 0.25 秒的 0,或是开播约 1.1 秒才到的下取整 1(先按住曲尾 1.5 秒等换歌名)。都从在放信号起算:
/// 网易云不再整圈慢 0.39,QQ 报 0 的不再慢 0.25、报 1 的不再按拖动补半秒(真机修前,见 02 章决策 329)。没有在放信号的(曲尾拖回开头)照旧。
@MainActor
private func replayLoopRestartStartsAtPlayingSignal() {
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    let ne = PlaybackPlayer.netease.bundleIdentifier
    do {
        let rig = ReplayRig("netease-loop-restart")
        for t in stride(from: 0.0, through: 19, by: 1) {
            rig.tick(mediaControl(ne, "SC LoopM", anchor: 0, elapsed: t, duration: 20.066), at: at(t))
        }
        rig.source.replayPlayerStateEvent(at: at(19.55), freeze: true)
        rig.tick(mediaControl(ne, "SC LoopM", anchor: 20.024, elapsed: 20.024, duration: 20.066, playing: false), at: at(19.6))
        rig.source.replayResumeSignal(at: at(20.0))
        rig.tick(mediaControl(ne, "SC LoopM", anchor: 20.024, elapsed: 20.29, duration: 20.066), at: at(20.26))
        for t in stride(from: 20.4, through: 30.4, by: 1) {
            rig.tick(mediaControl(ne, "SC LoopM", anchor: 0, elapsed: t - 20.39, duration: 20.066), at: at(t))
        }
        expectEqual(near(rig.shown(at: at(30.4)), 10.4, 0.03), true,
                    "回放·网易云单曲循环: 回到开头从在放信号起算,不慢晚到的 0.39(\(fmt(rig.shown(at: at(30.4)))))")
    }
    func qqLoop(_ name: String, anchor: Double, anchorAt: Double, signal: Bool) -> Double? {
        let rig = ReplayRig(name)
        for t in stride(from: 0.0, through: 19.6, by: 0.8) {
            rig.tick(mediaControl(qqID, "SC LoopM", anchor: 0, elapsed: t, duration: 20.036), at: at(t))
        }
        if signal {
            rig.source.replayPlayerStateEvent(at: at(19.97), freeze: true)
            rig.source.replayResumeSignal(at: at(20.0))
        }
        for t in stride(from: anchorAt + 0.05, through: 30.05, by: 0.8) {
            rig.tick(mediaControl(qqID, "SC LoopM", anchor: anchor, elapsed: anchor + t - anchorAt, duration: 20.036), at: at(t))
        }
        return rig.shown(at: at(30.05))
    }
    let one = qqLoop("qq-loop-restart-one", anchor: 1, anchorAt: 21.1, signal: true)
    expectEqual(near(one, 9.95, 0.03), true, "回放·QQ 单曲循环报 1: 原样用、不按拖动补半秒(\(fmt(one)))")
    let zero = qqLoop("qq-loop-restart-zero", anchor: 0, anchorAt: 20.25, signal: true)
    expectEqual(near(zero, 10.05, 0.03), true, "回放·QQ 单曲循环报 0(晚 0.25): 从在放信号起算(\(fmt(zero)))")
    let drag = qqLoop("qq-loop-restart-drag", anchor: 1, anchorAt: 21.1, signal: false)
    expectEqual(near(drag, 10.45, 0.03), true, "回放·QQ 曲尾拖到 1 秒、没有在放信号: 照拖动补半秒(\(fmt(drag)))")
}

/// any-listen 倍速放:开播锚点晚的是墙钟上那一截,文件位置晚的是它乘倍速(真机 1.5 倍速回绕后文件位置慢 0.737 = 0.49 × 1.5)。
/// 开播、回到开头都按学到的滞后乘倍速补;暂停那份真实位置量到的残差按倍速除回墙钟再学(见 02 章决策 326)。
@MainActor
private func replayAnyListenLagScalesWithRate() {
    let rig = ReplayRig("anylisten-lag-rate")
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    let rate = 1.5, trueLag = 0.49
    func snap(_ elapsed: Double, anchor: Double = 0, playing: Bool = true) -> MediaControlSnapshot {
        .forReplay(title: "AL Click A", artist: "Fujii Kaze", album: "Prema", duration: 60, elapsedTime: elapsed,
                   playing: playing, playbackRate: playing ? rate : 0, bundleIdentifier: al, anchorElapsedTime: anchor)
    }
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    rig.defaults.set("{\"\(al)\":0.43}", forKey: "np:anchorLagByPlayer")
    var fresh: Double?
    for t in stride(from: 0.0, through: 39, by: 1) {
        rig.tick(snap(t * rate), at: at(t))
        if t == 10 { fresh = rig.shown(at: at(t)) }
    }
    expectEqual(near(fresh, 15 + 0.43 * rate, 0.02), true, "回放·any-listen 1.5 倍速开播: 补滞后乘倍速 0.645(\(fmt(fresh)))")
    let restart = 40.5
    for t in stride(from: restart, through: restart + 10, by: 1) {
        rig.tick(snap((t - restart) * rate, anchor: 0.013), at: at(t))
    }
    let wrapped = rig.shown(at: at(restart + 10))
    expectEqual(near(wrapped, 15 + 0.43 * rate, 0.02), true, "回放·any-listen 1.5 倍速回到开头(锚点报 0.013): 同样乘倍速补(\(fmt(wrapped)))")
    let truePos = (restart + 11 - restart + trueLag) * rate
    rig.tick(snap(truePos, anchor: truePos, playing: false), at: at(restart + 11))
    let learned = learnedLagTable(rig)[al]
    expectEqual(near(learned, 0.43 + LocalPlaybackSource.anchorLagLearnAlpha * (trueLag - 0.43), 0.005), true,
                "回放·any-listen 1.5 倍速暂停: 残差按倍速除回墙钟再学(\(fmt(learned)),不除会学成 0.466)")
}

private func learnedLagTable(_ rig: ReplayRig) -> [String: Double] {
    rig.defaults.string(forKey: "np:anchorLagByPlayer")
        .flatMap { $0.data(using: .utf8) }
        .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
}

/// 曲中重发的锚点是 0.27 秒前发的、这一拍才处理:量的是播放器报的、外推到这一拍的位置,不是锚点值本身。
@MainActor
private func replayUnlistedAnchorLagSampleAge() {
    let rig = ReplayRig("unlisted-lag-age")
    let player = unlistedPlayerID
    for t in stride(from: 0.0, through: 98, by: 2) {
        rig.tick(mediaControl(player, "千言萬語", anchor: 0, elapsed: 0.3 + t, duration: 104), at: at(t))
    }
    rig.tick(mediaControl(player, "千言萬語", anchor: 100.73, elapsed: 101.0, duration: 104), at: at(100.27))
    let learned = learnedLagTable(rig)[player]
    expectEqual(near(learned, 0.43, 0.01), true,
                "回放·没登记的播放器锚点滞后: 锚点发出到处理隔 0.27 秒,仍学到 0.43(\(learned.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 开播约 1 秒后补发一个近 0 锚点(0.023):不是真位置,不能把学到的滞后拽回 0。
@MainActor
private func replayUnlistedStartReanchorNotLearned() {
    let rig = ReplayRig("unlisted-lag-reanchor")
    let player = unlistedPlayerID
    rig.defaults.set("{\"\(player)\":0.43}", forKey: "np:anchorLagByPlayer")
    rig.tick(mediaControl(player, "Loving You", anchor: 0, elapsed: 0.2, duration: 195), at: at(0))
    rig.tick(mediaControl(player, "Loving You", anchor: 0.023, elapsed: 0.27, duration: 195), at: at(0.8))
    let learned = learnedLagTable(rig)[player]
    expectEqual(near(learned, 0.43, 0.001), true,
                "回放·没登记的播放器锚点滞后: 开播后补发的近 0 锚点不学(\(learned.map { String(format: "%.3f", $0) } ?? "nil"))")
}

/// 精确读数是页面自己的钟,不在流读数的钟域里:流上已有自然切歌估的偏置时,不能先扣那份旧偏置再比。
/// 场景:上一首自然放完,新曲锚点比页面早打 0.5s → 自然切歌估出偏置 0.5;之后精确读数与屏上一致,不该动。
@MainActor
private func replaySafariPreciseReadingOverNaturalBias() {
    let rig = ReplayRig("safari-precise-over-natural")
    for t in stride(from: 0.0, through: 28, by: 2) {
        rig.tick(mediaControl(safariMediaID, "Intro", anchor: 0, elapsed: t, duration: 30, capturedAt: at(t)), at: at(t))
    }
    func stream(_ t: Double) -> Double { t - 29.5 }
    func page(_ t: Double) -> Double { t - 30 }
    let next = mediaControl(safariMediaID, "Miree", anchor: 0, elapsed: stream(30.4), duration: 242.61, capturedAt: at(30.4))
    rig.tick(next, at: at(30.4))
    expectEqual(near(rig.source.replayReportedBiasSecs, 0.5, 0.01), true,
                "回放·Safari 精确读数叠自然切歌: 自然切歌先估出偏置 0.5(实际 \(String(format: "%.3f", rig.source.replayReportedBiasSecs)))")
    rig.browserCorrection = (next.identityKey, at(32), true, { page($0.timeIntervalSince(replayT0)) })
    rig.tick(mediaControl(safariMediaID, "Miree", anchor: 0, elapsed: stream(32.4), duration: 242.61, capturedAt: at(32.4)), at: at(32.4))
    expectEqual(near(rig.shown(at: at(32.4)), page(32.4)), true,
                "回放·Safari 精确读数叠自然切歌: 与页面的钟一致就不动(扣了旧偏置会被拉回 0.5s)")
}

/// MyGo 插件流换歌时系统那份的时长晚约 2 秒才到,这段延迟里旧钟外推走过头、旧歌剩余时长被当成超前量,数值上落进
/// 自然连播窗口。开播锚点已由 MyGoSessionAnchor 按真实出声挪准,再估这道超前量就白慢,carriesGaplessLead 对它
/// 返回 false 挡掉;同档(cleanExtrapolated)没登记的播放器照常估。删掉那条 return false,MyGo 会和它一样
/// 估出偏置,这里「偏置为 0」打红。见 02 章决策 452。
@MainActor
private func replayMyGoGaplessLeadOff() {
    // 旧歌放到接近曲尾(时长 100、anchor 0、每 2 秒一拍到 98);换歌那一拍 now 已到 101.465,旧钟外推越过时长
    // 1.465(= overrun),新曲首个带时长的读数 raw 1.774 → bias 0.309 落进自然连播窗口(naturalAdvanceCorrection 会估)。
    func changeTrack(_ rig: ReplayRig, _ bundle: String) {
        for t in stride(from: 0.0, through: 98, by: 2) {
            rig.tick(mediaControl(bundle, "倒影", anchor: 0, elapsed: t, duration: 100, capturedAt: at(t)), at: at(t))
        }
        rig.tick(mediaControl(bundle, "再见", anchor: 0, elapsed: 1.774, duration: 180, capturedAt: at(101.465)), at: at(101.465))
    }
    let mgRig = ReplayRig("mygo-gapless-off")
    changeTrack(mgRig, PlaybackPlayer.mygoMusic.bundleIdentifier)
    expectEqual(near(mgRig.source.replayReportedBiasSecs, 0, 0.01), true,
                "回放·MyGo 换歌时长晚到: 不估自然连播超前量,偏置为 0(实际 \(String(format: "%.3f", mgRig.source.replayReportedBiasSecs)))")
    expectEqual(near(mgRig.shown(at: at(101.465)), 1.774, 0.03), true,
                "回放·MyGo 换歌时长晚到: 屏上没被扣掉自然连播那段超前量")
    let plainRig = ReplayRig("mygo-gapless-off-unlisted")
    changeTrack(plainRig, unlistedPlayerID)
    expectEqual(near(plainRig.source.replayReportedBiasSecs, 0.309, 0.03), true,
                "回放·MyGo 换歌(对照没登记的播放器): 同档别家照常估出自然连播偏置 0.309(实际 \(String(format: "%.3f", plainRig.source.replayReportedBiasSecs)))")
}

/// helper 的暂停状态是权威值:元数据速率仍为 1 时,App 消费结果后也不能继续推进位置。
@MainActor
private func replayPausedHelperWithResidualRate() {
    for bundle in [PlaybackPlayer.qqMusic, .netease, .soda, .kkbox, .amazonMusic, .spotify, .appleMusic].map(\.bundleIdentifier) {
        let rig = ReplayRig("paused-helper-\(bundle)")
        rig.tick(mediaControl(bundle, "Song", anchor: 0, elapsed: 18, duration: 232), at: at(0))
        let payload: [String: Any] = ["title": "Song", "artist": "Fujii Kaze", "album": "Prema", "duration": 232,
                                     "elapsedTime": 20, "anchorElapsedTime": 20, "playing": false,
                                     "playbackRate": 1, "isMusicApp": true, "bundleIdentifier": bundle]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let paused = try? JSONDecoder().decode(MediaControlSnapshot.self, from: data) else {
            expectEqual(false, true, "helper 暂停快照能解码(\(bundle))")
            continue
        }
        rig.tick(paused, at: at(2))
        expectEqual(near(rig.shown(at: at(62)), 20, 0.001), true,
                    "helper 暂停且 rate=1: 一分钟后位置仍冻结在 20 秒(\(bundle))")
    }
}

/// 街声不报时长(录到的真实序列,时刻相对真起点 s0 = 暂停帧的锚点时刻 − 锚点值)。见 02 章决策 369。
///  - 冷启动 cold2:0 @ −2.246(游离帧)、0 @ −0.197、0 @ +0.349;修前采用最后一份,整首慢 0.349。
///  - 放歌中下一首 next2:新歌名带旧进度 23.534 @ −0.150、0 @ +0.392、0 @ +1.040;修前屏上先跳到 23 秒,再整首慢 1.040。
///  - 上一首 prev1:旧进度 34.494 @ +6.238 在放、34.496 @ +6.803 加载中暂停,0 @ +11.921、0 @ +12.437,真起点 +12.089。
///  - Lyrimuse 自己跳转 seek1:+56.75 从 56.75 跳到 98.5,街声不回帧;修前下一拍就被旧锚点拉回 60 附近。
///  - 暂停中跳到 210:不回帧,恢复那一份锚点才带 210;修前暂停期间一直停在 17.96。
@MainActor
private func replayStreetVoiceClock() {
    let id = PlaybackPlayer.streetVoiceCN.bundleIdentifier
    let s0 = 1000.0
    func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "nil" }
    func frame(_ title: String, _ el: Double, _ ts: Double, _ t: Double, playing: Bool = true) -> MediaControlSnapshot {
        frameAt(id, title, el: el, ts: s0 + ts, t: s0 + t, duration: 0, playing: playing)
    }
    do {
        let rig = ReplayRig("streetvoice-cold")
        for (ts, ticks) in [(-2.246, [-2.24, -1.5, -0.5]), (-0.197, [-0.19]), (0.349, [0.36, 1, 3])] {
            for t in ticks { rig.tick(frame("那时候", 0, ts, t), at: at(s0 + t)) }
        }
        let shown = rig.shown(at: at(s0 + 5))
        expectEqual(near(shown, 5, 0.02), true, "回放·街声冷启动: 补发那份 0 帧扣 0.35 秒(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-next")
        for t in [-20.0, -10, -1] { rig.tick(frame("甲", 0, -23.684, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 23.534, -0.150, -0.14), at: at(s0 - 0.14))
        let carried = rig.shown(at: at(s0 - 0.1))
        expectEqual(near(carried, 0.05, 0.02), true, "回放·街声下一首: 换歌帧带的旧进度按位置 0 算(\(fmt(carried)))")
        for t in [0.40, 0.9] { rig.tick(frame("乙", 0, 0.392, t), at: at(s0 + t)) }
        for t in [1.05, 2, 5] { rig.tick(frame("乙", 0, 1.040, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.05), true, "回放·街声下一首: 第三份 0 帧不再追(\(fmt(shown)))")
    }
    // 漏了带旧进度的那一帧:轮询头一份读到的就是 0 帧(同 next2 的序列,拿掉第一帧)。
    for (name, seen, later) in [("补发那份", 0.392, nil), ("之后还来一份", 0.392, 1.040), ("只见到第三份", 0.35, 3.771)] as [(String, Double, Double?)] {
        let rig = ReplayRig("streetvoice-missed-\(name)")
        for t in [-20.0, -10, -1] { rig.tick(frame("甲", 0, -23.684, t), at: at(s0 + t)) }
        for t in [0.95] { rig.tick(frame("乙", 0, seen, t), at: at(s0 + t)) }
        for t in [2.9, 4.9] { rig.tick(frame("乙", 0, (later.map { $0 < t } ?? false) ? later! : seen, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.05), true, "回放·街声漏了换歌帧(\(name)): 头一份 0 帧扣 0.35 秒(\(fmt(shown)))")
    }
    for (name, gap) in [("刚启动", nil), ("隔了很久", 60.0)] as [(String, Double?)] {
        let rig = ReplayRig("streetvoice-missed-not-\(name)")
        if let gap { rig.tick(frame("甲", 0, -90, -gap), at: at(s0 - gap)) }
        for t in [1.0, 3, 5] { rig.tick(frame("乙", 0, 0, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.02), true, "回放·街声(\(name)): 没一直看着的头一份 0 帧原样采用(\(fmt(shown)))")
    }
    do {
        // 旧歌停着时换过去的,头一份 0 帧就是真开播。
        let rig = ReplayRig("streetvoice-missed-not-停着")
        for t in [-20.0, -10] { rig.tick(frame("甲", 0, -23.684, t), at: at(s0 + t)) }
        rig.tick(frame("甲", 21, -2.7, -1, playing: false), at: at(s0 - 1))
        for t in [1.0, 3, 5] { rig.tick(frame("乙", 0, 0, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.02), true, "回放·街声(停着时换歌): 头一份 0 帧原样采用(\(fmt(shown)))")
    }
    do {
        // 换歌帧带旧进度、补发那份收过,之后停一下再来的 0 帧照旧不采用。
        let rig = ReplayRig("streetvoice-carry-pause")
        for t in [-20.0, -10, -1] { rig.tick(frame("甲", 0, -23.684, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 23.534, -0.150, -0.14), at: at(s0 - 0.14))
        rig.tick(frame("乙", 0, 0.392, 0.40), at: at(s0 + 0.40))
        rig.tick(frame("乙", 0, 1.2, 1.21, playing: false), at: at(s0 + 1.21))
        for t in [1.75, 3, 5] { rig.tick(frame("乙", 0, 1.74, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.05), true, "回放·街声换歌帧见到了又停过一下: 迟到的 0 帧照旧不采用(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-late-zero")
        for t in [-20.0, -5, -1] { rig.tick(frame("甲", 0, -39.471, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 39.273, -0.198, -0.19), at: at(s0 - 0.19))
        for t in [0.35, 2] { rig.tick(frame("乙", 0, 0.346, t), at: at(s0 + t)) }
        for t in [3.78, 6] { rig.tick(frame("乙", 0, 3.771, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.02), true, "回放·街声换歌: 开播 3.8 秒后迟到的 0 帧不采用(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-prev")
        for t in [1.0, 5] { rig.tick(frame("甲", 28.235, 0, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 34.494, 6.238, 6.25), at: at(s0 + 6.25))
        for t in [6.81, 9] { rig.tick(frame("乙", 34.496, 6.803, t, playing: false), at: at(s0 + t)) }
        let loading = rig.shown(at: at(s0 + 9))
        expectEqual(near(loading, 0, 0.001), true, "回放·街声上一首: 加载中带旧进度的暂停帧停在 0(\(fmt(loading)))")
        rig.tick(frame("乙", 0, 11.921, 11.93), at: at(s0 + 11.93))
        for t in [12.45, 15] { rig.tick(frame("乙", 0, 12.437, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 20))
        expectEqual(near(shown, 20 - 12.089, 0.02), true, "回放·街声上一首: 隔 5 秒的开播帧照收、补发那份扣 0.35(\(fmt(shown)))")
    }
    for (name, carry, carryTs, pauseTs, zeroTs) in [("隔 1.1 秒", 31.362, -0.739, -0.200, 0.359),
                                                   ("隔 2.3 秒", 28.745, -1.915, -1.383, 0.370)] {
        let rig = ReplayRig("streetvoice-prev-lagged-zero")
        for t in [-20.0, -5, -1] { rig.tick(frame("甲", 0, carryTs - carry, t), at: at(s0 + t)) }
        rig.tick(frame("乙", carry, carryTs, carryTs + 0.01), at: at(s0 + carryTs + 0.01))
        for t in [pauseTs + 0.01, zeroTs - 0.05] {
            rig.tick(frame("乙", carry + 0.003, pauseTs, t, playing: false), at: at(s0 + t))
        }
        for t in [zeroTs + 0.01, 2, 5] { rig.tick(frame("乙", 0, zeroTs, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.03), true, "回放·街声上一首: 旧进度暂停帧之后\(name)才来的 0 帧按补发扣 0.35(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-prev-paused-zero")
        for t in [-20.0, -5, -1] { rig.tick(frame("甲", 0, -10.576, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 9.915, -0.661, -0.65), at: at(s0 - 0.65))
        for t in [-0.15, 0.3] { rig.tick(frame("乙", 0, -0.160, t, playing: false), at: at(s0 + t)) }
        for t in [0.38, 2, 5] { rig.tick(frame("乙", 0, 0.368, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.03), true, "回放·街声上一首: 换歌后暂停中的 0 帧之后来的在放 0 帧按补发扣 0.35(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-zero-stall")
        for t in [-20.0, -5] { rig.tick(frame("甲", 0, -30, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 0, -1.5, -1.49), at: at(s0 - 1.49))
        rig.tick(frame("乙", 0, -1.2, -1.19, playing: false), at: at(s0 - 1.19))
        for t in [0.01, 2, 5] { rig.tick(frame("乙", 0, 0, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10, 0.03), true, "回放·街声换歌没带旧进度: 暂停中的 0 帧之后来的在放 0 帧原样采用、不按补发扣(\(fmt(shown)))")
    }
    do {
        // 这条序列下放出来比真起点早约 0.45 秒(02 章决策 369 的已知边界):10.447 钉的是现状,不是理想值。
        let rig = ReplayRig("streetvoice-next-paused-zero")
        for t in [-20.0, -10] { rig.tick(frame("甲", 0, -59.986, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 51.387, -8.599, -8.59), at: at(s0 - 8.59))
        for t in [-8.06, -6] { rig.tick(frame("乙", 51.39, -8.067, t, playing: false), at: at(s0 + t)) }
        for t in [-2.05, -1] { rig.tick(frame("乙", 0, -2.056, t, playing: false), at: at(s0 + t)) }
        for t in [-0.44, 2, 5] { rig.tick(frame("乙", 0, -0.447, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10.447, 0.03), true, "回放·街声下一首: 先来过暂停中的 0 帧,开播帧原样采用、不按补发扣(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-prev-paused-late-zero")
        for t in [-20.0, -15, -11] { rig.tick(frame("甲", 0, -40, t), at: at(s0 + t)) }
        rig.tick(frame("乙", 30, -10, -9.99), at: at(s0 - 9.99))
        for t in [-9.49, -3] { rig.tick(frame("乙", 30.003, -9.5, t, playing: false), at: at(s0 + t)) }
        for t in [-0.16, 2, 5] { rig.tick(frame("乙", 0, -0.165, t), at: at(s0 + t)) }
        let shown = rig.shown(at: at(s0 + 10))
        expectEqual(near(shown, 10.165, 0.03), true, "回放·街声上一首: 旧进度暂停帧之后隔 9 秒才来的 0 帧原样采用、不按补发扣(\(fmt(shown)))")
    }
    do {
        let rig = ReplayRig("streetvoice-seek")
        for t in [50.0, 56] { rig.tick(frame("甲", 0, 0, t), at: at(s0 + t)) }
        rig.source.replaySentSeek(toSeconds: 98.5, at: at(s0 + 56.75))
        for t in [57.0, 60] { rig.tick(frame("甲", 0, 0, t), at: at(s0 + t)) }
        let held = rig.shown(at: at(s0 + 60))
        expectEqual(near(held, 101.57, 0.02), true, "回放·街声自己跳转: 不回帧时从目标接着走、扣落地的 0.18 秒(\(fmt(held)))")
        rig.tick(frame("甲", 131.837, 90.088, 90.1, playing: false), at: at(s0 + 90.1))
        let paused = rig.shown(at: at(s0 + 91))
        expectEqual(near(paused, 131.837, 0.001), true, "回放·街声自己跳转: 暂停帧到了照收(\(fmt(paused)))")
    }
    do {
        let rig = ReplayRig("streetvoice-paused-seek")
        rig.tick(frame("甲", 17.96, 0, 1, playing: false), at: at(s0 + 1))
        rig.source.replaySentSeek(toSeconds: 210, at: at(s0 + 2))
        rig.tick(frame("甲", 17.96, 0, 3, playing: false), at: at(s0 + 3))
        let held = rig.shown(at: at(s0 + 3))
        expectEqual(near(held, 210, 0.001), true, "回放·街声暂停中跳转: 停在目标、不被旧暂停帧拉回(\(fmt(held)))")
        rig.tick(frame("甲", 210, 5, 5.01), at: at(s0 + 5.01))
        let resumed = rig.shown(at: at(s0 + 6))
        expectEqual(near(resumed, 211, 0.02), true, "回放·街声暂停中跳转: 恢复那份锚点照收(\(fmt(resumed)))")
    }
}
